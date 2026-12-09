// Wcięcie wersji testowej, trasa kliknięcia: akcja wiersza „Others” (ta sama, którą woła przycisk w widoku) rozwija
// i zwija szufladę w miejscu; widok z filtrami (tryb `.more`) jest nieosiągalny żadną drogą kontrolera.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · Others w miejscu, bez widoku z filtrami")
struct WciecieOthersAppTests {
  @Test func klikOthersRozwijaIZwija() {
    let c = WidgetController()
    let a = c.makeActions()
    #expect(!c.interaction.othersOpen && c.interaction.mode == .lines)
    a.more()
    #expect(c.interaction.othersOpen && c.interaction.mode == .lines)
    a.more()
    #expect(!c.interaction.othersOpen && c.interaction.mode == .lines)
  }

  @Test func widokZFiltramiNieosiagalny() {
    #expect(WidgetController.moreViewEnabled == false)
    let c = WidgetController()
    c.setMode(.more)
    #expect(c.interaction.mode == .lines)
    // „‹ back” i nagłówek rozłożonej linii prowadzą do listy, nie do widoku z filtrami.
    let a = c.makeActions()
    a.back()
    a.openHeader()
    #expect(c.interaction.mode == .lines)
  }
}
