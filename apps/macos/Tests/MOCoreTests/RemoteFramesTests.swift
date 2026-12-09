// RemoteFrames (WP-REMOTE, PLAN §5.2): jedna linia JSON z \n na końcu, bez \n w środku, ≤ 256 KB, kształt pól.
import Foundation
import Testing
@testable import MOCore

@Suite struct RemoteFramesTests {
  func check(_ d: Data) -> [String: Any] {
    #expect(d.last == 0x0A)
    #expect(!d.dropLast().contains(0x0A))
    return remoteJSONObject(d.dropLast())
  }

  @Test func hello() throws {
    let k = RemoteFrames.newSupKey()
    #expect(k.count == 32 && k != RemoteFrames.newSupKey())
    let o = check(try RemoteFrames.hello(supKey: remoteSupKey))
    #expect(Set(o.keys) == ["t", "v", "supKey"])
    #expect(o["t"] as? String == "remote.hello" && o["v"] as? Int == 1)
    #expect(o["supKey"] as? String == "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA")
  }

  @Test func stateZNowaLiniaWNazwie() throws {
    var r = RemoteRecord.fresh(macName: "Studio\nMac")
    r.devices = [{ var d = remoteDevice("dev_a"); d.name = "Test\nphone\r"; return d }()]
    let d = try RemoteFrames.state(n: 3, state: r.state)
    let o = check(d)
    #expect(!d.contains(0x0D))
    #expect(Set(o.keys) == ["t", "v", "n", "state"])
    #expect(o["t"] as? String == "remote.state" && o["n"] as? Int == 3)
    let st = o["state"] as! [String: Any]
    #expect(st["macKeys"] == nil)
    #expect((st["mac"] as! [String: Any])["name"] as? String == "Studio\nMac")
    let text = String(decoding: d, as: UTF8.self)
    #expect(!text.contains("ecdhPriv"))
  }

  @Test func stateNull() throws {
    let o = check(try RemoteFrames.state(n: 1, state: nil))
    #expect(o["state"] is NSNull)
  }

  @Test func deny() throws {
    let o = check(try RemoteFrames.deny(pendingId: "pend_0123456789abcdef"))
    #expect(Set(o.keys) == ["t", "v", "pendingId"] && o["t"] as? String == "remote.deny")
  }

  @Test func limit256KB() throws {
    var r = RemoteRecord.fresh(macName: "Studio Mac")
    r.mac.name = String(repeating: "a", count: 300 * 1024)
    #expect(throws: RemoteFrameError.self) { try RemoteFrames.state(n: 1, state: r.state) }
    r.mac.name = String(repeating: "a", count: 200 * 1024)
    #expect(try RemoteFrames.state(n: 1, state: r.state).count <= RemoteFrames.maxLineBytes + 1)
    // Granica: linia dokładnie 256 KB przechodzi, o bajt dłuższa nie.
    let over = String(repeating: "x", count: RemoteFrames.maxLineBytes)
    #expect(throws: RemoteFrameError.self) { try RemoteFrames.deny(pendingId: over) }
  }
}
