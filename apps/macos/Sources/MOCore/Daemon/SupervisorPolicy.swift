// Automat nadzorcy demona (D3 v2 §4.4, K0-03, K0-03c): czysta logika bez procesów i bez zegara systemowego. Zdarzenie +
// chwila (`now`, ms monotoniczne) → nowy stan + lista efektów do wykonania; wykonuje je `DaemonSupervisor` (procesy,
// HTTP, zegar). Dzięki temu `SupervisorPolicyTests` przechodzą każde przejście na atrapach.
//
// Stany: `stopped` → `starting` → `running` ⇄ `unhealthy` → `restarting(n)` → `fault`; poza tym `foreign(holder)`,
// `portConflict(holder)` i `stopping` (stop w toku: SIGTERM, ≤6 s, SIGKILL). Faulty: `crashLoop(lastExit)` (D3 §4.4),
// `launchFailed(klasa)` i `orphanSurvived(pid)` (K0-03c). Nazwy przypadków i ich zapis w logu (`logDescription`) są
// kontraktem K0-03c, przypiętym testem `nazwyStanowIFaultowWgK0_03c` (Stan w WP2-16 dopasowuje po przypadkach).
//
// | zdarzenie | przejście |
// |---|---|
// | `start()` (ze `stopped`) | `starting`; spawn; co 250 ms `GET /api/health` (limit 1 s) do 10 s |
// | zdrowie `mode == "daemon"` i `daemon.pid == child` | `running` (pid, `instanceId`, `startedAt`) |
// | wyjście kodem 0 w `starting` | oględziny `<dir>/dockd.lock`: żywy posiadacz z argv `<nasz dockd.cjs> run` = osierocony własny demon → SIGTERM, ≤3 s, SIGKILL, potem jedno automatyczne uruchomienie; inny żywy posiadacz → `foreign` (`legacyLaunchAgent`, gdy jest plist `com.modular-context.dock`), bez restartu; brak żywego posiadacza → jak awaria |
// | zdrowie odpowiada, ale `mode != "daemon"` albo inny pid | po 10 s od spawnu → `portConflict` (opis z `lsof`, asynchronicznie) |
// | 10 s bez żadnej odpowiedzi (K0-03c) | `lsof`: słucha ktoś inny → `portConflict`; inaczej → `unhealthy` |
// | w `portConflict`: sonda co 2 s zgodna | `running` (K0-03) |
// | w `running`: 3 kolejne nieudane sondy co 10 s | `unhealthy` → SIGTERM → po wyjściu `restarting` |
// | wyjście ≠ 0 albo sygnał (i każde nieoczekiwane wyjście poza `starting`) | `restarting(n)` po 1, 2, 4, 8, 16 s; > 5 restartów w 10 min → `fault(.crashLoop)` |
// | `stop()` | `stopping`: SIGTERM, ≤6 s, SIGKILL → `stopped`; efekt `notifyStopped` wykonawca realizuje dopiero po publikacji `stopped` (K0-03c) |
// | `retry()` (Stan) | z `fault`/`foreign`/`portConflict` → `starting`, licznik restartów zerowany; z `portConflict` przy żywym dziecku: SIGTERM, nowy start po jego wyjściu (K0-03c) |
import Foundation

// MARK: - stany

/// Nasz demon w `running`.
public struct RunningDaemon: Equatable, Sendable {
  public var pid: Int32
  public var instanceId: String
  /// ms od epoki Uniksa (`health.daemon.startedAt`).
  public var startedAt: Double
  public var version: String?
  public var dockdSHA256: String?

  public init(pid: Int32, instanceId: String, startedAt: Double, version: String? = nil, dockdSHA256: String? = nil) {
    self.pid = pid
    self.instanceId = instanceId
    self.startedAt = startedAt
    self.version = version
    self.dockdSHA256 = dockdSHA256
  }
}

/// Skąd obcy demon (D3 v2 §4.4, §11.2).
public enum HolderSource: String, Equatable, Sendable {
  /// Istnieje plist `com.modular-context.dock` (stara instalacja: `dockd install`, wtyczka Obsidiana).
  case legacyLaunchAgent
  case other
}

/// Obcy demon trzymający `<dir>/dockd.lock` (akcja „Przejmij”, §11.2).
public struct DaemonHolder: Equatable, Sendable {
  public var pid: Int32
  public var version: String
  public var port: Int
  public var source: HolderSource

  public init(pid: Int32, version: String, port: Int, source: HolderSource) {
    self.pid = pid
    self.version = version
    self.port = port
    self.source = source
  }
}

/// Kto zajmuje port tablicy (typowo wtyczka Obsidiana w trybie `embedded`).
public struct PortHolder: Equatable, Sendable {
  public var port: Int
  /// `mode` z jego `/api/health` (nil: nie odpowiada jak tablica).
  public var mode: String?
  public var pid: Int32?
  /// Nazwa procesu z `lsof` (np. „Obsidian”).
  public var command: String?

  public init(port: Int, mode: String? = nil, pid: Int32? = nil, command: String? = nil) {
    self.port = port
    self.mode = mode
    self.pid = pid
    self.command = command
  }
}

public enum SupervisorFault: Equatable, Sendable {
  /// > 5 restartów w 10 min.
  case crashLoop(lastExit: ProcessExit)
  /// Nie dało się uruchomić procesu (klasa błędu, np. brak `node` w bundlu).
  case launchFailed(String)
  /// Osierocony własny demon nie zniknął po SIGTERM i SIGKILL albo wrócił po jednym automatycznym starcie.
  case orphanSurvived(pid: Int32)
}

public enum SupervisorState: Equatable, Sendable {
  case stopped
  case starting
  case running(RunningDaemon)
  case unhealthy
  case restarting(attempt: Int)
  case fault(SupervisorFault)
  case foreign(DaemonHolder)
  case portConflict(PortHolder)
  case stopping

  /// Do logu: nazwa stanu i liczby, bez ścieżek i argv.
  public var logDescription: String {
    switch self {
    case .stopped: return "stopped"
    case .starting: return "starting"
    case let .running(d): return "running pid=\(d.pid)"
    case .unhealthy: return "unhealthy"
    case let .restarting(n): return "restarting attempt=\(n)"
    case let .fault(.crashLoop(e)): return "fault crash-loop (\(e))"
    case let .fault(.launchFailed(c)): return "fault launch-failed \(c)"
    case let .fault(.orphanSurvived(p)): return "fault orphan-survived pid=\(p)"
    case let .foreign(h): return "foreign pid=\(h.pid) port=\(h.port) source=\(h.source.rawValue)"
    case let .portConflict(h): return "portConflict port=\(h.port) mode=\(h.mode ?? "-") pid=\(h.pid.map(String.init) ?? "-")"
    case .stopping: return "stopping"
    }
  }
}

// MARK: - zdarzenia i efekty

public enum SupervisorTimer: Hashable, Sendable {
  case probe, startDeadline, restart, termDeadline, orphanPoll, orphanDeadline
}

public enum SupervisorEvent: Equatable, Sendable {
  case start, stop, retry
  case spawned(pid: Int32)
  case launchFailed(String)
  case exited(pid: Int32, ProcessExit)
  case fired(SupervisorTimer)
  /// Wynik sondy nr `seq` (starsze numery są pomijane).
  case health(seq: Int, HealthResult)
  case holder(HolderInspection)
  case port(PortListener?)
  case alive(pid: Int32, Bool)
}

public enum SupervisorEffect: Equatable, Sendable {
  case spawn
  case probe(seq: Int, timeoutMs: Int)
  /// Ustawia (albo przestawia) zegar.
  case schedule(SupervisorTimer, ms: Int)
  case cancel(SupervisorTimer)
  /// Sygnał do bieżącego dziecka.
  case signalChild(Int32)
  case inspectHolder
  case inspectPort
  case checkAlive(Int32)
  /// Sygnał do osieroconego własnego demona (nie dziecka).
  case signalPid(Int32, Int32)
  /// Stop zakończony: wywołać oczekujących na `stop(completion:)` — po publikacji stanu `stopped` (K0-03c).
  case notifyStopped
}

/// Czasy automatu (D3 v2 §4.4). Inne wartości tylko w testach na prawdziwych procesach.
public struct SupervisorTiming: Equatable, Sendable {
  public var startProbeMs = 250
  public var probeTimeoutMs = 1000
  public var startDeadlineMs = 10_000
  public var conflictProbeMs = 2000
  public var runningProbeMs = 10_000
  public var runningFailLimit = 3
  public var backoffMs = [1000, 2000, 4000, 8000, 16_000]
  public var crashWindowMs: Int64 = 600_000
  public var crashLimit = 5
  public var stopKillMs = 6000
  public var orphanKillMs = 3000
  public var orphanPollMs = 200
  /// Po SIGKILL sieroty tyle ms na zniknięcie, potem `fault(.orphanSurvived)`.
  public var orphanAfterKillMs = 1000

  public init() {}
  public static let standard = SupervisorTiming()
}

// MARK: - automat

public struct SupervisorPolicy: Sendable {
  /// Ścieżka `dockd.cjs`, z którą uruchamiamy demona (argv osieroconego własnego demona).
  public let dockd: String
  public let port: Int
  public let timing: SupervisorTiming

  public private(set) var state: SupervisorState = .stopped
  /// pid bieżącego dziecka (nil: brak procesu).
  public private(set) var child: Int32?
  /// Chwile restartów w oknie `crashWindowMs`.
  public private(set) var restartTimes: [Int64] = []

  enum AfterExit: Equatable, Sendable { case restart, stop, respawn }
  private var afterExit: AfterExit = .restart
  private var probeSeq = 0
  private var probeInFlight = false
  private var deadlinePassed = false
  private var mismatch: HealthInfo?
  private var failures = 0
  private var awaitingHolder = false
  private var orphanKilled = false
  private var orphanPid: Int32?
  private var orphanKillSent = false

  public init(dockd: String, port: Int, timing: SupervisorTiming = .standard) {
    self.dockd = dockd
    self.port = port
    self.timing = timing
  }

  /// Czy argv procesu (`ps -o args=`) to nasz demon: `<dockd> run` jako osobne słowa (wzór `lock.ts`
  /// `isDockdPsLine`, ale z pełną ścieżką naszego `dockd.cjs` — demon z `~/.modular-context/dock/daemon/` jest obcy).
  public static func isOwnDaemon(args: String, dockd: String) -> Bool {
    guard !dockd.isEmpty else { return false }
    let needle = dockd + " run"
    var from = args.startIndex
    while from < args.endIndex, let r = args.range(of: needle, range: from..<args.endIndex) {
      let before = r.lowerBound == args.startIndex || args[args.index(before: r.lowerBound)] == " "
      let after = r.upperBound == args.endIndex || args[r.upperBound].isWhitespace
      if before && after { return true }
      from = args.index(after: r.lowerBound)
    }
    return false
  }

  public mutating func handle(_ event: SupervisorEvent, now: Int64) -> [SupervisorEffect] {
    var fx: [SupervisorEffect] = []
    switch event {
    case .start:
      guard state == .stopped else { break }
      restartTimes = []
      orphanKilled = false
      beginSpawn(&fx)

    case .retry:
      switch state {
      case .fault, .foreign, .portConflict: break
      default: return []
      }
      restartTimes = []
      orphanKilled = false
      orphanPid = nil
      awaitingHolder = false
      if child != nil {
        // portConflict: dziecko żyje w backoffie bindu — nowe od razu próbuje portu.
        afterExit = .respawn
        state = .starting
        probeInFlight = false
        fx += [.cancel(.probe), .cancel(.startDeadline), .signalChild(SIGTERM),
               .schedule(.termDeadline, ms: timing.stopKillMs)]
      } else {
        beginSpawn(&fx)
      }

    case .stop:
      switch state {
      case .stopped: fx.append(.notifyStopped)
      case .stopping: break
      default:
        cancelWork(&fx)
        orphanPid = nil
        awaitingHolder = false
        probeInFlight = false
        if child != nil {
          afterExit = .stop
          state = .stopping
          fx += [.signalChild(SIGTERM), .schedule(.termDeadline, ms: timing.stopKillMs)]
        } else {
          state = .stopped
          fx.append(.notifyStopped)
        }
      }

    case let .spawned(pid):
      guard state == .starting, child == nil else { break }
      child = pid
      deadlinePassed = false
      mismatch = nil
      fx.append(.schedule(.startDeadline, ms: timing.startDeadlineMs))
      probe(&fx)

    case let .launchFailed(cls):
      guard state == .starting, child == nil else { break }
      cancelWork(&fx)
      state = .fault(.launchFailed(cls))

    case let .exited(pid, exit):
      guard let c = child, c == pid else { break }
      child = nil
      probeInFlight = false
      fx += [.cancel(.termDeadline), .cancel(.probe), .cancel(.startDeadline)]
      switch afterExit {
      case .stop:
        afterExit = .restart
        state = .stopped
        fx.append(.notifyStopped)
      case .respawn:
        beginSpawn(&fx)
      case .restart:
        if state == .starting, exit == .code(0) {
          // `lock.busy` → exit 0 (`daemon.ts`): kto trzyma lock?
          awaitingHolder = true
          fx.append(.inspectHolder)
        } else {
          crash(exit, now: now, &fx)
        }
      }

    case let .fired(t):
      fired(t, now: now, &fx)

    case let .health(seq, result):
      guard probeInFlight, seq == probeSeq, let c = child else { break }
      probeInFlight = false
      health(result, child: c, &fx)

    case let .holder(h):
      guard awaitingHolder, state == .starting, child == nil else { break }
      awaitingHolder = false
      guard let lock = h.lock, h.alive else { crash(.code(0), now: now, &fx); break }
      if let args = h.args, SupervisorPolicy.isOwnDaemon(args: args, dockd: dockd) {
        if orphanKilled {
          state = .fault(.orphanSurvived(pid: lock.pid))
        } else {
          orphanKilled = true
          orphanPid = lock.pid
          orphanKillSent = false
          fx += [.signalPid(lock.pid, SIGTERM), .schedule(.orphanPoll, ms: timing.orphanPollMs),
                 .schedule(.orphanDeadline, ms: timing.orphanKillMs)]
        }
      } else {
        state = .foreign(DaemonHolder(pid: lock.pid, version: lock.version, port: lock.port,
                                      source: h.legacyAgent ? .legacyLaunchAgent : .other))
      }

    case let .alive(pid, isAlive):
      guard let p = orphanPid, p == pid, state == .starting, child == nil else { break }
      if isAlive {
        fx.append(.schedule(.orphanPoll, ms: timing.orphanPollMs))
      } else {
        orphanPid = nil
        fx += [.cancel(.orphanDeadline), .cancel(.orphanPoll)]
        beginSpawn(&fx)
      }

    case let .port(listener):
      switch state {
      case .starting where deadlinePassed && child != nil && mismatch == nil:
        if let l = listener, l.pid != child {
          toConflict(PortHolder(port: port, mode: nil, pid: l.pid, command: l.command), &fx)
        } else {
          toUnhealthy(&fx)
        }
      case var .portConflict(h):
        guard let l = listener else { break }
        if h.pid == nil { h.pid = l.pid }
        if h.pid == l.pid { h.command = l.command }
        if h != stateConflictHolder { state = .portConflict(h) }
      default: break
      }
    }
    return fx
  }

  private var stateConflictHolder: PortHolder? {
    if case let .portConflict(h) = state { return h }
    return nil
  }

  // MARK: przejścia

  private mutating func beginSpawn(_ fx: inout [SupervisorEffect]) {
    state = .starting
    child = nil
    afterExit = .restart
    deadlinePassed = false
    mismatch = nil
    failures = 0
    probeInFlight = false
    awaitingHolder = false
    fx += [.cancel(.restart), .spawn]
  }

  private mutating func probe(_ fx: inout [SupervisorEffect]) {
    probeSeq += 1
    probeInFlight = true
    fx.append(.probe(seq: probeSeq, timeoutMs: timing.probeTimeoutMs))
  }

  private mutating func crash(_ exit: ProcessExit, now: Int64, _ fx: inout [SupervisorEffect]) {
    restartTimes = restartTimes.filter { now - $0 < timing.crashWindowMs } + [now]
    let n = restartTimes.count
    if n > timing.crashLimit || timing.backoffMs.isEmpty {
      state = .fault(.crashLoop(lastExit: exit))
      return
    }
    state = .restarting(attempt: n)
    fx.append(.schedule(.restart, ms: timing.backoffMs[min(n, timing.backoffMs.count) - 1]))
  }

  private mutating func toRunning(_ info: HealthInfo, child c: Int32, _ fx: inout [SupervisorEffect]) {
    state = .running(RunningDaemon(pid: c, instanceId: info.daemon?.instanceId ?? "", startedAt: info.daemon?.startedAt ?? 0,
                                   version: info.daemon?.version, dockdSHA256: info.daemon?.dockdSHA256))
    failures = 0
    mismatch = nil
    fx += [.cancel(.startDeadline), .schedule(.probe, ms: timing.runningProbeMs)]
  }

  private mutating func toConflict(_ h: PortHolder, _ fx: inout [SupervisorEffect]) {
    state = .portConflict(h)
    fx += [.cancel(.startDeadline), .schedule(.probe, ms: timing.conflictProbeMs)]
  }

  private mutating func toUnhealthy(_ fx: inout [SupervisorEffect]) {
    state = .unhealthy
    afterExit = .restart
    probeInFlight = false
    fx += [.cancel(.probe), .cancel(.startDeadline), .signalChild(SIGTERM),
           .schedule(.termDeadline, ms: timing.stopKillMs)]
  }

  /// Zegary pracy (bez `termDeadline`, który pilnuje bieżącego SIGTERM).
  private func cancelWork(_ fx: inout [SupervisorEffect]) {
    fx += [.cancel(.probe), .cancel(.startDeadline), .cancel(.restart), .cancel(.orphanPoll), .cancel(.orphanDeadline)]
  }

  private mutating func fired(_ t: SupervisorTimer, now: Int64, _ fx: inout [SupervisorEffect]) {
    switch t {
    case .probe:
      switch state {
      case .starting, .running, .portConflict:
        if child != nil && !probeInFlight { probe(&fx) }
      default: break
      }
    case .startDeadline:
      guard state == .starting, child != nil else { break }
      deadlinePassed = true
      if let m = mismatch {
        toConflict(PortHolder(port: port, mode: m.mode, pid: m.daemon?.pid), &fx)
      }
      fx.append(.inspectPort)
    case .restart:
      if case .restarting = state { beginSpawn(&fx) }
    case .termDeadline:
      if child != nil { fx.append(.signalChild(SIGKILL)) }
    case .orphanPoll:
      if let p = orphanPid { fx.append(.checkAlive(p)) }
    case .orphanDeadline:
      guard let p = orphanPid else { break }
      if !orphanKillSent {
        orphanKillSent = true
        fx += [.signalPid(p, SIGKILL), .schedule(.orphanDeadline, ms: timing.orphanAfterKillMs)]
      } else {
        orphanPid = nil
        fx.append(.cancel(.orphanPoll))
        state = .fault(.orphanSurvived(pid: p))
      }
    }
  }

  private mutating func health(_ result: HealthResult, child c: Int32, _ fx: inout [SupervisorEffect]) {
    var info: HealthInfo?
    if case let .ok(i) = result { info = i }
    let match = info?.matches(childPID: c) ?? false
    switch state {
    case .starting:
      if match, let i = info { toRunning(i, child: c, &fx); return }
      if let i = info { mismatch = i }
      if deadlinePassed, let m = mismatch {
        toConflict(PortHolder(port: port, mode: m.mode, pid: m.daemon?.pid), &fx)
        fx.append(.inspectPort)
      } else {
        fx.append(.schedule(.probe, ms: timing.startProbeMs))
      }
    case let .portConflict(h):
      if match, let i = info { toRunning(i, child: c, &fx); return }
      if let i = info, i.mode != h.mode {
        state = .portConflict(PortHolder(port: h.port, mode: i.mode, pid: i.daemon?.pid ?? h.pid, command: h.command))
      }
      fx.append(.schedule(.probe, ms: timing.conflictProbeMs))
    case .running:
      if match {
        failures = 0
        fx.append(.schedule(.probe, ms: timing.runningProbeMs))
      } else {
        failures += 1
        if failures >= timing.runningFailLimit { toUnhealthy(&fx) }
        else { fx.append(.schedule(.probe, ms: timing.runningProbeMs)) }
      }
    default: break
    }
  }
}
