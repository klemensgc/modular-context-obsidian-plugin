// HostLinkClient (D3 v2 §4.7, K0-04, K0-04b; WP2-09): klient gniazda `<dir>/host.sock` jako host `moduleone` —
// odpowiednik `DockHostClient` z `core/packages/daemon/src/host-client.ts` bez terminali. Logika w MOCore (bez
// AppKit), żeby testy szły na atrapie gniazda w procesie testu; aplikacja (`moduleONE/HostLink/HostLink.swift`) tylko
// wiąże go z nadzorcą demona i podaje `/usr/bin/osascript` jako wykonawcę.
//
// Połączenie (stany: idle → connecting → helloSent → ready → backoff → connecting …):
//   1. token z `host.token` (brak → backoff), `socket(AF_UNIX)` + `connect`;
//   2. `getsockopt(SOL_LOCAL, LOCAL_PEERPID)` musi być równy oczekiwanemu pid (dziecko nadzorcy) — inaczej rozłączenie
//      bez wysłania czegokolwiek i log `host.peer-mismatch` (token nie trafia do obcego procesu);
//   3. `hello` → `welcome` w ciągu `welcomeMs` (inaczej rozłączenie), inna wersja protokołu → rozłączenie i najdłuższy
//      backoff; po `welcome`: `facts` z pustą listą od razu i co `heartbeatMs` (demon rozłącza po 15 s ciszy);
//   4. polecenia tylko po `welcome`: `osa` → wykonawca (równolegle do `maxConcurrentOsa`, ponad to `busy`),
//      `resume`/`attach` → 404, reszta → `unsupported` (HostWire);
//   5. rozłączenie (EOF, ramka `error`, linia ponad 1 MiB, błąd zapisu) → ponowienie po 1, 2, 4, 8, 16 s; licznik
//      zerowany po `welcome`.
// Wszystko na jednej kolejce szeregowej; czytanie gniazda w osobnym wątku (blokujący `read`), deskryptor zamykany
// wyłącznie na kolejce po oznaczeniu połączenia jako zamknięte (bez ponownego użycia numeru w trakcie odczytu).
// Do logu idą tylko klasy zdarzeń, liczby (pid, ms, kody) i powody — nigdy token, argv, stdout ani stderr (K0-32).
import Foundation

/// Zegary klienta (ms). `standard` = `HOST_TIMING` + backoff D3 §4.7 pkt 4 (1–16 s).
public struct HostLinkTiming: Equatable, Sendable {
  public var welcomeMs: Int
  public var heartbeatMs: Int
  public var backoffMs: [Int]
  /// Limit pojedynczego zapisu do gniazda (`SO_SNDTIMEO`); po nim połączenie jest zamykane.
  public var sendTimeoutMs: Int

  public init(welcomeMs: Int, heartbeatMs: Int, backoffMs: [Int], sendTimeoutMs: Int) {
    self.welcomeMs = welcomeMs
    self.heartbeatMs = heartbeatMs
    self.backoffMs = backoffMs.isEmpty ? [1000] : backoffMs
    self.sendTimeoutMs = sendTimeoutMs
  }

  public static let standard = HostLinkTiming(welcomeMs: HostProtocol.welcomeMs, heartbeatMs: HostProtocol.heartbeatMs,
                                              backoffMs: [1000, 2000, 4000, 8000, 16000], sendTimeoutMs: 5000)
}

/// Dlaczego połączenia nie ma (do Stanu i logu; bez treści).
public enum HostLinkDropReason: String, Equatable, Sendable {
  case tokenMissing = "token"
  case connectFailed = "connect"
  case peerMismatch = "peer-mismatch"
  case welcomeTimeout = "welcome-timeout"
  case protocolMismatch = "protocol"
  case daemonError = "daemon-error"
  case lineTooLong = "line-too-long"
  case writeFailed = "write"
  case closed = "closed"
}

public enum HostLinkState: Equatable, Sendable {
  /// Nie wystartowany albo zatrzymany.
  case idle
  case connecting
  case helloSent
  case ready(daemonInstanceId: String, httpPort: Int)
  case backoff(ms: Int, reason: HostLinkDropReason)

  public var isReady: Bool { if case .ready = self { return true }; return false }

  public var logDescription: String {
    switch self {
    case .idle: return "idle"
    case .connecting: return "connecting"
    case .helloSent: return "hello-sent"
    case let .ready(_, port): return "ready port=\(port)"
    case let .backoff(ms, r): return "backoff \(ms) ms (\(r.rawValue))"
    }
  }
}

/// Wynik wykonawcy `osa`.
public enum OsaRunResult: Equatable, Sendable {
  case finished(OsaOutcome)
  /// Proces nie wystartował (klasa błędu, bez komunikatu).
  case spawnFailed(String)
}

/// Wykonawca `osascript`: w produkcji `ProcessOsaExecutor("/usr/bin/osascript")`, w testach atrapa.
public protocol OsaExecuting: AnyObject {
  /// Uruchamia polecenie; `completion` dokładnie raz, na dowolnym wątku.
  func run(_ request: OsaRequest, completion: @escaping (OsaRunResult) -> Void)
  /// Zabija wszystkie trwające (zamknięcie aplikacji: dzieci nie przeżywają rodzica bez limitu czasu).
  func killAll()
}

/// Wykonawca `keys.use` (w aplikacji `KeysUseBridge`): odpowiada `value` wyniku (`KeysUse.doneValue`/`deniedValue`)
/// dokładnie raz, z dowolnego wątku. Klucz nigdy nie wychodzi do demona.
public protocol KeysUseHandling: AnyObject {
  func handle(_ request: KeysUseRequest, reply: @escaping ([String: Any]) -> Void)
}

/// Odpowiedź wykonawcy `app.*`: `value` wyniku albo błąd (`bad-args:<pole>`, `unsupported`).
public enum AppOpsReply {
  case value([String: Any])
  case failure(String)
}

/// Wykonawca `app.read`, `app.do`, `app.show`, `app.log` (w aplikacji `AppOpsExecutor`): odpowiada dokładnie raz,
/// z dowolnego wątku. Klasę zmiany liczy sam; odpowiedź usługi nie jest dowodem bezpieczeństwa.
public protocol AppOpsHandling: AnyObject {
  func handle(_ frame: AppOpsFrame, reply: @escaping (AppOpsReply) -> Void)
}

public final class HostLinkClient: @unchecked Sendable {
  public struct Config: Equatable, Sendable {
    public var socketPath: String
    public var tokenPath: String
    /// pid w `hello` (demon sprawdza go w `ProcTable`).
    public var pid: Int32
    public var instanceId: String
    public var timing: HostLinkTiming
    public var maxConcurrentOsa: Int

    public init(socketPath: String, tokenPath: String, pid: Int32 = getpid(), instanceId: String,
                timing: HostLinkTiming = .standard, maxConcurrentOsa: Int = 8) {
      self.socketPath = socketPath
      self.tokenPath = tokenPath
      self.pid = pid
      self.instanceId = instanceId
      self.timing = timing
      self.maxConcurrentOsa = max(1, maxConcurrentOsa)
    }
  }

  public let config: Config
  private let expectedPeerPID: () -> Int32?
  private let executor: OsaExecuting
  private let log: (String) -> Void
  private let q = DispatchQueue(label: "com.receptionos.moduleone.hostlink")

  // Tylko na kolejce `q`.
  private var started = false
  private var conn: Connection?
  private var connSeq = 0
  private var attempt = 0
  private var forceLongestBackoff = false
  private var retryWork: DispatchWorkItem?
  private var heartbeat: DispatchSourceTimer?
  private var factsSeq = 0
  private var inFlight = 0

  // Odczyt z dowolnego wątku.
  private let snapLock = NSLock()
  private var _state: HostLinkState = .idle
  private var _onStateChange: ((HostLinkState) -> Void)?
  private weak var _keysHandler: KeysUseHandling?
  private weak var _appOpsHandler: AppOpsHandling?

  public init(config: Config, expectedPeerPID: @escaping () -> Int32?, executor: OsaExecuting,
              log: @escaping (String) -> Void = { _ in }) {
    self.config = config
    self.expectedPeerPID = expectedPeerPID
    self.executor = executor
    self.log = log
  }

  public var state: HostLinkState { snapLock.lock(); defer { snapLock.unlock() }; return _state }

  /// Zmiana stanu, na kolejce klienta.
  public var onStateChange: ((HostLinkState) -> Void)? {
    get { snapLock.lock(); defer { snapLock.unlock() }; return _onStateChange }
    set { snapLock.lock(); _onStateChange = newValue; snapLock.unlock() }
  }

  /// Wykonawca `keys.use` (nil = `unsupported`, jak każde nieznane `op`).
  public var keysHandler: KeysUseHandling? {
    get { snapLock.lock(); defer { snapLock.unlock() }; return _keysHandler }
    set { snapLock.lock(); _keysHandler = newValue; snapLock.unlock() }
  }

  /// Wykonawca `app.*` (nil = `unsupported`; usługa odpowiada wtedy poleceniu `old-app`).
  public var appOpsHandler: AppOpsHandling? {
    get { snapLock.lock(); defer { snapLock.unlock() }; return _appOpsHandler }
    set { snapLock.lock(); _appOpsHandler = newValue; snapLock.unlock() }
  }

  /// Start (idempotentny): pierwsze połączenie od razu.
  public func start() {
    q.async { [self] in
      guard !started else { return }
      started = true
      attempt = 0
      forceLongestBackoff = false
      connect()
    }
  }

  /// Rozłączenie bez ponowień. `killRunningOsa` (zamknięcie aplikacji) zabija trwające `osascript`; bez tego
  /// kończą się same w swoim limicie czasu, a ich wyniki przepadają (połączenie zamknięte). `completion` na kolejce
  /// klienta po zamknięciu.
  public func stop(killRunningOsa: Bool = false, completion: (() -> Void)? = nil) {
    q.async { [self] in
      started = false
      retryWork?.cancel()
      retryWork = nil
      if let c = conn { closeConnection(c, reason: .closed) }
      stopHeartbeat()
      if killRunningOsa { executor.killAll() }
      setState(.idle)
      completion?()
    }
  }

  /// Synchronizacja dla testów: blok wykonany na kolejce klienta po wszystkim, co już na niej czeka.
  func sync(_ body: () -> Void = {}) { q.sync(execute: body) }

  // MARK: połączenie

  private final class Connection {
    let id: Int
    let fd: Int32
    var closed = false
    var ready = false
    var decoder = NDJSONLineDecoder()
    var welcomeTimer: DispatchWorkItem?

    init(id: Int, fd: Int32) {
      self.id = id
      self.fd = fd
    }
  }

  private func setState(_ s: HostLinkState) {
    snapLock.lock()
    let changed = _state != s
    _state = s
    let cb = _onStateChange
    snapLock.unlock()
    if changed { cb?(s) }
  }

  private func connect() {
    guard started, conn == nil else { return }
    retryWork = nil
    setState(.connecting)
    guard let token = readToken() else { return drop(.tokenMissing, "") }
    let fd: Int32
    switch HostLinkClient.openSocket(path: config.socketPath, sendTimeoutMs: config.timing.sendTimeoutMs) {
    case let .failure(e): return drop(.connectFailed, e.cls)
    case let .success(f): fd = f
    }
    let peer = HostLinkClient.peerPID(fd: fd)
    let want = expectedPeerPID()
    guard let peer, let want, peer == want else {
      Darwin.close(fd)
      return drop(.peerMismatch, "peer=\(peer.map(String.init) ?? "-") oczekiwany=\(want.map(String.init) ?? "-")")
    }
    connSeq += 1
    let c = Connection(id: connSeq, fd: fd)
    conn = c
    startReader(c)
    log("host.connect peer=\(peer)")
    guard send(HostWire.helloLine(token: token, instanceId: config.instanceId, pid: config.pid), on: c) else { return }
    setState(.helloSent)
    let w = DispatchWorkItem { [weak self, weak c] in
      guard let self, let c, !c.closed, !c.ready else { return }
      self.log("host.welcome-timeout \(self.config.timing.welcomeMs) ms")
      self.closeConnection(c, reason: .welcomeTimeout)
    }
    c.welcomeTimer = w
    q.asyncAfter(deadline: .now() + .milliseconds(config.timing.welcomeMs), execute: w)
  }

  /// Bez połączenia (token, connect, peer): log klasy i ponowienie.
  private func drop(_ reason: HostLinkDropReason, _ detail: String) {
    log("host.\(reason.rawValue)\(detail.isEmpty ? "" : " " + detail)")
    scheduleRetry(reason)
  }

  private func readToken() -> String? {
    guard let h = FileHandle(forReadingAtPath: config.tokenPath) else { return nil }
    defer { try? h.close() }
    guard let d = try? h.read(upToCount: HostProtocol.tokenMaxBytes + 1) else { return nil }
    return HostWire.token(fromFile: d)
  }

  private func scheduleRetry(_ reason: HostLinkDropReason) {
    guard started, retryWork == nil else { return }
    let b = config.timing.backoffMs
    let ms = forceLongestBackoff ? b[b.count - 1] : b[min(attempt, b.count - 1)]
    forceLongestBackoff = false
    attempt += 1
    setState(.backoff(ms: ms, reason: reason))
    let w = DispatchWorkItem { [weak self] in self?.connect() }
    retryWork = w
    q.asyncAfter(deadline: .now() + .milliseconds(ms), execute: w)
  }

  /// Zamknięcie z inicjatywy klienta albo po końcu odczytu: najpierw `closed` (żadnych zapisów), potem
  /// `shutdown` budzi wątek czytający, który oddaje deskryptor do zamknięcia na kolejce.
  private func closeConnection(_ c: Connection, reason: HostLinkDropReason) {
    guard !c.closed else { return }
    c.closed = true
    c.welcomeTimer?.cancel()
    c.welcomeTimer = nil
    shutdown(c.fd, SHUT_RDWR)
    guard conn === c else { return }
    conn = nil
    stopHeartbeat()
    log("host.close (\(reason.rawValue))")
    if started { scheduleRetry(reason) } else { setState(.idle) }
  }

  private func startReader(_ c: Connection) {
    let fd = c.fd
    let t = Thread { [weak self] in
      var buf = [UInt8](repeating: 0, count: 64 * 1024)
      while true {
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n > 0 {
          let d = Data(buf[0..<n])
          guard let s = self else { break }
          s.q.async { s.received(d, on: c) }
          continue
        }
        if n < 0 && errno == EINTR { continue }
        break
      }
      if let s = self {
        s.q.async {
          s.closeConnection(c, reason: .closed)
          Darwin.close(fd)
        }
      } else {
        Darwin.close(fd)
      }
    }
    t.name = "moduleone.hostlink.read"
    t.start()
  }

  // MARK: ramki

  private func received(_ d: Data, on c: Connection) {
    guard !c.closed, conn === c else { return }
    for line in c.decoder.push(d) {
      handle(line, on: c)
      if c.closed { return }
    }
    if c.decoder.overflowed {
      log("host.line-too-long")
      closeConnection(c, reason: .lineTooLong)
    }
  }

  private func handle(_ line: String, on c: Connection) {
    guard let frame = HostWire.parseDaemonFrame(line) else { return }
    switch frame {
    case let .welcome(p, id, port):
      guard !c.ready else { return }
      guard p == Double(HostProtocol.version) else {
        log("host.protocol \(p)")
        forceLongestBackoff = true
        return closeConnection(c, reason: .protocolMismatch)
      }
      c.ready = true
      c.welcomeTimer?.cancel()
      c.welcomeTimer = nil
      attempt = 0
      let httpPort = port >= 0 && port <= 65535 ? Int(port) : 0
      log("host.ready port=\(httpPort)")
      setState(.ready(daemonInstanceId: id, httpPort: httpPort))
      startHeartbeat(c)
    case let .error(code):
      log("host.error \(HostLinkClient.safeCode(code))")
      if code == "protocol" { forceLongestBackoff = true }
      closeConnection(c, reason: .daemonError)
    case let .cmd(reqId, command):
      guard c.ready else { return }
      dispatch(reqId: reqId, command: command, on: c)
    }
  }

  private func dispatch(reqId: String, command: HostCommand, on c: Connection) {
    if let reply = HostWire.immediateReply(reqId: reqId, command: command) {
      switch command {
      case let .badOsa(p): log("host.cmd osa odrzucone (\(p.rawValue))")
      case let .badKeys(p): log("host.cmd keys.use odrzucone (\(p.rawValue))")
      case .openTerminal: log("host.cmd open → 404")
      default: log("host.cmd unsupported")
      }
      _ = send(reply, on: c)
      return
    }
    if case let .keysUse(req) = command {
      guard let h = keysHandler else {
        log("host.cmd keys.use unsupported")
        _ = send(HostWire.failureLine(reqId: reqId, error: "unsupported"), on: c)
        return
      }
      log("host.cmd keys.use \(req.provider.rawValue) \(req.op.rawValue)")
      h.handle(req) { [weak self, weak c] value in
        guard let self else { return }
        self.q.async {
          guard let c, !c.closed, self.conn === c else { return }
          _ = self.send(HostWire.resultLine(reqId: reqId, value: value), on: c)
        }
      }
      return
    }
    if case let .app(frame) = command {
      guard let h = appOpsHandler else {
        log("host.cmd \(frame.op) unsupported")
        _ = send(HostWire.failureLine(reqId: reqId, error: "unsupported"), on: c)
        return
      }
      log("host.cmd \(frame.op)")
      h.handle(frame) { [weak self, weak c] r in
        guard let self else { return }
        self.q.async {
          guard let c, !c.closed, self.conn === c else { return }
          switch r {
          case let .value(v): _ = self.send(HostWire.resultLine(reqId: reqId, value: v), on: c)
          case let .failure(e): _ = self.send(HostWire.failureLine(reqId: reqId, error: e), on: c)
          }
        }
      }
      return
    }
    guard case let .osa(req) = command else { return }
    guard inFlight < config.maxConcurrentOsa else {
      log("osa.busy \(inFlight)")
      _ = send(HostWire.failureLine(reqId: reqId, error: "busy"), on: c)
      return
    }
    inFlight += 1
    let t0 = DispatchTime.now().uptimeNanoseconds
    executor.run(req) { [weak self, weak c] result in
      guard let self else { return }
      self.q.async {
        self.inFlight -= 1
        let ms = (DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        let line: Data
        switch result {
        case let .finished(o):
          self.log("osa.run ms=\(ms) code=\(o.code.map(String.init) ?? "null") killed=\(o.killed)")
          line = HostWire.osaResultLine(reqId: reqId, outcome: o)
        case let .spawnFailed(cls):
          self.log("osa.spawn-failed \(cls)")
          line = HostWire.failureLine(reqId: reqId, error: "spawn-failed")
        }
        guard let c, !c.closed, self.conn === c else { self.log("osa.result-dropped (rozłączony)"); return }
        _ = self.send(line, on: c)
      }
    }
  }

  private func startHeartbeat(_ c: Connection) {
    stopHeartbeat()
    sendFacts(c)
    let t = DispatchSource.makeTimerSource(queue: q)
    let ms = config.timing.heartbeatMs
    t.schedule(deadline: .now() + .milliseconds(ms), repeating: .milliseconds(ms))
    t.setEventHandler { [weak self, weak c] in
      guard let self, let c, !c.closed, self.conn === c, c.ready else { return }
      self.sendFacts(c)
    }
    heartbeat = t
    t.resume()
  }

  private func stopHeartbeat() {
    heartbeat?.cancel()
    heartbeat = nil
  }

  private func sendFacts(_ c: Connection) {
    factsSeq += 1
    _ = send(HostWire.factsLine(seq: factsSeq), on: c)
  }

  /// Zapis całej ramki (blokujący, z `SO_SNDTIMEO`); błąd = zamknięcie połączenia.
  @discardableResult
  private func send(_ data: Data, on c: Connection) -> Bool {
    guard !c.closed else { return false }
    if HostLinkClient.writeAll(c.fd, data) { return true }
    log("host.write-failed")
    closeConnection(c, reason: .writeFailed)
    return false
  }

  // MARK: gniazdo (POSIX)

  /// `socket(AF_UNIX)` + `SO_NOSIGPIPE` + `SO_SNDTIMEO` + `connect`; błąd = klasa (`errno`), bez ścieżki.
  static func openSocket(path: String, sendTimeoutMs: Int) -> Result<Int32, ConnectError> {
    let bytes = Array(path.utf8)
    var addr = sockaddr_un()
    guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
      return .failure(ConnectError("path-too-long"))
    }
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return .failure(ConnectError("socket#\(errno)")) }
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var tv = timeval(tv_sec: sendTimeoutMs / 1000, tv_usec: Int32((sendTimeoutMs % 1000) * 1000))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { p in
      p.copyBytes(from: bytes)
      p[bytes.count] = 0
    }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let r = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard r == 0 else {
      let e = errno
      Darwin.close(fd)
      return .failure(ConnectError("connect#\(e)"))
    }
    return .success(fd)
  }

  public struct ConnectError: Error, Equatable, CustomStringConvertible {
    public let cls: String
    init(_ cls: String) { self.cls = cls }
    public var description: String { cls }
  }

  /// pid procesu po drugiej stronie połączonego gniazda uniksowego (`LOCAL_PEERPID`); nil = błąd.
  public static func peerPID(fd: Int32) -> Int32? {
    var pid: pid_t = 0
    var len = socklen_t(MemoryLayout<pid_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else { return nil }
    return pid
  }

  static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress else { return true }
      var off = 0
      while off < raw.count {
        let n = Darwin.write(fd, base + off, raw.count - off)
        if n > 0 { off += n; continue }
        if n < 0 && errno == EINTR { continue }
        return false
      }
      return true
    }
  }

  /// Kod z ramki `error` do logu: tylko `[a-z-]{1,32}`, inaczej „?” (treść od demona, ale bez zaufania do długości).
  static func safeCode(_ s: String) -> String {
    let b = Array(s.utf8)
    return (1...32).contains(b.count) && b.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }) ? s : "?"
  }
}

// MARK: - wykonawca osascript

/// `osascript` (albo atrapa w testach) jako proces potomny aplikacji: argv dokładnie od demona, bez powłoki, stdin
/// = /dev/null, env aplikacji. Limit czasu → SIGKILL (`killed: true`, `code: nil`); stdout ponad `maxStdoutBytes` albo
/// stderr ponad `maxStderrBytes` → SIGKILL i `killed: true` (jak `maxBuffer` w `execFile` demona: wynik niepełny nie
/// może udawać sukcesu). Wynik po wyjściu procesu i końcu obu rur, najpóźniej `drainMs` po wyjściu (wnuk trzymający
/// rurę nie blokuje odpowiedzi).
public final class ProcessOsaExecutor: OsaExecuting, @unchecked Sendable {
  public let executable: String
  public let maxStdoutBytes: Int
  public let maxStderrBytes: Int
  public let drainMs: Int

  private let lock = NSLock()
  private var running: [ObjectIdentifier: Run] = [:]

  public init(executable: String, maxStdoutBytes: Int = 512 * 1024, maxStderrBytes: Int = 64 * 1024, drainMs: Int = 300) {
    self.executable = executable
    self.maxStdoutBytes = maxStdoutBytes
    self.maxStderrBytes = maxStderrBytes
    self.drainMs = drainMs
  }

  /// Liczba trwających procesów.
  public var runningCount: Int { lock.lock(); defer { lock.unlock() }; return running.count }

  private final class Run {
    let process = Process()
    let lock = NSLock()
    var stdout = Data()
    var stderr = Data()
    var outEOF = false
    var errEOF = false
    var exited = false
    var killed = false
    var done = false
    var pid: Int32 = 0
  }

  public func run(_ request: OsaRequest, completion: @escaping (OsaRunResult) -> Void) {
    let r = Run()
    let p = r.process
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = request.argv
    p.standardInput = FileHandle.nullDevice
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    let outR = out.fileHandleForReading, errR = err.fileHandleForReading
    let key = ObjectIdentifier(r)

    func finish() {
      // Pod r.lock.
      guard !r.done else { return }
      r.done = true
      outR.readabilityHandler = nil
      errR.readabilityHandler = nil
      try? outR.close()
      try? errR.close()
      p.terminationHandler = nil                         // bez cyklu Process → blok → Run → Process
      lock.lock(); running[key] = nil; lock.unlock()
      let byKill = p.terminationReason == .uncaughtSignal && p.terminationStatus == SIGKILL
      let code: Int32? = p.terminationReason == .exit ? p.terminationStatus : nil
      let o = OsaOutcome(stdout: String(decoding: r.stdout, as: UTF8.self), stderr: String(decoding: r.stderr, as: UTF8.self),
                         code: code, killed: r.killed || byKill)
      DispatchQueue.global(qos: .userInitiated).async { completion(.finished(o)) }
    }
    func kill9() {
      // Pod r.lock: tylko żywe dziecko (pid > 1, nie my), raz.
      guard !r.exited, !r.killed, signalAllowed(r.pid) else { return }
      r.killed = true
      Darwin.kill(r.pid, SIGKILL)
    }
    func reader(_ h: FileHandle, stdout isOut: Bool) {
      h.readabilityHandler = { [maxStdoutBytes, maxStderrBytes] h in
        let d = h.availableData
        r.lock.lock(); defer { r.lock.unlock() }
        guard !r.done else { return }
        if d.isEmpty {
          if isOut { r.outEOF = true } else { r.errEOF = true }
          h.readabilityHandler = nil
          if r.exited && r.outEOF && r.errEOF { finish() }
          return
        }
        let cap = isOut ? maxStdoutBytes : maxStderrBytes
        let have = isOut ? r.stdout.count : r.stderr.count
        let room = max(0, cap - have)
        if d.count > room {
          if isOut { r.stdout.append(d.prefix(room)) } else { r.stderr.append(d.prefix(room)) }
          kill9()
        } else if isOut {
          r.stdout.append(d)
        } else {
          r.stderr.append(d)
        }
      }
    }

    p.terminationHandler = { [drainMs] _ in
      r.lock.lock(); defer { r.lock.unlock() }
      r.exited = true
      if r.outEOF && r.errEOF { finish(); return }
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(drainMs)) {
        r.lock.lock(); defer { r.lock.unlock() }
        finish()
      }
    }
    reader(outR, stdout: true)
    reader(errR, stdout: false)
    r.lock.lock()
    do {
      try p.run()
    } catch {
      r.done = true
      r.lock.unlock()
      outR.readabilityHandler = nil
      errR.readabilityHandler = nil
      try? outR.close()
      try? errR.close()
      try? out.fileHandleForWriting.close()
      try? err.fileHandleForWriting.close()
      let cls = errorClass(error)
      DispatchQueue.global(qos: .userInitiated).async { completion(.spawnFailed(cls)) }
      return
    }
    r.pid = p.processIdentifier
    lock.lock(); running[key] = r; lock.unlock()
    r.lock.unlock()
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(max(1, request.timeoutMs))) {
      r.lock.lock(); defer { r.lock.unlock() }
      if !r.done { kill9() }
    }
  }

  public func killAll() {
    lock.lock()
    let all = Array(running.values)
    lock.unlock()
    for r in all {
      r.lock.lock()
      if !r.exited, !r.killed, signalAllowed(r.pid) {
        r.killed = true
        Darwin.kill(r.pid, SIGKILL)
      }
      r.lock.unlock()
    }
  }
}
