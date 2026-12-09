// Proces potomny bez powłoki ze strumieniem stdout i stderr na żywo (WP-ENABLER §9 E2; wzór czytania rur:
// `ProcessOsaExecutor` w `HostLinkClient.swift`, `readabilityHandler`). Różnice wobec wzoru:
//   - `posix_spawn` zamiast `Process`: dziecko dostaje własną grupę procesów (`POSIX_SPAWN_SETPGROUP`), więc
//     anulowanie i limit czasu sięgają też wnuków (silnik → `brew` → `curl`); deskryptory aplikacji nie
//     przechodzą do dziecka (`POSIX_SPAWN_CLOEXEC_DEFAULT`), stdin = /dev/null;
//   - kawałki wyjścia idą do wołającego od razu (kolejka szeregowa, w kolejności), nie dopiero po końcu;
//   - anulowanie i limit czasu: SIGTERM do grupy, po `killGraceMs` (domyślnie 3 s) SIGKILL; wyjście ponad limit
//     rozmiaru: od razu SIGKILL (wynik niepełny nie może udawać sukcesu).
// Wynik po wyjściu procesu i końcu obu rur, najpóźniej `drainMs` po wyjściu (wnuk trzymający rurę nie blokuje).
// Protokół `SetupProcessRunning` pozwala podmienić wykonawcę w testach automatu; testy samego procesu używają
// nieszkodliwych skryptów w katalogu tymczasowym. Bez logu (wyjście silnika może nieść ścieżki osoby).
import Darwin
import Foundation

/// Co uruchomić.
public struct StreamingProcessSpec: Equatable, Sendable {
  public var executable: String
  public var arguments: [String]
  public var environment: [String: String]
  public var cwd: String
  public var timeoutMs: Int
  public var maxStdoutBytes: Int
  public var maxStderrBytes: Int
  public var killGraceMs: Int
  public var drainMs: Int

  public init(executable: String, arguments: [String], environment: [String: String], cwd: String,
              timeoutMs: Int, maxStdoutBytes: Int = 8 * 1024 * 1024, maxStderrBytes: Int = 1024 * 1024,
              killGraceMs: Int = 3_000, drainMs: Int = 300) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.cwd = cwd
    self.timeoutMs = timeoutMs
    self.maxStdoutBytes = maxStdoutBytes
    self.maxStderrBytes = maxStderrBytes
    self.killGraceMs = killGraceMs
    self.drainMs = drainMs
  }
}

public enum StreamingChunk: Equatable, Sendable {
  case stdout(Data)
  case stderr(Data)
}

/// Dlaczego proces nie dał zwykłego kodu wyjścia.
public enum StreamingProcessFailure: Error, Equatable, Sendable {
  /// Nie wystartował (`errno` z `posix_spawn`, np. ENOENT, EACCES).
  case launchFailed(Int32)
  /// Wołający przerwał (`cancel()`).
  case cancelled
  case timedOut
  /// stdout albo stderr ponad limit.
  case tooBig
  /// Zakończony sygnałem, o który nie prosiliśmy.
  case signaled(Int32)
}

public enum StreamingTermination: Equatable, Sendable {
  case exited(Int32)
  case failed(StreamingProcessFailure)
}

public struct StreamingProcessResult: Equatable, Sendable {
  public var termination: StreamingTermination
  public var elapsedMs: Int
  /// Do dziecka poszedł SIGKILL (po SIGTERM bez skutku albo po limicie rozmiaru).
  public var killed: Bool
}

/// Uchwyt biegnącego procesu.
public protocol StreamingProcessHandle: AnyObject, Sendable {
  /// SIGTERM do grupy, po czasie łaski SIGKILL. Wynik: `.failed(.cancelled)`. Powtórzenie nic nie robi.
  func cancel()
  /// PID dziecka (0 = nie wystartował).
  var pid: Int32 { get }
}

/// Wykonawca procesów (produkcja: `StreamingProcess`; testy automatu: atrapa).
public protocol SetupProcessRunning: Sendable {
  /// `onChunk` i `completion` są wołane na `queue`; `completion` zawsze jako ostatnie, dokładnie raz.
  func start(_ spec: StreamingProcessSpec, queue: DispatchQueue, onChunk: @escaping @Sendable (StreamingChunk) -> Void,
             completion: @escaping @Sendable (StreamingProcessResult) -> Void) -> StreamingProcessHandle
}

/// Produkcyjny wykonawca.
public struct StreamingProcess: SetupProcessRunning {
  public init() {}

  public func start(_ spec: StreamingProcessSpec, queue: DispatchQueue,
                    onChunk: @escaping @Sendable (StreamingChunk) -> Void,
                    completion: @escaping @Sendable (StreamingProcessResult) -> Void) -> StreamingProcessHandle {
    let run = StreamingRun(spec: spec, queue: queue, onChunk: onChunk, completion: completion)
    run.launch()
    return run
  }
}

/// Jeden przebieg. Cały stan pod `lock`; wywołania zwrotne tylko przez `queue`.
final class StreamingRun: StreamingProcessHandle, @unchecked Sendable {
  private let spec: StreamingProcessSpec
  private let queue: DispatchQueue
  private let onChunk: @Sendable (StreamingChunk) -> Void
  private let completion: @Sendable (StreamingProcessResult) -> Void
  private let lock = NSLock()
  private let started = DispatchTime.now()

  private var child: pid_t = 0
  private var outEOF = false
  private var errEOF = false
  private var exitStatus: Int32?
  private var reaped = false
  private var done = false
  private var outBytes = 0
  private var errBytes = 0
  /// Pierwsza przyczyna, dla której przerwaliśmy (wygrywa nad kodem wyjścia).
  private var stopReason: StreamingProcessFailure?
  private var killedHard = false
  private var outHandle: FileHandle?
  private var errHandle: FileHandle?

  init(spec: StreamingProcessSpec, queue: DispatchQueue, onChunk: @escaping @Sendable (StreamingChunk) -> Void,
       completion: @escaping @Sendable (StreamingProcessResult) -> Void) {
    self.spec = spec
    self.queue = queue
    self.onChunk = onChunk
    self.completion = completion
  }

  var pid: Int32 { lock.lock(); defer { lock.unlock() }; return child }

  func launch() {
    var outFds: [Int32] = [-1, -1], errFds: [Int32] = [-1, -1]
    guard pipe(&outFds) == 0 else { failLaunch(errno); return }
    guard pipe(&errFds) == 0 else { let e = errno; close(outFds[0]); close(outFds[1]); failLaunch(e); return }

    var fa: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    posix_spawn_file_actions_init(&fa)
    posix_spawnattr_init(&attr)
    defer { posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr) }
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&fa, outFds[1], 1)
    posix_spawn_file_actions_adddup2(&fa, errFds[1], 2)
    if !spec.cwd.isEmpty { posix_spawn_file_actions_addchdir_np(&fa, spec.cwd) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
                                          | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setpgroup(&attr, 0)
    var all = sigset_t(), none = sigset_t()
    sigfillset(&all)
    sigemptyset(&none)
    posix_spawnattr_setsigdefault(&attr, &all)
    posix_spawnattr_setsigmask(&attr, &none)

    let argv = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
    let envp = spec.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

    var p: pid_t = 0
    let rc = posix_spawn(&p, spec.executable, &fa, &attr, argv, envp)
    close(outFds[1])
    close(errFds[1])
    guard rc == 0 else { close(outFds[0]); close(errFds[0]); failLaunch(rc); return }

    let outH = FileHandle(fileDescriptor: outFds[0], closeOnDealloc: true)
    let errH = FileHandle(fileDescriptor: errFds[0], closeOnDealloc: true)
    lock.lock()
    child = p
    outHandle = outH
    errHandle = errH
    lock.unlock()
    attach(outH, stdout: true)
    attach(errH, stdout: false)

    // Czekanie na koniec w osobnym wątku (waitpid blokuje; `brew` potrafi biec kilkanaście minut).
    // Wątek trzyma przebieg do wyjścia dziecka (wynik przychodzi, nawet gdy wołający porzucił uchwyt).
    let t = Thread {
      var status: Int32 = 0
      var r: pid_t
      repeat { r = waitpid(p, &status, 0) } while r == -1 && errno == EINTR
      self.exited(status: r == p ? status : -1)
    }
    t.name = "modularos.setup.wait"
    t.start()

    let timeout = max(1, spec.timeoutMs)
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(timeout)) { [weak self] in
      self?.stop(.timedOut)
    }
  }

  func cancel() { stop(.cancelled) }

  // MARK: - wnętrze

  private func failLaunch(_ e: Int32) {
    lock.lock()
    done = true
    lock.unlock()
    let ms = elapsed()
    queue.async { [completion] in
      completion(StreamingProcessResult(termination: .failed(.launchFailed(e)), elapsedMs: ms, killed: false))
    }
  }

  private func attach(_ h: FileHandle, stdout isOut: Bool) {
    h.readabilityHandler = { [weak self] h in
      let d = h.availableData
      self?.read(d, stdout: isOut, handle: h)
    }
  }

  private func read(_ d: Data, stdout isOut: Bool, handle h: FileHandle) {
    lock.lock(); defer { lock.unlock() }
    guard !done else { h.readabilityHandler = nil; return }
    if d.isEmpty {
      h.readabilityHandler = nil
      if isOut { outEOF = true } else { errEOF = true }
      finishIfComplete()
      return
    }
    let cap = isOut ? spec.maxStdoutBytes : spec.maxStderrBytes
    let have = isOut ? outBytes : errBytes
    let room = max(0, cap - have)
    let piece = d.count > room ? d.prefix(room) : d
    if isOut { outBytes += piece.count } else { errBytes += piece.count }
    if !piece.isEmpty {
      let chunk: StreamingChunk = isOut ? .stdout(Data(piece)) : .stderr(Data(piece))
      queue.async { [onChunk] in onChunk(chunk) }
    }
    if d.count > room {
      if stopReason == nil { stopReason = .tooBig }
      killGroup(SIGKILL)
    }
  }

  private func exited(status: Int32) {
    lock.lock(); defer { lock.unlock() }
    reaped = true
    exitStatus = status
    if outEOF && errEOF { finishIfComplete(); return }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(max(1, spec.drainMs))) {
      self.lock.lock(); defer { self.lock.unlock() }
      self.outEOF = true
      self.errEOF = true
      self.finishIfComplete()
    }
  }

  /// SIGTERM teraz, SIGKILL po czasie łaski (gdy dalej żyje). Pierwsza przyczyna wygrywa.
  private func stop(_ why: StreamingProcessFailure) {
    lock.lock(); defer { lock.unlock() }
    guard !done, child > 0 else { return }
    if stopReason == nil { stopReason = why }
    killGroup(SIGTERM)
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(max(1, spec.killGraceMs))) { [weak self] in
      guard let self else { return }
      self.lock.lock(); defer { self.lock.unlock() }
      if !self.done { self.killGroup(SIGKILL) }
    }
  }

  /// Pod `lock`. Grupa procesów dziecka (pgid = pid); po zebraniu dziecka tylko do końca okna dopływu.
  private func killGroup(_ sig: Int32) {
    guard child > 1, child != getpid(), !done else { return }
    if sig == SIGKILL { killedHard = true }
    if Darwin.kill(-child, sig) != 0 && !reaped { Darwin.kill(child, sig) }
  }

  /// Pod `lock`.
  private func finishIfComplete() {
    guard !done, reaped, outEOF, errEOF else { return }
    // Wnuki, które przeżyły lidera i trzymają grupę, nie mają po co dalej żyć po naszym przerwaniu.
    if stopReason != nil { killGroup(SIGKILL) }
    done = true
    outHandle?.readabilityHandler = nil
    errHandle?.readabilityHandler = nil
    try? outHandle?.close()
    try? errHandle?.close()
    outHandle = nil
    errHandle = nil
    let term: StreamingTermination
    let st = exitStatus ?? -1
    if let why = stopReason {
      term = .failed(why)
    } else if st == -1 {
      term = .failed(.signaled(0))
    } else if (st & 0x7F) == 0 {
      term = .exited((st >> 8) & 0xFF)
    } else {
      term = .failed(.signaled(st & 0x7F))
    }
    let r = StreamingProcessResult(termination: term, elapsedMs: elapsed(), killed: killedHard)
    queue.async { [completion] in completion(r) }
  }

  private func elapsed() -> Int {
    Int((DispatchTime.now().uptimeNanoseconds &- started.uptimeNanoseconds) / 1_000_000)
  }
}
