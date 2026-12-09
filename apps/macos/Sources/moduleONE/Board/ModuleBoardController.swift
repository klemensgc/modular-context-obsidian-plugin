// Właściciel tablicy na module (D3 v2 §3.4, §3.8, §3.9; K0-30; WP2-04 → WP2-24): tworzy panel, gdy pojawi się ekran
// modułu, podmienia wskaźnik `Touch.board` (BoardHost), chowa panel, gdy ekran zniknie (dawne `syncScreen()` i `var
// board` z main.swift — zachowanie bez zmian), i trzyma stan kalibracji dotyku w locie: `enterCalibration()` ładuje cele
// kalibracji do tego samego panelu i przełącza trasę dotyku w `Touch` na zbieranie 4 rogów, a po zapisie
// `ekranik-kalibracja.json` wraca do tablicy bez restartu (`exitCalibration()`). Flaga argv `--kalibracja` przestaje
// istnieć; wejścia: kreator krok 4 „Kalibruj” (WP2-14) i Stan „Kalibruj ponownie” (WP2-16).
// Ustawienia systemowe nad modułem (K0-30, WP2-24): `suspendForSystemSettings()` chowa panel na czas głębokiego łącza
// albo monitu zgody (`{perm:"open"}` z mostu; kreator kroki 3–4 i `Permissions.willOpenSystemSettings` — wpięcie),
// do ponownej aktywacji moduleONE albo 120 s; w tym czasie `syncScreen()` panelu nie pokazuje.
// Jedna instancja (`shared`) do czasu AppDelegate (WP2-07), który ją przejmie; globalne `board`, `syncScreen()`
// i dawna flaga kalibracji na dole pliku są wyłącznie dla Pulpit/* (bez zmian treści do WP2-21b).
import Cocoa
import MOCore

final class ModuleBoardController {
  static let shared = ModuleBoardController()

  /// Panel tablicy; powstaje przy pierwszym ekranie modułu i zostaje (schowany) po odłączeniu.
  private(set) var board: ModuleBoard?
  /// Tryb kalibracji dotyku (zamiast dawnej flagi argv). W tym trybie dotyk nie idzie do strony ani do Pulpitu,
  /// uchwyt Pulpitu jest schowany, a wejście w Pulpit (uchwyt, USR2) odmawia.
  private(set) var calibrating = false
  /// Numer wejścia w kalibrację: spóźniony powrót po „Gotowe” z poprzedniej kalibracji nie kończy nowej.
  private var calibrationRun = 0
  /// Ile napis „Gotowe — kalibracja zapisana” zostaje na module przed powrotem do tablicy.
  static let calibrationDoneDelay = 1.5
  /// Panel schowany na czas Ustawień systemowych / monitu zgody (K0-30).
  private(set) var suspendedForSettings = false
  private var resumeTimer: Timer?
  private var activeObserver: NSObjectProtocol?
  /// Najdłużej schowany panel (D3 §3.8: „od otwarcia łącza do ponownej aktywacji moduleONE albo 120 s”).
  static let settingsSuspendLimit: TimeInterval = 120

  private init() {}

  /// Tablica powstaje, gdy pojawi się ekran modułu, i chowa się, gdy zniknie. Proces czeka w tle (agent launchd), więc
  /// podłączenie modułu samo pokazuje tablicę.
  func syncScreen() {
    if let s = moduleScreen() {
      if let b = board {
        if Pulpit.modulJest(s) { return }      // tryb pulpitu: tablica zostaje schowana
        if suspendedForSettings { return }     // Ustawienia systemowe nad modułem: panel wraca po powrocie (K0-30)
        if !b.panel.isVisible { log("ekran modułu wrócił: \(Int(s.frame.width))×\(Int(s.frame.height))") }
        b.place(on: s.frame)
      } else {
        log("ekran modułu: \(Int(s.frame.width))×\(Int(s.frame.height))")
        let b = ModuleBoard(frame: s.frame, content: calibrating ? .calibration : .board)
        board = b; Touch.board = b
        if suspendedForSettings { b.panel.orderOut(nil); return }
      }
      Uchwyt.pokaz(na: s.frame)                // uchwyt trybu pulpitu w rogu tablicy (nie w kalibracji)
    } else if let b = board, b.panel.isVisible || Tryb.teraz == .pulpit {
      Pulpit.modulZniknal()                    // odłączenie modułu = tryb tablicy przy następnym podłączeniu
      b.panel.orderOut(nil)
      log("ekran modułu zniknął — czekam na ponowne podłączenie")
    }
  }

  /// Kalibracja dotyku w locie (D35): cele w rogach na panelu modułu, dotyk do zbieracza 4 rogów. Bez modułu panel
  /// pokaże cele, gdy moduł się pojawi. Z trybu pulpitu najpierw powrót do tablicy (panel musi być na module).
  func enterCalibration() {
    guard !calibrating else { return }
    if Tryb.teraz == .pulpit { Pulpit.exitDesktop("kalibracja dotyku") }
    calibrating = true
    calibrationRun += 1
    let run = calibrationRun
    Touch.przerwij()                           // gest tablicy w toku: zamknięty, strona bez otwartego dotyku
    Uchwyt.schowaj()
    Touch.calibration = CalibrationCollector()
    Touch.onCalibrated = { [weak self] in
      DispatchQueue.main.asyncAfter(deadline: .now() + ModuleBoardController.calibrationDoneDelay) {
        guard let self, self.calibrationRun == run else { return }
        self.exitCalibration()
      }
    }
    board?.show(.calibration)
    log("kalibracja: start — stuknij środek każdego z 4 krzyżyków na module")
  }

  /// Panel modułu schowany na czas głębokiego łącza do Ustawień systemowych albo monitu zgody (K0-30, D3 §3.8: incydent
  /// 19.10 — Ustawienia pod panelem modułu, a przed nadaniem Dostępności Evict ich nie przeniesie). Wraca przy ponownej
  /// aktywacji moduleONE, po `resumeAfterSystemSettings` (monit zamknięty) albo po 120 s. Ponowne wywołanie przedłuża.
  func suspendForSystemSettings() {
    resumeTimer?.invalidate()
    resumeTimer = Timer.scheduledTimer(withTimeInterval: ModuleBoardController.settingsSuspendLimit, repeats: false) {
      [weak self] _ in self?.resumeAfterSystemSettings(reason: "120 s")
    }
    guard !suspendedForSettings else { return }
    suspendedForSettings = true
    board?.panel.orderOut(nil)
    Uchwyt.schowaj()
    activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
      self?.resumeAfterSystemSettings(reason: "powrót do moduleONE")
    }
    ViewerLease.shared.update()
    log("tablica na module: schowana na czas Ustawień systemowych")
  }

  /// Koniec `suspendForSystemSettings`: panel wraca na ekran modułu (`syncScreen`).
  func resumeAfterSystemSettings(reason: String) {
    guard suspendedForSettings else { return }
    suspendedForSettings = false
    resumeTimer?.invalidate()
    resumeTimer = nil
    if let o = activeObserver { NotificationCenter.default.removeObserver(o) }
    activeObserver = nil
    log("tablica na module: wraca (\(reason))")
    syncScreen()
    ViewerLease.shared.update()
  }

  /// Koniec kalibracji (po zapisie albo przerwana): dotyk wraca do tablicy, panel ładuje stronę tablicy. Nowe
  /// odwzorowanie działa od razu (`Touch.cal` ustawia trasa kalibracji przy zapisie), bez restartu procesu.
  func exitCalibration() {
    guard calibrating else { return }
    calibrating = false
    Touch.calibration = nil
    Touch.onCalibrated = nil
    board?.show(.board)
    if let b = board, b.panel.isVisible, let s = moduleScreen() { Uchwyt.pokaz(na: s.frame) }
    log("kalibracja: koniec — tablica")
  }
}

// MARK: - zgodność z Pulpit/* (pliki bez zmian treści do WP2-21b, D3 v2 §9.2)

/// Tablica na module (dawne `var board` z main.swift); czytają ją Pulpit.enterDesktop/exitDesktop.
var board: ModuleBoard? { ModuleBoardController.shared.board }
/// Dawne `syncScreen()` z main.swift (Pulpit.ekranUsuniety).
func syncScreen() { ModuleBoardController.shared.syncScreen() }
/// Dawna flaga argv `--kalibracja`, teraz stan kontrolera w locie (K0-30): Pulpit (uchwyt, wejście w pulpit, USR2)
/// sprawdza ją jak dotąd. Znika razem z odwołaniami w Pulpit.swift (WP2-21b).
var CALIBRATE: Bool { ModuleBoardController.shared.calibrating }
