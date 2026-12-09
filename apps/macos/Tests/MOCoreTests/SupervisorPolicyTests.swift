// SupervisorPolicyTests (D3 v2 §4.4, §14.2; K0-03, K0-03b, K0-03c, K0-37): każde przejście automatu nadzorcy na atrapach
// `ProcessLauncher` / `HealthClient` / `SupervisorClock` (zegar ręczny) / `ProcessInspector` — bez procesów, bez sieci,
// bez prawdziwego czasu. Testy idą przez `DaemonSupervisor` (wykonawca efektów), więc sprawdzają też kolejność
// efektów, zegary i odrzucanie spóźnionych zdarzeń.
import Foundation
import Testing
@testable import MOCore

// MARK: - atrapy

final class ManualToken: SupervisorCancellable {
  var cancelled = false
  func cancel() { cancelled = true }
}

/// Zegar ręczny: `run` = praca „za chwilę” (termin = teraz), `advance` wykonuje dojrzałe prace po kolei.
final class ManualClock: SupervisorClock {
  private(set) var now: Int64 = 5_000_000
  private var items: [(due: Int64, seq: Int, token: ManualToken, work: () -> Void)] = []
  private var seq = 0

  func nowMs() -> Int64 { now }
  func run(_ work: @escaping () -> Void) { _ = add(0, work) }
  func after(ms: Int, _ work: @escaping () -> Void) -> SupervisorCancellable { add(Int64(ms), work) }

  private func add(_ ms: Int64, _ work: @escaping () -> Void) -> ManualToken {
    seq += 1
    let t = ManualToken()
    items.append((now + ms, seq, t, work))
    return t
  }

  /// Przesuwa czas o `ms`, wykonując po drodze wszystko, co dojrzało (termin, potem kolejność dodania).
  func advance(_ ms: Int64 = 0) {
    let target = now + ms
    while true {
      items.removeAll { $0.token.cancelled }
      var best: Int?
      for i in items.indices where items[i].due <= target {
        if let b = best, (items[b].due, items[b].seq) <= (items[i].due, items[i].seq) { continue }
        best = i
      }
      guard let i = best else { break }
      let it = items.remove(at: i)
      now = max(now, it.due)
      it.work()
    }
    now = target
  }
}

final class FakeProc: LaunchedProcess {
  let pid: Int32
  var signals: [Int32] = []
  var stdinClosed = false
  /// Zapisane bajty stdin (ramki `remote.*`).
  var written = Data()
  var exited = false
  init(pid: Int32) { self.pid = pid }
  func signal(_ sig: Int32) { signals.append(sig) }
  func closeStdin() { stdinClosed = true }
  func writeStdin(_ data: Data) -> Bool {
    guard !stdinClosed, !exited else { return false }
    written.append(data)
    return true
  }
  /// Zapisane linie (bez `\n`).
  var lines: [String] {
    String(decoding: written, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
  }
}

final class FakeLauncher: ProcessLauncher {
  var specs: [LaunchSpec] = []
  var procs: [FakeProc] = []
  var nextPid: Int32 = 1000
  var failWith: Error?
  private var exits: [Int32: (Int32, ProcessExit) -> Void] = [:]

  func launch(_ spec: LaunchSpec, onExit: @escaping (Int32, ProcessExit) -> Void) throws -> LaunchedProcess {
    if let e = failWith { throw e }
    specs.append(spec)
    nextPid += 1
    let p = FakeProc(pid: nextPid)
    procs.append(p)
    exits[nextPid] = onExit
    return p
  }

  /// Dziecko kończy się (zdarzenie trafia na zegar; potrzebne `advance`).
  func exit(_ pid: Int32, _ e: ProcessExit) { exits.removeValue(forKey: pid)?(pid, e) }
  var last: FakeProc { procs[procs.count - 1] }
}

final class FakeHealth: HealthClient {
  let clock: ManualClock
  /// nil = brak odpowiedzi (limit czasu po `timeoutMs`, jak prawdziwy klient).
  var responder: () -> HealthResult? = { .failed(.unreachable) }
  var calls: [Int64] = []
  init(clock: ManualClock) { self.clock = clock }

  func health(port: Int, timeoutMs: Int, completion: @escaping (HealthResult) -> Void) {
    calls.append(clock.now)
    if let r = responder() { completion(r) } else { _ = clock.after(ms: timeoutMs) { completion(.failed(.timeout)) } }
  }
}

final class FakeInspector: ProcessInspector {
  var holder = HolderInspection(lock: nil, alive: false, args: nil, legacyAgent: false)
  var listenerResult: PortListener?
  var alive: Set<Int32> = []
  /// Sygnały, od których dany pid ginie.
  var diesOn: [Int32: Set<Int32>] = [:]
  var signals: [[Int32]] = []
  var holderCalls = 0
  var listenerCalls = 0

  func inspectHolder(lockPath: String, legacyAgentPath: String, completion: @escaping (HolderInspection) -> Void) {
    holderCalls += 1
    completion(holder)
  }
  func listener(port: Int, completion: @escaping (PortListener?) -> Void) {
    listenerCalls += 1
    completion(listenerResult)
  }
  func isAlive(_ pid: Int32) -> Bool { alive.contains(pid) }
  func signal(_ pid: Int32, _ sig: Int32) {
    signals.append([pid, sig])
    if diesOn[pid]?.contains(sig) == true { alive.remove(pid) }
  }
}

let NODE = "/Applications/moduleONE.app/Contents/Helpers/node"
let DOCKD = "/Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs"

func ours(_ pid: Int32) -> HealthResult {
  .ok(HealthInfo(ok: true, mode: "daemon", serverInstanceId: "srv", pending: 0, hosts: 0,
                 daemon: DaemonHealth(pid: pid, instanceId: "9f8e7d6c5b4a3210", version: "0.1.0", startedAt: 1_761_400_000_000)))
}

let embedded = HealthResult.ok(HealthInfo(ok: true, mode: "embedded", serverInstanceId: "obs", pending: 0))

final class Harness {
  let clock = ManualClock()
  let launcher = FakeLauncher()
  let health: FakeHealth
  let inspector = FakeInspector()
  let sup: DaemonSupervisor
  var states: [SupervisorState] = []
  let logs: LogBox

  init(loginEnv: [String: String] = ["HOME": "/Users/t", "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8"],
       extraEnv: [String: String] = [:]) {
    health = FakeHealth(clock: clock)
    let box = LogBox()
    logs = box
    sup = try! DaemonSupervisor(location: DaemonLocation(node: NODE, dockd: DOCKD), loginEnv: loginEnv, extraEnv: extraEnv,
                                launcher: launcher, health: health, inspector: inspector, clock: clock, timing: .standard,
                                log: { box.lines.append($0) })
    sup.onStateChange = { [unowned self] s in states.append(s) }
  }

  var state: SupervisorState { sup.state }
  func tick(_ ms: Int64 = 0) { clock.advance(ms) }
  /// Zdrowie zgodne z bieżącym dzieckiem.
  func answerOurs() { health.responder = { [unowned self] in ours(launcher.last.pid) } }
  func startRunning() {
    answerOurs()
    sup.start()
    tick()
  }
}

final class LogBox { var lines: [String] = [] }

func isRunning(_ s: SupervisorState) -> Bool { if case .running = s { return true }; return false }

// MARK: - testy

@Suite struct SupervisorPolicyTests {
  @Test func spawnArgvCwdIEnvZListyDozwolonej() {
    let h = Harness(loginEnv: [
      "HOME": "/Users/t", "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "LANG": "pl_PL.UTF-8",
      "NODE_OPTIONS": "--inspect", "NODE_PATH": "/x", "DYLD_INSERT_LIBRARIES": "/x.dylib",
      "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDECODE": "1", "TERM_PROGRAM": "iTerm.app",
      "ANTHROPIC_BASE_URL": "http://proxy", "CLAUDE_CODE_USE_BEDROCK": "1", "AWS_PROFILE": "p",
      "HTTPS_PROXY": "http://p:3128", "no_proxy": "localhost", "CLAUDE_CONFIG_DIR": "/Users/t/.claude-alt",
      "MC_DOCK_NOTIFY": "1", "MC_DOCK_DIR": "/zly", "MC_DOCK_PORT": "1234", "USER": "t",
      "TMPDIR": "/var/folders/t/T/", "SHELL": "/bin/zsh", "LOGNAME": "t",
    ])
    h.sup.start()
    h.tick()
    #expect(h.launcher.specs.count == 1)
    let spec = h.launcher.specs[0]
    #expect(spec.executable == NODE)
    #expect(spec.arguments == [DOCKD, "run"])
    #expect(spec.cwd == "/Users/t")
    #expect(spec.holdStdin)
    #expect(spec.outputPath == "/Users/t/Library/Logs/modular-context/dockd.stderr.log")
    #expect(spec.environment == [
      "HOME": "/Users/t", "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "LANG": "pl_PL.UTF-8",
      "ANTHROPIC_BASE_URL": "http://proxy", "CLAUDE_CODE_USE_BEDROCK": "1", "AWS_PROFILE": "p",
      "HTTPS_PROXY": "http://p:3128", "no_proxy": "localhost", "CLAUDE_CONFIG_DIR": "/Users/t/.claude-alt",
      "USER": "t", "TMPDIR": "/var/folders/t/T/", "SHELL": "/bin/zsh",  // K0-03b; LOGNAME, CLAUDECODE odpadają
      "MC_DOCK_SUPERVISOR": "stdin",
    ])
    // MC_DOCK_* z otoczenia aplikacji nie przekierują demona: domyślny katalog i port.
    #expect(h.sup.paths.port == DOCK_PORT_DEFAULT)
    #expect(h.sup.paths.lock == "/Users/t/.modular-context/dock/dockd.lock")
    #expect(h.state == .starting)
  }

  @Test func extraEnvIzolujeKatalogPortIHome() {
    let h = Harness(extraEnv: ["HOME": "/tmp/mo-x", "MC_DOCK_DIR": "/tmp/mo-x", "MC_DOCK_PORT": "50123",
                               "MC_DOCK_NOTIFY": "0", "MC_DOCK_SYNC_TRIPWIRE": "1"])
    #expect(h.sup.paths.port == 50123)
    #expect(h.sup.paths.dir == "/tmp/mo-x")
    #expect(h.sup.cwd == "/tmp/mo-x")
    #expect(h.sup.launchSpec.outputPath == "/tmp/mo-x/dockd.stderr.log")
    #expect(h.sup.environment["MC_DOCK_NOTIFY"] == "0")
    #expect(h.sup.environment["MC_DOCK_SYNC_TRIPWIRE"] == "1")
    #expect(h.sup.environment["MC_DOCK_SUPERVISOR"] == "stdin")
    // Bez extraEnv aplikacja MC_DOCK_NOTIFY nie ustawia (K0-03a).
    #expect(Harness().sup.environment["MC_DOCK_NOTIFY"] == nil)
    // Zły port w env dziecka = błąd przy tworzeniu nadzorcy (demon i tak by nie wstał).
    #expect(throws: DockPathsError.self) {
      try DaemonSupervisor(location: DaemonLocation(node: NODE, dockd: DOCKD), loginEnv: ["HOME": "/tmp"],
                           extraEnv: ["MC_DOCK_PORT": "80"], launcher: FakeLauncher(), health: FakeHealth(clock: ManualClock()),
                           inspector: FakeInspector(), clock: ManualClock(), timing: .standard, log: { _ in })
    }
  }

  @Test func startSondaCo250msDoZgodnegoZdrowia() {
    let h = Harness()
    h.sup.start()
    h.tick()
    #expect(h.health.calls.count == 1, "pierwsza sonda od razu po spawnie")
    h.tick(249)
    #expect(h.health.calls.count == 1)
    h.tick(1)
    #expect(h.health.calls.count == 2)
    h.tick(250)
    #expect(h.health.calls.count == 3)
    #expect(h.state == .starting)
    h.answerOurs()
    h.tick(250)
    let pid = h.launcher.last.pid
    #expect(h.state == .running(RunningDaemon(pid: pid, instanceId: "9f8e7d6c5b4a3210", startedAt: 1_761_400_000_000,
                                              version: "0.1.0")))
    #expect(h.sup.childPID == pid)
    // W running sonda co 10 s.
    let n = h.health.calls.count
    h.tick(9999)
    #expect(h.health.calls.count == n)
    h.tick(1)
    #expect(h.health.calls.count == n + 1)
    #expect(h.launcher.specs.count == 1)
  }

  @Test func zdrowieInnegoPidNieJestNaszymDemonem() {
    let h = Harness()
    h.health.responder = { ours(4242) }
    h.sup.start()
    h.tick(9000)
    #expect(h.state == .starting)
  }

  @Test func backoff1_2_4_8_16sPotemFault() {
    let h = Harness()
    h.sup.start()
    h.tick()
    var spawns = 1
    for (i, delay) in [1000, 2000, 4000, 8000, 16_000].enumerated() {
      h.launcher.exit(h.launcher.last.pid, .code(1))
      h.tick()
      #expect(h.state == .restarting(attempt: i + 1))
      h.tick(Int64(delay - 1))
      #expect(h.launcher.specs.count == spawns, "przed upływem \(delay) ms bez nowego procesu")
      h.tick(1)
      spawns += 1
      #expect(h.launcher.specs.count == spawns)
      #expect(h.state == .starting)
    }
    h.launcher.exit(h.launcher.last.pid, .code(3))
    h.tick()
    #expect(h.state == .fault(.crashLoop(lastExit: .code(3))))
    h.tick(3_600_000)
    #expect(h.launcher.specs.count == 6, "po fault bez restartów")
  }

  @Test func restartyRzadszeNizCo10MinutNieDajaFault() {
    let h = Harness()
    h.startRunning()
    for _ in 0..<8 {
      h.tick(11 * 60_000)
      #expect(isRunning(h.state))
      h.launcher.exit(h.launcher.last.pid, .signal(SIGSEGV))
      h.tick()
      #expect(h.state == .restarting(attempt: 1))
      h.tick(1000)
      h.tick()
      #expect(isRunning(h.state))
    }
  }

  @Test func wyjscieSygnalemWRunningToRestart() {
    let h = Harness()
    h.startRunning()
    h.launcher.exit(h.launcher.last.pid, .signal(SIGKILL))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
    #expect(h.launcher.procs[0].stdinClosed, "po wyjściu koniec zapisu rury zamknięty")
    #expect(h.sup.childPID == nil)
  }

  @Test func exit0IZywyObcyLockToForeignZLaunchAgentem() {
    let h = Harness()
    h.inspector.holder = HolderInspection(
      lock: DaemonLockInfo(pid: 4321, startedAt: 1, instanceId: "x", port: 47823, version: "0.0.9"), alive: true,
      args: "/opt/homebrew/bin/node /Users/t/.modular-context/dock/daemon/dockd.cjs run", legacyAgent: true)
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick()
    #expect(h.inspector.holderCalls == 1)
    #expect(h.state == .foreign(DaemonHolder(pid: 4321, version: "0.0.9", port: 47823, source: .legacyLaunchAgent)))
    h.tick(3_600_000)
    #expect(h.launcher.specs.count == 1, "obcy demon: bez restartu")
    #expect(h.inspector.signals.isEmpty, "obcego demona nikt nie zabija")
  }

  @Test func exit0IZywyObcyBezPlistuToForeignOther() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321, port: 47823, version: "0.1.0"), alive: true,
                                          args: nil, legacyAgent: false)
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick()
    #expect(h.state == .foreign(DaemonHolder(pid: 4321, version: "0.1.0", port: 47823, source: .other)))
  }

  @Test func sierotaZArgvNaszegoBundlaZabitaIJedenStart() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321), alive: true, args: "\(NODE) \(DOCKD) run",
                                          legacyAgent: false)
    h.inspector.alive = [4321]
    h.inspector.diesOn[4321] = [SIGTERM]
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick()
    #expect(h.inspector.signals == [[4321, SIGTERM]])
    #expect(h.state == .starting, "sierota nie jest pokazywana jako obcy demon")
    #expect(h.launcher.specs.count == 1)
    h.tick(200)
    #expect(h.launcher.specs.count == 2, "po zniknięciu sieroty jedno automatyczne uruchomienie")
    h.answerOurs()
    h.tick(250)
    #expect(isRunning(h.state))
    h.tick(10_000)
    #expect(h.inspector.signals == [[4321, SIGTERM]])
  }

  @Test func sierotaOpornaDostajeSIGKILLPo3s() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321), alive: true, args: "\(NODE) \(DOCKD) run",
                                          legacyAgent: false)
    h.inspector.alive = [4321]
    h.inspector.diesOn[4321] = [SIGKILL]
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick(2999)
    #expect(h.inspector.signals == [[4321, SIGTERM]])
    #expect(h.launcher.specs.count == 1)
    h.tick(1)
    #expect(h.inspector.signals == [[4321, SIGTERM], [4321, SIGKILL]])
    h.tick(200)
    #expect(h.launcher.specs.count == 2)
    #expect(h.state == .starting)
  }

  @Test func sierotaNiezniszczalnaToFault() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321), alive: true, args: "\(NODE) \(DOCKD) run",
                                          legacyAgent: false)
    h.inspector.alive = [4321]
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick(4000)
    #expect(h.state == .fault(.orphanSurvived(pid: 4321)))
    h.tick(60_000)
    #expect(h.launcher.specs.count == 1)
  }

  @Test func sierotaDrugiRazToFaultBezTrzeciegoStartu() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321), alive: true, args: "\(NODE) \(DOCKD) run",
                                          legacyAgent: false)
    h.inspector.alive = [4321]
    h.inspector.diesOn[4321] = [SIGTERM]
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick(200)
    #expect(h.launcher.specs.count == 2)
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 5555), alive: true, args: "\(NODE) \(DOCKD) run",
                                          legacyAgent: false)
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick(60_000)
    #expect(h.state == .fault(.orphanSurvived(pid: 5555)))
    #expect(h.launcher.specs.count == 2)
    #expect(h.inspector.signals == [[4321, SIGTERM]])
  }

  @Test func exit0BezZywegoPosiadaczaToRestart() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321), alive: false, args: nil, legacyAgent: true)
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
  }

  @Test func embeddedNaPorcieToPortConflictPotemRunning() {
    let h = Harness()
    h.health.responder = { embedded }
    h.inspector.listenerResult = PortListener(pid: 777, command: "Obsidian")
    h.sup.start()
    h.tick(9999)
    #expect(h.state == .starting, "przed 10 s nadal starting")
    h.tick(1)
    #expect(h.state == .portConflict(PortHolder(port: 47823, mode: "embedded", pid: 777, command: "Obsidian")))
    #expect(h.inspector.listenerCalls == 1)
    // Sonda co 2 s.
    let n = h.health.calls.count
    h.tick(2000)
    #expect(h.health.calls.count == n + 1)
    h.tick(2000)
    #expect(h.health.calls.count == n + 2)
    // Port zwolniony, nasz demon się zbindował.
    h.answerOurs()
    h.tick(2000)
    #expect(isRunning(h.state))
    #expect(h.launcher.specs.count == 1, "to samo dziecko, bez restartu")
    #expect(h.launcher.last.signals.isEmpty)
  }

  @Test func dziesiecSekundCiszyIObcySluchaczToPortConflict() {
    let h = Harness()
    h.health.responder = { nil }
    h.inspector.listenerResult = PortListener(pid: 555, command: "python3")
    h.sup.start()
    h.tick(10_000)
    h.tick()
    #expect(h.state == .portConflict(PortHolder(port: 47823, mode: nil, pid: 555, command: "python3")))
  }

  @Test func dziesiecSekundCiszyINiktNieSluchaToUnhealthyIRestart() {
    let h = Harness()
    h.health.responder = { nil }
    h.inspector.listenerResult = nil
    h.sup.start()
    h.tick(10_000)
    h.tick()
    #expect(h.state == .unhealthy)
    let first = h.launcher.procs[0]
    #expect(first.signals == [SIGTERM])
    h.tick(6000)
    #expect(first.signals == [SIGTERM, SIGKILL])
    h.launcher.exit(first.pid, .signal(SIGKILL))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
  }

  @Test func trzyNieudaneSondyWRunningToUnhealthy() {
    let h = Harness()
    h.startRunning()
    let child = h.launcher.last
    h.health.responder = { .failed(.unreachable) }
    h.tick(10_000)
    h.tick(10_000)
    #expect(isRunning(h.state), "dwie porażki to jeszcze running")
    h.answerOurs()
    h.tick(10_000)
    h.health.responder = { .failed(.badStatus) }
    h.tick(10_000)
    h.tick(10_000)
    #expect(isRunning(h.state), "udana sonda zeruje licznik")
    h.tick(10_000)
    #expect(h.state == .unhealthy)
    #expect(child.signals == [SIGTERM])
    h.launcher.exit(child.pid, .code(0))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
    h.answerOurs()
    h.tick(1000)
    h.tick()
    #expect(isRunning(h.state))
  }

  @Test func stopSIGTERMPotemSIGKILLPo6s() {
    let h = Harness()
    h.startRunning()
    let child = h.launcher.last
    var done = 0
    h.sup.stop { done += 1 }
    h.tick()
    #expect(h.state == .stopping)
    #expect(child.signals == [SIGTERM])
    h.tick(5999)
    #expect(child.signals == [SIGTERM])
    h.tick(1)
    #expect(child.signals == [SIGTERM, SIGKILL])
    #expect(done == 0)
    h.launcher.exit(child.pid, .signal(SIGKILL))
    h.tick()
    #expect(h.state == .stopped)
    #expect(done == 1)
    h.tick(3_600_000)
    #expect(h.launcher.specs.count == 1, "po stop bez restartu")
  }

  // K0-03c: completion `stop` widzi `state == .stopped`, a `onStateChange(.stopped)` przyszło przed nim — na każdej
  // ścieżce (stop z dzieckiem po wyjściu, stop bez dziecka z `restarting`, stop ze `stopped`, kilku oczekujących).
  @Test func stopPublikujeStoppedPrzedCompletion() {
    let h = Harness()
    var order: [String] = []
    h.sup.onStateChange = { s in order.append("stan \(s.logDescription)") }
    var seenInCompletion: [SupervisorState] = []
    func waiter(_ name: String) -> () -> Void {
      { [unowned h] in
        seenInCompletion.append(h.sup.state)
        order.append(name)
      }
    }
    // 1. Z dzieckiem: stopping → (wyjście) → stopped, dwóch oczekujących.
    h.startRunning()
    let child = h.launcher.last
    h.sup.stop(completion: waiter("completion A"))
    h.sup.stop(completion: waiter("completion B"))
    h.tick()
    #expect(h.state == .stopping)
    #expect(seenInCompletion.isEmpty, "completion dopiero po wyjściu dziecka")
    h.launcher.exit(child.pid, .code(0))
    h.tick()
    #expect(seenInCompletion == [.stopped, .stopped])
    #expect(Array(order.suffix(3)) == ["stan stopped", "completion A", "completion B"])
    // 2. Bez dziecka (zaplanowany restart): restarting → stopped w jednym zdarzeniu.
    order = []
    seenInCompletion = []
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(1))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
    h.sup.stop(completion: waiter("completion C"))
    h.tick()
    #expect(seenInCompletion == [.stopped])
    #expect(Array(order.suffix(2)) == ["stan stopped", "completion C"])
    // 3. Ze `stopped`: bez nowej publikacji (stan już opublikowany), completion od razu i widzi `.stopped`.
    order = []
    seenInCompletion = []
    h.sup.stop(completion: waiter("completion D"))
    h.tick()
    #expect(order == ["completion D"])
    #expect(seenInCompletion == [.stopped])
    // 4. SIGKILL po 6 s: to samo po wyjściu sygnałem.
    order = []
    seenInCompletion = []
    h.startRunning()
    let stubborn = h.launcher.last
    h.sup.stop(completion: waiter("completion E"))
    h.tick(6000)
    #expect(stubborn.signals == [SIGTERM, SIGKILL])
    #expect(seenInCompletion.isEmpty)
    h.launcher.exit(stubborn.pid, .signal(SIGKILL))
    h.tick()
    #expect(seenInCompletion == [.stopped])
    #expect(Array(order.suffix(2)) == ["stan stopped", "completion E"])
  }

  @Test func stopZaszybkimWyjsciemBezSIGKILL() {
    let h = Harness()
    h.startRunning()
    let child = h.launcher.last
    h.sup.stop()
    h.tick(100)
    h.launcher.exit(child.pid, .code(0))
    h.tick(10_000)
    #expect(h.state == .stopped)
    #expect(child.signals == [SIGTERM])
  }

  @Test func stopBezDzieckaIzeStopped() {
    let h = Harness()
    var done = 0
    h.sup.stop { done += 1 }
    h.tick()
    #expect(done == 1, "stop ze stopped kończy się od razu")
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(1))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
    h.sup.stop { done += 1 }
    h.tick()
    #expect(h.state == .stopped)
    #expect(done == 2)
    h.tick(60_000)
    #expect(h.launcher.specs.count == 1, "zaplanowany restart odwołany")
    // Ponowny start po stop.
    h.answerOurs()
    h.sup.start()
    h.tick()
    #expect(isRunning(h.state))
  }

  @Test func retryZFaultZerujeLicznik() {
    let h = Harness()
    h.sup.start()
    h.tick()
    for _ in 0..<6 {
      h.launcher.exit(h.launcher.last.pid, .code(1))
      h.tick(20_000)
    }
    #expect(h.state == .fault(.crashLoop(lastExit: .code(1))))
    h.sup.retry()
    h.tick()
    #expect(h.state == .starting)
    #expect(h.launcher.specs.count == 7)
    h.launcher.exit(h.launcher.last.pid, .code(1))
    h.tick()
    #expect(h.state == .restarting(attempt: 1), "licznik restartów wyzerowany")
  }

  @Test func retryZPortConflictRestartujeDziecko() {
    let h = Harness()
    h.health.responder = { embedded }
    h.sup.start()
    h.tick(10_000)
    h.tick()
    guard case .portConflict = h.state else { Issue.record("oczekiwany portConflict, jest \(h.state)"); return }
    let old = h.launcher.last
    h.sup.retry()
    h.tick()
    #expect(old.signals == [SIGTERM])
    #expect(h.state == .starting)
    #expect(h.launcher.specs.count == 1, "nowy proces dopiero po wyjściu starego")
    h.answerOurs()
    h.launcher.exit(old.pid, .code(0))
    h.tick()
    #expect(h.launcher.specs.count == 2)
    #expect(h.inspector.holderCalls == 0, "wyjście po retry nie jest „lock busy”")
    h.tick()
    #expect(isRunning(h.state))
  }

  @Test func retryZForeignIIgnorowaneGdzieIndziej() {
    let h = Harness()
    h.inspector.holder = HolderInspection(lock: DaemonLockInfo(pid: 4321, port: 47823, version: "0"), alive: true,
                                          args: "node /x/dockd.cjs run", legacyAgent: false)
    h.sup.start()
    h.tick()
    h.launcher.exit(h.launcher.last.pid, .code(0))
    h.tick()
    guard case .foreign = h.state else { Issue.record("oczekiwany foreign, jest \(h.state)"); return }
    h.answerOurs()
    h.sup.retry()
    h.tick()
    #expect(h.launcher.specs.count == 2)
    #expect(isRunning(h.state))
    h.sup.retry()
    h.sup.start()
    h.tick(1000)
    #expect(h.launcher.specs.count == 2, "retry i start w running nic nie robią")
  }

  @Test func bladUruchomieniaToFaultBezPetli() {
    let h = Harness()
    h.launcher.failWith = NSError(domain: NSCocoaErrorDomain, code: 4)
    h.sup.start()
    h.tick(60_000)
    #expect(h.state == .fault(.launchFailed("NSCocoaErrorDomain#4")))
    #expect(h.health.calls.isEmpty)
  }

  @Test func spoznioneZdarzeniaSaPomijane() {
    let h = Harness()
    h.health.responder = { nil }  // sonda wisi do limitu 1 s
    h.sup.start()
    h.tick(500)
    let first = h.launcher.last
    h.launcher.exit(first.pid, .code(1))
    h.tick()
    #expect(h.state == .restarting(attempt: 1))
    h.tick(500)  // spóźniony limit czasu starej sondy
    #expect(h.state == .restarting(attempt: 1))
    h.tick(500)
    #expect(h.launcher.specs.count == 2)
    h.launcher.exit(first.pid, .code(1))  // drugie wyjście starego pid (atrapa: brak efektu)
    h.tick()
    #expect(h.state == .starting)
  }

  @Test func stanyIdaDoOnStateChangeILoguBezSciezek() {
    var lines: [String] = []
    let clock = ManualClock()
    let launcher = FakeLauncher()
    let health = FakeHealth(clock: clock)
    let sup = try! DaemonSupervisor(location: DaemonLocation(node: NODE, dockd: DOCKD), loginEnv: ["HOME": "/Users/t"],
                                    extraEnv: [:], launcher: launcher, health: health, inspector: FakeInspector(),
                                    clock: clock, timing: .standard, log: { lines.append($0) })
    var seen: [SupervisorState] = []
    sup.onStateChange = { seen.append($0) }
    health.responder = { ours(launcher.last.pid) }
    sup.start()
    clock.advance()
    sup.stop()
    clock.advance()
    launcher.exit(launcher.last.pid, .code(0))
    clock.advance()
    #expect(seen.count == 4)
    #expect(seen.first == .starting)
    #expect(seen.last == .stopped)
    #expect(lines.count == 4)
    #expect(lines.allSatisfy { !$0.contains("/Applications") && !$0.contains("/Users") })
    #expect(lines[1] == "daemon.state running pid=\(launcher.last.pid)")
  }

  // K0-03c: nazwy stanów i faultów automatu (przypadki enumu i zapis w logu) — kontrakt dla Stanu (WP2-16) i logu.
  @Test func nazwyStanowIFaultowWgK0_03c() {
    let running = RunningDaemon(pid: 4321, instanceId: "i", startedAt: 0)
    let cases: [(SupervisorState, String)] = [
      (.stopped, "stopped"),
      (.starting, "starting"),
      (.running(running), "running pid=4321"),
      (.unhealthy, "unhealthy"),
      (.restarting(attempt: 2), "restarting attempt=2"),
      (.fault(.crashLoop(lastExit: .code(1))), "fault crash-loop (kod 1)"),
      (.fault(.launchFailed("NSCocoaErrorDomain#4")), "fault launch-failed NSCocoaErrorDomain#4"),
      (.fault(.orphanSurvived(pid: 77)), "fault orphan-survived pid=77"),
      (.foreign(DaemonHolder(pid: 9, version: "0.1.0", port: 47823, source: .legacyLaunchAgent)),
       "foreign pid=9 port=47823 source=legacyLaunchAgent"),
      (.portConflict(PortHolder(port: 47823, mode: "embedded", pid: 663, command: "Obsidian")),
       "portConflict port=47823 mode=embedded pid=663"),
      (.stopping, "stopping"),
    ]
    for (state, line) in cases { #expect(state.logDescription == line) }
    // Wyczerpujące: nowy przypadek stanu bez wpisu tutaj nie skompiluje się (switch bez default).
    func name(_ s: SupervisorState) -> String {
      switch s {
      case .stopped: return "stopped"
      case .starting: return "starting"
      case .running: return "running"
      case .unhealthy: return "unhealthy"
      case .restarting: return "restarting"
      case .fault(.crashLoop): return "fault.crashLoop"
      case .fault(.launchFailed): return "fault.launchFailed"
      case .fault(.orphanSurvived): return "fault.orphanSurvived"
      case .foreign: return "foreign"
      case .portConflict: return "portConflict"
      case .stopping: return "stopping"
      }
    }
    #expect(cases.map { name($0.0) } == ["stopped", "starting", "running", "unhealthy", "restarting", "fault.crashLoop",
                                         "fault.launchFailed", "fault.orphanSurvived", "foreign", "portConflict",
                                         "stopping"])
  }

  @Test func argvWlasnegoDemona() {
    let own = "\(NODE) \(DOCKD) run"
    #expect(SupervisorPolicy.isOwnDaemon(args: own, dockd: DOCKD))
    #expect(SupervisorPolicy.isOwnDaemon(args: "\(DOCKD) run", dockd: DOCKD))
    #expect(SupervisorPolicy.isOwnDaemon(args: "\(NODE) \(DOCKD) run --x", dockd: DOCKD))
    // Inny dockd (LaunchAgent wtyczki), inne polecenie, inny katalog z naszą ścieżką jako końcówką.
    #expect(!SupervisorPolicy.isOwnDaemon(args: "/opt/homebrew/bin/node /Users/t/.modular-context/dock/daemon/dockd.cjs run",
                                          dockd: DOCKD))
    #expect(!SupervisorPolicy.isOwnDaemon(args: "\(NODE) \(DOCKD) status", dockd: DOCKD))
    #expect(!SupervisorPolicy.isOwnDaemon(args: "\(NODE) \(DOCKD) runner", dockd: DOCKD))
    #expect(!SupervisorPolicy.isOwnDaemon(args: "tail -f \(DOCKD) run.log", dockd: DOCKD))
    #expect(!SupervisorPolicy.isOwnDaemon(args: "node /Volumes/x\(DOCKD) run", dockd: DOCKD))
    #expect(!SupervisorPolicy.isOwnDaemon(args: own, dockd: ""))
  }

  @Test func czasyZgodneZD3() {
    let t = SupervisorTiming.standard
    #expect(t.startProbeMs == 250 && t.probeTimeoutMs == 1000 && t.startDeadlineMs == 10_000)
    #expect(t.conflictProbeMs == 2000 && t.runningProbeMs == 10_000 && t.runningFailLimit == 3)
    #expect(t.backoffMs == [1000, 2000, 4000, 8000, 16_000])
    #expect(t.crashWindowMs == 600_000 && t.crashLimit == 5)
    #expect(t.stopKillMs == 6000 && t.orphanKillMs == 3000)
  }

  @Test func polozenieWBundluIDeweloperskie() {
    let b = DaemonLocation.bundle("/Applications/moduleONE.app")
    #expect(b == DaemonLocation(node: NODE, dockd: DOCKD))
    let d = DaemonLocation.development(env: ["MO_NODE": "/opt/homebrew/bin/node", "MO_DOCKD": "../core/packages/daemon/dist/dockd.cjs"],
                                       cwd: "/Users/t/mo/ekranik")
    #expect(d == DaemonLocation(node: "/opt/homebrew/bin/node", dockd: "/Users/t/mo/core/packages/daemon/dist/dockd.cjs"))
    #expect(DaemonLocation.development(env: ["MO_NODE": "/x"]) == nil)
  }
}
