// Wybór ekranu modułu (WP2-03, D3 v2 §10, §14.2, K0-30): 5 przypadków U3 §4.2 pkt 5 (moduł + większy kwadratowy
// monitor, moduł bez producenta, jeden ekran, dwa kwadratowe z jednym 0x33C3, moduł jako ekran główny) i reguła USB:
// kwadratowy monitor bez urządzenia USB 0x33C3:0x0E05 → nil, ten sam z USB → reguła „kształt”.
import CoreGraphics
import MOCore
import Testing

private let glowny = EkranInfo(rozmiar: CGSize(width: 1512, height: 982), producent: 0x610)     // wbudowany MacBook
private let modul = EkranInfo(rozmiar: CGSize(width: 800, height: 800), producent: MODUL_PRODUCENT)
private let modulBezProducenta = EkranInfo(rozmiar: CGSize(width: 800, height: 800))
private let monitorKwadratowy = EkranInfo(rozmiar: CGSize(width: 1920, height: 1920), producent: 0x10AC)
private let monitorSzeroki = EkranInfo(rozmiar: CGSize(width: 2560, height: 1440), producent: 0x10AC)

@Suite struct ModuleSelectionTests {
  @Test func stalePoProducencieUSB() {
    #expect(MODUL_PRODUCENT == 0x33C3)
    #expect(MODUL_PRODUKT == 0x0E05)
  }

  // ── 5 przypadków U3 §4.2 pkt 5 (z obecnym USB modułu) ──

  @Test func modulIWiekszyKwadratowyMonitor() {
    #expect(wyborModulu([glowny, monitorKwadratowy, modul], usbObecny: true) == WyborModulu(indeks: 2, regula: .vendor))
    // Bez numeru producenta wygrywa najmniejszy kwadratowy (dawne moduleScreen()).
    #expect(wyborModulu([glowny, monitorKwadratowy, modulBezProducenta], usbObecny: true) == WyborModulu(indeks: 2, regula: .shape))
  }

  @Test func modulBezProducentaToZapasKsztalt() {
    #expect(wyborModulu([glowny, modulBezProducenta], usbObecny: true) == WyborModulu(indeks: 1, regula: .shape))
    #expect(wyborModulu([glowny, monitorSzeroki, modulBezProducenta], usbObecny: true) == WyborModulu(indeks: 2, regula: .shape))
  }

  @Test func jedenEkranToNil() {
    #expect(indeksModulu([glowny], usbObecny: true) == nil)
    #expect(indeksModulu([modulBezProducenta], usbObecny: true) == nil)      // jedyny ekran nigdy nie jest modułem (bez reguł 3–4)
    #expect(indeksModulu([], usbObecny: true) == nil)
  }

  @Test func dwaKwadratoweJedenProducentaModulu() {
    let mniejszyObcy = EkranInfo(rozmiar: CGSize(width: 600, height: 600), producent: 0x1E6D)
    #expect(wyborModulu([glowny, mniejszyObcy, modul], usbObecny: true) == WyborModulu(indeks: 2, regula: .vendor))
    // Kilka ekranów producenta modułu → najmniejszy (jak pr2).
    let duzyProducenta = EkranInfo(rozmiar: CGSize(width: 1000, height: 1000), producent: MODUL_PRODUCENT)
    #expect(wyborModulu([glowny, duzyProducenta, modul], usbObecny: true) == WyborModulu(indeks: 2, regula: .vendor))
    // Ekran producenta modułu nie musi być kwadratowy.
    let prostokatnyProducenta = EkranInfo(rozmiar: CGSize(width: 800, height: 600), producent: MODUL_PRODUCENT)
    #expect(wyborModulu([glowny, monitorKwadratowy, prostokatnyProducenta], usbObecny: true) == WyborModulu(indeks: 2, regula: .vendor))
  }

  @Test func modulJakoEkranGlownyToNilIOstrzezenie() {
    let ekrany = [modul, monitorKwadratowy]
    #expect(wyborModulu(ekrany, usbObecny: true) == nil)                         // kwadratowy monitor klienta nie zastępuje modułu
    #expect(modulJestEkranemGlownym(ekrany, usbObecny: true))
    #expect(!modulJestEkranemGlownym([glowny, modul], usbObecny: true))
    #expect(!modulJestEkranemGlownym(ekrany, usbObecny: false))
    #expect(!modulJestEkranemGlownym([], usbObecny: true))
  }

  // ── reguła USB (K0-30) ──

  @Test func kwadratowyMonitorBezUSBToNilZUSBToKsztalt() {
    let ekrany = [glowny, monitorKwadratowy]
    #expect(wyborModulu(ekrany, usbObecny: false) == nil)
    #expect(wyborModulu(ekrany, usbObecny: true) == WyborModulu(indeks: 1, regula: .shape))
  }

  @Test func bezUSBNilNiezaleznieOdEkranow() {
    #expect(indeksModulu([glowny, modul], usbObecny: false) == nil)
    #expect(indeksModulu([glowny, modulBezProducenta], usbObecny: false) == nil)
    #expect(indeksModulu([glowny, monitorKwadratowy, modul], usbObecny: false) == nil)
  }

  // ── kształt ──

  @Test func tolerancjaKwadratuPonizejDwochPunktow() {
    let prawieKwadrat = EkranInfo(rozmiar: CGSize(width: 799, height: 800))
    let nieKwadrat = EkranInfo(rozmiar: CGSize(width: 798, height: 800))
    #expect(indeksModulu([glowny, prawieKwadrat], usbObecny: true) == 1)
    #expect(indeksModulu([glowny, nieKwadrat], usbObecny: true) == nil)
    #expect(indeksModulu([glowny, monitorSzeroki], usbObecny: true) == nil)
  }

  @Test func ekranGlownyNigdyNieJestWybierany() {
    let kwadratowyGlowny = EkranInfo(rozmiar: CGSize(width: 800, height: 800), producent: 0x610)
    #expect(indeksModulu([kwadratowyGlowny, monitorSzeroki], usbObecny: true) == nil)
    #expect(wyborModulu([kwadratowyGlowny, monitorKwadratowy], usbObecny: true) == WyborModulu(indeks: 1, regula: .shape))
  }

  @Test func indeksZgodnyZWyborem() {
    let zestawy: [[EkranInfo]] = [[glowny], [glowny, modul], [glowny, modulBezProducenta], [modul, monitorKwadratowy],
                                  [glowny, monitorSzeroki], [glowny, monitorKwadratowy, modulBezProducenta]]
    for e in zestawy {
      for usb in [false, true] { #expect(indeksModulu(e, usbObecny: usb) == wyborModulu(e, usbObecny: usb)?.indeks) }
    }
  }
}
