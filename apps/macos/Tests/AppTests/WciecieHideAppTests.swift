// Wcięcie, „Hide” pod prawym klikiem, trasa w kontrolerze. Usługa podmieniona na nagrywającego klienta (nic nie
// wychodzi z procesu), geometria ekranu bez panelu i okna, menu przechwycone zamiast pętli menu systemu.
//   · prawy klik (zdarzenie `rightMouseDown` w punkcie kropki, ta sama funkcja gestu co w aplikacji): kropka ma „Hide”
//     na początku, wiersz przypiętych ma „Unpin” bez „Hide”;
//   · „Hide” na agencie czekającym na zgodę NIC nie wysyła (ani decyzji, ani wiadomości), karta schodzi z góry listy,
//     wiersz jest w „Others” z bursztynową kropką, a zgodę da się zatwierdzić z „Others” zwykłą trasą;
//   · „Show” przywraca; ukrycie przeżywa nowy kontroler na tym samym pliku i kończy się z sesją.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · Hide pod prawym klikiem")
struct WciecieHideAppTests {
  private static let now: Double = 40_000_000
  private static let screen = NotchScreenInfo(
    displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

  /// Żądania do usługi poza obecnością widza (`/api/viewer`: rozwinięta skorupa, nie decyzja i nie wiadomość).
  private final class Posts {
    var raw: [(path: String, body: [String: Any])] = []
    var all: [(path: String, body: [String: Any])] { raw.filter { $0.path != WidgetLease.path } }
    var paths: [String] { all.map(\.path) }
    /// Wszystko poza wyciszeniem w usłudze (dźwięk i baner ukrytego): decyzje, wiadomości, archiwum, Follow.
    var toAgent: [(path: String, body: [String: Any])] { all.filter { $0.path != WidgetCommands.mutePath } }
    /// Wyciszenia: (sesja, on).
    var mutes: [(String, Bool)] {
      all.filter { $0.path == WidgetCommands.mutePath }.map { ($0.body["sessionId"] as? String ?? "", $0.body["on"] as? Bool ?? false) }
    }
  }

  private func controller(store: WidgetHiddenAgentsStore = WidgetHiddenAgentsStore(path: nil, nowMs: 0))
    -> (WidgetController, Posts, [NSMenu]) {
    let c = WidgetController()
    c.hiddenAgents = store
    let posts = Posts()
    c.commands = WidgetCommandClient { path, body, done in
      posts.raw.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
      done(200, Data("{\"ok\":true}".utf8))
    }
    c.linkChanged(.up)
    return (c, posts, [])
  }

  /// Deck czeka na zgodę (Bash), Main pracuje, Notes bezczynny; kropki = agenci; Pinned przypięty po stronie przypiętych.
  private func snapshot(deckSession: String = "S-DECK", deckClosed: Bool = false) -> AgentsSnapshot {
    func agent(_ id: String, _ name: String, _ group: String, sid: String) -> WidgetAgent {
      var a = WidgetAgent(id: id, name: name, group: group, detailKind: group == "needs" ? "confirm" : "doing",
                          detailText: "Working", lastActive: Self.now - 5_000, inPlugin: true)
      a.sessionId = sid
      a.groupId = "agent:\(id)"
      return a
    }
    var deck = agent("p:1", "Deck", "needs", sid: deckSession)
    deck.permission = WidgetPermission(tool: "Bash", command: "npm test", requestId: "r1")
    deck.closed = deckClosed
    let main = agent("p:2", "Main", "working", sid: "S-MAIN")
    let notes = agent("p:3", "Notes", "idle", sid: "S-NOTES")
    var pinned = agent("p:4", "Pinned", "working", sid: "S-PIN")
    pinned.followed = true
    var s = AgentsSnapshot(now: Self.now, agents: [deck, main, notes, pinned])
    s.mine = WidgetMine(visible: ["p:1", "p:2", "p:3", "p:4"], others: [])
    s.mine?.unseenKnown = true
    s.glauka = false
    s.alarms = [WidgetAlarm(id: "p:1", kind: "needs", at: Self.now - 1_000)]
    s.groups = WidgetGroupsState(source: .agents, setting: .agents, items: [
      WidgetGroup(id: "agent:p:1", kind: .agent, name: "Deck", order: 0, state: .needs, open: 1, urgentId: "p:1", agents: ["p:1"]),
      WidgetGroup(id: "agent:p:2", kind: .agent, name: "Main", order: 1, state: .working, open: 1, agents: ["p:2"]),
      WidgetGroup(id: "agent:p:3", kind: .agent, name: "Notes", order: 2, state: .idle, open: 1, agents: ["p:3"]),
    ])
    s.follow = WidgetFollowState(items: [
      WidgetFollowItem(key: "agent:S-PIN", kind: .agent, id: "p:4", name: "Pinned", at: 1, state: .working, agents: ["p:4"]),
    ])
    return s
  }

  private func dots(_ c: WidgetController) -> [String] {
    (c.viewState.left + c.viewState.right).compactMap { if case let .tab(id, _, _, _) = $0 { return id }; return nil }
  }

  /// Środek elementu pasa po stronie kropek albo przypiętych (układ ekranu), z tych samych ramek co gest kontrolera.
  private func point(_ c: WidgetController, _ g: NotchGeometry, dots: Bool, match: (WidgetBandItem) -> Bool) -> CGPoint? {
    let v = c.viewState
    let (lw, rw) = (g.wingWidth(v.leftWing), g.wingWidth(v.rightWing))
    let a = g.wingAnchors(left: lw, right: rw)
    let dotsLeft = !v.sides.followOnLeft
    let onLeft = dots ? dotsLeft : !dotsLeft
    let items = onLeft ? v.left : v.right
    let zone = onLeft ? a.left : a.right
    let frames = WidgetBandLayout.frames(items, in: zone, leading: onLeft)
    guard let i = items.firstIndex(where: match), i < frames.count else { return nil }
    return CGPoint(x: frames[i].midX, y: frames[i].midY)
  }

  private func rightClick(at p: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0,
                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }

  private func fire(_ item: NSMenuItem?) { (item?.target as? WidgetMenuTarget)?.fire() }

  private func lines(_ c: WidgetController) -> WidgetLinesBody? { c.viewState.body?.lines }

  @Test func prawyKlikWKropkeMaHideNaPoczatkuAPrzypietyUnpin() throws {
    let (c, posts, _) = controller()
    let g = try #require(NotchGeometry(screen: Self.screen))
    c.useGeometryForTests(g)
    var shown: [NSMenu] = []
    c.presentMenu = { m, _ in shown.append(m) }
    c.received(snapshot())
    #expect(dots(c).contains("agent:p:2"))
    // Kropka Maina: prawdziwe zdarzenie prawego kliku w jej punkcie.
    let p = try #require(point(c, g, dots: true) { if case let .tab(id, _, _, _) = $0 { return id == "agent:p:2" }; return false })
    #expect(c.followGesture(rightClick(at: p), at: p))
    let menu = try #require(shown.last)
    #expect(menu.items.first?.title == WidgetHideCopy.hide)
    #expect(menu.items.contains { $0.title == WidgetFollowCopy.follow })
    fire(menu.items.first)
    #expect(!dots(c).contains("agent:p:2"))
    #expect(c.hiddenRows == ["p:2"] && posts.toAgent.isEmpty)
    #expect(posts.mutes.map(\.0) == ["S-MAIN"] && posts.mutes.allSatisfy(\.1))
    // Wiersz przypiętego po stronie przypiętych: „Unpin” jak dotąd, bez „Hide”.
    let q = try #require(point(c, g, dots: false) { if case .followRows = $0 { return true }; return false })
    #expect(c.followGesture(rightClick(at: q), at: q))
    let pinMenu = try #require(shown.last)
    #expect(pinMenu !== menu)
    #expect(pinMenu.items.first?.title == WidgetFollowCopy.unfollow)
    #expect(!pinMenu.items.contains { $0.title == WidgetHideCopy.hide })
  }

  @Test func hideNaCzekajacejZgodzieNicNieWysylaIZgodaZostajeDoZatwierdzenia() throws {
    let (c, posts, _) = controller()
    c.received(snapshot())
    c.toggleKeepOpen()
    let before = try #require(lines(c))
    #expect(before.inlineCardId == "p:1")
    #expect(dots(c).contains("agent:p:1"))
    // Menu wiersza (to samo dla nagłówka i tła karty): „Hide” na początku.
    let line = try #require(before.line("p:1"))
    let menu = c.agentMenuItems("p:1", line: line)
    #expect(menu.items.first?.title == WidgetHideCopy.hide)
    fire(menu.items.first)
    // Zero żądań do agenta: ani decyzji o zgodzie, ani wiadomości, ani archiwum; jedyne żądanie to wyciszenie dźwięku.
    #expect(posts.toAgent.isEmpty)
    #expect(posts.paths == [WidgetCommands.mutePath] && posts.mutes.map(\.0) == ["S-DECK"])
    let after = try #require(lines(c))
    #expect(after.inlineCardId == nil && after.open == nil)
    #expect(!after.lines.contains { $0.id == "p:1" })
    #expect(after.more?.waiting == true && (after.more?.count ?? 0) >= 1)
    #expect(!dots(c).contains("agent:p:1"))
    #expect(c.model.alarms.isEmpty)
    // Prośba dalej czeka w danych (nikt jej nie zdjął): nowa migawka z tą samą prośbą zostaje w „Others”.
    c.received(snapshot())
    #expect(lines(c)?.inlineCardId == nil && c.hiddenRows == ["p:1"])
    // „Others” rozwinięte: wiersz pokazuje czekanie, menu ma „Show”, klik otwiera kartę i Allow idzie zwykłą trasą.
    c.makeActions().more()
    let drawer = try #require(lines(c)?.drawer.first { $0.id == "p:1" })
    #expect(drawer.rank <= 1 && drawer.hue == .amber)
    #expect(c.agentMenuItems("p:1", line: drawer).items.first?.title == WidgetHideCopy.show)
    c.lineTapped(drawer)
    let open = try #require(c.viewState.body?.lines?.open)
    #expect(open.row.id == "p:1")
    c.makeActions().permission("p:1", true, "r1")
    #expect(posts.toAgent.map(\.path) == [WidgetCommands.permissionPath])
    #expect(posts.toAgent.first?.body["id"] as? String == "p:1" && posts.toAgent.first?.body["allow"] as? Bool == true)
  }

  @Test func showPrzywracaAUkrycieTrzymaSieRestartuIKonczySieZSesja() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wciecie-hide-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent(WidgetHiddenAgentsStore.fileName).path
    let (c, _, _) = controller(store: WidgetHiddenAgentsStore(path: path, nowMs: 0))
    c.received(snapshot())
    c.hideAgent("p:1")
    #expect(c.hiddenRows == ["p:1"])
    // Restart aplikacji: nowy kontroler czyta ten sam plik.
    let (c2, _, _) = controller(store: WidgetHiddenAgentsStore(path: path, nowMs: 0))
    c2.received(snapshot())
    #expect(c2.hiddenRows == ["p:1"] && !dots(c2).contains("agent:p:1"))
    // „Show”: kropka i miejsce w liście wracają.
    c2.showAgent("p:1")
    #expect(c2.hiddenRows.isEmpty && dots(c2).contains("agent:p:1"))
    c2.hideAgent("p:1")
    // Sesja się skończyła (wiersz zamknięty): ukrycie wygasa; ta sama karta z nową sesją nie jest ukryta.
    c2.received(snapshot(deckClosed: true))
    #expect(c2.hiddenAgents.value.isEmpty)
    c2.received(snapshot(deckSession: "S-DECK-2"))
    #expect(c2.hiddenRows.isEmpty)
  }

  @Test func hidePrzypietegoZListyGoOdpina() throws {
    let (c, posts, _) = controller()
    c.received(snapshot())
    c.toggleKeepOpen()
    let line = try #require(lines(c)?.line("p:4"))
    #expect(line.pin == .on)
    fire(c.agentMenuItems("p:4", line: line).items.first)
    // Jedyne żądanie to odpięcie (Follow off) — nic do agenta.
    #expect(posts.toAgent.map(\.path) == [WidgetCommands.followPath])
    #expect(posts.toAgent.first?.body["on"] as? Bool == false)
    #expect(c.hiddenRows == ["p:4"])
  }
}
