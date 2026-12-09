// NotchGeometryTests (WP-DESKTOP DT-3; K0-76, K0-77): wcięcie z `safeAreaInsets.top` i pasów auxiliary, ramki
// skorupy w spoczynku i po rozwinięciu, wybór ekranu spośród kilku (wbudowany z wcięciem; zewnętrzny i moduł nigdy).
//
// Dane wzorcowe: MacBook Pro 16″ w trybie „więcej miejsca” (standardowa rozdzielczość Apple 2056×1329, pasy 918 pt,
// wcięcie 220×38), wartości referencyjne sprzętu. 14″ (1512×982) i 16″ domyślny (1728×1117) to wartości poglądowe o tym samym kształcie
// (pasy symetryczne, wcięcie ok. 185–200 pt, `safeAreaInsets.top` 32 pt), NIEPOTWIERDZONE na sprzęcie (unknown) —
// testują logikę, nie konkretny model MacBooka.
import CoreGraphics
import Foundation
import MOCore
import Testing

/// Ekran wbudowany z symetrycznym wcięciem (pasy w układzie globalnym albo względnym).
private func builtin(_ w: CGFloat, _ h: CGFloat, notch: CGFloat, top: CGFloat, origin: CGPoint = .zero,
                     relativeAux: Bool = false, id: UInt32 = 1) -> NotchScreenInfo {
  let side = (w - notch) / 2
  let base = relativeAux ? CGPoint.zero : origin
  return NotchScreenInfo(
    displayID: id, isBuiltin: true, frame: CGRect(origin: origin, size: CGSize(width: w, height: h)), safeAreaTop: top,
    auxiliaryTopLeft: CGRect(x: base.x, y: base.y + h - top, width: side, height: top),
    auxiliaryTopRight: CGRect(x: base.x + side + notch, y: base.y + h - top, width: side, height: top))
}

/// 16″ „więcej miejsca”: screen[0] builtin frame=(0,0,2056,1329) top=38 aux L=(0,1291,918,38) R=(1138,1291,918,38).
private let mac16more = NotchScreenInfo(
  displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 2056, height: 1329), safeAreaTop: 38,
  auxiliaryTopLeft: CGRect(x: 0, y: 1291, width: 918, height: 38),
  auxiliaryTopRight: CGRect(x: 1138, y: 1291, width: 918, height: 38))
/// Moduł moduleONE: ekran 800×800 z lewej, bez wcięcia (przykład).
private let moduleScreen = NotchScreenInfo(
  displayID: 7, isBuiltin: false, frame: CGRect(x: -800, y: 529, width: 800, height: 800), safeAreaTop: 0,
  auxiliaryTopLeft: nil, auxiliaryTopRight: nil)
/// Zewnętrzny monitor 2560×1440 nad MacBookiem.
private let external = NotchScreenInfo(
  displayID: 9, isBuiltin: false, frame: CGRect(x: -200, y: 1329, width: 2560, height: 1440), safeAreaTop: 0,
  auxiliaryTopLeft: nil, auxiliaryTopRight: nil)
private let mac14 = builtin(1512, 982, notch: 186, top: 32)
private let mac16 = builtin(1728, 1117, notch: 200, top: 32)

@Suite struct NotchGeometryTests {
  // MARK: brak wcięcia → nil

  @Test func ekranBezSafeAreaToNil() {
    var s = mac14
    s.safeAreaTop = 0
    #expect(NotchGeometry(screen: s) == nil)
    #expect(NotchGeometry(screen: external) == nil)
    #expect(NotchGeometry(screen: moduleScreen) == nil)
  }

  @Test func brakPasaAlboPasyNiespojneToNil() {
    var l = mac14
    l.auxiliaryTopLeft = nil
    #expect(NotchGeometry(screen: l) == nil)
    var r = mac14
    r.auxiliaryTopRight = nil
    #expect(NotchGeometry(screen: r) == nil)
    var crossed = mac14                          // pasy zachodzą na siebie: wcięcie ujemne
    crossed.auxiliaryTopRight = CGRect(x: 600, y: 950, width: 912, height: 32)
    #expect(NotchGeometry(screen: crossed) == nil)
    var wide = mac14                             // „wcięcie” na pół ekranu: dane bez sensu
    wide.auxiliaryTopLeft = CGRect(x: 0, y: 950, width: 300, height: 32)
    wide.auxiliaryTopRight = CGRect(x: 1212, y: 950, width: 300, height: 32)
    #expect(NotchGeometry(screen: wide) == nil)
    var empty = mac14
    empty.auxiliaryTopLeft = .zero
    #expect(NotchGeometry(screen: empty) == nil)
  }

  // MARK: wartości wzorcowe

  @Test func wciecie16WiecejMiejsca() throws {
    let g = try #require(NotchGeometry(screen: mac16more))
    #expect(g.notch == CGRect(x: 918, y: 1291, width: 220, height: 38))
    #expect(g.bandHeight == 38)                       // z safeAreaInsets, nie 32 z makiety
    // Spoczynek (WIDGET2, ANIM): wcięcie 220 + 2 × (odstęp 10 + bok 18) + skrzydła; puste skrzydło 0 → 276.
    #expect(g.restingWidth == 276)
    #expect(g.restingShell == CGRect(x: 1028 - 138, y: 1329 - 38, width: 276, height: 38))
    #expect(g.restingWidth(wing: 35) == 346)                 // 3 kropki tabów: 3 × 7 + 2 × 7
    #expect(g.expandedWidth == 360)                          // najmniej 360 pt, jak powierzchnie
    #expect(g.expandedWidth(wing: 77) == 430)                // 6 tabów: skrzydło 77 → spoczynek 430 > 360
    #expect(g.expandedShell() == CGRect(x: 1028 - 180, y: 1329 - 38 - 167, width: 360, height: 38 + 167))
    #expect(g.expandedShell(bodyHeight: 100).height == 138)
    // Okno: stała szerokość z zapasem 120 pt na skrzydło (ANIM): 2 × (110 + 10 + 120 + 18 + ucho 9) = 534.
    #expect(g.panelFrame(forShell: g.restingShell) == CGRect(x: 1028 - 267, y: 1291, width: 534, height: 38))
  }

  @Test func wciecie14i16Pogladowe() throws {
    let a = try #require(NotchGeometry(screen: mac14))
    #expect(a.notch == CGRect(x: 663, y: 950, width: 186, height: 32))
    #expect(a.restingWidth == 242)                     // 186 + 2 × (10 + 18), puste skrzydła
    #expect(a.restingShell.midX == 756 && a.restingShell.maxY == 982 && a.restingShell.height == 32)
    let b = try #require(NotchGeometry(screen: mac16))
    #expect(b.notch.width == 200 && b.notch.midX == 864 && b.notch.minY == 1117 - 32)
    #expect(b.restingWidth == 256)
  }

  @Test func waskieWciecieSzerokoscZTresci() throws {
    let g = try #require(NotchGeometry(screen: builtin(1512, 982, notch: 120, top: 32)))
    #expect(g.restingWidth == 176)                     // 120 + 2 × 28: szerokość z treści, bez progu z makiety
    #expect(g.restingShell.midX == 756)
  }

  @Test func wciecieZawszePodSkorupaIStrefyKropekPoBokach() throws {
    for s in [mac14, mac16, mac16more] {
      let g = try #require(NotchGeometry(screen: s))
      for wing in [CGFloat(0), 35, 77] {
        for shell in [g.restingShell(wing: wing), g.expandedShell(wing: wing)] {
          #expect(shell.minX <= g.notch.minX && shell.maxX >= g.notch.maxX && shell.maxY == s.frame.maxY)
          let z = g.wingZones(inShell: shell, wing: wing)
          #expect(z.left.maxX <= g.notch.minX - g.metrics.notchGap && z.right.minX >= g.notch.maxX + g.metrics.notchGap)
          #expect(z.left.width == g.wingWidth(wing) && z.right.width == g.wingWidth(wing))
          #expect(z.left.height == g.bandHeight && z.left.maxY == s.frame.maxY)
        }
      }
    }
  }

  // MARK: ekran poza (0,0) — pasy globalne albo względne (niepotwierdzone na sprzęcie)

  @Test func ekranWbudowanyPozaPoczatkiemUkladu() throws {
    let origin = CGPoint(x: -1512, y: -300)
    let globalAux = builtin(1512, 982, notch: 186, top: 32, origin: origin)
    let relativeAux = builtin(1512, 982, notch: 186, top: 32, origin: origin, relativeAux: true)
    let g1 = try #require(NotchGeometry(screen: globalAux))
    let g2 = try #require(NotchGeometry(screen: relativeAux))
    let expected = CGRect(x: -1512 + 663, y: -300 + 950, width: 186, height: 32)
    #expect(g1.notch == expected && g2.notch == expected)
    #expect(g1.restingShell == g2.restingShell && g1.restingShell.maxY == 682)
    let right = builtin(1728, 1117, notch: 200, top: 32, origin: CGPoint(x: 2560, y: 0), relativeAux: true)
    #expect(try #require(NotchGeometry(screen: right)).notch.midX == 2560 + 864)
  }

  @Test func skorupaNieWychodziPozaEkran() throws {
    // Wcięcie (teoretycznie) blisko lewej krawędzi: skorupa przesunięta w prawo, wcięcie nadal pod nią.
    let s = NotchScreenInfo(
      displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 800, height: 600), safeAreaTop: 30,
      auxiliaryTopLeft: CGRect(x: 0, y: 570, width: 60, height: 30),
      auxiliaryTopRight: CGRect(x: 200, y: 570, width: 600, height: 30))
    let g = try #require(NotchGeometry(screen: s))
    let e = g.expandedShell()
    #expect(e.minX >= g.metrics.screenMargin + g.metrics.ear)
    #expect(e.minX <= g.notch.minX)
  }

  // MARK: wybór ekranu spośród kilku

  @Test func wyborEkranuWbudowanegoZWcieciem() throws {
    #expect(NotchScreenPick.choose([external, mac16more, moduleScreen])?.screen == mac16more)
    #expect(NotchScreenPick.choose([moduleScreen, mac16more])?.screen.displayID == 1)
    #expect(NotchScreenPick.absence([external, mac16more, moduleScreen]) == nil)
  }

  // bez wcięcia widget działa na pasie zastępczym u góry na środku, nie znika.

  @Test func bezWcieciaPasZastepczyNaWbudowanym() throws {
    var flat = mac14                                                           // starszy MacBook / „poniżej kamery”
    flat.safeAreaTop = 0
    flat.auxiliaryTopLeft = nil
    flat.auxiliaryTopRight = nil
    flat.menuBarHeight = 24
    let g = try #require(NotchScreenPick.choose([flat, external]))
    #expect(g.isVirtual && g.screen == flat)                                   // wbudowany ma pierwszeństwo przed monitorem
    #expect(g.notch == CGRect(x: 756, y: 982 - 24, width: 0, height: 24))
    #expect(NotchScreenPick.absence([flat, external]) == .noNotch)
    #expect(NotchScreenPick.chooseNotch([flat, external]) == nil)
  }

  @Test func zamknietaKlapaPasNaMonitorzeNigdyNaModule() throws {
    let g = try #require(NotchScreenPick.choose([external, moduleScreen]))
    #expect(g.isVirtual && g.screen == external)
    #expect(NotchScreenPick.absence([external, moduleScreen]) == .noBuiltin)
    // Moduł bywa pierwszy na liście — i tak go pomijamy (800 pt < `minVirtualWidth`).
    #expect(try #require(NotchScreenPick.choose([moduleScreen, external])).screen == external)
    #expect(NotchScreenPick.choose([moduleScreen]) == nil)
    #expect(NotchScreenPick.choose([]) == nil && NotchScreenPick.absence([]) == .noBuiltin)
  }

  @Test func zewnetrznyZSafeAreaDostajePasZastepczyNieWciecie() throws {
    // wcięcie tylko na ekranie MacBooka, nawet gdyby zewnętrzny je zgłosił; dostaje pas zastępczy.
    var odd = mac14
    odd.isBuiltin = false
    let g = try #require(NotchScreenPick.choose([odd, external]))
    #expect(g.isVirtual && g.notch.width == 0)
  }

  @Test func pasZastepczyGeometria() throws {
    // Monitor 2560×1440 nad MacBookiem (origin −200, 1329), pasek menu 25 pt.
    var ext = external
    ext.menuBarHeight = 25
    let g = try #require(NotchGeometry.virtual(screen: ext))
    #expect(g.bandHeight == 25 && g.notch.midX == 1080 && g.notch.maxY == 1329 + 1440)
    let r = g.restingShell
    #expect(g.topInset(of: r) == 0 && r.height == 25 && r.midX == 1080)
    #expect(abs(r.width - 2 * (10 + 18)) < 0.001)                              // puste skrzydła: same odstępy i boki
    let e = g.expandedShell(bodyHeight: 167)
    #expect(g.topInset(of: e) == 0 && e.width == 360 && e.midX == 1080 && e.height == 25 + 167)
    let p = g.panelFrame(forShell: e)
    #expect(p.midX == 1080 && p.minX >= ext.frame.minX && p.maxX <= ext.frame.maxX)
    // Skrzydła po obu stronach środka, bez nakładania.
    let (l, rr) = g.wingAnchors(left: 40, right: 60)
    #expect(l.maxX == 1070 && rr.minX == 1090)
  }

  @Test func pasZastepczyBezOdczytuPaskaMenu() throws {
    #expect(try #require(NotchGeometry.virtual(screen: external)).bandHeight == NotchGeometry.fallbackBandHeight)
    var odd = external
    odd.menuBarHeight = 900                                                    // absurd → zapas
    #expect(try #require(NotchGeometry.virtual(screen: odd)).bandHeight == NotchGeometry.fallbackBandHeight)
    var zero = external
    zero.frame = .zero
    #expect(NotchGeometry.virtual(screen: zero) == nil)
    #expect(try #require(NotchGeometry(screen: mac16more)).isVirtual == false)
  }
}

// MARK: - NOTCH-pozycja (14.11): skorupa od y = 0 ekranu, nad paskiem menu, kliknięcia poza korpusem przechodzą

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/NotchGeometryTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Źródło bez komentarzy liniowych (strażniki kodu, nie opisów).
private func kod(_ rel: String) throws -> String {
  let src = try String(contentsOf: ekranik.appendingPathComponent(rel), encoding: .utf8)
  return src.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
    if let r = line.range(of: "//") { return line[..<r.lowerBound] }
    return line
  }.joined(separator: "\n")
}

@Suite struct NotchPozycjaTests {
  /// Wartości referencyjne 16″ w trybie „więcej miejsca”: 2056×1329 pt, safeAreaInsets.top 38, aux L (0,1291,918,38),
  /// aux R (1138,1291,918,38) → wcięcie x 918…1138 (220 pt). Ekran wbudowany jest ekranem głównym (Quartz y = 0 u góry).
  @Test func spoczynekNaPomiarze16() throws {
    let g = try #require(NotchGeometry(screen: mac16more))
    let r = g.restingShell
    #expect(g.topInset(of: r) == 0)                       // od samej góry ekranu, nie pod paskiem menu
    #expect(r.height == 38)                               // dokładnie safeAreaInsets.top
    #expect(r.midX == 1028)                               // środek wcięcia
    #expect(r.width == 276)                               // wcięcie 220 + 2 × (10 + 18), pusty pas
    #expect(r.minX < g.notch.minX && r.maxX > g.notch.maxX && r.maxY == g.notch.maxY && r.minY == g.notch.minY)
    // Okno panelu w układzie CGWindowList (to, co mierzy uprząż): Y = 0, X = 1028 − 267, 534 × 38 (ANIM: stała
    // szerokość okna, skorupa zmienia się w nim).
    let q = NotchGeometry.quartzRect(g.panelFrame(forShell: r), primaryHeight: 1329)
    #expect(q == CGRect(x: 761, y: 0, width: 534, height: 38))
    #expect(q.midX == 1028)
  }

  @Test func rozwiniecieRosnieWDolOdGory() throws {
    let g = try #require(NotchGeometry(screen: mac16more))
    let e = g.expandedShell(bodyHeight: 167)
    #expect(g.topInset(of: e) == 0 && e.height == 38 + 167 && e.midX == 1028)
    #expect(e.contains(CGPoint(x: g.notch.midX, y: g.notch.midY)))      // wcięcie dalej na górze skorupy
    let q = NotchGeometry.quartzRect(g.panelFrame(forShell: e), primaryHeight: 1329)
    #expect(q == CGRect(x: 1028 - 267, y: 0, width: 534, height: 205))   // zgłoszenie miało y = 39
  }

  @Test func spoczynek14Cali() throws {
    // 14″: 1512×982, wcięcie ok. 185×32 (poglądowe, niepotwierdzone na sprzęcie).
    let s = builtin(1512, 982, notch: 185, top: 32)
    let g = try #require(NotchGeometry(screen: s))
    #expect(g.notch.width == 185 && g.notch.height == 32 && g.notch.midX == 756)
    let r = g.restingShell
    #expect(g.topInset(of: r) == 0 && r.height == 32 && r.midX == 756 && r.width == 185 + 56)
    #expect(NotchGeometry.quartzRect(r, primaryHeight: 982).minY == 0)
    let e = g.expandedShell()
    #expect(g.topInset(of: e) == 0 && e.width == 360 && e.midX == 756)
  }

  @Test func ekranBezWciecia() {
    #expect(NotchGeometry(screen: moduleScreen) == nil)    // USB Display modułu
    #expect(NotchGeometry(screen: external) == nil)        // monitor
    #expect(NotchScreenPick.choose([moduleScreen, external])?.isVirtual == true)   // pas zastępczy, nie brak
  }

  @Test func ekranWbudowanyNieGlownyMaYZeroWzgledemSwojejGory() throws {
    // Monitor główny 2560×1440 u góry, MacBook pod nim: Quartz y skorupy = wysokość głównego − maxY ekranu MacBooka.
    let s = builtin(1512, 982, notch: 185, top: 32, origin: CGPoint(x: 0, y: -982))
    let g = try #require(NotchGeometry(screen: s))
    #expect(g.topInset(of: g.restingShell) == 0)
    #expect(NotchGeometry.quartzRect(g.restingShell, primaryHeight: 1440).minY == 1440)
  }

  @Test func trafienieTylkoWKorpusSkorupy() throws {
    let g = try #require(NotchGeometry(screen: mac16more))
    let s = g.restingShell, r = g.metrics.restingRadius
    func hit(_ x: CGFloat, _ y: CGFloat) -> Bool { NotchGeometry.shellContains(CGPoint(x: x, y: y), shell: s, radius: r) }
    #expect(hit(s.midX, s.midY))                           // środek (wcięcie)
    #expect(hit(s.minX + 1, s.maxY - 1))                   // górny lewy róg: płaski, trafia
    #expect(!hit(s.minX - 5, s.maxY - 1))                  // ucho / pas menu obok: przechodzi
    #expect(!hit(s.maxX + 5, s.maxY - 1))
    #expect(!hit(s.minX + 0.5, s.minY + 0.5))              // poza łukiem dolnego rogu: przechodzi
    #expect(!hit(s.maxX - 0.5, s.minY + 0.5))
    #expect(hit(s.minX + r, s.minY + 0.5))                 // pod łukiem, przy dolnej krawędzi
    #expect(!hit(s.midX, s.minY - 1))                      // pod skorupą (pulpit)
    #expect(!NotchGeometry.shellContains(.zero, shell: .zero, radius: 14))
  }

  @Test func poziomOknaNadPaskiemMenuPodRozwijanymiMenu() {
    #expect(NotchWindowLevel.panel == 27)                  // mainMenu (24) + 3
    #expect(NotchWindowLevel.panel >= NotchWindowLevel.minimum && NotchWindowLevel.minimum == 26)
    #expect(NotchWindowLevel.panel < NotchWindowLevel.popUpMenu)
  }

  @Test func panelNieJestSpychanyPodPasekINieWracaNaFloating() throws {
    let panel = try kod("Sources/moduleONE/Widget/NotchPanel.swift")
    #expect(panel.contains("override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }"))
    #expect(panel.contains("NSWindow.Level(rawValue: NotchWindowLevel.panel)"))
    #expect(!panel.contains("isFloatingPanel"))           // setter przestawia poziom na .floating (3)
    #expect(!panel.contains("visibleFrame"))
    #expect(panel.contains("ignoresMouseEvents = !inside"))
    #expect(panel.contains("shell.onPointer"))            // WIDGET2: wyjście ze skorupy przestawia przepuszczanie od razu
    let wiring = try kod("Sources/moduleONE/App/DesktopWiring.swift")
    #expect(!wiring.contains("isFloatingPanel"))
    let watcher = try kod("Sources/moduleONE/Widget/WidgetScreenWatcher.swift")
    #expect(!watcher.contains("visibleFrame") && watcher.contains("frame: s.frame"))
  }
}
