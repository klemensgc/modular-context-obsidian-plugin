// Etap 3 (rozmowa pod wcięciem) na atrapach: „Remove” z „Undo” (nic nie wychodzi w oknie, zapis przeżywa restart,
// ponawianie, klucz pary), wpisy próśb w rozmowie (Allow ożywa po sekundzie, skrót karty, bez gestu nic nie wychodzi,
// „Your agent can’t answer” przy braku Claude Code), wiersz agenta odpowiadającego innym z `mpRuns`, ustawienia agenta
// osoby w jej rozwinięciu i menu „⋯”, karta pierwszego startu i „Earlier messages”. Bez sieci i bez prawdziwej usługi.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let r1 = "mpt_000000000000000000000011"
private let t0: Double = 1_800_000_000_000
private func hash(_ c: Character) -> String { String(repeating: c, count: 43) }

private func peerJSON(_ id: String, _ name: String, state: String = "active", key: String = hash("B"),
                      always: Bool = false, hold: Bool = false, answers: Int = 0) -> [String: Any] {
  ["peerId": id, "login": "nora@example.test", "displayName": name, "address": "https://\(name.lowercased())-mini.example.ts.net:8443",
   "state": state, "keyId": key, "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(),
   "alwaysOpenQuestions": false, "createdAt": t0, "updatedAt": t0, "version": "2.6.2+1", "role": "person", "sameLogin": false,
   "alwaysAllow": always, "holdAnswers": hold, "agentAnswers24h": answers]
}

private func peers(_ list: [[String: Any]]) -> [MultiplayerPeer] {
  try! MultiplayerDecode.peers(try! JSONSerialization.data(withJSONObject: ["ok": true, "peers": list]))
}

private func sa(available: Bool = true, why: String? = nil, always: Bool = false, content: Character = "S") -> [String: Any] {
  ["available": available, "why": why ?? NSNull(), "projects": available ? ["clinic-site", "notes"] : [],
   "scope": available ? ["Your agent reads clinic-site and notes.", "It only reads."] : NSNull(),
   "contentHash": available ? hash(content) : NSNull(), "alwaysAllow": always, "auto": NSNull(), "stage": NSNull(),
   "since": NSNull(), "proposal": NSNull(), "ownerAsk": NSNull(), "tries": 0]
}

private func card(state: String = "received", superagent: [String: Any]? = sa(), answer: [String: Any]? = nil) -> [String: Any] {
  let from: [String: Any] = ["displayName": "Nora", "login": "nora@example.test", "verified": true, "keyWords": "maple · river · 47"]
  var c: [String: Any] = ["id": r1, "peerId": nora, "from": from, "kind": "ask-agent", "live": "off",
                          "scope": ["A Claude Code session answers this."], "quote": "Which endpoint handles refunds?",
                          "remainingMs": 600_000, "state": state, "contentHash": hash("H"), "deliveredAt": t0]
  for k in ["liveView", "attachment", "plan", "agentSid", "chain", "seenAt", "answerReadAt", "declineText", "decidedAt", "stop",
            "reason", "executor", "startHash"] {
    c[k] = NSNull()
  }
  c["answer"] = answer ?? NSNull()
  c["superagent"] = superagent ?? NSNull()
  return ["ok": true, "card": c]
}

@Suite struct Etap3RozmowaTests {
  // MARK: Remove z Undo

  /// „Undo” w oknie: nic nie wychodzi do usługi, osoba wraca do kolumny, zapis znika.
  @Test func undoWOknieNicNieWysyla() {
    let t = FakeMPBodyTransport()
    let mem = PamiecFlag()
    var clock = t0
    let d = MPRemoveUndoDriver(client: MultiplayerClient(transport: t), storage: mem, clock: { clock })
    let p = peers([peerJSON(nora, "Nora")])
    d.remove(p[0], name: "Nora")
    #expect(d.model.ids == [nora])
    #expect(d.model.banner(now: clock)?.text == "Nora removed" && d.model.banner(now: clock)?.left == 1)
    #expect(mem.object(forKey: MPRemoveUndo.key) != nil, "zapis od razu (przeżywa zamknięcie)")
    clock += 3_000
    d.tick(peers: p)
    #expect(t.posts("peers/remove").isEmpty, "przed końcem okna nic nie wychodzi")
    d.undo(nora)
    #expect(d.model.ids.isEmpty && mem.object(forKey: MPRemoveUndo.key) == nil)
    clock += 60_000
    d.tick(peers: p)
    #expect(t.posts("peers/remove").isEmpty, "po Undo nic nie wychodzi nigdy")
  }

  /// Po oknie dokładnie jedno `peers/remove`; błąd zostawia zapis i ponawia co 10 s z linią „retrying”; „Undo” po oknie
  /// już nic nie cofa.
  @Test func poOknieJednoUsuniecieIPonawianie() {
    let t = FakeMPBodyTransport()
    let mem = PamiecFlag()
    var clock = t0
    let d = MPRemoveUndoDriver(client: MultiplayerClient(transport: t), storage: mem, clock: { clock })
    let p = peers([peerJSON(nora, "Nora")])
    d.remove(p[0], name: "Nora")
    t.refuse("POST peers/remove", 503, "not-saved")
    clock += MPRemoveUndo.windowMs
    d.tick(peers: p)
    #expect(t.posts("peers/remove").count == 1)
    #expect(d.model.ids == [nora], "zapis zostaje po błędzie")
    #expect(d.model.banner(now: clock)?.text == "Couldn’t remove Nora yet · retrying" && d.model.banner(now: clock)?.left == nil)
    d.undo(nora)
    #expect(d.model.ids == [nora], "po oknie Undo nie cofa")
    clock += 5_000
    d.tick(peers: p)
    #expect(t.posts("peers/remove").count == 1, "ponowienie dopiero po 10 s")
    t.ok("POST peers/remove", ["ok": true])
    clock += 5_000
    d.tick(peers: p)
    #expect(t.posts("peers/remove").count == 2 && d.model.ids.isEmpty && mem.object(forKey: MPRemoveUndo.key) == nil)
  }

  /// Zapis przeżywa restart; następny start wysyła go tylko dla pary z tym samym kluczem (inny klucz albo brak pary =
  /// zapis przepada, to już nie ta para). Zamknięcie aplikacji w oknie wysyła od razu.
  @Test func restartKluczIZamkniecie() {
    let mem = PamiecFlag()
    var clock = t0
    let t1 = FakeMPBodyTransport()
    let d1 = MPRemoveUndoDriver(client: MultiplayerClient(transport: t1), storage: mem, clock: { clock })
    d1.remove(peers([peerJSON(nora, "Nora")])[0], name: "Nora")
    d1.remove(peers([peerJSON(sam, "Sam")])[0], name: "Sam")
    // Restart: nowy sterownik z tej samej pamięci.
    clock += 20_000
    let t2 = FakeMPBodyTransport()
    t2.ok("POST peers/remove", ["ok": true])
    let d2 = MPRemoveUndoDriver(client: MultiplayerClient(transport: t2), storage: mem, clock: { clock })
    #expect(d2.model.ids == [nora, sam])
    d2.tick(peers: nil)
    #expect(t2.posts("peers/remove").isEmpty, "przed pierwszym odczytem par nic nie wychodzi")
    d2.tick(peers: peers([peerJSON(nora, "Nora", key: hash("C")), peerJSON(sam, "Sam")]))
    #expect(t2.calls.filter { $0.path == "peers/remove" }.count == 1)
    #expect(t2.posts("peers/remove").first?["peerId"] as? String == sam, "Nora ma nowy klucz: jej zapis przepada")
    #expect(d2.model.ids.isEmpty)
    // Zamknięcie w oknie: wysyłka od razu.
    let t3 = FakeMPBodyTransport()
    let d3 = MPRemoveUndoDriver(client: MultiplayerClient(transport: t3), storage: PamiecFlag(), clock: { clock })
    d3.remove(peers([peerJSON(nora, "Nora")])[0], name: "Nora")
    d3.flush()
    #expect(t3.posts("peers/remove").count == 1)
  }

  /// Po udanym usunięciu osoba nie wraca do kolumny z odczytem par sprzed usunięcia (ani z odczytem, który był
  /// w drodze): sterownik trzyma ją w `hidden`, każe przeczytać pary od razu i puszcza dopiero, gdy odczyt par jej nie
  /// pokazuje (albo po `goneMaxMs`).
  @Test func usunietaNieWracaZeStaregoOdczytu() {
    let t = FakeMPBodyTransport()
    t.ok("POST peers/remove", ["ok": true])
    var clock = t0
    let d = MPRemoveUndoDriver(client: MultiplayerClient(transport: t), storage: PamiecFlag(), clock: { clock })
    var rereads = 0
    d.removed = { _ in rereads += 1 }
    let stale = peers([peerJSON(nora, "Nora"), peerJSON(sam, "Sam")])
    var m = RightPeople()
    m.peers(.success(stale))
    d.remove(stale[0], name: "Nora")
    clock += MPRemoveUndo.windowMs
    d.tick(peers: stale)
    #expect(t.posts("peers/remove").count == 1)
    #expect(d.model.ids.isEmpty, "zapis znika po 200")
    #expect(d.hidden == [nora], "ale kolumna nadal ją pomija")
    #expect(rereads == 1, "pary czytają się od razu")
    m.removing = d.hidden
    #expect(m.column.map(\.peerId) == [sam], "stary odczyt par nie przywraca usuniętej osoby")
    // Odczyt, który był w drodze, wraca jeszcze z parą: dalej ukryta.
    clock += 1_000
    d.tick(peers: stale)
    #expect(d.hidden == [nora])
    // Świeży odczyt bez pary: ukrycie puszcza.
    let fresh = peers([peerJSON(sam, "Sam")])
    d.tick(peers: fresh)
    #expect(d.hidden.isEmpty)
    // Usługa nadal pokazuje parę po `goneMaxMs` (np. nowa para pod tym samym id): wraca.
    d.remove(fresh[0], name: "Sam")
    clock += MPRemoveUndo.windowMs
    d.tick(peers: fresh)
    #expect(d.hidden == [sam])
    clock += MPRemoveUndoDriver.goneMaxMs
    d.tick(peers: fresh)
    #expect(d.hidden.isEmpty)
  }

  /// Kolumna pomija osobę w oknie „Undo”.
  @Test func kolumnaPomijaUsuwanych() {
    var m = RightPeople()
    m.peers(.success(peers([peerJSON(nora, "Nora"), peerJSON(sam, "Sam", state: "paused")])))
    #expect(Set(m.column.map(\.peerId)) == [nora, sam])
    #expect(m.column.first { $0.peerId == sam }?.detail == "Muted")
    m.removing = [nora]
    #expect(m.column.map(\.peerId) == [sam])
  }

  /// Etap 4 w kolumnie: prośba agenta tego Maca czeka na „Send” do osoby = kropka prośby przy niej (z `asksWaitingPeers`
  /// odczytu strażnika); otwarty wątek tej osoby mówi sam (świeższy odczyt: po „Send” kropka znika od razu).
  @Test func kropkaPrzyOsobieGdyProsbaAgentaCzeka() {
    var m = RightPeople()
    m.peers(.success(peers([peerJSON(nora, "Nora"), peerJSON(sam, "Sam")])))
    #expect(m.column.allSatisfy { $0.signal == .none })
    m.askPeers = [sam]
    #expect(m.column.first { $0.peerId == sam }?.signal == .request)
    #expect(m.column.first { $0.peerId == nora }?.signal == RightPeopleColumnRow.Signal.none)
    m.openThread(sam)
    m.threadRead(.success(MPThread(peerId: sam, displayName: "Sam", items: [
      MPThread.Item(id: "mpa_1", dir: "out", quote: "Which port?", at: t0, state: "needs-send", needs: "send",
                    ask: MPThread.Item.Ask(session: "api", typed: false))])), peerId: sam, at: t0)
    #expect(m.column.first { $0.peerId == sam }?.signal == .request)
    m.threadRead(.success(MPThread(peerId: sam, displayName: "Sam", items: [])), peerId: sam, at: t0 + 1000)
    #expect(m.column.first { $0.peerId == sam }?.signal == RightPeopleColumnRow.Signal.none, "wysłana: bez kropki przed odczytem board")
    m.clear()
    #expect(m.askPeers.isEmpty)
  }

  // MARK: wpisy próśb w rozmowie

  /// „Allow” ożywa sekundę po narysowaniu karty, idzie ze skrótem tej karty i `executor: superagent`; „seen” raz; bez
  /// kliknięcia nic nie wychodzi. Zmiana treści karty liczy sekundę od nowa.
  @Test func allowZeSkrotemIPoSekundzie() {
    let t = FakeMPBodyTransport()
    var clock = t0
    let c = RightThreadConsent(client: MultiplayerClient(transport: t), clock: { clock })
    t.ok("GET inbox/\(r1)", card())
    t.ok("POST inbox/\(r1)/seen", ["ok": true])
    t.ok("POST inbox/\(r1)/allow", ["ok": true])
    let e = RightThreadEntry(taskId: r1, need: .decide, person: false, expires: "Expires in 10:00")
    c.sync([e])
    #expect(t.posts("inbox/\(r1)/seen").count == 1)
    var v = c.view(e)
    #expect(v.loaded && v.allow && !v.canAllow, "Allow stoi, ale jeszcze martwy")
    #expect(v.scopeLine == "Your agent reads clinic-site, notes · read-only")
    c.allow(r1, always: false)
    #expect(t.posts("inbox/\(r1)/allow").isEmpty, "klik w pierwszej sekundzie nic nie zatwierdza")
    clock += RightThreadConsent.allowDelayMs
    v = c.view(e)
    #expect(v.canAllow)
    c.sync([e])
    #expect(t.posts("inbox/\(r1)/seen").count == 1, "seen tylko raz")
    c.allow(r1, always: true)
    let b = t.posts("inbox/\(r1)/allow")
    #expect(b.count == 1 && b[0]["contentHash"] as? String == hash("S") && b[0]["always"] as? Bool == true)
    #expect((b[0]["executor"] as? [String: Any])?["kind"] as? String == "superagent")
  }

  /// Agent tutaj nie może (brak Claude Code): „Allow” nie stoi, jedno czytelne zdanie; „Decline” działa bez kroku powodu.
  @Test func brakClaudeCodeToZdanieBezAllow() {
    let t = FakeMPBodyTransport()
    let clock = t0
    let c = RightThreadConsent(client: MultiplayerClient(transport: t), clock: { clock + 5_000 })
    t.ok("GET inbox/\(r1)", card(superagent: sa(available: false, why: "no-claude")))
    t.ok("POST inbox/\(r1)/decline", ["ok": true])
    let e = RightThreadEntry(taskId: r1, need: .decide, person: true, bar: "no-claude")
    c.sync([e])
    let v = c.view(e)
    #expect(!v.allow && !v.canAllow)
    #expect(v.bar == "Your agent can’t answer: Claude Code isn’t on this Mac.")
    c.allow(r1, always: false)
    #expect(t.posts("inbox/\(r1)/allow").isEmpty)
    var reread = 0
    c.reread = { reread += 1 }
    c.decline(r1)
    #expect(t.posts("inbox/\(r1)/decline").count == 1 && t.posts("inbox/\(r1)/decline")[0].isEmpty)
    #expect(reread == 1, "po geście rozmowa czyta się od razu")
    #expect(RightThread.inReason("no-agent", bar: "no-claude") == "Your agent couldn’t start · Claude Code isn’t on this Mac")
  }

  /// Propozycja pracy (prośba po zgodzie, agent w `needs-person`): „Decline” idzie trasą `stop`, bo usługa po zgodzie
  /// odmawia `decline` (409 `state-changed`); „Start an agent” idzie ze skrótem propozycji. Przed zgodą „Decline”
  /// zostaje `decline`.
  @Test func propozycjaDeclineIdzieStopem() {
    let t = FakeMPBodyTransport()
    let c = RightThreadConsent(client: MultiplayerClient(transport: t), clock: { t0 })
    var s = sa()
    s["stage"] = "needs-person"
    s["since"] = t0
    s["proposal"] = ["summary": "Change the refund handler in clinic-site", "project": "clinic-site", "at": t0, "contentHash": hash("P")]
    var body = card(state: "allowed", superagent: s)
    var inner = body["card"] as! [String: Any]
    inner["startHash"] = hash("P")
    inner["executor"] = ["kind": "superagent"]
    body["card"] = inner
    t.ok("GET inbox/\(r1)", body)
    t.ok("POST inbox/\(r1)/stop", ["ok": true, "state": "declined", "interrupted": true, "reached": false])
    t.refuse("POST inbox/\(r1)/decline", 409, "state-changed")
    let e = RightThreadEntry(taskId: r1, need: .start)
    c.sync([e])
    let v = c.view(e)
    #expect(v.loaded && v.text == "Change the refund handler in clinic-site")
    #expect(t.posts("inbox/\(r1)/seen").isEmpty, "seen tylko przed zgodą")
    var reread = 0
    c.reread = { reread += 1 }
    c.decline(r1)
    #expect(t.posts("inbox/\(r1)/stop").count == 1, "odmowa propozycji = stop")
    #expect(t.posts("inbox/\(r1)/decline").isEmpty, "trasa decline po zgodzie zawsze dałaby 409")
    #expect(c.view(e).said == nil && !c.view(e).busy, "bez „That didn’t go through”")
    #expect(reread == 1)
    // Ten sam przycisk przed zgodą: `decline`.
    let t2 = FakeMPBodyTransport()
    let c2 = RightThreadConsent(client: MultiplayerClient(transport: t2), clock: { t0 })
    t2.ok("GET inbox/\(r1)", card())
    t2.ok("POST inbox/\(r1)/seen", ["ok": true])
    t2.ok("POST inbox/\(r1)/decline", ["ok": true])
    c2.sync([RightThreadEntry(taskId: r1, need: .decide)])
    c2.decline(r1)
    #expect(t2.posts("inbox/\(r1)/decline").count == 1 && t2.posts("inbox/\(r1)/stop").isEmpty)
  }

  /// Odpowiedź trzymana do przejrzenia: „Send” idzie trasą `send`; wpis znika z rozmowy = karta zapomniana.
  @Test func trzymanaOdpowiedzSendIZapomnienie() {
    let t = FakeMPBodyTransport()
    let c = RightThreadConsent(client: MultiplayerClient(transport: t), clock: { t0 })
    t.ok("GET inbox/\(r1)", card(state: "answer-ready", answer: ["text": "POST /refunds", "truncated": false, "masked": 0]))
    t.ok("POST inbox/\(r1)/send", ["ok": true])
    let e = RightThreadEntry(taskId: r1, need: .send)
    c.sync([e])
    #expect(c.view(e).text == "POST /refunds")
    c.sendHeld(r1)
    #expect(t.posts("inbox/\(r1)/send").count == 1)
    c.sync([])
    #expect(!c.view(e).loaded)
  }

  // MARK: agent, który odpowiada innym (mpRuns)

  /// Wiersz z `mpRuns` (`/api/agents`): imię, etap, czas, para; brak pola = brak wierszy; najwyżej dwa wiersze, reszta
  /// jako „+N”, i nie zabierają miejsc agentom.
  @Test func mpRunsDekoderIWiersz() throws {
    let snap = try JSONSerialization.data(withJSONObject: ["mpRuns": [
      ["taskId": "mpi_1", "name": "Sam", "state": "working", "since": t0, "peerId": sam],
      ["taskId": "mpi_2", "name": "Nora", "state": "queued", "since": t0],
      ["taskId": "", "name": "x", "state": "working", "since": t0],
      ["taskId": "mpi_3", "name": "Ola\u{202E}", "state": "needs-person", "since": t0, "peerId": "nie-para"],
    ]])
    let runs = MPRunLine.decode(snapshot: snap)
    #expect(runs.map(\.taskId) == ["mpi_1", "mpi_2", "mpi_3"])
    #expect(runs[0].title == "Answering Sam" && runs[0].detail(now: t0 + 3 * 60_000) == "reading · 3 min" && runs[0].peerId == sam)
    #expect(runs[1].detail(now: t0) == "starting" && runs[1].peerId == nil)
    #expect(runs[2].peerId == nil && runs[2].title == "Answering Ola")
    #expect(MPRunLine.decode(snapshot: try JSONSerialization.data(withJSONObject: ["agents": []])).isEmpty)
    var r3 = WidgetR3Context(focus: nil, petActive: false, autoRings: [])
    r3.mpRuns = runs
    let b = WidgetLines.body(model: WidgetModel(), interaction: WidgetInteraction(), link: .up, follow: nil, r3: r3, keepOpen: false)
    #expect(b.mpRuns.count == MPRunLine.shown && b.mpRunsMore == 1)
    #expect(!b.lines.contains { $0.id == "empty" }, "wiersz agenta to nie pusta lista")
  }

  // MARK: ustawienia agenta osoby

  /// Ustawienia agenta jednej osoby stoją w jej rozwinięciu (Ustawienia) i w menu „⋯” pod wcięciem; „Always allow”
  /// tylko się tam wyłącza.
  @Test func ustawieniaAgentaOsoby() {
    let p = peers([peerJSON(nora, "Nora", always: true, answers: 3)])[0]
    let a = MPAgentPerson(p)
    #expect(a.line == "Always allow · answered 3 times today")
    let items = RightPeoplePersonMenu.items(p)
    #expect(items.map(\.title) == ["Always allow · answered 3 times today", "Turn off Always allow", "Hold answers for review", "Mute", "Remove"])
    #expect(items[0].action == nil && items[1].action == .turnOffAlways && items[2].action == .hold(true))
    #expect(!items.contains { $0.title.lowercased().contains("turn on") || $0.title == "Always allow" }, "menu nie podnosi zaufania")
    let q = peers([peerJSON(sam, "Sam", state: "paused", hold: true)])[0]
    #expect(RightPeoplePersonMenu.items(q).map(\.title) == ["Your agent asks you first", "Stop holding answers", "Unmute", "Remove"])
    // Ustawienia: „Ask” i „Ask agent” zeszły z przycisków osoby.
    let keys = [MPKey(.enter, "↵", "ask", .ask(nora)), MPKey(.tab, "⇥", "ask agent", .askAgent(nora)),
                MPKey(.space, "space", "pause", .pause(nora))]
    #expect(MultiplayerSettingsClassic.buttons(keys).map(\.action) == [.pause(nora)])
  }

  // MARK: pierwszy start i „Earlier messages”

  @Test func kartaPierwszegoStartu() {
    #expect(RightPeopleSetup.shows(plugin: true, done: false, hasPair: false))
    #expect(!RightPeopleSetup.shows(plugin: true, done: true, hasPair: false))
    #expect(!RightPeopleSetup.shows(plugin: true, done: false, hasPair: true))
    #expect(!RightPeopleSetup.shows(plugin: false, done: false, hasPair: false))
    var f = MultiplayerSetupFlow()
    #expect(RightPeopleSetup.go(f.step) == .getTailscale && RightPeopleSetup.index(f.step) == 0)
    f.handle(.tailscale(.needsLogin))
    #expect(RightPeopleSetup.go(f.step) == .openTailscale)
    f.handle(.tailscale(.connected))
    #expect(RightPeopleSetup.go(f.step) == .turnOn)
    f.handle(.multiplayer(on: true, listening: false))
    #expect(RightPeopleSetup.go(f.step) == nil && f.card?.button == nil, "włączanie: aplikacja czeka sama")
    f.handle(.multiplayer(on: true, listening: true))
    #expect(RightPeopleSetup.go(f.step) == .invite && RightPeopleSetup.index(f.step) == 3)
    for s in MultiplayerSetupFlow.Step.allCases where s != .done {
      var g = MultiplayerSetupFlow()
      _ = s
      g.handle(.dismissed)
      #expect(g.step == .done && g.card == nil)
    }
  }

  @Test func wczesniejszeWiadomosciPodnosLimit() {
    let t = FakeMPBodyTransport()
    t.ok("GET peers", ["ok": true, "peers": [peerJSON(nora, "Nora")]])
    t.ok("GET outbox", ["ok": true, "outbox": []])
    t.ok("GET inbox", ["ok": true, "inbox": []])
    t.ok("GET thread/\(nora)", ["ok": true, "peerId": nora, "items": [], "more": true])
    t.ok("GET thread/\(nora)?limit=100", ["ok": true, "peerId": nora, "items": [], "more": false])
    let clock = t0
    let d = RightPeopleDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { clock })
    d.show()
    d.openThread(nora)
    #expect(t.gets("thread/\(nora)") == 1)
    d.earlier()
    #expect(t.gets("thread/\(nora)?limit=100") == 1)
    d.earlier()
    #expect(t.gets("thread/\(nora)?limit=100") == 1, "drugi klik nic nie zmienia")
  }
}
