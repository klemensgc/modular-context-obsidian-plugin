// Autopilot Glauki, etap 1, pakiet F3-APP (projekt §2 stany 3–9, §13): dekoder szkicu (pobłażliwy, na wzorcu
// `core/packages/daemon/src/core/fixtures/api-glauka-draft.json`), automat karty (gotowy, przepięcie, poprawka, undo,
// wysyłka, odmowa, czekanie, wygasanie) i klient tras szkicu na atrapie transportu. Dane zmyślone i neutralne.
import Foundation
import Testing
@testable import MOCore

private let fixtureURL = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("core/packages/daemon/src/core/fixtures/api-glauka-draft.json")

private func fixture() -> [String: Any]? {
  guard let d = try? Data(contentsOf: fixtureURL) else { return nil }
  return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

private func response(_ key: String) -> [String: Any] {
  ((fixture()?["responses"] as? [String: Any])?[key] as? [String: Any]) ?? [:]
}

private func demoDraft(rev: Int = 1, to: String? = "p:0:3", changed: [GlaukaTextRange] = []) -> GlaukaDraft {
  GlaukaDraft(id: "d_0123456789ab", rev: rev, say: "Asks Invoices to fix the VAT rounding.",
              prompt: "Fix the VAT rounding in src/totals.ts, then run npm test.", changed: changed,
              to: to.map { GlaukaDraft.Target(agentId: $0, name: $0 == "p:0:1" ? "Deck" : "Invoices", reason: "named",
                                              reasonText: "You named it.") },
              rows: [GlaukaDraft.Row(agentId: "p:0:2", name: "Docs"),
                     GlaukaDraft.Row(agentId: "p:0:3", name: "Invoices"),
                     GlaukaDraft.Row(agentId: "p:0:1", name: "Deck", group: "working", reach: "working"),
                     GlaukaDraft.Row(agentId: "p:0:4", name: "Forms", reach: "other-terminal",
                                     reachText: "Forms runs in iTerm. Copy and paste there.")],
              expiresAt: 1_894_707_000_000)
}

private let liveSnap = GlaukaReachSnapshot(rows: [
  "p:0:1": .init(group: "working", canPrompt: false), "p:0:2": .init(group: "done", canPrompt: true),
  "p:0:3": .init(group: "done", canPrompt: true), "p:0:4": .init(group: "done", canPrompt: false),
])

@Suite struct GlaukaDraftDecodeTests {
  @Test(.enabled(if: fixture() != nil)) func fixtureDraftDecodes() throws {
    let d = try #require(GlaukaDraft.decode(response("draft")["draft"]))
    #expect(d.id == "d_0123456789ab" && d.rev == 1 && d.origin == "talk" && d.look == nil)
    #expect(d.to?.agentId == "p:0:3" && d.to?.reason == "named")
    #expect(d.rows.count == 3 && d.rows[2].reach == "working")
    #expect(d.marks == [GlaukaTextRange(48, 56)])
    let r = try #require(GlaukaDraft.decode(response("draft-revision")["draft"]))
    #expect(r.rev == 2 && r.changed == [GlaukaTextRange(38, 52)] && r.to?.reason == "picked")
  }

  @Test func recentSimilarLine() throws {
    // Szlif #5: linia „Close to what you sent …” — kto i kiedy; treść cudzego promptu nie jest dekodowana.
    let raw: [String: Any] = ["id": "d_bbbbbbbbbbbb", "prompt": "Fix the hero.", "notices": ["recent-similar"],
                              "similar": ["agent": "Landing", "project": "landing", "at": 1_000_000, "text": "SECRET-OTHER"]]
    let d = try #require(GlaukaDraft.decode(raw))
    #expect(d.similar == GlaukaSimilar(agent: "Landing", project: "landing", at: 1_000_000))
    #expect(d.similarSentence(now: 1_000_000 + 52 * 60_000) == "Close to what you sent Landing 52 min ago")
    #expect(!String(describing: d).contains("SECRET-OTHER"))
    let noAgent = try #require(GlaukaDraft.decode(["id": "d_c", "prompt": "x", "notices": ["recent-similar"],
                                                   "similar": ["project": "docs", "at": 0]]))
    #expect(noAgent.similarSentence(now: 3 * 3_600_000) == "Close to what you sent docs 3 h ago")
    let without = try #require(GlaukaDraft.decode(["id": "d_d", "prompt": "x", "similar": ["agent": "A", "at": 0]]))
    #expect(without.similar == nil)
  }

  @Test func lenient() throws {
    // Brak pól poza id i prompt; zły rev, nieznany reach, zakresy poza tekstem, zdublowany wiersz, zbyt długie say.
    let raw: [String: Any] = ["id": "d_aaaaaaaaaaaa", "prompt": "Run the tests.", "rev": 99, "lang": "de",
                              "say": String(repeating: "a", count: 300), "changed": [[2, 5], [9, 400], [7, 3], "x"],
                              "rows": [["agentId": "p:1", "reach": "teleport"], ["agentId": "p:1"], ["name": "x"]],
                              "to": ["agentId": "p:1"], "flags": ["push", 3], "extra": true]
    let d = try #require(GlaukaDraft.decode(raw))
    #expect(d.rev == 8 && d.lang == "en" && d.say.count == 160)
    #expect(d.changed == [GlaukaTextRange(2, 5), GlaukaTextRange(9, 14)])
    #expect(d.rows.count == 1 && d.rows[0].reach == "unknown" && d.to?.name == "p:1")
    #expect(d.flags == ["push"] && d.flagSentence == "This asks to push. You are sending it yourself.")
    #expect(GlaukaDraft.decode(["id": "d_x"]) == nil)
    #expect(GlaukaDraft.decode(["prompt": "x"]) == nil)
    #expect(GlaukaDraft.decode(["id": "d_x", "prompt": "   "]) == nil)
    #expect(GlaukaDraft.decode(NSNull()) == nil)
  }

  @Test func longPromptClipped() throws {
    let d = try #require(GlaukaDraft.decode(["id": "d_x", "prompt": String(repeating: "b", count: 5000)]))
    #expect(d.prompt.count == 4000)
  }

  @Test func reachFromSnapshot() {
    #expect(GlaukaReachSnapshot.decode(Data(#"{"agents":[{"id":"a","group":"working","canPrompt":false},{"id":"b","group":"done","canPrompt":true,"closed":true}]}"#.utf8))
      == GlaukaReachSnapshot(rows: ["a": .init(group: "working", canPrompt: false)]))
    let ok = GlaukaDraft.Row(agentId: "p:0:2", name: "Docs")
    #expect(GlaukaDraftReach.light(row: ok, snapshot: liveSnap) == .ready)
    #expect(GlaukaDraftReach.light(row: ok, snapshot: nil) == .ready)
    #expect(GlaukaDraftReach.light(row: GlaukaDraft.Row(agentId: "p:0:1", name: "Deck", reach: "ok"), snapshot: liveSnap) == .waiting)
    #expect(GlaukaDraftReach.light(row: GlaukaDraft.Row(agentId: "p:0:4", name: "Forms", reach: "codex"), snapshot: liveSnap) == .unreachable)
    #expect(GlaukaDraftReach.light(row: GlaukaDraft.Row(agentId: "p:9", name: "Gone"), snapshot: liveSnap) == .gone)
  }
}

@Suite struct GlaukaDraftCardTests {
  private func ready() -> GlaukaDraftCard {
    var c = GlaukaDraftCard()
    c.begin(now: 0)
    c.snapshot(liveSnap)
    _ = c.received(demoDraft(), now: 100)
    return c
  }

  @Test func loopKeyPolicy() {
    #expect(GlaukaLoopKeyPolicy.wantsKey(lookActive: true, cardOpen: false))    // patrzy i słucha
    var c = GlaukaDraftCard()
    c.begin(now: 0)
    #expect(c.isOpen && GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: c.isOpen))   // thinking
    #expect(!GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: false))  // linia odłożona albo zdanie
  }

  @Test func lookHint() {
    #expect(GlaukaLookHint.line(lookKey: "⌥V") == "⌥V again or ↵ sends · esc cancels")
    #expect(GlaukaLookHint.line(lookKey: "⌃⌥G") == "⌃⌥G again or ↵ sends · esc cancels")
    #expect(GlaukaLookHint.line(lookKey: "⌥V", phase: .transcribing) == "Transcribing… esc")
    #expect(!GlaukaLookHint.showsWave(.transcribing) && GlaukaLookHint.showsWave(.listening))
  }

  @Test func enterGuard() {
    var c = ready()                                          // szkic przyszedł w 100
    #expect(c.readyAt == 100)
    #expect(c.enterKey(isRepeat: false, now: 400).isEmpty)   // 300 ms
    #expect(c.enterKey(isRepeat: true, now: 800).isEmpty)    // powtórzenie klawisza
    #expect(c.phase == .ready)
    #expect(c.enterKey(isRepeat: false, now: 800) == [sendFx("d_0123456789ab", rev: 1, c)])   // 700 ms
  }

  @Test func readyState() {
    let c = ready()
    #expect(c.phase == .ready && c.target?.name == "Invoices")
    #expect(c.sendLight == .ready && c.wire == .solid && c.versionLabel == nil && !c.canUndo)
  }

  @Test func retarget() {
    var c = ready()
    #expect(c.pick("p:0:2", now: 200) == [.target(draftId: "d_0123456789ab", agentId: "p:0:2")])
    #expect(c.target?.name == "Docs" && c.jumpedAt == 200)
    #expect(c.pick("p:0:2", now: 210).isEmpty)
    #expect(c.pick("p:nope", now: 210).isEmpty)
    // ↓ z Docs = Invoices; ↓↓ dochodzi do końca i stoi.
    #expect(c.move(1, now: 300) == [.target(draftId: "d_0123456789ab", agentId: "p:0:3")])
    _ = c.move(1, now: 301); _ = c.move(1, now: 302)
    #expect(c.target?.name == "Forms" && c.wire == .ghost)
    #expect(c.move(1, now: 303).isEmpty)
    // Nieosiągalny: Enter nie wysyła, zdanie z powodem; Open terminal.
    #expect(c.send(now: 400).isEmpty && c.note == "Forms runs in iTerm. Copy and paste there.")
    #expect(c.openTerminal() == [.openTerminal(agentId: "p:0:4")])
  }

  @Test func revisionAndUndo() {
    var c = ready()
    #expect(c.revise("  ", now: 200).isEmpty)
    #expect(c.revise("add a test too", now: 200) == [.revise(draftId: "d_0123456789ab", message: "add a test too")])
    #expect(c.phase == .revising && c.send(now: 201).isEmpty)
    _ = c.received(demoDraft(rev: 2, changed: [GlaukaTextRange(5, 9)]), now: 1_000)
    #expect(c.phase == .ready && c.versionLabel == "v2 · Undo ⌘Z" && c.canUndo)
    #expect(c.highlighted(now: 6_999) == [GlaukaTextRange(5, 9)] && c.highlighted(now: 7_000).isEmpty)   // Galeria 1A: 6 s
    #expect(c.undo(now: 1_100) == [.undo(draftId: "d_0123456789ab")])
    _ = c.received(demoDraft(rev: 1), now: 1_200)
    #expect(!c.canUndo && c.undo(now: 1_300).isEmpty)
    // Ósma wersja: kolejna poprawka = zdanie, bez trasy.
    _ = c.received(demoDraft(rev: 8), now: 1_400)
    #expect(c.revise("again", now: 1_500).isEmpty && c.note == GlaukaDraftFailure.maxVersions.sentence)
  }

  @Test func sendSentCollapses() {
    var c = ready()
    #expect(c.send(now: 200) == [sendFx("d_0123456789ab", rev: 1, c)])
    #expect(c.phase == .sending && c.wire == .moving)
    #expect(c.send(now: 210).isEmpty)                       // drugi Enter w trakcie = nic
    _ = c.sendResult(sent: true, text: "Sent to Invoices.", now: 500)
    #expect(c.phase == .sent(text: "Sent to Invoices."))
    _ = c.tick(now: 1_999)
    #expect(c.phase == .sent(text: "Sent to Invoices."))
    _ = c.tick(now: 2_000)
    #expect(c.phase == .closed && c.draft == nil)
  }

  @Test func refused() {
    var c = ready()
    _ = c.send(now: 200)
    _ = c.sendResult(sent: false, text: "Invoices didn't take the prompt. Check its terminal before you try again.", now: 300)
    #expect(c.phase == .ready && c.note?.hasPrefix("Invoices didn't take") == true)
    // Usługa: 409 rev — karta zostaje, zdanie.
    _ = c.send(now: 400)
    _ = c.failed(.staleRev, now: 410)
    #expect(c.phase == .ready && c.note == GlaukaDraftFailure.staleRev.sentence)
    // 410 gone — karta znika.
    _ = c.failed(.gone, now: 420)
    #expect(c.phase == .closed && c.draft == nil)
  }

  @Test func waitingThenLights() {
    var c = GlaukaDraftCard()
    c.begin(now: 0)
    c.snapshot(liveSnap)
    _ = c.received(demoDraft(to: "p:0:1"), now: 10)
    #expect(c.sendLight == .waiting && c.wire == .dotted)
    #expect(c.send(now: 20).isEmpty && c.note == "Deck is working. Send lights up when it stops.")
    var s = liveSnap
    s.rows["p:0:1"] = .init(group: "done", canPrompt: true)
    c.snapshot(s)
    #expect(c.sendLight == .ready && c.wire == .solid)
    // Adresat znika w trakcie: Send zgaszony, linia szara.
    s.rows["p:0:1"] = nil
    c.snapshot(s)
    #expect(c.sendLight == .gone && c.wire == .ghost && c.send(now: 30).isEmpty)
  }

  @Test func escParksAndExpires() {
    var c = ready()
    #expect(c.escape(now: 1_000) == [.close(draftId: "d_0123456789ab", why: "esc")])
    #expect(c.phase == .parked && !c.isOpen)
    #expect(c.parkedLine(now: 1_000 + 2 * 60_000) == "Glauka · Draft for Invoices · 2m · Open")
    c.reopen(now: 2_000)
    #expect(c.phase == .ready)
    _ = c.escape(now: 3_000)
    #expect(c.tick(now: 3_000 + GlaukaDraftCard.parkMs - 1).isEmpty)
    #expect(c.tick(now: 3_000 + GlaukaDraftCard.parkMs) == [.dropShot] && c.phase == .closed)
    // Pracujący adresat: 30 min.
    var w = GlaukaDraftCard()
    w.snapshot(liveSnap)
    _ = w.received(demoDraft(to: "p:0:1"), now: 0)
    _ = w.escape(now: 0)
    // Z17c: przy pracującym adresacie linia mówi, na co czeka.
    #expect(w.parkedLine(now: 2 * 60_000) == "Glauka · Draft for Deck · waits for it to stop · Open")
    #expect(w.tick(now: GlaukaDraftCard.parkMs).isEmpty && w.phase == .parked)
    #expect(w.tick(now: GlaukaDraftCard.parkWaitingMs) == [.dropShot])
  }

  @Test func copyAndThinkingEsc() {
    var c = ready()
    #expect(c.copy(now: 10) == [.copy("Fix the VAT rounding in src/totals.ts, then run npm test."),
                                 .close(draftId: "d_0123456789ab", why: "copied")])
    #expect(c.phase == .closed)
    var t = GlaukaDraftCard()
    t.begin(now: 0)
    #expect(t.escape(now: 1) == [.dropShot] && t.phase == .closed)
    var f = GlaukaDraftCard()
    f.begin(now: 0)
    #expect(f.failed(.busy, now: 1) == [.dropShot] && f.phase == .closed && f.note == GlaukaDraftFailure.busy.sentence)
  }

  @Test func lookDraftDropsShotOnFirstAnswer() {
    var c = GlaukaDraftCard()
    c.begin(now: 0)
    var d = demoDraft()
    d.origin = "look"
    #expect(c.received(d, now: 1) == [.dropShot])
    d.rev = 2
    #expect(c.received(d, now: 2).isEmpty)
  }

  @Test func zeroAgents() {
    var c = GlaukaDraftCard()
    c.begin(now: 0)
    _ = c.received(GlaukaDraft(id: "d_x", prompt: "Run the tests."), now: 1)
    #expect(c.target == nil && c.wire == nil && c.send(now: 2).isEmpty && c.move(1, now: 3).isEmpty)
  }
}

private final class FakePoster: DaemonPoster, @unchecked Sendable {
  var status = 200
  var body = Data()
  private(set) var calls: [(String, [String: Any])] = []
  func postJSON(path: String, body b: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    calls.append((path, (try? JSONSerialization.jsonObject(with: b)) as? [String: Any] ?? [:]))
    completion(.response(status: status, body: body))
  }
}

@Suite struct GlaukaDraftClientTests {
  @Test func busyCarriesServiceSentence() {
    let t = "Glauka is still answering. Wait for her answer, then try again."
    #expect(GlaukaDraftClient.failure(status: 409, code: "busy", text: t) == .busySaying(t))
    #expect(GlaukaDraftClient.failure(status: 409, code: "busy", text: t).sentence == t)
    #expect(GlaukaDraftClient.failure(status: 409, code: "busy", text: "  ") == .busy)
    #expect(GlaukaDraftClient.failure(status: 409, code: "rev", text: t) == .staleRev)
  }

  @Test func routesAndErrors() throws {
    let p = FakePoster()
    let c = GlaukaDraftClient(poster: p)
    p.body = Data(#"{"ok":true,"draft":{"id":"d_0123456789ab","rev":1,"prompt":"Run the tests."}}"#.utf8)
    var got: Result<GlaukaDraft, GlaukaDraftFailure>?
    let look = GlaukaLookPayload(shot: "20300115-123000-demo01", text: "× totals.test.ts", frontApp: "md.obsidian", noImage: false)
    c.draft(message: "", look: look) { got = $0 }
    #expect((try? got?.get())?.id == "d_0123456789ab")
    #expect(p.calls[0].0 == "/api/glauka/draft" && p.calls[0].1["surface"] as? String == "widget")
    #expect((p.calls[0].1["look"] as? [String: Any])?["shot"] as? String == "20300115-123000-demo01")
    c.target(draftId: "d_0123456789ab", agentId: "p:0:2") { _ in }
    #expect(p.calls[1].0 == "/api/glauka/draft/target" && p.calls[1].1["agentId"] as? String == "p:0:2")
    p.body = Data(#"{"ok":true,"outcome":"refused","reason":"not-sent","text":"Docs didn't take the prompt."}"#.utf8)
    var sent: Result<GlaukaSendOutcome, GlaukaDraftFailure>?
    c.send(draftId: "d_0123456789ab", rev: 2) { sent = $0 }
    #expect((try? sent?.get()) == GlaukaSendOutcome(sent: false, reason: "not-sent", text: "Docs didn't take the prompt."))
    #expect(p.calls[2].1["rev"] as? Int == 2)
    p.status = 409; p.body = Data(#"{"ok":false,"error":"rev","rev":2}"#.utf8)
    c.undo(draftId: "d_x") { got = $0 }
    #expect(got.map { if case .failure(.staleRev) = $0 { return true } else { return false } } == true)
    #expect(GlaukaDraftClient.failure(status: 409, code: "busy") == .busy)
    #expect(GlaukaDraftClient.failure(status: 410, code: "gone") == .gone)
    #expect(GlaukaDraftClient.failure(status: 503, code: nil) == .unavailable)
    #expect(GlaukaDraftClient.failure(status: 422, code: "bad-shot") == .badShot)
    p.status = 200; p.body = Data(#"{"ok":true,"draft":null}"#.utf8)
    var g: Result<GlaukaDraft?, GlaukaDraftFailure>?
    c.get { g = $0 }
    #expect((try? g?.get()) == .some(nil))
  }

  @Test func capability() {
    #expect(GlaukaDraftCapability.fromCapabilities(Data(#"{"commander":{"glauka":{"draft":1,"look":"image"}}}"#.utf8))
      == GlaukaDraftCapability(draft: true, look: "image"))
    #expect(GlaukaDraftCapability.fromCapabilities(Data(#"{"commander":{"glauka":{"v":1}}}"#.utf8)).draft == false)
    #expect(GlaukaDraftCapability.fromCapabilities(Data("{}".utf8)).draft == false)
  }
}

@Suite struct GlaukaDraftIntentTests {
  @Test func tellAgent() {
    #expect(GlaukaDraftIntent.matches("Tell Invoices to fix the VAT rounding"))
    #expect(GlaukaDraftIntent.matches("ask the docs agent to add a test"))
    #expect(GlaukaDraftIntent.matches("Powiedz Docs, żeby dodał test"))
    #expect(!GlaukaDraftIntent.matches("what is Docs doing?"))
    #expect(!GlaukaDraftIntent.matches("I told Docs to stop"))
  }

  @Test func peerUnknownKeepsDraftOpen() {
    #expect(GlaukaDraftClient.failure(status: 403, code: "peer-unknown") == .notVerified)
    #expect(GlaukaDraftFailure.notVerified.sentence == "modularOS couldn't confirm that was you. Try again.")
    var c = GlaukaDraftCard()
    _ = c.received(demoDraft(), now: 100)
    _ = c.failed(.notVerified, now: 200)
    #expect(c.isOpen && c.draft != nil)
  }
}

/// Droga klawisza przy pytaniu o sekret na zrzucie, gdy fokus jest w innym oknie modularOS: Esc dochodzi do pętli
/// (anuluje, nic nie wysyła), Enter nigdy (wysyłka tylko z okna pętli); Esc z innego programu tylko przy pytaniu.
@Suite struct GlaukaLoopKeyRouteTests {
  @Test func escZInnegoOknaDochodziEnterNigdy() {
    typealias P = GlaukaLoopKeyPolicy
    var look = GlaukaLookSession()
    _ = look.trigger(now: 0, serviceLook: nil)
    _ = look.shotReady(name: "s.png", text: "export KEY=sk-ant-" + String(repeating: "a", count: 24), frontApp: "com.apple.Terminal", now: 1)
    _ = look.submit(now: 2)
    guard case .askingSecret = look.phase else { Issue.record("brak pytania o sekret: \(look.phase)"); return }
    let active = look.active
    #expect(P.routes(keyCode: 53, modifiers: false, source: .other, loopShown: active, lookActive: active))
    #expect(!P.routes(keyCode: 36, modifiers: false, source: .other, loopShown: active, lookActive: active))
    #expect(!P.routes(keyCode: 76, modifiers: false, source: .other, loopShown: active, lookActive: active))
    #expect(!P.routes(keyCode: 53, modifiers: true, source: .other, loopShown: active, lookActive: active))
    #expect(P.routes(keyCode: 36, modifiers: false, source: .owl, loopShown: active, lookActive: active))
    #expect(P.escapeEverywhere(look.phase))
    // Esc, który dotarł, anuluje pytanie bez wysyłki; po nim skrót globalny schodzi.
    let fx = look.cancel()
    #expect(!fx.contains { if case .submit = $0 { return true } else { return false } })
    #expect(!P.escapeEverywhere(look.phase))
    #expect(!P.routes(keyCode: 53, modifiers: false, source: .other, loopShown: false, lookActive: false))
  }
}


/// Kolejka szkiców usługi widziana z karty: następny szkic po wysłaniu albo odrzuceniu widocznego staje jako nowa karta
/// (cicha, Enter rozbrojony, bez notatki), a Send na niej idzie do nowego szkicu, nigdy do poprzedniego.
@Suite struct GlaukaDraftQueueCardTests {
  private static let nextBody = #"{"id":"d_00000000000b","rev":2,"prompt":"Print the date in UTC.","fromReply":true,"#
    + #""to":{"agentId":"p:0:2","name":"Docs"},"rows":[{"agentId":"p:0:2","name":"Docs","group":"done","reach":"ok"}]}"#

  private func cardWithA(waiting: Int) -> (GlaukaDraftCard, GlaukaDraft) {
    var card = GlaukaDraftCard()
    card.snapshot(liveSnap)
    var a = demoDraft()
    a.waiting = waiting
    card.received(a, now: 0)
    return (card, a)
  }

  @Test func afterSendTheNextDraftIsANewDisarmedCard() throws {
    let p = FakePoster()
    let client = GlaukaDraftClient(poster: p)
    var (card, a) = cardWithA(waiting: 1)
    #expect(card.enterArmed && !card.quiet && card.waitingLabel == "+1 waiting")
    _ = card.failed(.busy, now: 100)
    #expect(card.note != nil)
    let fxA = card.key(GlaukaCardKey(keyCode: 36), now: 1_000)
    #expect(fxA == [sendFx(a.id, rev: 1, card)])
    p.body = Data((#"{"ok":true,"outcome":"sent","text":"Sent to Invoices.","next":"# + Self.nextBody + "}").utf8)
    var out: GlaukaSendOutcome?
    client.send(draftId: a.id, rev: 1) { out = try? $0.get() }
    let o = try #require(out)
    _ = card.sendResult(sent: o.sent, text: o.text, next: o.next, now: 1_200)
    #expect(card.draft?.id == a.id, "najpierw wiersz Sent dla wysłanego")
    _ = card.tick(now: 1_200 + GlaukaDraftCard.sentMs)
    #expect(card.draft?.id == "d_00000000000b" && card.phase == .ready && card.selected == "p:0:2")
    #expect(card.quiet && !card.enterArmed, "nowa karta jak karta, która przyszła sama")
    #expect(card.note == nil && card.lastEdit == nil && card.waitingLabel == nil)
    let enter = card.key(GlaukaCardKey(keyCode: 36), now: 9_000) + card.key(GlaukaCardKey(keyCode: 76), now: 9_000)
    #expect(enter.isEmpty, "Enter przed kliknięciem karty nic nie wysyła")
    let fxB = card.send(now: 9_000)
    #expect(fxB == [sendFx("d_00000000000b", rev: 2, card)], "Send idzie do nowego szkicu")
  }

  @Test func escapeWithQueueShowsNextParkKeepsIt() throws {
    let p = FakePoster()
    let client = GlaukaDraftClient(poster: p)
    var (card, a) = cardWithA(waiting: 1)
    let esc = card.escape(now: 1_000)
    #expect(esc == [.close(draftId: a.id, why: "esc")])
    #expect(card.phase == .parked && card.waitingLabel == "+1 waiting")
    p.body = Data((#"{"ok":true,"next":"# + Self.nextBody + "}").utf8)
    var next: GlaukaDraft?
    client.close(draftId: a.id, why: "esc") { next = (try? $0.get()) ?? nil }
    #expect(p.calls.last?.1["why"] as? String == "esc")
    let n = try #require(next)
    let shown = card.arrive(n, after: a.id, now: 1_100)
    #expect(shown)
    #expect(card.draft?.id == n.id && card.phase == .ready && card.quiet && !card.enterArmed)
    // Karta z innym otwartym szkicem nie przyjmuje następnego (stara odpowiedź nie podmienia karty).
    var other = cardWithA(waiting: 0).0
    let otherShown = other.arrive(n, after: a.id, now: 1_100)
    #expect(!otherShown && other.draft?.id == a.id)
    // ⌥V przy otwartej karcie odkłada bez odrzucenia; ten sam szkic nie wraca jako „następny”.
    var (looked, la) = cardWithA(waiting: 1)
    let park = looked.escape(now: 1_000, park: true)
    #expect(park == [.close(draftId: la.id, why: "park")])
    let back = looked.arrive(la, after: la.id, now: 1_100)
    #expect(!back)
    p.body = Data(#"{"ok":true}"#.utf8)
    client.close(draftId: la.id, why: "park") { next = (try? $0.get()) ?? nil }
    #expect(next == nil)
  }

  @Test func queueSeenUpdatesOnlyTheCount() {
    var (card, a) = cardWithA(waiting: 0)
    card.wake()
    let before = card
    var seen = a
    seen.waiting = 2
    let changed = card.queueSeen(seen, now: 5_000)
    #expect(changed)
    #expect(card.waitingLabel == "+2 waiting" && card.readyAt == before.readyAt && card.enterArmed == before.enterArmed)
    #expect(card.phase == before.phase && card.note == before.note && card.selected == before.selected)
  }
}

/// Telefon (W11): widoczny szkic usługi zmienia się poza kartą (Send albo Discard z telefonu, szkic z rozmowy na telefonie).
/// Karta dostaje ten sam stan z migawki `GET /api/agents` (pole `glaukaDraft`).
@Suite struct GlaukaDraftRemoteTests {
  private func snap(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

  @Test func markDecodes() {
    #expect(GlaukaDraftMark.decode(snap(["agents": []])) == nil, "stara usługa bez pola: karta nic nie zmienia")
    #expect(GlaukaDraftMark.decode(snap(["glaukaDraft": NSNull()])) == GlaukaDraftMark.none)
    #expect(GlaukaDraftMark.decode(snap(["glaukaDraft": ["id": "d_0123456789ab", "rev": 2]])) == .draft(id: "d_0123456789ab", rev: 2))
  }

  @Test func sentFromPhoneLeavesTheCardAndNewDraftComesQuiet() {
    var c = GlaukaDraftCard()
    _ = c.received(demoDraft(), now: 0)
    // Ten sam szkic i wersja: nic.
    #expect(c.remote(.draft(id: "d_0123456789ab", rev: 1), now: 10) == .none && c.phase == .ready)
    // Nowa wersja z rozmowy na telefonie: pobierz widoczny.
    #expect(c.remote(.draft(id: "d_0123456789ab", rev: 2), now: 20) == .fetch && c.phase == .ready)
    // Wysłany z telefonu (usługa nie ma szkicu): karta znika bez zdania, Send z niej nie istnieje.
    #expect(c.remote(.none, now: 30) == .none)
    #expect(c.phase == .closed && c.draft == nil && c.note == nil && c.send(now: 31).isEmpty)
    // Szkic, którego ta karta nie pokazywała (z rozmowy na telefonie): pobierz i postaw jako cichy.
    #expect(c.remote(.draft(id: "d_bbbbbbbbbbbb", rev: 1), now: 40) == .fetch)
    // Szkic zamknięty na Macu, który usługa jeszcze trzyma (wygasa chwilę później): nie wraca.
    #expect(c.remote(.draft(id: "d_0123456789ab", rev: 1), now: 50) == .none && c.phase == .closed)
  }

  @Test func discardedOnPhoneWhileParkedAndCardAtWorkStaysUntouched() {
    var c = GlaukaDraftCard()
    _ = c.received(demoDraft(), now: 0)
    _ = c.escape(now: 1)
    #expect(c.phase == .parked)
    // Odrzucony z telefonu, a za nim następny: odłożona karta znika, następny do pobrania.
    #expect(c.remote(.draft(id: "d_cccccccccccc", rev: 1), now: 2) == .fetch && c.phase == .closed)
    // Karta w trakcie wysyłki zostaje nietknięta: odpowie jej własna trasa.
    var s = GlaukaDraftCard()
    _ = s.received(demoDraft(), now: 0)
    s.snapshot(liveSnap)
    _ = s.send(now: 700)
    #expect(s.phase == .sending)
    #expect(s.remote(.none, now: 701) == .none && s.phase == .sending && s.draft != nil)
  }
}
