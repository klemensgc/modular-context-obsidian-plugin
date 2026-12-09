// Kalibracja dotyku modułu (WP2-03, D3 v2 §3.9, wydzielona z main.swift): odwzorowanie surowych współrzędnych
// panelu HID na ułamki ekranu, wyliczenie odwzorowania z 4 stuknięć w cele przy rogach i trasa dotyku w trybie
// kalibracji (CalibrationCollector). Czysta logika (Foundation): plik czyta i zapisuje wołający przez load/save,
// cele pokazuje strona `calibrationHTML` (Board/BridgeScripts.swift). Test: Tests/MOCoreTests/CalibrationTests.swift.
import Foundation

/// Odwzorowanie surowych współrzędnych panelu na ułamki ekranu (z kalibracji 4 rogów; bez pliku —
/// zakresy z deskryptora HID, które okazały się NIEdokładne: kliki szły za nisko, 19.10).
public struct Calibration: Codable, Equatable, Sendable {
  public var x0 = 0.0, x1 = 16383.0, y0 = 0.0, y1 = 9599.0, swap = false

  public init() {}
  public init(x0: Double, x1: Double, y0: Double, y1: Double, swap: Bool) {
    self.x0 = x0; self.x1 = x1; self.y0 = y0; self.y1 = y1; self.swap = swap
  }

  /// Kalibracja z pliku JSON (`x0`, `x1`, `y0`, `y1`, `swap`); brak pliku albo zły JSON → zakresy z deskryptora HID.
  public static func load(from path: String) -> Calibration {
    guard let d = FileManager.default.contents(atPath: path), let c = try? JSONDecoder().decode(Calibration.self, from: d) else { return Calibration() }
    return c
  }

  /// Zapis do pliku (katalog musi istnieć). false = pliku nie zapisano.
  @discardableResult
  public func save(to path: String) -> Bool {
    guard let d = try? JSONEncoder().encode(self) else { return false }
    return FileManager.default.createFile(atPath: path, contents: d)
  }

  public func map(rx: Double, ry: Double) -> (Double, Double) {
    let (a, b) = swap ? (ry, rx) : (rx, ry)
    return (min(1, max(0, (a - x0) / (x1 - x0))), min(1, max(0, (b - y0) / (y1 - y0))))
  }

  /// Cele kalibracji w ułamkach ekranu, w kolejności stuknięć: lewy górny, prawy górny, prawy dolny, lewy dolny
  /// (te same co tablica `P` w `calibrationHTML`).
  public static let targets: [(Double, Double)] = [(0.1, 0.1), (0.9, 0.1), (0.9, 0.9), (0.1, 0.9)]

  /// Odwzorowanie z 4 surowych punktów stuknięć w `targets` (kolejność jak `targets`). Zamiana osi, gdy od lewego
  /// górnego do prawego górnego bardziej rośnie surowe y niż x; zakresy dociągnięte od celów (0,1/0,9) do krawędzi.
  /// nil przy liczbie punktów ≠ 4 i gdy punkty nie mają rozpiętości w którejś osi (odwzorowanie dzieliłoby przez zero).
  public static func fromCorners(_ raw: [(Double, Double)]) -> Calibration? {
    guard raw.count == targets.count else { return nil }
    let tl = raw[0], tr = raw[1], br = raw[2], bl = raw[3]
    let swap = abs(tr.1 - tl.1) > abs(tr.0 - tl.0)
    func ax(_ p: (Double, Double)) -> Double { swap ? p.1 : p.0 }
    func ay(_ p: (Double, Double)) -> Double { swap ? p.0 : p.1 }
    let left = (ax(tl) + ax(bl)) / 2, right = (ax(tr) + ax(br)) / 2
    let top = (ay(tl) + ay(tr)) / 2, bottom = (ay(bl) + ay(br)) / 2
    guard right != left, bottom != top else { return nil }
    let sx = (right - left) / 0.8, sy = (bottom - top) / 0.8
    var c = Calibration(); c.swap = swap
    c.x0 = left - 0.1 * sx; c.x1 = right + 0.1 * sx; c.y0 = top - 0.1 * sy; c.y1 = bottom + 0.1 * sy
    return c
  }
}

/// Trasa dotyku w trybie kalibracji (D35): punktem stuknięcia jest miejsce PRZYŁOŻENIA palca (pierwszy raport
/// z palcem), zaliczane przy oderwaniu; ruch palca w trakcie nie zmienia punktu. Po 4 punktach powstaje kalibracja,
/// a kolejne raporty nic nie robią (nowa kalibracja = nowy zbieracz).
public struct CalibrationCollector {
  public enum Step: Equatable {
    /// Raport bez skutku: palec w dół albo ruch, oderwanie bez przyłożenia, raport po zakończeniu.
    case none
    /// Zaliczony punkt `count` (1…3) w surowych współrzędnych: pokaż cel o indeksie `count`.
    case point(count: Int, rx: Double, ry: Double)
    /// Czwarty punkt: gotowa kalibracja.
    case done(rx: Double, ry: Double, calibration: Calibration)
    /// Czwarty punkt, ale punkty bez rozpiętości (np. cztery stuknięcia w to samo miejsce): zbieranie od nowa (cel 0).
    case rejected(rx: Double, ry: Double)
  }

  public private(set) var points: [(Double, Double)] = []
  public private(set) var finished = false
  private var down: (Double, Double)?

  public init() {}

  public mutating func report(isDown: Bool, rx: Double, ry: Double) -> Step {
    if finished { return .none }
    if isDown {
      if down == nil { down = (rx, ry) }
      return .none
    }
    guard let p = down else { return .none }
    down = nil
    points.append(p)
    if points.count < Calibration.targets.count { return .point(count: points.count, rx: p.0, ry: p.1) }
    guard let c = Calibration.fromCorners(points) else {
      points = []
      return .rejected(rx: p.0, ry: p.1)
    }
    finished = true
    return .done(rx: p.0, ry: p.1, calibration: c)
  }
}
