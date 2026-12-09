// Okno tablicy na Macu (D3 v2 §3.3, §3.5, §3.8; D1 v2 D1-25, D1-26, D1-36; K0-29, K0-30, K0-31; WP2-08 → WP2-24;
// kolejka Board/*: … → 08 → 24). Zawsze dostępne (menu Okno → Tablica ⌘1, menu statusu, ponowne otwarcie aplikacji),
// tworzone leniwie i zwalniane po zamknięciu. `NSWindow` z paskiem tytułu, treść kwadratowa (`contentAspectRatio` 1:1),
// najmniej 480 × 480 pt, domyślnie 720 × 720 pt, ramka zapamiętywana (`board`), pierwsze otwarcie na ekranie głównym
// (`WindowRegistry.show` → `WindowPlacement`). Skala: `pageZoom = contentWidth / 720` w `windowDidResize` i przy
// pierwszym pokazaniu (logika i test 480/960 pt: `MOCore/Bridge/BoardSurface.swift`); treść, która przestała być
// kwadratem (dopasowanie do mniejszego ekranu, zapamiętana ramka), wraca do kwadratu, żeby strona nie była ucięta.
// Widok z konfiguracją wspólną z modułem (`BoardWebConfig`: `__mo` z `surface:"window"` i polami D1, mikrofon `.deny`,
// nawigacja tylko w tablicy) — strona przy `window` zdejmuje `cursor:none`/`user-select:none`/`touch-action:none`
// (WP1-F1), wejście to mysz i klawiatura Maca. Lease widza (`ready` = widoczność) prowadzi `ViewerLease`.
// `window.board.wasOpen` (UserDefaults): okno otwarte przy wyjściu z aplikacji wraca przy starcie (AppDelegate krok 11);
// zamknięcie przez użytkownika je kasuje.
// D1 (WP2-24): gest okna = lokalny monitor `NSEvent` (`leftMouseDown`, `keyDown` w tym oknie) → `BoardBridge`
// (D1-25); wywołania strony po przekazaniu z modułu i z menu paska stanu — `window.__moOpenTask({voice, draft?})`
// (D1-26, D1-36) i `window.__moOpenRoutine({kind, id})` (D2 §8.8) — czekają na załadowanie strony i na funkcję
// strony (ponowienie co 250 ms, najwyżej 5 s), tekst szkicu tylko w pamięci; `__moCaps` po każdym załadowaniu.
// Tylko wątek główny.
import Cocoa
import MOCore
import WebKit

final class MacBoardWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
  /// Otwarte okno (nil = zamknięte albo jeszcze nie tworzone).
  static private(set) var current: MacBoardWindow?

  static let wasOpenKey = "window.board.wasOpen"
  static let autosaveName = "board"

  /// Okno było otwarte przy poprzednim wyjściu (krok 11 startu).
  static var wasOpen: Bool {
    get { UserDefaults.standard.bool(forKey: wasOpenKey) }
    set { UserDefaults.standard.set(newValue, forKey: wasOpenKey) }
  }

  /// Pokaż okno tablicy (utwórz przy pierwszym użyciu), na ekranie głównym, z aplikacją na wierzchu.
  static func show() {
    let w = current ?? MacBoardWindow()
    if current == nil {
      current = w
      log("okno tablicy: otwarte \(Int(w.contentSize.width))×\(Int(w.contentSize.height)) pt")
    }
    WindowRegistry.shared.show(w.window, kind: .board)
    w.fitSquareAndZoom()
    wasOpen = true
    ViewerLease.shared.update()
  }

  /// Zamyka okno tablicy, jeśli jest otwarte (UX1 P2: wyjście z trybu z tablicą testową).
  static func closeIfOpen() {
    current?.window.close()
  }

  /// „Nowe zadanie…” / „Nowe zadanie głosem” (menu paska stanu, D3 §3.2, D1-26): okno tablicy i
  /// `__moOpenTask({voice})`; kliknięcie w menu jest gestem w oknie Maca (D1-25) — powtórzonym tuż przed wywołaniem,
  /// bo pierwsze otwarcie okna ładuje stronę dłużej niż okno gestu.
  static func openTask(voice: Bool) {
    BoardBridge.shared.recordWindowGesture()
    show()
    current?.deliver(HostScript.call(.moOpenTask, ["voice": voice]), to: .moOpenTask, gesture: true)
  }

  let window: NSWindow
  let web: WKWebView
  private let bridge = NativeBridge(surface: .window)
  private var retry: Timer?
  private var adjusting = false
  private var gestureMonitor: Any?
  /// Strona tablicy załadowana (`didFinish` po ostatnim starcie nawigacji).
  private var pageReady = false
  /// Strona była już raz załadowana — kolejne ładowanie gubi jej stan (nagranie, szkic).
  private var loadedOnce = false
  /// Wywołania strony czekające na załadowanie i na funkcję strony (kolejność zachowana).
  private var pending: [(script: String, function: HostFunction, gesture: Bool)] = []
  private var delivering = false

  /// Ponowienia czekania na funkcję strony (co 250 ms → najwyżej 5 s po załadowaniu).
  static let deliverAttempts = 20

  private override init() {
    let side = BoardWindowGeometry.defaultSide
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: side, height: side),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let cfg = BoardWebConfig.make(surface: .window, bridge: bridge)
    web = WKWebView(frame: NSRect(x: 0, y: 0, width: side, height: side), configuration: cfg)
    super.init()
    window.title = L10n.t("menu.board", "Board")
    window.isReleasedWhenClosed = false
    window.tabbingMode = .disallowed
    window.collectionBehavior = [.fullScreenNone]       // pełny ekran rozciągnąłby kwadrat; zielony przycisk = powiększ
    window.contentAspectRatio = NSSize(width: 1, height: 1)
    window.contentMinSize = NSSize(width: BoardWindowGeometry.minSide, height: BoardWindowGeometry.minSide)
    window.backgroundColor = .black
    web.autoresizingMask = [.width, .height]
    web.navigationDelegate = self
    web.uiDelegate = self
    window.contentView = web
    window.delegate = self
    window.center()
    if window.setFrameAutosaveName(MacBoardWindow.autosaveName) { _ = window.setFrameUsingName(MacBoardWindow.autosaveName) }
    fitSquareAndZoom()
    gestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] e in
      if let self, e.window === self.window { BoardBridge.shared.recordWindowGesture() }
      return e
    }
    load()
  }

  // MARK: wywołania strony (D1-26, D1-36, D2 §8.8)

  /// Wywołanie funkcji strony `function` (`__moOpenTask`, `__moOpenRoutine`), gdy strona jest załadowana i ma tę funkcję;
  /// do tego czasu w kolejce. `gesture` — gest okna odnowiony tuż przed wywołaniem (pozycja menu paska stanu).
  func deliver(_ script: String?, to function: HostFunction, gesture: Bool = false) {
    guard let script else { return }
    pending.append((script, function, gesture))
    flushPending()
  }

  private func flushPending(attempt: Int = 0) {
    guard pageReady, !delivering, let next = pending.first else { return }
    delivering = true
    web.evaluateJavaScript("typeof window.\(next.function.rawValue) === 'function'") { [weak self] r, _ in
      guard let self else { return }
      self.delivering = false
      guard self.pageReady, let head = self.pending.first, head.script == next.script else { return self.flushPending() }
      if (r as? Bool) == true {
        self.pending.removeFirst()
        if head.gesture { BoardBridge.shared.recordWindowGesture() }
        self.web.evaluateJavaScript(head.script, completionHandler: nil)
        self.flushPending()
      } else if attempt + 1 < MacBoardWindow.deliverAttempts {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.flushPending(attempt: attempt + 1) }
      } else {
        self.pending.removeFirst()
        log("okno tablicy: strona bez \(head.function.rawValue) — wywołanie pominięte")
        self.flushPending()
      }
    }
  }

  var contentSize: CGSize { window.contentRect(forFrameRect: window.frame).size }

  // MARK: skala (K0-29)

  /// Treść do kwadratu ≥ 480 pt, potem `pageZoom = contentWidth / 720`.
  func fitSquareAndZoom() {
    if !adjusting, let sq = BoardWindowGeometry.squared(contentSize) {
      adjusting = true
      window.setContentSize(sq)
      adjusting = false
    }
    let z = BoardWindowGeometry.pageZoom(contentWidth: contentSize.width)
    if abs(web.pageZoom - z) > 0.0001 { web.pageZoom = z }
  }

  func windowDidResize(_ notification: Notification) { fitSquareAndZoom() }

  /// Zielony przycisk: największy kwadrat na ekranie okna (bez paska menu i Docku).
  func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
    let titleBar = window.frame.height - contentSize.height
    return BoardWindowGeometry.zoomFrame(available: window.screen?.visibleFrame ?? newFrame, titleBar: titleBar)
  }

  // MARK: zamknięcie

  func windowWillClose(_ notification: Notification) {
    MacBoardWindow.wasOpen = false                      // zamknął użytkownik (wyjście z aplikacji nie zamyka okien)
    retry?.invalidate(); retry = nil
    if let m = gestureMonitor { NSEvent.removeMonitor(m) }
    gestureMonitor = nil
    pending = []                                        // szkic przekazany z modułu przepada razem z oknem
    pageReady = false
    BoardBridge.shared.viewGone(.window, disconnected: false)
    window.saveFrame(usingName: MacBoardWindow.autosaveName)
    window.setFrameAutosaveName("")                      // nazwa wolna dla następnego okna
    web.stopLoading()
    web.configuration.userContentController.removeScriptMessageHandler(forName: NativeBridge.handlerName)
    web.configuration.userContentController.removeAllUserScripts()
    web.navigationDelegate = nil
    web.uiDelegate = nil
    window.delegate = nil
    let keep = self
    if MacBoardWindow.current === self { MacBoardWindow.current = nil }
    ViewerLease.shared.update()                         // zamknięcie → ready:false od razu
    DispatchQueue.main.async { _ = keep }               // zwolnienie po obsłudze zamknięcia
    log("okno tablicy: zamknięte")
  }

  // MARK: strona

  func load() {
    retry?.invalidate(); retry = nil
    web.load(URLRequest(url: AppConfig.pageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
  }

  private func scheduleRetry() {
    retry?.invalidate()
    retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.load() }
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    pageReady = false
    if loadedOnce { BoardBridge.shared.pageReloading(.window) }
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    log("okno tablicy: strona \(Int(contentSize.width)) pt, zoom \(String(format: "%.3f", web.pageZoom))")
    pageReady = true
    loadedOnce = true
    BoardWebConfig.pageLoaded(.window)
    flushPending()
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    log("okno tablicy: strona: \(error.localizedDescription)")
    Telemetry.noteError(site: .boardWindowLoad, class: Telemetry.errorClass(error))
    scheduleRetry()
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    log("okno tablicy: brak tablicy (\(error.localizedDescription)) — ponawiam")
    Telemetry.noteError(site: .boardWindowLoad, class: Telemetry.errorClass(error))
    scheduleRetry()
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    log("okno tablicy: proces strony padł — przeładowuję")
    pageReady = false
    load()
  }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    BoardWebConfig.decide(action, decisionHandler: decisionHandler)
  }
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    BoardWebConfig.openExternally(action)
  }
  // Mikrofon WKWebView: zawsze odmowa (K0-22a). Głos idzie natywnie przez most `{voice}` → `__moVoice` (WP2-24/25).
  @available(macOS 12.0, *)
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }
}
