// Dyktowanie do Glauki w rozwiniętym widgecie (WP-DESKTOP DT-8; K0-82, dec. 7; makieta `Notch-dyktowanie`): tylko klik
// w mikrofon (bez skrótu). W trakcie: medalion Glauki, fala z ostatnich poziomów (22 słupki 3 pt w akcencie), czas mono,
// okrągły pomarańczowy „stop” z poświatą; pod spodem pierwsze słowa (silniki z wynikami częściowymi). Drugi klik w ten
// sam przycisk kończy i wysyła. `MicButton` to sam przycisk w czterech stanach (spoczynek, nagrywa, rozpoznaje, czeka
// na Glaukę) do wpięcia w widok rozwinięty (DT-6). Dane z `WidgetVoiceModel`, akcja przez domknięcie.
import MOCore
import SwiftUI

/// Przycisk mikrofonu widgetu (32 pt).
struct MicButton: View {
  let state: WidgetMicState
  var action: () -> Void = {}

  var body: some View {
    Button(action: action) {
      ZStack {
        switch state {
        case .idle:
          Circle().fill(Color.white.opacity(0.06))
          Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
          MicGlyph().frame(width: 14, height: 16)
        case .starting, .recording:
          // Poświata jak `box-shadow: 0 0 0 5px rgba(235,103,15,.22)` w makiecie: pierścień 5 pt poza przyciskiem.
          // R2 (zasada: bez pełnych pomarańczowych przycisków): obrys w akcencie i kwadrat stopu, bez
          // pełnego koła.
          Circle().strokeBorder(GlosTokens.cu.opacity(0.22), lineWidth: 5).frame(width: 42, height: 42)
          Circle().fill(GlosTokens.cu.opacity(0.12)).frame(width: 32, height: 32)
          Circle().strokeBorder(GlosTokens.cu, lineWidth: 1.5).frame(width: 32, height: 32)
          RoundedRectangle(cornerRadius: 2).fill(GlosTokens.cu).frame(width: 10, height: 10)
        case .transcribing, .thinking:
          Circle().fill(Color.white.opacity(0.06))
          Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
          SpinnerArc().frame(width: 18, height: 18)
        }
      }
      .frame(width: 32, height: 32)
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .allowsHitTesting(state != .transcribing && state != .thinking)   // bez wygaszania: łuk zostaje w akcencie
    .accessibilityLabel(state.stopsOnClick ? "Stop and send" : "Talk to Glauka")
  }
}

/// Mikrofon z makiety (obrys w akcencie).
struct MicGlyph: View {
  var color: Color = GlosTokens.cu

  var body: some View {
    Canvas { ctx, size in
      let sx = size.width / 14, sy = size.height / 16
      let style = StrokeStyle(lineWidth: 1.7, lineCap: .round)
      ctx.stroke(Path(roundedRect: CGRect(x: 4 * sx, y: 1 * sy, width: 6 * sx, height: 9 * sy), cornerRadius: 3 * sx),
                 with: .color(color), style: style)
      var arc = Path()
      arc.addArc(center: CGPoint(x: 7 * sx, y: 7.5 * sy), radius: 5.5 * sx, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
      arc.move(to: CGPoint(x: 7 * sx, y: 13 * sy))
      arc.addLine(to: CGPoint(x: 7 * sx, y: 15 * sy))
      ctx.stroke(arc, with: .color(color), style: style)
    }
  }
}

/// Wędrujący łuk (rozpoznawanie).
struct SpinnerArc: View {
  @State private var spin = false

  var body: some View {
    Circle()
      .trim(from: 0, to: 0.3)
      .stroke(GlosTokens.cu, style: StrokeStyle(lineWidth: 2, lineCap: .round))
      .rotationEffect(.degrees(spin ? 360 : 0))
      .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true } }
  }
}

/// Fala nagrania: słupki 3 pt co 3 pt, wysokość 4…26 pt wg poziomu, krycie 0,35…1.
struct VoiceWave: View {
  let levels: [Double]

  var body: some View {
    HStack(alignment: .center, spacing: 3) {
      ForEach(Array(levels.enumerated()), id: \.offset) { _, l in
        let v = min(1, max(0, l))
        Capsule()
          .fill(GlosTokens.cu.opacity(0.35 + 0.65 * v))
          .frame(width: 3, height: 4 + 22 * v)
      }
    }
    .frame(height: 28)
    .animation(.easeOut(duration: 0.12), value: levels)
    .accessibilityHidden(true)
  }
}

/// Wiersz dyktowania (wnętrze rozwiniętej skorupy, szerokość nadaje rodzic).
struct DictationRow: View {
  let model: WidgetVoiceModel
  var onMic: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        GlaukaFace(mood: model.state == .transcribing ? .thinking : .calm)
          .padding(.leading, -5)
          .padding(.vertical, -5)
        switch model.state {
        case .starting:
          Text("Listening…").font(GlosTokens.sans(14)).foregroundStyle(GlosTokens.tx2)
        case .transcribing:
          Text("Transcribing…").font(GlosTokens.sans(14)).foregroundStyle(GlosTokens.tx2)
        default:
          VoiceWave(levels: model.wave)
        }
        Spacer(minLength: 0)
        if model.state == .recording || model.state == .starting {
          Text(model.clock).font(GlosTokens.mono(13)).foregroundStyle(GlosTokens.tx2)
        }
        MicButton(state: model.state, action: onMic)
      }
      if let p = model.partial, !p.isEmpty {
        Text(p + "…")
          .font(GlosTokens.sans(14))
          .foregroundStyle(GlosTokens.dim)
          .lineLimit(1)
          .truncationMode(.head)
          .padding(.leading, 40)
      } else if let n = model.notice, model.state == .idle {
        Text(n.text)
          .font(GlosTokens.sans(14))
          .foregroundStyle(GlosTokens.tx2)
          .lineLimit(2)
          .padding(.leading, 40)
      }
    }
  }
}
