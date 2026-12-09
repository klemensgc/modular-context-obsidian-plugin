// Rozłożona karta pod wcięciem (`WidgetOpenCard`): zgoda tylko na polecenie, które widać w całości, trasa klawiszy
// i kliknięć w linię klawiszy (cyfry, `↵`, `⌘⌫`, `⌘D`, `esc`), powtórzenie klawisza i trwająca wysyłka niczego nie
// wysyłają, a skorupa bierze klawiaturę dopiero po uzbrojeniu. Karta budowana tą samą drogą co w widoku
// (`WidgetLines.body` w trybie `.open`). Klawisze przez prawdziwy panel i kliknięcia: uprząż K1-KARTA-AGENTA.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func open(question: WidgetAgentQuestion? = nil, permission: WidgetPermission? = nil,
                  send: WidgetSendState? = nil, listWidth: CGFloat = 354, dictation: Bool = false,
                  keyHints: Bool = false) -> WidgetOpenLine? {
  var a = WidgetAgent(id: "docs", name: "Docs", group: "needs", lastActive: now - 60_000, inPlugin: true)
  a.question = question
  a.permission = permission
  var s = AgentsSnapshot(now: now, agents: [a])
  s.mine = WidgetMine(visible: ["docs"], others: [])
  var i = WidgetInteraction(mode: .open("docs"))
  if let send { i.sends["docs"] = send }
  var r3 = WidgetR3Context()
  r3.listWidth = listWidth
  r3.dictation = dictation
  r3.keyHints = keyHints
  return WidgetLines.body(model: WidgetModel(snapshot: s), interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false).open
}

private let q3 = WidgetAgentQuestion(text: "Which docs format?", options: [
  WidgetQuestionOption(label: "Markdown"), WidgetQuestionOption(label: "OpenAPI"), WidgetQuestionOption(label: "Both")],
  requestId: "rq_1")
private let shortCmd = WidgetPermission(tool: "Bash", command: "npm run build && npm test -- --filter web/docs", requestId: "rq_2")

@Suite("Karta pod wcięciem · zgoda, klawisze, fokus")
struct KartaPodWcieciemTests {
  // MARK: polecenie w ośmiu wierszach

  /// Polecenie w 6 wierszach: całe na karcie, Allow jest; w 9 wierszach: bez Allow, w tym miejscu terminal.
  @Test func szescWierszyAllowDziewiecTerminal() throws {
    let six = WidgetPermission(tool: "", command: (1...6).map { "step-\($0)" }.joined(separator: "\n"), requestId: "rq_6")
    let o6 = try #require(open(permission: six))
    let c6 = try #require(o6.command)
    #expect(c6.fullyShown && c6.lines.count == 6 && o6.commandLines == 6 && WidgetOpenCard.approveAction(c6) == .allow)
    let nine = WidgetPermission(tool: "", command: (1...9).map { "step-\($0)" }.joined(separator: "\n"), requestId: "rq_9")
    let o9 = try #require(open(permission: nine))
    let c9 = try #require(o9.command)
    #expect(!c9.fullyShown && o9.commandLines == 8 && WidgetOpenCard.approveAction(c9) == .terminal)
    #expect(WidgetOpenCard.approveTitle(c9) == "Open terminal" && WidgetOpenCard.route("↵", open: o9, command: c9) == .terminal)
  }

  // MARK: dodatek dyktowania

  /// Mikrofon i dyktowanie odpowiedzi w karcie tylko z dodatkiem dyktowania; bez niego karta go nie ma.
  @Test func mikrofonTylkoZDyktowaniem() throws {
    let off = try #require(open(question: q3))
    #expect(!off.card.dictation && !off.card.footer)
    let on = try #require(open(question: q3, dictation: true))
    #expect(on.card.dictation && on.card.footer)
    var multi = q3
    multi.multi = true
    #expect(try #require(open(question: multi, dictation: true)).card.dictation == false)
  }

  /// Legendy klawiszy wyłączone (domyślnie): treść karty bez linii klawiszy; z legendami treść rośnie o tę linię.
  @Test func liniaKlawiszyTylkoZLegendami() throws {
    var a = WidgetAgent(id: "docs", name: "Docs", group: "needs", lastActive: now - 60_000, inPlugin: true)
    a.permission = shortCmd
    var s = AgentsSnapshot(now: now, agents: [a])
    s.mine = WidgetMine(visible: ["docs"], others: [])
    var r3 = WidgetR3Context()
    r3.listWidth = 354
    let i = WidgetInteraction(mode: .open("docs"))
    let off = WidgetLines.body(model: WidgetModel(snapshot: s), interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false)
    r3.keyHints = true
    let on = WidgetLines.body(model: WidgetModel(snapshot: s), interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false)
    #expect(!off.hints && on.hints && on.height == off.height + WidgetLineLayout.keysBlock)
  }

  // MARK: zgoda tylko na to, co widać

  /// Polecenie w dwóch wierszach po 44 znaki (blok polecenia karty R2 318 pt przy liście 354 pt): Allow jest, `↵` zatwierdza, karta liczy dwa wiersze.
  @Test func zgodaNaCalePolecenie() throws {
    let o = try #require(open(permission: shortCmd))
    let c = try #require(o.command)
    #expect(c.fullyShown && c.lines.count == 2 && o.commandLines == 2)
    #expect(c.lines.joined() == "Bash " + shortCmd.command, "żaden znak nie ginie przy łamaniu")
    #expect(WidgetOpenCard.approveTitle(c) == "Allow")
    #expect(WidgetOpenCard.route("↵", open: o, command: c) == .allow)
    #expect(WidgetOpenCard.route("⌘⌫", open: o, command: c) == .deny)
  }

  /// Dłuższe niż osiem wierszy: cięcie w środku, pełna treść w dymku, a zamiast Allow — terminal (`↵` też).
  @Test func dluzszePolecenieOdsylaDoTerminala() throws {
    let long = WidgetPermission(tool: "Bash", command: String(repeating: "echo step && ", count: 40) + "echo done", requestId: "rq_3")
    let o = try #require(open(permission: long))
    let c = try #require(o.command)
    #expect(!c.fullyShown && c.lines.count == 8 && c.lines[7].hasPrefix("…") && c.full == "Bash " + long.command)
    #expect(c.lines[7].hasSuffix("echo done"), "koniec polecenia widać po cięciu")
    #expect(WidgetOpenCard.approveTitle(c) == "Open terminal")
    #expect(WidgetOpenCard.route("↵", open: o, command: c) == .terminal)
    #expect(WidgetOpenCard.route("⌘⌫", open: o, command: c) == .deny, "odmowa zostaje")
  }

  /// Usługa przycięła polecenie (`truncated`) albo w poleceniu są znaki, których nie widać: bez Allow, choć mieści się.
  @Test func przycietePrzezUslugeAlboNiewidoczneZnakiBezAllow() throws {
    var cut = shortCmd
    cut.truncated = true
    let o1 = try #require(open(permission: cut))
    #expect(o1.command?.fullyShown == false && WidgetOpenCard.route("↵", open: o1, command: o1.command) == .terminal)
    for hidden in ["\u{202E}", "\u{200B}", "\u{0007}", "\r", "\u{2066}"] {
      let p = WidgetPermission(tool: "Bash", command: "rm -rf build\(hidden)/tmp", requestId: "rq_4")
      let o = try #require(open(permission: p))
      #expect(o.command?.fullyShown == false, "znak U+\(String(hidden.unicodeScalars.first!.value, radix: 16))")
      #expect(o.command?.lines.joined().contains("\u{FFFD}") == true, "niewidoczny znak jest na karcie widoczny")
      #expect(WidgetOpenCard.route("↵", open: o, command: o.command) == .terminal)
    }
    // Nowa linia i tabulator są widoczne: wiersz i odstęp.
    let nl = try #require(open(permission: WidgetPermission(tool: "Bash", command: "cd web\n\tnpm test", requestId: "rq_5")))
    #expect(nl.command?.fullyShown == true && nl.command?.lines == ["Bash cd web", " npm test"])
  }

  /// Bez polecenia z budowy treści (karta złożona gdzie indziej) `↵` nie zatwierdza.
  @Test func bezPoleceniaEnterNieZatwierdza() throws {
    let o = try #require(open(permission: shortCmd))
    #expect(WidgetOpenCard.route("↵", open: o, command: nil) == .terminal)
  }

  /// Wiersze w kolumnach kroju mono, nie w znakach: znak szeroki to dwie kolumny, emoji trzy, znaki łączone jeden znak.
  /// Każdy wiersz mieści się w 44 kolumnach; polecenie, które w kolumnach nie mieści się w ośmiu wierszach, nie ma Allow.
  @Test(arguments: [
    // (polecenie, wierszy, widać całe)
    (String(repeating: "a", count: 39), 1, true),                     // „Bash ” + 39 = 44 kolumny: jeden wiersz
    (String(repeating: "a", count: 40), 2, true),                     // 45 kolumn: dwa wiersze
    (String(repeating: "注", count: 30), 3, true),                     // „Bash ” · 22 znaki (44 kolumny) · 8
    (String(repeating: "注", count: 44), 3, true),                     // „Bash ” · 22 · 22
    (String(repeating: "注", count: 45), 4, true),                     // cztery wiersze: całe
    (String(repeating: "注", count: 200), 8, false),                   // ponad osiem wierszy: cięcie w środku
    ("echo " + String(repeating: "😀", count: 12), 2, true),           // 10 + 36 kolumn
    ("echo " + String(repeating: "👍🏽", count: 40), 4, true),          // emoji z modyfikatorem = jeden znak, trzy kolumny
    ("echo " + String(repeating: "👍🏽", count: 120), 8, false),
    (String(repeating: "e\u{301}", count: 39), 1, true),              // litera z akcentem łączonym: jedna kolumna
    ("ls " + String(repeating: "注释", count: 20) + " && curl x", 4, true),
    ("ls " + String(repeating: "注释", count: 90) + " && curl x", 8, false),
  ])
  func wierszeWKolumnach(_ cmd: String, _ lines: Int, _ whole: Bool) throws {
    let p = WidgetPermission(tool: "Bash", command: cmd, requestId: "rq_w")
    let o = try #require(open(permission: p))
    let c = try #require(o.command)
    #expect(c.lines.count == lines, "\(cmd.prefix(12)): \(c.lines.count) wierszy")
    #expect(c.fullyShown == whole)
    for l in c.lines { #expect(WidgetOpenCard.cells(Substring(l)) <= 44, "wiersz \(l) szerszy niż 44 kolumny") }
    if whole { #expect(c.lines.joined() == "Bash " + cmd, "żaden znak nie ginie") }
    #expect(WidgetOpenCard.route("↵", open: o, command: c) == (whole ? .allow : .terminal))
  }

  /// Pomiar prawdziwym krojem ma ostatnie słowo: wiersz szerszy od miejsca (krój zastępczy, nieznane pismo) odbiera
  /// Allow, a nieznana szerokość wiersza też. Mieszczący się wiersz zostawia Allow.
  @Test func pomiarKrojemOdbieraAllow() throws {
    let o = try #require(open(permission: shortCmd))
    let c = try #require(o.command)
    #expect(c.lineWidth == 318)
    let fits = WidgetOpenCard.verified(c) { CGFloat($0.count) * 7.2 }
    #expect(fits.fullyShown && WidgetOpenCard.approveAction(fits) == .allow)
    let wide = WidgetOpenCard.verified(c) { CGFloat($0.count) * 7.42 }
    #expect(!wide.fullyShown && WidgetOpenCard.approveAction(wide) == .terminal && WidgetOpenCard.approveTitle(wide) == "Open terminal")
    #expect(WidgetOpenCard.route("↵", open: o, command: wide) == .terminal)
    var unknown = c
    unknown.lineWidth = nil
    #expect(!WidgetOpenCard.verified(unknown) { _ in 1 }.fullyShown)
    // Szersza kolumna kroju zastępczego: mniej znaków w wierszu, więc wiersz dalej się mieści.
    let sf = WidgetOpenCard.command(shortCmd, listWidth: 332, cellWidth: 7.42)
    #expect(sf.lines.allSatisfy { CGFloat($0.count) * 7.42 <= 318 } && sf.fullyShown)
  }

  /// Strażnik lewego przycisku: Allow tylko przy całym poleceniu; przy niepełnym terminal, bez polecenia terminal.
  @Test func strażnikPrzyciskuAllow() throws {
    let long = WidgetPermission(tool: "Bash", command: String(repeating: "echo step && ", count: 40), requestId: "rq_3")
    let full = try #require(open(permission: shortCmd)?.command)
    let partial = try #require(open(permission: long)?.command)
    #expect(WidgetOpenCard.approveAction(full) == .allow)
    #expect(WidgetOpenCard.approveAction(partial) == .terminal && WidgetOpenCard.approveTitle(partial) == "Open terminal")
    #expect(WidgetOpenCard.approveAction(nil) == .terminal)
  }

  /// Zgoda Codexa dla polecenia uciętego przez usługę: zamiast polecenia jedno zdanie w jednym wierszu, lewego
  /// przycisku nie ma (Allow nierysowane), `↵` nie zatwierdza, Deny i `open terminal` zostają.
  @Test func zgodaCodexaUcietaBezAllow() throws {
    var p = shortCmd
    p.truncated = true
    p.answerInCodex = true
    let o = try #require(open(permission: p))
    let c = try #require(o.command)
    #expect(c.answerInCodex && !c.fullyShown && c.lines == [WidgetPermission.tooLongCodexText] && o.commandLines == 1)
    #expect(c.full == "Bash " + shortCmd.command, "całość w dymku")
    #expect(WidgetOpenCard.approveAction(c) == nil && WidgetOpenCard.approveTitle(c) == nil)
    #expect(WidgetOpenCard.route("↵", open: o, command: c) == .terminal)
    #expect(WidgetOpenCard.route("⌘⌫", open: o, command: c) == .deny)
    #expect(WidgetOpenCard.keyLine(o, command: c).right.map(\.word) == ["open terminal"])
    #expect(WidgetOpenCard.verified(c) { _ in 0 }.fullyShown == false)
  }

  // MARK: uzbrojenie karty

  /// Karta rozłożona kliknięciem jest uzbrojona od razu. Inna treść pod kursorem (następna prośba tego agenta, inny
  /// agent, karta po zniknięciu) zeruje zegar: przez 450 ms ani klik, ani `↵`, ani cyfra nie trafiają w nową kartę.
  /// Akcja na innym wierszu nie czeka, a ta sama karta po przeliczeniu (np. w trakcie wysyłki) zegara nie zeruje.
  @Test func zmianaKartyPodKursoremZerujeUzbrojenie() throws {
    let a = WidgetOpenCard.identity(open(permission: shortCmd))
    var next = shortCmd
    next.requestId = "rq_9"
    next.command = "rm -rf build"
    let b = WidgetOpenCard.identity(open(permission: next))
    let q = WidgetOpenCard.identity(open(question: q3))
    #expect(a != nil && a != b && a != q)
    #expect(WidgetOpenCard.identity(open(permission: shortCmd, send: .sending(option: 1))) == a, "wysyłka to ta sama karta")

    var arm = WidgetOpenCardArm()
    arm.observe(a, nowMs: 1_000, byClick: true)
    #expect(arm.armed(rowId: "docs", nowMs: 1_000), "rozłożona kliknięciem: od razu")
    let same = arm.observe(a, nowMs: 1_100)
    #expect(!same, "ta sama karta nie zeruje zegara")
    #expect(arm.armed(rowId: "docs", nowMs: 1_100))
    let changed = arm.observe(b, nowMs: 2_000)
    #expect(changed, "następna prośba pod kursorem to nowa karta")
    #expect(!arm.armed(rowId: "docs", nowMs: 2_000) && !arm.armed(rowId: "docs", nowMs: 2_449))
    #expect(arm.armed(rowId: "api", nowMs: 2_000), "akcja na innym wierszu nie czeka")
    #expect(arm.armed(rowId: "docs", nowMs: 2_450))
    arm.observe(q, nowMs: 3_000)
    #expect(!arm.armed(rowId: "docs", nowMs: 3_100), "pytanie w miejscu zgody")
    arm.observe(nil, nowMs: 4_000)
    arm.observe(q, nowMs: 4_010)
    #expect(!arm.armed(rowId: "docs", nowMs: 4_100), "karta, która wróciła pod kursor bez kliknięcia")
    // Ta sama droga, którą idzie klik i klawisz w kontrolerze: uzbrojenie samoczynnej linii i karty naraz.
    #expect(!(WidgetAutoOpen.armed(shownAtMs: nil, now: 4_100) && arm.armed(rowId: "docs", nowMs: 4_100)))
  }

  // MARK: klawisze i linia klawiszy

  /// Pytanie: cyfry 1–3 wybierają opcję, `↵` podświetloną (pierwszą), cyfra spoza opcji nic, `⌘D` głos, `esc` odkłada.
  @Test func pytanieCyfryEnterGlosEsc() throws {
    let o = try #require(open(question: q3))
    #expect(["1", "2", "3"].map { WidgetOpenCard.route($0, open: o) } == [.option(0), .option(1), .option(2)])
    #expect(WidgetOpenCard.route("4", open: o) == .none && WidgetOpenCard.route("9", open: o) == .none)
    #expect(WidgetOpenCard.route("↵", open: o) == .option(0))
    #expect(WidgetOpenCard.route("⌘D", open: o) == .speak)
    #expect(WidgetOpenCard.route("esc", open: o) == .later)
    #expect(WidgetOpenCard.route("⌘⌫", open: o) == .none, "w pytaniu nie ma odmowy")
    #expect(WidgetOpenCard.keyLine(o).left.map(\.key) == ["1–3", "↵", "esc"] && WidgetOpenCard.keyLine(o).right.map(\.key) == ["⌘D"])
    #expect(WidgetOpenCard.keyLine(o).left[1].word == "Markdown", "słowo przy ↵ to opcja, którą ↵ wyśle")
  }

  /// Zgoda: `esc` odkłada i nigdy nie odmawia; cyfry nic nie robią.
  @Test func zgodaEscNieOdmawia() throws {
    let o = try #require(open(permission: shortCmd))
    #expect(WidgetOpenCard.route("esc", open: o, command: o.command) == .later)
    #expect(WidgetOpenCard.route("1", open: o, command: o.command) == .none)
    #expect(WidgetOpenCard.route("⌘D", open: o, command: o.command) == .none)
  }

  /// Powtórzenie przytrzymanego klawisza nic nie robi — ani zgody, ani odpowiedzi, ani odmowy.
  @Test func powtorzenieKlawiszaNicNieWysyla() throws {
    let p = try #require(open(permission: shortCmd))
    let q = try #require(open(question: q3))
    for k in ["↵", "⌘⌫", "esc", "1"] {
      #expect(WidgetOpenCard.route(k, open: p, command: p.command, isRepeat: true) == .none)
      #expect(WidgetOpenCard.route(k, open: q, isRepeat: true) == .none)
    }
  }

  /// W trakcie wysyłki i po odpowiedzi klawisze nie wysyłają drugi raz; `esc` dalej odkłada.
  @Test func wTrakcieWysylkiTylkoEsc() throws {
    for s in [WidgetSendState.sending(option: 1), .sent(option: 1)] {
      let p = try #require(open(permission: shortCmd, send: s))
      #expect(WidgetOpenCard.route("↵", open: p, command: p.command) == .none)
      #expect(WidgetOpenCard.route("⌘⌫", open: p, command: p.command) == .none)
      #expect(WidgetOpenCard.route("esc", open: p, command: p.command) == .later)
      let q = try #require(open(question: q3, send: s))
      #expect(WidgetOpenCard.route("2", open: q) == .none && WidgetOpenCard.route("↵", open: q) == .none)
      #expect(WidgetOpenCard.route("⌘D", open: q) == .none)
    }
    // Nieudana wysyłka: można spróbować jeszcze raz.
    let failed = try #require(open(permission: shortCmd, send: .failed("Not sent")))
    #expect(WidgetOpenCard.route("↵", open: failed, command: failed.command) == .allow)
  }

  /// Klawisze fizyczne: cyfry z rzędu i z klawiatury numerycznej, `↵` i Enter, `⌘⌫`, `⌘D`, `esc`; `⌘` z cyfrą i sam
  /// Backspace nic nie znaczą.
  @Test func klawiszeFizyczne() {
    #expect(WidgetOpenCard.keyName(keyCode: 18, command: false) == "1" && WidgetOpenCard.keyName(keyCode: 25, command: false) == "9")
    #expect(WidgetOpenCard.keyName(keyCode: 83, command: false) == "1" && WidgetOpenCard.keyName(keyCode: 92, command: false) == "9")
    #expect(WidgetOpenCard.keyName(keyCode: 36, command: false) == "↵" && WidgetOpenCard.keyName(keyCode: 76, command: false) == "↵")
    #expect(WidgetOpenCard.keyName(keyCode: 36, command: true) == nil, "⌘↵ nie zatwierdza")
    #expect(WidgetOpenCard.keyName(keyCode: 51, command: true) == "⌘⌫" && WidgetOpenCard.keyName(keyCode: 51, command: false) == nil)
    #expect(WidgetOpenCard.keyName(keyCode: 2, command: true) == "⌘D" && WidgetOpenCard.keyName(keyCode: 2, command: false) == nil)
    #expect(WidgetOpenCard.keyName(keyCode: 53, command: false) == "esc")
    #expect(WidgetOpenCard.keyName(keyCode: 18, command: true) == nil)
  }

  /// Wybór wielokrotny: klawisze nie wysyłają (zaznacza się kliknięciem), `send N` w linii klawiszy wysyła zaznaczone.
  @Test func wyborWielokrotny() throws {
    var multi = q3
    multi.multi = true
    let o = try #require(open(question: multi))
    #expect(WidgetOpenCard.route("1", open: o) == .none && WidgetOpenCard.route("↵", open: o) == .none)
    #expect(WidgetOpenCard.route("send 2", open: o, picked: 2) == .sendPicked)
    #expect(WidgetOpenCard.route("send 2", open: o, picked: 0) == .none)
    #expect(WidgetOpenCard.keyLine(o, picked: 2).left.first?.word == "send 2")
  }

  /// Pytanie do przeczytania (odpowiedź w terminalu): klawisze nie odpowiadają, `↵` otwiera terminal.
  @Test func pytanieDoPrzeczytania() throws {
    var t = q3
    t.steps = 2
    let o = try #require(open(question: t))
    #expect(WidgetOpenCard.route("1", open: o) == .none && WidgetOpenCard.route("↵", open: o) == .terminal)
  }

  // MARK: fokus klawiatury

  /// Skorupa bierze klawiaturę dopiero, gdy kursor stoi w rozłożonej karcie od 450 ms; bez karty albo bez kursora — nigdy.
  @Test func klawiaturaPoUzbrojeniu() {
    #expect(!WidgetOpenCard.takesKeyboard(card: true, cursorSinceMs: 1_000, nowMs: 1_449))
    #expect(WidgetOpenCard.takesKeyboard(card: true, cursorSinceMs: 1_000, nowMs: 1_450))
    #expect(!WidgetOpenCard.takesKeyboard(card: true, cursorSinceMs: nil, nowMs: 99_999), "karta, która przyszła sama")
    #expect(!WidgetOpenCard.takesKeyboard(card: false, cursorSinceMs: 1_000, nowMs: 99_999))
  }

  // MARK: podpowiedzi klawiszy

  /// Skróty widać tylko przy fokusie klawiatury skorupy. Bez niego (panel wcięcia dziś klawiatury nie bierze) przyciski
  /// mają same słowa, a linia klawiszy tylko pozycje działające kliknięciem, bez znaków klawiszy; każda z nich klikiem
  /// idzie trasą swojego klawisza. Z fokusem: kadr B7 (`Allow ↵`, `Deny ⌘⌫`, `1–3 pick · ↵ Markdown`).
  @Test(arguments: [
    (true, false, "↵", "⌘⌫", "esc later|open terminal"),
    (false, false, nil, nil, "later|open terminal"),
    (true, true, "↵", "⌘⌫", "1–3 pick|↵ Markdown|esc later|⌘D speak"),
    (false, true, nil, nil, "later|speak"),
  ] as [(Bool, Bool, String?, String?, String)])
  func podpowiedziTylkoPrzyKlawiaturze(_ keyed: Bool, _ isQuestion: Bool, _ approveKey: String?, _ denyKey: String?,
                                       _ line: String) throws {
    let o = try #require(isQuestion ? open(question: q3) : open(permission: shortCmd))
    let h = WidgetOpenCard.hints(o, command: o.command, keyed: keyed)
    #expect(h.approveKey == approveKey && h.denyKey == denyKey, "skróty w przyciskach (keyed \(keyed))")
    #expect(h.line.text == line, "linia klawiszy (keyed \(keyed))")
    if !keyed {
      #expect((h.line.left + h.line.right).allSatisfy { $0.key.isEmpty }, "bez znaków klawiszy")
      let routes = (h.line.left + h.line.right).map { WidgetOpenCard.route(h.name($0), open: o, command: o.command) }
      #expect(routes == (isQuestion ? [.later, .speak] : [.later, .terminal]), "klik w pozycję działa jak dotąd")
    }
  }
}

@Suite("Karta pod wcięciem · najpilniejszy po najechaniu")
struct KartaNajpilniejszegoTests {
  /// Najechanie otwiera kartę agenta, który czeka na odpowiedź we wcięciu (pytanie albo zgoda), a nie pracującego;
  /// bez nikogo czekającego zostaje lista.
  @Test func najpilniejszyZPytaniemAlboZgoda() {
    var ask = WidgetAgent(id: "docs", name: "Docs", group: "needs", lastActive: now - 60_000, inPlugin: true)
    ask.question = q3
    let work = WidgetAgent(id: "main", name: "Main", group: "working", lastActive: now - 1_000, inPlugin: true)
    var s = AgentsSnapshot(now: now, agents: [work, ask])
    s.mine = WidgetMine(visible: ["main", "docs"], others: [])
    let m = WidgetModel(snapshot: s)
    #expect(WidgetLines.urgentCard(model: m, interaction: WidgetInteraction(), follow: nil, r3: WidgetR3Context()) == "docs")
    var calm = AgentsSnapshot(now: now, agents: [work])
    calm.mine = WidgetMine(visible: ["main"], others: [])
    #expect(WidgetLines.urgentCard(model: WidgetModel(snapshot: calm), interaction: WidgetInteraction(), follow: nil,
                                   r3: WidgetR3Context()) == nil)
  }

  /// Lista po najechaniu: najpilniejszy stoi w liście jako karta, pracujący wiersz pod nim, wysokość liczy kartę.
  @Test func kartaWLiscieZWierszamiPodSpodem() throws {
    var ask = WidgetAgent(id: "docs", name: "Docs", group: "needs", lastActive: now - 60_000, inPlugin: true)
    ask.question = q3
    let work = WidgetAgent(id: "main", name: "Main", group: "working", lastActive: now - 1_000, inPlugin: true)
    var s = AgentsSnapshot(now: now, agents: [work, ask])
    s.mine = WidgetMine(visible: ["main", "docs"], others: [])
    let b = WidgetLines.body(model: WidgetModel(snapshot: s), interaction: WidgetInteraction(), link: .up, follow: nil,
                             r3: WidgetR3Context(), keepOpen: false)
    #expect(b.mode == .lines && b.lines.map(\.id) == ["docs", "main"] && b.inlineCardId == "docs")
    let card = try #require(b.open)
    guard case .question = card.content else { Issue.record("brak karty pytania"); return }
    #expect(card.card.options.count == 3)
    #expect(b.height == WidgetLineLayout.listHeight(rows: [2 * WidgetLineLayout.inlineCardGap + card.card.card, WidgetLineLayout.listRow], title: false))
  }
}
