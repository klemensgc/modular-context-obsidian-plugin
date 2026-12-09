// Obserwator ekranów widgetu (WP-DESKTOP DT-4; K0-76): jedyne miejsce w Widget/, które czyta `NSScreen` (strażnik
// planu: `grep -rn 'NSScreen' Sources/moduleONE/Widget/` → tylko ten plik). Przepisuje ekrany na `NotchScreenInfo`
// (MOCore) i wybiera ekran przez `NotchScreenPick`: wbudowany z wcięciem, a bez niego pas zastępczy u góry na środku
// ekranu; nil tylko bez żadnego ekranu.
// Odświeżenie przy zmianie konfiguracji ekranów i trybu skalowania (`didChangeScreenParametersNotification`),
// po wybudzeniu ekranów i z `CGDisplayRegisterReconfigurationCallback` (przychodzi per ekran, bywa poza wątkiem
// głównym) — jak `ModuleScreen` (E/Display/ModuleScreen.swift:44-62). Zmiany sklejane w jedno przeliczenie
// (0,25 s: macOS wysyła serię powiadomień przy podpięciu monitora); `onChange` tylko przy innej geometrii.
import AppKit
import MOCore

final class WidgetScreenWatcher {
  /// Nowa geometria (nil = brak ekranu z wcięciem). Wołane na wątku głównym, bez powtórek.
  var onChange: ((NotchGeometry?) -> Void)?
  private(set) var current: NotchGeometry?
  private var observers: [NSObjectProtocol] = []
  private var pending = false
  private var started = false
  /// Jeden callback CG na proces (rejestracja jest globalna, bez wyrejestrowania przy `stop`).
  private static var cgInstalled = false
  private static weak var active: WidgetScreenWatcher?

  /// Start (idempotentny): od razu liczy geometrię i woła `onChange`, jeśli jest inna niż nil albo poprzednia.
  func start() {
    guard !started else { return }
    started = true
    WidgetScreenWatcher.active = self
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                    queue: .main) { [weak self] _ in self?.scheduleRefresh() })
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.scheduleRefresh() })
    if !WidgetScreenWatcher.cgInstalled {
      WidgetScreenWatcher.cgInstalled = true
      CGDisplayRegisterReconfigurationCallback({ _, _, _ in
        let go: () -> Void = { WidgetScreenWatcher.active?.scheduleRefresh() }
        if Thread.isMainThread { go() } else { DispatchQueue.main.async { go() } }
      }, nil)
    }
    refresh()
  }

  func stop() {
    guard started else { return }
    started = false
    for o in observers {
      NotificationCenter.default.removeObserver(o)
      NSWorkspace.shared.notificationCenter.removeObserver(o)
    }
    observers.removeAll()
    if WidgetScreenWatcher.active === self { WidgetScreenWatcher.active = nil }
    current = nil
  }

  private func scheduleRefresh() {
    guard started, !pending else { return }
    pending = true
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
      guard let self else { return }
      self.pending = false
      self.refresh()
    }
  }

  /// Przelicza teraz (wątek główny).
  func refresh() {
    guard started else { return }
    let screens = WidgetScreenWatcher.snapshot()
    let g = NotchScreenPick.choose(screens)
    lastAbsence = NotchScreenPick.absence(screens)
    guard g != current else { return }
    current = g
    onChange?(g)
  }

  /// Dlaczego nie ma prawdziwego wcięcia (pas zastępczy) z ostatniego przeliczenia (do logu klasowego).
  private(set) var lastAbsence: NotchScreenPick.Absence?

  /// Ekrany w kolejności `NSScreen.screens` jako dane MOCore.
  static func snapshot() -> [NotchScreenInfo] {
    // Wysokość paska menu dla pasa zastępczego z menu aplikacji, nie z `visibleFrame` .
    let menuBarHeight = NSApp?.mainMenu?.menuBarHeight ?? 0
    return NSScreen.screens.map { s in
      let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
      return NotchScreenInfo(displayID: id, isBuiltin: id != 0 && CGDisplayIsBuiltin(id) != 0, frame: s.frame,
                             safeAreaTop: s.safeAreaInsets.top, auxiliaryTopLeft: s.auxiliaryTopLeftArea,
                             auxiliaryTopRight: s.auxiliaryTopRightArea,
                             menuBarHeight: menuBarHeight)
    }
  }
}
