// WP-ONBOARDING2 §8.2: jedyny punkt styku torów MENU i ONBOARDING w celu aplikacji.
// Plik identyczny w obu gałęziach; zmienia go tylko integrator.
import Foundation

enum GuideBridge {
  /// Ustawia tor ONBOARDING (`AppDelegate`): otwiera przewodnik od pierwszego ekranu (tryb `guide`).
  /// nil = przewodnika nie da się otworzyć (pozycja „Show Guide” wyszarzona).
  static var showGuide: (() -> Void)?
  /// Ustawia tor MENU (`StatusMenu.install()`): otwiera Ustawienia na sekcji o tym `rawValue`
  /// (`"notifications"`, `"general"`, `"voice"`, `"module"`); nieznana wartość = General.
  static var openSettings: ((_ section: String) -> Void)?
}
