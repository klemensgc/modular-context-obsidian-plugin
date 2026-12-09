// Tokeny wspólnego przycisku okien Maca: bez pełnych pomarańczowych przycisków.
// Kierunek „kość słoniowa”: przycisk główny to pigułka w kremie `--tx` #f2ece5 z ciemnym tekstem, dopasowana do
// treści (nie na całą szerokość), ze strzałką „→” w rozmiarze głównym; drugorzędny = pigułka z obrysem; cichy = sam
// tekst (Back / Not now / Cancel). Pomarańcz `--cu` zostaje akcentem stanu i pierścieniem fokusu klawiatury.
// Rysuje to `MOButtonStyle` (`Sources/moduleONE/UI/`), jedyny styl przycisku z tekstem w onboardingu, Ustawieniach
// i dymku Glauki. Bez SwiftUI (MOCore): kontrast i wymiary pilnuje `ButtonTokensTests`.
import Foundation

public enum ButtonTokens {
  /// Wypełnienie przycisku głównego (`--tx`).
  public static let fill = WidgetTokens.tx
  /// Najechanie: o ton jaśniej.
  public static let fillHover = WidgetRGB(0xFDF9F4)
  /// Wciśnięcie: o ton ciemniej.
  public static let fillPressed = WidgetRGB(0xD9D1C7)
  /// Tekst i strzałka na kremie (`--stage`).
  public static let label = WidgetTokens.stage
  /// Obrys przycisku drugorzędnego (spoczynek / najechanie); tekst `--tx`.
  public static let border = WidgetRGB(0x3A3632)
  public static let borderHover = WidgetRGB(0x4D4842)
  /// Cichy tekst (`--tx2`, najechanie `--tx`) i jego akcentowa odmiana („Answer”, „Undo”, „Change ↗”).
  public static let quiet = WidgetTokens.tx2
  public static let quietHover = WidgetTokens.tx
  public static let quietAccent = WidgetTokens.cu
  /// Pierścień fokusu klawiatury: 2 pt, odstęp 3 pt od przycisku.
  public static let focus = WidgetTokens.cu
  public static let focusWidth = 2.0
  public static let focusGap = 3.0

  /// Wysokość: główny 40 pt, mały (wiersz, karta) 30 pt; cichy tekst ma 6 pt pola nad i pod.
  public static let heightRegular = 40.0
  public static let heightSmall = 30.0
  public static let quietPadding = 6.0
  /// Najmniejszy cel kliknięcia (Apple HIG macOS: 28×28 pt).
  public static let minTarget = 28.0
  /// Wygaszony: krycie całego przycisku.
  public static let disabledOpacity = 0.35
  /// Tła, na których stoją przyciski: okno (`--bg`), dymek Glauki (`--stage`), skorupa widgetu (`#000`).
  public static let surfaces: [WidgetRGB] = [WidgetTokens.bg, WidgetTokens.stage, WidgetTokens.shell]
}

public extension WidgetRGB {
  /// Względna luminancja sRGB (WCAG 2.x).
  var luminance: Double {
    func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let u = unit
    return 0.2126 * lin(u.r) + 0.7152 * lin(u.g) + 0.0722 * lin(u.b)
  }

  /// Współczynnik kontrastu WCAG (1…21).
  func contrast(with other: WidgetRGB) -> Double {
    let a = luminance, b = other.luminance
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }
}
