// Zdalny dostęp (dodatek Phone) po odmowie w oknie pęku kluczy: gest (otwarcie panelu, Turn on) pyta pęk jeszcze raz,
// w tle i raz na gest; bez gestu nic nie pyta; Turn on w czasie wiszącego odczytu czeka na wynik zamiast liczyć stan
// sprzed odczytu; rekord już włączony nie jest zapisywany ponownie. Atrapa pęku wstrzymująca odczyt; bez prawdziwego pęku.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Keys: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var log: [Bool] = []
  private var writes = 0
  private var holding = false
  private var answer: SecretRead?
  private let gate = DispatchSemaphore(value: 0)
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  var reads: Int { locked { log.count } }
  var mainThreadReads: Int { locked { log.filter { $0 }.count } }
  var writeCount: Int { locked { writes } }
  func hold() { locked { holding = true } }
  func release() { locked { holding = false }; gate.signal() }
  func answer(_ r: SecretRead?) { locked { answer = r } }
  func seed(_ a: String, _ d: Data) { locked { items[a] = d } }
  func read(account: String) -> SecretRead {
    let wait = locked { () -> Bool in log.append(Thread.isMainThread); return holding }
    if wait { _ = gate.wait(timeout: .now() + 10) }
    return locked { answer ?? items[account].map { .found($0) } ?? .missing }
  }
  func replace(account: String, label: String, data: Data) -> Bool { locked { writes += 1; items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool { locked { writes += 1; items[account] = data; return true } }
  func delete(account: String) -> Bool { locked { writes += 1; items[account] = nil; return true } }
}

private final class Mem: SecretStore {
  var items: [String: Data] = [:]
  func read(account: String) -> SecretRead { items[account].map { .found($0) } ?? .missing }
  func replace(account: String, label: String, data: Data) -> Bool { items[account] = data; return true }
  func update(account: String, data: Data) -> Bool { items[account] = data; return true }
  func delete(account: String) -> Bool { items[account] = nil; return true }
}

private final class NoSink: RemoteFrameSink { func send(_ line: Data) {} }
private final class NoHTTP: RemoteHTTPClient {
  func get(path: String, headers: [String: String], completion: @escaping (Int?, Data) -> Void) { completion(nil, Data()) }
}

@MainActor
private func until(_ limit: TimeInterval = 5, _ cond: () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(limit)
  while Date() < end {
    if cond() { return true }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return cond()
}

@MainActor
private struct Rig {
  let keys = Keys()
  let store: PrefetchedSecretStore
  let gate: RemoteKeychainGate
  let controller: RemoteController

  init() {
    store = PrefetchedSecretStore(keys, accounts: [RemoteVault.account], label: "test.remote.gate")
    gate = RemoteKeychainGate(store, phoneOn: { true })
    controller = RemoteController(vault: RemoteVault(store: store, macName: { "Studio Mac" }), sink: NoSink(), http: NoHTTP())
  }

  /// Zapisany wcześniej rekord (włączony albo nie).
  func seedRecord(enabled: Bool) {
    let mem = Mem()
    let v = RemoteVault(store: mem, macName: { "Studio Mac" })
    _ = v.enable()
    if !enabled { _ = v.disable() }
    keys.seed(RemoteVault.account, mem.items[RemoteVault.account]!)
  }
}

@Suite("Remote access keychain read again after a gesture")
@MainActor
struct RemoteKeychainGateTests {
  @Test func poOdmowieGestPytaRazWTleABezGestuNic() async {
    let r = Rig()
    r.seedRecord(enabled: false)
    r.keys.answer(.unavailable(-128))
    var opened = 0
    r.gate.afterRead { r.controller.reload(); opened += 1 }
    #expect(await until { opened == 1 })
    #expect(r.controller.snapshot.vault == .unreadable)
    // Bez gestu: start dziecka, włączenie dodatku, kolejne odczyty — pęk nie jest pytany ponownie.
    for _ in 0..<5 { r.gate.afterRead {} }
    #expect(r.keys.reads == 1)
    // Gest (ponowne otwarcie panelu) po odpowiedzi „Allow”: jeden świeży odczyt w tle.
    r.keys.answer(nil)
    r.gate.afterGesture { r.controller.reload(); opened += 1 }
    r.gate.afterGesture { opened += 1 }   // drugi gest w czasie odczytu nie pyta drugi raz
    #expect(await until { opened == 3 })
    #expect(r.keys.reads == 2 && r.keys.mainThreadReads == 0)
    #expect(r.controller.snapshot.vault.record != nil, "po ponowieniu rekord czytelny bez Resetu")
    // Czytelny wynik: następny gest nie pyta pęku.
    r.gate.afterGesture { opened += 1 }
    #expect(await until { opened == 4 })
    #expect(r.keys.reads == 2)
  }

  @Test func turnOnWCzasieOdczytuCzekaNaWynik() async {
    let r = Rig()
    r.seedRecord(enabled: false)
    r.keys.hold()
    r.gate.afterRead { r.controller.reload() }
    #expect(await until { r.keys.reads == 1 })
    // Turn on, gdy okno pęku czeka: nic nie jest liczone ze stanu sprzed odczytu ani zapisywane.
    r.gate.setEnabled(true, controller: r.controller)
    #expect(r.keys.writeCount == 0)
    #expect(r.controller.snapshot.vault != .unreadable, "Turn on policzył stan z odczytu, który jeszcze trwa")
    r.keys.release()
    #expect(await until { r.controller.snapshot.vault.enabled })
    #expect(r.keys.writeCount == 1 && r.keys.mainThreadReads == 0)
    // Rekord już włączony: drugie Turn on (np. z nieaktualnego widoku) nie zapisuje go ponownie.
    var done = false
    r.gate.setEnabled(true, controller: r.controller)
    r.gate.afterRead { done = true }
    #expect(await until { done })
    #expect(r.keys.writeCount == 1)
  }
}
