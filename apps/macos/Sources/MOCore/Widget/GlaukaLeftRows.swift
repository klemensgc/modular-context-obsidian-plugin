// Lewa powierzchnia Glauki, etap aplikacji (W8–W11): Look, „Thinking…”, kilka szkiców naraz i odpowiedź z cofnięciem
// stoją jako wiersze rozmowy po lewej stronie postaci, a nie w okienku pod wcięciem ani w dymku pod widgetem.
// Czysta logika: co stoi w wierszu, jaka linia klawiszy (lewa część i pozycja poboczna dosunięta do prawej) oraz
// lista szkiców z wybranym. Rysuje aplikacja (`GlaukaLeftRows`).
import Foundation

/// Linia klawiszy lewej powierzchni: lewa część i pozycje poboczne po prawej (decyzja D3 = B).
public struct GlaukaKeyLine: Equatable, Sendable {
  public var left: [GlaukaSurface.Key]
  public var right: [GlaukaSurface.Key]
  public init(_ left: [GlaukaSurface.Key], _ right: [GlaukaSurface.Key] = []) {
    self.left = left
    self.right = right
  }

  public var text: String { (left + right).map { $0.word.isEmpty ? $0.key : ($0.key.isEmpty ? $0.word : "\($0.key) \($0.word)") }.joined(separator: "|") }

  /// Co z linii widać przy szerokości `width`. Na powierzchni ze szkicem do agenta na innym Macu (`yields`) jedna
  /// reguła ustępowania (`SurfaceYield.keyLine`); bez niego linia jak przedtem: cała, prawa część od
  /// `GlaukaSurface.rightKeysMinWidth`.
  public func shown(width: CGFloat, yields: Bool) -> (line: GlaukaKeyLine, showsRight: Bool) {
    yields ? (SurfaceYield.keyLine(self, width: width), true) : (self, GlaukaSurface.showsRightKeys(width: width))
  }
}

// MARK: - Look (W8)

public enum GlaukaLookRow {
  /// Wiersz pytania w czasie Look: słowa na żywo albo podpowiedź (`GlaukaLookLineText`).
  public static func words(phase: GlaukaLookPhase, heard: String, livePartials: Bool, spoke: Bool) -> (text: String, live: Bool) {
    let t = GlaukaLookLineText.line(phase: phase, heard: heard, livePartials: livePartials, spoke: spoke)
    let h = heard.trimmingCharacters(in: .whitespacesAndNewlines)
    return (t, !h.isEmpty)
  }

  /// `lookKey` = klawisz z ustawień Look (np. „⌥V”); pusty = bez pozycji pobocznej.
  public static func keys(phase: GlaukaLookPhase, lookKey: String) -> GlaukaKeyLine {
    switch phase {
    case .askingSecret:
      return GlaukaKeyLine([.init("↵", "send text only"), .init("", "send anyway"), .init("esc", "cancel")])
    case .sent, .transcribing:
      return GlaukaKeyLine([.init("esc", "stop")])
    default:
      let right: [GlaukaSurface.Key] = lookKey.isEmpty ? [] : [.init(lookKey, "again sends")]
      return GlaukaKeyLine([.init("↵", "send"), .init("esc", "cancel")], right)
    }
  }

  /// Po wysłaniu: `Looking…`, przy doradcy `Looking… · <name>`.
  public static func looking(advisor: String?) -> String {
    advisor.map { "Looking… · \($0)" } ?? "Looking…"
  }
}

// MARK: - Thinking (W9)

public enum GlaukaThinkingRow {
  /// `since`, `now` w ms zegara aplikacji (`GlaukaAdvice.thinkingLine` liczy w sekundach).
  public static func text(since: Double, now: Double) -> String {
    GlaukaAdvice.thinkingLine(since: since / 1000, now: now / 1000)
  }
  public static let keys = GlaukaKeyLine([.init("esc", "stop")])
}

// MARK: - kilka szkiców naraz (W10)

/// Lista szkiców w kolejności, w jakiej podała je Glauka, z jednym wybranym. Wybór nie przestawia kolejności.
public struct GlaukaDraftList: Equatable, Sendable {
  public struct Item: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Mac adresata, gdy inny niż ten (wiersz `mini-2 › Deploy`).
    public var mac: String?
    public var prompt: String
    /// Słowo stanu adresata (`idle`, `working`) i czy pracuje (wtedy `send after its turn`).
    public var status: String
    public var busy: Bool
    /// Adresat na jednym z Twoich Maków: prompt idzie bez pytania (`run on mini-2 · no one is asked`).
    public var ownMac: Bool
    public var sentAt: Double?

    public init(id: String, name: String, mac: String? = nil, prompt: String, status: String = "idle",
                busy: Bool = false, ownMac: Bool = false) {
      self.id = id
      self.name = name
      self.mac = mac
      self.prompt = prompt
      self.status = status
      self.busy = busy
      self.ownMac = ownMac
    }
  }

  /// Stan adresata z listy agentów.
  public struct Addressee: Equatable, Sendable {
    public var word: String
    public var busy: Bool
    public var mac: String?
    public init(_ word: String, busy: Bool = false, mac: String? = nil) {
      self.word = word
      self.busy = busy
      self.mac = mac
    }
  }

  public private(set) var items: [Item]
  public private(set) var selected: Int
  /// Czy usługa umie wysłać jeden szkic z kilku. Gdy nie, `↵` wysyła wszystkie naraz i linia klawiszy to mówi.
  public var sendsSingly: Bool

  public init(_ items: [Item] = [], sendsSingly: Bool = false) {
    self.items = items
    self.selected = 0
    self.sendsSingly = sendsSingly
  }

  public var pending: [Int] { items.indices.filter { items[$0].sentAt == nil } }
  public var current: Item? { items.indices.contains(selected) ? items[selected] : nil }
  public var isEmpty: Bool { pending.isEmpty }

  /// Licznik `1/2` (pozycja wśród niewysłanych).
  public var counter: String? {
    let p = pending
    guard p.count > 1, let i = p.firstIndex(of: selected) else { return nil }
    return "\(i + 1)/\(p.count)"
  }

  /// `↑` na pierwszym wierszu promptu / `↓` na ostatnim: sąsiedni niewysłany szkic.
  public mutating func move(_ by: Int) {
    let p = pending
    guard let i = p.firstIndex(of: selected) else { return }
    let j = i + by
    if p.indices.contains(j) { selected = p[j] }
  }

  public mutating func select(id: String) {
    if let i = items.firstIndex(where: { $0.id == id }), items[i].sentAt == nil { selected = i }
  }

  /// Wysłany: zostaje w rozmowie jako `✓ Name sent · 14:02`; następny niewysłany rozwija się i dostaje fokus.
  /// Gdy usługa nie wysyła pojedynczo, wysłane są wszystkie.
  public mutating func sent(now: Double) {
    if sendsSingly {
      guard items.indices.contains(selected) else { return }
      items[selected].sentAt = now
    } else {
      for i in items.indices where items[i].sentAt == nil { items[i].sentAt = now }
    }
    if let next = pending.first { selected = next }
  }

  /// Linia klawiszy przy fokusie w szkicu (`askFocus` = fokus w wierszu pytania po `⇥`).
  public func keys(askFocus: Bool = false) -> GlaukaKeyLine {
    if askFocus {
      return GlaukaKeyLine([.init("↵", "tell Glauka"), .init("⇥", "draft"), .init("esc", "")], [.init("⌘D", "speak")])
    }
    guard let c = current else { return GlaukaKeyLine([.init("esc", "")]) }
    let many = !sendsSingly && pending.count > 1
    var send: String
    if c.ownMac, let m = c.mac { send = "run on \(m) · no one is asked" }
    else if c.busy { send = "send after its turn" }
    else { send = "send" }
    if many { send += " · all \(pending.count)" }
    var left: [GlaukaSurface.Key] = [.init("↵", send)]
    if let n = counter { left.append(.init("↑↓", n)) }
    // Pełna linia także dla adresata na innym Macu; do szerokości przycina ją `SurfaceYield.keyLine`.
    left += [.init("⇥", "Glauka"), .init("⌘C", "copy"), .init("esc", "")]
    return GlaukaKeyLine(left, [.init("⌘D", "speak")])
  }

  /// Szkic do agenta na innym Twoim Macu stoi na liście obok szkiców Glauki pod tym numerem.
  public static let ownId = "own-mac-draft"

  /// Pozycja listy dla szkicu do agenta na innym Macu (wysyła go `OwnDesk`, nie plan Glauki).
  public static func ownItem(_ d: OwnDraft) -> Item {
    Item(id: ownId, name: d.addressee.agent, mac: d.addressee.mac, prompt: d.text, status: d.reach.word,
         busy: d.reach == .working, ownMac: true)
  }

  /// Lista z dołożonym szkicem do agenta na innym Macu (na końcu). Bez niego lista jest taka sama jak bez tej funkcji.
  public func adding(own d: OwnDraft?) -> GlaukaDraftList {
    guard let d else { return self }
    var l = self
    l.items.removeAll { $0.id == GlaukaDraftList.ownId }
    l.items.append(GlaukaDraftList.ownItem(d))
    l.sendsSingly = true
    if !l.items.indices.contains(l.selected) || l.items[l.selected].sentAt != nil {
      l.selected = l.pending.first ?? 0
    }
    return l
  }

  /// Czy wybrany jest szkic do agenta na innym Macu.
  public var ownSelected: Bool { current?.id == GlaukaDraftList.ownId }

  /// Linia wysłanego szkicu w rozmowie.
  public static func sentLine(name: String, at: Double) -> String {
    let d = Date(timeIntervalSince1970: at / 1000)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm"
    return "\(name) sent · \(f.string(from: d))"
  }

  /// Odłożony szkic po `esc`: `discard` jest przyciskiem, `⌘⌫` jego skrótem.
  public static let parkedKeys = GlaukaKeyLine([.init("↵", "open"), .init("⌘⌫", "discard"), .init("esc", "")])

  /// Szkice z karty potwierdzenia planu (kilka wiadomości w jednej odpowiedzi usługi). `id` szkicu = `agentId`
  /// adresata, bo usługa wysyła jeden szkic planu po `agentId`. `status` = adresat z listy agentów: słowo stanu,
  /// czy pracuje i jego Mac, gdy to jeden z Twoich innych Maków (wtedy prompt idzie bez pytania).
  public static func from(_ card: ConfirmCard,
                          status: (String) -> GlaukaDraftList.Addressee? = { _ in nil }) -> GlaukaDraftList {
    switch card {
    case let .send(_, deliveries, _):
      return GlaukaDraftList(deliveries.map { d in
        let st = status(d.agentId)
        return Item(id: d.agentId, name: d.agentName.isEmpty ? "agent" : d.agentName, mac: st?.mac, prompt: d.prompt,
                    status: st?.word ?? "idle", busy: st?.busy ?? false, ownMac: st?.mac != nil)
      }, sendsSingly: true)
    case let .start(s, _):
      return GlaukaDraftList([Item(id: "start", name: s.projectLabel.isEmpty ? "project" : s.projectLabel,
                                   prompt: s.prompt, status: s.provider == "codex" ? "Codex" : "Claude")])
    }
  }
}

// MARK: - odpowiedź z cofnięciem i start agenta zamiast dymka (W11)

/// Cel klawisza na lewej powierzchni odpowiedzi: szkic do agenta na innym Macu (`OwnDesk`) albo karta Glauki.
public enum GlaukaReplyRoute: Equatable, Sendable {
  public enum Own: Equatable, Sendable { case enter, sendAsShown, copy, speak, glauka, escape }
  public enum Glauka: Equatable, Sendable {
    case undo, install, open, tell, confirm, cancel, toggleAsk, cycle, copy, speak
    /// `esc` z wiersza pytania: fokus wraca do szkicu.
    case leaveAsk
    /// `esc` przy szkicu Glauki: karta zostaje odłożona.
    case park
  }
  case own(Own)
  case glauka(Glauka)
  /// Zdanie stanu w miejscu klawisza: nic.
  case none
}

/// Cel klawisza na powierzchni samego szkicu do agenta na innym Macu (`GlaukaReplyRows.ownSurfaceRoute`).
public enum GlaukaOwnSurfaceRoute: Equatable, Sendable {
  case own(GlaukaReplyRoute.Own)
  /// Bez szkicu: `esc` zamyka powierzchnię z liniami po `↵`.
  case dismiss
  case none
}

/// Które elementy lewej powierzchni odpowiedzi mają kursor (pole z kursorem i miedziany znak `›`), jeśli widok je
/// rysuje (`GlaukaReplyRows.cursor`).
public struct GlaukaLeftCursor: Equatable, Sendable {
  /// Szkic do agenta na innym Macu.
  public var own: Bool
  /// Wiersz pytania do Glauki.
  public var ask: Bool
  /// Wybrany szkic Glauki.
  public var draft: Bool

  public init(own: Bool, ask: Bool, draft: Bool) {
    self.own = own
    self.ask = ask
    self.draft = draft
  }

  /// Klawiaturę ma inna powierzchnia (lista po prawej): kursora nie ma nigdzie.
  public static let none = GlaukaLeftCursor(own: false, ask: false, draft: false)
}

public enum GlaukaReplyRows {
  /// Okno cofnięcia zamknięcia: `⌘Z undo` w linii klawiszy, po prawej sekundy.
  /// `list` = szkice z wybranym (widok trzyma wybór), `askFocus` = fokus w wierszu pytania po `⇥`.
  public static func keys(state: BubbleState, now: Double, list: GlaukaDraftList? = nil, askFocus: Bool = false,
                          own: OwnDraft? = nil) -> GlaukaKeyLine {
    if state.needsClaude { return GlaukaKeyLine([.init("↵", NeedsClaude.install), .init("esc", "")]) }
    // Szkic do agenta na innym Macu: linia z jego stanu (wysyła go `OwnDesk`), ta sama reguła fokusu co trasa klawiszy.
    if let o = own {
      let l = list ?? GlaukaDraftList().adding(own: o)
      if ownFocused(state: state, list: l, own: o, askFocus: askFocus) { return o.keys(counter: l.counter) }
    }
    if let card = state.card {
      if state.parked { return GlaukaDraftList.parkedKeys }
      if askFocus, card.phase == .ready { return GlaukaDraftList().keys(askFocus: true) }
      if case .send = card, card.phase == .ready, let l = list, !l.isEmpty { return l.keys(askFocus: askFocus) }
      switch card {
      case .start:
        let w = card.phase == .working ? "starting…" : "start"
        var left: [GlaukaSurface.Key] = [.init("↵", w)]
        // Obok czeka szkic do innego Maca (`↓` go wybiera); bez niego lista ma jedną pozycję i licznika nie ma.
        if let c = list?.counter { left.append(.init("↑↓", c)) }
        return GlaukaKeyLine(left + [.init("⇥", "Glauka"), .init("⌘C", "copy"), .init("esc", "")], [.init("⌘D", "speak")])
      case let .send(_, d, _):
        let w = card.phase == .working ? "sending…" : "send"
        var left: [GlaukaSurface.Key] = [.init("↵", w)]
        let l = list ?? GlaukaDraftList.from(card)
        if d.count > 1, let c = l.counter { left.append(.init("↑↓", c)) }
        left += [.init("⇥", "Glauka"), .init("⌘C", "copy"), .init("esc", "")]
        return GlaukaKeyLine(left, [.init("⌘D", "speak")])
      }
    }
    if let u = state.undo, u.secondsLeft(at: now) > 0, !u.undoing {
      return GlaukaKeyLine([.init("↵", "ask"), .init("⌘Z", "undo"), .init("esc", "")], [.init("", "\(u.secondsLeft(at: now)) s")])
    }
    return GlaukaKeyLine([.init("↵", "ask"), .init("esc", "")], [.init("⌘D", "speak")])
  }

  /// Czy klawiatura należy do szkicu do agenta na innym Macu: jest szkic, fokus nie stoi w wierszu pytania, karta
  /// Glauki nie jest odłożona (wtedy szkicu do innego Maca w ogóle nie widać) i szkic jest wybrany na liście albo
  /// stoi sam. Przy karcie startu agenta wybiera się go `↓`; wtedy rysuje się jako wybrany.
  public static func ownFocused(state: BubbleState, list: GlaukaDraftList, own: OwnDraft?, askFocus: Bool) -> Bool {
    own != nil && !askFocus && !state.parked && (state.card == nil || list.ownSelected)
  }

  /// Gdzie na lewej powierzchni odpowiedzi stoi kursor (pole z kursorem i miedziany znak `›`). Fokus ma jedna
  /// powierzchnia naraz: gdy klawiaturę ma lista po prawej (`elsewhere`), po lewej kursora nie ma nigdzie. Bez niej
  /// dokładnie to, co widok rysował przed listą: szkic do innego Maca sam (bez karty) przy fokusie poza wierszem
  /// pytania, a przy karcie wtedy, gdy jest wybrany (`ownFocused`); wiersz pytania, gdy go widać; wybrany szkic Glauki
  /// poza fokusem w wierszu pytania (także w fazie wysyłki).
  public static func cursor(state: BubbleState, list: GlaukaDraftList, own: OwnDraft?, askFocus: Bool,
                            elsewhere: Bool) -> GlaukaLeftCursor {
    if elsewhere { return .none }
    let mine = state.card == nil ? own != nil && !askFocus : ownFocused(state: state, list: list, own: own, askFocus: askFocus)
    return GlaukaLeftCursor(own: mine, ask: true, draft: !askFocus)
  }

  /// `⌘↵` (druga zgoda na zamaskowany tekst) działa tylko przy pokazanej masce: fokus na szkicu do innego Maca
  /// i faza `masked`. Przy fokusie w szkicu Glauki albo w wierszu pytania maski nie widać, więc nic nie wychodzi.
  public static func sendAsShownEnabled(state: BubbleState, list: GlaukaDraftList, own: OwnDraft?, askFocus: Bool) -> Bool {
    own?.phase == .masked && ownFocused(state: state, list: list, own: own, askFocus: askFocus)
  }

  /// Klawisz albo klik w pozycję linii klawiszy szkicu do agenta na innym Macu (wykonuje `OwnDesk`). Zdanie stanu
  /// w miejscu klawisza nie jest przyciskiem.
  public static func ownAction(_ k: GlaukaSurface.Key) -> GlaukaReplyRoute.Own? {
    switch k.key {
    case "↵": return .enter
    case "⌘↵": return .sendAsShown
    case "⌘C": return .copy
    case "⌘D": return .speak
    case "⇥": return .glauka
    case "esc": return .escape
    default: return nil
    }
  }

  /// Klawisz albo klik na powierzchni samego szkicu do agenta na innym Macu (bez odpowiedzi Glauki obok). Powtórzenie
  /// przytrzymanego klawisza nic nie robi, jak w panelu (`MPKeyRoute`): ani `⌘↵`, `↵` i `esc`, ani `⌘C` i `⌘D`.
  /// Bez szkicu (zostały same linie po `↵`) `esc` zamyka powierzchnię, a `⌘D` mówi.
  public static func ownSurfaceRoute(_ k: GlaukaSurface.Key, hasDraft: Bool, isRepeat: Bool) -> GlaukaOwnSurfaceRoute {
    if isRepeat { return .none }
    guard hasDraft else {
      switch k.key {
      case "esc": return .dismiss
      case "⌘D": return .own(.speak)
      default: return .none
      }
    }
    return ownAction(k).map { .own($0) } ?? .none
  }

  /// Dokąd trafia klawisz (pozycja linii klawiszy albo skrót) na lewej powierzchni odpowiedzi. `askFocus` = fokus
  /// w wierszu pytania. Bez szkicu do innego Maca trasa jest ta sama co przed jego dodaniem. Powtórzenie
  /// przytrzymanego klawisza (`isRepeat`) przesuwa tylko wybór (`↑↓`); żaden inny klawisz nie działa z powtórzenia,
  /// jak w panelu (`MPKeyRoute`): przytrzymany `⌘↵`, `↵`, `esc` czy `⌘⌫` działa raz.
  public static func route(_ k: GlaukaSurface.Key, state: BubbleState, list: GlaukaDraftList, own: OwnDraft?,
                           askFocus: Bool, isRepeat: Bool = false) -> GlaukaReplyRoute {
    if isRepeat, k.key != "↑↓" { return .none }
    let mine = ownFocused(state: state, list: list, own: own, askFocus: askFocus)
    if mine, k.key != "↑↓", k.key != "⇥" { return ownAction(k).map { .own($0) } ?? .none }
    switch (k.key, k.word) {
    case ("⌘Z", _): return .glauka(.undo)
    // Druga zgoda na zamaskowany tekst tylko przy szkicu do innego Maca z pokazaną maską.
    case ("⌘↵", _): return .none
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
      // `esc`: z wiersza pytania wraca do szkicu; przy szkicu go odkłada; bez szkicu zamyka odpowiedź.
      if askFocus { return .glauka(.leaveAsk) }
      if mine { return .own(.escape) }
      if state.card != nil, !state.parked { return .glauka(.park) }
      return .glauka(.cancel)
    }
  }

  /// `↑`/`↓` (klik w `↑↓` = `↓`): sąsiedni niewysłany szkic. Przy odłożonej karcie szkic do innego Maca nie jest do
  /// wyboru (nie ma go wtedy na powierzchni).
  public static func moved(_ list: GlaukaDraftList, by: Int, state: BubbleState) -> GlaukaDraftList {
    var l = list
    l.move(by)
    if state.parked, l.ownSelected, !list.ownSelected { return list }
    return l
  }

  /// Szkic, który pokazuje wiersz odłożonej karty: wybrany, a gdy wybrany jest szkic do innego Maca, pierwszy
  /// niewysłany szkic Glauki.
  public static func parkedItem(_ list: GlaukaDraftList) -> GlaukaDraftList.Item? {
    guard list.ownSelected else { return list.current }
    return list.items.first { $0.id != GlaukaDraftList.ownId && $0.sentAt == nil }
  }

  /// Wiersz adresata startu: `new agent › web-app`, po prawej dostawca.
  public static func startHeader(_ s: CommanderSpawn) -> (title: String, provider: String) {
    ("new agent › " + (s.projectLabel.isEmpty ? "project" : s.projectLabel), s.provider == "codex" ? "Codex" : "Claude")
  }
}
