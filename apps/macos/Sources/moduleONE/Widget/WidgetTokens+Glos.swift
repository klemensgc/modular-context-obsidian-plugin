// Tokeny komponentów głosu widgetu (WP-DESKTOP DT-8…DT-11): te same wartości co `dock-page.ts` (`--cu`, `--bg`,
// `--stage`, `--line`, `--tx`, `--tx2`, `--dim`, `--amber`, `--green`, `--red`) i skorupa `#000` z makiet `Notch-*`
// (strona „Desktop — notch”). Jeden pomarańcz, zero błękitów, nic poniżej 13 px.
// Plik nazwany `WidgetTokens+…`, bo strażnik DT-6 (`grep '#[0-9a-f]{6}' Sources/moduleONE/Widget/ | grep -v
// WidgetTokens`) dopuszcza kolory wyłącznie w plikach tokenów; integrator może scalić `GlosTokens` z `WidgetTokens` (DT-6).
import SwiftUI

enum GlosTokens {
  /// Skorupa widgetu: czysta czerń, zlewa się z fizycznym wcięciem.
  static let shell = rgb(0x000000)
  /// `--stage` #1b1a18: tło dymka.
  static let stage = rgb(0x1B1A18)
  /// `--bg` #141312: tło okna (przyciski z tekstem rysuje `MOButtonStyle`).
  static let bg = rgb(0x141312)
  /// `--line` #2a2825: tor pierścienia, słupek ciszy.
  static let line = rgb(0x2A2825)
  /// `--tx` #f2ece5.
  static let tx = rgb(0xF2ECE5)
  /// `--tx2` #b9b1a8.
  static let tx2 = rgb(0xB9B1A8)
  /// `--dim` #948e86.
  static let dim = rgb(0x948E86)
  /// `--cu` #eb670f: jedyny akcent.
  static let cu = rgb(0xEB670F)
  /// `--amber` #f3bb52: czeka.
  static let amber = rgb(0xF3BB52)
  /// `--green` #78c985: gotowe.
  static let green = rgb(0x78C985)
  /// `--red` #f26b5e: błąd.
  static let red = rgb(0xF26B5E)
  /// Kwadrat „stop” na pomarańczowym przycisku (makieta: #24211d).
  static let stopGlyph = rgb(0x24211D)
  /// Obrys dymka i przycisku mikrofonu (biel 14–16%).
  static let ring = Color.white.opacity(0.14)
  static let hairline = Color.white.opacity(0.12)

  /// Inter Tight (zainstalowany w systemie; bez niego SwiftUI bierze krój systemowy). Najmniej 13 pt.
  static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .custom("Inter Tight", size: max(13, size)).weight(weight)
  }

  /// JetBrains Mono z cyframi tabelarycznymi (czas, odliczanie). Najmniej 13 pt.
  static func mono(_ size: CGFloat = 13, _ weight: Font.Weight = .regular) -> Font {
    .custom("JetBrains Mono", size: max(13, size)).weight(weight).monospacedDigit()
  }

  private static func rgb(_ v: UInt32) -> Color {
    Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
          blue: Double(v & 0xFF) / 255, opacity: 1)
  }
}
