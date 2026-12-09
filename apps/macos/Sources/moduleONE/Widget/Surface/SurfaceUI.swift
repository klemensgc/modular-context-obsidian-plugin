// Wspólne części powierzchni pod wcięciem (lewa, skorupa, prawa): kroje, tło, wiersz tytułu, wiersz z wartością po
// prawej, wiersz ze znakiem, kropka stanu i linia klawiszy z częścią lewą i prawą. Wartości z `SurfaceTokens` (MOCore).
// Bez obrysów i ramek w środku: jedyne wypełnienia wewnątrz to podświetlony wiersz.
import AppKit
import MOCore
import SwiftUI

/// Kroje i kolory powierzchni.
enum SurfaceUI {
  static let text = SurfaceTokens.text.color
  static let value = SurfaceTokens.value.color
  static let muted = SurfaceTokens.muted.color
  static let working = SurfaceTokens.working.color
  static let waiting = SurfaceTokens.waiting.color
  static let failed = SurfaceTokens.failed.color
  static let confirmation = SurfaceTokens.confirmation.color
  static let ring = SurfaceTokens.ring.color
  static let highlight = SurfaceTokens.highlight.color
  static let fill = SurfaceTokens.fill.color

  /// Treść: JetBrains Mono 12 pt.
  static func body(_ weight: Font.Weight = .regular) -> Font { WidgetUI.mono(SurfaceTokens.bodySize, weight) }
  /// Linia klawiszy: JetBrains Mono 11 pt.
  static func key(_ weight: Font.Weight = .regular) -> Font { WidgetUI.termMono(weight) }
  /// Dodatkowy odstęp między wierszami, żeby 12 pt dało interlinię 17 pt.
  static var bodyLineSpacing: CGFloat { SurfaceTokens.bodyLeading - SurfaceTokens.bodySize * 1.2 }
  /// Odstęp, który dopełnia naturalną wysokość wiersza kroju treści do interlinii 17 pt (z metryk kroju, który
  /// naprawdę rysuje: JetBrains Mono albo SF Mono). Używa go `surfaceLeading()`.
  static let leadingGap: CGFloat = {
    let f = NSFont(name: "JetBrains Mono", size: SurfaceTokens.bodySize)
      ?? .monospacedSystemFont(ofSize: SurfaceTokens.bodySize, weight: .regular)
    // Wysokość wiersza tak, jak liczy ją układ tekstu (SwiftUI i AppKit zaokrąglają ją tak samo: 16 pt przy 12 pt).
    return max(0, SurfaceTokens.bodyLeading - NSLayoutManager().defaultLineHeight(for: f))
  }()

  /// Krój treści tak, jak rysuje go `body()`: JetBrains Mono 12 pt albo SF Mono, gdy JetBrains Mono nie ma.
  static let bodyFont: NSFont = (WidgetUI.hasJetBrains ? NSFont(name: "JetBrains Mono", size: SurfaceTokens.bodySize) : nil)
    ?? .monospacedSystemFont(ofSize: SurfaceTokens.bodySize, weight: .regular)
  /// Szerokość kolumny kroju treści (wiersze polecenia zgody liczy MOCore w tych kolumnach).
  static let cellWidth: CGFloat = textWidth("0")
  /// Szerokość tekstu w jednym wierszu narysowanego krojem treści (z krojami zastępczymi dla znaków spoza kroju).
  static func textWidth(_ s: String) -> CGFloat {
    ceil(NSAttributedString(string: s, attributes: [.font: bodyFont]).size().width * 100) / 100
  }

  static func shape() -> RoundedRectangle { RoundedRectangle(cornerRadius: SurfaceTokens.radius, style: .continuous) }

  /// Wnętrze powierzchni 11 / 14 / 10 / 14 pt.
  static let insets = EdgeInsets(top: SurfaceTokens.padTop, leading: SurfaceTokens.padSide,
                                 bottom: SurfaceTokens.padBottom, trailing: SurfaceTokens.padSide)

  static func dot(_ s: WidgetTabState) -> Color { SurfaceTokens.dot(s).color }

  /// Legenda klawiszy poza oknami, które podają ją wprost; aplikacja może tu podpiąć ustawienie „Show keyboard hints”.
  /// Bez podpięcia: legenda jak dotąd.
  nonisolated(unsafe) static var keyHints: () -> Bool = { true }
}

extension View {
  /// Tekst treści o równej interlinii 17 pt: każdy wiersz, także pierwszy i ostatni bloku, zajmuje dokładnie
  /// `bodyLeading`, więc bloki postawione jeden pod drugim nie zmieniają odstępu między wierszami.
  func surfaceLeading() -> some View {
    lineSpacing(SurfaceUI.leadingGap).padding(.vertical, SurfaceUI.leadingGap / 2)
  }

  /// Czarna powierzchnia: wnętrze, szerokość, promień 14, bez obrysu.
  func surfaceChrome(width: CGFloat) -> some View {
    padding(SurfaceUI.insets)
      .frame(width: width, alignment: .leading)
      .background(SurfaceUI.shape().fill(SurfaceUI.fill))
  }
}

/// Kropka stanu 6 pt.
struct SurfaceDot: View {
  var color: Color
  var body: some View { Circle().fill(color).frame(width: SurfaceTokens.dot, height: SurfaceTokens.dot) }
}

/// Wiersz tytułu albo adresata: 22 pt; po lewej treść (nazwy 600 `text`), po prawej wartość (`value`).
struct SurfaceTitleRow<Leading: View, Trailing: View>: View {
  var spacing: CGFloat = SurfaceTokens.nameGap
  @ViewBuilder var leading: Leading
  @ViewBuilder var trailing: Trailing

  var body: some View {
    HStack(spacing: spacing) {
      leading
      Spacer(minLength: SurfaceTokens.dotToName)
      trailing
    }
    .frame(height: SurfaceTokens.rowHeight)
  }
}

/// Nazwa w wierszu tytułu: 12 pt 600 `text`, jedna linia.
struct SurfaceName: View {
  let text: String
  var body: some View {
    Text(verbatim: text).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text).lineLimit(1)
  }
}

/// Strzałka wyboru przy nazwie.
struct SurfaceChevron: View {
  var color = SurfaceUI.value
  var body: some View {
    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(color)
  }
}

/// Wiersz z wartością po prawej: etykieta po lewej, wartość (`value`) dosunięta do prawej, 22 pt.
struct SurfaceValueRow: View {
  let label: String
  let value: String
  var labelColor: Color = SurfaceUI.text
  var valueColor: Color = SurfaceUI.value

  var body: some View {
    SurfaceTitleRow {
      Text(verbatim: label).font(SurfaceUI.body()).foregroundStyle(labelColor).lineLimit(1)
    } trailing: {
      Text(verbatim: value).font(SurfaceUI.body()).foregroundStyle(valueColor).lineLimit(1).fixedSize()
    }
  }
}

/// Wiersz treści ze znakiem w kolumnie 14 pt.
struct SurfaceSignRow: View {
  let sign: String
  let text: String
  var tone: Color = SurfaceUI.text
  var signTone: Color = SurfaceUI.muted
  var signWeight: Font.Weight = .regular

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: sign).font(SurfaceUI.body(signWeight)).foregroundStyle(signTone)
        .frame(width: SurfaceTokens.signColumn, alignment: .leading)
      Text(verbatim: text).font(SurfaceUI.body()).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// Linia klawiszy: lewa część i pozycje poboczne dosunięte do prawej krawędzi. Każda pozycja jest przyciskiem.
/// Co się mieści, rozstrzyga `SurfaceYield.keyLine` (jedna reguła); `ViewThatFits` tylko zabezpiecza przed krojem
/// zastępczym szerszym niż rachunek. Bez fokusu cała w `muted`. Bez legendy klawiszy (`surfaceKeyHints == false`) linia
/// pokazuje same słowa jako przyciski i pomija pozycje czysto nawigacyjne: akcje dalej są w zasięgu kursora.
struct SurfaceKeyLine: View {
  private let source: GlaukaKeyLine
  var showsRight = true
  var focused = true
  /// Linia już przycięta przez `SurfaceYield.keyLine` (powierzchnie Multiplayera: szkic do innego Maca, lista
  /// i podgląd po prawej): przed częścią poboczną jeden odstęp, tak jak w rachunku. Bez tego dawny układ.
  var singleGap = false
  let run: (GlaukaSurface.Key) -> Void

  init(line: GlaukaKeyLine, showsRight: Bool = true, focused: Bool = true, singleGap: Bool = false,
       run: @escaping (GlaukaSurface.Key) -> Void) {
    source = line
    self.showsRight = showsRight
    self.focused = focused
    self.singleGap = singleGap
    self.run = run
  }
  /// Fokus ma druga powierzchnia (prawa lista): ta linia jest wtedy przygaszona, a jej pozycje dalej są przyciskami.
  @Environment(\.surfaceFocusElsewhere) private var elsewhere
  @Environment(\.surfaceKeyHints) private var hints
  private var lit: Bool { focused && !elsewhere }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      row(right: showsRight)
      row(right: false)
    }
    .frame(height: SurfaceTokens.keyLineHeight)
  }

  /// Linia do narysowania: z legendą cała, bez legendy same pozycje ze słowem i bez nawigacji.
  private var line: GlaukaKeyLine {
    hints ? source : GlaukaKeyLine(SurfaceKeyLine.wordsOnly(source.left), SurfaceKeyLine.wordsOnly(source.right))
  }

  /// Pozycje bez legendy: tylko te ze słowem, bez ruchu fokusu (↑↓, ←→, Tab) i bez powtórzeń słowa. Pozycja zachowuje
  /// klawisz (trasa kliknięcia rozpoznaje po nim akcję); nie rysuje go tylko `button`.
  static func wordsOnly(_ keys: [GlaukaSurface.Key]) -> [GlaukaSurface.Key] {
    var seen = Set<String>()
    return keys.filter { k in
      guard !k.word.isEmpty, !navigation.contains(k.key) else { return false }
      return seen.insert(k.word).inserted
    }
  }

  /// Klawisze czystej nawigacji (fokus wiersza, sekcji, opcji).
  static let navigation: Set<String> = ["↑↓", "←→", "↑", "↓", "←", "→", "tab", "⇥", "⇧⇥"]

  @ViewBuilder private func row(right: Bool) -> some View {
    if singleGap {
      // Jeden odstęp `keySpacing` przed częścią poboczną, jak w rachunku `SurfaceYield.keyLine`: pozycja poboczna,
      // która mieści się w rachunku, jest wyrysowana.
      HStack(spacing: 0) {
        HStack(spacing: SurfaceTokens.keySpacing) {
          ForEach(Array(line.left.enumerated()), id: \.offset) { _, k in button(k).fixedSize() }
        }
        Spacer(minLength: right && !line.right.isEmpty ? SurfaceTokens.keySpacing : 0)
        if right {
          HStack(spacing: SurfaceTokens.keySpacing) {
            ForEach(Array(line.right.enumerated()), id: \.offset) { _, k in button(k).fixedSize() }
          }
        }
      }
      .lineLimit(1)
    } else {
      HStack(spacing: SurfaceTokens.keySpacing) {
        ForEach(Array(line.left.enumerated()), id: \.offset) { _, k in button(k).fixedSize() }
        Spacer(minLength: 0)
        if right {
          ForEach(Array(line.right.enumerated()), id: \.offset) { _, k in button(k).fixedSize() }
        }
      }
      .lineLimit(1)
    }
  }

  private func button(_ k: GlaukaSurface.Key) -> some View {
    Button { run(k) } label: {
      HStack(spacing: !hints || k.key.isEmpty || k.word.isEmpty ? 0 : SurfaceTokens.keyWordGap) {
        if hints, !k.key.isEmpty {
          Text(verbatim: k.key).font(SurfaceUI.key(.medium)).foregroundStyle(lit ? SurfaceUI.text : SurfaceUI.muted)
        }
        if !k.word.isEmpty {
          Text(verbatim: k.word).font(SurfaceUI.key()).foregroundStyle(wordColor(k))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(k.word.isEmpty ? k.key : k.word)
  }

  /// Zdanie stanu ma własną barwę (błąd, czekanie); zwykłe słowo `value`, bez fokusu `muted`.
  private func wordColor(_ k: GlaukaSurface.Key) -> Color {
    guard lit else { return SurfaceUI.muted }
    switch k.tone {
    case .failed?: return SurfaceUI.failed
    case .waiting?: return SurfaceUI.waiting
    case .muted?: return SurfaceUI.muted
    case nil: return SurfaceUI.value
    }
  }
}

/// Fokus klawiatury ma inna powierzchnia pod wcięciem (fokus jednej powierzchni naraz). Domyślnie nie.
private struct SurfaceFocusElsewhereKey: EnvironmentKey { static let defaultValue = false }

/// Legenda klawiszy w liniach klawiszy („Show keyboard hints”). Domyślnie z `SurfaceUI.keyHints`; okno, które zna
/// ustawienie, podaje je wprost.
private struct SurfaceKeyHintsKey: EnvironmentKey { static var defaultValue: Bool { SurfaceUI.keyHints() } }

extension EnvironmentValues {
  var surfaceKeyHints: Bool {
    get { self[SurfaceKeyHintsKey.self] }
    set { self[SurfaceKeyHintsKey.self] = newValue }
  }

  var surfaceFocusElsewhere: Bool {
    get { self[SurfaceFocusElsewhereKey.self] }
    set { self[SurfaceFocusElsewhereKey.self] = newValue }
  }
}

/// Treść powierzchni, która przewija się w środku: wysokość z treści, najwyżej `cap`; pasek przewijania tylko przy
/// nadmiarze. Przy nowej treści przewija na dół (ostatnia odpowiedź i szkic są widoczne).
struct SurfaceScroll<Content: View>: View {
  let cap: CGFloat
  @ViewBuilder var content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical, showsIndicators: height > cap) {
        VStack(alignment: .leading, spacing: 0) {
          content
          Color.clear.frame(height: 0).id(SurfaceScrollEnd.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { g in Color.clear.preference(key: SurfaceScrollHeight.self, value: g.size.height) })
      }
      .frame(height: min(max(height, 1), cap))
      .onPreferenceChange(SurfaceScrollHeight.self) { h in
        height = h
        if h > cap { proxy.scrollTo(SurfaceScrollEnd.id, anchor: .bottom) }
      }
    }
  }
}

private enum SurfaceScrollEnd { static let id = "surface-scroll-end" }

private struct SurfaceScrollHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
