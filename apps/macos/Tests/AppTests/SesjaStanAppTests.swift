// Stan na żywo wołającej sesji w aplikacji: ramka `app.read` / `app.do` → wykonawca (`AppOpsExecutor`) → backend
// ustawień z listą przy wcięciu (`AppOpsSettingsBackend.list`) → prawdziwy `WidgetController` z migawką. Usługa
// podmieniona na nagrywającego klienta (nic nie wychodzi z procesu), bez geometrii ekranu, okien i dźwięku.
//   · cel to wyłącznie `from.sid` z ramki: para z innym `sid`, pole `target` i `sid` w ciele niczego nie zmieniają;
//   · ramka bez sesji (usługa sprzed `session.*`) i człowiek w Terminalu: `no-session`, nic nie idzie do usługi;
//   · przypięcie = Follow `agent:<sesja>`, linia undo i wpis w dzienniku; pełny limit = `pin-limit` bez żądania;
//   · agent nie ukrywa sesji (`agent-value`), „Show” własnej sesji zdejmuje ukrycie i wyciszenie tylko jej;
//   · `session.place` z modelu listy; `list.clear-finished` od agenta chowa każdy wiersz osobno (`/api/dismiss`), bez
//     wierszy z nieobejrzanym wynikiem, przypiętych i pracujących; `list.show-hidden` zdejmuje Hide;
//   · w wyniku, dzienniku i linii śladu nie ma nazw sesji, projektów ani folderów.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite(.serialized) struct SesjaStanAppTests {
  private static let now: Double = 40_000_000
  private static let names = ["Nora deck", "Sam main", "Notes 2027", "Ledger", "acme-folder"]

  private final class Posts {
    var raw: [(path: String, body: [String: Any])] = []
    var all: [(path: String, body: [String: Any])] { raw.filter { $0.path != WidgetLease.path } }
    var follows: [(String, Bool)] {
      all.filter { $0.path == WidgetCommands.followPath }.map { ($0.body["id"] as? String ?? "", $0.body["on"] as? Bool ?? false) }
    }
    var mutes: [(String, Bool)] {
      all.filter { $0.path == WidgetCommands.mutePath }.map { ($0.body["sessionId"] as? String ?? "", $0.body["on"] as? Bool ?? false) }
    }
  }

  private final class Flags: FlagStorage {
    var d: [String: Any] = [:]
    func object(forKey k: String) -> Any? { d[k] }
    func set(_ v: Any?, forKey k: String) { d[k] = v }
    func removeObject(forKey k: String) { d[k] = nil }
  }

  private final class Opener: AppScreenOpening { func open(_ screen: AppScreen, request: AgentShowRequest) {} }

  private final class Log: AgentChangeLogging {
    var entries: [AgentChangeEntry] = []
    func append(_ e: AgentChangeEntry) { entries.append(e) }
    func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
  }

  /// Deck skończył, Main pracuje, Notes bezczynny, Ledger przypięty; pięć pozycji Follow = pełny limit.
  private func snapshot(fullFollow: Bool = false, unseenDone: Bool = false) -> AgentsSnapshot {
    func agent(_ id: String, _ name: String, _ group: String, sid: String) -> WidgetAgent {
      var a = WidgetAgent(id: id, name: name, group: group, detailKind: "doing", detailText: "Working",
                          lastActive: Self.now - 5_000, inPlugin: true)
      a.sessionId = sid
      return a
    }
    var rows = [agent("p:1", Self.names[0], "done", sid: "S-DECK-0001"), agent("p:2", Self.names[1], "working", sid: "S-MAIN-0002"),
                agent("p:3", Self.names[2], "idle", sid: "S-NOTES-003"), agent("p:4", Self.names[3], "working", sid: "S-PIN-00004")]
    if unseenDone { rows.append(agent("p:5", Self.names[4], "done", sid: "S-NEW-00005")) }
    var s = AgentsSnapshot(now: Self.now, agents: rows)
    s.mine = WidgetMine(visible: rows.filter { $0.id != "p:5" }.map(\.id), others: unseenDone ? ["p:5"] : [])
    s.mine?.unseenKnown = true
    if unseenDone { s.mine?.unseen = ["p:5"] }
    s.mine?.tidy = true
    s.glauka = false
    var items = [WidgetFollowItem(key: "agent:S-PIN-00004", kind: .agent, id: "p:4", name: Self.names[3], at: 1, state: .working,
                                  agents: ["p:4"])]
    if fullFollow {
      for n in 0..<4 { items.append(WidgetFollowItem(key: "tab:T\(n)", kind: .group, id: "tab:T\(n)", name: "Tab", at: Double(2 + n))) }
    }
    s.follow = WidgetFollowState(items: items)
    return s
  }

  private struct Rig {
    let c: WidgetController
    let posts: Posts
    let ex: AppOpsExecutor
    let log: Log
    let trails: () -> [String]
  }

  private func rig(fullFollow: Bool = false, unseenDone: Bool = false) -> Rig {
    let c = WidgetController()
    c.hiddenAgents = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    let posts = Posts()
    c.commands = WidgetCommandClient { path, body, done in
      posts.raw.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
      done(200, Data(path == WidgetCommands.tidyPath ? #"{"ok":true,"ids":["p:1"]}"#.utf8 : #"{"ok":true}"#.utf8))
    }
    c.linkChanged(.up)
    c.received(snapshot(fullFollow: fullFollow, unseenDone: unseenDone))
    let backend = AppOpsSettingsBackend()
    backend.list = { [unowned c] in c }
    let log = Log()
    let box = TrailBox()
    let ex = AppOpsExecutor(backend: backend, switchOn: { true }, presenter: { nil },
                            trail: { box.lines.append(AppOpsExecutor.trailText($0.caller, AppOpsChange(key: $0.key, value: $0.value))) },
                            changes: log, show: AppShow(opener: Opener(), storage: Flags(), hubFlags: Flags(), now: { Date() }),
                            now: { Date(timeIntervalSince1970: 1_800_000_000) })
    ex.scheduleDeadline = { _, _ in }
    return Rig(c: c, posts: posts, ex: ex, log: log, trails: { box.lines })
  }

  private final class TrailBox { var lines: [String] = [] }

  private func from(_ sid: String?, agent: String = "claude") -> [String: Any] {
    var f: [String: Any] = ["sid8": String((sid ?? "").prefix(8)), "agent": agent, "folder": Self.names[4]]
    if let sid { f["sid"] = sid }
    return f
  }

  private func run(_ r: Rig, _ op: String, _ args: [String: Any]) -> [String: Any]? {
    var out: AppOpsReply?
    r.ex.run(op, args: args) { out = $0 }
    if case let .value(v)? = out { return v }
    return nil
  }

  private func change(_ r: Rig, _ pairs: [[String: Any]], from f: [String: Any], extra: [String: Any] = [:]) -> [String: Any]? {
    var a: [String: Any] = ["id": "req1", "changes": pairs, "ask": false, "from": f, "origin": "local"]
    for (k, v) in extra { a[k] = v }
    return run(r, "app.do", a)
  }

  private func read(_ r: Rig, _ keys: [String], from f: [String: Any]?) -> [String: String] {
    var a: [String: Any] = ["keys": keys]
    if let f { a["from"] = f }
    return (run(r, "app.read", a)?["values"] as? [String: String]) ?? [:]
  }

  private func noNames(_ v: Any?, _ what: String) {
    let t = String(describing: v ?? "")
    for n in Self.names { #expect(!t.contains(n), "\(what): \(n)") }
  }

  @Test func przypiecieTylkoSesjiZRamkiZUndoIDziennikiem() {
    let r = rig()
    // Para i ciało podają inną sesję: cel i tak z `from.sid`.
    let out = change(r, [["key": "session.pinned", "value": "on", "sid": "S-MAIN-0002", "target": "agent:S-MAIN-0002"]],
                     from: from("S-NOTES-003"), extra: ["sid": "S-MAIN-0002", "target": "agent:S-MAIN-0002"])
    #expect(out?["result"] as? String == "applied", "\(String(describing: out))")
    #expect(r.posts.follows.map(\.0) == ["agent:S-NOTES-003"] && r.posts.follows.map(\.1) == [true])
    let undo = (out?["results"] as? [[String: Any]])?.compactMap { $0["undo"] as? String }
    #expect(undo == ["modularos set session.pinned=off"])
    #expect(r.log.entries.map { "\($0.key)=\($0.value) \($0.result)" } == ["session.pinned=on applied"])
    #expect(read(r, ["session.pinned"], from: from("S-NOTES-003")) == ["session.pinned": "on"])
    #expect(read(r, ["session.pinned"], from: from("S-MAIN-0002")) == ["session.pinned": "off"], "inna sesja nietknięta")
    noNames(out, "wynik")
    noNames(r.log.entries, "dziennik")
    noNames(r.trails(), "ślad")
    // Odpięcie własnej sesji.
    #expect(change(r, [["key": "session.pinned", "value": "off"]], from: from("S-PIN-00004"))?["result"] as? String == "applied")
    #expect(r.posts.follows.last.map { "\($0.0) \($0.1)" } == "agent:S-PIN-00004 false")
  }

  @Test func bezSesjiWRamceICzlowiekWTerminaluNoSession() {
    let r = rig()
    for f in [from(nil), from("S-NOTES-003", agent: "terminal"), from("../../etc")] {
      for pair in [["key": "session.pinned", "value": "on"], ["key": "session.hidden", "value": "off"]] {
        let out = change(r, [pair], from: f)
        #expect(out?["reason"] as? String == "no-session", "\(f) \(pair)")
      }
      #expect(read(r, ["session.place", "session.pinned"], from: f).isEmpty, "\(f)")
    }
    // Ramka odczytu bez `from` (jak od usługi sprzed `session.*`): klucze sesji bez wartości.
    #expect(read(r, ["session.place"], from: nil).isEmpty)
    #expect(r.posts.all.isEmpty && r.log.entries.isEmpty)
  }

  @Test func agentNieUkrywaAleOdkrywaTylkoSiebie() {
    let r = rig()
    #expect(change(r, [["key": "session.hidden", "value": "on"]], from: from("S-NOTES-003"))?["reason"] as? String == "agent-value")
    #expect(!r.c.hiddenAgents.isHidden(session: "S-NOTES-003"))
    r.c.hideAgent("p:3")
    r.c.hideAgent("p:2")
    #expect(r.c.hiddenAgents.isHidden(session: "S-NOTES-003"))
    #expect(read(r, ["session.hidden", "session.place"], from: from("S-NOTES-003"))
            == ["session.hidden": "on", "session.place": "under-others/hidden"])
    let out = change(r, [["key": "session.hidden", "value": "off"]], from: from("S-NOTES-003"))
    #expect(out?["result"] as? String == "applied")
    // Agent nie może ukryć się z powrotem, więc linii undo nie ma.
    #expect((out?["results"] as? [[String: Any]])?.compactMap { $0["undo"] as? String } == [])
    #expect(!r.c.hiddenAgents.isHidden(session: "S-NOTES-003") && r.c.hiddenAgents.isHidden(session: "S-MAIN-0002"))
    #expect(r.posts.mutes.contains { $0 == ("S-NOTES-003", false) } && !r.posts.mutes.contains { $0 == ("S-MAIN-0002", false) })
    #expect(read(r, ["session.place"], from: from("S-NOTES-003")) == ["session.place": "on-list"])
    // „Show” wszystkich ukrytych.
    #expect(change(r, [["key": "list.show-hidden", "value": ""]], from: from(nil, agent: "terminal"))?["result"] as? String == "applied")
    #expect(r.c.hiddenAgents.value.isEmpty)
  }

  @Test func pelnyLimitPrzypiecCzytelnaOdmowaBezZadania() {
    let r = rig(fullFollow: true)
    let out = change(r, [["key": "session.pinned", "value": "on"]], from: from("S-NOTES-003"))
    #expect(out?["reason"] as? String == "pin-limit")
    #expect(r.posts.follows.isEmpty)
    // Już przypięta sesja przy pełnym limicie: bez odmowy (nic do dodania).
    #expect(change(r, [["key": "session.pinned", "value": "on"]], from: from("S-PIN-00004"))?["result"] as? String == "applied")
  }

  @Test func miejsceZModeluListyIClearFinished() {
    let r = rig(unseenDone: true)
    #expect(read(r, ["session.place"], from: from("S-DECK-0001")) == ["session.place": "on-list"])
    #expect(read(r, ["session.place"], from: from("S-NOBODY-00")) == ["session.place": "not-listed"])
    let out = change(r, [["key": "list.clear-finished", "value": "run"]], from: from("S-NOTES-003"))
    #expect(out?["result"] as? String == "applied")
    // Agent: każdy wiersz osobno, bez `/api/tidy` (ten chowa też nieobejrzane). Nieobejrzany wynik (p:5, także
    // w „Others”), pracujący i przypięty zostają.
    #expect(r.posts.all.filter { $0.path == WidgetCommands.tidyPath }.isEmpty)
    let dismissed = r.posts.all.filter { $0.path == WidgetCommands.dismissPath }.compactMap { $0.body["id"] as? String }
    #expect(dismissed == ["p:1", "p:3"], "\(dismissed)")
    // Wiersz schowany przez „clear finished” to zamknięty przez człowieka.
    #expect(read(r, ["session.place"], from: from("S-DECK-0001")) == ["session.place": "closed-by-person"])
    #expect(r.log.entries.map(\.key) == ["list.clear-finished"])
  }
}
