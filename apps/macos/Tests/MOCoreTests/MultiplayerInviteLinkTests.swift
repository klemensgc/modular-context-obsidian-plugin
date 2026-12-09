// Link z zaproszeniem po stronie aplikacji: dekoder odrzuca to samo co `parseInviteLink` usługi (te same przypadki
// co w `schema.test.ts`), a klient woła trasy `peers/link`, `peers/links/revoke` i `peers/join` z właściwym ciałem.
// Bez sieci i bez usługi (atrapa transportu).
import Foundation
import Testing
@testable import MOCore

private let now: Int64 = 1_800_000_000_000
private let ok: [String: Any] = ["v": 1, "a": "https://nora-mac.example.ts.net:8443", "n": "Nora", "k": String(repeating: "K", count: 43),
                                 "t": String(repeating: "t", count: 43), "e": now + 3_600_000]

private func b64url(_ d: Data) -> String {
  d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
private func enc(_ o: [String: Any]) -> String {
  MultiplayerInviteLink.prefix + b64url(try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]))
}
private func encText(_ s: String) -> String { MultiplayerInviteLink.prefix + b64url(Data(s.utf8)) }
private func with(_ k: String, _ v: Any) -> [String: Any] { var o = ok; o[k] = v; return o }

@Suite struct MultiplayerInviteLinkTests {
  @Test func decodesTheFieldsAndShowsNameAndHost() {
    let l = MultiplayerInviteLink.decode(enc(ok), nowMs: now)
    #expect(l == MultiplayerInviteLink(address: "https://nora-mac.example.ts.net:8443", displayName: "Nora", keyId: String(repeating: "K", count: 43),
                                       secret: String(repeating: "t", count: 43), expiresAtMs: now + 3_600_000))
    #expect(l?.host == "nora-mac.example.ts.net")
    #expect(l?.summary == "Nora · nora-mac.example.ts.net")
    #expect(MultiplayerInviteLink.decode(enc(with("a", "https://nora.example.ts.net:9000")), nowMs: now)?.host == "nora.example.ts.net:9000")
  }

  /// Ten sam link, który zakodowała usługa (`encodeInviteLink`: kolejność pól v, a, n, k, t, e).
  @Test func readsTheServiceEncoding() {
    let json = #"{"v":1,"a":"https://nora.example.ts.net:8443","n":"Nóra","k":"\#(String(repeating: "K", count: 43))","t":"\#(String(repeating: "t", count: 43))","e":\#(now + 1)}"#
    #expect(MultiplayerInviteLink.decode(encText(json), nowMs: now)?.displayName == "Nóra")
  }

  @Test func refusesWhatTheServiceRefuses() {
    let bad: [(String, String)] = [
      ("scheme", "https://join#v1." + String(enc(ok).dropFirst(MultiplayerInviteLink.prefix.count))),
      ("no #", enc(ok).replacingOccurrences(of: "#", with: "/")),
      ("version prefix", enc(ok).replacingOccurrences(of: "#v1.", with: "#v2.")),
      ("v", enc(with("v", 2))),
      ("v as true", enc(with("v", true))),
      ("not base64url", MultiplayerInviteLink.prefix + "abc+/="),
      ("not JSON", encText("not json")),
      ("array", encText("[1,2]")),
      ("http", enc(with("a", "http://nora.example.ts.net:8443"))),
      ("other domain", enc(with("a", "https://nora.example.com:8443"))),
      ("ts.net lookalike", enc(with("a", "https://nora.ts.net.example.com"))),
      ("port 443", enc(with("a", "https://nora.example.ts.net:443"))),
      ("port 0", enc(with("a", "https://nora.example.ts.net:0"))),
      ("port too big", enc(with("a", "https://nora.example.ts.net:70000"))),
      ("path", enc(with("a", "https://nora.example.ts.net:8443/x"))),
      ("login in address", enc(with("a", "https://u@nora.example.ts.net:8443"))),
      ("upper case", enc(with("a", "https://Nora.example.ts.net:8443"))),
      ("local address", enc(with("a", "http://127.0.0.1:47960"))),
      ("control character in the name", enc(with("n", "No\u{07}ra"))),
      ("direction override in the name", enc(with("n", "Nora\u{202E}"))),
      ("zero width in the name", enc(with("n", "No\u{200B}ra"))),
      ("new line in the name", enc(with("n", "No\nra"))),
      ("not NFC", enc(with("n", "Ne\u{0301}ra"))),
      ("name with spaces around", enc(with("n", " Nora"))),
      ("empty name", enc(with("n", ""))),
      ("long name", enc(with("n", String(repeating: "N", count: 61)))),
      ("short key id", enc(with("k", String(repeating: "K", count: 42)))),
      ("long secret", enc(with("t", String(repeating: "t", count: 44)))),
      ("secret with other characters", enc(with("t", String(repeating: "t", count: 42) + "="))),
      ("extra field", enc(with("login", "nora@example.test"))),
      ("private key", enc(with("d", "x"))),
      ("missing field", enc(ok.filter { $0.key != "e" })),
      ("expiry as text", enc(with("e", String(now + 3_600_000)))),
      ("expiry as fraction", enc(with("e", Double(now) + 0.5))),
      ("expired", enc(with("e", now))),
      ("far in the future", enc(with("e", now + 3 * 24 * 60 * 60 * 1000))),
      ("too long", enc(with("n", "N")) + String(repeating: "A", count: 1100)),
    ]
    for (label, text) in bad {
      #expect(MultiplayerInviteLink.decode(text, nowMs: now) == nil, "\(label)")
    }
  }

  @Test func clientCallsTheLinkRoutes() {
    let t = FakeMPTransport()
    let link = enc(ok)
    t.replies["POST peers/link"] = t.json(["ok": true, "link": link, "expiresAt": now + 1])
    t.replies["POST peers/links/revoke"] = t.json(["ok": true, "revoked": 2])
    t.replies["POST peers/join"] = .refused(status: 409, code: "update-needed")
    let c = MultiplayerClient(transport: t)
    var made: Result<MultiplayerLinkMade, MultiplayerCallError>?
    c.link { made = $0 }
    #expect(made == .success(MultiplayerLinkMade(link: link, expiresAt: now + 1)))
    var revoked: MultiplayerCallResult?
    c.revokeLinks { revoked = $0 }
    if case .ok = revoked {} else { Issue.record("revoke: \(String(describing: revoked))") }
    var joined: MultiplayerCallResult?
    c.join(link: link) { joined = $0 }
    #expect(joined == .refused(status: 409, code: "update-needed"))
    #expect(t.posts == ["peers/link", "peers/links/revoke", "peers/join"])
    #expect(t.calls[0].body.isEmpty && t.calls[1].body.isEmpty)
    #expect(t.calls[2].body.count == 1 && t.calls[2].body["link"] as? String == link)
    t.replies["POST peers/link"] = .refused(status: 403, code: "app-only")
    c.link { made = $0 }
    #expect(made == .failure(.refused(status: 403, code: "app-only")))
  }

  @Test func pairOutcomeCarriesTheLinkMarks() {
    let d = try! JSONSerialization.data(withJSONObject: ["ok": true, "delivered": true,
                                                        "peer": ["peerId": "peer_0123456789abcdef", "state": "unconfirmed", "viaLink": true, "linkKeyMismatch": true]])
    let o = MultiplayerPairOutcome.decode(d)
    #expect(o?.peer?.viaLink == true && o?.peer?.linkKeyMismatch == true)
    let plain = try! JSONSerialization.data(withJSONObject: ["ok": true, "delivered": true, "peer": ["peerId": "peer_0123456789abcdef", "state": "invited-out"]])
    #expect(MultiplayerPairOutcome.decode(plain)?.peer?.viaLink == nil)
  }

  @Test func peersRowDecodesLinkFields() throws {
    let row: [String: Any] = ["peerId": "peer_0123456789abcdef", "displayName": "Nora", "address": "https://nora-mac.example.ts.net:8443",
                              "state": "unconfirmed", "role": "person", "sameLogin": false, "viaLink": true, "linkKeyMismatch": true]
    let withLink = try MultiplayerDecode.peers(JSONSerialization.data(withJSONObject: ["ok": true, "peers": [row]]))
    #expect(withLink.first?.viaLink == true && withLink.first?.linkKeyMismatch == true)
    var plainRow = row
    plainRow["viaLink"] = nil
    plainRow["linkKeyMismatch"] = nil
    let plain = try MultiplayerDecode.peers(JSONSerialization.data(withJSONObject: ["ok": true, "peers": [plainRow],
                                                                                    "linkEnded": [["displayName": "Sam", "address": "https://sam.example.ts.net", "why": "link-used", "at": now]]]))
    #expect(plain.first?.viaLink == nil && plain.first?.linkKeyMismatch == nil)
    #expect(plain.first?.state == "unconfirmed")
  }
}
