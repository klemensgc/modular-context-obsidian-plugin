// Lease widza (K0-31, D3 v2 §3.6–3.7; WP2-08; kolejka Board/*: … → 08 → 24). Host — nie strona — mówi demonowi, czy
// ktoś widzi tablicę: `POST http://127.0.0.1:<port>/api/viewer {viewerId, ready}` z `X-MC-Dock: 1` (trasa bez peer
// guardu) przy każdej zmianie wejść i co 8 s dla `ready:true` (lease demona 20 s). Reguły i harmonogram:
// `MOCore/Bridge/ViewerLeaseRule.swift`. Wejścia:
//   · okno Maca (`MacBoardWindow.current`): otwarte, `isVisible`, `occlusionState` ∋ `.visible`;
//   · moduł: migawka `DisplayCoordinator` (właściciel w `streaming`), tablica pokazana na module
//     (`DisplayCoordinator.moduleBoardShown`, K0-31d: Compat — panel widoczny, Pulpit go chowa; DirectUSB — okno
//     offscreen istnieje; w obu poza kalibracją), dowód obrazu = dotyk HID w ostatnich 30 min (`Touch.lastAt`) albo
//     „Widzę tablicę” po bieżącym podłączeniu (`confirmImageSeen()`, wywołuje karta na module / kreator krok 4 —
//     WP2-14); bez dowodu `ready:false` i wiersz „Moduł: obraz niepotwierdzony”;
//   · blokada ekranu (`com.apple.screenIsLocked`/`Unlocked`) i uśpienie ekranów (`screensDidSleep`/`DidWake`)
//     → obie powierzchnie `ready:false` (D3 §3.7);
//   · okluzja i zamknięcie okien (powiadomienia AppKit), zmiana migawki koordynatora — od razu; dotyk, Pulpit
//     i wygaśnięcie dowodu — przegląd co 1 s (bez zmian w `Touch/*`). Wysyłka tylko przy zmianie i co 8 s dla
//     `ready:true`, więc przegląd nie obciąża demona.
// Zatrzymanie (koniec aplikacji) → `ready:false` dla obu od razu. Log tylko przy zmianie `ready` (bez treści).
// Tylko wątek główny.
import Cocoa
import MOCore

final class ViewerLease {
  static let shared = ViewerLease()

  private var port: Int?
  private var schedule = ViewerLeaseSchedule()
  private var confirmation = ImageConfirmation()
  private var screen = ViewerScreenState()
  private var timer: Timer?
  private var observers: [NSObjectProtocol] = []
  private var workspaceObservers: [NSObjectProtocol] = []
  private var distributedObservers: [NSObjectProtocol] = []
  private var coordinatorToken: UUID?
  private var lastReady: [BoardSurface: Bool] = [:]
  private lazy var ids: [BoardSurface: String] = {
    var out: [BoardSurface: String] = [:]
    for s in BoardSurface.allCases {
      out[s] = ViewerLeaseRule.storedViewerId(s, storage: UserDefaults.standard, random: { UInt64.random(in: .min ... .max) })
    }
    return out
  }()

  private init() {}

  // MARK: sterowanie

  /// Start po koordynatorze transportu (AppDelegate krok 9). Idempotentne.
  func start(port: Int) {
    guard self.port == nil else { return }
    self.port = port
    screen.locked = ViewerLease.sessionLocked()
    let nc = NotificationCenter.default
    for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                 NSWindow.didDeminiaturizeNotification] {
      observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.update() })
    }
    observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
      DispatchQueue.main.async { self?.update() }        // `willClose`: okno jeszcze widoczne
    })
    let ws = NSWorkspace.shared.notificationCenter
    workspaceObservers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) {
      [weak self] _ in self?.screen.asleep = true; self?.update()
    })
    workspaceObservers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) {
      [weak self] _ in self?.screen.asleep = false; self?.update()
    })
    let dc = DistributedNotificationCenter.default()
    distributedObservers.append(dc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) {
      [weak self] _ in self?.screen.locked = true; self?.update()
    })
    distributedObservers.append(dc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) {
      [weak self] _ in self?.screen.locked = false; self?.update()
    })
    coordinatorToken = DisplayCoordinator.shared.observe { [weak self] _ in self?.update() }
    let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
    t.tolerance = 0.3
    RunLoop.main.add(t, forMode: .common)
    timer = t
    log("viewer.lease start (port \(port))")
    update()
  }

  /// Koniec aplikacji: obie powierzchnie `ready:false` od razu, bez dalszych odnowień.
  func stop() {
    guard let port else { return }
    timer?.invalidate(); timer = nil
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
    distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    observers = []; workspaceObservers = []; distributedObservers = []
    if let t = coordinatorToken { DisplayCoordinator.shared.removeObserver(t) }
    coordinatorToken = nil
    for s in BoardSurface.allCases where schedule.lastSent(s) != false { send(s, ready: false, port: port) }
    schedule.reset()
    lastReady = [:]
    self.port = nil
  }

  /// „Widzę tablicę” po podłączeniu (karta na module, kreator krok 4 — WP2-14). Ważne do odłączenia. Zwraca, czy
  /// przyjęto (tylko przy module w `streaming`).
  @discardableResult
  func confirmImageSeen() -> Bool {
    let (owner, state) = ViewerLease.moduleLink()
    let ok = confirmation.confirm(owner: owner, state: state)
    log("viewer.lease moduł: „Widzę tablicę” \(ok ? "przyjęte" : "pominięte (moduł bez obrazu)")")
    update()
    return ok
  }

  // MARK: odczyt

  /// Dowód obrazu na module (wiersz modułu w menu statusu, Stan).
  var imageProof: Bool {
    let (owner, state) = ViewerLease.moduleLink()
    var c = confirmation
    c.observe(owner: owner, state: state)
    return ViewerLeaseRule.imageProof(msSinceTouch: Touch.now() - Touch.lastAt, confirmedSeen: c.confirmed)
  }

  /// Ostatnio wyliczone `ready` powierzchni.
  func ready(_ s: BoardSurface) -> Bool { lastReady[s] ?? false }

  // MARK: przegląd

  /// Przelicza obie powierzchnie i wysyła to, co wymaga wysyłki.
  func update() {
    guard let port else { return }
    let (owner, state) = ViewerLease.moduleLink()
    confirmation.observe(owner: owner, state: state)
    // K0-31d: przy DirectUSB panel Compat jest schowany, więc o tablicy na module mówi koordynator (okno offscreen).
    let module = ModuleViewerInput(
      owner: owner, state: state,
      boardShown: DisplayCoordinator.shared.moduleBoardShown,
      msSinceTouch: Touch.now() - Touch.lastAt, confirmedSeen: confirmation.confirmed)
    let window = MacBoardWindow.current.map {
      WindowViewerInput(open: true, visible: $0.window.isVisible, occlusionVisible: $0.window.occlusionState.contains(.visible))
    } ?? .closed
    let now = Touch.now()
    let values: [(BoardSurface, Bool)] = [
      (.window, ViewerLeaseRule.windowReady(window, screen: screen)),
      (.module, ViewerLeaseRule.moduleReady(module, screen: screen)),
    ]
    for (s, ready) in values {
      if lastReady[s] != ready {
        log("viewer.lease \(s.rawValue) ready=\(ready)\(s == .module && !ready && owner != nil && state == .streaming ? " (obraz niepotwierdzony albo tablica schowana)" : "")")
        lastReady[s] = ready
      }
      if schedule.shouldSend(s, ready: ready, nowMs: now) { send(s, ready: ready, port: port) }
    }
  }

  private func send(_ s: BoardSurface, ready: Bool, port: Int) {
    guard let id = ids[s] else { return }
    LocalHTTP.shared.request(
      method: "POST", port: port, path: "/api/viewer",
      headers: ["X-MC-Dock": "1", "Content-Type": "application/json"],
      body: ViewerLeaseRule.body(viewerId: id, ready: ready), timeoutMs: 1500) { _ in }
  }

  /// Właściciel transportu i stan jego łącza (`CoordinatorSnapshot`).
  private static func moduleLink() -> (DisplayTransportKind?, DisplayLinkState) {
    let snap = DisplayCoordinator.shared.snapshot
    guard case let .active(k) = snap.phase else { return (nil, .absent) }
    return (k, snap.status.state)
  }

  /// Ekran zablokowany przy starcie (`CGSSessionScreenIsLocked` w słowniku sesji).
  private static func sessionLocked() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
  }
}
