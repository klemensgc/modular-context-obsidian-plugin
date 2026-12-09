// Okna zwykłe aplikacji i polityka aktywacji (K0-09, D3 v2 §3.2; WP2-07). moduleONE jest aplikacją paska menu
// (`LSUIElement`, `.accessory`: bez ikony w Docku i bez menu na ekranie), a przy otwartym oknie zachowuje się jak
// zwykła aplikacja: ≥1 widoczne (albo zminimalizowane) okno zwykłe → `.regular` + aktywacja (Dock, menu główne,
// ⌘Tab), 0 → z powrotem `.accessory`. Liczą się wyłącznie okna zarejestrowane tutaj (tablica na Macu, Get started,
// przewodnik, Stan, Ustawienia, „O programie”, „Przenieś do Aplikacji”, Set Up, aktualizacja, zgłoszenie, zgody Glauki,
// galeria, okno warstw, Sejf); panel modułu, panele wcięcia, niewidoczny `KeyDrop`, uchwyty Pulpitu i okno offscreen
// DirectUSB nie są rejestrowane, więc się nie liczą. Każde pokazanie okna kończy się na ekranie głównym
// (`WindowPlacement`, K0-30), chyba że okno samo wybiera ekran (`place: false`). Tylko wątek główny.
//
// Jedna droga wysuwania zwykłego okna: `show` (okno rejestrowane) i `front` (okno spoza polityki, np. systemowy panel
// wyboru folderu). Kroki wybiera `WindowRaise.steps` (MOCore); przy nieaktywnej aplikacji i geście człowieka okno
// dostaje też `orderFrontRegardless` i jedno ponowienie `makeKeyAndOrderFront` po aktywacji. Gest rozpoznaje
// `noteInput` (zdarzenia wejścia i pozycje menu tej aplikacji) albo jawny zakres `raising(_:_:)` (start, ponowne
// otwarcie z Docka, klik w powiadomienie).
import Cocoa
import MOCore

/// Rodzaj okna zwykłego (jedno okno na rodzaj; ponowne `show` przywołuje istniejące).
enum WindowKind: String, CaseIterable {
  case board                // okno tablicy na Macu (WP2-08)
  case wizard               // „Get started” (HubWindow)
  case guide                // przewodnik i stary kreator (OnboardingWindow); osobno od „Get started”
  case status               // „Stan” (WP2-16)
  case settings             // Ustawienia (WP2-17)
  case about                // „O programie moduleONE” (MainMenu)
  case moveToApplications   // „Przenieś moduleONE do Aplikacji” (AppLocation, K0-02)
  case setup                // „Set Up This Mac” (WP-ENABLER etap 2)
  case update               // „Update modularOS” (AKTUALIZACJE)
  case report               // formularz zgłoszenia (ReportWindow)
  case glaukaPermissions    // zgody Glauki (GlaukaPermissionsSheet)
  case gallery              // galeria agentów (GalleryWindow)
  case desk                 // okno warstw Glauki (GlaukaDeskWindow)
  case vault                // Sejf (VaultWindow)
  case learnDelete          // „Delete everything…” bez okna Get started pod spodem
}

final class WindowRegistry {
  static let shared = WindowRegistry()

  private struct Entry {
    let kind: WindowKind
    weak var window: NSWindow?
    var observers: [NSObjectProtocol]
  }
  private var entries: [WindowKind: Entry] = [:]
  private var lastCount = -1

  /// Liczba okien zwykłych po każdej zmianie (StatusMenu odpytuje rzadziej, gdy tablica jest widoczna).
  var onChange: ((Int) -> Void)?

  /// Ostatnio ustawiona polityka (`true` = `.regular`); nil = jeszcze nic. W testach polityka procesu się nie zmienia,
  /// a to pole mówi, co rejestr chciał ustawić.
  private(set) var wantsRegular: Bool?

  private let isAppActive: () -> Bool
  private let uptime: () -> TimeInterval
  /// Czas ostatniego zdarzenia wejścia w tej aplikacji (sekundy od startu systemu); nil = jeszcze żadnego.
  private var lastInput: TimeInterval?
  /// Jawna przyczyna w zakresie `raising` (start, ponowne otwarcie, powiadomienie).
  private var explicitCause: WindowRaiseCause?
  /// Okno wysunięte nad cudze okna, które po aktywacji aplikacji jeszcze raz dostaje klawiaturę.
  private var pending: Pending?
  private struct Pending {
    weak var window: NSWindow?
    let at: TimeInterval
  }
  private var activationObserver: NSObjectProtocol?
  private var inputMonitor: Any?
  private var menuObserver: NSObjectProtocol?

  init(isAppActive: @escaping () -> Bool = { NSApp?.isActive ?? false },
       uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    self.isAppActive = isAppActive
    self.uptime = uptime
    activationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.didBecomeActive()
    }
  }

  // MARK: gest człowieka

  /// Nasłuch zdarzeń wejścia (klik, klawisz) i pozycji menu tej aplikacji: wysunięcie zaraz po nich jest gestem.
  /// Wołane raz przy starcie aplikacji (nie w testach).
  func watchInput() {
    guard inputMonitor == nil, !TestRun.isActive else { return }
    let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                       .otherMouseDown, .keyDown]
    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
      self?.noteInput(); return e
    }
    // Pozycja menu (pasek, menu główne, menu kontekstowe): menu śledzi mysz własną pętlą, więc liczy się wybór.
    menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.noteInput() }
  }

  /// Zdarzenie wejścia człowieka w tej aplikacji (teraz).
  func noteInput() { lastInput = uptime() }

  /// Wysunięcia w `body` mają jawną przyczynę (start aplikacji, ponowne otwarcie z Docka albo Findera, powiadomienie).
  func raising(_ cause: WindowRaiseCause, _ body: () -> Void) {
    let before = explicitCause
    explicitCause = cause
    defer { explicitCause = before }
    body()
  }

  /// Przyczyna wysunięcia w tej chwili.
  var currentCause: WindowRaiseCause {
    WindowRaise.cause(explicit: explicitCause, sinceInput: lastInput.map { uptime() - $0 })
  }

  // MARK: jedna droga wysuwania

  /// Rejestracja, ekran główny (okno spoza niego — np. pierwsze otwarcie albo zapamiętana ramka z modułu — idzie na
  /// środek `NSScreen.screens.first`; okno już na nim zostaje, więc zapamiętana pozycja działa; `place: false` = okno
  /// samo wybrało ekran), polityka `.regular`, aktywacja i okno na wierzch.
  func show(_ window: NSWindow, kind: WindowKind, place: Bool = true) {
    register(window, kind: kind)
    if place { WindowPlacement.ensureOnMain(window) }
    raise(window, registered: true)
    update()
  }

  /// Okno spoza polityki aktywacji (systemowy panel wyboru folderu) na wierzch tą samą drogą, bez rejestracji.
  func front(_ window: NSWindow) {
    raise(window, registered: false)
  }

  private func raise(_ window: NSWindow, registered: Bool) {
    let active = isAppActive()
    let steps = WindowRaise.steps(cause: currentCause, appActive: active, miniaturized: window.isMiniaturized,
                                  policyRegular: wantsRegular == true, registered: registered)
    for s in steps {
      switch s {
      case .regularPolicy: setPolicy(.regular)
      case .activate:
        TestRun.activateApp()
        // Po przejściu z `.accessory` pasek menu potrafi pojawić się dopiero przy kolejnej aktywacji.
        DispatchQueue.main.async { TestRun.activateApp() }
      case .deminiaturize: window.deminiaturize(nil)
      case .keyAndFront: window.stageKeyAndFront()
      case .frontRegardless: window.stageFrontRegardless()
      case .retryOnActivation: pending = Pending(window: window, at: uptime())
      }
    }
    if !steps.contains(.retryOnActivation), pending?.window === window { pending = nil }
  }

  /// Aktywacja przyszła po wysunięciu: oczekujące okno raz jeszcze dostaje klawiaturę.
  func didBecomeActive() {
    guard let p = pending else { return }
    pending = nil
    guard let w = p.window, WindowRaise.retry(elapsed: uptime() - p.at, visible: w.isVisible, miniaturized: w.isMiniaturized,
                            isKey: w.isKeyWindow) else { return }
    w.stageKeyAndFront()
  }

  /// Okno czeka na ponowienie po aktywacji (testy).
  var pendingWindow: NSWindow? { pending?.window }

  // MARK: rejestr i polityka

  /// Rejestracja bez pokazywania (okno, które samo się pokaże). Inne okno tego samego rodzaju zastępuje poprzednie.
  func register(_ window: NSWindow, kind: WindowKind) {
    if let e = entries[kind], e.window === window { return }
    unregister(kind)
    let nc = NotificationCenter.default
    var obs: [NSObjectProtocol] = []
    obs.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
      // `willClose` przychodzi, gdy okno jest jeszcze widoczne — liczenie po zamknięciu.
      DispatchQueue.main.async { self?.closed(kind, window) }
    })
    for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                 NSWindow.didChangeOcclusionStateNotification] {
      obs.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in self?.update() })
    }
    window.isReleasedWhenClosed = false
    entries[kind] = Entry(kind: kind, window: window, observers: obs)
  }

  func window(_ kind: WindowKind) -> NSWindow? { entries[kind]?.window }

  /// Okno jest na ekranie (nie zminimalizowane, nie schowane).
  func isVisible(_ kind: WindowKind) -> Bool { entries[kind]?.window?.isVisible == true }

  /// Okna zwykłe na ekranie albo w Docku (zminimalizowane).
  var openCount: Int {
    entries.values.filter { e in guard let w = e.window else { return false }; return w.isVisible || w.isMiniaturized }.count
  }

  /// Przelicza politykę aktywacji (też po `orderOut` okna z zewnątrz).
  func update() {
    entries = entries.filter { $0.value.window != nil }
    let n = openCount
    setPolicy(WindowRaise.regular(openWindows: n) ? .regular : .accessory)
    if n != lastCount {
      lastCount = n
      onChange?(n)
    }
  }

  private func closed(_ kind: WindowKind, _ window: NSWindow) {
    if let e = entries[kind], e.window === window { unregister(kind) }
    if pending?.window === window { pending = nil }
    update()
  }

  private func unregister(_ kind: WindowKind) {
    guard let e = entries.removeValue(forKey: kind) else { return }
    for o in e.observers { NotificationCenter.default.removeObserver(o) }
  }

  private func setPolicy(_ p: NSApplication.ActivationPolicy) {
    wantsRegular = p == .regular
    guard NSApp.activationPolicy() != p else { return }
    if !TestRun.setActivationPolicy(p) { log("lifecycle.window polityka \(p == .regular ? "regular" : "accessory") odrzucona") }
  }
}
