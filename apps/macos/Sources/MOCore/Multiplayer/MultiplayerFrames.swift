// Ramki Multiplayera aplikacja → usługa agentów na stdin (ta sama rura co `remote.hello`, NIE `host.sock`).
// Kontrakt po stronie usługi: `core/packages/daemon/src/multiplayer/frames.ts` (`parseMultiplayerFrame`,
// `parseMultiplayerKeyFrame`) i `multiplayer/signer.ts` (`signerFromJwk`).
//
//   · `{t:"multiplayer.key", v:1, jwk:{kty:"EC", crv:"P-256", x, y, d}}` — klucz instalacji z pęku kluczy, dokładnie te
//     klucze, współrzędne base64url po 32 bajty. Usługa przyjmuje ją raz na życie procesu, tylko po `remote.hello`.
//     Treść tej ramki nigdy nie trafia do logu (ani tu, ani po stronie usługi).
//   · `{t:"multiplayer.state", v:1, n, enabled, selfAddress, displayName, selfLogin, agentRequests}` — dokładnie
//     8 kluczy, `null` zapisywane jawnie; `n` rośnie ściśle w obrębie życia aplikacji. `agentRequests: true` mówi
//     usłudze, że ta aplikacja pokazuje kartę zgody na prośbę do agenta (bez tego usługa takich próśb nie przyjmuje);
//     niczego nie włącza: Multiplayer i przyjmowanie próśb mają własne wyłączniki.
// Wartości pól przechodzą tu te same reguły co w usłudze (`schema.ts`): ramka, której usługa by nie przyjęła, nie wychodzi
// z niepoprawnym polem — pole wraca jako `null` (adres, login) albo „modularOS” (nazwa).
import CryptoKit
import Foundation

/// Prywatny klucz P-256 jako JWK (`d` w pamięci; zapisywany wyłącznie w pęku kluczy).
public struct MultiplayerPrivateJWK: Codable, Equatable, Sendable {
  public let kty: String
  public let crv: String
  public let x: String
  public let y: String
  public let d: String

  public init(kty: String = "EC", crv: String = "P-256", x: String, y: String, d: String) {
    self.kty = kty; self.crv = crv; self.x = x; self.y = y; self.d = d
  }

  /// Nowy losowy klucz (CryptoKit).
  public static func generate() -> MultiplayerPrivateJWK { from(P256.Signing.PrivateKey()) }

  public static func from(_ k: P256.Signing.PrivateKey) -> MultiplayerPrivateJWK {
    let pub = k.publicKey.rawRepresentation   // x ‖ y, 64 B
    return MultiplayerPrivateJWK(x: B64URL.encode(pub.prefix(32)), y: B64URL.encode(pub.suffix(32)),
                                 d: B64URL.encode(k.rawRepresentation))
  }

  /// Kształt jak w `signerFromJwk`: `EC`/`P-256`, każda współrzędna 32 B base64url, a `x`/`y` to część publiczna `d`.
  public var isValid: Bool {
    guard kty == "EC", crv == "P-256",
          let dx = B64URL.decode(x), dx.count == 32, let dy = B64URL.decode(y), dy.count == 32,
          let dd = B64URL.decode(d), dd.count == 32,
          let k = try? P256.Signing.PrivateKey(rawRepresentation: dd) else { return false }
    return k.publicKey.rawRepresentation == dx + dy
  }

  /// Odcisk RFC 7638 części publicznej — ten sam napis co `jwkThumbprint` usługi (pole `keyId` w `status`).
  public var keyId: String { MultiplayerPrivateJWK.thumbprint(x: x, y: y) }

  public static func thumbprint(x: String, y: String) -> String {
    B64URL.encode(Data(SHA256.hash(data: Data(#"{"crv":"P-256","kty":"EC","x":"\#(x)","y":"\#(y)"}"#.utf8))))
  }
}

/// Wejścia ramki stanu (po oczyszczeniu).
public struct MultiplayerStateInput: Equatable, Sendable {
  public var enabled: Bool
  public var selfAddress: String?
  public var displayName: String
  public var selfLogin: String?
  /// Aplikacja pokazuje kartę zgody na prośbę do agenta.
  public var agentRequests: Bool

  public init(enabled: Bool, selfAddress: String?, displayName: String, selfLogin: String?, agentRequests: Bool = true) {
    self.agentRequests = agentRequests
    self.enabled = enabled
    self.selfAddress = MultiplayerFields.address(selfAddress)
    self.displayName = MultiplayerFields.displayName(displayName)
    self.selfLogin = MultiplayerFields.login(selfLogin)
  }
}

public enum MultiplayerFrames {
  /// `{t:"multiplayer.key", v:1, jwk}`; klucz o złym kształcie = błąd (nigdy nie wychodzi).
  public static func key(_ jwk: MultiplayerPrivateJWK) throws -> Data {
    guard jwk.isValid else { throw RemoteFrameError.encodeFailed }
    struct J: Encodable { let kty: String; let crv: String; let x: String; let y: String; let d: String }
    struct F: Encodable { let t = "multiplayer.key"; let v = 1; let jwk: J }
    return try RemoteFrames.line(F(jwk: J(kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y, d: jwk.d)))
  }

  /// `{t:"multiplayer.state", v:1, n, enabled, selfAddress, displayName, selfLogin, agentRequests}` — 8 kluczy,
  /// `null` jawnie.
  public static func state(n: Int64, _ s: MultiplayerStateInput) throws -> Data {
    struct F: Encodable {
      let n: Int64; let s: MultiplayerStateInput
      enum CodingKeys: String, CodingKey { case t, v, n, enabled, selfAddress, displayName, selfLogin, agentRequests }
      func encode(to enc: Encoder) throws {
        var c = enc.container(keyedBy: CodingKeys.self)
        try c.encode("multiplayer.state", forKey: .t); try c.encode(1, forKey: .v)
        try c.encode(n, forKey: .n); try c.encode(s.enabled, forKey: .enabled)
        try c.encode(s.selfAddress, forKey: .selfAddress); try c.encode(s.displayName, forKey: .displayName)
        try c.encode(s.selfLogin, forKey: .selfLogin)
        try c.encode(s.agentRequests, forKey: .agentRequests)
      }
    }
    return try RemoteFrames.line(F(n: n, s: s))
  }
}

/// Reguły pól z `multiplayer/schema.ts` (te same limity i wzorce).
public enum MultiplayerFields {
  public static let displayNameMax = 60
  public static let loginMax = 128
  public static let addressMax = 300

  /// `sanitizeLogin`: `^[A-Za-z0-9._%+@:-]{1,128}$`; inaczej nil.
  public static func login(_ v: String?) -> String? {
    guard let v, !v.isEmpty, v.utf16.count <= loginMax,
          v.range(of: #"^[A-Za-z0-9._%+@:-]{1,128}$"#, options: .regularExpression) != nil else { return nil }
    return v
  }

  /// `sanitizeAddress` (bez piaskownicy): `https://<host>.ts.net[:port]`, bez ścieżki, w postaci `origin`
  /// (port bez zer wiodących, nie 443); inaczej nil.
  public static func address(_ v: String?) -> String? {
    guard let v, v.utf16.count <= addressMax,
          v.range(of: #"^https://[a-z0-9-]{1,63}(\.[a-z0-9-]{1,63})*\.ts\.net(:[1-9][0-9]{0,4})?$"#, options: .regularExpression) != nil
    else { return nil }
    let afterScheme = v.dropFirst("https://".count)
    if let i = afterScheme.firstIndex(of: ":") {
      guard let p = Int(afterScheme[afterScheme.index(after: i)...]), p <= 65535, p != 443 else { return nil }
    }
    return v
  }

  /// Adres wejścia z nazwy DNS tego Maca: `https://<nazwa bez końcowej kropki, małymi literami>:8443`.
  public static func address(dnsName: String) -> String? {
    var name = dnsName.lowercased()
    while name.hasSuffix(".") { name.removeLast() }
    guard !name.isEmpty else { return nil }
    return address("https://\(name):\(MultiplayerAddress.servePort)")
  }

  /// `sanitizeDisplayName`: jedna linia, NFC, bez znaków sterujących i kierunkowych, ≤ 60 jednostek UTF-16, przycięta.
  /// Nazwa, której usługa by nie przyjęła, wraca jako „modularOS” (domyślna nazwa usługi).
  public static func displayName(_ v: String) -> String {
    var s = v.precomposedStringWithCanonicalMapping
    s = String(String.UnicodeScalarView(s.unicodeScalars.filter { !isControl($0) && $0 != "\n" && $0 != "\t" }))
    s = s.trimmingCharacters(in: .whitespaces)
    while s.utf16.count > displayNameMax { s.removeLast() }
    s = s.trimmingCharacters(in: .whitespaces)
    return s.isEmpty ? "modularOS" : s
  }

  /// Zakres `CONTROL` z `schema.ts`.
  static func isControl(_ u: Unicode.Scalar) -> Bool {
    let v = u.value
    return v <= 0x08 || (0x0B...0x1F).contains(v) || (0x7F...0x9F).contains(v) || v == 0x200E || v == 0x200F
      || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || v == 0xFEFF
  }
}

/// Adres wejścia Multiplayera tego Maca w prywatnej sieci (`tailscale serve` na tym porcie).
public enum MultiplayerAddress {
  public static let servePort = 8443
}
