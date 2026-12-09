// Własne okna zawsze na ekranie głównym (K0-30, D3 v2 §3.8; WP2-07): kreator, Stan, Ustawienia, „O programie”,
// okno tablicy na Macu, „Przenieś do Aplikacji”, alerty, okna Sparkle i panele wyboru plików (jako arkusze własnych
// okien jadą z rodzicem). Ekran główny = `NSScreen.screens.first` (ten z paskiem menu). Obserwator
// `didBecomeKey`/`didChangeScreen` dla okien własnego procesu: okno zwykłe, które choć częściowo leży na ekranie
// modułu, wraca na środek ekranu głównego. Evict tego nie zrobi — pomija własny pid (incydent 19.10: Ustawienia
// systemowe i okna pod panelem modułu). Okna bez paska tytułu (panel tablicy na module, `KeyDrop`, uchwyty Pulpitu,
// okno offscreen DirectUSB) i nieaktywujące panele nie są ruszane; `exclude` dla wyjątków. Tylko wątek główny.
import Cocoa

enum WindowPlacement {
  /// Ekran modułu (domyślnie `ModuleScreen`; w WP2-11 ekran z `DisplayCoordinator`). nil = brak modułu albo moduł
  /// jest ekranem głównym (wtedy nie ma dokąd uciekać).
  static var moduleScreen: () -> NSScreen? = { ModuleScreen.current()?.screen }

  private static var observers: [NSObjectProtocol] = []
  private static let excluded = NSHashTable<NSWindow>.weakObjects()

  /// Obserwatory okien własnego procesu (raz, z `AppDelegate`).
  static func install() {
    guard observers.isEmpty else { return }
    let nc = NotificationCenter.default
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification] {
      observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { n in
        if let w = n.object as? NSWindow { keepOffModule(w) }
      })
    }
    // Podłączenie modułu przy otwartym oknie: macOS potrafi przenieść okno na nowy ekran.
    observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.windows.forEach(keepOffModule) }
    })
  }

  /// Okno, którego nie przestawiać (np. własne okno celowo na module).
  static func exclude(_ w: NSWindow) { excluded.add(w) }

  /// Okno zwykłe: pasek tytułu, nie nieaktywujący panel, nie arkusz, nie wykluczone.
  static func eligible(_ w: NSWindow) -> Bool {
    w.styleMask.contains(.titled) && !w.styleMask.contains(.nonactivatingPanel) && !w.isSheet && !excluded.contains(w)
  }

  /// Okno na ekranie modułu (choćby częściowo) → środek ekranu głównego.
  static func keepOffModule(_ w: NSWindow) {
    guard eligible(w), w.isVisible, let mod = moduleScreen(), let main = NSScreen.screens.first,
          mod.frame != main.frame, w.frame.intersects(mod.frame) else { return }
    move(w, to: main)
    log("lifecycle.window okno własne z ekranu modułu na ekran główny")
  }

  /// Przed pokazaniem: okno spoza ekranu głównego albo zachodzące na moduł → środek ekranu głównego; okno już na
  /// ekranie głównym zostaje (zapamiętana pozycja `setFrameAutosaveName` działa).
  static func ensureOnMain(_ w: NSWindow) {
    guard let main = NSScreen.screens.first else { return }
    let f = w.frame
    let onMain = main.frame.contains(NSPoint(x: f.midX, y: f.midY))
    let onModule = moduleScreen().map { $0.frame != main.frame && f.intersects($0.frame) } ?? false
    if onMain && !onModule { return }
    move(w, to: main)
  }

  /// Początek ramki o rozmiarze `size` na środku `visible`; okno większe niż ekran — przy lewej i górnej krawędzi.
  static func origin(for size: NSSize, in visible: NSRect) -> NSPoint {
    let x = size.width >= visible.width ? visible.minX
      : min(max(visible.midX - size.width / 2, visible.minX), visible.maxX - size.width)
    let y = size.height >= visible.height ? visible.maxY - size.height
      : min(max(visible.midY - size.height / 2, visible.minY), visible.maxY - size.height)
    return NSPoint(x: x.rounded(), y: y.rounded())
  }

  private static func move(_ w: NSWindow, to s: NSScreen) {
    let vis = s.visibleFrame
    var size = w.frame.size
    if w.styleMask.contains(.resizable) {           // okno większe niż ekran główny: dopasowanie, jeśli wolno
      size = NSSize(width: min(size.width, max(vis.width, w.minSize.width)), height: min(size.height, max(vis.height, w.minSize.height)))
    }
    w.setFrame(NSRect(origin: origin(for: size, in: vis), size: size), display: true)
  }
}
