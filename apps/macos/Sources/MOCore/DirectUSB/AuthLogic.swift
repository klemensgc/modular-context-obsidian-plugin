// DirectUSB · uwierzytelnienie hosta i urządzenia (D3 v2 §8.4 pkt 4, K0-35/K0-35a; WP2-18). Lustro
// `research/protocol/auth.py`; wszystko bulk, nic control transferem. Kroki (numery = kontrakt testów):
//   faza 1 (AUTH_DEV):  1 wyzwanie L ∈ [1, 244]  2 RSA PKCS#1 v1.5 typ 2 kluczem producenta → 256 B
//                       3 OUT komenda 20 B  4 OUT szyfrogram 256 B  5 IN ≤ 256 B  6 porównanie z wyzwaniem
//   faza 2 (AUTH_HOST): 7 OUT komenda 20 B  8 IN 256 B  9 s^e mod n (s < n) → blok typu 1  10 OUT ładunek
// Po kroku 10 nic się nie czyta (urządzenie niczego nie potwierdza; sukces widać dopiero po klatce).
// Warunek z pomiaru E05: w tej samej sesji wcześniej `setConfiguration(1)` i odczyt parametrów — pilnuje tego
// `DirectUSBSession`, nie ta funkcja. Jedna próba, każdy błąd = wyjątek (bez ponowień, bez resetu).
// Odstępstwo od D3 §8.4 pkt 4 (`SecKeyCreateEncryptedData(.rsaEncryptionPKCS1)`): szyfrowanie własne
// (`RSAPublicKey.encryptPKCS1v15`, ten sam algorytm co ścieżka „stdlib” badań) — deterministyczne wektory bajt w bajt
// z `research/protocol`, jedna arytmetyka dla obu faz i bez importu SPKI do SecKey; zgodność ze standardem
// sprawdza test odszyfrowaniem przez SecKey (AuthLogicTests).
import Foundation

/// Wąski interfejs bulk dla uwierzytelnienia (`BulkIO` z badań): write(dane, limit ms) → bajty, read(n, limit ms) → dane.
public struct AuthIO {
  public var write: (Data, Int) throws -> Int
  public var read: (Int, Int) throws -> Data

  public init(write: @escaping (Data, Int) throws -> Int, read: @escaping (Int, Int) throws -> Data) {
    self.write = write
    self.read = read
  }
}

public struct AuthConfig {
  public enum Phase1Mode: String, Sendable {
    /// Odpowiedź == wyzwanie (pomiar E05: 4/4 dokładnie).
    case exact
    /// Diagnostyczny (jak ts:147): odpowiedź zaczyna się od wyzwania.
    case prefix
  }

  public var publicKey: RSAPublicKey
  public var challengeRange: ClosedRange<Int>
  /// Bajty losowe: najpierw wyzwanie, potem PS szyfrowania (jak `rng_bytes` w badaniach).
  public var randomBytes: (Int) -> Data
  /// Długość wyzwania z zakresu.
  public var randomLength: (ClosedRange<Int>) -> Int
  public var phase1Mode: Phase1Mode
  public var allowEmptyPayload: Bool
  public var timeoutMs: Int
  public var deadlineMs: Int

  public init(
    publicKey: RSAPublicKey = .vendor, challengeRange: ClosedRange<Int> = DirectUSBWire.challengeRange,
    randomBytes: @escaping (Int) -> Data = AuthConfig.systemRandomBytes,
    randomLength: @escaping (ClosedRange<Int>) -> Int = { Int.random(in: $0) },
    phase1Mode: Phase1Mode = .exact, allowEmptyPayload: Bool = false, timeoutMs: Int = 1000, deadlineMs: Int = 5000
  ) {
    self.publicKey = publicKey
    self.challengeRange = challengeRange
    self.randomBytes = randomBytes
    self.randomLength = randomLength
    self.phase1Mode = phase1Mode
    self.allowEmptyPayload = allowEmptyPayload
    self.timeoutMs = timeoutMs
    self.deadlineMs = deadlineMs
  }

  /// Klucz producenta, losowe wyzwanie z kryptograficznego RNG systemu.
  public static var vendor: AuthConfig { AuthConfig() }

  /// `SystemRandomNumberGenerator` (na macOS kryptograficzny: arc4random).
  public static let systemRandomBytes: (Int) -> Data = { n in
    var g = SystemRandomNumberGenerator()
    return Data((0..<max(0, n)).map { _ in UInt8.random(in: 0...255, using: &g) })
  }
}

/// Raport bez treści: same długości i czas.
public struct AuthReport: Equatable, Sendable {
  public let challengeLength: Int
  public let phase1ResponseLength: Int
  public let signatureLength: Int
  public let payloadLength: Int
  public let elapsedMs: Double
  /// Zawsze false: urządzenie niczego nie potwierdza po fazie 2.
  public let phase2Acknowledged: Bool
}

public enum AuthLogic {
  static func validate(_ c: AuthConfig) throws {
    guard c.challengeRange.lowerBound >= 1, c.challengeRange.upperBound <= DirectUSBWire.challengeAbsoluteMax else {
      throw DirectUSBError.config("challenge_range=\(c.challengeRange) poza 1..\(DirectUSBWire.challengeAbsoluteMax)")
    }
    guard c.timeoutMs >= 1 else { throw DirectUSBError.config("timeout_ms=\(c.timeoutMs) (wymagane >= 1)") }
    guard c.deadlineMs >= 1 else { throw DirectUSBError.config("deadline_ms=\(c.deadlineMs) (wymagane >= 1)") }
  }

  /// Długość wyzwania z `randomLength`, sprawdzona względem zakresu.
  public static func challengeLength(_ c: AuthConfig) throws -> Int {
    let n = c.randomLength(c.challengeRange)
    guard c.challengeRange.contains(n) else { throw DirectUSBError.config("rng_len zwrócił \(n) spoza \(c.challengeRange)") }
    return n
  }

  /// Pełne uwierzytelnienie (kroki 1–10). Błędy konfiguracji i rozmiaru klucza — przed jakimkolwiek I/O.
  @discardableResult
  public static func run(_ io: AuthIO, config c: AuthConfig = .vendor, clock: @escaping DirectUSBClock = DirectUSBClocks.monotonic)
    throws -> AuthReport
  {
    try validate(c)
    guard c.publicKey.sizeBytes == DirectUSBWire.rsaSize else {
      throw DirectUSBError.auth(phase: 1, reason: "KEY_SIZE")
    }
    let t0 = clock()
    let deadline = DirectUSBDeadline(clock: clock, budgetMs: c.deadlineMs)

    // 1–2
    let length = try challengeLength(c)
    let challenge = c.randomBytes(length)
    guard challenge.count == length else {
      throw DirectUSBError.config("rng_bytes zwrócił \(challenge.count) B zamiast \(length) B")
    }
    let encrypted = try c.publicKey.encryptPKCS1v15(challenge, randomBytes: c.randomBytes)
    guard encrypted.count == DirectUSBWire.rsaSize else { throw DirectUSBError.auth(phase: 1, reason: "KEY_SIZE") }

    // 3–6
    try write(io, FrameHeader.authCommand(DirectUSBWire.authDevCommand).bytes, "auth1_write_cmd", deadline, c)
    try write(io, encrypted, "auth1_write_block", deadline, c)
    let resp = try read(io, DirectUSBWire.rsaSize, "auth1_read", deadline, c)
    guard resp.count >= length else { throw DirectUSBError.shortResponse(stage: "auth1", expected: length, got: resp.count) }
    let ok = c.phase1Mode == .exact ? resp == challenge : resp.prefix(length) == challenge
    guard ok else { throw DirectUSBError.auth(phase: 1, reason: "RESPONSE_MISMATCH") }

    // 7–10
    try write(io, FrameHeader.authCommand(DirectUSBWire.authHostCommand).bytes, "auth2_write_cmd", deadline, c)
    let signature = try read(io, DirectUSBWire.rsaSize, "auth2_read", deadline, c)
    guard signature.count == DirectUSBWire.rsaSize else {
      throw DirectUSBError.shortResponse(stage: "auth2", expected: DirectUSBWire.rsaSize, got: signature.count)
    }
    let payload: Data
    do {
      payload = try c.publicKey.recoverType1(signature, allowEmptyPayload: c.allowEmptyPayload)
    } catch let e as RSABlockError {
      throw DirectUSBError.rsaBlock(e.reason)
    }
    try write(io, payload, "auth2_write_payload", deadline, c)

    return AuthReport(
      challengeLength: length, phase1ResponseLength: resp.count, signatureLength: signature.count,
      payloadLength: payload.count, elapsedMs: (clock() - t0) * 1000, phase2Acknowledged: false)
  }

  static func checkDeadline(_ d: DirectUSBDeadline) throws {
    if d.remainingMs() <= 0 { throw DirectUSBError.timeout(stage: "auth_deadline", written: 0) }
  }

  static func write(_ io: AuthIO, _ data: Data, _ stage: String, _ d: DirectUSBDeadline, _ c: AuthConfig) throws {
    try checkDeadline(d)
    guard !data.isEmpty else { return }  // pusty ładunek (tylko z allowEmptyPayload): jak upstream — brak zapisu
    try directUSBWriteAll(data, chunk: data.count, timeoutMs: c.timeoutMs, deadline: d, stage: stage, write: io.write)
  }

  static func read(_ io: AuthIO, _ length: Int, _ stage: String, _ d: DirectUSBDeadline, _ c: AuthConfig) throws -> Data {
    try checkDeadline(d)
    guard let t = d.opTimeout(c.timeoutMs) else { throw DirectUSBError.timeout(stage: "auth_deadline", written: 0) }
    let data: Data
    do {
      data = try io.read(length, t)
    } catch let e as USBLinkError {
      throw DirectUSBError.link(e, stage: stage, written: 0)
    }
    guard data.count <= length else {
      throw DirectUSBError.backendContract(stage: stage, detail: "odczyt zwrócił \(data.count) B > \(length) B")
    }
    return data
  }
}
