// Agent Gallery, pakiet 1A (projekt §1.2): odpowiedź Glauki ma być czytelna. Jedno źródło kolorów, pism i progów
// kontrastu dla dymka odpowiedzi i zdania Glauki w karcie; progi liczone funkcją WCAG w testach, nie wpisane.
import Foundation

public struct GlaukaRGB: Equatable, Sendable {
  public let r: Double, g: Double, b: Double
  public init(hex: UInt32) {
    r = Double((hex >> 16) & 0xFF) / 255
    g = Double((hex >> 8) & 0xFF) / 255
    b = Double(hex & 0xFF) / 255
  }
  public init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

  /// Ten kolor z kryciem `a` na tle `bg`.
  public func over(_ bg: GlaukaRGB, alpha a: Double) -> GlaukaRGB {
    GlaukaRGB(r: r * a + bg.r * (1 - a), g: g * a + bg.g * (1 - a), b: b * a + bg.b * (1 - a))
  }

  /// Luminancja względna WCAG 2.x.
  public var luminance: Double {
    func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
  }
}

public enum GlaukaReplyStyle {
  public static let tx = GlaukaRGB(hex: 0xF2ECE5)
  public static let tx2 = GlaukaRGB(hex: 0xB9B1A8)
  public static let dim = GlaukaRGB(hex: 0x948E86)
  /// Tło dymka: token `stage`, pełne (było `card` z kryciem 0,94).
  public static let bubble = GlaukaRGB(hex: 0x1B1A18)
  /// Tło karty pod wcięciem i okna, na którym dymek bywa położony.
  public static let window = GlaukaRGB(hex: 0x0C0C0C)
  public static let promptBg = GlaukaRGB(hex: 0x080808)
  /// Kolor ze zrzutu referencyjnego, którego nie wolno dać żadnemu tekstowi (2,53:1 na #0C0C0C).
  public static let forbidden = GlaukaRGB(hex: 0x3C5475)

  public static let bodySize: Double = 15, bodyLine: Double = 22
  public static let pointSize: Double = 13, pointLine: Double = 19
  public static let metaSize: Double = 12, metaLine: Double = 16
  public static let cardSentenceSize: Double = 14
  public static let strokeAlpha: Double = 0.16
  public static let shadowAlpha: Double = 0.55, shadowRadius: Double = 28, shadowY: Double = 12
  /// Podświetlenie zmian w prompcie i zdania Glauki po uwadze.
  public static let highlightAlpha: Double = 0.28
  public static let highlightMs: Double = 6_000
  public static let highlightFadeMs: Double = 800

  public static func contrast(_ a: GlaukaRGB, _ b: GlaukaRGB) -> Double {
    let (l1, l2) = (max(a.luminance, b.luminance), min(a.luminance, b.luminance))
    return (l1 + 0.05) / (l2 + 0.05)
  }

  public struct Pair: Sendable {
    public let role: String, fg: GlaukaRGB, bg: GlaukaRGB, minimum: Double
  }

  /// Tabela z projektu §1.2.
  public static let pairs: [Pair] = [
    Pair(role: "reply body", fg: tx, bg: bubble, minimum: 7),
    Pair(role: "points, questions, echo", fg: tx2, bg: bubble, minimum: 7),
    Pair(role: "status, time, hints", fg: dim, bg: bubble, minimum: 4.5),
    Pair(role: "Glauka sentence in card", fg: tx, bg: window, minimum: 7),
    Pair(role: "changed prompt text", fg: tx, bg: GlaukaRGB(hex: 0xFFFFFF).over(promptBg, alpha: highlightAlpha), minimum: 7),
  ]

  /// Krawędź dymku wobec okna pod spodem (obrys bieli 16 % na tle dymku).
  public static var edgeContrast: Double {
    contrast(GlaukaRGB(hex: 0xFFFFFF).over(bubble, alpha: strokeAlpha), window)
  }
}
