// Tokeny widgetu po stronie SwiftUI (WP-DESKTOP DT-6): kolory z `WidgetTokens` (MOCore, pilnowane testem względem
// `dock-page.ts`) i kroje z makiet: Inter Tight (tekst) i JetBrains Mono (czas, etykiety, „3/5”), nic poniżej 13 pt.
// Kroje nie są w paczce aplikacji (lista dozwolonych zasobów `make-app.sh`, DT-15): gdy w systemie ich nie ma,
// widget bierze krój systemowy (SF Pro / SF Mono) w tych samych rozmiarach i grubościach.
import AppKit
import MOCore
import SwiftUI

extension WidgetRGB {
  var color: Color {
    let u = unit
    return Color(.sRGB, red: u.r, green: u.g, blue: u.b, opacity: 1)
  }
}

extension WidgetHue {
  var color: Color { rgb.color }
}

extension WidgetRGB {
  /// Kolor warstw Core Animation (ANIM: animacje skrzydeł liczy serwer okien).
  func cg(_ alpha: Double = 1) -> CGColor {
    let u = unit
    return CGColor(srgbRed: u.r, green: u.g, blue: u.b, alpha: alpha)
  }
}

/// Kolory i kroje widgetu.
enum WidgetUI {
  static let shell = WidgetTokens.shell.color
  static let stage = WidgetTokens.stage.color
  static let bg = WidgetTokens.bg.color
  static let line = WidgetTokens.line.color
  static let tx = WidgetTokens.tx.color
  static let tx2 = WidgetTokens.tx2.color
  static let dim = WidgetTokens.dim.color
  static let cu = WidgetTokens.cu.color
  static let restTrack = WidgetTokens.restTrack.color
  static let spark = WidgetTokens.spark.color
  static let sleepLidLight = WidgetTokens.sleepLidLight.color
  static let sleepLidDark = WidgetTokens.sleepLidDark.color
  static let sleepLash = WidgetTokens.sleepLash.color
  static let hairline = Color.white.opacity(WidgetTokens.hairlineAlpha)
  static let medallionRing = Color.white.opacity(WidgetTokens.medallionRingAlpha)
  static let micRing = Color.white.opacity(WidgetTokens.micRingAlpha)
  static let micFill = Color.white.opacity(WidgetTokens.micFillAlpha)
  static let micHalo = WidgetTokens.cu.color.opacity(WidgetTokens.micHaloAlpha)
  // R2: karta i lista.
  static let card = WidgetTokens.card.color
  static let cardLine = WidgetTokens.cardLine.color
  static let option = WidgetTokens.option.color
  static let optionHover = WidgetTokens.optionHover.color
  static let badge = WidgetTokens.badge.color
  static let badgeText = WidgetTokens.badgeText.color
  static let chosen = WidgetTokens.chosen.color
  static let command = WidgetTokens.command.color
  static let rowHover = WidgetTokens.rowHover.color
  static let green = WidgetTokens.green.color
  static let amber = WidgetTokens.amber.color
  static let red = WidgetTokens.red.color

  /// Najmniejszy rozmiar tekstu na biurku (MINIMAL-A, zasada 5: „żaden tekst poniżej 12 pt”; róg, plakietka, pole
  /// polecenia i pigułki mają 12, reszta 13).
  static let minSize: CGFloat = 12

  private static let families = Set(NSFontManager.shared.availableFontFamilies)
  static let hasInterTight = families.contains("Inter Tight")
  static let hasJetBrains = families.contains("JetBrains Mono")

  /// Inter Tight albo krój systemowy.
  static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    let s = max(minSize, size)
    return hasInterTight ? .custom("Inter Tight", size: s).weight(weight) : .system(size: s, weight: weight)
  }

  /// JetBrains Mono (cyfry tabelaryczne) albo SF Mono.
  static func mono(_ size: CGFloat = 13, _ weight: Font.Weight = .regular) -> Font {
    let s = max(minSize, size)
    let f: Font = hasJetBrains ? .custom("JetBrains Mono", size: s).weight(weight)
      : .system(size: s, weight: weight, design: .monospaced)
    return f.monospacedDigit()
  }

  /// Runda 3 / forma wspólna: JetBrains Mono 11 pt — wyłącznie linia klawiszy w powierzchni rozmowy (jedyny wyjątek
  /// od `minSize` poza pasem).
  static func termMono(_ weight: Font.Weight = .regular) -> Font {
    let f: Font = hasJetBrains ? .custom("JetBrains Mono", size: 11).weight(weight)
      : .system(size: 11, weight: weight, design: .monospaced)
    return f.monospacedDigit()
  }

  /// Liczba w pasie spoczynku: mono 11 pt półgruba, cyfry tabelaryczne — jedyny wyjątek od 13 pt
  /// (pas ma zostać minimalny; makieta `.lab{font:600 11px mono}`).
  static func bandMono() -> Font {
    let s = WingLayout.labelSize
    let f: Font = hasJetBrains ? .custom("JetBrains Mono", size: s).weight(.semibold)
      : .system(size: s, weight: .semibold, design: .monospaced)
    return f.monospacedDigit()
  }

  /// Rozstrzelenie etykiet mono (`letter-spacing:.06em`).
  static func monoTracking(_ size: CGFloat = 13) -> CGFloat { size * 0.06 }
}
