// Ekran „What was installed” (WP-ENABLER §2.5, §6): wiersze z `ledger --json` i wywołania cofnięcia. Rejestr
// trzyma wyłącznie to, co silnik naprawdę zainstalował (rzecz zastana nie ma wiersza i `undo` jej nie rusza).
// `Undo…` najpierw pokazuje plan (`undo <id> --json --dry-run`), po potwierdzeniu biegnie `undo <id> --json`;
// `Copy command` kopiuje zdanie albo polecenie z pola `undo`. Folderu z notatkami nie usuwa nic (stałe zdanie).
import Foundation

public struct SetupLedgerRow: Equatable, Sendable {
  public var ts: String
  /// Krok z zamkniętego zbioru; wiersz z nieznanym identyfikatorem jest pokazywany bez `Undo…`.
  public var step: SetupStepID?
  public var rawID: String
  public var what: String
  public var undo: String

  public init(ts: String, step: SetupStepID?, rawID: String, what: String, undo: String) {
    self.ts = ts
    self.step = step
    self.rawID = rawID
    self.what = what
    self.undo = undo
  }

  /// `Undo…` dostępne (znany krok i niepuste polecenie cofnięcia).
  public var canUndo: Bool { step != nil && !undo.isEmpty }

  /// Plan cofnięcia (bez zmian w systemie) — pierwszy klik `Undo…`.
  public var undoPreview: SetupInvocation? { canUndo ? step.map { .undo($0, dryRun: true) } : nil }

  /// Cofnięcie po potwierdzeniu.
  public var undoInvocation: SetupInvocation? { canUndo ? step.map { .undo($0, dryRun: false) } : nil }

  /// Tekst dla `Copy command`.
  public var copyText: String { undo }
}

public enum SetupLedger {
  /// Wiersze w kolejności silnika, najnowsze na górze (silnik pisze chronologicznie).
  public static func rows(_ t: SetupTranscript) -> [SetupLedgerRow] {
    rows(t.events)
  }

  public static func rows(_ events: [SetupEvent]) -> [SetupLedgerRow] {
    let rs: [SetupLedgerRow] = events.compactMap { e in
      guard case let .ledger(l) = e else { return nil }
      return SetupLedgerRow(ts: l.ts, step: SetupStepID(rawValue: l.id), rawID: l.id, what: l.what, undo: l.undo)
    }
    return rs.reversed()
  }

  /// Kroki, które mają cokolwiek do cofnięcia (np. do wyróżnienia w liście kontrolnej).
  public static func undoableSteps(_ rows: [SetupLedgerRow]) -> Set<SetupStepID> {
    Set(rows.filter(\.canUndo).compactMap(\.step))
  }
}

// MARK: - cofnięcie z potwierdzeniem (strona „Installed”, etap 2)

/// `Undo…`: najpierw plan (`undo <id> --json --dry-run`) i potwierdzenie z pokazanym poleceniem, dopiero potem
/// `undo <id> --json`. Cofnięcie z hasłem (`clt`, `brew`) silnik bez terminala kończy kodem 10 z `reason: terminal`
/// (K-7) — wtedy okno otwiera Terminal z linią `… undo <id> --events <plik>`.
public enum SetupUndoPhase: Equatable, Sendable {
  case idle
  case planning(SetupStepID)
  /// Plan gotowy: polecenia do pokazania przed potwierdzeniem.
  case confirm(SetupStepID, commands: [String])
  case running(SetupStepID)
  /// Przekazane do Terminala (K-7).
  case terminal(SetupStepID)
  case done(SetupStepID)
  case failed(SetupStepID, code: Int32)
}

public enum SetupUndoEffect: Equatable, Sendable {
  case invoke(token: Int, SetupInvocation)
  case openTerminal(SetupStepID)
  /// Odśwież rejestr i listę kontrolną.
  case refresh
}

public struct SetupUndoRun: Equatable, Sendable {
  public private(set) var phase: SetupUndoPhase = .idle
  private var token = 0

  public init() {}

  public var runningToken: Int? {
    switch phase {
    case .planning, .running: return token
    default: return nil
    }
  }

  /// `Undo…` przy wierszu rejestru.
  public mutating func begin(_ row: SetupLedgerRow) -> [SetupUndoEffect] {
    guard runningToken == nil, let inv = row.undoPreview, let id = row.step else { return [] }
    token += 1
    phase = .planning(id)
    return [.invoke(token: token, inv)]
  }

  /// Wynik wywołania silnika (kod i zdarzenia).
  public mutating func finished(token t: Int, exit: Int32, events: [SetupEvent]) -> [SetupUndoEffect] {
    guard t == token else { return [] }
    switch phase {
    case let .planning(id):
      guard exit == 0 else { phase = .failed(id, code: exit); return [] }
      let cmds = events.compactMap { e -> String? in
        if case let .cmd(c) = e, c.id == id.rawValue { return c.sh } else { return nil }
      }
      phase = .confirm(id, commands: cmds)
      return []
    case let .running(id):
      let reason = events.compactMap { e -> SetupDoneReason? in
        if case let .done(d) = e, d.id == id.rawValue { return d.reason } else { return nil }
      }.last
      if exit == SetupExitCode.waitingForHuman.rawValue, reason == .terminal,
         TerminalHandoff.terminalUndoSteps.contains(id) {
        phase = .terminal(id)
        return [.openTerminal(id)]
      }
      phase = exit == 0 ? .done(id) : .failed(id, code: exit)
      return [.refresh]
    default:
      return []
    }
  }

  /// Potwierdzenie w arkuszu.
  public mutating func confirm() -> [SetupUndoEffect] {
    guard case let .confirm(id, _) = phase else { return [] }
    token += 1
    phase = .running(id)
    return [.invoke(token: token, .undo(id, dryRun: false))]
  }

  /// Anulowanie arkusza albo zamknięcie wyniku.
  public mutating func dismiss() -> [SetupUndoEffect] {
    if runningToken != nil { return [] }
    let wasTerminal: Bool
    if case .terminal = phase { wasTerminal = true } else { wasTerminal = false }
    phase = .idle
    return wasTerminal ? [.refresh] : []
  }

  /// Koniec w Terminalu (wiersz `end` z pliku zdarzeń).
  public mutating func terminalEnded(exit: Int32) -> [SetupUndoEffect] {
    guard case let .terminal(id) = phase else { return [] }
    phase = exit == 0 ? .done(id) : .failed(id, code: exit)
    return [.refresh]
  }
}
