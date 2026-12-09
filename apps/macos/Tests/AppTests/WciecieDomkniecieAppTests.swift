// Wcięcie, domknięcie Hide i „+”: prawdziwy `WidgetController` (usługa podmieniona na nagrywającego klienta, nic nie
// wychodzi z procesu) i prawdziwy `WidgetView` w oknie poza ekranem (nigdy nie wysuwanym).
//   · „Hide” na kropce-grupie ukrywa agentów z chwili kliknięcia: agent, który dołączy później, ma kropkę i stawia kartę;
//   · ukrycie wycisza w usłudze dźwięk i baner tej sesji („Show” i koniec sesji odciszają), nic nie idzie do agenta;
//   · otwarta karta zgody stoi nad kartą „+” i mieści się w skorupie; długi prompt „+” przewija się w środku karty;
//   · ramka całej karty idzie osobnym kluczem: ramki wierszy nie mają kart, punkt nad nagłówkiem trafia w jeden wiersz;
//   · lewy klik w „+” nie trafia do gestu przeciągania kropek (z przypiętymi i bez), więc trafia w znak.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · domknięcie Hide i „+”")
struct WciecieDomkniecieAppTests {
  private static let now: Double = 60_000_000
  private static let screen = NotchScreenInfo(
    displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

  private final class Posts {
    var raw: [(path: String, body: [String: Any])] = []
    var all: [(path: String, body: [String: Any])] { raw.filter { $0.path != WidgetLease.path } }
    var toAgent: [String] { all.map(\.path).filter { $0 != WidgetCommands.mutePath } }
    var mutes: [String] {
      all.filter { $0.path == WidgetCommands.mutePath }
        .map { "\($0.body["sessionId"] as? String ?? "") \(($0.body["on"] as? Bool ?? false) ? "on" : "off")" }
    }
  }

  /// Usługa „+” bez odpowiedzi (nic nie wychodzi z procesu).
  private final class Silent: DaemonPoster, @unchecked Sendable {
    func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {}
  }

  private func controller() -> (WidgetController, Posts) {
    let c = WidgetController()
    c.hiddenAgents = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    let posts = Posts()
    c.commands = WidgetCommandClient { path, body, done in
      posts.raw.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
      done(200, Data("{\"ok\":true}".utf8))
    }
    c.plus.poster = { Silent() }
    c.linkChanged(.up)
    return (c, posts)
  }

  private func agent(_ id: String, _ name: String, _ group: String, sid: String, tab: String) -> WidgetAgent {
    var a = WidgetAgent(id: id, name: name, group: group, detailKind: group == "needs" ? "asked" : "doing",
                        detailText: "Working", lastActive: Self.now - 5_000, inPlugin: true)
    a.sessionId = sid
    a.groupId = tab
    return a
  }

  /// Kropki = taby: „Site” (Deck, Main), „Notes” (Notes); Pinned przypięty. `late` = nowy agent w „Site” z pytaniem.
  private func snapshot(late: Bool = false, deckClosed: Bool = false, follow: Bool = true) -> AgentsSnapshot {
    var deck = agent("p:1", "Deck", "working", sid: "S1", tab: "tab:a")
    deck.closed = deckClosed
    let main = agent("p:2", "Main", "working", sid: "S2", tab: "tab:a")
    let notes = agent("p:3", "Notes", "idle", sid: "S3", tab: "tab:b")
    var pinned = agent("p:4", "Pinned", "working", sid: "S4", tab: "tab:b")
    pinned.followed = follow
    var agents = [deck, main, notes, pinned]
    var siteRows = ["p:1", "p:2"]
    var visible = ["p:1", "p:2", "p:3", "p:4"]
    if late {
      var l = agent("p:9", "Late", "needs", sid: "S9", tab: "tab:a")
      l.question = WidgetAgentQuestion(text: "Ship it?", options: [WidgetQuestionOption(label: "Yes"),
                                                                    WidgetQuestionOption(label: "No")], requestId: "q9")
      agents.append(l)
      siteRows.append("p:9")
      visible.insert("p:9", at: 0)
    }
    var s = AgentsSnapshot(now: Self.now, agents: agents)
    s.mine = WidgetMine(visible: visible, others: [], othersWaiting: late ? ["p:9"] : [])
    s.mine?.unseenKnown = true
    s.glauka = false
    s.spawnAvailable = true
    s.spawnProviders = ["claude"]
    s.projects = [WidgetProjectRow(id: "p_0123abcd", label: "site", kind: "folder", cwd: "/Users/test/site")]
    s.groups = WidgetGroupsState(source: .obsidianTabs, items: [
      WidgetGroup(id: "tab:a", kind: .tab, name: "Site", order: 0, state: late ? .needs : .working, open: siteRows.count,
                  urgentId: late ? "p:9" : nil, agents: siteRows),
      WidgetGroup(id: "tab:b", kind: .tab, name: "Notes", order: 1, state: .working, open: 2, agents: ["p:3", "p:4"]),
    ])
    if follow {
      s.follow = WidgetFollowState(items: [
        WidgetFollowItem(key: "agent:S4", kind: .agent, id: "p:4", name: "Pinned", at: 1, state: .working, agents: ["p:4"]),
      ])
    }
    return s
  }

  private func dots(_ c: WidgetController) -> [String] {
    (c.viewState.left + c.viewState.right).compactMap { if case let .tab(id, _, _, _) = $0 { return id }; return nil }
  }

  private func tabPoint(_ c: WidgetController, _ g: NotchGeometry, _ id: String) -> CGPoint? {
    let v = c.viewState
    let a = g.wingAnchors(left: g.wingWidth(v.leftWing), right: g.wingWidth(v.rightWing))
    let dotsLeft = !v.sides.followOnLeft
    let items = dotsLeft ? v.left : v.right
    let frames = WidgetBandLayout.frames(items, in: dotsLeft ? a.left : a.right, leading: dotsLeft)
    guard let i = items.firstIndex(where: { if case let .tab(t, _, _, _) = $0 { return t == id }; return false }),
          i < frames.count else { return nil }
    return CGPoint(x: frames[i].midX, y: frames[i].midY)
  }

  private func plusPoint(_ c: WidgetController, _ g: NotchGeometry) -> CGPoint? {
    let v = c.viewState
    let a = g.wingAnchors(left: g.wingWidth(v.leftWing), right: g.wingWidth(v.rightWing))
    for (items, zone) in [(v.left, a.left), (v.right, a.right)] {
      let f = WidgetBandLayout.frames(items, in: zone, leading: false)
      if let i = items.firstIndex(of: .plus), i < f.count { return CGPoint(x: f[i].midX, y: f[i].midY) }
    }
    return nil
  }

  private func event(_ type: NSEvent.EventType, at p: CGPoint, clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: clicks, pressure: 1)!
  }

  // MARK: Hide na kropce-grupie

  @Test func hideGrupyPotemNowyAgentWGrupieMaKropkeIStawiaKarte() throws {
    let (c, posts) = controller()
    let g = try #require(NotchGeometry(screen: Self.screen))
    c.useGeometryForTests(g)
    var shown: [NSMenu] = []
    c.presentMenu = { m, _ in shown.append(m) }
    c.received(snapshot())
    #expect(dots(c).contains("tab:a"))
    let p = try #require(tabPoint(c, g, "tab:a"))
    #expect(c.followGesture(event(.rightMouseDown, at: p), at: p))
    let menu = try #require(shown.last)
    #expect(menu.items.first?.title == WidgetHideCopy.hide)
    (menu.items.first?.target as? WidgetMenuTarget)?.fire()
    #expect(c.hiddenRows == ["p:1", "p:2"] && !dots(c).contains("tab:a"))
    #expect(posts.toAgent.isEmpty, "Hide nic nie wysyła do agenta")
    #expect(Set(posts.mutes) == ["S1 on", "S2 on"])
    // Nowy agent w tej samej grupie: widoczny normalnie — kropka grupy wraca, jego pytanie staje kartą.
    c.received(snapshot(late: true))
    #expect(c.hiddenRows == ["p:1", "p:2"])
    #expect(dots(c).contains("tab:a"))
    c.toggleKeepOpen()
    let lines = try #require(c.viewState.body?.lines)
    #expect(lines.inlineCardId == "p:9" || lines.open?.row.id == "p:9")
    #expect(!posts.mutes.contains("S9 on"), "nowy agent nie jest wyciszony")
  }

  @Test func showIKoniecSesjiOdciszajaAUkrycieNieOdpowiadaNaPytanie() throws {
    let (c, posts) = controller()
    c.received(snapshot(late: true))
    c.hideAgent("p:9")
    #expect(posts.mutes == ["S9 on"] && posts.toAgent.isEmpty)
    // Pytanie dalej czeka w danych; nic nie poszło do agenta.
    c.received(snapshot(late: true))
    #expect(c.hiddenRows == ["p:9"] && posts.toAgent.isEmpty && posts.mutes == ["S9 on"])
    c.showAgent("p:9")
    #expect(posts.mutes == ["S9 on", "S9 off"])
    c.hideAgent("p:1")
    c.received(snapshot(late: true, deckClosed: true))
    #expect(c.hiddenRows.isEmpty)
    #expect(posts.mutes == ["S9 on", "S9 off", "S1 on", "S1 off"], "koniec sesji kończy wyciszenie")
    // Utrata łącza: po powrocie wyciszenia idą jeszcze raz (usługa mogła ruszyć od nowa).
    c.hideAgent("p:2")
    c.linkChanged(.down(failures: 3))
    c.linkChanged(.up)
    c.received(snapshot())
    #expect(posts.mutes.suffix(2) == ["S2 on", "S2 on"])
    #expect(posts.toAgent.isEmpty)
  }

  // MARK: lewy klik w „+”

  @Test func lewyKlikWPlusNieTrafiaDoGestuKropekZPrzypietymiIBez() throws {
    for follow in [true, false] {
      let (c, _) = controller()
      let g = try #require(NotchGeometry(screen: Self.screen))
      c.useGeometryForTests(g)
      c.received(snapshot(follow: follow))
      let p = try #require(plusPoint(c, g), "„+” w pasie")
      #expect(!c.plusAt(p), "w spoczynku „+” niewidoczny i nie przyjmuje kliknięć")
      c.toggleKeepOpen()
      #expect(c.plusAt(p))
      #expect(!c.gesture(event(.leftMouseDown, at: p), at: p), "follow=\(follow): leftMouseDown nad „+” zostaje dla znaku")
      #expect(!c.gesture(event(.leftMouseUp, at: p), at: p))
      // Ta sama droga co `onTapGesture` znaku: pole otwiera się.
      c.makeActions().plus()
      #expect(c.plus.state.open && c.plus.state.phase == .compose)
    }
  }

  // MARK: karta zgody nad „+”, ramki karty

  private func longPlus() -> WidgetPlus {
    var p = WidgetPlus()
    let site = WidgetPlusFolder(id: "p_0123abcd", label: "~/site")
    p.update(folders: [site], defaultId: site.id, codex: false, opensTerminal: false)
    p.restoreAssist(true)
    _ = p.toggle()
    p.type("Write the changelog entry")
    let t = p.prepare().compactMap { if case let .prepare(t, _, _) = $0 { return t }; return nil }.first ?? 0
    let long = Array(repeating: "Main is changing pricing-page.ts to three tiers with an annual toggle, so read its diff first.",
                     count: 14).joined(separator: " ")
    let reply = CommanderPlanReply(plan: CommanderPlan(id: "x", reply: "Changelog",
                                                       spawn: CommanderSpawn(project: site.id, projectLabel: "site", prompt: long,
                                                                             provider: "claude")),
                                   undo: nil, actionResults: [], watched: nil)
    _ = p.prepared(token: t, .success(reply))
    p.showMore()
    return p
  }

  @Test func kartaZgodyNadKartaPlusWWidocznymObszarzeIRamkiKartyOsobno() throws {
    let g = try #require(NotchGeometry(screen: Self.screen))
    var rel = WidgetAgent(id: "rel", name: "Release", group: "needs", detailKind: "confirm", detailText: "Wants to run Bash",
                          lastActive: Self.now - 1_000, inPlugin: true)
    rel.sessionId = "S-REL"
    rel.permission = WidgetPermission(tool: "Bash", command: "npm run release -- --tag beta", requestId: "r1")
    let main = WidgetAgent(id: "main", name: "Main", group: "working", detailKind: "doing", detailText: "Editing",
                           lastActive: Self.now - 2_000, inPlugin: true)
    var s = AgentsSnapshot(now: Self.now, agents: [rel, main])
    s.mine = WidgetMine(visible: ["rel", "main"], others: [], othersWaiting: ["rel"])
    s.mine?.unseenKnown = true
    s.glauka = false
    let m = WidgetModel(snapshot: s)
    var r3 = WidgetR3Context()
    r3.bandHeight = g.bandHeight
    r3.cellWidth = SurfaceUI.cellWidth
    r3.glaukaCharacter = false
    r3.ceiling = WidgetLineLayout.ceiling(screenHeight: Self.screen.frame.height)
    var i = WidgetInteraction()
    i.mode = .open("rel")
    func make() -> WidgetViewState {
      WidgetViewState.make(model: m, reason: .listening, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    }
    var st = make()
    r3.listWidth = max(200, g.expandedWidth(left: g.wingWidth(st.leftWing), right: g.wingWidth(st.rightWing))
      - 2 * WidgetLineLayout.rowEdge)
    st = make()
    let lines = try #require(st.body?.lines)
    #expect(lines.open?.row.id == "rel", "karta zgody otwarta")
    #expect(WidgetPlusStack.below(lines))
    let (lw, rw) = (g.wingWidth(st.leftWing), g.wingWidth(st.rightWing))
    let width = g.expandedShell(bodyHeight: 0, left: lw, right: rw).width
    let plus = longPlus()
    let room = WidgetPlusStack.room(maxBody: g.maxBodyHeight, rest: st.bodyHeight)
    // Model układu: bez miejsca prompt rośnie ponad sufit; w miejscu karta mieści się, a prompt przewija się w środku.
    #expect(PlusAgentLayout.height(plus, width: width) > room)
    let plusH = PlusAgentLayout.height(plus, width: width, room: room)
    #expect(plusH <= room + 0.5)
    #expect(PlusAgentLayout.promptBox(plus, width: width, room: room).scrolls)
    let shell = g.expandedShell(bodyHeight: st.bodyHeight + plusH, left: lw, right: rw)
    #expect(shell.height <= g.bandHeight + g.maxBodyHeight + 0.5)
    let panel = g.panelFrame(forShell: shell)
    let anchors = g.wingAnchors(left: lw, right: rw)
    let canvas = WidgetCanvas(shellWidth: shell.width, shellHeight: shell.height, bandHeight: g.bandHeight,
                              radius: 14, ear: 9, leftWing: lw, rightWing: rw, bandPadding: g.metrics.bandPadding,
                              shellX: shell.minX - panel.minX, leftWingX: anchors.left.minX - panel.minX,
                              rightWingX: anchors.right.minX - panel.minX)
    var rows: [String: CGRect] = [:], cards: [String: CGRect] = [:]
    var actions = WidgetActions()
    actions.rowFrames = { rows = $0 }
    actions.cardFrames = { cards = $0 }
    let size = NSSize(width: panel.width, height: canvas.shellHeight + 20)
    let v = WidgetView(state: st, canvas: canvas, animate: false, actions: actions, plus: plus, plusRoom: room)
      .frame(width: size.width, height: canvas.shellHeight)
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: v)
    host.frame = NSRect(origin: .zero, size: size)
    w.contentView = host
    for _ in 0..<15 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    let card = try #require(cards["rel"], "ramka całej karty zgody w osobnym kluczu")
    let header = try #require(rows["rel"], "nagłówek karty w ramkach wierszy")
    #expect(!rows.keys.contains { $0.hasPrefix("card:") }, "ramki wierszy bez kart: \(rows.keys.sorted())")
    // Karta zgody stoi na górze treści (nad kartą „+”) i cała mieści się w skorupie.
    #expect(card.minY <= g.bandHeight + 12, "karta zgody zepchnięta w dół: \(card)")
    #expect(card.maxY <= canvas.shellHeight + 0.5, "karta zgody poza widocznym obszarem: \(card)")
    // Scena przewodnika bierze wiersz pod kursorem z ramek wierszy: punkt nad nagłówkiem trafia w jeden wiersz.
    let hits = rows.filter { $0.value.contains(CGPoint(x: header.midX, y: header.midY)) }.map(\.key)
    #expect(hits == ["rel"])
  }
}
