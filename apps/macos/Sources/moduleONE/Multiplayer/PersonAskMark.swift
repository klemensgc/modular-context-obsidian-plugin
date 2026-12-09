// Znak przy wcięciu, gdy czeka pytanie od osoby: rzeźbiona głowa osoby w komórce 27 × 22 pt i ten sam bursztynowy
// krążek co „czeka na Ciebie” przy Macu (11 pt, znak `?` 9 pt 800 czarny, czarny pierścień 2 pt), wystający 6 pt
// w prawo i 4 pt w dół. Przy kilku pytaniach krążek niesie liczbę. Bez słów i bez nowych rodzajów znaku w pasie.
import MOCore
import SwiftUI

struct PersonAskMark: View {
  let metal: String
  var count = 1

  var body: some View {
    PersonHead(head: MPHead(metal: metal, outline: false))
      .frame(width: WidgetPersonAskLayout.width, height: WidgetPersonAskLayout.height)
      .overlay(alignment: .bottomTrailing) {
        ZStack {
          Circle().fill(Color.black)
            .frame(width: WidgetPersonAskLayout.badge + 2 * WidgetPersonAskLayout.badgeRing,
                   height: WidgetPersonAskLayout.badge + 2 * WidgetPersonAskLayout.badgeRing)
          Circle().fill(MPSurface.amber).frame(width: WidgetPersonAskLayout.badge, height: WidgetPersonAskLayout.badge)
          Text(count > 1 ? (count > 9 ? "9+" : "\(count)") : "?")
            .font(.system(size: count > 9 ? 7 : WidgetPersonAskLayout.badgeGlyph, weight: .heavy, design: .rounded))
            .foregroundStyle(Color.black)
        }
        .offset(x: WidgetPersonAskLayout.badgeOut.width, y: WidgetPersonAskLayout.badgeOut.height)
      }
  }
}
