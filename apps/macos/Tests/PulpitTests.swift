// Testy czystej logiki trybu Pulpit (Sources/Ekranik/PulpitLogika.swift). Bez XCTest — same narzędzia Xcode
// (xcode-select --install) wystarczą. Uruchomienie: scripts/testy.sh.
import Foundation
import CoreGraphics

@main
struct PulpitTests {
  static var testy = 0, bledy = 0
  static func sprawdz(_ ok: Bool, _ opis: @autoclosure () -> String, line: UInt = #line) {
    testy += 1
    if !ok { bledy += 1; print("  BŁĄD (linia \(line)): \(opis())") }
  }
  static func rowne<T: Equatable>(_ a: T, _ b: T, _ opis: String, line: UInt = #line) {
    sprawdz(a == b, "\(opis): jest \(a), oczekiwane \(b)", line: line)
  }
  static func blisko(_ a: CGFloat, _ b: CGFloat, _ opis: String, tol: CGFloat = 0.001, line: UInt = #line) {
    sprawdz(abs(a - b) <= tol, "\(opis): jest \(a), oczekiwane \(b)", line: line)
  }

  static func main() {
    let grupy: [(String, () -> Void)] = [
      ("rogi i strefy", rogi),
      ("uchwyt: buforowanie dotyku", uchwyt),
      ("punkt CG z przycięciem", punkt),
      ("gesty: stuknięcie i podwójne stuknięcie", stukniecia),
      ("gesty: przewijanie z fazami", przewijanie),
      ("gesty: wyhamowanie", wyhamowanie),
      ("gesty: uzbrojenie → prawy klik / przeciąganie", uzbrojenie),
      ("gesty: przerwanie przy wyjściu z pulpitu", przerwanie),
      ("trasa dotyku przy zmianie trybu (połączenie jak w Pulpit.swift)", trasa),
    ]
    for (nazwa, f) in grupy {
      let przed = bledy
      f()
      print("\(bledy == przed ? "OK  " : "BŁĄD") \(nazwa)")
    }
    print("\(testy) sprawdzeń, \(bledy) błędów")
    exit(bledy == 0 ? 0 : 1)
  }

  // MARK: - rogi i strefy
  static func rogi() {
    let e = CGSize(width: 800, height: 800), s = CGSize(width: 44, height: 44)
    rowne(prostokatWRogu(.lewyGorny, rozmiar: s, margines: 0, ekran: e), CGRect(x: 0, y: 0, width: 44, height: 44), "lewy górny")
    rowne(prostokatWRogu(.prawyGorny, rozmiar: s, margines: 0, ekran: e), CGRect(x: 756, y: 0, width: 44, height: 44), "prawy górny")
    rowne(prostokatWRogu(.lewyDolny, rozmiar: s, margines: 0, ekran: e), CGRect(x: 0, y: 756, width: 44, height: 44), "lewy dolny")
    rowne(prostokatWRogu(.prawyDolny, rozmiar: CGSize(width: 116, height: 44), margines: 12, ekran: e),
          CGRect(x: 672, y: 744, width: 116, height: 44), "prawy dolny z marginesem")
    let u = wUlamkach(CGRect(x: 0, y: 0, width: 44, height: 44), ekran: e)
    blisko(u.width, 0.055, "strefa w ułamkach")
    // Moduł po lewej od głównego (Cocoa: x -800…0, y 0…800); punkty modułu y w dół → Cocoa y w górę.
    let modul = CGRect(x: -800, y: 0, width: 800, height: 800)
    rowne(doCocoa(CGRect(x: 0, y: 0, width: 44, height: 44), modul: modul), CGRect(x: -800, y: 756, width: 44, height: 44), "lewy górny w Cocoa")
    rowne(doCocoa(CGRect(x: 672, y: 744, width: 116, height: 44), modul: modul), CGRect(x: -128, y: 12, width: 116, height: 44), "prawy dolny w Cocoa")
  }

  // MARK: - uchwyt
  typealias D = UchwytLogika.Dotyk
  static func uchwyt() {
    let strefa = CGRect(x: 0, y: 0, width: 0.055, height: 0.055)
    // Krótkie stuknięcie w róg → tablica dostaje dotknięcie i puszczenie w punkcie startu.
    var u = UchwytLogika(strefa: strefa)
    rowne(u.dotyk(isDown: true, x: 0.02, y: 0.02, t: 0), .zatrzymaj, "dotknięcie w strefie czeka")
    sprawdz(u.czeka, "stan: czeka")
    rowne(u.dotyk(isDown: true, x: 0.021, y: 0.02, t: 50), .zatrzymaj, "drżenie palca w progu")
    rowne(u.dotyk(isDown: false, x: 0.021, y: 0.02, t: 200), .powtorz([D(isDown: true, x: 0.02, y: 0.02), D(isDown: false, x: 0.02, y: 0.02)]),
          "puszczenie przed 800 ms = zwykłe stuknięcie w tablicę")
    sprawdz(!u.czeka, "po stuknięciu wolny")
    rowne(u.zegar(t: 800), false, "spóźniony zegar po stuknięciu nic nie robi")

    // Przytrzymanie: zegar po 800 ms włącza pulpit. Połykanie reszty w samym uchwycie działa tylko, gdy pulpit się
    // NIE włączył (brak zgody Dostępność); po udanym wejściu uchwyt jest zerowany, a resztę połyka TrasaDotyku
    // (grupa „trasa dotyku”).
    u = UchwytLogika(strefa: strefa)
    _ = u.dotyk(isDown: true, x: 0.02, y: 0.02, t: 1000)
    rowne(u.zegar(t: 1799), false, "zegar przed czasem")
    rowne(u.zegar(t: 1800), true, "zegar po 800 ms włącza pulpit")
    rowne(u.dotyk(isDown: true, x: 0.3, y: 0.3, t: 1900), .zatrzymaj, "pulpit się nie włączył: ruch połknięty przez uchwyt")
    rowne(u.dotyk(isDown: false, x: 0.3, y: 0.3, t: 2000), .zatrzymaj, "pulpit się nie włączył: puszczenie połknięte przez uchwyt")
    rowne(u.dotyk(isDown: true, x: 0.5, y: 0.5, t: 3000), .przepusc, "następny dotyk poza strefą normalnie")

    // Zegar się spóźnił: raport ruchu albo puszczenia po 800 ms bez ruchu też włącza.
    u = UchwytLogika(strefa: strefa)
    _ = u.dotyk(isDown: true, x: 0.02, y: 0.02, t: 0)
    rowne(u.dotyk(isDown: true, x: 0.02, y: 0.021, t: 820), .wlacz, "ruch w progu po 800 ms")
    u = UchwytLogika(strefa: strefa)
    _ = u.dotyk(isDown: true, x: 0.02, y: 0.02, t: 0)
    rowne(u.dotyk(isDown: false, x: 0.02, y: 0.02, t: 900), .wlacz, "puszczenie po 800 ms bez ruchu")

    // Ruch dalej niż próg przed 800 ms → tablica dostaje dotknięcie i ruch, dalej wszystko przechodzi.
    u = UchwytLogika(strefa: strefa)
    _ = u.dotyk(isDown: true, x: 0.02, y: 0.02, t: 0)
    rowne(u.dotyk(isDown: true, x: 0.02, y: 0.06, t: 100), .powtorz([D(isDown: true, x: 0.02, y: 0.02), D(isDown: true, x: 0.02, y: 0.06)]),
          "przewijanie zaczęte w rogu")
    rowne(u.dotyk(isDown: true, x: 0.02, y: 0.2, t: 900), .przepusc, "dalszy ruch przechodzi")
    rowne(u.zegar(t: 1000), false, "zegar po przewinięciu nic nie robi")
    rowne(u.dotyk(isDown: false, x: 0.02, y: 0.2, t: 1000), .przepusc, "puszczenie przechodzi")

    // Dotyk poza strefą (także taki, który potem wjedzie w róg) nigdy nie czeka.
    u = UchwytLogika(strefa: strefa)
    rowne(u.dotyk(isDown: true, x: 0.5, y: 0.5, t: 0), .przepusc, "poza strefą")
    rowne(u.dotyk(isDown: true, x: 0.02, y: 0.02, t: 100), .przepusc, "wjazd w róg w trakcie gestu")
    rowne(u.dotyk(isDown: false, x: 0.02, y: 0.02, t: 200), .przepusc, "puszczenie w rogu")
    rowne(u.dotyk(isDown: false, x: 0.02, y: 0.02, t: 300), .przepusc, "samo puszczenie bez dotknięcia")
  }

  // MARK: - punkt CG
  static func punkt() {
    // Moduł po lewej od głównego ekranu 1512×982: w CG x -800…0, y 0…800.
    let m = CGRect(x: -800, y: 0, width: 800, height: 800)
    rowne(punktCG(CGPoint(x: 0.5, y: 0.5), modul: m), CGPoint(x: -400, y: 400), "środek")
    rowne(punktCG(CGPoint(x: 0.25, y: 0.75), modul: m), CGPoint(x: -600, y: 600), "ćwiartka")
    rowne(punktCG(CGPoint(x: 0, y: 0), modul: m), CGPoint(x: -797, y: 3), "lewy górny róg przycięty o 3 px")
    rowne(punktCG(CGPoint(x: 1, y: 1), modul: m), CGPoint(x: -3, y: 797), "prawy dolny róg przycięty (Dock, Hot Corners)")
    rowne(punktCG(CGPoint(x: 0.999, y: 0.001), modul: m), CGPoint(x: -3, y: 3), "tuż przy krawędzi też")
    rowne(punktCG(CGPoint(x: 0.01, y: 0.5), modul: m), CGPoint(x: -792, y: 400), "8 px od krawędzi bez zmian")
    // Moduł pod głównym, przesunięty: y CG rośnie w dół.
    let pod = CGRect(x: 356, y: 982, width: 800, height: 800)
    rowne(punktCG(CGPoint(x: 0.5, y: 1), modul: pod), CGPoint(x: 756, y: 1779), "dolna krawędź modułu pod głównym")
    rowne(punktCG(CGPoint(x: 0.5, y: 0.5), modul: pod, margines: 0), CGPoint(x: 756, y: 1382), "bez marginesu")
  }

  // MARK: - gesty: stuknięcia
  static let e800 = CGSize(width: 800, height: 800)
  /// Odtwarza sekwencję (czas ms, x, y, palec) i zbiera akcje.
  static func odtworz(_ g: inout GestyMyszy, _ seq: [(Double, Double, Double, Bool)]) -> [MyszAkcja] {
    var out: [MyszAkcja] = []
    for (t, x, y, d) in seq { out += g.dotyk(isDown: d, x: x, y: y, t: t) }
    return out
  }
  static func stukniecia() {
    var g = GestyMyszy(ekran: e800)
    rowne(odtworz(&g, [(0, 0.5, 0.5, true), (40, 0.505, 0.5, true), (120, 0.505, 0.5, false)]),
          [.klik(CGPoint(x: 0.5, y: 0.5), liczba: 1), .koniecGestu], "stuknięcie w punkcie dotknięcia")
    // Drugie stuknięcie 200 ms po puszczeniu, 8 pt obok → podwójny klik w punkcie pierwszego.
    rowne(odtworz(&g, [(320, 0.51, 0.5, true), (400, 0.51, 0.5, false)]),
          [.klik(CGPoint(x: 0.5, y: 0.5), liczba: 2), .koniecGestu], "podwójne stuknięcie")
    // Trzecie zaraz po podwójnym zaczyna od nowa (pojedynczy klik).
    rowne(odtworz(&g, [(500, 0.5, 0.5, true), (560, 0.5, 0.5, false)]),
          [.klik(CGPoint(x: 0.5, y: 0.5), liczba: 1), .koniecGestu], "po podwójnym znowu pojedyncze")

    g = GestyMyszy(ekran: e800)
    _ = odtworz(&g, [(0, 0.5, 0.5, true), (100, 0.5, 0.5, false)])
    rowne(odtworz(&g, [(451, 0.5, 0.5, true), (500, 0.5, 0.5, false)]),
          [.klik(CGPoint(x: 0.5, y: 0.5), liczba: 1), .koniecGestu], "drugie po 351 ms to nowe pojedyncze")
    g = GestyMyszy(ekran: e800)
    _ = odtworz(&g, [(0, 0.5, 0.5, true), (100, 0.5, 0.5, false)])
    rowne(odtworz(&g, [(200, 0.52, 0.5, true), (260, 0.52, 0.5, false)]),
          [.klik(CGPoint(x: 0.52, y: 0.5), liczba: 1), .koniecGestu], "drugie 16 pt dalej to nowe pojedyncze")

    g = GestyMyszy(ekran: e800)
    rowne(odtworz(&g, [(0, 0.5, 0.5, false), (10, 0.5, 0.5, false)]), [], "puszczenie bez dotknięcia nic nie robi")
    rowne(odtworz(&g, [(0, 0.3, 0.3, true), (499, 0.3, 0.3, false)]),
          [.klik(CGPoint(x: 0.3, y: 0.3), liczba: 1), .koniecGestu], "499 ms to jeszcze stuknięcie")
  }

  // MARK: - gesty: przewijanie
  /// Suma przesunięć kółka i lista faz z akcji.
  static func kolka(_ a: [MyszAkcja]) -> (dx: Int, dy: Int, fazy: [FazaKolka]) {
    var dx = 0, dy = 0, f: [FazaKolka] = []
    for x in a { if case let .kolko(_, a1, b1, faza) = x { dx += a1; dy += b1; f.append(faza) } }
    return (dx, dy, f)
  }
  static func przewijanie() {
    rowne(kolkoZPalca(dx: 3, dy: -7).dy, ODWROC_SCROLL ? 7 : -7, "palec w górę = kółko w dół (treść za palcem)")
    var g = GestyMyszy(ekran: e800)
    let p0 = CGPoint(x: 0.5, y: 0.5)
    // Palec zjeżdża w dół 100 pt w 10 raportach po 16 ms, potem stoi 150 ms i puszcza (bez wyhamowania).
    var a = g.dotyk(isDown: true, x: 0.5, y: 0.5, t: 0)
    rowne(a, [], "dotknięcie: nic")
    for i in 1...10 { a += g.dotyk(isDown: true, x: 0.5, y: 0.5 + Double(i) * 0.0125, t: Double(i) * 16) }
    let k = kolka(a)
    rowne(k.fazy.first, .poczatek, "pierwsza porcja z fazą początek")
    sprawdz(k.fazy.dropFirst().allSatisfy { $0 == .zmiana }, "dalej fazy zmiana: \(k.fazy)")
    rowne(k.dx, 0, "bez ruchu w poziomie")
    rowne(k.dy, ODWROC_SCROLL ? -90 : 90, "suma: od przekroczenia progu (10 pt) do końca = 90 pt")
    if case let .kolko(w, _, _, _)? = a.first { rowne(w, p0, "kółko w punkcie dotknięcia") } else { sprawdz(false, "brak kółka") }
    for i in 1...10 { a = g.dotyk(isDown: true, x: 0.5, y: 0.625, t: 160 + Double(i) * 15) }
    rowne(a, [], "palec stoi: brak pustych porcji")
    rowne(g.dotyk(isDown: false, x: 0.5, y: 0.625, t: 320), [.kolko(p0, dx: 0, dy: 0, faza: .koniec), .koniecGestu],
          "puszczenie po zatrzymaniu: koniec bez wyhamowania")
    sprawdz(!g.wyhamowuje, "nie wyhamowuje")

    // Ułamki punktu nie giną: 0,4 pt na raport × 50 raportów = 20 pt (po progu).
    g = GestyMyszy(ekran: e800)
    a = g.dotyk(isDown: true, x: 0.5, y: 0.5, t: 0)
    a += g.dotyk(isDown: true, x: 0.5, y: 0.5 + 12.0 / 800, t: 16)          // przekroczenie progu: 12 pt
    for i in 1...50 { a += g.dotyk(isDown: true, x: 0.5, y: 0.5 + (12.0 + 0.4 * Double(i)) / 800, t: 16 + Double(i) * 16) }
    rowne(abs(kolka(a).dy), 32, "12 + 50 × 0,4 pt bez gubienia ułamków")

    // Ruch w poziomie: wheel2.
    g = GestyMyszy(ekran: e800)
    a = g.dotyk(isDown: true, x: 0.5, y: 0.5, t: 0)
    a += g.dotyk(isDown: true, x: 0.45, y: 0.5, t: 50)
    rowne(kolka(a).dx, ODWROC_SCROLL ? 40 : -40, "palec w lewo 40 pt")

    // Ruch zaczęty od razu, ale po progu po 500 ms — to już nie przewijanie (patrz uzbrojenie).
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.5, y: 0.5, t: 0)
    rowne(kolka(g.dotyk(isDown: true, x: 0.5, y: 0.6, t: 600)).fazy, [], "ruch po 500 ms nie przewija")
  }

  // MARK: - gesty: wyhamowanie
  static func wyhamowanie() {
    var g = GestyMyszy(ekran: e800)
    let p0 = CGPoint(x: 0.5, y: 0.3)
    _ = g.dotyk(isDown: true, x: 0.5, y: 0.3, t: 0)
    // 20 pt na 16 ms, aż do puszczenia.
    for i in 1...8 { _ = g.dotyk(isDown: true, x: 0.5, y: 0.3 + Double(i) * 0.025, t: Double(i) * 16) }
    rowne(g.dotyk(isDown: false, x: 0.5, y: 0.5, t: 140), [.kolko(p0, dx: 0, dy: 0, faza: .koniec)], "puszczenie w ruchu: koniec fazy palca, bez końca gestu")
    sprawdz(g.wyhamowuje, "wyhamowuje")
    var a: [MyszAkcja] = [], klatek = 0
    while g.wyhamowuje && klatek < 1000 { a += g.klatka(); klatek += 1 }
    let k = kolka(a)
    rowne(k.fazy.first, .wyhamowaniePoczatek, "pierwsza klatka: początek wyhamowania")
    rowne(k.fazy.last, .wyhamowanieKoniec, "ostatnia: koniec wyhamowania")
    rowne(a.last, .koniecGestu, "po wyhamowaniu koniec gestu")
    sprawdz(k.fazy.dropFirst().dropLast().allSatisfy { $0 == .wyhamowanie }, "w środku same klatki wyhamowania")
    // Suma ≈ v / (1 − tarcie) = 20 / 0,06 ≈ 333 pt (bez klatek poniżej 0,5 pt).
    sprawdz(abs(k.dy) > 300 && abs(k.dy) < 340, "droga wyhamowania \(k.dy) pt")
    sprawdz((k.dy > 0) == !ODWROC_SCROLL, "wyhamowanie w kierunku ruchu")
    sprawdz(klatek > 50 && klatek < 120, "wyhamowanie trwa \(klatek) klatek")
    rowne(g.klatka(), [], "po końcu klatki nic nie dają")

    // Nowy dotyk przerywa wyhamowanie: koniec fazy wyhamowania, potem zwykły gest.
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.5, y: 0.3, t: 0)
    for i in 1...8 { _ = g.dotyk(isDown: true, x: 0.5, y: 0.3 + Double(i) * 0.025, t: Double(i) * 16) }
    _ = g.dotyk(isDown: false, x: 0.5, y: 0.5, t: 140)
    _ = g.klatka(); _ = g.klatka()
    rowne(g.dotyk(isDown: true, x: 0.2, y: 0.2, t: 200), [.kolko(p0, dx: 0, dy: 0, faza: .wyhamowanieKoniec)], "dotyk zatrzymuje wyhamowanie")
    sprawdz(!g.wyhamowuje, "już nie wyhamowuje")
    rowne(g.dotyk(isDown: false, x: 0.2, y: 0.2, t: 260), [.klik(CGPoint(x: 0.2, y: 0.2), liczba: 1), .koniecGestu], "to dotknięcie jest zwykłym stuknięciem")
  }

  // MARK: - gesty: uzbrojenie
  static func uzbrojenie() {
    let p0 = CGPoint(x: 0.4, y: 0.4)
    // Przytrzymanie → zegar → pierścień → puszczenie = prawy klik.
    var g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0)
    rowne(g.zegar(t: 499), [], "zegar przed 500 ms")
    rowne(g.dotyk(isDown: true, x: 0.405, y: 0.4, t: 300), [], "drżenie w progu")
    rowne(g.zegar(t: 500), [.uzbrojenie(p0)], "uzbrojenie po 500 ms w punkcie dotknięcia")
    rowne(g.zegar(t: 700), [], "drugi zegar nic")
    rowne(g.dotyk(isDown: true, x: 0.405, y: 0.4, t: 800), [], "uzbrojony, w progu: nic")
    rowne(g.dotyk(isDown: false, x: 0.405, y: 0.4, t: 900), [.prawyKlik(p0), .koniecGestu], "puszczenie = prawy klik")

    // Uzbrojenie → ruch = przeciąganie lewym od punktu dotknięcia.
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0)
    _ = g.zegar(t: 510)
    rowne(g.dotyk(isDown: true, x: 0.45, y: 0.4, t: 600), [.przeciagStart(p0), .przeciag(CGPoint(x: 0.45, y: 0.4))], "ruch po uzbrojeniu = przeciąganie")
    rowne(g.dotyk(isDown: true, x: 0.5, y: 0.45, t: 616), [.przeciag(CGPoint(x: 0.5, y: 0.45))], "dalszy ruch")
    rowne(g.dotyk(isDown: true, x: 0.5, y: 0.45, t: 632), [], "ten sam punkt: bez zdarzenia")
    rowne(g.dotyk(isDown: false, x: 0.5, y: 0.45, t: 700), [.przeciagKoniec(CGPoint(x: 0.5, y: 0.45)), .koniecGestu], "puszczenie kończy przeciąganie")

    // Zegar spóźniony (wątek główny zajęty): raporty same rozstrzygają po czasie.
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0)
    rowne(g.dotyk(isDown: false, x: 0.4, y: 0.4, t: 650), [.prawyKlik(p0), .koniecGestu], "puszczenie po 650 ms bez ruchu = prawy klik")
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0)
    rowne(g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 520), [.uzbrojenie(p0)], "raport po 500 ms bez ruchu uzbraja")
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0)
    rowne(g.dotyk(isDown: true, x: 0.5, y: 0.4, t: 600), [.uzbrojenie(p0), .przeciagStart(p0), .przeciag(CGPoint(x: 0.5, y: 0.4))],
          "pierwszy ruch po 500 ms: uzbrojenie i od razu przeciąganie")

    // Przytrzymanie nie psuje podwójnego stuknięcia: po prawym kliku następne stuknięcie jest pojedyncze.
    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0); _ = g.dotyk(isDown: false, x: 0.4, y: 0.4, t: 80)
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 200)
    _ = g.zegar(t: 700)
    _ = g.dotyk(isDown: false, x: 0.4, y: 0.4, t: 750)
    rowne(g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 800) + g.dotyk(isDown: false, x: 0.4, y: 0.4, t: 850),
          [.klik(p0, liczba: 1), .koniecGestu], "po prawym kliku pojedyncze")
  }

  // MARK: - gesty: przerwanie
  static func przerwanie() {
    var g = GestyMyszy(ekran: e800)
    rowne(g.przerwij(), [], "bez gestu nic do domknięcia")
    _ = g.dotyk(isDown: true, x: 0.4, y: 0.4, t: 0); _ = g.zegar(t: 500)
    _ = g.dotyk(isDown: true, x: 0.6, y: 0.4, t: 600)
    rowne(g.przerwij(), [.przeciagKoniec(CGPoint(x: 0.6, y: 0.4))], "przeciąganie: puszczenie przycisku w ostatnim punkcie")
    rowne(g.dotyk(isDown: false, x: 0.6, y: 0.4, t: 700), [], "potem puszczenie palca nic nie robi")

    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.5, y: 0.5, t: 0); _ = g.dotyk(isDown: true, x: 0.5, y: 0.6, t: 50)
    rowne(g.przerwij(), [.kolko(CGPoint(x: 0.5, y: 0.5), dx: 0, dy: 0, faza: .koniec)], "przewijanie: koniec fazy palca")

    g = GestyMyszy(ekran: e800)
    _ = g.dotyk(isDown: true, x: 0.5, y: 0.3, t: 0)
    for i in 1...8 { _ = g.dotyk(isDown: true, x: 0.5, y: 0.3 + Double(i) * 0.025, t: Double(i) * 16) }
    _ = g.dotyk(isDown: false, x: 0.5, y: 0.5, t: 140); _ = g.klatka()
    rowne(g.przerwij(), [.kolko(CGPoint(x: 0.5, y: 0.3), dx: 0, dy: 0, faza: .wyhamowanieKoniec)], "wyhamowanie: koniec fazy wyhamowania")
    sprawdz(!g.wyhamowuje, "po przerwaniu nie wyhamowuje")
  }

  // MARK: - trasa dotyku: pełne sekwencje z przełączeniem trybu
  /// Model połączeń z Pulpit.swift bez AppKit: przechwyc → TrasaDotyku → UchwytLogika (tablica) albo przyciski
  /// natywne (WyborPrzycisku: „Tablica”, pigułka dyktowania) albo GestyMyszy. wejdz/wyjdz robią na logice to samo
  /// co enterDesktop/exitDesktop (zmianaTrybu, świeże GestyMyszy, wyzerowany uchwyt i wybór przycisku, domknięcie gestu).
  enum Cel: Equatable { case tablica, wstaw, anuluj, tloPigulki }
  struct Uklad {
    static let przyciskStrefa = CGRect(x: 0.82, y: 0.91, width: 0.18, height: 0.09)
    static let pigulkaStrefa = CGRect(x: 0.3, y: 0.5, width: 0.4, height: 0.07)
    static let wstawStrefa = CGRect(x: 0.5, y: 0.5, width: 0.1, height: 0.07)
    static let anulujStrefa = CGRect(x: 0.6, y: 0.5, width: 0.1, height: 0.07)
    /// Przyciski pigułki widoczne teraz: nil = pigułki nie ma; [.wstaw, .anuluj] = nagrywa; [.anuluj] = transkrybuje.
    var pigulka: [Cel]? = nil
    var wybor = WyborPrzycisku<Cel>()
    var wykonane: [Cel] = []                 // co dostałby Dyktowanie.przycisk / exitDesktop
    var pulpit = false
    var wejscieMozliwe = true                // false = jak enterDesktop bez zgody Dostępność
    var trasa = TrasaDotyku()
    var uchwyt = UchwytLogika(strefa: CGRect(x: 0, y: 0, width: 0.055, height: 0.055))
    var gesty = GestyMyszy(ekran: CGSize(width: 800, height: 800))
    var tablica: [UchwytLogika.Dotyk] = []   // co dostała tablica (Touch.handle za uchwytem)
    var mysz: [MyszAkcja] = []               // co wykonałaby Mysz (CGEvent)
    var przyciski: [TrasaDotyku.Przycisk] = []

    mutating func wejdz() {
      guard !pulpit, wejscieMozliwe else { return }
      pulpit = true
      trasa.zmianaTrybu()
      gesty = GestyMyszy(ekran: gesty.ekran)
      uchwyt.zeruj()                         // Uchwyt.schowaj
    }
    mutating func wyjdz() {
      guard pulpit else { return }
      mysz += gesty.przerwij()               // Mysz.przerwij jeszcze w trybie pulpitu
      gesty = GestyMyszy(ekran: gesty.ekran)
      pigulka = nil                          // Dyktowanie.anuluj: pigułka znika
      pulpit = false
      trasa.zmianaTrybu()
      wybor.zeruj()
    }
    /// Jak Pulpit.celPod: „Tablica”, potem pigułka (przycisk albo tło).
    func celPod(_ x: Double, _ y: Double) -> Cel? {
      let p = CGPoint(x: x, y: y)
      if Uklad.przyciskStrefa.contains(p) { return .tablica }
      guard let pr = pigulka, Uklad.pigulkaStrefa.contains(p) else { return nil }
      if pr.contains(.wstaw) && Uklad.wstawStrefa.contains(p) { return .wstaw }
      if pr.contains(.anuluj) && Uklad.anulujStrefa.contains(p) { return .anuluj }
      return .tloPigulki
    }
    mutating func raport(_ isDown: Bool, _ x: Double, _ y: Double, t: Double) {
      let pod = pulpit ? celPod(x, y) : nil
      let trafia = wybor.trafia(pod)
      switch trasa.raport(isDown: isDown, pulpit: pulpit, trafiaPrzycisk: trafia) {
      case .polknij: break
      case .uchwyt:
        switch uchwyt.dotyk(isDown: isDown, x: x, y: y, t: t) {
        case .przepusc: tablica.append(.init(isDown: isDown, x: x, y: y))
        case .zatrzymaj: break
        case let .powtorz(l): tablica += l
        case .wlacz: wejdz()
        }
      case let .przycisk(p):
        przyciski.append(p)
        switch p {
        case .wcisniety: wybor.wcisnij(pod)
        case .trzymany: break
        case let .puszczony(t):
          guard let c = wybor.pusc(trafia: t) else { break }
          wykonane.append(c)
          if c == .tablica { wyjdz() }
        }
      case .mysz:
        mysz += gesty.dotyk(isDown: isDown, x: x, y: y, t: t)
      }
    }
    mutating func zegarUchwytu(t: Double) { if uchwyt.zegar(t: t) { wejdz() } }
    mutating func zegarMyszy(t: Double) { mysz += gesty.zegar(t: t) }
  }

  static func trasa() {
    let rog = (0.02, 0.02)
    // Przytrzymanie uchwytu, zegar włącza pulpit, palec leży dalej (drżenie, powtarzane raporty) i puszcza:
    // ani lewego klika (< 500 ms), ani pierścienia i prawego klika (> 500 ms) w rogu pulpitu.
    var u = Uklad()
    u.raport(true, rog.0, rog.1, t: 0)
    for i in 1...48 { u.raport(true, rog.0, rog.1 + (i % 2 == 0 ? 0.001 : 0), t: Double(i) * 16) }
    u.zegarUchwytu(t: 800)
    sprawdz(u.pulpit, "zegar uchwytu włącza pulpit")
    sprawdz(u.trasa.polyka, "palec dalej leży: trasa połyka")
    for t in stride(from: 816.0, through: 1000, by: 16) { u.raport(true, rog.0, rog.1 + 0.001, t: t) }
    u.raport(false, rog.0, rog.1, t: 1000)
    rowne(u.mysz, [], "puszczenie po < 500 ms od wejścia: bez klika w rogu")
    rowne(u.tablica, [], "tablica też nic nie dostała")
    sprawdz(!u.trasa.polyka, "po puszczeniu koniec połykania")
    // Następny dotyk to zwykłe stuknięcie na pulpicie.
    u.raport(true, 0.5, 0.5, t: 1200); u.raport(false, 0.5, 0.5, t: 1280)
    rowne(u.mysz, [.klik(CGPoint(x: 0.5, y: 0.5), liczba: 1), .koniecGestu], "następny dotyk klika normalnie")

    u = Uklad()
    u.raport(true, rog.0, rog.1, t: 0)
    u.zegarUchwytu(t: 800)
    for t in stride(from: 816.0, through: 1500, by: 16) { u.raport(true, rog.0, rog.1, t: t) }
    u.zegarMyszy(t: 1316)
    u.raport(false, rog.0, rog.1, t: 1500)
    rowne(u.mysz, [], "trzymanie > 500 ms po wejściu: bez pierścienia i prawego klika")

    // Zegar uchwytu spóźniony: włącza raport ruchu w progu po 800 ms — reszta też połknięta.
    u = Uklad()
    u.raport(true, rog.0, rog.1, t: 0)
    u.raport(true, rog.0, rog.1 + 0.001, t: 820)
    sprawdz(u.pulpit, "spóźniony zegar: raport po 800 ms włącza pulpit")
    u.raport(true, rog.0, rog.1, t: 900); u.raport(false, rog.0, rog.1, t: 950)
    rowne(u.mysz, [], "spóźniony zegar: reszta dotyku połknięta")

    // Włączenie puszczeniem (palec już podniesiony): nic do połykania, pierwsze stuknięcie na pulpicie działa.
    u = Uklad()
    u.raport(true, rog.0, rog.1, t: 0)
    u.raport(false, rog.0, rog.1, t: 900)
    sprawdz(u.pulpit && !u.trasa.polyka, "puszczenie po 800 ms włącza pulpit bez połykania")
    u.raport(true, 0.4, 0.4, t: 1000); u.raport(false, 0.4, 0.4, t: 1060)
    rowne(u.mysz, [.klik(CGPoint(x: 0.4, y: 0.4), liczba: 1), .koniecGestu], "pierwsze stuknięcie po wejściu nie jest połknięte")

    // USR2 w trakcie dotyku tablicy: trzymany palec nie klika na pulpicie.
    u = Uklad()
    u.raport(true, 0.5, 0.5, t: 0)
    rowne(u.tablica, [UchwytLogika.Dotyk(isDown: true, x: 0.5, y: 0.5)], "dotyk poza rogiem idzie do tablicy")
    u.wejdz()
    u.raport(true, 0.5, 0.5, t: 100); u.raport(false, 0.5, 0.5, t: 200)
    rowne(u.mysz, [], "USR2 w trakcie dotyku tablicy: bez klika na pulpicie")
    rowne(u.tablica.count, 1, "tablica nie dostała reszty")

    // USR2 w trakcie przewijania pulpitu: gest domknięty, reszta palca nie stuka w tablicę.
    u = Uklad()
    u.wejdz()
    u.raport(true, 0.5, 0.5, t: 0); u.raport(true, 0.5, 0.6, t: 50)
    u.wyjdz()
    u.raport(true, 0.5, 0.62, t: 100); u.raport(false, 0.5, 0.62, t: 150)
    rowne(u.tablica, [], "USR2 w trakcie gestu pulpitu: tablica nic nie dostaje")
    rowne(Array(u.mysz.suffix(1)), [.kolko(CGPoint(x: 0.5, y: 0.5), dx: 0, dy: 0, faza: .koniec)], "przewijanie domknięte przy wyjściu")
    u.raport(true, 0.3, 0.3, t: 300); u.raport(false, 0.3, 0.3, t: 360)
    rowne(u.tablica, [UchwytLogika.Dotyk(isDown: true, x: 0.3, y: 0.3), UchwytLogika.Dotyk(isDown: false, x: 0.3, y: 0.3)],
          "następny dotyk normalnie w tablicy")

    // Przycisk „Tablica”: wciśnięcie i puszczenie w strefie wraca do tablicy, bez żadnej akcji myszy.
    u = Uklad()
    u.wejdz()
    u.raport(true, 0.9, 0.95, t: 0); u.raport(true, 0.91, 0.95, t: 50); u.raport(false, 0.91, 0.95, t: 100)
    rowne(u.przyciski, [.wcisniety, .trzymany, .puszczony(trafia: true)], "przycisk: wciśnięty, trzymany, puszczony w strefie")
    sprawdz(!u.pulpit, "przycisk wraca do tablicy")
    rowne(u.mysz, [], "przycisk bez zdarzeń myszy")
    rowne(u.tablica, [], "puszczenie przycisku nie trafia do tablicy")
    // Zjechanie z przycisku przed puszczeniem: zostajemy w pulpicie.
    u = Uklad()
    u.wejdz()
    u.raport(true, 0.9, 0.95, t: 0); u.raport(false, 0.5, 0.5, t: 100)
    sprawdz(u.pulpit, "puszczenie poza przyciskiem: dalej pulpit")
    rowne(u.mysz, [], "i bez klika")
    // Gest zaczęty poza przyciskiem, który na nim kończy, to zwykły gest myszy.
    u = Uklad()
    u.wejdz()
    u.raport(true, 0.5, 0.5, t: 0); u.raport(true, 0.9, 0.95, t: 50); u.raport(false, 0.9, 0.95, t: 100)
    sprawdz(u.pulpit && u.przyciski.isEmpty, "gest wjeżdżający na przycisk go nie wciska")

    // Pigułka dyktowania: Wstaw wciśnięty i puszczony na nim → wstaw, bez myszy i bez wyjścia z pulpitu.
    let wstaw = (0.55, 0.53), anuluj = (0.65, 0.53), tlo = (0.35, 0.53)
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, wstaw.0, wstaw.1, t: 0); u.raport(false, wstaw.0, wstaw.1, t: 80)
    rowne(u.wykonane, [.wstaw], "pigułka: Wstaw"); rowne(u.mysz, [], "pigułka: bez zdarzeń myszy"); sprawdz(u.pulpit, "pigułka: dalej pulpit")
    // Wciśnięty Wstaw, puszczony nad Anuluj: nic (ani wstaw, ani anuluj).
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, wstaw.0, wstaw.1, t: 0); u.raport(true, anuluj.0, anuluj.1, t: 50); u.raport(false, anuluj.0, anuluj.1, t: 100)
    rowne(u.przyciski, [.wcisniety, .trzymany, .puszczony(trafia: false)], "Wstaw → Anuluj: puszczenie poza wciśniętym")
    rowne(u.wykonane, [], "Wstaw → Anuluj: nic nie wykonane")
    // Zjechanie z Anuluj i powrót na niego przed puszczeniem: anuluj.
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, anuluj.0, anuluj.1, t: 0); u.raport(true, 0.9, 0.2, t: 40); u.raport(true, anuluj.0, anuluj.1, t: 80); u.raport(false, anuluj.0, anuluj.1, t: 120)
    rowne(u.wykonane, [.anuluj], "powrót na Anuluj przed puszczeniem")
    // Limit 29 s w trakcie trzymania Wstaw: pigułka przechodzi w „Transkrybuję…” (bez Wstaw) — puszczenie nic nie robi.
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, wstaw.0, wstaw.1, t: 0)
    u.pigulka = [.anuluj]
    u.raport(false, wstaw.0, wstaw.1, t: 300)
    rowne(u.wykonane, [], "limit w trakcie trzymania Wstaw: puszczenie nic nie robi")
    // Pigułka znika pod palcem (komunikat zgasł, anulowanie): puszczenie nic nie robi i nie klika.
    u = Uklad(); u.wejdz(); u.pigulka = [.anuluj]
    u.raport(true, anuluj.0, anuluj.1, t: 0)
    u.pigulka = nil
    u.raport(false, anuluj.0, anuluj.1, t: 100)
    rowne(u.wykonane, [], "pigułka zniknęła pod palcem: nic"); rowne(u.mysz, [], "i bez klika w aplikację pod spodem")
    // Tło pigułki połyka dotyk (bez klika w pole pod nią) i niczego nie wykonuje poza Dyktowanie.przycisk(.tlo) = nic.
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, tlo.0, tlo.1, t: 0); u.raport(false, tlo.0, tlo.1, t: 80)
    rowne(u.mysz, [], "tło pigułki: bez klika"); rowne(u.wykonane, [.tloPigulki], "tło pigułki: tylko .tlo")
    // Wyjście z pulpitu (USR2) z palcem na Wstaw: pigułka znika, puszczenie połknięte, nic nie wykonane.
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, wstaw.0, wstaw.1, t: 0)
    u.wyjdz()
    u.raport(false, wstaw.0, wstaw.1, t: 100)
    rowne(u.wykonane, [], "USR2 z palcem na Wstaw: nic"); rowne(u.tablica, [], "i tablica nic nie dostaje")
    sprawdz(u.wybor.wcisniety == nil, "wybór przycisku wyzerowany przy wyjściu")
    // Wstaw w pigułce zaraz obok przycisku „Tablica”: palec wciśnięty na Wstaw, puszczony na „Tablica” — zostajemy.
    u = Uklad(); u.wejdz(); u.pigulka = [.wstaw, .anuluj]
    u.raport(true, wstaw.0, wstaw.1, t: 0); u.raport(false, 0.9, 0.95, t: 100)
    sprawdz(u.pulpit && u.wykonane.isEmpty, "Wstaw → „Tablica”: ani wstaw, ani wyjście")

    // Pulpit się nie włączył (brak zgody Dostępność): resztę trzymanego palca połyka sam uchwyt.
    u = Uklad()
    u.wejscieMozliwe = false
    u.raport(true, rog.0, rog.1, t: 0)
    u.zegarUchwytu(t: 800)
    u.raport(true, rog.0, rog.1, t: 900); u.raport(false, rog.0, rog.1, t: 1000)
    sprawdz(!u.pulpit, "bez zgody zostajemy przy tablicy")
    rowne(u.tablica, [], "przytrzymanie rogu nie staje się stuknięciem w tablicę")
  }
}
