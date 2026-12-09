// Zakładka Work okna Agent Gallery: co zrobili agenci, którzy skończyli (archiwum `work/` w notatkach Glauki). Czysta
// logika: dane z usługi (`POST /api/glauka/work`), filtr projektu, wiersze listy (znak wyniku, temat, projekt, data
// względna), pomoc wiersza z fokusem, wpis, usuwanie w dwóch krokach (zakres, potwierdzenie), linie klawiszy i gesty.
// Rysuje aplikacja (`Glauka/GalleryWorkView.swift`).
//
// Wpisy powstają z transkryptów agentów, czyli z treści niezaufanej: widok rysuje je wyłącznie jako zwykły tekst. Usuwa
// tylko świadomy gest: `⌘⌫` (nie powtórzenie przytrzymanego klawisza) albo klik w czerwone słowa na ekranie
// potwierdzenia; `↵` i spacja niczego nie usuwają. Liczba w pytaniu i w przycisku jest tą, którą usługa sprawdza.
import Foundation

public enum WorkOutcome: String, Equatable, Sendable {
  case done, partial, stopped, unknown
  /// Znak w kolumnie znaku listy (pusty: nieznany wynik albo wpis z samych faktów).
  public var sign: String {
    switch self {
    case .done: return "✓"
    case .partial: return "·"
    case .stopped: return "–"
    case .unknown: return ""
    }
  }
  /// Słowo wyniku w pomocy i w tytule wpisu; nieznany wynik bez słowa.
  public var word: String? { self == .unknown ? nil : rawValue }
}

/// Jeden wpis archiwum z usługi.
public struct WorkEntryInfo: Equatable, Sendable, Identifiable {
  public var id: String
  public var project: String
  public var projectSlug: String
  public var title: String
  public var goal: String
  public var done: [String]
  public var open: String
  public var outcome: WorkOutcome
  public var agent: String
  public var model: String
  /// Początek i koniec sesji (ms).
  public var started: Double
  public var ended: Double
  public var turns: Int
  public var files: Int
  public var commits: Int
  /// Identyfikator sesji do wznowienia (`/api/resume` z `c:<sesja>`); pusty = bez wznowienia.
  public var session: String
  /// `secret` albo `private`: wpis z samych faktów.
  public var facts: String?
  /// Pełna ścieżka pliku wpisu (`↵ note`).
  public var path: String

  public init(id: String, project: String, projectSlug: String? = nil, title: String, goal: String = "", done: [String] = [], open: String = "",
              outcome: WorkOutcome = .done, agent: String = "", model: String = "", started: Double = 0, ended: Double, turns: Int = 0,
              files: Int = 0, commits: Int = 0, session: String = "", facts: String? = nil, path: String = "") {
    self.id = id; self.project = project; self.projectSlug = projectSlug ?? project; self.title = title; self.goal = goal
    self.done = done; self.open = open; self.outcome = outcome; self.agent = agent; self.model = model; self.started = started
    self.ended = ended; self.turns = turns; self.files = files; self.commits = commits; self.session = session; self.facts = facts
    self.path = path
  }

  public var factsOnly: Bool { facts != nil }

  /// Pola spoza listy są pomijane; teksty w jednej linii, przycięte (usługa przycina tak samo).
  public static func decode(_ o: [String: Any]) -> WorkEntryInfo? {
    guard let id = o["id"] as? String, id.range(of: #"^w_[0-9a-f]{8}$"#, options: .regularExpression) != nil,
          let ended = (o["ended"] as? NSNumber)?.doubleValue else { return nil }
    func s(_ k: String, _ max: Int) -> String { SurfaceYield.cut(AgentCardData.oneLine(o[k] as? String ?? ""), to: max) }
    func n(_ k: String) -> Int { max(0, (o[k] as? NSNumber)?.intValue ?? 0) }
    let facts = (o["facts"] as? String).flatMap { $0 == "secret" || $0 == "private" ? $0 : nil }
    var e = WorkEntryInfo(id: id, project: s("project", 80), projectSlug: s("projectSlug", 60), title: s("title", 120), ended: ended)
    e.outcome = (o["outcome"] as? String).flatMap(WorkOutcome.init(rawValue:)) ?? .unknown
    e.agent = s("agent", 60); e.model = s("model", 60); e.started = (o["started"] as? NSNumber)?.doubleValue ?? 0
    e.turns = n("turns"); e.files = n("files"); e.commits = n("commits")
    e.session = s("session", 128); e.path = o["path"] as? String ?? ""; e.facts = facts
    if facts == nil {
      e.goal = s("goal", 200); e.open = s("open", 240)
      e.done = ((o["done"] as? [Any]) ?? []).compactMap { $0 as? String }.prefix(8).map { SurfaceYield.cut(AgentCardData.oneLine($0), to: 160) }
    } else {
      e.outcome = .unknown
    }
    return e
  }
}

public struct WorkProject: Equatable, Sendable {
  public var slug: String
  public var name: String
  public var count: Int
  public init(slug: String, name: String, count: Int) { self.slug = slug; self.name = name; self.count = count }
}

/// Zakres usuwania.
public enum WorkDeleteScope: Int, Equatable, Sendable, CaseIterable { case entry, project, all }

/// Prośba o usunięcie (ciało `POST /api/glauka/work`).
public struct WorkDeleteRequest: Equatable, Sendable {
  public var scope: WorkDeleteScope
  public var id: String?
  public var project: String?
  public var expect: Int
  public init(scope: WorkDeleteScope, id: String?, project: String?, expect: Int) { self.scope = scope; self.id = id; self.project = project; self.expect = expect }
  public var body: [String: AnyHashable] {
    var b: [String: AnyHashable] = ["op": "delete", "confirm": true, "expect": expect]
    switch scope {
    case .entry: b["scope"] = "entry"; b["id"] = id ?? ""
    case .project: b["scope"] = "project"; b["project"] = project ?? ""
    case .all: b["scope"] = "all"
    }
    return b
  }
  /// Ciało do `JSONSerialization`.
  public var json: [String: Any] { body.mapValues { $0.base } }
}

/// Klawisz zakładki (z `KeyPress` w widoku).
public enum WorkKey: Equatable, Sendable { case up, down, left, right, enter, space, escape, commandDelete, commandR, other }

/// Co aplikacja ma zrobić po geście.
public enum WorkEffect: Equatable, Sendable {
  case openNote(String)
  case resume(String)
  case delete(WorkDeleteRequest)
}

public struct GalleryWorkModel: Equatable, Sendable {
  public enum Screen: Equatable, Sendable { case list, entry(String), scope, confirm(WorkDeleteScope) }

  public var entries: [WorkEntryInfo] = []
  public var total = 0
  public var bytes = 0
  public var projects: [WorkProject] = []
  public var loaded = false
  public var failure: String?
  /// Filtr projektu (slug); nil = `all`.
  public var filter: String?
  public var focus = 0
  public var screen: Screen = .list
  public var scopeFocus = 0
  /// Wpis, którego dotyczy usuwanie (z listy albo z ekranu wpisu).
  public var target: String?
  /// `✓ 4 entries deleted · storefront`; znika przy następnym ruchu fokusu.
  public var deleted: String?
  public var deleting = false
  /// Wpisy, których sesji nie da się wznowić (żyje albo nie ma już pliku rozmowy): `⌘R` przygaszone.
  public var resumeBlocked: [String: String] = [:]
  /// Skąd przyszło usuwanie (lista albo wpis): `esc` na kroku zakresu wraca tam.
  public private(set) var scopeFrom: Screen = .list

  public init() {}

  // MARK: dane

  /// `{ok, entries, total, bytes, projects}`.
  public mutating func apply(list o: [String: Any]) {
    entries = ((o["entries"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any]).flatMap(WorkEntryInfo.decode) }
      .sorted { $0.ended != $1.ended ? $0.ended > $1.ended : $0.id < $1.id }
    total = max(entries.count, (o["total"] as? NSNumber)?.intValue ?? entries.count)
    bytes = max(0, (o["bytes"] as? NSNumber)?.intValue ?? 0)
    projects = ((o["projects"] as? [Any]) ?? []).compactMap { x in
      guard let p = x as? [String: Any], let slug = p["slug"] as? String, let c = (p["count"] as? NSNumber)?.intValue, c > 0 else { return nil }
      return WorkProject(slug: slug, name: SurfaceYield.cut(AgentCardData.oneLine(p["name"] as? String ?? slug), to: 40), count: c)
    }
    loaded = true
    failure = nil
    if let f = filter, !projects.contains(where: { $0.slug == f }) { filter = nil }
    focus = min(focus, max(0, visible.count - 1))
    if case let .entry(id) = screen, !entries.contains(where: { $0.id == id }) { screen = .list }
  }

  public var visible: [WorkEntryInfo] { filter.map { f in entries.filter { $0.projectSlug == f } } ?? entries }
  public var focused: WorkEntryInfo? { visible.indices.contains(focus) ? visible[focus] : nil }
  public var isEmpty: Bool { loaded && entries.isEmpty }
  public func entry(_ id: String) -> WorkEntryInfo? { entries.first { $0.id == id } }

  /// `8 entries` (przy filtrze: wpisy projektu).
  public var countLabel: String { Self.entriesWord(filter == nil ? total : visible.count) }
  public static func entriesWord(_ n: Int) -> String { n == 1 ? "1 entry" : "\(n) entries" }

  /// Słowa filtra: `all` i projekty z wpisami w kolejności liczby wpisów; co się nie mieści w `room` znakach, idzie do `+N`.
  public func filterWords(room: Int = GalleryWorkModel.filterRoom) -> (words: [(slug: String?, title: String)], overflow: Int) {
    var out: [(slug: String?, title: String)] = [(nil, "all")]
    var used = 3
    let list = projects
    for (i, p) in list.enumerated() {
      let rest = list.count - i - 1
      let tail = rest > 0 ? 2 + "+\(rest)".count : 0
      let need = 2 + p.name.count
      if used + need + tail > room && !(p.slug == filter) { return (out, list.count - i) }
      out.append((p.slug, p.name)); used += need
    }
    return (out, 0)
  }

  /// Znaki na słowa filtra: kolumna treści (332 pt) bez licznika po prawej.
  public static var filterRoom: Int { SurfaceYield.bodyChars(width: SurfaceTokens.width) - 12 }

  // MARK: wiersze

  /// Data względna: `N min ago`, `Nh ago`, `yesterday`, `Nd ago` (2–6 dni), potem `Nov 12`; inny rok `Nov 12, 2025`.
  public static func relativeDate(_ ms: Double, nowMs: Double, calendar: Calendar = .current) -> String {
    let at = Date(timeIntervalSince1970: ms / 1000), now = Date(timeIntervalSince1970: nowMs / 1000)
    if calendar.isDate(at, inSameDayAs: now) {
      let mins = max(1, Int((nowMs - ms) / 60_000))
      return mins < 60 ? "\(mins) min ago" : "\(mins / 60)h ago"
    }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: at), to: calendar.startOfDay(for: now)).day ?? 0
    if days == 1 { return "yesterday" }
    if days >= 2 && days <= 6 { return "\(days)d ago" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone
    f.dateFormat = calendar.component(.year, from: at) == calendar.component(.year, from: now) ? "MMM d" : "MMM d, yyyy"
    return f.string(from: at)
  }

  /// Wiersz listy: znak, temat, projekt (ustępuje pierwszy; poniżej 6 znaków znika; przy filtrze go nie ma), data.
  public struct Row: Equatable, Sendable {
    public var sign: String
    public var title: String
    public var project: String?
    public var date: String
  }

  public func row(_ e: WorkEntryInfo, nowMs: Double, calendar: Calendar = .current, width: CGFloat = SurfaceTokens.width) -> Row {
    let date = Self.relativeDate(e.ended, nowMs: nowMs, calendar: calendar)
    let chars = Int(((width - 2 * SurfaceTokens.padSide - SurfaceTokens.signColumn) / SurfaceTokens.charWidth).rounded(.down))
    let room = chars - date.count - 1
    let gap = Int((SurfaceTokens.dotToName / SurfaceTokens.charWidth).rounded(.up))
    var project: String? = filter == nil && !e.project.isEmpty ? e.project : nil
    if let p = project {
      let left = room - e.title.count - gap
      if left >= p.count { return Row(sign: e.outcome.sign, title: e.title, project: p, date: date) }
      project = left >= 6 ? SurfaceYield.cut(p, to: left) : nil
      if let p2 = project { return Row(sign: e.outcome.sign, title: e.title, project: p2, date: date) }
    }
    return Row(sign: e.outcome.sign, title: SurfaceYield.cut(e.title, to: max(1, room)), project: nil, date: date)
  }

  /// Pomoc wiersza z fokusem: cel (najwyżej 2 wiersze) i przygaszona linia `Landing · done · 5 files · 2 commits`.
  public static func help(_ e: WorkEntryInfo) -> (goal: String, meta: String) {
    let goal = e.factsOnly ? factsSentence(e) : (e.goal.isEmpty ? e.title : e.goal)
    let meta = [e.agent.isEmpty ? nil : e.agent, e.outcome.word, files(e.files), commits(e.commits)].compactMap { $0 }.joined(separator: " · ")
    return (goal, meta)
  }

  static func files(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }
  static func commits(_ n: Int) -> String { n == 1 ? "1 commit" : "\(n) commits" }
  static func turns(_ n: Int) -> String { n == 1 ? "1 turn" : "\(n) turns" }

  /// Okno klasyczne: druga linia wiersza listy, `docs · 20 min ago` (projekt znika przy filtrze projektu).
  public func classicMeta(_ e: WorkEntryInfo, nowMs: Double, calendar: Calendar = .current) -> String {
    let date = Self.relativeDate(e.ended, nowMs: nowMs, calendar: calendar)
    return [filter == nil ? e.project : "", date].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// Okno klasyczne: projekty, które nie zmieściły się w słowach filtra (lista „More”).
  public func filterOverflow(shown: [(slug: String?, title: String)]) -> [WorkProject] {
    projects.filter { p in !shown.contains { $0.slug == p.slug } }
  }

  /// Zdanie wpisu z samych faktów (znak `–`).
  public static func factsSentence(_ e: WorkEntryInfo) -> String {
    e.facts == "private" ? "Private project. Glauka kept the facts only." : "This session contained a secret. Glauka kept the facts only."
  }

  // MARK: wpis

  /// Metryczka wpisu: `Landing · storefront · today 12:05`.
  public static func entryMeta(_ e: WorkEntryInfo, nowMs: Double, calendar: Calendar = .current) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone
    let at = Date(timeIntervalSince1970: e.ended / 1000), now = Date(timeIntervalSince1970: nowMs / 1000)
    f.dateFormat = "HH:mm"
    let when: String
    if calendar.isDate(at, inSameDayAs: now) { when = "today \(f.string(from: at))" }
    else { f.dateFormat = calendar.component(.year, from: at) == calendar.component(.year, from: now) ? "MMM d, HH:mm" : "MMM d, yyyy, HH:mm"; when = f.string(from: at) }
    return [e.agent, e.project, when].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// Wiersze wpisu: `goal`, `done` z pozycjami, `open` (gdy coś zostało). Wpis z samych faktów nie ma wierszy modelu.
  public static func entryRows(_ e: WorkEntryInfo) -> [AgentCardSurface.Row] {
    guard !e.factsOnly else { return [] }
    var out: [AgentCardSurface.Row] = []
    if !e.goal.isEmpty { out.append(.init("goal", e.goal, tone: .value)) }
    if !e.done.isEmpty { out.append(.init("done", "", items: e.done, tone: .value)) }
    if !e.open.isEmpty { out.append(.init("open", e.open, tone: .text)) }
    return out
  }

  /// `38 turns · 5 files · 2 commits · sonnet`.
  public static func entryNumbers(_ e: WorkEntryInfo) -> String {
    let m = AgentCardSurface.shortModel(e.model)
    return [turns(e.turns), files(e.files), commits(e.commits), m.isEmpty ? nil : m].compactMap { $0 }.joined(separator: " · ")
  }

  /// Tabela faktów wpisu z samych faktów (etykieta w kolumnie 86 pt).
  public static func facts(_ e: WorkEntryInfo, nowMs: Double, calendar: Calendar = .current) -> [(label: String, value: String)] {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = calendar.timeZone
    f.dateFormat = "MMM d, HH:mm"
    let g = DateFormatter(); g.locale = f.locale; g.calendar = calendar; g.timeZone = calendar.timeZone; g.dateFormat = "HH:mm"
    let span = e.started > 0 ? "\(f.string(from: Date(timeIntervalSince1970: e.started / 1000))) to \(g.string(from: Date(timeIntervalSince1970: e.ended / 1000)))"
      : f.string(from: Date(timeIntervalSince1970: e.ended / 1000))
    let m = AgentCardSurface.shortModel(e.model)
    return [("project", e.project.isEmpty ? "—" : e.project), ("files", "\(e.files) changed"), ("commits", "\(e.commits)"),
            ("turns", "\(e.turns) · \(span)"), ("agent", ["Claude", m].filter { !$0.isEmpty }.joined(separator: " "))]
  }

  public func canResume(_ e: WorkEntryInfo) -> Bool { !e.session.isEmpty && resumeBlocked[e.id] == nil }

  // MARK: usuwanie

  public var deleteTarget: WorkEntryInfo? { target.flatMap(entry) ?? focused }

  /// Wiersze kroku 1 (`work › delete`): zakres, wartość po prawej, pomoc.
  public func scopeRows() -> [(label: String, value: String, help: String)] {
    guard let e = deleteTarget else { return [] }
    let n = entries.filter { $0.projectSlug == e.projectSlug }.count
    let kb = max(1, Int((Double(bytes) / 1024).rounded()))
    return [
      ("this entry", e.title, "Removes one entry from work/\(e.projectSlug). Glauka forgets that session."),
      ("all of \(e.project)", Self.entriesWord(n), "Removes every entry in work/\(e.projectSlug). Files you added and other projects stay."),
      ("all work history", "\(Self.entriesWord(total)) · \(kb) KB", "Removes every entry in work/. Files you added, topics, preferences and decisions stay."),
    ]
  }

  /// Prośba dla zakresu, z liczbą, którą człowiek widzi w pytaniu.
  public func request(_ s: WorkDeleteScope) -> WorkDeleteRequest? {
    guard let e = deleteTarget else { return nil }
    switch s {
    case .entry: return WorkDeleteRequest(scope: .entry, id: e.id, project: nil, expect: 1)
    case .project: return WorkDeleteRequest(scope: .project, id: nil, project: e.projectSlug, expect: entries.filter { $0.projectSlug == e.projectSlug }.count)
    case .all: return WorkDeleteRequest(scope: .all, id: nil, project: nil, expect: total)
    }
  }

  /// Krok 2: pytanie, zdanie o skutku i słowa przycisku (liczba ta sama co w prośbie).
  public func confirmText(_ s: WorkDeleteScope) -> (question: String, sentence: String, button: String)? {
    guard let e = deleteTarget, let r = request(s) else { return nil }
    switch s {
    case .entry:
      return ("Delete “\(e.title)”?", "The note is removed from your vault. This cannot be undone.", "delete 1 entry")
    case .project:
      return ("Delete \(Self.entriesWord(r.expect)) from \(e.project)?",
              "The entries are removed from work/\(e.projectSlug). This cannot be undone. Files you added there stay.", "delete \(Self.entriesWord(r.expect))")
    case .all:
      return ("Delete all \(Self.entriesWord(r.expect)) of your work history?",
              "Every entry in work/ is removed. This cannot be undone. Files you added, topics, preferences and decisions stay.", "delete \(Self.entriesWord(r.expect))")
    }
  }

  /// Po usunięciu: wiersz potwierdzenia i lista bez usuniętych wpisów (filtr wraca na `all`, gdy projekt jest pusty).
  public mutating func deleted(_ r: WorkDeleteRequest, list o: [String: Any]) {
    let project = r.project.flatMap { p in entries.first { $0.projectSlug == p }?.project } ?? r.id.flatMap { entry($0)?.project }
    deleting = false
    target = nil
    screen = .list
    apply(list: o)
    let n = (o["deleted"] as? NSNumber)?.intValue ?? r.expect
    deleted = "\(Self.entriesWord(n)) deleted" + (r.scope == .all ? "" : project.map { " · \($0)" } ?? "")
  }

  // MARK: klawisze

  public var keys: GlaukaKeyLine {
    let del = GlaukaSurface.Key("⌘⌫", "delete…", tone: .failed)
    switch screen {
    case .list:
      if isEmpty || !loaded { return GlaukaKeyLine([.init("esc", "")]) }
      return GlaukaKeyLine([.init("↵", "open"), .init("←→", "project"), .init("esc", "")], [del])
    case let .entry(id):
      let resume = entry(id).map(canResume) ?? false
      return GlaukaKeyLine([.init("↵", "note"), .init("⌘R", "resume", tone: resume ? nil : .muted), .init("esc", "back")], [del])
    case .scope:
      return GlaukaKeyLine([.init("↑↓", "scope"), .init("↵", "choose"), .init("esc", "cancel")])
    case let .confirm(s):
      let word = confirmText(s)?.button ?? "delete"
      return GlaukaKeyLine([.init("⌘⌫", word, tone: .failed), .init("esc", "cancel")])
    }
  }

  /// Gest klawiatury. Powtórzenie przytrzymanego klawisza nie otwiera, nie wybiera i nie usuwa; na potwierdzeniu usuwa
  /// wyłącznie świeże `⌘⌫`.
  public mutating func key(_ k: WorkKey, isRepeat: Bool) -> WorkEffect? {
    switch screen {
    case .list:
      switch k {
      case .up: move(-1)
      case .down: move(1)
      case .left: cycleProject(-1)
      case .right: cycleProject(1)
      case .enter: if !isRepeat, let e = focused { screen = .entry(e.id); deleted = nil }
      case .commandDelete: if !isRepeat, focused != nil { askDelete(from: focused?.id) }
      default: break
      }
      return nil
    case let .entry(id):
      guard let e = entry(id) else { screen = .list; return nil }
      switch k {
      case .enter: return isRepeat || e.path.isEmpty ? nil : .openNote(e.path)
      case .commandR: return isRepeat || !canResume(e) ? nil : .resume(e.session)
      case .escape: screen = .list
      case .commandDelete: if !isRepeat { askDelete(from: id) }
      default: break
      }
      return nil
    case .scope:
      switch k {
      case .up: scopeFocus = max(0, scopeFocus - 1)
      case .down: scopeFocus = min(WorkDeleteScope.allCases.count - 1, scopeFocus + 1)
      case .enter: if !isRepeat, let s = WorkDeleteScope(rawValue: scopeFocus) { screen = .confirm(s) }
      case .escape: screen = scopeFrom; if scopeFrom == .list { target = nil }
      default: break
      }
      return nil
    case let .confirm(s):
      switch k {
      case .commandDelete: return isRepeat ? nil : confirm(s)
      case .escape: screen = .scope
      default: break
      }
      return nil
    }
  }

  /// Klik w czerwone słowa na ekranie potwierdzenia (klik nie jest powtórzeniem).
  public mutating func confirmClick() -> WorkEffect? {
    guard case let .confirm(s) = screen else { return nil }
    return confirm(s)
  }

  /// Klik w `delete…` na liście albo we wpisie.
  public mutating func askDelete(from id: String?) {
    guard let id, entry(id) != nil else { return }
    if screen == .list || { if case .entry = screen { return true }; return false }() { scopeFrom = screen }
    target = id
    scopeFocus = filter != nil ? WorkDeleteScope.project.rawValue : WorkDeleteScope.entry.rawValue
    screen = .scope
    deleted = nil
  }

  private mutating func confirm(_ s: WorkDeleteScope) -> WorkEffect? {
    guard !deleting, let r = request(s) else { return nil }
    deleting = true
    return .delete(r)
  }

  public mutating func move(_ d: Int) {
    deleted = nil
    guard !visible.isEmpty else { return }
    focus = min(max(0, focus + d), visible.count - 1)
  }

  public mutating func cycleProject(_ d: Int) {
    let slugs: [String?] = [nil] + projects.map(\.slug)
    let i = slugs.firstIndex(of: filter) ?? 0
    filter = slugs[(i + d + slugs.count) % slugs.count]
    focus = 0
    deleted = nil
  }

  public mutating func select(filter f: String?) { filter = f; focus = 0; deleted = nil }

  /// Odnośnik z rozmowy z Glauką: ekran wpisu, gdy jest na liście; nil albo nieznany wpis = lista bez filtra.
  public mutating func open(entry id: String?) {
    filter = nil
    deleted = nil
    if let id, let i = entries.firstIndex(where: { $0.id == id }) { focus = i; screen = .entry(id) } else { focus = 0; screen = .list }
  }
}
