// Krzywe ruchu widgetu jako dane testowalne (R3 S4, S5; kontrakt §9.2).
//
// S4 — rozwijanie „cosinusoidalne”: wolny start, szybki środek, wolny koniec:
// easeInOutCubic `cubic-bezier(0.65, 0, 0.35, 1)`, 0,40 s, JEDNA krzywa dla skorupy i treści. Dotychczasowa
// `cubic-bezier(0.37, 0, 0.63, 1)` (ease-in-out sine) przez 0,32 s ma największe nachylenie ok. 1,57× liniowego —
// przy tak krótkim ruchu oko widzi prawie stałą prędkość; cubic ma ok. 2,6× i wyraźnie wolniejsze brzegi.
// TEMPO (wariant „Bardzo szybko”: szybsze pokazywanie i chowanie): ta sama
// krzywa, 0,20 s zamiast 0,40 s. Czas zakończenia ruchu (`settleMs`) liczony z krzywej, więc idzie za nią sam.
// S5 — przypinanie sprężyste i krótkie: `spring(response: 0.35, dampingFraction: 0.63)` → przestrzelenie
// exp(−ζπ/√(1−ζ²)) ≈ 7,8 %; dzwonek tylko zmienia kolor; odpięcie bez animacji.
import Foundation

/// Krzywa Béziera CSS (`cubic-bezier(x1, y1, x2, y2)`) z czasem trwania.
public struct WidgetCurve: Equatable, Sendable {
  public var x1: Double
  public var y1: Double
  public var x2: Double
  public var y2: Double
  public var duration: Double

  public init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, duration: Double) {
    self.x1 = x1
    self.y1 = y1
    self.x2 = x2
    self.y2 = y2
    self.duration = duration
  }

  /// S4: rozwijanie i zwijanie skorupy oraz pojawienie treści (easeInOutCubic). TEMPO 16.11: 0,20 s (było 0,40 s).
  public static let expand = WidgetCurve(0.65, 0, 0.35, 1, duration: 0.20)
  /// Zmiana wysokości już rozwiniętej listy (karta pod kursorem, szuflada) — ta sama rodzina, krócej.
  public static let listChange = WidgetCurve(0.65, 0, 0.35, 1, duration: 0.30)
  /// Przed R3 (R2, D1): ease-in-out sine 0,32 s — do porównania w testach i w dzienniku.
  public static let legacySine = WidgetCurve(0.37, 0, 0.63, 1, duration: 0.32)
  /// Dopuszczalny czas rozwijania. TEMPO 16.11: ok. 0,2 s (było 0,38–0,42 s z R3 S4).
  public static let expandRange = 0.18...0.22

  private func bez(_ t: Double, _ a: Double, _ b: Double) -> Double {
    let u = 1 - t
    return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
  }

  /// Postęp (0…1) w ułamku czasu `x` (0…1): rozwiązanie x(t) = x bisekcją, potem y(t).
  public func value(at x: Double) -> Double {
    let x = min(1, max(0, x))
    var lo = 0.0, hi = 1.0
    for _ in 0..<60 {
      let mid = (lo + hi) / 2
      if bez(mid, x1, x2) < x { lo = mid } else { hi = mid }
    }
    return bez((lo + hi) / 2, y1, y2)
  }

  /// Po ilu ms ruch po tej krzywej na pewno stoi (czas + 40 ms zapasu na klatkę i opóźnienie transakcji). Panel
  /// zmniejsza okno po zwinięciu dopiero po tym czasie; wcześniej stałe 380 ms < 400 ms krzywej ucinało ostatnie ok.
  /// 2 pt ruchu (pomiar klatka po klatce).
  public var settleMs: Int { Int((duration * 1000).rounded(.up)) + 40 }

  /// Największe nachylenie dy/dx (względem ruchu liniowego = 1).
  public var maxSlope: Double {
    let n = 2_000
    var best = 0.0
    var prev = value(at: 0)
    for i in 1...n {
      let v = value(at: Double(i) / Double(n))
      best = max(best, (v - prev) * Double(n))
      prev = v
    }
    return best
  }

  /// Ile postępu przypada na pierwsze 25 % czasu („wolny start”).
  public var startShare: Double { value(at: 0.25) }
}

/// Sprężyna SwiftUI (`spring(response:dampingFraction:)`) jako dane.
public struct WidgetSpringCurve: Equatable, Sendable {
  public var response: Double
  public var dampingFraction: Double

  public init(response: Double, dampingFraction: Double) {
    self.response = response
    self.dampingFraction = dampingFraction
  }

  /// S5: wjazd przypiętego wiersza i pinezka.
  public static let pin = WidgetSpringCurve(response: 0.35, dampingFraction: 0.63)

  /// Przestrzelenie oscylatora tłumionego: exp(−ζπ/√(1−ζ²)).
  public var overshoot: Double {
    let z = dampingFraction
    guard z < 1 else { return 0 }
    return exp(-z * .pi / (1 - z * z).squareRoot())
  }
}

/// Jak treść pod pasem pojawia się przy rozwijaniu (ROZWIJANIE: górna część stoi nieruchomo, treść rozsuwa
/// się spod niej). W obu stylach pas i górna krawędź skorupy stoją; rośnie tylko dolna krawędź.
/// - `curtain` (domyślny): treść stoi przypięta pod pasem, odsłania ją rosnąca skorupa (kurtyna), krycie po tej samej
///   krzywej;
/// - `drawer`: treść jedzie w dół razem z dolną krawędzią skorupy (szuflada wysuwana spod pasa).
/// Przełącznik debugowy: `defaults write com.receptionos.moduleone widget.reveal.style drawer` (czytany przy każdym
/// rozwinięciu, bez restartu); brak klucza albo nieznana wartość = `curtain`.
public enum WidgetRevealStyle: String, Equatable, Sendable {
  case curtain, drawer

  public static let defaultsKey = "widget.reveal.style"

  public init(defaultsValue v: String?) {
    self = v.flatMap { WidgetRevealStyle(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? .curtain
  }
}
