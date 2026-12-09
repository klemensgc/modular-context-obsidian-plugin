// PytanieOdRazuTests: tam, gdzie jest „one of them needs your ok”, pytanie pokazuje się od razu, bez dwóch kliknięć.
// Reguły 1–7 na czystych
// funkcjach MOCore: rodzaj zdarzenia → postać linii samoczynnej, 10 s z wstrzymaniem kursorem, nieprzeszkadzanie,
// kolejka z odstępem, dwa zignorowania → sama kropka, stary demon.
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, group: String = "needs", judge: String? = nil, question: WidgetAgentQuestion? = nil,
                   permission: WidgetPermission? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id, group: group, lastActive: now - 60_000, inPlugin: true)
  if let judge { a.report = WidgetReport(question: judge) }
  a.question = question
  a.permission = permission
  return a
}

private let perm = WidgetPermission(tool: "Bash", command: "npm test", requestId: "rq1")
private let three = WidgetAgentQuestion(text: "Which?", options: [.init(label: "A"), .init(label: "B"), .init(label: "C")],
                                        requestId: "rq2")

private func form(_ k: WidgetAutoKind, _ a: WidgetAgent?, mine: Bool = true, link: Bool = true, sending: Bool = false,
                  memory: WidgetAutoOpenMemory = WidgetAutoOpenMemory()) -> WidgetAutoForm {
  WidgetAutoOpen.form(k, agent: a, mine: mine, linkUp: link, sending: sending, memory: memory)
}

@Suite struct PytanieOdRazuTests {
  // MARK: reguła 1 — co się rozkłada

  @Test func zgodaPytanieZOpcjamiIPytanieOtwarteRozkladajaSie() {
    #expect(form(.alarm(agentId: "p"), agent("p", permission: perm)) == .open(agentId: "p"))
    #expect(form(.alarm(agentId: "q"), agent("q", question: three)) == .open(agentId: "q"))
    #expect(form(.alarm(agentId: "j"), agent("j", judge: "Which drafts to send?")) == .open(agentId: "j"))
    // Karta do przeczytania z odesłaniem do terminala: kilka pytań naraz i pytanie, którego usługa już nie trzyma.
    var multiPart = three; multiPart.steps = 2
    #expect(form(.alarm(agentId: "m"), agent("m", question: multiPart)) == .open(agentId: "m"))
    let inTerminal = WidgetAgentQuestion(text: "Which?", options: [.init(label: "A"), .init(label: "B")], terminal: true)
    #expect(form(.alarm(agentId: "t"), agent("t", question: inTerminal)) == .open(agentId: "t"))
  }

  @Test func resztaZostajeJednaLinia() {
    // Wielokrotny wybór, plan, czeka bez pytania, błąd, skończył.
    var multi = three; multi.multi = true
    #expect(form(.alarm(agentId: "a"), agent("a", question: multi)) == .line)
    #expect(form(.alarm(agentId: "a"), agent("a", permission: WidgetPermission(tool: "ExitPlanMode", command: ""))) == .line)
    #expect(form(.alarm(agentId: "a"), agent("a")) == .line)
    #expect(form(.alarm(agentId: "a"), agent("a", group: "done")) == .line)
    // Koniec workflowu, powrót, notka „✓ Allowed”, odliczanie, notka superagenta.
    let p = agent("p", permission: perm)
    #expect(form(.end(endId: "e", rowId: "p"), p) == .line)
    #expect(form(.back(awayId: "w"), p) == .line)
    #expect(form(.note(text: "✓ Allowed", agentId: "p"), p) == .line)
    #expect(form(.countdown(decisionId: "d", untilMs: 9), p) == .line)
    #expect(form(.superNote(text: "x"), p) == .line)
  }

  @Test func staryDemonIZerwaneLaczeBezZmian() {
    let p = agent("p", permission: perm)
    #expect(form(.alarm(agentId: "p"), p, mine: false) == .line)
    #expect(form(.alarm(agentId: "p"), p, link: false) == .line)
    #expect(form(.alarm(agentId: "p"), nil) == .line)
  }

  // MARK: reguła 2 — 10 s, kursor wstrzymuje, potem spoczynek

  @Test func dziesiecSekundIWstrzymanieKursorem() {
    #expect(WidgetLineTiming.autoOpenMs == 10_000)
    #expect(WidgetLineTiming.autoMs == 4_000)
    var m = WidgetStateMachine()
    m.handle(.line(untilMs: WidgetLineTiming.autoOpenMs), now: 0)
    m.tick(now: 6_000)
    #expect(m.presentation == .expanded)       // jednolinijkowa (4 s) i dawne 6 s już by zgasły
    m.handle(.mouseEntered, now: 9_000)
    m.tick(now: 14_000)
    #expect(m.presentation == .expanded && m.lineActive)   // kursor wstrzymuje
    m.handle(.mouseExited, now: 14_500)
    #expect(m.presentation == .resting && !m.lineActive)   // zjechanie po terminie chowa
    var n = WidgetStateMachine()
    n.handle(.line(untilMs: WidgetLineTiming.autoOpenMs), now: 0)
    n.tick(now: 9_900)
    #expect(n.presentation == .expanded)
    n.tick(now: 10_000)
    #expect(n.presentation == .resting)
  }

  // MARK: reguła 3 — nie przeszkadza

  @Test func niePrzejmujeRozwinietejListyAniRozlozonejLinii() {
    #expect(WidgetAutoOpen.mayTakeOver(expanded: false, singleAutoLineStanding: false))
    #expect(WidgetAutoOpen.mayTakeOver(expanded: true, singleAutoLineStanding: true))
    #expect(!WidgetAutoOpen.mayTakeOver(expanded: true, singleAutoLineStanding: false))  // lista, More, rozłożona
    // Lista na ekranie: zdarzenie zostaje wierszem (nic do pokazania, kolejka pusta).
    var q = WidgetAutoLines()
    let r = q.offer(.alarm(agentId: "p"), now: 0, expanded: true, listShown: true)
    #expect(r.show == nil && q.current == nil && q.pending.isEmpty)
    // Ręcznie (albo samoczynnie) rozłożona linia: zdarzenie czeka w kolejce, nie przejmuje widoku.
    var o = WidgetAutoLines()
    #expect(o.offer(.alarm(agentId: "p"), now: 0, expanded: true, listShown: false).show == nil)
    #expect(o.pending == [.alarm(agentId: "p")])
  }

  @Test func wysylkaNieRozkladaNowego() {
    #expect(form(.alarm(agentId: "p"), agent("p", permission: perm), sending: true) == .line)
  }

  // MARK: reguła 4 — kilku czekających po kolei, odstęp

  @Test func dwochCzekajacychPoKoleiZOdstepem() {
    var q = WidgetAutoLines()
    #expect(q.offer(.alarm(agentId: "a"), now: 0, expanded: false).show == .alarm(agentId: "a"))
    // Drugi przychodzi, gdy pierwszy stoi rozłożony (skorupa rozwinięta, listy nie widać): czeka.
    #expect(q.offer(.alarm(agentId: "b"), now: 100, expanded: true, listShown: false).show == nil)
    #expect(q.current == .alarm(agentId: "a"))
    // Pierwszy schował się sam: następny NIE od razu.
    _ = q.dismiss(now: 6_100)
    #expect(q.current == nil && q.pending == [.alarm(agentId: "b")])
    #expect(WidgetAutoOpen.gapAfter(.open(agentId: "a")) == 600)
    #expect(WidgetAutoOpen.gapAfter(.line) == 0)
    // Po odstępie ze spoczynku.
    #expect(q.resume(now: 6_700) == .alarm(agentId: "b"))
  }

  @Test func najpilniejszyPierwszy() {
    // Kolejność pilności = istniejące priorytety kolejki (odliczanie > alarm > koniec > powrót > notka).
    var q = WidgetAutoLines()
    _ = q.offer(.back(awayId: "w"), now: 0, expanded: false)
    let r = q.offer(.alarm(agentId: "p"), now: 10, expanded: false)
    #expect(r.show == .alarm(agentId: "p"))
  }

  // MARK: reguła 4 — dwa zignorowania

  @Test func dwaZignorowaniaToSamaKropka() {
    let p = agent("p", permission: perm)
    let key = WidgetAutoOpen.questionKey(p)
    var mem = WidgetAutoOpenMemory()
    mem.shown("p", key: key); mem.ignored("p", key: key)
    #expect(form(.alarm(agentId: "p"), p, memory: mem) == .open(agentId: "p"))
    mem.shown("p", key: key); mem.ignored("p", key: key)
    #expect(form(.alarm(agentId: "p"), p, memory: mem) == WidgetAutoForm.none)
  }

  @Test func odpowiedzZerujeLicznik() {
    let p = agent("p", permission: perm)
    let key = WidgetAutoOpen.questionKey(p)
    var mem = WidgetAutoOpenMemory()
    mem.ignored("p", key: key)
    mem.engaged("p")
    mem.ignored("p", key: key)
    #expect(mem.ignoredCount("p", key: key) == 1)
  }

  @Test func nowePytanieTegoSamegoAgentaWracaRozlozone() {
    let p = agent("p", permission: perm)
    var mem = WidgetAutoOpenMemory()
    mem.ignored("p", key: WidgetAutoOpen.questionKey(p)); mem.ignored("p", key: WidgetAutoOpen.questionKey(p))
    var p2 = p; p2.permission = WidgetPermission(tool: "Bash", command: "npm run build", requestId: "rq9")
    #expect(form(.alarm(agentId: "p"), p2, memory: mem) == .open(agentId: "p"))
    mem.shown("p", key: WidgetAutoOpen.questionKey(p2))
    #expect(mem.ignoredCount("p", key: WidgetAutoOpen.questionKey(p2)) == 0)
    // Inny agent nie dziedziczy licznika.
    #expect(form(.alarm(agentId: "q"), agent("q", permission: perm), memory: mem) == .open(agentId: "q"))
  }

  // MARK: reguła 5 — tryb skupienia, Follow: kto dostaje linię, decyduje to samo co dziś

  @Test func postacNieZaleziOdSkupieniaAniFollow() {
    // `form` nie ma wejścia skupienia ani Follow: filtr `WidgetInterrupt` przed `offerLine` decyduje, kto w ogóle
    // dostaje linię; tu zmienia się tylko postać. Ten sam agent w dowolnym stanie skupienia → ta sama postać.
    let p = agent("p", permission: perm)
    var pinned = p; pinned.followed = true
    #expect(form(.alarm(agentId: "p"), p) == form(.alarm(agentId: "p"), pinned))
  }

  // MARK: reguła 6 — geometria rozłożonej linii

  @Test func rozlozonaUzywaIstniejacejGeometrii() {
    var many = three
    many.options = (1...9).map { WidgetQuestionOption(label: "Option \($0)", description: "Longer description \($0)") }
    for a in [agent("p", permission: perm), agent("q", question: three), agent("m", question: many),
              agent("j", judge: "Which drafts?")] {
      var s = AgentsSnapshot(now: now, agents: [a])
      s.mine = WidgetMine(visible: [a.id], others: [])
      let b = WidgetLines.body(model: WidgetModel(snapshot: s), interaction: WidgetInteraction(mode: .open(a.id)),
                               link: .up, follow: nil, r3: WidgetR3Context(), keepOpen: false)
      #expect(b.mode == .open(a.id))
      #expect(b.height <= WidgetLineLayout.bodyMax(band: WidgetR3Context().bandHeight) + 0.5)
    }
  }

  // MARK: przegląd, znalezisko 1 — uzbrojenie po 300 ms (przypadkowe Allow)

  @Test func uzbrojenieRozlozonejSamoczynnej() {
    #expect(WidgetLineTiming.autoOpenArmMs == 450)
    // Samoczynna: klik w pierwszej klatce, w trakcie sprężyny (340 ms) i tuż przed progiem nic nie wysyła, od 450 ms — tak.
    // Ta sama bramka stoi przed nazwą agenta (skok do terminala) i nagłówkiem (powrót do listy).
    #expect(!WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_000))
    #expect(!WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_340))
    #expect(!WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_449))
    #expect(WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_450))
    // Rozłożona kliknięciem (albo przejęta): przyciski aktywne od razu.
    #expect(WidgetAutoOpen.armed(shownAtMs: nil, now: 0))
  }

  // MARK: przegląd, znalezisko 2 — prune licznika zignorowań

  @Test func pruneZapominaZnikniętychAgentow() {
    var mem = WidgetAutoOpenMemory()
    mem.ignored("a", key: "p:1"); mem.ignored("a", key: "p:1")
    mem.ignored("b", key: "p:2")
    mem.prune(keep: ["b"])
    #expect(mem.ignoredCount("a", key: "p:1") == 0)
    #expect(mem.ignoredCount("b", key: "p:2") == 1)
  }

  // MARK: przegląd 2, znalezisko 1 — lease widza dopiero, gdy użytkownik patrzy

  @Test func samoczynnaNiezauwazonaOdpowiedzNadalZViewerId() {
    // Reguła lease (bez lease, dopóki niezauważona): MinimalATests.lease. Odpowiedź z takiej linii niesie viewerId.
    // Odpowiedź z takiej linii nadal niesie viewerId.
    let body = WidgetCommands.permissionBody(agentId: "p", allow: true, requestId: "rq1", viewerId: "mo-widget-0123456789abcdef")
    let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    #expect(o?["viewerId"] as? String == "mo-widget-0123456789abcdef")
  }

  // MARK: przegląd 2, znalezisko 3 — zerwane łącze to nie zignorowanie

  @Test func terminPrzyZerwanymLaczuNieLiczySieJakoZignorowanie() {
    #expect(WidgetAutoOpen.countsAsIgnored(timedOut: true, linkUp: true))
    #expect(!WidgetAutoOpen.countsAsIgnored(timedOut: true, linkUp: false))
    #expect(!WidgetAutoOpen.countsAsIgnored(timedOut: false, linkUp: true))
  }

  // MARK: przegląd 3 — kursor już w skorupie przy pokazaniu (bez `.mouseEntered`)

  @Test func kursorWewnatrzPrzyPokazaniuZglaszaWidzaOdRazu() {
    var lines = WidgetAutoLines()
    lines.cursor(true)                                  // stoi nad skorupą przed alarmem
    let r = lines.offer(.alarm(agentId: "p"), now: 1_000, expanded: false)
    #expect(r.show == .alarm(agentId: "p"))
    #expect(WidgetAutoOpen.seenAtShow(cursorInside: lines.cursorInside))
    // Uzbrojenie bez zmian: kursor stojący przy pokazaniu nie skraca 450 ms.
    #expect(!WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_000 + WidgetLineTiming.autoOpenArmMs - 1))
    #expect(WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_000 + WidgetLineTiming.autoOpenArmMs))
  }

  @Test func kursorNaZewnatrzPrzyPokazaniuCzekaNaWejscieAlboAkcje() {
    var lines = WidgetAutoLines()
    _ = lines.offer(.alarm(agentId: "p"), now: 1_000, expanded: false)
    #expect(!WidgetAutoOpen.seenAtShow(cursorInside: lines.cursorInside))
    lines.cursor(true)                                  // dopiero wejście (w kontrolerze: `.mouseEntered`)
    #expect(WidgetAutoOpen.seenAtShow(cursorInside: lines.cursorInside))
  }

  @Test func kursorWszedlWOdstepieMiedzyLiniamiNastepnaZKolejkiZauwazona() {
    var lines = WidgetAutoLines()
    _ = lines.offer(.alarm(agentId: "a"), now: 1_000, expanded: false)
    _ = lines.offer(.alarm(agentId: "b"), now: 1_100, expanded: false)   // w kolejce
    _ = lines.dismiss(now: 7_000)                                        // pierwsza schowana, odstęp 0,6 s
    lines.cursor(true)                                                   // wejście w odstępie: linii nie ma
    let next = lines.resume(now: 7_600)
    #expect(next == .alarm(agentId: "b"))
    #expect(WidgetAutoOpen.seenAtShow(cursorInside: lines.cursorInside))
  }
}
