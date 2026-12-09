// Autopilot Glauki, etap 1, szlif Z10 i Z16 (projekt §2 stan 1b, §10): czyste części prywatności pętli Look.
// • `GlaukaShotLedger` — spis zrzutów Look zapisanych przez aplikację (nazwa → chwila zapisu). Katalog zrzutów jest
//   wspólny ze zwykłymi zrzutami (`ScreenShot`) i nazwy mają ten sam kształt, więc sprzątanie przy starcie kasuje
//   wyłącznie pozycje z tego spisu starsze niż 15 minut (usługa i tak odrzuca starsze), nigdy cudze pliki.
// • `GlaukaLockReaction` — co robi blokada ekranu albo zmiana sesji.
// • `GlaukaCorners` — cztery narożniki wokół okna zrzutu (stan 1b): kiedy widać i jaka geometria.
// Bez AppKit; testy: GlaukaPrivacyTests. Logi tylko klasami (liczby), nigdy nazwy plików.
import CoreGraphics
import Foundation

public struct GlaukaShotLedger: Equatable, Sendable {
  /// 15 min (ms): starszy zrzut Look jest już bezużyteczny (usługa go nie przyjmie).
  public static let maxAgeMs: Double = 15 * 60_000
  public private(set) var shots: [String: Double]

  public init(shots: [String: Double] = [:]) { self.shots = shots }

  public mutating func add(_ name: String, at now: Double) { shots[name] = now }
  public mutating func remove(_ name: String?) { if let name { shots[name] = nil } }

  /// Start aplikacji: pozycje starsze niż `maxAgeMs` (albo z przyszłości — zegar przestawiony) do skasowania;
  /// znikają też ze spisu. Pliki, których już nie ma (`exists` = false), wypadają ze spisu bez kasowania.
  public mutating func sweep(now: Double, exists: (String) -> Bool) -> [String] {
    var stale: [String] = []
    for (name, at) in shots {
      if !exists(name) { shots[name] = nil; continue }
      if now - at >= GlaukaShotLedger.maxAgeMs || at > now + 60_000 {
        stale.append(name)
        shots[name] = nil
      }
    }
    return stale.sorted()
  }
}

/// Z10b: reakcja na blokadę ekranu / zmianę sesji (kolejność ma znaczenie: najpierw mikrofon i pętla, potem karta).
public enum GlaukaLockStep: Equatable, Sendable {
  case cancelLook
  case stopMic
  case deleteShot
  case closeConversation
  case parkCard
}

public enum GlaukaLockReaction {
  public static func steps(lookActive: Bool, micOn: Bool, hasShot: Bool, conversationOpen: Bool,
                           cardOpen: Bool) -> [GlaukaLockStep] {
    var s: [GlaukaLockStep] = []
    if lookActive { s.append(.cancelLook) }
    if micOn { s.append(.stopMic) }
    if hasShot { s.append(.deleteShot) }
    if conversationOpen { s.append(.closeConversation) }
    if cardOpen { s.append(.parkCard) }
    return s
  }
}

/// Z16a: narożniki wokół `shotRect` (punkty ekranu) w fazie „patrzy i słucha”.
public enum GlaukaCorners {
  public static let arm: CGFloat = 14
  public static let thickness: CGFloat = 2
  public static let opacity: Double = 0.8
  /// Panel jest o tyle większy z każdej strony, żeby narożniki stały z odstępem od okna jak w makiecie 03·1.
  public static let outset: CGFloat = 6

  /// Widać tylko w nasłuchu (i w trakcie zrzutu, gdy prostokąt już jest), dopóki zrzut nie został wyrzucony ×.
  public static func visible(phase: GlaukaLookPhase, shotDropped: Bool, shotRect: CGRect?) -> Bool {
    guard let r = shotRect, r.width > 0, r.height > 0, !shotDropped else { return false }
    switch phase {
    case .shooting, .listening: return true
    default: return false
    }
  }

  /// Ramka panelu: prostokąt zrzutu powiększony o `outset`, przycięty do ekranu (zapasowy zrzut całego ekranu
  /// = narożniki na krawędziach ekranu).
  public static func frame(shotRect: CGRect, screen: CGRect?) -> CGRect {
    let r = shotRect.insetBy(dx: -outset, dy: -outset)
    guard let s = screen, s.intersects(r) else { return r }
    return r.intersection(s)
  }

  /// Ścieżki czterech narożników w układzie panelu o rozmiarze `size` (y w górę), środek kreski `thickness/2` od brzegu.
  public static func segments(size: CGSize) -> [[CGPoint]] {
    let h = thickness / 2
    let a = min(arm, size.width / 2, size.height / 2)
    let (w, ht) = (size.width, size.height)
    return [
      [CGPoint(x: h, y: ht - a), CGPoint(x: h, y: ht - h), CGPoint(x: a, y: ht - h)],
      [CGPoint(x: w - a, y: ht - h), CGPoint(x: w - h, y: ht - h), CGPoint(x: w - h, y: ht - a)],
      [CGPoint(x: h, y: a), CGPoint(x: h, y: h), CGPoint(x: a, y: h)],
      [CGPoint(x: w - a, y: h), CGPoint(x: w - h, y: h), CGPoint(x: w - h, y: a)],
    ]
  }
}
