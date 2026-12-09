// Lewa powierzchnia rozmowy z Glauką w docelowej geometrii: szerokość 300…360 pt (obok postaci i pod nią), najwyżej
// 320 pt z przewijaną treścią, wiersz adresata z kropką i słowem stanu, krój mono 12 w treści, dom postaci przy
// ekranach 1280 i 1440 pt.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

@Suite struct LewaPowierzchniaTests {
  private static var root: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }
  private static func source(_ rel: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
  }

  @Test func widthAlways300to360() {
    for room in stride(from: CGFloat(-50), through: 1200, by: 7) {
      let a = GlaukaSurface.fit(room: room)
      #expect(a.width >= 300 && a.width <= 360)
      let b = GlaukaExtensionLayout.fit(room: room)
      #expect(b.width >= 300 && b.width <= 360)
    }
  }

  @Test func heightCapLeavesFixedRows() {
    let fixed = SurfaceTokens.padTop + SurfaceTokens.padBottom + SurfaceTokens.rowHeight + SurfaceTokens.keyLineHeight
      + SurfaceTokens.keyLineTop + 2 * SurfaceTokens.partGap
    #expect(GlaukaSurface.scrollCap + fixed == 320)
    #expect(GlaukaSurface.scrollCap == 240)
  }

  @Test func addresseeStateWordAndDot() {
    #expect(GlaukaSurface.addresseeState(phase: .thinking, speaking: false) == ("thinking", .working))
    #expect(GlaukaSurface.addresseeState(phase: .transcribing, speaking: false) == ("thinking", .working))
    #expect(GlaukaSurface.addresseeState(phase: .recording, speaking: false) == ("listening", .working))
    #expect(GlaukaSurface.addresseeState(phase: .typing, speaking: true) == ("speaking", .working))
    #expect(GlaukaSurface.addresseeState(phase: .typing, speaking: false) == ("idle", .idle))
  }

  /// Wiersz adresata + słowo stanu + głośnik i × mieszczą się w 300 pt (najwęższa forma).
  @Test func addresseeRowFitsNarrowest() {
    let inner = SurfaceTokens.minWidth - 2 * SurfaceTokens.padSide
    let name = CGFloat("Glauka".count) * SurfaceTokens.charWidth
    let state = SurfaceTokens.dot + 6 + CGFloat("listening".count) * SurfaceTokens.charWidth
    let buttons: CGFloat = 20 + 16 + 3 * 6
    #expect(name + SurfaceTokens.dotToName + state + buttons <= inner)
  }

  /// Dom postaci: postać stoi w tym samym miejscu, a powierzchnia ma stałe miejsce po jej lewej, przy 1280 i 1440 pt.
  @Test func figureHomeAt1280And1440() {
    for screen in [CGFloat(1280), 1440] {
      // Postać przy prawej krawędzi wcięcia (środek ekranu + 200 pt), margines 8.
      let owlLeft = screen / 2 + 200
      let f = GlaukaSurface.fit(room: owlLeft)
      #expect(!f.below && f.width == 360)
      let x = GlaukaSurface.x(owlLeft: owlLeft, width: f.width, below: f.below)
      #expect(x >= 8 && x + f.width + GlaukaSurface.gap == owlLeft)
    }
  }

  /// Pod postacią przy lewej krawędzi ekranu powierzchnia zostaje na ekranie.
  @Test func belowStaysOnScreen() {
    for room in [CGFloat(0), 20, 120, 250] {
      let f = GlaukaSurface.fit(room: room)
      #expect(f.below)
      let x = GlaukaSurface.x(owlLeft: 1000, width: f.width, below: true, room: room)
      #expect(x >= 1000 - room + GlaukaExtensionLayout.screenMargin)
    }
    #expect(GlaukaSurface.x(owlLeft: 1000, width: 300, below: false, room: 10) == CGFloat(694))
  }

  @Test func surfaceSourcesUseMonoAndScroll() throws {
    let surf = try Self.source("Sources/moduleONE/Widget/GlaukaConversationSurface.swift")
    #expect(!surf.contains("WidgetUI.sans("), "treść powierzchni w JetBrains Mono")
    #expect(surf.contains("SurfaceScroll("))
    #expect(surf.contains("GlaukaSurface.addresseeState"))
    #expect(!surf.contains("strokeBorder") && !surf.contains(".overlay("))
  }
}
