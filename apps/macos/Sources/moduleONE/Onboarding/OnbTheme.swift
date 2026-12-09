// Wygląd okien onboardingu i Ustawień (DT-17…DT-19) 1:1 z artboardów Onb: tokeny
// kolorów z `.w{--bg…}` (ciepła czerń, jeden pomarańcz `#eb670f`, zieleń `#78c985` = gotowe, bursztyn `#f3bb52` =
// czeka, czerwień `#f26b5e` = błąd, zero błękitów i lewych pasków), Inter Tight / JetBrains Mono (gdy są w systemie;
// bundel ich nie niesie — biała lista `make-app.sh` — więc zapas: krój systemowy), nic poniżej 13 pt. Ikony to te same
// ścieżki SVG co na artboardach (siatka 24, kreska 1,7). Zostały tokeny i klocki, których używają jeszcze inne okna
// (Health Check, część Ustawień i galerii) oraz scena przewodnika: kolory, krój, ikony, kreska i przełącznik. Okno
// przewodnika rysuje się już tokenami powierzchni (`SurfaceTokens`, `WindowTokens`).
// Tylko SwiftUI i AppKit, bez typów aplikacji — pliki widoków kompiluje też narzędzie zrzutów.
import AppKit
import MOCore
import SwiftUI

enum OnbColor {
  static func hex(_ v: UInt32, _ a: Double = 1) -> Color {
    Color(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255,
          blue: Double(v & 0xff) / 255, opacity: a)
  }

  static let bg = hex(0x141312)
  static let stage = hex(0x1b1a18)
  static let line = hex(0x2a2825)
  static let card = hex(0x201e1b)
  static let side = hex(0x171614)
  static let tx = hex(0xf2ece5)
  static let tx2 = hex(0xb9b1a8)
  static let dim = hex(0x948e86)
  static let faint = hex(0x46423d)
  static let cu = hex(0xeb670f)
  static let green = hex(0x78c985)
  static let amber = hex(0xf3bb52)
  static let red = hex(0xf26b5e)
  static let secBorder = hex(0x3a3632)

  static func tone(_ t: OnbTone) -> Color {
    switch t {
    case .neutral: return dim
    case .ok: return green
    case .waiting: return amber
    case .bad: return red
    }
  }
}

enum OnbFont {
  static let hasInterTight = NSFontManager.shared.availableFontFamilies.contains("Inter Tight")
  static let hasJetBrains = NSFontManager.shared.availableFontFamilies.contains("JetBrains Mono")

  static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    hasInterTight ? Font.custom("Inter Tight", size: size).weight(weight) : .system(size: size, weight: weight)
  }

  static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    hasJetBrains ? Font.custom("JetBrains Mono", size: size).weight(weight)
      : .system(size: size, weight: weight, design: .monospaced)
  }
}

/// Ilustracje bez zasobów w bundlu: twarz Glauki ustawia integrator (ten sam obraz co medalion widgetu, DT-13).
enum OnbArt {
  static var glaukaFace: NSImage?
}

// MARK: - ikony (ścieżki z artboardów, viewBox 24)

struct OnbGlyph: View {
  let icon: OnbIcon
  var size: CGFloat = 20
  var color: Color = OnbColor.tx2

  var body: some View {
    Group {
      if icon == .touch {
        Image(systemName: "hand.point.up.left").font(.system(size: size * 0.8, weight: .light))
      } else {
        OnbGlyphShape(icon: icon).stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
      }
    }
    .foregroundStyle(color)
    .frame(width: size, height: size)
  }
}

struct OnbGlyphShape: Shape {
  let icon: OnbIcon

  func path(in r: CGRect) -> Path {
    let k = min(r.width, r.height) / 24
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * k, y: r.minY + y * k) }
    func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rad: CGFloat) -> Path {
      Path(roundedRect: CGRect(x: r.minX + x * k, y: r.minY + y * k, width: w * k, height: h * k), cornerRadius: rad * k)
    }
    func line(_ pts: [(CGFloat, CGFloat)]) -> Path {
      var q = Path()
      q.addLines(pts.map { p($0.0, $0.1) })
      return q
    }
    var path = Path()
    switch icon {
    case .mic:
      path.addPath(rr(9, 3, 6, 11, 3))
      path.addArc(center: p(12, 11), radius: 6.5 * k, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
      path.addPath(line([(12, 17.5), (12, 21)]))
    case .speech:
      path.addPath(rr(3, 4.5, 18, 12, 3))
      path.addPath(line([(8, 16.5), (8, 20), (12, 16.5)]))
      path.addPath(line([(7.5, 10.5), (16.5, 10.5)]))
    case .accessibility:
      path.addEllipse(in: CGRect(x: r.minX + (12 - 1.8) * k, y: r.minY + (4.6 - 1.8) * k, width: 3.6 * k, height: 3.6 * k))
      path.addPath(line([(5, 8.5), (12, 10), (19, 8.5)]))
      path.addPath(line([(12, 10), (12, 15)]))
      path.addPath(line([(8.5, 21), (12, 15), (15.5, 21)]))
    case .keyboard:
      path.addPath(rr(3, 6, 18, 12, 2.5))
      for x: CGFloat in [7, 10.5, 14, 17] { path.addPath(line([(x, 10), (x + 0.01, 10)])) }
      path.addPath(line([(8, 14), (16, 14)]))
    case .terminal:
      path.addPath(rr(3, 4.5, 18, 15, 2.5))
      path.addPath(line([(7, 9.5), (10, 12), (7, 14.5)]))
      path.addPath(line([(12.5, 15), (17, 15)]))
    case .sessions:
      path.addPath(rr(4, 9, 16, 11, 2.5))
      path.addPath(line([(7, 6), (17, 6)]))
      path.addPath(line([(9.5, 3.5), (14.5, 3.5)]))
    case .module:
      path.addPath(rr(4, 4, 16, 16, 3))
      path.addEllipse(in: CGRect(x: r.minX + (12 - 3.2) * k, y: r.minY + (12 - 3.2) * k, width: 6.4 * k, height: 6.4 * k))
    case .driver:
      path.addPath(rr(3, 5, 18, 12, 2.5))
      path.addPath(line([(8, 20), (16, 20)]))
      path.addPath(line([(12, 17), (12, 20)]))
      path.addPath(line([(9.5, 10.5), (12, 13), (14.5, 10.5)]))
      path.addPath(line([(12, 7.5), (12, 13)]))
    case .check:
      path.addPath(line([(5, 12.5), (9.5, 17), (19, 7.5)]))
    case .warn:
      path.addPath(line([(12, 7), (12, 13)]))
      path.addPath(line([(12, 16.8), (12.01, 16.8)]))
    case .touch:
      break
    }
    return path
  }
}

/// Strzałka wstecz (`M15 5l-7 7 7 7`).
struct OnbChevron: Shape {
  func path(in r: CGRect) -> Path {
    let k = min(r.width, r.height) / 24
    var p = Path()
    p.addLines([CGPoint(x: r.minX + 15 * k, y: r.minY + 5 * k), CGPoint(x: r.minX + 8 * k, y: r.minY + 12 * k),
                CGPoint(x: r.minX + 15 * k, y: r.minY + 19 * k)])
    return p
  }
}

struct OnbLine: View {
  var body: some View { Rectangle().fill(OnbColor.line).frame(height: 1) }
}

// MARK: - przełączniki (własne kształty: jeden pomarańcz, bez systemowego akcentu)

/// Przełącznik 36×20: włączony = `--cu`, wyłączony = `--faint`, gałka `--tx`.
struct OnbToggle: View {
  let on: Bool
  var enabled = true
  let set: (Bool) -> Void

  var body: some View {
    Button { if enabled { set(!on) } } label: {
      ZStack(alignment: on ? .trailing : .leading) {
        Capsule().fill(on ? OnbColor.cu : OnbColor.faint)
        Circle().fill(OnbColor.tx).frame(width: 16, height: 16).padding(2)
      }
      .frame(width: 36, height: 20)
      .animation(.easeOut(duration: 0.12), value: on)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(on ? "on" : "off")
  }
}

