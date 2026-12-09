// Podgląd pracy agenta na innym Twoim Macu na prawej powierzchni pod wcięciem. Model, wiersze, hamulec i linia
// klawiszy: `OwnLive` (MOCore); tu tylko rysunek. Czarna powierzchnia bez obrysu, bez ramek w środku i bez wypełnień;
// krój JetBrains Mono 12/17, linia klawiszy 11/16, wartości z `SurfaceTokens`. Szkicu tu nie ma: nowy prompt
// (Send another, Send again) otwiera szkic (po lewej przy postaci Glauki, bez niej po prawej). Bez legendy klawiszy
// („Show keyboard hints” wyłączone, domyślnie) w miejscu linii klawiszy stoi pełne zdanie stanu i rząd przycisków
// (`OwnLiveScreen.buttons`: Stop, Copy answer, Send another…), które idą tą samą trasą co klawisze.
import MOCore
import SwiftUI

struct RightSurfaceLiveActions {
  /// Klik w ikonę hamulca (`⌘.` idzie tą samą trasą z okna).
  var stop: () -> Void = {}
  /// Klik w pozycję linii klawiszy.
  var run: (GlaukaSurface.Key) -> Void = { _ in }
  /// Najechanie na wiersz cięty w środku: rozwija go (nil = koniec najechania).
  var hover: (Int?) -> Void = { _ in }
  /// Przycisk ze słowem (Stop, Copy answer, Send another…): ta sama trasa co klawisz (`OwnLiveDriver.press`).
  var press: (OwnLiveKey) -> Void = { _ in }
}

struct RightSurfaceLiveView: View {
  let screen: OwnLiveScreen
  var width: CGFloat = SurfaceTokens.width
  var focused = false
  var actions = RightSurfaceLiveActions()
  @Environment(\.surfaceKeyHints) private var hints

  private var scrolls: Bool { hints ? screen.scrolls : screen.plainScrolls }
  private var height: CGFloat { hints ? screen.height : screen.plainHeight }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      title
      Color.clear.frame(height: SurfaceTokens.titleGap)
      if let p = screen.prompt {
        row(p)
        Color.clear.frame(height: SurfaceTokens.partGap)
      }
      rows
      if hints {
        SurfaceKeyLine(line: screen.keys, focused: focused, singleGap: true, run: actions.run).padding(.top, SurfaceTokens.keyLineTop)
      } else {
        plainBottom
      }
    }
    .padding(EdgeInsets(top: SurfaceTokens.titleTop, leading: SurfaceTokens.padSide, bottom: SurfaceTokens.padBottom,
                        trailing: SurfaceTokens.padSide))
    .frame(width: width, height: height, alignment: .topLeading)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill)
      .shadow(color: .black.opacity(SurfaceTokens.shadowAlpha), radius: SurfaceTokens.shadowBlur / 2, y: SurfaceTokens.shadowY))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(screen.accessibility)
  }

  // MARK: wiersz tytułu

  /// Nazwy (600), tuż za nimi słowo stanu, przy prawej krawędzi sama ikona stopu (podpis w podpowiedzi).
  private var title: some View {
    let t = screen.title
    return HStack(spacing: 0) {
      Text(verbatim: t.mac).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
      Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
      Text(verbatim: t.agent).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
      Text(verbatim: " " + t.word).font(SurfaceUI.body()).foregroundStyle(color(t.wordTone)).monospacedDigit()
      if let r = t.rest { Text(verbatim: r).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).monospacedDigit() }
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
          // Pole trafienia 22 × 22 pt wokół ikony 8 pt jako rama samego przycisku: klik liczy się w ramie przycisku,
          // więc kształt trafienia większy niż rama nie wystarcza.
          .frame(width: SurfaceTokens.stopHit, height: SurfaceTokens.stopHit)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // W układzie wiersza ikona zajmuje swoje 8 pt (rachunek nazw w `OwnLive`) i stoi przy prawej krawędzi wnętrza;
      // pole trafienia wychodzi po równo na boki.
      .padding(.horizontal, -(SurfaceTokens.stopHit - SurfaceTokens.stopIcon) / 2)
      .disabled(!on)
      .help(label)
      .accessibilityLabel(label)
    }
  }

  // MARK: wiersze

  @ViewBuilder private var rows: some View {
    let list = VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(screen.rows.enumerated()), id: \.offset) { _, r in row(r) }
    }
    .opacity(screen.stale ? SurfaceTokens.staleAlpha : 1)
    if scrolls {
      // Odpowiedź dłuższa niż powierzchnia: przewija się w środku, od góry.
      ScrollView(.vertical, showsIndicators: true) { list.frame(maxWidth: .infinity, alignment: .leading) }
        .frame(height: bodyRoom)
    } else if screen.fade {
      list.mask(VStack(spacing: 0) {
        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: SurfaceTokens.fadeHeight)
        Color.black
      })
    } else {
      list
    }
  }

  /// Miejsce na wiersze przy przewijanej odpowiedzi: wysokość powierzchni bez tytułu, promptu i linii klawiszy (albo
  /// zdania stanu i rzędu przycisków).
  private var bodyRoom: CGFloat {
    var h = height - SurfaceTokens.titleTop - SurfaceTokens.rowHeight - SurfaceTokens.titleGap - SurfaceTokens.padBottom
    if hints {
      h -= SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight
    } else {
      h -= SurfaceTokens.keyLineTop + OwnLive.buttonRow
      if !screen.plainStatus.isEmpty {
        h -= SurfaceTokens.keyLineTop + CGFloat(screen.plainStatus.count) * SurfaceTokens.bodyLeading
      }
    }
    if let p = screen.prompt { h -= CGFloat(p.lines.count) * SurfaceTokens.bodyLeading + SurfaceTokens.partGap }
    return max(SurfaceTokens.bodyLeading, h)
  }

  // MARK: zdanie stanu i przyciski

  /// Bez legendy klawiszy: pełne zdanie stanu (gdy jest) i rząd przycisków ze słowami.
  @ViewBuilder private var plainBottom: some View {
    if !screen.plainStatus.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(screen.plainStatus.enumerated()), id: \.offset) { _, line in
          Text(verbatim: line).font(SurfaceUI.body()).foregroundStyle(color(screen.plainTone)).lineLimit(1)
            .frame(height: SurfaceTokens.bodyLeading, alignment: .leading)
        }
      }
      .padding(.top, SurfaceTokens.keyLineTop)
    }
    HStack(spacing: SurfaceTokens.buttonGap) {
      ForEach(Array(screen.buttons.enumerated()), id: \.offset) { _, b in button(b) }
      Spacer(minLength: 0)
    }
    .frame(height: OwnLive.buttonRow)
    .padding(.top, SurfaceTokens.keyLineTop)
  }

  @ViewBuilder private func button(_ b: OwnLiveButton) -> some View {
    let tap = { actions.press(b.key) }
    switch b.role {
    case .primary:
      Button(b.title, action: tap).moButton(.primary, size: .small, arrow: false).disabled(!b.enabled).focusable(false)
    case .secondary:
      Button(b.title, action: tap).moButton(.secondary, size: .small).fullOutline().disabled(!b.enabled).focusable(false)
    case .quiet:
      Button(b.title, action: tap).moButton(.quiet, size: .small).disabled(!b.enabled).focusable(false)
    }
  }

  private func row(_ r: OwnLiveRow) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(r.lines.enumerated()), id: \.offset) { i, line in
        HStack(spacing: 0) {
          if r.kind == .say || r.kind == .step { Color.clear.frame(width: SurfaceTokens.signColumn) }
          if r.kind != .say {
            Group {
              // Krok w toku: kropka 6 pt jak kropka stanu (znak tekstowy przychodziłby z kroju zastępczego).
              if i == 0, r.sign == "●" { SurfaceDot(color: color(r.signTone)) } else {
                Text(verbatim: i == 0 ? (r.sign ?? "") : "").font(SurfaceUI.body(r.signBold ? .bold : .regular))
                  .foregroundStyle(color(r.signTone))
              }
            }
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
          }
          Text(verbatim: line).font(SurfaceUI.body()).foregroundStyle(color(r.tone)).lineLimit(1)
        }
        .frame(height: SurfaceTokens.bodyLeading, alignment: .leading)
      }
    }
    .contentShape(Rectangle())
    .onHover { h in if r.full != nil || r.kind == .step { actions.hover(h ? r.id : nil) } }
    .help(r.full ?? "")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(((r.sign.map { $0 + " " }) ?? "") + (r.full ?? r.lines.joined(separator: " ")))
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
