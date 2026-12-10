// Etap 4, `/ask` z terminala, w aplikacji: rozmowa pokazuje, że pytanie przyszło od Claude'a z sesji tego Maca, prośba
// agenta czeka z „Send” / „Not now”, a odpowiedź oddana poleceniu ma dopisek; starsza usługa bez pola `ask` daje ten
// sam wątek co wcześniej. „Install /ask”: polecenie, skill i hook, potem przełącznik; „Undo” najpierw wyłącza
// przełącznik. Atrapy usługi i CLI: bez procesów, bez prawdziwego HOME, bez okien.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let t0: Double = 1_799_971_200_000
private let utc = TimeZone(identifier: "UTC")!

private func decode(_ items: [[String: Any]]) -> MPThread {
  try! MultiplayerDecode.thread(try! JSONSerialization.data(withJSONObject: ["ok": true, "peerId": nora, "displayName": "Nora", "items": items, "more": false]))
}

private func out(_ id: String, _ state: String, ask: [String: Any]?, answer: [String: Any]? = nil) -> [String: Any] {
  var o: [String: Any] = ["id": id, "dir": "out", "kind": "ask-person", "quote": "Which port?", "at": t0, "state": state,
                          "ladder": [] as [Any], "declineText": NSNull(), "remainingMs": NSNull(), "answer": answer.map { $0 as Any } ?? NSNull()]
  if let ask { o["ask"] = ask }
  return o
}

private func metas(_ rows: [RightThreadRow]) -> [String] {
  rows.compactMap { if case let .meta(_, t, _) = $0.kind { return t } else { return nil } }
}

private func senders(_ rows: [RightThreadRow]) -> [(mine: Bool, text: String)] {
  rows.compactMap { if case let .sender(m, t) = $0.kind { return (m, t) } else { return nil } }
}

@Suite struct AskCommandTests {
  /// Etap 3 + 4: prośba agenta czekająca na „Send” to jeden wpis rozmowy jak karta prośby (kto chce wysłać, tekst,
  /// Send · Not now) — bez dymka (nic jeszcze nie wyszło), bez linii stanu i bez wpisu zgody; `needs: "send"` przy
  /// pozycji wychodzącej nie zamienia jej w kartę „Send” trzymanej odpowiedzi.
  @Test func prosbaAgentaCzekaZSendINotNow() {
    var item = out("mpa_000000000000000000000001", "needs-send",
                   ask: ["by": "claude", "session": "nora-api", "typed": false, "returned": false, "masked": 2, "confirm": "c0ffee"])
    item["needs"] = "send"
    let t = decode([item])
    let rows = RightThread.rows(t, now: t0, readAt: t0, zone: utc, name: "Nora")
    #expect(metas(rows).isEmpty)
    #expect(rows.compactMap { if case let .askSend(a) = $0.kind { return a } else { return nil } }
      == [RightThreadAskEntry(askId: "mpa_000000000000000000000001", line: "Claude wants to send this · nora-api · 2 parts masked",
                              text: "Which port?", confirm: "c0ffee")])
    #expect(!rows.contains { if case .bubble = $0.kind { return true } else { return false } })
    #expect(!rows.contains { if case .request = $0.kind { return true } else { return false } })
  }

  /// Prośba czekająca na „Send” nie zabiera linii stanu mojej ostatniej wysłanej wiadomości.
  @Test func prosbaCzekajacaNieZabieraLiniiStanu() {
    let t = decode([out("mpo_1", "delivered", ask: nil),
                    out("mpa_2", "needs-send", ask: ["by": "codex", "session": NSNull(), "typed": false, "returned": false])])
    let rows = RightThread.rows(t, now: t0, readAt: t0, zone: utc, name: "Nora")
    #expect(metas(rows) == [RightThread.delivered])
    #expect(rows.last.map { if case let .askSend(a) = $0.kind { return a.line == "Codex wants to send this" } else { return false } } == true)
  }

  /// Pytanie z sesji: linia nadawcy nad moim dymkiem; odpowiedź oddana poleceniu: dopisek w linii nadawcy odpowiedzi.
  @Test func wpisaneAskIOdpowiedzOddanaPoleceniu() {
    let t = decode([out("mpo_1", "answered", ask: ["by": "claude", "session": "nora-api", "typed": true, "returned": true],
                        answer: ["text": "8080", "truncated": false, "masked": 0, "at": t0 + 60_000, "viaAgent": true])])
    let s = senders(RightThread.rows(t, now: t0 + 120_000, readAt: t0, zone: utc, name: "Nora"))
    #expect(s.first?.mine == true && s.first?.text == "You asked from Claude · nora-api")
    #expect(s.last?.mine == false && s.last?.text == "Nora’s agent · returned to Claude")
  }

  @Test func staraUslugaBezPolaAsk() {
    let t = decode([out("mpo_1", "delivered", ask: nil)])
    #expect(metas(RightThread.rows(t, now: t0, readAt: t0, zone: utc, name: "Nora")) == [RightThread.delivered])
  }

  @Test func sendINotNowIdaDoUslugi() {
    let tr = FakeMPBodyTransport()
    tr.ok("GET peers", ["ok": true, "peers": [] as [Any]])
    tr.ok("GET outbox", ["ok": true, "outbox": [] as [Any]])
    tr.ok("GET thread/\(nora)", ["ok": true, "peerId": nora, "displayName": "Nora", "more": false,
                                 "items": [out("mpa_1", "needs-send", ask: ["by": "claude", "session": "s", "typed": false, "returned": false, "confirm": "abc"])]])
    tr.ok("POST agent/ask/mpa_1/send", ["ok": true])
    tr.ok("POST agent/ask/mpa_1/decline", ["ok": true])
    let d = RightPeopleDriver(client: MultiplayerClient(transport: tr), isOn: { true }, clock: { t0 })
    d.show()
    d.openThread(nora)
    d.askSend("mpa_1", confirm: "abc")
    let send = tr.calls.first { $0.path == "agent/ask/mpa_1/send" }
    #expect(send?.method == "POST" && send?.body["confirm"] as? String == "abc")
    d.askDecline("mpa_1")
    #expect(tr.calls.contains { $0.path == "agent/ask/mpa_1/decline" })
    d.askSend("mpa_unknown", confirm: nil)
    #expect(!tr.calls.contains { $0.path == "agent/ask/mpa_unknown/send" }, "tylko prośba z pokazanego wątku")
  }

  @Test func installIUndo() {
    var log: [String] = []
    var command = false
    var askResult = AskLinkState(result: "installed", skill: "installed", hook: "installed")
    let deps = AskCommandModel.Deps(
      askLink: { c in log.append("ask-link \(c.rawValue)"); return .success(c == .status ? AskLinkState(result: "not-installed", skill: "missing", hook: "missing") : askResult) },
      commandInstalled: { log.append("agent-link status"); return command },
      installCommand: { log.append("agent-link install"); command = true; return true },
      agentAsks: { on, done in log.append("agentAsks \(on)"); done(true) },
      background: { $0() }, main: { $0() })
    let m = AskCommandModel(deps: deps)
    m.refresh()
    #expect(m.phase == .offer)
    log = []
    m.install()
    #expect(m.phase == .done)
    #expect(log == ["agent-link status", "agent-link install", "ask-link install", "agentAsks true"])
    log = []
    m.uninstall()
    #expect(m.phase == .offer)
    #expect(log == ["agentAsks false", "ask-link uninstall"], "przełącznik wyłączony przed zdjęciem plików")
    askResult = AskLinkState(result: "refused", skill: nil, hook: nil)
    m.install()
    #expect(m.phase == .failed(AskCommandModel.refusedLine))
    #expect(!log.contains("agentAsks true") || log.filter { $0 == "agentAsks true" }.isEmpty)
  }

  /// Polecenie `modularos`: `do ask.install` i `do ask.uninstall` czekają na wynik (`done`), zdjęcie działa także
  /// wtedy, gdy wiersz nie zna jeszcze stanu (People nigdy nie otwarte), a `get ask.command` to sam stan z `status`.
  @Test func polecenieInstalujeZdejmujeICzytaStan() {
    var log: [String] = []
    var status = AskLinkState(result: "not-installed", skill: "missing", hook: "missing")
    var install = AskLinkState(result: "installed", skill: "installed", hook: "installed")
    var asksOk = true
    let m = AskCommandModel(deps: AskCommandModel.Deps(
      askLink: { c in log.append("ask-link \(c.rawValue)"); return .success(c == .status ? status : c == .install ? install : AskLinkState(result: "uninstalled", skill: "missing", hook: "missing")) },
      commandInstalled: { true }, installCommand: { true },
      agentAsks: { on, done in log.append("agentAsks \(on)"); done(asksOk) },
      background: { $0() }, main: { $0() }))
    var word: String?? = .none
    m.commandWord { word = .some($0) }
    #expect(word == .some("not installed"))
    #expect(m.phase == .unknown, "odczyt polecenia nie zmienia wiersza")
    var r: [Bool] = []
    m.install { r.append($0) }
    #expect(r == [true] && m.phase == .done)
    status = AskLinkState(result: "ok", skill: "installed", hook: "installed")
    m.commandWord { word = .some($0) }
    #expect(word == .some("installed"))
    status = AskLinkState(result: "partial", skill: "edited", hook: "installed")
    m.commandWord { word = .some($0) }
    #expect(word == .some("partial"))
    status = AskLinkState(result: "error", skill: nil, hook: nil)
    m.commandWord { word = .some($0) }
    #expect(word == .some(nil), "błąd odczytu = nie wiadomo")
    // Przełącznik usługi odmówił: instalacja nieudana.
    asksOk = false
    m.install { r.append($0) }
    #expect(r == [true, false] && m.phase == .failed(AskCommandModel.failedLine))
    // Zdjęcie z polecenia bez znanego stanu wiersza: przełącznik, potem pliki.
    let fresh = AskCommandModel(deps: AskCommandModel.Deps(
      askLink: { c in log.append("fresh \(c.rawValue)"); return .success(AskLinkState(result: "nothing-to-remove", skill: "missing", hook: "missing")) },
      commandInstalled: { true }, installCommand: { true },
      agentAsks: { on, done in log.append("fresh agentAsks \(on)"); done(true) },
      background: { $0() }, main: { $0() }))
    log = []
    fresh.uninstall { r.append($0) }
    #expect(r == [true, false, false] && log.isEmpty, "klik bez stanu nic nie robi")
    fresh.uninstall(force: true) { r.append($0) }
    #expect(r == [true, false, false, true])
    #expect(log == ["fresh agentAsks false", "fresh uninstall"])
    // CLI usługi niedostępne: odczyt nil, instalacja nieudana.
    let none = AskCommandModel(deps: AskCommandModel.Deps(askLink: { _ in nil }, commandInstalled: { true }, installCommand: { true },
                                                          agentAsks: { _, done in done(true) }, background: { $0() }, main: { $0() }))
    none.commandWord { word = .some($0) }
    #expect(word == .some(nil))
    install = AskLinkState(result: "installed", skill: "installed", hook: "installed")
    none.install { r.append($0) }
    #expect(r.last == false)
  }

  @Test func dokumentAskLink() throws {
    let s = try AskLinkState.decode(Data(#"{"schema":1,"command":"status","result":"ok","exitCode":0,"skill":"installed","hook":"not-supported"}"#.utf8))
    #expect(s.installed && s.hook == "not-supported")
    #expect((try? AskLinkState.decode(Data(#"{"schema":2,"result":"ok"}"#.utf8))) == nil)
  }
}
