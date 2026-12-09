// DaemonProcessTests (D3 v2 §4.2, §14.3; K0-03, K0-03b, K0-03c, K0-37, K0-37a): nadzorca na prawdziwych procesach —
// ale z atrapą demona (`/bin/sh` + skrypt udający `dockd.cjs run`: zapisuje env, cwd i pid, trzyma stdin do EOF,
// sprząta lock przy SIGTERM), nigdy z prawdziwym `node`/`dockd`. Do tego klient HTTP na serwerze w procesie testu,
// parsery locka, `lsof`, `/api/health`, `busySnapshot` i `BoundedProcess`. Wszystko w katalogu tymczasowym testu;
// port ≠ 47823.
// T-INT-1 z prawdziwym demonem jest tu też, ale tylko przy `MO_IT=1` + `MO_DOCKD` + `MO_NODE` (domyślnie pominięty).
import Foundation
import Testing
@testable import MOCore

extension Tag {
  @Tag static var integration: Self
}

// MARK: - pomocnicze

/// Czeka (aktywnie, co 10 ms) aż warunek będzie prawdziwy; zwraca czas w ms albo nil po limicie.
@discardableResult
func waitUntil(_ timeoutMs: Int, _ cond: () -> Bool) -> Int? {
  let t0 = Date()
  while true {
    if cond() { return Int(Date().timeIntervalSince(t0) * 1000) }
    if Date().timeIntervalSince(t0) * 1000 > Double(timeoutMs) { return nil }
    usleep(10_000)
  }
}

func pidAlive(_ pid: Int32) -> Bool { pid > 1 && (kill(pid, 0) == 0 || errno == EPERM) }

/// Wolny port TCP na 127.0.0.1 (jak `net.createServer().listen(0)`, K0-37a).
func freePort() throws -> Int {
  let fd = socket(AF_INET, SOCK_STREAM, 0)
  guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  defer { close(fd) }
  var addr = sockaddr_in()
  addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = 0
  addr.sin_addr.s_addr = inet_addr("127.0.0.1")
  var len = socklen_t(MemoryLayout<sockaddr_in>.size)
  let ok = withUnsafeMutablePointer(to: &addr) { p in
    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
  }
  guard ok else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  return Int(UInt16(bigEndian: addr.sin_port))
}

/// Minimalny serwer HTTP/1.1 w procesie testu (jedno żądanie na połączenie, `Connection: close`).
final class TinyHTTPServer: @unchecked Sendable {
  struct Reply {
    var status = 200
    var body = "{}"
    /// Nie odpowiadaj (test limitu czasu).
    var hang = false
  }

  let port: Int
  private let fd: Int32
  private let lock = NSLock()
  private var _heads: [String] = []
  private var stopped = false
  private let handler: (String) -> Reply

  init(handler: @escaping (String) -> Reply) throws {
    let s = socket(AF_INET, SOCK_STREAM, 0)
    guard s >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    var yes: Int32 = 1
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &addr) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(s, $0, len) == 0 && listen(s, 16) == 0 && getsockname(s, $0, &len) == 0
      }
    }
    guard ok else { close(s); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    self.handler = handler
    self.fd = s
    self.port = Int(UInt16(bigEndian: addr.sin_port))
    Thread { [self] in loop() }.start()
  }

  var heads: [String] { lock.lock(); defer { lock.unlock() }; return _heads }

  func stop() { lock.lock(); stopped = true; lock.unlock() }

  private func loop() {
    while true {
      lock.lock(); let s = stopped; lock.unlock()
      if s { close(fd); return }
      var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      guard poll(&p, 1, 50) > 0 else { continue }
      let c = accept(fd, nil, nil)
      if c >= 0 { DispatchQueue.global().async { self.serve(c) } }
    }
  }

  private func serve(_ c: Int32) {
    var nosig: Int32 = 1
    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
    var buf = [UInt8](repeating: 0, count: 65536)
    var data = Data()
    while data.range(of: Data("\r\n\r\n".utf8)) == nil {
      let n = read(c, &buf, buf.count)
      if n <= 0 { break }
      data.append(contentsOf: buf[0..<n])
    }
    let head = String(decoding: data, as: UTF8.self)
    lock.lock(); _heads.append(head); lock.unlock()
    let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
    let r = handler(path)
    if r.hang { Thread.sleep(forTimeInterval: 2); close(c); return }
    let body = Data(r.body.utf8)
    var out = Data("HTTP/1.1 \(r.status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
    out.append(body)
    _ = out.withUnsafeBytes { write(c, $0.baseAddress, out.count) }
    close(c)
  }
}

func health(_ client: HealthClient, port: Int, timeoutMs: Int) -> HealthResult? {
  let sem = DispatchSemaphore(value: 0)
  let lock = NSLock()
  var out: HealthResult?
  client.health(port: port, timeoutMs: timeoutMs) { r in lock.lock(); out = r; lock.unlock(); sem.signal() }
  _ = sem.wait(timeout: .now() + .seconds(5))
  lock.lock(); defer { lock.unlock() }
  return out
}

/// Zdrowie atrapy: pid z pliku `pid.txt`, który atrapa zapisuje jak demon `daemon.pid` w `/api/health`.
final class PidFileHealth: HealthClient {
  let file: String
  init(file: String) { self.file = file }
  func health(port: Int, timeoutMs: Int, completion: @escaping (HealthResult) -> Void) {
    let file = self.file
    DispatchQueue.global().async {
      if let s = try? String(contentsOfFile: file, encoding: .utf8), let pid = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
        completion(ours(pid))
      } else {
        completion(.failed(.unreachable))
      }
    }
  }
}

/// Atrapa `dockd.cjs run` dla `/bin/sh` (katalog roboczy atrapy = `$HOME` z extraEnv).
func atrapaDockd(ignoreTerm: Bool) -> String {
  let trap = ignoreTerm
    ? "trap '' TERM"
    : #"trap 'rm -f "$D/dockd.lock" "$D/pid.txt"; kill $C 2>/dev/null; echo term >> "$D/runs.txt"; exit 0' TERM"#
  return #"""
    D="$HOME"
    if [ -f "$D/dockd.lock" ]; then
      P=$(sed -n 's/.*"pid":\([0-9]*\).*/\1/p' "$D/dockd.lock")
      if [ -n "$P" ] && kill -0 "$P" 2>/dev/null; then echo busy >> "$D/runs.txt"; exit 0; fi
    fi
    printf '{"pid":%s,"startedAt":0,"instanceId":"atrapa","port":0,"version":"atrapa"}' $$ > "$D/dockd.lock"
    /usr/bin/env > "$D/env-$$.txt"
    pwd -P > "$D/cwd-$$.txt"
    echo "atrapa stderr $$" >&2
    echo start >> "$D/runs.txt"

    """# + trap + #"""

    cat <&0 >/dev/null &
    C=$!
    echo $$ > "$D/pid.txt"
    wait $C
    rm -f "$D/dockd.lock" "$D/pid.txt"
    echo eof >> "$D/runs.txt"
    exit 0
    """#
}

/// Szybkie czasy dla prawdziwych procesów (automat z czasami D3 sprawdza SupervisorPolicyTests).
func fastTiming() -> SupervisorTiming {
  var t = SupervisorTiming()
  t.backoffMs = [100, 200, 400, 800, 1600]
  t.stopKillMs = 500
  t.orphanPollMs = 50
  t.orphanKillMs = 1000
  t.startProbeMs = 50
  return t
}

/// Wynik `AtrapaRig.stopAndWait`: co completion `stop` widziało w chwili wywołania (K0-03c).
struct StopObservation: Equatable {
  /// `sup.state` odczytany wewnątrz completion.
  var stateInCompletion: SupervisorState
  /// Ostatni stan przekazany do `onStateChange` przed completion.
  var lastPublished: SupervisorState?
}

final class AtrapaRig {
  let dir: URL
  let port: Int
  let dockd: String
  let sup: DaemonSupervisor
  let logs = LogBox()
  private let logLock = NSLock()
  private let stateLock = NSLock()
  private var _published: [SupervisorState] = []

  init(ignoreTerm: Bool = false, loginEnv: [String: String]? = nil) throws {
    dir = try makeTempDir("nadzorca")
    port = try freePort()
    dockd = dir.appendingPathComponent("dockd.cjs").path
    try atrapaDockd(ignoreTerm: ignoreTerm).write(toFile: dockd, atomically: true, encoding: .utf8)
    let box = logs
    let l = logLock
    sup = try DaemonSupervisor(
      location: DaemonLocation(node: "/bin/sh", dockd: dockd),
      loginEnv: loginEnv ?? ["HOME": "/Users/nieuzywany", "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8"],
      extraEnv: ["HOME": dir.path, "MC_DOCK_DIR": dir.path, "MC_DOCK_PORT": String(port), "MC_DOCK_NOTIFY": "0",
                 "MC_DOCK_SYNC_TRIPWIRE": "1"],
      launcher: FoundationProcessLauncher(), health: PidFileHealth(file: dir.appendingPathComponent("pid.txt").path),
      inspector: SystemProcessInspector(), clock: DispatchSupervisorClock(label: "test.nadzorca"), timing: fastTiming(),
      log: { line in l.lock(); box.lines.append(line); l.unlock() })
    sup.onStateChange = { [weak self] s in
      guard let self else { return }
      stateLock.lock(); _published.append(s); stateLock.unlock()
    }
  }

  /// Stany przekazane do `onStateChange` (kolejka nadzorcy), w kolejności.
  var published: [SupervisorState] { stateLock.lock(); defer { stateLock.unlock() }; return _published }

  func runs() -> [String] {
    ((try? String(contentsOf: dir.appendingPathComponent("runs.txt"), encoding: .utf8)) ?? "")
      .split(separator: "\n").map(String.init)
  }

  func waitRunning(_ ms: Int = 5000) -> Int32? {
    guard waitUntil(ms, { if case .running = sup.state { return true }; return false }) != nil else { return nil }
    return sup.childPID
  }

  /// `stop` i czekanie na completion (≤ `timeoutS`); nil = completion nie przyszło. Stan czytany WEWNĄTRZ completion,
  /// więc wynik nie zależy od tego, kiedy wątek testu się obudzi (K0-03c: `.stopped` opublikowany przed completion).
  @discardableResult
  func stopAndWait(timeoutS: Int = 5) -> StopObservation? {
    let sem = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var seen: StopObservation?
    sup.stop { [self] in
      let o = StopObservation(stateInCompletion: sup.state, lastPublished: published.last)
      lock.lock(); seen = o; lock.unlock()
      sem.signal()
    }
    guard sem.wait(timeout: .now() + .seconds(timeoutS)) == .success else { return nil }
    lock.lock(); defer { lock.unlock() }
    return seen
  }

  func cleanup() {
    stopAndWait()
    try? FileManager.default.removeItem(at: dir)
  }
}

// MARK: - nadzorca na atrapie procesu

@Suite(.serialized) struct DaemonProcessTests {
  @Test func atrapaDostajeArgvEnvCwdIKonczySiePoEOFRury() throws {
    let rig = try AtrapaRig(loginEnv: ["HOME": "/Users/nieuzywany", "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8",
                                       "NODE_OPTIONS": "--inspect", "DYLD_INSERT_LIBRARIES": "/x", "CLAUDECODE": "1",
                                       "CLAUDE_CODE_ENTRYPOINT": "cli", "USER": "atrapa", "SHELL": "/bin/zsh",
                                       "TMPDIR": "/var/folders/atrapa/T/", "LOGNAME": "atrapa"])
    defer { rig.cleanup() }
    #expect(rig.port != DOCK_PORT_DEFAULT)
    rig.sup.start()
    let pid = try #require(rig.waitRunning())
    // env: dokładnie lista dozwolona + MC_DOCK_SUPERVISOR + extraEnv (poza zmiennymi, które dokłada sama powłoka).
    let envText = try String(contentsOf: rig.dir.appendingPathComponent("env-\(pid).txt"), encoding: .utf8)
    var env: [String: String] = [:]
    for line in envText.split(separator: "\n") {
      if let eq = line.firstIndex(of: "=") { env[String(line[..<eq])] = String(line[line.index(after: eq)...]) }
    }
    for k in ["PWD", "SHLVL", "_", "OLDPWD"] { env[k] = nil }
    #expect(env == ["HOME": rig.dir.path, "PATH": "/usr/bin:/bin", "LANG": "pl_PL.UTF-8", "MC_DOCK_SUPERVISOR": "stdin",
                    "MC_DOCK_DIR": rig.dir.path, "MC_DOCK_PORT": String(rig.port), "MC_DOCK_NOTIFY": "0",
                    "MC_DOCK_SYNC_TRIPWIRE": "1",
                    // K0-03b: USER TMPDIR SHELL przechodzą; LOGNAME, CLAUDECODE, CLAUDE_CODE_ENTRYPOINT nie.
                    "USER": "atrapa", "SHELL": "/bin/zsh", "TMPDIR": "/var/folders/atrapa/T/"])
    // cwd = HOME.
    let cwd = try String(contentsOf: rig.dir.appendingPathComponent("cwd-\(pid).txt"), encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(cwd == String(cString: realpath(rig.dir.path, nil)))
    // argv jak pod launchd: `<node> <dockd.cjs> run`.
    #expect(SystemProcessInspector.args(pid) == "/bin/sh \(rig.dockd) run")
    // stderr dziecka do dockd.stderr.log (MC_DOCK_DIR → logi w <dir>).
    let errLog = try String(contentsOfFile: rig.sup.paths.daemonStderrLog, encoding: .utf8)
    #expect(errLog.contains("atrapa stderr \(pid)"))
    // Zamknięcie końca zapisu rury (awaria aplikacji) → EOF dochodzi i atrapa kończy się sama (`eof` w runs.txt).
    // „≤ 1 s” to kontrakt demona (K0-03; core i T-INT-1), nie atrapy `/bin/sh` — tu bez progu czasu, limit 10 s
    // tylko kończy czekanie (K0-40c).
    rig.sup.closeChildStdinForTesting()
    let ms = waitUntil(10_000) { !pidAlive(pid) }
    #expect(ms != nil, "atrapa nie skończyła się po EOF rury")
    #expect(Array(rig.runs().prefix(2)) == ["start", "eof"])
    // Nadzorca traktuje to jak awarię i uruchamia nowe dziecko.
    let again = waitUntil(5000) { if case let .running(d) = rig.sup.state { return d.pid != pid }; return false }
    #expect(again != nil, "stan: \(rig.sup.state)")
  }

  // K0-03c: completion `stop` przychodzi po publikacji `.stopped` — stan czytany w completion i ostatni stan z
  // `onStateChange` to `.stopped` w każdym przebiegu (przed poprawką: `.stopping` w ~1/4 przebiegów).
  // Bez progu czasu (K0-40c): SIGTERM potwierdza pułapka atrapy (`term` w runs.txt, lock posprzątany), brak czekania
  // na atrapę (trzyma rurę bez końca) — completion w limicie `stopAndWait`.
  @Test func stopSIGTERMNaAtrapie() throws {
    let rig = try AtrapaRig()
    defer { rig.cleanup() }
    rig.sup.start()
    let pid = try #require(rig.waitRunning())
    let seen = try #require(rig.stopAndWait(), "completion stop nie przyszło w 5 s")
    #expect(seen == StopObservation(stateInCompletion: .stopped, lastPublished: .stopped))
    #expect(rig.sup.state == .stopped)
    #expect(Array(rig.published.suffix(2)) == [.stopping, .stopped])
    #expect(!pidAlive(pid))
    #expect(rig.runs() == ["start", "term"])
    #expect(!FileManager.default.fileExists(atPath: rig.sup.paths.lock), "atrapa posprzątała lock po SIGTERM")
  }

  // Atrapa ignoruje SIGTERM i trzyma rurę bez końca, więc completion = SIGKILL doszedł. Dolna granica to zachowanie
  // (SIGKILL dopiero po `stopKillMs` = 500 ms; obciążenie może ją tylko oddalić), górna tylko odróżnia „bez czekania
  // na atrapę” (< 20 s), nie mierzy czasu (K0-40c; przedtem < 3 s przy nominalnych ~0,6 s).
  @Test func stopSIGKILLGdyAtrapaIgnorujeSIGTERM() throws {
    let rig = try AtrapaRig(ignoreTerm: true)
    defer { rig.cleanup() }
    rig.sup.start()
    let pid = try #require(rig.waitRunning())
    let t0 = Date()
    let seen = try #require(rig.stopAndWait(timeoutS: 20), "completion stop nie przyszło w 20 s")
    let s = Date().timeIntervalSince(t0)
    #expect(seen == StopObservation(stateInCompletion: .stopped, lastPublished: .stopped))
    #expect(rig.sup.state == .stopped)
    #expect(Array(rig.published.suffix(2)) == [.stopping, .stopped])
    #expect(!pidAlive(pid))
    #expect(s >= 0.45 && s < 20, "SIGKILL po stopKillMs (\(s) s)")
    #expect(!rig.runs().contains("term"))
  }

  @Test func osieroconyWlasnyDemonZabityIJedenStart() throws {
    let rig = try AtrapaRig()
    defer { rig.cleanup() }
    // Sierota: ten sam `dockd.cjs run`, uruchomiony poza nadzorcą (rura stdin trzymana przez test).
    let orphan = Process()
    orphan.executableURL = URL(fileURLWithPath: "/bin/sh")
    orphan.arguments = [rig.dockd, "run"]
    orphan.environment = ["HOME": rig.dir.path, "PATH": "/usr/bin:/bin"]
    orphan.currentDirectoryURL = rig.dir
    let hold = Pipe()
    orphan.standardInput = hold
    orphan.standardOutput = FileHandle.nullDevice
    orphan.standardError = FileHandle.nullDevice
    try orphan.run()
    let opid = orphan.processIdentifier
    defer { if pidAlive(opid) { kill(opid, SIGKILL) }; try? hold.fileHandleForWriting.close() }
    #expect(waitUntil(10_000) { FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("pid.txt").path) } != nil)
    rig.sup.start()
    let pid = try #require(rig.waitRunning(8000))
    #expect(pid != opid)
    #expect(!pidAlive(opid), "sierota zabita")
    #expect(rig.runs() == ["start", "busy", "term", "start"])
    #expect(rig.logs.lines.contains("daemon.orphan pid=\(opid) sygnał \(SIGTERM)"))
    #expect(!rig.logs.lines.contains { $0.contains("foreign") }, "sierota nie jest obcym demonem")
  }

  @Test func obcyDemonZInnymDockdToForeign() throws {
    let rig = try AtrapaRig()
    defer { rig.cleanup() }
    // „Obcy”: ta sama atrapa, ale spod innej ścieżki (jak dockd z ~/.modular-context/dock/daemon/).
    let other = rig.dir.appendingPathComponent("inny-dockd.cjs").path
    try FileManager.default.copyItem(atPath: rig.dockd, toPath: other)
    let foreign = Process()
    foreign.executableURL = URL(fileURLWithPath: "/bin/sh")
    foreign.arguments = [other, "run"]
    foreign.environment = ["HOME": rig.dir.path, "PATH": "/usr/bin:/bin"]
    let hold = Pipe()
    foreign.standardInput = hold
    foreign.standardOutput = FileHandle.nullDevice
    foreign.standardError = FileHandle.nullDevice
    try foreign.run()
    let fpid = foreign.processIdentifier
    defer { if pidAlive(fpid) { kill(fpid, SIGKILL) }; try? hold.fileHandleForWriting.close() }
    #expect(waitUntil(10_000) { FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("pid.txt").path) } != nil)
    rig.sup.start()
    let got = waitUntil(5000) { if case .foreign = rig.sup.state { return true }; return false }
    #expect(got != nil, "stan: \(rig.sup.state)")
    #expect(rig.sup.state == .foreign(DaemonHolder(pid: fpid, version: "atrapa", port: 0, source: .other)))
    #expect(pidAlive(fpid), "obcego demona nadzorca nie rusza")
  }

  // MARK: BoundedProcess

  // K0-40c (wzór z core): asercje sprawdzają zachowanie — wynik po znaczniku, obcięcie do `maxBytes`, dobicie atrapy
  // (pid z pliku; `exec` go zachowuje), brak czekania na atrapę (śpi 30 s → wynik < 20 s) — nie dokładny czas, który
  // pod obciążeniem rósł z ~0,8 s do 2,9 s (próg był < 2,5 s). Limity `timeoutMs` = 10 s: w zielonym przebiegu nic
  // na nie nie czeka, a przekroczenie i tak oblewa `!timedOut`.
  @Test func boundedProcessUntilTruncatedIBlad() throws {
    let dir = try makeTempDir("bounded")
    var wiszace: [Int32] = []
    defer {
      for p in wiszace where pidAlive(p) { kill(p, SIGKILL) }
      try? FileManager.default.removeItem(at: dir)
    }
    func pidAtrapy(_ plik: String) throws -> Int32 {
      let t = try String(contentsOf: dir.appendingPathComponent(plik), encoding: .utf8)
      return try #require(Int32(t.trimmingCharacters(in: .whitespacesAndNewlines)), "pid w \(plik): \(t)")
    }
    /// Atrapa znika (SIGKILL z `BoundedProcess`) w ≤ 10 s; inaczej zostaje do dobicia w `defer`.
    func zniknela(_ pid: Int32) -> Bool {
      if waitUntil(10_000, { !pidAlive(pid) }) != nil { return true }
      wiszace.append(pid)
      return false
    }

    // Znacznik, potem atrapa śpi 30 s: wynik od razu po znaczniku, bez czekania na atrapę, atrapa dobita.
    let s = try writeScript(dir, "znacznik", "echo $$ > \"$1\"\nprintf 'abcKONIECxyz'\nexec /bin/sleep 30\n")
    let t0 = Date()
    let r = BoundedProcess.run(executable: s, arguments: [dir.appendingPathComponent("pid-znacznik").path],
                               environment: ["PATH": "/usr/bin:/bin"], timeoutMs: 10_000, until: Data("KONIEC".utf8))
    let dt = Date().timeIntervalSince(t0)
    #expect(r.matched && !r.timedOut && !r.truncated)
    #expect(String(decoding: r.stdout, as: UTF8.self).hasPrefix("abcKONIEC"))
    #expect(dt < 20, "czekał na atrapę (\(dt) s)")
    let p1 = try pidAtrapy("pid-znacznik")
    #expect(zniknela(p1), "atrapa \(p1) żyje po wyniku `until` (brak SIGKILL)")

    // Za dużo wyjścia (100 KB, potem atrapa śpi 30 s): ucięte dokładnie do maxBytes, `truncated`, atrapa dobita, bez
    // czekania na limit ani na atrapę. Wyjście skończone (nie `yes`), żeby mutacja „bez obcięcia” nie zapchała pamięci.
    let duzo = try writeScript(dir, "duzo", #"""
      echo $$ > "$1"
      i=0
      while [ $i -lt 1000 ]; do printf '%099d\n' 0; i=$((i + 1)); done
      exec /bin/sleep 30

      """#)
    let t1 = Date()
    let y = BoundedProcess.run(executable: duzo, arguments: [dir.appendingPathComponent("pid-duzo").path],
                               environment: ["PATH": "/usr/bin:/bin"], timeoutMs: 10_000, maxBytes: 1000)
    let dt1 = Date().timeIntervalSince(t1)
    #expect(y.truncated && y.stdout.count == 1000 && !y.timedOut && !y.matched)
    #expect(y.stdout.allSatisfy { $0 == UInt8(ascii: "0") || $0 == UInt8(ascii: "\n") })
    #expect(dt1 < 20, "czekał na atrapę (\(dt1) s)")
    let p2 = try pidAtrapy("pid-duzo")
    #expect(zniknela(p2), "atrapa \(p2) żyje po obcięciu (brak SIGKILL)")

    // Zwykłe polecenie: kod wyjścia i całe stdout.
    let e = BoundedProcess.run(executable: "/bin/sh", arguments: ["-c", "printf ok; exit 3"], environment: [:],
                               timeoutMs: 10_000)
    #expect(e.exit == .code(3) && e.stdout == Data("ok".utf8) && !e.timedOut && !e.matched)
    // Brak pliku: klasa błędu, bez komunikatu.
    let m = BoundedProcess.run(executable: dir.appendingPathComponent("brak").path, arguments: [], environment: [:], timeoutMs: 1000)
    #expect(m.error?.contains("#") == true && m.exit == nil)
  }

  // MARK: parsery

  @Test func lockDemona() {
    let ok = DaemonLockInfo.parse(Data(#"{"pid":4321,"startedAt":1761400000000,"instanceId":"ab12","port":47823,"version":"0.1.0"}"#.utf8))
    #expect(ok == DaemonLockInfo(pid: 4321, startedAt: 1_761_400_000_000, instanceId: "ab12", port: 47823, version: "0.1.0"))
    #expect(DaemonLockInfo.parse(Data(#"{"pid":4321}"#.utf8)) == DaemonLockInfo(pid: 4321))
    for bad in [#"{"pid":1}"#, #"{"pid":0}"#, #"{"pid":-1}"#, #"{"pid":true}"#, #"{"pid":"4321"}"#, #"{"pid":4.5}"#,
                "[]", "", "nie json", #"{"pid":99999999999}"#] {
      #expect(DaemonLockInfo.parse(Data(bad.utf8)) == nil, "\(bad)")
    }
  }

  @Test func lsofPolaPC() {
    let out = "p663\ncObsidian\nf11\nf12\np772\ncnode\nf3\n"
    #expect(PortListener.parseLsof(out) == [PortListener(pid: 663, command: "Obsidian"), PortListener(pid: 772, command: "node")])
    #expect(PortListener.parseLsof("") == [])
    #expect(PortListener.parseLsof("pabc\ncx\n") == [])
  }

  @Test func odpowiedzApiHealth() {
    let body = #"""
      {"ok":true,"serverInstanceId":"s1","build":"b","viewers":{"legacyActive":false,"explicit":0},"pending":2,
       "uptimeMs":1200,"hooks":{},"sessions":{"count":0,"rev":0},"mode":"daemon",
       "daemon":{"pid":4321,"instanceId":"0011223344556677","version":"0.1.0","dockdSHA256":null,"startedAt":1761400000000},
       "hosts":1,"hostList":[],"tcc":{"terminal":null}}
      """#
    let h = HealthInfo.decode(Data(body.utf8))
    #expect(h == HealthInfo(ok: true, mode: "daemon", serverInstanceId: "s1", pending: 2, hosts: 1,
                            daemon: DaemonHealth(pid: 4321, instanceId: "0011223344556677", version: "0.1.0",
                                                 dockdSHA256: nil, startedAt: 1_761_400_000_000)))
    #expect(h?.matches(childPID: 4321) == true)
    #expect(h?.matches(childPID: 4322) == false)
    // Wtyczka w trybie embedded: bez sekcji daemon.
    let emb = HealthInfo.decode(Data(#"{"ok":true,"mode":"embedded","pending":0}"#.utf8))
    #expect(emb?.daemon == nil && emb?.matches(childPID: 4321) == false)
    #expect(HealthInfo.decode(Data(#"{"ok":true,"mode":"daemon","daemon":{"pid":true}}"#.utf8))?.daemon?.pid == nil)
    #expect(HealthInfo.decode(Data("[1,2]".utf8)) == nil)
    #expect(HealthInfo.decode(Data("<html>".utf8)) == nil)
  }

  @Test func busySnapshotZCial() {
    let caps = Data(#"{"ok":true,"tasks":{"available":true,"running":2,"maxConcurrent":3}}"#.utf8)
    let h = Data(#"{"ok":true,"pending":1,"mode":"daemon"}"#.utf8)
    #expect(BusySnapshot.from(capabilities: caps, health: h) == BusySnapshot(tasksRunning: 2, pending: 1, reachable: true))
    #expect(BusySnapshot.from(capabilities: Data(#"{"ok":true}"#.utf8), health: h).tasksRunning == 0, "demon bez zadań D1")
    #expect(BusySnapshot.from(capabilities: nil, health: h) == BusySnapshot(tasksRunning: 0, pending: 1, reachable: true))
    #expect(BusySnapshot.from(capabilities: caps, health: nil) == .unreachable)
    #expect(BusySnapshot.from(capabilities: Data(#"{"tasks":{"running":-4}}"#.utf8), health: h).tasksRunning == 0)
    #expect(BusySnapshot(tasksRunning: 2, pending: 1, reachable: true).total == 3)
  }

  // MARK: HTTP na pętli zwrotnej

  @Test func healthClientNaSerwerzeWTescie() throws {
    let srv = try TinyHTTPServer { path in
      switch path {
      case "/api/health": return .init(body: #"{"ok":true,"mode":"daemon","pending":0,"daemon":{"pid":4242,"instanceId":"x"}}"#)
      default: return .init(status: 404, body: "{}")
      }
    }
    defer { srv.stop() }
    // Limit klienta 4 s (< 5 s czekania `health()`): serwer odpowiada od razu, limit chroni tylko przed fałszywym
    // `.timeout` pod obciążeniem (K0-40c).
    let r = health(URLSessionHealthClient(), port: srv.port, timeoutMs: 4000)
    guard case let .ok(info)? = r else { Issue.record("oczekiwane ok, jest \(String(describing: r))"); return }
    #expect(info.matches(childPID: 4242))
    let head = srv.heads.last ?? ""
    #expect(head.hasPrefix("GET /api/health HTTP/1.1\r\n"))
    #expect(head.lowercased().contains("\r\nhost: 127.0.0.1:\(srv.port)\r\n"), "Host akceptowany przez dock-server")
    #expect(!head.lowercased().contains("\r\norigin:"))
  }

  @Test func healthClientBledy() throws {
    let srv = try TinyHTTPServer { path in
      switch path {
      case "/api/health": return .init(status: 403, body: "Forbidden")
      default: return .init(hang: true)
      }
    }
    defer { srv.stop() }
    // Serwery odpowiadające od razu: limit klienta 4 s (jak w `healthClientNaSerwerzeWTescie`, K0-40c).
    #expect(health(URLSessionHealthClient(), port: srv.port, timeoutMs: 4000) == .failed(.badStatus))
    let srv2 = try TinyHTTPServer { _ in .init(body: "to nie json") }
    defer { srv2.stop() }
    #expect(health(URLSessionHealthClient(), port: srv2.port, timeoutMs: 4000) == .failed(.badBody))
    // Serwer wisi do końca testu (≤ 30 s, dłużej niż 5 s czekania `health()`), więc `.timeout` przy limicie 300 ms
    // sam dowodzi, że klient nie czekał na serwer; dokładnych 300 ms nie mierzymy (K0-40c; przedtem < 1,5 s, a serwer
    // wisiał tylko 2 s — limit spóźniony ponad 2 s dałby `.unreachable`, bo serwer zamyka połączenie bez odpowiedzi).
    let puszczony = DispatchSemaphore(value: 0)
    let srv3 = try TinyHTTPServer { _ in
      if puszczony.wait(timeout: .now() + .seconds(30)) == .success { puszczony.signal() }
      return .init(status: 503)
    }
    defer { puszczony.signal(); srv3.stop() }
    #expect(health(URLSessionHealthClient(), port: srv3.port, timeoutMs: 300) == .failed(.timeout))
    let closed = try freePort()
    #expect(health(URLSessionHealthClient(), port: closed, timeoutMs: 4000) == .failed(.unreachable))
  }

  @Test func busySnapshotPrzezHTTP() throws {
    let srv = try TinyHTTPServer { path in
      switch path {
      case "/api/capabilities": return .init(body: #"{"ok":true,"tasks":{"running":2}}"#)
      case "/api/health": return .init(body: #"{"ok":true,"pending":1,"mode":"daemon"}"#)
      default: return .init(status: 404)
      }
    }
    defer { srv.stop() }
    // Limit 4 s przy serwerze odpowiadającym od razu (K0-40c); `dead` zostaje przy 500 ms — każdy wynik graniczny to
    // i tak `.unreachable`, więc próg nie da fałszywej porażki.
    let c = DaemonClient(port: srv.port, timeoutMs: 4000)
    #expect(c.busySnapshotSync() == BusySnapshot(tasksRunning: 2, pending: 1, reachable: true))
    let dead = DaemonClient(port: try freePort(), timeoutMs: 500)
    #expect(dead.busySnapshotSync() == .unreachable)
  }

  // MARK: T-INT-1 (prawdziwy demon; tylko MO_IT=1 + MO_DOCKD + MO_NODE)

  static var itEnabled: Bool {
    let e = ProcessInfo.processInfo.environment
    return e["MO_IT"] == "1" && !(e["MO_DOCKD"] ?? "").isEmpty && !(e["MO_NODE"] ?? "").isEmpty
  }

  @Test(.enabled(if: DaemonProcessTests.itEnabled), .tags(.integration))
  func tInt1NadzorcaZPrawdziwymDemonem() throws {
    let loc = try #require(DaemonLocation.development(env: ProcessInfo.processInfo.environment))
    let dir = try makeTempDir("tint1")
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(#"{"bins":{"claude":null}}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))
    let port = try freePort()
    #expect(port != DOCK_PORT_DEFAULT)
    let lsof = BoundedProcess.run(executable: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP:\(port)"],
                                  environment: SystemProcessInspector.toolEnv, timeoutMs: 3000)
    #expect(lsof.stdout.isEmpty, "port \(port) zajęty (K0-37a)")
    let sup = try DaemonSupervisor(
      location: loc, loginEnv: ["HOME": dir.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"],
      extraEnv: ["HOME": dir.path, "MC_DOCK_DIR": dir.path, "MC_DOCK_PORT": String(port), "MC_DOCK_NOTIFY": "0",
                 "MC_DOCK_SYNC_TRIPWIRE": "1"],
      launcher: FoundationProcessLauncher(), health: URLSessionHealthClient(), inspector: SystemProcessInspector(),
      clock: DispatchSupervisorClock(label: "test.tint1"), timing: .standard, log: { _ in })
    defer {
      let sem = DispatchSemaphore(value: 0)
      sup.stop { sem.signal() }
      _ = sem.wait(timeout: .now() + .seconds(8))
    }
    sup.start()
    let up = waitUntil(10_000) { if case .running = sup.state { return true }; return false }
    #expect(up != nil, "running ≤ 10 s; stan: \(sup.state)")
    let pid = try #require(sup.childPID)
    // Test dymny W1: zamknięcie końca zapisu rury → demon kończy się ≤ 1 s (+ margines jak w D5 §9.1).
    sup.closeChildStdinForTesting()
    let gone = waitUntil(1500) { !pidAlive(pid) }
    #expect(gone != nil, "demon żyje > 1,5 s po EOF stdin")
    // Nadzorca wstaje ponownie, potem stop → proces znika ≤ 6 s.
    let again = waitUntil(10_000) { if case .running = sup.state { return sup.childPID != pid }; return false }
    #expect(again != nil)
    let pid2 = try #require(sup.childPID)
    let sem = DispatchSemaphore(value: 0)
    let t0 = Date()
    sup.stop { sem.signal() }
    #expect(sem.wait(timeout: .now() + .seconds(7)) == .success)
    #expect(Date().timeIntervalSince(t0) <= 6.5)
    #expect(!pidAlive(pid2))
  }
}
