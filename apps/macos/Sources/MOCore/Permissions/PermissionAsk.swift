// Jeden wzór prośby o uprawnienie macOS w wyglądzie okien klasycznych: nagłówek mówiący, po co są zgody, wspólne
// zdanie „macOS asks once for each…”, pod spodem wiersze (nazwa, jedno zdanie celu, po prawej przycisk albo „Allowed”)
// i na dole „Not now” oraz „Done”. Tu są czyste typy i wspólne teksty; widok wiersza i arkusza jest w aplikacji
// (`PermissionRowView`, `PermissionSheetView`). Prośby pada wyłącznie po kliknięciu przycisku w wierszu, nigdy same.
import Foundation

/// Uprawnienie macOS, o które aplikacja prosi w arkuszu, i jego strona Prywatności w Ustawieniach systemowych.
public enum PermissionAskKind: String, CaseIterable, Sendable {
  case microphone, speechRecognition, screenRecording, accessibility, inputMonitoring

  public var title: String {
    switch self {
    case .microphone: return "Microphone"
    case .speechRecognition: return "Speech Recognition"
    case .screenRecording: return "Screen Recording"
    case .accessibility: return "Accessibility"
    case .inputMonitoring: return "Input Monitoring"
    }
  }

  /// Kotwica strony w Ustawieniach systemowych › Prywatność i ochrona.
  public var privacyAnchor: String {
    switch self {
    case .microphone: return "Privacy_Microphone"
    case .speechRecognition: return "Privacy_SpeechRecognition"
    case .screenRecording: return "Privacy_ScreenCapture"
    case .accessibility: return "Privacy_Accessibility"
    case .inputMonitoring: return "Privacy_ListenEvent"
    }
  }

  /// Adres, który „Open Settings” otwiera dla tego uprawnienia.
  public var settingsURL: URL {
    URL(string: "x-apple.systempreferences:com.apple.preference.security?" + privacyAnchor)!
  }

  /// Po nadaniu macOS wymaga ponownego otwarcia aplikacji.
  public var needsReopenAfterGrant: Bool { self == .screenRecording || self == .inputMonitoring }
}

/// Stan jednego wiersza prośby.
public enum PermissionAskState: Equatable, Sendable {
  /// Nienadane; macOS pokaże własne pytanie po „Allow”.
  case ask
  /// Nienadane; macOS wymaga włączenia w Ustawieniach systemowych.
  case askInSettings
  /// Nadane: wiersz szarzeje do „Allowed”, bez przycisku.
  case allowed
  /// Odmowa albo blokada: tylko Ustawienia systemowe.
  case denied
  /// Nadane, działa po ponownym otwarciu aplikacji.
  case needsReopen
}

/// Akcja przycisku po prawej stronie wiersza.
public enum PermissionRowAction: Equatable, Sendable { case allow, openSettings, reopen }

/// Wiersz arkusza: nazwa, jedno zdanie celu, stan i (gdy trzeba) przycisk.
public struct PermissionRowModel: Equatable, Sendable, Identifiable {
  public var id: String
  public var title: String
  public var why: String
  public var state: PermissionAskState

  public init(id: String, title: String, why: String, state: PermissionAskState) {
    self.id = id
    self.title = title
    self.why = why
    self.state = state
  }

  public var action: PermissionRowAction? {
    switch state {
    case .ask: return .allow
    case .askInSettings, .denied: return .openSettings
    case .needsReopen: return .reopen
    case .allowed: return nil
    }
  }

  public var actionTitle: String? {
    switch action {
    case .allow: return PermissionCopy.allow
    case .openSettings: return PermissionCopy.openSettings
    case .reopen: return PermissionCopy.reopen
    case nil: return nil
    }
  }

  /// Zdanie stanu pod zdaniem celu (nil = samo zdanie celu).
  public var stateLine: String? {
    switch state {
    case .ask, .allowed: return nil
    case .askInSettings: return PermissionCopy.askInSettingsLine
    case .denied: return PermissionCopy.deniedLine
    case .needsReopen: return PermissionCopy.reopenLine
    }
  }

  /// Napis po prawej zamiast przycisku.
  public var trailingText: String? { state == .allowed ? PermissionCopy.allowed : nil }
}

/// Cały arkusz: nagłówek, zdanie pod nim, wiersze i opcjonalna notatka pod wierszami.
public struct PermissionSheetModel: Equatable, Sendable {
  public var title: String
  public var lead: String
  public var rows: [PermissionRowModel]
  public var note: String?

  public init(title: String, lead: String = PermissionCopy.lead, rows: [PermissionRowModel], note: String? = nil) {
    self.title = title
    self.lead = lead
    self.rows = rows
    self.note = note
  }
}

/// Wspólne teksty próśb o uprawnienia (każda kolejna prośba brzmi tak samo).
public enum PermissionCopy {
  public static let lead = "macOS asks once for each. You can change them later in System Settings."
  public static let allow = "Allow"
  public static let openSettings = "Open Settings"
  public static let allowed = "Allowed"
  public static let reopen = "Reopen modularOS"
  public static let notNow = "Not now"
  public static let done = "Done"
  public static let windowTitle = "Permissions"
  public static let askInSettingsLine = "Turn on modularOS in System Settings."
  public static let deniedLine = "Turned off. Turn it on for modularOS in System Settings."
  public static let reopenLine = "Allowed. Starts working after you reopen modularOS."

  /// Nagłówek: ile zgód potrzebuje funkcja.
  public static func needs(_ feature: String, count: Int) -> String {
    let n = ["no", "one", "two", "three", "four", "five"]
    let word = count < n.count ? n[count] : "\(count)"
    return "\(feature) needs \(word) permission\(count == 1 ? "" : "s")"
  }
}
