// Wcięcie, znaki workflowów, trasa kliknięcia w kontrolerze: dwuklik w znak końca (akcja, którą woła widok) potwierdza
// koniec istniejącą trasą `POST /api/workflow-ends/seen` z `via: "ok"` i znak znika; pojedynczy klik w wiersz albo znak
// workflowu działa od razu (żadnego czekania na czas dwukliku: nic nie jest odkładane na później), a drugi klik dwukliku
// (zwolnienie myszy z `clickCount` 2, ta sama funkcja co gest panelu) chowa przebieg w pasie bez żądania o workflow;
// menu znaku zaczyna się od „Dismiss” (pozycja wywołana przez jej cel, bez `NSApp`, więc test nie zależy od kolejności).
// Usługa podmieniona na nagrywającego klienta (nic nie wychodzi z procesu).
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · dwuklik i Dismiss na znaku workflowu")
struct WciecieWorkflowyAppTests {
  private static let now: Double = 30_000_000

  private final class Posts {
    var all: [(path: String, body: [String: Any])] = []
    var paths: [String] { all.map(\.path) }
  }

  private func controller() -> (WidgetController, Posts) {
    let c = WidgetController()
    let posts = Posts()
    c.commands = WidgetCommandClient { path, body, done in
      posts.all.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
      done(200, Data("{\"ok\":true}".utf8))
    }
    c.linkChanged(.up)
    return (c, posts)
  }

  private func snapshot(running: Bool, end: Bool, followed: Bool) -> AgentsSnapshot {
    let ph = running ? [WidgetWorkflowPhase(total: 2, done: 1, running: 1), WidgetWorkflowPhase(total: 2, done: 0, running: 0)]
      : [WidgetWorkflowPhase(total: 2, done: 2, running: 0), WidgetWorkflowPhase(total: 2, done: 2, running: 0)]
    let w = WidgetWorkflow(total: 4, done: running ? 1 : 4, phases: ph, id: "wf_1", state: running ? .running : .done,
                           outcome: running ? nil : .completed, endedAt: running ? nil : Self.now - 1_000,
                           name: "strona-v21", startedAt: Self.now - 600_000, updatedAt: Self.now - 2_000)
    var a = WidgetAgent(id: "p:1", name: "Deck", group: running ? "working" : "done", detailKind: "doing",
                        detailText: "Working", workflow: w, lastActive: Self.now - 1_000, inPlugin: true)
    a.workflowRuns = [w]
    var s = AgentsSnapshot(now: Self.now, agents: [a])
    s.mine = WidgetMine(visible: ["p:1"], others: [])
    s.glauka = false
    s.workflowEnds = end ? [WidgetWorkflowEnd(id: "wf_1", rowId: "p:1", name: "strona-v21", endedAt: Self.now - 1_000,
                                              phasesDone: 2, phasesTotal: 2, agentsDone: 4, agentsTotal: 4)] : []
    s.follow = WidgetFollowState(items: followed ? [
      WidgetFollowItem(key: "tab:t1", kind: .group, id: "tab:t1", name: "modularOS", at: 1, state: .working,
                       urgentId: "p:1", agents: ["p:1"],
                       progress: running ? WidgetFollowProgress(kind: .workflow, id: "wf_1", label: "1/2", fraction: 0.25) : nil)
    ] : [])
    return s
  }

  private func endMarks(_ c: WidgetController) -> [String] {
    (c.viewState.left + c.viewState.right).compactMap { if case let .endMark(id, _, _, _) = $0 { return id }; return nil }
  }

  @Test func dwuklikWKoniecPotwierdzaIZnakZnika() throws {
    let (c, posts) = controller()
    c.received(snapshot(running: false, end: true, followed: false))
    #expect(endMarks(c) == ["wf_1"])
    // Ta sama akcja, którą woła dwuklik znaku w widoku pasa.
    c.makeActions().dismissWorkflow(.end("wf_1"))
    let p = try #require(posts.all.first)
    #expect(posts.all.count == 1 && p.path == "/api/workflow-ends/seen")
    #expect(p.body["id"] as? String == "wf_1" && p.body["via"] as? String == "ok")
    #expect(endMarks(c).isEmpty)
    // Następna migawka z potwierdzonym końcem: znak nie wraca jako obejrzany.
    var s = snapshot(running: false, end: true, followed: false)
    s.workflowEnds?[0].seenAt = Self.now
    c.received(s)
    #expect(endMarks(c).isEmpty)
  }

  @Test func dwuklikWBiegnacyChowaBezZadania() throws {
    let (c, posts) = controller()
    c.received(snapshot(running: true, end: false, followed: true))
    let before = try #require(c.viewState.followLine("tab:t1"))
    #expect(before.phases?.count == 2 && before.label == "1/2" && before.sign != nil)
    // Pierwsze zwolnienie myszy: od razu skok do grupy (jak przed dwuklikiem), bez czekania na czas dwukliku.
    c.followRowClick("tab:t1", clickCount: 1)
    #expect(posts.paths == [WidgetCommands.focusGroupPath])
    #expect(c.viewState.followLine("tab:t1")?.sign != nil)
    // Drugie zwolnienie dwukliku: znak zdjęty, żadnego żądania o workflow ani do agenta.
    c.followRowClick("tab:t1", clickCount: 2)
    let after = try #require(c.viewState.followLine("tab:t1"))
    #expect(!after.line && after.phases == nil && after.sign == nil)
    #expect(c.hiddenWorkflows.runs == ["wf_1"])
    #expect(posts.paths == [WidgetCommands.focusGroupPath])
    // Przebieg się skończył: ukrycie wygasa, znak końca stoi jak zawsze.
    c.received(snapshot(running: false, end: true, followed: true))
    #expect(c.hiddenWorkflows.runs.isEmpty && endMarks(c) == ["wf_1"])
  }

  @Test func pojedynczyKlikWZnakKoncaOdRazuDwuklikZdejmuje() throws {
    let (c, posts) = controller()
    c.received(snapshot(running: false, end: true, followed: false))
    // Ta sama akcja, którą woła gest znaku w widoku pasa (liczba kliknięć z bieżącego zdarzenia).
    c.makeActions().endMarkClick("wf_1", 1)
    #expect(posts.paths == [WidgetCommands.workflowSeenPath] && posts.all.first?.body["via"] as? String == "open")
    #expect(c.hiddenWorkflows.ends.isEmpty)
    c.makeActions().endMarkClick("wf_1", 2)
    #expect(c.hiddenWorkflows.ends == ["wf_1"] && endMarks(c).isEmpty)
  }

  @Test func menuZnakuZaczynaSieOdDismiss() throws {
    let (c, posts) = controller()
    c.received(snapshot(running: true, end: false, followed: true))
    let l = try #require(c.viewState.followLine("tab:t1"))
    let withSign = c.followMenu(id: l.id, kind: l.kind, name: l.name, state: .working, customize: true, sign: l.sign)
    let plain = c.followMenu(id: l.id, kind: l.kind, name: l.name, state: .working, customize: true, sign: nil)
    #expect(withSign.items.first?.title == "Dismiss")
    // Pozostałe pozycje bez zmian (po „Dismiss” kreska).
    #expect(Array(withSign.items.dropFirst(2)).map(\.title) == plain.items.map(\.title))
    let dismiss = try #require(withSign.items.first?.target as? WidgetMenuTarget)
    dismiss.fire()
    #expect(c.viewState.followLine("tab:t1")?.sign == nil && posts.all.isEmpty)
  }
}
