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
  @Test func kolejnoscStatusWaitingConnectedInviteWeekConnection() {
    let p = on([peer(nora, "nora", "invited-in"), peer(mini, "mini", "active", login: "owner@example.test", same: true)])
    let page = MultiplayerSettingsClassic.page(p.m)
    #expect(!page.screen)
    #expect(page.groups.map(\.part) == [.status, .waiting, .connected, .invite, .week, .connection])
    #expect(page.switchOn == true)
    // Bez niczego do decyzji części Waiting nie ma.
    let calm = on([peer(mini, "mini", "active", login: "owner@example.test", same: true)])
    #expect(MultiplayerSettingsClassic.page(calm.m).groups.map(\.part) == [.status, .connected, .invite, .week, .connection])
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

  /// Wersja drugiej osoby: inna wersja od 1.1.0-beta.2 w górę (także nowsza) to zwykła wartość bez prośby
  /// o aktualizację; druga strona sprzed tej wersji daje bursztyn i „Ask … to update; things may fail.”.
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
    let newer = notes("2.7.0+30")
    #expect(newer.contains(MPClassicNote(.value, "2.7.0 · yours 2.6.1", label: "Version", tone: .tx2)))
    #expect(!newer.contains { $0.text.contains("to update") })
    let old = notes("1.0.0-beta.9+7")
    #expect(old.contains(MPClassicNote(.value, "1.0.0-beta.9 · yours 2.6.1", label: "Version", tone: .amber)))
    #expect(old.contains(MPClassicNote(.text, "Ask Nora to update; things may fail.", tone: .dim)))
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
      #expect(entry.keys == MultiplayerSettingsClassic.buttons(p.m.keys), "\(id)")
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
    #expect(e.state == "waiting for Studio Mac to accept")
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
