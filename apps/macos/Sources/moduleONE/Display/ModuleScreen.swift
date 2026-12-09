// Ekran modułu (D3 v2 §10, K0-30; WP2-04, pamięć podręczna WP2-11): dawne `moduleScreen()` z main.swift zastąpione
// wyborem z MOCore/Display/ModuleSelection.swift — (1) ekran dodatkowy producenta 0x33C3 (`CGDisplayVendorNumber`),
// (2) zapas „kształt”: najmniejszy kwadratowy ekran dodatkowy; obie reguły tylko przy obecnym USB modułu, moduł jako
// ekran główny → brak. Obecność USB podaje ModuleDevice (IORegistry od WP2-11; „nieznana” = jak przed WP2, czyli
// reguła kształtu bez warunku USB). Przy każdej zmianie wyboru jedna linia `display.module …` w logu.
// Pamięć podręczna (D3 §10): wybór liczony raz i trzymany do unieważnienia — `didChangeScreenParametersNotification`,
// `CGDisplayRegisterReconfigurationCallback`, zmiana obecności USB (`ModuleDevice`), wybudzenie ekranów; dawniej
// `CGDisplayVendorNumber` każdego ekranu przy każdym ruchu myszy (odbijacz). Obserwatory zakłada `startCache()`
// (AppDelegate krok 9, przed Pulpitem) albo pierwsze `current()`. Tylko wątek główny.
// Tu też odbijacz kursora: mysz nie wjeżdża na ekran modułu w trybie tablicy.
import Cocoa
import MOCore

enum ModuleScreen {
  /// Ekran modułu i reguła wyboru albo nil (bez modułu, moduł jako ekran główny, USB modułu nieobecne).
  static func current() -> (screen: NSScreen, rule: RegulaModulu)? {
    startCache()
    if let c = cache { return c.pick }
    let screens = NSScreen.screens
    let info = screens.map(describe)
    var pick: (screen: NSScreen, rule: RegulaModulu)?
    if let w = wyborModulu(info, usbObecny: usbPresent), w.indeks < screens.count { pick = (screens[w.indeks], w.regula) }
    note(pick.map { ($0.screen, $0.rule) }, info)
    cache = Cache(pick: pick, mainIsModule: modulJestEkranemGlownym(info, usbObecny: usbPresent))
    return pick
  }

  /// Moduł jest ekranem głównym (Stan ostrzega, zrzut zgłasza `shotInfo.mainIsModule`, K0-21).
  static var isMainScreen: Bool {
    _ = current()
    return cache?.mainIsModule ?? false
  }

  /// `.unknown` (przed `ModuleDevice.start()` albo bez powiadomień rejestru) liczy się jak obecne: wybór jak przed WP2.
  static var usbPresent: Bool { ModuleDevice.usbPresence != .absent }

  // MARK: pamięć podręczna (WP2-11)

  private struct Cache {
    let pick: (screen: NSScreen, rule: RegulaModulu)?
    let mainIsModule: Bool
  }
  private static var cache: Cache?
  private static var cacheObservers: [NSObjectProtocol] = []
  private static var cgCallbackInstalled = false

  /// Następne `current()` liczy wybór od nowa (zmiana ekranów albo obecności USB).
  static func invalidate() { cache = nil }

  /// Obserwatory unieważniające pamięć. Idempotentne; wołać z wątku głównego.
  static func startCache() {
    guard cacheObservers.isEmpty else { return }
    cacheObservers.append(NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in invalidate() })
    cacheObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in invalidate() })
    guard !cgCallbackInstalled else { return }
    cgCallbackInstalled = true
    // Przychodzi osobno dla każdego ekranu, także gdy NSApplication skleja zmiany w jedno powiadomienie; może przyjść
    // spoza wątku głównego.
    CGDisplayRegisterReconfigurationCallback({ _, _, _ in
      if Thread.isMainThread { ModuleScreen.invalidate() } else { DispatchQueue.main.async { ModuleScreen.invalidate() } }
    }, nil)
  }

  static func displayID(_ s: NSScreen) -> CGDirectDisplayID {
    (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
  }
  static func describe(_ s: NSScreen) -> EkranInfo {
    EkranInfo(rozmiar: s.frame.size, producent: CGDisplayVendorNumber(displayID(s)))
  }

  /// Ostatni zalogowany wybór (`brak` na starcie: bez modułu przy starcie nic nie trafia do logu).
  private static var lastNote = "brak"
  private static func note(_ pick: (NSScreen, RegulaModulu)?, _ info: [EkranInfo]) {
    let line: String
    if let pick {
      let (s, rule) = pick
      let d = describe(s)
      line = "rule=\(rule.rawValue) vendor=" + String(format: "0x%04X", d.producent)
        + " size=\(Int(d.rozmiar.width))×\(Int(d.rozmiar.height)) id=\(displayID(s))"
    } else {
      line = modulJestEkranemGlownym(info, usbObecny: usbPresent) ? "brak (moduł jest ekranem głównym)" : "brak"
    }
    guard line != lastNote else { return }
    lastNote = line
    log("display.module " + line)
  }

  /// Mysz nie wjeżdża na ekran modułu (tylko dotyk): kursor odbija się na krawędzi głównego ekranu.
  /// Dzięki temu macOS nie przenosi tam Docka (przenosi go na ekran, gdzie kursor dociśnie dolną krawędź).
  /// W trybie pulpitu odbijacz śpi: kursor z dotyku i prawdziwa mysz mają być na module.
  static func installCursorFence() {
    NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]) { _ in
      guard Tryb.teraz == .tablica, let mod = moduleScreen(), let main = NSScreen.screens.first else { return }
      let loc = NSEvent.mouseLocation
      guard mod.frame.contains(loc) else { return }
      let f = main.frame
      let x = min(max(loc.x, f.minX + 1), f.maxX - 2), y = min(max(loc.y, f.minY + 1), f.maxY - 2)
      CGWarpMouseCursorPosition(CGPoint(x: x, y: f.maxY - y))     // CG: początek w lewym górnym rogu głównego ekranu
    }
  }
}

/// Ekran modułu bez reguły (dawne `moduleScreen()`; wołają Evict, ModuleBoardController, odbijacz i Pulpit/*).
func moduleScreen() -> NSScreen? { ModuleScreen.current()?.screen }
