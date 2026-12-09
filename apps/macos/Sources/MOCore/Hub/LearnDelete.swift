// „Delete everything…” w kroku Learn pyta osobno o dwie rzeczy: notatki (zebrane prompty i notatki vaultu) i historię
// pracy (archiwum `work/`). Notatki domyślnie `delete`, historia pracy domyślnie `keep` (dawny przycisk jej nie dotyczył).
// Czysta logika: wiersze, pomoc, słowa przycisku usuwania i gesty. Okno w prostym stylu (`Hub/LearnDeleteView`) usuwa
// wyłącznie kliknięciem w przycisk, który nazywa to, co zniknie (`deleteTitle`); z klawiatury bierze tylko `esc`
// (`windowKey`). Gesty kolumny (`key`, świeże `⌘⌫`) zostają dla dawnego widoku; `↵`, spacja i powtórzenie przytrzymanego
// klawisza niczego nie usuwają w żadnym z nich.
import Foundation

public struct LearnDelete: Equatable, Sendable {
  public var notes = true
  public var work = false
  public var focus = 0
  public var notesCount: Int
  public var workCount: Int

  public init(notesCount: Int, workCount: Int) { self.notesCount = notesCount; self.workCount = workCount }

  public static let title = "learn how you work › delete"
  /// Tytuł okna w prostym stylu i nazwy przełączników.
  public static let windowTitle = "Delete everything"
  public static let notesLabel = "Notes", workLabel = "Work history", cancelTitle = "Cancel"

  public var rows: [(label: String, value: String)] {
    [("notes", notes ? "delete" : "keep"), ("work history", work ? "delete" : "keep")]
  }

  /// Pomoc wiersza z fokusem. Wiersz `notes` usuwa też zebrane prompty (`OnboardingLearn.remove`), więc pomoc to mówi.
  public var help: String { focus == 0 ? notesHelp : workHelp }

  /// Zdanie pod przełącznikiem notatek (w prostym oknie widać oba naraz).
  public var notesHelp: String {
    "\(notesCount == 1 ? "1 note" : "\(notesCount) notes") Glauka wrote (topics, preferences, decisions) and your saved prompts."
  }

  /// Zdanie pod przełącznikiem historii pracy.
  public var workHelp: String {
    "\(workCount == 1 ? "1 entry" : "\(workCount) entries"): what your finished agents did, by project. Kept for 180 days."
  }

  /// Jedno zdanie skutku nad przyciskami: co zrobi klik w przycisk usuwania.
  public var effect: String {
    button == nil ? "Nothing is switched on, so nothing will be deleted." : "Only what is switched on is deleted. The rest stays."
  }

  /// Słowa przycisku usuwania w prostym oknie: nazywają to, co zniknie; nil = nic nie jest wybrane (przycisk wygaszony).
  public var deleteTitle: String? {
    switch (notes, work) {
    case (true, true): return "Delete notes and work history"
    case (true, false): return "Delete notes"
    case (false, true): return "Delete work history"
    case (false, false): return nil
    }
  }

  /// Klawisz w prostym oknie: wyłącznie świeże `esc` zamyka bez usuwania. `↵`, spacja, `⌘⌫` i każdy inny klawisz
  /// niczego nie robią: usuwa tylko klik w przycisk.
  public static func windowKey(_ k: Key, isRepeat: Bool) -> Outcome {
    k == .escape && !isRepeat ? .cancel : .none
  }

  /// Przełącznik w prostym oknie (klik): ustawia wiersz na wartość, nic nie usuwa.
  public mutating func set(_ row: Int, _ on: Bool) {
    focus = row
    if row == 0 { notes = on } else { work = on }
  }

  /// Słowa czerwonego przycisku: nazywają to, co zniknie; nil = nic nie jest wybrane (przycisku nie ma).
  public var button: String? {
    switch (notes, work) {
    case (true, true): return "delete both"
    case (true, false): return "delete notes"
    case (false, true): return "delete work history"
    case (false, false): return nil
    }
  }

  public var keys: GlaukaKeyLine {
    GlaukaKeyLine([.init("space", "toggle"), .init("↑↓", "row"), .init("esc", "cancel")], button.map { [.init("⌘⌫", $0, tone: .failed)] } ?? [])
  }

  public enum Key: Equatable, Sendable { case up, down, space, enter, escape, commandDelete, other }
  public enum Outcome: Equatable, Sendable { case none, cancel, delete(notes: Bool, work: Bool) }

  public mutating func key(_ k: Key, isRepeat: Bool) -> Outcome {
    switch k {
    case .up: focus = 0
    case .down: focus = 1
    case .space: if !isRepeat { toggle(focus) }
    case .escape: return .cancel
    case .commandDelete: return isRepeat ? .none : confirm()
    case .enter, .other: break
    }
    return .none
  }

  public mutating func toggle(_ row: Int) {
    focus = row
    if row == 0 { notes.toggle() } else { work.toggle() }
  }

  /// Klik w czerwone słowa albo `⌘⌫`.
  public func confirm() -> Outcome { button == nil ? .none : .delete(notes: notes, work: work) }
}
