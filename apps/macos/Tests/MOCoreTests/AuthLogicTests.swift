// Uwierzytelnienie AUTH_DEV / AUTH_HOST (WP2-18, D3 v2 §8.4 pkt 4): przebieg na atrapie z parą kluczy testowych
// (A-01…A-10, T-A01…T-A08 z `research/tests/test_auth.py`) oraz pełny przebieg kluczem zastępczym na wektorach
// syntetycznych: ten sam szyfrogram wyzwania co `pkcs1v15_encrypt` i podpis fazy 2 nad zmyślonym ładunkiem.
import Foundation
import Testing
@testable import MOCore

@Suite struct AuthLogicTests {
  /// Atrapa w stanie po `open → setConfiguration(1) → claim(0) → parametry` (warunek E05).
  func ready(_ f: FakeUSBLink = DUSB.fake()) throws -> FakeUSBLink {
    try f.open(f.info)
    try f.setConfiguration(1)
    try f.claim(interface: 0)
    _ = try f.controlIn(requestType: 0xC0, request: 0, value: 0, index: 0, length: 256, timeoutMs: 1000)
    return f
  }

  func io(_ f: FakeUSBLink) -> AuthIO {
    AuthIO(
      write: { try f.bulkWrite(endpoint: 0x01, $0, timeoutMs: $1) },
      read: { try f.bulkRead(endpoint: 0x81, length: $0, timeoutMs: $1) })
  }

  func failing(_ f: FakeUSBLink, _ c: AuthConfig = DUSB.testAuth()) throws -> DirectUSBError? {
    do {
      try AuthLogic.run(io(try ready(f)), config: c)
      return nil
    } catch let e as DirectUSBError { return e }
  }

  // MARK: przebieg poprawny

  @Test func A01_zgodnaOdpowiedz() throws {
    let f = try ready()
    let r = try AuthLogic.run(io(f), config: DUSB.testAuth())
    #expect(!r.phase2Acknowledged)
    #expect(f.authComplete && !f.authFailed)
    #expect(r.signatureLength == 256)
    #expect(r.payloadLength == 32)
    #expect(r.phase1ResponseLength == r.challengeLength)
  }

  @Test func A03_kolejnoscOUTiIN() throws {
    let f = try ready()
    let r = try AuthLogic.run(io(f), config: DUSB.testAuth())
    #expect(f.outWrites == [20, 256, 20, r.payloadLength])
    #expect(f.count(.bulkRead) == 2)
    #expect(f.outEndpoints == [0x01])
    #expect(f.inEndpoints == [0x81])
  }

  @Test func A04_komendyBajtWBajt() throws {
    let f = try ready()
    try AuthLogic.run(io(f), config: DUSB.testAuth())
    #expect(f.outStream.prefix(20) == Fx.hex(Fx.vAuthDev))
    #expect(f.outStream.dropFirst(276).prefix(20) == Fx.hex(Fx.vAuthHost))
  }

  @Test func A05_dlugoscWyzwania() throws {
    let c = AuthConfig()
    for _ in 0..<1000 { #expect(DirectUSBWire.challengeRange.contains(try AuthLogic.challengeLength(c))) }
    for n in [1, 244] {
      let f = try ready()
      let r = try AuthLogic.run(io(f), config: DUSB.testAuth(length: n))
      #expect(r.challengeLength == n)
      #expect(f.lastChallengeLength == n)
    }
    var bad = AuthConfig()
    bad.randomLength = { _ in 245 }
    #expect(throws: DirectUSBError.self) { try AuthLogic.challengeLength(bad) }
  }

  /// Syntetyczne wyzwanie (149 B) i bajty RNG z fikstury → szyfrogram na OUT bajt w bajt jak z generatora.
  @Test func A06_szyfrogramJakWBadaniach() throws {
    let f = try ready()
    let rng = ReplayRNG(challenge: Fx.hex(Fx.testPhase1.challenge), stream: Fx.hex(Fx.testPhase1.rngStream))
    try AuthLogic.run(io(f), config: rng.config(key: Fx.testKey.publicKey))
    #expect(f.outStream.dropFirst(20).prefix(256) == Fx.hex(Fx.testPhase1.cipher))
    #expect(f.lastChallengeLength == 149)
    #expect(f.authComplete)
  }

  /// Pełna sesja kluczem zastępczym: OUT = [AUTH_DEV, szyfrogram z generatora, AUTH_HOST, zmyślony ładunek].
  @Test func kluczZastepczyNaWektorachSyntetycznych() throws {
    let challenge = Fx.hex(Fx.standInPhase1.challenge)
    let rng = ReplayRNG(challenge: challenge, stream: Fx.hex(Fx.standInPhase1.rngStream))
    var writes: [Data] = []
    var reads = [challenge, Fx.hex(Fx.standInPhase2Signature)]  // echo wyzwania (tryb exact) i podpis fazy 2
    let scripted = AuthIO(
      write: { d, _ in writes.append(d); return d.count },
      read: { n, _ in Data(reads.removeFirst().prefix(n)) })
    let r = try AuthLogic.run(scripted, config: rng.config(key: Fx.standIn))
    #expect(writes == [Fx.hex(Fx.vAuthDev), Fx.hex(Fx.standInPhase1.cipher), Fx.hex(Fx.vAuthHost), Fx.hex(Fx.phase2Payload)])
    #expect(r.challengeLength == 149 && r.payloadLength == 134)
  }

  @Test func A07_domyslnieKluczProducenta() throws {
    #expect(AuthConfig().publicKey == .vendor)
    // Klucz producenta vs atrapa z kluczem testowym: urządzenie nie odszyfruje → brak odpowiedzi IN.
    let f = DUSB.fake()
    let e = try failing(f, AuthConfig())
    #expect(e == .link(USBLinkError(.bulkRead, IOReturnCode.timeout), stage: "auth1_read", written: 0))
    #expect(f.authFailed)
  }

  @Test func A08_bledyBezBajtowWyzwania() throws {
    let rng = ReplayRNG(challenge: Data((0..<64).map { UInt8($0 * 3 + 1) }), stream: SeededRNG(3).bytes(4096))
    let f = DUSB.fake()
    f.phase1Mode = .wrong
    let e = try #require(try failing(f, rng.config(key: Fx.testKey.publicKey)))
    #expect(e == .auth(phase: 1, reason: "RESPONSE_MISMATCH"))
    #expect(!"\(e)".contains(Fx.toHex(rng.challenge.prefix(8))))
  }

  @Test func pustyLadunekTylkoZFlaga() throws {
    let block = Data([0, 1] + [UInt8](repeating: 0xFF, count: 253) + [0])
    let f = DUSB.fake()
    f.phase2Mode = .block(block)
    #expect(try failing(f) == .rsaBlock(.emptyPayload))
    let g = DUSB.fake()
    g.phase2Mode = .block(block)
    var c = DUSB.testAuth()
    c.allowEmptyPayload = true
    let r = try AuthLogic.run(io(try ready(g)), config: c)
    #expect(r.payloadLength == 0)
    #expect(g.outWrites == [20, 256, 20])  // pusty ładunek = brak zapisu (jak upstream)
  }

  @Test func zimnyAuthDevBezKonfiguracjiMilczy() throws {
    let f = DUSB.fake()
    try f.open(f.info)
    try f.claim(interface: 0)
    _ = try f.controlIn(requestType: 0xC0, request: 0, value: 0, index: 0, length: 256, timeoutMs: 1000)
    #expect(throws: DirectUSBError.link(USBLinkError(.bulkRead, IOReturnCode.timeout), stage: "auth1_read", written: 0)) {
      try AuthLogic.run(self.io(f), config: DUSB.testAuth())
    }
  }

  // MARK: macierz błędów

  @Test func A01_A02_krotkaFaza1() throws {
    for (mode, got) in [(FakeUSBLink.Phase1Mode.empty, 0), (.short(10), 10)] {
      let f = DUSB.fake()
      f.phase1Mode = mode
      #expect(try failing(f, DUSB.testAuth(length: 50)) == .shortResponse(stage: "auth1", expected: 50, got: got))
      #expect(f.outWrites == [20, 256])  // brak komendy fazy 2
    }
  }

  @Test func A04_dlugaFaza1ExactIPrefix() throws {
    let f = DUSB.fake()
    f.phase1Mode = .long(3)
    #expect(try failing(f) == .auth(phase: 1, reason: "RESPONSE_MISMATCH"))
    let g = DUSB.fake()
    g.phase1Mode = .long(3)
    let r = try AuthLogic.run(io(try ready(g)), config: DUSB.testAuth(mode: .prefix))
    #expect(r.phase1ResponseLength == r.challengeLength + 3)
    #expect(g.authComplete)
  }

  @Test func A05_krotkaFaza2() throws {
    for n in [0, 255] {
      let f = DUSB.fake()
      f.phase2Mode = .short(n)
      #expect(try failing(f) == .shortResponse(stage: "auth2", expected: 256, got: n))
      #expect(f.outWrites.count == 3)  // brak ładunku
    }
  }

  @Test func A06_zlyBlok() throws {
    let f = DUSB.fake()
    f.phase2Mode = .block(RSABlock.makeType1(payload: Data("A".utf8), head: [0, 2]))
    #expect(try failing(f) == .rsaBlock(.badHeader))
    #expect(f.outStream.suffix(20) == Fx.hex(Fx.vAuthHost))
  }

  @Test func A07_timeoutyKazdegoEtapu() throws {
    let cases: [(USBLinkOp, Int, String)] = [
      (.bulkWrite, 1, "auth1_write_cmd"), (.bulkWrite, 2, "auth1_write_block"), (.bulkRead, 1, "auth1_read"),
      (.bulkWrite, 3, "auth2_write_cmd"), (.bulkRead, 2, "auth2_read"), (.bulkWrite, 4, "auth2_write_payload"),
    ]
    for (op, nth, stage) in cases {
      let f = DUSB.fake()
      f.faults[.init(op, nth)] = .timeout
      #expect(try failing(f) == .link(USBLinkError(op, IOReturnCode.timeout), stage: stage, written: 0), "\(stage)")
      #expect(f.count(op) == nth, "brak ponowienia: \(stage)")
    }
  }

  @Test func A08_zapis0B() throws {
    for (nth, stage) in [(1, "auth1_write_cmd"), (2, "auth1_write_block"), (3, "auth2_write_cmd"), (4, "auth2_write_payload")] {
      let f = DUSB.fake()
      f.faults[.init(.bulkWrite, nth)] = .zero
      #expect(try failing(f) == .zeroWrite(stage: stage, written: 0))
      #expect(f.count(.bulkWrite) == nth)  // błąd, nie pętla
    }
  }

  @Test func A09_budzetMiedzyKrokami() throws {
    let clock = StepClock()
    var writes = 0
    let slow = AuthIO(
      write: { d, _ in
        writes += 1
        clock.advance(ms: 6000)  // pierwsza komenda „trwa” 6 s
        return d.count
      },
      read: { _, _ in
        Issue.record("nie powinno dojść do odczytu")
        return Data()
      })
    #expect(throws: DirectUSBError.timeout(stage: "auth_deadline", written: 0)) {
      try AuthLogic.run(slow, config: DUSB.testAuth(), clock: clock.now)
    }
    #expect(writes == 1)
  }

  @Test func A10_zlyRozmiarKluczaPrzedIO() throws {
    let f = try ready()
    var c = DUSB.testAuth()
    c.publicKey = try RSAPublicKey(pem: Fx.test1024SPKIPEM)
    #expect(throws: DirectUSBError.auth(phase: 1, reason: "KEY_SIZE")) { try AuthLogic.run(self.io(f), config: c) }
    #expect(f.count(.bulkWrite) == 0)
  }

  @Test func bledyKonfiguracjiPrzedIO() throws {
    var configs: [AuthConfig] = []
    let changes: [(inout AuthConfig) -> Void] = [
      { $0.challengeRange = 0...10 }, { $0.challengeRange = 1...246 }, { $0.timeoutMs = 0 }, { $0.deadlineMs = -1 },
      {
        $0.randomBytes = { _ in Data() }
        $0.randomLength = { _ in 5 }
      },
    ]
    for change in changes {
      var c = DUSB.testAuth()
      change(&c)
      configs.append(c)
    }
    for c in configs {
      let f = try ready()
      #expect(throws: DirectUSBError.self) { try AuthLogic.run(self.io(f), config: c) }
      #expect(f.count(.bulkWrite) == 0)
    }
  }
}
