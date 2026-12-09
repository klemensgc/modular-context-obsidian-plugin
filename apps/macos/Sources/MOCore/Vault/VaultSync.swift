// Sejf: odpowiedź `GET /api/secrets/sync` (kontrakt §3, wzór `RemoteSync`). Kolejność: koperta → MAC w stałym
// czasie na SUROWYM napisie `payload` (zanim cokolwiek zostanie sparsowane) → nonce → pobłażliwe dekodowanie
// (pozycja złego kształtu pominięta, reszta zostaje). Pola od agenta (`reason`, `cmd`, `label`) czyszczone tutaj.
import CryptoKit
import Foundation

public enum VaultSyncError: String, Error, Equatable, Sendable {
  case badEnvelope = "secrets.sync.bad-envelope"
  case badMAC = "secrets.sync.bad-mac"
  case badNonce = "secrets.sync.bad-nonce"
  case badPayload = "secrets.sync.bad-payload"
}

/// Prośba tak, jak podała ją usługa (przed weryfikacją w jądrze).
public struct VaultWireRequest: Equatable, Sendable {
  public var id: String
  public var createdAt: Int64
  public var expiresAt: Int64
  public var kind: VaultSubject.Kind
  public var agent: String?
  public var pid: Int32
  public var startedAtEst: Int64
  public var label: String?
  public var records: [String]
  public var names: [String]
  public var reveal: Bool
  public var uses: Int?
  public var reason: String?
  public var cmd: String?
  public var burst: Int
}

public struct VaultSyncPayload: Equatable, Sendable {
  public var at: Int64
  public var seq: Int64
  public var cursor: Int64
  public var need: [String]
  public var requests: [VaultWireRequest]
  public var uses: [VaultUse]
  public var cancels: [String]
  public var revokes: [String]
  public var refusals: [String]
  public var skipped: Int
}

public enum VaultSync {
  public static func mac(payload: String, key: Data) -> String {
    B64URL.encode(Data(HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: SymmetricKey(data: key))))
  }

  public static func verify(_ body: Data, key: Data, nonce: String) -> Result<VaultSyncPayload, VaultSyncError> {
    guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          (o["ok"] as? Bool) == true, let payload = o["payload"] as? String, let macStr = o["mac"] as? String
    else { return .failure(.badEnvelope) }
    guard let macBytes = B64URL.decode(macStr), macBytes.count == 32,
          HMAC<SHA256>.isValidAuthenticationCode(macBytes, authenticating: Data(payload.utf8), using: SymmetricKey(data: key))
    else { return .failure(.badMAC) }
    guard let p = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any], (p["v"] as? Int) == 1
    else { return .failure(.badPayload) }
    guard let n = p["nonce"] as? String, RemoteSync.constantTimeEqual(n, nonce) else { return .failure(.badNonce) }
    return .success(decode(p))
  }

  static func i64(_ v: Any?) -> Int64? { (v as? NSNumber).map { $0.int64Value } }
  static func strs(_ v: Any?, max: Int = 64) -> [String]? {
    guard let a = v as? [Any], a.count <= max else { return nil }
    let s = a.compactMap { $0 as? String }
    return s.count == a.count ? s : nil
  }

  static func decode(_ p: [String: Any]) -> VaultSyncPayload {
    var skipped = 0
    var requests: [VaultWireRequest] = []
    for x in (p["requests"] as? [Any]) ?? [] {
      guard let r = x as? [String: Any], let id = r["id"] as? String, VaultID.valid(id, prefix: "req"),
            let s = r["subject"] as? [String: Any], let kind = (s["kind"] as? String).flatMap(VaultSubject.Kind.init(rawValue:)),
            let pid = i64(s["pid"]), pid > 1, pid < Int64(Int32.max), let st = i64(s["startedAtEst"]),
            let recs = strs(r["records"], max: VaultLimits.maxRecordsPerGrant), !recs.isEmpty,
            recs.allSatisfy({ VaultID.valid($0, prefix: "rec") }),
            let created = i64(r["createdAt"]), let exp = i64(r["expiresAt"])
      else { skipped += 1; continue }
      let agent = (s["agent"] as? String).flatMap { $0 == "claude" || $0 == "codex" ? $0 : nil }
      requests.append(VaultWireRequest(
        id: id, createdAt: created, expiresAt: exp, kind: kind, agent: agent, pid: Int32(pid), startedAtEst: st,
        label: VaultNames.untrusted(s["label"] as? String, max: 64), records: recs,
        names: (strs(r["names"], max: VaultLimits.maxRecordsPerGrant) ?? []).compactMap { VaultNames.untrusted($0, max: 64) },
        reveal: (r["reveal"] as? Bool) == true, uses: i64(r["uses"]).map { Int($0) },
        reason: VaultNames.untrusted(r["reason"] as? String, max: 200), cmd: VaultNames.untrusted(r["cmd"] as? String, max: 64),
        burst: Int(i64(r["burst"]) ?? 0)))
    }
    var uses: [VaultUse] = []
    for x in (p["uses"] as? [Any]) ?? [] {
      guard let u = x as? [String: Any], let id = u["useId"] as? String, VaultID.valid(id, prefix: "use"),
            let gids = strs(u["grantIds"], max: 16), gids.allSatisfy({ VaultID.valid($0, prefix: "gr") }),
            let its = u["items"] as? [Any], !its.isEmpty, its.count <= 16,
            let pub = u["pub"] as? String, let mode = u["mode"] as? String, ["env", "stdin", "print"].contains(mode),
            let sp = i64(u["subjectPid"]), let cp = i64(u["callerPid"]), sp > 1, cp > 1, sp < Int64(Int32.max), cp < Int64(Int32.max)
      else { skipped += 1; continue }
      let items = its.compactMap { i -> VaultUse.Item? in
        guard let d = i as? [String: Any], let r = d["record"] as? String, VaultID.valid(r, prefix: "rec"),
              let f = d["field"] as? String, ["value", "username", "password", "url", "text"].contains(f) else { return nil }
        return VaultUse.Item(record: r, field: f)
      }
      guard items.count == its.count else { skipped += 1; continue }
      uses.append(VaultUse(useId: id, at: i64(u["at"]) ?? 0, grantIds: gids, items: items, pub: pub, mode: mode,
                           cmd: VaultNames.untrusted(u["cmd"] as? String, max: 64), subjectPid: Int32(sp), callerPid: Int32(cp)))
    }
    let cancels = (p["cancels"] as? [Any] ?? []).compactMap { $0 as? String }.filter { VaultID.valid($0, prefix: "req") }
    let revokes = (p["revokes"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["grantId"] as? String }.filter { VaultID.valid($0, prefix: "gr") }
    let refusals = (p["events"] as? [Any] ?? []).compactMap { e -> String? in
      guard let d = e as? [String: Any], (d["kind"] as? String) == "refused" else { return nil }
      return VaultJournal.firstWord(d["why"] as? String) ?? "unknown"
    }
    let need = (p["need"] as? [Any] ?? []).compactMap { $0 as? String }.filter { $0 == "catalog" || $0 == "grants" }
    return VaultSyncPayload(at: i64(p["at"]) ?? 0, seq: i64(p["seq"]) ?? 0, cursor: i64(p["cursor"]) ?? 0, need: need,
                            requests: requests, uses: uses, cancels: cancels, revokes: revokes, refusals: refusals, skipped: skipped)
  }
}
