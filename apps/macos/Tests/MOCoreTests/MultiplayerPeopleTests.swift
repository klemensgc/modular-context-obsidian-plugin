// Lista „people” w Settings › Multiplayer na atrapach: prawdziwy `MultiplayerPanel` z atrapą usługi (`FakeMPTransport`)
// i atrapą pęku kluczy (`PanelHarness`), pamięć aplikacji w pamięci testu. Podział par na dwie listy, zaproszenie osoby,
// zaproszenie przychodzące z kodami obu stron, przyjęcie tylko `⌘↵` albo klikiem, klikalne odmowa, usunięcie
// i wycofanie zaproszenia, pauza, wersja drugiej strony, 503 `not-saved` z `retry` na każdej trasie, `app-only` bez
// interfejsu, tekst od drugiej osoby jako dane. Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let keyA = String(repeating: "A", count: 43)
private let keyB = String(repeating: "B", count: 43)
private let keyC = String(repeating: "C", count: 43)
private let keyD = String(repeating: "D", count: 43)
private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let mini = "peer_0000000000000003"

private func status(acceptRequests: Bool = true) -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": keyA, "words": "cedar · violin · 27", "acceptRequests": acceptRequests, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]]
}

/// Para drugiej osoby (inny login) albo własny Mac (`same`); `login: nil` = zaproszenie wysłane, bez loginu.
private func peer(_ id: String, _ name: String, _ state: String, login: String? = "nora@example.test", same: Bool = false,
                  version: String? = "1.0.0-beta.5+123", candidate: Bool = false) -> [String: Any] {
  ["peerId": id, "login": login ?? NSNull(), "displayName": name, "address": "https://\(name).example.ts.net:8443",
   "state": state, "keyId": keyB, "words": "maple · river · 47", "candidateKeyId": candidate ? keyC : NSNull(),
   "candidateWords": candidate ? "birch · stone · 08" : NSNull(), "alwaysOpenQuestions": false,
   "createdAt": 1_800_000_000_000, "updatedAt": 1_800_000_000_000, "version": version ?? NSNull(), "role": "person",
   "sameLogin": same]
}

private func harness(_ peers: [[String: Any]], st: [String: Any] = status()) -> PanelHarness {
  let p = PanelHarness(peers: peers, status: st)
  p.on()
  return p
}

private extension PanelHarness {
  var rows: [MPPersonRow] { m.lines.compactMap { if case let .person(r) = $0 { return r } else { return nil } } }
  var macRows: [MPMacRow] { m.lines.compactMap { if case let .mac(r) = $0 { return r } else { return nil } } }
  func row(_ id: String) -> MPPersonRow? { rows.first { $0.peerId == id } }
  var texts: [String] {
    m.lines.compactMap {
      switch $0 {
      case let .sub(t, _, _, _), let .text(t, _), let .warning(t): return t
      case let .labeled(l, v, _, _, _, _): return "\(l) \(v)"
      default: return nil
      }
    }
  }
  func serve(_ peers: [[String: Any]]) { t.replies["GET peers"] = t.json(["ok": true, "peers": peers]) }
  /// Pozycje, które widok rysuje w linii klawiszy (przy zdaniu tylko te obok niego).
  var visibleWords: [String] { m.visibleKeys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
}

@Suite struct MultiplayerPeopleTests {
  // MARK: podział list

  @Test func podzialListPoLoginieIZapamietanymZamiarze() {
    let p = PanelHarness(peers: [peer(mini, "mini", "active", login: "owner@example.test", same: true),
                                 peer(nora, "nora", "active"),
                                 peer(sam, "sam", "invited-out", login: nil)])
    p.memory.set([String: String](), forKey: MultiplayerPeopleLook.intentKey)
    p.on()
    #expect(p.macRows.map(\.peerId) == [mini])
    #expect(p.rows.map(\.peerId) == [nora, sam])                  // bez zapisu zamiaru: „people”
    #expect(p.m.lines.contains(.title("people", right: "questions from people · on", tone: .tx2, focus: .peopleSwitch)))
    // Zamiar „Mac” dla zaproszenia bez loginu: wiersz w „your Macs”.
    let q = PanelHarness(peers: [peer(sam, "sam", "invited-out", login: nil)])
    q.memory.set([sam: "mac"], forKey: MultiplayerPeopleLook.intentKey)
    q.on()
    #expect(q.macRows.map(\.peerId) == [sam])
    #expect(q.rows.isEmpty)
    // Zaproszony jako „Mac” ma cudzy login: w „people” z bursztynową linią; roli własnego Maca nie ma skąd dostać.
    q.serve([peer(sam, "sam", "unconfirmed", login: "sam@example.test")])
    q.panel.poll()
    q.panel.focus(.person(sam))
    #expect(q.macRows.isEmpty)
    #expect(q.m.lines.contains(.warning("not your Tailscale login · now in people")))
  }

  @Test func multiplayerWylaczonyNiePokazujeNiczegoOdOsob() {
    let p = PanelHarness(peers: [peer(nora, "nora", "invited-in")])
    p.panel.opened()
    #expect(p.m.state == "experimental · off")
    #expect(p.rows.isEmpty)
    #expect(!p.m.lines.contains { if case .title("people", _, _, _) = $0 { return true } else { return false } })
    #expect(!p.m.focusOrder.contains(.peopleSwitch))
    #expect(p.t.calls.isEmpty)                                     // panel nie czyta par ani statusu
  }

  // MARK: kroki na drugim Macu przy polach dodawania

  /// Kroki stoją pod polem, gdy jego lista jest pusta albo pole ma fokus; przy Macu i osobie na liście pole bez
  /// fokusu ich nie pokazuje. Fokus idzie drogą klawiatury widoku (`MPKeyEvent.from` → `MultiplayerPanel.key`).
  @Test func krokiPodPolemPrzyPustejLiscieAlboFokusieWPolu() {
    /// Numerowane wiersze pod polem `add a Mac` (do tytułu `people`) i pod polem `add a person` (do końca sekcji).
    func steps(_ m: MultiplayerPaneModel) -> (mac: Int, person: Int) {
      var mac = 0, person = 0, block = 0
      for l in m.lines {
        switch l {
        case .field: block = 1
        case .title("people", _, _, _): block = 0
        case .input(_, _, _, .personField): block = 2
        case let .signed(sign, _, _, _) where !sign.isEmpty: if block == 1 { mac += 1 } else if block == 2 { person += 1 }
        default: break
        }
      }
      return (mac, person)
    }
    let down = MPKeyEvent.from(key: "\u{F701}", characters: "\u{F701}")
    let empty = harness([])
    #expect(steps(empty.m) == (4, 5))
    let p = harness([peer(mini, "mini", "active", login: "owner@example.test", same: true), peer(nora, "nora", "active")])
    #expect(p.m.focus == .title)
    #expect(steps(p.m) == (0, 0))
    for _ in 0..<12 where p.m.focus != .field { p.panel.key(down) }
    #expect(p.m.focus == .field)
    #expect(steps(p.m) == (4, 0))
    for _ in 0..<12 where p.m.focus != .personField { p.panel.key(down) }
    #expect(p.m.focus == .personField)
    #expect(steps(p.m) == (0, 5))
  }

  // MARK: dodanie osoby po adresie

  @Test func dodanieOsobyZNazwaPoTabieIZamiaremOsoby() {
    let p = harness([])
    p.t.replies["POST peers/invite"] = p.t.json(["ok": true, "delivered": true, "peer": peer(nora, "Nora", "invited-out", login: nil)])
    p.panel.focus(.personField)
    #expect(p.texts.contains("share your Mac with them in Tailscale and"))
    #expect(p.keyWords == ["↵ invite", "↑↓ row"])
    p.panel.type("nora-mbp.example")
    #expect(p.m.sentence?.text == "not a Tailscale address · name.tailnet.ts.net:8443")
    #expect(p.m.sentence?.tone == .red)
    p.panel.press(.enter)
    #expect(!p.t.posts.contains("peers/invite"))
    p.panel.type(".ts.net")
    #expect(p.m.sentence == nil)
    #expect(p.rows.last?.state == "not invited yet")
    #expect(p.rows.last?.name == "nora-mbp")
    #expect(p.rows.last?.head.outline == true)
    #expect(p.keyWords == ["↵ invite", "⇥ name"])
    p.panel.press(.tab)
    #expect(p.panel.input.focus == .personName)
    p.panel.type("Nora\u{202E}")                                   // znak zmiany kierunku pisma nie wchodzi
    #expect(p.rows.last?.name == "Nora")
    #expect(p.rows.last?.editing == true)
    p.serve([peer(nora, "Nora", "invited-out", login: nil)])
    p.panel.press(.enter)
    let call = p.t.calls.last { $0.path == "peers/invite" }
    #expect(call?.body["address"] as? String == "https://nora-mbp.example.ts.net:8443")
    #expect(call?.body["displayName"] as? String == "Nora")
    #expect(p.panel.input.personField.isEmpty && p.panel.input.personName.isEmpty)
    #expect((p.memory.object(forKey: MultiplayerPeopleLook.intentKey) as? [String: String])?[nora] == "person")
    #expect((p.memory.object(forKey: MultiplayerPeopleLook.metalKey) as? [String: String])?[nora] == "patina")
    p.panel.focus(.person(nora))
    #expect(p.row(nora)?.state == "invited")
    #expect(p.row(nora)?.dot == true)
    #expect(p.texts.contains("waiting for Nora to accept on their Mac"))
    #expect(p.m.lines.contains(.labeled("your code", "cedar · violin · 27", right: nil, tone: .tx, strong: true)))
    #expect(p.keyWords == ["⌘⌫ cancel invite", "↑↓ person"])
  }

  @Test func zaproszenieMacaZapamietujeZamiarMac() {
    let p = harness([])
    p.t.replies["POST peers/invite"] = p.t.json(["ok": true, "delivered": true, "peer": peer(mini, "mini", "invited-out", login: nil)])
    p.panel.focus(.field)
    p.panel.type("mini.example.ts.net")
    p.serve([peer(mini, "mini", "invited-out", login: nil)])
    p.panel.press(.enter)
    #expect((p.memory.object(forKey: MultiplayerPeopleLook.intentKey) as? [String: String])?[mini] == "mac")
    #expect(p.macRows.map(\.peerId) == [mini])
    #expect(p.rows.isEmpty)
  }

  @Test func zaproszenieNiedoreczoneIRozjechaneZegary() {
    let p = harness([])
    p.t.replies["POST peers/invite"] = p.t.json(["ok": true, "delivered": false, "hint": "unreachable",
                                                 "peer": peer(nora, "Nora", "invited-out", login: nil)])
    p.serve([peer(nora, "Nora", "invited-out", login: nil)])
    p.panel.focus(.personField)
    p.panel.type("nora-mbp.example.ts.net")
    p.panel.press(.enter)
    p.panel.focus(.person(nora))
    #expect(p.row(nora)?.state == "invited · not reached")
    #expect(p.row(nora)?.dimmed == true)
    #expect(p.texts.contains("they get the invite when their Mac wakes"))
    #expect(p.keyWords.first == "⌘⌫ cancel invite")
    // Zmiana stanu pary (tamta osoba przyjęła) kasuje „not reached”.
    p.serve([peer(nora, "Nora", "unconfirmed")])
    p.panel.poll()
    #expect(p.row(nora)?.state == "compare code")
    p.serve([peer(nora, "Nora", "invited-out", login: nil)])
    p.panel.poll()
    #expect(p.row(nora)?.state == "invited")

    let q = harness([])
    q.t.replies["POST peers/invite"] = q.t.json(["ok": true, "delivered": false, "hint": "clock-skew",
                                                 "peer": peer(sam, "Sam", "invited-out", login: nil)])
    q.serve([peer(sam, "Sam", "invited-out", login: nil)])
    q.panel.focus(.personField)
    q.panel.type("sam.example.ts.net")
    q.panel.press(.enter)
    q.panel.focus(.person(sam))
    #expect(q.row(sam)?.state == "clocks differ")
    #expect(q.row(sam)?.tone == .amber)
    #expect(q.texts.contains("set both Macs to automatic time"))
  }

  @Test func odmowyZaproszeniaToJednaLinia() {
    for (code, text, tone) in [("duplicate", "already in people", MPTone.dim), ("no-address", "this Mac has no Tailscale address yet", .amber)] {
      let p = harness([])
      p.t.replies["POST peers/invite"] = .refused(status: 409, code: code)
      p.panel.focus(.personField)
      p.panel.type("nora-mbp.example.ts.net")
      p.panel.press(.enter)
      #expect(p.m.sentence?.text == text)
      #expect(p.m.sentence?.tone == tone)
      #expect(p.panel.input.personField == "nora-mbp.example.ts.net")   // tekst zostaje
    }
  }

  // MARK: zaproszenie przychodzące od innej osoby

  @Test func zaproszeniePrzychodzaceMaOstrzezenieIKodyObuStron() {
    let p = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    p.panel.focus(.person(sam))
    let r = p.row(sam)
    #expect(r?.state == "asks to pair" && r?.tone == .amber)
    #expect(r?.head.outline == true && r?.nameQuiet == true)
    #expect(p.m.lines.contains(.warning("another person · sam@example.test")))
    #expect(p.texts.contains("not your Tailscale login · not your Mac"))
    #expect(p.m.lines.contains(.labeled("their code", "maple · river · 47", right: nil, tone: .tx, strong: true)))
    #expect(p.m.lines.contains(.labeled("your code", "cedar · violin · 27", right: nil, tone: .tx, strong: true)))
    #expect(p.m.lines.contains(.kv(key: "code", value: "cedar · violin · 27", strong: true)))
    #expect(p.texts.contains("paired, they can ask you at once"))
    #expect(p.keyWords == ["⌘↵ codes match · pair", "⌘⌫ decline"])
    #expect(p.m.keys.first { $0.word == "decline" }?.keeps == true)
  }

  @Test func przyjecieTylkoCmdEnterAlboKlikZKeyIdPokazanegoKodu() {
    let p = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true, "delivered": true, "peer": peer(sam, "sam-studio", "active", login: "sam@example.test")])
    p.panel.focus(.person(sam))
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/accept"))
    p.panel.press(.cmdEnter)
    let acc = p.t.calls.last { $0.path == "peers/accept" }
    #expect(acc?.body["peerId"] as? String == sam)
    #expect(acc?.body["keyId"] as? String == keyB)
  }

  /// Sam Enter wysyła zaproszenie (nie daje zaufania) i nie paruje.
  @Test func samEnterZapraszaAleNieParuje() {
    let p = harness([])
    p.t.replies["POST peers/invite"] = p.t.json(["ok": true, "delivered": true, "peer": peer(nora, "Nora", "invited-out", login: nil)])
    p.panel.focus(.personField)
    p.panel.type("nora-mbp.example.ts.net")
    p.serve([peer(nora, "Nora", "invited-out", login: nil)])
    p.panel.press(.enter)
    #expect(p.t.posts.contains("peers/invite"))
    let q = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    q.panel.focus(.person(sam))
    q.panel.press(.enter)
    #expect(!q.t.posts.contains("peers/accept"))
  }

  @Test func przyjecieNiedoreczoneToPairedNotToldYetBezAsk() {
    let p = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true, "delivered": false, "peer": peer(sam, "sam-studio", "active", login: "sam@example.test")])
    p.panel.focus(.person(sam))
    p.serve([peer(sam, "sam-studio", "active", login: "sam@example.test")])
    p.panel.press(.cmdEnter)
    #expect(p.row(sam)?.state == "paired · not told yet")
    #expect(p.texts.contains("their Mac was not reached · it shows you"))
    #expect(p.keyWords == ["space pause", "⌘⌫ remove", "↑↓ person"])
    #expect(p.row(sam)?.head.outline == false)
  }

  @Test func kluczZmienilSieWTrakcieIZapisNieudanyPrzyPrzyjeciu() {
    let p = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    p.t.replies["POST peers/accept"] = .refused(status: 409, code: "key-mismatch")
    p.panel.focus(.person(sam))
    p.panel.press(.cmdEnter)
    #expect(p.m.sentence?.text == "its key changed while you checked")
    #expect(p.m.sentence?.tone == .amber)
    // Widać to, co rysuje widok: obok zdania klikalne `decline` (nie `esc`).
    #expect(p.visibleWords == ["⌘⌫ decline"])
    p.t.replies["POST peers/accept"] = .refused(status: 503, code: "not-saved")
    p.panel.press(.cmdEnter)
    #expect(p.m.sentence?.text == "not saved · nothing changed")
    #expect(p.m.sentence?.tone == .red)
    #expect(p.m.keys.first?.word == "retry")
    #expect(p.visibleWords == ["⌘R retry", "⌘⌫ decline"])
    #expect(MultiplayerPane.lineChars(p.m.sentence?.text, p.m.visibleKeys) <= 50)
    #expect(p.row(sam)?.state == "asks to pair")                  // sukces dopiero po 200
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true, "delivered": true])
    p.panel.press(.cmdR)
    #expect(p.t.posts.filter { $0 == "peers/accept" }.count == 3)
    #expect(p.t.calls.last { $0.path == "peers/accept" }?.body["keyId"] as? String == keyB)
    #expect(p.m.sentence == nil)
  }

  @Test func odmowaZaproszeniaJestPrzyciskiemBezOknaIZdanieGasnie() {
    let p = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    p.t.replies["POST peers/decline"] = p.t.json(["ok": true])
    p.panel.focus(.person(sam))
    p.serve([])
    p.panel.perform(.decline(sam))                                 // klik
    #expect(p.confirms.isEmpty)
    #expect(p.t.posts == ["peers/decline"])
    #expect(p.m.sentence?.text == "invite declined · nothing was shared")
    #expect(p.m.sentence?.tone == .dim)
    #expect(p.visibleWords == ["esc"])                            // wiersz zniknął, fokus na tytule: bez wycofań
    #expect(p.rows.isEmpty)
    #expect(p.laters.first?.0 == 4)
    p.laters.first?.1()
    #expect(p.m.sentence == nil)
  }

  @Test func appOnlyNieMaInterfejsu() {
    let p = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test")])
    p.t.replies["POST peers/accept"] = .refused(status: 403, code: "app-only")
    p.panel.focus(.person(sam))
    p.panel.press(.cmdEnter)
    #expect(p.m.sentence == nil)
  }

  // MARK: osoba na liście: para, wersja, pauza, usunięcie

  @Test func sparowanaOsobaMaCzteryWierszeIWersjeTakaSama() {
    let p = harness([peer(nora, "Nora", "active")])
    p.panel.focus(.person(nora))
    let r = p.row(nora)
    #expect(r?.state == "paired" && r?.detail == "nora@example.test" && r?.head.outline == false)
    #expect(p.m.lines.contains(.labeled("Mac", "Nora.example.ts.net", right: nil, tone: .tx2, strong: false)))
    #expect(p.m.lines.contains(.labeled("code", "maple · river · 47", right: nil, tone: .tx2, strong: false)))
    #expect(p.m.lines.contains(.labeled("version", "1.0.0-beta.5 · same as yours", right: nil, tone: .tx2, strong: false)))
    #expect(p.m.lines.contains(.sub("questions from Nora", right: "on", tone: .tx2, strong: false)))
    #expect(p.keyWords == ["↵ ask", "⇥ ask agent", "space pause", "⌘⌫ remove"])
    #expect(!p.keyWords.contains { $0.contains("allow") || $0.contains("give up") })
  }

  /// Etap 1: wersja drugiej strony to zawsze zwykły wiersz, nigdy bursztyn ani „ask … to update · things may fail”;
  /// zgodność mówi usługa (`needsUpdate`), a wiersz osoby pokazuje wtedy „needs an update” z prośbą o aktualizację.
  @Test func wersjaDrugiejStrony() {
    let v = MultiplayerPane.versionLine
    #expect(v("2.6.1+21", "2.6.1+21") == ("2.6.1 · same as yours", .tx2))
    #expect(v("2.6.1+20", "2.6.1+21") == ("2.6.1 · other build", .tx2))
    #expect(v("2.6.0+20", "2.6.1+21") == ("2.6.0 · yours 2.6.1", .tx2))
    #expect(v("2.7.0+30", "2.6.1+21") == ("2.7.0 · yours 2.6.1", .tx2))
    #expect(v("1.1.0-beta.2+5", "2.6.1+21") == ("1.1.0-beta.2 · yours 2.6.1", .tx2))
    #expect(v("2.7.0-beta.1+3", "2.7.0-beta.3+4") == ("2.7.0-beta.1 · yours beta.3", .tx2))
    #expect(v("2.6.1+21", nil) == ("2.6.1", .tx2))
    #expect(v("1.1.0-beta.1+4", "2.6.1+21") == ("1.1.0-beta.1 · yours 2.6.1", .tx2))
    #expect(v("1.0.0-beta.4+120", "1.0.0-beta.5+123") == ("1.0.0-beta.4 · yours beta.5", .tx2))
    #expect(v("nightly", "2.6.1+21") == ("nightly · yours 2.6.1", .tx2))
    #expect(v(nil, "2.6.1+21") == ("unknown", .tx2))
    // Nigdy bursztyn, dla żadnej pary wersji.
    for a in ["1.0.0-beta.1+1", "1.1.0-beta.1+4", "2.6.1+21", "nightly", ""] {
      for b in ["2.6.1+21", "dev", "1.0.0-beta.5+123"] {
        #expect(v(a, b).1 != .amber, "\(a) / \(b)")
        #expect(v(nil, b).1 != .amber)
      }
    }
    for t in ["1.0.0-beta.5 · same as yours", "1.0.0-beta.4 · yours beta.5", "unknown", "1.1.0-beta.2 · yours 2.6.1"] { #expect(t.count <= 28) }

    let p = harness([peer(nora, "Nora", "active", version: "1.0.0-beta.4+120")])
    p.panel.focus(.person(nora))
    #expect(p.m.lines.contains(.labeled("version", "1.0.0-beta.4 · yours beta.5", right: nil, tone: .tx2, strong: false)))
    #expect(!p.texts.contains { $0.contains("things may fail") || $0.contains("to update") })
    #expect(p.row(nora)?.state == "paired")
    let q = harness([peer(nora, "Nora", "active", version: nil)])
    q.panel.focus(.person(nora))
    #expect(q.m.lines.contains(.labeled("version", "unknown", right: nil, tone: .tx2, strong: false)))
    #expect(!q.texts.contains { $0.contains("things may fail") })
  }

  /// Etap 1: stan pary z usługi w wierszu osoby: rozłączona (`gone`) i para do naprawy z jednym kluczem
  /// `⌘↵ reconnect` (tylko przy `canReconnect`), naprawa w toku bez klucza, potrzebna aktualizacja z `⌘↵ ask to update`
  /// po stronie nowszej i samą linią po stronie starszej. Starsza usługa (bez pól) = zwykły wiersz.
  @Test func stanParyZUslugiWWierszuOsoby() {
    func with(_ kv: [String: Any]) -> PanelHarness {
      var x = peer(nora, "Nora", "active")
      for (k, v) in kv { x[k] = v }
      let p = harness([x])
      p.panel.focus(.person(nora))
      return p
    }
    let gone = with(["gone": true, "canReconnect": true, "protocol": 2, "needsUpdate": NSNull(), "repair": NSNull()])
    #expect(gone.row(nora)?.state == "disconnected")
    #expect(gone.texts.contains("Nora disconnected"))
    #expect(gone.m.keys.first?.action == .reconnect(nora) && gone.keyWords.first == "⌘↵ reconnect")
    #expect(!gone.m.keys.contains { $0.action == .askAgent(nora) })
    let goneOld = with(["gone": true])
    #expect(!goneOld.m.keys.contains { $0.action == .reconnect(nora) }, "bez canReconnect przycisku nie ma")
    let auto = with(["repair": "auto", "canReconnect": true])
    #expect(auto.row(nora)?.state == "reconnecting…")
    #expect(!auto.m.keys.contains { if case .reconnect = $0.action { return true } else { return false } })
    let they = with(["needsUpdate": "they", "protocol": 1])
    #expect(they.row(nora)?.state == "needs an update")
    #expect(they.texts.contains("Nora needs to update modularOS"))
    #expect(they.keyWords.first == "⌘↵ ask to update")
    let you = with(["needsUpdate": "you", "protocol": 3])
    #expect(you.row(nora)?.state == "needs an update")
    #expect(you.texts.contains("update modularOS to keep talking to Nora"))
    #expect(!you.m.keys.contains { if case .askUpdate = $0.action { return true } else { return false } })
    let plain = with([:])
    #expect(plain.row(nora)?.state == "paired")
    #expect(plain.keyWords == ["↵ ask", "⇥ ask agent", "space pause", "⌘⌫ remove"])
  }

  @Test func pauzaSpacjaOdRazuWznowienieTylkoCmdEnterObiePoZapisie() {
    let p = harness([peer(nora, "Nora", "active")])
    p.t.replies["POST peers/pause"] = p.t.json(["ok": true])
    p.t.replies["POST peers/resume"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    p.serve([peer(nora, "Nora", "paused")])
    p.panel.press(.space)
    #expect(p.confirms.isEmpty)
    #expect(p.t.calls.last { $0.path == "peers/pause" }?.body["peerId"] as? String == nora)
    #expect(p.row(nora)?.state == "paused" && p.row(nora)?.dimmed == true)
    #expect(p.m.lines.contains(.sub("questions from Nora", right: "paused", tone: .tx2, strong: false)))
    #expect(p.texts.contains("refused until you resume · pair is kept"))
    #expect(p.keyWords == ["⌘↵ resume", "⌘⌫ remove", "↑↓ person"])
    // Wznowienie podnosi zaufanie: Enter i spacja nic nie wysyłają.
    p.serve([peer(nora, "Nora", "active")])
    p.panel.press(.space)
    p.panel.press(.enter)
    #expect(!p.t.posts.contains("peers/resume"))
    #expect(p.t.posts.filter { $0 == "peers/pause" }.count == 1)
    p.panel.press(.cmdEnter)
    #expect(p.t.posts.filter { $0 == "peers/resume" }.count == 1)
    #expect(p.row(nora)?.state == "paired")
  }

  @Test func usuniecieOsobyPrzyciskiemZOknemSystemowym() {
    let p = harness([peer(nora, "Nora", "active")])
    p.t.replies["POST peers/remove"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    let remove = p.m.keys.first { $0.word == "remove" }
    #expect(remove?.keeps == true && remove?.stroke == .cmdDelete && remove?.side == false)
    p.confirmAnswer = false
    p.panel.perform(.remove(nora))
    #expect(p.confirms == ["Remove Nora?"])
    #expect(p.confirmDetails.last == "Nora’s questions stop reaching this Mac and yours stop reaching Nora. To talk again you pair and compare the codes again.")
    #expect(!p.t.posts.contains("peers/remove"))
    p.confirmAnswer = true
    p.serve([])
    p.panel.press(.cmdDelete)
    #expect(p.t.posts == ["peers/remove"])
    #expect(p.rows.isEmpty)
    #expect(p.panel.input.focus == .title)
  }

  @Test func wycofanieZaproszeniaOsobyZOknem() {
    let p = harness([peer(nora, "Nora", "invited-out", login: nil)])
    p.t.replies["POST peers/remove"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    p.panel.perform(.cancelInvite(nora))
    #expect(p.confirms == ["Cancel the invite to Nora?"])
    #expect(p.t.posts == ["peers/remove"])
  }

  @Test func kluczOsobyZmienionyPotwierdzaTylkoCmdEnter() {
    let p = harness([peer(nora, "Nora", "key-changed", candidate: true)])
    p.t.replies["POST peers/confirm-key"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    #expect(p.row(nora)?.state == "key changed")
    #expect(p.m.lines.contains(.labeled("old", "maple · river · 47", right: "don’t compare", tone: .dim, strong: false, struck: true)))
    #expect(p.m.lines.contains(.labeled("new", "birch · stone · 08", right: "compare this", tone: .tx, strong: true)))
    #expect(p.keyWords == ["⌘↵ confirm new key", "⌘⌫ remove"])
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/confirm-key"))
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "peers/confirm-key" }?.body["keyId"] as? String == keyC)
  }

  @Test func potwierdzenieKluczaTylkoDlaPorownanegoKandydata() {
    let p = harness([peer(nora, "Nora", "key-changed", candidate: true)])
    p.clock = Date(timeIntervalSince1970: 1_800_000_000)
    p.t.replies["POST peers/confirm-key"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    // Człowiek porównuje „birch · stone · 08” (keyC); w tym czasie usługa pokazuje innego kandydata.
    var other = peer(nora, "Nora", "key-changed", candidate: true)
    other["candidateKeyId"] = keyD
    other["candidateWords"] = "flint · otter · 91"
    p.serve([other])
    p.panel.poll()
    #expect(p.m.lines.contains(.labeled("new", "flint · otter · 91", right: "compare this", tone: .tx, strong: true)))
    p.panel.press(.cmdEnter)
    #expect(!p.t.posts.contains("peers/confirm-key"), "podmieniony kandydat nie przechodzi bez ponownego porównania")
    #expect(p.panel.input.refusal == "the new code changed · compare it again")
    // Drugie ⌘↵ po porównaniu nowych słów: wychodzi dokładnie klucz, którego słowa są teraz na ekranie.
    p.clock = p.clock!.addingTimeInterval(MultiplayerPanel.candidateQuiet + 0.5)
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.filter { $0.path == "peers/confirm-key" }.map { $0.body["keyId"] as? String } == [keyD])
  }

  @Test func podwojneCmdEnterPoZmianieKandydataNiePrzypinaKlucza() {
    let p = harness([peer(nora, "Nora", "key-changed", candidate: true)])
    var t = Date(timeIntervalSince1970: 1_800_000_000)
    p.clock = t
    p.t.replies["POST peers/confirm-key"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    var other = peer(nora, "Nora", "key-changed", candidate: true)
    other["candidateKeyId"] = keyD
    other["candidateWords"] = "flint · otter · 91"
    p.serve([other])
    p.panel.poll()
    // Dwa ⌘↵ jedno po drugim zaraz po pokazaniu nowych słów: żadne nie przypina klucza.
    t += 0.2; p.clock = t
    p.panel.press(.cmdEnter)
    t += 0.1; p.clock = t
    p.panel.press(.cmdEnter)
    #expect(!p.t.posts.contains("peers/confirm-key"), "podwójne naciśnięcie nie porównuje słów")
    #expect(p.panel.input.refusal == "the new code changed · compare it again")
    // Ta sama przerwa liczy się od pierwszego ⌘↵, nie tylko od odczytu.
    t += 0.8; p.clock = t
    p.panel.press(.cmdEnter)
    #expect(!p.t.posts.contains("peers/confirm-key"))
    t += 1.1; p.clock = t
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.filter { $0.path == "peers/confirm-key" }.map { $0.body["keyId"] as? String } == [keyD])
  }

  @Test func pauzaPoAktualizacjiMaJednaLinieIZnikaPoWznowieniu() {
    var upd = peer(nora, "Nora", "paused")
    upd["pausedBy"] = "update"
    let p = harness([upd, peer(sam, "Sam", "paused", login: "sam@example.test")])
    p.t.replies["POST peers/resume"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    #expect(p.texts.contains("paused by the update · resume to trust again"))
    for t in ["paused by the update · resume to trust again", "changed outside the app · resume to trust"] { #expect(t.count <= 44) }
    #expect(p.keyWords == ["⌘↵ resume", "⌘⌫ remove", "↑↓ person"])
    // Pauza człowieka nie ma tej linii.
    p.panel.focus(.person(sam))
    #expect(!p.texts.contains { $0.contains("update") || $0.contains("outside the app") })
    // Wznowienie: usługa oddaje parę bez powodu pauzy, linii już nie ma.
    p.panel.focus(.person(nora))
    p.serve([peer(nora, "Nora", "active"), peer(sam, "Sam", "paused", login: "sam@example.test")])
    p.panel.press(.cmdEnter)
    #expect(p.t.posts.filter { $0 == "peers/resume" }.count == 1)
    #expect(!p.texts.contains("paused by the update · resume to trust again"))
    // Stan na dysku niezgodny z pieczęcią: własne zdanie.
    var check = peer(nora, "Nora", "paused")
    check["pausedBy"] = "check"
    p.serve([check])
    p.panel.poll()
    p.panel.focus(.person(nora))
    #expect(p.texts.contains("changed outside the app · resume to trust"))
  }

  @Test func wlasnyMacWstrzymanyPoAktualizacjiDaSieWznowic() {
    var m = peer(mini, "mini", "paused", login: "owner@example.test", same: true)
    m["pausedBy"] = "update"
    m["role"] = "own"
    let p = harness([m])
    p.t.replies["POST peers/resume"] = p.t.json(["ok": true])
    p.panel.focus(.mac(mini))
    #expect(p.macRows.first?.state == "paused")
    #expect(p.texts.contains("paused by the update · resume to trust again"))
    #expect(p.keyWords.first == "⌘↵ resume")
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/resume"), "wznowienie tylko ⌘↵")
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "peers/resume" }?.body["peerId"] as? String == mini)
  }

  @Test func potwierdzenieKluczaBezZmianyKandydataIdzieOdRazu() {
    let p = harness([peer(nora, "Nora", "key-changed", candidate: true)])
    p.t.replies["POST peers/confirm-key"] = p.t.json(["ok": true])
    p.panel.focus(.person(nora))
    p.panel.poll()
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.filter { $0.path == "peers/confirm-key" }.map { $0.body["keyId"] as? String } == [keyC])
  }

  @Test func wylacznikProsbOdOsobToAcceptRequests() {
    let p = harness([peer(nora, "Nora", "active")])
    p.t.replies["POST settings"] = p.t.json(["ok": true])
    p.panel.focus(.peopleSwitch)
    #expect(p.keyWords == ["space turn off", "↑↓ person"])
    p.panel.press(.space)
    #expect(p.t.calls.last { $0.path == "settings" }?.body as? [String: Bool] == ["acceptRequests": false])
    p.t.replies["GET status"] = p.t.json(status(acceptRequests: false))
    p.panel.poll()
    #expect(p.m.lines.contains(.title("people", right: "questions from people · off", tone: .dim, focus: .peopleSwitch)))
    #expect(p.m.lines.contains(.text("no questions or invites get in · pairs kept", .tx2)))
    #expect(p.row(nora)?.dimmed == true)
    #expect(p.keyWords == ["⌘↵ turn on", "↑↓ person"])
    // Włączenie przyjmowania podnosi zaufanie: Enter i spacja nic nie wysyłają.
    p.panel.press(.space)
    p.panel.press(.enter)
    #expect(p.t.posts.filter { $0 == "settings" }.count == 1)
    #expect(!p.t.calls.contains { $0.path == "settings" && $0.body["acceptRequests"] as? Bool == true })
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "settings" }?.body as? [String: Bool] == ["acceptRequests": true])
  }

  /// Przy wyłączonym przyjmowaniu zaproszenie od osoby, które usługa przyjęła przed wyłączeniem, nie pokazuje niczego
  /// od tamtego Maca i nie da się go przyjąć; po włączeniu wraca jako zwykły wiersz z kodami.
  @Test func wylaczonePrzyjmowanieNiePokazujeZaproszeniaOdOsoby() {
    let p = harness([peer(nora, "Nora", "active"), peer(sam, "sam-studio", "invited-in", login: "sam@example.test")],
                    st: status(acceptRequests: false))
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true, "delivered": true])
    #expect(p.rows.map(\.peerId) == [nora])
    #expect(!p.m.focusOrder.contains(.person(sam)))
    #expect(p.m.lines.contains(.text("1 invite waits · turn on to see it", .dim)))
    #expect(p.m.lines.contains(.kv(key: "code", value: "cedar · violin · 27", strong: false)))
    for f in p.m.focusOrder {
      p.panel.focus(f)
      let all = p.m.lines.map { "\($0)" }.joined()
      for s in ["sam-studio", "sam@example.test", "maple · river · 47", "another person", "their code"] where f != .person(nora) {
        #expect(!all.contains(s), "\(f): \(s)")
      }
      #expect(!p.m.keys.contains { if case .accept = $0.action { return true } else { return false } }, "\(f)")
      #expect(!p.m.keys.contains { $0.action == .confirmPair(sam) }, "\(f)")
      if f != .peopleSwitch { p.panel.press(.cmdEnter) }
    }
    p.panel.perform(.accept(sam))                                  // także klik spoza linii
    #expect(!p.t.posts.contains("peers/accept"))
    let q = harness([peer(sam, "s1", "invited-in", login: "sam@example.test"), peer(mini, "s2", "invited-in", login: "sam@example.test")],
                    st: status(acceptRequests: false))
    #expect(q.m.lines.contains(.text("2 invites wait · turn on to see them", .dim)))
    #expect(q.rows.isEmpty)
    // Po włączeniu przyjmowania zaproszenie wraca z ostrzeżeniem i kodami obu stron.
    q.t.replies["GET status"] = q.t.json(status())
    q.panel.poll()
    q.panel.focus(.person(sam))
    #expect(q.row(sam)?.state == "asks to pair")
    #expect(q.keyWords == ["⌘↵ codes match · pair", "⌘⌫ decline"])
  }

  /// Na żadnym ekranie osoby Enter ani spacja nie są klawiszem przyjęcia pary, potwierdzenia kodu albo klucza,
  /// wznowienia ani włączenia przyjmowania; te stoją tylko pod `⌘↵` (i jako przycisk).
  @Test func enterISpacjaNiePodnoszaZaufaniaNaZadnymEkranieOsoby() {
    func raises(_ a: MPAction) -> Bool {
      switch a {
      case .accept, .confirmPair, .confirmKey, .resume, .acceptRequests(true): return true
      default: return false
      }
    }
    for accept in [true, false] {
      for st in ["invited-out", "invited-in", "unconfirmed", "active", "paused", "key-changed"] {
        let p = harness([peer(nora, "Nora", st, login: st == "invited-out" ? nil : "nora@example.test", candidate: true)],
                        st: status(acceptRequests: accept))
        for f in p.m.focusOrder where f != .personField && f != .personName {
          p.panel.focus(f)
          for k in p.m.keys where raises(k.action) { #expect(k.stroke == .cmdEnter, "\(st) \(f): \(k.word)") }
        }
      }
    }
  }

  // MARK: 503 not-saved na każdej trasie osoby

  @Test func kazdaZmianaOsobyBezZapisuDajeBladIRetry() {
    let cases: [(state: String, route: String, act: MPAction, focus: MPFocus?)] = [
      ("active", "peers/pause", .pause(nora), nil),
      ("paused", "peers/resume", .resume(nora), nil),
      ("active", "peers/remove", .remove(nora), nil),
      ("invited-in", "peers/decline", .decline(nora), nil),
      ("invited-in", "peers/accept", .accept(nora), nil),
      ("unconfirmed", "peers/confirm", .confirmPair(nora), nil),
      ("key-changed", "peers/confirm-key", .confirmKey(nora), nil),
      ("invited-out", "peers/remove", .cancelInvite(nora), nil),
      ("active", "settings", .acceptRequests(false), .peopleSwitch),
      ("active", "peers/invite", .invitePerson, .personField),
    ]
    for c in cases {
      let p = harness([peer(nora, "Nora", c.state, login: c.state == "invited-out" ? nil : "nora@example.test", candidate: true)])
      p.t.replies["POST \(c.route)"] = .refused(status: 503, code: "not-saved")
      p.panel.focus(c.focus ?? .person(nora))
      if c.act == .invitePerson { p.panel.type("sam.example.ts.net") }
      let before = p.row(nora)?.state
      p.panel.perform(c.act)
      // Obok `retry` i `cancel invite` pełne zdanie się nie mieści, więc zostaje jego pierwszy człon.
      let text = c.state == "invited-out" ? "not saved" : "not saved · nothing changed"
      #expect(p.m.sentence?.text == text, "\(c.route)")
      #expect(p.m.sentence?.tone == .red, "\(c.route)")
      #expect(p.m.keys.first?.word == "retry", "\(c.route)")
      #expect(p.visibleWords.first == "⌘R retry", "\(c.route)")
      for k in p.m.keys where k.withdraws { #expect(p.m.visibleKeys.contains(k), "\(c.route): \(k.word)") }
      #expect(MultiplayerPane.lineChars(p.m.sentence?.text, p.m.visibleKeys) <= 50, "\(c.route): \(p.visibleWords)")
      #expect(p.row(nora)?.state == before, "\(c.route)")
      if c.act == .invitePerson { #expect(p.panel.input.personField == "sam.example.ts.net") }
      p.panel.perform(.retry)
      #expect(p.t.posts.filter { $0 == c.route }.count == 2, "\(c.route)")
    }
  }

  /// `retry` po 503 należy do wiersza, na którym padł gest: fokus na innej osobie (klik, ↑↓) albo powrót na ten sam
  /// wiersz go zdejmuje, a `⌘R` i klik `retry` nie wysyłają już zmiany pary.
  @Test func retryPodniesieniaZostajePrzyWierszuGestu() {
    let cases: [(state: String, route: String, act: MPAction)] = [
      ("invited-in", "peers/accept", .accept(sam)),
      ("key-changed", "peers/confirm-key", .confirmKey(sam)),
      ("paused", "peers/resume", .resume(sam)),
    ]
    for c in cases {
      let p = harness([peer(nora, "Nora", "active"), peer(sam, "sam-studio", c.state, login: "sam@example.test", candidate: true)])
      p.t.replies["POST \(c.route)"] = .refused(status: 503, code: "not-saved")
      p.panel.focus(.person(sam))
      p.panel.perform(c.act)
      #expect(p.m.keys.first?.word == "retry", "\(c.route)")
      p.panel.focus(.person(nora))
      #expect(p.m.sentence == nil, "\(c.route)")
      #expect(!p.keyWords.contains { $0.contains("retry") }, "\(c.route)")
      #expect(!p.m.keys.contains { $0.action == .retry }, "\(c.route)")
      p.panel.press(.cmdR)
      p.panel.perform(.retry)
      #expect(p.t.posts.filter { $0 == c.route }.count == 1, "\(c.route)")
      p.panel.focus(.person(sam))
      #expect(!p.keyWords.contains { $0.contains("retry") }, "\(c.route)")
      p.panel.perform(.retry)
      #expect(p.t.posts.filter { $0 == c.route }.count == 1, "\(c.route)")
    }
    // ↑↓ zdejmuje `retry` tak samo jak klik w inny wiersz.
    let q = harness([peer(sam, "sam-studio", "invited-in", login: "sam@example.test"), peer(nora, "Nora", "active")])
    q.t.replies["POST peers/accept"] = .refused(status: 503, code: "not-saved")
    q.panel.focus(.person(sam))
    q.panel.press(.cmdEnter)
    q.panel.press(.down)
    #expect(q.panel.input.focus == .person(nora))
    #expect(!q.keyWords.contains { $0.contains("retry") })
    q.panel.press(.cmdR)
    #expect(q.t.posts.filter { $0 == "peers/accept" }.count == 1)
    // Esc zdejmuje zdanie razem z `retry`.
    q.panel.press(.up)
    q.panel.press(.cmdEnter)
    #expect(q.m.keys.first?.word == "retry")
    q.panel.press(.esc)
    q.panel.perform(.retry)
    #expect(q.t.posts.filter { $0 == "peers/accept" }.count == 2)
  }

  // MARK: tekst od drugiej osoby, linia klawiszy, pamięć po restarcie

  @Test func tekstOdOsobyBezZnakowSterujacychIZmianyKierunku() {
    let bad = "Sam\u{202E}evil\u{0007}\n\u{2066}x\u{E0041}\u{200F}"
    #expect(MultiplayerPane.clean(bad) == "Samevil x")
    var b = peer(sam, bad, "invited-in", login: "sam\u{202E}@example.test")
    b["address"] = "https://sam.example.ts.net:8443"
    let p = harness([b])
    p.panel.focus(.person(sam))
    #expect(p.row(sam)?.name == "Samevil x")
    #expect(p.m.lines.contains(.warning("another person · sam@example.test")))
    let all = p.m.lines.map { "\($0)" }.joined()
    for u in ["\u{202E}", "\u{0007}", "\u{2066}", "\u{200F}"] { #expect(!all.contains(u)) }
  }

  @Test func kazdaLiniaKlawiszyOsobyMiesciSieW50Znakach() {
    let long = "a-long-person-name-24ch"
    for st in ["invited-out", "invited-in", "unconfirmed", "active", "paused", "key-changed"] {
      let p = harness([peer(nora, long, st, login: st == "invited-out" ? nil : "nora@example.test", candidate: true)])
      p.panel.focus(.person(nora))
      let chars = p.m.keys.map { $0.label.count + 1 + $0.word.count }.reduce(0, +)
      let len = chars + max(0, p.m.keys.count - 1) * 3
      // Sparowana osoba ma dwa działania (`↵ ask`, `⇥ ask … agent`): ta linia jest liczona w punktach kroju 11 pt
      // (0,6 em na znak) i 16 pt między pozycjami, jak w pomiarze makiet; reszta zostaje przy 50 znakach.
      if st == "active" { #expect(Double(chars) * 6.6 + Double(p.m.keys.count - 1) * 16 <= 332, "\(st): \(p.keyWords)") }
      else { #expect(len <= 50, "\(st): \(p.keyWords)") }
      for k in p.m.keys where ["decline", "remove", "cancel invite"].contains(k.word) { #expect(k.keeps && !k.side, "\(st)") }
    }
    for f in [MPFocus.peopleSwitch, .personField] {
      let p = harness([peer(nora, long, "active")])
      p.panel.focus(f)
      let len = p.m.keys.map { $0.label.count + 1 + $0.word.count }.reduce(0, +) + max(0, p.m.keys.count - 1) * 3
      #expect(len <= 50)
    }
    #expect("not a Tailscale address · name.tailnet.ts.net:8443".count <= 50)
    // Wiersz pod wierszem: najwyżej 41 znaków (etykieta w kolumnie liczy się jako 12).
    // Wiersz pod wierszem (wcięty 30 pt): najwyżej 40 znaków; zdania z długim imieniem tracą imię.
    for st in ["invited-out", "invited-in", "unconfirmed", "active", "paused", "key-changed"] {
      let p = harness([peer(nora, long, st, login: st == "invited-out" ? nil : "nora@example.test", version: "1.0.0-beta.4", candidate: true)])
      p.panel.focus(.person(nora))
      for l in p.m.lines {
        if case let .sub(t, right, _, _) = l { #expect(t.count + (right.map { $0.count + 1 } ?? 0) <= 40, "\(st): \(t)") }
      }
    }
    #expect("no questions or invites get in · pairs kept".count <= 44)    // wiersz treści (bez wcięcia)
  }

  @Test func barwaGlowyIZamiarPrzetrwajaRestartPanelu() {
    let p = harness([peer(nora, "Nora", "active"), peer(sam, "Sam", "invited-in", login: "sam@example.test")])
    let metals = p.memory.object(forKey: MultiplayerPeopleLook.metalKey) as? [String: String]
    #expect(metals == [nora: "patina", sam: "amethyst"])
    #expect(p.row(sam)?.head.metal == "amethyst")
    // Nowy obiekt panelu na tej samej pamięci: te same barwy (wiersze wyglądają tak samo).
    let q = PanelHarness(peers: [peer(nora, "Nora", "active"), peer(sam, "Sam", "invited-in", login: "sam@example.test")],
                         status: status())
    q.memory.set(metals, forKey: MultiplayerPeopleLook.metalKey)
    q.on()
    #expect(q.rows == p.rows)
    // Usunięta para: jej wpis znika z pamięci.
    q.serve([peer(nora, "Nora", "active")])
    q.panel.poll()
    #expect(q.memory.object(forKey: MultiplayerPeopleLook.metalKey) as? [String: String] == [nora: "patina"])
    #expect(MultiplayerPeopleLook.next(used: [nora: "patina"]) == "amethyst")
  }

  /// Ekran osoby otwarty myszą ma wyjście `esc back` w linii klawiszy; przycisk tej pozycji woła `press(.esc)`
  /// (ta sama trasa co klawisz) i wraca do listy z fokusem na wierszu osoby.
  @Test func ekranOsobyOtwartyKlikiemWracaPrzyciskiemEsc() throws {
    let p = harness([peer(nora, "Nora", "active")])
    p.panel.focus(.person(nora))
    let open = try #require(p.m.keys.first { $0.stroke == .enter })
    p.panel.perform(open.action)
    #expect(p.panel.openPersonId == nora)
    let back = try #require(p.m.keys.first { $0.stroke == .esc })
    #expect(back.action == .leavePerson && back.word == "back")
    p.panel.press(.esc)
    #expect(p.panel.openPersonId == nil)
    #expect(p.panel.input.focus == .person(nora))
  }
}
