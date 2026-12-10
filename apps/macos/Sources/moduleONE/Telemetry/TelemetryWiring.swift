// Telemetria w aplikacji: jedna instancja `TelemetryClient` (MOCore) na prawdziwych zależnościach — przełącznik
// i klucz pieczęci w pęku kluczy aplikacji (`TelemetryKeychain`), zgłoszenia do usługi na pętli zwrotnej
// (`LoopbackTelemetryTransport`, `X-MC-Dock: 1`), ramki do stdin dziecka przez `DaemonSupervisor.sendToChild` (ta sama
// rura co `remote.hello`), kolejka na dysku przy martwej usłudze.
// Aplikacja sama nie łączy się z niczym poza `127.0.0.1`. Budowa, która nie zbiera (pusty token: usługa odpowiada
// `active:false`), nie wysyła niczego, nie pisze do kolejki i nie tworzy klucza pieczęci. W pęku kluczy może wtedy
// powstać wyłącznie wpis przełącznika z `enabled:false`, gdy aplikacja zobaczy wyłączenie (plik blokady, `enabled:false`
// w pliku stanu, `offSeen` usługi): kierunek bezpieczny, bez danych. Start aplikacji, odczyt stanu usługi w tle i
// raport awarii z `~/Library/Logs/DiagnosticReports` prowadzi `TelemetryLifecycle` (MOCore, tam reguły i testy);
// tu stoją tylko jego zależności z AppKit. Raporty są domyślnie włączone od chwili pokazania informacji: przy
// pierwszym uruchomieniu to linia na pierwszym ekranie „Get started”, a instalacji, która jej nie widziała, okno
// pokazuje ją na „What's new” przy najbliższym starcie (tylko w budowie, która zbiera). Zgłoszenia „report a problem” idą przez
// `TelemetryReportClient` (ten sam transport i pęk kluczy); po odpowiedzi usługi aplikacja sprawdza raz na życie, czy
// któryś z jej numerów został naprawiony, i mówi o tym jedną linią w widgecie. Log tylko klasami. Wątek główny.
// Pęk kluczy telemetrii nie jest czytany na wątku głównym: oba konta czyta raz na przebieg aplikacji
// `PrefetchedSecretStore` (własna kolejka), po pierwszym `remote.hello`; dopiero jego wynik puszcza ramki telemetrii
// do usługi. Do tego czasu pęk jest „nieodczytany” (`TelemetryVault.isReady`), czyli nic nie jest zbierane ani wysyłane, a zapis
// przełącznika (gest w Settings › About, informacja pokazana, wyłączenie) czeka na wynik odczytu: rekord domyślny
// nie nadpisuje prawdziwego wpisu.
import AppKit
import MOCore

enum TelemetryKeychain {
  static func store(log: @escaping (String) -> Void) -> PrefetchedSecretStore {
    let s = RemoteKeychainStore(service: TelemetryVault.service, itemDescription: "modularOS usage and error reports")
    s.log = { log($0.replacingOccurrences(of: "remote.keychain", with: "tel.keychain")) }
    return PrefetchedSecretStore(s, accounts: [TelemetryVault.switchAccount, TelemetryVault.sealAccount],
                                 label: "com.receptionos.moduleone.telemetry.keychain")
  }
}

/// `LocalHTTP` z nagłówkiem `X-MC-Dock: 1` i odpowiedzią przeniesioną na wątek główny.
final class LoopbackTelemetryTransport: TelemetryTransport {
  let port: () -> Int
  init(port: @escaping () -> Int) { self.port = port }

  func get(path: String, completion: @escaping (Int?, Data) -> Void) {
    LocalHTTP.shared.get(port: port(), path: path, headers: ["X-MC-Dock": "1"], timeoutMs: 2500) { r in
      DispatchQueue.main.async {
        switch r {
        case let .response(status, body): completion(status, body.count <= LocalHTTP.maxBody ? body : Data())
        case .failed: completion(nil, Data())
        }
      }
    }
  }

  func postJSONBody(path: String, body: Data, completion: @escaping (Int?, Data) -> Void) {
    LocalHTTP.shared.request(method: "POST", port: port(), path: path,
                             headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body, timeoutMs: 8000) { r in
      DispatchQueue.main.async {
        switch r {
        case let .response(status, body): completion(status, body.count <= LocalHTTP.maxBody ? body : Data())
        case .failed: completion(nil, Data())
        }
      }
    }
  }

  func postJSON(path: String, body: Data, completion: @escaping (Int?) -> Void) {
    LocalHTTP.shared.request(method: "POST", port: port(), path: path,
                             headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body, timeoutMs: 2500) { r in
      DispatchQueue.main.async {
        if case let .response(status, _) = r { completion(status) } else { completion(nil) }
      }
    }
  }
}

final class TelemetryWiring {
  static let shared = TelemetryWiring()

  /// Czy ta budowa zbierała przy ostatniej odpowiedzi usługi (decyduje o kolejce, gdy usługa nie wstaje).
  static let buildActiveKey = TelemetryLifecycle.buildActiveKey

  private(set) var client: TelemetryClient?
  private var lifecycle: TelemetryLifecycle?
  private var report: TelemetryReportClient?
  private var reportTransport: TelemetryTransport?
  private var resolvedChecked = false
  private let sink = SupervisorFrameSink()
  /// Pęk kluczy telemetrii czytany w tle (nil przed `install`).
  private var keychain: PrefetchedSecretStore?
  /// Okno „Set Up” na „What's new” z informacją o raportach otwiera się samo najwyżej raz w życiu aplikacji.
  private var noticeOpened = false
  private var observers: [UUID: () -> Void] = [:]

  /// Zmiana stanu raportów (odpowiedź usługi, gest, informacja pokazana): Ustawienia i okno „Set Up” odświeżają się.
  @discardableResult func observe(_ f: @escaping () -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }

  /// Klient przed nadzorcą (błąd startu usługi też ma gdzie trafić). Zmienne wyłączające: z procesu i z powłoki logowania.
  func install(paths: DockPaths, loginEnv: [String: String]) {
    guard client == nil else { return }
    let frozen = TelemetryEnv.merged(process: ProcessInfo.processInfo.environment, login: loginEnv)
    let info = Bundle.main.infoDictionary ?? [:]
    var common: [TelemetryProperty: TelemetryValue] = [:]
    if let v = info["CFBundleShortVersionString"] as? String { common[.appVersion] = .literal(v) }
    // `CFBundleVersion` = X.Y.Z.N: numer budowy to ostatni człon (BUILDNUMBER).
    if let b = (info["CFBundleVersion"] as? String)?.split(separator: ".").last.flatMap({ Int($0) }) { common[.build] = .int(b) }
    let os = ProcessInfo.processInfo.operatingSystemVersion
    common[.osVersion] = .literal(os.patchVersion > 0 ? "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)" : "\(os.majorVersion).\(os.minorVersion)")
    let store = TelemetryKeychain.store(log: { log($0) })
    keychain = store
    let c = TelemetryClient(
      vault: TelemetryVault(store: store, ready: { [weak store] in store?.loaded ?? true }, log: { log($0) }),
      files: TelemetryFiles(paths: paths), transport: LoopbackTelemetryTransport(port: { paths.port }), sink: sink,
      env: { frozen }, common: common, log: { log($0) })
    c.onChange = { [weak self] in
      guard let self else { return }
      for f in self.observers.values { f() }
    }
    client = c
    Telemetry.client = c
    let reports = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/DiagnosticReports")
    let crashes = TelemetryLifecycle.Crashes(
      directory: reports, binaryName: Bundle.main.executableURL?.lastPathComponent ?? "moduleONE",
      read: { work in DispatchQueue.global(qos: .utility).async(execute: work) },
      deliver: { done in DispatchQueue.main.async(execute: done) })
    let life = TelemetryLifecycle(
      client: c, defaults: UserDefaults.standard, crashes: crashes, displays: { NSScreen.screens.count },
      hasNotch: { (NSScreen.main?.safeAreaInsets.top ?? 0) > 0 },
      schedule: { interval, tick in
        let t = Timer(timeInterval: interval, repeats: true) { _ in tick() }
        RunLoop.main.add(t, forMode: .common)
        return t
      }, log: { log($0) })
    life.onAnswer = { [weak self] active in
      if active != nil { self?.checkResolved() }
      if active == true { self?.showNoticeIfNeeded() }
    }
    lifecycle = life
    let transport = LoopbackTelemetryTransport(port: { paths.port })
    reportTransport = transport
    report = TelemetryReportClient(
      transport: transport, vault: c.vault, files: c.files, ledger: ReportLedger(store: ReportDefaultsStore()),
      lastKnownActive: { UserDefaults.standard.bool(forKey: TelemetryWiring.buildActiveKey) },
      app: { TelemetryWiring.reportApp(common: common) }, status: { TelemetryWiring.reportStatus() },
      update: { TelemetryWiring.reportUpdate().body }, log: { log($0) })
  }

  /// Klient zgłoszeń (nil w narzędziach bez spięcia).
  func reportClient() -> TelemetryReportClient? { report }

  /// Wersje aplikacji do paczki zgłoszenia (te same wartości co właściwości wspólne; commit budowy z BUILDINFO).
  static func reportApp(common: [TelemetryProperty: TelemetryValue]) -> [String: Any] {
    // Tylko wartości zgodne z typami schematu (usługa odrzuca podgląd z wartością spoza wzorca).
    let version = "^[0-9]+\\.[0-9]+(\\.[0-9]+)?(-(alpha|beta|rc)\\.[0-9]+)?$"
    let ok = { (v: String) in v.count <= 24 && v.range(of: version, options: .regularExpression) != nil }
    var a: [String: Any] = [:]
    if case let .literal(v)? = common[.appVersion], ok(v) { a["app_version"] = v }
    if case let .int(b)? = common[.build], (0...999_999).contains(b) { a["build"] = b }
    if case let .literal(v)? = common[.osVersion], ok(v) { a["os_version"] = v }
    if let c = BuildInfoLoad.load(resourcesDirectory: Bundle.main.resourceURL).info?.moduleONECommit,
       c.range(of: "^[0-9a-f]{7,40}$", options: .regularExpression) != nil { a["commit"] = String(c.prefix(12)) }
    return a
  }

  /// Stan aktualizatora do paczki zgłoszenia: Sparkle (kopia z .dmg), aktualizator ze źródeł albo żaden; tylko słowa
  /// z zamkniętych list (`TelemetryUpdateState`), bez adresu kanału i tekstów błędów. Wątek główny.
  static func reportUpdate() -> TelemetryUpdateState {
    if AppUpdater.shared.started { return .sparkle(AppUpdater.shared.tracker) }
    if GitUpdater.shared.enabled { return .sourceBuild(GitUpdater.shared.lastCheck) }
    return .none
  }

  /// Wiersze „Is it working” okna Stanu jako para identyfikator + poziom (bez etykiet i szczegółów).
  static func reportStatus() -> [[String: String]] {
    StatusModel.shared.healthRows.compactMap { r in
      guard r.id.hasPrefix("health."), [.ok, .warn, .fail].contains(r.level) else { return nil }
      return ["id": String(r.id.dropFirst(7)), "level": r.level.rawValue]
    }
  }

  /// Raz na życie aplikacji, po odpowiedzi usługi: własne numery naprawione w wydaniach → jedna linia w widgecie.
  private func checkResolved() {
    guard !resolvedChecked, let report else { return }
    resolvedChecked = true
    report.checkResolved { codes in
      guard let line = ReportLedger.line(codes) else { return }
      log("report.fixed \(codes.count)")
      WidgetController.shared.showNoteText(line)
    }
  }

  /// Spięcie z nadzorcą i zdalnym dostępem (po `MultiplayerWiring.attach`): ramki po każdym `remote.hello`.
  func attach(_ sup: DaemonSupervisor, remote: RemoteController) {
    sink.supervisor = sup
    let previous = remote.onHello
    remote.onHello = { [weak self] in
      previous?()
      self?.helloSent()
    }
    lifecycle?.attach()
  }

  /// Nowe dziecko usługi: najpierw odczyt pęku telemetrii w tle (raz na przebieg; wiszący odczyt zbiera kolejne
  /// wywołania), potem stan, pytanie o budowę i klucz jak dotąd. Odczyt unieważnia stan trzymany przez klienta.
  private func helloSent() {
    guard let keychain else { lifecycle?.helloSent(); return }
    let first = !keychain.loaded
    keychain.prefetch { [weak self] in
      guard let self else { return }
      if first, let c = self.client {
        _ = c.vault
        for f in self.observers.values { f() }
      }
      self.lifecycle?.helloSent()
    }
  }

  /// Informacja o raportach dla instalacji, która jej nie widziała i nie ma jej na ekranie (aktualizacja, instalacja
  /// przez agenta, okno „Get started” zamknięte od razu): okno „Get started” na „What's new” z jednym wierszem. Tylko
  /// w budowie, która zbiera, raz w życiu aplikacji, nie przy otwartym oknie „Get started” (jego pierwszy ekran ma
  /// własną linię informacji) i nie przy pierwszym uruchomieniu przed Connect (wtedy przy najbliższym starcie). Zapis
  /// „informacja pokazana” robi okno w chwili, gdy wiersz stanął na ekranie.
  private func showNoticeIfNeeded() {
    guard !noticeOpened, let client, client.noticeNeeded, !HubWindow.isOpen,
          FirstRun.connectDone(storage: UserDefaults.standard) || lifecycle?.firstLaunch == false else { return }
    noticeOpened = true
    log("tel.notice open whats-new")
    // Zdarzenie usługi, nie człowiek: okno widoczne bez kradzieży klawiatury (kliknięcie sprzed chwili tego nie zmienia).
    WindowRegistry.shared.raising(.programmatic, source: .service) { HubWindow.show(.whatsNew) }
  }

  /// Stan nadzorcy: awaria usługi = błąd obsługiwany i zdarzenia czekające na usługę do kolejki.
  func supervisorChanged(_ s: SupervisorState) {
    guard let client else { return }
    if case .fault(.crashLoop) = s { client.noteError(site: .supervisorCrashLoop, class: .other) }
    if case .fault = s { serviceDown() }
  }

  /// Usługa nie wstała (błąd nadzorcy, awaria): zdarzenia czekające na nią trafiają do kolejki, a start aplikacji,
  /// który czekał na usługę, idzie bez zaglądania do raportów awarii.
  func serviceDown() { lifecycle?.serviceDown() }
}
