// Stan i akcje sekcji Settings › superagent (R3 W2, A1 + G2; kontrakt R3 §5, §11.1, §11.3): tryb auto — Prepare /
// Countdown (domyślny) / Autopilot — oraz kronika Glauki: włącz/wyłącz, folder (choose… / default) i stan lokalnego gita.
// Czyta i zapisuje przez `GET/POST /api/superagent/settings` (`SettingsController`). Stara usługa bez trasy → jedno
// zdanie zamiast wierszy. Wiersze: `SettingsRows.superagent`.
import AppKit
import MOCore
import SwiftUI

/// Stan panelu Superagent w `SettingsState`.
struct SuperagentSettingsPane: Equatable {
  /// nil = jeszcze nie odczytane albo demon bez trasy (`available == false`).
  var settings: SuperagentSettings?
  var available = true
  /// Zapis w toku (przełączniki wygaszone).
  var saving = false
  /// Jedno zdanie po odmowie demona (np. folder złamał regułę).
  var note: String?
}

struct SuperagentSettingsActions {
  var setMode: (SuperagentMode) -> Void = { _ in }
  var setKronika: (Bool) -> Void = { _ in }
  var chooseDir: () -> Void = {}
  var defaultDir: () -> Void = {}
}

