// Okno aktualizacji: przyciski ekranu i klawiatura okna jako czysta logika. Ekrany (potwierdzenie, postęp, błąd,
// gotowe, pytanie o restart, komunikat) układa aplikacja (`moduleONE/Updates/GitUpdateView.swift`); tu tylko gesty.
//
// Okno w prostym stylu (`classic`, `press`): każdy przycisk uruchamia jeden klik; z klawiatury działa wyłącznie `esc`
// (wyjście z ekranu, przy pytaniu o restart „Later”) i ⌘W. Enter, spacja, Tab, strzałki i ⌘↵ nic nie robią, więc ani
// aktualizacja, ani restart nie ruszają z klawiatury.
//
// Dawna kolumna (`route`, `tap`, `tapLine`, `line`): ↑↓ po wierszach (powtórzenie też), Enter uruchamia wiersz, `esc` robi to, co wyjście z ekranu (pytanie
// o restart: „Later”), ⌘W zamyka zawsze, Tab i spacja nic nie robią. Powtórzenie przytrzymanego klawisza niczego nie
// uruchamia. Wiersze, które restartują aplikację („Update and restart”, „Restart now”, „Restart and go back”), przyjmują
// wyłącznie świeże ⌘↵ albo klik w wiersz, na który człowiek sam postawił fokus; Enter na nich nic nie robi.
import Foundation

public enum UpdateKey: Equatable, Sendable {
  case up, down, enter, space, escape, tab, commandEnter, commandW, other
}

public struct UpdateRow: Equatable, Sendable, Identifiable {
  public enum Act: String, Equatable, Sendable {
    case update, notNow, hide, cancel, copy, showLog, close, updatePlugin, restartNow, later
  }

  public var act: Act
  public var label: String
  public var value: String
  /// Restartuje aplikację: ⌘↵ albo klik w wiersz z fokusem postawionym przez człowieka.
  public var deliberate: Bool
  /// Pomoc wiersza z fokusem: pełna treść (nigdy ucięta).
  public var help: String
  public var enabled: Bool

  public var id: String { act.rawValue }

  public init(_ act: Act, _ label: String, value: String = "", deliberate: Bool = false, help: String = "",
              enabled: Bool = true) {
    self.act = act; self.label = label; self.value = value; self.deliberate = deliberate; self.help = help
    self.enabled = enabled
  }
}

public enum UpdateWindowEffect: Equatable, Sendable {
  case close
  case perform(UpdateRow.Act)
}

public struct UpdateNav: Equatable, Sendable {
  /// Fokus postawiony przez człowieka (klik albo ↑↓); nil = wiersz domyślny ekranu.
  public var focus: String?

  public init() {}

  public func index(in rows: [UpdateRow], fallback: String?) -> Int? {
    guard !rows.isEmpty else { return nil }
    if let f = focus, let i = rows.firstIndex(where: { $0.id == f }) { return i }
    if let f = fallback, let i = rows.firstIndex(where: { $0.id == f }) { return i }
    return 0
  }

  public func focused(in rows: [UpdateRow], fallback: String?) -> UpdateRow? {
    index(in: rows, fallback: fallback).map { rows[$0] }
  }

  public mutating func move(_ d: Int, rows: [UpdateRow], fallback: String?) {
    guard let i = index(in: rows, fallback: fallback) else { return }
    focus = rows[min(max(0, i + d), rows.count - 1)].id
  }
}

public enum UpdateKeys {
  /// Klawisz w oknie w prostym stylu: `esc` (bez powtórzenia) = wyjście z ekranu, ⌘W = zamknięcie; nic innego.
  public static func classic(_ k: UpdateKey, isRepeat: Bool, escape: UpdateRow.Act) -> UpdateWindowEffect? {
    switch k {
    case .commandW: return .close
    case .escape: return isRepeat ? nil : .perform(escape)
    case .up, .down, .enter, .space, .tab, .commandEnter, .other: return nil
    }
  }

  /// Klik w przycisk okna w prostym stylu: aktywny przycisk uruchamia się od razu, wygaszony nic nie robi.
  public static func press(_ r: UpdateRow) -> UpdateWindowEffect? {
    r.enabled ? .perform(r.act) : nil
  }

  /// Klawisz → zmiana fokusu i skutek. `escape` = akcja wyjścia z ekranu.
  public static func route(_ k: UpdateKey, isRepeat: Bool, nav: inout UpdateNav, rows: [UpdateRow], fallback: String?,
                           escape: UpdateRow.Act) -> UpdateWindowEffect? {
    switch k {
    case .commandW: return .close
    case .escape: return isRepeat ? nil : .perform(escape)
    case .up: nav.move(-1, rows: rows, fallback: fallback); return nil
    case .down: nav.move(1, rows: rows, fallback: fallback); return nil
    case .enter:
      guard !isRepeat, let r = nav.focused(in: rows, fallback: fallback), r.enabled, !r.deliberate else { return nil }
      return .perform(r.act)
    case .commandEnter:
      guard !isRepeat, let r = nav.focused(in: rows, fallback: fallback), r.enabled, r.deliberate else { return nil }
      return .perform(r.act)
    case .space, .tab, .other: return nil
    }
  }

  /// Klik w wiersz. Wiersz, który restartuje: pierwszy klik stawia fokus (pomoc widać przed gestem), dopiero klik
  /// w wiersz z fokusem postawionym przez człowieka uruchamia. Reszta: klik uruchamia od razu.
  public static func tap(_ r: UpdateRow, nav: inout UpdateNav) -> UpdateWindowEffect? {
    let mine = nav.focus == r.id
    nav.focus = r.id
    guard r.enabled else { return nil }
    if r.deliberate && !mine { return nil }
    return .perform(r.act)
  }

  /// Klik w pozycję linii klawiszy. „⌘↵” działa jak klik w wiersz z fokusem (`tap`): wiersz, który restartuje,
  /// wymaga fokusu postawionego przez człowieka, więc pierwszy klik tylko go stawia — klik nie jest świeżym ⌘↵.
  public static func tapLine(_ key: String, nav: inout UpdateNav, rows: [UpdateRow], fallback: String?,
                             escape: UpdateRow.Act) -> UpdateWindowEffect? {
    switch key {
    case "↑↓": return route(.down, isRepeat: false, nav: &nav, rows: rows, fallback: fallback, escape: escape)
    case "↵": return route(.enter, isRepeat: false, nav: &nav, rows: rows, fallback: fallback, escape: escape)
    case "⌘↵":
      guard let r = nav.focused(in: rows, fallback: fallback) else { return nil }
      return tap(r, nav: &nav)
    default: return nil
    }
  }

  /// Linia klawiszy: tylko to, co działa na wierszu z fokusem (`esc` stoi w nagłówku okna).
  public static func line(nav: UpdateNav, rows: [UpdateRow], fallback: String?) -> GlaukaKeyLine {
    var left: [GlaukaSurface.Key] = rows.count > 1 ? [.init("↑↓", "")] : []
    if let r = nav.focused(in: rows, fallback: fallback), r.enabled {
      left.append(r.deliberate ? .init("⌘↵", r.label, tone: .waiting) : .init("↵", r.label))
    }
    return GlaukaKeyLine(left, [])
  }
}
