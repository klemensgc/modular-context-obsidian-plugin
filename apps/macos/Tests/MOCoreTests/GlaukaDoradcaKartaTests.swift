// Karta doradcy przy postaci: jedna postać wybranego doradcy (bez drugiej, małej obok) i miejsce lewej powierzchni,
// które mieści się w panelu także wtedy, gdy postać stoi przy dolnej krawędzi ekranu. Wygląd potwierdzają kadry
// uprzęży.
import CoreGraphics
import Testing
@testable import MOCore

@Suite struct GlaukaDoradcaKartaTests {
  /// Stoi sam doradca → bez drugiej postaci. Doradca bez arkusza (stoi Glauka) → mała postać mówi, kto odpowie.
  @Test func badgeOnlyWhenFigureIsSomeoneElse() {
    for id in ["first-principles", "understanding", "offer", "leverage"] {
      let fig = GlaukaPerspectiveFigure.pick(advisorId: id, advisorSheet: "S", hostSheet: "G")
      #expect(!GlaukaPerspectiveFigure.showsBadge(perspectiveId: id, figureId: fig.id), "\(id): jedna postać")
      let noSheet = GlaukaPerspectiveFigure.pick(advisorId: id, advisorSheet: String?.none, hostSheet: "G")
      #expect(GlaukaPerspectiveFigure.showsBadge(perspectiveId: id, figureId: noSheet.id), "\(id): stoi Glauka")
    }
    #expect(!GlaukaPerspectiveFigure.showsBadge(perspectiveId: nil, figureId: "glauka"))
    #expect(!GlaukaPerspectiveFigure.showsBadge(perspectiveId: Advisor.hostId, figureId: "glauka"))
  }

  /// Każde położenie postaci w panelu: ramka powierzchni leży w panelu i sięga dolną krawędzią najwyżej do dołu
  /// postaci, gdy panel rozciąga się nad postacią (karta od góry postaci w dół wyszłaby poza panel i byłaby ucięta).
  @Test func slotStaysInsidePanel() {
    let oh = GlaukaFloatPlacement.owl.height, ph: CGFloat = 580, m: CGFloat = 4
    for above in [false, true] {
      for below in [false, true] {
        let owlTop = above ? ph - oh - m : m
        let s = GlaukaSurface.slot(owlTop: owlTop, owlHeight: oh, panelHeight: ph, below: below, above: above)
        #expect(s.y >= 0 && s.y + s.height <= ph, "above=\(above) below=\(below): \(s)")
        #expect(s.alignBottom == above)
        if above {
          #expect(s.y + s.height == (below ? owlTop - GlaukaSurface.gap : owlTop + oh))
        } else {
          #expect(s.y == (below ? owlTop + oh + GlaukaSurface.gap : owlTop) && s.y + s.height == ph)
        }
      }
    }
  }
}
