// Geometria Evict (WP2-03, D3 v2 §14.2): przeliczenie Cocoa → CG, onModule (stykanie krawędzią się nie liczy)
// i evictTarget (okno głównie na module → środek ekranu głównego, brzegiem → najmniejsze przesunięcie).
// Przykładowy układ: ekran główny 1728×1117 pt, moduł po lewej (CG x −800…0).
import CoreGraphics
import MOCore
import Testing

@Suite struct EvictGeometryTests {
  let primaryHeight: CGFloat = 1117
  /// Moduł 800×800 pt na lewo od ekranu głównego, górne krawędzie równo (CG).
  let module = CGRect(x: -800, y: 0, width: 800, height: 800)
  /// Widoczna część ekranu głównego w CG (bez paska menu 25 pt i Docka 0 pt).
  let vis = CGRect(x: 0, y: 25, width: 1728, height: 1092)

  @Test func cocoaNaCGOdwracaOsY() {
    #expect(cgRect(CGRect(x: 100, y: 200, width: 300, height: 400), primaryHeight: 1000) == CGRect(x: 100, y: 400, width: 300, height: 400))
    // Moduł w Cocoa: początek w lewym dolnym rogu ekranu głównego, górna krawędź modułu = górna krawędź głównego.
    #expect(cgRect(CGRect(x: -800, y: 317, width: 800, height: 800), primaryHeight: primaryHeight) == module)
    // Cały ekran główny w CG zaczyna się w (0,0).
    #expect(cgRect(CGRect(x: 0, y: 0, width: 1728, height: 1117), primaryHeight: primaryHeight).origin == .zero)
  }

  @Test func onModuleWymagaCoNajmniejDwochPunktow() {
    #expect(onModule(CGRect(x: -500, y: 30, width: 400, height: 300), module))                 // całe na module
    #expect(onModule(CGRect(x: -2, y: 100, width: 400, height: 300), module))                  // 2 pt zakładki
    #expect(!onModule(CGRect(x: -1, y: 100, width: 400, height: 300), module))                 // 1 pt — za mało
    #expect(!onModule(CGRect(x: 0, y: 100, width: 400, height: 300), module))                  // styka się krawędzią
    #expect(!onModule(CGRect(x: -500, y: 799, width: 400, height: 300), module))               // 1 pt w pionie
    #expect(!onModule(CGRect(x: 100, y: 100, width: 400, height: 300), module))                // rozłączne
    #expect(!onModule(CGRect(x: -900, y: 900, width: 50, height: 50), module))                 // pod modułem
  }

  @Test func oknoGlownieNaModuleIdzieNaSrodek() {
    // Okno w CG (−700,40) — całe na module.
    let r = CGRect(x: -700, y: 40, width: 700, height: 600)
    #expect(evictTarget(for: r, onto: vis, module: module) == CGPoint(x: (vis.midX - 350).rounded(), y: (vis.midY - 300).rounded()))
    #expect(evictTarget(for: r, onto: vis, module: module) == CGPoint(x: 514, y: 271))
    // Dokładnie połowa na module też liczy się jako „głównie”.
    let half = CGRect(x: -200, y: 100, width: 400, height: 300)
    #expect(evictTarget(for: half, onto: vis, module: module) == CGPoint(x: 664, y: 421))
  }

  @Test func oknoZahaczajaceBrzegiemPrzesuwaSieNajmniej() {
    let r = CGRect(x: -50, y: 100, width: 400, height: 300)                    // 50 pt na module, reszta na głównym
    #expect(evictTarget(for: r, onto: vis, module: module) == CGPoint(x: 0, y: 100))
    // Pod paskiem menu: y dociągnięte do vis.minY.
    let top = CGRect(x: -50, y: 5, width: 400, height: 300)
    #expect(evictTarget(for: top, onto: vis, module: module) == CGPoint(x: 0, y: 25))
  }

  @Test func oknoWiekszeNizEkranStajeWLewymGornymRoguWidocznejCzesci() {
    let r = CGRect(x: -700, y: 10, width: 3000, height: 2000)
    #expect(evictTarget(for: r, onto: vis, module: module) == CGPoint(x: vis.minX, y: vis.minY))
  }

  @Test func wynikZaokraglonyRozmiarBezZmian() {
    let r = CGRect(x: -790.4, y: 40.6, width: 301, height: 201)
    let p = evictTarget(for: r, onto: vis, module: module)
    #expect(p.x == p.x.rounded() && p.y == p.y.rounded())
    #expect(p == CGPoint(x: (864 - 150.5).rounded(), y: (571 - 100.5).rounded()))
    // Przestawione okno (ten sam rozmiar) nie stoi już na module.
    #expect(!onModule(CGRect(origin: p, size: r.size), module))
  }
}
