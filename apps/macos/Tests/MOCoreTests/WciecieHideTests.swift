// Wcięcie, „Hide” (MOCore): migawka z ukrytymi (`AgentsSnapshot.withHidden`), lista z „Others” i karta czekającego,
// zbiór ukrytych z zapisem i końcem z sesją (`WidgetHiddenAgentsStore`), dekodowanie `sessionId`.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite("Wcięcie · Hide (model)")
struct WciecieHideTests {
  private static let now: Double = 20_000_000

  private func snapshot(withGroups: Bool = true) -> AgentsSnapshot {
    func agent(_ id: String, _ name: String, _ group: String, sid: String?, groupId: String) -> WidgetAgent {
      var a = WidgetAgent(id: id, name: name, group: group, detailKind: group == "needs" ? "asked" : "doing",
                          detailText: "Working", lastActive: Self.now - 5_000, inPlugin: true)
      a.sessionId = sid
      a.groupId = groupId
      return a
    }
    var deck = agent("p:1", "Deck", "needs", sid: "S1", groupId: "tab:a")
    deck.question = WidgetAgentQuestion(text: "Which colour?", options: [WidgetQuestionOption(label: "Red"),
                                                                         WidgetQuestionOption(label: "Blue")],
                                        requestId: "q1")
    let main = agent("p:2", "Main", "working", sid: "S2", groupId: "tab:a")
    let notes = agent("p:3", "Notes", "idle", sid: nil, groupId: "tab:b")
    var s = AgentsSnapshot(now: Self.now, agents: [deck, main, notes])
    s.mine = WidgetMine(visible: ["p:1", "p:2", "p:3"], others: [], pins: ["p:1": WidgetPin(pinned: true, bell: true)],
                        othersWaiting: ["p:1"])
    s.mine?.unseenKnown = true
    s.glauka = false
    s.alarms = [WidgetAlarm(id: "p:1", kind: "needs", at: Self.now - 1_000)]
    if withGroups {
      s.groups = WidgetGroupsState(source: .obsidianTabs, items: [
        WidgetGroup(id: "tab:a", kind: .tab, name: "Main", order: 0, state: .needs, open: 2, urgentId: "p:1",
                    agents: ["p:1", "p:2"]),
        WidgetGroup(id: "tab:b", kind: .tab, name: "Notes", order: 1, state: .idle, open: 1, agents: ["p:3"]),
      ])
    }
    return s
  }

  @Test func ukrytyCzekajacySchodziDoOthersBezAlarmuIBursztynuGrupy() {
    let s = snapshot()
    let h = WidgetHiddenAgents(agents: [WidgetHiddenAgents.key(s.agents[0])])
    let ids = h.rowIds(in: s)
    #expect(ids == ["p:1"])
    let x = s.withHidden(ids)
    #expect(x.mine?.visible == ["p:2", "p:3"] && x.mine?.others == ["p:1"])
    #expect(x.mine?.othersWaiting.isEmpty == true && x.mine?.pin("p:1").pinned == false)
    #expect(x.alarms.isEmpty)
    // Kropka taba nie woła bursztynem za ukrytego (Main pracuje), najpilniejszy to już nieukryty.
    let tab = x.groups?.group("tab:a")
    #expect(tab?.state == .working && tab?.urgentId == "p:2")
    // Wiersz z pytaniem zostaje nietknięty (karta otworzy się z „Others”).
    #expect(x.agents.first { $0.id == "p:1" }?.question?.requestId == "q1")
  }

  @Test func ukrytaGrupaZnikaZPasaAJejAgenciIdaDoOthers() {
    let s = snapshot()
    let st = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    #expect(st.hide(group: "tab:a", in: s, nowMs: 0))
    #expect(st.value.agents == ["s:S1", "s:S2"])
    let ids = st.value.rowIds(in: s)
    #expect(ids == ["p:1", "p:2"])
    let x = s.withHidden(ids)
    #expect(x.groups?.items.map(\.id) == ["tab:b"])
    #expect(st.value.group(of: "p:2", in: s) == "tab:a")
  }

  /// „Hide” na kropce-grupie ukrywa agentów z chwili kliknięcia: agent, który dołączy do grupy później, ma kropkę
  /// grupy, stoi na liście i jego pytanie staje kartą na górze.
  @Test func hideGrupyNieUkrywaAgentaKtoryDolaczyPozniej() throws {
    var s = snapshot()
    let st = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    #expect(st.hide(group: "tab:a", in: s, nowMs: 0))
    var late = WidgetAgent(id: "p:9", name: "Late", group: "needs", detailKind: "asked", detailText: "Asking",
                           lastActive: Self.now - 1_000, inPlugin: true)
    late.sessionId = "S9"
    late.groupId = "tab:a"
    late.question = WidgetAgentQuestion(text: "Ship it?", options: [WidgetQuestionOption(label: "Yes"),
                                                                    WidgetQuestionOption(label: "No")], requestId: "q9")
    s.agents.append(late)
    s.mine?.visible.insert("p:9", at: 0)
    s.mine?.othersWaiting = ["p:9"]
    s.groups?.items[0].agents.append("p:9")
    s.groups?.items[0].urgentId = "p:9"
    st.observe(s, nowMs: 1_000)
    let ids = st.value.rowIds(in: s)
    #expect(ids == ["p:1", "p:2"])
    let x = s.withHidden(ids)
    #expect(x.groups?.group("tab:a") != nil, "kropka grupy wraca razem z nowym agentem")
    #expect(x.groups?.group("tab:a")?.urgentId == "p:9")
    #expect(x.mine?.visible.contains("p:9") == true && x.mine?.othersWaiting == ["p:9"])
    var r3 = WidgetR3Context()
    r3.glaukaCharacter = false
    r3.hiddenAgents = ids
    let body = WidgetLines.body(model: WidgetModel(snapshot: x), interaction: WidgetInteraction(), link: .up, follow: nil,
                                r3: r3, keepOpen: true)
    #expect(body.inlineCardId == "p:9", "pytanie nowego agenta stawia kartę")
  }

  @Test func zapisGrupSprzedUkrywaniaPoKluczachPrzeliczaSieNaAgentow() throws {
    let s = snapshot()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wciecie-hide-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = WidgetHiddenAgentsStore.path(inDockDir: dir.path)
    try Data(#"{"agents":[],"groups":["tab:a"]}"#.utf8).write(to: URL(fileURLWithPath: path))
    let st = WidgetHiddenAgentsStore(path: path, nowMs: 0)
    st.observe(s, nowMs: 0)
    #expect(st.value.agents == ["s:S1", "s:S2"] && st.value.legacyGroups.isEmpty)
    #expect(st.value.together["tab:a"] == ["s:S1", "s:S2"])
  }

  /// Wiersz ukryty bez sesji (terminal, zanim podłączy się sesja): gdy sesja się pojawi, ukrycie idzie za sesją.
  @Test func kluczWierszaPrzechodziNaSesje() {
    var s = snapshot()
    let st = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    #expect(st.hide(rowId: "p:3", in: s, nowMs: 0))
    #expect(st.value.agents == ["r:p:3"])
    s.agents[2].sessionId = "S3"
    st.observe(s, nowMs: 1_000)
    #expect(st.value.agents == ["s:S3"] && st.value.rowIds(in: s) == ["p:3"])
    #expect(st.sessionIds == ["S3"])
  }

  @Test func listaBezKartyNaGorzeOthersZBursztynemIKartaZOthers() throws {
    let s = snapshot()
    var r3 = WidgetR3Context()
    r3.glaukaCharacter = false
    let i = WidgetInteraction()
    let before = WidgetLines.body(model: WidgetModel(snapshot: s), interaction: i, link: .up, follow: nil, r3: r3, keepOpen: true)
    #expect(before.inlineCardId == "p:1")
    let ids: Set<String> = ["p:1"]
    let m = WidgetModel(snapshot: s.withHidden(ids))
    r3.hiddenAgents = ids
    let after = WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: r3, keepOpen: true)
    #expect(after.inlineCardId == nil && !after.lines.contains { $0.id == "p:1" })
    let more = try #require(after.more)
    #expect(more.waiting && more.count == 1)
    #expect(WidgetLines.urgentCard(model: m, interaction: i, follow: nil, r3: r3) == nil)
    // „Others” rozwinięte: wiersz czeka (bursztyn) i klik otwiera kartę zwykłą drogą.
    var open = i
    open.othersOpen = true
    let drawer = WidgetLines.body(model: m, interaction: open, link: .up, follow: nil, r3: r3, keepOpen: true).drawer
    let row = try #require(drawer.first { $0.id == "p:1" })
    #expect(row.hue == .amber && row.action == .open("p:1"))
    var card = i
    card.mode = .open("p:1")
    let shown = WidgetLines.body(model: m, interaction: card, link: .up, follow: nil, r3: r3, keepOpen: true)
    #expect(shown.open?.row.id == "p:1")
  }

  @Test func zapisPrzezywaNowyMagazynIKonczySieZSesja() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wciecie-hide-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = WidgetHiddenAgentsStore.path(inDockDir: dir.path)
    var s = snapshot()
    let a = WidgetHiddenAgentsStore(path: path, nowMs: 0)
    #expect(a.hide(rowId: "p:1", in: s, nowMs: 0))
    #expect(a.hide(rowId: "p:3", in: s, nowMs: 0))
    #expect(a.value.agents == ["s:S1", "r:p:3"])
    let attrs = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    // Restart: nowy magazyn na tym samym pliku.
    let b = WidgetHiddenAgentsStore(path: path, nowMs: 1_000)
    #expect(b.value == a.value)
    // Chwilowy brak wiersza (np. restart usługi) nie zdejmuje ukrycia; dłuższy — tak.
    s.agents.removeAll { $0.id == "p:3" }
    b.observe(s, nowMs: 1_000 + WidgetHiddenAgentsStore.graceMs - 1)
    #expect(b.value.agents.contains("r:p:3"))
    b.observe(s, nowMs: 1_000 + WidgetHiddenAgentsStore.graceMs + 1)
    #expect(!b.value.agents.contains("r:p:3"))
    // Sesja zamknięta: koniec ukrycia od razu.
    s.agents[0].closed = true
    b.observe(s, nowMs: 2_000 + WidgetHiddenAgentsStore.graceMs)
    #expect(b.value.isEmpty)
    #expect(WidgetHiddenAgentsStore(path: path, nowMs: 0).value.isEmpty)
  }

  @Test func showZdejmujeUkrycieWprostIPrzezGrupe() {
    let s = snapshot()
    let st = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    st.hide(group: "tab:a", in: s, nowMs: 0)
    #expect(st.value.rowIds(in: s) == ["p:1", "p:2"])
    st.show(rowId: "p:2", in: s)
    #expect(st.value.isEmpty && st.value.together.isEmpty)
  }

  @Test func sessionIdZMigawki() throws {
    let json = #"{"now":1,"agents":[{"id":"p:1:2","name":"Deck","group":"idle","sessionId":"abc-123"},"#
      + #"{"id":"p:1:3","name":"Old","group":"idle","sessionId":""}]}"#
    let s = try AgentsSnapshot.decode(Data(json.utf8))
    #expect(s.agents.map(\.sessionId) == ["abc-123", nil])
    #expect(WidgetHiddenAgents.key(s.agents[0]) == "s:abc-123" && WidgetHiddenAgents.key(s.agents[1]) == "r:p:1:3")
  }
}
