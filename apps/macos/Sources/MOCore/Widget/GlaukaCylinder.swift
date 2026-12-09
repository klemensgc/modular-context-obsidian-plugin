// Agent Gallery, pakiet 2A (projekt §5): bęben rewolweru przy sowie. Sześć komór co 60°: komora 0 = Glauka,
// 1–5 = włączeni doradcy, reszta pusta (cienki pierścień). Czysta logika ruchu bez zegarów: przewinięcie akumuluje
// kąt (30 pt = jeden zatrzask), faza bezwładności przenosi przez kolejne zatrzaski z tarciem (najwyżej 6 na gest),
// puszczenie dochodzi sprężyną do najbliższego zatrzasku (0,22 s, tłumienie 0,72). Czas podaje widok z klatki
// wyświetlania (`TimelineView(.animation)`), więc ruch idzie w tempie ekranu, nie zegara co 40 ms.
import Foundation

public struct GlaukaCylinder: Equatable, Sendable {
  public static let chambers = 6
  public static let step: Double = 60
  public static let ptPerStep: Double = 30
  public static let maxMomentumSteps = 6
  public static let springDuration: Double = 0.22
  public static let damping: Double = 0.72
  public static let hideAfter: Double = 1.2

  /// Identyfikatory komór: [glauka, doradcy…] (do 6). Puste komory dopełnia `slot(_:)`.
  public private(set) var ids: [String]
  /// Kąt bębna w stopniach: komora k stoi u góry, gdy `angle == k * 60`.
  public private(set) var angle: Double = 0
  /// Wybrana (u góry po zatrzasku) — trwała, przeżywa schowanie.
  public private(set) var selected: Int = 0
  public private(set) var visible = false
  public private(set) var lastMotion: Double = 0
  /// Sprężyna: skąd, dokąd, od kiedy.
  var spring: (from: Double, to: Double, at: Double)?
  var accum: Double = 0
  var momentumSteps = 0
  public var reduceMotion = false

  public init(ids: [String] = [Advisor.hostId], selectedId: String = Advisor.hostId) {
    self.ids = GlaukaCylinder.clean(ids)
    let i = self.ids.firstIndex(of: selectedId) ?? 0
    selected = i
    angle = Double(i) * Self.step
  }

  static func clean(_ ids: [String]) -> [String] {
    var out = [Advisor.hostId]
    for i in ids where i != Advisor.hostId && !out.contains(i) && out.count < chambers { out.append(i) }
    return out
  }

  public static func == (a: GlaukaCylinder, b: GlaukaCylinder) -> Bool {
    a.ids == b.ids && a.angle == b.angle && a.selected == b.selected && a.visible == b.visible
      && a.spring?.to == b.spring?.to && a.reduceMotion == b.reduceMotion
  }

  public var selectedId: String { ids[selected] }
  public var count: Int { ids.count }
  public func slot(_ k: Int) -> String? { k < ids.count ? ids[k] : nil }
  public var settling: Bool { spring != nil }

  /// Lista komór się zmieniła (włączono/wyłączono doradcę). Wybrany znika → wraca Glauka.
  public mutating func setIds(_ new: [String]) {
    let keep = selectedId
    ids = Self.clean(new)
    selected = ids.firstIndex(of: keep) ?? 0
    angle = Double(selected) * Self.step
    spring = nil
  }

  /// Najbliższa komora (z zawinięciem do liczby zajętych komór) dla kąta.
  func nearest(_ a: Double) -> Int {
    let k = Int((a / Self.step).rounded())
    return ((k % count) + count) % count
  }

  /// Przewinięcie o `dy` pt (dodatnie = następna komora). `momentum` = faza bezwładności gładzika.
  /// Zwraca liczbę zatrzasków, które minęły (sygnał dotykowy i cichy klik po stronie widoku).
  @discardableResult
  public mutating func scroll(dy: Double, momentum: Bool, now: Double) -> Int {
    guard count > 1 else { visible = true; lastMotion = now; return 0 }
    visible = true
    lastMotion = now
    spring = nil
    if !momentum { momentumSteps = 0 }
    accum += dy
    var clicks = 0
    while abs(accum) >= Self.ptPerStep {
      if momentum && momentumSteps >= Self.maxMomentumSteps { accum = 0; break }
      let dir: Double = accum > 0 ? 1 : -1
      accum -= dir * Self.ptPerStep
      if momentum { momentumSteps += 1 }
      clicks += 1
      selected = ((selected + Int(dir)) % count + count) % count
    }
    // Kąt podąża za palcem (część zatrzasku), bez zawijania pod 0° — widok liczy pozycje modulo 360.
    let base = Double(selected) * Self.step
    let partial = reduceMotion ? 0 : max(-0.5, min(0.5, accum / Self.ptPerStep)) * Self.step
    angle = shortest(from: angle, to: base) + partial
    return clicks
  }

  /// Koniec gestu: sprężyna do wybranej komory.
  public mutating func release(now: Double) {
    accum = 0
    momentumSteps = 0
    let target = shortest(from: angle, to: Double(selected) * Self.step)
    if reduceMotion || abs(target - angle) < 0.01 { angle = target; spring = nil; return }
    spring = (angle, target, now)
  }

  /// Krok o jedną komorę (Tab / ⇧Tab).
  public mutating func step(_ dir: Int, now: Double) {
    guard count > 1 else { return }
    selected = ((selected + (dir >= 0 ? 1 : -1)) % count + count) % count
    visible = true
    lastMotion = now
    let target = shortest(from: angle, to: Double(selected) * Self.step)
    if reduceMotion { angle = target; spring = nil } else { spring = (angle, target, now) }
  }

  /// Klik w głowę albo menu „Perspective ▸”.
  public mutating func choose(_ id: String, now: Double) {
    guard let i = ids.firstIndex(of: id) else { return }
    selected = i
    lastMotion = now
    let target = shortest(from: angle, to: Double(i) * Self.step)
    if reduceMotion || !visible { angle = target; spring = nil } else { spring = (angle, target, now) }
  }

  /// Powrót do Glauki jednym ruchem (klik w plakietkę, × w żetonie).
  public mutating func backToGlauka(now: Double) { choose(Advisor.hostId, now: now) }

  public mutating func hide() { visible = false; spring = nil; angle = shortest(from: angle, to: Double(selected) * Self.step) }

  /// Klatka: posuwa sprężynę i chowa bęben 1,2 s po ostatnim ruchu. Zwraca `true`, gdy coś się zmieniło.
  @discardableResult
  public mutating func tick(now: Double) -> Bool {
    var changed = false
    if let s = spring {
      let t = (now - s.at) / Self.springDuration
      if t >= 1 { angle = s.to; spring = nil } else { angle = s.from + (s.to - s.from) * Self.springCurve(t) }
      changed = true
    }
    if visible, spring == nil, now - lastMotion >= Self.hideAfter { visible = false; changed = true }
    return changed
  }

  /// Sprężyna niedotłumiona: dochodzi do 1 przy t = 1 z przeskokiem około 5° na zatrzasku 60° (≈ 8 %).
  public static func springCurve(_ t: Double) -> Double {
    let t = max(0, min(1, t))
    let omega = 2.6 * Double.pi
    let zeta = damping * 0.42
    let env = exp(-zeta * omega * t * 2.2)
    let v = 1 - env * cos(omega * t * 0.62)
    return t >= 1 ? 1 : v
  }

  /// Kąt docelowy najbliższy obecnemu (bez obrotu o 300° przy zawinięciu 5 → 0).
  func shortest(from a: Double, to target: Double) -> Double {
    let full = Double(count) * Self.step
    var t = target
    while t - a > full / 2 { t -= full }
    while a - t > full / 2 { t += full }
    return t
  }

  /// Pozycja komory k na torze: kąt w stopniach od godziny 12, zgodnie z ruchem wskazówek (0 = u góry).
  public func position(_ k: Int) -> Double {
    var d = (Double(k) * Self.step - angle).truncatingRemainder(dividingBy: 360)
    if d < 0 { d += 360 }
    return d
  }
}
