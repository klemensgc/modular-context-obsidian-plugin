// Okno onboardingu modularOS v2 (WP-ONBOARDING2 §5; wcześniej DT-17, DT-18; K0-88, K0-86; artboardy `Onb-*`).
// Tryb `full` (10 ekranów) albo `guide` (7 ekranów przewodnika; z menu „Show Guide” bez zapisu w magazynie).
// Ekrany przewodnika mają scenę z prawdziwym widgetem (`GuideStageModel`, zegar stoi przy zasłoniętym oknie) i prawdziwe
// kontrolki: „Connect…” (karta hooków w Health Check), `Sounds` (`AppModeWiring.setSounds`), tryb
// (`AppModeWiring.setMode`), „More in Settings › Notifications” (`GuideBridge.openSettings`); stan hooków
// (`HooksMonitor`), liczba tabów pluginu (`tabs` z tego samego `GET /api/agents?monitor=1` co sesje) i reguły
// powiadomień (`GET /api/settings` → `NotificationRules`) tylko do pokazania.
// `OnboardingWindow` = kolumna 360 pt bez paska i przycisków okna (`SettingsPanelWindow`, B8 wersja A; `esc` wraca o krok;
// onboarding wraca przy następnym starcie od zapamiętanego kroku). `OnboardingController` trzyma `OnboardingFlow`
// (MOCore, DT-16), liczy `OnboardingScreen` i wykonuje efekty automatu:
//   · `.request` / `.openSettings` → `Permissions` (Mikrofon, Rozpoznawanie mowy, Dostępność, Monitorowanie wejścia);
//     odczyt zgód bez monitu co 1 s → `.permissions`; `.relaunch` → `Relaunch.now(.inputMonitoring)`,
//   · `.startMicTest` → krok czeka na gest „start mic test” (`startMicTest`), dopiero wtedy `Recorder` (tylko poziom,
//     bez próbek w pamięci); `.stopMicTest` zatrzymuje; zegar 80 ms → `MicMeter`
//     i `.micLevel` (cisza > 5 s → wskazówki; brak wejścia = cisza),
//   · `.probeClaude` → `GET /api/health` → `.claude`, `.daemon`; co 3 s `GET /api/agents?monitor=1` → sesje
//     (nazwa, identyfikator, folder — tylko do okna i do schowka na „Copy”) i `.sessions`,
//   · `.hooks(call)` → `HooksMonitor.shared.cli` poza wątkiem głównym → `.hooksOutput`; po zapisie `recheck()`;
//     `.setHooksSkipped` → `Flags.hooksSkipped`,
//   · `.previewWidget` → `onPreviewWidget` (integrator: `WidgetController`, DT-4), `.finish` → zamknięcie okna
//     i `onFinish` (integrator: start widgetu, log `widget.show`), `.close` („Later”) → samo zamknięcie okna.
// Mikrofon tylko przez `Recorder` aplikacji (WKWebView zostaje przy odmowie, K0-22a). Log tylko klasami (kroki, wyniki), bez nazw
// sesji, ścieżek i diffów (K0-32). Tylko wątek główny.
// GLOS: po teście mikrofonu (krok 2 → 3 do przodu) raz ekran „Better voice (optional)” (`BetterVoiceGate`, gdy klucza
// jeszcze nie ma) nad krokiem 3 — klucz ElevenLabs do pęku kluczy (`AppKeys`), test głosu, przełącznik superagenta;
// „Skip”/„Continue” zapisuje `onboarding.betterVoiceSeen` i odsłania krok 3, strzałka wstecz wraca do testu mikrofonu.
// Źródła spoza okna (`Sources`: zgody, mikrofon, usługa, CLI hooków, klucz głosu, test głosu, tryb i dźwięk) są
// wstrzykiwane: uprząż podmienia je na atrapy (bez prawdziwych zgód, mikrofonu, pobierania i pęku kluczy).
import AppKit
import AVFoundation
import Combine
import MOCore
import SwiftUI

final class OnboardingController: ObservableObject {
  /// Źródła spoza okna. Domyślnie te same wywołania co w aplikacji.
  struct Sources {
    var permissionStatus: (Permission) -> PermissionStatus = { Permissions.shared.status($0) }
    /// Prośba systemowa o zgodę (monit macOS).
    var requestPermission: (Permission, @escaping (PermissionStatus) -> Void) -> Void = { p, done in
      Permissions.shared.request(p, completion: done)
    }
    var openPermissionSettings: (Permission) -> Void = { Permissions.shared.openSettings($0) }
    var relaunch: () -> Void = { Relaunch.now(reason: .inputMonitoring) }
    /// Nazwa wejścia audio i wariant głosu na tym Macu.
    var micName: () -> String? = { AVCaptureDevice.default(for: .audio)?.localizedName }
    var voice: () -> VoiceSummary? = {
      VoiceCapability.describe(Permissions.shared.voiceEnv(language: L10n.language, settings: VoiceBridge.shared.settings))
    }
    /// Pobranie modelu mowy (`VoiceAssets`).
    var downloadVoice: () -> Void = { VoiceAssets.shared.install(VoiceLocale(language: L10n.language)) }
    /// Test mikrofonu: start nasłuchu z poziomami (dowolny wątek); wynik to zatrzymanie.
    var startMic: (@escaping (Double) -> Void) -> (() -> Void) = OnboardingController.recorderMic
    var get: (Int, String, @escaping (LocalHTTPResult) -> Void) -> Void = { port, path, done in
      LocalHTTP.shared.get(port: port, path: path, timeoutMs: 2000, completion: done)
    }
    var postConfig: (Int, String, Data, @escaping (LocalHTTPResult) -> Void) -> Void = { port, path, body, done in
      LocalHTTP.shared.request(method: "POST", port: port, path: path,
                               headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body,
                               timeoutMs: 5000, completion: done)
    }
    /// CLI hooków usługi (nil = brak nadzorcy). Wywołanie blokuje — tylko poza wątkiem głównym.
    var cli: () -> ((HooksCall) -> Result<HooksDocument, DaemonCLIFailure>)? = {
      HooksMonitor.shared.cli.map { c in { call in c.hooks(call).map(\.document) } }
    }
    var recheckHooks: () -> Void = { HooksMonitor.shared.recheck() }
    var setHooksSkipped: (Bool) -> Void = { Flags.standard.hooksSkipped = $0 }
    /// Hooki aktualne (nil = nie wiadomo) i brak Claude Code (nil = nie wiadomo).
    var hooksInfo: () -> (connected: Bool?, claudeMissing: Bool?) = {
      let s = HooksMonitor.shared.snapshot
      return (s.verdict.map { $0.state == .current }, s.document?.claude.map { $0.path == nil })
    }
    /// Obserwatory zmian hooków i ustawień widgetu; wynik zdejmuje obserwatora.
    var observeHooks: (@escaping () -> Void) -> (() -> Void) = { f in
      let id = HooksMonitor.shared.observe { _ in f() }
      return { HooksMonitor.shared.removeObserver(id) }
    }
    var observeSettings: (@escaping () -> Void) -> (() -> Void) = { f in
      let id = WidgetSettingsStore.app.observe { _ in f() }
      return { WidgetSettingsStore.app.removeObserver(id) }
    }
    var cloudVoice: () -> Bool = { WidgetSettingsStore.app.value.cloudVoice }
    /// Klucz ElevenLabs (pęk kluczy): stan na bieżąco, zapis, usunięcie, przełącznik superagenta.
    var watchKey: (@escaping (KeyStatus) -> Void) -> AnyCancellable = { f in
      AppKeys.shared.refresh()
      return AppKeys.shared.$elevenlabs.sink(receiveValue: f)
    }
    var keyPresent: () -> Bool = { AppKeys.shared.elevenlabs.present }
    var saveKey: (String) -> KeySaveResult = { AppKeys.shared.save($0) }
    var removeKey: () -> Void = { AppKeys.shared.remove() }
    var setSuperagent: (Bool) -> Void = { AppKeys.shared.setSuperagent($0) }
    /// Test głosu (wypowiedź kluczem albo głosem Maca) i jego stan na bieżąco.
    var testVoice: () -> Void = { WidgetVoice.shared.testVoice() }
    var watchVoiceTest: (@escaping (VoiceTestState) -> Void) -> AnyCancellable = { f in
      WidgetVoice.shared.$voiceTest.sink(receiveValue: f)
    }
    /// Przewodnik: karta hooków, dźwięk, tryb, Ustawienia, Health Check, Ustawienia systemowe, schowek.
    var connectHooks: () -> Void = { StatusMenu.shared.updateHooks(nil) }
    var soundsOn: () -> Bool = { AppModeWiring.shared.soundsOn }
    var setSounds: (Bool) -> Void = { AppModeWiring.shared.setSounds($0) }
    var mode: () -> (current: AppMode, restart: Bool) = { (AppModeWiring.shared.current, AppModeWiring.shared.restartNeeded) }
    var setMode: (AppMode) -> Void = { AppModeWiring.shared.setMode($0) }
    var openSettingsSection: (String) -> Void = { section in
      if let open = GuideBridge.openSettings { open(section) } else { AppActions.shared.openSettings?() }
    }
    var openStatus: () -> Void = { AppActions.shared.openStatus?() }
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var copy: (String) -> Void = { text in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
  }
  static var sources = Sources()
  private var src: Sources { Self.sources }

  @Published private(set) var screen: OnboardingScreen
  @Published private(set) var meter = MicMeter()
  /// Test mikrofonu słucha (start dopiero gestem po pokazaniu, czego słucha).
  @Published private(set) var micOn = false
  /// Podgląd ostatniego wywołania hooków na sucho: pliki, liczby wpisów, zmiany (stopka okna).
  @Published private(set) var preview: ConnectPreview?
  /// Krok mikrofonu czeka na gest startu testu.
  private var micArmed = false
  private(set) var flow: OnboardingFlow
  private var info = OnboardingScreenInfo()
  /// Scena przewodnika (żywa miniatura widgetu).
  let stage = GuideStageModel()
  private var hooksObserver: (() -> Void)?
  private var settingsObserver: (() -> Void)?

  /// „Show me in the notch” (integrator: pokaż widget rozwinięty na chwilę).
  var onPreviewWidget: (() -> Void)?
  /// Onboarding zakończony (integrator: start widgetu).
  var onFinish: (() -> Void)?
  /// Kroki konfiguracji (zgody, mikrofon, hooki) za nami — dalej sam przewodnik (integrator: widget wolno pokazać).
  var onConfigured: (() -> Void)?
  /// Ekran „Better voice (optional)” nad krokiem hooków.
  var isBetterVoice: Bool { betterVoice }
  /// Zamknięcie okna z kodu (ustawia okno).
  var closeWindow: (() -> Void)?
  /// Port demona przy każdym żądaniu.
  var port: () -> Int = { AppConfig.paths.port }
  /// Czy jest ekran z wcięciem (integrator może podać `WidgetScreenWatcher`; zapas: wbudowany ekran z wcięciem).
  var hasNotch: () -> Bool = OnboardingController.builtInNotch

  private var pollTimer: Timer?
  private var sessionsTimer: Timer?
  private var micTimer: Timer?
  private var stopRecorder: (() -> Void)?
  private let levelLock = NSLock()
  private var rawLevel = 0.0
  private var shownLevel = 0.0
  private var started = false
  private let storage: FlagStorage
  /// Ekran „Better voice (optional)” nad krokiem 3 (GLOS).
  private var betterVoice = false
  private var voicePane = VoiceKeyPane()
  private var voiceSubs = Set<AnyCancellable>()

  init(context: OnboardingContext, storage: FlagStorage = UserDefaults.standard, mode: OnboardingMode = .full,
       persistent: Bool = true) {
    self.storage = storage
    flow = OnboardingFlow(storage: storage, context: context, mode: mode, persistent: persistent)
    screen = OnboardingScreen.make(flow)
  }

  /// Kontekst z tego Macu: moduł na USB, silnik mowy SF (zgoda Rozpoznawanie mowy), wybór Codexa, Node aplikacji.
  static func defaultContext(ownNode: String?) -> OnboardingContext {
    let env = Permissions.shared.voiceEnv(language: L10n.language, settings: VoiceBridge.shared.settings)
    let engine = VoiceLogic.chooseEngine(env).engine
    return OnboardingContext(modulePresent: ModuleDevice.usbPresence == .present,
                             speechRecognitionNeeded: engine == .sfDevice || engine == .sfServer,
                             codex: HooksMonitor.shared.codexSelected(), ownNode: ownNode)
  }

  /// Wbudowany ekran z wcięciem (`safeAreaInsets.top > 0`, K0-76).
  static func builtInNotch() -> Bool {
    NSScreen.screens.contains { s in
      guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
      return CGDisplayIsBuiltin(CGDirectDisplayID(n.uint32Value)) != 0 && s.safeAreaInsets.top > 0
    }
  }

  // MARK: cykl

  func start() {
    guard !started else { return }
    started = true
    log("onboarding.start mode=\(flow.mode.rawValue) step=\(flow.step.rawValue)\(flow.persistent ? "" : " menu")")
    refreshVoice()
    refreshGuideInfo()
    hooksObserver = src.observeHooks { [weak self] in
      DispatchQueue.main.async { self?.refreshGuideInfo(); self?.publish() }
    }
    settingsObserver = src.observeSettings { [weak self] in
      DispatchQueue.main.async { self?.refreshGuideInfo(); self?.publish() }
    }
    readRules()
    readPermissions()
    send(.notch(hasNotch()))
    send(.start)
    pollTimer = repeating(1) { [weak self] in self?.readPermissions() }
    readSessions()
    sessionsTimer = repeating(3) { [weak self] in self?.readSessions() }
    watchVoice()
  }

  func stop() {
    guard started else { return }
    started = false
    pollTimer?.invalidate()
    sessionsTimer?.invalidate()
    stopMic()
    pollTimer = nil
    sessionsTimer = nil
    voiceSubs.removeAll()
    stage.stop()
    hooksObserver?()
    settingsObserver?()
    hooksObserver = nil
    settingsObserver = nil
  }

  private func repeating(_ s: TimeInterval, _ f: @escaping () -> Void) -> Timer {
    let t = Timer(timeInterval: s, repeats: true) { _ in f() }
    RunLoop.main.add(t, forMode: .common)
    return t
  }

  // MARK: akcje z widoku

  func perform(_ a: OnbAction) {
    if betterVoice, a == .event(.back) {                               // wstecz z „Better voice” = test mikrofonu
      betterVoice = false
      return send(.back)
    }
    switch a {
    case let .event(e): send(e)
    case .showChanges: break                                           // widok pokazuje diff sam
    case let .copy(text): src.copy(text)
    case .openStatus: src.openStatus()
    case .changeInput:
      if let u = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { src.openURL(u) }
    case let .voice(v): voiceAction(v)
    case .settings: break
    case let .betterVoice(b): betterVoiceAction(b)
    case .connectHooks:
      log("onboarding.guide connect-hooks")
      src.connectHooks()
    case let .sounds(on):
      log("onboarding.guide sounds=\(on ? 1 : 0)")
      src.setSounds(on)
      refreshGuideInfo()
      publish()
    case let .mode(m):
      log("onboarding.guide mode=\(m.rawValue)")
      src.setMode(m)
      refreshGuideInfo()
      publish()
    case let .openSettingsSection(section):
      src.openSettingsSection(section)
    }
  }

  private func send(_ e: OnboardingEvent) {
    let before = flow.step
    let fx = flow.handle(e)
    if flow.step != before { log("onboarding.step \(before.rawValue)→\(flow.step.rawValue)") }
    // Za krokami konfiguracji widget wolno już pokazać, nie dopiero po „Done”.
    if flow.persistent, !OnboardingFlow.pastConfiguration(before), OnboardingFlow.pastConfiguration(flow.step) {
      onConfigured?()
    }
    if BetterVoiceGate.shouldShow(from: before, to: flow.step,
                                  seen: storage.object(forKey: BetterVoiceGate.seenKey) as? Bool == true,
                                  keyPresent: src.keyPresent()) {
      betterVoice = true
      log("onboarding.better-voice show")
    }
    publish()
    run(fx)
  }

  private func publish() {
    var s = betterVoice ? OnboardingScreen.betterVoice(voicePane) : OnboardingScreen.make(flow, info: info)
    if betterVoice {
      s.position = flow.position(of: .microphone)
      s.total = flow.total
    }
    stage.soundsOn = info.soundsOn
    stage.setup = info.guideSetup
    stage.show(betterVoice || flow.finished ? nil : GuideScene(step: flow.step))
    if s != screen { screen = s }
  }

  /// Dane przewodnika z aplikacji: hooki, dźwięk, tryb (bez sieci).
  private func refreshGuideInfo() {
    let h = src.hooksInfo()
    info.hooksConnected = h.connected
    info.claudeMissing = h.claudeMissing
    info.soundsOn = src.soundsOn()
    let m = src.mode()
    info.mode = m.current
    info.modeRestart = m.restart
  }

  /// Reguły powiadomień (`GET /api/settings`) do zdania na ekranie `notify`; bez odpowiedzi wartości domyślne.
  private func readRules() {
    src.get(port(), "/api/settings") { [weak self] r in
      var rules: NotificationRules?
      if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody { rules = NotificationRules.decode(body) }
      DispatchQueue.main.async {
        guard let self, self.started, let rules else { return }
        self.info.rules = rules
        self.publish()
      }
    }
  }

  /// Okno zasłonięte albo zminimalizowane: zegar sceny stoi.
  func windowVisibility(_ visible: Bool) { stage.windowVisible = visible }

  // MARK: efekty

  private func run(_ fx: [OnboardingEffect]) {
    for f in fx {
      switch f {
      case let .request(p):
        guard let perm = Permission(rawValue: p.rawValue) else { continue }
        log("onboarding.permission request \(p.rawValue)")
        src.requestPermission(perm) { [weak self] _ in DispatchQueue.main.async { self?.readPermissions() } }
      case let .openSettings(p):
        if let perm = Permission(rawValue: p.rawValue) { src.openPermissionSettings(perm) }
      case .relaunch:
        log("onboarding.relaunch input-monitoring")
        src.relaunch()
      case .startMicTest:
        // Mikrofon włącza się dopiero gestem (`startMicTest`), gdy okno pokazało, czego słucha.
        micArmed = true
      case .stopMicTest:
        micArmed = false
        stopMic()
      case let .probeClaude(afterMs): probeClaude(afterMs: afterMs)
      case let .hooks(call): runHooks(call)
      case let .setHooksSkipped(b):
        src.setHooksSkipped(b)
        src.recheckHooks()
      case .previewWidget:
        log("onboarding.preview-widget")
        onPreviewWidget?()
      case .finish:
        log("onboarding.finish mode=\(flow.mode.rawValue)\(flow.persistent ? " version=\(OnboardingFlow.currentVersion)" : " menu")")
        stop()
        closeWindow?()
        onFinish?()
      case .close:
        log("onboarding.later")
        stop()
        closeWindow?()
      }
    }
  }

  private func readPermissions() {
    var m: [OnboardingPermission: OnboardingPermissionStatus] = [:]
    for p in OnboardingPermission.allCases {
      guard let perm = Permission(rawValue: p.rawValue) else { continue }
      m[p] = OnboardingController.map(src.permissionStatus(perm))
    }
    if m != flow.statuses { send(.permissions(m)) }
  }

  static func map(_ s: PermissionStatus) -> OnboardingPermissionStatus {
    switch s {
    case .allowed: return .allowed
    case .denied: return .denied
    case .restricted: return .restricted
    case .notAllowed: return .notAllowed
    case .notDetermined, .requiresApproval, .unknown: return .notDetermined
    }
  }

  private func refreshVoice() {
    info.voice = src.voice()
    info.micName = src.micName()
  }

  private func voiceAction(_ a: VoiceSummaryAction) {
    switch a {
    case .download:
      src.downloadVoice()
    case let .serverConsent(on):
      guard let body = try? JSONSerialization.data(withJSONObject: ["voice": ["appleServerConsent": !on]]) else { return }
      src.postConfig(port(), "/api/config", body) { [weak self] r in
        if case let .response(status, _) = r { log("onboarding.voice server-consent http=\(status)") }
        DispatchQueue.main.async {
          VoiceBridge.shared.refreshSettings()
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.refreshVoice(); self?.publish() }
        }
      }
    }
  }

  // MARK: lepszy głos (GLOS)

  private func watchVoice() {
    voicePane.cloudVoice = src.cloudVoice()
    src.watchKey { [weak self] k in self?.voicePane.key = k; self?.publish() }
      .store(in: &voiceSubs)
    src.watchVoiceTest { [weak self] t in self?.voicePane.test = t; self?.publish() }
      .store(in: &voiceSubs)
  }

  /// Klucz z pola ekranu „Better voice” (środowisko `voiceKeyActions`); wartość idzie tylko do pęku kluczy.
  func saveKey(_ raw: String) {
    if case let .invalid(p) = src.saveKey(raw) { voicePane.invalid = p } else { voicePane.invalid = nil }
    publish()
  }

  private func betterVoiceAction(_ a: BetterVoiceAction) {
    switch a {
    case .done, .skip:
      storage.set(true, forKey: BetterVoiceGate.seenKey)
      betterVoice = false
      log("onboarding.better-voice \(a == .skip ? "skip" : "done")")
      publish()
    case .test: src.testVoice()
    case .remove:
      src.removeKey()
      voicePane.invalid = nil
    case let .superagent(on): src.setSuperagent(on)
    }
  }

  // MARK: mikrofon

  /// Gest „start mic test” (⌘↵ albo klik): tylko w kroku mikrofonu, który na to czeka.
  func startMicTest() {
    guard micArmed, started, flow.step == .microphone, !betterVoice else { return }
    micArmed = false
    startMic()
  }

  private func startMic() {
    stopMic()
    meter.reset()
    shownLevel = 0
    levelLock.lock(); rawLevel = 0; levelLock.unlock()
    refreshVoice()
    publish()
    stopRecorder = src.startMic { [weak self] level in
      guard let self else { return }
      self.levelLock.lock()
      self.rawLevel = max(self.rawLevel, level)
      self.levelLock.unlock()
    }
    micTimer = repeating(0.08) { [weak self] in self?.micTick() }
    micOn = true
  }

  /// Test mikrofonu przez `Recorder` aplikacji (tylko poziom, bez próbek w pamięci).
  static func recorderMic(_ level: @escaping (Double) -> Void) -> (() -> Void) {
    let r = Recorder(keepSamples: false, maxSamples: 0)
    r.onChunk = { _, _, l in level(l) }
    r.start { s in
      if s != .ok { DispatchQueue.main.async { log("onboarding.mic start=\(OnboardingController.startClass(s))") } }
    }
    return { r.stop() }
  }

  private static func startClass(_ s: Recorder.Start) -> String {
    switch s {
    case .ok: return "ok"
    case .noInput: return "no-input"
    case let .failed(c): return "failed \(c)"
    }
  }

  private func micTick() {
    levelLock.lock()
    let l = rawLevel
    rawLevel = 0
    levelLock.unlock()
    shownLevel = max(l, shownLevel * 0.7)                              // szybki atak, łagodne opadanie
    meter.push(shownLevel)
    send(.micLevel(l, atMs: Int(ProcessInfo.processInfo.systemUptime * 1000)))
  }

  private func stopMic() {
    micTimer?.invalidate()
    micTimer = nil
    stopRecorder?()
    stopRecorder = nil
    if micOn { micOn = false }
  }

  // MARK: demon

  private func probeClaude(afterMs: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(0, afterMs))) { [weak self] in
      guard let self, self.started else { return }
      self.src.get(self.port(), "/api/health") { r in
        var health: APIHealth?
        if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody { health = try? APIHealth.decode(body) }
        DispatchQueue.main.async {
          guard self.started else { return }
          self.send(.daemon(running: health != nil))
          self.send(.claude(OnboardingClaude.from(health: health)))
        }
      }
    }
  }

  private func readSessions() {
    src.get(port(), OnboardingSessions.path) { [weak self] r in
      var list: [OnboardingSession]?
      var tabs: Int?
      if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody {
        list = OnboardingSessions.sessions(fromAgents: body)
        tabs = (try? AgentsSnapshot.decode(body))?.tabs?.count
      }
      DispatchQueue.main.async {
        guard let self, self.started else { return }
        if let list {
          self.info.sessions = list
          self.info.pluginTabs = tabs
          self.info.agentsRead = true
          if self.flow.plugin != (tabs != nil) { self.send(.plugin(tabs != nil)) }
          self.send(.sessions(list.count))
        }
        self.send(.daemon(running: list != nil))
      }
    }
  }

  private func runHooks(_ call: HooksCall) {
    log("onboarding.hooks \(OnboardingController.callClass(call))")
    guard let cli = src.cli() else {
      send(.hooksResult(call, .failure(.launchFailed("no-supervisor"))))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let r = cli(call)
      DispatchQueue.main.async {
        guard let self else { return }
        if case let .success(doc) = r {
          log("onboarding.hooks result=\(doc.result.rawValue)")
          // Stopka mówi o podglądzie na sucho, z którego idzie zapis (`--expect`); po zapisie podglądu już nie ma.
          if OnboardingController.writes(call) { self.preview = nil } else if OnboardingController.dryRun(call) {
            self.preview = ConnectPreview.from(doc)
          }
        }
        self.send(.hooksResult(call, r))
        if OnboardingController.writes(call) { self.src.recheckHooks() }
      }
    }
  }

  static func writes(_ c: HooksCall) -> Bool {
    switch c {
    case .status: return false
    case let .install(dryRun, _, _), let .uninstall(dryRun, _), let .hint(_, dryRun, _): return !dryRun
    }
  }

  static func dryRun(_ c: HooksCall) -> Bool {
    switch c {
    case .status: return false
    case let .install(dryRun, _, _), let .uninstall(dryRun, _), let .hint(_, dryRun, _): return dryRun
    }
  }

  static func callClass(_ c: HooksCall) -> String {
    switch c {
    case .status: return "status"
    case let .install(d, _, _): return d ? "install-preview" : "install"
    case let .uninstall(d, _): return d ? "uninstall-preview" : "uninstall"
    case let .hint(_, d, _): return d ? "hint-preview" : "hint"
    }
  }
}

/// Okno przewodnika w jednej kolumnie (B8, wersja A): to samo okno co Ustawienia i Set Up (`SettingsPanelWindow`: bez
/// paska i bez trzech przycisków, może być kluczowe, przesuwane tłem, ⌘W i Window › Close zamykają), gospodarz
/// z rozmiarem z treści (`SettingsHost`), klawiatura okna `GuideKeys.route` przez `install(route:)`.
final class OnboardingWindow: NSObject, NSWindowDelegate {
  private static var current: OnboardingWindow?
  let window: SettingsPanelWindow
  let controller: OnboardingController
  let host: GuideWindowHost

  /// Pokazuje (albo przywołuje — wtedy tryb się nie zmienia) okno onboardingu. `configure` dostaje kontroler przed
  /// startem (wpięcie `onPreviewWidget`, `onFinish`, `hasNotch`). `persistent: false` = przewodnik z menu.
  @discardableResult
  static func show(context: OnboardingContext, mode: OnboardingMode = .full, persistent: Bool = true,
                   configure: ((OnboardingController) -> Void)? = nil) -> OnboardingWindow {
    if let w = current {
      WindowRegistry.shared.show(w.window, kind: .guide)
      return w
    }
    let w = OnboardingWindow(controller: OnboardingController(context: context, mode: mode, persistent: persistent))
    current = w
    configure?(w.controller)
    w.host.buildVault = AppActions.shared.openSetup.map { open in { open(.vault) } }
    WindowRegistry.shared.show(w.window, kind: .guide)
    w.window.center()
    w.controller.start()
    return w
  }

  static var isOpen: Bool { current != nil }

  init(controller: OnboardingController) {
    self.controller = controller
    host = GuideWindowHost(controller: controller)
    window = SettingsPanelWindow(frame: NSRect(x: 0, y: 0, width: WindowTokens.frameWidth, height: 300))
    super.init()
    window.title = "modularOS"
    window.delegate = self
    let h = host
    window.contentView = SettingsHost(rootView: AnyView(GuideRoot(host: h, controller: controller)))
    window.install { k, editing in GuideKeys.route(k, editingText: editing, host: h) }
    host.close = { [weak self] in self?.window.close() }
    controller.closeWindow = { [weak self] in self?.window.close() }
  }

  func windowWillClose(_ notification: Notification) {
    controller.stop()
    if OnboardingWindow.current === self { OnboardingWindow.current = nil }
  }

  func windowDidChangeOcclusionState(_ notification: Notification) {
    controller.windowVisibility(window.occlusionState.contains(.visible) && !window.isMiniaturized)
  }
}

private struct GuideRoot: View {
  @ObservedObject var host: GuideWindowHost
  @ObservedObject var controller: OnboardingController
  var body: some View { OnboardingView(host: host) }
}
