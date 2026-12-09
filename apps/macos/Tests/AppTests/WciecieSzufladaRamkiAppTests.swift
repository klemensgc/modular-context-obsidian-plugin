// Wcięcie, szuflada „Others” z wieloma agentami: prawdziwy `WidgetView` w oknie poza ekranem (nigdy nie wysuwanym),
// ramki wierszy zbierane tą samą akcją `rowFrames`, którą dostaje kontroler. Po przewinięciu szuflady wiersze ukryte nad
// jej oknem nie mogą zgłaszać ramek nad widocznymi wierszami: kursor i prawy klik na widocznym wierszu trafiają w ten
// wiersz, nie w agenta schowanego w szufladzie.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · ramki przewiniętej szuflady Others")
struct WciecieSzufladaRamkiAppTests {
  private static let screen = NotchScreenInfo(
    displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

  private func agent(_ id: String, _ group: String, _ name: String, now: String? = nil, last: Double) -> WidgetAgent {
    var a = WidgetAgent(id: id, name: name, group: group, lastActive: last, inPlugin: true)
    if let now { a.report = WidgetReport(now: now, question: "") }
    return a
  }

  /// Pięć wierszy listy i `extra` agentów pod „Others” (rozwiniętą).
  private func state(extra: Int) -> (WidgetViewState, WidgetCanvas, NotchGeometry) {
    let g = NotchGeometry(screen: Self.screen)!
    var all = [agent("w1", "working", "Deck", now: "Reading the style guide", last: 600_000),
               agent("main", "working", "Main", now: "Editing pricing-page.ts", last: 700_000),
               agent("job", "working", "Background job", now: "Rebuilding the search index", last: 640_000),
               agent("notes", "idle", "Notes", last: 100_000), agent("inv", "done", "Invoices", last: 150_000)]
    for i in 0..<extra { all.append(agent("x\(i)", "idle", "Agent \(i)", last: 90_000 - Double(i) * 1_000)) }
    var s = AgentsSnapshot(now: 1_000_000, agents: all)
    s.mine = WidgetMine(visible: all.map { $0.id }, others: [], pins: [:])
    s.mine?.unseenKnown = true
    s.glauka = false
    let m = WidgetModel(snapshot: s)
    var r3 = WidgetR3Context()
    r3.bandHeight = g.bandHeight
    r3.cellWidth = SurfaceUI.cellWidth
    r3.glaukaCharacter = false
    r3.ceiling = WidgetLineLayout.ceiling(screenHeight: Self.screen.frame.height)
    var i = WidgetInteraction()
    i.othersOpen = true
    func make() -> WidgetViewState {
      WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up, interaction: i, r3: r3)
    }
    var st = make()
    r3.listWidth = max(200, g.expandedWidth(left: g.wingWidth(st.leftWing), right: g.wingWidth(st.rightWing))
      - 2 * WidgetLineLayout.rowEdge)
    st = make()
    let (lw, rw) = (g.wingWidth(st.leftWing), g.wingWidth(st.rightWing))
    let shell = g.expandedShell(bodyHeight: st.bodyHeight, left: lw, right: rw)
    let panel = g.panelFrame(forShell: shell)
    let anchors = g.wingAnchors(left: lw, right: rw)
    let canvas = WidgetCanvas(shellWidth: shell.width, shellHeight: shell.height, bandHeight: g.bandHeight,
                              radius: 14, ear: 9, leftWing: lw, rightWing: rw, bandPadding: g.metrics.bandPadding,
                              shellX: shell.minX - panel.minX, leftWingX: anchors.left.minX - panel.minX,
                              rightWingX: anchors.right.minX - panel.minX)
    return (st, canvas, g)
  }

  private func spin(_ host: NSView, _ n: Int = 15) {
    for _ in 0..<n {
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
  }

  private func scrollViews(in v: NSView) -> [NSScrollView] {
    (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap { scrollViews(in: $0) }
  }

  @Test func przewinietaSzufladaNieZaslaniaWidocznychWierszy() throws {
    let (st, canvas, _) = state(extra: 30)
    let body = try #require(st.body?.lines)
    #expect(body.drawerScrolls, "szuflada ma się przewijać, inaczej test niczego nie sprawdza")
    let drawerIds = Set(body.drawer.map(\.id))
    let listIds = Set(body.lines.map(\.id))
    #expect(!drawerIds.isEmpty && !listIds.isEmpty)

    var frames: [String: CGRect] = [:]
    var actions = WidgetActions()
    actions.rowFrames = { frames = $0 }
    let size = NSSize(width: 640, height: canvas.shellHeight + 30)
    let v = WidgetView(state: st, canvas: canvas, animate: false, actions: actions)
      .frame(width: size.width, height: canvas.shellHeight)
    // Okno nigdy nie jest wysuwane na ekran: służy tylko układowi i geometrii.
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                     defer: false)
    let host = NSHostingView(rootView: v)
    host.frame = NSRect(origin: .zero, size: size)
    w.contentView = host
    spin(host)

    func check(_ stage: String) {
      let list = frames.filter { listIds.contains($0.key) }
      let drawer = frames.filter { drawerIds.contains($0.key) }
      #expect(list.count == listIds.count, "\(stage): wiersze listy zgłaszają ramki")
      #expect(!drawer.isEmpty, "\(stage): widoczne wiersze szuflady zgłaszają ramki")
      let listBottom = list.values.map(\.maxY).max() ?? 0
      for (id, d) in drawer {
        #expect(d.minY >= listBottom - 0.5, "\(stage): ramka \(id) z szuflady nad widocznymi wierszami: \(d)")
      }
      // Kursor nad środkiem widocznego wiersza trafia w ten wiersz, nie w agenta z szuflady.
      for (id, r) in list {
        let hit = WidgetHoverIntent.hit(point: CGPoint(x: r.midX, y: r.midY), headers: frames, preferred: nil)
        #expect(hit == id, "\(stage): punkt nad \(id) rozwiązał się do \(hit ?? "nil")")
      }
      // Szuflada nie zgłasza ramek poza swoim oknem (pod ostatnim widocznym wierszem też nie).
      let window = drawer.values.reduce(CGRect.null) { $0.union($1) }
      #expect(window.height <= body.drawerHeight + 0.5, "\(stage): ramki szuflady wychodzą poza jej okno: \(window)")
    }
    check("przed przewinięciem")

    let sv = try #require(scrollViews(in: host).first, "szuflada bez przewijanego widoku")
    let doc = try #require(sv.documentView)
    let maxY = doc.bounds.height - sv.contentView.bounds.height
    #expect(maxY > 0)
    sv.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? maxY : 0))
    sv.reflectScrolledClipView(sv.contentView)
    spin(host)
    #expect(abs(sv.contentView.bounds.origin.y - (doc.isFlipped ? maxY : 0)) < 1, "szuflada nie przewinęła się")
    check("po przewinięciu")
    // Agent z samego dołu szuflady jest teraz widoczny i ma ramkę; ten z góry zniknął z ramek.
    #expect(frames[body.drawer.last!.id] != nil)
    #expect(frames[body.drawer.first!.id] == nil)
    w.contentView = nil
  }
}
