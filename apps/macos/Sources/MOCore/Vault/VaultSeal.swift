// Sejf: pieczęć wartości w drodze aplikacja → `mo` (kontrakt §6). X25519 → HKDF-SHA256 (salt = pub ‖ epk,
// info = "modularos/secrets/use/v1", 32 B) → AES-256-GCM (aad = UTF-8 `useId`), `box` = szyfrogram ‖ znacznik.
// Plaintext = UTF-8 JSON `{"v":1,"values":[…]}` w kolejności `items`. Jawny tekst zerowany po zapieczętowaniu
// (na tyle, na ile pozwala `Data`).
import CryptoKit
import Foundation

public enum VaultSealError: Error, Equatable { case badKey, zeroShared, encode, seal }

public struct VaultSealed: Equatable, Sendable {
  public var epk: String
  public var nonce: String
  public var box: String
}

public enum VaultSeal {
  public static let info = Data("modularos/secrets/use/v1".utf8)

  public static func seal(values: [String], pub: String, useId: String,
                          ephemeral: Curve25519.KeyAgreement.PrivateKey = .init(),
                          nonce: Data? = nil) throws -> VaultSealed {
    guard let pubRaw = B64URL.decode(pub), pubRaw.count == 32,
          let moKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: pubRaw)
    else { throw VaultSealError.badKey }
    let shared = try ephemeral.sharedSecretFromKeyAgreement(with: moKey)
    let isZero = shared.withUnsafeBytes { $0.allSatisfy { $0 == 0 } }
    guard !isZero else { throw VaultSealError.zeroShared }
    let epk = ephemeral.publicKey.rawRepresentation
    let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: pubRaw + epk, sharedInfo: info, outputByteCount: 32)
    var plain = try plaintext(values)
    defer { plain.resetBytes(in: 0..<plain.count) }
    let n = try AES.GCM.Nonce(data: nonce ?? Data(AES.GCM.Nonce()))
    guard let box = try? AES.GCM.seal(plain, using: key, nonce: n, authenticating: Data(useId.utf8)) else { throw VaultSealError.seal }
    return VaultSealed(epk: B64URL.encode(epk), nonce: B64URL.encode(Data(n)), box: B64URL.encode(box.ciphertext + box.tag))
  }

  /// Bajt w bajt jak `JSON.stringify({v:1, values})` po stronie `mo` (kolejność kluczy, ucieczki jak w ECMA-262).
  static func plaintext(_ values: [String]) throws -> Data {
    var out = "{\"v\":1,\"values\":["
    for (i, v) in values.enumerated() {
      if i > 0 { out += "," }
      out += "\""
      for u in v.unicodeScalars {
        switch u {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default:
          if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
        }
      }
      out += "\""
    }
    out += "]}"
    return Data(out.utf8)
  }

  /// Otwarcie (tylko testy i diagnostyka zgodności — aplikacja nigdy nie otwiera cudzych pieczęci).
  public static func open(box: String, epk: String, nonce: String, useId: String,
                          moPrivate: Curve25519.KeyAgreement.PrivateKey) throws -> [String] {
    guard let e = B64URL.decode(epk), let n = B64URL.decode(nonce), let b = B64URL.decode(box), b.count >= 16,
          let ek = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: e) else { throw VaultSealError.badKey }
    let shared = try moPrivate.sharedSecretFromKeyAgreement(with: ek)
    let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: moPrivate.publicKey.rawRepresentation + e,
                                             sharedInfo: info, outputByteCount: 32)
    let sb = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: n), ciphertext: b.dropLast(16), tag: b.suffix(16))
    let plain = try AES.GCM.open(sb, using: key, authenticating: Data(useId.utf8))
    struct P: Decodable { let v: Int; let values: [String] }
    return try JSONDecoder().decode(P.self, from: plain).values
  }
}
