// Rekord zdalnego dostępu (WP-REMOTE, PLAN §5.1): jedno źródło prawdy o furtce telefonu — włączenie, adres, hasło
// (weryfikator), urządzenia, passkeye, klucz sesji, klucze push. Leży WYŁĄCZNIE w pęku kluczy aplikacji (usługa
// `com.receptionos.moduleone.remote`, konto `authority-v1`, `RemoteVault`), do usługi agentów idzie tylko rurą stdin
// jako `RemoteState` (rekord BEZ `macKeys`). Nazwy pól JSON co do litery z PLAN §5.1; wartości puste kodowane jako
// `null` (nie pomijane), żeby TS po drugiej stronie widział ten sam kształt.
//
// Dekoder: nieznane pola pomija (pobłażliwy), zły typ znanego pola = błąd (ścisły). Rekord z `v` ≠ 1 = nieczytelny
// (przyszła wersja — aplikacja go nie nadpisuje, jedyna akcja to Reset).
import CryptoKit
import Foundation

// MARK: - base64url

public enum B64URL {
  /// base64url bez dopełnienia (RFC 4648 §5).
  public static func encode(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// nil przy znakach spoza alfabetu base64url albo dopełnieniu.
  public static func decode(_ s: String) -> Data? {
    guard s.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" })
    else { return nil }
    var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    switch b.count % 4 {
    case 0: break
    case 2: b += "=="
    case 3: b += "="
    default: return nil
    }
    return Data(base64Encoded: b)
  }
}

/// Losowe bajty z `SystemRandomNumberGenerator` (arc4random → jądro), bez Security.framework.
func remoteRandomBytes(_ n: Int) -> Data {
  var g = SystemRandomNumberGenerator()
  return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
}

/// `prefix` + 16 znaków hex z 8 losowych bajtów (`mac_…`, `acct_…`, `dev_…`).
func remoteRandomId(_ prefix: String) -> String {
  prefix + remoteRandomBytes(8).map { String(format: "%02x", $0) }.joined()
}

// MARK: - klucze

/// JWK P-256 (ECDH albo ECDSA): `x`, `y` (i `d` w kluczu prywatnym) w base64url bez dopełnienia.
public struct RemoteJWK: Codable, Equatable, Sendable {
  public var kty: String
  public var crv: String
  public var x: String
  public var y: String
  public var d: String?

  public init(kty: String = "EC", crv: String = "P-256", x: String, y: String, d: String? = nil) {
    self.kty = kty; self.crv = crv; self.x = x; self.y = y; self.d = d
  }

  /// Część publiczna z `x963Representation` (0x04 ‖ x ‖ y).
  public init(publicKey k: P256.KeyAgreement.PublicKey) {
    let r = k.x963Representation
    self.init(x: B64URL.encode(r.subdata(in: 1..<33)), y: B64URL.encode(r.subdata(in: 33..<65)))
  }

  /// Klucz prywatny (z `d`).
  public init(privateKey k: P256.KeyAgreement.PrivateKey) {
    let pub = RemoteJWK(publicKey: k.publicKey)
    self.init(x: pub.x, y: pub.y, d: B64URL.encode(k.rawRepresentation))
  }

  /// Ten sam punkt (bez `d`).
  public func samePublic(_ o: RemoteJWK) -> Bool { kty == o.kty && crv == o.crv && x == o.x && y == o.y }

  public func encode(to enc: Encoder) throws {
    var c = enc.container(keyedBy: CodingKeys.self)
    try c.encode(kty, forKey: .kty); try c.encode(crv, forKey: .crv)
    try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
    try c.encodeIfPresent(d, forKey: .d)  // `d` tylko w kluczu prywatnym, nigdy `null`
  }
}

// MARK: - części rekordu

public struct RemoteMac: Codable, Equatable, Sendable {
  public var id: String
  public var name: String
  public var ecdhPub: RemoteJWK
}

public struct RemoteMacKeys: Codable, Equatable, Sendable {
  public var ecdhPriv: RemoteJWK
}

/// Weryfikator hasła (`RemotePassword`), nigdy samo hasło.
public struct RemotePasswordVerifier: Codable, Equatable, Sendable {
  public var alg: String
  public var iter: Int
  public var salt: String
  public var hash: String
  public var setAt: Int64
}

public struct RemotePasskey: Codable, Equatable, Sendable {
  public var id: String
  public var pub: String
  public var alg: Int
  public var signCount: Int64
  public var name: String
  public var createdAt: Int64
  public var createdBy: String
}

public struct RemoteLock: Codable, Equatable, Sendable {
  public var at: Int64
  public var reason: String
}

public struct RemoteAccount: Codable, Equatable, Sendable {
  public var id: String
  public var email: String?
  public var password: RemotePasswordVerifier?
  public var passkeys: [RemotePasskey]
  public var lock: RemoteLock?

  public func encode(to enc: Encoder) throws {
    var c = enc.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(email, forKey: .email)
    try c.encode(password, forKey: .password)
    try c.encode(passkeys, forKey: .passkeys)
    try c.encode(lock, forKey: .lock)
  }
}

public struct RemoteDevice: Codable, Equatable, Sendable {
  public var id: String
  public var name: String
  /// `iphone` | `ipad` | `android` | `desktop` | `other` (napis; nieznany rodzaj zostaje, UI pokazuje „other”).
  public var kind: String
  public var signPub: RemoteJWK
  public var ecdhPub: RemoteJWK
  public var createdAt: Int64
  /// `password` | `mac`.
  public var approvedVia: String
  public var lastSeenAt: Int64
  public var seq: Int64
  public var validAfter: Int64
  public var revokedAt: Int64?

  public var active: Bool { revokedAt == nil }

  public func encode(to enc: Encoder) throws {
    var c = enc.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(kind, forKey: .kind)
    try c.encode(signPub, forKey: .signPub); try c.encode(ecdhPub, forKey: .ecdhPub)
    try c.encode(createdAt, forKey: .createdAt); try c.encode(approvedVia, forKey: .approvedVia)
    try c.encode(lastSeenAt, forKey: .lastSeenAt); try c.encode(seq, forKey: .seq)
    try c.encode(validAfter, forKey: .validAfter); try c.encode(revokedAt, forKey: .revokedAt)
  }
}

public struct RemoteVapid: Codable, Equatable, Sendable {
  public var pub: String
  public var priv: String
}

public struct RemotePushSub: Codable, Equatable, Sendable {
  public var deviceId: String
  public var endpoint: String
  public var p256dh: String
  public var auth: String
  public var createdAt: Int64
}

public struct RemotePush: Codable, Equatable, Sendable {
  public var enabled: Bool
  public var vapid: RemoteVapid?
  public var subs: [RemotePushSub]

  public func encode(to enc: Encoder) throws {
    var c = enc.container(keyedBy: CodingKeys.self)
    try c.encode(enabled, forKey: .enabled); try c.encode(vapid, forKey: .vapid); try c.encode(subs, forKey: .subs)
  }
}

// MARK: - rekord

public struct RemoteRecord: Codable, Equatable, Sendable {
  public static let version = 1
  public static let maxDevices = 8
  public static let maxPasskeys = 8
  public static let maxSubs = 8

  public var v: Int
  public var rev: Int64
  public var ack: Int64
  public var enabled: Bool
  public var origin: String?
  public var tailnetOnly: Bool
  public var mac: RemoteMac
  public var macKeys: RemoteMacKeys
  public var sessionKey: String
  public var account: RemoteAccount
  public var devices: [RemoteDevice]
  public var push: RemotePush

  /// Nowy rekord (wyłączony): świeże `mac.id`, `account.id`, para ECDH Maca i `sessionKey`.
  public static func fresh(macName: String) -> RemoteRecord {
    let k = P256.KeyAgreement.PrivateKey()
    return RemoteRecord(
      v: version, rev: 0, ack: 0, enabled: false, origin: nil, tailnetOnly: true,
      mac: RemoteMac(id: remoteRandomId("mac_"), name: macName, ecdhPub: RemoteJWK(publicKey: k.publicKey)),
      macKeys: RemoteMacKeys(ecdhPriv: RemoteJWK(privateKey: k)),
      sessionKey: B64URL.encode(remoteRandomBytes(32)),
      account: RemoteAccount(id: remoteRandomId("acct_"), email: nil, password: nil, passkeys: [], lock: nil),
      devices: [], push: RemotePush(enabled: false, vapid: nil, subs: []))
  }

  public var activeDevices: [RemoteDevice] { devices.filter(\.active) }

  /// Limity PLAN §5.1: ≤ 8 urządzeń nieodwołanych, ≤ 8 passkeyów, ≤ 8 subskrypcji.
  public var withinLimits: Bool {
    activeDevices.count <= Self.maxDevices && account.passkeys.count <= Self.maxPasskeys && push.subs.count <= Self.maxSubs
  }

  /// To, co idzie do usługi (`remote.state`): rekord bez `macKeys`.
  public var state: RemoteState { RemoteState(self) }

  public func encode(to enc: Encoder) throws {
    var c = enc.container(keyedBy: CodingKeys.self)
    try c.encode(v, forKey: .v); try c.encode(rev, forKey: .rev); try c.encode(ack, forKey: .ack)
    try c.encode(enabled, forKey: .enabled); try c.encode(origin, forKey: .origin)
    try c.encode(tailnetOnly, forKey: .tailnetOnly); try c.encode(mac, forKey: .mac)
    try c.encode(macKeys, forKey: .macKeys); try c.encode(sessionKey, forKey: .sessionKey)
    try c.encode(account, forKey: .account); try c.encode(devices, forKey: .devices); try c.encode(push, forKey: .push)
  }

  /// JSON rekordu (klucze posortowane, bez ucieczki `/`).
  public func encoded() -> Data { (try? RemoteJSON.encoder.encode(self)) ?? Data() }

  public enum Decoded: Equatable, Sendable {
    case ok(RemoteRecord)
    /// `v` inne niż 1 — nowsza aplikacja zapisała rekord; nie nadpisujemy.
    case futureVersion(Int)
    case bad
  }

  public static func decode(_ data: Data) -> Decoded {
    struct Head: Decodable { var v: Int }
    guard let h = try? JSONDecoder().decode(Head.self, from: data) else { return .bad }
    guard h.v == version else { return .futureVersion(h.v) }
    guard let r = try? JSONDecoder().decode(RemoteRecord.self, from: data) else { return .bad }
    return .ok(r)
  }
}

/// Projekcja rekordu dla usługi agentów (PLAN §5.1: `RemoteState` = rekord bez `macKeys`). Osobny typ, żeby
/// `ecdhPriv` fizycznie nie mógł trafić do ramki.
public struct RemoteState: Encodable, Equatable, Sendable {
  public var v: Int
  public var rev: Int64
  public var ack: Int64
  public var enabled: Bool
  public var origin: String?
  public var tailnetOnly: Bool
  public var mac: RemoteMac
  public var sessionKey: String
  public var account: RemoteAccount
  public var devices: [RemoteDevice]
  /// Klucze podpisu (`x`) odwołanych urządzeń, które nie zmieściły się w `devices`: usługa dalej odmawia im
  /// logowania (`device-revoked`). Puste = pole nie idzie w ramce.
  public var revokedKeys: [String]
  public var push: RemotePush

  /// Ile urządzeń (z odwołanymi) idzie do usługi; tyle samo trzyma usługa (`MAX_DEVICES_KEPT` w state-schema.ts).
  public static let maxDevicesSent = 64
  /// Najwięcej kluczy w `revokedKeys` (najnowsze odwołania najpierw); ramka mieści się wtedy w limicie linii usługi.
  public static let maxRevokedKeysSent = 2048

  init(_ r: RemoteRecord) {
    v = r.v; rev = r.rev; ack = r.ack; enabled = r.enabled; origin = r.origin; tailnetOnly = r.tailnetOnly
    mac = r.mac; sessionKey = r.sessionKey; account = r.account; push = r.push
    devices = Self.trimmed(r.devices)
    revokedKeys = Self.leftOutKeys(r.devices, sent: devices)
  }

  /// Klucze odwołanych urządzeń z rekordu, których nie ma w `sent`, bez powtórzeń, najnowsze odwołania najpierw.
  static func leftOutKeys(_ devices: [RemoteDevice], sent: [RemoteDevice]) -> [String] {
    guard devices.count > sent.count else { return [] }
    let ids = Set(sent.map(\.id))
    var seen = Set<String>()
    let left = devices.filter { $0.revokedAt != nil && !ids.contains($0.id) }.sorted { $0.revokedAt! > $1.revokedAt! }
    return Array(left.map(\.signPub.x).filter { seen.insert($0).inserted }.prefix(maxRevokedKeysSent))
  }

  /// Rekord trzyma całą historię odwołań; do usługi idą wszystkie aktywne urządzenia i najnowsze odwołania
  /// (po `revokedAt`), razem najwyżej `maxDevicesSent`, w kolejności z rekordu. Ramka ma wtedy stały rozmiar.
  static func trimmed(_ devices: [RemoteDevice]) -> [RemoteDevice] {
    guard devices.count > maxDevicesSent else { return devices }
    let active = devices.filter(\.active).count
    let keep = Set(devices.indices.filter { devices[$0].revokedAt != nil }
      .sorted { (devices[$0].revokedAt!, $0) > (devices[$1].revokedAt!, $1) }
      .prefix(max(0, maxDevicesSent - active)))
    return devices.indices.filter { devices[$0].active || keep.contains($0) }.map { devices[$0] }
  }

  enum CodingKeys: String, CodingKey { case v, rev, ack, enabled, origin, tailnetOnly, mac, sessionKey, account, devices, revokedKeys, push }

  public func encode(to enc: Encoder) throws {
    var c = enc.container(keyedBy: CodingKeys.self)
    try c.encode(v, forKey: .v); try c.encode(rev, forKey: .rev); try c.encode(ack, forKey: .ack)
    try c.encode(enabled, forKey: .enabled); try c.encode(origin, forKey: .origin)
    try c.encode(tailnetOnly, forKey: .tailnetOnly); try c.encode(mac, forKey: .mac)
    try c.encode(sessionKey, forKey: .sessionKey); try c.encode(account, forKey: .account)
    try c.encode(devices, forKey: .devices); try c.encode(push, forKey: .push)
    if !revokedKeys.isEmpty { try c.encode(revokedKeys, forKey: .revokedKeys) }
  }
}

enum RemoteJSON {
  static var encoder: JSONEncoder {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return e
  }
}
