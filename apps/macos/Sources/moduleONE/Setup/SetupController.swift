// Kontroler okna „Repair modularOS” (WP-ENABLER etap 2, zlecenie pkt 4–8): uruchamia WYŁĄCZNIE silnik z własnego bundla
// (`Contents/Resources/enabler/bin/modularos-setup`, K-1) zamkniętą listą wywołań `SetupInvocation` (argv, bez powłoki,
// środowisko z listy dozwolonej), prowadzi automat `SetupSession` w zakresie okna (K-9), nakłada stany z aplikacji
// na wiersze `daemon`, `hooks` (D-5), `plugin-on`, `fda`, przekazuje kroki z hasłem i logowaniem do Terminala
// (`TerminalHandoff`: plik `.command` 0700 w katalogu aplikacji, `open -a Terminal`, odczyt pliku zdarzeń), także
// cofnięcia `clt` i `brew` (K-7), zapisuje zgody przez `consent set … --source app`, czyta rejestr i prowadzi
// budowniczego vaulta (`builder prepare` + trasy demona na 127.0.0.1). Hasło: tylko `sudo` w Terminalu; aplikacja nie
// ma własnego pola hasła ani pomocnika `SUDO_ASKPASS`, nie woła `osascript` i nie zmienia trybu pozwoleń Claude Code.
// Log tylko klasami (identyfikatory kroków i kody), bez ścieżek, nazw rozmów i wyjścia poleceń. Tylko wątek główny.
import AppKit
import MOCore

// `@unchecked Sendable`: cały stan żyje na wątku głównym; wyniki silnika i HTTP wracają przez `DispatchQueue.main`.
final class SetupController: ObservableObject, @unchecked Sendable {
  static let shared = SetupController()

  @Published private(set) var view = SetupViewState()
  /// Zdanie o prośbie agenta dla bieżącej strony (`modularos show installed|sources|this-mac`); nil = bez prośby.
  @Published private(set) var agentShown: String?
  /// Prośby agenta o strony tego okna (klucz: strona, którą okno pokazuje); zdejmowane przy zamknięciu okna.
  private var showRequests: [SetupPage: AgentShowRequest] = [:]
  /// Znaczniki `app.show` (testy: atrapy).
  var showRequestFor: (String) -> AgentShowRequest? = { AgentShowRequests.shared.request(for: $0) }
  var clearShowRequest: (String) -> Void = { AgentShowRequests.shared.clear($0) }

  /// „Continue to the tour →” i zamknięcie okna z minimum przy pierwszym uruchomieniu (integrator: `AppDelegate`).
  var onContinueToTour: (() -> Void)?
  /// Zamknięcie okna z kodu (ustawia okno).
  var closeWindow: (() -> Void)?
  /// Tryb instalacji (testy podmieniają): strona zgód w gotowej aplikacji to „Your vault” (`SetupPage.shown`).
  var installMode: InstallMode = ReadyAppWiring.mode
  private var readyApp: Bool { installMode == .readyApp }
  /// Stan startu gotowej aplikacji przy zamknięciu okna: decyzja startu i to, czy przepięcie trwa (testy podmieniają).
  var closeState: () -> (start: ReadyAppStart, busy: Bool) = {
    (ReadyAppWiring.shared.start, ReadyAppWiring.shared.flow.busy)
  }
  /// Wyjście z tej kopii aplikacji (testy podmieniają).
  var terminateApp: () -> Void = { NSApp.terminate(nil) }

  // MARK: silnik

  let engineLocation: Result<String, SetupEngineLocateError>
  private let env: [String: String]
  private var client: SetupEngineClient?
  private var handles: [Int: StreamingProcessHandle] = [:]
  private var sideHandles: [UUID: StreamingProcessHandle] = [:]

  // MARK: stan

  private var session = SetupSession(scope: .appWindow)
  private var book = SetupConsentBook()
  private var selection: Set<SetupConsentID> = []
  private var folders: [String] = []
  private var consentsLoaded = false
  private var permissionsNote: String?
  /// Ostatni zapis zgód przerwany przez silnik (osobne pole stanu, nie zdanie w `permissionsNote`).
  private var consentSaveFailure: SetupPermissionsVM.SaveFailure?
  private var folderError: String?
  private var savingConsents = false
  private var consentsLoadError: String?
  private var ledger: [SetupLedgerRow] = []
  /// Polecenie `modularos` i notka dla Claude na stronie „Installed by modularOS” (stan z `dockd agent-link status`).
  private lazy var agentLink: SetupAgentLinkInstalled = {
    let a = SetupAgentLinkInstalled()
    a.changed = { [weak self] in self?.rebuild() }
    return a
  }()
  private var undo = SetupUndoRun()
  private var undoMessage: String?
  private var vaultPath = ""
  private var vaultPathKnown = false
  /// Odczyty `vault.path` w drodze (Hub pokazuje „Checking…” do pierwszej odpowiedzi).
  private var vaultReads = 0
  private var lastTranscript = SetupTranscript()
  private var pluginOnSkipped = false
  private var groupOpen = false
  /// Zwinięte zgody techniczne „Done in Terminal” na stronie Permissions (rozwija „Show”).
  private var techOpen = false
  private var groupTouched = false
  private var drawerHidden = false
  private var sheet: SetupVaultSheetVM?
  private var page: SetupPage = .permissions
  /// Ekran i fokus kolumny okna; `columnPage`: strona, dla której kolumna stoi (zmiana strony otwiera ją od góry).
  private var column = SetupColumn()
  private var columnPage: SetupPage = .permissions
  private(set) var firstRun = false
  private(set) var windowOpen = false
  private var lastCheckAt: Date?
  private var timer: Timer?
  private var observers: [UUID: () -> Void] = [:]
  private var queueWatch = SetupQueueWatch()
  /// Koniec „Fix everything” (`true` = bez błędu i bez „Stop”): kolejność okien pierwszego uruchomienia zamyka wtedy
  /// okno Set Up, jeśli gest uruchomienia usługi padł w trakcie kolejki.
  var onQueueEnded: ((Bool) -> Void)?
  /// „Fix everything” trwa (także wstrzymane na „Your turn”).
  var queueActive: Bool { session.queueActive }

  private struct TerminalRun {
    var step: SetupStepID
    var command: TerminalHandoffCommand
    var events: String
    var reader = TerminalEventsReader()
  }
  private var terminal: TerminalRun?

  private var builder: VaultBuilderRun?
  private var builderMessage: String?
  private var markers: [String: VaultBuilderMarker] = [:]
  private let builderClient = VaultBuilderClient(poster: LocalDaemonPoster(port: AppConfig.paths.port))

  private init() {
    let pe = ProcessInfo.processInfo.environment
    // Gotowa aplikacja: silnik w trybie `MO_SETUP_MODE=app` (tryb z paczki, nie ze środowiska procesu).
    env = SetupEngineLocator.environment(from: pe, mode: ReadyAppWiring.mode)
    // Ścieżka deweloperska tylko poza bundlem .app (swift run, uprząż), nigdy w zainstalowanej aplikacji.
    let dev = Bundle.main.bundleURL.pathExtension.lowercased() == "app" ? nil : pe["MO_SETUP_ENGINE"]
    engineLocation = SetupEngineLocator.locate(resourcesDirectory: Bundle.main.resourceURL, developerPath: dev)
    if case let .success(path) = engineLocation {
      client = SetupEngineClient(executable: path, environment: env, cwd: NSHomeDirectory(), runner: StreamingProcess(),
                                 queue: DispatchQueue(label: "modularos.setup.engine"))
    }
    view.noEngine = client == nil
    ReadyAppWiring.shared.onChange = { [weak self] in self?.refreshOverlays(); self?.rebuild() }
  }

  /// Kontroler z podanym klientem silnika (testy: atrapa wykonawcy zamiast procesu). Bez podpięcia do
  /// `ReadyAppWiring`, okna i zegara; logika akcji ta sama co w `shared`.
  init(testClient: SetupEngineClient) {
    env = testClient.environment
    engineLocation = .success(testClient.executable)
    client = testClient
  }

  var hasEngine: Bool { client != nil }

  // MARK: obserwatorzy (Health Check)

  @discardableResult
  func observe(_ f: @escaping () -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }

  /// Wiersz „This Mac” dla Health Check (D-3).
  var healthLine: SetupHealthLine {
    if client == nil { return .make(verdict: nil, noEngine: true) }
    if case .failed = session.phase { return .make(verdict: nil, failed: true, repair: true) }
    return .make(verdict: lastCheckAt == nil ? nil : session.verdict, repair: true)
  }

  /// Stany kroków do raportu (bez logów i treści).
  var reportLine: String { SetupHealthLine.reportLine(session.checklist.rows) }

  /// Health Check otwarty: świeży `check`, gdy okno Setup jest zamknięte i ostatni starszy niż minuta.
  func refreshForHealth() {
    guard client != nil, !windowOpen, session.runningToken == nil else { return }
    if let t = lastCheckAt, Date().timeIntervalSince(t) < 60 { return }
    loadConsents { [weak self] in self?.send(.start) }
  }

  // MARK: okno

  func windowOpened(page p: SetupPage, firstRun fr: Bool) {
    page = SetupPage.shown(p, readyApp: readyApp)
    column.openPage()
    firstRun = fr || firstRun
    guard !windowOpen else { rebuild(); return }
    windowOpen = true
    log("setup.window open page=\(p.rawValue) first=\(fr)")
    session = SetupSession(consents: session.consents, showMeFirst: session.showMeFirst, scope: .appWindow)
    queueWatch = SetupQueueWatch()
    if page == .installed { agentLink.load() }
    guard client != nil else { rebuild(); return }
    loadConsents { [weak self] in
      self?.loadVaultPath()
      self?.send(.start)
      self?.loadLedger()
    }
    timer?.invalidate()
    let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
    rebuild()
  }

  func show(page p: SetupPage) {
    page = SetupPage.shown(p, readyApp: readyApp)
    column.openPage()
    if page == .installed { loadLedger(); agentLink.load() }
    rebuild()
  }

  /// Ekran listy operacji (`screens`), który otwiera daną stronę okna; nil = strona bez ekranu.
  static func showScreen(_ p: SetupPage) -> String? {
    switch p {
    case .installed: return "installed"
    case .permissions: return "sources"
    case .mac: return "this-mac"
    default: return nil
    }
  }

  /// Okno pokazane na stronie `p` (przed zamianą strony zgód na „Your vault”): prośba agenta o tę stronę, jeśli jest,
  /// daje zdanie pod tytułem do zamknięcia okna.
  func noteShowRequest(requested p: SetupPage) {
    guard let id = Self.showScreen(p), let r = showRequestFor(id) else { return }
    showRequests[SetupPage.shown(p, readyApp: readyApp)] = r
    rebuild()
  }

  /// Zamknięcie okna: znaczniki próśb agenta o strony okna znikają razem ze zdaniem.
  func clearShowRequests() {
    for r in showRequests.values { clearShowRequest(r.screen) }
    showRequests = [:]
    if agentShown != nil { agentShown = nil }
  }

  /// Zamknięcie okna: przy pierwszym uruchomieniu z ukończonym minimum — akt 1 zamknięty i start przewodnika.
  func windowClosed() {
    windowOpen = false
    clearShowRequests()
    timer?.invalidate()
    timer = nil
    for h in handles.values { h.cancel() }
    handles = [:]
    if case .waiting(_, .terminal) = session.phase { _ = session.handle(.stop) }
    log("setup.window close")
    // Gotowa aplikacja bez wyboru albo z „keep the source build”: bez usługi ta kopia nie ma po co działać, a trzymałaby
    // blokadę jednej instancji (budowa ze źródeł by się nie otworzyła). Zamknięcie okna niczego nie zmienia.
    let cs = closeState()
    if cs.start.quitsWithWindow, !cs.busy {
      log("setup.window close → koniec tej kopii")
      DispatchQueue.main.async { [weak self] in self?.terminateApp() }
      return
    }
    if SetupGate.startsTour(firstRun: firstRun, canContinue: session.checklist.canContinueToTour) {
      SetupGate.markAct1Done(storage: UserDefaults.standard)
      firstRun = false
      onContinueToTour?()
    }
    rebuild()
  }

  // MARK: akcje widoku

  func perform(_ a: SetupAction) {
    // „Undo…” przy poleceniu i notce dla Claude: własny arkusz i `agent-link uninstall` (nie rejestr instalatora).
    if agentLink.handle(a) { rebuild(); return }
    switch a {
    case let .page(p):
      page = SetupPage.shown(p, readyApp: readyApp)
      column.openPage()
      if page == .installed { loadLedger(); agentLink.load() }
      if page == .vault { loadPlanMarkers() }
    case let .toggleConsent(id, on): toggleConsent(id, on)
    case .toggleTechDone: techOpen.toggle()
    case .addFolder: addFolder()
    case let .removeFolder(p):
      folders.removeAll { $0 == p }
      if folders.isEmpty { selection.remove(.files) }
    case .continueConsents: saveConsents()
    case let .fix(id): withVaultDefault(needed: id == .vault || id == .plugin || id == .claudePerms) { [weak self] in
      self?.drawerHidden = false
      self?.send(.fix(id))
    }
    case let .run(id): send(.run(id))
    case .fixEverything: withVaultDefault(needed: true) { [weak self] in
      self?.drawerHidden = false
      self?.send(.fixEverything)
    }
    case .stop:
      if terminal?.command == .fix { terminal = nil }
      send(.stop)
    case .recheck: send(.recheck)
    case let .showMeFirst(on): send(.showMeFirst(on))
    case .toggleGroup:
      groupTouched = true
      groupOpen.toggle()
    case .hideDrawer: drawerHidden = true
    case let .openTerminal(id): send(.fix(id))
    case .changeVault: openSheet()
    case .openObsidian: openVaultInObsidian()
    case .skipPluginOn:
      pluginOnSkipped = true
      refreshOverlays()
    case .continueToTour:
      guard firstRun else { closeWindow?(); return }
      SetupGate.markAct1Done(storage: UserDefaults.standard)
      firstRun = false
      closeWindow?()
      onContinueToTour?()
      return
    case .done: closeWindow?()
    case let .copy(text):
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      undoMessage = SetupCopy.copied
    case .openConnectors: openConnectors()
    case .openFullDiskAccess:
      if let u = URL(string: FullDiskAccessProbe.settingsURL) { NSWorkspace.shared.open(u) }
    case .startBuilder: startBuilder()
    case .stopBuilder: runBuilder(builder.map { var b = $0; let fx = b.handle(.stop); builder = b; return fx } ?? [])
    case let .undo(rid): beginUndo(rid)
    case .confirmUndo: runUndo(undo.confirm())
    case .cancelUndo: runUndo(undo.dismiss())
    case let .sheetMode(new): sheet?.createNew = new; updateSheet()
    case let .sheetName(n): sheet?.name = n; updateSheet()
    case .sheetChooseFolder: chooseExistingVault()
    case .sheetSave: saveSheet()
    case .sheetCancel: sheet = nil
    case .useThisApp: ReadyAppWiring.shared.handle(.useThisApp)
    case .keepSourceBuild: ReadyAppWiring.shared.handle(.keepSource)
    case .confirmSwitch: ReadyAppWiring.shared.handle(.confirm)
    case .cancelSwitch: ReadyAppWiring.shared.handle(.cancel)
    case .revertSwitch: ReadyAppWiring.shared.handle(.revert)
    case .quitThisCopy: NSApp.terminate(nil)
    case .nav(.close):
      closeWindow?()
      return
    case let .nav(n): column.apply(n)
    }
    rebuild()
  }

  // MARK: wywołania silnika

  @discardableResult
  private func call(_ inv: SetupInvocation, onEvent: ((SetupEvent) -> Void)? = nil,
                    done: @escaping (SetupEngineOutcome, SetupTranscript) -> Void) -> StreamingProcessHandle? {
    guard let c = client else { return nil }
    return c.start(inv, onEvent: { e in
      guard let f = onEvent else { return }
      DispatchQueue.main.async { f(e) }
    }, completion: { o, t in
      DispatchQueue.main.async { done(o, t) }
    })
  }

  /// Wywołanie poboczne (zgody, rejestr, konfiguracja) — nie przez automat, ale z anulowaniem przy zamknięciu.
  private func side(_ inv: SetupInvocation, done: @escaping (SetupEngineOutcome, SetupTranscript) -> Void) {
    let id = UUID()
    let h = call(inv) { [weak self] o, t in
      self?.sideHandles[id] = nil
      done(o, t)
    }
    if let h { sideHandles[id] = h }
  }

  private static func exitCode(_ o: SetupEngineOutcome) -> Int32 {
    switch o {
    case let .finished(e): return e.exit
    case let .plain(x, _): return x
    case .contract, .process, .invalid: return -1
    }
  }

  // MARK: automat

  private func send(_ i: SetupSessionInput) {
    queueWatch.sent(i)
    let fx = session.handle(i)
    execute(fx)
    rebuild()
  }

  private func execute(_ fx: [SetupSessionEffect]) {
    for e in fx {
      switch e {
      case let .invoke(t, inv):
        if case .check = inv { log("setup.check") } else if case let .fix(ids, dry) = inv {
          log("setup.fix \(ids.map(\.rawValue).joined(separator: ","))\(dry ? " dry" : "")")
        }
        handles[t] = call(inv, onEvent: { [weak self] ev in
          guard let self else { return }
          _ = self.session.handle(.engineEvent(token: t, ev))
          self.rebuild()
        }, done: { [weak self] o, tr in
          guard let self else { return }
          self.handles[t] = nil
          self.lastTranscript = tr
          self.afterEngine(inv, o)
          self.send(.engineFinished(token: t, o))
        })
        if handles[t] == nil { send(.engineFinished(token: t, .invalid(.badValue))) }
      case let .cancel(t):
        handles[t]?.cancel()
      case let .openTerminal(id):
        openTerminal(id, .fix)
      case let .appFix(id):
        appFix(id)
      case let .human(id):
        log("setup.human \(id.rawValue)")
        openConnectors()
      }
    }
  }

  private func afterEngine(_ inv: SetupInvocation, _ o: SetupEngineOutcome) {
    let code = SetupController.exitCode(o)
    switch inv {
    case .check:
      lastCheckAt = Date()
      log("setup.check end \(code)")
      DispatchQueue.main.async { [weak self] in self?.refreshOverlays(); self?.notify() }
    case let .fix(ids, false):
      log("setup.fix end \(ids.map(\.rawValue).joined(separator: ",")) \(code)")
      // Po udanym kroku `vault`: otwarcie vaulta w Obsidianie (zlecenie pkt 5).
      if ids.contains(.vault), code == 0 { openVaultInObsidian() }
      loadLedger()
    default:
      break
    }
  }

  /// D-7: pusty `vault.path` przed pierwszą naprawą dostaje `~/Vaults/My vault`.
  private func withVaultDefault(needed: Bool, _ then: @escaping () -> Void) {
    guard needed, vaultPathKnown, vaultPath.isEmpty else { then(); return }
    let p = SetupVaultDefault.path(home: NSHomeDirectory())
    guard let inv = try? SetupInvocation.configSet(.vaultPath, value: p, rule: rule()) else { then(); return }
    side(inv) { [weak self] o, _ in
      if SetupController.exitCode(o) == 0 { self?.vaultPath = p }
      then()
    }
  }

  private func rule() -> SetupFolderRule {
    SetupFolderRule(home: NSHomeDirectory(), vault: vaultPath.isEmpty ? nil : vaultPath)
  }

  private func loadVaultPath() {
    vaultReads += 1
    side(.configGet(.vaultPath)) { [weak self] o, _ in
      guard let self else { return }
      let before = (self.vault, self.vaultChecking)
      self.vaultReads = max(0, self.vaultReads - 1)
      if case let .plain(0, out) = o {
        self.vaultPath = out.trimmingCharacters(in: .whitespacesAndNewlines)
        self.vaultPathKnown = true
      } else if case .plain = o {
        self.vaultPath = ""
        self.vaultPathKnown = true
      }
      self.rebuild()
      if self.vault != before.0 || self.vaultChecking != before.1 { self.notify() }
    }
  }

  /// Folder vaultu wybrany w Set Up (`vault.path` silnika); nil = jeszcze nie wiadomo albo nie wybrano.
  var vault: String? { vaultPathKnown && !vaultPath.isEmpty ? vaultPath : nil }

  /// Vault jeszcze nieznany, a jego odczyt trwa.
  var vaultChecking: Bool { !vaultPathKnown && vaultReads > 0 }

  /// Odczyt `vault.path` dla innych okien (Hub) przy zamkniętym oknie Set Up; otwarte okno czyta go samo.
  func refreshVault() {
    guard client != nil, !windowOpen else { return }
    loadVaultPath()
  }

  // MARK: stany z aplikacji (daemon, hooks, plugin-on, fda)

  private func tick() {
    refreshOverlays()
    readTerminalEvents()
    if page == .vault || builder?.isRunning == true { loadPlanMarkers() }
  }

  private func refreshOverlays() {
    var probes: [(SetupStepID, SetupAppProbe?)] = []
    switch (ReadyAppWiring.shared.start, StatusMenu.shared.daemonRow) {
    // Gotowa aplikacja przed gestem: usługa niezałożona (nie zepsuta); „Start” mówi, co zmieni.
    case (.waitForSetUp, _): probes.append((.daemon, SetupAppProbe(state: .missing, detail: SetupCopy.serviceStartDetail)))
    case (.chooseFirst, _), (.keepSource, _): probes.append((.daemon, SetupAppProbe(state: .off, detail: SetupCopy.serviceWaitsForChoice)))
    case (_, .running): probes.append((.daemon, SetupAppProbe(state: .ok, detail: "Running.")))
    case (_, .starting): probes.append((.daemon, SetupAppProbe(state: .waiting, detail: "Starting…")))
    case (_, .stopped), (_, .failed): probes.append((.daemon, SetupAppProbe(state: .broken, detail: "Not running. Restart it.")))
    }
    let onboardingDone = OnboardingFlow.setupDone(storage: UserDefaults.standard)
    probes.append((.hooks, SetupHooksRule.overlay(onboardingDone: onboardingDone,
                                                  hooks: HooksMonitor.shared.snapshot.verdict?.state)))
    let pluginOK = session.checklist.row(.plugin)?.state == .ok
    // Silnik mówi „niepotrzebne” (bez zgody na Obsidiana, gotowa aplikacja bez narzędzi vaulta): wiersz zostaje `off`.
    if let r = session.checklist.engineRows[.pluginOn], r.state == .off {
      probes.append((.pluginOn, SetupAppProbe(state: .off, detail: r.detail)))
    } else if pluginOnSkipped {
      probes.append((.pluginOn, SetupAppProbe(state: .off, detail: "Skipped for now.")))
    } else if StatusMenu.shared.agents?.pluginConnected == true {
      probes.append((.pluginOn, SetupAppProbe(state: .ok, detail: "The plugin is on.")))
    } else if pluginOK {
      probes.append((.pluginOn, SetupAppProbe(state: .waiting, detail: "One click in Obsidian.")))
    } else {
      probes.append((.pluginOn, SetupAppProbe(state: .blocked, detail: "Waits for modular-context plugin.")))
    }
    probes.append((.fda, FullDiskAccessProbe.probe(home: NSHomeDirectory(), consents: book.onSet).probe))
    var changed = false
    for (id, p) in probes where session.checklist.overlays[id] != p {
      let fx = session.handle(.appProbe(id, p))
      execute(fx)
      changed = true
    }
    if changed { rebuild(); notify() }
  }

  private func appFix(_ id: SetupStepID) {
    log("setup.appfix \(id.rawValue)")
    switch id {
    case .daemon: AppActions.shared.startDaemonFromSetUp?()
    case .hooks:
      guard OnboardingFlow.setupDone(storage: UserDefaults.standard), let open = AppActions.shared.openStatus else { return }
      open()
      let st = HooksMonitor.shared.snapshot.verdict?.state
      StatusModel.shared.openHooksCard(st == .missing || st == .skipped ? .install : .update)
    case .pluginOn:
      pluginOnSkipped = false
      openVaultInObsidian()
    case .fda:
      if let u = URL(string: FullDiskAccessProbe.settingsURL) { NSWorkspace.shared.open(u) }
    default: break
    }
  }

  private func openVaultInObsidian() {
    guard !vaultPath.isEmpty, let u = SetupController.obsidianURL(vaultPath) else { return }
    log("setup.obsidian open")
    NSWorkspace.shared.open(u)
  }

  /// `obsidian://open?path=<ścieżka>` (cytowanie jak w zapytaniu URL).
  static func obsidianURL(_ path: String) -> URL? {
    var c = URLComponents()
    c.scheme = "obsidian"
    c.host = "open"
    c.queryItems = [URLQueryItem(name: "path", value: path)]
    return c.url
  }

  /// Ustawienia konektorów konta Claude (Gmail, Google Calendar) w przeglądarce — logowanie należy do człowieka.
  static let connectorsURL = "https://claude.ai/settings/connectors"

  private func openConnectors() {
    if let u = URL(string: SetupController.connectorsURL) { NSWorkspace.shared.open(u) }
  }

  // MARK: Terminal

  private static func terminalDir(env: [String: String]) -> URL {
    if let d = ProcessInfo.processInfo.environment["MO_SETUP_APP_DIR"], d.hasPrefix("/") { return URL(fileURLWithPath: d) }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return base.appendingPathComponent("com.receptionos.moduleone/setup", isDirectory: true)
  }

  private func openTerminal(_ id: SetupStepID, _ command: TerminalHandoffCommand) {
    guard case let .success(engine) = engineLocation else { return }
    let dir = SetupController.terminalDir(env: env)
    let fm = FileManager.default
    do {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
      let stamp = Int(Date().timeIntervalSince1970)
      let events = dir.appendingPathComponent("\(command.rawValue)-\(id.rawValue)-\(stamp).ndjson")
      guard fm.createFile(atPath: events.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
        throw CocoaError(.fileWriteUnknown)
      }
      let plan = try TerminalHandoff.plan(step: id, engine: engine, eventsPath: events.path, environment: env,
                                          command: command)
      let file = dir.appendingPathComponent("\(command.rawValue)-\(id.rawValue).command")
      try Data(plan.commandFile.utf8).write(to: file, options: .atomic)
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
      terminal = TerminalRun(step: id, command: command, events: events.path)
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      p.arguments = ["-a", "Terminal", file.path]
      try p.run()
      log("setup.terminal \(command.rawValue) \(id.rawValue)")
    } catch {
      log("setup.terminal błąd \(id.rawValue)")
      if command == .fix { _ = session.handle(.stop) }
    }
  }

  private func readTerminalEvents() {
    guard var t = terminal else { return }
    let events = t.reader.read(path: t.events)
    terminal = t
    guard !events.isEmpty else { return }
    switch t.command {
    case .fix:
      for e in events {
        execute(session.handle(.terminalEvent(e)))
        if case .end = e { terminal = nil }
      }
    case .undo:
      for e in events {
        if case let .end(x) = e {
          terminal = nil
          runUndo(undo.terminalEnded(exit: x.exit))
        }
      }
    }
    rebuild()
  }

  // MARK: zgody

  func loadConsents(then: (() -> Void)? = nil) {
    guard client != nil else { then?(); return }
    side(.consentCatalog) { [weak self] o, cat in
      guard let self else { return }
      guard SetupController.exitCode(o) == 0 else {
        self.consentsLoadError = SetupCopy.updateApp
        self.rebuild()
        then?()
        return
      }
      self.side(.consentList) { [weak self] o2, list in
        guard let self else { return }
        self.book = SetupConsentBook(catalog: SetupConsentBook.events(cat),
                                     list: SetupController.exitCode(o2) == 0 ? SetupConsentBook.events(list) : [])
        if !self.consentsLoaded {
          self.selection = self.book.initialSelection()
          self.folders = self.book.consent(.files)?.folders ?? []
          self.consentsLoaded = true
        }
        self.consentsLoadError = nil
        _ = self.session.handle(.consents(self.book.onSet))
        self.builder?.update(consents: self.book.onSet, fullDiskAccessOK: self.fdaOK)
        self.rebuild()
        then?()
      }
    }
  }

  private var fdaOK: Bool { session.checklist.row(.fda)?.state == .ok }

  private func toggleConsent(_ id: SetupConsentID, _ on: Bool) {
    permissionsNote = nil
    consentSaveFailure = nil
    folderError = nil
    // Cofnięcie zgody na dane działa od razu (granica produktu 1) i mówi, że notatek nie usuwa.
    if !on, id.group == .data, book.isOn(id) {
      selection.remove(id)
      if id == .files { folders = [] }
      log("setup.consent off \(id.rawValue)")
      side(.consentSet(id, on: false, paths: [], source: .app)) { [weak self] _, _ in
        self?.permissionsNote = SetupCopy.revokedNote
        self?.loadConsents()
      }
      return
    }
    if on { selection.insert(id) } else { selection.remove(id) }
    if id == .files, on, folders.isEmpty { addFolder() }
  }

  private func addFolder() {
    guard folders.count < SetupFolderRule.maxFolders else { folderError = SetupCopy.foldersMax; return }
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.allowsMultipleSelection = false
    p.directoryURL = FileManager.default.homeDirectoryForCurrentUser
    p.prompt = SetupCopy.addFolder.replacingOccurrences(of: "…", with: "")
    let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
      guard let self else { return }
      defer { self.rebuild() }
      guard r == .OK, let path = p.url?.standardizedFileURL.path else {
        if self.folders.isEmpty { self.selection.remove(.files) }
        return
      }
      do {
        let f = try self.rule().folder(path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: f, isDirectory: &isDir), isDir.boolValue else {
          self.folderError = SetupCopy.folderMissing
          return
        }
        if !self.folders.contains(where: { $0.lowercased() == f.lowercased() }) { self.folders.append(f) }
        self.selection.insert(.files)
      } catch {
        self.folderError = SetupController.pathSentence(error)
        if self.folders.isEmpty { self.selection.remove(.files) }
      }
    }
    if let w = NSApp.keyWindow { p.beginSheetModal(for: w, completionHandler: done) } else { done(p.runModal()) }
  }

  static func pathSentence(_ e: Error) -> String {
    switch e as? SetupPathError {
    case .forbidden(let what)?: return "modularOS never reads \(what). Pick another folder."
    case .outsideHome?: return "Pick a folder inside your home folder."
    case .isHome?: return "Pick a folder inside your home folder, not the whole home folder."
    case .insideVault?, .containsVault?: return "Pick a folder outside your vault."
    case .tooMany?: return SetupCopy.foldersMax
    case .duplicate?: return "This folder is already on the list."
    case .badCharacters?: return "This folder name has characters modularOS cannot pass on safely."
    default: return "modularOS cannot use this folder."
    }
  }

  private func saveConsents() {
    folderError = nil
    let changes: [SetupInvocation]
    do {
      changes = try book.changes(to: selection, folders: folders, rule: rule())
    } catch {
      folderError = SetupController.pathSentence(error)
      return
    }
    savingConsents = true
    permissionsNote = nil
    consentSaveFailure = nil
    runConsentChanges(changes)
  }

  /// `done`: ile wywołań tego zapisu silnik już przyjął (przy odmowie: zdanie, czy coś się zapisało).
  private func runConsentChanges(_ rest: [SetupInvocation], done: Int = 0) {
    guard let first = rest.first else {
      loadConsents { [weak self] in
        guard let self else { return }
        self.savingConsents = false
        // Ze strony zgód (budowa ze źródeł) dalej na This Mac; ze strony „Your vault” (gotowa aplikacja) zostaje.
        if self.page == .permissions { self.page = .mac }
        self.send(.recheck)
      }
      return
    }
    if case let .consentSet(id, on, _, _) = first { log("setup.consent \(on ? "on" : "off") \(id.rawValue)") }
    side(first) { [weak self] o, t in
      guard let self else { return }
      if SetupController.exitCode(o) != 0 {
        // Odmowa w połowie listy: wcześniejsze zgody już zapisane. Zdanie przy „Save” mówi to po ludzku (tytuł źródła
        // z katalogu zgód), a okno czyta zapisany stan na nowo, więc „Save” ponawia tylko to, czego brakuje. Surowy
        // powód silnika (z identyfikatorem zgody) idzie tylko do logu.
        let raw = t.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        var detail = SetupCopy.updateApp
        if !raw.isEmpty, case let .consentSet(id, _, _, _) = first {
          detail = SetupCopy.Classic.notSaved(self.book.consent(id)?.title ?? id.rawValue)
        }
        log("setup.consent refused exit=\(SetupController.exitCode(o)) " + raw.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
        self.consentSaveFailure = SetupPermissionsVM.SaveFailure(partial: done > 0, detail: detail)
        self.loadConsents { [weak self] in
          self?.savingConsents = false
          self?.rebuild()
        }
        return
      }
      self.runConsentChanges(Array(rest.dropFirst()), done: done + 1)
    }
  }

  // MARK: vault (arkusz „Change…”)

  private func openSheet() {
    var s = SetupVaultSheetVM()
    if !vaultPath.isEmpty {
      s.createNew = !FileManager.default.fileExists(atPath: vaultPath)
      s.name = (vaultPath as NSString).lastPathComponent
      if !s.createNew { s.existingPath = vaultPath }
    }
    sheet = s
    updateSheet()
  }

  private func updateSheet() {
    guard var s = sheet else { return }
    let raw = s.createNew ? SetupVaultPath.suggested(home: NSHomeDirectory(), name: s.name) : s.existingPath
    s.error = nil
    s.warnings = []
    s.path = ""
    if !raw.isEmpty {
      do {
        let v = try SetupVaultPath.check(raw, rule: SetupFolderRule(home: NSHomeDirectory()))
        s.path = v.path
        s.warnings = v.warnings.map(SetupVaultDefault.warning)
        if s.createNew, let items = try? FileManager.default.contentsOfDirectory(atPath: v.path), !items.isEmpty {
          s.error = "A folder with this name already has files. Pick another name, or choose Use a vault I already have."
        }
      } catch {
        s.error = SetupController.pathSentence(error)
      }
    }
    sheet = s
  }

  private func chooseExistingVault() {
    let p = NSOpenPanel()
    p.canChooseDirectories = true
    p.canChooseFiles = false
    p.allowsMultipleSelection = false
    p.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Vaults")
    let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
      guard let self, r == .OK, let path = p.url?.standardizedFileURL.path else { return }
      self.sheet?.existingPath = path
      self.updateSheet()
      self.rebuild()
    }
    if let w = NSApp.keyWindow { p.beginSheetModal(for: w, completionHandler: done) } else { done(p.runModal()) }
  }

  private func saveSheet() {
    guard let s = sheet, !s.path.isEmpty, s.error == nil,
          let inv = try? SetupInvocation.configSet(.vaultPath, value: s.path, rule: SetupFolderRule(home: NSHomeDirectory()))
    else { return }
    side(inv) { [weak self] o, t in
      guard let self else { return }
      if SetupController.exitCode(o) == 0 {
        self.vaultPath = s.path
        self.vaultPathKnown = true
        self.sheet = nil
        self.send(.recheck)
      } else {
        self.sheet?.error = t.stderrTail.isEmpty ? SetupCopy.updateApp : t.stderrTail
      }
      self.rebuild()
    }
  }

  // MARK: rejestr i cofanie

  private func loadLedger() {
    guard client != nil else { return }
    side(.ledger) { [weak self] o, t in
      guard let self, SetupController.exitCode(o) == 0 else { return }
      self.ledger = SetupLedger.rows(t)
      self.rebuild()
    }
  }

  private func beginUndo(_ rid: String) {
    undoMessage = nil
    guard let row = ledger.first(where: { "\($0.rawID)|\($0.ts)" == rid }) else { return }
    log("setup.undo \(row.rawID)")
    runUndo(undo.begin(row))
  }

  private func runUndo(_ fx: [SetupUndoEffect]) {
    for e in fx {
      switch e {
      case let .invoke(t, inv):
        side(inv) { [weak self] o, tr in
          guard let self else { return }
          self.runUndo(self.undo.finished(token: t, exit: SetupController.exitCode(o), events: tr.events))
          self.rebuild()
        }
      case let .openTerminal(id):
        openTerminal(id, .undo)
      case .refresh:
        loadLedger()
        send(.recheck)
      }
    }
    switch undo.phase {
    case .done: undoMessage = "Removed. The list below is up to date."
    case let .failed(_, code): undoMessage = "Undo stopped with an error (code \(code)). Nothing else was removed by modularOS; copy the command to run it yourself."
    case .terminal: undoMessage = SetupCopy.terminalOpened + " " + SetupCopy.passwordHint
    default: break
    }
    rebuild()
  }

  // MARK: budowniczy

  private func planURL() -> URL? {
    guard !vaultPath.isEmpty else { return nil }
    return URL(fileURLWithPath: vaultPath).appendingPathComponent(VaultBuilderPlan.planFile)
  }

  private func loadPlan() -> VaultBuilderPlan? {
    guard let u = planURL(), let d = try? Data(contentsOf: u), d.count < 256 * 1024 else { return nil }
    return try? VaultBuilderPlan.decode(d)
  }

  private func loadPlanMarkers() {
    guard let plan = builder?.plan ?? loadPlan() else { return }
    var m: [String: VaultBuilderMarker] = [:]
    for st in plan.stages {
      if let v = VaultBuilderPlan.marker(vault: vaultPath, stage: st, read: { p in
        (try? Data(contentsOf: URL(fileURLWithPath: p))).flatMap { $0.count < 4096 ? String(decoding: $0, as: UTF8.self) : nil }
      }) { m[st.id] = v }
    }
    if m != markers {
      markers = m
      if var b = builder {
        let fx = b.handle(.markers(Set(m.keys)))
        builder = b
        runBuilder(fx)
      }
      rebuild()
    }
  }

  private var builderBlocked: String? {
    if session.checklist.row(.vault)?.state != .ok || vaultPath.isEmpty { return SetupCopy.builderNeedsVault }
    if StatusMenu.shared.daemonRow != .running { return SetupCopy.builderNeedsService }
    return nil
  }

  private func startBuilder() {
    builderMessage = nil
    guard builderBlocked == nil else { builderMessage = builderBlocked; return }
    log("setup.builder start")
    if let plan = loadPlan() {
      begin(plan)
      return
    }
    // Plan leży w vaulcie dopiero po `builder prepare` (dokłada `_claude/budowniczy/`, niczego nie nadpisuje).
    side(.builderPrepare(dryRun: false)) { [weak self] o, _ in
      guard let self else { return }
      let code = SetupController.exitCode(o)
      guard code == 0, let plan = self.loadPlan() else {
        self.builderMessage = code == 12 ? SetupCopy.builderNeedsVault : SetupCopy.Classic.prepareStopped(code, retry: true)
        self.rebuild()
        return
      }
      self.begin(plan)
    }
  }

  private func begin(_ plan: VaultBuilderPlan) {
    var b = builder ?? VaultBuilderRun(vault: vaultPath, plan: plan, consents: book.onSet, fullDiskAccessOK: fdaOK,
                                       done: Set(markers.keys))
    b.update(consents: book.onSet, fullDiskAccessOK: fdaOK)
    _ = b.handle(.markers(Set(markers.keys)))
    let fx = b.handle(.start)
    builder = b
    runBuilder(fx)
    rebuild()
  }

  private func runBuilder(_ fx: [VaultBuilderEffect]) {
    for e in fx {
      switch e {
      case let .invokePrepare(t):
        side(.builderPrepare(dryRun: false)) { [weak self] o, _ in
          self?.feedBuilder(.prepareFinished(token: t, exit: SetupController.exitCode(o)))
        }
      case .invokeStop:
        log("setup.builder stop")
        side(.builderStop) { _, _ in }
      case let .projectsAdd(t, body):
        builderClient.addProject(body: body) { [weak self] r in
          DispatchQueue.main.async { self?.feedBuilder(.projectAdded(token: t, r)) }
        }
      case let .spawn(t, stage, body):
        log("setup.builder spawn \(stage)")
        builderClient.spawn(body: body) { [weak self] r in
          DispatchQueue.main.async { self?.feedBuilder(.spawned(token: t, r)) }
        }
      case let .watch(row):
        builderClient.watch(rowID: row)
      case let .interrupt(row):
        builderClient.interrupt(rowID: row)
      }
    }
  }

  private func feedBuilder(_ i: VaultBuilderInput) {
    guard var b = builder else { return }
    let fx = b.handle(i)
    builder = b
    if case let .failed(f) = b.phase {
      switch f {
      case let .prepare(exit): builderMessage = exit == 12 ? SetupCopy.builderNeedsVault : SetupCopy.Classic.prepareStopped(exit, retry: false)
      case let .project(code), let .spawn(code): builderMessage = SetupCopy.Classic.builderSentence(code)
      case .plan: builderMessage = "The builder plan in your vault looks damaged. Delete _claude/budowniczy/plan.json and press Start."
      }
    } else if b.phase == .stopped {
      builderMessage = SetupCopy.builderStopped
    }
    runBuilder(fx)
    rebuild()
  }

  // MARK: stan widoku

  private func notify() { for o in observers.values { o() } }

  private func rebuild() {
    if let clean = queueWatch.ended(session) { onQueueEnded?(clean) }
    var v = SetupViewState()
    if page != columnPage {
      column.openPage()
      columnPage = page
    }
    v.page = page
    v.column = column
    v.firstRun = firstRun
    v.noEngine = client == nil
    v.permissions = permissionsVM()
    v.mac = macVM()
    v.vault = vaultVM()
    v.installed = installedVM()
    v.vaultSheet = sheet
    if v != view { view = v }
    let line = showRequests[page]?.sentence
    if line != agentShown { agentShown = line }
  }

  private func permissionsVM() -> SetupPermissionsVM {
    var p = SetupPermissionsVM()
    p.loadError = consentsLoadError
    func field(_ c: SetupConsent) -> SetupPermissionsVM.Field {
      let whatsapp = c.id == .whatsapp
      return SetupPermissionsVM.Field(id: c.id, title: c.title, body: c.body,
                                      on: whatsapp ? false : selection.contains(c.id),
                                      doneInTerminal: c.doneInTerminal && selection.contains(c.id),
                                      advanced: whatsapp, enabled: !whatsapp, codexOnMac: Self.codexOnMac(c))
    }
    p.tech = book.fields(.tech).filter(\.available).map(field)
    p.techOpen = techOpen
    p.data = book.fields(.data).filter(\.available).map(field)
    p.folders = folders
    p.missingFolders = Set(folders.filter { !FileManager.default.fileExists(atPath: $0) })
    p.folderError = folderError
    p.note = permissionsNote
    p.saveFailure = consentSaveFailure
    p.saving = savingConsents
    // „Save” ma co zapisać: wybór różni się od zapisanego stanu (zły folder też: zapis go odrzuci i powie dlaczego).
    if let c = try? book.changes(to: selection, folders: folders, rule: rule()) { p.changed = !c.isEmpty } else { p.changed = true }
    p.saved = book.onSet
    return p
  }

  /// Codex na tym Macu widziany przez silnik: silnik podaje go wyłącznie treścią zgody `t.claude` (wtedy Claude Code
  /// jest opcjonalny, `mo_has_codex` w enabler/bin/modularos-setup). To jedyne miejsce, które ją rozpoznaje; okno czyta
  /// flagę `Field.codexOnMac`.
  static let engineCodexBody = "Optional here: Codex is already on this Mac."
  static func codexOnMac(_ c: SetupConsent) -> Bool { c.id == .claude && c.body.hasPrefix(engineCodexBody) }

  private func macVM() -> SetupMacVM {
    let ready = ReadyAppWiring.shared
    var vm = SetupMacVMBuilder.make(session: session, vaultPath: vaultPath, groupOpen: groupOpen, groupTouched: groupTouched,
                                    drawerHidden: drawerHidden, pluginOnSkipped: pluginOnSkipped,
                                    onboardingDone: OnboardingFlow.setupDone(storage: UserDefaults.standard),
                                    transcript: lastTranscript, home: NSHomeDirectory(), mode: installMode,
                                    serviceStart: ready.start == .waitForSetUp)
    vm.fixTakesEnter = ready.start.mainButtonTakesEnter
    guard ReadyAppWiring.mode == .readyApp, ready.showsChoice else { return vm }
    vm.choice = SourceChoiceVMBuilder.make(phase: ready.flow.phase, evidence: ready.collision.evidence, home: NSHomeDirectory())
    if SourceChoiceVMBuilder.pending(ready.flow.phase) || ready.start == .keepSource {
      // Jeden ekran z wyborem: bez listy i bez „Fix everything” (Enter niczego nie zmienia).
      vm.title = SetupCopy.sourceTitle
      vm.lead = SetupCopy.sourceLead
      vm.rows = []
      vm.group = []
      vm.drawer = nil
      vm.obsidianTurn = nil
      vm.canFix = false
      vm.ready = false
      vm.canContinue = false
    }
    return vm
  }

  private func vaultVM() -> SetupVaultVM {
    SetupVaultVMBuilder.make(builder: builder, markers: markers, consents: book.onSet, folders: book.consent(.files)?.folders ?? [],
                             checklist: session.checklist, message: builderMessage, blocked: builderBlocked,
                             home: NSHomeDirectory(), readyApp: readyApp)
  }

  private func installedVM() -> SetupInstalledVM {
    var i = SetupInstalledVM()
    i.rows = ledger.map { r in
      SetupInstalledVM.Row(id: "\(r.rawID)|\(r.ts)", what: r.what, when: SetupInstalledVM.when(r.ts), canUndo: r.canUndo,
                           copy: r.copyText)
    }
    if case let .confirm(id, cmds) = undo.phase {
      i.confirm = (ledger.first { $0.step == id }?.what ?? id.rawValue, cmds)
      i.confirmWarning = SetupCopy.undoWarning(id)
    }
    i.busy = undo.runningToken != nil
    i.message = undoMessage
    agentLink.apply(to: &i)
    return i
  }
}
