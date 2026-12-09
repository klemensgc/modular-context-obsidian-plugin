// Szkic promptu do agenta na innym Twoim Macu na prawej powierzchni pod wcięciem, gdy postać Glauki jest wyłączona
// (bez niej szkic nie miałby gdzie stać). Model, zdania i przyciski: `RightDraft` (MOCore) na stanie `OwnDraft`;
// wysyłka, maska i silny sekret idą przez ten sam `OwnDraftDriver` co szkic po lewej (`own/preview`, potem
// `own/send`), więc bramki są te same. Tu tylko rysunek i kliki: adresat (klik = lista agentów tamtego Maca), pole
// promptu, po podglądzie tekst z zaznaczonymi wartościami i dokładnie to, co wyjdzie, zdania stanu i przyciski
// słowne (Send, Send as shown, Edit, Try again, Cancel). Klawisze działają po cichu trasą `RightDraft.route` z okna.
// Paleta wcięcia, krój zwykły; wysokość mierzy widok (`measured`), okno idzie za nią.
import AppKit
import MOCore
import SwiftUI

struct RightSurfaceDraftActions {
  /// Zmiana tekstu w polu (nigdy nie woła usługi).
  var type: (String) -> Void = { _ in }
  /// Przycisk szkicu (`RightDraft.press`; `agents` otwiera listę).
  var press: (RightDraftAction) -> Void = { _ in }
}

extension RightSurfaceDraftActions {
  /// Przyciski na sterowniku szkicu: tekst do `type`, akcje przez `RightDraft.press`, lista agentów przez `agents`.
  /// Ta sama droga w aplikacji i w testach.
  static func over(_ own: OwnDraftDriver, agents: @escaping () -> Void) -> RightSurfaceDraftActions {
    RightSurfaceDraftActions(type: { [weak own] t in own?.type(t) },
                             press: { [weak own] a in
                               if a == .agents { agents() } else if let own { RightDraft.press(a, own) }
                             })
  }
}

/// Klawisz okna prawej powierzchni przy szkicu: trasa `RightDraft.route` (sam Enter nic nie wysyła, ⌘Enter to Send
/// w pisaniu i druga zgoda przy masce, `esc` krok wstecz, powtórzenie nic), reszta do pola tekstu. true = okno połknęło
/// klawisz.
enum RightSurfaceDraftKeys {
  static func handle(_ e: NSEvent, own: OwnDraftDriver, composing: Bool) -> Bool {
    guard e.type == .keyDown, let d = own.desk.draft else { return false }
    switch RightDraft.route(keyCode: e.keyCode, flags: RightKeyFlags(rawValue: e.modifierFlags.rawValue), isRepeat: e.isARepeat,
                            phase: d.phase, composing: composing) {
    case .pass: return false
    case .swallow: return true
    case let .act(a):
      RightDraft.press(a, own, isRepeat: e.isARepeat)
      return true
    }
  }
}

private enum D {
  static let pad: CGFloat = 12
  static let gap: CGFloat = 10
  static let row: CGFloat = 26
  static let fieldPad = EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
  static let fieldRadius: CGFloat = 8
  static let buttonGap: CGFloat = 8
  /// Wiersze pola, zanim przewinie się w środku.
  static let fieldLines = 6
}

struct RightSurfaceDraftView: View {
  let draft: OwnDraft
  var width: CGFloat = SurfaceTokens.width
  var actions = RightSurfaceDraftActions()
  var measured: (CGFloat) -> Void = { _ in }
  @FocusState private var field: Bool

  var body: some View {
    let m = RightDraft.screen(draft)
    let editable: Bool = m.editable
    let label: String = "Prompt for " + m.agent + " on " + m.mac
    let scroll = ScrollView(.vertical, showsIndicators: false) { measuredContent(m) }
    let framed = scroll.onPreferenceChange(DraftHeightKey.self) { (h: CGFloat) in measured(h) }
      .frame(width: width, alignment: .topLeading)
      .background(chrome)
      .clipShape(SurfaceUI.shape())
    return framed
      .onAppear { focusField(editable) }
      .onChange(of: draft.phase) { (_: OwnDraftPhase, p: OwnDraftPhase) in focusField(p == .editing || p == .couldNotSend) }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(Text(verbatim: label))
  }

  private func measuredContent(_ m: RightDraftScreen) -> some View {
    content(m)
      .padding(D.pad)
      .frame(width: width, alignment: .topLeading)
      .background(GeometryReader { (g: GeometryProxy) in Color.clear.preference(key: DraftHeightKey.self, value: g.size.height) })
  }

  private func content(_ m: RightDraftScreen) -> some View {
    VStack(alignment: .leading, spacing: D.gap) {
      header(m)
      prompt(m)
      if let l = m.leaves { leaves(l) }
      notes(m.notes)
      buttons(m.buttons)
    }
  }

  private var chrome: some View {
    SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY)
  }

  private func notes(_ ns: [RightDraftNote]) -> some View {
    ForEach(Array(ns.enumerated()), id: \.offset) { _, n in
      Text(verbatim: n.text).font(WidgetUI.sans(12)).foregroundStyle(tone(n.tone))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func buttons(_ bs: [RightDraftButton]) -> some View {
    HStack(spacing: D.buttonGap) {
      ForEach(Array(bs.enumerated()), id: \.offset) { _, b in button(b) }
      Spacer(minLength: 0)
    }
  }

  // MARK: adresat

  /// „Prompt for Deploy on studio ⌄” (klik = lista agentów tamtego Maca), po prawej kropka i słowo stanu.
  private func header(_ m: RightDraftScreen) -> some View {
    HStack(spacing: 8) {
      Button { actions.press(.agents) } label: {
        HStack(spacing: 6) {
          (Text(verbatim: "Prompt for ").foregroundColor(WidgetUI.tx2)
            + Text(verbatim: m.agent).foregroundColor(WidgetUI.tx).fontWeight(.semibold)
            + Text(verbatim: " on ").foregroundColor(WidgetUI.tx2)
            + Text(verbatim: m.mac).foregroundColor(WidgetUI.tx).fontWeight(.semibold))
            .font(WidgetUI.sans(13)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
          SurfaceChevron()
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(false)
      .help("Choose another agent on \(m.mac)")
      Spacer(minLength: 6)
      HStack(spacing: SurfaceTokens.dotToName) {
        if let d = m.reachDot { SurfaceDot(color: SurfaceUI.dot(d)) }
        Text(verbatim: m.reachWord).font(WidgetUI.sans(12)).foregroundStyle(m.reachFailed ? WidgetUI.red : WidgetUI.dim)
          .lineLimit(1).fixedSize()
      }
    }
    .frame(minHeight: D.row)
  }

  // MARK: prompt

  @ViewBuilder private func prompt(_ m: RightDraftScreen) -> some View {
    Group {
      if m.editable {
        TextField("", text: Binding(get: { draft.text }, set: { actions.type($0) }),
                  prompt: Text(verbatim: "Type a prompt for \(m.agent)").foregroundColor(WidgetUI.dim), axis: .vertical)
          .textFieldStyle(.plain).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
          .lineLimit(1...D.fieldLines)
          .focused($field)
          .accessibilityLabel("Prompt for \(m.agent)")
      } else {
        marked(m).font(WidgetUI.sans(13)).fixedSize(horizontal: false, vertical: true)
          .accessibilityLabel(draft.text)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(D.fieldPad)
    .background(RoundedRectangle(cornerRadius: D.fieldRadius, style: .continuous).fill(WidgetUI.option))
    .overlay(RoundedRectangle(cornerRadius: D.fieldRadius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
  }

  /// Tekst po podglądzie: wartości, które usługa zamaskowała, podkreślone w bursztynie (silny sekret w czerwieni).
  private func marked(_ m: RightDraftScreen) -> Text {
    let tint = m.blocked ? WidgetUI.red : WidgetUI.amber
    return m.pieces.reduce(Text(verbatim: "")) { t, p in
      p.marked
        ? t + Text(verbatim: p.text).foregroundColor(m.blocked ? tint : WidgetUI.tx).underline(true, color: tint)
        : t + Text(verbatim: p.text).foregroundColor(WidgetUI.tx)
    }
  }

  /// Dokładnie ten tekst wyjdzie z tego Maca (już zamaskowany).
  private func leaves(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: "What leaves this Mac").font(WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.tx2)
      Text(verbatim: text).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
  }

  // MARK: przyciski

  @ViewBuilder private func button(_ b: RightDraftButton) -> some View {
    let tap = { actions.press(b.action) }
    switch b.role {
    case .primary:
      Button(b.title, action: tap).moButton(.primary, size: .small, arrow: false).disabled(!b.enabled).focusable(false)
    case .secondary:
      Button(b.title, action: tap).moButton(.secondary, size: .small).fullOutline().disabled(!b.enabled).focusable(false)
    case .quiet:
      Button(b.title, action: tap).moButton(.quiet, size: .small).disabled(!b.enabled).focusable(false)
    }
  }

  // MARK: pomocnicze

  /// Fokus w polu z kursorem na końcu tekstu (gotowe zdanie z „Ask for context” nie jest zaznaczone w całości, więc
  /// pierwszy wpisany znak go nie zastępuje).
  private func focusField(_ on: Bool) {
    DispatchQueue.main.async {
      field = on
      guard on else { return }
      let text = draft.text
      DispatchQueue.main.async {
        for w in NSApp.windows {
          guard let ed = w.firstResponder as? NSTextView, ed.isFieldEditor, ed.string == text else { continue }
          ed.setSelectedRange(NSRange(location: (ed.string as NSString).length, length: 0))
        }
      }
    }
  }

  private func tone(_ t: RightDraftNote.Tone) -> Color {
    switch t {
    case .value: return WidgetUI.tx2
    case .waiting: return WidgetUI.amber
    case .failed: return WidgetUI.red
    }
  }
}

private struct DraftHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
