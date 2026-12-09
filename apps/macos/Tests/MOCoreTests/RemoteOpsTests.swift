// RemoteOps (WP-REMOTE, PLAN §5.3, tabela ops): każda operacja, idempotencja, ack, konflikt klucza, limity.
import Foundation
import Testing
@testable import MOCore

@Suite struct RemoteOpsTests {
  let base: RemoteRecord = { var r = RemoteRecord.fresh(macName: "Studio Mac"); r.enabled = true; return r }()
  let sub = RemotePushSub(deviceId: "dev_a", endpoint: "https://push.example/1", p256dh: "k", auth: "a", createdAt: 1)
  let pk = RemotePasskey(id: "cred1", pub: "pub1", alg: -7, signCount: 0, name: "iPhone", createdAt: 1, createdBy: "dev_a")

  var all: [RemoteOp] {
    [.deviceAdd(n: 1, device: remoteDevice("dev_a")),
     .deviceTouch(n: 2, id: "dev_a", lastSeenAt: 500, seq: 7),
     .deviceSignout(n: 3, id: "dev_a", validAfter: 600),
     .passkeyAdd(n: 4, passkey: pk),
     .passkeyCount(n: 5, id: "cred1", signCount: 3),
     .pushVapid(n: 6, vapid: RemoteVapid(pub: "vp", priv: "vq")),
     .pushSub(n: 7, sub: sub),
     .authLock(n: 8, at: 900)]
  }

  @Test func kazdaOperacja() {
    let (r, rep) = RemoteOps.apply(all, to: base)
    #expect(rep.applied == [1, 2, 3, 4, 5, 6, 7, 8] && rep.rejected.isEmpty)
    #expect(r.ack == 8)
    let d = r.devices[0]
    #expect(d.id == "dev_a" && d.lastSeenAt == 500 && d.seq == 7 && d.validAfter == 600)
    #expect(r.account.passkeys == [RemotePasskey(id: "cred1", pub: "pub1", alg: -7, signCount: 3, name: "iPhone", createdAt: 1, createdBy: "dev_a")])
    #expect(r.push.vapid == RemoteVapid(pub: "vp", priv: "vq") && r.push.subs == [sub])
    #expect(r.account.lock == RemoteLock(at: 900, reason: "too-many-failures"))
    let (r2, _) = RemoteOps.apply([.pushUnsub(n: 9, deviceId: "dev_a")], to: r)
    #expect(r2.push.subs.isEmpty && r2.ack == 9)
  }

  @Test func idempotencja() {
    let (r1, _) = RemoteOps.apply(all, to: base)
    let (r2, rep2) = RemoteOps.apply(all, to: r1)
    #expect(r2 == r1)
    #expect(rep2.stale.count == 8 && rep2.applied.isEmpty && !rep2.changed)
  }

  @Test func zlaKolejnoscIPowtorzeniaWPartii() {
    let ops = all.reversed() + [all[0]]
    let (r, rep) = RemoteOps.apply(Array(ops), to: base)
    #expect(r == RemoteOps.apply(all, to: base).0)
    #expect(rep.stale == [1])
  }

  @Test func ackPomijaStare() {
    var b = base
    b.ack = 5
    let (r, rep) = RemoteOps.apply(all, to: b)
    #expect(rep.stale == [1, 2, 3, 4, 5])
    #expect(r.devices.isEmpty && r.ack == 8)
    // push.sub dla nieznanego urządzenia odrzucony, ale potwierdzony w ack
    #expect(rep.rejected.map(\.reason) == ["unknown-device"])
  }

  @Test func cudzyKluczPodIstniejacymIdPominiety() {
    let (r1, _) = RemoteOps.apply([.deviceAdd(n: 1, device: remoteDevice("dev_a", key: 1))], to: base)
    let (r2, rep) = RemoteOps.apply([.deviceAdd(n: 2, device: remoteDevice("dev_a", key: 77))], to: r1)
    #expect(r2.devices == r1.devices)
    #expect(rep.rejected == [RemoteOpRejection(n: 2, op: "device.add", reason: "conflict")])
    #expect(r2.ack == 2)
  }

  @Test func odwolanegoNiePrzywraca() {
    var b = base
    b.devices = [remoteDevice("dev_a", revoked: 5)]
    let (r, rep) = RemoteOps.apply([.deviceAdd(n: 1, device: remoteDevice("dev_a")), .pushSub(n: 2, sub: sub)], to: b)
    #expect(r.devices[0].revokedAt == 5 && r.push.subs.isEmpty)
    #expect(rep.rejected.map(\.reason) == ["revoked", "revoked"])
  }

  @Test func limity() {
    var b = base
    b.devices = (0..<8).map { remoteDevice("dev_\($0)", key: UInt8($0 * 2)) }
    b.account.passkeys = (0..<8).map { RemotePasskey(id: "c\($0)", pub: "p", alg: -7, signCount: 0, name: "x", createdAt: 0, createdBy: "dev_0") }
    b.push.subs = (0..<8).map { RemotePushSub(deviceId: "dev_\($0)", endpoint: "https://push.example/\($0)", p256dh: "k", auth: "a", createdAt: 0) }
    let newSub = RemotePushSub(deviceId: "dev_3", endpoint: "https://push.example/new", p256dh: "k2", auth: "a2", createdAt: 9)
    let (r, rep) = RemoteOps.apply([.deviceAdd(n: 1, device: remoteDevice("dev_x", key: 200)), .passkeyAdd(n: 2, passkey: pk),
                                    .pushSub(n: 3, sub: newSub)], to: b)
    #expect(rep.rejected.map(\.reason) == ["limit", "limit"])
    #expect(r.devices.count == 8 && r.account.passkeys.count == 8)
    // podmiana subskrypcji istniejącego urządzenia mieści się w limicie
    #expect(r.push.subs.count == 8 && r.push.subs.last == newSub)
  }

  @Test func vapidILockNieNadpisywane() {
    var b = base
    b.push.vapid = RemoteVapid(pub: "a", priv: "b")
    b.account.lock = RemoteLock(at: 1, reason: "too-many-failures")
    let (r, rep) = RemoteOps.apply([.pushVapid(n: 1, vapid: RemoteVapid(pub: "c", priv: "d")), .authLock(n: 2, at: 99)], to: b)
    #expect(r.push.vapid?.pub == "a" && r.account.lock?.at == 1)
    #expect(rep.rejected.map(\.reason) == ["exists"])
  }

  @Test func touchNieCofa() {
    let (r1, _) = RemoteOps.apply([.deviceAdd(n: 1, device: remoteDevice("dev_a")), .deviceTouch(n: 2, id: "dev_a", lastSeenAt: 500, seq: 9)], to: base)
    let (r2, _) = RemoteOps.apply([.deviceTouch(n: 3, id: "dev_a", lastSeenAt: 100, seq: 1)], to: r1)
    #expect(r2.devices[0].lastSeenAt == 500 && r2.devices[0].seq == 9)
  }
}
