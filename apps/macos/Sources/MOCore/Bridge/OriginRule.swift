// Pochodzenie strony tablicy (D3 v2 §3.3, §3.5; WP2-08; kolejka pliku: WP2-08 → WP2-23). Jedna reguła dla obu
// powierzchni (okno Maca, panel modułu) zamiast dawnego `ModuleBoard.isBoard` i porównania w `decidePolicyFor`
// (main.swift:399–429): most strona → host przyjmuje wiadomości tylko z głównej ramki i z pochodzenia tablicy
// (`NativeBridge`), a delegat nawigacji przepuszcza stronę tablicy, inne adresy otwiera w przeglądarce domyślnej.
// Pochodzenie = schemat + host + port efektywny; port 0 albo brak portu = domyślny dla schematu (tak podaje go
// `WKSecurityOrigin.port`). Porównanie schematu i hosta bez wielkości liter. Bez WebKit — testowalne w MOCore.
import Foundation

public struct OriginRule: Equatable, Sendable {
  public let scheme: String
  public let host: String
  public let port: Int

  public init(scheme: String, host: String, port: Int) {
    self.scheme = scheme.lowercased()
    self.host = host.lowercased()
    self.port = port
  }

  /// Pochodzenie adresu strony tablicy (`AppConfig.pageURL`). nil = adres bez schematu http(s), hosta albo portu.
  public init?(board url: URL) {
    guard let s = url.scheme?.lowercased(), let h = url.host?.lowercased(), !h.isEmpty,
          let p = url.port ?? OriginRule.defaultPort(s) else { return nil }
    self.init(scheme: s, host: h, port: p)
  }

  /// Port domyślny schematu (http 80, https 443); inne schematy nie mają pochodzenia tablicy.
  public static func defaultPort(_ scheme: String) -> Int? {
    switch scheme.lowercased() {
    case "http": return 80
    case "https": return 443
    default: return nil
    }
  }

  /// Pochodzenie w postaci `WKSecurityOrigin` (`protocol`, `host`, `port`; 0 = domyślny dla schematu).
  public func matches(scheme s: String, host h: String, port p: Int) -> Bool {
    let ls = s.lowercased()
    guard ls == scheme, h.lowercased() == host else { return false }
    let effective = p > 0 ? p : (OriginRule.defaultPort(ls) ?? -1)
    return effective == port
  }

  /// Adres z tego samego pochodzenia co strona tablicy.
  public func matches(url: URL) -> Bool {
    guard let s = url.scheme, let h = url.host else { return false }
    return matches(scheme: s, host: h, port: url.port ?? 0)
  }

  public enum Navigation: Equatable, Sendable {
    /// Ładuj w widoku tablicy.
    case allow
    /// Otwórz w przeglądarce domyślnej, nawigację w widoku anuluj.
    case openExternally
  }

  /// Decyzja delegata nawigacji obu powierzchni — zachowanie `moduleone/v1` (main.swift:399–425): adres spoza
  /// pochodzenia tablicy kliknięty jako link albo ładowany jako http(s) w głównej ramce lub w nowym oknie
  /// (`targetIsMainFrame == nil`) → przeglądarka; reszta (strona tablicy, ramki podrzędne, `about:` strony
  /// kalibracji) → dalej. Obca strona w głównej ramce nie wchodzi żadną drogą (location=, przekierowanie,
  /// formularz) — dostałaby most. Jedyna różnica względem v1: schemat jest częścią pochodzenia (https na porcie
  /// tablicy idzie do przeglądarki; demon i tak serwuje wyłącznie http).
  public func navigation(url: URL?, linkActivated: Bool, targetIsMainFrame: Bool?) -> Navigation {
    guard let u = url, !matches(url: u) else { return .allow }
    let s = u.scheme?.lowercased()
    let web = s == "http" || s == "https"
    return linkActivated || (web && targetIsMainFrame != false) ? .openExternally : .allow
  }
}
