// Klient komendanta (WP-DESKTOP DT-9; K0-58, K0-62, K0-84, R2): odpowiedzi wzorcowe (kształty z `commander.ts`,
// `dock-server.ts:833-1078`, `fixtures/api-spawn.json`) → modele; nagłówki i ciała żądań; 403 peer guarda → `noPermission`
// bez ponawiania, 403 zwykłym tekstem → `forbidden`; 409/410/429/503; limit długości z `capabilities.maxMessageChars`;
// spawn zawsze z `confirm:true`. T-INT-DT9 (tylko `MO_IT=1` + `MO_DOCKD` + `MO_NODE`): plan na piaskownicy demona
// (port ≠ 47823, atrapa plannera `claude` w katalogu tymczasowym).
import Foundation
import Testing
@testable import MOCore

/// Atrapa transportu: zapisuje żądania, odpowiada z kolejki (synchronicznie).
private final class FakePoster: DaemonPoster, @unchecked Sendable {
  struct Call { let path: String; let body: [String: Any]; let timeoutMs: Int }
  private let lock = NSLock()
  private var queue: [LocalHTTPResult]
  private(set) var calls: [Call] = []
  init(_ replies: [LocalHTTPResult]) { queue = replies }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    lock.lock()
    calls.append(Call(path: path, body: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:], timeoutMs: timeoutMs))
    let r = queue.isEmpty ? LocalHTTPResult.failed(timeout: false) : queue.removeFirst()
    lock.unlock()
    completion(r)
  }
}

private func json(_ status: Int, _ s: String) -> LocalHTTPResult { .response(status: status, body: Data(s.utf8)) }

/// Wynik wywołania z atrapą (transport synchroniczny → wynik od razu).
private final class Box<T>: @unchecked Sendable { var v: T?; init() {} }
private func run<T>(_ f: (@escaping @Sendable (T) -> Void) -> Void) -> T? {
  let box = Box<T>()
  f { box.v = $0 }
  return box.v
}

private let planPlain = #"""
{"ok":true,"plan":{"id":"3f1c0a52-8b1e-4b8e-9a4c-6f2d1e0b7a91","source":"model","reply":"Two agents are done. Want me to close them?","deliveries":[],"actions":[],"spawn":null,"expiresAt":1763130000000}}
"""#

private let planSend = #"""
{"ok":true,"plan":{"id":"7a5e","source":"model","reply":"I'll ask Quarterly deck to fix slide 7.","deliveries":[{"agentId":"p:0:3","agentName":"Quarterly deck","prompt":"Fix slide 7: the chart axis is wrong."}],"actions":[],"spawn":null,"expiresAt":1763130000000,"future":"ignored"}}
"""#

private let planActions = #"""
{"ok":true,"plan":{"id":"9b2d","source":"model","reply":"Closed Quarterly deck.","deliveries":[],"actions":[{"kind":"close","ids":["p:0:3","p:0:4"]},{"kind":"watch","id":"p:0:5","on":true},{"kind":"teleport","id":"x"}],"spawn":null,"expiresAt":1763130000000},
 "undo":{"closeId":"c_5d1e2f3a","ids":["p:0:3"],"at":1763129705000},
 "actionResults":[{"kind":"watch","id":"p:0:5","ok":true},{"kind":"close","id":"p:0:3","ok":true},{"kind":"close","id":"p:0:4","ok":false,"error":"needs-confirm"}],
 "watched":["p:0:5"]}
"""#

private let planSpawn = #"""
{"ok":true,"plan":{"id":"c4e8","source":"model","reply":"I can start an agent in landing.","deliveries":[],"actions":[],"spawn":{"project":"p_1a2b3c4d","projectLabel":"landing","prompt":"Fix the README links","provider":"claude"},"expiresAt":1763130000000}}
"""#

struct CommanderClientTests {
  @Test func planBezAkcji() throws {
    let p = FakePoster([json(200, planPlain)])
    let c = CommanderClient(poster: p)
    let r = try #require(run { c.plan("  Which agents are done?\r\n", completion: $0) })
    let reply = try r.get()
    #expect(reply.plan.reply == "Two agents are done. Want me to close them?")
    #expect(reply.plan.deliveries.isEmpty && reply.plan.actions.isEmpty && reply.plan.spawn == nil)
    #expect(reply.undo == nil && reply.actionResults.isEmpty && reply.watched == nil)
    #expect(reply.plan.expiresAt == 1_763_130_000_000)
    #expect(p.calls.count == 1)
    #expect(p.calls[0].path == "/api/commander/plan")
    #expect(p.calls[0].body["message"] as? String == "Which agents are done?")
    #expect(p.calls[0].body["mode"] as? String == "model")
    #expect(p.calls[0].body["agentIds"] == nil)
    #expect(p.calls[0].timeoutMs == 110_000)
  }

  @Test func planZWysylka() throws {
    let c = CommanderClient(poster: FakePoster([json(200, planSend)]))
    let r = try #require(run { c.plan("Fix slide 7", completion: $0) }).get()
    #expect(r.plan.deliveries == [CommanderDelivery(agentId: "p:0:3", agentName: "Quarterly deck", prompt: "Fix slide 7: the chart axis is wrong.")])
  }

  @Test func planZAkcjamiUndoIWynikami() throws {
    let c = CommanderClient(poster: FakePoster([json(200, planActions)]))
    let r = try #require(run { c.plan("Close the quarterly deck agent", completion: $0) }).get()
    #expect(r.plan.actions == [.close(ids: ["p:0:3", "p:0:4"]), .watch(id: "p:0:5", on: true)])   // nieznany rodzaj pominięty
    #expect(r.undo == CloseHandle(closeId: "c_5d1e2f3a", ids: ["p:0:3"], at: 1_763_129_705_000))
    #expect(r.actionResults.count == 3)
    #expect(r.actionResults[2] == CommanderActionResult(kind: "close", ids: ["p:0:4"], ok: false, error: "needs-confirm"))
    #expect(r.watched == ["p:0:5"])
  }

  @Test func idZamknieciaPoPrzecinkuToLista() throws {
    let s = #"{"ok":true,"plan":{"id":"x","reply":"ok","actions":[{"kind":"close","ids":["a1","b2"]}]},"undo":null,"actionResults":[{"kind":"close","id":"a1,b2","ok":false,"error":"unavailable"}]}"#
    let r = try #require(run { CommanderClient(poster: FakePoster([json(200, s)])).plan("x", completion: $0) }).get()
    #expect(r.actionResults[0].ids == ["a1", "b2"])
    #expect(r.undo == nil)
  }

  @Test func planZeSpawnem() throws {
    let c = CommanderClient(poster: FakePoster([json(200, planSpawn)]))
    let r = try #require(run { c.plan("Start an agent in landing", completion: $0) }).get()
    #expect(r.plan.spawn == CommanderSpawn(project: "p_1a2b3c4d", projectLabel: "landing", prompt: "Fix the README links", provider: "claude"))
  }

  @Test func spawnNigdyRazemZWysylka() {
    let p = CommanderPlan(id: "x", reply: "r", deliveries: [CommanderDelivery(agentId: "a", agentName: "A", prompt: "p")],
                          spawn: CommanderSpawn(project: "p_00000000", projectLabel: "l", prompt: "", provider: "claude"))
    #expect(p.spawn == nil)
  }

  @Test func zlaOdpowiedz200ToBadResponse() {
    for body in ["not json", #"{"ok":true}"#, #"{"ok":true,"plan":{"id":"x"}}"#, #"{"ok":false,"plan":{"id":"x","reply":"r"}}"#] {
      let r = run { CommanderClient(poster: FakePoster([json(200, body)])).plan("hi", completion: $0) }
      #expect(r.map { if case .failure(.badResponse) = $0 { return true }; return false } == true, "\(body)")
    }
  }

  // MARK: błędy (bez ponawiania)

  @Test func peerGuard403BezPonawiania() {
    for code in ["agent-caller", "peer-unknown"] {
      let p = FakePoster([json(403, #"{"ok":false,"error":"\#(code)"}"#), json(200, planPlain)])
      let c = CommanderClient(poster: p)
      let r = run { c.ackAlarm(id: "c:00000000-0000-4000-8000-000000000000", completion: $0) }
      #expect(r.map { if case .failure(.noPermission(code)) = $0 { return true }; return false } == true)
      #expect(p.calls.count == 1)                                 // zero ponowień
    }
    let plain = run { CommanderClient(poster: FakePoster([.response(status: 403, body: Data("Forbidden".utf8))])).undo(closeId: "c_1", completion: $0) }
    #expect(plain.map { if case .failure(.forbidden) = $0 { return true }; return false } == true)
  }

  @Test func kodyHTTP() {
    func fail(_ route: CommanderRoute, _ status: Int, _ body: String) -> CommanderFailure {
      CommanderClient.failure(status: status, json: (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any], route: route)
    }
    #expect(fail(.plan, 409, #"{"ok":false,"error":"A reply is already being prepared."}"#) == .busy)
    #expect(fail(.send, 409, #"{"ok":false,"error":"Plan wygasł albo został już wysłany."}"#) == .expired)
    #expect(fail(.spawn, 409, #"{"ok":false,"error":"no-host"}"#) == .conflict("no-host"))
    #expect(fail(.watch, 409, #"{"ok":false,"error":"limit"}"#) == .conflict("limit"))
    #expect(fail(.undo, 410, #"{"ok":false,"error":"too-late"}"#) == .tooLate)
    #expect(fail(.spawn, 429, #"{"ok":false,"error":"rate-limit","retryAfterMs":41000}"#) == .rateLimited(retryAfterMs: 41000))
    #expect(fail(.plan, 503, #"{"ok":false,"error":"The assistant model is not available."}"#) == .unavailable)
    #expect(fail(.spawn, 501, #"{"ok":false,"error":"spawn-unavailable"}"#) == .unavailable)
    #expect(fail(.spawn, 400, #"{"ok":false,"error":"bad-request","field":"prompt"}"#) == .badRequest("bad-request:prompt"))
    #expect(fail(.plan, 400, #"{"ok":false,"error":"Type a message for the assistant."}"#) == .badRequest(nil))   // tekst nie jest kodem
    #expect(fail(.spawn, 404, #"{"ok":false,"error":"unknown-project"}"#) == .notFound("unknown-project"))
    #expect(fail(.spawn, 502, #"{"ok":false,"error":"host-error"}"#) == .badResponse)
    #expect(fail(.plan, 500, #"{"ok":false,"error":"Internal error"}"#) == .status(500))
  }

  @Test func siecIZegar() {
    let a = run { CommanderClient(poster: FakePoster([.failed(timeout: true)])).plan("hi", completion: $0) }
    #expect(a.map { if case .failure(.timeout) = $0 { return true }; return false } == true)
    let b = run { CommanderClient(poster: FakePoster([.failed(timeout: false)])).plan("hi", completion: $0) }
    #expect(b.map { if case .failure(.unreachable) = $0 { return true }; return false } == true)
  }

  // MARK: wiadomość

  @Test func limitDlugosciZCapabilities() throws {
    let caps = Data(#"{"ok":true,"commander":{"name":"Glauka","plannerAvailable":true,"maxMessageChars":12,"maxTargets":8}}"#.utf8)
    #expect(CommanderClient.maxMessageChars(fromCapabilities: caps) == 12)
    #expect(CommanderClient.maxMessageChars(fromCapabilities: Data(#"{"ok":true}"#.utf8)) == nil)
    let p = FakePoster([json(200, planPlain)])
    let c = CommanderClient(poster: p)
    #expect(c.maxMessageChars == CommanderClient.defaultMaxMessageChars)
    c.maxMessageChars = 12
    let r = run { c.plan("thirteen chars", completion: $0) }
    #expect(r.map { if case .failure(.tooLong(max: 12)) = $0 { return true }; return false } == true)
    #expect(p.calls.isEmpty)                                       // nic nie wyszło
    c.maxMessageChars = 0                                          // spoza zakresu: pominięte
    #expect(c.maxMessageChars == 12)
    #expect(try c.normalize("twelve chars").get() == "twelve chars")
  }

  @Test func regulyWiadomosciJakDemon() {
    let c = CommanderClient(poster: FakePoster([]))
    for bad in ["", "   \n", "/clear", "!rm", "a\u{07}b"] {
      #expect(c.normalize(bad) == .failure(.invalidMessage), "\(bad.debugDescription)")
    }
    #expect(c.normalize(" line1\r\nline2\t ") == .success("line1\nline2"))
    #expect(c.normalize(String(repeating: "ą", count: 4000)) == .success(String(repeating: "ą", count: 4000)))
    #expect(c.normalize(String(repeating: "a", count: 4001)) == .failure(.tooLong(max: 4000)))
  }

  // MARK: pozostałe trasy

  @Test func wysylka() throws {
    let p = FakePoster([json(200, #"{"ok":false,"results":[{"agentId":"p:0:3","agentName":"Quarterly deck","ok":true,"message":"Wysłano."},{"agentId":"p:0:4","agentName":"Docs","ok":false,"message":"Agent pracuje."}]}"#)])
    let r = try #require(run { CommanderClient(poster: p).send(planId: "7a5e", completion: $0) }).get()
    #expect(!r.ok)
    #expect(r.results == [CommanderSendResult(agentId: "p:0:3", agentName: "Quarterly deck", ok: true),
                          CommanderSendResult(agentId: "p:0:4", agentName: "Docs", ok: false)])
    #expect(p.calls[0].path == "/api/commander/send" && p.calls[0].body["planId"] as? String == "7a5e")
    #expect(p.calls[0].timeoutMs == 10_000)
  }

  @Test func spawnZawszeZPotwierdzeniem() throws {
    // Wzorzec `core/packages/daemon/src/core/fixtures/api-spawn.json` → ok.
    let ok = #"{"ok":true,"spawnId":"s_3f2a1b0c","provider":"claude","sessionId":"8c1e2d3f-4a5b-4c6d-8e7f-0123456789ab","target":"obsidian","id":"p:0:7","project":{"id":"p_1a2b3c4d","label":"repo"}}"#
    let p = FakePoster([json(200, ok)])
    let s = CommanderSpawn(project: "p_1a2b3c4d", projectLabel: "repo", prompt: "Fix the README links", provider: "claude")
    let r = try #require(run { CommanderClient(poster: p).spawn(s, completion: $0) }).get()
    #expect(r == SpawnReply(spawnId: "s_3f2a1b0c", provider: "claude", target: "obsidian", id: "p:0:7", projectLabel: "repo"))
    let b = p.calls[0].body
    #expect(p.calls[0].path == "/api/spawn")
    #expect(b["confirm"] as? Bool == true && b["project"] as? String == "p_1a2b3c4d" && b["provider"] as? String == "claude")
    #expect(b["prompt"] as? String == "Fix the README links" && b["target"] as? String == "auto")
    // Terminal.app: bez wiersza tablicy.
    let term = #"{"ok":true,"spawnId":"s_77aa88bb","provider":"codex","sessionId":null,"target":"terminal","id":null,"project":{"id":"g_9e8d7c6b","label":"Quarterly"}}"#
    let t = try #require(run { CommanderClient(poster: FakePoster([json(200, term)])).spawn(s, completion: $0) }).get()
    #expect(t.id == nil && t.target == "terminal" && t.projectLabel == "Quarterly")
    // Pusty prompt nie jest wysyłany.
    let p2 = FakePoster([json(200, ok)])
    _ = run { CommanderClient(poster: p2).spawn(CommanderSpawn(project: "p_1a2b3c4d", projectLabel: "", prompt: "", provider: "codex"), completion: $0) }
    #expect(p2.calls[0].body["prompt"] == nil && p2.calls[0].body["confirm"] as? Bool == true)
  }

  /// Odmowa Automatyzacji przy starcie agenta: wyłącznie 502 `host-error` z przyczyną `tcc` (pole `reason` albo
  /// komunikat usługi „Terminal.app did not open a window (tcc).”); inne 502, inne 5xx i 200 to nie ta odmowa.
  @Test func odmowaAutomatyzacjiTylkoPrzy502Tcc() throws {
    let tcc = #"{"ok":false,"error":"host-error","message":"Terminal.app did not open a window (tcc)."}"#
    #expect(CommanderClient.automationDenied(json(502, tcc)))
    #expect(CommanderClient.automationDenied(json(502, #"{"ok":false,"error":"host-error","reason":"tcc"}"#)))
    #expect(!CommanderClient.automationDenied(json(502, #"{"ok":false,"error":"host-error","message":"Terminal.app did not open a window (error)."}"#)))
    #expect(!CommanderClient.automationDenied(json(502, #"{"ok":false,"error":"host-error","message":"The terminal host could not open a new terminal."}"#)))
    #expect(!CommanderClient.automationDenied(json(502, #"{"ok":false,"error":"other","reason":"tcc"}"#)))
    #expect(!CommanderClient.automationDenied(json(503, #"{"ok":false,"error":"host-error","reason":"tcc"}"#)))
    #expect(!CommanderClient.automationDenied(json(500, tcc)))
    #expect(!CommanderClient.automationDenied(.failed(timeout: false)))
    // Pełna droga: ten sam błąd co `spawn` i znacznik odmowy.
    let s = CommanderSpawn(project: "p_1a2b3c4d", projectLabel: "repo", prompt: "Hi", provider: "claude", name: "Guide")
    let p = FakePoster([json(502, tcc)])
    let r = try #require(run { done in CommanderClient(poster: p).spawn(s, detailed: { r, a in done((r, a)) }) })
    #expect(r.1 && r.0.map { _ in false } == .failure(.badResponse))
    #expect(p.calls[0].path == "/api/spawn" && p.calls[0].body["confirm"] as? Bool == true && p.calls[0].body["name"] as? String == "Guide")
    let other = try #require(run { done in
      CommanderClient(poster: FakePoster([json(500, #"{"ok":false,"error":"internal"}"#)])).spawn(s, detailed: { r, a in done((r, a)) })
    })
    #expect(!other.1)
  }

  @Test func zamkniecieUndoAckWatch() throws {
    let p = FakePoster([
      json(200, #"{"ok":true,"closeId":"c_5d1e2f3a","ids":["p:0:3"],"at":1763129705000}"#),
      json(200, #"{"ok":true,"undone":true}"#),
      json(410, #"{"ok":false,"error":"too-late"}"#),
      json(200, #"{"ok":true}"#),
      json(200, #"{"ok":true,"watched":["p:0:3","p:0:5"]}"#),
    ])
    let c = CommanderClient(poster: p)
    #expect(try run { c.close(ids: ["p:0:3"], completion: $0) }?.get() == CloseHandle(closeId: "c_5d1e2f3a", ids: ["p:0:3"], at: 1_763_129_705_000))
    #expect((try? run { c.undo(closeId: "c_5d1e2f3a", completion: $0) }?.get()) != nil)
    let late = run { c.undo(closeId: "c_5d1e2f3a", completion: $0) }
    #expect(late.map { if case .failure(.tooLate) = $0 { return true }; return false } == true)
    #expect((try? run { c.ackAlarm(id: "p:0:3", completion: $0) }?.get()) != nil)
    #expect(try run { c.watch(id: "p:0:5", on: true, completion: $0) }?.get() == ["p:0:3", "p:0:5"])
    #expect(p.calls.map(\.path) == ["/api/close", "/api/close/undo", "/api/close/undo", "/api/alarm/ack", "/api/watch"])
    #expect(p.calls[0].body["confirm"] == nil)
    #expect(p.calls[4].body["on"] as? Bool == true)
  }

  @Test func naglowkiAplikacjiBezOrigin() {
    #expect(LocalDaemonPoster.headers == ["X-MC-Dock": "1", "Content-Type": "application/json"])
    #expect(LocalDaemonPoster.headers["Origin"] == nil)
    #expect(CommanderRoute.allCases.allSatisfy { $0.rawValue.hasPrefix("/api/") })
  }

  // MARK: T-INT-DT9 (prawdziwy demon; tylko MO_IT=1 + MO_DOCKD + MO_NODE)

  @Test(.enabled(if: DaemonProcessTests.itEnabled), .tags(.integration))
  func tIntPlanNaPiaskownicyDemona() throws {
    let loc = try #require(DaemonLocation.development(env: ProcessInfo.processInfo.environment))
    let dir = try makeTempDir("tdt9")
    defer { try? FileManager.default.removeItem(at: dir) }
    // Atrapa plannera: `claude -p … --json-schema …` → structured_output z odpowiedzią; inne wywołania → błąd.
    let fake = dir.appendingPathComponent("fake-claude")
    try Data("""
      #!/bin/sh
      case "$*" in
        *-p*) cat >/dev/null; printf '%s' '{"structured_output":{"reply":"Sandbox planner says hi.","deliveries":[],"actions":[]}}' ;;
        *) exit 1 ;;
      esac
      """.utf8).write(to: fake)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    try Data(#"{"bins":{"claude":"\#(fake.path)"}}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))
    let port = try freePort()
    #expect(port != DOCK_PORT_DEFAULT)
    let sup = try DaemonSupervisor(
      location: loc, loginEnv: ["HOME": dir.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"],
      extraEnv: ["HOME": dir.path, "MC_DOCK_DIR": dir.path, "MC_DOCK_PORT": String(port), "MC_DOCK_NOTIFY": "0",
                 "MC_DOCK_OFFLINE": "1"],
      launcher: FoundationProcessLauncher(), health: URLSessionHealthClient(), inspector: SystemProcessInspector(),
      clock: DispatchSupervisorClock(label: "test.tdt9"), timing: .standard, log: { _ in })
    defer {
      let sem = DispatchSemaphore(value: 0)
      sup.stop { sem.signal() }
      _ = sem.wait(timeout: .now() + .seconds(8))
    }
    sup.start()
    let up = waitUntil(10_000) { if case .running = sup.state { return true }; return false }
    #expect(up != nil, "running ≤ 10 s; stan: \(sup.state)")

    let client = CommanderClient(poster: LocalDaemonPoster(port: port))
    let sem = DispatchSemaphore(value: 0)
    let box = Box<Result<CommanderPlanReply, CommanderFailure>>()
    client.plan("Which agents are done?") { box.v = $0; sem.signal() }
    #expect(sem.wait(timeout: .now() + .seconds(30)) == .success)
    let reply = try #require(box.v).get()
    #expect(reply.plan.reply == "Sandbox planner says hi.")
    #expect(reply.plan.deliveries.isEmpty && reply.undo == nil)

    // Zapis strzeżony z procesu testu: człowiek (200) albo — gdy testy biegną z powłoki agenta — 403 agent-caller.
    // Nigdy `forbidden` (to znaczyłoby zepsute nagłówki aplikacji).
    let ack = Box<Result<Void, CommanderFailure>>()
    let sem2 = DispatchSemaphore(value: 0)
    client.ackAlarm(id: "c:00000000-0000-4000-8000-000000000000") { ack.v = $0; sem2.signal() }
    #expect(sem2.wait(timeout: .now() + .seconds(10)) == .success)
    switch ack.v {
    case .success?, .failure(.noPermission)?: break
    default: Issue.record("ack: \(String(describing: ack.v))")
    }
  }
}
