// Agent Gallery w jednej kolumnie: ekrany okna (lista, karta agenta, edycja promptu, nowy agent, Work), wiersze
// ekranu z jedną wartością po prawej, fokus przypięty do id wiersza i klawiatura okna jako czysta logika. Aplikacja
// rysuje to w `Glauka/GalleryWindow.swift` i wykonuje skutki (`GalleryEffect`) przez kontroler galerii.
//
// Gesty: ↑↓ chodzą po wierszach (powtórzenie też), Enter otwiera albo uruchamia wiersz, spacja przełącza, `esc` wraca
// poziom wyżej (na liście zamyka okno), ⌘W zamyka zawsze. Powtórzenie przytrzymanego klawisza niczego nie otwiera,
// nie przełącza i nie zatwierdza. Gest podnoszący zaufanie (wpuszczenie ścieżek, przyjęcie promptu zmienionego poza
// galerią, „przeczytałem”) przyjmuje wyłącznie świeże ⌘↵ albo klik w wiersz z fokusem; Enter i spacja na tym wierszu
// nic nie robią. Pełna treść, której dotyczy zgoda (każda czekająca ścieżka w całości), stoi w pomocy wiersza z fokusem.
import Foundation

public enum GalleryKey: Equatable, Sendable {
  case up, down, left, right, enter, space, escape, tab
  case commandEnter, commandDelete, commandR, commandC, commandS, commandW
  case other
}

public enum GalleryScreen: Equatable, Sendable {
  case list
  case agent(String)
  /// Edycja pierwszego promptu i zdania „perspective” doradcy.
  case edit(String)
  case newAgent
  case work
}

/// Barwa wartości po prawej (jeden sygnał: kolor słowa, bez ramek i teł).
public enum GalleryTone: Equatable, Sendable { case value, muted, waiting, failed, confirmation, text }

public struct GalleryRow: Equatable, Sendable, Identifiable {
  public enum Kind: Equatable, Sendable {
    public var isPath: Bool { if case .path = self { return true }; return false }
    case agent(String)
    case newAgent
    case section(GlaukaDeskTab)
    case install
    case retry
    /// Karta: jedno wyjście ze stanu ochronnego (podniesienie zaufania).
    case confirm(String)
    case inMenu
    case prompt
    case vault
    case recent
    case path(String)
    case addPath
    case duplicate
    /// Karta Glauki: warstwa promptu (edycja w oknie warstw).
    case layer(String)
  }

  public var id: String
  public var kind: Kind
  public var label: String
  public var value: String
  public var tone: GalleryTone
  /// Pomoc wiersza z fokusem: pełna treść (nigdy ucięta), może mieć wiele wierszy.
  public var help: String
  /// Odstęp nad wierszem (początek grupy).
  public var groupStart: Bool

  public init(id: String, kind: Kind, label: String, value: String = "", tone: GalleryTone = .value, help: String = "",
              groupStart: Bool = false) {
    self.id = id; self.kind = kind; self.label = label; self.value = value; self.tone = tone; self.help = help
    self.groupStart = groupStart
  }

  /// Wiersz ścieżki: pomoc to pełna ścieżka, bez ucinania.
  public var isPath: Bool { if case .path = kind { return true }; return false }

  /// Wiersz, który zatwierdza świadomym gestem (⌘↵ albo klik w wiersz z fokusem).
  public var raisesTrust: Bool { if case .confirm = kind { return true }; return false }
}

/// Co aplikacja ma zrobić po geście.
public enum GalleryEffect: Equatable, Sendable {
  case close
  case openAgent(String)
  case openSection(GlaukaDeskTab)
  case newAgent
  case install
  case retry
  case confirm(id: String, what: String)
  case toggleMenu(String, on: Bool)
  case editPrompt(String)
  case setVault(Bool)
  case setRecent(Bool)
  case removePath(String)
  case addPath
  case duplicate(String)
  case copyPath(String)
  case editLayer(String)
  case save
  case discard
  case work(WorkKey, isRepeat: Bool)
}

public struct GalleryNav: Equatable, Sendable {
  public var screen: GalleryScreen = .list
  /// Fokus: id wiersza (nie indeks), więc przebudowa listy nie przenosi go na inny wiersz.
  public var focus: String?
  /// Fokus listy zapamiętany przy wejściu w kartę (powrót staje na tym samym wierszu).
  public var listFocus: String?

  public init() {}

  /// Indeks wiersza z fokusem; gdy wiersza z tym id już nie ma, pierwszy wiersz.
  public func index(in rows: [GalleryRow]) -> Int? {
    guard !rows.isEmpty else { return nil }
    if let f = focus, let i = rows.firstIndex(where: { $0.id == f }) { return i }
    return 0
  }

  public func focused(in rows: [GalleryRow]) -> GalleryRow? { index(in: rows).map { rows[$0] } }

  public mutating func move(_ d: Int, rows: [GalleryRow]) {
    guard let i = index(in: rows) else { return }
    focus = rows[min(max(0, i + d), rows.count - 1)].id
  }

  public mutating func open(_ s: GalleryScreen, rows: [GalleryRow] = []) {
    if screen == .list, s != .list { listFocus = focus }
    screen = s
    focus = s == .list ? listFocus : rows.first?.id
  }

  /// Poziom wyżej: edycja → karta, karta / nowy agent / Work → lista. Na liście nil (okno się zamyka).
  public mutating func back() -> Bool {
    switch screen {
    case .list: return false
    case let .edit(id): screen = .agent(id); focus = "prompt"
    case .agent, .newAgent, .work: screen = .list; focus = listFocus
    }
    return true
  }

  public var header: [String] {
    switch screen {
    case .list: return [GalleryNav.windowName]
    case .newAgent: return [GalleryNav.windowName, "new agent"]
    case .work: return [GalleryNav.windowName, "work"]
    case .agent, .edit: return [GalleryNav.windowName]
    }
  }

  public static let windowName = "gallery"
}

/// Wiersze ekranów z modelu galerii i warstw Glauki.
public enum GalleryRows {
  /// Lista: Glauka, doradcy (wartość: w menu, wyłączony, stan ochronny, brak Claude Code), „new agent…”, potem
  /// sekcje okna. Bez usługi: zdanie i „try again”.
  /// `desk` = wiersze biurka superagenta (your prompts, vault, sent). Domyślnie ukryte; ekrany i ich kod zostają.
  public static func list(_ g: GalleryModel, work: GalleryWorkModel?, workAvailable: Bool?, desk: Bool = false) -> [GalleryRow] {
    var out: [GalleryRow] = []
    switch g.availability {
    case .unreachable:
      out.append(GalleryRow(id: "retry", kind: .retry, label: "try again", help: GalleryFailure.unreachable.sentence))
    case .oldService:
      break
    case .loading, .ready:
      if g.needsClaude {
        out.append(GalleryRow(id: "install", kind: .install, label: "install Claude Code", help: NeedsClaude.advisors))
      }
      for a in g.rows {
        out.append(GalleryRow(id: "a:\(a.id)", kind: .agent(a.id), label: a.name, value: listValue(a, g),
                              tone: listTone(a, g), help: listHelp(a, g)))
      }
      out.append(GalleryRow(id: "new", kind: .newAgent, label: "new agent…",
                            help: "An advisor gives you a second opinion. It never sends anything; Glauka writes and you send."))
    }
    let workValue = (work?.loaded ?? false) ? GalleryWorkModel.entriesWord(work?.total ?? 0) : ""
    out.append(GalleryRow(id: "s:work", kind: .section(.work), label: "work", value: workAvailable == false ? "needs update" : workValue,
                          tone: workAvailable == false ? .muted : .value,
                          help: "What your finished agents did, by project.", groupStart: !out.isEmpty))
    guard desk else { return out }
    out.append(GalleryRow(id: "s:prompts", kind: .section(.prompts), label: "your prompts", value: "›",
                          help: "Your prompts to Claude Code and Codex, collected only after you allow it."))
    out.append(GalleryRow(id: "s:vault", kind: .section(.vault), label: "vault", value: "›",
                          help: "A small vault built from your prompts: topics, preferences and decisions."))
    out.append(GalleryRow(id: "s:sent", kind: .section(.sent), label: "sent", value: "›",
                          help: "Everything Glauka sent for you, with who it went to."))
    return out
  }

  /// Stan w nagłówku karty: krótko (zdanie stanu stoi w karcie).
  public static func headerValue(_ a: Advisor, _ g: GalleryModel) -> String {
    if a.isHost { return "always on" }
    if a.state == .broken { return "broken" }
    if a.state != .ready { return "paused" }
    if g.needsClaude && a.enabled { return NeedsClaude.label }
    return a.enabled ? "in menu" : "off"
  }

  public static func listValue(_ a: Advisor, _ g: GalleryModel) -> String {
    if a.isHost { return "always on" }
    if let b = a.state.badge { return b }
    if g.needsClaude && a.enabled { return NeedsClaude.label }
    return a.enabled ? "in menu" : "off"
  }

  static func listTone(_ a: Advisor, _ g: GalleryModel) -> GalleryTone {
    if a.state != .ready { return .waiting }
    if g.needsClaude && a.enabled && !a.isHost { return .muted }
    return a.enabled || a.isHost ? .value : .muted
  }

  static func listHelp(_ a: Advisor, _ g: GalleryModel) -> String {
    if a.isHost { return a.perspective }
    var s = a.perspective
    if let block = g.toggleBlock(a), !a.enabled { s += (s.isEmpty ? "" : "\n") + block }
    return s
  }

  /// Karta doradcy. Stan ochronny stoi pierwszy, z jednym wyjściem.
  public static func card(_ a: Advisor, _ g: GalleryModel, home: String) -> [GalleryRow] {
    var out: [GalleryRow] = []
    let e = g.edit
    if let c = a.state.confirm {
      let waiting = GalleryModel.waiting(a).map(\.path)
      // Pełna treść, którą zgoda wpuszcza: każda czekająca ścieżka albo cały prompt (zmieniony poza galerią, nieprzeczytany).
      let help = a.state == .pausedPaths ? waiting.joined(separator: "\n") : (a.promptText.isEmpty ? warning(a) : a.promptText)
      out.append(GalleryRow(id: "confirm", kind: .confirm(c.what), label: c.label.lowercased(), tone: .waiting, help: help))
    }
    let block = g.toggleBlock(a)
    out.append(GalleryRow(id: "menu", kind: .inMenu, label: "in the menu", value: a.enabled ? "on" : "off",
                          tone: a.enabled ? .value : .muted,
                          help: (block != nil && !a.enabled) ? block! : (a.enabled ? "In the menu. Turn off to free a place." : "Put in the menu."),
                          groupStart: !out.isEmpty))
    out.append(GalleryRow(id: "prompt", kind: .prompt, label: "first prompt",
                          value: "\(GlaukaDeskText.grouped(a.promptBytes)) of \(GlaukaDeskText.grouped(a.promptMax)) B",
                          help: a.promptPath ?? "persona.md"))
    let vault = e?.vault ?? a.vault, recent = e?.recent ?? a.recent
    out.append(GalleryRow(id: "vault", kind: .vault, label: "your vault", value: vault ? "on" : "off", tone: vault ? .value : .muted,
                          help: "What you tend to decide, built from your prompts.", groupStart: true))
    out.append(GalleryRow(id: "recent", kind: .recent, label: "recent prompts", value: recent ? "on" : "off", tone: recent ? .value : .muted,
                          help: "Your last prompts across every Claude Code and Codex session."))
    let paths = e.map { ed in ed.paths.map { p in a.paths.first { $0.path == p } ?? AdvisorPath(path: p, kind: "dir", confirmed: true) } } ?? a.paths
    let report = g.reports[a.id]
    for p in paths {
      let (v, t) = pathValue(p, report: report)
      out.append(GalleryRow(id: "p:\(p.path)", kind: .path(p.path), label: GlaukaDeskText.shortPath(p.path, home: home, max: 30),
                            value: v, tone: t, help: p.path))
    }
    out.append(GalleryRow(id: "add", kind: .addPath, label: "add path…", help: report?.summary ?? "\(paths.count) path\(paths.count == 1 ? "" : "s")"))
    out.append(GalleryRow(id: "duplicate", kind: .duplicate, label: "duplicate", help: "A copy of this advisor that you can change.",
                          groupStart: true))
    return out
  }

  static func pathValue(_ p: AdvisorPath, report: ContextReport?) -> (String, GalleryTone) {
    if p.kind == "denied" { return ("never read", .failed) }
    if p.kind == "missing" { return ("missing", .waiting) }
    if !p.confirmed { return ("waiting", .waiting) }
    if let u = report?.under(p.path) { return (ContextReport.filesLine(files: u.files, chars: u.chars), .muted) }
    return ("", .muted)
  }

  /// Zdanie stanu ochronnego (jeden sygnał: znak bursztynowy przed zdaniem, bez ramki i tła).
  public static func warning(_ a: Advisor) -> String {
    switch a.state {
    case .pausedChanged: return "Changed outside the Gallery. Paused until you look."
    case .pausedUnread: return "Prompt not read yet. Read it, then turn this agent on."
    case .pausedPaths:
      let n = GalleryModel.waiting(a).count
      return n == 1 ? "1 new path waits for you. This advisor does not read it yet."
        : "\(n) new paths wait for you. This advisor does not read them yet."
    case .broken: return "Can't read this agent's file. Check persona.md."
    case .ready: return ""
    }
  }

  /// Karta Glauki: warstwy promptu.
  public static func host(_ desk: GlaukaDeskModel) -> [GalleryRow] {
    (desk.snapshot?.layers ?? []).map { l in
      GalleryRow(id: "l:\(l.id)", kind: .layer(l.id), label: l.title.lowercased(),
                 value: l.editable ? "\(GlaukaDeskText.grouped(l.bytes)) B" : "read only", tone: l.editable ? .value : .muted,
                 help: l.text.isEmpty ? "Empty." : l.text)
    }
  }
}

/// Klawiatura okna: klawisz → zmiana nawigacji i skutek. `editing` = pole tekstu ma klawiaturę.
public enum GalleryKeys {
  public static func route(_ k: GalleryKey, isRepeat: Bool, nav: inout GalleryNav, rows: [GalleryRow],
                           gallery: GalleryModel, editing: Bool) -> GalleryEffect? {
    if k == .commandW { return .close }
    switch nav.screen {
    case .work:
      // Work ma własne gesty; `esc` na liście wpisów wraca do listy galerii.
      switch k {
      case .escape: return .work(.escape, isRepeat: isRepeat)
      case .up: return .work(.up, isRepeat: isRepeat)
      case .down: return .work(.down, isRepeat: isRepeat)
      case .left: return .work(.left, isRepeat: isRepeat)
      case .right: return .work(.right, isRepeat: isRepeat)
      case .enter: return .work(.enter, isRepeat: isRepeat)
      case .space: return .work(.space, isRepeat: isRepeat)
      case .commandDelete: return .work(.commandDelete, isRepeat: isRepeat)
      case .commandR: return .work(.commandR, isRepeat: isRepeat)
      default: return nil
      }
    case .edit, .newAgent:
      switch k {
      case .commandS, .commandEnter: return isRepeat ? nil : .save
      case .escape: return .discard
      default: return nil
      }
    case .list, .agent:
      if editing { return nil }
      switch k {
      case .up: nav.move(-1, rows: rows); return nil
      case .down: nav.move(1, rows: rows); return nil
      case .escape:
        if case .agent = nav.screen, gallery.edit != nil { return .discard }
        return nav.back() ? nil : .close
      case .enter:
        guard !isRepeat, let r = nav.focused(in: rows) else { return nil }
        return activate(r, nav: nav, gallery: gallery)
      case .space:
        guard !isRepeat, let r = nav.focused(in: rows) else { return nil }
        return toggle(r, nav: nav, gallery: gallery)
      case .commandEnter:
        guard !isRepeat, let r = nav.focused(in: rows), case let .confirm(what) = r.kind, case let .agent(id) = nav.screen else { return nil }
        return .confirm(id: id, what: what)
      case .commandDelete:
        guard !isRepeat, let r = nav.focused(in: rows), case let .path(p) = r.kind else { return nil }
        return .removePath(p)
      case .commandC:
        guard let r = nav.focused(in: rows) else { return nil }
        switch r.kind {
        case let .path(p): return .copyPath(p)
        case .prompt: return gallery.current?.promptPath.map { .copyPath($0) }
        default: return nil
        }
      case .commandS: return gallery.edit != nil && !isRepeat ? .save : nil
      default: return nil
      }
    }
  }

  /// Enter albo klik w wiersz z fokusem. Wiersz zgody: tylko klik (`click: true`); Enter nic nie robi.
  public static func activate(_ r: GalleryRow, nav: GalleryNav, gallery: GalleryModel, click: Bool = false) -> GalleryEffect? {
    switch r.kind {
    case let .agent(id): return .openAgent(id)
    case .newAgent: return .newAgent
    case let .section(t): return .openSection(t)
    case .install: return .install
    case .retry: return .retry
    case let .confirm(what):
      guard click, case let .agent(id) = nav.screen else { return nil }
      return .confirm(id: id, what: what)
    case .inMenu, .vault, .recent: return toggle(r, nav: nav, gallery: gallery)
    case .prompt: if case let .agent(id) = nav.screen { return .editPrompt(id) }; return nil
    case .path: return nil
    case .addPath: return .addPath
    case .duplicate: if case let .agent(id) = nav.screen { return .duplicate(id) }; return nil
    case let .layer(id): return .editLayer(id)
    }
  }

  /// Spacja: przełącza wiersz z wartością on/off; na liście włącza albo wyłącza doradcę w menu.
  public static func toggle(_ r: GalleryRow, nav: GalleryNav, gallery: GalleryModel) -> GalleryEffect? {
    switch r.kind {
    case let .agent(id):
      guard let a = gallery.list.advisors.first(where: { $0.id == id }), !a.isHost else { return nil }
      if !a.enabled, gallery.toggleBlock(a) != nil { return nil }
      return .toggleMenu(id, on: !a.enabled)
    case .inMenu:
      guard case let .agent(id) = nav.screen, let a = gallery.list.advisors.first(where: { $0.id == id }) else { return nil }
      if !a.enabled, gallery.toggleBlock(a) != nil { return nil }
      return .toggleMenu(id, on: !a.enabled)
    case .vault:
      guard let a = gallery.current else { return nil }
      return .setVault(!(gallery.edit?.vault ?? a.vault))
    case .recent:
      guard let a = gallery.current else { return nil }
      return .setRecent(!(gallery.edit?.recent ?? a.recent))
    default: return nil
    }
  }

  /// Linia klawiszy ekranu (pozycje, które naprawdę działają na wierszu z fokusem).
  public static func line(nav: GalleryNav, rows: [GalleryRow], gallery: GalleryModel) -> GlaukaKeyLine {
    switch nav.screen {
    case .work: return GlaukaKeyLine([])
    case .edit: return GlaukaKeyLine([.init("⌘S", gallery.saving ? "saving…" : "save"), .init("esc", "cancel")])
    case .newAgent: return GlaukaKeyLine([.init("⌘S", gallery.saving ? "creating…" : "create"), .init("esc", "cancel")])
    case .list, .agent:
      var left: [GlaukaSurface.Key] = [.init("↑↓", "")]
      var right: [GlaukaSurface.Key] = []
      if let r = nav.focused(in: rows) {
        switch r.kind {
        case .agent(let id):
          left.append(.init("↵", "open"))
          if let a = gallery.list.advisors.first(where: { $0.id == id }), !a.isHost, a.enabled || gallery.toggleBlock(a) == nil {
            left.append(.init("space", a.enabled ? "off" : "on"))
          }
        case .newAgent, .section, .addPath, .duplicate, .layer: left.append(.init("↵", "open"))
        case .install: left.append(.init("↵", "install"))
        case .retry: left.append(.init("↵", "try again"))
        case .confirm(let what):
          left.append(.init("⌘↵", what == "paths" ? "allow" : (what == "read" ? "I read it" : "keep it"), tone: .waiting))
        case .inMenu, .vault, .recent: left.append(.init("space", "switch"))
        case .prompt: left.append(.init("↵", "edit")); right.append(.init("⌘C", "copy path"))
        case .path: left.append(.init("⌘C", "copy path")); right.append(.init("⌘⌫", "remove", tone: .failed))
        }
      }
      if gallery.edit != nil, case .agent = nav.screen {
        return GlaukaKeyLine([.init("⌘S", gallery.saving ? "saving…" : "save"), .init("esc", "discard")] , right)
      }
      return GlaukaKeyLine(left, right)
    }
  }
}

// MARK: okno klasyczne

/// Strona paska bocznego okna klasycznego: Agents (lista, karta, edycja, nowy agent) i Work.
public enum GalleryPage: String, CaseIterable, Equatable, Sendable {
  case agents, work

  public var title: String { self == .agents ? GlaukaDeskTab.agents.title : GlaukaDeskTab.work.title }

  public static func of(_ s: GalleryScreen) -> GalleryPage { s == .work ? .work : .agents }
}

/// Słowa okna klasycznego: nazwy wierszy pełnymi słowami (te same wiersze i gesty co w `GalleryRows`).
public enum GalleryClassic {
  /// Nagłówek grupy Glauki na stronie Agents.
  public static let hostSection = "Superagent"
  public static let advisorsSection = "Advisors"

  /// Pierwsza litera wielka, reszta bez zmian (`in the menu` → `In the menu`).
  public static func capitalized(_ s: String) -> String {
    guard let f = s.first else { return s }
    return f.uppercased() + s.dropFirst()
  }

  /// Warstwa promptu Glauki pod własną nazwą: `Rules`, `Character`, `Your style`.
  public static func layerTitle(_ id: String) -> String {
    switch id {
    case "rules": return "Rules"
    case "character": return "Character"
    case "style": return "Your style"
    default: return capitalized(id)
    }
  }

  /// Nazwa wiersza: ścieżka bez zmian, warstwa pod własną nazwą, reszta z wielkiej litery i bez wielokropka w nazwie
  /// przycisku („new agent…” → „New agent”).
  public static func title(_ r: GalleryRow) -> String {
    switch r.kind {
    case .path: return r.label
    case let .layer(id): return layerTitle(id)
    default: return capitalized(r.label)
    }
  }

  /// Słowo przycisku warstwy: edytowalna „Edit”, z kodu „View” (obie otwierają okno warstw).
  public static func layerButton(editable: Bool) -> String { editable ? "Edit" : "View" }

  /// Zdanie liczby doradców w menu (strona Agents).
  public static func inMenuSentence(_ g: GalleryModel) -> String {
    "\(g.enabledCount) of \(g.list.maxEnabled) advisors in the menu."
  }
}

extension GalleryNav {
  /// Strona paska bocznego bieżącego ekranu.
  public var page: GalleryPage { GalleryPage.of(screen) }
}
