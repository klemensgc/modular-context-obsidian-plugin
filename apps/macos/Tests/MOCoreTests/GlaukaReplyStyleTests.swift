// Agent Gallery, pakiet 1A (projekt §1.2): kontrast odpowiedzi Glauki liczony funkcją WCAG.
import Foundation
import Testing
@testable import MOCore

@Suite struct GlaukaReplyStyleTests {
  @Test func everyPairMeetsItsMinimum() {
    for p in GlaukaReplyStyle.pairs {
      let c = GlaukaReplyStyle.contrast(p.fg, p.bg)
      #expect(c >= p.minimum, "\(p.role): \(c)")
    }
  }

  @Test func referenceValues() {
    #expect(abs(GlaukaReplyStyle.contrast(GlaukaRGB(hex: 0xFFFFFF), GlaukaRGB(hex: 0x000000)) - 21) < 0.01)
    #expect(abs(GlaukaReplyStyle.contrast(GlaukaReplyStyle.forbidden, GlaukaReplyStyle.window) - 2.53) < 0.05)
  }

  @Test func forbiddenColourFailsBodyThreshold() {
    #expect(GlaukaReplyStyle.contrast(GlaukaReplyStyle.forbidden, GlaukaReplyStyle.bubble) < 4.5)
  }

  @Test func bubbleEdgeVisibleOnDarkWindow() {
    #expect(GlaukaReplyStyle.edgeContrast >= 1.6)
  }

  @Test func sizesNotBelow12AndHighlightLonger() {
    for s in [GlaukaReplyStyle.bodySize, GlaukaReplyStyle.pointSize, GlaukaReplyStyle.metaSize, GlaukaReplyStyle.cardSentenceSize] {
      #expect(s >= 12)
    }
    #expect(GlaukaReplyStyle.highlightMs >= 6_000)
    #expect(GlaukaReplyStyle.highlightAlpha >= 0.28)
  }
}
