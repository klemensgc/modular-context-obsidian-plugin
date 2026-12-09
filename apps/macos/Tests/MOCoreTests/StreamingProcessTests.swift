// Proces potomny z wyjściem na żywo (WP-ENABLER §9 E2) na nieszkodliwych skryptach w `/private/tmp/mo-enabler-e2-<pid>/`:
// kawałki przychodzą przed końcem procesu, kod wyjścia, anulowanie (SIGTERM), SIGKILL po czasie łaski, gdy skrypt
// ignoruje SIGTERM, limit czasu, wnuk w tej samej grupie procesów też ginie, limit rozmiaru, brak pliku, katalog
// roboczy i środowisko tylko z podanych zmiennych. Potem `SetupEngineClient` z atrapą silnika, która drukuje wzorcowy
// strumień: zdarzenia, reguła `end.exit` i rozjazd kodu. Prawdziwy `modularos-setup` nie jest uruchamiany nigdy.
import Darwin
import Foundation
@testable import MOCore
import Testing

/// Zbiera wynik `StreamingProcess` synchronicznie.
private final class Collected: @unchecked Sendable {
  let lock = NSLock()
  var out = Data()
  var err = Data()
  var chunks = 0
  var result: StreamingProcessResult?
  var firstChunkBeforeEnd = false
  let sem = DispatchSemaphore(value: 0)

  func chunk(_ c: StreamingChunk) {
    lock.lock(); defer { lock.unlock() }
    chunks += 1
    if result == nil { firstChunkBeforeEnd = true }
    switch c {
    case let .stdout(d): out.append(d)
    case let .stderr(d): err.append(d)
    }
  }
  func done(_ r: StreamingProcessResult) { lock.lock(); result = r; lock.unlock(); sem.signal() }
  func wait(_ s: Double = 15) -> StreamingProcessResult? {
    guard sem.wait(timeout: .now() + s) == .success else { return nil }
    lock.lock(); defer { lock.unlock() }
    return result
  }
  var stdout: String { lock.lock(); defer { lock.unlock() }; return String(decoding: out, as: UTF8.self) }
  var stderr: String { lock.lock(); defer { lock.unlock() }; return String(decoding: err, as: UTF8.self) }
}

private func script(_ dir: URL, _ name: String, _ body: String) throws -> String {
  let f = dir.appendingPathComponent(name)
  try Data(("#!/bin/bash\n" + body + "\n").utf8).write(to: f)
  chmod(f.path, 0o700)
  return f.path
}

private func spawn(_ exe: String, _ args: [String] = [], cwd: String, env: [String: String] = ["PATH": "/usr/bin:/bin"],
                   timeoutMs: Int = 10_000, maxOut: Int = 1 << 20, graceMs: Int = 3_000)
  -> (Collected, StreamingProcessHandle) {
  let c = Collected()
  let spec = StreamingProcessSpec(executable: exe, arguments: args, environment: env, cwd: cwd, timeoutMs: timeoutMs,
                                  maxStdoutBytes: maxOut, killGraceMs: graceMs)
  let h = StreamingProcess().start(spec, queue: DispatchQueue(label: "test.stream"),
                                   onChunk: { c.chunk($0) }, completion: { c.done($0) })
  return (c, h)
}

private func alive(_ pid: Int32) -> Bool { pid > 1 && Darwin.kill(pid, 0) == 0 }

/// Czeka (do `s` sekund), aż plik istnieje i ma treść.
private func waitForFile(_ path: String, _ s: Double = 5) -> String? {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if let t = try? String(contentsOfFile: path, encoding: .utf8), !t.isEmpty { return t }
    usleep(20_000)
  }
  return nil
}

@Suite(.serialized) struct StreamingProcessTests {
  @Test func wyjscieNaZywoIKod() throws {
    let dir = setupTempDir("sp")
    defer { removeTempDir(dir) }
    let s = try script(dir, "s.sh", """
    echo "one"
    echo "err line" >&2
    sleep 0.3
    printf 'two %s\\n' "$1"
    pwd
    echo "env:${SECRET:-none}:${PATH}"
    exit 7
    """)
    let (c, h) = spawn(s, ["arg with 'quote' $(x)"], cwd: dir.path)
    #expect(h.pid > 0)
    let r = try #require(c.wait())
    #expect(r.termination == .exited(7))
    #expect(!r.killed)
    #expect(c.stdout == "one\ntwo arg with 'quote' $(x)\n\(dir.path)\nenv:none:/usr/bin:/bin\n")
    #expect(c.stderr == "err line\n")
    #expect(c.firstChunkBeforeEnd)
    #expect(r.elapsedMs >= 250)
  }

  @Test func anulowanieSIGTERM() throws {
    let dir = setupTempDir("sp")
    defer { removeTempDir(dir) }
    let s = try script(dir, "s.sh", "echo started\nsleep 30")
    let (c, h) = spawn(s, cwd: dir.path)
    #expect(czekajAz { c.stdout.contains("started") })
    let t0 = Date()
    h.cancel()
    h.cancel()                                                        // powtórzenie nic nie psuje
    let r = try #require(c.wait())
    #expect(r.termination == .failed(.cancelled))
    #expect(Date().timeIntervalSince(t0) < 2.5)                       // SIGTERM wystarczył, bez czekania na SIGKILL
  }

  @Test func sigkillPoCzasieLaski() throws {
    let dir = setupTempDir("sp")
    defer { removeTempDir(dir) }
    let s = try script(dir, "s.sh", "trap '' TERM\necho started\nwhile true; do sleep 0.1; done")
    let (c, h) = spawn(s, cwd: dir.path, graceMs: 400)
    #expect(czekajAz { c.stdout.contains("started") })
    let t0 = Date()
    h.cancel()
    let r = try #require(c.wait())
    #expect(r.termination == .failed(.cancelled))
    #expect(r.killed)
    #expect(Date().timeIntervalSince(t0) >= 0.35)
  }

  @Test func limitCzasuIWnukWGrupie() throws {
    let dir = setupTempDir("sp")
    defer { removeTempDir(dir) }
    let pidFile = dir.appendingPathComponent("wnuk.pid").path
    let s = try script(dir, "s.sh", "sleep 30 &\necho $! > '\(pidFile)'\nwait")
    let (c, _) = spawn(s, cwd: dir.path, timeoutMs: 3_000)  // zapas na start bash przy pełnym obciążeniu testów
    let wnuk = Int32(try #require(waitForFile(pidFile)).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    #expect(alive(wnuk))
    let r = try #require(c.wait())
    #expect(r.termination == .failed(.timedOut))
    #expect(czekajAz { !alive(wnuk) })
  }

  @Test func limitRozmiaru() throws {
    let dir = setupTempDir("sp")
    defer { removeTempDir(dir) }
    let s = try script(dir, "s.sh", "while true; do echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; done")
    let (c, _) = spawn(s, cwd: dir.path, maxOut: 10_000)
    let r = try #require(c.wait())
    #expect(r.termination == .failed(.tooBig))
    #expect(r.killed)
    #expect(c.stdout.utf8.count == 10_000)
  }

  @Test func brakPlikuToBladStartu() throws {
    let (c, h) = spawn("/private/tmp/mo-enabler-e2-nie-ma/modularos-setup", cwd: "/private/tmp")
    let r = c.wait()
    #expect(r?.termination == .failed(.launchFailed(ENOENT)))
    #expect(h.pid == 0)
  }

  @Test func zakonczenieSygnalemSpozaNaszych() throws {
    let dir = setupTempDir("sp")
    defer { removeTempDir(dir) }
    let s = try script(dir, "s.sh", "kill -USR1 $$\nsleep 5")
    let (c, _) = spawn(s, cwd: dir.path)
    let r = try #require(c.wait())
    #expect(r.termination == .failed(.signaled(SIGUSR1)))
  }
}

/// Czeka do 5 s na warunek.
func czekajAz(_ s: Double = 5, _ cond: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if cond() { return true }
    usleep(20_000)
  }
  return cond()
}

// MARK: - klient silnika z atrapą

@Suite(.serialized) struct SetupEngineClientTests {
  private func client(_ exe: String, _ dir: URL) -> SetupEngineClient {
    SetupEngineClient(executable: exe,
                      environment: SetupEngineLocator.environment(from: ["HOME": dir.path, "MO_SETUP_ASSUME_TTY": "1",
                                                                         "MO_SETUP_SANDBOX_ONLY": "1",
                                                                         "MO_SETUP_ROOT": dir.path]),
                      cwd: dir.path, runner: StreamingProcess())
  }

  @Test func atrapaDrukujeA1() throws {
    let dir = setupTempDir("eng")
    defer { removeTempDir(dir) }
    let exe = try writeFakeEngine(in: dir, stream: SetupGolden.a1CheckBootstrap, exit: 3)
    let call = EngineCall()
    client(exe, dir).start(.check(.bootstrap, only: [.mac, .clt, .brew]), onEvent: { call.onEvent($0) },
                           completion: { call.finish($0, $1) })
    #expect(call.wait())
    #expect(call.events == SetupTranscript(output: SetupGolden.a1CheckBootstrap).events)
    guard case let .finished(end)? = call.outcome else { Issue.record("outcome \(String(describing: call.outcome))"); return }
    #expect(end.exit == 3)
    let argv = try String(contentsOf: dir.appendingPathComponent("argv"), encoding: .utf8)
    #expect(argv == "check\n--json\n--phase\nbootstrap\n--only\nmac,clt,brew\n")
    let env = try String(contentsOf: dir.appendingPathComponent("env"), encoding: .utf8)
    #expect(!env.contains("MO_SETUP_ASSUME_TTY"))
    #expect(env.contains("MO_SETUP_SANDBOX_ONLY=1"))
  }

  @Test func kodProcesuMusiRownacSieEndExit() throws {
    let dir = setupTempDir("eng")
    defer { removeTempDir(dir) }
    let exe = try writeFakeEngine(in: dir, stream: SetupGolden.a3FixClaudeLoginNoTTY, exit: 0)
    let call = EngineCall()
    client(exe, dir).start(.fix([.claudeLogin], dryRun: false), onEvent: { call.onEvent($0) },
                           completion: { call.finish($0, $1) })
    #expect(call.wait())
    #expect(call.outcome == .contract(.exitMismatch(json: 10, process: 0)))
    #expect(call.events.count == 6)
  }

  @Test func urwanyStrumienIZleWejscie() throws {
    let dir = setupTempDir("eng")
    defer { removeTempDir(dir) }
    let urwany = SetupGolden.a2FixBrewPathDry.split(separator: "\n").prefix(2).joined(separator: "\n") + "\n"
    let exe = try writeFakeEngine(in: dir, stream: urwany, exit: 0)
    let call = EngineCall()
    client(exe, dir).start(.fix([.brewPath], dryRun: true), onEvent: { call.onEvent($0) }, completion: { call.finish($0, $1) })
    #expect(call.wait())
    #expect(call.outcome == .contract(.missingEnd))
    let bad = EngineCall()
    let h = client(exe, dir).start(.fix([], dryRun: false), onEvent: { bad.onEvent($0) }, completion: { bad.finish($0, $1) })
    #expect(h == nil)
    #expect(bad.wait())
    #expect(bad.outcome == .invalid(.noSteps))
  }

  @Test func wywolanieBezJSON() throws {
    let dir = setupTempDir("eng")
    defer { removeTempDir(dir) }
    let exe = try writeFakeEngine(in: dir, stream: "1.0.0\n", exit: 0)
    let call = EngineCall()
    client(exe, dir).start(.version, onEvent: { call.onEvent($0) }, completion: { call.finish($0, $1) })
    #expect(call.wait())
    #expect(call.outcome == .plain(exit: 0, stdout: "1.0.0\n"))
  }

  @Test func atrapaWykonawcyBezProcesow() throws {
    // Wstrzykiwany wykonawca: zdarzenia z kawałków, wynik po nich.
    struct Fake: SetupProcessRunning {
      final class H: StreamingProcessHandle, @unchecked Sendable { func cancel() {}; var pid: Int32 { 0 } }
      func start(_ spec: StreamingProcessSpec, queue: DispatchQueue, onChunk: @escaping @Sendable (StreamingChunk) -> Void,
                 completion: @escaping @Sendable (StreamingProcessResult) -> Void) -> StreamingProcessHandle {
        let bytes = Array(SetupGolden.a2FixBrewPathDry.utf8)
        queue.async {
          var i = 0
          while i < bytes.count { onChunk(.stdout(Data(bytes[i..<min(i + 7, bytes.count)]))); i += 7 }
          onChunk(.stderr(Data("noise\n".utf8)))
          completion(StreamingProcessResult(termination: .exited(0), elapsedMs: 1, killed: false))
        }
        return H()
      }
    }
    let call = EngineCall()
    SetupEngineClient(executable: "/x", environment: [:], cwd: "/", runner: Fake())
      .start(.fix([.brewPath], dryRun: true), onEvent: { call.onEvent($0) }, completion: { call.finish($0, $1) })
    #expect(call.wait())
    #expect(call.events.count == 5)
    guard case let .finished(e)? = call.outcome else { Issue.record("outcome"); return }
    #expect(e.exit == 0)
    #expect(call.transcript.events == call.events)
  }

  @Test func limityCzasuWywolan() throws {
    #expect(SetupEngineClient.timeoutMs(.fix([.packages], dryRun: false)) == 3_600_000)
    #expect(SetupEngineClient.timeoutMs(.fix([.packages], dryRun: true)) == 60_000)
    #expect(SetupEngineClient.timeoutMs(.check(.all, only: [])) == 60_000)
  }
}
