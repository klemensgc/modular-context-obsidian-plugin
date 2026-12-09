// Settings › remote access: the device row with Revoke says that a phone which knows the password can sign in again,
// so the password should change too. Revoke itself works as before.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@Suite struct SettingsRemoteRevokeNoteTests {
  @Test func revokeRowSaysThePasswordStillSignsIn() throws {
    var r = RemoteRecord.fresh(macName: "Test Mac")
    r.enabled = true
    let key = RemoteJWK(x: "AAAA", y: "BBBB")
    r.devices = [RemoteDevice(id: "dev_00000000000000aa", name: "Test phone", kind: "iphone", signPub: key, ecdhPub: key,
                              createdAt: 0, approvedVia: "password", lastSeenAt: 0, seq: 1, validAfter: 0, revokedAt: nil)]
    var s = SettingsState()
    s.section = .remote
    s.screen = .section
    s.remote = RemotePaneInput(vault: .record(r), now: 1_000)
    let it = try #require(SettingsRows.remote(s, SettingsActions()).items.first { $0.id == "device:dev_00000000000000aa" })
    #expect(it.remove != nil, "the device row offers revoke")
    #expect(it.help.contains { $0.text == "A phone that knows the password can sign in again, so change the password too." },
            "help: \(it.help.map(\.text))")
  }
}
