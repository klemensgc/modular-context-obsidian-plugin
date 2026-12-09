// Look przy wielu monitorach: ramka okna z `CGWindow` (y w dół) w punktach ekranu AppKit (y w górę) i narożniki wokół
// niej. Oba układy mają początek na ekranie głównym (w AppKit `NSScreen.screens[0]`, ten z paskiem menu), więc okno
// na innym monitorze, także z ujemnymi współrzędnymi, liczy się od wysokości ekranu głównego. Oczekiwane wartości są
// policzone ręcznie dla konkretnych układów ekranów.
import CoreGraphics
import Foundation
import MOCore
import Testing

@Suite struct GlaukaLookScreensTests {
  /// Ekran główny 1440×900; w obu układach zaczyna się w (0, 0).
  static let primaryH: CGFloat = 900

  @Test func windowOnPrimaryScreen() {
    let r = GlaukaLookFront.screenRect(cgBounds: CGRect(x: 100, y: 50, width: 800, height: 600), primaryHeight: Self.primaryH)
    #expect(r == CGRect(x: 100, y: 250, width: 800, height: 600))
  }

  /// Monitor 1920×1080 po lewej, wyrównany górą: w CG (-1920, 0), w AppKit (-1920, -180).
  @Test func windowOnScreenToTheLeftWithNegativeX() {
    let left = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
    let r = GlaukaLookFront.screenRect(cgBounds: CGRect(x: -1800, y: 100, width: 800, height: 600), primaryHeight: Self.primaryH)
    #expect(r == CGRect(x: -1800, y: 200, width: 800, height: 600))
    #expect(left.contains(r), "okno leży na lewym monitorze")
    #expect(!CGRect(x: 0, y: 0, width: 1440, height: 900).intersects(r), "i nie dotyka ekranu głównego")
  }

  /// Monitor 1920×1080 nad głównym: w CG (0, -1080), w AppKit (0, 900).
  @Test func windowOnScreenAboveWithNegativeY() {
    let above = CGRect(x: 0, y: 900, width: 1920, height: 1080)
    let r = GlaukaLookFront.screenRect(cgBounds: CGRect(x: 100, y: -1000, width: 800, height: 600), primaryHeight: Self.primaryH)
    #expect(r == CGRect(x: 100, y: 1300, width: 800, height: 600))
    #expect(above.contains(r))
  }

  /// Monitor 2560×1440 pod głównym, z prawej: w CG (1440, 900), w AppKit (1440, -1440).
  @Test func windowOnScreenBelowRight() {
    let below = CGRect(x: 1440, y: -1440, width: 2560, height: 1440)
    let r = GlaukaLookFront.screenRect(cgBounds: CGRect(x: 2000, y: 1000, width: 1000, height: 700), primaryHeight: Self.primaryH)
    #expect(r == CGRect(x: 2000, y: -800, width: 1000, height: 700))
    #expect(below.contains(r))
  }

  /// Górna krawędź okna w CG (y = minY) to górna krawędź w AppKit (maxY) — dla każdego ekranu.
  @Test func topEdgeMapsToTopEdge() {
    for b in [CGRect(x: -1800, y: 100, width: 800, height: 600), CGRect(x: 100, y: -1000, width: 800, height: 600),
              CGRect(x: 2000, y: 1000, width: 1000, height: 700)] {
      let r = GlaukaLookFront.screenRect(cgBounds: b, primaryHeight: Self.primaryH)
      #expect(r.maxY == Self.primaryH - b.minY && r.minX == b.minX && r.size == b.size)
    }
  }

  /// Narożniki przycinane do monitora, na którym leży okno (nie do ekranu głównego).
  @Test func cornersStayOnTheWindowsScreen() {
    let left = CGRect(x: -1920, y: -180, width: 1920, height: 1080)
    let r = GlaukaLookFront.screenRect(cgBounds: CGRect(x: -1920, y: 0, width: 800, height: 600), primaryHeight: Self.primaryH)
    let f = GlaukaCorners.frame(shotRect: r, screen: left)
    #expect(f == CGRect(x: -1920, y: 294, width: 806, height: 606), "przycięte do lewej i górnej krawędzi lewego monitora")
    #expect(left.contains(f))
  }

  /// Look liczy ramkę od ekranu głównego, a panel narożników wybiera ekran, który przecina ramka.
  @Test func lookUsesPrimaryHeightAndCornersPickIntersectingScreen() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    let look = try String(contentsOf: sources.appendingPathComponent("Capture/GlaukaLook.swift"), encoding: .utf8)
    #expect(look.contains("let screenH = NSScreen.screens.first?.frame.height ?? 0"))
    #expect(look.contains("rect = GlaukaLookFront.screenRect(cgBounds: f.bounds, primaryHeight: screenH)"))
    let corners = try String(contentsOf: sources.appendingPathComponent("Widget/GlaukaCornersPanel.swift"), encoding: .utf8)
    #expect(corners.contains("NSScreen.screens.first { $0.frame.intersects(rect) }?.frame"))
  }
}
