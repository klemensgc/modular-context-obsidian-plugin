// Karta agenta na lewej powierzchni Glauki (`Glauka › <agent>`): co Glauka wie o jednej sesji. Czysta logika: dane z
// usługi (`POST /api/glauka/card`), wiersz tytułu, metryczka, wiersze karty, wiersz czasu w każdym stanie czytania,
// linia klawiszy i wysokość. Rysuje aplikacja (`Widget/AgentCardSurfaceView.swift`).
//
// Treść karty pochodzi z transkryptu agenta, czyli z treści niezaufanej: widok rysuje ją wyłącznie jako zwykły tekst,
// a karta nie ma gestu, który działa na agenta (odpowiedź, wysyłka, szkic). Karta z samych faktów nie pokazuje żadnego
// pola modelu, nawet gdy usługa je przyśle.
import CoreGraphics
import Foundation

/// Karta z usługi.
public struct AgentCardData: Equatable, Sendable {
  public enum ReadState: String, Equatable, Sendable, CaseIterable {
    case fresh, stale, reading, limit, secret, `private`, codex
    /// Brak danych (usługa: `none`). Nie `none`, żeby nie mylić z `Optional.none`.
    case empty = "none"
    /// Sesja Codexa bez Claude Code na Macu (Glauka czyta przez `claude -p`): bez czytania i bez `⌘R`.
    case needsClaude = "needs-claude"
  }

  public var id: String
  public var state: ReadState
  /// Tury, których Glauka nie przeczytała (stan `stale`).
  public var behind: Int
  /// Koniec limitu (ms), stan `limit`.
  public var resumesAt: Double?
  /// `hour`, `day` albo `session`.
  public var limit: String?
  public var topic: String
  public var goal: String
  public var done: [String]
  public var now: String
  public var wants: String
  public var project: String
  public var branch: String
  public var provider: String
  public var model: String
  public var files: [String]
  public var commits: [String]
  public var turns: Int
  /// Kiedy Glauka czytała (ms); 0 = nigdy.
  public var at: Double

  public init(id: String, state: ReadState, behind: Int = 0, resumesAt: Double? = nil, limit: String? = nil, topic: String = "",
              goal: String = "", done: [String] = [], now: String = "", wants: String = "", project: String = "",
              branch: String = "", provider: String = "claude", model: String = "", files: [String] = [],
              commits: [String] = [], turns: Int = 0, at: Double = 0) {
    self.id = id; self.state = state; self.behind = behind; self.resumesAt = resumesAt; self.limit = limit
    self.topic = topic; self.goal = goal; self.done = done; self.now = now; self.wants = wants
    self.project = project; self.branch = branch; self.provider = provider; self.model = model
    self.files = files; self.commits = commits; self.turns = turns; self.at = at
  }

  /// Karta z samych faktów: sekret w rozmowie albo projekt prywatny.
  public var factsOnly: Bool { state == .secret || state == .private }

  /// `{ok, card: {id, state, behind, resumesAt, limit, card: {...} | null}}`. Pola spoza listy są pomijane; teksty
  /// przycięte do limitów karty (usługa przycina tak samo).
  public static func decode(_ o: [String: Any]) -> AgentCardData? {
    guard let c = o["card"] as? [String: Any], let id = c["id"] as? String,
          let st = (c["state"] as? String).flatMap(ReadState.init(rawValue:)) else { return nil }
    var d = AgentCardData(id: id, state: st)
    d.behind = max(0, (c["behind"] as? NSNumber)?.intValue ?? 0)
    d.resumesAt = (c["resumesAt"] as? NSNumber)?.doubleValue
    d.limit = c["limit"] as? String
    guard let k = c["card"] as? [String: Any] else { return d }
    func s(_ key: String, _ max: Int) -> String { SurfaceYield.cut(oneLine(k[key] as? String ?? ""), to: max) }
    func list(_ key: String, _ n: Int, _ max: Int) -> [String] {
      ((k[key] as? [Any]) ?? []).compactMap { $0 as? String }.prefix(n).map { SurfaceYield.cut(oneLine($0), to: max) }
    }
    d.project = s("project", 80); d.branch = s("branch", 80); d.model = s("model", 60)
    d.provider = s("provider", 20).isEmpty ? "claude" : s("provider", 20)
    d.files = list("files", 12, 160); d.commits = list("commits", 8, 12)
    d.turns = max(0, (k["turns"] as? NSNumber)?.intValue ?? 0)
    d.at = (k["at"] as? NSNumber)?.doubleValue ?? 0
    if !d.factsOnly {
      d.topic = s("topic", 55); d.goal = s("goal", 160); d.done = list("done", 5, 120)
      d.now = s("now", 160); d.wants = s("wants", 200)
    }
    return d
  }

  /// Jedna linia bez znaków sterujących i znaków kierunku pisma (treść z transkryptu).
  static func oneLine(_ s: String) -> String {
    let banned = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{2028}\u{2029}\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}"))
    let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.map { banned.contains($0) ? " " : $0 }))
    return cleaned.split(whereSeparator: { $0 == " " }).joined(separator: " ")
  }
}

public enum AgentCardSurface {
  /// Stan agenta w tytule: kropka w barwie stanu (agent, który skończył, ma zieloną) i słowo.
  public static func agentState(_ s: WidgetRowState) -> (word: String, dot: WidgetTabState) {
    switch s {
    case .question, .permission, .waiting: return ("needs you", .needs)
    case .failed: return ("stuck", .stuck)
    case .done: return ("finished", .done)
    case .working: return ("working", .working)
    case .idle: return ("idle", .idle)
    }
  }

  /// Model w metryczce: `claude-sonnet-5-5` → `sonnet`.
  public static func shortModel(_ m: String) -> String {
    for name in ["opus", "sonnet", "haiku", "fable"] where m.lowercased().contains(name) { return name }
    return m
  }

  /// `storefront · feat/two-step · Claude sonnet` (jedna linia, cięta na końcu przez widok).
  public static func meta(_ c: AgentCardData?, project fallback: String = "") -> String {
    let project = c.map { $0.project.isEmpty ? fallback : $0.project } ?? fallback
    let provider = (c?.provider ?? "claude") == "codex" ? "Codex" : "Claude"
    let model = c.map { shortModel($0.model) } ?? ""
    return [project, c?.branch ?? "", model.isEmpty ? "" : "\(provider) \(model)"].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// Wiersz karty: etykieta w kolumnie 36 pt i treść. `done` niesie pozycje z `✓`.
  public struct Row: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case text, value, muted }
    public var label: String
    public var text: String
    public var items: [String]
    public var tone: Tone
    public init(_ label: String, _ text: String, items: [String] = [], tone: Tone) {
      self.label = label; self.text = text; self.items = items; self.tone = tone
    }
  }

  /// Etykiety mają najwyżej 4 znaki (kolumna 36 pt): `goal`, `done`, `now`, `asks`.
  public static let labels = ["goal", "done", "now", "asks"]

  /// Wiersze karty. W stanach nieaktualna, czyta i limit `now` i `asks` szarzeją. Karta z samych faktów i brak danych
  /// nie mają wierszy modelu.
  public static func rows(_ c: AgentCardData) -> [Row] {
    guard !c.factsOnly, c.state != .empty, c.state != .codex, c.state != .needsClaude else { return [] }
    let dim = c.state == .stale || c.state == .reading || c.state == .limit
    var out: [Row] = []
    if !c.goal.isEmpty { out.append(Row("goal", c.goal, tone: .value)) }
    if !c.done.isEmpty { out.append(Row("done", "", items: c.done, tone: .value)) }
    if !c.now.isEmpty { out.append(Row("now", c.now, tone: dim ? .muted : .text)) }
    out.append(c.wants.isEmpty ? Row("asks", "nothing", tone: .muted) : Row("asks", c.wants, tone: dim ? .muted : .text))
    return out
  }

  /// Tabela faktów (karta z samych faktów): etykieta w kolumnie 86 pt, wartość.
  public static func facts(_ c: AgentCardData, agent: String) -> [(label: String, value: String)] {
    [("project", c.project.isEmpty ? "—" : c.project),
     ("branch", c.branch.isEmpty ? "—" : c.branch),
     ("files", "\(c.files.count)"),
     ("commits", "\(c.commits.count)"),
     ("turns", "\(c.turns)"),
     ("agent", [agent, shortModel(c.model)].filter { !$0.isEmpty }.joined(separator: " · "))]
  }

  /// Zdanie pod tytułem karty z samych faktów (znak `–`).
  public static func factsLine(_ c: AgentCardData) -> String? {
    switch c.state {
    case .secret: return "This session contains a secret. Glauka kept the facts only."
    case .private: return "Private project. Glauka keeps the facts only."
    default: return nil
    }
  }

  /// Wiersz czasu: znak w kolumnie (nil = bez znaku, `dot` = miedziana kropka), tekst i barwa.
  public struct TimeLine: Equatable, Sendable {
    public enum Sign: Equatable, Sendable { case blank, dot, middot, question }
    public enum Tone: Equatable, Sendable { case muted, value, text }
    public var sign: Sign
    public var text: String
    public var tone: Tone
  }

  /// `as of 14:00`, potem `N min ago` do 59 minut, `N h ago` do końca dnia, dalej sama godzina z datą
  /// (`as of Nov 17, 16:40`).
  public static func asOf(_ atMs: Double, nowMs: Double, calendar: Calendar = .current) -> (asOf: String, ago: String?) {
    let at = Date(timeIntervalSince1970: atMs / 1000)
    let now = Date(timeIntervalSince1970: nowMs / 1000)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    if calendar.isDate(at, inSameDayAs: now) {
      f.dateFormat = "HH:mm"
      let mins = max(0, Int((nowMs - atMs) / 60_000))
      let ago = mins < 1 ? "just now" : mins < 60 ? "\(mins) min ago" : "\(mins / 60) h ago"
      return ("as of \(f.string(from: at))", ago)
    }
    f.dateFormat = calendar.component(.year, from: at) == calendar.component(.year, from: now) ? "MMM d, HH:mm" : "MMM d, yyyy, HH:mm"
    return ("as of \(f.string(from: at))", nil)
  }

  static func hhmm(_ ms: Double, calendar: Calendar) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: ms / 1000))
  }

  static func turns(_ n: Int) -> String { n == 1 ? "1 turn" : "\(n) turns" }

  /// Wiersz czasu dla stanu czytania (tabela 3.3). `agentDone`: agent skończył (świeża karta mówi o końcu tury).
  public static func timeLine(_ c: AgentCardData, agent: String, agentDone: Bool, nowMs: Double,
                              calendar: Calendar = .current) -> TimeLine {
    let t = asOf(c.at, nowMs: nowMs, calendar: calendar)
    switch c.state {
    case .private where c.at <= 0:
      // Projekt prywatny przed pierwszą kartą: bez daty czytania i bez zapowiedzi czytania.
      return TimeLine(sign: .middot, text: "Nothing read yet.", tone: .value)
    case .fresh, .secret, .private:
      if agentDone { return TimeLine(sign: .blank, text: "\(t.asOf) · end of the last turn · \(turns(c.turns))", tone: .muted) }
      return TimeLine(sign: .blank, text: [t.asOf, t.ago, turns(c.turns)].compactMap { $0 }.joined(separator: " · "), tone: .muted)
    case .stale:
      return TimeLine(sign: .middot, text: "\(t.asOf) · \(turns(max(1, c.behind))) behind", tone: .value)
    case .reading:
      return TimeLine(sign: .dot, text: c.behind > 0 ? "reading \(c.behind) new \(c.behind == 1 ? "turn" : "turns")…" : "reading…", tone: .value)
    case .empty:
      return TimeLine(sign: .middot, text: "Nothing read yet. Glauka reads \(agent) when its first turn ends.", tone: .value)
    case .codex:
      return TimeLine(sign: .middot, text: "Glauka does not read Codex sessions yet.", tone: .value)
    case .needsClaude:
      return TimeLine(sign: .middot, text: NeedsClaude.codexCard, tone: .value)
    case .limit:
      let at = c.resumesAt.map { hhmm($0, calendar: calendar) } ?? "05:00"
      let text: String
      switch c.limit {
      case "day": text = "Glauka used today’s calls. Reading resumes at \(at)."
      case "session": text = "Glauka read \(agent) often today. Reading resumes at \(at)."
      default: text = "Glauka used this hour’s calls. Reading resumes at \(at)."
      }
      return TimeLine(sign: .question, text: text, tone: .text)
    }
  }

  /// Czy `⌘R` działa w tym stanie (bez niego w czytaniu, przy limicie, w projekcie prywatnym, dla Codexa i bez Claude Code).
  public static func canRead(_ s: AgentCardData.ReadState) -> Bool {
    switch s {
    case .reading, .limit, .private, .codex, .needsClaude: return false
    default: return true
    }
  }

  /// Linia klawiszy: po lewej `↵ terminal` (albo `↵ answer`, gdy agent czeka) i `esc back` (z rozmowy) albo samo `esc`
  /// (z menu); po prawej pozycja poboczna `⌘R read again` / `read now`, gdy czytanie jest możliwe.
  public static func keys(_ s: AgentCardData.ReadState?, waiting: Bool, fromConversation: Bool) -> GlaukaKeyLine {
    let left: [GlaukaSurface.Key] = [.init("↵", waiting ? "answer" : "terminal"), .init("esc", fromConversation ? "back" : "")]
    var right: [GlaukaSurface.Key] = []
    if let s, canRead(s) { right.append(.init("⌘R", s == .empty ? "read now" : "read again")) }
    return GlaukaKeyLine(left, right)
  }

  /// Gest na karcie. Karta nie ma gestu, który pisze do agenta: `↵` otwiera prawdziwy terminal albo prawdziwe pytanie
  /// z hooka, `⌘R` czyta jeszcze raz, `esc` wraca. Powtórzenie przytrzymanego `⌘R` nie czyta drugi raz.
  public enum Action: Equatable, Sendable { case terminal, answer, read, back, none }

  public static func route(_ key: String, state: AgentCardData.ReadState?, waiting: Bool, isRepeat: Bool) -> Action {
    switch key {
    case "↵": return isRepeat ? .none : (waiting ? .answer : .terminal)
    case "⌘R": return isRepeat || !(state.map(canRead) ?? false) ? .none : .read
    case "esc": return .back
    default: return .none
    }
  }

  /// Wysokość karty (pt) przy szerokości 360: wnętrze, tytuł, temat (1–2 wiersze), metryczka, wiersze, wiersz czasu
  /// i linia klawiszy; najwyżej `SurfaceTokens.maxHeight` (środek się przewija).
  public static func height(_ c: AgentCardData, width: CGFloat = SurfaceTokens.width) -> CGFloat {
    let lead = SurfaceTokens.bodyLeading
    let bodyChars = SurfaceYield.bodyChars(width: width)
    let rowChars = max(1, bodyChars - Int((SurfaceTokens.labelColShort / SurfaceTokens.charWidth).rounded(.up)))
    let lines = { (s: String, chars: Int) -> CGFloat in CGFloat(max(1, Int(ceil(Double(s.count) / Double(max(1, chars)))))) }
    var h = SurfaceTokens.padTop + SurfaceTokens.rowHeight
    if c.factsOnly || c.state == .empty || c.state == .codex || c.state == .needsClaude {
      if c.factsOnly { h += lead + SurfaceTokens.partGap + 6 * lead }
    } else {
      h += min(2, lines(c.topic, bodyChars)) * lead
      for r in rows(c) {
        h += r.items.isEmpty ? lines(r.text, rowChars) * lead : r.items.reduce(0) { $0 + lines($1, rowChars - 2) * lead }
      }
      h += SurfaceTokens.partGap
    }
    h += lead + SurfaceTokens.partGap + lead
    h += SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight + SurfaceTokens.padBottom
    return min(SurfaceTokens.maxHeight, h)
  }
}

/// Co stoi na lewej powierzchni Glauki obok karty agenta: rozmowa, szkic albo Look i widoczność postaci. Karta zastępuje
/// rozmowę tylko do następnego zdarzenia rozmowy; potem ustępuje (`AgentCardSurface.yields`).
public struct AgentCardMark: Equatable, Sendable {
  public var talkOpen: Bool
  /// Pytanie czeka na odpowiedź.
  public var asking: Bool
  /// Ślad wymian rozmowy: liczba i chwila ostatniej odpowiedzi (nowa odpowiedź albo nowy wątek go zmienia).
  public var answers: String
  /// Szkic albo Look w toku.
  public var loop: Bool
  /// Postać widoczna (schowana albo wyłączona Glauka = false).
  public var shown: Bool

  public init(talkOpen: Bool, asking: Bool, answers: String, loop: Bool, shown: Bool) {
    self.talkOpen = talkOpen; self.asking = asking; self.answers = answers; self.loop = loop; self.shown = shown
  }

  public init(conversation c: GlaukaConversation, loop: Bool, shown: Bool) {
    self.init(talkOpen: c.isOpen, asking: c.pending != nil, answers: "\(c.exchanges.count):\(c.exchanges.last?.at ?? 0)",
              loop: loop, shown: shown)
  }
}

extension AgentCardSurface {
  /// Karta ustępuje rozmowie, gdy coś zaczyna się na nowo: rozmowa się otwiera, pada nowe pytanie, przychodzi odpowiedź
  /// albo nowy wątek, zaczyna się szkic albo Look, Glauka się chowa albo wyłącza. Samo trwanie rozmowy pod kartą nic nie
  /// zmienia (karta otwarta z rozmowy wraca do niej przez `esc back`).
  public static func yields(from old: AgentCardMark, to new: AgentCardMark) -> Bool {
    (old.shown && !new.shown) || (!old.talkOpen && new.talkOpen) || (!old.asking && new.asking)
      || old.answers != new.answers || (!old.loop && new.loop)
  }
}
