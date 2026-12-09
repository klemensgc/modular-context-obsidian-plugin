// Głos widgetu do Glauki (WP-DESKTOP DT-8…DT-11; K0-82…K0-84): klej aplikacji nad logiką MOCore.
//   · mikrofon (DT-8): klik → `WidgetVoiceModel` → `VoiceBridge.widgetStart/Stop` (widget = trzeci właściciel jedynego
//     nagrania, `VoiceOwner.widget`; te same zgody, silniki i limit `maxMs`, `.deny` mikrofonu `WKWebView` bez zmian);
//     zdarzenia nagrania wracają tu przez `VoiceWidgetSink` zamiast do strony;
//   · Glauka (DT-9): tekst nagrania → `CommanderClient.plan` (`X-MC-Dock: 1`, bez `Origin`, bez ponawiania); akcje
//     close/watch wykonał już demon (Undo 5 s), `deliveries` i `spawn` czekają na klik w karcie;
//   · czytanie (DT-10): odpowiedź → `SpeechCoordinator` (`SpeechReader`); start nagrania ucisza syntezator i blokuje
//     mówienie do końca nagrania (R4); wyłącznik `speechEnabled` (Ustawienia, DT-19); komentarze Glauki nieczytane;
//   · dymek i karty (DT-11): `BubbleModel` + takt 250 ms, gdy dymek odlicza albo czeka na schowanie;
//   · głos (GLOS): `SpeechCoordinator` mówi przez `RoutedSpeech` — ElevenLabs (`ElevenLabsSpeaker`), gdy w pęku kluczy
//     jest klucz i w Ustawieniach wybrany głos z chmury (`cloudVoice`), inaczej i przy błędzie przed pierwszym dźwiękiem
//     najlepszy głos Apple (`SpeechReader`); „Test voice” (`testVoice`) i `keys.use` superagenta (`speakForSuperagent`,
//     klucz podany przez `KeysUseBridge` tylko na tę jedną wypowiedź).
//   · Glauka w rozmowie (WP-GLAUKA-ROZMOWA §7): `speakGlauka` czyta `glauka.say` w języku pytania silnikiem z
//     `replyVoice` (ElevenLabs / Mac / cisza; brak klucza → Mac + jednorazowa notka; 30 000 znaków ElevenLabs na dzień
//     roboczy → Mac + notka), `onGlaukaSpeechEnd(natural)` → nasłuch po odpowiedzi (FOLLOW); nagranie kapsuły ma
//     `AutoEndpoint` (cisza po mowie = stop, FOLLOW 6 s bez mowy = cichy koniec) — decyzje przez `onCapsuleEndpoint`.
// Język nagrania: `BoardWebConfig.language` (jak `__mo.lang` strony); język czytania: `commander.voice.language`
// z `GET /api/capabilities` (zapas: ten sam `BoardWebConfig.language`). Log tylko klasami (K0-32): nigdy tekst nagrania,
// odpowiedzi ani nazwy agentów. Wątek główny.
//
// Wpięcie (integrator, K0-29 — jeden pisarz `AppDelegate`): po `VoiceBridge.install()` i przed `AppUpdater.start` —
// `WidgetVoice.shared.install(port: AppConfig.paths.port)`; w `daemonStateChanged(.running)` —
// `WidgetVoice.shared.refreshDaemonInfo()`; widok rozwinięty (DT-6) rysuje `MicButton`/`DictationRow` z `mic` i woła
// `micClicked()`; stan odpowiedzi (`bubble`) rysuje lewa powierzchnia przy postaci (`GlaukaReplySurface`); widget
// chowany/wyłączony → `widgetHidden()`.
import AppKit
import MOCore
import SwiftUI

/// Nagranie widgetu w moście głosu (`VoiceBridge`); test podstawia atrapę zamiast mikrofonu i silnika rozpoznawania.
protocol WidgetVoiceBridge: AnyObject {
  func widgetStart(_ start: VoiceStart)
  func widgetStop(rid: String)
  func widgetCancel(rid: String)
  func widgetGone()
}

extension VoiceBridge: WidgetVoiceBridge {}

final class WidgetVoice: ObservableObject, VoiceWidgetSink, @unchecked Sendable {   // wyłącznie wątek główny
  static let shared = WidgetVoice()
  static let tickEvery: TimeInterval = 0.25

  @Published private(set) var mic = WidgetVoiceModel()
  @Published private(set) var bubble = BubbleModel()
  @Published private(set) var speaking = false
  /// Monit zgody macOS na ekranie (widget może się na ten czas schować).
  @Published private(set) var promptActive = false
  /// Chwila do odliczania „Undo” (odświeżana taktem).
  @Published private(set) var now: Double = Touch.now()
  /// Wynik „Test voice” (Ustawienia › Voice, onboarding „Better voice”).
  @Published private(set) var voiceTest: VoiceTestState = .idle

  /// Most nagrania; zdarzenia wracają przez `voiceEvent` (`VoiceWidgetSink`).
  var bridge: WidgetVoiceBridge = VoiceBridge.shared
  /// Słownik dla rozpoznawania (np. nazwy agentów z migawki DT-5). Domyślnie pusty.
  var context: () -> [String] = { [] }
  /// R2 (D2): nagranie z mikrofonu karty idzie do agenta (`POST /api/answer {id, text}`), nie do Glauki.
  private(set) var answerTarget: String?
  /// Id pytania widocznego przy starcie nagrania; jedzie z tekstem, żeby odpowiedź nie trafiła do nowszego pytania.
  private(set) var answerRequestId: String?
  /// Tekst z dyktowania dla agenta (ustawia integrator: `WidgetController.answerText`).
  var onAnswerText: ((_ agentId: String, _ requestId: String?, _ text: String) -> Void)?
  /// R3 W2 (addytywnie): nagranie z fali kapsuły Glauki idzie do rozmowy z personą (`GlaukaPetController`), nie do
  /// dymka komendanta. `capsuleTarget` trwa od startu nagrania do tekstu albo do końca bez tekstu.
  private(set) var capsuleTarget = false
  /// `rid` nagrania kapsuły (jedzie z tekstem, żeby rozmowa przyjęła tylko tekst nagrania, które sama zaczęła).
  private(set) var capsuleRid: String?
  var onCapsuleText: ((_ text: String, _ rid: String?) -> Void)?
  /// Nagranie kapsuły skończyło się bez tekstu: zdanie z notki mikrofonu („I didn't catch that.”).
  var onCapsuleFailed: ((String) -> Void)?
  /// Decyzja końca nagrania kapsuły z poziomów (`AutoEndpoint`): mowa usłyszana, stop po ciszy, cichy koniec FOLLOW.
  var onCapsuleEndpoint: ((AutoEndpoint.Decision) -> Void)?
  /// Kliknięte nagranie kapsuły: 3 s bez mowy (autopilot etap 1, projekt §4 w. 5).
  var onCapsuleNotHearing: (() -> Void)?
  private var endpoint: AutoEndpoint?
  /// Mowa odpowiedzi Glauki skończyła się: `natural` = sama (nie przerwana klikiem, nagraniem ani nową mową).
  var onGlaukaSpeechEnd: ((_ natural: Bool) -> Void)?
  /// Moduł mówi przez most `say` (WP-GLAUKA-ROZMOWA §7.3): koniec wypowiedzi modułu (`natural`).
  var onModuleSpeechEnd: ((_ natural: Bool) -> Void)?
  private enum SpeechOwner { case none, glauka, module }
  private var speechOwner: SpeechOwner = .none
  private var speechInterrupted = false
  /// Na tę jedną wypowiedź: głos Maca zamiast chmury (ustawienie, brak klucza, limit dzienny).
  private var forceMac = false
  private var noKeyNoted = false
  private var unreadableNoted = false
  private var dayCapNotedFor: String?

  private let reader = SpeechReader()
  private let cloud = ElevenLabsSpeaker()
  private let routed: RoutedSpeech
  let speech: SpeechCoordinator
  /// Klucz superagenta na jedną wypowiedź (`keys.use`); nil poza `speakForSuperagent`.
  private var oneShotKey: String?
  private var testing = false
  private var port = AppConfig.paths.port
  private var client = CommanderClient(poster: LocalDaemonPoster(port: AppConfig.paths.port))
  /// Autopilot etap 1 (projekt §4 w. 8): pytania z mikrofonu wiersza dyktowania też idą rozmową Glauki — własny wątek
  /// (`conversationId`, 20 min bez pytania = nowy), `persona:"glauka"`, `surface:"widget"`.
  private var dictationThread = GlaukaThread.newId()
  private var dictationAt: Double = 0
  private var ticker: Timer?
  private var installed = false

  private init() {
    routed = RoutedSpeech(apple: reader, cloud: cloud)
    speech = SpeechCoordinator(synth: routed, enabled: true, language: BoardWebConfig.language)
    routed.cloudKey = { [weak self] in
      if let k = self?.oneShotKey { return k }
      if self?.forceMac == true { return nil }
      return CloudVoiceKey.key(voicePlugin: WidgetVoice.voiceOn, cloudVoice: WidgetSettingsStore.app.value.cloudVoice) {
        AppKeys.shared.appKey(cloudVoice: true)
      }
    }
    routed.onFinish = { [weak self] in self?.speech.finished() }
    routed.onEngine = { [weak self] engine, failure in
      guard let self, self.testing else { return }
      self.voiceTest = engine == .cloud ? .playing(.cloud) : .fellBack(failure)
    }
    routed.log = { line in log("widget.\(line)") }
    cloud.log = { line in log("widget.\(line)") }
    reader.onFinish = { [weak self] in self?.speech.finished() }
    speech.onSpeakingChange = { [weak self] on in
      guard let self else { return }
      self.speaking = on
      guard !on else { return }
      let owner = self.speechOwner, natural = !self.speechInterrupted
      self.speechOwner = .none
      self.speechInterrupted = false
      switch owner {
      case .glauka: self.onGlaukaSpeechEnd?(natural)
      case .module: self.onModuleSpeechEnd?(natural)
      case .none: break
      }
    }
    speech.log = { line in log("widget.\(line)") }
  }

  /// Dodatek Voice włączony.
  static var voiceOn: Bool { Plugins.standard.isOn(.voice) }

  /// Głos wypowiedzi Glauki. Wybór ElevenLabs przy wyłączonym głosie z chmury (`cloudVoice`) mówi głosem Maca, bo
  /// klucza wtedy nie dostaje syntezator (`CloudVoiceKey`): trasa, licznik znaków i log mówią to samo.
  static func replyVoice(_ s: WidgetSettings, hasKey: Bool) -> ReplyVoice {
    let v = ReplyVoice.resolved(s.replyVoice, hasKey: hasKey, cloudVoice: s.cloudVoice)
    return v == .cloud && !s.cloudVoice ? .mac : v
  }

  /// Czytanie odpowiedzi na głos (Ustawienia › Voice, DT-19). Wyłączenie przerywa bieżącą wypowiedź.
  var speechEnabled: Bool {
    get { speech.enabled }
    set { speech.enabled = newValue }
  }

  /// Rejestracja w moście głosu i klient komendanta. Idempotentne.
  func install(port: Int) {
    self.port = port
    client = CommanderClient(poster: LocalDaemonPoster(port: port))
    VoiceBridge.shared.widgetSink = self
    if !installed { log("widget.voice gotowy") }
    installed = true
    refreshDaemonInfo()
  }

  /// Limit wiadomości i język czytania z `GET /api/capabilities` (po starcie demona i na żądanie).
  func refreshDaemonInfo() {
    LocalHTTP.shared.get(port: port, path: "/api/capabilities", timeoutMs: 2000) { [weak self] r in
      guard case let .response(200, body) = r else { return }
      let limit = CommanderClient.maxMessageChars(fromCapabilities: body)
      let lang = (try? APICapabilities.decode(body))?.commander?.voiceLanguage
      DispatchQueue.main.async {
        guard let self else { return }
        if let n = limit { self.client.maxMessageChars = n }
        self.speech.language = lang == "en" || lang == "pl" ? lang! : BoardWebConfig.language
      }
    }
  }

  // MARK: głos (GLOS)

  /// „Test voice”: jedno zdanie w języku czytania, także przy wyłączonym czytaniu odpowiedzi (nie w trakcie nagrania).
  func testVoice() {
    guard !speech.recording else { return }
    speech.stop()
    testing = true
    voiceTest = .idle
    let locale = SpeechPolicy.locale(forLanguage: speech.language)
    let voice = SpeechPolicy.chooseVoice(locale: locale, from: routed.voices, preferred: routed.defaultVoiceID(locale: locale))
    log("widget.voice-test")
    routed.speak(VoicePaneCopy.sample(language: speech.language), voiceID: voice?.id, locale: locale)
  }

  /// `keys.use speak` (superagent, przełącznik włączony — sprawdził `KeysUseBridge`): mów `text` kluczem `key` tylko
  /// tej wypowiedzi. Zwraca liczbę przeczytanych znaków (0 = nic).
  func speakForSuperagent(_ text: String, language: String?, key: String) -> Int {
    let before = speech.language
    if let l = language { speech.language = l }
    oneShotKey = key
    testing = false
    let ok = speech.say(text, source: .reply)
    oneShotKey = nil
    speech.language = before
    return ok ? SpeechPolicy.shorten(text).count : 0
  }

  // MARK: mikrofon (DT-8)

  /// Klik w mikrofon widgetu: pierwszy startuje, drugi kończy i wysyła (K0-82: bez skrótu klawiszowego).
  func micClicked() { micClicked(answerTo: nil) }

  /// R3 W2: fala kapsuły Glauki — pierwszy klik zaczyna nagrywanie dla rozmowy, drugi kończy i wysyła.
  /// false = klik niczego nie zaczyna ani nie kończy: mikrofon zajęty innym nagraniem (np. odpowiedzią do karty) albo
  /// jeszcze rozpoznaje poprzednie nagranie; tamto trwa, a rozmowa nie pokazuje nagrywania.
  @discardableResult
  func micClickedForCapsule(lang: String? = nil) -> Bool {
    guard mic.capsuleClickActs(ownsRecording: capsuleTarget) else { return false }
    let starting = mic.state == .idle
    if starting {
      answerTarget = nil
      capsuleTarget = true
      endpoint = AutoEndpoint(mode: .click)
    }
    let rid = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
    // Przełącznik PL/EN rozmowy (projekt §4 w. 6) zamiast stałego języka tablicy.
    run(mic.click(newRid: rid, lang: VoiceLocale(language: lang ?? BoardWebConfig.language), context: context()))
    if starting { capsuleRid = mic.rid }
    return true
  }

  /// WP-GLAUKA-ROZMOWA §7.1: nasłuch po odpowiedzi (FOLLOW) — nagranie bez kliknięcia, koniec po ciszy albo cichy
  /// koniec po 6 s bez mowy. false = mikrofon zajęty.
  @discardableResult
  func startFollowForCapsule(lang: String? = nil) -> Bool {
    guard mic.state == .idle else { return false }
    answerTarget = nil
    capsuleTarget = true
    endpoint = AutoEndpoint(mode: .follow)
    let rid = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
    run(mic.startAuto(newRid: rid, lang: VoiceLocale(language: lang ?? BoardWebConfig.language), context: context()))
    capsuleRid = mic.rid
    return true
  }

  /// R3 W2: kapsuła zamknięta w trakcie nagrania — nagranie anulowane bez wysyłki.
  func cancelCapsuleRecording() {
    guard capsuleTarget else { return }
    capsuleTarget = false
    capsuleRid = nil
    endpoint = nil
    run(mic.gone())
    bridge.widgetGone()
  }

  /// Klik w mikrofon karty (R2): start nagrania odpowiedzi dla `agentId`; drugi klik kończy i wysyła do agenta.
  /// Klik w trakcie nagrania (dowolny mikrofon) kończy bieżące nagranie, a cel zostaje ten z początku.
  func micClicked(answerTo agentId: String?, requestId: String? = nil) {
    if mic.state == .idle { answerTarget = agentId; answerRequestId = requestId }
    let rid = String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16))
    run(mic.click(newRid: rid, lang: VoiceLocale(language: BoardWebConfig.language), context: context()))
  }

  /// Widget schowany albo wyłączony: trwające nagranie anulowane, syntezator milknie, dymek znika.
  func widgetHidden() {
    run(mic.gone())
    bridge.widgetGone()
    speech.stop()
    speech.recordingEnded()
    bubble.dismiss()
    syncTicker()
  }

  func voiceEvent(_ event: VoiceHostEvent) {
    if capsuleTarget, case let .recording(level, ms) = event.event, event.rid == mic.rid, var e = endpoint {
      let d = e.sample(level: level, ms: ms)
      let deaf = e.checkHearing(ms: ms)
      endpoint = e
      if d != .keep { onCapsuleEndpoint?(d) }
      if deaf { onCapsuleNotHearing?() }
    }
    run(mic.receive(event))
  }

  // MARK: mowa Glauki (WP-GLAUKA-ROZMOWA §7.2)

  /// Przeczytaj krótką odpowiedź Glauki w języku rozmowy. Zwraca silnik i jednorazową notkę („Using Mac voice — …”).
  @discardableResult
  func speakGlauka(_ text: String, lang: String) -> (engine: ReplyVoiceRoute.Engine, note: String?) {
    // Bez dodatku Voice Glauka nie mówi i nie dotyka sejfu kluczy.
    guard Self.voiceOn else {
      log("widget.speech.say src=glauka engine=off chars=0")
      return (.off, nil)
    }
    let s = WidgetSettingsStore.app.value
    let key = AppKeys.shared.elevenlabs
    let voice = Self.replyVoice(s, hasKey: key.masked != nil)
    let short = SpeechPolicy.shorten(text)
    let chars = ElevenLabsTTS.cloudText(short).count
    let today = ElevenLabsBudget.workDay(Date())
    let route = ReplyVoiceRoute.decide(voice: voice, key: key, chars: chars, used: s.eleven.used(today: today))
    var note = self.note(route.note, today: today)
    guard route.engine != .off, !short.isEmpty else {
      log("widget.speech.say src=glauka engine=off chars=0")
      return (.off, note)
    }
    speechInterrupted = false
    testing = false
    forceMac = route.engine == .mac
    speechOwner = .glauka
    let ok = speech.say(short, source: .glauka, language: lang)
    forceMac = false
    if !ok { speechOwner = .none }
    let spoken = route.after(key: AppKeys.shared.elevenlabs)           // pierwszy odczyt klucza mógł właśnie odmówić
    if spoken.note != route.note, let n = self.note(spoken.note, today: today) { note = n }
    if ok, spoken.engine == .cloud {
      WidgetSettingsStore.app.update { $0.eleven = $0.eleven.adding(chars, today: today) }
    }
    log("widget.speech.say src=glauka engine=\(ok ? spoken.engine.rawValue : "off") chars=\(ok ? chars : 0)")
    return (ok ? spoken.engine : .off, note)
  }

  /// Jednorazowa notka przy mowie Glauki (brak klucza i nieczytelny klucz raz na sesję, limit raz na dzień roboczy).
  private func note(_ n: ReplyVoiceNote?, today: String) -> String? {
    switch n {
    case .noKey?:
      guard !noKeyNoted else { return nil }
      noKeyNoted = true
      log("widget.speech.cloud nokey")
    case .unreadable?:
      guard !unreadableNoted else { return nil }
      unreadableNoted = true
      log("widget.speech.cloud unreadable")
    case .dayCap?:
      guard dayCapNotedFor != today else { return nil }
      dayCapNotedFor = today
      log("widget.speech.cloud daycap")
    case nil:
      return nil
    }
    return n?.text
  }

  /// Most `say` modułu: te same zasady co mowa Glauki w widgecie (jeden `SpeechCoordinator`, nowa wypowiedź przerywa
  /// starą — także widgetu). Zwraca silnik albo nil (nic nie powiedziane).
  func speakForModule(_ text: String, lang: String) -> ReplyVoiceRoute.Engine? {
    let r = speakGlauka(text, lang: lang)
    guard r.engine != .off else { return nil }
    speechOwner = .module
    return r.engine
  }

  /// Klik w trakcie FOLLOW: nagranie trwa jako zwykłe (koniec drugim klikiem albo ciszą po mowie).
  func promoteCapsuleEndpoint() {
    guard capsuleTarget, endpoint?.mode == .follow else { return }
    endpoint = AutoEndpoint(mode: .click)
  }

  /// Ucisz mowę Glauki (głośnik, nowe nagranie, zamknięcie): koniec nie otwiera FOLLOW.
  func stopGlaukaSpeech() {
    guard speechOwner != .none || speaking else { return }
    speechInterrupted = true
    speech.stop()
  }

  func voicePrompt(active: Bool) {
    promptActive = active
  }

  private func run(_ actions: [WidgetVoiceAction]) {
    for a in actions {
      switch a {
      case .silenceSpeech:
        if speechOwner != .none { speechInterrupted = true }
        speech.recordingStarted()
        bubble.dismiss()
      case let .start(s):
        bridge.widgetStart(s)
      case let .stop(rid):
        bridge.widgetStop(rid: rid)
      case let .cancel(rid):
        bridge.widgetCancel(rid: rid)
      case let .ask(text, cut):
        if capsuleTarget {
          let rid = capsuleRid
          capsuleTarget = false
          capsuleRid = nil
          mic.answered()
          log("widget.capsule-dictated\(cut ? " too-long" : "")")
          onCapsuleText?(text, rid)
        } else if let t = answerTarget {
          answerTarget = nil
          mic.answered()
          log("widget.answer-dictated\(cut ? " too-long" : "")")
          onAnswerText?(t, answerRequestId, text)
        } else {
          ask(text, cutAtLimit: cut)
        }
      }
    }
    if mic.state == .idle { answerTarget = nil }
    if mic.state == .idle && capsuleTarget {
      capsuleTarget = false
      capsuleRid = nil
      endpoint = nil
      onCapsuleFailed?(mic.notice?.text ?? "I didn't catch that.")
    }
    if mic.state == .idle || mic.state == .thinking { endpoint = nil }
    if !mic.state.busy { speech.recordingEnded() }
  }

  // MARK: Glauka (DT-9)

  private func ask(_ text: String, cutAtLimit: Bool) {
    bubble.asking(now: Touch.now(), text: text)
    log("widget.ask\(cutAtLimit ? " too-long" : "")")
    let t0 = Touch.now()
    if dictationAt > 0, t0 - dictationAt > GlaukaThread.ttlMs { dictationThread = GlaukaThread.newId() }
    dictationAt = t0
    client.plan(text, conversationId: dictationThread, surface: "widget") { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        self.mic.answered()
        let t = Touch.now()
        switch r {
        case let .success(reply): self.apply(self.bubble.planned(reply, now: t))
        case let .failure(f):
          Telemetry.noteError(site: .glaukaPlan, class: Telemetry.errorClass(f))
          self.apply(self.bubble.planFailed(f, now: t))
        }
        self.syncTicker()
      }
    }
  }

  // MARK: dymek i karty (DT-11)

  func confirmCard(agentId: String? = nil) { apply(bubble.tapConfirm(now: Touch.now(), agentId: agentId)) }

  func parkCard() {
    bubble.tapPark(now: Touch.now())
    syncTicker()
  }

  func openCard() {
    bubble.tapOpen(now: Touch.now())
    syncTicker()
  }

  /// Poprawka słowami do wybranego szkicu (`⇥` → wiersz pytania → `↵ tell Glauka`): nowe pytanie do Glauki.
  func tellGlauka(_ text: String, about name: String?) {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    ask(name.map { "About the draft for \($0): \(t)" } ?? t, cutAtLimit: false)
  }

  func cancelCard() {
    bubble.tapCancel(now: Touch.now())
    syncTicker()
  }

  func undoClose() { apply(bubble.tapUndo(now: Touch.now())) }

  func dismissBubble() {
    bubble.dismiss()
    syncTicker()
  }

  /// Glauka bez Claude Code: dymek ze zdaniem i „Install Claude Code”; żadnego żądania do usługi.
  func showNeedsClaude() {
    bubble.needsClaude(now: Touch.now())
    log("glauka.needs-claude")
    syncTicker()
  }

  /// Klik w głośnik: cisza (dymek zostaje).
  func stopSpeaking() { speech.stop() }

  private func apply(_ effects: [BubbleEffect]) {
    for e in effects {
      switch e {
      case let .speak(text):
        testing = false
        speech.say(text, source: .reply)
      case let .send(planId):
        client.send(planId: planId) { [weak self] r in
          DispatchQueue.main.async { self?.done { $0.sent(r, now: $1) } }
        }
      case let .sendOne(planId, agentId):
        client.send(planId: planId, agentId: agentId) { [weak self] r in
          DispatchQueue.main.async { self?.done { $0.sent(r, now: $1) } }
        }
      case let .spawn(s):
        client.spawn(s) { [weak self] r in
          DispatchQueue.main.async { self?.done { $0.spawned(r, now: $1) } }
        }
      case let .undo(closeId):
        client.undo(closeId: closeId) { [weak self] r in
          DispatchQueue.main.async { self?.done { $0.undone(r, now: $1) } }
        }
      case let .log(line):
        log("widget.\(line)")
      }
    }
    syncTicker()
  }

  private func done(_ f: (inout BubbleModel, Double) -> [BubbleEffect]) {
    apply(f(&bubble, Touch.now()))
  }

  private func syncTicker() {
    now = Touch.now()
    guard bubble.needsTick else {
      ticker?.invalidate()
      ticker = nil
      return
    }
    guard ticker == nil else { return }
    let t = Timer(timeInterval: WidgetVoice.tickEvery, repeats: true) { [weak self] _ in
      guard let self else { return }
      let n = Touch.now()
      self.now = n
      self.bubble.tick(now: n)
      if !self.bubble.needsTick { self.syncTicker() }
    }
    RunLoop.main.add(t, forMode: .common)
    ticker = t
  }
}

// MARK: - widoki złożone (do wpięcia w panel widgetu, DT-4/DT-6)

/// Wiersz dyktowania w rozwiniętym widgecie (widoczny, gdy mikrofon nagrywa albo została notka).
struct WidgetDictation: View {
  @ObservedObject var voice: WidgetVoice = .shared

  var body: some View {
    DictationRow(model: voice.mic, onMic: { voice.micClicked() })
  }
}
