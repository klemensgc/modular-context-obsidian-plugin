// WidgetWingTests (ANIM): lewe skrzydło widgetu na migawkach demona — który motyw
// (linia postępu, ptaszek, oddychająca kropka, spoczynek, śpiąca Glauka), jaka liczba („3/5”, fazy „2/4”), jaki
// ułamek linii i czy była akcja (iskra); workflow z `GET /api/agents?monitor=1` (tylko potrzebne pola); oddech tabu
// z czekającym; skorupa NIESYMETRYCZNA (16″ i 14″): każde skrzydło ≥ 10 pt od wcięcia, puste skrzydło minimalne,
// lewe ≠ prawe, rozwinięta wyśrodkowana, okno panelu stałe.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private func agent(_ id: String = "acc", _ group: String = "working", tasks: WidgetTasks? = nil,
                   workflow: WidgetWorkflow? = nil, lastActive: Double? = nil, detail: String? = nil,
                   detailText: String? = nil) -> WidgetAgent {
  WidgetAgent(id: id, name: "Accessibility tests", group: group, detailKind: detail, detailText: detailText,
              tasks: tasks, workflow: workflow, lastActive: lastActive, inPlugin: true)
}

private func snap(_ rows: [WidgetAgent], watched: [String] = ["acc"], alarms: [WidgetAlarm] = [],
                  glauka: Bool? = true, tabs: [WidgetTab]? = nil) -> AgentsSnapshot {
  var s = AgentsSnapshot(now: 1_000, watched: watched, alarms: alarms, agents: rows)
  s.glauka = glauka
  s.tabs = tabs
  return s
}

private func state(_ s: AgentsSnapshot, reason: WidgetExpandReason? = nil, link: AgentsLink = .up,
                   pulse: WidgetWingPulse = WidgetWingPulse()) -> WidgetViewState {
  let m = WidgetModel(snapshot: s)
  var f = AlarmFlow()
  f.update(alarms: m.alarms, fresh: [])
  return WidgetViewState.make(model: m, reason: reason, flow: f, link: link, pulse: pulse)
}

private func motif(_ s: WidgetViewState) -> WingMotif? {
  if case let .motif(m) = s.left.first { return m }
  return nil
}

/// Workflow jak `WorkflowReader.readRun`: 4 fazy, pierwsza domknięta, w drugiej pracuje dwóch.
private let wf24 = WidgetWorkflow(total: 9, done: 4, phases: [
  WidgetWorkflowPhase(total: 3, done: 3, running: 0), WidgetWorkflowPhase(total: 4, done: 1, running: 2),
  WidgetWorkflowPhase(total: 2, done: 0, running: 0), WidgetWorkflowPhase(total: 0, done: 0, running: 0),
])

@Suite struct WidgetWingTests {
  // MARK: motyw i liczba

  @Test func pracujeLiniaZLiczbaZadan() throws {
    let s = state(snap([agent(tasks: WidgetTasks(done: 3, total: 5))]))
    #expect(motif(s) == .progress(WingProgress(label: "3/5", fraction: 0.6, source: .tasks, sparkSeq: 0)))
    #expect(s.left.count == 1 && s.leftWing == CGFloat(20 + 6 + 28))
  }

  @Test func bezListyZadanSamaIskraBezLiczby() {
    let s = state(snap([agent()]))
    #expect(motif(s) == .progress(WingProgress(label: nil, fraction: nil, source: .none)))
    #expect(s.leftWing == WingLayout.lineWidth)
  }

  @Test func workflowLiczbaFazLiniaPodAgentow() throws {
    // Lista zadań też jest, ale workflow wygrywa: liczba = fazy (bieżąca 2 z 4), linia = domknięta faza 1 plus
    // 1/4 fazy 2, przez 4 fazy (WIDGET-FAZY; dawniej 4 z 9 pod-agentów).
    let s = state(snap([agent(tasks: WidgetTasks(done: 3, total: 5), workflow: wf24)]))
    let m = try #require(motif(s))
    guard case let .progress(p) = m else { Issue.record("nie linia: \(m)"); return }
    #expect(p.label == "2/4" && p.source == .workflow)
    #expect(abs((p.fraction ?? 0) - 1.25 / 4.0) < 1e-9)
    #expect(abs(wf24.agentFraction - 4.0 / 9.0) < 1e-9)
    #expect(WingWorkflowStyle.selected == .minimal && WingWorkflowStyle.allCases == [.minimal])
  }

  @Test func workflowBezFazLiczbaZadanAlboNic() {
    let bare = WidgetWorkflow(total: 4, done: 1)
    #expect(WingWorkflowStyle.minimal.progress(bare, tasks: .measured(done: 2, total: 3)).label == "2/3")
    #expect(WingWorkflowStyle.minimal.progress(bare, tasks: .unmeasured).label == nil)
    #expect(WingWorkflowStyle.minimal.progress(bare, tasks: .unmeasured).fraction == 0.25)
    // Między fazami (nikt nie pracuje): liczba = domknięte fazy.
    let between = WidgetWorkflow(total: 5, done: 5, phases: [WidgetWorkflowPhase(total: 3, done: 3, running: 0),
                                                            WidgetWorkflowPhase(total: 2, done: 2, running: 0),
                                                            WidgetWorkflowPhase(total: 0, done: 0, running: 0)])
    #expect(between.currentPhase == 2)
  }

  @Test func skonczylPtaszekNiesieAlarm() {
    let alarms = [WidgetAlarm(id: "acc", kind: "done", at: 900), WidgetAlarm(id: "x", kind: "done", at: 800)]
    let s = state(snap([agent("acc", "done"), agent("x", "done")], alarms: alarms))
    #expect(motif(s) == .finished(alarmKey: "acc@900", sending: false))
    // Alarm obserwowanego jest w motywie (zielona kropka do kliknięcia), drugi alarm zostaje osobną kropką.
    #expect(s.left == [.motif(.finished(alarmKey: "acc@900", sending: false)),
                       .alarm(key: "x@800", hue: .green, sending: false)])
    #expect(s.leftWing == CGFloat(14 + 7 + 7))
    // Po ack: spokojna kropka bez alarmu.
    #expect(motif(state(snap([agent("acc", "done")]))) == .finished(alarmKey: nil, sending: false))
  }

  @Test func czekaBursztynPorazkaCzerwien() {
    let a = state(snap([agent("acc", "needs", detail: "asked")], alarms: [WidgetAlarm(id: "acc", kind: "needs", at: 5)]))
    #expect(motif(a) == .waiting(hue: .amber, alarmKey: "acc@5", sending: false) && a.left.count == 1)
    let f = state(snap([agent("acc", "needs", detail: "error")]))
    #expect(motif(f) == .waiting(hue: .red, alarmKey: nil, sending: false))
    #expect(motif(state(snap([agent("acc", "idle")]))) == .resting)
  }

  @Test func nikogoNieObserwujeszSpiacaGlauka() {
    let s = state(snap([agent()], watched: []))
    #expect(s.left == [.motif(.sleeping)] && s.leftWing == WingLayout.glauka)
    #expect(state(snap([agent()], watched: [], glauka: false)).left.isEmpty)       // Glauka wyłączona: nic
    #expect(state(snap([agent()], watched: [], glauka: nil)).left == [.motif(.sleeping)])  // stary demon
    #expect(state(snap([agent()]), link: .down(failures: 2)).left.isEmpty)
    #expect(state(snap([agent()]), link: .connecting).left.isEmpty)
  }

  @Test func rozwinietyBezMotywu() {
    let alarms = [WidgetAlarm(id: "acc", kind: "done", at: 900)]
    let s = state(snap([agent("acc", "done")], alarms: alarms), reason: .hover)
    #expect(s.left == [.alarm(key: "acc@900", hue: .green, sending: false)])
  }

  // MARK: iskra

  @Test func iskraPrzyKazdejAkcji() {
    var p = WidgetWingPulse()
    func obs(_ a: WidgetAgent, watched: [String] = ["acc"]) -> Bool {
      p.observe(WidgetModel(snapshot: snap([a], watched: watched)))
    }
    #expect(!obs(agent(lastActive: 1)))                                  // pierwsza migawka: nie ma z czym porównać
    #expect(obs(agent(lastActive: 2)) && p.seq == 1)                     // lastActive się zmienił
    #expect(!obs(agent(lastActive: 2)) && p.seq == 1)                    // bez zmian: cisza
    #expect(obs(agent(lastActive: 2, detail: "shell", detailText: "npm test")) && p.seq == 2)
    #expect(obs(agent(tasks: WidgetTasks(done: 4, total: 5), lastActive: 2, detail: "shell",
                      detailText: "npm test")) && p.seq == 3)            // krok listy zadań
    #expect(obs(agent(workflow: wf24, lastActive: 2, detail: "shell", detailText: "npm test")))
    #expect(!obs(agent("b", lastActive: 9), watched: ["b"]) && p.seq == 4)   // zmiana obserwowanego
    #expect(!obs(agent("b", "needs", lastActive: 10), watched: ["b"]))  // nie pracuje: bez iskry
    #expect(!obs(agent("b", lastActive: 10), watched: []) && p.agentId == nil)
    // Licznik trafia do motywu.
    let s = state(snap([agent(lastActive: 3)]), pulse: p)
    #expect(motif(s) == .progress(WingProgress(label: nil, fraction: nil, source: .none, sparkSeq: 4)))
  }

  // MARK: taby

  @Test func tabZCzekajacymOddycha() {
    let tabs = [WidgetTab(id: "a", name: "Main", order: 0, state: .working, open: 1),
                WidgetTab(id: "b", name: "Docs", order: 1, state: .needs, open: 1),
                WidgetTab(id: "c", name: "Deck", order: 2, state: .idle, open: 0)]
    let s = state(snap([agent()], tabs: tabs))
    #expect(s.right.map(\.breathes) == [false, true, false])
    #expect(!WidgetBandItem.dot(.amber).breathes && !WidgetBandItem.alarm(key: "k", hue: .amber, sending: false).breathes)
  }

  // MARK: dekodowanie workflow

  @Test func dekodowanieWorkflowTylkoPotrzebnePola() throws {
    let json = Data("""
    {"agents":[{"id":"a","group":"working","workflows":[
      {"id":"wf_old","name":"x","state":"done","total":3,"done":3,"phases":[]},
      {"id":"wf_empty","state":"running","total":0,"done":0},
      {"id":"wf_1","name":"deck","state":"running","startedAt":1,"updatedAt":2,"total":9,"done":11,
       "phases":[{"title":"Zbierz","total":3,"done":3,"running":0},{"title":"","total":5,"done":0,"running":5},
                 {"title":"Napisz","total":4,"done":1,"running":2},{"total":1}],
       "running":[{"label":"agent","phase":"Napisz","tool":"Edit"}]}]},
     {"id":"b","group":"working","workflows":"zły typ"},
     {"id":"c","group":"working","workflows":[{"state":"running","total":"dużo"}]}]}
    """.utf8)
    let s = try AgentsSnapshot.decode(json)
    #expect(s.agents.count == 3 && s.droppedRows == 0)               // zły workflow nie gasi wiersza
    let w = try #require(s.agents[0].workflow)
    #expect(w.total == 9 && w.done == 9)                             // done przycięte do total
    #expect(w.phases == [WidgetWorkflowPhase(total: 3, done: 3, running: 0),
                         WidgetWorkflowPhase(total: 4, done: 1, running: 2)])   // fazy bez tytułu pominięte
    #expect(w.currentPhase == 2)
    #expect(s.agents[1].workflow == nil && s.agents[2].workflow == nil)
    #expect(try AgentsSnapshot.decode(Data(#"{"agents":[{"id":"a","group":"idle"}]}"#.utf8)).agents[0].workflow == nil)
  }

  // MARK: szerokości

  @Test func szerokosciMotywow() {
    #expect(WingMotif.progress(WingProgress(label: "3/5", fraction: 0.6, source: .tasks)).width == 54)
    #expect(WingMotif.progress(WingProgress(label: "12/15", fraction: 0.8, source: .tasks)).width == CGFloat(33 + 6 + 28))
    #expect(WingMotif.finished(alarmKey: nil, sending: false).width == 14)
    #expect(WingMotif.waiting(hue: .amber, alarmKey: nil, sending: false).width == WidgetLayout.dot)
    // Schowana Glauka: pełna twarz w komórce znaku Maca 27 × 22 pt.
    #expect(WingMotif.resting.width == WidgetLayout.dot && WingMotif.sleeping.width == 27)
    #expect(WingLayout.labelWidth("3/5") == 20)
  }
}

// MARK: - skorupa niesymetryczna

private let ekran16 = NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38))
private let ekran14 = NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
  auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
  auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

@Suite struct SkorupaNiesymetrycznaTests {
  /// (lewe, prawe): 1 obserwowany + 2 taby, sama Glauka, linia z 3 alarmami + 6 tabów z pinezką, puste.
  private let cases: [(CGFloat, CGFloat)] = [(54, 21), (22, 0), (109, 104), (0, 0), (0, 77), (14, 35)]

  @Test func krawedzieZWlasnejTresci() throws {
    for screen in [ekran16, ekran14] {
      let g = try #require(NotchGeometry(screen: screen))
      for (l, r) in cases {
        let s = g.restingShell(left: l, right: r)
        #expect(s.minX == g.notch.minX - (10 + l + 18))
        #expect(s.maxX == g.notch.maxX + 10 + r + 18)
        #expect(s.height == g.bandHeight && s.maxY == screen.frame.maxY)
        let z = g.wingZones(inShell: s, left: l, right: r)
        #expect(z.left.width == l && z.right.width == r)
        // Każde skrzydło poza wcięciem, dokładnie 10 pt odstępu.
        #expect(g.notch.minX - z.left.maxX == 10 && z.right.minX - g.notch.maxX == 10)
        if l != r { #expect(g.notch.midX - s.minX != s.maxX - g.notch.midX) }      // lewe ≠ prawe → niesymetryczna
      }
    }
  }

  @Test func jedenObserwowanyIDwaTabyBezRezerwy() throws {
    // Właściciel: przy jednym obserwowanym lewe skrzydło rezerwowało puste miejsce (szerokość = szersze z obu).
    let g = try #require(NotchGeometry(screen: ekran16))
    let s = g.restingShell(left: 54, right: 21)
    #expect(s == CGRect(x: 918 - 82, y: 1291, width: 82 + 220 + 49, height: 38))
    #expect(s.width < g.restingWidth(wing: 54))                      // dawna symetria: 2 × 54
  }

  @Test func pusteSkrzydloMinimalne() throws {
    for screen in [ekran16, ekran14] {
      let g = try #require(NotchGeometry(screen: screen))
      let s = g.restingShell(left: 22, right: 0)
      #expect(s.maxX == g.notch.maxX + g.metrics.notchGap + g.metrics.bandPadding)
      #expect(g.wingWidth(0) == 0 && g.metrics.wingMinWidth == 0)
    }
  }

  /// MINIMAL-A §2.2: rozwinięta skorupa ma krawędzie pasa (nie jest już wyśrodkowana na 420), najmniej 400 pt.
  @Test func rozwinietaKrawedziePasaINieWezszaNiz400() throws {
    for screen in [ekran16, ekran14] {
      let g = try #require(NotchGeometry(screen: screen))
      for (l, r) in cases {
        let e = g.expandedShell(bodyHeight: 150, left: l, right: r)
        let rest = g.restingShell(left: l, right: r)
        #expect(e.width >= 360 - 0.001 && e.width == max(360, rest.width))
        #expect(e.minX <= rest.minX + 0.001 && e.maxX >= rest.maxX - 0.001)
        if rest.width >= 360 { #expect(e.minX == rest.minX && e.maxX == rest.maxX) }
        let z = g.wingZones(inShell: e, left: l, right: r)
        #expect(z.left.maxX <= g.notch.minX - 10 + 0.001 && z.right.minX >= g.notch.maxX + 10 - 0.001)
      }
    }
  }

  @Test func oknoPaneluStaleIObejmujeSkorupe() throws {
    for screen in [ekran16, ekran14] {
      let g = try #require(NotchGeometry(screen: screen))
      let frames = cases.flatMap { (l, r) in
        [g.panelFrame(forShell: g.restingShell(left: l, right: r)),
         g.panelFrame(forShell: g.expandedShell(bodyHeight: 150, left: l, right: r))]
      }
      // Ta sama lewa krawędź i szerokość niezależnie od skrzydeł: okno nie skacze, skorupa zmienia się w nim.
      #expect(Set(frames.map(\.minX)).count == 1 && Set(frames.map(\.width)).count == 1)
      for (l, r) in cases {
        let s = g.restingShell(left: l, right: r)
        #expect(g.panelFrame(forShell: s).contains(s.insetBy(dx: -g.metrics.ear, dy: 0)))
      }
      // Rzadki nadmiar (skrzydło szersze niż zapas) poszerza okno.
      let wide = g.restingShell(left: 200, right: 0)
      #expect(g.panelFrame(forShell: wide).contains(wide.insetBy(dx: -g.metrics.ear, dy: 0)))
    }
  }

  @Test func trafienieKliknieciaWNiesymetrycznejSkorupie() throws {
    let g = try #require(NotchGeometry(screen: ekran16))
    let s = g.restingShell(left: 54, right: 21), r = g.metrics.restingRadius
    func hit(_ x: CGFloat) -> Bool { NotchGeometry.shellContains(CGPoint(x: x, y: s.maxY - 10), shell: s, radius: r) }
    #expect(hit(918 - 10 - 27))                                     // środek linii lewego skrzydła
    #expect(hit(1138 + 10 + 10))                                    // kropki tabów
    #expect(!hit(1138 + 10 + 21 + 18 + 5))                          // tuż za prawą krawędzią: pasek menu
    #expect(hit(918 - 10 - 54 - 18 + 1) && !hit(918 - 10 - 54 - 18 - 2))
  }
}
