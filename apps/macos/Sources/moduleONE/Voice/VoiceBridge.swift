// Most głosu w aplikacji (D1 v2 §3.2–3.3, §7.7, §9.2, §10, §11; D1-01…D1-06, D1-25, D1-36, D1-43; K0-13, K0-14, K0-22,
// K0-22a, K0-29c, K0-30, K0-32; WP2-25 = WP5-11a; WP2-26 = WP5-11b). `VoiceBridge` = `BoardVoice` z WP2-24:
// `BoardBridge` przyjmuje `{voice:"start"|"stop"|"cancel"}` (gest i zaufany demon już sprawdzone, K0-31b) i woła
// `handle(_:from:info:)` na wątku głównym z bieżącym `__mo.voiceInfo`. Tutaj:
//   · automat `VoiceSession` (MOCore): jedno nagranie na aplikację, właściciel = (widok, `rid`), drugie `start` → `error:
//     "busy"`, „stop” → `state:"busy"` i tekst albo `nothing-heard` (bramka ciszy), limit `maxMs` z wynikiem i `too-long`,
//     `cancel` i zniknięcie widoku bez wyniku, odłączenie modułu → `error:"disconnected"` do okna Maca; efekty automatu
//     wykonywane tutaj: zdarzenia `__moVoice` przez `BoardBridge.shared.send(event.script, to: view)`, polecenia dla
//     silnika, linie logu; takt `tick` co 250 ms, póki coś trwa;
//   · silnik: `VoiceEnginePlan.make` (druga bramka K0-22 w chwili startu: `sf-server` tylko przy zgodzie, whisper tylko
//     pod lokalnym adresem demona) → `VoiceEngines.make` → `DictationEngine` (macOS 26, WP2-26) / `SFEngine` /
//     `WhisperDaemonEngine`; na macOS 26 `settings.dictationAsset = nil`, więc stan zasobu `DictationTranscriber`
//     bierze `Permissions` z `AssetInventory` (`installed` → `dictation`, `supported` → łańcuch dalej, a bez
//     zapasu `model-missing`; pobranie: `VoiceAssets`, Stan „Pobierz model mowy”); przed macOS 26 — `unknown`;
//   · ustawienia (`settings` → `Permissions.voiceEnv`): `GET /api/config` (`voice.backend`, `voice.appleServerConsent`;
//     `X-MC-Dock: 1`, peer guard fail-closed K0-14) i `GET /api/capabilities` (`commander.transcriptionWav`,
//     `commander.voice.backend` jako zapas) → `VoiceDaemonSettings.from` (nieudany odczyt `/api/config` = brak zgody,
//     fail-closed); przy wpięciu, po każdym `running` demona, co 60 s (demon nieosiągalny — co 10 s) i na żądanie
//     (`refreshSettings`, np. po `POST /api/config` z kreatora; żądanie w trakcie odczytu = powtórka zaraz po nim); do
//     pierwszego odczytu `/api/capabilities` `__mo.voiceInfo` bez powodów z wartości domyślnych (`settingsUnread`);
//     zmiana → `BoardWebConfig.refreshCaps()` (`__mo` i `__moCaps` w obu widokach); cofnięta zgoda w trakcie nagrania
//     `sf-server` → nagranie przerwane z `server-consent-missing`;
//   · zgody przy pierwszym nagraniu (D1 §10; kreator może zapytać wcześniej): Mikrofon jeszcze nie pytany (i
//     Rozpoznawanie mowy dla silników SF; dla `dictation` tylko przy `VoiceLogic.dictationNeedsSpeechAccess`, H-D1-15)
//     → monit przez `Permissions.request`, panel modułu schowany na ten czas
//     (K0-30, jak `{perm:"open"}`); start czeka na odpowiedź poza automatem (limit uzbrajania 5 s nie liczy czasu
//     monitu); „stop” w tym czasie → `nothing-heard`, „cancel” → bez wyniku. Bez `NSMicrophoneUsageDescription`
//     w `Info.plist` (binarka z `.build/`) i bez zgody → `mic-denied` bez dotykania mikrofonu (TCC zakończyłby proces);
//   · mikrofon zajęty dyktowaniem trybu Pulpit (`Dyktowanie.stan`: zgoda, start, nagrywanie) → `error:"busy"`.
// Mikrofon WKWebView zostaje `.deny` (K0-22a, `BoardWebConfig`): dźwięk nagrywa wyłącznie aplikacja. Dźwięk opuszcza
// Maca wyłącznie przez `sf-server` i tylko przy `voice.appleServerConsent == true`. Log tylko klasami (K0-32):
// `voice.start engine=…`, `voice.error <kod>`, silnik, kody, liczby — nigdy tekst rozpoznania, słownik ani dźwięk;
// po każdym zakończonym nagraniu jedna linia `voice.diag` (`VoiceDiagnostics`: klasa końca, silnik, seria błędów).
//
// Widget przy wcięciu (WP-DESKTOP DT-8, K0-82): trzeci właściciel nagrania obok modułu i okna Maca (`VoiceOwner.widget`,
// `BoardSurface` bez zmian). Wejście: `widgetStart`/`widgetStop`/`widgetCancel`/`widgetGone` (klik w mikrofon widgetu,
// bez skrótu i bez gestu strony); zdarzenia nagrania idą do `widgetSink` (`WidgetVoice`) zamiast do `WKWebView`. Te
// same zgody, silniki, limit `maxMs`, bramka ciszy i `busy` co dla tablicy; odłączenie modułu nie dotyka nagrania widgetu.
//
// Wpięcie (`AppDelegate`, kolejka pliku … → 20 → 25 → …): `startModule()` po `ScreenShot.install()` —
// `VoiceBridge.install()`; `daemonStateChanged(_:)` przy `running` — `VoiceBridge.shared.refreshSettings()`.
import Cocoa
import MOCore

/// Silnik rozpoznawania (D1 §3.3 `VoiceEngine`). Zamiast `async throws` z D1 — wywołania na wątku głównym i wejścia
/// automatu przez `sink`: `engineStarted` (pierwszy bufor), `audio`, `partial`, `result`, `failed` — tak jak je
/// przyjmuje `VoiceSession`. Po `cancel` silnik milczy.
protocol VoiceEngine: AnyObject {
  var kind: VoiceEngineKind { get }
  /// Start nagrania i rozpoznawania (`VoiceEngineCommand.start`).
  func start(locale: VoiceLocale, context: [String])
  /// Koniec nagrania, tekst przez `sink(.result)` (`VoiceEngineCommand.finish`).
  func finish()
  /// Przerwanie bez wyniku (`VoiceEngineCommand.cancel`); wielokrotne bez szkody.
  func cancel()
}

/// Fabryka silników i ich stan w tej wersji aplikacji.
enum VoiceEngines {
  /// `DictationEngine` (WP2-26, `@available(macOS 26, *)`) jest w tym systemie. Przed macOS 26 false:
  /// `BoardVoiceSettings.dictationAsset = .unknown`, `VoiceEnginePlan.dictation` → `no-engine`.
  static var dictationReady: Bool { VoiceAssets.supported }

  /// `POST /api/commander/transcribe` demona strony tablicy; nil, gdy strona nie jest na hoście lokalnym (dźwięk nie
  /// idzie zwykłym HTTP poza Maca).
  static var whisperAddress: URL? {
    let o = BoardWebConfig.origin
    return URL(string: "\(o.scheme)://\(o.host):\(o.port)").flatMap { adresTranskrypcji(strona: $0) }
  }

  /// Silnik dla planu (nil = brak silnika: `refused` albo nie w tej wersji).
  static func make(_ plan: VoiceEnginePlan, sink: @escaping (VoiceInput) -> Void) -> VoiceEngine? {
    switch plan {
    case .dictation:
      if #available(macOS 26, *) { return DictationEngine(sink: sink) }
      return nil
    case let .speech(onDevice):
      return SFEngine(onDevice: onDevice, sink: sink)
    case .whisperDaemon:
      return whisperAddress.map { WhisperDaemonEngine(address: $0, sink: sink) }
    case .refused:
      return nil
    }
  }

  /// Klasa przerwania nagrywarki do logu.
  static func describe(_ b: Recorder.Broken) -> String {
    switch b {
    case .inputGone: return "wejście zniknęło"
    case let .tooManyChanges(n): return "\(n) zmian wejścia"
    case let .restartFailed(why): return "restart: \(why)"
    }
  }

  /// Klasa wejścia automatu do logu (bez tekstu).
  static func describe(_ i: VoiceInput?) -> String {
    switch i {
    case .result?: return "tekst"
    case let .failed(code)?: return code.rawValue
    case nil: return "anulowane"
    default: return "inne"
    }
  }
}

/// Odbiorca zdarzeń nagrania, którego właścicielem jest widget (`WidgetVoice`, DT-8). Wywołania na wątku głównym.
protocol VoiceWidgetSink: AnyObject {
  /// Zdarzenie automatu dla nagrania widgetu (te same wartości co `__moVoice` strony).
  func voiceEvent(_ event: VoiceHostEvent)
  /// Monit zgody macOS przed nagraniem widgetu: `true` — monit na ekranie (widget może się schować), `false` — po nim.
  func voicePrompt(active: Bool)
}

final class VoiceBridge: BoardVoice {
  static let shared = VoiceBridge()

  /// Odczyt ustawień: co 60 s (D1 §3.2), demon nieosiągalny — co 10 s.
  static let settingsEvery: TimeInterval = 60
  static let settingsRetry: TimeInterval = 10
  /// Takt automatu, póki coś trwa (limity `maxMs`, uzbrajania i kończenia).
  static let tickEvery: TimeInterval = 0.25

  /// Most głosu w `BoardBridge` (`__mo.voice` z `VoiceInfo.make`, `{voice}` → tutaj) i pierwszy odczyt ustawień.
  /// Idempotentne.
  static func install() {
    guard BoardBridge.shared.voice !== shared else { return }
    BoardBridge.shared.voice = shared
    let ps = Permissions.shared
    log("głos: most głosu gotowy (Mikrofon \(ps.micAccess().rawValue), Rozpoznawanie mowy \(ps.speechAccess().rawValue))")
    shared.refreshSettings()
  }

  /// Ostatnie ustawienia z demona (na starcie — domyślne K0-13).
  private(set) var daemon = VoiceDaemonSettings.defaults

  var settings: BoardVoiceSettings {
    BoardVoiceSettings(backend: daemon.backend, serverConsent: daemon.serverConsent,
                       whisperOnDaemon: daemon.whisperOnDaemon && VoiceEngines.whisperAddress != nil,
                       dictationAsset: VoiceEngines.dictationReady ? nil : .unknown, daemonRead: daemonRead)
  }

  /// Start czekający na monit zgody (poza automatem).
  private struct Pending {
    let start: VoiceStart
    let view: VoiceOwner
    let token: UUID
  }

  /// Widget jako właściciel nagrania (DT-8); słaby — widget wyłączony = zdarzenia pomijane.
  weak var widgetSink: VoiceWidgetSink?
  /// WP-GLAUKA-ROZMOWA §7.3: nagranie modułu z `auto:true` (nasłuch po odpowiedzi) — koniec po ciszy liczy host
  /// (`AutoEndpoint`): mowa i cisza 1,2 s = stop, 6 s bez mowy = cichy koniec (`onModuleAutoEnd(quiet: true)`).
  private var autoRid: String?
  private var autoEndpoint: AutoEndpoint?
  var onModuleAutoEnd: ((_ quiet: Bool) -> Void)?

  private var session = VoiceSession(now: { Touch.now() })
  private var diagnostics = VoiceDiagnostics()
  private var engine: VoiceEngine?
  /// Galeria 1A: rodzaj silnika bieżącego nagrania (Look rozpoznaje z niego, czy będą wyniki częściowe).
  var activeEngineKind: VoiceEngineKind? { engine?.kind }
  /// Numer silnika: wejścia od silnika wcześniejszego niż bieżący są pomijane.
  private var engineID = 0
  private var pending: Pending?
  private var ticker: Timer?
  private var settingsTimer: Timer?
  private var fetching = false
  /// Żądanie odczytu w trakcie odczytu (np. `running` demona): powtórka zaraz po bieżącym, nie za 60 s.
  private var refetch = false
  /// Pierwszy odczyt `/api/capabilities` za nami (`BoardVoiceSettings.daemonRead`).
  private var daemonRead = false
  /// Ostatni odczyt `/api/config` się udał (log tylko przy zmianie).
  private var configReadable: Bool?

  private init() {}

  // MARK: BoardVoice

  func handle(_ command: VoiceCommand, from view: BoardSurface, info: VoiceInfo) {
    handle(command, owner: .board(view), info: info)
  }

  func viewGone(_ view: BoardSurface, disconnected: Bool) {
    gone(.board(view), disconnected: disconnected)
  }

  // MARK: widget (DT-8)

  /// Klik w mikrofon widgetu: start nagrania (`info` = to samo `voiceInfo` co strony, `BoardWebConfig.capsNow()`).
  func widgetStart(_ start: VoiceStart) {
    handle(.start(start), owner: .widget, info: BoardWebConfig.capsNow().voice)
  }

  /// Drugi klik: koniec nagrania → tekst albo `nothing-heard`.
  func widgetStop(rid: String) {
    handle(.stop(rid: rid), owner: .widget, info: BoardWebConfig.capsNow().voice)
  }

  /// Nagranie widgetu wyrzucone bez wyniku (np. widget wyłączony w trakcie).
  func widgetCancel(rid: String) {
    handle(.cancel(rid: rid), owner: .widget, info: BoardWebConfig.capsNow().voice)
  }

  /// Widget zniknął (wyłączony, ekran bez wcięcia): trwające nagranie widgetu anulowane bez wyniku.
  func widgetGone() {
    gone(.widget, disconnected: false)
  }

  // MARK: wejście wspólne

  private func handle(_ command: VoiceCommand, owner view: VoiceOwner, info: VoiceInfo) {
    switch command {
    case let .start(s):
      if case .board(.module) = view {
        autoRid = s.auto ? s.rid : nil
        autoEndpoint = s.auto ? AutoEndpoint(mode: .follow) : nil
      }
      if let p = pending {
        if p.view == view && p.start.rid == s.rid { log("voice.ignore start"); return }
        reply(s, to: view, .error(.busy))
        log("voice.error busy (monit zgody w toku)")
        return
      }
      if session.phase == .idle {
        if VoiceBridge.pulpitRecording {
          reply(s, to: view, .error(.busy))
          log("voice.error busy (dyktowanie Pulpitu)")
          return
        }
        if info.usable, let kind = info.engine {
          guard let asks = prompts(for: kind, view: view, start: s) else { return }
          if !asks.isEmpty { askThenStart(s, from: view, asks: asks); return }
        }
      }
      feed(.start(s, from: view, info: info))
    case let .stop(rid):
      if let p = pending, p.view == view, p.start.rid == rid {
        pending = nil
        reply(p.start, to: view, .error(.nothingHeard))
        log("voice.error nothing-heard (stop w trakcie monitu zgody)")
        return
      }
      feed(.stop(rid: rid, from: view))
    case let .cancel(rid):
      if let p = pending, p.view == view, p.start.rid == rid {
        pending = nil
        log("voice.cancel (w trakcie monitu zgody)")
        return
      }
      feed(.cancel(rid: rid, from: view))
    }
  }

  private func gone(_ view: VoiceOwner, disconnected: Bool) {
    if let p = pending, p.view == view {
      pending = nil
      log("voice.cancel view-gone (w trakcie monitu zgody)")
    }
    feed(.viewGone(view, disconnected: disconnected))
  }

  // MARK: automat

  private func feed(_ input: VoiceInput) {
    let take = session.phase.take
    let effects = session.handle(input)
    // Koniec nagrania ustalony przed wykonaniem efektów: zdarzenie do widgetu może od razu zacząć następne nagranie.
    let ended = take != nil && session.phase == .idle
    for effect in effects { apply(effect) }
    if ended, let t = take {
      log(diagnostics.ended(engine: t.engine, effects: effects, startedAt: t.startedAt, now: Touch.now()))
    }
    if session.phase == .idle, let e = engine {           // wynik oddany albo nagranie przerwane: silnik zwolniony
      engine = nil
      e.cancel()
    }
    syncTicker()
  }

  private func apply(_ effect: VoiceEffect) {
    switch effect {
    case let .send(owner, event):
      deliver(event, to: owner)
    case let .engine(.start(kind, locale, context)):
      startEngine(kind, locale: locale, context: context)
    case .engine(.finish):
      engine?.finish()
    case .engine(.cancel):
      engine?.cancel()
      engine = nil
    case let .log(line):
      log(line)
    }
  }

  private func startEngine(_ kind: VoiceEngineKind, locale: VoiceLocale, context: [String]) {
    engine?.cancel()
    engine = nil
    engineID += 1
    let id = engineID
    let plan = VoiceEnginePlan.make(kind, serverConsent: daemon.serverConsent, dictationReady: VoiceEngines.dictationReady,
                                    localDaemon: VoiceEngines.whisperAddress != nil)
    // Wejścia silnika zawsze przez kolejkę główną: także błąd zgłoszony jeszcze w `start` trafia do automatu po
    // wykonaniu bieżących efektów, nie w ich środku.
    let sink: (VoiceInput) -> Void = { [weak self] input in
      DispatchQueue.main.async {
        guard let self, self.engineID == id, self.engine != nil else { return }
        self.feed(input)
      }
    }
    guard let e = VoiceEngines.make(plan, sink: sink) else {
      let code: VoiceErrorCode
      if case let .refused(c) = plan { code = c } else { code = .noEngine }
      log("voice.engine \(kind.rawValue) nie ruszył → \(code.rawValue)")
      DispatchQueue.main.async { [weak self] in
        guard let self, self.engineID == id else { return }
        self.feed(.failed(code))
      }
      return
    }
    if plan.leavesMac { log("voice.engine sf-server — nagranie do serwerów Apple (appleServerConsent)") }
    engine = e
    e.start(locale: locale, context: context)
  }

  private func syncTicker() {
    if session.phase == .idle {
      ticker?.invalidate()
      ticker = nil
      return
    }
    guard ticker == nil else { return }
    let t = Timer(timeInterval: VoiceBridge.tickEvery, repeats: true) { [weak self] _ in self?.feed(.tick) }
    RunLoop.main.add(t, forMode: .common)
    ticker = t
  }

  private func reply(_ s: VoiceStart, to view: VoiceOwner, _ event: VoiceEvent) {
    deliver(VoiceHostEvent(rid: s.rid, which: s.which, event: event), to: view)
  }

  /// Zdarzenie do właściciela: strona tablicy (`__moVoice`) albo widget (natywnie, bez `WKWebView`).
  private func deliver(_ event: VoiceHostEvent, to owner: VoiceOwner) {
    if case .board(.module) = owner, event.rid == autoRid { autoStep(event) }
    switch owner {
    case let .board(surface):
      BoardBridge.shared.send(event.script, to: surface)
    case .widget:
      widgetSink?.voiceEvent(event)
    }
  }

  /// Nagranie FOLLOW modułu: poziomy → stop po ciszy albo cichy koniec; koniec nagrania czyści stan.
  private func autoStep(_ event: VoiceHostEvent) {
    guard let rid = autoRid else { return }
    switch event.event {
    case let .recording(level, ms):
      guard var e = autoEndpoint else { return }
      let d = e.sample(level: level, ms: ms)
      autoEndpoint = e
      switch d {
      case .stop:
        log("voice.auto stop")
        DispatchQueue.main.async { self.handle(.stop(rid: rid), owner: .board(.module), info: BoardWebConfig.capsNow().voice) }
      case .quiet:
        log("voice.auto quiet")
        autoRid = nil
        autoEndpoint = nil
        onModuleAutoEnd?(true)
        DispatchQueue.main.async { self.handle(.cancel(rid: rid), owner: .board(.module), info: BoardWebConfig.capsNow().voice) }
      case .heard, .keep:
        break
      }
    case .text, .error, .idle:
      autoRid = nil
      autoEndpoint = nil
      onModuleAutoEnd?(false)
    default:
      break
    }
  }

  // MARK: zgody (D1 §10, K0-30)

  /// Monity potrzebne przed nagraniem silnikiem `kind`: Mikrofon jeszcze nie pytany, Rozpoznawanie mowy dla SF
  /// (i dla `dictation`, jeśli H-D1-15 okaże się fałszywa).
  /// nil = start odrzucony tutaj (odpowiedź już poszła): Mikrofon nie pytany, a `Info.plist` bez opisu.
  private func prompts(for kind: VoiceEngineKind, view: VoiceOwner, start s: VoiceStart) -> [Permission]? {
    let ps = Permissions.shared
    var out: [Permission] = []
    if ps.status(.microphone) == .notDetermined {
      guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
        reply(s, to: view, .error(.micDenied))
        log("voice.error mic-denied (brak NSMicrophoneUsageDescription w Info.plist — mikrofon nietknięty)")
        return nil
      }
      out.append(.microphone)
    }
    let needsSpeech = kind == .sfDevice || kind == .sfServer || (kind == .dictation && VoiceLogic.dictationNeedsSpeechAccess)
    if needsSpeech && ps.status(.speechRecognition) == .notDetermined {
      out.append(.speechRecognition)
    }
    return out
  }

  /// Monity po kolei, panel modułu schowany do ich końca; potem start z bieżącym `voiceInfo` (odmowa → automat
  /// odpowie `mic-denied` / `speech-denied` albo wybierze kolejny silnik łańcucha).
  private func askThenStart(_ s: VoiceStart, from view: VoiceOwner, asks: [Permission]) {
    let p = Pending(start: s, view: view, token: UUID())
    pending = p
    log("voice.perm monit \(asks.map(\.rawValue).joined(separator: "+")) (\(view.name))")
    ModuleBoardController.shared.suspendForSystemSettings()
    if view == .widget { widgetSink?.voicePrompt(active: true) }
    VoiceBridge.request(asks[...]) { [weak self] in
      ModuleBoardController.shared.resumeAfterSystemSettings(reason: "monit zamknięty")
      if view == .widget { self?.widgetSink?.voicePrompt(active: false) }
      BoardWebConfig.refreshCaps()
      guard let self, self.pending?.token == p.token else { return }
      self.pending = nil
      self.feed(.start(s, from: view, info: BoardWebConfig.capsNow().voice))
    }
  }

  private static func request(_ asks: ArraySlice<Permission>, done: @escaping () -> Void) {
    guard let first = asks.first else { done(); return }
    Permissions.shared.request(first) { st in
      log("voice.perm \(first.rawValue) — \(st.rawValue)")
      request(asks.dropFirst(), done: done)
    }
  }

  /// Dyktowanie trybu Pulpit trzyma mikrofon (zgoda, start, nagrywanie).
  private static var pulpitRecording: Bool {
    let s = Dyktowanie.stan
    return s == .czekaNaZgode || s == .uruchamia || s == .nagrywa
  }

  // MARK: ustawienia z demona (K0-13, K0-14; D1 §3.2)

  /// Odczyt `GET /api/config` i `GET /api/capabilities` teraz (jeden naraz — żądanie w trakcie odczytu = powtórka
  /// zaraz po nim); następny za 60 s (10 s bez demona).
  func refreshSettings() {
    guard !fetching else { refetch = true; return }
    fetching = true
    settingsTimer?.invalidate()
    settingsTimer = nil
    let port = BoardWebConfig.origin.port
    let group = DispatchGroup()
    let lock = NSLock()
    var config: DaemonConfigView?
    var caps: APICapabilities?
    func body(_ r: LocalHTTPResult) -> Data? {
      if case let .response(200, b) = r, b.count <= LocalHTTP.maxBody { return b }
      return nil
    }
    group.enter()
    LocalHTTP.shared.get(port: port, path: "/api/config", headers: ["X-MC-Dock": "1"], timeoutMs: 5000) { r in
      let v = body(r).flatMap { try? DaemonConfigView.decode($0) }
      lock.lock(); config = v; lock.unlock()
      group.leave()
    }
    group.enter()
    LocalHTTP.shared.get(port: port, path: "/api/capabilities", timeoutMs: 2000) { r in
      let v = body(r).flatMap { try? APICapabilities.decode($0) }
      lock.lock(); caps = v; lock.unlock()
      group.leave()
    }
    group.notify(queue: .main) { [weak self] in
      lock.lock(); let c = config, k = caps; lock.unlock()
      self?.settingsRead(config: c, capabilities: k)
    }
  }

  private func settingsRead(config: DaemonConfigView?, capabilities: APICapabilities?) {
    fetching = false
    let next = VoiceDaemonSettings.from(config: config, capabilities: capabilities, previous: daemon)
    if capabilities != nil, configReadable != (config != nil) {
      configReadable = config != nil
      if config == nil { log("głos: /api/config bez odpowiedzi 200 — zgoda serwerów Apple: nie (fail-closed, K0-14)") }
    }
    let firstRead = capabilities != nil && !daemonRead
    if firstRead { daemonRead = true }
    if next != daemon || firstRead {
      daemon = next
      log("głos: ustawienia — backend \(next.backend.rawValue), zgoda serwerów Apple \(next.serverConsent ? "tak" : "nie"), "
          + "whisper w demonie \(next.whisperOnDaemon ? "tak" : "nie")")
      BoardWebConfig.refreshCaps()
      if engine?.kind == .sfServer && !next.serverConsent {
        log("voice.engine sf-server — zgoda cofnięta (albo nieodczytana) w trakcie nagrania")
        feed(.failed(.serverConsentMissing))
      }
    }
    if refetch {
      refetch = false
      refreshSettings()
      return
    }
    let every = capabilities == nil ? VoiceBridge.settingsRetry : VoiceBridge.settingsEvery
    let t = Timer(timeInterval: every, repeats: false) { [weak self] _ in self?.refreshSettings() }
    RunLoop.main.add(t, forMode: .common)
    settingsTimer = t
  }
}
