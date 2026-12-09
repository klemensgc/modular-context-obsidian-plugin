// Aktualizacje moduleONE przez Sparkle 2.10.1 (WP2-21a; D4 v2 §10.2 — zachowanie, D3 v2 §13.8 — elementy D3; K0-07).
// Plik jest w celu aplikacji zawsze, kod Sparkle wyłącznie za `#if canImport(Sparkle)`: build bez `vendor/` składa się
// bez aktualizacji (fasada mówi wtedy „build bez Sparkle”), a menu statusu i Stan wołają fasadę bez `#if`.
//
// Start (`start()`, D3 §3.1 pkt 12 — wpięcie w `AppDelegate` robi pakiet z tym plikiem w zakresie) tylko, gdy
// `UpdaterGate` przepuszcza: Sparkle wkompilowany, własny podpis z Team ID (`SecCodeCopySelf` →
// `kSecCodeInfoTeamIdentifier`; ad hoc i „lokalny” go nie mają), `SUPublicEDKey` (prawdziwy klucz z G1) i `SUFeedURL`
// (https) w `Info.plist` czytanym z bundla w czasie działania. Przy zamkniętej bramce kontroler Sparkle w ogóle nie
// powstaje (nie tylko `startingUpdater: false` z D4 §10.2) — zero sieci i zero okien Sparkle w buildach deweloperskich,
// bez polegania na H-D4-20.
//
// Łagodne przypomnienia (D4 §10.2): okno Sparkle tylko, gdy użytkownik i tak patrzy na aplikację (`immediateFocus`);
// inaczej kropka na ikonie (`UpdateBadge`, StatusMenu.swift) i wiersz „Aktualizacje” w Stanie. Restart po instalacji
// odkładany przy pracy w toku (`shouldPostponeRelaunchForUpdate` → `busySnapshot` → `RelaunchPolicy.decide`):
// bezczynność → instalacja od razu (zgoda już padła w oknie Sparkle); praca w toku → `UpdatePrompt` („Przerwij
// i zainstaluj” / „Zainstaluj, gdy skończą” = co 10 s sprawdzenie bezczynności / „Później” = pozycja „Zainstaluj
// aktualizację…” w menu statusu). Kanał beta: `UserDefaults updates.betaChannel` (przełącznik „Wersje testowe”
// dokłada pakiet Ustawień). Restart z aktualizacji = zamknięcie bez drugiego pytania o pracę w toku
// (`relaunchingForUpdate` + `Relaunch.willTerminate`, ten sam hak, którego używa `Relaunch`). Tylko wątek główny
// (Sparkle woła delegatów na głównym). W logu bez adresu kanału i komunikatów błędów — tylko klasy.
//
// Automatic mode (K0-113): `SUAutomaticallyUpdate=YES`, so Sparkle downloads a new version without asking and hands the
// install to `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`. That block runs under the same
// `RelaunchPolicy` with no question: idle → install and relaunch now; work in progress → wait for idle
// (`UpdatePrompt.installWhenIdle`), never interrupt. Without this delegate Sparkle would only install when the app
// quits, which a menu bar app almost never does. Settings › About › „Install updates automatically” maps to
// `SPUUpdater.automaticallyDownloadsUpdates` (persisted by Sparkle). Turning it off while waiting keeps the downloaded
// update as „Install update…” in the status menu. `UpdateRequestWatcher` (contract K-B) lets the Obsidian plugin ask
// for a background check through `~/.modular-context/app/update-request.json`; it runs only while Sparkle runs.
import Cocoa
import MOCore
import Security
#if canImport(Sparkle)
import Sparkle
#endif

/// Podpis tej kopii aplikacji (Stan: „podpis adhoc” vs. podpis bez Team ID).
enum CodeSignature: Equatable {
  case unsigned
  case adhoc
  /// Podpisany certyfikatem bez Team ID (tryb `lokalny`, K0-11).
  case noTeam
  case team(String)

  var teamID: String? { if case let .team(t) = self { return t } else { return nil } }

  /// Własny podpis procesu (statyczny kod bundla albo binarki z `.build/`).
  static func current() -> CodeSignature {
    var code: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return .unsigned }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return .unsigned }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let d = info as? [String: Any] else { return .unsigned }
    if let t = d[kSecCodeInfoTeamIdentifier as String] as? String, !t.isEmpty { return .team(t) }
    let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
    if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 { return .adhoc }
    return d[kSecCodeInfoIdentifier as String] == nil ? .unsigned : .noTeam
  }
}

final class AppUpdater: NSObject {
  static let shared = AppUpdater()

  /// Czy ta binarka ma kod Sparkle (kompilacja z `vendor/Sparkle-2.10.1`, H-D3-02).
  static var sparkleCompiled: Bool {
    #if canImport(Sparkle)
    return true
    #else
    return false
    #endif
  }

  /// Stan wiersza i kropki (zmiany → `UpdateBadge` + obserwatorzy, np. Stan).
  private(set) var tracker = UpdateTracker() { didSet { if tracker != oldValue { publish() } } }
  /// Podpis i bramka startu: liczone raz na proces (podpis i `Info.plist` w czasie działania się nie zmieniają).
  private(set) lazy var signature: CodeSignature = CodeSignature.current()
  private(set) lazy var gate: [UpdaterDisabledReason] = UpdaterGate.evaluate(
    sparkleCompiled: AppUpdater.sparkleCompiled, teamID: signature.teamID,
    publicEDKey: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
    feedURL: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)
  /// Restart wywołany przez Sparkle — `applicationShouldTerminate` nie pyta drugi raz (D3 §13.8).
  private(set) var relaunchingForUpdate = false
  /// Blok instalacji Sparkle odłożony przyciskiem „Później” (pozycja „Zainstaluj aktualizację…” w menu statusu).
  private var pendingInstall: (() -> Void)?
  private var observers: [UUID: (UpdateTracker) -> Void] = [:]
  private var promptOpen = false
  /// Set while an install block runs after the decision was already made, so Sparkle's relaunch hook does not ask again.
  private var installApproved = false
  /// Automatic mode waits for idle with this install block (cleared when it runs or the setting is turned off).
  private var autoWaiting: (() -> Void)?
  /// Plugin requests (K-B); nil while Sparkle does not run.
  private var requestWatcher: UpdateRequestWatcher?

  #if canImport(Sparkle)
  private var controller: SPUStandardUpdaterController?
  #endif

  private override init() { super.init() }

  // MARK: fasada (menu statusu, Stan, AppDelegate)

  var rowState: UpdateRowState { tracker.row(gate: gate) }
  var started: Bool { tracker.started }
  var betaChannel: Bool { UserDefaults.standard.bool(forKey: UpdateChannels.betaDefaultsKey) }
  /// Wersja z odłożoną instalacją („Później”), nil = brak.
  var pendingInstallVersion: String? { pendingInstall == nil ? nil : (tracker.available ?? "") }

  /// Start z `AppDelegate` (D3 §3.1 pkt 12, po kreatorze). Przy zamkniętej bramce tylko linia w logu.
  func start() {
    guard !tracker.started else { return }
    let g = gate
    guard g.isEmpty else {
      log("updates: disabled (\(g.map(\.rawValue).joined(separator: ",")); signature \(signature.logName))")
      return
    }
    #if canImport(Sparkle)
    let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    controller = c
    tracker.apply(.started(lastCheck: c.updater.lastUpdateCheckDate))
    log("updates: updater started (Sparkle, channel \(betaChannel ? "beta" : "default"), "
        + "automatic \(c.updater.automaticallyDownloadsUpdates ? "yes" : "no"))")
    startRequestWatcher()
    #endif
  }

  /// Own version for plugin requests (`CFBundleShortVersionString`).
  static var ownVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

  private func startRequestWatcher() {
    guard requestWatcher == nil, !TestRun.isActive else { return }
    let inbox = UpdateRequestInbox(directory: UpdateRequest.directory(home: AppConfig.paths.home))
    let w = UpdateRequestWatcher(inbox: inbox) { [weak self] in
      switch inbox.process(ownVersion: AppUpdater.ownVersion, check: { _ in self?.checkInBackground() }) {
      case .none: break
      case .checked: log("updates: plugin requested a newer version — checking in the background")
      case .stale: log("updates: plugin request for a version that is not newer — removed")
      case .corrupt: log("updates: unreadable plugin request — removed")
      case .removeFailed: log("updates: plugin request cannot be removed")
      }
    }
    requestWatcher = w
    w.start()
  }

  /// Background Sparkle check (plugin request): no window; a found update follows the automatic mode or the reminder dot.
  func checkInBackground() {
    #if canImport(Sparkle)
    guard let c = controller, !c.updater.sessionInProgress else { return }
    tracker.apply(.checking)
    c.updater.checkForUpdatesInBackground()
    #endif
  }

  /// „Install updates automatically”: nil = Sparkle does not run in this copy (row hidden).
  var autoInstall: Bool? {
    #if canImport(Sparkle)
    guard let c = controller else { return nil }
    return c.updater.automaticallyDownloadsUpdates
    #else
    return nil
    #endif
  }

  func setAutoInstall(_ on: Bool) {
    #if canImport(Sparkle)
    guard let c = controller else { return }
    c.updater.automaticallyDownloadsUpdates = on
    log("updates: automatic install \(on ? "on" : "off")")
    if !on, let h = autoWaiting {
      // Downloaded and waiting for idle: keep it, but only as the menu item that asks first.
      autoWaiting = nil
      UpdatePrompt.cancelWaiting()
      pendingInstall = h
      tracker.apply(.reminder(version: tracker.available ?? ""))
    }
    publish()
    #endif
  }

  /// Pozycja „Sprawdź aktualizacje…” aktywna.
  var canCheck: Bool {
    #if canImport(Sparkle)
    return controller?.updater.canCheckForUpdates ?? false
    #else
    return false
    #endif
  }

  /// „Sprawdź aktualizacje…” (także przywołanie okna Sparkle po łagodnym przypomnieniu).
  func checkNow() {
    #if canImport(Sparkle)
    guard let c = controller else { return }
    log("updates: check on demand")
    tracker.apply(.checking)
    c.checkForUpdates(nil)
    #endif
  }

  /// „Zainstaluj aktualizację…” po „Później”: ta sama decyzja co przy pierwszej zgodzie.
  func resumePendingInstall() {
    guard let h = pendingInstall else { return }
    pendingInstall = nil
    decideRelaunch(install: h)
  }

  // MARK: obserwatorzy

  @discardableResult
  func observe(_ f: @escaping (UpdateTracker) -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }

  private func publish() {
    if tracker.dot { UpdateBadge.show(version: tracker.available ?? "") } else { UpdateBadge.hide() }
    let t = tracker
    observers.values.forEach { $0(t) }
  }

  // MARK: restart po instalacji

  /// Liczniki pracy w toku u własnego demona (jak `Relaunch.busyProbe` w AppDelegate); demon pod aplikacją
  /// nie działa → nic się nie przerwie.
  private func probeBusy(_ done: @escaping (BusySnapshot, Bool) -> Void) {
    guard let sup = (NSApp.delegate as? AppDelegate)?.supervisor, case .running = sup.state else {
      done(.unreachable, false)
      return
    }
    DaemonClient(port: sup.paths.port).busySnapshot { s in DispatchQueue.main.async { done(s, true) } }
  }

  /// Zgoda na instalację już jest (okno Sparkle albo pozycja menu): bezczynność → od razu, praca w toku → pytanie.
  private func decideRelaunch(install: @escaping () -> Void) {
    probeBusy { [weak self] snap, _ in
      guard let self else { return }
      switch RelaunchPolicy.decide(snap) {
      case .now:
        log("updates: idle — installing and relaunching")
        self.runInstall(install)
      case let .ask(n):
        guard !self.promptOpen else { self.pendingInstall = install; return }   // drugie pytanie naraz → jak „Później”
        self.promptOpen = true
        log("updates: work in progress (\(n)) — asking")
        UpdatePrompt.ask(count: n, snapshot: snap, version: self.tracker.available,
          interrupt: { [weak self] in
            self?.promptOpen = false
            log("updates: interrupt and install")
            self?.runInstall(install)
          },
          whenIdle: { [weak self] in
            guard let self else { return }
            self.promptOpen = false
            log("updates: install when the work in progress ends")
            self.tracker.apply(.waitingForIdle(busy: n))
            UpdatePrompt.installWhenIdle(poll: RelaunchPolicy.idlePollSeconds, probe: { [weak self] in self?.probeBusy($0) },
              progress: { [weak self] busy in self?.tracker.apply(.waitingForIdle(busy: busy)) },
              then: { [weak self] in self?.runInstall(install) })
          },
          later: { [weak self] in
            guard let self else { return }
            self.promptOpen = false
            log("updates: install postponed (Later)")
            self.pendingInstall = install
            self.tracker.apply(.reminder(version: self.tracker.available ?? ""))
          })
      }
    }
  }

  private func runInstall(_ install: () -> Void) {
    UpdatePrompt.cancelWaiting()
    pendingInstall = nil
    autoWaiting = nil
    tracker.apply(.installing)
    installApproved = true
    install()
    installApproved = false
  }

  /// Automatic mode: the update is downloaded; install now when idle, otherwise when the work in progress ends.
  /// No question and no interruption. A daemon that runs but does not answer counts as busy.
  private func autoInstall(_ install: @escaping () -> Void) {
    probeBusy { [weak self] snap, running in
      guard let self else { return }
      switch RelaunchPolicy.idleCheck(snap, daemonRunning: running) {
      case .install:
        log("updates: automatic — idle, installing and relaunching")
        self.runInstall(install)
      case let .wait(busy):
        log("updates: automatic — install when the work in progress ends")
        self.autoWaiting = install
        self.tracker.apply(.waitingForIdle(busy: busy))
        UpdatePrompt.installWhenIdle(poll: RelaunchPolicy.idlePollSeconds, probe: { [weak self] in self?.probeBusy($0) },
          progress: { [weak self] busy in self?.tracker.apply(.waitingForIdle(busy: busy)) },
          then: { [weak self] in self?.runInstall(install) })
      }
    }
  }
}

extension CodeSignature {
  var logName: String {
    switch self {
    case .unsigned: return "none"
    case .adhoc: return "adhoc"
    case .noTeam: return "no Team ID"
    case .team: return "Team ID"
    }
  }
}

#if canImport(Sparkle)
extension AppUpdater: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
  // Kanał beta tylko dla testerów (Ustawienia → „Wersje testowe”; K0-08, D4 §10.6).
  func allowedChannels(for updater: SPUUpdater) -> Set<String> {
    UpdateChannels.allowed(betaOptIn: betaChannel)
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    log("updates: new version available")
    tracker.apply(.found(version: item.displayVersionString))
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
    tracker.apply(.notFound(at: updater.lastUpdateCheckDate ?? Date()))
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    guard let error else { return }
    let e = error as NSError
    switch UpdateErrorClass.classify(domain: e.domain, code: e.code) {
    case .noUpdate: tracker.apply(.notFound(at: updater.lastUpdateCheckDate ?? Date()))
    case .canceled: log("updates: canceled by the user")
    case let .failure(cls):
      log("updates: cycle ended with error \(cls)")
      tracker.apply(.failed(at: Date(), errorClass: cls))
    }
  }

  // Łagodne przypomnienia: aplikacja paska menu nie dostaje okna nad pracą, tylko kropkę i wiersz w Stanie.
  var supportsGentleScheduledUpdateReminders: Bool { true }

  func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
    immediateFocus                                  // okno Sparkle tylko, gdy użytkownik i tak patrzy na aplikację
  }

  func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
    if handleShowingUpdate {
      tracker.apply(.found(version: update.displayVersionString))
    } else {
      log("updates: reminder (dot on the icon)")
      tracker.apply(.reminder(version: update.displayVersionString))
    }
  }

  func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
    tracker.apply(.attention)
  }

  // Koniec sesji okna Sparkle (odrzucenie, pominięcie, błąd). Przy odłożonej instalacji („Później”, „Zainstaluj, gdy
  // skończą”) kropka i czekanie zostają — sesję naprawdę kończy dopiero `didAbortWithError` (HIPOTEZA H-21a-2: Sparkle
  // nie kończy sesji, dopóki blok `shouldPostponeRelaunchForUpdate` nie został wywołany).
  func standardUserDriverWillFinishUpdateSession() {
    guard pendingInstall == nil, !tracker.waiting else { return }
    tracker.apply(.sessionFinished)
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
    let e = error as NSError
    if case .noUpdate = UpdateErrorClass.classify(domain: e.domain, code: e.code) { return }
    UpdatePrompt.cancelWaiting()
    pendingInstall = nil
    autoWaiting = nil
    tracker.apply(.sessionFinished)
  }

  // Restart odkładany, gdy agenci pracują (K0-07, D1 §5.7). Zawsze `true`: liczniki demona przychodzą asynchronicznie
  // (≤ 2 s), a przy bezczynności blok instalacji idzie od razu po odpowiedzi — bez blokowania wątku głównego.
  func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
               untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
    // The decision was made a moment ago (automatic mode or a resumed install): relaunch without a second check.
    if installApproved { return false }
    tracker.apply(.found(version: item.displayVersionString))
    decideRelaunch(install: installHandler)
    return true
  }

  // Automatic mode: Sparkle downloaded the update without asking. Taking the block keeps the install under
  // `RelaunchPolicy`; Sparkle still installs on quit if the app quits first.
  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    tracker.apply(.found(version: item.displayVersionString))
    autoInstall(immediateInstallHandler)
    return true
  }

  func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
    relaunchingForUpdate = true
    log("updates: relaunching after install")
    Relaunch.willTerminate?()                       // AppDelegate: zamknięcie bez drugiego pytania (pytanie już padło)
  }
}
#endif
