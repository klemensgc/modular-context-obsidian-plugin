// Okna zwykłe aplikacji i polityka aktywacji (K0-09, D3 v2 §3.2; WP2-07). moduleONE jest aplikacją paska menu
// (`LSUIElement`, `.accessory`: bez ikony w Docku i bez menu na ekranie), a przy otwartym oknie zachowuje się jak
// zwykła aplikacja: ≥1 widoczne (albo zminimalizowane) okno zwykłe → `.regular` + aktywacja (Dock, menu główne,
// ⌘Tab), 0 → z powrotem `.accessory`. Liczą się wyłącznie okna zarejestrowane tutaj (tablica na Macu, Get started,
// przewodnik, Stan, Ustawienia, „O programie”, „Przenieś do Aplikacji”, Set Up, aktualizacja, zgłoszenie, zgody Glauki,
// galeria, okno warstw, Sejf); panel modułu, panele wcięcia, niewidoczny `KeyDrop`, uchwyty Pulpitu i okno offscreen
// DirectUSB nie są rejestrowane, więc się nie liczą. Każde pokazanie okna kończy się na ekranie głównym
// (`WindowPlacement`, K0-30), chyba że okno samo wybiera ekran (`place: false`). Tylko wątek główny.
//
// Jedna droga wysuwania zwykłego okna: `show` (okno rejestrowane), `front` (okno spoza polityki, np. systemowy panel
// wyboru folderu), `sheet` (arkusz: najpierw rodzic na wierzch) i `modal` (alert i panel `runModal`, przez
// `App/Modals.swift`). Kroki wybiera `WindowRaise` (MOCore): okno od człowieka w nieaktywnej aplikacji dostaje
// wymuszoną aktywację, bieżący pulpit, `orderFrontRegardless` i ponowienie `makeKeyAndOrderFront` po aktywacji; okno
// bez człowieka nie prosi o aktywację (widoczne bez klawiatury, podskoczenie w Docku). Po 0,5 s kontrola z drabiną
// awaryjną i jedna linia `lifecycle.window raise …` w dzienniku. Przyczynę daje jawny zamiar (`raising`, niesiony przez
// drogi asynchroniczne: `intent()` / `carrying`) albo ostatnie wejście w aplikacji (`noteInput`: monitor zdarzeń,
// `willSendAction` menu) i wiek bieżącego zdarzenia, w ciągu 2 s.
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

  /// Aktywacje i podskoczenie w Docku (domyślnie przez `TestRun`; testy rejestru liczą wywołania).
  struct Actions {
    var force: () -> Void = { TestRun.forceActivateApp() }
    var activate: () -> Void = { TestRun.activateApp() }
    /// Drugi szczebel drabiny: aktywacja „od” aplikacji z przodu, potem kooperatywna prośba.
    var reactivate: () -> Void = {
      TestRun.activateFrom(NSWorkspace.shared.frontmostApplication)
      TestRun.activateApp()
    }
    var attention: () -> Void = { TestRun.requestAttention(.informationalRequest) }
  }

  private let isAppActive: () -> Bool
  private let uptime: () -> TimeInterval
  private let eventAge: () -> TimeInterval?
  private let frontmost: () -> WindowRaiseLog.Front
  private let hasKeyWindow: () -> Bool
  private let schedule: (TimeInterval, @escaping () -> Void) -> Void
  private let sink: (String) -> Void
  private let actions: Actions
  /// Ostatnie wejście człowieka w tej aplikacji (monitor zdarzeń, `willSendAction` menu); nil = jeszcze żadnego.
  private var lastInput: WindowRaiseIntent?
  /// Jawny zamiar w zakresie `raising` (start, ponowne otwarcie, powiadomienie, skrót, polecenie z terminala, tło).
  private var explicitIntent: WindowRaiseIntent?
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
       uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
       eventAge: @escaping () -> TimeInterval? = WindowRegistry.currentEventAge,
       frontmost: @escaping () -> WindowRaiseLog.Front = WindowRegistry.frontApp,
       hasKeyWindow: @escaping () -> Bool = { NSApp?.keyWindow != nil },
       schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = WindowRegistry.timer,
       sink: @escaping (String) -> Void = { log($0) },
       actions: Actions = Actions()) {
    self.isAppActive = isAppActive
    self.uptime = uptime
    self.eventAge = eventAge
    self.frontmost = frontmost
    self.hasKeyWindow = hasKeyWindow
    self.schedule = schedule
    self.sink = sink
    self.actions = actions
    activationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.didBecomeActive()
    }
  }

  /// Stoper na pętli głównej w trybie `.common` (działa też w pętli `runModal` i śledzenia menu). Nie kolejka główna:
  /// alert wołany z bloku `DispatchQueue.main` blokuje kolejne bloki tej kolejki (zob. `Relaunch`), więc kontrola przez
  /// nią nigdy by nie przyszła. W przebiegu testów wspólny rejestr niczego nie odkłada (okna testów nie wychodzą
  /// na wierzch po czasie, w cudzym teście).
  static func timer(_ delay: TimeInterval, _ body: @escaping () -> Void) {
    guard !TestRun.isActive else { return }
    let t = Timer(timeInterval: max(delay, 0), repeats: false) { _ in body() }
    RunLoop.main.add(t, forMode: .common)
  }

  /// Wiek bieżącego zdarzenia myszy albo klawisza (`NSApp.currentEvent`); nil = brak albo inne zdarzenie. Akcja pozycji
  /// menu dostaje tu puszczenie myszy z pętli śledzenia menu, którego lokalny monitor nie widzi.
  static func currentEventAge() -> TimeInterval? {
    guard let e = NSApp?.currentEvent else { return nil }
    switch e.type {
    case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .keyDown:
      return ProcessInfo.processInfo.systemUptime - e.timestamp
    default: return nil
    }
  }

  /// Aplikacja z przodu do logu: ta, inna, żadna (bez identyfikatora cudzej aplikacji).
  static func frontApp() -> WindowRaiseLog.Front {
    guard let f = NSWorkspace.shared.frontmostApplication else { return .none }
    return f.processIdentifier == getpid() ? .own : .other
  }

  // MARK: gest człowieka

  /// Nasłuch zdarzeń wejścia (klik, klawisz) i pozycji menu tej aplikacji: wysunięcie zaraz po nich jest gestem.
  /// Wołane raz przy starcie aplikacji (nie w testach).
  func watchInput() {
    guard inputMonitor == nil, !TestRun.isActive else { return }
    let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                       .otherMouseDown, .keyDown]
    inputMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
      self?.noteInput(e.type == .keyDown ? .key : .click); return e
    }
    // Pozycja menu (pasek, menu główne, menu kontekstowe): menu śledzi mysz własną pętlą, której monitor nie widzi,
    // więc liczy się wybór. `willSend` przychodzi PRZED akcją pozycji (`didSend` dopiero po niej, czyli po wysunięciu).
    menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.willSendActionNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.noteInput(.menu) }
  }

  /// Zdarzenie wejścia człowieka w tej aplikacji (teraz).
  func noteInput(_ source: WindowRaiseSource = .click) {
    lastInput = WindowRaiseIntent(cause: .gesture, source: source, at: uptime())
  }

  /// Zamiar z tej chwili: jawny (`cause`) albo rozstrzygnięty z zakresu i ostatniego wejścia. Do przechwycenia przed
  /// drogą asynchroniczną i podania do `raising(_:_:)` przy wysunięciu.
  func intent(_ cause: WindowRaiseCause? = nil, source: WindowRaiseSource? = nil) -> WindowRaiseIntent {
    let now = uptime()
    if let cause { return WindowRaiseIntent(cause: cause, source: source ?? .unknown, at: now) }
    if let e = explicitIntent { return e }
    let r = resolve()
    return WindowRaiseIntent(cause: r.cause, source: source ?? r.source, at: now)
  }

  /// Wysunięcia w `body` mają jawny zamiar (przechwycony wcześniej, niesiony przez drogę asynchroniczną).
  func raising(_ intent: WindowRaiseIntent, _ body: () -> Void) {
    let before = explicitIntent
    explicitIntent = intent
    defer { explicitIntent = before }
    body()
  }

  /// Wysunięcia w `body` mają jawną przyczynę (start, ponowne otwarcie, powiadomienie, skrót, polecenie, tło).
  func raising(_ cause: WindowRaiseCause, source: WindowRaiseSource = .unknown, _ body: () -> Void) {
    raising(WindowRaiseIntent(cause: cause, source: source, at: uptime()), body)
  }

  /// `body` wywołane później (odpowiedź usługi, `busySnapshot`) w zakresie zamiaru człowieka z tej chwili. Bez
  /// człowieka teraz nie niesie nic: o przyczynie zdecyduje chwila wywołania. Tylko wątek główny.
  func carrying<T>(_ body: @escaping (T) -> Void) -> (T) -> Void {
    let i = intent()
    guard i.cause.human else { return body }
    return { [weak self] v in
      guard let self else { return body(v) }
      self.raising(i) { body(v) }
    }
  }

  /// Przyczyna wysunięcia w tej chwili.
  var currentCause: WindowRaiseCause { resolve().cause }

  private func resolve() -> WindowRaiseResolution {
    WindowRaise.cause(explicit: explicitIntent, now: uptime(), lastInput: lastInput, eventAge: eventAge())
  }

  // MARK: jedna droga wysuwania

  /// Rejestracja, ekran główny (okno spoza niego — np. pierwsze otwarcie albo zapamiętana ramka z modułu — idzie na
  /// środek `NSScreen.screens.first`; okno już na nim zostaje, więc zapamiętana pozycja działa; `place: false` = okno
  /// samo wybrało ekran), polityka `.regular`, aktywacja i okno na wierzch.
  func show(_ window: NSWindow, kind: WindowKind, place: Bool = true) {
    register(window, kind: kind)
    if place { WindowPlacement.ensureOnMain(window) }
    raise(window, registered: true, what: kind.rawValue)
    update()
  }

  /// Okno spoza polityki aktywacji (systemowy panel wyboru folderu) na wierzch tą samą drogą, bez rejestracji.
  func front(_ window: NSWindow) {
    raise(window, registered: isRegistered(window), what: kindOf(window)?.rawValue ?? "panel")
  }

  /// Arkusz na oknie `host`: najpierw okno-rodzic na wierzch (arkusz przy oknie schowanym pod cudzym oknem jest
  /// niewidoczny, a rodzic zablokowany), potem `begin` (arkusz), kontrola liczy klawiaturę arkusza.
  func sheet(on host: NSWindow, what: String, _ begin: () -> Void) {
    raise(host, registered: isRegistered(host), what: what)
    begin()
  }

  /// Alert albo panel modalny (`runModal` w `run`): kroki `WindowRaise.modalSteps` przed pętlą modalną,
  /// `orderFrontRegardless` i kontrola w jej pierwszych obrotach (stoper w trybie `.common`), po wyjściu przeliczona
  /// polityka. Na czas `run` zakres jawnego zamiaru jest pusty: wywołania zwrotne w zagnieżdżonej pętli nie dziedziczą
  /// przyczyny człowieka.
  func modal<T>(_ window: NSWindow, what: String, _ run: () -> T) -> T {
    let r = resolve()
    let active = isAppActive()
    let steps = WindowRaise.modalSteps(cause: r.cause, appActive: active, policyRegular: wantsRegular == true)
    var entry = WindowRaiseLog.Entry(what: what, resolution: r, steps: steps, activeBefore: active, frontBefore: frontmost())
    let start = uptime()
    var addedSpace = false
    for s in steps {
      switch s {
      case .regularPolicy: setPolicy(.regular)
      case .forceActivate: forceActivate(window, keyAndFront: false)
      case .toActiveSpace: addedSpace = toActiveSpace(window)
      case .frontRegardless: schedule(0) { [weak window] in window?.stageFrontRegardless() }
      case .attention: actions.attention()
      case .activate, .deminiaturize, .keyAndFront, .retryOnActivation: break
      }
    }
    verify(window, entry: &entry, start: start, attempt: 0, addedSpace: addedSpace)
    let saved = explicitIntent
    explicitIntent = nil
    defer {
      explicitIntent = saved
      update()
    }
    return run()
  }

  private func raise(_ window: NSWindow, registered: Bool, what: String) {
    let r = resolve()
    let active = isAppActive()
    let steps = WindowRaise.steps(cause: r.cause, appActive: active, miniaturized: window.isMiniaturized,
                                  policyRegular: wantsRegular == true, registered: registered)
    var entry = WindowRaiseLog.Entry(what: what, resolution: r, steps: steps, activeBefore: active, frontBefore: frontmost())
    let start = uptime()
    var addedSpace = false
    for s in steps {
      switch s {
      case .regularPolicy: setPolicy(.regular)
      case .forceActivate: forceActivate(window, keyAndFront: true)
      case .activate:
        actions.activate()
        // Po przejściu z `.accessory` pasek menu potrafi pojawić się dopiero przy kolejnej aktywacji.
        schedule(0) { [actions] in actions.activate() }
      case .deminiaturize: window.deminiaturize(nil)
      case .toActiveSpace: addedSpace = toActiveSpace(window)
      case .keyAndFront: window.stageKeyAndFront()
      case .frontRegardless: window.stageFrontRegardless()
      case .retryOnActivation: pending = Pending(window: window, at: uptime())
      case .attention: actions.attention()
      }
    }
    if !steps.contains(.retryOnActivation), pending?.window === window { pending = nil }
    verify(window, entry: &entry, start: start, attempt: 0, addedSpace: addedSpace)
  }

  /// Wymuszona aktywacja teraz i drugi raz w następnym obrocie pętli, jeśli aplikacja nadal nieaktywna (wywołanie
  /// w trakcie śledzenia menu bywa gubione, Sparkle #2889).
  private func forceActivate(_ window: NSWindow, keyAndFront: Bool) {
    actions.force()
    schedule(0) { [weak self, weak window] in
      guard let self, !self.isAppActive() else { return }
      self.actions.force()
      if keyAndFront { window?.stageKeyAndFront() }
    }
  }

  /// `.moveToActiveSpace` na czas wysunięcia (zdejmowane przy końcu kontroli). true = dodane tutaj. Okno widoczne na
  /// wszystkich pulpitach go nie dostaje (te dwie cechy wykluczają się w AppKit).
  private func toActiveSpace(_ window: NSWindow) -> Bool {
    let b = window.collectionBehavior
    guard !b.contains(.moveToActiveSpace), !b.contains(.canJoinAllSpaces) else { return false }
    window.collectionBehavior.insert(.moveToActiveSpace)
    return true
  }

  /// Kontrola po `verifyDelay`: stan okna i aplikacji, szczebel drabiny (`WindowRaise.followUp`), a na końcu jedna
  /// linia dziennika ze stanem przed i po.
  private func verify(_ window: NSWindow, entry: inout WindowRaiseLog.Entry, start: TimeInterval, attempt: Int,
                      addedSpace: Bool) {
    let e = entry
    schedule(WindowRaise.verifyDelay) { [weak self, weak window] in
      guard let self else { return }
      self.check(window, entry: e, start: start, attempt: attempt, addedSpace: addedSpace)
    }
  }

  private func check(_ window: NSWindow?, entry: WindowRaiseLog.Entry, start: TimeInterval, attempt: Int,
                     addedSpace: Bool) {
    var e = entry
    let visible = window?.isVisible == true
    let active = isAppActive()
    let isKey = window.map { $0.isKeyWindow || $0.attachedSheet?.isKeyWindow == true } ?? false
    let step = WindowRaise.followUp(cause: e.resolution.cause, attempt: attempt, visible: visible, appActive: active,
                                    isKey: isKey, appHasKeyWindow: hasKeyWindow())
    if step != .none { e.followUps.append(step) }
    switch step {
    case .reactivate:
      actions.reactivate()
      window?.stageKeyAndFront()
      window?.stageFrontRegardless()
      schedule(WindowRaise.verifyDelay) { [weak self, weak window] in
        self?.check(window, entry: e, start: start, attempt: attempt + 1, addedSpace: addedSpace)
      }
      return
    case .rekey: window?.stageKeyAndFront()
    case .attention: actions.attention()
    case .none: break
    }
    if addedSpace { window?.collectionBehavior.remove(.moveToActiveSpace) }
    e.visible = window?.isVisible == true
    e.activeAfter = isAppActive()
    e.keyAfter = window.map { $0.isKeyWindow || $0.attachedSheet?.isKeyWindow == true } ?? false
    e.onSpace = window?.isOnActiveSpace == true
    e.ms = Int(((uptime() - start) * 1000).rounded())
    sink(WindowRaiseLog.line(e))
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

  private func isRegistered(_ window: NSWindow) -> Bool { kindOf(window) != nil }
  private func kindOf(_ window: NSWindow) -> WindowKind? { entries.first { $0.value.window === window }?.key }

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
