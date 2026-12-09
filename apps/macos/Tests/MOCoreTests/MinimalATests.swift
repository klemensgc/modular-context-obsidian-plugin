// MinimalATests (WP-MINIMAL-A §13, kierunek A „Jedna linia”): geometria (linia 26 pt, narzut 10 pt,
// sufit 240 pt z pasem, szerokość = krawędzie pasa, min. 400 pt, promień 14), model (sześć rang pilności, najpilniejsze
// 3, „More · N”, widok „More”, pinezka jako jedyna kontrolka, linie otwieralne, lease), czasy i maszyna (4 000 ms,
// wstrzymanie pod kursorem, priorytety i kolejka, łaska 400 ms), potwierdzenia bez OK (powrót, koniec workflowu),
// skany źródeł (bez OK/Open, bez usuniętych typów, fonty ≥ 12 pt, rozmiary Glauki) i stary demon.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

// MARK: - pomocnicze

/// 16″ „więcej miejsca” (wartości referencyjne): ekran 2056 × 1329, wcięcie 918…1138 (220 pt), pas 38.
private let mac16more = NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38))
/// 14″: pas 32.
private let mac14 = NotchScreenInfo(
  displayID: 2, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
  auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663, height: 32),
  auxiliaryTopRight: CGRect(x: 849, y: 950, width: 663, height: 32))

private let now: Double = 10_000_000

private func agent(_ id: String, _ group: String, last: Double = 60_000, question: WidgetAgentQuestion? = nil,
                   permission: WidgetPermission? = nil, project: String? = nil, failed: Bool = false) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id.capitalized, group: group, detailKind: failed ? "error" : nil,
                      elapsedMs: group == "working" ? 300_000 : nil, lastActive: now - last, inPlugin: true)
  a.question = question
  a.permission = permission
  if let p = project { a.project = WidgetProjectRef(id: p, label: p.capitalized) }
  return a
}

private func model(_ rows: [WidgetAgent], visible: [String]? = nil, others: [String] = [], unseen: [String]? = nil,
                   tidy: Bool = false, configure: (inout AgentsSnapshot) -> Void = { _ in }) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  var m = WidgetMine(visible: visible ?? rows.map(\.id).filter { !others.contains($0) }, others: others)
  if let u = unseen {
    m.unseen = u
    m.unseenKnown = true
  }
  m.tidy = tidy
  s.mine = m
  configure(&s)
  return WidgetModel(snapshot: s)
}

private func lines(_ m: WidgetModel, _ i: WidgetInteraction = WidgetInteraction(), r3: WidgetR3Context = WidgetR3Context.twoMacs,
                   follow: WidgetFollowState? = nil) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: i, link: .up, follow: follow, r3: r3, keepOpen: false)
}

private func working(_ n: Int, prefix: String = "w") -> [WidgetAgent] {
  (0..<n).map { agent("\(prefix)\($0)", "working", last: Double($0 + 1) * 1000) }
}

private let q3 = WidgetAgentQuestion(text: "Which test runner?", options: [
  WidgetQuestionOption(label: "Vitest"), WidgetQuestionOption(label: "Jest"), WidgetQuestionOption(label: "Node")])

// MARK: - geometria

@Suite("MINIMAL-A · geometria")
struct MinimalAGeometryTests {
  /// 1. Sufit listy 520 z pasem (najwyżej 80 % ekranu), prawa powierzchnia dalej mierzy 240; żadna budowa treści nie
  /// zwraca więcej niż `bodyMax`.
  @Test func sufitIBodyMax() {
    #expect(WidgetLineLayout.shellCeiling == 240 && WidgetLineLayout.listCeiling == 520)
    #expect(WidgetLineLayout.bodyMax(band: 38) == 482 && WidgetLineLayout.bodyMax(band: 32) == 488)
    #expect(WidgetLineLayout.ceiling(screenHeight: 600) == 480 && WidgetLineLayout.ceiling(screenHeight: 982) == 520)
    for band in [CGFloat(32), 38] {
      let max = WidgetLineLayout.bodyMax(band: band)
      for n in 1...40 {
        let m = model(working(n), others: [])
        var r3 = WidgetR3Context.twoMacs
        r3.bandHeight = band
        #expect(lines(m, r3: r3).height <= max)
        #expect(lines(m, WidgetInteraction(mode: .more), r3: r3).height <= max)
      }
      for o in 0...12 {
        for q in 1...2 {
          #expect(WidgetLineLayout.question(questionLines: q, options: o, bodyMax: max).height <= max)
        }
      }
      for c in 1...6 { #expect(min(max, WidgetLineLayout.permissionHeight(commandLines: c)) <= max) }
      let g = NotchGeometry(screen: band == 38 ? mac16more : mac14)!
      #expect(g.expandedShell(bodyHeight: 900, left: 50, right: 50).height == 520)
    }
  }

  /// 2. Narzut listy: bez wiersza tytułu (także przy dwóch Makach), dół 10 pt; ponad pięć wierszy „› Others · N” 34 pt.
  @Test func narzut() {
    #expect(WidgetLineLayout.listPadTop + WidgetLineLayout.listPadBottom == 10 && WidgetLineLayout.titleBlock == 25)
    for n in 1...12 {
      let b = lines(model(working(n)))
      let l = CGFloat(b.lines.count + (b.superLine == nil ? 0 : 1))
      #expect(b.title == nil)
      #expect(b.height - 34 * l == (n > 5 ? 44 : 10), "dół 10 pt, „Others” 34 pt")
    }
  }

  /// 3. Wiersz listy 34 pt; 1 / 3 / 5 wierszy → 44 / 112 / 180 pod pasem; 7 i 12 agentów → 5 wierszy i „Others”.
  @Test func linieIWysokosci() {
    #expect(WidgetLineLayout.row == 22 && WidgetLineLayout.listRow == 34)
    #expect(lines(model(working(1))).height == 44)
    #expect(lines(model(working(3))).height == 112)
    #expect(lines(model(working(5))).height == 180 && lines(model(working(5))).more == nil)
    let seven = model(working(7))
    #expect(lines(seven).height == 214 && lines(seven).lines.count == 5 && lines(seven).more?.count == 2)
    let twelve = model(working(12), others: [])
    #expect(lines(twelve).height == 214 && lines(twelve).more?.count == 7 && lines(twelve).title == nil)
    #expect(WidgetLineLayout.autoHeight == 32)
  }

  /// 4. Otwarte pytanie (karta w języku powierzchni): 1 wiersz pytania i 3 opcje → 131; 2 wiersze i 4 opcje → 165;
  /// 2 wiersze i 3 opcje → 148; 7 opcji → 202 i przewijają się tylko opcje.
  @Test func otwartePytanie() throws {
    let a = WidgetLineLayout.question(questionLines: 1, options: 3, bodyMax: 202)
    #expect(a.height == 131 && !a.optionsScroll && a.questionGap == 3 && a.padBottom == 10)
    let b = WidgetLineLayout.question(questionLines: 2, options: 4, bodyMax: 202)
    #expect(b.height == 165 && !b.optionsScroll && b.questionGap == 3 && b.padBottom == 10)
    #expect(WidgetLineLayout.question(questionLines: 2, options: 3, bodyMax: 202).height == 148)
    let c = WidgetLineLayout.question(questionLines: 2, options: 7, bodyMax: 202)
    #expect(c.height == 202 && c.optionsScroll)
    // Przez budowę treści (szacunek liczby linii pytania).
    let m = model([agent("docs", "needs", question: q3)])
    var i = WidgetInteraction(mode: .open("docs"))
    i.hoverRow = nil
    // Karta R2 przez budowę treści: jeden wiersz pytania, trzy kafle bez opisu; wysokość = karta z marginesami.
    let o = lines(m, i)
    let card = try #require(o.open?.card)
    #expect(o.mode == .open("docs") && card.questionLines == 1 && card.options.count == 3 && !card.questionMore)
    #expect(o.height == min(WidgetLineLayout.bodyMax(band: 38),
                            WidgetLineLayout.cardPadTop + card.card + WidgetLineLayout.cardPadBottom))
  }

  /// 5. Otwarta zgoda: 1 / 2 / 3 wiersze polecenia → 114 / 131 / 148 (dwa przyciski 28 pt i linia klawiszy).
  @Test func otwartaZgoda() {
    #expect([1, 2, 3].map { WidgetLineLayout.permissionHeight(commandLines: $0) } == [114, 131, 148])
    let m = model([agent("docs", "needs", permission: WidgetPermission(tool: "Bash", command: "npm run test"))])
    let o = lines(m, WidgetInteraction(mode: .open("docs")))
    #expect(o.open?.commandLines == 1 && o.open?.command?.fullyShown == true)
    #expect(o.height == WidgetLineLayout.cardPadTop + (o.open?.card.card ?? 0) + WidgetLineLayout.cardPadBottom)
  }

  /// 6. Szerokość: te same krawędzie co pas, najmniej 360, krótsza strona dostaje brakujące punkty pierwsza.
  @Test func szerokosc() throws {
    let g = try #require(NotchGeometry(screen: mac16more))
    func pair(_ l: CGFloat, _ r: CGFloat) -> (CGRect, CGRect) {
      (g.restingShell(left: l, right: r), g.expandedShell(bodyHeight: 88, left: l, right: r))
    }
    var (rest, exp) = pair(75, 49)
    #expect(rest.width == 400 && exp.width == 400 && exp.minX == rest.minX && exp.maxX == rest.maxX)
    (rest, exp) = pair(69, 49)
    #expect(rest.width == 394 && exp.width == 394 && exp.minX == rest.minX && exp.maxX == rest.maxX)
    (rest, exp) = pair(0, 0)
    #expect(exp.width == 360 && abs((g.notch.midX - exp.minX) - (exp.maxX - g.notch.midX)) < 0.001)
    (rest, exp) = pair(140, 120)
    #expect(rest.width > 360 && exp.width == rest.width && exp.minX == rest.minX && exp.maxX == rest.maxX)
    for l in stride(from: CGFloat(0), through: 200, by: 5) {
      for r in stride(from: CGFloat(0), through: 200, by: 5) {
        let (a, b) = pair(l, r)
        #expect(b.minX <= a.minX + 0.001 && b.maxX >= a.maxX - 0.001 && b.width >= 360 - 0.001)
      }
    }
  }

  /// 7. Pas: kotwice skrzydeł identyczne w spoczynku i po rozwinięciu; promień 14 w obu stanach.
  @Test func pasIPromien() throws {
    let g = try #require(NotchGeometry(screen: mac16more))
    let a = g.wingAnchors(left: 75, right: 49)
    #expect(a == g.wingAnchors(left: 75, right: 49))
    let z = g.wingZones(inShell: g.restingShell(left: 75, right: 49), left: 75, right: 49)
    #expect(z.left == a.left && z.right == a.right)
    #expect(g.metrics.restingRadius == 14 && g.metrics.expandedRadius == 14 && WidgetLineLayout.radius == 14)
  }
}

// MARK: - model

@Suite("MINIMAL-A · model")
struct MinimalAModelTests {
  /// 8. Kolejność pilności: sześć rang i remisy; śledzony nie przeskakuje czekającego.
  @Test func pilnosc() {
    let rows = [
      agent("idle", "idle", last: 10_000),
      agent("seen", "done", last: 5_000),
      agent("work2", "working", last: 3_000),
      agent("work1", "working", last: 4_000),
      agent("fresh", "done", last: 1_000),
      agent("older", "done", last: 2_000),
      agent("err", "needs", last: 7_000, failed: true),
      agent("ask2", "needs", last: 2_000, question: q3),
      agent("ask1", "needs", last: 9_000, question: q3),
    ]
    let m = model(rows, unseen: ["fresh", "older"]) { s in
      s.follow = WidgetFollowState(items: [WidgetFollowItem(key: "agent:work1", kind: .agent, id: "work1")])
    }
    var r3 = WidgetR3Context.twoMacs
    r3.follow = m.follow
    let built = WidgetLines.agentLines(model: m, interaction: WidgetInteraction(), follow: m.follow, r3: r3)
    // Kolejność listy: czekający na człowieka, pracujący, śledzeni wprost, reszta (w grupie kolejność pilności).
    #expect(built.candidates.map(\.id) == ["ask1", "ask2", "err", "work1", "work2", "fresh", "older", "seen", "idle"])
    #expect(built.candidates.map(\.rank) == [0, 0, 1, 3, 3, 2, 2, 4, 5])
    // Śledzony wprost, który nie pracuje, stoi zaraz za pracującymi.
    let fm = model(rows, unseen: ["fresh", "older"]) { s in
      s.follow = WidgetFollowState(items: [WidgetFollowItem(key: "agent:idle", kind: .agent, id: "idle")])
    }
    let fb = WidgetLines.agentLines(model: fm, interaction: WidgetInteraction(), follow: fm.follow, r3: r3)
    #expect(fb.candidates.map(\.id) == ["ask1", "ask2", "err", "work2", "work1", "idle", "fresh", "older", "seen"])
    // Demon bez `unseen`: każdy `done` bez wejścia = ranga 2; wejście w terminal = ranga 4.
    let old = model([agent("d", "done")])
    #expect(lines(old).lines.first?.rank == 2)
    var i = WidgetInteraction()
    i.enteredDone = [WidgetInteraction.doneKey(old.rows["d"]!)]
    #expect(lines(old, i).lines.first?.rank == 4)
  }

  /// 9. Najpilniejszych 5, `N`; z linią superagenta 4 linie agentów; czekający z Recent i spoza filtra wchodzi.
  @Test func najpilniejsze3() {
    let m = model(working(12) + [agent("r0", "idle"), agent("r1", "idle")], others: ["r0", "r1"])
    let b = lines(m)
    #expect(b.lines.count == 5 && b.more?.count == 9, "7 + Recent 2")
    var r3 = WidgetR3Context.twoMacs
    r3.superagent = SuperagentView(agents: [SuperagentAgent(id: "w0", name: "W0", state: .watching)])
    let s = lines(m, r3: r3)
    #expect(s.superLine != nil && s.lines.count == 4 && s.height == 4 * 34 + 26 + 34 + 10)
    // Czekający z Recent wchodzi do linii.
    let rec = model(working(5) + [agent("waits", "needs", question: q3)], others: ["waits"]) { s in
      s.mine?.othersWaiting = ["waits"]
    }
    #expect(lines(rec).lines.first?.id == "waits")
    // Spoza filtra z rangą 0–1 wchodzi do linii.
    let f = model([agent("a", "working", project: "p1"), agent("b", "needs", question: q3, project: "p2")]) { s in
      s.filter = WidgetFilterState(projectId: "p1", label: "P1", visible: ["a"])
    }
    var fr = WidgetR3Context.twoMacs
    fr.filterProject = "p1"
    #expect(lines(f, r3: fr).lines.map(\.id) == ["b", "a"])
  }

  /// 10. „More” wtedy i tylko wtedy, gdy `N > 0`; aktywny filtr, który chowa agentów, daje `N > 0`.
  @Test func moreTylkoGdyN() {
    for n in 1...7 {
      let b = lines(model(working(n)))
      #expect((b.more != nil) == (n > 5))
      if let more = b.more { #expect(more.count == n - 5 && more.others == "Others · \(n - 5)") }
    }
    let f = model([agent("a", "working", project: "p1"), agent("b", "working", project: "p2")]) { s in
      s.filter = WidgetFilterState(projectId: "p1", label: "P1", visible: ["a"])
    }
    var r3 = WidgetR3Context.twoMacs
    r3.filterProject = "p1"
    let b = lines(f, r3: r3)
    #expect(b.lines.map(\.id) == ["a"] && b.more?.count == 1 && b.more?.filter == "P1")
    // Brak agentów: „No agents yet.” (32 pt); sami agenci w Recent: sam wiersz „Others · 1” (44 pt). Nigdy tytułu.
    let empty = lines(model([]))
    #expect(empty.lines.first?.sentence == WidgetLines.noAgents && empty.height == 32 && empty.title == nil)
    let recentOnly = lines(model([agent("r", "idle")], others: ["r"]))
    #expect(recentOnly.lines.isEmpty && recentOnly.more?.count == 1 && recentOnly.height == 44 && recentOnly.title == nil)
  }

  /// 11. Widok „More”: widoczni wg pilności, „Recent · n”, „Clear finished” tylko przy `tidyable > 0`, bez chipów < 2 projektów.
  @Test func widokMore() {
    let rows = [agent("w", "working"), agent("q", "needs", question: q3), agent("old", "idle")]
    var m = model(rows, others: ["old"], tidy: true) { s in s.mine?.tidyable = 2 }
    var b = lines(m, WidgetInteraction(mode: .more))
    #expect(b.mode == .more)
    #expect(b.moreView?.rows.map(\.id) == ["q", "w"] && b.moreView?.recent.map(\.id) == ["old"])
    #expect(b.moreView?.recentTitle == "recent" && b.moreView?.tidyable == 2 && b.moreView?.chips == nil)
    let expected: CGFloat = 0 + 25 + 68 + 25 + 34 + 10
    #expect(b.title?.name == WidgetListTitle.allAgents, "widok wszystkich bez „this Mac”, także przy dwóch Makach")
    #expect(b.height == expected)
    m = model(rows, others: ["old"])
    b = lines(m, WidgetInteraction(mode: .more))
    #expect(b.moreView?.tidyable == 0)
    // Dwa projekty: chipy, przepełnienie „+N”, chip 22 pt.
    let p = model([agent("a", "working", project: "p1"), agent("b", "working", project: "p2")])
    #expect(lines(p, WidgetInteraction(mode: .more)).moreView?.chips?.chips.count == 2)
    #expect(WidgetChips.height == 22 && WidgetChips.overflowTitle(3) == "+3")
    // Lista sięga sufitu: przewija się.
    let big = lines(model(working(10)), WidgetInteraction(mode: .more))
    let huge = lines(model(working(40)), WidgetInteraction(mode: .more))
    #expect(big.moreView?.scrolls == false && huge.height == 482 && huge.moreView?.scrolls == true)
  }

  /// 12. Pod kursorem tylko pinezka Follow — w każdym stanie i przy każdym demonie.
  @Test func tylkoPinezka() {
    let rows = [agent("q", "needs", question: q3), agent("p", "needs", permission: WidgetPermission(tool: "Bash", command: "ls")),
                agent("wait", "needs"), agent("err", "needs", failed: true), agent("work", "working"),
                agent("done", "done"), agent("idle", "idle")]
    for withFollow in [false, true] {
      let m = model(rows) { s in if withFollow { s.follow = WidgetFollowState() } }
      let all = WidgetLines.agentLines(model: m, interaction: WidgetInteraction(), follow: m.follow, r3: WidgetR3Context.twoMacs)
      #expect(all.byId.count == rows.count)
      for l in all.byId.values { #expect(l.hoverControls == [.follow]) }
    }
  }

  /// 13. Linia otwieralna: pytanie i zgoda tak, pytanie wieloczęściowe też (karta pokazuje pierwsze pytanie z licznikiem,
  /// odpowiedź w terminalu); plan, błąd, pracujący nie.
  @Test func otwieralne() {
    let multi = WidgetAgentQuestion(text: "Two things", options: [WidgetQuestionOption(label: "A")], steps: 2)
    let rows = [agent("q", "needs", question: q3), agent("p", "needs", permission: WidgetPermission(tool: "Bash", command: "ls")),
                agent("multi", "needs", question: multi), agent("plan", "needs"), agent("err", "needs", failed: true),
                agent("work", "working")]
    let all = WidgetLines.agentLines(model: model(rows), interaction: WidgetInteraction(), follow: nil, r3: WidgetR3Context.twoMacs)
    #expect(all.byId["q"]?.opens == true && all.byId["p"]?.opens == true && all.byId["multi"]?.opens == true)
    for id in ["plan", "err", "work"] { #expect(all.byId[id]?.opens == false, "\(id)") }
    #expect(all.byId["p"]?.sentence == "Allow Bash: ls" && all.byId["p"]?.command == nil)
  }

  /// 14. Lease: tylko rozłożona linia z pytaniem albo zgodą.
  @Test func lease() {
    let m = model([agent("q", "needs", question: q3), agent("w", "working")])
    func state(_ i: WidgetInteraction, reason: WidgetExpandReason?) -> WidgetViewState {
      WidgetViewState.make(model: m, reason: reason, flow: AlarmFlow(), link: .up, interaction: i)
    }
    #expect(WidgetLease.wants(state(WidgetInteraction(mode: .open("q")), reason: .hover)))
    // PYTANIE-OD-RAZU (przegląd 2): rozłożona SAMA i niezauważona (kursor nie wszedł, brak akcji) — bez lease.
    #expect(!WidgetLease.wants(state(WidgetInteraction(mode: .open("q")), reason: .hover), autoOpenUnseen: true))
    // Lista z pytaniem jako kartą najpilniejszego trzyma lease; lista z samymi pracującymi nie.
    #expect(WidgetLease.wants(state(WidgetInteraction(mode: .lines), reason: .hover)))
    #expect(!WidgetLease.wants(state(WidgetInteraction(mode: .more), reason: .pinned)))
    let working = model([agent("w", "working")])
    for i in [WidgetInteraction(mode: .lines), WidgetInteraction(mode: .open("w"))] {
      #expect(!WidgetLease.wants(WidgetViewState.make(model: working, reason: .hover, flow: AlarmFlow(), link: .up, interaction: i)),
              "pracujący się nie rozkłada i nie stoi jako karta")
    }
    #expect(!WidgetLease.wants(state(WidgetInteraction(mode: .open("q")), reason: nil)))
    var r3 = WidgetR3Context.twoMacs
    r3.autoLine = .alarm(agentId: "q")
    let auto = WidgetViewState.make(model: m, reason: .line, flow: AlarmFlow(), link: .up,
                                    interaction: WidgetInteraction(mode: .auto), r3: r3)
    #expect(auto.body?.lines?.mode == .auto && !WidgetLease.wants(auto), "sama linia samoczynna nie trzyma lease")
  }
}

// MARK: - czasy i maszyna

@Suite("MINIMAL-A · czasy i maszyna")
struct MinimalATimingTests {
  /// 15. Jedna liczba dla wszystkiego, co samo znika: 4 000 ms; łaska 400; sowa 4 000 / 2 000.
  @Test func czasy() {
    #expect(WidgetLineTiming.autoMs == 4_000 && WidgetLineTiming.openGraceMs == 400)
    for k in [WidgetAutoKind.alarm(agentId: "a"), .end(endId: "e", rowId: "a"), .back(awayId: "b"),
              .note(text: "Answer sent", agentId: "a"), .superNote(text: "x")] {
      #expect(k.deadline(shownAt: 100) == 4_100)
    }
    #expect(WidgetAutoKind.countdown(decisionId: "d", untilMs: 15_000).deadline(shownAt: 0) == 15_000)
    #expect(GlaukaPetTiming.outMs == 4_000 && GlaukaPetTiming.peekMs == 2_000)
    #expect(WidgetWorkflowEnds.autoSeenMs == 600_000)
  }

  /// 16. Linia gaśnie po 4 000 ms; pod kursorem nie; po zjechaniu po terminie w tym samym zdarzeniu; przed — w terminie.
  @Test func liniaIKursor() {
    var m = WidgetStateMachine()
    m.handle(.line(untilMs: 4_000), now: 0)
    #expect(m.reason == .line && m.nextDeadline == 4_000)
    #expect(m.tick(now: 4_000) && m.presentation == .resting)

    m = WidgetStateMachine()
    m.handle(.line(untilMs: 4_000), now: 0)
    m.handle(.mouseEntered, now: 1_000)
    #expect(m.nextDeadline == nil, "pod kursorem linia nie gaśnie")
    m.tick(now: 9_000)
    #expect(m.lineActive && m.presentation == .expanded)
    m.handle(.mouseExited, now: 9_000)
    #expect(!m.lineActive && m.presentation == .resting, "po terminie gaśnie w tym samym zdarzeniu")

    m = WidgetStateMachine()
    m.handle(.line(untilMs: 4_000), now: 0)
    m.handle(.mouseEntered, now: 1_000)
    m.handle(.mouseExited, now: 2_000)
    #expect(m.lineActive && m.reason == .line && m.nextDeadline == 4_000, "przed terminem dotrzymuje terminu")
    m.tick(now: 3_999)
    #expect(m.lineActive)
    m.tick(now: 4_000)
    #expect(!m.lineActive)
  }

  /// 17. Priorytety i kolejka: odliczanie zastępuje alarm; alarm zastępuje powrót; kolejka ≤ 2.
  @Test func priorytety() {
    var q = WidgetAutoLines()
    #expect(q.offer(.alarm(agentId: "a"), now: 0, expanded: false).show == .alarm(agentId: "a"))
    #expect(q.offer(.countdown(decisionId: "d", untilMs: 9_000), now: 100, expanded: false).show
            == .countdown(decisionId: "d", untilMs: 9_000))
    #expect(q.offer(.alarm(agentId: "b"), now: 200, expanded: false).show == nil, "niższy czeka")

    var r = WidgetAutoLines()
    _ = r.offer(.back(awayId: "x"), now: 0, expanded: false)
    #expect(r.offer(.alarm(agentId: "a"), now: 2_000, expanded: false).show == .alarm(agentId: "a"))

    var p = WidgetAutoLines()
    _ = p.offer(.countdown(decisionId: "d", untilMs: 9_000), now: 0, expanded: false)
    _ = p.offer(.note(text: "n1", agentId: nil), now: 1, expanded: false)
    _ = p.offer(.end(endId: "e", rowId: "r"), now: 2, expanded: false)
    _ = p.offer(.alarm(agentId: "a"), now: 3, expanded: false)
    #expect(p.pending.count == 2 && p.pending.contains(.alarm(agentId: "a")) && p.pending.contains(.end(endId: "e", rowId: "r")),
            "nadmiar wypada od najniższego priorytetu")
    #expect(p.ended(now: 9_000).next == .alarm(agentId: "a"), "następna = najwyższy priorytet")
  }

  /// 18. Rozwinięta skorupa (najechanie, „Keep open”, otwarta linia) → brak linii samoczynnej.
  @Test func rozwinietaBezLinii() {
    var q = WidgetAutoLines()
    #expect(q.offer(.alarm(agentId: "a"), now: 0, expanded: true).show == nil && q.current == nil)
    let m = model([agent("a", "needs", question: q3)])
    for reason in [WidgetExpandReason.hover, .pinned, .open] {
      for mode in [WidgetLinesBody.Mode.lines, .more, .open("a")] {
        let s = WidgetViewState.make(model: m, reason: reason, flow: AlarmFlow(), link: .up,
                                     interaction: WidgetInteraction(mode: mode))
        #expect(s.body?.lines?.mode != .auto)
      }
    }
  }

  /// 19. Łaska: zjechanie z otwartej linii zwija po 400 ms; powrót w 399 ms anuluje.
  @Test func laska() {
    var m = WidgetStateMachine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.open(true), now: 10)
    m.handle(.mouseExited, now: 100)
    #expect(m.reason == .open && m.nextDeadline == 500)
    m.handle(.mouseEntered, now: 499)
    #expect(m.reason == .hover && m.openActive)
    m.tick(now: 600)
    #expect(m.presentation == .expanded)
    m.handle(.mouseExited, now: 1_000)
    m.tick(now: 1_399)
    #expect(m.reason == .open)
    m.tick(now: 1_400)
    #expect(m.presentation == .resting && !m.openActive)
    // Rozmowa z Glauką: najechanie nie rozwija.
    var b = WidgetStateMachine()
    _ = b.blockHover(true, now: 0)
    b.handle(.mouseEntered, now: 1)
    #expect(b.presentation == .resting)
  }
}

// MARK: - potwierdzenia bez OK

@Suite("MINIMAL-A · potwierdzenia")
struct MinimalAConfirmTests {
  /// 20. Powrót: przed 1 000 ms bez kursora nic (wraca raz); po 4 000 ms, kursorze, kliku — tak; przy rozwiniętej od
  /// razu; dokładnie raz na `id`.
  @Test func powrot() {
    var q = WidgetAutoLines()
    _ = q.offer(.back(awayId: "a1"), now: 0, expanded: false)
    #expect(q.offer(.alarm(agentId: "x"), now: 500, expanded: false).effects.isEmpty, "niewidziana: bez potwierdzenia")
    #expect(q.pending == [.back(awayId: "a1")], "wraca do kolejki raz")
    let r = q.ended(now: 4_500)
    #expect(r.next == .back(awayId: "a1") && r.effects.isEmpty)
    #expect(q.ended(now: 8_500).effects == [.awayAck("a1")], "po 4 000 ms widziana")
    #expect(q.offer(.back(awayId: "a1"), now: 9_000, expanded: false).show == nil, "raz na id")

    var c = WidgetAutoLines()
    _ = c.offer(.back(awayId: "a2"), now: 0, expanded: false)
    c.cursor(true)
    c.cursor(false)
    #expect(c.offer(.alarm(agentId: "x"), now: 200, expanded: false).effects == [.awayAck("a2")], "kursor = widziana")

    var k = WidgetAutoLines()
    _ = k.offer(.back(awayId: "a3"), now: 0, expanded: false)
    #expect(k.clicked(now: 100) == [.awayAck("a3")])

    var e = WidgetAutoLines()
    #expect(e.offer(.back(awayId: "a4"), now: 0, expanded: true).effects == [.awayAck("a4")])
    #expect(e.offer(.back(awayId: "a4"), now: 1, expanded: true).effects.isEmpty)

    var twice = WidgetAutoLines()
    _ = twice.offer(.back(awayId: "a5"), now: 0, expanded: false)
    _ = twice.offer(.countdown(decisionId: "d", untilMs: 99), now: 10, expanded: false)
    _ = twice.ended(now: 99)
    _ = twice.offer(.countdown(decisionId: "d2", untilMs: 200), now: 120, expanded: false)
    #expect(!twice.pending.contains(.back(awayId: "a5")), "drugi raz niewidziana już nie wraca")
  }

  /// 21. Koniec workflowu: upływ linii nic; sukces po 600 000 ms `ok` raz; porażka nigdy; klik = terminal (`open`).
  @Test func koniecWorkflowu() {
    var q = WidgetAutoLines()
    _ = q.offer(.end(endId: "e", rowId: "r"), now: 0, expanded: false)
    #expect(q.ended(now: 4_000).effects.isEmpty)
    let ok = WidgetWorkflowEnd(id: "ok", rowId: "r", outcome: .completed, endedAt: 1_000)
    let bad = WidgetWorkflowEnd(id: "bad", rowId: "r", outcome: .failed, endedAt: 1_000)
    #expect(WidgetWorkflowEnds.autoSeen([ok, bad], daemonNow: 600_999, sent: []).isEmpty)
    #expect(WidgetWorkflowEnds.autoSeen([ok, bad], daemonNow: 601_000, sent: []) == ["ok"])
    #expect(WidgetWorkflowEnds.autoSeen([ok, bad], daemonNow: 99_000_000, sent: ["ok"]).isEmpty, "raz")
    var seen = ok
    seen.seenAt = 2
    #expect(WidgetWorkflowEnds.autoSeen([seen], daemonNow: 99_000_000, sent: []).isEmpty)
    let line = WidgetLines.endLine(ok, timeZone: TimeZone(identifier: "UTC")!)
    #expect(line.action == .terminal("r") && line.sentence.hasPrefix("Finished 00:00"))
    let failed = WidgetLines.endLine(WidgetWorkflowEnd(id: "f", rowId: "r", outcome: .failed, endedAt: 0, phasesDone: 2,
                                                       phasesTotal: 4, agentsDone: 6, agentsTotal: 9),
                                     timeZone: TimeZone(identifier: "UTC")!)
    #expect(failed.sentence == "Failed 00:00 · 2/4 phases · 6/9 agents" && failed.hue == .red)
  }
}

// MARK: - źródła

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources")

private func swiftFiles(_ sub: String) -> [URL] {
  FileManager.default.enumerator(at: sources.appendingPathComponent(sub), includingPropertiesForKeys: nil)?
    .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
}

@Suite("MINIMAL-A · źródła")
struct MinimalASourceTests {
  /// 22. Brak OK i Open w widgecie.
  @Test func bezOK() throws {
    let files = swiftFiles("moduleONE/Widget")
    #expect(files.count > 20)
    for f in files where !["ExpandedView.swift"]
      .contains(f.lastPathComponent) {
      let t = try String(contentsOf: f, encoding: .utf8)
      #expect(!t.contains("Button(\"OK\")") && !t.contains("\"OK\"") && !t.contains("Button(\"Open\")"),
              "\(f.lastPathComponent)")
    }
  }

  /// 23. Usunięte typy nie wracają.
  @Test func usunieteTypy() throws {
    let banned = ["RowToggle", "DismissRowButton", "KeepOpenButton", "AutoToggleView", "WorkflowEndCard",
                  "ReturnCardView", "SuperagentLogView", "AgentCardView", "OptionRowView", "CardMicButton", "LockGlyph",
                  "BellGlyph", "CrossGlyph", "WidgetListBody", "WidgetTopCard", "SuperagentRowLayout",
                  "WidgetVoicePanel", "GlaukaBubble", "GlaukaBubblePanel", "UndoToast", "ConfirmCardView"]
    for f in swiftFiles("") {
      let t = try String(contentsOf: f, encoding: .utf8)
      for b in banned { #expect(t.range(of: "\\b\(b)\\b", options: .regularExpression) == nil, "\(f.lastPathComponent): \(b)") }
    }
  }

  /// 24. Żaden krój poniżej 12 pt w widgecie (wyjątek: `bandMono`); `minSize == 12`.
  @Test func fontyOd12() throws {
    let re = try NSRegularExpression(pattern: #"WidgetUI\.(sans|mono)\((\d+(?:\.\d+)?)"#)
    for f in swiftFiles("moduleONE/Widget") {
      let t = try String(contentsOf: f, encoding: .utf8)
      let ns = t as NSString
      for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
        let size = Double(ns.substring(with: m.range(at: 2))) ?? 0
        #expect(size >= 12, "\(f.lastPathComponent): \(ns.substring(with: m.range))")
      }
    }
    let ui = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/WidgetTokens+UI.swift"), encoding: .utf8)
    #expect(ui.contains("static let minSize: CGFloat = 12"))
  }

  /// 25. Glauka: postać 52 × 56 (runda 3), kapsuła 76 × 36 (dwa pola 38), pole 304 × 38 z narożnikiem 14 (runda 3), pigułka
  /// najechania: segment 28 + wnętrze 4, dymek 348; strefy najechania nie ma.
  @Test func glaukaRozmiary() throws {
    let view = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/GlaukaPetView.swift"), encoding: .utf8)
    #expect(view.contains("static let owl = CGSize(width: 52, height: 56)"))
    let cap = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/GlaukaCapsuleView.swift"), encoding: .utf8)
    #expect(cap.contains("static let height: CGFloat = 36") && cap.contains("static let button: CGFloat = 38")
            && cap.contains("static let fieldWidth: CGFloat = 304") && cap.contains("static let fieldHeight: CGFloat = 38")
            && cap.contains("static let fieldCorner: CGFloat = 14") && cap.contains("2 * button"))
    #expect(view.contains("static let segmentHeight: CGFloat = 28") && view.contains("static let inset: CGFloat = 4")
            && view.contains("static let bubbleWidth: CGFloat = 348"))
    for name in ["GlaukaPetPanel.swift", "GlaukaPetController.swift"] {
      let t = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/\(name)"), encoding: .utf8)
      #expect(!t.contains("zone") && !t.contains("inZone"), "\(name)")
    }
  }
}

// MARK: - stary demon

@Suite("MINIMAL-A · stary demon")
struct MinimalAOldDaemonTests {
  /// 26. Wzorzec R3 bez `follow` buduje linie bez awarii; migawka bez `mine` = treść sprzed R2, ≤ `bodyMax`.
  @Test func staryDemon() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/api-r3-c1.json")
    let s = try AgentsSnapshot.decode(Data(contentsOf: url))
    let m = WidgetModel(snapshot: s)
    #expect(s.follow == nil && m.isMine)
    for mode in [WidgetLinesBody.Mode.lines, .more, .auto] {
      let v = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up,
                                   interaction: WidgetInteraction(mode: mode), r3: WidgetR3Context(focus: m.focusMode))
      #expect(v.body?.kind == .lines && v.bodyHeight <= 482 && v.bodyHeight >= 32)
    }
    let old = WidgetModel(snapshot: AgentsSnapshot(now: 1, agents: [WidgetAgent(id: "a", group: "working")]))
    let v = WidgetViewState.make(model: old, reason: .hover, flow: AlarmFlow(), link: .up)
    #expect(v.body?.kind == .overview && v.body?.lines == nil)
    let g = try #require(NotchGeometry(screen: mac16more))
    #expect(g.expandedShell(bodyHeight: v.bodyHeight + 900, left: 0, right: 0).height <= WidgetLineLayout.listCeiling)
  }
}

// MARK: - szerokości, znacznik „+N” i linie

@Suite("MINIMAL-A · runda poprawek")
struct MinimalAPoprawkiTests {
  private func superView(_ agents: [SuperagentAgent]) -> WidgetR3Context {
    var r3 = WidgetR3Context.twoMacs
    r3.superagent = SuperagentView(agents: agents)
    return r3
  }

  /// Must 2: linia superagenta + 5 agentów → piąty agent jako linia zamiast „Others · 1”.
  @Test func superagentBezMoreJeden() {
    let r3 = superView([SuperagentAgent(id: "w0", name: "W0", state: .watching)])
    let b3 = lines(model(working(5)), r3: r3)
    #expect(b3.superLine != nil && b3.lines.count == 5 && b3.more == nil)
    #expect(b3.height == 206, "5 × 34 + superagent 26 + 10")
    // Dwóch niepokazanych: zostaje „Others · 2” i 4 linie agentów (≤ 5 linii razem z superagentem).
    let b4 = lines(model(working(6)), r3: r3)
    #expect(b4.lines.count == 4 && b4.more?.count == 2 && b4.height == 4 * 34 + 26 + 34 + 10)
    // Bez superagenta: 6 agentów = 5 linii + „Others · 1”.
    let plain = lines(model(working(6)))
    #expect(plain.lines.count == 5 && plain.more?.count == 1)
    // Jedyny niepokazany jest tylko w Recent (nie czeka): „More · 1” zostaje — Recent żyje w widoku „More”.
    let rec = lines(model(working(2) + [agent("r0", "idle")], others: ["r0"]), r3: r3)
    #expect(rec.lines.count == 2 && rec.more?.count == 1)
    // Aktywny filtr: „More” zostaje (powrót do „All” o jeden klik).
    let f = model([agent("a", "working", project: "p1"), agent("b", "working", project: "p1"),
                   agent("c", "working", project: "p2")]) { s in
      s.filter = WidgetFilterState(projectId: "p1", label: "P1", visible: ["a", "b"])
    }
    var fr = r3
    fr.filterProject = "p1"
    let fb = lines(f, r3: fr)
    #expect(fb.more != nil && fb.lines.count == 2)
    #expect(38 + fb.height <= WidgetLineLayout.shellCeiling)
  }

  /// Must 1: w odliczaniu notka superagenta nie zastępuje promptu (nie czyta się jak „Deck ← notka”).
  @Test func odliczanieNiesiePrompt() {
    let cd = SuperagentAgent(id: "w0", name: "Deck", state: .countdown,
                             pending: SuperagentPending(decisionId: "d1", text: "Run the API tests", createdAt: 1,
                                                        fireAt: 15_001))
    var r3 = superView([cd])
    r3.superNote = "Paused auto for Migration: it wants to run git push"
    let b = lines(model(working(2)), r3: r3)
    #expect(b.superLine?.state.fireAt == 15_001 && b.superLine?.note == nil)
    // Linia samoczynna odliczania: ta sama reguła.
    let i = WidgetInteraction(mode: .auto)
    var ra = r3
    ra.autoLine = .countdown(decisionId: "d1", untilMs: 15_000)
    #expect(lines(model(working(2)), i, r3: ra).superLine?.note == nil)
    // Poza odliczaniem notka działa jak dotąd (spokojny stan).
    var calm = superView([SuperagentAgent(id: "w0", name: "Deck", state: .watching)])
    calm.superNote = "Deck reached its goal"
    #expect(lines(model(working(2)), r3: calm).superLine?.note == "Deck reached its goal")
    #expect(SuperagentLine(state: .prepared(agentId: "a", name: "Deck", text: "t", why: "", decisionId: "d"),
                           note: "n").note == "n")
  }

  /// Minor: przy rozłożonej linii zdarzenie czeka w kolejce (bez `away/ack`), po zwinięciu pokazuje się (`resume`).
  @Test func kolejkaPrzyRozlozonejLinii() {
    var q = WidgetAutoLines()
    let r = q.offer(.back(awayId: "aw"), now: 0, expanded: true, listShown: false)
    #expect(r.show == nil && r.effects.isEmpty && q.pending == [.back(awayId: "aw")], "powrót bez obejrzenia nie jest potwierdzany")
    #expect(q.offer(.alarm(agentId: "x"), now: 10, expanded: true, listShown: false).show == nil)
    #expect(q.pending.count == 2)
    #expect(q.resume(now: 100) == .alarm(agentId: "x"), "po zwinięciu: najwyższy priorytet z kolejki")
    #expect(q.resume(now: 101) == nil, "linia już stoi")
    let e = q.ended(now: 4_100)
    #expect(e.next == .back(awayId: "aw") && e.effects.isEmpty)
    #expect(q.ended(now: 8_100).effects == [.awayAck("aw")], "potwierdzenie dopiero po obejrzeniu")
    // Lista na ekranie potwierdza od razu (§6.1 pkt 2) — bez zmian.
    var l = WidgetAutoLines()
    #expect(l.offer(.back(awayId: "b"), now: 0, expanded: true, listShown: true).effects == [.awayAck("b")])
    // Odliczanie, którego termin minął w kolejce, odpada przy wznowieniu.
    var c = WidgetAutoLines()
    _ = c.offer(.countdown(decisionId: "d", untilMs: 500), now: 0, expanded: true, listShown: false)
    #expect(c.resume(now: 600) == nil && c.pending.isEmpty)
  }

  /// Major 1 (zmienione przez autopilot etap 1, F2-APP): pływająca sowa nie zerka i nie chowa się przy linii —
  /// rozwinięta skorupa tylko trafia do modelu; widoczność zależy wyłącznie od schowania przez właściciela.
  @Test func sowaChowaSiePrzyLinii() throws {
    let w = GlaukaPetSnapshot.Row(id: "p:0:1", name: "Deck", group: "working", tabId: "t1")
    let q = GlaukaPetSnapshot.Row(id: "p:0:2", name: "Notes", group: "needs", tabId: "t1")
    func snap(_ rows: [GlaukaPetSnapshot.Row]) -> GlaukaPetSnapshot {
      GlaukaPetSnapshot(now: 1_000_000, rows: rows, mineVisible: rows.map(\.id), ends: [], focusTabs: 0)
    }
    var a = GlaukaPetModel()
    a.observe(snap([w]), now: 0, hour: 12)
    a.observe(snap([w, q]), now: 1_000, hour: 12)
    #expect(a.visibility == .out)
    a.setShellExpanded(true, now: 1_001)
    #expect(a.visibility == .out && a.shellExpanded)
    var b = GlaukaPetModel()
    b.setHidden(true, now: 0)
    b.observe(snap([w]), now: 0, hour: 12)
    b.setShellExpanded(true, now: 500)
    b.observe(snap([w, q]), now: 1_000, hour: 12)
    #expect(b.visibility == .hidden)
    // Kontroler podaje rozwinięcie bez wyjątku dla linii samoczynnej.
    let wc = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/WidgetController.swift"), encoding: .utf8)
    #expect(wc.contains("GlaukaPetController.shared.shellExpanded(machine.presentation == .expanded)"))
  }

  /// Must 4: poza obwódką kropki niebieskiego nie ma — „10 s” i pasek odliczania w kolorze tekstu.
  @Test func odliczanieBezBlekitu() throws {
    let v = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/SuperagentLineView.swift"), encoding: .utf8)
    #expect(!v.contains("SuperagentUI.blue"))
    let ui = try String(contentsOf: sources.appendingPathComponent("moduleONE/Widget/SuperagentUI.swift"), encoding: .utf8)
    #expect(ui.contains("enum SuperagentUI"))
  }
}

// MARK: - znaki Maków w prawym skrzydle

/// Ekran `w` × 900 pt z wcięciem na środku (szerokość wcięcia w punktach zależy od skali ekranu, jak w uprzęży kadrów).
private func screen(_ w: CGFloat) -> NotchScreenInfo {
  let notch = (185 * 1512 / w).rounded()
  let x = ((w - notch) / 2).rounded()
  return NotchScreenInfo(displayID: 3, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: w, height: 900), safeAreaTop: 38,
                         auxiliaryTopLeft: CGRect(x: 0, y: 862, width: x, height: 38),
                         auxiliaryTopRight: CGRect(x: x + notch, y: 862, width: w - x - notch, height: 38))
}

@Suite("MINIMAL-A · znaki Maków w pasie")
struct MinimalAMacSignTests {
  /// 27. Skrzydło ze znakami: 3 komórki = 97 pt, 5 = 167 pt, 7 = 4 i `+3` = 155 pt (budżet 168 pt poniżej 1500 pt);
  /// skorupa = szerokość pasa, najmniej 360 pt; prawa powierzchnia 8 pt za skorupą, najmniej 8 pt od krawędzi ekranu,
  /// 300…360 pt przy 1280 i 1440 pt (geometria wcięcia z ekranu, bez stałego wcięcia).
  @Test func skrzydloZeZnakami() throws {
    func cells(_ n: Int) -> [MacSignCell] { (1...n).map { MacSignCell(peerId: "peer_\($0)", label: "\($0)", name: "mac-\($0)") } }
    let nora = MultiplayerBandAsk(peerId: "peer_nora", metal: "patina", count: 1, questionId: "mpi_1")
    let left: CGFloat = 63
    for w: CGFloat in [1280, 1440] {
      let g = try #require(NotchGeometry(screen: screen(w)))
      let budget = SurfaceTokens.macWingBudget(screenWidth: w)
      #expect(budget == 168)
      for (macs, person, wing) in [(2, true, CGFloat(97)), (4, true, 167), (5, false, 167), (5, true, 155), (6, true, 155), (1, false, 27)] {
        let s = WidgetViewState.empty.withMacs(cells(macs), person: person ? nora : nil, budget: budget)
        #expect(s.rightWing == wing, "\(w): \(macs) Maków\(person ? " i osoba" : "") → \(wing) pt")
        let rw = g.wingWidth(s.rightWing)
        let shell = g.expandedShell(left: left, right: rw)
        #expect(shell.width == max(g.restingWidth(left: left, right: rw), 360))
        let a = RightSurfaceAnchor(geometry: g, leftWing: left, rightWing: s.rightWing)
        let (r, below) = RightSurfacePlacement.frame(a, height: 200)
        #expect(!below, "\(w), \(wing) pt: obok skorupy")
        #expect(r.minX == shell.maxX + SurfaceTokens.shellGap)
        #expect(w - r.maxX >= 8 - 0.001 && r.width >= 300 && r.width <= 360, "\(w), \(wing) pt: \(r.width) pt")
      }
    }
    // Przy 1280 pt i pełnym skrzydle (167 pt) prawa powierzchnia ma 319 pt (tabela położenia).
    let g = try #require(NotchGeometry(screen: screen(1280)))
    let full = WidgetViewState.empty.withMacs(cells(4), person: nora, budget: 168)
    let r = RightSurfacePlacement.frame(RightSurfaceAnchor(geometry: g, leftWing: left, rightWing: full.rightWing), height: 0).rect
    #expect(r.width == 319 && 1280 - r.maxX == 8)
  }
}

extension WidgetR3Context {
  /// Kontekst z agentami z dwóch Maków (lista i tak nie ma wiersza tytułu „this Mac”).
  static var twoMacs: WidgetR3Context {
    var r = WidgetR3Context()
    r.macCount = 2
    return r
  }
}

/// Wysokości wierszy listy tak, jak je rysuje widok: wiersz z kartą najpilniejszego ma wysokość karty z odstępami.
func drawnRows(_ b: WidgetLinesBody) -> [CGFloat] {
  b.lines.map { $0.id == b.inlineCardId ? 2 * WidgetLineLayout.inlineCardGap + (b.open?.card.card ?? 0) : $0.height }
}
