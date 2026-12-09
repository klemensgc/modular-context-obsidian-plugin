// ButtonTokensTests (tor PRZYCISKI, 14.11): wspólny przycisk okien Maca — krem zamiast pełnego pomarańczu, kontrast
// tekstu ≥ 4,5:1 (WCAG AA) na każdym tle, na którym stoi przycisk, cel kliknięcia ≥ 28 pt, wygaszony = 35%,
// fokus klawiatury widoczny (≥ 3:1 względem tła).
import Testing
@testable import MOCore

@Suite struct ButtonTokensTests {
  @Test func kontrastWcagZnanychPar() {
    #expect(abs(WidgetRGB(0x000000).contrast(with: WidgetRGB(0xFFFFFF)) - 21) < 0.01)
    #expect(abs(WidgetRGB(0x777777).contrast(with: WidgetRGB(0xFFFFFF)) - 4.48) < 0.01)
    #expect(WidgetRGB(0x123456).contrast(with: WidgetRGB(0x123456)) == 1)
  }

  @Test func przyciskGlownyToKremNiePomarancz() {
    #expect(ButtonTokens.fill == WidgetTokens.tx)
    #expect(ButtonTokens.fill != WidgetTokens.cu && ButtonTokens.fillHover != WidgetTokens.cu
      && ButtonTokens.fillPressed != WidgetTokens.cu)
  }

  @Test func tekstNaKremieCzytelnyWKazdymStanie() {
    for f in [ButtonTokens.fill, ButtonTokens.fillHover, ButtonTokens.fillPressed] {
      let c = ButtonTokens.label.contrast(with: f)
      #expect(c >= 4.5, "tekst \(ButtonTokens.label.hex) na \(f.hex): \(c)")
    }
  }

  @Test func tekstDrugorzednyICichyCzytelnyNaKazdymTle() {
    for bg in ButtonTokens.surfaces {
      for (name, fg) in [("secondary", WidgetTokens.tx), ("quiet", ButtonTokens.quiet), ("quietHover", ButtonTokens.quietHover),
                         ("quietAccent", ButtonTokens.quietAccent)] {
        let c = fg.contrast(with: bg)
        #expect(c >= 4.5, "\(name) \(fg.hex) na \(bg.hex): \(c)")
      }
    }
  }

  @Test func przyciskIFokusOdcinajaSieOdTla() {
    for bg in ButtonTokens.surfaces {
      #expect(ButtonTokens.fill.contrast(with: bg) >= 3, "pigułka na \(bg.hex)")
      #expect(ButtonTokens.focus.contrast(with: bg) >= 3, "fokus na \(bg.hex)")
    }
    #expect(ButtonTokens.focusWidth >= 2)
  }

  @Test func celKliknieciaIWygaszenie() {
    #expect(ButtonTokens.heightRegular >= 40 && ButtonTokens.heightSmall >= ButtonTokens.minTarget)
    #expect(ButtonTokens.minTarget >= 28)
    #expect(ButtonTokens.disabledOpacity == 0.35)
  }
}
