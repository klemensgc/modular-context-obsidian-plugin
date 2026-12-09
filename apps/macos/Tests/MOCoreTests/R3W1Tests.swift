// R3W1Tests (runda 3 widgetu, tor W1; kontrakt R3 §9.3):
//   dekoder pól C1 na wzorcu `api-r3-c1.json` (kopia §10.1), stary demon (brak kluczy → UI R2), gest skupienia (próg,
//   strefy, klik vs przeciągnięcie), nadpisania optymistyczne, kompozycja lewego skrzydła S2 dla wszystkich kombinacji,
//   karta końca S3 (teksty, kolory, czas, obejrzane), krzywe S4/S5, brak cofania odpowiedzi, Stop turn tylko
//   u pracującego z `canInterrupt`, karta powrotu, bursztyn „Others”, lease, `petActive` chowa śpiącą Glaukę.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
private let ekranik = testsDir.deletingLastPathComponent().deletingLastPathComponent()

/// Wzorzec C1 (kontrakt §10.1), obok wzorca C2 w `Fixtures/`; `exclude` w Package.swift trzyma budowę bez ostrzeżeń
/// SwiftPM o nieobsłużonym zasobie (integracja R3: jedno miejsce wzorców W1 i W2).
private func fixture() throws -> AgentsSnapshot {
  try AgentsSnapshot.decode(try Data(contentsOf: ekranik.appendingPathComponent("Tests/MOCoreTests/Fixtures/api-r3-c1.json")))
}

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

private let utc = TimeZone(identifier: "UTC")!
private let notch = CGRect(x: 918, y: 1291, width: 220, height: 38)

private func row(_ id: String, _ group: String, name: String? = nil, workflow: WidgetWorkflow? = nil,
                 canInterrupt: Bool? = nil, lastActive: Double = 900_000) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name ?? id, group: group, workflow: workflow,
                      elapsedMs: group == "working" ? 300_000 : nil, lastActive: lastActive, inPlugin: true)
  a.canInterrupt = canInterrupt
  return a
}

private let running = WidgetWorkflow(total: 4, done: 2, phases: [WidgetWorkflowPhase(total: 1, done: 1, running: 0),
                                                                  WidgetWorkflowPhase(total: 2, done: 1, running: 1),
                                                                  WidgetWorkflowPhase(total: 1, done: 0, running: 0)],
                                     id: "wf_run")

private func endEntry(_ id: String, failed: Bool = false, seen: Bool = false) -> WidgetWorkflowEnd {
  WidgetWorkflowEnd(id: id, rowId: "p:0:7", sessionId: "s7", name: "Wave 11", outcome: failed ? .failed : .completed,
                    startedAt: 1_763_213_940_000, endedAt: 1_763_215_140_000, phasesDone: failed ? 2 : 4, phasesTotal: 4,
                    agentsDone: failed ? 6 : 11, agentsTotal: failed ? 9 : 11, seenAt: seen ? 1_763_215_200_000 : nil,
                    seenVia: seen ? .ok : nil)
}

/// Migawka z `mine`: przypięty Main (pracuje), Notes bez przypięcia; opcjonalnie workflow, skupienie, końce.
private func snap(pinMain: Bool = true, workflowOn: String? = nil, focus: WidgetFocusModeState? = nil,
                  ends: [WidgetWorkflowEnd]? = nil, tabs: [WidgetTab]? = nil) -> AgentsSnapshot {
  var main = row("main", "working", name: "Main", canInterrupt: true)
  var notes = row("notes", "done", name: "Notes")
  if workflowOn == "main" { main.workflow = running }
  if workflowOn == "notes" { notes.workflow = running; notes.group = "working" }
  var s = AgentsSnapshot(now: 1_763_215_200_000, agents: [main, notes])
  s.mine = WidgetMine(visible: ["main", "notes"], others: [], pins: pinMain ? ["main": WidgetPin(pinned: true)] : [:])
  s.glauka = true
  s.tabs = tabs ?? [WidgetTab(id: "t1", name: "Main", order: 0, state: .working, open: 1),
                    WidgetTab(id: "t2", name: "Backlog", order: 1, state: .needs, open: 1),
                    WidgetTab(id: "t3", name: "Widget", order: 2, state: .idle, open: 0)]
  s.focusMode = focus
  s.workflowEnds = ends
  return s
}

private func focusState(_ ids: [String], workflow: Bool = false) -> WidgetFocusModeState {
  WidgetFocusModeState(tabs: ids.enumerated().map { i, id in
    WidgetFocusModeTab(tabId: id, name: id, at: Double(i), state: .working,
                       workflow: workflow && i == 0 ? WidgetFocusWorkflow(id: "wf", phase: 2, phases: 4, fraction: 0.4) : nil)
  })
}

private func compose(_ s: AgentsSnapshot, petActive: Bool = false) -> WidgetLeftWingResult {
  let m = WidgetModel(snapshot: s)
  let pinned = WidgetList.leftWing(model: m, queue: [], flow: AlarmFlow(), link: .up, pulse: WidgetWingPulse(),
                                   interaction: WidgetInteraction())
  return WidgetLeftWing.compose(model: m, pinnedItems: pinned, focus: m.focusMode, petActive: petActive)
}

@Suite("R3 · kontrakt C1 w widgecie")
struct R3KontraktTests {
  @Test func dekoderWzorcaC1() throws {
    let s = try fixture()
    #expect(s.droppedRows == 0)
    let deck = try #require(s.agents.first { $0.id == "p:0:3" })
    #expect(deck.canInterrupt == true && deck.tabId == "t_aaaaaaa1")
    let notes = try #require(s.agents.first { $0.id == "p:0:4" })
    #expect(notes.turnMs == 4000 && notes.shortTurn && notes.group == "done")
    #expect(s.mine?.othersWaiting == ["c:9a8b7c6d-0000-4000-8000-000000000009"])
    #expect(s.mine?.autoBell == ["p:0:3", "p:0:4"])
    let f = try #require(s.focusMode)
    #expect(f.max == 3 && f.tabs.count == 1)
    #expect(f.tabs[0] == WidgetFocusModeTab(tabId: "t_aaaaaaa1", name: "Backlog", at: 1_763_214_000_000, present: true,
                                            state: .working, urgentId: "p:0:3", agents: ["p:0:3", "p:0:4"]))
    let e = try #require(s.workflowEnds?.first)
    #expect(e.id == "wf_cd34ef56" && e.rowId == "p:0:7" && e.tabId == "main" && e.outcome == .completed)
    #expect(e.phasesDone == 4 && e.phasesTotal == 4 && e.agentsDone == 11 && e.agentsTotal == 11 && !e.seen)
    let a = try #require(s.away)
    #expect(a.id == "aw_0123456789ab" && a.state == .returned && a.finished == ["p:0:7"] && a.workflows == ["wf_cd34ef56"])
  }

  @Test func staryDemonBezKluczyToR2() throws {
    let s = snap()
    #expect(s.focusMode == nil && s.workflowEnds == nil && s.away == nil)
    let st = WidgetViewState.make(model: WidgetModel(snapshot: s), reason: nil, flow: AlarmFlow(), link: .up)
    #expect(st.focus == nil && st.leftKind == .pinned)
    #expect(!st.right.contains { if case .gap = $0 { return true }; return false })
    // Bez `focusMode` nie ma menu prawego kliku.
    #expect(WidgetFocusLines.menuTitle(tabId: "t1", focus: nil) == nil)
  }

  @Test func alarmSuperagentaZPolami() throws {
    let json = #"{"now":1,"agents":[],"alarms":[{"id":"p:0:5","kind":"needs","at":1,"turnMs":null,"quiet":false,"source":"superagent","reason":"never:push"}]}"#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.alarms.first?.source == "superagent" && s.alarms.first?.reason == "never:push")
    let m = WidgetModel(snapshot: s)
    #expect(m.alarms.first?.source == "superagent")
  }

  @Test func zlyKsztaltNowychPolNieGasiWiersza() throws {
    let json = #"{"now":1,"agents":[{"id":"p:0:1","group":"working","canInterrupt":"tak","turnMs":"x","tabId":5}],"focusMode":"zly","workflowEnds":[{"id":"x"}],"away":{"id":"aw_1","state":"???"}}"#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.agents.count == 1 && s.agents[0].canInterrupt == nil && s.agents[0].tabId == nil)
    #expect(s.focusMode == nil && s.workflowEnds == [] && s.away == nil)
  }

  @Test func dzwonekSkupieniaISuperagentPrzerywaja() {
    var s = snap(pinMain: false)
    s.mine?.autoBell = ["notes"]
    let m = WidgetModel(snapshot: s)
    let a = WidgetAlarmItem(agentId: "notes", kind: "done", at: 1, tone: .ok, name: "Notes", remark: nil)
    let b = WidgetAlarmItem(agentId: "main", kind: "needs", at: 2, tone: .urgent, name: "Main", remark: nil, source: "superagent")
    let c = WidgetAlarmItem(agentId: "main", kind: "done", at: 3, tone: .ok, name: "Main", remark: nil)
    let out = WidgetInterrupt.filter([a, b, c], model: m, workflows: WidgetWorkflowMemory())
    #expect(out.map(\.at) == [1, 2])
  }
}

@Suite("R3 · S1 gest i skupienie")
struct R3SkupienieTests {
  @Test func progSzesciuPunktow() {
    var d = WidgetTabDrag(tabId: "t2", source: .right, start: CGPoint(x: 1200, y: 1310))
    #expect(!d.move(to: CGPoint(x: 1195, y: 1310)) && !d.active)
    #expect(d.move(to: CGPoint(x: 1194, y: 1310)) && d.active)
  }

  @Test func klikPonizejProgu() {
    var d = WidgetTabDrag(tabId: "t2", source: .right, start: CGPoint(x: 1200, y: 1310))
    #expect(d.release(at: CGPoint(x: 1203, y: 1312), notch: notch) == .click("t2"))
  }

  @Test func strefyUpuszczenia() {
    #expect(WidgetTabDrag.zone(x: 900, notch: notch) == .left)
    #expect(WidgetTabDrag.zone(x: 1000, notch: notch) == .notch)
    #expect(WidgetTabDrag.zone(x: 1150, notch: notch) == .right)
    var d = WidgetTabDrag(tabId: "t2", source: .right, start: CGPoint(x: 1200, y: 1310))
    #expect(d.release(at: CGPoint(x: 880, y: 1310), notch: notch) == .focus("t2"))
    var c = WidgetTabDrag(tabId: "t2", source: .right, start: CGPoint(x: 1200, y: 1310))
    #expect(c.release(at: CGPoint(x: 1000, y: 1310), notch: notch) == .cancel)
    var back = WidgetTabDrag(tabId: "t2", source: .left, start: CGPoint(x: 880, y: 1310))
    #expect(back.release(at: CGPoint(x: 1180, y: 1310), notch: notch) == .unfocus("t2"))
    var same = WidgetTabDrag(tabId: "t2", source: .right, start: CGPoint(x: 1200, y: 1310))
    #expect(same.release(at: CGPoint(x: 1250, y: 1310), notch: notch) == .cancel)
  }

  @Test func nadpisaniaOptymistyczne() {
    let tabs = snap().tabs
    var o = WidgetFocusOverrides()
    o.set("t2", WidgetFocusOverride(on: true, atMs: 1_000))
    let base = WidgetFocusModeState()
    let shown = o.apply(to: base, tabs: tabs, daemonNow: 5)
    #expect(shown?.tabIds == ["t2"] && shown?.tabs[0].name == "Backlog" && shown?.tabs[0].state == .needs)
    // Stary demon (brak focusMode) → brak skupienia mimo nadpisań.
    #expect(o.apply(to: nil, tabs: tabs, daemonNow: 5) == nil)
    #expect(o.expired(nowMs: 4_999).isEmpty && o.expired(nowMs: 5_000) == ["t2"])
    #expect(o.settle(with: WidgetFocusModeState(tabs: [WidgetFocusModeTab(tabId: "t2")])) == ["t2"] && o.isEmpty)
  }

  @Test func czwartyZastepujeNajstarszy() {
    var o = WidgetFocusOverrides()
    o.set("t4", WidgetFocusOverride(on: true, atMs: 0))
    let shown = o.apply(to: focusState(["a", "b", "c"]), tabs: nil, daemonNow: 9)
    #expect(shown?.tabIds == ["b", "c", "t4"])
    var off = WidgetFocusOverrides()
    off.set("b", WidgetFocusOverride(on: false, atMs: 0))
    #expect(off.apply(to: focusState(["a", "b"]), tabs: nil, daemonNow: 9)?.tabIds == ["a"])
  }

  @Test func linieTabow() {
    var f = focusState(["t1", "t2"], workflow: true)
    f.tabs[1].state = .needs
    let l = WidgetFocusLines.make(f, autoRings: ["t2"])
    #expect(l[0].label == "2/4" && l[0].fraction == 0.4 && l[0].hasLine)
    // Bez workflowu: SAMA kropka w kolorze stanu (bez linii, bez liczby).
    #expect(l[1].label == nil && !l[1].hasLine && l[1].hue == .amber && l[1].breathes && l[1].autoRing)
    #expect(WidgetFocusLayout.width([l[1]]) == WidgetFocusLayout.dot)
    #expect(WidgetFocusLines.menuTitle(tabId: "t1", focus: f) == "Unpin")
    #expect(WidgetFocusLines.menuTitle(tabId: "t3", focus: f) == "Pin")
  }

  @Test func lukaPoPrawejIPasBezRuchu() {
    for n in 1...3 {
      let ids = Array(["t1", "t2", "t3"].prefix(n))
      let m = WidgetModel(snapshot: snap(focus: focusState(ids, workflow: true)))
      var r3 = WidgetR3Context(focus: m.focusMode)
      r3.sides = .followingDots                       // układ dawny; lustro: WidgetSidesTests
      let rest = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, r3: r3)
      let open = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up, r3: r3)
      // Luki w miejscu przeniesionych kropek, liczba elementów prawego skrzydła bez zmian (nic się nie przesuwa).
      #expect(rest.right.count == 3)
      #expect(rest.right.filter { if case .gap = $0 { return true }; return false }.count == n)
      #expect(rest.leftKind == .focus)
      // D1: pas identyczny w spoczynku i po rozwinięciu.
      #expect(rest.left == open.left && rest.right == open.right && rest.leftWing == open.leftWing)
    }
  }

  @Test func przeciaganaKropkaZostawiaLuke() {
    let m = WidgetModel(snapshot: snap(focus: WidgetFocusModeState()))
    var i = WidgetInteraction()
    i.draggingTab = "t3"
    var r3 = WidgetR3Context(focus: m.focusMode)
    r3.sides = .dotsFollowing
    let st = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    // kropki po lewej (kolejność kropek bez zmian, ostatnia przy wcięciu).
    #expect(st.left.last == .gap(tabId: "t3"))
  }
}

@Suite("R3 · S2 lewe skrzydło")
struct R3LeweSkrzydloTests {
  @Test func przypietyWygrywaSam() {
    let r = compose(snap())
    #expect(r.kind == .pinned && r.losers.isEmpty)
  }

  @Test func pustoBezPetaToSpiacaGlauka() {
    let r = compose(snap(pinMain: false))
    #expect(r.kind == .empty && r.items == [.motif(.sleeping)])
    // Pet W2 działa → bez śpiącej mini-Glauki.
    #expect(compose(snap(pinMain: false), petActive: true).items.isEmpty)
  }

  @Test func workflowPrzedPrzypietym() {
    let r = compose(snap(workflowOn: "notes"))
    #expect(r.kind == .workflow)
    #expect(r.losers == [.loser(hue: .cu, target: .agent("main"))])
    // Kropki przegranych na ZEWNĘTRZNYM końcu (przed zwycięzcą w kolejności od lewej).
    if case .loser = r.items.first {} else { Issue.record("przegrany nie jest na lewym końcu") }
  }

  @Test func skupieniePrzedWorkflowem() {
    let r = compose(snap(workflowOn: "notes", focus: focusState(["t1", "t2"])))
    #expect(r.kind == .focus)
    // Skupienie wygrało: przegrani to workflow i przypięty (najwyższy priorytet najbliżej zwycięzcy).
    #expect(r.losers == [.loser(hue: .cu, target: .agent("main")), .loser(hue: .cu, target: .agent("notes"))])
  }

  @Test func koniecPrzedWszystkim() {
    let r = compose(snap(workflowOn: "notes", focus: focusState(["t1", "t2", "t3"]), ends: [endEntry("wf_a")]))
    #expect(r.kind == .workflowEnd)
    #expect(r.items.last == .endMark(id: "wf_a", hue: .green, label: "4/4", seen: false))
    // Najwyżej 3 przegranych: taby skupienia (3) wypełniają limit, workflow i przypięty odpadają.
    #expect(r.losers.count == WidgetLeftWing.maxLosers)
    #expect(r.losers.allSatisfy { if case .loser(_, .tab) = $0 { return true }; return false })
  }

  @Test func obejrzanyKoniecToKropkaONajnizszymPriorytecie() {
    let r = compose(snap(ends: [endEntry("wf_ok", seen: true), endEntry("wf_bad", failed: true, seen: true)]))
    #expect(r.kind == .pinned)
    // WIDGET-R4: obejrzany koniec = ten sam znak „✓ x/x” (nie mała kropka), tylko najnowszy.
    #expect(r.losers.isEmpty && r.items.first == .endMark(id: "wf_ok", hue: .green, label: "4/4", seen: true))
    #expect(!r.items.contains { if case let .endMark(id, _, _, _) = $0 { return id == "wf_bad" }; return false })
    // Bez nikogo przypiętego: sam znak obejrzanego (pet działa).
    let e = compose(snap(pinMain: false, ends: [endEntry("wf_ok", seen: true)]), petActive: true)
    #expect(e.kind == .empty && e.items == [.endMark(id: "wf_ok", hue: .green, label: "4/4", seen: true)])
  }

  @Test func wszystkieKombinacje() {
    for end in [false, true] {
      for focus in [false, true] {
        for wf in [false, true] {
          for pin in [false, true] {
            let r = compose(snap(pinMain: pin, workflowOn: wf ? "notes" : nil, focus: focus ? focusState(["t1"]) : nil,
                                 ends: end ? [endEntry("e")] : nil))
            let expected: WidgetLeftKind = end ? .workflowEnd : focus ? .focus : wf ? .workflow : pin ? .pinned : .empty
            #expect(r.kind == expected, "end=\(end) focus=\(focus) wf=\(wf) pin=\(pin)")
            #expect(r.losers.count <= WidgetLeftWing.maxLosers)
          }
        }
      }
    }
  }
}

@Suite("R3 · S3 koniec workflowu")
struct R3KoniecTests {
  /// MINIMAL-A §4.7: linia końca zamiast karty-tarczy.
  @Test func zdanieLiniiKonca() {
    #expect(WidgetWorkflowEnds.sentence(endEntry("wf"), timeZone: utc) == "Finished 13:59 · 4/4 phases · 11/11 agents")
    let l = WidgetLines.endLine(endEntry("wf"), timeZone: utc)
    #expect(l.name == "Wave 11" && l.hue == .green && l.action == .terminal("p:0:7") && l.kind == .end)
  }

  @Test func zdanieLiniiPorazki() {
    let e = endEntry("wf", failed: true)
    #expect(WidgetWorkflowEnds.sentence(e, timeZone: utc) == "Failed 13:59 · 2/4 phases · 6/9 agents")
    #expect(WidgetLines.endLine(e, timeZone: utc).hue == .red && e.ringFraction == 0.5 && e.bandLabel == "2/4")
  }

  @Test func pierwszaMigawkaBezKart() {
    var t = WidgetWorkflowEndTracker()
    #expect(t.fresh([endEntry("old")]).isEmpty)
    #expect(t.fresh([endEntry("new"), endEntry("old")]).map(\.id) == ["new"])
    #expect(t.fresh([endEntry("new"), endEntry("old")]).isEmpty)
    #expect(t.fresh([endEntry("seen", seen: true)]).isEmpty)
  }

  @Test func cichyAlarmBezKarty() {
    let e = endEntry("wf")
    let quiet = WidgetAlarmItem(agentId: "p:0:7", kind: "done", at: 1, tone: .ok, name: "", remark: nil, quiet: true)
    #expect(!WidgetWorkflowEnds.interrupts(e, alarms: [quiet]))
    #expect(WidgetWorkflowEnds.interrupts(e, alarms: []))
  }


  /// Linia samoczynna końca: jedyna treść skorupy (tryb `auto`); przy najechaniu z listą — zwykłe linie.
  @Test func liniaKoncaJedynaTresc() {
    let m = WidgetModel(snapshot: snap(ends: [endEntry("wf")]))
    var r3 = WidgetR3Context()
    r3.autoLine = .end(endId: "wf", rowId: "p:0:7")
    let st = WidgetViewState.make(model: m, reason: .line, flow: AlarmFlow(), link: .up,
                                  interaction: WidgetInteraction(mode: .auto), r3: r3)
    // Nieobejrzany koniec może zająć dwa wiersze (39 pt): 0 + 39 + 10; jeden wiersz: 0 + 22 + 10.
    let h = st.body?.lines?.auto?.tall == true ? 49 : 32
    #expect(st.body?.lines?.mode == .auto && st.body?.lines?.auto?.kind == .end && st.bodyHeight == CGFloat(h))
    #expect(st.body?.lines?.auto?.glyph == .check)
    let hov = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up, r3: r3)
    #expect(hov.body?.lines?.mode == .lines)
  }

  @Test func trasySeen() throws {
    let b = WidgetCommands.workflowSeenBody(id: "wf_cd34ef56", via: .ok)
    #expect(String(decoding: b, as: UTF8.self) == #"{"id":"wf_cd34ef56","via":"ok"}"#)
  }
}

@Suite("R3 · S4/S5 krzywe")
struct R3KrzyweTests {
  /// Krzywa S4 bez zmian (easeInOutCubic); TEMPO 16.11 skróciło czas do 0,20 s (było 0,40 s).
  @Test func rozwijanieCubic020() {
    let c = WidgetCurve.expand
    #expect(c == WidgetCurve(0.65, 0, 0.35, 1, duration: 0.20))
    #expect(WidgetCurve.expandRange.contains(c.duration))
    // Wolny start i koniec, szybki środek: po 25 % czasu < 10 % drogi, nachylenie ≥ 2× liniowego.
    #expect(c.startShare < 0.10 && c.maxSlope > 2.0)
    #expect(abs(c.value(at: 0.5) - 0.5) < 1e-6)
    // Dotychczasowa sinusoida: start szybszy, nachylenie ok. 1,57×.
    let s = WidgetCurve.legacySine
    #expect(s.startShare > c.startShare && abs(s.maxSlope - 1.57) < 0.06)
  }

  @Test func sprezynaPrzypiecia() {
    let p = WidgetSpringCurve.pin
    #expect(p.response == 0.35 && p.dampingFraction == 0.63)
    #expect(abs(p.overshoot - 0.08) < 0.005)
  }

  @Test func zrodloUzywaKrzywych() throws {
    let v = try zrodlo("Sources/moduleONE/Widget/WidgetView.swift")
    #expect(v.contains("static let shellMotion = WidgetMotion.curve(.expand)"))
    #expect(v.contains(".animation(animate ? WidgetView.shellMotion : nil, value: state.body?.kind)"))
    #expect(!v.contains(".easeOut(duration: 0.18)"))
    let l = try zrodlo("Sources/moduleONE/Widget/LineListView.swift")
    #expect(l.contains("WidgetMotion.curve(.listChange)"))
    #expect(!l.contains("swing"))
  }

}

@Suite("R3 · S6 Stop turn, powrót, Recent, lease")
struct R3KartaTests {
  @Test func stopTurnTylkoUPracujacegoZCanInterrupt() {
    var s = snap()
    s.agents.append(row("idle", "idle", canInterrupt: true))
    s.agents.append(row("w2", "working"))
    s.mine?.visible += ["idle", "w2"]
    let b = WidgetLines.agentLines(model: WidgetModel(snapshot: s), interaction: WidgetInteraction(), follow: nil,
                                   r3: WidgetR3Context()).byId
    #expect(b["main"]?.row?.canStop == true)
    #expect(b["w2"]?.row?.canStop == false && b["idle"]?.row?.canStop == false && b["notes"]?.row?.canStop == false)
    #expect(String(decoding: WidgetCommands.interruptBody(agentId: "p:0:3"), as: UTF8.self) == #"{"id":"p:0:3"}"#)
  }

  @Test func odpowiedzBezCofania() throws {
    let l = try zrodlo("Sources/moduleONE/Widget/OpenLineView.swift").lowercased()
    #expect(!l.contains("undo") && !l.contains("countdown"))
    let c = try zrodlo("Sources/moduleONE/Widget/WidgetController.swift")
    let answer = try #require(c.range(of: "private func answer(_ id: String, options: [Int]"))
    let tail = String(c[answer.lowerBound...].prefix(600))
    #expect(tail.contains("c.answer(agentId: id, options: options") && !tail.contains("asyncAfter"))
  }

  /// MINIMAL-A §4.8: linia powrotu z licznikami zamiast karty z OK.
  @Test func liniaPowrotu() throws {
    let s = try fixture()
    #expect(WidgetAway.counts(s.away!).map(\.text) == ["1 finished", "1 workflow ended"])
    let a = WidgetAwayState(id: "aw_x", state: .away, finished: ["a", "b"], waiting: ["c"])
    #expect(WidgetAway.counts(a).map(\.text) == ["1 waiting", "2 finished"])
    #expect(WidgetAway.counts(a).map(\.hue) == [.amber, .green])
    #expect(WidgetLines.backLine(a, awayId: "aw_x").action == .lines)
    #expect(WidgetAway.suppressesExpand(a))
    #expect(!WidgetAway.shouldShow(a, moved: false, shownIds: []))
    #expect(WidgetAway.shouldShow(a, moved: true, shownIds: []))
    #expect(!WidgetAway.shouldShow(a, moved: true, shownIds: ["aw_x"]))
    #expect(!WidgetAway.shouldShow(WidgetAwayState(id: "aw_e", state: .returned), moved: true, shownIds: []))
    #expect(String(decoding: WidgetCommands.awayAckBody(id: "aw_x"), as: UTF8.self) == #"{"id":"aw_x"}"#)
  }

  /// Czekający z Recent wchodzi do linii (MINIMAL-A §3.2; było: bursztyn przy szufladzie „Others”).
  @Test func bursztynOthers() throws {
    let s = try fixture()
    let b = WidgetLines.agentLines(model: WidgetModel(snapshot: s), interaction: WidgetInteraction(), follow: nil,
                                   r3: WidgetR3Context())
    #expect(b.candidates.map(\.id).contains("c:9a8b7c6d-0000-4000-8000-000000000009"))
    // Terminal.app na wierzch robi demon (`terminal-app.ts`: `activate` przy przełączeniu karty) — widget nie dubluje.
    #expect(AgentFocus.bundleToActivate(.focused(app: "terminal")) == nil)
  }


  @Test func leaseTylkoPrzyKarciePytania() {
    var s = snap()
    var q = row("ask", "needs", name: "Deck")
    q.question = WidgetAgentQuestion(text: "Which?", options: [WidgetQuestionOption(label: "A")], requestId: "r1")
    s.agents.append(q)
    s.mine?.visible.insert("ask", at: 0)
    let m = WidgetModel(snapshot: s)
    let open = WidgetInteraction(mode: .open("ask"))
    #expect(WidgetLease.wants(WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up, interaction: open)))
    // Lista po najechaniu ma pytanie jako kartę najpilniejszego: to też karta na ekranie.
    #expect(WidgetLease.wants(WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up)))
    #expect(!WidgetLease.wants(WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, interaction: open)))
    #expect(!WidgetLease.wants(WidgetViewState.make(model: WidgetModel(snapshot: snap()), reason: .hover,
                                                    flow: AlarmFlow(), link: .up)))
    var sch = WidgetLeaseSchedule()
    let steps: [(Bool, Int)] = [(false, 0), (true, 0), (true, 7_999), (true, 8_000), (false, 8_100), (false, 20_000)]
    let sent = steps.map { sch.shouldSend(ready: $0.0, nowMs: $0.1) }
    #expect(sent == [false, true, false, true, true, false])
    let id = WidgetLease.viewerId(random: 0xABC)
    #expect(id == "mo-widget-0000000000000abc" && WidgetLease.valid(id))
    let body = String(decoding: WidgetCommands.answerBody(agentId: "a", options: [0], requestId: "r", viewerId: id),
                      as: UTF8.self)
    #expect(body.contains(#""viewerId":"mo-widget-0000000000000abc""#))
  }

  @Test func odpowiedziTrasC1() {
    let p = WidgetCommands.focusModePath
    #expect(WidgetCommands.outcome(status: 200, body: Data(#"{"ok":true,"tabs":[],"replaced":null}"#.utf8), path: p) == .ok)
    #expect(WidgetCommands.outcome(status: 404, body: Data(#"{"ok":false,"error":"unknown-tab"}"#.utf8), path: p)
            == .refused("Tab is gone."))
    #expect(WidgetCommands.outcome(status: 404, body: Data(#"{"ok":false,"error":"no-tabs"}"#.utf8), path: p)
            == .refused("Tab is gone."))
    #expect(WidgetCommands.outcome(status: 404, body: Data(), path: p) == .unsupported)
    #expect(WidgetCommands.outcome(status: 409, body: Data(#"{"ok":false,"error":"no-terminal"}"#.utf8),
                                   path: WidgetCommands.interruptPath) == .refused("Not working anymore."))
    #expect(String(decoding: WidgetCommands.focusModeBody(tabId: "t_aaaaaaa2", on: true), as: UTF8.self)
            == #"{"on":true,"tabId":"t_aaaaaaa2"}"#)
  }

  /// MINIMAL-A §3.1: powody `line` (linia samoczynna, także odliczanie superagenta) i `open` (łaska).
  @Test func powodyRozwinieciaA() {
    var m = WidgetStateMachine()
    m.handle(.line(untilMs: 15_000), now: 1)
    #expect(m.reason == .line && m.nextDeadline == 15_000)
    m.tick(now: 15_000)
    #expect(m.reason == nil)
    m.handle(.line(untilMs: 9_000), now: 2)
    m.handle(.endLine, now: 3)
    #expect(m.reason == nil)
    m.handle(.open(true), now: 4)
    #expect(m.reason == .open && m.nextDeadline == 404)
    m.handle(.collapse, now: 5)
    #expect(m.reason == nil && !m.openActive)
  }
}
