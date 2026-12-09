// Tokeny okien aplikacji: tam, gdzie okno i powierzchnia spod wcięcia mają mieć tę samą wartość, mają ją z jednego
// źródła; kolumna okien jest szersza niż powierzchnia; `esc` nagłówka stoi w lewym górnym rogu kolumny i zamyka na
// pierwszym ekranie, głębiej wraca. Ustawienia mają własne okno klasyczne 760 × 520.
import CoreGraphics
import Testing
@testable import MOCore

@Suite struct WindowTokensTests {
  @Test func windowSharesSurfaceValues() {
    // Czerń, promień, wnętrze boków i dołu, cień; kolumna okien własna (szersza niż powierzchnia 360).
    #expect(WindowTokens.column == 520 && SurfaceTokens.width == 360)
    #expect(WindowTokens.radius == SurfaceTokens.radius && WindowTokens.fill == SurfaceTokens.fill)
    #expect(WindowTokens.insetSide == SurfaceTokens.padSide && WindowTokens.insetBottom == SurfaceTokens.padBottom)
    #expect(WindowTokens.shadowY == SurfaceTokens.shadowY && WindowTokens.shadowBlur == SurfaceTokens.shadowBlur
      && WindowTokens.shadowAlpha == SurfaceTokens.shadowAlpha)
    // Okno zaczyna się wierszem nagłówka: 8 pt od góry, jak wiersz tytułu powierzchni.
    #expect(WindowTokens.insetTop == SurfaceTokens.titleTop)
    // Krój 12/17, linia klawiszy 11/16, wiersz 22.
    #expect(WindowTokens.bodySize == SurfaceTokens.bodySize && WindowTokens.bodyLeading == SurfaceTokens.bodyLeading)
    #expect(WindowTokens.keySize == SurfaceTokens.keySize && WindowTokens.keyLeading == SurfaceTokens.keyLeading)
    #expect(WindowTokens.rowHeight == SurfaceTokens.rowHeight)
    #expect(WindowTokens.keyLineHeight == SurfaceTokens.keyLineHeight && WindowTokens.keyLineTop == SurfaceTokens.keyLineTop)
    // Fokus: to samo wypełnienie, promień i wysunięcie co podświetlony wiersz listy.
    #expect(WindowTokens.focusFill == SurfaceTokens.highlight && WindowTokens.focusFill.hex == "#1c1b19")
    #expect(WindowTokens.focusRadius == SurfaceTokens.highlightRadius && WindowTokens.focusOutset == SurfaceTokens.highlightOutset)
    // Własne okna: margines na cień i pułap wysokości.
    #expect(WindowTokens.frameWidth == WindowTokens.column + 2 * SurfaceTokens.shadowBlur)
    #expect(WindowTokens.maxHeight == 520)
    #expect(WindowTokens.Classic.size == CGSize(width: 760, height: 520))

    // `esc` w lewym górnym rogu kolumny, krojem linii klawiszy; droga za nim o odstęp linii klawiszy.
    #expect(WindowHeader.escX == SurfaceTokens.padSide && WindowHeader.escY == SurfaceTokens.titleTop)
    #expect(WindowHeader.escWidth == 3 * SurfaceTokens.keyCharWidth)
    #expect(WindowHeader.titleLeading == WindowHeader.escWidth + SurfaceTokens.keySpacing)
    #expect(WindowHeader.escHit.height == SurfaceTokens.rowHeight)
    // Pierwszy ekran zamyka okno, sekcja wraca.
    let list = WindowHeader(path: ["settings"], value: "")
    let section = WindowHeader(path: ["settings", "Multiplayer"], value: "on · listening")
    #expect(list.esc == .close && section.esc == .back)
    #expect(section.title == "settings › Multiplayer" && section.escWord == "back" && list.escWord == "close")
  }

  /// Okna klasyczne (Ustawienia, Get started) mają paletę wcięcia: czerń skorupy, krem, ciepłe szarości; żadna wartość
  /// nie jest chłodną szarością (niebieski wyżej niż czerwony), a pomarańcz zostaje tylko dla następnego kroku.
  @Test func classicWindowsUseTheNotchPalette() {
    typealias C = WindowTokens.Classic
    #expect(C.fill == WidgetTokens.shell && C.side == WidgetTokens.shell)
    #expect(C.text == WidgetTokens.tx && C.sideText == WidgetTokens.tx2 && C.muted == WidgetTokens.dim)
    #expect(C.line == WidgetTokens.cardLine && C.rowLine == WidgetTokens.cardLine)
    #expect(C.sideOn == WidgetTokens.rowHighlight)
    #expect(C.on == ButtonTokens.fill && C.knobOn == ButtonTokens.label)
    #expect(C.off == WidgetTokens.restTrack && C.knobOff == WidgetTokens.dim)
    #expect(C.doneMark == ButtonTokens.fill && C.progress == ButtonTokens.fill && C.next == WidgetTokens.cu)
    let all = [C.fill, C.side, C.sideOn, C.line, C.rowLine, C.text, C.sideText, C.muted, C.on, C.off, C.knobOn, C.knobOff,
               C.badge, C.badgeLine, C.control, C.controlLine, C.doneMark, C.doneTick, C.ring, C.track, C.progress, C.border]
    for c in all {
      let u = c.unit
      #expect(u.b <= u.r + 2.0 / 255, "\(c.hex) is a cool grey")
    }
  }
}
