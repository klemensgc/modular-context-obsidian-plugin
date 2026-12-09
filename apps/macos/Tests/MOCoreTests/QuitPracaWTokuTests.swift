// Quit: odpowiedzi Glauki w toku (`working` z `/api/health`) liczą się do pracy, którą zamknięcie przerwie.
import Foundation
import Testing
@testable import MOCore

@Suite struct QuitPracaWTokuTests {
  @Test func odpowiedzGlaukiWTokuLiczySieDoPracyPrzyQuit() {
    let h = Data(#"{"ok":true,"pending":0,"mode":"daemon","working":1}"#.utf8)
    let s = BusySnapshot.from(capabilities: Data(#"{"ok":true}"#.utf8), health: h)
    #expect(s.total == 1 && s.tasksRunning == 1, "Quit nie widzi odpowiedzi Glauki: \(s)")
    let both = BusySnapshot.from(capabilities: Data(#"{"ok":true,"tasks":{"available":true,"running":2}}"#.utf8), health: h)
    #expect(both.tasksRunning == 3)
    #expect(BusySnapshot.from(capabilities: nil, health: Data(#"{"ok":true,"working":-2}"#.utf8)).total == 0)
    #expect(BusySnapshot.from(capabilities: nil, health: Data(#"{"ok":true,"working":true}"#.utf8)).total == 0)
    #expect(BusySnapshot.from(capabilities: nil, health: Data(#"{"ok":true}"#.utf8)).total == 0, "starsza usługa bez pola")
  }
}
