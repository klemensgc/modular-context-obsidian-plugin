// Pytanie do osoby na atrapach: prawdziwy `MultiplayerPanel` (ekran `Multiplayer › Nora` z polem pytania, podglądem
// i listą wysłanych) na prawdziwym kontrolerze i atrapie usługi, która oddaje też ciało odmowy. Zegar i strefa czasu
// podane przez test. Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let t0: Double = 1_799_971_200_000 + 14 * 3_600_000 + 2 * 60_000   // 14:02 UTC
private let token = "mpv_" + String(repeating: "0", count: 36)
private let confirmA = String(repeating: "K", count: 43)
private let minute: Double = 60_000

private func status(accept: Bool = true) -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": String(repeating: "A", count: 43), "words": "cedar · violin · 27", "acceptRequests": accept, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 0, "outbox": 0]]
}

private func peer(_ id: String = nora, _ name: String = "Nora", _ state: String = "active") -> [String: Any] {
  ["peerId": id, "login": "\(name.lowercased())@example.test", "displayName": name, "address": "https://\(name.lowercased()).example.ts.net:8443",
   "state": state, "keyId": String(repeating: "B", count: 43), "words": "maple · river · 47", "candidateKeyId": NSNull(),
   "candidateWords": state == "key-changed" ? "oak · lantern · 12" : NSNull(), "alwaysOpenQuestions": false, "createdAt": t0,
   "updatedAt": t0, "version": "1.0.0-beta.5+5", "role": "person", "sameLogin": false]
}

private func nul(_ v: Any?) -> Any { v ?? NSNull() }

/// Wiersz `GET outbox` tak, jak go składa usługa (`outboundView`, lista).
private func sent(_ id: String, _ state: String, to: String = nora, quote: String = "Which endpoint do you use for refunds?",
                  created: Double = t0, delivered: Double? = nil, seen: Double? = nil, answer: Double? = nil,
                  ended: Double? = nil, side: [String: Any]? = nil, stop: String? = nil, answerHead: String? = nil,
                  kind: String = "ask-person", cancelSaved: Bool? = nil) -> [String: Any] {
  var r: [String: Any] = ["id": id, "to": ["peerId": to, "displayName": "Nora", "login": "nora@example.test"], "kind": kind, "state": state,
   "label": "x", "ladder": [["label": "Sent", "at": created], ["label": "Delivered", "at": nul(delivered)],
                             ["label": "Seen", "at": nul(seen)], ["label": "Allowed", "at": NSNull()],
                             ["label": "Working", "at": NSNull()], ["label": "Answer", "at": nul(answer)]],
   "side": nul(side), "stop": nul(stop), "delivery": NSNull(), "returnTo": NSNull(), "depth": 0,
   "createdAt": created, "endedAt": nul(ended), "live": NSNull(), "quoteHead": String(quote.prefix(160)),
   "answerHead": nul(answerHead)]
  if let cancelSaved { r["cancelSaved"] = cancelSaved }
  return r
}

private func item(_ id: String, quote: String = "Which endpoint do you use for refunds?", answer: String? = nil) -> [String: Any] {
  ["ok": true, "task": ["id": id, "to": ["peerId": nora, "displayName": "Nora", "login": "nora@example.test"], "kind": "ask-person",
                        "state": "answered", "label": "Answer", "ladder": [], "side": NSNull(), "stop": NSNull(), "delivery": NSNull(),
                        "returnTo": NSNull(), "depth": 0, "createdAt": t0, "endedAt": NSNull(), "live": NSNull(), "quote": quote,
                        "attachment": NSNull(),
                        "answer": answer.map { ["text": $0, "truncated": false, "masked": 0] as [String: Any] } ?? NSNull()] as [String: Any]]
}

private func preview(_ quote: String, hits: Int = 0, blocked: Bool = false) -> [String: Any] {
  var p: [String: Any] = ["previewToken": blocked ? NSNull() : token,
                          "exact": ["to": nora, "kind": "ask-person", "quote": quote, "attachment": NSNull()],
                          "masked": ["hits": hits, "strong": blocked ? 1 : 0], "contentHash": String(repeating: "C", count: 43),
                          "confirm": hits > 0 && !blocked ? confirmA : NSNull()]
  if blocked { p["blocked"] = "strong-secret"; p["explanation"] = "The request contains what looks like a secret." }
  return ["ok": true, "preview": p]
}

final class AskHarness {
  let h = MPHarness()
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  var copied: [String] = []
  let memory = PamiecFlag()
  lazy var panel: MultiplayerPanel = makePanel()

  init(peers: [[String: Any]] = [peer()], outbox: [[String: Any]] = [], accept: Bool = true) {
    t.ok("GET status", status(accept: accept))
    t.ok("GET peers", ["ok": true, "peers": peers])
    t.ok("GET inbox", ["ok": true, "inbox": []])
    t.ok("GET outbox", ["ok": true, "outbox": outbox])
  }

  func makePanel() -> MultiplayerPanel {
    MultiplayerPanel(controller: h.c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"),
                     thisMac: "laptop", copy: { [unowned self] in copied.append($0) }, memory: memory, later: { _, _ in },
                     now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) }, zone: TimeZone(identifier: "UTC")!)
  }

  func on() {
    h.hello()
    panel.opened()
    panel.perform(.turnOn)
  }

  /// Ekran osoby otwarty jak z klawiatury: fokus na wierszu Nory, `↵ ask`.
  func open(_ id: String = nora) {
    on()
    panel.focus(.person(id))
    panel.press(.enter)
  }

  var m: MultiplayerPaneModel { panel.model }
  var keyWords: [String] { m.keys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var visible: [String] { m.visibleKeys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var texts: [String] {
    m.lines.compactMap {
      switch $0 {
      case let .text(s, _): return s
      case let .signed(sign, s, _, _): return "\(sign) \(s)"
      default: return nil
      }
    }
  }
  var rows: [MPAskedRow] { m.lines.compactMap { if case let .asked(r) = $0 { return r } else { return nil } } }
  var field: String? { m.lines.compactMap { if case let .draft(s, _, _, _, _, _) = $0 { return s } else { return nil } }.first }
  var cursor: Bool { m.lines.contains { if case let .draft(_, _, _, c, _, _) = $0 { return c } else { return false } } }
  var marks: [MPSpan] { m.lines.compactMap { if case let .draft(_, _, _, _, k, _) = $0 { return k } else { return nil } }.first ?? [] }
  func keys(_ s: String) { for ch in s { panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) } }
  var cmdEnter: MPKeyEvent { MPKeyEvent.from(key: "\r", characters: "\r", command: true) }
  var enter: MPKeyEvent { MPKeyEvent.from(key: "\r", characters: "\r") }
  func advance(_ ms: Double) { clock += ms; panel.tick() }
  var sends: [[String: Any]] { t.posts("outbox/send") }
  var previews: [[String: Any]] { t.posts("outbox/preview") }
  /// Każdy POST do usługi (pisanie i podgląd nie mogą niczego wysyłać poza `outbox/preview`).
  var posts: [String] { t.calls.filter { $0.method == "POST" }.map(\.path) }
}

private func width(_ m: MultiplayerPaneModel) -> Double {
  MultiplayerPane.lineChars(m.sentence?.text, m.sentence == nil ? m.keys : m.visibleKeys)
}

@Suite struct MultiplayerAskTests {
  // MARK: wybór osoby

  @Test func wierszOsobyMaAskTylkoDlaZawartejParyOKtorejTamtenMacWie() {
    let a = AskHarness(peers: [peer(), peer(sam, "Sam", "paused")])
    a.on()
    a.panel.focus(.person(nora))
    // Drugie działanie (prośba do agenta) wypiera `↑↓ person` z linii; ruch fokusu działa dalej.
    #expect(a.keyWords == ["↵ ask", "⇥ ask agent", "space pause", "⌘⌫ remove"])
    a.panel.focus(.person(sam))
    #expect(!a.keyWords.contains("↵ ask"))
    a.panel.press(.enter)
    #expect(a.m.title == "Multiplayer", "wstrzymanej osoby nie da się wybrać")
    a.panel.perform(.ask(sam))
    #expect(a.panel.openPersonId == nil)
    for st in ["key-changed", "unconfirmed", "invited-out"] {
      let b = AskHarness(peers: [peer(nora, "Nora", st)])
      b.on()
      b.panel.perform(.ask(nora))
      #expect(b.panel.openPersonId == nil, "\(st): bez ekranu pytania")
    }
  }

  @Test func czekajacePytanieDajeAnswerIAskPodTabem() {
    let a = AskHarness()
    a.t.ok("GET inbox", ["ok": true, "inbox": [["id": "mpt_000000000000000000000001", "peerId": nora,
      "from": ["displayName": "Nora", "login": "nora@example.test"], "kind": "ask-person", "state": "received",
      "remainingMs": 600_000, "quoteHead": "Hi?", "deliveredAt": t0, "seenAt": NSNull()]]])
    a.on()
    a.panel.focus(.person(nora))
    #expect(a.keyWords == ["↵ answer", "⇥ ask", "space pause", "⌘⌫ remove"])
    #expect(width(a.m) <= 50)
    a.panel.press(.tab)
    #expect(a.m.title == "Multiplayer › Nora")
    #expect(a.m.state == "paired")
  }

  // MARK: pole i podgląd

  @Test func pustePoleBezWysylkiIDwieLiniePodPolem() {
    let a = AskHarness()
    a.open()
    #expect(a.m.title == "Multiplayer › Nora")
    #expect(a.keyWords == ["↵ preview", "esc back"])
    #expect(a.texts == ["Nora answers by hand · nothing runs there", "question and answer stay in both journals"])
    #expect(a.cursor)
    #expect(a.t.gets("outbox") >= 1, "lista wysłanych czytana od razu")
    a.panel.press(.enter)
    a.keys("   ")
    a.panel.press(.enter)
    #expect(a.previews.isEmpty, "pusty tekst: ↵ nic nie robi")
    a.panel.press(.esc)
    #expect(a.m.title == "Multiplayer")
    #expect(a.m.focus == .person(nora))
  }

  @Test func pisanieNiePytaUslugiAPodgladJestJedenNaGest() {
    let a = AskHarness()
    a.open()
    a.keys("Which endpoint do you use for refunds?")
    #expect(a.field == "Which endpoint do you use for refunds?")
    #expect(a.posts.isEmpty, "pisanie nie pyta usługi")
    #expect(a.texts.isEmpty, "linie pod polem znikają przy pisaniu")
    a.t.ok("POST outbox/preview", preview("Which endpoint do you use for refunds?"))
    a.t.held = ["POST outbox/preview"]
    a.panel.key(a.enter)
    a.panel.key(a.enter)
    a.panel.press(.enter)
    #expect(a.previews.count == 1, "drugi i trzeci gest w czasie odczytu nic nie robią")
    #expect(a.m.sentence?.text == "checking what leaves…")
    a.t.release()
    #expect(a.previews.first?["to"] as? String == nora)
    #expect(a.previews.first?["kind"] as? String == "ask-person")
    #expect(a.previews.first?["quote"] as? String == "Which endpoint do you use for refunds?")
    #expect(a.keyWords == ["⌘↵ send to Nora", "esc edit"])
    #expect(a.texts == ["→ leaves exactly as typed", "Nora has 10 min to answer once it arrives"])
    #expect(!a.cursor)
    #expect(width(a.m) <= 50)
    // Sam Enter nic nie wysyła.
    a.panel.key(a.enter)
    #expect(a.sends.isEmpty)
    #expect(a.previews.count == 1)
    // `esc edit`: podgląd i token przepadają, następne `↵` pobiera nowy.
    a.panel.press(.esc)
    #expect(a.keyWords == ["↵ preview", "esc back"])
    #expect(a.cursor)
    a.panel.press(.enter)
    #expect(a.previews.count == 2)
    // Każda zmiana tekstu kasuje podgląd.
    a.keys("!")
    #expect(a.keyWords == ["↵ preview", "esc back"])
    a.panel.press(.cmdEnter)
    #expect(a.sends.isEmpty)
  }

  @Test func wysylkaPoKomendzieEnterNiesieSamTokenIDrugiSzybkiGestNieTworzyDrugiegoZadania() {
    let a = AskHarness()
    a.open()
    a.keys("Is the staging DB back up?")
    a.t.ok("POST outbox/preview", preview("Is the staging DB back up?"))
    a.panel.press(.enter)
    a.t.ok("POST outbox/send", ["ok": true, "task": sent("mpo_000000000000000000000009", "queued", quote: "Is the staging DB back up?")])
    a.t.held = ["POST outbox/send"]
    a.panel.key(a.cmdEnter)
    a.panel.key(a.cmdEnter)
    a.panel.perform(.sendQuestion)
    #expect(a.sends.count == 1, "w czasie zapisu następne gesty nic nie robią")
    #expect(a.m.sentence?.text == "saving…")
    #expect(a.rows.isEmpty, "słowo queued dopiero po 200")
    a.t.ok("GET outbox", ["ok": true, "outbox": [sent("mpo_000000000000000000000009", "queued", quote: "Is the staging DB back up?")]])
    a.t.release()
    #expect(a.sends.first?.keys.sorted() == ["previewToken"])
    #expect(a.sends.first?["previewToken"] as? String == token)
    #expect(a.field == "")
    #expect(a.rows.map(\.word) == ["queued"])
    #expect(a.rows.first?.dot == true)
    #expect(a.keyWords == ["↵ preview", "esc back"])
    // Po zapisie token jest zużyty: kolejne gesty nie mają czego wysłać.
    a.panel.key(a.cmdEnter)
    a.panel.perform(.sendQuestion)
    #expect(a.sends.count == 1)
  }

  @Test func zamaskowanyTekstWychodziTylkoPoDrugiejZgodzieIPrzerwie() {
    let a = AskHarness()
    a.open()
    let text = "Can you run the import with ADMIN_PASS=winter-harbor-22 and tell me the row count?"
    a.keys(text)
    a.t.ok("POST outbox/preview", preview("Can you run the import with ADMIN_PASS=[redacted:password] and tell me the row count?", hits: 1))
    a.panel.press(.enter)
    #expect(a.keyWords == ["⌘↵ send as shown", "esc edit"])
    #expect(a.texts == ["→ leaves as ADMIN_PASS=[redacted:password]", "Enter alone won’t send a changed text"])
    #expect(a.marks == [MPSpan(start: 39, length: 16)])
    #expect(Array(text)[39..<55].map(String.init).joined() == "winter-harbor-22")
    #expect(width(a.m) <= 50)
    a.t.ok("POST outbox/send", ["ok": true, "task": sent("mpo_000000000000000000000009", "queued")])
    a.panel.key(a.enter)
    a.panel.key(a.cmdEnter)
    a.panel.perform(.sendQuestionAsShown)
    a.panel.perform(.sendQuestion)
    #expect(a.sends.isEmpty, "Enter, odruchowe ⌘↵ i klik tuż po pokazaniu maski nic nie wysyłają")
    a.advance(MultiplayerQuestionPane.reconfirmPauseMs)
    a.panel.key(a.cmdEnter)
    #expect(a.sends.count == 1)
    #expect(a.sends.first?["confirm"] as? String == confirmA)
    #expect(a.sends.first?["previewToken"] as? String == token)
  }

  @Test func silnySekretNieMaZadnejDrogiWysylki() {
    let a = AskHarness()
    a.open()
    a.keys("Restart the worker with QUEUE_TOKEN=qk_test_x when the import is done.")
    a.t.ok("POST outbox/preview", preview("Restart the worker with QUEUE_TOKEN=[redacted:api-key] when the import is done.", blocked: true))
    a.panel.press(.enter)
    #expect(a.m.sentence?.text == "looks like a secret · remove it to send")
    #expect(a.m.sentence?.tone == .red)
    #expect(a.visible == ["esc edit"])
    #expect(!a.m.keys.contains { $0.action == .sendQuestion || $0.action == .sendQuestionAsShown })
    #expect(!a.marks.isEmpty)
    a.advance(5_000)
    a.panel.key(a.cmdEnter)
    a.panel.key(a.enter)
    a.panel.perform(.sendQuestion)
    a.panel.perform(.sendQuestionAsShown)
    #expect(a.sends.isEmpty)
    #expect(width(a.m) <= 50)
    a.panel.press(.esc)
    #expect(a.keyWords == ["↵ preview", "esc back"], "esc edit wraca do pisania")
    #expect(a.cursor)
  }

  @Test func niezapisanaWysylkaDajeRetryZTymSamymTokenemITekstZostaje() {
    let a = AskHarness()
    a.open()
    a.keys("Which endpoint?")
    a.t.ok("POST outbox/preview", preview("Which endpoint?"))
    a.panel.press(.enter)
    a.t.refuse("POST outbox/send", 503, "not-saved")
    a.panel.press(.cmdEnter)
    #expect(a.m.sentence?.text == "not saved · nothing was sent")
    #expect(a.m.sentence?.tone == .red)
    #expect(a.visible == ["⌘R retry", "esc"])
    #expect(a.field == "Which endpoint?")
    #expect(a.rows.isEmpty)
    #expect(width(a.m) <= 50)
    a.t.ok("POST outbox/send", ["ok": true, "task": sent("mpo_000000000000000000000009", "queued", quote: "Which endpoint?")])
    a.panel.press(.cmdR)
    #expect(a.sends.count == 2)
    #expect(a.sends.allSatisfy { $0["previewToken"] as? String == token })
    #expect(a.m.sentence == nil)
    #expect(a.field == "")
  }

  @Test func wygaslyPodgladPobieraSieOdNowaABrakOdpowiedziUslugiKasujeToken() {
    let a = AskHarness()
    a.open()
    a.keys("Which endpoint?")
    a.t.ok("POST outbox/preview", preview("Which endpoint?"))
    a.panel.press(.enter)
    a.t.refuse("POST outbox/send", 409, "preview-expired")
    a.panel.press(.cmdEnter)
    #expect(a.m.sentence?.text == "the preview expired")
    #expect(a.visible == ["↵ preview again", "esc"])
    #expect(a.field == "Which endpoint?")
    a.panel.press(.cmdEnter)
    #expect(a.sends.count == 1, "bez świeżego podglądu nic nie wychodzi")
    a.panel.press(.enter)
    #expect(a.previews.count == 2)
    // Usługa nie odpowiedziała: wynik nieznany, token przepada, ponowny gest nie wyśle drugi raz.
    a.t.replies["POST outbox/send"] = (.failed, nil)
    let reads = a.t.gets("outbox")
    a.panel.press(.cmdEnter)
    #expect(a.m.sentence?.text == "the service didn’t answer · check the list")
    #expect(a.t.gets("outbox") == reads + 1)
    a.panel.press(.cmdEnter)
    a.panel.perform(.sendQuestion)
    #expect(a.sends.count == 2)
  }

  @Test func uslugaZamaskowalaMimoPodgladuBezMaski() {
    let a = AskHarness()
    a.open()
    a.keys("Did commit 3f9a1c7e land?")
    a.t.ok("POST outbox/preview", preview("Did commit 3f9a1c7e land?"))
    a.panel.press(.enter)
    a.t.refuse("POST outbox/send", 409, "reconfirm-required", body: ["masked": ["text": "Did commit [redacted:hex] land?", "hits": 1], "confirm": confirmA])
    a.panel.press(.cmdEnter)
    #expect(a.keyWords == ["⌘↵ send as shown", "esc edit"])
    #expect(a.texts.first == "→ leaves as [redacted:hex]")
    a.panel.press(.cmdEnter)
    #expect(a.sends.count == 1)
    a.advance(1_000)
    a.panel.press(.cmdEnter)
    #expect(a.sends.count == 2)
    #expect(a.sends.last?["confirm"] as? String == confirmA)
  }

  @Test func odmowyPodgladuToJednaLiniaIBrakWysylki() {
    let cases: [(Int, String, String)] = [
      (409, "paused", "Nora is paused · resume in people to ask"), (409, "not-paired", "Nora is no longer in people"),
      (404, "unknown-peer", "Nora is no longer in people"), (409, "not-confirmed", "compare Nora’s code first"),
      (409, "not-in-beta", "not in this beta"), (400, "quote", "refused by the service · quote"),
    ]
    for (st, code, text) in cases {
      let a = AskHarness()
      a.open()
      a.keys("Hi?")
      a.t.refuse("POST outbox/preview", st, code)
      a.panel.press(.enter)
      #expect(a.m.sentence?.text == text, "\(code)")
      a.panel.press(.cmdEnter)
      #expect(a.sends.isEmpty, "\(code): nic nie wychodzi")
      #expect(width(a.m) <= 50, "\(code)")
    }
    let a = AskHarness()
    a.open()
    a.keys(String(repeating: "x", count: 4_001))
    #expect(a.m.sentence?.text == "too long · 4000 characters at most")
    a.panel.press(.enter)
    #expect(a.previews.isEmpty)
  }

  @Test func osobaWstrzymanaAlboZeZmienionymKluczemMaNieczynnePole() {
    let a = AskHarness()
    a.open()
    a.keys("draft")
    a.t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora", "paused")]])
    a.panel.poll()
    #expect(a.m.state == "paused")
    #expect(a.m.sentence?.text == "Nora is paused · resume in people to ask")
    #expect(!a.cursor)
    a.keys("x")
    #expect(a.field == "draft")
    a.panel.press(.enter)
    #expect(a.previews.isEmpty)
    a.t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora", "key-changed")]])
    a.panel.poll()
    #expect(a.m.state == "key changed")
    #expect(a.m.sentence?.text == "check Nora’s new code first")
    a.panel.press(.esc)
    #expect(a.m.title == "Multiplayer")
  }

  // MARK: lista wysłanych

  /// Każdy stan wiersza `outbox` z kontraktu usługi: słowo, dalszy człon, linie pod wierszem z fokusem, klawisze.
  @Test func kazdyStanWyslanegoPytaniaMaJednoSlowoLinieIKlawisze() {
    let ago = t0 - 5 * minute
    let cases: [(row: [String: Any], word: String, rest: String?, dot: Bool, lines: [String], keys: [String])] = [
      (sent("mpo_1", "queued", created: ago), "queued", nil, true,
       ["Nora’s Mac hasn’t taken it yet", "it keeps trying for 24 h, then expires", "asked 13:57"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "waiting-for-peer", created: ago, side: ["label": "Waiting for his Mac", "reason": NSNull()]), "queued", nil, true,
       ["Nora’s Mac hasn’t taken it yet", "it keeps trying for 24 h, then expires", "asked 13:57"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "held", created: ago, side: ["label": "Waiting for his Mac", "reason": "not-accepting"]), "queued", nil, true,
       ["Nora isn’t taking questions right now", "it keeps trying for 24 h, then expires", "asked 13:57"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "held", created: ago, side: ["label": "Waiting for his Mac", "reason": "paused"]), "queued", nil, true,
       ["Nora paused questions from you", "it keeps trying for 24 h, then expires", "asked 13:57"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "held", created: ago, side: ["label": "Waiting for his Mac", "reason": "key-changed"]), "queued", nil, true,
       ["Nora’s key changed · check the new code", "it waits until you confirm it in people", "asked 13:57"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "held", created: ago, side: ["label": "Waiting for his Mac", "reason": "clock-skew"]), "queued", nil, true,
       ["the clocks differ by more than 60 s", "set both Macs to automatic time", "asked 13:57"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "delivered", created: ago, delivered: t0 - 48_000), "delivered", "9:12 left", true,
       ["Nora has until 14:11 to answer", "asked 13:57 · delivered 14:01"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "seen", created: ago, delivered: t0 - 3 * minute, seen: t0 - 2 * minute), "seen", "7:00 left", true,
       ["Nora has until 14:09 to answer", "asked 13:57 · delivered 13:59 · seen 14:00"], ["⌘⌫ cancel question", "esc back", "↑↓ question"]),
      (sent("mpo_1", "answered", created: ago, delivered: ago, seen: t0 - 3 * minute, answer: t0 - minute, ended: t0 - minute, answerHead: "Use /v2/refunds."),
       "answered", "14:01", false, ["✓ Use /v2/refunds.", "asked 13:57 · seen 13:59 · answered 14:01"], ["⌘C copy answer", "esc back", "↑↓ question"]),
      (sent("mpo_1", "declined", created: ago, delivered: ago, seen: t0 - 3 * minute, ended: t0 - minute,
            side: ["label": "Declined", "reason": "Busy until Friday, ask Sam"]), "declined", "14:01", false,
       ["✗ Busy until Friday, ask Sam", "asked 13:57 · seen 13:59 · declined 14:01"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "declined", created: ago, ended: t0 - minute, side: ["label": "Declined", "reason": NSNull()]), "declined", "14:01", false,
       ["asked 13:57 · declined 14:01"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "expired", created: ago, delivered: t0 - 4 * minute, ended: t0, side: ["label": "Expired", "reason": NSNull()]), "expired", "14:02", false,
       ["Nora’s Mac had it for 10 min · no answer", "asked 13:57 · delivered 13:58"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "expired", created: ago, ended: t0, side: ["label": "Expired", "reason": NSNull()]), "expired", "14:02", false,
       ["never reached Nora’s Mac in 24 h", "asked 13:57"], ["↵ ask again", "esc back", "↑↓ question"]),
      // Odpowiedź na wysyłkę zginęła, a po 24 h Mac Nory nie odpowiedział na pytanie o zadanie.
      (sent("mpo_1", "expired", created: ago, ended: t0, side: ["label": "Expired", "reason": "may-have-reached"]), "expired", "14:02", false,
       ["may have reached Nora’s Mac", "no answer in 24 h", "asked 13:57"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "canceled", created: ago, ended: t0 - minute, side: ["label": "Canceled", "reason": NSNull()], stop: "queue-canceled"),
       "canceled", "14:01", false, ["removed before Nora’s Mac took it", "asked 13:57 · canceled 14:01"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "canceled", created: ago, delivered: ago, ended: t0 - minute, side: ["label": "Canceled", "reason": NSNull()], stop: "cancel-requested"),
       "canceled", "14:01", false, ["Nora’s Mac was told to drop it", "asked 13:57 · canceled 14:01"], ["↵ ask again", "esc back", "↑↓ question"]),
      // Mac Nory potwierdził wycofanie pytania, które miał (usługa zapisuje to jako queue-canceled).
      (sent("mpo_1", "canceled", created: ago, delivered: ago, ended: t0 - minute, side: ["label": "Canceled", "reason": NSNull()], stop: "queue-canceled"),
       "canceled", "14:01", false, ["Nora’s Mac was told to drop it", "asked 13:57 · canceled 14:01"], ["↵ ask again", "esc back", "↑↓ question"]),
      // Odpowiedź na wysyłkę zginęła, a Mac Nory nie potwierdził wycofania.
      (sent("mpo_1", "canceled", created: ago, ended: t0 - minute, side: ["label": "Canceled", "reason": NSNull()], stop: "cancel-unconfirmed"),
       "canceled", "14:01", false, ["may have reached Nora’s Mac", "asked 13:57 · canceled 14:01"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "canceling", created: ago, delivered: ago, side: ["label": "Canceled", "reason": NSNull()], stop: "cancel-requested"),
       "canceling", nil, true, ["Nora’s Mac is told to drop it", "asked 13:57"], ["esc back", "↑↓ question"]),
      (sent("mpo_1", "failed", created: ago, ended: ago, side: ["label": "Failed", "reason": "not-paired"]), "refused", "13:57", false,
       ["Nora’s Mac no longer knows this Mac", "asked 13:57 · refused 13:57"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "failed", created: ago, ended: ago, side: ["label": "Failed", "reason": "rejected-by-peer"]), "refused", "13:57", false,
       ["Nora’s Mac refused it", "asked 13:57 · refused 13:57"], ["↵ ask again", "esc back", "↑↓ question"]),
      (sent("mpo_1", "failed", created: ago, ended: ago, side: ["label": "Failed", "reason": "lost-contact"]), "refused", "13:57", false,
       ["lost contact with Nora’s Mac", "asked 13:57 · refused 13:57"], ["↵ ask again", "esc back", "↑↓ question"]),
    ]
    for c in cases {
      let a = AskHarness(outbox: [c.row])
      a.t.ok("GET outbox/mpo_1", item("mpo_1"))
      a.open()
      #expect(a.rows.count == 1)
      #expect(a.rows.first?.word == c.word, "\(c.row["state"]!)")
      #expect(a.rows.first?.rest == c.rest, "\(c.row["state"]!): \(a.rows.first?.rest ?? "-")")
      #expect(a.rows.first?.dot == c.dot)
      #expect(a.rows.first?.focused == false)
      a.panel.press(.up)
      #expect(a.rows.first?.focused == true)
      #expect(a.texts == c.lines, "\(c.row["state"]!) \(c.row["side"] ?? "")")
      #expect(a.keyWords == c.keys, "\(c.row["state"]!)")
      #expect(width(a.m) <= 50, "\(c.row["state"]!)")
      #expect(a.texts.allSatisfy { $0.count <= 44 }, "\(c.row["state"]!): wiersz pod wierszem mieści 44 znaki")
    }
  }

  /// Etap 1: termin decyzji przychodzi w `decideBy` (24 h od obecnego Maca); 10 min zostaje tylko dla starszego Maca
  /// (protokół < 2, bez `decideBy`). Przypadek 24 h nigdzie nie mówi „10 min”; wygaśnięcie podaje prawdziwe okno.
  @Test func terminZDecideByIZapasDlaStaregoMaca() {
    let ago = t0 - 5 * minute
    var cur = peer()
    cur["protocol"] = 2
    // Obecny Mac: termin z `decideBy` (dostarczone minutę temu, 24 h na decyzję).
    var d = sent("mpo_1", "delivered", created: ago, delivered: t0 - minute)
    d["decideBy"] = t0 - minute + 86_400_000
    let a = AskHarness(peers: [cur], outbox: [d])
    a.open()
    #expect(a.rows.first?.rest == "24 h left")
    a.panel.press(.up)
    #expect(a.texts.first == "Nora has until 14:01 tomorrow to answer" || a.texts.first?.hasPrefix("Nora has until") == true)
    #expect(!a.texts.joined().contains("10 min") && !(a.rows.first?.rest ?? "").contains("10 min"))
    // Ten sam wiersz bez `decideBy` od obecnego Maca: terminu nie zgaduje (bez „10 min”).
    let b = AskHarness(peers: [cur], outbox: [sent("mpo_1", "delivered", created: ago, delivered: t0 - minute)])
    b.open()
    let rest = b.rows.first?.rest ?? ""
    #expect(rest.firstIndex(of: ":") == nil, "bez odliczania 10-minutowego: \(rest)")
    b.panel.press(.up)
    #expect(!b.texts.joined().contains("10 min"))
    // Wygaśnięcie u obecnego Maca: „had it for 24 h”.
    var e = sent("mpo_1", "expired", created: ago, delivered: ago, ended: t0, side: ["label": "Expired", "reason": NSNull()])
    e["decideBy"] = ago + 86_400_000
    let c = AskHarness(peers: [cur], outbox: [e])
    c.open()
    c.panel.press(.up)
    #expect(c.texts.first == "Nora’s Mac had it for 24 h · no answer")
    // Starszy Mac (bez `protocol`): zapas 10 min od dostarczenia, jak dotąd.
    let o = AskHarness(outbox: [sent("mpo_1", "delivered", created: ago, delivered: t0 - 48_000)])
    o.open()
    #expect(o.rows.first?.rest == "9:12 left")
  }

  /// Wiersz czekający z przyczyną pary mówi ją w dwóch liniach (cztery przyczyny rozmowy), a przy naprawie ma klucz;
  /// dawny wiersz `failed` / `not-paired` przy parze z `canReconnect` dostaje `⌘↵ reconnect`.
  @Test func przyczynyWKolejceIReconnectPrzyDawnymFailed() {
    let ago = t0 - 5 * minute
    func lines(_ row: [String: Any], _ kv: [String: Any]) -> (texts: [String], keys: [String]) {
      var x = peer()
      for (k, v) in kv { x[k] = v }
      let a = AskHarness(peers: [x], outbox: [row])
      a.open()
      a.panel.press(.up)
      return (a.texts, a.keyWords)
    }
    func waiting(_ why: String?, _ reason: String? = nil, state: String = "waiting-for-peer") -> [String: Any] {
      var r = sent("mpo_1", state, created: ago, side: ["label": "Waiting for his Mac", "reason": reason.map { $0 as Any } ?? NSNull(),
                                                         "why": why.map { $0 as Any } ?? NSNull()])
      r["wait"] = ["why": why.map { $0 as Any } ?? NSNull(), "reason": reason.map { $0 as Any } ?? NSNull()]
      return r
    }
    var l = lines(waiting("offline"), ["protocol": 2])
    #expect(Array(l.texts.prefix(2)) == ["Nora’s Mac is asleep or offline", "it sends when it’s back, within 24 h"])
    l = lines(waiting("closed"), ["protocol": 2])
    #expect(Array(l.texts.prefix(2)) == ["modularOS isn’t open on Nora’s Mac", "it sends when it opens, within 24 h"])
    l = lines(waiting(nil, "not-paired", state: "held"), ["protocol": 2, "canReconnect": true])
    #expect(Array(l.texts.prefix(2)) == ["this connection needs a repair", "it waits for Reconnect"])
    #expect(l.keys.first == "⌘↵ reconnect" && l.keys.contains("⌘⌫ cancel question"))
    l = lines(waiting("update", "update-needed", state: "held"), ["protocol": 2, "needsUpdate": "they"])
    #expect(Array(l.texts.prefix(2)) == ["Nora needs to update modularOS", "it sends once they update"])
    #expect(l.keys.first == "⌘↵ ask to update")
    for t in l.texts { #expect(t.count <= 44) }
    // Dawny `failed` / `not-paired`.
    let failed = sent("mpo_1", "failed", created: ago, ended: ago, side: ["label": "Failed", "reason": "not-paired"])
    l = lines(failed, ["canReconnect": true])
    #expect(l.texts.first == "Nora’s Mac no longer knows this Mac")
    #expect(l.keys.first == "⌘↵ reconnect" && l.keys.contains("↵ ask again"))
    l = lines(failed, [:])
    #expect(!l.keys.contains("⌘↵ reconnect"))
  }

  @Test func listaPokazujeTylkoPytaniaTejOsobyOdNajstarszego() {
    let a = AskHarness(peers: [peer(), peer(sam, "Sam")], outbox: [
      sent("mpo_3", "queued", created: t0, kind: "ask-person"), sent("mpo_1", "answered", created: t0 - 9 * minute, ended: t0 - 8 * minute),
      sent("mpo_2", "queued", to: sam, created: t0 - minute), sent("mpo_4", "queued", created: t0 - 2 * minute, kind: "own-prompt"),
    ])
    a.open()
    #expect(a.rows.map(\.id) == ["mpo_1", "mpo_3"])
    #expect(a.m.focusOrder == [.asked("mpo_1"), .asked("mpo_3"), .askField])
  }

  @Test func odpowiedzZCalegoZadaniaKopiujeSieWCalosci() {
    let long = String(repeating: "The old path still answers. ", count: 40) + "\u{202E}end"
    let a = AskHarness(outbox: [sent("mpo_1", "answered", created: t0 - 9 * minute, answer: t0 - 2 * minute, ended: t0 - 2 * minute,
                                     answerHead: String(long.prefix(160)))])
    a.t.ok("GET outbox/mpo_1", item("mpo_1", quote: "Which endpoint?", answer: long))
    a.open()
    a.panel.press(.up)
    #expect(a.texts.first?.hasPrefix("✓ The old path") == true)
    #expect(a.texts.first?.hasSuffix("end") == true)
    #expect(a.texts.first?.unicodeScalars.contains { $0.value == 0x202E } == false, "znak zmiany kierunku pisma usunięty")
    a.panel.press(.cmdC)
    #expect(a.copied == [MultiplayerQuestionPane.cleanMultiline(long)], "cała odpowiedź, jako dane")
  }

  @Test func wycofanieDopieroPoZapisieANiezapisaneZostawiaQueuedIRetry() {
    let a = AskHarness(outbox: [sent("mpo_1", "queued", created: t0 - minute)])
    a.open()
    a.panel.press(.up)
    #expect(a.m.keys.first { $0.action == .cancelQuestion("mpo_1") }?.withdraws == true, "wycofanie jest przyciskiem, który nie ustępuje")
    a.t.refuse("POST outbox/mpo_1/cancel", 503, "not-saved")
    // Usługa trzyma wycofanie w pamięci procesu i mówi, że nie jest zapisane; aplikacja: nadal w kolejce.
    let held = sent("mpo_1", "canceled", created: t0 - minute, ended: t0, side: ["label": "Canceled", "reason": NSNull()],
                    stop: "queue-canceled", cancelSaved: false)
    a.t.ok("GET outbox", ["ok": true, "outbox": [held]])
    a.panel.press(.cmdDelete)
    #expect(a.t.posts("outbox/mpo_1/cancel").count == 1)
    #expect(a.rows.first?.word == "queued")
    #expect(a.m.sentence?.text == "not saved · still queued")
    #expect(a.visible == ["⌘R retry", "esc"])
    #expect(width(a.m) <= 50)
    a.t.ok("POST outbox/mpo_1/cancel", ["ok": true, "task": sent("mpo_1", "canceled", created: t0 - minute, ended: t0, stop: "queue-canceled")])
    a.t.ok("GET outbox", ["ok": true, "outbox": [sent("mpo_1", "canceled", created: t0 - minute, ended: t0, stop: "queue-canceled")]])
    a.panel.press(.cmdR)
    #expect(a.t.posts("outbox/mpo_1/cancel").count == 2)
    #expect(a.rows.first?.word == "canceled")
    #expect(a.m.sentence == nil)
    #expect(a.keyWords == ["↵ ask again", "esc back", "↑↓ question"])
  }

  @Test func niezapisaneWycofanieZostajeQueuedPoWyjsciuINowymOknie() {
    // Stan bierze się z usługi (`cancelSaved:false`), nie z pamięci ekranu: wyjście, powrót i nowe okno go nie gubią.
    let held = sent("mpo_1", "canceled", created: t0 - minute, ended: t0, side: ["label": "Canceled", "reason": NSNull()],
                    stop: "queue-canceled", cancelSaved: false)
    let a = AskHarness(outbox: [sent("mpo_1", "queued", created: t0 - minute)])
    a.open()
    a.panel.press(.up)
    a.t.refuse("POST outbox/mpo_1/cancel", 503, "not-saved")
    a.t.ok("GET outbox", ["ok": true, "outbox": [held]])
    a.panel.press(.cmdDelete)
    let check = { (when: String) in
      a.panel.press(.up)
      #expect(a.rows.first?.word == "queued", "\(when)")
      #expect(!a.texts.contains { $0.contains("canceled") }, "\(when): \(a.texts)")
      #expect(a.texts.first == "cancel not saved · ⌘⌫ saves it", "\(when)")
      #expect(a.keyWords == ["⌘⌫ cancel question", "esc back", "↑↓ question"], "\(when)")
      #expect(a.texts.allSatisfy { $0.count <= 44 }, "\(when)")
    }
    a.panel.press(.esc); a.panel.press(.esc)
    a.panel.focus(.person(nora))
    a.panel.press(.enter)
    check("po esc back i ↵ ask")
    a.panel.closed()
    a.panel = a.makePanel()
    a.panel.opened()
    a.panel.focus(.person(nora))
    a.panel.press(.enter)
    check("w nowym oknie")
    // `⌘⌫` na takim wierszu powtarza zapis tego samego wycofania.
    a.t.ok("POST outbox/mpo_1/cancel", ["ok": true, "task": sent("mpo_1", "canceled", created: t0 - minute, ended: t0, stop: "queue-canceled")])
    a.t.ok("GET outbox", ["ok": true, "outbox": [sent("mpo_1", "canceled", created: t0 - minute, ended: t0, stop: "queue-canceled")]])
    a.panel.press(.cmdDelete)
    #expect(a.t.posts("outbox/mpo_1/cancel").count == 2)
    #expect(a.rows.first?.word == "canceled")
  }

  @Test func niezapisaneWycofanieDoreczonegoPytaniaZostajeOtwarte() {
    // Usługa nie wycofuje doręczonego pytania przed zapisem: przy 503 wiersz zostaje taki, jaki był, a ponowienie
    // wysyła to samo wycofanie.
    let open = sent("mpo_1", "seen", created: t0 - minute, delivered: t0 - minute, seen: t0)
    let a = AskHarness(outbox: [open])
    a.open()
    a.panel.press(.up)
    a.t.refuse("POST outbox/mpo_1/cancel", 503, "not-saved")
    a.t.ok("GET outbox", ["ok": true, "outbox": [open]])
    a.panel.press(.cmdDelete)
    #expect(a.t.posts("outbox/mpo_1/cancel").count == 1)
    #expect(a.rows.first?.word == "seen")
    #expect(a.m.sentence?.text == "not saved · still open")
    #expect(!a.texts.contains("cancel not saved · ⌘⌫ saves it"))
    #expect(a.visible == ["⌘R retry", "esc"])
    let canceling = sent("mpo_1", "canceling", created: t0 - minute, delivered: t0 - minute, seen: t0,
                         side: ["label": "Canceled", "reason": NSNull()], stop: "cancel-requested")
    a.t.ok("POST outbox/mpo_1/cancel", ["ok": true, "task": canceling])
    a.t.ok("GET outbox", ["ok": true, "outbox": [canceling]])
    a.panel.press(.cmdR)
    #expect(a.t.posts("outbox/mpo_1/cancel").count == 2)
    #expect(a.rows.first?.word == "canceling")
    #expect(a.m.sentence == nil)
  }

  @Test func cancelSavedFalsePrzyCancelingNieUdajeKolejki() {
    // Starszy kształt odpowiedzi (wycofanie doręczonego pytania tylko w procesie) nie daje słowa `queued`.
    let row = sent("mpo_1", "canceling", created: t0 - minute, delivered: t0 - minute, seen: t0,
                   side: ["label": "Canceled", "reason": NSNull()], stop: "cancel-requested", cancelSaved: false)
    let a = AskHarness(outbox: [row])
    a.open()
    #expect(a.rows.first?.word == "canceling")
    #expect(!a.texts.contains("cancel not saved · ⌘⌫ saves it"))
  }

  @Test func wycofanieWDrodzeBlokujeDrugiGestAKoniecPrzedWycofaniemCzytaListe() {
    let a = AskHarness(outbox: [sent("mpo_1", "seen", created: t0 - minute, delivered: t0 - minute, seen: t0)])
    a.open()
    a.panel.press(.up)
    a.t.held = ["POST outbox/mpo_1/cancel"]
    a.t.refuse("POST outbox/mpo_1/cancel", 409, "finished")
    a.panel.press(.cmdDelete)
    a.panel.perform(.cancelQuestion("mpo_1"))
    #expect(a.t.posts("outbox/mpo_1/cancel").count == 1)
    #expect(a.m.sentence?.text == "saving…")
    a.t.ok("GET outbox", ["ok": true, "outbox": [sent("mpo_1", "answered", created: t0 - minute, ended: t0, answerHead: "Yes")]])
    a.t.release()
    #expect(a.rows.first?.word == "answered")
    #expect(a.m.sentence == nil)
  }

  @Test func askAgainPrzenosiTekstDoPolaINiczegoNieWysyla() {
    let a = AskHarness(outbox: [sent("mpo_1", "declined", created: t0 - 9 * minute, ended: t0 - minute, side: ["label": "Declined", "reason": NSNull()])])
    a.t.ok("GET outbox/mpo_1", item("mpo_1", quote: "Can you review the pricing page today?"))
    a.open()
    a.panel.press(.up)
    a.panel.press(.enter)
    #expect(a.field == "Can you review the pricing page today?")
    #expect(a.m.focus == .askField)
    #expect(a.posts.isEmpty)
    #expect(a.keyWords == ["↵ preview", "esc back"])
  }

  @Test func poRestarcieAplikacjiIUslugiEkranJestTakiSam() {
    let rows = [sent("mpo_1", "answered", created: t0 - 40 * minute, ended: t0 - 30 * minute, answerHead: "Yes."),
                sent("mpo_2", "declined", created: t0 - 25 * minute, ended: t0 - 20 * minute, side: ["label": "Declined", "reason": "Busy"]),
                sent("mpo_3", "seen", created: t0 - 3 * minute, delivered: t0 - 3 * minute, seen: t0 - 2 * minute),
                sent("mpo_4", "queued", created: t0 - minute)]
    let a = AskHarness(outbox: rows)
    a.t.ok("GET outbox/mpo_1", item("mpo_1", answer: "Yes."))
    a.open()
    let before = a.m
    a.panel.press(.up); a.panel.press(.up); a.panel.press(.up); a.panel.press(.up)
    let focused = a.m
    // Nowy panel (aplikacja po restarcie), usługa oddaje te same dane (po swoim restarcie czyta je z dysku).
    a.panel.closed()
    a.panel = a.makePanel()
    a.panel.opened()
    a.panel.focus(.person(nora))
    a.panel.press(.enter)
    #expect(a.m == before)
    a.panel.press(.up); a.panel.press(.up); a.panel.press(.up); a.panel.press(.up)
    #expect(a.m == focused)
  }

  @Test func okienkoSzesciuWierszyIdzieZaFokusem() {
    let rows = (1...8).map { sent("mpo_\($0)", "answered", created: t0 - Double(20 - $0) * minute, ended: t0 - Double(19 - $0) * minute, answerHead: "ok") }
    let a = AskHarness(outbox: rows)
    a.open()
    #expect(a.rows.map(\.id) == (3...8).map { "mpo_\($0)" })
    #expect(a.texts.first == "2 earlier questions · ↑ to see them")
    for _ in 0..<8 { a.panel.press(.up) }
    #expect(a.rows.first?.id == "mpo_1")
    #expect(a.rows.first?.focused == true)
  }

  // MARK: wyłączony Multiplayer i dane od osoby

  @Test func wylaczonyMultiplayerZamykaEkranOsoby() {
    let a = AskHarness(outbox: [sent("mpo_1", "queued")])
    a.open()
    #expect(a.m.title == "Multiplayer › Nora")
    a.panel.perform(.turnOff)
    #expect(a.m.title == "Multiplayer")
    #expect(!a.m.lines.contains { if case .asked = $0 { return true } else { return false } })
    #expect(a.panel.openPersonId == nil)
  }

  // MARK: wyłączone przyjmowanie: nic od osoby

  @Test func wylaczonePrzyjmowanieBezAskIBezEkranuOsoby() {
    let a = AskHarness(outbox: [sent("mpo_1", "declined", created: t0 - 9 * minute, ended: t0 - minute,
                                     side: ["label": "Declined", "reason": "Busy until Friday"])], accept: false)
    a.on()
    a.panel.focus(.person(nora))
    #expect(!a.keyWords.contains("↵ ask"))
    #expect(!a.keyWords.contains("⇥ ask"))
    a.panel.press(.enter)
    a.panel.press(.up)
    #expect(a.m.title == "Multiplayer")
    a.panel.perform(.ask(nora))
    #expect(a.panel.openPersonId == nil, "openPerson odmawia przy odczytanym acceptRequests:false")
    #expect(!a.texts.contains { $0.contains("Busy") })
    #expect(a.t.calls.filter { $0.path == "outbox" }.isEmpty, "listy wysłanych nikt nie czyta")
  }

  @Test func statusZWylaczonymPrzyjmowaniemZamykaOtwartyEkranOsoby() {
    let a = AskHarness(outbox: [sent("mpo_1", "declined", created: t0 - 9 * minute, ended: t0 - minute,
                                     side: ["label": "Declined", "reason": "Busy until Friday"])])
    a.open()
    a.keys("Lunch?")
    a.panel.press(.up)
    #expect(a.texts.first == "✗ Busy until Friday")
    a.t.ok("GET status", status(accept: false))
    a.panel.poll()
    #expect(a.panel.openPersonId == nil)
    #expect(a.m.title == "Multiplayer")
    #expect(a.m.focus == .person(nora), "fokus na wierszu osoby")
    #expect(!a.texts.contains { $0.contains("Busy") })
    // Po włączeniu ekran wraca z niewysłanym tekstem.
    a.t.ok("GET status", status(accept: true))
    a.panel.poll()
    a.panel.focus(.person(nora))
    a.panel.press(.enter)
    #expect(a.m.title == "Multiplayer › Nora")
    #expect(a.field == "Lunch?")
  }

  @Test func modelBezOdczytanegoPrzyjmowaniaNieRysujeEkranuOsoby() {
    // Sama warstwa modelu: osoba w danych panelu, a status mówi `acceptRequests:false` albo go nie ma.
    let a = AskHarness(outbox: [sent("mpo_1", "declined", created: t0 - 9 * minute, ended: t0 - minute,
                                     side: ["label": "Declined", "reason": "Busy until Friday"])])
    a.open()
    a.panel.press(.up)
    var i = a.panel.input
    #expect(i.person != nil)
    i.status?.acceptRequests = false
    let off = MultiplayerPanel.model(i, zone: TimeZone(identifier: "UTC")!)
    #expect(off.title == "Multiplayer")
    #expect(!off.lines.contains { if case .asked = $0 { return true } else { return false } })
    i.status = nil
    #expect(MultiplayerPanel.model(i, zone: TimeZone(identifier: "UTC")!).title == "Multiplayer")
  }

  @Test func powodOdmowyINazwaOdOsobyBezZnakowSterujacych() {
    let a = AskHarness(peers: [peer(nora, "No\u{202E}ra\u{0007}")],
                       outbox: [sent("mpo_1", "declined", created: t0 - 9 * minute, ended: t0 - minute,
                                     side: ["label": "Declined", "reason": "Busy\u{001B}[31m \u{2067}until Friday"])])
    a.open()
    a.panel.press(.up)
    #expect(a.m.title == "Multiplayer › Nora")
    let all = a.texts.joined() + a.m.title
    #expect(!all.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E || $0.value == 0x2067 })
    #expect(a.texts.first == "✗ Busy[31m until Friday")
  }

  // MARK: czyste funkcje

  @Test func fragmentyZamaskowaneWyrownaneDoWpisanegoTekstu() {
    #expect(MultiplayerPersonPane.maskedSpans(original: "a SECRET b", masked: "a [redacted:x] b") == [MPSpan(start: 2, length: 6)])
    #expect(MultiplayerPersonPane.maskedSpans(original: "K1 and K2", masked: "[redacted:a] and [redacted:b]")
            == [MPSpan(start: 0, length: 2), MPSpan(start: 7, length: 2)])
    #expect(MultiplayerPersonPane.maskedSpans(original: "abc", masked: "abc") == [])
    #expect(MultiplayerPersonPane.maskedSpans(original: "something else", masked: "x [redacted:a]") == [], "nie pasuje: bez podkreśleń")
    #expect(MultiplayerPersonPane.maskedFragment("with ADMIN_PASS=[redacted:password] and") == "ADMIN_PASS=[redacted:password]")
  }

  @Test func podgladZKontraktuIOdpowiedziListyDekodujaSie() throws {
    #expect(MultiplayerQuestionPreview.decode(try JSONSerialization.data(withJSONObject: preview("a", hits: 1)))?.confirm == confirmA)
    // Zamaskowany tekst bez znaku zgody nie ma drogi wysyłki.
    var p = preview("a", hits: 1)
    var inner = p["preview"] as! [String: Any]
    inner["confirm"] = NSNull()
    p["preview"] = inner
    #expect(MultiplayerQuestionPreview.decode(try JSONSerialization.data(withJSONObject: p)) == nil)
    let blocked = MultiplayerQuestionPreview.decode(try JSONSerialization.data(withJSONObject: preview("a", blocked: true)))
    #expect(blocked?.blocked == true && blocked?.token == nil)
    let rows = try MultiplayerDecode.outbox(try JSONSerialization.data(withJSONObject: ["ok": true, "outbox": [sent("mpo_1", "queued")]]))
    #expect(rows.first?.quoteHead == "Which endpoint do you use for refunds?")
  }
}
