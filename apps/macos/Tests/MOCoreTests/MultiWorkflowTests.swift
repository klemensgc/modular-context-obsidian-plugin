// MultiWorkflowTests: kilka workflowów w śledzonym terminalu — przebiegi agenta, stos w liście (wysokości, sufit, zamrożenie), linia samoczynna
// końca jednego z kilku, zgodność ze starym demonem. Pas (odcinki zamiast mikro-wierszy) i podpis: WorkflowSegmentsTests.
// Dane demo: Docs, Deck, Invoices, Landing; przebiegi build, review, deploy-check.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func run(_ id: String, _ name: String, running: Bool = true, phase: Int = 1, phases: Int = 3,
                 failed: Bool = false, at: Double = now - 10_000, started: Double = now - 600_000) -> WidgetWorkflow {
  // Biegnący: fazy < `phase` domknięte, `phase` pracuje. Zakończony: domknięte `phase` z `phases`.
  let ph = (1...phases).map { i -> WidgetWorkflowPhase in
    if running { return i < phase ? WidgetWorkflowPhase(total: 2, done: 2, running: 0)
                 : WidgetWorkflowPhase(total: 2, done: 0, running: i == phase ? 1 : 0) }
    return i <= phase ? WidgetWorkflowPhase(total: 2, done: 2, running: 0) : WidgetWorkflowPhase(total: 2, done: 0, running: 0)
  }
  return WidgetWorkflow(total: 2 * phases, done: 2 * (phase - 1), phases: ph, id: id,
                        state: running ? .running : (failed ? .stopped : .done),
                        outcome: running ? nil : (failed ? .failed : .completed), endedAt: running ? nil : at,
                        name: name, startedAt: started, updatedAt: at)
}

private func agent(_ id: String, _ name: String, _ runs: [WidgetWorkflow], group: String = "working") -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name, group: group, detailKind: "doing", detailText: "Working",
                      workflow: runs.first { $0.isRunning } ?? runs.first, elapsedMs: 300_000, lastActive: now - 60_000,
                      inPlugin: true)
  a.workflowRuns = runs
  return a
}

private func end(_ r: WidgetWorkflow, row: String, seen: Bool = false) -> WidgetWorkflowEnd {
  let closed = r.phases.filter { $0.done >= $0.total }.count
  return WidgetWorkflowEnd(id: r.id ?? "", rowId: row, name: r.name, outcome: r.outcome ?? .completed,
                           startedAt: now - 600_000, endedAt: r.endedAt ?? now, phasesDone: closed,
                           phasesTotal: r.phases.count, agentsDone: 4, agentsTotal: 6, seenAt: seen ? now - 1 : nil)
}

private func model(_ rows: [WidgetAgent], ends: [WidgetWorkflowEnd] = [], follow: [String] = []) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  var m = WidgetModel(snapshot: s)
  m.workflowEnds = ends
  return m
}

private func followState(_ m: WidgetModel, _ ids: [String]) -> WidgetFollowState {
  WidgetFollowState(items: ids.enumerated().map { i, id in
    WidgetFollowItem(key: "agent:s\(id)", kind: .agent, id: id, name: m.rows[id]?.name ?? "", at: Double(i),
                     state: .working, urgentId: id, agents: [id],
                     progress: WidgetFollowProgress(kind: .workflow, label: "1/3", fraction: 0.2))
  })
}

private func rows(_ m: WidgetModel, _ follow: [String]) -> [WidgetFollowLine] {
  let r = WidgetFollowWing.compose(model: m, follow: followState(m, follow), sleeping: nil)
  for i in r.items { if case let .followRows(l, _) = i { return l } }
  return []
}

private func lines(_ m: WidgetModel, follow: [String], _ i: WidgetInteraction = WidgetInteraction(),
                   r3: WidgetR3Context = WidgetR3Context.twoMacs) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: i, link: .up, follow: followState(m, follow), r3: r3, keepOpen: false)
}

// MARK: - kolejność

@Suite("Kilka workflowów · kolejność")
struct StackOrderTests {
  /// Kolejność startu: najwcześniej uruchomiony pierwszy, niezależnie od ruchu i końca;
  /// krótki przebieg bez księgi = obejrzany.
  @Test func kolejnoscStartu() {
    let b = run("wf_b", "build", at: now - 30_000, started: now - 500_000)
    let d = run("wf_d", "deploy-check", at: now - 2_000, started: now - 100_000)
    let rv = run("wf_r", "review", running: false, phase: 3, at: now - 5_000, started: now - 900_000)
    let old = run("wf_o", "build", running: false, phase: 3, at: now - 1_000, started: now - 300_000)
    let a = agent("p:1", "Deck", [rv, b, old, d])
    let m = WidgetWorkflowStack.minis(a, ends: [end(rv, row: "p:1"), end(old, row: "p:1", seen: true)])
    #expect(m.map(\.id) == ["wf_r", "wf_b", "wf_o", "wf_d"])
    #expect(m.map(\.priority) == [0, 0, 1, 0])
    let short = run("wf_s", "build", running: false, phase: 3, at: now, started: now - 1)
    #expect(WidgetWorkflowStack.minis(agent("p:1", "Deck", [b, short]), ends: []).last?.seen == true)
  }

  /// Nieobejrzany wpis księgi, którego przebieg zniknął już z `workflows[]`, dochodzi do stosu.
  @Test func koniecZKsiegi() {
    let gone = run("wf_g", "review", running: false, phase: 3)
    let m = WidgetWorkflowStack.minis(agent("p:1", "Deck", [run("wf_b", "build")]), ends: [end(gone, row: "p:1")])
    #expect(m.map(\.id) == ["wf_b", "wf_g"] && m[1].label == "3/3" && !m[1].seen)
  }

  /// Liczby: biegnący „bieżąca/wszystkie”, ukończony „3/3”, porażka „domknięte/wszystkie”.
  @Test func liczby() {
    let m = WidgetWorkflowStack.minis(agent("p:1", "Deck", [run("a", "build", phase: 2),
                                                          run("b", "review", running: false, phase: 3),
                                                          run("c", "deploy-check", running: false, phase: 1, failed: true)]),
                                      ends: [])
    #expect(m.map { $0.label ?? "-" } == ["2/3", "3/3", "1/3"])
    #expect(m.map(\.status) == [.running, .completed, .failed])
  }

  /// Krótka nazwa: ≤ 18 znaków, całe słowa bez wielokropka; pusta = „Workflow”.
  @Test func krotkaNazwa() {
    #expect(WidgetWorkflowMini(id: "x", name: "deploy-check").shortName == "deploy-check")
    let long = WidgetWorkflowMini(id: "x", name: "review release notes and screenshots").shortName
    #expect(long.count <= 18 && !long.hasSuffix("…") && !long.contains("  ") && long.hasPrefix("review release"))
    #expect(WidgetWorkflowMini(id: "x").shortName == "Workflow")
  }
}

// MARK: - lista

@Suite("Kilka workflowów · lista")
struct StackListTests {
  /// Śledzony z 2 / 3 / 5 przebiegami: wysokość wiersza listy 34 + 17 × przebiegi (5 = 3 + „+2”), bez wiersza tytułu.
  @Test func wysokosci() {
    for (n, rowsN, h) in [(2, 2, 68.0), (3, 3, 85.0), (5, 4, 102.0)] {
      let runs = (0..<n).map { run("w\($0)", "build", at: now - Double($0)) }
      let b = lines(model([agent("p:1", "Deck", runs)]), follow: ["p:1"])
      #expect(b.lines[0].stackRows == rowsN && b.lines[0].height == CGFloat(h))
      #expect(b.height == CGFloat(h) + 10)
    }
    let five = lines(model([agent("p:1", "Deck", (0..<5).map { run("w\($0)", "build", at: now - Double($0)) })]), follow: ["p:1"])
    #expect(five.lines[0].stackFit.shown.count == 3 && five.lines[0].stackFit.more == 2)
  }

  /// Nieśledzony: jeden mini-pasek z najważniejszym przebiegiem i „×N”, bez stosu.
  @Test func niesledzonyRazyN() {
    let b = lines(model([agent("p:1", "Deck", [run("a", "build", at: now - 9_000), run("b", "review", phase: 2, at: now)])]),
                  follow: [])
    #expect(b.lines[0].stackRows == 0 && b.lines[0].progress?.times == 2 && b.lines[0].progress?.label == "2/3")
  }

  /// Sufit: trzy śledzone stosy 5 przebiegów mieszczą się pod sufitem listy (3 + „+N”); przy niższym sufcie skracają
  /// się (najwyższy pierwszy), suma ≤ treść.
  @Test func sufit() {
    let ag = ["Deck", "Docs", "Invoices"].enumerated().map { i, n in
      agent("p:\(i)", n, (0..<5).map { run("w\(i)\($0)", "build", at: now - Double($0)) })
    }
    let b = lines(model(ag), follow: ag.map(\.id))
    #expect(b.height <= WidgetLineLayout.bodyMax(band: 38))
    #expect(b.lines.allSatisfy { $0.stackRows == 4 })
    let low = WidgetLines.fitStacks(b.lines, bodyMax: 202 - WidgetLineLayout.titleBlock, more: false)
    #expect(low.allSatisfy { $0.stackRows <= 3 })
    #expect(WidgetLineLayout.listHeight(rows: low.map(\.height), title: true) <= 202)
    // Jeden stos 5 + dwie zwykłe linie mieści się w całości (98 + 52 + 10 = 160).
    let one = lines(model([ag[0], agent("p:9", "Landing", []), agent("p:8", "Docs", [])]), follow: ["p:0"])
    #expect(one.lines.first { $0.id == "p:0" }?.stackRows == 4)
  }

  /// Zamrożenie: liczba mini-wierszy ustalona przy pierwszym narysowaniu, treść się odświeża.
  @Test func zamrozenie() {
    var i = WidgetInteraction()
    let first = lines(model([agent("p:1", "Deck", [run("a", "build"), run("b", "review")])]), follow: ["p:1"], i)
    #expect(first.lines[0].stackRows == 2)
    i.freeze.hold(first)
    let grown = lines(model([agent("p:1", "Deck", (0..<4).map { run("w\($0)", "deploy-check", at: now - Double($0)) })]),
                      follow: ["p:1"], i)
    #expect(grown.lines[0].stackRows == 2 && grown.height == first.height)
    // Zamrożony stos: wybór i kolejność jak w pasie (start), reszta „+N”.
    #expect(grown.lines[0].stackFit.shown.first?.name == "deploy-check" && grown.lines[0].stackFit.more == 3)
    let shrunk = lines(model([agent("p:1", "Deck", [run("a", "build")])]), follow: ["p:1"], i)
    #expect(shrunk.lines[0].stackRows == 2 && shrunk.height == first.height && shrunk.lines[0].stackFit.blanks >= 1)
  }

  /// Koniec jednego z trzech: linia samoczynna „Deck · review finished 3/3”; jedyny przebieg = zdanie jak przy jednym przebiegu.
  @Test func koniecJednegoZTrzech() {
    let rv = run("wf_r", "review", running: false, phase: 3)
    let a = agent("p:1", "Deck", [run("wf_b", "build"), run("wf_d", "deploy-check"), rv])
    let e = end(rv, row: "p:1")
    let l = WidgetLines.endLine(e, row: a)
    #expect(l.name == "Deck" && l.sentence == "review finished 3/3" && l.glyph == .check)
    let lone = WidgetLines.endLine(e, row: agent("p:1", "Deck", [rv]))
    #expect(lone.name == "review" && lone.sentence.hasPrefix("Finished "))
    var f = e
    f.outcome = .failed
    f.phasesDone = 2
    #expect(WidgetWorkflowStack.endSentence(f, row: a) == "review failed 2/3")
  }
}

// MARK: - stary demon

@Suite("Kilka workflowów · stary demon")
struct StackLegacyTests {
  /// Demon z jednym przebiegiem bez nazw i czasów: dekoder daje 1 przebieg, pas i lista jak przy jednym przebiegu.
  @Test func jedenPrzebieg() throws {
    let json = """
    {"now": 10000000, "agents": [{"id": "p:1", "name": "Deck", "group": "working",
      "workflows": [{"id": "wf_1", "state": "running", "total": 4, "done": 1,
                     "phases": [{"title": "a", "total": 2, "done": 1, "running": 1}, {"title": "b", "total": 2, "done": 0, "running": 0}]}]}]}
    """
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    let a = try #require(s.agents.first)
    #expect(a.workflowRuns.count == 1 && a.workflowRuns[0].name.isEmpty && a.workflow?.id == "wf_1")
    let m = model([a])
    #expect(WidgetWorkflowStack.stack(a, ends: nil) == nil)
    let l = rows(m, ["p:1"])
    #expect(l.count == 1 && l[0].segments == nil && l[0].line && l[0].more == nil)
    let b = lines(m, follow: ["p:1"])
    #expect(b.lines[0].stackRows == 0 && b.lines[0].progress?.times == nil)
  }

  /// Nowy demon: wszystkie przebiegi z nazwą; zakończony bez `outcome` pomijany jak dawniej.
  @Test func dekoderWielu() throws {
    let json = """
    {"now": 10000000, "agents": [{"id": "p:1", "name": "Deck", "group": "working", "workflows": [
      {"id": "wf_1", "name": "build", "state": "running", "total": 2, "done": 0, "startedAt": 1, "updatedAt": 5, "phases": []},
      {"id": "wf_2", "name": "review", "state": "done", "outcome": "completed", "endedAt": 9, "total": 2, "done": 2, "phases": []},
      {"id": "wf_3", "name": "deploy-check", "state": "done", "total": 2, "done": 2, "phases": []},
      {"id": "wf_4", "name": "build", "state": "running", "total": 3, "done": 1, "updatedAt": 7, "phases": []}]}]}
    """
    let a = try #require(try AgentsSnapshot.decode(Data(json.utf8)).agents.first)
    #expect(a.workflowRuns.map { $0.id ?? "" } == ["wf_1", "wf_2", "wf_4"])
    #expect(a.workflowRuns.map(\.name) == ["build", "review", "build"])
    // Start: wf_1 ma czas, wf_2 i wf_4 nie (stary zapis) — stają za nim w kolejności demona.
    #expect(WidgetWorkflowStack.minis(a, ends: nil).map(\.id) == ["wf_1", "wf_2", "wf_4"])
  }
}
