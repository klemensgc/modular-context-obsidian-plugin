// Pytanie od osoby na atrapach: prawdziwy `MultiplayerPanel` (ekran `Multiplayer › Nora`, wiersz osoby `asks you`)
// i `MultiplayerInboxWatch` (znak w pasie, powiadomienie na atrapie centrum powiadomień) z atrapą usługi, która oddaje
// też ciało odmowy (409 `reconfirm-required`). Zegar i strefa czasu podane przez test. Bez sieci, bez usługi, bez
// prawdziwego pęku kluczy i bez prawdziwego centrum powiadomień.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let q1 = "mpt_000000000000000000000001"
private let q2 = "mpt_000000000000000000000002"
private let hashA = String(repeating: "H", count: 43)
private let confirmA = String(repeating: "K", count: 43)
private let t0: Double = 1_800_000_000_000

/// Atrapa usługi z ciałem odpowiedzi także przy odmowie.
final class FakeMPBodyTransport: MultiplayerBodyTransport {
  var replies: [String: (MultiplayerCallResult, Data?)] = [:]
  var calls: [(method: String, path: String, body: [String: Any])] = []
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    callWithBody(method: method, path: path, body: body) { r, _ in done(r) }
  }
  func callWithBody(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult, Data?) -> Void) {
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    calls.append((method, path, b))
    let key = "\(method) \(path)"
    let answer = { [unowned self] in
      let r = self.replies[key] ?? (.refused(status: 404, code: "not found"), nil)
      done(r.0, r.1)
    }
    if held.contains(key) { waiting.append(answer) } else { answer() }
  }
  /// Trasy, których odpowiedź przychodzi dopiero po `release()` (z odpowiedzią ustawioną na chwilę zwolnienia).
  var held: Set<String> = []
  var waiting: [() -> Void] = []
  func release() {
    held = []
    let w = waiting
    waiting = []
    w.forEach { $0() }
  }
  func ok(_ path: String, _ o: Any) { replies[path] = (.ok(try! JSONSerialization.data(withJSONObject: o)), nil) }
  func refuse(_ path: String, _ status: Int, _ code: String, body: Any? = nil) {
    var o = (body as? [String: Any]) ?? [:]
    o["ok"] = false
    o["error"] = code
    replies[path] = (.refused(status: status, code: code), try! JSONSerialization.data(withJSONObject: o))
  }
  func posts(_ path: String) -> [[String: Any]] { calls.filter { $0.method == "POST" && $0.path == path }.map(\.body) }
  func gets(_ path: String) -> Int { calls.filter { $0.method == "GET" && $0.path == path }.count }
}

private func status(accept: Bool = true) -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": String(repeating: "A", count: 43), "words": "cedar · violin · 27", "acceptRequests": accept, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 1, "outbox": 0]]
}

private func peer(_ id: String, _ name: String, _ state: String = "active", login: String = "nora@example.test",
                  viaLink: Bool = false) -> [String: Any] {
  var p: [String: Any] = ["peerId": id, "login": login, "displayName": name, "address": "https://\(name.lowercased()).example.ts.net:8443",
   "state": state, "keyId": String(repeating: "B", count: 43), "words": "maple · river · 47", "candidateKeyId": NSNull(),
   "candidateWords": NSNull(), "alwaysOpenQuestions": false, "createdAt": t0, "updatedAt": t0,
   "version": "1.0.0-beta.5+123", "role": "person", "sameLogin": false]
  if viaLink { p["viaLink"] = true }
  return p
}

private func row(_ id: String, peer: String = nora, state: String = "received", remaining: Double = 600_000,
                 delivered: Double = t0, kind: String = "ask-person", seen: Double? = nil) -> [String: Any] {
  ["id": id, "peerId": peer, "from": ["displayName": "Nora", "login": "nora@example.test"], "kind": kind, "state": state,
   "remainingMs": remaining, "quoteHead": "Which endpoint?", "deliveredAt": delivered, "seenAt": seen ?? NSNull()]
}

/// Strażnik skrzynki na atrapie usługi i atrapie centrum powiadomień.
private func watch(_ inbox: [[String: Any]], peers: [[String: Any]] = [peer(nora, "Nora")], accept: Bool = true,
                   showing: @escaping (MultiplayerNotice.Target) -> Bool = { _ in false },
                   metals: [String: String] = [:]) -> (FakeMPBodyTransport, SpyNotifier, MultiplayerInboxWatch) {
  let t = FakeMPBodyTransport()
  t.ok("GET status", status(accept: accept))
  t.ok("GET peers", ["ok": true, "peers": peers])
  t.ok("GET inbox", ["ok": true, "inbox": inbox])
  let n = SpyNotifier()
  return (t, n, MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: n, isOn: { true }, showing: showing,
                                                                     metals: { metals }))
}

private func qid(_ k: Int) -> String { "mpt_" + String(format: "%024d", k) }

private func personRows(_ m: MultiplayerPaneModel) -> [MPPersonRow] {
  m.lines.compactMap { if case let .person(r) = $0 { return r } else { return nil } }
}

private func card(_ id: String = q1, state: String = "received", remaining: Double = 600_000, quote: String = "Which endpoint do you use for refunds?",
                  answer: String? = nil, decline: String? = nil, decided: Double? = nil, seen: Double? = nil,
                  name: String = "Nora", login: String = "nora@example.test") -> [String: Any] {
  ["ok": true, "card": [
    "id": id, "peerId": nora, "from": ["displayName": name, "login": login, "verified": true, "keyWords": "maple · river · 47"],
    "kind": "ask-person", "scope": ["You answer in your own words.", "Nothing runs on this Mac."], "liveView": NSNull(), "live": "off",
    "quote": quote, "attachment": NSNull(), "plan": NSNull(), "remainingMs": remaining, "state": state,
    "reason": decline == nil ? NSNull() : "declined", "contentHash": hashA, "agentSid": NSNull(), "chain": NSNull(),
    "answer": answer.map { ["text": $0, "truncated": false, "masked": 0] as [String: Any] } ?? NSNull(),
    "seenAt": seen ?? NSNull(), "deliveredAt": t0, "answerReadAt": NSNull(),
    "declineText": decline ?? NSNull(), "decidedAt": decided ?? NSNull()] as [String: Any]]
}

/// Panel na prawdziwym kontrolerze, zegar testu (ms), strefa UTC.
final class QuestionHarness {
  let h = MPHarness()
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  var copied: [String] = []
  var laters: [(TimeInterval, () -> Void)] = []
  let memory = PamiecFlag()
  lazy var panel: MultiplayerPanel = makePanel()

  init(peers: [[String: Any]] = [peer(nora, "Nora")], inbox: [[String: Any]] = [row(q1)], st: [String: Any] = status()) {
    t.ok("GET status", st)
    t.ok("GET peers", ["ok": true, "peers": peers])
    t.ok("GET inbox", ["ok": true, "inbox": inbox])
    t.ok("GET inbox/\(q1)", card())
    t.ok("POST inbox/\(q1)/seen", ["ok": true, "seenAt": t0])
  }

  func makePanel() -> MultiplayerPanel {
    MultiplayerPanel(controller: h.c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"),
                     thisMac: "laptop", copy: { [unowned self] in copied.append($0) }, memory: memory,
                     later: { [unowned self] s, f in laters.append((s, f)) },
                     now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) }, zone: TimeZone(identifier: "UTC")!)
  }

  func on() {
    h.hello()
    panel.opened()
    panel.perform(.turnOn)
  }

  var m: MultiplayerPaneModel { panel.model }
  var keyWords: [String] { m.keys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var visible: [String] { m.visibleKeys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var texts: [String] {
    m.lines.compactMap {
      switch $0 {
      case let .text(s, _), let .shield(s), let .quote(s, _): return s
      case let .signed(sign, s, _, _): return "\(sign) \(s)"
      case let .answerField(s, p, _): return "› \(s.isEmpty ? p : s)"
      case let .kv(k, v, _): return "\(k) \(v)"
      default: return nil
      }
    }
  }
  func advance(_ ms: Double) { clock += ms; panel.tick() }
  func type(_ s: String) { panel.type(s) }
  /// Pisanie tą samą drogą co widok (`MPKeyEvent.from` → `MultiplayerPanel.key`): każdy znak jak `KeyPress` jego
  /// klawisza, więc spacja przychodzi jako klawisz spacji.
  func keys(_ s: String) { for ch in s { panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) } }
  /// Tekst w polu ekranu pytania (odpowiedź albo powód).
  var field: String? { m.lines.compactMap { if case let .answerField(s, _, _) = $0 { return s } else { return nil } }.first }
}

private func question(_ inbox: [[String: Any]] = [row(q1)]) -> QuestionHarness {
  let q = QuestionHarness(inbox: inbox)
  q.on()
  q.panel.openQuestion(q1)
  return q
}

/// Linia klawiszy w znakach kroju 11 pt: zdanie i pozycje widoczne obok niego plus tekst po prawej.
private func width(_ m: MultiplayerPaneModel) -> Double {
  let base = MultiplayerPane.lineChars(m.sentence?.text, m.sentence == nil ? m.keys : m.visibleKeys)
  guard m.sentence == nil, let s = m.side else { return base }
  return base + Double(s.text.count) + 16 / (332 / 50.0)
}

@Suite struct MultiplayerQuestionTests {
  // MARK: wiersz osoby

  @Test func wierszOsobyPokazujeCzekajacePytanieIOdliczanie() {
    let q = QuestionHarness()
    q.on()
    q.panel.focus(.person(nora))
    let r = q.m.lines.compactMap { if case let .person(r) = $0 { return r } else { return nil } }.first { $0.peerId == nora }
    #expect(r?.state == "asks you · 10:00")
    #expect(r?.tone == .amber)
    #expect(q.keyWords == ["↵ answer", "⇥ ask", "space pause", "⌘⌫ remove"])
    #expect(width(q.m) <= 50)
    q.advance(78_000)
    #expect(q.m.lines.contains { if case let .person(r) = $0 { return r.state == "asks you · 8:42" } else { return false } })
    // `↵` otwiera ekran pytania; inne rodzaje próśb nie dają wiersza `asks you`.
    q.panel.press(.enter)
    #expect(q.m.title == "Multiplayer › Nora")
    let other = QuestionHarness(inbox: [row(q2, kind: "ask-agent")])
    other.on()
    other.panel.focus(.person(nora))
    #expect(!other.keyWords.contains("↵ answer"))
  }

  // MARK: ekran pytania

  @Test func ekranPytaniaKtoCzymPotwierdzonoTrescZakresIPole() {
    let q = question()
    #expect(q.m.title == "Multiplayer › Nora")
    #expect(q.m.state == "asks you")
    #expect(q.m.stateWhole)
    #expect(q.texts == ["verified by Tailscale · nora@example.test", "code maple · river · 47",
                        "Which endpoint do you use for refunds?", "you answer in your own words", "nothing runs on this Mac",
                        "› type your answer"])
    #expect(q.m.lines.contains(.quote("Which endpoint do you use for refunds?", done: false)))
    #expect(q.keyWords == ["⌘↵ send", "⌘⌫ decline", "esc later"])
    #expect(q.m.side == MPSide(text: "expires 10:00", tone: .dim))
    #expect(q.m.keys.first { $0.action == .armDecline }?.keeps == true)
    #expect(width(q.m) <= 50)
  }

  @Test func seenWolaneRazPrzyOtwarciu() {
    let q = question()
    #expect(q.t.posts("inbox/\(q1)/seen").count == 1)
    q.panel.poll()
    q.panel.poll()
    #expect(q.t.posts("inbox/\(q1)/seen").count == 1)
    // Karta już widziana przez usługę: bez drugiego `seen` po ponownym otwarciu w nowym panelu.
    let r = QuestionHarness()
    r.t.ok("GET inbox/\(q1)", card(seen: t0))
    r.on()
    r.panel.openQuestion(q1)
    #expect(r.t.posts("inbox/\(q1)/seen").isEmpty)
  }

  @Test func odliczanieZRemainingMsBursztynPonizejDwochMinutIWygasniecie() {
    let q = question()
    q.type("Use /v2/refunds")
    q.advance(480_500)
    #expect(q.m.side == MPSide(text: "expires 2:00", tone: .dim))
    q.advance(1_000)
    #expect(q.m.side == MPSide(text: "expires 1:59", tone: .amber))
    q.advance(119_000)
    // Zero: ekran przechodzi w `expired`, tekst zostaje do skopiowania, nic nie wychodzi.
    #expect(q.m.state == "expired")
    #expect(q.m.stateTone == .red)
    #expect(q.texts.contains("› Use /v2/refunds"))
    #expect(q.texts.contains("nothing was sent · Nora sees expired"))
    #expect(q.keyWords == ["⌘C copy your text", "esc back"])
    q.panel.press(.cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    q.panel.press(.cmdC)
    #expect(q.copied == ["Use /v2/refunds"])
  }

  @Test func odpowiedzIdzieZContentHashSukcesDopieroPo200() {
    let q = question()
    q.panel.press(.cmdEnter)                                         // pusta odpowiedź: nic
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    q.type("Use /v2/refunds since Monday.")
    q.panel.press(.shiftEnter)
    q.type("The old /v1 path logs a warning.")
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Use /v2/refunds since Monday.\nThe old /v1 path logs a warning.",
                                   decided: t0 + 7 * 60_000 + 0, seen: t0))
    q.panel.press(.cmdEnter)
    let sent = q.t.posts("inbox/\(q1)/answer")
    #expect(sent.count == 1)
    #expect(sent.first?["contentHash"] as? String == hashA)
    #expect(sent.first?["text"] as? String == "Use /v2/refunds since Monday.\nThe old /v1 path logs a warning.")
    #expect(sent.first?["confirm"] == nil)
    #expect(q.m.state == "answered · 8:07")                       // godzina z karty usługi (UTC w teście)
    #expect(q.m.lines.contains(.quote("Which endpoint do you use for refunds?", done: true)))
    #expect(q.texts.contains("✓ Use /v2/refunds since Monday.\nThe old /v1 path logs a warning."))
    #expect(q.texts.contains("saved · Nora’s Mac collects it from here"))
    #expect(q.keyWords == ["⌘C copy answer", "esc back"])
    q.panel.press(.cmdC)
    #expect(q.copied.last == "Use /v2/refunds since Monday.\nThe old /v1 path logs a warning.")
  }

  @Test func niezapisanaOdpowiedzToCzerwonaLiniaRetryIDeclineTekstZostaje() {
    let q = question()
    q.type("Friday at 10.")
    q.t.refuse("POST inbox/\(q1)/answer", 503, "not-saved")
    q.panel.press(.cmdEnter)
    #expect(q.m.state == "asks you")                              // żadnego „answered”
    #expect(q.m.sentence?.tone == .red)
    #expect(q.m.sentence?.text.hasPrefix("not saved") == true)
    #expect(q.visible == ["⌘R retry", "⌘⌫ decline"])
    #expect(width(q.m) <= 50)
    #expect(q.texts.contains("› Friday at 10."))
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Friday at 10.", decided: t0))
    q.panel.press(.cmdR)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 2)
    #expect(q.t.posts("inbox/\(q1)/answer").last?["text"] as? String == "Friday at 10.")
    #expect(q.m.state.hasPrefix("answered"))
  }

  @Test func zmianaTekstuPo503ZdejmujeRetry() {
    let q = question()
    q.type("Friday")
    q.t.refuse("POST inbox/\(q1)/answer", 503, "not-saved")
    q.panel.press(.cmdEnter)
    q.type(" at 10")
    q.panel.press(.cmdR)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)
    #expect(q.m.sentence == nil)
  }

  @Test func zamaskowanaOdpowiedzWychodziTylkoPoDrugiejZgodzie() {
    let q = question()
    q.type("token deadbeefcafe0123456789abcdef01234567")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "reconfirm-required",
               body: ["masked": ["text": "token [redacted:hex]", "hits": 1], "confirm": confirmA])
    q.panel.press(.cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)
    #expect(q.texts.contains("› token [redacted:hex]"))
    #expect(q.texts.contains("nothing was sent yet · only this text leaves"))
    #expect(q.keyWords == ["⌘↵ send as shown", "⌘⌫ decline", "esc edit"])
    #expect(width(q.m) <= 50)
    q.advance(MultiplayerQuestionPane.reconfirmPauseMs)
    q.panel.press(.enter)
    q.panel.press(.space)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)          // sam Enter ani spacja nie wysyłają
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 1])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "token [redacted:hex]", decided: t0))
    q.panel.press(.cmdEnter)
    let last = q.t.posts("inbox/\(q1)/answer").last
    #expect(last?["confirm"] as? String == confirmA)
    #expect(last?["text"] as? String == "token deadbeefcafe0123456789abcdef01234567")
    #expect(q.texts.contains("✓ token [redacted:hex]"))
  }

  @Test func podwojnyGestNieWysylaZamaskowanegoTekstu() {
    // Dwa `⌘↵` drogą widoku, bez upływu czasu: pierwszy pyta usługę, drugi trafia w `send as shown` zaraz po 409.
    let q = question()
    q.keys("token deadbeefcafe0123456789abcdef01234567")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "reconfirm-required",
               body: ["masked": ["text": "token [redacted:hex]", "hits": 1], "confirm": confirmA])
    let cmdEnter = MPKeyEvent.from(key: "\r", characters: "\r", command: true)
    q.panel.key(cmdEnter)
    q.panel.key(cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)
    #expect(q.t.posts("inbox/\(q1)/answer").allSatisfy { $0["confirm"] == nil })
    // Podwójny klik: `send` i `send as shown` stoją w tym samym miejscu linii klawiszy.
    q.panel.perform(.sendAsShown)
    q.advance(MultiplayerQuestionPane.reconfirmPauseMs - 1)
    q.panel.key(cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").allSatisfy { $0["confirm"] == nil })
    #expect(q.keyWords == ["⌘↵ send as shown", "⌘⌫ decline", "esc edit"])
    // Po przerwie, z tekstem po maskowaniu na ekranie, `⌘↵` wysyła z drugą zgodą.
    q.advance(1)
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 1])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "token [redacted:hex]", decided: t0))
    q.panel.key(cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 2)
    #expect(q.t.posts("inbox/\(q1)/answer").last?["confirm"] as? String == confirmA)
  }

  @Test func klikSendAsShownPoPrzerwieWysylaZeZgoda() {
    let q = question()
    q.type("token deadbeefcafe0123456789abcdef01234567")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "reconfirm-required",
               body: ["masked": ["text": "token [redacted:hex]", "hits": 1], "confirm": confirmA])
    q.panel.perform(.sendAnswer)
    q.panel.perform(.sendAsShown)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)
    q.advance(MultiplayerQuestionPane.reconfirmPauseMs)
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 1])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "token [redacted:hex]", decided: t0))
    q.panel.perform(.sendAsShown)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 2)
    #expect(q.t.posts("inbox/\(q1)/answer").last?["confirm"] as? String == confirmA)
    #expect(q.m.state.hasPrefix("answered"))
  }

  @Test func ponownaZgodaLiczyPrzerweOdNowegoTekstu() {
    // `esc edit`, zmiana tekstu i nowy 409: przerwa liczy się od nowego tekstu po maskowaniu, nie od pierwszego.
    let q = question()
    q.type("token deadbeefcafe0123456789abcdef01234567")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "reconfirm-required",
               body: ["masked": ["text": "token [redacted:hex]", "hits": 1], "confirm": confirmA])
    q.panel.press(.cmdEnter)
    q.advance(5_000)
    q.panel.press(.esc)
    q.type(" x")
    q.panel.press(.cmdEnter)
    q.panel.press(.cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 2)
    #expect(q.t.posts("inbox/\(q1)/answer").allSatisfy { $0["confirm"] == nil })
  }

  @Test func escEditWracaDoPisaniaBezZgody() {
    let q = question()
    q.type("token deadbeefcafe0123456789abcdef01234567")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "reconfirm-required",
               body: ["masked": ["text": "token [redacted:hex]", "hits": 1], "confirm": confirmA])
    q.panel.press(.cmdEnter)
    q.panel.press(.esc)
    #expect(q.keyWords == ["⌘↵ send", "⌘⌫ decline", "esc later"])
    #expect(q.texts.contains("› token deadbeefcafe0123456789abcdef01234567"))
    // `⌘↵` po powrocie wysyła odpowiedź od nowa, bez zgody z poprzedniego kroku; usługa znów prosi o zgodę.
    q.panel.press(.cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 2)
    #expect(q.t.posts("inbox/\(q1)/answer").last?["confirm"] == nil)
    #expect(q.keyWords == ["⌘↵ send as shown", "⌘⌫ decline", "esc edit"])
  }

  @Test func samEnterAniSpacjaNieWysylajaOdpowiedzi() {
    let q = question()
    q.type("Friday at 10.")
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Friday at 10.", decided: t0))
    q.panel.press(.enter)
    q.panel.press(.space)
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    #expect(q.m.state == "asks you")
    #expect(!q.m.keys.contains { $0.stroke == .enter || $0.stroke == .space })
    #expect(q.m.keys.first { $0.action == .sendAnswer }?.stroke == .cmdEnter)
    // Klik w `send` wysyła tak samo jak `⌘↵`.
    q.panel.perform(.sendAnswer)
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)
    #expect(q.m.state.hasPrefix("answered"))
  }

  @Test func brakOdpowiedziUslugiCzytaKarteOdNowa() {
    // Usługa nie odpowiedziała: stan nieznany, karta czytana od razu. Gdy jeszcze otwarta, zostaje zdanie i tekst.
    let q = question()
    q.keys("Friday at 10")
    q.t.replies["POST inbox/\(q1)/answer"] = (.failed, nil)
    let before = q.t.gets("inbox/\(q1)")
    q.panel.key(MPKeyEvent.from(key: "\r", characters: "\r", command: true))
    #expect(q.t.gets("inbox/\(q1)") == before + 1)
    #expect(q.m.sentence?.text == "the service didn’t answer · try again")
    #expect(q.field == "Friday at 10")
    // Zapis jednak doszedł: karta mówi `answered`, a zdanie o braku odpowiedzi znika (nie stoi obok wyniku).
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Friday at 10", decided: t0 + 60_000))
    q.panel.key(MPKeyEvent.from(key: "\r", characters: "\r", command: true))
    #expect(q.t.gets("inbox/\(q1)") == before + 2)
    #expect(q.m.state == "answered · 8:01")
    #expect(q.m.sentence == nil)
    #expect(q.texts.contains("✓ Friday at 10"))
    // To samo, gdy wynik przynosi zwykły odczyt co 2 s.
    let p = question()
    p.type("Friday")
    p.t.replies["POST inbox/\(q1)/answer"] = (.failed, nil)
    p.t.held = ["GET inbox/\(q1)"]
    p.panel.press(.cmdEnter)
    p.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Friday", decided: t0))
    p.t.release()
    #expect(p.m.sentence == nil)
    #expect(p.m.state.hasPrefix("answered"))
  }

  @Test func silnySekretWOdpowiedziToCzerwonaLinia() {
    let q = question()
    q.type("x")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "strong-secret")
    q.panel.press(.cmdEnter)
    #expect(q.m.sentence?.text == "looks like a secret · remove it")
    #expect(q.m.sentence?.tone == .red)
    #expect(width(q.m) <= 50)
  }

  @Test func odmowaPierwszyGestOtwieraPowodDrugiOdmawia() {
    let q = question()
    q.type("Use /v2")
    q.panel.press(.cmdDelete)
    #expect(q.t.posts("inbox/\(q1)/decline").isEmpty)            // pierwszy gest tylko otwiera krok powodu
    #expect(q.m.state == "decline?")
    #expect(q.m.stateTone == .amber)
    #expect(q.keyWords == ["↵ decline", "esc back"])
    #expect(q.texts.contains("› reason for Nora · optional"))
    #expect(q.texts.contains("Nora sees this line · 80 characters at most"))
    #expect(width(q.m) <= 50)
    // `esc back` wraca do odpowiedzi, której tekst nie przepada.
    q.panel.press(.esc)
    #expect(q.texts.contains("› Use /v2"))
    q.panel.perform(.armDecline)                                  // klik w „decline”
    q.type("Busy until Friday, ask Sam" + String(repeating: "!", count: 100))
    let shown = q.m.lines.compactMap { if case let .answerField(s, _, _) = $0 { return s } else { return nil } }.first ?? ""
    #expect(shown.count == 80)                                    // powód najwyżej 80 znaków
    q.t.ok("POST inbox/\(q1)/decline", ["ok": true, "state": "declined"])
    q.t.ok("GET inbox/\(q1)", card(state: "declined", remaining: 0, decline: shown, decided: t0 + 5 * 60_000))
    q.panel.press(.enter)
    #expect(q.t.posts("inbox/\(q1)/decline").first?["reason"] as? String == shown)
    #expect(q.m.state == "declined · 8:05")
    #expect(q.texts.contains("✗ \(shown)"))
    #expect(q.texts.contains("saved · Nora sees declined and this line"))
    #expect(q.keyWords == ["esc back"])
  }

  @Test func odmowaBezPowoduINiezapisana() {
    let q = question()
    q.panel.press(.cmdDelete)
    q.t.refuse("POST inbox/\(q1)/decline", 503, "not-saved")
    q.panel.press(.enter)
    #expect(q.t.posts("inbox/\(q1)/decline").first?.isEmpty == true)
    #expect(q.m.state == "decline?")
    #expect(q.m.sentence?.text == "not saved · nothing was sent")
    #expect(q.visible == ["⌘R retry", "↵ decline"])
    #expect(width(q.m) <= 50)
    q.t.ok("POST inbox/\(q1)/decline", ["ok": true, "state": "declined"])
    q.t.ok("GET inbox/\(q1)", card(state: "declined", remaining: 0, decided: t0))
    q.panel.press(.cmdR)
    #expect(q.m.state.hasPrefix("declined"))
    #expect(q.texts.contains("saved · Nora sees declined"))
  }

  /// Sam Enter nie wysyła odpowiedzi, ale w kroku powodu wysyła odmowę z powodem.
  @Test func samEnterNieWysylaOdpowiedziAleOdmawia() {
    let q = question()
    q.type("Use /v2")
    q.panel.press(.enter)
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    q.panel.press(.cmdDelete)
    q.type("Busy")
    q.t.ok("POST inbox/\(q1)/decline", ["ok": true, "state": "declined"])
    q.t.ok("GET inbox/\(q1)", card(state: "declined", remaining: 0, decline: "Busy", decided: t0))
    q.panel.press(.enter)
    #expect(q.t.posts("inbox/\(q1)/decline").first?["reason"] as? String == "Busy")
  }

  @Test func trescInnaNizPokazanaCzytaKarteOdNowa() {
    let q = question()
    q.type("Yes")
    let before = q.t.gets("inbox/\(q1)")
    q.t.refuse("POST inbox/\(q1)/answer", 409, "content-changed")
    q.panel.press(.cmdEnter)
    #expect(q.m.sentence?.text == "the question changed · read it again")
    #expect(q.m.sentence?.tone == .amber)
    #expect(q.t.gets("inbox/\(q1)") == before + 1)
    q.panel.press(.esc)                                           // esc zdejmuje zdanie, pytanie zostaje
    #expect(q.m.sentence == nil)
    #expect(q.m.state == "asks you")
  }

  @Test func zaDlugaOdpowiedzNieWychodzi() {
    let q = question()
    q.type(String(repeating: "a", count: MultiplayerQuestionPane.answerMax + 1))
    #expect(q.m.sentence?.text == "too long · 16,000 characters at most")
    q.panel.press(.cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
  }

  @Test func escLaterWracaDoSekcjiTekstZostajeDoZamknieciaOkna() {
    let q = question()
    q.type("draft")
    q.panel.press(.esc)
    #expect(q.m.title == "Multiplayer")
    #expect(q.m.focus == .person(nora))
    q.panel.openQuestion(q1)
    #expect(q.texts.contains("› draft"))
    q.panel.closed()
    q.panel.opened()
    q.panel.openQuestion(q1)
    #expect(q.texts.contains("› type your answer"))
  }

  @Test func kolejkaPytanTejSamejOsoby() {
    let q = QuestionHarness(inbox: [row(q1, delivered: t0), row(q2, delivered: t0 + 1_000)])
    q.t.ok("GET inbox/\(q2)", card(q2, quote: "Is the staging database back up?"))
    q.on()
    q.panel.openQuestion(q1)
    #expect(q.m.state == "asks you · 1 of 2")
    q.type("Yes")
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Yes", decided: t0))
    q.t.ok("GET inbox", ["ok": true, "inbox": [row(q1, state: "answered", remaining: 0), row(q2, delivered: t0 + 1_000)]])
    q.panel.press(.cmdEnter)
    #expect(q.m.state.hasPrefix("answered"))
    #expect(q.laters.map(\.0) == [2])
    q.laters.first?.1()
    #expect(q.m.state == "asks you")
    #expect(q.texts.contains("Is the staging database back up?"))
  }

  @Test func wynikPoRestarcieAplikacjiTakSamZKartyUslugi() {
    let q = question()
    q.type("Friday at 10.")
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Friday at 10.", decided: t0 + 60_000, seen: t0))
    q.t.ok("GET inbox", ["ok": true, "inbox": [row(q1, state: "answered", remaining: 0)]])
    q.panel.press(.cmdEnter)
    let before = q.m
    // Nowy obiekt panelu (restart aplikacji), te same odpowiedzi usługi: ten sam ekran.
    let fresh = q.makePanel()
    fresh.opened()
    fresh.openQuestion(q1)
    #expect(fresh.model == before)
    #expect(fresh.model.state == "answered · 8:01")
  }

  @Test func tekstOdOsobyBezZnakowSterujacychIZmianyKierunku() {
    let q = QuestionHarness()
    q.t.ok("GET inbox/\(q1)", card(quote: "Line one\u{202E}evil\u{0007}\nline two\u{200B}", name: "No\u{202E}ra\u{0000}",
                                   login: "nora\u{2066}@example.test"))
    q.on()
    q.panel.openQuestion(q1)
    #expect(q.m.title == "Multiplayer › Nora")
    #expect(q.texts.contains("verified by Tailscale · nora@example.test"))
    #expect(q.m.lines.contains(.quote("Line oneevil\nline two", done: false)))
  }

  @Test func niePokazujeKartyBezKluczaUslugiDlaInnegoWolajacego() {
    // `app-only` nie ma interfejsu: zdanie się nie pojawia, ale nic nie udaje sukcesu.
    let q = question()
    q.type("Yes")
    q.t.refuse("POST inbox/\(q1)/answer", 403, "app-only")
    q.panel.press(.cmdEnter)
    #expect(q.m.sentence == nil)
    #expect(q.m.state == "asks you")
  }

  // MARK: znak w pasie i powiadomienie

  @Test func strazWylaczonaNicNieCzytaNicNiePokazuje() {
    let t = FakeMPBodyTransport()
    let n = SpyNotifier()
    let w = MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: n, isOn: { false })
    w.tick()
    #expect(t.calls.isEmpty)
    #expect(w.band == nil)
    #expect(n.posted.isEmpty)
    // Panel przy wyłączonym Multiplayerze też nie czyta skrzynki.
    let q = QuestionHarness()
    q.panel.opened()
    q.panel.poll()
    #expect(q.t.gets("inbox") == 0)
  }

  @Test func pytanieDajeJednoPowiadomienieIZnakDoDecyzji() {
    let (t, n, wm) = watch([row(q1, remaining: 540_000)], metals: [nora: "amethyst"])
    var changes = 0
    wm.onChange = { changes += 1 }
    wm.tick()
    #expect(n.posted == [MultiplayerNotice(id: q1, title: "Nora asks you a question", body: "Open modularOS to answer · expires in 9 min",
                                           target: .question(q1))])
    #expect(!n.posted[0].body.contains("Which") && !n.posted[0].title.contains("@"))   // bez treści i loginu
    #expect(wm.band == MultiplayerBandAsk(peerId: nora, metal: "amethyst", count: 1, questionId: q1))
    #expect(changes == 1)
    wm.tick()
    #expect(n.posted.count == 1)                                  // bez przypomnień
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1, remaining: 500_000), row(q2, delivered: t0 + 5)]])
    wm.tick()
    #expect(wm.band?.count == 2)
    #expect(n.posted.count == 1)                                  // ta sama para, nic jeszcze nie obejrzane
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1, state: "answered", remaining: 0), row(q2, state: "declined", remaining: 0)]])
    wm.tick()
    #expect(wm.band == nil)
  }

  @Test func piecPytanJednejParyJednoPowiadomieniePoObejrzeniuSzosteDrugie() {
    let five = (1...5).map { row(qid($0), delivered: t0 + Double($0)) }
    let (t, n, w) = watch(five)
    w.tick()
    #expect(n.posted.map(\.target) == [.question(qid(1))])
    #expect(w.band?.count == 5)
    #expect(w.band?.questionId == qid(1))
    w.tick()
    #expect(n.posted.count == 1)
    // Obejrzane wszystkie pięć: wciąż czekają (znak stoi), ale nowego powiadomienia nie ma.
    let seen = (1...5).map { row(qid($0), delivered: t0 + Double($0), seen: t0 + 10) }
    t.ok("GET inbox", ["ok": true, "inbox": seen])
    w.tick()
    #expect(n.posted.count == 1)
    #expect(w.band?.count == 5)
    // Szóste, nieobejrzane: drugie powiadomienie.
    t.ok("GET inbox", ["ok": true, "inbox": seen + [row(qid(6), delivered: t0 + 20)]])
    w.tick()
    #expect(n.posted.map(\.target) == [.question(qid(1)), .question(qid(6))])
    #expect(w.band?.count == 6)
    // Druga para ma własne powiadomienie.
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora"), peer(sam, "Sam", login: "sam@example.test")]])
    t.ok("GET inbox", ["ok": true, "inbox": seen + [row(qid(6), delivered: t0 + 20), row(qid(7), peer: sam, delivered: t0 + 30)]])
    w.tick()
    #expect(n.posted.count == 3)
    #expect(n.posted.last?.title == "Sam asks you a question")
  }

  @Test func bezPowiadomieniaGdyCzlowiekCzytaToPytanie() {
    let (_, n, w) = watch([row(q1)], showing: { $0 == .question(q1) })
    w.tick()
    #expect(n.posted.isEmpty)
    #expect(w.band?.questionId == q1)                             // znak stoi także wtedy
  }

  @Test func zaproszeniaBezPowiadomieniaSystemowego() {
    let invites = [peer(sam, "sam-studio", "invited-in", login: "sam@example.test"),
                   peer("peer_0000000000000003", "nora-studio", "invited-in", login: "x@example.test"),
                   peer("peer_0000000000000004", "kai-air", "invited-in", login: "y@example.test")]
    let (_, n, w) = watch([], peers: invites)
    w.tick()
    w.tick()
    #expect(n.posted.isEmpty)
    #expect(w.band == nil)
  }

  // MARK: prośba o parę z własnego linku

  @Test func prosbaOParezWlasnegoLinkuDajeJednoPowiadomienieKodemZadnego() {
    let kai = "peer_0000000000000004"
    let (t, n, w) = watch([], peers: [peer(sam, "Sam", "invited-in", login: "sam@example.test", viaLink: true),
                                      peer(kai, "Kai", "invited-in", login: "kai@example.test")])
    w.tick()
    #expect(n.posted == [MultiplayerNotice(id: "pair.\(sam)", title: "Sam opened your invite", body: "Open modularOS to connect",
                                           target: .pair(sam))])
    // Bez loginu, linku, kodu i treści; zaproszenie kodem (Kai) bez powiadomienia; znaku pytań nie ma.
    #expect(!n.posted[0].title.contains("@") && !n.posted[0].body.contains("@") && !n.posted[0].body.contains("modularos://"))
    #expect(w.band == nil)
    w.tick()
    w.tick()
    #expect(n.posted.count == 1)                                  // bez przypomnień
    // Connect (para aktywna): powiadomienie znika, nowego nie ma.
    t.ok("GET peers", ["ok": true, "peers": [peer(sam, "Sam", login: "sam@example.test"),
                                             peer(kai, "Kai", "invited-in", login: "kai@example.test")]])
    w.tick()
    #expect(n.withdrawn == ["pair.\(sam)"])
    #expect(n.posted.count == 1)
    // Decline (para usunięta) przy kolejnej prośbie z linku: jedno powiadomienie, potem zdjęte, nic więcej.
    let lee = "peer_0000000000000005"
    t.ok("GET peers", ["ok": true, "peers": [peer(lee, "Lee", "invited-in", login: "lee@example.test", viaLink: true)]])
    w.tick()
    #expect(n.posted.map(\.target) == [.pair(sam), .pair(lee)])
    t.ok("GET peers", ["ok": true, "peers": []])
    w.tick()
    w.tick()
    #expect(n.withdrawn == ["pair.\(sam)", "pair.\(lee)"])
    #expect(n.posted.count == 2)
  }

  @Test func prosbaOParePrzyjetaPrzedOdczytemNieDajePowiadomienia() {
    // Już przyjęta (aktywna) albo odrzucona (nie ma jej) w chwili odczytu: nic.
    let (_, n, w) = watch([], peers: [peer(sam, "Sam", login: "sam@example.test", viaLink: true)])
    w.tick()
    let (_, n2, w2) = watch([], peers: [])
    w2.tick()
    #expect(n.posted.isEmpty && n2.posted.isEmpty)
  }

  @Test func prosbaOPareBezPowiadomieniaGdyKartaStoiIPoRestarcie() {
    let invite = [peer(sam, "Sam", "invited-in", login: "sam@example.test", viaLink: true)]
    let (_, n, w) = watch([], peers: invite, showing: { $0 == .pair(sam) })
    w.tick()
    #expect(n.posted.isEmpty)
    // Powiadomienie z poprzedniego uruchomienia wisi: drugiego nie ma.
    let (_, n2, w2) = watch([], peers: invite)
    w2.adopt(["pair.\(sam)"])
    w2.tick()
    #expect(n2.posted.isEmpty && n2.withdrawn.isEmpty)
  }

  @Test func prosbaOPareNieZnikaINieWracaPrzyBrakuOdczytuPar() {
    let (t, n, w) = watch([], peers: [peer(sam, "Sam", "invited-in", login: "sam@example.test", viaLink: true)])
    w.tick()
    #expect(n.posted.count == 1)
    t.replies["GET peers"] = (.failed, nil)
    w.tick()
    #expect(n.withdrawn.isEmpty)
    t.ok("GET peers", ["ok": true, "peers": [peer(sam, "Sam", "invited-in", login: "sam@example.test", viaLink: true)]])
    w.tick()
    #expect(n.posted.count == 1)
  }

  // MARK: powiadomienie nie przepada (zgoda systemu)

  @Test func wpisOPowiadomieniuDopieroPoUdanymDodaniu() {
    let (_, n, w) = watch([row(q1)])
    n.hold = true
    w.tick()
    w.tick()
    #expect(n.pending.count == 1)                                 // jedno dodanie w drodze, bez drugiego
    #expect(n.posted.isEmpty)
    n.finish()
    #expect(n.posted.map(\.id) == [q1])
    w.tick()
    #expect(n.posted.count == 1 && n.pending.isEmpty)
    // Dodanie w drodze kończy się odmową systemu: wpisu nie ma, więc po zgodzie ta para dostaje swoje jedno
    // powiadomienie (wpis zrobiony przed dostarczeniem zgubiłby je na zawsze).
    let (_, n2, w2) = watch([row(q2, peer: sam)], peers: [peer(sam, "Sam", login: "sam@example.test")])
    n2.hold = true
    n2.allowed = false
    w2.tick()
    n2.finish()
    #expect(n2.posted.isEmpty && n2.refused.map(\.id) == [q2])
    n2.allowed = true
    w2.tick()
    w2.tick()
    #expect(n2.posted.map(\.id) == [q2], "po zgodzie jedno powiadomienie")
  }

  @Test func odmowaSystemuPotemZgodaKazdaCzekajacaPozycjaDostajeJednoPowiadomienie() {
    let (t, n, w) = watch([row(q1), row(q2, peer: sam, delivered: t0 + 5, kind: "ask-agent")],
                          peers: [peer(nora, "Nora"), peer(sam, "Sam", login: "sam@example.test"),
                                  peer("peer_0000000000000005", "Lee", "invited-in", login: "lee@example.test", viaLink: true)])
    n.allowed = false
    w.tick()
    #expect(n.refused.map(\.id) == [q1, q2, "pair.peer_0000000000000005"])
    #expect(n.posted.isEmpty)
    for _ in 0..<5 { w.tick() }
    #expect(n.refused.count == 3, "bez ponawiania co takt")       // bez pętli
    #expect(w.band?.count == 2)                                   // znak stoi mimo odmowy
    // Zgoda pojawia się w ustawieniach systemu: każda czekająca pozycja dostaje swoje jedno powiadomienie.
    n.allowed = true
    w.tick()
    w.tick()
    #expect(n.posted.map(\.id).sorted() == [q1, q2, "pair.peer_0000000000000005"].sorted())
    for _ in 0..<5 { w.tick() }
    #expect(n.posted.count == 3)                                  // bez przypomnień
    #expect(n.refused.count == 3)
    // Pozycja, która przestała czekać przed zgodą, nie dostaje powiadomienia.
    let (t2, n2, w2) = watch([row(q1)])
    n2.allowed = false
    w2.tick()
    t2.ok("GET inbox", ["ok": true, "inbox": [row(q1, state: "answered", remaining: 0)]])
    w2.tick()
    n2.allowed = true
    w2.tick()
    w2.tick()
    #expect(n2.posted.isEmpty)
    _ = t
  }

  /// Błąd dodania mimo zgody systemu: bez ponawiania co takt; najwyżej trzy kolejne próby z rosnącym odstępem
  /// (30 s, 2 min, 10 min), potem cisza do następnej zmiany stanu pozycji. Pytania i prośba o parę z linku osobno.
  @Test func bladDodaniaMimoZgodyKilkaProbZRosnacymOdstepemPotemCisza() {
    let lee = "peer_0000000000000005"
    let t = FakeMPBodyTransport()
    t.ok("GET status", status())
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora"), peer(lee, "Lee", "invited-in", login: "lee@example.test", viaLink: true)]])
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1)]])
    let n = SpyNotifier()
    n.failAdds = true
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let w = MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: n, isOn: { true }, now: { clock })
    func tries(_ id: String) -> Int { n.refused.filter { $0.id == id }.count }
    func ticks(_ k: Int = 20) { for _ in 0..<k { w.tick() } }
    let pair = "pair." + lee
    ticks()
    #expect(tries(q1) == 1 && tries(pair) == 1, "bez ponawiania co takt: \(tries(q1)) \(tries(pair))")
    var want = 1
    for wait in MultiplayerInboxWatch.errorBackoff {
      clock.addTimeInterval(wait - 1)
      ticks()
      #expect(tries(q1) == want && tries(pair) == want, "przed upływem \(wait) s bez próby")
      clock.addTimeInterval(1)
      ticks()
      want += 1
      #expect(tries(q1) == want && tries(pair) == want, "po \(wait) s jedna próba")
    }
    #expect(want == 1 + MultiplayerInboxWatch.errorRetries)
    // Po wyczerpaniu prób: cisza, także po tygodniu.
    clock.addTimeInterval(7 * 86_400)
    ticks(40)
    #expect(tries(q1) == want && tries(pair) == want, "cisza do zmiany stanu")
    #expect(n.posted.isEmpty)
    #expect(w.band?.count == 1, "znak stoi mimo błędu")
    // Zmiana stanu: pierwsze pytanie obejrzane, drugie nowe od tej samej osoby — nowa pozycja dostaje swoje próby.
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1, seen: t0 + 1), row(q2, delivered: t0 + 5)]])
    ticks()
    #expect(tries(q2) == 1)
    // Centrum powiadomień znowu przyjmuje: następna próba po odstępie dodaje powiadomienie raz.
    n.failAdds = false
    clock.addTimeInterval(MultiplayerInboxWatch.errorBackoff[0])
    ticks()
    #expect(n.posted.map(\.id) == [q2])
    // Prośba z linku nadal cicho (jej stan się nie zmienił); po zakończeniu i nowej prośbie znowu próbuje.
    #expect(tries(pair) == want)
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora")]])
    ticks(2)
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora"), peer(lee, "Lee", "invited-in", login: "lee@example.test", viaLink: true)]])
    ticks(2)
    #expect(n.posted.map(\.id).contains(pair), "nowa prośba po zakończeniu poprzedniej: powiadomienie")
  }

  @Test func przyWylaczonymPrzyjmowaniuNicOdOsobPoWlaczeniuPowiadomienieWraca() {
    let (t, n, w) = watch([row(q1), row(q2, peer: sam, delivered: t0 + 5)],
                          peers: [peer(nora, "Nora"), peer(sam, "Sam", login: "sam@example.test")], accept: false)
    w.tick()
    w.tick()
    #expect(n.posted.isEmpty)
    #expect(w.band == nil)
    #expect(w.waiting.isEmpty)
    t.ok("GET status", status(accept: true))
    w.tick()
    #expect(n.posted.map(\.target) == [.question(q1), .question(q2)])
    #expect(w.band?.count == 2)
    // Ponowne wyłączenie gasi znak, a po kolejnym włączeniu te same pytania nie powiadamiają drugi raz.
    t.ok("GET status", status(accept: false))
    w.tick()
    #expect(w.band == nil)
    t.ok("GET status", status(accept: true))
    w.tick()
    #expect(n.posted.count == 2)
    #expect(w.band?.count == 2)
  }

  @Test func inneRodzajeProsbBezZnakuIPowiadomienia() {
    // Prośba do agenta ma ekran i znak (`MultiplayerAgentRequestTests`); rodzaje bez ekranu nic nie dają.
    let (_, n, w) = watch([row(q2, delivered: t0 + 5, kind: "review-attachment"), row(q1, kind: "always-open")])
    w.tick()
    #expect(n.posted.isEmpty)
    #expect(w.band == nil)
    #expect(w.waiting.isEmpty)
  }

  @Test func powiadomienieZnikaGdyPytanieJuzNieCzeka() {
    let three = [row(q1), row(qid(3), peer: sam, delivered: t0 + 1), row(qid(4), peer: "peer_0000000000000004", delivered: t0 + 2)]
    let (t, n, w) = watch(three, peers: [peer(nora, "Nora"), peer(sam, "Sam", login: "sam@example.test"),
                                         peer("peer_0000000000000004", "Kai", login: "kai@example.test")])
    w.tick()
    #expect(n.posted.map(\.id) == [q1, qid(3), qid(4)])
    #expect(n.withdrawn.isEmpty)
    // Odpowiedź, odmowa i wygaśnięcie: każde powiadomienie znika raz.
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1, state: "answered", remaining: 0), row(qid(3), peer: sam, delivered: t0 + 1),
                                            row(qid(4), peer: "peer_0000000000000004", delivered: t0 + 2)]])
    w.tick()
    #expect(n.withdrawn == [q1])
    t.ok("GET inbox", ["ok": true, "inbox": [row(qid(3), peer: sam, state: "declined", remaining: 0),
                                            row(qid(4), peer: "peer_0000000000000004", remaining: 0)]])
    w.tick()
    #expect(n.withdrawn == [q1, qid(3), qid(4)])
    w.tick()
    #expect(n.withdrawn.count == 3)
    #expect(n.posted.count == 3)
  }

  @Test func powiadomienieZnikaPrzyWylaczonymPrzyjmowaniuIWylaczonymMultiplayerze() {
    let t = FakeMPBodyTransport()
    t.ok("GET status", status(accept: true))
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora")]])
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1)]])
    let n = SpyNotifier()
    var on = true
    let w = MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: n, isOn: { on })
    w.tick()
    #expect(n.posted.map(\.id) == [q1])
    // `acceptRequests:false`: nic od osób, więc i powiadomienia z imieniem z tamtego Maca.
    t.ok("GET status", status(accept: false))
    w.tick()
    #expect(n.withdrawn == [q1])
    #expect(w.band == nil)
    // Po włączeniu to samo pytanie nie powiadamia drugi raz; znak wraca.
    t.ok("GET status", status(accept: true))
    w.tick()
    #expect(n.posted.count == 1)
    #expect(w.band?.questionId == q1)
    // Usługa mówi `enabled:false`: powiadomienia nie istnieją.
    let (t2, n2, w2) = watch([row(q1)])
    w2.tick()
    #expect(n2.posted.map(\.id) == [q1])
    var off = status(accept: true)
    off["enabled"] = false
    t2.ok("GET status", off)
    w2.tick()
    #expect(n2.withdrawn == [q1])
    on = false
    w.tick()
    #expect(n.withdrawn == [q1])                                  // nic już nie wisiało
    // Usługa bez odpowiedzi: znak znika, powiadomienie zostaje (klik i tak czyta status od nowa).
    let (t3, n3, w3) = watch([row(q1)])
    w3.tick()
    t3.replies["GET status"] = (.failed, nil)
    w3.tick()
    #expect(w3.band == nil)
    #expect(n3.withdrawn.isEmpty)
  }

  @Test func przelacznikMultiplayeraWylaczonyZdejmujeWszystkiePowiadomienia() {
    let t = FakeMPBodyTransport()
    t.ok("GET status", status(accept: true))
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora"), peer(sam, "Sam", login: "sam@example.test")]])
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1), row(q2, peer: sam, delivered: t0 + 5)]])
    let n = SpyNotifier()
    var on = true
    let w = MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: n, isOn: { on })
    w.tick()
    #expect(n.posted.count == 2)
    on = false
    let calls = t.calls.count
    w.tick()
    #expect(n.withdrawn == [q1, q2])
    #expect(t.calls.count == calls)                               // wyłączony nic nie czyta
    #expect(w.band == nil)
  }

  /// Etap 4: prośby agentów tego Maca czekające na „Send” (`asksWaiting` z `GET board`) liczy licznik w pasku menu;
  /// bez znaku i bez powiadomienia, także przy wyłączonym przyjmowaniu pytań od osób; bez odczytu zostaje poprzednia
  /// liczba; wyłączony Multiplayer = zero i nic nie czyta.
  @Test func prosbyAgentowCzekajaceNaSendDoliczaLicznik() {
    let (t, n, w) = watch([], accept: false)
    var changes = 0
    w.onChange = { changes += 1 }
    t.ok("GET board", ["ok": true, "enabled": true, "inbox": [], "outbox": [], "proposals": 0, "asksWaiting": 2,
                       "asksWaitingPeers": [nora]])
    w.tick()
    #expect(w.asksWaiting == 2 && w.band == nil && w.waiting.isEmpty)
    #expect(w.asksWaitingPeers == [nora], "kropka przy osobie w kolumnie People")
    #expect(n.posted.isEmpty)
    #expect(changes == 1)
    #expect(NotchVisibility.waitingCount(asks: (w.band?.count ?? 0) + w.asksWaiting, pairing: false, multiplayerOn: true) == 2)
    // Ta sama liczba: bez zmiany. Usługa bez odpowiedzi na `board`: liczba zostaje.
    w.tick()
    #expect(changes == 1)
    t.replies["GET board"] = (.failed, nil)
    w.tick()
    #expect(w.asksWaiting == 2)
    // Starsza usługa bez pola: zero.
    t.ok("GET board", ["ok": true, "enabled": true, "inbox": [], "outbox": []])
    w.tick()
    #expect(w.asksWaiting == 0 && w.asksWaitingPeers.isEmpty && changes == 2)
    // Wyłączony Multiplayer: zero i nic nie czyta.
    var on = true
    let t2 = FakeMPBodyTransport()
    t2.ok("GET status", status(accept: true))
    t2.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora")]])
    t2.ok("GET inbox", ["ok": true, "inbox": []])
    t2.ok("GET board", ["ok": true, "asksWaiting": 1])
    let w2 = MultiplayerInboxWatch(client: MultiplayerClient(transport: t2), notifier: SpyNotifier(), isOn: { on })
    w2.tick()
    #expect(w2.asksWaiting == 1)
    on = false
    let calls = t2.calls.count
    w2.tick()
    #expect(w2.asksWaiting == 0 && t2.calls.count == calls)
  }

  @Test func powiadomieniaZPoprzedniegoUruchomieniaStraznikPrzejmuje() {
    // Po restarcie aplikacji w Centrum powiadomień wisi powiadomienie o q1: bez drugiego dla tej pary, zdjęte po odpowiedzi.
    let (t, n, w) = watch([row(q1)])
    w.adopt([q1])
    w.tick()
    #expect(n.posted.isEmpty)
    #expect(w.band?.questionId == q1)
    t.ok("GET inbox", ["ok": true, "inbox": [row(q1, state: "answered", remaining: 0)]])
    w.tick()
    #expect(n.withdrawn == [q1])
    // Pytanie, które w międzyczasie przestało czekać, znika przy pierwszym odczycie.
    let (_, n2, w2) = watch([])
    w2.adopt([q2])
    w2.tick()
    #expect(n2.withdrawn == [q2])
  }

  // MARK: wyłączone przyjmowanie i inne rodzaje w modelu sekcji

  @Test func kartaZOdczytuSprzedUtratyStatusuNieWchodzi() {
    // Warstwa w odczycie karty: karta, która przyszła, gdy panel już nie ma odczytanego statusu, nie wchodzi i nie
    // woła `seen` (łańcuch status → karta tu nie chroni, bo status był włączony w chwili wysłania).
    let q = QuestionHarness()
    q.on()
    q.t.held = ["GET inbox/\(q1)"]
    q.panel.openQuestion(q1)
    #expect(q.t.waiting.count == 1)
    q.t.replies["GET status"] = (.failed, nil)
    q.panel.poll()
    #expect(q.panel.input.status == nil)
    q.t.release()
    #expect(q.panel.input.question?.card == nil)
    #expect(!q.texts.contains { $0.contains("refunds") })
    #expect(q.t.posts("inbox/\(q1)/seen").isEmpty)
  }

  @Test func otwarciePrzyOdczytanymWylaczonymPrzyjmowaniuNicNiePokazuje() {
    // Warstwa w `openQuestion`: przy odczytanym `acceptRequests:false` ekran nie staje nawet na chwilę, zanim
    // przyjdzie następny status.
    let q = QuestionHarness(st: status(accept: false))
    q.on()
    #expect(q.panel.input.status?.acceptRequests == false)
    q.t.held = ["GET status"]
    q.panel.openQuestion(q1)
    #expect(q.panel.input.question == nil)
    #expect(q.m.title == "Multiplayer")
    q.t.release()
    #expect(q.panel.input.question == nil)
    #expect(q.t.gets("inbox/\(q1)") == 0)
    #expect(q.t.posts("inbox/\(q1)/seen").isEmpty)
  }

  @Test func wierszOsobyPrzyWylaczonymPrzyjmowaniuBezAsksYouSamaLiczba() {
    let q = QuestionHarness(inbox: [row(q1), row(q2, delivered: t0 + 5)], st: status(accept: false))
    q.on()
    q.panel.focus(.person(nora))
    let r = personRows(q.m).first { $0.peerId == nora }
    #expect(r != nil)
    #expect(r?.state.contains("asks you") == false)
    #expect(!q.keyWords.contains("↵ answer"))
    #expect(q.texts.contains("2 questions wait · turn on to see them"))
    #expect(!q.texts.contains { $0.contains("Which") })
    // Ekran pytania się nie otwiera (klik w stare powiadomienie).
    q.panel.openQuestion(q1)
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q1)") == 0)
    let one = QuestionHarness(st: status(accept: false))
    one.on()
    #expect(one.texts.contains("1 question waits · turn on to see it"))
  }

  @Test func ekranPytaniaZamykaSieGdyPrzyjmowanieWylaczono() {
    let q = question()
    q.type("draft")
    #expect(q.m.title == "Multiplayer › Nora")
    q.t.ok("GET status", status(accept: false))
    q.panel.poll()
    #expect(q.m.title == "Multiplayer")
    #expect(q.m.focus == .peopleSwitch)
    #expect(!q.texts.contains { $0.contains("Which") })
    // Po włączeniu pytanie wraca, a niewysłany tekst z nim.
    q.t.ok("GET status", status(accept: true))
    q.panel.poll()
    q.panel.openQuestion(q1)
    #expect(q.texts.contains("› draft"))
  }

  @Test func ekranPytaniaZamykaSieGdyMultiplayerWylaczonoPozaPanelem() {
    let q = question()
    q.type("draft")
    #expect(q.texts.contains { $0.contains("Which") })
    _ = q.h.vault.disable()
    // Odczyt co 2 s nie dotyka pęku kluczy: wyłączenie poza panelem widać po następnym odczycie pęku, który pada
    // z gestu (tu `check again`); gest na ekranie najpierw czyta pęk i zdejmuje ekran, zanim cokolwiek wyjdzie.
    q.panel.poll()
    q.panel.perform(.checkAgain)
    #expect(q.panel.input.question == nil)
    #expect(q.m.title == "Multiplayer")
    #expect(!q.texts.contains { $0.contains("Which") })
    // Po ponownym włączeniu niewysłany tekst wraca z pytaniem.
    q.panel.perform(.turnOn)
    q.panel.openQuestion(q1)
    #expect(q.texts.contains("› draft"))
  }

  /// Karta pod wcięciem po kliknięciu, gdy Multiplayer na tym Macu przestał działać: decyzja to zdanie „Multiplayer is
  /// off on this Mac.” z „Open Settings”, nie znikanie; panel nie ma wtedy nic od osoby (treści ani imienia).
  @Test func kartaPrzyWylaczonymMultiplayerzeMowiToZamiastZnikac() {
    #expect(RightQuestionOff.next(on: false, stands: true) == .off)
    #expect(RightQuestionOff.next(on: false, stands: false) == .off)
    #expect(RightQuestionOff.next(on: true, stands: true) == .stand)
    #expect(RightQuestionOff.next(on: true, stands: false) == .close)
    let q = question()
    #expect(RightQuestionOff.next(on: MultiplayerPane.isOn(q.panel.input), stands: q.panel.questionCardStands) == .stand)
    _ = q.h.vault.disable()
    q.panel.perform(.checkAgain)
    #expect(!q.panel.questionCardStands && q.panel.input.question == nil)
    #expect(RightQuestionOff.next(on: MultiplayerPane.isOn(q.panel.input), stands: q.panel.questionCardStands) == .off)
    #expect(!RightQuestionOff.sentence.contains("Nora") && !RightQuestionOff.sentence.contains("Which"))
  }

  @Test func gestPoWylaczeniuMultiplayeraPozaPanelemNiczegoNieWysyla() {
    let q = question()
    q.type("Use /v2/refunds")
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    _ = q.h.vault.disable()
    // Przed odczytem co 2 s: gest najpierw czyta sejf i zdejmuje ekran.
    q.panel.press(.cmdEnter)
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    #expect(q.panel.input.question == nil)
    #expect(!q.texts.contains { $0.contains("Which") })
  }

  @Test func modelPrzyWylaczonymMultiplayerzeNieRysujePytania() {
    let q = question()
    var i = q.panel.input
    #expect(i.question != nil)
    i.disablePending = true
    let m = MultiplayerPanel.model(i, zone: TimeZone(identifier: "UTC")!)
    #expect(m.title == "Multiplayer")
    #expect(!m.lines.contains { if case let .quote(s, _) = $0 { return s.contains("Which") } else { return false } })
  }

  @Test func klikPrzedOdczytemStatusuCzekaINicNieCzytaPrzyWylaczonymPrzyjmowaniu() {
    // Klik w stare powiadomienie: okno otwiera się, `GET status` jeszcze w drodze, a usługa ma przyjmowanie wyłączone.
    let q = QuestionHarness(st: status(accept: false))
    q.t.held = ["GET status"]
    q.on()
    q.panel.openQuestion(q1)
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q1)") == 0)
    #expect(q.t.posts("inbox/\(q1)/seen").isEmpty)
    #expect(!q.texts.contains { $0.contains("Which") })
    q.t.release()
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q1)") == 0)
    #expect(q.t.posts("inbox/\(q1)/seen").isEmpty)
    #expect(!q.texts.contains { $0.contains("Which") })
    // Pytanie nie czeka dalej: późniejsze włączenie przyjmowania samo ekranu nie otwiera.
    q.t.ok("GET status", status(accept: true))
    q.panel.poll()
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q1)") == 0)
  }

  @Test func klikPrzedOdczytemStatusuOtwieraEkranPoPrzyjmowaniuWlaczonym() {
    let q = QuestionHarness()
    q.t.held = ["GET status"]
    q.on()
    q.panel.openQuestion(q1)
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q1)") == 0)
    q.t.release()
    #expect(q.m.title == "Multiplayer › Nora")
    #expect(q.m.lines.contains(.quote("Which endpoint do you use for refunds?", done: false)))
    #expect(q.t.gets("inbox/\(q1)") == 1)
    #expect(q.t.posts("inbox/\(q1)/seen").count == 1)
  }

  @Test func statusZPoprzedniegoOtwarciaOknaNiczegoNiePrzepuszcza() {
    let q = QuestionHarness(inbox: [row(q1), row(q2, delivered: t0 + 5)])
    q.t.ok("GET inbox/\(q2)", card(q2, quote: "Is the staging database back up?"))
    q.t.ok("POST inbox/\(q2)/seen", ["ok": true, "seenAt": t0])
    q.on()
    #expect(q.panel.input.status?.acceptRequests == true)
    q.panel.closed()
    #expect(q.panel.input.status == nil)
    // Przyjmowanie wyłączono, gdy okno było zamknięte; nowe okno, status w drodze, klik w powiadomienie.
    q.t.ok("GET status", status(accept: false))
    q.t.held = ["GET status"]
    q.panel.opened()
    q.panel.openQuestion(q2)
    q.t.release()
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q2)") == 0)
    #expect(q.t.posts("inbox/\(q2)/seen").isEmpty)
    #expect(!q.texts.contains { $0.contains("staging") })
  }

  @Test func kartaISeenDopieroPoSwiezymStatusie() {
    // Panel pamięta przyjmowanie włączone, a usługa ma je już wyłączone: karta nie jest czytana, `seen` nie idzie.
    let q = QuestionHarness()
    q.on()
    q.t.ok("GET status", status(accept: false))
    q.panel.openQuestion(q1)
    #expect(q.m.title == "Multiplayer")
    #expect(q.t.gets("inbox/\(q1)") == 0)
    #expect(q.t.posts("inbox/\(q1)/seen").isEmpty)
    #expect(!q.texts.contains { $0.contains("Which") })
    // Karta czytana zawsze po statusie (łańcuch status → karta).
    q.t.ok("GET status", status(accept: true))
    q.panel.poll()
    q.panel.openQuestion(q1)
    let order = q.t.calls.map { "\($0.method) \($0.path)" }
    let card = order.firstIndex(of: "GET inbox/\(q1)")
    #expect(card != nil)
    #expect(card.map { order[$0 - 1] } == "GET status")
  }

  @Test func wierszOsobyInneRodzajeBezAsksYouZPominieciemFiltraPanelu() {
    let q = QuestionHarness(inbox: [])
    q.on()
    q.panel.focus(.person(nora))
    // Prośba do agenta daje własny stan wiersza (`asks your agent`, `MultiplayerAgentRequestTests`).
    for kind in ["review-attachment", "always-open"] {
      var i = q.panel.input
      i.inbox = [MultiplayerInboxRow(id: q1, peerId: nora, from: .init(displayName: "Nora", login: "nora@example.test"),
                                     kind: kind, deliveredAt: t0)]
      let m = MultiplayerPane.make(i)
      let r = personRows(m).first { $0.peerId == nora }
      #expect(r?.state.contains("asks you") == false, "\(kind)")
      #expect(!m.keys.contains { $0.action == .openQuestion(q1) }, "\(kind)")
      // Kontrola: ten sam wiersz z rodzajem `ask-person` daje `asks you`.
      i.inbox[0].kind = "ask-person"
      let ok = MultiplayerPane.make(i)
      #expect(personRows(ok).first { $0.peerId == nora }?.state.hasPrefix("asks you") == true)
    }
  }

  @Test func znakWPasieDokladaJednaKomorkeNaKoncuPrawegoSkrzydla() {
    var s = WidgetViewState.empty
    s.right = [.tab(id: "a", name: "A", hue: .green, dimmed: false), .tab(id: "b", name: "B", hue: .amber, dimmed: false)]
    s.rightWing = WidgetBandLayout.width(s.right)
    let left = s.left, lw = s.leftWing
    #expect(s.withPersonAsk(nil) == s)
    let a = s.withPersonAsk(MultiplayerBandAsk(peerId: nora, metal: "patina", count: 1, questionId: q1))
    #expect(Array(a.right.prefix(2)) == s.right)                  // kolejność reszty bez zmian
    #expect(a.right.last == .personAsk(peerId: nora, metal: "patina", count: 1, questionId: q1))
    #expect(a.rightWing == WidgetBandLayout.width(a.right))
    #expect(a.rightWing == s.rightWing + WidgetLayout.dotGap + 27)
    #expect(a.left == left && a.leftWing == lw)
    let frames = WidgetBandLayout.frames(a.right, in: CGRect(x: 0, y: 0, width: 200, height: 32), leading: false)
    #expect(frames.last?.size == CGSize(width: 27, height: 22))
  }

  // MARK: klawiatura drogą widoku (`MPKeyEvent` → `MultiplayerPanel.key`)

  @Test func spacjaWPoluOdpowiedziIPowoduJestZnakiem() {
    let q = question()
    q.keys("Friday at 10")
    #expect(q.field == "Friday at 10")
    q.panel.key(MPKeyEvent(.space, " ", isRepeat: true))           // przytrzymana spacja też pisze
    #expect(q.field == "Friday at 10 ")
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    #expect(q.t.posts("inbox/\(q1)/decline").isEmpty)
    q.panel.key(MPKeyEvent(.delete, command: true))                // ⌘⌫: krok powodu
    q.keys("Busy now")
    #expect(q.field == "Busy now")
    #expect(q.t.posts("inbox/\(q1)/decline").isEmpty)
    // Po wysłaniu idzie tekst ze spacjami.
    q.panel.key(MPKeyEvent(.escape))
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Friday at 10 ", decided: t0))
    q.panel.key(MPKeyEvent(.enter, command: true))
    #expect(q.t.posts("inbox/\(q1)/answer").first?["text"] as? String == "Friday at 10 ")
  }

  @Test func kazdyKlawiszWPoluOdpowiedzi() {
    let q = question()
    q.keys("Use v2")
    q.panel.key(.text("s", isRepeat: true))                         // powtórzenie litery pisze
    #expect(q.field == "Use v2s")
    q.panel.key(MPKeyEvent(.delete))                               // ⌫ kasuje
    q.panel.key(MPKeyEvent(.delete, isRepeat: true))               // przytrzymany ⌫ kasuje dalej
    #expect(q.field == "Use v")
    q.keys("2")
    q.panel.key(MPKeyEvent(.enter))                                // sam Enter: nic
    q.panel.key(MPKeyEvent(.enter, isRepeat: true))
    q.panel.key(MPKeyEvent(.tab))                                  // Tab: nic
    #expect(q.field == "Use v2")
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    #expect(q.m.title == "Multiplayer › Nora")
    q.panel.key(MPKeyEvent(.enter, shift: true))                   // ⇧↵: nowy wiersz
    q.panel.key(MPKeyEvent(.character, "v", command: true), pasteboard: { "since Monday" })
    #expect(q.field == "Use v2\nsince Monday")
    #expect(q.panel.key(MPKeyEvent(.character, "w", command: true)) == false)   // inne skróty z ⌘ zostają dla systemu
    // Przytrzymany ⌘↵ i ⌘⌫ nie robią niczego z linii klawiszy.
    q.panel.key(MPKeyEvent(.enter, command: true, isRepeat: true))
    q.panel.key(MPKeyEvent(.delete, command: true, isRepeat: true))
    #expect(q.t.posts("inbox/\(q1)/answer").isEmpty)
    #expect(q.m.state == "asks you")
    // Esc: `later`, tekst wraca przy ponownym otwarciu.
    q.panel.key(MPKeyEvent(.escape))
    #expect(q.m.title == "Multiplayer")
    q.panel.openQuestion(q1)
    #expect(q.field == "Use v2\nsince Monday")
    q.t.ok("POST inbox/\(q1)/answer", ["ok": true, "state": "answered", "masked": 0])
    q.t.ok("GET inbox/\(q1)", card(state: "answered", remaining: 0, answer: "Use v2\nsince Monday", decided: t0))
    q.panel.key(MPKeyEvent(.enter, command: true))                 // ⌘↵ wysyła raz
    q.panel.key(MPKeyEvent(.enter, command: true))
    #expect(q.t.posts("inbox/\(q1)/answer").count == 1)
    #expect(q.m.state.hasPrefix("answered"))
    q.keys("x ")                                                   // po wyniku pole nie przyjmuje znaków
    #expect(q.field == nil)
  }

  @Test func kazdyKlawiszWPoluPowodu() {
    let q = question()
    q.panel.key(MPKeyEvent(.delete, command: true))
    #expect(q.m.state == "decline?")
    q.keys("Busy")
    q.panel.key(MPKeyEvent(.enter, shift: true))                   // ⇧↵: powód ma jeden wiersz
    q.panel.key(MPKeyEvent(.tab))
    q.panel.key(MPKeyEvent(.character, "v", command: true), pasteboard: { " until\nFriday" })
    #expect(q.field == "Busy untilFriday")
    q.panel.key(MPKeyEvent(.delete, isRepeat: true))
    #expect(q.field == "Busy untilFrida")
    q.panel.key(MPKeyEvent(.delete, command: true))                // ⌘⌫ drugi raz nie odmawia
    #expect(q.t.posts("inbox/\(q1)/decline").isEmpty)
    q.panel.key(MPKeyEvent(.escape))                               // esc back: odpowiedź
    #expect(q.m.state == "asks you")
    q.panel.key(MPKeyEvent(.delete, command: true))
    q.t.ok("POST inbox/\(q1)/decline", ["ok": true, "state": "declined"])
    q.t.ok("GET inbox/\(q1)", card(state: "declined", remaining: 0, decided: t0))
    q.panel.key(MPKeyEvent(.enter))                                // ↵ odmawia (obniżenie), raz
    q.panel.key(MPKeyEvent(.enter, isRepeat: true))
    q.panel.key(MPKeyEvent(.enter))
    #expect(q.t.posts("inbox/\(q1)/decline").count == 1)
    #expect(q.m.state.hasPrefix("declined"))
  }

  @Test func spacjaPozaPolemToSkrotWPoluSekcjiZnak() {
    let q = QuestionHarness()
    q.on()
    q.t.ok("POST settings", ["ok": true])
    q.panel.focus(.field)
    q.keys("a b")
    #expect(q.panel.input.field == "a b")
    q.panel.focus(.personField)
    q.keys("nora-mbp.example.ts.net")
    q.panel.key(MPKeyEvent(.tab))
    #expect(q.panel.input.focus == .personName)
    q.keys("Nora home")
    #expect(q.panel.input.personName == "Nora home")
    #expect(!q.t.calls.contains { $0.path == "settings" })
    // Poza polem spacja robi to, co stoi w linii (tu: wyłącza przyjmowanie); przytrzymana nie powtarza gestu.
    q.panel.focus(.peopleSwitch)
    q.panel.key(MPKeyEvent(.space, " "))
    q.panel.key(MPKeyEvent(.space, " ", isRepeat: true))
    #expect(q.t.posts("settings").count == 1)
    #expect(q.t.posts("settings").first?["acceptRequests"] as? Bool == false)
  }

  // MARK: zasady formy

  @Test func kazdaLiniaKlawiszyEkranuPytaniaMiesciSieW50Znakach() {
    let q = question()
    var models = [q.m]
    q.panel.press(.cmdDelete); models.append(q.m)
    q.panel.press(.esc)
    q.type("x")
    for code in ["not-saved", "content-changed", "strong-secret", "in-progress", "unknown-task"] {
      q.t.refuse("POST inbox/\(q1)/answer", code == "not-saved" ? 503 : 409, code)
      q.panel.press(.cmdEnter)
      models.append(q.m)
      q.panel.press(.esc)
    }
    q.t.replies["POST inbox/\(q1)/answer"] = (.failed, nil)
    q.panel.press(.cmdEnter); models.append(q.m)
    for m in models { #expect(width(m) <= 50, "\(m.sentence?.text ?? m.keys.map(\.word).joined(separator: " "))") }
  }
}

final class SpyNotifier: MultiplayerNotifying {
  /// Dodane powiadomienia (po zgodzie systemu).
  var posted: [MultiplayerNotice] = []
  var withdrawn: [String] = []
  /// Zgoda systemu na powiadomienia (false = każde dodanie odrzucone, jak po „Don’t Allow”).
  var allowed = true
  /// Próby dodania odrzucone przez system.
  var refused: [MultiplayerNotice] = []
  /// Odczyty ustawień zgody.
  var permissionReads = 0
  /// Dodanie kończy się błędem mimo zgody systemu (zgoda jest, a centrum powiadomień i tak nie przyjmuje).
  var failAdds = false
  /// Dodanie czeka na system (zgoda pytana): `done` dopiero po `finish()`.
  var hold = false
  var pending: [() -> Void] = []
  func deliver(_ n: MultiplayerNotice, done: @escaping (Bool) -> Void) {
    let run = { [unowned self] in
      if allowed, !failAdds { posted.append(n); done(true) } else { refused.append(n); done(false) }
    }
    if hold { pending.append(run) } else { run() }
  }
  func finish() { let p = pending; pending = []; hold = false; p.forEach { $0() } }
  func allowedNow(_ done: @escaping (Bool) -> Void) { permissionReads += 1; done(allowed) }
  func withdraw(ids: [String]) { withdrawn += ids }
}
