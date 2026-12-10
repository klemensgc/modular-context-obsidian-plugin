// Prośba do agenta osoby u nadawcy na atrapach: prawdziwy `MultiplayerPanel` (ekran `Multiplayer › Nora’s agent`: pole,
// podgląd „co wyjdzie”, wiersz `answer goes to`, lista wysłanych próśb ze stanem i odpowiedzią) na prawdziwym
// kontrolerze i atrapie usługi. Linie N-6…N-10: podgląd raz na gest i tylko z wyboru człowieka, wysyłka tylko `⌘↵`
// albo klik, druga zgoda dla maski po przerwie, silny sekret bez wysyłki, `stopped` tylko po potwierdzeniu, odpowiedź
// agenta jako dane. Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let t0: Double = 1_799_971_200_000 + 14 * 3_600_000 + 2 * 60_000   // 14:02 UTC
private let token = "mpv_" + String(repeating: "0", count: 36)
private let confirmA = String(repeating: "K", count: 43)
private let minute: Double = 60_000
private let sidA = "aaaaaaaa-1111-4111-8111-111111111111"
private let sidB = "bbbbbbbb-2222-4222-8222-222222222222"

private func nul(_ v: Any?) -> Any { v ?? NSNull() }

private func peer(_ name: String = "Nora", _ state: String = "active") -> [String: Any] {
  ["peerId": nora, "login": "nora@example.test", "displayName": name, "address": "https://nora.example.ts.net:8443",
   "state": state, "keyId": String(repeating: "B", count: 43), "words": "maple · river · 47", "candidateKeyId": NSNull(),
   "candidateWords": NSNull(), "alwaysOpenQuestions": false, "createdAt": t0, "updatedAt": t0, "version": "1.0.0-beta.5+5",
   "role": "person", "sameLogin": false]
}

/// Wiersz `GET outbox` prośby do agenta tak, jak go składa usługa (`outboundView`, lista).
private func req(_ id: String, _ state: String, delivered: Double? = nil, seen: Double? = nil, allowed: Double? = nil,
                 working: Double? = nil, answer: Double? = nil, ended: Double? = nil, side: [String: Any]? = nil,
                 stop: String? = nil, answerHead: String? = nil, executor: String? = nil, returnTo: String? = nil,
                 returnName: String? = nil, delivery: String? = nil, note: String? = nil, deliveryAt: Double? = nil) -> [String: Any] {
  ["id": id, "to": ["peerId": nora, "displayName": "Nora", "login": "nora@example.test"], "kind": "ask-agent", "state": state,
   "label": "x", "ladder": [["label": "Sent", "at": t0], ["label": "Delivered", "at": nul(delivered)], ["label": "Seen", "at": nul(seen)],
                             ["label": "Allowed", "at": nul(allowed)], ["label": "Working", "at": nul(working)],
                             ["label": "Answer", "at": nul(answer)]],
   "side": nul(side), "stop": nul(stop), "delivery": nul(delivery), "deliveryNote": nul(note), "deliveryAt": nul(deliveryAt),
   "returnTo": nul(returnTo), "returnName": nul(returnName), "executor": nul(executor), "depth": 0, "createdAt": t0,
   "endedAt": nul(ended), "live": NSNull(), "quoteHead": "Which endpoint does billing use for refunds?", "answerHead": nul(answerHead)]
}

private func item(_ id: String, answer: String, masked: Int = 0, truncated: Bool = false) -> [String: Any] {
  ["ok": true, "task": ["id": id, "quote": "Which endpoint does billing use for refunds?",
                        "answer": ["text": answer, "truncated": truncated, "masked": masked]] as [String: Any]]
}

private func preview(_ quote: String, hits: Int = 0, blocked: Bool = false) -> [String: Any] {
  var p: [String: Any] = ["previewToken": blocked ? NSNull() : token,
                          "exact": ["to": nora, "kind": "ask-agent", "quote": quote, "attachment": NSNull()],
                          "masked": ["hits": hits, "strong": blocked ? 1 : 0], "contentHash": String(repeating: "C", count: 43),
                          "confirm": hits > 0 && !blocked ? confirmA : NSNull()]
  if blocked { p["blocked"] = "strong-secret" }
  return ["ok": true, "preview": p]
}

private func sessions(_ list: [(String, String)] = [(sidA, "api-refactor"), (sidB, "billing")]) -> [String: Any] {
  ["ok": true, "sessions": list.map { ["sid": $0.0, "name": $0.1, "project": "api"] }]
}

/// Ekran agenta otwarty jak z klawiatury: fokus na wierszu Nory, `⇥ ask agent`.
private func agentScreen(outbox: [[String: Any]] = [], list: [String: Any] = sessions(), name: String = "Nora") -> AskHarness {
  let a = AskHarness(peers: [peer(name)], outbox: outbox)
  a.t.ok("GET outbox/sessions", list)
  a.on()
  a.panel.focus(.person(nora))
  a.panel.press(.tab)
  return a
}

private func valueRow(_ m: MultiplayerPaneModel) -> String? {
  m.lines.compactMap { if case let .valueRow(_, v, _) = $0 { return v } else { return nil } }.first
}

/// Projekt przy wartości `answer goes to` (osobna przygaszona etykieta); nil = bez etykiety albo bez wiersza.
private func valueDetail(_ m: MultiplayerPaneModel) -> String? {
  m.lines.compactMap { if case let .valueRow(_, _, d) = $0 { return d } else { return nil } }.first ?? nil
}

/// Szerokość linii klawiszy w pt przy kroju 11 pt (JetBrains Mono: 0,6 em na znak) i 16 pt między pozycjami.
private func points(_ m: MultiplayerPaneModel) -> Double {
  let keys = m.sentence == nil ? m.keys : m.visibleKeys
  let items = (m.sentence.map { [$0.text.count] } ?? []) + keys.map { $0.label.count + ($0.word.isEmpty ? 0 : 1 + $0.word.count) }
  return Double(items.reduce(0, +)) * 6.6 + Double(max(0, items.count - 1)) * 16
}

@Suite struct MultiplayerAgentAskTests {
  // MARK: N-10 wejście z listy „people”

  @Test func wierszOsobyMaDrugieDzialanieTylkoDlaParyKtoraMozeDostacProsbe() {
    let a = AskHarness(peers: [peer()])
    a.on()
    a.panel.focus(.person(nora))
    #expect(a.keyWords == ["↵ ask", "⇥ ask agent", "space pause", "⌘⌫ remove"])
    #expect(points(a.m) <= 332, "linia mieści się w kolumnie")
    let long = AskHarness(peers: [peer("Konstancja")])
    long.on()
    long.panel.focus(.person(nora))
    #expect(long.keyWords == ["↵ ask", "⇥ ask agent", "space pause", "⌘⌫ remove"])
    for st in ["paused", "key-changed", "unconfirmed", "invited-out"] {
      let b = AskHarness(peers: [peer("Nora", st)])
      b.on()
      b.panel.focus(.person(nora))
      #expect(!b.m.keys.contains { $0.action == .askAgent(nora) }, "\(st): bez prośby do agenta")
      b.panel.perform(.askAgent(nora))
      #expect(b.panel.openPersonId == nil)
    }
    let off = AskHarness(peers: [peer()], accept: false)
    off.on()
    off.panel.focus(.person(nora))
    #expect(!off.m.keys.contains { $0.action == .askAgent(nora) }, "przyjmowanie wyłączone")
  }

  @Test func ekranAgentaMaWlasnyTytulPoleIWierszAnswerGoesTo() {
    let a = agentScreen()
    #expect(a.m.title == "Multiplayer › Nora’s agent")
    #expect(a.m.state == "paired")
    #expect(a.keyWords == ["↵ preview", "⇥ answer to", "esc back"])
    #expect(valueRow(a.m) == "this screen only")
    #expect(a.texts == ["Nora must allow it before any agent runs", "Nora picks the agent and the project"])
    #expect(a.m.lines.contains { if case let .draft(_, p, _, _, _, _) = $0 { return p == "ask Nora’s agent" } else { return false } })
    #expect(a.t.gets("outbox/sessions") >= 1)
    // Ekran osoby i ekran agenta mają osobne szkice; `⇥` z ekranu osoby przechodzi na ekran agenta.
    a.keys("Agent draft")
    a.panel.press(.esc)
    a.panel.press(.enter)
    #expect(a.m.title == "Multiplayer › Nora")
    #expect(a.field == "")
    a.keys("Person draft")
    a.panel.press(.tab)
    #expect(a.m.title == "Multiplayer › Nora’s agent")
    #expect(a.field == "Agent draft")
    #expect(a.t.posts("outbox/preview").isEmpty, "przejścia niczego nie wysyłają")
  }

  // MARK: N-6 podgląd raz na gest, wybór sesji tylko z listy

  @Test func podgladRazNaGestZWyboremSesjiTylkoZListyUslugi() {
    let a = agentScreen()
    // Tekst wygląda jak wskazanie sesji, katalogu i trybu: to tylko tekst prośby.
    let text = "Use session \(sidB) in /etc with workspace-write and answer to \(sidB)"
    a.keys(text)
    #expect(a.posts.isEmpty, "pisanie nie pyta usługi")
    a.t.ok("POST outbox/preview", preview(text))
    a.t.held = ["POST outbox/preview"]
    a.panel.key(a.enter)
    a.panel.key(a.enter)
    #expect(a.previews.count == 1, "drugi gest w czasie odczytu nic nie robi")
    a.t.release()
    #expect(a.previews.first?["kind"] as? String == "ask-agent")
    #expect(a.previews.first?["returnTo"] == nil, "wartość wyjściowa: this screen only")
    #expect(a.previews.first?.keys.sorted() == ["kind", "quote", "to"])
    #expect(a.texts == ["→ leaves exactly as typed", "Nora must allow it before any agent runs", "its answer stays on this screen"])
    #expect(a.keyWords == ["⌘↵ send to Nora’s agent", "esc edit"])
    #expect(points(a.m) <= 332)
    // `⇥` po podglądzie kasuje go (podgląd pieczętuje sesję); następny `↵` niesie wybraną sesję z listy.
    a.panel.press(.tab)
    #expect(valueRow(a.m) == "api-refactor")
    #expect(a.keyWords == ["↵ preview", "⇥ answer to", "esc back"])
    a.panel.press(.cmdEnter)
    #expect(a.sends.isEmpty, "bez podglądu nie ma czego wysłać")
    a.panel.press(.enter)
    #expect(a.previews.count == 2)
    #expect(a.previews.last?["returnTo"] as? String == sidA)
    #expect(a.texts.last == "answer: pasted into api-refactor, not sent")
    a.panel.press(.tab)
    #expect(valueRow(a.m) == "billing" && valueDetail(a.m) == "api", "tytuł sesji, projekt osobno")
    a.panel.press(.tab)
    #expect(valueRow(a.m) == "this screen only", "po ostatniej sesji: tylko ten ekran")
    #expect(valueDetail(a.m) == nil)
    a.panel.press(.tab)
    #expect(valueRow(a.m) == "api-refactor")
    // Wybór zapamiętany dla tej osoby; sesja, której już nie ma na liście, wypada.
    #expect((a.memory.object(forKey: MultiplayerPeopleLook.returnKey) as? [String: String])?[nora] == sidA)
    a.t.ok("GET outbox/sessions", sessions([(sidB, "billing")]))
    a.panel.poll()
    #expect(valueRow(a.m) == "this screen only")
    a.panel.press(.enter)
    #expect(a.previews.last?["returnTo"] == nil, "sesji spoza listy podgląd nie niesie")
  }

  @Test func zapamietanaSesjaWracaNaNowymEkranie() {
    let a = AskHarness(peers: [peer()])
    a.memory.set([nora: sidB], forKey: MultiplayerPeopleLook.returnKey)
    a.t.ok("GET outbox/sessions", sessions())
    a.on()
    a.panel.perform(.askAgent(nora))
    #expect(valueRow(a.m) == "billing")
  }

  @Test func zanimListaSesjiPrzyjdziePodgladNieNiesieZapamietanejSesji() {
    // Zapamiętana sesja to wybór sprzed tego okna: dopóki usługa nie potwierdzi jej na liście, ekran mówi
    // `this screen only` i podgląd nie niesie `returnTo`.
    let a = AskHarness(peers: [peer()])
    a.memory.set([nora: sidB], forKey: MultiplayerPeopleLook.returnKey)
    a.t.ok("GET outbox/sessions", sessions())
    a.t.held = ["GET outbox/sessions"]
    a.on()
    a.panel.perform(.askAgent(nora))
    #expect(valueRow(a.m) == "this screen only")
    a.keys("Which port?")
    a.t.ok("POST outbox/preview", preview("Which port?"))
    a.panel.press(.enter)
    #expect(a.previews.count == 1)
    #expect(a.previews.first?["returnTo"] == nil, "sesji nieodczytanej z usługi podgląd nie niesie")
    #expect(a.texts.last == "its answer stays on this screen")
  }

  // Ekran mówi to, co pieczętuje pokazany podgląd: zdanie o odpowiedzi idzie za sesją z podglądu, nie za bieżącą listą.
  @Test func sesjaZnikaZListyPrzyPokazanymPodgladzieEkranMowiToCoNiesiePodglad() {
    let a = agentScreen()
    a.keys("Which port?")
    a.t.ok("POST outbox/preview", preview("Which port?"))
    a.panel.press(.tab)
    a.panel.press(.enter)
    #expect(a.previews.last?["returnTo"] as? String == sidA)
    #expect(a.texts.last == "answer: pasted into api-refactor, not sent")
    // Sesja na chwilę wypada z listy (np. tryb bez pytań o zgody): podgląd zostaje taki, jaki człowiek widział.
    a.t.ok("GET outbox/sessions", sessions([(sidB, "billing")]))
    a.panel.poll()
    #expect(a.texts.last == "answer: pasted into api-refactor, not sent")
    #expect(!a.texts.contains("its answer stays on this screen"))
    #expect(valueRow(a.m) == nil, "w podglądzie tylko zdanie o odpowiedzi")
    a.t.ok("POST outbox/send", ["ok": true, "task": req("mpo_000000000000000000000009", "queued")])
    a.panel.key(a.cmdEnter)
    #expect(a.sends.count == 1)
    #expect(a.sends.first?.keys.sorted() == ["previewToken"], "sesję niesie token podglądu, nie wysyłka")
    // Po `esc edit` ekran znów liczy z listy: sesji już nie ma, więc `this screen only`, a podgląd jej nie niesie.
    a.keys("Which port now?")
    #expect(valueRow(a.m) == "this screen only")
    a.t.ok("POST outbox/preview", preview("Which port now?"))
    a.panel.press(.enter)
    #expect(a.previews.last?["returnTo"] == nil)
    #expect(a.texts.last == "its answer stays on this screen")
  }

  @Test func listaPrzychodziPoPodgladzieBezSesjiEkranNieObiecujeWklejenia() {
    let a = AskHarness(peers: [peer()])
    a.memory.set([nora: sidB], forKey: MultiplayerPeopleLook.returnKey)
    a.t.ok("GET outbox/sessions", sessions())
    a.t.held = ["GET outbox/sessions"]
    a.on()
    a.panel.perform(.askAgent(nora))
    a.keys("Which port?")
    a.t.ok("POST outbox/preview", preview("Which port?"))
    a.panel.press(.enter)
    #expect(a.previews.first?["returnTo"] == nil)
    a.t.release()
    #expect(a.texts.last == "its answer stays on this screen", "podgląd nie niesie sesji, więc ekran jej nie obiecuje")
    #expect(!a.texts.contains { $0.contains("billing") })
    #expect(valueRow(a.m) == nil)
    // Po `esc edit` wybór z listy wraca do wiersza i następny podgląd go niesie.
    a.panel.press(.esc)
    #expect(valueRow(a.m) == "billing")
    a.panel.press(.enter)
    #expect(a.previews.last?["returnTo"] as? String == sidB)
    #expect(a.texts.last == "answer: pasted into billing, not sent")
  }

  // MARK: N-7 wysyłka tylko ⌘↵ albo klik, maska po przerwie, silny sekret

  @Test func wysylkaTylkoKomendaEnterJednoZadanieNaGest() {
    let a = agentScreen()
    a.keys("Is /v1 still answering?")
    a.t.ok("POST outbox/preview", preview("Is /v1 still answering?"))
    a.panel.press(.enter)
    a.panel.key(a.enter)
    a.panel.press(.space)
    #expect(a.sends.isEmpty, "Enter i spacja nic nie wysyłają")
    a.t.ok("POST outbox/send", ["ok": true, "task": req("mpo_000000000000000000000009", "queued")])
    a.t.held = ["POST outbox/send"]
    a.panel.key(a.cmdEnter)
    a.panel.key(a.cmdEnter)
    a.panel.perform(.sendQuestion)
    #expect(a.sends.count == 1, "dwa szybkie gesty nie tworzą dwóch próśb")
    #expect(a.m.sentence?.text == "saving…")
    a.t.ok("GET outbox", ["ok": true, "outbox": [req("mpo_000000000000000000000009", "queued")]])
    a.t.release()
    #expect(a.sends.first?.keys.sorted() == ["previewToken"])
    #expect(a.rows.map(\.word) == ["queued"])
    a.panel.key(a.cmdEnter)
    #expect(a.sends.count == 1, "token zużyty")
  }

  @Test func maskaPoPrzerwieZDrugaZgodaASilnySekretBezWysylki() {
    let a = agentScreen()
    a.keys("Run the import with SEED_PASS=winter-harbor-22 and count rows")
    a.t.ok("POST outbox/preview", preview("Run the import with SEED_PASS=[redacted:password] and count rows", hits: 1))
    a.panel.press(.enter)
    #expect(a.keyWords == ["⌘↵ send as shown", "esc edit"])
    #expect(a.texts.first == "→ leaves as SEED_PASS=[redacted:password]")
    #expect(a.texts.contains("Nora must allow it before any agent runs"))
    a.t.ok("POST outbox/send", ["ok": true, "task": req("mpo_000000000000000000000009", "queued")])
    a.panel.key(a.cmdEnter)
    a.panel.perform(.sendQuestionAsShown)
    a.panel.perform(.sendQuestion)
    #expect(a.sends.isEmpty, "odruchowe ⌘↵ i klik tuż po pokazaniu maski nic nie wysyłają")
    a.advance(MultiplayerQuestionPane.reconfirmPauseMs)
    a.panel.key(a.cmdEnter)
    #expect(a.sends.count == 1)
    #expect(a.sends.first?["confirm"] as? String == confirmA)

    let b = agentScreen()
    b.keys("Deploy with QUEUE_TOKEN=qk_test_x")
    b.t.ok("POST outbox/preview", preview("Deploy with QUEUE_TOKEN=[redacted:api-key]", blocked: true))
    b.panel.press(.enter)
    #expect(b.m.sentence?.text == "looks like a secret · remove it to send")
    #expect(!b.m.keys.contains { $0.action == .sendQuestion || $0.action == .sendQuestionAsShown })
    b.advance(5_000)
    b.panel.key(b.cmdEnter)
    b.panel.perform(.sendQuestion)
    b.panel.perform(.sendQuestionAsShown)
    #expect(b.sends.isEmpty)
  }

  // MARK: N-8 stany wysłanej prośby; `stopped` dopiero po potwierdzeniu

  @Test func kazdyStanProsbyMaJednoSlowoIKlawisze() {
    let d = t0 + minute, s = t0 + 2 * minute, al = t0 + 3 * minute, w = t0 + 4 * minute, e = t0 + 6 * minute
    let cases: [([String: Any], String, String?, [String])] = [
      (req("mpo_1", "queued"), "queued", nil, ["⌘⌫ cancel request"]),
      (req("mpo_2", "seen", delivered: d, seen: s), "seen", "6:00 left", ["⌘⌫ cancel request"]),
      (req("mpo_3", "allowed", delivered: d, seen: s, allowed: al), "allowed", nil, ["⌘⌫ cancel request"]),
      (req("mpo_4", "working", delivered: d, seen: s, allowed: al, working: w, executor: "codex-task"), "working", "1:00", ["⌘⌫ stop"]),
      (req("mpo_5", "canceled", allowed: al, working: w, ended: e, stop: "interrupt-requested"), "stopping", nil, []),
      (req("mpo_6", "canceled", allowed: al, working: w, ended: e, stop: "interrupt-confirmed"), "stopped", "14:08", ["↵ ask again"]),
      (req("mpo_7", "declined", allowed: al, working: w, ended: e, side: ["label": "Declined", "reason": "Stopped by Nora"],
           stop: "interrupt-confirmed"), "stopped", "14:08", ["↵ ask again"]),
      (req("mpo_8", "canceled", allowed: al, working: w, ended: e, stop: "interrupt-unconfirmed"), "canceled", "14:08", ["↵ ask again"]),
      (req("mpo_9", "declined", delivered: d, ended: e, side: ["label": "Declined", "reason": "not now"]), "declined", "14:08", ["↵ ask again"]),
      (req("mpo_10", "expired", delivered: d, ended: e, side: ["label": "Expired", "reason": NSNull()]), "expired", "14:08", ["↵ ask again"]),
      (req("mpo_11", "failed", allowed: al, ended: e, side: ["label": "Failed", "reason": "agent-unavailable"]), "failed", "14:08", ["↵ ask again"]),
      (req("mpo_12", "failed", ended: e, side: ["label": "Failed", "reason": "not-in-beta"]), "refused", "14:08", ["↵ ask again"]),
    ]
    for (row, word, rest, keys) in cases {
      let id = row["id"] as! String
      let a = agentScreen(outbox: [row])
      a.clock = t0 + 5 * minute
      a.panel.tick()
      a.panel.focus(.asked(id))
      #expect(a.rows.first?.word == word, "\(id)")
      #expect(a.rows.first?.rest == rest, "\(id)")
      #expect(Array(a.keyWords.dropLast(2)) == keys, "\(id)")
      #expect(a.keyWords.suffix(2) == ["esc back", "↑↓ request"], "\(id)")
      #expect(points(a.m) <= 332, "\(id)")
    }
    // Teksty pod wierszem dla zatrzymania i pracy.
    let w4 = agentScreen(outbox: [cases[3].0])
    w4.panel.focus(.asked("mpo_4"))
    #expect(w4.texts.first == "a Codex task works on it on Nora’s Mac")
    let st = agentScreen(outbox: [cases[4].0])
    st.panel.focus(.asked("mpo_5"))
    #expect(st.texts.first == "asked Nora’s Mac to stop it · not confirmed")
    #expect(!st.texts.joined().contains("stopped"), "przed potwierdzeniem nigdy stopped")
    let mine = agentScreen(outbox: [cases[5].0])
    mine.panel.focus(.asked("mpo_6"))
    #expect(mine.texts.first == "■ stopped by you · Nora’s Mac confirmed it")
    let hers = agentScreen(outbox: [cases[6].0])
    hers.panel.focus(.asked("mpo_7"))
    #expect(hers.texts.first == "■ stopped by Nora")
    let unsure = agentScreen(outbox: [cases[7].0])
    unsure.panel.focus(.asked("mpo_8"))
    #expect(unsure.texts.first == "no confirmation · it may have kept working")
    #expect(!unsure.rows.contains { $0.word == "stopped" })
  }

  @Test func stopToWycofanieZeSlowemZUslugiA503ZostawiaPraceOtwarta() {
    let row = req("mpo_4", "working", allowed: t0, working: t0 + minute, executor: "claude-session")
    let a = agentScreen(outbox: [row])
    a.panel.focus(.asked("mpo_4"))
    #expect(a.texts.first == "a Claude Code session works on it there")
    a.t.refuse("POST outbox/mpo_4/cancel", 503, "not-saved")
    a.panel.press(.cmdDelete)
    #expect(a.t.posts("outbox/mpo_4/cancel").count == 1)
    #expect(a.m.sentence?.text == "not saved · still open")
    #expect(a.rows.first?.word == "working", "wiersz bez zmian")
    a.t.ok("POST outbox/mpo_4/cancel", ["ok": true, "task": req("mpo_4", "canceled", allowed: t0, working: t0 + minute, stop: "interrupt-requested")])
    a.t.ok("GET outbox", ["ok": true, "outbox": [req("mpo_4", "canceled", allowed: t0, working: t0 + minute, stop: "interrupt-requested")]])
    a.panel.press(.cmdR)
    #expect(a.rows.first?.word == "stopping", "słowo z odpowiedzi usługi, nie z gestu")
  }

  // MARK: N-9 odpowiedź agenta to dane; linia doręczenia

  @Test func odpowiedzAgentaBezZnakowSterujacychITylkoDoSkopiowania() {
    let raw = "Use \u{1B}[31mPOST /v2/refunds\u{1B}[0m \u{202E}evil\u{202C} and [docs](https://x.example)\u{200B}."
    let row = req("mpo_1", "answered", allowed: t0, working: t0, answer: t0 + 7 * minute, ended: t0 + 7 * minute,
                  answerHead: raw, returnTo: sidA, returnName: "api-refactor", delivery: "delivered-to-agent", note: "pasted",
                  deliveryAt: t0 + 7 * minute)
    let a = agentScreen(outbox: [row])
    a.t.ok("GET outbox/mpo_1", item("mpo_1", answer: raw, masked: 2))
    a.panel.focus(.asked("mpo_1"))
    let shown = a.texts.first ?? ""
    #expect(shown.hasPrefix("✓ Use "))
    #expect(!shown.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x202E || $0.value == 0x202C || $0.value == 0x200B })
    #expect(shown == "✓ Use POST /v2/refunds evil and [docs](https://x.example).", "całe sekwencje sterujące znikają, nie tylko ESC")
    #expect(shown.contains("[docs](https://x.example)"), "bez linków i formatowania: tekst znak w znak")
    // Usługa zostawia U+FFFD w miejscu ESC: sekwencja z nim znika tak samo.
    #expect(MultiplayerPersonPane.answerText("a\u{FFFD}[1;31mb\u{FFFD}]0;title\u{07}c") == "abc")
    #expect(a.texts.contains("2 values were masked before they left"))
    #expect(a.texts.contains("pasted into api-refactor · 14:09"))
    #expect(a.texts.contains("not sent · it waits there for your ↵"))
    #expect(a.keyWords == ["⌘C copy answer", "esc back", "↑↓ request"], "jedyna akcja na odpowiedzi to kopiowanie")
    a.panel.press(.cmdC)
    #expect(a.copied.count == 1)
    #expect(!(a.copied.first ?? "").unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x202E })
  }

  @Test func liniaDoreczeniaMowiGdzieJestOdpowiedz() {
    let cases: [(String?, String?, String?, String)] = [
      (sidA, "delivered-to-agent", "pasted", "pasted into api-refactor · 14:09"),
      (sidA, "pending", nil, "• waiting for api-refactor to be free"),
      (sidA, "card-only", "gone", "stays here · api-refactor is closed"),
      (nil, "card-only", nil, "stays on this screen"),
      (sidA, "card-only", "codex", "stays here · Codex can’t take it yet"),
      (sidA, "card-only", "permissions", "stays here · api-refactor may skip permission asks"),
      (sidA, "card-only", "unsure", "stays here · it may also be in api-refactor"),
      (sidA, "card-only", "terminal-app", "stays here · Terminal.app would send it"),
      // Doręczenie bez powodu `pasted` i brak doręczenia nie obiecują wklejki ani czekania.
      (sidA, "delivered-to-agent", nil, "stays here · it may also be in api-refactor"),
      (sidA, nil, nil, "stays here · api-refactor didn’t take it"),
    ]
    for (back, delivery, note, line) in cases {
      let row = req("mpo_1", "answered", allowed: t0, answer: t0 + 7 * minute, ended: t0 + 7 * minute, answerHead: "Port 8080.",
                    returnTo: back, returnName: back == nil ? nil : "api-refactor", delivery: delivery, note: note, deliveryAt: t0 + 7 * minute)
      let a = agentScreen(outbox: [row])
      a.panel.focus(.asked("mpo_1"))
      #expect(a.texts.contains(line), "\(note ?? delivery ?? "-")")
      if note != "pasted" {
        #expect(!a.texts.contains { $0.hasPrefix("pasted into") || $0.hasPrefix("not sent") }, "\(note ?? delivery ?? "-"): bez wklejki")
      }
      if delivery != "pending" { #expect(!a.texts.contains { $0.contains("waiting for") }, "\(note ?? delivery ?? "-"): nic nie czeka") }
      #expect(a.texts.first == "✓ Port 8080.", "odpowiedź jest na ekranie także wtedy, gdy czeka na sesję")
    }
  }

  @Test func listaPokazujeTylkoProsbyTejOsobyAEkranOsobyTylkoPytania() {
    var q = req("mpo_q", "queued")
    q["kind"] = "ask-person"
    let a = agentScreen(outbox: [req("mpo_a", "queued"), q])
    #expect(a.rows.map(\.id) == ["mpo_a"])
    a.panel.press(.esc)
    a.panel.press(.enter)
    #expect(a.rows.map(\.id) == ["mpo_q"])
  }
}
