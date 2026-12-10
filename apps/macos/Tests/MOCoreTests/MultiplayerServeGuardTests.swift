// Strażnik wejścia Multiplayera (`MultiplayerServeGuard`): odczyt `tailscale serve status --json` zamiast pamięci,
// samodzielna naprawa jednym stałym poleceniem z rosnącą przerwą, nic przy wyłączonym Multiplayerze, przy znaczniku
// `serveGuardOff`, przy cudzym porcie 8443 i przy nieczytelnym wyniku. Wyłącznie atrapy: proces, który odpowiada
// zapisanym tekstem, zegar przesuwany ręcznie i pamięć ustawień w słowniku. Prawdziwy tailscale nigdy nie rusza.
import Foundation
import Testing
@testable import MOCore

private let selfName = "studio-mac.tail1234.ts.net"
private let bin = MultiplayerServe.candidates[0]

private func statusJSON(_ state: String = "Running") -> Data {
  try! JSONSerialization.data(withJSONObject: ["BackendState": state, "Self": ["DNSName": selfName + "."]])
}

private func serveJSON(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o) }

private let okServe = serveJSON([
  "TCP": ["443": ["HTTPS": true], "8443": ["HTTPS": true]],
  "Web": ["\(selfName):443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:47824"]]],
          "\(selfName):8443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:47825"]]]]])
private let phoneOnly = serveJSON([
  "TCP": ["443": ["HTTPS": true]],
  "Web": ["\(selfName):443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:47824"]]]]])
private let foreignServe = serveJSON([
  "TCP": ["8443": ["HTTPS": true]],
  "Web": ["\(selfName):8443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:3000"]]]]])

/// Atrapa procesu: odpowiedź według argumentów; `serve --bg …` może „otworzyć” wejście (następny odczyt widzi `ok`).
private final class GuardTailscale: TailscaleRunner, @unchecked Sendable {
  var calls: [(path: String, args: [String], env: [String: String], timeout: TimeInterval)] = []
  var status: (status: Int32, out: Data)? = (0, statusJSON())
  var serve: (status: Int32, out: Data)? = (0, phoneOnly)
  var onResult: (status: Int32, out: Data)? = (0, Data())
  var offResult: (status: Int32, out: Data)? = (0, Data())
  /// Udane `serve --bg` zmienia odczyt na `ok` (prawdziwe zachowanie Tailscale).
  var repairWorks = true

  func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
    calls.append((path, args, env, timeout))
    switch args {
    case TailscaleProbe.args: return status
    case TailscaleProbe.serveStatusArgs: return serve
    case MultiplayerServe.onArguments:
      if onResult?.status == 0, repairWorks { serve = (0, okServe) }
      return onResult
    case MultiplayerServe.offArguments: return offResult
    default:
      Issue.record("unexpected tailscale call: \(args)")
      return nil
    }
  }

  var repairs: Int { calls.filter { $0.args == MultiplayerServe.onArguments }.count }
  var offs: Int { calls.filter { $0.args == MultiplayerServe.offArguments }.count }
  var changes: [[String]] { calls.map(\.args).filter { $0.first == "serve" && $0 != TailscaleProbe.serveStatusArgs } }
}

private final class GuardMem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

/// Uprząż: strażnik na atrapach; `queued` = praca w tle czeka na `drain()` (do podejrzenia stanu w trakcie).
private final class Rig {
  let ts = GuardTailscale()
  let store = GuardMem()
  var on = true
  var clock = Date(timeIntervalSince1970: 1_800_000_000)
  var queued = false
  var pending: [() -> Void] = []
  var present: Set<String> = [bin]
  lazy var g = MultiplayerServeGuard(
    runner: ts, isExecutable: { [unowned self] in present.contains($0) }, store: store, now: { [unowned self] in clock },
    background: { [unowned self] f in if queued { pending.append(f) } else { f() } }, main: { $0() },
    isEnabled: { [unowned self] in on })

  func drain() {
    while !pending.isEmpty { pending.removeFirst()() }
  }

  func advance(_ s: TimeInterval) {
    clock = clock.addingTimeInterval(s)
    g.tick()
  }
}

@Suite struct MultiplayerServeGuardTests {
  // MARK: odczyt (czysta funkcja)

  @Test func parserWejsciaOkBrakCudzeNieczytelne() {
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: okServe, selfName: selfName) == .ok)
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: serveJSON([:]), selfName: selfName) == .missing)
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: phoneOnly, selfName: selfName) == .missing, "the phone page alone")
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: foreignServe, selfName: selfName) == .foreign)
    let tcpForward = serveJSON(["TCP": ["8443": ["TCPForward": "127.0.0.1:9000"]]])
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: tcpForward, selfName: selfName) == .foreign)
    // Wejście Multiplayera z ukośnikiem na końcu celu i nazwa Maca bez znaczenia wielkości liter.
    let slash = serveJSON(["TCP": ["8443": ["HTTPS": true]],
                           "Web": ["Studio-Mac.tail1234.ts.net:8443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:47825/"]]]]])
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: slash, selfName: selfName) == .ok)
    // Resztka wejścia pod starą nazwą Maca: naprawa tym samym poleceniem.
    let renamed = serveJSON(["TCP": ["8443": ["HTTPS": true]],
                             "Web": ["old-name.tail1234.ts.net:8443": ["Handlers": ["/": ["Proxy": "http://127.0.0.1:47825"]]]]])
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: renamed, selfName: selfName) == .missing)
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: Data("No serve config".utf8), selfName: selfName) == .unknown)
    #expect(TailscaleProbe.entrance(fromServeStatusJSON: Data(), selfName: selfName) == .unknown)
    #expect(TailscaleProbe.selfDNSName(fromStatusJSON: statusJSON()) == selfName)
  }

  @Test func odczytTylkoDoOdczytuZListyMiejsc() {
    let ts = GuardTailscale()
    ts.serve = (0, okServe)
    #expect(MultiplayerServeGuard.observe(runner: ts, isExecutable: { $0 == bin }) == .entrance(.ok))
    #expect(ts.calls.map(\.args) == [TailscaleProbe.args, TailscaleProbe.serveStatusArgs])
    #expect(ts.calls.allSatisfy { $0.path == bin && $0.timeout == 3 && $0.env == MultiplayerServe.environment() })
    ts.serve = (1, Data())
    #expect(MultiplayerServeGuard.observe(runner: ts, isExecutable: { $0 == bin }) == .entrance(.unknown))
    ts.serve = nil
    #expect(MultiplayerServeGuard.observe(runner: ts, isExecutable: { $0 == bin }) == .entrance(.unknown), "time limit")
    ts.status = (1, statusJSON("NeedsLogin"))
    #expect(MultiplayerServeGuard.observe(runner: ts, isExecutable: { $0 == bin }) == .tailscale(.needsLogin))
    ts.status = nil
    #expect(MultiplayerServeGuard.observe(runner: ts, isExecutable: { $0 == bin }) == .tailscale(.installed))
    let none = GuardTailscale()
    #expect(MultiplayerServeGuard.observe(runner: none, isExecutable: { _ in false }) == .tailscale(.none))
    #expect(none.calls.isEmpty)
  }

  // MARK: naprawa

  /// Brak wejścia: dokładnie jedno `serve --bg --https=8443 http://127.0.0.1:<port>` bez kliknięcia, binarką z listy
  /// i w oczyszczonym środowisku; po nim odczyt potwierdza wejście, a znacznik „otwarte stąd” jest zapisany.
  @Test func brakWejsciaNaprawiaJednymPoleceniem() throws {
    let r = Rig()
    r.g.update()
    #expect(r.ts.repairs == 1)
    let call = try #require(r.ts.calls.first { $0.args == MultiplayerServe.onArguments })
    #expect(call.args == ["serve", "--bg", "--https=8443", "http://127.0.0.1:\(DOCK_MP_PORT_DEFAULT)"])
    #expect(call.path == bin)
    #expect(call.env == ["TAILSCALE_BE_CLI": "1", "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    #expect(r.g.health == .reachable)
    #expect(r.store.d[MultiplayerServeModel.serveOnKey] as? Bool == true)
    #expect(r.g.attempts == 0, "a confirmed repair resets the backoff")
    // Już działa: kolejne odczyty nic nie zmieniają.
    r.advance(MultiplayerServeGuard.period)
    #expect(r.ts.repairs == 1)
    #expect(r.ts.calls.filter { $0.args == TailscaleProbe.serveStatusArgs }.count == 3)
  }

  /// Zdarzenie z 9.12: po restarcie znacznik „otwarte stąd” jest zapisany, a wejścia nie ma. Strażnik mówi „Fixing”,
  /// nigdy „Reachable”, i naprawia sam.
  @Test func restartZeZnacznikiemIBrakiemWejsciaToFixing() {
    let r = Rig()
    r.store.d[MultiplayerServeModel.serveOnKey] = true
    r.queued = true
    #expect(r.g.serve.state == .idle, "the stored flag never shows On")
    r.g.update()
    #expect(r.g.health == .checking)
    r.pending.removeFirst()()                       // odczyt: brak wejścia → naprawa rusza
    #expect(r.g.health == .fixing)
    #expect(r.g.health != .reachable)
    r.drain()
    #expect(r.ts.repairs == 1)
    #expect(r.g.health == .reachable)
  }

  /// Przerwy: 0 s, 1 min, 5 min, 15 min, potem co 15 min. Nieudana próba = „Can’t open the entrance” z przyczyną.
  @Test func przerwyMiedzyProbami() {
    let r = Rig()
    r.ts.onResult = (1, Data())
    r.g.update()
    #expect(r.ts.repairs == 1)
    #expect(r.g.health == .failed(MultiplayerServeModel.refused))
    #expect(r.g.health.text == "Can’t open the entrance" && r.g.health.button == "Show details")
    var times: [TimeInterval] = []
    var t: TimeInterval = 0
    while t < 60 * 60 {
      r.advance(30)
      t += 30
      if r.ts.repairs > times.count + 1 { times.append(t) }
    }
    #expect(Array(times.prefix(5)) == [60, 360, 1260, 2160, 3060], "\(times)")
  }

  /// Kick i wybudzenie zerują przerwę: naprawa od razu, nie po 15 minutach.
  @Test func kickIWybudzenieZerujaPrzerwe() {
    let r = Rig()
    r.ts.onResult = (1, Data())
    r.g.update()
    r.advance(60)
    r.advance(300)
    #expect(r.ts.repairs == 3)
    r.advance(60)
    #expect(r.ts.repairs == 3, "waits for 15 min")
    r.g.woke()
    #expect(r.ts.repairs == 4, "wake repairs at once")
    r.advance(30)
    #expect(r.ts.repairs == 4)
    r.g.kick()
    #expect(r.ts.repairs == 5, "kick repairs at once")
    // Zmiana sieci czyta, ale nie przeskakuje kolejki naprawy.
    r.g.networkChanged()
    #expect(r.ts.repairs == 5)
    #expect(r.ts.calls.filter { $0.args == TailscaleProbe.serveStatusArgs }.count == 6)
  }

  /// Polecenie skończyło się kodem 0, a odczyt dalej nie widzi wejścia: bez pętli, naprawa czeka na swoją kolej.
  @Test func sukcesBezWejsciaNieKreciSie() {
    let r = Rig()
    r.ts.repairWorks = false
    r.g.update()
    #expect(r.ts.repairs == 1)
    #expect(r.g.health == .failed(MPEntranceHealth.Copy.notOpened))
    r.advance(30)
    #expect(r.ts.repairs == 1)
    r.advance(30)
    #expect(r.ts.repairs == 2)
  }

  // MARK: kiedy nic

  @Test func nicPrzyWylaczonymMultiplayerze() {
    let r = Rig()
    r.on = false
    r.g.update()
    r.g.kick()
    r.g.woke()
    r.g.networkChanged()
    r.advance(3600)
    #expect(r.ts.calls.isEmpty)
    #expect(r.g.health == .off && r.g.health.text == nil)
  }

  @Test func nicPrzyZnacznikuZamkniecia() {
    let r = Rig()
    r.store.d[MultiplayerServeGuard.serveGuardOffKey] = true
    r.g.update()
    r.g.kick()
    r.advance(3600)
    #expect(r.ts.calls.isEmpty)
    #expect(r.g.health == .closed)
    // „Open” (albo `reach on`) zdejmuje znacznik i naprawia od razu.
    r.g.hold(closed: false)
    #expect(r.store.d[MultiplayerServeGuard.serveGuardOffKey] == nil)
    #expect(r.ts.repairs == 1)
    // `reach off`: znacznik i zdjęcie tylko portu 8443, nawet bez znacznika „otwarte stąd”.
    r.store.d[MultiplayerServeModel.serveOnKey] = nil
    r.g.hold(closed: true)
    #expect(r.store.d[MultiplayerServeGuard.serveGuardOffKey] as? Bool == true)
    #expect(r.ts.changes.last == MultiplayerServe.offArguments)
    #expect(r.g.health == .closed)
  }

  @Test func nicPrzyCudzymPorcieINieczytelnymWyniku() {
    let r = Rig()
    r.ts.serve = (0, foreignServe)
    r.g.update()
    #expect(r.g.health == .foreign)
    #expect(r.g.health.text == "Port 8443 is used by something else on this Mac")
    r.ts.serve = (0, Data("not json".utf8))
    r.g.kick()
    #expect(r.g.health == .unknown)
    r.ts.serve = (1, Data())
    r.advance(MultiplayerServeGuard.period)
    #expect(r.g.health == .unknown)
    #expect(r.ts.changes.isEmpty, "foreign and unknown change nothing: \(r.ts.changes)")
  }

  @Test func tailscaleWylaczonyAlboWylogowany() {
    let r = Rig()
    r.ts.status = nil
    r.g.update()
    #expect(r.g.health == .tailscaleMissing && r.g.health.text == "Tailscale isn’t running")
    r.ts.status = (1, statusJSON("NeedsLogin"))
    r.g.kick()
    #expect(r.g.health == .needsLogin && r.g.health.text == "Sign in to Tailscale")
    r.present = []
    r.g.kick()
    #expect(r.g.health == .tailscaleMissing)
    #expect(r.ts.changes.isEmpty)
  }

  // MARK: wyłączenie Multiplayera

  /// Wyłączenie Multiplayera gestem zdejmuje `serve --https=8443 off` tylko wtedy, gdy wejście otwarto stąd.
  @Test func wylaczenieZdejmujeTylkoWejscieOtwarteStad() {
    let r = Rig()
    r.g.update()
    #expect(r.store.d[MultiplayerServeModel.serveOnKey] as? Bool == true)
    r.on = false
    r.g.switched(false)
    #expect(r.ts.changes == [MultiplayerServe.onArguments, MultiplayerServe.offArguments])
    #expect(r.store.d[MultiplayerServeModel.serveOnKey] == nil)
    #expect(r.g.health == .off)

    let other = Rig()
    other.ts.serve = (0, okServe)                    // wejście otwarte kiedyś ręcznie w Terminalu
    other.g.update()
    #expect(other.g.health == .reachable)
    other.on = false
    other.g.switched(false)
    #expect(other.ts.changes.isEmpty, "not opened here: nothing is closed")
  }

  /// Włączenie gestem zdejmuje zamknięcie poleceniem i odczytuje od razu.
  @Test func wlaczenieGestemSzturchaIZdejmujeZamkniecie() {
    let r = Rig()
    r.store.d[MultiplayerServeGuard.serveGuardOffKey] = true
    r.g.switched(true)
    #expect(r.store.d[MultiplayerServeGuard.serveGuardOffKey] == nil)
    #expect(r.g.health == .reachable)
  }

  @Test func linieZdrowiaToKrotkieZdania() {
    #expect(MPEntranceHealth.reachable.text == "Reachable")
    #expect(MPEntranceHealth.fixing.text == "Fixing the connection…")
    #expect(MPEntranceHealth.tailscaleMissing.text == "Tailscale isn’t running")
    #expect(MPEntranceHealth.needsLogin.text == "Sign in to Tailscale")
    #expect(MPEntranceHealth.failed("x").text == "Can’t open the entrance")
    #expect(MPEntranceHealth.off.text == nil)
  }
}
