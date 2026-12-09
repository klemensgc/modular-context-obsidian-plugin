// Realne stany kontraktu (`core/.../testing/contract/states.json`, jedyne źródło): dla każdego stanu klient aplikacji
// wylicza te same akcje co wzorzec, pokazuje konkretne zdanie i po odmowie niczego nie wysyła (`own/send` nie pada).
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()

private struct State {
  var name: String
  var route: String
  var status: Int
  var answer: Data
  var actions: [String]
}

private func states() throws -> [State] {
  let d = try Data(contentsOf: repo.appendingPathComponent("core/packages/daemon/src/multiplayer/testing/contract/states.json"))
  let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
  let list = try #require(o["states"] as? [[String: Any]])
  return try list.map { s in
    var a = try JSONSerialization.data(withJSONObject: try #require(s["answer"]), options: [.sortedKeys])
    // Zastępniki wzorca → wartości o kształcie usługi.
    var text = String(decoding: a, as: UTF8.self)
    text = text.replacingOccurrences(of: "<previewToken>", with: "mpw_" + String(repeating: "0", count: 36))
    text = text.replacingOccurrences(of: "<peer>", with: "peer_0000000000000001")
    a = Data(text.utf8)
    return State(name: try #require(s["name"] as? String), route: try #require(s["route"] as? String),
                 status: try #require(s["status"] as? Int), answer: a, actions: try #require(s["actions"] as? [String]))
  }
}

private func result(_ s: State) -> MultiplayerCallResult {
  s.status == 200 ? .ok(s.answer) : .refused(status: s.status, code: MultiplayerDecode.errorCode(s.answer))
}

/// Zdanie, które klient ma pokazać w danym stanie (konkretne, nie ogólne „refused”).
private let expectedText: [String: String] = [
  "preview-allowed": "ready to send to mini",
  "preview-masked": "parts were hidden · read the text, then send again",
  "preview-blocked": "looks like a secret · remove it, preview again · nothing was sent",
  "role-revoked": "mini no longer takes prompts from this Mac · nothing was sent",
  "no-address": "this Mac has no Tailscale address yet · nothing was sent",
  "preview-expired": "the preview expired · preview again · nothing was sent",
  "reconfirm-required": "confirm the hidden parts again · nothing was sent",
]

@Suite struct MultiplayerStatesTests {
  @Test func kazdyStanMaTeSameAkcjeIKonkretneZdanie() throws {
    let all = try states()
    #expect(Set(all.map(\.name)) == Set(expectedText.keys))
    for s in all {
      let d = MultiplayerSendGate.decide(result(s), name: "mini")
      #expect(d.actions.map(\.rawValue) == s.actions, "\(s.name)")
      #expect(d.text == expectedText[s.name], "\(s.name)")
      #expect(!d.text.contains("refused by the service"), "\(s.name)")
      if s.name == "preview-masked" { #expect(d.exactText?.contains("[redacted:hex]") == true) }
    }
  }

  @Test func poOdmowieNicNieWychodzi() throws {
    for s in try states() {
      let t = FakeMPTransport()
      let flow = MultiplayerSendFlow(client: MultiplayerClient(transport: t))
      // Każda odpowiedź stanu wraca na podgląd; tak samo wyglądałaby po `own/send`.
      t.replies["POST own/preview"] = result(s)
      t.replies["POST own/send"] = t.json(["ok": true])
      flow.preview(to: "peer_0000000000000001", name: "mini", sid: "dddddddd-4444-4444-8444-444444444444", text: "x") { _ in }
      let sent = flow.send { _ in }
      let sends = t.posts.filter { $0 == "own/send" }.count
      if s.actions == ["send"] {
        #expect(sent && sends == 1, "\(s.name)")
        // Token jednorazowy: drugie `Send` nic nie wysyła.
        #expect(!flow.send { _ in })
      } else {
        #expect(!sent && sends == 0, "\(s.name)")
      }
      if s.actions == ["reconfirm"] {
        #expect(flow.send(reconfirmed: true) { _ in })
        #expect(t.posts.filter { $0 == "own/send" }.count == 1)
        // Druga zgoda trafia do usługi, która ją sprawdza.
        #expect(t.calls.last?.body["confirm"] as? String == "EcgNXUFJd5tvYm2gwVw3m6XUwEuA5JXLDlJft0KayEI")
      }
    }
  }
}
