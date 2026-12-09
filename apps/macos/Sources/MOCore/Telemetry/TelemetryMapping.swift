// Stany aplikacji → wartości z zamkniętych list schematu (sprawdzane przy zgłoszeniu; test pilnuje, że każdy stan
// ma wartość, którą schemat przyjmuje).
import Foundation

public enum TelemetryMapping {
  /// Wynik sprawdzenia aktualizacji (`update_checked.state`).
  public static func updateState(_ s: GitUpdateCheck.State) -> String {
    switch s {
    case .upToDate: return "up_to_date"
    case .available: return "available"
    case .offline: return "offline"
    case .busy: return "busy"
    case .failed: return "failed"
    case .devBuild: return "dev_build"
    }
  }

  /// Sekcja Ustawień (`settings_section_opened.section`): nazwy w kodzie są tymi ze schematu.
  /// Sekcja „Models” należy do Glauki, „Plugins” liczy się jako „General”: zamknięta lista schematu telemetrii zostaje
  /// bez zmian.
  public static func settingsSection(_ s: SettingsSection) -> String {
    switch s {
    case .models: return SettingsSection.glauka.rawValue
    case .plugins: return SettingsSection.general.rawValue
    default: return s.rawValue
    }
  }

  /// Liczba ekranów w zakresie schematu (`app_launched.displays`).
  public static func displays(_ n: Int) -> Int { min(6, max(1, n)) }
}
