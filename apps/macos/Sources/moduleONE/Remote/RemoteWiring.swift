// Zdalny dostęp w aplikacji (WP-REMOTE PLAN §11 „Spięcie”): jedna instancja `RemoteController` (MOCore) na
// prawdziwych zależnościach — rekord w pęku kluczy (`RemoteKeychainStore`), ramki do stdin dziecka przez
// `DaemonSupervisor.sendToChild`, `GET` na pętli zwrotnej przez `LocalHTTP` (port usługi z `DockPaths`), zegar 3 s
// na wątku głównym (tylko, gdy kontroler chce odpytywać), „Detect” przez `TailscaleProbe` (wyłącznie
// `status --json`, w tle). Nowe oczekujące urządzenie przy zamkniętych Ustawieniach: baner systemowy i linia
// „A device wants to sign in” w menu paska, bez otwierania okna. Log tylko klasami. Wątek główny.
// Bez dodatku Phone rekord w pęku kluczy nie jest czytany ani zapisywany (`GatedSecretStore`): usługa dostaje
// `remote.state: null`, nic nie odpytuje furtki. Sama rura i `remote.hello` zostają, bo niosą też ramki Multiplayera
// i telemetrii.
// Rekord w pęku kluczy czyta raz na przebieg aplikacji `PrefetchedSecretStore` na własnej kolejce (tylko z dodatkiem
// Phone): start dziecka, włączenie dodatku i otwarcie panelu czekają na ten odczyt, a wątek główny nie stoi przy
// systemowym oknie pęku. Po odmowie albo błędzie odczytu gest (otwarcie panelu, Turn on) pyta pęk jeszcze raz,
// w tle i raz na gest (`RemoteKeychainGate`); Turn on czeka na wynik zamiast liczyć stan sprzed odczytu.
import AppKit
import MOCore
import UserNotifications

/// Rura stdin bieżącego dziecka nadzorcy.
final class SupervisorFrameSink: RemoteFrameSink {
  weak var supervisor: DaemonSupervisor?
  func send(_ line: Data) {
    supervisor?.sendToChild(line) { ok in if !ok { log("remote.stdin write-failed") } }
  }
  func send(_ line: Data, completion: @escaping (Bool) -> Void) {
    guard let supervisor else { completion(false); return }
    supervisor.sendToChild(line) { ok in
      if !ok { log("remote.stdin write-failed") }
      DispatchQueue.main.async { completion(ok) }
    }
  }
}

/// `LocalHTTP` z odpowiedzią przeniesioną na wątek główny.
final class LoopbackRemoteHTTP: RemoteHTTPClient {
  let port: () -> Int
  init(port: @escaping () -> Int) { self.port = port }
  func get(path: String, headers: [String: String], completion: @escaping (Int?, Data) -> Void) {
    LocalHTTP.shared.get(port: port(), path: path, headers: headers, timeoutMs: 2500) { r in
      DispatchQueue.main.async {
        switch r {
        case let .response(status, body): completion(status, body.count <= LocalHTTP.maxBody ? body : Data())
        case .failed: completion(nil, Data())
        }
      }
    }
  }
}

/// Odczyt rekordu zdalnego dostępu w tle i jego ponowienie po geście (bez AppKit; testy na atrapach w
/// `RemoteKeychainGateTests`).
final class RemoteKeychainGate {
  let keychain: PrefetchedSecretStore
  private let phoneOn: () -> Bool

  init(_ keychain: PrefetchedSecretStore, phoneOn: @escaping () -> Bool) {
    self.keychain = keychain
    self.phoneOn = phoneOn
  }

  /// Z dodatkiem Phone najpierw odczyt rekordu w tle (raz na przebieg), bez niego od razu (pęk nie jest czytany).
  func afterRead(_ f: @escaping () -> Void) {
    if phoneOn() { keychain.prefetch(f) } else { f() }
  }

  /// Gest człowieka: po wyniku „niedostępny” jeden świeży odczyt w tle, potem `f` (na wątku głównym, po wyniku).
  func afterGesture(_ f: @escaping () -> Void) {
    if phoneOn() { keychain.retryIfUnavailable() }
    afterRead(f)
  }

  /// Turn on / Turn off z panelu: po odczycie, ze stanem z pęku (nie ze stanu sprzed odczytu). Rekord już w żądanym
  /// stanie nie jest zapisywany ponownie (włączenie losuje nowy klucz sesji).
  func setEnabled(_ on: Bool, controller: RemoteController, done: (() -> Void)? = nil) {
    afterGesture {
      controller.reload()
      if case .record = controller.snapshot.vault, controller.snapshot.vault.enabled == on { done?(); return }
      controller.setEnabled(on)
      done?()
    }
  }
}

final class RemoteWiring {
  static let shared = RemoteWiring()

  let controller: RemoteController
  /// Rekord zdalnego dostępu czytany w tle (raz na przebieg aplikacji, ponownie po geście po odmowie).
  private let gate: RemoteKeychainGate
  private let sink = SupervisorFrameSink()
  /// Ramka `agent.state` tą samą rurą: po każdym `remote.hello` i po każdej zmianie `AgentSwitch`.
  let agentState = AgentStateSender(enabled: { AgentSwitch.standard.enabled })
  private var timer: Timer?
  private var observers: [UUID: (RemoteSnapshot) -> Void] = [:]
  /// PATH powłoki logowania (AppDelegate po sondzie środowiska) — „Detect” szuka tam `tailscale`.
  var loginPath: String?
  /// Ustawienia otwarte (wtedy bez banera i linii menu).
  var settingsOpen = false { didSet { StatusMenu.shared.refreshRemote() } }

  /// Dodatek Phone (zdalny dostęp z telefonu) włączony.
  static var phoneOn: Bool { Plugins.standard.isOn(.phone) }

  private init() {
    let raw = RemoteKeychainStore()
    raw.log = { log($0) }
    let keychain = PrefetchedSecretStore(raw, accounts: [RemoteVault.account], label: "com.receptionos.moduleone.remote.keychain")
    gate = RemoteKeychainGate(keychain, phoneOn: { RemoteWiring.phoneOn })
    let store = GatedSecretStore(keychain, isOn: { RemoteWiring.phoneOn })
    let vault = RemoteVault(store: store, macName: { Host.current().localizedName ?? "Mac" }, log: { log($0) })
    controller = RemoteController(vault: vault, sink: sink, http: LoopbackRemoteHTTP(port: { AppConfig.paths.port }),
                                  log: { log($0) })
    controller.onChange = { [weak self] s in self?.changed(s) }
    controller.onNewPending = { [weak self] p in self?.newPending(p) }
    agentState.sink = sink
    controller.onHelloAgent = { [weak self] in self?.agentState.send() }
  }

  /// Włączenie albo wyłączenie zdalnego dostępu tą samą drogą co „Turn on” w panelu (odczyt pęku, potem zapis);
  /// `done` po zapisie (na wątku głównym). Hasła nie ustawia.
  func setEnabled(_ on: Bool, done: @escaping () -> Void) {
    gate.setEnabled(on, controller: controller, done: done)
  }

  var snapshot: RemoteSnapshot { controller.snapshot }

  /// Port furtki do tekstów panelu.
  var remotePort: Int? { AppConfig.paths.remotePort }

  /// Linia w menu paska: jest ważne oczekujące urządzenie, a Ustawienia są zamknięte.
  var menuLine: Bool {
    guard Self.phoneOn else { return false }
    let t = Int64(Date().timeIntervalSince1970 * 1000)
    return !settingsOpen && controller.snapshot.pending.contains { t < $0.expiresAt }
  }

  /// Spięcie z nadzorcą (AppDelegate, przed `sup.start()`).
  func attach(_ sup: DaemonSupervisor) {
    sink.supervisor = sup
    sup.onChildStarted = { [weak self] _ in
      DispatchQueue.main.async {
        self?.afterKeychainRead { [weak self] in self?.controller.childStarted(); self?.updateTimer() }
      }
    }
  }

  /// Z dodatkiem Phone najpierw odczyt rekordu w tle (raz na przebieg), bez niego od razu (pęk nie jest czytany).
  private func afterKeychainRead(_ f: @escaping () -> Void) { gate.afterRead(f) }

  /// Dodatek Phone włączony albo wyłączony (przełącznik w Settings › Plugins): usługa od razu dostaje bieżący rekord
  /// (bez dodatku `state:null`), zegar odpytywania staje albo rusza.
  func pluginChanged() {
    if !Self.phoneOn { controller.panelOpen = false }
    afterKeychainRead { [weak self] in
      guard let self else { return }
      self.controller.sendState()
      self.changed(self.controller.snapshot)
    }
  }

  func observe(_ f: @escaping (RemoteSnapshot) -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    f(controller.snapshot)
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }

  func setPanelOpen(_ open: Bool) {
    // Otwarcie panelu to gest: po wcześniejszej odmowie jeden świeży odczyt w tle.
    if open, !controller.panelOpen { gate.afterGesture { [weak self] in self?.controller.reload() } }
    controller.panelOpen = open
    updateTimer()
    if open { controller.tick() }
  }

  private func changed(_ s: RemoteSnapshot) {
    for o in observers.values { o(s) }
    updateTimer()
    StatusMenu.shared.refreshRemote()
  }

  /// Zegar 3 s tylko, gdy kontroler chce odpytywać (dostęp włączony albo panel otwarty).
  private func updateTimer() {
    if controller.shouldPoll {
      guard timer == nil else { return }
      let t = Timer(timeInterval: RemoteController.pollInterval, repeats: true) { [weak self] _ in self?.controller.tick() }
      RunLoop.main.add(t, forMode: .common)
      timer = t
    } else {
      timer?.invalidate()
      timer = nil
    }
  }

  // MARK: baner

  private func newPending(_ p: RemotePending) {
    log("remote.pending new")
    guard !settingsOpen, Bundle.main.bundleURL.pathExtension == "app" else { return }
    let c = UNUserNotificationCenter.current()
    c.requestAuthorization(options: [.alert]) { granted, _ in
      guard granted else { return }
      let n = UNMutableNotificationContent()
      n.title = RemotePane.menuLine
      // Bez słów kontrolnych i nazwy urządzenia na zablokowanym ekranie Maca: tylko gdzie zdecydować.
      n.body = "Open Settings › " + SettingsSection.remote.page.title + " › " + Plugins.info(.phone).title + " › Settings to allow or deny it."
      c.add(UNNotificationRequest(identifier: "remote.pending." + p.id, content: n, trigger: nil))
    }
  }

  // MARK: akcje panelu

  var actions: RemoteActions {
    RemoteActions(
      setEnabled: { [weak self] on in
        guard let self else { return }
        self.gate.setEnabled(on, controller: self.controller)
      },
      setPassword: { [weak self] pw in
        guard let self else { return false }
        return self.controller.setPassword(pw) == nil
      },
      setOrigin: { [weak self] o in
        guard let self else { return false }
        return self.controller.setOrigin(o) == nil
      },
      detect: { [weak self] done in
        let probe = TailscaleProbe(runner: ProcessTailscaleRunner(), pathEnv: self?.loginPath)
        DispatchQueue.global(qos: .userInitiated).async {
          let r = probe.detect()
          log("remote.detect \(Self.className(r))")
          DispatchQueue.main.async { if case let .found(o) = r { done(o) } else { done(nil) } }
        }
      },
      revoke: { [weak self] id in self?.controller.revoke(id) },
      allow: { [weak self] id in self?.controller.allow(id) },
      deny: { [weak self] id in self?.controller.deny(id) },
      unlock: { [weak self] in self?.controller.unlock() },
      setPush: { [weak self] on in self?.controller.setPush(on) },
      setTailnetOnly: { [weak self] on in self?.controller.setTailnetOnly(on) },
      reset: { [weak self] in self?.controller.reset() })
  }

  static func className(_ r: TailscaleProbeResult) -> String {
    switch r {
    case .found: return "found"
    case .noBinary: return "no-binary"
    case .failed: return "failed"
    case .badOutput: return "bad-output"
    }
  }
}
