// WidgetModelTests (WP-DESKTOP DT-5; K0-77, K0-79, K0-80, K0-81, dec. 5): kropki po bokach wcięcia (pracujący /
// czeka / błąd / skończył), tarcza WYŁĄCZNIE z listy `watched` demona, pierścień z `tasks` albo bez miary, jedna linia
// „kto czeka”, kolejka alarmów z tonem (komentarz demona > wiersz > rodzaj alarmu) i nowe alarmy między migawkami.
import Foundation
import Testing
@testable import MOCore

private func agent(_ id: String, _ group: String, name: String = "", detail: String? = nil, text: String? = nil,
                   verdict: String? = nil, question: String? = nil, now: String? = nil, tasks: WidgetTasks? = nil,
                   lastActive: Double? = nil, closed: Bool = false, empty: Bool = false, watched: Bool? = nil,
                   elapsed: Double? = nil) -> WidgetAgent {
  WidgetAgent(id: id, name: name.isEmpty ? id : name, group: group, detailKind: detail, detailText: text,
              verdict: verdict,
              report: (question != nil || now != nil) ? WidgetReport(topic: "", now: now ?? "", question: question ?? "") : nil,
              tasks: tasks, elapsedMs: elapsed, lastActive: lastActive, closed: closed, empty: empty, watched: watched)
}

private func snap(_ agents: [WidgetAgent], watched: [String] = [], alarms: [WidgetAlarm] = []) -> AgentsSnapshot {
  AgentsSnapshot(now: 1_000, watched: watched, alarms: alarms, agents: agents)
}

@Suite struct WidgetModelTests {
  // MARK: kropki

  @Test func kropkiPoBokachWedlugGrupy() {
    let m = WidgetModel(snapshot: snap([
      agent("w1", "working"), agent("n1", "needs", detail: "answer"), agent("d1", "done", detail: "done"),
      agent("w2", "working"), agent("i1", "idle"), agent("t1", "terminal"), agent("e1", "needs", detail: "error"),
      agent("s1", "needs", detail: "asked", verdict: "stuck"), agent("x1", "cos-nowego"),
    ]))
    #expect(m.leftDots == [WidgetDot(agentId: "w1", kind: .working), WidgetDot(agentId: "w2", kind: .working)])
    // Prawa: czeka (bursztyn), potem błędy (czerwień), potem skończone (zieleń).
    #expect(m.rightDots.map(\.agentId) == ["n1", "e1", "s1", "d1"])
    #expect(m.rightDots.map(\.kind) == [.waiting, .failed, .failed, .done])
    #expect(m.leftOverflow == 0 && m.rightOverflow == 0 && m.focus == nil)
  }

  @Test func zamknieteIPusteBezKropek() {
    let m = WidgetModel(snapshot: snap([
      agent("w1", "working", closed: true), agent("w2", "working", empty: true), agent("d1", "done", closed: true),
    ]))
    #expect(m.leftDots.isEmpty && m.rightDots.isEmpty && m.waiting == nil)
  }

  @Test func nadmiarKropekJakoLiczba() {
    let many = (0..<9).map { agent("w\($0)", "working") } + (0..<7).map { agent("d\($0)", "done") }
    let m = WidgetModel(snapshot: snap(many))
    #expect(m.leftDots.count == WidgetModel.maxDotsPerSide && m.leftOverflow == 3)
    #expect(m.rightDots.count == WidgetModel.maxDotsPerSide && m.rightOverflow == 1)
  }

  // MARK: tarcza — tylko z watched (dec. 5)

  @Test func bezObserwowanegoBrakTarczy() {
    // Wiersz z `watched: true`, ale demon nie ma go na liście `watched`: tarczy nie ma (dec. 5: tylko z watched).
    let m = WidgetModel(snapshot: snap([agent("w1", "working", watched: true)], watched: []))
    #expect(m.focus == nil)
    #expect(m.leftDots.map(\.agentId) == ["w1"])           // kropki działają dalej
  }

  @Test func obserwowanyMaTarczeIPierscienZTasks() throws {
    let m = WidgetModel(snapshot: snap([
      agent("w1", "working", name: "Accessibility tests", detail: "doing", text: "Editing dock-page.ts",
            tasks: WidgetTasks(done: 3, total: 5, current: ""), elapsed: 720_000),
      agent("w2", "working"),
    ], watched: ["w1"]))
    let f = try #require(m.focus)
    #expect(f.agentId == "w1" && f.name == "Accessibility tests" && f.ring == .measured(done: 3, total: 5))
    #expect(f.ring.fraction == 0.6 && f.status == "Editing dock-page.ts" && f.elapsedMs == 720_000 && f.watchedCount == 1)
    #expect(m.leftDots.map(\.agentId) == ["w2"])           // agent z tarczy nie ma osobnej kropki
  }

  @Test func obserwowanyBezTasksPierscienBezMiary() throws {
    let m = WidgetModel(snapshot: snap([agent("w1", "working")], watched: ["w1"]))
    let f = try #require(m.focus)
    #expect(f.ring == .unmeasured && f.ring.fraction == nil)
    #expect(WidgetRing.measured(done: 1, total: 0).fraction == nil)
  }

  @Test func statusTarczyKolejnoscZrodel() throws {
    let a = WidgetModel(snapshot: snap([agent("a", "working", text: "detail", tasks: WidgetTasks(done: 1, total: 2, current: "Task now"))], watched: ["a"]))
    #expect(try #require(a.focus).status == "Task now")
    let w = WidgetModel(snapshot: snap([agent("w", "working", text: "detail", now: "Judge words")], watched: ["w"]))
    #expect(try #require(w.focus).status == "Judge words")
    // „Pyta”: pod nazwą pytanie (jak linia „kto czeka”, DT-6): pytanie sędziego > `detail.text` > słowa sędziego.
    let b = WidgetModel(snapshot: snap([agent("b", "needs", text: "detail", question: "Merge?", now: "Judge words")],
                                       watched: ["b"]))
    #expect(try #require(b.focus).status == "Merge?")
    #expect(try #require(b.focus).elapsedMs == nil)        // czas tury tylko dla pracującego
    let b2 = WidgetModel(snapshot: snap([agent("b2", "needs", text: "detail", now: "Judge words")], watched: ["b2"]))
    #expect(try #require(b2.focus).status == "detail")
    let c = WidgetModel(snapshot: snap([agent("c", "done", text: "  ")], watched: ["c"]))
    #expect(try #require(c.focus).status == "")
  }

  @Test func kilkuObserwowanychNajpilniejszy() throws {
    let rows = [agent("d1", "done"), agent("w1", "working"), agent("n1", "needs", detail: "decide"), agent("w2", "working")]
    let m = WidgetModel(snapshot: snap(rows, watched: ["d1", "w1", "n1", "w2"]))
    #expect(try #require(m.focus).agentId == "n1")          // pyta > pracuje > reszta
    #expect(try #require(m.focus).watchedCount == 4)
    let n = WidgetModel(snapshot: snap(rows, watched: ["w2", "d1", "w1"]))
    #expect(try #require(n.focus).agentId == "w2")          // remis: kolejność z `watched`
  }

  @Test func obserwowanyZamknietyAlboNieznanyBezTarczy() {
    let m = WidgetModel(snapshot: snap([agent("w1", "working", closed: true)], watched: ["w1", "c:znikl"]))
    #expect(m.focus == nil)
  }

  // MARK: „kto czeka”

  @Test func ktoCzekaJednaLiniaNajdluzejCzekajacy() throws {
    let m = WidgetModel(snapshot: snap([
      agent("w1", "working"),
      agent("n1", "needs", name: "Late", detail: "answer", text: "detail text", lastActive: 900),
      agent("n2", "needs", name: "Quarterly deck", detail: "answer", text: "x", question: "asks about slide 7", lastActive: 100),
      agent("e1", "needs", name: "Broken", detail: "error", text: "boom", lastActive: 10),
    ], watched: ["w1"]))
    let w = try #require(m.waiting)
    // Czekający na decyzję/odpowiedź przed błędami (urgent > fail), w obrębie najdłużej czekający.
    #expect(w.agentId == "n2" && w.name == "Quarterly deck" && w.text == "asks about slide 7" && w.tone == .urgent)
    #expect(w.more == 2)
  }

  @Test func ktoCzekaBezAgentaZTarczy() throws {
    let m = WidgetModel(snapshot: snap([
      agent("n1", "needs", detail: "answer", text: "first"), agent("n2", "needs", detail: "decide", text: "second"),
    ], watched: ["n1"]))
    #expect(try #require(m.focus).agentId == "n1")
    let w = try #require(m.waiting)
    #expect(w.agentId == "n2" && w.text == "second" && w.more == 0)
    #expect(WidgetModel(snapshot: snap([agent("n1", "needs")], watched: ["n1"])).waiting == nil)
  }

  @Test func ktoCzekaSameBledy() throws {
    let w = try #require(WidgetModel(snapshot: snap([agent("s1", "needs", detail: "stuck", text: "Seems stuck")])).waiting)
    #expect(w.tone == .fail && w.text == "Seems stuck")
  }

  // MARK: alarmy i ton

  @Test func tonAlarmuZWiersza() {
    let rows = [
      agent("d1", "done", detail: "done", verdict: "done_verified"), agent("n1", "needs", detail: "decide"),
      agent("e1", "needs", detail: "error"), agent("s1", "needs", detail: "asked", verdict: "stuck"),
      agent("c1", "done", detail: "claimed", verdict: "done_claimed"),
    ]
    let alarms = [
      WidgetAlarm(id: "d1", kind: "done", at: 10), WidgetAlarm(id: "n1", kind: "needs", at: 20),
      WidgetAlarm(id: "e1", kind: "needs", at: 30), WidgetAlarm(id: "s1", kind: "needs", at: 40),
      WidgetAlarm(id: "c1", kind: "done", at: 50),
    ]
    let m = WidgetModel(snapshot: snap(rows, watched: ["d1"], alarms: alarms))
    #expect(m.alarms.map(\.tone) == [.ok, .urgent, .fail, .fail, .ok])   // done_claimed = ok (rekomendacja zwiadu §5)
    #expect(m.topAlarmTone == .urgent)
  }

  @Test func komentarzDemonaWygrywaIBrakWierszaToRodzajAlarmu() {
    let alarms = [
      WidgetAlarm(id: "d1", kind: "done", at: 10, remark: WidgetRemark(tone: "fail", text: "Build failed, check the log.")),
      WidgetAlarm(id: "gone", kind: "needs", at: 5),
      WidgetAlarm(id: "gone2", kind: "done", at: 7, remark: WidgetRemark(tone: "nieznany", text: "x")),
    ]
    let m = WidgetModel(snapshot: snap([agent("d1", "done", name: "Build")], alarms: alarms))
    #expect(m.alarms.map(\.agentId) == ["gone", "gone2", "d1"])          // od najstarszego
    #expect(m.alarms.map(\.tone) == [.urgent, .ok, .fail])
    #expect(m.alarms[2].remark == "Build failed, check the log." && m.alarms[2].name == "Build")
    #expect(m.alarms[0].name == "" && m.alarms[0].remark == nil)
  }

  @Test func pierwszenstwoTonow() {
    #expect(WidgetTone.urgent.rank > WidgetTone.fail.rank && WidgetTone.fail.rank > WidgetTone.ok.rank)
    #expect(WidgetModel.empty.topAlarmTone == nil)
  }

  @Test func noweAlarmyMiedzyMigawkami() {
    let rows = [agent("w1", "done")]
    let first = WidgetModel(snapshot: snap(rows, watched: ["w1"], alarms: [WidgetAlarm(id: "w1", kind: "done", at: 10)]))
    #expect(first.newAlarms(since: nil).isEmpty)                            // alarm sprzed startu: bez rozwijania
    #expect(first.newAlarms(since: first).isEmpty)
    let again = WidgetModel(snapshot: snap(rows, watched: ["w1"], alarms: [WidgetAlarm(id: "w1", kind: "needs", at: 20)]))
    #expect(again.newAlarms(since: first).map(\.key) == ["w1@20"])           // ten sam agent, nowe `at` = nowy alarm
    let acked = WidgetModel(snapshot: snap(rows, watched: ["w1"]))
    #expect(acked.alarms.isEmpty && acked.newAlarms(since: again).isEmpty)  // ack (z modułu albo widgetu) znika
    let both = WidgetModel(snapshot: snap(rows, watched: ["w1"], alarms: [
      WidgetAlarm(id: "w1", kind: "needs", at: 20), WidgetAlarm(id: "w2", kind: "done", at: 30),
    ]))
    #expect(both.newAlarms(since: again).map(\.agentId) == ["w2"])
  }

  // MARK: plik żywego kształtu (dekoder + model razem)

  @Test func zDokumentuJSON() throws {
    let rows = [
      widgetRowJSON(id: "c:aaaaaaaa-1", name: "Accessibility tests", group: "working", text: "Editing dock-page.ts",
                    tasks: #"{"done":3,"total":5,"current":""}"#, watched: true),
      widgetRowJSON(id: "c:bbbbbbbb-2", name: "Quarterly deck", group: "needs", detail: "answer", text: "x",
                    report: #"{"topic":"","now":"","question":"asks about slide 7"}"#),
      widgetRowJSON(id: "c:cccccccc-3", name: "Notes", group: "done", detail: "done"),
      widgetRowJSON(id: "c:dddddddd-4", name: "Old", group: "idle", detail: "done", closed: true),
    ]
    let s = try AgentsSnapshot.decode(widgetAgentsJSON(rows: rows, watched: ["c:aaaaaaaa-1"]))
    let m = WidgetModel(snapshot: s)
    #expect(m.focus?.name == "Accessibility tests" && m.focus?.ring == .measured(done: 3, total: 5))
    #expect(m.leftDots.isEmpty)
    #expect(m.rightDots.map(\.kind) == [.waiting, .done])
    #expect(m.waiting?.text == "asks about slide 7" && m.waiting?.more == 0)
    #expect(m.daemonNow == 1_767_225_600_000)
  }
}
