// Okno Secrets w jednej kolumnie (kadr B8): ekrany, wiersze 22 pt z fokusem przypiętym do id, klawiatura okna i linia
// klawiszy jako czysta logika. Treść ekranów układa aplikacja (`moduleONE/Vault/VaultWindow.swift`); tu tylko gesty.
//
// Gesty: ↑↓ po wierszach (powtórzenie też), Enter uruchamia wiersz, `esc` wraca poziom wyżej (na liście zamyka okno),
// ⌘W zamyka zawsze, Tab i spacja nic nie robią. Powtórzenie przytrzymanego klawisza niczego nie uruchamia.
// Wiersze, które podnoszą zaufanie albo są nieodwracalne (usunięcie sekretu, włączenie próśb agentów, wyłączenie
// Touch ID przy zgodzie, import, usunięcie pliku eksportu), przyjmują wyłącznie świeże ⌘↵ albo klik w wiersz, na który
// człowiek sam postawił fokus; Enter na nich nic nie robi. Zgody na prośbę agenta okno nie udziela wcale: ta jest
// tylko na karcie pod wcięciem, kliknięciem człowieka.
import Foundation

public enum VaultKey: Equatable, Sendable {
  case up, down, enter, space, escape, tab, commandEnter, commandW, other
}

/// Ekran okna Secrets.
public enum VaultScreen: Equatable, Sendable {
  /// Lista sekretów i sekcje (access, activity, import, settings).
  case list
  case record(String)
  case add
  case edit(String)
  case access
  case activity
  case importing
  case settings

  /// Ekran nadrzędny (`esc`, klik w nazwę nadrzędną); nil = lista (esc zamyka okno).
  public var parent: VaultScreen? {
    switch self {
    case .list: return nil
    case let .edit(id): return .record(id)
    case .record, .add, .access, .activity, .importing, .settings: return .list
    }
  }
}

public struct VaultRow: Equatable, Sendable, Identifiable {
  public enum Tone: String, Equatable, Sendable { case value, waiting, failed, muted }

  public var id: String
  public var label: String
  public var value: String
  public var tone: Tone
  /// Nazwa sekretu: krój i barwa nazwy (600), reszta wiersza zwykła.
  public var name: Bool
  /// Podnosi zaufanie albo jest nieodwracalny: ⌘↵ albo klik w wiersz z fokusem postawionym przez człowieka.
  public var deliberate: Bool
  /// Pomoc wiersza z fokusem: pełna treść (nigdy ucięta), np. pełna nazwa przy usuwaniu.
  public var help: String
  public var enabled: Bool
  /// Słowo akcji w linii klawiszy (`↵ open`, `⌘↵ delete`).
  public var verb: String
  /// Znak w kolumnie 14 pt (`›` przy „add a secret”, `✓` przy wybranej pozycji importu).
  public var mark: String

  public init(_ id: String, _ label: String, value: String = "", tone: Tone = .value, name: Bool = false,
              deliberate: Bool = false, help: String = "", enabled: Bool = true, verb: String = "", mark: String = "") {
    self.id = id; self.label = label; self.value = value; self.tone = tone; self.name = name
    self.deliberate = deliberate; self.help = help; self.enabled = enabled; self.verb = verb; self.mark = mark
  }
}

public enum VaultWindowEffect: Equatable, Sendable {
  case close
  case back
  case perform(String)
}

public struct VaultNav: Equatable, Sendable {
  /// Fokus postawiony przez człowieka (klik albo ↑↓), przypięty do id wiersza; nil = wiersz domyślny ekranu.
  public var focus: String?

  public init(focus: String? = nil) { self.focus = focus }

  public func index(in rows: [VaultRow], fallback: String?) -> Int? {
    guard !rows.isEmpty else { return nil }
    if let f = focus, let i = rows.firstIndex(where: { $0.id == f }) { return i }
    if let f = fallback, let i = rows.firstIndex(where: { $0.id == f }) { return i }
    return 0
  }

  public func focused(in rows: [VaultRow], fallback: String?) -> VaultRow? {
    index(in: rows, fallback: fallback).map { rows[$0] }
  }

  public mutating func move(_ d: Int, rows: [VaultRow], fallback: String?) {
    guard let i = index(in: rows, fallback: fallback) else { return }
    focus = rows[min(max(0, i + d), rows.count - 1)].id
  }
}

public enum VaultKeys {
  /// Klawisz → zmiana fokusu i skutek. `atRoot` = lista (esc zamyka okno).
  public static func route(_ k: VaultKey, isRepeat: Bool, nav: inout VaultNav, rows: [VaultRow], fallback: String?,
                           atRoot: Bool) -> VaultWindowEffect? {
    switch k {
    case .commandW: return .close
    case .escape: return isRepeat ? nil : (atRoot ? .close : .back)
    case .up: nav.move(-1, rows: rows, fallback: fallback); return nil
    case .down: nav.move(1, rows: rows, fallback: fallback); return nil
    case .enter:
      guard !isRepeat, let r = nav.focused(in: rows, fallback: fallback), r.enabled, !r.deliberate else { return nil }
      return .perform(r.id)
    case .commandEnter:
      guard !isRepeat, let r = nav.focused(in: rows, fallback: fallback), r.enabled, r.deliberate else { return nil }
      return .perform(r.id)
    case .space, .tab, .other: return nil
    }
  }

  /// Klik w wiersz. Wiersz rozważny: pierwszy klik stawia fokus (pomoc z pełną treścią widać przed gestem), dopiero
  /// klik w wiersz z fokusem postawionym przez człowieka uruchamia. Reszta: klik uruchamia od razu.
  public static func tap(_ r: VaultRow, nav: inout VaultNav) -> VaultWindowEffect? {
    let mine = nav.focus == r.id
    nav.focus = r.id
    guard r.enabled else { return nil }
    if r.deliberate && !mine { return nil }
    return .perform(r.id)
  }

  /// Linia klawiszy: tylko to, co działa na wierszu z fokusem (`esc` stoi w nagłówku okna).
  public static func line(nav: VaultNav, rows: [VaultRow], fallback: String?) -> GlaukaKeyLine {
    var left: [GlaukaSurface.Key] = rows.count > 1 ? [.init("↑↓", "")] : []
    if let r = nav.focused(in: rows, fallback: fallback), r.enabled, !r.verb.isEmpty {
      left.append(r.deliberate ? .init("⌘↵", r.verb, tone: .waiting) : .init("↵", r.verb))
    }
    return GlaukaKeyLine(left, [])
  }
}

/// Szukanie na liście sekretów pisaniem: litery, cyfry, `_ . -` dopisują się do zapytania, Backspace cofa znak,
/// `esc` najpierw czyści zapytanie.
public enum VaultFind {
  public static let maxLength = 64

  public static func accepts(_ ch: Character) -> Bool {
    ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "-")
  }

  public static func matches(name: String, labels: [String], query: String) -> Bool {
    let q = query.lowercased()
    return q.isEmpty || name.lowercased().contains(q) || labels.contains { $0.lowercased().contains(q) }
  }
}
