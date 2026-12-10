// Settings › Plugins › Multiplayer w oknie klasycznym na atrapach: prawdziwy `MultiplayerPanel` z atrapą usługi
// (`FakeMPTransport`) i atrapą pęku kluczy (`PanelHarness`). Kolejność części strony, przyciski wiersza z fokusem
// w jego części (z wycofaniami i `retry` także przy zdaniu stanu), każdy wiersz z fokusem kolumny na stronie, stan
// wyłączony z „Turn on”, ekran pod stroną. Liczby „This week” z wierszy skrzynek i czytnik wyłącznie z odczytami.
// Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let keyA = String(repeating: "A", count: 43)
private let keyB = String(repeating: "B", count: 43)
private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let mini = "peer_0000000000000003"

private func status() -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": keyA, "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]]
}

private func peer(_ id: String, _ name: String, _ state: String, login: String = "nora@example.test",
                  same: Bool = false) -> [String: Any] {
  ["peerId": id, "login": login, "displayName": name, "address": "https://\(name).example.ts.net:8443",
   "state": state, "keyId": keyB, "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(),
   "alwaysOpenQuestions": false, "createdAt": 1_800_000_000_000, "updatedAt": 1_800_000_000_000,
   "version": "1.0.0-beta.5+123", "role": "person", "sameLogin": same]
}

private func on(_ peers: [[String: Any]]) -> PanelHarness {
  let p = PanelHarness(peers: peers, status: status())
  p.on()
  return p
}

private func peerLink(_ id: String, _ name: String, _ state: String, login: String?, same: Bool) -> [String: Any] {
  var p = peer(id, name, state, login: login ?? "", same: same)
  p["login"] = login ?? NSNull()
  p["viaLink"] = true
  return p
}

@Suite struct MultiplayerSettingsClassicTests {
  @Test func kolejnoscStatusWaitingPeopleInviteDetails() {
    let p = on([peer(nora, "nora", "invited-in"), peer(mini, "mini", "active", login: "owner@example.test", same: true)])
    let page = MultiplayerSettingsClassic.page(p.m)
    #expect(!page.screen)
    #expect(page.groups.map(\.part) == [.status, .waiting, .connected, .invite, .agentRead, .connection])
    // Etap 5: bez „This week”; etap 2 („What my agent may read for others”) przed Details.
    #expect(page.group(.agentRead)?.title == "What my agent may read for others")
    #expect(page.group(.connected)?.title == "People" && page.group(.connection)?.title == "Details")
    #expect(page.switchOn == true)
    // Bez niczego do decyzji części Waiting nie ma.
    let calm = on([peer(mini, "mini", "active", login: "owner@example.test", same: true)])
    #expect(MultiplayerSettingsClassic.page(calm.m).groups.map(\.part) == [.status, .connected, .invite, .agentRead, .connection])
    // Kod tego Maca i polecenie Tailscale w szczegółach połączenia; pole Maca po adresie w Invite.
    let conn = page.group(.connection)?.lines ?? []
    #expect(conn.contains(.kv(key: "code", value: "cedar · violin · 27", strong: true)))
    #expect(page.group(.invite)?.lines.contains { if case .field = $0 { return true } else { return false } } == true)
  }

  /// Każda para stoi dokładnie w jednej części strony.
  @Test func kazdaParaWJednejCzesci() {
    let states = ["invited-in", "invited-out", "unconfirmed", "key-changed", "paused", "active"]
    var list: [[String: Any]] = []
    for (i, s) in states.enumerated() {
      list.append(peer("peer_p\(i)", "p\(i)", s))
      list.append(peer("peer_m\(i)", "m\(i)", s, login: "owner@example.test", same: true))
    }
    list.append(peerLink("peer_link", "link", "invited-out", login: nil, same: false))
    let p = on(list)
    let lists = try! #require(p.m.classic)
    let ids = lists.all.map(\.peerId)
    #expect(Set(ids).count == ids.count)
    #expect(Set(ids) == Set(list.map { $0["peerId"] as! String }))
  }

  /// Wersja drugiej osoby to zawsze zwykła wartość (etap 1): ani bursztynu, ani „Ask … to update; things may fail.”,
  /// także dla Maca sprzed 1.1.0-beta.2; zgodność mówi `needsUpdate` z usługi.
  @Test func wersjaOsobyBezProsbyOdOstatniejZmianyFormatu() {
    func notes(_ theirs: String) -> [MPClassicNote] {
      var x = peer(nora, "Nora", "active")
      x["version"] = theirs
      let p = PanelHarness(peers: [x], status: status())
      p.selfVersion = "2.6.1+21"
      p.on()
      p.panel.focus(.person(nora))
      return MultiplayerSettingsClassic.page(p.m).lists?.people.first { $0.peerId == nora }?.notes ?? []
    }
    // Etap 5: wiersza Version (ani Mac, Code, Questions) na stronie już nie ma.
    let newer = notes("2.7.0+30")
    #expect(!newer.contains { ["Version", "Mac", "Code", "Questions"].contains($0.label ?? "") })
    #expect(!newer.contains { $0.text.contains("to update") })
    let old = notes("1.0.0-beta.9+7")
    #expect(!old.contains { $0.label == "Version" })
    #expect(!old.contains { $0.text.contains("things may fail") || $0.tone == .amber })
  }

  /// Etap 1: wiersz osoby rozłączonej, naprawianej albo do aktualizacji ma stan słowem i jeden przycisk naprawy
  /// w samym wierszu (bez rozwijania); naprawa w toku i aktualizacja po tej stronie przycisku nie mają.
  @Test func osobaRozlaczonaNaprawianaIDoAktualizacji() {
    func entry(_ kv: [String: Any]) -> MPClassicEntry? {
      var x = peer(nora, "Nora", "active")
      for (k, v) in kv { x[k] = v }
      let p = on([x])
      return MultiplayerSettingsClassic.page(p.m).lists?.people.first { $0.peerId == nora }
    }
    let gone = try! #require(entry(["gone": true, "canReconnect": true]))
    #expect(gone.state == "Disconnected")
    #expect(gone.fix?.action == .reconnect(nora))
    #expect(gone.fix.map(MultiplayerSettingsClassic.word) == "Reconnect")
    #expect(gone.keys.filter { if case .reconnect = $0.action { return true } else { return false } }.count == 1)
    #expect(MultiplayerSettingsClassic.takesKeyboardFocus(.key(.reconnect(nora))) == false)
    let auto = try! #require(entry(["repair": "auto", "canReconnect": true]))
    #expect(auto.state == "Reconnecting…" && auto.fix == nil)
    let they = try! #require(entry(["needsUpdate": "they"]))
    #expect(they.state == "Needs update")
    #expect(they.fix?.action == .askUpdate(nora))
    #expect(they.fix.map(MultiplayerSettingsClassic.word) == "Ask to update")
    #expect(they.notes.contains(MPClassicNote(.text, "Nora needs to update modularOS.")))
    let you = try! #require(entry(["needsUpdate": "you"]))
    #expect(you.state == "Needs update" && you.fix == nil)
    #expect(you.notes.contains(MPClassicNote(.text, "Update modularOS to keep talking to Nora.")))
    let plain = try! #require(entry([:]))
    #expect(plain.state == "Connected" && plain.fix == nil)
  }

  /// `.reconnect` i `.askUpdate` wołają swoje trasy z oczekiwanymi ciałami (atrapa klienta), jednym kliknięciem,
  /// bez okna potwierdzenia; potem lista osób czyta się od nowa.
  @Test func reconnectIProsbaOAktualizacjeTrasyICiala() {
    var x = peer(nora, "Nora", "active")
    x["gone"] = true
    x["canReconnect"] = true
    let p = on([x])
    p.t.replies["POST peers/reconnect"] = p.t.json(["ok": true, "peer": x, "state": "waiting-for-them"])
    let readsBefore = p.t.calls.filter { $0.method == "GET" && $0.path == "peers" }.count
    p.panel.perform(.reconnect(nora))
    let rc = p.t.calls.filter { $0.path == "peers/reconnect" }
    #expect(rc.count == 1 && rc.first?.method == "POST")
    #expect(rc.first?.body as? [String: String] == ["peerId": nora])
    #expect(p.confirms.isEmpty, "bez okna potwierdzenia")
    #expect(p.t.calls.filter { $0.method == "GET" && $0.path == "peers" }.count > readsBefore, "osoby czytane od nowa")
    #expect(p.panel.input.refusal == "Asked Nora to connect again.")
    // Para bez `canReconnect` (starsza usługa): nic nie wychodzi.
    let q = on([peer(nora, "Nora", "active")])
    q.panel.perform(.reconnect(nora))
    #expect(!q.t.posts.contains("peers/reconnect"))

    var y = peer(nora, "Nora", "active")
    y["needsUpdate"] = "they"
    let u = on([y])
    u.t.replies["POST outbox/preview"] = u.t.json(["ok": true, "preview": ["exact": ["quote": MPUpdateRequest.text],
                                                                          "masked": ["hits": 0], "previewToken": "tok_1"]])
    u.t.replies["POST outbox/send"] = u.t.json(["ok": true, "task": ["id": "mpo_1"]])
    u.panel.perform(.askUpdate(nora))
    let pv = u.t.calls.filter { $0.path == "outbox/preview" }
    #expect(pv.count == 1)
    #expect(pv.first?.body["to"] as? String == nora && pv.first?.body["kind"] as? String == "ask-person")
    #expect(pv.first?.body["quote"] as? String == "Could you update modularOS? Mine is newer and some things between us won’t work until you do. moduleone.ai/os")
    #expect(pv.first?.body["note"] as? String == "update")
    let sd = u.t.calls.filter { $0.path == "outbox/send" }
    #expect(sd.count == 1 && sd.first?.body as? [String: String] == ["previewToken": "tok_1"])
    #expect(u.panel.input.refusal == "Asked Nora to update.")
    // Podgląd z maską albo blokadą: nic nie wychodzi.
    let w = on([y])
    w.t.replies["POST outbox/preview"] = w.t.json(["ok": true, "preview": ["exact": ["quote": "x [redacted:hex]"],
                                                                          "masked": ["hits": 1], "previewToken": "tok_2", "confirm": "c"]])
    w.panel.perform(.askUpdate(nora))
    #expect(!w.t.posts.contains("outbox/send"))
  }

  /// Prośba o sparowanie widać bez fokusu: kod do porównania i oba przyciski na karcie; bez ruchu fokusu.
  @Test func prosbaOSparowanieWidocznaBezFokusu() {
    let p = on([peer(mini, "MacBook Pro", "invited-in", login: "owner@example.test", same: true)])
    #expect(p.panel.input.focus == .title)
    let page = MultiplayerSettingsClassic.page(p.m)
    let card = try! #require(page.lists?.waiting.first)
    #expect(card.peerId == mini && card.kind == .mac)
    #expect(card.notes.contains { $0.style == .code && $0.text == "maple · river · 47" })
    #expect(card.keys.contains { $0.action == .accept(mini) && $0.stroke == .cmdEnter })
    #expect(card.keys.contains { $0.action == .decline(mini) })
    #expect(!card.keys.contains { if case .move = $0.action { return true } else { return false } })
  }

  /// Te same akcje co kolumna: przyciski każdej pary to pozycje linii klawiszy jej wiersza z fokusem.
  @Test func przyciskiParTeSameCoLiniaKlawiszyKolumny() {
    let list = [peer(nora, "nora", "invited-in"), peer(sam, "sam", "active"),
                peer(mini, "mini", "unconfirmed", login: "owner@example.test", same: true),
                peer("peer_0000000000000004", "studio", "paused", login: "owner@example.test", same: true),
                peer("peer_0000000000000005", "sam two", "key-changed")]
    let p = on(list)
    for x in list {
      let id = x["peerId"] as! String
      let entry = try! #require(p.m.classic?.all.first { $0.peerId == id })
      p.panel.focus(entry.focus)
      // Remove karty nowego klucza stoi w menu „…” (`more`), ale to dalej ta sama pozycja kolumny.
      #expect(entry.keys + entry.more == MultiplayerSettingsClassic.buttons(p.m.keys), "\(id)")
      p.panel.focus(.title)
    }
  }

  /// Para dołączona linkiem, której tamten Mac jeszcze nie przyjął: neutralnie, bez głowy osoby, z „cancel invite”.
  @Test func paraZLinkuCzekaNeutralnie() {
    let p = on([peerLink(mini, "Studio Mac", "invited-out", login: nil, same: false)])
    let lists = try! #require(p.m.classic)
    #expect(lists.people.isEmpty && lists.macs.isEmpty)
    let e = try! #require(lists.pending.first)
    #expect(e.kind == .pending && e.head == nil)
    #expect(e.state == "Waiting for Studio Mac")
    #expect(e.keys.contains { $0.action == .cancelInvite(mini) })
  }

  /// Zdanie stanu (odmowa usługi) nie zabiera wycofań: przy zdaniu `remove` dalej stoi jako przycisk.
  @Test func zdanieStanuNieZabieraWycofan() {
    let p = on([peer(nora, "nora", "active")])
    p.panel.focus(.person(nora))
    p.t.replies["POST peers/pause"] = .refused(status: 503, code: "not-saved")
    p.panel.perform(.pause(nora))
    let page = MultiplayerSettingsClassic.page(p.m)
    let g = page.group(.connected)
    #expect(g?.sentence != nil)
    #expect(g?.keys.contains { $0.action == .remove(nora) } == true)
    #expect(g?.keys.contains { $0.action == .retry } == true)
  }

  /// Etap 5: słowa stanu na stronie jak w czacie — bez „paired”, „paused”, „invited”.
  @Test func slowaStanuJakCzat() {
    func state(_ id: String, _ st: String, _ kv: [String: Any] = [:]) -> String? {
      var x = peer(id, "Nora", st)
      for (k, v) in kv { x[k] = v }
      return on([x]).m.classic?.all.first { $0.peerId == id }?.state
    }
    #expect(state(nora, "active") == "Connected")
    #expect(state(nora, "paused") == "Muted")
    #expect(state(nora, "invited-out") == "Waiting for Nora")
    #expect(state(nora, "active", ["needsUpdate": "they"]) == "Needs update")
    #expect(state(nora, "active", ["gone": true]) == "Disconnected")
    // Własny Mac też: rola tutaj nie zmienia słowa (mówi to przełącznik).
    var mine = peer(mini, "Laptop", "active", login: "owner@example.test", same: true)
    mine["role"] = "own"
    #expect(on([mine]).m.classic?.macs.first?.state == "Connected")
    for raw in ["paired", "paused", "invited", "sends prompts here", "role kept", "waiting for them"] {
      #expect(!["paired", "paused", "invited"].contains(MultiplayerSettingsClassic.rowState(raw, name: "Nora").lowercased()), "\(raw)")
    }
    // Przyciski wyciszenia mówią tym samym językiem.
    #expect(MultiplayerSettingsClassic.word(MPKey(.space, "space", "pause", .pause(nora))) == "Mute")
    #expect(MultiplayerSettingsClassic.word(MPKey(.cmdEnter, "⌘↵", "resume", .resume(nora))) == "Unmute")
  }

  /// Etap 5: kolejność listy kontaktów — osoby, potem własne Maki (widok stawia nad nimi podpis „Your Macs”); własny Mac
  /// ma przy sobie przełącznik „Let this Mac send prompts here”, a strona nie ma już globalnego wiersza promptów.
  @Test func osobyPotemTwojeMakiZPrzelacznikiem() {
    var laptop = peer(mini, "Laptop", "active", login: "owner@example.test", same: true)
    laptop["role"] = "own"
    let studio = peer("peer_0000000000000004", "Studio", "active", login: "owner@example.test", same: true)
    let p = on([laptop, peer(nora, "Nora", "active"), studio])
    let l = try! #require(p.m.classic)
    #expect(l.people.map(\.name) == ["Nora"] && l.people.allSatisfy { $0.prompts == nil })
    #expect(l.macs.map(\.name) == ["Laptop", "Studio"])
    #expect(l.macs.allSatisfy { $0.detail.isEmpty && $0.kind == .mac })
    // `ownControl:false` w usłudze: rola Laptopa zachowana, ale przełącznik pokazuje stan prawdziwy (wyłączony).
    #expect(l.macs.map(\.prompts) == [false, false])
    var st = status()
    st["ownControl"] = true
    let q = PanelHarness(peers: [laptop, studio], status: st)
    q.on()
    #expect(q.m.classic?.macs.map(\.prompts) == [true, false])
    #expect(MultiplayerSettingsClassic.Copy.macPrompts == "Let this Mac send prompts here")
    #expect(MultiplayerSettingsClassic.Copy.yourMacs == "Your Macs")
    // Pozycje roli w rozwinięciu wiersza robi przełącznik; Remove i give up zostają.
    #expect(MultiplayerSettingsClassic.isRoleKey(MPKey(.space, "space", "allow prompts", .armRole(mini))))
    #expect(MultiplayerSettingsClassic.isRoleKey(MPKey(.space, "space", "turn off", .dropRole(mini))))
    #expect(!MultiplayerSettingsClassic.isRoleKey(MPKey(.cmdDelete, "⌘⌫", "remove", .remove(mini))))
  }

  /// Etap 5: przełącznik przy Macu to jeden gest. Włączenie: rola temu Macowi i `ownControl` w tym samym geście, role
  /// zachowane na innych Makach zdjęte (włącza się dokładnie ten); wyłączenie: tylko rola tego Maca.
  @Test func przelacznikPrzyMacuJedenGest() {
    let studioId = "peer_0000000000000004"
    let laptop = peer(mini, "Laptop", "active", login: "owner@example.test", same: true)
    var studio = peer(studioId, "Studio", "active", login: "owner@example.test", same: true)
    studio["role"] = "own"
    let p = on([laptop, studio, peer(nora, "Nora", "active")])
    p.t.replies["POST settings"] = p.t.json(["ok": true])
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.panel.macPrompts(mini, on: true)
    let own = p.t.calls.filter { $0.path == "peers/own" }.map(\.body)
    #expect(own.contains { $0["peerId"] as? String == mini && $0["on"] as? Bool == true && $0["keyId"] as? String == keyB })
    #expect(own.contains { $0["peerId"] as? String == studioId && $0["on"] as? Bool == false })
    #expect(p.t.calls.contains { $0.path == "settings" && $0.body["ownControl"] as? Bool == true })
    #expect(p.confirms.isEmpty, "bez okna i bez uzbrajania")
    // Osoba (inny login) nie dostaje roli.
    let before = p.t.calls.count
    p.panel.macPrompts(nora, on: true)
    #expect(p.t.calls.count == before)
    // Wyłączenie: tylko rola tego Maca, `ownControl` bez zmian.
    var st = status()
    st["ownControl"] = true
    var lap = laptop
    lap["role"] = "own"
    let q = PanelHarness(peers: [lap], status: st)
    q.on()
    q.t.replies["POST peers/own"] = q.t.json(["ok": true])
    q.panel.macPrompts(mini, on: false)
    #expect(q.t.calls.filter { $0.path == "peers/own" }.map { $0.body["on"] as? Bool } == [false])
    #expect(!q.t.posts.contains("settings"))
  }

  /// Etap 5: karta nowego klucza to jedna linia i jeden przycisk; Remove w menu „…”; kod i jedno zdanie dopiero pod
  /// „Compare code”, gdy Tailscale nie potwierdza tej samej osoby.
  @Test func kartaNowegoKluczaJednaLinia() {
    var k = peer(nora, "Nora", "key-changed")
    k["candidateKeyId"] = String(repeating: "C", count: 43); k["candidateWords"] = "oak · lamp · 12"
    var m = peer(mini, "Laptop", "key-changed", login: "owner@example.test", same: true)
    m["candidateKeyId"] = String(repeating: "D", count: 43); m["candidateWords"] = "pine · cup · 3"
    let p = on([k, m])
    let w = try! #require(p.m.classic?.waiting)
    let nc = try! #require(w.first { $0.peerId == nora })
    #expect(nc.title == "Nora set up modularOS again" && nc.state.isEmpty && nc.notes.isEmpty)
    #expect(nc.keys.map(\.action) == [.confirmKey(nora)] && nc.more.map(\.action) == [.remove(nora)])
    #expect(nc.keys.map(MultiplayerSettingsClassic.word) == ["Trust new key"])
    #expect(nc.compare.first == MPClassicNote(.code, "oak · lamp · 12", label: "Code", tone: .tx))
    #expect(nc.compare.count == 2 && nc.compare[1].style == .text)
    #expect(!nc.compare.contains { $0.style == .oldCode || $0.text.contains("maple") }, "starego kodu nie ma")
    let mc = try! #require(w.first { $0.peerId == mini })
    #expect(mc.title == "Laptop set up modularOS again" && mc.notes.isEmpty && mc.more.map(\.action) == [.remove(mini)])
    #expect(mc.compare.first?.text == "pine · cup · 3")
    // Jedno kliknięcie tylko z flagą i loginem `whois` tej samej osoby.
    defer { MultiplayerSettingsClassic.tailscaleIdentity = false }
    MultiplayerSettingsClassic.tailscaleIdentity = false
    #expect(!MultiplayerSettingsClassic.trustInOneClick(nc, whois: "nora@example.test"))
    MultiplayerSettingsClassic.tailscaleIdentity = true
    #expect(MultiplayerSettingsClassic.trustInOneClick(nc, whois: "Nora@Example.test"))
    #expect(!MultiplayerSettingsClassic.trustInOneClick(nc, whois: nil))
    #expect(!MultiplayerSettingsClassic.trustInOneClick(nc, whois: "eve@example.test"))
    // Karta bez porównania (np. prośba o parę) nigdy nie jest „nowym kluczem”.
    let ask = on([peer(sam, "Sam", "invited-in", login: "sam@example.test")])
    let a = try! #require(ask.m.classic?.waiting.first)
    #expect(a.compare.isEmpty && a.more.isEmpty && !MultiplayerSettingsClassic.trustInOneClick(a, whois: "sam@example.test"))
  }

  @Test func wylaczonyJednaCzescZTurnOnIPoleceniem() {
    let p = PanelHarness(peers: [peer(nora, "nora", "invited-in")])
    p.panel.opened()
    let page = MultiplayerSettingsClassic.page(p.m)
    #expect(page.groups.map(\.part) == [.status])
    #expect(page.switchOn == false)
    let g = page.groups[0]
    #expect(g.keys.first?.action == .turnOn)
    #expect(g.lines.contains { if case .command = $0 { return true } else { return false } })
    #expect(page.lists == nil, "wyłączony Multiplayer nie pokazuje niczego od osób")
  }

  /// Jeden przełącznik: zapisane `acceptRequests:false` przy słuchającym Multiplayerze to jedna cicha linia
  /// „Questions from people are paused · Resume”, nie przełącznik; gest włączenia, który właśnie wznawia, jej nie pokazuje.
  @Test func wstrzymanePytaniaToJednaLiniaZResume() {
    var st = status()
    st["acceptRequests"] = false
    let p = PanelHarness(peers: [peer(nora, "nora", "active")], status: st)
    p.on()
    let page = MultiplayerSettingsClassic.page(p.m)
    #expect(page.lists?.acceptRequests == false)
    #expect(MultiplayerSettingsClassic.pausedLine(page, resuming: false))
    #expect(!MultiplayerSettingsClassic.pausedLine(page, resuming: true))
    #expect(MultiplayerSettingsClassic.Copy.paused == "Questions from people are paused")
    #expect(!MultiplayerSettingsClassic.pausedLine(MultiplayerSettingsClassic.page(on([]).m), resuming: false))
    let off = PanelHarness(peers: [])
    off.panel.opened()
    #expect(!MultiplayerSettingsClassic.pausedLine(MultiplayerSettingsClassic.page(off.m), resuming: false))
  }

  @Test func przelacznikWylaczaAResetWSzczegolach() {
    let p = on([])
    p.panel.focus(.title)
    let page = MultiplayerSettingsClassic.page(p.m)
    #expect(page.group(.status)?.keys.contains { $0.action == .turnOff } == true)
    #expect(page.group(.connection)?.keys.contains { $0.action == .armReset } == true)
  }

  /// Twarda linia: przycisk zgody, podniesienia zaufania albo zmiany pary nie bierze fokusu klawiatury, więc ani
  /// Enter, ani spacja go nie uruchomią. Pada, gdy decyzja przepuści którąkolwiek z tych akcji.
  @Test func przyciskiZgodyBezFokusuKlawiatury() {
    let consent: [MPAction] = [.turnOn, .accept("x"), .confirmPair("x"), .confirmKey("x"), .resume("x"), .armRole("x"),
                               .grantRole("x"), .ownControl(true), .armOwnControl, .acceptRequests(true), .armReset,
                               .confirmReset, .decline("x"), .remove("x"), .cancelInvite("x"), .invite, .invitePerson,
                               .turnOff, .pause("x"), .sendAnswer, .sendQuestion, .allowAgent, .allowChanges]
    for a in consent { #expect(!MultiplayerSettingsClassic.takesKeyboardFocus(a), "\(a)") }
    #expect(MultiplayerSettingsClassic.takesKeyboardFocus(.copyAddress))
  }

  @Test func przyciskSlowoBezKlawisza() {
    #expect(MultiplayerSettingsClassic.word(MPKey(.cmdEnter, "⌘↵", "codes match · pair", .accept("x"))) == "Codes match · pair")
    #expect(MultiplayerSettingsClassic.word(MPKey(.esc, "esc", "", .cancel)) == "Back")
    #expect(MultiplayerSettingsClassic.sentence("not saved · nothing changed") == "Not saved. Nothing changed.")
  }

  // MARK: This week

  private func out(_ id: String, _ state: String, at: Double, kind: String = "ask-person") -> MultiplayerOutboxRow {
    MultiplayerOutboxRow(id: id, to: .init(peerId: nora, displayName: "Nora"), kind: kind, state: state, createdAt: at,
                         quoteHead: nil)
  }

  private func inn(_ id: String, _ state: String, at: Double, kind: String = "ask-agent") -> MultiplayerInboxRow {
    MultiplayerInboxRow(id: id, peerId: sam, from: .init(displayName: "Sam", login: "sam@example.test"), kind: kind,
                        state: state, deliveredAt: at)
  }

  @Test func tydzienLiczyOstatnieSiedemDni() {
    let now = 1_800_000_000_000.0
    let day = 24 * 60 * 60 * 1000.0
    let w = MultiplayerWeek.count(
      outbox: [out("a", "answered", at: now - day), out("b", "delivered", at: now - 2 * day),
               out("c", "answered", at: now - 8 * day), out("d", "answered", at: now - day, kind: "own-prompt")],
      inbox: [inn("x", "answered", at: now - day), inn("y", "declined", at: now - 3 * day),
              inn("z", "working", at: now - 6 * day), inn("old", "answered", at: now - 10 * day),
              inn("q", "received", at: now - day, kind: "ask-person")],
      now: now)
    #expect(w == MultiplayerWeek(asked: 2, answered: 1, received: 4, allowed: 2))
  }

  /// Czytnik tygodnia tylko czyta: dwa GET, żadnego POST (nic nie wychodzi do usługi ani dalej).
  @Test func czytnikTygodniaTylkoOdczyty() {
    let t = FakeMPTransport()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    t.replies["GET outbox"] = t.json(["ok": true, "outbox": [
      ["id": "a", "to": ["peerId": nora, "displayName": "Nora"], "kind": "ask-person", "state": "answered", "ladder": [],
       "createdAt": 1_800_000_000_000 - 1000],
    ]])
    t.replies["GET inbox"] = t.json(["ok": true, "inbox": [
      ["id": "x", "peerId": sam, "from": ["displayName": "Sam", "login": "sam@example.test"], "kind": "ask-agent",
       "state": "working", "remainingMs": 0, "quoteHead": "", "deliveredAt": 1_800_000_000_000 - 1000],
    ]])
    var got: MultiplayerWeek?
    MultiplayerWeekReader(client: MultiplayerClient(transport: t), now: { now }).read { got = $0 }
    #expect(got == MultiplayerWeek(asked: 1, answered: 1, received: 1, allowed: 1))
    #expect(t.calls.map(\.method) == ["GET", "GET"])
    #expect(t.calls.map(\.path) == ["outbox", "inbox"])
    #expect(t.posts.isEmpty)
  }

  @Test func czytnikTygodniaBezUslugiNicNiePokazuje() {
    let t = FakeMPTransport()
    var got: MultiplayerWeek? = MultiplayerWeek(asked: 9)
    MultiplayerWeekReader(client: MultiplayerClient(transport: t)).read { got = $0 }
    #expect(got == nil)
    #expect(t.posts.isEmpty)
  }

  // MARK: ekran pod stroną w słowach okna

  /// Ekran osoby: zdania pełne, ukryte wcześniejsze pytania z przyciskiem „Show” (fokus na pierwszym ukrytym), stan
  /// wiersza słowami, bez słów o klawiszach; tekst od osoby bez zmian.
  @Test func ekranOsobyWSlowachOkna() {
    var asked = MPAskedRow(id: "q2", text: "Is the demo at three?", word: "seen", wordTone: .tx2, rest: "8:02 left", dot: true)
    asked.focused = true
    var m = MultiplayerPaneModel(title: "Multiplayer › Nora", state: "paired", stateTone: .tx2, lines: [
      .text("1 earlier question · ↑ to see it", .dim), .asked(asked),
      .text("Nora has until 8:14 to answer", .tx2), .text("asked 8:02 · delivered 8:02 · seen 8:03", .dim),
      .text(MultiplayerPersonPane.cancelHeldLine, .red),
      .signed("✓", "it is on invoices-v2 · see you", sign: .tx2, tone: .tx),
      .draft("", placeholder: "ask Nora", focused: true, cursor: true, marks: [], markTone: .amber),
      .text("Enter alone won’t send a changed text", .dim),
    ], keys: [MPKey(.cmdDelete, "⌘⌫", "cancel question", .cancelQuestion("q2"), keeps: true)], sentence: nil,
       focusOrder: [.asked("q1"), .asked("q2"), .askField], focus: .asked("q2"))
    m.side = MPSide(text: "expires 8:42", tone: .dim)
    let page = MultiplayerSettingsClassic.page(m)
    let g = page.group(.screen)
    let items = g?.items ?? []
    #expect(items.first == .reveal("1 earlier question above.", button: "Show", focus: .asked("q1")))
    guard case let .line(.asked(row))? = items.dropFirst().first else { Issue.record("no asked row"); return }
    #expect(row.word == "Read, 8:02 left" && row.rest == nil)
    #expect(items.contains(.sentence("Nora has until 8:14 to answer.", .tx2)))
    #expect(items.contains(.sentence("Asked at 8:02, delivered at 8:02, seen at 8:03.", .dim)))
    #expect(items.contains(.line(.signed("✓", "it is on invoices-v2 · see you", sign: .tx2, tone: .tx))), "odpowiedź osoby bez zmian")
    let words = items.map { i -> String in
      switch i {
      case let .sentence(t, _), let .reveal(t, _, _): return t
      case let .line(.draft(_, p, _, _, _, _)): return p
      default: return ""
      }
    }.joined(separator: " ")
    for k in ["⌘", "↵", "↑", "↓", "⇥", "esc", "Enter"] { #expect(!words.contains(k), "\(k): \(words)") }
    #expect(g?.side?.text == "Expires in 8:42")
    #expect(MultiplayerSettingsClassic.word(g!.keys[0]) == "Cancel question")
    // Te same pozycje modelu co kolumna: okno zmienia tylko słowa.
    #expect(g?.keys == m.keys && g?.lines == m.lines)
  }

  /// Prośba do agenta: zakres usługi łamany na szerokość kolumny wraca jako całe zdania (z separatorami), zgoda
  /// i odmowa jako przyciski ze słowem.
  @Test func prosbaDoAgentaZakresCalymiZdaniami() {
    var m = MultiplayerPaneModel(title: "Multiplayer › Nora", state: "asks your agent · 1 of 2", stateTone: .tx, lines: [],
                                 keys: [MPKey(.cmdEnter, "⌘↵", "allow", .allowAgent), MPKey(.cmdDelete, "⌘⌫", "decline", .armDecline, keeps: true),
                                        MPKey(.esc, "esc", "later", .later)], sentence: nil, focusOrder: [], focus: .question)
    let scope = "Claude Code types one prompt into plan-friday. It works with that session’s permissions."
    let rows = MultiplayerAgentRequestPane.scopeRows(scope)
    #expect(rows.count > 1)
    m.whole[0] = MultiplayerAgentRequestPane.scopeText(scope)
    for (k, r) in rows.enumerated() {
      if k > 0 { m.joins.insert(m.lines.count) }
      m.lines.append(.text(r, .tx))
    }
    let page = MultiplayerSettingsClassic.page(m)
    #expect(page.group(.screen)?.items == [.sentence(scope, .tx)])
    #expect(page.group(.screen)?.keys.map(MultiplayerSettingsClassic.word) == ["Allow", "Decline", "Later"])
    #expect(MultiplayerSettingsClassic.screenState(page.state) == "Asks your agent (1 of 2)")
    #expect(MultiplayerSettingsClassic.screenState("answered · 7:17") == "Answered at 7:17")
    #expect(MultiplayerSettingsClassic.screenState("asks you") == "Asks you a question")
  }
}
