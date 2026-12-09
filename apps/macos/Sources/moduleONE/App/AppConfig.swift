// Stałe aplikacji (D3 v2 §2.3, WP2-03): dawne globalne `pageURL`, `DESIGN_WIDTH` i `CAL_FILE` z main.swift jako
// statyczne `let` (leniwe, inicjalizowane przy pierwszym użyciu, więc bez pułapki kolejności kodu top-level main.swift),
// ścieżki z `DockPaths` (MOCore) i adres wsparcia z Info.plist (`MOSupportEmail`, K0-05a).
import CoreGraphics
import Foundation
import MOCore

enum AppConfig {
  /// Ścieżki tablicy i demona (D3 v2 §11.1) z env tego procesu, jak w demonie (MC_DOCK_DIR, MC_DOCK_PORT).
  /// Zły env → ścieżki domyślne (~/.modular-context/dock, port 47823) i jedna linia w logu.
  static let paths: DockPaths = {
    do { return try DockPaths.resolve(env: ProcessInfo.processInfo.environment) } catch {
      log("ścieżki tablicy: \(error) — używam domyślnych")
      return DockPaths(home: NSHomeDirectory())
    }
  }()

  /// Adres strony tablicy: pierwszy argument zaczynający się od „http” (tryb deweloperski, jak dotąd), inaczej
  /// http://127.0.0.1:<port>/ (domyślnie 47823). Nieparsowalny argument → adres domyślny.
  static let pageURL: URL = CommandLine.arguments.dropFirst().first(where: { $0.hasPrefix("http") })
    .flatMap { URL(string: $0) } ?? paths.boardURL

  /// Strona tablicy jest projektowana na 720 px CSS (panel modułu 720×720, K0-29).
  static let designWidth: CGFloat = 720

  /// Kalibracja dotyku (`<dir>/ekranik-kalibracja.json`).
  static var calibrationFile: String { paths.calibration }

  /// Adres „Napisz do wsparcia” z klucza `MOSupportEmail` w Info.plist (K0-05a; plik należy do WP3, K0-06).
  /// nil (brak klucza, pusty, bez „@”) → przycisk „Napisz do wsparcia” ukryty (D3 v2 §6.1).
  static let supportEmail: String? = supportEmail(fromInfoValue: Bundle.main.object(forInfoDictionaryKey: "MOSupportEmail"))

  static func supportEmail(fromInfoValue v: Any?) -> String? {
    guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s.contains("@") else { return nil }
    return s
  }
}

/// Zgodność z plikami przeniesionymi w WP2-02 bez zmian treści (`Pulpit/Dyktowanie.swift` czyta `pageURL`).
/// Nowy kod używa `AppConfig.pageURL`; alias znika, gdy Pulpit przejdzie na `AppConfig` (WP2-21b).
var pageURL: URL { AppConfig.pageURL }
