// „Ask for context” (`OwnContextPrompt`, `RightSurface.ask`, `RightSurfaceDriver.askContext`, `RightSurfaceLink`):
// przycisk stoi tylko przy agencie, który przyjmuje prompt; klik otwiera szkic z dokładnie tym zdaniem i adresatem
// wybranego agenta i niczego nie wysyła; wysyłkę robi dopiero Send człowieka (jedno `own/preview`, jedno `own/send`).
// Szablon prosi o streszczenie bez treści plików i sekretów i nie niesie ścieżek ani wartości.
import Foundation
import Testing
@testable import MOCore

private final class Transport: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [String] = []
  var bodies: [String: [String: Any]] = [:]
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let key = "\(method) \(path)"
    calls.append(key)
    if let b = body, let o = try? JSONSerialization.jsonObject(with: b) as? [String: Any] { bodies[key] = o }
    done(replies[key] ?? .refused(status: 404, code: "not found"))
  }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
  var posts: [String] { calls.filter { $0.hasPrefix("POST") } }
}

private let mini = "peer_0000000000000001"
private func sid(_ n: Int) -> String { "00000000-0000-4000-8000-00000000000\(n)" }

private func agent(_ n: Int, _ name: String, agent: String = "claude", state: String = "idle", pending: Bool = false,
                   canTake: Bool = true) -> [String: Any] {
  ["sid": sid(n), "name": name, "project": "infra", "agent": agent, "state": state, "pending": pending, "canTake": canTake]
}

private final class Rig {
  let t = Transport()
  var now: Double = 1_000
  var lefts = 0
  lazy var right = RightSurfaceDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { [unowned self] in self.now })
  lazy var own = OwnDraftDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { [unowned self] in self.now })
  init() {
    t.replies["GET own"] = t.json(["ok": true, "macs": [[
      "peerId": mini, "displayName": "mini", "address": "https://mini.example.ts.net:8443", "state": "active",
      "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any]]])
    t.replies["GET own/\(mini)/agents"] = t.json(["ok": true, "agents": [
      agent(1, "Deploy"), agent(2, "Scraper", state: "working", canTake: false), agent(3, "Backup", pending: true, canTake: false),
      agent(4, "Mailer", agent: "codex"),
    ]])
    RightSurfaceLink.wire(right, to: own, left: { [unowned self] in self.lefts += 1 })
    right.show(peerId: mini, focus: true)
  }
  var rows: [RightAgentRow] {
    right.surface.rows().main.compactMap { r in if case let .agent(a) = r { return a }; return nil }
  }
}

@Suite struct OwnContextPromptTests {
  @Test func templateIsOneEnglishSentenceWithoutValues() {
    let t = OwnContextPrompt.text
    #expect(t.hasPrefix("Give me a short summary"))
    for part in ["the goal", "what is done", "what is left", "another Mac", "file contents", "secrets"] {
      #expect(t.contains(part), "\(part)")
    }
    // Bez ścieżek, znaków sterujących i niczego, co wygląda na wartość: przechodzi przez filtr szkicu bez zmian.
    #expect(!t.contains("/") && !t.contains("~") && !t.contains("=") && !t.contains("\n"))
    #expect(OwnText.clean(t, OwnDraft.maxText) == t && t.count < 400)
  }

  @Test func offeredOnlyWhereTheAgentTakesAPromptNow() {
    let r = Rig()
    #expect(r.rows.map(\.askable) == [true, false, false, false], "wolny Claude tak; zajęty, czekający na zgodę i Codex nie")
    #expect(r.rows.map(\.word) == ["idle", "working · after its turn", "needs approval", "Codex · no prompts"])
    var s = r.right.surface
    #expect(s.ask(sid(2)) == nil && s.ask(sid(4)) == nil && s.ask(sid(3)) == nil)
  }

  /// Klik w „Ask for context”: szkic z tym zdaniem do wybranego agenta, fokus na szkicu, żadnej wysyłki.
  @Test func askOpensTheDraftWithTheTemplateAndSendsNothing() {
    let r = Rig()
    let before = r.t.posts
    r.right.askContext(sid(1))
    #expect(r.own.desk.draft?.addressee == OwnAddressee(peerId: mini, mac: "mini", sid: sid(1), agent: "Deploy"))
    #expect(r.own.desk.draft?.text == OwnContextPrompt.text)
    #expect(r.own.desk.draft?.phase == .editing && r.lefts == 1)
    #expect(r.t.posts == before && before.isEmpty, "nic nie wychodzi bez Send")
    #expect(!r.right.surface.opened && !r.right.surface.focused)
    // Klik przy agencie, który nie przyjmuje promptu, nic nie robi.
    let other = Rig()
    other.right.askContext(sid(2))
    #expect(other.own.desk.draft == nil && other.lefts == 0)
  }

  /// Send człowieka: dokładnie jeden podgląd i jedna wysyłka, z tekstem szablonu.
  @Test func sendAfterAskGoesThroughPreviewOnce() {
    let r = Rig()
    r.t.replies["POST own/preview"] = r.t.json(["ok": true, "preview": [
      "exact": ["to": mini, "sid": sid(1), "text": OwnContextPrompt.text], "masked": ["hits": 0, "strong": 0],
      "previewToken": "mpw_" + String(repeating: "0", count: 36), "confirm": NSNull()] as [String: Any]])
    r.t.replies["POST own/send"] = r.t.json(["ok": true, "task": [
      "id": "mpo_000000000000000000000001", "to": ["peerId": mini, "displayName": "mini", "login": NSNull()],
      "kind": "own-prompt", "state": "delivered", "label": "Sent", "ladder": [] as [Any], "side": NSNull(), "stop": NSNull(),
      "createdAt": 1_000, "endedAt": NSNull(), "live": NSNull(), "quoteHead": "Give me", "answerHead": NSNull()] as [String: Any]])
    r.right.askContext(sid(1))
    RightDraft.press(.send, r.own)
    #expect(r.t.posts == ["POST own/preview", "POST own/send"])
    #expect(r.t.bodies["POST own/preview"]?["text"] as? String == OwnContextPrompt.text)
  }
}
