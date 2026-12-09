// Wspólny wiersz okien klasycznych (Repair modularOS, a po przeniesieniu także inne okna): znak stanu po lewej,
// nazwa pogrubiona, opis zawsze widoczny (zawijany, nigdy ucięty), przyciski po prawej, a pod wierszem miejsce na
// szufladę (podgląd poleceń, przebieg, błąd). Krój systemowy, kolory z `WindowTokens.Classic`; bursztyn i czerwień
// wyłącznie dla zdań „czeka” i „błąd”. Bez paska akcentu i bez legendy klawiszy. Wiersz sam niczego nie robi: każda
// akcja to osobny przycisk podany z zewnątrz.
import MOCore
import SwiftUI

/// Kolory i kroje okien klasycznych (te same tokeny co Ustawienia i Get started).
enum ClassicUI {
  typealias T = WindowTokens.Classic
  static let fill = T.fill.color
  static let side = T.side.color
  static let sideOn = T.sideOn.color
  static let line = T.line.color
  static let text = T.text.color
  static let sideText = T.sideText.color
  static let muted = T.muted.color
  static let ring = T.ring.color
  static let doneMark = T.doneMark.color
  static let doneTick = T.doneTick.color
  static let progress = T.progress.color
  static let track = T.track.color
  static let control = T.control.color
  static let controlLine = T.controlLine.color
  static let amber = WidgetTokens.amber.color
  static let red = WidgetTokens.red.color

  static func body(_ w: Font.Weight = .regular) -> Font { WidgetUI.sans(T.bodySize, w) }
  static func help() -> Font { .system(size: T.helpSize) }
  static func title() -> Font { WidgetUI.sans(T.titleSize, .bold) }
  /// Pismo maszynowe: wyłącznie w pudełku polecenia (`ClassicCommandBox`).
  static func command() -> Font { .system(size: 11.5, design: .monospaced) }
}

/// Zdanie w wierszu: ton zwykły (przygaszony), mocny, bursztynowy (czeka, uwaga) albo czerwony (błąd).
struct ClassicLine: Equatable {
  enum Tone: Equatable { case muted, text, amber, red }
  var text: String
  var tone: Tone = .muted

  init(_ text: String, _ tone: Tone = .muted) {
    self.text = text
    self.tone = tone
  }

  var color: Color {
    switch tone {
    case .muted: return ClassicUI.muted
    case .text: return ClassicUI.text
    case .amber: return ClassicUI.amber
    case .red: return ClassicUI.red
    }
  }
}

/// Znak stanu wiersza.
enum ClassicMark: Equatable {
  /// Kremowe kółko z ciemnym ptaszkiem.
  case done
  /// Puste kółko.
  case todo
  /// Łuk w kremie.
  case working
  /// Przerywane kółko (czeka na inny krok).
  case waits
  /// Kreska w kółku (wyłączone, niepotrzebne).
  case off
  /// Bursztynowy „!” (do zrobienia przez człowieka, brak zgody).
  case attention
  /// Czerwony „×”.
  case error
}

struct ClassicMarkView: View {
  let mark: ClassicMark

  var body: some View {
    ZStack {
      switch mark {
      case .done:
        Circle().fill(ClassicUI.doneMark)
        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ClassicUI.doneTick)
      case .todo:
        Circle().strokeBorder(ClassicUI.ring, lineWidth: 1.5)
      case .working:
        Circle().strokeBorder(ClassicUI.ring, lineWidth: 1.5)
        Circle().trim(from: 0, to: 0.6).stroke(ClassicUI.progress, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
          .rotationEffect(.degrees(-90)).padding(0.75)
      case .waits:
        Circle().strokeBorder(ClassicUI.ring, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2.5]))
      case .off:
        Circle().strokeBorder(ClassicUI.ring, lineWidth: 1.5)
        Rectangle().fill(ClassicUI.muted).frame(width: 8, height: 1.5)
      case .attention:
        Circle().strokeBorder(ClassicUI.amber, lineWidth: 1.5)
        Text(verbatim: "!").font(.system(size: 11, weight: .bold)).foregroundStyle(ClassicUI.amber)
      case .error:
        Circle().strokeBorder(ClassicUI.red, lineWidth: 1.5)
        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(ClassicUI.red)
      }
    }
    .frame(width: 20, height: 20)
    .accessibilityHidden(true)
  }
}

/// Zdania wiersza albo strony, jedno pod drugim, zawijane i zaznaczalne.
struct ClassicLines: View {
  let lines: [ClassicLine]
  var font: Font = ClassicUI.help()

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
        Text(verbatim: l.text).font(font).foregroundStyle(l.color)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Wiersz okna klasycznego: znak (opcjonalny), nazwa, opis, przyciski po prawej, szuflada pod spodem.
struct ClassicRow<Trailing: View, Below: View>: View {
  var mark: ClassicMark?
  let title: String
  var lines: [ClassicLine] = []
  /// Wiersz czeka albo jest wyłączony: nazwa przygaszona (opis i powód zostają czytelne).
  var dimmed = false
  /// Etykieta stanu dla czytnika ekranu (na ekranie mówi to znak).
  var stateLabel: String?
  @ViewBuilder var trailing: () -> Trailing
  @ViewBuilder var below: () -> Below

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: WindowTokens.Classic.rowGap) {
        if let mark { ClassicMarkView(mark: mark) }
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: title).font(ClassicUI.body(.semibold))
            .foregroundStyle(dimmed ? ClassicUI.muted : ClassicUI.text)
            .fixedSize(horizontal: false, vertical: true)
          ClassicLines(lines: lines)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(([title] + (stateLabel.map { [$0] } ?? []) + lines.map(\.text)).joined(separator: ", "))
        trailing()
      }
      below()
    }
    .padding(.vertical, WindowTokens.Classic.rowPad)
    .accessibilityElement(children: .contain)
  }
}

extension ClassicRow where Below == EmptyView {
  init(mark: ClassicMark? = nil, title: String, lines: [ClassicLine] = [], dimmed: Bool = false, stateLabel: String? = nil,
       @ViewBuilder trailing: @escaping () -> Trailing) {
    self.init(mark: mark, title: title, lines: lines, dimmed: dimmed, stateLabel: stateLabel, trailing: trailing,
              below: { EmptyView() })
  }
}

/// Linia między wierszami.
struct ClassicDivider: View {
  var body: some View { Rectangle().fill(ClassicUI.line).frame(height: 1) }
}

/// Pasek postępu bez wartości (przesuwający się odcinek) albo z wartością.
struct ClassicProgressBar: View {
  var fraction: Double?

  var body: some View {
    Group {
      if let fraction {
        GeometryReader { g in
          ZStack(alignment: .leading) {
            Capsule().fill(ClassicUI.track)
            Capsule().fill(ClassicUI.progress).frame(width: g.size.width * CGFloat(min(max(fraction, 0), 1)))
          }
        }
      } else {
        TimelineView(.animation) { t in
          GeometryReader { g in
            let phase = CGFloat(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4)
            let w = g.size.width * 0.3
            ZStack(alignment: .leading) {
              Capsule().fill(ClassicUI.track)
              Capsule().fill(ClassicUI.progress).frame(width: w).offset(x: (g.size.width + w) * phase - w)
            }
            .clipShape(Capsule())
          }
        }
      }
    }
    .frame(height: 5)
    .accessibilityHidden(true)
  }
}
