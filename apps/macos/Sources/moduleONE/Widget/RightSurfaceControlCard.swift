// Karta sterowania na Macu docelowym, po prawej pod wcięciem: kto steruje i którym agentem, zegar tury, ikona stopu,
// skrót promptu, wyłącznik `prompts from your Macs` jako wiersz z wartością i jedna linia klawiszy. Model, stany i
// klawisze: `OwnControl` (MOCore); tu tylko rysunek. Czarna powierzchnia bez obrysu, bez ramek w środku; jedyne
// wypełnienie to wiersz wyłącznika z fokusem. Krój JetBrains Mono 12/17, linia klawiszy 11/16, wartości z
// `SurfaceTokens`.
import MOCore
import SwiftUI

struct RightSurfaceControlActions {
  /// Klik w ikonę stopu (`⌘.` idzie tą samą trasą z okna).
  var stop: () -> Void = {}
  /// Klik w wiersz wyłącznika: to samo co klawisz z linii (`space` przy `on`, `⌘↵` przy `off`).
  var toggle: () -> Void = {}
  /// Klik w pozycję linii klawiszy.
  var run: (GlaukaSurface.Key) -> Void = { _ in }
}

struct RightSurfaceControlCard: View {
  let screen: OwnControlScreen
  var width: CGFloat = SurfaceTokens.width
  var focused = false
  var actions = RightSurfaceControlActions()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      title
      Color.clear.frame(height: SurfaceTokens.titleGap)
      if let p = screen.prompt {
        row(p)
        Color.clear.frame(height: SurfaceTokens.partGap)
      }
      if !screen.notes.isEmpty {
        ForEach(Array(screen.notes.enumerated()), id: \.offset) { _, r in row(r) }
        Color.clear.frame(height: SurfaceTokens.partGap)
      }
      toggle
      ForEach(Array(screen.switchNotes.enumerated()), id: \.offset) { _, r in row(r) }
      SurfaceKeyLine(line: screen.keys, focused: focused, singleGap: true, run: actions.run)
        .padding(.top, SurfaceTokens.keyLineTop)
    }
    .padding(EdgeInsets(top: SurfaceTokens.titleTop, leading: SurfaceTokens.padSide, bottom: SurfaceTokens.padBottom,
                        trailing: SurfaceTokens.padSide))
    .frame(width: width, height: screen.height, alignment: .topLeading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(screen.accessibility)
  }

  // MARK: wiersz tytułu

  /// `laptop › Deploy`, tuż za nimi zegar albo słowo stanu, przy prawej krawędzi sama ikona stopu.
  private var title: some View {
    let t = screen.title
    return HStack(spacing: 0) {
      Text(verbatim: t.mac).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
      Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
      Text(verbatim: t.agent).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
      Text(verbatim: " " + t.word).font(SurfaceUI.body()).foregroundStyle(color(t.wordTone)).monospacedDigit()
      if let r = t.rest {
        Text(verbatim: r).font(SurfaceUI.body()).foregroundStyle(t.wordTone == .muted ? SurfaceUI.muted : SurfaceUI.value)
          .monospacedDigit()
      }
      Spacer(minLength: SurfaceTokens.dotToName)
      stop(t.stop)
    }
    .lineLimit(1)
    .frame(height: SurfaceTokens.rowHeight)
  }

  @ViewBuilder private func stop(_ s: OwnLiveStop) -> some View {
    switch s {
    case .none:
      EmptyView()
    case let .active(label), let .inactive(label):
      let on = { if case .active = s { return true }; return false }()
      Button { actions.stop() } label: {
        RoundedRectangle(cornerRadius: SurfaceTokens.stopRadius, style: .continuous)
          .fill(on ? SurfaceUI.text : SurfaceUI.muted)
          .frame(width: SurfaceTokens.stopIcon, height: SurfaceTokens.stopIcon)
          .frame(width: SurfaceTokens.stopHit, height: SurfaceTokens.stopHit)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.horizontal, -(SurfaceTokens.stopHit - SurfaceTokens.stopIcon) / 2)
      .disabled(!on)
      .help(label)
      .accessibilityLabel(label)
    }
  }

  // MARK: wyłącznik

  /// `prompts from your Macs` od kolumny tekstu, wartość po prawej (`off` w `text`). Z fokusem tło podświetlenia.
  private var toggle: some View {
    Button { actions.toggle() } label: {
      HStack(spacing: 0) {
        Text(verbatim: screen.switchLabel).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1)
        Spacer(minLength: SurfaceTokens.dotToName)
        Text(verbatim: screen.switchValue).font(SurfaceUI.body())
          .foregroundStyle(screen.switchStrong ? SurfaceUI.text : SurfaceUI.value).lineLimit(1).fixedSize()
      }
      .padding(.leading, SurfaceTokens.signColumn)
      .frame(height: SurfaceTokens.rowHeight)
      .background(
        RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius, style: .continuous)
          .fill(focused ? SurfaceUI.highlight : .clear)
          .padding(.horizontal, -SurfaceTokens.highlightOutset))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(screen.switchLabel): \(screen.switchValue)")
  }

  // MARK: wiersze

  private func row(_ r: OwnLiveRow) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(r.lines.enumerated()), id: \.offset) { i, line in
        HStack(spacing: 0) {
          Text(verbatim: i == 0 ? (r.sign ?? "") : "").font(SurfaceUI.body(r.signBold ? .bold : .regular))
            .foregroundStyle(color(r.signTone))
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
          Text(verbatim: line).font(SurfaceUI.body()).foregroundStyle(color(r.tone)).lineLimit(1)
        }
        .frame(height: SurfaceTokens.bodyLeading, alignment: .leading)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(r.lines.joined(separator: " "))
  }

  private func color(_ t: OwnLiveTone) -> Color {
    switch t {
    case .text: return SurfaceUI.text
    case .value: return SurfaceUI.value
    case .muted: return SurfaceUI.muted
    case .working: return SurfaceUI.working
    case .waiting: return SurfaceUI.waiting
    case .failed: return SurfaceUI.failed
    }
  }
}
