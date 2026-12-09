// Zaufany demon (D1-25/R7, D1 §7.7, D3 v2 §3.5, K0-03, K0-31b; WP2-24) — źródło `BridgeContext.trustedDaemon`:
// pid pierwszego słuchacza portu tablicy (`lsof`) równy pid dziecka `DaemonSupervisor`, kontrola raz na 30 s
// (`tick`), świeża tuż przed `{shot:"capture"}` i po odmowie `untrusted-server` (`refresh(force:)`, seria po jednym
// geście = jeden `lsof`), wynik ważny najwyżej 60 s i tylko dla tego samego dziecka; bez nadzorcy — tylko flaga
// „Ufaj demonowi na porcie”. `lsof` wyłącznie przez atrapę `ProcessInspector` (testy nie uruchamiają `lsof` ani nie
// dotykają portu 47823), zegar wstrzyknięty.
import Foundation
import MOCore
import Testing

/// Atrapa `ProcessInspector`: liczy wywołania `listener` (= uruchomienia `lsof`), odpowiada od razu albo trzyma
/// odpowiedź do `release`.
private final class LsofAtrapa: ProcessInspector {
  var calls = 0
  var ports: [Int] = []
  var listenerPID: Int32?
  var hold = false
  private var held: [(PortListener?) -> Void] = []

  func listener(port: Int, completion: @escaping (PortListener?) -> Void) {
    calls += 1
    ports.append(port)
    if hold { held.append(completion) } else { completion(listenerPID.map { PortListener(pid: $0, command: "node") }) }
  }

  func release() {
    let h = held
    held = []
    for c in h { c(listenerPID.map { PortListener(pid: $0, command: "node") }) }
  }

  func inspectHolder(lockPath: String, legacyAgentPath: String, completion: @escaping (HolderInspection) -> Void) {
    completion(HolderInspection(lock: nil, alive: false, args: nil, legacyAgent: false))
  }
  func isAlive(_ pid: Int32) -> Bool { false }
  func signal(_ pid: Int32, _ sig: Int32) {}
}

/// Próbnik na atrapie: zegar testowy, dziecko nadzorcy i flaga do zmiany w teście, wyniki od razu (bez kolejki).
private final class Uklad {
  let clock = TestClock(1_000_000)
  let lsof = LsofAtrapa()
  var child: Int32? = 4242
  var flag = false
  var changes: [Bool] = []
  lazy var probe: DaemonTrustProbe = {
    let p = DaemonTrustProbe(port: 51234, inspector: self.lsof, clock: self.clock.now, childPID: { [unowned self] in self.child },
                             devTrust: { [unowned self] in self.flag }, deliver: { $0() })
    p.onChange = { [unowned self] in self.changes.append($0) }
    return p
  }()

  /// `refresh` z wynikiem (nil = jeszcze nie przyszedł).
  func refresh(force: Bool) -> Bool? {
    var got: Bool?
    probe.refresh(force: force) { got = $0 }
    return got
  }
}

@Suite struct DaemonTrustTests {
  // MARK: reguła

  @Test func regulaPidDzieckaIWiek() {
    var r = DaemonTrust()
    #expect(!r.trusted(childPID: 4242, devFlag: false, now: 0))                   // bez kontroli — nie
    #expect(r.checkDue(childPID: 4242, now: 0))
    r.record(listenerPID: 4242, childPID: 4242, at: 1_000)
    #expect(r.trusted(childPID: 4242, devFlag: false, now: 1_000))
    #expect(r.trusted(childPID: 4242, devFlag: false, now: 1_000 + DaemonTrust.maxAgeMs - 1))
    #expect(!r.trusted(childPID: 4242, devFlag: false, now: 1_000 + DaemonTrust.maxAgeMs))      // za stary
    #expect(!r.trusted(childPID: 4242, devFlag: false, now: 999))                              // zegar cofnięty
    #expect(!r.trusted(childPID: 4243, devFlag: false, now: 1_000))                            // restart demona
    #expect(!r.trusted(childPID: nil, devFlag: false, now: 1_000))                             // brak nadzorcy
    // Kontrola okresowa: raz na 30 s, od razu dla innego dziecka i po cofnięciu zegara.
    #expect(!r.checkDue(childPID: 4242, now: 1_000 + DaemonTrust.refreshMs - 1))
    #expect(r.checkDue(childPID: 4242, now: 1_000 + DaemonTrust.refreshMs))
    #expect(r.checkDue(childPID: 4243, now: 1_001))
    #expect(r.checkDue(childPID: 4242, now: 500))
    #expect(r.fresh(childPID: 4242, within: 1_000, now: 1_999) && !r.fresh(childPID: 4242, within: 1_000, now: 2_000))
    #expect(!r.fresh(childPID: 4243, within: 1_000, now: 1_001))
    // Port słucha ktoś inny (obcy demon, wtyczka Obsidiana w trybie embedded) albo nikt / `lsof` zawiódł — nie.
    r.record(listenerPID: 777, childPID: 4242, at: 2_000)
    #expect(!r.trusted(childPID: 4242, devFlag: false, now: 2_000))
    r.record(listenerPID: nil, childPID: 4242, at: 2_000)
    #expect(!r.trusted(childPID: 4242, devFlag: false, now: 2_000))
    // Wynik kontroli dla innego dziecka nie przechodzi na nowe, nawet gdy nowe ma pid ówczesnego słuchacza.
    r.record(listenerPID: 5151, childPID: 4242, at: 2_000)
    #expect(!r.trusted(childPID: 5151, devFlag: false, now: 2_000))
    // pid ≤ 1 nigdy nie jest „naszym dzieckiem”.
    r.record(listenerPID: 1, childPID: 1, at: 2_000)
    #expect(!r.trusted(childPID: 1, devFlag: false, now: 2_000))
    // Flaga deweloperska ufa portowi bez kontroli.
    #expect(DaemonTrust().trusted(childPID: nil, devFlag: true, now: 0))
    #expect(DaemonTrust.refreshMs == 30_000 && DaemonTrust.maxAgeMs == 60_000)
  }

  // MARK: próbnik na atrapie lsof

  @Test func lsofRazNa30sPrzezTick() {
    let u = Uklad()
    u.lsof.listenerPID = 4242
    u.probe.tick()
    #expect(u.lsof.calls == 1 && u.lsof.ports == [51234])
    #expect(u.probe.trusted && u.changes == [true])
    // W ciągu 30 s takty nie uruchamiają `lsof`.
    for dt in [1.0, 10_000, 29_999] {
      u.clock.t = 1_000_000 + dt
      u.probe.tick()
    }
    #expect(u.lsof.calls == 1)
    u.clock.t = 1_000_000 + 30_000
    u.probe.tick()
    #expect(u.lsof.calls == 2)
    // Takt bez nowej kontroli między 30 a 60 s: wynik nadal ważny; po 60 s bez kontroli — już nie.
    u.clock.t = 1_000_000 + 30_000 + 59_999
    #expect(u.probe.trusted)
    u.clock.t = 1_000_000 + 30_000 + 60_000
    #expect(!u.probe.trusted)
  }

  @Test func swiezaKontrolaPrzedZrzutemIPoOdmowie() {
    let u = Uklad()
    u.lsof.listenerPID = 4242
    u.probe.tick()
    #expect(u.lsof.calls == 1)
    // Wymuszona kontrola 2 s po poprzedniej (np. `{shot:"capture"}`) — nowy `lsof`, nawet gdy takt jeszcze nie należy się.
    u.clock.t += 2_000
    #expect(u.refresh(force: true) == true)
    #expect(u.lsof.calls == 2)
    // Seria wiadomości po jednym geście (< 1 s) — wynik ostatniej kontroli, bez kolejnego `lsof`.
    u.clock.t += 999
    #expect(u.refresh(force: true) == true)
    #expect(u.lsof.calls == 2)
    u.clock.t += 1
    #expect(u.refresh(force: true) == true)
    #expect(u.lsof.calls == 3)
    #expect(DaemonTrustProbe.forceReuseMs == 1_000)
  }

  @Test func restartDemonaToNowaKontrola() {
    let u = Uklad()
    u.lsof.listenerPID = 4242
    u.probe.tick()
    #expect(u.probe.trusted)
    // Nadzorca uruchomił nowe dziecko: stary wynik nie przenosi zaufania, takt sprawdza od razu.
    u.child = 5151
    #expect(!u.probe.trusted)
    u.clock.t += 5
    u.probe.tick()
    #expect(u.lsof.calls == 2 && !u.probe.trusted)           // port słucha jeszcze stary pid
    u.lsof.listenerPID = 5151
    u.clock.t += 2_000
    #expect(u.refresh(force: true) == true)
    #expect(u.changes == [true, false, true])
  }

  @Test func obcySluchaczAlboBrakLsofToBrakZaufania() {
    let u = Uklad()
    u.lsof.listenerPID = 9999                                  // obcy proces na porcie tablicy
    #expect(u.refresh(force: true) == false)
    u.clock.t += 2_000
    u.lsof.listenerPID = nil                                   // nikt nie słucha albo `lsof` zawiódł / limit 3 s
    #expect(u.refresh(force: true) == false)
    #expect(u.lsof.calls == 2 && u.changes == [false])
  }

  @Test func bezNadzorcyIZFlagaBezLsof() {
    let u = Uklad()
    u.child = nil                                              // tryb deweloperski: demon spoza aplikacji
    u.lsof.listenerPID = 4242
    #expect(u.refresh(force: true) == false)
    u.probe.tick()
    #expect(u.lsof.calls == 0 && !u.probe.trusted)
    // „Ufaj demonowi na porcie” (domyślnie wyłączona) — zaufanie bez `lsof`.
    u.flag = true
    #expect(u.refresh(force: true) == true)
    #expect(u.probe.trusted && u.lsof.calls == 0)
    #expect(u.changes == [false, true])
    // Flaga przy działającym nadzorcy też bez `lsof` (ufa portowi, nie pid-owi).
    u.child = 4242
    u.clock.t += 60_000
    #expect(u.refresh(force: true) == true)
    u.probe.tick()
    #expect(u.lsof.calls == 0)
    // pid ≤ 1 traktowany jak brak dziecka.
    u.flag = false
    u.child = 1
    #expect(u.refresh(force: true) == false && u.lsof.calls == 0)
  }

  @Test func jednaKontrolaNarazKolejneCzekajaNaWynik() {
    let u = Uklad()
    u.lsof.listenerPID = 4242
    u.lsof.hold = true
    var results: [Bool] = []
    u.probe.refresh(force: true) { results.append($0) }
    u.probe.refresh(force: true) { results.append($0) }
    u.probe.tick()
    #expect(u.lsof.calls == 1 && u.probe.checking && results.isEmpty)
    #expect(!u.probe.trusted)                                  // do wyniku — bez zaufania
    u.lsof.release()
    #expect(results == [true, true] && !u.probe.checking && u.probe.trusted)
    // Wynik przychodzi przez `deliver` (aplikacja: kolejka główna), nie na wątku `lsof`.
    var queued: [() -> Void] = []
    let lsof = LsofAtrapa()
    lsof.listenerPID = 77
    let p = DaemonTrustProbe(port: 1, inspector: lsof, clock: { 0 }, childPID: { 77 }, devTrust: { false },
                             deliver: { queued.append($0) })
    var got: Bool?
    p.refresh(force: true) { got = $0 }
    #expect(got == nil && queued.count == 1)
    queued.forEach { $0() }
    #expect(got == true)
  }

  /// Zaufanie wchodzi do decyzji mostu przez `BridgeContext.trustedDaemon` (K0-31b) — ten sam gest, świeży wynik.
  @Test func wartoscPrzechodziDoDecyzjiMostu() {
    let u = Uklad()
    u.lsof.listenerPID = 9999
    let body = js(#"{"project":"pick","rid":"abcdefgh"}"#)
    func decide() -> BridgeDecision {
      BridgeRules.decide(body, context: BridgeContext(surface: .window, isMainFrame: true, fromBoardOrigin: true,
                                                      msSinceModuleTouch: .infinity, moduleKeyboard: true,
                                                      msSinceWindowGesture: 100, trustedDaemon: u.probe.trusted))
    }
    _ = u.refresh(force: true)
    #expect(decide().isRefuse(.untrustedServer))
    u.lsof.listenerPID = 4242
    u.clock.t += 1_000
    #expect(u.refresh(force: true) == true)
    #expect(decide().isAccept)
  }
}
