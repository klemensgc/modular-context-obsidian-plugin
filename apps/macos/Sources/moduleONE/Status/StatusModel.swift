// Model ekranu „Stan” (D3 v2 §6.1, K0-08a, K0-16, K0-31; WP2-16 — pierwszy pisarz, kolejka pliku 16 → 21a → DT-14
// → WP-ONBOARDING2). WP-ONBOARDING2 §4.1 (okno „modularOS Health”): nad dotychczasowymi wierszami (teraz „Details for
// support”) sekcja „Is it working” (`HealthSummary.rows`, MOCore) z werdyktem i „Your setup” (`HealthSetup.lines`);
// wejście z tych samych źródeł + `GET /api/settings` (reguły powiadomień, Glauka) i migawki menu paska
// (`StatusMenu.agents`: moi agenci, taby, dzwonki). Naprawy `copyClaudeInstall` (schowek) i `enableWidget`.
// DT-14 (K0-86): moduł opcjonalny — bez urządzenia na USB jeden wiersz „wyłączony” (INFO) zamiast wierszy dotyku,
// transportu, obrazu i sterownika; Monitorowanie wejścia bez modułu = INFO. Wiersz wersji: klucze `status.version*`.
// WP2-21a: wiersz „Aktualizacje” z `AppUpdater` (bramka startu: Sparkle, Team ID, klucz G1, kanał; potem ostatnie
// sprawdzenie, kanał domyślny/beta, dostępna wersja, czekanie na bezczynność) — odświeżany przy każdej zmianie stanu
// aktualizatora, poziom z `UpdateTracker.level` (MOCore).
// WP2-wpiecie-3 (K0-32c, K0-40i): teksty wiersza „Aktualizacje” przez `L10n` (`updates.status.*`) i „Zainstaluj
// teraz” (`StatusFix.installUpdate` → `AppUpdater.resumePendingInstall`, ta sama ścieżka co pozycja menu statusu);
// wiersz dotyku z wynikiem otwarcia (`TouchOpenResult`: brak zgody = `kIOReturnNotPermitted` → FAIL i Monitorowanie
// wejścia); w wierszu demona restarty od startu aplikacji i ostatni znany kod wyjścia (`AppDelegate.supervisorHistory`);
// wiersz „Projekty” z `GET /api/projects` (dziś 404 → „—” po WP1-D7; tylko liczba); etykiety sond doctor po polsku
// (`StatusTexts.doctorLabel`, klucze `doctor.*` — identyfikator wiersza zostaje techniczny).
// WP2-26: wiersz „Model mowy” (`voice.model`, D1 v2 §8.2, §11: `model-missing` na tablicy odsyła tutaj) — stan zasobu
// `DictationTranscriber` dla języka tablicy, pobieranie z procentem i „Pobierz model mowy” (`VoiceAssets.install`);
// poziom z `StatusRules.speechModel` (MOCore), przebudowa przy każdej zmianie pobierania (`VoiceAssets.onChange`).
// Zbiera wiersze `{id, grupa, etykieta, poziom, szczegół, naprawa?}` (`StatusRow`, MOCore) z usług aplikacji
// i z demona: nadzorca (`AppDelegate.supervisor`, tylko odczyt), `GET /api/health` (+ `?probe=1` z `X-MC-Dock: 1`
// = sondy `dockd doctor` 1:1, `?probe=1&deep=1` tylko przyciskiem), `GET /api/capabilities`,
// `GET /api/agents?monitor=1` (bez dotykania widza), `GET /api/config`; `HooksMonitor` (WP2-06), `DisplayCoordinator`
// i `ViewerLease.imageProof` (WP2-08/11/20, „obraz niepotwierdzony”), `UsbDisplayDriver`, `Permissions` (WP2-10/24),
// `BoardBridge.trustedDaemon` (WP2-24), `BUILDINFO.json` (`BuildInfo`, K0-08/08a). Reguły poziomów są w MOCore
// (`StatusRules`, `DaemonBundleMatch`, `APIProbe.doctorLines`), teksty tutaj przez `L10n`.
//
// Odświeżanie: przy otwarciu i co 5 s, gdy okno widoczne; sondy doctor przy otwarciu, „Odśwież” i co 30 s; głęboka
// tylko przyciskiem. Wiersz „Rutyny” bez sekcji `routines` w `/api/health` (demon bez W12 = WP1-E11) = „—”.
// Karta „Zaktualizuj hooki” (K0-16, D3 §4.8): podgląd `hooks install --dry-run` (diff, `summary`) → zapis
// `update(expect:)` z wartością `expect` podglądu (K0-15a); `changed-since-preview` → jeden ponowny podgląd.
// Imię właściciela z `/api/config` służy wyłącznie redakcji raportu — Stan pokazuje tylko „ustawione / brak”.
// Wszystko na wątku głównym (odpowiedzi HTTP przerzucane na główną kolejkę). Bez treści w logu.
import AppKit
import MOCore
import Observation
import ServiceManagement

/// Karta „Zaktualizuj hooki” / „Zainstaluj hooki”.
struct HooksCard: Equatable {
  enum Mode: Equatable { case update, install }
  enum Phase: Equatable {
    case idle
    case previewing
    /// Podgląd gotowy: zdanie, diff (monospace) i wartość do `--expect`.
    case preview(summary: String, diff: String, expect: String)
    case writing
    case done(String)
    case failed(String)
  }
  var mode: Mode
  var phase: Phase = .idle
}

@Observable
final class StatusModel {
  static let shared = StatusModel()

  /// Źródła spoza modelu: zgoda Mikrofon, odczyt z usługi i zegar (testy podmieniają je atrapami).
  struct Sources {
    /// Gotowość mikrofonu z tego samego źródła co dyktowanie i `VoiceInfo` (zgoda + obecność wejścia audio).
    var mic: () -> MicAccess = { Permissions.shared.micAccess() }
    var get: (_ port: Int, _ path: String, _ headers: [String: String], _ timeoutMs: Int,
              _ done: @escaping (LocalHTTPResult) -> Void) -> Void = { port, path, headers, timeoutMs, done in
      LocalHTTP.shared.get(port: port, path: path, headers: headers, timeoutMs: timeoutMs, completion: done)
    }
    var now: () -> Date = { Date() }
  }
  static var sources = Sources()

  private(set) var rows: [StatusRow] = []
  /// „Is it working” (WP-ONBOARDING2 §4.1).
  private(set) var healthRows: [StatusRow] = []
  private(set) var verdict = HealthSummary.verdict([])
  /// „Your setup”.
  private(set) var setup: [HealthSetupLine] = []
  private(set) var refreshing = false
  private(set) var deepRunning = false
  private(set) var updatedAt: Date?
  /// Koniec ostatniej sondy (`?probe=1`): godzina „Checked” przy werdykcie.
  private(set) var checkedAt: Date?
  private(set) var hooksCard: HooksCard?

  /// Jednorazowe akcje po najbliższym zakończonym odświeżeniu (np. „Copy report” z Set Up › This Mac).
  @ObservationIgnored private var afterRefresh: [() -> Void] = []
  @ObservationIgnored private var health: APIHealth?
  @ObservationIgnored private var healthReachable = false
  @ObservationIgnored private var probe: APIProbe?
  @ObservationIgnored private var probeError: String?
  @ObservationIgnored private var caps: APICapabilities?
  @ObservationIgnored private var agents: APIAgents?
  @ObservationIgnored private var config: DaemonConfigView?
  @ObservationIgnored private var projects: ProjectCount?
  @ObservationIgnored private var rules: NotificationRules?
  @ObservationIgnored private var glaukaOn: Bool?
  @ObservationIgnored private var menuToken: UUID?
  @ObservationIgnored private var setupToken: UUID?
  @ObservationIgnored private var buildInfo: BuildInfoLoad = .missing
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var ticks = 0
  @ObservationIgnored private var tickets = HealthRefreshTickets()
  @ObservationIgnored private var probeRunning = false
  /// Pliki stanu usługi, do których zmiany nie trafiają (`stores` z `/api/health`).
  @ObservationIgnored private var unsaved: [String] = []
  @ObservationIgnored private var hooksToken: UUID?
  @ObservationIgnored private var displayToken: UUID?
  @ObservationIgnored private var updatesToken: UUID?
  @ObservationIgnored private var rePreviewed = false
  /// Okno widoczne (StatusWindow) — odświeżanie co 5 s tylko wtedy.
  @ObservationIgnored var isVisible: () -> Bool = { false }

  private init() {}

  // MARK: cykl życia okna

  /// Otwarcie okna: pełne odświeżenie z sondami, zegar 5 s, obserwatorzy hooków i koordynatora.
  func start() {
    buildInfo = BuildInfoLoad.load(resourcesDirectory: Bundle.main.resourceURL)
    if hooksToken == nil { hooksToken = HooksMonitor.shared.observe { [weak self] _ in self?.rebuild() } }
    if displayToken == nil { displayToken = DisplayCoordinator.shared.observe { [weak self] _ in self?.rebuild() } }
    if updatesToken == nil { updatesToken = AppUpdater.shared.observe { [weak self] _ in self?.rebuild() } }
    if menuToken == nil { menuToken = StatusMenu.shared.observe { [weak self] in self?.rebuild() } }
    // Wiersz „This Mac” (WP-ENABLER etap 2, D-3): werdykt listy kontrolnej; świeży `check`, gdy stary.
    if setupToken == nil { setupToken = SetupController.shared.observe { [weak self] in self?.rebuild() } }
    SetupController.shared.refreshForHealth()
    VoiceAssets.shared.onChange = { [weak self] in self?.rebuild() }
    refresh(probe: true)
    timer?.invalidate()
    let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  /// Zamknięcie okna: bez zegara i obserwatorów (dane zostają do następnego otwarcia).
  func stop() {
    timer?.invalidate()
    timer = nil
    tickets.invalidate()
    probeRunning = false
    if let t = hooksToken { HooksMonitor.shared.removeObserver(t) }
    if let t = displayToken { DisplayCoordinator.shared.removeObserver(t) }
    if let t = updatesToken { AppUpdater.shared.removeObserver(t) }
    if let t = menuToken { StatusMenu.shared.removeObserver(t) }
    menuToken = nil
    if let t = setupToken { SetupController.shared.removeObserver(t) }
    setupToken = nil
    hooksToken = nil
    displayToken = nil
    updatesToken = nil
    VoiceAssets.shared.onChange = nil
  }

  private func tick() {
    guard isVisible() else { return }
    ticks += 1
    refresh(probe: ticks % 6 == 0)
  }

  // MARK: odczyt z demona

  /// Port demona tej aplikacji (nadzorca) albo z env (tryb deweloperski).
  private var port: Int { StatusModel.supervisor?.paths.port ?? AppConfig.paths.port }

  static var supervisor: DaemonSupervisor? { (NSApp.delegate as? AppDelegate)?.supervisor }

  /// `probe`: także `?probe=1` (sondy doctor). Wyniki w jednym przebiegu — wiersze raz, po wszystkich odpowiedziach.
  /// Lekki odczyt w trakcie sondy nie odrzuca jej wyniku (osobne numery przebiegów, `HealthRefreshTickets`).
  func refresh(probe withProbe: Bool) {
    refreshing = true
    if withProbe { probeRunning = true }
    let ticket = tickets.begin(probe: withProbe)
    let port = self.port
    let group = DispatchGroup()
    var h: (APIHealth?, Bool) = (nil, false)
    var unsavedNow: [String] = []
    var p: (APIProbe?, String?)?
    var c: APICapabilities?
    var a: APIAgents?
    var cfg: DaemonConfigView?
    var prj: ProjectCount = .unavailable
    var st: Data?
    let lock = NSLock()
    func get(_ path: String, guarded: Bool = false, timeoutMs: Int = 2000, _ done: @escaping (Data?) -> Void) {
      group.enter()
      StatusModel.sources.get(port, path, guarded ? ["X-MC-Dock": "1"] : [:], timeoutMs) { r in
        if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody { done(body) } else { done(nil) }
        group.leave()
      }
    }
    get("/api/health") { d in
      let v = d.flatMap { try? APIHealth.decode($0) }
      let u = HealthStores.unsaved(fromHealth: d)
      lock.lock(); h = (v, d != nil); unsavedNow = u; lock.unlock()
    }
    if withProbe {
      get("/api/health?probe=1", guarded: true, timeoutMs: 15_000) { d in
        lock.lock(); defer { lock.unlock() }
        guard let d else { p = (nil, "no-response"); return }
        do { p = (try APIHealth.decode(d).probe, nil) } catch {
          p = (nil, "\(error)")
          Telemetry.noteError(site: .statusProbe, class: Telemetry.errorClass(error))
        }
      }
    }
    get("/api/capabilities") { d in let v = d.flatMap { try? APICapabilities.decode($0) }; lock.lock(); c = v; lock.unlock() }
    get("/api/agents?monitor=1") { d in let v = d.flatMap { try? APIAgents.decode($0) }; lock.lock(); a = v; lock.unlock() }
    get("/api/config", guarded: true) { d in let v = d.flatMap { try? DaemonConfigView.decode($0) }; lock.lock(); cfg = v; lock.unlock() }
    get("/api/settings") { d in lock.lock(); st = d; lock.unlock() }
    // Projekty (tylko liczba, D3 §6.2): trasa D1 §7.3 przychodzi z WP1-D7 — do tego czasu 404 → „—” z powodem.
    group.enter()
    StatusModel.sources.get(port, "/api/projects", [:], 2000) { r in
      var v = ProjectCount.unavailable
      if case let .response(status, body) = r { v = ProjectCount.from(status: status, body: body.count <= LocalHTTP.maxBody ? body : nil) }
      lock.lock(); prj = v; lock.unlock()
      group.leave()
    }
    group.notify(queue: .main) { [weak self] in
      guard let self else { return }
      let readOK = self.tickets.readCurrent(ticket), probeOK = self.tickets.probeCurrent(ticket)
      guard readOK || probeOK else { return }
      lock.lock(); let hh = h, pp = p, cc = c, aa = a, ff = cfg, pc = prj, ss = st, uu = unsavedNow; lock.unlock()
      if readOK {
        if let ss {
          self.rules = NotificationRules.decode(ss)
          self.glaukaOn = SettingsPatch.glauka(fromSettings: ss)
        }
        self.health = hh.0
        self.healthReachable = hh.1
        self.unsaved = uu
        self.caps = cc
        self.agents = aa
        if let ff { self.config = ff }
        self.projects = pc
        self.updatedAt = StatusModel.sources.now()
      }
      if probeOK, let pp {
        self.probe = pp.0
        self.probeError = pp.1
        self.probeRunning = false
        self.checkedAt = StatusModel.sources.now()
      }
      self.refreshing = self.probeRunning
      self.rebuild()
      let pending = self.afterRefresh
      self.afterRefresh = []
      pending.forEach { $0() }
    }
  }

  /// Uruchamia `action` po najbliższym zakończonym odświeżeniu (świeże wiersze w raporcie).
  func whenRefreshed(_ action: @escaping () -> Void) {
    afterRefresh.append(action)
  }

  /// „Głęboka diagnoza” (`?probe=1&deep=1`: `claude -p --model haiku` i sonda Automatyzacji — koszt na przycisku).
  func deepProbe() {
    guard !deepRunning else { return }
    deepRunning = true
    log("stan: głęboka diagnoza (probe=1&deep=1)")
    LocalHTTP.shared.get(port: port, path: "/api/health?probe=1&deep=1", headers: ["X-MC-Dock": "1"], timeoutMs: 60_000) { [weak self] r in
      var probe: APIProbe?
      var err: String? = "no-response"
      if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody {
        do { probe = try APIHealth.decode(body).probe; err = nil } catch {
          err = "\(error)"
          Telemetry.noteError(site: .statusProbe, class: Telemetry.errorClass(error))
        }
      }
      DispatchQueue.main.async {
        guard let self else { return }
        self.deepRunning = false
        if let probe { self.probe = probe }
        self.probeError = err
        log("stan: głęboka diagnoza — \(err ?? "ok")")
        self.rebuild()
      }
    }
  }

  // MARK: raport

  /// Imię właściciela tylko do redakcji (nigdy do wierszy, logu ani raportu).
  var ownerNameForRedaction: String? { config?.ownerName }

  /// Liczba projektów do raportu (`DiagnosticReport.projectCount`); nil = nieznana (dziś: trasa po WP1-D7).
  var projectCount: Int? { projects?.count }

  // MARK: akcje

  /// Czy akcja z wiersza jest dostępna w tej kopii (np. bez nadzorcy nie ma „Uruchom ponownie”).
  func canPerform(_ fix: StatusFix) -> Bool {
    switch fix {
    case .retryDaemon: return AppActions.shared.retryDaemon != nil
    case .updateHooks, .installHooks, .recheckHooks: return HooksMonitor.shared.cli != nil
    case .installDriver: return AppActions.shared.repairDriver != nil
    case .installUpdate: return AppUpdater.shared.pendingInstallVersion != nil
    case .downloadSpeechModel: return VoiceAssets.supported
    case .copyClaudeInstall, .enableWidget: return true
    case .openSetup: return AppActions.shared.openSetup != nil
    case .retryDirect, .retryTransport, .confirmImage, .calibrate, .openPrivacySettings, .openLoginItems, .openInputMonitoring:
      return true
    }
  }

  func perform(_ fix: StatusFix, row id: String) {
    log("stan: akcja \(fix.rawValue)")
    switch fix {
    case .retryDaemon: AppActions.shared.retryDaemon?()
    case .updateHooks: openHooksCard(.update)
    case .installHooks: openHooksCard(.install)
    case .recheckHooks: HooksMonitor.shared.recheck()
    case .confirmImage: ViewerLease.shared.confirmImageSeen()
    case .retryTransport: _ = DisplayCoordinator.shared.retry()
    case .retryDirect: DisplayCoordinator.shared.retryDirect()
    case .installDriver: AppActions.shared.repairDriver?()
    case .calibrate: ModuleBoardController.shared.enterCalibration()
    case .openPrivacySettings:
      if id == "health.terminal" { Permissions.shared.openSettings(.automation) }
      else if id == "health.voice" { Permissions.shared.openSettings(.microphone) }
      else if let p = Permission(rawValue: String(id.dropFirst("perm.".count))) { Permissions.shared.openSettings(p) }
    case .openLoginItems: SMAppService.openSystemSettingsLoginItems()
    case .openInputMonitoring: Permissions.shared.openSettings(.inputMonitoring)
    // Ta sama ścieżka co pozycja menu statusu „Zainstaluj aktualizację X.Y.Z…” (bezczynność → instalacja, praca
    // w toku → pytanie `UpdatePrompt`).
    case .installUpdate: AppUpdater.shared.resumePendingInstall()
    case .downloadSpeechModel: VoiceAssets.shared.install(VoiceLocale(language: BoardWebConfig.language))
    case .copyClaudeInstall:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(OnboardingFlow.claudeInstallHint, forType: .string)
    case .enableWidget: WidgetSettingsStore.app.update { $0.widgetEnabled = true }
    case .openSetup: AppActions.shared.openSetup?(.mac)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh(probe: false) }
  }

  // MARK: karta hooków

  func openHooksCard(_ mode: HooksCard.Mode) {
    hooksCard = HooksCard(mode: mode)
    rePreviewed = false
    previewHooks()
  }

  func closeHooksCard() { hooksCard = nil }

  func previewHooks() {
    guard hooksCard != nil else { return }
    hooksCard?.phase = .previewing
    HooksMonitor.shared.preview { [weak self] r in
      guard let self, self.hooksCard != nil else { return }
      switch r {
      case let .success(out):
        let d = out.document
        if d.result == .preview, let expect = d.expect {
          let diff = d.files.compactMap(\.diff).joined(separator: "\n")
          self.hooksCard?.phase = .preview(summary: d.summary, diff: diff, expect: expect)
        } else if d.result == .unchanged {
          self.hooksCard?.phase = .done(d.summary)
        } else {
          self.hooksCard?.phase = .failed(d.error?.message ?? d.summary)
        }
      case let .failure(f):
        self.hooksCard?.phase = .failed(f.isContract ? StatusTexts.hooksContract : String(format: L10n.t("status.hooks.cliFailed", "The hooks command didn't work (%@)."), f.logDescription))
      }
    }
  }

  /// Zapis z `--expect` podglądu (K0-15a); `changed-since-preview` → jeden automatyczny ponowny podgląd (D3 §4.8).
  func writeHooks() {
    guard case let .preview(_, _, expect)? = hooksCard?.phase else { return }
    hooksCard?.phase = .writing
    HooksMonitor.shared.update(expect: expect) { [weak self] r in
      guard let self, self.hooksCard != nil else { return }
      switch r {
      case let .success(out):
        let d = out.document
        if d.result == .installed || d.result == .unchanged {
          self.hooksCard?.phase = .done(d.summary)
        } else if d.error?.kind == "changed-since-preview", !self.rePreviewed {
          self.rePreviewed = true
          self.previewHooks()
        } else {
          self.hooksCard?.phase = .failed(d.error?.message ?? d.summary)
        }
      case let .failure(f):
        self.hooksCard?.phase = .failed(f.isContract ? StatusTexts.hooksContract : String(format: L10n.t("status.hooks.cliFailed", "The hooks command didn't work (%@)."), f.logDescription))
      }
    }
  }

  // MARK: wiersze

  func rebuild() {
    var out: [StatusRow] = []
    out += appRows()
    out += daemonRows()
    out += hooksRows()
    out += claudeRows()
    out += permissionRows()
    out += moduleRows()
    out += settingsRows()
    out.append(speechModelRow())
    out += routineRows()
    if out != rows { rows = out }
    let h = HealthSummary.rows(healthInput())
    if h != healthRows { healthRows = h }
    let v = HealthSummary.verdict(h)
    if v != verdict { verdict = v }
    let s = HealthSetup.lines(setupInput())
    if s != setup { setup = s }
  }

  // MARK: Health Check (WP-ONBOARDING2 §4.1)

  /// Wejście „Is it working” z tych samych źródeł co wiersze szczegółów.
  func healthInput() -> HealthInput {
    let sup = StatusModel.supervisor
    let hooks = HooksMonitor.shared.snapshot
    let claude: HealthClaude
    if let c = hooks.document?.claude ?? health?.claude {
      if c.path == nil { claude = .missing }
      else if c.minOk == false { claude = .tooOld(version: c.version ?? "?") }
      else { claude = .installed(version: c.version ?? "?") }
    } else {
      claude = caps?.tasks?.reason == "no-claude" ? .missing : .checking
    }
    // Wcięcie z ekranu, nie z geometrii widgetu: w trakcie onboardingu widget nie wystartował, a MacBook wcięcie ma.
    // Pas zastępczy bez wcięcia = `.noNotch`: widget działa u góry na środku, wiersz to tylko informacja.
    let notch = WidgetController.shared.geometry.map { !$0.isVirtual } ?? OnboardingController.builtInNotch()
    let widget: HealthWidget = !WidgetSettingsStore.app.value.widgetEnabled ? .off : notch ? .on : .noNotch
    let launched = AppModeWiring.shared.launched
    let device: DisplayIndicator? = launched.runsDevice
      ? (ModuleDevice.usbPresence == .absent ? .absent : DisplayCoordinator.shared.indicator(imageProof: ViewerLease.shared.imageProof))
      : nil
    let menu = StatusMenu.shared.agents
    return HealthInput(service: HealthService.from(sup?.state, reachable: healthReachable), claude: claude,
                       hooks: hooks.phase == .done ? hooks.verdict?.state : nil,
                       hooksLastEvent: health?.hooks?.lastAt.map(StatusModel.shortClock),
                       automation: StatusModel.healthPermission(Permissions.shared.status(.automation)),
                       pluginTabs: menu.flatMap { $0.pluginConnected ? $0.tabs.count : nil }, widget: widget,
                       microphone: HealthPermission.from(mic: StatusModel.sources.mic()),
                       cloudVoice: WidgetSettingsStore.app.value.cloudVoice, device: device,
                       thisMac: SetupController.shared.healthLine, unsaved: unsaved)
  }

  private func setupInput() -> HealthSetupInput {
    let w = WidgetSettingsStore.app.value
    let mode = AppModeWiring.shared
    let menu = StatusMenu.shared.agents
    let info = Bundle.main.infoDictionary ?? [:]
    var version = ""
    if let v = info["CFBundleShortVersionString"] as? String {
      version = (info["CFBundleVersion"] as? String).map { "\(v) (\($0))" } ?? v
    }
    let u = AppUpdater.shared
    let name = (config?.ownerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    // Migawka agentów liczy się tylko przy działającej usłudze (inaczej „Unknown until the service runs”).
    let known = menu != nil && HealthService.from(StatusModel.supervisor?.state, reachable: healthReachable) == .running
    return HealthSetupInput(mode: mode.current, restartNeeded: mode.restartNeeded, soundsOn: w.soundsOn, rules: rules,
                            bells: menu?.bells ?? 0, focusNames: menu?.focusNames ?? [], mine: menu?.mine ?? 0,
                            others: menu?.others ?? 0, agentsKnown: known, glauka: glaukaOn ?? true,
                            readAloud: w.readAloud, cloudVoice: w.cloudVoice, nameSet: !name.isEmpty, name: name,
                            language: config?.language ?? L10n.language,
                            loginItem: Permissions.shared.status(.loginItem) == .allowed, version: version,
                            updaterStarted: u.started,
                            updatesText: u.started ? StatusTexts.updates(u.rowState, signature: u.signature, beta: u.betaChannel) : "")
  }

  static func healthPermission(_ s: PermissionStatus) -> HealthPermission {
    switch s {
    case .allowed: return .allowed
    case .denied, .restricted: return .denied
    default: return .notAsked
    }
  }

  /// „11:42” (godzina lokalna z ms od epoki).
  static func shortClock(_ ms: Double) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: ms / 1000))
  }

  private func row(_ id: String, _ g: StatusGroup, _ label: String, _ level: StatusLevel, _ detail: String,
                   _ fix: StatusFix? = nil) -> StatusRow {
    StatusRow(id: id, group: g, label: label, level: level, detail: detail, fix: fix)
  }

  private func appRows() -> [StatusRow] {
    let info = Bundle.main.infoDictionary ?? [:]
    var r: [StatusRow] = []
    if let v = info["CFBundleShortVersionString"] as? String, let b = info["CFBundleVersion"] as? String {
      r.append(row("app.version", .app, L10n.t("status.row.version", "Version"), .info, String(format: L10n.t("status.version", "%@ (%@)"), v, b)))
    } else {
      r.append(row("app.version", .app, L10n.t("status.row.version", "Version"), .info, L10n.t("status.version.dev", "Development build")))
    }
    r.append(row("app.build", .app, L10n.t("status.row.build", "Build and components"), buildInfo.info == nil ? .info : .ok, buildInfo.summary))
    let bundle = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    r.append(row("app.location", .app, L10n.t("status.row.location", "App location"), bundle ? .ok : .info,
                 bundle ? Bundle.main.bundlePath : L10n.t("status.location.dev", "binary outside an app bundle (development mode)")))
    let login = Permissions.shared.status(.loginItem)
    r.append(row("app.loginItem", .app, L10n.t("status.row.loginItem", "Open at login"),
                 login == .requiresApproval ? .warn : .info, StatusTexts.permission(login), login == .requiresApproval ? .openLoginItems : nil))
    if let env = (NSApp.delegate as? AppDelegate)?.loginEnv {
      r.append(row("app.loginEnv", .app, L10n.t("status.row.loginEnv", "Login shell environment"), env.isWarning ? .warn : .ok,
                   env.isWarning ? L10n.t("status.loginEnv.fallback", "fallback: only HOME, PATH and LANG — service and tasks without proxy and ANTHROPIC_* variables") : L10n.t("status.loginEnv.ok", "from the login shell")))
    }
    r.append(updatesRow())
    return r
  }

  /// „Aktualizacje” (WP2-21a, K0-07): wyłączone z powodem (build bez Sparkle / podpis adhoc / klucz publiczny nie
  /// ustawiony (G1) / brak kanału), sprawdzono <czas> + kanał, dostępna X.Y.Z, czekanie na bezczynność; przy
  /// instalacji odłożonej „Później” przycisk „Zainstaluj teraz” (D3 §6.1, `StatusRules.updates`).
  private func updatesRow() -> StatusRow {
    let u = AppUpdater.shared
    let state = u.rowState
    let (level, fix) = StatusRules.updates(state, installDeferred: u.pendingInstallVersion != nil)
    return row("app.updates", .app, L10n.t("status.row.updates", "Updates"), level,
               StatusTexts.updates(state, signature: u.signature, beta: u.betaChannel), fix)
  }

  private func daemonRows() -> [StatusRow] {
    var r: [StatusRow] = []
    let sup = StatusModel.supervisor
    let (lvl, fix) = StatusRules.supervisor(sup?.state)
    var supDetail = StatusTexts.supervisor(sup?.state)
    if sup != nil, let h = (NSApp.delegate as? AppDelegate)?.supervisorHistory { supDetail += " · " + StatusTexts.supervisorHistory(h) }
    r.append(row("daemon.state", .daemon, L10n.t("status.row.daemon", "Agents service"), lvl, supDetail, fix))
    let match = DaemonBundleMatch.evaluate(buildInfo: buildInfo.info, daemon: health?.daemon, reachable: healthReachable,
                                           childPID: sup?.childPID)
    var ver = [health?.daemon?.version, health?.daemon?.dockdSHA256.map { "dockd " + String($0.prefix(8)) }].compactMap { $0 }.joined(separator: " · ")
    if let pid = health?.daemon?.pid { ver += (ver.isEmpty ? "" : " · ") + "pid \(pid)" }
    let verDetail = (ver.isEmpty ? "" : ver + " — ") + StatusTexts.bundleMatch(match)
    r.append(row("daemon.version", .daemon, L10n.t("status.row.daemonVersion", "Service version"), match.level, verDetail))
    if let hk = health?.hooks {
      let installed = HooksMonitor.shared.snapshot.verdict.map { $0.state == .current || $0.state == .outdated } ?? false
      let level = StatusRules.hooksTraffic(installed: installed, stats: hk, sessions: health?.sessionsCount)
      let last = hk.lastAt.map(StatusTexts.clock) ?? L10n.t("status.none", "none")
      let detail = String(format: L10n.t("status.hooksTraffic.detail", "events %ld (shim %ld, http %ld), decisions %ld, rejected %ld; last: %@"),
                          hk.observed, hk.shim?.observed ?? 0, hk.http?.observed ?? 0, hk.decided ?? 0, hk.rejected ?? 0, last)
      r.append(row("daemon.hooksTraffic", .daemon, L10n.t("status.row.hooksTraffic", "Hook traffic"), level, detail))
    }
    if let p = probe {
      for (i, l) in p.doctorLines().enumerated() {
        r.append(row("daemon.probe.\(i).\(l.label)", .daemon, StatusTexts.doctorLabel(l.label), l.level, l.detail))
      }
    } else if let e = probeError {
      r.append(row("daemon.probe", .daemon, L10n.t("status.row.probe", "Service probes (doctor)"), healthReachable ? .warn : .info,
                   String(format: L10n.t("status.probe.failed", "no result (%@)"), e)))
    }
    let hostOK = HostLink.shared.connected
    let tcc = health?.tccTerminal ?? "not-checked"
    let hostLevel: StatusLevel = !hostOK && sup != nil ? .warn : tcc == "denied" ? .warn : hostOK ? .ok : .info
    r.append(row("daemon.host", .daemon, L10n.t("status.row.host", "Host and automation"), hostLevel,
                 String(format: L10n.t("status.host.detail", "host.sock: %@ · Terminal automation: %@"),
                        hostOK ? L10n.t("status.host.connected", "connected") : L10n.t("status.host.disconnected", "disconnected"), tcc)))
    let trusted = BoardBridge.shared.trustedDaemon
    r.append(row("daemon.trust", .daemon, L10n.t("status.row.trust", "Trusted service (actions from moduleONE)"),
                 StatusRules.trustedDaemon(trusted, supervised: sup != nil),
                 trusted ? L10n.t("status.trust.yes", "yes — the board port belongs to the app's service") : L10n.t("status.trust.no", "no — voice, screenshot, project choice and handoff from moduleONE wait for the port check")))
    let online = agents?.netOnline
    r.append(row("daemon.network", .daemon, L10n.t("status.row.network", "Network"), StatusRules.network(online: online),
                 online == true ? L10n.t("status.network.online", "online")
                   : online == false ? L10n.t("status.network.offline", "offline — behind a company proxy the board may show offline although claude works")
                   : L10n.t("status.network.unknown", "unknown (first probe after the service starts)")))
    return r
  }

  private func hooksRows() -> [StatusRow] {
    let s = HooksMonitor.shared.snapshot
    var r: [StatusRow] = []
    let (lvl, fix) = StatusRules.hooks(s.verdict)
    let detail: String
    switch s.phase {
    case .idle: detail = L10n.t("status.hooks.idle", "not checked yet")
    case .checking: detail = L10n.t("status.hooks.checking", "checking…")
    case .unavailable: detail = L10n.t("status.hooks.unavailable", "hooks check unavailable (development mode)")
    case .done: detail = s.verdict.map(StatusTexts.hooksVerdict) ?? "—"
    }
    r.append(row("hooks.state", .hooks, L10n.t("status.row.hooks", "Agent hooks"), s.phase == .done ? lvl : .info, detail,
                 s.phase == .done ? fix : nil))
    if let l = s.document?.launcher {
      let ok = l.nodeOk && l.shimOk
      r.append(row("hooks.launcher", .hooks, L10n.t("status.row.launcher", "Hook launcher"), ok ? .ok : .fail,
                   String(format: L10n.t("status.launcher.detail", "node: %@ (%@) · shim: %@ (%@)"), l.node ?? "?",
                          l.nodeOk ? L10n.t("status.ok", "OK") : L10n.t("status.missing", "none"), l.shim ?? "?",
                          l.shimOk ? L10n.t("status.ok", "OK") : L10n.t("status.missing", "none"))))
    }
    for w in s.verdict?.warnings ?? [] {
      r.append(row("hooks.warning.\(w.code)", .hooks, w.code, StatusRules.hooksWarning(w.code), w.message ?? ""))
    }
    return r
  }

  private func claudeRows() -> [StatusRow] {
    var r: [StatusRow] = []
    if let t = caps?.tasks {
      let level: StatusLevel
      let detail: String
      if t.available {
        level = t.claudeBelowVerified == true ? .warn : .ok
        detail = String(format: L10n.t("status.claude.available", "board tasks work · Claude Code %@"), t.claudeVersion ?? "?")
      } else {
        switch t.reason {
        case "no-claude"?: level = .info; detail = L10n.t("status.claude.noClaude", "Not on this Mac. Glauka and advisors can use Codex instead.")
        case "not-logged-in"?: level = .warn; detail = L10n.t("status.claude.notLoggedIn", "Claude Code isn't signed in — run claude in Terminal and sign in")
        case "cli-protocol"?: level = .warn; detail = L10n.t("status.claude.protocol", "this Claude Code version isn't supported yet")
        default: level = .info; detail = String(format: L10n.t("status.claude.unavailable", "tasks unavailable (%@)"), t.reason ?? "?")
        }
      }
      r.append(row("claude.tasks", .claude, L10n.t("status.row.claudeTasks", "Board tasks"), level, detail))
    } else {
      r.append(row("claude.tasks", .claude, L10n.t("status.row.claudeTasks", "Board tasks"), .info, "—"))
    }
    let c = HooksMonitor.shared.snapshot.document?.claude ?? health?.claude
    if let c {
      let tooOld = c.minOk == false
      let detail = String(format: L10n.t("status.claude.detail", "%@ · version %@"), c.path ?? "?", c.version ?? "?")
        + (tooOld ? " — " + L10n.t("status.claude.tooOld", "older than required: update it (claude update)") : "")
      r.append(row("claude.binary", .claude, L10n.t("status.row.claudeBinary", "Claude Code"), tooOld ? .warn : c.path == nil ? .info : .ok, detail))
    }
    return r
  }

  private func permissionRows() -> [StatusRow] {
    let ps = Permissions.shared
    let modulePresent = ModuleDevice.usbPresence == .present
    var r: [StatusRow] = []
    let list: [(Permission, String)] = [
      (.inputMonitoring, L10n.t("status.perm.inputMonitoring", "Input Monitoring")),
      (.microphone, L10n.t("status.perm.microphone", "Microphone")),
      (.speechRecognition, L10n.t("status.perm.speech", "Speech Recognition")),
      (.accessibility, L10n.t("status.perm.accessibility", "Accessibility")),
      (.screenRecording, L10n.t("status.perm.screen", "Screen Recording (modularOS)")),
      (.automation, L10n.t("status.perm.automation", "Terminal automation")),
    ]
    for (p, label) in list {
      let st = ps.status(p)
      var level: StatusLevel = st.isAllowed ? .ok : .warn
      // Monitorowanie wejścia służy tylko dotykowi modułu: bez modułu brak zgody to INFO, nie ostrzeżenie (K0-86, DT-14).
      if p == .inputMonitoring, !st.isAllowed { level = modulePresent ? .fail : .info }
      if p == .automation, st == .notDetermined || st == .unknown { level = .info }
      var detail = StatusTexts.permission(st)
      if p == .automation, !st.isAllowed { detail += " — " + L10n.t("status.perm.automation.onUse", "we ask the first time it is needed") }
      if p == .screenRecording, ps.screenRelaunchNeeded {
        level = .warn
        detail = L10n.t("shot.relaunch.title", "Screenshots work after modularOS restarts.")
      }
      r.append(row("perm.\(p.rawValue)", .permissions, label, level, detail, st.isAllowed ? nil : .openPrivacySettings))
    }
    r.append(row("perm.\(Permission.projectFolders.rawValue)", .permissions, L10n.t("status.perm.folders", "Access to project folders"), .info,
                 L10n.t("status.perm.folders.detail", "Board tasks ask for Desktop, Documents and Downloads on behalf of modularOS. Full Disk Access given to Terminal doesn't apply here.")))
    return r
  }

  /// Moduł opcjonalny (K0-86, DT-14): bez urządzenia na USB jeden wiersz „wyłączony” (INFO) z odesłaniem do Ustawień,
  /// bez wierszy dotyku, transportu, obrazu i sterownika — brak modułu nie jest błędem ani ostrzeżeniem.
  private func moduleOffRow() -> StatusRow {
    row("module.off", .module, L10n.t("status.row.moduleOptional", "moduleONE device (optional)"), .info,
        L10n.t("status.module.off", "off — not connected; turn on the driver and touch in Settings after you connect it"))
  }

  private func moduleRows() -> [StatusRow] {
    // UX1 P2: poza trybem `device` sterownik i ekran modułu nie startują — jeden wiersz INFO zamiast błędów sterownika.
    guard AppModeWiring.shared.launched.runsDevice else {
      return [row("module.off", .module, L10n.t("status.row.moduleOptional", "moduleONE device (optional)"), .info,
                  L10n.t("status.module.modeOff", "off — mode without the device; change it in Settings"))]
    }
    guard ModuleDevice.usbPresence != .absent else { return [moduleOffRow()] }
    var r: [StatusRow] = []
    let dc = DisplayCoordinator.shared
    let snap = dc.snapshot
    let usb: String
    switch ModuleDevice.usbPresence {
    case .present:
      let d = ModuleDevice.devices.first
      usb = d.map { String(format: L10n.t("status.usb.present", "connected (bcdDevice 0x%04x)"), Int($0.bcdDevice)) } ?? L10n.t("status.usb.presentNoInfo", "connected")
    case .absent: usb = L10n.t("status.usb.absent", "not connected")
    case .unknown: usb = L10n.t("status.usb.unknown", "unknown")
    }
    r.append(row("module.usb", .module, L10n.t("status.row.usb", "USB device 0x33C3"), .info, usb))
    // Dotyk: wynik otwarcia z przejęciem (D3 §6.1). `TouchInput` loguje kod `IOHIDManagerOpen`, ale go nie trzyma —
    // wynik ze zgody TCC (bez niej otwarcie = `kIOReturnNotPermitted`), startu dotyku, nieudanych prób i dotyku od startu.
    let sinceTouch = Touch.now() - Touch.lastAt
    let touchSeen = sinceTouch < 1e9
    let touch = TouchOpenResult.infer(accessGranted: Permissions.shared.status(.inputMonitoring).isAllowed,
                                      started: (NSApp.delegate as? AppDelegate)?.touchStarted ?? false,
                                      failedOpens: Touch.openTries, touchSeen: touchSeen)
    let (touchLevel, touchFix) = StatusRules.touch(touch, modulePresent: ModuleDevice.usbPresence == .present)
    let lastTouch = touchSeen ? String(format: L10n.t("status.touch.last", "last touch %ld s ago"), Int(sinceTouch / 1000))
      : L10n.t("status.touch.none", "no touch since start")
    r.append(row("module.touch", .module, L10n.t("status.row.touch", "Touch 0x27C0:0x0859"), touchLevel,
                 StatusTexts.touch(touch) + " · " + lastTouch, touchFix))
    let (tl, tf) = StatusRules.transport(snap)
    let kind = snap.owner.map(StatusTexts.backend) ?? "—"
    r.append(row("module.transport", .module, L10n.t("status.row.transport", "Image transport"), tl,
                 "\(kind): \(snap.status.state.description)", tf))
    if let fb = dc.lastFallback {
      r.append(row("module.fallback", .module, L10n.t("status.row.fallback", "Fallback to UsbDisplay"), .warn,
                   String(format: L10n.t("status.fallback.detail", "%@ (%@)"), fb.reason.description, StatusTexts.clock(fb.at.timeIntervalSince1970 * 1000)),
                   .retryDirect))
    }
    let (il, ifx) = StatusRules.image(dc.indicator(imageProof: ViewerLease.shared.imageProof))
    r.append(row("module.image", .module, L10n.t("status.row.image", "Image"), il, StatusTexts.indicator(dc.indicator(imageProof: ViewerLease.shared.imageProof)), ifx))
    let drv = UsbDisplayDriver.shared.state
    let (dl, dfx) = StatusRules.driver(drv, active: dc.activeKind)
    r.append(row("module.driver", .module, L10n.t("status.row.driver", "UsbDisplay driver"), dl, drv.logClass, dfx))
    if let pick = ModuleScreen.current() {
      let size = pick.screen.frame.size
      r.append(row("module.screen", .module, L10n.t("status.row.screen", "moduleONE screen"), pick.rule == .shape ? .warn : .ok,
                   String(format: L10n.t("status.screen.detail", "found · rule: %@ · %ld × %ld pt"),
                          pick.rule == .vendor ? L10n.t("status.screen.vendor", "vendor") : L10n.t("status.screen.shape", "shape"),
                          Int(size.width), Int(size.height))))
    } else {
      r.append(row("module.screen", .module, L10n.t("status.row.screen", "moduleONE screen"), .info, L10n.t("status.screen.none", "none")))
    }
    let f = Flags.standard
    let cal = FileManager.default.fileExists(atPath: AppConfig.calibrationFile)
    r.append(row("module.settings", .module, L10n.t("status.row.moduleSettings", "Calibration, windows, Desktop, backend"), .info,
                 String(format: L10n.t("status.moduleSettings.detail", "calibration: %@ · moving windows: %@ · Desktop: %@ · backend: %@"),
                        cal ? L10n.t("status.calibration.file", "from file") : L10n.t("status.calibration.default", "default"),
                        StatusTexts.onOff(f.evictWindows), StatusTexts.onOff(f.pulpit), f.displayBackend.rawValue), .calibrate))
    return r
  }

  private func settingsRows() -> [StatusRow] {
    let projectsRow = row("settings.projects", .settings, L10n.t("status.row.projects", "Projects"), .info, StatusTexts.projects(projects))
    guard let c = config else {
      return [row("settings.profile", .settings, L10n.t("status.row.profile", "Name and language"), .info, "—"), projectsRow]
    }
    let nameSet = !(c.ownerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return [
      row("settings.profile", .settings, L10n.t("status.row.profile", "Name and language"), .info,
          String(format: L10n.t("status.profile.detail", "name: %@ · language: %@"),
                 nameSet ? L10n.t("status.profile.nameSet", "set") : L10n.t("status.missing", "none"), c.language ?? "?")),
      row("settings.voice", .settings, L10n.t("status.row.voice", "Voice"), .info,
          String(format: L10n.t("status.voice.detail", "voice.backend: %@ · recordings to Apple: %@ · whisper in the service: %@"),
                 c.voiceBackend ?? "?", StatusTexts.yesNo(c.appleServerConsent == true), StatusTexts.yesNo(caps?.commander?.transcriptionWav == true))),
      projectsRow,
    ]
  }

  /// Model mowy `DictationTranscriber` dla języka tablicy (macOS 26; WP2-26).
  private func speechModelRow() -> StatusRow {
    let locale = VoiceLocale(language: BoardWebConfig.language)
    let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    let assets = VoiceAssets.shared
    let asset = assets.status(locale)
    let download = assets.download(locale)
    let missing = BoardWebConfig.capsNow().voice.reason == .modelMissing
    let (level, fix) = StatusRules.speechModel(osMajor: os, asset: asset, download: download, modelMissing: missing)
    var detail: String
    if os < 26 {
      detail = L10n.t("status.speechModel.oldOS", "needs macOS 26 — voice uses another engine, or you type commands")
    } else if let p = download.percent {
      detail = String(format: L10n.t("status.speechModel.downloading", "downloading… %ld%%"), p)
    } else {
      switch asset {
      case .installed: detail = L10n.t("status.speechModel.installed", "downloaded — recordings stay on this Mac")
      case .supported: detail = L10n.t("status.speechModel.supported", "ready to download (once, needs network) — recordings will stay on this Mac")
      case .unsupported: detail = L10n.t("status.speechModel.unsupported", "no model for this language on this Mac")
      case .unknown: detail = L10n.t("status.speechModel.unknown", "checking…")
      }
      if download == .failed && asset != .installed {
        detail += " · " + L10n.t("status.speechModel.failed", "the last download didn't work")
      }
    }
    return row("voice.model", .settings, L10n.t("status.row.speechModel", "Speech model"), level,
               locale.rawValue + " · " + detail, fix)
  }

  private func routineRows() -> [StatusRow] {
    let rt = health?.routines
    let detail: String
    if let rt {
      var s = String(format: L10n.t("status.routines.detail", "Routines: %@ · %@ · %@ · detector: %@"),
                     rt.enabled ? L10n.t("status.routines.on", "on") : L10n.t("status.routines.off", "off"),
                     StatusTexts.routinesCount(rt.routines), StatusTexts.proposalsCount(rt.open), rt.detector?.state ?? "?")
      if rt.due > 0 { s += " · " + String(format: L10n.t("status.routines.due", "due: %ld"), rt.due) }
      if let e = rt.detector?.lastError { s += " · " + String(format: L10n.t("status.routines.error", "last error: %@"), e) }
      detail = s
    } else {
      detail = "—"
    }
    return [row("routines.summary", .routines, L10n.t("status.row.routines", "Routines"), StatusRules.routines(rt), detail)]
  }
}

// MARK: - teksty

enum StatusTexts {
  static var hooksContract: String { L10n.t("status.hooks.contract", "contract error with the agents service — update modularOS") }

  static func onOff(_ b: Bool) -> String { b ? L10n.t("status.on", "on") : L10n.t("status.off", "off") }

  static func yesNo(_ b: Bool) -> String { b ? L10n.t("status.yes", "yes") : L10n.t("status.no", "no") }

  /// Godzina lokalna z ms od epoki.
  static func clock(_ ms: Double) -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f.string(from: Date(timeIntervalSince1970: ms / 1000))
  }

  static func backend(_ k: DisplayTransportKind) -> String {
    switch k {
    case .usbDisplayCompat: return L10n.t("status.backend.compat", "UsbDisplay (Compat)")
    case .directUSB: return L10n.t("status.backend.direct", "USB (DirectUSB)")
    }
  }

  static func permission(_ s: PermissionStatus) -> String {
    switch s {
    case .allowed: return L10n.t("status.perm.allowed", "allowed")
    case .denied: return L10n.t("status.perm.denied", "denied")
    case .notDetermined: return L10n.t("status.perm.notDetermined", "not asked yet")
    case .restricted: return L10n.t("status.perm.restricted", "blocked by a profile")
    case .notAllowed: return L10n.t("status.perm.notAllowed", "not allowed")
    case .requiresApproval: return L10n.t("status.perm.requiresApproval", "needs approval in System Settings")
    case .unknown: return L10n.t("status.perm.unknown", "unknown")
    }
  }

  static func indicator(_ i: DisplayIndicator) -> String {
    switch i {
    case .okCompat: return L10n.t("status.module.okCompat", "moduleONE: image OK (UsbDisplay)")
    case .okDirect: return L10n.t("status.module.okDirect", "moduleONE: image OK (USB)")
    case .unconfirmed: return L10n.t("status.module.unconfirmed", "moduleONE: image not confirmed")
    case .absent: return L10n.t("status.module.absent", "moduleONE: not connected")
    case .noDriver: return L10n.t("status.module.noDriver", "moduleONE: driver missing — fix…")
    }
  }

  static func supervisor(_ s: SupervisorState?) -> String {
    guard let s else { return L10n.t("status.supervisor.dev", "development mode: board from a service outside the app") }
    switch s {
    case let .running(d):
      return String(format: L10n.t("status.supervisor.runningDetail", "running · pid %ld · since %@"), Int(d.pid), clock(d.startedAt))
    case .starting: return L10n.t("status.supervisor.starting", "starting…")
    case let .restarting(n): return String(format: L10n.t("status.supervisor.restarting", "restarting (attempt %ld)"), n)
    case .unhealthy: return L10n.t("status.supervisor.unhealthy", "doesn't answer /api/health")
    case .stopping: return L10n.t("status.supervisor.stopping", "stopping…")
    case .stopped: return L10n.t("status.supervisor.stopped", "stopped")
    case .fault(.crashLoop): return L10n.t("status.supervisor.crashLoop", "fault: more than 5 restarts in 10 minutes")
    case let .fault(.launchFailed(c)): return String(format: L10n.t("status.supervisor.launchFailed", "couldn't start the agents service (%@)"), c)
    case let .fault(.orphanSurvived(p)): return String(format: L10n.t("status.supervisor.orphan", "an orphaned service couldn't be stopped (pid %ld)"), Int(p))
    case let .foreign(h):
      return String(format: L10n.t("status.supervisor.foreign", "another service holds the board folder (pid %ld, version %@) — an older install"), Int(h.pid), h.version)
    case let .portConflict(h):
      return String(format: L10n.t("status.supervisor.portConflict", "port %ld is taken by %@ (pid %@)"), h.port, h.command ?? h.mode ?? "?", h.pid.map(String.init) ?? "?")
    }
  }

  static func bundleMatch(_ m: DaemonBundleMatch) -> String {
    switch m {
    case .match: return L10n.t("status.bundle.match", "matches the app")
    case let .mismatch(f): return String(format: L10n.t("status.bundle.mismatch", "differs from the app (%@) — restart the agents service"), f.joined(separator: ", "))
    case .otherProcess: return L10n.t("status.bundle.otherProcess", "another process answers instead of the app's service")
    case .noBuildInfo: return L10n.t("status.bundle.noBuildInfo", "app without a service version in BUILDINFO — compared by pid only")
    case .daemonSilent: return L10n.t("status.bundle.daemonSilent", "the service reports no version or dockd checksum")
    case .unreachable: return L10n.t("status.bundle.unreachable", "the service doesn't answer")
    }
  }

  static func hooksVerdict(_ v: HooksVerdict) -> String {
    switch v.state {
    case .current: return L10n.t("status.hooks.current", "up to date")
    case .outdated: return String(format: L10n.t("status.hooks.outdated", "out of date (%ld to change) — Update hooks"), v.outdatedReasons.count)
    case .missing: return L10n.t("status.hooks.missing", "missing — Install hooks")
    case .skipped: return L10n.t("status.hooks.skipped", "skipped on purpose")
    case .failed:
      if v.failure?.updateApp == true { return hooksContract }
      return v.failure?.errorInfo?.message ?? L10n.t("status.hooks.failed", "hooks check failed")
    }
  }

  /// Data i godzina lokalna (wiersz „Aktualizacje”).
  static func dateTime(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "dd.MM.yyyy HH:mm"
    return f.string(from: d)
  }

  /// Szczegół wiersza „Aktualizacje” (D3 §6.1: ostatnie sprawdzenie, kanał, oczekująca aktualizacja; WP2-21a).
  static func updates(_ s: UpdateRowState, signature: CodeSignature, beta: Bool) -> String {
    let channel = beta ? L10n.t("updates.status.channel.beta", "channel: beta") : L10n.t("updates.status.channel.default", "channel: default")
    func withChannel(_ t: String) -> String { t + " · " + channel }
    switch s {
    case let .disabled(reasons):
      if reasons.contains(.noSparkle) { return updateReason(.noSparkle, signature: signature) }
      return reasons.map { updateReason($0, signature: signature) }.joined(separator: " · ")
    case .notStarted: return L10n.t("updates.status.notStarted", "updater not started")
    case .neverChecked: return withChannel(L10n.t("updates.status.neverChecked", "not checked yet"))
    case .checking: return withChannel(L10n.t("updates.status.checking", "checking…"))
    case let .checked(at): return withChannel(String(format: L10n.t("updates.status.checked", "checked %@"), dateTime(at)))
    case let .failed(cls, lastOK):
      var t = String(format: L10n.t("updates.status.failed", "last check failed (%@)"), cls)
      if let d = lastOK { t += " · " + String(format: L10n.t("updates.status.lastOK", "last success %@"), dateTime(d)) }
      return withChannel(t)
    case let .available(v, _): return withChannel(String(format: L10n.t("updates.status.available", "%@ available"), v))
    case let .waitingForIdle(v, busy):
      let left = busy.map { String(format: L10n.t("updates.status.waitingBusy", "work in progress: %ld"), $0) }
        ?? L10n.t("updates.status.waitingNoAnswer", "the service doesn't answer")
      guard let v, !v.isEmpty else {
        return String(format: L10n.t("updates.status.waiting", "installs after the work in progress ends (%@)"), left)
      }
      return String(format: L10n.t("updates.status.waitingVersion", "%@ installs after the work in progress ends (%@)"), v, left)
    case let .installing(v):
      guard let v, !v.isEmpty else { return L10n.t("updates.status.installing", "installing — modularOS will restart") }
      return String(format: L10n.t("updates.status.installingVersion", "installing %@ — modularOS will restart"), v)
    }
  }

  /// Powód wyłączenia aktualizacji (`UpdaterGate`).
  static func updateReason(_ r: UpdaterDisabledReason, signature: CodeSignature) -> String {
    switch r {
    case .noSparkle: return L10n.t("updates.status.noSparkle", "build without Sparkle — updates off")
    case .noTeamID:
      if case .noTeam = signature { return L10n.t("updates.status.noTeam", "signature without a Team ID — updates off") }
      return L10n.t("updates.status.adhoc", "ad hoc signature — updates off")
    case .noPublicKey: return L10n.t("updates.status.noKey", "public key not set (G1)")
    case .noFeedURL: return L10n.t("updates.status.noFeed", "update channel address (SUFeedURL) not set")
    }
  }

  /// Restarty demona od startu aplikacji i ostatni znany kod wyjścia („—”: nadzorca go nie wystawia, K0-32c).
  static func supervisorHistory(_ h: SupervisorHistory) -> String {
    let exit: String
    switch h.lastExit {
    case let .code(c)?: exit = String(format: L10n.t("status.supervisor.exitCode", "code %ld"), Int(c))
    case let .signal(n)?: exit = String(format: L10n.t("status.supervisor.exitSignal", "signal %ld"), Int(n))
    case nil: exit = "—"
    }
    return String(format: L10n.t("status.supervisor.history", "restarts since app start: %ld · last exit code: %@"), h.restarts, exit)
  }

  /// Wynik otwarcia dotyku (D3 §6.1).
  static func touch(_ r: TouchOpenResult) -> String {
    switch r {
    case .opened: return L10n.t("status.touch.opened", "held exclusively")
    case .notStarted: return L10n.t("status.touch.notStarted", "not opened yet")
    case .notPermitted:
      return L10n.t("status.touch.notPermitted", "not allowed (kIOReturnNotPermitted) — System Settings → Privacy & Security → Input Monitoring → modularOS")
    case .exclusiveAccess: return L10n.t("status.touch.exclusive", "another app holds touch (kIOReturnExclusiveAccess)")
    case let .failed(code): return String(format: L10n.t("status.touch.failed", "open error 0x%08x"), UInt32(bitPattern: code))
    case let .retrying(n):
      return String(format: L10n.t("status.touch.retrying", "open failed (attempts: %ld), retrying every 10 s — code in the log (“touch: open error”)"), n)
    }
  }

  /// Projekty (tylko liczba, D3 §6.2).
  static func projects(_ p: ProjectCount?) -> String {
    switch p {
    case let .known(n)?:
      return String(format: L10n.plural(n, one: L10n.t("status.projects.one", "%ld project"), few: L10n.t("status.projects.few", "%ld projects"),
                                        many: L10n.t("status.projects.many", "%ld projects")), n)
    case .routeMissing?: return L10n.t("status.projects.routeMissing", "— (the service has no GET /api/projects route yet)")
    case .unavailable?: return L10n.t("status.projects.unavailable", "— (the service doesn't answer)")
    case nil: return "—"
    }
  }

  /// Etykieta linii `dockd doctor` po polsku (techniczna nazwa z demona = `DoctorLabels.all`; nieznana zostaje).
  static func doctorLabel(_ label: String) -> String {
    switch label {
    case "bin claude": return L10n.t("doctor.bin.claude", "claude program")
    case "bin codex": return L10n.t("doctor.bin.codex", "codex program")
    case "bin whisper": return L10n.t("doctor.bin.whisper", "whisper program")
    case "bin ffmpeg": return L10n.t("doctor.bin.ffmpeg", "ffmpeg program")
    case "voice.wav": return L10n.t("doctor.voiceWav", "Transcription in the service (whisper)")
    case "claude.version": return L10n.t("doctor.claudeVersion", "Claude Code version")
    case "claude.auth": return L10n.t("doctor.claudeAuth", "Claude Code sign-in")
    case "claude.flags": return L10n.t("doctor.claudeFlags", "Claude Code task flags")
    case "claude agents --json": return L10n.t("doctor.claudeAgents", "Claude Code agent list")
    case "lock": return L10n.t("doctor.lock", "Service lock (dockd.lock)")
    case "host.sock": return L10n.t("doctor.hostSock", "Host socket (host.sock)")
    case "hosty terminali": return L10n.t("doctor.hosts", "Terminal hosts")
    case "port": return L10n.t("doctor.port", "Board port")
    case "claude -p (deep)": return L10n.t("doctor.claudeDeep", "Test call to Claude Code (deep check)")
    case "hooks.claude": return L10n.t("doctor.hooksClaude", "Claude Code hooks (service probe)")
    case "hooks.codex": return L10n.t("doctor.hooksCodex", "Codex hooks (service probe)")
    case "launcher": return L10n.t("doctor.launcher", "Hook launcher (service probe)")
    case "stary shim Pythona": return L10n.t("doctor.legacyShim", "Old Python shim")
    case "nodePath": return L10n.t("doctor.nodePath", "Node for the hook installer (nodePath)")
    case "tcc.terminal": return L10n.t("doctor.tccTerminal", "Terminal automation (service probe)")
    case "profil": return L10n.t("doctor.profile", "Profile in service settings")
    default: return label
    }
  }

  static func routinesCount(_ n: Int) -> String {
    String(format: L10n.plural(n, one: L10n.t("status.routines.one", "%ld routine"), few: L10n.t("status.routines.few", "%ld routines"),
                               many: L10n.t("status.routines.many", "%ld routines")), n)
  }

  static func proposalsCount(_ n: Int) -> String {
    String(format: L10n.plural(n, one: L10n.t("status.proposals.one", "%ld proposal"), few: L10n.t("status.proposals.few", "%ld proposals"),
                               many: L10n.t("status.proposals.many", "%ld proposals")), n)
  }
}
