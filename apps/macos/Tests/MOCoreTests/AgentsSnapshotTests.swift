// AgentsSnapshotTests (WP-DESKTOP DT-5; R1): dekodowanie trasy agentów dla widgetu. Plik wzorcowy demona
// `core/packages/daemon/src/hooks/fixtures/api-agents.json` (kształt odpowiedzi, `agents: []`; brak `core` → test
// pominięty z komunikatem, jak `DaemonJSONTests`) oraz ręczny dokument w kształcie żywej odpowiedzi (37 pól wiersza
// z `DockAgent`, `dock-server.ts:37-106`; wartości zmyślone, bez danych z prawdziwego Maca).
// Stary demon (bez pól focus), `null` jako brak, nieznane pola, zły wiersz pomijany, zły korzeń = błąd; ścieżka
// odczytu zawsze z `monitor=1`.
import Foundation
import Testing
@testable import MOCore

/// Wiersz w pełnym kształcie `DockAgent` (wszystkie pola, także te, których widget nie czyta).
func widgetRowJSON(id: String, name: String, group: String, detail: String = "doing", text: String = "",
                   verdict: String? = nil, report: String = "null", tasks: String = "null", watched: Bool = false,
                   closed: Bool = false, empty: Bool = false, lastActive: Int = 1_767_225_000_000,
                   elapsed: String = "null") -> String {
  let v = verdict.map { "\"\($0)\"" } ?? "null"
  return """
  {"id":"\(id)","sessionId":"00000000-0000-4000-8000-000000000001","name":"\(name)","glyphSvg":"<svg/>",
   "group":"\(group)","kind":"interactive","detail":{"kind":"\(detail)","text":"\(text)"},"meta":"opus","certainty":"certain",
   "ageMs":1200,"elapsedMs":\(elapsed),"inPlugin":true,"active":true,"workflows":[],"where":"Obsidian · terminal 1/2",
   "verdict":\(v),"verdictAt":null,"report":\(report),"judging":false,"empty":\(empty),"nudge":null,"lastNudge":null,
   "activity":[1767225000000],"errors":[],"feed":[{"at":1767225000000,"text":"x"}],"activityTruncated":false,
   "networkError":false,"tasks":\(tasks),"cwd":"/HOME/proj","model":"opus 4.7","lastActive":\(lastActive),
   "closed":\(closed),"closedAt":null,"resumable":false,"project":{"id":"p1","label":"Proj"},"branch":"main",
   "canInterrupt":false,"watched":\(watched)}
  """
}

/// Odpowiedź w kształcie żywej (`now`, `watched`, `alarms`, `closing`, `settings`, `commander`, `spawn`, `net`, …).
func widgetAgentsJSON(rows: [String], watched: [String] = [], alarms: String = "[]", closing: String = "[]") -> Data {
  let w = watched.map { "\"\($0)\"" }.joined(separator: ",")
  return Data("""
  {"now":1767225600000,"build":"dev","master":{"judge":true},"agents":[\(rows.joined(separator: ","))],
   "net":{"online":true,"target":"api.anthropic.com","checkedAt":1767225600000,"outages":[],"stalled":[]},
   "owner":{"idleMs":1000},"judge":{"queued":0,"running":0,"callsLastHour":1,"capPerHour":60},"hidden":0,
   "settings":{"theme":"dark","alarmSound":true},
   "commander":{"name":"Glauka","plannerAvailable":true,"directAvailable":true,"maxMessageChars":4000,
     "voice":{"backend":"auto","language":"pl"}},
   "settled":[],"routines":{"enabled":false},"watched":[\(w)],"alarms":\(alarms),"closing":\(closing),
   "projects":[],"spawn":{"available":true,"providers":["claude"]},"monitorOnly":true,"serverInstanceId":"s1",
   "nowaSekcja":{"x":1}}
  """.utf8)
}

@Suite struct AgentsSnapshotTests {
  @Test func sciezkaZawszeZMonitor() {
    #expect(AgentsSnapshot.path == "/api/agents?monitor=1")
    #expect(AgentsSnapshot.path.contains("monitor=1"))
  }

  @Test(.enabled(if: hooksFixturesDir != nil, fixturesMissing))
  func plikWzorcowyDemona() throws {
    let s = try AgentsSnapshot.decode(try fixtureData("api-agents"))
    #expect(s.now != nil)
    #expect(s.watched.isEmpty && s.alarms.isEmpty && s.closing.isEmpty && s.droppedRows == 0)
    #expect(s.alarmSound != nil && s.voiceLanguage != nil && s.plannerAvailable != nil && s.spawnAvailable != nil)
    var expected = WidgetModel(daemonNow: s.now)                       // pusty widget + ustawienia z migawki
    expected.glauka = s.glauka
    expected.alarmSound = s.alarmSound
    expected.plannerAvailable = s.plannerAvailable
    expected.mine = s.mine                                            // R2: wzorzec core od feat/widget-runda2 niesie `mine`
    // R3 C1: wzorzec core od feat/r3-skupienie niesie `focusMode`, `workflowEnds`, `away` (puste, obecność).
    expected.focusMode = s.focusMode
    expected.workflowEnds = s.workflowEnds
    expected.away = s.away
    // FOLLOW: `projects[]` (pusta lista we wzorcu) i — od C-0 — `follow`, `groups` (pola z wzorca core).
    expected.projects = s.projects
    expected.follow = s.follow
    expected.groups = s.groups
    // Okna czekające na człowieka (`asks`): pusta lista we wzorcu.
    expected.asks = s.asks
    #expect(s.asks == [])
    #expect(s.focusMode?.tabs.isEmpty == true && s.workflowEnds?.isEmpty == true && s.away?.state == .present)
    #expect(WidgetModel(snapshot: s) == expected)
  }

  @Test func pelnyKsztaltWiersza() throws {
    let rows = [
      widgetRowJSON(id: "c:aaaaaaaa-1", name: "Accessibility tests", group: "working", detail: "doing",
                    text: "Editing dock-page.ts", tasks: #"{"done":3,"total":5,"current":"Run tests"}"#, watched: true,
                    elapsed: "720000"),
      widgetRowJSON(id: "c:bbbbbbbb-2", name: "Quarterly deck", group: "needs", detail: "answer", text: "asks",
                    verdict: "needs_input",
                    report: #"{"topic":"Deck","now":"Waiting","question":"asks about slide 7"}"#),
    ]
    let alarms = #"[{"id":"c:aaaaaaaa-1","kind":"done","at":1767225500000,"remark":{"tone":"ok","text":"Tests pass."}}]"#
    let closing = #"[{"closeId":"0f0e0d0c-0b0a-4908-8706-050403020100","ids":["c:bbbbbbbb-2"],"at":1767225605000}]"#
    let s = try AgentsSnapshot.decode(widgetAgentsJSON(rows: rows, watched: ["c:aaaaaaaa-1"], alarms: alarms,
                                                       closing: closing))
    #expect(s.now == 1_767_225_600_000)
    #expect(s.watched == ["c:aaaaaaaa-1"])
    #expect(s.agents.count == 2 && s.droppedRows == 0)
    let a = s.agents[0]
    #expect(a.id == "c:aaaaaaaa-1" && a.name == "Accessibility tests" && a.group == "working")
    #expect(a.detailKind == "doing" && a.detailText == "Editing dock-page.ts" && a.elapsedMs == 720_000)
    #expect(a.tasks == WidgetTasks(done: 3, total: 5, current: "Run tests") && a.tasks?.fraction == 0.6)
    #expect(a.watched == true && !a.closed && !a.empty && a.isLive && a.verdict == nil && a.report == nil)
    let b = s.agents[1]
    #expect(b.verdict == "needs_input" && b.report == WidgetReport(topic: "Deck", now: "Waiting", question: "asks about slide 7"))
    #expect(s.alarms == [WidgetAlarm(id: "c:aaaaaaaa-1", kind: "done", at: 1_767_225_500_000,
                                     remark: WidgetRemark(tone: "ok", text: "Tests pass."))])
    #expect(s.closing == [WidgetClosing(closeId: "0f0e0d0c-0b0a-4908-8706-050403020100", ids: ["c:bbbbbbbb-2"],
                                        at: 1_767_225_605_000)])
    #expect(s.alarmSound == true && s.voiceLanguage == "pl" && s.plannerAvailable == true)
    #expect(s.maxMessageChars == 4000 && s.spawnAvailable == true && s.netOnline == true)
  }

  @Test func staryDemonBezPolFocus() throws {
    // Przed rundą focus: brak `watched`, `alarms`, `closing`, `tasks`, `watched` w wierszu.
    let json = #"{"now":1,"agents":[{"id":"c:cccccccc-3","name":"Old","group":"working","detail":{"kind":"doing","text":""}}]}"#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.watched.isEmpty && s.alarms.isEmpty && s.closing.isEmpty)
    #expect(s.agents.count == 1 && s.agents[0].watched == nil && s.agents[0].tasks == nil)
    #expect(s.alarmSound == nil && s.voiceLanguage == nil && s.spawnAvailable == nil)
  }

  @Test func nullJakoBrakINieznanePola() throws {
    let json = #"""
    {"now":null,"watched":null,"alarms":null,"closing":null,"settings":null,"commander":{"voice":null},
     "agents":[{"id":"c:dddddddd-4","name":null,"group":"idle","detail":null,"tasks":null,"report":null,"verdict":null,
                "closed":null,"empty":null,"nowePole":[1,2,3]}],"cosNowego":true}
    """#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.now == nil && s.watched.isEmpty && s.agents.count == 1)
    let a = s.agents[0]
    #expect(a.name == "" && a.detailKind == nil && a.tasks == nil && a.report == nil && !a.closed && !a.empty)
  }

  @Test func zlyWierszPominietyResztaZostaje() throws {
    let rows = [
      #"{"id":"c:eeeeeeee-5","group":"working","tasks":{"done":"trzy","total":5}}"#,   // zły typ w tasks
      #"{"name":"bez id","group":"done"}"#,                                         // brak id
      #""tekst zamiast obiektu""#,                                                  // nie obiekt: pomijany bez liczenia
      widgetRowJSON(id: "c:ffffffff-6", name: "Good", group: "done", detail: "done"),
    ]
    let alarms = #"[{"id":"c:ffffffff-6","kind":"done","at":5},{"kind":"needs"},{"id":"x","kind":"done","remark":{"tone":"ok"}}]"#
    let s = try AgentsSnapshot.decode(widgetAgentsJSON(rows: rows, alarms: alarms))
    #expect(s.agents.map(\.id) == ["c:ffffffff-6"] && s.droppedRows == 2)
    #expect(s.alarms.map(\.id) == ["c:ffffffff-6", "x"])
    #expect(s.alarms[1].remark == nil && s.alarms[1].at == 0)      // komentarz bez tekstu = brak komentarza
  }

  @Test func zlyKorzenToBlad() {
    #expect(throws: DaemonJSONError.self) { try AgentsSnapshot.decode(Data("[]".utf8)) }
    #expect(throws: DaemonJSONError.self) { try AgentsSnapshot.decode(Data("nie json".utf8)) }
    #expect(throws: DaemonJSONError.self) { try AgentsSnapshot.decode(Data()) }
  }

  @Test func zleTypyListNaGorzeDajaPuste() throws {
    let json = #"{"watched":"c:aaaaaaaa-1","alarms":{"id":"x"},"agents":7,"closing":[1,2]}"#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.watched.isEmpty && s.alarms.isEmpty && s.agents.isEmpty && s.closing.isEmpty)
  }
}
