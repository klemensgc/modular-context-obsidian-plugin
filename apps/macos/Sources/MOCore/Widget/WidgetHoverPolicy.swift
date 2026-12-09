// Stabilność najechania i pomiarów: zmiana układu pod nieruchomą myszą nie jest nową intencją.
import CoreGraphics

public struct WidgetHoverIntent: Equatable, Sendable {
  private var lastPoint: CGPoint?
  public private(set) var settlingUntil = 0

  public init() {}

  /// Monitory AppKit wołają to również po zmianie ramki, bez fizycznego ruchu kursora.
  public mutating func moved(to point: CGPoint?) -> Bool {
    guard let point else { lastPoint = nil; return false }
    guard let previous = lastPoint else { lastPoint = point; return true }
    let dx = point.x - previous.x, dy = point.y - previous.y
    guard dx * dx + dy * dy >= 1 else { return false }
    lastPoint = point
    return true
  }

  public func deadline(now: Int, delay: Int) -> Int { max(now + delay, settlingUntil) }

  public mutating func switched(now: Int, duration: Int) { settlingUntil = now + duration }
  public mutating func reset() { self = WidgetHoverIntent() }

  /// Tylko nagłówki, nie powierzchnia karty z przyciskami. Stabilny remis przy animacji.
  public static func hit(point: CGPoint, headers: [String: CGRect], preferred: String?) -> String? {
    if let preferred, headers[preferred]?.contains(point) == true { return preferred }
    return headers.filter { $0.value.contains(point) }.sorted {
      if $0.value.minY != $1.value.minY { return $0.value.minY < $1.value.minY }
      return $0.key < $1.key
    }.first?.key
  }
}

/// TEMPO (wariant „Bardzo szybko”): najechanie rozwija bez opóźnienia, ale nie każde wejście kursora
/// w skorupę jest najechaniem. Dawniej przejazd do paska menu (H-D3) odsiewało opóźnienie 80/250 ms; teraz kształt
/// ruchu tuż przed wejściem, bez czekania w zwykłym przypadku:
/// - **bez fizycznego ruchu** (zmiana ramki albo skrzydeł pod stojącym kursorem; PR #1: „zmiana układu pod nieruchomą
///   myszą nie jest nową intencją”) → czeka na pierwszy prawdziwy ruch w skorupie;
/// - **z boku po pasku menu** (poprzedni punkt w pasie menu, obok skorupy: kursor jedzie wzdłuż górnej krawędzi ekranu)
///   albo **w pełnym pędzie** (> `fastSpeed`, np. po skosie do pozycji menu obok wcięcia) → „w przelocie”: otwiera
///   dopiero, gdy kursor w skorupie zwolni (≤ `slowSpeed`) albo stanie na `dwellMs`;
/// - każde inne wejście (od dołu, zwykłym tempem) → od razu. Rozwinięty widget (alarm, karta, kłódka) bierze kursor od
///   razu, jeśli tylko się ruszył.
/// Punkty w układzie ekranu AppKit (y w górę; górna krawędź skorupy = górna krawędź ekranu), czas w ms (zegar wołającego).
public struct WidgetEntryGate: Equatable, Sendable {
  public enum Decision: Equatable, Sendable { case open, hold }
  /// Na co czeka wstrzymane wejście.
  public enum Hold: Equatable, Sendable {
    case none
    /// Kursor stoi (wejście z uzgodnienia po zmianie ramki): otworzy pierwszy fizyczny ruch w skorupie.
    case still
    /// Wejście w przelocie: otworzy zwolnienie albo postój.
    case transit
  }

  /// Szybciej (pt/s) = przelot.
  public static let fastSpeed: Double = 1_000
  /// Wolniej (pt/s) = kursor hamuje w skorupie: wstrzymane wejście otwiera.
  public static let slowSpeed: Double = 300
  /// Postój w skorupie po wejściu w przelocie (ms), po którym widget i tak się rozwija.
  public static let dwellMs = 120
  /// Wejście liczy się jako ruch, gdy ostatnia zmiana pozycji była najwyżej tyle wcześniej (ms).
  public static let moveFreshMs = 60

  private struct Sample: Equatable, Sendable { var point: CGPoint; var at: Int }
  private var last: Sample?
  private var prev: Sample?
  public private(set) var hold: Hold = .none

  public init() {}

  /// Każdy odczyt pozycji kursora (monitory ruchu, zdarzenia obszaru śledzenia, uzgodnienia po zmianie ramki).
  /// Zapisuje tylko zmianę ≥ 1 pt; zwraca true, gdy kursor się ruszył.
  @discardableResult
  public mutating func sample(_ p: CGPoint, now: Int) -> Bool {
    if let l = last {
      let dx = p.x - l.point.x, dy = p.y - l.point.y
      guard dx * dx + dy * dy >= 1 else { return false }
    }
    prev = last
    last = Sample(point: p, at: now)
    return true
  }

  /// Prędkość ostatniego kroku (pt/s); nil bez dwóch punktów.
  public var speed: Double? {
    guard let a = prev, let b = last else { return nil }
    let dx = Double(b.point.x - a.point.x), dy = Double(b.point.y - a.point.y)
    return (dx * dx + dy * dy).squareRoot() / Double(max(1, b.at - a.at)) * 1000
  }

  /// Kursor właśnie wszedł w skorupę `shell`; `strip` = wysokość pasa menu, `expanded` = widget już rozwinięty.
  public mutating func enter(shell: CGRect, strip: CGFloat, expanded: Bool, now: Int) -> Decision {
    guard let l = last, now - l.at <= WidgetEntryGate.moveFreshMs else { hold = .still; return .hold }
    if !expanded, inTransit(shell: shell, strip: strip) { hold = .transit; return .hold }
    hold = .none
    return .open
  }

  /// Kolejny odczyt, gdy wejście czeka (`inside` = kursor nadal w skorupie). true = otwórz teraz.
  public mutating func reconsider(inside: Bool, shell: CGRect, strip: CGFloat, expanded: Bool, now: Int) -> Bool {
    switch hold {
    case .none:
      return false
    case _ where !inside:
      hold = .none
      return false
    case .still:
      // Pierwszy ruch w skorupie liczy się jak wejście (od dołu zwykłym tempem: od razu; w pędzie: przelot).
      return enter(shell: shell, strip: strip, expanded: expanded, now: now) == .open
    case .transit:
      guard expanded || (speed ?? 0) <= WidgetEntryGate.slowSpeed else { return false }
      hold = .none
      return true
    }
  }

  /// Chwila, w której wejście w przelocie otwiera mimo braku ruchu (nil = nic nie czeka na postój).
  public var dwellDeadline: Int? {
    guard hold == .transit, let l = last else { return nil }
    return l.at + WidgetEntryGate.dwellMs
  }

  /// Termin postoju minął (kursor nadal w skorupie): true = otwórz.
  public mutating func dwell(now: Int) -> Bool {
    guard let d = dwellDeadline, now >= d else { return false }
    hold = .none
    return true
  }

  /// Kursor wyszedł albo panel się schował: nic nie czeka.
  public mutating func exit() { hold = .none }

  /// Wejście z boku po pasku menu albo w pełnym pędzie.
  private func inTransit(shell: CGRect, strip: CGFloat) -> Bool {
    if let v = speed, v > WidgetEntryGate.fastSpeed { return true }
    guard let p = prev?.point, !shell.contains(p) else { return false }
    return p.y >= shell.maxY - strip
  }
}
