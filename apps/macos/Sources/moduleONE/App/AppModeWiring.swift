// Tryb aplikacji i dźwięk (UX1 P2/P3): jedno miejsce, które czyta `WidgetSettingsStore.app`
// (`appMode`, `soundsOn`) i przenosi je na żywe obiekty.
//   · `launched` — tryb, w którym aplikacja wystartowała (krok 9 `AppDelegate` uruchamia sterownik modułu tylko
//     w `device`). Zmiana wymagająca restartu (`AppMode.needsRestart`) daje „Restart to apply” w Ustawieniach
//     i w menu paska (`restartNow` → `Relaunch.now(.modeChange)`).
//   · `AppActions.openBoard` istnieje WYŁĄCZNIE w trybie `testBoard` (P1: okno tablicy ekranika otwiera się tylko
//     tam) — przełączenie notch ↔ test board działa od razu; wyjście z `testBoard` zamyka okno tablicy.
//   · dźwięk gra demon (`alarmSound`), aplikacja jest właścicielem ustawienia: `pushSounds()` po każdym `running`
//     nadzorcy i po każdej zmianie (`POST /api/settings {alarmSound}`); domyślnie wyłączony („default bez dzwonka”).
// Log tylko klasami (K0-32). Wątek główny.
import AppKit
import MOCore

final class AppModeWiring {
  static let shared = AppModeWiring()

  /// Tryb z chwili startu (ustawia `AppDelegate` przed krokiem 9).
  private(set) var launched: AppMode = WidgetSettingsStore.app.value.appMode
  private var observer: UUID?
  private var lastMode: AppMode?
  private var lastSounds: Bool?

  /// Bieżący tryb z ustawień.
  var current: AppMode { WidgetSettingsStore.app.value.appMode }
  var soundsOn: Bool { WidgetSettingsStore.app.value.soundsOn }
  /// Zmiana trybu czeka na restart.
  var restartNeeded: Bool { AppMode.needsRestart(launched: launched, now: current) }

  /// Start (krok 9 `AppDelegate`, przed `startModule`): zapamiętuje tryb startu i obserwuje ustawienia.
  func install() {
    launched = current
    lastMode = current
    lastSounds = soundsOn
    applyBoardAction(current)
    observer = WidgetSettingsStore.app.observe { [weak self] s in self?.settingsChanged(s) }
    lifecycleLog("mode", "\(launched.rawValue) dźwięk \(soundsOn ? 1 : 0)")
  }

  func setMode(_ m: AppMode) {
    WidgetSettingsStore.app.update { $0.appMode = m }
  }

  func setSounds(_ on: Bool) {
    WidgetSettingsStore.app.update { $0.soundsOn = on }
  }

  func toggleSounds() { setSounds(!soundsOn) }

  /// „Restart to apply”: ponowne uruchomienie (z pytaniem o pracę w toku, jak przy zgodach).
  func restartNow() {
    log("mode.restart \(launched.rawValue)→\(current.rawValue)")
    Relaunch.now(reason: .modeChange)
  }

  /// Dźwięk do demona (`alarmSound`); bez demona nic się nie dzieje (kolejne `running` wyśle jeszcze raz).
  func pushSounds(port: Int = AppConfig.paths.port) {
    let on = soundsOn
    LocalHTTP.shared.request(method: "POST", port: port, path: "/api/settings",
                             headers: ["X-MC-Dock": "1", "Content-Type": "application/json"],
                             body: SettingsPatch.sounds(on), timeoutMs: 3_000) { r in
      let cls: String
      switch r {
      case let .response(status, _): cls = "http-\(status)"
      case .failed: cls = "unreachable"
      }
      DispatchQueue.main.async { log("settings.sounds \(on ? 1 : 0) \(cls)") }
    }
  }

  // MARK: zmiany

  private func settingsChanged(_ s: WidgetSettings) {
    if s.appMode != lastMode {
      lastMode = s.appMode
      log("settings.mode \(s.appMode.rawValue) restart=\(restartNeeded ? 1 : 0)")
      applyBoardAction(s.appMode)
      if !s.appMode.showsBoardWindow { MacBoardWindow.closeIfOpen() }
      WidgetController.shared.boardAvailable = s.appMode.showsBoardWindow
    }
    if s.soundsOn != lastSounds {
      lastSounds = s.soundsOn
      pushSounds()
    }
  }

  /// „Open board” / menu Okno → Tablica / ponowne otwarcie aplikacji: okno tablicy tylko w trybie testowym.
  private func applyBoardAction(_ m: AppMode) {
    AppActions.shared.openBoard = m.showsBoardWindow ? { MacBoardWindow.show() } : nil
  }
}
