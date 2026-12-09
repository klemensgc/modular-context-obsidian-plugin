// Settings › models: model i wysiłek Glauki osobno dla rozmowy (odpowiedzi, szkice, doradcy) i dla czytania agentów
// (karty, historia pracy) oraz ekran podrzędny `models › calls` z licznikiem wywołań według kategorii i budżetem dnia.
// Czysta logika: dane z usługi (`POST /api/glauka/models`), wiersze, fokus, pomoc, linia klawiszy i gesty. Rysuje
// aplikacja (`Settings/ModelsSettingsView.swift`) w jednej kolumnie 360 pt.
//
// Wartości pochodzą z zamkniętej listy (`haiku · sonnet · opus`, `low · medium · high`): gest wybiera tylko sąsiednią
// pozycję tej listy albo słowo z listy w pomocy, a usługa sprawdza je jeszcze raz przed zapisem i przed argv.
// Zmiana działa od następnego wywołania, bez przycisku zapisu. Widok pokazuje ją od razu; odpowiedź usługi (także błąd
// zapisu z poprzednimi wartościami) zastępuje ten stan, gdy żadna inna zmiana nie czeka na odpowiedź.
import Foundation

public struct ModelsChoice: Equatable, Sendable {
  public var model: String
  public var effort: String
  public init(model: String, effort: String) { self.model = model; self.effort = effort }
}

/// Licznik wywołań z usługi (`calls` w `/api/glauka/prompt` i `/api/glauka/models`).
public struct ModelsCalls: Equatable, Sendable {
  public var hour: Int
  public var limit: Int
  public var day: Int
  public var dayLimit: Int
  public var categories: [String: Int]
  /// Samoczynne czytanie stoi: `hour` albo `day`; nil = czyta.
  public var readingBlocked: String?
  public var readingResumesAt: Double?
  public init(hour: Int, limit: Int, day: Int, dayLimit: Int, categories: [String: Int], readingBlocked: String? = nil, readingResumesAt: Double? = nil) {
    self.hour = hour; self.limit = limit; self.day = day; self.dayLimit = dayLimit; self.categories = categories
    self.readingBlocked = readingBlocked; self.readingResumesAt = readingResumesAt
  }

  static func decode(_ o: [String: Any]) -> ModelsCalls? {
    func n(_ k: String) -> Int? { (o[k] as? NSNumber).map { max(0, $0.intValue) } }
    guard let hour = n("hour"), let day = n("day") else { return nil }
    var cats: [String: Int] = [:]
    for (k, v) in (o["categories"] as? [String: Any]) ?? [:] { if let x = v as? NSNumber { cats[k] = max(0, x.intValue) } }
    let blocked = (o["readingBlocked"] as? String).flatMap { $0 == "hour" || $0 == "day" ? $0 : nil }
    return ModelsCalls(hour: hour, limit: n("limit") ?? 60, day: day, dayLimit: n("dayLimit") ?? 800, categories: cats,
                       readingBlocked: blocked, readingResumesAt: (o["readingResumesAt"] as? NSNumber)?.doubleValue)
  }
}

public struct ModelsSnapshot: Equatable, Sendable {
  public var conversation: ModelsChoice
  public var reading: ModelsChoice
  public var rejectedConversation = false
  public var rejectedReading = false
  public var calls: ModelsCalls?
  public var claude = true
  public init(conversation: ModelsChoice, reading: ModelsChoice, rejectedConversation: Bool = false, rejectedReading: Bool = false,
              calls: ModelsCalls? = nil, claude: Bool = true) {
    self.conversation = conversation; self.reading = reading; self.rejectedConversation = rejectedConversation
    self.rejectedReading = rejectedReading; self.calls = calls; self.claude = claude
  }

  /// Ciało odpowiedzi trasy; wartość spoza listy = wartość domyślna grupy (usługa i tak takiej nie oddaje).
  public static func decode(_ data: Data) -> ModelsSnapshot? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let m = o["models"] as? [String: Any] else { return nil }
    func choice(_ k: String, _ d: ModelsChoice) -> ModelsChoice {
      let c = m[k] as? [String: Any] ?? [:]
      let model = (c["model"] as? String).flatMap { ModelsPane.models.contains($0) ? $0 : nil } ?? d.model
      let effort = (c["effort"] as? String).flatMap { ModelsPane.efforts.contains($0) ? $0 : nil } ?? d.effort
      return ModelsChoice(model: model, effort: effort)
    }
    let r = o["rejected"] as? [String: Any] ?? [:]
    return ModelsSnapshot(conversation: choice("conversation", ModelsPane.defaultConversation), reading: choice("reading", ModelsPane.defaultReading),
                          rejectedConversation: (r["conversation"] as? Bool) == true, rejectedReading: (r["reading"] as? Bool) == true,
                          calls: (o["calls"] as? [String: Any]).flatMap(ModelsCalls.decode), claude: (o["claude"] as? Bool) ?? true)
  }
}

/// Zmiana jednej grupy (ciało `POST /api/glauka/models`).
public struct ModelsPatch: Equatable, Sendable {
  public var group: String
  public var model: String?
  public var effort: String?
  public init(group: String, model: String? = nil, effort: String? = nil) { self.group = group; self.model = model; self.effort = effort }
  public var json: [String: Any] {
    var g: [String: Any] = [:]
    if let model { g["model"] = model }
    if let effort { g["effort"] = effort }
    return ["op": "set", group: g]
  }
}

public enum ModelsKey: Equatable, Sendable { case up, down, left, right, enter, escape, other }

public enum ModelsEffect: Equatable, Sendable {
  case none
  /// Zapis zmiany w usłudze.
  case set(ModelsPatch)
}

public struct ModelsPane: Equatable, Sendable {
  public static let models = ["haiku", "sonnet", "opus"]
  public static let efforts = ["low", "medium", "high"]
  public static let defaultConversation = ModelsChoice(model: "sonnet", effort: "medium")
  public static let defaultReading = ModelsChoice(model: "sonnet", effort: "low")
  public static let oldService = "Needs a newer modularOS background service."

  public enum Screen: Equatable, Sendable { case section, calls }
  /// Wiersz z fokusem na ekranie sekcji.
  public enum Row: Int, Equatable, Sendable, CaseIterable {
    case conversationModel, conversationEffort, readingModel, readingEffort, callsToday
    var group: String { self == .conversationModel || self == .conversationEffort ? "conversation" : "reading" }
    var isModel: Bool { self == .conversationModel || self == .readingModel }
  }
  /// Kategorie ekranu `calls`: słowo wiersza, klucz w `calls.categories`, zdanie pomocy.
  public static let categories: [(label: String, key: String, help: String)] = [
    ("talk", "talk", "You asking the superagent and its answers."),
    ("drafts", "draft", "Prompts the superagent wrote for your agents."),
    ("advisors", "advisor", "Answers from advisors in the menu."),
    ("notes", "vault", "The superagent writing notes into your vault."),
    ("agent cards", "card", "The superagent reading an agent when its turn ends."),
    ("quick checks", "light", "A short look after a small change: does the agent need you?"),
  ]
  public static let hourHelp = "Sixty calls an hour, so one busy hour cannot use up the day."
  public static let budgetHelp = "Counted again from 05:00. One agent can use at most 120 of them."
  /// Liczba znaków paska budżetu.
  public static let barChars = 44

  public enum Tone: Equatable, Sendable { case text, value, muted, waiting }

  /// Wiersz do narysowania.
  public enum Line: Equatable, Sendable {
    /// Nagłówek grupy na krawędzi kolumny, z przygaszonym opisem po prawej; nie bierze fokusu.
    case header(String, String)
    /// Wiersz z wartością po prawej (kolumna znaku: bursztynowy `?` albo pusto). `index` = pozycja fokusu.
    case value(index: Int, label: String, value: String, sign: Bool, focused: Bool, dimmed: Bool)
    /// Odstęp 6 pt.
    case gap
    /// Pasek budżetu: zużyte znaki i wszystkie.
    case bar(used: Int, total: Int)
    /// Wiersz stanu ze znakiem `?` (limit).
    case notice(String)
  }

  /// Pomoc wiersza z fokusem: opcje (bieżąca pogrubiona) i zdanie.
  public struct Help: Equatable, Sendable {
    public var options: [(word: String, current: Bool)]
    public var text: String
    public var dimmed: Bool
    public static func == (a: Help, b: Help) -> Bool {
      a.text == b.text && a.dimmed == b.dimmed && a.options.map(\.word) == b.options.map(\.word) && a.options.map(\.current) == b.options.map(\.current)
    }
  }

  public var snapshot: ModelsSnapshot?
  /// Usługa bez trasy (stara wersja).
  public var serviceTooOld = false
  /// Zdanie błędu (zapis albo odczyt), jeden wiersz pod listą.
  public var failure: String?
  /// Chwila ostatniego udanego odczytu.
  public private(set) var readAt: Date?
  /// Odczyt po udanym nie powiódł się: widok pokazuje dane z `readAt`.
  public private(set) var stale = false
  public private(set) var screen: Screen = .section
  public private(set) var focus = 0
  /// Zmiany wysłane, na które usługa jeszcze nie odpowiedziała.
  public private(set) var inFlight = 0
  /// Ostatni stan potwierdzony przez usługę: do niego wraca widok, gdy zapis się nie udał i usługa nie oddała wartości.
  public private(set) var confirmed: ModelsSnapshot?
  public var timeZone: TimeZone = .current

  public init(snapshot: ModelsSnapshot? = nil) { self.snapshot = snapshot; confirmed = snapshot }

  var disabled: Bool { serviceTooOld || snapshot?.claude == false || snapshot == nil }

  public var title: String { screen == .section ? "models" : "models › calls" }
  /// Wartość po prawej w tytule: `needs Claude` w sekcji bez Claude Code, licznik dnia na ekranie `calls`.
  public var titleValue: String? {
    if screen == .calls, let c = snapshot?.calls { return "\(c.day) of \(c.dayLimit)" }
    if screen == .section, snapshot?.claude == false { return NeedsClaude.label }
    return nil
  }

  private func choice(_ g: String) -> ModelsChoice {
    g == "conversation" ? (snapshot?.conversation ?? Self.defaultConversation) : (snapshot?.reading ?? Self.defaultReading)
  }
  private func rejected(_ g: String) -> Bool { g == "conversation" ? snapshot?.rejectedConversation == true : snapshot?.rejectedReading == true }

  public var lines: [Line] {
    switch screen {
    case .section:
      let r = Row.allCases
      func v(_ row: Row, _ label: String, _ value: String, sign: Bool = false) -> Line {
        .value(index: row.rawValue, label: label, value: value, sign: sign, focused: focus == row.rawValue, dimmed: disabled)
      }
      let c = choice("conversation"), rd = choice("reading")
      var out: [Line] = [.header("conversation", "answers, drafts, advisors"),
                         v(r[0], "model", c.model), v(r[1], "effort", c.effort, sign: rejected("conversation")),
                         .header("reading agents", "cards, work history"),
                         v(r[2], "model", rd.model), v(r[3], "effort", rd.effort, sign: rejected("reading")), .gap]
      let calls = snapshot?.calls.map { "\($0.day) of \($0.dayLimit)" } ?? "–"
      out.append(.value(index: Row.callsToday.rawValue, label: "calls today", value: calls, sign: false, focused: focus == Row.callsToday.rawValue,
                        dimmed: snapshot?.calls == nil))
      return out
    case .calls:
      let c = snapshot?.calls
      var out: [Line] = Self.categories.enumerated().map { i, k in
        .value(index: i, label: k.label, value: String(c?.categories[k.key] ?? 0), sign: false, focused: focus == i, dimmed: false)
      }
      let used = c.map { $0.dayLimit > 0 ? min(Self.barChars, Int((Double($0.day) / Double($0.dayLimit) * Double(Self.barChars)).rounded(.down))) : 0 } ?? 0
      out.append(.bar(used: used, total: Self.barChars))
      out.append(.gap)
      out.append(.value(index: 6, label: "this hour", value: c.map { "\($0.hour) of \($0.limit)" } ?? "–", sign: false, focused: focus == 6, dimmed: false))
      out.append(.value(index: 7, label: "daily budget", value: c.map { String($0.dayLimit) } ?? "–", sign: false, focused: focus == 7, dimmed: false))
      if let n = limitNotice { out.append(.notice(n)) }
      return out
    }
  }

  /// Zdanie limitu z godziną wznowienia (ta sama co na karcie agenta).
  public var limitNotice: String? {
    guard let c = snapshot?.calls, let b = c.readingBlocked else { return nil }
    let at = c.readingResumesAt.map { Self.hhmm($0, timeZone) } ?? (b == "day" ? "05:00" : "the next hour")
    // Usługa wstrzymuje samo czytanie już przy 80% dnia; budżet jest zużyty dopiero przy dayLimit.
    if b == "day" && c.day < c.dayLimit {
      return "The superagent is saving the rest of today’s budget. It reads agents on its own again at \(at)."
    }
    return b == "day" ? "Today’s budget is used. The superagent reads agents again at \(at). Agent rows show what the code knows."
      : "This hour’s calls are used. The superagent reads agents again at \(at)."
  }

  static func hhmm(_ ms: Double, _ tz: TimeZone) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    let d = cal.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ms / 1000))
    return String(format: "%02d:%02d", d.hour ?? 0, d.minute ?? 0)
  }

  public var help: Help? {
    switch screen {
    case .calls:
      if focus < Self.categories.count { return Help(options: [], text: Self.categories[focus].help, dimmed: false) }
      return Help(options: [], text: focus == 6 ? Self.hourHelp : Self.budgetHelp, dimmed: false)
    case .section:
      guard let row = Row(rawValue: focus) else { return nil }
      if serviceTooOld { return Help(options: [], text: Self.oldService, dimmed: true) }
      if row == .callsToday {
        return Help(options: [], text: "Model calls the superagent made since 05:00, on your Claude account. Open to see what they were for.", dimmed: false)
      }
      let c = choice(row.group)
      let list = row.isModel ? Self.models : Self.efforts
      let current = row.isModel ? c.model : c.effort
      let options = list.map { ($0, $0 == current) }
      if snapshot?.claude == false { return Help(options: options, text: NeedsClaude.glaukaSettings, dimmed: true) }
      if !row.isModel, rejected(row.group) {
        return Help(options: options, text: "\(c.model.prefix(1).uppercased() + c.model.dropFirst()) did not take this effort level. The superagent answered without it. Pick another level.", dimmed: false)
      }
      let text: String
      switch row {
      case .conversationModel: text = "The superagent answers and drafts with it. Say “use Opus” to switch for one chat."
      case .conversationEffort: text = "How long the superagent thinks before it answers. Higher is slower and uses more of your plan."
      case .readingModel: text = "The superagent reads an agent with it when a turn ends."
      default: text = "The superagent reads an agent when its turn ends. Low keeps the cards current."
      }
      return Help(options: options, text: text, dimmed: false)
    }
  }

  public var keys: GlaukaKeyLine {
    switch screen {
    case .calls: return GlaukaKeyLine([GlaukaSurface.Key("↑↓", "row"), GlaukaSurface.Key("esc", "back")])
    case .section:
      if focus == Row.callsToday.rawValue {
        return GlaukaKeyLine(snapshot?.calls == nil ? [GlaukaSurface.Key("↑↓", "row")] : [GlaukaSurface.Key("↑↓", "row"), GlaukaSurface.Key("↵", "details")])
      }
      return GlaukaKeyLine(disabled ? [GlaukaSurface.Key("↑↓", "row")] : [GlaukaSurface.Key("↑↓", "row"), GlaukaSurface.Key("←→", "change")])
    }
  }

  private var focusCount: Int { screen == .section ? Row.allCases.count : Self.categories.count + 2 }

  /// Klawisz z widoku. Powtórzenie przytrzymanej strzałki chodzi po wierszach, ale nie zmienia wartości.
  public mutating func key(_ k: ModelsKey, isRepeat: Bool = false) -> ModelsEffect {
    switch k {
    case .up: focus = max(0, focus - 1); return .none
    case .down: focus = min(focusCount - 1, focus + 1); return .none
    case .left, .right:
      guard screen == .section, !isRepeat else { return .none }
      return step(k == .right ? 1 : -1)
    case .enter:
      if screen == .section, focus == Row.callsToday.rawValue, snapshot?.calls != nil { screen = .calls; focus = 0 }
      return .none
    case .escape:
      if screen == .calls { screen = .section; focus = Row.callsToday.rawValue }
      return .none
    case .other: return .none
    }
  }

  /// Klik w wiersz: fokus; na wierszu `calls today` od razu ekran licznika.
  public mutating func tapRow(_ index: Int) -> ModelsEffect {
    guard index >= 0, index < focusCount else { return .none }
    focus = index
    if screen == .section, index == Row.callsToday.rawValue { return key(.enter) }
    return .none
  }

  /// Klik w słowo opcji w pomocy wiersza z fokusem.
  public mutating func pick(_ word: String) -> ModelsEffect {
    guard screen == .section, let row = Row(rawValue: focus), row != .callsToday, !disabled else { return .none }
    let list = row.isModel ? Self.models : Self.efforts
    guard list.contains(word) else { return .none }
    return choose(row, word)
  }

  private mutating func step(_ d: Int) -> ModelsEffect {
    guard let row = Row(rawValue: focus), row != .callsToday, !disabled else { return .none }
    let c = choice(row.group)
    let list = row.isModel ? Self.models : Self.efforts
    let cur = list.firstIndex(of: row.isModel ? c.model : c.effort) ?? 0
    let next = cur + d
    guard list.indices.contains(next) else { return .none }   // nie wychodzi poza listę
    return choose(row, list[next])
  }

  private mutating func choose(_ row: Row, _ word: String) -> ModelsEffect {
    guard var s = snapshot else { return .none }
    var c = row.group == "conversation" ? s.conversation : s.reading
    if (row.isModel ? c.model : c.effort) == word { return .none }
    if row.isModel { c.model = word } else { c.effort = word }
    if row.group == "conversation" { s.conversation = c } else { s.reading = c }
    snapshot = s
    failure = nil
    inFlight += 1
    return .set(ModelsPatch(group: row.group, model: row.isModel ? word : nil, effort: row.isModel ? nil : word))
  }

  /// Zdanie, gdy usługa nie odpowiedziała na odczyt, a danych jeszcze nie ma.
  public static let noAnswer = "The background service did not answer."

  /// Zdanie pod listą, gdy widok pokazuje dane z ostatniego udanego odczytu.
  public var staleNotice: String? {
    guard stale, let at = readAt else { return nil }
    return "Showing values from \(Self.hhmm(at.timeIntervalSince1970 * 1000, timeZone)). The background service is not answering."
  }

  /// Odczyt z usługi się nie udał (brak odpowiedzi albo błąd). Bez danych = zdanie błędu; z danymi = oznaczone czasem
  /// ostatniego udanego odczytu.
  public mutating func readFailed() {
    if snapshot == nil { failure = Self.noAnswer } else { stale = true }
  }

  /// Odczyt z usługi (wejście w sekcję, odświeżenie). Gdy zmiana czeka na odpowiedź, wybory zostają, liczniki się zmieniają.
  /// Udany odczyt zdejmuje zdanie o braku odpowiedzi i oznaczenie starych danych (błąd zapisu zostaje).
  public mutating func loaded(_ s: ModelsSnapshot?, tooOld: Bool = false, at now: Date = Date()) {
    serviceTooOld = tooOld
    guard let s else { return }
    if failure == Self.noAnswer { failure = nil }
    stale = false
    readAt = now
    confirmed = s
    if inFlight > 0, let cur = snapshot {
      var merged = s
      merged.conversation = cur.conversation
      merged.reading = cur.reading
      snapshot = merged
    } else { snapshot = s }
  }

  /// Odpowiedź na zapis: `snapshot` z ciała (przy błędzie zapisu to poprzednie wartości usługi), `ok` = 200.
  public mutating func saved(_ s: ModelsSnapshot?, ok: Bool) {
    inFlight = max(0, inFlight - 1)
    if !ok { failure = "The superagent could not save this. The usual model stays." }
    if let s { confirmed = s }
    // Bez odpowiedzi usługi (błąd sieci) widok wraca do ostatniego potwierdzonego stanu, nie zostaje przy niezapisanym.
    if inFlight == 0, let c = s ?? (ok ? nil : confirmed) { snapshot = c }
  }
}
