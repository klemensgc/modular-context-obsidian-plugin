// Multiplayer in the app wiring with a keychain read that hangs (as while the system keychain window waits for a
// person): launch of a Mac that used Multiplayer before, `remote.hello` of the service child, then quit. The main
// thread keeps serving its queue, nothing reads the keychain twice, and closing does not wait for the read. All on
// stand-ins: a holding keychain, a counting probe, flags in memory; no service, no real keychain.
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

/// How long a stand-in read hangs at most (so a regression fails instead of hanging; headroom for a main queue busy
/// with other tests in a full run). The time limits below are fractions of it.
private let standInHold: TimeInterval = 30
/// A main-thread call runs synchronously, so other tests cannot interrupt it: `standInHold / 10` (3 s).
private let callLimit = standInHold / 10
/// A main-queue block can wait behind other `@MainActor` tests: `standInHold / 3` (10 s).
private let queueLimit = standInHold / 3

private func seconds(_ f: () -> Void) -> TimeInterval {
  let t0 = ProcessInfo.processInfo.systemUptime
  f()
  return ProcessInfo.processInfo.systemUptime - t0
}

/// Keychain stand-in whose reads wait for `release()` (at most `standInHold`).
private final class HoldingSecrets: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var reads = 0
  private var holding = true
  private var hangingNow = 0
  private var finishedReads = 0
  private let gate = DispatchSemaphore(value: 0)
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  var readCount: Int { locked { reads } }
  /// Reads hanging right now (waiting for `release()`).
  var hanging: Int { locked { hangingNow } }
  /// Reads that have returned.
  var finished: Int { locked { finishedReads } }
  func release() { locked { holding = false }; gate.signal() }
  func read(account: String) -> SecretRead {
    let wait = locked { () -> Bool in reads += 1; if holding { hangingNow += 1 }; return holding }
    if wait { _ = gate.wait(timeout: .now() + standInHold); locked { hangingNow -= 1 } }
    return locked { finishedReads += 1; return items[account].map { .found($0) } ?? .missing }
  }
  func replace(account: String, label: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func delete(account: String) -> Bool { locked { items[account] = nil; return true } }
}

@MainActor
private final class Rig {
  let secrets = HoldingSecrets()
  let mem = Mem()
  lazy var wiring = MultiplayerWiring(MultiplayerWiringDeps(
    secrets: secrets, memory: mem, isOn: { true }, detect: { _ in nil },
    delivered: { done in done([]) }, withdrawAll: {}, wake: NotificationCenter(), watches: false))

  init() { mem.d[MultiplayerArming.gestureKey] = true }   // Multiplayer used on this Mac before

  func until(_ limit: TimeInterval = 20, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(limit)
    while Date() < end {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return cond()
  }

  /// A block put on the main queue runs while the keychain read still hangs (checked inside that block) and starts
  /// within `queueLimit` of being queued. The first check is causal: a read on the main thread (or a main thread
  /// waiting for the read to end) would not let the queue run until the stand-in stops hanging. The second one
  /// catches a main thread that waits for the read with a limit shorter than the stand-in's hold.
  func mainQueueRunsWhileReadHangs() async -> Bool {
    let s = secrets
    let t0 = ProcessInfo.processInfo.systemUptime
    let (hangs, at) = await withCheckedContinuation { (k: CheckedContinuation<(Bool, TimeInterval), Never>) in
      DispatchQueue.main.async { k.resume(returning: (s.hanging == 1, ProcessInfo.processInfo.systemUptime)) }
    }
    lastQueue = at - t0
    return hangs && lastQueue < queueLimit
  }
  /// How long the last block from `mainQueueRunsWhileReadHangs` waited (s), for the failure message.
  var lastQueue: TimeInterval = 0
}

@Suite("Multiplayer keychain read in the app wiring")
@MainActor
struct MultiplayerKeychainWiringTests {
  @Test func launchWithHangingKeychainReadKeepsTheMainThreadFreeAndQuitDoesNotWait() async {
    let r = Rig()
    let launch = seconds {
      r.wiring.pluginChanged()        // launch
      r.wiring.helloSent()            // first `remote.hello` of the service child
    }
    // Both calls returned while no read has ended (the stand-in hangs until `release()`), and well before the
    // stand-in's hold: launch did not wait for the read, not even with a time limit.
    #expect(r.secrets.finished == 0, "launch waited for the keychain")
    #expect(launch < callLimit, "launch took \(launch) s while the keychain read hangs")
    #expect(await r.until { r.secrets.readCount >= 1 })
    #expect(r.wiring.controller.awaitingKeychain)
    #expect(await r.mainQueueRunsWhileReadHangs(), "main queue blocked while the keychain read hangs (\(r.lastQueue) s)")
    #expect(!r.wiring.controller.status.enabledOnThisMac)
    // More launch traffic while waiting: no second keychain question.
    r.wiring.helloSent()
    r.wiring.pluginChanged()
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(r.secrets.readCount == 1)
    // Quit while the read still hangs: returns at once, nothing reads afterwards.
    let quit = seconds { r.wiring.close() }
    #expect(r.secrets.hanging == 1 && r.secrets.finished == 0, "quit waited for the keychain read")
    #expect(quit < callLimit, "quit took \(quit) s while the keychain read hangs")
    r.wiring.helloSent()
    r.wiring.pluginChanged()
    r.secrets.release()
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(r.secrets.readCount == 2, "one load reads two accounts; nothing after quit")
  }
}
