// Pierścienie i znaki widgetu (WP-DESKTOP DT-6): duża tarcza 44 pt (tor `--line`, łuk w barwie stanu, „3/5”, ✓, ?, !),
// kropki 7 pt oraz glify z makiet (mikrofon, głośnik, pinezka) przepisane ze ścieżek SVG `Notch-*.dc.html` na `Path`
// (bez zasobów w paczce). Łuk bez miary obraca się powoli; „pyta” w rozszerzeniu alarmu pulsuje (makieta
// `Notch-alarm-pyta`). Mini pierścień spoczynku zastąpiły motywy lewego skrzydła (`WingMotifView`).
import MOCore
import SwiftUI

/// Duża tarcza obserwowanego (44 pt).
struct FocusRing: View {
  let head: WidgetHead
  var animate = true

  @State private var spin = false
  @State private var glow = false

  private let size = WidgetLayout.ring
  private let stroke: CGFloat = 3.5

  var body: some View {
    ZStack {
      Circle().stroke(WidgetUI.line, lineWidth: stroke)
      arc
      mark
    }
    .padding(stroke / 2)
    .frame(width: size, height: size)
  }

  @ViewBuilder private var arc: some View {
    let f = head.fraction ?? 0.28
    Circle()
      .trim(from: 0, to: max(0.001, min(1, f)))
      .stroke(head.hue.color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
      .rotationEffect(.degrees(-90 + (head.fraction == nil && spin ? 360 : 0)))
      .opacity(head.pulse && glow ? 0.45 : 1)
      .onAppear {
        guard animate else { return }
        if head.fraction == nil {
          withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) { spin = true }
        }
        if head.pulse {
          withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { glow = true }
        }
      }
  }

  @ViewBuilder private var mark: some View {
    switch head.mark {
    case let .progress(done, total):
      Text("\(done)/\(total)").font(WidgetUI.mono(13, .semibold)).foregroundStyle(WidgetUI.tx)
    case .check:
      CheckGlyph().stroke(head.hue.color, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
        .frame(width: size - stroke, height: size - stroke)
    case .question:
      Text("?").font(WidgetUI.sans(18, .bold)).foregroundStyle(head.hue.color).offset(y: 0.5)
    case .exclamation:
      ExclamationGlyph().fill(head.hue.color).frame(width: size - stroke, height: size - stroke)
    case .none:
      EmptyView()
    }
  }
}

/// Kropka 7 pt.
struct WidgetDotView: View {
  let hue: WidgetHue
  var dimmed = false

  var body: some View {
    Circle().fill(hue.color).frame(width: WidgetLayout.dot, height: WidgetLayout.dot).opacity(dimmed ? 0.4 : 1)
  }
}

// MARK: - glify (ścieżki z makiet, układ y w dół)

/// Ptaszek w tarczy 44: `M15.5 22.5l4.5 4.5 8.5-9`.
struct CheckGlyph: Shape {
  func path(in r: CGRect) -> Path {
    let k = r.width / (WidgetLayout.ring - 3.5), o = CGPoint(x: r.minX - 1.75 * k, y: r.minY - 1.75 * k)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * k, y: o.y + y * k) }
    var path = Path()
    path.move(to: p(15.5, 22.5))
    path.addLine(to: p(20, 27))
    path.addLine(to: p(28.5, 18))
    return path
  }
}

/// Wykrzyknik w tarczy 44: kreska `M22 14.5v9` (2,8 pt) i kropka (22, 29) r 1,8.
struct ExclamationGlyph: Shape {
  func path(in r: CGRect) -> Path {
    let k = r.width / (WidgetLayout.ring - 3.5), o = CGPoint(x: r.minX - 1.75 * k, y: r.minY - 1.75 * k)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * k, y: o.y + y * k) }
    var path = Path()
    let w = 2.8 * k
    path.addRoundedRect(in: CGRect(x: p(22, 14.5).x - w / 2, y: p(22, 14.5).y - w / 2, width: w, height: 9 * k + w),
                        cornerSize: CGSize(width: w / 2, height: w / 2))
    path.addEllipse(in: CGRect(x: p(22, 29).x - 1.8 * k, y: p(22, 29).y - 1.8 * k, width: 3.6 * k, height: 3.6 * k))
    return path
  }
}

/// Mikrofon 14×16: kapsuła `rect x4 y1 w6 h9 rx3` i pałąk `M1.5 7.5a5.5 5.5 0 0 0 11 0M7 13v2`.
struct WidgetMicGlyph: Shape {
  func path(in r: CGRect) -> Path {
    let k = min(r.width / 14, r.height / 16), o = CGPoint(x: r.midX - 7 * k, y: r.midY - 8 * k)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o.x + x * k, y: o.y + y * k) }
    var path = Path()
    path.addRoundedRect(in: CGRect(origin: p(4, 1), size: CGSize(width: 6 * k, height: 9 * k)),
                        cornerSize: CGSize(width: 3 * k, height: 3 * k))
    path.move(to: p(1.5, 7.5))
    path.addRelativeArc(center: p(7, 7.5), radius: 5.5 * k, startAngle: .degrees(180), delta: .degrees(-180))
    path.move(to: p(7, 13))
    path.addLine(to: p(7, 15))
    return path
  }
}

/// Głośnik 17×14: `M1.5 5h2.5l3.5-3v10L4 9H1.5z` (wypełniony) i dwa łuki fal.
struct WidgetSpeakerGlyph: View {
  var body: some View {
    ZStack {
      SpeakerBody().fill(WidgetUI.dim)
      SpeakerWaves().stroke(WidgetUI.dim, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }
    .frame(width: 17, height: 14)
  }

  private struct SpeakerBody: Shape {
    func path(in r: CGRect) -> Path {
      var p = Path()
      let o = r.origin
      p.move(to: CGPoint(x: o.x + 1.5, y: o.y + 5))
      p.addLine(to: CGPoint(x: o.x + 4, y: o.y + 5))
      p.addLine(to: CGPoint(x: o.x + 7.5, y: o.y + 2))
      p.addLine(to: CGPoint(x: o.x + 7.5, y: o.y + 12))
      p.addLine(to: CGPoint(x: o.x + 4, y: o.y + 9))
      p.addLine(to: CGPoint(x: o.x + 1.5, y: o.y + 9))
      p.closeSubpath()
      return p
    }
  }

  private struct SpeakerWaves: Shape {
    func path(in r: CGRect) -> Path {
      var p = Path()
      let o = r.origin
      // a3.5 od (10.5, 4.5) do (10.5, 9.5): środek (8.05, 7), ±45,6°.
      p.move(to: CGPoint(x: o.x + 10.5, y: o.y + 4.5))
      p.addRelativeArc(center: CGPoint(x: o.x + 8.05, y: o.y + 7), radius: 3.5, startAngle: .degrees(-45.6),
                       delta: .degrees(91.2))
      // a6.6 od (12.8, 2.3) do (12.8, 11.7): środek (8.17, 7), ±45,4°.
      p.move(to: CGPoint(x: o.x + 12.8, y: o.y + 2.3))
      p.addRelativeArc(center: CGPoint(x: o.x + 8.17, y: o.y + 7), radius: 6.6, startAngle: .degrees(-45.4),
                       delta: .degrees(90.8))
      return p
    }
  }
}

/// Pinezka 14×14 (makieta `Notch-przypiety`).
struct PinGlyph: Shape {
  func path(in r: CGRect) -> Path {
    let pts: [(CGFloat, CGFloat)] = [
      (8.6, 1.2), (12.8, 5.4), (11.5, 6.0), (9.2, 8.3), (9.4, 10.9), (8.3, 12.0), (5.9, 9.6), (2.5, 13.0),
      (1.8, 12.3), (5.2, 8.9), (2.8, 6.5), (3.9, 5.4), (6.5, 5.6), (8.8, 3.3),
    ]
    let k = min(r.width, r.height) / 14
    var p = Path()
    for (i, (x, y)) in pts.enumerated() {
      let q = CGPoint(x: r.minX + x * k, y: r.minY + y * k)
      if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
    }
    p.closeSubpath()
    return p
  }
}
