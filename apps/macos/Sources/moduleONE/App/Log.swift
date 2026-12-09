// Dziennik aplikacji (WP2-03 → WP2-16, K0-32b; D3 v2 §3.1 pkt 1, §11.1): każda linia `log(…)` idzie na stderr
// z prefiksem „ekranik: ” (jak dotąd — przechwytuje go launchd w instalacjach deweloperskich) **i** do pliku
// `moduleone-app.log` w katalogu logów tablicy (`DockPaths.logDir`: `~/Library/Logs/modular-context/`, przy
// `MC_DOCK_DIR` — ten katalog, jak logi demona), 0600, rotacja prosta 2 × 5 MB (`AppLogFile` w
// MOCore/Diagnostics/LogTail.swift: znacznik ISO 8601 UTC jak `dockd.log`, jedna linia na wpis). Stan i raport
// czytają ten plik (`LogTail`). W log(…) nigdy treści pól pod palcem ani tytułów cudzych okien (K0-32, K0-32a —
// strażnik w scripts/testy.sh), poleceń, transkrypcji ani audio; plik niczego nie dokłada do linii.
//
// Plik pisze wyłącznie aplikacja w bundlu `.app` (`AppLog.writesFile`). Proces testów (`swift test`: AppTests ładuje ten
// moduł) i uprzęże kadrów (te same źródła zlinkowane w gołą binarkę) piszą tylko na stderr: inaczej ich linie
// trafiałyby do prawdziwego dziennika człowieka, a raport i Stan pokazywałyby je jak zdarzenia jego aplikacji.
// Wyjątek: jawne `MC_DOCK_DIR` (własny katalog tablicy, np. piaskownica próby) poza procesem testów.
//
// Ścieżka liczona tu z env procesu (`DockPaths.resolve`), nie z `AppConfig.paths`: `AppConfig.paths` sam loguje
// błąd env przy pierwszym użyciu, a leniwa inicjalizacja wołająca `log` z wnętrza siebie zablokowałaby proces.
import Foundation
import MOCore

enum AppLog {
  /// Czy `log(…)` pisze do pliku (czysta reguła, testy w `AppLogTargetTests`). false = tylko stderr.
  /// `bundlePath` = `Bundle.main.bundlePath`; `testProcess` = przebieg testów (`TestRun.isActive`, po obrazach procesu).
  static func writesFile(env: [String: String], bundlePath: String, testProcess: Bool) -> Bool {
    if testProcess { return false }
    let dir = env["MC_DOCK_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let inApp = bundlePath.hasSuffix(".app") || bundlePath.hasSuffix(".app/")
    return inApp || !dir.isEmpty
  }

  /// `moduleone-app.log` (zły env → ścieżki domyślne, bez logowania). Ścieżka do odczytu (Stan, raport); zapis tylko
  /// przez `file`.
  static let path: String = {
    let paths = (try? DockPaths.resolve(env: ProcessInfo.processInfo.environment)) ?? DockPaths(home: NSHomeDirectory())
    return paths.appLog
  }()

  /// Plik dziennika (otwierany przy pierwszej linii; błąd zapisu wyłącza go na 30 s, stderr działa dalej). nil =
  /// proces testów, uprząż albo goła binarka bez `MC_DOCK_DIR`: tylko stderr.
  static let file: AppLogFile? = writesFile(env: ProcessInfo.processInfo.environment, bundlePath: Bundle.main.bundlePath,
                                            testProcess: TestRun.isActive) ? AppLogFile(path: path) : nil
}

func log(_ s: String) {
  FileHandle.standardError.write(("ekranik: " + s + "\n").data(using: .utf8)!)
  AppLog.file?.write(s)
}
