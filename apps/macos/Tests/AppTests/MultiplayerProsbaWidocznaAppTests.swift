// A request from Multiplayer stays visible on this Mac: the beat of the marks next to the notch (the People owl with
// its number) starts when the Multiplayer add-on is turned on while the app runs, not only at launch; the wiring
// passes every change of the add-on to it; after a wake the inbox is read at once. All on stand-ins: flags in memory,
// a counting keychain, a private notification center; no service, no real keychain, no window.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class NoSecrets: SecretStore, @unchecked Sendable {
  func read(account: String) -> SecretRead { .missing }
  func replace(account: String, label: String, data: Data) -> Bool { false }
  func update(account: String, data: Data) -> Bool { false }
  func delete(account: String) -> Bool { true }
}

@Suite("Multiplayer request visible")
@MainActor
struct MultiplayerProsbaWidocznaAppTests {
  /// The add-on turned on after launch: the beat starts at once (first beat right away), stops when it is turned off,
  /// and does not start twice.
  @Test func bandBeatStartsWhenTheAddOnIsTurnedOnWhileRunning() {
    var on = false
    var beats = 0
    let clock = RightBandClock(isOn: { on }, tick: { beats += 1 })
    clock.sync()
    #expect(!clock.running && beats == 0, "without the add-on there is no beat")
    on = true
    clock.sync()
    #expect(clock.running && beats == 1, "turned on while running: the beat starts without a restart")
    clock.sync()
    #expect(beats == 1, "a second change does not start a second beat")
    on = false
    clock.sync()
    #expect(!clock.running)
  }

  /// The real path of a change in Settings › Plugins: `MultiplayerWiring.pluginChanged` passes every change (on and
  /// off, also before the first gesture) to the beat of the marks.
  @Test func pluginChangeReachesTheBandBeat() {
    var on = false
    var band = 0
    let w = MultiplayerWiring(MultiplayerWiringDeps(
      secrets: NoSecrets(), memory: Mem(), isOn: { on }, detect: { _ in nil }, delivered: { $0([]) }, withdrawAll: {},
      wake: NotificationCenter(), watches: false, band: { band += 1 }))
    w.pluginChanged()
    on = true
    w.pluginChanged()
    on = false
    w.pluginChanged()
    #expect(band == 3)
  }

  /// After a wake the inbox is read at once (questions from before the sleep do not wait for the next beat).
  @Test func wakeReadsTheInboxAtOnce() async throws {
    let mem = Mem()
    mem.set(true, forKey: MultiplayerArming.gestureKey)
    let center = NotificationCenter()
    var reads = 0
    let w = MultiplayerWiring(MultiplayerWiringDeps(
      secrets: NoSecrets(), memory: mem, isOn: { true }, detect: { _ in nil }, delivered: { $0([]) }, withdrawAll: {},
      wake: center, watches: false, wokeInbox: { reads += 1 }))
    w.pluginChanged()
    #expect(reads == 0, "launch does not count as a wake")
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    for _ in 0..<10 where reads == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(reads == 1)
  }

  /// The real app wiring passes the add-on change to the right surface (the one place that owns the beat).
  @Test func appWiringPassesTheChangeToTheRightSurface() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    let src = try String(contentsOf: root.appendingPathComponent("Multiplayer/MultiplayerWiring.swift"), encoding: .utf8)
    #expect(src.contains("band: { RightSurfaceStore.shared.pluginChanged() }"))
  }
}
