// Settings › Notch (okno klasyczne): zdanie pod wierszem przypiętych mówi, po której stronie kamery stoją przypięci,
// zgodnie z aktualnym układem stron (`WidgetSides`): przypięci stoją po stronie śledzonych.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@Suite("Settings › Notch · strona przypiętych w zdaniu")
struct NotchPinnedSideTests {
  private func sentence(_ sides: WidgetSides) -> String? {
    var s = SettingsState()
    s.classic = true
    s.customize = CustomizePaneState(available: true, setting: .agents, sides: sides, projects: [], followed: 0)
    var n = NotificationsPaneState(rules: nil, reachable: true)
    n.focusNames = ["Nora", "Sam"]
    s.notifications = n
    return SettingsRows.notch(s, SettingsActions()).items.first { $0.id == "following" }?.help.first?.text
  }

  @Test(arguments: WidgetSides.allCases)
  func zdanieZgodneZeStronami(_ sides: WidgetSides) throws {
    let t = try #require(sentence(sides))
    let side = sides.followSide == .left ? "left" : "right"
    let other = side == "left" ? "right" : "left"
    #expect(t.hasPrefix("Nora, Sam."))
    #expect(t.contains("sit \(side) of the camera"))
    #expect(!t.contains(other))
  }

  @Test func domyslnieZPrawej() throws {
    #expect(try #require(sentence(.default)).contains("right of the camera"))
  }
}
