// HostLink (D3 v2 §3.1 pkt 7, §4.7, D21/D33, K0-04, K0-04a, K0-04b; WP2-09): moduleONE jako host `moduleone` gniazda
// `<dir>/host.sock` własnego demona. Demon pod aplikacją (`MC_DOCK_SUPERVISOR=stdin`) nie woła `osascript` sam — zleca
// AppleScript ramką `osa`, a aplikacja uruchamia `/usr/bin/osascript` jako swoje dziecko, więc monit Automatyzacji
// pokazuje „moduleONE” i nasz `NSAppleEventsUsageDescription` (entitlement `apple-events` w aplikacji, D4 §7.1).
//
// Logika klienta (hello, `facts`, `LOCAL_PEERPID`, polecenia, backoff 1–16 s) siedzi w `MOCore/HostLink/
// HostLinkClient.swift`; tutaj tylko wiązanie z nadzorcą: `running` → połączenie z gniazdem tego dziecka (peer pid =
// `DaemonSupervisor.childPID`), każdy inny stan → rozłączenie, zamknięcie aplikacji → rozłączenie i SIGKILL trwających
// `osascript` (D3 §3.1: `DisplayCoordinator.stop` → `TouchInput.release` → `HostLink.close` → `DaemonSupervisor.stop`).
// Wykonawcą jest zawsze `/usr/bin/osascript`: atrapa istnieje wyłącznie w testach MOCoreTests (T-INT-5, zmienna testowa),
// aplikacja żadnej takiej zmiennej nie czyta (strażnik w `HostWireTests`). Obcy demon (tryb deweloperski bez `MO_NODE`/`MO_DOCKD`, `foreign`, `portConflict`)
// nie dostaje hosta — `osa` od niego nie przyszłoby z tożsamością moduleONE. Wszystko na wątku głównym.
import Foundation
import MOCore

final class HostLink {
  static let shared = HostLink()

  /// Jedyny wykonawca AppleScriptu w aplikacji (D21).
  static let osascriptPath = "/usr/bin/osascript"

  private let executor = ProcessOsaExecutor(executable: HostLink.osascriptPath)
  /// Znacznik instancji na proces (D3 §4.7 pkt 2): ponowne połączenie w tym samym procesie ma ten sam `hostId`.
  private let instanceId = HostWire.newInstanceId()
  private var client: HostLinkClient?
  private var followedPID: Int32?
  private var closed = false

  /// Ostatni stan klienta (wiersz „Automatyzacja Terminala” w Stanie, WP2-16).
  private(set) var state: HostLinkState = .idle
  /// Host połączony (po `welcome`).
  var connected: Bool { state.isReady }

  private init() {}

  /// Każda zmiana stanu nadzorcy (wątek główny): `running` z dzieckiem → klient dla tego pid; inny stan → bez hosta.
  func follow(_ s: SupervisorState, supervisor sup: DaemonSupervisor) {
    guard !closed else { return }
    guard case .running = s, let pid = sup.childPID else {
      stopClient(killRunningOsa: false)
      return
    }
    if client != nil, followedPID == pid { return }
    stopClient(killRunningOsa: false)
    let c = HostLinkClient(
      config: .init(socketPath: sup.paths.socket, tokenPath: sup.paths.token, instanceId: instanceId),
      expectedPeerPID: { [weak sup] in
        guard let sup, case .running = sup.state else { return nil }
        return sup.childPID
      },
      executor: executor,
      log: { log($0) })
    c.onStateChange = { [weak self] st in DispatchQueue.main.async { self?.state = st } }
    c.keysHandler = KeysUseBridge.shared                     // GLOS: `keys.use` — wywołanie z kluczem w imieniu superagenta
    c.appOpsHandler = AppOpsExecutor.shared                  // `app.*` — polecenie `modularos` (aplikacja jedynym wykonawcą)
    client = c
    followedPID = pid
    lifecycleLog("host", "host.sock dla demona pid \(pid)")
    c.start()
  }

  /// Zamknięcie aplikacji: rozłączenie, SIGKILL trwających `osascript`; potem `follow` nic już nie robi.
  func close() {
    guard !closed else { return }
    closed = true
    stopClient(killRunningOsa: true)
    lifecycleLog("terminate", "host.sock zamknięty")
  }

  private func stopClient(killRunningOsa: Bool) {
    guard let c = client else {
      if killRunningOsa { executor.killAll() }
      return
    }
    client = nil
    followedPID = nil
    c.onStateChange = nil
    c.stop(killRunningOsa: killRunningOsa)
    state = .idle
  }
}
