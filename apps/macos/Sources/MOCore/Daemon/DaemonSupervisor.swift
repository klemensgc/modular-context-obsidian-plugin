// Nadzorca osadzonego demona (D3 v2 §4.1–4.4, K0-03, K0-03b, K0-03c, K0-37): proces potomny aplikacji
// `<bundle>/Contents/Helpers/node <bundle>/Contents/Resources/daemon/dockd.cjs run` — argv dokładnie jak pod launchd
// (`lock.ts` rozpoznaje własny proces po `dockd.cjs run`), `cwd = HOME`, env wyłącznie z listy dozwolonej K0-03b
// (z powłoki logowania, `LoginShellEnv`) + `MC_DOCK_SUPERVISOR=stdin`; stdin = rura, której koniec zapisu trzyma
// aplikacja i nigdy do niej nie pisze (wyjście albo awaria aplikacji → EOF → demon kończy się ≤1 s, W1);
// stdout/stderr → `dockd.stderr.log` (łapie awarie przed loggerem demona). `MC_DOCK_NOTIFY` aplikacja nie ustawia
// (K0-03a; o banerach decyduje ustawienie tablicy). `extraEnv` (izolacja testów: `HOME`, `MC_DOCK_DIR`,
// `MC_DOCK_PORT`, `MC_DOCK_NOTIFY=0`, `MC_DOCK_SYNC_TRIPWIRE=1`) tylko przez inicjalizator `internal` — cel
// `moduleONE` go nie widzi (K0-37).
//
// Wykonawca automatu `SupervisorPolicy`: cała praca na jednej kolejce zegara (`SupervisorClock`), zdarzenia z
// procesów, HTTP i oględzin wracają na nią przez `clock.run`; skrzynka zdarzeń wyklucza ponowne wejście.
// `onStateChange` przychodzi na tej kolejce — UI przechodzi na wątek główny samo. Kolejność po zdarzeniu (K0-03c):
// efekty → publikacja stanu (`state` + `onStateChange`) → dopiero potem completion oczekujących na `stop`.
import Foundation

// MARK: - zegar

public protocol SupervisorCancellable: AnyObject {
  func cancel()
}

/// Kolejka i czas nadzorcy. Produkcja: `DispatchSupervisorClock`; testy automatu: zegar ręczny.
public protocol SupervisorClock: AnyObject {
  /// Czas monotoniczny w ms.
  func nowMs() -> Int64
  /// Praca na kolejce nadzorcy (później, nie w miejscu wywołania).
  func run(_ work: @escaping () -> Void)
  func after(ms: Int, _ work: @escaping () -> Void) -> SupervisorCancellable
}

public final class DispatchSupervisorClock: SupervisorClock {
  public let queue: DispatchQueue

  public init(label: String = "com.receptionos.moduleone.supervisor") {
    queue = DispatchQueue(label: label, qos: .utility)
  }

  public func nowMs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }
  public func run(_ work: @escaping () -> Void) { queue.async(execute: work) }

  public func after(ms: Int, _ work: @escaping () -> Void) -> SupervisorCancellable {
    let item = DispatchWorkItem(block: work)
    queue.asyncAfter(deadline: .now() + .milliseconds(max(0, ms)), execute: item)
    return DispatchCancellable(item)
  }
}

final class DispatchCancellable: SupervisorCancellable {
  let item: DispatchWorkItem
  init(_ item: DispatchWorkItem) { self.item = item }
  func cancel() { item.cancel() }
}

// MARK: - położenie demona

/// `node` i `dockd.cjs`, którymi aplikacja uruchamia demona (K0-05).
public struct DaemonLocation: Equatable, Sendable {
  public var node: String
  public var dockd: String

  public init(node: String, dockd: String) {
    self.node = node
    self.dockd = dockd
  }

  /// Z bundla: `Contents/Helpers/node`, `Contents/Resources/daemon/dockd.cjs`.
  public static func bundle(_ bundlePath: String) -> DaemonLocation {
    let c = (bundlePath as NSString).appendingPathComponent("Contents")
    return DaemonLocation(node: (c as NSString).appendingPathComponent("Helpers/node"),
                          dockd: (c as NSString).appendingPathComponent("Resources/daemon/dockd.cjs"))
  }

  /// Tryb deweloperski (binarka z `.build/`, D3 v2 §3.1 pkt 3): `MO_NODE` i `MO_DOCKD` (bezwzględne albo względem
  /// `cwd`, nazwy jak w testach integracyjnych §14.3); nil, gdy którejś brak.
  public static func development(env: [String: String], cwd: String = FileManager.default.currentDirectoryPath) -> DaemonLocation? {
    guard let n = env["MO_NODE"], !n.isEmpty, let d = env["MO_DOCKD"], !d.isEmpty else { return nil }
    return DaemonLocation(node: DockPaths.absolute(n, cwd: cwd), dockd: DockPaths.absolute(d, cwd: cwd))
  }
}

// MARK: - nadzorca

public final class DaemonSupervisor: @unchecked Sendable {
  public let location: DaemonLocation
  /// Env dziecka: lista dozwolona K0-03b + `MC_DOCK_SUPERVISOR=stdin` (+ `extraEnv` w testach).
  public let environment: [String: String]
  /// Ścieżki liczone z env dziecka (te same co w demonie: port, lock, log).
  public let paths: DockPaths
  public let cwd: String

  private let launcher: ProcessLauncher
  private let healthClient: HealthClient
  private let inspector: ProcessInspector
  private let clock: SupervisorClock
  private let log: (String) -> Void

  // Tylko na kolejce zegara.
  private var policy: SupervisorPolicy
  private var handle: LaunchedProcess?
  private var timers: [SupervisorTimer: SupervisorCancellable] = [:]
  private var timerGen: [SupervisorTimer: Int] = [:]
  private var mailbox: [SupervisorEvent] = []
  private var draining = false
  private var stopWaiters: [() -> Void] = []

  // Odczyt z dowolnego wątku.
  private let snapLock = NSLock()
  private var _state: SupervisorState = .stopped
  private var _child: Int32?
  private var _onStateChange: ((SupervisorState) -> Void)?
  private var _onChildStarted: ((Int32) -> Void)?

  /// Produkcja: prawdziwe procesy, HTTP, `ps`/`lsof`, kolejka `utility`. `loginEnv` = wynik `LoginShellEnv`
  /// (filtrowany jeszcze raz listą K0-03b — nic spoza niej nie trafi do demona). `appVersion` (`appVersion(info:)`)
  /// trafia do demona jako `MC_APP_VERSION`: Multiplayer pokazuje ją drugiej stronie przy parze.
  public convenience init(location: DaemonLocation, loginEnv: [String: String], appVersion: String? = nil,
                          log: @escaping (String) -> Void = { _ in }) throws {
    try self.init(location: location, loginEnv: loginEnv, extraEnv: [:], appVersion: appVersion, launcher: FoundationProcessLauncher(),
                  health: URLSessionHealthClient(), inspector: SystemProcessInspector(), clock: DispatchSupervisorClock(),
                  timing: .standard, log: log)
  }

  /// Pełny inicjalizator — `internal`: `extraEnv` i atrapy wyłącznie w testach (K0-37).
  init(location: DaemonLocation, loginEnv: [String: String], extraEnv: [String: String], appVersion: String? = nil,
       launcher: ProcessLauncher, health: HealthClient, inspector: ProcessInspector, clock: SupervisorClock,
       timing: SupervisorTiming, log: @escaping (String) -> Void) throws {
    self.location = location
    let env = DaemonSupervisor.childEnvironment(loginEnv: loginEnv, extraEnv: extraEnv, appVersion: appVersion)
    self.environment = env
    let home = env["HOME"] ?? NSHomeDirectory()
    self.cwd = home
    self.paths = try DockPaths.resolve(env: env, home: home, cwd: home)
    self.launcher = launcher
    self.healthClient = health
    self.inspector = inspector
    self.clock = clock
    self.log = log
    self.policy = SupervisorPolicy(dockd: location.dockd, port: paths.port, timing: timing)
  }

  /// Env dziecka (K0-03, K0-03b): z `loginEnv` tylko lista dozwolona (`LoginEnvPolicy`), `HOME` zawsze obecny,
  /// `MC_DOCK_SUPERVISOR=stdin`, `MC_APP_VERSION` z `appVersion` (wartość spoza wzorca usługi nie trafia do demona);
  /// `extraEnv` (tylko testy) nadpisuje na końcu.
  static func childEnvironment(loginEnv: [String: String], extraEnv: [String: String], appVersion: String? = nil) -> [String: String] {
    var env = LoginEnvPolicy.filter(loginEnv)
    if (env["HOME"] ?? "").isEmpty { env["HOME"] = NSHomeDirectory() }
    env["MC_DOCK_SUPERVISOR"] = "stdin"
    if let v = appVersion, DaemonSupervisor.isAppVersion(v) { env["MC_APP_VERSION"] = v }
    for (k, v) in extraEnv { env[k] = v }
    return env
  }

  /// Wersja aplikacji dla demona: `CFBundleShortVersionString+CFBundleVersion` (np. `1.0.0-beta.5+5`), żeby dwa Maki
  /// z różnymi buildami tej samej wersji też się różniły; bez numeru budowy sama wersja; nil, gdy brak wersji albo
  /// napis nie przechodzi wzorca usługi (`sanitizeVersion` w `multiplayer/schema.ts`).
  public static func appVersion(info: [String: Any]?) -> String? {
    guard let v = info?["CFBundleShortVersionString"] as? String, !v.isEmpty else { return nil }
    let build = (info?["CFBundleVersion"] as? String) ?? ""
    let s = build.isEmpty ? v : "\(v)+\(build)"
    return isAppVersion(s) ? s : nil
  }

  /// Wzorzec usługi: `^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$`.
  static func isAppVersion(_ s: String) -> Bool {
    s.range(of: #"^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$"#, options: .regularExpression) != nil
  }

  /// Polecenie dziecka (D3 v2 §4.2).
  public var launchSpec: LaunchSpec {
    LaunchSpec(executable: location.node, arguments: [location.dockd, "run"], environment: environment, cwd: cwd,
               outputPath: paths.daemonStderrLog, holdStdin: true)
  }

  public var state: SupervisorState { snapLock.lock(); defer { snapLock.unlock() }; return _state }
  /// pid bieżącego dziecka (dla `LOCAL_PEERPID` w `HostLink` i Stanu).
  public var childPID: Int32? { snapLock.lock(); defer { snapLock.unlock() }; return _child }
  /// Zmiana stanu, na kolejce nadzorcy.
  public var onStateChange: ((SupervisorState) -> Void)? {
    get { snapLock.lock(); defer { snapLock.unlock() }; return _onStateChange }
    set { snapLock.lock(); _onStateChange = newValue; snapLock.unlock() }
  }

  /// Nowe dziecko uruchomione (pid), na kolejce nadzorcy, zaraz po `spawn` — przed sprawdzeniem zdrowia. Tu pakiet
  /// zdalnego dostępu wysyła `remote.hello` i `remote.state` (WP-REMOTE PLAN §5.2, §11): rura buforuje ramki, zanim
  /// usługa zacznie czytać stdin.
  public var onChildStarted: ((Int32) -> Void)? {
    get { snapLock.lock(); defer { snapLock.unlock() }; return _onChildStarted }
    set { snapLock.lock(); _onChildStarted = newValue; snapLock.unlock() }
  }

  /// Zapis do stdin bieżącego dziecka, na kolejce nadzorcy (nigdy na wątku głównym). `completion(false)`, gdy
  /// dziecka nie ma albo zapis się nie udał; wołane na kolejce nadzorcy.
  public func sendToChild(_ data: Data, completion: ((Bool) -> Void)? = nil) {
    clock.run { [self] in
      let ok = handle?.writeStdin(data) ?? false
      completion?(ok)
    }
  }

  public func start() { clock.run { [self] in enqueue(.start) } }
  public func retry() { clock.run { [self] in enqueue(.retry) } }

  /// SIGTERM, ≤6 s, SIGKILL; `completion` po zatrzymaniu, na kolejce nadzorcy. Kontrakt K0-03c: zanim completion
  /// zostanie wywołane, `state == .stopped` jest już opublikowany, a `onStateChange(.stopped)` — wywołane (completion
  /// może od razu czytać `state` i polegać na tym, że UI dostał `.stopped`). Ze `stopped` completion przychodzi od razu.
  public func stop(completion: (() -> Void)? = nil) {
    clock.run { [self] in
      if let completion { stopWaiters.append(completion) }
      enqueue(.stop)
    }
  }

  /// Tylko testy (T-INT-1, K0-37): zamknięcie końca zapisu rury stdin, jak przy awarii aplikacji.
  func closeChildStdinForTesting() { clock.run { [self] in handle?.closeStdin() } }

  // MARK: pętla zdarzeń

  private func enqueue(_ e: SupervisorEvent) {
    mailbox.append(e)
    guard !draining else { return }
    draining = true
    while !mailbox.isEmpty {
      let event = mailbox.removeFirst()
      if case let .exited(pid, _) = event, let h = handle, h.pid == pid {
        h.closeStdin()
        handle = nil
        setChild(nil)
      }
      let before = policy.state
      let effects = policy.handle(event, now: clock.nowMs())
      // K0-03c: `.notifyStopped` dopiero po publikacji stanu — inaczej oczekujący na `stop(completion:)` (wątek
      // testu, `applicationShouldTerminate`) budzi się, zanim `state` przestanie być `.stopping`, a `onStateChange`
      // przychodzi po completion (wyścig z weryfikacji WP2-05).
      var wakeStopWaiters = false
      for f in effects {
        if f == .notifyStopped { wakeStopWaiters = true } else { execute(f) }
      }
      let after = policy.state
      if after != before { publish(after, event: event) }
      if wakeStopWaiters { notifyStopWaiters() }
    }
    draining = false
  }

  /// Completion oczekujących na `stop` — wyłącznie z `enqueue`, po `publish` (K0-03c).
  private func notifyStopWaiters() {
    let waiters = stopWaiters
    stopWaiters = []
    for w in waiters { w() }
  }

  private func setChild(_ pid: Int32?) { snapLock.lock(); _child = pid; snapLock.unlock() }

  private func publish(_ s: SupervisorState, event: SupervisorEvent) {
    snapLock.lock(); _state = s; let cb = _onStateChange; snapLock.unlock()
    var line = "daemon.state \(s.logDescription)"
    if case let .exited(_, e) = event { line += " po wyjściu (\(e))" }
    log(line)
    cb?(s)
  }

  private func execute(_ f: SupervisorEffect) {
    switch f {
    case .spawn:
      let spec = launchSpec
      do {
        let h = try launcher.launch(spec) { [weak self] pid, exit in
          guard let self else { return }
          self.clock.run { self.enqueue(.exited(pid: pid, exit)) }
        }
        handle = h
        setChild(h.pid)
        mailbox.insert(.spawned(pid: h.pid), at: 0)
        if let cb = onChildStarted { let pid = h.pid; clock.run { cb(pid) } }
      } catch {
        mailbox.insert(.launchFailed(errorClass(error)), at: 0)
      }
    case let .probe(seq, timeoutMs):
      healthClient.health(port: paths.port, timeoutMs: timeoutMs) { [weak self] r in
        guard let self else { return }
        self.clock.run { self.enqueue(.health(seq: seq, r)) }
      }
    case let .schedule(t, ms):
      timers[t]?.cancel()
      let gen = (timerGen[t] ?? 0) + 1
      timerGen[t] = gen
      timers[t] = clock.after(ms: ms) { [weak self] in
        guard let self, self.timerGen[t] == gen else { return }
        self.timers[t] = nil
        self.enqueue(.fired(t))
      }
    case let .cancel(t):
      timers[t]?.cancel()
      timers[t] = nil
      timerGen[t] = (timerGen[t] ?? 0) + 1
    case let .signalChild(sig):
      handle?.signal(sig)
    case .inspectHolder:
      inspector.inspectHolder(lockPath: paths.lock, legacyAgentPath: paths.legacyDockPlist) { [weak self] r in
        guard let self else { return }
        self.clock.run { self.enqueue(.holder(r)) }
      }
    case .inspectPort:
      inspector.listener(port: paths.port) { [weak self] l in
        guard let self else { return }
        self.clock.run { self.enqueue(.port(l)) }
      }
    case let .checkAlive(pid):
      mailbox.append(.alive(pid: pid, inspector.isAlive(pid)))
    case let .signalPid(pid, sig):
      log("daemon.orphan pid=\(pid) sygnał \(sig)")
      inspector.signal(pid, sig)
    case .notifyStopped:
      // Obsługiwane w `enqueue` po publikacji stanu (`notifyStopWaiters`, K0-03c), nigdy tutaj.
      break
    }
  }
}
