// Źródło klatek DirectUSB (D3 v2 §3.3, §3.7, §8.5; K0-29, K0-36; WP2-20). Dwie części:
//   · `OffscreenBoard` — tablica modułu w trybie `offscreen`: okno bez ramki 720 × 720 pt ustawione poza wszystkimi
//     ekranami (`orderFrontRegardless`), widok z tą samą konfiguracją co panel Compat (`BoardWebConfig.make(surface:
//     .module, …)`: `__mo` z `surface:"module"`, most dotyku, `WKWebsiteDataStore.default()`, mikrofon `.deny`,
//     nawigacja tylko w obrębie tablicy) + `WKPreferences.inactiveSchedulingPolicy = .none` (tylko tu, D3 §3.3 —
//     okno poza ekranami jest dla WebKit „nieaktywne”, HIPOTEZA H-D3-11 → HW-13), `pageZoom = 1` (render dokładnie
//     720 × 720). Jest `BoardHost`, więc dotyk HID (`Touch.board`, podmienia `DisplayCoordinator`) trafia do tej
//     strony przez `__dok` jak w Compat. Klawiatury nie ma (K0-29a: `{kb}` odrzuca most przy DirectUSB → „Popraw
//     na Macu”), okno nie staje się kluczowe, nie liczy się do `WindowRegistry` i nie rusza go `WindowPlacement`
//     (bez paska tytułu). Zmiana języka (`BoardWebConfig.language`) → nowe `__mo` i przeładowanie przy następnym
//     kroku pętli (`BoardWebConfig.setLanguage` przeładowuje tylko panel Compat i okno Maca).
//   · `WebSnapshotSource` — pętla klatek: rytm `FrameScheduler` (≤ 33 ms przy zmianie albo po dotyku, 1 FPS po 2 s
//     ciszy, identyczny skrót → bez wysyłki, jedna migawka w toku), migawka `WKWebView.takeSnapshot` → `JPEGEncoder`
//     (kolejka poza wątkiem głównym) → `sink` (`DisplayCoordinator` → `DirectUSBTransport.sendFrame`; jedna klatka
//     USB w locie + jedna najnowsza oczekująca robi transport, WP2-19). Blokada ekranu albo uśpienie ekranów →
//     jedna klatka „ambient” (czarna, bez treści sesji) i wstrzymanie wysyłki do odblokowania (D3 §3.7). Łącze bez
//     wysyłki (nie `authenticated`/`streaming`) → pętla stoi, widok zostaje (ponowne podłączenie bez przeładowania
//     strony). Pomiar HW-13 (`RenderStats`): co 60 s jedna linia `display.direct.render …` (same liczby).
// Tylko wątek główny (poza kodowaniem w `JPEGEncoder`).
import Cocoa
import MOCore
import WebKit

final class OffscreenBoard: NSObject, BoardHost, NativeBridgeTarget, WKNavigationDelegate, WKUIDelegate {
  let window: NSWindow
  let web: WKWebView
  /// Handler mostu `ekranik` tego widoku (powierzchnia `module`; trzymany mocno przez kontroler treści widoku).
  let bridge: NativeBridge
  /// Rozmiar okna w punktach (= panel w pikselach przy `pageZoom = 1`).
  let size: CGSize
  private(set) var language: String
  private var retry: Timer?
  private var screenObserver: NSObjectProtocol?
  private var closed = false

  init(size: CGSize) {
    self.size = size
    let bridge = NativeBridge(surface: .module)
    self.bridge = bridge
    let cfg = BoardWebConfig.make(surface: .module, bridge: bridge)
    cfg.preferences.inactiveSchedulingPolicy = .none  // tylko okno offscreen DirectUSB (D3 §3.3)
    window = NSWindow(contentRect: OffscreenBoard.offscreenFrame(size), styleMask: [.borderless], backing: .buffered, defer: false)
    web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: cfg)
    language = BoardWebConfig.language
    super.init()
    bridge.target = self
    window.isReleasedWhenClosed = false
    window.isOpaque = true
    window.backgroundColor = .black
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.isExcludedFromWindowsMenu = true
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    web.navigationDelegate = self
    web.uiDelegate = self
    web.pageZoom = 1
    window.contentView = web
    // Nowy monitor może objąć dotychczasowe położenie — okno zostaje poza wszystkimi ekranami.
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.place(on: .zero) }
    load()
    window.orderFrontRegardless()
  }

  /// Ramka rozmiaru `size` poza sumą wszystkich ekranów (lewy dolny róg z zapasem 16 000 pt).
  static func offscreenFrame(_ size: CGSize) -> NSRect {
    let all = NSScreen.screens.reduce(NSRect.zero) { $0.union($1.frame) }
    return NSRect(x: all.minX - size.width - 16_000, y: all.minY - size.height - 16_000, width: size.width, height: size.height)
  }

  /// Migawka całej tablicy (720 × 720 pt; bitmapa 720 albo 1440 px — normalizuje `FrameJPEG`).
  func snapshot(_ completion: @escaping (CGImage?) -> Void) {
    let c = WKSnapshotConfiguration()
    c.rect = CGRect(origin: .zero, size: size)
    c.snapshotWidth = NSNumber(value: Double(size.width))
    c.afterScreenUpdates = true
    web.takeSnapshot(with: c) { image, _ in
      completion(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
  }

  /// `__mo` z bieżącym językiem (zmiana w Ustawieniach, WP2-17) — przeładowanie tylko przy różnicy.
  func syncLanguage() {
    let l = BoardWebConfig.language
    guard !closed, l != language else { return }
    language = l
    BoardWebConfig.installScripts(web.configuration.userContentController, surface: .module)
    log("display.direct tablica offscreen: język \(l) — nowe __mo i przeładowanie")
    load()
  }

  /// Koniec widoku (powrót do Compat, zatrzymanie koordynatora): bez timerów, handlera i okna.
  func close() {
    guard !closed else { return }
    closed = true
    retry?.invalidate()
    retry = nil
    if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
    screenObserver = nil
    web.stopLoading()
    web.navigationDelegate = nil
    web.uiDelegate = nil
    web.configuration.userContentController.removeScriptMessageHandler(forName: NativeBridge.handlerName)
    window.orderOut(nil)
    window.contentView = nil
    window.close()
  }

  // MARK: BoardHost (Touch, ScrollAudit)

  var panelFrame: CGRect { CGRect(origin: .zero, size: size) }

  func js(_ source: String) { web.evaluateJavaScript(source, completionHandler: nil) }

  /// Powierzchnia offscreen ma stałe miejsce: ramka wejściowa bez znaczenia, okno wraca poza ekrany.
  func place(on frame: CGRect) {
    guard !closed else { return }
    let f = OffscreenBoard.offscreenFrame(size)
    if window.frame != f { window.setFrame(f, display: false) }
    window.orderFrontRegardless()
  }

  func hide() { window.orderOut(nil) }

  // MARK: NativeBridgeTarget

  /// Przy DirectUSB most odrzuca `{kb}` (K0-29a); tu tylko obrona w głąb.
  func bridgeKeyboard(_ on: Bool) {
    log("display.direct tablica offscreen: {kb} pominięte — moduł bez klawiatury przy DirectUSB")
  }

  // MARK: ładowanie i nawigacja (jak panel Compat, Board/ModuleBoard.swift)

  func load() {
    guard !closed else { return }
    web.load(URLRequest(url: AppConfig.pageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
  }

  private func scheduleRetry() {
    retry?.invalidate()
    retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.load() }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    log("display.direct tablica offscreen: strona załadowana (\(Int(size.width))×\(Int(size.height)) pt, zoom \(web.pageZoom))")
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    log("display.direct tablica offscreen: błąd strony (\((error as NSError).code)) — ponawiam za 3 s")
    scheduleRetry()
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    log("display.direct tablica offscreen: brak tablicy (\((error as NSError).code)) — ponawiam za 3 s")
    scheduleRetry()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    log("display.direct tablica offscreen: proces strony padł — przeładowuję")
    load()
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    BoardWebConfig.decide(action, decisionHandler: decisionHandler)
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? {
    BoardWebConfig.openExternally(action)
  }

  // Mikrofon WKWebView: zawsze odmowa (K0-22a; głos natywnie przez `__moVoice`).
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }
}

final class WebSnapshotSource {
  let profile: DeviceProfile
  let board: OffscreenBoard
  /// Klatka do transportu (wątek główny).
  private let sink: (EncodedFrame) -> Void
  private let encoder: JPEGEncoder
  private var scheduler: FrameScheduler
  private var timer: DispatchWorkItem?
  private var kickPending = false
  /// Pokolenie migawek: `suspend`/`tearDown` unieważniają wyniki w toku.
  private var generation = 0
  private var tornDown = false
  private var lastState: DisplayLinkState?
  private var screenLocked = false
  private var screensAsleep = false
  private var workspaceObservers: [NSObjectProtocol] = []
  private var distributedObservers: [NSObjectProtocol] = []
  // Pomiar HW-13.
  private var stats = RenderStats()
  private var statsSince = Touch.now()
  private var cpuSince = WebSnapshotSource.cpuMs()
  private var ambientSent = 0
  private var lastFailure: String?
  static let statsEveryMs = 60_000.0

  init(profile: DeviceProfile = .moduleONE, sink: @escaping (EncodedFrame) -> Void) {
    self.profile = profile
    self.sink = sink
    encoder = JPEGEncoder(profile: profile)
    scheduler = FrameScheduler(config: FrameScheduler.Config(fps: profile.fps))
    board = OffscreenBoard(size: CGSize(width: profile.panelPixels.width, height: profile.panelPixels.height))
    screenLocked = WebSnapshotSource.sessionLocked()
    observeScreen()
    scheduler.setLocked(screenLocked, now: Touch.now())
    log("display.direct źródło klatek: okno offscreen \(profile.panelPixels.width)×\(profile.panelPixels.height), "
        + "rytm \(profile.fps)/1 FPS, blokada ekranu: \(screenLocked ? "tak" : "nie")")
  }

  // MARK: wejścia (DisplayCoordinator)

  /// Status właściciela DirectUSB: klatki tylko przy powierzchni `.offscreen` w `authenticated`/`streaming` (w odzysku
  /// transport sam wyśle ostatnią klatkę po nowej sesji); każde wejście w `authenticated` = pierwsza klatka sesji.
  func update(_ s: DisplayTransportStatus) {
    guard !tornDown else { return }
    var offscreen = false
    if case .offscreen = s.surface { offscreen = true }
    let up = offscreen && (s.state == .authenticated || s.state == .streaming)
    let entered = s.state == .authenticated && lastState != .authenticated
    lastState = s.state
    if up != scheduler.linkUp { flushStats(force: true) }  // okno pomiaru bez przerw w wysyłce
    if up { board.place(on: .zero) }
    scheduler.setLink(up: up)
    if up && entered { scheduler.linkReady() }
    kick()
  }

  /// Przed zamknięciem transportu (K0-35c): żadnej nowej klatki, wyniki w toku odrzucone; widok zostaje.
  func suspend() {
    guard !tornDown else { return }
    generation += 1
    scheduler.captureFailed()
    scheduler.setLink(up: false)
    lastState = nil
    cancelTimer()
    flushStats(force: true)
  }

  /// Koniec toru (powrót do Compat, zatrzymanie koordynatora).
  func tearDown() {
    guard !tornDown else { return }
    suspend()
    tornDown = true
    workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    workspaceObservers = []
    distributedObservers = []
    board.close()
    log("display.direct źródło klatek: koniec (klatki ambient: \(ambientSent))")
  }

  // MARK: pętla

  private func kick() {
    guard !kickPending, !tornDown else { return }
    kickPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.kickPending = false
      self.step()
    }
  }

  private func cancelTimer() {
    timer?.cancel()
    timer = nil
  }

  private func step() {
    cancelTimer()
    guard !tornDown else { return }
    let now = Touch.now()
    scheduler.touch(at: Touch.lastAt)
    board.syncLanguage()
    switch scheduler.next(now: now) {
    case .capture:
      capture()
    case .ambient:
      sendAmbient()
      kick()
    case let .wait(ms):
      let item = DispatchWorkItem { [weak self] in self?.step() }
      timer = item
      DispatchQueue.main.asyncAfter(deadline: .now() + .microseconds(Int(ms * 1000)), execute: item)
    case .stopped:
      break
    }
    flushStats(force: false)
  }

  private func capture() {
    let gen = generation
    let t0 = Touch.now()
    board.snapshot { [weak self] image in
      guard let self, gen == self.generation, !self.tornDown else { return }
      let snapMs = Touch.now() - t0
      guard let image else { return self.failed("snapshot") }
      self.encoder.encode(image) { [weak self] result in
        guard let self, gen == self.generation, !self.tornDown else { return }
        switch result {
        case let .success(out):
          self.stats.record(snapshotMs: snapMs, encodeMs: out.encodeMs)
          let decision = self.scheduler.captured(out.digest, now: Touch.now())
          self.stats.record(decision)
          if decision.send { self.sink(out.frame) }
          self.kick()
        case let .failure(f):
          self.failed("jpeg:\(f)")
        }
      }
    }
  }

  private func failed(_ what: String) {
    scheduler.captureFailed()
    stats.recordFailure()
    if lastFailure != what {
      lastFailure = what
      log("display.direct źródło klatek: klatka nieudana (\(what)) — następna w zwykłym rytmie")
    }
    kick()
  }

  private func sendAmbient() {
    guard let f = encoder.ambient else {
      log("display.direct źródło klatek: brak klatki ambient (koder)")
      return
    }
    ambientSent += 1
    log("display.direct ekran zablokowany albo uśpiony — klatka ambient, wysyłka wstrzymana do odblokowania")
    sink(f)
  }

  // MARK: blokada i uśpienie ekranów (D3 §3.7)

  private func observeScreen() {
    let ws = NSWorkspace.shared.notificationCenter
    workspaceObservers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) {
      [weak self] _ in self?.setScreen(asleep: true)
    })
    workspaceObservers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
      [weak self] _ in self?.setScreen(asleep: false)
    })
    let dc = DistributedNotificationCenter.default()
    distributedObservers.append(dc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) {
      [weak self] _ in self?.setScreen(locked: true)
    })
    distributedObservers.append(dc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) {
      [weak self] _ in self?.setScreen(locked: false)
    })
  }

  private func setScreen(locked: Bool? = nil, asleep: Bool? = nil) {
    if let locked { screenLocked = locked }
    if let asleep { screensAsleep = asleep }
    let paused = screenLocked || screensAsleep
    if paused != scheduler.locked {
      flushStats(force: true)
      if !paused { log("display.direct ekran odblokowany — klatki wracają") }
      scheduler.setLocked(paused, now: Touch.now())
    }
    kick()
  }

  /// Ekran zablokowany przy starcie (`CGSSessionScreenIsLocked`, jak `ViewerLease`).
  private static func sessionLocked() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
  }

  // MARK: pomiar HW-13

  /// Czas CPU procesu moduleONE (użytkownik + system) w ms. Procesy WebKit (WebContent, GPU) liczy się osobno (HW-13).
  static func cpuMs() -> Double {
    var u = rusage()
    guard getrusage(RUSAGE_SELF, &u) == 0 else { return 0 }
    func ms(_ t: timeval) -> Double { Double(t.tv_sec) * 1000 + Double(t.tv_usec) / 1000 }
    return ms(u.ru_utime) + ms(u.ru_stime)
  }

  /// Co `statsEveryMs` i przy każdej zmianie wysyłki (łącze, blokada) — okno pomiaru nie miesza 30 FPS, 1 FPS i pauzy.
  private func flushStats(force: Bool) {
    let now = Touch.now()
    let wall = now - statsSince
    guard force || wall >= WebSnapshotSource.statsEveryMs else { return }
    if stats.captures > 0 {
      let cpu = WebSnapshotSource.cpuMs() - cpuSince
      log("display.direct.render \(String(format: "%.0f", wall / 1000)) s: " + stats.summary(wallMs: wall, cpuMs: cpu))
    }
    restartStats(now)
  }

  private func restartStats(_ now: Double) {
    stats.reset()
    statsSince = now
    cpuSince = WebSnapshotSource.cpuMs()
  }
}
