// Okno Ustawień modularOS (DT-19; WindowRegistry `.settings`, polityka aktywacji K0-09): `SettingsView` w klasycznym
// oknie macOS 760 × 520 (`SettingsPanelWindow.classic`: pasek tytułu, czerwony przycisk zamyka, wysokość zmienna),
// pasek boczny sześciu stron, klawiatura okna (`SettingsKeys`). `SettingsController` czyta stan i pokazuje zmianę od
// razu; każdy zapis idzie przez `SettingsApply` (ta sama funkcja, którą woła polecenie `modularos` bez otwartego
// okna), a zmiana zastosowana z zewnątrz wraca do otwartego okna przez `SettingsApply.observe` (dodatki także
// w odczycie co sekundę). Zakres:
//   · dodatki (`Plugins`): przełącznik w Plugins zapisuje od razu i od razu przestawia okablowanie dodatku (Phone →
//     `RemoteWiring.pluginChanged`, Multiplayer → `MultiplayerWiring.pluginChanged`, Secrets →
//     `VaultWiring.pluginChanged`), bez restartu; Phone i Multiplayer odświeżają też sekcje okna,
//   · Settings › Agents: „Approve file reads automatically” — `agents.autoApproveReads` z `GET /api/config`, zapis
//     `POST /api/config {agents:{autoApproveReads}}` (trasa przyjmuje tylko człowieka), domyślnie wyłączone,
//   · `WidgetSettingsStore.app` (`~/.modular-context/dock/widget-settings.json`): widget, czytanie odpowiedzi,
//     czytanie komentarzy — obserwatorzy (integrator: `WidgetSettingsApplier`) przenoszą zmianę od razu, bez restartu,
//   · demon: `GET/POST /api/settings {glauka}` (DT-12), `GET/POST /api/config {language, owner.name}` (K0-13;
//     nagłówek `X-MC-Dock: 1`, peer guard), po zmianie języka przełączenie języka aplikacji (`SettingsApply`),
//   · start przy logowaniu: `Permissions.setLoginItem` (SMAppService),
//   · moduł opcjonalny (K0-86): obecność na USB (`ModuleDevice`), sterownik (`UsbDisplayDriver`: osobny przycisk,
//     monit hasła), Monitorowanie wejścia (prośba → po nadaniu `Relaunch.now(.inputMonitoring)`), test dotyku
//     i odłączenie przez domknięcia integratora (`onTouchTest`, `onDisconnectModule`),
//   · hooki: `HooksMonitor` (wiersz stanu), „Update Hooks…” → Stan z kartą hooków, „Run setup again” → onboarding,
//   · głos (GLOS): `cloudVoice` w `widget-settings.json` (bool), klucz ElevenLabs w pęku kluczy przez `AppKeys`
//     (pole → `save`, maska, Remove, przełącznik superagenta), „Test voice” → `WidgetVoice.testVoice`,
//   · R3 W2: Superagent — tryb auto (Prepare / Countdown / Autopilot) i kronika Glauki (włącznik, folder przez
//     `NSOpenPanel`, stan gita) przez `GET/POST /api/superagent/settings` (peer guard: POST fail-closed),
//   · WP-ONBOARDING2 §4.2: Notifications — `GET /api/settings` → `NotificationRules.decode` przy wejściu w sekcję
//     i po każdym zapisie, zapis `POST /api/settings` z `NotificationRules.*Patch` (`X-MC-Dock: 1`, JSON); dźwięk przez
//     `AppModeWiring.setSounds` (aplikacja jest właścicielem); dzwonki i skupienie z `StatusMenu.agents`, „Clear”
//     przez `StatusMenu.setFocus`. „Show guide” → `GuideBridge.showGuide`,
//   · FOLLOW §5: Customize — źródło kropek `POST /api/settings {dotsSource}`, strony pasa w `widget-settings.json`
//     (`sides`), grupy własne `POST /api/projects/group|group/update|remove` (foldery przez `NSOpenPanel`, wiele naraz),
//     „Unfollow All” `POST /api/follow/clear`; stan z migawki menu paska (`StatusMenu.agents`).
// Log tylko klasami (bez imienia i treści, K0-32). Tylko wątek główny.
import AppKit
import Combine
import MOCore
import SwiftUI

extension WidgetSettingsStore {
  /// Plik ustawień widgetu w katalogu demona (jeden na aplikację).
  static let app = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: AppConfig.paths.dir))
}

final class SettingsController: ObservableObject {
  @Published private(set) var state = SettingsState()
  /// Zapisy ustawień (okno aplikacji: `SettingsApply.shared`; kontroler z własnym plikiem albo rejestrem: osobny).
  let apply: SettingsApply
  let store: WidgetSettingsStore
  /// Rejestr dodatków (Settings › Plugins); Glauka zapisuje do tego samego `store`, który powiadamia okno.
  let plugins: Plugins
  /// Test dotyku modułu (integrator); nil = przycisk nic nie robi poza logiem.
  var onTouchTest: (() -> Void)?
  /// „Disconnect moduleONE” (integrator); nil = odnośnik ukryty.
  var onDisconnectModule: (() -> Void)? { didSet { state.canDisconnectModule = onDisconnectModule != nil } }
  var port: () -> Int {
    get { apply.port }
    set { apply.port = newValue }
  }
  /// Okablowanie dodatku po przełączeniu w Plugins (testy podmieniają na zapis wywołań).
  var pluginWiring: (PluginID) -> Void = SettingsController.wirePlugin
  /// Zapis do usługi (testy podmieniają; domyślnie `LocalHTTP` na porcie usługi z nagłówkiem `X-MC-Dock`).
  var poster: ((String, Data, @escaping (Int?, Data) -> Void) -> Void)? {
    get { apply.poster }
    set { apply.poster = newValue }
  }
  /// Raporty w About: stan przełącznika (testy podmieniają; domyślnie klient telemetrii aplikacji) i gest zgody
  /// (nil = `SettingsApply.setReports`).
  var telemetryInput: () -> TelemetryAboutInput? = { TelemetryWiring.shared.client?.aboutInput() }
  var telemetryGesture: ((Bool) -> Void)?
  /// Settings › Agents: usługa dla odczytu stanu nauki (wyłącznie `op:"status"`; testy podmieniają) i otwarcie ekranu
  /// z przycisku „Open”.
  var learnPoster: (Int) -> DaemonPoster = { LocalDaemonPoster(port: $0) }
  var openLearnTarget: (AgentsLearnPane.Target) -> Void = SettingsController.openLearn

  private var storeObserver: UUID?
  private var hooksObserver: UUID?
  private var driverObserver: UUID?
  private var presenceObserver: UUID?
  private var menuObserver: UUID?
  private var updateObserver: UUID?
  private var restore: RestoreCandidate?
  private var timer: Timer?
  private var driverInstalling = false
  private var driverFailed = false
  private var inputMonitoringAsked = false
  private var voiceSubs = Set<AnyCancellable>()
  private var remoteObserver: UUID?
  private var remoteClock: Timer?
  /// Settings › Multiplayer (przy fladze): logika panelu i odpytywanie co 2 s tylko przy otwartej sekcji.
  private var mpPanel: MultiplayerPanel?
  private var mpClock: Timer?
  /// Settings › About: wiersz z fokusem, uzbrojony reset identyfikatora, zmiany stanu raportów.
  private var aboutFocus: AboutRow?
  private var resetArmed = false
  private var resetFailed = false
  private var aboutTicks = 0
  private var modelsTicks = 0
  private var telemetryObserver: UUID?
  private var applyObserver: UUID?
  /// Zamknięcie okna (`esc` na liście, ⌘W); ustawia okno.
  var closeWindow: (() -> Void)?
  /// Settings › Agents: przełącznik i dziennik zmian (testy podmieniają) oraz „Set up…” (krok Connect z podglądem).
  var agentSwitch = AgentSwitch.standard
  var agentChanges: AgentChangeLogging = AgentChangeStore.app
  var openAgentSetUp: () -> Void = { AppWindowsOpener.showConnect() }
  private var shownRequest: AgentShowRequest?

  init(store: WidgetSettingsStore = .app, plugins: Plugins? = nil, classic: Bool = true) {
    apply = store === WidgetSettingsStore.app && plugins == nil ? .shared : SettingsApply(store: store, plugins: plugins)
    self.store = store
    self.plugins = apply.plugins
    state.language = L10n.language
    state.classic = classic
    readPlugins()
    // Zmiany z zewnątrz (polecenie, inne okno) od utworzenia kontrolera: plik widgetu i `SettingsApply`.
    storeObserver = store.observe { [weak self] s in
      self?.state.widget = s
      self?.state.customize.sides = s.sides
      self?.state.voiceKey.cloudVoice = s.cloudVoice
      self?.state.lookHotkeyTypes = s.lookHotkey.flatMap(GlaukaHotkeyRegistrar.typedCharacter(for:))
      self?.state.toggleHotkeyTypes = s.toggleHotkey.flatMap(GlaukaHotkeyRegistrar.typedCharacter(for:))
      self?.state.restartNeeded = AppModeWiring.shared.restartNeeded
      self?.readPlugins()
    }
    applyObserver = apply.observe { [weak self] c in self?.applied(c) }
  }

  deinit {
    if let id = storeObserver { store.removeObserver(id) }
    if let id = applyObserver { apply.removeObserver(id) }
  }

  func start() {
    state.widget = store.value
    readPlugins()
    state.voiceKey.cloudVoice = store.value.cloudVoice
    state.deviceRunning = AppModeWiring.shared.launched.runsDevice
    state.restartNeeded = AppModeWiring.shared.restartNeeded
    state.guideAvailable = GuideBridge.showGuide != nil
    state.lookHotkeyTypes = store.value.lookHotkey.flatMap(GlaukaHotkeyRegistrar.typedCharacter(for:))
    state.toggleHotkeyTypes = store.value.toggleHotkey.flatMap(GlaukaHotkeyRegistrar.typedCharacter(for:))
    state.neverSendImages = GlaukaDeskPrefs.shared.neverSendImages
    AppKeys.shared.refresh()
    AppKeys.shared.$elevenlabs
      .sink { [weak self] k in self?.state.voiceKey.key = k }
      .store(in: &voiceSubs)
    WidgetVoice.shared.$voiceTest
      .sink { [weak self] t in self?.state.voiceKey.test = t }
      .store(in: &voiceSubs)
    hooksObserver = HooksMonitor.shared.observe { [weak self] _ in self?.readHooks() }
    driverObserver = UsbDisplayDriver.shared.observe { [weak self] _ in self?.readModule() }
    presenceObserver = ModuleDevice.observePresence { [weak self] in self?.readModule() }
    menuObserver = StatusMenu.shared.observe { [weak self] in self?.readMenuAgents() }
    updateObserver = GitUpdater.shared.observe { [weak self] in self?.readUpdate() }
    telemetryObserver = TelemetryWiring.shared.observe { [weak self] in self?.readAbout() }
    readUpdate()
    GitUpdater.shared.restoreCandidate { [weak self] c in self?.restore = c; self?.readUpdate() }
    readMenuAgents()
    let info = Bundle.main.infoDictionary ?? [:]
    if let v = GitUpdater.versionLabel {
      // „2030-03-14 12:00 · 2c3b4a5” (BuildVersionLabel; „Version ” dokłada nagłówek w SettingsView).
      state.version = v.hasPrefix("Version ") ? String(v.dropFirst(8)) : v
    } else if let v = info["CFBundleShortVersionString"] as? String {
      state.version = (info["CFBundleVersion"] as? String).map { "\(v) (\($0))" } ?? v
    }
    refreshFlags()
    readLocal()
    readDaemon()
    let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.readLocal() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    if let r = shownRequest { AgentShowRequests.shared.clear(r.screen) }
    shownRequest = nil
    state.agentShown = nil
    stopMultiplayer()
    stopRemote()
    if let id = storeObserver { store.removeObserver(id) }
    if let id = hooksObserver { HooksMonitor.shared.removeObserver(id) }
    if let id = driverObserver { UsbDisplayDriver.shared.removeObserver(id) }
    if let id = presenceObserver { ModuleDevice.removePresenceObserver(id) }
    if let id = menuObserver { StatusMenu.shared.removeObserver(id) }
    if let id = updateObserver { GitUpdater.shared.removeObserver(id) }
    updateObserver = nil
    if let id = telemetryObserver { TelemetryWiring.shared.removeObserver(id) }
    telemetryObserver = nil
    menuObserver = nil
    voiceSubs.removeAll()
    storeObserver = nil
    hooksObserver = nil
    driverObserver = nil
    presenceObserver = nil
  }

  // MARK: dodatki

  /// Stan dodatków i dostępność przełączników z rejestru.
  private func readPlugins() {
    var on: [PluginID: Bool] = [:]
    var available: [PluginID: Bool] = [:]
    for id in PluginID.allCases {
      on[id] = plugins.isOn(id)
      available[id] = plugins.info(id).available
    }
    if on != state.plugins { state.plugins = on }
    if available != state.pluginAvailable { state.pluginAvailable = available }
    if let d = state.pluginDetail, on[d] != true { state.pluginDetail = nil }
  }

  /// Przełącznik dodatku: zapis i okablowanie w `SettingsApply`, potem sekcje okna (Phone i Multiplayer mają w oknie
  /// własne okablowanie).
  private func setPlugin(_ id: PluginID, _ on: Bool) {
    apply.setPlugin(id, on) { [pluginWiring] id in pluginWiring(id) }
    pluginsChanged()
  }

  private func pluginsChanged() {
    readPlugins()
    refreshFlags()
    syncOpen()
  }

  /// Zmiana zastosowana przez `SettingsApply` (z okna albo z zewnątrz): okno pokazuje wartość po zmianie.
  private func applied(_ c: SettingsApplied) {
    switch c {
    case .plugin: pluginsChanged()
    case let .glauka(v): state.glauka = v
    case let .journal(v): state.journal = v
    case let .terminalAppSend(v):
      state.agents.terminalApp = v
      state.agents.terminalAppFailed = false
    case let .language(l): state.language = l
    case let .ownerName(n):
      state.ownerName = n
      state.nameInvalid = false
      state.nameSaveFailed = false
    case let .autoApproveReads(v): state.autoApproveReads = v
    case let .dots(d):
      state.customize.setting = d
      state.customize.failed = nil
    case let .notifications(r):
      state.notifications.rules = r
      state.notifications.reachable = true
    case let .neverSendImages(v): state.neverSendImages = v
    case let .loginItem(v): state.loginItem = v
    case let .superagent(s): state.superagent.settings = s
    case let .models(m): state.models.loaded(m)
    case .speechModel: readSpeechModel()
    }
  }

  /// Okablowanie aplikacji po przełączeniu dodatku: usługa i sondy dostają nowy stan od razu.
  static func wirePlugin(_ id: PluginID) {
    switch id {
    case .phone: RemoteWiring.shared.pluginChanged()
    case .multiplayer: MultiplayerWiring.shared.pluginChanged()
    case .secrets: VaultWiring.shared.pluginChanged()
    // Kropka i stan hooków w Connect od razu dla nowego wyboru; instalacja hooków zostaje w Connect (podgląd i zgoda).
    case .codex: HooksMonitor.shared.recheck()
    default: break
    }
  }

  /// „Settings” włączonego dodatku: sekcje dodatku w obszarze treści albo jego okno; nil = lista dodatków.
  private func openPlugin(_ id: PluginID?) {
    switch id {
    case .secrets?: VaultWiring.shared.openWindow(tab: .access)
    case .gallery?: GalleryWindow.show()
    case let id?:
      guard state.plugins[id] == true, let first = SettingsState.detailSections(id).first else { return }
      state.pluginDetail = id
      state.open(first)
      runEffects()
    case nil:
      state.apply(.back)
      syncOpen()
    }
  }

  /// Flagi sekcji Remote access i Multiplayer: okablowanie okna startuje i staje razem z dodatkiem.
  private func refreshFlags() {
    let remote = plugins.isOn(.phone)
    if remote != state.remoteFlag || (remote && remoteObserver == nil) {
      state.remoteFlag = remote
      if remote {
        RemoteWiring.shared.settingsOpen = true
        remoteObserver = RemoteWiring.shared.observe { [weak self] s in self?.readRemote(s) }
      } else {
        stopRemote()
      }
    }
    let mp = plugins.isOn(.multiplayer)
    if mp != state.multiplayerFlag || (mp && mpPanel == nil) {
      state.multiplayerFlag = mp
      if mp {
        let p = MultiplayerWiring.shared.makePanel(port: port,
                                                   serviceTooOld: RemoteWiring.shared.snapshot.serviceSupportsRemote == false)
        p.onChange = { [weak self] in self?.readMultiplayer() }
        // Etap 5: strona okna bez okien potwierdzenia i bez dwóch kroków; przy fladze tożsamości konto z `whois`.
        p.oneClick = true
        MultiplayerSettingsClassic.tailscaleIdentity = MultiplayerFlags.identityOn(UserDefaults.standard)
        p.tailscaleLogin = { MultiplayerSettingsClassic.tailscaleIdentity ? MultiplayerNearbyBox.shared.login(for: $0) : nil }
        mpPanel = p
        readMultiplayer()
      } else {
        stopMultiplayer()
      }
    }
  }

  private func stopRemote() {
    if let id = remoteObserver {
      RemoteWiring.shared.removeObserver(id)
      RemoteWiring.shared.setPanelOpen(false)
      RemoteWiring.shared.settingsOpen = false
    }
    remoteObserver = nil
  }

  private func stopMultiplayer() {
    setMultiplayerOpen(false)
    mpPanel = nil
    state.multiplayer = nil
  }

  /// Okablowanie sekcji, które okno pokazuje (Multiplayer odpytuje co 2 s, Remote access liczy oczekujących).
  private func syncOpen() {
    if state.remoteFlag { RemoteWiring.shared.setPanelOpen(open(.remote)) }
    setMultiplayerOpen(open(.multiplayer))
  }

  /// Odczyty przy wejściu na stronę: to samo, co dawne otwarcie każdej z jej sekcji.
  private func runEffects() {
    for s in state.shown { effects(s) }
    syncOpen()
  }

  private func effects(_ s: SettingsSection) {
    if s == .customize { readMenuAgents() }
    if s == .module { readModule() }
    // Strona Notch (sekcja customize okna klasycznego) pokazuje dźwięk, próg i przypiętych z reguł powiadomień.
    if s == .notifications || (s == .customize && state.classic) { readNotifications() }
    if s == .models { modelsTicks = 0; readModels() }
    if s == .claude && state.classic { readLearn() }
    if s == .about {
      resetArmed = false
      TelemetryWiring.shared.client?.refreshStatus()
      readAbout()
    }
  }

  // MARK: Agents › Your prompts, What I learned about you

  /// Stan nauki z operacji `status` (ta sama, którą aplikacja pyta przy starcie; nie czyta dawnych promptów).
  private func readLearn() {
    OnboardingClient(poster: learnPoster(port())).status { [weak self] r in
      let learn = try? r.get().learn
      DispatchQueue.main.async {
        guard let self, let learn else { return }
        if learn != self.state.learn { self.state.learn = learn }
      }
    }
  }

  /// „Open”: istniejące ekrany biurka (okno warstw na zakładce) albo lista Get started, bez wejścia w krok.
  static func openLearn(_ t: AgentsLearnPane.Target) {
    switch t {
    case .prompts: HubController.openWindow(.desk(.prompts))
    case .vault: HubController.openWindow(.desk(.vault))
    case .getStarted: HubWindow.show(nil)
    }
  }

  /// Pozycja paska bocznego.
  private func selectPage(_ p: SettingsPage) {
    let first = p.sections.first { $0 == .superagent || state.sections.contains($0) } ?? .plugins
    if state.page != p || state.pluginDetail != nil {
      Telemetry.emit(.settingsSectionOpened, [.section: .literal(TelemetryMapping.settingsSection(p == .plugins ? .plugins : first))])
    }
    state.page = p
    state.pluginDetail = nil
    _ = state.models.key(.escape)   // ekran licznika wywołań nie zostaje pod inną stroną
    state.open(p == .plugins ? .plugins : first)
    runEffects()
  }

  /// About › Updates: `AboutUpdatePane.make` ze stanu `GitUpdater` (17.11).
  private func readUpdate() {
    let g = GitUpdater.shared
    state.update = AboutUpdatePane.make(enabled: g.enabled, background: g.prepareInBackground, state: g.backgroundState,
                                        check: g.lastCheck, checking: g.checking, lastCheck: g.lastCheckAt,
                                        restore: restore, now: Date())
    readAbout()
  }

  // MARK: About

  /// Kolumna About z aktualizacji i stanu raportów (`TelemetryClient.aboutInput`: pliki i zmienne czytane teraz,
  /// odpowiedź usługi z ostatniego pytania). Bez klienta (narzędzia zrzutów) sekcja mówi, że usługa nie odpowiada.
  private func readAbout() {
    var input = aboutInput()
    if resetArmed, input.telemetry.status?.installId == nil {
      resetArmed = false
      input.resetArmed = false
    }
    aboutFocus = AboutPane.focus(input)
    state.about = AboutPane.make(input)
    state.aboutClassic = AboutPane.classic(input)
  }

  private func aboutInput() -> AboutPaneInput {
    let client = TelemetryWiring.shared.client
    let tel = telemetryInput() ?? TelemetryAboutInput(status: nil, vault: .none)
    let lock = client?.files.lock ?? TelemetryFiles(paths: AppConfig.paths).lock
    let home = NSHomeDirectory()
    let shown = lock.hasPrefix(home + "/") ? "~" + lock.dropFirst(home.count) : lock
    let label = GitUpdater.versionLabel.map { $0.hasPrefix("Version ") ? String($0.dropFirst(8)) : $0 }
    let short = (Bundle.main.infoDictionary ?? [:])["CFBundleShortVersionString"] as? String ?? state.version
    return AboutPaneInput(version: short, versionLabel: label, update: state.update, autoInstall: autoInstallInput(),
                          telemetry: tel, lockPath: shown,
                          focus: aboutFocus, resetArmed: resetArmed, resetFailed: resetFailed)
  }

  private func performAbout(_ a: AboutAction) {
    switch a {
    case .none: return
    case .moveUp, .moveDown:
      aboutFocus = AboutPane.move(aboutInput(), by: a == .moveUp ? -1 : 1)
      resetFailed = false
    case let .update(b): actions.update.button(b)
    case let .setBackground(on): actions.update.setBackground(on)
    case let .setAutoInstall(on): setAutoInstall(on)
    case .goBack: actions.update.goBack()
    case let .reports(on): if let g = telemetryGesture { g(on) } else { apply.setReports(on) }
    case .acknowledgeNotice: TelemetryWiring.shared.client?.acknowledgeNotice()
    case .copyId:
      guard let id = TelemetryWiring.shared.client?.lastStatus?.installId else { break }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(id, forType: .string)
    case .armReset:
      resetArmed = true
      resetFailed = false
    case .cancelReset: resetArmed = false
    case .confirmReset:
      resetArmed = false
      apply.resetInstallId { [weak self] ok in
        self?.resetFailed = !ok
        self?.readAbout()
      }
    case .whatWeCollect:
      if let u = URL(string: TelemetryCopy.whatWeCollectURL) { NSWorkspace.shared.open(u) }
    case .openReport: ReportWindow.show(entry: .settings)
    case .showFirstLaunch: Self.showFirstLaunch()
    case .close: closeWindow?()
    }
    log("settings.about \(Self.aboutActionClass(a))")
    readAbout()
  }

  /// „Install updates automatically” (Sparkle copies only). Tests replace both.
  var autoInstallInput: () -> Bool? = { AppUpdater.shared.autoInstall }
  var setAutoInstall: (Bool) -> Void = { AppUpdater.shared.setAutoInstall($0) }

  /// „Show first-launch again”: okno „Get started” z pokazem od planszy 1 (niczego nie kasuje). Testy podmieniają.
  static var showFirstLaunch: () -> Void = { HubWindow.showFirstLaunchAgain() }

  /// Klasa akcji do logu (bez wartości).
  static func aboutActionClass(_ a: AboutAction) -> String {
    switch a {
    case .update: return "update"
    case .setBackground: return "background"
    case .setAutoInstall: return "auto-install"
    case .reports: return "reports"
    default: return String(describing: a)
    }
  }

  private var aboutActions: AboutSettingsActions {
    AboutSettingsActions(
      perform: { [weak self] a in self?.performAbout(a) },
      focus: { [weak self] r in
        self?.aboutFocus = r
        self?.resetArmed = false
        self?.resetFailed = false
        self?.readAbout()
      })
  }

  var actions: SettingsActions {
    SettingsActions(
      select: { [weak self] s in
        guard let self else { return }
        if self.state.classic {
          // Wejście w sekcję (spoza okna albo z odnośnika): jej strona, a sekcja dodatku w ustawieniach dodatku.
          // Sekcja wyłączonego dodatku nie ma czego pokazać: wtedy lista dodatków z jego przełącznikiem.
          var place = SettingsState.place(s)
          var target = s == .notifications ? .customize : s
          if let p = place.plugin, self.state.plugins[p] != true { place.plugin = nil; target = .plugins }
          if place.page != self.state.page || place.plugin != self.state.pluginDetail || self.state.section != target {
            Telemetry.emit(.settingsSectionOpened, [.section: .literal(TelemetryMapping.settingsSection(target))])
          }
          self.state.page = place.page
          self.state.pluginDetail = place.plugin
          self.state.open(target)
          self.runEffects()
          return
        }
        if self.state.section != s || self.state.screen != .section {
          Telemetry.emit(.settingsSectionOpened, [.section: .literal(TelemetryMapping.settingsSection(s))])
        }
        self.state.open(s)
        self.effects(s)
        if self.state.remoteFlag { RemoteWiring.shared.setPanelOpen(s == .remote) }
        self.setMultiplayerOpen(s == .multiplayer)
      },
      nav: { [weak self] n in self?.navigate(n) },
      setWidget: { [weak self] on in self?.apply.setWidget(on) },
      setGlauka: { [weak self] on in self?.setGlauka(on) },
      setGlaukaCharacter: { [weak self] on in self?.apply.setGlaukaCharacter(on) },
      setDrumTab: { [weak self] on in self?.apply.setDrumTab(on) },
      setHideFromCapture: { [weak self] on in self?.apply.setHideFromCapture(on) },
      setLookHotkey: { [weak self] hk in
        self?.apply.setLookHotkey(hk)
        self?.state.lookHotkeyTypes = hk.flatMap(GlaukaHotkeyRegistrar.typedCharacter(for:))
      },
      setToggleHotkey: { [weak self] hk in
        self?.apply.setToggleHotkey(hk)
        self?.state.toggleHotkeyTypes = hk.flatMap(GlaukaHotkeyRegistrar.typedCharacter(for:))
      },
      setWriteHotkey: { [weak self] hk in self?.apply.setWriteHotkey(hk) },
      setNeverSendImages: { [weak self] on in
        self?.apply.setNeverSendImages(on)
        self?.state.neverSendImages = on
      },
      setLoginItem: { [weak self] on in
        guard let self else { return }
        self.state.loginItem = self.apply.setLoginItem(on)
      },
      setLanguage: { [weak self] l in self?.setLanguage(l) },
      setOwnerName: { [weak self] n, done in self?.setOwnerName(n, done) },
      setReadAloud: { [weak self] on in self?.apply.setReadAloud(on) },
      setReadRemarks: { [weak self] on in self?.apply.setReadRemarks(on) },
      setCloudVoice: { [weak self] on in self?.apply.setCloudVoice(on) },
      setReplyVoice: { [weak self] v in self?.apply.setReplyVoice(v) },
      setKeepListening: { [weak self] on in self?.apply.setKeepListening(on) },
      setJournal: { [weak self] on in self?.setJournal(on) },
      setMode: { [weak self] m in self?.apply.setMode(m) },
      setSounds: { [weak self] on in self?.apply.setSounds(on) },
      superagent: SuperagentSettingsActions(
        setMode: { [weak self] m in self?.postSuperagent { self?.apply.setSuperagentMode(m, done: $0) } },
        setKronika: { [weak self] on in self?.postSuperagent { self?.apply.setChronicle(on, done: $0) } },
        chooseDir: { [weak self] in self?.chooseKronikaDir() },
        defaultDir: { [weak self] in self?.postSuperagent { self?.apply.setChronicleDir(nil, done: $0) } }),
      notifications: NotificationsActions(
        setMinTurn: { [weak self] ms in
          self?.saveRule(row: "minTurn", { $0.minTurnMs = ms }) { self?.apply.setMinTurn(ms, done: $0) }
        },
        setSounds: { [weak self] on in self?.apply.setSounds(on) },
        setBanners: { [weak self] on in
          self?.saveRule(row: "banners", { $0.banners = on }) { self?.apply.setBanners(on, done: $0) }
        },
        setAway: { [weak self] ms in
          self?.saveRule(row: "away", { $0.awayAfterMs = ms }) { self?.apply.setAway(ms, done: $0) }
        },
        clearFocus: { [weak self] in
          // FOLLOW: „Unfollow All” = `POST /api/follow/clear`; stary demon: zdjęcie skupienia tabów jak dotąd.
          self?.state.notifications.failed = nil
          self?.apply.clearFocus { ok in if !ok { self?.state.notifications.failed = "focus" } }
        },
        showGuide: GuideBridge.showGuide == nil ? nil : { GuideBridge.showGuide?() },
        restartService: AppActions.shared.retryDaemon == nil ? nil : { AppActions.shared.retryDaemon?() }),
      customize: CustomizeActions(
        setDots: { [weak self] d in self?.setDots(d) },
        setSides: { [weak self] sd in self?.apply.setSides(sd) },
        newProject: { [weak self] in self?.state.customize.sheet = CustomizeProjectDraft() },
        editProject: { [weak self] p in
          self?.state.customize.sheet = CustomizeProjectDraft(id: p.id, name: p.label, folders: p.folders)
        },
        unfollowAll: { [weak self] in
          self?.state.customize.failed = nil
          self?.apply.unfollowAll { ok in if !ok { self?.state.customize.failed = "following" } }
        },
        setDraftName: { [weak self] n in self?.state.customize.sheet?.name = n },
        addFolders: { [weak self] in self?.pickFolders() },
        removeFolder: { [weak self] f in self?.state.customize.sheet?.folders.removeAll { $0 == f } },
        saveDraft: { [weak self] in self?.saveProject() },
        cancelDraft: { [weak self] in self?.state.customize.sheet = nil },
        deleteDraft: { [weak self] in self?.deleteProject() }),
      voiceKey: VoiceKeyActions(
        save: { [weak self] raw in
          if case let .invalid(p) = AppKeys.shared.save(raw) { self?.state.voiceKey.invalid = p } else {
            self?.state.voiceKey.invalid = nil
          }
        },
        remove: { [weak self] in
          AppKeys.shared.remove()
          self?.state.voiceKey.invalid = nil
        },
        setSuperagent: { on in AppKeys.shared.setSuperagent(on) },
        test: { WidgetVoice.shared.testVoice() }),
      remote: state.remoteFlag ? RemoteWiring.shared.actions : RemoteActions(),
      multiplayer: multiplayerActions,
      models: ModelsSettingsActions(
        key: { [weak self] k, rep in self?.modelsEffect { $0.key(k, isRepeat: rep) } },
        tapRow: { [weak self] i in self?.modelsEffect { $0.tapRow(i) } },
        pick: { [weak self] w in self?.modelsEffect { $0.pick(w) } }),
      update: AboutUpdateActions(
        setBackground: { [weak self] on in self?.apply.setUpdateInBackground(on) },
        button: { [weak self] b in self?.apply.updateButton(b) },
        goBack: { [weak self] in self?.apply.updateGoBack() }),
      about: aboutActions,
      command: { [weak self] c in self?.command(c) },
      selectPage: { [weak self] p in self?.selectPage(p) },
      openPlugin: { [weak self] id in self?.openPlugin(id) },
      setPlugin: { [weak self] id, on in self?.setPlugin(id, on) },
      setKeyHints: { [weak self] on in self?.apply.setKeyHints(on) },
      setAutoApproveReads: { [weak self] on in self?.setAutoApproveReads(on) },
      openLearn: { [weak self] t in
        log("settings.learn.open \(t)")
        self?.openLearnTarget(t)
      },
      downloadSpeechModel: { [weak self] in
        self?.apply.downloadSpeechModel()
        self?.readSpeechModel()
      },
      setAgentsMayChange: { [weak self] on in
        self?.agentSwitch.row = on
        log("settings.agents.mayChange \(on ? 1 : 0)")
        self?.readAgents()
      },
      setTerminalAppSend: { [weak self] on in self?.setTerminalAppSend(on) },
      setUpAgents: { [weak self] in
        log("settings.agents.setup")
        self?.openAgentSetUp()
      })
  }

  // MARK: Agents › sterowanie przez agenta

  /// Przełącznik, znacznik gestu i ostatnie wpisy dziennika zmian (co sekundę i po każdym wpisie).
  private func readAgents() {
    var p = AgentsPaneState()
    // Stan Terminal.app przychodzi z usługi (`readDaemon`, zapis wiersza), nie z tego odczytu.
    p.terminalApp = state.agents.terminalApp
    p.terminalAppFailed = state.agents.terminalAppFailed
    p.mayChange = agentSwitch.row
    p.installedByGesture = agentSwitch.installedByGesture
    p.changes = agentChanges.recent(limit: AgentsPaneState.shown)
    if p != state.agents { state.agents = p }
  }

  /// „Type into Terminal.app windows”: od razu w widoku, po odpowiedzi stan z usługi; odmowa = poprzednia wartość
  /// i zdanie pod wierszem.
  private func setTerminalAppSend(_ on: Bool) {
    let before = state.agents.terminalApp
    state.agents.terminalApp = on
    state.agents.terminalAppFailed = false
    apply.setTerminalAppSend(on) { [weak self] v in
      guard let self else { return }
      self.state.agents.terminalApp = v ?? before
      self.state.agents.terminalAppFailed = v == nil
    }
  }

  /// Okno otwarte na prośbę wołającego: zdanie o nim pod tytułem strony, do zamknięcia okna.
  func showAgentRequest(_ r: AgentShowRequest) {
    shownRequest = r
    state.agentShown = r.sentence
  }

  // MARK: nawigacja

  private func navigate(_ n: SettingsNav) {
    switch n {
    case .close:
      closeWindow?()
    case .back:
      let was = state.section
      state.apply(.back)
      if state.classic {
        syncOpen()
        return
      }
      if was == .multiplayer { setMultiplayerOpen(false) }
      if was == .remote, state.remoteFlag { RemoteWiring.shared.setPanelOpen(false) }
    default:
      state.apply(n)
    }
  }

  // MARK: odczyt

  // MARK: Models

  /// Odczyt sekcji (wejście i co 5 s przy otwartej sekcji): model i wysiłek obu grup, znacznik, licznik wywołań.
  private func readModels() {
    post("/api/glauka/models", Data(#"{"op":"get"}"#.utf8)) { [weak self] status, data in
      guard let self else { return }
      switch status {
      case 200: self.state.models.loaded(ModelsSnapshot.decode(data))
      case 404?, 501?: self.state.models.loaded(nil, tooOld: true)
      default: self.state.models.readFailed()
      }
      log("settings.models.read http=\(status.map(String.init) ?? "-")")
    }
  }

  /// Gest w sekcji: zmiana modelu albo wysiłku idzie do usługi; odpowiedź (także błąd z poprzednimi wartościami) wraca do panelu.
  private func modelsEffect(_ gesture: (inout ModelsPane) -> ModelsEffect) {
    var pane = state.models
    let effect = gesture(&pane)
    state.models = pane
    guard case let .set(patch) = effect else { return }
    apply.setModels(patch) { [weak self] snap, ok in self?.state.models.saved(snap, ok: ok) }
  }

  // MARK: Multiplayer

  private func readMultiplayer() { state.multiplayer = mpPanel?.model }

  /// Ekran pytania od osoby w sekcji Multiplayer (sekcja musi być już otwarta).
  func openMultiplayerQuestion(_ id: String) {
    mpPanel?.openQuestion(id)
    readMultiplayer()
  }

  /// Pytanie, które ekran pokazuje.
  var multiplayerQuestionId: String? { open(.multiplayer) ? mpPanel?.openQuestionId : nil }

  /// Sekcja widoczna na ekranie (okno klasyczne: na bieżącej stronie; dawna kolumna: otwarta, nie tylko z fokusem).
  private func open(_ s: SettingsSection) -> Bool { state.shown.contains(s) }

  private func setMultiplayerOpen(_ open: Bool) {
    guard let p = mpPanel else { return }
    if open {
      guard mpClock == nil else { return }
      p.setServiceTooOld(RemoteWiring.shared.snapshot.serviceSupportsRemote == false)
      MultiplayerWiring.shared.probe()
      p.opened()
      MultiplayerNotices.shared.deniedNow { [weak p] off in p?.setNotificationsOff(off) }
      let t = Timer(timeInterval: 2, repeats: true) { [weak p] _ in p?.poll() }
      RunLoop.main.add(t, forMode: .common)
      mpClock = t
    } else {
      mpClock?.invalidate()
      mpClock = nil
      p.closed()
    }
    readMultiplayer()
  }

  private var multiplayerActions: MultiplayerSettingsActions {
    guard let p = mpPanel else { return MultiplayerSettingsActions() }
    return MultiplayerSettingsActions(
      press: { [weak p] in p?.press($0) },
      perform: { [weak p] in p?.perform($0) },
      focus: { [weak p] in p?.focus($0) },
      key: { [weak p] e in p?.key(e, pasteboard: { NSPasteboard.general.string(forType: .string) }) ?? false },
      escape: { [weak p] e in
        guard let p else { return false }
        return MultiplayerSettingsActions.escape(p, e)
      },
      inviteNearby: { [weak p] m, ts in p?.inviteNearby(m, tsLogin: ts) },
      macPrompts: { [weak p] id, on in p?.macPrompts(id, on: on) })
  }

  private func readLocal() {
    state.loginItem = Permissions.shared.status(.loginItem) == .allowed
    let env = Permissions.shared.voiceEnv(language: L10n.language, settings: VoiceBridge.shared.settings)
    state.voiceText = VoiceCapability.describe(env).text(language: "en")
    readSpeechModel()
    readAgents()
    readPlugins()   // przełącznik dodatku zmieniony bez okna (polecenie, `defaults`)
    refreshFlags()
    readModule()
    readHooks()
    if state.remoteFlag, open(.remote) { readRemote(RemoteWiring.shared.snapshot) }   // odliczanie oczekujących
    if open(.multiplayer), let p = mpPanel { p.tick() }   // odliczanie pytania od osoby
    if open(.models) {
      modelsTicks += 1
      if modelsTicks % 5 == 0 { readModels() }   // licznik wywołań rośnie w tle
    }
    if open(.about) {
      // Pliki i zmienne co sekundę, odpowiedź usługi co 3 s (tylko przy otwartej sekcji).
      aboutTicks += 1
      if aboutTicks % 3 == 0 { TelemetryWiring.shared.client?.refreshStatus() } else { readAbout() }
    }
  }

  /// Wiersz „speech model” (Plugins › Voice): stan zasobu i postęp pobierania co sekundę, bez `VoiceAssets.onChange`
  /// (ma jednego słuchacza: okno Health).
  private func readSpeechModel() {
    let m = apply.speechModel()
    if m != state.speechModel { state.speechModel = m }
  }

  private func readModule() {
    // UX1 P2: bez trybu urządzenia nie pytamy sterownika (nie startował; jego stan to nie błąd).
    guard state.deviceRunning else { return }
    let driver: ModuleDriverRow = driverFailed && !driverInstalling ? .failed
      : ModulePane.driverRow(from: UsbDisplayDriver.shared.refresh(), installing: driverInstalling)
    let next = ModulePaneInput(present: ModuleDevice.usbPresence == .present, driver: driver,
                               inputMonitoring: OnboardingController.map(Permissions.shared.status(.inputMonitoring)),
                               inputMonitoringAsked: inputMonitoringAsked)
    if next != state.module { state.module = next }
  }

  private func readHooks() {
    let row = ClaudePane.hooksRow(HooksMonitor.shared.snapshot.verdict, skipped: Flags.standard.hooksSkipped)
    if row != state.hooks { state.hooks = row }
  }

  // MARK: Notifications (WP-ONBOARDING2 §4.2)

  private func readMenuAgents() {
    let a = StatusMenu.shared.agents
    var n = state.notifications
    n.bells = a?.bells ?? 0
    n.focusNames = a?.focusNames ?? []
    n.pluginConnected = a?.pluginConnected ?? false
    n.follow = a?.followAvailable ?? false
    n.followNames = a?.followNames ?? []
    if n != state.notifications { state.notifications = n }
    var c = state.customize
    c.available = (a?.followAvailable ?? false) && a?.groups != nil
    if let g = a?.groups {
      c.setting = g.setting
      c.effective = g.source
    }
    c.pluginConnected = a?.pluginConnected ?? false
    c.sides = store.value.sides
    c.projects = a?.projects ?? []
    c.followed = a?.followNames.count ?? 0
    if c != state.customize { state.customize = c }
  }

  // MARK: Customize (FOLLOW §5)

  private func setDots(_ d: WidgetDotsSetting) {
    let before = state.customize.setting
    state.customize.setting = d
    state.customize.failed = nil
    apply.setDots(d) { [weak self] r in
      guard let self, !r.ok else { return }
      self.state.customize.setting = before
      self.state.customize.failed = "dots"
      self.state.customize.failedText = CustomizePane.errorText(status: r.status, body: r.body)
    }
  }

  private func pickFolders() {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.canCreateDirectories = false
    p.allowsMultipleSelection = true
    p.prompt = CustomizePane.pickPrompt
    p.message = CustomizePane.pickMessage
    if let first = state.customize.sheet?.folders.first { p.directoryURL = URL(fileURLWithPath: first) }
    guard Modals.run(p) == .OK, let d = state.customize.sheet else { return }
    state.customize.sheet = CustomizePane.adding(p.urls.map(\.path), to: d)
  }

  private func saveProject() {
    guard var d = state.customize.sheet, d.canSave else { return }
    let path = d.isNew ? CustomizePane.groupPath : CustomizePane.groupUpdatePath
    guard let body = d.isNew ? CustomizePane.createBody(d) : CustomizePane.updateBody(d) else { return }
    d.saving = true
    d.error = nil
    state.customize.sheet = d
    post(path, body) { [weak self] status, data in
      log("settings.project \(d.isNew ? "new" : "update") http=\(status.map(String.init) ?? "-")")
      guard let self else { return }
      if status == 200 {
        self.state.customize.sheet = nil
        StatusMenu.shared.refreshAgents()
      } else {
        self.state.customize.sheet?.saving = false
        self.state.customize.sheet?.error = CustomizePane.errorText(status: status, body: data)
      }
    }
  }

  private func deleteProject() {
    guard let id = state.customize.sheet?.id else { return }
    post(CustomizePane.removePath, CustomizePane.removeBody(id: id)) { [weak self] status, data in
      log("settings.project remove http=\(status.map(String.init) ?? "-")")
      guard let self else { return }
      if status == 200 {
        self.state.customize.sheet = nil
        StatusMenu.shared.refreshAgents()
      } else {
        self.state.customize.sheet?.error = CustomizePane.errorText(status: status, body: data)
      }
    }
  }

  private func readNotifications() {
    LocalHTTP.shared.get(port: port(), path: "/api/settings", timeoutMs: 2000) { [weak self] r in
      var rules: NotificationRules?
      var reachable = false
      if case let .response(200, body) = r { rules = NotificationRules.decode(body); reachable = rules != nil }
      DispatchQueue.main.async {
        guard let self else { return }
        self.state.notifications.reachable = reachable
        if let rules { self.state.notifications.rules = rules }
      }
    }
  }

  /// Zapis jednego pola (`send` woła `SettingsApply`): od razu w widoku, po odpowiedzi — stan z demona; błąd =
  /// poprzednia wartość + zdanie.
  private func saveRule(row: String, _ change: (inout NotificationRules) -> Void,
                        send: (@escaping (NotificationRules?, Int?) -> Void) -> Void) {
    let before = state.notifications.rules
    var next = state.notifications.shown
    change(&next)
    state.notifications.rules = next
    state.notifications.failed = nil
    send { [weak self] rules, status in
      guard let self else { return }
      if let r = rules {
        self.state.notifications.rules = r
        self.state.notifications.reachable = true
      } else {
        self.state.notifications.rules = before
        self.state.notifications.failed = row
        if status == nil { self.state.notifications.reachable = false }
      }
    }
  }

  private func readDaemon() {
    readSuperagent()
    readNotifications()
    // Ten sam fakt co widget i galeria: `commander.plannerAvailable` z `GET /api/capabilities`.
    LocalHTTP.shared.get(port: port(), path: "/api/capabilities", timeoutMs: 2000) { [weak self] r in
      var needs: Bool?
      if case let .response(200, body) = r { needs = NeedsClaude.fromCapabilities(body) }
      // nil (komendant jeszcze nie wstał albo zatrzymany) nie zmienia stanu: zostaje poprzedni fakt.
      guard let needs else { return }
      DispatchQueue.main.async { self?.state.glaukaNeedsClaude = needs }
    }
    LocalHTTP.shared.get(port: port(), path: "/api/settings", timeoutMs: 2000) { [weak self] r in
      var g: Bool?
      var j: Bool?
      var t: Bool?
      if case let .response(200, body) = r {
        g = SettingsPatch.glauka(fromSettings: body)
        j = GlaukaJournalSetting.fromSettings(body)
        t = DockSettingsRead.parse(body).terminalAppSend
      }
      DispatchQueue.main.async {
        self?.state.glauka = g
        self?.state.journal = j
        self?.state.agents.terminalApp = t
      }
    }
    LocalHTTP.shared.get(port: port(), path: "/api/config", headers: ["X-MC-Dock": "1"], timeoutMs: 3000) { [weak self] r in
      var cfg: DaemonConfigView?
      if case let .response(200, body) = r { cfg = try? DaemonConfigView.decode(body) }
      DispatchQueue.main.async {
        guard let self, let cfg else { return }
        if let l = cfg.language { self.state.language = l }
        self.state.ownerName = cfg.ownerName ?? ""
      }
    }
    readAutoApproveReads()
  }

  // MARK: Agents › automatyczna zgoda na czytanie

  static let autoApproveReadsPath = SettingsApply.autoApproveReadsPath

  /// `agents.autoApproveReads` z widoku konfiguracji (`SettingsApply.autoApproveReads`).
  static func autoApproveReads(fromConfig body: Data) -> Bool { SettingsApply.autoApproveReads(fromConfig: body) }

  private func readAutoApproveReads() {
    LocalHTTP.shared.get(port: port(), path: Self.autoApproveReadsPath, headers: ["X-MC-Dock": "1"], timeoutMs: 3000) { [weak self] r in
      guard case let .response(200, body) = r else { return }
      let on = Self.autoApproveReads(fromConfig: body)
      DispatchQueue.main.async { self?.state.autoApproveReads = on }
    }
  }

  /// Przełącznik: od razu w widoku, po odpowiedzi stan z usługi; błąd = poprzednia wartość.
  private func setAutoApproveReads(_ on: Bool) {
    let before = state.autoApproveReads
    state.autoApproveReads = on
    apply.setAutoApproveReads(on) { [weak self] v in self?.state.autoApproveReads = v ?? before }
  }

  // MARK: zapis do demona

  /// Odczyty i zapisy okna bez ustawienia (grupy projektów, modele): ta sama droga co `SettingsApply`.
  private func post(_ path: String, _ body: Data, done: @escaping (Int?, Data) -> Void) {
    apply.postToService(path, body, done: done)
  }

  // MARK: Superagent (R3 W2)

  private func readSuperagent() {
    LocalHTTP.shared.get(port: port(), path: SuperagentRoute.settings.rawValue, timeoutMs: 3000) { [weak self] r in
      var s: SuperagentSettings?
      var available = true
      switch r {
      case let .response(200, body): s = SuperagentSettings.decode(body)
      case .response: available = false            // 404/405 = demon bez superagenta
      case .failed: break
      }
      DispatchQueue.main.async {
        self?.state.superagent.available = available
        if let s { self?.state.superagent.settings = s }
      }
    }
  }

  /// Zapis superagenta (`send` woła `SettingsApply`): „saving” w widoku, po odpowiedzi stan albo zdanie o błędzie.
  private func postSuperagent(_ send: (@escaping (SettingsPostResult) -> Void) -> Void) {
    state.superagent.saving = true
    state.superagent.note = nil
    send { [weak self] r in
      guard let self else { return }
      let status = r.status
      let data = r.body
      self.state.superagent.saving = false
      if status == 200, let s = SuperagentSettings.decode(data) {
        self.state.superagent.settings = s
        return
      }
      let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      if (o?["error"] as? String) == "bad dir" {
        self.state.superagent.note = SuperagentCommands.dirRule(o?["rule"] as? String)
      } else {
        self.state.superagent.note = SuperagentCommands.sentence(code: o?["error"] as? String, category: nil,
                                                                 status: status ?? 0)
      }
    }
  }

  private func chooseKronikaDir() {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.canCreateDirectories = true
    p.allowsMultipleSelection = false
    p.prompt = "Use This Folder"
    p.message = "Pick a folder in your home folder, outside iCloud, Obsidian and other git repositories."
    if let d = state.superagent.settings?.effectiveDir { p.directoryURL = URL(fileURLWithPath: d) }
    guard Modals.run(p) == .OK, let url = p.url else { return }
    postSuperagent { [weak self] in self?.apply.setChronicleDir(url.path, done: $0) }
  }

  /// „Keep a work journal” (WP-GLAUKA-ROZMOWA §10): `POST /api/settings {glauka:{journal}}`.
  private func setJournal(_ on: Bool) {
    let before = state.journal
    state.journal = on
    apply.setJournal(on) { [weak self] v in self?.state.journal = v ?? before }
  }

  private func setGlauka(_ on: Bool) {
    state.glauka = on
    apply.setGlauka(on) { [weak self] v in self?.state.glauka = v ?? !on }
  }

  /// Język: od razu w widoku; zapis i przełączenie języka aplikacji w `SettingsApply`, odmowa = poprzedni.
  private func setLanguage(_ l: String) {
    guard l != state.language else { return }
    let before = state.language
    state.language = l
    let sent = apply.setLanguage(l) { [weak self] ok in if !ok { self?.state.language = before } }
    if !sent { state.language = before }
  }

  /// Imię: złe (`SettingsPatch.ownerName` w `SettingsApply`) zostaje w polu ze zdaniem, nic nie wychodzi. Wynik idzie
  /// do pola: zapisane (wartość po normalizacji usługi), zła wartość (400) albo niezapisane (usługa milczy albo odmawia
  /// inaczej; zdanie pod wierszem do następnej próby).
  private func setOwnerName(_ raw: String, _ done: @escaping (SettingsSaveResult) -> Void = { _ in }) {
    state.nameInvalid = false
    state.nameSaveFailed = false
    let sent = apply.setOwnerName(raw) { [weak self] r in
      switch r {
      case let .saved(n):
        self?.state.ownerName = n
        done(.saved(n))
      case let .refused(bad):
        self?.state.nameInvalid = bad
        self?.state.nameSaveFailed = !bad
        done(bad ? .invalid : .failed)
      }
    }
    if !sent {
      state.nameInvalid = true
      done(.invalid)
    }
  }

  // MARK: zdalny dostęp

  private func readRemote(_ s: RemoteSnapshot) {
    state.remote = RemotePaneInput(vault: s.vault, status: s.status, pending: s.pending,
                                   serviceSupportsRemote: s.serviceSupportsRemote,
                                   remotePort: RemoteWiring.shared.remotePort,
                                   now: Int64(Date().timeIntervalSince1970 * 1000),
                                   syncError: s.syncError, syncErrorStreak: s.syncErrorStreak,
                                   tailscale: TailscaleProbe.install(pathEnv: RemoteWiring.shared.loginPath))
  }

  // MARK: polecenia

  private func command(_ c: SettingsCommand) {
    log("settings.command \(c.rawValue)")
    switch c {
    // Onboarding 2: Health Check, hooki, „Run setup again” i przewodnik prowadzą do jednego okna Set Up.
    case .openStatus:
      HubWindow.show(.thisMac)
    case .updateHooks:
      HubWindow.show(.connect)
    case .setupAgain:
      HubWindow.show(nil)
    case .restartForMode:
      apply.restartForMode()
    case .showGuide:
      HubWindow.show(.connect)
    case .openSetup:
      HubWindow.show(nil)
    case .installDriver:
      driverInstalling = true
      driverFailed = false
      readModule()
      UsbDisplayDriver.shared.install(language: L10n.language) { [weak self] r in
        guard let self else { return }
        self.driverInstalling = false
        switch r {
        case .installed, .cancelled, .busy: self.driverFailed = false
        default: self.driverFailed = true
        }
        self.readModule()
      }
    case .allowInputMonitoring:
      inputMonitoringAsked = true
      Permissions.shared.request(.inputMonitoring) { [weak self] s in
        self?.readModule()
        if s == .allowed { Relaunch.now(reason: .inputMonitoring) }
      }
    case .openInputMonitoringSettings:
      Permissions.shared.openSettings(.inputMonitoring)
    case .touchTest:
      onTouchTest?()
    case .disconnectModule:
      onDisconnectModule?()
    case .remoteToggle, .remoteSetPassword, .remoteDetect, .remoteRevoke, .remoteAllow, .remoteDeny, .remoteUnlock,
         .remotePush, .remoteReset:
      break  // Settings › Remote access: wykonawca `RemoteSettingsView` → `RemoteActions` (cel wiersza w `RemoteRow`)
    }
  }
}

final class SettingsWindow: NSObject, NSWindowDelegate {
  private static var current: SettingsWindow?
  let window: SettingsPanelWindow
  let controller: SettingsController

  /// Pokazuje (albo przywołuje) Ustawienia; `section` = sekcja na start (np. `.module` z kroku „moduł opcjonalny”),
  /// bez niej lista sekcji (albo to, co okno już pokazuje).
  @discardableResult
  static func show(section: SettingsSection? = nil, configure: ((SettingsController) -> Void)? = nil) -> SettingsWindow {
    let w = current ?? SettingsWindow()
    let fresh = current == nil
    current = w
    if fresh {
      configure?(w.controller)
      w.controller.start()
      if section == nil { w.controller.actions.selectPage(.notch) }
      let restored = w.window.setFrameUsingName(SettingsWindow.autosave)
      if !restored || !onScreen(w.window.frame, screens: NSScreen.screens.map(\.visibleFrame)) { w.window.center() }
    }
    if let section { w.controller.actions.select(section) }
    WindowRegistry.shared.show(w.window, kind: .settings)
    return w
  }

  /// Ustawienia na ekranie pytania od osoby (klik w znak w pasie albo w powiadomienie).
  static func openMultiplayer(question id: String) {
    show(section: .multiplayer).controller.openMultiplayerQuestion(id)
  }

  /// Okno Ustawień na wierzchu (aplikacja aktywna, okno kluczowe) pokazuje to pytanie.
  static func isShowing(question id: String) -> Bool {
    guard let w = current, NSApp.isActive, w.window.isKeyWindow else { return false }
    return w.controller.multiplayerQuestionId == id
  }

  /// Zapisana ramka leży na widocznym ekranie: pasek tytułu (górne 28 pt, co najmniej 80 pt szerokości) w obszarze
  /// któregoś ekranu. Inaczej (odłączony monitor, inny układ ekranów) okno staje na środku.
  static func onScreen(_ frame: NSRect, screens: [NSRect]) -> Bool {
    let title = NSRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28)
    return screens.contains { s in
      let i = s.intersection(title)
      return !i.isNull && i.width >= min(80, frame.width) && i.height > 0
    }
  }

  /// Nazwa autozapisu ramki okna klasycznego (zapisane ramki dawnej kolumny i dawnego okna 760 pt zostają nieużywane).
  static let autosave = "moduleONE.settings.classic"

  private override init() {
    controller = SettingsController()
    window = SettingsPanelWindow.classic(size: WindowTokens.Classic.size, title: "Settings")
    super.init()
    window.setFrameAutosaveName(SettingsWindow.autosave)
    window.delegate = self
    let c = controller
    window.contentView = SettingsClassicHost(rootView: SettingsRoot(controller: c))
    window.install(state: { c.state }, actions: { c.actions })
    controller.closeWindow = { [weak self] in self?.window.close() }
  }

  func windowWillClose(_ notification: Notification) {
    controller.stop()
    if SettingsWindow.current === self { SettingsWindow.current = nil }
  }
}

/// Gospodarz widoku okna klasycznego: rozmiar daje okno (treść przewija się w środku). Pierwszy klik w nieaktywne
/// okno tylko je aktywuje: nie trafia w kontrolkę (Allow urządzenia, Unlock, wyłączenie ochrony).
final class SettingsClassicHost: NSHostingView<SettingsRoot> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
}

/// Gospodarz widoku: okno ma rozmiar treści z marginesem na cień; przy zmianie wysokości górna krawędź stoi.
final class SettingsHost: NSHostingView<AnyView> {
  required init(rootView: AnyView) {
    super.init(rootView: AnyView(rootView.padding(WindowTokens.frameMargin).fixedSize()))
    sizingOptions = [.intrinsicContentSize]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    fit()
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Okno dopasowane do treści, górna krawędź na miejscu.
  func fit() {
    guard let w = window else { return }
    let size = intrinsicContentSize
    guard size.width > 0, size.height > 0 else { return }
    let f = w.frame
    let target = NSRect(x: f.minX, y: f.maxY - size.height, width: size.width, height: size.height)
    if abs(f.height - size.height) > 0.5 || abs(f.width - size.width) > 0.5 {
      DispatchQueue.main.async { w.setFrame(target, display: true) }
    }
  }
}

struct SettingsRoot: View {
  @ObservedObject var controller: SettingsController
  var body: some View { SettingsView(state: controller.state, actions: controller.actions) }
}
