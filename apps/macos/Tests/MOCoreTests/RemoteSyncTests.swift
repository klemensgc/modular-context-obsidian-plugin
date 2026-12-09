// RemoteSync (WP-REMOTE, PLAN §5.3, §5.4): MAC na surowym napisie przed parsowaniem, nonce, pobłażliwe dekodowanie.
import Foundation
import Testing
@testable import MOCore

let remoteSupKey = Data((1...32).map { UInt8($0) })

func remoteJWK(_ b: UInt8) -> RemoteJWK {
  RemoteJWK(x: B64URL.encode(Data(repeating: b, count: 32)), y: B64URL.encode(Data(repeating: b &+ 1, count: 32)))
}

func syncBody(_ payload: String, key: Data = remoteSupKey, mac: String? = nil) -> Data {
  let m = mac ?? RemoteSync.mac(payload: payload, supKey: key)
  return try! JSONSerialization.data(withJSONObject: ["ok": true, "payload": payload, "mac": m])
}

@Suite struct RemoteSyncTests {
  @Test func wektorMAC() {
    #expect(B64URL.encode(remoteSupKey) == "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA")
    let p = #"{"v":1,"rev":3,"status":{"gate":"listening","port":47961},"pending":[],"ops":[]}"#
    #expect(RemoteSync.mac(payload: p, supKey: remoteSupKey) == "69Q5Tg5F3mdFmSoZQVIuYW_ed3ZDYlcE9FnQv1f-1ko")
  }

  @Test func poprawnaOdpowiedz() throws {
    let p = #"{"v":1,"nonce":"abc","at":5,"status":{"gate":"listening","port":47961,"extra":1},"pending":[],"ops":[],"more":true}"#
    let r = try RemoteSync.verify(syncBody(p), supKey: remoteSupKey, nonce: "abc").get()
    #expect(r.status.gate == "listening" && r.status.port == 47961 && r.at == 5)
    #expect(r.ops.isEmpty && r.pending.isEmpty && r.skipped == 0)
  }

  @Test func jedenZmienionyBajtToOdrzucenie() {
    let p = #"{"v":1,"nonce":"abc","status":{},"pending":[],"ops":[]}"#
    let mac = RemoteSync.mac(payload: p, supKey: remoteSupKey)
    let p2 = p.replacingOccurrences(of: "\"v\":1", with: "\"v\":2")
    #expect(RemoteSync.verify(syncBody(p2, mac: mac), supKey: remoteSupKey, nonce: "abc") == .failure(.badMAC))
    #expect(RemoteSync.verify(syncBody(p, key: Data(repeating: 9, count: 32)), supKey: remoteSupKey, nonce: "abc") == .failure(.badMAC))
    #expect(RemoteSync.verify(syncBody(p, mac: "!!"), supKey: remoteSupKey, nonce: "abc") == .failure(.badMAC))
    #expect(RemoteSync.verify(Data("{}".utf8), supKey: remoteSupKey, nonce: "abc") == .failure(.badEnvelope))
    #expect(RemoteSync.verify(Data(#"{"ok":false,"payload":"{}","mac":"x"}"#.utf8), supKey: remoteSupKey, nonce: "abc") == .failure(.badEnvelope))
  }

  @Test func macSprawdzanyPrzedParsowaniem() {
    #expect(RemoteSync.verify(syncBody("not json"), supKey: remoteSupKey, nonce: "abc") == .failure(.badPayload))
    #expect(RemoteSync.verify(syncBody("not json", mac: RemoteSync.mac(payload: "x", supKey: remoteSupKey)),
                              supKey: remoteSupKey, nonce: "abc") == .failure(.badMAC))
  }

  @Test func innyNonceToOdrzucenie() {
    let p = #"{"v":1,"nonce":"abc","status":{},"pending":[],"ops":[]}"#
    #expect(RemoteSync.verify(syncBody(p), supKey: remoteSupKey, nonce: "abd") == .failure(.badNonce))
    let bez = #"{"v":1,"status":{},"pending":[],"ops":[]}"#
    #expect(RemoteSync.verify(syncBody(bez), supKey: remoteSupKey, nonce: "abc") == .failure(.badNonce))
  }

  @Test func poblazliweDekodowaniePendingIOps() throws {
    let dev: [String: Any] = ["id": "dev_0123456789abcdef", "name": "Test phone", "kind": "iphone",
                              "signPub": ["kty": "EC", "crv": "P-256", "x": "AA", "y": "BB", "ext": true],
                              "ecdhPub": ["kty": "EC", "crv": "P-256", "x": "CC", "y": "DD"]]
    let payload: [String: Any] = [
      "v": 1, "nonce": "n1", "status": ["gate": 5],
      "pending": [
        ["id": "pend_1", "device": dev, "words": "amber · fox · 42", "via": "passkey", "createdAt": 1, "expiresAt": 2, "x": 1],
        ["id": "pend_2"],
      ],
      "ops": [
        ["n": 1, "op": "auth.lock", "at": 100],
        ["n": 2, "op": "future.op", "x": 1],
        ["n": 3, "op": "device.touch", "id": "dev_x"],
        ["n": "4", "op": "auth.lock", "at": 1],
        ["n": 5, "op": "push.unsub", "deviceId": "dev_x", "extra": [1, 2]],
        ["n": true, "op": "auth.lock", "at": 1],
      ],
    ]
    let text = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    let r = try RemoteSync.verify(syncBody(text), supKey: remoteSupKey, nonce: "n1").get()
    #expect(r.status == RemoteSyncStatus())
    #expect(r.pending.map(\.id) == ["pend_1"])
    #expect(r.pending[0].device.signPub.x == "AA")
    #expect(r.ops == [.authLock(n: 1, at: 100), .pushUnsub(n: 5, deviceId: "dev_x")])
    #expect(r.skipped == 5)
  }
}
