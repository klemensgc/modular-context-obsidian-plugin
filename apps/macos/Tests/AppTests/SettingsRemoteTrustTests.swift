// Settings › remote access: lowering the protection of the phone page takes the same gesture as raising trust.
// "Private network only" turns off and "sign-in locked" unlocks only with ⌘↵ or a click on the word in the key line,
// never with a bare space, a bare Enter or a second click on the row. Keys go the real way: an `NSEvent` from the key
// code, `SettingsKey(NSEvent)`, then `SettingsKeys.route`, as the window does.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private func record(tailnetOnly: Bool, locked: Bool) -> RemoteRecord {
  var r = RemoteRecord.fresh(macName: "Test Mac")
  r.enabled = true
  r.tailnetOnly = tailnetOnly
  if locked { r.account.lock = RemoteLock(at: 1, reason: "too-many-failures") }
  return r
}

private final class Calls {
  var tailnet: [Bool] = []
  var unlocks = 0
}

private func setUp(tailnetOnly: Bool = true, locked: Bool = true, row: String) -> (SettingsState, SettingsActions, Calls) {
  let calls = Calls()
  var a = SettingsActions()
  a.remote.setTailnetOnly = { calls.tailnet.append($0) }
  a.remote.unlock = { calls.unlocks += 1 }
  var s = SettingsState()
  s.section = .remote
  s.screen = .section
  s.remote = RemotePaneInput(vault: .record(record(tailnetOnly: tailnetOnly, locked: locked)), now: 0)
  s.rowId = row
  return (s, a, calls)
}

/// A key as the window gets it: key down with the key code (49 space, 36 Return) and modifiers.
private func key(_ code: UInt16, _ chars: String, command: Bool = false) -> SettingsKey {
  let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [], timestamp: 0,
                           windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                           isARepeat: false, keyCode: code)!
  return SettingsKey(e)!
}

private func press(_ k: SettingsKey, _ s: SettingsState, _ a: SettingsActions) {
  _ = SettingsKeys.route(k, editingText: false, state: s, actions: a)
}

private func item(_ id: String, _ s: SettingsState, _ a: SettingsActions) -> SettingsItem? {
  SettingsRows.remote(s, a).items.first { $0.id == id }
}

@Suite struct SettingsRemoteTrustTests {
  @Test func bareSpaceEnterAndSecondClickDoNotTurnOffPrivateNetworkOnly() throws {
    let (s, a, calls) = setUp(row: "tailnet")
    press(key(49, " "), s, a)
    press(key(36, "\r"), s, a)
    let it = try #require(item("tailnet", s, a))
    it.tap(a)
    #expect(calls.tailnet.isEmpty, "bare gestures changed private network only: \(calls.tailnet)")
    let words = it.keys(editing: false, recording: false).map { "\($0.key) \($0.word)" }
    #expect(!words.contains("space turn off"), "key line still offers space: \(words)")
    #expect(words.contains("⌘↵ turn off"), "key line has no ⌘↵: \(words)")
    #expect(it.help.contains { $0.text == SettingsRows.tailnetOffEffect }, "the effect is not shown before ⌘↵")
  }

  @Test func commandEnterTurnsOffPrivateNetworkOnly() {
    let (s, a, calls) = setUp(row: "tailnet")
    press(key(36, "\r", command: true), s, a)
    #expect(calls.tailnet == [false])
  }

  @Test func clickOnTheWordInTheKeyLineTurnsItOff() throws {
    let (s, a, calls) = setUp(row: "tailnet")
    // The key line runs `runTrust()` for the "⌘↵" position (SettingsRowsView.keyLine).
    try #require(item("tailnet", s, a)).runTrust()
    #expect(calls.tailnet == [false])
  }

  @Test func turningProtectionOnStaysOnTheSpaceBar() {
    let (s, a, calls) = setUp(tailnetOnly: false, row: "tailnet")
    press(key(49, " "), s, a)
    #expect(calls.tailnet == [true])
  }

  @Test func bareEnterAndSecondClickDoNotUnlock() throws {
    let (s, a, calls) = setUp(row: "lock")
    press(key(36, "\r"), s, a)
    press(key(49, " "), s, a)
    let it = try #require(item("lock", s, a))
    it.tap(a)
    #expect(calls.unlocks == 0, "a bare gesture lifted the sign-in lock")
    let words = it.keys(editing: false, recording: false).map { "\($0.key) \($0.word)" }
    #expect(!words.contains("↵ unlock"), "key line still offers Enter: \(words)")
    #expect(words.contains("⌘↵ unlock"), "key line has no ⌘↵: \(words)")
    #expect(it.help.contains { $0.text == SettingsRows.unlockEffect }, "the effect is not shown before ⌘↵")
  }

  @Test func commandEnterUnlocks() {
    let (s, a, calls) = setUp(row: "lock")
    press(key(36, "\r", command: true), s, a)
    #expect(calls.unlocks == 1)
  }
}
