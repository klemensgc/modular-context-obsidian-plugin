// Wybór ekranu modułu (D3 v2 §10, K0-30; WP2-03): czysta funkcja na opisach ekranów. Reguły 1–2 z pr2
// (`PulpitLogika.swift:58–68`, U3 §4.2), bez reguł 3–4 i bez ekranu zdalnego 0xEEEE (Mac mini bez monitora poza v1):
//   1. ekran dodatkowy producenta modułu (CGDisplayVendorNumber == 0x33C3) — najmniejszy, gdy kilka;
//   2. zapas „kształt”: najmniejszy kwadratowy ekran dodatkowy (dawne moduleScreen() z main.swift).
// Obie reguły tylko przy obecnym urządzeniu USB modułu 0x33C3:0x0E05 (IOUSBHostDevice w IORegistry; wykrywa
// ModuleDevice, WP2-04/WP2-11): bez niego → nil niezależnie od ekranów, bo kwadratowy monitor klienta nie jest
// modułem. Moduł jako ekran główny → nil (wołający zakładają moduł ≠ ekran główny: Evict, odbijacz kursora, Pulpit),
// a `modulJestEkranemGlownym` daje Stanowi ostrzeżenie. Wołający: ModuleScreen (WP2-04), który loguje regułę.
import CoreGraphics

/// Producent układu modułu (ArtInChip): idVendor urządzenia USB i — według pr2, do potwierdzenia testem HW-1
/// (H-D3-12) — CGDisplayVendorNumber ekranu „USB Display”.
public let MODUL_PRODUCENT: UInt32 = 0x33C3
/// idProduct urządzenia USB modułu (wyświetlacz ArtInChip).
public let MODUL_PRODUKT: UInt32 = 0x0E05

/// Opis jednego ekranu; tablica w kolejności `NSScreen.screens` (indeks 0 = ekran główny, z paskiem menu).
public struct EkranInfo: Equatable, Sendable {
  /// `NSScreen.frame.size` (pt).
  public var rozmiar: CGSize
  /// `CGDisplayVendorNumber` (0, gdy nieznany).
  public var producent: UInt32

  public init(rozmiar: CGSize, producent: UInt32 = 0) {
    self.rozmiar = rozmiar
    self.producent = producent
  }
}

/// Którą regułą wybrano moduł (do logu `display.module rule=…` i do Stanu: `shape` = ostrzeżenie).
public enum RegulaModulu: String, Sendable {
  case vendor, shape
}

public struct WyborModulu: Equatable, Sendable {
  public let indeks: Int
  public let regula: RegulaModulu

  public init(indeks: Int, regula: RegulaModulu) {
    self.indeks = indeks
    self.regula = regula
  }
}

/// Ekran modułu i reguła wyboru albo nil (bez USB modułu, moduł jako ekran główny, brak pasującego ekranu).
public func wyborModulu(_ ekrany: [EkranInfo], usbObecny: Bool) -> WyborModulu? {
  guard usbObecny, !modulJestEkranemGlownym(ekrany, usbObecny: usbObecny) else { return nil }
  func kwadrat(_ e: EkranInfo) -> Bool { abs(e.rozmiar.width - e.rozmiar.height) < 2 }
  func najmniejszy(_ i: [Int]) -> Int? { i.min { ekrany[$0].rozmiar.width < ekrany[$1].rozmiar.width } }
  let dodatkowe = Array(ekrany.indices.dropFirst())
  if let i = najmniejszy(dodatkowe.filter({ ekrany[$0].producent == MODUL_PRODUCENT })) { return WyborModulu(indeks: i, regula: .vendor) }
  if let i = najmniejszy(dodatkowe.filter({ kwadrat(ekrany[$0]) })) { return WyborModulu(indeks: i, regula: .shape) }
  return nil
}

/// Indeks ekranu modułu w `ekrany` albo nil (D3 v2 §10).
public func indeksModulu(_ ekrany: [EkranInfo], usbObecny: Bool) -> Int? {
  wyborModulu(ekrany, usbObecny: usbObecny)?.indeks
}

/// Moduł jest ekranem głównym (ekran główny ma producenta modułu, USB modułu obecne): wybór daje nil, Stan
/// ostrzega („moduł jest ekranem głównym — przestaw w Ustawieniach systemowych → Monitory”), a zrzut ekranu
/// zgłasza `shotInfo.mainIsModule` (D3 v2 §3.5, §10, K0-21).
public func modulJestEkranemGlownym(_ ekrany: [EkranInfo], usbObecny: Bool) -> Bool {
  usbObecny && ekrany.first?.producent == MODUL_PRODUCENT
}
