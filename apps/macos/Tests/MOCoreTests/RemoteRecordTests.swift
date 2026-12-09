// RemoteRecord (WP-REMOTE, PLAN §5.1): nazwy pól JSON co do litery, null zamiast pominięcia, projekcja state bez
// macKeys, limity, rekord z przyszłą wersją = nieczytelny, dekoder pobłażliwy na nieznane pola i ścisły na typy.
import CryptoKit
import Foundation
import Testing
@testable import MOCore

func remoteDevice(_ id: String, key: UInt8 = 1, revoked: Int64? = nil) -> RemoteDevice {
  RemoteDevice(id: id, name: "Test phone", kind: "iphone", signPub: remoteJWK(key), ecdhPub: remoteJWK(key &+ 50),
               createdAt: 10, approvedVia: "password", lastSeenAt: 10, seq: 0, validAfter: 10, revokedAt: revoked)
}

func remoteJSONObject(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

@Suite struct RemoteRecordTests {
  @Test func nazwyPolCoDoLitery() {
    var r = RemoteRecord.fresh(macName: "Studio Mac")
    r.devices = [remoteDevice("dev_0123456789abcdef")]
    let o = remoteJSONObject(r.encoded())
    #expect(Set(o.keys) == ["v", "rev", "ack", "enabled", "origin", "tailnetOnly", "mac", "macKeys", "sessionKey", "account", "devices", "push"])
    #expect(o["origin"] is NSNull)
    #expect(Set((o["mac"] as! [String: Any]).keys) == ["id", "name", "ecdhPub"])
    #expect(Set((o["macKeys"] as! [String: Any]).keys) == ["ecdhPriv"])
    let acct = o["account"] as! [String: Any]
    #expect(Set(acct.keys) == ["id", "email", "password", "passkeys", "lock"])
    #expect(acct["email"] is NSNull && acct["password"] is NSNull && acct["lock"] is NSNull)
    let dev = (o["devices"] as! [[String: Any]])[0]
    #expect(Set(dev.keys) == ["id", "name", "kind", "signPub", "ecdhPub", "createdAt", "approvedVia", "lastSeenAt", "seq", "validAfter", "revokedAt"])
    #expect(dev["revokedAt"] is NSNull)
    #expect(Set((dev["signPub"] as! [String: Any]).keys) == ["kty", "crv", "x", "y"])
    let push = o["push"] as! [String: Any]
    #expect(Set(push.keys) == ["enabled", "vapid", "subs"] && push["vapid"] is NSNull)
    #expect(r.mac.id.hasPrefix("mac_") && r.mac.id.count == 20)
    #expect(r.account.id.hasPrefix("acct_") && r.account.id.count == 21)
    #expect(B64URL.decode(r.sessionKey)?.count == 32)
    #expect(!r.enabled && r.tailnetOnly)
  }

  @Test func roundTripZHaslemIPasskeyem() {
    var r = RemoteRecord.fresh(macName: "Studio Mac")
    r.origin = "https://studio.example.ts.net"
    r.account.password = RemotePasswordVerifier(alg: "pbkdf2-sha256", iter: 600_000, salt: "AA", hash: "BB", setAt: 5)
    r.account.passkeys = [RemotePasskey(id: "cred", pub: "pub", alg: -7, signCount: 0, name: "iPhone", createdAt: 1, createdBy: "dev_x")]
    r.account.lock = RemoteLock(at: 9, reason: "too-many-failures")
    r.devices = [remoteDevice("dev_a", revoked: 77)]
    r.push = RemotePush(enabled: true, vapid: RemoteVapid(pub: "p", priv: "q"),
                        subs: [RemotePushSub(deviceId: "dev_a", endpoint: "https://push.example/x", p256dh: "k", auth: "a", createdAt: 3)])
    #expect(RemoteRecord.decode(r.encoded()) == .ok(r))
  }

  @Test func jwkZCryptoKit() throws {
    let k = P256.KeyAgreement.PrivateKey()
    let j = RemoteJWK(privateKey: k)
    #expect(j.kty == "EC" && j.crv == "P-256")
    #expect(B64URL.decode(j.x)?.count == 32 && B64URL.decode(j.y)?.count == 32 && B64URL.decode(j.d!)?.count == 32)
    #expect(!j.x.contains("=") && !j.x.contains("+") && !j.x.contains("/"))
    let back = try P256.KeyAgreement.PrivateKey(rawRepresentation: B64URL.decode(j.d!)!)
    #expect(RemoteJWK(publicKey: back.publicKey) == RemoteJWK(publicKey: k.publicKey))
  }

  @Test func stateBezMacKeys() throws {
    let r = RemoteRecord.fresh(macName: "Studio Mac")
    let text = String(decoding: try RemoteJSON.encoder.encode(r.state), as: UTF8.self)
    #expect(!text.contains("macKeys"))
    #expect(!text.contains("ecdhPriv"))
    #expect(!text.contains("\"d\""))
    #expect(!text.contains(r.macKeys.ecdhPriv.d!))
    #expect(text.contains(r.sessionKey) && text.contains(r.mac.id))
  }

  @Test func limity() {
    var r = RemoteRecord.fresh(macName: "Studio Mac")
    r.devices = (0..<8).map { remoteDevice("dev_\($0)", key: UInt8($0)) } + [remoteDevice("dev_old", revoked: 1)]
    #expect(r.withinLimits)
    r.devices.append(remoteDevice("dev_9", key: 99))
    #expect(!r.withinLimits)
    #expect(RemoteRecord.maxDevices == 8 && RemoteRecord.maxPasskeys == 8 && RemoteRecord.maxSubs == 8)
  }

  @Test func stanDlaUslugiPrzycinaNajstarszeOdwolania() {
    var r = RemoteRecord.fresh(macName: "Studio Mac")
    let revoked = (0..<100).map { remoteDevice("dev_r\($0)", revoked: Int64(5000 + ($0 * 37) % 100)) }
    let active = (0..<3).map { remoteDevice("dev_a\($0)", key: UInt8(10 + $0)) }
    r.devices = revoked
    r.devices.insert(active[0], at: 0); r.devices.insert(active[1], at: 40); r.devices.append(active[2])
    let sent = r.state.devices
    #expect(r.devices.count == 103, "rekord trzyma całą historię")
    #expect(sent.count == RemoteState.maxDevicesSent)
    #expect(active.allSatisfy { a in sent.contains { $0.id == a.id } })
    let cutoff = Int64(5000 + 100 - (RemoteState.maxDevicesSent - active.count))
    #expect(sent.compactMap(\.revokedAt).allSatisfy { $0 >= cutoff })
    #expect(sent.map(\.id) == r.devices.map(\.id).filter { id in sent.contains { $0.id == id } }, "kolejność z rekordu")
    let left = Set(r.devices.filter { d in d.revokedAt != nil && !sent.contains { $0.id == d.id } }.map(\.signPub.x))
    #expect(Set(r.state.revokedKeys) == left && !left.isEmpty, "klucze odwołań spoza listy idą osobno")
    #expect(remoteJSONObject(try! RemoteJSON.encoder.encode(r.state))["revokedKeys"] != nil)
    r.devices = Array(r.devices.prefix(64))
    #expect(r.state.devices == r.devices, "w limicie bez zmian")
    #expect(r.state.revokedKeys.isEmpty)
    #expect(remoteJSONObject(try! RemoteJSON.encoder.encode(r.state))["revokedKeys"] == nil, "pole nie idzie, gdy nic nie wypadło")
  }

  @Test func przyszlaWersjaIZlyTypIPobłażliwość() {
    var o = remoteJSONObject(RemoteRecord.fresh(macName: "Studio Mac").encoded())
    o["future"] = ["x": 1]
    #expect({ if case .ok = RemoteRecord.decode(try! JSONSerialization.data(withJSONObject: o)) { return true }; return false }())
    o["v"] = 2
    #expect(RemoteRecord.decode(try! JSONSerialization.data(withJSONObject: o)) == .futureVersion(2))
    o["v"] = 1
    o["enabled"] = "yes"
    #expect(RemoteRecord.decode(try! JSONSerialization.data(withJSONObject: o)) == .bad)
    #expect(RemoteRecord.decode(Data("nope".utf8)) == .bad)
  }

  @Test func base64url() {
    #expect(B64URL.decode("AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA") == Data((1...32).map { UInt8($0) }))
    #expect(B64URL.decode("AA==") == nil)
    #expect(B64URL.decode("A") == nil)
    #expect(B64URL.encode(Data([0xfb, 0xff])) == "-_8")
  }
}
