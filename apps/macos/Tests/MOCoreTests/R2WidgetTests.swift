// R2WidgetTests (runda 2 widgetu, D1–D9):
//   kontrakt `mine` / `question` / `permission` (pola opcjonalne; stary demon → widget jak przed R2), lista moich agentów
//   (przypięci na górze, szuflada „Others · N”, karta pod kursorem albo najpilniejsza), D1 (pas nie zmienia pozycji
//   ani treści przy rozwinięciu), D5 (lewe skrzydło), D6 (kto przerywa), D8 (Glauka tylko z nowością), akcje HTTP.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

private func agent(_ id: String, _ group: String, name: String? = nil, lastActive: Double = 900_000,
                   question: WidgetAgentQuestion? = nil, permission: WidgetPermission? = nil,
                   tasks: WidgetTasks? = nil, workflow: WidgetWorkflow? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: name ?? id, group: group, tasks: tasks, workflow: workflow,
                      elapsedMs: group == "working" ? 300_000 : nil, lastActive: lastActive, inPlugin: true)
  a.question = question
  a.permission = permission
  return a
}

private let q2 = WidgetAgentQuestion(text: "Merge to master or open a PR?",
                                     options: [WidgetQuestionOption(label: "Merge to master", description: "fast-forward"),
                                               WidgetQuestionOption(label: "Open a PR")], requestId: "r1")
private let perm = WidgetPermission(tool: "Bash", command: "rm -rf /private/tmp/mo-r2/build && swift build", requestId: "p1")
private let tabs3 = [WidgetTab(id: "t1", name: "Main", order: 0, state: .working, open: 2),
                     WidgetTab(id: "t2", name: "Docs", order: 1, state: .needs, open: 1),
                     WidgetTab(id: "t3", name: "Deck", order: 2, state: .idle, open: 0)]

/// Migawka z `mine`: Main pracuje (przypięty), Deck pyta, Release prosi o zgodę, Idle bezczynny; w tle tty.
private func mineSnap(pins: [String: WidgetPin] = ["main": WidgetPin(pinned: true)], alarms: [WidgetAlarm] = [],
                      extra: [WidgetAgent] = [], visible: [String]? = nil, glauka: Bool? = true) -> AgentsSnapshot {
  let rows = [agent("main", "working", name: "Main", tasks: WidgetTasks(done: 3, total: 5)),
              agent("deck", "needs", name: "Quarterly deck", lastActive: 300_000, question: q2),
              agent("rel", "needs", name: "Release", lastActive: 800_000, permission: perm),
              agent("idle", "idle", name: "Notes"),
              agent("tty", "done", name: "Old tty")] + extra
  var s = AgentsSnapshot(now: 1_000_000, watched: [], alarms: alarms, agents: rows)
  s.mine = WidgetMine(visible: visible ?? ["deck", "rel", "main", "idle"] + extra.map(\.id), others: ["tty"], pins: pins)
  s.tabs = tabs3
  s.glauka = glauka
  s.plannerAvailable = true
  return s
}

private func lines(_ s: AgentsSnapshot, interaction: WidgetInteraction = .init()) -> [String: WidgetLine] {
  WidgetLines.agentLines(model: WidgetModel(snapshot: s), interaction: interaction, follow: nil, r3: WidgetR3Context.twoMacs).byId
}

private func make(_ s: AgentsSnapshot, reason: WidgetExpandReason? = nil, interaction: WidgetInteraction = .init(),
                  notice: String? = nil, link: AgentsLink = .up) -> WidgetViewState {
  let m = WidgetModel(snapshot: s)
  var f = AlarmFlow()
  f.update(alarms: m.alarms, fresh: [])
  // Te testy opisują układ „Following · Dots” (strona śledzonych po lewej); układ domyślny obecnie
  // sprawdza `WidgetSidesTests`.
  var r3 = WidgetR3Context.twoMacs
  r3.sides = .followingDots
  return WidgetViewState.make(model: m, reason: reason, flow: f, link: link, notice: notice, interaction: interaction,
                              r3: r3)
}

/// Ekran 16″ (przykładowa rozdzielczość 2056×1329, wcięcie 918…1138, pas 38 pt).
private let screen16 = NotchScreenInfo(displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329),
                                       safeAreaTop: 38, auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
                                       auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38))

@Suite struct R2KontraktTests {
  @Test func dekodujeMinePytanieIPozwolenie() throws {
    let json = """
    {"now": 5, "agents": [
      {"id": "p:0:1", "name": "Main", "group": "needs",
       "question": {"requestId": "q1", "text": "Pick one", "multi": false, "steps": 1,
                    "options": [{"label": "A", "description": "first"}, {"label": "B"}, {"description": "bez etykiety"}]}},
      {"id": "p:0:2", "name": "Rel", "group": "needs",
       "permission": {"requestId": "x", "tool": "Bash", "command": "npm test", "truncated": true}},
      {"id": "t:3", "name": "tty", "group": "done", "question": {"text": ""}, "permission": "zły kształt"}],
     "mine": {"visible": ["p:0:1", "p:0:2"], "others": ["t:3", "p:0:1"],
              "pins": {"p:0:1": {"pinned": true, "bell": true}, "p:0:2": {"bell": true}, "zly": 5}}}
    """
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    let mine = try #require(s.mine)
    #expect(mine.visible == ["p:0:1", "p:0:2"] && mine.others == ["t:3"], "agent w obu listach zostaje w visible")
    #expect(mine.pin("p:0:1") == WidgetPin(pinned: true, bell: true) && mine.pin("p:0:2") == WidgetPin(bell: true))
    #expect(mine.pin("nieznany") == WidgetPin() && mine.pins["zly"] == nil)
    let q = try #require(s.agents[0].question)
    #expect(q.text == "Pick one" && q.options.map(\.label) == ["A", "B"] && q.options[0].description == "first")
    #expect(q.requestId == "q1" && q.answerable)
    let p = try #require(s.agents[1].permission)
    #expect(p.tool == "Bash" && p.command == "npm test" && p.truncated && p.requestId == "x")
    #expect(s.agents[2].question == nil && s.agents[2].permission == nil, "pusty tekst / zły kształt = brak pola")
  }

  @Test func staryDemonBezPolJakPrzedR2() throws {
    let s = try AgentsSnapshot.decode(Data(#"{"now": 1, "watched": ["a"], "agents": [{"id": "a", "group": "working"}]}"#.utf8))
    #expect(s.mine == nil && s.agents[0].question == nil && s.agents[0].permission == nil)
    let m = WidgetModel(snapshot: s)
    #expect(!m.isMine && m.focus?.agentId == "a", "tarcza dalej z watched")
    let st = make(s, reason: .hover)
    #expect(st.body?.lines == nil && st.body?.kind == .overview && !st.mine)
  }

  /// Pytanie, które stoi już tylko w terminalu agenta: karta je pokazuje, ale nie ma czym na nie odpowiedzieć — bez
  /// requestId (nawet gdyby przyszedł) i bez `answerable`, więc żadna opcja nie wyśle odpowiedzi.
  @Test func pytanieWTerminaluTylkoDoPrzeczytania() throws {
    let json = """
    {"now": 5, "agents": [
      {"id": "c:a", "name": "Deck", "group": "needs",
       "terminalQuestion": {"requestId": "nie-do-wysylki", "text": "Which runner?", "multi": false, "steps": 1,
                            "options": [{"label": "Vitest", "description": "in repo"}, {"label": "Jest"}]}},
      {"id": "c:b", "name": "Docs", "group": "needs",
       "question": {"requestId": "q2", "text": "Held?", "steps": 1, "options": [{"label": "Yes"}]},
       "terminalQuestion": {"text": "Old?", "steps": 1, "options": [{"label": "No"}]}}],
     "mine": {"visible": ["c:a", "c:b"], "others": []}}
    """
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    let q = try #require(s.agents[0].question)
    #expect(q.text == "Which runner?" && q.options.map(\.label) == ["Vitest", "Jest"])
    #expect(q.terminal && q.requestId == nil && !q.answerable && q.inTerminal)
    let held = try #require(s.agents[1].question)
    #expect(held.text == "Held?" && held.requestId == "q2" && held.answerable && !held.terminal,
            "decyzja trzymana przez usługę wygrywa z oddaną")
    let l = try #require(lines(s)["c:a"])
    #expect(l.action == .open("c:a"), "karta do przeczytania rozkłada się kliknięciem")
  }

  @Test func pytanieWieloczescioweNieDoOdpowiedziZKarty() {
    #expect(!WidgetAgentQuestion(text: "a", options: [WidgetQuestionOption(label: "x")], steps: 2).answerable)
    #expect(!WidgetAgentQuestion(text: "a").answerable)
  }
}

@Suite struct R2ListaTests {
  /// MINIMAL-A §3.2: kolejność pilności zamiast „przypięci na górze” i szuflady; Recent pod „More · N”.
  @Test func pilnoscIRecentPodMore() throws {
    let l = try #require(make(mineSnap(), reason: .hover).body?.lines)
    #expect(l.lines.map(\.id) == ["deck", "rel", "main", "idle"], "czekający najdłużej pierwszy, potem pracujący")
    #expect(l.more?.count == 1)
  }

  /// MINIMAL-A §4.5: rozkłada się tylko kliknięta linia; kursor nad linią nie rozkłada niczego.
  @Test func rozkladaTylkoKliknieta() throws {
    let h = try #require(make(mineSnap(), reason: .hover, interaction: WidgetInteraction(hoverRow: "deck")).body?.lines)
    #expect(h.mode == .lines && h.hoverId == "deck")
    let o = try #require(make(mineSnap(), reason: .hover, interaction: WidgetInteraction(mode: .open("deck"))).body?.lines)
    #expect(o.mode == .open("deck") && o.open?.row.id == "deck")
    #expect(make(mineSnap(), reason: nil).body == nil, "spoczynek bez treści")
  }

  @Test func liniePytaniaPozwoleniaPracy() throws {
    let l = lines(mineSnap())
    #expect(l["deck"]?.row?.card == .question(q2) && l["deck"]?.row?.state == .question && l["deck"]?.opens == true)
    #expect(l["deck"]?.corner == "11m", "czeka od 11 min (now − lastActive)")
    // WIDGET-R4: zwinięta zgoda słowami, surowa komenda dopiero po rozłożeniu.
    #expect(l["rel"]?.row?.card == .permission(perm) && l["rel"]?.sentence.hasPrefix("Allow Bash") == true
            && l["rel"]?.command == nil)
    guard case let .working(_, progress, label)? = l["main"]?.row?.card else { Issue.record("praca"); return }
    // WIDGET-R4: „3/5” stoi przy mini-pasku postępu, róg nie powtarza liczby.
    #expect(progress == 0.6 && label == "3/5" && l["main"]?.progress == WidgetLineProgress(label: "3/5", fraction: 0.6)
            && l["main"]?.corner != "3/5")
    #expect(l["idle"]?.opens == false && l["main"]?.pin == .on)
  }

  @Test func nadpisaniePinezkiOdRazuWLinii() throws {
    var i = WidgetInteraction()
    i.pinOverrides["rel"] = WidgetPin(pinned: true, bell: true)
    let s = mineSnap()
    let m = WidgetModel(snapshot: s).applying(pins: i.pinOverrides, snapshot: s)
    let l = WidgetLines.agentLines(model: m, interaction: i, follow: nil, r3: WidgetR3Context.twoMacs).byId
    #expect(l["rel"]?.pin == .on && l["deck"]?.pin == .off)
  }

  @Test func wysylkaOdpowiedziWidacWLinii() throws {
    var i = WidgetInteraction()
    i.sends["deck"] = .sent(option: 1)
    #expect(lines(mineSnap(), interaction: i)["deck"]?.row?.send == .sent(option: 1))
  }

}

@Suite struct R2PasTests {
  /// D1: kropki tabów, linia / status workflowu i lewe skrzydło w tych samych punktach ekranu po rozwinięciu.
  @Test func pasNieZmieniaPozycjiPrzyRozwinieciu() throws {
    let g = try #require(NotchGeometry(screen: screen16))
    for reason in [WidgetExpandReason.hover, .pinned, .alarm] {
      let rest = make(mineSnap(), reason: nil)
      let open = make(mineSnap(), reason: reason)
      #expect(rest.left == open.left && rest.right == open.right, "ta sama treść skrzydeł (\(reason))")
      #expect(rest.leftWing == open.leftWing && rest.rightWing == open.rightWing, "bez pinezki panelu w pasie")
      let a0 = g.wingAnchors(left: rest.leftWing, right: rest.rightWing)
      let a1 = g.wingAnchors(left: open.leftWing, right: open.rightWing)
      let f0 = WidgetBandLayout.frames(rest.right, in: a0.right, leading: false).map(\.minX)
        + WidgetBandLayout.frames(rest.left, in: a0.left, leading: true).map(\.minX)
      let f1 = WidgetBandLayout.frames(open.right, in: a1.right, leading: false).map(\.minX)
        + WidgetBandLayout.frames(open.left, in: a1.left, leading: true).map(\.minX)
      #expect(f0 == f1, "pozycje x kropek i linii w spoczynku == po rozwinięciu")
      let rs = g.restingShell(left: rest.leftWing, right: rest.rightWing)
      let es = g.expandedShell(bodyHeight: 300, left: open.leftWing, right: open.rightWing)
      // W spoczynku kotwice = strefy skrzydeł skorupy; rozwinięta skorupa je obejmuje.
      #expect(g.wingZones(inShell: rs, left: rest.leftWing, right: rest.rightWing).left == a0.left)
      #expect(g.wingZones(inShell: rs, left: rest.leftWing, right: rest.rightWing).right == a0.right)
      #expect(es.contains(a1.left) && es.contains(a1.right))
      #expect(a0.left.maxX <= g.notch.minX - 10 && a0.right.minX >= g.notch.maxX + 10)
    }
  }

  @Test func lewaSkrzydloMotywNajpilniejszegoPrzypietegoIMaleKropki() throws {
    let pins = ["main": WidgetPin(pinned: true), "deck": WidgetPin(pinned: true), "idle": WidgetPin(pinned: true)]
    let alarms = [WidgetAlarm(id: "deck", kind: "needs", at: 999_000), WidgetAlarm(id: "tty", kind: "done", at: 998_000)]
    let s = make(mineSnap(pins: pins, alarms: alarms))
    #expect(s.left.first == .motif(.waiting(hue: .amber, alarmKey: nil, sending: false)),
            "czekający przypięty: bursztyn, bez klucza alarmu (klik = terminal)")
    #expect(Array(s.left.dropFirst()) == [.mini(.cu), .mini(.dim)], "pozostali przypięci jako małe kropki")
    #expect(!s.left.contains { if case .alarm = $0 { return true }; return false }, "bez kropek alarmów po lewej")
    let m = WidgetModel(snapshot: mineSnap(pins: pins))
    #expect(m.leftWingTarget == "deck")
    // Dwóch czekających przypiętych → najstarszy czekający.
    let p2 = ["deck": WidgetPin(pinned: true), "rel": WidgetPin(pinned: true)]
    #expect(WidgetModel(snapshot: mineSnap(pins: p2)).leftWingTarget == "deck", "deck czeka od 300 000, rel od 800 000")
    #expect(make(mineSnap(pins: [:])).left == [.motif(.sleeping)], "nikt nie przypięty: śpiąca Glauka")
  }

  @Test func skonczylGasniePoWejsciu() throws {
    let rows = [agent("fin", "done", name: "Fin", lastActive: 990_000)]
    var s = AgentsSnapshot(now: 1_000_000, alarms: [WidgetAlarm(id: "fin", kind: "done", at: 990_000)], agents: rows)
    s.mine = WidgetMine(visible: ["fin"], pins: ["fin": WidgetPin(pinned: true)])
    #expect(make(s).left.first == .motif(.finished(alarmKey: nil, sending: false)))
    var i = WidgetInteraction()
    i.enteredDone.insert(WidgetInteraction.doneKey(rows[0]))
    #expect(make(s, interaction: i).left.first == .motif(.resting), "po wejściu gaśnie")
  }

  @Test func kropkaTabuNazwaPodKropka() throws {
    let s = make(mineSnap(), interaction: WidgetInteraction(tabHover: "t2"))
    #expect(s.tabHover == WidgetTabHover(tabId: "t2", name: "Docs", index: 1))
    #expect(make(mineSnap(), interaction: WidgetInteraction(tabHover: "nie-ma")).tabHover == nil)
  }
}

@Suite struct R2ZasadyTests {
  @Test func przerywaTylkoDzwonekAlboWorkflow() {
    let alarms = [WidgetAlarm(id: "main", kind: "done", at: 1), WidgetAlarm(id: "deck", kind: "needs", at: 2),
                  WidgetAlarm(id: "rel", kind: "needs", at: 3)]
    let pins = ["main": WidgetPin(pinned: true), "deck": WidgetPin(bell: true)]
    let m = WidgetModel(snapshot: mineSnap(pins: pins, alarms: alarms))
    var wf = WidgetWorkflowMemory()
    #expect(WidgetInterrupt.filter(m.alarms, model: m, workflows: wf).map(\.agentId) == ["deck"],
            "przypięty bez dzwonka nie przerywa, z dzwonkiem tak")
    let flowRow = agent("rel", "working", workflow: WidgetWorkflow(total: 3, done: 1))
    var s2 = mineSnap(pins: pins)
    s2.agents = s2.agents.map { $0.id == "rel" ? flowRow : $0 }
    wf.observe(WidgetModel(snapshot: s2), nowMs: 0)
    #expect(WidgetInterrupt.filter(m.alarms, model: m, workflows: wf).map(\.agentId) == ["deck", "rel"],
            "workflow przerywa także po końcu przebiegu")
    wf.observe(m, nowMs: WidgetWorkflowMemory.keepMs + 1)
    #expect(!wf.contains("rel"))
    // WIDGET-FAZY: zakończony przebieg (`outcome`) zostaje w wierszu na stałe; nie odświeża pamięci workflowu.
    let endedRow = agent("rel", "needs", workflow: WidgetWorkflow(total: 3, done: 3, state: .done, outcome: .completed,
                                                                  endedAt: 100_000))
    var s3 = mineSnap(pins: pins)
    s3.agents = s3.agents.map { $0.id == "rel" ? endedRow : $0 }
    var wf2 = WidgetWorkflowMemory()
    wf2.observe(WidgetModel(snapshot: s3), nowMs: 0)
    #expect(!wf2.contains("rel"), "zakończony przebieg nie daje prawa przerwania bez dzwonka")
    let over = WidgetInterrupt.filter(m.alarms, model: m, workflows: wf, pins: ["main": WidgetPin(pinned: true, bell: true)])
    #expect(over.map(\.agentId) == ["main", "deck"], "dzwonek włączony kliknięciem działa od razu")
    var old = mineSnap(alarms: alarms)
    old.mine = nil
    let om = WidgetModel(snapshot: old)
    #expect(WidgetInterrupt.filter(om.alarms, model: om, workflows: wf).count == 3, "stary demon: jak UX1")
  }

  /// MINIMAL-A §4.10: rząd Glauki znika; notka po kliknięciu podmienia zdanie linii agenta albo staje w miejscu „More”.
  @Test func notkiZamiastRzeduGlauki() {
    var r3 = WidgetR3Context.twoMacs
    r3.note = WidgetNote(text: AgentFocus.noTerminalText, agentId: "deck")
    let m = WidgetModel(snapshot: mineSnap())
    let a = WidgetLines.body(model: m, interaction: WidgetInteraction(), link: .up, follow: nil, r3: r3, keepOpen: false)
    // Wiersz listy ma jeden wiersz tekstu (kadr B7): notka zastępuje zdanie (pełna w `full`), widać jej początek.
    let deck = a.lines.first { $0.id == "deck" }
    #expect(deck?.full == AgentFocus.noTerminalText && deck?.sentence.hasPrefix("No terminal") == true
            && deck?.height == WidgetLineLayout.listRow && a.looseNote == nil)
    r3.note = WidgetNote(text: "Following 5 already. Unfollow one first.")
    let b = WidgetLines.body(model: m, interaction: WidgetInteraction(), link: .up, follow: nil, r3: r3, keepOpen: false)
    let plain = WidgetLines.body(model: m, interaction: WidgetInteraction(), link: .up, follow: nil, r3: WidgetR3Context.twoMacs,
                                 keepOpen: false)
    #expect(b.looseNote != nil && b.more != nil && b.height == plain.height + WidgetLineLayout.row
            && b.height == drawnRows(b).reduce(0, +) + 22 + WidgetLineLayout.othersRow + 10, "notka osobnym wierszem pod listą")
    let down = WidgetLines.body(model: m, interaction: WidgetInteraction(), link: .down(failures: 2), follow: nil,
                                r3: WidgetR3Context.twoMacs, keepOpen: false)
    #expect(down.lines.first?.sentence == RemarkModel.Template.down)
  }

  @Test func klikWPasNajpilniejszy() {
    #expect(WidgetModel(snapshot: mineSnap()).urgentId == "deck")
    var s = mineSnap()
    s.mine = nil
    s.watched = ["main"]
    #expect(WidgetModel(snapshot: s).urgentId == "main", "stary demon: tarcza")
  }
}

@Suite struct R2AkcjeTests {
  private func obj(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

  @Test func cialaZadan() {
    #expect(obj(WidgetCommands.pinBody(agentId: "a", pinned: true)) as NSDictionary == ["id": "a", "pinned": true])
    #expect(obj(WidgetCommands.pinBody(agentId: "a", bell: false)) as NSDictionary == ["id": "a", "bell": false])
    #expect(obj(WidgetCommands.answerBody(agentId: "a", options: [1], requestId: "r")) as NSDictionary
              == ["id": "a", "option": 1, "requestId": "r"])
    #expect(obj(WidgetCommands.answerBody(agentId: "a", options: [2, 0, 2], requestId: nil)) as NSDictionary
              == ["id": "a", "option": [0, 2]])
    #expect(obj(WidgetCommands.answerBody(agentId: "a", text: "tak", requestId: nil)) as NSDictionary == ["id": "a", "text": "tak"])
    #expect(obj(WidgetCommands.permissionBody(agentId: "a", allow: false)) as NSDictionary == ["id": "a", "allow": false])
    #expect(obj(WidgetCommands.focusTabBody(tabId: "t1")) as NSDictionary == ["tabId": "t1"])
  }

  @Test func wynikiINieaktualnaAkcja() {
    func o(_ st: Int?, _ body: [String: Any] = [:], _ path: String = WidgetCommands.answerPath) -> WidgetCommandOutcome {
      WidgetCommands.outcome(status: st, body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), path: path)
    }
    #expect(o(200) == .ok && o(nil) == .unreachable)
    #expect(o(409) == .refused(WidgetCommands.staleText), "pytanie się zmieniło — nic nie wysłano")
    #expect(o(409, ["error": "limit"], WidgetCommands.pinPath) == .refused(WidgetCommands.pinLimitText))
    #expect(o(400, ["error": "multi-part"]) == .refused(WidgetCommands.multiPartText))
    #expect(o(404) == .unsupported && o(501) == .unsupported, "stary demon bez trasy")
    #expect(o(404, ["error": "not-waiting"]) == .refused(WidgetCommands.notWaitingText))
    #expect(o(404, ["error": "no-tab"], WidgetCommands.focusTabPath) == .refused(WidgetCommands.noTabText))
    #expect(WidgetCommands.text(.unsupported) == WidgetCommands.unsupportedText)
  }

  /// Przegląd R2 (major 1): core na `POST /api/answer {id, text}` bez pytania (InputService) odpowiada 200 z
  /// `ok: false` — to odmowa z jednym zdaniem, nie „✓” i „Sent to X.”.
  @Test func dyktowanieOdmowaDemonaToNieSukces() {
    func o(_ st: Int?, _ body: [String: Any], _ path: String = WidgetCommands.answerPath) -> WidgetCommandOutcome {
      WidgetCommands.outcome(status: st, body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), path: path)
    }
    let t: [String: Any] = ["via": "terminal", "requestId": "r"]
    func with(_ extra: [String: Any]) -> [String: Any] { t.merging(extra) { $1 } }
    #expect(o(200, with(["ok": true, "outcome": "sent"])) == .ok)
    #expect(o(200, ["ok": true, "via": "decision"]) == .ok)
    #expect(o(200, with(["ok": false, "outcome": "refused", "reason": "busy"])) == .refused(WidgetCommands.busyText))
    #expect(o(200, with(["ok": false, "outcome": "refused", "reason": "not-ready"])) == .refused(WidgetCommands.busyText))
    #expect(o(200, with(["ok": false, "outcome": "refused", "reason": "draft"])) == .refused(WidgetCommands.draftText))
    #expect(o(200, with(["ok": false, "outcome": "refused", "reason": "osascript-timeout", "uncertain": true]))
              == .refused(WidgetCommands.failedText))
    #expect(o(200, with(["ok": false, "outcome": "typed-not-submitted", "reason": "not-submitted"]))
              == .refused(WidgetCommands.typedNotSentText))
    #expect(o(404, with(["ok": false, "outcome": "refused", "reason": "unknown-target"])) == .refused(WidgetCommands.goneText),
            "404 z InputService to nie stary demon bez trasy")
    #expect(o(200, ["ok": false]) == .refused(WidgetCommands.failedText))
  }

  /// Przegląd R2 (minor): odmowy 409/404 z kodem dostają właściwe zdanie zamiast „Question changed”.
  @Test func kodyOdmowWlasciweZdania() {
    func o(_ st: Int, _ err: String, _ path: String = WidgetCommands.answerPath) -> WidgetCommandOutcome {
      WidgetCommands.outcome(status: st, body: (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": err])) ?? Data(),
                             path: path)
    }
    #expect(o(409, "changed") == .refused(WidgetCommands.staleText))
    #expect(o(409, "not-waiting") == .refused(WidgetCommands.notWaitingText))
    #expect(o(409, "not-a-question") == .refused(WidgetCommands.notWaitingText))
    #expect(o(409, "plan-in-terminal", WidgetCommands.permissionPath) == .refused(WidgetCommands.planText))
    #expect(o(409, "no-session", WidgetCommands.pinPath) == .refused(WidgetCommands.pinNoSessionText))
    #expect(o(404, "unknown", WidgetCommands.pinPath) == .refused(WidgetCommands.goneText))
    #expect(o(404, "unknown") == .refused(WidgetCommands.notWaitingText))
  }

  @Test func klientWysylaNaWlasciweTrasy() {
    var log: [(String, [String: Any])] = []
    let c = WidgetCommandClient { path, body, done in
      log.append((path, self.obj(body)))
      done(200, Data("{}".utf8))
    }
    var out: [WidgetCommandOutcome] = []
    c.pin(agentId: "a", pinned: true) { out.append($0) }
    c.answer(agentId: "a", options: [0], requestId: "r") { out.append($0) }
    c.permission(agentId: "a", allow: true, requestId: nil) { out.append($0) }
    c.focusTab(tabId: "t") { out.append($0) }
    #expect(log.map(\.0) == ["/api/pin", "/api/answer", "/api/permission", "/api/focus-tab"])
    #expect(out == [.ok, .ok, .ok, .ok])
  }
}

@Suite struct R2StraznicyTests {
  @Test func bezPelnychPomaranczowychPrzyciskowIBezInnejOdpowiedzi() throws {
    let lista = try zrodlo("Sources/moduleONE/Widget/OpenLineView.swift") + zrodlo("Sources/moduleONE/Widget/LineListView.swift")
      + zrodlo("Sources/moduleONE/Widget/SuperagentLineView.swift")
    #expect(!lista.contains("Other answer") && !lista.contains("Inna odpowiedź"))
    #expect(!lista.contains(".moButton(.primary, size: .regular"))
    #expect(!lista.contains("Circle().fill(WidgetUI.cu)") && !lista.contains("Capsule().fill(WidgetUI.cu).frame(height"))
    let dykt = try zrodlo("Sources/moduleONE/Widget/DictationRow.swift")
    #expect(!dykt.contains("Circle().fill(GlosTokens.cu).frame(width: 32, height: 32)"))
    let glauka = try zrodlo("Sources/moduleONE/Widget/GlaukaLine.swift")
    #expect(!glauka.contains("          Circle().fill(WidgetUI.cu)\n"))
  }

  /// D1 (0,25 s w trybie `mine`): kontroler ustawia opóźnienie maszyny przy każdej zmianie modelu.
  @Test func opoznienieNajechaniaZaleznieOdTrybu() throws {
    let k = try zrodlo("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(k.contains("didSet { machine.setHoverDelay(WidgetTiming.hoverDelayMs(mine: model.isMine)) }"))
  }

  @Test func skorupaRosnieSinusemPasPrzyklejonyDoWciecia() throws {
    let widok = try zrodlo("Sources/moduleONE/Widget/WidgetView.swift")
    // R3 S4: rozwijanie easeInOutCubic 0,40 s zamiast sinusa 0,32 s (`R3W1Tests`).
    #expect(widok.contains("static let shellMotion = WidgetMotion.curve(.expand)"))
    #expect(widok.contains("WidgetView.wingMotion : WidgetView.shellMotion"))
    let lista = try zrodlo("Sources/moduleONE/Widget/LineListView.swift")
    #expect(lista.contains(".timingCurve(0.37, 0, 0.63, 1, duration: d)"), "ease-in-out sine")
    let kontroler = try zrodlo("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(kontroler.contains("let anchors = g.wingAnchors(left: lw, right: rw)"))
    #expect(kontroler.contains("WidgetInterrupt.filter(loudAll"))
  }
}
