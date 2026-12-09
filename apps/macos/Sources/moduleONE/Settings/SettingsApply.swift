// Zmiany ustawień aplikacji niezależne od okna Ustawień: jedna funkcja na ustawienie, wołana przez okno
// (`SettingsController.actions`) i przez każdego innego wykonawcę zmian (polecenie `modularos`). Okno trzyma tylko
// stan widoku: zmianę pokazuje od razu, a po odpowiedzi przyjmuje wynik z domknięcia albo wraca do poprzedniej
// wartości. Skutki uboczne idą razem z funkcją:
//   · dodatki: `Plugins.set`, log, okablowanie dodatku (`SettingsController.wirePlugin`: Phone, Multiplayer, Secrets,
//     Codex),
//   · `widget-settings.json` (`WidgetSettingsStore`): obserwatorzy pliku przenoszą zmianę na żywe obiekty; ukrycie
//     Glauki przy udostępnianiu ekranu przestawia też okna (`GlaukaShareGuard`),
//   · usługa: `POST /api/settings` (komentarze i dziennik Glauki, kropki, reguły powiadomień), `POST /api/config`
//     (język, imię, automatyczna zgoda na odczyty), `POST /api/glauka/models`, `POST /api/superagent/settings`;
//     nagłówek `X-MC-Dock: 1`. Po zapisanym języku przełącza się język aplikacji (`L10n`, tablica, głos), także bez
//     otwartego okna; imię przechodzi `SettingsPatch.ownerName` (zła wartość nie wychodzi z aplikacji),
//   · aktualizacja (`GitUpdater`), raporty (`TelemetryWiring`), tryb i dźwięki (`AppModeWiring`), start przy
//     logowaniu (`Permissions`), przypięci (`StatusMenu`), model mowy (`VoiceAssets.install`).
// Po każdej zmianie potwierdzonej przez warstwę pod spodem obserwatorzy (`observe`) dostają `SettingsApplied`, więc
// otwarte okno pokazuje zmianę z zewnątrz od razu. Plik widgetu ma własnych obserwatorów, a stan dodatków okno czyta
// też co sekundę. Log tylko klasami, bez imion i wartości tekstowych. Tylko wątek główny: wspólny egzemplarz
// (`shared`, okno aplikacji i polecenie `modularos`) sprawdza to `dispatchPrecondition` przy każdej zmianie; wykonawca
// ramek host.sock przechodzi na wątek główny przed wywołaniem.
// Aktualizacja i restart (`updateButton`, `updateGoBack`, `restartForMode`) pokazują monity albo restartują
// aplikację: wołają je gesty człowieka w oknie, a polecenie tylko po kliknięciu pytania aplikacji (klasa z listy).
import AppKit
import MOCore

/// Zmiana zastosowana przez `SettingsApply` (wartość po potwierdzeniu, nie prośba).
enum SettingsApplied {
  case plugin(PluginID, Bool)
  case glauka(Bool)
  case journal(Bool)
  case terminalAppSend(Bool)
  case language(String)
  case ownerName(String)
  case autoApproveReads(Bool)
  case dots(WidgetDotsSetting)
  case notifications(NotificationRules)
  case neverSendImages(Bool)
  case loginItem(Bool)
  case superagent(SuperagentSettings)
  case models(ModelsSnapshot)
  case speechModel
}

/// Stan modelu mowy dla języka aplikacji: zasób systemu i ostatnie pobieranie.
struct SpeechModelState: Equatable {
  var asset: AssetState
  var download: SpeechModelDownload

  /// „Download” ma sens: zasób do pobrania i nic się teraz nie pobiera (także po nieudanej próbie).
  var canDownload: Bool {
    guard asset == .supported else { return false }
    if case .running = download { return false }
    return true
  }
}

/// Odpowiedź usługi na zapis (nil = usługa nie odpowiedziała).
struct SettingsPostResult {
  var status: Int?
  var body: Data
  var ok: Bool { status == 200 }
}

/// Wynik zapisu imienia.
enum OwnerNameResult: Equatable {
  case saved(String)
  /// Usługa odmówiła; `badName` = odpowiedź 400 (zła wartość).
  case refused(badName: Bool)
}

final class SettingsApply {
  static let shared = SettingsApply()

  let store: WidgetSettingsStore
  let plugins: Plugins
  var port: () -> Int = { AppConfig.paths.port }
  /// Zapis do usługi (testy podmieniają; domyślnie `LocalHTTP` na porcie usługi z nagłówkiem `X-MC-Dock`).
  var poster: ((String, Data, @escaping (Int?, Data) -> Void) -> Void)?
  /// Okablowanie dodatku po przełączeniu (testy podmieniają na zapis wywołań).
  var pluginWiring: (PluginID) -> Void = SettingsController.wirePlugin
  /// Okna Glauki przy udostępnianiu ekranu.
  var shareGuard: (Bool) -> Void = { GlaukaShareGuard.shared.apply(hide: $0) }
  /// Przełączenie języka aplikacji po zapisie w usłudze.
  var appLanguage: (String) -> Void = SettingsApply.switchAppLanguage
  /// Gest zgody na raporty.
  var reportsGesture: (Bool) -> Void = { _ = TelemetryWiring.shared.client?.setByGesture($0) }
  /// Język i stan modelu mowy, pobranie (testy podmieniają; domyślnie `VoiceAssets`).
  var speechLocale: () -> VoiceLocale = { VoiceLocale(language: BoardWebConfig.language) }
  var speechStatus: (VoiceLocale) -> SpeechModelState = { l in
    SpeechModelState(asset: VoiceAssets.shared.status(l), download: VoiceAssets.shared.download(l))
  }
  var speechInstall: (VoiceLocale) -> Void = { VoiceAssets.shared.install($0) }

  private var observers: [UUID: (SettingsApplied) -> Void] = [:]

  init(store: WidgetSettingsStore = .app, plugins: Plugins? = nil) {
    self.store = store
    self.plugins = plugins ?? Plugins(storage: UserDefaults.standard, widget: store, codexDetected: Plugins.detectCodex)
  }

  // MARK: obserwatorzy

  func observe(_ f: @escaping (SettingsApplied) -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }

  private func changed(_ c: SettingsApplied) {
    onMain()
    for f in observers.values { f(c) }
  }

  /// Wspólny egzemplarz tylko na wątku głównym (egzemplarze testów z własnym plikiem żyją w swoim wątku).
  private func onMain() {
    guard self === SettingsApply.shared, !TestRun.isActive else { return }
    dispatchPrecondition(condition: .onQueue(.main))
  }

  // MARK: dodatki

  /// Przełącznik dodatku: zapis od razu i okablowanie dodatku (`wire`, domyślnie `pluginWiring`).
  func setPlugin(_ id: PluginID, _ on: Bool, wire: ((PluginID) -> Void)? = nil) {
    onMain()
    plugins.set(id, on)
    log("settings.plugin \(id.rawValue) \(on ? 1 : 0)")
    (wire ?? pluginWiring)(id)
    changed(.plugin(id, plugins.isOn(id)))
  }

  // MARK: widget-settings.json

  func setWidget(_ on: Bool) {
    onMain()
    store.update { $0.widgetEnabled = on }; log("settings.widget \(on ? 1 : 0)")
  }

  func setGlaukaCharacter(_ on: Bool) {
    onMain()
    store.update { $0.glaukaCharacter = on }
    log("settings.glaukaCharacter \(on ? 1 : 0)")
  }

  func setDrumTab(_ on: Bool) {
    onMain()
    store.update { $0.drumTab = on }
    log("settings.drumTab \(on ? 1 : 0)")
  }

  /// Ukrycie Glauki przy udostępnianiu ekranu: plik i od razu otwarte okna Glauki.
  func setHideFromCapture(_ on: Bool) {
    onMain()
    store.update { $0.hideGlaukaFromCapture = on }
    shareGuard(on)
    log("settings.hideGlaukaFromCapture \(on ? 1 : 0)")
  }

  func setLookHotkey(_ hk: GlaukaHotkey?) {
    onMain()
    store.update { $0.lookHotkey = hk }
    log("settings.lookHotkey \(hk?.storage ?? "off")")
  }

  func setToggleHotkey(_ hk: GlaukaHotkey?) {
    onMain()
    store.update { $0.toggleHotkey = hk }
    log("settings.toggleHotkey \(hk?.storage ?? "off")")
  }

  func setWriteHotkey(_ hk: GlaukaHotkey?) {
    onMain()
    store.update { $0.writeHotkey = hk }
    log("settings.writeHotkey \(hk?.storage ?? "off")")
  }

  func setReadAloud(_ on: Bool) {
    onMain()
    store.update { $0.readAloud = on }; log("settings.readAloud \(on ? 1 : 0)")
  }

  func setReadRemarks(_ on: Bool) {
    onMain()
    store.update { $0.readRemarks = on }
    log("settings.readRemarks \(on ? 1 : 0)")
  }

  func setCloudVoice(_ on: Bool) {
    onMain()
    store.update { $0.cloudVoice = on }
    log("settings.cloudVoice \(on ? 1 : 0)")
  }

  /// „Glauka's voice”: ElevenLabs / Mac przestawia też dotychczasowy wybór głosu (`cloudVoice`), Off — nie.
  func setReplyVoice(_ v: ReplyVoice) {
    onMain()
    store.update { s in
      s.replyVoice = v
      if v != .off { s.cloudVoice = v == .cloud }
    }
    log("settings.replyVoice \(v.rawValue)")
  }

  func setKeepListening(_ on: Bool) {
    onMain()
    store.update { $0.keepListening = on }
    log("settings.keepListening \(on ? 1 : 0)")
  }

  func setSides(_ sd: WidgetSides) {
    onMain()
    store.update { $0.sides = sd }
    log("settings.sides \(sd.rawValue)")
  }

  func setKeyHints(_ on: Bool) {
    onMain()
    store.update { $0.keyHints = on }
    log("settings.keyHints \(on ? 1 : 0)")
  }

  // MARK: ustawienia aplikacji

  func setNeverSendImages(_ on: Bool) {
    onMain()
    GlaukaDeskPrefs.shared.neverSendImages = on
    log("settings.neverSendImages \(on ? 1 : 0)")
    changed(.neverSendImages(on))
  }

  /// Start przy logowaniu; wynik = stan po zmianie.
  @discardableResult
  func setLoginItem(_ on: Bool) -> Bool {
    onMain()
    let now = Permissions.shared.setLoginItem(enabled: on) == .allowed
    changed(.loginItem(now))
    return now
  }

  func setMode(_ m: AppMode) {
    onMain()
    AppModeWiring.shared.setMode(m)
  }

  func setSounds(_ on: Bool) {
    onMain()
    AppModeWiring.shared.setSounds(on)
  }

  func restartForMode() {
    onMain()
    AppModeWiring.shared.restartNow()
  }

  // MARK: usługa: Glauka, dziennik, język, imię, odczyty

  /// Komentarze Glauki po zdarzeniach (`POST /api/settings {glauka}`); `done(nil)` = zapis nie przeszedł.
  func setGlauka(_ on: Bool, done: @escaping (Bool?) -> Void = { _ in }) {
    onMain()
    postToService("/api/settings", SettingsPatch.glauka(on)) { [weak self] status, data in
      log("settings.glauka \(on ? 1 : 0) http=\(status.map(String.init) ?? "-")")
      guard status == 200 else { done(nil); return }
      let v = SettingsPatch.glauka(fromSettings: data) ?? on
      self?.changed(.glauka(v))
      done(v)
    }
  }

  /// „Keep a work journal” (`POST /api/settings {glauka:{journal}}`); `done(nil)` = zapis nie przeszedł.
  func setJournal(_ on: Bool, done: @escaping (Bool?) -> Void = { _ in }) {
    onMain()
    postToService("/api/settings", GlaukaJournalSetting.body(on: on)) { [weak self] status, data in
      log("settings.journal \(on ? 1 : 0) http=\(status.map(String.init) ?? "-")")
      guard status == 200 else { done(nil); return }
      let v = GlaukaJournalSetting.fromSettings(data) ?? on
      self?.changed(.journal(v))
      done(v)
    }
  }

  /// Wpisywanie promptów do sesji w oknach Terminal.app (`POST /api/settings {terminalAppSend}`): wiersz Settings › Agents
  /// i operacja `agents.terminal-app` po kliknięciu pytania. Wynik z odpowiedzi usługi (pole pod `settings`, brak pola
  /// = prośba przyjęta); `done(nil)` = zapis nie przeszedł.
  func setTerminalAppSend(_ on: Bool, done: @escaping (Bool?) -> Void = { _ in }) {
    onMain()
    let body = (try? JSONSerialization.data(withJSONObject: ["terminalAppSend": on])) ?? Data()
    postToService("/api/settings", body) { [weak self] status, data in
      log("settings.terminalAppSend \(on ? 1 : 0) http=\(status.map(String.init) ?? "-")")
      guard status == 200 else { done(nil); return }
      let v = DockSettingsRead.parse(data).terminalAppSend ?? on
      self?.changed(.terminalAppSend(v))
      done(v)
    }
  }

  /// Język (`POST /api/config {language}`); po zapisie przełącza język aplikacji. false = nieznany język, nic nie
  /// wychodzi; `done(false)` = usługa nie przyjęła.
  @discardableResult
  func setLanguage(_ l: String, done: @escaping (Bool) -> Void = { _ in }) -> Bool {
    onMain()
    guard let body = SettingsPatch.language(l) else { return false }
    postToService("/api/config", body) { [weak self] status, _ in
      log("settings.language \(l) http=\(status.map(String.init) ?? "-")")
      guard status == 200, let self else { done(false); return }
      self.appLanguage(l)
      self.changed(.language(l))
      done(true)
    }
    return true
  }

  /// Język aplikacji: teksty, tablica (nowe `__mo` i przeładowanie widoków), ustawienia głosu.
  static func switchAppLanguage(_ l: String) {
    L10n.language = l
    BoardWebConfig.setLanguage(l)
    VoiceBridge.shared.refreshSettings()
  }

  /// Imię (`POST /api/config {owner:{name}}`, puste = usunięcie). false = złe imię (`SettingsPatch.ownerName`), nic
  /// nie wychodzi.
  @discardableResult
  func setOwnerName(_ raw: String, done: @escaping (OwnerNameResult) -> Void = { _ in }) -> Bool {
    onMain()
    guard let body = SettingsPatch.ownerName(raw) else { return false }
    postToService("/api/config", body) { [weak self] status, data in
      log("settings.ownerName http=\(status.map(String.init) ?? "-")")
      guard status == 200, let cfg = try? DaemonConfigView.decode(data) else { done(.refused(badName: status == 400)); return }
      let name = cfg.ownerName ?? ""
      self?.changed(.ownerName(name))
      done(.saved(name))
    }
    return true
  }

  static let autoApproveReadsPath = "/api/config"

  /// `{"agents":{"autoApproveReads":on}}`.
  static func autoApproveReadsBody(_ on: Bool) -> Data {
    (try? JSONSerialization.data(withJSONObject: ["agents": ["autoApproveReads": on]])) ?? Data()
  }

  /// `agents.autoApproveReads` z widoku konfiguracji; brak pola (usługa bez przełącznika) = wyłączone.
  static func autoApproveReads(fromConfig body: Data) -> Bool {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    return (o?["agents"] as? [String: Any])?["autoApproveReads"] as? Bool ?? false
  }

  /// „Approve file reads automatically” trasą tylko dla człowieka; `done(nil)` = zapis nie przeszedł.
  func setAutoApproveReads(_ on: Bool, done: @escaping (Bool?) -> Void = { _ in }) {
    onMain()
    postToService(Self.autoApproveReadsPath, Self.autoApproveReadsBody(on)) { [weak self] status, data in
      log("settings.autoApproveReads \(on ? 1 : 0) http=\(status.map(String.init) ?? "-")")
      guard status == 200 else { done(nil); return }
      let v = Self.autoApproveReads(fromConfig: data)
      self?.changed(.autoApproveReads(v))
      done(v)
    }
  }

  // MARK: usługa: wcięcie i powiadomienia

  /// Źródło kropek (`POST /api/settings {dotsSource}`).
  func setDots(_ d: WidgetDotsSetting, done: @escaping (SettingsPostResult) -> Void = { _ in }) {
    onMain()
    postToService("/api/settings", CustomizePane.dotsPatch(d)) { [weak self] status, data in
      log("settings.dots \(d.rawValue) http=\(status.map(String.init) ?? "-")")
      let r = SettingsPostResult(status: status, body: data)
      if r.ok { self?.changed(.dots(d)) }
      done(r)
    }
  }

  /// Jedno pole reguł powiadomień; `done` dostaje reguły z usługi (nil = zapis nie przeszedł) i status.
  private func saveNotificationRule(_ body: Data, row: String, done: @escaping (NotificationRules?, Int?) -> Void = { _, _ in }) {
    postToService("/api/settings", body) { [weak self] status, data in
      log("settings.notifications \(row) http=\(status.map(String.init) ?? "-")")
      let rules = status == 200 ? NotificationRules.decode(data) : nil
      if let rules { self?.changed(.notifications(rules)) }
      done(rules, status)
    }
  }

  func setMinTurn(_ ms: Int, done: @escaping (NotificationRules?, Int?) -> Void = { _, _ in }) {
    onMain()
    saveNotificationRule(NotificationRules.minTurnPatch(ms), row: "minTurn", done: done)
  }

  func setBanners(_ on: Bool, done: @escaping (NotificationRules?, Int?) -> Void = { _, _ in }) {
    onMain()
    saveNotificationRule(NotificationRules.bannersPatch(on), row: "banners", done: done)
  }

  func setAway(_ ms: Int, done: @escaping (NotificationRules?, Int?) -> Void = { _, _ in }) {
    onMain()
    saveNotificationRule(NotificationRules.awayPatch(ms), row: "away", done: done)
  }

  /// „Unfollow All” (`POST /api/follow/clear`); `done(false)` = nie przeszło.
  func unfollowAll(done: @escaping (Bool) -> Void = { _ in }) {
    onMain()
    StatusMenu.shared.unfollowAll(done: done)
  }

  /// Zdjęcie przypiętych: usługa z obserwowaniem → `unfollowAll`; stara usługa → zdjęcie skupienia tabów.
  func clearFocus(done: @escaping (Bool) -> Void = { _ in }) {
    onMain()
    if StatusMenu.shared.agents?.followAvailable == true {
      unfollowAll(done: done)
      return
    }
    let ids = (StatusMenu.shared.agents?.focusedTabs ?? []).map(\.id)
    log("settings.focus clear n=\(ids.count)")
    StatusMenu.shared.setFocus(ids, on: false, done: done)
  }

  // MARK: usługa: modele Glauki, superagent

  /// Zmiana modelu albo wysiłku; `done` dostaje migawkę z odpowiedzi (także przy błędzie, z poprzednimi wartościami).
  func setModels(_ patch: ModelsPatch, done: @escaping (ModelsSnapshot?, Bool) -> Void = { _, _ in }) {
    onMain()
    guard let body = try? JSONSerialization.data(withJSONObject: patch.json) else { return }
    postToService("/api/glauka/models", body) { [weak self] status, data in
      log("settings.models.set \(patch.group) http=\(status.map(String.init) ?? "-")")
      let snap = ModelsSnapshot.decode(data)
      if status == 200, let snap { self?.changed(.models(snap)) }
      done(snap, status == 200)
    }
  }

  /// Ustawienia superagenta (`POST /api/superagent/settings`); `done` dostaje odpowiedź do zdania o błędzie.
  private func postSuperagent(_ body: Data, what: String, done: @escaping (SettingsPostResult) -> Void = { _ in }) {
    postToService(SuperagentRoute.settings.rawValue, body) { [weak self] status, data in
      log("settings.superagent \(what) http=\(status.map(String.init) ?? "-")")
      if status == 200, let s = SuperagentSettings.decode(data) { self?.changed(.superagent(s)) }
      done(SettingsPostResult(status: status, body: data))
    }
  }

  func setSuperagentMode(_ m: SuperagentMode, done: @escaping (SettingsPostResult) -> Void = { _ in }) {
    onMain()
    postSuperagent(SuperagentCommands.settings(mode: m), what: "mode", done: done)
  }

  func setChronicle(_ on: Bool, done: @escaping (SettingsPostResult) -> Void = { _ in }) {
    onMain()
    postSuperagent(SuperagentCommands.settings(kronikaEnabled: on), what: "kronika", done: done)
  }

  /// Folder kroniki; nil = domyślny.
  func setChronicleDir(_ path: String?, done: @escaping (SettingsPostResult) -> Void = { _ in }) {
    onMain()
    postSuperagent(SuperagentCommands.settings(kronikaDir: .some(path)), what: "kronika-dir", done: done)
  }

  // MARK: aktualizacje i raporty

  func setUpdateInBackground(_ on: Bool) {
    onMain()
    GitUpdater.shared.prepareInBackground = on
  }

  func updateButton(_ b: AboutUpdatePane.Button) {
    onMain()
    switch b {
    case .checkNow: GitUpdater.shared.checkNow(manual: true)
    case .update, .details: GitUpdater.shared.menuAction()
    case .restartNow: GitUpdater.shared.showRestartPrompt()
    }
  }

  func updateGoBack() {
    onMain()
    GitUpdater.shared.askGoBack()
  }

  func setReports(_ on: Bool) {
    onMain()
    reportsGesture(on)
  }

  /// Nowy identyfikator instalacji; bez klienta raportów nic się nie dzieje (`done` nie przychodzi).
  func resetInstallId(done: @escaping (Bool) -> Void = { _ in }) {
    onMain()
    TelemetryWiring.shared.client?.resetInstallId(completion: done)
  }

  // MARK: model mowy

  /// Stan modelu mowy dla języka aplikacji (bez sieci i bez monitu).
  func speechModel() -> SpeechModelState { speechStatus(speechLocale()) }

  /// Pobranie modelu mowy; false = nie ma czego pobrać (już jest, pobiera się albo ten Mac go nie ma).
  @discardableResult
  func downloadSpeechModel() -> Bool {
    onMain()
    let l = speechLocale()
    guard speechStatus(l).canDownload else { return false }
    speechInstall(l)
    log("settings.speechModel download")
    changed(.speechModel)
    return true
  }

  // MARK: zapis do usługi

  func postToService(_ path: String, _ body: Data, done: @escaping (Int?, Data) -> Void) {
    onMain()
    if let poster { poster(path, body, done); return }
    LocalHTTP.shared.request(method: "POST", port: port(), path: path,
                             headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body,
                             timeoutMs: 5000) { r in
      DispatchQueue.main.async {
        if case let .response(status, data) = r { done(status, data) } else { done(nil, Data()) }
      }
    }
  }
}
