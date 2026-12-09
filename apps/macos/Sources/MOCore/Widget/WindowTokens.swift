// Okna aplikacji (Set Up, Gallery, Secrets, aktualizacja, „report a problem”) w języku powierzchni spod wcięcia: jedna
// kolumna 520 pt, czerń bez obrysu, promień 14, JetBrains Mono 12/17, linia klawiszy 11/16, wiersz 22, fokus
// wypełnieniem z promieniem 5, bez trzech przycisków okna. Wartości wspólne z powierzchnią są odwołaniami do
// `SurfaceTokens` (jedno źródło, zero drugich zapisów); własne okna są tylko: szerokość kolumny, margines na cień, pułap
// wysokości i nagłówek z `esc` w lewym górnym rogu. Ustawienia i „Get started” są klasycznymi oknami macOS (`Classic`):
// pasek tytułu zlany z treścią, pasek boczny bez ikon, krój systemowy, paleta wcięcia. Bez SwiftUI/AppKit: aplikacja rysuje to w `Widget/Surface/WindowUI.swift`
// i `Settings/SettingsView.swift`.
import CoreGraphics
import Foundation

public enum WindowTokens {
  // MARK: kolumna (wspólne z powierzchnią)

  public static let radius = SurfaceTokens.radius
  public static let fill = SurfaceTokens.fill
  /// Wnętrze: wiersz nagłówka stoi 8 pt od górnej krawędzi, boki 14, dół 10.
  public static let insetTop = SurfaceTokens.titleTop
  public static let insetSide = SurfaceTokens.padSide
  public static let insetBottom = SurfaceTokens.padBottom
  /// Cień: 10 pt w dół, rozmycie 28 pt (promień SwiftUI to połowa), czerń 22%.
  public static let shadowY = SurfaceTokens.shadowY
  public static let shadowBlur = SurfaceTokens.shadowBlur
  public static let shadowAlpha = SurfaceTokens.shadowAlpha

  // MARK: krój i wiersze (wspólne z powierzchnią)

  /// Treść: JetBrains Mono 12/17; linia klawiszy 11/16.
  public static let bodySize = SurfaceTokens.bodySize
  public static let bodyLeading = SurfaceTokens.bodyLeading
  public static let keySize = SurfaceTokens.keySize
  public static let keyLeading = SurfaceTokens.keyLeading
  /// Wiersz nagłówka i listy: 22 pt.
  public static let rowHeight = SurfaceTokens.rowHeight
  /// Linia klawiszy: 16 pt wysokości, 9 pt nad nią.
  public static let keyLineHeight = SurfaceTokens.keyLineHeight
  public static let keyLineTop = SurfaceTokens.keyLineTop

  // MARK: fokus (wspólne z powierzchnią)

  /// Wiersz z fokusem: jedyne wypełnienie w środku, promień 5, wystaje 6 pt poza kolumnę treści.
  public static let focusFill = SurfaceTokens.highlight
  public static let focusRadius = SurfaceTokens.highlightRadius
  public static let focusOutset = SurfaceTokens.highlightOutset

  // MARK: własne okna

  /// Jedna kolumna 520 pt (szersza niż powierzchnia pod wcięciem, 360); brak bocznej listy i drugiej kolumny.
  public static let column: CGFloat = 520
  /// Okno bez paska ma wokół kolumny margines na cień (cień nie jest ucięty krawędzią okna).
  public static let frameMargin = SurfaceTokens.shadowBlur
  public static var frameWidth: CGFloat { column + 2 * frameMargin }
  /// Wysokość z treści ekranu, najwyżej 520 pt; dłuższa treść przewija się w środku.
  public static let maxHeight: CGFloat = 520

  /// Klasyczne okno Ustawień: standardowy pasek tytułu, pasek boczny, krój systemowy, przełączniki i przyciski.
  public enum Classic {
    /// Obszar treści okna (bez paska tytułu).
    public static let size = CGSize(width: 760, height: 520)
    public static let sidebarWidth: CGFloat = 190
    /// Wnętrze strony: 18 pt od góry, 20 po bokach.
    public static let pageTop: CGFloat = 18
    public static let pageSide: CGFloat = 20
    /// Kolumna treści strony (okno minus pasek boczny, jego linia i boki strony).
    public static var pageColumn: CGFloat { size.width - sidebarWidth - 1 - 2 * pageSide }
    /// Krój: treść 13, opis wiersza 12, nagłówek strony 18 (700), znaczek „beta” 9,5.
    public static let bodySize: CGFloat = 13
    public static let helpSize: CGFloat = 12
    public static let titleSize: CGFloat = 18
    public static let badgeSize: CGFloat = 9.5
    /// Wiersz: 8 pt nad i pod treścią, linia 1 pt między wierszami, 12 pt między tekstem a kontrolką.
    public static let rowPad: CGFloat = 8
    public static let rowGap: CGFloat = 12
    /// Pozycja paska bocznego: sama nazwa (bez ikony), wnętrze 6 / 10, promień 7.
    public static let sideRadius: CGFloat = 7
    /// Sowa przy wierszu Glauki.
    public static let owl: CGFloat = 30

    // Paleta wcięcia, bez chłodnych szarości: każda wartość jest odwołaniem do `WidgetTokens` albo `ButtonTokens`.
    // Pomarańcz (`WidgetTokens.cu`) zostaje w oknach jedynym kolorem i znaczy tylko „tu teraz”.

    /// Tło okna i paska bocznego: czerń skorupy wcięcia.
    public static let fill = WidgetTokens.shell
    public static let side = WidgetTokens.shell
    /// Wybrana pozycja paska bocznego: ciemne tło podświetlonego wiersza wcięcia.
    public static let sideOn = WidgetTokens.rowHighlight
    /// Linie ledwo widoczne, jak linia karty.
    public static let line = WidgetTokens.cardLine
    public static let rowLine = WidgetTokens.cardLine
    public static let text = WidgetTokens.tx
    public static let sideText = WidgetTokens.tx2
    public static let muted = WidgetTokens.dim
    /// Przełącznik 34 × 20: włączony = kremowy tor z ciemną gałką, wyłączony = ciemny tor z szarą gałką; gałka 16 pt.
    public static let on = ButtonTokens.fill
    public static let off = WidgetTokens.restTrack
    public static let knobOn = ButtonTokens.label
    public static let knobOff = WidgetTokens.dim
    public static let switchSize = CGSize(width: 34, height: 20)
    public static let knobSize: CGFloat = 16
    /// Znaczek „beta”: szary tekst z obrysem linii karty.
    public static let badge = WidgetTokens.tx2
    public static let badgeLine = WidgetTokens.cardLine
    /// Lista wyboru i pole tekstu: tło karty, obrys linii karty, tekst drugiej linii.
    public static let control = WidgetTokens.card
    public static let controlLine = WidgetTokens.restTrack
    /// Okno „Get started”: znak zrobionej pozycji (krem z ciemnym ptaszkiem), pusty pierścień, tor paska postępu,
    /// obwódka następnego kroku (pomarańcz „tu teraz”).
    public static let doneMark = ButtonTokens.fill
    public static let doneTick = ButtonTokens.label
    public static let ring = WidgetTokens.restTrack
    public static let track = WidgetTokens.cardLine
    public static let progress = ButtonTokens.fill
    public static let next = WidgetTokens.cu
    public static let border = ButtonTokens.border
  }
}

/// Nagłówek okna: `esc` w lewym górnym rogu, na krawędzi kolumny (14 pt od krawędzi czerni), za nim droga ekranu
/// (`settings › Multiplayer`), po prawej wartość albo stan. `esc` jest klikalne i robi to samo co klawisz: na pierwszym
/// ekranie okna zamyka je, głębiej wraca poziom wyżej. W linii klawiszy na dole `esc` już nie stoi.
public struct WindowHeader: Equatable, Sendable {
  public enum Esc: String, Equatable, Sendable {
    case close, back
  }

  /// Droga ekranu od nazwy okna (`["settings", "Multiplayer"]`).
  public var path: [String]
  /// Wartość albo stan po prawej (zwykłym kolorem wartości); pusta = nic.
  public var value: String

  public init(path: [String], value: String = "") {
    self.path = path
    self.value = value
  }

  /// Na pierwszym ekranie (sama nazwa okna) `esc` zamyka okno, głębiej wraca.
  public var esc: Esc { path.count > 1 ? .back : .close }
  /// Droga do wypisania; znak `›` między nazwami ma barwę przygaszoną.
  public static let separator = " › "
  public var title: String { path.joined(separator: Self.separator) }

  /// Napis pozycji: sam klawisz krojem linii klawiszy; słowo (`close` / `back`) jest etykietą dostępności i podpowiedzią.
  public static let escKey = "esc"
  public var escWord: String { esc.rawValue }

  // MARK: układ

  /// `esc` stoi na krawędzi kolumny (lewy górny róg treści), w wierszu nagłówka 22 pt.
  public static var escX: CGFloat { WindowTokens.insetSide }
  public static var escY: CGFloat { WindowTokens.insetTop }
  /// Szerokość `esc` (trzy znaki kroju 11 pt) i odstęp do drogi: ten sam co między pozycjami linii klawiszy.
  public static var escWidth: CGFloat { CGFloat(escKey.count) * SurfaceTokens.keyCharWidth }
  public static var escGap: CGFloat { SurfaceTokens.keySpacing }
  /// Początek drogi od krawędzi kolumny.
  public static var titleLeading: CGFloat { escWidth + escGap }
  /// Pole trafienia `esc`: cała wysokość wiersza, szerokość napisu z odstępem.
  public static var escHit: CGSize { CGSize(width: escWidth + escGap, height: WindowTokens.rowHeight) }
}
