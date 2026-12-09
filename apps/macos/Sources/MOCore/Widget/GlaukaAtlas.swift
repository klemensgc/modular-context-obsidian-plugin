// Atlas peta Glauki (R3 W2, kontrakt R3 §11.2): arkusz z demona
// (`GET /api/pets` → `GET /assets/pet/glauka/sheet`), atlas v2 = 8 kolumn × 11 wierszy, komórka 192×208; atlas v1
// (inne pety) = 9 wierszy bez spojrzeń 9–10. Nastrój → wiersz i czasy klatek z `PET_ROWS` tablicy (`dock-page.ts`),
// przycięte do ≤ 8 kl./s (kontrakt: animacja klatek najwyżej 8 kl./s). Czysta logika; rysuje `GlaukaPetView`.
import CoreGraphics
import Foundation

/// Nastrój Glauki ze stanu pracy (G1).
public enum GlaukaMood: String, CaseIterable, Equatable, Sendable {
  /// Spokój: wiersz 0 (oddycha, mruga).
  case calm
  /// Agenci pracują: wiersz 7 „myśli” (smuga skanu w oku).
  case working
  /// Ktoś czeka: wiersz 9 — spojrzenie w górę i w prawo, w stronę skrzydła (v1: wiersz 6).
  case looking
  /// Koniec ważnego workflowu / cel osiągnięty: wiersz 3, raz.
  case waving
  /// Błąd, utknięcie, blokada auto: wiersz 5 „nastroszona”, raz.
  case ruffled
  /// Noc albo długa nieobecność: wiersz 0 kolumna 3 (zamknięte oczy), bez klatek, sam oddech.
  case sleeping
  /// Nagrywanie głosu w kapsule: wiersz 6 (słucha).
  case listening
}

public struct GlaukaFrame: Equatable, Sendable {
  public var row: Int
  public var col: Int
  public var ms: Int

  public init(_ row: Int, _ col: Int, _ ms: Int) {
    self.row = row
    self.col = col
    self.ms = ms
  }
}

public enum GlaukaAtlas {
  public static let columns = 8
  public static let cellWidth = 192
  public static let cellHeight = 208
  public static let rowsV2 = 11
  public static let rowsV1 = 9
  /// ≤ 8 kl./s.
  public static let minFrameMs = 125

  /// Czasy z `PET_ROWS` (NOC-glauka §1.2).
  static let petRows: [Int: [Int]] = [
    0: [280, 110, 110, 140, 140, 320],
    3: [140, 140, 140, 280],
    4: [140, 140, 140, 140, 280],
    5: [140, 140, 140, 140, 140, 140, 140, 240],
    6: [150, 150, 150, 150, 150, 260],
    7: [120, 120, 120, 120, 120, 220],
    8: [150, 150, 150, 150, 150, 280],
  ]

  /// Liczba wierszy arkusza z jego wymiarów (komórka liczona z szerokości, jak tablica).
  public static func rows(sheetWidth w: Int, sheetHeight h: Int) -> Int {
    guard w >= columns, h > 0 else { return 0 }
    let cw = Double(w) / Double(columns)
    let ch = cw * Double(cellHeight) / Double(cellWidth)
    return Int((Double(h) / ch).rounded(.down))
  }

  /// Prostokąt komórki w pikselach arkusza (y od góry, jak `CGImage.cropping`).
  public static func cell(row: Int, col: Int, sheetWidth w: Int) -> CGRect {
    let cw = Double(w) / Double(columns)
    let ch = cw * Double(cellHeight) / Double(cellWidth)
    return CGRect(x: (Double(col) * cw).rounded(), y: (Double(row) * ch).rounded(), width: cw.rounded(), height: ch.rounded())
  }

  /// Wiersz atlasu (z czasami) dla jednej pętli; `rows` = wierszy w arkuszu.
  static func row(_ r: Int) -> [GlaukaFrame] {
    (petRows[r] ?? petRows[0]!).enumerated().map { GlaukaFrame(r, $0.offset, max(minFrameMs, $0.element)) }
  }

  /// Klatki nastroju. Pusta lista nie występuje; jedna klatka = obraz stały.
  public static func frames(for mood: GlaukaMood, rows: Int = rowsV2) -> [GlaukaFrame] {
    switch mood {
    case .calm: return row(0)
    case .working: return row(7)
    case .waving: return row(3)
    case .ruffled: return row(5)
    case .listening: return row(6)
    case .sleeping: return [GlaukaFrame(0, 3, 1000)]
    case .looking:
      guard rows >= rowsV2 else { return row(6) }
      // 067,5° ↔ 045° (w prawo w górę, gdzie jest skrzydło), z przytrzymaniem — patrzy, nie kręci głową.
      return [GlaukaFrame(9, 3, 1600), GlaukaFrame(9, 2, 500), GlaukaFrame(9, 3, 1300), GlaukaFrame(9, 2, 420)]
    }
  }

  /// Nastroje grane raz (po nich wraca nastrój bazowy).
  public static func playsOnce(_ mood: GlaukaMood) -> Bool { mood == .waving || mood == .ruffled }

  /// Czas jednego przebiegu wiersza (ms).
  public static func duration(_ mood: GlaukaMood, rows: Int = rowsV2) -> Int {
    frames(for: mood, rows: rows).reduce(0) { $0 + $1.ms }
  }

  /// Wszystkie komórki używane przez nastroje (do wycięcia raz przy wczytaniu arkusza).
  public static func usedCells(rows: Int) -> [GlaukaFrame] {
    var seen = Set<Int>()
    var out: [GlaukaFrame] = []
    for m in GlaukaMood.allCases {
      for f in frames(for: m, rows: rows) where seen.insert(f.row * 100 + f.col).inserted { out.append(f) }
    }
    return out
  }
}
