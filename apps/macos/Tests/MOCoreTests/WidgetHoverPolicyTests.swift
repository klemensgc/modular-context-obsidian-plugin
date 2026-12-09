import CoreGraphics
import Testing
@testable import MOCore

@Suite struct WidgetHoverPolicyTests {
  @Test func przesuniecieUkladuPodNieruchomaMyszaNieWybieraKolejnegoAgenta() {
    var gate = WidgetHoverIntent()
    let p = CGPoint(x: 40, y: 110)
    let first = gate.moved(to: p)
    let stationary = gate.moved(to: p)
    let noise = gate.moved(to: CGPoint(x: 40.3, y: 110.2))
    let intentional = gate.moved(to: CGPoint(x: 42, y: 111))
    let outside = gate.moved(to: nil)
    let reentered = gate.moved(to: p)
    #expect([first, stationary, noise, intentional, outside, reentered] == [true, false, false, true, false, true])
  }

  @Test func nowaKartaCzekaNaKoniecRuchuPoprzedniej() {
    var gate = WidgetHoverIntent()
    gate.switched(now: 100, duration: 300)
    #expect(gate.deadline(now: 150, delay: 110) == 400)
    #expect(gate.deadline(now: 450, delay: 110) == 560)
    gate.reset()
    #expect(gate.deadline(now: 0, delay: 110) == 110)
  }

  @Test func kartaNieJestNaglowkiemARemisJestDeterministyczny() {
    let headers = ["b": CGRect(x: 0, y: 70, width: 300, height: 34),
                   "a": CGRect(x: 0, y: 70, width: 300, height: 34)]
    #expect(WidgetHoverIntent.hit(point: CGPoint(x: 10, y: 80), headers: headers, preferred: nil) == "a")
    #expect(WidgetHoverIntent.hit(point: CGPoint(x: 10, y: 80), headers: headers, preferred: "b") == "b")
    #expect(WidgetHoverIntent.hit(point: CGPoint(x: 10, y: 130), headers: headers, preferred: nil) == nil)
  }


}
