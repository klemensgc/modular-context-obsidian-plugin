// Tokeny widgetu (WP-DESKTOP DT-6; K0-77, UI-UX §5): jedno miejsce z kolorami powierzchni desktop. Wartości
// z `core/.../dock-page.ts` (`--bg`, `--stage`, `--line`, `--tx`, `--tx2`, `--dim`, `--cu`, `--amber`, `--green`,
// `--red`; pilnuje `WidgetTokensTests`) plus dwa kolory wyłącznie z makiet `Notch-*`: skorupa
// `#000` (zlewa się z fizycznym wcięciem; `--bg` jest dla tablicy) i tor mini pierścienia w spoczynku `#3a3530`,
// a z makiety animacji lewego skrzydła iskra `#ffb07a` i barwy śpiącej Glauki.
// Jeden pomarańcz (`cu`), bursztyn = czeka, zieleń = gotowe, czerwień = błąd, zero błękitów.
//
// Bez SwiftUI/AppKit (MOCore): cel aplikacji zamienia `WidgetRGB` na `Color` w `WidgetTokens+UI.swift`.
// Strażnik planu: w `Sources/moduleONE/Widget/` żaden plik poza `WidgetTokens*` nie ma zapisu koloru szesnastkowego.

/// Kolor sRGB 8 bit na kanał.
public struct WidgetRGB: Equatable, Hashable, Sendable {
  public let r: UInt8
  public let g: UInt8
  public let b: UInt8

  public init(_ v: UInt32) {
    r = UInt8((v >> 16) & 0xFF)
    g = UInt8((v >> 8) & 0xFF)
    b = UInt8(v & 0xFF)
  }

  /// Zapis `#rrggbb` małymi literami (jak w `dock-page.ts`).
  public var hex: String {
    let d = Array("0123456789abcdef")
    return "#" + [r, g, b].map { "\(d[Int($0 >> 4)])\(d[Int($0 & 0xF)])" }.joined()
  }

  /// Kanały 0…1.
  public var unit: (r: Double, g: Double, b: Double) { (Double(r) / 255, Double(g) / 255, Double(b) / 255) }

  /// `#rrggbb` → kolor; nil dla innego zapisu.
  public init?(hex s: String) {
    var t = Substring(s)
    guard t.first == "#" else { return nil }
    t = t.dropFirst()
    guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
    self.init(v)
  }
}

/// Barwa elementu widgetu (kropka, pierścień, etykieta).
public enum WidgetHue: String, Equatable, Sendable, CaseIterable {
  case cu, amber, green, red, dim

  public var rgb: WidgetRGB {
    switch self {
    case .cu: return WidgetTokens.cu
    case .amber: return WidgetTokens.amber
    case .green: return WidgetTokens.green
    case .red: return WidgetTokens.red
    case .dim: return WidgetTokens.dim
    }
  }
}

public enum WidgetTokens {
  /// Skorupa (makiety `.shell{background:#000}`).
  public static let shell = WidgetRGB(0x000000)
  /// `--bg`: znak na pomarańczowym przycisku (stop mikrofonu).
  public static let bg = WidgetRGB(0x141312)
  /// `--stage`: tło medalionu.
  public static let stage = WidgetRGB(0x1B1A18)
  /// `--line`: tor dużego pierścienia.
  public static let line = WidgetRGB(0x2A2825)
  /// Tor odcinka workflowu w pasie.
  public static let segmentTrack = WidgetRGB(0x2E2E2E)
  /// `--tx`: tekst główny.
  public static let tx = WidgetRGB(0xF2ECE5)
  /// `--tx2`: druga linia, zdanie Glauki.
  public static let tx2 = WidgetRGB(0xB9B1A8)
  /// `--dim`: czas, głośnik, dopiski.
  public static let dim = WidgetRGB(0x948E86)
  /// `--cu`: jedyny akcent (pracuje, akcje, mikrofon).
  public static let cu = WidgetRGB(0xEB670F)
  /// `--amber`: czeka na Ciebie.
  public static let amber = WidgetRGB(0xF3BB52)
  /// `--green`: skończył.
  public static let green = WidgetRGB(0x78C985)
  /// `--red`: błąd, utknięcie.
  public static let red = WidgetRGB(0xF26B5E)
  /// Tor mini pierścienia w spoczynku (makieta `Notch-spoczynek`; ten sam kolor ma obrys przycisku w `dock-page.ts`).
  public static let restTrack = WidgetRGB(0x3A3530)
  /// Rdzeń iskry na czole linii postępu (makieta animacji 14.11, `.pl > i::after{background:#ffb07a}`).
  public static let spark = WidgetRGB(0xFFB07A)
  /// Śpiąca mini Glauka: powieki w kolorze piór wokół oczu (lewa połowa kremowa, prawa miedziana,
  /// próbki z `glauka-twarz.png`) i kreska zamkniętego oka.
  public static let sleepLidLight = WidgetRGB(0xE2D2BC)
  public static let sleepLidDark = WidgetRGB(0xC2601A)
  public static let sleepLash = WidgetRGB(0x3A2414)

  /// Karta i lista rundy 2 (R2: czarna karta z obrysem 1 pt, wiersze opcji z plakietką cyfry).
  /// Same szarości: akcent zostaje jeden (`cu`, tylko pierścień „tu działaj” i znak nagrywania), zero błękitów ONE.
  public static let card = WidgetRGB(0x0C0C0C)
  public static let cardLine = WidgetRGB(0x242424)
  /// Wiersz opcji (`#0F0F0F` w ONE) i jego najechanie.
  public static let option = WidgetRGB(0x151515)
  public static let optionHover = WidgetRGB(0x1E1E1E)
  /// Plakietka cyfry opcji (`#212121`, cyfra `#979797`).
  public static let badge = WidgetRGB(0x242424)
  public static let badgeText = WidgetRGB(0x9A9A9A)
  /// Wybrana opcja: zielonkawe tło z naszej zieleni.
  public static let chosen = WidgetRGB(0x0E1C10)
  /// Pole polecenia w karcie pozwolenia.
  public static let command = WidgetRGB(0x080808)
  /// Wiersz listy pod kursorem.
  public static let rowHover = WidgetRGB(0x111111)
  /// Powierzchnie pod wcięciem (`SurfaceTokens`): pierścień adresata i podświetlony wiersz albo opcja.
  public static let addresseeRing = WidgetRGB(0x5B89FF)
  public static let rowHighlight = WidgetRGB(0x1C1B19)
  /// Obrys znaku Maca w pasie; Mac bez kontaktu: obrys i etykieta przygaszone.
  public static let macSign = WidgetRGB(0xA39B91)
  public static let macSignAway = WidgetRGB(0x5F5A54)
  public static let macSignAwayLabel = WidgetRGB(0x8F8981)

  /// Przezroczystości bieli z makiet (`rgba(255,255,255,a)`).
  public static let hairlineAlpha = 0.09
  public static let medallionRingAlpha = 0.14
  public static let micRingAlpha = 0.16
  public static let micFillAlpha = 0.06
  /// Halo włączonego mikrofonu (`rgba(235,103,15,.22)`).
  public static let micHaloAlpha = 0.22

  /// Tokeny, które muszą być równe zmiennym CSS tablicy (nazwa bez `--`).
  public static let dockPage: [(name: String, rgb: WidgetRGB)] = [
    ("bg", bg), ("stage", stage), ("line", line), ("tx", tx), ("tx2", tx2), ("dim", dim),
    ("cu", cu), ("amber", amber), ("green", green), ("red", red),
  ]
}

public extension WidgetDotKind {
  var hue: WidgetHue {
    switch self {
    case .working: return .cu
    case .waiting: return .amber
    case .failed: return .red
    case .done: return .green
    }
  }
}

public extension WidgetTabState {
  /// needs bursztyn, stuck czerwień, working pomarańcz, done zieleń, idle szary (przygaszony w widoku).
  var hue: WidgetHue {
    switch self {
    case .needs: return .amber
    case .stuck: return .red
    case .working: return .cu
    case .done: return .green
    case .idle: return .dim
    }
  }
}

public extension WidgetTone {
  /// ok = zieleń, urgent = bursztyn, fail = czerwień.
  var hue: WidgetHue {
    switch self {
    case .ok: return .green
    case .urgent: return .amber
    case .fail: return .red
    }
  }
}
