// Szkic odpowiedzi agenta jako dane: start po kliknięciu z hashem karty, odpytywanie, dopóki szkic się pisze, gotowy
// tekst do poprawienia, stop, odrzucenie, klasy błędów z zamkniętej listy i szkic, który zniknął razem z prośbą.
// Atrapa transportu, bez usługi i bez portu; nic nie startuje przed kliknięciem.
import Foundation
import Testing
@testable import MOCore

private final class Service: MultiplayerTransport {
  var replies: [String: [MultiplayerCallResult]] = [:]
  var calls: [(key: String, body: [String: Any])] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let key = "\(method) \(path)"
    calls.append((key, body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]))
    var list = replies[key] ?? []
    let r = list.isEmpty ? MultiplayerCallResult.refused(status: 404, code: "not found") : list.removeFirst()
    if list.isEmpty, let last = replies[key]?.last { replies[key] = [last] } else { replies[key] = list }
    done(r)
  }
  var keys: [String] { calls.map(\.key) }
}

private func draft(_ state: String, text: String? = nil, error: String? = nil, limited: Bool = true, agents: Int = 2) -> MultiplayerCallResult {
  var d: [String: Any] = ["taskId": "mpt_1", "state": state, "truncated": false, "masked": 0, "limited": limited, "agentsRead": agents,
                          "startedAt": 1_000]
  if let text { d["text"] = text }
  if let error { d["error"] = error }
  return .ok(try! JSONSerialization.data(withJSONObject: ["ok": true, "draft": d]))
}

private final class Rig {
  let service = Service()
  var timers: [() -> Void] = []
  lazy var model = MultiplayerAnswerDraftModel(client: MultiplayerClient(transport: service), taskId: "mpt_1", pollMs: 10,
                                               after: { [unowned self] _, f in timers.append(f) })
  func tick() { let t = timers; timers = []; t.forEach { $0() } }
}

@Suite struct MultiplayerAnswerDraftTests {
  @Test func startOdpytujeAzGotowyITekstDoPoprawki() {
    let r = Rig()
    #expect(r.service.calls.isEmpty, "nothing starts before the click")
    r.service.replies["POST inbox/mpt_1/draft"] = [draft("drafting")]
    r.service.replies["GET inbox/mpt_1/draft"] = [draft("drafting"), draft("ready", text: "Sam is finishing the export.")]
    r.model.start(contentHash: "H")
    #expect(r.service.calls.first?.body["contentHash"] as? String == "H")
    #expect(r.model.phase == .drafting && r.model.isDrafting && !r.model.canSend)
    r.tick()
    #expect(r.model.phase == .drafting)
    r.tick()
    #expect(r.model.phase == .ready)
    #expect(r.model.text == "Sam is finishing the export.")
    #expect(r.model.limited)
    #expect(r.model.canSend)
    r.model.text += " Back at four."
    #expect(r.model.text.hasSuffix("Back at four."))
    #expect(!r.model.description.contains("Sam"), "no draft text in the description")
    r.tick()
    #expect(r.service.keys == ["POST inbox/mpt_1/draft", "GET inbox/mpt_1/draft", "GET inbox/mpt_1/draft"], "no polling once ready")
  }

  @Test func stopOdrzucenieIWyslanie() {
    let r = Rig()
    r.service.replies["POST inbox/mpt_1/draft"] = [draft("drafting")]
    r.service.replies["POST inbox/mpt_1/draft/stop"] = [draft("stopped")]
    r.service.replies["POST inbox/mpt_1/draft/discard"] = [.ok(Data("{\"ok\":true}".utf8))]
    r.model.start(contentHash: "H")
    r.model.stop()
    #expect(r.model.phase == .stopped)
    r.tick()
    #expect(!r.service.keys.contains("GET inbox/mpt_1/draft"), "a stale poll after the stop reads nothing")
    r.model.discard()
    #expect(r.model.phase == .none && r.model.text.isEmpty)
    #expect(r.service.keys.last == "POST inbox/mpt_1/draft/discard")
    r.service.replies["POST inbox/mpt_1/draft"] = [draft("ready", text: "ok")]
    r.model.start(contentHash: "H")
    r.model.sent()
    #expect(r.model.phase == .gone && !r.model.canSend)
  }

  @Test func bledyZZamknietejListyIZnikniecie() {
    for (code, want) in [("no-agents", MPAnswerDraft.Failure.noAgents), ("runner-missing", .runnerMissing), ("timeout", .timeout),
                         ("too-long", .tooLong), ("other", .other), ("something-new", .other)] {
      let r = Rig()
      r.service.replies["POST inbox/mpt_1/draft"] = [draft("failed", error: code)]
      r.model.start(contentHash: "H")
      #expect(r.model.phase == .failed(want), "\(code)")
    }
    let r = Rig()
    r.service.replies["POST inbox/mpt_1/draft"] = [.refused(status: 409, code: "content-changed")]
    r.model.start(contentHash: "old")
    #expect(r.model.phase == .refused("content-changed"))
    r.service.replies["GET inbox/mpt_1/draft"] = [.refused(status: 404, code: "no-draft")]
    r.model.refresh()
    #expect(r.model.phase == .gone)
    r.service.replies["POST inbox/mpt_1/draft"] = [.failed]
    r.model.start(contentHash: "H")
    #expect(r.model.phase == .unreachable)
  }
}

@Suite struct MultiplayerAnswerDraftRetryTests {
  @Test func brakOdpowiedziUslugiWTrakciePisaniaPonawiaOdczyt() {
    let r = Rig()
    r.service.replies["POST inbox/mpt_1/draft"] = [draft("drafting")]
    r.service.replies["GET inbox/mpt_1/draft"] = [.failed, .failed, draft("ready", text: "ok")]
    r.model.start(contentHash: "H")
    r.tick()
    #expect(r.model.phase == .drafting, "one miss is not an error")
    r.tick()
    #expect(r.model.phase == .drafting)
    r.tick()
    r.tick()
    #expect(r.model.phase == .ready)
    let r2 = Rig()
    r2.service.replies["POST inbox/mpt_1/draft"] = [draft("drafting")]
    r2.service.replies["GET inbox/mpt_1/draft"] = [.failed]
    r2.model.start(contentHash: "H")
    for _ in 0..<(MultiplayerAnswerDraftModel.missesAllowed + 2) { r2.tick() }
    #expect(r2.model.phase == .unreachable, "after several misses the card says the draft didn't work")
  }
}
