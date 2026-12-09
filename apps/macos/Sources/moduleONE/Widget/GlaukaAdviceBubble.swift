// Agent Gallery, pakiet 2A (projekt §5, makieta 04): dymek opinii doradcy przy sowie. Nagłówek z głową i nazwą
// w kolorze doradcy, opinia 15/22 pt `tx`, trzy pytania 13 pt `tx2`, „Cut or change”, linia źródeł w `dim`.
// Tło i obrys jak poprawiony dymek Glauki (1A, §1.2): pełne `stage`, obrys 16 %, cień. Akcje: „Draft this with
// Glauka” (opinia → karta szkicu; wysyłka nadal po kliknięciu) i „Copy”. Doradca nie ma „Send”.
import MOCore
import SwiftUI

struct GlaukaAdviceActions {
  var draft: (AdvisorOpinion) -> Void = { _ in }
  var copy: (AdvisorOpinion) -> Void = { _ in }
  var close: () -> Void = {}
}

struct GlaukaAdviceBubble: View {
  let advice: GlaukaAdvice
  let advisor: Advisor?
  var now: Double = 0
  var actions = GlaukaAdviceActions()
  var width: CGFloat = GlaukaSurface.maxWidth
  /// Miejsce na kartę w panelu postaci: dłuższa opinia przewija się w środku, nagłówek i przyciski stoją.
  var maxHeight: CGFloat = .infinity
  @State private var bodyHeight: CGFloat = 0
  /// Wszystko poza przewijaną opinią (wnętrze, nagłówek, odstępy, przyciski), z pomiaru: cała karta minus ramka opinii.
  @State private var chrome: CGFloat = 0

  /// Najmniej trzy linie treści, nawet przy bardzo ciasnym miejscu.
  private var bodyCap: CGFloat { max(3 * SurfaceTokens.bodyLeading, maxHeight - chrome) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header
      switch advice.phase {
      case .idle: EmptyView()
      case .thinking:
        HStack(spacing: 8) {
          ProgressView().controlSize(.small).scaleEffect(0.8)
          Text(verbatim: advice.waitingLine(now: now))
            .font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2)
        }
      case let .failed(_, _, sentence):
        Text(verbatim: sentence).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.amber)
          .fixedSize(horizontal: false, vertical: true)
      case let .shown(o):
        ScrollView(.vertical, showsIndicators: bodyHeight > bodyCap) {
          VStack(alignment: .leading, spacing: 10) { opinion(o) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { g in Color.clear.preference(key: AdviceBodyHeight.self, value: g.size.height) })
        }
        .frame(height: min(max(bodyHeight, 1), bodyCap))
        .background(GeometryReader { g in Color.clear.preference(key: AdviceFrames.self, value: ["scroll": g.size.height]) })
        .onPreferenceChange(AdviceBodyHeight.self) { bodyHeight = $0 }
        buttons(o)
      }
    }
    .padding(GlaukaSurfaceStyle.pad)
    .background(GeometryReader { g in Color.clear.preference(key: AdviceFrames.self, value: ["card": g.size.height]) })
    .onPreferenceChange(AdviceFrames.self) { f in
      if let card = f["card"], let scroll = f["scroll"], abs(card - scroll - chrome) > 0.5 { chrome = card - scroll }
    }
    .frame(width: width, alignment: .leading)
    // Runda 3: jedna czarna powierzchnia po lewej, bez obrysu i cienia.
    .background(GlaukaSurfaceStyle.shape().fill(GlaukaSurfaceStyle.fill))
    .environment(\.colorScheme, .dark)
  }

  private var name: String {
    switch advice.phase {
    case let .thinking(_, n, _), let .failed(_, n, _): return n
    case let .shown(o): return o.name
    case .idle: return advisor?.name ?? ""
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      if let advisor { GlaukaAdvisorHead(advisor: advisor, size: 22, ring: 1.5) }
      (Text(verbatim: name).fontWeight(.semibold).foregroundColor(advisor?.color.color ?? WidgetUI.tx)
        + Text(" · advisor").foregroundColor(WidgetUI.dim))
        .font(WidgetUI.sans(13)).lineLimit(1)
      Spacer(minLength: 4)
      Button(action: actions.close) { Text("×").font(WidgetUI.sans(15)).foregroundStyle(WidgetUI.dim) }
        .buttonStyle(.plain).accessibilityLabel("Close advice")
    }
  }

  @ViewBuilder private func opinion(_ o: AdvisorOpinion) -> some View {
    Text(verbatim: o.opinion)
      .font(WidgetUI.sans(CGFloat(GlaukaReplyStyle.bodySize)))
      .lineSpacing(CGFloat(GlaukaReplyStyle.bodyLine - GlaukaReplyStyle.bodySize) / 2)
      .foregroundStyle(WidgetUI.tx).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    if !o.questions.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(o.questions.enumerated()), id: \.offset) { i, q in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(i + 1).").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
            Text(verbatim: q).font(WidgetUI.sans(CGFloat(GlaukaReplyStyle.pointSize))).foregroundStyle(WidgetUI.tx2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
    if !o.cut.isEmpty {
      VStack(alignment: .leading, spacing: 2) {
        Text("CUT OR CHANGE").font(WidgetUI.mono(12, .medium)).tracking(0.8).foregroundStyle(WidgetUI.dim)
        Text(verbatim: o.cut).font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.tx)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    Text(verbatim: "From " + o.sources).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
  }

  private func buttons(_ o: AdvisorOpinion) -> some View {
    HStack(spacing: 10) {
      Button { actions.draft(o) } label: {
        Text("Draft this with Glauka").font(WidgetUI.sans(13, .semibold)).foregroundStyle(Color.black)
          .padding(.horizontal, 12).frame(height: 28)
          .background(Capsule().fill(WidgetUI.cu))
      }
      .buttonStyle(.plain)
      .help("Glauka writes a prompt from this advice. You still choose who gets it and click Send.")
      Button { actions.copy(o) } label: {
        Text("Copy").font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.tx2)
          .padding(.horizontal, 12).frame(height: 28)
          .overlay(Capsule().strokeBorder(WidgetUI.hairline, lineWidth: 1))
      }
      .buttonStyle(.plain)
    }
  }
}

/// Wysokości karty i ramki opinii z jednego przebiegu układu.
private struct AdviceFrames: PreferenceKey {
  static let defaultValue: [String: CGFloat] = [:]
  static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) { value.merge(nextValue()) { $1 } }
}

private struct AdviceBodyHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
