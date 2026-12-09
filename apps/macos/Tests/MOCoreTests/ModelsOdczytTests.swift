// Settings › models: udany odczyt zdejmuje zdanie o braku odpowiedzi; awaria po udanym odczycie oznacza dane godziną
// ostatniego udanego odczytu; zdanie o nieudanym zapisie zostaje.
import Foundation
import Testing
@testable import MOCore

private func modelsBody(day: Int) -> Data {
  try! JSONSerialization.data(withJSONObject: ["ok": true, "models": ["conversation": ["model": "sonnet", "effort": "medium"],
    "reading": ["model": "sonnet", "effort": "low"]], "calls": ["hour": 1, "day": day], "claude": true])
}

@Suite struct ModelsOdczytTests {
  @Test func modelsSukcesPoBrakuOdpowiedziZdejmujeZdanie() {
    var p = ModelsPane()
    p.readFailed()
    #expect(p.failure == "The background service did not answer.")
    p.loaded(ModelsSnapshot.decode(modelsBody(day: 5)))
    #expect(p.snapshot?.calls?.day == 5)
    #expect(p.failure == nil, "stary błąd odczytu po udanym odczycie: \(p.failure ?? "-")")
    #expect(p.staleNotice == nil)
  }

  @Test func modelsAwariaPoSukcesieOznaczaDaneGodzina() {
    var p = ModelsPane()
    p.timeZone = TimeZone(identifier: "UTC")!
    let at = Date(timeIntervalSince1970: 1_767_225_600 + 14 * 3600 + 2 * 60)   // 14:02 UTC
    p.loaded(ModelsSnapshot.decode(modelsBody(day: 5)), at: at)
    #expect(p.staleNotice == nil)
    p.readFailed()
    #expect(p.failure == nil, "z danymi bez zdania „did not answer”")
    #expect(p.staleNotice == "Showing values from 14:02. The background service is not answering.", "\(p.staleNotice ?? "-")")
    p.loaded(ModelsSnapshot.decode(modelsBody(day: 6)), at: at.addingTimeInterval(60))
    #expect(p.staleNotice == nil && p.snapshot?.calls?.day == 6)
  }

  @Test func modelsBladZapisuZostajePoOdczycie() {
    var p = ModelsPane()
    p.loaded(ModelsSnapshot.decode(modelsBody(day: 5)))
    p.saved(nil, ok: false)
    let f = p.failure
    p.loaded(ModelsSnapshot.decode(modelsBody(day: 5)))
    #expect(f != nil && p.failure == f, "udany odczyt zdjął zdanie o nieudanym zapisie")
  }

}
