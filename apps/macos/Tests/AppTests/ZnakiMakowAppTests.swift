// Znaki Twoich Maków przy wcięciu: prawdziwy `WidgetController` (komórki z tej samej drogi co sterownik pasa,
// `setMacCells`) i prawdziwy `MacWingView` narysowany do bitmapy poza ekranem (bez okna, bez dźwięku).
//   · aktywny własny Mac daje jeden znak na prawym końcu prawego skrzydła, lewe skrzydło bez zmian;
//   · znak i sowa People stoją w jednej grupie, sowa raz, głowy osoby nie ma;
//   · znak jest narysowany (piksele w pierwszej komórce), a grupa ma szerokość z układu.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · znaki Twoich Maków")
struct ZnakiMakowAppTests {
  private static let now: Double = 60_000_000

  private func controller() -> WidgetController {
    let c = WidgetController()
    c.hiddenAgents = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    c.commands = WidgetCommandClient { _, _, done in done(200, Data("{\"ok\":true}".utf8)) }
    c.linkChanged(.up)
    return c
  }

  private func snapshot() -> AgentsSnapshot {
    let a = WidgetAgent(id: "p:1", name: "Main", group: "working", detailKind: "doing", detailText: "Working",
                        lastActive: Self.now - 5_000, inPlugin: true)
    var s = AgentsSnapshot(now: Self.now, agents: [a])
    s.mine = WidgetMine(visible: ["p:1"], others: [])
    s.mine?.unseenKnown = true
    s.glauka = false
    return s
  }

  private func wing(_ c: WidgetController) -> MacWing? {
    for i in c.viewState.right { if case let .macs(w) = i { return w } }
    return nil
  }

  /// Piksele nieprzezroczyste w pasie `x0..<x1` (punkty) bitmapy widoku.
  private func inked(_ view: some View, size: CGSize, from x0: CGFloat, to x1: CGFloat) -> Int {
    let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 0 }
    host.cacheDisplay(in: host.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / max(1, size.width)
    var n = 0
    for x in Int(x0 * scale)..<min(rep.pixelsWide, Int(x1 * scale)) {
      for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 { n += 1 }
    }
    return n
  }

  @Test func aktywnyWlasnyMacDajeJedenZnakObokSowy() throws {
    let c = controller()
    c.received(snapshot())
    let before = c.viewState
    #expect(wing(c) == nil, "bez Maków i bez sowy prawy koniec skrzydła wolny")

    let mac = MacSignCell(peerId: "peer_0000000000000001", label: "1", name: "Studio", kind: .studio)
    c.setMacCells([mac])
    let w1 = try #require(wing(c))
    #expect(w1.cells == [.mac(mac)] && w1.more == 0)
    #expect(c.viewState.left == before.left && c.viewState.leftWing == before.leftWing, "lewe skrzydło bez zmian")
    #expect(c.viewState.rightWing > before.rightWing)

    // Ten sam pas po wyłączeniu (sterownik daje pustą listę): jak przedtem.
    c.setMacCells([])
    #expect(wing(c) == nil && c.viewState.rightWing == before.rightWing)
  }

  @Test func znakINarysowanyISowaRazWJednejGrupie() {
    let mac = MacSignCell(peerId: "peer_0000000000000001", label: "1", name: "Studio", kind: .studio)
    let owl = MacWingOwl(dot: false, count: 1)
    let s = WidgetViewState.empty.withPeers([mac], person: MultiplayerBandAsk(peerId: "p2", metal: "gold", count: 1,
                                                                              questionId: "q1"),
                                            owl: owl, budget: 192)
    guard case let .macs(w)? = s.right.last else { Issue.record("brak grupy"); return }
    #expect(w.cells == [.mac(mac), .owl(owl)], "znak, za nim sowa; bez głowy osoby")
    let size = CGSize(width: w.width, height: SurfaceTokens.macCell.height)
    let cell = SurfaceTokens.macCell.width
    let sign = inked(MacWingView(wing: w, animate: false), size: size, from: 0, to: cell)
    #expect(sign > 0, "znak Maca narysowany w pierwszej komórce")
    // Sama sowa: w miejscu, gdzie stał znak, stoi teraz sowa (grupa krótsza o jedną komórkę).
    let alone = MacWing(cells: [.owl(owl)])
    #expect(alone.width + SurfaceTokens.macCellGap + cell == w.width)
  }
}
