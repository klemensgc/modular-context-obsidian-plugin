// DomPostaciPrzyWidgecieTests: miejsce postaci Glauki przy widgecie tą drogą, którą idą oba kontrolery. Ramki daje
// `NotchGeometry.shellFrames` (woła je `WidgetController.applyFrame`, `figure` idzie do `onShellFrame`), a dom, cel
// upuszczenia i strefę omijania liczy z tej ramki `GlaukaWidgetZone` (woła ją `GlaukaPetController`). Ekrany 1280
// i 1440 pt, pas węższy i szerszy od 360 pt.
import CoreGraphics
import Testing
@testable import MOCore

@Suite struct DomPostaciPrzyWidgecieTests {
  private func setup(_ w: CGFloat) throws -> (NotchGeometry, [GlaukaFloatScreen]) {
    let g = try #require(NotchGeometry(screen: NotchScreenInfo(
      displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: w, height: 900), safeAreaTop: 38,
      auxiliaryTopLeft: CGRect(x: 0, y: 862, width: (w - 220) / 2, height: 38),
      auxiliaryTopRight: CGRect(x: (w + 220) / 2, y: 862, width: (w - 220) / 2, height: 38))))
    let screens = [GlaukaFloatScreen(id: "s", frame: CGRect(x: 0, y: 0, width: w, height: 900),
                                     visible: CGRect(x: 0, y: 0, width: w, height: 862), isMain: true)]
    return (g, screens)
  }

  /// Spoczynek → najechanie (lista trzech wierszy) → zwinięcie: postać w tym samym miejscu, poza rozwiniętą skorupą;
  /// cel upuszczenia i strefa omijania to ta sama ramka co dom, z tymi samymi krawędziami bocznymi w obu stanach.
  @Test func domTenSamWSpoczynkuIPoNajechaniu() throws {
    let list = WidgetLineLayout.listHeight(rows: [22, 22, 22], title: true)
    for w: CGFloat in [1280, 1440] {
      let (g, screens) = try setup(w)
      // Skrzydła: pas 276, 338 (węższy od 360, skorupa rośnie na boki), 338 niesymetrycznie i 366 pt (szerszy).
      for (l, r): (CGFloat, CGFloat) in [(0, 0), (31, 31), (8, 54), (45, 45)] {
        let tag = "ekran \(w), skrzydła \(l)/\(r)"
        let rest = g.shellFrames(expanded: false, bodyHeight: list, left: l, right: r)
        let open = g.shellFrames(expanded: true, bodyHeight: list, left: l, right: r)
        #expect(open.shell.width == max(rest.shell.width, 360), "\(tag)")
        let zr = GlaukaWidgetZone(figure: rest.figure), zo = GlaukaWidgetZone(figure: open.figure)
        let atRest = zr.place(saved: nil, screens: screens)
        let home = try #require(zr.home(screens))
        // Dom dociśnięty tylko do ekranu (pod pasek menu), nie zepchnięty przez skorupę.
        let free = GlaukaFloatPlacement.clamp(home, screens: screens)
        #expect(atRest == free && atRest.x == home.x, "\(tag): w spoczynku postać stoi w domu \(free), nie zepchnięta (\(atRest))")
        #expect(zo.place(saved: nil, screens: screens) == atRest, "\(tag): po najechaniu dom ten sam")
        // Miejsce zapamiętane w spoczynku (`origin`) zostaje po najechaniu i po zwinięciu.
        let hovered = zo.place(saved: atRest, screens: screens)
        #expect(hovered == atRest, "\(tag): po najechaniu postać nie zjeżdża (\(hovered) zamiast \(atRest))")
        #expect(zr.place(saved: hovered, screens: screens) == atRest, "\(tag): po zwinięciu też")
        #expect(!GlaukaFloatPlacement.rect(hovered).intersects(open.shell), "\(tag): postać nie leży pod listą")
        for (z, f) in [(zr, rest), (zo, open)] {
          #expect(z.drop(live: true) == f.figure && z.avoid == [f.figure], "\(tag): jedna ramka dla trzech decyzji")
          #expect(f.figure.minX <= f.shell.minX && f.figure.maxX >= f.shell.maxX, "\(tag): ramka obejmuje skorupę")
        }
        #expect(rest.figure.minX == open.figure.minX && rest.figure.maxX == open.figure.maxX,
                "\(tag): cel upuszczenia i strefa omijania mają te same boki w obu stanach")
        #expect(zr.drop(live: false) == nil, "\(tag): widget schowany = bez celu upuszczenia")
      }
    }
  }
}
