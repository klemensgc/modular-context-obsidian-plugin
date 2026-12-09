// Procesy dla nadzorcy demona (D3 v2 §4.2, §4.4; K0-03, K0-37): uruchomienie dziecka (`ProcessLauncher`, Foundation
// `Process`), krótkie polecenia z limitem czasu i rozmiaru (`BoundedProcess`: `ps`, `lsof`, powłoka logowania) i
// oględziny cudzych procesów (`ProcessInspector`: plik `dockd.lock`, `kill 0`, `ps -o args=`, `lsof`). Wszystko za
// protokołami, żeby `SupervisorPolicyTests` szły na atrapach bez prawdziwych procesów.
//
// Bezpieczeństwo sygnałów: `kill` wyłącznie dla pid > 1 i różnego od własnego (pid 0 = własna grupa procesów,
// -1 = wszystkie procesy użytkownika). Dziecko po wyjściu nie dostaje już sygnałów (pid mógł wrócić do puli).
// Logi i wyniki niosą klasy błędów, nigdy komunikatów ani argv cudzych procesów.
import Foundation

/// Jak skończył się proces: kod wyjścia albo sygnał.
public enum ProcessExit: Equatable, Sendable, CustomStringConvertible {
  case code(Int32)
  case signal(Int32)

  public var description: String {
    switch self {
    case let .code(c): return "kod \(c)"
    case let .signal(s): return "sygnał \(s)"
    }
  }
}

/// Klasa błędu bez komunikatu (domena i kod), do logu i stanu.
public func errorClass(_ error: Error) -> String {
  let e = error as NSError
  return "\(e.domain)#\(e.code)"
}

/// Czy wolno wysłać sygnał do pid (nigdy 0, 1, wartości ujemnych ani do siebie).
@inline(__always) func signalAllowed(_ pid: Int32) -> Bool { pid > 1 && pid != getpid() }

// MARK: - uruchomienie dziecka

/// Co uruchomić (D3 v2 §4.2): bez powłoki, env dokładnie ten, `cwd` jawny.
public struct LaunchSpec: Equatable, Sendable {
  public var executable: String
  public var arguments: [String]
  public var environment: [String: String]
  public var cwd: String
  /// stdout i stderr dziecka dopisywane do tego pliku; nil = /dev/null.
  public var outputPath: String?
  /// stdin = rura, której koniec zapisu trzyma rodzic (K0-03, `MC_DOCK_SUPERVISOR=stdin`); false = /dev/null.
  public var holdStdin: Bool

  public init(executable: String, arguments: [String], environment: [String: String], cwd: String,
              outputPath: String? = nil, holdStdin: Bool = true) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.cwd = cwd
    self.outputPath = outputPath
    self.holdStdin = holdStdin
  }
}

/// Uruchomiony proces potomny.
public protocol LaunchedProcess: AnyObject {
  var pid: Int32 { get }
  /// Sygnał do dziecka; po jego wyjściu nic nie robi.
  func signal(_ sig: Int32)
  /// Zamyka koniec zapisu rury stdin (demon z `MC_DOCK_SUPERVISOR=stdin` kończy się ≤1 s). Idempotentne.
  func closeStdin()
  /// Zapis do trzymanego końca rury stdin (ramki `remote.*`, WP-REMOTE PLAN §5.2). Całość albo false: false po
  /// wyjściu dziecka, po `closeStdin`, przy `holdStdin == false` i przy błędzie zapisu (EPIPE nie zabija aplikacji —
  /// rura ma `F_SETNOSIGPIPE`). Nie wołać na wątku głównym: pełna rura czeka najwyżej `stdinWriteTimeoutMs`.
  func writeStdin(_ data: Data) -> Bool
}

/// Najdłuższe czekanie na miejsce w pełnej rurze stdin (dziecko nie czyta) — potem zapis się poddaje (false).
public let stdinWriteTimeoutMs: Int32 = 2_000

public protocol ProcessLauncher {
  /// Uruchamia proces; `onExit(pid, wyjście)` przychodzi raz, na dowolnym wątku.
  func launch(_ spec: LaunchSpec, onExit: @escaping (Int32, ProcessExit) -> Void) throws -> LaunchedProcess
}

/// Plik logu dziecka do dopisywania (0600, katalog 0700), przycięty przy otwarciu do ostatnich `trimTo` bajtów
/// (D3 v2 §4.2: `dockd.stderr.log`, przycięcie do 2 MB przy starcie). Deskryptor z `O_CLOEXEC`.
public func openAppendLog(path: String, trimTo: Int = 2 * 1024 * 1024) throws -> FileHandle {
  let dir = (path as NSString).deletingLastPathComponent
  try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                          attributes: [.posixPermissions: 0o700])
  if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size > trimTo {
    if let h = FileHandle(forReadingAtPath: path) {
      defer { try? h.close() }
      try h.seek(toOffset: UInt64(size - trimTo))
      let tail = h.readDataToEndOfFile()
      try tail.write(to: URL(fileURLWithPath: path), options: .atomic)
      _ = chmod(path, 0o600)
    }
  }
  let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
  guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
  return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

/// Proces potomny przez Foundation `Process` (D3 v2 §4.2): dziecko dostaje wyłącznie deskryptory 0–2 (sprawdzone
/// 26.10: `Process` zamyka resztę), rodzic zamyka po `run()` koniec odczytu rury; koniec zapisu ma `FD_CLOEXEC`,
/// żeby nie odziedziczył go żaden inny proces uruchamiany przez aplikację (wtedy EOF przy awarii nie przyszedłby).
public final class FoundationProcessLauncher: ProcessLauncher {
  public init() {}

  public func launch(_ spec: LaunchSpec, onExit: @escaping (Int32, ProcessExit) -> Void) throws -> LaunchedProcess {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: spec.executable)
    p.arguments = spec.arguments
    p.environment = spec.environment
    p.currentDirectoryURL = URL(fileURLWithPath: spec.cwd, isDirectory: true)
    p.qualityOfService = .utility
    var stdinWrite: FileHandle?
    if spec.holdStdin {
      let pipe = Pipe()
      let wfd = pipe.fileHandleForWriting.fileDescriptor
      _ = fcntl(wfd, F_SETFD, FD_CLOEXEC)
      // WP-REMOTE: zapis ramek bez SIGPIPE (EPIPE = false) i bez blokowania na pełnej rurze (O_NONBLOCK + poll).
      // Flagi dotyczą tylko naszego końca (osobny opis pliku); dziecko czyta swój koniec jak dotąd.
      _ = fcntl(wfd, F_SETNOSIGPIPE, 1)
      _ = fcntl(wfd, F_SETFL, fcntl(wfd, F_GETFL) | O_NONBLOCK)
      p.standardInput = pipe
      stdinWrite = pipe.fileHandleForWriting
    } else {
      p.standardInput = FileHandle.nullDevice
    }
    var out: FileHandle?
    if let path = spec.outputPath {
      out = try openAppendLog(path: path)
      p.standardOutput = out
      p.standardError = out
    } else {
      p.standardOutput = FileHandle.nullDevice
      p.standardError = FileHandle.nullDevice
    }
    let child = FoundationProcess(process: p, stdinWrite: stdinWrite)
    p.terminationHandler = { pr in
      let exit: ProcessExit = pr.terminationReason == .exit ? .code(pr.terminationStatus) : .signal(pr.terminationStatus)
      child.markExited()
      onExit(pr.processIdentifier, exit)
    }
    do { try p.run() } catch {
      try? stdinWrite?.close()
      try? out?.close()
      throw error
    }
    try? out?.close()  // dziecko ma własną kopię deskryptora
    child.pid = p.processIdentifier
    return child
  }
}

final class FoundationProcess: LaunchedProcess {
  private let process: Process
  private let lock = NSLock()
  private var stdinWrite: FileHandle?
  private var exited = false
  private var _pid: Int32 = 0

  init(process: Process, stdinWrite: FileHandle?) {
    self.process = process
    self.stdinWrite = stdinWrite
  }

  var pid: Int32 {
    get { lock.lock(); defer { lock.unlock() }; return _pid }
    set { lock.lock(); _pid = newValue; lock.unlock() }
  }

  func markExited() { lock.lock(); exited = true; lock.unlock() }

  func signal(_ sig: Int32) {
    lock.lock(); defer { lock.unlock() }
    guard !exited, signalAllowed(_pid) else { return }
    _ = kill(_pid, sig)
  }

  /// Zapis i zamknięcie rury pod jednym zamkiem, żeby `closeStdin` nie zamknął deskryptora w trakcie zapisu.
  private let writeLock = NSLock()

  func closeStdin() {
    writeLock.lock(); defer { writeLock.unlock() }
    lock.lock(); let h = stdinWrite; stdinWrite = nil; lock.unlock()
    try? h?.close()
  }

  func writeStdin(_ data: Data) -> Bool {
    writeLock.lock(); defer { writeLock.unlock() }
    lock.lock(); let h = stdinWrite; let dead = exited; lock.unlock()
    guard let h, !dead else { return false }
    if data.isEmpty { return true }
    let fd = h.fileDescriptor
    return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Bool in
      guard let base = buf.baseAddress else { return false }
      var off = 0
      while off < buf.count {
        let n = Darwin.write(fd, base + off, buf.count - off)
        if n > 0 { off += n; continue }
        if n < 0 && errno == EINTR { continue }
        if n < 0 && errno == EAGAIN {
          var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
          let r = poll(&p, 1, stdinWriteTimeoutMs)
          if r > 0 && (p.revents & Int16(POLLOUT)) != 0 && (p.revents & Int16(POLLERR | POLLHUP)) == 0 { continue }
          if r < 0 && errno == EINTR { continue }
          return false
        }
        return false  // EPIPE (dziecko zamknęło stdin / wyszło), EBADF i inne
      }
      return true
    }
  }
}

// MARK: - krótkie polecenia z limitem

/// Wynik `BoundedProcess.run`.
public struct BoundedResult: Equatable, Sendable {
  /// nil, gdy proces nie wystartował albo nie skończył się mimo SIGKILL.
  public var exit: ProcessExit?
  public var stdout: Data
  public var timedOut: Bool
  public var truncated: Bool
  /// stdout zawiera `until` (wynik gotowy przed wyjściem procesu).
  public var matched: Bool
  /// Klasa błędu uruchomienia (`errorClass`), nigdy komunikat.
  public var error: String?

  public init(exit: ProcessExit? = nil, stdout: Data = Data(), timedOut: Bool = false, truncated: Bool = false,
              matched: Bool = false, error: String? = nil) {
    self.exit = exit
    self.stdout = stdout
    self.timedOut = timedOut
    self.truncated = truncated
    self.matched = matched
    self.error = error
  }
}

/// Polecenie bez powłoki z limitem czasu i rozmiaru stdout (wzór: `runBounded` w `core/login-env.ts`): stdin i stderr
/// = /dev/null (stderr bywa treścią), po limicie SIGKILL. Wynik jest gotowy przy EOF, po znalezieniu `until` albo po
/// przekroczeniu `maxBytes` — nie czeka na EOF, gdy wnuk z profilu powłoki trzyma rurę. Blokuje wołającego (nie
/// wołać na wątku głównym).
public enum BoundedProcess {
  public static func run(executable: String, arguments: [String], environment: [String: String], cwd: String? = nil,
                         timeoutMs: Int, maxBytes: Int = 512 * 1024, until: Data? = nil) -> BoundedResult {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = arguments
    p.environment = environment
    if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true) }
    p.standardInput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    let out = Pipe()
    p.standardOutput = out
    let reader = out.fileHandleForReading

    let lock = NSLock()
    var buf = Data()
    var eof = false, truncated = false, matched = false, done = false
    let ready = DispatchSemaphore(value: 0)
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }
    reader.readabilityHandler = { h in
      let d = h.availableData
      lock.lock(); defer { lock.unlock() }
      guard !done else { return }
      if d.isEmpty {
        eof = true
      } else {
        let room = maxBytes - buf.count
        if d.count > room {
          if room > 0 { buf.append(d.prefix(room)) }
          truncated = true
        } else {
          buf.append(d)
          if let u = until, !u.isEmpty, buf.range(of: u) != nil { matched = true }
        }
      }
      if eof || truncated || matched { done = true; ready.signal() }
    }
    do { try p.run() } catch {
      reader.readabilityHandler = nil
      try? reader.close()
      return BoundedResult(error: errorClass(error))
    }
    let pid = p.processIdentifier
    let deadline = DispatchTime.now() + .milliseconds(max(0, timeoutMs))
    let timedOut = ready.wait(timeout: deadline) == .timedOut
    reader.readabilityHandler = nil
    lock.lock(); done = true; let snapshot = buf; let sawEOF = eof; let cut = truncated; let hit = matched; lock.unlock()

    if (timedOut || cut), signalAllowed(pid) { _ = kill(pid, SIGKILL) }
    // Po EOF proces zwykle już wychodzi; po `until` dostaje chwilę na `.zlogout`; potem SIGKILL.
    let grace: DispatchTime = sawEOF ? max(deadline, .now() + .milliseconds(200)) : .now() + .milliseconds(hit ? 500 : 200)
    var finished = exited.wait(timeout: grace) == .success
    if !finished {
      if signalAllowed(pid) { _ = kill(pid, SIGKILL) }
      finished = exited.wait(timeout: .now() + .seconds(1)) == .success
    }
    try? reader.close()
    var exit: ProcessExit?
    if finished { exit = p.terminationReason == .exit ? .code(p.terminationStatus) : .signal(p.terminationStatus) }
    return BoundedResult(exit: exit, stdout: snapshot, timedOut: timedOut, truncated: cut, matched: hit)
  }
}

// MARK: - oględziny procesów (lock, ps, lsof)

/// Treść `<dir>/dockd.lock` (`lock.ts`: `{pid, startedAt, instanceId, port, version}`).
public struct DaemonLockInfo: Equatable, Sendable {
  public var pid: Int32
  public var startedAt: Double
  public var instanceId: String
  public var port: Int
  public var version: String

  public init(pid: Int32, startedAt: Double = 0, instanceId: String = "", port: Int = 0, version: String = "") {
    self.pid = pid
    self.startedAt = startedAt
    self.instanceId = instanceId
    self.port = port
    self.version = version
  }

  /// Jak `parseLock` w `lock.ts`: obiekt JSON z całkowitym `pid`; reszta pól z wartościami domyślnymi.
  /// Dodatkowo pid ≤ 1 = brak locka (nigdy sygnału do grupy procesów ani do launchd).
  public static func parse(_ data: Data) -> DaemonLockInfo? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let pid = jsonInt(o["pid"]), pid > 1, pid <= Int(Int32.max) else { return nil }
    return DaemonLockInfo(pid: Int32(pid), startedAt: jsonDouble(o["startedAt"]) ?? 0,
                          instanceId: o["instanceId"] as? String ?? "", port: jsonInt(o["port"]) ?? 0,
                          version: o["version"] as? String ?? "")
  }
}

/// Kto słucha na porcie (`lsof -nP -iTCP:<port> -sTCP:LISTEN -Fpc`).
public struct PortListener: Equatable, Sendable {
  public var pid: Int32
  public var command: String

  public init(pid: Int32, command: String) {
    self.pid = pid
    self.command = command
  }

  /// Wyjście `lsof -F pc`: linie `p<pid>`, `c<polecenie>`, `f<fd>`…; rekord zaczyna się od `p`.
  public static func parseLsof(_ text: String) -> [PortListener] {
    var out: [PortListener] = []
    for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
      guard let tag = line.first else { continue }
      let rest = String(line.dropFirst())
      if tag == "p", let n = Int32(rest), n > 0 {
        out.append(PortListener(pid: n, command: ""))
      } else if tag == "c", !out.isEmpty, out[out.count - 1].command.isEmpty {
        out[out.count - 1].command = rest
      }
    }
    return out
  }
}

/// Wynik oględzin posiadacza locka po wyjściu dziecka kodem 0 w `starting` (D3 v2 §4.4).
public struct HolderInspection: Equatable, Sendable {
  public var lock: DaemonLockInfo?
  /// pid z locka żyje (`kill 0` albo EPERM).
  public var alive: Bool
  /// `ps -o args= -p <pid>` (nil: proces nie żyje albo `ps` zawiódł). Nie trafia do logu.
  public var args: String?
  /// Istnieje plist starego LaunchAgenta `com.modular-context.dock`.
  public var legacyAgent: Bool

  public init(lock: DaemonLockInfo?, alive: Bool, args: String?, legacyAgent: Bool) {
    self.lock = lock
    self.alive = alive
    self.args = args
    self.legacyAgent = legacyAgent
  }
}

public protocol ProcessInspector {
  /// Lock, życie posiadacza, jego argv i stary LaunchAgent; wynik na dowolnym wątku.
  func inspectHolder(lockPath: String, legacyAgentPath: String, completion: @escaping (HolderInspection) -> Void)
  /// Pierwszy proces słuchający na porcie TCP (nil: nikt albo `lsof` zawiódł); wynik na dowolnym wątku.
  func listener(port: Int, completion: @escaping (PortListener?) -> Void)
  func isAlive(_ pid: Int32) -> Bool
  /// Sygnał do cudzego procesu (osierocony własny demon); pid ≤ 1 i własny pomijane.
  func signal(_ pid: Int32, _ sig: Int32)
}

/// Prawdziwe oględziny: plik locka, `kill(pid, 0)`, `/bin/ps`, `/usr/sbin/lsof` (asynchronicznie, z limitem 3 s).
public final class SystemProcessInspector: ProcessInspector {
  static let toolEnv = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
  private let queue = DispatchQueue(label: "com.receptionos.moduleone.inspector", qos: .utility, attributes: .concurrent)

  public init() {}

  public func inspectHolder(lockPath: String, legacyAgentPath: String, completion: @escaping (HolderInspection) -> Void) {
    queue.async {
      let lock = (try? Data(contentsOf: URL(fileURLWithPath: lockPath))).flatMap(DaemonLockInfo.parse)
      var alive = false
      var args: String?
      if let l = lock {
        alive = SystemProcessInspector.alive(l.pid)
        if alive { args = SystemProcessInspector.args(l.pid) }
      }
      completion(HolderInspection(lock: lock, alive: alive, args: args,
                                  legacyAgent: FileManager.default.fileExists(atPath: legacyAgentPath)))
    }
  }

  public func listener(port: Int, completion: @escaping (PortListener?) -> Void) {
    queue.async {
      let r = BoundedProcess.run(executable: "/usr/sbin/lsof", arguments: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"],
                                 environment: SystemProcessInspector.toolEnv, timeoutMs: 3000, maxBytes: 256 * 1024)
      completion(r.error == nil && !r.timedOut ? PortListener.parseLsof(String(decoding: r.stdout, as: UTF8.self)).first : nil)
    }
  }

  public func isAlive(_ pid: Int32) -> Bool { SystemProcessInspector.alive(pid) }

  public func signal(_ pid: Int32, _ sig: Int32) {
    guard signalAllowed(pid) else { return }
    _ = kill(pid, sig)
  }

  static func alive(_ pid: Int32) -> Bool {
    guard pid > 1 else { return false }
    return kill(pid, 0) == 0 || errno == EPERM
  }

  static func args(_ pid: Int32) -> String? {
    let r = BoundedProcess.run(executable: "/bin/ps", arguments: ["-o", "args=", "-p", String(pid)],
                               environment: toolEnv, timeoutMs: 3000, maxBytes: 64 * 1024)
    guard r.error == nil, !r.timedOut else { return nil }
    let line = String(decoding: r.stdout, as: UTF8.self).split(separator: "\n").first.map(String.init)?
      .trimmingCharacters(in: .whitespaces)
    return line?.isEmpty == false ? line : nil
  }
}

// MARK: - JSON bez pułapek NSNumber

/// Liczba całkowita z JSON (bez `true` → 1 i bez ułamków).
func jsonInt(_ v: Any?) -> Int? {
  guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
  let d = n.doubleValue
  guard d.isFinite, d.rounded() == d, abs(d) < 9.0e15 else { return nil }
  return Int(d)
}

/// Liczba z JSON (bez wartości logicznych).
func jsonDouble(_ v: Any?) -> Double? {
  guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
  return n.doubleValue
}

/// Wartość logiczna z JSON (tylko `true`/`false`, nie liczby).
func jsonBool(_ v: Any?) -> Bool? {
  guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
  return n.boolValue
}
