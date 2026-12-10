// Most strona ↔ host w aplikacji (D3 v2 §3.5, D1 v2 §7.7, D1-25, D1-36, D1-42, D1-43, D2 v2 §8.8; K0-29a, K0-29c,
// K0-30, K0-31b; WP2-08 = szkielet, WP2-24 = wykonanie; kolejka Board/*: … → 08 → 24). `NativeBridge` = handler
// `ekranik` jednego widoku (`surface` z `__mo`), `BoardBridge` = jeden stan mostu na aplikację:
//   · decyzja: `BridgeRules.decide(body, context:, shotAuthor:)` (MOCore) — główna ramka i pochodzenie tablicy, typy,
//     powierzchnia, gest `0 ≤ ms < 2500` w tym samym widoku (moduł: `Touch.lastAt`; okno Maca: lokalny monitor
//     `NSEvent` `leftMouseDown`/`keyDown` w `MacBoardWindow` i „Nowe zadanie…” w menu paska stanu) i zaufany demon
//     dla `voice:start`, `shot:capture`, `project:pick`, `task:handoff` (K0-31b) z `DaemonTrustProbe`: `lsof` raz na
//     30 s, tuż przed każdym `{shot:"capture"}` i po odmowie `untrusted-server` (świeży wynik, ten sam gest);
//   · wykonanie: `{kb}` → `NativeBridgeTarget`; `{task:"handoff"}` (oba warianty K0-29a) → własność zrzutu na okno
//     Maca (`ShotLedger.handoff`), `MacBoardWindow.show()` i `__moOpenTask({voice:false, draft})` /
//     `__moOpenRoutine({kind, id})` w oknie (tekst szkicu tylko w pamięci); `{voice}` → `BoardVoice` (WP2-25);
//     `{shot:"capture"}` → `BoardShooter` (WP2-27), `{shot:"discard"|"used"}` → ewidencja zrzutów i kasowanie pliku;
//     `{project:"pick"}` → `NSOpenPanel` (katalogi) na `NSScreen.screens.first` → `__moProject`; `{perm:"open"}` →
//     monit (zgoda jeszcze nie pytana) albo głębokie łącze z `Permissions`, panel modułu schowany do powrotu (K0-30);
//   · odmowy z kodem strony (`no-gesture`, `untrusted-server`) → `refusalScript` w tym samym widoku;
//   · „moduł odłączony” = `.absent` właściciela w migawce koordynatora (`BridgeRules.moduleDisconnected`, nie
//     `recovering`) → `BoardVoice.viewGone(.module, disconnected: true)` — do okna Maca `{voice:"error",
//     error:"disconnected"}` (K0-29c) — i sieroty zrzutów modułu (kosz po 60 s, D1-43); zamknięcie okna Maca
//     i przeładowanie strony → `viewGone(…, disconnected: false)`.
// Log tylko klasami (`bridge.reject:<klucz> <powód> (<powierzchnia>)`, `bridge.handoff draft`, …): bez tekstu szkicu,
// ścieżek folderów i nazw projektów (K0-32). Tylko wątek główny.
import Cocoa
import MOCore
import WebKit

/// Odbiorca przyjętych wiadomości widoku.
protocol NativeBridgeTarget: AnyObject {
  /// `{kb: true|false}` po przyjęciu (tylko moduł).
  func bridgeKeyboard(_ on: Bool)
}

/// Ustawienia głosu spoza Maca do `VoiceEnv` (`voice.backend`, `voice.appleServerConsent` z `GET /api/config`,
/// `commander.transcriptionWav` z `/api/capabilities`, zasób `DictationTranscriber` z `VoiceAssets`). Dostarcza je most
/// głosu (WP2-25/26); bez niego wartości domyślne K0-13.
struct BoardVoiceSettings: Equatable {
  var backend: VoiceBackend = .auto
  var serverConsent = false
  var whisperOnDaemon = false
  /// nil → odczyt `AssetInventory` w `Permissions` (macOS 26).
  var dictationAsset: AssetState?
  /// Pierwszy odczyt `GET /api/capabilities` za nami; do tego czasu `VoiceInfo.settingsUnread` (bez powodów
  /// wymyślonych z wartości domyślnych).
  var daemonRead = false
}

/// Most głosu w aplikacji (WP2-25 `Voice/VoiceBridge.swift`: jedno nagranie na aplikację nad `VoiceSession`).
protocol BoardVoice: AnyObject {
  var settings: BoardVoiceSettings { get }
  /// `{voice:…}` przyjęte przez most (gest i zaufany demon sprawdzone); `info` = bieżące `__mo.voiceInfo`
  /// (`VoiceInput.start(…, info:)`). Zdarzenia do strony: `BoardBridge.shared.send(event.script, to: view)`.
  func handle(_ command: VoiceCommand, from view: BoardSurface, info: VoiceInfo)
  /// `VoiceInput.viewGone`: moduł odłączony (`disconnected`) albo okno zamknięte / strona przeładowana.
  func viewGone(_ view: BoardSurface, disconnected: Bool)
}

/// Zrzut ekranu w aplikacji (WP2-27 `Capture/ScreenShot.swift`).
protocol BoardShooter: AnyObject {
  /// `{shot:"capture", rid}` przyjęte (gest + świeża kontrola zaufanego demona, K0-31b): zrzut do
  /// `captures/<name>.png`, `BoardBridge.shared.registerShot(name, author: view)` i odpowiedź `ShotReply` przez
  /// `BoardBridge.shared.send(_:to:)`; limit 1 na 2 s (`CaptureThrottle`) po stronie zrzutu.
  func capture(rid: String, for view: BoardSurface)
}

final class NativeBridge: NSObject, WKScriptMessageHandler {
  /// Nazwa handlera (`webkit.messageHandlers.ekranik`; używa jej `keyboardJS` i strona od WP1).
  static let handlerName = "ekranik"

  /// Transport modułu daje klawiaturę Maca polom na module: Compat tak, DirectUSB nie (K0-29a).
  static var moduleKeyboard: () -> Bool = { DisplayCoordinator.shared.activeKind != .directUSB }

  let surface: BoardSurface
  weak var target: NativeBridgeTarget?

  init(surface: BoardSurface) {
    self.surface = surface
    super.init()
    BoardBridge.shared.start()
  }

  func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.name == NativeBridge.handlerName else { return }
    BoardBridge.shared.receive(message.body, surface: surface, isMainFrame: message.frameInfo.isMainFrame,
                               fromBoardOrigin: BoardWebConfig.isBoard(message.frameInfo.securityOrigin),
                               view: message.webView, target: target)
  }
}

/// Stan mostu wspólny dla obu powierzchni: gesty, zaufany demon, ewidencja zrzutów, mosty głosu i zrzutu, wybór
/// folderu, obserwacja odłączenia modułu.
final class BoardBridge {
  static let shared = BoardBridge()

  /// Most głosu (WP2-25); nil → `__mo.voice = false`, `{voice:"start"}` → `error:"no-engine"`.
  var voice: BoardVoice? { didSet { BoardWebConfig.refreshCaps() } }
  /// Zrzut (WP2-27); nil → `__mo.shot = false`, `{shot:"capture"}` → `error:"capture-failed"`.
  var shooter: BoardShooter? { didSet { BoardWebConfig.refreshCaps() } }
  /// pid dziecka `DaemonSupervisor` (zaufany demon, K0-03). Domyślnie odczyt nadzorcy z `AppDelegate` (bez nadzorcy —
  /// tryb deweloperski — nil); wpięcie może podać źródło wprost.
  var childPID: () -> Int32? = { (NSApp.delegate as? AppDelegate)?.supervisor?.childPID }
  /// Flaga „Ufaj demonowi na porcie” (instalacja deweloperska, domyślnie wyłączona) — `Flags` w WP2-21b.
  var devTrust: () -> Bool = { false }

  /// Ostatni gest w każdym widoku (moduł czytany z `Touch.lastAt` przy decyzji).
  private(set) var gestures = BridgeGestures(clock: { Touch.now() })
  /// Zrzuty hosta: autor, użycie, sieroty (D1-42, D1-43).
  private(set) var shots = ShotLedger()

  private lazy var trust = DaemonTrustProbe(
    port: BoardWebConfig.origin.port, inspector: SystemProcessInspector(), clock: { Touch.now() },
    childPID: { [unowned self] in self.childPID() }, devTrust: { [unowned self] in self.devTrust() },
    deliver: { f in DispatchQueue.main.async(execute: f) })
  private let picker = ProjectPicker()
  private var started = false
  private var timer: Timer?
  private var sweepTimer: Timer?
  private var observers: [NSObjectProtocol] = []
  private var coordinatorToken: UUID?
  private var lastSnapshot: CoordinatorSnapshot?

  private init() {}

  /// Start przy pierwszym widoku tablicy (wpięcie w AppDelegate może zawołać wcześniej). Idempotentne.
  func start() {
    guard !started else { return }
    started = true
    trust.onChange = { ok in log("most: zaufany demon na porcie tablicy — \(ok ? "tak" : "nie")") }
    trust.tick()
    let t = Timer(timeInterval: DaemonTrust.refreshMs / 1000, repeats: true) { [weak self] _ in
      self?.trust.tick()
      self?.sweepShots()
      BoardWebConfig.refreshCaps()
    }
    RunLoop.main.add(t, forMode: .common)
    timer = t
    lastSnapshot = DisplayCoordinator.shared.snapshot
    coordinatorToken = DisplayCoordinator.shared.observe { [weak self] s in self?.coordinatorChanged(s) }
    Permissions.shared.onDictationAssetChange = { BoardWebConfig.refreshCaps() }
    let nc = NotificationCenter.default
    // Powrót z Ustawień systemowych (zgoda Mikrofon, Rozpoznawanie mowy) i zmiana ekranów (`mainIsModule`).
    observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      BoardWebConfig.refreshCaps()
    })
    observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { BoardWebConfig.refreshCaps() }
    })
  }

  /// Zmiana stanu nadzorcy (wpięcie: `daemonStateChanged`) — świeża kontrola portu zamiast czekania na takt 30 s.
  func daemonStateChanged() { trust.refresh(force: true) { _ in } }

  /// `BridgeContext.trustedDaemon` teraz (Stan, testy ręczne).
  var trustedDaemon: Bool { trust.trusted }

  // MARK: gest (D1-25)

  /// Gest w oknie Maca: lokalny monitor `NSEvent` okna tablicy i „Nowe zadanie…” w menu paska stanu (D1-26).
  func recordWindowGesture() { gestures.record(.window) }

  private func context(surface: BoardSurface, isMainFrame: Bool, fromBoardOrigin: Bool) -> BridgeContext {
    BridgeContext(surface: surface, isMainFrame: isMainFrame, fromBoardOrigin: fromBoardOrigin,
                  msSinceModuleTouch: Touch.now() - Touch.lastAt, moduleKeyboard: NativeBridge.moduleKeyboard(),
                  msSinceWindowGesture: gestures.msSince(.window), trustedDaemon: trust.trusted,
                  autoListen: surface == .module && ModuleSayHost.shared.autoListenOpen)
  }

  // MARK: odbiór

  func receive(_ body: Any, surface: BoardSurface, isMainFrame: Bool, fromBoardOrigin: Bool, view: WKWebView?,
               target: NativeBridgeTarget?) {
    let ctx = context(surface: surface, isMainFrame: isMainFrame, fromBoardOrigin: fromBoardOrigin)
    let first = BridgeRules.decide(body, context: ctx, shotAuthor: { [shots] in shots.author(of: $0) })
    switch first {
    case let .refuse(m, .untrustedServer) where BridgeRules.needsTrustedDaemon(m):
      recheck(body, ctx, surface: surface, view: view, target: target)     // świeży `lsof`, ten sam gest
    case .accept(.shot(.capture(_))):
      recheck(body, ctx, surface: surface, view: view, target: target)     // „przy każdym {shot:"capture"}”
    default:
      finish(first, surface: surface, view: view, target: target)
    }
  }

  private func recheck(_ body: Any, _ ctx: BridgeContext, surface: BoardSurface, view: WKWebView?,
                       target: NativeBridgeTarget?) {
    trust.refresh(force: true) { [weak self, weak view, weak target] ok in
      guard let self else { return }
      var c = ctx
      c.trustedDaemon = ok
      let d = BridgeRules.decide(body, context: c, shotAuthor: { [shots = self.shots] in shots.author(of: $0) })
      self.finish(d, surface: surface, view: view, target: target)
    }
  }

  private func finish(_ d: BridgeDecision, surface: BoardSurface, view: WKWebView?, target: NativeBridgeTarget?) {
    switch d {
    case let .accept(m):
      perform(m, from: surface, view: view, target: target)
    case .refuse(.keyboard(_), .noTouch):
      log("klawiatura: pole wzięło fokus bez stuknięcia — klawiatura zostaje na Macu")
    case .refuse(.keyboard(_), .noKeyboard):
      log("klawiatura: moduł bez klawiatury (DirectUSB) — pole na module tylko do odczytu, popraw na Macu")
    case .refuse, .reject:
      if let line = d.logLine { log("\(line) (\(surface.rawValue))") }
      send(d.refusalScript, to: surface, view: view)
    }
  }

  // MARK: wykonanie

  private func perform(_ m: BridgeMessage, from surface: BoardSurface, view: WKWebView?, target: NativeBridgeTarget?) {
    switch m {
    case let .keyboard(on):
      target?.bridgeKeyboard(on)
    case let .handoff(h):
      handoff(h)
    case let .say(cmd):
      ModuleSayHost.shared.handle(cmd) { [weak self, weak view] script in self?.send(script, to: surface, view: view) }
    case let .voice(cmd):
      if case let .start(s) = cmd, surface == .module { ModuleSayHost.shared.voiceStarted(auto: s.auto) }
      if let v = voice {
        v.handle(cmd, from: surface, info: BoardWebConfig.capsNow().voice)
      } else if case let .start(s) = cmd {
        log("bridge.unhandled:voice start (\(surface.rawValue)) — nagrywanie w aplikacji: WP2-25")
        send(VoiceHostEvent(rid: s.rid, which: s.which, event: .error(.noEngine)).script, to: surface, view: view)
      }
    case let .shot(cmd):
      shot(cmd, from: surface, view: view)
    case let .project(.pick(rid)):
      pick(rid: rid, from: surface, view: view)
    case let .perm(pane):
      openPermission(pane, from: surface)
    }
  }

  /// „Popraw na Macu” (D1-36, D2 §8.8): zrzut modułu przechodzi na okno (tylko niewykorzystany zrzut modułu —
  /// inaczej sam szkic), okno tablicy na ekranie głównym i wywołanie strony w nim (po załadowaniu strony).
  private func handoff(_ h: BridgeHandoff) {
    var shot: String?
    if case let .draft(d) = h.target, let name = d.shotName, shots.handoff(name) { shot = name }
    // Dotyk modułu idzie z IOHID wprost do strony (nie przez `NSEvent`): jawny gest człowieka.
    WindowRegistry.shared.raising(.gesture, source: .moduleTouch) { MacBoardWindow.show() }
    guard let w = MacBoardWindow.current else { return }
    switch h.target {
    case .draft: w.deliver(h.target.openScript(shotName: shot), to: .moOpenTask)
    case .routine: w.deliver(h.target.openScript(shotName: nil), to: .moOpenRoutine)
    }
    log("bridge.handoff \(h.target.logClass)\(shot == nil ? "" : " + zrzut") → okno Maca")
  }

  // MARK: zrzuty (D1-42, D1-43)

  private func shot(_ cmd: ShotCommand, from surface: BoardSurface, view: WKWebView?) {
    switch cmd {
    case let .capture(rid):
      if let s = shooter {
        s.capture(rid: rid, for: surface)
      } else {
        log("bridge.unhandled:shot capture (\(surface.rawValue)) — zrzut w aplikacji: WP2-27")
        send(ShotReply(rid: rid, result: .failed(.captureFailed)).script, to: surface, view: view)
      }
    case let .discard(name):
      switch shots.discard(name, by: surface) {
      case .delete: deleteShotFile(name, why: "odrzucony")
      case .keep: break                                   // zrzut użyty w zadaniu — plik należy do demona
      case .notAuthor: log("bridge.reject:shot not-author (\(surface.rawValue))")
      }
    case let .used(name):
      if !shots.markUsed(name, by: surface) { log("bridge.reject:shot not-author (\(surface.rawValue))") }
    }
  }

  /// Zrzut zapisany przez `BoardShooter` (autor = widok, który poprosił); false dla złej albo znanej nazwy.
  @discardableResult
  func registerShot(_ name: String, author: BoardSurface) -> Bool {
    shots.register(name, author: author, at: Touch.now())
  }

  /// Sieroty po 60 s do kosza (pliki tymczasowe hosta w `captures/`), wpisy starsze niż retencja znikają z ewidencji.
  private func sweepShots() {
    for name in shots.expired(at: Touch.now()) { deleteShotFile(name, why: "sierota") }
    if !hasOrphans { sweepTimer?.invalidate(); sweepTimer = nil }
  }

  private var hasOrphans: Bool { shots.entries.values.contains { !$0.used && $0.orphanSince != nil } }

  private func scheduleSweep() {
    guard sweepTimer == nil, hasOrphans else { return }
    let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.sweepShots() }
    RunLoop.main.add(t, forMode: .common)
    sweepTimer = t
  }

  private func deleteShotFile(_ name: String, why: String) {
    guard let path = CaptureLogic.path(directory: AppConfig.paths.captures, name: name) else { return }
    do {
      try FileManager.default.removeItem(atPath: path)
      log("zrzut: usunięty (\(why))")
    } catch {
      if (error as NSError).code != NSFileNoSuchFileError { log("zrzut: nie usunąłem pliku (\(why), \((error as NSError).code))") }
    }
  }

  // MARK: widoki

  /// Widok zniknął: odłączenie modułu (`disconnected`) albo zamknięcie okna Maca — nagranie tego widoku przerwane,
  /// jego niewykorzystane zrzuty czekają 60 s na kosz.
  func viewGone(_ surface: BoardSurface, disconnected: Bool) {
    voice?.viewGone(surface, disconnected: disconnected)
    shots.viewGone(surface, at: Touch.now())
    scheduleSweep()
  }

  /// Strona widoku ładuje się od nowa po wcześniejszym załadowaniu (przeładowanie, padnięcie procesu strony, zmiana
  /// języka, kalibracja na module): nagranie tego widoku przerwane bez wyniku (WP1-F2 pkt 72).
  func pageReloading(_ surface: BoardSurface) {
    voice?.viewGone(surface, disconnected: false)
  }

  private func coordinatorChanged(_ s: CoordinatorSnapshot) {
    let before = lastSnapshot
    lastSnapshot = s
    if BridgeRules.moduleDisconnected(previous: before, current: s) {
      log("most: moduł odłączony — nagranie i zrzuty modułu przerwane")
      viewGone(.module, disconnected: true)
    }
    BoardWebConfig.refreshCaps()                          // `shotInfo.mainIsModule` zależy od właściciela i ekranu
  }

  // MARK: odpowiedzi

  /// Wywołanie strony w widoku `surface`; `view` = widok, który wysłał wiadomość (pierwszeństwo, póki żyje).
  /// Bez skryptu albo bez widoku — nic.
  func send(_ script: String?, to surface: BoardSurface, view: WKWebView? = nil) {
    guard let script else { return }
    (view ?? webView(surface))?.evaluateJavaScript(script, completionHandler: nil)
  }

  /// Bieżący widok powierzchni (K0-21c, K0-40h). Moduł: okno offscreen DirectUSB (WP2-20), gdy istnieje —
  /// `DisplayCoordinator` podpina je pod `Touch.board` na cały czas jego życia (od `detected` do powrotu do Compat
  /// albo `stop`), więc odpowiedzi mostu idą do tej samej strony, do której idzie dotyk; przy DirectUSB bez tego okna
  /// — brak widoku (panel Compat jest wtedy schowany, odpowiedź do niego nie dotarłaby do nikogo); inaczej panel Compat.
  func webView(_ surface: BoardSurface) -> WKWebView? {
    switch surface {
    case .module:
      if let offscreen = Touch.board as? OffscreenBoard { return offscreen.web }
      guard DisplayCoordinator.shared.activeKind != .directUSB else { return nil }
      return ModuleBoardController.shared.board?.web
    case .window: return MacBoardWindow.current?.web
    }
  }

  // MARK: wybór folderu (`{project:"pick"}`)

  private func pick(rid: String, from surface: BoardSurface, view: WKWebView?) {
    let sheet = surface == .window ? MacBoardWindow.current?.window : nil
    let opened = picker.pick(sheetFor: sheet) { [weak self, weak view] path in
      var o: [String: Any] = ["rid": rid, "ok": path != nil]
      if let p = path { o["cwd"] = p } else { o["error"] = "cancelled" }
      self?.send(HostScript.call(.moProject, o), to: surface, view: view)
      log("bridge.project pick \(path == nil ? "anulowany" : "wybrany") (\(surface.rawValue))")
    }
    if !opened {
      send(HostScript.call(.moProject, ["rid": rid, "ok": false, "error": "busy"]), to: surface, view: view)
    }
  }

  // MARK: zgody (`{perm:"open", what}`)

  /// Zgoda jeszcze nie pytana (Mikrofon, Rozpoznawanie mowy: `notDetermined`; Nagrywanie ekranu: bez prośby z tej
  /// instalacji) → monit systemu (bez niego aplikacji nie ma na liście w Ustawieniach), inaczej głębokie łącze; panel
  /// modułu schowany do powrotu (K0-30: monit i Ustawienia mogą wypaść pod panelem modułu).
  private func openPermission(_ pane: PermissionPane, from surface: BoardSurface) {
    let p = Permission(pane: pane)
    let ps = Permissions.shared
    ModuleBoardController.shared.suspendForSystemSettings()
    let neverAsked = p == .screenRecording ? ps.screenCapture() == .unknown : ps.status(p) == .notDetermined
    if neverAsked {
      log("bridge.perm \(pane.rawValue) — monit (\(surface.rawValue))")
      ps.request(p) { _ in
        ModuleBoardController.shared.resumeAfterSystemSettings(reason: "monit zamknięty")
        BoardWebConfig.refreshCaps()
      }
      return
    }
    log("bridge.perm \(pane.rawValue) — Ustawienia systemowe (\(surface.rawValue))")
    ps.openSettings(p)
  }
}

/// `{project:"pick"}` → `NSOpenPanel` (tylko katalogi) na ekranie głównym (K0-30): arkusz okna tablicy, gdy prosi
/// widoczne okno Maca; inaczej samodzielny panel na środku `NSScreen.screens.first` (prośba z modułu — strona
/// pokazuje „Wybierz folder na ekranie Maca”). Jeden panel naraz; wynik = ścieżka (walidację K0-24 robi demon w
/// `POST /api/projects/add`). Ścieżka nie trafia do logu.
final class ProjectPicker {
  private var panel: NSOpenPanel?

  /// false = panel już otwarty (wysunięty na wierzch), nowa prośba odrzucona.
  func pick(sheetFor window: NSWindow?, completion: @escaping (String?) -> Void) -> Bool {
    if let open = panel {
      WindowRegistry.shared.front(open)
      return false
    }
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.allowsMultipleSelection = false
    p.canCreateDirectories = true
    p.resolvesAliases = true
    p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
    panel = p
    let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
      self?.panel = nil
      completion(r == .OK ? p.url?.standardizedFileURL.path : nil)
    }
    if let w = window, w.isVisible {
      Modals.sheet(p, on: w, done: done)                 // okno tablicy najpierw na wierzch, potem arkusz
      return true
    }
    p.begin(completionHandler: done)
    if let main = NSScreen.screens.first {
      p.setFrameOrigin(WindowPlacement.origin(for: p.frame.size, in: main.visibleFrame))
    }
    WindowRegistry.shared.front(p)
    return true
  }
}

// MARK: - moduł mówi głosem aplikacji (WP-GLAUKA-ROZMOWA §7.3)

/// Most `say`: strona modułu prosi aplikację o przeczytanie krótkiej odpowiedzi Glauki (`{say:{rid, text, lang}}`) albo
/// o ciszę (`{say:"stop"}`); odpowiedź `__moSay({rid, state, engine})`. Te same zasady co mowa widgetu (`replyVoice`,
/// limit dzienny ElevenLabs, R4, jeden `SpeechCoordinator` — nowa wypowiedź przerywa starą, także widgetu). Po
/// naturalnym końcu mowy host otwiera na 2 s okno nasłuchu: `{voice:"start", auto:true}` przechodzi wtedy bez dotyku,
/// o ile pozwala „Keep listening after a reply” i bezpieczniki pętli (`GlaukaLoopGuard`: 2 puste okna albo 3 starty
/// z `auto` bez dotyku = koniec do następnego dotyku medalionu). Log tylko klasami. Wątek główny.
final class ModuleSayHost {
  static let shared = ModuleSayHost()
  /// Okno, w którym strona może otworzyć FOLLOW po `done`.
  static let listenWindowMs: Double = 2000

  private var loop = GlaukaLoopGuard()
  private var listenUntil: Double = 0
  private var current: (rid: String, send: (String?) -> Void, engine: String)?
  private var installed = false

  private init() {}

  private func install() {
    guard !installed else { return }
    installed = true
    WidgetVoice.shared.onModuleSpeechEnd = { [weak self] natural in self?.ended(natural: natural) }
    VoiceBridge.shared.onModuleAutoEnd = { [weak self] quiet in
      if quiet { self?.loop.emptyWindow(); log("widget.follow timeout src=module") }
    }
  }

  /// FOLLOW wolno otworzyć teraz (okno po `done`, ustawienie, bezpieczniki).
  var autoListenOpen: Bool {
    Touch.now() < listenUntil && loop.allowsFollow && WidgetSettingsStore.app.value.keepListening
  }

  func handle(_ cmd: SayCommand, send: @escaping (String?) -> Void) {
    install()
    switch cmd {
    case .stop:
      listenUntil = 0
      WidgetVoice.shared.stopGlaukaSpeech()
    case let .speak(rid, text, lang):
      listenUntil = 0
      if let c = current { c.send(SayReply(rid: c.rid, state: .done, engine: c.engine).script) }
      current = nil
      guard let engine = WidgetVoice.shared.speakForModule(text, lang: lang) else {
        send(SayReply(rid: rid, state: .done, engine: "off").script)
        return
      }
      let e = engine == .cloud ? "cloud" : "mac"
      current = (rid, send, e)
      send(SayReply(rid: rid, state: .speaking, engine: e).script)
    }
  }

  private func ended(natural: Bool) {
    guard let c = current else { return }
    current = nil
    if natural { listenUntil = Touch.now() + ModuleSayHost.listenWindowMs }
    c.send(SayReply(rid: c.rid, state: .done, engine: c.engine).script)
  }

  /// Start nagrania z modułu: `auto` liczy się do bezpiecznika, dotyk medalionu zeruje liczniki.
  func voiceStarted(auto: Bool) {
    install()
    listenUntil = 0
    if auto { loop.autoQuestion() } else { loop.touched() }
  }
}
