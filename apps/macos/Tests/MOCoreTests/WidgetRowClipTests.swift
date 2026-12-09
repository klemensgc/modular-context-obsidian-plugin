// Ramki wierszy w przewijanym oknie (szuflada „Others”): przewinięty wiersz poza oknem nie ma ramki, wiersz na krawędzi
// okna ma tylko część widoczną, a punkt nad widocznymi wierszami nie rozwiązuje się do agenta z szuflady.
import CoreGraphics
import Testing
@testable import MOCore

@Suite("Wcięcie · ramki wierszy przycięte do okna szuflady")
struct WidgetRowClipTests {
  @Test func przycinanieDoOkna() {
    let window = CGRect(x: 0, y: 170, width: 400, height: 102)
    #expect(WidgetRowClip.visible(CGRect(x: 0, y: 34, width: 400, height: 34), window: window) == nil)
    #expect(WidgetRowClip.visible(CGRect(x: 0, y: 300, width: 400, height: 34), window: window) == nil)
    #expect(WidgetRowClip.visible(CGRect(x: 0, y: 150, width: 400, height: 34), window: window)
      == CGRect(x: 0, y: 170, width: 400, height: 14))
    #expect(WidgetRowClip.visible(CGRect(x: 0, y: 204, width: 400, height: 34), window: window)
      == CGRect(x: 0, y: 204, width: 400, height: 34))
    // Okno jeszcze niezmierzone: bez ramki (bezpieczniej nie trafić w nic niż w niewidocznego agenta).
    #expect(WidgetRowClip.visible(CGRect(x: 0, y: 204, width: 400, height: 34), window: nil) == nil)
  }

  /// Przewinięte o trzy wiersze: dawne ramki szuflady 0/34/68 nakładały się na widoczne wiersze listy.
  @Test func punktNadSzufladaNieTrafiaWUkrytegoAgenta() {
    let window = CGRect(x: 0, y: 170, width: 400, height: 102)
    var frames: [String: CGRect] = [:]
    for (i, id) in ["a", "b", "c", "d", "e"].enumerated() {
      frames[id] = CGRect(x: 0, y: CGFloat(i) * 34, width: 400, height: 34)
    }
    for i in 0..<9 {
      let raw = CGRect(x: 0, y: CGFloat(i) * 34 - 102 + 170 - 102, width: 400, height: 34)
      if let v = WidgetRowClip.visible(raw, window: window) { frames["x\(i)"] = v }
    }
    for (i, id) in ["a", "b", "c", "d", "e"].enumerated() {
      let p = CGPoint(x: 200, y: CGFloat(i) * 34 + 17)
      #expect(WidgetHoverIntent.hit(point: p, headers: frames, preferred: nil) == id)
    }
    #expect(WidgetHoverIntent.hit(point: CGPoint(x: 200, y: 190), headers: frames, preferred: nil)?.hasPrefix("x") == true)
  }
}
