// Droga klawiszy lewej powierzchni odpowiedzi (`GlaukaReplyRows.route`, `ownFocused`, `sendAsShownEnabled`, `moved`):
// które pozycje linii klawiszy i skróty trafiają do szkicu do agenta na innym Macu (`OwnDesk`), a które do karty
// Glauki. Stany: karta odłożona, start agenta, szkic do innego Maca wybrany i niewybrany, fokus w wierszu pytania,
// maska. Bez szkicu do innego Maca trasa, linia klawiszy i ich widoczna część są takie same jak przed jego dodaniem.
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaReplyRouteTests {
  typealias K = GlaukaSurface.Key

  private let mini = OwnAddressee(peerId: "peer_0000000000000001", mac: "mini", sid: "sid-1", agent: "Deploy")
  private var own: OwnDraft { OwnDraft(addressee: mini, text: "Pull main", reach: .idle) }
  private var masked: OwnDraft {
    var o = own
    o.phase = .masked
    return o
  }

  private var sendCard: ConfirmCard {
    .send(planId: "p", deliveries: [
      CommanderDelivery(agentId: "a1", agentName: "Landing", prompt: "Cut the sign-up form"),
      CommanderDelivery(agentId: "a2", agentName: "Deck", prompt: "Update slide 6"),
    ], phase: .ready)
  }
  private var startCard: ConfirmCard {
    .start(CommanderSpawn(project: "/w", projectLabel: "web-app", prompt: "Fix the header", provider: "claude"), phase: .ready)
  }

  private func state(_ card: ConfirmCard?, parked: Bool = false) -> BubbleState {
    var s = BubbleState(text: "Two drafts.", card: card)
    s.parked = parked
    return s
  }

  /// Lista tak, jak składa ją widok (`syncList`): szkice z karty i szkic do innego Maca na końcu.
  private func list(_ card: ConfirmCard?, own: OwnDraft?) -> GlaukaDraftList {
    (card.map { GlaukaDraftList.from($0) } ?? GlaukaDraftList()).adding(own: own)
  }

  private func selectingOwn(_ l: GlaukaDraftList) -> GlaukaDraftList {
    var l = l
    l.select(id: GlaukaDraftList.ownId)
    return l
  }

  // MARK: karta odłożona

  /// Odłożona karta, a na liście wybrany szkic do innego Maca (którego wtedy nie widać): `↵ open` otwiera kartę,
  /// `esc` zamyka odłożoną kartę, nic nie idzie do szkicu do mini.
  @Test func parkedCardKeysGoToGlauka() {
    let s = state(sendCard, parked: true)
    let l = selectingOwn(list(sendCard, own: own))
    #expect(l.ownSelected)
    #expect(!GlaukaReplyRows.ownFocused(state: s, list: l, own: own, askFocus: false))
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: l, own: own) == GlaukaDraftList.parkedKeys)
    #expect(GlaukaReplyRows.route(K("↵", "open"), state: s, list: l, own: own, askFocus: false) == .glauka(.open))
    #expect(GlaukaReplyRows.route(K("⌘⌫", "discard"), state: s, list: l, own: own, askFocus: false) == .glauka(.cancel))
    #expect(GlaukaReplyRows.route(K("esc", ""), state: s, list: l, own: own, askFocus: false) == .glauka(.cancel))
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: l, own: masked, askFocus: false))
    // Wiersz odłożonej karty pokazuje szkic Glauki, nie szkic do mini.
    #expect(GlaukaReplyRows.parkedItem(l)?.name == "Landing")
  }

  /// Przy odłożonej karcie `↓` nie wybiera szkicu do innego Maca.
  @Test func parkedArrowsSkipOwn() {
    let s = state(sendCard, parked: true)
    var l = list(sendCard, own: own)
    l = GlaukaReplyRows.moved(l, by: 1, state: s)
    #expect(l.current?.name == "Deck")
    l = GlaukaReplyRows.moved(l, by: 1, state: s)
    #expect(l.current?.name == "Deck" && !l.ownSelected)
    // Po otwarciu karty `↓` dochodzi do szkicu do mini.
    l = GlaukaReplyRows.moved(l, by: 1, state: state(sendCard))
    #expect(l.ownSelected)
  }

  // MARK: karta startu agenta

  /// Start agenta i szkic do innego Maca: bez wyboru klawisze idą do startu; po `↓` do szkicu do mini, który wtedy
  /// jest wybrany, a linia klawiszy jest jego.
  @Test func startCardAndOwnDraft() {
    let s = state(startCard)
    var l = list(startCard, own: own)
    #expect(!GlaukaReplyRows.ownFocused(state: s, list: l, own: own, askFocus: false))
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: l, own: own).text == "↵ start|↑↓ 1/2|⇥ Glauka|⌘C copy|esc|⌘D speak")
    #expect(GlaukaReplyRows.route(K("↵", "start"), state: s, list: l, own: own, askFocus: false) == .glauka(.confirm))
    #expect(GlaukaReplyRows.route(K("esc", ""), state: s, list: l, own: own, askFocus: false) == .glauka(.park))
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: l, own: masked, askFocus: false))
    l = GlaukaReplyRows.moved(l, by: 1, state: s)
    #expect(GlaukaReplyRows.ownFocused(state: s, list: l, own: own, askFocus: false))
    #expect(GlaukaReplyRows.keys(state: s, now: 0, list: l, own: own) == own.keys(counter: "2/2"))
    #expect(GlaukaReplyRows.route(K("↵", own.enterWord), state: s, list: l, own: own, askFocus: false) == .own(.enter))
    #expect(GlaukaReplyRows.route(K("esc", ""), state: s, list: l, own: own, askFocus: false) == .own(.escape))
  }

  // MARK: szkic do innego Maca wybrany i niewybrany

  @Test func ownSelectedOrNot() {
    let s = state(sendCard)
    let glauka = list(sendCard, own: own)
    let mine = selectingOwn(glauka)
    for k in [K("↵", "send"), K("⌘C", "copy"), K("⌘D", "speak"), K("esc", "")] {
      #expect(GlaukaReplyRows.route(k, state: s, list: mine, own: own, askFocus: false) == GlaukaReplyRows.ownAction(k).map { .own($0) })
    }
    #expect(GlaukaReplyRows.route(K("↵", "send"), state: s, list: glauka, own: own, askFocus: false) == .glauka(.confirm))
    #expect(GlaukaReplyRows.route(K("esc", ""), state: s, list: glauka, own: own, askFocus: false) == .glauka(.park))
    #expect(GlaukaReplyRows.route(K("⌘C", "copy"), state: s, list: glauka, own: own, askFocus: false) == .glauka(.copy))
    // `⇥` i `↑↓` należą do powierzchni w obu przypadkach.
    for l in [glauka, mine] {
      #expect(GlaukaReplyRows.route(K("⇥", "Glauka"), state: s, list: l, own: own, askFocus: false) == .glauka(.toggleAsk))
      #expect(GlaukaReplyRows.route(K("↑↓", "1/3"), state: s, list: l, own: own, askFocus: false) == .glauka(.cycle))
    }
    // Zdanie stanu w miejscu klawisza nie jest przyciskiem.
    #expect(GlaukaReplyRows.route(K("", "could not send"), state: s, list: mine, own: own, askFocus: false) == GlaukaReplyRoute.none)
    // Sam szkic do innego Maca (bez karty Glauki) ma fokus.
    #expect(GlaukaReplyRows.ownFocused(state: BubbleState(text: ""), list: list(nil, own: own), own: own, askFocus: false))
  }

  // MARK: kursor na lewej powierzchni

  /// Fokus jednej powierzchni naraz: przy klawiaturze na liście po prawej nic po lewej nie ma kursora (ani szkic do
  /// innego Maca, ani wiersz pytania, ani szkic Glauki). Bez niej (także bez flagi Multiplayera, gdy listy nie ma)
  /// kursor jest dokładnie tam, gdzie widok rysował go przed listą: szkic do innego Maca bez karty z `!askFocus`, przy
  /// karcie z `ownFocused`, znak wiersza pytania zawsze miedziany, prompt wybranego szkicu Glauki z `!askFocus` (także
  /// karta w fazie wysyłki, bez szkicu do innego Maca).
  @Test func cursorNowhereWhileListHasFocus() {
    let alone = BubbleState(text: "")
    let s = state(sendCard)
    let sending = state(.send(planId: "p", deliveries: [CommanderDelivery(agentId: "a1", agentName: "Landing", prompt: "Cut")],
                              phase: .working))
    func c(_ own: Bool, _ draft: Bool) -> GlaukaLeftCursor { GlaukaLeftCursor(own: own, ask: true, draft: draft) }
    let cases: [(BubbleState, GlaukaDraftList, OwnDraft?, Bool, GlaukaLeftCursor)] = [
      (alone, list(nil, own: own), own, false, c(true, true)),
      (alone, list(nil, own: own), own, true, c(false, false)),
      (alone, list(nil, own: nil), nil, false, c(false, true)),
      (alone, list(nil, own: nil), nil, true, c(false, false)),
      (s, list(sendCard, own: own), own, false, c(false, true)),
      (s, selectingOwn(list(sendCard, own: own)), own, false, c(true, true)),
      (s, selectingOwn(list(sendCard, own: own)), own, true, c(false, false)),
      (s, list(sendCard, own: nil), nil, false, c(false, true)),
      (state(startCard), list(startCard, own: own), own, false, c(false, true)),
      (sending, list(sending.card, own: nil), nil, false, c(false, true)),
      (sending, list(sending.card, own: nil), nil, true, c(false, false)),
    ]
    for (st, l, o, ask, want) in cases {
      #expect(GlaukaReplyRows.cursor(state: st, list: l, own: o, askFocus: ask, elsewhere: false) == want)
      #expect(GlaukaReplyRows.cursor(state: st, list: l, own: o, askFocus: ask, elsewhere: true) == .none)
    }
    // Karta w fazie wysyłki bez szkicu do innego Maca: wybrany szkic Glauki ma kursor jak przed listą.
    #expect(GlaukaReplyRows.cursor(state: sending, list: list(sending.card, own: nil), own: nil, askFocus: false,
                                   elsewhere: false).draft)
  }

  /// Strażnik widoku odpowiedzi: wiersze szkicu do innego Maca, prompt szkicu Glauki i znak wiersza pytania biorą
  /// kursor z `GlaukaReplyRows.cursor` z fokusem listy po prawej (nie z samego `askFocus` czy `ownFocused`).
  @Test func replySurfaceCursorHonoursListFocus() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget")
    let src = try String(contentsOf: dir.appendingPathComponent("GlaukaLeftRows.swift"), encoding: .utf8)
      .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    #expect(src.contains("GlaukaReplyRows.cursor(state: state, list: list, own: own, askFocus: askFocus, elsewhere: elsewhere)"))
    #expect(src.contains("@Environment(\\.surfaceFocusElsewhere) private var elsewhere"))
    #expect(!src.contains("focused: !askFocus") && !src.contains("focused: ownFocused"), "wiersze szkicu tylko z cursor")
    #expect(!src.contains("cursor: !askFocus"))
    #expect(!src.contains(".foregroundStyle(WidgetUI.cu)"), "miedziany znak tylko przy kursorze")
  }

  // MARK: fokus w wierszu pytania

  @Test func askFocusGoesToGlauka() {
    let s = state(sendCard)
    let mine = selectingOwn(list(sendCard, own: masked))
    #expect(!GlaukaReplyRows.ownFocused(state: s, list: mine, own: masked, askFocus: true))
    #expect(GlaukaReplyRows.route(K("↵", "tell Glauka"), state: s, list: mine, own: masked, askFocus: true) == .glauka(.tell))
    #expect(GlaukaReplyRows.route(K("esc", ""), state: s, list: mine, own: masked, askFocus: true) == .glauka(.leaveAsk))
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: mine, own: masked, askFocus: true))
    let alone = BubbleState(text: "")
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: alone, list: list(nil, own: masked), own: masked, askFocus: true))
  }

  // MARK: maska i ⌘↵

  /// `⌘↵` wysyła zamaskowany tekst tylko przy pokazanej masce: fokus na szkicu do mini i faza `masked`.
  @Test func sendAsShownOnlyWithMaskShown() {
    let s = state(sendCard)
    let mine = selectingOwn(list(sendCard, own: masked))
    let glauka = list(sendCard, own: masked)
    #expect(GlaukaReplyRows.sendAsShownEnabled(state: s, list: mine, own: masked, askFocus: false))
    #expect(GlaukaReplyRows.route(K("⌘↵", "send as shown"), state: s, list: mine, own: masked, askFocus: false) == .own(.sendAsShown))
    // Fokus w szkicu Glauki: szkic do mini jest zwiniętym wierszem bez maski.
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: glauka, own: masked, askFocus: false))
    #expect(GlaukaReplyRows.route(K("⌘↵", "send as shown"), state: s, list: glauka, own: masked, askFocus: false) == GlaukaReplyRoute.none)
    // Bez maski (pisanie) nic.
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: selectingOwn(list(sendCard, own: own)), own: own, askFocus: false))
    // Sam szkic z maską.
    #expect(GlaukaReplyRows.sendAsShownEnabled(state: BubbleState(text: ""), list: list(nil, own: masked), own: masked, askFocus: false))
    // Bez szkicu do innego Maca `⌘↵` nic nie robi.
    #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: list(sendCard, own: nil), own: nil, askFocus: false))
    #expect(GlaukaReplyRows.route(K("⌘↵", ""), state: s, list: list(sendCard, own: nil), own: nil, askFocus: false) == GlaukaReplyRoute.none)
  }

  /// Powtórzenie przytrzymanego klawisza nie jest gestem: z linii klawiszy działa tylko `↑↓` (jak `MPKeyRoute`
  /// w panelu). Przytrzymany `⌘↵` przy pokazanej masce, `↵`, `esc` i `⌘⌫` nic nie robią.
  @Test func heldKeysActOnceLikePanel() {
    let s = state(sendCard)
    let mine = selectingOwn(list(sendCard, own: masked))
    for k in [K("⌘↵", "send as shown"), K("↵", "send"), K("esc", ""), K("⌘C", "copy"), K("⌘D", "speak"), K("⇥", "Glauka")] {
      #expect(GlaukaReplyRows.route(k, state: s, list: mine, own: masked, askFocus: false, isRepeat: true) == GlaukaReplyRoute.none,
              "\(k.key)")
    }
    #expect(GlaukaReplyRows.route(K("⌘↵", "send as shown"), state: s, list: mine, own: masked, askFocus: false, isRepeat: false)
            == .own(.sendAsShown))
    let parked = state(sendCard, parked: true)
    for k in [K("esc", ""), K("⌘⌫", "discard"), K("↵", "open")] {
      #expect(GlaukaReplyRows.route(k, state: parked, list: list(sendCard, own: nil), own: nil, askFocus: false, isRepeat: true)
              == GlaukaReplyRoute.none, "\(k.key)")
    }
    #expect(GlaukaReplyRows.route(K("↑↓", "1/3"), state: s, list: mine, own: masked, askFocus: false, isRepeat: true) == .glauka(.cycle))
    // MPKeyRoute w panelu połyka powtórzenie ⌘↵ tak samo.
    #expect(MPKeyRoute.of(MPKeyEvent(.enter, command: true, isRepeat: true), textField: false) == .swallow)
  }

  /// Powierzchnia samego szkicu do innego Maca: powtórzenie przytrzymanego klawisza nic nie robi (także `⌘C`, `⌘D`
  /// i `esc` bez szkicu, który zamyka powierzchnię); nowe naciśnięcie i klik działają.
  @Test func ownSurfaceHeldKeysActOnce() {
    for k in [K("⌘↵", "send as shown"), K("↵", "run on mini · no one is asked"), K("esc", ""), K("⌘C", "copy"),
              K("⌘D", "speak"), K("⇥", "Glauka")] {
      #expect(GlaukaReplyRows.ownSurfaceRoute(k, hasDraft: true, isRepeat: true) == GlaukaOwnSurfaceRoute.none, "\(k.key)")
      #expect(GlaukaReplyRows.ownSurfaceRoute(k, hasDraft: false, isRepeat: true) == GlaukaOwnSurfaceRoute.none, "\(k.key)")
    }
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("⌘↵", "send as shown"), hasDraft: true, isRepeat: false) == .own(.sendAsShown))
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("↵", "try again"), hasDraft: true, isRepeat: false) == .own(.enter))
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("⌘C", "copy"), hasDraft: true, isRepeat: false) == .own(.copy))
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("esc", "edit"), hasDraft: true, isRepeat: false) == .own(.escape))
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("", "could not send", tone: .failed), hasDraft: true, isRepeat: false)
            == GlaukaOwnSurfaceRoute.none, "zdanie stanu nie jest przyciskiem")
    // Bez szkicu (same linie po ↵): esc zamyka powierzchnię, ⌘D mówi, nic nie wysyła.
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("esc", ""), hasDraft: false, isRepeat: false) == .dismiss)
    #expect(GlaukaReplyRows.ownSurfaceRoute(K("⌘D", "speak"), hasDraft: false, isRepeat: false) == .own(.speak))
    for k in [K("⌘↵", "send as shown"), K("↵", "send"), K("⌘C", "copy")] {
      #expect(GlaukaReplyRows.ownSurfaceRoute(k, hasDraft: false, isRepeat: false) == GlaukaOwnSurfaceRoute.none, "\(k.key)")
    }
  }

  /// Strażnik źródeł: każdy przycisk i skrót, który wysyła, ponawia albo zdejmuje maskę szkicu do innego Maca, niesie
  /// `KeyGesture.isRepeat`, a `KeyGesture` czyta `isARepeat` tylko przy zdarzeniu klawisza.
  @Test func ownGesturesCarryKeyRepeat() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    let conv = try String(contentsOf: dir.appendingPathComponent("Widget/GlaukaConversationSurface.swift"), encoding: .utf8)
    let rows = try String(contentsOf: dir.appendingPathComponent("Widget/GlaukaLeftRows.swift"), encoding: .utf8)
    let store = try String(contentsOf: dir.appendingPathComponent("Multiplayer/OwnDraftStore.swift"), encoding: .utf8)
    // Ukryte przyciski ⌘↵: dwa szkicu i jeden zgody na odczyt pliku; ten ostatni idzie przez trasę z powtórzeniem klawisza.
    let cmdEnter = (conv + "\n" + rows).split(separator: "\n").filter { $0.contains(".keyboardShortcut(.return, modifiers: .command)") }
    #expect(cmdEnter.count == 3)
    #expect(conv.contains("Button(\"\") { press(\"⌘↵\") }.keyboardShortcut(.return, modifiers: .command)"))
    #expect(conv.contains("Button(\"\") { run(.init(\"⌘↵\", \"read once\")) }.keyboardShortcut(.return, modifiers: .command)"))
    #expect(conv.contains("switch GlaukaLinks.readRoute(k, isRepeat: isRepeat)"))
    // Powierzchnia samego szkicu: każdy skrót i klik przez jedną trasę z powtórzeniem klawisza.
    #expect(conv.contains("switch GlaukaReplyRows.ownSurfaceRoute(k, hasDraft: hasDraft, isRepeat: isRepeat)"))
    let ownShortcuts = String(conv[try #require(conv.range(of: "struct GlaukaOwnShortcuts")).lowerBound...])
    let buttons = ownShortcuts.split(separator: "\n").filter { $0.contains("Button(\"\")") }
    #expect(buttons.count == 4 && buttons.allSatisfy { $0.contains("{ press(\"") }, "\(buttons)")
    #expect(rows.contains("Button(\"\") { run(.init(\"⌘↵\", \"send as shown\")) }.keyboardShortcut(.return, modifiers: .command)"))
    #expect(rows.contains("let isRepeat = KeyGesture.isRepeat"))
    #expect(rows.contains("GlaukaReplyRows.route(k, state: state, list: list, own: own, askFocus: askFocus, isRepeat: isRepeat)"))
    // Każde wywołanie gestu szkicu w widokach niesie powtórzenie klawisza (od szkicu do innego Maca w rozmowie i od
    // powierzchni odpowiedzi; wcześniejsze widoki pętli Look mają własne akcje karty).
    let ownConv = try #require(conv.range(of: "// MARK: - szkic do agenta na innym Twoim Macu")).lowerBound
    let reply = try #require(rows.range(of: "struct GlaukaReplySurface")).lowerBound
    for src in [String(conv[ownConv...]), String(rows[reply...])] {
      for name in ["sendAsShown", "enter", "escape"] {
        for pre in ["actions.\(name)(", "a.\(name)(", "ownActions.\(name)("] {
          var rest = Substring(src)
          while let r = rest.range(of: pre) {
            let arg = rest[r.upperBound...].prefix { $0 != ")" }
            #expect(arg == "KeyGesture.isRepeat" || arg == "isRepeat", "\(pre)\(arg))")
            rest = rest[r.upperBound...]
          }
        }
      }
    }
    #expect(conv.contains(".onSubmit { actions.enter(KeyGesture.isRepeat) }"))
    #expect(conv.contains("e.type == .keyDown || e.type == .keyUp else { return false }\n    return e.isARepeat"))
    #expect(store.contains("self?.driver.sendAsShown(isRepeat: $0)") && store.contains("self?.driver.enter(isRepeat: $0)")
            && store.contains("self?.driver.escape(isRepeat: $0)"))
    // Fokus szkicu zgłaszany modelowi (maska pokazana na nowo po powrocie).
    #expect(rows.contains(".onChange(of: ownFocused) { _, f in ownActions.focus(f) }"))
    #expect(conv.contains(".onAppear { actions.focus(true) }"))
    #expect(store.contains("focus: { [weak self] in self?.driver.focus($0) }"))
    // Schowana postać jest tylko przezroczysta (widoki zostają): widoczność idzie do modelu osobno.
    let pet = try String(contentsOf: dir.appendingPathComponent("Widget/GlaukaPetView.swift"), encoding: .utf8)
    #expect(pet.contains(".opacity(shown ? 1 : 0)"))
    #expect(pet.contains(".onChange(of: shown) { _, s in own.screen(s) }"))
    #expect(store.contains("func screen(_ on: Bool) { driver.screen(on) }"))
  }

  /// Strażnik formy: szkic do innego Maca i powierzchnia odpowiedzi biorą odstępy z `SurfaceTokens`, bez stałych
  /// wymiarów obok tokenów (`.padding(.top, 6)`, `dotToName - 2`).
  @Test func ownSurfacesUseTokensOnly() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget")
    let conv = try String(contentsOf: dir.appendingPathComponent("GlaukaConversationSurface.swift"), encoding: .utf8)
    let rows = try String(contentsOf: dir.appendingPathComponent("GlaukaLeftRows.swift"), encoding: .utf8)
    let own = String(conv[try #require(conv.range(of: "// MARK: - szkic do agenta na innym Twoim Macu")).lowerBound...])
    let reply = String(rows[try #require(rows.range(of: "struct GlaukaReplySurface")).lowerBound...])
    let literal = try Regex(#"\.padding\(\.top, [0-9]|SurfaceTokens\.[a-zA-Z]+ [-+] [0-9]"#)
    for (name, src) in [("szkic do innego Maca", own), ("powierzchnia odpowiedzi", reply)] {
      for line in src.split(separator: "\n") where line.contains(literal) {
        Issue.record("\(name): stały wymiar obok tokenów: \(line.trimmingCharacters(in: .whitespaces))")
      }
    }
    #expect(own.contains("HStack(spacing: SurfaceTokens.dotToName)"))
    // Nazwa `mini › Deploy` w wierszu zwiniętym i wybranym ma formę wiersza adresata szkicu: `›` w `muted` 400.
    #expect(!reply.contains("\\($0) › \\(item.name)"), "nazwa z Makiem nie jest jednym tekstem 600")
    #expect(reply.contains("Text(verbatim: \" › \").foregroundColor(SurfaceUI.muted)"))
    #expect(reply.contains("nameText(item).font(WidgetUI.mono(12)).lineLimit(1).fixedSize()"))
    #expect(reply.contains("addressee(nameText(item), right: item.status"))
    #expect(own.contains("Text(verbatim: \" › \").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)"))
    #expect(SurfaceTokens.keyLineLift + SurfaceTokens.partGap == SurfaceTokens.keyLineTop)
  }

  // MARK: bez szkicu do innego Maca: jak przedtem

  /// Trasa widoku sprzed szkicu do innego Maca (`run` i `escape` w `GlaukaReplySurface`), przepisana jako wzorzec.
  private func legacy(_ k: K, state: BubbleState, askFocus: Bool) -> GlaukaReplyRoute {
    switch (k.key, k.word) {
    case ("⌘Z", _): return .glauka(.undo)
    case ("↵", NeedsClaude.install): return .glauka(.install)
    case ("↵", "open"): return .glauka(.open)
    case ("↵", "tell Glauka"), ("↵", "ask"): return .glauka(.tell)
    case ("↵", _): return .glauka(.confirm)
    case ("⌘⌫", _): return .glauka(.cancel)
    case ("⇥", _): return .glauka(.toggleAsk)
    case ("↑↓", _): return .glauka(.cycle)
    case ("⌘C", _): return .glauka(.copy)
    case ("⌘D", _): return .glauka(.speak)
    default:
      if askFocus { return .glauka(.leaveAsk) }
      if state.card != nil, !state.parked { return .glauka(.park) }
      return .glauka(.cancel)
    }
  }

  private var regressionStates: [(BubbleState, GlaukaDraftList, String)] {
    var needs = BubbleState(text: "")
    needs.needsClaude = true
    let undo = BubbleState(text: "Closed 2.", undo: UndoOffer(closeId: "c", count: 2, asked: 2, deadline: 5_000))
    var second = GlaukaDraftList.from(sendCard)
    second.move(1)
    return [
      (state(sendCard), GlaukaDraftList.from(sendCard), "↵ send|↑↓ 1/2|⇥ Glauka|⌘C copy|esc|⌘D speak"),
      (state(sendCard), second, "↵ send|↑↓ 2/2|⇥ Glauka|⌘C copy|esc|⌘D speak"),
      (state(sendCard, parked: true), GlaukaDraftList.from(sendCard), "↵ open|⌘⌫ discard|esc"),
      (state(startCard), GlaukaDraftList.from(startCard), "↵ start|⇥ Glauka|⌘C copy|esc|⌘D speak"),
      (state(startCard, parked: true), GlaukaDraftList.from(startCard), "↵ open|⌘⌫ discard|esc"),
      (undo, GlaukaDraftList(), "↵ ask|⌘Z undo|esc|4 s"),
      (BubbleState(text: "Done."), GlaukaDraftList(), "↵ ask|esc|⌘D speak"),
      (needs, GlaukaDraftList(), "↵ \(NeedsClaude.install)|esc"),
    ]
  }

  /// Bez szkicu do innego Maca: linia klawiszy, trasa każdej jej pozycji (i `esc`, `⌘Z`, `⌘⌫`, `⇥`), strzałki
  /// i widoczna część linii są takie same jak przed jego dodaniem.
  @Test func withoutOwnDraftNothingChanges() {
    for (s, l, line) in regressionStates {
      for ask in [false, true] {
        let keys = GlaukaReplyRows.keys(state: s, now: 1_000, list: l, askFocus: ask && s.card?.phase == .ready)
        if !ask { #expect(keys.text == line) }
        #expect(keys == GlaukaReplyRows.keys(state: s, now: 1_000, list: l, askFocus: ask && s.card?.phase == .ready, own: nil))
        let all = keys.left + keys.right + [K("esc", ""), K("⌘Z", "undo"), K("⌘⌫", "discard"), K("⇥", "Glauka"), K("↑↓", "")]
        for k in all where !k.key.isEmpty {
          #expect(GlaukaReplyRows.route(k, state: s, list: l, own: nil, askFocus: ask) == legacy(k, state: s, askFocus: ask),
                  "\(line) · \(k.key) \(k.word) · ask \(ask)")
        }
        #expect(!GlaukaReplyRows.ownFocused(state: s, list: l, own: nil, askFocus: ask))
        #expect(!GlaukaReplyRows.sendAsShownEnabled(state: s, list: l, own: nil, askFocus: ask))
        for by in [-1, 1] {
          var old = l
          old.move(by)
          #expect(GlaukaReplyRows.moved(l, by: by, state: s) == old)
        }
      }
      #expect(GlaukaReplyRows.parkedItem(l) == l.current)
    }
  }

  /// Bez szkicu do innego Maca linia klawiszy karty Glauki widać jak przedtem: cała lewa część, prawa od
  /// `rightKeysMinWidth`; jedna reguła ustępowania działa tylko na powierzchni ze szkicem do innego Maca.
  @Test func keyLineShownLikeBefore() {
    for (s, l, _) in regressionStates {
      let keys = GlaukaReplyRows.keys(state: s, now: 1_000, list: l)
      for w in [GlaukaSurface.minWidth, 330, GlaukaSurface.maxWidth] as [CGFloat] {
        let shown = keys.shown(width: w, yields: false)
        #expect(shown.line == keys && shown.showsRight == GlaukaSurface.showsRightKeys(width: w))
      }
    }
    // Szkic do pracującego agenta: z regułą ustępowania linia traciłaby `⌘C` już przy 360 pt; bez szkicu do innego
    // Maca zostaje cała, jak przedtem.
    var busy = GlaukaDraftList.from(sendCard) { $0 == "a2" ? .init("working", busy: true) : nil }
    busy.move(1)
    let send = GlaukaReplyRows.keys(state: state(sendCard), now: 0, list: busy)
    #expect(send.text == "↵ send after its turn|↑↓ 2/2|⇥ Glauka|⌘C copy|esc|⌘D speak")
    #expect(!send.shown(width: GlaukaSurface.maxWidth, yields: true).line.left.contains { $0.key == "⌘C" })
    #expect(send.shown(width: GlaukaSurface.maxWidth, yields: false).line == send)
  }

  /// Strażnik źródeł: widok odpowiedzi kieruje klawisze, skróty, `⌘↵` i strzałki przez czyste funkcje z MOCore.
  @Test func replySurfaceRoutesThroughCore() throws {
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget/GlaukaLeftRows.swift"), encoding: .utf8)
    #expect(src.contains("GlaukaReplyRows.route(k, state: state, list: list, own: own, askFocus: askFocus, isRepeat: isRepeat)"))
    #expect(src.contains(".disabled(!GlaukaReplyRows.sendAsShownEnabled(state: state, list: list, own: own, askFocus: askFocus))"))
    #expect(src.contains("GlaukaReplyRows.ownFocused(state: state, list: list, own: own, askFocus: askFocus)"))
    #expect(src.contains("list = GlaukaReplyRows.moved(list, by: by, state: state)"))
    #expect(src.contains("GlaukaReplyRows.parkedItem(list)"))
    #expect(!src.contains("own?.phase != .masked"), "⌘↵ nie może zależeć od samej fazy szkicu")
    #expect(!src.contains("GlaukaOwnShortcuts.run(k, ownActions)"))
    #expect(!src.contains("Button(\"\") { list.move("), "strzałki idą przez GlaukaReplyRows.moved")
    // Każdy ukryty skrót powierzchni odpowiedzi działa raz: idzie trasą z powtórzeniem klawisza (`run`) albo przez
    // `once`; z powtórzenia działają tylko strzałki (`move`).
    let shortcuts = try #require(src.range(of: "private var shortcuts: some View {"))
    let block = String(src[shortcuts.upperBound...]).components(separatedBy: ".opacity(0)").first ?? ""
    let keyed = block.split(separator: "\n").filter { $0.contains(".keyboardShortcut(") }
    #expect(keyed.count == 7)
    for line in keyed {
      #expect(line.contains("{ run(") || line.contains("{ once(") || line.contains("{ once {") || line.contains("{ move("),
              "\(line.trimmingCharacters(in: .whitespaces))")
    }
    #expect(src.contains("private func once(_ f: () -> Void) { if !KeyGesture.isRepeat { f() } }"))
    // Linia klawiszy: reguła ustępowania tylko na powierzchni ze szkicem do innego Maca.
    #expect(src.contains("let s = line.shown(width: width, yields: yields)"))
    #expect(src.contains("yields: own != nil"))
    #expect(!src.contains("SurfaceKeyLine(line: SurfaceYield.keyLine("))
  }
}
