// Keychain read ahead off the main thread for stores that read synchronously on it (telemetry): one background read
// per app run, nothing touches the keychain on the main thread before or after it, a hanging read leaves the main
// queue free, a denial is kept for the run (no new question by itself), and writes land in the keychain and in memory.
// All on a holding stand-in; no real keychain.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

/// How long a stand-in read hangs at most (so a regression fails instead of hanging; headroom for a main queue busy
/// with other tests). The time limits below are fractions of it.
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

private final class Holding: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var log: [(String, Bool)] = []
  private var holding = false
  private var hangingNow = 0
  private var finishedReads = 0
  private var answer: SecretRead?
  private let gate = DispatchSemaphore(value: 0)
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  var reads: Int { locked { log.count } }
  /// Reads hanging right now (waiting for `release()`).
  var hanging: Int { locked { hangingNow } }
  /// Reads that have returned.
  var finished: Int { locked { finishedReads } }
  var mainThreadReads: Int { locked { log.filter { $0.1 }.count } }
  func hold() { locked { holding = true } }
  func release() { locked { holding = false }; gate.signal() }
  func deny(_ st: Int32) { locked { answer = .unavailable(st) } }
  func seed(_ a: String, _ d: Data) { locked { items[a] = d } }
  func read(account: String) -> SecretRead {
    let wait = locked { () -> Bool in log.append((account, Thread.isMainThread)); if holding { hangingNow += 1 }; return holding }
    if wait { _ = gate.wait(timeout: .now() + standInHold); locked { hangingNow -= 1 } }
    return locked { finishedReads += 1; return answer ?? items[account].map { .found($0) } ?? .missing }
  }
  func replace(account: String, label: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func delete(account: String) -> Bool { locked { items[account] = nil; return true } }
}

/// A block put on the main queue runs while the stand-in read still hangs (`cond` is checked inside that block);
/// also returns how long the block waited (s), checked against `queueLimit`. The first check is causal: a read on the
/// main thread (or a main thread waiting for the read to end) would not let the queue run until the stand-in stops
/// hanging. The time catches a main thread that waits for the read with a limit shorter than the stand-in's hold.
@MainActor
private func mainQueueRuns(while cond: @escaping () -> Bool) async -> (Bool, TimeInterval) {
  let t0 = ProcessInfo.processInfo.systemUptime
  return await withCheckedContinuation { (k: CheckedContinuation<(Bool, TimeInterval), Never>) in
    DispatchQueue.main.async { k.resume(returning: (cond(), ProcessInfo.processInfo.systemUptime - t0)) }
  }
}

@MainActor
private func until(_ limit: TimeInterval = 20, _ cond: () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(limit)
  while Date() < end {
    if cond() { return true }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return cond()
}

@Suite("Keychain read ahead off the main thread")
@MainActor
struct PrefetchedSecretStoreTests {
  let a = TelemetryVault.switchAccount, b = TelemetryVault.sealAccount

  @Test func hangingReadLeavesTheMainThreadFreeAndAsksOnce() async {
    let inner = Holding()
    inner.seed(a, Data("on".utf8))
    inner.hold()
    let s = PrefetchedSecretStore(inner, accounts: [a, b], label: "test.prefetch")
    // Before the read: no keychain access on the main thread, the account counts as unreadable (off).
    #expect(s.read(account: a) == .unavailable(PrefetchedSecretStore.notYet))
    var done = 0
    let call = seconds {
      s.prefetch { done += 1 }
      s.prefetch { done += 1 }
    }
    // `prefetch` returned while no read has ended (the stand-in hangs until `release()`), and well before the
    // stand-in's hold: it did not wait for the read, not even with a time limit.
    #expect(inner.finished == 0, "prefetch waited for the keychain")
    #expect(call < callLimit, "prefetch took \(call) s while the read hangs")
    #expect(await until { inner.reads >= 1 })
    let (hangs, waited) = await mainQueueRuns(while: { inner.hanging == 1 })
    #expect(hangs && waited < queueLimit, "main queue blocked while the read hangs (\(waited) s)")
    s.prefetch { done += 1 }
    #expect(done == 0 && inner.reads == 1, "one question at a time")
    inner.release()
    #expect(await until { done == 3 })
    #expect(s.read(account: a) == .found(Data("on".utf8)) && s.read(account: b) == .missing)
    #expect(inner.reads == 2 && inner.mainThreadReads == 0)
    // Later child starts: no new keychain question.
    s.prefetch { done += 1 }
    #expect(done == 4 && inner.reads == 2)
  }

  @Test func denialStaysForTheRunWithoutAskingAgain() async {
    let inner = Holding()
    inner.deny(-128)
    let s = PrefetchedSecretStore(inner, accounts: [a, b], label: "test.prefetch")
    var done = false
    s.prefetch { done = true }
    #expect(await until { done })
    #expect(s.read(account: a) == .unavailable(-128))
    for _ in 0..<3 { s.prefetch {} }
    _ = s.read(account: a)
    #expect(inner.reads == 2 && inner.mainThreadReads == 0)
    #expect(TelemetryVault(store: s).load() == .unreadable, "unreadable switch: nothing is collected")
  }

  @Test func writesLandInTheKeychainAndInMemoryAndBeatAnOlderRead() async {
    let inner = Holding()
    inner.hold()
    let s = PrefetchedSecretStore(inner, accounts: [a, b], label: "test.prefetch")
    var done = false
    s.prefetch { done = true }
    #expect(await until { inner.reads >= 1 })
    // A write while the read hangs: the older read result must not undo it.
    #expect(s.replace(account: a, label: "l", data: Data("off".utf8)))
    inner.release()
    #expect(await until { done })
    #expect(s.read(account: a) == .found(Data("off".utf8)))
    #expect(s.delete(account: b) && s.read(account: b) == .missing)
    #expect(inner.mainThreadReads == 0)
  }
}

@Suite("Telemetry switch writes wait for the background keychain read")
@MainActor
struct TelemetryWriteOrderTests {
  let a = TelemetryVault.switchAccount, b = TelemetryVault.sealAccount

  @Test func gestureBeforeTheReadKeepsTheRealEntry() async {
    let inner = Holding()
    let real = TelemetrySwitchRecord(enabled: true, noticeShown: true, noticeVersion: TelemetrySchema.noticeVersion)
    inner.seed(a, try! JSONEncoder().encode(real))
    inner.hold()
    let s = PrefetchedSecretStore(inner, accounts: [a, b], label: "test.prefetch")
    let v = TelemetryVault(store: s, ready: { s.loaded })
    var done = false
    s.prefetch { done = true }
    #expect(await until { inner.reads >= 1 })
    // Before the read ends: switch gesture, notice shown, an off seen — none of them writes a default record.
    #expect(!v.setEnabledByGesture(false))
    #expect(!v.markNoticeShown())
    #expect(!v.recordOff())
    _ = v.adoptInstallerChoice(TelemetryFileState(off: true, enabledTrue: false, noticeShown: nil, noticeVersion: nil))
    inner.release()
    #expect(await until { done })
    #expect(v.load() == .record(real), "a write before the read replaced the real entry")
    // After the read the same gesture writes, keeping what the entry knew.
    #expect(v.setEnabledByGesture(false))
    #expect(v.load() == .record(TelemetrySwitchRecord(enabled: false, noticeShown: true, noticeVersion: real.noticeVersion)))
    #expect(inner.mainThreadReads == 0)
  }
}
