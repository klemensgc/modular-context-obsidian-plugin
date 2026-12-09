// WidgetR4Tests: trzy poprawki widgetu — spójne znaki końca w pasie, wiersze listy
// z elementem stanu zamiast urwanego tekstu, okrągły przycisk Glauki na dole rozwiniętego widgetu. Nazwy demo.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, name: String, _ group: String, detail: String? = nil, kind: String? = nil,
                   report: WidgetReport? = nil, question: WidgetAgentQuestion? = nil, tasks: WidgetTasks? = nil,
                   workflow: WidgetWorkflow? = nil, permission: WidgetPermission? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name, group: group, detailKind: kind, detailText: detail, report: report,
                      tasks: tasks, workflow: workflow, elapsedMs: group == "working" ? 300_000 : nil,
                      lastActive: now - 60_000, inPlugin: true)
  a.question = question
  a.permission = permission
  return a
}

private func model(_ rows: [WidgetAgent], ends: [WidgetWorkflowEnd]? = nil) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  var m = WidgetModel(snapshot: s)
  if let ends { m.workflowEnds = ends }
  return m
}

private func build(_ m: WidgetModel, _ i: WidgetInteraction = WidgetInteraction(), r3: WidgetR3Context = WidgetR3Context.twoMacs)
  -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false)
}

private let longQuestion = "Should I push the branch and open the PR now, or review the diff locally first?"

// MARK: - 1. koniec w pasie

@Suite("WIDGET-R4 · koniec w pasie")
struct R4EndMarkTests {
  private func end(_ id: String, failed: Bool = false, seen: Bool = false, phases: (Int, Int) = (3, 3),
                   agents: (Int, Int) = (9, 9), name: String = "Deck") -> WidgetWorkflowEnd {
    WidgetWorkflowEnd(id: id, rowId: "p:\(id)", name: name, outcome: failed ? .failed : .completed, endedAt: 1,
                      phasesDone: phases.0, phasesTotal: phases.1, agentsDone: agents.0, agentsTotal: agents.1,
                      seenAt: seen ? 2 : nil)
  }

  /// Ukończony: „3/3” zielony; porażka: domknięte fazy „2/3” czerwony; bez faz — agenci; bez obu sam glif.
  @Test func liczbaZnaku() {
    #expect(end("a").bandLabel == "3/3" && end("a").hue == .green)
    #expect(end("b", failed: true, phases: (2, 3)).bandLabel == "2/3" && end("b", failed: true).hue == .red)
    #expect(end("c", phases: (0, 0), agents: (5, 5)).bandLabel == "5/5")
    #expect(end("d", phases: (0, 0), agents: (0, 0)).bandLabel == nil)
  }

  /// Skala licznika postępu (mono 12 pt jak liczba w wierszu śledzonych) i szerokość glif + odstęp + liczba.
  @Test func szerokoscIZnak() {
    #expect(WidgetWorkflowEnds.labelSize == WidgetFollowLayout.label)
    let w = WidgetBandItem.endMark(id: "a", hue: .green, label: "3/3", seen: false).width
    #expect(w == WidgetWorkflowEnds.glyph + WidgetWorkflowEnds.glyphGap + (3 * WingLayout.monoAdvance * 12).rounded(.up))
    #expect(WidgetBandItem.endMark(id: "a", hue: .green, label: nil, seen: false).width == WidgetWorkflowEnds.glyph)
  }

  /// Jedna wielkość kropek w pasie: przegrany i kolejny przypięty jak każda kropka stanu (było 4 pt).
  @Test func jednaWielkoscKropek() {
    #expect(WidgetLayout.miniDot == WidgetLayout.dot)
    #expect(WidgetBandItem.loser(hue: .green, target: .agent("x")).width == WidgetLayout.dot)
    #expect(WidgetBandItem.mini(.green).width == WidgetLayout.dot)
    #expect(WidgetFollowLayout.dot == WidgetLayout.dot)
  }

  /// Obejrzany koniec (to była mała zielona kropka po prawej): ten sam znak „✓ x/x”, tylko najnowszy, na zewnątrz.
  @Test func obejrzanyKoniecToZnak() {
    var m = WidgetModel.empty
    m.workflowEnds = [end("new", seen: true), end("old", seen: true)]
    let r = WidgetFollowWing.compose(model: m, follow: WidgetFollowState(), sleeping: nil)
    #expect(r.items == [.endMark(id: "new", hue: .green, label: "3/3", seen: true)])
    m.workflowEnds = [end("bad", failed: true, seen: true, phases: (2, 3))]
    let f = WidgetFollowWing.compose(model: m, follow: WidgetFollowState(), sleeping: nil)
    #expect(f.items == [.endMark(id: "bad", hue: .red, label: "2/3", seen: true)])
  }

  /// Etykieta pod pasem słowami.
  @Test func etykietaSlowami() {
    #expect(WidgetWingLabel.end(end("a")) == "Workflow finished · Deck")
    #expect(WidgetWingLabel.end(end("b", failed: true, phases: (2, 3))) == "Workflow failed · Deck")
    #expect(WidgetWingLabel.end(end("c", phases: (0, 0), agents: (0, 0), name: "")) == "Workflow finished")
    #expect(WidgetWingHover.target(.endMark(id: "a", hue: .green, label: "3/3", seen: true)) == .end("a"))
  }
}

// MARK: - 2. wiersze

@Suite("WIDGET-R4 · wiersze")
struct R4LineTests {
  /// Nazwa ≤ 16 znaków z reguły krótkich nazw: bez przedrostków i słów funkcyjnych, całe słowa, bez wielokropka.
  @Test func ciecieNazwy() {
    let n = WidgetLineText.name("Sprawdź, czy da się wysłać raport tygodniowy mailem")
    #expect(n == "Wysłać raport" && n.count <= 16)
    #expect(WidgetLineText.name("Invoices") == "Invoices")
    #expect(WidgetLineText.name("Update the invoice parser") == "Update invoice")
    #expect(WidgetLineText.clipWords("abcdefghijklmnopqrstuvwxyz", max: 10) == "abcdefghi…", "jedno długie słowo: twardo")
    #expect(WidgetLineText.clipWords("one two three", max: 8) == "one two…", "spacja tuż za limitem = granica słowa")
  }

  /// Zawijanie: czeka → dwa wiersze, wielokropek dopiero po dwóch; pracuje → jeden wiersz.
  @Test func zawijanieIWysokosci() {
    let twoRows = "Should I push the branch and open the PR now?"
    let f = WidgetLineFit.fit(name: "Docs", sentence: twoRows, allowTall: true)
    #expect(f.tall && f.sentence == twoRows, "całe pytanie mieści się w dwóch wierszach")
    let short = WidgetLineFit.fit(name: "Docs", sentence: "Which one?", allowTall: true)
    #expect(!short.tall)
    let one = WidgetLineFit.fit(name: "Docs", sentence: longQuestion, allowTall: false)
    #expect(!one.tall && one.sentence.hasSuffix("…") && one.sentence.count <= WidgetLineFit.charsPerLine - 6)
    let huge = String(repeating: longQuestion + " ", count: 3)
    let two = WidgetLineFit.fit(name: "Docs", sentence: huge, allowTall: true)
    #expect(two.tall && two.sentence.hasSuffix("…"))
    let cut = two.sentence.dropLast()
    #expect(huge.dropFirst(cut.count).first == " ", "wielokropek na granicy słowa")
    #expect(WidgetLineLayout.rowTall == 39 && WidgetLineLayout.row == 22)
  }

  /// Pomiar krojem: liczba wierszy z zawinięcia przy realnej szerokości, nie ze znaków. Atrapa kroju:
  /// 7,2 pt na znak (JetBrains Mono 12 pt, nazwa 600 tej samej szerokości).
  @Test func wysokoscZPomiaru() {
    let m: WidgetLineFit.Measure = { s, _ in CGFloat(s.count) * 7.2 }
    let s30 = "Run the auth tests for API"
    #expect(s30.count == 26)
    let one = WidgetLineFit.fit(name: "Docs", sentence: s30, allowTall: true, measure: m)
    #expect(!one.tall && one.sentence == s30, "26 znaków mieści się w jednym wierszu → 22 pt")
    let s80 = "Should I push the branch and open the PR now?"
    let two = WidgetLineFit.fit(name: "Docs", sentence: s80, allowTall: true, measure: m)
    #expect(two.tall && two.sentence == s80, "zdanie na dwa wiersze → 39 pt")
    let huge = String(repeating: s80 + " ", count: 3).trimmingCharacters(in: .whitespaces)
    let cut = WidgetLineFit.fit(name: "Docs", sentence: huge, allowTall: true, measure: m)
    #expect(cut.tall && cut.sentence.hasSuffix("…") && WidgetLineFit.rows(name: "Docs", sentence: cut.sentence, glyph: false, measure: m) == 2)
    #expect(huge.hasPrefix(String(cut.sentence.dropLast())) && huge.dropFirst(cut.sentence.count - 1).first == " ")
    let frozen = WidgetLineFit.fit(name: "Docs", sentence: s80, allowTall: true, forced: false, measure: m)
    #expect(!frozen.tall && frozen.sentence.hasSuffix("…") && WidgetLineFit.rows(name: "Docs", sentence: frozen.sentence, glyph: false, measure: m) == 1)
  }

  /// Wiersze listy równe (gęstość R2): każdy 34 pt, krótki i długi tekst; za długi kończy się wielokropkiem. Najpilniejszy
  /// stoi w liście jako karta, pozostałe wiersze pod nią, resztę zwija „Others”; całość pod sufitem listy.
  @Test func budzetTrzechRownychWierszy() {
    let q = WidgetAgentQuestion(text: longQuestion, options: [WidgetQuestionOption(label: "Push"), WidgetQuestionOption(label: "Review")])
    let names = ["Docs", "Deck", "Invoices", "Landing", "Faktury", "Notes", "Release"]
    let rows = (0..<7).map { agent("a\($0)", name: names[$0], "needs", question: q) }
    let b = build(model(rows))
    #expect(b.lines.count == 5 && b.lines.allSatisfy { !$0.tall && $0.height == 34 } && b.more?.count == 2)
    #expect(b.lines.allSatisfy { $0.sentence.hasSuffix("…") && $0.full == longQuestion }, "pełne pytanie zostaje dla karty")
    #expect(b.inlineCardId == b.lines[0].id && b.open?.row.id == b.lines[0].id)
    #expect(b.height == WidgetLineLayout.listHeight(rows: drawnRows(b) + [WidgetLineLayout.othersRow], title: false)
            && 38 + b.height <= WidgetLineLayout.listCeiling)
    // Krótki i długi tekst obok siebie: ta sama wysokość, krótki bez wielokropka.
    let short = WidgetAgentQuestion(text: "Push now?", options: [WidgetQuestionOption(label: "A")])
    let mixed = build(model([agent("s", name: "Docs", "needs", question: short),
                             agent("l", name: "Deck", "needs", question: q)]))
    let byId = Dictionary(uniqueKeysWithValues: mixed.lines.map { ($0.id, $0) })
    #expect(byId["s"]?.height == 34 && byId["l"]?.height == 34)
    #expect(byId["s"]?.sentence == "Push now?" && byId["l"]?.sentence.hasSuffix("…") == true)
    #expect(mixed.height == WidgetLineLayout.listHeight(rows: drawnRows(mixed), title: false) && mixed.inlineCardId != nil)
  }

  /// Zamrożona lista przy rozwiniętej skorupie: pytanie się skróciło albo wydłużyło, wiersz zostaje 34 pt.
  @Test func wysokoscZamrozona() {
    let q = WidgetAgentQuestion(text: longQuestion, options: [WidgetQuestionOption(label: "A")])
    var i = WidgetInteraction()
    let first = build(model([agent("d", name: "Docs", "needs", question: q)]), i)
    #expect(!first.lines[0].tall && first.lines[0].sentence.hasSuffix("…") && first.lines[0].height == 34
            && first.height == WidgetLineLayout.listHeight(rows: drawnRows(first), title: false))
    i.freeze.hold(first)
    let shorter = WidgetAgentQuestion(text: "Push now?", options: [WidgetQuestionOption(label: "A")])
    let again = build(model([agent("d", name: "Docs", "needs", question: shorter)]), i)
    #expect(!again.lines[0].tall && again.lines[0].sentence == "Push now?" && again.lines[0].height == first.lines[0].height)
    // Odwrotnie: wiersz z krótkim pytaniem dostaje dłuższe — zostaje 22 pt, zdanie przycięte do jednego wiersza.
    var j = WidgetInteraction()
    let a = build(model([agent("d", name: "Docs", "needs", question: shorter)]), j)
    j.freeze.hold(a)
    let b = build(model([agent("d", name: "Docs", "needs", question: q)]), j)
    #expect(!b.lines[0].tall && b.lines[0].sentence.hasSuffix("…") && b.lines[0].height == a.lines[0].height)
  }

  /// Mapowanie narzędzie → fraza (nigdy surowe „Bash(…)” / „WebFetch(https…)”).
  @Test func narzedzieNaFraze() {
    let cases: [(String, String?)] = [
      ("Bash(npm run test -- --run packages/api)", "Running tests"),
      ("Bash(cd /private/tmp/x && swift build)", "Building"),
      ("Bash(git status)", "Using git"),
      ("Bash(git push -u origin feat/x)", "Pushing changes"),
      ("Bash(npm install)", "Installing packages"),
      ("Bash(python3 scripts/stan.py)", "Running a command"),
      ("Read(apps/macos/Sources/x.swift)", "Reading files"),
      ("Edit(packages/api/src/rates.ts)", "Editing files"),
      ("Write(docs/a.md)", "Writing a file"),
      ("Grep(pattern)", "Searching the code"),
      ("WebFetch(https://example.com/pricing)", "Fetching a page"),
      ("WebSearch(swift testing)", "Searching the web"),
      ("Task(review)", "Working with a subagent"),
      ("mcp__slack__send(x)", "Using a tool"),
      ("thinking…", "Thinking"),
      ("Porównuje sumy faktur z poprzednim miesiącem", nil),
      ("Finished the CSV export fix", nil),
    ]
    for (raw, want) in cases { #expect(WidgetToolPhrase.phrase(raw) == want, "\(raw)") }
  }

  /// Pracujący agent: fraza zamiast surowej linii; sędzia ma pierwszeństwo; workflow: mini-pasek z „x/y”.
  @Test func pracujacyElementStanu() {
    let wf = WidgetWorkflow(total: 6, done: 2, phases: [WidgetWorkflowPhase(total: 2, done: 2, running: 0),
                                                       WidgetWorkflowPhase(total: 2, done: 0, running: 2),
                                                       WidgetWorkflowPhase(total: 2, done: 0, running: 0)], id: "wf")
    let rows = [agent("b", name: "Deck", "working", detail: "Bash(npm run test)", kind: "doing"),
                agent("j", name: "Invoices", "working", detail: "Edit(x.ts)", kind: "doing",
                      report: WidgetReport(topic: "Totals", now: "Compares invoice totals", question: "")),
                agent("w", name: "Landing", "working", detail: "WebFetch(https://example.com)", kind: "doing", workflow: wf)]
    let l = Dictionary(uniqueKeysWithValues: build(model(rows)).lines.map { ($0.id, $0) })
    #expect(l["b"]?.sentence == "Running tests" && l["b"]?.tall == false)
    #expect(l["j"]?.sentence == "Compares invoice totals")
    #expect(l["w"]?.progress?.label == "2/3" && l["w"]?.tall == false)
    for x in l.values { #expect(!x.sentence.contains("(") && !x.sentence.contains("https")) }
  }

  /// Skończył: ptaszek, jeden wiersz (34 pt), zdanie w `value` i zielona kropka, przed obejrzeniem i po nim.
  @Test func skonczylPtaszek() {
    let summary = "Rewrote the reports module so totals are computed on the server, added tests and fixed three CSV export bugs."
    let m = model([agent("w", name: "Widget", "done", detail: summary, kind: "done")])
    let l = build(m).lines[0]
    #expect(l.glyph == .check && !l.tall && !l.dimSentence && !l.dimDot && l.sentence.hasSuffix("…"))
    var seen = m
    seen.mine?.unseen = []
    seen.mine?.unseenKnown = true
    let s = build(seen).lines[0]
    #expect(s.glyph == .check && !s.tall && !s.dimSentence && s.sentence.hasSuffix("…"))
    #expect(!s.dimDot && s.hue == .green, "kropka obejrzanego końca zostaje zielona")
    #expect(s.height == 34 && l.height == 34)
  }

  /// Zgoda słowami: opis z wywołania narzędzia; bez opisu narzędzie + pierwszy sensowny człon, bez ścieżek tymczasowych.
  @Test func zgodaSlowami() {
    func t(_ tool: String, _ cmd: String, _ d: String? = nil) -> String {
      WidgetPermissionText.collapsed(WidgetPermission(tool: tool, command: cmd, description: d))
    }
    #expect(t("Bash", "cd /private/tmp/mo-x && npm test", "Run the test suite") == "Allow: Run the test suite")
    #expect(t("Bash", "cd /private/tmp/mo-x && npm run build -- --verbose") == "Allow Bash: npm run build")
    #expect(t("Bash", "FOO=1 /usr/bin/python3 /tmp/x.py") == "Allow Bash: python3")
    #expect(t("Bash", "git push -u origin feat/x") == "Allow Bash: git push")
    #expect(t("Edit", "Edit: /a/b/rates-2026.ts · one occurrence\n-x\n+y") == "Allow Edit: rates-2026.ts")
    #expect(t("WebFetch", "{\n  \"url\": \"https://example.com/a\"\n}") == "Allow WebFetch: example.com")
    #expect(t("Mystery", "{}") == "Allow Mystery?")
    for s in [t("Bash", "cd /private/tmp/abc && ls"), t("Bash", "rm -rf /private/tmp/x")] { #expect(!s.contains("/private/tmp")) }
  }

  /// Linia zgody w liście: zdanie słowami, bez surowej komendy (ta dopiero po rozłożeniu); stary demon bez opisu.
  @Test func liniaZgody() {
    let p = WidgetPermission(tool: "Bash", command: "cd /private/tmp/mo && npm test", requestId: "r", description: "Run the tests")
    let l = build(model([agent("p", name: "Deck", "needs", permission: p)])).lines[0]
    #expect(l.sentence == "Allow: Run the tests" && l.command == nil && l.opens)
    let old = WidgetPermission(tool: "Bash", command: "cd /private/tmp/mo && npm test", requestId: "r")
    #expect(build(model([agent("p", name: "Deck", "needs", permission: old)])).lines[0].sentence == "Allow Bash: npm test")
  }

  /// Dekoder: `permission.description` od demona (stary demon bez pola = nil).
  @Test func dekoderOpisuZgody() throws {
    let json = #"{"now":1,"agents":[{"id":"p","group":"needs","permission":{"tool":"Bash","command":"ls","description":" List files "}},{"id":"q","group":"needs","permission":{"tool":"Bash","command":"ls"}}]}"#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.agents.first { $0.id == "p" }?.permission?.description == "List files")
    #expect(s.agents.first { $0.id == "q" }?.permission?.description == nil)
  }
}

// MARK: - 3. przycisk Glauki

@Suite("WIDGET-R4 · przycisk Glauki")
struct R4GlaukaButtonTests {
  /// Garb: środek na dolnej krawędzi skorupy, połowa pod nią; nie dokłada wysokości treści.
  @Test func geometriaGarbu() {
    let f = WidgetGlaukaButton.frame(shellWidth: 400, shellHeight: 196, variant: .bump)
    #expect(f == CGRect(x: 186, y: 182, width: 28, height: 28))
    #expect(WidgetGlaukaButton.below(.bump) == 15 && WidgetGlaukaButton.extraBody(.bump, more: true) == 0)
    #expect(WidgetGlaukaButton.extraBody(.row, more: true) == 12 && WidgetGlaukaButton.extraBody(.row, more: false) == 28)
    #expect(WidgetGlaukaButton.below(.row) == 0)
  }

  /// Pole kliknięcia: dolna część koła tak, górna (nad dolnym marginesem treści, na ostatniej linii) nie.
  @Test func poleKlikniecia() {
    let w: CGFloat = 400, h: CGFloat = 196
    #expect(WidgetGlaukaButton.hit(CGPoint(x: 200, y: 200), shellWidth: w, shellHeight: h, variant: .bump))
    #expect(WidgetGlaukaButton.hit(CGPoint(x: 200, y: 191), shellWidth: w, shellHeight: h, variant: .bump))
    #expect(!WidgetGlaukaButton.hit(CGPoint(x: 200, y: 186), shellWidth: w, shellHeight: h, variant: .bump),
            "punkt w ostatniej linii (nad marginesem 6 pt) zostaje kliknięciem w linię")
    #expect(!WidgetGlaukaButton.hit(CGPoint(x: 222, y: 208), shellWidth: w, shellHeight: h, variant: .bump), "róg ramki")
    // Ostatnia linia kończy się 6 pt nad dnem skorupy: żaden punkt linii nie trafia w przycisk.
    let lineBottom = h - WidgetLineLayout.padBottom
    for x in stride(from: CGFloat(186), through: 214, by: 2) {
      for y in stride(from: CGFloat(150), to: lineBottom, by: 1) {
        #expect(!WidgetGlaukaButton.hit(CGPoint(x: x, y: y), shellWidth: w, shellHeight: h, variant: .bump))
      }
    }
    // „+N” stoi w prawym dolnym rogu (prawy margines 16 pt): daleko od garbu.
    #expect(!WidgetGlaukaButton.hit(CGPoint(x: w - 22, y: h - 8), shellWidth: w, shellHeight: h, variant: .bump))
  }

  /// Widoczność: po rozwinięciu z listą, „More”, rozłożoną linią; nie przy samej linii samoczynnej; nie bez Glauki;
  /// w trakcie słuchania zawsze.
  @Test func widocznosc() {
    let lines = WidgetLinesBody(mode: .lines), auto = WidgetLinesBody(mode: .auto)
    #expect(WidgetGlaukaButton.shows(expanded: true, glaukaOn: true, body: lines, listening: false))
    #expect(WidgetGlaukaButton.shows(expanded: true, glaukaOn: true, body: WidgetLinesBody(mode: .more), listening: false))
    #expect(WidgetGlaukaButton.shows(expanded: true, glaukaOn: true, body: WidgetLinesBody(mode: .open("x")), listening: false))
    #expect(!WidgetGlaukaButton.shows(expanded: true, glaukaOn: true, body: auto, listening: false))
    #expect(WidgetGlaukaButton.shows(expanded: true, glaukaOn: true, body: auto, listening: true))
    #expect(!WidgetGlaukaButton.shows(expanded: true, glaukaOn: false, body: lines, listening: false))
    #expect(!WidgetGlaukaButton.shows(expanded: false, glaukaOn: true, body: lines, listening: false))
    #expect(!WidgetGlaukaButton.shows(expanded: true, glaukaOn: true, body: nil, listening: false), "stary demon")
  }

  /// Maszyna stanów: słuchanie trzyma skorupę mimo zjechania kursora i zablokowanego najechania (otwarta rozmowa).
  @Test func powodListening() {
    var m = WidgetStateMachine()
    m.handle(.mouseEntered, now: 0)
    m.handle(.listen(true), now: 10)
    #expect(m.reason == .listening && m.presentation == .expanded)
    _ = m.blockHover(true, now: 20)
    m.handle(.mouseExited, now: 30)
    m.tick(now: 60_000)
    #expect(m.presentation == .expanded && m.reason == .listening)
    m.handle(.listen(false), now: 60_010)
    #expect(m.presentation == .resting)
    m.handle(.listen(true), now: 60_020)
    m.handle(.collapse, now: 60_030)
    #expect(m.presentation == .resting && !m.listening, "zwinięcie z kodu kończy słuchanie")
  }

  /// Rozwinięty widget nie ma etykiet pod pasem (leżałyby na liniach); w spoczynku są.
  @Test func bezEtykietPrzyRozwinieciu() {
    var snap = AgentsSnapshot(now: now, agents: [agent("a", name: "Deck", "working")])
    snap.mine = WidgetMine(visible: ["a"], others: [])
    snap.tabs = [WidgetTab(id: "t1", name: "Main", order: 0, state: .working, open: 1)]
    let m = WidgetModel(snapshot: snap)
    var i = WidgetInteraction()
    i.tabHover = "t1"
    let rest = WidgetViewState.make(model: m, reason: nil, flow: AlarmFlow(), link: .up, interaction: i, r3: WidgetR3Context.twoMacs)
    #expect(rest.tabHover != nil)
    for r in [WidgetExpandReason.hover, .pinned, .open, .line, .listening] {
      let e = WidgetViewState.make(model: m, reason: r, flow: AlarmFlow(), link: .up, interaction: i, r3: WidgetR3Context.twoMacs)
      #expect(e.tabHover == nil, "\(r)")
    }
  }

  /// Linia „Listening…” z transkrypcją na żywo (koniec tekstu), jako jedyna treść skorupy.
  @Test func liniaSluchania() {
    var r3 = WidgetR3Context.twoMacs
    r3.listening = ""
    let b = build(model([agent("a", name: "Deck", "working")]), r3: r3)
    #expect(b.mode == .auto && b.auto?.sentence == "Listening…" && b.auto?.name == "Glauka" && b.height == 42)
    r3.listening = "please check the deck and tell me which slides still need the new pricing numbers"
    let s = try? #require(build(model([]), r3: r3).auto?.sentence)
    #expect(s?.hasPrefix("Listening: …") == true && s?.hasSuffix("numbers") == true)
    #expect((s?.count ?? 99) <= WidgetLineFit.charsPerLine)
  }
}

@Suite("Krótkie nazwy · reguła bez modelu")
struct KrotkieNazwyTests {
  @Test(arguments: [
    ("/review the pull request for the parser", "Pull request"),
    ("Please update the invoice parser", "Update invoice"),
    ("Can you fix the login form", "Fix login form"),
    ("Proszę, popraw formularz logowania", "Popraw formularz"),
    ("/var/folders/ab/x.png - connect this", "Connect"),
    ("Deck", "Deck"),
    ("Quarterly deck", "Quarterly deck"),
  ])
  func regula(_ raw: String, _ want: String) {
    let n = WidgetLineText.shortName(raw)
    #expect(n == want, "\(raw) → \(n)")
    #expect(n.count <= WidgetLineText.nameMax && !n.contains("…"))
  }

  /// Jedno słowo dłuższe niż limit: cięte twardo z wielokropkiem na końcu (jedyny przypadek wielokropka).
  @Test func jednoDlugieSlowo() {
    let n = WidgetLineText.shortName("Supercalifragilisticexpialidocious")
    #expect(n.count == WidgetLineText.nameMax && n.hasSuffix("…"))
  }
}
