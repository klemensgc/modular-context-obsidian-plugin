// Granica modułów (WP2-02): aplikacja (moduleONE) widzi z MOCore wyłącznie deklaracje publiczne. Ten plik importuje
// MOCore BEZ @testable, więc kompiluje się tylko wtedy, gdy to, czego używają Pulpit.swift i Dyktowanie.swift, jest
// publiczne. Zachowanie logiki sprawdzają stare runnery (Tests/PulpitTests.swift, Tests/DyktowanieTests.swift).
// Wyniki metod `mutating` najpierw do stałych: makro #expect nie woła ich na zmiennej.
import CoreGraphics
import Foundation
import MOCore
import Testing

@Suite struct PulpitGranicaTests {
  @Test func uchwytPrzytrzymanyWlaczaPulpit() {
    var u = UchwytLogika(strefa: CGRect(x: 0, y: 0, width: 0.1, height: 0.1))
    let dotkniecie = u.dotyk(isDown: true, x: 0.05, y: 0.05, t: 0)
    #expect(dotkniecie == .zatrzymaj)
    #expect(u.czeka)
    let przytrzymanie = u.zegar(t: UCHWYT_TRZYMANIE_MS)
    #expect(przytrzymanie)
    u.zeruj()
    #expect(!u.czeka)
  }

  @Test func trasaIWyborPrzyciskuZPustymInicjatorem() {
    var trasa = TrasaDotyku()
    let cel = trasa.raport(isDown: true, pulpit: false, trafiaPrzycisk: false)
    #expect(cel == .uchwyt)
    var wybor = WyborPrzycisku<Int>()
    wybor.wcisnij(1)
    #expect(wybor.trafia(1) && !wybor.trafia(2))
    let puszczony = wybor.pusc(trafia: true)
    #expect(puszczony == 1)
    #expect(wybor.wcisniety == nil)
  }

  @Test func opisPolaPustyRownyDomyslnym() {
    #expect(OpisPola() == OpisPola(rola: nil, podrola: nil, edytowalne: false, wartoscUstawialna: false, ramka: nil, pid: 0))
    #expect(klasyfikujPole(rola: "AXSecureTextField", podrola: nil, edytowalne: true, wartoscUstawialna: true) == .haslo)
  }

  @Test func wavZNaglowkiemRiff() {
    let d = wav([0, 1, -1])
    #expect(d.count == 44 + 3 * 2)
    #expect(d.prefix(4) == Data("RIFF".utf8))
  }
}
