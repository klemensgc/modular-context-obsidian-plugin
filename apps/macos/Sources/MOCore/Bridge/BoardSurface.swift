// Dwie powierzchnie tablicy po stronie hosta (K0-29, K0-29a, K0-08, D3 v2 §3.3, §3.5; WP2-08): wartość
// `__mo.surface`, skrypt `window.__mo = {surface, lang, build}` wstrzykiwany `.atDocumentStart` w oba widoki
// (obiekt przez `JSONSerialization`, nigdy sklejanie tekstu; pola D1 §7.7 — `voice`, `voiceInfo`, `shot`, `shotInfo`,
// `pick` — dokłada WP2-24 przez `extra`), `build` = `CFBundleVersion` w postaci `X.Y.Z.N` oraz geometria okna tablicy
// na Macu: `pageZoom = contentWidth / 720` (K0-29), treść kwadratowa, najmniej 480 × 480 pt, domyślnie 720 × 720 pt.
// Test akceptacyjny powierzchni (D3 §3.3, „okno 480 i 960 pt pokazuje całą tablicę bez ucięcia”) w logice: przy
// każdej dozwolonej szerokości strona widzi dokładnie 720 × 720 px CSS. Bez AppKit i WebKit.
import CoreGraphics
import Foundation

/// Powierzchnia tablicy (= `__mo.surface`, K0-29).
public enum BoardSurface: String, Sendable, CaseIterable {
  /// Panel na ekranie modułu (Compat) albo okno offscreen 720 × 720 (DirectUSB).
  case module
  /// Okno tablicy na Macu.
  case window
}

// MARK: - `window.__mo`

/// Dane `window.__mo` (K0-29: `surface`, `lang`, `build`).
public struct MoHostInfo: Equatable, Sendable {
  public let surface: BoardSurface
  /// `pl` | `en` (K0-13); inna wartość → `pl`.
  public let lang: String
  /// `X.Y.Z.N` (`BundleVersion.moBuild`).
  public let build: String

  public init(surface: BoardSurface, lang: String, build: String) {
    self.surface = surface
    self.lang = lang == "en" ? "en" : "pl"
    self.build = build
  }

  /// Pola K0-29 (te klucze wygrywają z `extra`).
  public var fields: [String: Any] { ["surface": surface.rawValue, "lang": lang, "build": build] }

  /// `window.__mo = {…};` — literał obiektu JSON (klucze posortowane), bezpieczny w źródle skryptu: `/` jako `\/`
  /// (nie zamknie `</script>`), U+2028 i U+2029 jako ucieczki. `extra` = pola spoza K0-29 (D1 §7.7, WP2-24); gdy nie
  /// są poprawnym JSON, skrypt ma same pola K0-29.
  public func script(extra: [String: Any] = [:]) -> String {
    var all = extra
    for (k, v) in fields { all[k] = v }
    let json = MoHostInfo.jsonLiteral(all) ?? MoHostInfo.jsonLiteral(fields) ?? "{}"
    return "window.__mo = \(json);"
  }

  /// Obiekt → literał JSON do wstawienia w źródło JS (także dla odpowiedzi hosta → strona w WP2-23/24).
  public static func jsonLiteral(_ object: [String: Any]) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
          let s = String(data: data, encoding: .utf8) else { return nil }
    return s.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
  }
}

/// `__mo.build` z `CFBundleVersion` (K0-08, K0-29a).
public enum BundleVersion {
  /// Wersja nieznana: binarka z `.build/` bez `Info.plist` albo stary `Info.plist` (`CFBundleVersion` = „1”).
  public static let unknown = "0.0.0.0"

  /// `X.Y.Z.N` bez zmian (człony dziesiętne, bez zer wiodących poza samym „0”); zapas K0-08 `XXYYZZNNN` (9 cyfr,
  /// gdy notaryzacja nie przyjmie 4 członów) → `X.Y.Z.N`; inna postać → `unknown`.
  public static func moBuild(cfBundleVersion v: Any?) -> String {
    guard let s = v as? String else { return unknown }
    let parts = s.split(separator: ".", omittingEmptySubsequences: false)
    if parts.count == 4, parts.allSatisfy(member) { return s }
    if s.utf8.count == 9, s.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
      let d = Array(s)
      let groups = [String(d[0..<2]), String(d[2..<4]), String(d[4..<6]), String(d[6..<9])]
      return groups.map { String(Int($0) ?? 0) }.joined(separator: ".")
    }
    return unknown
  }

  private static func member(_ p: Substring) -> Bool {
    guard (1...9).contains(p.utf8.count), p.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return false }
    return p == "0" || p.first != "0"
  }
}

// MARK: - okno tablicy na Macu

/// Geometria okna tablicy na Macu (D3 §3.3, K0-29).
public enum BoardWindowGeometry {
  /// Szerokość projektowa strony (720 px CSS = panel modułu).
  public static let designSide: CGFloat = 720
  /// `contentMinSize` 480 × 480 pt.
  public static let minSide: CGFloat = 480
  /// Pierwsze otwarcie: 720 × 720 pt.
  public static let defaultSide: CGFloat = 720

  /// `pageZoom = contentWidth / 720` (K0-29), w `windowDidResize` i przy pierwszym pokazaniu. Szerokość nie większa
  /// od zera (widok przed układem) → 1.
  public static func pageZoom(contentWidth w: CGFloat) -> CGFloat {
    guard w.isFinite, w > 0 else { return 1 }
    return w / designSide
  }

  /// Wymiary widoku w px CSS przy `pageZoom(contentWidth:)` (to widzi strona jako `innerWidth`/`innerHeight`).
  public static func cssViewport(content: CGSize) -> CGSize {
    let z = pageZoom(contentWidth: content.width)
    return CGSize(width: content.width / z, height: content.height / z)
  }

  /// Poprawka treści okna do kwadratu ≥ 480 pt (krótszy bok, zaokrąglony): `contentAspectRatio` pilnuje proporcji
  /// tylko przy przeciąganiu, a dopasowanie do mniejszego ekranu, przycisk powiększenia albo zapamiętana ramka mogą
  /// dać prostokąt, w którym strona zostałaby ucięta od dołu. nil = treść już kwadratowa (±0,5 pt) i ≥ 480 pt.
  public static func squared(_ content: CGSize) -> CGSize? {
    let side = max(minSide, min(content.width, content.height).rounded())
    if abs(content.width - side) < 0.5, abs(content.height - side) < 0.5 { return nil }
    return CGSize(width: side, height: side)
  }

  /// Ramka „powiększ” (zielony przycisk, `windowWillUseStandardFrame`): największy kwadrat treści w `available`
  /// (ramka ekranu bez paska menu i Docku) przy wysokości paska tytułu `titleBar`, środek poziomo, przy górnej
  /// krawędzi; nie mniej niż 480 pt treści.
  public static func zoomFrame(available: CGRect, titleBar: CGFloat) -> CGRect {
    let side = max(minSide, min(available.width, available.height - titleBar).rounded(.down))
    let x = (available.midX - side / 2).rounded()
    return CGRect(x: x, y: available.maxY - side - titleBar, width: side, height: side + titleBar)
  }
}
