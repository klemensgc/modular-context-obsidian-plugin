// Automat DirectUSB na atrapie (WP2-18, K0-35, D3 v2 §8.4, §14.2): `absent → detected → claimed → authenticated →
// streaming`; błąd transferu → `recovering(1…3)` → `fault`; po `fault` tylko `retry`/`close`; UsbDisplay działa →
// najpierw zatrzymanie; `kIOReturnExclusiveAccess` → `busy`. Macierz błędów jak `research/tests/test_transport.py`
// (E-01…E-31 w wersji automatu: krótka odpowiedź, zły padding, zapis 0 B = błąd nie pętla, timeout, brak urządzenia,
// podwójne close). Wspólna zasada: dokładna liczba wywołań atrapy (żadnego ponowienia poza jawnym `recover`).
import Foundation
import IOKit
import Testing
@testable import MOCore

final class StateLog {
  var states: [DirectUSBState] = []
}

@Suite struct DirectUSBStateTests {
  static let authOps: [USBLinkOp] = [.bulkWrite, .bulkWrite, .bulkRead, .bulkWrite, .bulkRead, .bulkWrite]
  static let pre: [USBLinkOp] = [.enumerate, .open, .setConfiguration, .claim, .controlIn]
  static let authWrites = 4  // 20 B, 256 B, 20 B, ładunek
  let jpeg = DUSB.jpeg(size: 40_000)

  func make(
    _ f: FakeUSBLink = DUSB.fake(), ensure: @escaping () -> DirectUSBOwnership = { .free }, clock: StepClock? = nil,
    link: USBLink? = nil
  ) -> (DirectUSBSession, StateLog) {
    let log = StateLog()
    let s = DirectUSBSession(
      link: link ?? f, auth: DUSB.testAuth(), ensureExclusive: ensure,
      clock: clock.map { c in { c.now() } } ?? DirectUSBClocks.monotonic)
    s.onStateChange = { log.states.append($0) }
    return (s, log)
  }

  func connected(_ f: FakeUSBLink = DUSB.fake()) throws -> (DirectUSBSession, StateLog) {
    let (s, log) = make(f)
    try s.connect()
    #expect(s.state == .authenticated)
    return (s, log)
  }

  // MARK: ścieżka szczęśliwa

  @Test func absentDetectedClaimedAuthenticatedStreaming() throws {
    let f = DUSB.fake()
    let (s, log) = make(f)
    #expect(s.state == .absent)
    #expect(try s.connect() == .authenticated)
    #expect(try s.sendFrame(jpeg) == .streaming)
    #expect(log.states == [.detected, .claimed, .authenticated, .streaming])
    #expect(f.calls == Self.pre + Self.authOps + [.bulkWrite, .bulkWrite, .bulkWrite, .bulkWrite])
    #expect(f.configured == 1 && f.claimed == 0)
    #expect(f.controlInRequests == [[0xC0, 0, 0, 0, 256]])
    #expect(Array(f.outWrites.dropFirst(Self.authWrites)) == [20, 16384, 16384, 7232])  // K0-35a: kawałki 16 KB
    #expect(f.frames.map { [Int($0.frameID), $0.length, Int($0.mediaFormat)] } == [[0, 40_000, 0x10]])
    #expect(!f.desync)
    #expect(s.params?.size == PixelSize(width: 720, height: 720))
    #expect(s.authReport?.signatureLength == 256)
    #expect(s.lastError == nil)
    try s.sendFrame(jpeg)
    try s.sendFrame(jpeg)
    #expect(f.frames.map(\.frameID) == [0, 1, 2])
    #expect(s.framesSent == 3)
    #expect(log.states.last == .streaming && log.states.count == 4)
    let tail = f.outStream.suffix(20 + jpeg.count)
    #expect(tail == (try FrameHeader.image(length: jpeg.count, frameID: 2).bytes) + jpeg)
  }

  @Test func brakUrzadzeniaToAbsentBezOtwierania() throws {
    let f = DUSB.fake()
    f.unplug()
    let (s, log) = make(f)
    #expect(try s.connect() == .absent)
    #expect(f.calls == [.enumerate])
    #expect(log.states.isEmpty)
  }

  @Test func enumeracjaPasywna() throws {
    let f = DUSB.fake()
    let (s, log) = make(f)
    #expect(s.enumerate().count == 1)
    #expect(s.state == .detected)
    f.unplug()
    #expect(s.enumerate().isEmpty)
    #expect(s.state == .absent)
    #expect(log.states == [.detected, .absent])
    #expect(f.calls == [.enumerate, .enumerate])
  }

  @Test func profilModulu() {
    let p = DirectUSBProfile.moduleONE
    let fields: [Int] = [Int(p.vid), Int(p.pid), Int(p.configuration), Int(p.interface), Int(p.epOut), Int(p.epIn), p.maxPacket]
    let expected: [Int] = [0x33C3, 0x0E05, 1, 0, 0x01, 0x81, 512]
    #expect(fields == expected)
    #expect(p.panel == PixelSize(width: 720, height: 720))
    #expect(p.chunkBytes == 16 * 1024)
    #expect(p.chunkBytes % p.maxPacket == 0)
    #expect(p.maxRecoveryAttempts == 3)
  }

  // MARK: wyłączność i busy

  @Test func usbDisplayNajpierwZatrzymany() throws {
    let f = DUSB.fake()
    var guardCalls = 0
    let (s, _) = make(f, ensure: {
      guardCalls += 1
      #expect(f.count(.open) == 0, "sprawdzenie wyłączności przed open")
      return .free  // wykonawca w aplikacji zatrzymał UsbDisplay
    })
    try s.connect()
    #expect(guardCalls == 1)
    #expect(s.state == .authenticated)
  }

  @Test func staryEkranikToBusyBezOtwierania() throws {
    let f = DUSB.fake()
    let (s, log) = make(f, ensure: { .busy(owner: "Ekranik (stary)") })
    #expect(try s.connect() == .busy(owner: "Ekranik (stary)"))
    #expect(log.states == [.detected, .busy(owner: "Ekranik (stary)")])
    #expect(f.calls == [.enumerate])
  }

  @Test func kIOReturnExclusiveAccessToBusy() throws {
    #expect(IOReturnCode.exclusiveAccess == kIOReturnExclusiveAccess)
    let f = DUSB.fake()
    f.heldByOther = true
    let (s, log) = make(f)
    #expect(try s.connect() == .busy(owner: "nieznany"))
    #expect(log.states == [.detected, .busy(owner: "nieznany")])
    #expect(s.lastError == .link(USBLinkError(.claim, IOReturnCode.exclusiveAccess), stage: "claim", written: 0))
    #expect(f.calls == [.enumerate, .open, .setConfiguration, .claim, .close])
    #expect(!f.handleOpen)
    // retry tylko z busy/fault: właściciel zwolnił interfejs → pełna sesja.
    f.heldByOther = false
    #expect(try s.retry() == .authenticated)
  }

  @Test func kodyIOReturnZgodneZIOKit() {
    let pairs: [(Int32, Int32)] = [
      (IOReturnCode.error, kIOReturnError), (IOReturnCode.noDevice, kIOReturnNoDevice),
      (IOReturnCode.notPrivileged, kIOReturnNotPrivileged), (IOReturnCode.exclusiveAccess, kIOReturnExclusiveAccess),
      (IOReturnCode.ioError, kIOReturnIOError), (IOReturnCode.notOpen, kIOReturnNotOpen),
      (IOReturnCode.timeout, kIOReturnTimeout), (IOReturnCode.offline, kIOReturnOffline),
      (IOReturnCode.notPermitted, kIOReturnNotPermitted), (IOReturnCode.aborted, kIOReturnAborted),
      (IOReturnCode.notResponding, kIOReturnNotResponding),
    ]
    for (ours, iokit) in pairs { #expect(ours == iokit) }
  }

  @Test func brakUprawnienToFaultAccessDenied() throws {
    let f = DUSB.fake()
    f.faults[.init(.claim, 1)] = .accessDenied
    let (s, _) = make(f)
    #expect(try s.connect() == .fault(.accessDenied(code: IOReturnCode.notPrivileged)))
    #expect(f.count(.open) == 1)
  }

  // MARK: recovering(1…3) → fault

  @Test func bladKlatkiRecoveringIOdzysk() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 1)] = .timeout
    let (s, log) = try connected(f)
    #expect(try s.sendFrame(jpeg) == .recovering(attempt: 1))
    #expect(s.lastError == .link(USBLinkError(.bulkWrite, IOReturnCode.timeout), stage: "frame_header", written: 0))
    #expect(!f.handleOpen && f.count(.close) == 1)
    // W recovering klatki są odrzucane bez I/O.
    let before = f.calls.count
    #expect(throws: DirectUSBError.self) { try s.sendFrame(jpeg) }
    #expect(f.calls.count == before)
    // Odzysk = nowy uchwyt i nowa sesja (setConfiguration, parametry, auth), bez „wznawiania”.
    #expect(try s.recover() == .authenticated)
    #expect(Array(f.calls.suffix(11)) == Self.pre + Self.authOps)
    #expect(try s.sendFrame(jpeg) == .streaming)
    #expect(log.states == [.detected, .claimed, .authenticated, .recovering(attempt: 1), .claimed, .authenticated, .streaming])
    #expect(f.frames.count == 1)
  }

  @Test func trzyNieudaneOdzyskiToFaultTimeout() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 2)] = .timeout
    let (s, log) = try connected(f)
    #expect(try s.sendFrame(jpeg) == .recovering(attempt: 1))
    f.failAlways[.bulkRead] = .timeout  // urządzenie nie odpowiada na AUTH_DEV
    #expect(try s.recover() == .recovering(attempt: 2))
    #expect(try s.recover() == .recovering(attempt: 3))
    #expect(try s.recover() == .fault(.timeout(stage: "auth1_read")))
    #expect(f.count(.open) == 4)  // pierwsza sesja + 3 próby, żadnej więcej
    #expect(f.count(.close) == 4)
    #expect(log.states.filter { if case .recovering = $0 { return true } else { return false } }
      == [.recovering(attempt: 1), .recovering(attempt: 2), .recovering(attempt: 3)])
    // Po fault: tylko retry albo close, inne czasowniki bez I/O.
    let before = f.calls.count
    #expect(throws: DirectUSBError.self) { try s.sendFrame(self.jpeg) }
    #expect(throws: DirectUSBError.self) { try s.recover() }
    #expect(throws: DirectUSBError.self) { try s.connect() }
    #expect(f.calls.count == before)
    f.failAlways = [:]
    #expect(try s.retry() == .authenticated)
  }

  @Test func trzyNieudaneOtwarciaToFaultProtocolError() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 1)] = .error
    let (s, _) = try connected(f)
    #expect(try s.sendFrame(jpeg) == .recovering(attempt: 1))
    f.failAlways[.open] = .error
    try s.recover()
    try s.recover()
    #expect(try s.recover() == .fault(.protocolError("usb.open:open")))
    #expect(f.count(.close) == 1)  // nieotwarty uchwyt nie jest zamykany
  }

  @Test func bladPierwszejSesjiTezIdzieDoRecovering() throws {
    let f = DUSB.fake()
    f.faults[.init(.controlIn, 1)] = .timeout
    let (s, _) = make(f)
    #expect(try s.connect() == .recovering(attempt: 1))
    #expect(s.lastError == .link(USBLinkError(.controlIn, IOReturnCode.timeout), stage: "parameters", written: 0))
    #expect(f.count(.controlIn) == 1)
    #expect(try s.recover() == .authenticated)
  }

  // MARK: brak urządzenia

  @Test func odlaczenieWTrakcieKlatkiToAbsent() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 3)] = .gone
    let (s, _) = try connected(f)
    #expect(try s.sendFrame(jpeg) == .absent)
    #expect(s.lastError == .link(USBLinkError(.bulkWrite, IOReturnCode.noDevice), stage: "frame_payload", written: 16384))
    #expect(!f.handleOpen && s.device == nil)
    #expect(throws: DirectUSBError.self) { try s.recover() }
    f.replug()
    #expect(try s.connect() == .authenticated)  // pełna sesja od nowa (E10-lite)
  }

  @Test func odzyskBezUrzadzeniaToAbsent() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 1)] = .stall
    let (s, _) = try connected(f)
    #expect(try s.sendFrame(jpeg) == .recovering(attempt: 1))
    f.unplug()
    #expect(try s.recover() == .absent)
    #expect(f.count(.open) == 1)
  }

  @Test func powiadomienieOOdlaczeniu() throws {
    let f = DUSB.fake()
    let (s, log) = try connected(f)
    s.deviceRemoved()
    #expect(s.state == .absent)
    #expect(f.count(.close) == 1)
    #expect(log.states.last == .absent)
  }

  // MARK: parametry

  @Test func zleParametryToFaultBezAuth() throws {
    var fmt = [UInt8](Fx.hex(Fx.params720))
    fmt[4] = 0x11
    for raw in [Fx.hex(Fx.params720).prefix(10), Data(fmt), Fx.hex(Fx.vPar800)] {
      let f = DUSB.fake()
      f.paramBytes = Data(raw)
      let (s, _) = make(f)
      #expect(try s.connect() == .fault(.protocolError("params")))
      #expect(f.count(.bulkWrite) == 0)
      #expect(f.outStream.isEmpty)
      #expect(!f.handleOpen)
    }
    let f = DUSB.fake()
    f.paramBytes = Fx.hex(Fx.params720).prefix(15)
    let (s, _) = make(f)
    try s.connect()
    #expect(s.lastError == .shortResponse(stage: "parameters", expected: 16, got: 15))
  }

  // MARK: uwierzytelnienie

  @Test func krotkieIZleOdpowiedziAuthToRecovering() throws {
    let cases: [(FakeUSBLink) -> Void] = [
      { $0.phase1Mode = .empty }, { $0.phase1Mode = .short(5) }, { $0.phase1Mode = .wrong },
      { $0.phase2Mode = .short(0) }, { $0.phase2Mode = .short(255) }, { $0.phase2Mode = .timeout },
    ]
    for configure in cases {
      let f = DUSB.fake()
      configure(f)
      let (s, _) = make(f)
      #expect(try s.connect() == .recovering(attempt: 1))
      #expect(!f.handleOpen)
    }
  }

  /// Zły padding bloku typu 1 (R03–R09) i s ≥ n (R13) przez cały automat → recovering z powodem RSA.
  @Test func zlyPaddingPrzezAutomat() throws {
    let abc = [UInt8](RSABlock.makeType1(payload: Data("ABC".utf8)))
    let blocks: [(Data, RSABlockError.Reason)] = [
      (RSABlock.makeType1(payload: Data(count: 246)), .psTooShort),
      (Data([0, 1, 0] + [UInt8](repeating: 0x11, count: 253)), .psTooShort),
      (RSABlock.makeType1(payload: Data("A".utf8), head: [0, 2]), .badHeader),
      (RSABlock.makeType1(payload: Data("A".utf8), head: [1, 1]), .badHeader),
      (Data([0, 1] + [UInt8](repeating: 0xFF, count: 254)), .noSeparator),
      (Data(abc[0..<10] + [0xFE] + abc[11...]), .psNotFF),
      (Data([0, 1] + [UInt8](repeating: 0xFF, count: 253) + [0]), .emptyPayload),
    ]
    for (block, reason) in blocks {
      let f = DUSB.fake()
      f.phase2Mode = .block(block)
      let (s, _) = make(f)
      #expect(try s.connect() == .recovering(attempt: 1), "\(reason)")
      #expect(s.lastError == .rsaBlock(reason))
      #expect(f.outStream.suffix(20) == Fx.hex(Fx.vAuthHost))
    }
    let f = DUSB.fake()
    f.phase2Mode = .signature(Fx.testKey.publicKey.modulus)  // s = n
    let (s, _) = make(f)
    try s.connect()
    #expect(s.lastError == .rsaBlock(.sigRange))
    #expect(DirectUSBSession.fault(for: .rsaBlock(.sigRange)) == .protocolError("rsa:SIG_RANGE"))
  }

  @Test func zlyKluczToFaultOdRazu() throws {
    let f = DUSB.fake()
    var c = DUSB.testAuth()
    c.publicKey = try RSAPublicKey(pem: Fx.test1024SPKIPEM)
    let s = DirectUSBSession(link: f, auth: c)
    #expect(try s.connect() == .fault(.protocolError("auth-config")))
    #expect(f.count(.bulkWrite) == 0)
  }

  // MARK: zapis klatki

  @Test func zapis0BNaglowkaToBladNiePetla() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 1)] = .zero
    let (s, _) = try connected(f)
    #expect(try s.sendFrame(jpeg) == .recovering(attempt: 1))
    #expect(s.lastError == .zeroWrite(stage: "frame_header", written: 0))
    #expect(f.count(.bulkWrite) == Self.authWrites + 1)
  }

  @Test func zapis0BWSrodkuJPEG() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 3)] = .zero
    let (s, _) = try connected(f)
    try s.sendFrame(jpeg)
    #expect(s.lastError == .zeroWrite(stage: "frame_payload", written: 16384))
    #expect(f.count(.bulkWrite) == Self.authWrites + 3)
    #expect(f.frames.isEmpty)
  }

  @Test func czesciowyZapisKontynuuje() throws {
    let f = DUSB.fake()
    f.faults[.init(.bulkWrite, Self.authWrites + 2)] = .partial(1000)
    let (s, _) = try connected(f)
    let authLen = f.outStream.count
    #expect(try s.sendFrame(jpeg) == .streaming)
    #expect(f.outStream.dropFirst(authLen) == (try FrameHeader.image(length: jpeg.count, frameID: 0).bytes) + jpeg)
    #expect(Array(f.outWrites.dropFirst(Self.authWrites)) == [20, 1000, 16384, 16384, 6232])
    #expect(f.frames.map(\.length) == [40_000])
  }

  /// Łączny budżet klatki (E-15): po pierwszym kawałku JPEG „mija” 3 s → timeout, bez dalszych zapisów.
  @Test func budzetKlatki() throws {
    let f = DUSB.fake()
    let clock = StepClock()
    let slow = SlowLink(f) { n in if n == Self.authWrites + 2 { clock.advance(ms: 3000) } }
    let (s, _) = make(f, clock: clock, link: slow)
    try s.connect()
    #expect(try s.sendFrame(jpeg) == .recovering(attempt: 1))
    #expect(s.lastError == .timeout(stage: "frame_payload", written: 16384))
    #expect(f.count(.bulkWrite) == Self.authWrites + 2)
  }

  @Test func klatkaOdrzuconaPrzedIO() throws {
    let f = DUSB.fake()
    let (s, _) = try connected(f)
    let writes = f.count(.bulkWrite)
    let cases: [(Data, String)] = [
      (Data(), "EMPTY"), (Data(count: 5 * 1024 * 1024), "TOO_LARGE"), (Data([0, 1, 2, 3, 0xFF, 0xD9]), "NO_SOI"),
      (jpeg.dropLast(2), "NO_EOI"),
    ]
    for (frame, reason) in cases {
      #expect(throws: DirectUSBError.frame(reason)) { try s.sendFrame(frame) }
    }
    #expect(s.state == .authenticated)
    #expect(f.count(.bulkWrite) == writes)
  }

  @Test func frameIDZawijaSie() throws {
    let f = DUSB.fake()
    let (s, _) = try connected(f)
    s.nextFrameID = 65534
    for _ in 0..<3 { try s.sendFrame(jpeg) }
    #expect(f.frames.map(\.frameID) == [65534, 65535, 0])
  }

  @Test func czasownikiPozaKolejnosciaBezIO() throws {
    let f = DUSB.fake()
    let (s, _) = make(f)
    #expect(throws: DirectUSBError.state(verb: "sendFrame", state: "absent")) { try s.sendFrame(self.jpeg) }
    #expect(throws: DirectUSBError.self) { try s.recover() }
    #expect(throws: DirectUSBError.self) { try s.retry() }
    #expect(f.calls.isEmpty)
    try s.connect()
    #expect(throws: DirectUSBError.state(verb: "connect", state: "authenticated")) { try s.connect() }
  }

  // MARK: close

  @Test func podwojneClose() throws {
    let f = DUSB.fake()
    let (s, log) = try connected(f)
    try s.sendFrame(jpeg)
    s.close()
    #expect(s.state == .absent)
    #expect(f.count(.close) == 1)
    let n = f.calls.count
    s.close()
    #expect(f.calls.count == n)
    #expect(log.states.filter { $0 == .absent }.count == 1)
    let g = DUSB.fake()
    let (fresh, _) = make(g)
    fresh.close()
    fresh.close()
    #expect(g.calls.isEmpty)  // bez otwartego uchwytu close nie dotyka USB
  }

  @Test func bledyBezTresci() throws {
    let f = DUSB.fake()
    f.phase1Mode = .wrong
    let (s, _) = make(f)
    try s.connect()
    let text = "\(s.state) \(String(describing: s.lastError))"
    #expect(text.contains("RESPONSE_MISMATCH"))
    #expect(!text.contains(Fx.toHex(f.outStream.dropFirst(20).prefix(8))))
  }
}

/// Opakowanie atrapy z hakiem po n-tym zapisie (zegar w teście budżetu klatki).
final class SlowLink: USBLink {
  let inner: FakeUSBLink
  let afterWrite: (Int) -> Void
  init(_ inner: FakeUSBLink, afterWrite: @escaping (Int) -> Void) {
    self.inner = inner
    self.afterWrite = afterWrite
  }
  func enumerate(vid: UInt16, pid: UInt16) -> [USBDeviceInfo] { inner.enumerate(vid: vid, pid: pid) }
  func open(_ device: USBDeviceInfo) throws { try inner.open(device) }
  func setConfiguration(_ value: UInt8) throws { try inner.setConfiguration(value) }
  func claim(interface: UInt8) throws { try inner.claim(interface: interface) }
  func controlIn(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: Int, timeoutMs: Int) throws -> Data {
    try inner.controlIn(requestType: requestType, request: request, value: value, index: index, length: length, timeoutMs: timeoutMs)
  }
  func bulkWrite(endpoint: UInt8, _ data: Data, timeoutMs: Int) throws -> Int {
    let n = try inner.bulkWrite(endpoint: endpoint, data, timeoutMs: timeoutMs)
    afterWrite(inner.count(.bulkWrite))
    return n
  }
  func bulkRead(endpoint: UInt8, length: Int, timeoutMs: Int) throws -> Data {
    try inner.bulkRead(endpoint: endpoint, length: length, timeoutMs: timeoutMs)
  }
  func close() { inner.close() }
}
