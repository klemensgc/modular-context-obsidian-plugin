// `multiplayer.on=on` przez polecenie: włączenie czeka na skutek gestu (odczyt pęku w tle, sprawdzenie paczki, ramka
// klucza), zamiast sprawdzać stan zaraz po geście. Pęk kluczy czekający na człowieka albo odmawiający daje osobną
// przyczynę i nie zapisuje `enabled:false`. Atrapa pęku: odczyt na wątku głównym (zapis gestu) odpowiada od razu,
// odczyt w tle (jak okno systemowe pęku) czeka albo odmawia; bez prawdziwego pęku kluczy.
import Foundation
import Testing
@testable import MOCore

/// Pęk w pamięci: odczyt z wątku głównego od razu; odczyt w tle według `background` (czekaj / odmów / od razu).
final class BackgroundGateStore: SecretStore, @unchecked Sendable {
  enum Background { case answer, hold, deny }
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private let gate = DispatchSemaphore(value: 0)
  var background: Background = .answer
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

  func read(account: String) -> SecretRead {
    if !Thread.isMainThread {
      switch locked({ background }) {
      case .hold: _ = gate.wait(timeout: .now() + 5)
      case .deny: return .unavailable(-25293)
      case .answer: break
      }
    }
    return locked { items[account].map { .found($0) } ?? .missing }
  }
  func replace(account: String, label: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool {
    locked { guard items[account] != nil else { return false }; items[account] = data; return true }
  }
  func delete(account: String) -> Bool { locked { items[account] = nil; return true } }
  func release() { locked { background = .answer }; gate.signal() }

  /// Przełącznik zapisany w pęku (`switch-v1.enabled`); nil = brak wpisu.
  var switchEnabled: Bool? {
    locked {
      guard let d = items[MultiplayerVault.switchAccount],
            let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
      return o["enabled"] as? Bool
    }
  }
}

@MainActor
private final class Rig {
  let store = BackgroundGateStore()
  let sink = LinesSink()
  var gate: KeyGateDecision = .allow
  lazy var c: MultiplayerController = {
    let v = MultiplayerVault(store: store, now: { 1_700_000_000_000 })
    return MultiplayerController(vault: v, sink: sink, flag: { true }, displayName: { "Mac" },
                                 checkBundle: { [unowned self] done in let g = gate; DispatchQueue.main.async { done(g) } },
                                 panelShipped: true, vaultQueue: .background(label: "test.mp.confirm"))
  }()

  func hello() async {
    sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
    _ = await until { !c.awaitingKeychain }
  }

  func until(_ limit: TimeInterval = 10, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(limit)
    while Date() < end {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return cond()
  }

  /// Włączenie jak wykonawca polecenia; wynik po zakończeniu czekania.
  func enable(limit: TimeInterval) async -> AppOpsCause?? {
    var out: AppOpsCause??
    AgentMultiplayerConfirm.enable(c, limit: limit, every: 0.02) { out = .some($0) }
    _ = await until(limit + 5) { out != nil }
    return out
  }
}

@Suite(.serialized) struct AgentMultiplayerConfirmTests {
  /// Stan „włączone” przychodzi po geście z opóźnieniem: czekanie kończy się przyjęciem, a stan jest włączony.
  @MainActor @Test func wlaczenieZOpoznieniemPrzyjete() async {
    let r = Rig()
    await r.hello()
    #expect(!r.c.status.enabledOnThisMac)
    var out: AppOpsCause??
    AgentMultiplayerConfirm.enable(r.c, limit: 5, every: 0.02) { out = .some($0) }
    #expect(out == nil, "zaraz po geście stan jeszcze się ustala, więc wynik nie zapada synchronicznie")
    #expect(await r.until { out != nil })
    #expect(out == .some(nil))
    #expect(r.c.status.enabledOnThisMac)
  }

  /// Okno pęku kluczy czeka na człowieka dłużej niż limit: `keychain-waiting`, przełącznik w pęku zostaje włączony.
  @MainActor @Test func pekCzekaToKeychainWaitingBezZapisuWylaczenia() async {
    let r = Rig()
    await r.hello()
    r.store.background = .hold
    let out = await r.enable(limit: 0.3)
    #expect(out == .some(.keychainWaiting))
    #expect(r.store.switchEnabled == true, "żadnego enabled:false w pęku")
    r.store.release()
    // Po odpowiedzi człowieka włączenie dochodzi do końca samo.
    #expect(await r.until { r.c.status.enabledOnThisMac })
  }

  /// Pęk kluczy odmawia odczytu: `keychain-denied`, bez zapisu `enabled:false`.
  @MainActor @Test func pekOdmawiaToKeychainDeniedBezZapisuWylaczenia() async {
    let r = Rig()
    await r.hello()
    r.store.background = .deny
    let out = await r.enable(limit: 3)
    #expect(out == .some(.keychainDenied))
    #expect(r.store.switchEnabled == true)
  }

  /// Paczka aplikacji nie przeszła sprawdzenia: `apply-error`, przełącznik wraca (włączyć się nie da).
  @MainActor @Test func odmowaPaczkiToApplyErrorIPrzelacznikWraca() async {
    let r = Rig()
    r.gate = .deny("test")
    await r.hello()
    let out = await r.enable(limit: 3)
    #expect(out == .some(.applyError))
    #expect(r.store.switchEnabled == false)
  }

  @Test func decyzjaZeStanu() {
    typealias S = MultiplayerController.Status
    let off = S(sectionVisible: true, enabledOnThisMac: false, vault: .empty, disablePending: false, awaitingKeychain: false)
    var on = off; on.enabledOnThisMac = true
    var reading = off; reading.awaitingKeychain = true
    var bad = off; bad.vault = .unreadable
    #expect(AgentMultiplayerConfirm.step(on, gate: nil, vaultKnown: true) == .enabled)
    #expect(AgentMultiplayerConfirm.step(reading, gate: nil, vaultKnown: true) == .wait)
    #expect(AgentMultiplayerConfirm.step(bad, gate: nil, vaultKnown: true) == .fail(.keychainDenied, undo: false))
    #expect(AgentMultiplayerConfirm.step(bad, gate: nil, vaultKnown: false) == .wait)
    #expect(AgentMultiplayerConfirm.step(off, gate: .deny("x"), vaultKnown: true) == .fail(.applyError, undo: true))
    #expect(AgentMultiplayerConfirm.afterLimit(reading) == .keychainWaiting)
    #expect(AgentMultiplayerConfirm.afterLimit(off) == nil)
    // Zapis przełącznika się nie udał: nic nie dokończy się samo, więc nie `keychain-denied`.
    #expect(AgentMultiplayerConfirm.cause(.unavailable) == .applyError)
    #expect(AgentMultiplayerConfirm.cause(.saveFailed) == .applyError)
    // Limit mieści się w terminie `app.do` po najdłuższej karcie (120 s z 130 s).
    #expect(AgentMultiplayerConfirm.limit < 10)
  }
}
