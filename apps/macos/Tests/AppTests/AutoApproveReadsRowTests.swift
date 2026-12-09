// Settings › Agents: the "Approve file reads automatically" switch. Off by default; a click on the row goes the real
// way (`SettingsItem.tap`, as the window does) and hands the new value to the service settings writer.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Writes { var values: [Bool] = [] }

@Test func autoApproveReadsRowIsAnOffSwitchThatAClickTurnsOn() {
  let w = Writes()
  let off = AutoApproveReadsRow.item(on: false) { w.values.append($0) }
  #expect(off.id == "autoApproveReads")
  #expect(off.label == "Approve file reads automatically")
  #expect(off.on == false)
  off.tap(SettingsActions())
  #expect(w.values == [true])

  let on = AutoApproveReadsRow.item(on: true) { w.values.append($0) }
  #expect(on.on == true)
  on.tap(SettingsActions())
  #expect(w.values == [true, false])
}

@Test func autoApproveReadsRowHelpNamesWhatIsNeverApproved() {
  let help = AutoApproveReadsRow.item(on: false) { _ in }.help.map(\.text).joined(separator: " ")
  for word in ["inside the session's project", "Never shell commands", "MCP tools", "keys and passwords"] {
    #expect(help.contains(word), "\(word)")
  }
}
