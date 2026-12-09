// Gotowa aplikacja z obrazu .dmg w cyklu życia: tryb z paczki (`InstallMode`), migawka instalacji ze źródeł
// (`SourceInstallProbe`, tylko odczyt) i decyzja startu (`ReadyAppStart`). Budowa ze źródeł przechodzi tędy bez zmian
// (`.normal`). Przy samym uruchomieniu gotowa aplikacja niczego nie zakłada: usługa startuje po geście w oknie Set Up
// („Start” przy usłudze albo „use this app” → „Switch”). Przepięcie i powrót wykonuje `SourceSwitchExecutor` (MOCore)
// poza wątkiem głównym. Log tylko klasami, bez ścieżek osoby.
import AppKit
import MOCore

final class ReadyAppWiring {
  static let shared = ReadyAppWiring()

  /// Tryb z paczki (raz na proces).
  static let mode: InstallMode = InstallMode.detect(
    isAppBundle: Bundle.main.bundleURL.pathExtension.lowercased() == "app",
    buildInfo: BuildInfoLoad.load(resourcesDirectory: Bundle.main.resourceURL))

  private(set) var probe: SourceInstallProbe?
  private(set) var collision: SourceInstallCollision = .none
  private(set) var start: ReadyAppStart = .normal
  /// Automat wiersza wyboru (tylko przy kolizji).
  private(set) var flow = SourceChoiceFlow(choice: nil)
  /// Usługa dozwolona po geście: `AppDelegate` uruchamia nadzorcę i odkłada start przewodnika do tej chwili.
  var onServiceAllowed: (() -> Void)?
  /// Zmiana stanu (okno Set Up przebudowuje wiersz).
  var onChange: (() -> Void)?
  private var supervisor: DaemonSupervisor?
  /// Jest kopia zapasowa nieodwołanego przepięcia (wiersz zostaje z „Go back to the source build”).
  private(set) var hasSwitchRecord = false

  /// Wiersz wyboru widoczny: kolizja, wybór w toku albo przepięcie z kopią do powrotu.
  var showsChoice: Bool {
    switch flow.phase {
    case .previewing, .confirm, .switching, .reverting, .failed: return true
    case .switched: return collision.isPresent || hasSwitchRecord
    case .ask, .kept: return collision.isPresent
    }
  }

  private var storage: FlagStorage { UserDefaults.standard }

  var switchRoot: String { (AppConfig.paths.appSupportDir as NSString).appendingPathComponent("source-switch") }

  /// Krok 5a (`AppDelegate`, poza wątkiem głównym, ≤3 s): migawka dysku i oględziny locka usługi.
  func evaluate() -> ReadyAppStart {
    guard ReadyAppWiring.mode == .readyApp else { return .normal }
    let paths = AppConfig.paths
    let sem = DispatchSemaphore(value: 0)
    var seen = ServiceSeen.none
    SystemProcessInspector().inspectHolder(lockPath: paths.lock, legacyAgentPath: paths.legacyDockPlist) { h in
      seen = ServiceSeen.from(lockPresent: h.lock != nil, alive: h.alive, args: h.args, thisBundle: Bundle.main.bundlePath)
      sem.signal()
    }
    if sem.wait(timeout: .now() + 3) == .timedOut { seen = .other }    // nie wiemy, kto trzyma usługę: ostrożnie
    let p = SourceInstallProbe.gather(home: NSHomeDirectory(), thisBundle: Bundle.main.bundlePath, paths: paths, service: seen)
    let c = SourceInstallCollision.detect(p)
    let choice = SourceInstallChoice.load(storage: storage)
    let s = ReadyAppStart.decide(mode: .readyApp, accepted: ReadyAppGate.accepted(storage: storage), collision: c, choice: choice)
    let rec = SourceSwitchRecord.latest(root: switchRoot) != nil
    DispatchQueue.main.async {
      self.hasSwitchRecord = rec
      self.probe = p
      self.collision = c
      self.start = s
      self.flow = SourceChoiceFlow(choice: choice)
      log("readyapp.start \(s) kolizja=\(c.isPresent) ślady=\(c.evidence.filter(\.active).count)")
    }
    return s
  }

  func attach(_ sup: DaemonSupervisor) { supervisor = sup }

  /// „Start” przy usłudze w oknie Set Up (gotowa aplikacja przed gestem).
  func allowServiceByGesture() {
    guard ReadyAppWiring.mode == .readyApp, start == .waitForSetUp else { return }
    allowService()
  }

  private func allowService() {
    ReadyAppGate.markAccepted(storage: storage)
    start = .normal
    log("readyapp.usługa po geście")
    onServiceAllowed?()
    onChange?()
  }

  // MARK: wiersz wyboru

  func handle(_ input: SourceChoiceFlow.Input) {
    let fx = flow.handle(input)
    onChange?()
    for e in fx { execute(e) }
  }

  private func execute(_ e: SourceChoiceFlow.Effect) {
    switch e {
    case .preview: preview()
    case let .perform(plan): perform(plan)
    case let .saveChoice(c):
      SourceInstallChoice.save(c, storage: storage)
      if c == .keepSource { start = .keepSource }
      log("readyapp.wybór \(c.rawValue)")
    case .startService: allowService()
    case .revert: revert()
    }
  }

  private func cli() -> DaemonCLI? { supervisor.map { DaemonCLI(supervisor: $0) } }

  private func preview() {
    guard let cli = cli(), let p = probe else { handle(.previewed(.failure(.blocked(.previewFailed("no-service-runtime"))))); return }
    let launcher = AppConfig.paths.launcher
    DispatchQueue.global(qos: .userInitiated).async {
      let r: Result<SourceSwitchPlan, SourceSwitchError>
      switch cli.hooks(.install(dryRun: true, expect: nil, codex: true)) {
      case let .success(out) where out.document.error == nil:
        r = .success(SourceSwitchPlan.make(probe: p, launcherPath: launcher, previewFiles: out.document.files.map(\.path)))
      case let .success(out): r = .failure(.blocked(.previewFailed(out.document.error?.code ?? "refused")))
      case let .failure(f): r = .failure(.blocked(.previewFailed(f.logDescription)))
      }
      DispatchQueue.main.async { self.handle(.previewed(r)) }
    }
  }

  private func executor() -> SourceSwitchExecutor? {
    guard let cli = cli() else { return nil }
    return SourceSwitchExecutor(root: switchRoot, launchctl: { args in
      let r = BoundedProcess.run(executable: "/bin/launchctl", arguments: args, environment: ["PATH": "/usr/bin:/bin"],
                                 timeoutMs: 10_000, maxBytes: 64 * 1024)
      if case let .code(code)? = r.exit { return code }
      return -1
    }, installHooks: {
      switch cli.hooks(.install(dryRun: false, expect: nil, codex: true)) {
      case let .success(out) where out.document.error == nil && out.exitCode == 0: return nil
      case let .success(out): return out.document.error?.code ?? "exit-\(out.exitCode)"
      case let .failure(f): return f.logDescription
      }
    })
  }

  private func perform(_ plan: SourceSwitchPlan) {
    guard let ex = executor() else { handle(.performed(.failure(.backupFailed))); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let r = ex.perform(plan)
      DispatchQueue.main.async {
        log("readyapp.przepięcie \(r.isSuccess ? "ok" : "błąd")")
        if case .success = r { self.collision = .none; self.hasSwitchRecord = true }
        self.handle(.performed(r))
      }
    }
  }

  private func revert() {
    guard let ex = executor(), let rec = SourceSwitchRecord.latest(root: switchRoot) else {
      handle(.reverted(.changedSince([]))); return
    }
    // Usługa tej kopii schodzi przed powrotem: hooki i usługa wracają do instalacji ze źródeł.
    supervisor?.stop { }
    DispatchQueue.global(qos: .userInitiated).async {
      let e = ex.revert(rec)
      DispatchQueue.main.async {
        log("readyapp.powrót \(e == nil ? "ok" : "błąd")")
        if e == nil { self.hasSwitchRecord = false }
        self.handle(.reverted(e))
      }
    }
  }
}

private extension Result {
  var isSuccess: Bool { if case .success = self { return true } else { return false } }
}
