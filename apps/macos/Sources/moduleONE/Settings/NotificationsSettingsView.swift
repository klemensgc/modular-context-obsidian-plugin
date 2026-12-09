// Akcje sekcji Settings › notifications (WP-ONBOARDING2 §4.2, D8): próg tury, dźwięk, banery, podsumowanie po
// powrocie, śledzone, przewodnik, restart usługi. Wiersze: `SettingsRows.notifications`; zapis: `SettingsController`.
import AppKit
import MOCore
import SwiftUI

struct NotificationsActions {
  var setMinTurn: (Int) -> Void = { _ in }
  var setSounds: (Bool) -> Void = { _ in }
  var setBanners: (Bool) -> Void = { _ in }
  var setAway: (Int) -> Void = { _ in }
  var clearFocus: () -> Void = {}
  /// nil = przewodnika nie ma w tej kopii (odnośnik wygaszony, jak pozycja „Show Guide” w menu).
  var showGuide: (() -> Void)? = {}
  /// nil = brak nadzorcy (tryb deweloperski): notka bez przycisku.
  var restartService: (() -> Void)? = nil
}

