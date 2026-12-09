// Settings › Notch: gdy usługa agentów nie działa, na górze strony stoi wiersz „agents service” z przyciskiem
// „Restart” (ta sama akcja co na Notifications); gdy działa, wiersza nie ma.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@Suite("Settings › Notch · wiersz usługi z Restart")
struct NotchServiceRowTests {
  private func state(reachable: Bool) -> SettingsState {
    var s = SettingsState()
    s.classic = true
    s.customize = CustomizePaneState(available: reachable, setting: .agents, sides: .default, projects: [], followed: 0)
    s.notifications = NotificationsPaneState(rules: nil, reachable: reachable)
    return s
  }

  @Test func restartTylkoGdyUslugaNieDziala() {
    var restarts = 0
    var a = SettingsActions()
    a.notifications.restartService = { restarts += 1 }
    #expect(!SettingsRows.notch(state(reachable: true), a).items.contains { $0.id == "service" })
    let rows = SettingsRows.notch(state(reachable: false), a).items
    let row = rows.first { $0.id == "service" }
    #expect(rows.first?.id == "service" && row?.value == "not running")
    row?.run?.run()
    #expect(restarts == 1)
  }
}
