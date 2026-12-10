// Znaki Twoich Maków w pasie: pierwszeństwo znaku stanu (`MacBandMark.pick`), brak kontaktu, reguła liczby znaków
// w budżecie szerokości (`MacWing.layout`), co otwiera klik (`MacSignCell.click`), fakty z `outbox`, listy agentów
// i linii w rozmowie (`OwnBand`), odczyty co 30 s i 10 s, Multiplayer wyłączony i pas bez zmian bez Maków.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let pMini = "peer_0000000000000001"
private let pStudio = "peer_0000000000000002"
private let pLaptop = "peer_0000000000000003"
private let sid = "00000000-0000-4000-8000-000000000001"
private let sid2 = "00000000-0000-4000-8000-000000000002"

private func p(_ kind: MacPrompt.Kind, _ since: Double, id: String? = nil, sid: String? = nil) -> MacPrompt {
  MacPrompt(taskId: id ?? "mpo_\(Int(since))", sid: sid, kind: kind, since: since)
}

private func mac(_ i: Int, _ mark: MacBandMark? = nil, open: Bool = false) -> MacWingCell {
  .mac(MacSignCell(peerId: "peer_\(i)", label: "\(i)", name: "mac-\(i)", mark: mark, open: open))
}

private func mark(_ r: MacMarkRank, _ since: Double = 0) -> MacBandMark { MacBandMark(rank: r, since: since) }

private let nora = MultiplayerBandAsk(peerId: "peer_nora", metal: "patina", count: 1, questionId: "mpi_1")

private final class Transport: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [String] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let key = "\(method) \(path)"
    calls.append(key)
    done(replies[key] ?? .refused(status: 404, code: "not found"))
  }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
}

private func ownBody(_ t: Transport, _ macs: [(String, String)]) -> MultiplayerCallResult {
  t.json(["ok": true, "macs": macs.map { p, n in
    ["peerId": p, "displayName": n, "address": "https://\(n).example.ts.net:8443", "state": "active",
     "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any]
  }])
}

private func row(_ id: String, _ state: String, to: String = pMini, createdAt: Double = 1_000, reason: String? = nil,
                 kind: String = "own-prompt") -> [String: Any] {
  ["id": id, "to": ["peerId": to, "displayName": "mini"], "kind": kind, "state": state, "ladder": [[String: Any]](),
   "side": reason.map { ["label": "x", "reason": $0] as Any } ?? NSNull(), "stop": NSNull(), "createdAt": createdAt,
   "endedAt": NSNull(), "quoteHead": "Pull main."]
}

private func outbox(_ t: Transport, _ rows: [[String: Any]]) -> MultiplayerCallResult { t.json(["ok": true, "outbox": rows]) }

private func agents(_ t: Transport, pendingSid: String? = nil) -> MultiplayerCallResult {
  t.json(["ok": true, "agents": [sid, sid2].map { s -> [String: Any] in
    ["sid": s, "name": s == sid ? "Deploy" : "Build", "project": "infra", "agent": "claude", "state": "working",
     "pending": s == pendingSid, "canTake": false]
  }])
}

@Suite("Pas · znaki Maków")
struct MacBandTests {
  // MARK: pierwszeństwo

  /// Każdy wiersz tabeli pierwszeństwa: `?` > czerwień > zieleń > pomarańcz; nic = brak.
  @Test func pierwszenstwo() {
    func pick(_ ps: [MacPrompt], pending: Set<String> = [], reach: Bool = true) -> MacMarkRank? {
      MacBandMark.pick(MacFacts(prompts: ps, pendingSids: pending, reachable: reach))?.rank
    }
    let all = [p(.working, 1, sid: sid), p(.refused, 2), p(.answer, 3), p(.working, 4, sid: sid2)]
    #expect(pick(all, pending: [sid]) == .ask)
    #expect(pick(all) == .refused)
    #expect(pick([p(.answer, 3), p(.working, 4)]) == .answer)
    #expect(pick([p(.working, 4)]) == .working)
    #expect(pick([]) == nil)
    // Brak kontaktu: pomarańcz i `?` gasną, czerwień i zieleń zostają.
    #expect(pick([p(.working, 1, sid: sid)], pending: [sid], reach: false) == nil)
    #expect(pick([p(.working, 1, sid: sid), p(.refused, 2)], pending: [sid], reach: false) == .refused)
    #expect(pick([p(.answer, 3), p(.working, 1)], reach: false) == .answer)
    // `?` tylko dla sesji, która wykonuje Twój prompt: inny agent czekający tam na zgodę nie zapala `?`.
    #expect(pick([p(.working, 1, sid: sid)], pending: [sid2]) == .working)
    #expect(pick([p(.working, 1)], pending: [sid]) == .working)
  }

  /// Remis tego samego stopnia: najstarszy prompt; wynik nie zależy od kolejności wejścia.
  @Test func remisNajstarszy() {
    let ps = [p(.refused, 30, id: "c"), p(.refused, 10, id: "b"), p(.refused, 10, id: "a"), p(.answer, 1)]
    var seen: Set<String> = []
    for perm in [ps, ps.reversed(), [ps[2], ps[0], ps[3], ps[1]], [ps[1], ps[3], ps[0], ps[2]]] {
      let m = MacBandMark.pick(MacFacts(prompts: Array(perm)))
      #expect(m?.rank == .refused && m?.since == 10)
      seen.insert(m?.taskId ?? "")
    }
    #expect(seen == ["a"])
  }

  // MARK: liczba znaków

  @Test func budzety() {
    #expect(SurfaceTokens.macWingBudget(screenWidth: 1280) == 168)
    #expect(SurfaceTokens.macWingBudget(screenWidth: 1440) == 168)
    #expect(SurfaceTokens.macWingBudget(screenWidth: 1499) == 168)
    #expect(SurfaceTokens.macWingBudget(screenWidth: 1500) == 192)
    #expect(SurfaceTokens.macWingBudget(screenWidth: 1699) == 192)
    #expect(SurfaceTokens.macWingBudget(screenWidth: 1728) == 216)
  }

  /// Tabela reguły liczby znaków dla budżetów 168, 192 i 216 pt.
  @Test func liczbaZnakow() {
    func cells(_ macs: Int, people: Int) -> [MacWingCell] {
      (1...macs).map { mac($0) } + Array(repeating: MacWingCell.person(nora), count: people)
    }
    // 168 pt: 2 Maki i osoba → 97; 4 Maki i osoba → 167; 5 Maków i 2 osoby → 4 znaki i `+3` (155); 1 Mac → 27.
    var w = MacWing.layout(cells(2, people: 1), budget: 168)
    #expect(w.cells.count == 3 && w.more == 0 && w.width == 97)
    w = MacWing.layout(cells(4, people: 1), budget: 168)
    #expect(w.cells.count == 5 && w.more == 0 && w.width == 167)
    w = MacWing.layout(cells(5, people: 2), budget: 168)
    #expect(w.cells.count == 4 && w.more == 3 && w.width == 155)
    w = MacWing.layout(cells(1, people: 0), budget: 168)
    #expect(w.cells.count == 1 && w.width == 27)
    // 192 pt: 5 komórek (167) i 6 komórek jako 5 i `+1` (190); 216 pt: 6 komórek (202), 7 jako 6 i `+1` (225 > 216 → 5 i `+2`).
    #expect(MacWing.layout(cells(5, people: 0), budget: 192).width == 167)
    w = MacWing.layout(cells(6, people: 0), budget: 192)
    #expect(w.cells.count == 5 && w.more == 1 && w.width == 190 && w.width <= 192)
    #expect(MacWing.layout(cells(6, people: 0), budget: 216).width == 202)
    w = MacWing.layout(cells(7, people: 0), budget: 216)
    #expect(w.cells.count == 5 && w.more == 2 && w.width <= 216)
    // Każdy wynik mieści się w budżecie.
    for b: CGFloat in [168, 192, 216] {
      for n in 1...12 { #expect(MacWing.layout(cells(n, people: 0), budget: b).width <= b) }
    }
  }

  /// Komórka ze stanem i otwarta nigdy nie chowają się przed komórką bez stanu; kolejność widocznych = wejścia;
  /// pod `+N` znaki bez stanu od zewnątrz; znak stanu nie zmienia szerokości.
  @Test func ktoZostaje() {
    let all = [mac(1), mac(2), mac(3), mac(4), mac(5, mark(.working)), mac(6, open: true), mac(7)]
    let w = MacWing.layout(all, budget: 168)
    let ids = w.cells.compactMap { c -> String? in if case let .mac(m) = c { return m.label }; return nil }
    #expect(ids == ["1", "2", "5", "6"] && w.more == 3 && w.firstHidden == "peer_3")
    // Więcej stanów niż miejsc: najwyższe pierwszeństwo, przy remisie najstarsze.
    let busy = [mac(1, mark(.working, 1)), mac(2, mark(.answer, 5)), mac(3, mark(.refused, 9)), mac(4, mark(.ask, 3)),
                mac(5, mark(.answer, 2)), mac(6, mark(.working, 0)), mac(7)]
    let b = MacWing.layout(busy, budget: 168)
    let bi = b.cells.compactMap { c -> String? in if case let .mac(m) = c { return m.label }; return nil }
    #expect(bi == ["2", "3", "4", "5"] && b.more == 3)
    // Pytanie od osoby czeka na Ciebie: zostaje przed znakiem bez stanu.
    let withPerson = MacWing.layout([mac(1), mac(2), mac(3), mac(4), mac(5), .person(nora)], budget: 168)
    #expect(withPerson.cells.last == .person(nora) && withPerson.cells.count == 4)
    // Szerokość nie zależy od stanów.
    let quiet = MacWing.layout((1...7).map { mac($0) }, budget: 168)
    #expect(quiet.width == w.width && quiet.width == b.width)
    #expect(MacWing.layout([mac(1), mac(2)], budget: 168).width == MacWing.layout([mac(1, mark(.ask)), mac(2, open: true)], budget: 168).width)
  }

  // MARK: klik

  /// Tabela kliku: bez znaku lista; pomarańcz i `?` podgląd, znak zostaje; zieleń i czerwień otwierają prompt i gasną;
  /// przy szkicu do tego Maca zawsze lista.
  @Test func klik() {
    func click(_ m: MacBandMark?, reach: Bool = true, draft: Bool = false) -> (RightOpens, Bool) {
      let r = MacSignCell(peerId: pMini, label: "1", name: "mini", mark: m, reachable: reach).click(draftToThisMac: draft)
      return (r.opens, r.clears)
    }
    #expect(click(nil) == (.list, false))
    #expect(click(mark(.working)) == (.live, false))
    #expect(click(mark(.ask)) == (.live, false))
    #expect(click(mark(.answer)) == (.answer, true))
    #expect(click(mark(.refused)) == (.refused, true))
    #expect(click(nil, reach: false) == (.list, false))
    #expect(click(mark(.refused), reach: false) == (.refused, true))
    #expect(click(mark(.ask), draft: true) == (.list, false))
  }

  // MARK: fakty z usługi

  @Test func rodzajZeStanu() throws {
    let t = Transport()
    func k(_ state: String, reason: String? = nil) throws -> MacPrompt.Kind? {
      let d = try #require({ if case let .ok(d) = outbox(t, [row("a", state, reason: reason)]) { return d }; return nil }())
      return OwnBand.kind(try MultiplayerDecode.outbox(d)[0])
    }
    for s in ["queued", "waiting-for-peer", "held", "delivered", "seen", "allowed", "working", "canceling"] {
      #expect(try k(s) == .working, "\(s)")
    }
    #expect(try k("answered") == .answer)
    #expect(try k("declined") == .refused && k("expired") == .refused && k("failed", reason: "own-off") == .refused)
    #expect(try k("declined", reason: "Stopped by mini") == nil)
    #expect(try k("canceled") == nil)
  }

  /// Odczyty: pierwszy `outbox` uznaje skończone jako otwarte (start bez starych kropek); nowa odpowiedź zapala zieleń,
  /// otwarcie ją gasi; inny rodzaj zadania i inny Mac się nie liczą; 502 gasi pracę, 403 to kontakt.
  @Test func odczyty() {
    let t = Transport()
    var now: Double = 0
    var on = true
    let d = OwnBandDriver(client: MultiplayerClient(transport: t), isOn: { on }, macsOn: { true }, clock: { now })
    var changes = 0
    d.changed = { changes += 1 }
    t.replies["GET own"] = ownBody(t, [(pMini, "mini"), (pStudio, "studio")])
    t.replies["GET own/\(pMini)/agents"] = agents(t)
    t.replies["GET own/\(pStudio)/agents"] = .refused(status: 502, code: "unreachable")
    t.replies["GET outbox"] = outbox(t, [row("old", "answered"), row("ask", "answered", kind: "ask-person"),
                                         row("run", "working", to: pStudio)])
    d.tick(open: false)
    #expect(t.calls == ["GET own", "GET own/\(pMini)/agents", "GET own/\(pStudio)/agents", "GET outbox"])
    var c = d.cells(desk: nil, openPeer: pStudio)
    #expect(c.map(\.label) == ["1", "2"] && c.map(\.kind) == [.mini, .studio])
    #expect(c[0].mark == nil && c[0].reachable && !c[0].open)
    // Studio śpi: prompt w drodze nie świeci, znak przygaszony; otwarty (obrys).
    #expect(c[1].mark == nil && !c[1].reachable && c[1].open)
    #expect(changes > 0)

    // 10 s później nic (spoczynek: 30 s); przy otwartej powierzchni 10 s wystarczy.
    t.calls = []
    now = 10_000
    d.tick(open: false)
    #expect(t.calls.isEmpty)
    t.replies["GET outbox"] = outbox(t, [row("old", "answered"), row("new", "answered", createdAt: 5_000),
                                         row("run", "working", to: pStudio)])
    t.replies["GET own/\(pStudio)/agents"] = .refused(status: 403, code: "own-off")
    d.tick(open: true)
    #expect(t.calls.count == 4)
    c = d.cells(desk: nil, openPeer: nil)
    #expect(c[0].mark?.rank == .answer && c[0].mark?.taskId == "new")
    #expect(c[1].mark?.rank == .working && c[1].reachable)
    d.opened("new")
    #expect(d.cells(desk: nil, openPeer: nil)[0].mark == nil)
    now = 39_000
    t.calls = []
    d.tick(open: false)
    #expect(t.calls.isEmpty)
    now = 40_000
    d.tick(open: false)
    #expect(t.calls.count == 4)

    // Multiplayer wyłączony: znaków nie ma i nic nie jest czytane.
    on = false
    t.calls = []
    now = 100_000
    d.tick(open: true)
    #expect(t.calls.isEmpty && d.cells(desk: nil, openPeer: nil).isEmpty && d.band == OwnBand())
  }

  /// Ponowny odczyt pęku po geście przy włączonym Multiplayerze (`holding`, np. Enter w polu wątku People): znaki
  /// Maków zostają w pasie, takt nic nie czyta i niczego nie czyści; po odczycie wszystko jak przedtem. Bez `holding`
  /// ta sama chwila (bramka akcji fałszywa) czyściła pas, więc znaki mrugały przy każdym geście.
  @Test func odczytPekuPoGescieNieGasiZnakow() {
    let t = Transport()
    var now: Double = 0
    var on = true, holding = false
    let d = OwnBandDriver(client: MultiplayerClient(transport: t), isOn: { on }, holding: { holding }, macsOn: { true },
                          clock: { now })
    t.replies["GET own"] = ownBody(t, [(pMini, "mini")])
    t.replies["GET own/\(pMini)/agents"] = agents(t)
    t.replies["GET outbox"] = outbox(t, [])
    d.tick(open: false)
    let before = d.cells(desk: nil, openPeer: nil)
    #expect(before.map(\.peerId) == [pMini])
    // Odczyt pęku w toku: bramka akcji gaśnie, bramka widoczności nie.
    on = false
    holding = true
    t.calls = []
    for s in stride(from: 1_000.0, through: 60_000, by: 1_000) { now = s; d.tick(open: true) }
    #expect(t.calls.isEmpty, "w czasie odczytu pęku nic nie jest czytane")
    #expect(d.cells(desk: nil, openPeer: nil) == before, "znaki Maków zostają w pasie")
    // Wynik: nadal włączony. Następny takt czyta jak zwykle.
    on = true
    holding = false
    d.tick(open: true)
    #expect(!t.calls.isEmpty && d.cells(desk: nil, openPeer: nil).map(\.peerId) == [pMini])
    // Wynik „wyłączony” (holding zdjęte, bramka fałszywa): pas czyści się od razu.
    on = false
    d.tick(open: true)
    #expect(d.cells(desk: nil, openPeer: nil).isEmpty && d.band == OwnBand())
  }

  /// Znak dostaje tylko para w stanie `active`: zaproszenie, kod do porównania, pauza i zmieniony klucz są bez znaku
  /// i bez odczytu listy agentów.
  @Test func paraNieaktywnaBezZnaku() {
    var band = OwnBand()
    func m(_ id: String, _ state: String) -> MultiplayerOwnMac {
      MultiplayerOwnMac(peerId: id, displayName: id, address: "a", state: state, keyId: nil, words: nil, roleHere: "own")
    }
    let states = ["invited-in", "invited-out", "unconfirmed", "paused", "key-changed"]
    let fx = band.own(.success(states.enumerated().map { m("peer_\($0.offset)", $0.element) }))
    #expect(fx.isEmpty && band.macs.isEmpty && band.cells(desk: nil, openPeer: nil).isEmpty)
    let fx2 = band.own(.success([m("peer_a", "paused"), m(pMini, "active"), m("peer_b", "unconfirmed")]))
    #expect(fx2 == [.readAgents(pMini)])
    let c = band.cells(desk: nil, openPeer: nil)
    #expect(c.map(\.peerId) == [pMini] && c.map(\.label) == ["1"])
  }

  /// Dodatek Other Macs wyłączony: nic nie jest czytane i znaków nie ma; wyłączenie po odczytach czyści znaki,
  /// a ponowne włączenie czyta od razu.
  @Test func dodatekOtherMacsWylaczony() {
    let t = Transport()
    var macsOn = false
    let d = OwnBandDriver(client: MultiplayerClient(transport: t), isOn: { true }, macsOn: { macsOn }, clock: { 0 })
    t.replies["GET own"] = ownBody(t, [(pMini, "mini")])
    t.replies["GET own/\(pMini)/agents"] = agents(t)
    t.replies["GET outbox"] = outbox(t, [])
    d.tick(open: true)
    #expect(t.calls.isEmpty && d.cells(desk: nil, openPeer: nil).isEmpty)
    macsOn = true
    d.tick(open: false)
    #expect(t.calls.contains("GET own") && d.cells(desk: nil, openPeer: nil).map(\.peerId) == [pMini])
    var changes = 0
    d.changed = { changes += 1 }
    macsOn = false
    t.calls = []
    d.tick(open: true)
    #expect(t.calls.isEmpty && d.cells(desk: nil, openPeer: nil).isEmpty && d.band == OwnBand() && changes == 1)
  }

  /// `?` dla sesji, która wykonuje prompt z rozmowy po lewej; linia w rozmowie ma pierwszeństwo przed starszą listą.
  @Test func liniaWRozmowie() {
    let t = Transport()
    let own = OwnDraftDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { 1_000 })
    t.replies["GET own/\(pMini)/agents"] = t.json(["ok": true, "agents": [
      ["sid": sid, "name": "Deploy", "project": "infra", "agent": "claude", "state": "idle", "pending": false, "canTake": true]]])
    own.open(OwnAddressee(peerId: pMini, mac: "mini", sid: sid, agent: "Deploy"))
    own.type("Pull main.")
    t.replies["POST own/preview"] = t.json(["ok": true, "preview": [
      "exact": ["to": pMini, "sid": sid, "text": "Pull main."], "masked": ["hits": 0, "strong": 0],
      "previewToken": "mpw_" + String(repeating: "0", count: 36), "confirm": NSNull()] as [String: Any]])
    t.replies["POST own/send"] = t.json(["ok": true, "task": row("mpo_1", "working", createdAt: 900)])
    own.enter(isRepeat: false)
    #expect(own.desk.lines.first?.taskId == "mpo_1")

    var band = OwnBand()
    _ = band.own(.success([MultiplayerOwnMac(peerId: pMini, displayName: "mini", address: "a", state: "active",
                                             keyId: nil, words: nil, roleHere: "own")]))
    band.agents(.success([OwnAgent(sid: sid, name: "Deploy", pending: true)]), peerId: pMini)
    // Lista `outbox` jeszcze bez tego zadania: stan i sesję daje linia.
    var m = band.cells(desk: own.desk, openPeer: nil)[0].mark
    #expect(m?.rank == .ask && m?.taskId == "mpo_1" && m?.line == own.desk.lines.first?.id)
    // Lista z odpowiedzią wygrywa z linią, która jeszcze mówi „working”.
    band.outbox(.success([]))
    band.outbox(.success([MultiplayerOutboxRow(id: "mpo_1", to: .init(peerId: pMini), kind: "own-prompt", state: "answered",
                                               createdAt: 900, quoteHead: nil)]))
    m = band.cells(desk: own.desk, openPeer: nil)[0].mark
    #expect(m?.rank == .answer)
    // Bez kontaktu: zieleń zostaje.
    band.agents(.failure(.unreachable), peerId: pMini)
    #expect(band.cells(desk: own.desk, openPeer: nil)[0].mark?.rank == .answer)
  }

  // MARK: pas

  /// Bez Maków pas jest taki jak przedtem (sama głowa osoby albo nic); z Makami jedna grupa komórek na końcu.
  @Test func pasBezMakowBezZmian() {
    var base = WidgetViewState.empty
    base.right = [.tab(id: "a", name: "A", hue: .green, dimmed: false)]
    base.rightWing = WidgetBandLayout.width(base.right)
    #expect(base.withMacs([], person: nil, budget: 168) == base)
    #expect(base.withMacs([], person: nora, budget: 168) == base.withPersonAsk(nora))
    let cells = [MacSignCell(peerId: pMini, label: "1", name: "mini"), MacSignCell(peerId: pStudio, label: "2", name: "studio")]
    let s = base.withMacs(cells, person: nora, budget: 168)
    guard case let .macs(w)? = s.right.last else { Issue.record("brak komórek"); return }
    #expect(w.cells.count == 3 && s.rightWing == base.rightWing + WidgetLayout.dotGap + 97)
    #expect(s.rightWing == WidgetBandLayout.width(s.right) && Array(s.right.prefix(1)) == base.right)
    let frames = WidgetBandLayout.frames(s.right, in: CGRect(x: 0, y: 0, width: 200, height: 38), leading: false)
    #expect(frames.last?.height == 22 && frames.last?.width == 97)
  }

  /// Rodzaj znaku z nazwy (usługa go nie podaje).
  @Test func rodzajZnaku() {
    #expect(MachineKind.guess("mini") == .mini && MachineKind.guess("Mac-mini-2") == .mini)
    #expect(MachineKind.guess("studio-render") == .studio && MachineKind.guess("Nora’s MacBook Pro") == .laptop)
    #expect(MachineKind.guess("laptop") == .laptop)
  }
}
