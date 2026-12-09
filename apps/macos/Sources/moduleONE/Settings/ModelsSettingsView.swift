// Settings › models i `models › calls` w formie jednej kolumny 360 pt: czerń bez obrysu, JetBrains Mono 12/17 (linia
// klawiszy 11/16), wiersz tytułu 22 pt z wartością po prawej, nagłówki grup na krawędzi kolumny, wiersze 22 pt z wartością
// po prawej, pomoc wiersza z fokusem (opcje, bieżąca pogrubiona, i zdanie), jedna linia klawiszy. Jedyne wypełnienie to
// wiersz z fokusem. W oknie Ustawień (`part`) wiersz tytułu przechodzi do wspólnego nagłówka z `esc`, a `esc back`
// znika z linii klawiszy (robi to `esc` w nagłówku); klawisze daje okno.
// Widok niczego nie robi sam: klawisze i kliknięcia idą do `ModelsPane` (MOCore) przez akcje kontrolera.
import MOCore
import SwiftUI

struct ModelsSettingsActions {
  /// Klawisz z flagą powtórzenia (`KeyPress.phase == .repeat`).
  var key: (ModelsKey, Bool) -> Void = { _, _ in }
  var tapRow: (Int) -> Void = { _ in }
  /// Klik w słowo opcji w pomocy.
  var pick: (String) -> Void = { _ in }
}

struct ModelsSettingsView: View {
  enum Part { case whole, lines, keys }

  let pane: ModelsPane
  var actions = ModelsSettingsActions()
  var width: CGFloat = SurfaceTokens.width
  var part: Part = .whole
  @FocusState private var keyboard: Bool

  var body: some View {
    switch part {
    case .whole: whole
    case .lines: lines
    case .keys: keys
    }
  }

  private var lines: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(pane.lines.enumerated()), id: \.offset) { _, l in line(l) }
      }
      if let f = pane.failure {
        SurfaceSignRow(sign: "?", text: f, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold).padding(.top, SurfaceTokens.partGap)
      }
      if let n = pane.staleNotice {
        SurfaceSignRow(sign: "?", text: n, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold).padding(.top, SurfaceTokens.partGap)
      }
      if let h = pane.help { help(h).padding(.top, SurfaceTokens.partGap) }
    }
  }

  /// W oknie bez `esc back` (robi to `esc` w nagłówku).
  private var keys: some View {
    let k = part == .keys ? GlaukaKeyLine(pane.keys.left.filter { $0.key != "esc" }, pane.keys.right.filter { $0.key != "esc" }) : pane.keys
    return SurfaceKeyLine(line: SurfaceYield.keyLine(k, width: width), singleGap: true) { k in tapKey(k) }
  }

  private var whole: some View {
    VStack(alignment: .leading, spacing: 0) {
      titleRow
      lines.padding(.top, SurfaceTokens.titleGap)
      keys.padding(.top, SurfaceTokens.keyLineTop)
    }
    .padding(SurfaceUI.insets)
    .frame(width: width, alignment: .leading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill))
    .focusable()
    .focusEffectDisabled()
    .focused($keyboard)
    .onAppear { keyboard = true }
    .onKeyPress(phases: [.down, .repeat]) { k in
      let key = Self.key(k)
      guard key != .other else { return .ignored }
      actions.key(key, k.phase == .repeat)
      return .handled
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Models")
  }

  static func key(_ k: KeyPress) -> ModelsKey {
    guard k.modifiers.subtracting(.numericPad).subtracting(.function).isEmpty else { return .other }
    switch k.key {
    case .upArrow: return .up
    case .downArrow: return .down
    case .leftArrow: return .left
    case .rightArrow: return .right
    case .return: return .enter
    case .escape: return .escape
    default: return .other
    }
  }

  private func tapKey(_ k: GlaukaSurface.Key) {
    switch k.key {
    case "↵": actions.key(.enter, false)
    case "esc": actions.key(.escape, false)
    case "←→": actions.key(.right, false)
    case "↑↓": actions.key(.down, false)
    default: break
    }
  }

  // MARK: wiersze

  private var titleRow: some View {
    SurfaceTitleRow {
      HStack(spacing: 0) {
        let parts = pane.title.components(separatedBy: " › ")
        ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
          if i > 0 { Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted) }
          if i == 0 && parts.count > 1 {
            Button { actions.key(.escape, false) } label: { SurfaceName(text: p) }.buttonStyle(.plain).help("Back")
          } else {
            SurfaceName(text: p)
          }
        }
      }
    } trailing: {
      if let v = pane.titleValue { Text(verbatim: v).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize() }
    }
  }

  @ViewBuilder private func line(_ l: ModelsPane.Line) -> some View {
    switch l {
    case let .header(label, note):
      HStack(spacing: 0) {
        Text(verbatim: label).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1)
        Spacer(minLength: SurfaceTokens.dotToName)
        Text(verbatim: note).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1).fixedSize()
      }
      .frame(height: SurfaceTokens.rowHeight)
      .accessibilityElement(children: .combine)
    case let .value(index, label, value, sign, focused, dimmed):
      Button { actions.tapRow(index) } label: {
        HStack(spacing: 0) {
          Text(verbatim: sign ? "?" : "").font(SurfaceUI.body(.bold)).foregroundStyle(SurfaceUI.waiting)
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
          Text(verbatim: label).font(SurfaceUI.body()).foregroundStyle(dimmed ? SurfaceUI.muted : SurfaceUI.text).lineLimit(1)
          Spacer(minLength: SurfaceTokens.dotToName)
          Text(verbatim: value).font(SurfaceUI.body()).foregroundStyle(dimmed ? SurfaceUI.muted : SurfaceUI.value).lineLimit(1).fixedSize()
        }
        .frame(height: SurfaceTokens.rowHeight)
        .background(
          RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius, style: .continuous)
            .fill(focused ? SurfaceUI.highlight : Color.clear)
            .padding(.horizontal, -SurfaceTokens.highlightOutset)
        )
        .settingsFocus(focused)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(label): \(value)")
    case .gap:
      Color.clear.frame(height: SurfaceTokens.partGap)
    case let .bar(used, total):
      (Text(verbatim: String(repeating: "━", count: used)).foregroundColor(SurfaceUI.working)
        + Text(verbatim: String(repeating: "━", count: max(0, total - used))).foregroundColor(WidgetTokens.restTrack.color))
        .font(SurfaceUI.body()).lineLimit(1).fixedSize()
        .frame(height: SurfaceTokens.bodyLeading, alignment: .leading)
        .padding(.leading, SurfaceTokens.signColumn)
        .accessibilityHidden(true)
    case let .notice(text):
      SurfaceSignRow(sign: "?", text: text, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold)
        .padding(.top, SurfaceTokens.partGap)
    }
  }

  /// Pomoc: opcje (bieżąca 600 `text`, reszta `value`, przy wierszach nieczynnych `muted`) i zdanie, co najmniej 3 wiersze.
  private func help(_ h: ModelsPane.Help) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if !h.options.isEmpty {
        HStack(spacing: 0) {
          ForEach(Array(h.options.enumerated()), id: \.offset) { i, o in
            if i > 0 { Text(verbatim: " · ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted) }
            Button { actions.pick(o.word) } label: {
              Text(verbatim: o.word).font(SurfaceUI.body(o.current && !h.dimmed ? .semibold : .regular))
                .foregroundStyle(h.dimmed ? SurfaceUI.muted : o.current ? SurfaceUI.text : SurfaceUI.value)
            }
            .buttonStyle(.plain).disabled(h.dimmed)
            .accessibilityAddTraits(o.current ? .isSelected : [])
          }
        }
        .frame(height: SurfaceTokens.bodyLeading)
      }
      Text(verbatim: h.text).font(SurfaceUI.body()).foregroundStyle(h.dimmed ? SurfaceUI.muted : SurfaceUI.value)
        .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
    }
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(minHeight: 3 * SurfaceTokens.bodyLeading, alignment: .topLeading)
  }
}
