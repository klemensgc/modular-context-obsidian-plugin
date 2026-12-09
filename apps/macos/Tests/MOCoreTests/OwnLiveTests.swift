// Podgląd pracy agenta na innym Twoim Macu (`OwnLive`, `OwnLiveDriver`): model wierszy z NAGRANEGO strumienia usługi
// (`core/…/testing/recordings/own-live.json`, nagrywa `own-live.test.ts` na prawdziwych trasach), stany `live`,
// powody końca z drabiną, hamulec (`stopped` tylko po potwierdzeniu, nieczynny bez kontaktu, raz), rola zdjęta w czasie
// tury, wysokości z makiet B4, hamulec przed numerem zadania i Multiplayer wyłączony.
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let peer = "peer_0000000000000001"
private let sid = "00000000-0000-4000-8000-000000000001"
private let mini = OwnAddressee(peerId: peer, mac: "mini", sid: sid, agent: "Deploy")
private let utc = TimeZone(identifier: "UTC")!
private let taskId = "mpo_000000000000000000000001"
/// 14:02:00 UTC.
private let t1402: Double = 1_800_000_000_000 - 1_800_000_000_000.truncatingRemainder(dividingBy: 86_400_000) + (14 * 60 + 2) * 60_000

// MARK: nagranie

private struct Frame { var at: Double; var task: Data; var live: Data }

private func recording() throws -> [Frame] {
  let url = repo.appendingPathComponent("core/packages/daemon/src/multiplayer/testing/recordings/own-live.json")
  let o = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  let frames = try #require(o["frames"] as? [[String: Any]])
  return try frames.map { f in
    Frame(at: try #require(f["at"] as? Double),
          task: try JSONSerialization.data(withJSONObject: try #require(f["task"])),
          live: try JSONSerialization.data(withJSONObject: try #require(f["live"])))
  }
}

/// Podgląd po pierwszych `n` klatkach nagrania i chwila ostatniej z nich.
private func replay(_ n: Int) throws -> (v: OwnLive, now: Double) {
  let fs = try recording()
  var v = OwnLive(source: .line(1), addressee: mini, prompt: "", taskId: taskId, zone: utc)
  var created: Double = 0
  for f in fs.prefix(n) {
    let t = try MultiplayerDecode.ownLiveTask(f.task)
    created = t.createdAt
    v.task(.success(t))
    v.live(.success(try MultiplayerDecode.ownLive(f.live)))
  }
  return (v, created + fs[n - 1].at)
}

private func texts(_ s: OwnLiveScreen) -> [String] {
  s.rows.map { ($0.sign.map { $0 + " " } ?? "") + $0.lines.joined(separator: "/") }
}

// MARK: zadania zmyślone w kształcie usługi

private func task(_ state: String, stop: String? = nil, reason: String? = nil, delivered: Bool = true,
                  endedAfter: Double? = nil, answer: String? = nil, quote: String = "Pull main and restart the queue worker.") -> OwnLiveTask {
  var ladder = [MultiplayerOutboxRow.Step(label: "Sent", at: t1402)]
  if delivered { ladder.append(.init(label: "Delivered", at: t1402)) }
  return OwnLiveTask(id: taskId, state: state, ladder: ladder, side: reason.map { .init(label: "x", reason: $0) }, stop: stop,
                     createdAt: t1402, endedAt: endedAfter.map { t1402 + $0 }, live: nil, quote: quote,
                     answer: answer.map { .init(text: $0, truncated: false) })
}

private func ev(_ seq: Int, _ kind: String, _ text: String = "", ok: Bool? = nil) -> OwnLiveEvent {
  OwnLiveEvent(seq: seq, kind: kind, text: text, elapsedMs: 0, ok: ok)
}

/// Praca jak w kadrze B4-07: tekst, krok zakończony, tekst, krok w toku.
private let work: [OwnLiveEvent] = [
  ev(1, "state", "working"), ev(2, "say", "Pulling main first."), ev(3, "tool", "Bash git pull --ff-only origin main"),
  ev(4, "tool-end", ok: true), ev(5, "say", "It runs under launchd. Restarting it now."), ev(6, "tool", "Bash ops/restart-worker.sh"),
]

private func agents(pending: Bool = false, canTake: Bool = true, state: String = "idle") -> Result<[OwnAgent], MultiplayerCallError> {
  .success([OwnAgent(sid: sid, name: "Deploy", project: "infra", state: state, pending: pending, canTake: canTake)])
}

private func live(_ t: OwnLiveTask, events: [OwnLiveEvent] = work, state: String = "on", contact: Double? = nil,
                  reach: Result<[OwnAgent], MultiplayerCallError>? = nil) -> OwnLive {
  var v = OwnLive(source: .line(1), addressee: mini, prompt: "", taskId: taskId, zone: utc)
  v.task(.success(t))
  v.live(.success(OwnLiveRead(events: events, lastSeq: events.last?.seq ?? 0, live: state, lastContactAt: contact)))
  if let r = reach { v.agents(r) }
  return v
}

// MARK: atrapa transportu

private final class Transport: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [String] = []
  var held: Set<String> = []
  /// Wywołania trasy od numeru `n` (1 = pierwsze) czekają na `release`; wcześniejsze dostają odpowiedź od razu.
  var holdFrom: [String: Int] = [:]
  var waiting: [(String, (MultiplayerCallResult) -> Void)] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let key = "\(method) \(path)"
    calls.append(key)
    if held.contains(key) || holdFrom[key].map({ count(key) >= $0 }) == true { waiting.append((key, done)); return }
    done(replies[key] ?? .refused(status: 404, code: "not found"))
  }
  func release(_ key: String, _ r: MultiplayerCallResult) {
    guard let i = waiting.firstIndex(where: { $0.0 == key }) else { return }
    waiting.remove(at: i).1(r)
  }
  func count(_ key: String) -> Int { calls.filter { $0 == key }.count }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
}

private func sentTask(_ t: Transport, state: String = "delivered") -> MultiplayerCallResult {
  t.json(["ok": true, "task": [
    "id": taskId, "to": ["peerId": peer, "displayName": "mini", "login": NSNull()], "kind": "own-prompt", "state": state,
    "label": "Sent", "ladder": [["label": "Sent", "at": t1402]], "side": NSNull(), "stop": NSNull(), "createdAt": t1402,
    "endedAt": NSNull(), "live": NSNull(), "quoteHead": "Pull main.", "answerHead": NSNull(),
  ] as [String: Any]])
}

/// Szkic i podgląd na jednej atrapie; podgląd słucha zmian szkicu jak w aplikacji.
private final class Rig {
  let t = Transport()
  var now: Double = t1402
  var on = true
  lazy var own = OwnDraftDriver(client: MultiplayerClient(transport: t), isOn: { [unowned self] in self.on },
                                clock: { [unowned self] in self.now }, zone: utc)
  lazy var view = OwnLiveDriver(client: MultiplayerClient(transport: t), own: own, isOn: { [unowned self] in self.on },
                                clock: { [unowned self] in self.now }, zone: utc)
  init() {
    t.replies["GET own/\(peer)/agents"] = t.json(["ok": true, "agents": [["sid": sid, "name": "Deploy", "project": "infra",
      "agent": "claude", "state": "idle", "pending": false, "canTake": true]]])
    t.replies["POST own/preview"] = t.json(["ok": true, "preview": [
      "exact": ["to": peer, "sid": sid, "text": "Pull main."], "masked": ["hits": 0, "strong": 0],
      "previewToken": "mpw_" + String(repeating: "0", count: 36), "confirm": NSNull()] as [String: Any]])
    t.replies["POST outbox/\(taskId)/cancel"] = t.json(["ok": true])
    own.changed = { [unowned self] in self.view.desk(self.own.desk) }
  }
  var cancels: Int { t.count("POST outbox/\(taskId)/cancel") }
}

@Suite struct OwnLiveTests {
  // MARK: nagrany strumień

  @Test func recordingDecodesAndBuildsTheWorkRowByRow() throws {
    // Klatka 1: wysłane, kontakt nawiązywany. Sam prompt, zegar, hamulec „Cancel prompt”, zdanie `connecting`.
    var (v, now) = try replay(1)
    var s = v.screen(now: now)
    #expect(s.title.word == "0:00" && s.title.mac == "mini" && s.title.agent == "Deploy")
    #expect(s.title.stop == .active("Cancel prompt"))
    #expect(s.prompt?.lines == ["Deploy the staging branch and tell me the", "URL"])
    #expect(s.rows.isEmpty && s.keys.text == "connecting")

    // Klatka 2: agent zaczął: od teraz hamulec przerywa turę.
    (v, now) = try replay(2)
    s = v.screen(now: now)
    #expect(s.title.stop == .active("Stop turn") && s.keys.text == "esc")

    // Klatka 3: dwa kroki zakończone (`✓`, przygaszone).
    (v, now) = try replay(3)
    s = v.screen(now: now)
    #expect(texts(s) == ["✓ Read deploy.yaml", "✓ $ npm run build"])
    #expect(s.rows.allSatisfy { $0.kind == .step && $0.tone == .muted })
    #expect(s.title.word == "0:01")

    // Klatka 4: krok z błędem (`✗`) i tekst agenta zawinięty od kolumny znaku.
    (v, now) = try replay(4)
    s = v.screen(now: now)
    #expect(texts(s).suffix(2) == ["✗ $ git push origin staging",
                                   "The push was rejected; I will rebase on the/remote branch first."])
    #expect(s.rows[2].signTone == .failed)

    // Klatka 5: długi krok jeden wiersz, cięty w środku; pełny tekst rozwija najechanie.
    (v, now) = try replay(5)
    s = v.screen(now: now)
    let long = try #require(s.rows.last)
    #expect(long.lines.count == 1 && long.lines[0].count == 42 && long.lines[0].contains("…"))
    #expect(long.lines[0].hasPrefix("$ npx wrangler deploy") && long.lines[0].hasSuffix("staging-preview-2026"))
    #expect(long.full == "$ npx wrangler deploy --env staging --var RELEASE_CHANNEL:staging-preview-2026")
    v.hover(long.id)
    let open = v.screen(now: now)
    #expect(open.rows.last?.lines.count == 2 && open.rows.last?.lines.joined(separator: " ") == long.full)
    #expect(open.height == s.height + SurfaceTokens.bodyLeading, "rozwinięcie liczy się w wysokości")

    // Ostatnia klatka: odpowiedź. `done · 1:05`, bez hamulca, bez Twojego promptu, ostatni krok nad odpowiedzią.
    (v, now) = try replay(try recording().count)
    s = v.screen(now: now)
    #expect(s.title.word == "done · 1:05" && s.title.stop == .none)
    #expect(s.prompt == nil)
    #expect(s.rows.first?.kind == .step && s.rows.first?.sign == "✓")
    #expect(s.rows.last?.kind == .answer && s.rows.last?.sign == "✓")
    #expect(s.rows.last?.lines.joined(separator: " ")
      == "The push was rejected; I will rebase on the remote branch first. Deployed. Staging is at https://staging.example.test")
    #expect(s.keys.text == "⌘C copy answer|↵ send another|esc")
    #expect(!texts(s).joined().contains("Deploy the staging branch"), "odpowiedź bez powtórzonego promptu")
  }

  @Test func readsStopOnceTheTaskAndStreamEnded() throws {
    var (v, now) = try replay(try recording().count)
    let fx = v.tick(now: now)
    #expect(fx == [.readAgents(peer)], "po końcu tylko lista agentów (zdjęta rola zmienia linię klawiszy)")
    var w = OwnLive(source: .line(1), addressee: mini, prompt: "", taskId: taskId, zone: utc)
    #expect(w.tick(now: 0) == [.readLive(taskId, after: 0), .readTask(taskId), .readAgents(peer)])
    #expect(w.tick(now: 500).isEmpty)
    #expect(w.tick(now: 1_000) == [.readLive(taskId, after: 0)])
  }

  @Test func freshEpochOnTheOtherSideStartsTheViewAgain() {
    var v = live(task("allowed"))
    #expect(v.events.count == 6)
    v.live(.success(OwnLiveRead(events: [], lastSeq: 2, live: "on")))
    #expect(v.events.isEmpty && v.after == 0)
  }

  // MARK: 9 wierszy

  @Test func workShowsTheLastNineRowsAndFadesTheTop() {
    var evs = [ev(1, "state", "working")]
    for i in 0..<12 { evs.append(ev(2 + 2 * i, "tool", "Read file\(i).swift")); evs.append(ev(3 + 2 * i, "tool-end", ok: true)) }
    let s = live(task("working"), events: evs).screen(now: t1402)
    #expect(s.rows.count == SurfaceTokens.liveRows && s.fade)
    #expect(s.rows.first?.lines == ["Read file3.swift"] && s.rows.last?.lines == ["Read file11.swift"])
    #expect(s.height <= SurfaceTokens.maxHeight)
    let few = live(task("working")).screen(now: t1402)
    #expect(!few.fade)
  }

  @Test func middleCutAndWrap() {
    #expect(OwnLive.cutMiddle("abcdefghij", to: 5) == "ab…ij")
    #expect(OwnLive.cutMiddle("abc", to: 5) == "abc")
    #expect(OwnLive.wrap("aaa bbb ccc", 7) == ["aaa bbb", "ccc"])
    #expect(OwnLive.wrap("abcdefghij", 4) == ["abcd", "efgh", "ij"])
    #expect(OwnLive.chars(width: 360, col: 1) == 44 && OwnLive.chars(width: 300, col: 1) == 35)
  }

  // MARK: wysokości z makiet

  @Test func heightsMatchTheB4Frames() {
    let pending = agents(pending: true, canTake: false, state: "working")
    let cases: [(String, OwnLive, CGFloat)] = [
      ("praca", live(task("working")), 159),
      ("needs approval", live(task("working"), events: [ev(1, "state", "working"), ev(2, "say", "Syncing the photo archive to the NAS."),
                                                       ev(3, "tool", "Bash rsync -a ~/Photos nas:/archive")], reach: pending), 102),
      ("done", live(task("answered", endedAfter: 228_000, answer: "Worker is back up on main (4f2a9c1). Queue is draining, 212 jobs left."),
                    events: work + [ev(7, "tool-end", ok: true)]), 119),
      ("stopped", live(task("canceled", stop: "interrupt-confirmed", endedAfter: 153_000)), 136),
      ("bez potwierdzenia", live(task("canceled", stop: "interrupt-unconfirmed", endedAfter: 180_000)), 119),
      ("queue-canceled", live(task("canceled", stop: "queue-canceled", delivered: false, endedAfter: 60_000), events: []), 108),
      ("own-off", live(task("failed", reason: "own-off", endedAfter: 1_000), events: []), 159),
      ("expired", live(task("failed", reason: "unreachable", delivered: false, endedAfter: 600_000), events: []), 125),
      ("can’t take it yet", live(task("delivered"), events: [], reach: agents(canTake: false, state: "working")), 142),
      ("connecting", live(task("delivered"), events: [], state: "connecting"), 91),
      ("unavailable", live(task("delivered"), events: [], state: "unavailable"), 91),
      ("rola zdjęta", live(task("working"), reach: .failure(.refused(status: 403, code: "own-off"))), 159),
    ]
    for (name, v, h) in cases { #expect(v.screen(now: t1402 + 108_000).height == h, "\(name)") }
  }

  // MARK: stany live (B4-06)

  @Test func liveStatesGiveTitleAndBottomLine() {
    let lost = live(task("working"), state: "reconnecting", contact: t1402 + 60_000).screen(now: t1402 + 102_000)
    #expect(lost.title.word == "not live · 0:42" && lost.title.wordTone == .waiting && lost.stale)
    #expect(lost.title.stop == .inactive("Stop turn"))
    #expect(lost.keys.text == "reconnecting|the turn keeps going")
    let rows: [(String, String, String)] = [
      ("on", "esc", "esc"),
      ("limit", "view limit reached|the answer still comes back", "view limit reached"),
      ("unavailable", "not live|the answer still comes back", "not live|the answer still comes back"),
      ("stopped", "mini stopped sharing the steps", "mini stopped sharing the steps"),
      ("connecting", "connecting", "connecting"),
    ]
    for (state, at360, at300) in rows {
      let v = live(task("working"), state: state)
      #expect(v.screen(now: t1402).keys.text == at360, "\(state) 360")
      #expect(v.screen(width: 300, now: t1402).keys.text == at300, "\(state) 300")
      #expect(v.screen(now: t1402).title.stop == .active("Stop turn"), "\(state): hamulec czynny")
      #expect(!v.screen(now: t1402).stale)
    }
  }

  @Test func noContactMeansTheBrakeSendsNothing() {
    var v = live(task("working"), state: "reconnecting", contact: t1402)
    #expect(v.press(.stop, now: t1402 + 5_000).isEmpty, "klik i ⌘. bez kontaktu nic nie wysyłają")
  }

  // MARK: needs approval i rola zdjęta

  @Test func needsApprovalSaysWhereToAnswer() {
    let v = live(task("working"), reach: agents(pending: true, canTake: false, state: "working"))
    let s = v.screen(now: t1402)
    #expect(s.title.word == "needs approval" && s.title.wordTone == .waiting && s.title.stop == .active("Stop turn"))
    #expect(s.keys.text == "answer on mini or on your phone" && s.keys.left.first?.tone == .waiting)
    #expect(s.rows.last?.sign == "?" && s.rows.last?.signBold == true && s.rows.last?.tone == .text)
    var long = OwnLive(source: .line(1), addressee: OwnAddressee(peerId: peer, mac: "studio-render-farm-02", sid: sid, agent: "X"),
                       prompt: "", taskId: taskId, zone: utc)
    long.task(.success(task("working")))
    long.live(.success(OwnLiveRead(events: work, lastSeq: 6, live: "on")))
    long.agents(agents(pending: true))
    #expect(long.screen(width: 300, now: t1402).keys.text == "answer on studio-render… or on your phone")
  }

  @Test func roleTakenMidTurnChangesOnlyTheBottomLine() {
    let base = live(task("working")).screen(now: t1402)
    let off = live(task("working"), reach: .failure(.refused(status: 403, code: "own-off"))).screen(now: t1402)
    #expect(off.title == base.title && off.rows == base.rows && off.prompt == base.prompt)
    #expect(off.keys.text == "prompts are off there now|stopping this turn…")
    var done = live(task("answered", endedAfter: 60_000, answer: "Done."), reach: .failure(.refused(status: 403, code: "own-off")))
    #expect(done.screen(now: t1402).keys.text == "⌘C copy answer|esc|prompts are off there")
    #expect(done.press(.enter, now: t1402).isEmpty, "bez ↵ send another: skończyłoby się odmową")
    #expect(done.press(.copy, now: t1402) == [.copy("Done.")])
    done.agents(agents())
    #expect(done.screen(now: t1402).keys.text == "⌘C copy answer|↵ send another|esc")
    #expect(done.press(.enter, now: t1402) == [.draft(mini, text: "")])
  }

  // MARK: hamulec

  @Test func stoppedOnlyWithConfirmation() {
    for stop in ["interrupt-requested", "cancel-requested", "interrupt-confirmed", "interrupt-unconfirmed", "queue-canceled",
                 "cancel-unconfirmed"] {
      let s = live(task("canceled", stop: stop, endedAfter: 153_000)).screen(now: t1402 + 160_000)
      #expect(s.title.word.hasPrefix("stopped") == (stop == "interrupt-confirmed"), "\(stop): \(s.title.word)")
      #expect(s.accessibility.contains("stopped") == (stop == "interrupt-confirmed"), "\(stop): czytnik")
    }
    let ok = live(task("canceled", stop: "interrupt-confirmed", endedAfter: 153_000)).screen(now: t1402)
    #expect(ok.title.word == "stopped · 2:33" && ok.title.stop == .none)
    #expect(texts(ok) == ["It runs under launchd. Restarting it now.", "■ Bash ops/restart-worker.sh",
                          "the turn was interrupted on mini", "what it already did stays done"])
    #expect(ok.keys.text == "↵ send another|esc")
    let no = live(task("canceled", stop: "interrupt-unconfirmed", endedAfter: 180_000)).screen(now: t1402)
    #expect(no.title.word == "canceled · 14:05")
    #expect(texts(no).last == "mini did not confirm the turn stopped" && no.rows.last?.tone == .waiting)
    let q = live(task("canceled", stop: "queue-canceled", delivered: false, endedAfter: 60_000), events: []).screen(now: t1402)
    #expect(q.title.word == "canceled · 14:03" && texts(q) == ["nothing was typed on mini"] && q.prompt != nil)
  }

  @Test func brakeOnceThenInactiveAndAskedUntilConfirmed() {
    var v = live(task("working"))
    #expect(v.press(.stop, now: t1402) == [.stop])
    #expect(v.press(.stop, now: t1402).isEmpty, "drugie kliknięcie nic nie dodaje")
    let s = v.screen(now: t1402)
    #expect(s.title.stop == .inactive("Stop turn") && s.title.word == "0:00")
    #expect(s.keys.text == "stop requested|waiting for mini to confirm")
    // Odczyt z usługi: przerwanie poproszone; kroki dalej przychodzą.
    v.task(.success(task("canceled", stop: "interrupt-requested")))
    v.live(.success(OwnLiveRead(events: [ev(7, "say", "Still restarting.")], lastSeq: 7, live: "on")))
    #expect(v.screen(now: t1402).keys.text == "stop requested|waiting for mini to confirm")
    #expect(v.screen(now: t1402).rows.last?.lines == ["Still restarting."])
  }

  @Test func cancelPromptBeforeWorkStopTurnFrom() {
    #expect(live(task("delivered"), events: []).screen(now: t1402).title.stop == .active("Cancel prompt"))
    #expect(live(task("delivered"), events: [ev(1, "state", "working")]).screen(now: t1402).title.stop == .active("Stop turn"))
    #expect(live(task("working"), events: []).screen(now: t1402).title.stop == .active("Stop turn"))
  }

  @Test func cantTakeItYetCountsDownAndWithdrawsWithThreeOutcomes() {
    let busy = agents(canTake: false, state: "working")
    let s = live(task("delivered"), events: [], reach: busy).screen(now: t1402 + 108_000)
    #expect(s.title.word == "can’t take it yet" && s.title.stop == .active("Cancel prompt"))
    #expect(s.keys.text == "esc|8:12 left")
    #expect(texts(s) == ["its terminal is busy or has unsent text", "your prompt is typed in when it is free, or/expires in 10 minutes"])
    #expect(live(task("delivered"), events: [], reach: busy).screen(width: 300, now: t1402).rows.flatMap(\.lines).count == 4)
  }

  // MARK: powody końca (B4-03)

  @Test func reasonLadderAndAgentListGiveTheWords() {
    func rows(_ t: OwnLiveTask, _ r: Result<[OwnAgent], MultiplayerCallError>? = nil) -> (String, [String]) {
      let s = live(t, events: [], reach: r).screen(now: t1402 + 700_000)
      return (s.title.word + (s.title.rest ?? ""), texts(s))
    }
    #expect(rows(task("failed", reason: "unreachable", delivered: false, endedAfter: 600_000))
      == ("expired · 14:12", ["not delivered within 10 min", "nothing was typed on mini"]))
    let silent = rows(task("failed", reason: "unreachable", endedAfter: 600_000))
    #expect(silent == ("expired · 14:12", ["no answer from mini for 10 min", "it was delivered at 14:02"]))
    #expect(!silent.1.joined().contains("nothing was typed"), "doręczony prompt: nigdy „nothing was typed”")
    #expect(rows(task("failed", reason: "agent-unavailable", endedAfter: 600_000), .success([]))
      == ("expired · 14:12", ["its session was closed", "nothing was typed on mini"]))
    #expect(rows(task("failed", reason: "agent-unavailable", endedAfter: 600_000), agents(canTake: false, state: "working"))
      == ("expired · 14:12", ["its agent stayed busy for 10 min", "nothing was typed on mini"]))
    // `agent-unavailable` znaczy, że nic nie wyszło do terminala (wysyłka bez potwierdzenia ma własny powód).
    #expect(rows(task("failed", reason: "agent-unavailable", endedAfter: 30_000), agents())
      == ("failed", ["nothing was typed on mini", "its agent could not take it"]))
    #expect(rows(task("failed", reason: "agent-unavailable", endedAfter: 600_000))
      == ("failed", ["nothing was typed on mini", "its agent could not take it"]))
    // Wynik nieznany: nigdy „failed” ani „nothing was typed”, `↵` nie wpisuje tego samego promptu drugi raz.
    var unknown = live(task("failed", reason: "not-confirmed", endedAfter: 30_000), events: [])
    let us = unknown.screen(now: t1402 + 700_000)
    #expect((us.title.word, us.title.wordTone, us.title.stop) == ("not confirmed", .waiting, .none))
    #expect(texts(us) == ["may have reached mini", "it did not confirm it was typed", "check there before sending again"])
    #expect(us.keys.text == "↵ send another|⌘C copy prompt|esc")
    #expect(unknown.press(.enter, now: t1402) == [.draft(mini, text: "")])
    #expect(unknown.press(.copy, now: t1402) == [.copy("Pull main and restart the queue worker.")])
    #expect(rows(task("failed", reason: "lost-contact", endedAfter: 1_000)) == ("failed", ["refused by mini · lost-contact"]))
    let off = live(task("failed", reason: "own-off", endedAfter: 1_000), events: []).screen(now: t1402)
    #expect(off.title.word == "isn’t taking prompts" && off.title.wordTone == .failed && off.title.stop == .none)
    // Zdanie pomocy: co zrobić na tamtym Macu, z prawdziwą drogą w Ustawieniach (zawinięte, bez cięcia).
    #expect(texts(off).first == "nothing was typed on mini")
    #expect(off.rows.dropFirst().flatMap { $0.lines }.joined(separator: " ") == RightSurface.ownOffHelp("mini"))
    #expect(off.keys.text == "↵ send again|⌘C copy prompt|esc")
    let narrow = live(task("failed", reason: "own-off", endedAfter: 1_000), events: []).screen(width: 300, now: t1402)
    #expect(narrow.rows.allSatisfy { $0.lines.allSatisfy { $0.count <= 35 } }, "zdania mieszczą się w 300 pt")
  }

  @Test func sendAgainOpensTheDraftWithTheSamePrompt() {
    var v = live(task("failed", reason: "own-off", endedAfter: 1_000), events: [])
    #expect(v.press(.enter, now: t1402) == [.draft(mini, text: "Pull main and restart the queue worker.")])
    #expect(v.press(.copy, now: t1402) == [.copy("Pull main and restart the queue worker.")])
    #expect(v.press(.escape, now: t1402) == [.close])
  }

  @Test func stopOnTheTargetMacIsNeitherRefusedNorStoppedHere() {
    let t = task("declined", reason: "Stopped by mini", endedAfter: 180_000)
    let s = live(t).screen(now: t1402)
    #expect(s.title.word == "ended there · 14:05" && !texts(s).joined().contains("nothing was typed"))
    #expect(texts(s).suffix(2) == ["Stopped by mini", "what it already did stays done"])
    var row = MultiplayerOutboxRow(id: taskId, to: .init(peerId: peer, displayName: "mini"), kind: "own-prompt", state: "declined",
                                   side: .init(label: "Declined", reason: "Stopped by mini"), createdAt: t1402, endedAt: t1402 + 180_000,
                                   quoteHead: "Pull main.")
    #expect(OwnLine.describe(row, cancelWanted: false, zone: utc).word == "ended there · 14:05")
    row.side = .init(label: "Declined", reason: "busy")
    #expect(OwnLine.describe(row, cancelWanted: false, zone: utc).word == "refused · nothing was typed")
  }

  // MARK: tytuł

  @Test func titleYieldsNamesKeepsWordAndBrake() {
    var v = OwnLive(source: .line(1), addressee: OwnAddressee(peerId: peer, mac: "studio-render-farm", sid: sid,
                                                              agent: "Transcode-nightly-batch-jobs"), prompt: "", taskId: taskId, zone: utc)
    v.task(.success(task("working")))
    v.live(.success(OwnLiveRead(events: work, lastSeq: 6, live: "on")))
    v.agents(agents(pending: true))
    let s = v.screen(now: t1402)
    #expect(s.title.mac == "studi…" && s.title.word == "needs approval")
    let used = CGFloat((s.title.mac + " › " + s.title.agent + " " + s.title.word).count) * SurfaceTokens.charWidth
      + SurfaceTokens.stopIcon + SurfaceTokens.dotToName
    #expect(used <= 360 - 2 * SurfaceTokens.padSide)
    let narrow = v.screen(width: 300, now: t1402)
    #expect(CGFloat((narrow.title.mac + " › " + narrow.title.agent + " " + narrow.title.word).count) * SurfaceTokens.charWidth
      + SurfaceTokens.stopIcon + SurfaceTokens.dotToName <= 300 - 2 * SurfaceTokens.padSide)
  }

  // MARK: klawisze

  @Test func keyRoute() {
    #expect(OwnLive.route(keyCode: 47, flags: [.command], isRepeat: false) == .key(.stop))
    #expect(OwnLive.route(keyCode: 53, flags: [], isRepeat: false) == .key(.escape))
    #expect(OwnLive.route(keyCode: 53, flags: [], isRepeat: true) == .swallow)
    #expect(OwnLive.route(keyCode: 36, flags: [.function], isRepeat: false) == .key(.enter))
    #expect(OwnLive.route(keyCode: 36, flags: [.shift], isRepeat: false) == .pass)
    #expect(OwnLive.route(keyCode: 8, flags: [.command], isRepeat: false) == .key(.copy))
    #expect(OwnLive.route(keyCode: 15, flags: [.command], isRepeat: false) == .key(.retry))
    #expect(OwnLive.route(keyCode: 0, flags: [], isRepeat: false) == .pass)
    #expect(OwnLive.click(.init("↵", "send another")) == .enter && OwnLive.click(.init("", "stop requested")) == nil)
  }

  // MARK: co stoi po prawej

  @Test func oneThingAtATimeOnTheRight() {
    var list = RightSurface()
    let v = live(task("working"))
    #expect(RightContent.pick(list: list, live: nil) == .none)
    #expect(RightContent.pick(list: list, live: v) == .live)
    _ = list.own(.success([MultiplayerOwnMac(peerId: peer, displayName: "mini", address: "https://mini.example.ts.net:8443",
                                             state: "active", keyId: nil, words: nil, roleHere: "own")]))
    _ = list.draft(mini, now: 0)
    #expect(RightContent.pick(list: list, live: nil) == .list)
    #expect(RightContent.pick(list: list, live: v) == .live, "szkic do adresata podglądu: podgląd zostaje")
    _ = list.show(peerId: peer, focus: true, now: 0)
    #expect(RightContent.pick(list: list, live: v) == .list, "lista otwarta wprost wygrywa")
  }

  // MARK: sterownik: po ↵, hamulec przed numerem zadania, esc, wyłączony Multiplayer

  @Test func sendOpensTheViewWithoutFocusAndFollowsTheLine() {
    let r = Rig()
    r.t.replies["POST own/send"] = sentTask(r.t)
    r.own.open(mini, text: "Pull main.")
    #expect(r.view.live == nil, "szkic w pisaniu: po prawej lista, nie podgląd")
    r.own.enter(isRepeat: false)
    let v = try? #require(r.view.live)
    #expect(v?.focused == false)
    #expect(v?.source == .line(1) && v?.taskId == taskId)
    #expect(r.t.calls.contains("GET outbox/\(taskId)/live?after=0&wait=0") && r.t.calls.contains("GET outbox/\(taskId)"))
    #expect(r.cancels == 0)
  }

  @Test func brakeBeforeTheTaskNumberEndsInExactlyOneCancel() {
    let r = Rig()
    r.t.held = ["POST own/send"]
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    #expect(r.own.desk.draft?.sending == true)
    guard case .sending? = r.view.live?.source else { Issue.record("podgląd wysyłki w drodze"); return }
    #expect(r.view.live?.screen(now: r.now).title.stop == .active("Cancel prompt"))
    r.view.press(.stop)
    r.view.press(.stop)
    // Linia w rozmowie nie znika: mówi „stop requested…” i czeka na numer.
    #expect(r.own.desk.lines.count == 1 && r.own.desk.lines[0].word == OwnLine.stopRequested)
    #expect(r.view.live?.source == .line(1))
    #expect(r.view.live?.screen(now: r.now).keys.text == "stop requested|waiting for mini to confirm")
    #expect(r.cancels == 0, "bez numeru nic nie idzie")
    r.t.release("POST own/send", sentTask(r.t))
    #expect(r.cancels == 1, "numer przyszedł: jedno wycofanie")
    r.now += 10_000
    r.own.tick()
    r.view.tick()
    r.view.press(.stop)
    #expect(r.cancels == 1, "żadnego drugiego")
    #expect(r.own.desk.lines.count == 1)
  }

  /// Hamulec w czasie cichego ponowienia po 409 `preview-expired` (szkic w `checking`, wysyłka jeszcze nie poszła):
  /// ta sama droga co `esc` szkicu, czyli ponowienie przerwane, szkic wraca do pisania i nic nie wychodzi drugi raz.
  @Test func brakeDuringTheSilentRetryStopsItLikeEscape() {
    func rig() -> Rig {
      let r = Rig()
      r.t.replies["POST own/send"] = .refused(status: 409, code: "preview-expired")
      // Pierwszy podgląd odpowiada od razu, drugi (ciche ponowienie) czeka.
      r.t.holdFrom["POST own/preview"] = 2
      r.own.open(mini, text: "Pull main.")
      r.own.enter(isRepeat: false)
      return r
    }
    let r = rig()
    var lefts = 0
    r.view.left = { lefts += 1 }
    #expect(r.t.count("POST own/send") == 1 && r.t.count("POST own/preview") == 2)
    #expect(r.own.desk.draft?.sending == false && r.own.desk.draft?.phase == .checking)
    guard case .sending? = r.view.live?.source else { Issue.record("podgląd próby wysyłki stoi"); return }
    #expect(r.view.live?.screen(now: r.now).title.stop == .active("Cancel prompt"))
    r.view.press(.stop)
    #expect(r.own.desk.draft?.phase == .editing && r.own.desk.draft?.text == "Pull main.", "szkic wraca do pisania")
    #expect(r.view.live == nil && lefts == 1, "podgląd znika, klawiatura wraca na szkic")
    // Gdyby cokolwiek jeszcze wyszło, usługa by to przyjęła.
    r.t.replies["POST own/send"] = sentTask(r.t)
    r.t.release("POST own/preview", r.t.replies["POST own/preview"]!)
    #expect(r.t.count("POST own/send") == 1, "żadnej drugiej wysyłki")
    #expect(r.own.desk.lines.isEmpty && r.cancels == 0)
    // `esc` w szkicu po lewej w tej samej chwili daje dokładnie to samo.
    let e = rig()
    e.own.escape(isRepeat: false)
    e.t.replies["POST own/send"] = sentTask(e.t)
    e.t.release("POST own/preview", e.t.replies["POST own/preview"]!)
    #expect(e.own.desk.draft == r.own.desk.draft && e.own.desk.lines == r.own.desk.lines)
    #expect(e.t.count("POST own/send") == 1)
  }

  @Test func escapeOnTheViewOnlyClosesIt() {
    let r = Rig()
    r.t.held = ["POST own/send"]
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    r.view.press(.escape)
    #expect(r.view.live == nil)
    r.t.release("POST own/send", sentTask(r.t))
    #expect(r.cancels == 0 && r.own.desk.lines.count == 1 && r.own.desk.lines[0].taskId == taskId,
            "prompt idzie dalej, linia w rozmowie zostaje")
  }

  @Test func brakeOnALineGoesThroughTheDeskOnce() {
    let r = Rig()
    r.t.replies["POST own/send"] = sentTask(r.t, state: "working")
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    r.view.press(.stop)
    r.view.press(.stop)
    #expect(r.cancels == 1)
    #expect(r.own.desk.lines[0].word == OwnLine.stopRequested)
    // 503 not-saved: podgląd mówi to (ikona czynna) i ⌘R ponawia raz.
    let r2 = Rig()
    r2.t.replies["POST own/send"] = sentTask(r2.t)
    r2.t.replies["POST outbox/\(taskId)/cancel"] = .refused(status: 503, code: "not-saved")
    r2.own.open(mini, text: "Pull main.")
    r2.own.enter(isRepeat: false)
    r2.view.press(.stop)
    #expect(r2.own.desk.lines[0].cancelNotSaved)
    r2.view.desk(r2.own.desk)
    #expect(r2.view.live?.screen(now: r2.now).keys.text == "not saved · still queued|⌘R retry|esc")
    #expect(r2.view.live?.screen(now: r2.now).title.stop == .active("Cancel prompt"))
    r2.view.press(.retry)
    #expect(r2.cancels == 2)
  }

  @Test func clickOnALineOpensTheViewWithFocus() {
    let r = Rig()
    r.t.replies["POST own/send"] = sentTask(r.t)
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    r.view.close()
    r.view.show(line: 1, focus: true)
    #expect(r.view.live?.focused == true && r.view.live?.taskId == taskId)
  }

  @Test func sendAnotherKeepsTheViewAndOpensAnEmptyDraftLeft() {
    let r = Rig()
    r.t.replies["POST own/send"] = sentTask(r.t)
    var lefts = 0
    r.view.left = { lefts += 1 }
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    r.t.replies["GET outbox/\(taskId)"] = r.t.json(["ok": true, "task": [
      "id": taskId, "to": ["peerId": peer, "displayName": "mini", "login": NSNull()], "kind": "own-prompt", "state": "answered",
      "label": "Answer", "ladder": [["label": "Sent", "at": t1402], ["label": "Delivered", "at": t1402]], "side": NSNull(),
      "stop": NSNull(), "delivery": "card-only", "returnTo": NSNull(), "depth": 0, "createdAt": t1402, "endedAt": t1402 + 228_000,
      "live": NSNull(), "quote": "Pull main.", "attachment": NSNull(), "answer": ["text": "Done.", "truncated": false, "masked": 0],
    ] as [String: Any]])
    r.now += 5_000
    r.view.tick()
    #expect(r.view.live?.phase(now: r.now) == .answered)
    r.view.press(.enter)
    #expect(r.own.desk.draft?.addressee == mini && r.own.desk.draft?.text == "" && lefts == 1)
    #expect(r.view.live != nil && r.view.live?.focused == false, "odpowiedź zostaje po prawej, fokus po lewej")
    // Szkic do innego agenta zamyka podgląd (po prawej stoi wtedy lista).
    r.own.open(OwnAddressee(peerId: peer, mac: "mini", sid: "00000000-0000-4000-8000-000000000002", agent: "Build"))
    #expect(r.view.live == nil)
  }

  /// Strażnik widoku: bez obrysów i ramek, bez własnych stałych wymiarów, bez tras usługi (wszystko idzie przez model).
  @Test func liveViewDrawsOnlyFromTheModelAndTokens() throws {
    let src = try String(contentsOf: repo.appendingPathComponent("apps/macos/Sources/moduleONE/Widget/RightSurfaceLiveView.swift"),
                         encoding: .utf8)
    for banned in [".stroke", ".border(", "strokeBorder", "outbox/", "own/send", "own/preview", ".system(size", "Font.system"] {
      #expect(!src.contains(banned), "\(banned)")
    }
    let numbers = try NSRegularExpression(pattern: #"(height|width|spacing|radius|cornerRadius|size):\s*[1-9]"#)
    #expect(numbers.numberOfMatches(in: src, range: NSRange(src.startIndex..., in: src)) == 0, "wymiary tylko z SurfaceTokens (zero to brak odstępu)")
  }

  @Test func withoutMultiplayerNothingOpensOrReads() {
    let r = Rig()
    r.t.replies["POST own/send"] = sentTask(r.t)
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    #expect(r.view.live != nil)
    r.on = false
    let before = r.t.calls.count
    r.view.tick()
    #expect(r.view.live == nil)
    r.view.show(line: 1, focus: true)
    r.view.desk(r.own.desk)
    r.view.tick()
    #expect(r.view.live == nil && r.t.calls.count == before)
  }

  // MARK: przyciski (bez legendy klawiszy)

  /// Każda faza ma przyciski ze słowami w miejscu klawiszy; każdy idzie trasą klawisza.
  @Test func buttonsForEveryPhase() {
    func titles(_ v: OwnLive, _ now: Double = t1402) -> [String] { v.screen(now: now).buttons.map(\.title) }
    #expect(titles(live(task("working"))) == ["Stop", "Close"])
    let done = live(task("answered", endedAfter: 65_000, answer: "Restarted. Queue is empty."), events: work)
    #expect(titles(done) == ["Copy answer", "Send another", "Close"])
    #expect(done.screen(now: t1402).buttons.allSatisfy { $0.enabled })
    var offDone = live(task("answered", endedAfter: 65_000, answer: "Done."), reach: .failure(.refused(status: 403, code: "own-off")))
    #expect(titles(offDone) == ["Copy answer", "Close"])
    #expect(offDone.screen(now: t1402).plainStatus == ["Prompts from this Mac are off there now."])
    #expect(offDone.press(.copy, now: t1402) == [.copy("Done.")])
    #expect(titles(live(task("failed", reason: "own-off", endedAfter: 1_000), events: [])) == ["Send again", "Copy prompt", "Close"])
    #expect(titles(live(task("canceled", stop: "interrupt-confirmed", endedAfter: 153_000))) == ["Send another", "Close"])
    #expect(titles(live(task("failed", reason: "not-confirmed", endedAfter: 30_000), events: []))
            == ["Send another", "Copy prompt", "Close"])
    for b in done.screen(now: t1402).buttons + live(task("working")).screen(now: t1402).buttons {
      #expect(!b.title.contains("⌘") && !b.title.contains("↵") && !b.title.contains("esc"), "\(b.title)")
    }
  }

  /// Stop działa raz: po kliknięciu przycisk jest nieczynny i drugi klik nic nie wysyła; bez kontaktu (`reconnecting`)
  /// nieczynny od razu. Na prawdziwym sterowniku: jedno wycofanie.
  @Test func stopButtonWorksOnceAndNotWhileReconnecting() {
    var v = live(task("working"))
    #expect(v.screen(now: t1402).buttons.first == OwnLiveButton("Stop", .stop, .secondary))
    #expect(v.press(.stop, now: t1402) == [.stop])
    #expect(v.screen(now: t1402).buttons.first == OwnLiveButton("Stop", .stop, .secondary, enabled: false))
    #expect(v.press(.stop, now: t1402).isEmpty)
    #expect(v.screen(now: t1402).plainStatus.joined(separator: " ") == "Stop requested. Waiting for mini to confirm.")
    var lost = live(task("working"), state: "reconnecting", contact: t1402)
    #expect(lost.screen(now: t1402 + 5_000).buttons.first?.enabled == false)
    #expect(lost.press(.stop, now: t1402 + 5_000).isEmpty)
    #expect(lost.screen(now: t1402 + 5_000).plainStatus.joined(separator: " ")
            == "Lost contact with mini for now. The turn keeps going there.")
    let r = Rig()
    r.t.replies["POST own/send"] = sentTask(r.t, state: "working")
    r.own.open(mini, text: "Pull main.")
    r.own.enter(isRepeat: false)
    guard let b = r.view.live?.screen(now: r.now).buttons.first else { Issue.record("brak przycisku"); return }
    r.view.press(b.key)
    r.view.press(b.key)
    #expect(r.cancels == 1)
  }

  /// Układ z przyciskami: wysokość liczy zdanie stanu i rząd przycisków w miejscu linii klawiszy; reszta jak w
  /// układzie z klawiszami.
  @Test func plainHeightReplacesTheKeyLine() {
    let done = live(task("answered", endedAfter: 65_000, answer: "Restarted. Queue is empty."), events: work).screen(now: t1402)
    #expect(done.plainStatus.isEmpty)
    #expect(done.plainHeight == done.height - SurfaceTokens.keyLineHeight + OwnLive.buttonRow)
    let off = live(task("answered", endedAfter: 65_000, answer: "Done."), reach: .failure(.refused(status: 403, code: "own-off")))
      .screen(now: t1402)
    #expect(off.plainHeight == off.height - SurfaceTokens.keyLineHeight + OwnLive.buttonRow + SurfaceTokens.keyLineTop
            + CGFloat(off.plainStatus.count) * SurfaceTokens.bodyLeading)
    #expect(off.plainHeight <= SurfaceTokens.maxHeight)
  }
}
