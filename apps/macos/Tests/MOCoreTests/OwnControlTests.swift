// Mac docelowy: pole `mpControl` w migawce, wiersz pochodzenia w liście w skorupie (pojawia się ze śladem, znika po
// turze, agent ze śladem jest wśród widocznych), kropka przy znaku sterującego Maca w pasie, karta sterowania
// (stany tury, ikona stopu z potwierdzeniem, wyłącznik, klawisze, wysokości) i regresja bez Multiplayera.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000
private let pLaptop = "peer_0000000000000003"
private let pStudio = "peer_0000000000000002"
private let task1 = "mpt_0000000000000001"
private let task2 = "mpt_0000000000000002"
private let utc = TimeZone(identifier: "UTC")!

private func agent(_ id: String, _ group: String, last: Double = 60_000, control: WidgetMpControl? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id.capitalized, group: group, elapsedMs: group == "working" ? 300_000 : nil,
                      lastActive: now - last, inPlugin: true)
  a.mpControl = control
  return a
}

private func ctl(_ task: String = task1, by: String = "laptop", since: Double = now - 134_000) -> WidgetMpControl {
  WidgetMpControl(byName: by, taskId: task, since: since)
}

private func model(_ rows: [WidgetAgent]) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  return WidgetModel(snapshot: s)
}

private func body(_ m: WidgetModel, r3: WidgetR3Context = WidgetR3Context.twoMacs, mode: WidgetLinesBody.Mode = .lines)
  -> WidgetLinesBody {
  WidgetLines.body(model: m, interaction: WidgetInteraction(mode: mode), link: .up, follow: nil, r3: r3, keepOpen: false)
}

private func card(_ id: String = task1, state: String = "working", peer: String = pLaptop,
                  quote: String = "Pull main and restart the queue worker. Tell me when it is back up.",
                  decidedAt: Double? = nil) -> MultiplayerInboxCard {
  MultiplayerInboxCard(id: id, peerId: peer, from: .init(displayName: "laptop", login: "nora@example.test", verified: true),
                       kind: "own-prompt", scope: [], quote: quote, remainingMs: 0, state: state,
                       contentHash: String(repeating: "a", count: 64), deliveredAt: now - 140_000, decidedAt: decidedAt)
}

private func trail(_ task: String = task1, agent: String = "a1", name: String = "Deploy", asks: Bool = false) -> OwnTrail {
  OwnTrail(agentId: agent, agentName: name, control: ctl(task), asks: asks)
}

/// Karta otwarta na pracującej turze z odczytaną kartą zadania i wyłącznikiem `on`.
private func opened(_ state: String = "working", asks: Bool = false, trails extra: [OwnTrail] = []) -> OwnControl {
  var c = OwnControl(zone: utc)
  _ = c.trails([trail(asks: asks)] + extra, now: now)
  c.card(.success(card(state: state)), id: task1)
  _ = c.show(task1, now: now)
  c.status(.success(MultiplayerStatus(enabled: true, listening: true, gate: "listening", ownControl: true)))
  return c
}

private func texts(_ s: OwnControlScreen) -> String {
  ([s.title.word, s.title.rest ?? ""] + (s.prompt?.lines ?? []) + s.notes.flatMap(\.lines) + [s.switchValue]
   + s.switchNotes.flatMap(\.lines) + [s.keys.text, s.accessibility]).joined(separator: "\n")
}

@Suite("Mac docelowy · ślad w liście i w pasie")
struct OwnTrailTests {
  @Test func dekodujeMpControlPoblazliwie() throws {
    let rows: [[String: Any]] = [
      ["id": "a1", "group": "working", "mpControl": ["byName": "laptop", "taskId": task1, "since": 1000]],
      ["id": "a2", "group": "working", "mpControl": ["byName": "laptop", "since": 1000]],
      ["id": "a3", "group": "working", "mpControl": "zły kształt"],
      ["id": "a4", "group": "working"],
    ]
    let d = try JSONSerialization.data(withJSONObject: ["now": now, "agents": rows])
    let s = try AgentsSnapshot.decode(d)
    #expect(s.agents.map(\.id) == ["a1", "a2", "a3", "a4"], "zły kształt pola nie zabiera wiersza")
    #expect(s.agents[0].mpControl == WidgetMpControl(byName: "laptop", taskId: task1, since: 1000))
    #expect(s.agents[1].mpControl == nil)
    #expect(s.agents[2].mpControl == nil)
    #expect(s.agents[3].mpControl == nil)
  }

  @Test func wierszPochodzeniaPojawiaSieZeSlademIZnikaPoTurze() {
    var c = OwnControl(zone: utc)
    let fx = c.trails(OwnTrail.from([agent("a1", "working", control: ctl())]), now: now)
    #expect(fx == [.readCard(task1)], "nowy ślad czyta kartę zadania raz")
    let cells = [MacSignCell(peerId: pStudio, label: "1", name: "studio"), MacSignCell(peerId: pLaptop, label: "2", name: "laptop")]
    // Przed odczytem karty: zegar tury, litera z nazwy.
    var o = c.origins(cells: cells, now: now)
    #expect(o["a1"] == WidgetLineOrigin(taskId: task1, mac: "laptop", label: "L", kind: .laptop, value: "2:14"))
    c.card(.success(card(state: "allowed")), id: task1)
    o = c.origins(cells: cells, now: now)
    #expect(o["a1"]?.value == "waiting", "prompt przyjęty, jeszcze niewpisany")
    #expect(o["a1"]?.label == "2", "etykieta z pasa, przez Maca nadawcy z karty")
    c.card(.success(card(state: "working")), id: task1)
    #expect(c.origins(cells: cells, now: now)["a1"]?.value == "2:14")

    var r3 = WidgetR3Context.twoMacs
    r3.trails = c.origins(cells: cells, now: now)
    let m = model([agent("a1", "working", control: ctl()), agent("a2", "working")])
    let b = body(m, r3: r3)
    let l = b.lines.first { $0.id == "a1" }
    #expect(l?.origin?.text == "From laptop")
    #expect(l?.height == WidgetLineLayout.listRow + WidgetLineLayout.row, "wiersz pochodzenia 22 pt pod wierszem agenta")
    #expect(b.height == body(m).height + WidgetLineLayout.row)
    #expect(b.lines.count == 2 && b.more == nil && b.title == nil, "wiersz pochodzenia nie liczy się jako agent")

    // Koniec tury: pole znika z migawki, ślad i wiersz razem z nim.
    _ = c.trails(OwnTrail.from([agent("a1", "done"), agent("a2", "working")]), now: now)
    #expect(c.origins(cells: cells, now: now).isEmpty)
    #expect(c.marks.isEmpty)
  }

  @Test func dlugaNazwaZostajeWWierszuAZegarCaly() {
    var c = OwnControl(zone: utc)
    _ = c.trails([OwnTrail(agentId: "a1", agentName: "Deploy", control: ctl(by: "studio-render-farm-basement-rack-2"))], now: now)
    let o = c.origins(cells: [], now: now)["a1"]
    #expect(o?.value == "2:14")
    #expect(o?.kind == .studio)
    #expect(o?.text == "From studio-render-farm-basement-rack-2", "nazwę tnie widok na końcu, zegar ma fixedSize")
  }

  @Test func agentZeSlademJestWsrodWidocznychZarazPoCzekajacych() {
    // Pięciu pracujących i jeden czekający; ślad niesie najdawniej aktywny z pracujących (bez śladu byłby ukryty).
    var rows = (0..<5).map { agent("w\($0)", "working", last: Double($0 + 1) * 1000) }
    rows.append(agent("q", "needs", last: 500))
    rows[4].mpControl = ctl()
    var r3 = WidgetR3Context.twoMacs
    r3.trails = ["w4": WidgetLineOrigin(taskId: task1, mac: "laptop", label: "L", kind: .laptop, value: "2:14")]
    let b = body(model(rows), r3: r3)
    #expect(b.lines.map(\.id).prefix(2) == ["q", "w4"])
    #expect(!body(model(rows)).lines.map(\.id).contains("w4"), "bez śladu ten agent jest pod licznikiem")
    // Widok wszystkich agentów: stała wysokość wiersza, bez wiersza pochodzenia.
    let more = body(model(rows), r3: r3, mode: .more)
    #expect(more.moreView?.rows.allSatisfy { $0.origin == nil } == true)
  }

  @Test func bezMultiplayeraListaBajtWBajtJakPrzedtem() {
    // Pole w migawce, ale bez śladów w kontekście (flaga albo Multiplayer wyłączony): to samo co bez pola.
    let with = model([agent("a1", "working", control: ctl()), agent("a2", "needs")])
    let without = model([agent("a1", "working"), agent("a2", "needs")])
    #expect(body(with) == body(without))
    #expect(OwnTrail.from([]) == [])
  }

  @Test func kropkaPrzySterujacymMacuZostajeBezKontaktu() {
    let c = OwnControlMark(peerId: pLaptop, taskId: task1, since: 1)
    var f = MacFacts(prompts: [MacPrompt(taskId: task1, kind: .working, since: 1, control: true)], reachable: false)
    #expect(MacBandMark.pick(f)?.rank == .working, "ślad jest lokalny: kropka nie gaśnie bez kontaktu")
    f.prompts = [MacPrompt(taskId: task1, kind: .working, since: 1)]
    #expect(MacBandMark.pick(f) == nil, "własny prompt do Maca bez kontaktu nadal gaśnie")
    var band = OwnBand()
    _ = band.own(.success([MultiplayerOwnMac(peerId: pLaptop, displayName: "laptop", address: "a", state: "active",
                                             keyId: nil, words: nil, roleHere: "own")]))
    band.agents(.failure(.unreachable), peerId: pLaptop)
    let cell = band.cells(desk: nil, openPeer: nil, control: [c]).first
    #expect(cell?.mark?.rank == .working)
    #expect(cell?.reachable == false, "znak przygasa")
    #expect(cell?.control == task1, "klik otwiera kartę sterowania")
    let plain = band.cells(desk: nil, openPeer: nil).first
    #expect(plain?.mark == nil && plain?.control == nil, "bez śladu znak jak dotąd")
  }
}

@Suite("Mac docelowy · karta sterowania")
struct OwnControlCardTests {
  @Test func pracaWysokoscITresc() throws {
    let c = opened()
    let s = try #require(c.screen(now: now))
    #expect(s.title.mac == "laptop" && s.title.agent == "Deploy" && s.title.word == "2:14")
    #expect(s.title.stop == .active("Stop turn"))
    #expect(s.prompt?.lines.count == 2)
    #expect(s.switchLabel == "prompts from your Macs" && s.switchValue == "on")
    #expect(s.switchNotes.flatMap(\.lines) == ["off stops this turn"])
    #expect(s.keys.text == "space stop taking prompts|esc")
    #expect(s.height == 147)
  }

  @Test func niewpisanyIkonaCzynnaIZdanieOPrompcie() throws {
    var c = opened("allowed")
    var s = try #require(c.screen(now: now))
    #expect(s.title.word == "waiting")
    #expect(s.title.stop == .active("Stop turn"), "stop obejmuje też prompt przyjęty, jeszcze niewpisany")
    #expect(s.notes.flatMap(\.lines) == ["its terminal is busy or has unsent text", "typed in when it is free, within 10 minutes"])
    #expect(s.switchNotes.flatMap(\.lines) == ["off drops this prompt"], "zdanie o wyłączniku, nie o stopie")
    #expect(s.height == 187)
    #expect(c.press(.stop, now: now) == [.stop(task1)])
    #expect(c.press(.stop, now: now) == [], "jedno wywołanie na gest")
    s = try #require(c.screen(now: now))
    #expect(!texts(s).contains("stopped"), "przed odpowiedzią nie ma słowa stopped")
  }

  @Test func needsApprovalIDone() throws {
    var c = opened(asks: true)
    var s = try #require(c.screen(now: now))
    #expect(s.title.word == "needs approval" && s.title.wordTone == .waiting)
    #expect(s.title.stop == .active("Stop turn"))
    // Koniec tury: ślad znika, karta stoi do esc ze stanem z karty zadania.
    let fx = c.trails([], now: now)
    #expect(fx == [.readCard(task1)])
    c.card(.success(card(state: "answered", decidedAt: now - 134_000 + 228_000)), id: task1)
    s = try #require(c.screen(now: now))
    #expect(s.title.word == "done" && s.title.rest == " · 3:48")
    #expect(s.title.stop == .none)
    #expect(s.switchNotes.isEmpty)
    #expect(s.height == 130)
    _ = c.press(.escape, now: now)
    #expect(c.open == nil && c.cards.isEmpty)
  }

  @Test func stopPotwierdzonyDopieroPo200ZInterrupted() throws {
    var c = opened()
    #expect(c.press(.stop, now: now) == [.stop(task1)])
    #expect(c.press(.stop, now: now) == [], "jedno wywołanie na gest")
    var s = try #require(c.screen(now: now))
    #expect(s.title.stop == .inactive("Stop turn"))
    #expect(s.keys.text == "stop requested|waiting for its terminal")
    #expect(!texts(s).contains("stopped"))
    let ok = try JSONSerialization.data(withJSONObject: ["ok": true, "state": "declined", "interrupted": true])
    #expect(c.stopped(.ok(ok), id: task1, now: now + 19_000) == [.readCard(task1)])
    _ = c.trails([], now: now + 19_000)
    s = try #require(c.screen(now: now + 19_000))
    #expect(s.title.word == "stopped" && s.title.rest == " · 2:33")
    #expect(s.notes.flatMap(\.lines) == ["the turn was interrupted here", "what it already did stays done",
                                          "saved · laptop sees it stopped here"])
    #expect(s.height == 187)
  }

  /// Scenariusz trasą okna: `⌘.` przez `OwnControl.route` do sterownika, `POST inbox/{id}/stop` na atrapie usługi,
  /// odpowiedź `reached: false` i karta po ponownym odczycie.
  @Test func stopNiewpisanegoPromptuKlawiszemPrzezSterownik() throws {
    final class T: MultiplayerTransport {
      var calls: [String] = []
      var state = "allowed"
      func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
        calls.append("\(method) \(path)")
        func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
        switch (method, path) {
        case ("GET", "status"):
          done(json(["ok": true, "enabled": true, "listening": true, "gate": "listening", "ownControl": true, "acceptRequests": false]))
        case ("GET", "inbox/\(task1)"):
          done(json(["ok": true, "card": ["id": task1, "peerId": pLaptop, "from": ["displayName": "laptop", "login": "nora@example.test", "verified": true],
                                          "kind": "own-prompt", "scope": [], "quote": "Pull main and restart the queue worker.",
                                          "remainingMs": 0, "state": state, "contentHash": String(repeating: "a", count: 64),
                                          "deliveredAt": now - 140_000] as [String: Any]]))
        case ("POST", "inbox/\(task1)/stop"):
          state = "declined"
          done(json(["ok": true, "state": "declined", "interrupted": true, "reached": false]))
        default:
          done(.failed)
        }
      }
    }
    let t = T()
    var clock = now
    let d = OwnControlDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { clock }, zone: utc)
    d.agents([agent("a1", "working", control: ctl())])
    d.show(task1)
    var s = try #require(d.model.screen(now: clock))
    #expect(s.title.word == "waiting" && s.title.stop == .active("Stop turn"))
    guard case let .key(k) = OwnControl.route(keyCode: 47, flags: [.command], isRepeat: false) else {
      Issue.record("⌘. nie trafia do karty"); return
    }
    clock += 19_000
    d.press(k)
    #expect(t.calls.filter { $0 == "POST inbox/\(task1)/stop" }.count == 1)
    d.agents([agent("a1", "idle")])
    s = try #require(d.model.screen(now: clock))
    #expect(s.title.word == "stopped" && s.title.rest == " · 2:33")
    #expect(s.title.stop == OwnLiveStop.none)
    #expect(s.notes.flatMap(\.lines) == ["the prompt was not typed in", "it will not be typed in later",
                                          "saved · laptop sees it stopped here"])
    #expect(!texts(s).contains("interrupted"), "nic nie przerwano: prompt nie dotarł do sesji")
    #expect(OwnControl.route(keyCode: 47, flags: [.command], isRepeat: true) == .swallow, "powtórzenie ⌘. nic nie woła")
  }

  @Test func stopBezPotwierdzeniaNieMowiStopped() throws {
    var c = opened()
    _ = c.press(.stop, now: now)
    let d = try JSONSerialization.data(withJSONObject: ["ok": true, "state": "declined", "interrupted": false])
    _ = c.stopped(.ok(d), id: task1, now: now)
    let s = try #require(c.screen(width: 300, now: now))
    #expect(s.title.word == "not confirmed")
    #expect(!texts(s).contains("stopped"))
    #expect(s.notes.flatMap(\.lines).prefix(2).joined(separator: " ") == "its terminal did not confirm the stop",
            "przy 300 pt zdanie się zawija (35 znaków)")
    #expect(s.keys.text == "space stop taking prompts|esc", "przy 300 pt `open terminal` ustępuje")
    #expect(try #require(c.screen(now: now)).keys.right.map(\.word) == ["open terminal"])
    #expect(c.press(.terminal, now: now) == [.terminal("a1")])
  }

  @Test func stopNiezapisanyIZaPozno() throws {
    var c = opened()
    _ = c.press(.stop, now: now)
    _ = c.stopped(.refused(status: 503, code: "not-saved"), id: task1, now: now)
    var s = try #require(c.screen(now: now))
    #expect(s.keys.text == "stop not saved|⌘R retry|esc")
    #expect(s.title.stop == .inactive("Stop turn"))
    #expect(c.press(.retry, now: now) == [.stop(task1)], "⌘R powtarza to samo wywołanie")
    _ = c.stopped(.refused(status: 409, code: "state-changed"), id: task1, now: now)
    c.card(.success(card(state: "canceled", decidedAt: 0)), id: task1)
    _ = c.trails([], now: now)
    s = try #require(c.screen(now: now))
    #expect(s.title.word == "canceled" && s.title.rest == " · 00:00", "za późno: zwykły stan końcowy")
    #expect(s.notes.flatMap(\.lines) == ["laptop canceled this turn", "what it already did stays done"])
    #expect(s.keys.text == "space stop taking prompts|esc", "bez dodatkowego zdania")
  }

  @Test func wylacznikWylaczaOdRazuWlaczaTylkoSwiadomie() throws {
    var c = opened()
    #expect(c.press(.on, now: now) == [], "włączony nie włącza się drugi raz")
    #expect(c.press(.off, now: now) == [.setSwitch(false)])
    #expect(c.press(.off, now: now) == [], "w trakcie zapisu nic")
    c.switched(.ok(Data()), target: false)
    var s = try #require(c.screen(now: now))
    #expect(s.switchValue == "off" && s.switchStrong)
    #expect(s.switchNotes.flatMap(\.lines) == ["no new prompts get in", "this turn is being stopped"])
    #expect(s.title.stop == .active("Stop turn"), "stop zostaje czynny, dopóki karta nie odczyta końca tury")
    #expect(s.keys.text == "⌘↵ take prompts again|esc")
    #expect(s.height == 164)
    #expect(c.press(.off, now: now) == [], "spacja przy off nic nie robi")
    #expect(c.press(.on, now: now) == [.setSwitch(true)])
    s = try #require(c.screen(now: now))
    #expect(s.switchValue == "off", "on dopiero po 200")
    c.switched(.refused(status: 503, code: "not-saved"), target: true)
    s = try #require(c.screen(now: now))
    #expect(s.switchValue == "off")
    #expect(s.keys.text == "not saved · still off|⌘R retry|esc")
    #expect(c.press(.retry, now: now) == [.setSwitch(true)])
    c.switched(.ok(Data()), target: true)
    #expect(try #require(c.screen(now: now)).switchValue == "on")
  }

  @Test func wylaczenieNiezapisaneTrzymaSieOdRazu() throws {
    var c = opened()
    _ = c.press(.off, now: now)
    c.switched(.refused(status: 503, code: "not-saved"), target: false)
    let s = try #require(c.screen(now: now))
    #expect(s.switchValue == "off")
    #expect(s.keys.text == "off now · not saved|⌘R retry|esc")
    // Odczyt stanu w trakcie zapisu nie przestawia wartości.
    _ = c.press(.retry, now: now)
    c.status(.success(MultiplayerStatus(enabled: true, listening: true, gate: "listening", ownControl: true)))
    #expect(c.switchOn == false)
  }

  @Test func klawiszeEnterIPowtorzenieNicNieRobia() {
    #expect(OwnControl.route(keyCode: 36, flags: [], isRepeat: false) == .swallow, "sam Enter")
    #expect(OwnControl.route(keyCode: 76, flags: [], isRepeat: false) == .swallow)
    #expect(OwnControl.route(keyCode: 36, flags: [.command], isRepeat: false) == .key(.on))
    #expect(OwnControl.route(keyCode: 36, flags: [.command], isRepeat: true) == .swallow, "powtórzenie ⌘↵")
    #expect(OwnControl.route(keyCode: 49, flags: [], isRepeat: false) == .key(.off))
    #expect(OwnControl.route(keyCode: 49, flags: [], isRepeat: true) == .swallow)
    #expect(OwnControl.route(keyCode: 47, flags: [.command], isRepeat: false) == .key(.stop))
    #expect(OwnControl.route(keyCode: 15, flags: [.command], isRepeat: false) == .key(.retry))
    #expect(OwnControl.route(keyCode: 53, flags: [], isRepeat: false) == .key(.escape))
    #expect(OwnControl.route(keyCode: 0, flags: [], isRepeat: false) == .pass)
    #expect(OwnControl.click(GlaukaSurface.Key("⌘↵", "take prompts again")) == .on)
    #expect(OwnControl.click(GlaukaSurface.Key("", "stop requested")) == nil)
  }

  @Test func dwieTuryLicznikIStrzalki() throws {
    var c = opened(trails: [trail(task2, agent: "a2", name: "Scraper")])
    c.card(.success(card(task2, peer: pStudio, quote: "When the crawl is done, export the failures.")), id: task2)
    var s = try #require(c.screen(now: now))
    #expect(s.keys.right.map(\.word) == ["1/2"])
    #expect(c.press(.down, now: now) == [.readCard(task2), .readStatus])
    s = try #require(c.screen(now: now))
    #expect(s.title.agent == "Scraper" && s.keys.right.map(\.word) == ["2/2"])
  }

  @Test func kartaInnegoZadaniaNieWchodzi() {
    var c = OwnControl(zone: utc)
    _ = c.trails([trail()], now: now)
    c.card(.success(card(task2, peer: pStudio)), id: task1)
    #expect(c.cards.isEmpty, "odpowiedź z innym numerem zadania nie podmienia karty")
    c.card(.success(card(task2, peer: pStudio)), id: task2)
    #expect(c.cards.isEmpty, "karta zadania bez śladu i nieotwarta nie jest trzymana")
    #expect(c.marks.isEmpty, "bez karty nie wiadomo, który Mac steruje: bez kropki")
  }

  @Test func odczytyCo10sICo2sPrzyOtwartej() {
    var c = OwnControl(zone: utc)
    _ = c.trails([trail()], now: now)
    #expect(c.tick(now: now + 9_999).isEmpty)
    #expect(c.tick(now: now + 10_000) == [.readCard(task1)])
    _ = c.show(task1, now: now + 10_000)
    #expect(c.tick(now: now + 12_000) == [.readCard(task1), .readStatus])
  }

  @Test func waskaPowierzchniaNazwyUstepuja() throws {
    var c = OwnControl(zone: utc)
    _ = c.trails([OwnTrail(agentId: "a1", agentName: "Transcode-nightly-archive", control: ctl(by: "studio-render-farm-basement"))], now: now)
    c.card(.success(card()), id: task1)
    _ = c.show(task1, now: now)
    for w: CGFloat in [300, 319, 360] {
      let s = try #require(c.screen(width: w, now: now))
      let used = CGFloat(s.title.mac.count + 3 + s.title.agent.count + 1 + s.title.word.count) * SurfaceTokens.charWidth
        + SurfaceTokens.stopIcon + SurfaceTokens.dotToName
      #expect(used <= w - 2 * SurfaceTokens.padSide, "tytuł mieści się przy \(w) pt")
      #expect(s.title.word == "2:14", "zegar zostaje cały")
      #expect(s.prompt.map { $0.lines.count <= 2 } ?? true)
    }
  }

  @Test func bezMultiplayeraNicNieCzytaIKartaSieNieOtwiera() {
    final class T: MultiplayerTransport {
      var calls: [String] = []
      func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
        calls.append("\(method) \(path)")
        done(.failed)
      }
    }
    let t = T()
    let d = OwnControlDriver(client: MultiplayerClient(transport: t), isOn: { false }, clock: { now })
    d.agents([agent("a1", "working", control: ctl())])
    d.show(task1)
    d.tick()
    #expect(t.calls.isEmpty)
    #expect(d.model.trails.isEmpty && d.model.open == nil)
  }
}
