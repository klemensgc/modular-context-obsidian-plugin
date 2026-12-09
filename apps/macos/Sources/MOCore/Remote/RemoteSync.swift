// Odpowiedź `GET /api/remote/sync` (WP-REMOTE, PLAN §5.3): usługa agentów → aplikacja. Kolejność sprawdzeń jest
// częścią kontraktu: (1) koperta `{ok, payload:"<tekst JSON>", mac}`; (2) MAC = HMAC-SHA256(supKey, bajty UTF-8
// SUROWEGO napisu `payload`), porównany w stałym czasie, ZANIM cokolwiek z `payload` zostanie sparsowane; (3) `nonce`
// w payload = wysłany w `X-MO-Sync-Nonce`; dopiero potem dekodowanie `status` / `pending` / `ops` — pobłażliwie:
// nieznany `op` i pozycja złego kształtu są pomijane, reszta zostaje. Zły MAC albo nonce = cała odpowiedź odrzucona
// (log klasy `remote.sync.bad-mac`). Chroni przed agentem, który zająłby port 47823 i podał fałszywe „dopisz urządzenie”
// (przeciwnik P5): `supKey` zna tylko aplikacja i jej dziecko (rura stdin).
import CryptoKit
import Foundation

public enum RemoteSyncError: String, Error, Equatable, Sendable {
  case badEnvelope = "remote.sync.bad-envelope"
  case badMAC = "remote.sync.bad-mac"
  case badNonce = "remote.sync.bad-nonce"
  case badPayload = "remote.sync.bad-payload"
}

/// Urządzenie oczekujące na zgodę na Macu (logowanie passkeyem z nowego urządzenia, PLAN §6).
public struct RemotePendingDevice: Codable, Equatable, Sendable {
  public var id: String
  public var name: String
  public var kind: String
  public var signPub: RemoteJWK
  public var ecdhPub: RemoteJWK
}

public struct RemotePending: Codable, Equatable, Sendable {
  public var id: String
  public var device: RemotePendingDevice
  public var words: String
  public var via: String
  public var createdAt: Int64
  public var expiresAt: Int64
}

public struct RemotePushStats: Codable, Equatable, Sendable {
  public var sent: Int?
  public var failed: Int?
  public var lastError: String?
}

/// `status` z payload — wszystkie pola opcjonalne (nowsza albo starsza usługa).
public struct RemoteSyncStatus: Codable, Equatable, Sendable {
  public var gate: String?
  public var port: Int?
  public var origin: String?
  public var locked: Bool?
  public var lastLoginAt: Int64?
  public var lastRequestAt: Int64?
  public var activeDevices: [String]?
  public var push: RemotePushStats?

  public init() {}
}

public struct RemoteSyncPayload: Equatable, Sendable {
  public var at: Int64?
  public var status: RemoteSyncStatus
  public var pending: [RemotePending]
  public var ops: [RemoteOp]
  /// Pozycje pominięte przy dekodowaniu (zły kształt albo nieznany `op`) — do logu klasy.
  public var skipped: Int
}

public enum RemoteSync {
  /// `HMAC-SHA256(supKey, UTF-8(payload))` w base64url.
  public static func mac(payload: String, supKey: Data) -> String {
    B64URL.encode(Data(HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: SymmetricKey(data: supKey))))
  }

  /// Nowy nonce do nagłówka `X-MO-Sync-Nonce` (16 B base64url).
  public static func newNonce() -> String { B64URL.encode(remoteRandomBytes(16)) }

  public static func verify(_ body: Data, supKey: Data, nonce: String) -> Result<RemoteSyncPayload, RemoteSyncError> {
    guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          (o["ok"] as? Bool) == true, let payload = o["payload"] as? String, let macStr = o["mac"] as? String
    else { return .failure(.badEnvelope) }
    // (2) MAC na surowym napisie, stały czas (CryptoKit `isValidAuthenticationCode`).
    guard let macBytes = B64URL.decode(macStr), macBytes.count == 32,
          HMAC<SHA256>.isValidAuthenticationCode(macBytes, authenticating: Data(payload.utf8), using: SymmetricKey(data: supKey))
    else { return .failure(.badMAC) }
    guard let p = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
    else { return .failure(.badPayload) }
    // (3) nonce.
    guard let n = p["nonce"] as? String, constantTimeEqual(n, nonce) else { return .failure(.badNonce) }
    return .success(decodePayload(p))
  }

  static func decodePayload(_ p: [String: Any]) -> RemoteSyncPayload {
    var skipped = 0
    let status = (p["status"]).flatMap { decodeOne(RemoteSyncStatus.self, $0) } ?? RemoteSyncStatus()
    var pending: [RemotePending] = []
    for x in (p["pending"] as? [Any]) ?? [] {
      if let v = decodeOne(RemotePending.self, x) { pending.append(v) } else { skipped += 1 }
    }
    var ops: [RemoteOp] = []
    for x in (p["ops"] as? [Any]) ?? [] {
      if let d = x as? [String: Any], let op = RemoteOp.parse(d) { ops.append(op) } else { skipped += 1 }
    }
    let at = (p["at"] as? NSNumber).map { $0.int64Value }
    return RemoteSyncPayload(at: at, status: status, pending: pending, ops: ops, skipped: skipped)
  }

  static func decodeOne<T: Decodable>(_ t: T.Type, _ any: Any) -> T? {
    guard JSONSerialization.isValidJSONObject([any]), let d = try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed])
    else { return nil }
    return try? JSONDecoder().decode(t, from: d)
  }

  static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var diff: UInt8 = 0
    for i in x.indices { diff |= x[i] ^ y[i] }
    return diff == 0
  }
}
