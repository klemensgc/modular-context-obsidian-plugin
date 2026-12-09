// Pomocniki testów DirectUSB (WP2-18), odpowiednik `research/tests/_support.py`: hex, RNG odtwarzający bajty
// z generatora wektorów, zegar krokowy, syntetyczny JPEG z markerów, atrapa w stanie „po parametrach”.
// Bez USB: wszystko na `FakeUSBLink`. Klucz testowy i klucz zastępczy z `Fx` (DirectUSBFixtures.swift) — żaden nie jest
// kluczem producenta.
import Foundation
@testable import MOCore

extension Fx {
  /// Hex → bajty (białe znaki pomijane, żeby wieloliniowe literały fixture'ów sklejały się same).
  static func hex(_ s: String) -> Data {
    let digits = s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init)
    precondition(digits.count % 2 == 0, "nieparzysta liczba cyfr hex")
    var out = Data(capacity: digits.count / 2)
    var i = 0
    while i < digits.count {
      out.append(UInt8(String(digits[i...i + 1]), radix: 16)!)
      i += 2
    }
    return out
  }

  static func toHex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

  // Test-only key, generated for fixtures.
  static let testKey: TestRSAPrivateKey = {
    // try!: stały fixture z generatora; błąd = zepsuty fixture, nie przypadek testowy.
    try! TestRSAPrivateKey(pkcs1DER: Data(base64Encoded: testPrivatePKCS1Base64.filter { !$0.isWhitespace })!)
  }()

  /// Klucz zastępczy producenta (publiczny, wygenerowany do fixture'ów): na nim wektory faz 1 i 2 zamiast klucza producenta.
  static let standIn: RSAPublicKey = {
    // try!: stały fixture z generatora; błąd = zepsuty fixture, nie przypadek testowy.
    try! RSAPublicKey(pem: standInSPKIPEM)
  }()
}

/// RNG jak `fixed_rng` z `test_auth.py`: pierwsze wywołanie = wyzwanie, kolejne odtwarzają strumień PS z generatora.
final class ReplayRNG {
  let challenge: Data
  private var stream: [UInt8]
  private(set) var calls = 0

  init(challenge: Data, stream: Data) {
    self.challenge = challenge
    self.stream = [UInt8](stream)
  }

  func bytes(_ n: Int) -> Data {
    calls += 1
    if calls == 1 {
      precondition(n == challenge.count, "pierwsze wywołanie RNG to wyzwanie")
      return challenge
    }
    precondition(stream.count >= n, "strumień RNG z generatora za krótki")
    let out = Data(stream.prefix(n))
    stream.removeFirst(n)
    return out
  }

  func config(key: RSAPublicKey) -> AuthConfig {
    let len = challenge.count
    return AuthConfig(publicKey: key, randomBytes: { [self] n in self.bytes(n) }, randomLength: { _ in len })
  }
}

/// Deterministyczny RNG (xorshift) dla atrapy: wyzwanie i PS bez systemowej losowości.
final class SeededRNG {
  private var x: UInt64
  init(_ seed: UInt64) { x = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
  func next() -> UInt8 {
    x ^= x << 13
    x ^= x >> 7
    x ^= x << 17
    return UInt8(truncatingIfNeeded: x >> 24)
  }
  func bytes(_ n: Int) -> Data { Data((0..<max(0, n)).map { _ in next() }) }
}

/// Zegar monotoniczny przesuwany ręcznie albo o `step` s przy każdym odczycie (`StepClock`).
final class StepClock {
  var t: Double
  let step: Double
  init(start: Double = 1000, step: Double = 0) {
    t = start
    self.step = step
  }
  func now() -> Double {
    let v = t
    t += step
    return v
  }
  func advance(ms: Double) { t += ms / 1000 }
}

enum DUSB {
  /// Konfiguracja auth z kluczem TESTOWYM i deterministycznym RNG (`FakeTransport.auth_config`).
  static func testAuth(seed: UInt64 = 1234, length: Int? = nil, mode: AuthConfig.Phase1Mode = .exact) -> AuthConfig {
    let rng = SeededRNG(seed)
    return AuthConfig(
      publicKey: Fx.testKey.publicKey, randomBytes: { rng.bytes($0) },
      randomLength: { r in length ?? (r.lowerBound + Int(rng.next()) % (r.upperBound - r.lowerBound + 1)) },
      phase1Mode: mode)
  }

  static func fake() -> FakeUSBLink { FakeUSBLink(paramBytes: Fx.hex(Fx.params720), key: Fx.testKey) }

  /// Syntetyczny JPEG z markerów (`make_jpeg`): SOI, APP0, SOF, SOS, dane bez 0xFF, EOI; `size` = dokładna długość.
  static func jpeg(width: Int = 720, height: Int = 720, size: Int = 10_000) -> Data {
    var out: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
    out += [0xFF, 0xC0, 0x00, 0x11, 8, UInt8(height >> 8), UInt8(height & 0xFF), UInt8(width >> 8), UInt8(width & 0xFF), 3]
    out += [1, 0x22, 0, 2, 0x11, 0, 3, 0x11, 0]
    out += [0xFF, 0xDA, 0x00, 0x0C, 3, 1, 0, 2, 0, 3, 0, 0x00, 0x3F, 0x00]
    let dataLen = size - out.count - 2
    precondition(dataLen >= 0, "size za mały")
    out += (0..<dataLen).map { UInt8(($0 * 7 + 1) % 0xFE) }
    out += [0xFF, 0xD9]
    return Data(out)
  }
}
