// Przełącznik przebiegu testów: w `swift test` okna i panele aplikacji powstają i są dla logiki zwykłymi oknami
// (`isVisible`, ramka, kolejność, klucz), ale są przezroczyste, a aplikacja nie aktywuje się i nie zmienia polityki
// aktywacji (bez ikony w Docku i bez przejmowania klawiatury). Na ekranie nie pojawia się nic.
// Wykrycie wyłącznie po obrazach załadowanych do procesu: pakiet testów `.xctest` albo framework Testing/XCTest.
// Zwykła aplikacja ich nie ładuje; ani zmienna środowiskowa, ani ustawienie, ani argument tego trybu nie włączają.
// Każde wysunięcie okna w kodzie aplikacji idzie przez `stageFrontRegardless` / `stageKeyAndFront`, każda aktywacja
// przez `TestRun.activateApp` / `forceActivateApp` / `activateFrom`, podskoczenie w Docku przez `requestAttention`
// (strażnik źródeł w testach pilnuje, że gołych wywołań nie ma).
// Cisza w przebiegu testów: klawisz bez odbiorcy gra dźwięk alertu dwiema drogami AppKit. (1) Łańcuch odpowiedzi
// kończy się na `noResponder(for:)` ostatniego respondera (okno albo jego kontroler). (2) Klawisz obsługi okna
// (Escape, cmd+kropka) idzie jako polecenie (`cancel:`) do `doCommand(by:)` pierwszego respondera (widok albo okno),
// a systemowa implementacja bez odbiorcy polecenia gra alert sama. Przy pierwszym odczycie `isActive` w przebiegu
// testów te metody zostają raz podmienione: `noResponder(for:)` na licznik (`unhandledKeys`) bez wołania oryginału,
// `doCommand(by:)` (w `NSResponder` i `NSWindow`) na `tryToPerform(_:with:)`, czyli ten sam odbiorca polecenia,
// a polecenie bez odbiorcy idzie do licznika. Obejmuje to każde okno, panel, widok i kontroler, także z przyszłych
// testów. Pakiet testów odczytuje `isActive` już w inicjalizatorze obrazu (przy załadowaniu do procesu), więc
// podmiana stoi, zanim ruszy pierwszy test, niezależnie od ich kolejności.
// Dźwięki z kodu aplikacji idą przez `TestRun.beep()` / `TestRun.play(_:)` (strażnik źródeł w testach).
import Cocoa
import MachO
import ObjectiveC

enum TestRun {
  /// Proces jest przebiegiem testów (liczone raz: kod aplikacji w testach siedzi w pakiecie już załadowanym).
  static let isActive: Bool = {
    let active = detect(images: loadedImages())
    installQuiet(active: active)
    return active
  }()

  /// Ile razy akcja (zwykle klawisz) nie znalazła odbiorcy w łańcuchu odpowiedzi; liczone tylko w przebiegu testów.
  private(set) static var unhandledKeys = 0
  /// Ile dźwięków aplikacji (`beep`, `play`) przebieg testów pominął.
  private(set) static var mutedSounds = 0
  /// Implementacja-licznik wstawiona w miejsce systemowego `noResponder(for:)` (nil poza przebiegiem testów).
  private(set) static var quietIMP: IMP?
  /// Implementacja wstawiona w miejsce systemowego `doCommand(by:)` w `NSResponder` i `NSWindow` (nil poza
  /// przebiegiem testów).
  private(set) static var quietCommandIMP: IMP?
  private static var quieted: Set<ObjectIdentifier> = []

  /// Podmiana `noResponder(for:)` w klasie `cls` (domyślnie `NSResponder`, czyli każde okno, panel i kontroler) na
  /// licznik bez dźwięku; przy `NSResponder` także `doCommand(by:)` w `NSResponder` i `NSWindow` (polecenie bez
  /// odbiorcy do licznika).
  /// Zależy wyłącznie od `active`: poza przebiegiem testów nic nie zmienia i zwraca false.
  @discardableResult
  static func installQuiet(active: Bool, on cls: AnyClass = NSResponder.self) -> Bool {
    guard active else { return false }
    let key = ObjectIdentifier(cls)
    if quieted.contains(key) { return true }
    let sel = #selector(NSResponder.noResponder(for:))
    guard let m = class_getInstanceMethod(cls, sel) else { return false }
    let keyDown = #selector(NSResponder.keyDown(with:))
    let quiet: @convention(block) (AnyObject, Selector) -> Void = { _, missed in
      if missed == keyDown { TestRun.unhandledKeys += 1 }
    }
    let imp = imp_implementationWithBlock(quiet)
    class_replaceMethod(cls, sel, imp, method_getTypeEncoding(m))
    if cls == NSResponder.self {
      quietIMP = imp
      quietCommandIMP = quietCommands()
    }
    quieted.insert(key)
    return true
  }

  /// `doCommand(by:)` w przebiegu testów, w `NSResponder` (widoki i kontrolery bez własnej implementacji) i w `NSWindow`
  /// (własna implementacja okna): polecenie dostaje ten sam odbiorca co w systemowej implementacji
  /// (`tryToPerform(_:with:)` odbiorcy, dla okna także delegat), a polecenie bez odbiorcy trafia do licznika zamiast
  /// do dźwięku alertu. Klasy z własnym `doCommand(by:)` (np. pola tekstowe) zostają bez zmian. Wołane wyłącznie
  /// z `installQuiet` w przebiegu testów.
  private static func quietCommands() -> IMP? {
    let sel = #selector(NSResponder.doCommand(by:))
    let command: @convention(block) (NSResponder, Selector) -> Void = { r, cmd in
      if !r.tryToPerform(cmd, with: nil) { TestRun.unhandledKeys += 1 }
    }
    let imp = imp_implementationWithBlock(command)
    for cls in [NSResponder.self, NSWindow.self] {
      guard let m = class_getInstanceMethod(cls, sel) else { return nil }
      class_replaceMethod(cls, sel, imp, method_getTypeEncoding(m))
    }
    return imp
  }

  /// `NSSound.beep()` poza przebiegiem testów.
  static func beep() {
    guard !isActive else { mutedSounds += 1; return }
    NSSound.beep()
  }

  /// `sound?.play()` poza przebiegiem testów (w testach false, nic nie gra).
  @discardableResult
  static func play(_ sound: NSSound?) -> Bool {
    guard !isActive else { mutedSounds += 1; return false }
    return sound?.play() ?? false
  }

  /// Dźwięk systemowy o nazwie `name` (np. "Tink") poza przebiegiem testów (w testach false, nic nie gra).
  @discardableResult
  static func play(named name: NSSound.Name) -> Bool {
    guard !isActive else { mutedSounds += 1; return false }
    return NSSound(named: name)?.play() ?? false
  }

  /// Czy wśród ścieżek obrazów załadowanych do procesu jest pakiet testów albo framework testowy.
  static func detect(images: [String]) -> Bool {
    images.contains { p in
      p.contains(".xctest/")
        || p.hasSuffix("/Testing.framework/Versions/A/Testing")
        || p.hasSuffix("/XCTest.framework/Versions/A/XCTest")
    }
  }

  /// Ścieżki obrazów (plik wykonywalny, biblioteki, pakiety) załadowanych teraz do procesu.
  static func loadedImages() -> [String] {
    (0..<_dyld_image_count()).compactMap { i in _dyld_get_image_name(i).map { String(cString: $0) } }
  }

  /// Przed wysunięciem okna: w przebiegu testów okno zostaje przezroczyste (logika widzi je jako widoczne).
  static func conceal(_ window: NSWindow) {
    guard isActive else { return }
    window.alphaValue = 0
  }

  /// `NSApp.activate()` poza przebiegiem testów. Kooperatywna: w nieaktywnej aplikacji paska menu system ją ignoruje,
  /// więc służy tylko aplikacji już aktywnej (pasek menu po zmianie polityki).
  static func activateApp() {
    guard !isActive else { return }
    NSApp.activate()
  }

  /// Wymuszona aktywacja (`activate(ignoringOtherApps: true)`) poza przebiegiem testów; wyłącznie dla okna, które
  /// otworzył człowiek (`WindowRegistry`). Powód: kooperatywne `NSApp.activate()` w aplikacji paska menu nie aktywuje
  /// (FB23508310; Sparkle #2890/#2950 wrócił do tego API, „last tested on 26.5.1”; próba na macOS 26.5.1 z 10.12.2026:
  /// tylko to API dało aktywną aplikację i okno z klawiaturą w każdej próbie). Usunąć, gdy `NSApp.activate()` zacznie
  /// aktywować aplikację paska menu wywołaną z menu albo z terminala.
  static func forceActivateApp() {
    guard !isActive else { return }
    (NSApp as ForcedActivation).activateForced()
  }

  /// Drugi szczebel aktywacji (`activate(from:options:)` z aplikacji z przodu) poza przebiegiem testów; tylko po porażce
  /// wymuszonej aktywacji. Zachowanie bez `yieldActivation` po drugiej stronie jest nieudokumentowane, a z aplikacji
  /// pełnoekranowej przełącza pulpit. W testach i bez aplikacji z przodu false.
  @discardableResult
  static func activateFrom(_ app: NSRunningApplication?) -> Bool {
    guard !isActive, let app, app.processIdentifier != getpid() else { return false }
    return NSRunningApplication.current.activate(from: app, options: [])
  }

  /// Podskoczenie ikony w Docku poza przebiegiem testów.
  static func requestAttention(_ type: NSApplication.RequestUserAttentionType) {
    guard !isActive else { return }
    _ = NSApp.requestUserAttention(type)
  }

  /// Zmiana polityki aktywacji poza przebiegiem testów (w testach: `true` bez zmiany, nic w Docku).
  static func setActivationPolicy(_ p: NSApplication.ActivationPolicy) -> Bool {
    guard !isActive else { return true }
    return NSApp.setActivationPolicy(p)
  }
}

/// Wymuszona aktywacja w jednym miejscu: wywołanie przez protokół nie niesie ostrzeżenia o przestarzałym API, które
/// zapowiada SDK 27 (`activate(ignoringOtherApps:)`, deprecated od macOS 14, nadal działa na 26.5.1).
private protocol ForcedActivation { func activateForced() }

extension NSApplication: ForcedActivation {
  @available(macOS, deprecated: 14, message: "Tylko przez TestRun.forceActivateApp")
  fileprivate func activateForced() { activate(ignoringOtherApps: true) }
}

extension NSWindow {
  /// `orderFrontRegardless()` przez przełącznik przebiegu testów.
  func stageFrontRegardless() {
    TestRun.conceal(self)
    orderFrontRegardless()
  }

  /// `makeKeyAndOrderFront(nil)` przez przełącznik przebiegu testów.
  func stageKeyAndFront() {
    TestRun.conceal(self)
    makeKeyAndOrderFront(nil)
  }
}
