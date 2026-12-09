// Settings › About w formie jednej kolumny 360 pt (wymiary i barwy jak `MPSurface` w Settings › Multiplayer):
// wiersz tytułu ze stanem po prawej, zdanie o aplikacji, wiersze klucz–wartość z wartością dosuniętą do prawej,
// pomoc wiersza z fokusem i jedna linia klawiszy. Zero ramek w środku: jedyne wypełnienie to wiersz z fokusem.
// Nigdy pasek akcentu z lewej. Widok niczego nie robi sam: klawisze przepisuje na `MPKeyEvent`, a akcję wybiera
// `AboutPane.action` (MOCore, z testami); kliknięcia idą jako fokus wiersza albo akcja klawisza z linii. W oknie
// Ustawień (`part`) wiersz tytułu przechodzi do wspólnego nagłówka z `esc`, a z linii klawiszy znika `esc close`
// (zamknięcie sekcji robi `esc` w nagłówku); klawisze daje okno.
import AppKit
import MOCore
import SwiftUI

struct AboutSettingsActions {
  var perform: (AboutAction) -> Void = { _ in }
  var focus: (AboutRow) -> Void = { _ in }
}

struct AboutSettingsView: View {
  enum Part { case whole, lines, keys }

  let model: AboutPaneModel
  var actions = AboutSettingsActions()
  var part: Part = .whole
  @FocusState private var keyboard: Bool

  /// Najmniej trzy wiersze pomocy (51 pt), żeby kolumna nie skakała między wierszami.
  static let helpMin: CGFloat = 51

  var body: some View {
    switch part {
    case .whole: whole
    case .lines: lines
    case .keys: keysLine
    }
  }

  private var lines: some View {
    VStack(alignment: .leading, spacing: 0) {
      lead
      ForEach(Array(model.groups.enumerated()), id: \.offset) { _, g in
        VStack(spacing: 0) { ForEach(g) { row($0) } }.padding(.top, 6)
      }
      footer.padding(.top, 8)
      help.padding(.top, 6)
    }
  }

  private var whole: some View {
    VStack(alignment: .leading, spacing: 0) {
      titleRow
      lines
      keysLine.padding(.top, WindowTokens.keyLineTop)
    }
    .padding(.top, MPSurface.padTop)
    .padding(.horizontal, MPSurface.padSide)
    .padding(.bottom, MPSurface.padBottom)
    .frame(width: MPSurface.width, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: MPSurface.radius, style: .continuous).fill(MPSurface.bg))
    .shadow(color: .black.opacity(WindowTokens.shadowAlpha), radius: WindowTokens.shadowBlur / 2, y: WindowTokens.shadowY)
    .focusable()
    .focusEffectDisabled()
    .focused($keyboard)
    .onAppear { keyboard = true }
    .onKeyPress(phases: [.down, .repeat]) { k in
      guard let a = AboutPane.action(MultiplayerSettingsView.event(k), model) else { return .ignored }
      actions.perform(a)
      return .handled
    }
  }

  // MARK: wiersze

  private var titleRow: some View {
    HStack(spacing: 6) {
      (Text("settings").font(MPSurface.mono(12, .semibold)).foregroundColor(MPSurface.tx)
        + Text(" › ").font(MPSurface.mono(12)).foregroundColor(MPSurface.dim)
        + Text("about").font(MPSurface.mono(12, .semibold)).foregroundColor(MPSurface.tx))
        .lineLimit(1)
      Spacer(minLength: 10)
      Text(model.titleRight).font(MPSurface.mono(12)).foregroundStyle(MPSurface.tx2).lineLimit(1).truncationMode(.tail)
    }
    .frame(height: MPSurface.titleRow)
  }

  private var lead: some View {
    HStack(spacing: 0) {
      Spacer().frame(width: MPSurface.signCol)
      Text(model.lead).font(MPSurface.mono(12)).foregroundStyle(MPSurface.tx2).lineSpacing(17 - 14.5)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
  }

  private func row(_ l: AboutLine) -> some View {
    HStack(spacing: 8) {
      Spacer().frame(width: MPSurface.signCol - 8)
      Text(l.label).foregroundStyle(l.dimmed ? MPSurface.dim : MPSurface.tx).lineLimit(1).truncationMode(.tail)
        .layoutPriority(-1)
      Spacer(minLength: 6)
      Text(l.value).foregroundStyle(l.dimmed ? MPSurface.dim : MPSurface.color(l.valueTone)).lineLimit(1).fixedSize()
    }
    .font(MPSurface.mono(12))
    .frame(height: MPSurface.titleRow)
    .background(
      RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(l.focused ? MPSurface.focusFill : Color.clear)
        .padding(.horizontal, -WindowTokens.focusOutset))
    .settingsFocus(l.focused)
    .contentShape(Rectangle())
    .onTapGesture { tap(l) }
  }

  /// Pierwszy klik stawia fokus; drugi klik w wiersz z fokusem robi to, co spacja albo Enter w linii klawiszy.
  private func tap(_ l: AboutLine) {
    guard l.focused else { actions.focus(l.row); return }
    if let k = model.keys.first(where: { $0.stroke == .space || $0.stroke == .enter }) { actions.perform(k.action) }
  }

  private var footer: some View {
    HStack(spacing: 0) {
      Text("©").foregroundStyle(MPSurface.dim).frame(width: MPSurface.signCol, alignment: .leading)
      Text(model.footer).foregroundStyle(MPSurface.dim)
      Spacer(minLength: 0)
    }
    .font(MPSurface.mono(12))
    .frame(height: MPSurface.line)
  }

  private var help: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(model.help.enumerated()), id: \.offset) { _, h in
        Text(h.text).font(MPSurface.mono(12)).foregroundStyle(MPSurface.color(h.tone)).lineSpacing(17 - 14.5)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .padding(.leading, MPSurface.signCol)
    .frame(maxWidth: .infinity, minHeight: Self.helpMin, alignment: .topLeading)
  }

  // MARK: linia klawiszy

  /// W oknie bez `esc close` (robi to `esc` w nagłówku); `esc cancel` przy uzbrojonym resecie zostaje.
  private var shownKeys: [AboutKey] { part == .keys ? model.keys.filter { !($0.stroke == .esc && $0.action == .close) } : model.keys }

  private var keysLine: some View {
    HStack(spacing: 16) {
      ForEach(Array(shownKeys.filter { !$0.side }.enumerated()), id: \.offset) { _, k in keyItem(k) }
      Spacer(minLength: 0)
      ForEach(Array(shownKeys.filter(\.side).enumerated()), id: \.offset) { _, k in keyItem(k) }
    }
    .font(MPSurface.mono(11))
    .frame(height: MPSurface.keysRow)
  }

  private func keyItem(_ k: AboutKey) -> some View {
    Button { actions.perform(k.action) } label: {
      HStack(spacing: 6) {
        if !k.label.isEmpty { Text(k.label).fontWeight(.medium).foregroundStyle(MPSurface.tx) }
        if !k.word.isEmpty { Text(k.word).foregroundStyle(MPSurface.tx2) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(k.word.isEmpty ? k.label : k.word)
    .accessibilityLabel(k.word.isEmpty ? k.label : k.word)
  }
}

// MARK: okno klasyczne

/// Settings › About w oknie klasycznym: te same wiersze co pozostałe strony (nazwa, opis zawsze widoczny, kontrolka
/// i przyciski po prawej, linia między wierszami), czcionka systemowa w palecie wcięcia; bez linii klawiszy. Model
/// (`AboutPane.classic`) bierze przełącznik i przyciski z linii klawiszy kolumny, więc klik robi tę samą akcję
/// (`AboutSettingsActions.perform`) co klawisz.
struct AboutClassicView: View {
  let model: AboutClassicModel
  var actions = AboutSettingsActions()
  typealias UI = SettingsClassicUI

  /// Klik w przełącznik albo przycisk wiersza.
  static func click(_ a: AboutAction, _ actions: AboutSettingsActions) { actions.perform(a) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, r in
        if i > 0 { Rectangle().fill(UI.rowLine).frame(height: 1) }
        row(r)
      }
      Text(verbatim: model.footer).font(UI.help()).foregroundStyle(UI.muted).padding(.top, 10)
    }
  }

  private func row(_ r: AboutClassicRow) -> some View {
    HStack(alignment: .center, spacing: WindowTokens.Classic.rowGap) {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: r.title).font(UI.body(.semibold)).foregroundStyle(r.dimmed ? UI.muted : UI.text)
          .fixedSize(horizontal: false, vertical: true)
        ForEach(Array(r.help.enumerated()), id: \.offset) { _, h in
          Text(verbatim: h.text).font(UI.help()).foregroundStyle(tone(h.tone))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(Array(r.buttons.filter(\.quiet).enumerated()), id: \.offset) { _, b in button(b) }
      control(r)
      ForEach(Array(r.buttons.filter { !$0.quiet }.enumerated()), id: \.offset) { _, b in button(b) }
    }
    .padding(.vertical, WindowTokens.Classic.rowPad)
    .opacity(r.dimmed ? 0.55 : 1)
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func control(_ r: AboutClassicRow) -> some View {
    switch r.control {
    case .none:
      EmptyView()
    case let .value(v):
      Text(verbatim: v).font(UI.body()).foregroundStyle(UI.muted).lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: 200, alignment: .trailing)
        .textSelection(.enabled)
    case let .toggle(on, action):
      Toggle(isOn: Binding(get: { on }, set: { _ in Self.click(action, actions) })) { Text(verbatim: r.title) }
        .toggleStyle(SettingsSwitchStyle())
        .accessibilityLabel(r.title)
    }
  }

  private func button(_ b: AboutClassicButton) -> some View {
    Button { Self.click(b.action, actions) } label: { Text(verbatim: b.word) }
      .moButton(b.quiet ? .quiet : .secondary, size: .small, arrow: false)
      .fixedSize()
  }

  private func tone(_ t: MPTone) -> Color {
    switch t {
    case .red: return SurfaceUI.failed
    case .amber: return SurfaceUI.waiting
    case .tx: return UI.text
    default: return UI.muted
    }
  }
}
