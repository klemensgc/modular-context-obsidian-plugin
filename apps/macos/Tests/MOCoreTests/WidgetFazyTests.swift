// WidgetFazyTests (WIDGET-FAZY: przy skupieniu na workflowie postęp widać przez cały przebieg): lewe skrzydło widgetu przy workflowie liczy linię jak tarcza modułu (`wfFrac` w `core/.../dock-page.ts`
// gałęzi feat/focus-workflow-progres): domknięte fazy plus udział bieżącej, więc start następnej fazy linii nie cofa,
// a zatrzask w `WidgetWingPulse` trzyma ją w obrębie przebiegu. Koniec przebiegu z demona FOCUS-WF (`outcome`,
// `endedAt`): porażka = czerwona kropka, sukces = ptaszek; stary demon bez tych pól = jak dawniej.
import Foundation
import Testing
@testable import MOCore

private func ph(_ total: Int, _ done: Int, _ running: Int) -> WidgetWorkflowPhase {
  WidgetWorkflowPhase(total: total, done: done, running: running)
}

private func row(_ group: String = "working", workflow: WidgetWorkflow? = nil, elapsedMs: Double? = nil,
                 tasks: WidgetTasks? = nil, detail: String? = nil, lastActive: Double? = nil) -> WidgetAgent {
  WidgetAgent(id: "acc", name: "Coordinator", group: group, detailKind: detail, tasks: tasks, workflow: workflow,
              elapsedMs: elapsedMs, lastActive: lastActive, inPlugin: true)
}

private func model(_ rows: [WidgetAgent], now: Double = 1_000_000, alarms: [WidgetAlarm] = []) -> WidgetModel {
  var s = AgentsSnapshot(now: now, watched: ["acc"], alarms: alarms, agents: rows)
  s.glauka = true
  return WidgetModel(snapshot: s)
}

private func motif(_ m: WidgetModel, pulse: WidgetWingPulse = WidgetWingPulse()) -> WingMotif? {
  var f = AlarmFlow()
  f.update(alarms: m.alarms, fresh: [])
  return WidgetViewState.wingMotif(model: m, queue: m.alarms, flow: f, link: .up, pulse: pulse)
}

private func line(_ m: WingMotif?) -> WingProgress? {
  if case let .progress(p)? = m { return p }
  return nil
}

/// Migawka demona jako JSON (dekoder jak w aplikacji).
private func decoded(_ json: String) throws -> WidgetModel {
  WidgetModel(snapshot: try AgentsSnapshot.decode(Data(json.utf8)))
}

@Suite struct WidgetFazyTests {
  // MARK: linia monotoniczna

  @Test func startFazy3NieCofaLinii() throws {
    // Faza 2 kończy ostatniego pod-agenta, potem faza 3 startuje z czterema nowymi: pod-agenci razem 4/5 → 5/9
    // (linia by się cofnęła), fazy: (1 + 1/2)/3 → (2 + 0)/3.
    let przed = WidgetWorkflow(total: 5, done: 4, phases: [ph(3, 3, 0), ph(2, 1, 1), ph(0, 0, 0)], id: "wf_1")
    let po = WidgetWorkflow(total: 9, done: 5, phases: [ph(3, 3, 0), ph(2, 2, 0), ph(4, 0, 4)], id: "wf_1")
    #expect(po.agentFraction < przed.agentFraction)            // stary wzór cofał
    #expect(po.fraction > przed.fraction)
    var p = WidgetWingPulse()
    var shown: [Double] = []
    var labels: [String?] = []
    for wf in [przed, po] {
      let m = model([row(workflow: wf)])
      p.observe(m)
      let l = try #require(line(motif(m, pulse: p)))
      shown.append(l.fraction ?? -1)
      labels.append(l.label)
    }
    #expect(labels == ["2/3", "3/3"])
    #expect(abs(shown[0] - 0.5) < 1e-9 && abs(shown[1] - 2.0 / 3.0) < 1e-9)
    // Między fazami (nikt nie pracuje): domknięte fazy, bez udziału.
    let miedzy = WidgetWorkflow(total: 5, done: 5, phases: [ph(3, 3, 0), ph(2, 2, 0), ph(0, 0, 0)])
    #expect(abs(miedzy.fraction - 2.0 / 3.0) < 1e-9)
    // Bez faz z tytułem: pod-agenci razem, jak dawniej.
    #expect(WidgetWorkflow(total: 4, done: 1).fraction == 0.25)
  }

  @Test func fazaDobierajacaPodAgentowNieCofaLiniiWPrzebiegu() throws {
    // Faza 3 z jednym pod-agentem domyka się (3/4), potem dobiera drugiego (1/2 → wzór daje 2,5/4): zatrzask trzyma 3/4.
    let a = WidgetWorkflow(total: 6, done: 6, phases: [ph(3, 3, 0), ph(2, 2, 0), ph(1, 1, 0), ph(0, 0, 0)], id: "wf_1")
    let b = WidgetWorkflow(total: 7, done: 6, phases: [ph(3, 3, 0), ph(2, 2, 0), ph(2, 1, 1), ph(0, 0, 0)], id: "wf_1")
    #expect(b.fraction < a.fraction)
    var p = WidgetWingPulse()
    p.observe(model([row(workflow: a)]))
    let mb = model([row(workflow: b)])
    p.observe(mb)
    #expect(abs((line(motif(mb, pulse: p))?.fraction ?? -1) - 0.75) < 1e-9)
    #expect(p.workflowKey == "acc#wf_1" && abs(p.workflowPeak - 0.75) < 1e-9)
    // Nowy przebieg (inne `id`) zaczyna od własnego postępu.
    var c = b
    c.id = "wf_2"
    let mc = model([row(workflow: c)])
    p.observe(mc)
    #expect(abs((line(motif(mc, pulse: p))?.fraction ?? -1) - 2.5 / 4.0) < 1e-9)
    // Bez obserwowanego zatrzask znika.
    p.observe(WidgetModel(snapshot: AgentsSnapshot(now: 1, watched: [], agents: [row()])))
    #expect(p.workflowKey == nil && p.workflowPeak == 0)
    // Zatrzask innego przebiegu nie podnosi linii (domyślny puls = sam wzór).
    #expect(abs((line(motif(mb))?.fraction ?? -1) - 2.5 / 4.0) < 1e-9)
  }

  @Test func biegnacyWorkflowTrzymaLinieGdyTuraSesjiSkonczona() {
    // Sesja skończyła własną turę („Workflow started…”), przebieg biegnie w tle: linia, nie ptaszek (jak tarcza).
    let wf = WidgetWorkflow(total: 9, done: 4, phases: [ph(3, 3, 0), ph(4, 1, 2), ph(2, 0, 0)], id: "wf_1")
    let alarms = [WidgetAlarm(id: "acc", kind: "done", at: 900)]
    #expect(line(motif(model([row("done", workflow: wf)], alarms: alarms)))?.label == "2/3")
    #expect(line(motif(model([row("idle", workflow: wf)])))?.source == .workflow)
    // Pytanie agenta ma pierwszeństwo.
    #expect(motif(model([row("needs", workflow: wf, detail: "asked")])) == .waiting(hue: .amber, alarmKey: nil, sending: false))
  }

  // MARK: koniec przebiegu

  @Test func porazkaCzerwonaKropkaSukcesPtaszek() throws {
    func json(_ group: String, _ state: String, _ outcome: String) -> String {
      """
      {"now":1000000,"watched":["acc"],"alarms":[{"id":"acc","kind":"done","at":990000}],
       "agents":[{"id":"acc","name":"Coordinator","group":"\(group)","inPlugin":true,"workflows":[
        {"id":"wf_1","name":"deck","state":"\(state)","outcome":"\(outcome)","endedAt":985000,"updatedAt":985000,
         "total":9,"done":6,"phases":[{"title":"A","total":3,"done":3,"running":0},{"title":"B","total":4,"done":3,"running":0},
                                     {"title":"C","total":2,"done":0,"running":0}],"running":[]}]}]}
      """
    }
    let fail = try decoded(json("done", "stopped", "failed"))
    let w = try #require(fail.focus?.workflow)
    #expect(w.state == .stopped && w.outcome == .failed && w.endedAt == 985_000 && w.failed && !w.isRunning)
    #expect(motif(fail) == .waiting(hue: .red, alarmKey: "acc@990000", sending: false))
    #expect(motif(try decoded(json("idle", "stopped", "killed"))) == .waiting(hue: .red, alarmKey: "acc@990000", sending: false))
    #expect(motif(try decoded(json("done", "done", "completed"))) == .finished(alarmKey: "acc@990000", sending: false))
    // Okno „finishing” demona (wiersz jeszcze w Working, elapsedMs od startu przebiegu): koniec już na skrzydle.
    var fin = row("working", workflow: WidgetWorkflow(total: 9, done: 6, phases: [ph(3, 3, 0)], id: "wf_1", state: .stopped,
                                                       outcome: .failed, endedAt: 985_000), elapsedMs: 600_000)
    #expect(motif(model([fin])) == .waiting(hue: .red, alarmKey: nil, sending: false))
    // Tura agenta ponad minutę po końcu zostawia przebieg za sobą: zwykła linia pracującego.
    fin.elapsedMs = 1_000_000 - 985_000 - 61_000
    let later = model([fin])
    #expect(later.focus?.workflow == nil)
    #expect(line(motif(later)) == WingProgress(label: nil, fraction: nil, source: .none))
    // Tura podsumowania (sekundy po końcu) jeszcze do niego należy.
    fin.elapsedMs = 1_000_000 - 985_000 - 5_000
    #expect(motif(model([fin])) == .waiting(hue: .red, alarmKey: nil, sending: false))
  }

  @Test func staryDemonBezPolJakDzis() throws {
    // Stary demon: zakończone przebiegi bez `outcome`/`endedAt` (także „stopped”) są pomijane jak dawniej.
    let json = """
    {"now":1000000,"watched":["acc"],"alarms":[{"id":"acc","kind":"done","at":990000}],
     "agents":[{"id":"acc","name":"Coordinator","group":"done","inPlugin":true,"workflows":[
      {"id":"wf_1","state":"stopped","total":9,"done":6,"updatedAt":985000,"phases":[{"title":"A","total":3,"done":3,"running":0}]},
      {"id":"wf_0","state":"done","total":3,"done":3,"updatedAt":900000}]}]}
    """
    let m = try decoded(json)
    #expect(m.focus?.workflow == nil)
    #expect(motif(m) == .finished(alarmKey: "acc@990000", sending: false))
    // Biegnący przebieg starego demona (bez `id`): linia jak dawniej, liczba = faza.
    let run = try decoded("""
    {"now":1,"watched":["acc"],"agents":[{"id":"acc","group":"working","inPlugin":true,"workflows":[
      {"state":"running","total":5,"done":4,"phases":[{"title":"A","total":3,"done":3,"running":0},{"title":"B","total":2,"done":1,"running":1}]}]}]}
    """)
    let l = try #require(line(motif(run)))
    #expect(l.label == "2/2" && abs((l.fraction ?? -1) - 0.75) < 1e-9)
    #expect(run.focus?.workflow?.id == nil && run.focus?.workflow?.state == .running)
  }

  @Test func dekodowanieWyborPrzebiegu() throws {
    func pick(_ runs: String) throws -> WidgetWorkflow? {
      try AgentsSnapshot.decode(Data(#"{"agents":[{"id":"a","group":"idle","workflows":[\#(runs)]}]}"#.utf8)).agents[0].workflow
    }
    // Biegnący wygrywa z nowszym zakończonym, nawet gdy stoi dalej na liście.
    let r = try pick(#"{"id":"e","state":"done","outcome":"completed","endedAt":9,"total":2,"done":2},{"id":"r","state":"running","total":3,"done":1}"#)
    #expect(r?.id == "r" && r?.isRunning == true)
    // Bez biegnącego: najnowszy zakończony (endedAt, inaczej updatedAt).
    let e = try pick(#"{"id":"e1","state":"done","outcome":"completed","endedAt":5,"total":2,"done":2},{"id":"e2","state":"stopped","outcome":"killed","updatedAt":7,"total":2,"done":1}"#)
    #expect(e?.id == "e2" && e?.failed == true && e?.endedAt == nil)
    // Nieznany `outcome` albo `state`: pominięty.
    #expect(try pick(#"{"id":"x","state":"done","outcome":"weird","endedAt":5,"total":2,"done":2}"#) == nil)
    #expect(try pick(#"{"id":"x","state":"paused","total":2,"done":1}"#) == nil)
    // Ukończony nie jest porażką.
    #expect(try pick(#"{"id":"c","state":"done","outcome":"completed","endedAt":5,"total":2,"done":2}"#)?.failed == false)
  }
}
