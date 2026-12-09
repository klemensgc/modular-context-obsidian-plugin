// R3W2Tests (runda 3 widgetu, tor W2 — Glauka-pet, kapsuła, UI superagenta; kontrakt R3
// §3.6, §4.2, §10.2, §11):
//   dekoder `superagent` na wzorcu `Fixtures/api-r3-c2.json` i stary demon (brak klucza → brak UI superagenta, pet
//   działa), model wiersza „Superagent” (podpis, licznik, karta, dziennik, wysokość), `holds` przy odliczaniu
//   i obwódki tabów, atlas Glauki (wiersze, klatki, ≤ 8 kl./s), nastroje i maszyna widoczności (hidden / peek / out,
//   6 s, skupienie chowa, rozmowa wygrywa), kapsuła (tekst, głos klik-klik, propozycje tylko po kliknięciu, tryb celu),
//   ciała tras i mapowanie odpowiedzi na zdania, plan z personą Glauki, ustawienia, strażnicy źródła (zwrotu
//   „needs you” nie ma w tekstach W2; zero budzików w ukryciu).
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

private func wzorzec() throws -> Data {
  try Data(contentsOf: ekranik.appendingPathComponent("Tests/MOCoreTests/Fixtures/api-r3-c2.json"))
}

private let utc = TimeZone(identifier: "UTC")!

private final class Poster: DaemonPoster, @unchecked Sendable {
  struct Call { let path: String; let body: [String: Any] }
  private let lock = NSLock()
  private var queue: [LocalHTTPResult]
  private(set) var calls: [Call] = []
  init(_ replies: [LocalHTTPResult]) { queue = replies }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    lock.lock()
    calls.append(Call(path: path, body: (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
    let r = queue.isEmpty ? LocalHTTPResult.failed(timeout: false) : queue.removeFirst()
    lock.unlock()
    completion(r)
  }
}

private func http(_ status: Int, _ s: String) -> LocalHTTPResult { .response(status: status, body: Data(s.utf8)) }

private final class Box<T>: @unchecked Sendable { var v: T?; init() {} }

/// Migawka dla peta w kodzie (jak z `GET /api/agents?monitor=1`).
private func petSnap(_ rows: [GlaukaPetSnapshot.Row], ends: [GlaukaPetSnapshot.End] = [], focus: Int = 0,
                     notice: SuperagentNotice? = nil, away: (String, Double)? = nil, now: Double = 1_000_000) -> GlaukaPetSnapshot {
  var s = GlaukaPetSnapshot(now: now, rows: rows, mineVisible: rows.map(\.id), ends: ends, focusTabs: focus)
  if let n = notice { s.superagent = SuperagentView(notice: n) }
  if let a = away { s.awayState = a.0; s.awaySince = a.1 }
  return s
}

private let working = GlaukaPetSnapshot.Row(id: "p:0:1", name: "Deck", group: "working", tabId: "t1")
private let waiting = GlaukaPetSnapshot.Row(id: "p:0:2", name: "Notes", group: "needs", tabId: "t1")
private let idle = GlaukaPetSnapshot.Row(id: "p:0:3", name: "Docs", group: "idle", tabId: "t2")

@Suite struct R3W2SuperagentTests {
  // MARK: dekoder

  @Test func wzorzecC2Dekoduje() throws {
    let v = try #require(SuperagentView.decode(snapshot: try wzorzec()))
    #expect(v.mode == .prepare && v.available && v.reason == nil, "zapisany countdown działa jak prepare")
    #expect(v.maxAuto == 3 && v.maxPerGoal == 5 && v.countdownMs == 15_000)
    #expect(v.agents.map(\.id) == ["p:0:3", "p:0:5", "p:0:6"])
    #expect(v.agents.map(\.state) == [.countdown, .blocked, .needsGoal])
    let deck = try #require(v.agent("p:0:3"))
    #expect(deck.used == 2 && deck.max == 5 && deck.goal == "All API tests green, no changes outside api/")
    #expect(deck.pending?.decisionId == "sd_0a1b2c3d4e5f" && deck.pending?.fireAt == 1_763_215_210_000)
    #expect(deck.pending?.kind == "send" && deck.pending?.shown.hasPrefix("Run the full API test suite") == true)
    #expect(v.agent("p:0:5")?.blocked == SuperagentBlocked(code: "never:push", text: "Paused auto for Migration: it wants to run git push."))
    #expect(v.agent("p:0:6")?.goal == nil)
    #expect(v.log.map(\.kind) == ["prepared", "blocked", "goal-set"])
    #expect(v.log.last?.by == "owner")
    #expect(v.notice == SuperagentNotice(id: "sn_000000000001", at: 1_763_214_800_000, kind: "blocked", agentId: "p:0:5",
                                         text: "Paused auto for Migration: it wants to run git push."))
    // Ta sama migawka dla peta: blokada w `notice`, pole `superagent` obecne.
    let s = try #require(GlaukaPetSnapshot.decode(try wzorzec()))
    #expect(s.superagent == v)
  }

  @Test func staryDemonBezSuperagenta() throws {
    let old = Data(#"{"now":1,"agents":[{"id":"p:0:1","name":"Deck","group":"working"}],"mine":{"visible":["p:0:1"]}}"#.utf8)
    #expect(SuperagentView.decode(snapshot: old) == nil)
    let s = try #require(GlaukaPetSnapshot.decode(old))
    #expect(s.superagent == nil && s.ends.isEmpty && s.focusTabs == 0)
    var m = GlaukaPetModel()
    m.observe(s, now: 0, hour: 12)
    #expect(m.mood(now: 0) == .working, "pet działa ze starym demonem (nastrój z wierszy)")
  }

  @Test func dekoderPoblazliwy() throws {
    let raw: [String: Any] = ["mode": "warp", "available": true, "agents": [
      ["id": "p:0:1", "state": "levitating", "used": -3],      // nieznany stan → .other, ujemne used → 0
      ["state": "watching"],                                    // bez id → pominięty
      "śmieć",
      ["id": "p:0:2", "state": "prepared", "pending": ["kind": "send"]],   // pending bez decisionId → nil
    ], "log": [["id": "x", "kind": "sent"], ["id": "y", "kind": "sent", "at": 5]], "notice": ["id": "n"]]
    let v = try #require(SuperagentView.decode(raw))
    #expect(v.mode == .prepare, "nieznany tryb → domyślny")
    #expect(v.agents.map(\.id) == ["p:0:1", "p:0:2"])
    #expect(v.agents[0].state == .other && v.agents[0].used == 0 && v.agents[0].max == 5)
    #expect(v.agents[1].pending == nil)
    #expect(v.log.map(\.id) == ["y"])
    #expect(v.notice == nil)
    #expect(SuperagentView.decode("nie-obiekt") == nil)
  }

  // MARK: linia superagenta (MINIMAL-A §4.9)

  @Test func liniaZWzorca() throws {
    let v = try #require(SuperagentView.decode(snapshot: try wzorzec()))
    let st = try #require(SuperagentLineState.make(v))
    guard case let .countdown(id, name, text, why, d, fireAt, startedAt) = st else { Issue.record("brak odliczania"); return }
    #expect(id == "p:0:3" && name == "Deck" && d == "sd_0a1b2c3d4e5f" && st.decisionId == d && st.fireAt == fireAt)
    #expect(text.hasPrefix("Run the full API test suite") && why == "After the last turn 2 tests are still red.")
    #expect(fireAt == 1_763_215_210_000 && startedAt == 1_763_215_195_000)
    // Blokada i brak celu to linie AGENTÓW (ranga 0), nie superagenta.
    let notes = SuperagentLineState.agentNotes(v)
    #expect(notes["p:0:5"]?.setGoal == false && notes["p:0:6"] == SuperagentAgentNote(text: "No goal yet", setGoal: true))
    let log = SuperagentLog.lines(v.log, limit: 6, timeZone: utc)
    #expect(log.count == 3 && log.first?.when == "13:59" && log.first?.who == "Deck")
    #expect(log.last?.byOwner == true && log.last?.verb == "goal")
    #expect(log[1].line == "13:53 · Migration · paused · git push · On the never-alone list (push).")
  }

  @Test func liniaJedenStanNaraz() {
    func line(_ a: [SuperagentAgent]) -> SuperagentLineState? { SuperagentLineState.make(SuperagentView(agents: a)) }
    let p = SuperagentPending(decisionId: "sd_1", text: "Fix the test", why: "red")
    #expect(line([SuperagentAgent(id: "a", name: "A", state: .prepared, pending: p)])
            == .prepared(agentId: "a", name: "A", text: "Fix the test", why: "red", decisionId: "sd_1"))
    #expect(line([SuperagentAgent(id: "a", name: "A", used: 5, max: 5, state: .limit)])
            == .limit(agentId: "a", name: "A", used: 5, max: 5))
    #expect(SuperagentLineState.limitText(name: "Deck", used: 5, max: 5) == "Deck used 5/5")
    #expect(line([SuperagentAgent(id: "a", name: "A", used: 2, state: .watching),
                  SuperagentAgent(id: "b", name: "B", state: .thinking)])
            == .calm(names: "B, A", counter: "0/5"))
    #expect(line([SuperagentAgent(id: "a", state: .done)]) == nil && line([]) == nil, "auto nie działa → bez linii")
    let blocked = SuperagentView(agents: [SuperagentAgent(id: "a", name: "A", state: .blocked,
                                                          blocked: SuperagentBlocked(code: "plan", text: ""))])
    #expect(SuperagentLineState.agentNotes(blocked)["a"]?.text == "Auto paused")
    let choose = SuperagentPending(decisionId: "sd_2", kind: "choose", optionIndex: 1, optionLabel: "Open a PR", why: "goal says PR")
    #expect(choose.shown == "Option 2: Open a PR")
  }

  @Test func liniaOdliczaniaNajpierwToKtoreOdpali() {
    let a = SuperagentAgent(id: "a", name: "Deck", state: .countdown, stateAt: 2_000,
                            pending: SuperagentPending(decisionId: "sd_a", text: "Fix A", createdAt: 1_000, fireAt: 16_000))
    let b = SuperagentAgent(id: "b", name: "Docs", state: .countdown, stateAt: 5_000,
                            pending: SuperagentPending(decisionId: "sd_b", text: "Fix B", createdAt: 5_000, fireAt: 20_000))
    let c = SuperagentAgent(id: "c", name: "Api", state: .prepared, stateAt: 9_000,
                            pending: SuperagentPending(decisionId: "sd_c", text: "Fix C"))
    let d = SuperagentAgent(id: "d", name: "Mig", used: 5, max: 5, state: .limit, stateAt: 9_500)
    #expect(SuperagentLineState.make(SuperagentView(agents: [b, d, c, a]))?.decisionId == "sd_a")
    #expect(SuperagentLineState.make(SuperagentView(agents: [d, c]))?.decisionId == "sd_c", "Prepare przed limitem")
  }

  @Test func zdanieNiedostepnosci() {
    #expect(SuperagentLog.unavailableSentence("no-claude") == "Auto needs Claude Code on this Mac.")
    #expect(SuperagentLog.unavailableSentence("disabled") == "Auto is turned off.")
  }


  @Test func odliczanieTrzymaWidgetIObwodkiTabow() throws {
    let v = try #require(SuperagentView.decode(snapshot: try wzorzec()))
    // MINIMAL-A: odliczanie to linia samoczynna W1 do `fireAt` (dawne `holds[.autoCountdown]`).
    #expect(SuperagentLineState.make(v)?.fireAt == 1_763_215_210_000)
    var bez = v
    bez.agents = bez.agents.filter { $0.state != .countdown }
    #expect(SuperagentLineState.make(bez)?.fireAt == nil, "po wysyłce/anulowaniu odliczania nie ma")
    let tabs = ["p:0:3": "t_a", "p:0:5": "t_b", "p:0:6": "t_a"]
    let r = v.rings { tabs[$0] }
    #expect(r["t_a"]?.fireAt == 1_763_215_210_000 && r["t_a"]?.startedAt == 1_763_215_195_000, "odliczanie wygrywa na tabie")
    #expect(r["t_b"] == nil, "zablokowany agent nie dostaje obwódki")
    let tylkoCel = SuperagentView(agents: [SuperagentAgent(id: "p:0:6", state: .needsGoal)]).rings { tabs[$0] }
    #expect(tylkoCel["t_a"]?.fireAt == nil && tylkoCel["t_a"] != nil)
  }

  @Test func zegarDemona() {
    let c = SuperagentClock(daemonNow: 10_500, localNowMs: 10_000)
    #expect(c.offsetMs == 500 && c.daemon(localNowMs: 20_000) == 20_500)
    #expect(SuperagentClock(daemonNow: nil, localNowMs: 1).offsetMs == 0)
  }

  // MARK: trasy

  @Test func cialaTras() throws {
    func o(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
    #expect(String(decoding: SuperagentCommands.auto(id: "p:0:6", on: true), as: UTF8.self) == #"{"id":"p:0:6","on":true}"#)
    #expect(String(decoding: SuperagentCommands.goal(id: "p:0:6", goal: "Finish docs"), as: UTF8.self)
            == #"{"goal":"Finish docs","id":"p:0:6"}"#)
    #expect(o(SuperagentCommands.cancel(decisionId: "sd_1"))["decisionId"] as? String == "sd_1")
    #expect(o(SuperagentCommands.send(decisionId: "sd_1"))["decisionId"] as? String == "sd_1")
    #expect(o(SuperagentCommands.extend(id: "p:0:5"))["id"] as? String == "p:0:5")
    #expect(String(decoding: SuperagentCommands.stop(), as: UTF8.self) == "{}")
    #expect(o(SuperagentCommands.log(limit: 999))["limit"] as? Int == 200)
    #expect(String(decoding: SuperagentCommands.settings(mode: .prepare), as: UTF8.self) == #"{"mode":"prepare"}"#)
    #expect(String(decoding: SuperagentCommands.settings(kronikaDir: .some(nil)), as: UTF8.self) == #"{"kronika":{"dir":null}}"#)
    #expect(String(decoding: SuperagentCommands.settings(kronikaEnabled: false, kronikaDir: .some("/Users/x/k")), as: UTF8.self)
            == #"{"kronika":{"dir":"\/Users\/x\/k","enabled":false}}"#)
    let plan = o(SuperagentCommands.glaukaPlan(message: "What did we do today?", aboutId: "p:0:6"))
    #expect(plan["persona"] as? String == "glauka" && plan["aboutId"] as? String == "p:0:6" && plan["mode"] as? String == "model")
    #expect(o(SuperagentCommands.glaukaPlan(message: "hi", aboutId: nil))["aboutId"] == nil)
    #expect(SuperagentCommands.normalizeGoal("  ok ") == nil && SuperagentCommands.normalizeGoal("Ship docs") == "Ship docs")
    #expect(SuperagentCommands.normalizeGoal(String(repeating: "x", count: 501)) == nil)
    #expect(SuperagentRoute.allCases.allSatisfy { $0.rawValue.hasPrefix("/api/superagent/") })
  }

  @Test func odpowiedziNaZdania() {
    func s(_ st: Int, _ b: String, _ r: SuperagentRoute = .auto) -> String? { SuperagentCommands.outcome(http(st, b), route: r).sentence }
    #expect(s(409, #"{"ok":false,"error":"max-auto"}"#) == "Up to 3 agents on auto.")
    #expect(s(409, #"{"ok":false,"error":"unsafe-permission-mode"}"#) == "Auto is off for agents that skip permissions.")
    #expect(s(409, #"{"ok":false,"error":"not-eligible"}"#) == "Auto works only in Obsidian terminals.")
    #expect(s(422, #"{"ok":false,"error":"goal-forbidden","category":"deploy"}"#, .goal)
            == "That goal touches the never-alone list (deploy).")
    #expect(s(404, #"{"ok":false,"error":"unknown"}"#) == "This agent is gone.")
    #expect(s(409, #"{"ok":false,"error":"too-late"}"#, .cancel) == "Already sent.")
    #expect(s(409, #"{"ok":false,"error":"not-at-limit"}"#, .extend) == "Not at the limit yet.")
    #expect(s(403, #"{"ok":false,"error":"agent-caller"}"#) == "Only you can change auto, not an agent.")
    #expect(s(404, "Not found") == SuperagentCommands.oldDaemon, "stary demon bez trasy")
    #expect(s(501, "") == SuperagentCommands.oldDaemon)
    #expect(s(501, #"{"ok":false,"error":"superagent-unavailable"}"#) == SuperagentCommands.unavailable,
            "nowy demon bez superagenta to nie stary demon")
    // Wysyłka planu: zdanie wymienia odbiorców; częściowa wysyłka mówi, komu się udało, a komu nie.
    let full = CommanderSendReply(ok: true, results: [CommanderSendResult(agentId: "a", agentName: "Deck", ok: true),
                                                      CommanderSendResult(agentId: "b", agentName: "Docs", ok: true)])
    #expect(GlaukaSentences.sent(.success(full), names: ["Deck", "Docs"]) == "Sent to Deck and Docs.")
    let part = CommanderSendReply(ok: false, results: [CommanderSendResult(agentId: "a", agentName: "Deck", ok: true),
                                                       CommanderSendResult(agentId: "b", agentName: "Docs", ok: false)])
    #expect(GlaukaSentences.sent(.success(part), names: ["Deck", "Docs"]) == "Sent to Deck. Couldn't send to Docs — busy.")
    #expect(GlaukaSentences.sent(.failure(.expired), names: ["Deck"]) == "That draft expired — nothing was sent.")
    #expect(s(200, #"{"ok":true,"outcome":"refused","reason":"changed"}"#, .send) == "The agent moved on — nothing was sent.")
    #expect(SuperagentCommands.outcome(.failed(timeout: false), route: .stop).sentence == "Can't reach the daemon.")
    let ok = SuperagentCommands.outcome(http(200, #"{"ok":true,"agent":{"id":"p:0:6","state":"needs-goal","used":0,"max":5}}"#), route: .auto)
    guard case let .ok(j) = ok, case let .object(a)? = j["agent"] else { Issue.record("brak agenta"); return }
    #expect(a["state"]?.string == "needs-goal")
    #expect(SuperagentCommands.dirRule("inside-repo") == "Not inside another git repository.")
  }

  @Test func klientTrasINiePonawia() {
    let p = Poster([http(200, #"{"ok":true,"stopped":2}"#)])
    let c = SuperagentClient(poster: p)
    let box = Box<SuperagentOutcome>()
    c.call(.stop, SuperagentCommands.stop()) { box.v = $0 }
    #expect(p.calls.map(\.path) == ["/api/superagent/stop"])
    guard case let .ok(j)? = box.v, case let .number(n)? = j["stopped"] else { Issue.record("brak wyniku"); return }
    #expect(n == 2)
    let p2 = Poster([])
    SuperagentClient(poster: p2).call(.auto, SuperagentCommands.auto(id: "a", on: true)) { box.v = $0 }
    #expect(p2.calls.count == 1 && box.v?.sentence == "Can't reach the daemon.", "bez ponawiania")
  }

  @Test func planZPersonaICelem() throws {
    let body = #"""
    {"ok":true,"plan":{"id":"pl_1","source":"model","reply":"Docs has no goal yet. Shall I aim it at finishing the API reference?",
     "deliveries":[],"actions":[],"spawn":null,"goal":{"agentId":"p:0:6","goal":"Finish the API reference in docs/api.md"},
     "expiresAt":1763215500000}}
    """#
    let p = Poster([http(200, body)])
    let box = Box<Result<GlaukaPlanReply, CommanderFailure>>()
    SuperagentClient(poster: p).plan("Co z Docs?", aboutId: "p:0:6") { box.v = $0 }
    #expect(p.calls.first?.path == "/api/commander/plan" && p.calls.first?.body["persona"] as? String == "glauka")
    let r = try #require(try box.v?.get())
    #expect(r.goal == GlaukaGoalProposal(agentId: "p:0:6", goal: "Finish the API reference in docs/api.md"))
    #expect(r.plan.plan.reply.hasPrefix("Docs has no goal yet"))
    // Stary demon (plan bez `goal`) → brak propozycji celu; zły kształt celu → brak, plan zostaje.
    let r2 = try GlaukaPlanReply.decode(["plan": ["id": "x", "reply": "Hi.", "goal": ["agentId": 5]]])
    #expect(r2.goal == nil && r2.plan.plan.reply == "Hi.")
  }

  @Test func ustawieniaSuperagenta() throws {
    let s = try #require(SuperagentSettings.decode(Data(#"""
      {"ok":true,"mode":"autopilot","kronika":{"enabled":true,"dir":null,"defaultDir":"/Users/x/Library/Application Support/modularOS/kronika",
       "effectiveDir":"/Users/x/Library/Application Support/modularOS/kronika","git":"remote-present"}}
      """#.utf8)))
    #expect(s.mode == .autopilot && s.kronikaEnabled && s.dir == nil && s.git == "remote-present")
    #expect(s.gitSentence == "Commits paused: this folder has a git remote.")
    #expect(SuperagentSettings.decode(Data(#"{"ok":false,"error":"x"}"#.utf8)) == nil)
    #expect(SuperagentMode.allCases.map(\.title) == ["Prepare", "Countdown", "Autopilot"])
    #expect(SuperagentMode.countdown.sentence == "Sends after a 15-second countdown you can cancel.")
    #expect(SuperagentSettings().mode == .countdown, "domyślnie odliczanie")
  }
}

@Suite struct R3W2GlaukaTests {
  // MARK: atlas

  @Test func atlasWierszeIKlatki() {
    #expect(GlaukaAtlas.rows(sheetWidth: 1536, sheetHeight: 2288) == 11)
    #expect(GlaukaAtlas.rows(sheetWidth: 1536, sheetHeight: 1872) == 9)
    #expect(GlaukaAtlas.cell(row: 7, col: 2, sheetWidth: 1536) == CGRect(x: 384, y: 1456, width: 192, height: 208))
    #expect(GlaukaAtlas.frames(for: .working).allSatisfy { $0.row == 7 } && GlaukaAtlas.frames(for: .working).count == 6)
    #expect(GlaukaAtlas.frames(for: .calm).allSatisfy { $0.row == 0 })
    #expect(GlaukaAtlas.frames(for: .waving).map(\.row) == [3, 3, 3, 3])
    #expect(GlaukaAtlas.frames(for: .ruffled).count == 8 && GlaukaAtlas.frames(for: .ruffled)[0].row == 5)
    #expect(GlaukaAtlas.frames(for: .looking).allSatisfy { $0.row == 9 }, "v2: spojrzenie w stronę skrzydła")
    #expect(GlaukaAtlas.frames(for: .looking, rows: 9).allSatisfy { $0.row == 6 }, "v1 bez wierszy 9–10")
    #expect(GlaukaAtlas.frames(for: .sleeping) == [GlaukaFrame(0, 3, 1000)], "sen: zamknięte oczy, bez klatek")
    #expect(GlaukaAtlas.frames(for: .listening).allSatisfy { $0.row == 6 })
    for m in GlaukaMood.allCases {
      #expect(GlaukaAtlas.frames(for: m).allSatisfy { $0.ms >= 125 }, "≤ 8 kl./s: \(m)")
    }
    #expect(GlaukaAtlas.playsOnce(.waving) && GlaukaAtlas.playsOnce(.ruffled) && !GlaukaAtlas.playsOnce(.working))
    #expect(GlaukaAtlas.duration(.waving) == 140 + 140 + 140 + 280)
    #expect(GlaukaAtlas.usedCells(rows: 11).count == Set(GlaukaAtlas.usedCells(rows: 11).map { $0.row * 100 + $0.col }).count)
  }

  // MARK: nastrój

  @Test func nastrojZeStanuPracy() {
    func mood(_ rows: [GlaukaPetSnapshot.Row], hour: Int = 12, away: (String, Double)? = nil) -> GlaukaMood {
      var m = GlaukaPetModel()
      m.observe(petSnap(rows, away: away), now: 1_000_000, hour: hour)
      return m.mood(now: 1_000_000)
    }
    #expect(mood([working]) == .working)
    #expect(mood([working, waiting]) == .looking, "ktoś czeka → patrzy w stronę skrzydła")
    #expect(mood([idle]) == .calm)
    #expect(mood([idle], hour: 23) == .sleeping && mood([idle], hour: 6) == .sleeping, "noc 23–07, nikt nie pracuje")
    #expect(mood([working], hour: 2) == .working, "noc, ale ktoś pracuje")
    #expect(mood([idle], away: ("away", 1_000_000 - 31 * 60_000)) == .sleeping, "nieobecność > 30 min")
    #expect(mood([idle], away: ("away", 1_000_000 - 5 * 60_000)) == .calm)
  }

  // MARK: widoczność

  /// F2-APP (autopilot etap 1, projekt §3): sowa pływa i jest domyślnie widoczna; pierwsza migawka nie macha.
  @Test func pierwszaMigawkaBezMachania() {
    var m = GlaukaPetModel()
    let ev = m.observe(petSnap([idle], ends: [.init(id: "wf_1", outcome: "completed")]), now: 0, hour: 12)
    #expect(ev.isEmpty && m.visibility == .out && m.mood(now: 0) == .calm)
    #expect(m.nextDeadline(now: 0) == nil, "bez zdarzeń = zero budzików")
  }

  /// Koniec workflowu zmienia tylko nastrój (niesie go linia i pierścień); widoczność bez zmian.
  @Test func koniecWorkflowuTylkoNastroj() {
    var m = GlaukaPetModel()
    m.observe(petSnap([idle]), now: 0, hour: 12)
    let ev = m.observe(petSnap([idle], ends: [.init(id: "wf_1", outcome: "completed")]), now: 1000, hour: 12)
    #expect(ev == [.workflowEnd(failed: false)])
    #expect(m.visibility == .out && m.mood(now: 1000) == .waving)
    #expect(m.mood(now: 1000 + 701) == .calm, "macha raz (700 ms), potem nastrój bazowy")
    #expect(m.observe(petSnap([idle], ends: [.init(id: "wf_1", outcome: "completed")]), now: 2000, hour: 12).isEmpty)
    m.observe(petSnap([idle], ends: [.init(id: "wf_2", outcome: "failed")]), now: 10_000, hour: 12)
    #expect(m.mood(now: 10_000) == .ruffled && m.visibility == .out)
    #expect(m.observe(petSnap([idle], ends: [.init(id: "wf_3", outcome: "completed", seenAt: 5)]), now: 30_000, hour: 12).isEmpty)
  }

  /// F2-APP: brak samoczynnego chowania po 4 s; kursor, skorupa i skupienie nie chowają pływającej sowy.
  @Test func bezChowaniaPo4Sekundach() {
    var m = GlaukaPetModel()
    m.observe(petSnap([idle]), now: 0, hour: 12)
    m.setHover(true, now: 100)
    m.setHover(false, now: 60_000)
    m.tick(now: 64_000)
    #expect(m.visibility == .out, "po zjechaniu kursora zostaje")
    m.setShellExpanded(true, now: 70_001)
    #expect(m.visibility == .out, "sowa i linie mogą być razem (pływa)")
    m.setFocus(true, now: 70_002)
    #expect(m.visibility == .out)
    var n = GlaukaPetModel()
    n.observe(petSnap([idle], focus: 2), now: 0, hour: 12)
    #expect(n.focusActive && n.visibility == .out)
  }

  /// F2-APP: chowa tylko właściciel; schowana nie wyskakuje sama (zdanie = bursztynowa kropka), powrót gasi kropkę.
  @Test func schowanaIOczekujace() {
    var m = GlaukaPetModel()
    m.observe(petSnap([working]), now: 0, hour: 12)
    m.setHidden(true, now: 10)
    #expect(m.visibility == .hidden && m.userHidden && !m.pending)
    #expect(m.observe(petSnap([working, waiting]), now: 1000, hour: 12) == [.waiting])
    #expect(m.visibility == .hidden, "nowy czekający nie wysuwa schowanej")
    m.setConversation(true, now: 1100)
    #expect(m.visibility == .hidden, "rozmowa nie przebija schowania (sterownik zamyka ją przy Hide)")
    m.setConversation(false, now: 1200)
    m.say("Draft for Docs is ready.", now: 2000)
    #expect(m.visibility == .hidden && m.bubble == nil && m.pending, "zdanie przy schowanej = kropka, bez dymka")
    m.setPending(false)
    #expect(!m.pending)
    m.setPending(true)
    #expect(m.pending)
    m.summon(now: 3000)
    #expect(m.visibility == .out && !m.userHidden && !m.pending, "klik w głowę: powrót, kropka gaśnie")
    m.setPending(true)
    #expect(!m.pending, "oczekujące liczą się tylko przy schowanej")
  }

  /// Notka superagenta idzie do linii (W1): zostaje nastrój, bez dymka; zdanie Glauki = dymek 4 s, sowa zostaje.
  @Test func noticeSuperagentaBezSowy() {
    var m = GlaukaPetModel()
    m.observe(petSnap([idle]), now: 0, hour: 12)
    let n = SuperagentNotice(id: "sn_1", at: 0, kind: "goal-met", agentId: "p:0:3", text: "Deck reached its goal: tests are green.")
    let ev = m.observe(petSnap([idle], notice: n), now: 100, hour: 12)
    #expect(ev == [.notice(kind: "goal-met", text: "Deck reached its goal: tests are green.")])
    #expect(m.mood(now: 100) == .waving && m.bubble == nil)
    let b = SuperagentNotice(id: "sn_2", at: 0, kind: "blocked", text: "Paused auto for Migration: it wants to run git push.")
    m.observe(petSnap([idle], notice: b), now: 10_000, hour: 12)
    #expect(m.mood(now: 10_000) == .ruffled)
    m.say("Up to 3 agents on auto.", now: 20_000)
    #expect(m.bubble == "Up to 3 agents on auto." && m.visibility == .out)
    m.tick(now: 24_000)
    #expect(m.bubble == nil && m.visibility == .out, "zdanie 4 s, sowa zostaje")
  }

  // MARK: kapsuła

  @Test func kapsulaTekstIPropozycjeTylkoPoKliknieciu() {
    var c = GlaukaConversation()
    #expect(c.tapOwl(aboutId: "p:0:3", aboutName: "Deck").isEmpty && c.phase == .choose)
    #expect(c.prompt == "About Deck")
    #expect(c.pencil() == [.focusText] && c.phase == .typing)
    c.draft = "   "
    #expect(c.submit().isEmpty, "pusty tekst nic nie wysyła")
    c.draft = "Co mu odpowiedzieć na slajd 7?"
    #expect(c.submit() == [.releaseText, .plan(message: "Co mu odpowiedzieć na slajd 7?", aboutId: "p:0:3")])
    #expect(c.phase == .thinking && c.you == "Co mu odpowiedzieć na slajd 7?")
    let plan = CommanderPlan(id: "pl_1", reply: "Wysłać mu „liczba nad wykresem”?",
                             deliveries: [CommanderDelivery(agentId: "p:0:3", agentName: "Deck", prompt: "Put the number above"),
                                          CommanderDelivery(agentId: "p:0:4", agentName: "", prompt: "Check slide 7")])
    c.planned(GlaukaPlanReply(plan: CommanderPlanReply(plan: plan), goal: GlaukaGoalProposal(agentId: "p:0:6", goal: "Finish docs")),
              name: { ["p:0:6": "Docs", "p:0:4": "Talk"][$0] })
    #expect(c.phase == .reply && c.reply == "Wysłać mu „liczba nad wykresem”?")
    // `/api/commander/send {planId}` wysyła wszystkie wiadomości planu naraz: JEDNA pigułka z listą odbiorców,
    // a nad nią każda wiadomość (komu + treść) i cel auto — nic niewidocznego nie wychodzi.
    #expect(c.proposals.map(\.label) == ["Send to Deck and Talk", "Start auto for Docs"])
    #expect(c.proposals.map(\.id) == ["send:pl_1", "auto:p:0:6"])
    #expect(c.proposals[0].shown.map(\.label) == ["To Deck", "To Talk"])
    #expect(c.proposals[0].shown.map(\.text) == ["Put the number above", "Check slide 7"])
    #expect(c.proposals[1].shown.map(\.label) == ["Goal for Docs"] && c.proposals[1].shown.map(\.text) == ["Finish docs"])
    #expect(GlaukaProposal.recipients(["A", "B", "C"]) == "3 agents")
    // Nic nie wychodzi bez kliknięcia: dopiero tapProposal daje efekt wysyłki.
    #expect(c.tapProposal("send:pl_1") == [.sendPlan(planId: "pl_1", names: ["Deck", "Talk"])])
    #expect(c.tapProposal("auto:p:0:6").isEmpty, "jedna akcja naraz")
    c.proposalDone("send:pl_1", sentence: "Sent to Deck and Talk.", ok: true)
    #expect(c.note == "Sent to Deck and Talk." && c.proposals.map(\.id) == ["auto:p:0:6"])
    #expect(c.tapProposal("auto:p:0:6") == [.setGoal(agentId: "p:0:6", goal: "Finish docs")])
    #expect(c.close() == [.stopSpeaking] && !c.isOpen, "zamknięcie dymku ucisza mowę")
  }

  @Test func kapsulaGlosKlikKlik() {
    var c = GlaukaConversation()
    _ = c.tapOwl()
    #expect(c.wave() == [.stopSpeaking, .startRecording] && c.phase == .recording, "nagranie ucisza mowę (barge-in)")
    #expect(c.wave() == [.stopRecording] && c.phase == .transcribing, "drugi klik kończy")
    #expect(c.voiceText("What did we do today?") == [.plan(message: "What did we do today?", aboutId: nil)])
    #expect(c.planFailed("I can't think right now — the planner is off.") == [])
    #expect(c.phase == .typing && c.note == "I can't think right now — the planner is off.")
    #expect(c.draft == "What did we do today?", "pytanie wraca do pola")
    #expect(c.wave() == [.releaseText, .stopSpeaking, .startRecording])
    c.voiceFailed("I didn't catch that.")
    #expect(c.phase == .choose && c.note == "I didn't catch that.")
    _ = c.pencil()
    #expect(c.wave() == [.releaseText, .stopSpeaking, .startRecording], "z pola tekstowego do głosu")
    #expect(c.close() == [.cancelRecording, .releaseText], "zamknięcie w trakcie nagrania anuluje i oddaje klawiaturę (F2-APP)")
  }

  @Test func kapsulaTrybCelu() {
    var c = GlaukaConversation()
    #expect(c.askGoal(GlaukaGoalTarget(id: "p:0:6", name: "Docs")) == [.focusText])
    #expect(c.phase == .typing && c.prompt == "Goal for Docs?")
    c.draft = "ok"
    #expect(c.submit() == [.releaseText, .focusText] && c.note == "Say the goal in a few words.")
    c.draft = "Finish the API reference"
    #expect(c.submit() == [.releaseText, .setGoal(agentId: "p:0:6", goal: "Finish the API reference")], "cel idzie do /goal, nie do planu")
    c.goalResult(.refused("That goal touches the never-alone list (deploy)."))
    #expect(c.phase == .typing && c.note == "That goal touches the never-alone list (deploy).")
    c.draft = "Finish the API reference"
    _ = c.submit()
    c.goalResult(.ok([:]))
    #expect(c.phase == .reply && c.reply == "Auto is on for Docs. I'll keep you posted." && c.goalFor == nil)
  }

  @Test func odpowiedzPrzycietaDo600() {
    var c = GlaukaConversation()
    _ = c.tapOwl()
    _ = c.pencil()
    c.draft = "x"
    _ = c.submit()
    c.planned(GlaukaPlanReply(plan: CommanderPlanReply(plan: CommanderPlan(id: "p", reply: String(repeating: "a", count: 900)))),
              name: { _ in nil })
    #expect(c.reply?.count == 600 && c.reply?.hasSuffix("…") == true, "reply starego demona ≤ 600 (§5.1)")
  }

  // MARK: strażnicy źródła

  static let plikiW2 = [
    "Sources/MOCore/Widget/GlaukaPetModel.swift", "Sources/MOCore/Widget/GlaukaAtlas.swift",
    "Sources/MOCore/Widget/SuperagentState.swift", "Sources/MOCore/Widget/SuperagentCommands.swift",
    "Sources/MOCore/Widget/GlaukaConversation.swift", "Sources/moduleONE/Widget/GlaukaPetPanel.swift",
    "Sources/moduleONE/Widget/GlaukaPetController.swift",
    "Sources/moduleONE/Widget/GlaukaPetView.swift", "Sources/moduleONE/Widget/GlaukaCapsuleView.swift",
    "Sources/moduleONE/Widget/SuperagentLineView.swift", "Sources/moduleONE/Widget/WidgetMenus.swift",
    "Sources/moduleONE/Widget/SuperagentUI.swift", "Sources/moduleONE/Settings/SuperagentSettingsView.swift",
  ]

  @Test func bezNeedsYouWTekstach() throws {
    let literal = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*""#)
    for p in R3W2GlaukaTests.plikiW2 {
      let src = try zrodlo(p)
      let ns = src as NSString
      for m in literal.matches(in: src, range: NSRange(location: 0, length: ns.length)) {
        let s = ns.substring(with: m.range).lowercased()
        #expect(!s.contains("needs you"), "\(p): \(s)")
      }
    }
    // Zdania kodów i odmów też.
    for code in ["max-auto", "unsafe-permission-mode", "not-eligible", "goal-forbidden", "unknown", "changed", nil] {
      let s = SuperagentCommands.sentence(code: code, category: "push", status: 409).lowercased()
      #expect(!s.contains("needs you"))
    }
  }

  @Test func zeroBudzikowWUkryciuIPoziomPodPasem() throws {
    let view = try zrodlo("Sources/moduleONE/Widget/GlaukaPetView.swift")
    #expect(view.contains("guard running, sheet != nil, frames.count > 1 else { return }"), "klatki tylko na wierzchu")
    let panel = try zrodlo("Sources/moduleONE/Widget/GlaukaPetPanel.swift")
    #expect(panel.contains("NSWindow.Level(rawValue: NotchPanel.level.rawValue - 1)"), "sowa pod skorupą widgetu")
    #expect(panel.contains("struct GlaukaFloatPanelGeometry"), "F2-APP: panel pływa (nie przy wcięciu)")
    #expect(panel.contains("override var canBecomeKey: Bool { true }"), "pole tekstowe kapsuły")
    let ctrl = try zrodlo("Sources/moduleONE/Widget/GlaukaPetController.swift")
    #expect(!ctrl.contains("/api/kronika/query"), "widget nie czyta kroniki bezpośrednio (§8.6)")
    #expect(!ctrl.contains("path: \"/api/agents"), "pet nie odpytuje demona sam — dane z mostka W1")
    #expect(ctrl.contains("bridge.onSnapshotData = "), "dane z mostka W1")
    let bridge = try zrodlo("Sources/moduleONE/Widget/WidgetR3Bridge.swift")
    #expect(bridge.contains("final class WidgetR3Bridge: ObservableObject"))
  }

  /// Weryfikator R3 W2 (major 3): odpytywanie demona trwa przy schowanym widgecie, więc migawka nie może ożywiać
  /// sowy. O życiu peta decyduje ramka skorupy z W1, a bez geometrii wcięcia sowa zostaje schowana.
  @Test func zycieSowyDecydujeW1NieMigawka() throws {
    let ctrl = try zrodlo("Sources/moduleONE/Widget/GlaukaPetController.swift")
    let ingest = try #require(ctrl.range(of: "func ingest(_ data: Data) {"))
    let end = try #require(ctrl.range(of: "static func eventClass", range: ingest.upperBound..<ctrl.endIndex))
    #expect(!ctrl[ingest.upperBound..<end.lowerBound].contains("widgetLive = true"), "migawka nie ożywia sowy")
    #expect(ctrl.contains("func widgetShell(_ shell: CGRect?)"))
    // F2-APP: sowa nie zależy od widgetu — bez ekranu schowana, przy nagraniu z garbu też.
    #expect(ctrl.contains("enabled && placed && !widgetRecording ? model.visibility : .hidden"), "bez ekranu = schowana (R4: i przy nagraniu z garbu)")
    #expect(!ctrl.contains("placed = widgetLive && layout()"), "F2-APP: miejsce nie zależy od widgetLive")
    #expect(ctrl.contains("if !flying { placed = layout() }"))
    #expect(ctrl.contains("if let n = v.notice, n.id != lastNotice, widgetLive"), "notka superagenta tylko przy żywym widgecie")
    let wiring = try zrodlo("Sources/moduleONE/App/DesktopWiring.swift")
    #expect(wiring.contains("GlaukaPetController.shared.widgetShell(r)"), "ramka skorupy W1 → pet")
  }
}
