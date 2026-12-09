// Dymek i karty widgetu (WP-DESKTOP DT-11; K0-58, K0-62, K0-84): `spawn` nie startuje bez kliknięcia Start, `deliveries`
// nie wychodzą bez Send, Cancel nic nie wysyła, Undo w 5 s → `POST /api/close/undo`, po 5 s niedostępne („Too late”),
// 410 → „Too late”, uczciwa druga linia (demon pominął pracującego agenta), odpowiedź czytana raz, stany błędu po
// angielsku (bez polskich komunikatów demona), chowanie po czasie, karta bez pola tekstowego (tylko podgląd).
import Foundation
import Testing
@testable import MOCore

private func plan(_ reply: String = "Done.", deliveries: [CommanderDelivery] = [], actions: [CommanderAction] = [],
                  spawn: CommanderSpawn? = nil) -> CommanderPlan {
  CommanderPlan(id: "plan-1", reply: reply, deliveries: deliveries, actions: actions, spawn: spawn, expiresAt: 0)
}

private let deck = CommanderDelivery(agentId: "p:0:3", agentName: "Quarterly deck", prompt: "Fix slide 7.")
private let docs = CommanderDelivery(agentId: "p:0:4", agentName: "Docs", prompt: "Update the README.")
private let landing = CommanderSpawn(project: "p_1a2b3c4d", projectLabel: "landing", prompt: "Fix the README links", provider: "claude")

private final class M {
  var m = BubbleModel()
  var effects: [BubbleEffect] = []
  func planned(_ r: CommanderPlanReply, _ t: Double) { effects += m.planned(r, now: t) }
  func confirm(_ t: Double) -> [BubbleEffect] { m.tapConfirm(now: t) }
  var s: BubbleState? { m.state }
}

private func posts(_ e: [BubbleEffect]) -> [BubbleEffect] {
  e.filter { if case .log = $0 { return false }; if case .speak = $0 { return false }; return true }
}

struct BubbleModelTests {
  @Test func odpowiedzCzytanaRazIChowanaPoCzasie() {
    let x = M()
    x.m.asking(now: 0)
    #expect(x.s?.thinking == true)
    x.planned(CommanderPlanReply(plan: plan("Two agents are done.")), 100)
    #expect(x.effects.filter { $0 == .speak("Two agents are done.") }.count == 1)
    #expect(posts(x.effects).isEmpty)
    #expect(x.s?.text == "Two agents are done." && x.s?.tone == .reply && x.s?.thinking == false)
    #expect(x.m.needsTick)
    x.m.tick(now: 100 + BubbleModel.replyHoldMs - 1)
    #expect(x.s != nil)
    x.m.tick(now: 100 + BubbleModel.replyHoldMs)
    #expect(x.s == nil)
  }

  @Test func wysylkaTylkoPoKliknieciuSend() {
    let x = M()
    x.planned(CommanderPlanReply(plan: plan("I'll ask Quarterly deck.", deliveries: [deck])), 0)
    #expect(posts(x.effects).isEmpty)                              // nic nie wyszło samo
    guard case let .send(planId, d, .ready)? = x.s?.card else { Issue.record("brak karty"); return }
    #expect(planId == "plan-1" && d == [deck])
    #expect(x.s?.card?.title == "Send to Quarterly deck")
    #expect(x.s?.card?.preview == "Fix slide 7.")
    #expect(x.s?.card?.confirmLabel == "Send")
    // Karta nie znika sama, nawet po długim czasie.
    x.m.tick(now: 10 * 60_000)
    #expect(x.s?.card != nil)
    #expect(x.confirm(1000) == [.send(planId: "plan-1")])
    #expect(x.s?.card?.phase == .working)
    #expect(x.confirm(1001) == [])                                 // podwójny klik nie wysyła drugi raz
    x.m.dismiss()
    #expect(x.s != nil)                                            // żądanie w drodze: dymek zostaje
    _ = x.m.sent(.success(CommanderSendReply(ok: true, results: [CommanderSendResult(agentId: "p:0:3", agentName: "Quarterly deck", ok: true)])), now: 1200)
    #expect(x.s?.text == "Sent to Quarterly deck." && x.s?.tone == .info && x.s?.card == nil)
  }

  /// Dwa szkice: `↵` wysyła tylko wybrany, wysłany zostaje linią z godziną, drugi czeka na swój `↵`.
  @Test func dwaSzkiceWysylanePojedynczo() {
    let x = M()
    x.m.asking(now: 0, text: "fix the deck and the docs")
    x.planned(CommanderPlanReply(plan: plan("Two drafts.", deliveries: [deck, docs])), 0)
    #expect(x.s?.asked == "fix the deck and the docs")
    #expect(x.m.tapConfirm(now: 10, agentId: "p:0:3") == [.sendOne(planId: "plan-1", agentId: "p:0:3")])
    _ = x.m.sent(.success(CommanderSendReply(ok: true, results: [CommanderSendResult(agentId: "p:0:3", agentName: "Quarterly deck", ok: true)])), now: 20, at: 0)
    guard case let .send(_, d, .ready)? = x.s?.card else { Issue.record("drugi szkic zniknął"); return }
    #expect(d == [docs])
    #expect(x.s?.sent == [SentDraft(name: "Quarterly deck", at: 0)])
    #expect(x.m.tapConfirm(now: 30, agentId: "p:0:4") == [.send(planId: "plan-1")])
  }

  /// Odbiór W10: A i B do różnych adresatów; wybór A, potem B i wysyłka B, powrót do A. A zachowuje treść i adresata,
  /// jego wysyłka albo anulowanie wykonuje się raz.
  @Test func dwaSzkiceScenariuszOdbioru() {
    for sendA in [true, false] {
      let x = M()
      x.m.asking(now: 0, text: "fix the deck and the docs")
      x.planned(CommanderPlanReply(plan: plan("Two drafts.", deliveries: [deck, docs])), 0)
      // Widok trzyma wybór tak jak `GlaukaReplySurface.syncList`.
      var list = GlaukaDraftList.from(x.s!.card!)
      #expect(list.current?.id == "p:0:3")
      list.select(id: "p:0:4")                                   // zmiana wyboru: A → B
      #expect(list.current?.prompt == "Update the README." && list.current?.name == "Docs")
      x.m.tapPark(now: 5); x.m.tapOpen(now: 6)                   // esc i ↵ open niczego nie zmieniają
      #expect(x.m.tapConfirm(now: 10, agentId: list.current?.id) == [.sendOne(planId: "plan-1", agentId: "p:0:4")])
      _ = x.m.sent(.success(CommanderSendReply(ok: true, results: [CommanderSendResult(agentId: "p:0:4", agentName: "Docs", ok: true)])), now: 20, at: 0)
      let keep = list.current?.id
      list = GlaukaDraftList.from(x.s!.card!)
      if let k = keep { list.select(id: k) }
      // Powrót do A: ta sama treść i ten sam adresat.
      #expect(list.current?.id == "p:0:3" && list.current?.name == "Quarterly deck" && list.current?.prompt == "Fix slide 7.")
      guard case let .send(_, d, .ready)? = x.s?.card else { Issue.record("A zniknął"); continue }
      #expect(d == [deck])
      #expect(x.s?.sent == [SentDraft(name: "Docs", at: 0)])
      if sendA {
        #expect(x.m.tapConfirm(now: 30, agentId: list.current?.id) == [.send(planId: "plan-1")])
        #expect(x.m.tapConfirm(now: 31, agentId: list.current?.id) == [])   // drugi ↵: nic
      } else {
        x.m.tapCancel(now: 30)
        #expect(x.s?.card == nil)
        #expect(x.m.tapConfirm(now: 31, agentId: "p:0:3") == [])
        x.m.tapCancel(now: 32)
        #expect(x.s?.card == nil && x.s?.sent == [SentDraft(name: "Docs", at: 0)])
      }
    }
  }

  /// `esc` odkłada szkic (nic nie wychodzi), `↵ open` go przywraca.
  @Test func odlozonySzkic() {
    let x = M()
    x.planned(CommanderPlanReply(plan: plan(deliveries: [deck])), 0)
    x.m.tapPark(now: 1)
    #expect(x.s?.parked == true && x.s?.card != nil)
    #expect(GlaukaReplyRows.keys(state: x.s!, now: 1).text == "↵ open|⌘⌫ discard|esc")
    x.m.tapOpen(now: 2)
    #expect(x.s?.parked == false)
  }

  @Test func cancelNicNieWysyla() {
    let x = M()
    x.planned(CommanderPlanReply(plan: plan(deliveries: [deck, docs])), 0)
    #expect(x.s?.card?.title == "Send to Quarterly deck and Docs")
    x.m.tapCancel(now: 10)
    #expect(x.s?.card == nil)
    #expect(x.confirm(20) == [])
    #expect(posts(x.effects).isEmpty)
  }

  @Test func spawnNieStartujeBezKlikniecia() {
    let x = M()
    x.planned(CommanderPlanReply(plan: plan("I can start an agent in landing.", spawn: landing)), 0)
    #expect(posts(x.effects).isEmpty)
    guard case let .start(s, .ready)? = x.s?.card else { Issue.record("brak karty Start"); return }
    #expect(s == landing)
    #expect(x.s?.card?.title == "Start Claude in landing")
    #expect(x.s?.card?.confirmLabel == "Start")
    #expect(x.s?.card?.preview == "Fix the README links")
    for t in stride(from: 0.0, through: 30 * 60_000, by: 60_000) { x.m.tick(now: t) }   // bez trybu auto: czas nic nie robi
    #expect(posts(x.effects).isEmpty)
    #expect(x.confirm(1) == [.spawn(landing)])
    _ = x.m.spawned(.success(SpawnReply(spawnId: "s_1", provider: "claude", target: "obsidian", id: "p:0:7", projectLabel: "landing")), now: 2)
    #expect(x.s?.text == "Started in landing.")
  }

  @Test func bledySpawnPoAngielsku() {
    let cases: [(CommanderFailure, String)] = [
      (.rateLimited(retryAfterMs: 41000), "Too many new agents. Try again in 41 s."),
      (.conflict("no-host"), "Open Obsidian to start agents there."),
      (.conflict("provider-unavailable"), "That agent isn't installed on this Mac."),
      (.conflict("limit"), "Too many agents are running."),
      (.noPermission("agent-caller"), "No permission. Start modularOS from Finder, not from an agent's terminal."),
      (.notFound("unknown-project"), "That project is gone."),
    ]
    for (f, text) in cases {
      let x = M()
      x.planned(CommanderPlanReply(plan: plan(spawn: landing)), 0)
      _ = x.confirm(1)
      _ = x.m.spawned(.failure(f), now: 2)
      #expect(x.s?.text == text && x.s?.tone == .error, "\(f)")
    }
  }

  @Test func undoW5sIPoCzasieTooLate() {
    let x = M()
    let r = CommanderPlanReply(plan: plan("Closed Quarterly deck.", actions: [.close(ids: ["p:0:3"])]),
                               undo: CloseHandle(closeId: "c_5d1e2f3a", ids: ["p:0:3"], at: 0),
                               actionResults: [CommanderActionResult(kind: "close", ids: ["p:0:3"], ok: true)])
    x.planned(r, 1000)
    let u = try? #require(x.s?.undo)
    #expect(u?.count == 1 && u?.secondsLeft(at: 1000) == 5 && u?.secondsLeft(at: 5500) == 1)
    #expect(x.s?.note == nil)
    #expect(x.m.tapUndo(now: 5999) == [.undo(closeId: "c_5d1e2f3a")])
    #expect(x.m.tapUndo(now: 5999) == [])                          // drugi klik w trakcie: nic
    _ = x.m.undone(.success(()), now: 6100)
    #expect(x.s?.text == "Close cancelled.")

    // Po 5 s: Undo niedostępne bez żądania.
    let y = M()
    y.planned(r, 0)
    #expect(y.m.tapUndo(now: BubbleModel.undoWindowMs) == [.log("glauka.undo late")])
    // Odpowiedź zostaje, „Too late…” dochodzi drugą linią.
    #expect(y.s?.text == "Closed Quarterly deck." && y.s?.undo == nil)
    #expect(y.s?.note == "Too late. Resume brings it back.")

    // Takt zdejmuje Undo po czasie.
    let z = M()
    z.m.asking(now: 0, text: "close the deck")
    z.planned(r, 0)
    z.m.tick(now: 4999)
    #expect(z.s?.undo != nil)
    z.m.tick(now: 5000)
    #expect(z.s?.undo == nil && z.s?.text == "Closed Quarterly deck.")
    #expect(z.s?.note == "Too late. Resume brings it back." && z.s?.asked == "close the deck")

    // 410 z demona (wyścig na granicy okna) → „Too late”.
    let w = M()
    w.planned(r, 0)
    _ = w.m.tapUndo(now: 4900)
    _ = w.m.undone(.failure(.tooLate), now: 5100)
    #expect(w.s?.text == "Closed Quarterly deck." && w.s?.note == "Too late. Resume brings it back.")
  }

  @Test func uczciwaDrugaLinia() {
    let x = M()
    let r = CommanderPlanReply(plan: plan("Closed both.", actions: [.close(ids: ["p:0:3", "p:0:4"]), .watch(id: "p:0:9", on: true)]),
                               undo: CloseHandle(closeId: "c_1", ids: ["p:0:3"], at: 0),
                               actionResults: [CommanderActionResult(kind: "close", ids: ["p:0:3"], ok: true),
                                               CommanderActionResult(kind: "close", ids: ["p:0:4"], ok: false, error: "needs-confirm"),
                                               CommanderActionResult(kind: "watch", ids: ["p:0:9"], ok: false, error: "limit")])
    x.planned(r, 0)
    #expect(x.s?.undo?.count == 1 && x.s?.undo?.asked == 2)
    #expect(x.s?.note == "One agent is still working. Close it on the board. Already watching 5.")
  }

  @Test func bledyPlanuPoAngielsku() {
    let cases: [(CommanderFailure, String)] = [
      (.busy, "Glauka is still answering. Try again in a moment."),
      (.unavailable, "Glauka isn't available right now."),
      (.unreachable, "The board isn't running."),
      (.timeout, "The board didn't answer in time."),
      (.tooLong(max: 4000), "Too long for Glauka (max 4000 characters)."),
      (.forbidden, "modularOS can't talk to the board. Update the app."),
      (.status(500), "Glauka couldn't answer. Nothing was done."),
    ]
    for (f, text) in cases {
      var m = BubbleModel()
      m.asking(now: 0)
      let e = m.planFailed(f, now: 1)
      #expect(m.state?.text == text && m.state?.tone == .error, "\(f)")
      #expect(!e.contains { if case .speak = $0 { return true }; return false })   // błędy nie są czytane
      #expect(text.unicodeScalars.allSatisfy { $0.isASCII })
    }
  }

  @Test func wysylkaCzesciowaIWygasla() {
    let x = M()
    x.planned(CommanderPlanReply(plan: plan(deliveries: [deck, docs])), 0)
    _ = x.confirm(1)
    _ = x.m.sent(.success(CommanderSendReply(ok: false, results: [CommanderSendResult(agentId: "p:0:3", agentName: "Quarterly deck", ok: true),
                                                                   CommanderSendResult(agentId: "p:0:4", agentName: "Docs", ok: false)])), now: 2)
    #expect(x.s?.text == "Not sent to Docs. Open the terminal.")
    let y = M()
    y.planned(CommanderPlanReply(plan: plan(deliveries: [deck])), 0)
    _ = y.confirm(1)
    _ = y.m.sent(.failure(.expired), now: 2)
    #expect(y.s?.text == "This plan expired. Ask again.")
  }

  @Test func wynikBezKartyPomijany() {
    var m = BubbleModel()
    #expect(m.sent(.failure(.expired), now: 0) == [])
    #expect(m.spawned(.failure(.unavailable), now: 0) == [])
    #expect(m.undone(.failure(.tooLate), now: 0) == [])
    #expect(m.tapUndo(now: 0) == [])
    #expect(m.tapConfirm(now: 0) == [])
    #expect(m.state == nil)
  }

  @Test func dismissChowa() {
    var m = BubbleModel()
    _ = m.planned(CommanderPlanReply(plan: plan("Hi.")), now: 0)
    m.dismiss()
    #expect(m.state == nil && !m.needsTick)
  }
}
