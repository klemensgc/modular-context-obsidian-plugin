// Błąd: po wysłaniu wiadomości do osoby znikało okno Multiplayer i sowa.
//
// Enter w polu wątku People najpierw czyta pęk kluczy (`MultiplayerPanel.perform` → `controller.readByGesture()`),
// a w czasie odczytu `status.enabledOnThisMac` jest fałszywe (`wantEnabled && !reading`). Prawa powierzchnia brała to
// za wyłączony Multiplayer: zamykała pole (`closeAsk` → `panel.closed()` kasował odłożony gest), zdejmowała okno
// (placement z `multiplayer: false` → `orderOut`), a takt People w tym czasie czyścił model, więc People się zamykało
// i sowa gasła. Wiadomość nie wychodziła wcale.
//
// Poprawka: bramka widoczności `MultiplayerController.shownOnThisMac` (w aplikacji `OwnDraftStore.multiplayerShown()`)
// przeczekuje ponowny odczyt pęku przy włączonym Multiplayerze (`inboxHolds`) — pole, People, okno, sowa i karta pytania
// stoją na niej; takt People i pasa Maków dostaje `holding` i w tym czasie nic nie czyta ani nie czyści. Bramka akcji
// (`multiplayerOn()`) zostaje bez zmian: do wyniku odczytu nic nie wychodzi. Dodatkowo pojedynczy udany odczyt bez
// pary po odczycie z parą nie gasi sowy (sprawdza go od razu drugi odczyt).
//
// Atrapy (bez AppKit, bez prawdziwego pęku i bez usługi): prawdziwy `MultiplayerController` z kolejką sejfu oddającą
// wynik dopiero na `drain()` (w aplikacji `.background()`), prawdziwy `MultiplayerPanel`, `RightPeopleAskFlow`
// i `RightPeopleDriver`. Spięcie `RightSurfaceStore` (askChanged / closeAsk / peopleSync / openThread / layout) jest
// przepisane 1:1 z apps/macos/Sources/moduleONE/Widget/RightSurfacePanel.swift; zgodność tych linii z aplikacją pilnuje
// `RightSurfaceTests.appWiresRightSurfaceThroughCore`.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let t0: Double = 1_799_971_200_000
private let token = "mpv_" + String(repeating: "0", count: 36)
private let sentId = "mpo_000000000000000000000009"

private func status() -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": String(repeating: "A", count: 43), "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]]
}

private func peer(_ id: String, _ name: String, state: String = "active") -> [String: Any] {
  ["peerId": id, "login": "\(name.lowercased())@example.test", "displayName": name,
   "address": "https://\(name.lowercased()).example.ts.net:8443", "state": state, "keyId": String(repeating: "B", count: 43),
   "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(), "alwaysOpenQuestions": false,
   "createdAt": t0, "updatedAt": t0, "version": "1.1.0-beta.7+1", "role": "person", "sameLogin": false]
}

private func row(_ id: String) -> [String: Any] {
  ["id": id, "to": ["peerId": nora, "displayName": "Nora", "login": "nora@example.test"], "kind": "ask-person", "state": "queued",
   "label": "x", "ladder": [["label": "Sent", "at": t0]], "side": NSNull(), "stop": NSNull(), "delivery": NSNull(),
   "returnTo": NSNull(), "depth": 0, "createdAt": t0, "endedAt": NSNull(), "live": NSNull(),
   "quoteHead": "Hi", "answerHead": NSNull()]
}

private func preview(_ quote: String) -> [String: Any] {
  ["ok": true, "preview": ["previewToken": token, "exact": ["to": nora, "kind": "ask-person", "quote": quote, "attachment": NSNull()],
                           "masked": ["hits": 0, "strong": 0], "contentHash": String(repeating: "C", count: 43),
                           "confirm": NSNull()]]
}

private func thread(_ items: [[String: Any]]) -> [String: Any] {
  ["ok": true, "peerId": nora, "displayName": "Nora", "items": items, "more": false]
}

private func sentItem(_ quote: String) -> [String: Any] {
  ["id": sentId, "dir": "out", "kind": "ask-person", "quote": quote, "at": t0, "state": "queued",
   "ladder": [["label": "Sent", "at": t0]], "declineText": NSNull(), "remainingMs": NSNull(), "answer": NSNull()]
}

/// Kolejka sejfu jak w aplikacji (wynik później, na wątku kontrolera), ale deterministyczna: wynik dopiero na `drain()`.
private final class DeferredVault {
  var pending: [() -> Void] = []
  lazy var queue = MultiplayerVaultQueue { [unowned self] work, done in self.pending.append { done(work()) } }
  var busy: Bool { !pending.isEmpty }
  /// Jeden wynik (jedno okno pęku), bez kolejnych odczytów, które ten wynik uruchomi.
  func step() { if !pending.isEmpty { pending.removeFirst()() } }
  func drain() { while !pending.isEmpty { pending.removeFirst()() } }
}

/// `RightSurfaceStore` w części People, przepisany z RightSurfacePanel.swift, na prawdziwych typach MOCore.
private final class PeopleSurfaceRig {
  let h = MPHarness()
  let q = DeferredVault()
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  let memory = PamiecFlag()
  let anchor = RightSurfaceAnchor(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), bandBottom: 950, shellRight: 900,
                                  shellFloor: 200)

  lazy var c = MultiplayerController(vault: h.vault, sink: h.sink, flag: { true }, displayName: { "Studio Mac" },
                                     checkBundle: { $0(.allow) }, panelShipped: true, vaultQueue: q.queue)

  /// `OwnDraftStore.multiplayerOn()` przy fladze: bramka akcji.
  func on() -> Bool {
    let s = c.status
    return s.sectionVisible && s.enabledOnThisMac && !s.disablePending
  }
  /// `OwnDraftStore.multiplayerShown()` przy fladze: bramka widoczności.
  func shown() -> Bool { c.shownOnThisMac }

  lazy var panel = MultiplayerPanel(controller: c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"),
                                    thisMac: "laptop", memory: memory, later: { _, _ in },
                                    now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) }, zone: TimeZone(identifier: "UTC")!)
  lazy var flow = RightPeopleAskFlow(panel: panel)
  lazy var people = RightPeopleDriver(client: MultiplayerClient(transport: t), isOn: { [unowned self] in on() },
                                      holding: { [unowned self] in c.inboxHolds }, clock: { [unowned self] in clock })

  var peopleOpen = false
  var askOpen = false
  var askWasSending = false
  /// Sowa w pasie (`WidgetController.owlNow`: sowa People przy bramce widoczności).
  var owlSet: MacWingOwl?
  var owl: MacWingOwl? { shown() ? owlSet : nil }
  var windowVisible = false
  var orderOuts = 0
  var closeAskCalls = 0

  init() {
    t.ok("GET status", status())
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora")]])
    t.ok("GET inbox", ["ok": true, "inbox": []])
    t.ok("GET outbox", ["ok": true, "outbox": []])
    t.ok("GET outbox/sessions", ["ok": true, "sessions": []])
    t.ok("GET thread/\(nora)", thread([]))
    t.ok("POST outbox/send", ["ok": true, "task": row(sentId)])
  }

  /// Aplikacja po starcie: dziecko usługi, odczyt pęku (wynik), Multiplayer włączony i klucz u dziecka.
  func start() {
    h.sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
    q.drain()
    _ = c.enableFromPanel()
    q.drain()
    people.changed = { [unowned self] in peopleSync() }
  }

  // MARK: RightSurfaceStore (People)

  func peopleSync() {
    let m = people.model
    if peopleOpen, !shown() || (m.peers != nil && !m.hasPair && !people.reading) {
      closePeople()
      return
    }
    owlSet = m.owl(count: 0)
    layout()
  }

  func openPeople() {
    guard on() else { return }
    peopleOpen = true
    people.show()
    peopleSync()
  }

  func closePeople() {
    guard peopleOpen else { return }
    closeAsk()
    people.close()
    peopleOpen = false
    peopleSync()
  }

  func openAsk(_ peerId: String) {
    guard peopleOpen, on() else { return }
    if panel.onChange == nil { panel.onChange = { [unowned self] in askChanged() } }
    flow.disarm()
    panel.opened(refresh: false)
    askOpen = true
    flow.request(peerId)
    askChanged()
  }

  func openThread(_ peerId: String) {
    guard peopleOpen, on() else { return }
    if people.model.threadPeer != peerId { closeAsk() }
    people.openThread(peerId)
    openAsk(peerId)
  }

  func closeAsk() {
    guard askOpen else { return }
    closeAskCalls += 1
    flow.disarm()
    panel.closed()
    flow.forget()
    askOpen = false
    askWasSending = false
    layout()
  }

  func askChanged() {
    guard askOpen else { return }
    if !shown() { closeAsk(); return }
    flow.place()
    flow.changed()
    let a = panel.input.person
    let sending = a?.sending == true
    if askWasSending, !sending, let a, a.text.isEmpty, a.sentence == nil {
      askWasSending = false
      if people.model.threadPeer == nil {
        closeAsk()
        people.retry()
        return
      }
      people.retry()
    }
    askWasSending = sending
    layout()
  }

  /// `RightSurfaceController.layout()` dla `.people`: wysokość zawsze jest, o oknie rozstrzyga placement.
  func layout() {
    guard peopleOpen,
          RightSurfacePlacement.window(height: { _ in 200 }, multiplayer: shown(), anchor: anchor) != nil else {
      if windowVisible { orderOuts += 1 }
      windowVisible = false
      return
    }
    windowVisible = true
  }

  /// Takt pasa co sekundę.
  func tick() {
    clock += 1_000
    people.tick()
  }

  func type(_ s: String) { for ch in s { panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) } }
  var sends: [[String: Any]] { t.posts("outbox/send") }
  var previews: [[String: Any]] { t.posts("outbox/preview") }

  /// People otwarte, wątek z osobą stoi, tekst wpisany, podgląd i wysyłka czekają na atrapie.
  func ready(_ text: String = "Hi") {
    start()
    openPeople()
    openThread(nora)
    t.ok("POST outbox/preview", preview(text))
    type(text)
  }

  func standing() -> Bool { peopleOpen && windowVisible && orderOuts == 0 && owl != nil }
}

@Suite struct PeopleAskKeychainReadTests {
  /// Enter w polu wątku: okno People zostaje, sowa zostaje, pole zostaje przez cały odczyt pęku (także gdy okno pęku
  /// czeka na człowieka minutę), a po wyniku wiadomość wychodzi i stoi w wątku jako „w drodze”.
  @Test func enterWWatkuNieZamykaPeopleINieGasiSowy() {
    let r = PeopleSurfaceRig()
    r.ready()
    #expect(r.on() && r.shown(), "przed gestem Multiplayer włączony")
    #expect(r.standing(), "People i sowa stoją przy aktywnej parze z osobą")
    #expect(r.askOpen && r.panel.input.person?.peerId == nora, "pole wątku stoi")

    // Enter (`RightPeopleKeys.route` → `.ask` → `askFlow.ask()`).
    r.flow.ask()

    // Odczyt pęku po geście w toku (w aplikacji: kolejka w tle, systemowe okno pęku czeka).
    #expect(r.q.busy && r.c.awaitingKeychain && r.c.inboxHolds, "gest na ekranie osoby czyta pęk przed wysyłką")
    #expect(!r.on(), "bramka akcji gaśnie: do wyniku nic nie wychodzi")
    #expect(r.shown(), "bramka widoczności przeczekuje odczyt")
    #expect(r.closeAskCalls == 0 && r.askOpen && r.panel.input.person?.peerId == nora, "pole wątku zostaje")
    #expect(r.panel.heldGesture == .previewQuestion, "gest czeka w panelu na wynik odczytu")
    #expect(r.standing(), "okno People i sowa zostają")
    #expect(r.previews.isEmpty && r.sends.isEmpty, "w czasie odczytu nic nie wychodzi")

    // Minuta taktów pasa w czasie odczytu (okno pęku czeka na człowieka): nic nie czyta, nic nie czyści.
    let readsBefore = r.t.gets("peers") + r.t.gets("outbox") + r.t.gets("thread/\(nora)")
    for _ in 0..<60 { r.tick() }
    #expect(r.t.gets("peers") + r.t.gets("outbox") + r.t.gets("thread/\(nora)") == readsBefore, "takt w czasie odczytu nic nie czyta")
    #expect(r.standing() && r.people.model.threadPeer == nora, "People, wątek i sowa przetrwały takty")
    #expect(r.askOpen)

    // Wynik odczytu (i drugiego, przed samą wysyłką): Multiplayer nadal włączony, odłożony gest dokończony.
    r.t.ok("GET thread/\(nora)", thread([sentItem("Hi")]))
    r.q.drain()
    #expect(r.on() && r.shown())
    #expect(r.previews.count == 1 && r.sends.count == 1, "wiadomość wyszła dokładnie raz")
    #expect(r.sends.first?["previewToken"] as? String == token)

    // Po wysłaniu: People otwarte, sowa stoi, wątek z tą osobą, pole puste, wątek czyta się od razu.
    #expect(r.standing())
    #expect(r.askOpen && r.panel.input.person?.peerId == nora && r.panel.input.person?.text == "")
    #expect(r.panel.input.person?.sentence == nil)
    #expect(r.people.model.threadPeer == nora)
    let view = r.people.model.threadView(now: r.clock, zone: TimeZone(identifier: "UTC")!)
    let bubbles = (view?.rows ?? []).compactMap { row -> String? in
      if case let .bubble(mine: true, text: t) = row.kind { return t }
      return nil
    }
    #expect(bubbles == ["Hi"], "wysłana wiadomość stoi w wątku po mojej stronie od razu (odczyt wątku po wysyłce)")
  }

  /// Natychmiastowy wynik odczytu (jedno przejście pętli głównej): pole i okno zostają, wiadomość wychodzi.
  @Test func krotkiOdczytPekuNieZamykaPolaIWysyla() {
    let r = PeopleSurfaceRig()
    r.ready()
    r.flow.ask()
    r.q.drain()
    #expect(r.askOpen && r.windowVisible && r.orderOuts == 0 && r.closeAskCalls == 0)
    #expect(r.previews.count == 1 && r.sends.count == 1, "Enter wysłał")
    #expect(r.standing())
  }

  /// Dwa Entery w czasie jednego odczytu (człowiek nie widzi reakcji): jedna wysyłka, nie dwie.
  @Test func drugiEnterWCzasieOdczytuNieWysylaDwaRazy() {
    let r = PeopleSurfaceRig()
    r.ready()
    r.flow.ask()
    r.tick()
    r.flow.ask()
    #expect(r.askOpen && r.standing())
    r.q.drain()
    #expect(r.previews.count == 1 && r.sends.count == 1)
  }

  /// Odczyt pęku mówi „wyłączony” (Multiplayer wyłączony poza tym oknem): wtedy i dopiero wtedy pole się zamyka,
  /// People znika, sowa gaśnie, nic nie wychodzi.
  @Test func wynikWylaczonyZamykaPoleIGasiSowe() {
    let r = PeopleSurfaceRig()
    r.ready()
    r.flow.ask()
    #expect(r.shown() && r.askOpen)
    // Wyłączenie zapisane w pęku poza tym gestem (np. Ustawienia na innym ekranie); wynik odczytu je przynosi.
    _ = r.h.vault.disable()
    r.q.drain()
    #expect(!r.on() && !r.shown())
    #expect(r.panel.input.person == nil && r.panel.heldGesture == nil, "ekran osoby zdjęty, gest przepadł")
    r.tick()
    #expect(!r.askOpen && !r.peopleOpen && r.owl == nil && !r.windowVisible, "pole i People zamknięte, sowy nie ma")
    #expect(r.previews.isEmpty && r.sends.isEmpty, "nic nie wyszło")
  }

  /// Wyłączenie gestem w czasie odczytu gasi bramkę widoczności od razu (nie przeczekuje).
  @Test func wylaczenieGestemWCzasieOdczytuGasiOdRazu() {
    let r = PeopleSurfaceRig()
    r.ready()
    r.flow.ask()
    #expect(r.shown())
    _ = r.c.disableFromPanel()
    #expect(!r.shown() && !r.c.inboxHolds)
    r.tick()
    #expect(!r.peopleOpen && r.owl == nil)
    r.q.drain()
    #expect(r.sends.isEmpty)
  }

  /// Odmowa wysyłki: zdanie stoi w polu wątku, okno, People i sowa zostają, tekst nie przepada.
  @Test func bladWysylkiWidocznyWPoluNieZamykaOkna() {
    let r = PeopleSurfaceRig()
    r.t.refuse("POST outbox/send", 409, "not-paired")
    r.ready("Hello")
    r.flow.ask()
    r.q.drain()
    #expect(r.previews.count == 1 && r.sends.count == 1)
    #expect(r.askOpen && r.panel.input.person?.sentence != nil, "zdanie o odmowie w polu")
    #expect(r.panel.input.person?.text == "Hello", "tekst zostaje do ponowienia")
    #expect(r.standing() && r.closeAskCalls == 0)
    r.tick()
    #expect(r.standing() && r.askOpen)
  }

  /// Brak odpowiedzi usługi przy podglądzie: zdanie w polu, okno zostaje.
  @Test func uslugaNieOdpowiadaPrzyPodgladzieOknoZostaje() {
    let r = PeopleSurfaceRig()
    r.ready()
    r.t.refuse("POST outbox/preview", 503, "unreachable")
    r.flow.ask()
    r.q.drain()
    #expect(r.sends.isEmpty)
    #expect(r.askOpen && r.panel.input.person?.sentence != nil)
    #expect(r.standing())
  }

  /// Błędny odczyt par (usługa nie odpowiada) zostawia poprzednią listę: sowa i People stoją.
  @Test func bladOdczytuParNieGasiSowy() {
    let r = PeopleSurfaceRig()
    r.ready()
    r.t.refuse("GET peers", 503, "unreachable")
    for _ in 0..<30 { r.tick() }
    #expect(r.standing() && r.askOpen)
    #expect(r.people.model.unreachable)
  }

  /// Pojedynczy pusty odczyt par po odczycie z parą nie gasi sowy ani People; od razu idzie drugi odczyt, i dopiero
  /// drugi pusty z rzędu (pewny brak pary) zamyka People i gasi sowę.
  @Test func pustyOdczytParRazNieGasiDwaRazyGasi() {
    let r = PeopleSurfaceRig()
    r.ready()
    // Do następnego odczytu (10 s rytmu otwartej powierzchni).
    r.t.ok("GET peers", ["ok": true, "peers": []])
    let before = r.t.gets("peers")
    var guardTicks = 0
    while r.t.gets("peers") == before, guardTicks < 30 { r.tick(); guardTicks += 1 }
    #expect(r.t.gets("peers") == before + 1)
    #expect(r.standing() && r.askOpen, "jeden pusty odczyt: sowa i People zostają")
    // Chwilowy: następny odczyt (od razu, nie po 10 s) znów ma parę.
    r.t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora")]])
    r.tick()
    #expect(r.t.gets("peers") == before + 2, "drugi odczyt od razu w następnym takcie")
    #expect(r.standing() && r.askOpen)

    // Pewny brak pary: dwa puste odczyty z rzędu.
    r.t.ok("GET peers", ["ok": true, "peers": []])
    let b2 = r.t.gets("peers")
    guardTicks = 0
    while r.t.gets("peers") == b2, guardTicks < 30 { r.tick(); guardTicks += 1 }
    #expect(r.standing(), "pierwszy pusty: zostaje")
    r.tick()
    #expect(r.t.gets("peers") == b2 + 2)
    #expect(!r.peopleOpen && r.owl == nil, "drugi pusty z rzędu: People zamknięte, sowy nie ma")
  }

  /// Model: brak pary od początku nie czeka na potwierdzenie (sowy nie było), a para wstrzymana po aktywnej gasi sowę
  /// dopiero przy drugim odczycie.
  @Test func modelPotwierdzaBrakParyDrugimOdczytem() {
    let decode = { (o: [[String: Any]]) in
      try! MultiplayerDecode.peers(try! JSONSerialization.data(withJSONObject: ["ok": true, "peers": o]))
    }
    var m = RightPeople()
    m.peers(.success([]))
    #expect(m.owl(count: 0) == nil && m.peers?.isEmpty == true)
    m.peers(.success(decode([peer(nora, "Nora")])))
    #expect(m.owl(count: 0) != nil)
    _ = m.tick(now: t0)
    // Etap 3: wyciszona para zostaje w kolumnie (sowa stoi); brak pary gasi sowę dopiero przy drugim odczycie.
    m.peers(.success(decode([peer(nora, "Nora", state: "paused")])))
    #expect(m.owl(count: 0) != nil, "wyciszona osoba zostaje")
    _ = m.tick(now: t0 + 1)
    m.peers(.success([]))
    #expect(m.owl(count: 0) != nil, "pierwszy odczyt bez pary: sowa zostaje")
    #expect(m.tick(now: t0 + 2) == [.readPeers, .readOutbox, .readInbox], "drugi odczyt od razu")
    m.peers(.success([]))
    #expect(m.owl(count: 0) == nil, "drugi z rzędu: sowy nie ma")
    m.peers(.success(decode([peer(nora, "Nora")])))
    #expect(m.owl(count: 0) != nil)
    m.clear()
    #expect(m.owl(count: 0) == nil, "wyłączony Multiplayer gasi od razu")
  }
}
