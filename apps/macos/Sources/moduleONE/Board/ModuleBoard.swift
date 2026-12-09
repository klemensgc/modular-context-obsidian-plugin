// Tablica na ekranie modułu (WP2-04, przeniesione z main.swift; dawna klasa `Board`, D3 v2 §3.3, §16.2): panel
// nieaktywujący na poziomie wygaszacza z WKWebView strony tablicy, skala `pageZoom = szerokość / 720`, nawigacja tylko
// w obrębie strony tablicy. Konfiguracja widoku wspólna z oknem Maca (WP2-08, Board/BoardWebConfig.swift):
// `WKWebsiteDataStore.default()`, `__mo` z `surface:"module"` i polami D1 (WP2-24), most dotyku (`bridgeJS`)
// i klawiatury (`keyboardJS`), handler `ekranik` = `NativeBridge` (`{kb}` tylko tuż po dotyku i przy Compat, K0-29a;
// wiadomości D1 — `BoardBridge`), mikrofon WKWebView zawsze `.deny` (K0-22a: głos natywnie przez `__moVoice`).
// Po załadowaniu strony tablicy `__moCaps` (zdolności mogły się zmienić w trakcie ładowania); ponowne ładowanie po
// wcześniejszym (padnięcie procesu strony, kalibracja, zmiana języka) przerywa nagranie modułu (`pageReloading`).
// Klawiatura Maca dla pól na module: Board/BoardKeyboard.swift. Tworzy i podmienia ją ModuleBoardController
// (kalibracja w locie zamiast flagi argv, K0-30); dotyk, przewijanie i Pulpit widzą ją przez BoardHost.
import Cocoa
import WebKit
import MOCore

final class ModuleBoard: NSObject, WKNavigationDelegate, WKUIDelegate, NativeBridgeTarget, BoardHost {
  let panel: Panel
  let web: WKWebView
  /// Handler mostu `ekranik` tego widoku (powierzchnia `module`).
  let bridge = NativeBridge(surface: .module)
  let keyDrop = KeyDrop(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
  var retry: Timer?
  // Klawiatura: dokąd ją oddajemy (aplikacja albo własne okno moduleONE, K0-30), odroczone oddanie i czy oddajemy
  // sami (do logu).
  var previousApp: NSRunningApplication?
  weak var previousOwnWindow: NSWindow?
  var releaseWork: DispatchWorkItem?
  var releasing = false
  var kbGen = 0          // każde wzięcie klucza = nowe pokolenie; spóźnione zabezpieczenie oddania nie rusza nowego
  /// Strona (tablica albo kalibracja) była już raz załadowana — kolejne ładowanie gubi stan strony tablicy.
  private var loadedOnce = false

  /// Co pokazuje panel: tablicę (strona demona) albo cele kalibracji dotyku (`calibrationHTML`). Zmienia tylko
  /// ModuleBoardController (kalibracja w locie, D3 v2 §3.9); ponowne ładowanie (błąd, padnięcie procesu strony)
  /// trzyma się bieżącej treści.
  enum Content { case board, calibration }
  private(set) var content: Content

  init(frame: NSRect, content: Content = .board) {
    self.content = content
    panel = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .screenSaver
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isMovable = false
    panel.backgroundColor = .black
    panel.isOpaque = true
    panel.hasShadow = false
    panel.ignoresMouseEvents = true       // mysz/gładzik nigdy tu nie klika; dotyk idzie mostem
    let cfg = BoardWebConfig.make(surface: .module, bridge: bridge)
    web = WKWebView(frame: NSRect(origin: .zero, size: frame.size), configuration: cfg)
    super.init()
    bridge.target = self
    web.autoresizingMask = [.width, .height]
    web.navigationDelegate = self
    web.uiDelegate = self
    web.pageZoom = frame.width / AppConfig.designWidth
    panel.contentView = web
    keyDrop.alphaValue = 0
    keyDrop.ignoresMouseEvents = true
    keyDrop.hasShadow = false
    keyDrop.hidesOnDeactivate = false
    keyDrop.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: panel, queue: .main) { _ in
      log("klawiatura → moduł (pole tekstowe na tablicy)")
    }
    NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
      Panel.allowKey = false
      let to = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
      if self?.releasing == true { log("klawiatura → \(to) (pole na module zamknięte)") }
      else { log("klawiatura → \(to) (klik poza modułem; stuknij pole na module, żeby pisać dalej)") }
    }
    load()
    panel.stageFrontRegardless()
  }

  func place(on frame: NSRect) {
    panel.setFrame(frame, display: true)
    web.pageZoom = frame.width / AppConfig.designWidth
    panel.stageFrontRegardless()
  }

  /// Przełączenie treści panelu (tablica ↔ kalibracja) bez nowego panelu i bez restartu.
  func show(_ c: Content) {
    content = c
    retry?.invalidate(); retry = nil
    load()
  }

  // MARK: BoardHost (Board/BoardHost.swift)
  var panelFrame: CGRect { panel.frame }
  func hide() { panel.orderOut(nil) }

  func load() {
    if content == .calibration { web.loadHTMLString(calibrationHTML, baseURL: nil); return }
    web.load(URLRequest(url: AppConfig.pageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
  }
  func scheduleRetry() {
    retry?.invalidate()
    retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.load() }
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    if panel.isKeyWindow { releaseKeyboard(after: 0) }      // nowa strona nie ma już pola z fokusem
    if loadedOnce { BoardBridge.shared.pageReloading(.module) }
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    loadedOnce = true
    if content == .board { BoardWebConfig.pageLoaded(.module) }
    log("okno \(panel.frame) widok \(web.frame) zoom \(web.pageZoom)")
    web.evaluateJavaScript("JSON.stringify({iw:innerWidth,ih:innerHeight,dpr:devicePixelRatio,cw:document.documentElement.clientWidth,ch:document.documentElement.clientHeight,vv:window.visualViewport?[visualViewport.width,visualViewport.height,visualViewport.scale]:null})") { r, _ in
      log("strona: \(r ?? "?")")
    }
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    log("strona: \(error.localizedDescription)")
    Telemetry.noteError(site: .boardLoad, class: Telemetry.errorClass(error))
    scheduleRetry()
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    log("brak tablicy (\(error.localizedDescription)) — ponawiam")
    Telemetry.noteError(site: .boardLoad, class: Telemetry.errorClass(error))
    scheduleRetry()
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    log("proces strony padł — przeładowuję")
    if panel.isKeyWindow { releaseKeyboard(after: 0) }
    load()
  }
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    // Na ekranie modułu tylko tablica: linki gdzie indziej otwieramy w domyślnej przeglądarce. Obca strona
    // w głównej ramce nie wchodzi żadną drogą (location=, przekierowanie, formularz) — dostałaby most dotyku.
    BoardWebConfig.decide(action, decisionHandler: decisionHandler)
  }
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    BoardWebConfig.openExternally(action)
  }
  // Mikrofon WKWebView: zawsze odmowa, także dla strony tablicy (K0-22a). Głos idzie natywnie przez `__moVoice`.
  @available(macOS 12.0, *)
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }

  // MARK: NativeBridgeTarget — `{kb}` przyjęte przez most (Board/NativeBridge.swift)
  func bridgeKeyboard(_ on: Bool) {
    if on { takeKeyboard() } else { releaseKeyboard(after: 0.2) }
  }

  func js(_ s: String) { web.evaluateJavaScript(s, completionHandler: nil) }
}
