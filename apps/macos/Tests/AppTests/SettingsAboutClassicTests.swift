// Settings › About in the classic window: rows like the other pages, and a click on the reports switch goes the real
// way (page opened through the controller, the row model the window draws, the view's click, the controller's About
// action) to the consent gesture. Telemetry state and gesture are stand-ins; nothing reads the keychain or the service.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemFlags: FlagStorage {
  /// Multiplayer is on by default; these tests keep it off so the window never builds the app's Multiplayer panel,
  /// which reads the real keychain.
  var d: [String: Any] = ["experimental.multiplayer": false]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private func tempStore() -> WidgetSettingsStore {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-about-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
}

private final class Gestures { var values: [Bool] = [] }

@MainActor private func controller(_ g: Gestures, enabled: Bool) -> SettingsController {
  let store = tempStore()
  let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
  c.telemetryInput = {
    TelemetryAboutInput(status: TelemetryServiceStatus(active: true, installId: "3f9a61d2-7b4e-4c19-a0d5-88e2f6b1c21e"),
                        vault: .record(TelemetrySwitchRecord(enabled: enabled, noticeShown: true,
                                                             noticeVersion: TelemetrySchema.noticeVersion)))
  }
  c.telemetryGesture = { g.values.append($0) }
  return c
}

@MainActor @Test func aboutReportsSwitchClickGoesToTheConsentGesture() throws {
  let g = Gestures()
  let c = controller(g, enabled: true)
  c.actions.selectPage(.about)
  #expect(c.state.page == .about && c.state.shown == [.about])
  let row = try #require(c.state.aboutClassic?.row(.reports))
  guard case let .toggle(on, action) = row.control else { Issue.record("no switch: \(row.control)"); return }
  #expect(on)
  AboutClassicView.click(action, c.actions.about)
  #expect(g.values == [false])

  // Off: the same switch turns reports on, again only through the gesture.
  let off = controller(g, enabled: false)
  off.actions.selectPage(.about)
  let r2 = try #require(off.state.aboutClassic?.row(.reports))
  guard case let .toggle(on2, a2) = r2.control else { Issue.record("no switch: \(r2.control)"); return }
  #expect(!on2)
  AboutClassicView.click(a2, off.actions.about)
  #expect(g.values == [false, true])
}

@MainActor @Test func aboutPageHasEveryFunctionAsARow() throws {
  let g = Gestures()
  let c = controller(g, enabled: true)
  c.actions.selectPage(.about)
  let m = try #require(c.state.aboutClassic)
  #expect(m.rows.first?.id == "version")
  #expect(m.row(.reports) != nil && m.row(.installId) != nil && m.row(.report) != nil)
  #expect(m.row(.installId)?.buttons.map(\.word) == ["Copy", "Reset…"])
  // Two clicks to reset the ID: "Reset…" arms, then "Reset ID" and "Cancel" stand in the row.
  AboutClassicView.click(.armReset, c.actions.about)
  #expect(c.state.aboutClassic?.row(.installId)?.buttons.map(\.action) == [.confirmReset, .cancelReset])
  AboutClassicView.click(.cancelReset, c.actions.about)
  #expect(c.state.aboutClassic?.row(.installId)?.buttons.map(\.action) == [.copyId, .armReset])
}
