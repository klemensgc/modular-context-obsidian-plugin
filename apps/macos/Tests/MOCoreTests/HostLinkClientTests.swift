// HostLinkClientTests (D3 v2 §4.7, §14.2–14.3; K0-04, K0-04b, K0-37, K0-40b; WP2-09): klient `host.sock` na atrapie
// gniazda — serwer uniksowy w procesie testu udaje demona (welcome, error, cmd, zbyt długa linia, cisza), więc
// `LOCAL_PEERPID` klienta to pid procesu testu. Wykonawca `osa` to atrapa w pamięci, a `ProcessOsaExecutor` idzie na
// atrapie `osascript` (skrypt `/bin/sh` w katalogu testu) — prawdziwego `/usr/bin/osascript` testy nie uruchamiają.
// Gniazda w krótkiej ścieżce `/private/tmp/mo-wp209-<pid>/…` (limit `sun_path` 103 B, K0-40b); każdy test sprząta
// tylko swój katalog. T-INT-5 (prawdziwy demon pod nadzorcą) tylko przy `MO_IT=1` + `MO_DOCKD` + `MO_NODE`.
// Czas (K0-40c/40e, WP2-09-deflake): asercje sprawdzają zachowanie, nie szybkość — oczekiwanie na skutek do 10 s,
// limity w testach treści ≥ 10 s, krótki limit tylko w teście samego limitu (wtedy „nie czekał”, bez górnego progu
// bliskiego limitowi). Stany przejściowe (`backoff` żyje 50–400 ms) czytane z historii `onStateChange`, nie
// próbkowane; wpisy logu, które klient robi po zamknięciu gniazda, czekane, nie zakładane po `eof`; wyniki atrapy
// wykonawcy wstrzymane do zwolnienia przez test (`FakeOsa.hold`), nie opóźnione o milisekundy.
import Foundation
import Testing
@testable import MOCore

// MARK: - pomocnicze

/// Katalog na gniazdo w krótkiej ścieżce (K0-40b).
func shortSocketDir(_ tag: String) throws -> URL {
  let d = URL(fileURLWithPath: "/private/tmp/mo-wp209-\(getpid())")
    .appendingPathComponent("\(tag)-\(UUID().uuidString.prefix(6).lowercased())")
  try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}

func removeShortSocketDir(_ d: URL) {
  try? FileManager.default.removeItem(at: d)
  rmdir(d.deletingLastPathComponent().path)                    // katalog procesu, gdy już pusty
}

final class LogSink: @unchecked Sendable {
  private let lock = NSLock()
  private var _lines: [String] = []
  func callAsFunction(_ s: String) { lock.lock(); _lines.append(s); lock.unlock() }
  var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
  func contains(_ s: String) -> Bool { lines.contains { $0.contains(s) } }
}

/// Połączenie przyjęte przez atrapę demona: linie od klienta, EOF, wysyłka do klienta.
final class FakeHostConn: @unchecked Sendable {
  let fd: Int32
  private let lock = NSLock()
  private var _lines: [String] = []
  private var _eof = false
  private var fdClosed = false

  init(fd: Int32) {
    self.fd = fd
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let t = Thread { [self] in
      var pending = Data()
      var buf = [UInt8](repeating: 0, count: 65536)
      while true {
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { break }
        pending.append(contentsOf: buf[0..<n])
        while let nl = pending.firstIndex(of: 0x0A) {
          let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
          pending = Data(pending[pending.index(after: nl)...])
          lock.lock(); _lines.append(line); lock.unlock()
        }
      }
      lock.lock(); _eof = true; fdClosed = true; lock.unlock()
      Darwin.close(fd)
    }
    t.start()
  }

  var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
  var eof: Bool { lock.lock(); defer { lock.unlock() }; return _eof }
  var frames: [[String: Any]] { lines.compactMap { jsonObject(Data($0.utf8)) } }
  func frames(_ t: String) -> [[String: Any]] { frames.filter { $0["t"] as? String == t } }
  func result(_ reqId: String) -> [String: Any]? { frames("result").first { $0["reqId"] as? String == reqId } }

  @discardableResult
  func send(_ s: String) -> Bool { sendRaw(Data((s + "\n").utf8)) }

  @discardableResult
  func sendRaw(_ d: Data) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !fdClosed else { return false }
    return HostLinkClient.writeAll(fd, d)
  }

  func sendWelcome(protocolVersion: Int = 1, id: String = "d1", port: Int = 47999) {
    send(#"{"t":"welcome","protocol":\#(protocolVersion),"daemonInstanceId":"\#(id)","httpPort":\#(port)}"#)
  }

  /// Zamknięcie po stronie demona (wątek czytający zamyka deskryptor).
  func close() {
    lock.lock(); defer { lock.unlock() }
    if !fdClosed { shutdown(fd, SHUT_RDWR) }
  }
}

/// Atrapa demona: gniazdo uniksowe nasłuchujące w procesie testu.
final class FakeHostDaemon: @unchecked Sendable {
  let path: String
  private let fd: Int32
  private let lock = NSLock()
  private var _conns: [FakeHostConn] = []
  private var _stopped = false
  private let done = DispatchSemaphore(value: 0)

  init(path: String) throws {
    self.path = path
    fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    precondition(bytes.count < MemoryLayout.size(ofValue: addr.sun_path), "ścieżka gniazda za długa")
    withUnsafeMutableBytes(of: &addr.sun_path) { p in p.copyBytes(from: bytes); p[bytes.count] = 0 }
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    unlink(path)
    let ok = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
    }
    guard ok, listen(fd, 16) == 0 else { Darwin.close(fd); throw POSIXError(.EADDRINUSE) }
    let t = Thread { [self] in
      while !stopped {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&p, 1, 20) > 0 else { continue }
        let c = accept(fd, nil, nil)
        if c >= 0 { let conn = FakeHostConn(fd: c); lock.lock(); _conns.append(conn); lock.unlock() }
      }
      Darwin.close(fd)
      done.signal()
    }
    t.start()
  }

  private var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }
  var connections: [FakeHostConn] { lock.lock(); defer { lock.unlock() }; return _conns }

  func connection(_ i: Int, waitMs: Int = 10_000) -> FakeHostConn? {
    waitUntil(waitMs) { connections.count > i }
    let c = connections
    return c.count > i ? c[i] : nil
  }

  func stop() {
    lock.lock(); _stopped = true; let all = _conns; lock.unlock()
    _ = done.wait(timeout: .now() + 10)
    for c in all { c.close() }
    unlink(path)
  }
}

/// Atrapa wykonawcy `osa` w pamięci. `hold()` wstrzymuje wyniki do `release()` — test „jeszcze trwają” / „wynik po
/// stopie” nie zależy od tego, czy sprawdzenie zdąży przed upływem opóźnienia (K0-40c).
final class FakeOsa: OsaExecuting, @unchecked Sendable {
  private let lock = NSLock()
  private var _calls: [OsaRequest] = []
  private var _result: OsaRunResult = .finished(OsaOutcome(stdout: "ok\n", stderr: "", code: 0, killed: false))
  private var _killAll = 0
  private var _hold = false
  private var _held: [(OsaRunResult, (OsaRunResult) -> Void)] = []

  var calls: [OsaRequest] { lock.lock(); defer { lock.unlock() }; return _calls }
  var killAllCount: Int { lock.lock(); defer { lock.unlock() }; return _killAll }
  var result: OsaRunResult {
    get { lock.lock(); defer { lock.unlock() }; return _result }
    set { lock.lock(); _result = newValue; lock.unlock() }
  }

  func run(_ request: OsaRequest, completion: @escaping (OsaRunResult) -> Void) {
    lock.lock(); _calls.append(request); let r = _result
    if _hold { _held.append((r, completion)); lock.unlock(); return }
    lock.unlock()
    DispatchQueue.global().async { completion(r) }
  }

  /// Kolejne `run` czekają z wynikiem na `release()`.
  func hold() { lock.lock(); _hold = true; lock.unlock() }

  /// Oddaje wstrzymane wyniki (w kolejności wywołań) i wyłącza wstrzymanie.
  func release() {
    lock.lock(); _hold = false; let held = _held; _held = []; lock.unlock()
    for (r, c) in held { DispatchQueue.global().async { c(r) } }
  }

  func killAll() { lock.lock(); _killAll += 1; lock.unlock() }
}

/// Zegary testów. `welcomeMs` i `sendTimeoutMs` 10 s: testy wysyłają `welcome` po swoich krokach i nie mogą się
/// ścigać z limitem klienta pod obciążeniem (K0-40c); limit `welcome` sprawdza osobno `welcomeNiePrzyszlo…` (400 ms).
/// Heartbeat 100 ms i backoff 50/100/200 ms zostają — wartości kroków czytane z historii stanów.
let fastHostTiming = HostLinkTiming(welcomeMs: 10_000, heartbeatMs: 100, backoffMs: [50, 100, 200], sendTimeoutMs: 10_000)

/// Zestaw testu: katalog, atrapa demona, token, klient.
final class HostLinkRig {
  let dir: URL
  let daemon: FakeHostDaemon
  let osa = FakeOsa()
  let log = LogSink()
  let instanceId = HostWire.newInstanceId()
  /// Historia stanów klienta (`onStateChange`, od startu).
  let states = LockedList<HostLinkState>()
  private(set) var client: HostLinkClient!

  init(_ tag: String, token: String? = "tok-123\n", peer: @escaping () -> Int32? = { getpid() },
       timing: HostLinkTiming = fastHostTiming, maxConcurrentOsa: Int = 8) throws {
    dir = try shortSocketDir(tag)
    daemon = try FakeHostDaemon(path: dir.appendingPathComponent("host.sock").path)
    if let token { try Data(token.utf8).write(to: dir.appendingPathComponent("host.token")) }
    let sink = log
    client = HostLinkClient(
      config: .init(socketPath: daemon.path, tokenPath: dir.appendingPathComponent("host.token").path,
                    instanceId: instanceId, timing: timing, maxConcurrentOsa: maxConcurrentOsa),
      expectedPeerPID: peer, executor: osa, log: { sink($0) })
    let st = states
    client.onStateChange = { st.append($0) }
  }

  /// Stan widziany w historii w ciągu `waitMs` (stany przejściowe pod obciążeniem bywają przegapione przy próbkowaniu).
  func saw(_ waitMs: Int = 10_000, _ pred: @escaping (HostLinkState) -> Bool) -> Bool {
    waitUntil(waitMs) { states.items.contains(where: pred) } != nil
  }

  /// Kolejne stany `backoff` z historii.
  var backoffs: [HostLinkState] { states.items.filter { if case .backoff = $0 { return true }; return false } }

  /// Start, pierwsze połączenie z hello i (domyślnie) welcome → `ready`.
  func connectReady(welcome: Bool = true) throws -> FakeHostConn {
    client.start()
    let c = try #require(daemon.connection(0))
    #expect(waitUntil(10_000) { c.frames("hello").count == 1 } != nil, "brak hello")
    if welcome {
      c.sendWelcome()
      #expect(waitUntil(10_000) { client.state.isReady } != nil, "brak ready: \(client.state)")
    }
    return c
  }

  func cleanup() {
    osa.release()
    let sem = DispatchSemaphore(value: 0)
    client.stop { sem.signal() }
    _ = sem.wait(timeout: .now() + 10)
    daemon.stop()
    removeShortSocketDir(dir)
  }
}

private func cmd(_ reqId: String, _ op: String, _ args: [String: Any] = [:]) -> String {
  jsonLine(["t": "cmd", "reqId": reqId, "op": op, "args": args])
}

private func boolValue(_ v: Any?) -> Bool? {
  guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
  return n.boolValue
}

// MARK: - klient na atrapie gniazda

@Suite(.serialized) struct HostLinkClientTests {
  @Test func helloZTokenemPotemFactsZPustaListaCoHeartbeat() throws {
    let rig = try HostLinkRig("hello")
    defer { rig.cleanup() }
    rig.client.start()
    let c = try #require(rig.daemon.connection(0))
    #expect(waitUntil(10_000) { c.lines.count >= 1 } != nil)
    let hello = try #require(c.frames.first)
    #expect(Set(hello.keys) == ["t", "protocol", "token", "hostId", "app", "pid", "vaultPath", "instanceId"])
    #expect(hello["t"] as? String == "hello" && (hello["protocol"] as? NSNumber)?.intValue == 1)
    #expect(hello["token"] as? String == "tok-123")                                   // przycięty jak `.trim()`
    #expect(hello["app"] as? String == "moduleone")
    #expect(hello["hostId"] as? String == "moduleone-" + rig.instanceId)
    #expect(hello["instanceId"] as? String == rig.instanceId)
    #expect((hello["pid"] as? NSNumber)?.int32Value == getpid())
    #expect(hello["vaultPath"] is NSNull)
    #expect(waitUntil(10_000) { rig.client.state == .helloSent } != nil)
    // Przed welcome: żadnych faktów (nieobecność; `welcomeMs` 10 s, więc pauza nie kończy połączenia).
    usleep(250_000)
    #expect(c.frames("facts").isEmpty)
    c.sendWelcome(id: "dmn1", port: 47999)
    #expect(waitUntil(10_000) { rig.client.state == .ready(daemonInstanceId: "dmn1", httpPort: 47999) } != nil)
    // facts od razu i co heartbeatMs (100 ms): numery rosnące od 1, zawsze pusta lista terminali.
    #expect(waitUntil(10_000) { c.frames("facts").count >= 4 } != nil)
    let facts = c.frames("facts")
    let seqs = facts.compactMap { ($0["seq"] as? NSNumber)?.intValue }
    #expect(seqs.first == 1)
    #expect(zip(seqs, seqs.dropFirst()).allSatisfy { $0 + 1 == $1 })
    #expect(facts.allSatisfy { ($0["terminals"] as? [Any])?.isEmpty == true && Set($0.keys) == ["t", "seq", "terminals"] })
    #expect(rig.log.contains("host.ready port=47999"))
    #expect(rig.daemon.connections.count == 1)
  }

  @Test func faktyOdRazuPoWelcomeNieDopieroPoHeartbeat() throws {
    // Demon rozłącza po 15 s ciszy; pierwszy `facts` idzie od razu po `welcome`, nie po pierwszym heartbeacie.
    // Heartbeat 60 s: `facts` w ciągu 10 s może pochodzić tylko z wysyłki od razu (zachowanie, nie okno 1 s).
    let slow = HostLinkTiming(welcomeMs: 10_000, heartbeatMs: 60_000, backoffMs: [50], sendTimeoutMs: 10_000)
    let rig = try HostLinkRig("factsnow", timing: slow)
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    #expect(waitUntil(10_000) { c.frames("facts").count == 1 } != nil)
    usleep(300_000)
    #expect(c.frames("facts").count == 1)
    #expect((c.frames("facts").first?["seq"] as? NSNumber)?.intValue == 1)
  }

  @Test func backoffZerowanyPoWelcome() throws {
    // ≥ 2 nieudane połączenia (obcy peer: 50, 100 ms, dalej 200), potem poprawne → welcome → zamknięcie przez demona
    // → znów pierwszy krok (50 ms), nie ostatni.
    let allow = LockedBox<Bool>()
    let rig = try HostLinkRig("reset", peer: { allow.value == true ? getpid() : 1 })
    defer { rig.cleanup() }
    rig.client.start()
    #expect(waitUntil(10_000) { rig.daemon.connections.count >= 2 && rig.daemon.connections.allSatisfy { $0.eof } } != nil)
    allow.set(true)
    #expect(waitUntil(10_000) { rig.daemon.connections.contains { $0.frames("hello").count == 1 } } != nil)
    let c = try #require(rig.daemon.connections.first { $0.frames("hello").count == 1 })
    c.sendWelcome()
    #expect(waitUntil(10_000) { rig.client.state.isReady } != nil)
    c.close()
    // Pierwszy `backoff` po ostatnim `ready` z historii — w chwilowym stanie żyje 50 ms (potem `connecting`).
    func backoffAfterLastReady(_ all: [HostLinkState]) -> HostLinkState? {
      guard let lr = all.lastIndex(where: { $0.isReady }) else { return nil }
      return all[(lr + 1)...].first { if case .backoff = $0 { return true }; return false }
    }
    #expect(waitUntil(10_000) { backoffAfterLastReady(rig.states.items) != nil } != nil, "\(rig.states.items)")
    let all = rig.states.items
    let lastReady = try #require(all.lastIndex { $0.isReady })
    let before = all[..<lastReady].compactMap { s -> Int? in if case let .backoff(ms, _) = s { return ms }; return nil }
    #expect(before.count >= 2 && [100, 200].contains(before.last ?? 0), "\(before)")
    #expect(backoffAfterLastReady(all) == .backoff(ms: 50, reason: .closed), "\(all)")
  }

  @Test func osaWykonaneZArgvDemonaIWynikZTymSamymReqId() throws {
    let rig = try HostLinkRig("osa")
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    let argv = ["-e", "on run argv\ntell application \"Terminal\" to activate\nend run", "--", "a b", "zażółć", "-e"]
    c.send(cmd("17", "osa", ["argv": argv, "timeoutMs": 5000]))
    #expect(waitUntil(10_000) { c.result("17") != nil } != nil)
    #expect(rig.osa.calls == [OsaRequest(argv: argv, timeoutMs: 5000)])
    let r = try #require(c.result("17"))
    #expect(boolValue(r["ok"]) == true)
    let v = try #require(r["value"] as? [String: Any])
    #expect(v["stdout"] as? String == "ok\n" && v["stderr"] as? String == "")
    #expect((v["code"] as? NSNumber)?.intValue == 0 && boolValue(v["killed"]) == false)
    // Sygnał / limit czasu: code null, killed true.
    rig.osa.result = .finished(OsaOutcome(stdout: "", stderr: "", code: nil, killed: true))
    c.send(cmd("18", "osa", ["argv": ["-e", "delay 30"], "timeoutMs": 100]))
    #expect(waitUntil(10_000) { c.result("18") != nil } != nil)
    let k = try #require(c.result("18")?["value"] as? [String: Any])
    #expect(k["code"] is NSNull && boolValue(k["killed"]) == true)
    // Błąd uruchomienia → ok:false (demon: wynik null → NO_HOST), bez zmyślonego kodu.
    rig.osa.result = .spawnFailed("NSCocoaErrorDomain#4")
    c.send(cmd("19", "osa", ["argv": ["-e", "1"], "timeoutMs": 100]))
    #expect(waitUntil(10_000) { c.result("19") != nil } != nil)
    #expect(boolValue(c.result("19")?["ok"]) == false && c.result("19")?["error"] as? String == "spawn-failed")
    #expect(rig.log.contains("osa.run ms="))
  }

  @Test func resumeAttach404NieznaneUnsupportedZleOsaBezUruchomienia() throws {
    let rig = try HostLinkRig("imm")
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    c.send(cmd("1", "resume", ["sessionId": "abc", "cwd": "/tmp", "title": "x"]))
    c.send(cmd("2", "attach", ["sessionId": "abc", "shortId": "ab", "name": "n"]))
    c.send(cmd("3", "lines", ["termId": "obsidian:x:0:1", "n": 5]))
    c.send(cmd("4", "type", ["termId": "t", "text": "rm -rf", "mode": "nudge", "inputRev": 1, "ptyPid": 2]))
    c.send(cmd("5", "bogus"))
    c.send(cmd("6", "osa", ["argv": Array(repeating: "-e", count: 65), "timeoutMs": 100]))
    c.send(cmd("7", "osa", ["argv": ["-e", "1"], "timeoutMs": 10_001]))
    c.send(cmd("8", "osa", ["argv": ["/tmp/skrypt.scpt"], "timeoutMs": 100]))
    #expect(waitUntil(10_000) { (1...8).allSatisfy { c.result(String($0)) != nil } } != nil)
    for id in ["1", "2"] {
      let r = try #require(c.result(id))
      #expect(boolValue(r["ok"]) == true)
      let v = try #require(r["value"] as? [String: Any])
      #expect(boolValue(v["ok"]) == false && (v["status"] as? NSNumber)?.intValue == 404 && v["error"] as? String == "no terminal view")
    }
    for id in ["3", "4", "5"] {
      #expect(boolValue(c.result(id)?["ok"]) == false && c.result(id)?["error"] as? String == "unsupported", "\(id)")
    }
    #expect(c.result("6")?["error"] as? String == "bad-args:count")
    #expect(c.result("7")?["error"] as? String == "bad-args:timeout")
    #expect(c.result("8")?["error"] as? String == "bad-args:shape")
    #expect(rig.osa.calls.isEmpty)                                                     // nic nie uruchomiono
    #expect(rig.client.state.isReady)                                                  // połączenie żyje
  }

  @Test func poleceniaPrzedWelcomeIgnorowane() throws {
    let rig = try HostLinkRig("prewelcome")
    defer { rig.cleanup() }
    let c = try rig.connectReady(welcome: false)
    c.send(cmd("1", "osa", ["argv": ["-e", "1"], "timeoutMs": 100]))
    c.send(cmd("2", "resume"))
    usleep(200_000)
    c.sendWelcome()
    #expect(waitUntil(10_000) { rig.client.state.isReady } != nil)
    c.send(cmd("3", "resume"))
    #expect(waitUntil(10_000) { c.result("3") != nil } != nil)
    #expect(c.result("1") == nil && c.result("2") == nil)
    #expect(rig.osa.calls.isEmpty)
  }

  @Test func obcyPeerPidRozlaczaBezHelloIPonawia() throws {
    // Oczekiwany pid ≠ pid słuchacza (proces testu) — token nie może wyjść do obcego procesu.
    let rig = try HostLinkRig("peer", peer: { getpid() == 1 ? 2 : 1 })
    defer { rig.cleanup() }
    rig.client.start()
    let c0 = try #require(rig.daemon.connection(0))
    #expect(waitUntil(10_000) { c0.eof } != nil)
    #expect(c0.lines.isEmpty)
    // Klient zamyka gniazdo przed wpisem do logu — wpis czekany, nie zakładany po `eof`.
    #expect(waitUntil(10_000) { rig.log.contains("host.peer-mismatch peer=\(getpid()) oczekiwany=1") } != nil)
    // Ponowienia z backoffem (50, 100, 200 ms) — kolejne połączenia też bez jednej linii.
    #expect(rig.daemon.connection(2) != nil)
    #expect(rig.daemon.connections.allSatisfy { $0.lines.isEmpty })
    let reasons = rig.backoffs.compactMap { s -> HostLinkDropReason? in if case let .backoff(_, r) = s { return r }; return nil }
    #expect(reasons.count >= 2 && reasons.allSatisfy { $0 == .peerMismatch }, "\(reasons)")
    // Brak oczekiwanego pid (nadzorca nie w `running`) — tak samo.
    let rig2 = try HostLinkRig("peernil", peer: { nil })
    defer { rig2.cleanup() }
    rig2.client.start()
    let d0 = try #require(rig2.daemon.connection(0))
    #expect(waitUntil(10_000) { d0.eof } != nil)
    #expect(d0.lines.isEmpty)
    #expect(waitUntil(10_000) { rig2.log.contains("host.peer-mismatch peer=\(getpid()) oczekiwany=-") } != nil)
  }

  @Test func liniaPonadLimitRozlaczaIPonowneHello() throws {
    let rig = try HostLinkRig("longline")
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    // HOST_LINE_MAX_BYTES + 1 bez `\n` → rozłączenie (jak `line-too-long` w demonie).
    c.sendRaw(Data(repeating: 0x61, count: HostProtocol.lineMaxBytes + 1))
    #expect(waitUntil(10_000) { c.eof } != nil)
    #expect(rig.log.contains("host.line-too-long"))                                    // wpis przed `shutdown`
    let c1 = try #require(rig.daemon.connection(1))
    #expect(waitUntil(10_000) { c1.frames("hello").count == 1 } != nil)
    // Linia dokładnie na limicie (zły JSON, ignorowany) nie rozłącza.
    c1.sendWelcome()
    #expect(waitUntil(10_000) { rig.client.state.isReady } != nil)
    c1.sendRaw(Data(repeating: 0x61, count: HostProtocol.lineMaxBytes) + Data([0x0A]))
    c1.send(cmd("9", "resume"))
    #expect(waitUntil(10_000) { c1.result("9") != nil } != nil)
    #expect(!c1.eof && rig.daemon.connections.count == 2)
  }

  @Test func bladDemonaIProtokolRozlaczajaZBackoffem() throws {
    // Cztery kroki backoffu: „najdłuższy” (400 ms) różni się od kroku z licznika prób (100 ms po c1, 200 ms po c2),
    // więc historia stanów dowodzi wymuszenia najdłuższego kroku, a nie trafu licznika.
    let t = HostLinkTiming(welcomeMs: 10_000, heartbeatMs: 100, backoffMs: [50, 100, 200, 400], sendTimeoutMs: 10_000)
    let rig = try HostLinkRig("errors", timing: t)
    defer { rig.cleanup() }
    let c0 = try rig.connectReady()
    c0.send(#"{"t":"error","code":"replaced"}"#)
    #expect(waitUntil(10_000) { c0.eof } != nil)
    #expect(rig.log.contains("host.error replaced"))                                   // wpis przed zamknięciem
    // Po welcome licznik wyzerowany → pierwszy krok (50 ms), potem nowe hello. `host.close` idzie po `shutdown`.
    #expect(waitUntil(10_000) { rig.log.contains("host.close (daemon-error)") } != nil)
    #expect(rig.saw { $0 == .backoff(ms: 50, reason: .daemonError) }, "\(rig.states.items)")
    let c1 = try #require(rig.daemon.connection(1))
    #expect(waitUntil(10_000) { c1.frames("hello").count == 1 } != nil)
    // Inna wersja protokołu w welcome → rozłączenie i najdłuższy backoff.
    c1.sendWelcome(protocolVersion: 2)
    #expect(waitUntil(10_000) { c1.eof } != nil)
    #expect(rig.saw { $0 == .backoff(ms: 400, reason: .protocolMismatch) }, "\(rig.states.items)")
    let c2 = try #require(rig.daemon.connection(2))
    #expect(waitUntil(10_000) { c2.frames("hello").count == 1 } != nil)
    // error{protocol} przed welcome → też najdłuższy backoff.
    c2.send(#"{"t":"error","code":"protocol"}"#)
    #expect(rig.saw { $0 == .backoff(ms: 400, reason: .daemonError) }, "\(rig.states.items)")
    // Kod spoza [a-z-] nie trafia do logu dosłownie.
    let c3 = try #require(rig.daemon.connection(3))
    #expect(waitUntil(10_000) { c3.frames("hello").count == 1 } != nil)
    c3.send(#"{"t":"error","code":"Zły kod z treścią"}"#)
    #expect(waitUntil(10_000) { c3.eof } != nil)
    #expect(rig.log.contains("host.error ?") && !rig.log.contains("treścią"))
    // Cała sekwencja kroków w kolejności (c3: zwykły krok z licznika = ostatni, 400 ms).
    #expect(waitUntil(10_000) { rig.backoffs.count >= 4 } != nil)
    #expect(Array(rig.backoffs.prefix(4)) == [.backoff(ms: 50, reason: .daemonError), .backoff(ms: 400, reason: .protocolMismatch),
                                              .backoff(ms: 400, reason: .daemonError), .backoff(ms: 400, reason: .daemonError)],
            "\(rig.backoffs)")
  }

  @Test func zamkniecieOdDemonaToPonowneHelloZTymSamymHostId() throws {
    let rig = try HostLinkRig("reconnect")
    defer { rig.cleanup() }
    let c0 = try rig.connectReady()
    c0.close()
    let c1 = try #require(rig.daemon.connection(1))
    #expect(waitUntil(10_000) { c1.frames("hello").count == 1 } != nil)
    #expect(c0.frames("hello").first?["hostId"] as? String == c1.frames("hello").first?["hostId"] as? String)
    // Oba wpisy poprzedzają `hello` na c1 (zamknięcie → ponowienie → connect → hello), więc bez czekania.
    #expect(rig.log.contains("host.close (closed)") && rig.log.contains("host.connect peer=\(getpid())"))
    c1.sendWelcome()
    #expect(waitUntil(10_000) { rig.client.state.isReady } != nil)
    // Fakty po nowym połączeniu dalej rosną (licznik klienta, nie połączenia).
    #expect(waitUntil(10_000) { !c1.frames("facts").isEmpty } != nil)
    let last0 = c0.frames("facts").compactMap { ($0["seq"] as? NSNumber)?.intValue }.max() ?? 0
    let first1 = c1.frames("facts").compactMap { ($0["seq"] as? NSNumber)?.intValue }.min() ?? 0
    #expect(first1 > last0)
  }

  @Test func welcomeNiePrzyszloRozlaczenieIPonowienie() throws {
    // Test samego limitu `welcome` (krótki, 400 ms): atrapa nigdy nie wysyła `welcome`, więc rozłączenie w ciągu
    // 10 s = klient nie czekał bez końca; dolna granica (nie przed limitem) mierzona od startu klienta, bo zegar
    // rusza po `hello` — obciążenie może ją tylko oddalić.
    let short = HostLinkTiming(welcomeMs: 400, heartbeatMs: 100, backoffMs: [50, 100, 200], sendTimeoutMs: 10_000)
    let rig = try HostLinkRig("nowelcome", timing: short)
    defer { rig.cleanup() }
    let t0 = Date()
    let c0 = try rig.connectReady(welcome: false)
    #expect(waitUntil(10_000) { c0.eof } != nil)
    let s = Date().timeIntervalSince(t0)
    #expect(s >= 0.35, "rozłączenie przed limitem welcome (\(s) s)")
    #expect(rig.log.contains("host.welcome-timeout 400 ms"))                           // wpis przed zamknięciem
    #expect(rig.saw { $0 == .backoff(ms: 50, reason: .welcomeTimeout) }, "\(rig.states.items)")
    #expect(rig.daemon.connection(1) != nil)
  }

  @Test func brakTokenuIGniazdaBezPolaczenia() throws {
    let rig = try HostLinkRig("notoken", token: nil)
    defer { rig.cleanup() }
    rig.client.start()
    #expect(rig.saw { if case .backoff(_, .tokenMissing) = $0 { return true }; return false })
    usleep(300_000)
    #expect(rig.daemon.connections.isEmpty)
    #expect(rig.log.contains("host.token"))
    // Token się pojawia (demon wstał) → połączenie przy kolejnym ponowieniu.
    try Data("abc\n".utf8).write(to: rig.dir.appendingPathComponent("host.token"))
    let c = try #require(rig.daemon.connection(0))
    #expect(waitUntil(10_000) { c.frames("hello").first?["token"] as? String == "abc" } != nil)
    // Brak gniazda (demon jeszcze nie słucha) → `connect`, bez ścieżki w logu.
    let dir = try shortSocketDir("nosock")
    defer { removeShortSocketDir(dir) }
    try Data("abc".utf8).write(to: dir.appendingPathComponent("host.token"))
    let log = LogSink()
    let client = HostLinkClient(config: .init(socketPath: dir.appendingPathComponent("host.sock").path,
                                              tokenPath: dir.appendingPathComponent("host.token").path,
                                              instanceId: "abc", timing: fastHostTiming),
                                expectedPeerPID: { getpid() }, executor: FakeOsa(), log: { log($0) })
    let states = LockedList<HostLinkState>()
    client.onStateChange = { states.append($0) }
    client.start()
    defer { client.stop() }
    #expect(waitUntil(10_000) {
      states.items.contains { if case .backoff(_, .connectFailed) = $0 { return true }; return false }
    } != nil)
    #expect(log.contains("host.connect connect#"))
    #expect(!log.lines.contains { $0.contains(dir.path) || $0.contains("host.sock") })
  }

  @Test func stopKonczyPonowieniaIGubiWynikiTrwajacychOsa() throws {
    let rig = try HostLinkRig("stop")
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    rig.osa.hold()                                                                     // `osa` trwa do zwolnienia
    c.send(cmd("1", "osa", ["argv": ["-e", "1"], "timeoutMs": 1000]))
    #expect(waitUntil(10_000) { rig.osa.calls.count == 1 } != nil)
    let sem = DispatchSemaphore(value: 0)
    rig.client.stop(killRunningOsa: true) { sem.signal() }
    #expect(sem.wait(timeout: .now() + 10) == .success)
    #expect(rig.client.state == .idle)
    #expect(rig.osa.killAllCount == 1)
    #expect(waitUntil(10_000) { c.eof } != nil)
    rig.osa.release()                                                                  // wynik przychodzi po stopie
    #expect(waitUntil(10_000) { rig.log.contains("osa.result-dropped") } != nil)
    usleep(300_000)                                                                    // > najdłuższy krok backoffu
    #expect(c.result("1") == nil)                                                      // wynik po stopie nie wychodzi
    #expect(rig.daemon.connections.count == 1)                                         // bez ponowień
    // Ponowny start po stopie — nowe połączenie.
    rig.client.start()
    #expect(rig.daemon.connection(1) != nil)
    // stop bez killRunningOsa nie zabija.
    let sem2 = DispatchSemaphore(value: 0)
    rig.client.stop { sem2.signal() }
    #expect(sem2.wait(timeout: .now() + 10) == .success)
    #expect(rig.osa.killAllCount == 1)
  }

  @Test func limitRownoleglychOsaToBusy() throws {
    let rig = try HostLinkRig("busy", maxConcurrentOsa: 2)
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    rig.osa.hold()                                                                     // 1 i 2 trwają do zwolnienia
    for id in ["1", "2", "3"] { c.send(cmd(id, "osa", ["argv": ["-e", id], "timeoutMs": 1000])) }
    #expect(waitUntil(10_000) { c.result("3") != nil } != nil)
    #expect(c.result("3")?["error"] as? String == "busy")
    #expect(c.result("1") == nil && c.result("2") == nil)                              // jeszcze trwają
    #expect(rig.osa.calls.count == 2)
    rig.osa.release()
    #expect(waitUntil(10_000) { c.result("1") != nil && c.result("2") != nil } != nil)
    #expect(boolValue(c.result("1")?["ok"]) == true && boolValue(c.result("2")?["ok"]) == true)
    #expect(rig.osa.calls.count == 2)
    // Po zwolnieniu miejsca kolejne przechodzi.
    c.send(cmd("4", "osa", ["argv": ["-e", "4"], "timeoutMs": 1000]))
    #expect(waitUntil(10_000) { boolValue(c.result("4")?["ok"]) == true } != nil)
  }

  @Test func logBezTokenuArgvIWyjscia() throws {
    let rig = try HostLinkRig("redact", token: "SEKRETNY-TOKEN-1234\n")
    defer { rig.cleanup() }
    let c = try rig.connectReady()
    rig.osa.result = .finished(OsaOutcome(stdout: "TAJNE-WYJSCIE", stderr: "TAJNY-BLAD", code: 1, killed: false))
    c.send(cmd("1", "osa", ["argv": ["-e", "TAJNY-SKRYPT", "--", "TAJNA-DANA"], "timeoutMs": 1000]))
    c.send(cmd("2", "osa", ["argv": ["TAJNY-PLIK"], "timeoutMs": 1000]))
    c.send(cmd("3", "resume", ["sessionId": "TAJNA-SESJA", "cwd": "/TAJNY/KATALOG"]))
    #expect(waitUntil(10_000) { c.result("1") != nil && c.result("2") != nil && c.result("3") != nil } != nil)
    let all = rig.log.lines.joined(separator: "\n")
    for secret in ["SEKRETNY-TOKEN", "TAJNE-WYJSCIE", "TAJNY-BLAD", "TAJNY-SKRYPT", "TAJNA-DANA", "TAJNY-PLIK", "TAJNA-SESJA", "TAJNY/KATALOG"] {
      #expect(!all.contains(secret), "\(secret) w logu")
    }
    #expect(all.contains("osa.run ms=") && all.contains("code=1 killed=false"))
    #expect(all.contains("host.cmd osa odrzucone (shape)") && all.contains("host.cmd open → 404"))
  }
}

// MARK: - wykonawca na atrapie osascript

/// Atrapa `osascript`: `/bin/sh` ze skryptem w katalogu testu. Tryb z drugiego argumentu (po `-e`): `sleep` (exec,
/// bez wnuka), `flood` (stdout bez końca), `wnuk` (`sleep 30 &` trzyma rury, sam kończy kodem 0), `fail` (błąd TCC
/// na stderr, kod 1), `sig` (SIGTERM do siebie), `stdin` (czyta stdin do EOF — z `/dev/null` od razu); inaczej argv
/// po NUL na stdout, „err” na stderr, kod 0. Tryby długie zapisują pid (`pid-<tryb>`) do sprawdzenia „brak wiszących
/// procesów” (`exec` zachowuje pid).
func writeOsascriptAtrapa(in dir: URL) throws -> String {
  let p = dir.appendingPathComponent("osascript-atrapa").path
  let d = dir.path
  try """
  #!/bin/sh
  case "$2" in
    sleep) echo $$ > '\(d)/pid-sleep'; exec /bin/sleep 30 ;;
    flood) echo $$ > '\(d)/pid-flood'; while :; do printf 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\\n'; done ;;
    wnuk) /bin/sleep 30 & echo $! > '\(d)/pid-wnuk'; printf 'x'; exit 0 ;;
    fail) printf 'execution error: Not authorized to send Apple events to Terminal. (-1743)\\n' >&2; exit 1 ;;
    sig) kill -TERM $$ ;;
    stdin) exec /bin/cat ;;
    *) printf '%s\\0' "$@"; printf 'err' >&2; exit 0 ;;
  esac
  """.write(toFile: p, atomically: true, encoding: .utf8)
  chmod(p, 0o755)
  return p
}

/// Jedno uruchomienie i czekanie na wynik. Domyślny limit 10 s (testy treści, K0-40c); czekanie dłuższe od limitu,
/// więc limit, który mimo to minie, daje czytelny wynik `killed`, nie brak wyniku.
private func runSync(_ e: ProcessOsaExecutor, _ argv: [String], timeoutMs: Int = 10_000, waitS: Int = 20) -> (OsaRunResult?, Int) {
  let sem = DispatchSemaphore(value: 0)
  let box = LockedBox<OsaRunResult>()
  let t0 = Date()
  e.run(OsaRequest(argv: argv, timeoutMs: timeoutMs)) { box.set($0); sem.signal() }
  _ = sem.wait(timeout: .now() + .seconds(waitS))
  return (box.value, Int(Date().timeIntervalSince(t0) * 1000))
}

/// pid zapisany przez atrapę (`pid-<tryb>`); nil, gdy go (jeszcze) nie ma — atrapa mogła zginąć przed zapisem.
private func atrapaPid(_ dir: URL, _ mode: String) -> Int32? {
  guard let s = try? String(contentsOf: dir.appendingPathComponent("pid-\(mode)"), encoding: .utf8),
        let p = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)), p > 1 else { return nil }
  return p
}

/// Nazwa procesu (`p_comm` z `sysctl`).
private func procName(_ pid: Int32) -> String? {
  var info = kinfo_proc()
  var size = MemoryLayout<kinfo_proc>.stride
  var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
  guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
  var comm = info.kp_proc.p_comm
  return withUnsafeBytes(of: &comm) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
}

/// Sprzątanie po porażce: dobija żywą atrapę — wyłącznie proces `sleep` (K0-40g). Pid z pliku atrapy mógł zostać
/// przydzielony w międzyczasie komuś innemu (recykling pidu), a powłoką (`sh`/`bash`/`zsh`) bywa terminal właściciela —
/// takiego procesu test nie zabija nigdy. Atrapy `sleep` i `wnuk` po `exec`/`&` są procesem `sleep`; atrapę `flood`
/// (pętla `sh`) kończy sam wykonawca (limit wyjścia, a w ostateczności limit czasu 30 s).
private func dobij(_ pid: Int32?) {
  guard let pid, pidAlive(pid), procName(pid) == "sleep" else { return }
  kill(pid, SIGKILL)
}

/// Brak wiszących procesów: atrapa znika ≤ 10 s po wyniku; inaczej porażka i dobicie.
private func expectGone(_ pid: Int32?, _ what: String) {
  guard let pid else { return }
  let gone = waitUntil(10_000) { !pidAlive(pid) } != nil
  #expect(gone, "\(what) \(pid) żyje po wyniku")
  if !gone { dobij(pid) }
}

final class LockedBox<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var _v: T?
  func set(_ v: T) { lock.lock(); _v = v; lock.unlock() }
  var value: T? { lock.lock(); defer { lock.unlock() }; return _v }
}

final class LockedList<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var _items: [T] = []
  func append(_ v: T) { lock.lock(); _items.append(v); lock.unlock() }
  var items: [T] { lock.lock(); defer { lock.unlock() }; return _items }
}

@Suite(.serialized) struct OsaExecutorTests {
  // Testy treści: limit 10 s i okno dopływu rur po wyjściu (`drainMs`) 10 s — oba to limity czasu, które pod
  // obciążeniem dawały `killed:true` albo stdout bez końcówki; wynik i tak idzie zaraz po EOF obu rur (atrapa
  // bez wnuków). Domyślne `drainMs` sprawdza `wnukTrzymajacyRureNieBlokujeWyniku`.
  @Test func argvDokladnieStdoutStderrKod() throws {
    let dir = try makeTempDir("osa-argv")
    defer { try? FileManager.default.removeItem(at: dir) }
    let e = ProcessOsaExecutor(executable: try writeOsascriptAtrapa(in: dir), drainMs: 10_000)
    let argv = ["-e", "echo", "--", "a b", "zażółć", "'\"$HOME`x`", "-x", "", "\n"]
    let (r, _) = runSync(e, argv)
    guard case let .finished(o)? = r else { Issue.record("brak wyniku: \(String(describing: r))"); return }
    var parts = o.stdout.components(separatedBy: "\0")
    #expect(parts.last == "")
    parts.removeLast()
    #expect(parts == argv)                                                             // bez powłoki, bez interpolacji
    #expect(o.stderr == "err" && o.code == 0 && !o.killed)
    #expect(e.runningCount == 0)
  }

  @Test func kodBleduIStderrBezZmian() throws {
    let dir = try makeTempDir("osa-fail")
    defer { try? FileManager.default.removeItem(at: dir) }
    let e = ProcessOsaExecutor(executable: try writeOsascriptAtrapa(in: dir), drainMs: 10_000)
    let (r, _) = runSync(e, ["-e", "fail"])
    #expect(r == .finished(OsaOutcome(stdout: "", stderr: "execution error: Not authorized to send Apple events to Terminal. (-1743)\n",
                                      code: 1, killed: false)))
    // Sygnał inny niż SIGKILL: code null, killed false.
    let (s, _) = runSync(e, ["-e", "sig"])
    #expect(s == .finished(OsaOutcome(stdout: "", stderr: "", code: nil, killed: false)))
    // stdin = /dev/null: `cat` kończy się sam kodem 0 (osascript nigdy nie czeka na wejście aplikacji). Dowodem jest
    // `killed:false` przy limicie 10 s — `cat` czekający na wejście zabiłby dopiero limit; próg czasu zbędny.
    let (i, _) = runSync(e, ["-e", "stdin"])
    #expect(i == .finished(OsaOutcome(stdout: "", stderr: "", code: 0, killed: false)))
    #expect(e.runningCount == 0)
  }

  // Test samego limitu (krótki, 300 ms) przy atrapie `sleep 30`: wynik `killed` przed końcem atrapy (< 20 s, czekanie
  // 25 s) = SIGKILL z limitu, nie wyjście atrapy; dolna granica (nie przed limitem) — obciążenie może ją tylko
  // oddalić; atrapa nie wisi. Pod dużym obciążeniem atrapa może zginąć przed zapisem pidu — wtedy dowodem jest sam
  // wynik (przychodzi po wyjściu procesu).
  @Test func limitCzasuToSIGKILL() throws {
    let dir = try makeTempDir("osa-timeout")
    defer { try? FileManager.default.removeItem(at: dir) }
    defer { dobij(atrapaPid(dir, "sleep")) }
    let e = ProcessOsaExecutor(executable: try writeOsascriptAtrapa(in: dir))
    let (r, ms) = runSync(e, ["-e", "sleep"], timeoutMs: 300, waitS: 25)
    #expect(r == .finished(OsaOutcome(stdout: "", stderr: "", code: nil, killed: true)))
    #expect(ms >= 280, "\(ms) ms — SIGKILL przed limitem")
    #expect(ms < 20_000, "\(ms) ms — czekał na atrapę zamiast limitu")
    #expect(e.runningCount == 0)
    expectGone(atrapaPid(dir, "sleep"), "atrapa po limicie")
  }

  // Limit wyjścia, nie limit czasu: limit czasu 30 s, wynik `killed` z dokładnie 4096 B wyraźnie przed nim (< 20 s,
  // czekanie 40 s) — bez SIGKILL przy przepełnieniu atrapę zabiłby dopiero limit czasu. Atrapa nie wisi.
  @Test func wyjsciePonadLimitToSIGKILLIUcietyStdout() throws {
    let dir = try makeTempDir("osa-flood")
    defer { try? FileManager.default.removeItem(at: dir) }
    defer { dobij(atrapaPid(dir, "flood")) }
    let e = ProcessOsaExecutor(executable: try writeOsascriptAtrapa(in: dir), maxStdoutBytes: 4096)
    let (r, ms) = runSync(e, ["-e", "flood"], timeoutMs: 30_000, waitS: 40)
    guard case let .finished(o)? = r else { Issue.record("brak wyniku"); return }
    #expect(o.killed && o.code == nil)
    #expect(o.stdout.utf8.count == 4096)
    #expect(ms < 20_000, "\(ms) ms — zabił limit czasu, nie limit wyjścia")
    #expect(e.runningCount == 0)
    expectGone(atrapaPid(dir, "flood"), "atrapa po przepełnieniu")
  }

  // Wnuk (`sleep 30 &`) trzyma rury otwarte po wyjściu atrapy: wynik po wyjściu procesu najpóźniej `drainMs`
  // (domyślne 300 ms), bez czekania na wnuka — asercja „nie czekał” (< 20 s), nie dokładny czas. Treść stdout
  // pominięta (w oknie 300 ms pod obciążeniem może nie dopłynąć). Wnuk nie jest dzieckiem wykonawcy — sprząta test.
  @Test func wnukTrzymajacyRureNieBlokujeWyniku() throws {
    let dir = try makeTempDir("osa-wnuk")
    defer { try? FileManager.default.removeItem(at: dir) }
    defer { dobij(atrapaPid(dir, "wnuk")) }
    let e = ProcessOsaExecutor(executable: try writeOsascriptAtrapa(in: dir))
    let (r, ms) = runSync(e, ["-e", "wnuk"], waitS: 25)
    guard case let .finished(o)? = r else { Issue.record("brak wyniku: \(String(describing: r))"); return }
    #expect(o.code == 0 && !o.killed)
    #expect(ms < 20_000, "\(ms) ms — czekał na wnuka trzymającego rurę")
    #expect(e.runningCount == 0)
    #expect(atrapaPid(dir, "wnuk") != nil)                                             // zapisany przed wyjściem
  }

  @Test func bladUruchomieniaIKillAll() throws {
    let dir = try makeTempDir("osa-spawn")
    defer { try? FileManager.default.removeItem(at: dir) }
    let missing = ProcessOsaExecutor(executable: dir.appendingPathComponent("nie-ma").path)
    let (r, _) = runSync(missing, ["-e", "1"])
    guard case .spawnFailed? = r else { Issue.record("oczekiwany spawnFailed: \(String(describing: r))"); return }
    // killAll zabija trwające (zamknięcie aplikacji). Limit czasu 60 s > czekanie 20 s > atrapa 30 s nie wchodzi
    // w grę: wynik w czekaniu może dać tylko killAll.
    let e = ProcessOsaExecutor(executable: try writeOsascriptAtrapa(in: dir))
    defer { dobij(atrapaPid(dir, "sleep")) }
    let sem = DispatchSemaphore(value: 0)
    let box = LockedBox<OsaRunResult>()
    e.run(OsaRequest(argv: ["-e", "sleep"], timeoutMs: 60_000)) { box.set($0); sem.signal() }
    #expect(e.runningCount == 1)                                                       // rejestracja przed powrotem
    // Warunek wstępny (nie zachowanie): atrapa wystartowała i zapisała pid.
    #expect(waitUntil(10_000) { atrapaPid(dir, "sleep") != nil } != nil)
    e.killAll()
    #expect(sem.wait(timeout: .now() + 20) == .success)
    #expect(box.value == .finished(OsaOutcome(stdout: "", stderr: "", code: nil, killed: true)))
    #expect(e.runningCount == 0)
    expectGone(atrapaPid(dir, "sleep"), "atrapa po killAll")
  }
}

// MARK: - T-INT-5 (prawdziwy demon; tylko MO_IT=1 + MO_DOCKD + MO_NODE)

@Suite(.serialized) struct HostLinkIntegrationTests {
  static var itEnabled: Bool { DaemonProcessTests.itEnabled }

  /// T-INT-5 (D3 v2 §14.3): `HostLink` łączy się z prawdziwym demonem pod nadzorcą (`MC_DOCK_SUPERVISOR=stdin`)
  /// w izolowanym katalogu (K0-37), `hello` przyjęte, `hosts` w `/api/health` = 1 także po ciszy dłuższej niż
  /// `idleMs` (fakty co 5 s), a `osa` od demona trafia do hosta. Wyzwalacz `osa`: sonda TCC doctora
  /// (`GET /api/health?probe=1&deep=1` → `probeTcc` → `hostOsaRunner`, D5 v2 §9.2) — `POST /api/resume` z D3 §14.3
  /// wymaga `bins.claude` ≠ null i transkryptu, czego izolacja K0-37 nie ma. Atrapa `osascript`: `MO_OSASCRIPT` albo
  /// skrypt testu (wypisuje „ok1”, zapisuje argv) — tylko w tym teście.
  @Test(.enabled(if: HostLinkIntegrationTests.itEnabled), .tags(.integration))
  func tInt5HostLinkZPrawdziwymDemonem() throws {
    let env = ProcessInfo.processInfo.environment
    let loc = try #require(DaemonLocation.development(env: env))
    let dir = try shortSocketDir("tint5")
    defer { removeShortSocketDir(dir) }
    try Data(#"{"bins":{"claude":null}}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))
    let argvFile = dir.appendingPathComponent("osa-argv.txt").path
    let osascript: String
    if let custom = env["MO_OSASCRIPT"], !custom.isEmpty {
      osascript = custom
    } else {
      osascript = dir.appendingPathComponent("osascript-tint5").path
      try """
      #!/bin/sh
      printf '%s\\0' "$@" > '\(argvFile)'
      printf 'ok1\\n'
      """.write(toFile: osascript, atomically: true, encoding: .utf8)
      chmod(osascript, 0o755)
    }
    let port = try freePort()
    #expect(port != DOCK_PORT_DEFAULT)
    let sup = try DaemonSupervisor(
      location: loc, loginEnv: ["HOME": dir.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"],
      extraEnv: ["HOME": dir.path, "MC_DOCK_DIR": dir.path, "MC_DOCK_PORT": String(port), "MC_DOCK_NOTIFY": "0",
                 "MC_DOCK_SYNC_TRIPWIRE": "1"],
      launcher: FoundationProcessLauncher(), health: URLSessionHealthClient(), inspector: SystemProcessInspector(),
      clock: DispatchSupervisorClock(label: "test.tint5"), timing: .standard, log: { _ in })
    defer {
      let sem = DispatchSemaphore(value: 0)
      sup.stop { sem.signal() }
      _ = sem.wait(timeout: .now() + .seconds(8))
    }
    sup.start()
    #expect(waitUntil(10_000) { if case .running = sup.state { return true }; return false } != nil, "running: \(sup.state)")
    let log = LogSink()
    let client = HostLinkClient(
      config: .init(socketPath: sup.paths.socket, tokenPath: sup.paths.token, instanceId: HostWire.newInstanceId()),
      expectedPeerPID: { [weak sup] in guard let sup, case .running = sup.state else { return nil }; return sup.childPID },
      executor: ProcessOsaExecutor(executable: osascript), log: { log($0) })
    client.start()
    defer { client.stop(killRunningOsa: true) }
    #expect(waitUntil(5000) { client.state.isReady } != nil, "hello nieprzyjęte: \(client.state) \(log.lines)")
    func health(_ query: String = "") -> [String: Any]? {
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/health\(query)")!, timeoutInterval: 30)
      req.setValue("1", forHTTPHeaderField: "X-MC-Dock")
      let box = LockedBox<Data>()
      let sem = DispatchSemaphore(value: 0)
      URLSession.shared.dataTask(with: req) { d, _, _ in if let d { box.set(d) }; sem.signal() }.resume()
      _ = sem.wait(timeout: .now() + 35)
      return box.value.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
    #expect(waitUntil(3000) { (health()?["hosts"] as? NSNumber)?.intValue == 1 } != nil)
    // osa: sonda TCC przez host → atrapa → `tcc.terminal = ok`.
    let probe = health("?probe=1&deep=1")?["probe"] as? [String: Any]
    #expect((probe?["tcc"] as? [String: Any])?["terminal"] as? String == "ok", "\(String(describing: probe))")
    #expect(log.contains("osa.run ms=") && log.contains("code=0 killed=false"))
    if env["MO_OSASCRIPT"] == nil {
      let argv = (try? String(contentsOfFile: argvFile, encoding: .utf8))?.components(separatedBy: "\0") ?? []
      #expect(argv.first == "-e" && argv.count >= 2, "\(argv)")                       // `packOsaArgs`: jeden -e
    }
    // Cisza dłuższa niż idleMs (15 s): fakty co 5 s trzymają połączenie.
    usleep(16_000_000)
    #expect(client.state.isReady)
    #expect((health()?["hosts"] as? NSNumber)?.intValue == 1)
    #expect(log.lines.filter { $0.hasPrefix("host.connect") }.count == 1)
  }
}
