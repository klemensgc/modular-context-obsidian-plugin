// Karta pytania od osoby po prawej pod wcięciem (a niżej karta prośby do Twojego agenta, `RightSurfaceRequestCard`,
// model `RightRequest`): imię i stan, tarcza z loginem, kod, pytanie jako cytat, linie zakresu i pole odpowiedzi.
// Pod wcięciem pytanie od osoby rysuje dziś karta wiadomości (`RightSurfaceMessageCard`, model `RightMessage`): rozmowa
// z dymkami i szkicem agenta; dawna karta wierszami zostaje dla uprzęży i trybu z legendą klawiszy w testach.
// Model i stany: `MultiplayerPanel` i `RightQuestion` (MOCore), ten sam co ekran w Ustawieniach; tu tylko rysunek.
// Czarna powierzchnia bez obrysu i bez ramek w środku, krój JetBrains Mono 12/17, wartości z `SurfaceTokens`. Bez
// legendy klawiszy („Show keyboard hints” wyłączone, domyślnie) zdania zawija układ w kolumnie tekstu, a w miejscu
// linii klawiszy stoją zdania stanu pełnymi słowami i rząd przycisków ze słowami (`RightQuestionScreen.buttons`);
// przyciski zgody i wysyłki nie biorą fokusu klawiatury. Z legendą: dawna linia klawiszy 11/16. Klawiatura przychodzi
// z okna (`RightSurfacePanel.wire`), klik w przycisk albo pozycję linii robi to samo co jej klawisz.
import MOCore
import SwiftUI

struct RightSurfaceQuestionActions {
  /// Klik w pozycję linii klawiszy (`send`, `decline`, `retry`, `copy …`, `esc`).
  var run: (MPKey) -> Void = { _ in }
}

struct RightSurfaceQuestionCard: View {
  let screen: RightQuestionScreen
  var width: CGFloat = SurfaceTokens.width
  var actions = RightSurfaceQuestionActions()

  @Environment(\.surfaceKeyHints) private var hints

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      title
      Color.clear.frame(height: SurfaceTokens.titleGap)
      ForEach(Array(screen.rows.enumerated()), id: \.offset) { i, r in
        if !hints, i < screen.texts.count, let t = screen.texts[i] { plainRow(r, text: t) } else { row(r) }
      }
      if hints {
        keyLine.padding(.top, SurfaceTokens.keyLineTop)
      } else {
        plainBottom
      }
    }
    .padding(EdgeInsets(top: SurfaceTokens.titleTop, leading: SurfaceTokens.padSide, bottom: SurfaceTokens.padBottom,
                        trailing: SurfaceTokens.padSide))
    .frame(width: width, height: hints ? screen.hintsHeight : screen.height, alignment: .topLeading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    // Okno stoi na wyższej z wysokości (bez legendy); z legendą karta jest niższa i stoi u góry okna.
    .frame(height: screen.height, alignment: .top)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(screen.accessibility)
  }

  // MARK: bez legendy klawiszy

  /// Kolumna tekstu w pełnych znakach kroju: układ zawija zdanie w tych samych miejscach, z których model liczy
  /// wysokość, więc nic nie jest ucięte.
  private var textColumn: CGFloat {
    CGFloat(MultiplayerQuestionPane.columns(width)) * SurfaceTokens.charWidth + 1
  }

  /// Wiersz z tekstem jako jedno zdanie zawijane przez układ (wysokość wiersza z modelu).
  @ViewBuilder private func plainRow(_ r: RightQuestionRow, text: String) -> some View {
    switch r {
    case let .text(_, tone):
      HStack(alignment: .top, spacing: 0) {
        Color.clear.frame(width: SurfaceTokens.signColumn)
        wrapped(text, color(tone))
      }
      .frame(height: r.height, alignment: .topLeading)
    case let .signed(sign, signTone, bold, lines, tone, cap):
      let block = HStack(alignment: .top, spacing: 0) {
        Text(verbatim: sign).font(SurfaceUI.body(bold ? .bold : .regular)).foregroundStyle(color(signTone))
          .frame(width: SurfaceTokens.signColumn, height: SurfaceTokens.bodyLeading, alignment: .leading)
        wrapped(text, color(tone))
      }
      if lines.count > cap {
        ScrollView(.vertical, showsIndicators: false) { block.frame(maxWidth: .infinity, alignment: .leading) }
          .frame(height: r.height)
          .mask(VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: SurfaceTokens.fadeHeight)
          })
      } else {
        block.frame(height: r.height, alignment: .topLeading)
      }
    case let .field(_, placeholder, focused):
      HStack(alignment: .top, spacing: 0) {
        Text(verbatim: "›").font(SurfaceUI.body(.semibold)).foregroundStyle(focused ? SurfaceUI.working : SurfaceUI.muted)
          .frame(width: SurfaceTokens.signColumn, height: SurfaceTokens.bodyLeading, alignment: .leading)
        if text.isEmpty {
          HStack(spacing: 0) {
            if focused {
              Rectangle().fill(SurfaceUI.text).frame(width: SurfaceTokens.cursor.width, height: SurfaceTokens.cursor.height)
            }
            if let p = placeholder { line((focused ? " " : "") + p, SurfaceUI.muted) }
          }
          .frame(height: SurfaceTokens.bodyLeading)
        } else {
          // Ostatnie wiersze tekstu (jak w modelu), kursor za ostatnim znakiem przy fokusie.
          (Text(verbatim: text).foregroundColor(SurfaceUI.text) + Text(verbatim: focused ? "▌" : "").foregroundColor(SurfaceUI.text))
            .font(SurfaceUI.body()).surfaceLeading()
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: textColumn - SurfaceTokens.charWidth, alignment: .leading)
            .frame(height: r.height, alignment: .bottomLeading)
            .clipped()
        }
      }
      .frame(height: r.height, alignment: .topLeading)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(text.isEmpty ? (placeholder ?? "") : text)
    default:
      row(r)
    }
  }

  private func wrapped(_ t: String, _ c: Color) -> some View {
    Text(verbatim: t).font(SurfaceUI.body()).foregroundStyle(c)
      .surfaceLeading()
      .fixedSize(horizontal: false, vertical: true)
      .frame(width: textColumn, alignment: .leading)
      .textSelection(.enabled)
  }

  /// Zdania stanu (pełne słowa) i rząd przycisków ze słowami w miejscu linii klawiszy.
  @ViewBuilder private var plainBottom: some View {
    if !screen.notes.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(screen.notes.enumerated()), id: \.offset) { _, n in
          Text(verbatim: n.text).font(SurfaceUI.body()).foregroundStyle(color(n.tone)).monospacedDigit()
            .surfaceLeading()
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width - 2 * SurfaceTokens.padSide, alignment: .leading)
            .frame(height: CGFloat(n.lines) * SurfaceTokens.bodyLeading, alignment: .topLeading)
        }
      }
      .padding(.top, SurfaceTokens.keyLineTop)
    }
    VStack(alignment: .leading, spacing: SurfaceTokens.buttonGap) {
      ForEach(Array(screen.buttonRows.enumerated()), id: \.offset) { _, row in
        HStack(spacing: SurfaceTokens.buttonGap) {
          ForEach(Array(row.enumerated()), id: \.offset) { _, b in plainButton(b).fixedSize() }
          Spacer(minLength: 0)
        }
        .frame(height: RightQuestion.buttonRow)
      }
    }
    .padding(.top, SurfaceTokens.keyLineTop)
  }

  /// Przycisk ze słowem: ta sama droga co klik w pozycję linii klawiszy. Fokus klawiatury wyłącznie z decyzji
  /// `RightQuestion.takesKeyboardFocus` (zgoda i wysyłka nigdy), bez skrótu klawiszowego.
  @ViewBuilder private func plainButton(_ b: RightQuestionButton) -> some View {
    let tap = { actions.run(b.key) }
    switch b.role {
    case .primary:
      Button(b.title, action: tap).moButton(.primary, size: .small, arrow: false).focusable(b.takesKeyboardFocus)
    case .secondary:
      Button(b.title, action: tap).moButton(.secondary, size: .small).fullOutline().focusable(b.takesKeyboardFocus)
    case .quiet:
      Button(b.title, action: tap).moButton(.quiet, size: .small).focusable(b.takesKeyboardFocus)
    }
  }

  // MARK: wiersz tytułu

  /// Imię (600) po lewej, stan po prawej w całości w barwie stanu.
  private var title: some View {
    SurfaceTitleRow(spacing: 0) {
      SurfaceName(text: screen.name)
    } trailing: {
      Text(verbatim: screen.state).font(SurfaceUI.body()).foregroundStyle(color(screen.stateTone)).lineLimit(1).fixedSize()
        .monospacedDigit()
    }
  }

  // MARK: wiersze

  @ViewBuilder private func row(_ r: RightQuestionRow) -> some View {
    switch r {
    case .gap:
      Color.clear.frame(height: SurfaceTokens.partGap)
    case let .shield(t):
      HStack(spacing: 0) {
        Image(systemName: "checkmark.shield").font(.system(size: SurfaceTokens.shieldSize)).foregroundStyle(SurfaceUI.value)
          .frame(width: SurfaceTokens.signColumn, alignment: .leading)
        line(t, SurfaceUI.value)
      }
      .frame(height: SurfaceTokens.bodyLeading)
    case let .kv(k, v):
      HStack(spacing: 0) {
        Color.clear.frame(width: SurfaceTokens.signColumn)
        Text(verbatim: k).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
          .frame(width: SurfaceTokens.keyColumn, alignment: .leading)
        line(v, SurfaceUI.value)
      }
      .frame(height: SurfaceTokens.bodyLeading)
    case let .text(rows, tone):
      rowsBlock(sign: nil, signTone: .dim, bold: false, rows: rows, tone: tone)
    case let .signed(sign, signTone, bold, rows, tone, cap):
      if rows.count > cap {
        ScrollView(.vertical, showsIndicators: false) {
          rowsBlock(sign: sign, signTone: signTone, bold: bold, rows: rows, tone: tone)
        }
        .frame(height: CGFloat(cap) * SurfaceTokens.bodyLeading)
        .mask(VStack(spacing: 0) {
          Rectangle()
          LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: SurfaceTokens.fadeHeight)
        })
      } else {
        rowsBlock(sign: sign, signTone: signTone, bold: bold, rows: rows, tone: tone)
      }
    case let .field(rows, placeholder, focused):
      field(rows, placeholder: placeholder, focused: focused)
    }
  }

  /// Wiersze po 17 pt, znak tylko przy pierwszym.
  private func rowsBlock(sign: String?, signTone: MPTone, bold: Bool, rows: [String], tone: MPTone) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.offset) { i, t in
        HStack(spacing: 0) {
          Text(verbatim: i == 0 ? (sign ?? "") : "").font(SurfaceUI.body(bold ? .bold : .regular)).foregroundStyle(color(signTone))
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
          line(t, color(tone))
        }
        .frame(height: SurfaceTokens.bodyLeading)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(rows.joined(separator: " "))
  }

  /// Pole: znak `›` (miedź przy fokusie), tekst, kursor blokowy 7 × 14 pt tylko przy fokusie.
  private func field(_ rows: [String], placeholder: String?, focused: Bool) -> some View {
    let shown = rows.isEmpty ? [""] : rows
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(shown.enumerated()), id: \.offset) { i, t in
        HStack(spacing: 0) {
          Text(verbatim: i == 0 ? "›" : "").font(SurfaceUI.body(.semibold))
            .foregroundStyle(focused ? SurfaceUI.working : SurfaceUI.muted)
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
          if !t.isEmpty { line(t, SurfaceUI.text).fixedSize() }
          if focused && i == shown.count - 1 {
            Rectangle().fill(SurfaceUI.text)
              .frame(width: SurfaceTokens.cursor.width, height: SurfaceTokens.cursor.height)
          }
          if let p = placeholder, rows.isEmpty {
            line((focused ? " " : "") + p, SurfaceUI.muted)
          }
          Spacer(minLength: 0)
        }
        .frame(height: SurfaceTokens.bodyLeading)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(rows.isEmpty ? (placeholder ?? "") : rows.joined(separator: " "))
  }

  private func line(_ t: String, _ c: Color) -> some View {
    Text(verbatim: t).font(SurfaceUI.body()).foregroundStyle(c).lineLimit(1)
  }

  // MARK: linia klawiszy

  /// Pozycje po lewej (przyciski), zdanie stanu w miejscu linii albo odliczanie dosunięte do prawej. Bez fokusu cała
  /// linia w `muted`, pozycje dalej są przyciskami.
  private var keyLine: some View {
    let k = screen.keys
    let lit = screen.focused
    return HStack(spacing: 0) {
      if let s = k.sentence {
        Text(verbatim: s).font(SurfaceUI.key()).foregroundStyle(lit ? color(k.sentenceTone) : SurfaceUI.muted).lineLimit(1)
          .fixedSize()
          .help(k.sentenceFull ?? s)
          .accessibilityLabel(k.sentenceFull ?? s)
        if !k.keys.isEmpty { Color.clear.frame(width: SurfaceTokens.keySpacing) }
      }
      HStack(spacing: SurfaceTokens.keySpacing) {
        ForEach(Array(k.keys.enumerated()), id: \.offset) { _, key in button(key, lit: lit).fixedSize() }
      }
      Spacer(minLength: k.side == nil ? 0 : SurfaceTokens.keySpacing)
      if let side = k.side {
        Text(verbatim: side.text).font(SurfaceUI.key()).foregroundStyle(lit || side.tone == .amber ? color(side.tone) : SurfaceUI.muted)
          .monospacedDigit().lineLimit(1).fixedSize()
      }
    }
    .frame(height: SurfaceTokens.keyLineHeight)
  }

  private func button(_ k: MPKey, lit: Bool) -> some View {
    Button { actions.run(k) } label: {
      HStack(spacing: k.word.isEmpty ? 0 : SurfaceTokens.keyWordGap) {
        Text(verbatim: k.label).font(SurfaceUI.key(.medium)).foregroundStyle(lit ? SurfaceUI.text : SurfaceUI.muted)
        if !k.word.isEmpty {
          Text(verbatim: k.word).font(SurfaceUI.key()).foregroundStyle(lit ? SurfaceUI.value : SurfaceUI.muted)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(k.word.isEmpty ? k.label : k.word)
    .accessibilityLabel(k.word.isEmpty ? k.label : k.word)
  }

  private func color(_ t: MPTone) -> Color {
    switch t {
    case .tx: return SurfaceUI.text
    case .tx2: return SurfaceUI.value
    case .dim: return SurfaceUI.muted
    case .amber: return SurfaceUI.waiting
    case .red: return SurfaceUI.failed
    case .copper: return SurfaceUI.working
    }
  }
}

// MARK: - karta wiadomości (pytanie od osoby jako rozmowa)

/// Kliknięcia karty wiadomości: każde idzie do `MultiplayerPanel.messageRun` (to samo, co karta rysuje teraz).
struct RightSurfaceMessageActions {
  var run: (RightMessageAction) -> Void = { _ in }
}

extension RightSurfaceMessageActions {
  /// Spięcie z panelem karty: `messageRun`, a gdy karta nie ma już pytania, zamknięcie. Jedna droga dla okna i uprzęży.
  static func over(_ panel: @escaping () -> MultiplayerPanel?, close: @escaping () -> Void) -> RightSurfaceMessageActions {
    RightSurfaceMessageActions(run: { a in
      guard let p = panel() else { return }
      if p.messageRun(a) == .close { close() }
    })
  }
}

/// Karta wiadomości od osoby pod wcięciem (makieta „Multiplayer jako rozmowa”, części 1 i 2): imię, tarcza i czas
/// w nagłówku, wiadomość jako dymek po lewej, pole „Write a reply…” ze strzałką i przyciski. Szkic agenta to dymek po
/// prawej z przerywaną linią; wysłana odpowiedź to pełny dymek. Model, wysokości i stany: `RightMessage` (MOCore);
/// każda część stoi na wysokości z modelu, a tekst mierzy ten sam krój (`measure`), więc karta ma dokładnie
/// `screen.height`. Krój Inter Tight (albo systemowy), kolory wcięcia; przyciski kroków szkicu, wysyłki i odmowy nie
/// biorą fokusu klawiatury. Pisanie przychodzi z okna (`RightSurfacePanel.wire`), jak w dawnej karcie.
struct RightSurfaceMessageCard: View {
  let screen: RightMessageScreen
  var width: CGFloat = SurfaceTokens.width
  var actions = RightSurfaceMessageActions()

  private typealias T = RightMessageTokens

  /// Krój karty w AppKit (do pomiaru): Inter Tight albo systemowy, jak `WidgetUI.sans`.
  static func nsFont(_ size: CGFloat) -> NSFont {
    let s = max(WidgetUI.minSize, size)
    return (WidgetUI.hasInterTight ? NSFont(name: "Inter Tight", size: s) : nil) ?? .systemFont(ofSize: s)
  }

  /// Wysokość tekstu krojem karty przy szerokości (`RightMessageMeasure`).
  static func measure(_ t: String, _ w: CGFloat, _ size: CGFloat) -> CGFloat {
    let r = ((t.isEmpty ? " " : t) as NSString).boundingRect(
      with: NSSize(width: max(1, w), height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: nsFont(size)])
    return ceil(r.height)
  }

  private var room: CGFloat { width - 2 * T.padSide }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      ForEach(Array(screen.parts.enumerated()), id: \.offset) { i, p in
        part(p)
          .frame(height: p.height, alignment: .topLeading)
          .padding(.top, RightMessage.top(p, after: i == 0 ? nil : screen.parts[i - 1]))
      }
    }
    .padding(EdgeInsets(top: T.padTop, leading: T.padSide, bottom: T.padBottom, trailing: T.padSide))
    .frame(width: width, height: screen.height, alignment: .topLeading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(screen.accessibility)
  }

  // MARK: nagłówek

  /// Imię, tarcza (klik rozwija tożsamość i zakres), po prawej kolejka i czas do wygaśnięcia.
  private var header: some View {
    HStack(spacing: 6) {
      Text(verbatim: screen.name).font(WidgetUI.sans(T.title, .semibold)).foregroundStyle(WidgetUI.tx)
        .lineLimit(1).truncationMode(.tail)
      if screen.shield {
        Button { actions.run(.shield) } label: {
          Image(systemName: "checkmark.shield").font(.system(size: 12, weight: .regular))
            .foregroundStyle(screen.shieldOpen ? WidgetUI.tx : WidgetUI.dim)
            .frame(width: 18, height: 18)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(RightQuestion.takesKeyboardFocus(message: .shield))
        .help(screen.shieldOpen ? "Hide who sent this" : "Who sent this")
        .accessibilityLabel(screen.shieldOpen ? "Hide sender details" : "Show sender details")
      }
      Spacer(minLength: 8)
      if let q = screen.queue {
        Text(verbatim: q).font(WidgetUI.sans(T.small)).foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize()
      }
      if !screen.corner.isEmpty {
        Text(verbatim: screen.corner).font(WidgetUI.mono(T.small)).foregroundStyle(color(screen.cornerTone))
          .lineLimit(1).fixedSize()
          .accessibilityLabel(screen.cornerTone == .amber || screen.corner.hasSuffix("min") ? "Expires in \(screen.corner)" : screen.corner)
      }
    }
    .frame(height: T.header)
  }

  // MARK: części

  @ViewBuilder private func part(_ p: RightMessagePart) -> some View {
    switch p {
    case let .identity(lines, shown): identity(lines, shown: shown)
    case let .bubble(b): bubble(b)
    case let .caption(t, tone, _):
      Text(verbatim: t).font(WidgetUI.sans(T.small)).foregroundStyle(color(tone))
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: room, alignment: .trailing)
        .multilineTextAlignment(.trailing)
    case let .note(t, tone, _):
      Text(verbatim: t).font(WidgetUI.sans(T.small)).foregroundStyle(color(tone))
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: room, alignment: .leading)
    case let .field(text, placeholder, arrow, lit, textHeight, shown):
      field(text, placeholder: placeholder, arrow: arrow, lit: lit, textHeight: textHeight, shown: shown, height: p.height)
    case let .buttons(rows, note):
      VStack(alignment: .leading, spacing: T.buttonGap) {
        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
          HStack(spacing: T.buttonGap) {
            ForEach(Array(row.enumerated()), id: \.offset) { _, b in button(b).fixedSize() }
            if i == rows.count - 1, let n = note {
              Text(verbatim: n).font(WidgetUI.sans(T.small)).foregroundStyle(WidgetUI.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
          }
          .frame(height: T.buttonRow)
        }
      }
    }
  }

  /// Tożsamość pod tarczą: „Verified by Tailscale”, konto, kod słowny i linie zakresu z usługi.
  private func identity(_ lines: [RightMessageIdentityLine], shown: CGFloat) -> some View {
    let full = lines.reduce(0) { $0 + $1.height }
    let column = VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
        HStack(alignment: .top, spacing: 0) {
          if !l.label.isEmpty {
            Text(verbatim: l.label).font(WidgetUI.sans(T.small)).foregroundStyle(WidgetUI.dim)
              .frame(width: T.identityLabel, alignment: .leading)
          }
          Text(verbatim: l.value).font(WidgetUI.sans(T.small, l.strong ? .semibold : .regular)).foregroundStyle(color(l.tone))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .frame(height: l.height, alignment: .topLeading)
      }
    }
    return Group {
      if full > shown {
        ScrollView(.vertical, showsIndicators: false) { column }.frame(height: shown)
      } else {
        column.frame(height: shown, alignment: .topLeading)
      }
    }
    .padding(.vertical, T.identityPadV)
    .padding(.horizontal, T.identityPadH)
    .frame(width: room, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(WidgetUI.card))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
    .accessibilityElement(children: .combine)
  }

  /// Dymek: wiadomość po lewej, szkic i odpowiedź po prawej; długi tekst przewija się w środku dymka.
  @ViewBuilder private func bubble(_ b: RightMessageBubble) -> some View {
    let incoming = b.style == .incoming
    let share = incoming || b.style == .outgoing ? T.bubbleShare : T.draftShare
    let textW = room * share - 2 * T.bubblePadH
    let ink: Color = b.style == .outgoing ? WidgetUI.stage : (b.style == .reading ? WidgetUI.tx2 : WidgetUI.tx)
    let shape = UnevenRoundedRectangle(cornerRadii: .init(topLeading: T.bubbleRadius, bottomLeading: incoming ? T.bubbleTail : T.bubbleRadius,
                                                          bottomTrailing: incoming ? T.bubbleRadius : T.bubbleTail, topTrailing: T.bubbleRadius),
                                       style: .continuous)
    let text = Group {
      if b.style == .reading {
        HStack(spacing: 4) {
          Text(verbatim: b.text).font(WidgetUI.sans(T.body)).foregroundStyle(ink).lineLimit(1)
          HStack(spacing: 3) {
            ForEach([0.9, 0.6, 0.3], id: \.self) { o in Circle().fill(WidgetUI.cu.opacity(o)).frame(width: 4, height: 4) }
          }
        }
      } else {
        Text(verbatim: b.text).font(WidgetUI.sans(T.body)).foregroundStyle(ink)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: textW, alignment: .leading)
          .textSelection(.enabled)
      }
    }
    let inner = Group {
      if b.scrolls {
        ScrollView(.vertical, showsIndicators: false) { text.frame(maxWidth: .infinity, alignment: .leading) }
          .frame(width: textW, height: b.shownHeight)
          .mask(VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: SurfaceTokens.fadeHeight)
          })
      } else {
        text.frame(height: b.shownHeight, alignment: .topLeading)
      }
    }
    .padding(.vertical, T.bubblePadV)
    .padding(.horizontal, T.bubblePadH)
    .background {
      switch b.style {
      case .incoming: shape.fill(WidgetUI.option)
      case .outgoing: shape.fill(WidgetUI.tx)
      case .draft, .reading:
        shape.strokeBorder(b.editing ? WidgetUI.tx2 : ButtonTokens.borderHover.color,
                           style: StrokeStyle(lineWidth: 1, dash: b.editing ? [] : [4, 3]))
      }
    }
    HStack(spacing: 0) {
      if !incoming { Spacer(minLength: 0) }
      if b.editable && !b.editing {
        Button { actions.run(.editDraft) } label: { inner.contentShape(Rectangle()) }
          .buttonStyle(.plain)
          .focusable(RightQuestion.takesKeyboardFocus(message: .editDraft))
          .help("Click to edit the draft")
          .accessibilityLabel("Draft: \(b.text)")
      } else {
        inner
      }
      if incoming { Spacer(minLength: 0) }
    }
    .frame(width: room)
  }

  /// Pole odpowiedzi albo powodu: tekst (koniec długiego tekstu), podpowiedź i strzałka wysyłki (klik).
  private func field(_ text: String, placeholder: String, arrow: Bool, lit: Bool, textHeight: CGFloat, shown: CGFloat,
                     height: CGFloat) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Group {
        if text.isEmpty {
          Text(verbatim: placeholder).font(WidgetUI.sans(T.body)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        } else {
          Text(verbatim: text).font(WidgetUI.sans(T.body)).foregroundStyle(WidgetUI.tx)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: shown, alignment: .bottomLeading)
      .clipped()
      if arrow {
        Button { actions.run(.sendReply) } label: {
          Image(systemName: "arrow.up").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(lit ? WidgetUI.stage : WidgetUI.dim)
            .frame(width: T.arrow, height: T.arrow)
            .background(Circle().fill(lit ? WidgetUI.tx : WidgetUI.line))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(RightQuestion.takesKeyboardFocus(message: .sendReply))
        .disabled(!lit)
        .help("Send reply")
        .accessibilityLabel("Send reply")
      }
    }
    .padding(.leading, T.fieldPadLeading)
    .padding(.trailing, T.fieldPadTrailing)
    .frame(width: room, height: height)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(text.isEmpty ? placeholder : text)
  }

  /// Przycisk ze słowem; fokus klawiatury wyłącznie z decyzji `RightQuestion.takesKeyboardFocus`, bez skrótu.
  @ViewBuilder private func button(_ b: RightMessageButton) -> some View {
    let tap = { actions.run(b.action) }
    switch b.role {
    case .primary:
      Button(b.title, action: tap).moButton(.primary, size: .small, arrow: false).focusable(b.takesKeyboardFocus)
    case .secondary:
      Button(b.title, action: tap).moButton(.secondary, size: .small).fullOutline().focusable(b.takesKeyboardFocus)
    case .quiet:
      Button(b.title, action: tap).moButton(.quiet, size: .small).focusable(b.takesKeyboardFocus)
    }
  }

  private func color(_ t: MPTone) -> Color {
    switch t {
    case .tx: return WidgetUI.tx
    case .tx2: return WidgetUI.tx2
    case .dim: return WidgetUI.dim
    case .amber: return WidgetUI.amber
    case .red: return WidgetUI.red
    case .copper: return WidgetUI.cu
    }
  }
}

// MARK: - prośba do Twojego agenta

/// Przyciski karty prośby. Każdy idzie do `MultiplayerPanel.requestRun` albo `focus` (te same akcje i strażniki co
/// ekran zgody w Ustawieniach); „Choose another” tylko rozwija listę w karcie, „Later” i „Done” zamykają kartę bez
/// decyzji (prośba czeka w usłudze).
struct RightSurfaceRequestActions {
  var run: (MPAction) -> Void = { _ in }
  /// Klik w sesję na liście „Choose another”: ta sesja staje się propozycją.
  var choose: (String) -> Void = { _ in }
  /// „Choose another” / „Keep this one”.
  var toggleChoices: () -> Void = {}
  var close: () -> Void = {}
  /// Settings › Multiplayer na tej prośbie (zadanie Codexa i pełny ekran zgody).
  var settings: (String) -> Void = { _ in }
}

extension RightSurfaceRequestActions {
  /// Spięcie z panelem karty: akcje ekranu zgody przez `requestRun` (tylko to, co stoi w jego linii klawiszy), wybór
  /// sesji przez `focus` (klik w wiersz „who answers”). Jedna droga dla okna i testów.
  static func over(_ panel: @escaping () -> MultiplayerPanel?, choose: @escaping (String) -> Void,
                   toggleChoices: @escaping () -> Void, close: @escaping () -> Void,
                   settings: @escaping (String) -> Void) -> RightSurfaceRequestActions {
    RightSurfaceRequestActions(
      run: { a in
        guard let p = panel() else { return }
        if p.requestRun(a) == .close { close() }
      },
      choose: choose, toggleChoices: toggleChoices, close: close, settings: settings)
  }
}

private enum RQ {
  static let pad: CGFloat = 12
  static let gap: CGFloat = 10
  static let radius: CGFloat = 10
  static let row: CGFloat = 26
  /// Wiersze pytania przed „Show more”.
  static let questionLines = 3
}

/// Karta prośby osoby do Twojego agenta (kadr „Nora asks you”): sowa, imię i czas, treść (zawijana, długa
/// z „Show more”), wiersz „Answer from <sesja>” z jednym zdaniem o niej, zakres zgody tej propozycji drobnym krojem
/// i przyciski: Allow i Choose another w pierwszym wierszu, Decline w drugim. Po decyzji jedno zdanie stanu. Paleta
/// wcięcia, bez niebieskiej obwódki. W aplikacji stoi wewnątrz powierzchni People (`embedded`: sama karta, bez
/// własnej powierzchni; nagłówek i „In flight” rysuje `RightSurfacePeopleView`).
struct RightSurfaceRequestCard: View {
  let card: RightRequestCard
  var choosing = false
  var width: CGFloat = SurfaceTokens.width
  var actions = RightSurfaceRequestActions()
  var measured: (CGFloat) -> Void = { _ in }
  /// Sama karta (wewnątrz powierzchni People), bez własnej czarnej powierzchni, cienia i pomiaru.
  var embedded = false
  @State private var more = false
  @State private var hover: String?

  var body: some View {
    if embedded {
      inner
    } else {
      VStack(alignment: .leading, spacing: RQ.gap) { inner }
        .padding(RQ.pad)
        .frame(width: width, alignment: .topLeading)
        .background(GeometryReader { g in Color.clear.preference(key: RequestHeightKey.self, value: g.size.height) })
        .onPreferenceChange(RequestHeightKey.self) { measured($0) }
        .background(SurfaceUI.shape().fill(SurfaceUI.fill)
          .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    }
  }

  private var inner: some View {
      VStack(alignment: .leading, spacing: 8) {
        header
        if !card.question.isEmpty { question }
        switch card.phase {
        case .loading:
          Text(verbatim: "Opening…").font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim)
        case .pending:
          pending
        case .reason:
          reason
        case .ownerReply:
          after
          ownerReplyField
        case .answering, .answered, .ended, .proposal, .ownerAsk, .held:
          after
        }
        if let s = card.sentence {
          Text(verbatim: s).font(WidgetUI.sans(12)).foregroundStyle(tone(card.sentenceTone))
            .fixedSize(horizontal: false, vertical: true)
        }
        buttons
      }
      .padding(RQ.pad)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: RQ.radius, style: .continuous).fill(WidgetUI.card))
      .overlay(RoundedRectangle(cornerRadius: RQ.radius, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
      .accessibilityElement(children: .contain)
      .accessibilityLabel("\(card.name) asks you")
  }

  // MARK: części

  private var header: some View {
    HStack(spacing: 8) {
      PersonHead(head: MPHead(metal: PeopleOwlMark.metal, outline: false))
        .frame(width: WidgetPersonAskLayout.width, height: WidgetPersonAskLayout.height)
      Text(verbatim: "\(card.name) asks you").font(WidgetUI.sans(14, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1)
      Spacer(minLength: 6)
      Text(verbatim: card.time).font(R2UI.counter()).foregroundStyle(WidgetUI.dim).fixedSize()
    }
    .frame(height: RQ.row)
  }

  private var question: some View {
    let long = !more && RightSurfacePeopleView.lines(card.question, width: width) > RQ.questionLines
    return VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: card.question).font(WidgetUI.sans(13, .medium)).foregroundStyle(WidgetUI.tx)
        .lineLimit(long ? RQ.questionLines : nil).truncationMode(.tail)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
      if long {
        Button("Show more") { more = true }
          .buttonStyle(.plain)
          .font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.tx2)
      }
    }
  }

  /// Propozycja, zakres i (po „Choose another”) lista sesji. Etap 2: gdy Twój agent może odpowiedzieć, karta mówi
  /// to jednym zdaniem, a sesje stoją dopiero pod „More”.
  @ViewBuilder private var pending: some View {
    if card.canAllowAgent && !choosing {
      agentOffer
    } else if let line = card.agentLine, !choosing {
      Text(verbatim: line).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).fixedSize(horizontal: false, vertical: true)
      if card.answerFrom != nil { proposalOrNothing }
    } else if let from = card.answerFrom {
      proposal(from)
    } else if card.noSession {
      Text(verbatim: "No Claude Code session on this Mac can answer.").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        .fixedSize(horizontal: false, vertical: true)
    } else if card.choices.isEmpty {
      Text(verbatim: "Checking who can answer…").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
    } else {
      Text(verbatim: "Choose the session that answers.").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
    }
    if choosing || (card.answerFrom == nil && !card.choices.isEmpty) { choices }
    if !card.scope.isEmpty {
      Text(verbatim: card.scope.joined(separator: " ")).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("What you allow: " + card.scope.joined(separator: " "))
    }
    HStack(spacing: 8) {
      if let e = card.expires {
        Text(verbatim: e.hasPrefix("expires ") ? "Expires in " + e.dropFirst("expires ".count) : e)
          .font(WidgetUI.sans(12)).monospacedDigit().foregroundStyle(tone(card.expiresTone)).fixedSize()
      }
      Spacer(minLength: 0)
      ForEach(Array(Self.items(card, choosing: choosing).filter { $0.look == .link }.enumerated()), id: \.offset) { _, i in
        button(i).fixedSize()
      }
    }
  }

  @ViewBuilder private var proposalOrNothing: some View {
    if let from = card.answerFrom { proposal(from) }
  }

  /// Etap 2: „Your agent answers” i projekty, które przeczyta (bez ramki w ramce: jeden gęsty wiersz).
  private var agentOffer: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: "Your agent answers").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
      if !card.agentProjects.isEmpty {
        Text(verbatim: "Reads \(card.agentProjects.joined(separator: ", ")) · only reads").font(WidgetUI.sans(12))
          .foregroundStyle(WidgetUI.tx2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
    .accessibilityElement(children: .combine)
  }

  /// Etap 2: pole odpowiedzi na pytanie agenta (pisanie idzie przez panel, jak powód odmowy).
  private var ownerReplyField: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      if card.reply.isEmpty {
        Rectangle().fill(WidgetUI.tx).frame(width: 1.5, height: 15)
        Text(verbatim: "Your reply").font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim).padding(.leading, 2)
      } else {
        (Text(verbatim: card.reply).foregroundColor(WidgetUI.tx) + Text(verbatim: "▏").foregroundColor(WidgetUI.tx))
          .font(WidgetUI.sans(13)).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
  }

  private func proposal(_ from: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Circle().fill(dot(card.choices.first { $0.selected }?.state ?? "unknown")).frame(width: 7, height: 7)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: "Answer from \(from)").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        if let d = card.doing {
          Text(verbatim: d).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 9)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
    .accessibilityElement(children: .combine)
  }

  /// Sesje z listy usługi: klik = propozycja (ta sama droga co klik w wiersz „who answers” w Ustawieniach).
  private var choices: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(card.choices, id: \.sid) { c in
        Button { actions.choose(c.sid) } label: {
          HStack(spacing: 8) {
            Circle().fill(dot(c.state)).frame(width: 7, height: 7)
            Text(verbatim: c.name).font(WidgetUI.sans(13, c.selected ? .semibold : .regular)).foregroundStyle(WidgetUI.tx)
              .lineLimit(1)
            if !c.project.isEmpty {
              Text(verbatim: c.project).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Text(verbatim: c.selected ? "selected" : c.state).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).fixedSize()
          }
          .padding(.horizontal, 6)
          .frame(height: RQ.row)
          .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(c.selected || hover == c.sid ? WidgetUI.rowHover : .clear))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in hover = h ? c.sid : (hover == c.sid ? nil : hover) }
        .accessibilityLabel("Answer from \(c.name)")
      }
      Button { actions.settings(card.id) } label: {
        Text(verbatim: "More choices in Settings").font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.tx2)
          .padding(.horizontal, 6).frame(height: RQ.row, alignment: .leading)
      }
      .buttonStyle(.plain)
      .help("A new Codex task and every other choice")
    }
  }

  private var reason: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: "Decline \(card.name)’s request?").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        if card.reason.isEmpty {
          Rectangle().fill(WidgetUI.tx).frame(width: 1.5, height: 15)
          Text(verbatim: "Reason for \(card.name) · optional").font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim)
            .padding(.leading, 2)
        } else {
          (Text(verbatim: card.reason).foregroundColor(WidgetUI.tx) + Text(verbatim: "▏").foregroundColor(WidgetUI.tx))
            .font(WidgetUI.sans(13)).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WidgetUI.option))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(WidgetUI.cardLine, lineWidth: 1))
      Text(verbatim: "\(card.name) sees this line.").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
    }
  }

  @ViewBuilder private var after: some View {
    if let s = card.status {
      HStack(spacing: 8) {
        if card.phase == .answering { Circle().fill(WidgetUI.cu).frame(width: 7, height: 7) }
        if card.phase == .answered { Text(verbatim: "✓").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.green) }
        Text(verbatim: s).font(WidgetUI.sans(13, .medium)).foregroundStyle(tone(card.statusTone))
          .fixedSize(horizontal: false, vertical: true)
      }
      if let n = card.statusNote {
        // Etap 2: propozycja agenta, jego pytanie i trzymana odpowiedź to treść do przeczytania, nie przypis.
        let content = [.proposal, .ownerAsk, .ownerReply, .held].contains(card.phase)
        Text(verbatim: n).font(WidgetUI.sans(content ? 13 : 12)).foregroundStyle(content ? WidgetUI.tx : WidgetUI.dim)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
  }

  // MARK: przyciski

  /// Przycisk karty: słowo, wygląd, czy działa i co robi (`click`, ta sama droga dla widoku i testów).
  struct Item: Equatable {
    enum Look: Equatable { case primary, secondary, quiet, link }
    enum Act: Equatable {
      case run(MPAction)
      case toggleChoices, close, settings
    }
    var title: String
    var look: Look
    var enabled = true
    var act: Act
    var help: String?

    /// Fokus klawiatury: zgoda, odmowa i ponowienie nigdy (decyzja `RightQuestion.takesKeyboardFocus`), więc ani
    /// Enter, ani spacja ich nie naciśnie.
    var takesKeyboardFocus: Bool {
      if case let .run(a) = act { return RightQuestion.takesKeyboardFocus(a) }
      return true
    }
  }

  /// Przyciski w kolejności rysunku; „Later” (odnośnik) stoi w wierszu odliczania przy prawej krawędzi.
  static func items(_ card: RightRequestCard, choosing: Bool) -> [Item] {
    var out: [Item] = []
    switch card.phase {
    case .loading:
      out = [Item(title: "Later", look: .secondary, act: .close)]
    case .pending where card.canAllowAgent && !choosing:
      // Etap 2: Allow (Twój agent odpowiada), Always allow (także następne prośby tej osoby), More (sesje), Decline.
      out.append(Item(title: "Allow", look: .primary, enabled: card.agentReady, act: .run(.allowSuperagent),
                      help: card.agentReady ? "Your agent reads and answers this one" : "Ready in a moment"))
      out.append(Item(title: "Always allow", look: .secondary, enabled: card.agentReady, act: .run(.alwaysAllowSuperagent),
                      help: "Your agent answers \(card.name) from now on, without asking you"))
      if !card.choices.isEmpty { out.append(Item(title: "More", look: .quiet, act: .toggleChoices, help: "Pick a session instead")) }
      out.append(Item(title: "Decline", look: .quiet, enabled: card.canDecline, act: .run(.armDecline)))
    case .pending:
      out.append(Item(title: "Allow", look: .primary, enabled: card.canAllow, act: .run(.allowAgent),
                      help: card.allowSoon ? "Ready in a moment" : (card.canAllow ? "Let this session answer" : "Choose a session first")))
      if !card.choices.isEmpty {
        out.append(Item(title: choosing ? "Keep this one" : "Choose another", look: .secondary, enabled: card.answerFrom != nil,
                        act: .toggleChoices))
      } else if card.noSession {
        out.append(Item(title: "Open in Settings", look: .secondary, act: .settings))
      }
      // Etap 2: agent nie ma projektów do czytania — droga do listy w Ustawieniach.
      if card.agentLine != nil && !choosing && !card.noSession {
        out.append(Item(title: "Choose projects…", look: .secondary, act: .settings))
      }
      out.append(Item(title: "Decline", look: .quiet, enabled: card.canDecline, act: .run(.armDecline)))
    case .reason:
      out = [Item(title: "Decline", look: .primary, act: .run(.sendDecline)), Item(title: "Back", look: .secondary, act: .run(.back))]
    case .answering:
      if card.canStart { out.append(Item(title: card.startTitle, look: .primary, act: .run(.startAgent))) }
      if card.canStop { out.append(Item(title: "Stop", look: .secondary, act: .run(.stopWork))) }
      out.append(Item(title: "Done", look: .quiet, act: .close))
    case .proposal:
      out.append(Item(title: "Start an agent", look: .primary, enabled: card.canStart, act: .run(.startAgent),
                      help: "A new Claude Code session in the project gets this request"))
      out.append(Item(title: "Decline", look: .quiet, act: .run(.stopWork)))
    case .ownerAsk:
      out.append(Item(title: "Reply", look: .primary, act: .run(.armOwnerReply)))
      out.append(Item(title: "Stop", look: .quiet, act: .run(.stopWork)))
    case .ownerReply:
      out = [Item(title: "Send", look: .primary, enabled: !card.reply.trimmingCharacters(in: .whitespaces).isEmpty, act: .run(.sendOwnerReply)),
             Item(title: "Back", look: .secondary, act: .run(.back))]
    case .held:
      out = [Item(title: "Send", look: .primary, act: .run(.sendHeldAnswer)), Item(title: "Later", look: .quiet, act: .close)]
    case .answered, .ended:
      out = [Item(title: "Done", look: .primary, act: .close)]
    }
    if card.canRetry { out.append(Item(title: "Try again", look: .secondary, act: .run(.retry))) }
    if card.phase == .pending {
      out.append(Item(title: "Later", look: .link, act: .close, help: "Close the card · the request keeps waiting"))
    }
    return out
  }

  /// Klik przycisku: nieczynny nic nie robi.
  static func click(_ i: Item, card: RightRequestCard, actions: RightSurfaceRequestActions) {
    guard i.enabled else { return }
    switch i.act {
    case let .run(a): actions.run(a)
    case .toggleChoices: actions.toggleChoices()
    case .close: actions.close()
    case .settings: actions.settings(card.id)
    }
  }

  /// Wiersze przycisków: przed decyzją „Decline” stoi w drugim wierszu, pod „Allow” i „Choose another”.
  static func rows(_ card: RightRequestCard, choosing: Bool) -> [[Item]] {
    let all = items(card, choosing: choosing).filter { $0.look != .link }
    guard card.phase == .pending else { return [all] }
    let second = all.filter { $0.act == .run(.armDecline) }
    let first = all.filter { $0.act != .run(.armDecline) }
    return second.isEmpty ? [first] : [first, second]
  }

  private var buttons: some View {
    // Odnośnik „Later” stoi w wierszu odliczania.
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(Self.rows(card, choosing: choosing).enumerated()), id: \.offset) { _, row in
        HStack(spacing: 8) {
          ForEach(Array(row.enumerated()), id: \.offset) { _, i in button(i).fixedSize() }
          Spacer(minLength: 0)
        }
      }
    }
  }

  @ViewBuilder private func button(_ i: Item) -> some View {
    let b = Button(i.title) { Self.click(i, card: card, actions: actions) }
    Group {
      switch i.look {
      case .primary: b.moButton(.primary, size: .small, arrow: false)
      case .secondary: b.moButton(.secondary, size: .small).fullOutline()
      case .quiet: b.moButton(.quiet, size: .small)
      case .link: b.moButton(.quiet, size: .small)
      }
    }
    .focusable(i.takesKeyboardFocus)
    .disabled(!i.enabled)
    .help(i.help ?? i.title)
  }

  private func dot(_ state: String) -> Color {
    switch state {
    case "idle": return WidgetUI.dim
    case "working": return WidgetUI.cu
    default: return WidgetUI.dim.opacity(0.5)
    }
  }

  private func tone(_ t: MPTone) -> Color {
    switch t {
    case .tx: return WidgetUI.tx
    case .tx2: return WidgetUI.tx2
    case .dim: return WidgetUI.dim
    case .amber: return WidgetUI.amber
    case .red: return WidgetUI.red
    case .copper: return WidgetUI.cu
    }
  }
}

private struct RequestHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
