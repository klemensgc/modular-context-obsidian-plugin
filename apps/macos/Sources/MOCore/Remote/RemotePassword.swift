// Hasło zdalnego dostępu (WP-REMOTE, PLAN §5.4 i §6 „Hasło”): ustawiane WYŁĄCZNIE w aplikacji na Macu; w rekordzie
// leży weryfikator PBKDF2-HMAC-SHA256 (600 000 iteracji, sól 16 B, wynik 32 B), czyste hasło nie trafia nigdzie —
// ani do pęku kluczy, ani do pliku, logu czy ramki. Hasło liczone jako bajty UTF-8 po normalizacji NFC, bez
// przycinania (spacja na końcu jest częścią hasła). Usługa sprawdza je tym samym algorytmem (`crypto.pbkdf2`).
import CommonCrypto
import Foundation

public enum RemotePasswordProblem: String, Error, Equatable, Sendable {
  case tooShort = "too-short"
  case kdfFailed = "kdf-failed"
}

public enum RemotePassword {
  public static let alg = "pbkdf2-sha256"
  public static let iterations = 600_000
  public static let saltBytes = 16
  public static let hashBytes = 32
  /// Najmniej znaków (grafemów po NFC).
  public static let minLength = 10

  /// Postać kanoniczna: NFC, bez przycinania.
  public static func normalized(_ password: String) -> String { password.precomposedStringWithCanonicalMapping }

  public static func validate(_ password: String) -> RemotePasswordProblem? {
    normalized(password).count >= minLength ? nil : .tooShort
  }

  /// PBKDF2-HMAC-SHA256 (CommonCrypto). nil przy błędzie biblioteki.
  public static func derive(_ password: String, salt: Data, iterations: Int = iterations) -> Data? {
    let pw = Array(normalized(password).utf8)
    var out = [UInt8](repeating: 0, count: hashBytes)
    let rc: Int32 = pw.withUnsafeBufferPointer { p in
      salt.withUnsafeBytes { s in
        p.baseAddress!.withMemoryRebound(to: Int8.self, capacity: max(pw.count, 1)) { pp in
          CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pp, pw.count,
                               s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                               CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &out, hashBytes)
        }
      }
    }
    return rc == kCCSuccess ? Data(out) : nil
  }

  /// Weryfikator do rekordu. `salt` nil = 16 losowych bajtów (podanie soli tylko w testach wektorów).
  public static func makeVerifier(_ password: String, now: Int64, salt: Data? = nil) -> Result<RemotePasswordVerifier, RemotePasswordProblem> {
    if let p = validate(password) { return .failure(p) }
    let s = salt ?? remoteRandomBytes(saltBytes)
    guard let h = derive(password, salt: s) else { return .failure(.kdfFailed) }
    return .success(RemotePasswordVerifier(alg: alg, iter: iterations, salt: B64URL.encode(s), hash: B64URL.encode(h), setAt: now))
  }

  /// Sprawdzenie hasła względem weryfikatora (aplikacja tego nie potrzebuje w kroku 1; test zgodności z usługą).
  public static func verify(_ password: String, _ v: RemotePasswordVerifier) -> Bool {
    guard v.alg == alg, v.iter > 0, let s = B64URL.decode(v.salt), let want = B64URL.decode(v.hash),
          let got = derive(password, salt: s, iterations: v.iter), got.count == want.count else { return false }
    var diff: UInt8 = 0
    for (a, b) in zip(got, want) { diff |= a ^ b }
    return diff == 0
  }

  /// Krótka lista neutralnych słów (64 = 6 bitów na słowo; 4 słowa + 2 cyfry ≈ 30,6 bita — przy limicie prób
  /// usługi: 5 porażek / 15 min, blokada po 20).
  public static let words: [String] = [
    "amber", "anchor", "apple", "arrow", "basket", "beach", "birch", "bridge", "candle", "canyon", "cedar", "cloud",
    "coral", "cotton", "crane", "delta", "desert", "dune", "ember", "falcon", "fern", "field", "forest", "garden",
    "glacier", "harbor", "hazel", "island", "ivory", "jasmine", "lagoon", "lantern", "lemon", "maple", "meadow", "meteor",
    "mint", "mountain", "nectar", "oak", "ocean", "olive", "orbit", "otter", "pebble", "pepper", "pine", "planet",
    "prairie", "quartz", "rain", "river", "saddle", "salt", "shadow", "silver", "spruce", "stone", "summit", "thunder",
    "tulip", "valley", "willow", "zephyr",
  ]

  /// „cztery słowa i dwie cyfry”, np. `maple otter quartz river 42` (≥ 10 znaków zawsze).
  public static func generate<G: RandomNumberGenerator>(using g: inout G) -> String {
    let w = (0..<4).map { _ in words[Int.random(in: 0..<words.count, using: &g)] }
    let n = Int.random(in: 0...99, using: &g)
    return (w + [String(format: "%02d", n)]).joined(separator: " ")
  }

  public static func generate() -> String {
    var g = SystemRandomNumberGenerator()
    return generate(using: &g)
  }
}
