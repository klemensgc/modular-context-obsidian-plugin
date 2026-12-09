// Quiet start of Multiplayer: with the plugin on by default, a Mac where nobody has made a Multiplayer gesture yet
// runs no Tailscale probe, reads no keychain item and no delivered notification at launch or after wake. The first
// gesture in the panel (Turn on), an earlier gesture remembered outside the keychain, or opening the Multiplayer page
// in Settings starts everything as before. All on stand-ins: counting keychain, counting probe, counting
// notification reader, a private notification center and flags in memory; no service, no real keychain.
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

/// Keychain stand-in that counts every call (each read could show a keychain prompt). Locked: the wiring reads the
/// keychain on its own background queue, while gestures write on the main thread.
private final class CountingSecrets: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var _items: [String: Data] = [:]
  private var _calls = 0
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  var items: [String: Data] {
    get { locked { _items } }
    set { locked { _items = newValue } }
  }
  var calls: Int { locked { _calls } }
  func read(account: String) -> SecretRead { locked { _calls += 1; return _items[account].map { .found($0) } ?? .missing } }
  func replace(account: String, label: String, data: Data) -> Bool { locked { _calls += 1; _items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool { locked { _calls += 1; _items[account] = data; return true } }
  func delete(account: String) -> Bool { locked { _calls += 1; _items[account] = nil; return true } }
}

/// Probe counter shared with the background queue the probe runs on.
private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func bump() { lock.lock(); n += 1; lock.unlock() }
  var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

@MainActor
private final class Rig {
  let secrets = CountingSecrets()
  let mem = Mem()
  let probes = Counter()
  var delivered = 0
  let center = NotificationCenter()
  var on = true
  lazy var wiring: MultiplayerWiring = {
    let probes = self.probes
    return MultiplayerWiring(MultiplayerWiringDeps(
      secrets: secrets, memory: mem, isOn: { [unowned self] in self.on },
      detect: { _ in probes.bump(); return nil },
      delivered: { [unowned self] done in self.delivered += 1; done([]) }, withdrawAll: {},
      wake: center, watches: false))
  }()

  /// Launch as the app does it: plugin wiring, then the first `remote.hello` of the service child, then a wake.
  func launchAndWake() async throws {
    wiring.pluginChanged()
    wiring.helloSent()
    wiring.controller.refresh()
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    try await settle()
  }

  func settle() async throws {
    for _ in 0..<20 { try await Task.sleep(nanoseconds: 20_000_000) }
  }
}

@Suite("Multiplayer quiet start")
@MainActor
struct MultiplayerQuietStartTests {
  @Test func freshInstallTouchesNothingAtLaunchAndWake() async throws {
    let r = Rig()
    try await r.launchAndWake()
    #expect(r.probes.value == 0, "no `tailscale status --json` before the first gesture")
    #expect(r.secrets.calls == 0, "no keychain read before the first gesture")
    #expect(r.delivered == 0, "no read of delivered notifications before the first gesture")
    #expect(!r.wiring.tailscaleKnownMissing, "no probe result yet: People shows its usual state")
    // A second launch of the same Mac is just as quiet.
    r.wiring.pluginChanged()
    try await r.settle()
    #expect(r.probes.value == 0 && r.secrets.calls == 0 && r.delivered == 0)
  }

  @Test func firstGestureStartsEverythingAndStaysForNextLaunch() async throws {
    let r = Rig()
    try await r.launchAndWake()
    let panel = r.wiring.makePanel(port: { 9 }, serviceTooOld: false)
    let beforeTurnOn = r.secrets.calls
    panel.perform(.turnOn)
    try await r.settle()
    #expect(r.secrets.calls > beforeTurnOn, "Turn on writes the switch")
    #expect(r.wiring.controller.vaultState.switchedOn, "the waiting hello reached the controller before the switch")
    #expect(r.probes.value == 1)
    #expect(r.delivered == 1)
    #expect(r.wiring.tailscaleKnownMissing, "the probe finished with no Tailscale")
    r.center.post(name: NSWorkspace.didWakeNotification, object: nil)
    try await r.settle()
    #expect(r.probes.value == 2, "after the gesture a wake probes again, as before")
    #expect(r.mem.d[MultiplayerArming.gestureKey] as? Bool == true)

    // Next launch on the same Mac (same memory and keychain): works as today without a new gesture.
    let next = Rig()
    next.mem.d = r.mem.d
    next.secrets.items = r.secrets.items
    try await next.launchAndWake()
    #expect(next.probes.value >= 1 && next.delivered == 1 && next.secrets.calls > 0)
    #expect(next.wiring.controller.status.vault.switchedOn)
  }

  @Test func earlierUseOutsideTheKeychainCountsAsAGesture() async throws {
    for (key, value) in [(MultiplayerPeopleLook.metalKey, ["p1": "patina"]) as (String, Any),
                         (Flags.Key.multiplayer.rawValue, true)] {
      let r = Rig()
      r.mem.d[key] = value
      try await r.launchAndWake()
      #expect(r.probes.value >= 1 && r.delivered == 1 && r.secrets.calls > 0, "\(key)")
    }
  }

  @Test func multiplayerPageInSettingsStartsTheRunAndRemembersAnEarlierSwitch() async throws {
    // A switch saved by an earlier version, with no trace outside the keychain.
    let seed = Rig()
    let p = seed.wiring.makePanel(port: { 9 }, serviceTooOld: false)
    p.perform(.turnOn)
    let r = Rig()
    r.secrets.items = seed.secrets.items
    try await r.launchAndWake()
    #expect(r.secrets.calls == 0 && r.probes.value == 0)
    r.wiring.probe()   // Settings › Multiplayer opened
    try await r.settle()
    #expect(r.probes.value == 1 && r.secrets.calls > 0)
    #expect(r.mem.d[MultiplayerArming.gestureKey] as? Bool == true, "the saved switch is the earlier gesture")
  }

  @Test func pluginOffStaysQuietEvenAfterAGesture() async throws {
    let r = Rig()
    r.on = false
    r.mem.d[MultiplayerArming.gestureKey] = true
    try await r.launchAndWake()
    #expect(r.probes.value == 0 && r.secrets.calls == 0 && r.delivered == 0)
  }

  @Test func onlyTheNamedGesturesEndTheQuietStart() {
    for a in [MPAction.turnOn, .invite, .invitePerson, .accept("p"), .confirmPair("p"), .confirmKey("p")] {
      #expect(MultiplayerPanel.isGesture(a), "\(a)")
    }
    for a in [MPAction.copyCommand, .checkAgain, .tryAgain, .turnOff, .move(1), .cancel] {
      #expect(!MultiplayerPanel.isGesture(a), "\(a)")
    }
  }
}
