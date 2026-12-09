// `DockSettingsRead.parse` na wzorcu odpowiedzi prawdziwej usługi (`core/packages/daemon/src/agent-ops/fixtures/
// api-settings.json`, ten sam plik pilnuje test usługi `settings-shape.test.ts`). Jeśli usługa przeniesie pole, pada
// test usługi; jeśli aplikacja zacznie czytać z innego poziomu, pada ten test.
import Foundation
import Testing
@testable import MOCore

@Suite struct DockSettingsReadTests {
  static let fixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()  // apps/macos
    .deletingLastPathComponent().deletingLastPathComponent()                               // korzeń repo
    .appendingPathComponent("core/packages/daemon/src/agent-ops/fixtures/api-settings.json")

  @Test func wzorzecUslugiDajeKazdePole() throws {
    let body = try Data(contentsOf: Self.fixture)
    let r = DockSettingsRead.parse(body)
    #expect(r.terminalAppSend == true)
    #expect(r.dots == .agents)
    #expect(r.rules?.minTurnMs == 45_000)
    #expect(r.rules?.banners == false)
    #expect(r.rules?.awayAfterMs == 600_000)
    #expect(r.glaukaComments == true)
    #expect(r.journal == false)
  }

  /// Dawny błąd: pola tablicy czytane z wierzchu odpowiedzi. Na wierzchu ich nie ma, a sam wierzch nic nie daje.
  @Test func polaTablicyTylkoPodSettings() {
    let top = Data(#"{"ok":true,"terminalAppSend":true,"dotsSource":"agents"}"#.utf8)
    let r = DockSettingsRead.parse(top)
    #expect(r.terminalAppSend == nil)
    #expect(r.dots == nil)
    let nested = Data(#"{"ok":true,"settings":{"terminalAppSend":false,"dotsSource":"projects"}}"#.utf8)
    #expect(DockSettingsRead.parse(nested).terminalAppSend == false)
    #expect(DockSettingsRead.parse(nested).dots == .projects)
    // Brak pola to brak odczytu, nie `off`; liczba zamiast prawdy/fałszu też.
    #expect(DockSettingsRead.parse(Data(#"{"ok":true,"settings":{"terminalAppSend":1}}"#.utf8)).terminalAppSend == nil)
    #expect(DockSettingsRead.parse(Data("nie json".utf8)) == DockSettingsRead())
  }
}
