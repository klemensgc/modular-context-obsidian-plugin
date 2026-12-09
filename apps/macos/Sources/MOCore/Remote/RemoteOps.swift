// Operacje usługi nakładane przez aplikację na rekord (WP-REMOTE, PLAN §5.3, tabela `ops`). Usługa dopisuje
// urządzenie po logowaniu hasłem, passkey, subskrypcję push itd. u siebie w pamięci i trzyma operację, dopóki
// `state.ack` jej nie potwierdzi; aplikacja zapisuje ją w pęku kluczy. Idempotentnie: pozycje z `n ≤ record.ack`
// pomijane, po nałożeniu `ack` = największe `n` z partii (także pozycji świadomie odrzuconych — usługa ma je
// zapomnieć). Odrzucenia (konflikt klucza, limit, nieznane urządzenie) wracają w raporcie klasami, bez treści.
//
// Zasady przeciw przejęciu: `device.add` NIGDY nie nadpisuje istniejącego `id` innym kluczem; urządzenia odwołanego
// nie przywraca; limity 8/8/8 pilnowane; `push.vapid` nie podmienia istniejącej pary; `auth.lock` nie przesuwa
// istniejącej blokady.
import Foundation

public enum RemoteOp: Equatable, Sendable {
  case deviceAdd(n: Int64, device: RemoteDevice)
  case deviceTouch(n: Int64, id: String, lastSeenAt: Int64, seq: Int64)
  case deviceSignout(n: Int64, id: String, validAfter: Int64)
  case passkeyAdd(n: Int64, passkey: RemotePasskey)
  case passkeyCount(n: Int64, id: String, signCount: Int64)
  case pushVapid(n: Int64, vapid: RemoteVapid)
  case pushSub(n: Int64, sub: RemotePushSub)
  case pushUnsub(n: Int64, deviceId: String)
  case authLock(n: Int64, at: Int64)

  public var n: Int64 {
    switch self {
    case let .deviceAdd(n, _), let .deviceTouch(n, _, _, _), let .deviceSignout(n, _, _), let .passkeyAdd(n, _),
         let .passkeyCount(n, _, _), let .pushVapid(n, _), let .pushSub(n, _), let .pushUnsub(n, _), let .authLock(n, _):
      return n
    }
  }

  public var name: String {
    switch self {
    case .deviceAdd: return "device.add"
    case .deviceTouch: return "device.touch"
    case .deviceSignout: return "device.signout"
    case .passkeyAdd: return "passkey.add"
    case .passkeyCount: return "passkey.count"
    case .pushVapid: return "push.vapid"
    case .pushSub: return "push.sub"
    case .pushUnsub: return "push.unsub"
    case .authLock: return "auth.lock"
    }
  }

  /// Pozycja `ops` z payload; nil = nieznany `op` albo zły kształt.
  static func parse(_ d: [String: Any]) -> RemoteOp? {
    func int(_ k: String) -> Int64? {
      guard let x = d[k] as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID() else { return nil }
      let v = x.doubleValue
      guard v == v.rounded(), abs(v) < 9e15 else { return nil }
      return x.int64Value
    }
    func str(_ k: String) -> String? { d[k] as? String }
    func obj<T: Decodable>(_ k: String, _ t: T.Type) -> T? { d[k].flatMap { RemoteSync.decodeOne(t, $0) } }
    guard let n = int("n"), n > 0, let op = str("op") else { return nil }
    switch op {
    case "device.add": return obj("device", RemoteDevice.self).map { .deviceAdd(n: n, device: $0) }
    case "device.touch":
      guard let id = str("id"), let l = int("lastSeenAt"), let s = int("seq") else { return nil }
      return .deviceTouch(n: n, id: id, lastSeenAt: l, seq: s)
    case "device.signout":
      guard let id = str("id"), let v = int("validAfter") else { return nil }
      return .deviceSignout(n: n, id: id, validAfter: v)
    case "passkey.add": return obj("passkey", RemotePasskey.self).map { .passkeyAdd(n: n, passkey: $0) }
    case "passkey.count":
      guard let id = str("id"), let c = int("signCount") else { return nil }
      return .passkeyCount(n: n, id: id, signCount: c)
    case "push.vapid": return obj("vapid", RemoteVapid.self).map { .pushVapid(n: n, vapid: $0) }
    case "push.sub": return obj("sub", RemotePushSub.self).map { .pushSub(n: n, sub: $0) }
    case "push.unsub": return str("deviceId").map { .pushUnsub(n: n, deviceId: $0) }
    case "auth.lock": return int("at").map { .authLock(n: n, at: $0) }
    default: return nil
    }
  }
}

/// Co się stało z partią operacji.
public struct RemoteOpsReport: Equatable, Sendable {
  /// Nałożone (zmieniły albo potwierdziły rekord).
  public var applied: [Int64] = []
  /// Pominięte jako już zapisane (`n ≤ ack`).
  public var stale: [Int64] = []
  /// Odrzucone: `n` i klasa powodu (`conflict`, `limit`, `revoked`, `unknown-device`, `exists`).
  public var rejected: [RemoteOpRejection] = []

  public var changed: Bool { !applied.isEmpty || !rejected.isEmpty }
}

public struct RemoteOpRejection: Equatable, Sendable {
  public var n: Int64
  public var op: String
  public var reason: String
}

public enum RemoteOps {
  /// Nakłada `ops` (w kolejności `n`) na kopię rekordu. Nie zmienia `rev` (to robi zapis w `RemoteVault`).
  public static func apply(_ ops: [RemoteOp], to record: RemoteRecord) -> (RemoteRecord, RemoteOpsReport) {
    var r = record
    var rep = RemoteOpsReport()
    var seen = Set<Int64>()
    for op in ops.sorted(by: { $0.n < $1.n }) {
      if op.n <= record.ack || seen.contains(op.n) { rep.stale.append(op.n); continue }
      seen.insert(op.n)
      if let why = applyOne(op, &r) {
        rep.rejected.append(RemoteOpRejection(n: op.n, op: op.name, reason: why))
      } else {
        rep.applied.append(op.n)
      }
      r.ack = max(r.ack, op.n)
    }
    return (r, rep)
  }

  /// nil = nałożono; inaczej klasa odrzucenia.
  static func applyOne(_ op: RemoteOp, _ r: inout RemoteRecord) -> String? {
    switch op {
    case let .deviceAdd(_, dev):
      if let i = r.devices.firstIndex(where: { $0.id == dev.id }) {
        let old = r.devices[i]
        guard old.signPub.samePublic(dev.signPub), old.ecdhPub.samePublic(dev.ecdhPub) else { return "conflict" }
        return old.active ? nil : "revoked"
      }
      guard r.activeDevices.count < RemoteRecord.maxDevices else { return "limit" }
      var d = dev
      d.revokedAt = nil
      r.devices.append(d)
      return nil
    case let .deviceTouch(_, id, lastSeenAt, seq):
      guard let i = r.devices.firstIndex(where: { $0.id == id }) else { return "unknown-device" }
      r.devices[i].lastSeenAt = max(r.devices[i].lastSeenAt, lastSeenAt)
      r.devices[i].seq = max(r.devices[i].seq, seq)
      return nil
    case let .deviceSignout(_, id, validAfter):
      guard let i = r.devices.firstIndex(where: { $0.id == id }) else { return "unknown-device" }
      r.devices[i].validAfter = max(r.devices[i].validAfter, validAfter)
      return nil
    case let .passkeyAdd(_, pk):
      if let old = r.account.passkeys.first(where: { $0.id == pk.id }) { return old.pub == pk.pub ? nil : "conflict" }
      guard r.account.passkeys.count < RemoteRecord.maxPasskeys else { return "limit" }
      r.account.passkeys.append(pk)
      return nil
    case let .passkeyCount(_, id, c):
      guard let i = r.account.passkeys.firstIndex(where: { $0.id == id }) else { return "unknown-passkey" }
      r.account.passkeys[i].signCount = max(r.account.passkeys[i].signCount, c)
      return nil
    case let .pushVapid(_, v):
      if let old = r.push.vapid { return old == v ? nil : "exists" }
      r.push.vapid = v
      return nil
    case let .pushSub(_, sub):
      guard let dev = r.devices.first(where: { $0.id == sub.deviceId }) else { return "unknown-device" }
      guard dev.active else { return "revoked" }
      let had = r.push.subs.contains { $0.deviceId == sub.deviceId }
      guard had || r.push.subs.count < RemoteRecord.maxSubs else { return "limit" }
      r.push.subs.removeAll { $0.deviceId == sub.deviceId }
      r.push.subs.append(sub)
      return nil
    case let .pushUnsub(_, deviceId):
      r.push.subs.removeAll { $0.deviceId == deviceId }
      return nil
    case let .authLock(_, at):
      if r.account.lock == nil { r.account.lock = RemoteLock(at: at, reason: "too-many-failures") }
      return nil
    }
  }
}
