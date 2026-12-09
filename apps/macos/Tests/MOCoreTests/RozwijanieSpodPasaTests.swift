// ROZWIJANIE (pas z kropkami stoi w miejscu, treść wysuwa się spod niego): kryteria, które da się sprawdzić bez okna.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

/// 16″ „więcej miejsca” (przykładowa rozdzielczość): 2056×1329, wcięcie 918…1138, pas 38.
private let mac16 = NotchGeometry(screen: NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38)))!
/// 14″ z ekranem nie w (0,0) (drugi monitor jako główny).
private let mac14 = NotchGeometry(screen: NotchScreenInfo(
  displayID: 2, isBuiltin: true, frame: CGRect(x: -1512, y: -200, width: 1512, height: 982), safeAreaTop: 32,
  auxiliaryTopLeft: CGRect(x: -1512, y: 750, width: 656, height: 32),
  auxiliaryTopRight: CGRect(x: -656, y: 750, width: 656, height: 32)))!

private let skrzydla: [(CGFloat, CGFloat)] = [(0, 0), (11, 35), (50, 35), (120, 60), (180, 140)]
private let ciala: [CGFloat] = [0, 60, 167, 282, 640]

@Suite struct RozwijanieSpodPasaTests {
  // K2: górna krawędź skorupy i okna = górna krawędź ekranu w spoczynku i po rozwinięciu (każda wysokość).
  @Test(arguments: [mac16, mac14]) func goraSkorupyIOknaPrzyklejonaDoEkranu(g: NotchGeometry) {
    for (l, r) in skrzydla {
      let rest = g.restingShell(left: l, right: r)
      #expect(g.topInset(of: rest) == 0)
      #expect(g.topInset(of: g.panelFrame(forShell: rest)) == 0)
      for b in ciala {
        let ex = g.expandedShell(bodyHeight: b, left: l, right: r)
        #expect(g.topInset(of: ex) == 0)
        #expect(g.topInset(of: g.panelFrame(forShell: ex)) == 0)
        // Rośnie wyłącznie w dół: dół rozwiniętej poniżej (albo równo z) dołu spoczynku.
        #expect(ex.minY <= rest.minY)
      }
    }
  }

  // K1 (geometria): skrzydła pasa w tych samych punktach ekranu w spoczynku i po rozwinięciu — i w tej samej
  // odległości od górnej krawędzi okna (host SwiftUI liczy y od góry okna), w całości wewnątrz obu skorup.
  @Test(arguments: [mac16, mac14]) func pasNieruchomyWzgledemOknaIEkranu(g: NotchGeometry) {
    for (l, r) in skrzydla {
      let a = g.wingAnchors(left: l, right: r)
      let rest = g.restingShell(left: l, right: r)
      let restPanel = g.panelFrame(forShell: rest)
      for b in ciala {
        let ex = g.expandedShell(bodyHeight: b, left: l, right: r)
        let exPanel = g.panelFrame(forShell: ex)
        for w in [a.left, a.right] {
          #expect(restPanel.maxY - w.maxY == exPanel.maxY - w.maxY)
          #expect(restPanel.maxY - w.maxY == 0)
          #expect(w.minX - restPanel.minX == w.minX - exPanel.minX)
          if w.width > 0 {
            #expect(rest.insetBy(dx: -0.01, dy: -0.01).contains(w))
            #expect(ex.insetBy(dx: -0.01, dy: -0.01).contains(w))
          }
        }
        // Pas (górne `bandHeight` skorupy) zaczyna się na tej samej wysokości ekranu.
        #expect(ex.maxY == rest.maxY)
        #expect(ex.height >= g.bandHeight)
      }
    }
  }

  // Host SwiftUI ma stałą wysokość ekranu: każda skorupa (z dopiskiem etykiety tabu) mieści się w nim, więc
  // rozwinięcie nie zmienia rozmiaru hosta.
  @Test(arguments: [mac16, mac14]) func hostOWysokosciEkranuMiesciKazdaSkorupe(g: NotchGeometry) {
    let tab = WidgetListLayout.tabLabelGap + WidgetListLayout.tabLabel + 2
    for b in ciala + [WidgetLineLayout.bodyMax(band: g.bandHeight), 5_000] {
      let ex = g.expandedShell(bodyHeight: b, left: 0, right: 0)
      #expect(ex.height <= WidgetLineLayout.ceiling(screenHeight: g.screen.frame.height))
      #expect(g.panelFrame(forShell: ex).height <= g.screen.frame.height)
    }
    #expect(g.panelFrame(forShell: g.restingShell).height + tab <= g.screen.frame.height)
  }

  // K3/zwijanie: okno maleje dopiero po ruchu skorupy (wcześniej 380 ms < 400 ms krzywej ucinało ok. 2 pt).
  // TEMPO 16.11: krzywa 0,20 s → zmniejszenie okna po 240 ms (liczone z krzywej, nie stała).
  @Test func oknoMalejeDopieroPoKrzywej() {
    #expect(Double(WidgetCurve.expand.settleMs) > WidgetCurve.expand.duration * 1000)
    #expect(WidgetCurve.expand.settleMs == 240)
    #expect(WidgetCurve.listChange.settleMs == 340)
  }

  // K4: przełącznik stylu odsłaniania.
  @Test func stylOdslanianiaZUserDefaults() {
    #expect(WidgetRevealStyle.defaultsKey == "widget.reveal.style")
    #expect(WidgetRevealStyle(defaultsValue: nil) == .curtain)
    #expect(WidgetRevealStyle(defaultsValue: "curtain") == .curtain)
    #expect(WidgetRevealStyle(defaultsValue: "drawer") == .drawer)
    #expect(WidgetRevealStyle(defaultsValue: " Drawer ") == .drawer)
    #expect(WidgetRevealStyle(defaultsValue: "szuflada") == .curtain)
    #expect(WidgetRevealStyle(defaultsValue: "") == .curtain)
  }

  // Strażnicy źródła: przyczyny zmierzone w uprzęży nie wracają.
  @Test func hostStalejWysokosciPrzypietyDoGory() throws {
    let panel = try zrodlo("Sources/moduleONE/Widget/NotchPanel.swift")
    #expect(!panel.contains("v.autoresizingMask = [.width, .height]"))
    #expect(panel.contains("var contentHeight: CGFloat?"))
    #expect(panel.contains("let f = CGRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)"))
    let kontroler = try zrodlo("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(kontroler.contains("p.shell.contentHeight = g?.screen.frame.height"))
    #expect(kontroler.contains("WidgetRevealStyle(defaultsValue: UserDefaults.standard.string(forKey: WidgetRevealStyle.defaultsKey))"))
  }

  @Test func trescWStalymPoluPodPasem() throws {
    let v = try zrodlo("Sources/moduleONE/Widget/WidgetView.swift")
    #expect(v.contains(".transition(revealTransition)"))
    #expect(v.contains("case .curtain: return .opacity"))
    #expect(v.contains("case .drawer: return .move(edge: .top)"))
    #expect(v.contains("static let settleMs = WidgetCurve.expand.settleMs"))
    // Pole treści przycięte do własnej ramki (rośnie ze skorupą), treść nie wchodzi na pas.
    let pole = try #require(v.range(of: "ZStack(alignment: .top) {"))
    let reszta = v[pole.upperBound...]
    let clip = try #require(reszta.range(of: ".clipped()"))
    let koniecSkorupy = try #require(reszta.range(of: ".frame(width: canvas.shellWidth, height: canvas.shellHeight, alignment: .top)"))
    #expect(clip.lowerBound < koniecSkorupy.lowerBound)
  }
}
