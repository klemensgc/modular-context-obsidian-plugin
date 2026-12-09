// Przycisk Glauki na dole rozwiniętego widgetu (WIDGET-R4): okrągły przycisk na dole rozwiniętego widgetu
// do rozmowy głosowej z Glauką, jak na ekranie moduleONE.
// Okrągły przycisk 28 pt w kolorze skorupy ze znakiem mikrofonu (styl okrągłego przycisku głosu z ekranu modułu:
// obwódka, górne światło, pulsujący pierścień przy nagraniu — bez pełnego pomarańczu). Klik = zaczynasz mówić do
// Glauki (ta sama rozmowa co „Talk to Glauka”, tryb głosu), drugi klik = koniec.
//
// Dwa warianty, wybór w JEDNYM miejscu (`selected`):
//   · `bump` (wybrany) — garb na środku dolnej krawędzi skorupy: połowa w skorupie, połowa pod nią; nie dokłada rzędu
//     do wysokości listy (okno panelu rośnie w dół o połowę przycisku, jak przy etykiecie pod pasem);
//   · `row` — przycisk w dolnym rzędzie po lewej, naprzeciw „+N”; rząd musi mieć 28 pt, więc lista rośnie (+12 pt
//     z „+N”, +28 bez niego).
// Pole kliknięcia garbu: koło BEZ części, która leży nad dolnym marginesem treści — górna połowa garbu nachodzi na dół
// ostatniej linii, a klik w linię ma zostać kliknięciem w linię. Czysta logika (testy bez AppKit).
import CoreGraphics
import Foundation

public enum WidgetGlaukaButtonVariant: String, Equatable, Sendable, CaseIterable { case bump, row }

public enum WidgetGlaukaButton {
  public static let diameter: CGFloat = 28
  public static var radius: CGFloat { diameter / 2 }
  /// Wybrany wariant (uzasadnienie: dziennik WIDGET-R4).
  public static let selected: WidgetGlaukaButtonVariant = .bump
  /// Pierścień nagrania (pulsuje) — odstęp od przycisku.
  public static let ringGap: CGFloat = 3
  public static let help = "Talk to Glauka (click, talk, click again)"
  public static let helpStop = "Stop and send to Glauka"

  /// Przycisk jest na ekranie: skorupa rozwinięta z treścią kierunku A (najechanie, „More”, rozłożona linia), Glauka
  /// włączona (jak pozycja „Talk to Glauka” w menu) — albo Glauka właśnie słucha (wtedy także przy linii „Listening…”).
  /// Sama linia samoczynna (4 s) przycisku nie ma.
  public static func shows(expanded: Bool, glaukaOn: Bool, body: WidgetLinesBody?, listening: Bool) -> Bool {
    guard expanded, glaukaOn, let b = body else { return false }
    if listening { return true }
    switch b.mode {
    case .lines, .more, .open: return true
    case .auto: return false
    }
  }

  /// Ile przycisk wystaje pod dolną krawędź skorupy (okno panelu rośnie o tyle w dół).
  public static func below(_ v: WidgetGlaukaButtonVariant = selected) -> CGFloat {
    v == .bump ? radius + 1 : 0
  }

  /// Ile wariant dokłada do wysokości treści (`row`: rząd 28 pt zamiast rzędu „+N” 16 pt albo zamiast niczego).
  public static func extraBody(_ v: WidgetGlaukaButtonVariant = selected, more: Bool) -> CGFloat {
    switch v {
    case .bump: return 0
    case .row: return more ? diameter - WidgetLineLayout.moreMark : diameter
    }
  }

  /// Środek przycisku w układzie skorupy (x od lewej krawędzi skorupy, y w dół od jej górnej krawędzi).
  public static func center(shellWidth w: CGFloat, shellHeight h: CGFloat,
                            variant v: WidgetGlaukaButtonVariant = selected) -> CGPoint {
    switch v {
    case .bump: return CGPoint(x: (w / 2).rounded(), y: h)
    case .row: return CGPoint(x: WidgetLineLayout.lineLead - 4 + radius, y: h - WidgetLineLayout.padBottom + 2 - radius)
    }
  }

  /// Ramka przycisku (układ skorupy).
  public static func frame(shellWidth w: CGFloat, shellHeight h: CGFloat,
                           variant v: WidgetGlaukaButtonVariant = selected) -> CGRect {
    let c = center(shellWidth: w, shellHeight: h, variant: v)
    return CGRect(x: c.x - radius, y: c.y - radius, width: diameter, height: diameter)
  }

  /// Czy punkt (układ skorupy) trafia w przycisk. Garb: koło bez części nad dolnym marginesem treści — linia nad nim
  /// zostaje klikalna w całości.
  public static func hit(_ p: CGPoint, shellWidth w: CGFloat, shellHeight h: CGFloat,
                         variant v: WidgetGlaukaButtonVariant = selected) -> Bool {
    let c = center(shellWidth: w, shellHeight: h, variant: v)
    let dx = p.x - c.x, dy = p.y - c.y
    guard dx * dx + dy * dy <= radius * radius else { return false }
    if v == .bump { return p.y >= h - WidgetLineLayout.padBottom }
    return true
  }
}
