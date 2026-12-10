// Etap 2: agent, który odpowiada innym (Superagent), na atrapach: prawdziwy `MultiplayerPanel` z kartą prośby, na
// której usługa mówi, że agent może odpowiedzieć. Klawisze idą drogą zdarzeń widoku, przyciski karty tą samą drogą
// co klik (`perform`). Bez sieci, bez usługi i bez prawdziwego agenta: zgoda to tylko wywołanie atrapy usługi.
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let r1 = "mpt_000000000000000000000011"
private let t0: Double = 1_800_000_000_000
private func hash(_ c: Character) -> String { String(repeating: c, count: 43) }

private func status() -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": hash("A"), "words": "cedar · violin · 27", "acceptRequests": true, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 1, "outbox": 0],
   "agent": ["alwaysAllow": 0, "projects": 1, "answersDay": 0]]
}

private func peer() -> [String: Any] {
  ["peerId": nora, "login": "nora@example.test", "displayName": "Nora", "address": "https://nora.example.ts.net:8443",
   "state": "active", "keyId": hash("B"), "words": "maple · river · 47", "candidateKeyId": NSNull(),
   "candidateWords": NSNull(), "alwaysOpenQuestions": false, "createdAt": t0, "updatedAt": t0,
   "version": "2.6.2+1", "role": "person", "sameLogin": false, "alwaysAllow": false, "holdAnswers": false, "agentAnswers24h": 0]
}

private func row(state: String = "received") -> [String: Any] {
  ["id": r1, "peerId": nora, "from": ["displayName": "Nora", "login": "nora@example.test"], "kind": "ask-agent", "state": state,
   "remainingMs": 600_000, "quoteHead": "Which endpoint?", "deliveredAt": t0, "seenAt": NSNull()]
}

private func sa(available: Bool = true, why: String? = nil, stage: String? = nil, proposal: String? = nil,
                ask: String? = nil, replied: Bool = false) -> [String: Any] {
  ["available": available, "why": why ?? NSNull(), "projects": available ? ["northwind"] : [],
   "scope": available ? ["Your agent reads northwind and answers Nora.", "It only reads."] : NSNull(),
   "contentHash": available && stage == nil ? hash("S") : NSNull(), "alwaysAllow": false,
   "auto": stage == nil ? NSNull() : false, "stage": stage ?? NSNull(), "since": stage == nil ? NSNull() : t0,
   "proposal": proposal.map { ["summary": $0, "project": "northwind", "at": t0, "contentHash": hash("P")] } ?? NSNull(),
   "ownerAsk": ask.map { ["text": $0, "askedAt": t0, "replied": replied] } ?? NSNull(), "tries": 0]
}

private func card(state: String = "received", superagent: [String: Any]? = sa(), executor: [String: Any]? = nil,
                  startHash: String? = nil, answer: [String: Any]? = nil, reason: String? = nil) -> [String: Any] {
  let from: [String: Any] = ["displayName": "Nora", "login": "nora@example.test", "verified": true, "keyWords": "maple · river · 47"]
  var c: [String: Any] = ["id": r1, "peerId": nora, "from": from, "kind": "ask-agent", "live": "off",
                          "scope": ["A Claude Code session or a new Codex task you choose answers this."],
                          "quote": "Which endpoint handles refunds?", "remainingMs": 600_000, "state": state]
  c["contentHash"] = hash("H")
  c["deliveredAt"] = t0
  for k in ["liveView", "attachment", "plan", "agentSid", "chain", "seenAt", "answerReadAt", "declineText", "decidedAt", "stop"] {
    c[k] = NSNull()
  }
  c["reason"] = reason ?? NSNull()
  c["answer"] = answer ?? NSNull()
  c["executor"] = executor ?? NSNull()
  c["superagent"] = superagent ?? NSNull()
  c["startHash"] = startHash ?? NSNull()
  return ["ok": true, "card": c]
}

private func answerers() -> [String: Any] {
  ["ok": true, "agents": [["sid": "00000000-0000-4000-8000-0000000000a1", "name": "api-refactor", "project": "northwind",
                           "agent": "claude", "idle": true, "supported": true, "why": NSNull(), "permissions": "asks",
                           "scope": ["One prompt goes to api-refactor in northwind."], "contentHash": hash("T")]],
   "suggested": "00000000-0000-4000-8000-0000000000a1", "codex": ["installed": false, "projects": []]]
}

private final class SuperHarness {
  let h = MPHarness()
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  lazy var panel: MultiplayerPanel = MultiplayerPanel(
    controller: h.c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"), thisMac: "laptop",
    copy: { _ in }, memory: PamiecFlag(), later: { _, _ in },
    now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) }, zone: TimeZone(identifier: "UTC")!)

  init(card c: [String: Any] = card(), inbox: [[String: Any]] = [row()]) {
    t.ok("GET status", status())
    t.ok("GET peers", ["ok": true, "peers": [peer()]])
    t.ok("GET inbox", ["ok": true, "inbox": inbox])
    t.ok("GET inbox/\(r1)", c)
    t.ok("GET inbox/\(r1)/agents", answerers())
    t.ok("POST inbox/\(r1)/seen", ["ok": true, "seenAt": t0])
    t.ok("POST inbox/\(r1)/allow", ["ok": true, "state": "allowed", "codex": false])
    t.ok("POST inbox/\(r1)/start-agent", ["ok": true, "state": "allowed"])
    t.ok("POST inbox/\(r1)/owner-reply", ["ok": true])
    t.ok("POST inbox/\(r1)/send", ["ok": true, "state": "answered"])
    t.ok("POST inbox/\(r1)/stop", ["ok": true, "state": "declined", "interrupted": true])
  }

  func open() { h.hello(); panel.opened(); panel.perform(.turnOn); panel.openQuestion(r1) }
  var m: MultiplayerPaneModel { panel.model }
  var keyWords: [String] { m.keys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var texts: [String] {
    m.lines.compactMap {
      switch $0 {
      case let .text(s, _), let .quote(s, _): return s
      case let .signed(sign, s, _, _): return "\(sign) \(s)"
      case let .answerField(s, p, _): return "› \(s.isEmpty ? p : s)"
      default: return nil
      }
    }
  }
  func advance(_ ms: Double) { clock += ms; panel.tick() }
  func cmdEnter(isRepeat: Bool = false) { panel.key(MPKeyEvent.from(key: "\r", characters: "\r", command: true, isRepeat: isRepeat)) }
  func cmdG() { panel.key(MPKeyEvent.from(key: "g", characters: "g", command: true)) }
  func enter() { panel.key(MPKeyEvent.from(key: "\r", characters: "\r")) }
  func keys(_ s: String) { for ch in s { panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) } }
  func cardNow(_ c: [String: Any]) { t.ok("GET inbox/\(r1)", c); panel.poll() }
  var allows: [[String: Any]] { t.posts("inbox/\(r1)/allow") }
}

@Suite struct MultiplayerSuperagentTests {
  @Test func kartaDajeAllowAlwaysAllowIMoreAZgodaDopieroPoSekundzie() {
    let a = SuperHarness()
    a.open()
    #expect(a.keyWords.prefix(2) == ["⌘↵ let my agent answer", "⌘G always allow"])
    let c = a.panel.requestCard()!
    #expect(c.canAllowAgent && !c.agentReady)
    #expect(c.agentProjects == ["northwind"])
    // Przed upływem sekundy od pokazania propozycji ani klawisz, ani przycisk nie zgadza się.
    a.cmdEnter()
    a.panel.perform(.allowSuperagent)
    #expect(a.allows.isEmpty)
    a.advance(1_100)
    #expect(a.panel.requestCard()!.agentReady)
    a.cmdEnter()
    #expect(a.allows.count == 1)
    let b = a.allows[0]
    #expect(b["contentHash"] as? String == hash("S"))
    #expect((b["executor"] as? [String: Any])?["kind"] as? String == "superagent")
    #expect(b["always"] == nil)
  }

  @Test func alwaysAllowWysylaFlageIZostajeNaKarcie() {
    let a = SuperHarness()
    a.open()
    a.advance(1_100)
    a.cmdG()
    #expect(a.allows.count == 1)
    #expect(a.allows[0]["always"] as? Bool == true)
    // Po zgodzie karta czyta stan od nowa z usługi (nie zgaduje etapu).
    #expect(a.t.gets("inbox/\(r1)") >= 2)
    #expect(a.panel.input.agent?.saving == false)
  }

  @Test func bezProjektowKartaMowiDlaczegoIProwadziDoUstawien() {
    let a = SuperHarness(card: card(superagent: sa(available: false, why: "no-projects")))
    a.open()
    let c = a.panel.requestCard()!
    #expect(!c.canAllowAgent)
    #expect(c.agentLine == "Your agent has no projects to read yet")
    #expect(!a.keyWords.contains("⌘G always allow"))
    a.advance(1_100)
    a.cmdG()
    #expect(a.allows.isEmpty)
  }

  @Test func starszaUslugaBezPolaSuperagentZostajeJakDawniej() {
    let a = SuperHarness(card: card(superagent: nil))
    a.open()
    #expect(a.keyWords.first == "⌘↵ allow")
    #expect(a.panel.requestCard()!.canAllowAgent == false)
  }

  @Test func propozycjaAgentaDajeStartAnAgent() {
    let a = SuperHarness(card: card(state: "allowed", superagent: sa(stage: "needs-person", proposal: "Add a refunds endpoint"),
                                    executor: ["kind": "superagent", "project": NSNull(), "mode": NSNull(), "session": NSNull()],
                                    startHash: hash("P")), inbox: [row(state: "allowed")])
    a.open()
    #expect(a.texts.contains("→ Add a refunds endpoint"))
    #expect(a.keyWords.first == "⌘↵ start an agent")
    let c = a.panel.requestCard()!
    #expect(c.phase == .proposal && c.canStart)
    a.cmdEnter()
    #expect(a.t.posts("inbox/\(r1)/start-agent").map { $0["contentHash"] as? String } == [hash("P")])
  }

  @Test func pytanieAgentaOdpowiedzWPoluIWysylka() {
    let asks = card(state: "allowed", superagent: sa(stage: "asks-owner", ask: "Can I mention the staging URL?"),
                    executor: ["kind": "superagent", "project": NSNull(), "mode": NSNull(), "session": NSNull()])
    let a = SuperHarness(card: asks, inbox: [row(state: "allowed")])
    a.open()
    #expect(a.texts.contains("? Can I mention the staging URL?"))
    #expect(a.panel.requestCard()!.phase == .ownerAsk)
    a.enter()
    #expect(a.panel.input.agent?.step == .ownerReply)
    #expect(a.panel.textFieldFocused)
    a.keys("no")
    // Odczyt karty co 2 s nie zamyka pola, dopóki agent czeka na odpowiedź.
    a.cardNow(asks)
    #expect(a.panel.input.agent?.step == .ownerReply)
    #expect(a.panel.requestCard()!.reply == "no")
    a.enter()
    #expect(a.t.posts("inbox/\(r1)/owner-reply").map { $0["text"] as? String } == ["no"])
    #expect(a.panel.input.agent?.step == .card)
  }

  @Test func trzymanaOdpowiedzWychodziDopieroPoSend() {
    let held = card(state: "answer-ready", superagent: nil,
                    executor: ["kind": "superagent", "project": NSNull(), "mode": NSNull(), "session": NSNull()],
                    answer: ["text": "POST /v2/refunds", "truncated": false, "masked": 0])
    let a = SuperHarness(card: held, inbox: [row(state: "answer-ready")])
    a.open()
    #expect(a.panel.requestCard()!.phase == .held)
    #expect(a.t.posts("inbox/\(r1)/send").isEmpty)
    a.cmdEnter()
    #expect(a.t.posts("inbox/\(r1)/send").count == 1)
  }

  @Test func powodyKoncaAgentaMajaWlasneZdania() {
    #expect(MPSuperagentText.failed("secret-blocked") == "The answer looked like a secret · nothing went back")
    #expect(MPSuperagentText.remote("working", name: "Sam") == "Sam’s agent is answering")
    #expect(MPSuperagentText.remote(nil, name: "Sam") == nil)
  }

  @Test func watekPokazujeEtapAgentaTamtejStrony() throws {
    let json = #"{"id":"mpo_1","dir":"out","kind":"ask-agent","quote":"Which endpoint?","at":1,"state":"allowed","agent":{"stage":"asks-owner","since":2}}"#
    let it = try JSONDecoder().decode(MPThread.Item.self, from: Data(json.utf8))
    #expect(it.agent?.stage == "asks-owner")
    let old = #"{"id":"mpo_1","dir":"out","kind":"ask-agent","quote":"Which endpoint?","at":1,"state":"allowed"}"#
    #expect(try JSONDecoder().decode(MPThread.Item.self, from: Data(old.utf8)).agent == nil)
  }

  /// Po odpowiedzi (odmowie, błędzie) usługa podaje `agent: {stage: null, since: null}` — cały wątek musi się dalej
  /// dekodować, inaczej rozmowa z tą osobą przestaje się ładować.
  @Test func watekPoOdpowiedziAgentaSieDekoduje() throws {
    let json = #"{"peerId":"p1","displayName":"Sam","more":false,"items":[{"id":"mpo_1","dir":"out","kind":"ask-agent","quote":"Which endpoint?","at":1,"state":"answered","answer":{"text":"POST /v2/refunds","truncated":false,"masked":0,"at":3,"viaAgent":true},"agent":{"stage":null,"since":null}},{"id":"mpi_1","dir":"in","kind":"ask-person","quote":"Deck?","at":4,"state":"failed","agent":{"stage":null,"since":null}}]}"#
    let t = try MultiplayerDecode.thread(Data(json.utf8))
    #expect(t.items.count == 2)
    #expect(t.items[0].agent != nil)
    #expect(t.items[0].agent?.stage == nil)
    #expect(MPSuperagentText.remote(t.items[0].agent?.stage, name: "Sam") == nil)
  }
}
