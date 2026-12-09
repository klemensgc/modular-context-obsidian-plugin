// Czysta logika trybu Pulpit: rogi i strefy, uchwyt na tablicy (buforowanie dotyku), gesty myszy z jednego palca,
// przeliczenie ułamka ekranu modułu na punkt CG. Bez AppKit, bez zegarów i bez wysyłania zdarzeń — czas przychodzi
// z zewnątrz (ms), wynik to decyzje i akcje. Dzięki temu testy (Tests/PulpitTests.swift, scripts/testy.sh) kompilują
// się z samym tym plikiem. Wykonanie (panele, CGEvent): Pulpit.swift.
import Foundation
import CoreGraphics

/// Próg ruchu palca: dalej = gest z ruchem (ułamek szerokości ekranu, jak Touch.TAP_SLOP w main.swift).
let PULPIT_TAP_SLOP = 10.0 / 720.0
/// Przytrzymanie uchwytu na tablicy, po którym przechodzimy do pulpitu (ms).
public let UCHWYT_TRZYMANIE_MS = 800.0

// MARK: - rogi i strefy (układ modułu: (0,0) w lewym górnym rogu, y w dół, punkty ekranu)
public enum Rog { case lewyGorny, prawyGorny, lewyDolny, prawyDolny }

/// Prostokąt o rozmiarze `rozmiar` w rogu ekranu `ekran`, `margines` od obu krawędzi rogu.
public func prostokatWRogu(_ rog: Rog, rozmiar: CGSize, margines: CGFloat, ekran: CGSize) -> CGRect {
  let lewo = rog == .lewyGorny || rog == .lewyDolny, gora = rog == .lewyGorny || rog == .prawyGorny
  let x = lewo ? margines : ekran.width - margines - rozmiar.width
  let y = gora ? margines : ekran.height - margines - rozmiar.height
  return CGRect(x: x, y: y, width: rozmiar.width, height: rozmiar.height)
}
/// Prostokąt w punktach modułu → ułamki ekranu (0…1), jak współrzędne dotyku po kalibracji.
public func wUlamkach(_ r: CGRect, ekran: CGSize) -> CGRect {
  CGRect(x: r.minX / ekran.width, y: r.minY / ekran.height, width: r.width / ekran.width, height: r.height / ekran.height)
}
/// Prostokąt w punktach modułu (y w dół) → ramka okna Cocoa (y w górę, początek w lewym dolnym rogu ekranu głównego).
public func doCocoa(_ r: CGRect, modul: CGRect) -> CGRect {
  CGRect(x: modul.minX + r.minX, y: modul.maxY - r.maxY, width: r.width, height: r.height)
}

// MARK: - uchwyt na tablicy
/// Dotyk zaczęty w strefie uchwytu czeka: przytrzymany `trzymanieMs` bez ruchu → `.wlacz` (pulpit); puszczony
/// wcześniej → tablica dostaje go w całości jako zwykłe stuknięcie (`.powtorz`), ruszony dalej niż próg → tablica
/// dostaje dotknięcie i ruch (przewijanie zaczęte w rogu działa). Dotyk spoza strefy idzie do tablicy bez zmian.
public struct UchwytLogika {
  public struct Dotyk: Equatable { public let isDown: Bool; public let x: Double; public let y: Double }
  public enum Decyzja: Equatable { case przepusc, zatrzymaj, powtorz([Dotyk]), wlacz }
  private enum Stan { case wolny, czeka(t0: Double, x: Double, y: Double), przepuszcza, polyka }

  public var strefa: CGRect          // ułamki ekranu
  var trzymanieMs = UCHWYT_TRZYMANIE_MS
  var slop = PULPIT_TAP_SLOP
  private var stan = Stan.wolny

  public init(strefa: CGRect) { self.strefa = strefa }

  /// Czy dotyk właśnie czeka na decyzję (uchwyt podświetlony, zegar nastawiony).
  public var czeka: Bool { if case .czeka = stan { return true }; return false }

  public mutating func dotyk(isDown: Bool, x: Double, y: Double, t: Double) -> Decyzja {
    switch stan {
    case .wolny:
      guard isDown else { return .przepusc }
      if strefa.contains(CGPoint(x: x, y: y)) { stan = .czeka(t0: t, x: x, y: y); return .zatrzymaj }
      stan = .przepuszcza
      return .przepusc
    case .przepuszcza:
      if !isDown { stan = .wolny }
      return .przepusc
    case .polyka:
      if !isDown { stan = .wolny }
      return .zatrzymaj
    case let .czeka(t0, x0, y0):
      let dlugo = t - t0 >= trzymanieMs, ruszyl = hypot(x - x0, y - y0) > slop
      if !isDown {
        stan = .wolny
        if dlugo && !ruszyl { return .wlacz }        // zegar się spóźnił, a palec stał: to było przytrzymanie
        return .powtorz([Dotyk(isDown: true, x: x0, y: y0), Dotyk(isDown: false, x: x0, y: y0)])
      }
      if ruszyl { stan = .przepuszcza; return .powtorz([Dotyk(isDown: true, x: x0, y: y0), Dotyk(isDown: true, x: x, y: y)]) }
      if dlugo { stan = .polyka; return .wlacz }
      return .zatrzymaj
    }
  }
  /// Zegar nastawiony na `trzymanieMs` po dotknięciu: true = przytrzymanie spełnione, przejdź do pulpitu.
  /// Stan `.polyka` po `.wlacz`/zegarze działa tylko wtedy, gdy pulpit się NIE włączył (np. brak zgody Dostępność):
  /// udane wejście chowa uchwyt (`zeruj`), a resztę trzymanego palca połyka wtedy TrasaDotyku.
  public mutating func zegar(t: Double) -> Bool {
    guard case let .czeka(t0, _, _) = stan, t - t0 >= trzymanieMs else { return false }
    stan = .polyka
    return true
  }
  public mutating func zeruj() { stan = .wolny }
}

// MARK: - trasa raportu dotyku (Pulpit.przechwyc)
/// Dokąd idzie surowy raport dotyku z modułu. Palec jest śledzony na KAŻDYM raporcie, w obu trybach: gdy tryb
/// zmienia się, a palec leży na module (przytrzymanie uchwytu, USR2 w trakcie gestu), reszta tego dotyku jest
/// połykana aż do puszczenia. Bez tego trzymany palec staje się nowym gestem w nowym trybie: lewy albo prawy klik
/// w rogu pulpitu (okolice menu Apple) albo stuknięcie w tablicę.
public struct TrasaDotyku {
  public enum Przycisk: Equatable { case wcisniety, trzymany, puszczony(trafia: Bool) }
  public enum Cel: Equatable {
    case uchwyt                  // tryb tablicy: decyduje UchwytLogika (a za nią tablica)
    case polknij                 // reszta dotyku sprzed zmiany trybu: nikt go nie dostaje
    case przycisk(Przycisk)      // przycisk „Tablica” na pulpicie, bez żadnego zdarzenia myszy
    case mysz(nowy: Bool)        // gest myszy na pulpicie; nowy = palec właśnie dotknął
  }
  /// Palec na module według ostatniego raportu.
  private(set) var palec = false
  /// Połyka resztę dotyku do puszczenia.
  private(set) var polyka = false
  private var przycisk = false
  public init() {}

  /// Wołane przy KAŻDEJ zmianie trybu (wejście, wyjście, odłączenie modułu), już po przełączeniu.
  public mutating func zmianaTrybu() { polyka = palec; przycisk = false }

  /// `trafiaPrzycisk`: punkt w strefie przycisku „Tablica” (ma znaczenie tylko w trybie pulpitu).
  public mutating func raport(isDown: Bool, pulpit: Bool, trafiaPrzycisk: Bool) -> Cel {
    let poczatek = isDown && !palec
    palec = isDown
    if polyka {
      if !isDown { polyka = false }
      return .polknij
    }
    guard pulpit else { return .uchwyt }
    if poczatek && trafiaPrzycisk { przycisk = true; return .przycisk(.wcisniety) }
    if przycisk {
      guard !isDown else { return .przycisk(.trzymany) }
      przycisk = false
      return .przycisk(.puszczony(trafia: trafiaPrzycisk))
    }
    return .mysz(nowy: poczatek)
  }
}

// MARK: - wybór przycisku natywnego (Pulpit.przechwyc)
/// Przyciski natywne na pulpicie („Tablica”, przyciski i tło pigułki dyktowania), bez zdarzeń myszy. Przy dotknięciu
/// liczy się dowolny przycisk pod palcem; przy trzymaniu i puszczeniu — tylko ten sam. Puszczenie nad innym
/// przyciskiem albo poza przyciskami (także gdy pigułka zniknęła albo zmieniła przyciski pod palcem) nic nie robi.
public struct WyborPrzycisku<C: Equatable> {
  public private(set) var wcisniety: C?
  public init() {}
  /// Dla TrasaDotyku.raport(trafiaPrzycisk:): `pod` = przycisk pod palcem w tym raporcie.
  public func trafia(_ pod: C?) -> Bool { pod != nil && (wcisniety == nil || pod == wcisniety) }
  public mutating func wcisnij(_ c: C?) { wcisniety = c }
  /// Puszczenie: przycisk do wykonania albo nil. Zawsze zeruje.
  public mutating func pusc(trafia: Bool) -> C? {
    defer { wcisniety = nil }
    return trafia ? wcisniety : nil
  }
  public mutating func zeruj() { wcisniety = nil }
}

// MARK: - punkt na ekranie modułu
/// Odstęp od krawędzi modułu (pt), poniżej którego kursora nie stawiamy: dociśnięcie dolnej krawędzi przenosi Dock
/// na moduł, a rogi odpalają Hot Corners.
public let PULPIT_MARGINES: CGFloat = 3

/// Ułamek ekranu modułu (0…1, y od góry — jak dotyk po kalibracji) → globalny punkt CG (lewy górny róg ekranu
/// głównego, y w dół). `modul` to ramka modułu w CG (cgRect z main.swift). Wynik przycięty o `margines` od krawędzi.
public func punktCG(_ u: CGPoint, modul: CGRect, margines: CGFloat = PULPIT_MARGINES) -> CGPoint {
  let x = modul.minX + u.x * modul.width, y = modul.minY + u.y * modul.height
  return CGPoint(x: min(max(x, modul.minX + margines), modul.maxX - margines),
                 y: min(max(y, modul.minY + margines), modul.maxY - margines))
}

// MARK: - gesty myszy z jednego palca
/// Stuknięcie: puszczenie przed tym czasem (ms) i bez ruchu dalej niż próg.
let STUKNIECIE_MS = 500.0
/// Przytrzymanie bez ruchu przez tyle ms „uzbraja” palec (pierścień): puszczenie = prawy klik, ruch = przeciąganie.
public let UZBROJENIE_MS = 500.0
/// Podwójne stuknięcie: drugie dotknięcie najwyżej tyle ms po puszczeniu pierwszego…
let PODWOJNE_MS = 350.0
/// …i najwyżej tyle punktów ekranu od pierwszego.
let PODWOJNE_PT = 15.0
/// Wyhamowanie po przewinięciu: tarcie na klatkę 16 ms (jak Touch.FRICTION na tablicy), start od 2 pt/klatkę,
/// koniec poniżej 0,5 pt/klatkę.
let TARCIE = 0.94
let WYHAMOWANIE_OD = 2.0
let WYHAMOWANIE_DO = 0.5
/// Kierunek przewijania: domyślnie treść jedzie za palcem (jak na telefonie). Przy syntetycznych zdarzeniach
/// macOS może nie stosować „naturalnego przewijania” z ustawień (moderate) — do sprawdzenia na module.
let ODWROC_SCROLL = false

/// Faza zdarzenia kółka. Pierwsze trzy = kCGScrollWheelEventScrollPhase (palec na ekranie), trzy ostatnie =
/// kCGScrollWheelEventMomentumPhase (wyhamowanie po puszczeniu). Bez faz Safari i AppKit przewijają skokowo.
public enum FazaKolka: Equatable { case poczatek, zmiana, koniec, wyhamowaniePoczatek, wyhamowanie, wyhamowanieKoniec }

/// Co ma zrobić mysz. Punkty w ułamkach ekranu modułu (jak dotyk); na punkty CG przelicza wykonawca (punktCG).
public enum MyszAkcja: Equatable {
  case klik(CGPoint, liczba: Int)          // liczba = kCGMouseEventClickState (2 = podwójny klik)
  case uzbrojenie(CGPoint)                 // pierścień pod palcem: następny ruch przeciąga, puszczenie = prawy klik
  case prawyKlik(CGPoint)
  case przeciagStart(CGPoint)              // lewy przycisk w dół w punkcie dotknięcia
  case przeciag(CGPoint)
  case przeciagKoniec(CGPoint)
  case kolko(CGPoint, dx: Int, dy: Int, faza: FazaKolka)   // punkty ekranu; znak jak w zdarzeniu kółka CG (wheel1 = dy)
  case koniecGestu                         // gest skończony: kursor może wrócić na miejsce sprzed dotyku
}

/// Przesunięcie palca (pt, y w dół) → przesunięcie kółka CG. Dodatnie wheel1 przewija w górę, czyli treść jedzie
/// w dół — za palcem, który zjeżdża w dół.
func kolkoZPalca(dx: Double, dy: Double) -> (dx: Double, dy: Double) {
  ODWROC_SCROLL ? (-dx, -dy) : (dx, dy)
}

/// Rozpoznawanie gestu z kolejnych raportów dotyku (czas w ms, ułamki ekranu, palec). Panel daje jeden palec i jeden
/// bit, więc gesty rozróżniamy tylko ruchem i czasem:
/// - stuknięcie (ruch w progu, < 500 ms) → klik; drugie w 350 ms i 15 pt → podwójny klik;
/// - ruch od razu (próg przekroczony przed 500 ms) → przewijanie z fazami, po puszczeniu wyhamowanie;
/// - przytrzymanie 500 ms bez ruchu → uzbrojenie; potem puszczenie = prawy klik, ruch = przeciąganie lewym.
/// Zegar (`zegar`) i klatki wyhamowania (`klatka`, co 16 ms) woła wykonawca; tu tylko czas z argumentów.
public struct GestyMyszy {
  public var ekran: CGSize                 // rozmiar modułu w punktach (progi i przewinięcie w pt)
  var slop = PULPIT_TAP_SLOP
  private enum Stan {
    case wolny
    case wcisniety(t0: Double, p0: CGPoint)
    case przewija(p0: CGPoint)
    case uzbrojony(p0: CGPoint)
    case przeciaga
  }
  private var stan = Stan.wolny
  private var ostatni = CGPoint.zero                         // poprzedni raport palca
  private var probki: [(t: Double, p: CGPoint)] = []          // ostatnie ~100 ms ruchu (prędkość na wyhamowanie)
  private var resztaX = 0.0, resztaY = 0.0                   // ułamki punktu niesione między porcjami
  private var ostatnie: (t: Double, p: CGPoint)?              // puszczenie ostatniego pojedynczego stuknięcia
  private var hamuje: (p: CGPoint, vx: Double, vy: Double, pierwsza: Bool)?

  public init(ekran: CGSize) { self.ekran = ekran }

  /// Trwa wyhamowanie: wykonawca woła `klatka()` co 16 ms.
  public var wyhamowuje: Bool { hamuje != nil }

  /// Odległość dwóch ułamków w punktach ekranu.
  func pt(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(Double((a.x - b.x) * ekran.width), Double((a.y - b.y) * ekran.height)) }
  private func ruszyl(_ p: CGPoint, od p0: CGPoint) -> Bool { hypot(Double(p.x - p0.x), Double(p.y - p0.y)) > slop }

  public mutating func dotyk(isDown: Bool, x: Double, y: Double, t: Double) -> [MyszAkcja] {
    let p = CGPoint(x: x, y: y)
    defer { ostatni = p }
    switch stan {
    case .wolny:
      guard isDown else { return [] }          // puszczenie bez dotknięcia (np. gest zaczęty w trybie tablicy)
      let out = zatrzymajWyhamowanie()         // nowy dotyk przerywa wyhamowanie
      stan = .wcisniety(t0: t, p0: p)
      probki = [(t, p)]; resztaX = 0; resztaY = 0
      return out

    case let .wcisniety(t0, p0):
      let dlugo = t - t0 >= UZBROJENIE_MS
      if isDown {
        if !ruszyl(p, od: p0) {
          if dlugo { stan = .uzbrojony(p0: p0); return [.uzbrojenie(p0)] }    // zegar się spóźnił
          return []
        }
        if dlugo {                             // zegar się spóźnił, a palec już jedzie: uzbrojenie i od razu przeciąganie
          stan = .przeciaga; ostatnie = nil
          return [.uzbrojenie(p0), .przeciagStart(p0), .przeciag(p)]
        }
        stan = .przewija(p0: p0); ostatnie = nil
        probki.append((t, p))
        let (dx, dy) = porcja(od: ostatni, do: p)
        return [.kolko(p0, dx: dx, dy: dy, faza: .poczatek)]
      }
      stan = .wolny
      if dlugo { ostatnie = nil; return [.prawyKlik(p0), .koniecGestu] }      // przytrzymane bez ruchu, zegar spóźniony
      if let o = ostatnie, t0 - o.t <= PODWOJNE_MS, pt(o.p, p0) <= PODWOJNE_PT {
        ostatnie = nil
        return [.klik(o.p, liczba: 2), .koniecGestu]   // w punkcie pierwszego: oba kliki w to samo miejsce
      }
      ostatnie = (t, p0)
      return [.klik(p0, liczba: 1), .koniecGestu]

    case let .uzbrojony(p0):
      if isDown {
        guard ruszyl(p, od: p0) else { return [] }
        stan = .przeciaga
        return [.przeciagStart(p0), .przeciag(p)]
      }
      stan = .wolny
      return [.prawyKlik(p0), .koniecGestu]

    case .przeciaga:
      if isDown { return p == ostatni ? [] : [.przeciag(p)] }
      stan = .wolny
      return [.przeciagKoniec(p), .koniecGestu]

    case let .przewija(p0):
      if isDown {
        probki.append((t, p))
        while probki.count > 2 && t - probki[0].t > 100 { probki.removeFirst() }
        let (dx, dy) = porcja(od: ostatni, do: p)
        return dx == 0 && dy == 0 ? [] : [.kolko(p0, dx: dx, dy: dy, faza: .zmiana)]
      }
      stan = .wolny
      var out: [MyszAkcja] = [.kolko(p0, dx: 0, dy: 0, faza: .koniec)]
      // Prędkość z ostatnich ~100 ms ruchu, w punktach na klatkę 16 ms (jak wyhamowanie na tablicy).
      if let a = probki.first, let b = probki.last {
        let dt = max(1, b.t - a.t)
        let v = kolkoZPalca(dx: Double(b.p.x - a.p.x) * Double(ekran.width) / dt * 16,
                            dy: Double(b.p.y - a.p.y) * Double(ekran.height) / dt * 16)
        if hypot(v.dx, v.dy) >= WYHAMOWANIE_OD { hamuje = (p0, v.dx, v.dy, true); resztaX = 0; resztaY = 0; return out }
      }
      out.append(.koniecGestu)
      return out
    }
  }

  /// Ruch palca od a do b → całe punkty kółka; ułamek czeka na następną porcję.
  private mutating func porcja(od a: CGPoint, do b: CGPoint) -> (Int, Int) {
    let k = kolkoZPalca(dx: Double(b.x - a.x) * Double(ekran.width), dy: Double(b.y - a.y) * Double(ekran.height))
    resztaX += k.dx; resztaY += k.dy
    let sx = resztaX.rounded(), sy = resztaY.rounded()
    resztaX -= sx; resztaY -= sy
    return (Int(sx), Int(sy))
  }

  /// Zegar wykonawcy, nastawiony na UZBROJENIE_MS po dotknięciu: palec stoi → uzbrojenie (pierścień).
  public mutating func zegar(t: Double) -> [MyszAkcja] {
    guard case let .wcisniety(t0, p0) = stan, t - t0 >= UZBROJENIE_MS else { return [] }
    stan = .uzbrojony(p0: p0)
    ostatnie = nil
    return [.uzbrojenie(p0)]
  }

  /// Klatka wyhamowania (co 16 ms): przesunięcie z bieżącej prędkości, potem tarcie.
  public mutating func klatka() -> [MyszAkcja] {
    guard var h = hamuje else { return [] }
    if hypot(h.vx, h.vy) <= WYHAMOWANIE_DO {
      hamuje = nil
      return [.kolko(h.p, dx: 0, dy: 0, faza: .wyhamowanieKoniec), .koniecGestu]
    }
    resztaX += h.vx; resztaY += h.vy
    let sx = resztaX.rounded(), sy = resztaY.rounded()
    resztaX -= sx; resztaY -= sy
    h.vx *= TARCIE; h.vy *= TARCIE
    let pierwsza = h.pierwsza
    if sx == 0 && sy == 0 && !pierwsza { hamuje = h; return [] }    // klatka poniżej punktu: tylko wytłumienie
    h.pierwsza = false
    hamuje = h
    return [.kolko(h.p, dx: Int(sx), dy: Int(sy), faza: pierwsza ? .wyhamowaniePoczatek : .wyhamowanie)]
  }

  private mutating func zatrzymajWyhamowanie() -> [MyszAkcja] {
    guard let h = hamuje else { return [] }
    hamuje = nil
    return h.pierwsza ? [] : [.kolko(h.p, dx: 0, dy: 0, faza: .wyhamowanieKoniec)]
  }

  /// Wyjście z pulpitu w środku gestu: domknięcie tego, co otwarte (puszczenie przycisku, koniec przewijania
  /// i wyhamowania), i stan od zera.
  public mutating func przerwij() -> [MyszAkcja] {
    var out = zatrzymajWyhamowanie()
    switch stan {
    case .przeciaga: out.append(.przeciagKoniec(ostatni))
    case let .przewija(p0): out.append(.kolko(p0, dx: 0, dy: 0, faza: .koniec))
    default: break
    }
    stan = .wolny; ostatnie = nil; probki = []
    return out
  }
}
