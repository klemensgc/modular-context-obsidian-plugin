// Sejf (2A): spięcie `VaultController` (MOCore) z aplikacją — ramki do stdin dziecka przez nadzorcę (ten sam
// `SupervisorFrameSink` co zdalny dostęp), długie odpytywanie `GET /api/secrets/sync` na pętli zwrotnej, zegar 1 s
// (wygasanie, zapisy), blokada ekranu, wylogowanie / wyłączenie, panel pytania pod wcięciem i okno Secrets.
// Bez dodatku Secrets (`Plugins`) sejf stoi: kontroler nie powstaje (zero odczytów pęku kluczy), nie ma zegara,
// odpytywania ani ramek. Włączenie dodatku w Settings › Plugins (`pluginChanged`) uruchamia sejf od razu, także przy
// działającej usłudze; wyłączenie zatrzymuje ramki i odpytywanie do ponownego włączenia (dane w pęku zostają).
// Log wyłącznie klasami. Wątek główny.
import AppKit
import MOCore
import UserNotifications

/// `LocalHTTP` z limitem czasu dłuższym od długiego odpytywania (25 s).
final class LoopbackVaultHTTP: RemoteHTTPClient {
  let port: () -> Int
  init(port: @escaping () -> Int) { self.port = port }
  func get(path: String, headers: [String: String], completion: @escaping (Int?, Data) -> Void) {
    LocalHTTP.shared.get(port: port(), path: path, headers: headers, timeoutMs: (VaultController.syncWaitSec + 5) * 1000) { r in
      DispatchQueue.main.async {
        switch r {
        case let .response(status, body): completion(status, body.count <= LocalHTTP.maxBody ? body : Data())
        case .failed: completion(nil, Data())
        }
      }
    }
  }
}

final class VaultWiring {
  static let shared = VaultWiring()

  /// Sejf: powstaje dopiero przy włączonym dodatku Secrets (konstruktor czyta ustawienia, dzierżawy i dziennik z pęku).
  private(set) lazy var controller: VaultController = makeController()
  private let sink = SupervisorFrameSink()
  private var timer: Timer?
  private var polling = false
  private var observers: [UUID: () -> Void] = [:]
  private var lockObservers: [NSObjectProtocol] = []
  let ask = VaultAskPanelController()
  /// Dodatek Secrets włączony.
  private let isOn: () -> Bool
  private let make: (RemoteFrameSink) -> VaultController
  /// Odświeżenie aplikacji po zmianie sejfu; nil = panel pytania i menu paska (testy podmieniają).
  var appChanged: (() -> Void)?
  /// Spięty z nadzorcą (AppDelegate).
  private var attached = false
  /// Dziecko nadzorcy wystartowało od spięcia (włączenie dodatku przy działającej usłudze daje mu klucz od razu).
  private var childSeen = false
  /// Sejf działa: kontroler powstał, zegar i obserwatorzy sesji stoją, dziecko dostało klucz.
  private(set) var running = false

  init(isOn: @escaping () -> Bool = { Plugins.standard.isOn(.secrets) },
       make: @escaping (RemoteFrameSink) -> VaultController = VaultWiring.liveController) {
    self.isOn = isOn
    self.make = make
  }

  private static func liveController(sink: RemoteFrameSink) -> VaultController {
    let store = VaultKeychain.make(log: { log($0) })
    return VaultController(secrets: store, sink: sink,
                           http: LoopbackVaultHTTP(port: { AppConfig.paths.port }), proc: KernelProcReader(),
                           log: { log($0) })
  }

  private func makeController() -> VaultController {
    let c = make(sink)
    c.onChange = { [weak self] in self?.changed() }
    c.onNewRequest = { [weak self] _ in self?.newRequest() }
    c.onOpenAdd = { [weak self] name in self?.openWindow(tab: .secrets, addName: name ?? "") }
    ask.controller = c
    return c
  }

  var activeCount: Int { running ? controller.activeCount : 0 }
  /// Sejf włączony w swoich ustawieniach; bez działającego sejfu false bez tworzenia kontrolera (zero odczytów pęku).
  var settingsEnabled: Bool { running ? controller.settings.enabled : false }

  /// Spięcie z nadzorcą (AppDelegate, PO `RemoteWiring.attach` — łańcuch `onChildStarted` zachowuje poprzedni).
  func attach(_ sup: DaemonSupervisor) {
    sink.supervisor = sup
    let previous = sup.onChildStarted
    sup.onChildStarted = { [weak self] pid in
      previous?(pid)
      DispatchQueue.main.async { self?.childStarted() }
    }
    attachedToSupervisor()
  }

  /// Część spięcia bez nadzorcy (testy): od teraz dodatek decyduje, czy sejf działa.
  func attachedToSupervisor() {
    attached = true
    pluginChanged()
  }

  /// Nowe dziecko nadzorcy: klucz i lustro tylko przy działającym sejfie.
  func childStarted() {
    childSeen = true
    guard running else { return }
    controller.childStarted()
    pollLoop()
  }

  /// Dodatek Secrets włączony albo wyłączony (start, przełącznik w Settings › Plugins): sejf rusza od razu, także przy
  /// działającej usłudze, albo staje (bez klucza dla usługi, bez odpytywania i zegara; pęk nietknięty).
  func pluginChanged() {
    guard attached else { return }
    if isOn() {
      guard !running else { return }
      running = true
      startTimer()
      observeSession()
      if childSeen { controller.childStarted() }
      pollLoop()
      log("secrets.wiring on")
    } else {
      guard running else { return }
      running = false
      controller.flush(force: true)
      controller.childStopped()
      timer?.invalidate()
      timer = nil
      log("secrets.wiring off")
    }
  }

  func observe(_ f: @escaping () -> Void) -> UUID { let id = UUID(); observers[id] = f; return id }
  func removeObserver(_ id: UUID) { observers[id] = nil }

  private func changed() {
    guard running else { return }
    for o in observers.values { o() }
    if let f = appChanged { f() } else { ask.refresh(); StatusMenu.shared.refreshRemote() }
    pollLoop()   // włączenie funkcji bez restartu: odpytywanie rusza od razu (bez działania, gdy już trwa albo wyłączone)
  }

  // MARK: odpytywanie

  private func pollLoop() {
    guard running, !polling, controller.wantsPoll else { return }
    polling = true
    controller.poll { [weak self] ok in
      guard let self else { return }
      self.polling = false
      if ok { self.pollLoop() }
      else { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.pollLoop() } }
    }
  }

  private func startTimer() {
    guard timer == nil else { return }
    let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in if self?.running == true { self?.controller.tick() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  // MARK: blokada ekranu, sesja

  private func observeSession() {
    guard lockObservers.isEmpty else { return }
    let dc = DistributedNotificationCenter.default()
    lockObservers.append(dc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
      guard self?.running == true else { return }
      self?.controller.setScreenLocked(true)
    })
    lockObservers.append(dc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
      guard self?.running == true else { return }
      self?.controller.setScreenLocked(false)
    })
    let ws = NSWorkspace.shared.notificationCenter
    lockObservers.append(ws.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
      guard self?.running == true else { return }
      self?.controller.endSession()
    })
    lockObservers.append(ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      guard self?.running == true else { return }
      self?.controller.setScreenLocked(true)   // szybkie przełączenie użytkownika = jak blokada
    })
    lockObservers.append(ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      guard self?.running == true else { return }
      self?.controller.setScreenLocked(false)
    })
    lockObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
      guard self?.running == true else { return }
      self?.controller.flush(force: true)
    })
  }

  // MARK: prośby

  private func newRequest() {
    log("secrets.request shown")
    ask.refresh()
    // Pełny ekran albo brak wcięcia: baner bez nazwy sekretu i agenta.
    guard !ask.notchVisible, Bundle.main.bundleURL.pathExtension == "app" else { return }
    let c = UNUserNotificationCenter.current()
    c.requestAuthorization(options: [.alert]) { granted, _ in
      guard granted else { return }
      let n = UNMutableNotificationContent()
      n.title = VaultCopy.notifyTitle
      n.body = VaultCopy.notifyBody
      c.add(UNNotificationRequest(identifier: "secrets.request", content: n, trigger: nil))
    }
  }

  // MARK: okno

  private var window: VaultWindow?

  func openWindow(tab: VaultTab, addName: String? = nil) {
    if window == nil { window = VaultWindow(controller: controller) }
    window?.show(tab: tab, addName: addName)
  }
}
