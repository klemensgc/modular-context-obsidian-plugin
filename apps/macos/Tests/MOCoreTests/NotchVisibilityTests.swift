// Ukrywanie przy wcięciu (`NotchVisibility`): znak ukrytego Maca schodzi z pasa (reszta i `+N` jak przy mniejszej
// liczbie Maków), stan przeżywa restart (izolowany magazyn ustawień), ukryty Mac nie jest odpytywany o agentów,
// usunięta para czyści wpis, ukryta sowa nie wraca, także gdy coś czeka (pytanie od osoby, prośba do agenta, prośba
// o sparowanie) — to liczy `waitingCount` dla licznika w pasku menu; podmenu „Visible in the notch” (kolejność,
// znaczniki, stan nieaktywny, brak pozycji bez par).
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let pMini = "peer_0000000000000011"
private let pStudio = "peer_0000000000000012"
private let pNora = "peer_0000000000000013"
private let t0: Double = 1_800_000_000_000

/// Izolowany magazyn ustawień (osobna domena, sprzątana po teście).
private final class Defaults {
  let name = "test.notch.\(UUID().uuidString)"
  let d: UserDefaults
  init() { d = UserDefaults(suiteName: name)! }
  deinit { d.removePersistentDomain(forName: name) }
}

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

private func own(_ t: Transport, _ macs: [(String, String, String)]) -> MultiplayerCallResult {
  t.json(["ok": true, "macs": macs.map { p, n, state in
    ["peerId": p, "displayName": n, "address": "https://\(n).example.ts.net:8443", "state": state,
     "keyId": NSNull(), "words": NSNull(), "roleHere": "own"] as [String: Any]
  }])
}

private func status() -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": String(repeating: "A", count: 43), "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 1, "outbox": 0]]
}

private func peer(_ id: String, _ name: String, state: String = "active", same: Bool = false) -> [String: Any] {
  ["peerId": id, "login": same ? "owner@example.test" : "\(name.lowercased())@example.test", "displayName": name,
   "address": "https://\(name.lowercased()).example.ts.net:8443", "state": state, "keyId": String(repeating: "B", count: 43),
   "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(), "alwaysOpenQuestions": false,
   "createdAt": t0, "updatedAt": t0, "version": "1.1.0-beta.1+1", "role": same ? "own" : "person", "sameLogin": same]
}

private func peers(_ o: [[String: Any]]) -> [MultiplayerPeer] {
  try! MultiplayerDecode.peers(try! JSONSerialization.data(withJSONObject: ["ok": true, "peers": o]))
}

private func cell(_ id: String, _ label: String, _ name: String) -> MacSignCell {
  MacSignCell(peerId: id, label: label, name: name)
}

private func macsIn(_ s: WidgetViewState) -> (cells: [MacWingCell], more: Int) {
  for i in s.right { if case let .macs(w) = i { return (w.cells, w.more) } }
  return ([], 0)
}

@Suite struct NotchVisibilityTests {
  /// Hide na znaku Maca: tylko ten znak schodzi, pozostałe zostają z tymi samymi etykietami; `+N` przeliczone; stan
  /// przeżywa restart (nowy magazyn na tej samej domenie ustawień); „Show” z menu przywraca.
  @Test func hideMacaPrzetrwaRestart() {
    let box = Defaults()
    let store = NotchVisibilityStore(storage: box.d)
    var changes = 0
    store.observe { changes += 1 }
    let base = WidgetViewState.empty
    let owl = MacWingOwl()
    let two = [cell(pMini, "1", "Mac mini"), cell(pStudio, "2", "Studio")]
    let all = base.withPeers(two, owl: owl, budget: 400, visibility: store.value)
    #expect(macsIn(all).cells == [.mac(two[0]), .mac(two[1]), .owl(owl)], "wszystko widać: pas jak dotąd")
    #expect(all == base.withPeers(two, owl: owl, budget: 400), "bez ukryć ta sama droga co przed zmianą")

    store.setMac(pMini, hidden: true)
    #expect(changes == 1)
    let one = base.withPeers(two, owl: owl, budget: 400, visibility: store.value)
    #expect(macsIn(one).cells == [.mac(two[1]), .owl(owl)], "Studio zostaje z etykietą 2, sowa za nim")
    #expect(one.rightWing < all.rightWing)

    // Restart: nowy magazyn czyta ten sam zapis.
    let again = NotchVisibilityStore(storage: box.d)
    #expect(again.value.hiddenMacs == [pMini] && !again.value.peopleHidden)

    // Pięć Maków w wąskim budżecie: ukrycie dwóch zmniejsza `+N`.
    let five = (1...5).map { cell("peer_00000000000000\(20 + $0)", "\($0)", "Mac \($0)") }
    let budget = MacWing.cellsWidth(3)
    let before = base.withPeers(five, owl: nil, budget: budget, visibility: NotchVisibility())
    let hid = NotchVisibility(hiddenMacs: [five[0].peerId, five[1].peerId])
    let after = base.withPeers(five, owl: nil, budget: budget, visibility: hid)
    #expect(macsIn(before).more > 0 && macsIn(after).more == 0 && macsIn(after).cells.count == 3)

    again.toggle(.mac(pMini))
    #expect(again.value.hiddenMacs.isEmpty && NotchVisibilityStore(storage: box.d).value.hiddenMacs.isEmpty)
  }

  /// Ukryty Mac nie jest odpytywany o agentów (zero wywołań `own/{id}/agents`), ale zostaje na liście (etykiety
  /// i ślad „From <Mac>” bez zmian); para usunięta z `GET own` czyści wpis.
  @Test func ukrytyMacBezOdczytowIUsunietaParaCzysci() {
    let box = Defaults()
    let store = NotchVisibilityStore(storage: box.d)
    store.setMac(pStudio, hidden: true)
    let t = Transport()
    var now: Double = 0
    let d = OwnBandDriver(client: MultiplayerClient(transport: t), isOn: { true }, macsOn: { true }, clock: { now },
                          visibility: store)
    t.replies["GET own"] = own(t, [(pMini, "mini", "active"), (pStudio, "studio", "active")])
    t.replies["GET own/\(pMini)/agents"] = t.json(["ok": true, "agents": [[String: Any]]()])
    t.replies["GET outbox"] = t.json(["ok": true, "outbox": [[String: Any]]()])
    d.tick(open: false)
    #expect(t.calls == ["GET own", "GET own/\(pMini)/agents", "GET outbox"])
    #expect(!t.calls.contains("GET own/\(pStudio)/agents"))
    let cells = d.cells(desk: nil, openPeer: nil)
    #expect(cells.map(\.label) == ["1", "2"], "sterownik zna oba Maki; ukrycie filtruje dopiero pas")
    #expect(store.value.visibleMacs(cells).map(\.peerId) == [pMini])

    // Para w innym stanie zostaje (wpis też), usunięta znika.
    t.replies["GET own"] = own(t, [(pMini, "mini", "active"), (pStudio, "studio", "paused")])
    now = OwnBand.restMs
    d.tick(open: false)
    #expect(t.calls.filter { $0 == "GET own" }.count == 2 && store.value.hiddenMacs == [pStudio])
    t.replies["GET own"] = own(t, [(pMini, "mini", "active")])
    now = 2 * OwnBand.restMs
    d.tick(open: false)
    #expect(store.value.hiddenMacs.isEmpty && NotchVisibilityStore(storage: box.d).value.hiddenMacs.isEmpty)
  }

  /// Hide zawsze chowa: ukryta sowa nie wraca ani przy pytaniu od osoby, ani przy prośbie do agenta (prawdziwy odczyt
  /// skrzynki `MultiplayerInboxWatch`), ani przy prośbie o sparowanie (`RightPeople` z zaproszeniem od osoby). Bez
  /// ukrycia sowa stoi z tym samym licznikiem; `waiting` liczy jak dotąd, a `waitingCount` (licznik w pasku menu) daje
  /// tę samą liczbę z ukryciem i bez.
  @Test func ukrytaSowaNieWracaGdyCosCzeka() {
    let hidden = NotchVisibility(peopleHidden: true)
    let shown = NotchVisibility()
    let base = WidgetViewState.empty
    #expect(hidden.owl(MacWingOwl(dot: true)) == nil)
    #expect(base.withPeers([], owl: MacWingOwl(), budget: 400, visibility: hidden) == base, "nic nie czeka: pas bez sowy")

    func count(kind: String) -> Int {
      let t = FakeMPBodyTransport()
      t.ok("GET status", status())
      t.ok("GET peers", ["ok": true, "peers": [peer(pNora, "Nora")]])
      t.ok("GET inbox", ["ok": true, "inbox": [
        ["id": "mpt_000000000000000000000001", "peerId": pNora, "from": ["displayName": "Nora", "login": "nora@example.test"],
         "kind": kind, "state": "received", "remainingMs": 600_000, "quoteHead": "Which endpoint?", "deliveredAt": t0,
         "seenAt": NSNull()] as [String: Any]]])
      let w = MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: SpyNotifier(), isOn: { true })
      w.tick()
      return w.band?.count ?? 0
    }
    var people = RightPeople()
    people.peers(.success(peers([peer(pNora, "Nora")])))
    for kind in ["ask-person", "ask-agent"] {
      let n = count(kind: kind)
      var o = people.owl(count: 0)!
      o.count = n
      #expect(n == 1 && NotchVisibility.waiting(o), "\(kind): coś czeka")
      #expect(hidden.owl(o) == nil && base.withPeers([], owl: o, budget: 400, visibility: hidden) == base,
              "\(kind): ukryta sowa nie wraca")
      #expect(macsIn(base.withPeers([], owl: o, budget: 400, visibility: shown)).cells == [.owl(o)],
              "\(kind): bez ukrycia sowa z licznikiem 1")
      #expect(NotchVisibility.waitingCount(asks: n, pairing: o.pairing, multiplayerOn: true) == 1)
    }
    #expect(hidden.owl(people.owl(count: 0)) == nil)
    people.peers(.success(peers([peer(pNora, "Nora"), peer("peer_0000000000000014", "Sam", state: "invited-in")])))
    let asks = people.owl(count: 0)!
    #expect(asks.pairing && asks.count == 0 && NotchVisibility.waiting(asks))
    #expect(base.withPeers([], owl: asks, budget: 400, visibility: hidden) == base, "prośba o sparowanie: sowa nie wraca")
    #expect(macsIn(base.withPeers([], owl: asks, budget: 400, visibility: shown)).cells == [.owl(asks)])
    #expect(NotchVisibility.waitingCount(asks: 0, pairing: asks.pairing, multiplayerOn: true) == 1)
    // Pytanie i karta osoby naraz: 2; bez Multiplayera zero.
    #expect(NotchVisibility.waitingCount(asks: 1, pairing: true, multiplayerOn: true) == 2)
    #expect(NotchVisibility.waitingCount(asks: 3, pairing: true, multiplayerOn: false) == 0)
    #expect(NotchVisibility.waitingCount(asks: -1, pairing: false, multiplayerOn: true) == 0)
    // Ukryte Maki działają jak dotąd: sowa ukryta, znak Maca też, widoczny Mac zostaje.
    let both = NotchVisibility(hiddenMacs: [pMini], peopleHidden: true)
    let two = [cell(pMini, "1", "Mac mini"), cell(pStudio, "2", "Studio")]
    #expect(macsIn(base.withPeers(two, owl: asks, budget: 400, visibility: both)).cells == [.mac(two[1])])
    // Zaproszenie od własnego Maca to nie prośba osoby.
    people.peers(.success(peers([peer(pNora, "Nora"), peer(pMini, "Studio", state: "invited-in", same: true)])))
    #expect(people.owl(count: 0)?.pairing == false)
  }

  /// Podmenu „Visible in the notch”: People, potem Maki w kolejności z Ustawień; znacznik = widać; klik przełącza;
  /// przy wyłączonym dodatku Other Macs Maki nieaktywne z jednym zdaniem; bez par pozycji nie ma (także w menu ikony).
  @Test func podmenuVisibleInTheNotch() {
    let macs = [NotchMenu.Mac(peerId: pMini, name: "Mac mini"), NotchMenu.Mac(peerId: pStudio, name: "Studio")]
    #expect(NotchMenu.make(people: false, macs: [], macsOn: true, visibility: NotchVisibility()) == nil)
    let v = NotchVisibility(hiddenMacs: [pStudio], peopleHidden: false)
    let m = NotchMenu.make(people: true, macs: macs, macsOn: true, visibility: v)!
    #expect(m.items.map(\.title) == ["People", "Mac mini", "Studio"])
    #expect(m.items.map(\.checked) == [true, true, false] && m.items.allSatisfy(\.enabled) && m.note == nil)
    let off = NotchMenu.make(people: true, macs: macs, macsOn: false, visibility: v)!
    #expect(off.items.map(\.enabled) == [true, false, false] && off.note == NotchVisibilityCopy.macsOff)
    #expect(NotchMenu.make(people: false, macs: macs, macsOn: false, visibility: v)?.items.count == 2)

    let box = Defaults()
    let store = NotchVisibilityStore(storage: box.d)
    store.toggle(m.items[0].target)
    store.toggle(m.items[2].target)
    #expect(store.value == NotchVisibility(hiddenMacs: [pStudio], peopleHidden: true))
    store.toggle(.people)
    #expect(!store.value.peopleHidden)

    // Własne Maki z listy par przy wyłączonym dodatku: aktywne pary, które nie są osobami.
    let own = NotchMenu.ownMacs(peers: peers([peer(pMini, "Mac mini", same: true), peer(pNora, "Nora"),
                                              peer(pStudio, "Studio", state: "paused", same: true)]), intents: [:])
    #expect(own == [NotchMenu.Mac(peerId: pMini, name: "Mac mini")])

    // Menu ikony: pozycja jest tylko przy parze.
    var i = StatusMenuInput()
    #expect(!StatusMenuLayout.entries(i).contains { if case .notch = $0 { return true }; return false })
    i.notch = m
    #expect(StatusMenuLayout.entries(i).contains(.notch(m)))
  }
  /// Ukryta sowa i zaproszenie od osoby przy wyłączonym przyjmowaniu pytań od ludzi: strona Ustawień go nie pokazuje
  /// w „Waiting for you”, więc nic nie czeka; po włączeniu przyjmowania zaproszenie stoi w „Waiting for you”, czeka
  /// (licznik w pasku menu), a ukryta sowa i tak nie wraca. Prawdziwe odczyty `RightPeopleDriver` (`GET status`,
  /// `GET peers`) przez atrapę usługi.
  @Test func wstrzymaneZaproszenieNiePrzywracaSowy() {
    let hidden = NotchVisibility(peopleHidden: true)
    let t = Transport()
    var now: Double = 0
    let d = RightPeopleDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { now })
    var st = status()
    st["acceptRequests"] = false
    t.replies["GET status"] = t.json(st)
    t.replies["GET peers"] = t.json(["ok": true, "peers": [peer(pNora, "Nora"), peer("peer_0000000000000014", "Sam", state: "invited-in")]])
    t.replies["GET outbox"] = t.json(["ok": true, "outbox": [[String: Any]]()])
    d.tick()
    #expect(t.calls.contains("GET status") && t.calls.contains("GET peers"))
    let off = d.model.owl(count: 0)!
    #expect(!off.pairing && !NotchVisibility.waiting(off) && hidden.owl(off) == nil, "wstrzymane zaproszenie: nic nie czeka")
    // Ta sama strona Ustawień: w „Waiting for you” nie ma karty osoby.
    func waitingPeople(_ accept: Bool) -> Int {
      let s = MultiplayerStatus(enabled: true, listening: true, gate: "listening", acceptRequests: accept)
      var i = MultiplayerPaneInput(vault: .empty, status: s, peers: d.model.peers ?? [], command: "", thisMac: "")
      i.intents = d.model.intents
      let split = MultiplayerPane.split(i)
      return MultiplayerSettingsClassic.lists(i, s, macs: split.macs, people: split.people).waiting.filter { $0.kind == .person }.count
    }
    #expect(waitingPeople(false) == 0)

    st["acceptRequests"] = true
    t.replies["GET status"] = t.json(st)
    now = RightPeople.restMs
    d.tick()
    let on = d.model.owl(count: 0)!
    #expect(waitingPeople(true) == 1 && on.pairing && NotchVisibility.waiting(on), "zaproszenie w Waiting for you: czeka")
    #expect(hidden.owl(on) == nil && NotchVisibility().owl(on) == on, "ukryta sowa nie wraca; bez ukrycia stoi")

    // Porównanie kodów z osobą (karta w „Waiting for you”) też czeka na człowieka.
    t.replies["GET peers"] = t.json(["ok": true, "peers": [peer(pNora, "Nora"), peer("peer_0000000000000014", "Sam", state: "unconfirmed")]])
    now = 2 * RightPeople.restMs
    d.tick()
    #expect(d.model.owl(count: 0)?.pairing == true)
    // Nic nie czeka: sowa znowu schodzi.
    t.replies["GET peers"] = t.json(["ok": true, "peers": [peer(pNora, "Nora")]])
    now = 3 * RightPeople.restMs
    d.tick()
    #expect(hidden.owl(d.model.owl(count: 0)) == nil)
  }

  /// Usunięta para czyści wpis ukrycia także przy wyłączonym dodatku Other Macs (`GET own` nie jest wtedy czytany):
  /// podmenu „Visible in the notch” czyści go odczytem wszystkich par (`GET peers` przez `RightPeopleDriver`). Para
  /// w innym stanie zostaje; brak odczytu niczego nie zmienia.
  @Test func usunietaParaCzysciPrzyWylaczonymDodatku() {
    let box = Defaults()
    let store = NotchVisibilityStore(storage: box.d)
    store.setMac(pStudio, hidden: true)
    let t = Transport()
    var now: Double = 0
    let d = RightPeopleDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { now })
    store.forget(peers: d.model.peers)
    #expect(store.value.hiddenMacs == [pStudio], "przed odczytem par nic nie znika")
    t.replies["GET peers"] = t.json(["ok": true, "peers": [peer(pMini, "Mini", same: true), peer(pStudio, "Studio", state: "paused", same: true)]])
    d.tick()
    store.forget(peers: d.model.peers)
    #expect(store.value.hiddenMacs == [pStudio], "para wstrzymana zostaje")
    t.replies["GET peers"] = t.json(["ok": true, "peers": [peer(pMini, "Mini", same: true)]])
    now = RightPeople.restMs
    d.tick()
    store.forget(peers: d.model.peers)
    #expect(store.value.hiddenMacs.isEmpty && NotchVisibilityStore(storage: box.d).value.hiddenMacs.isEmpty)
  }

  /// Podpięcie czyszczenia w podmenu (`NotchMenu.build`, woła je `StatusMenu.notchMenu()`): przy wyłączonym dodatku
  /// Other Macs budowa podmenu usuwa wpis pary, której już nie ma, i bierze Maki z listy par; przy włączonym zostawia
  /// wpisy (czyści je `GET own`) i bierze znaki pasa; bez Multiplayera nie ma podmenu ani czyszczenia.
  @Test func budowaPodmenuCzysciWpisyPrzyWylaczonymDodatku() {
    let box = Defaults()
    let store = NotchVisibilityStore(storage: box.d)
    store.setMac(pStudio, hidden: true)
    store.setMac(pMini, hidden: true)
    let list = peers([peer(pMini, "Mini", same: true)])
    #expect(NotchMenu.build(multiplayerOn: false, macsPlugin: false, bandMacs: [], peers: list, intents: [:], people: false,
                            store: store) == nil)
    #expect(store.value.hiddenMacs == [pMini, pStudio], "bez Multiplayera nic nie znika")
    let on = NotchMenu.build(multiplayerOn: true, macsPlugin: true, bandMacs: [NotchMenu.Mac(peerId: pMini, name: "Mini")],
                             peers: list, intents: [:], people: false, store: store)
    #expect(store.value.hiddenMacs == [pMini, pStudio], "przy włączonym dodatku wpisy czyści GET own")
    #expect(on?.items.map(\.enabled) == [true])
    let off = NotchMenu.build(multiplayerOn: true, macsPlugin: false, bandMacs: [], peers: list, intents: [:], people: false,
                              store: store)
    #expect(store.value.hiddenMacs == [pMini], "wpis usuniętej pary znika przy budowie podmenu")
    #expect(NotchVisibilityStore(storage: box.d).value.hiddenMacs == [pMini], "zapisane w ustawieniach")
    #expect(off?.items.map(\.title) == ["Mini"])
    #expect(off?.items.first?.checked == false && off?.note == NotchVisibilityCopy.macsOff)
  }
}
