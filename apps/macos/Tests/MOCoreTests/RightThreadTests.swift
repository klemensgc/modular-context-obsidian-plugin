// Wątek rozmowy w People na atrapach: jeden odczyt `GET thread/{peerId}` na cały wątek (bez odczytu każdej wymiany),
// dymki obu stron i separatory dni, stany pod moją wiadomością wyłącznie z tego, co przyszło przez sieć (bez „pisze”),
// znaczek „written with their agent” tylko przy `viaAgent`, otwarta wiadomość od osoby z „Reply”, kropka przy sowie
// gaśnie po otwarciu wątku, „Give to my agent” wpisuje tekst wyłącznie do klikniętej sesji. Kontrakt kształtu z wzorca
// usługi (`testing/contract/thread.json`). Bez sieci, bez usługi, bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let sam = "peer_0000000000000002"
private let t0: Double = 1_799_971_200_000 // 2027-01-15 00:00 UTC
private let utc = TimeZone(identifier: "UTC")!
private let hour: Double = 3_600_000

private func peer(_ id: String, _ name: String) -> [String: Any] {
  ["peerId": id, "login": "\(name.lowercased())@example.test", "displayName": name,
   "address": "https://\(name.lowercased()).example.ts.net:8443", "state": "active", "keyId": String(repeating: "B", count: 43),
   "words": "maple · river · 47", "candidateKeyId": NSNull(), "candidateWords": NSNull(), "role": "person", "sameLogin": false]
}

private func row(_ id: String, _ state: String, to: String = nora, created: Double = t0) -> [String: Any] {
  ["id": id, "to": ["peerId": to, "displayName": "Nora"], "kind": "ask-person", "state": state,
   "ladder": [["label": "Sent", "at": created]], "side": NSNull(), "stop": NSNull(), "createdAt": created,
   "endedAt": NSNull(), "quoteHead": "q"]
}

private func item(_ id: String, _ dir: String, _ state: String, quote: String = "What is Sam working on?", at: Double = t0 + 9 * hour,
                  answer: [String: Any]? = nil, decline: String? = nil, remaining: Double? = nil, kind: String = "ask-person") -> [String: Any] {
  ["id": id, "dir": dir, "kind": kind, "quote": quote, "at": at, "state": state,
   "ladder": dir == "out" ? [["label": "Sent", "at": at]] as Any : NSNull() as Any,
   "declineText": decline.map { $0 as Any } ?? NSNull(), "remainingMs": remaining.map { $0 as Any } ?? NSNull(),
   "answer": answer.map { $0 as Any } ?? NSNull()]
}

private func answer(_ text: String, at: Double, via: Bool) -> [String: Any] {
  ["text": text, "truncated": false, "masked": 0, "at": at, "viaAgent": via]
}

private func thread(_ items: [[String: Any]], peer: String = nora, more: Bool = false) -> [String: Any] {
  ["ok": true, "peerId": peer, "displayName": "Nora", "items": items, "more": more]
}

private func decode(_ o: [String: Any]) -> MPThread { try! MultiplayerDecode.thread(try! JSONSerialization.data(withJSONObject: o)) }

/// Sterownik People na atrapie usługi z zegarem testu.
private final class ThreadHarness {
  let t = FakeMPBodyTransport()
  var clock: Double = t0 + 10 * hour
  lazy var d = RightPeopleDriver(client: MultiplayerClient(transport: t), isOn: { true }, clock: { [unowned self] in clock })

  init(outbox: [[String: Any]] = [], items: [[String: Any]] = []) {
    t.ok("GET peers", ["ok": true, "peers": [peer(nora, "Nora"), peer(sam, "Sam")]])
    t.ok("GET outbox", ["ok": true, "outbox": outbox])
    t.ok("GET thread/\(nora)", thread(items))
  }

  func at(_ ms: Double) { clock = t0 + 10 * hour + ms; d.tick() }
  var view: RightThreadView? { d.model.threadView(now: clock, zone: utc) }
  var metas: [String] {
    (view?.rows ?? []).compactMap { if case let .meta(_, t, _) = $0.kind { return t } else { return nil } }
  }
}

@Suite struct RightThreadTests {
  // MARK: kontrakt

  /// Wzorzec usługi dekoduje się (także z polami `nullable` jako null), a brak pola, które wątek czyta, nie przechodzi.
  @Test func wzorzecWatkuZUslugi() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let d = try Data(contentsOf: repo.appendingPathComponent("core/packages/daemon/src/multiplayer/testing/contract/thread.json"))
    let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    let sample = try #require(o["sample"] as? [String: Any])
    let t = try MultiplayerDecode.thread(try JSONSerialization.data(withJSONObject: sample))
    #expect(t.peerId == sample["peerId"] as? String && t.items.count == 1 && t.items[0].answer?.viaAgent == true)
    var nulls = sample
    var it = (sample["items"] as! [[String: Any]])[0]
    for k in ["ladder", "declineText", "remainingMs", "answer"] { it[k] = NSNull() }
    nulls["items"] = [it]
    nulls["displayName"] = NSNull()
    #expect((try? MultiplayerDecode.thread(try JSONSerialization.data(withJSONObject: nulls))) != nil)
    for k in ["id", "dir", "quote", "at", "state"] {
      var bad = sample
      var x = it
      x[k] = nil
      bad["items"] = [x]
      #expect((try? MultiplayerDecode.thread(try JSONSerialization.data(withJSONObject: bad))) == nil, "items[] bez \(k)")
    }
  }

  // MARK: odczyt

  /// Klik w osobę: jeden odczyt wątku, bez odczytu każdej wymiany osobno (bez N+1), potem w rytmie People (10 s przy
  /// otwartej powierzchni); po powrocie do People wątek nie jest czytany.
  @Test func watekJednymOdczytem() {
    let items = (1...12).map { i in
      item("mpo_\(i)", i % 2 == 0 ? "out" : "in", "answered", at: t0 + Double(i) * 60_000,
           answer: answer("Answer \(i)", at: t0 + Double(i) * 60_000 + 1, via: false))
    }
    let h = ThreadHarness(items: items)
    h.d.show()
    h.at(0)
    h.d.openThread(nora)
    #expect(h.t.gets("thread/\(nora)") == 1)
    #expect(!h.t.calls.contains { $0.path.hasPrefix("outbox/") || $0.path.hasPrefix("inbox/") }, "żadnego odczytu pojedynczej wymiany")
    #expect(h.view?.rows?.filter { if case .bubble = $0.kind { return true } else { return false } }.count == 24)
    h.at(5_000)
    #expect(h.t.gets("thread/\(nora)") == 1)
    h.at(10_000)
    #expect(h.t.gets("thread/\(nora)") == 2, "w rytmie otwartej powierzchni")
    h.d.closeThread()
    h.at(30_000)
    #expect(h.t.gets("thread/\(nora)") == 2 && h.d.model.threadView(now: t0, zone: utc) == nil)
  }

  /// Otwarcie wątku gasi kropkę przy sowie (odpowiedź tej osoby liczy się jako otwarta), także dla odpowiedzi, która
  /// przyjdzie przy otwartym wątku; odpowiedź innej osoby zostaje z kropką.
  @Test func otwarcieWatkuGasiKropke() {
    let h = ThreadHarness(outbox: [])
    h.d.show()
    h.at(0)
    h.t.ok("GET outbox", ["ok": true, "outbox": [row("mpo_1", "answered"), row("mpo_2", "answered", to: sam)]])
    h.at(10_000)
    #expect(h.d.model.unread)
    h.d.openThread(nora)
    #expect(h.d.model.unread, "odpowiedź Sama dalej nieotwarta")
    h.d.closeThread()
    h.d.openThread(sam)
    #expect(!h.d.model.unread)
    h.t.ok("GET outbox", ["ok": true, "outbox": [row("mpo_1", "answered"), row("mpo_2", "answered", to: sam), row("mpo_3", "answered", to: sam)]])
    h.at(20_000)
    #expect(!h.d.model.unread, "odpowiedź przy otwartym wątku jest widziana")
  }

  // MARK: rozkład

  /// Dymki: moje po prawej, ich po lewej, od najstarszych; separatory dni („Yesterday”, „Today”, data); godzina pod
  /// odpowiedzią i znaczek tylko przy `viaAgent`.
  @Test func dymkiISeparatory() {
    let t = decode(thread([
      item("mpo_1", "out", "answered", quote: "Lunch?", at: t0 - 3 * 86_400_000, answer: answer("Yes.", at: t0 - 3 * 86_400_000 + 1, via: false)),
      item("mpi_2", "in", "answered", quote: "Deploy done?", at: t0 - 2 * hour, answer: answer("Done.", at: t0 - hour, via: false)),
      item("mpo_3", "out", "answered", quote: "What is Sam working on?", at: t0 + 9 * hour,
           answer: answer("The billing export.", at: t0 + 10 * hour + 41 * 60_000, via: true)),
    ]))
    let rows = RightThread.rows(t, now: t0 + 11 * hour, readAt: t0 + 11 * hour, zone: utc)
    let kinds = rows.map(\.kind)
    #expect(kinds.first == .day("12 Jan"))
    #expect(kinds.contains(.day("Yesterday")) && kinds.contains(.day("Today")))
    #expect(kinds.contains(.bubble(mine: true, text: "Lunch?")) && kinds.contains(.bubble(mine: false, text: "Yes.")))
    #expect(kinds.contains(.bubble(mine: false, text: "Deploy done?")) && kinds.contains(.bubble(mine: true, text: "Done.")))
    #expect(kinds.contains(.meta(mine: false, text: "10:41 · written with their agent", tone: .dim)))
    let metas = kinds.compactMap { if case let .meta(_, x, _) = $0 { return x } else { return nil } }
    #expect(metas.filter { $0.contains(RightThread.viaAgent) }.count == 1, "znaczek tylko przy odpowiedzi ze szkicu")
    // Kolejność: najnowsza odpowiedź na dole, pod nią „Give to my agent” i „Copy”.
    let lastBubble = rows.last { if case .bubble = $0.kind { return true } else { return false } }
    #expect(lastBubble?.kind == .bubble(mine: false, text: "The billing export."))
    #expect(rows.last?.kind == .tools(taskId: "mpo_3", answer: "The billing export."))
    #expect(rows.filter { if case .tools = $0.kind { return true } else { return false } }.count == 1)
    #expect(Set(rows.map(\.id)).count == rows.count, "stałe identyfikatory wierszy")
  }

  /// Stany pod moją wiadomością (C2): każde słowo z tabeli, przejściowe tylko pod ostatnią, odmowa z linią po ich
  /// stronie, wygaśnięcie, „Didn’t arrive”, „Canceled”.
  @Test func stanyPodMojaWiadomoscia() {
    let table: [(String, String)] = [("queued", "Sending…"), ("waiting-for-peer", "Sending…"), ("held", "Sending…"),
                                     ("delivered", "Delivered ✓✓"), ("seen", "Seen"), ("allowed", "Working"), ("working", "Working"),
                                     ("declined", "Declined"), ("expired", "Expired"), ("failed", "Didn’t arrive"), ("canceled", "Canceled")]
    for (state, word) in table {
      let rows = RightThread.rows(decode(thread([item("mpo_1", "out", state)])), now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
      #expect(rows.contains { $0.kind == .meta(mine: true, text: word, tone: .dim) }, "\(state)")
    }
    // Przejściowy stan starszej wiadomości nie wisi pod nią; skończony zostaje.
    let two = RightThread.rows(decode(thread([item("mpo_1", "out", "delivered"), item("mpo_2", "out", "expired", at: t0 + 9.5 * hour),
                                              item("mpo_3", "out", "seen", at: t0 + 9.8 * hour)])),
                               now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
    let m = two.compactMap { if case let .meta(_, x, _) = $0.kind { return x } else { return nil } }
    #expect(m == ["Expired", "Seen"])
    // Odmowa z linią: ich linia jako dymek po lewej i „Declined”.
    let dec = RightThread.rows(decode(thread([item("mpo_1", "out", "declined", decline: "Not today\u{202E}")])),
                               now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
    #expect(dec.contains { $0.kind == .bubble(mine: false, text: "Not today") } && dec.contains { $0.kind == .meta(mine: false, text: "Declined", tone: .dim) })
  }

  /// Moja ostatnia wiadomość nie dosięgła ich Maca (`waiting-for-peer`): pod „Sending…” jedno zdanie przyczyny słowami
  /// z Settings; w kolejce przed pierwszą próbą (`queued`) i pod starszą wiadomością go nie ma.
  @Test func przyczynaPodWiadomosciaKtoraNieDoszla() {
    let rows = RightThread.rows(decode(thread([item("mpo_1", "out", "waiting-for-peer")])), now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
    let m = rows.compactMap { if case let .meta(_, x, t) = $0.kind { return "\(x)|\(t)" } else { return nil } }
    #expect(m == ["Sending…|dim", "Their Mac can’t be reached over Tailscale yet.|amber"])
    #expect(MultiplayerInviteModel.Copy.unreachable.hasPrefix(RightThread.notReached))
    let queued = RightThread.rows(decode(thread([item("mpo_1", "out", "queued")])), now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
    #expect(!queued.contains { if case let .meta(_, x, _) = $0.kind { return x == RightThread.notReached } else { return false } })
    let older = RightThread.rows(decode(thread([item("mpo_1", "out", "waiting-for-peer"), item("mpo_2", "out", "delivered", at: t0 + 9.5 * hour)])),
                                 now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
    #expect(!older.contains { if case let .meta(_, x, _) = $0.kind { return x == RightThread.notReached } else { return false } })
  }

  /// Żadnego stanu, którego druga strona nie wysłała: ani „drafting” / „is drafting”, ani słowa dla stanu, którego
  /// aplikacja nie zna; wszystkie linie wątku pochodzą z tabeli stanów sieci, godziny i znaczka.
  @Test func brakStanuPisze() {
    let states = ["queued", "waiting-for-peer", "held", "delivered", "seen", "allowed", "working", "canceling", "answered", "declined",
                  "expired", "failed", "canceled", "received", "answering", "answer-ready", "drafting", "draft", "typing", "mystery"]
    let allowed: Set<String> = [RightThread.sending, RightThread.delivered, RightThread.seen, RightThread.working, RightThread.declined,
                                RightThread.expired, RightThread.failed, RightThread.canceled, RightThread.canceling, RightThread.notReached]
    for s in states {
      for dir in ["out", "in"] {
        let rows = RightThread.rows(decode(thread([item("mp_1", dir, s, remaining: 60_000)])), now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
        for r in rows {
          if case let .meta(_, text, _) = r.kind {
            #expect(allowed.contains(text), "\(dir) \(s): \(text)")
            #expect(!text.lowercased().contains("draft") && !text.lowercased().contains("typing"), "\(dir) \(s): \(text)")
          }
        }
      }
      #expect(RightThread.outWord(s).map { !$0.lowercased().contains("draft") } ?? true)
    }
    #expect(RightThread.outWord("drafting") == nil && RightThread.outWord("mystery") == nil && RightThread.inWord("drafting") == nil)
  }

  /// Otwarta wiadomość od osoby: ich dymek, „Reply” i odliczanie od chwili odczytu; prośba do agenta ma „Open” (karta
  /// prośby bez zmian). Moja odpowiedź to dymek po prawej z godziną.
  @Test func przychodzacaOtwarta() {
    let t = decode(thread([item("mpi_1", "in", "received", quote: "Can you check staging?", remaining: 480_000),
                           item("mpi_2", "in", "received", quote: "Run the tests", at: t0 + 9.5 * hour, remaining: 300_000, kind: "ask-agent")]))
    let rows = RightThread.rows(t, now: t0 + 10 * hour + 5_000, readAt: t0 + 10 * hour, zone: utc)
    #expect(rows.contains { $0.kind == .bubble(mine: false, text: "Can you check staging?") })
    #expect(rows.contains { $0.kind == .reply(taskId: "mpi_1", button: "Reply", expires: "Expires in 7:55") })
    #expect(rows.contains { $0.kind == .reply(taskId: "mpi_2", button: "Open", expires: "Expires in 4:55") })
    let done = RightThread.rows(decode(thread([item("mpi_1", "in", "answered", quote: "Can you check staging?",
                                                    answer: answer("Staging is up.", at: t0 + 9 * hour + 120_000, via: false))])),
                                now: t0 + 10 * hour, readAt: t0 + 10 * hour, zone: utc)
    #expect(done.contains { $0.kind == .bubble(mine: true, text: "Staging is up.") })
    #expect(done.contains { $0.kind == .meta(mine: true, text: "09:02", tone: .dim) })
    #expect(!done.contains { if case .reply = $0.kind { return true } else { return false } })
  }

  // MARK: „Give to my agent”

  /// Lista własnych sesji po kliku „Give to my agent” (sam odczyt, bez wyboru domyślnego i bez POST); tekst trafia do
  /// sesji wyłącznie po kliku w jej wiersz (`outbox/{id}/give` z tą sesją), potem jedna linia „not sent”. Sesja spoza
  /// listy nic nie robi; odmowa usługi zostawia listę ze zdaniem. Pada, gdy wpisanie rusza bez kliku sesji.
  @Test func giveTylkoPoKliknieciuSesji() {
    let items = [item("mpo_1", "out", "answered", answer: answer("Sam is on the billing export.", at: t0 + 10 * hour, via: true))]
    let h = ThreadHarness(items: items)
    h.t.ok("GET outbox/sessions", ["ok": true, "sessions": [["sid": "sess_0000000000000001", "name": "nora-api", "project": "api"],
                                                            ["sid": "sess_0000000000000002", "name": "docs", "project": NSNull()]]])
    h.t.ok("POST outbox/mpo_1/give", ["ok": true, "outcome": "pasted"])
    h.d.show()
    h.d.openThread(nora)
    h.d.openGive("mpo_1")
    #expect(h.view?.give?.sessions?.map(\.name) == ["nora-api", "docs"] && h.view?.give?.busy == nil)
    h.at(10_000); h.at(20_000)
    #expect(h.t.posts("outbox/mpo_1/give").isEmpty, "bez kliku w sesję nic nie jest wpisywane")
    h.d.giveTo("sess_0000000000000009")
    #expect(h.t.posts("outbox/mpo_1/give").isEmpty, "sesja spoza pokazanej listy")
    h.d.giveTo("sess_0000000000000001")
    #expect(h.t.posts("outbox/mpo_1/give").count == 1 && h.t.posts("outbox/mpo_1/give")[0]["sid"] as? String == "sess_0000000000000001")
    #expect(h.view?.give == nil)
    #expect(h.view?.rows?.contains { $0.kind == .given("In nora-api’s prompt · not sent") } == true)
    // Odmowa: lista zostaje ze zdaniem, linii „not sent” nie ma.
    let f = ThreadHarness(items: items)
    f.t.ok("GET outbox/sessions", ["ok": true, "sessions": [["sid": "sess_0000000000000001", "name": "nora-api", "project": "api"]]])
    f.t.refuse("POST outbox/mpo_1/give", 409, "busy")
    f.d.show()
    f.d.openThread(nora)
    f.d.openGive("mpo_1")
    f.d.giveTo("sess_0000000000000001")
    #expect(f.view?.give?.failed == RightThread.giveRefusal("busy"))
    #expect(f.view?.rows?.contains { if case .given = $0.kind { return true } else { return false } } == false)
    // Bez odpowiedzi nie ma listy.
    let e = ThreadHarness(items: [item("mpo_1", "out", "delivered")])
    e.d.show()
    e.d.openThread(nora)
    e.d.openGive("mpo_1")
    #expect(e.view?.give == nil && e.t.gets("outbox/sessions") == 0)
  }

  /// Tożsamość pod tarczą: konto i kod słowny z pary, widoczne dopiero po kliku.
  @Test func tarczaPoKliknieciu() {
    let h = ThreadHarness()
    h.d.show()
    h.at(0)
    h.d.openThread(nora)
    #expect(h.view?.identityOpen == false && h.view?.identity == RightThreadIdentity(login: "nora@example.test", words: "maple · river · 47"))
    h.d.toggleIdentity()
    #expect(h.view?.identityOpen == true && h.view?.name == "Nora")
  }
}
