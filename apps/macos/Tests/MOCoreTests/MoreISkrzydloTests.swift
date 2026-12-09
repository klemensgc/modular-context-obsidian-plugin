// MoreISkrzydloTests (opis agenta w „More” nie za długi i bez ucinania od początku; etykieta pod skrzydłem mówi, co
// się dzieje, także przy pomarańczowej kropce):
//   · układ linii: nazwa i zdanie jednej linii, początek zawsze widoczny (wielokropek tylko na końcu), zdanie statusu
//     zamiast surowej wiadomości, w widoku nazwa bez `fixedSize` (ta poszerzała listę „More” ponad skorupę);
//   · szerokość: „More” i rozłożona linia 520 pt, spoczynek i trzy linie 400 pt, sufit 240 bez zmian;
//   · etykieta pod pasem: tekst dla stanów śledzonych, workflowu, zadań, końca i kropki grupy; tylko w spoczynku.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, name: String, _ group: String, detail: String? = nil, kind: String? = nil,
                   report: WidgetReport? = nil, question: WidgetAgentQuestion? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name, group: group, detailKind: kind, detailText: detail,
                      elapsedMs: group == "working" ? 300_000 : nil, lastActive: now - 60_000, inPlugin: true)
  a.report = report
  a.question = question
  return a
}

private func model(_ rows: [WidgetAgent]) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  return WidgetModel(snapshot: s)
}

private func build(_ m: WidgetModel, mode: WidgetLinesBody.Mode = .lines) -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: WidgetInteraction(mode: mode), link: .up, follow: nil, r3: WidgetR3Context.twoMacs,
                   keepOpen: false)
}

private let longName = "Sprawdź, czy formularz kontaktowy wysyła potwierdzenia, a jeśli nie, przygotuj plan B"
private let raw = "Podsumowanie zmian:\n- zaktualizowałem 14 plików w module rozliczeń,\n- dopisałem testy dla korekt.\n"
  + "Czy mam wypchnąć zmiany na gałąź i otworzyć PR, czy najpierw chcesz przejrzeć diff lokalnie?"

@Suite("More i skrzydło · tekst linii")
struct LineTextTests {
  /// Nazwa: jedna linia, całe słowa z reguły krótkich nazw, bez wielokropka, ≤ `nameMax`.
  @Test func nazwaOdPoczatku() {
    let n = WidgetLineText.name(longName)
    #expect(n.count <= WidgetLineText.nameMax && !n.hasSuffix("…") && !n.isEmpty)
    #expect(n.split(separator: " ").allSatisfy { w in longName.lowercased().contains(w.lowercased()) }, "same całe słowa z nazwy")
    #expect(WidgetLineText.name("Deck") == "Deck")
    #expect(WidgetLineText.name("Pierwsza\nDruga") == "Pierwsza Druga")
    #expect(WidgetLineText.name("Pierwsza\nDruga linia") == "Pierwsza Druga", "≤ 16 znaków, całe słowa")
    let l = build(model([agent("a", name: longName, "working", detail: "Edit(x.ts)")])).lines[0]
    #expect(l.name == n && !l.name.contains("\n"))
  }

  /// Zdanie: Markdown i nowe linie znikają; czekający → ostatnie pytanie; koniec → pierwsze zdanie (krótkie + drugie);
  /// za długie → wielokropek na końcu, nigdy na początku.
  @Test func zdanieStatusu() {
    #expect(WidgetLineText.flatten("**Dwie opcje:**\n\n- jedna\n- druga") == "Dwie opcje: jedna druga")
    let ask = WidgetLineText.sentence(raw, preferQuestion: true)
    #expect(ask.hasPrefix("Czy mam wypchnąć zmiany na gałąź") && ask.count <= WidgetLineText.sentenceMax)
    #expect(WidgetLineText.sentence("Zrobione wszystko.\nKtórą opcję wybierasz?", preferQuestion: true)
      == "Którą opcję wybierasz?")
    let done = WidgetLineText.sentence("Gotowe. Przepisałem moduł raportów, dodałem testy. Reszta jutro.")
    #expect(done == "Gotowe. Przepisałem moduł raportów, dodałem testy.")
    #expect(WidgetLineText.sentence("Zebrałem np. 312 rekordów z katalogu. Dwie strony zwróciły 429.")
      == "Zebrałem np. 312 rekordów z katalogu.", "skrót „np.” nie tnie zdania")
    let long = String(repeating: "słowo ", count: 40)
    let s = WidgetLineText.sentence(long)
    #expect(s.count <= WidgetLineText.sentenceMax && s.hasSuffix("…") && s.hasPrefix("słowo słowo"))
    #expect(WidgetLineText.sentence("") == "")
  }

  /// Linia: czekający bez pytania z demona — słowa sędziego przed surową wiadomością; bez nich ostatnie pytanie.
  @Test func zrodloZdaniaLinii() throws {
    let judge = WidgetReport(topic: "Forms", now: "Czeka na decyzję: PR teraz czy przegląd diffu", question: "")
    let m = model([agent("f", name: "Forms", "needs", detail: raw, kind: "asked", report: judge),
                   agent("g", name: "Docs", "needs", detail: raw, kind: "asked"),
                   agent("w", name: "Widget", "done", detail: "Gotowe. Przepisałem moduł raportów tak, żeby liczył sumy po stronie serwera, dodałem testy i poprawiłem trzy błędy w eksporcie CSV.", kind: "done")])
    let b = build(m, mode: .more)
    let rows = Dictionary(uniqueKeysWithValues: (b.moreView?.rows ?? []).map { ($0.id, $0.sentence) })
    // WIDGET-R4: w „More” linia ma jeden wiersz — zdanie sędziego przycięte na granicy słowa.
    let f = try #require(rows["f"])
    #expect(f.hasSuffix("…") && judge.now.hasPrefix(String(f.dropLast())))
    #expect(judge.now.dropFirst(f.count - 1).first == " ", "cięcie na granicy słowa")
    #expect(rows["g"]?.hasPrefix("Czy mam wypchnąć") == true)
    #expect(rows["w"]?.hasPrefix("Gotowe. Przepisałem") == true && (rows["w"]?.count ?? 999) <= WidgetLineText.sentenceMax)
    for l in b.moreView?.rows ?? [] { #expect(!l.sentence.contains("\n") && !l.sentence.contains("**")) }
  }

  /// Widok: nazwa linii bez `fixedSize` (poszerzała listę „More” i centrowała ją — ucięcie z obu stron), wiersze
  /// i lista „More” wyrównane do lewej; nagłówek rozłożonej linii tak samo.
  @Test func widokBezFixedSizeNazwy() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget")
    let list = try String(contentsOf: dir.appendingPathComponent("LineListView.swift"), encoding: .utf8)
    let nameDecl = try #require(list.range(of: "Text(verbatim: line.name)"))
    let after = String(list[nameDecl.upperBound...].prefix(200))
    #expect(!after.prefix(while: { $0 != "}" }).contains("fixedSize"), "nazwa linii bez fixedSize")
    #expect(list.contains(".frame(maxWidth: .infinity, alignment: .leading)"))
    let open = try String(contentsOf: dir.appendingPathComponent("R2CardView.swift"), encoding: .utf8)
    let h = try #require(open.range(of: "Text(verbatim: open.line.name)"))
    #expect(!String(open[h.upperBound...].prefix(160)).contains("fixedSize"))
  }
}

@Suite("More i skrzydło · szerokość")
struct WideShellTests {
  private let g = NotchGeometry(screen: NotchScreenInfo(
    displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
    auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
    auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38)))!

  /// Skorupa ma szerokość pasa, najmniej 360 pt, w każdym trybie (bez poszerzania do 520 pt); sufit listy 520;
  /// krawędzie nigdy do środka względem pasa, środek przy wcięciu.
  @Test func szerokoscRozwiniecia() {
    #expect(NotchMetrics().expandedWidth == 360)
    for (l, r) in [(CGFloat(75), CGFloat(49)), (0, 0), (69, 49), (140, 120)] {
      let rest = g.restingShell(left: l, right: r)
      let narrow = g.expandedShell(bodyHeight: 110, left: l, right: r)
      let tall = g.expandedShell(bodyHeight: 900, left: l, right: r)
      #expect(narrow.width == max(360, rest.width))
      #expect(tall.width == narrow.width && tall.height == WidgetLineLayout.listCeiling)
      #expect(tall.minX <= rest.minX && tall.maxX >= rest.maxX)
      #expect(abs(tall.midX - g.notch.midX) <= abs(rest.midX - g.notch.midX) + 0.5)
    }
    let s = g.expandedShell(bodyHeight: 202, left: 75, right: 49)
    let p = g.panelFrame(forShell: s)
    #expect(p.minX <= s.minX - 9 && p.maxX >= s.maxX + 9)
  }

  /// Wszystkie tryby mieszczą się pod sufitem.
  @Test func trybyPodSufitem() {
    let q = WidgetAgentQuestion(text: "Which?", options: [WidgetQuestionOption(label: "A")])
    let m = model([agent("a", name: "A", "working"), agent("q", name: "Q", "needs", question: q)])
    #expect(build(m, mode: .more).height <= WidgetLineLayout.bodyMax(band: 38))
  }
}

@Suite("More i skrzydło · etykieta pod pasem")
struct WingLabelTests {
  private func deck(_ st: WidgetTabState, progress: WidgetFollowProgress? = nil, present: Bool = true) -> WidgetFollowItem {
    WidgetFollowItem(key: "agent:s1", kind: .agent, id: "d", name: "Deck", present: present, state: st, progress: progress)
  }

  /// Stany słowami (kolor kropki): czeka, utknął, pracuje, skończył, bezczynny, nieobecny.
  @Test func stanySlowami() {
    let m = model([agent("d", name: "Deck", "working")])
    #expect(WidgetWingLabel.follow(deck(.working), model: m) == "Following: Deck — working")
    #expect(WidgetWingLabel.follow(deck(.needs), model: m) == "Following: Deck — waiting for you")
    #expect(WidgetWingLabel.follow(deck(.stuck), model: m) == "Following: Deck — stuck")
    #expect(WidgetWingLabel.follow(deck(.done), model: m) == "Following: Deck — finished")
    #expect(WidgetWingLabel.follow(deck(.idle), model: m) == "Following: Deck — idle")
    #expect(WidgetWingLabel.follow(deck(.working, present: false), model: m) == "Following: Deck — not open")
    #expect(WidgetWingLabel.group(name: "Backlog", state: .needs, followed: true) == "Following: Backlog — waiting for you")
    #expect(WidgetWingLabel.group(name: "Main", state: .working, followed: false) == "Main — working")
  }

  /// Postęp: workflow (faza i agenci z wiersza), zadania (bieżące + liczba), koniec workflowu.
  @Test func postepIKoniec() {
    var a = agent("d", name: "Deck", "working")
    a.workflow = WidgetWorkflow(total: 11, done: 5, phases: [WidgetWorkflowPhase(total: 3, done: 3, running: 0),
                                                            WidgetWorkflowPhase(total: 4, done: 2, running: 2),
                                                            WidgetWorkflowPhase(total: 2, done: 0, running: 0),
                                                            WidgetWorkflowPhase(total: 2, done: 0, running: 0)])
    var inv = agent("i", name: "Invoices", "working")
    inv.tasks = WidgetTasks(done: 3, total: 5, current: "Parse PDF")
    let m = model([a, inv])
    let wf = deck(.working, progress: WidgetFollowProgress(kind: .workflow, label: "2/4", fraction: 0.45))
    #expect(WidgetWingLabel.follow(wf, model: m) == "Workflow running · Deck · phase 2 of 4")
    let t = WidgetFollowItem(key: "agent:s2", kind: .agent, id: "i", name: "Invoices", state: .working,
                             progress: WidgetFollowProgress(kind: .tasks, label: "3/5", fraction: 0.6))
    #expect(WidgetWingLabel.follow(t, model: m) == "Invoices · Parse PDF · 3/5")
    // Bez wiersza (agent zniknął z migawki): liczba z postępu.
    #expect(WidgetWingLabel.follow(wf, model: model([])) == "Workflow running · Deck · phase 2 of 4")
    // Czeka mimo postępu: słowami, nie liczbą.
    #expect(WidgetWingLabel.follow(deck(.needs, progress: wf.progress), model: m) == "Following: Deck — waiting for you")
    let e = WidgetWorkflowEnd(id: "e1", rowId: "d", name: "Wave 12", outcome: .completed, endedAt: 0, phasesDone: 4,
                              phasesTotal: 4, agentsDone: 11, agentsTotal: 11)
    // Znak końca mówi, czym jest: „Workflow finished · <nazwa>”.
    #expect(WidgetWingLabel.end(e) == "Workflow finished · Wave 12")
    #expect(WidgetWingLabel.follow(WidgetFollowItem(key: "k", kind: .agent, id: "x", name: String(repeating: "N", count: 80),
                                                    state: .working), model: m).count <= WidgetWingLabel.max)
  }

  /// Cel etykiety z elementu pasa: wiersz śledzonych (numer wiersza), mała kropka, znak końca; śpiąca Glauka bez.
  @Test func celZElementu() {
    let rows = WidgetBandItem.followRows([WidgetFollowLine(id: "d", hue: .cu), WidgetFollowLine(id: "tab:b", hue: .amber)],
                                         mirrored: false)
    #expect(WidgetWingHover.target(rows, row: 1) == .follow("tab:b"))
    #expect(WidgetWingHover.target(.loser(hue: .green, target: .agent("x"))) == .follow("x"))
    #expect(WidgetWingHover.target(.loser(hue: .green, target: .workflowEnd("e"))) == .end("e"))
    #expect(WidgetWingHover.target(.endMark(id: "e", hue: .green, label: "4/4", seen: false)) == .end("e"))
    #expect(WidgetWingHover.target(.motif(.sleeping)) == nil)
  }

  /// Widok (wzorzec C-0): w spoczynku element strony śledzonych pod kursorem daje etykietę z tekstem i środkiem;
  /// po rozwinięciu nie (mówią linie). Kropka grupy: nazwa + stan.
  @Test(.enabled(if: followFixtureURL != nil, followFixtureMissing))
  func etykietaWStanieWidoku() throws {
    let m = WidgetModel(snapshot: try followSnapshot("obsidian-tabs"))
    var r3 = WidgetR3Context(focus: m.focusMode)
    r3.follow = m.follow
    var i = WidgetInteraction()
    i.wingHover = WidgetWingHover(target: .follow("p:0:1"), x: 120)
    let rest = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    let th = try #require(rest.tabHover)
    #expect(th.x == 120 && th.name.hasPrefix("Workflow running · ") || th.name == "Pinned: Deck — working")
    let open = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    #expect(open.tabHover == nil)
    var j = WidgetInteraction()
    j.tabHover = "tab:main"
    let dot = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, interaction: j, r3: r3)
    #expect(dot.tabHover?.name.hasPrefix("Main — ") == true, "nazwa grupy + stan słowami")
  }
}

@Suite("More i skrzydło · znacznik „+N”")
struct MoreMarkTests {
  /// Tekst: „+N”, przy aktywnym filtrze „repo +N”; pełna nazwa „More · N” zostaje w podpowiedzi i VoiceOver.
  @Test func tekstZnacznika() {
    let m = WidgetMoreLine(count: 9, waiting: false, filter: nil)
    #expect(m.mark == "+9" && m.title == "More · 9")
    #expect(WidgetMoreLine(count: 1, waiting: true, filter: "repo").mark == "repo +1")
    let b = build(model((0..<7).map { agent("w\($0)", name: "W\($0)", "working") }))
    #expect(b.more?.mark == "+2")
  }

  /// Geometria: rząd 16 pt zamiast wiersza 22; pole kliknięcia 28 × 22 mieści się w rzędzie i dolnym marginesie, więc
  /// nie nachodzi na ostatnią linię (jej czas w rogu); 7+ agentów → 142 pt ze skorupą (było 148).
  @Test func geometriaZnacznika() {
    #expect(WidgetLineLayout.moreMark == 16)
    #expect(38 + WidgetLineLayout.linesHeight(lines: 3, more: true) == 142)
    #expect(38 + WidgetLineLayout.linesHeight(lines: 0, more: true) == 64)
  }

  /// Kropka pilności: bursztyn przy znaczniku tylko wtedy, gdy wśród niepokazanych ktoś czeka albo ma błąd.
  @Test func kropkaPilnosci() {
    let q = WidgetAgentQuestion(text: "Which?", options: [WidgetQuestionOption(label: "A")])
    let waiting = (0..<6).map { agent("q\($0)", name: "Q\($0)", "needs", question: q) }
    #expect(build(model(waiting + [agent("w", name: "W", "working")])).more?.waiting == true)
    #expect(build(model((0..<7).map { agent("w\($0)", name: "W\($0)", "working") })).more?.waiting == false)
  }

  /// Kursor poza wierszami nie podświetla żadnego wiersza; notka bez agenta stoi osobnym wierszem.
  @Test func kursorNadZnacznikiem() {
    let m = model((0..<7).map { agent("w\($0)", name: "W\($0)", "working") })
    var i = WidgetInteraction()
    i.hoverRow = "more"
    let b = WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: WidgetR3Context.twoMacs, keepOpen: false)
    #expect(b.hoverId == nil)
    var r3 = WidgetR3Context.twoMacs
    r3.note = WidgetNote(text: "Answer sent")
    let n = WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false)
    #expect(n.looseNote != nil && n.title == nil && n.more?.count == 2)
  }

  /// Widok: bez znacznika „+N” i bez pigułek; resztę zwija „› Others · N”, filtry słowami. Jedyna kontrolka wiersza to
  /// pinezka pod kursorem (`RowPinToggle`), słów „follow” w wierszu nie ma.
  @Test func widokLicznika() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget")
    let s = try String(contentsOf: dir.appendingPathComponent("LineListView.swift"), encoding: .utf8)
    for gone in ["struct MoreLineView", "struct MoreMarkView", "struct FilterRowView", "struct ChipsRowView",
                 "FocusLineBar", "Capsule()", "strokeBorder(WidgetUI.line", "followWord"] {
      #expect(!s.contains(gone), "\(gone)")
    }
    #expect(s.contains("struct OthersRow") && s.contains("struct ListFilterTitleRow") && s.contains("struct RowPinToggle"))
  }

}
