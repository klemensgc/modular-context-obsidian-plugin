// Odpowiedź Glauki o historii pracy i o plikach (paczka II-4): wiersze-odnośniki pod odpowiedzią, zdanie o źródle i karta
// prośby o odczyt pliku spoza projektów i notatek. Czysta logika: dane z usługi (`plan.glauka.links`, `source`, `reads`),
// tekst wiersza, fokus odnośników (`↑` z pola pytania), linia klawiszy i trasa gestów. Rysuje aplikacja.
//
// Odnośnik powstaje wyłącznie z pola `links`, które usługa składa z identyfikatorów wpisów; tekst odpowiedzi modelu,
// który wygląda jak odnośnik, zostaje zwykłym tekstem. Odczyt pliku po prośbie to podniesienie zaufania: wykonuje go
// tylko `⌘↵` (nie powtórzenie przytrzymanego klawisza) albo klik w słowa `read once`; sam `↵` niczego nie czyta.
import Foundation

/// Odnośnik pod odpowiedzią: wpis historii pracy albo cała historia.
public struct GlaukaLink: Equatable, Sendable, Identifiable {
  public enum Kind: String, Equatable, Sendable { case work, all }
  public var kind: Kind
  public var entry: String
  public var title: String
  public var outcome: WorkOutcome
  /// Koniec sesji (ms); przy `all` zero.
  public var ended: Double
  public var project: String
  public var facts: Bool
  /// Liczba wpisów całej historii (`all`).
  public var count: Int

  public var id: String { kind == .all ? "all" : entry }

  public init(kind: Kind, entry: String = "", title: String = "", outcome: WorkOutcome = .unknown, ended: Double = 0, project: String = "",
              facts: Bool = false, count: Int = 0) {
    self.kind = kind
    self.entry = entry
    self.title = title
    self.outcome = outcome
    self.ended = ended
    self.project = project
    self.facts = facts
    self.count = count
  }

  /// Pole z usługi; zły kształt = nil (pomijany). Identyfikator wpisu tylko w formie `w_` + 8 znaków szesnastkowych.
  public static func decode(_ v: Any) -> GlaukaLink? {
    guard let o = v as? [String: Any], let k = (o["kind"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
    if k == .all {
      guard let n = (o["count"] as? NSNumber)?.intValue, n > 0 else { return nil }
      return GlaukaLink(kind: .all, count: n)
    }
    guard let id = o["id"] as? String, id.range(of: "^w_[0-9a-f]{8}$", options: .regularExpression) != nil,
          let title = GlaukaSuggestion.str(o["title"], max: 120) else { return nil }
    return GlaukaLink(kind: .work, entry: id, title: AgentCardData.oneLine(title),
                      outcome: (o["outcome"] as? String).flatMap(WorkOutcome.init(rawValue:)) ?? .unknown,
                      ended: (o["ended"] as? NSNumber)?.doubleValue ?? 0, project: (o["project"] as? String) ?? "",
                      facts: (o["facts"] as? Bool) ?? false)
  }

  /// Znak w kolumnie znaku (jak wiersz zakładki Work; wpis z samych faktów i cała historia bez znaku).
  public var sign: String { kind == .all || facts ? "" : outcome.sign }
  /// Temat po lewej: tytuł wpisu albo `work history`.
  public var text: String { kind == .all ? "work history" : title }
  /// Wartość po prawej: data względna albo liczba wpisów.
  public func right(nowMs: Double, calendar: Calendar = .current) -> String {
    kind == .all ? "\(count) entr\(count == 1 ? "y" : "ies")" : GalleryWorkModel.relativeDate(ended, nowMs: nowMs, calendar: calendar)
  }
}

/// Plik z wiadomości: prośba o zgodę na odczyt albo odmowa z powodem.
public struct GlaukaReadAsk: Equatable, Sendable, Identifiable {
  public enum State: String, Equatable, Sendable { case ask, refused }
  public var state: State
  /// Identyfikator prośby (tylko `ask`).
  public var request: String
  public var path: String
  /// `outside` = poza projektami i notatkami, `card` = plik z karty agenta, `link` = plik z innymi dowiązaniami twardymi;
  /// przy odmowie powód z usługi.
  public var why: String
  public var note: String

  public var id: String { state == .ask ? request : "refused:\(path)" }

  public init(state: State, request: String = "", path: String, why: String, note: String = "") {
    self.state = state
    self.request = request
    self.path = path
    self.why = why
    self.note = note
  }

  public static func decode(_ v: Any) -> GlaukaReadAsk? {
    guard let o = v as? [String: Any], let s = (o["state"] as? String).flatMap(State.init(rawValue:)),
          let path = GlaukaSuggestion.str(o["path"], max: 200) else { return nil }
    let why = (o["why"] as? String) ?? ""
    switch s {
    case .ask:
      guard let id = o["id"] as? String, id.range(of: "^r_[0-9a-f]{24}$", options: .regularExpression) != nil,
            why == "outside" || why == "card" || why == "link" else { return nil }
      return GlaukaReadAsk(state: .ask, request: id, path: AgentCardData.oneLine(path), why: why)
    case .refused:
      return GlaukaReadAsk(state: .refused, path: AgentCardData.oneLine(path), why: why,
                           note: GlaukaSuggestion.str(o["note"], max: 60) ?? "not read")
    }
  }

  /// Wiersz karty prośby: `Read ~/docs/plan.md?`.
  public var question: String { "Read \(path)?" }
  /// Zdanie pod pytaniem: skąd prośba i co się stanie.
  public var help: String {
    switch why {
    case "card": return "An agent listed this file. Glauka reads it once, for this answer, only after your OK."
    case "link": return "This file has other names (hard links) that Glauka cannot check. Glauka reads it once, only after your OK."
    default: return "It is outside your projects and notes. Glauka reads it once, for this answer."
    }
  }
  /// Wiersz odmowy: `plan.md · private folder, never read`.
  public var refusedLine: String { "\(path) · \(note)" }
}

public enum GlaukaLinks {
  /// Linia klawiszy przy fokusie na odnośniku.
  public static func keys(_ link: GlaukaLink) -> GlaukaKeyLine {
    GlaukaKeyLine([.init("↵", link.kind == .all ? "open history" : "open entry"), .init("↑↓", "link"), .init("esc", "")], [.init("⌘D", "speak")])
  }

  /// Linia klawiszy, gdy czeka prośba o odczyt: `⌘↵ read once`, klikalne `no`, `esc`.
  public static let readKeys = GlaukaKeyLine([.init("⌘↵", "read once"), .init("", "no"), .init("esc", "")], [.init("⌘D", "speak")])

  public enum ReadAction: Equatable, Sendable { case read, deny, none }

  /// Gest przy prośbie o odczyt: `⌘↵` albo klik w `read once` czyta, `no` odmawia. Powtórzenie przytrzymanego klawisza
  /// i sam `↵` nie robią nic.
  public static func readRoute(_ k: GlaukaSurface.Key, isRepeat: Bool) -> ReadAction {
    if isRepeat { return .none }
    switch (k.key, k.word) {
    case ("⌘↵", _), (_, "read once"): return .read
    case ("", "no"): return .deny
    default: return .none
    }
  }

  /// Klawisz pola pytania przy odnośnikach.
  public enum Key: Equatable, Sendable { case up, down, enter, escape }
  public enum Action: Equatable, Sendable { case none, open(GlaukaLink), leave }

  /// Fokus odnośników: `↑` z pola (puste pole) wchodzi na ostatni odnośnik najnowszej odpowiedzi, `↑↓` chodzi między nimi,
  /// `↓` za ostatnim wraca do pola, `↵` otwiera, `esc` wraca do pola. `focus` = indeks odnośnika albo nil (pole).
  /// Zwraca nowy fokus, akcję i czy klawisz został obsłużony (nieobsłużony idzie do pola tekstu).
  public static func route(_ k: Key, focus: Int?, links: [GlaukaLink], draftEmpty: Bool, isRepeat: Bool) -> (focus: Int?, action: Action, handled: Bool) {
    guard !links.isEmpty else { return (nil, .none, false) }
    guard let f = focus, links.indices.contains(f) else {
      return k == .up && draftEmpty ? (links.count - 1, .none, true) : (nil, .none, false)
    }
    switch k {
    case .up: return (max(0, f - 1), .none, true)
    case .down: return f + 1 < links.count ? (f + 1, .none, true) : (nil, .leave, true)
    case .enter: return (f, isRepeat ? .none : .open(links[f]), true)
    case .escape: return (nil, .leave, true)
    }
  }
}
