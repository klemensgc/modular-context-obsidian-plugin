// Prośba do agenta od osoby na atrapach: prawdziwy `MultiplayerPanel` (karta zgody `Multiplayer › Nora`, kroki
// `project?`, `access?`, `decline?`, praca, zatrzymanie, wynik), wiersz osoby i `MultiplayerInboxWatch` (znak w pasie,
// powiadomienie na atrapie centrum). Klawisze idą drogą zdarzeń widoku (`MPKeyEvent.from` → `MultiplayerPanel.key`),
// jak z klawiatury. Zegar i strefa czasu z testu. Bez sieci, bez usługi, bez prawdziwego pęku kluczy i centrum
// powiadomień; żaden test nie uruchamia agenta (zgoda to tylko wywołanie atrapy usługi).
import Foundation
import Testing
@testable import MOCore

private let nora = "peer_0000000000000001"
private let r1 = "mpt_000000000000000000000011"
private let r2 = "mpt_000000000000000000000012"
private let sidA = "00000000-0000-4000-8000-0000000000a1"
private let sidB = "00000000-0000-4000-8000-0000000000b2"
private let sidX = "00000000-0000-4000-8000-0000000000c3"
private let prjN = "prj_" + String(repeating: "N", count: 22)
private let prjB = "prj_" + String(repeating: "B", count: 22)
private let t0: Double = 1_800_000_000_000
private func hash(_ c: Character) -> String { String(repeating: c, count: 43) }

private func status(accept: Bool = true) -> [String: Any] {
  ["ok": true, "enabled": true, "listening": true, "gate": "listening", "selfAddress": "https://laptop.example.ts.net:8443",
   "keyId": hash("A"), "words": "cedar · violin · 27", "acceptRequests": accept, "reviewAnswers": false,
   "ownControl": false, "selfLogin": "owner@example.test", "counts": ["peers": 1, "inbox": 1, "outbox": 0]]
}

private func peer() -> [String: Any] {
  ["peerId": nora, "login": "nora@example.test", "displayName": "Nora", "address": "https://nora.example.ts.net:8443",
   "state": "active", "keyId": hash("B"), "words": "maple · river · 47", "candidateKeyId": NSNull(),
   "candidateWords": NSNull(), "alwaysOpenQuestions": false, "createdAt": t0, "updatedAt": t0,
   "version": "1.0.0-beta.5+123", "role": "person", "sameLogin": false]
}

private func row(_ id: String, state: String = "received", remaining: Double = 600_000, delivered: Double = t0,
                 kind: String = "ask-agent", seen: Double? = nil) -> [String: Any] {
  ["id": id, "peerId": nora, "from": ["displayName": "Nora", "login": "nora@example.test"], "kind": kind, "state": state,
   "remainingMs": remaining, "quoteHead": "Which endpoint?", "deliveredAt": delivered, "seenAt": seen ?? NSNull()]
}

private let quoteDefault = "Which endpoint does the billing API use for refunds?"

private func card(_ id: String = r1, state: String = "received", remaining: Double = 600_000, quote: String = quoteDefault,
                  executor: [String: Any]? = nil, answer: [String: Any]? = nil,
                  decline: String? = nil, decided: Double? = nil, declineSaved: Bool? = nil, stop: String? = nil,
                  reason: String? = nil) -> [String: Any] {
  var c: [String: Any] = [
    "id": id, "peerId": nora, "from": ["displayName": "Nora", "login": "nora@example.test", "verified": true, "keyWords": "maple · river · 47"],
    "kind": "ask-agent", "scope": ["A Claude Code session or a new Codex task you choose answers this."], "liveView": NSNull(), "live": "off",
    "quote": quote, "attachment": NSNull(), "plan": NSNull(), "remainingMs": remaining, "state": state,
    "reason": reason ?? NSNull(), "contentHash": hash("H"), "agentSid": NSNull(), "chain": NSNull(),
    "answer": answer ?? NSNull(), "seenAt": NSNull(), "deliveredAt": t0, "answerReadAt": NSNull(),
    "declineText": decline ?? NSNull(), "decidedAt": decided ?? NSNull(), "executor": executor ?? NSNull(), "stop": stop ?? NSNull()]
  if let declineSaved { c["declineSaved"] = declineSaved }
  return ["ok": true, "card": c]
}

private func sessionScope(_ name: String, _ project: String) -> [String] {
  ["One prompt goes to \(name) in \(project).", "The agent works with that session's permissions and asks you as usual.",
   "Its reply in that turn goes back to Nora automatically. You don't read it first.",
   "What it reads can be in its reply. Masking hides known secret shapes only.", "Runs on your Claude plan."]
}

private func codexScope(_ project: String, write: Bool) -> [String] {
  ["A new Codex task in \(project) answers this.",
   write ? "Codex can change files in \(project) and read every file your account can read. No network."
         : "Codex can read every file your account can read, not only \(project). It can't change files or use the network.",
   "Its reply goes back to Nora automatically. You don't read it first.",
   "What it reads can be in its reply. Masking hides known secret shapes only.", "Runs on your ChatGPT plan · stops after 10 min."]
}

private func session(_ sid: String, _ name: String, _ project: String, idle: Bool = true, supported: Bool = true,
                     agent: String = "claude", h: Character) -> [String: Any] {
  ["sid": sid, "name": name, "project": project, "agent": agent, "idle": idle, "supported": supported,
   "why": supported ? NSNull() : "bypass-session", "permissions": supported ? "asks" : "skips",
   "scope": supported ? sessionScope(name, project) : NSNull(), "contentHash": supported ? hash(h) : NSNull()]
}

/// Projekt z listy usługi: ścieżka z `~` i nazwa na karcie (`label`), której używają też linie zakresu.
private func project(_ id: String, _ name: String, r: Character, w: Character, path: String? = nil, label: String? = nil) -> [String: Any] {
  let shown = label ?? name
  return ["id": id, "name": name, "path": path ?? "~/code/\(name)", "label": shown,
          "modes": [["mode": "read-only", "scope": codexScope(shown, write: false), "contentHash": hash(r)],
                    ["mode": "workspace-write", "scope": codexScope(shown, write: true), "contentHash": hash(w)]]]
}

private func answerers(sessions: [[String: Any]]? = nil, suggested: String? = sidA, installed: Bool = true,
                       projects: [[String: Any]]? = nil) -> [String: Any] {
  ["ok": true,
   "agents": sessions ?? [session(sidA, "api-refactor", "northwind", h: "S"), session(sidB, "docs", "handbook", idle: false, h: "T"),
                          session(sidX, "yolo", "northwind", supported: false, h: "X")],
   "suggested": suggested ?? NSNull(),
   "codex": ["installed": installed,
             "projects": installed ? (projects ?? [project(prjN, "northwind", r: "R", w: "W"), project(prjB, "billing-api", r: "P", w: "Q")]) : []]]
}

/// Panel na prawdziwym kontrolerze, zegar testu (ms), strefa UTC.
private final class AgentHarness {
  let h = MPHarness()
  let t = FakeMPBodyTransport()
  var clock: Double = t0
  var copied: [String] = []
  var laters: [(TimeInterval, () -> Void)] = []
  let memory = PamiecFlag()
  lazy var panel: MultiplayerPanel = MultiplayerPanel(
    controller: h.c, client: MultiplayerClient(transport: t), command: MultiplayerPane.command("tailscale"), thisMac: "laptop",
    copy: { [unowned self] in copied.append($0) }, memory: memory, later: { [unowned self] s, f in laters.append((s, f)) },
    now: { [unowned self] in Date(timeIntervalSince1970: clock / 1000) }, zone: TimeZone(identifier: "UTC")!)

  init(inbox: [[String: Any]] = [row(r1)], st: [String: Any] = status(), agents: [String: Any] = answerers(),
       card c: [String: Any] = card()) {
    t.ok("GET status", st)
    t.ok("GET peers", ["ok": true, "peers": [peer()]])
    t.ok("GET inbox", ["ok": true, "inbox": inbox])
    t.ok("GET inbox/\(r1)", c)
    t.ok("GET inbox/\(r1)/agents", agents)
    t.ok("POST inbox/\(r1)/seen", ["ok": true, "seenAt": t0])
    t.ok("POST inbox/\(r1)/allow", ["ok": true, "state": "allowed", "codex": false])
    t.ok("POST inbox/\(r1)/decline", ["ok": true])
    t.ok("POST inbox/\(r1)/stop", ["ok": true, "state": "declined", "interrupted": true])
  }

  func on() { h.hello(); panel.opened(); panel.perform(.turnOn) }
  func open(_ id: String = r1) { on(); panel.openQuestion(id) }

  var m: MultiplayerPaneModel { panel.model }
  var r: MPAgentRequestState? { panel.input.agent }
  var keyWords: [String] { m.keys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var visible: [String] { m.visibleKeys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" } }
  var texts: [String] {
    m.lines.compactMap {
      switch $0 {
      case let .text(s, _), let .shield(s), let .quote(s, _): return s
      case let .signed(sign, s, _, _): return "\(sign) \(s)"
      case let .kv(k, v, _): return "\(k) \(v)"
      case let .answerField(s, p, _): return "› \(s.isEmpty ? p : s)"
      default: return nil
      }
    }
  }
  var rows: [MPAnswererRow] { m.lines.compactMap { if case let .answerer(r) = $0 { return r } else { return nil } } }
  var choices: [MPChoiceRow] { m.lines.compactMap { if case let .choice(r) = $0 { return r } else { return nil } } }
  var allows: [[String: Any]] { t.posts("inbox/\(r1)/allow") }
  func advance(_ ms: Double) { clock += ms; panel.tick() }

  // Droga zdarzeń widoku.
  func enter() { panel.key(MPKeyEvent.from(key: "\r", characters: "\r")) }
  func cmdEnter(isRepeat: Bool = false) { panel.key(MPKeyEvent.from(key: "\r", characters: "\r", command: true, isRepeat: isRepeat)) }
  func space() { panel.key(MPKeyEvent.from(key: " ", characters: " ")) }
  func down() { panel.key(MPKeyEvent.from(key: "\u{F701}", characters: "\u{F701}")) }
  func up() { panel.key(MPKeyEvent.from(key: "\u{F700}", characters: "\u{F700}")) }
  func esc() { panel.key(MPKeyEvent.from(key: "\u{1B}", characters: "\u{1B}")) }
  func cmdDelete() { panel.key(MPKeyEvent.from(key: "\u{7F}", characters: "\u{7F}", command: true)) }
  func cmdPeriod() { panel.key(MPKeyEvent.from(key: ".", characters: ".", command: true)) }
  func cmdR() { panel.key(MPKeyEvent.from(key: "r", characters: "r", command: true)) }
  func keys(_ s: String) { for ch in s { panel.key(MPKeyEvent.from(key: ch, characters: String(ch))) } }
  /// Karta usługi od teraz i odczyt (jak co 2 s przy otwartym oknie).
  func cardNow(_ c: [String: Any]) { t.ok("GET inbox/\(r1)", c); panel.poll() }
}

/// Linia klawiszy w znakach kroju 11 pt: zdanie i pozycje widoczne obok niego plus tekst po prawej.
private func width(_ m: MultiplayerPaneModel) -> Double {
  let base = MultiplayerPane.lineChars(m.sentence?.text, m.sentence == nil ? m.keys : m.visibleKeys)
  guard m.sentence == nil, let s = m.side else { return base }
  return base + Double(s.text.count) + 16 / (332 / 50.0)
}

private func executor(_ a: [String: Any]) -> [String: Any] { a["executor"] as? [String: Any] ?? [:] }

/// Karta z podmienionymi polami.
private func with(_ c: [String: Any], _ kv: [String: Any]) -> [String: Any] {
  var out = c
  var inner = c["card"] as? [String: Any] ?? [:]
  for (k, v) in kv { inner[k] = v }
  out["card"] = inner
  return out
}

@Suite struct MultiplayerAgentRequestTests {
  // MARK: karta zgody

  @Test func kartaMowiKtoProsiKtoOdpowieIZakresZUslugi() {
    let a = AgentHarness()
    a.open()
    #expect(a.m.title == "Multiplayer › Nora")
    #expect(a.m.state == "asks your agent")
    #expect(a.texts.contains("verified by Tailscale · nora@example.test"))
    #expect(a.texts.contains(quoteDefault))
    #expect(a.m.lines.contains(.title("who answers", right: "", tone: .tx2, focus: nil)))
    // Tylko sesje dopuszczone przez usługę; sesja bez pytań o zgodę (`supported:false`) nie jest wierszem.
    #expect(a.rows.map(\.name) == ["api-refactor", "docs", "new Codex task"])
    #expect(a.rows[0].sign == .dot(.idle) && a.rows[1].sign == .dot(.working) && a.rows[2].sign == .plus)
    #expect(a.rows[0].focused)
    // Zakres to linie usługi dla wiersza z fokusem; jedno zdanie mówi, że odpowiedź wraca bez czytania.
    let scope = sessionScope("api-refactor", "northwind").flatMap(MultiplayerAgentRequestPane.scopeRows)
    #expect(scope.allSatisfy(a.texts.contains))
    #expect(a.texts.contains("its reply in that turn goes back to Nora"))
    #expect(a.keyWords == ["⌘↵ allow", "⌘⌫ decline", "esc later"])
    #expect(a.m.side == MPSide(text: "expires 10:00", tone: .dim))
    #expect(width(a.m) <= 50)
    // Otwarcie karty woła `seen` raz i czyta listę „who answers”.
    #expect(a.t.posts("inbox/\(r1)/seen").count == 1)
    #expect(a.t.gets("inbox/\(r1)/agents") == 1)
  }

  @Test func samEnterSpacjaIPrzytrzymanieNigdyNieZgadzajaSie() {
    let a = AgentHarness()
    a.open()
    a.advance(5_000)
    // Na każdym wierszu wykonawcy z gotowym wyborem: Enter, spacja i powtórzenie `⌘↵` przy przytrzymaniu nic.
    for _ in 0..<2 {
      a.enter(); a.space(); a.cmdEnter(isRepeat: true)
      #expect(a.allows.isEmpty)
      #expect(a.r?.step == .card)
      a.down()
      a.advance(5_000)
    }
    // Wiersz Codexa z projektem: tak samo.
    a.panel.perform(.openProject)
    a.enter()
    a.advance(5_000)
    #expect(a.r?.focus == .codex && a.r?.project == prjN)
    a.space(); a.enter()
    #expect(a.allows.isEmpty)
    #expect(a.r?.step == .card)
    // Dopiero `⌘↵` (albo klik w `allow`).
    a.cmdEnter()
    #expect(a.allows.count == 1)
  }

  @Test func zgodaDopieroSekundePoTymJakWyborStanalNaEkranie() {
    let a = AgentHarness()
    a.open()
    a.advance(500)
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    // Zmiana wykonawcy uzbraja od nowa.
    a.advance(600)
    a.down()
    a.advance(900)
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    a.advance(100)
    a.t.ok("GET inbox/\(r1)", card(state: "allowed", executor: ["kind": "claude-session", "session": "docs"]))
    a.cmdEnter()
    #expect(a.allows.count == 1)
    let body = a.allows.at(0)
    // Skrót karty i wybór dokładnie tego wiersza, którego zakres był widać.
    #expect(body["contentHash"] as? String == hash("T"))
    #expect(executor(body)["kind"] as? String == "claude-session" && executor(body)["sid"] as? String == sidB)
    #expect(Set(executor(body).keys) == ["kind", "sid"])
    #expect(Set(body.keys) == ["contentHash", "executor"])
    // Sukces dopiero po 200: karta mówi `allowed`, wybór zapamiętany dla tej osoby (bez trybu).
    #expect(a.m.state == "allowed" && a.m.brake?.help == "Cancel ⌘.")
    #expect(a.texts.contains("waiting for docs to be free"))
    #expect((a.memory.wartosci[MultiplayerPeopleLook.answererKey] as? [String: String])?[nora] == "session:\(sidB)")
  }

  /// Etap 1: po zgodzie, gdy blokada sesji trzyma prompt (`wait.reason` na karcie), ekran mówi która, pięcioma
  /// zdaniami, i że usługa próbuje 10 minut; bez `wait` (starsza usługa) zostaje dawne „waiting for … to be free”.
  @Test func powodCzekaniaPoZgodziePiecZdan() {
    let table: [(String, String)] = [("draft", "there’s unsent text in its prompt"), ("busy", "it’s working"), ("not-idle", "it’s working"),
                                     ("pending", "it’s waiting on a permission question"), ("rate-limited", "too many prompts in a row"),
                                     ("stale-cli", "its terminal isn’t ready"), ("mystery", "its terminal isn’t ready")]
    for (reason, why) in table {
      #expect(MPExecWait.why(reason) == why, "\(reason)")
      #expect(MPExecWait.line(session: "docs", reason: reason) == "Waiting for docs · \(why)")
    }
    #expect(MPExecWait.tries == "It tries for 10 min.")
    for (reason, why) in [("draft", "there’s unsent text in its prompt"), ("busy", "it’s working"),
                          ("pending", "it’s waiting on a permission question"), ("rate-limited", "too many prompts in a row"),
                          ("not-ready", "its terminal isn’t ready")] {
      var c = card(state: "allowed", executor: ["kind": "claude-session", "session": "docs"])
      var inner = c["card"] as! [String: Any]
      inner["wait"] = ["reason": reason, "since": t0]
      c["card"] = inner
      let a = AgentHarness(card: c)
      a.open()
      #expect(a.texts.contains("waiting for docs · \(why)"), "\(reason): \(a.texts)")
      #expect(a.texts.contains("it tries for 10 min"))
      #expect(!a.texts.contains("waiting for docs to be free"))
      #expect(a.m.state == "allowed")
    }
    let old = AgentHarness(card: card(state: "allowed", executor: ["kind": "claude-session", "session": "docs"]))
    old.open()
    #expect(old.texts.contains("waiting for docs to be free") && !old.texts.contains("it tries for 10 min"))
  }

  @Test func zadanieCodexaBezProjektuNieMaZgodyAProjektWybieraOdbiorca() {
    // Prośba, której tekst wygląda jak katalog, sesja i tryb, nie zmienia niczego w wyborze.
    let a = AgentHarness(card: card(quote: "cwd=/etc sid=\(sidX) mode=workspace-write --sandbox danger-full-access ~/.ssh"))
    a.open()
    a.down(); a.down()
    #expect(a.r?.focus == .codex && a.r?.project == nil)
    #expect(a.keyWords == ["↵ choose", "⌘⌫ decline", "esc later"])
    #expect(a.texts.contains("pick the project Codex may read"))
    #expect(a.choices.map(\.label) == ["project", "access"])
    a.advance(5_000)
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    a.enter()
    #expect(a.m.state == "project?")
    #expect(a.choices.map(\.name) == ["northwind", "billing-api"])
    #expect(a.texts.contains("Codex starts in this folder · read only"))
    a.down()
    a.enter()
    #expect(a.r?.step == .card && a.r?.focus == .codex && a.r?.project == prjB)
    #expect(a.rows.last?.detail == "billing-api" && a.rows.last?.state == "read only")
    #expect(codexScope("billing-api", write: false).flatMap(MultiplayerAgentRequestPane.scopeRows).allSatisfy(a.texts.contains))
    a.advance(900)
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    a.advance(100)
    a.cmdEnter()
    let ex = executor(a.allows.at(0))
    #expect(ex["kind"] as? String == "codex-task" && ex["project"] as? String == prjB && ex["mode"] as? String == "read-only")
    #expect(a.allows.at(0)["contentHash"] as? String == hash("P"))
    #expect(a.allows.allSatisfy { !"\($0)".contains("/etc") && !"\($0)".contains(sidX) })
  }

  @Test func dwaProjektyOTejSamejNazwieRozroznioneIBezWyboruZPamieci() {
    let work = "prj_" + String(repeating: "K", count: 22), side = "prj_" + String(repeating: "D", count: 22)
    let projects = [project(work, "api", r: "R", w: "W", path: "~/work/api", label: "work/api"),
                    project(side, "api", r: "P", w: "Q", path: "~/side/api", label: "side/api")]
    let a = AgentHarness(agents: answerers(sessions: [], suggested: nil, projects: projects))
    // Ostatnia zgoda dla Nory wskazała jeden z nich: przy powtórzonej nazwie projekt nie wybiera się sam.
    a.memory.set([nora: "codex:~/work/api"], forKey: MultiplayerPeopleLook.answererKey)
    a.open()
    #expect(a.r?.focus == .codex && a.r?.project == nil)
    #expect(a.texts.contains("pick the project Codex may read"))
    a.enter()
    #expect(a.m.state == "project?")
    // Nazwa folderu po lewej, ścieżka z `~` po prawej: dwa wiersze „api” różnią się katalogiem.
    #expect(a.choices.map(\.name) == ["api", "api"])
    #expect(a.choices.map(\.value) == ["~/work/api", "~/side/api"])
    a.down()
    a.enter()
    #expect(a.r?.project == side)
    // Wiersz Codexa, wiersz `project` i zakres mówią, który katalog.
    #expect(a.rows.last?.detail == "side/api")
    #expect(a.choices.first { $0.label == "project" }?.value == "side/api")
    #expect(a.texts.contains("a new Codex task in side/api answers this"))
    a.advance(1_000)
    a.cmdEnter()
    #expect(executor(a.allows.at(0))["project"] as? String == side)
    #expect(a.allows.at(0)["contentHash"] as? String == hash("P"))
    // Pamięć trzyma ścieżkę, nie samą nazwę.
    #expect((a.memory.wartosci[MultiplayerPeopleLook.answererKey] as? [String: String])?[nora] == "codex:~/side/api")
  }

  @Test func pamiecProjektuPoSciezceIDlugaSciezkaUcietaZLewej() {
    let p = { (id: String, name: String, path: String) in
      MultiplayerAnswerers.Project(id: id, name: name, path: path, label: name, modes: []) }
    let list = [p("a", "api", "~/work/api"), p("b", "web", "~/work/web")]
    #expect(MultiplayerAgentRequestPane.remembered("~/work/web", in: list) == "b")
    #expect(MultiplayerAgentRequestPane.remembered("web", in: list) == nil)
    #expect(MultiplayerAgentRequestPane.remembered("~/work/api", in: list + [p("c", "api", "~/side/api")]) == nil)
    let cut = MultiplayerAgentRequestPane.shortLeft("~/clients/northwind/services/billing-api", 22)
    #expect(cut.count == 22 && cut.hasPrefix("…") && cut.hasSuffix("/billing-api"))
  }

  @Test func zapisPlikowTylkoOsobnymGestemINieNaNastepnaKarte() {
    let a = AgentHarness(inbox: [row(r1), row(r2, delivered: t0 + 1)])
    a.open()
    a.down(); a.down()
    a.panel.perform(.openProject); a.enter()
    a.down(); a.down()
    #expect(a.r?.focus == .access)
    #expect(a.keyWords == ["↵ change", "⌘⌫ decline", "esc later"])
    a.advance(5_000)
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    a.enter()
    #expect(a.m.state == "access?")
    #expect(a.keyWords == ["↵ keep read only", "esc back"])
    // Spacja i Enter na wierszu zapisu nic nie zmieniają; zmienia tylko `⌘↵` (albo klik).
    a.down()
    #expect(a.keyWords == ["⌘↵ let it edit files", "esc back"])
    a.space(); a.enter()
    #expect(a.r?.write == false && a.r?.step == .access)
    // `⌘↵` dopiero sekundę po tym, jak wiersz zapisu stanął pod fokusem.
    a.cmdEnter()
    #expect(a.r?.write == false && a.r?.step == .access)
    a.advance(1_000)
    a.cmdEnter()
    #expect(a.r?.write == true && a.r?.step == .card && a.r?.focus == .codex)
    #expect(a.rows.last?.state == "can change files" && a.rows.last?.stateTone == .amber)
    #expect(a.m.lines.contains { if case let .text(s, .amber) = $0 { return s.hasPrefix("Codex can change files") } else { return false } })
    a.advance(900)
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    a.advance(100)
    a.cmdEnter()
    #expect(executor(a.allows.at(0))["mode"] as? String == "workspace-write")
    #expect(a.allows.at(0)["contentHash"] as? String == hash("W"))
    // Następna prośba tej osoby: projekt zapamiętany, tryb znów tylko do odczytu.
    a.t.ok("GET inbox/\(r2)", card(r2))
    a.t.ok("GET inbox/\(r2)/agents", answerers())
    a.t.ok("POST inbox/\(r2)/seen", ["ok": true])
    a.laters.forEach { $0.1() }
    #expect(a.r?.id == r2)
    #expect(a.r?.focus == .codex && a.r?.project == prjN && a.r?.write == false)
    #expect(MultiplayerAgentRequestPane.pick(a.r!)?.mode == "read-only")
  }

  @Test func dwaKlikniecaWWierszZapisuNieZmieniajaTrybu() {
    let a = AgentHarness()
    a.open()
    a.down(); a.down()
    a.panel.perform(.openProject); a.enter()
    a.down(); a.down()
    a.enter()
    #expect(a.m.state == "access?")
    a.advance(5_000)
    // Pierwszy klik w `can change files` stawia fokus; drugi (tuż po nim) nie wykonuje `⌘↵ let it edit files`.
    a.panel.focus(.choice("write"))
    #expect(a.keyWords == ["⌘↵ let it edit files", "esc back"])
    #expect(a.m.rowTapAction == nil)
    a.m.keys.first.map { a.panel.perform($0.action) }
    #expect(a.r?.write == false && a.r?.step == .access)
    // Klik w pozycję linii klawiszy albo `⌘↵` po przerwie zmienia tryb.
    a.advance(1_000)
    a.m.keys.first.map { a.panel.perform($0.action) }
    #expect(a.r?.write == true && a.r?.step == .card)
    // Na wierszu `read only` i w kroku `project?` drugi klik robi pierwszą pozycję (`↵`).
    a.panel.perform(.openAccess)
    a.panel.focus(.choice("read"))
    #expect(a.m.rowTapAction == .keepReadOnly)
    a.panel.perform(.back)
    a.panel.perform(.openProject)
    #expect(a.m.rowTapAction == .chooseProject(prjN))
  }

  @Test func zakresIdzieZaFokusemAZgodaTylkoPrzyZakresie() {
    let a = AgentHarness()
    a.open()
    for _ in 0..<4 {
      let p = MultiplayerAgentRequestPane.pick(a.r!)
      let hasAllow = a.m.keys.contains { $0.action == .allowAgent }
      // Na wierszach `project` i `access` `↵` zmienia wartość, a zgody nie ma (wraca na wierszu Codexa).
      let onRow = a.r?.focus == .project || a.r?.focus == .access
      #expect(hasAllow == (p != nil && !onRow))
      if let p {
        #expect(p.scope.flatMap(MultiplayerAgentRequestPane.scopeRows).allSatisfy(a.texts.contains))
        #expect(a.texts.contains { $0.contains("goes back to Nora") })
        if !onRow { #expect(a.m.keys.first { $0.action == .allowAgent }?.stroke == .cmdEnter) }
      }
      a.down()
      if a.r?.focus == .codex, a.r?.project == nil { a.panel.perform(.openProject); a.enter() }
    }
    // Nigdzie na karcie zgoda nie jest przypięta do Entera ani spacji.
    #expect(!a.m.keys.contains { $0.action == .allowAgent && $0.stroke != .cmdEnter })
  }

  @Test func bezCodexaIBezSesjiJasnaOdmowaBezZgody() {
    let none = AgentHarness(agents: answerers(sessions: [], suggested: nil, installed: false))
    none.open()
    #expect(none.rows.map(\.state) == ["not installed"] && none.rows[0].dimmed)
    #expect(none.texts.contains("no Claude Code session is open here"))
    #expect(none.texts.contains("Codex isn’t installed on this Mac"))
    #expect(none.keyWords == ["⌘⌫ decline", "esc later"])
    none.advance(5_000); none.cmdEnter()
    #expect(none.allows.isEmpty)

    let a = AgentHarness(agents: answerers(installed: false))
    a.open()
    a.down(); a.down()
    #expect(a.r?.focus == .codex)
    #expect(a.texts.contains("Codex isn’t installed on this Mac"))
    #expect(a.keyWords == ["⌘⌫ decline", "esc later"])
    // Usługa odmawia przy zgodzie (binarka zniknęła): linia i `decline` obok niej.
    let b = AgentHarness()
    b.open(); b.down(); b.down(); b.panel.perform(.openProject); b.enter()
    b.t.refuse("POST inbox/\(r1)/allow", 409, "no-codex")
    b.advance(1_000); b.cmdEnter()
    #expect(b.m.sentence?.text == "Codex isn’t installed on this Mac")
    #expect(b.visible.contains("⌘⌫ decline"))
    #expect(b.m.state == "asks your agent")
  }

  @Test func odmowaZawszeWypisanaIKlikalnaZPowodem() {
    let a = AgentHarness()
    a.open()
    #expect(a.m.keys.contains { $0.action == .armDecline && $0.keeps })
    // Obok czerwonej i bursztynowej linii `decline` zostaje widoczne.
    a.t.refuse("POST inbox/\(r1)/allow", 503, "not-saved")
    a.advance(1_000); a.cmdEnter()
    #expect(a.m.sentence?.tone == .red && a.visible.contains("⌘⌫ decline"))
    a.t.refuse("POST inbox/\(r1)/allow", 409, "content-changed")
    a.cmdEnter()
    #expect(a.m.sentence?.tone == .amber && a.visible.contains("⌘⌫ decline"))
    a.cmdDelete()
    #expect(a.m.state == "decline?")
    #expect(a.panel.textFieldFocused)
    a.keys("busy until friday")
    a.enter()
    #expect(a.t.posts("inbox/\(r1)/decline").first?["reason"] as? String == "busy until friday")
    a.cardNow(card(state: "declined", decline: "busy until friday", decided: t0 + 60_000, reason: "declined"))
    #expect(a.m.state == "declined · 8:01")
    #expect(a.texts.contains("✗ busy until friday"))
    #expect(a.allows.isEmpty == false)
  }

  @Test func zgodaNiezapisanaZostawiaKarteIRetryTenSamWybor() {
    let a = AgentHarness()
    a.open()
    a.t.refuse("POST inbox/\(r1)/allow", 503, "not-saved")
    a.advance(1_000); a.cmdEnter()
    #expect(a.m.sentence?.text == "not saved · nothing ran" && a.m.sentence?.tone == .red)
    #expect(a.visible.first == "⌘R retry")
    #expect(a.m.state == "asks your agent")
    #expect(!a.texts.contains { $0.contains("allowed") })
    a.cmdR()
    #expect(a.allows.count == 2)
    #expect(a.allows.at(1)["contentHash"] as? String == a.allows.at(0)["contentHash"] as? String)
    // Ruch fokusu zdejmuje `retry`: zgoda z innego wiersza nie wraca nawykiem.
    a.down()
    a.cmdR()
    #expect(a.allows.count == 2)
  }

  @Test func zgodaPrzyPrzyjmowaniuWylaczonymPozaEkranemNicNieUruchamiaIZdejmujeKarte() {
    let a = AgentHarness()
    a.open()
    #expect(MultiplayerAgentRequestPane.refusalText(status: 409, code: "not-accepting", name: "Nora")?.0
      == "requests from people are off · nothing ran")
    // Przyjmowanie wyłączone gdzie indziej, zanim panel odczytał status: usługa odmawia, świeży status zdejmuje kartę.
    a.t.ok("GET status", status(accept: false))
    a.t.refuse("POST inbox/\(r1)/allow", 409, "not-accepting")
    a.advance(1_000); a.cmdEnter()
    #expect(a.allows.count == 1)
    #expect(a.r == nil && !a.texts.contains(quoteDefault))
    #expect(a.texts.contains("1 request waits · turn on to see it"))
  }

  @Test func trybZadaniaBezKartyNieJestOdczytem() {
    let a = AgentHarness(card: card(state: "working", executor: ["kind": "codex-task", "project": "northwind", "mode": NSNull()]))
    a.open()
    #expect(a.texts.contains("access not known") && !a.texts.contains("access read only"))
    a.cardNow(card(state: "working", executor: ["kind": "codex-task", "project": "northwind", "mode": "workspace-write"]))
    #expect(a.texts.contains("access can change files"))
  }

  /// „who answers”: tytuł sesji i projekt w dwóch kolumnach (usługa podaje tytuł bez projektu z przodu, projekt
  /// osobno); starsza usługa z „<projekt> · <tytuł>” daje ten sam wiersz. Kolumny mieszczą się w swoich szerokościach
  /// (18 i 16 znaków), dłuższe kończą się wielokropkiem; dwie sesje jednego projektu różnią się tytułem.
  @Test func tytulIProjektWOsobnychKolumnach() {
    let a = AgentHarness(agents: answerers(sessions: [
      session(sidA, "Terminal 2", "northwind", h: "S"),
      session(sidB, "northwind · fix the login redirect loop", "northwind", idle: false, h: "T"),
      session(sidX, "Handbook · terminal", "a-very-long-project-folder-name", h: "X"),
    ]))
    a.open()
    let rows = a.rows.filter { $0.id != MultiplayerAgentRequestPane.codexRow }
    #expect(rows.map(\.name) == ["Terminal 2", "fix the login red…", "Handbook · termin…"])
    #expect(rows.map(\.detail) == ["northwind", "northwind", "a-very-long-pro…"])
    #expect(rows.allSatisfy { $0.name.count <= MultiplayerAgentRequestPane.titleChars })
    #expect(rows.allSatisfy { $0.detail.count <= MultiplayerAgentRequestPane.projectChars })
    #expect(!rows.contains { $0.name.lowercased().hasPrefix("northwind") }, "projekt nigdy przed tytułem")
    // Czysta reguła: przedrostek znika tylko, gdy to projekt tej sesji.
    #expect(MultiplayerAgentRequestPane.sessionTitle("API · notes", project: "api") == "notes")
    #expect(MultiplayerAgentRequestPane.sessionTitle("docs · notes", project: "api") == "docs · notes")
    #expect(MultiplayerAgentRequestPane.sessionTitle("api · ", project: "api") == "api ·")
    #expect(MultiplayerAgentRequestPane.sessionTitle("Terminal 2", project: nil) == "Terminal 2")
  }

  @Test func sesjaBezStanuNieJestIdle() {
    var s = session(sidA, "api-refactor", "northwind", h: "S")
    s.removeValue(forKey: "idle")
    let a = AgentHarness(agents: answerers(sessions: [s]))
    a.open()
    #expect(a.rows.first?.name == "api-refactor")
    #expect(a.rows.first?.state == "unknown" && a.rows.first?.sign == .dot(.working))
  }

  @Test func stopMowiStoppedDopieroPoPotwierdzeniuZKarty() {
    let working = card(state: "working", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only", "session": NSNull()])
    let a = AgentHarness(card: working)
    a.open()
    #expect(a.m.state == "working" && a.m.stateDot)
    #expect(a.m.brake == MPBrake(enabled: true, help: "Stop ⌘.", action: .stopWork))
    #expect(a.texts.contains("answers new Codex task") && a.texts.contains("access read only"))
    #expect(a.keyWords == ["esc back"])
    // Usługa jeszcze nie odpowiedziała: `stopping`, ikona nieczynna, nigdy `stopped`.
    a.t.held = ["POST inbox/\(r1)/stop"]
    a.cmdPeriod()
    #expect(a.t.posts("inbox/\(r1)/stop").count == 1)
    #expect(a.m.state == "stopping" && a.m.brake?.enabled == false)
    a.cmdPeriod()
    #expect(a.t.posts("inbox/\(r1)/stop").count == 1)
    // Odpowiedź 200 nie zmienia słowa; mówi karta.
    a.t.ok("GET inbox/\(r1)", card(state: "declined", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"], stop: "requested", reason: "stop-unconfirmed"))
    a.t.release()
    #expect(a.m.state == "stopping")
    a.cardNow(card(state: "declined", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"], stop: "failed", reason: "stop-unconfirmed"))
    #expect(a.m.state == "stop not confirmed" && a.m.brake == nil)
    #expect(!a.m.state.contains("stopped") && !a.texts.contains { $0.contains("stopped by") })
    a.cardNow(card(state: "declined", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"], decided: t0 + 5 * 60_000, stop: "confirmed", reason: "stopped"))
    #expect(a.m.state == "stopped · 8:05")
    #expect(a.texts.contains("■ stopped by you · the Codex task ended"))
  }

  @Test func stopNiezapisanyMowiToWprostIRetry() {
    let a = AgentHarness(card: card(state: "working", executor: ["kind": "claude-session", "session": "api-refactor"]))
    a.open()
    a.t.refuse("POST inbox/\(r1)/stop", 503, "not-saved")
    a.m.brake.map { a.panel.perform($0.action) }
    #expect(a.m.sentence?.tone == .red && a.visible.first == "⌘R retry")
    #expect(a.m.state == "stopping")
    a.t.ok("POST inbox/\(r1)/stop", ["ok": true, "state": "declined", "interrupted": null()])
    a.cmdR()
    #expect(a.t.posts("inbox/\(r1)/stop").count == 2)
  }

  @Test func stopNiezapisanyNieMowiCoWidziNora() {
    let ex: [String: Any] = ["kind": "claude-session", "session": "api-refactor"]
    let a = AgentHarness(card: card(state: "working", executor: ex))
    a.open()
    // ⌘. → 503 not-saved: zatrzymanie potwierdzone, ale niezapisane; Nora do zapisu czyta zadanie jak na dysku.
    a.t.refuse("POST inbox/\(r1)/stop", 503, "not-saved")
    a.t.ok("GET inbox/\(r1)", card(state: "declined", executor: ex, decided: t0, declineSaved: false, stop: "confirmed", reason: "stopped"))
    a.cmdPeriod()
    #expect(a.t.posts("inbox/\(r1)/stop").count == 1)
    #expect(a.m.state == "stopped · 8:00")
    #expect(a.texts.contains("■ stopped by you · api-refactor took Esc"))
    #expect(!a.texts.contains { $0.contains("sees stopped") })
    #expect(a.texts.contains("not saved · Nora still sees it working"))
    #expect(a.texts.filter { $0.hasPrefix("not saved") }.count == 1)
    #expect(a.m.sentence?.text == "the stop isn’t saved yet" && a.m.sentence?.tone == .red && a.visible.first == "⌘R retry")
    // `retry` zapisuje: karta bez `declineSaved` mówi, co widzi Nora.
    a.t.ok("POST inbox/\(r1)/stop", ["ok": true, "state": "declined", "interrupted": null()])
    a.t.ok("GET inbox/\(r1)", card(state: "declined", executor: ex, decided: t0, stop: "confirmed", reason: "stopped"))
    a.cmdR()
    #expect(a.t.posts("inbox/\(r1)/stop").count == 2)
    #expect(a.texts.contains("nothing went back · Nora sees stopped"))
    #expect(!a.texts.contains { $0.hasPrefix("not saved") })
    // Niepotwierdzone i niezapisane: też nic o tym, co Nora widzi po zatrzymaniu.
    a.cardNow(card(state: "declined", executor: ex, decided: t0, declineSaved: false, stop: "failed", reason: "stop-unconfirmed"))
    #expect(a.m.state == "stop not confirmed")
    #expect(a.texts.contains("not saved · Nora still sees it working") && !a.texts.contains { $0.contains("sees not stopped") })
    a.cardNow(card(state: "declined", executor: ex, decided: t0, stop: "failed", reason: "stop-unconfirmed"))
    #expect(a.texts.contains("nothing goes back · Nora sees not stopped"))
  }

  @Test func stoppedTylkoZPolaStopKarty() {
    // Karta bez pola `stop` nie potwierdza zatrzymania, nawet z powodem `stopped`, i nie mówi, co widzi Nora.
    let a = AgentHarness(card: card(state: "declined", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"],
                                    decided: t0, reason: "stopped"))
    a.open()
    #expect(a.m.state == "stop not confirmed")
    #expect(!a.texts.contains { $0.contains("stopped by") || $0.contains(" sees ") })
    #expect(a.texts.contains("nothing goes back"))
  }

  @Test func wynikNiezapisanyNieMowiCoWidziNora() {
    // Karta z `declineSaved:false` w każdym stanie: żadnego „saved · Nora sees …” ani „Nora sees …”.
    let ex: [String: Any] = ["kind": "codex-task", "project": "northwind", "mode": "read-only"]
    for c in [card(state: "declined", decline: "busy", decided: t0, declineSaved: false, reason: "declined"),
              card(state: "declined", decided: t0, declineSaved: false, reason: "declined"),
              card(state: "failed", executor: ex, decided: t0, declineSaved: false, reason: "timeout"),
              card(state: "expired", remaining: 0, declineSaved: false)] {
      let a = AgentHarness(card: c)
      a.open()
      #expect(!a.texts.contains { $0.contains(" sees ") })
      #expect(a.texts.contains("not saved · Nora doesn’t see it yet"))
    }
    let saved = AgentHarness(card: card(state: "declined", decided: t0, reason: "declined"))
    saved.open()
    #expect(saved.texts.contains("saved · Nora sees declined"))
  }

  @Test func stopBezOdpowiedziUslugiOddajeHamulec() {
    let a = AgentHarness(card: card(state: "working", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"]))
    a.open()
    a.t.replies["POST inbox/\(r1)/stop"] = (.failed, nil)
    a.cmdPeriod()
    #expect(a.m.state == "working" && a.m.brake?.enabled == true)
    #expect(a.m.sentence?.text == "the service didn’t answer · try again")
    a.cmdPeriod()
    #expect(a.t.posts("inbox/\(r1)/stop").count == 2)
  }

  @Test func odpowiedzJestDanymiAKropkaKtoSkonczylZostajeZielona() {
    let text = "use /v2/refunds\u{1B}[31m now\u{202E}x\u{200B}y [link](https://example.test)"
    let a = AgentHarness(card: card(state: "answered", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"], answer: ["text": text, "truncated": true, "masked": 2], decided: t0 + 7 * 60_000))
    a.open()
    #expect(a.m.state == "answered · 8:07")
    let shown = a.texts.first { $0.hasPrefix("✓") } ?? ""
    #expect(!shown.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x202E || $0.value == 0x200B })
    #expect(shown.contains("[link](https://example.test)"))
    #expect(a.texts.contains("2 values were masked before they left"))
    #expect(a.texts.contains("cut at 16,000 characters"))
    // „went back” dopiero, gdy Nora odpowiedź odebrała; wstrzymana nigdy tak nie brzmi.
    #expect(a.texts.contains("ready for Nora · Codex in northwind") && !a.texts.contains { $0.hasPrefix("went back") })
    let answered = card(state: "answered", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"],
                        answer: ["text": text, "truncated": true, "masked": 2], decided: t0 + 7 * 60_000)
    a.cardNow(with(answered, ["answerReadAt": t0 + 8 * 60_000]))
    #expect(a.texts.contains("went back to Nora · Codex in northwind"))
    a.cardNow(with(answered, ["withheld": "key-changed"]))
    #expect(a.texts.contains("withheld · Nora won’t get it") && !a.texts.contains { $0.hasPrefix("went back") || $0.hasPrefix("ready for") })
    #expect(a.rows.first?.sign == .dot(.done))
    #expect(a.keyWords == ["⌘C copy answer", "esc back"])
    a.panel.press(.cmdC)
    #expect(a.copied.first.map { !$0.unicodeScalars.contains { $0.value == 0x1B } } == true)
  }

  @Test func wynikiBezOdpowiedzi() {
    let ex: [String: Any] = ["kind": "claude-session", "session": "api-refactor"]
    let f = AgentHarness(card: card(state: "failed", executor: ex, decided: t0, reason: "agent-unavailable"))
    f.open()
    #expect(f.m.state == "failed · 8:00" && f.m.stateTone == .red)
    #expect(f.texts.contains("api-refactor was never free · nothing typed"))
    #expect(f.texts.contains("nothing went back · Nora sees failed"))
    let e = AgentHarness(card: card(state: "expired"))
    e.open()
    #expect(e.m.state == "expired" && e.texts.contains("nothing ran · Nora sees expired"))
    let w = AgentHarness(card: card(remaining: 1_000))
    w.open()
    w.advance(1_500)
    #expect(w.m.state == "expired")
    w.cmdEnter()
    #expect(w.allows.isEmpty)
    let c = AgentHarness(card: card(state: "canceled", executor: ["kind": "codex-task", "project": "northwind", "mode": "read-only"], decided: t0, stop: "failed"))
    c.open()
    #expect(c.m.state == "canceled · 8:00")
    #expect(c.texts.contains("a Codex process may still run here"))
    #expect(MultiplayerAgentRequestPane.failedText("timeout", session: nil) == "stopped at its time limit · no answer")
  }

  @Test func sesjaKtoraZniknelaOddajeFokusPodpowiedzi() {
    let a = AgentHarness()
    a.open()
    a.down()
    #expect(a.r?.focus == .session(sidB))
    a.t.ok("GET inbox/\(r1)/agents", answerers(sessions: [session(sidA, "api-refactor", "northwind", h: "S")]))
    a.panel.poll()
    #expect(a.r?.focus == .session(sidA))
    a.t.refuse("POST inbox/\(r1)/allow", 404, "unknown-session")
    a.advance(1_000); a.cmdEnter()
    #expect(a.m.sentence?.text == "that session is gone · choose again")
  }

  // MARK: strażnicy: wyłączone przyjmowanie, wyłączony Multiplayer

  @Test func przyWylaczonymPrzyjmowaniuNicOdOsoby() {
    let a = AgentHarness(st: status(accept: false))
    a.open()
    #expect(a.r == nil)
    #expect(a.t.gets("inbox/\(r1)") == 0 && a.t.gets("inbox/\(r1)/agents") == 0)
    #expect(a.texts.contains("1 request waits · turn on to see it"))
    let b = AgentHarness()
    b.open()
    #expect(b.r != nil)
    b.t.ok("GET status", status(accept: false))
    b.panel.poll()
    #expect(b.r == nil && b.m.title == "Multiplayer")
    let reads = b.t.gets("inbox/\(r1)/agents")
    b.panel.poll()
    #expect(b.t.gets("inbox/\(r1)/agents") == reads)
  }

  @Test func wylaczonyMultiplayerPozaPanelemZdejmujeKarteICytat() {
    let a = AgentHarness()
    a.open()
    #expect(a.r != nil && a.texts.contains(quoteDefault) && !a.rows.isEmpty)
    _ = a.h.vault.disable()
    // Odczyt co 2 s nie dotyka pęku kluczy: wyłączenie poza panelem widać po następnym odczycie pęku (gest).
    a.panel.poll()
    a.panel.perform(.checkAgain)
    #expect(a.r == nil)
    #expect(a.m.title == "Multiplayer")
    #expect(!a.texts.contains(quoteDefault))
    #expect(a.rows.isEmpty && !a.m.lines.contains(.title("who answers", right: "", tone: .tx2, focus: nil)))
    #expect(!a.texts.contains { $0.contains("goes back to Nora") })
  }

  @Test func zgodaPoWylaczeniuMultiplayeraPozaPanelemNiczegoNieWysyla() {
    let a = AgentHarness()
    a.open()
    a.advance(5_000)
    _ = a.h.vault.disable()
    // Przed odczytem co 2 s: `⌘↵` najpierw czyta sejf i zdejmuje kartę, zgoda nie wychodzi.
    a.cmdEnter()
    #expect(a.allows.isEmpty)
    #expect(a.r == nil && !a.texts.contains(quoteDefault))
  }

  @Test func modelPrzyWylaczonymMultiplayerzeNieRysujeKarty() {
    let a = AgentHarness()
    a.open()
    var i = a.panel.input
    #expect(i.agent != nil)
    i.disablePending = true
    let m = MultiplayerPanel.model(i, zone: TimeZone(identifier: "UTC")!)
    #expect(m.title == "Multiplayer")
    #expect(!m.lines.contains { if case let .quote(s, _) = $0 { return s == quoteDefault } else { return false } })
  }

  @Test func wierszOsobyPokazujeProsbeIOtwieraKarte() {
    let a = AgentHarness()
    a.on()
    a.panel.focus(.person(nora))
    let row = a.m.lines.compactMap { if case let .person(r) = $0 { return r } else { return nil } }.first
    #expect(row?.state == "asks your agent · 10:00" && row?.tone == .amber)
    #expect(a.keyWords == ["↵ review", "⇥ ask", "space pause", "⌘⌫ remove"])
    #expect(width(a.m) <= 50)
    a.enter()
    #expect(a.r?.id == r1 && a.m.state == "asks your agent")
    a.esc()
    #expect(a.r == nil && a.panel.input.focus == .person(nora))
  }

  @Test func znakIPowiadomienieJakDlaPytaniaIWycofanie() {
    let t = FakeMPBodyTransport()
    t.ok("GET status", status())
    t.ok("GET peers", ["ok": true, "peers": [peer()]])
    t.ok("GET inbox", ["ok": true, "inbox": [row(r1), row(r2, delivered: t0 + 1, kind: "ask-person")]])
    let n = SpyNotifier()
    let w = MultiplayerInboxWatch(client: MultiplayerClient(transport: t), notifier: n, isOn: { true })
    w.tick()
    #expect(w.band?.count == 2 && w.band?.questionId == r1)
    #expect(n.posted.count == 1)
    #expect(n.posted.first?.title == "Nora asks your agent")
    #expect(n.posted.first?.body == "Open modularOS to allow or decline · expires in 10 min")
    #expect(!(n.posted.first?.body.contains("endpoint") ?? true))
    // Prośba przestała czekać (zgoda): powiadomienie zdjęte.
    t.ok("GET inbox", ["ok": true, "inbox": [row(r1, state: "allowed", remaining: 0)]])
    w.tick()
    #expect(n.withdrawn.contains(r1) && w.band == nil)
    // Przy wyłączonym przyjmowaniu nic: ani znaku, ani powiadomienia.
    let t2 = FakeMPBodyTransport()
    t2.ok("GET status", status(accept: false))
    t2.ok("GET peers", ["ok": true, "peers": [peer()]])
    t2.ok("GET inbox", ["ok": true, "inbox": [row(r1)]])
    let n2 = SpyNotifier()
    let w2 = MultiplayerInboxWatch(client: MultiplayerClient(transport: t2), notifier: n2, isOn: { true })
    w2.tick()
    #expect(w2.band == nil && n2.posted.isEmpty)
    // Wyłączony Multiplayer: nic nie jest czytane.
    let t3 = FakeMPBodyTransport()
    let w3 = MultiplayerInboxWatch(client: MultiplayerClient(transport: t3), notifier: n2, isOn: { false })
    w3.tick()
    #expect(t3.calls.isEmpty && w3.band == nil)
  }

  @Test func klawiszCmdKropkaToHamulec() {
    #expect(MPKeyRoute.of(MPKeyEvent.from(key: ".", characters: ".", command: true), textField: false) == .press(.cmdPeriod))
    #expect(MPKeyRoute.of(MPKeyEvent.from(key: ".", characters: ".", command: true, isRepeat: true), textField: false) == .swallow)
  }

  @Test func zakresLamanyWKolumnieBezUtratyTresci() {
    for s in codexScope("a-very-long-project-name-that-goes-on", write: false) + sessionScope("api-refactor", "northwind") {
      let rows = MultiplayerAgentRequestPane.scopeRows(s)
      #expect(rows.allSatisfy { $0.count <= 44 })
      let words = { (x: String) in x.replacingOccurrences(of: "·", with: " ").replacingOccurrences(of: ".", with: " ")
        .replacingOccurrences(of: "'", with: "’").lowercased().split(separator: " ") }
      #expect(words(rows.joined(separator: " ")) == words(s))
    }
  }
}

// MARK: - karta prośby pod wcięciem

/// Karta otwarta tak, jak otwiera ją klik w sowę albo w powiadomienie: panel bez odświeżenia stanu, potem `openQuestion`.
private func notch(_ a: AgentHarness, _ id: String = r1) {
  a.h.hello(); a.panel.opened(); a.panel.perform(.turnOn); a.panel.closed()
  a.panel.opened(refresh: false)
  a.panel.openQuestion(id)
}

/// Zdanie wiersza agenta we wcięciu po nazwie (to, co wcięcie już pokazuje).
private let widget: (String) -> String? = { $0 == "api-refactor" ? "Editing refunds.ts" : nil }

@Suite struct RightRequestCardTests {
  @Test func kartaMowiKtoProsiPytaniePropozycjaIZakresZUslugi() {
    let a = AgentHarness()
    notch(a)
    #expect(a.panel.questionCardStands)
    #expect(a.panel.questionModel(notch: 330) == nil)
    let c = a.panel.requestCard(doing: widget)!
    #expect(c.phase == .pending && c.name == "Nora" && c.time == "now")
    #expect(c.question == quoteDefault)
    // Propozycja = sesja pod fokusem ekranu zgody (podpowiedź usługi), zdanie = wiersz agenta we wcięciu.
    #expect(c.answerFrom == "api-refactor" && c.doing == "Editing refunds.ts")
    // Zakres zgody: dokładnie linie usługi dla tej propozycji (te same, które obejmuje skrót zgody).
    #expect(c.scope == sessionScope("api-refactor", "northwind"))
    // Lista „Choose another”: tylko sesje Claude Code dopuszczone przez usługę.
    #expect(c.choices.map(\.name) == ["api-refactor", "docs"] && c.choices[0].selected)
    #expect(c.canDecline && !c.canAllow && c.allowSoon)
    #expect(c.expires == "expires 10:00")
    a.advance(1_000)
    #expect(a.panel.requestCard(doing: widget)!.canAllow)
  }

  @Test func zdanieOSesjiNicPonadWierszAgentaWeWcieciu() {
    let a = AgentHarness()
    notch(a)
    // Bez wiersza agenta (nazwa nieznana albo niejednoznaczna) zostaje stan i projekt z listy usługi.
    #expect(a.panel.requestCard()!.doing == "Idle · in northwind")
    a.panel.focus(.answerer(sidB))
    #expect(a.panel.requestCard()!.doing == "Working · in handbook")
    // Karta nie niesie tekstu sesji: jej pola to imię, pytanie, nazwy sesji, projekt, zdanie wiersza i zakres usługi.
    let c = a.panel.requestCard(doing: { _ in "Editing x.ts" })!
    #expect(c.doing == "Editing x.ts")
  }

  /// Zdanie o sesji na karcie to dokładnie to, co wcięcie rysuje w wierszu tego agenta, w każdej gałęzi stanu wiersza.
  @Test func zdanieOSesjiToZdanieWierszaWeWcieciu() {
    func agent(_ group: String, now: String = "Editing pricing-page.ts", question: String = "", current: String? = nil) -> WidgetAgent {
      var a = WidgetAgent(id: "s1", name: "api-refactor", group: group, lastActive: t0, inPlugin: true)
      a.report = WidgetReport(now: now, question: question)
      if let current { a.tasks = WidgetTasks(done: 2, total: 4, current: current) }
      return a
    }
    /// Pełny tekst linii wcięcia dla tego agenta (prawdziwe `WidgetLines.body`, przed dopasowaniem do szerokości).
    func wing(_ a: WidgetAgent) -> String? {
      var snap = AgentsSnapshot(now: t0, agents: [a])
      snap.mine = WidgetMine(visible: [a.id], others: [])
      let b = WidgetLines.body(model: WidgetModel(snapshot: snap), interaction: WidgetInteraction(), link: .up, follow: nil,
                               r3: WidgetR3Context(), keepOpen: false)
      guard let l = b.line(a.id) else { return nil }
      return l.progress?.text ?? l.full ?? l.sentence
    }
    let done = agent("done")
    let waiting = agent("needs", question: "Ship the annual toggle now?")
    let working = agent("working")
    let tasks = agent("working", current: "Wire the toggle")
    let idle = agent("idle")
    for a in [done, waiting, working, tasks, idle] {
      #expect(RightRequest.doing("api-refactor", agents: [a], now: t0) == wing(a), "\(a.group)")
    }
    // Czekający mówi najpierw swoje pytanie, pracujący z zadaniami mówi postęp (nie to, co robił przed nim).
    #expect(RightRequest.doing("api-refactor", agents: [waiting])?.contains("Ship the annual toggle") == true)
    #expect(RightRequest.doing("api-refactor", agents: [tasks]) == "2 of 4 tasks")
    // Nazwa przy dwóch agentach nie daje zdania (karta mówi wtedy stan i projekt z listy usługi).
    var twin = working
    twin.id = "s2"
    #expect(RightRequest.doing("api-refactor", agents: [working, twin]) == nil)
    // Karta na prawdziwym panelu: to samo zdanie.
    let a = AgentHarness()
    notch(a)
    #expect(a.panel.requestCard(doing: { RightRequest.doing($0, agents: [waiting]) })!.doing == wing(waiting))
  }

  @Test func nicNieWychodziIAgentNieOdpowiadaPrzedKliknieciemAllow() {
    let a = AgentHarness()
    notch(a)
    let run = { (x: MPAction) in _ = a.panel.requestRun(x) }
    a.advance(5_000)
    // Otwarcie, czytanie, rozwinięcie listy i wybór sesji: jedyne wywołanie zapisu to `seen`.
    a.panel.focus(.answerer(sidB))
    a.panel.focus(.answerer(sidA))
    #expect(a.t.calls.filter { $0.method == "POST" }.map(\.path) == ["inbox/\(r1)/seen"])
    // Klawisze okna (Enter, spacja, powtórzenie ⌘↵) nie zgadzają się; „Allow” tuż po zmianie wyboru też nie.
    _ = a.panel.questionKey(MPKeyEvent.window(ignoring: "\r", characters: "\r", command: false, shift: false, isRepeat: false)!)
    _ = a.panel.questionKey(MPKeyEvent.window(ignoring: " ", characters: " ", command: false, shift: false, isRepeat: false)!)
    _ = a.panel.questionKey(MPKeyEvent.window(ignoring: "\r", characters: "\r", command: true, shift: false, isRepeat: true)!)
    run(.allowAgent)
    #expect(a.allows.isEmpty)
    #expect(!a.panel.requestCard()!.canAllow)
    // Akcje spoza linii klawiszy ekranu zgody nic nie robią.
    run(.allowChanges); run(.sendDecline); run(.stopWork)
    #expect(a.allows.isEmpty && a.t.posts("inbox/\(r1)/decline").isEmpty && a.t.posts("inbox/\(r1)/stop").isEmpty)
    a.advance(1_000)
    a.t.ok("GET inbox/\(r1)", card(state: "allowed", executor: ["kind": "claude-session", "session": "api-refactor"]))
    run(.allowAgent)
    // Jedna zgoda, ta sama co w Ustawieniach: skrót i wybór dokładnie pokazanej propozycji.
    #expect(a.allows.count == 1)
    #expect(a.allows.at(0)["contentHash"] as? String == hash("S"))
    #expect(executor(a.allows.at(0))["sid"] as? String == sidA && executor(a.allows.at(0))["kind"] as? String == "claude-session")
    #expect(Set(a.allows.at(0).keys) == ["contentHash", "executor"])
    let c = a.panel.requestCard()!
    #expect(c.phase == .answering && c.status == "api-refactor will answer when it is free" && c.canStop)
    // Drugi klik po zgodzie nic nie wysyła.
    run(.allowAgent)
    #expect(a.allows.count == 1)
  }

  @Test func klawiszeKartyNieZatwierdzajaCodexaAniNiewidocznychKrokow() {
    let key = { (c: Character, cmd: Bool) in MPKeyEvent.from(key: c, characters: String(c), command: cmd) }
    // Zapamiętany Codex dla Nory: fokus stoi na Codexie z wybranym projektem, karta rysuje tylko sesje i nieczynne Allow.
    let a = AgentHarness()
    a.memory.set([nora: "codex:~/code/northwind"], forKey: MultiplayerPeopleLook.answererKey)
    notch(a)
    #expect(a.r?.focus == .codex && a.r?.project == prjN)
    #expect(a.m.keys.contains { $0.action == .allowAgent })
    a.advance(5_000)
    #expect(!a.panel.requestCard()!.canAllow)
    _ = a.panel.questionKey(key("\r", true))
    #expect(a.allows.isEmpty)
    // Strzałki chodzą tylko po wierszach sesji (wiersza Codexa karta nie rysuje).
    _ = a.panel.questionKey(key("\u{F701}", false))
    #expect(a.r?.focus == .session(sidA))
    _ = a.panel.questionKey(key("\u{F701}", false)); _ = a.panel.questionKey(key("\u{F701}", false))
    #expect(a.r?.focus == .session(sidB))
    // Akcje kroków Codexa nie przechodzą także przez przyciski karty.
    for x: MPAction in [.openProject, .openAccess, .allowChanges, .chooseProject(prjN), .keepReadOnly] { _ = a.panel.requestRun(x) }
    #expect(a.r?.step == .card && a.allows.isEmpty)
    // Po wyborze sesji i przerwie `⌘↵` zgadza się dokładnie tak jak „Allow”.
    a.advance(1_000)
    #expect(a.panel.requestCard()!.canAllow)
    _ = a.panel.questionKey(key("\r", true))
    #expect(a.allows.count == 1 && executor(a.allows.at(0))["kind"] as? String == "claude-session")

    // Bez sugerowanej sesji: fokus na Codexie bez projektu, `↵` (w Ustawieniach „choose”) nie otwiera kroku projektu,
    // którego karta nie rysuje; `⌘↵` nic nie wysyła.
    let b = AgentHarness(agents: answerers(suggested: nil))
    notch(b)
    #expect(b.r?.focus == .codex && b.r?.project == nil)
    #expect(b.m.keys.contains { $0.stroke == .enter && $0.action == .openProject })
    b.advance(5_000)
    _ = b.panel.questionKey(key("\r", false))
    #expect(b.r?.step == .card)
    _ = b.panel.questionKey(key("\r", true))
    #expect(b.r?.step == .card && b.allows.isEmpty)
  }

  @Test func chooseAnotherZmieniaPropozycjeIUzbrajaZgodeOdNowa() {
    let a = AgentHarness()
    notch(a)
    a.advance(2_000)
    a.panel.focus(.answerer(sidB))
    var c = a.panel.requestCard(doing: widget)!
    #expect(c.answerFrom == "docs" && c.choices.first { $0.selected }?.sid == sidB)
    #expect(c.scope == sessionScope("docs", "handbook"))
    _ = a.panel.requestRun(.allowAgent)
    #expect(a.allows.isEmpty)
    a.advance(1_000)
    c = a.panel.requestCard(doing: widget)!
    #expect(c.canAllow)
    _ = a.panel.requestRun(.allowAgent)
    #expect(a.allows.count == 1 && executor(a.allows.at(0))["sid"] as? String == sidB)
    #expect(a.allows.at(0)["contentHash"] as? String == hash("T"))
  }

  @Test func declineIdzieDrogaOdmowyZUstawien() {
    let a = AgentHarness()
    notch(a)
    _ = a.panel.requestRun(.armDecline)
    #expect(a.panel.requestCard()!.phase == .reason)
    #expect(a.t.posts("inbox/\(r1)/decline").isEmpty)
    // „Back” wraca do propozycji bez niczego.
    _ = a.panel.requestRun(.back)
    #expect(a.panel.requestCard()!.phase == .pending)
    _ = a.panel.requestRun(.armDecline)
    a.t.ok("GET inbox/\(r1)", card(state: "declined", decided: t0))
    _ = a.panel.requestRun(.sendDecline)
    #expect(a.t.posts("inbox/\(r1)/decline").count == 1)
    #expect(a.allows.isEmpty)
    let c = a.panel.requestCard()!
    #expect(c.phase == .ended && c.status == "Declined")
  }

  @Test func laterZamykaKarteBezDecyzji() {
    let a = AgentHarness()
    notch(a)
    #expect(a.panel.requestRun(.later) == .close)
    _ = a.panel.questionKey(MPKeyEvent.window(ignoring: "\u{1B}", characters: "\u{1B}", command: false, shift: false, isRepeat: false)!)
    #expect(!a.panel.questionCardStands)
    #expect(a.t.calls.filter { $0.method == "POST" }.map(\.path) == ["inbox/\(r1)/seen"])
  }

  @Test func poZgodzieStanZKartyUslugi() {
    let a = AgentHarness()
    notch(a)
    a.cardNow(card(state: "working", executor: ["kind": "claude-session", "session": "api-refactor"]))
    #expect(a.panel.requestCard()!.status == "api-refactor is answering")
    var answered = card(state: "answered", executor: ["kind": "claude-session", "session": "api-refactor"],
                        answer: ["text": "Use /v2/refunds.", "truncated": false, "masked": 0])
    a.cardNow(answered)
    #expect(a.panel.requestCard()!.status == "Answer sent · waiting for Nora to open it")
    answered = with(answered, ["answerReadAt": t0 + 1_000])
    a.cardNow(answered)
    let c = a.panel.requestCard()!
    #expect(c.phase == .answered && c.status == "Answer sent")
    // Po decyzji nie ma ani zgody, ani odmowy.
    #expect(!c.canAllow && !c.canDecline)
  }

  @Test func bezSesjiZgodyNieMa() {
    let a = AgentHarness(agents: answerers(sessions: [], suggested: nil))
    notch(a)
    a.advance(5_000)
    let c = a.panel.requestCard()!
    #expect(c.noSession && c.answerFrom == nil && !c.canAllow && c.scope.isEmpty)
    _ = a.panel.requestRun(.allowAgent)
    #expect(a.allows.isEmpty)
  }

  @Test func wybranyCodexNieJestPropozycjaKarty() {
    // Bez podpowiedzi usługi fokus stoi na zadaniu Codexa: karta nie zgadza się na nic, dopóki człowiek nie wybierze sesji.
    let a = AgentHarness(agents: answerers(suggested: nil))
    notch(a)
    a.advance(5_000)
    let c = a.panel.requestCard()!
    #expect(c.answerFrom == nil && !c.canAllow && c.choices.count == 2)
    _ = a.panel.requestRun(.allowAgent)
    #expect(a.allows.isEmpty)
    a.panel.focus(.answerer(sidA))
    a.advance(1_000)
    #expect(a.panel.requestCard()!.canAllow)
  }

  @Test func wylaczonePrzyjmowanieKartyNieMa() {
    let a = AgentHarness(st: status(accept: false))
    notch(a)
    #expect(a.panel.requestCard() == nil)
    #expect(a.t.gets("inbox/\(r1)") == 0)
  }
}

private func null() -> NSNull { NSNull() }

private extension Array where Element == [String: Any] {
  /// Element bez wyjścia poza tablicę (test pada asercją, nie przerywa całego przebiegu).
  func at(_ i: Int) -> [String: Any] { i < count ? self[i] : [:] }
}
