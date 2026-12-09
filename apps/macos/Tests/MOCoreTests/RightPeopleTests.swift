// Powierzchnia People na atrapach: sowa w prawym skrzydle (tylko przy włączonym Multiplayerze i aktywnej parze
// z osobą), rytm odczytów (10 s tylko przy otwartej powierzchni), „In flight”, kropka przy nieotwartej odpowiedzi,
// karta odpowiedzi, klawisze okna i gest wysyłki pola wątku na prawdziwym `MultiplayerPanel` (podgląd, token, maska,
// zwykła wiadomość `ask-person`) przy atrapie usługi. Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let mine = "peer_0000000000000003"
private let t0: Double = 1_799_971_200_000
private let token = "mpv_" + String(repeating: "0", count: 36)
private let confirmA = String(repeating: "K", count: 43)

private func status() -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": String(repeating: "A", count: 43), "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]]
}

private func peer(_ id: String, _ name: String, state: String = "active", same: Bool = false) -> [String: Any] {
  ["peerId": id, "login": same ? "owner@example.test" : "\(name.lowercased())@example.test", "displayName": name,
   "address": "https://\(name.lowercased()).example.ts.net:8443", "state": state, "keyId": String(repeating: "B", count: 43),
   "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(), "alwaysOpenQuestions": false,
   "createdAt": t0, "updatedAt": t0, "version": "1.1.0-beta.1+1", "role": same ? "own" : "person", "sameLogin": same]
}

private func row(_ id: String, _ state: String, to: String = nora, name: String = "Nora", quote: String = "Did the client sign the Pro plan?",
                 kind: String = "ask-agent", created: Double = t0, ended: Double? = nil) -> [String: Any] {
  ["id": id, "to": ["peerId": to, "displayName": name, "login": "\(name.lowercased())@example.test"], "kind": kind, "state": state,
   "label": "x", "ladder": [["label": "Sent", "at": created]], "side": NSNull(), "stop": NSNull(), "delivery": NSNull(),
   "returnTo": NSNull(), "depth": 0, "createdAt": created, "endedAt": ended.map { $0 as Any } ?? NSNull(), "live": NSNull(),
   "quoteHead": quote, "answerHead": NSNull()]
}

private func preview(_ quote: String, hits: Int = 0) -> [String: Any] {
  ["ok": true, "preview": ["previewToken": token, "exact": ["to": nora, "kind": "ask-person", "quote": quote, "attachment": NSNull()],
                           "masked": ["hits": hits, "strong": 0], "contentHash": String(repeating: "C", count: 43),
                           "confirm": hits > 0 ? confirmA as Any : NSNull() as Any]]
}

/// Sterownik People na atrapie usługi z zegarem testu.
private final class PeopleHarness {
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  var on = true
  lazy var d = RightPeopleDriver(client: MultiplayerClient(transport: t), isOn: { [unowned self] in on }, clock: { [unowned self] in clock })

  init(peers: [[String: Any]] = [peer(nora, "Nora"), peer(sam, "Sam")], outbox: [[String: Any]] = []) {
    t.ok("GET peers", ["ok": true, "peers": peers])
    t.ok("GET outbox", ["ok": true, "outbox": outbox])
  }

  var reads: Int { t.gets("peers") + t.gets("outbox") }
  func at(_ ms: Double) { clock = t0 + ms; d.tick() }
}

/// Gest „Ask” na prawdziwym panelu (kontroler, sejf i usługa na atrapach).
private final class AskFlowHarness {
  let h = MPHarness()
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  let memory = PamiecFlag()
  lazy var panel = MultiplayerPanel(controller: h.c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"),
                                    thisMac: "laptop", memory: memory, later: { _, _ in },
                                    now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) }, zone: TimeZone(identifier: "UTC")!)
  lazy var flow: RightPeopleAskFlow = {
    let f = RightPeopleAskFlow(panel: panel)
    panel.onChange = { [weak f] in f?.changed() }
    return f
  }()

  init() {
    t.ok("GET status", status())
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora")]])
    t.ok("GET inbox", ["ok": true, "inbox": []])
    t.ok("GET outbox", ["ok": true, "outbox": []])
    t.ok("GET outbox/sessions", ["ok": true, "sessions": []])
    t.ok("POST outbox/send", ["ok": true, "task": row("mpo_000000000000000000000009", "queued")])
  }

  func open() {
    _ = flow
    h.hello()
    panel.opened(refresh: false)
    panel.perform(.turnOn)
    #expect(panel.openAsk(nora))
  }

  func type(_ s: String) { for ch in s { panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) } }
  var sends: [[String: Any]] { t.posts("outbox/send") }
  var previews: [[String: Any]] { t.posts("outbox/preview") }
}

@Suite struct RightPeopleTests {
  // MARK: sowa w pasie

  /// Bez pary i przy wyłączonym Multiplayerze prawy koniec skrzydła jest pusty; z aktywną parą z osobą stoi tam sowa,
  /// a ze znakiem Twojego Maca sowa stoi za nim w tej samej grupie, raz.
  @Test func sowaTylkoPrzyAktywnejParze() {
    let base = WidgetViewState.empty
    let none = base.withPeers([], person: nil, owl: nil, budget: 400)
    #expect(none.right == base.right && none.rightWing == base.rightWing)
    let owl = MacWingOwl(dot: true, count: 2)
    let alone = base.withPeers([], person: nil, owl: owl, budget: 400)
    guard case let .macs(w0)? = alone.right.last else { Issue.record("brak komórki sowy"); return }
    #expect(w0.cells == [.owl(owl)], "bez Maków po prawej sama sowa")
    let mac = MacSignCell(peerId: "p1", label: "1", name: "Studio")
    let with = base.withPeers([mac], person: nil, owl: owl, budget: 400)
    #expect(with.right.count == base.right.count + 1)
    guard case let .macs(w)? = with.right.last else { Issue.record("brak komórki sowy"); return }
    #expect(w.cells == [.mac(mac), .owl(owl)], "znak Maca, za nim sowa; bez głowy osoby")

    var m = RightPeople()
    #expect(m.owl(count: 0) == nil, "przed odczytem par sowy nie ma")
    m.peers(.success([]))
    #expect(m.owl(count: 0) == nil)
    let decode = { (o: [[String: Any]]) in
      try! MultiplayerDecode.peers(try! JSONSerialization.data(withJSONObject: ["ok": true, "peers": o]))
    }
    m.peers(.success(decode([peer(mine, "Studio", same: true), peer(sam, "Sam", state: "paused"),
                             peer(nora, "Nora", state: "invited-out")])))
    #expect(m.owl(count: 0) == nil, "własny Mac, para wstrzymana i zaproszenie to nie aktywna para z osobą")
    m.peers(.success(decode([peer(nora, "Nora")])))
    #expect(m.owl(count: 3) == MacWingOwl(dot: false, count: 3))
  }

  /// Zgoda zapraszającego przy drodze linkiem: karta „<imię> opened your invite” tylko dla zaproszenia, które przyszło
  /// linkiem z tego Maca (osoba albo własny Mac), z „Connect”; zwykła prośba o parę (kod) jej nie daje.
  @Test func kartaOtwartegoLinku() {
    let decode = { (o: [[String: Any]]) in
      try! MultiplayerDecode.peers(try! JSONSerialization.data(withJSONObject: ["ok": true, "peers": o]))
    }
    var m = RightPeople()
    #expect(m.linkInvite == nil)
    m.peers(.success(decode([peer(nora, "Nora", state: "invited-in"), peer(sam, "Sam")])))
    #expect(m.linkInvite == nil, "prośba bez linku zostaje porównaniem kodu")
    var viaLink = peer(mine, "Studio", state: "invited-in", same: true)
    viaLink["viaLink"] = true
    m.peers(.success(decode([peer(nora, "Nora", state: "invited-in"), viaLink])))
    let card = m.linkInvite
    #expect(card?.peerId == mine && card?.title == "Studio opened your invite" && card?.login == "owner@example.test")
    #expect(RightPeopleLinkInvite.connect == "Connect")
  }

  /// Pierwsze parowanie: pary jeszcze nie ma, a karta zgody czeka (link od osoby, link własnego Maca, prośba kodem):
  /// sowa staje w pasie jako znak, z `pairing` (wraca także ukryta), i powierzchnia ma powód stać. Zaproszenie od
  /// osoby przy wyłączonym przyjmowaniu (strona go nie pokazuje) znaku nie daje. Pada, gdy sowa wymaga aktywnej pary.
  @Test func pierwszeParowanieDajeZnakWPasie() {
    let decode = { (o: [[String: Any]]) in
      try! MultiplayerDecode.peers(try! JSONSerialization.data(withJSONObject: ["ok": true, "peers": o]))
    }
    var link = peer(nora, "Nora", state: "invited-in")
    link["viaLink"] = true
    var own = peer(mine, "Studio", state: "invited-in", same: true)
    own["viaLink"] = true
    for (list, kind) in [([link], "link"), ([own], "own"), ([peer(sam, "Sam", state: "invited-in")], "code")] {
      var m = RightPeople()
      m.peers(.success(decode(list)))
      #expect(m.people.isEmpty, "\(kind)")
      let owl = m.owl(count: 0)
      #expect(owl != nil && owl?.pairing == true, "\(kind): bez znaku w pasie człowiek nie wie o karcie")
      #expect(m.hasPair && m.consentWaiting, "\(kind)")
      switch kind {
      case "link": #expect(m.linkInvite?.ownMac == false && m.linkInvite?.detail == "nora@example.test · from your invite link")
      case "own": #expect(m.linkInvite?.ownMac == true && m.linkInvite?.title == "Studio opened your invite")
      default:
        #expect(m.linkInvite == nil && m.codeConsent?.title == "Sam asks to pair")
        #expect(RightPeopleCodeConsent.button == "Open Settings")
      }
    }
    // Przyjmowanie wyłączone: zaproszenie od osoby wstrzymane, bez karty i bez znaku.
    var held = RightPeople()
    held.status(.success(try! MultiplayerDecode.status(try! JSONSerialization.data(withJSONObject: {
      var st = status(); st["acceptRequests"] = false; return st
    }()))))
    held.peers(.success(decode([link])))
    #expect(held.linkInvite == nil && held.owl(count: 0) == nil)
  }

  /// Zgoda zapraszającego pod wcięciem, prawdziwą trasą usługi: bez kliknięcia żaden POST (same odczyty), „Connect”
  /// to `peers/accept` z kluczem, który pokazała karta, i od razu nowy odczyt par; karta z innym kluczem niż stojąca nic
  /// nie wysyła; „Decline” to `peers/decline`. Pada, gdy zgoda idzie bez kliknięcia albo z innym kluczem.
  @Test func zgodaPodWcieciemJednymKliknieciem() {
    var link = peer(nora, "Nora", state: "invited-in")
    link["viaLink"] = true
    let h = PeopleHarness(peers: [link])
    h.t.ok("POST peers/accept", ["ok": true, "peer": ["peerId": nora, "state": "active"], "delivered": true])
    h.d.show()
    h.at(0); h.at(60_000); h.at(120_000)
    #expect(h.t.calls.allSatisfy { $0.method == "GET" }, "bez kliknięcia nic nie wychodzi")
    guard let card = h.d.model.linkInvite else { Issue.record("brak karty"); return }
    // Karta sprzed zmiany klucza: nic.
    var stale = card
    stale.keyId = String(repeating: "Z", count: 43)
    h.d.connect(stale)
    #expect(h.t.posts("peers/accept").isEmpty)
    let before = h.t.gets("peers")
    h.d.connect(card)
    #expect(h.t.posts("peers/accept").count == 1)
    #expect(h.t.posts("peers/accept").first?["keyId"] as? String == card.keyId)
    #expect(h.t.posts("peers/accept").first?["peerId"] as? String == nora)
    #expect(h.t.gets("peers") == before + 1, "po Connect pary czytają się od razu")
    #expect(h.d.model.consentBusy == nil && h.d.model.connected == "Nora")
    // „Decline”.
    let d = PeopleHarness(peers: [link])
    d.t.ok("POST peers/decline", ["ok": true])
    d.at(0)
    if let c = d.d.model.linkInvite { d.d.decline(c) }
    #expect(d.t.posts("peers/decline").count == 1 && d.t.posts("peers/accept").isEmpty)
    // Odmowa usługi: karta zostaje ze zdaniem.
    let f = PeopleHarness(peers: [link])
    f.t.refuse("POST peers/accept", 503, "not-saved")
    f.at(0)
    if let c = f.d.model.linkInvite { f.d.connect(c) }
    #expect(f.d.model.consentFailed == RightPeopleLinkInvite.failed && f.d.model.connected == nil)
  }

  /// Multiplayer wyłączony: nic nie jest czytane, sowy nie ma; włączony bez pary: sowy nie ma.
  @Test func wylaczonyNicNieCzyta() {
    let a = PeopleHarness()
    a.on = false
    a.at(0); a.at(60_000); a.d.show(); a.at(120_000)
    #expect(a.reads == 0)
    #expect(a.d.model.owl(count: 0) == nil && !a.d.model.open)
    let b = PeopleHarness(peers: [])
    b.at(0)
    #expect(b.d.model.owl(count: 0) == nil)
  }

  /// Odświeżanie co 10 s wyłącznie przy otwartej powierzchni; zamknięta czyta tylko w rytmie pasa (30 s), a po
  /// zamknięciu rytm 10 s staje.
  @Test func rytmOdczytow() {
    let a = PeopleHarness()
    a.at(0)
    #expect(a.reads == 2)
    for s in stride(from: 1_000.0, to: 30_000, by: 1_000) { a.at(s) }
    #expect(a.reads == 2, "zamknięta powierzchnia: nic co 10 s")
    a.at(30_000)
    #expect(a.reads == 4)
    a.d.show()
    #expect(a.reads == 6, "otwarcie czyta od razu")
    a.at(31_000); a.at(39_000)
    #expect(a.reads == 6)
    a.at(40_000)
    #expect(a.reads == 8, "otwarta powierzchnia: co 10 s")
    a.d.close()
    a.at(50_000); a.at(60_000)
    #expect(a.reads == 8, "po zamknięciu znowu 30 s")
    a.at(70_000)
    #expect(a.reads == 10)
  }

  // MARK: In flight i karta odpowiedzi

  @Test func inFlightIKropka() {
    let a = PeopleHarness(outbox: [row("mpo_1", "answered", created: t0 - 600_000, ended: t0 - 60_000),
                                   row("mpo_2", "delivered", to: sam, name: "Sam", quote: "Staging access\nmore", created: t0 - 240_000),
                                   row("mpo_3", "queued", kind: "own-prompt")])
    a.at(0)
    let rows = a.d.model.flight(now: t0)
    #expect(rows.map(\.id) == ["mpo_2", "mpo_1"], "najnowsze najpierw, bez promptów do własnych Maków")
    #expect(rows[0].state == .waiting && rows[0].name == "Sam" && rows[0].topic == "Staging access" && rows[0].time == "4m")
    #expect(rows[1].state == .answered && rows[1].time == "1m")
    #expect(!a.d.model.unread, "odpowiedź sprzed pierwszego odczytu nie zapala kropki")
    // Nowa odpowiedź po starcie zapala kropkę; „Done” na jej karcie ją gasi.
    a.t.ok("GET outbox", ["ok": true, "outbox": [row("mpo_1", "answered", ended: t0 - 60_000),
                                                 row("mpo_2", "answered", to: sam, name: "Sam", created: t0 - 240_000, ended: t0)]])
    a.at(30_000)
    #expect(a.d.model.unread && a.d.model.owl(count: 0)?.dot == true)
    a.t.ok("GET outbox/mpo_2", ["ok": true, "task": ["id": "mpo_2", "quote": "Staging access",
                                                    "answer": ["text": "Yes.\u{1B}[31m Granted\u{202E} today", "truncated": false, "masked": 0]]])
    a.d.openAnswer("mpo_2")
    let card = a.d.model.answer(now: t0 + 30_000)
    #expect(card?.name == "Sam" && card?.question == "Staging access")
    #expect(card?.answer == "Yes. Granted today", "odpowiedź bez sekwencji sterujących i zmiany kierunku pisma")
    a.d.done()
    #expect(!a.d.model.unread && a.d.model.answer(now: t0) == nil)
    // Karta otwiera się tylko dla wiersza z odpowiedzią.
    var copy = a.d.model
    let opened = copy.openAnswer("mpo_404")
    #expect(!opened)
  }

  /// Długa odpowiedź przychodzi w całości (bez cięcia w środku); widok decyduje o „Show more”.
  @Test func dlugaOdpowiedzWCalosci() {
    let long = (1...60).map { "Line \($0) of the signed contract summary." }.joined(separator: " ")
    let a = PeopleHarness(outbox: [])
    a.at(0)
    a.t.ok("GET outbox", ["ok": true, "outbox": [row("mpo_9", "answered", ended: t0)]])
    a.at(30_000)
    a.t.ok("GET outbox/mpo_9", ["ok": true, "task": ["id": "mpo_9", "quote": "q", "answer": ["text": long, "truncated": false]]])
    a.d.openAnswer("mpo_9")
    #expect(a.d.model.answer(now: t0)?.answer == long)
  }

  @Test func stanyBrzegowe() {
    var m = RightPeople()
    #expect(m.edge(tailscale: false) == .noTailscale)
    m.peers(.failure(.unreachable))
    #expect(m.edge(tailscale: true) == .unreachable && !RightPeopleEdge.unreachable.button.isEmpty)
    #expect(m.edge(tailscale: true).sentence.hasSuffix("."))
  }

  // MARK: jedna rzecz po prawej

  @Test func jednaRzeczNaraz() {
    #expect(RightShown.pick(people: true, other: .question) == .people)
    #expect(RightShown.pick(people: false, other: .list) == .other(.list))
    #expect(RightShown.people.content == .none)
  }

  // MARK: klawisze

  @Test func klawiszeOkna() {
    func r(_ k: UInt16, cmd: Bool = false, shift: Bool = false, opt: Bool = false, rep: Bool = false, field: Bool = true) -> RightPeopleKeys {
      RightPeopleKeys.route(keyCode: k, field: field, command: cmd, shift: shift, option: opt, control: false, isRepeat: rep)
    }
    #expect(r(36) == .ask && r(76) == .ask && r(36, cmd: true) == .ask)
    #expect(r(36, rep: true) == .swallow, "powtórzenie Entera nic nie wysyła")
    #expect(r(36, opt: true) == .swallow)
    #expect(r(36, shift: true) == .field, "⇧↵ = nowy wiersz")
    #expect(r(36, field: false) == .pass, "bez pola Enter nic nie robi")
    #expect(r(53) == .cancel && r(53, field: false) == .close)
    #expect(r(48) == .swallow, "⇥ nie zmienia rodzaju prośby ani sesji powrotu")
    #expect(r(0) == .field && r(0, field: false) == .pass)
  }

  /// Karta zgody zapraszającego stoi (pole pytania zamknięte): Enter, Enter z klawiatury numerycznej i spacja, także
  /// powtórzone i z modyfikatorami, przechodzą dalej (`.pass`) i niczego nie zatwierdzają: żadnego `peers/accept`.
  @Test func enterISpacjaPrzyKarcieZgodyNicNieZatwierdzaja() {
    var link = peer(nora, "Nora", state: "invited-in")
    link["viaLink"] = true
    let h = PeopleHarness(peers: [link])
    h.t.ok("POST peers/accept", ["ok": true, "peer": ["peerId": nora, "state": "active"], "delivered": true])
    h.d.show()
    h.at(0)
    #expect(h.d.model.linkInvite != nil && h.d.model.consentWaiting, "karta zgody stoi")
    for k: UInt16 in [36, 76, 49] {
      for (cmd, rep) in [(false, false), (true, false), (false, true)] {
        let r = RightPeopleKeys.route(keyCode: k, field: false, command: cmd, shift: false, option: false, control: false, isRepeat: rep)
        #expect(r == .pass, "\(k) cmd=\(cmd) rep=\(rep): \(r)")
      }
    }
    #expect(h.t.posts("peers/accept").isEmpty && h.t.posts("peers/decline").isEmpty, "klawisz niczego nie zatwierdza")
  }

  // MARK: pytanie do osoby

  /// Gest wysyłki pola wątku: podgląd i wysyłka dokładnie tego tekstu tokenem podglądu jako zwykła wiadomość
  /// (`ask-person`, bez `returnTo`); wyboru „do osoby czy do agenta” w People nie ma. Pisanie niczego nie wysyła. Pada,
  /// gdy pole People znowu wysyła prośbę do agenta.
  @Test func askWysylaTylkoPoGescie() {
    let a = AskFlowHarness()
    a.open()
    a.t.ok("POST outbox/preview", preview("Did the client sign the Pro plan?"))
    a.type("Did the client sign the Pro plan?")
    #expect(a.previews.isEmpty && a.sends.isEmpty, "pisanie nic nie wysyła")
    let ask = RightPeopleAsk.make(a.panel.askModel(notch: 320)!, peerId: nora, name: "Nora")
    #expect(ask?.canAsk == true && ask?.text == "Did the client sign the Pro plan?" && ask?.placeholder == "Message Nora…")
    a.flow.ask()
    #expect(a.previews.count == 1 && a.sends.count == 1)
    #expect(a.previews[0]["kind"] as? String == "ask-person" && a.previews[0]["returnTo"] == nil)
    #expect(a.panel.input.person?.kind == .person)
    #expect(a.sends[0]["previewToken"] as? String == token && a.sends[0]["confirm"] == nil)
    #expect(!a.flow.armed)
  }

  /// Bez gestu „Ask” podgląd nie kończy się wysyłką (strażnik pada, gdy wysyłka rusza sama).
  @Test func bezGestuNicNieWychodzi() {
    let a = AskFlowHarness()
    a.open()
    a.t.ok("POST outbox/preview", preview("Is staging up?"))
    a.type("Is staging up?")
    a.panel.perform(.previewQuestion)
    a.flow.changed()
    #expect(a.previews.count == 1)
    #expect(a.sends.isEmpty, "podgląd bez gestu nie wysyła")
    // Gest, który przepadł (Cancel), też nic nie wysyła, gdy podgląd przyjdzie później.
    let b = AskFlowHarness()
    b.open()
    b.t.ok("POST outbox/preview", preview("Is staging up?"))
    b.t.held = ["POST outbox/preview"]
    b.type("Is staging up?")
    b.flow.ask()
    b.flow.disarm()
    b.t.release()
    #expect(b.previews.count == 1 && b.sends.isEmpty)
  }

  /// Maska: „Ask” pokazuje, co wyjdzie, i nie wysyła; „Send as shown” dopiero po przerwie, z drugą zgodą.
  @Test func maskaCzekaNaOsobnyGest() {
    let a = AskFlowHarness()
    a.open()
    a.t.ok("POST outbox/preview", preview("token [redacted:key]", hits: 1))
    a.type("token " + "sk-" + "live-0000")
    a.flow.ask()
    #expect(a.previews.count == 1 && a.sends.isEmpty)
    let shown = RightPeopleAsk.make(a.panel.askModel(notch: 320)!, peerId: nora, name: "Nora")
    #expect(shown?.canSendAsShown == true && shown?.masked != nil)
    a.flow.sendAsShown()
    #expect(a.sends.isEmpty, "przed przerwą od pokazania maski nic nie wychodzi")
    a.clock += MultiplayerQuestionPane.reconfirmPauseMs
    a.panel.tick()
    a.flow.sendAsShown()
    #expect(a.sends.count == 1 && a.sends[0]["confirm"] as? String == confirmA)
  }

  /// Klawisze pisania przed staniem pola nie docierają do sekcji Multiplayera (połknięte, żadnego wywołania usługi).
  @Test func klawiszBezPolaPolkniety() {
    let a = AskFlowHarness()
    _ = a.flow
    a.h.hello()
    a.panel.opened(refresh: false)
    a.panel.perform(.turnOn)
    // Fokus sekcji na polu adresu osoby: tam „x” miałoby skutek (pisanie do pola zaproszenia), gdyby klawisz doszedł.
    a.panel.focus(.personField)
    let before = a.t.calls.count
    #expect(a.flow.key(MPKeyEvent.from(key: "\u{7F}", characters: "\u{7F}", command: true)))
    #expect(a.flow.key(MPKeyEvent.from(key: "x", characters: "x")))
    #expect(a.t.calls.count == before && a.panel.input.person == nil)
    #expect(a.panel.input.personField.isEmpty, "klawisz pisania nie dotarł do sekcji Multiplayera")
  }

  /// Droga kliku w aplikacji: strzałka wysyłki w polu wątku woła `actions.ask`, a ta wyłącznie `RightPeopleAskFlow.ask()`;
  /// klik w osobę otwiera wątek, „Give to my agent” i wybór sesji idą do sterownika People; widok People nie zna panelu
  /// ani tras usługi. Sowa idzie drogą kliku głowy osoby do `showPeople`.
  @Test func drogaKlikuWAplikacji() throws {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    func flat(_ path: String) throws -> String {
      try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
        .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }
    let view = try flat("Widget/RightSurfacePeopleView.swift")
    #expect(view.contains("Button { actions.ask() } label: {"))
    #expect(view.contains("Button(\"Send as shown\") { actions.sendAsShown() }"))
    #expect(view.contains("Button(p.name) { actions.person(p.peerId) }"))
    #expect(view.contains("Button(RightThread.give) { actions.give(id) }") && view.contains("Button(RightThread.copy) { actions.copy(answer) }"))
    #expect(view.contains("Button { actions.giveTo(s.sid) } label: {") && view.contains("Button(button) { actions.reply(id) }"))
    for forbidden in ["MultiplayerPanel", "MultiplayerClient", "perform(", "outbox", ".monospaced", "4f8cff"] {
      #expect(!view.contains(forbidden), "widok People: \(forbidden)")
    }
    let panel = try flat("Widget/RightSurfacePanel.swift")
    #expect(panel.contains("ask: { s.askFlow?.ask() }, sendAsShown: { s.askFlow?.sendAsShown() },"))
    #expect(panel.contains("person: { id in s.openThread(id, make: make) },"))
    #expect(panel.contains("reply: { id in MultiplayerWiring.shared.openQuestion(id) },"))
    #expect(panel.contains("give: { id in s.people.openGive(id) }, giveTo: { sid in s.people.giveTo(sid) },"))
    let widget = try flat("Widget/WidgetController.swift")
    #expect(widget.contains("if id == MacWingOwl.tapId { RightSurfaceController.shared.showPeople() }"))
  }

  /// `openAsk` (pole wątku) to zwykła wiadomość: bez zapamiętanej sesji powrotu i bez prośby do agenta.
  @Test func openAskBezReturnTo() {
    let sid = "sess_0000000000000001"
    let list: [String: Any] = ["ok": true, "sessions": [["sid": sid, "name": "billing", "project": "api"]]]
    // Ekran agenta Nory w Ustawieniach bierze zapamiętaną sesję powrotu (warunek wstępny: pamięć działa).
    let s0 = AskFlowHarness()
    s0.memory.set([nora: sid], forKey: MultiplayerPeopleLook.returnKey)
    s0.t.ok("GET outbox/sessions", list)
    _ = s0.flow
    s0.h.hello()
    s0.panel.opened(refresh: false)
    s0.panel.perform(.turnOn)
    s0.panel.openPerson(nora, kind: .agent)
    #expect(s0.panel.input.person?.returnTo == sid)
    // Pole z People przy tej samej pamięci: bez sesji powrotu, także w ciele podglądu po geście „Ask”.
    let a = AskFlowHarness()
    a.memory.set([nora: sid], forKey: MultiplayerPeopleLook.returnKey)
    a.t.ok("GET outbox/sessions", list)
    a.open()
    #expect(a.panel.input.person?.kind == .person && a.panel.input.person?.returnTo == nil)
    a.t.ok("POST outbox/preview", preview("Is staging up?"))
    a.type("Is staging up?")
    a.flow.ask()
    #expect(a.previews.count == 1 && a.previews[0]["returnTo"] == nil && a.previews[0]["kind"] as? String == "ask-person")
    // Pole pytania w karcie pod wcięciem: wiersz pola z rozkładem pola odpowiedzi.
    let b = AskFlowHarness()
    b.open()
    b.type("Hi")
    // Karta pytania (`questionModel`) nigdy nie rysuje pola pytania do osoby; to pole ma osobny model.
    #expect(b.panel.questionModel(notch: 320) == nil)
    let s = RightQuestion.screen(b.panel.askModel(notch: 320)!, width: 320, focused: true)
    #expect(s.rows.contains { if case let .field(l, _, f) = $0 { return l == ["Hi"] && f } else { return false } })
  }

  // MARK: pętla openAsk ↔ onChange (awaria 8.12: klik w osobę w Sowie, 626 poziomów stosu)

  /// Wołający, który przy każdej zmianie panelu otwiera pole tej samej osoby (wzorzec `askChanged` z czekającą osobą),
  /// dochodzi do punktu stałego: ponowne `openAsk` przy stojącym ekranie nie buduje stanu od nowa i nie strzela
  /// `onChange`. Zegar idzie naprzód przy każdej zmianie jak w aplikacji (`now` z prawdziwego czasu). Licznik zagnieżdżeń
  /// zatrzymuje pętlę, zanim przepełni stos procesu testów. Tekst i podgląd zostają po ponownym otwarciu.
  @Test func openAskZOnChangeNiePetli() {
    let a = AskFlowHarness()
    _ = a.flow
    a.h.hello()
    a.panel.opened(refresh: false)
    a.panel.perform(.turnOn)
    var depth = 0, entries = 0, tripped = false
    a.panel.onChange = { [unowned a] in
      guard !tripped else { return }
      entries += 1
      depth += 1
      defer { depth -= 1 }
      if depth > 4 || entries > 200 {
        tripped = true
        Issue.record("openAsk ↔ onChange bez punktu stałego (zagnieżdżenie \(depth), wejść \(entries))")
        return
      }
      a.clock += 1_000
      _ = a.panel.openAsk(nora)
    }
    #expect(a.panel.openAsk(nora))
    #expect(!tripped && depth == 0)
    #expect(a.panel.input.person?.peerId == nora && a.panel.input.person?.kind == .person)
    // Niewysłany tekst i pokazany podgląd przeżywają ponowne otwarcie tego samego ekranu.
    a.t.ok("POST outbox/preview", preview("Is staging up?"))
    a.type("Is staging up?")
    a.panel.perform(.previewQuestion)
    #expect(!tripped)
    let shown = a.panel.input.person
    #expect(shown?.text == "Is staging up?" && shown?.preview != nil)
    entries = 0
    #expect(a.panel.openAsk(nora))
    #expect(a.panel.input.person == shown, "ponowne otwarcie tego samego ekranu nic nie zmienia")
    #expect(entries == 0 && !tripped)
  }

  /// Pole People czeka na pierwszy odczyt statusu (`RightPeopleAskFlow.pending`) i staje po nim. Wołający jak
  /// `RightSurfaceStore.askChanged` (przy każdej zmianie panelu `place()`) nie wchodzi w `openAsk` ponownie z jego
  /// wnętrza; licznik zagnieżdżeń jak wyżej. `forget()` (zamknięcie pola) kasuje czekającą osobę.
  @Test func poleCzekaNaStatusBezPetli() {
    let a = AskFlowHarness()
    a.t.held = ["GET status"]
    _ = a.flow
    a.h.hello()
    a.panel.opened(refresh: false)
    a.panel.perform(.turnOn)
    var depth = 0, entries = 0, tripped = false
    a.panel.onChange = { [unowned a] in
      guard !tripped else { return }
      entries += 1
      depth += 1
      defer { depth -= 1 }
      if depth > 4 || entries > 200 {
        tripped = true
        Issue.record("place() ↔ onChange bez punktu stałego (zagnieżdżenie \(depth), wejść \(entries))")
        return
      }
      a.clock += 1_000
      a.flow.place()
      a.flow.changed()
    }
    a.flow.request(nora)
    #expect(a.flow.pending == nora && a.panel.input.person == nil, "status nieodczytany: pole czeka")
    a.t.release()
    #expect(!tripped && depth == 0)
    #expect(a.flow.pending == nil && a.panel.input.person?.peerId == nora, "pole stanęło po pierwszym odczycie statusu")
    // Pole już stoi: ponowna prośba dla tej samej osoby niczego nie przebudowuje.
    a.type("Hi")
    let before = a.panel.input.person
    entries = 0
    a.flow.request(nora)
    #expect(a.flow.pending == nil && a.panel.input.person == before && entries == 0 && !tripped)
    // Zamknięcie pola przed odczytem statusu: czekająca osoba przepada.
    let b = AskFlowHarness()
    b.t.held = ["GET status"]
    _ = b.flow
    b.h.hello()
    b.panel.opened(refresh: false)
    b.panel.perform(.turnOn)
    b.flow.request(nora)
    #expect(b.flow.pending == nora)
    b.flow.forget()
    b.t.release()
    b.flow.place()
    #expect(b.flow.pending == nil && b.panel.input.person == nil)
  }

  /// Strażnik spięcia: prawa powierzchnia nie woła `openAsk` panelu wprost (tylko przez `request`/`place` przepływu,
  /// które nie wchodzą w nie ponownie z `onChange`).
  @Test func prawaPowierzchniaOtwieraPolePrzezPrzeplyw() throws {
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Widget/RightSurfacePanel.swift"), encoding: .utf8)
    #expect(!src.contains("panel.openAsk("), "RightSurfaceStore woła openAsk panelu wprost (pętla z onChange)")
    #expect(src.contains("f.request(peerId)") && src.contains("f.place()") && src.contains("askFlow?.forget()"))
  }
}
