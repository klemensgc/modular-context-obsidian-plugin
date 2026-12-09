// WidgetViewStateTests (WP-DESKTOP DT-6/DT-7/DT-13): stan widoku widgetu z modelu, maszyny i kolejki alarmów —
// zgodnie z makietami Notch: spoczynek = mini pierścień + kropki, zero tekstu;
// rozwinięty = tarcza, „kto czeka”, Glauka + mikrofon (+ „Open board” i pinezka po przypięciu); bez obserwowanego
// bez tarczy i bez pustego miejsca; rozszerzenie alarmu (✓ / ? / !) z głośnikiem albo „Show log”; wysokości
// treści równe makietom (wysokość skorupy minus pas 32 pt).
import Foundation
import Testing
@testable import MOCore

private func row(_ id: String, _ group: String, name: String? = nil, detail: String? = nil, question: String? = nil,
                 tasks: WidgetTasks? = nil, elapsed: Double? = nil) -> WidgetAgent {
  WidgetAgent(id: id, name: name ?? id, group: group, detailKind: detail,
              report: question.map { WidgetReport(question: $0) }, tasks: tasks, elapsedMs: elapsed)
}

/// Scena makiet: obserwowany „Accessibility tests” 3/5, dwóch pracujących, „Quarterly deck” pyta, jeden skończył.
private func scene(focusGroup: String = "working", alarms: [WidgetAlarm] = [], glauka: Bool? = nil) -> AgentsSnapshot {
  var s = AgentsSnapshot(now: 1_000, watched: ["acc"], alarms: alarms, agents: [
    row("acc", focusGroup, name: "Accessibility tests", detail: focusGroup == "needs" ? "decide" : nil,
        question: focusGroup == "needs" ? "Merge to master or open a PR?" : nil,
        tasks: WidgetTasks(done: 3, total: 5, current: "Editing dock-page.ts"), elapsed: 720_000),
    row("w1", "working"), row("w2", "working"),
    row("fd", "needs", name: "Quarterly deck", detail: "asked", question: "asks about slide 7"),
    row("d1", "done"),
  ])
  s.glauka = glauka
  s.alarmSound = true
  s.plannerAvailable = true
  return s
}

private func flow(_ m: WidgetModel, fresh: Bool = false) -> AlarmFlow {
  var f = AlarmFlow()
  f.update(alarms: m.alarms, fresh: fresh ? m.alarms : [])
  return f
}

@Suite struct WidgetViewStateTests {
  @Test func spoczynekKropkiIPierscien() {
    let m = WidgetModel(snapshot: scene())
    let s = WidgetViewState.make(model: m, reason: nil, flow: flow(m), link: .up)
    #expect(s.presentation == .resting && s.body == nil && s.bodyHeight == 0 && !s.pinned)
    // WIDGET2/ANIM: lewe skrzydło = motyw obserwowanego (+ alarmy), prawe bez tabów (stary plugin) = otwarci agenci:
    // czeka, pracuje, pracuje, skończył (bez agenta z tarczy). Szerokości osobno.
    #expect(s.left == [.motif(.progress(WingProgress(label: "3/5", fraction: 0.6, source: .tasks)))])
    #expect(s.right == [.dot(.amber), .dot(.cu), .dot(.cu), .dot(.green)])
    #expect(s.rightWing == CGFloat(49))                            // 4 kropki + 3 odstępy
    #expect(s.leftWing == CGFloat(20 + 6 + 28))                    // „3/5” + odstęp + linia
  }

  @Test func najechanieJakMakieta() throws {
    let m = WidgetModel(snapshot: scene())
    let s = WidgetViewState.make(model: m, reason: .hover, flow: flow(m), link: .up)
    let b = try #require(s.body)
    #expect(s.left.isEmpty)                                           // w rozwiniętym pasie bez motywu
    let h = try #require(b.head)
    #expect(h.name == "Accessibility tests" && h.status == "Editing dock-page.ts" && !h.label)
    #expect(h.mark == .progress(done: 3, total: 5) && h.fraction == 0.6 && h.hue == .cu && h.corner == "12 MIN")
    #expect(b.divider && b.waiting?.name == "Quarterly deck" && b.waiting?.text == "asks about slide 7")
    #expect(b.glauka?.text == "Accessibility tests running, 3 of 5." && b.trailing == WidgetTrailing(mic: true))
    #expect(s.bodyHeight == CGFloat(199 - 32))                                 // Notch-najechanie: skorupa 199 pt
  }

  @Test func przypietyPinezkaIOpenBoard() {
    let m = WidgetModel(snapshot: scene())
    let s = WidgetViewState.make(model: m, reason: .pinned, flow: flow(m), link: .up)
    #expect(s.pinned && s.body?.trailing == WidgetTrailing(openBoard: true, mic: true))
    #expect(s.bodyHeight == CGFloat(199 - 32))                                 // Notch-przypiety
  }

  @Test func bezObserwowanegoBezTarczyIPustegoMiejsca() throws {
    var snap = scene()
    snap.watched = []
    let m = WidgetModel(snapshot: snap)
    let s = WidgetViewState.make(model: m, reason: .hover, flow: flow(m), link: .up)
    let b = try #require(s.body)
    #expect(b.head == nil && !b.divider && b.question == nil)
    #expect(b.glauka?.text == "Quarterly deck needs you.")                     // krótko, z nazwą (WIDGET2)
    #expect(s.bodyHeight == CGFloat(126 - 32))                                 // Notch-bez-obserwowanego
    #expect(s.left.isEmpty && s.right == [.dot(.amber), .dot(.cu), .dot(.cu), .dot(.cu), .dot(.green)])
  }

  @Test func alarmGotowe() throws {
    let m = WidgetModel(snapshot: scene(focusGroup: "done",
                                        alarms: [WidgetAlarm(id: "acc", kind: "done", at: 900,
                                                             remark: WidgetRemark(tone: "ok", text: "Tests passed, 5 of 5."))]))
    var turns = WidgetTurnMemory()
    turns.observe(WidgetModel(snapshot: scene()))                    // tura trwała 12 min, zanim skończył
    let s = WidgetViewState.make(model: m, reason: .alarm, flow: flow(m, fresh: true), link: .up, turns: turns)
    let b = try #require(s.body)
    let h = try #require(b.head)
    #expect(b.kind == .alarm && h.mark == .check && h.hue == .green && h.fraction == 1 && h.status == "Done" && h.label)
    #expect(h.corner == "12 MIN" && !h.pulse)
    #expect(b.glauka?.text == "Tests passed, 5 of 5." && b.trailing == WidgetTrailing(speaker: true))
    #expect(b.waiting == nil && !b.divider)
    #expect(s.left.first == .alarm(key: "acc@900", hue: .green, sending: false))
    #expect(s.bodyHeight == CGFloat(142 - 32))                                 // Notch-alarm-gotowe
  }

  @Test func alarmPyta() throws {
    let m = WidgetModel(snapshot: scene(focusGroup: "needs", alarms: [WidgetAlarm(id: "acc", kind: "needs", at: 900)]))
    let s = WidgetViewState.make(model: m, reason: .alarm, flow: flow(m, fresh: true), link: .up)
    let b = try #require(s.body)
    let h = try #require(b.head)
    #expect(h.mark == .question && h.hue == .amber && h.pulse && h.status == "Needs you" && h.fraction == 0.6)
    #expect(b.question == WidgetQuestion(agentId: "acc", text: "Merge to master or open a PR?", alarmKey: "acc@900"))
    #expect(b.glauka?.text == "Accessibility tests needs you." && b.glauka?.source == .alarmTemplate)
    #expect(s.bodyHeight == CGFloat(178 - 32))                                 // Notch-alarm-pyta
  }

  @Test func porazkaShowLog() throws {
    let m = WidgetModel(snapshot: scene(focusGroup: "needs",
                                        alarms: [WidgetAlarm(id: "acc", kind: "needs", at: 900,
                                                             remark: WidgetRemark(tone: "fail", text: "Build failed — check the log."))]))
    let s = WidgetViewState.make(model: m, reason: .alarm, flow: flow(m, fresh: true), link: .up)
    let b = try #require(s.body)
    #expect(b.head?.mark == .exclamation && b.head?.hue == .red && b.head?.status == "Failed" && b.question == nil)
    #expect(b.glauka?.face == .failure && b.trailing.showLog?.agentId == "acc" && b.trailing.showLog?.alarmKey == "acc@900")
    #expect(!b.trailing.mic && !b.trailing.speaker)
    #expect(s.left.first == .alarm(key: "acc@900", hue: .red, sending: false))
    #expect(s.bodyHeight == CGFloat(142 - 32))                                 // Notch-porazka
  }

  @Test func kolejkaJedenZN() throws {
    let m = WidgetModel(snapshot: scene(focusGroup: "done", alarms: [
      WidgetAlarm(id: "acc", kind: "done", at: 900), WidgetAlarm(id: "fd", kind: "needs", at: 800),
    ]))
    var f = flow(m)
    var s = WidgetViewState.make(model: m, reason: .alarm, flow: f, link: .up)
    #expect(s.body?.head?.name == "Quarterly deck" && s.body?.head?.corner == "1 OF 2" && s.body?.head?.cornerCycles == true)
    f.next()
    s = WidgetViewState.make(model: m, reason: .alarm, flow: f, link: .up)
    #expect(s.body?.head?.name == "Accessibility tests" && s.body?.head?.corner == "2 OF 2")
    // Kropki alarmów (lewe skrzydło) zastępują zwykłe kropki tych agentów: „fd” nie ma drugiej bursztynowej kropki.
    #expect(s.left == [.alarm(key: "fd@800", hue: .amber, sending: false), .alarm(key: "acc@900", hue: .green, sending: false)])
    #expect(s.right == [.dot(.cu), .dot(.cu), .dot(.green)])
  }

  @Test func wysylanyAckWygaszonaKropka() {
    let m = WidgetModel(snapshot: scene(alarms: [WidgetAlarm(id: "acc", kind: "done", at: 900)]))
    var f = flow(m)
    _ = f.requestAck(key: "acc@900")
    let s = WidgetViewState.make(model: m, reason: nil, flow: f, link: .up)
    // Alarm „skończył” przy obserwowanym, który znów pracuje: motyw = linia, alarm zostaje osobną kropką.
    #expect(s.left == [.motif(.progress(WingProgress(label: "3/5", fraction: 0.6, source: .tasks))), .alarm(key: "acc@900", hue: .green, sending: true)])
    f.ackFinished(key: "acc@900", status: 200)
    let after = WidgetViewState.make(model: m, reason: nil, flow: f, link: .up)
    #expect(!after.left.contains { if case .alarm = $0 { return true } else { return false } })
  }

  @Test func overviewZAlarmemMowiKomentarz() {
    // Najechanie przy wiszącym alarmie: widok ogólny, a Glauka mówi komentarz najpilniejszego alarmu.
    let m = WidgetModel(snapshot: scene(alarms: [
      WidgetAlarm(id: "d1", kind: "done", at: 900, remark: WidgetRemark(tone: "ok", text: "Done, all green.")),
      WidgetAlarm(id: "fd", kind: "needs", at: 100, remark: WidgetRemark(tone: "urgent", text: "Slide 7 needs you.")),
    ]))
    let s = WidgetViewState.make(model: m, reason: .hover, flow: flow(m), link: .up)
    #expect(s.body?.kind == .overview && s.body?.glauka?.text == "Slide 7 needs you.")
  }

  @Test func demonNieDziala() throws {
    let m = WidgetModel(snapshot: scene(alarms: [WidgetAlarm(id: "acc", kind: "done", at: 900)]))
    let s = WidgetViewState.make(model: .empty, reason: .pinned, flow: flow(m), link: .down(failures: 2))
    let b = try #require(s.body)
    #expect(s.left.isEmpty && s.right.isEmpty && b.head == nil && b.waiting == nil)
    #expect(b.glauka?.text == RemarkModel.Template.down && b.trailing == WidgetTrailing(openBoard: true))
    // Alarm z wcześniejszej migawki nie rozwija treści alarmu bez demona.
    let a = WidgetViewState.make(model: .empty, reason: .alarm, flow: flow(m), link: .down(failures: 2))
    #expect(a.body?.kind == .overview)
  }

  @Test func nadmiarKropekBezPlusN() {
    // WIDGET2: bez „+N”. 10 skończonych, 5 z alarmem → lewe skrzydło 3 alarmy, prawe 5 z pozostałych 5.
    let rows = (0..<10).map { row("d\($0)", "done") }
    let alarms = (0..<5).map { WidgetAlarm(id: "d\($0)", kind: "done", at: Double($0)) }
    let m = WidgetModel(snapshot: AgentsSnapshot(now: 1, alarms: alarms, agents: rows))
    let s = WidgetViewState.make(model: m, reason: nil, flow: flow(m), link: .up)
    #expect(s.left.count == 1 + WidgetViewState.maxAlarmDots && s.left.first == .motif(.sleeping))
    #expect(s.right == Array(repeating: .dot(.green), count: WidgetModel.maxOpenDots))
  }

  @Test func zegarRogu() {
    #expect(WidgetClock.corner(ms: 20_000) == "<1 MIN")
    #expect(WidgetClock.corner(ms: 720_000) == "12 MIN")
    #expect(WidgetClock.corner(ms: 65 * 60_000) == "1 H 05")
    #expect(WidgetClock.corner(ms: -5) == "<1 MIN")
  }

  @Test func pamiecTuryZapominaObcych() {
    var t = WidgetTurnMemory()
    t.observe(WidgetModel(snapshot: scene()))
    #expect(t.elapsed("acc") == 720_000)
    t.observe(.empty)
    #expect(t.elapsed("acc") == nil)
  }

  @Test func wysokoscBezTarczyIBezGlauki() {
    #expect(WidgetLayout.bodyHeight(WidgetBody(kind: .overview)) == 0)
    let onlyMic = WidgetBody(kind: .overview, trailing: WidgetTrailing(mic: true))
    #expect(WidgetLayout.bodyHeight(onlyMic) == CGFloat(6 + 32 + 16))
  }
}

// MARK: - WIDGET2 (14.11): prawe skrzydło = taby pluginu, skrzydła poza wcięciem

private func tab(_ id: String, _ name: String, _ order: Int, _ state: WidgetTabState, open: Int = 1) -> WidgetTab {
  WidgetTab(id: id, name: name, order: order, state: state, open: open)
}

/// Ekran 16″ „więcej miejsca” (przykładowa rozdzielczość, wcięcie 918…1138 × 38) i 14″ (poglądowe, wcięcie 185 × 32).
private let ekran16 = NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38))
private let ekran14 = NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
  auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
  auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

@Suite struct WidgetSkrzydlaTests {
  @Test func tabyZamiastAgentow() throws {
    var snap = scene()
    snap.tabs = [tab("t3", "Deck", 2, .idle, open: 0), tab("t1", "Main", 0, .working), tab("t2", "Docs", 1, .needs)]
    let m = WidgetModel(snapshot: snap)
    let s = WidgetViewState.make(model: m, reason: nil, flow: flow(m), link: .up)
    #expect(s.right == [.tab(id: "t1", name: "Main", hue: .cu, dimmed: false),
                        .tab(id: "t2", name: "Docs", hue: .amber, dimmed: false),
                        .tab(id: "t3", name: "Deck", hue: .dim, dimmed: true)])
    #expect(s.left == [.motif(.progress(WingProgress(label: "3/5", fraction: 0.6, source: .tasks)))])
    #expect(s.rightWing == CGFloat(35))                            // 3 kropki + 2 odstępy
    // Po najechaniu: jedna linia nazw tabów nad tarczą (+16 pt i odstęp).
    let h = WidgetViewState.make(model: m, reason: .hover, flow: flow(m), link: .up)
    let b = try #require(h.body)
    #expect(b.tabs.map(\.name) == ["Main", "Docs", "Deck"] && b.tabs.last?.dimmed == true)
    #expect(h.bodyHeight == CGFloat(199 - 32) + WidgetLayout.tabsRow + WidgetLayout.gap)
  }

  @Test func kolorTabuWgStanu() {
    #expect(WidgetTabState.needs.hue == .amber && WidgetTabState.stuck.hue == .red && WidgetTabState.working.hue == .cu)
    #expect(WidgetTabState.done.hue == .green && WidgetTabState.idle.hue == .dim)
  }

  @Test func najwyzejSzescTabowBezPlusN() {
    var snap = scene()
    snap.tabs = (0..<9).map { tab("t\($0)", "T\($0)", 9 - $0, .done) }
    let m = WidgetModel(snapshot: snap)
    let s = WidgetViewState.make(model: m, reason: nil, flow: flow(m), link: .up)
    #expect(s.right.count == WidgetModel.maxTabDots)
    #expect(s.right.first == .tab(id: "t8", name: "T8", hue: .green, dimmed: false))   // order 1 pierwszy
    #expect(!s.right.contains { if case .dot = $0 { return true } else { return false } })
  }

  @Test func staryPluginTylkoOtwarciAgenci() {
    // Zamknięte terminale („Obsidian · closed terminal”) i stare tty (`inPlugin: false`, done/needs) liczyły się
    // jako kropki. Teraz kropka tylko dla żywego terminala hosta albo pracującego, bez bezczynnych, najwyżej 5.
    var rows: [WidgetAgent] = []
    rows.append(WidgetAgent(id: "p1", group: "working", inPlugin: true))
    rows.append(WidgetAgent(id: "p2", group: "needs", detailKind: "asked", inPlugin: true))
    rows.append(WidgetAgent(id: "p3", group: "done", inPlugin: true))
    rows.append(WidgetAgent(id: "p4", group: "idle", inPlugin: true))
    rows += (0..<12).map { WidgetAgent(id: "c\($0)", group: $0 % 2 == 0 ? "done" : "needs", inPlugin: false) }
    rows.append(WidgetAgent(id: "bg", group: "working", inPlugin: false))      // pracuje poza pluginem: liczy się
    rows.append(WidgetAgent(id: "zamk", group: "done", closed: true, inPlugin: false))
    let m = WidgetModel(snapshot: AgentsSnapshot(now: 1, agents: rows))
    #expect(m.tabs == nil)
    #expect(m.openDots.map(\.agentId) == ["p2", "p1", "bg", "p3"])
    let s = WidgetViewState.make(model: m, reason: nil, flow: flow(m), link: .up)
    #expect(s.right == [.dot(.amber), .dot(.cu), .dot(.cu), .dot(.green)])
  }

  @Test func szerokoscSkrzydlaZTresci() {
    #expect(WidgetBandLayout.width([]) == 0)
    #expect(WidgetBandLayout.width([.motif(.progress(WingProgress(label: nil, fraction: nil, source: .none)))]) == 28)
    #expect(WidgetBandLayout.width(Array(repeating: .dot(.cu), count: 6)) == CGFloat(77))
    #expect(WidgetBandLayout.width([.dot(.cu)], pinned: true) == CGFloat(34))       // kropka + odstęp + 6 + pinezka 14
    #expect(WidgetBandLayout.width([], pinned: true) == 20)
    #expect(WidgetBandLayout.width([.motif(.sleeping), .alarm(key: "a", hue: .green, sending: false)]) == CGFloat(27 + 7 + 7))  // twarz Glauki 27 pt
  }

  /// Żaden element skrzydła (motyw, kropka, pinezka) nie przecina wcięcia i stoi ≥ 10 pt od jego krawędzi; skrzydła
  /// liczone osobno (ANIM): w spoczynku każda strefa kończy się DOKŁADNIE 10 pt przed wcięciem. Dane 16″ (wcięcie
  /// 918…1138) i 14″, spoczynek i rozwinięcie, różne obsady pasa.
  @Test func zadenElementSkrzydlaNiePrzecinaWciecia() throws {
    let tabs6: [WidgetBandItem] = (0..<6).map { .tab(id: "\($0)", name: "", hue: .cu, dimmed: false) }
    let line: WidgetBandItem = .motif(.progress(WingProgress(label: "12/15", fraction: 0.8, source: .tasks)))
    let lineAlarms: [WidgetBandItem] = [line] + (0..<3).map { .alarm(key: "\($0)", hue: .green, sending: false) }
    let cases: [([WidgetBandItem], [WidgetBandItem], Bool)] = [
      ([], [], false), ([.motif(.sleeping)], [.dot(.cu)], false),
      (lineAlarms, tabs6, false), (lineAlarms, tabs6, true), ([], tabs6, true),
      ([.motif(.waiting(hue: .amber, alarmKey: "k", sending: false))], Array(tabs6.prefix(3)), false),
      ([.motif(.finished(alarmKey: nil, sending: false))], [], false),
    ]
    for screen in [ekran16, ekran14] {
      let g = try #require(NotchGeometry(screen: screen))
      if screen == ekran16 { #expect(g.notch.minX == 918 && g.notch.maxX == 1138) }
      for (left, right, pinned) in cases {
        let (lw, rw) = (WidgetBandLayout.width(left), WidgetBandLayout.width(right, pinned: pinned))
        let resting = g.restingShell(left: lw, right: rw)
        for shell in [resting, g.expandedShell(bodyHeight: 120, left: lw, right: rw)] {
          let z = g.wingZones(inShell: shell, left: lw, right: rw)
          let items = WidgetBandLayout.frames(left, in: z.left, leading: true)
            + WidgetBandLayout.frames(right, pinned: pinned, in: z.right, leading: false)
          #expect(items.count == left.count + right.count + (pinned ? 1 : 0))
          for f in items {
            #expect(!f.intersects(g.notch))
            #expect(f.maxX <= g.notch.minX - g.metrics.notchGap + 0.001 || f.minX >= g.notch.maxX + g.metrics.notchGap - 0.001)
            #expect(f.minX >= shell.minX + g.metrics.bandPadding - 0.001 && f.maxX <= shell.maxX - g.metrics.bandPadding + 0.001)
          }
          if shell == resting {
            #expect(abs(g.notch.minX - z.left.maxX - g.metrics.notchGap) < 0.001)
            #expect(abs(z.right.minX - g.notch.maxX - g.metrics.notchGap) < 0.001)
          }
        }
      }
    }
  }

  @Test func dekodowanieTabow() throws {
    let json = Data("""
    {"agents":[],"tabs":[{"id":"a","name":"Main","order":0,"state":"working","open":2},
     {"id":"b","name":"Docs","order":1,"state":"weird","open":-1},{"name":"bez id"},
     {"id":"c","name":"Deck","order":2,"state":"stuck","open":1}]}
    """.utf8)
    let s = try AgentsSnapshot.decode(json)
    #expect(s.tabs == [WidgetTab(id: "a", name: "Main", order: 0, state: .working, open: 2),
                       WidgetTab(id: "b", name: "Docs", order: 1, state: .idle, open: 0),
                       WidgetTab(id: "c", name: "Deck", order: 2, state: .stuck, open: 1)])
    #expect(try AgentsSnapshot.decode(Data(#"{"agents":[]}"#.utf8)).tabs == nil)     // stary plugin: brak pola
    #expect(try AgentsSnapshot.decode(Data(#"{"tabs":null}"#.utf8)).tabs == nil)
    #expect(try AgentsSnapshot.decode(Data(#"{"tabs":[]}"#.utf8)).tabs == [])        // nowy plugin bez tabów
    let row = try AgentsSnapshot.decode(Data(#"{"agents":[{"id":"p","group":"done","inPlugin":true}]}"#.utf8))
    #expect(row.agents.first?.inPlugin == true)
  }
}
