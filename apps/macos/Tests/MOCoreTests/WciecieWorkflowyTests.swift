// Znaki workflowów w pasie wcięcia: biegnący workflow z fazami jako pasek podzielony na odcinki (domknięte fazy zielone,
// bieżąca miedź, przyszłe sam tor), znaki zdjęte z pasa (biegnący do końca przebiegu, koniec po potwierdzeniu)
// i słowa po najechaniu. Dane demo: Deck, przebiegi build i review.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 20_000_000

private func wf(_ id: String, name: String = "build", phases: [(Int, Int, Int)], running: Bool = true) -> WidgetWorkflow {
  let ph = phases.map { WidgetWorkflowPhase(total: $0.0, done: $0.1, running: $0.2) }
  return WidgetWorkflow(total: ph.reduce(0) { $0 + $1.total }, done: ph.reduce(0) { $0 + $1.done }, phases: ph, id: id,
                        state: running ? .running : .done, outcome: running ? nil : .completed,
                        endedAt: running ? nil : now - 1_000, name: name, startedAt: now - 600_000, updatedAt: now - 5_000)
}

private func deck(_ runs: [WidgetWorkflow]) -> WidgetAgent {
  var a = WidgetAgent(id: "p:1", name: "Deck", group: "working", detailKind: "doing", detailText: "Working",
                      workflow: runs.first { $0.isRunning } ?? runs.first, lastActive: now - 1_000, inPlugin: true)
  a.workflowRuns = runs
  return a
}

private func model(_ rows: [WidgetAgent], ends: [WidgetWorkflowEnd] = []) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  var m = WidgetModel(snapshot: s)
  m.workflowEnds = ends
  return m
}

private func follow(_ m: WidgetModel, label: String = "1/2", runId: String? = "r1") -> WidgetFollowState {
  WidgetFollowState(items: [WidgetFollowItem(key: "agent:s1", kind: .agent, id: "p:1", name: "Deck", at: 1,
                                             state: .working, urgentId: "p:1", agents: ["p:1"],
                                             progress: WidgetFollowProgress(kind: .workflow, id: runId, label: label,
                                                                            fraction: 0.25))])
}

private func line(_ r: WidgetLeftWingResult) -> WidgetFollowLine? {
  for i in r.items { if case let .followRows(l, _) = i { return l.first } }
  return nil
}

private let twoPhases = [(2, 1, 1), (3, 0, 0)]

@Suite("Wcięcie · odcinki faz jednego workflowu")
struct WciecieOdcinkiFazTests {
  /// Faza 1 z 2: bieżąca miedź wypełniona udziałem pod-agentów fazy, druga sam tor; faza 2 z 3: pierwsza zielona.
  @Test func fazyJakOdcinki() throws {
    let a = try #require(WidgetWorkflowPhases.segments(wf("r1", phases: twoPhases)))
    #expect(a.map(\.state) == [.phaseNow, .phaseNext])
    #expect(a[0].fraction == 0.5 && a[1].fraction == 0)
    let b = try #require(WidgetWorkflowPhases.segments(wf("r2", phases: [(2, 2, 0), (4, 1, 3), (1, 0, 0)])))
    #expect(b.map(\.state) == [.phaseDone, .phaseNow, .phaseNext])
    #expect(b[0].fraction == 1 && b[1].fraction == 0.25)
    // Między fazami (nic nie pracuje): bieżąca to ostatnia domknięta, jak liczba „1/2”.
    let c = try #require(WidgetWorkflowPhases.segments(wf("r3", phases: [(2, 2, 0), (2, 0, 0)])))
    #expect(c.map(\.state) == [.phaseNow, .phaseNext] && c[0].fraction == 1)
    // Bez faz, jedna faza, ponad sześć faz, zakończony: linia jak dotąd.
    #expect(WidgetWorkflowPhases.segments(wf("x", phases: [])) == nil)
    #expect(WidgetWorkflowPhases.segments(wf("x", phases: [(1, 0, 1)])) == nil)
    #expect(WidgetWorkflowPhases.segments(wf("x", phases: Array(repeating: (1, 0, 0), count: 7))) == nil)
    #expect(WidgetWorkflowPhases.segments(wf("x", phases: twoPhases, running: false)) == nil)
  }

  /// Wiersz śledzonych: odcinki faz zamiast linii, liczba zostaje; szerokość rośnie najwyżej o odcinki.
  @Test func wierszZOdcinkami() throws {
    let m = model([deck([wf("r1", phases: twoPhases)])])
    let l = try #require(line(WidgetFollowWing.compose(model: m, follow: follow(m), sleeping: nil)))
    #expect(l.line && l.label == "1/2" && l.phases?.count == 2)
    #expect(l.sign == .running(rowId: "p:1", runs: ["r1"], ends: []))
    // Dwie fazy: 36 pt odcinków = dawna linia 36 pt, pas nie rośnie.
    #expect(WidgetFollowLayout.width(l, rows: 1) == 36 + 5 + 7 + WidgetFollowLayout.textWidth("1/2") + 5)
    // Sześć faz: przyrost ≤ szerokość sześciu odcinków kilku workflowów.
    let six = model([deck([wf("r1", phases: Array(repeating: (2, 0, 0), count: 5) + [(2, 1, 1)])])])
    let l6 = try #require(line(WidgetFollowWing.compose(model: six, follow: follow(six, label: "6/6"), sleeping: nil)))
    #expect(l6.phases?.count == 6)
    let grow = WidgetFollowLayout.width(l6, rows: 1) - (36 + 5 + 7 + WidgetFollowLayout.textWidth("6/6") + 5)
    #expect(grow <= WidgetSegmentLayout.strip(count: 6))
  }
}

@Suite("Wcięcie · znak workflowu zdjęty z pasa")
struct WciecieZdjecieZnakuTests {
  /// Biegnący zdjęty: wiersz zostaje samą kropką (bez linii, liczby i znaku); wraca, gdy przebieg się skończy.
  @Test func biegnacyDoKonca() throws {
    let m = model([deck([wf("r1", phases: twoPhases)])])
    var h = WidgetHiddenWorkflows()
    h.hide(.running(rowId: "p:1", runs: ["r1"], ends: []))
    let l = try #require(line(WidgetFollowWing.compose(model: m, follow: follow(m), sleeping: nil, hidden: h)))
    #expect(!l.line && l.label == nil && l.phases == nil && l.sign == nil)
    // Przebieg nadal biegnie: zostaje ukryty.
    h.prune(m)
    #expect(h.runs == ["r1"])
    // Przebieg się skończył: ukrycie wygasa, koniec pokazuje się jak zawsze.
    let done = wf("r1", phases: [(2, 2, 0), (3, 3, 0)], running: false)
    let e = WidgetWorkflowEnd(id: "r1", rowId: "p:1", name: "build", endedAt: now - 1_000, phasesDone: 2, phasesTotal: 2)
    let after = model([deck([done])], ends: [e])
    h.prune(after)
    #expect(h.runs.isEmpty)
    let r = WidgetFollowWing.compose(model: after, follow: follow(after), sleeping: nil, hidden: h)
    #expect(r.items.contains(.endMark(id: "r1", hue: .green, label: "2/2", seen: false)))
  }

  /// Koniec zdjęty: znika z pasa (także jako obejrzany znak w strefie przegranych); wpis znika z księgi = koniec ukrycia.
  @Test func koniecZnika() {
    let e = WidgetWorkflowEnd(id: "e1", rowId: "p:1", name: "build", endedAt: now - 1_000, phasesDone: 2, phasesTotal: 2)
    let m = model([deck([])], ends: [e])
    let before = WidgetFollowWing.compose(model: m, follow: WidgetFollowState(), sleeping: nil)
    #expect(before.items == [.endMark(id: "e1", hue: .green, label: "2/2", seen: false)])
    var h = WidgetHiddenWorkflows()
    h.hide(.end("e1"))
    var seen = e
    seen.seenAt = now
    let sm = model([deck([])], ends: [seen])
    #expect(WidgetFollowWing.compose(model: sm, follow: WidgetFollowState(), sleeping: nil, hidden: h).items.isEmpty)
    #expect(WidgetFollowWing.compose(model: m, follow: WidgetFollowState(), sleeping: nil, hidden: h).items.isEmpty)
    h.prune(model([deck([])], ends: []))
    #expect(h.ends.isEmpty)
    // Stary układ bez `follow` (lewe skrzydło R3) też nie pokazuje zdjętego końca.
    let left = WidgetLeftWing.compose(model: m, pinnedItems: [], focus: nil, hidden: WidgetHiddenWorkflows(ends: ["e1"]))
    #expect(left.kind == .empty && left.items.isEmpty)
  }

  /// Kilka workflowów (odcinki per workflow): znak wiersza niesie biegnące i nieobejrzane końce; zdjęty = sama kropka.
  @Test func kilkaWorkflowow() throws {
    let e = WidgetWorkflowEnd(id: "r2", rowId: "p:1", name: "review", endedAt: now - 1_000, phasesDone: 2, phasesTotal: 2)
    let m = model([deck([wf("r1", phases: twoPhases), wf("r2", name: "review", phases: [(1, 1, 0), (1, 1, 0)], running: false)])],
                  ends: [e])
    let l = try #require(line(WidgetFollowWing.compose(model: m, follow: follow(m), sleeping: nil)))
    #expect(l.segments?.count == 2)
    let sign = try #require(l.sign)
    #expect(sign == .running(rowId: "p:1", runs: ["r1"], ends: ["r2"]))
    var h = WidgetHiddenWorkflows()
    h.hide(sign)
    let hid = try #require(line(WidgetFollowWing.compose(model: m, follow: follow(m), sleeping: nil, hidden: h)))
    #expect(hid.segments == nil && !hid.line && hid.sign == nil)
  }
}

@Suite("Wcięcie · znak workflowu słowami")
struct WciecieZnakSlowamiTests {
  @Test func poNajechaniu() {
    let m = model([deck([wf("r1", name: "strona-v21", phases: twoPhases)])])
    let it = follow(m).items[0]
    #expect(WidgetWingLabel.follow(it, model: m) == "Workflow running · strona-v21 · phase 1 of 2")
    let ok = WidgetWorkflowEnd(id: "e", rowId: "p:1", name: "strona-v21", phasesDone: 2, phasesTotal: 2)
    #expect(WidgetWingLabel.end(ok) == "Workflow finished · strona-v21")
    let bad = WidgetWorkflowEnd(id: "e", rowId: "p:1", name: "strona-v21", outcome: .failed, phasesDone: 1, phasesTotal: 2)
    #expect(WidgetWingLabel.end(bad) == "Workflow failed · strona-v21")
    // Długa nazwa: cięta na granicy członu, stan zostaje.
    #expect(WidgetWingLabel.workflowName("strona-v21-przycisk-pobierania", max: 22) == "strona-v21-przycisk…")
    var long = follow(model([deck([wf("r1", name: "strona-v21-przycisk-pobierania-nowy", phases: twoPhases)])])).items[0]
    long.name = "Deck"
    let lm = model([deck([wf("r1", name: "strona-v21-przycisk-pobierania-nowy", phases: twoPhases)])])
    let s = WidgetWingLabel.follow(long, model: lm, max: 50)
    #expect(s.hasPrefix("Workflow running · strona-v21") && s.hasSuffix(" · phase 1 of 2") && s.count <= 50)
    // W stanie widoku: najechanie na znak końca daje to zdanie pod pasem.
    var r3 = WidgetR3Context()
    r3.follow = WidgetFollowState()
    var i = WidgetInteraction()
    i.wingHover = WidgetWingHover(target: .end("e"), x: 90)
    let mm = model([deck([])], ends: [ok])
    let st = WidgetViewState.make(model: mm, reason: nil, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    #expect(st.tabHover?.name == "Workflow finished · strona-v21")
  }
}
