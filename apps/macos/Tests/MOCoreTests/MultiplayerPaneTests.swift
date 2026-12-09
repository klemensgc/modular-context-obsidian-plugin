// Settings › Multiplayer na atrapach: model panelu dla każdego stanu, linia klawiszy (akcje niszczące zawsze
// wypisane i klikalne, Enter nie nadaje roli ani nie resetuje klucza), logika panelu z atrapą usługi i atrapą pęku
// kluczy, mapowanie odmów 409/403 na jedną linię, niezmiennik „bez flagi i bez gestu tylko enabled:false” oraz
// strażnik źródłowy strony tablicy. Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()

/// Atrapa usługi: odpowiedzi po ścieżce, zapis każdego wywołania (metoda, ścieżka, ciało).
final class FakeMPTransport: MultiplayerTransport {
  var replies: [String: MultiplayerCallResult] = [:]
  var calls: [(method: String, path: String, body: [String: Any])] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    calls.append((method, path, b))
    done(replies["\(method) \(path)"] ?? .refused(status: 404, code: "not found"))
  }
  var posts: [String] { calls.filter { $0.method == "POST" }.map(\.path) }
  func json(_ o: Any) -> MultiplayerCallResult { .ok(try! JSONSerialization.data(withJSONObject: o)) }
}

private let keyA = String(repeating: "A", count: 43)
private let keyB = String(repeating: "B", count: 43)
private let keyC = String(repeating: "C", count: 43)

private func statusBody(gate: String = "listening", ownControl: Bool = false) -> [String: Any] {
  ["ok": true, "enabled": true, "listening": gate == "listening", "gate": gate,
   "selfAddress": "https://laptop.example.ts.net:8443", "keyId": keyA, "words": "leaf · clay · 12",
   "acceptRequests": true, "reviewAnswers": false, "ownControl": ownControl, "selfLogin": "owner@example.test",
   "counts": ["peers": 1, "inbox": 0, "outbox": 0]]
}

private func peerBody(_ state: String, role: String = "person", sameLogin: Bool = true, candidate: Bool = false) -> [String: Any] {
  ["peerId": "peer_0000000000000001", "login": sameLogin ? "owner@example.test" : "someone@example.test",
   "displayName": "mini", "address": "https://mini.example.ts.net:8443", "state": state, "keyId": keyB,
   "words": "gecko · bundle · 34", "candidateKeyId": candidate ? keyC : NSNull(),
   "candidateWords": candidate ? "otter · maple · 07" : NSNull(), "alwaysOpenQuestions": false,
   "createdAt": 1_800_000_000_000, "updatedAt": 1_800_000_000_000, "role": role, "sameLogin": sameLogin]
}

private let peerId = "peer_0000000000000001"

/// Panel na prawdziwym `MultiplayerController` z atrapą pęku kluczy (`MPHarness`) i atrapą usługi.
final class PanelHarness {
  let h = MPHarness()
  let t = FakeMPTransport()
  var copied: [String] = []
  var confirms: [String] = []
  var confirmAnswer = true
  var confirmDetails: [String] = []
  /// Pamięć aplikacji (zamiar zaproszenia, barwy głów) w pamięci testu.
  let memory = PamiecFlag()
  var selfVersion: String? = "1.0.0-beta.5+123"
  /// Odłożone wywołania `later` (zdanie, które gaśnie samo): test woła je ręcznie.
  var laters: [(TimeInterval, () -> Void)] = []
  /// Zegar panelu; nil = czas rzeczywisty.
  var clock: Date?
  lazy var panel: MultiplayerPanel = MultiplayerPanel(
    controller: h.c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"),
    thisMac: "laptop", copy: { [unowned self] in copied.append($0) },
    confirm: { [unowned self] title, detail, _, done in confirms.append(title); confirmDetails.append(detail); done(confirmAnswer) },
    memory: memory, selfVersion: selfVersion, later: { [unowned self] t, f in laters.append((t, f)) },
    now: { [unowned self] in clock ?? Date() })

  init(peers: [[String: Any]] = [], status: [String: Any]? = statusBody()) {
    if let status { t.replies["GET status"] = t.json(status) }
    t.replies["GET peers"] = t.json(["ok": true, "peers": peers])
  }

  /// Włączony przełącznik (gest w panelu) i otwarta sekcja.
  func on() {
    h.hello()
    panel.opened()
    panel.perform(.turnOn)
  }
  var m: MultiplayerPaneModel { panel.model }
  var keyWords: [String] { m.keys.map { "\($0.label) \($0.word)" } }
}

@Suite struct MultiplayerPaneTests {
  // MARK: stany wiersza tytułu

  @Test func domyslnieWylaczonyZKomendaDoSkopiowania() {
    let p = PanelHarness()
    p.panel.opened()
    #expect(p.m.state == "experimental · off")
    #expect(p.m.lines.contains(.command("tailscale serve --bg --https=8443 http://127.0.0.1:47825")))
    #expect(p.keyWords == ["space turn on", "⌘C copy command"])
    p.panel.press(.cmdC)
    #expect(p.copied == ["tailscale serve --bg --https=8443 http://127.0.0.1:47825"])
    // Otwarcie panelu tylko czyta: nic nie powstaje w pęku i nie ma zapytań do usługi.
    #expect(p.h.store.ops.isEmpty)
    #expect(p.t.calls.isEmpty)
  }

  @Test func pierwszyGestTworzyKluczIWlaczaPotemSluchaIPokazujeTenMac() {
    let p = PanelHarness()
    p.on()
    #expect(p.h.generated == 1)
    #expect(p.h.store.ops == ["replace:identity-v1", "replace:switch-v1"])
    #expect(p.h.keys.count == 1)
    #expect(p.h.states.last?["enabled"] as? Bool == true)
    #expect(p.m.state == "on · listening")
    #expect(p.m.lines.contains(.address(key: "address", value: "laptop.example.ts.net:8443")))
    #expect(p.m.lines.contains(.kv(key: "login", value: "owner@example.test", strong: false)))
    #expect(p.m.lines.contains(.kv(key: "code", value: "leaf · clay · 12", strong: false)))
    // Pusta lista Maków: komenda zostaje widoczna.
    #expect(p.m.lines.contains { if case .command = $0 { return true } else { return false } })
    #expect(p.t.calls.allSatisfy { $0.method == "GET" })
  }

  @Test func stanyBramkiKluczaIUslugi() {
    func state(_ i: MultiplayerPaneInput) -> (String, MPTone) { let m = MultiplayerPane.make(i); return (m.state, m.stateTone) }
    let cmd = MultiplayerPane.command("tailscale")
    let rec = MultiplayerIdentityRecord(jwk: MPVector.key, createdAt: 1)
    let on = MultiplayerVaultState.ready(rec, MultiplayerSwitchRecord(enabled: true, keyId: MPVector.key.keyId))
    let st = { (g: String) in MultiplayerStatus(enabled: true, listening: g == "listening", gate: g) }
    #expect(state(.init(vault: .empty, command: cmd, thisMac: "m")) == ("experimental · off", .dim))
    #expect(state(.init(vault: .keyOnly(keyId: "k"), command: cmd, thisMac: "m")) == ("experimental · off", .dim))
    #expect(state(.init(vault: on, status: st("no-address"), command: cmd, thisMac: "m")) == ("on · no address", .amber))
    #expect(state(.init(vault: on, status: st("port-busy"), command: cmd, thisMac: "m")) == ("on · port 47825 is busy", .red))
    #expect(state(.init(vault: on, status: st("no-port"), command: cmd, thisMac: "m")) == ("on · port 47825 is busy", .red))
    #expect(state(.init(vault: on, command: cmd, thisMac: "m")) == ("on · starting", .dim))
    #expect(state(.init(vault: .unreadable, command: cmd, thisMac: "m")) == ("off · key unreadable", .amber))
    #expect(state(.init(vault: .missing, command: cmd, thisMac: "m")) == ("off · key missing", .amber))
    #expect(state(.init(vault: .empty, command: cmd, thisMac: "m", saveFailed: true)) == ("off · key not saved", .amber))
    #expect(state(.init(vault: on, gate: .deny("ad-hoc"), command: cmd, thisMac: "m")) == ("off · copy not verified", .amber))
    #expect(state(.init(vault: on, serviceTooOld: true, command: cmd, thisMac: "m")) == ("off · service too old", .amber))
    #expect(state(.init(vault: .unreadable, command: cmd, thisMac: "m", resetArmed: true)) == ("reset key?", .amber))
    // Zielonej barwy stanu nie ma (zmiana 11): żaden ton poza tx/tx2/dim/amber/red/copper nie istnieje.
    #expect(Set(["tx", "tx2", "dim", "amber", "red", "copper"]) == Set([MPTone.tx, .tx2, .dim, .amber, .red, .copper].map(\.rawValue)))
  }

  // MARK: klucz: try again, reset key… (klikalny, ⌘⌫ obok), potwierdzenie bez Entera

  @Test func kluczNieczytelnyResetUzbrajaIPotwierdzaTylkoCmdEnter() {
    let p = PanelHarness()
    p.h.store.items["switch-v1"] = Data(#"{"v":1,"enabled":true,"keyId":"x"}"#.utf8)
    p.h.store.locked = ["identity-v1"]
    p.panel.opened()
    #expect(p.m.state == "off · key unreadable")
    let reset = p.m.keys.first { $0.word == "reset key…" }
    #expect(reset?.keeps == true && reset?.stroke == .cmdDelete)
    p.panel.press(.cmdR)
    #expect(p.h.generated == 0)                                    // try again niczego nie tworzy
    p.panel.press(.cmdDelete)
    #expect(p.m.state == "reset key?")
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(p.h.generated == 0)                                    // ani Enter, ani spacja nie resetują
    p.panel.press(.esc)
    #expect(p.m.state == "off · key unreadable")
    p.panel.perform(.armReset)                                     // klik w „reset key…”
    p.h.store.locked = []
    p.panel.perform(.confirmReset)                                 // klik w „reset key” (= ⌘↵)
    #expect(p.h.generated == 1)
    #expect(p.panel.input.newKey)
  }

  @Test func kluczBrakujacyNicNieTworzyAniPrzyOtwarciuAniPrzyWlaczeniu() {
    let p = PanelHarness()
    p.h.store.items["switch-v1"] = try! JSONEncoder().encode(MultiplayerSwitchRecord(enabled: true, keyId: "gone"))
    p.h.hello()
    p.panel.opened()
    p.panel.perform(.turnOn)
    #expect(p.m.state == "off · key missing")
    #expect(p.h.generated == 0)
    #expect(p.h.keys.isEmpty)
    #expect(p.h.states.allSatisfy { $0["enabled"] as? Bool == false })
  }

  // MARK: dodanie Maca po adresie

  @Test func adresNormalizowanyJakSanitizeAddress() {
    #expect(MultiplayerPane.normalizeAddress("mini.example.ts.net") == "https://mini.example.ts.net:8443")
    #expect(MultiplayerPane.normalizeAddress("https://Mini.example.ts.net:8443/") == "https://mini.example.ts.net:8443")
    #expect(MultiplayerPane.normalizeAddress("mini.example.ts.net:9000") == "https://mini.example.ts.net:9000")
    #expect(MultiplayerPane.normalizeAddress("http://mini.example.ts.net") == nil)
    #expect(MultiplayerPane.normalizeAddress("mini.example.com") == nil)
    #expect(MultiplayerPane.normalizeAddress("mini.example.ts.net/path") == nil)
    #expect(MultiplayerPane.normalizeAddress("user@mini.example.ts.net") == nil)
    #expect(MultiplayerPane.normalizeAddress("mini.example.ts.net:443") == nil)
    #expect(MultiplayerPane.suggestedName("https://mini.example.ts.net:8443") == "mini")
  }

  @Test func zaproszenieIdzieZNazwaZAdresuIZlyAdresToJednaLinia() {
    let p = PanelHarness()
    p.t.replies["POST peers/invite"] = p.t.json(["ok": true, "delivered": true, "peer": peerBody("invited-out")])
    p.on()
    p.panel.focus(.field)
    p.panel.type("mini.example")
    #expect(p.m.sentence?.text == "not a Tailscale address · name.tailnet.ts.net:8443")
    p.panel.press(.enter)
    #expect(!p.t.posts.contains("peers/invite"))
    p.panel.type(".ts.net")
    #expect(p.m.sentence == nil)
    p.panel.press(.enter)
    let call = p.t.calls.last { $0.path == "peers/invite" }
    #expect(call?.body["address"] as? String == "https://mini.example.ts.net:8443")
    #expect(call?.body["displayName"] as? String == "mini")
    #expect(p.panel.input.field.isEmpty)
  }

  @Test func odmowyUslugiToJednaLinia() {
    #expect(MultiplayerPane.refusalText(status: 409, code: "own-needs-stage-2")?.0 == "this Mac’s key is not in the Keychain yet")
    #expect(MultiplayerPane.refusalText(status: 409, code: "not-own-login")?.0 == "can’t confirm both Macs use your login")
    #expect(MultiplayerPane.refusalText(status: 409, code: "key-mismatch")?.0 == "its key changed while you checked")
    #expect(MultiplayerPane.refusalText(status: 409, code: "bad-state", name: "laptop")?.0 == "finish pairing with laptop first")
    #expect(MultiplayerPane.refusalText(status: 409, code: "no-address")?.0 == "this Mac has no Tailscale address yet")
    #expect(MultiplayerPane.refusalText(status: 409, code: "duplicate")?.0 == "already in your Macs")
    #expect(MultiplayerPane.refusalText(status: 403, code: "app-only") == nil)
    #expect(MultiplayerPane.refusalText(status: 403, code: "agent-caller") == nil)
    #expect(MultiplayerPane.refusalText(status: nil, code: nil)?.0 == "the service didn’t answer · try again")
    for (s, c) in [(409, "own-needs-stage-2"), (409, "not-own-login"), (409, "key-mismatch"), (409, "no-address")] {
      #expect((MultiplayerPane.refusalText(status: s, code: c, name: "a-long-mac-name-18")?.0.count ?? 0) <= 44)
    }
  }

  // MARK: przychodzące zaproszenie

  /// Twój drugi Mac otworzył link z tego Maca: „connect” jak przy osobie, bez kroku porównania kodu (kod w szczegółach);
  /// zgoda nadal tylko z kliknięcia albo ⌘↵, nigdy z samego Enter.
  @Test func wlasnyMacZLinkuToConnectBezPorownaniaKodu() {
    var body = peerBody("invited-in")
    body["viaLink"] = true
    let p = PanelHarness(peers: [body])
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.keyWords == ["⌘↵ connect", "⌘⌫ decline"])
    #expect(!p.m.lines.contains { if case let .sub(t, _, _, _) = $0 { return t.contains("must") || t.contains("differs") } else { return false } })
    p.panel.press(.enter)
    #expect(!p.t.posts.contains("peers/accept"))
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "peers/accept" }?.body["keyId"] as? String == keyB)
  }

  @Test func przyjecieWysylaKeyIdPokazanychSlowAOdmowaJestPrzyciskiem() {
    let p = PanelHarness(peers: [peerBody("invited-in")])
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true])
    p.t.replies["POST peers/decline"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.keyWords == ["⌘↵ code matches · pair", "⌘⌫ decline"])
    #expect(p.m.keys.first { $0.word == "decline" }?.keeps == true)
    #expect(p.m.lines.contains(.sub("gecko · bundle · 34", right: nil, tone: .tx, strong: true)))
    p.panel.press(.enter)                                          // sam Enter nie paruje
    #expect(!p.t.posts.contains("peers/accept"))
    p.panel.press(.cmdEnter)
    let acc = p.t.calls.last { $0.path == "peers/accept" }
    #expect(acc?.body["keyId"] as? String == keyB)
    p.panel.perform(.decline(peerId))
    #expect(p.t.posts.contains("peers/decline"))
  }

  @Test func zaproszenieZInnegoLoginuStoiWLiscieOsobZDwomaKodami() {
    // Wiersz innego loginu nie należy do „your Macs”: fokus Maca na nim nie staje, stoi w „people” (`MultiplayerPeopleTests`).
    let p = PanelHarness(peers: [peerBody("invited-in", sameLogin: false)])
    p.t.replies["POST peers/accept"] = p.t.json(["ok": true, "delivered": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.panel.input.focus == .title)
    p.panel.focus(.person(peerId))
    #expect(p.keyWords == ["⌘↵ codes match · pair", "⌘⌫ decline"])
    #expect(!p.m.lines.contains(.sub("people aren’t available in this version", right: nil, tone: .dim, strong: false)))
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/accept"))
    p.panel.perform(.accept(peerId))                               // klik w „codes match · pair”
    #expect(p.t.calls.last { $0.path == "peers/accept" }?.body["keyId"] as? String == keyB)
  }

  // MARK: rola „takes prompts from” i przełącznik ownControl

  @Test func spacjaTylkoUzbrajaCmdEnterNadajeZKeyIdSlowEnterNic() {
    let p = PanelHarness(peers: [peerBody("active")])
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.m.lines.contains(.sub("this Mac takes prompts from mini", right: "off", tone: .tx2, strong: false)))
    #expect(p.keyWords == ["space allow prompts", "⌘⌫ remove", "⌘G give up"])
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/own"))
    #expect(p.panel.input.roleArmed == peerId)
    #expect(p.keyWords == ["⌘↵ allow mini", "esc cancel"])
    #expect(p.m.lines.contains(.sub("check this whole code on mini first", right: nil, tone: .tx2, strong: false)))
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/own"))                      // Enter i spacja niczego nie nadają
    p.panel.press(.cmdEnter)
    let own = p.t.calls.last { $0.path == "peers/own" }
    #expect(own?.body["on"] as? Bool == true)
    #expect(own?.body["keyId"] as? String == keyB)
    #expect(p.panel.input.roleArmed == nil)
  }

  /// Wiersze-gesty roli: wiersz `allow prompts from mini…` tylko uzbraja; zatwierdzenie to osobny wiersz, który stoi
  /// dopiero po uzbrojeniu i niżej niż wiersz uzbrajający; klik w zatwierdzenie bez uzbrojenia niczego nie nadaje.
  @Test func wierszAllowPromptsTylkoUzbrajaZatwierdzenieOsobnymWierszemNizej() {
    func actions(_ m: MultiplayerPaneModel) -> [(Int, MPAction)] {
      m.lines.enumerated().compactMap { i, l in if case let .action(_, _, a) = l { return (i, a) } else { return nil } }
    }
    let p = PanelHarness(peers: [peerBody("active")])
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    let before = actions(p.m)
    #expect(before.map { $0.1 } == [.armRole(peerId)])
    p.panel.perform(.grantRole(peerId))                                // klik w zatwierdzenie bez uzbrojenia
    #expect(!p.t.posts.contains("peers/own"))
    p.panel.perform(before[0].1)                                        // klik w wiersz uzbrajający
    #expect(!p.t.posts.contains("peers/own"))
    #expect(p.panel.input.roleArmed == peerId)
    let armed = actions(p.m)
    #expect(armed.map { $0.1 } == [.grantRole(peerId)])
    #expect(armed[0].0 > before[0].0 + 1, "zatwierdzenie nie stoi w miejscu wiersza uzbrajającego")
    p.panel.perform(armed[0].1)
    let own = p.t.calls.filter { $0.path == "peers/own" }
    #expect(own.count == 1 && own.first?.body["on"] as? Bool == true && own.first?.body["keyId"] as? String == keyB)
    #expect(p.panel.input.roleArmed == nil)
  }

  @Test func zdjecieRoliIWylaczenieDzialajaOdRazu() {
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: true))
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.t.replies["POST settings"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.m.lines.contains(.mac(MPMacRow(peerId: peerId, name: "mini", host: "mini.example.ts.net", state: "sends prompts here",
                                             tone: .tx, focused: true, dimmed: false))))
    p.panel.press(.space)
    let drop = p.t.calls.last { $0.path == "peers/own" }
    #expect(drop?.body["on"] as? Bool == false)
    #expect(drop?.body["keyId"] == nil)
    p.panel.focus(.ownControl)
    #expect(p.keyWords.first == "space turn off")
    p.panel.press(.space)
    #expect(p.t.calls.last { $0.path == "settings" }?.body["ownControl"] as? Bool == false)
  }

  @Test func pozycjePoboczneStojaPoPrawejAUsuwanieNie() {
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: true))
    p.on()
    #expect(p.m.keys.first { $0.action == .copyCommand }?.side == true)
    p.panel.focus(.ownControl)
    #expect(p.m.keys.first { if case .move = $0.action { return true } else { return false } }?.side == true)
    p.panel.focus(.mac(peerId))
    #expect(p.m.keys.first { $0.action == .giveUp(peerId) }?.side == true)
    #expect(p.m.keys.first { $0.action == .remove(peerId) }?.side == false)
    #expect(p.m.keys.first { $0.action == .dropRole(peerId) }?.side == false)
    for k in [MPKey(.cmdDelete, "⌘⌫", "decline", .decline(peerId), keeps: true),
              MPKey(.cmdDelete, "⌘⌫", "cancel invite", .cancelInvite(peerId), keeps: true),
              MPKey(.cmdDelete, "⌘⌫", "reset key…", .armReset, keeps: true)] { #expect(!k.side) }
  }

  @Test func giveUpOddajeRoleBezUzbrajaniaPustymCialem() {
    let p = PanelHarness(peers: [peerBody("active")])
    p.t.replies["POST own/\(peerId)/revoke"] = p.t.json(["ok": true, "revoked": true])
    p.on()
    p.panel.focus(.mac(peerId))
    p.panel.press(.cmdG)
    let c = p.t.calls.last { $0.path == "own/\(peerId)/revoke" }
    #expect(c?.method == "POST")
    #expect(c?.body.isEmpty == true)
    #expect(!p.t.posts.contains("peers/own"))
    #expect(p.m.sentence == nil)
  }

  @Test func rolaZdjetaPrzezTamtenMacToTurnedOffRemotely() {
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: true))
    p.on()
    p.t.replies["GET peers"] = p.t.json(["ok": true, "peers": [peerBody("active")]])
    p.panel.poll()
    p.panel.focus(.mac(peerId))
    #expect(p.m.lines.contains { if case let .mac(r) = $0 { return r.state == "turned off remotely" } else { return false } })
    #expect(p.m.lines.contains(.sub("mini gave up its role here", right: nil, tone: .dim, strong: false)))
    // Ponowne nadanie roli kasuje stan.
    p.t.replies["GET peers"] = p.t.json(["ok": true, "peers": [peerBody("active", role: "own")]])
    p.panel.poll()
    #expect(!p.m.lines.contains { if case let .mac(r) = $0 { return r.state == "turned off remotely" } else { return false } })
  }

  @Test func zdjecieRoliTutajNieJestTurnedOffRemotely() {
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: true))
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    p.t.replies["GET peers"] = p.t.json(["ok": true, "peers": [peerBody("active")]])
    p.panel.press(.space)
    #expect(p.m.lines.contains { if case let .mac(r) = $0 { return r.state == "paired" } else { return false } })
  }

  @Test func trasaGiveUpIstniejeWCore() throws {
    let src = try String(contentsOf: repo.appendingPathComponent("core/packages/daemon/src/multiplayer/own-routes.ts"), encoding: .utf8)
    #expect(src.contains("reg(\"POST\", \"own/{id}/revoke\""))
  }

  @Test func przelacznikWylaczonyZostawiaRoleIPrzygasza() {
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: false))
    p.t.replies["POST settings"] = p.t.json(["ok": true])
    p.on()
    #expect(p.m.lines.contains(.text("off for every Mac · roles below are kept", .dim)))
    #expect(p.m.lines.contains { if case let .mac(r) = $0 { return r.dimmed && r.state == "role kept" } else { return false } })
    p.panel.focus(.ownControl)
    p.panel.press(.space)
    // Spacja tylko pokazuje skutek; włącza dopiero `⌘↵`.
    #expect(!p.t.posts.contains("settings"))
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "settings" }?.body["ownControl"] as? Bool == true)
  }

  /// Prawdziwa droga klawiszy (`MPKeyEvent` → `MPKeyRoute` → linia klawiszy): włączenie promptów z własnych Maków nigdy
  /// samą spacją, samym Enterem ani powtórzonym klawiszem; dopiero `⌘↵` albo klik po pokazaniu skutku. Wyłączenie
  /// zostaje jedną spacją.
  @Test func wlaczenieOwnControlTylkoCmdEnterAlboKlikPoSkutku() {
    let space = MPKeyEvent.from(key: " ", characters: " ")
    let enter = MPKeyEvent.from(key: "\r", characters: "\r")
    let cmdEnter = MPKeyEvent.from(key: "\r", characters: "\r", command: true)
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: false))
    p.t.replies["POST settings"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.ownControl)
    let settings = { p.t.calls.filter { $0.path == "settings" }.count }
    p.panel.key(enter)
    p.panel.key(MPKeyEvent.from(key: "\r", characters: "\r", command: true, isRepeat: true))
    #expect(settings() == 0, "Enter and a held ⌘↵ do nothing before the effect is shown")
    p.panel.key(space)
    #expect(settings() == 0, "space only shows the effect")
    #expect(p.m.keys.first?.stroke == .cmdEnter)
    #expect(p.m.lines.contains(.action("turn on prompts from your Macs", key: "⌘↵", action: .ownControl(true))))
    #expect(p.m.lines.contains(.text("terminals here · no one is asked", .tx2)))
    p.panel.key(MPKeyEvent.from(key: " ", characters: " ", isRepeat: true))
    p.panel.key(enter)
    p.panel.key(space)
    p.panel.key(MPKeyEvent.from(key: "\r", characters: "\r", command: true, isRepeat: true))
    #expect(settings() == 0, "space, Enter and a repeated key never turn it on")
    #expect(p.m.rowTapAction == nil, "a second click on the row does not turn it on")
    p.panel.key(cmdEnter)
    #expect(settings() == 1)
    #expect(p.t.calls.last { $0.path == "settings" }?.body["ownControl"] as? Bool == true)
    // An event of the action without the effect shown first does nothing (a held key, a stale button).
    p.panel.perform(.ownControl(true))
    #expect(settings() == 1)
    // `esc` takes the shown effect back.
    p.panel.key(space)
    p.panel.key(MPKeyEvent.from(key: "\u{1B}", characters: "\u{1B}"))
    p.panel.key(cmdEnter)
    #expect(settings() == 1)

    // Click: the first gesture shows the effect, the click on the line below turns it on.
    let c = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: false))
    c.t.replies["POST settings"] = c.t.json(["ok": true])
    c.on()
    c.panel.focus(.ownControl)
    c.panel.perform(c.m.keys.first!.action)
    #expect(!c.t.posts.contains("settings"))
    let line = c.m.lines.compactMap { if case let .action(_, _, a) = $0 { return a } else { return nil } }.first
    #expect(line == .ownControl(true))
    c.panel.perform(line!)
    #expect(c.t.calls.last { $0.path == "settings" }?.body["ownControl"] as? Bool == true)

    // Turning it off stays one space (lowering trust).
    let o = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: true))
    o.t.replies["POST settings"] = o.t.json(["ok": true])
    o.on()
    o.panel.focus(.ownControl)
    o.panel.key(space)
    #expect(o.t.calls.last { $0.path == "settings" }?.body["ownControl"] as? Bool == false)
  }

  /// Para sparowana wcześniej, która znów czeka na porównanie kodu, mówi w panelu dlaczego.
  @Test func paraDoPonownegoPorownaniaMowiDlaczego() {
    for (why, line) in [("check", "changed outside the app · compare again"), ("update", "from an older version · compare again")] {
      var body = peerBody("unconfirmed")
      body["untrustedBy"] = why
      let p = PanelHarness(peers: [body])
      p.on()
      p.panel.focus(.mac(peerId))
      #expect(p.m.lines.contains(.sub(line, right: nil, tone: .tx, strong: false)), "\(why)")
      #expect(p.m.keys.first?.stroke == .cmdEnter)
      #expect(p.m.lines.contains(.sub("then allow its prompts here again", right: nil, tone: .tx2, strong: false)) == (why == "update"))
      // The whole address with its port, wrapped into rows that fit, never cut with an ellipsis.
      // A Mac of this login and another person's pair alike.
      for (address, shown, same) in [("https://mini.example.ts.net:8443", "mini.example.ts.net:8443", true),
                                     ("https://studio-of-a-rather-long-name.tail1234abcd.ts.net:8443",
                                      "studio-of-a-rather-long-name.tail1234abcd.ts.net:8443", true),
                                     ("https://studio-of-a-rather-long-name.tail1234abcd.ts.net:8443",
                                      "studio-of-a-rather-long-name.tail1234abcd.ts.net:8443", false)] {
        var long = peerBody("unconfirmed", sameLogin: same)
        long["untrustedBy"] = why
        long["address"] = address
        let q = PanelHarness(peers: [long])
        q.on()
        q.panel.focus(same ? .mac(peerId) : .person(peerId))
        let texts = q.m.lines.compactMap { if case let .sub(t, _, _, _) = $0 { return t } else { return nil } }
        guard let first = texts.firstIndex(where: { $0.hasPrefix("address  ") }) else {
          Issue.record("\(why): no address row for \(address)"); continue
        }
        let rows = texts[first...].prefix { $0 == texts[first] || $0.hasPrefix("         ") }
        #expect(rows.map { String($0.dropFirst(9)) }.joined() == shown, "\(why): \(address)")
        #expect(rows.allSatisfy { $0.count <= MultiplayerPane.subChars && !$0.contains("…") }, "\(why): \(rows)")
        #expect((rows.count > 1) == (shown.count > MultiplayerPane.subChars - 9), "\(why): wraps only when it must")
      }
    }
    // A first comparison carries no such line.
    let p = PanelHarness(peers: [peerBody("unconfirmed")])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(!p.m.lines.contains { if case let .sub(t, _, _, _) = $0 { return t.contains("compare again") } else { return false } })
  }

  @Test func odmowaNadaniaRoliToJednaBursztynowaLinia() {
    let p = PanelHarness(peers: [peerBody("active")])
    p.t.replies["POST peers/own"] = .refused(status: 409, code: "own-needs-stage-2")
    p.on()
    p.panel.focus(.mac(peerId))
    p.panel.press(.space)
    p.panel.press(.cmdEnter)
    #expect(p.m.sentence?.text == "this Mac’s key is not in the Keychain yet")
    #expect(p.m.sentence?.tone == .amber)
    p.panel.press(.esc)
    #expect(p.m.sentence == nil)
  }

  @Test func odmowaAppOnlyNieMaInterfejsu() {
    let p = PanelHarness(peers: [peerBody("active")])
    p.t.replies["POST peers/own"] = .refused(status: 403, code: "app-only")
    p.on()
    p.panel.focus(.mac(peerId))
    p.panel.press(.space)
    p.panel.press(.cmdEnter)
    #expect(p.m.sentence == nil)
  }

  // MARK: zmiana klucza i usunięcie pary

  @Test func paraDoPotwierdzeniaPotwierdzaKodTylkoCmdEnterZOstrzezeniemOInnejOsobie() {
    let p = PanelHarness(peers: [peerBody("unconfirmed", sameLogin: false)])
    p.t.replies["POST peers/confirm"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.person(peerId))
    #expect(p.keyWords == ["⌘↵ codes match · pair", "⌘⌫ remove"])
    #expect(p.m.lines.contains(.warning("another person · someone@example.test")))
    #expect(p.m.lines.contains(.labeled("their code", "gecko · bundle · 34", right: nil, tone: .tx, strong: true)))
    #expect(p.m.keys.first { $0.word == "remove" }?.keeps == true)
    p.panel.press(.enter)                                          // sam Enter nie podnosi zaufania
    p.panel.press(.space)
    #expect(!p.t.posts.contains("peers/confirm"))
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "peers/confirm" }?.body["keyId"] as? String == keyB)
  }

  @Test func sparowanaOsobaNieDostajeRoliAniJejOddania() {
    // Rola `own` istnieje tylko między Makami jednego loginu: usługa odmówi jej drugiej osobie (not-own-login).
    let p = PanelHarness(peers: [peerBody("active", sameLogin: false)])
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.t.replies["POST peers/pause"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.person(peerId))
    #expect(p.keyWords == ["↵ ask", "⇥ ask agent", "space pause", "⌘⌫ remove"])
    #expect(!p.m.lines.contains { if case let .sub(t, _, _, _) = $0 { return t.contains("takes prompts") } else { return false } })
    p.panel.press(.space)
    p.panel.press(.cmdEnter)
    p.panel.press(.cmdG)
    #expect(!p.t.posts.contains("peers/own"))
    #expect(!p.t.posts.contains { $0.hasPrefix("own/") })
  }

  @Test func kluczZmienionyPotwierdzaKandydataTylkoCmdEnter() {
    let p = PanelHarness(peers: [peerBody("key-changed", candidate: true)])
    p.t.replies["POST peers/confirm-key"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.keyWords == ["⌘↵ confirm new key", "⌘⌫ remove"])
    #expect(p.m.lines.contains(.sub("new  otter · maple · 07", right: "compare this", tone: .tx, strong: true)))
    #expect(p.m.lines.contains(.sub("old  gecko · bundle · 34", right: "don’t compare", tone: .dim, strong: false)))
    p.panel.press(.enter)
    #expect(!p.t.posts.contains("peers/confirm-key"))
    p.panel.press(.cmdEnter)
    #expect(p.t.calls.last { $0.path == "peers/confirm-key" }?.body["keyId"] as? String == keyC)
  }

  @Test func removeJestPrzyciskiemZPotwierdzeniemSystemowym() {
    let p = PanelHarness(peers: [peerBody("active")])
    p.t.replies["POST peers/remove"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    let remove = p.m.keys.first { $0.word == "remove" }
    #expect(remove?.keeps == true)
    #expect(remove?.stroke == .cmdDelete)
    p.confirmAnswer = false
    p.panel.perform(.remove(peerId))                               // klik
    #expect(p.confirms == ["Remove mini from your Macs?"])
    #expect(!p.t.posts.contains("peers/remove"))
    p.confirmAnswer = true
    p.panel.press(.cmdDelete)                                      // skrót obok
    #expect(p.t.posts.filter { $0 == "peers/remove" }.count == 1)
    p.panel.press(.enter)
    #expect(p.t.posts.filter { $0 == "peers/remove" }.count == 1)
  }

  @Test func zaproszenieWyslaneMaCancelInviteZPotwierdzeniem() {
    let p = PanelHarness(peers: [peerBody("invited-out")])
    p.t.replies["POST peers/remove"] = p.t.json(["ok": true])
    p.on()
    p.panel.focus(.mac(peerId))
    #expect(p.keyWords.first == "⌘⌫ cancel invite")
    #expect(p.m.keys.first?.keeps == true)
    p.panel.press(.cmdDelete)
    #expect(p.confirms.count == 1)
    #expect(p.t.posts == ["peers/remove"])
  }

  @Test func nowyKluczPrzyIstniejacychParachMaZdanie() {
    let p = PanelHarness(peers: [peerBody("active")])
    p.on()
    #expect(p.panel.input.newKey)
    #expect(p.m.lines.contains(.text("this Mac has a new key · paired Macs will", .amber)))
  }

  @Test func kazdaLiniaKlawiszyMiesciSieW50Znakach() {
    for peer in [peerBody("active"), peerBody("invited-in"), peerBody("invited-out"), peerBody("key-changed", candidate: true),
                 peerBody("unconfirmed", sameLogin: false)] {
      var b = peer
      b["displayName"] = "a-long-mac-name-18"
      let p = PanelHarness(peers: [b])
      p.on()
      p.panel.focus(.mac(peerId))
      p.panel.focus(.person(peerId))
      #expect(p.panel.input.focus != .title)
      for _ in 0..<2 {
        let len = p.m.keys.map { $0.label.count + 1 + $0.word.count }.reduce(0, +) + max(0, p.m.keys.count - 1) * 3
        #expect(len <= 50, "\(p.keyWords)")
        p.panel.press(.space)
      }
    }
  }

  // MARK: niezmiennik i strażnik źródłowy

  @Test func bezFlagiIBezGestuTylkoEnabledFalse() {
    // Bez flagi: żadnej ramki `multiplayer.*`, także z otwartym panelem.
    let off = PanelHarness()
    off.h.flag = false
    off.h.hello()
    off.panel.opened()
    off.panel.poll()
    #expect(off.h.mpTypes.isEmpty)
    // Z flagą, bez gestu: tylko `enabled:false`, bez ramki klucza, nic w pęku kluczy.
    let p = PanelHarness()
    p.h.hello()
    p.panel.opened()
    p.panel.poll()
    p.panel.press(.cmdC)
    p.panel.press(.cmdR)
    #expect(p.h.keys.isEmpty)
    #expect(!p.h.states.isEmpty)
    #expect(p.h.states.allSatisfy { $0["enabled"] as? Bool == false })
    #expect(p.h.store.ops.isEmpty)
    // Dopiero gest: `enabled:true`.
    p.panel.perform(.turnOn)
    #expect(p.h.states.last?["enabled"] as? Bool == true)
  }

  @Test func stronaTablicyNieWolaTrasPodnoszacychZaufanie() throws {
    let page = try String(contentsOf: repo.appendingPathComponent("core/packages/daemon/src/core/dock-page.ts"), encoding: .utf8)
    #expect(!page.contains("multiplayer/peers/own"))
    #expect(!page.contains("multiplayer/settings"))
  }

  @Test func sekcjaTylkoZFlagaZarazPoRemoteAccess() {
    #expect(!SettingsSection.visible(superagent: true, remote: true).contains(.multiplayer))
    let all = SettingsSection.visible(superagent: true, remote: true, multiplayer: true)
    #expect(all.firstIndex(of: .multiplayer) == all.firstIndex(of: .remote)! + 1)
    #expect(SettingsSection.multiplayer.title == "Multiplayer")
  }
}

// MARK: hamulec, kod porównawczy, 503 not-saved, stan z GET status

@Suite struct MultiplayerPaneBrakeTests {
  @Test func resetKluczaDostepnyWeWlaczonymStanieZPotwierdzeniem() {
    let p = PanelHarness()
    p.on()
    #expect(p.m.state == "on · listening")
    let reset = p.m.keys.first { $0.word == "reset key…" }
    #expect(reset?.keeps == true && reset?.stroke == .cmdDelete && reset?.side == false)
    let before = p.h.generated
    p.panel.perform(.armReset)                                     // klik: tylko uzbraja
    #expect(p.m.state == "reset key?")
    #expect(p.h.generated == before)
    p.panel.press(.enter)
    p.panel.press(.space)
    #expect(p.h.generated == before)
    p.panel.press(.esc)
    #expect(p.m.state == "on · listening")
    p.panel.press(.cmdDelete)
    p.panel.press(.cmdEnter)
    #expect(p.h.generated == before + 1)
  }

  @Test func kodPokazanyBezPrzeksztalcenICalyDoPorownania() throws {
    let p = PanelHarness(peers: [peerBody("invited-out")])
    p.on()
    #expect(p.m.lines.contains(.kv(key: "code", value: "leaf · clay · 12", strong: true)))
    p.panel.focus(.mac(peerId))
    let all = p.m.lines.map { "\($0)" }.joined(separator: "\n")
    #expect(all.contains("words and digits"))
    let src = try String(contentsOf: repo.appendingPathComponent("apps/macos/Sources/MOCore/Multiplayer/MultiplayerPane.swift"), encoding: .utf8)
    #expect(!src.contains("four words"))
  }

  @Test func niezapisaneObnizenieZaufaniaDajeBladIRetry() {
    let p = PanelHarness(peers: [peerBody("active", role: "own")], status: statusBody(ownControl: true))
    p.t.replies["POST peers/own"] = .refused(status: 503, code: "not-saved")
    p.on()
    p.panel.focus(.mac(peerId))
    p.panel.press(.space)                                          // zdjęcie roli
    #expect(p.m.sentence?.text == "not saved · nothing changed")
    #expect(p.m.keys.first?.word == "retry")
    #expect(p.t.posts.filter { $0 == "peers/own" }.count == 1)
    p.t.replies["POST peers/own"] = p.t.json(["ok": true])
    p.panel.press(.cmdR)
    #expect(p.t.posts.filter { $0 == "peers/own" }.count == 2)
    #expect(p.t.calls.last { $0.path == "peers/own" }?.body["on"] as? Bool == false)
    #expect(p.m.sentence == nil)
    #expect(!p.m.keys.contains { $0.word == "retry" })
  }

  @Test func kazdeObnizenieZaufaniaMaRetryPo503() {
    let cases: [(String, [String: Any], MPAction, String)] = [
      ("POST settings", statusBody(ownControl: true), .ownControl(false), "settings"),
      ("POST peers/remove", statusBody(), .remove(peerId), "peers/remove"),
      ("POST peers/decline", statusBody(), .decline(peerId), "peers/decline"),
      ("POST own/\(peerId)/revoke", statusBody(), .giveUp(peerId), "own/\(peerId)/revoke"),
    ]
    for (route, st, action, path) in cases {
      let p = PanelHarness(peers: [peerBody(path == "peers/decline" ? "invited-in" : "active")], status: st)
      p.t.replies[route] = .refused(status: 503, code: "not-saved")
      p.on()
      p.panel.perform(action)
      #expect(p.m.sentence?.text == "not saved · nothing changed", "\(path)")
      p.panel.perform(.retry)
      #expect(p.t.posts.filter { $0 == path }.count == 2, "\(path)")
    }
  }

  @Test func stanWlaczeniaZGetStatus() {
    let off = statusBody().merging(["enabled": false, "listening": false, "gate": "off"]) { $1 }
    let p = PanelHarness(status: off)
    p.on()
    // Pęk mówi „włączone”, ale usługa jeszcze nie: panel nie twierdzi, że słucha.
    #expect(p.m.state == "on · starting")
    p.t.replies["GET status"] = p.t.json(statusBody())
    p.panel.poll()
    #expect(p.m.state == "on · listening")
    // Wyłączenie: dopóki usługa raportuje enabled:true, panel to mówi.
    p.panel.perform(.turnOff)
    #expect(p.m.state == "off · service still on")
    p.t.replies["GET status"] = p.t.json(off)
    p.panel.poll()
    #expect(p.m.state == "experimental · off")
    let n = p.t.calls.count
    p.panel.poll()
    #expect(p.t.calls.count == n)                                  // wyłączone i potwierdzone: zero zapytań
  }

  @Test func niezapisaneWylaczenieWPekuPokazaneOsobno() {
    let p = PanelHarness()
    p.on()
    p.h.store.failWrites = true
    p.panel.perform(.turnOff)
    #expect(p.m.state == "off · not saved")
    #expect(p.keyWords == ["⌘R try again"])
    #expect(p.h.states.last?["enabled"] as? Bool == false)
    p.h.store.failWrites = false
    p.panel.press(.cmdR)
    #expect(p.m.state != "off · not saved")
  }
}
