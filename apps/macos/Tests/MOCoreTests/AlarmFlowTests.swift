// AlarmFlowTests (WP-DESKTOP DT-7; K0-81, R9): alarm obserwowanego na atrapie → widget rozszerzony na `alarmMs` → potem
// kropka do kliknięcia; ack znika z kolejki dopiero po 200 (nie po kliknięciu); ack z modułu (wpis zniknął z migawki)
// zdejmuje alarm przy następnym odczycie; błąd ack (403 peer guard, brak połączenia) zwraca wpis; kolejka „1 z N”
// urgent > fail > ok, najnowszy pierwszy; świeży alarm przestawia kursor.
import Foundation
import Testing
@testable import MOCore

private func item(_ id: String, _ kind: String = "done", at: Double = 10, tone: WidgetTone = .ok,
                  remark: String? = nil) -> WidgetAlarmItem {
  WidgetAlarmItem(agentId: id, kind: kind, at: at, tone: tone, name: id.uppercased(), remark: remark)
}

@Suite struct AlarmFlowTests {
  @Test func alarmRozszerzaPotemKropka() {
    // Atrapa demona: migawka bez alarmu, potem z alarmem obserwowanego.
    let rows = [WidgetAgent(id: "w1", name: "Tests", group: "done")]
    let m0 = WidgetModel(snapshot: AgentsSnapshot(now: 1, watched: ["w1"], agents: rows))
    let m1 = WidgetModel(snapshot: AgentsSnapshot(now: 2, watched: ["w1"], alarms: [WidgetAlarm(id: "w1", kind: "done", at: 2)],
                                                 agents: rows))
    var flow = AlarmFlow()
    var machine = WidgetStateMachine()
    flow.update(alarms: m0.alarms, fresh: m0.newAlarms(since: nil))
    let fresh = m1.newAlarms(since: m0)
    flow.update(alarms: m1.alarms, fresh: fresh)
    #expect(fresh.count == 1)
    machine.handle(.alarm, now: 0)
    #expect(machine.presentation == .expanded && machine.reason == .alarm)
    let open = WidgetViewState.make(model: m1, reason: machine.reason, flow: flow, link: .up)
    #expect(open.body?.kind == .alarm && open.body?.head?.status == "Done")
    machine.tick(now: machine.timing.alarmMs)
    #expect(machine.presentation == .resting)
    // Po rozszerzeniu: zielona kropka do kliknięcia w lewym skrzydle — od ANIM to motyw obserwowanego (ptaszek →
    // kropka), który niesie jego alarm (klik = ack), bez drugiej kropki obok.
    let rest = WidgetViewState.make(model: m1, reason: machine.reason, flow: flow, link: .up)
    #expect(rest.body == nil)
    #expect(rest.left == [.motif(.finished(alarmKey: "w1@2", sending: false))])
  }

  @Test func ackZnikaDopieroPo200() {
    var f = AlarmFlow()
    f.update(alarms: [item("a")])
    #expect(f.requestAck(key: "a@10") == "a")
    #expect(f.queue.map(\.key) == ["a@10"] && f.isSending("a@10"))   // klik: nadal w kolejce
    #expect(f.requestAck(key: "a@10") == nil)                        // drugi klik nie wysyła drugi raz
    f.ackFinished(key: "a@10", status: 200)
    #expect(f.queue.isEmpty && f.current == nil)
    // Migawka sprzed ack nadal niesie wpis: zostaje ukryty.
    f.update(alarms: [item("a")])
    #expect(f.queue.isEmpty)
    // Demon zdjął: koniec historii.
    f.update(alarms: [])
    #expect(f.queue.isEmpty && f.acks.isEmpty)
  }

  @Test func bladAckZwracaWpis() {
    for status in [403, 501, 500] as [Int?] + [nil] {
      var f = AlarmFlow()
      f.update(alarms: [item("a")])
      _ = f.requestAck(key: "a@10")
      f.ackFinished(key: "a@10", status: status)
      #expect(f.queue.map(\.key) == ["a@10"] && !f.isSending("a@10") && f.lastAckFailure == "a@10")
      #expect(f.requestAck(key: "a@10") == "a")                      // można spróbować jeszcze raz
    }
  }

  @Test func ackZModuluZnikaPrzyNastepnymOdczycie() {
    var f = AlarmFlow()
    f.update(alarms: [item("a"), item("b", at: 11)])
    f.update(alarms: [item("b", at: 11)])                            // ack z modułu / strony
    #expect(f.queue.map(\.agentId) == ["b"])
  }

  @Test func potwierdzonyAleDemonGoTrzymaWraca() {
    var f = AlarmFlow()
    f.update(alarms: [item("a")])
    _ = f.requestAck(key: "a@10")
    f.ackFinished(key: "a@10", status: 200)
    for _ in 0..<(AlarmFlow.staleSnapshots - 1) {
      f.update(alarms: [item("a")])
      #expect(f.queue.isEmpty)
    }
    f.update(alarms: [item("a")])
    #expect(f.queue.map(\.key) == ["a@10"])                          // nie gubimy alarmu po cichu
  }

  @Test func kolejkaPilnoscINajnowszy() {
    var f = AlarmFlow()
    f.update(alarms: [item("ok1", at: 5), item("ok2", at: 9), item("u", "needs", at: 1, tone: .urgent),
                      item("x", "needs", at: 3, tone: .fail)])
    #expect(f.queue.map(\.agentId) == ["u", "x", "ok2", "ok1"])
    #expect(f.current?.agentId == "u")
    #expect(f.position! == (1, 4))
    f.next(); f.next()
    #expect(f.current?.agentId == "ok2" && f.position! == (3, 4))
    f.next(); f.next()
    #expect(f.current?.agentId == "u")                               // cyklicznie
  }

  @Test func swiezyAlarmPrzestawiaKursor() {
    var f = AlarmFlow()
    f.update(alarms: [item("u", "needs", at: 1, tone: .urgent)])
    let nowy = item("d", at: 20)
    f.update(alarms: [item("u", "needs", at: 1, tone: .urgent), nowy], fresh: [nowy])
    #expect(f.current?.agentId == "d" && f.position! == (2, 2))
    // Kursor znika z kolejki → pierwszy.
    f.update(alarms: [item("u", "needs", at: 1, tone: .urgent)])
    #expect(f.current?.agentId == "u")
  }

  @Test func nowyAlarmTegoSamegoAgentaToNowyWpis() {
    var f = AlarmFlow()
    f.update(alarms: [item("a", at: 10)])
    _ = f.requestAck(key: "a@10")
    f.ackFinished(key: "a@10", status: 200)
    f.update(alarms: [item("a", "needs", at: 30, tone: .urgent)], fresh: [item("a", "needs", at: 30, tone: .urgent)])
    #expect(f.queue.map(\.key) == ["a@30"] && f.current?.kind == "needs")
  }

  @Test func zadanieAck() throws {
    #expect(AlarmFlow.ackPath == "/api/alarm/ack")
    let o = try JSONSerialization.jsonObject(with: AlarmFlow.ackBody(agentId: "c:1")) as? [String: String]
    #expect(o == ["id": "c:1"])
  }

  @Test func resetCzysci() {
    var f = AlarmFlow()
    f.update(alarms: [item("a")])
    _ = f.requestAck(key: "a@10")
    f.reset()
    #expect(f == AlarmFlow())
  }
}
