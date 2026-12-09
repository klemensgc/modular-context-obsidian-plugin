// Wcięcie wersji testowej: „Others · N” rozwija pozostałych agentów w miejscu, pod listą (szuflada z sufitem
// i przewijaniem), prawy koniec prawego skrzydła ze znakami Twoich Maków i sową People w jednej grupie (bez głowy
// osoby), słowa przypinania Pin / Unpin / Pinned.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let now: Double = 10_000_000

private func agent(_ id: String, _ group: String = "working") -> WidgetAgent {
  WidgetAgent(id: id, name: id.capitalized, group: group, elapsedMs: group == "working" ? 300_000 : nil,
              lastActive: now - 60_000, inPlugin: true)
}

private func model(_ rows: [WidgetAgent]) -> WidgetModel {
  var s = AgentsSnapshot(now: now, agents: rows)
  s.mine = WidgetMine(visible: rows.map(\.id), others: [])
  return WidgetModel(snapshot: s)
}

private func body(_ m: WidgetModel, open: Bool, freeze: WidgetLineFreeze = WidgetLineFreeze(),
                  ceiling: CGFloat = WidgetLineLayout.listCeiling) -> WidgetLinesBody {
  var i = WidgetInteraction()
  i.othersOpen = open
  i.freeze = freeze
  var r3 = WidgetR3Context()
  r3.ceiling = ceiling
  return WidgetLines.body(model: m, interaction: i, link: .up, follow: nil, r3: r3, keepOpen: false)
}

@Suite("Wcięcie wersji testowej · Others w miejscu, prawe skrzydło, słowa przypinania")
struct WciecieBetaTests {
  /// Zwinięta szuflada: pięć wierszy i „Others · 2”; rozwinięta: ci sami dwaj pod listą, w kolejności demona,
  /// wysokość = lista + szuflada, tryb zostaje `.lines` (żadnego widoku z filtrami).
  @Test func othersRozwijaSieWMiejscu() {
    let m = model((0..<7).map { agent("a\($0)") })
    let closed = body(m, open: false)
    #expect(closed.mode == .lines && closed.lines.count == 5 && closed.more?.count == 2 && closed.more?.open == false)
    #expect(closed.drawer.isEmpty && closed.moreView == nil)
    let open = body(m, open: true)
    #expect(open.mode == .lines && open.moreView == nil && open.title == nil)
    #expect(open.more?.open == true && open.more?.count == 2)
    let shown = Set(open.lines.map(\.id))
    #expect(open.drawer.count == 2 && open.drawer.allSatisfy { !shown.contains($0.id) && $0.listRow })
    #expect(open.drawer.map(\.id) == ["a0", "a1", "a2", "a3", "a4", "a5", "a6"].filter { !shown.contains($0) })
    #expect(!open.drawerScrolls && open.drawerHeight == open.drawer.map(\.height).reduce(0, +))
    #expect(open.height == closed.height + open.drawerHeight)
    // Wiersze szuflady są liniami do najechania i prawego kliku.
    #expect(open.drawnLines.count == 7 && open.line(open.drawer[0].id) != nil)
  }

  /// Dwanaście agentów przy niskim suficie: treść nie wychodzi pod sufit, szuflada przewija się w środku.
  @Test func dwunastuAgentowPodSufitem() {
    let m = model((0..<12).map { agent("a\($0)") })
    let ceiling: CGFloat = 340
    let open = body(m, open: true, ceiling: ceiling)
    let bodyMax = WidgetLineLayout.bodyMax(band: WidgetR3Context().bandHeight, ceiling: ceiling)
    #expect(open.drawer.count == 7 && open.drawerScrolls)
    #expect(open.height <= bodyMax && open.drawerHeight < open.drawer.map(\.height).reduce(0, +))
    #expect(open.drawerHeight >= WidgetLineLayout.listRow)
    // Przy zwykłym suficie 12 agentów mieści się bez przewijania.
    let tall = body(m, open: true)
    #expect(tall.height <= WidgetLineLayout.bodyMax(band: WidgetR3Context().bandHeight))
  }

  /// Zamrożona lista przy rozwiniętej skorupie: rozwinięcie szuflady nie przestawia wierszy nad nią.
  @Test func szufladaNiePrzestawiaZamrozonychWierszy() {
    let m = model((0..<7).map { agent("a\($0)") })
    var f = WidgetLineFreeze()
    f.hold(body(m, open: false))
    let before = body(m, open: false, freeze: f).lines.map(\.id)
    let after = body(m, open: true, freeze: f)
    #expect(after.lines.map(\.id) == before && after.drawer.count == 2)
  }

  /// Prawy koniec prawego skrzydła (wejście kontrolera `withPeers`): bez Maków pas jak przedtem (sama sowa albo nic);
  /// z Makami jedna grupa `[znaki…, sowa]`, sowa raz; głowy osoby nie ma w żadnym stanie (pytania liczy sowa).
  @Test func prawySkrzydloZnakiMakowISowaBezGlowy() {
    var base = WidgetViewState.empty
    base.right = [.tab(id: "a", name: "A", hue: .green, dimmed: false)]
    base.rightWing = WidgetBandLayout.width(base.right)
    let mac = MacSignCell(peerId: "p1", label: "1", name: "Studio")
    let ask = MultiplayerBandAsk(peerId: "p2", metal: "gold", count: 1, questionId: "q1")
    let owl = MacWingOwl(dot: false, count: 1)
    // Bez Maków: pas bez zmian, także z pytaniem osoby; z sową tylko sowa.
    for person: MultiplayerBandAsk? in [nil, ask] {
      #expect(base.withPeers([], person: person, budget: 400) == base)
      let s = base.withPeers([], person: person, owl: owl, budget: 400)
      #expect(s == base.withOwl(owl))
      guard case let .macs(w)? = s.right.last else { Issue.record("brak sowy"); continue }
      #expect(w.cells == [.owl(owl)])
    }
    // Jeden Mac: jedna komórka znaku; z sową kolejność [znak, sowa]; pytanie osoby niczego nie dokłada.
    for person: MultiplayerBandAsk? in [nil, ask] {
      let one = base.withPeers([mac], person: person, budget: 400)
      #expect(one.right.count == base.right.count + 1 && Array(one.right.prefix(1)) == base.right)
      guard case let .macs(w1)? = one.right.last else { Issue.record("brak znaku"); continue }
      #expect(w1.cells == [.mac(mac)] && w1.more == 0)
      let both = base.withPeers([mac], person: person, owl: owl, budget: 400)
      #expect(both.right.count == base.right.count + 1)
      guard case let .macs(w2)? = both.right.last else { Issue.record("brak grupy"); continue }
      #expect(w2.cells == [.mac(mac), .owl(owl)])
      #expect(both.rightWing == base.rightWing + WidgetLayout.dotGap + MacWing.cellsWidth(2))
      #expect(both.rightWing == WidgetBandLayout.width(both.right))
      // Lewe skrzydło nietknięte.
      #expect(both.left == base.left && both.leftWing == base.leftWing)
    }
  }

  /// Grupa nie przekracza budżetu: nadmiar znaków idzie do `+N`, sowa zostaje zawsze i stoi raz, na końcu grupy.
  @Test func prawySkrzydloBudzetIPlusN() {
    let base = WidgetViewState.empty
    let owl = MacWingOwl(dot: true, count: 0)
    let macs = (1...7).map { MacSignCell(peerId: "p\($0)", label: "\($0)", name: "Mac \($0)") }
    for budget: CGFloat in [168, 192, 216] {
      let s = base.withPeers(macs, owl: owl, budget: budget)
      guard case let .macs(w)? = s.right.last else { Issue.record("brak grupy"); continue }
      #expect(w.width <= budget, "\(budget)")
      #expect(w.more > 0 && w.cells.count + w.more == macs.count + 1)
      #expect(w.cells.last == .owl(owl))
      #expect(w.cells.filter { if case .owl = $0 { return true }; return false }.count == 1)
      #expect(w.firstHidden != nil)
    }
  }

  /// Menu agenta, podpowiedź pinezki i notki mówią Pin / Unpin / Pinned; etykieta pod pasem też.
  @Test func slowaPrzypinania() {
    #expect(WidgetFollowCopy.follow == "Pin" && WidgetFollowCopy.unfollow == "Unpin" && WidgetFollowCopy.following == "Pinned")
    let words = [WidgetFollowCopy.follow, WidgetFollowCopy.unfollow, WidgetFollowCopy.following, WidgetFollowCopy.limitText,
                 WidgetFollowCopy.failedText, WidgetFollowCopy.via("Docs"), WidgetFollowCopy.count(0), WidgetFollowCopy.count(3)]
    #expect(words.allSatisfy { !$0.lowercased().contains("follow") })
    #expect(WidgetViewState.pinnedWords("Following: Deck — working") == "Pinned: Deck — working")
    #expect(WidgetViewState.pinnedWords("Deck · phase 2 of 4") == "Deck · phase 2 of 4")
  }
}
