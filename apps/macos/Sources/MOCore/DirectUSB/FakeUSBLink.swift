// DirectUSB · atrapa modułu na poziomie `USBLink` (D3 v2 §8.4, §14.2; WP2-18). Lustro `research/protocol/fake.py`
// (`FakeDevice` + `FakeBackend`): udaje 33c3:0e05 wg E03/E04/E05 — iface 0 vendor bulk OUT 0x01 / IN 0x81,
// odpowiedź parametrów podana przez test (160 B w kształcie E04, w `Tests/MOCoreTests/Fixtures`), po swojej stronie
// parsuje strumień OUT: komendy auth, szyfrogram (odszyfrowany KLUCZEM TESTOWYM — nie kluczem producenta, którego
// nikt nie ma), ładunek fazy 2 i ramki obrazu. Domyślnie zachowuje się jak zmierzony egzemplarz: AUTH_DEV bez
// `setConfiguration` albo bez odczytu parametrów w tej samej sesji → brak odpowiedzi (timeout IN, E05 próba 1).
// Bez wątków i bez sleep: błędy wstrzykiwane (`faults` dla n-tego wywołania, `failAlways` dla każdego).
import Foundation
import Security

/// Para kluczy TESTOWYCH dla atrapy (prywatny PKCS#1 DER z fixture'a). Operacja prywatna przez SecKey
/// (`.rsaEncryptionRaw`): szybka i niezależna od arytmetyki `RSABlock`, więc test sprawdza ją krzyżowo.
public struct TestRSAPrivateKey: @unchecked Sendable {
  let key: SecKey
  public let publicKey: RSAPublicKey

  public init(pkcs1DER: Data) throws {
    let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
    var err: Unmanaged<CFError>?
    guard let k = SecKeyCreateWithData(pkcs1DER as CFData, attrs as CFDictionary, &err),
      let pub = SecKeyCopyPublicKey(k),
      let ext = SecKeyCopyExternalRepresentation(pub, &err) as Data?
    else { throw DirectUSBError.config("klucz testowy: SecKey odrzucił DER") }
    key = k
    publicKey = try RSAPublicKey(pkcs1DER: ext)
  }

  /// x^d mod n (big-endian, 256 B); nil, gdy SecKey odrzuci wejście (np. x ≥ n przy obcym szyfrogramie).
  public func privateOperation(_ x: Data) -> Data? {
    var err: Unmanaged<CFError>?
    return SecKeyCreateDecryptedData(key, .rsaEncryptionRaw, x as CFData, &err) as Data?
  }
}

public final class FakeUSBLink: USBLink {
  public enum Fault: Equatable, Sendable {
    case timeout, zero, partial(Int), gone, exclusive, accessDenied, stall, error
    var code: Int32? {
      switch self {
      case .timeout: return IOReturnCode.timeout
      case .gone: return IOReturnCode.noDevice
      case .exclusive: return IOReturnCode.exclusiveAccess
      case .accessDenied: return IOReturnCode.notPrivileged
      case .stall: return IOReturnCode.pipeStalled
      case .error: return IOReturnCode.ioError
      case .zero, .partial: return nil
      }
    }
  }

  public struct FaultKey: Hashable, Sendable {
    public let op: USBLinkOp
    public let nth: Int
    public init(_ op: USBLinkOp, _ nth: Int) {
      self.op = op
      self.nth = nth
    }
  }

  /// Zachowanie fazy 1 (odpowiedź na AUTH_DEV).
  public enum Phase1Mode: Equatable, Sendable { case echo, short(Int), wrong, long(Int), empty, timeout }
  /// Zachowanie fazy 2 (odpowiedź na AUTH_HOST): poprawny podpis ładunku, podpis dowolnego bloku, surowe bajty.
  public enum Phase2Mode: Equatable, Sendable {
    case valid(payload: Data)
    case block(Data)
    case signature(Data)
    case short(Int)
    case timeout
  }

  public struct Frame: Equatable, Sendable {
    public let frameID: UInt16
    public let length: Int
    public let mediaFormat: UInt16
    public let eMagic: UInt32
    var received = 0
  }

  // MARK: konfiguracja urządzenia

  public var info: USBDeviceInfo
  public var paramBytes: Data
  public var key: TestRSAPrivateKey?
  public var phase1Mode: Phase1Mode = .echo
  public var phase2Mode: Phase2Mode
  /// Błąd dla n-tego wywołania operacji (liczone od 1, przez cały czas życia atrapy, także po ponownym `open`).
  public var faults: [FaultKey: Fault] = [:]
  /// Błąd dla każdego wywołania operacji (np. trwałe zerwanie: każde `bulkWrite` → timeout).
  public var failAlways: [USBLinkOp: Fault] = [:]
  /// Interfejs 0 trzymany przez inny proces → `claim` rzuca `kIOReturnExclusiveAccess`.
  public var heldByOther = false
  public var requiresConfiguration = true
  public var requiresParamsBeforeAuth = true

  // MARK: stan urządzenia i obserwowalność

  public private(set) var plugged = true
  public private(set) var handleOpen = false
  public private(set) var configured: UInt8?
  public private(set) var claimed: UInt8?
  public private(set) var paramsRead = false
  public private(set) var calls: [USBLinkOp] = []
  public private(set) var outStream = Data()
  public private(set) var outWrites: [Int] = []
  public private(set) var outEndpoints: Set<UInt8> = []
  public private(set) var inEndpoints: Set<UInt8> = []
  public private(set) var frames: [Frame] = []
  public private(set) var desync = false
  public private(set) var authComplete = false
  public private(set) var authFailed = false
  public private(set) var lastChallengeLength: Int?
  public private(set) var controlInRequests: [[Int]] = []
  private var counts: [USBLinkOp: Int] = [:]
  private var pending: [UInt8] = []
  private enum Expect { case idle, cipher, payload, frame }
  private var expect: Expect = .idle
  private var frame: Frame?
  private var expectedPayload: Data?
  private var inQueue: [Data] = []

  public init(
    paramBytes: Data, key: TestRSAPrivateKey?,
    info: USBDeviceInfo = USBDeviceInfo(registryID: 0x1000_0001, vid: 0x33C3, pid: 0x0E05, bcdDevice: 0x0200, locationID: 0x0210_0000),
    phase2Payload: Data = Data((0..<32).map { UInt8(($0 * 37 + 11) & 0xFF) })
  ) {
    self.paramBytes = paramBytes
    self.key = key
    self.info = info
    self.phase2Mode = .valid(payload: phase2Payload)
  }

  public func count(_ op: USBLinkOp) -> Int { counts[op] ?? 0 }

  /// Odłączenie kabla: kolejne operacje → `kIOReturnNoDevice`, enumeracja pusta.
  public func unplug() { plugged = false }
  /// Ponowne podłączenie: urządzenie w stanie po zasileniu (nowa sesja wymaga konfiguracji, parametrów i auth).
  public func replug() {
    plugged = true
    resetSession()
  }

  private func resetSession() {
    configured = nil
    claimed = nil
    paramsRead = false
    authComplete = false
    authFailed = false
    pending = []
    expect = .idle
    frame = nil
    expectedPayload = nil
    inQueue = []
  }

  private func enter(_ op: USBLinkOp) -> Fault? {
    calls.append(op)
    let n = (counts[op] ?? 0) + 1
    counts[op] = n
    return faults[FaultKey(op, n)] ?? failAlways[op]
  }

  private func raise(_ f: Fault?, _ op: USBLinkOp) throws {
    guard let f, let code = f.code else { return }
    if f == .gone { plugged = false }
    throw USBLinkError(op, code)
  }

  private func alive(_ op: USBLinkOp) throws {
    guard plugged else { throw USBLinkError(op, IOReturnCode.noDevice) }
  }

  // MARK: USBLink

  public func enumerate(vid: UInt16, pid: UInt16) -> [USBDeviceInfo] {
    calls.append(.enumerate)
    counts[.enumerate, default: 0] += 1
    return plugged && info.vid == vid && info.pid == pid ? [info] : []
  }

  public func open(_ device: USBDeviceInfo) throws {
    try raise(enter(.open), .open)
    try alive(.open)
    guard device.registryID == info.registryID else { throw USBLinkError(.open, IOReturnCode.noDevice) }
    resetSession()
    handleOpen = true
  }

  public func setConfiguration(_ value: UInt8) throws {
    try raise(enter(.setConfiguration), .setConfiguration)
    try alive(.setConfiguration)
    guard handleOpen else { throw USBLinkError(.setConfiguration, IOReturnCode.notOpen) }
    configured = value
  }

  public func claim(interface: UInt8) throws {
    try raise(enter(.claim), .claim)
    try alive(.claim)
    guard handleOpen else { throw USBLinkError(.claim, IOReturnCode.notOpen) }
    if heldByOther { throw USBLinkError(.claim, IOReturnCode.exclusiveAccess) }
    guard interface == 0 || interface == 1 else { throw USBLinkError(.claim, IOReturnCode.error) }
    claimed = interface
  }

  public func controlIn(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: Int, timeoutMs: Int)
    throws -> Data
  {
    try raise(enter(.controlIn), .controlIn)
    try alive(.controlIn)
    controlInRequests.append([Int(requestType), Int(request), Int(value), Int(index), length])
    guard handleOpen else { throw USBLinkError(.controlIn, IOReturnCode.notOpen) }
    guard requestType == 0xC0, request == 0, value == 0, index == 0 else { throw USBLinkError(.controlIn, IOReturnCode.pipeStalled) }
    paramsRead = true
    return Data(paramBytes.prefix(length))
  }

  public func bulkWrite(endpoint: UInt8, _ data: Data, timeoutMs: Int) throws -> Int {
    let f = enter(.bulkWrite)
    try raise(f, .bulkWrite)
    try alive(.bulkWrite)
    guard handleOpen, claimed == 0, endpoint == 0x01 else { throw USBLinkError(.bulkWrite, IOReturnCode.error) }
    var bytes = [UInt8](data)
    if f == .zero { return 0 }
    if case .partial(let k)? = f { bytes = Array(bytes.prefix(k)) }
    outEndpoints.insert(endpoint)
    onOut(bytes)
    return bytes.count
  }

  public func bulkRead(endpoint: UInt8, length: Int, timeoutMs: Int) throws -> Data {
    try raise(enter(.bulkRead), .bulkRead)
    try alive(.bulkRead)
    guard handleOpen, claimed == 0, endpoint == 0x81 else { throw USBLinkError(.bulkRead, IOReturnCode.error) }
    inEndpoints.insert(endpoint)
    guard !inQueue.isEmpty else { throw USBLinkError(.bulkRead, IOReturnCode.timeout) }
    return Data(inQueue.removeFirst().prefix(length))
  }

  public func close() {
    calls.append(.close)
    counts[.close, default: 0] += 1
    handleOpen = false
    claimed = nil
  }

  // MARK: strona urządzenia: parser OUT

  private func queuePhase1(_ cipher: Data) {
    guard let key, let block = key.privateOperation(cipher), let challenge = RSABlock.parseType2(block) else {
      authFailed = true
      return
    }
    lastChallengeLength = challenge.count
    if requiresConfiguration && configured == nil { return }  // E05 próba 1: „zimny” AUTH_DEV → cisza
    if requiresParamsBeforeAuth && !paramsRead { return }
    switch phase1Mode {
    case .echo: inQueue.append(challenge)
    case .short(let n): inQueue.append(Data(challenge.prefix(n)))
    case .wrong: inQueue.append(Data(challenge.map { $0 ^ 0x5A }))
    case .long(let n): inQueue.append(challenge + Data(repeating: 0xAA, count: n))
    case .empty: inQueue.append(Data())
    case .timeout: break
    }
  }

  private func sign(_ block: Data) -> Data? { key?.privateOperation(block) }

  private func queuePhase2() {
    expectedPayload = nil
    switch phase2Mode {
    case .valid(let payload):
      if let s = sign(RSABlock.makeType1(payload: payload)) {
        inQueue.append(s)
        expectedPayload = payload
      }
    case .block(let block):
      if let s = sign(block) { inQueue.append(s) }
      expectedPayload = try? RSABlock.parseType1(block, allowEmptyPayload: true)
    case .signature(let s): inQueue.append(s)
    case .short(let n): inQueue.append(Data((0..<n).map { UInt8(($0 * 13 + 5) & 0xFF) }))
    case .timeout: break
    }
    if let p = expectedPayload, p.isEmpty {
      authComplete = true
      expect = .idle
    } else {
      expect = expectedPayload == nil ? .idle : .payload
    }
  }

  private func onOut(_ data: [UInt8]) {
    outStream.append(contentsOf: data)
    outWrites.append(data.count)
    pending += data
    while true {  // każda iteracja zużywa ≥ 1 B albo kończy pętlę
      switch expect {
      case .idle:
        guard pending.count >= DirectUSBWire.headerLength,
          let h = try? FrameHeader(decoding: Data(pending.prefix(DirectUSBWire.headerLength)))
        else { return }
        pending.removeFirst(DirectUSBWire.headerLength)
        if h.authKind == .dev {
          expect = .cipher
        } else if h.authKind == .host {
          queuePhase2()
        } else if h.isImage && authComplete && h.length > 0 {
          frame = Frame(frameID: h.frameID, length: Int(h.length), mediaFormat: h.mediaFormat, eMagic: h.eMagic)
          expect = .frame
        } else {
          desync = true
          pending = []
          return
        }
      case .cipher:
        guard pending.count >= DirectUSBWire.rsaSize else { return }
        let cipher = Data(pending.prefix(DirectUSBWire.rsaSize))
        pending.removeFirst(DirectUSBWire.rsaSize)
        expect = .idle
        queuePhase1(cipher)
      case .payload:
        let need = expectedPayload?.count ?? 0
        guard pending.count >= need else { return }
        let got = Data(pending.prefix(need))
        pending.removeFirst(need)
        expect = .idle
        if got == expectedPayload { authComplete = true } else { authFailed = true }
      case .frame:
        guard !pending.isEmpty, var f = frame else { return }
        let take = min(f.length - f.received, pending.count)
        pending.removeFirst(take)
        f.received += take
        if f.received == f.length {
          frames.append(f)
          frame = nil
          expect = .idle
        } else {
          frame = f
        }
      }
    }
  }
}
