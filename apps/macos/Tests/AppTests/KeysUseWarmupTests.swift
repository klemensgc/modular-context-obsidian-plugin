// Ramka `keys.use`: wartość klucza API czytana poza wątkiem głównym (`KeysUseWarmup` + `WarmKeyStore`), jedno pytanie
// naraz, raz na przebieg, odmowa bez ponawiania, bez przełącznika w atrybucie żadnego odczytu wartości; sejf na wątku
// głównym bierze potem wynik z pamięci. Atrapa pęku wstrzymująca odczyt; bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

/// Najdłuższe wiszenie odczytu atrapy (żeby błąd nie zawiesił testów; zapas wobec chwilowo zajętej kolejki głównej
/// w pełnym przebiegu). Progi czasu niżej to ułamki tej wartości.
private let standInHold: TimeInterval = 30
/// Wywołanie na wątku głównym biegnie synchronicznie, inne testy go nie przerwą: `standInHold / 10` (3 s).
private let callLimit = standInHold / 10
/// Blok na kolejce głównej może czekać za innymi testami `@MainActor`: `standInHold / 3` (10 s).
private let queueLimit = standInHold / 3

private func seconds(_ f: () -> Void) -> TimeInterval {
  let t0 = ProcessInfo.processInfo.systemUptime
  f()
  return ProcessInfo.processInfo.systemUptime - t0
}

private final class Keys: KeyAttributeStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var metas: [String: Data] = [:]
  private var log: [Bool] = []
  private var holding = false
  private var hangingNow = 0
  private var answer: SecretRead?
  private let gate = DispatchSemaphore(value: 0)
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  var reads: Int { locked { log.count } }
  /// Odczyty, które teraz wiszą (czekają na `release()`).
  var hanging: Int { locked { hangingNow } }
  var mainThreadReads: Int { locked { log.filter { $0 }.count } }
  func resetCounts() { locked { log = [] } }
  func hold() { locked { holding = true } }
  func release() { locked { holding = false }; gate.signal() }
  func answer(_ r: SecretRead?) { locked { answer = r } }
  func read(account: String) -> SecretRead {
    let wait = locked { () -> Bool in log.append(Thread.isMainThread); if holding { hangingNow += 1 }; return holding }
    if wait { _ = gate.wait(timeout: .now() + standInHold); locked { hangingNow -= 1 } }
    return locked { answer ?? items[account].map { .found($0) } ?? .missing }
  }
  func presence(account: String) -> SecretPresence { locked { items[account] == nil ? .missing : .present(meta: metas[account]) } }
  func writeMeta(account: String, meta: Data) -> Bool { locked { metas[account] = meta; return true } }
  func replace(account: String, label: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func delete(account: String) -> Bool { locked { items[account] = nil; metas[account] = nil; return true } }
}

private let sample = "sk_" + String(repeating: "c3d4", count: 12)

/// Blok wrzucony na kolejkę główną wykonuje się, gdy odczyt atrapy nadal wisi (`cond` sprawdzane w tym bloku); zwraca
/// też, ile blok czekał (s), do porównania z `queueLimit`. Pierwsze sprawdzenie jest przyczynowe: odczyt na wątku
/// głównym (albo wątek główny czekający na koniec odczytu) nie dałby kolejce ruszyć, dopóki atrapa wisi. Czas łapie
/// wątek główny, który czeka na odczyt z limitem krótszym niż bezpiecznik atrapy.
@MainActor
private func mainQueueRuns(while cond: @escaping () -> Bool) async -> (Bool, TimeInterval) {
  let t0 = ProcessInfo.processInfo.systemUptime
  return await withCheckedContinuation { (c: CheckedContinuation<(Bool, TimeInterval), Never>) in
    DispatchQueue.main.async { c.resume(returning: (cond(), ProcessInfo.processInfo.systemUptime - t0)) }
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

/// Klucz zapisany wcześniej (osobny przebieg aplikacji), z przełącznikiem superagenta albo bez.
private func saved(superagent: Bool) -> Keys {
  let k = Keys()
  let v = KeyVault(store: k)
  _ = v.save(.elevenlabs, key: sample)
  if superagent { _ = v.setSuperagent(.elevenlabs, true) }
  k.resetCounts()
  return k
}

@Suite("keys.use reads the key off the main thread")
@MainActor
struct KeysUseWarmupTests {
  @Test func wartoscCzytanaWTleRazASejfBierzeJaZPamieci() async {
    let k = saved(superagent: true)
    k.hold()
    let store = WarmKeyStore(k)
    let warm = KeysUseWarmup(store: store)
    let vault = KeyVault(store: store)
    var done = 0
    let call = seconds {
      warm.warm(.elevenlabs) { done += 1 }
      warm.warm(.elevenlabs) { done += 1 }   // druga ramka w czasie odczytu: bez drugiego pytania
    }
    // Wywołania wróciły wyraźnie przed bezpiecznikiem atrapy: nie czekały na odczyt, nawet z limitem czasu.
    #expect(call < callLimit, "warm trwał \(call) s w czasie wiszącego odczytu")
    #expect(await until { k.reads >= 1 })
    let (hangs, waited) = await mainQueueRuns(while: { k.hanging == 1 })
    #expect(hangs && waited < queueLimit, "kolejka główna stoi w czasie odczytu klucza (\(waited) s)")
    #expect(done == 0 && k.reads == 1)
    k.release()
    #expect(await until { done == 2 })
    #expect(vault.accessOnce(.elevenlabs, for: .superagent) == .allowed(sample))
    #expect(k.reads == 1 && k.mainThreadReads == 0, "sejf na wątku głównym czytał pęk")
    // Następna ramka: bez pęku.
    warm.warm(.elevenlabs) { done += 1 }
    #expect(done == 3 && k.reads == 1)
  }

  @Test func bezPrzelacznikaWAtrybucieZadnegoOdczytuWartosci() async {
    let k = saved(superagent: false)
    let store = WarmKeyStore(k)
    let warm = KeysUseWarmup(store: store)
    var done = false
    warm.warm(.elevenlabs) { done = true }
    #expect(await until { done })
    #expect(KeyVault(store: store).accessOnce(.elevenlabs, for: .superagent) == .denied(.notAllowed))
    #expect(k.reads == 0)
  }

  @Test func odmowaZostajeBezPonownegoPytania() async {
    let k = saved(superagent: true)
    k.answer(.unavailable(-128))
    let store = WarmKeyStore(k)
    let warm = KeysUseWarmup(store: store)
    let vault = KeyVault(store: store)
    var done = 0
    warm.warm(.elevenlabs) { done += 1 }
    #expect(await until { done == 1 })
    #expect(vault.accessOnce(.elevenlabs, for: .superagent) == .denied(.unreadable))
    for _ in 0..<3 { warm.warm(.elevenlabs) { done += 1 } }
    _ = vault.accessOnce(.elevenlabs, for: .superagent)
    #expect(done == 4 && k.reads == 1 && k.mainThreadReads == 0)
  }

  @Test func voiceWylaczonyWCzasieOdczytuDajeOdmoweBezKlucza() async {
    let b = KeysUseBridge()
    var on = true
    var accessed = 0
    var pending: (() -> Void)?
    b.voiceOn = { on }
    b.access = { _ in accessed += 1; return .allowed(sample) }
    b.prepare = { _, done in pending = done }
    var replies: [[String: Any]] = []
    b.handle(KeysUseRequest(provider: .elevenlabs, op: .speak, text: "Hello")) { replies.append($0) }
    #expect(await until { pending != nil })
    // Dodatek Voice wyłączony, zanim odczyt pęku oddał wynik.
    on = false
    pending?()
    #expect(replies.count == 1)
    #expect(replies.first?["error"] as? String == KeysUseDenial.speechOff.rawValue)
    #expect(accessed == 0, "klucz sięgnięty po wyłączeniu dodatku Voice")
  }
}
