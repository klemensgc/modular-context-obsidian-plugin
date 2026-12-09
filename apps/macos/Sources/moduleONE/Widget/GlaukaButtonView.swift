// Przycisk Glauki na dole rozwiniętego widgetu (WIDGET-R4; geometria, warianty i pole kliknięcia: `WidgetGlaukaButton`
// w MOCore). Wzór: okrągły przycisk głosu ekranu modułu (`dock-page.ts`, `#m-mic`/`.amic`): obwódka 1 pt, górne światło
// i dolny cień wewnątrz, przy nagraniu pierścień rozchodzący się co 1,3 s — tu w kolorze skorupy (czarny garb), bez
// pełnego pomarańczu: znak mikrofonu w `tx`, w trakcie słuchania w `cu`, pierścień `cu`.
import MOCore
import SwiftUI

struct GlaukaButtonView: View {
  let listening: Bool
  /// Garb (wariant `bump`): pole kliknięcia bez górnej części, która nachodzi na ostatnią linię.
  var bump = true
  var animate = true
  let action: () -> Void
  @State private var pulse = false

  private static let d = WidgetGlaukaButton.diameter

  var body: some View {
    Button(action: action) {
      ZStack {
        Circle().fill(WidgetUI.shell)
        Circle().fill(LinearGradient(colors: [Color.white.opacity(0.10), .clear, Color.black.opacity(0.25)],
                                     startPoint: .top, endPoint: .bottom))
        Circle().strokeBorder(Color.white.opacity(listening ? 0.30 : 0.22), lineWidth: 1)
        WidgetMicGlyph()
          .stroke(listening ? WidgetUI.cu : WidgetUI.tx,
                  style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
          .frame(width: 11, height: 13)
      }
      .frame(width: GlaukaButtonView.d, height: GlaukaButtonView.d)
      .background(ring)
      .contentShape(BumpHitShape(bump: bump))
    }
    .buttonStyle(.plain)
    .help(listening ? WidgetGlaukaButton.helpStop : WidgetGlaukaButton.help)
    .accessibilityLabel(listening ? "Stop and send to Glauka" : "Talk to Glauka")
    .onAppear { startPulse() }
    .onChange(of: listening) { _, _ in startPulse() }
  }

  /// Pierścień nagrania: rozchodzi się i gaśnie (jak `micring` modułu); bez animacji stoi przygaszony.
  @ViewBuilder private var ring: some View {
    if listening {
      Circle().stroke(WidgetUI.cu, lineWidth: 2)
        .frame(width: GlaukaButtonView.d + 2 * WidgetGlaukaButton.ringGap,
               height: GlaukaButtonView.d + 2 * WidgetGlaukaButton.ringGap)
        .scaleEffect(animate && pulse ? 1.22 : 1)
        .opacity(animate ? (pulse ? 0 : 0.9) : 0.8)
        .allowsHitTesting(false)
    }
  }

  private func startPulse() {
    pulse = false
    guard animate, listening else { return }
    withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) { pulse = true }
  }
}

/// Pole kliknięcia garbu: koło bez części nad dolnym marginesem treści (górna część garbu leży na ostatniej linii, która
/// ma zostać klikalna). Ta sama reguła co `WidgetGlaukaButton.hit` (punkty koła od wysokości `r − padBottom` w dół).
struct BumpHitShape: Shape {
  var bump = true

  func path(in r: CGRect) -> Path {
    guard bump else { return Path(ellipseIn: r) }
    let rad = r.width / 2, c = CGPoint(x: r.midX, y: r.midY)
    let top = c.y - WidgetLineLayout.padBottom
    var p = Path()
    let steps = 24
    var first = true
    for i in 0...steps {
      // Od lewego końca cięciwy przez dół koła (kąt π/2, y w dół) do prawego.
      let a0 = asin(max(-1, min(1, (top - c.y) / rad)))
      let a = (CGFloat.pi - a0) + (CGFloat(i) / CGFloat(steps)) * (a0 - (CGFloat.pi - a0))
      let pt = CGPoint(x: c.x + rad * cos(a), y: c.y + rad * sin(a))
      if first { p.move(to: pt); first = false } else { p.addLine(to: pt) }
    }
    p.closeSubpath()
    return p
  }
}
