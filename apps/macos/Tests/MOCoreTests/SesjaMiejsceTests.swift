// `session.place` z modelu listy przy wcięciu (`WidgetSessionPlaces.place`): odpowiedź zgadza się z tym, co rysuje
// `WidgetLines.body` — limit 5 wierszy (4 z linią superagenta), „Hide”, Terminal.app i sesje w tle, cisza, zamrożona
// rozwinięta lista, filtr projektu, zamknięte gestem. Do tego wybór wierszy w trybie kart: agent w śledzonej grupie
// (przypięty tab albo projekt) liczy się jak śledzony wprost. Ramka `app.*` niesie pełną sesję tylko w `from.sid`.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 30_000_000

private func sid(_ id: String) -> String { "S-\(id.uppercased())-0000" }

private func agent(_ id: String, _ group: String, card: Int?, via: String? = nil) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: "Nora \(id) deck", group: group, elapsedMs: group == "working" ? 300_000 : nil,
                      lastActive: now - 10_000, inPlugin: card != nil)
  a.cardOrder = card
  a.sessionId = sid(id)
  a.followedVia = via
  return a
}

/// Karty w kolejności `spec`; `others` = wiersze, które usługa trzyma w „Others”.
private func snapshot(_ spec: [(String, String)], cards: Bool = true, others: [WidgetAgent] = [], pinned: [String] = [],
                      follow: WidgetFollowState? = nil, via: [String: String] = [:]) -> AgentsSnapshot {
  let rows = spec.enumerated().map { n, x in agent(x.0, x.1, card: cards ? n : nil, via: via[x.0]) }
  var s = AgentsSnapshot(now: now, agents: rows + others)
  s.mine = WidgetMine(visible: rows.map(\.id), others: others.map(\.id),
                      pins: Dictionary(uniqueKeysWithValues: pinned.map { ($0, WidgetPin(pinned: true, bell: false)) }))
  s.mine?.unseenKnown = true
  s.follow = follow
  return s
}

private func place(_ id: String, _ s: AgentsSnapshot, _ i: WidgetInteraction = WidgetInteraction(),
                   r3: WidgetR3Context = .twoMacs, closed: Set<String> = []) -> WidgetSessionPlace {
  let m = WidgetModel(snapshot: s.withHidden(r3.hiddenAgents))
  return WidgetSessionPlaces.place(of: sid(id), model: m, interaction: i, follow: nil, r3: r3, closed: closed)
}

private func drawn(_ s: AgentsSnapshot, _ i: WidgetInteraction = WidgetInteraction(), r3: WidgetR3Context = .twoMacs) -> [String] {
  WidgetLines.body(model: WidgetModel(snapshot: s.withHidden(r3.hiddenAgents)), interaction: i, link: .up, follow: nil,
                   r3: r3, keepOpen: false).lines.map(\.id)
}

private let seven: [(String, String)] = [("a", "idle"), ("b", "done"), ("c", "idle"), ("d", "done"), ("e", "idle"),
                                         ("f", "idle"), ("g", "working")]

@Suite("session.place z modelu listy")
struct SesjaMiejsceTests {
  @Test func limitPieciuWierszyZgadzaSieZLista() {
    let s = snapshot(seven, pinned: ["g"])
    #expect(drawn(s) == ["a", "b", "c", "d", "g"])
    for id in ["a", "b", "c", "d", "g"] { #expect(place(id, s) == .onList, "\(id)") }
    for id in ["e", "f"] { #expect(place(id, s) == .listFull, "\(id)") }
  }

  @Test func liniaSuperagentaZostawiaCzteryMiejsca() {
    var r3 = WidgetR3Context.twoMacs
    r3.superagent = SuperagentView(agents: [SuperagentAgent(id: "w0", name: "W0", state: .watching)])
    let s = snapshot(seven)
    let shown = drawn(s, r3: r3)
    #expect(shown.count == 4, "\(shown)")
    for (id, _) in seven { #expect(place(id, s, r3: r3) == (shown.contains(id) ? .onList : .listFull), "\(id)") }
  }

  @Test func hideToHiddenNawetGdyMiejscaStarcza() {
    var r3 = WidgetR3Context.twoMacs
    r3.hiddenAgents = ["b"]
    let s = snapshot([("a", "idle"), ("b", "working"), ("c", "idle")])
    #expect(!drawn(s, r3: r3).contains("b"))
    #expect(place("b", s, r3: r3) == .hidden)
    #expect(place("a", s, r3: r3) == .onList)
  }

  @Test func terminalAppICiszaPodOthers() {
    var term = WidgetAgent(id: "c:\(sid("t"))", name: "Sam", group: "working", lastActive: now - 1_000, inPlugin: false)
    term.sessionId = sid("t")
    var quiet = WidgetAgent(id: "p:9:1", name: "Old", group: "idle", lastActive: now - 9_000_000, inPlugin: true)
    quiet.sessionId = sid("q")
    // Bez kart: Terminal.app nie jest terminalem wtyczki, cichy wiersz wtyczki zszedł do „Others”.
    let s = snapshot([("a", "idle")], cards: false, others: [term, quiet])
    #expect(WidgetSessionPlaces.place(of: sid("t"), model: WidgetModel(snapshot: s), interaction: WidgetInteraction(),
                                      follow: nil, r3: .twoMacs) == .notACard)
    #expect(WidgetSessionPlaces.place(of: sid("q"), model: WidgetModel(snapshot: s), interaction: WidgetInteraction(),
                                      follow: nil, r3: .twoMacs) == .quiet)
    // Tryb kart: wiersz bez karty w „Others” to nie karta, nawet z wtyczki.
    let k = snapshot([("a", "idle"), ("b", "idle")], others: [quiet])
    #expect(WidgetSessionPlaces.place(of: sid("q"), model: WidgetModel(snapshot: k), interaction: WidgetInteraction(),
                                      follow: nil, r3: .twoMacs) == .notACard)
  }

  @Test func zamrozonaListaFiltrZamknieteINieznane() {
    // Rozwinięta lista trzyma swoje wiersze: nowa karta czeka pod „Others” z powodem list-open.
    var i = WidgetInteraction()
    i.freeze.hold(WidgetLines.body(model: WidgetModel(snapshot: snapshot([("a", "idle"), ("b", "idle")])), interaction: i,
                                   link: .up, follow: nil, r3: .twoMacs, keepOpen: false))
    let s = snapshot([("a", "idle"), ("b", "idle"), ("c", "working")])
    #expect(place("c", s, i) == .listOpen)
    #expect(place("c", s) == .onList, "po zwinięciu wchodzi")
    // Filtr jednego projektu.
    var f = snapshot([("a", "idle"), ("b", "idle")])
    f.filter = WidgetFilterState(projectId: "P1", label: "Acme", visible: ["a"], others: ["b"])
    var r3 = WidgetR3Context.twoMacs
    r3.filterProject = "P1"
    #expect(place("b", f, r3: r3) == .otherProject)
    #expect(place("a", f, r3: r3) == .onList)
    // Zamknięta gestem: usługa już jej nie podaje.
    var gone = snapshot([("a", "idle")])
    gone.agents.append(agent("z", "done", card: nil))
    #expect(place("z", gone, closed: [sid("z")]) == .closedByPerson)
    #expect(place("z", gone) == .notListed)
    var d = WidgetInteraction()
    d.dismissed = ["a"]
    #expect(place("a", snapshot([("a", "done"), ("b", "idle")]), d) == .closedByPerson)
    #expect(place("nobody", gone) == .notListed)
  }

  @Test func wartosciBezNazwIZListyOperacji() {
    let spec = AgentOperations.spec(.sessionPlace)
    #expect(Set(spec.values) == Set(WidgetSessionPlace.allCases.map(\.rawValue)))
    #expect(spec.label == WidgetSessionPlace.label)
    for p in WidgetSessionPlace.allCases { #expect(p.rawValue.range(of: "^[a-z/-]+$", options: .regularExpression) != nil) }
  }

  // MARK: wybór wierszy w trybie kart: śledzona grupa

  @Test func agentWSledzonejGrupieNieSchodziPodOthersPrzedNiesledzonymi() {
    let tab = WidgetFollowState(items: [WidgetFollowItem(key: "tab:T1", kind: .group, id: "tab:T1", name: "Deck", at: 1,
                                                         agents: ["e", "f"])])
    let via = ["e": "tab:T1", "f": "tab:T1"]
    let s = snapshot(seven, follow: tab, via: via)
    // Pracujący „g”, potem przypięci przez tab „e” i „f”, potem reszta od pierwszej karty; rysowanie w kolejności kart.
    #expect(drawn(s) == ["a", "b", "e", "f", "g"], "\(drawn(s))")
    #expect(place("e", s) == .onList && place("f", s) == .onList)
    #expect(place("c", s) == .listFull && place("d", s) == .listFull)
    // Kontrola: bez śledzenia grupy „e” i „f” są pod „Others”.
    let plain = snapshot(seven)
    #expect(drawn(plain) == ["a", "b", "c", "d", "g"])
    #expect(place("e", plain) == .listFull)
    // Poza trybem kart kolejność bez zmian (śledzenie przez grupę nie przestawia pilności).
    #expect(drawn(snapshot(seven, cards: false, follow: tab, via: via)) == drawn(snapshot(seven, cards: false, follow: tab)))
  }

  // MARK: ramka

  @Test func ramkaNiesiePelnaSesjeTylkoWFromSid() throws {
    let base: [String: Any] = ["id": "r", "changes": [["key": "session.pinned", "value": "on", "sid": "S-OTHER-0000"]],
                               "ask": false, "origin": "local", "sid": "S-OTHER-0000"]
    var a = base
    a["from"] = ["sid8": "s-a-0000", "agent": "claude", "folder": "x", "sid": sid("a")]
    let r = try AppOpsWire.parseDo(args: a).get()
    #expect(r.from.session == sid("a") && r.changes == [AppOpsChange(key: .sessionPinned, value: "on")])
    // Ramka usługi sprzed `session.*` (bez `sid`): przechodzi, sesji nie ma.
    a["from"] = ["sid8": "s-a-0000", "agent": "claude", "folder": "x"]
    #expect(try AppOpsWire.parseDo(args: a).get().from.session == nil)
    // Zły kształt sesji i człowiek w Terminalu: brak sesji.
    a["from"] = ["sid8": "", "agent": "claude", "folder": "", "sid": "../x"]
    #expect(try AppOpsWire.parseDo(args: a).get().from.session == nil)
    a["from"] = ["sid8": "", "agent": "terminal", "folder": "", "sid": sid("a")]
    #expect(try AppOpsWire.parseDo(args: a).get().from.session == nil)
    // Odczyt: `from` tylko w ramce z kluczami sesji; ramka bez `from` jak dotąd.
    #expect(AppOpsWire.readCaller(args: ["keys": ["notch.sound"]]) == nil)
    #expect(AppOpsWire.readCaller(args: ["keys": ["session.place"],
                                        "from": ["sid8": "s", "agent": "codex", "folder": "", "sid": sid("b")]])?.session == sid("b"))
    #expect(try AppOpsWire.parseRead(args: ["keys": ["notch.sound", "session.place"]]).get() == [.notchSound, .sessionPlace])
  }

  @Test func ukrycieSesjiZdejmujeTylkoTeSesje() {
    let store = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    let s = snapshot([("a", "idle"), ("b", "idle")])
    var g = s
    g.groups = WidgetGroupsState(source: .agents, setting: .agents, items: [
      WidgetGroup(id: "tab:T1", kind: .tab, name: "Deck", order: 0, state: .idle, open: 2, agents: ["a", "b"])])
    #expect(store.hide(group: "tab:T1", in: g, nowMs: 0))
    #expect(store.isHidden(session: sid("a")) && store.isHidden(session: sid("b")))
    #expect(store.show(session: sid("a")))
    #expect(!store.isHidden(session: sid("a")) && store.isHidden(session: sid("b")), "druga sesja zbioru zostaje ukryta")
    #expect(!store.show(session: sid("a")))
    #expect(store.showAll() && store.value.isEmpty)
  }
}
