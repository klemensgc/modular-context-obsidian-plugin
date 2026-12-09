// Rozmowa z Glauką w widżecie. Dwa scenariusze po drodze aplikacji:
// 1) prompt dla agenta w odpowiedzi rozmowy → ta sama karta szkicu co Look i „Draft this with Glauka”: w rozmowie nie ma
//    pigułki wysyłki ani zgody słowem, „do it” to zwykła wiadomość do Glauki (odświeża szkic), karta nie bierze klawiatury
//    i Enter jej nie wysyła, dopóki użytkownik jej nie kliknie; wysyła klik w Send;
// 2) „esc stop” w trakcie „Thinking…” zrywa prawdziwe połączenie HTTP z usługą (usługa przerywa wtedy model), prośba wraca
//    do pola bez zabierania klawiatury, a odpowiedź przerwanego pytania nie ma już swojego numeru.
// Dane wyłącznie demo (Invoices, Docs).
import Foundation
import Testing
@testable import MOCore

private final class OnePoster: DaemonPoster, @unchecked Sendable {
  let reply: LocalHTTPResult
  init(_ reply: LocalHTTPResult) { self.reply = reply }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    completion(reply)
  }
}

private final class Box<T>: @unchecked Sendable { var v: T?; init() {} }

/// Odpowiedź usługi: prompt jako `glauka.draft`, sugestia `send` zdjęta przez usługę — a tu, dla
/// pewności klienta, mimo to przysłana (starsza usługa albo błąd): klient i tak nie może jej pokazać obok karty.
private let withDraft = LocalHTTPResult.response(status: 200, body: Data(#"""
{"ok":true,"plan":{"id":"pl_7","source":"model","reply":"Here is a prompt for Invoices.","expiresAt":0,
 "deliveries":[{"agentId":"p:0:3","agentName":"Invoices","prompt":"Fix the VAT rounding in src/totals.ts, then run npm test."}],
 "glauka":{"v":1,"conversationId":"c_0123456789ab","intent":"command","lang":"en","say":"Here is a prompt for Invoices.","points":[],
  "suggestions":[{"id":"s1","kind":"send","agentId":"p:0:3","agentName":"Invoices","label":"Send to Invoices","planId":"pl_7","run":"confirm"},
                 {"id":"s2","kind":"open","agentId":"p:0:3","agentName":"Invoices","label":"Open Invoices","run":"tap"}],
  "refs":[],"journal":"ok",
  "draft":{"id":"d_00000000000a","rev":1,"lang":"en","origin":"talk","look":null,"say":"Here is a prompt for Invoices.",
   "prompt":"Fix the VAT rounding in src/totals.ts, then run npm test.",
   "to":{"agentId":"p:0:3","name":"Invoices","reason":"named","reasonText":"You named it."},
   "rows":[{"agentId":"p:0:3","name":"Invoices","group":"done","reach":"ok","reachText":"Invoices is ready."}],
   "flags":[],"expiresAt":0,"fromReply":true}}}}
"""#.utf8))

/// Serwer HTTP w procesie testu, który przyjmuje jedno żądanie i nigdy nie odpowiada; zapisuje, czy klient zerwał połączenie.
private final class SilentServer: @unchecked Sendable {
  let port: Int
  private let fd: Int32
  private let lock = NSLock()
  private var _requests = 0
  private var _clientClosed = false
  private var stopped = false

  init() throws {
    let s = socket(AF_INET, SOCK_STREAM, 0)
    guard s >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = 0
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &addr) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(s, $0, len) == 0 && listen(s, 4) == 0 && getsockname(s, $0, &len) == 0
      }
    }
    guard ok else { close(s); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    fd = s
    port = Int(UInt16(bigEndian: addr.sin_port))
    Thread { [self] in loop() }.start()
  }

  var requests: Int { lock.lock(); defer { lock.unlock() }; return _requests }
  var clientClosed: Bool { lock.lock(); defer { lock.unlock() }; return _clientClosed }
  func stop() { lock.lock(); stopped = true; lock.unlock() }
  private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

  private func loop() {
    var conn: Int32 = -1
    var buf = [UInt8](repeating: 0, count: 4096)
    while !isStopped {
      if conn < 0 {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        if poll(&p, 1, 20) > 0 {
          conn = accept(fd, nil, nil)
          if conn >= 0 { lock.lock(); _requests += 1; lock.unlock() }
        }
        continue
      }
      var p = pollfd(fd: conn, events: Int16(POLLIN), revents: 0)
      guard poll(&p, 1, 20) > 0 else { continue }
      // Treść żądania czytamy i odrzucamy; 0 bajtów = klient zamknął połączenie.
      if read(conn, &buf, buf.count) <= 0 {
        lock.lock(); _clientClosed = true; lock.unlock()
        close(conn)
        conn = -1
      }
    }
    if conn >= 0 { close(conn) }
    close(fd)
  }
}

/// Zapisuje żądania klienta tras szkicu (ścieżka i ciało), odpowiada `{ok:true}`.
private final class RecordingPoster: DaemonPoster, @unchecked Sendable {
  private let lock = NSLock()
  private var _calls: [(path: String, body: [String: Any])] = []
  var calls: [(path: String, body: [String: Any])] { lock.lock(); defer { lock.unlock() }; return _calls }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let o = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
    lock.lock(); _calls.append((path, o)); lock.unlock()
    completion(.response(status: 200, body: Data(#"{"ok":true}"#.utf8)))
  }
}

/// Odpowiedź planu przez prawdziwy dekoder klienta (`SuperagentClient.plan`) z pola `glauka` w kształcie usługi.
private func planReply(_ glauka: String) -> GlaukaPlanReply? {
  let body = #"{"ok":true,"plan":{"id":"pl_8","source":"model","reply":"","expiresAt":0,"deliveries":[],"glauka":"# + glauka + "}}"
  let box = Box<Result<GlaukaPlanReply, CommanderFailure>>()
  SuperagentClient(poster: OnePoster(.response(status: 200, body: Data(body.utf8))))
    .plan("x", aboutId: nil, conversationId: "c_0123456789ab", surface: "widget") { box.v = $0 }
  if case let .success(r)? = box.v { return r }
  return nil
}

private func draftJSON(id: String, rev: Int, to: String, agentId: String) -> String {
  #"{"id":""# + id + #"","rev":"# + String(rev) + #","lang":"en","origin":"talk","look":null,"say":"Here is a draft.","prompt":"Print the date, rev "#
    + String(rev) + #"","to":{"agentId":""# + agentId + #"","name":""# + to + #"","reason":"named","reasonText":"You named it."},"rows":[{"agentId":""#
    + agentId + #"","name":""# + to + #"","group":"done","reach":"ok","reachText":"Ready."}],"flags":[],"expiresAt":0,"fromReply":true}"#
}

/// Czeka (z limitem bezpieczeństwa) aż warunek będzie prawdziwy.
private func eventually(_ seconds: Double = 5, _ cond: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.01) }
  return cond()
}

@Suite struct GlaukaRozmowaSzkicTests {
  @Test func promptZRozmowyToKartaSzkicuWysylaTylkoGestNaKarcie() throws {
    // Odpowiedź przez prawdziwy dekoder klienta planu.
    let client = SuperagentClient(poster: OnePoster(withDraft))
    let box = Box<Result<GlaukaPlanReply, CommanderFailure>>()
    client.plan("Write a prompt for Invoices to fix the VAT rounding", aboutId: nil, conversationId: "c_0123456789ab",
                surface: "widget") { box.v = $0 }
    guard case let .success(reply)? = box.v else { Issue.record("brak odpowiedzi"); return }
    let draft = try #require(reply.glauka?.draft)
    #expect(draft.to?.name == "Invoices" && draft.origin == "talk" && draft.fromReply)

    // Rozmowa: pytanie z pola, odpowiedź z szkicem.
    var c = GlaukaConversation(conversationId: "c_0123456789ab")
    _ = c.tapOwl(now: 1_000)
    _ = c.pencil()
    c.draft = "Write a prompt for Invoices to fix the VAT rounding"
    _ = c.submit(now: 2_000)
    _ = c.planned(reply, name: { _ in nil }, now: 3_000)
    #expect(c.suggestions.map(\.kind) == [.open], "w rozmowie nie ma drugiej drogi wysyłki")
    #expect(c.outgoingShown.isEmpty)
    #expect(c.shown?.draftFor == "Invoices")

    // „do it” w rozmowie: zwykła wiadomość do Glauki (odświeża szkic), bez odliczania i bez wysyłki.
    _ = c.pencil()
    c.draft = "do it"
    #expect(c.submit(now: 4_000) == [.releaseText, .plan(message: "do it", aboutId: nil)])
    #expect(c.countdown == nil)
    #expect(c.history.count == 1 && c.history[0].draftFor == "Invoices", "wcześniejsza wymiana zostaje nad pytaniem")

    // Karta pod wcięciem: szkic z odpowiedzi rozmowy przychodzi cichy — klawiatury nie bierze, Enter jej nie wysyła.
    // Klawisz idzie drogą pętli: okno karty → `routes` → `owns` → `key` (te same funkcje woła `loopKey`).
    var card = GlaukaDraftCard()
    card.received(draft, now: 3_000)
    #expect(card.isOpen && card.quiet)
    #expect(!GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: card.isOpen, quiet: card.quiet))
    let enter = GlaukaCardKey(keyCode: 36), pad = GlaukaCardKey(keyCode: 76)
    #expect(GlaukaLoopKeyPolicy.routes(keyCode: 36, modifiers: false, source: .card, loopShown: false, lookActive: false))
    #expect(GlaukaDraftCard.owns(enter) && GlaukaDraftCard.owns(pad))
    #expect(card.key(enter, now: 10_000).isEmpty, "Enter wpisany gdzie indziej nie wysyła")
    #expect(card.key(pad, now: 10_000).isEmpty, "Enter z klawiatury numerycznej też nie")
    #expect(!GlaukaDraftCard.owns(GlaukaCardKey(keyCode: 36, editEmpty: false)), "z uwagą w polu Enter zamawia poprawkę")
    // Klik w Send: świadomy gest, wysyła tę wersję.
    var clicked = card
    #expect(clicked.send(now: 10_000) == [sendFx("d_00000000000a", rev: 1, clicked)])
    // Klik w kartę budzi ją: od tej chwili Enter na karcie wysyła jak na każdej innej.
    card.wake()
    #expect(GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: card.isOpen, quiet: card.quiet))
    #expect(card.key(GlaukaCardKey(keyCode: 36, isRepeat: true), now: 10_000).isEmpty, "powtórzenie klawisza nie jest gestem")
    // Nowa wersja z rozmowy („do it, and…”) na klikniętej karcie: Enter nie wysyła zmiany, której nikt nie widział
    // (klawiatura przy tym zostaje, zob. `nowaWersjaZRozmowyNieZabieraKlawiaturyPiszacemu`).
    var v2 = draft
    v2.rev = 2
    v2.prompt += " Add a test for a zero VAT rate."
    var again = card
    again.received(v2, now: 11_000)
    #expect(!again.enterArmed && again.key(enter, now: 20_000).isEmpty)
    // Poprawka zamówiona na samej karcie wraca bez wyciszenia (karta już kliknięta).
    var edited = card
    #expect(edited.revise("add a zero rate test", now: 10_000) == [.revise(draftId: "d_00000000000a", message: "add a zero rate test")])
    edited.received(v2, now: 11_000)
    #expect(!edited.quiet)
    #expect(card.key(enter, now: 10_000) == [sendFx("d_00000000000a", rev: 1, card)])
    // Szkic spoza rozmowy (Look, „tell Docs to…”) bierze klawiaturę od razu, jak dotąd.
    var notReply = draft
    notReply.fromReply = false
    var look = GlaukaDraftCard()
    look.received(notReply, now: 3_000)
    #expect(!look.quiet && GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: look.isOpen, quiet: look.quiet))
  }

  @Test func nowaWersjaZRozmowyNieZabieraKlawiaturyPiszacemu() throws {
    let client = SuperagentClient(poster: OnePoster(withDraft))
    let box = Box<Result<GlaukaPlanReply, CommanderFailure>>()
    client.plan("Write a prompt for Invoices to fix the VAT rounding", aboutId: nil, conversationId: "c_0123456789ab",
                surface: "widget") { box.v = $0 }
    guard case let .success(reply)? = box.v else { Issue.record("brak odpowiedzi"); return }
    let draft = try #require(reply.glauka?.draft)

    // Karta z rozmowy kliknięta, człowiek pisze w polu poprawki.
    var card = GlaukaDraftCard()
    card.received(draft, now: 3_000)
    card.wake()
    let note = "also cover a zero VAT rate"
    #expect(GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: card.isOpen, quiet: card.quiet))

    // W trakcie pisania przychodzi nowa wersja z tej samej rozmowy.
    var v2 = draft
    v2.rev = 2
    v2.prompt += " Report the exit code."
    #expect(card.received(v2, now: 11_000).isEmpty)
    #expect(card.isOpen && card.draft?.rev == 2)
    #expect(GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: card.isOpen, quiet: card.quiet),
            "klawiatura zostaje przy karcie: dalsze znaki i Enter nie trafiają do terminala")
    #expect(!card.enterArmed)

    // Enter z notatką w polu: klawisz idzie z okna karty do pola (karta go nie bierze), pole zamawia poprawkę z całą
    // notatką na nowej wersji; nic nie wychodzi do agenta.
    let enterWithNote = GlaukaCardKey(keyCode: 36, editEmpty: GlaukaCardKey.noteEmpty(note))
    #expect(GlaukaLoopKeyPolicy.routes(keyCode: 36, modifiers: false, source: .card, loopShown: false, lookActive: false))
    #expect(!GlaukaDraftCard.owns(enterWithNote) && card.key(enterWithNote, now: 20_000).isEmpty)
    var fromField = card
    #expect(fromField.revise(note, now: 20_000) == [.revise(draftId: "d_00000000000a", message: note)])

    // Pole puste: Enter (główny i z klawiatury numerycznej) nie wysyła v2, dopóki człowiek znów nie kliknie karty.
    let enter = GlaukaCardKey(keyCode: 36), pad = GlaukaCardKey(keyCode: 76)
    #expect(card.key(enter, now: 20_000).isEmpty)
    #expect(card.key(pad, now: 20_000).isEmpty)
    // Notatka skasowana do samych spacji: Enter dalej należy do karty (jej bezpieczniki), nie do pola.
    let enterSpaces = GlaukaCardKey(keyCode: 36, editEmpty: GlaukaCardKey.noteEmpty("  \n"))
    #expect(GlaukaDraftCard.owns(enterSpaces) && card.key(enterSpaces, now: 20_000).isEmpty)
    // Ta sama decyzja na drodze klawisza (`cardRoute`): przycięcie tylko dla Entera; ⌘C i ⌘Z przy samych spacjach należą do pola.
    #expect(GlaukaCardKey.editEmpty(keyCode: 36, edit: "  \n") && GlaukaCardKey.editEmpty(keyCode: 76, edit: " "))
    #expect(!GlaukaCardKey.editEmpty(keyCode: 8, edit: " ") && !GlaukaCardKey.editEmpty(keyCode: 6, edit: " "))
    #expect(!GlaukaLoopKeyPolicy.wakes(.keyDown, inCard: true), "klawisz w oknie karty jej nie uzbraja")
    var clicked = card
    #expect(clicked.send(now: 20_000) == [sendFx("d_00000000000a", rev: 2, clicked)], "klik w Send działa od razu")
    // Ponowne kliknięcie karty uzbraja Enter (powtórzenie klawisza dalej nie jest gestem).
    #expect(GlaukaLoopKeyPolicy.wakes(.leftMouseDown, inCard: true))
    card.wake()
    #expect(card.key(GlaukaCardKey(keyCode: 36, isRepeat: true), now: 20_000).isEmpty)
    #expect(card.key(enter, now: 20_000) == [sendFx("d_00000000000a", rev: 2, card)])
  }

  @Test func kartaBudziTylkoLewyKlikWJejOknie() {
    for event in GlaukaLoopKeyPolicy.WakeEvent.allCases {
      for inCard in [true, false] {
        let expected = event == .leftMouseDown && inCard
        #expect(GlaukaLoopKeyPolicy.wakes(event, inCard: inCard) == expected, "\(event) inCard=\(inCard)")
      }
    }
  }

  @Test func escStopZrywaPolaczenieIPrzerwanaOdpowiedzNieWraca() throws {
    let server = try SilentServer()
    defer { server.stop() }
    let client = SuperagentClient(poster: LocalDaemonPoster(port: server.port, http: LocalHTTP()))
    var c = GlaukaConversation(conversationId: "c_0123456789ab")
    _ = c.tapOwl(now: 1_000)
    _ = c.pencil()
    c.draft = "Write a prompt for Docs to print the date"
    let fx = c.submit(now: 2_000)
    guard case let .plan(message, aboutId)? = fx.last else { Issue.record("brak pytania"); return }
    let ticket = c.ticket
    let done = Box<Result<GlaukaPlanReply, CommanderFailure>>()
    let handle = client.plan(message, aboutId: aboutId, conversationId: c.conversationId, surface: "widget") { done.v = $0 }
    #expect(eventually { server.requests == 1 }, "pytanie doszło do usługi")
    #expect(!server.clientClosed)

    // `esc` (klawisz albo klik w pozycję linii klawiszy) w czasie czekania = stop, nie zamknięcie rozmowy.
    let state = GlaukaSurface.state(phase: c.phase, hasExchanges: false, advisor: false)
    #expect(GlaukaSurface.keys(state).left.map(\.key) == ["esc"])
    #expect(GlaukaSurface.route("esc", state: state) == .stop)
    #expect(GlaukaSurface.route("esc", state: .conversation) == .close)
    // `esc stop`: pytanie przerwane, prośba w polu, pole nie bierze klawiatury.
    let stopFx = c.stop()
    #expect(stopFx == [.cancelPlan])
    #expect(c.phase == .typing && c.draft == "Write a prompt for Docs to print the date")
    #expect(c.note == "Stopped. Nothing was sent.")
    #expect(!stopFx.contains(.focusText))
    handle.cancel()
    #expect(eventually { server.clientClosed }, "połączenie z usługą zerwane (usługa przerywa model)")
    #expect(eventually { done.v != nil })
    // Odpowiedź przerwanego pytania ma inny numer niż bieżący: aplikacja ją pomija, także po nowym pytaniu.
    #expect(c.ticket != ticket)
    _ = c.submit(now: 5_000)
    #expect(c.phase == .thinking && c.ticket != ticket)
    // Esc w czasie myślenia też przerywa (zamyka rozmowę).
    #expect(c.close() == [.stopSpeaking, .cancelPlan] && !c.isOpen)
  }

  @Test func pominietaOdpowiedzZamykaSzkicZJejId() throws {
    // Pytanie z pola, potem „esc stop”: numer pytania się zmienia, a odpowiedź (ze szkicem, który usługa zdążyła
    // przyjąć) wraca już po przerwaniu.
    var c = GlaukaConversation(conversationId: "c_0123456789ab")
    _ = c.tapOwl(now: 1_000)
    _ = c.pencil()
    c.draft = "Write a prompt for Invoices to fix the VAT rounding"
    _ = c.submit(now: 2_000)
    let ticket = c.ticket
    #expect(c.stop() == [.cancelPlan])
    #expect(c.ticket != ticket, "odpowiedź tego pytania będzie pominięta")
    let client = SuperagentClient(poster: OnePoster(withDraft))
    let box = Box<Result<GlaukaPlanReply, CommanderFailure>>()
    client.plan("Write a prompt for Invoices to fix the VAT rounding", aboutId: nil, conversationId: c.conversationId,
                surface: "widget") { box.v = $0 }
    guard case let .success(reply)? = box.v else { Issue.record("brak odpowiedzi"); return }

    // Karta pusta: szkic pominiętej odpowiedzi idzie do zamknięcia po swoim id, prawdziwym klientem tras szkicu.
    let card = GlaukaDraftCard()
    let fx = card.skipped(reply)
    #expect(fx == [.close(draftId: "d_00000000000a", why: "discard")])
    let poster = RecordingPoster()
    let drafts = GlaukaDraftClient(poster: poster)
    for case let .close(id, why) in fx { drafts.close(draftId: id, why: why) }
    #expect(poster.calls.count == 1)
    #expect(poster.calls.first?.path == "/api/glauka/draft/close")
    #expect(poster.calls.first?.body["draftId"] as? String == "d_00000000000a")
    #expect(poster.calls.first?.body["why"] as? String == "discard")

    // Karta pokazuje inny szkic (np. z Look): zamykany jest szkic odpowiedzi, nie szkic karty.
    var other = GlaukaDraftCard()
    var look = try #require(reply.glauka?.draft)
    look.id = "d_00000000000b"
    look.fromReply = false
    other.received(look, now: 1_000)
    #expect(other.skipped(reply) == [.close(draftId: "d_00000000000a", why: "discard")])

    // Karta pokazuje ten sam szkic: nie jest zamykana. Nowsza wersja, której nikt nie zobaczył, jest cofana.
    var same = GlaukaDraftCard()
    var v1 = try #require(reply.glauka?.draft)
    same.received(v1, now: 1_000)
    #expect(same.skipped(reply).isEmpty)
    v1.rev = 0
    var older = GlaukaDraftCard()
    older.received(v1, now: 1_000)
    #expect(older.skipped(reply) == [.undo(draftId: "d_00000000000a")])
    // Odpowiedź bez szkicu: nic do zamknięcia.
    let plain = try #require(planReply(#"{"v":1,"conversationId":"c_0123456789ab","say":"Docs finished.","points":[],"suggestions":[],"refs":[]}"#))
    #expect(card.skipped(plain).isEmpty)
  }

  @Test func dopisekPodWcieciemTylkoPrzyBiezacejKarcie() throws {
    let r1 = try #require(planReply(#"{"v":1,"conversationId":"c_0123456789ab","say":"Here is a draft for Docs.","points":[],"suggestions":[],"refs":[],"draft":"#
      + draftJSON(id: "d_00000000000a", rev: 1, to: "Docs", agentId: "p:0:2") + "}"))
    let r2 = try #require(planReply(#"{"v":1,"conversationId":"c_0123456789ab","say":"Updated the draft for Docs.","points":[],"suggestions":[],"refs":[],"draft":"#
      + draftJSON(id: "d_00000000000a", rev: 2, to: "Docs", agentId: "p:0:2") + "}"))
    // Pod wcięciem czeka szkic dla Docs: prompt dla Invoices zostaje w rozmowie jako tekst, bez wysyłki.
    let r3 = try #require(planReply(#"{"v":1,"conversationId":"c_0123456789ab","say":"A draft for Docs is already under the notch.","points":[],"#
      + #""suggestions":[{"id":"s1","kind":"send","agentId":"p:0:3","agentName":"Invoices","label":"Send to Invoices","planId":"pl_8","run":"confirm"}],"#
      + #""refs":[],"heldPrompt":{"agentId":"p:0:3","agentName":"Invoices","prompt":"Fix the VAT rounding.","behind":"Docs"}}"#))
    var c = GlaukaConversation(conversationId: "c_0123456789ab")
    _ = c.tapOwl(now: 1_000)
    var t: Double = 2_000
    for (ask, r) in [("Write a prompt for Docs", r1), ("do it in UTC", r2), ("Write a prompt for Invoices", r3)] {
      _ = c.pencil(); c.draft = ask; _ = c.submit(now: t); _ = c.planned(r, name: { _ in nil }, now: t + 500); t += 1_000
    }
    #expect(c.exchanges.map(\.draftId) == ["d_00000000000a", "d_00000000000a", nil])
    let held = try #require(c.exchanges[2].held)
    #expect(held.prompt == "Fix the VAT rounding." && held.name == "Invoices" && held.behind == "Docs")
    #expect(c.suggestions.isEmpty && c.outgoingShown.isEmpty, "przy prompcie bez karty nie ma wysyłki")

    // Karta pokazuje v2 szkicu dla Docs: dopisek tylko przy ostatniej wymianie, która go odświeżyła.
    var card = GlaukaDraftCard()
    card.snapshot(GlaukaReachSnapshot(rows: ["p:0:2": .init(group: "done", canPrompt: true)]))
    card.received(try #require(r2.glauka?.draft), now: t)
    let notch = { (card: GlaukaDraftCard) in c.exchanges.indices.map { c.underNotch(at: $0, cardDraftId: card.notchDraftId) } }
    #expect(notch(card) == [false, true, false])
    // Odłożona (esc) dalej stoi pod wcięciem.
    var parked = card
    _ = parked.escape(now: t)
    #expect(notch(parked) == [false, true, false])
    // Wysłana, skopiowana, zamknięta: żadna wymiana nie mówi „under the notch”.
    var sent = card
    sent.wake()
    #expect(sent.send(now: t + 1_000) == [sendFx("d_00000000000a", rev: 2, sent)])
    _ = sent.sendResult(sent: true, text: "Sent to Docs.", now: t + 1_100)
    #expect(notch(sent) == [false, false, false])
    var copied = card
    _ = copied.copy(now: t)
    #expect(notch(copied) == [false, false, false])
    var discarded = card
    _ = discarded.discard(now: t)
    #expect(notch(discarded) == [false, false, false])
    // Szkic pod wcięciem, którego karta nie pokazywała (odmowa przy prompcie dla Invoices): karta pokazuje go jako
    // odłożony, cichy — po „Open” nie bierze klawiatury, a Enter nie wysyła, dopóki człowiek jej nie kliknie.
    var found = GlaukaDraftCard()
    found.snapshot(GlaukaReachSnapshot(rows: ["p:0:2": .init(group: "done", canPrompt: true)]))
    #expect(found.parkFound(try #require(r2.glauka?.draft), now: t))
    #expect(found.phase == .parked && found.parkedLine(now: t) != nil)
    #expect(notch(found) == [false, true, false])
    found.reopen(now: t + 1_000)
    #expect(!GlaukaLoopKeyPolicy.wantsKey(lookActive: false, cardOpen: found.isOpen, quiet: found.quiet))
    #expect(found.key(GlaukaCardKey(keyCode: 36), now: t + 5_000).isEmpty, "Enter nie wysyła szkicu, którego nikt nie widział")
    var newer = try #require(r1.glauka?.draft)
    newer.id = "d_00000000000c"
    #expect(!found.parkFound(newer, now: t) && found.draft?.id == "d_00000000000a", "otwarta karta zostaje nietknięta")
    // Karta z innym szkicem (Look): też nie.
    var look = try #require(r1.glauka?.draft)
    look.id = "d_00000000000b"
    var lookCard = GlaukaDraftCard()
    lookCard.received(look, now: t)
    #expect(notch(lookCard) == [false, false, false])
  }
}
