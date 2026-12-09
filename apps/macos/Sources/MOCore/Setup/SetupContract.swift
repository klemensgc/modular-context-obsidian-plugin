// Kontrakt silnika `modularos-setup` (WP-ENABLER §2.2, §2.4, §7): identyfikatory 20 kroków i 13 zgód, słowniki
// `state`, `level`, `fixer`, `run`, `needs`, `wait.for`, `done.reason`, kody wyjścia oraz wiersz listy kontrolnej
// (`SetupStepRow`). Silnik jest źródłem prawdy o wierszach; tabela kroków poniżej (`SetupStepID.spec`) to kopia
// z §2.2 do przypinania w testach i do decyzji, zanim przyjdzie pierwszy `check` (np. widoczność wierszy danych).
//
// Czytelnik jest tolerancyjny (§2.4): nieznany napis w słowniku → wartość zastępcza (`unknown` / pominięcie), nigdy
// błąd całego wiersza. Bez AppKit, bez procesów, bez logu.
import Foundation

// MARK: - kroki

/// Faza kroku: `bootstrap` (Terminal, przed aplikacją) albo `app` (kreator w aplikacji).
public enum SetupPhase: String, CaseIterable, Codable, Equatable, Sendable {
  case bootstrap
  case app
}

/// Zakres `--phase` (silnik przyjmuje także `all`).
public enum SetupPhaseScope: String, CaseIterable, Equatable, Sendable {
  case bootstrap
  case app
  case all
}

/// Dokładnie 20 kroków z §2.2, w kolejności `order`.
public enum SetupStepID: String, CaseIterable, Codable, Comparable, Hashable, Sendable {
  case mac
  case clt
  case brew
  case brewPath = "brew-path"
  case packages
  case claude
  case claudeLogin = "claude-login"
  case ghLogin = "gh-login"
  case repo
  case app
  case daemon
  case hooks
  case obsidian
  case vault
  case plugin
  case pluginOn = "plugin-on"
  case claudePerms = "claude-perms"
  case fda
  case gmail
  case calendar

  public static func < (a: SetupStepID, b: SetupStepID) -> Bool { a.spec.order < b.spec.order }

  /// Wiersz tabeli z §2.2 (kopia kontraktu; silnik może podać inne `detail`, nigdy inne `id`, `order`, `deps`).
  public var spec: SetupStepSpec {
    switch self {
    case .mac:
      return SetupStepSpec(order: 10, phase: .bootstrap, fixer: .none, run: .direct, deps: [], consents: [])
    case .clt:
      return SetupStepSpec(order: 20, phase: .bootstrap, fixer: .engine, run: .terminal, deps: [.mac],
                           consents: [.tools, .admin])
    case .brew:
      return SetupStepSpec(order: 30, phase: .bootstrap, fixer: .engine, run: .terminal, deps: [.clt],
                           consents: [.tools, .admin])
    case .brewPath:
      return SetupStepSpec(order: 40, phase: .bootstrap, fixer: .engine, run: .direct, deps: [.brew], consents: [.tools])
    case .packages:
      return SetupStepSpec(order: 50, phase: .bootstrap, fixer: .engine, run: .direct, deps: [.brew], consents: [.tools])
    case .claude:
      return SetupStepSpec(order: 60, phase: .bootstrap, fixer: .engine, run: .direct, deps: [.mac], consents: [.claude])
    case .claudeLogin:
      return SetupStepSpec(order: 70, phase: .bootstrap, fixer: .engine, run: .terminal, deps: [.claude],
                           consents: [.claude])
    case .ghLogin:
      return SetupStepSpec(order: 80, phase: .bootstrap, fixer: .engine, run: .terminal, deps: [.packages],
                           consents: [.app])
    case .repo:
      return SetupStepSpec(order: 90, phase: .bootstrap, fixer: .engine, run: .direct, deps: [.ghLogin], consents: [.app])
    case .app:
      return SetupStepSpec(order: 100, phase: .bootstrap, fixer: .engine, run: .direct, deps: [.repo, .packages, .clt],
                           consents: [.app])
    case .daemon:
      return SetupStepSpec(order: 110, phase: .app, fixer: .app, run: .direct, deps: [], consents: [])
    case .hooks:
      // Hooki łączą Claude Code i Codexa, więc krok nie zależy od Claude Code ani od jego zgody.
      return SetupStepSpec(order: 120, phase: .app, fixer: .app, run: .direct, deps: [.daemon], consents: [])
    case .obsidian:
      return SetupStepSpec(order: 130, phase: .app, fixer: .engine, run: .direct, deps: [.brew], consents: [.obsidian])
    case .vault:
      return SetupStepSpec(order: 140, phase: .app, fixer: .engine, run: .direct, deps: [.obsidian],
                           consents: [.obsidian])
    case .plugin:
      return SetupStepSpec(order: 150, phase: .app, fixer: .engine, run: .direct, deps: [.vault, .repo],
                           consents: [.obsidian])
    case .pluginOn:
      return SetupStepSpec(order: 160, phase: .app, fixer: .app, run: .direct, deps: [.plugin, .daemon],
                           consents: [.obsidian])
    case .claudePerms:
      return SetupStepSpec(order: 170, phase: .app, fixer: .engine, run: .direct, deps: [.vault, .claude],
                           consents: [.claude])
    case .fda:
      return SetupStepSpec(order: 180, phase: .app, fixer: .app, run: .direct, deps: [], consents: [.whatsapp])
    case .gmail:
      return SetupStepSpec(order: 190, phase: .app, fixer: .human, run: .direct, deps: [.claudeLogin],
                           consents: [.gmail])
    case .calendar:
      return SetupStepSpec(order: 200, phase: .app, fixer: .human, run: .direct, deps: [.claudeLogin],
                           consents: [.calendar])
    }
  }

  /// Wiersze, dla których źródłem prawdy jest aplikacja (§2.2: `fixer: app`); silnik podaje stan najlepszy, jaki umie.
  public static let appOwned: Set<SetupStepID> = [.daemon, .hooks, .pluginOn, .fda]

  /// Zgoda na dane, bez której wiersza nie pokazujemy wcale (§2.2: `fda`, `gmail`, `calendar`).
  public var visibleOnlyWith: SetupConsentID? {
    switch self {
    case .fda: return .whatsapp
    case .gmail: return .gmail
    case .calendar: return .calendar
    default: return nil
    }
  }
}

/// Wiersz tabeli §2.2 (stała część kontraktu).
public struct SetupStepSpec: Equatable, Sendable {
  public let order: Int
  public let phase: SetupPhase
  public let fixer: SetupFixer
  public let run: SetupRun
  public let deps: [SetupStepID]
  /// Zgody wymagane razem (wszystkie).
  public let consents: [SetupConsentID]
}

/// Stan kroku (§2.4). Nieznany napis → `unknown`.
public enum SetupState: String, CaseIterable, Codable, Equatable, Sendable {
  case ok
  case missing
  case outdated
  case broken
  /// Potrzebny ruch człowieka.
  case waiting
  /// Brak zależności albo zgody.
  case blocked
  /// Nie dotyczy przy tych zgodach („Skipped. You turned this off.”).
  case off
  case unknown

  public init(wire: String) { self = SetupState(rawValue: wire) ?? .unknown }

  /// Kolor wiersza (§2.4, zgodny z `StatusLevel`).
  public var level: StatusLevel {
    switch self {
    case .ok: return .ok
    case .missing, .outdated, .waiting: return .warn
    case .broken: return .fail
    case .blocked, .off, .unknown: return .info
    }
  }

  /// Wiersz wymaga naprawy (przycisk `Fix`), a nie tylko czekania albo zgody.
  public var isFixable: Bool { self == .missing || self == .outdated || self == .broken }
}

/// Kto naprawia (§2.4).
public enum SetupFixer: String, CaseIterable, Codable, Equatable, Sendable {
  case engine
  case app
  case human
  case none

  public init(wire: String) { self = SetupFixer(rawValue: wire) ?? .none }
}

/// Gdzie biegnie naprawa (§2.4): proces potomny aplikacji albo Terminal.
public enum SetupRun: String, CaseIterable, Codable, Equatable, Sendable {
  case direct
  case terminal

  /// Nieznany napis → `terminal` (bezpieczniej: aplikacja nie uruchomi u siebie kroku, którego nie rozumie).
  public init(wire: String) { self = SetupRun(rawValue: wire) ?? .terminal }
}

/// Czego krok potrzebuje od człowieka albo od otoczenia (§2.4). Nieznane wartości są pomijane.
public enum SetupNeed: String, CaseIterable, Codable, Equatable, Sendable {
  case admin
  case network
  case browser
  case keychain
  case settings
  case click
}

/// Na co silnik czeka (`wait.for`). Nieznany napis → `click` (ogólne „Your turn”).
public enum SetupWaitFor: String, CaseIterable, Codable, Equatable, Sendable {
  case password
  case browser
  case invite
  case keychain
  case settings
  case click
  case restart

  public init(wire: String) { self = SetupWaitFor(rawValue: wire) ?? .click }
}

/// Powód nieudanego `done` (§2.4).
public enum SetupDoneReason: String, CaseIterable, Codable, Equatable, Sendable {
  case consent
  case deps
  case terminal
  case cancelled
  case verify
  case timeout
}

// MARK: - zgody

/// Grupa zgody (§3): techniczne domyślnie zaznaczone, dane domyślnie wyłączone.
public enum SetupConsentGroup: String, CaseIterable, Codable, Equatable, Sendable {
  case tech
  case data
}

/// Identyfikatory zgód z §7 pkt 2 (dziewięć dostępnych i cztery widoczne jako niedostępne).
public enum SetupConsentID: String, CaseIterable, Codable, Hashable, Sendable {
  case tools = "t.tools"
  case admin = "t.admin"
  case claude = "t.claude"
  case app = "t.app"
  case obsidian = "t.obsidian"
  case files = "d.files"
  case gmail = "d.gmail"
  case calendar = "d.calendar"
  case whatsapp = "d.whatsapp"
  case imessage = "d.imessage"
  case notes = "d.notes"
  case slack = "d.slack"
  case telegram = "d.telegram"

  public var group: SetupConsentGroup { rawValue.hasPrefix("t.") ? .tech : .data }

  /// Pokazane jako `Not available yet` (§3.2).
  public var isAvailable: Bool {
    switch self {
    case .imessage, .notes, .slack, .telegram: return false
    default: return true
    }
  }

  /// Domyślny stan pola (§3.1, §3.2): techniczne zaznaczone, dane wyłączone. Obsidian wyłączony jak w silniku
  /// (`CT_DEFAULT=false`): notatki to dodatek, który człowiek włącza sam.
  public var defaultOn: Bool { group == .tech && isAvailable && self != .obsidian }

  /// `t.app` istnieje tylko w Terminalu (przed aplikacją); w oknie aplikacji nie jest pokazywana jako pole.
  public var shownInApp: Bool { self != .app }

  /// Jedyna zgoda, która niesie zakres (foldery, §3.2: do 10).
  public var takesFolders: Bool { self == .files }
}

/// Źródło zgody (`consent set --source`).
public enum SetupConsentSource: String, CaseIterable, Codable, Equatable, Sendable {
  case bootstrap
  case app
}

// MARK: - kody wyjścia

/// Kody wyjścia silnika i skryptów `enabler/vault/` (§2.4). Kod procesu = `end.exit`.
public enum SetupExitCode: Int32, CaseIterable, Equatable, Sendable {
  case ok = 0
  case internalError = 1
  case usage = 2
  case actionNeeded = 3
  case waitingForHuman = 10
  case noConsent = 11
  case depsUnmet = 12
  case notAdmin = 13
  case unsupportedMac = 14
  case fixFailed = 20
  case verifyFailed = 21
  case targetNotEmpty = 22
  case cancelled = 30
  case timeout = 40
}

// MARK: - wiersz listy

/// Pozycja `items[]` wiersza (np. osiem narzędzi kroku `packages`). Kształt w §2.4 nieopisany, więc czytelnik
/// przyjmuje napis (sama nazwa) albo obiekt z `id`/`name`, `state`, `detail`, `version`.
public struct SetupStepItem: Equatable, Sendable {
  public var name: String
  public var state: SetupState?
  public var detail: String
  public var version: String

  public init(name: String, state: SetupState? = nil, detail: String = "", version: String = "") {
    self.name = name
    self.state = state
    self.detail = detail
    self.version = version
  }
}

/// Wiersz listy kontrolnej = zdarzenie `step` (§2.4).
public struct SetupStepRow: Equatable, Sendable {
  public var id: SetupStepID
  public var phase: SetupPhase
  public var order: Int
  public var title: String
  public var state: SetupState
  /// Poziom z wiersza silnika; gdy brak albo nieznany — z `state` (§2.4).
  public var level: StatusLevel
  public var detail: String
  public var fixer: SetupFixer
  public var run: SetupRun
  public var needs: [SetupNeed]
  /// Zgody wymagane razem. Nieznane identyfikatory zostają jako napisy w `unknownConsents` (blokują naprawę).
  public var consent: [SetupConsentID]
  public var unknownConsents: [String]
  public var deps: [SetupStepID]
  /// Widełki czasu w minutach [min, max].
  public var minutes: ClosedRange<Int>
  /// Polecenie albo zdanie cofnięcia (puste = nie dotyczy).
  public var undo: String
  public var items: [SetupStepItem]

  public init(id: SetupStepID, phase: SetupPhase, order: Int, title: String, state: SetupState, level: StatusLevel? = nil,
              detail: String = "", fixer: SetupFixer, run: SetupRun, needs: [SetupNeed] = [],
              consent: [SetupConsentID] = [], unknownConsents: [String] = [], deps: [SetupStepID] = [],
              minutes: ClosedRange<Int> = 0...0, undo: String = "", items: [SetupStepItem] = []) {
    self.id = id
    self.phase = phase
    self.order = order
    self.title = title
    self.state = state
    self.level = level ?? state.level
    self.detail = detail
    self.fixer = fixer
    self.run = run
    self.needs = needs
    self.consent = consent
    self.unknownConsents = unknownConsents
    self.deps = deps
    self.minutes = minutes
    self.undo = undo
    self.items = items
  }

  /// Poziom zgodny z regułą §2.4 (`level` silnika = `state.level`). Fałsz = rozjazd kontraktu po stronie silnika.
  public var levelMatchesState: Bool { level == state.level }

  /// Krok wymaga hasła do Maca (domyślnie „Show me first”, §6).
  public var needsAdmin: Bool { needs.contains(.admin) }
}
