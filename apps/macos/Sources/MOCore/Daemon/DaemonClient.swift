// Klient demona dla aplikacji (D3 v2 §3.1, §13.8): ile pracy przerwie zamknięcie aplikacji albo restart po
// aktualizacji — `busySnapshot()` = `tasks.running` z `GET /api/capabilities` (D1 v2 §7.1; trasa
// `GET /api/tasks?state=running` nie istnieje) + `working` (odpowiedzi Glauki w toku) i `pending` z `GET /api/health`
// (`dock-server.ts`). Brak sekcji `tasks` (demon bez zadań D1) i pola `working` (starsza usługa) = 0; demon
// nieosiągalny = nic w toku (`reachable: false`), bo zamknięcie i tak niczego już nie przerwie. Używają: `applicationShouldTerminate`, `Relaunch` (WP2-07), Sparkle (WP2-21a).
import Foundation

/// Liczniki pracy w toku po stronie demona.
public struct BusySnapshot: Equatable, Sendable {
  /// Prace w toku, które zatrzymanie usługi przerwie: zadania `claude -p` (`tasks.running` z `/api/capabilities`)
  /// i odpowiedzi Glauki (`working` z `/api/health`).
  public var tasksRunning: Int
  /// Oczekujące decyzje na tablicy (`pending`).
  public var pending: Int
  /// Demon odpowiedział na `/api/health`.
  public var reachable: Bool

  public init(tasksRunning: Int, pending: Int, reachable: Bool) {
    self.tasksRunning = tasksRunning
    self.pending = pending
    self.reachable = reachable
  }

  public static let unreachable = BusySnapshot(tasksRunning: 0, pending: 0, reachable: false)

  /// Razem do pytania „N zadań w toku — przerwać?”.
  public var total: Int { tasksRunning + pending }

  /// Z ciał odpowiedzi (nil = brak odpowiedzi 200). Ujemne albo nieliczbowe wartości = 0.
  public static func from(capabilities: Data?, health: Data?) -> BusySnapshot {
    guard let health, let info = HealthInfo.decode(health) else { return .unreachable }
    var running = 0
    if let capabilities, let o = (try? JSONSerialization.jsonObject(with: capabilities)) as? [String: Any],
       let tasks = o["tasks"] as? [String: Any], let n = jsonInt(tasks["running"]) {
      running = max(0, n)
    }
    if let o = (try? JSONSerialization.jsonObject(with: health)) as? [String: Any], let n = jsonInt(o["working"]) {
      running += max(0, n)
    }
    return BusySnapshot(tasksRunning: running, pending: max(0, info.pending ?? 0), reachable: true)
  }
}

/// Odczyty demona na `127.0.0.1:<port>` (bez efektów ubocznych: `/api/capabilities` i `/api/health` nie dotykają
/// lease widza ani kolejki).
public final class DaemonClient: @unchecked Sendable {
  public let port: Int
  public let timeoutMs: Int
  let http: LocalHTTP

  public init(port: Int, timeoutMs: Int = 1500, http: LocalHTTP = .shared) {
    self.port = port
    self.timeoutMs = timeoutMs
    self.http = http
  }

  public func health(completion: @escaping (HealthResult) -> Void) {
    URLSessionHealthClient(http: http).health(port: port, timeoutMs: timeoutMs, completion: completion)
  }

  /// Oba odczyty równolegle; wynik raz, na kolejce sesji HTTP.
  public func busySnapshot(completion: @escaping (BusySnapshot) -> Void) {
    let group = DispatchGroup()
    let lock = NSLock()
    var caps: Data?
    var health: Data?
    func body(_ r: LocalHTTPResult) -> Data? {
      if case .response(200, let b) = r, b.count <= LocalHTTP.maxBody { return b }
      return nil
    }
    group.enter()
    http.get(port: port, path: "/api/capabilities", timeoutMs: timeoutMs) { r in
      lock.lock(); caps = body(r); lock.unlock(); group.leave()
    }
    group.enter()
    http.get(port: port, path: "/api/health", timeoutMs: timeoutMs) { r in
      lock.lock(); health = body(r); lock.unlock(); group.leave()
    }
    group.notify(queue: .global(qos: .userInitiated)) {
      lock.lock(); let c = caps, h = health; lock.unlock()
      completion(BusySnapshot.from(capabilities: c, health: h))
    }
  }

  /// Wersja blokująca dla delegatów, które muszą odpowiedzieć od razu (`applicationShouldTerminate`,
  /// `shouldPostponeRelaunchForUpdate`); po `timeoutMs` + 500 ms → `unreachable`.
  public func busySnapshotSync() -> BusySnapshot {
    let sem = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var out = BusySnapshot.unreachable
    busySnapshot { s in lock.lock(); out = s; lock.unlock(); sem.signal() }
    _ = sem.wait(timeout: .now() + .milliseconds(timeoutMs + 500))
    lock.lock(); defer { lock.unlock() }
    return out
  }
}
