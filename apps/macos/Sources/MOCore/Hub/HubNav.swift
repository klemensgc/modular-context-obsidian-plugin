// Okno „Set Up” w jednej kolumnie (kadr B8): ekrany okna (lista kroków, krok, wybór usuwania w kroku Learn), części
// ekranu kroku w kolejności rysowania, wiersze z jedną wartością po prawej, fokus przypięty do id wiersza i klawiatura
// okna jako czysta logika. Ekran kroku dalej opisuje `HubScreen` (te same teksty i akcje co dotąd); tu tylko jego
// ułożenie w kolumnie. Aplikacja rysuje to w `Hub/HubView.swift`, wykonuje akcje przez `HubController`.
//
// Gesty: ↑↓ chodzą po wierszach (powtórzenie też), Enter otwiera krok albo uruchamia wiersz, spacja przełącza, `esc`
// wraca poziom wyżej (na liście zamyka okno), ⌘W zamyka zawsze, Tab nie przenosi fokusu. Powtórzenie przytrzymanego
// klawisza niczego nie otwiera, nie przełącza i nie zatwierdza. Zgoda na odczyt („Allow and read”) przyjmuje wyłącznie
// świeże ⌘↵ albo klik w wiersz z fokusem, a pełna treść zgody stoi w pomocy tego wiersza; nieodwracalne „Delete what was
// read” przyjmuje wyłącznie świeże ⌘⌫ albo klik w wiersz z fokusem. Enter i spacja na tych wierszach nic nie robią.
import Foundation

public enum HubKey: Equatable, Sendable {
  case up, down, enter, space, escape, tab, commandEnter, commandDelete, commandW, other
}

public enum HubWindowScreen: Equatable, Sendable {
  case list
  /// Krok wybrany w kontrolerze.
  case step
  /// „Delete everything…” w kroku Learn.
  case delete
  /// Zmiany w plikach ustawień z podglądu kroku Connect („show changes”).
  case diff
}

/// Barwa wartości po prawej (jeden sygnał: kolor słowa, bez ramek i teł).
public enum HubTone: Equatable, Sendable { case value, muted, waiting, failed, text }

public struct HubLine: Equatable, Sendable, Identifiable {
  public enum Kind: Equatable, Sendable {
    case step(HubStepID)
    case action(HubAction)
    case toggle(HubAction, on: Bool)
    case choice(HubAction, selected: Bool)
    /// Podniesienie zaufania: ⌘↵ albo klik w wiersz z fokusem.
    case consent(HubAction)
    /// Nieodwracalne: ⌘⌫ albo klik w wiersz z fokusem.
    case destroy(HubAction)
    /// Wiersz wyboru „Delete everything…” (0 = notes, 1 = work history).
    case deleteRow(Int)
    /// Krok Connect: zdarzenie automatu bez skutku na Macu (Enter albo klik).
    case connect(ConnectEvent)
    /// Krok Connect: zmiana na Macu (zapis albo cofnięcie hooków, Terminal z poleceniem): ⌘↵ albo klik w wiersz
    /// z fokusem postawionym przez człowieka; Enter i spacja nic nie robią.
    case connectWrite(ConnectEvent)
    /// Krok Connect: wiersz Codexa (spacja przełącza).
    case connectToggle(on: Bool)
    /// Krok Connect: „show changes” (Enter otwiera zmiany w pliku).
    case diff
    /// Polecenie do skopiowania (Enter kopiuje).
    case copy(String)
    /// Wiersz bez gestu (agent, usługa, widget): pomoc z pełnym zdaniem przy fokusie.
    case info
  }

  public var id: String
  public var kind: Kind
  public var label: String
  public var value: String
  public var tone: HubTone
  /// Pomoc wiersza z fokusem: pełna treść (nigdy ucięta).
  public var help: String
  public var enabled: Bool
  /// Słowo w linii klawiszy przy tym wierszu.
  public var verb: String
  /// Portret doradcy w wierszu (krok doradców).
  public var advisor: Advisor?
  /// Znak stanu w kolumnie znaku, jak w wierszach bez gestu tej samej listy (wiersz z przyciskiem).
  public var mark: HubMark?

  public init(id: String, kind: Kind, label: String, value: String = "", tone: HubTone = .value, help: String = "",
              enabled: Bool = true, verb: String = "", advisor: Advisor? = nil, mark: HubMark? = nil) {
    self.id = id; self.kind = kind; self.label = label; self.value = value; self.tone = tone; self.help = help
    self.enabled = enabled; self.verb = verb; self.advisor = advisor; self.mark = mark
  }

  /// Wiersz, którego Enter i spacja nie uruchamiają (zgoda, usunięcie).
  public var needsDeliberate: Bool {
    switch kind {
    case .consent, .destroy, .connectWrite: return true
    default: return false
    }
  }
}

/// Część ekranu kroku w kolejności rysowania; wiersze (`line`) są tym, po czym chodzi fokus.
public enum HubPart: Equatable, Sendable {
  case title(String, owl: Bool)
  case lead(String)
  case fact(label: String, value: String, sub: String?)
  case item(HubItem)
  case line(HubLine)
  case note(String)
  case sign(String, String, HubTone)
  case progress(label: String, done: Int, total: Int)
  case drum([Advisor])
  case boxTitle(String, String)
  case example(label: String, text: String)
  /// Odstęp grupy przed następną częścią.
  case gap
}

public enum HubWindowText {
  public static let windowName = "set up"
  /// Błąd zapisu przy usuwaniu w kroku Learn: zostaje widoczny, notatki zostają.
  public static let deleteFailed = "Nothing was deleted. This Mac could not remove the notes. Try again."
  /// „Add folder…” nie zapisało ścieżki u tych doradców (nazwy): zdanie zostaje widoczne w kroku.
  public static func addFolderFailed(_ names: [String], _ f: GalleryFailure) -> String {
    let who = names.joined(separator: ", ")
    switch f {
    case .bad("too-many-paths"): return "Not added for \(who): an advisor reads up to 12 paths."
    case .bad("bad-field"): return "Not added for \(who): this folder name can't be added here. Rename it or use Agent Gallery."
    case .bad("layer-unreadable"):
      return "Not added for \(who): this advisor's file can't be changed here. Add the folder in Agent Gallery."
    case .bad("bad-op"), .oldService: return "Not added. \(GlaukaDeskText.oldService)"
    case .bad: return "Not added for \(who): this Mac could not save it. Try again."
    default: return "Not added for \(who): \(f.sentence)"
    }
  }
  public static let deleteReadHelp = "Deletes the prompts read so far from this Mac. This cannot be undone."
  public static let continueReadingHelp = "Reads the rest of your sessions and keeps the prompts on this Mac."
  public static func consentHelp(_ facts: [(String, String)]) -> String {
    (["Reads and keeps on this Mac:"] + facts.map { "\($0.0): \($0.1)" }).joined(separator: "\n")
  }

  /// Nazwa małą literą; nazwy własne (Glauka, Obsidian, Mac, Claude, Codex, Terminal) zostają wielką.
  public static func lower(_ s: String) -> String {
    guard let first = s.first, first.isUppercase else { return s }
    let word = s.prefix { $0 != " " }
    if proper.contains(String(word)) { return s }
    // Skrót (dwie wielkie litery na początku) zostaje.
    if s.count > 1, s[s.index(after: s.startIndex)].isUppercase { return s }
    return first.lowercased() + s.dropFirst()
  }

  static let proper: Set<String> = ["Glauka", "Obsidian", "Mac", "Claude", "Codex", "Terminal", "Agent", "Tailscale"]
}

public struct HubNav: Equatable, Sendable {
  public var screen: HubWindowScreen = .list
  /// Fokus: id wiersza (nie indeks), więc przebudowa ekranu nie przenosi go na inny wiersz.
  public var focus: String?
  /// Fokus listy zapamiętany przy wejściu w krok (powrót staje na tym samym wierszu).
  public var listFocus: String?

  public init() {}

  /// Indeks wiersza z fokusem; gdy wiersza z tym id już nie ma, wiersz `fallback` (albo pierwszy).
  public func index(in lines: [HubLine], fallback: String? = nil) -> Int? {
    guard !lines.isEmpty else { return nil }
    if let f = focus, let i = lines.firstIndex(where: { $0.id == f }) { return i }
    if let f = fallback, let i = lines.firstIndex(where: { $0.id == f }) { return i }
    return 0
  }

  public func focused(in lines: [HubLine], fallback: String? = nil) -> HubLine? {
    index(in: lines, fallback: fallback).map { lines[$0] }
  }

  public mutating func move(_ d: Int, lines: [HubLine], fallback: String? = nil) {
    guard let i = index(in: lines, fallback: fallback) else { return }
    focus = lines[min(max(0, i + d), lines.count - 1)].id
  }

  /// Wejście w krok z listy (zapamiętuje fokus listy) i powrót.
  public mutating func openStep(focus f: String?) {
    if screen == .list { listFocus = focus }
    screen = .step
    focus = f
  }

  public mutating func backToList() {
    screen = .list
    focus = listFocus
  }
}

/// Wiersze i części ekranów z opisu kroku.
public enum HubLines {
  public static func listID(_ s: HubStepID) -> String { "s:\(s.rawValue)" }

  /// Lista kroków: grupy „start”, opcjonalne, dół, z odstępem między grupami; wartość po prawej to stan kroku.
  public static func list(_ rows: [HubStepRow]) -> [(line: HubLine, groupStart: Bool)] {
    var out: [(HubLine, Bool)] = []
    var last: HubStepID.Group?
    for r in rows {
      let (v, t) = value(r)
      let line = HubLine(id: listID(r.id), kind: .step(r.id), label: HubWindowText.lower(r.title), value: v, tone: t,
                         help: v.isEmpty ? "" : r.label ?? "", verb: "open")
      out.append((line, last != nil && last != r.id.group))
      last = r.id.group
    }
    return out
  }

  static func value(_ r: HubStepRow) -> (String, HubTone) {
    if let l = r.label { return (HubWindowText.lower(l), r.mark == .attention ? .waiting : (r.mark == .skipped || r.mark == .off ? .muted : .value)) }
    switch r.mark {
    case .done: return ("done", .value)
    case .skipped: return ("skipped", .muted)
    case .attention: return ("needs you", .waiting)
    case .off: return ("off", .muted)
    case .new: return ("new", .value)
    case .progress: return ("in progress", .value)
    case .todo: return ("", .value)
    }
  }

  /// Ekran kroku jako części w kolejności rysowania: tytuł, zdanie, bloki (wiersze akcji tam, gdzie stoją), na końcu
  /// akcje ekranu (główna pierwsza) i drobna uwaga.
  public static func parts(_ s: HubScreen) -> [HubPart] {
    var out: [HubPart] = [.title(s.title, owl: s.owl)]
    if let l = s.lead { out.append(.lead(l)) }
    for b in s.blocks {
      out.append(.gap)
      switch b {
      case let .table(rows):
        // Ekran zgody: fakty w całości stoją w pomocy wiersza zgody (tam, gdzie zatwierdza ⌘↵); w treści zostają
        // tylko wiersze z gestem („leaves out” → wybór projektów).
        let consent = s.primary.map { kind($0.action) == .consent($0.action) } ?? false
        for r in rows {
          if let l = r.link {
            if consent {
              out.append(.line(HubLine(id: "l:\(r.label)", kind: kind(l.action), label: HubWindowText.lower(r.label),
                                       value: HubWindowText.lower(l.label), help: r.value + (r.sub.map { " · \($0)" } ?? ""),
                                       enabled: l.enabled, verb: HubWindowText.lower(l.label).trimmingCharacters(in: CharacterSet(charactersIn: "…")))))
            } else {
              out.append(.fact(label: r.label, value: r.value, sub: r.sub))
              out.append(.line(line(l, id: "l:\(r.label)", screen: s)))
            }
          } else if !consent || r.label == HubCopy.nextIf {
            // „Next, if you want” mówi o kroku po zgodzie, nie o tym, co zgoda wpuszcza: zostaje w treści.
            out.append(.fact(label: r.label, value: r.value, sub: r.sub))
          }
        }
      case let .items(header, items):
        if let h = header { out.append(.note(h)) }
        for it in items { out.append(item(it)) }
      case let .progress(label, done, total): out.append(.progress(label: label, done: done, total: total))
      case let .note(t): out.append(.note(t))
      case let .message(t): out.append(.sign("!", t, .waiting))
      case let .notice(t, m): out.append(.sign(m == .warning ? "!" : "·", t, m == .warning ? .waiting : .value))
      case let .drum(list, it):
        out.append(.drum(list))
        out.append(item(it))
      case let .box(title, text, choices):
        out.append(.boxTitle(title, text))
        for c in choices {
          out.append(.line(HubLine(id: "c:\(c.title)", kind: .choice(c.action, selected: c.selected), label: HubWindowText.lower(c.title),
                                   value: c.selected ? "selected" : "", help: c.text, verb: "choose")))
        }
      case let .example(label, text): out.append(.example(label: label, text: text))
      }
    }
    let actions = [s.primary].compactMap { $0 } + s.secondary + s.links
    if !actions.isEmpty { out.append(.gap) }
    for a in actions { out.append(.line(line(a, id: "a:\(a.label)", screen: s))) }
    if let sm = s.small { out.append(.gap); out.append(.note(sm)) }
    return out
  }

  public static func lines(_ parts: [HubPart]) -> [HubLine] {
    parts.compactMap { if case let .line(l) = $0 { return l }; return nil }
  }

  /// Wiersz, na którym staje fokus po wejściu w krok: akcja główna ekranu, inaczej pierwszy wiersz.
  public static func primaryID(_ s: HubScreen) -> String? { s.primary.map { "a:\($0.label)" } }

  static func item(_ it: HubItem) -> HubPart {
    if let on = it.toggle, let a = it.toggleAction {
      return .line(HubLine(id: "t:\(it.id)", kind: .toggle(a, on: on), label: it.title, value: on ? "on" : "off",
                           tone: on ? .value : .muted, help: [it.text, it.trailing].compactMap { $0 }.joined(separator: " · "),
                           verb: "switch", advisor: it.advisor))
    }
    if let b = it.button {
      return .line(HubLine(id: "b:\(it.id)", kind: kind(b.action), label: it.title, value: it.trailing ?? HubWindowText.lower(b.label),
                           help: it.text ?? "", enabled: b.enabled, verb: HubWindowText.lower(b.label), advisor: it.advisor,
                           mark: it.mark))
    }
    return .item(it)
  }

  static func kind(_ a: HubAction) -> HubLine.Kind {
    switch a {
    // „Continue reading” wznawia czytanie sesji po zatrzymaniu: gest zgody jak „Allow and read”, nie goły Enter.
    case .allowRead, .continueReading: return .consent(a)
    case .deleteRead: return .destroy(a)
    default: return .action(a)
    }
  }

  static func line(_ b: HubButton, id: String, screen: HubScreen) -> HubLine {
    let k = kind(b.action)
    var help = ""
    switch k {
    case .consent:
      var facts: [(String, String)] = []
      for case let .table(rows) in screen.blocks {
        for r in rows where r.label != HubCopy.nextIf { facts.append((r.label, r.value + (r.sub.map { " (\($0))" } ?? ""))) }
      }
      help = b.action == .continueReading ? HubWindowText.continueReadingHelp : HubWindowText.consentHelp(facts)
    case .destroy: help = HubWindowText.deleteReadHelp
    default: break
    }
    return HubLine(id: id, kind: k, label: HubWindowText.lower(b.label), value: b.arrow ? "›" : "", help: help, enabled: b.enabled,
                   verb: HubWindowText.lower(b.label))
  }
}

/// Co aplikacja ma zrobić po geście.
public enum HubWindowEffect: Equatable, Sendable {
  case close
  case open(HubStepID)
  case back
  case perform(HubAction)
  /// Zdarzenie automatu kroku Connect.
  case connect(ConnectEvent)
  case showDiff
  case copy(String)
}

/// Klawiatura okna: klawisz → zmiana nawigacji i skutek.
public enum HubKeys {
  /// `projects` = krok Learn stoi na wyborze projektów (esc wraca do zgody).
  /// `mainWrite` = główna zmiana na Macu ekranu (krok Connect): ⌘↵ robi ją, gdy fokus nie stoi na innym wierszu
  /// ze zmianą; co zapisze, mówi stała stopka okna. Przyjmowany wyłącznie zapis hooków (`.connect`): akcje z Terminalem
  /// działają pod ⌘↵ tylko z fokusem na ich wierszu (tam stoi polecenie i zdanie o zużyciu planu).
  public static func route(_ k: HubKey, isRepeat: Bool, nav: inout HubNav, lines: [HubLine], fallback: String? = nil,
                           projects: Bool = false, mainWrite: HubLine? = nil) -> HubWindowEffect? {
    if k == .commandW { return .close }
    switch k {
    case .up: nav.move(-1, lines: lines, fallback: fallback); return nil
    case .down: nav.move(1, lines: lines, fallback: fallback); return nil
    case .escape:
      if nav.screen == .list { return .close }
      if projects { return .perform(.projectsDone) }
      return .back
    case .enter:
      guard !isRepeat, let l = nav.focused(in: lines, fallback: fallback) else { return nil }
      return activate(l, click: false)
    case .space:
      guard !isRepeat, let l = nav.focused(in: lines, fallback: fallback), l.enabled else { return nil }
      switch l.kind {
      case let .toggle(a, _), let .choice(a, _): return .perform(a)
      case let .connectToggle(on): return .connect(.toggleCodex(!on))
      default: return nil
      }
    case .commandEnter:
      guard !isRepeat else { return nil }
      let f = nav.focused(in: lines, fallback: fallback)
      switch f?.kind {
      case let .consent(a)?: return f!.enabled ? .perform(a) : nil
      case let .connectWrite(e)?: return f!.enabled ? .connect(e) : nil
      default:
        guard f.map({ !$0.needsDeliberate }) ?? true, footerWrite(mainWrite) != nil else { return nil }
        return .connect(.connect)
      }
    case .commandDelete:
      guard !isRepeat, let l = nav.focused(in: lines, fallback: fallback), l.enabled, case let .destroy(a) = l.kind else { return nil }
      return .perform(a)
    default: return nil
    }
  }

  /// Główna zmiana, którą ⌘↵ robi przy fokusie na innym wierszu: tylko włączony zapis hooków (`.connect`).
  static func footerWrite(_ m: HubLine?) -> HubLine? {
    guard let m, m.enabled, case .connectWrite(.connect) = m.kind else { return nil }
    return m
  }

  /// Enter albo klik w wiersz z fokusem. Zgoda i usunięcie: tylko klik (`click: true`).
  public static func activate(_ l: HubLine, click: Bool) -> HubWindowEffect? {
    guard l.enabled else { return nil }
    switch l.kind {
    case let .step(s): return .open(s)
    case let .action(a), let .toggle(a, _), let .choice(a, _): return .perform(a)
    case let .consent(a), let .destroy(a): return click ? .perform(a) : nil
    case .deleteRow, .info: return nil
    case let .connect(e): return .connect(e)
    case let .connectWrite(e): return click ? .connect(e) : nil
    case let .connectToggle(on): return .connect(.toggleCodex(!on))
    case .diff: return .showDiff
    case let .copy(t): return .copy(t)
    }
  }

  /// Linia klawiszy (pozycje, które naprawdę działają na wierszu z fokusem).
  public static func line(nav: HubNav, lines: [HubLine], fallback: String? = nil, mainWrite: HubLine? = nil) -> GlaukaKeyLine {
    var left: [GlaukaSurface.Key] = lines.count > 1 ? [.init("↑↓", nav.screen == .list ? "step" : "")] : []
    var right: [GlaukaSurface.Key] = []
    if let l = nav.focused(in: lines, fallback: fallback), l.enabled {
      switch l.kind {
      case .step: left.append(.init("↵", "open"))
      case .action: left.append(.init("↵", l.verb))
      case .toggle, .choice: left.append(.init("space", l.verb))
      case .consent: left.append(.init("⌘↵", l.verb, tone: .waiting))
      case .destroy: right.append(.init("⌘⌫", l.verb, tone: .failed))
      case .deleteRow, .info: break
      case .connect, .diff, .copy: left.append(.init("↵", l.verb))
      case .connectToggle: left.append(.init("space", l.verb))
      case .connectWrite: left.append(.init("⌘↵", l.verb, tone: .waiting))
      }
    }
    // Główna zmiana ekranu (zapis hooków) stoi w linii zawsze, gdy fokus nie stoi na innej zmianie (⌘↵ działa wtedy
    // na nią); skrót, który by nie zadziałał, nie stoi.
    if let m = footerWrite(mainWrite), nav.focused(in: lines, fallback: fallback).map({ !$0.needsDeliberate }) ?? true {
      left.append(.init("⌘↵", m.verb, tone: .waiting))
    }
    return GlaukaKeyLine(left, right)
  }
}
