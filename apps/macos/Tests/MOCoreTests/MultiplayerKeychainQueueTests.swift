// Odczyt pęku kluczy Multiplayera poza wątkiem głównym, na tej samej kolejce co w aplikacji
// (`MultiplayerVaultQueue.background`) i na atrapie pęku, która wstrzymuje odczyt na żądanie testu (jak systemowe
// okno pęku czekające na człowieka). Sprawdza: wątek główny obsługuje kolejkę i zegar w czasie wiszącego odczytu,
// kontroler czeka jawnie i nic nie wysyła ani nie zgłasza jako włączone, jedno pytanie naraz, zamykanie bez czekania,
// po odczycie działanie jak dotąd, po odmowie brak samoczynnego ponownego pytania. Bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

/// Atrapa pęku kluczy wstrzymująca odczyt do `release()` (najdłużej `hold` sekund, żeby błąd nie zawiesił testów).
final class HoldingSecretStore: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var readLog: [String] = []
  private var holding = true
  private var hangingNow = 0
  private var finishedReads = 0
  private var answerOverride: SecretRead?
  private let gate = DispatchSemaphore(value: 0)
  let hold: TimeInterval

  /// Domyślnie 30 s: zapas wobec chwilowo zajętej kolejki głównej w pełnym przebiegu testów. Progi czasu w
  /// `HoldingHarness` liczą się względem tej wartości.
  init(hold: TimeInterval = 30) { self.hold = hold }

  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

  /// Odczyty sejfu (każdy `load()` czyta oba konta, więc liczy się konto klucza).
  var loads: Int { locked { readLog.filter { $0 == MultiplayerVault.identityAccount }.count } }
  var reads: Int { locked { readLog.count } }
  /// Odczyty, które teraz wiszą (czekają na `release()`).
  var hanging: Int { locked { hangingNow } }
  /// Odczyty, które już wróciły.
  var finished: Int { locked { finishedReads } }

  /// Od teraz odczyt nie czeka; wiszący odczyt rusza.
  func release() {
    locked { holding = false }
    gate.signal()
  }

  /// Liczniki od zera (po przygotowaniu wpisów).
  func resetCounts() { locked { readLog = [] } }

  /// Ponowne wstrzymanie następnych odczytów.
  func holdAgain() {
    locked { holding = true }
    while gate.wait(timeout: .now()) == .success {}
  }

  /// Każdy następny odczyt kończy się tym wynikiem (np. odmowa w oknie systemowym).
  func answer(_ r: SecretRead?) { locked { answerOverride = r } }

  func seed(_ account: String, _ d: Data) { locked { items[account] = d } }
  func item(_ account: String) -> Data? { locked { items[account] } }

  func read(account: String) -> SecretRead {
    let wait = locked { () -> Bool in readLog.append(account); if holding { hangingNow += 1 }; return holding }
    if wait { _ = gate.wait(timeout: .now() + hold); locked { hangingNow -= 1 } }
    return locked {
      finishedReads += 1
      if let a = answerOverride { return a }
      return items[account].map { .found($0) } ?? .missing
    }
  }
  func replace(account: String, label: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool {
    locked { guard items[account] != nil else { return false }; items[account] = data; return true }
  }
  func delete(account: String) -> Bool { locked { items[account] = nil; return true } }
}

@MainActor
final class HoldingHarness {
  let store: HoldingSecretStore
  let sink = LinesSink()
  var changes = 0
  let vault: MultiplayerVault
  lazy var c: MultiplayerController = {
    let c = MultiplayerController(vault: vault, sink: sink, flag: { true }, displayName: { "Studio Mac" },
                                  checkBundle: { $0(.allow) }, panelShipped: true, vaultQueue: .background())
    c.onChange = { [unowned self] in self.changes += 1 }
    return c
  }()

  /// Sparowany Mac: oba wpisy w pęku zgodne, przełącznik włączony (zapis przez sejf na zwolnionej atrapie).
  init(paired: Bool = true) {
    let s = HoldingSecretStore()
    store = s
    vault = MultiplayerVault(store: s, now: { 1_700_000_000_000 })
    if paired {
      s.release()
      _ = vault.enable()
      s.holdAgain()
    }
    s.resetCounts()
  }

  func hello() {
    sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
  }

  var states: [[String: Any]] { sink.lines.filter { $0["t"] as? String == "multiplayer.state" } }
  var keys: [[String: Any]] { sink.lines.filter { $0["t"] as? String == "multiplayer.key" } }
  var mpTypes: [String] { sink.types.filter { $0.hasPrefix("multiplayer.") } }

  /// Próg względny dla kroku na wątku głównym: `hold / 10` (3 s przy domyślnym bezpieczniku). Krok wykonuje się
  /// synchronicznie, więc inne testy nie mogą go przerwać; liczy się tylko czas procesora pod obciążeniem.
  var callLimit: TimeInterval { store.hold / 10 }
  /// Próg względny dla bloku na kolejce głównej: `hold / 3` (10 s). Inne testy `@MainActor` mogą kolejkę chwilowo
  /// zająć, więc zapas jest większy niż dla kroku.
  var queueLimit: TimeInterval { store.hold / 3 }

  /// Krok na wątku głównym wrócił, zanim skończył się jakikolwiek odczyt (atrapa wisi do `release()`), i to wyraźnie
  /// szybciej niż bezpiecznik atrapy (`callLimit`). Pierwsze sprawdzenie łapie czekanie na koniec odczytu, drugie
  /// czekanie z limitem krótszym niż bezpiecznik (np. semafor z limitem kilku sekund), po którym atrapa nadal wisi.
  func returnsBeforeAnyRead(_ f: () -> Void) -> Bool {
    let before = store.finished
    let t0 = ProcessInfo.processInfo.systemUptime
    f()
    lastCall = ProcessInfo.processInfo.systemUptime - t0
    return store.finished == before && lastCall < callLimit
  }
  /// Czas ostatniego kroku z `returnsBeforeAnyRead` (s), do komunikatu porażki.
  var lastCall: TimeInterval = 0

  /// Blok wrzucony na kolejkę główną wykonuje się, gdy odczyt atrapy nadal wisi (sprawdzane w tym bloku), i rusza
  /// przed `queueLimit` od wrzucenia. Pierwsze sprawdzenie jest przyczynowe: odczyt pęku na wątku głównym (albo wątek
  /// główny czekający na koniec odczytu) nie dałby kolejce ruszyć, dopóki atrapa wisi. Drugie łapie wątek główny, który
  /// czeka na odczyt z limitem krótszym niż bezpiecznik.
  func mainQueueRunsWhileReadHangs() async -> Bool {
    let s = store
    let t0 = ProcessInfo.processInfo.systemUptime
    let (hangs, at) = await withCheckedContinuation { (k: CheckedContinuation<(Bool, TimeInterval), Never>) in
      DispatchQueue.main.async { k.resume(returning: (s.hanging == 1, ProcessInfo.processInfo.systemUptime)) }
    }
    lastQueue = at - t0
    return hangs && lastQueue < queueLimit
  }
  /// Czas oczekiwania ostatniego bloku z `mainQueueRunsWhileReadHangs` (s), do komunikatu porażki.
  var lastQueue: TimeInterval = 0

  /// Czeka (oddając wątek główny), aż warunek się spełni; false po limicie.
  func until(_ limit: TimeInterval = 20, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(limit)
    while Date() < end {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return cond()
  }
}

@Suite("Multiplayer keychain read off the main thread")
@MainActor
struct MultiplayerKeychainQueueTests {
  @Test func wiszacyOdczytNieZatrzymujeWatkuGlownegoINicNieWychodzi() async {
    let h = HoldingHarness()
    // Po `remote.hello` odczyt wisi (okno systemowe czeka). Wywołanie wraca od razu, bez czekania na pęk.
    #expect(h.returnsBeforeAnyRead { h.hello() }, "helloSent czekał na pęk kluczy (\(h.lastCall) s)")
    #expect(await h.until { h.store.reads >= 1 })
    #expect(await h.mainQueueRunsWhileReadHangs(),
            "kolejka główna nie obsługuje bloków w czasie odczytu (\(h.lastQueue) s)")
    // Zegar na pętli głównej (wcięcie, menu paska) dalej tyka, i to w czasie wiszącego odczytu.
    var ticks = 0
    let store = h.store
    let timer = Timer(timeInterval: 0.02, repeats: true) { _ in if store.hanging == 1 { ticks += 1 } }
    RunLoop.main.add(timer, forMode: .common)
    #expect(await h.until { ticks >= 3 }, "zegar na wątku głównym stoi")
    timer.invalidate()
    // Jawny stan oczekiwania: nic nie wysłane, nic nie zgłoszone jako włączone, widok dostał zmianę.
    #expect(h.c.awaitingKeychain && h.c.status.awaitingKeychain)
    #expect(!h.c.status.enabledOnThisMac)
    #expect(h.mpTypes.isEmpty, "przed odczytem klucza żadna ramka Multiplayera: \(h.mpTypes)")
    #expect(h.changes >= 1)
    h.store.release()
    #expect(await h.until { !h.c.awaitingKeychain && !h.states.isEmpty })
    // Po odczycie dokładnie jak dotąd: klucz, potem stan z `enabled:true`.
    #expect(h.mpTypes == ["multiplayer.key", "multiplayer.state"])
    #expect(h.states.last?["enabled"] as? Bool == true && h.c.status.enabledOnThisMac)
  }

  @Test func wielokrotnyPumpWCzasieOczekiwaniaToJedenOdczyt() async {
    let h = HoldingHarness()
    h.hello()
    #expect(await h.until { h.store.reads >= 1 })
    // Restart dziecka, wynik sondy, otwarcie panelu, Try again: żadne nie zaczyna drugiego pytania.
    h.hello()
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com")
    h.c.refresh()
    h.c.tryAgain()
    h.hello()
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(h.store.loads == 1, "jedno pytanie naraz, było \(h.store.loads)")
    #expect(h.mpTypes.isEmpty)
    h.store.release()
    #expect(await h.until { !h.c.awaitingKeychain && h.states.last?["enabled"] as? Bool == true })
    #expect(h.store.loads == 1, "bez kolejki pytań po odczycie")
    #expect(h.keys.count == 1)
    #expect(h.states.last?["selfLogin"] as? String == "someone@example.com")
  }

  @Test func zamykanieNieCzekaNaOdczytINieCzytaPonownie() async {
    let h = HoldingHarness()
    h.hello()
    #expect(await h.until { h.store.reads >= 1 })
    #expect(h.returnsBeforeAnyRead { h.c.close() }, "zamykanie czekało na pęk kluczy (\(h.lastCall) s)")
    #expect(await h.mainQueueRunsWhileReadHangs(), "\(h.lastQueue) s")
    // Po zamknięciu nic nie zaczyna odczytu.
    h.hello()
    h.c.refresh()
    h.c.tryAgain()
    #expect(h.store.loads == 1)
    // Odczyt wraca po zamknięciu: wynik przepada, żadna ramka.
    h.store.release()
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(h.mpTypes.isEmpty, "po zamknięciu nic nie wychodzi: \(h.mpTypes)")
    #expect(h.store.loads == 1)
  }

  /// Odmowa w oknie (`errSecUserCanceled`), zła autoryzacja (`errSecAuthFailed`), brak interakcji (`errSecInteractionNotAllowed`).
  @Test(arguments: [Int32(-128), -25293, -25308])
  func odmowaWylaczaNaSesjeBezSamoczynnegoPytania(_ status: Int32) async {
    let h = HoldingHarness()
    h.store.answer(.unavailable(status))
    h.store.release()
    h.hello()
    #expect(await h.until { !h.c.awaitingKeychain && !h.states.isEmpty })
    #expect(h.c.vaultState == .unreadable)
    #expect(h.keys.isEmpty && h.states.last?["enabled"] as? Bool == false && !h.c.status.enabledOnThisMac)
    let after = h.store.loads
    // Restart dziecka, sonda po wybudzeniu: bez ponownego pytania.
    h.hello()
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: nil)
    h.hello()
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(h.store.loads == after, "pęk zapytany ponownie bez gestu")
    #expect(h.keys.isEmpty)
    // Gest człowieka (Try again) pyta ponownie; zgoda przywraca działanie.
    h.store.answer(nil)
    h.c.tryAgain()
    #expect(await h.until { h.states.last?["enabled"] as? Bool == true })
    #expect(h.store.loads == after + 1 && h.keys.count == 1)
  }

  @Test func gestWCzasieOdczytuUniewaznaWynikIDajeJedenSwiezyOdczyt() async {
    let h = HoldingHarness(paired: false)
    h.hello()
    #expect(await h.until { h.store.reads >= 1 })
    // Turn on w czasie odczytu (pęk był pusty): zapis od razu, wynik starego odczytu („empty”) nie cofa włączenia.
    // Wynik odczytu wraca kolejką główną, więc do końca tego kroku odczyt jest w toku.
    h.store.release()
    #expect(h.c.awaitingKeychain)
    #expect(h.c.enableFromPanel() == nil)
    #expect(await h.until { h.states.last?["enabled"] as? Bool == true })
    #expect(h.c.vaultState.switchedOn)
    #expect(h.keys.count == 1)
    #expect(h.store.loads >= 2, "świeży odczyt po geście")
  }

  @Test func niezapisaneWylaczenieZapisujeSieWOdczycieWTle() async {
    let h = HoldingHarness()
    let mem = PamiecFlag()
    mem.wartosci[MultiplayerController.pendingKey] = true
    let c = MultiplayerController(vault: h.vault, sink: h.sink, flag: { true }, displayName: { "Studio Mac" },
                                  checkBundle: { $0(.allow) }, panelShipped: true, pendingStore: mem,
                                  vaultQueue: .background())
    h.sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
    #expect(c.status.disablePending && !c.status.enabledOnThisMac && h.mpTypes.isEmpty)
    h.store.release()
    #expect(await h.until { !c.awaitingKeychain && !h.states.isEmpty })
    #expect(!c.status.disablePending && h.keys.isEmpty && h.states.last?["enabled"] as? Bool == false)
    let sw = try? JSONDecoder().decode(MultiplayerSwitchRecord.self, from: h.store.item(MultiplayerVault.switchAccount) ?? Data())
    #expect(sw?.enabled == false)
  }

  @Test func kolejkaAplikacjiOddajeWynikNaWatekGlowny() async {
    let q = MultiplayerVaultQueue.background(label: "test.multiplayer.keychain")
    var workOnMain: Bool?
    var doneOnMain: Bool?
    q.perform({
      workOnMain = Thread.isMainThread
      return MultiplayerVaultRead(state: .empty, disableSaved: false)
    }, { _ in doneOnMain = Thread.isMainThread })
    let h = HoldingHarness(paired: false)
    #expect(await h.until { doneOnMain != nil })
    #expect(workOnMain == false && doneOnMain == true)
  }
}
