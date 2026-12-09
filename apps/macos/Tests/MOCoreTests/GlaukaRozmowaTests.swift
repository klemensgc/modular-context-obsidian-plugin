// WP-GLAUKA-ROZMOWA, paczka A (§13.1): rozmowa z Glauką w widgecie — wątek, mowa `say`, nasłuch po odpowiedzi
// (FOLLOW) z bezpiecznikami, auto-stop po ciszy, zgoda słowem z odliczaniem, akcje z `suggestions`, klik-stop garbu,
// język mowy, głos odpowiedzi (ElevenLabs / Mac / cisza, limit dzienny), most `say` modułu, ustawienia.
// Dane wyłącznie demo (Docs, Deck, Invoices, Landing, Forms, Wave 12).
import Foundation
import Testing
@testable import MOCore

// MARK: - dane demo (kształt `plan.glauka` z demona, §5.1; treść z przebiegu A2 na danych demo)

enum GlaukaDemo {
  static let cid = "c_0123456789ab"

  static func plan(id: String = "pl_demo0001", reply: String, deliveries: [[String: Any]] = [],
                   glauka: [String: Any]?) -> GlaukaPlanReply {
    var p: [String: Any] = ["id": id, "source": "model", "reply": reply, "deliveries": deliveries, "actions": [],
                            "expiresAt": 0]
    if let g = glauka { p["glauka"] = g }
    return try! GlaukaPlanReply.decode(["ok": true, "plan": p])
  }

  static func view(say: String, lang: String = "en", intent: String = "done", points: [String] = [],
                   suggestions: [[String: Any]] = [], journal: String = "ok") -> [String: Any] {
    ["v": 1, "conversationId": cid, "intent": intent, "lang": lang, "say": say, "points": points,
     "suggestions": suggestions, "refs": [], "journal": journal]
  }

  /// Pytanie 1 („What did we do today?”).
  static let q1 = plan(reply: "Today Deck built the Wave 12 pitch.", glauka: view(
    say: "Today Deck built the Wave 12 pitch, Invoices fixed VAT rounding, and the Wave 12 checks workflow completed. Docs is waiting for you.",
    points: ["09:40 Deck: 3-slide pitch ready, artifact \"Wave 12 pitch\"", "10:31 Invoices: VAT rounding fixed, tests green",
             "10:31 Commit a1b2c3d \"Fix: VAT rounding\", PR #7", "11:00 Workflow \"Wave 12 checks\" done, 4/4 phases"],
    suggestions: [["id": "s1", "kind": "ask", "label": "Tell me more", "text": "Tell me more about Docs.", "run": "tap"]]))

  /// Pytanie 4 („What is Docs waiting for?”): dwie odpowiedzi do potwierdzenia + Open.
  static let q4 = plan(reply: "Docs is waiting on your decision.", glauka: view(
    say: "Docs is waiting on your decision: keep the v1 API section or remove it.", intent: "agent",
    points: ["Question: \"Keep the v1 API section or remove it?\""],
    suggestions: [
      ["id": "s1", "kind": "answer", "agentId": "p:0:2", "agentName": "Docs", "label": "Keep v1", "requestId": "req_docs_v1",
       "option": 0, "confirmText": "Answering Docs: Keep v1", "run": "confirm"],
      ["id": "s2", "kind": "answer", "agentId": "p:0:2", "agentName": "Docs", "label": "Remove v1", "requestId": "req_docs_v1",
       "option": 1, "confirmText": "Answering Docs: Remove v1", "run": "confirm"],
      ["id": "s3", "kind": "open", "agentId": "p:0:2", "agentName": "Docs", "label": "Open Docs", "run": "tap"],
    ]))

  /// Pytanie 5 („Open it”): open z `run:"now"`.
  static let q5 = plan(reply: "Opening Docs.", glauka: view(
    say: "Opening the Docs terminal.", intent: "command",
    suggestions: [["id": "s1", "kind": "open", "agentId": "p:0:2", "agentName": "Docs", "label": "Open Docs", "run": "now"]]))

  /// Pytanie 10 („Tell Invoices to add a test for a zero VAT rate.”): jedna wysyłka do potwierdzenia.
  static let q10 = plan(id: "pl_demo0010", reply: "I suggest asking Invoices to add a test.",
                        deliveries: [["agentId": "p:0:3", "agentName": "Invoices",
                                      "prompt": "Add a test for a zero VAT rate in invoice totals."]],
                        glauka: view(say: "I suggest asking Invoices to add a test for a zero VAT rate. Confirm and I'll send it.",
                                     intent: "command",
                                     suggestions: [["id": "s1", "kind": "send", "agentId": "p:0:3", "agentName": "Invoices",
                                                    "label": "Send to Invoices", "confirmText": "Sending to Invoices",
                                                    "planId": "pl_demo0010", "run": "confirm"]]))

  /// Pytanie 2 po polsku.
  static let q2 = plan(reply: "Dziś Deck zbudował pitch.", glauka: view(
    say: "Dziś Deck zbudował 3 slajdy pitchu, a Invoices poprawił zaokrąglanie VAT.", lang: "pl"))
}

/// Rozmowa otwarta, pytanie wysłane, plan przyszedł (zegar `now`). Domyślnie pytanie głosem (autopilot etap 1:
/// odpowiedź czytana tylko po pytaniu głosem); `voice: false` = pole tekstowe.
private func answered(_ reply: GlaukaPlanReply, ask: String = "What did we do today?", now: Double = 1_000,
                      voice: Bool = true, into c: inout GlaukaConversation) -> [GlaukaCapsuleEffect] {
  if !c.isOpen { _ = c.tapOwl(now: now) }
  if voice {
    _ = c.wave()
    _ = c.wave()
    _ = c.voiceText(ask, now: now)
  } else {
    _ = c.pencil()
    c.draft = ask
    _ = c.submit(now: now)
  }
  return c.planned(reply, name: { _ in nil }, now: now)
}

@Suite struct GlaukaRozmowaTests {
  // MARK: plan i dekodowanie

  @Test func planZPolemGlaukaIBez() throws {
    let g = try #require(GlaukaDemo.q4.glauka)
    #expect(g.lang == "en" && g.intent == "agent" && g.conversationId == GlaukaDemo.cid)
    #expect(g.suggestions.map(\.label) == ["Keep v1", "Remove v1", "Open Docs"])
    #expect(g.suggestions.map(\.run) == [.confirm, .confirm, .tap])
    #expect(g.suggestions[1].option == 1 && g.suggestions[1].requestId == "req_docs_v1")
    let old = GlaukaDemo.plan(reply: "Hi.", glauka: nil)
    #expect(old.glauka == nil && old.plan.plan.reply == "Hi.")
    // Zły kształt pola `glauka` = stary demon (plan zostaje).
    let bad = GlaukaDemo.plan(reply: "Hi.", glauka: ["v": 2, "say": "x"])
    #expect(bad.glauka == nil)
  }

  @Test func sugestieBezWymaganychPolOdrzucone() {
    #expect(GlaukaSuggestion.decode(["id": "s1", "kind": "answer", "agentId": "p:0:2", "label": "Keep v1", "run": "confirm"]) == nil,
            "answer bez requestId/option")
    #expect(GlaukaSuggestion.decode(["id": "s4", "kind": "open", "agentId": "p:0:2", "label": "Open", "run": "tap"]) == nil)
    #expect(GlaukaSuggestion.decode(["id": "s1", "kind": "push", "agentId": "p:0:2", "label": "Push", "run": "now"]) == nil)
    #expect(GlaukaSuggestion.decode(["id": "s1", "kind": "send", "agentId": "p:0:3", "label": "Send", "run": "tap"]) == nil,
            "send bez planId")
    // send/answer/stop zawsze czekają na potwierdzenie, nawet gdy przyszło `now`.
    let s = GlaukaSuggestion.decode(["id": "s1", "kind": "stop", "agentId": "p:0:1", "label": "Stop Deck", "run": "now"])
    #expect(s?.run == .confirm)
    #expect(GlaukaSuggestion.decode(["id": "s1", "kind": "answer", "agentId": "p:0:2", "label": "Keep", "requestId": "r",
                                     "option": true, "run": "confirm"]) == nil, "option logiczne to nie indeks")
  }

  @Test func cialaPlanuIDid() throws {
    let b = try #require(try JSONSerialization.jsonObject(with: SuperagentCommands.glaukaPlan(
      message: "What did we do today?", aboutId: nil, conversationId: GlaukaDemo.cid, surface: "widget")) as? [String: Any])
    #expect(b["persona"] as? String == "glauka" && b["conversationId"] as? String == GlaukaDemo.cid)
    #expect(b["surface"] as? String == "widget" && b["mode"] as? String == "model")
    let bad = try #require(try JSONSerialization.jsonObject(with: SuperagentCommands.glaukaPlan(
      message: "x", aboutId: nil, conversationId: "c_XYZ", surface: "capsule")) as? [String: Any])
    #expect(bad["conversationId"] == nil && bad["surface"] == nil, "zły kształt = bez pola (demon dałby 400)")
    let d = try #require(try JSONSerialization.jsonObject(with: SuperagentCommands.glaukaDid(GlaukaDid(
      conversationId: GlaukaDemo.cid, suggestionId: "s1", kind: .answer, agentId: "p:0:2", ok: true,
      label: String(repeating: "k", count: 120)))) as? [String: Any])
    #expect(d["kind"] as? String == "answer" && d["ok"] as? Bool == true && (d["label"] as? String)?.count == 80)
    #expect(SuperagentCommands.didPath == "/api/glauka/did")
  }

  @Test func watekIdentyfikator() {
    #expect(GlaukaThread.isConversationId("c_0123456789ab"))
    #expect(!GlaukaThread.isConversationId("c_0123456789AB") && !GlaukaThread.isConversationId("c_0123"))
    for _ in 0..<50 { #expect(GlaukaThread.isConversationId(GlaukaThread.newId())) }
    #expect(GlaukaThread.newId(0) == "c_000000000000")
  }

  // MARK: wątek i mowa

  @Test func odpowiedzMowiSayWJezykuPytania() {
    var c = GlaukaConversation(conversationId: GlaukaDemo.cid)
    let fx = answered(GlaukaDemo.q1, into: &c)
    #expect(fx == [.speak(text: GlaukaDemo.q1.glauka!.say, lang: "en")], "czytane tylko say, nie punkty")
    #expect(c.reply == GlaukaDemo.q1.glauka!.say && c.points.count == 4 && c.phase == .reply)
    var p = GlaukaConversation()
    #expect(answered(GlaukaDemo.q2, ask: "Co zrobiliśmy dzisiaj?", into: &p) ==
            [.speak(text: GlaukaDemo.q2.glauka!.say, lang: "pl")])
    // Stary demon: `reply` skrócone do 2 zdań, język z pytania.
    var o = GlaukaConversation()
    let old = GlaukaDemo.plan(reply: "Dziś Deck skończył pitch. Invoices poprawił VAT. Forms padł o 12:07.", glauka: nil)
    #expect(answered(old, ask: "Co zrobiliśmy dzisiaj?", into: &o) ==
            [.speak(text: "Dziś Deck skończył pitch. Invoices poprawił VAT.", lang: "pl")])
    #expect(o.shown?.legacy == true && o.suggestions.isEmpty)
  }

  @Test func watekOsiemWymianHistoriaIDwadziesciaMinut() {
    var c = GlaukaConversation(conversationId: GlaukaDemo.cid)
    for i in 0..<10 { _ = answered(GlaukaDemo.q1, ask: "Question \(i)", now: 1_000 + Double(i) * 1000, into: &c) }
    #expect(c.exchanges.count == 8 && c.exchanges.first?.you == "Question 2", "≤ 8 wymian")
    #expect(c.position?.index == 8 && c.position?.count == 8)
    c.showPrevious()
    c.showPrevious()
    #expect(c.position?.index == 6 && c.you == "Question 7" && c.browsing && c.suggestions.isEmpty, "historia bez akcji")
    c.showNext()
    c.showNext()
    #expect(!c.browsing && c.position?.index == 8)
    // Zamknięcie dymku nie kończy wątku; po 20 min bez wymiany — nowy wątek.
    _ = c.close()
    _ = c.tapOwl(now: 10_000 + 60_000)
    #expect(c.exchanges.count == 8 && c.conversationId == GlaukaDemo.cid && c.phase == .reply)
    _ = c.close()
    _ = c.tapOwl(now: 10_000 + GlaukaThread.ttlMs + 1)
    #expect(c.exchanges.isEmpty && c.conversationId != GlaukaDemo.cid && c.phase == .choose)
    // „New chat”: nowy identyfikator, pusty dymek.
    _ = answered(GlaukaDemo.q1, into: &c)
    let before = c.conversationId
    _ = c.newChat()
    #expect(c.exchanges.isEmpty && c.conversationId != before && c.phase == .choose)
  }

  @Test func wyciszenieDoKoncaWatku() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &c)
    #expect(c.toggleMute() == [.stopSpeaking] && c.muted)
    #expect(answered(GlaukaDemo.q2, ask: "A wczoraj?", now: 2_000, into: &c).isEmpty, "wyciszona nie mówi")
    #expect(c.toggleMute().isEmpty && !c.muted)
  }

  // MARK: nasłuch po odpowiedzi (FOLLOW) i bezpieczniki

  @Test func followPoMowieMowaWNagranieCiszaCichyKoniec() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &c)
    #expect(c.speechFinished(keepListening: false).isEmpty, "wyłączone w ustawieniach")
    #expect(c.speechFinished(keepListening: true) == [.openFollowMic])
    let opened186 = c.followOpened()
    #expect(opened186 && c.phase == .follow && c.autoTake)
    c.followHeard()
    #expect(c.phase == .recording)
    #expect(c.silenceStop() == [.stopRecording] && c.phase == .transcribing, "cisza po mowie = stop")
    #expect(c.voiceText("And yesterday?", now: 3_000) == [.plan(message: "And yesterday?", aboutId: nil)])
    #expect(c.loop.autoQuestions == 1)
    _ = c.planned(GlaukaDemo.q1, name: { _ in nil }, now: 4_000)
    #expect(c.speechFinished(keepListening: true) == [.openFollowMic])
    let opened194 = c.followOpened()
    #expect(opened194)
    #expect(c.followQuiet() == [.cancelRecording] && c.phase == .reply && c.loop.emptyWindows == 1)
    #expect(c.reply != nil, "odpowiedź zostaje na ekranie")
  }

  @Test func dwaPusteOknaWylaczajaNasluch() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &c)
    for _ in 0..<2 {
      #expect(c.speechFinished(keepListening: true) == [.openFollowMic])
      let opened204 = c.followOpened()
      #expect(opened204)
      _ = c.followQuiet()
    }
    #expect(c.speechFinished(keepListening: true).isEmpty && c.loop.offReason == "off")
    // Klik zeruje bezpieczniki.
    _ = c.wave()
    #expect(c.loop.allowsFollow)
  }

  @Test func trzyPytaniaBezDotykuWylaczajaNasluch() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &c)
    for i in 0..<3 {
      #expect(c.speechFinished(keepListening: true) == [.openFollowMic], "pytanie \(i)")
      let opened218 = c.followOpened()
      #expect(opened218)
      c.followHeard()
      _ = c.silenceStop()
      _ = c.voiceText("And what about Docs?", now: 2_000 + Double(i))
      _ = c.planned(GlaukaDemo.q1, name: { _ in nil }, now: 3_000 + Double(i))
    }
    #expect(c.loop.autoQuestions == 3 && c.speechFinished(keepListening: true).isEmpty && c.loop.offReason == "cap")
  }

  @Test func halucynacjaWhisperaToPusteOkno() {
    for t in ["Dziękuję.", "Thank you.", "Thanks for watching!", "Napisy wykonane przez społeczność", "Subtitles by the team",
              "hmm", "", "  ok  "] {
      #expect(WhisperNoise.isNoise(t), "\(t)")
    }
    for t in ["yes", "send it", "nie", "And yesterday?", "Co czeka na mnie?"] { #expect(!WhisperNoise.isNoise(t), "\(t)") }
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &c)
    _ = c.speechFinished(keepListening: true)
    _ = c.followOpened()
    c.followHeard()
    _ = c.silenceStop()
    #expect(c.voiceText("Thank you.", now: 2_000).isEmpty && c.phase == .reply && c.loop.emptyWindows == 1,
            "nic nie idzie do planu")
  }

  @Test func nieMowiINieSluchaNaraz() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &c)
    // Klik w trakcie mowy (barge-in): najpierw cisza, potem nagranie.
    #expect(c.wave() == [.stopSpeaking, .startRecording])
    // FOLLOW tylko z odpowiedzi; w trakcie nagrania koniec mowy nic nie otwiera.
    #expect(c.speechFinished(keepListening: true).isEmpty)
    // Ogon: `followOpened` po zmianie stanu (np. klik) nie otwiera mikrofonu.
    var d = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &d)
    _ = d.speechFinished(keepListening: true)
    _ = d.pencil()
    let opened255 = d.followOpened()
    #expect(!opened255)
    #expect(AutoEndpoint.speakerTailMs == 400 && AutoEndpoint.followWindowMs == 6000)
  }

  // MARK: auto-stop

  @Test func autoEndpointMowaCiszaLimity() {
    let loud = AutoEndpoint.level(dbfs: -30), quiet = AutoEndpoint.level(dbfs: -48)
    #expect(abs(AutoEndpoint.speechLevel - 0.2) < 1e-9, "−40 dBFS")
    var e = AutoEndpoint(mode: .click)
    // Pierwsze 250 ms pomijane (klik, ogon głośnika).
    for ms in stride(from: 0, to: 250, by: 50) { #expect(e.sample(level: loud, ms: ms) == .keep) }
    var heardAt: Int?
    for ms in stride(from: 250, through: 800, by: 50) where heardAt == nil {
      if e.sample(level: loud, ms: ms) == .heard { heardAt = ms }
    }
    #expect(heardAt == 700, "mowa > 400 ms od 250 ms")
    #expect(e.sample(level: loud, ms: 1_500) == .keep)
    #expect(e.sample(level: quiet, ms: 2_000) == .keep)
    // Autopilot etap 1: kliknięte nagranie nie kończy się ciszą po mowie (koniec drugim klikiem, Enterem, limitem).
    #expect(e.sample(level: quiet, ms: 2_700) == .keep)
    #expect(e.sample(level: quiet, ms: 10_000) == .keep, "pauza nie kończy")
    // Nasłuch po odpowiedzi (FOLLOW) po mowie dalej kończy ciszą 1,2 s.
    var fs = AutoEndpoint(mode: .follow)
    for ms in stride(from: 250, through: 800, by: 50) { _ = fs.sample(level: loud, ms: ms) }
    #expect(fs.sample(level: loud, ms: 1_500) == .keep)
    #expect(fs.sample(level: quiet, ms: 2_699) == .keep)
    #expect(fs.sample(level: quiet, ms: 2_700) == .stop, "cisza 1,2 s po mowie (FOLLOW)")
    #expect(fs.sample(level: quiet, ms: 3_000) == .keep, "decyzja raz")
    // FOLLOW bez mowy: cichy koniec po 6 s; krótki stuk nie jest mową.
    var f = AutoEndpoint(mode: .follow)
    #expect(f.sample(level: loud, ms: 300) == .keep)
    #expect(f.sample(level: quiet, ms: 500) == .keep)
    #expect(f.sample(level: quiet, ms: 5_999) == .keep)
    #expect(f.sample(level: quiet, ms: 6_000) == .quiet)
    // Kliknięte nagranie bez mowy nie kończy się po 6 s, tylko limitem 29 s.
    var k = AutoEndpoint(mode: .click)
    #expect(k.sample(level: quiet, ms: 6_000) == .keep)
    #expect(k.sample(level: quiet, ms: 29_000) == .stop)
  }

  // MARK: zgoda słowem (§6.4)

  @Test func listaSlowZgodyZgodnaZTabela() throws {
    #expect(GlaukaConfirm.confirmWords == ["tak", "tak wyślij", "wyślij", "dawaj", "yes", "send", "send it", "do it"])
    #expect(GlaukaConfirm.denyWords == ["nie", "anuluj", "no", "cancel", "stop"])
    // Strona modułu (`CONFIRM_WORDS`), gdy repo core jest w górę drzewa i stała już istnieje.
    var dir = URL(fileURLWithPath: #filePath)
    var page: String?
    for _ in 0..<8 {
      dir.deleteLastPathComponent()
      let f = dir.appendingPathComponent("core/packages/daemon/src/core/dock-page.ts")
      if let s = try? String(contentsOf: f, encoding: .utf8) { page = s; break }
    }
    if let page, let r = page.range(of: "var CONFIRM_WORDS = [") {
      let rest = page[r.upperBound...]
      let body = rest[..<(rest.firstIndex(of: "]") ?? rest.endIndex)]
      let words = body.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
      #expect(words == GlaukaConfirm.confirmWords, "CONFIRM_WORDS strony = GlaukaConfirm")
    }
  }

  @Test func zgodaTylkoCalaFraza() {
    for t in ["Yes.", "yes", "TAK!", "tak, wyślij", "Send it", "do it…", "dawaj"] { #expect(GlaukaConfirm.classify(t) == .confirm, "\(t)") }
    for t in ["ok", "okay", "jasne", "yeah", "yes please send the report", "tak myślę", "sure"] {
      #expect(GlaukaConfirm.classify(t) == .none, "\(t)")
    }
    for t in ["Nie.", "cancel", "Stop!"] { #expect(GlaukaConfirm.classify(t) == .deny, "\(t)") }
  }

  @Test func yesPoPytaniu10OdliczanieIWysylka() {
    var c = GlaukaConversation(conversationId: GlaukaDemo.cid)
    _ = answered(GlaukaDemo.q10, ask: "Tell Invoices to add a test for a zero VAT rate.", now: 10_000, into: &c)
    #expect(c.suggestions.map(\.label) == ["Send to Invoices"])
    #expect(c.outgoingShown.map(\.text) == ["Add a test for a zero VAT rate in invoice totals."], "treść nad pigułką")
    // „ok” nie jest zgodą: idzie do Glauki jako zwykła wiadomość.
    var o = c
    _ = o.wave()
    _ = o.wave()
    #expect(o.voiceText("ok", now: 11_000) == [.plan(message: "ok", aboutId: nil)] && o.countdown == nil)
    // „yes” (głosem): odliczanie 3 s, nic nie wychodzi od razu.
    _ = c.wave()
    _ = c.wave()
    #expect(c.voiceText("Yes.", now: 12_000) == [.stopSpeaking])
    #expect(c.countdown?.text == "Sending to Invoices" && c.countdown?.secondsLeft(now: 12_000) == 3)
    #expect(c.tick(now: 14_999).isEmpty)
    let fx = c.tick(now: 15_000)
    #expect(fx.count == 1)
    guard case let .runSuggestion(s)? = fx.first else { Issue.record("brak wysyłki"); return }
    #expect(s.kind == .send && s.planId == "pl_demo0010" && c.busyProposal == "s1")
    // Wynik: zdanie, sugestia znika, `did` do dziennika.
    let done = c.suggestionDone("s1", ok: true, sentence: "Sent to Invoices.")
    #expect(done == [.reportDid(GlaukaDid(conversationId: GlaukaDemo.cid, suggestionId: "s1", kind: .send,
                                          agentId: "p:0:3", ok: true))])
    #expect(c.note == "Sent to Invoices." && c.suggestions.isEmpty)
  }

  @Test func zgodaTekstemCancelOdmowaIOkno() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q10, ask: "Tell Invoices to add a test.", now: 10_000, into: &c)
    _ = c.pencil()
    c.draft = "send it"
    _ = c.submit(now: 11_000)
    #expect(c.countdown != nil)
    c.cancelCountdown()
    #expect(c.countdown == nil && c.tick(now: 20_000).isEmpty, "Cancel = nic nie wychodzi")
    // Odmowa porzuca sugestię.
    _ = c.pencil()
    c.draft = "nie"
    _ = c.submit(now: 12_000)
    #expect(c.suggestions.isEmpty && c.note == "Okay, nothing sent.")
    // Po 2 min „yes” to zwykła wiadomość.
    var late = GlaukaConversation()
    _ = answered(GlaukaDemo.q10, ask: "Tell Invoices to add a test.", now: 10_000, into: &late)
    _ = late.pencil()
    late.draft = "yes"
    #expect(late.submit(now: 10_000 + GlaukaConfirm.windowMs + 1) == [.releaseText, .plan(message: "yes", aboutId: nil)])
    // Dwie sugestie confirm (pytanie 4): „yes” nie wie, którą — idzie do Glauki.
    var two = GlaukaConversation()
    _ = answered(GlaukaDemo.q4, ask: "What is Docs waiting for?", now: 10_000, into: &two)
    _ = two.pencil()
    two.draft = "yes"
    #expect(two.submit(now: 11_000) == [.releaseText, .plan(message: "yes", aboutId: nil)])
    #expect(GlaukaConfirm.expiredSentence == "That plan expired — ask again.")
  }

  // MARK: akcje

  @Test func akcjeKlikWykonujeAskPytaOpenNow() {
    var c = GlaukaConversation(conversationId: GlaukaDemo.cid)
    _ = answered(GlaukaDemo.q4, ask: "What is Docs waiting for?", into: &c)
    let fx = c.tapSuggestion("s1", now: 2_000)
    guard case let .runSuggestion(s)? = fx.last else { Issue.record("klik nie wykonał"); return }
    #expect(s.kind == .answer && s.option == 0 && fx.first == .stopSpeaking)
    #expect(c.tapSuggestion("s3").isEmpty, "jedna akcja naraz")
    _ = c.suggestionDone("s1", ok: true, sentence: "Answered Docs.", label: "Keep v1")
    #expect(c.suggestions.map(\.label) == ["Open Docs"], "odpowiedź zużywa obie opcje pytania")
    // ask = kolejne pytanie w tym samym wątku.
    var q = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, into: &q)
    #expect(q.tapSuggestion("s1", now: 3_000) == [.plan(message: "Tell me more about Docs.", aboutId: nil)])
    // open z `run:"now"` (wprost wydane „Open it”) wykonuje się od razu po odpowiedzi.
    var n = GlaukaConversation()
    let nfx = answered(GlaukaDemo.q5, ask: "Open it", into: &n)
    #expect(nfx.count == 2)
    guard case let .runSuggestion(o)? = nfx.last else { Issue.record("open nie ruszył"); return }
    #expect(o.kind == .open && o.agentId == "p:0:2" && n.busyProposal == "s1")
  }

  @Test func zdaniaWynikuWJezykuRozmowy() {
    #expect(GlaukaSentences.done(.send, name: "Invoices", ok: true, lang: "en") == "Sent to Invoices.")
    #expect(GlaukaSentences.done(.send, name: "Invoices", ok: false, lang: "en") == "Couldn't send — Invoices is busy. Open it?")
    #expect(GlaukaSentences.done(.stop, name: "Forms", ok: true, lang: "pl") == "Zatrzymałam Forms.")
    // rewizja 17.11: pierwsza osoba po polsku i opcja odpowiedzi w linii wyniku, spójnie ze stroną modułu
    #expect(GlaukaSentences.done(.open, name: "Docs", ok: true, lang: "pl") == "Otworzyłam Docs.")
    #expect(GlaukaSentences.done(.send, name: "Invoices", ok: true, lang: "pl") == "Wysłałam do Invoices.")
    #expect(GlaukaSentences.done(.answer, name: "Docs", ok: true, lang: "pl", option: "Keep v1") == "Odpowiedziałam Docs: Keep v1.")
    #expect(GlaukaSentences.done(.answer, name: "Docs", ok: true, lang: "en", option: "Keep v1") == "Answered Docs: Keep v1.")
    #expect(GlaukaSentences.done(.answer, name: "Docs", ok: false, lang: "en", refusal: "Docs is no longer waiting.")
            == "Docs is no longer waiting.")
  }

  // MARK: klik-stop garbu (§9 P0)

  @Test func drugiKlikGarbuKonczyNagranieNieAnuluje() {
    // talkVoice: rozmowa otwarta, nagranie z garbu.
    var c = GlaukaConversation()
    _ = c.tapOwl(now: 1_000)
    #expect(c.wave() == [.stopSpeaking, .startRecording])
    // Drugi klik w garb: monitor „klik poza” widzi okno widgetu i NIE zamyka rozmowy (było: close → cancel + nowy start).
    #expect(c.outsideClick(inWidget: true).isEmpty && c.phase == .recording)
    #expect(c.wave() == [.stopRecording] && c.phase == .transcribing, "stop i wysyłka")
    // Autopilot etap 1: klik gdzie indziej w trakcie nagrania NIE zamyka; zamyka Esc (anuluje nagranie).
    var d = GlaukaConversation()
    _ = d.tapOwl()
    _ = d.wave()
    #expect(d.outsideClick(inWidget: false).isEmpty && d.phase == .recording)
    #expect(d.close() == [.cancelRecording, .releaseText] && !d.isOpen, "F2-APP: Esc oddaje klawiaturę")
    // Bez nagrania klik gdzie indziej zamyka jak dotąd.
    var e = GlaukaConversation()
    _ = e.tapOwl()
    #expect(e.outsideClick(inWidget: false).isEmpty && !e.isOpen)
  }

  @Test func dymekNieGasnieWTrakcieMowyINasluchu() {
    var c = GlaukaConversation()
    _ = answered(GlaukaDemo.q1, now: 1_000, into: &c)
    let late = 1_000 + GlaukaBubbleLife.idleMs
    #expect(!GlaukaBubbleLife.shouldClose(c, speaking: true, lastHoverAt: 1_000, now: late))
    #expect(GlaukaBubbleLife.shouldClose(c, speaking: false, lastHoverAt: 1_000, now: late))
    #expect(!GlaukaBubbleLife.shouldClose(c, speaking: false, lastHoverAt: late - 1, now: late))
    _ = c.speechFinished(keepListening: true)
    _ = c.followOpened()
    #expect(!GlaukaBubbleLife.shouldClose(c, speaking: false, lastHoverAt: 1_000, now: late), "nasłuch")
    var cd = GlaukaConversation()
    _ = answered(GlaukaDemo.q10, now: 1_000, into: &cd)
    _ = cd.pencil()
    cd.draft = "yes"
    _ = cd.submit(now: 2_000)
    #expect(!GlaukaBubbleLife.shouldClose(cd, speaking: false, lastHoverAt: 0, now: late), "odliczanie")
  }

  // MARK: język mowy (stary demon)

  @Test func jezykZPytania() {
    #expect(SpeechLanguage.detect("Co zrobiliśmy dzisiaj?") == "pl")
    #expect(SpeechLanguage.detect("co czeka na mnie") == "pl")
    #expect(SpeechLanguage.detect("What did we do today?", fallback: "pl") == "en")
    #expect(SpeechLanguage.detect("Deck", fallback: "pl") == "pl", "remis = profil")
    #expect(SpeechLanguage.detect("", fallback: "de") == "en")
  }

  // MARK: głos odpowiedzi (§7.2, §10)

  @Test func glosOdpowiedziKluczWylacznikLimit() {
    #expect(ReplyVoice.resolved(nil, hasKey: true, cloudVoice: true) == .cloud)
    #expect(ReplyVoice.resolved(nil, hasKey: false, cloudVoice: true) == .mac)
    #expect(ReplyVoice.resolved(nil, hasKey: true, cloudVoice: false) == .mac)
    #expect(ReplyVoice.resolved(.off, hasKey: true, cloudVoice: true) == .off)
    #expect(ReplyVoiceRoute.decide(voice: .cloud, hasKey: false, chars: 80, used: 0) == ReplyVoiceRoute(engine: .mac, note: .noKey))
    #expect(ReplyVoiceRoute.decide(voice: .off, hasKey: true, chars: 80, used: 0) == ReplyVoiceRoute(engine: .off))
    #expect(ReplyVoiceRoute.decide(voice: .cloud, hasKey: true, chars: 80, used: 29_950) == ReplyVoiceRoute(engine: .mac, note: .dayCap))
    #expect(ReplyVoiceRoute.decide(voice: .cloud, hasKey: true, chars: 80, used: 29_920) == ReplyVoiceRoute(engine: .cloud))
    #expect(ReplyVoiceNote.noKey.text == "Using Mac voice — add an ElevenLabs key in Settings › Plugins › Voice")
    #expect(ElevenLabsBudget.dailyChars == 30_000)
  }

  @Test func dzienRoboczyLicznikaOdPiatej() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Warsaw")!
    let d133 = cal.date(from: DateComponents(year: 2030, month: 1, day: 16, hour: 1, minute: 33))!
    let d501 = cal.date(from: DateComponents(year: 2030, month: 1, day: 16, hour: 5, minute: 1))!
    #expect(ElevenLabsBudget.workDay(d133, calendar: cal) == "2030-01-15", "01:33 = poprzedni dzień roboczy")
    #expect(ElevenLabsBudget.workDay(d501, calendar: cal) == "2030-01-16")
    let b = ElevenLabsBudget(day: "2030-01-15", chars: 29_000)
    #expect(b.used(today: "2030-01-15") == 29_000 && b.used(today: "2030-01-16") == 0)
    #expect(b.adding(200, today: "2030-01-16") == ElevenLabsBudget(day: "2030-01-16", chars: 200))
  }

  /// Ścieżka mowy przez `RoutedSpeech` z atrapą chmury: brak klucza → Mac; klucz → chmura; błąd przed dźwiękiem →
  /// Mac; `.glauka` mówi mimo wyłączonego czytania odpowiedzi i w języku pytania.
  @Test func mowaGlaukiPrzezRoutedSpeech() {
    let apple = GlaukaFakeSynth()
    let cloud = GlaukaFakeCloud()
    let routed = RoutedSpeech(apple: apple, cloud: cloud)
    let speech = SpeechCoordinator(synth: routed, enabled: false, language: "pl")
    var key: String? = nil
    routed.cloudKey = { key }
    #expect(speech.say("Today Deck built the pitch.", source: .glauka, language: "en"))
    #expect(apple.spoken.last?.locale == "en-US" && cloud.spoken.isEmpty, "bez klucza: Mac, język pytania")
    #expect(!speech.say("Hello.", source: .reply), "readAloud wyłączone dotyczy starych odpowiedzi")
    key = "test-key-not-real"
    #expect(speech.say("Dziś Deck skończył.", source: .glauka, language: "pl"))
    #expect(cloud.spoken.last?.lang == "pl")
    cloud.finish(.failed(.network, started: false))
    #expect(apple.spoken.last?.text == "Dziś Deck skończył.", "błąd przed dźwiękiem = ten sam tekst głosem Maca")
    speech.recordingStarted()
    #expect(!speech.say("x.", source: .glauka), "R4: nie mówi w trakcie nagrania")
  }

  // MARK: most `say` modułu (§7.3)

  @Test func mostSayIFollowModulu() {
    let ok = BridgeMessage.parse(["say": ["rid": "s1abc", "text": String(repeating: "a", count: 300), "lang": "en"]])
    #expect(ok == .message(.say(.speak(rid: "s1abc", text: String(repeating: "a", count: 200), lang: "en"))))
    #expect(BridgeMessage.parse(["say": "stop"]) == .message(.say(.stop)))
    #expect(BridgeMessage.parse(["say": ["rid": "S1", "text": "x", "lang": "en"]]) == .invalid(.say, .badField))
    #expect(BridgeMessage.parse(["say": ["rid": "s1", "text": "x", "lang": "de"]]) == .invalid(.say, .badField))
    #expect(BridgeMessage.parse(["say": "start"]) == .invalid(.say, .unsupported))
    var ctx = BridgeContext(surface: .module, isMainFrame: true, fromBoardOrigin: true, msSinceModuleTouch: 60_000,
                            moduleKeyboard: false, trustedDaemon: true)
    let say = BridgeMessage.say(.speak(rid: "s1", text: "Hi.", lang: "en"))
    #expect(BridgeRules.admit(say, context: ctx) == .accept(say), "bez gestu")
    var win = ctx
    win.surface = .window
    #expect(BridgeRules.admit(say, context: win) == .refuse(say, .surface))
    // FOLLOW: `auto:true` bez dotyku tylko w oknie nasłuchu hosta.
    let start = VoiceStart(rid: "abcdefgh12", which: .ask, lang: .enUS, context: [], auto: true)
    #expect(BridgeRules.admit(.voice(.start(start)), context: ctx) == .refuse(.voice(.start(start)), .noGesture))
    ctx.autoListen = true
    #expect(BridgeRules.admit(.voice(.start(start)), context: ctx) == .accept(.voice(.start(start))))
    let plain = VoiceStart(rid: "abcdefgh12", which: .ask, lang: .enUS, context: [])
    #expect(BridgeRules.admit(.voice(.start(plain)), context: ctx) == .refuse(.voice(.start(plain)), .noGesture),
            "okno nasłuchu nie otwiera zwykłego startu")
    let parsed = BridgeMessage.parse(["voice": "start", "rid": "abcdefgh12", "which": "ask", "lang": "en-US", "context": [],
                                      "auto": true])
    #expect(parsed == .message(.voice(.start(start))))
    #expect(BridgeMessage.parse(["voice": "start", "rid": "abcdefgh12", "which": "ask", "lang": "en-US", "auto": 1])
            == .invalid(.voice, .badType))
    #expect(SayReply(rid: "s1", state: .done, engine: "cloud").script
            == #"window.__moSay && window.__moSay({"engine":"cloud","rid":"s1","state":"done"});"#)
  }

  @Test func autoStartWidgetuCichyKoniec() {
    var m = WidgetVoiceModel()
    let fx = m.startAuto(newRid: "abcdefgh12", lang: .enUS)
    #expect(fx.count == 2 && m.auto)
    guard case let .start(s)? = fx.last else { Issue.record("brak startu"); return }
    #expect(s.auto && fx.first == .silenceSpeech)
    _ = m.receive(VoiceHostEvent(rid: "abcdefgh12", which: .ask, event: .error(.nothingHeard)))
    #expect(m.state == .idle && m.notice == nil, "FOLLOW bez notki")
    #expect(m.startAuto(newRid: "x", lang: .enUS).isEmpty, "zły rid")
  }

  // MARK: ustawienia (§10)

  @Test func ustawieniaGlosuINasluchu() throws {
    var s = WidgetSettings()
    #expect(s.replyVoice == nil && !s.keepListening, "autopilot etap 1: nasłuch po odpowiedzi domyślnie wyłączony")
    s.keepListening = true
    s.replyVoice = .off
    s.keepListening = false
    s.eleven = ElevenLabsBudget(day: "2030-01-15", chars: 1234)
    let back = WidgetSettings.decode(s.encoded())
    #expect(back.replyVoice == .off && !back.keepListening && back.eleven == ElevenLabsBudget(day: "2030-01-15", chars: 1234))
    let text = String(decoding: s.encoded(), as: UTF8.self)
    #expect(!text.contains("sk_") && !text.lowercased().contains("key"), "bez klucza i treści")
    #expect(WidgetSettings.decode(Data(#"{"replyVoice":"loud","elevenChars":-3,"elevenDay":"2030-01-15"}"#.utf8)).replyVoice == nil)
    #expect(GlaukaJournalSetting.fromCapabilities(Data(#"{"commander":{"glauka":{"v":1,"journal":"off"}}}"#.utf8)) == false)
    #expect(GlaukaJournalSetting.fromCapabilities(Data(#"{"commander":{}}"#.utf8)) == nil, "stary demon")
    #expect(GlaukaJournalSetting.fromSettings(Data(#"{"settings":{"glauka":true},"glauka":{"journal":true}}"#.utf8)) == true)
    let body = try #require(try JSONSerialization.jsonObject(with: GlaukaJournalSetting.body(on: false)) as? [String: Any])
    #expect((body["glauka"] as? [String: Any])?["journal"] as? Bool == false)
    #expect(VoicePaneCopy.replyVoiceSub(.cloud, hasKey: true)
            == "Glauka's short spoken reply is sent to ElevenLabs to be read aloud. Nothing else is sent.")
  }
}

// MARK: - atrapy syntezatorów

private final class GlaukaFakeSynth: SpeechSynthesizing {
  var spoken: [(text: String, locale: String)] = []
  var voices: [SpeechVoice] { [] }
  func speak(_ text: String, voiceID: String?, locale: String) { spoken.append((text, locale)) }
  func stop() {}
}

private final class GlaukaFakeCloud: CloudSpeaking {
  var spoken: [(text: String, lang: String)] = []
  private var done: ((CloudSpeechEnd) -> Void)?
  func speak(_ text: String, language: String, key: String, done: @escaping (CloudSpeechEnd) -> Void) {
    spoken.append((text, language))
    self.done = done
  }
  func stop() {}
  func finish(_ e: CloudSpeechEnd) { done?(e) }
}
