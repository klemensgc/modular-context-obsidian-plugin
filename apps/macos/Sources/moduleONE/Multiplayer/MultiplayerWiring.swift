// Multiplayer w aplikacji: jedna instancja `MultiplayerController` (MOCore) na prawdziwych zależnościach — sejf
// w pęku kluczy (`MultiplayerKeychain`), ramki do stdin dziecka przez `DaemonSupervisor.sendToChild` (ta sama rura co
// `remote.hello`, nie `host.sock`), bramka klucza z faktów o bundlu (`SecBundleChecker`, poza wątkiem głównym) i login
// z lokalnego `tailscale status --json` (`TailscaleProbe`, bez żadnej zmiany konfiguracji Tailscale).
// Bez dodatku Multiplayer (`Plugins`, ta sama flaga `experimental.multiplayer`) nic tu nie działa: ani ramki, ani
// odczyt sejfu, ani sonda Tailscale, ani sprawdzenie bundla, ani odczyt skrzynki. Pary i klucz zostają w pęku
// i w usłudze nietknięte; po ponownym włączeniu (`pluginChanged`) wraca ten sam klucz.
// Cichy start (`MultiplayerArming`): dodatek jest włączony od razu, ale dopóki na tym Macu nie było pierwszego gestu
// (Turn on, Invite, przyjęcie pary w panelu) ani śladu wcześniejszego użycia, start aplikacji i wybudzenie nie
// uruchamiają sondy Tailscale, nie czytają pęku kluczy i nie czytają powiadomień. Ramka `remote.hello` czeka wtedy
// w pamięci; pierwszy gest albo otwarcie ekranu Multiplayer w Ustawieniach przekazuje ją kontrolerowi.
// Bez przełącznika zapisanego gestem w panelu wychodzi najwyżej `enabled:false`. Log tylko klasami. Wątek główny;
// odczyt pęku kluczy kontrolera biegnie na własnej kolejce szeregowej (`MultiplayerVaultQueue.background`), więc
// systemowe okno pęku nie zatrzymuje wcięcia, menu paska ani zamykania aplikacji (`close()`).
// Panel Settings › Multiplayer jest w aplikacji (`panelShipped: true`): tylko jego gest zapisuje `switch-v1`.
// Strażnik wejścia (`MultiplayerServeGuard`, MULTIPLAYER-OD-NOWA §2.2 i §9) stoi obok kontrolera: dostaje każdą zmianę
// kontrolera (`onChange`), wybudzenie, zmianę sieci (`NWPathMonitor`) i takt co 30 s; przy włączonym Multiplayerze sam
// odczytuje `tailscale serve` i odtwarza brakujące wejście. W przebiegu testów stoi na atrapie, która niczego nie
// uruchamia (jak dawne `MultiplayerInviteBox.liveServe()`), więc testy aplikacji nigdy nie wołają Tailscale.
import AppKit
import MOCore
import Network

/// Czy na tym Macu był już świadomy gest Multiplayera. Liczy się wyłącznie to, co leży poza pękiem kluczy (pęku przy
/// starcie nie czytamy): własny znacznik pierwszego gestu, flaga dodatku włączona ręcznie, pamięć osób i zaproszeń
/// (barwy głów, zamiary) oraz niezapisane wyłączenie. Wcześniejsze `switch-v1` bez żadnego z tych śladów wraca
/// przy pierwszym otwarciu ekranu Multiplayer w Ustawieniach (wtedy znacznik zapisuje się sam).
enum MultiplayerArming {
  /// Znacznik pierwszego gestu (UserDefaults, nie pęk kluczy).
  static let gestureKey = "multiplayer.gesture"

  static func armed(_ d: FlagStorage) -> Bool {
    if d.object(forKey: gestureKey) as? Bool == true { return true }
    if d.object(forKey: Flags.Key.multiplayer.rawValue) as? Bool == true { return true }
    for k in [MultiplayerPeopleLook.metalKey, MultiplayerPeopleLook.intentKey, MultiplayerController.pendingKey]
    where d.object(forKey: k) != nil { return true }
    return false
  }
}

/// Zależności, których wiring dotyka przy starcie i wybudzeniu (w testach atrapy z licznikami).
struct MultiplayerWiringDeps {
  var secrets: SecretStore
  var memory: FlagStorage
  var isOn: () -> Bool
  /// Sonda `tailscale status --json` (tylko odczyt; poza wątkiem głównym) z PATH powłoki logowania.
  var detect: @Sendable (_ pathEnv: String?) -> TailscaleSelfIdentity?
  /// Odczyt powiadomień Multiplayera dostarczonych wcześniej (Centrum powiadomień).
  var delivered: (@escaping ([String]) -> Void) -> Void
  var withdrawAll: () -> Void
  var wake: NotificationCenter
  /// Odczyt skrzynki co kilka sekund (w testach wyłączony: nie tworzy okien ani pasa).
  var watches: Bool
  /// Dodatek włączony albo wyłączony w czasie działania: takt znaków przy wcięciu (sowa People z liczbą) rusza albo
  /// staje bez restartu (`RightSurfaceStore.pluginChanged`).
  var band: () -> Void = {}
  /// Wybudzenie Maca: jeden odczyt skrzynki od razu (w aplikacji strażnik; w testach licznik).
  var wokeInbox: (() -> Void)? = nil

  static var app: MultiplayerWiringDeps {
    MultiplayerWiringDeps(
      secrets: MultiplayerKeychain.store(log: { log($0) }), memory: UserDefaults.standard,
      isOn: { Plugins.standard.isOn(.multiplayer) }, detect: { TailscaleProbe(runner: ProcessTailscaleRunner(), pathEnv: $0).detectIdentity() },
      delivered: { MultiplayerNotices.shared.delivered($0) }, withdrawAll: { MultiplayerNotices.shared.withdrawAll() },
      wake: NSWorkspace.shared.notificationCenter, watches: true, band: { RightSurfaceStore.shared.pluginChanged() })
  }
}

final class MultiplayerWiring {
  static let shared = MultiplayerWiring(.app)

  let controller: MultiplayerController
  /// Strażnik wejścia z Tailscale (port 8443) przy włączonym Multiplayerze.
  let entrance: MultiplayerServeGuard
  /// Takt strażnika (co `entranceTick` s) i obserwator sieci: stoją od aktywacji do wyłączenia dodatku.
  private var entranceTimer: Timer?
  private var pathMonitor: NWPathMonitor?
  static let entranceTick: TimeInterval = 30
  private let deps: MultiplayerWiringDeps
  private let sink = SupervisorFrameSink()
  private var probing = false
  private var wakeObserver: NSObjectProtocol?
  /// PATH powłoki logowania (AppDelegate po sondzie środowiska) — sonda szuka tam `tailscale`.
  var loginPath: String?
  /// Dodatek Multiplayer włączony.
  static var isOn: Bool { Plugins.standard.isOn(.multiplayer) }
  /// Ten przebieg aplikacji działa już pełnym Multiplayerem (gest, ślad wcześniejszego użycia albo ekran w Ustawieniach).
  private(set) var active = false
  /// Skrzynka, powiadomienia i obserwator wybudzenia stoją (do wyłączenia dodatku).
  private var running = false
  /// `remote.hello` przyszło, zanim przebieg ruszył: kontroler dostaje je przy aktywacji.
  private var helloWaiting = false
  /// Sonda Tailscale skończyła się wynikiem „brak” (nil = nie było jeszcze wyniku; wtedy stan zwykły).
  private(set) var tailscaleMissing: Bool?

  init(_ deps: MultiplayerWiringDeps) {
    self.deps = deps
    let vault = MultiplayerVault(store: deps.secrets, log: { log($0) })
    let checker = SecBundleChecker()
    let isOn = deps.isOn
    controller = MultiplayerController(
      vault: vault, sink: sink, flag: isOn,
      displayName: { Host.current().localizedName ?? "Mac" },
      checkBundle: { done in
        DispatchQueue.global(qos: .userInitiated).async {
          let d = MultiplayerKeyGate.decide(checker.facts())
          DispatchQueue.main.async { done(d) }
        }
      },
      log: { log($0) }, panelShipped: true, pendingStore: deps.memory, vaultQueue: .background())
    let c = controller
    // Multiplayer włączony na tym Macu tak, jak go widać (ponowny odczyt pęku przy włączonym nie gasi strażnika).
    let enabled = { [weak c] in c?.shownOnThisMac ?? false }
    entrance = TestRun.isActive
      ? MultiplayerServeGuard(runner: RefusingRunner(), isExecutable: { _ in false }, isEnabled: enabled)
      : MultiplayerServeGuard(store: deps.memory, log: { log($0) }, isEnabled: enabled)
    controller.onVaultRead = { [weak self] st in
      guard let self, self.rememberSwitch, st.switchedOn else { return }
      self.deps.memory.set(true, forKey: MultiplayerArming.gestureKey)
    }
    controller.onChange = { [weak self] in self?.entrance.update() }
  }

  /// Atrapa procesu dla przebiegu testów: Tailscale nigdy się nie uruchamia.
  private struct RefusingRunner: TailscaleRunner {
    func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? { nil }
  }

  /// Ekran Multiplayer w Ustawieniach był otwarty: włączony przełącznik z odczytu pęku zostaje zapamiętany jako gest.
  private var rememberSwitch = false

  /// Zamykanie aplikacji: kontroler nie czyta już pęku i nie wysyła ramek; wiszący odczyt nie jest oczekiwany.
  func close() { controller.close() }

  /// Stan „Tailscale isn’t running” w People: tylko po sondzie zakończonej wynikiem „brak”.
  var tailscaleKnownMissing: Bool { tailscaleMissing == true }

  /// Logika panelu Settings › Multiplayer: klient tras w procesie aplikacji (`LocalHTTP`), kopiowanie komendy
  /// do schowka (aplikacja jej nie wykonuje), potwierdzenia usunięcia oknem systemowym z „Cancel” jako przyciskiem
  /// domyślnym (Enter nie usuwa).
  /// Okno, przy którym potwierdzenie staje jako arkusz: klasyczne okno aplikacji (Settings) na ekranie, najpierw to
  /// z klawiaturą. nil (kliknięcie z sowy, okna schowane) = osobne okno na bieżącym pulpicie.
  static func sheetHost() -> NSWindow? {
    let ok = { (w: NSWindow?) -> Bool in
      guard let w = w as? SettingsPanelWindow else { return false }
      return w.isClassic && w.isVisible && w.isOnActiveSpace && !w.isMiniaturized && w.attachedSheet == nil
    }
    if ok(NSApp.keyWindow) { return NSApp.keyWindow }
    if ok(NSApp.mainWindow) { return NSApp.mainWindow }
    return NSApp.orderedWindows.first { ok($0) && $0.title == "Settings" }
  }

  func makePanel(port: @escaping () -> Int, serviceTooOld: Bool) -> MultiplayerPanel {
    let name = TailscaleProbe.commandName(TailscaleProbe.install(pathEnv: loginPath))
    return MultiplayerPanel(
      controller: controller, client: MultiplayerClient(transport: LocalMultiplayerTransport(port: port)),
      command: MultiplayerPane.command(name), thisMac: Host.current().localizedName ?? "Mac", serviceTooOld: serviceTooOld,
      copy: { s in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
      },
      confirm: { title, detail, button, done in
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.alertStyle = .warning
        a.addButton(withTitle: "Cancel")
        let b = a.addButton(withTitle: button)
        b.hasDestructiveAction = true
        b.keyEquivalent = ""
        // Arkusz przy oknie Settings (rodzic najpierw na wierzch, także spod cudzej aplikacji po kliku z sowy); bez
        // okna alert modalny na bieżącym pulpicie (`Modals`, #343: samodzielne `runModal` stawało poza pulpitem).
        Modals.present(a, on: MultiplayerWiring.sheetHost(), .multiplayerRemove) { r in done(r == .alertSecondButtonReturn) }
      },
      log: { log($0) }, memory: deps.memory,
      selfVersion: DaemonSupervisor.appVersion(info: Bundle.main.infoDictionary),
      gesture: { [weak self] in self?.gesture() })
  }

  // MARK: pytania od osób poza oknem Ustawień (znak w pasie, powiadomienie)

  private var watch: MultiplayerInboxWatch?
  private var watchTimer: Timer?

  /// Znak w pasie: głowa osoby, której pytanie czeka (nil = nic nie czeka albo Multiplayer wyłączony).
  var bandAsk: MultiplayerBandAsk? { watch?.band }

  /// Odczyt skrzynki co kilka sekund przez cały czas działania aplikacji; przy wyłączonym Multiplayerze nic nie czyta.
  private func startWatch() {
    guard watch == nil else { return }
    let w = MultiplayerInboxWatch(
      client: MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port })),
      notifier: MultiplayerNotices.shared,
      isOn: { [weak self] in
        guard let self else { return false }
        let s = self.controller.status
        return s.sectionVisible && s.enabledOnThisMac && !s.disablePending
      },
      // Ponowny odczyt pęku (gest w panelu, okno pęku czeka): skrzynka przeczekuje zamiast gasić znak.
      holding: { [weak self] in self?.controller.inboxHolds ?? false },
      showing: { t in
        switch t {
        case let .question(id):
          return SettingsWindow.isShowing(question: id) || RightSurfaceController.shared.isShowing(question: id)
        case let .pair(peerId):
          return RightSurfaceController.shared.isShowing(pair: peerId)
        }
      },
      metals: { UserDefaults.standard.object(forKey: MultiplayerPeopleLook.metalKey) as? [String: String] ?? [:] },
      log: { log($0) })
    w.onChange = { [weak w] in
      // Etap 4: kropka przy osobie w kolumnie People, do której prośba agenta tego Maca czeka na „Send”.
      RightSurfaceStore.shared.people.setAskPeers(w?.asksWaitingPeers ?? [])
      WidgetController.shared.multiplayerChanged()
      StatusMenu.shared.waitingChanged()
    }
    watch = w
    let t = Timer(timeInterval: MultiplayerInboxWatch.interval, repeats: true) { [weak w] _ in w?.tick() }
    RunLoop.main.add(t, forMode: .common)
    watchTimer = t
    w.tick()
  }

  /// Pytanie od osoby albo prośba do Twojego agenta (klik w sowę z liczbą albo w powiadomienie): karta po prawej pod
  /// wcięciem na osobnym `MultiplayerPanel` (te same trasy i ta sama zgoda co ekran w Ustawieniach; rodzaj rozstrzyga
  /// karta usługi). Gdy prawa powierzchnia nie może stać (widget poza ekranem), ekran pytania w oknie Ustawień.
  /// Bramka: flaga `experimental.multiplayer`, czyli dodatek Multiplayer (`Plugins` czyta tę samą flagę).
  /// Etap 3: prośba od osoby otwiera rozmowę z tą osobą pod wcięciem (w niej wpis prośby z Allow · Always allow ·
  /// Decline). Bez znanej osoby albo gdy prawa powierzchnia nie może stać: pełna karta jak dotąd.
  func openQuestion(_ id: String) {
    guard Flags.standard.multiplayer else { return }
    let peer = bandAsk.flatMap { $0.questionId == id ? $0.peerId : nil }
      ?? RightSurfaceStore.shared.peopleModel.inbox.first { $0.id == id }?.peerId
    if let peer, RightSurfaceController.shared.showThread(peer) { return }
    openQuestionCard(id)
  }

  /// Pełna karta prośby pod wcięciem („More…”, „Reply myself”, wybór zadania), inaczej Ustawienia.
  func openQuestionCard(_ id: String) {
    guard Flags.standard.multiplayer else { return }
    if RightSurfaceController.shared.showQuestion(id, make: { makePanel(port: { AppConfig.paths.port }, serviceTooOld: false) }) {
      return
    }
    SettingsWindow.openMultiplayer(question: id)
  }

  /// Prośba o parę z własnego linku (klik w powiadomienie): People pod wcięciem z kartą zgody „<imię> opened your
  /// invite” (tą samą co klik w sowę). Gdy prawa powierzchnia nie może stać (widget poza ekranem, Multiplayer
  /// wyłączony), strona Multiplayera w Ustawieniach, gdzie ta sama karta stoi w „Waiting for you”. Nic nie łączy.
  func openPair(_ peerId: String) {
    guard Flags.standard.multiplayer else { return }
    if RightSurfaceController.shared.showPairCard() { return }
    SettingsWindow.show(section: .multiplayer)
  }

  /// Prośba do agenta otwarta w Settings › Multiplayer (wybór zadania Codexa i reszta ekranu zgody). Ta sama bramka.
  func openInSettings(_ id: String) {
    guard Flags.standard.multiplayer else { return }
    SettingsWindow.openMultiplayer(question: id)
  }

  /// Czekające prośby do licznika na ikonie modularOS w pasku menu: to samo, co liczy sowa People (pytania od osób
  /// i prośby do agentów z odczytu skrzynki plus karta osoby w „Waiting for you”), z ukrytą sową i bez, oraz prośby
  /// agentów tego Maca czekające na „Send” (etap 4, `asksWaiting` z `GET board`). Zero bez Multiplayera. Zmiany
  /// zgłaszają odczyt skrzynki (`watch.onChange`) i model People (`WidgetController.setPeopleOwl`).
  var waitingCount: Int {
    let on = OwnDraftStore.multiplayerShown()
    let m = RightSurfaceStore.shared.peopleModel
    let asks = (bandAsk?.count ?? 0) + (watch?.asksWaiting ?? 0)
    return NotchVisibility.waitingCount(asks: on ? asks : 0, pairing: on && (m.pairRequest || m.consentWaiting),
                                        multiplayerOn: on)
  }

  /// Klik w wiersz „N requests are waiting for you” w menu ikony: pytanie albo prośba do agenta otwiera swoją kartę pod
  /// wcięciem (albo ekran w Settings, gdy prawa powierzchnia nie może stać), karta osoby i prośba agenta tego Maca
  /// czekająca na „Send” otwierają People (albo stronę Multiplayera z „Waiting for you”). Prawa powierzchnia stoi przy wcięciu niezależnie od sowy, więc ukryta
  /// sowa zostaje ukryta. Nic nie wysyła.
  func openWaiting() {
    guard Flags.standard.multiplayer else { return }
    if let a = bandAsk {
      openQuestion(a.questionId)
      return
    }
    if RightSurfaceController.shared.showPairCard() { return }
    SettingsWindow.show(section: .multiplayer)
  }

  /// Odczyt skrzynki od razu (po decyzji na karcie pod wcięciem licznik sowy nie czeka na swój takt). Tylko czyta.
  func readInboxNow() { watch?.tick() }

  /// Spięcie z nadzorcą i zdalnym dostępem (AppDelegate, przed `sup.start()`): ramki po każdym `remote.hello`.
  func attach(_ sup: DaemonSupervisor, remote: RemoteController) {
    sink.supervisor = sup
    remote.onHello = { [weak self] in self?.helloSent() }
    pluginChanged()
  }

  /// `remote.hello` wysłane do nowego dziecka usługi. Przed pierwszym gestem kontroler go nie widzi (nie czyta sejfu
  /// i nie wysyła ramek); wiadomość czeka do aktywacji.
  func helloSent() {
    guard active else { helloWaiting = true; return }
    controller.helloSent()
  }

  /// Dodatek włączony albo wyłączony (start aplikacji, przełącznik w Settings › Plugins). Włączony u osoby po
  /// pierwszym geście (albo ze śladem wcześniejszego użycia): sonda, odczyt skrzynki, obserwator wybudzenia
  /// i ponowne wyliczenie stanu. Włączony bez gestu: nic z tego (cichy start). Wyłączony: wszystko to stoi, a usługa,
  /// która dostała wcześniej `enabled:true`, dostaje jedno `enabled:false`.
  func pluginChanged() {
    deps.band()
    if deps.isOn() {
      if active || MultiplayerArming.armed(deps.memory) { activate() }
    } else {
      running = false
      stopWatch()
      stopEntrance()
      if let o = wakeObserver {
        deps.wake.removeObserver(o)
        wakeObserver = nil
      }
      // Bez dodatku nie zostaje żadne jego powiadomienie, także z poprzedniego uruchomienia.
      deps.withdrawAll()
    }
    controller.refresh()
    entrance.update()
  }

  /// Pierwszy świadomy gest w panelu (Turn on, Invite, przyjęcie albo potwierdzenie pary): znacznik zostaje na
  /// następne starty, a ten przebieg rusza od razu, zanim gest dotknie sejfu.
  func gesture() {
    deps.memory.set(true, forKey: MultiplayerArming.gestureKey)
    guard deps.isOn() else { return }
    activate()
  }

  /// Ten przebieg działa pełnym Multiplayerem: kontroler dostaje czekające `remote.hello`, sonda, skrzynka,
  /// powiadomienia i obserwator wybudzenia. Drugie wywołanie nic nie powtarza poza sondą.
  private func activate() {
    if !active {
      active = true
      if helloWaiting {
        helloWaiting = false
        controller.helloSent()
      }
    }
    runProbe()
    guard !running else { return }
    running = true
    if deps.watches {
      startWatch()
      startEntrance()
    }
    deps.delivered { [weak self] ids in self?.watch?.adopt(ids) }
    if wakeObserver == nil {
      wakeObserver = deps.wake.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.woke() }
    }
  }

  /// Wybudzenie: sonda, od razu jeden odczyt skrzynki (pytania sprzed uśpienia nie czekają na takt) i odczyt wejścia
  /// z wyzerowaną przerwą (strażnik odtwarza wejście, gdy go brak).
  private func woke() {
    runProbe()
    if let f = deps.wokeInbox { f() } else { readInboxNow() }
    entrance.woke()
  }

  /// Takt strażnika wejścia i obserwator zmian sieci (sam strażnik nic nie robi przy wyłączonym Multiplayerze).
  private func startEntrance() {
    if entranceTimer == nil {
      let t = Timer(timeInterval: Self.entranceTick, repeats: true) { [weak self] _ in self?.entrance.tick() }
      RunLoop.main.add(t, forMode: .common)
      entranceTimer = t
    }
    if pathMonitor == nil {
      let m = NWPathMonitor()
      m.pathUpdateHandler = { [weak self] _ in DispatchQueue.main.async { self?.entrance.networkChanged() } }
      m.start(queue: DispatchQueue(label: "com.receptionos.moduleone.multiplayer.path", qos: .utility))
      pathMonitor = m
    }
    entrance.update()
  }

  private func stopEntrance() {
    entranceTimer?.invalidate()
    entranceTimer = nil
    pathMonitor?.cancel()
    pathMonitor = nil
  }

  private func stopWatch() {
    watchTimer?.invalidate()
    watchTimer = nil
    guard watch != nil else { return }
    watch = nil
    WidgetController.shared.multiplayerChanged()
  }

  /// Otwarcie ekranu Multiplayer w Ustawieniach (człowiek patrzy na Multiplayera): sonda i, przy włączonym dodatku,
  /// ten przebieg rusza, żeby stan usługi zgadzał się z tym, co pokazuje panel. Zapisany wcześniej włączony
  /// przełącznik (`switch-v1`) zapisuje wtedy znacznik gestu na następne starty.
  func probe() {
    guard deps.isOn() else { return }
    rememberSwitch = true
    activate()
    // Odczyt pęku biegnie w tle: wynik zapisuje znacznik w `onVaultRead`; ostatni znany stan od razu.
    if controller.vaultState.switchedOn { deps.memory.set(true, forKey: MultiplayerArming.gestureKey) }
  }

  /// Adres i login tego Maca z lokalnego Tailscale (tylko przy fladze i aktywnym przebiegu; wynik do kontrolera,
  /// ramka tylko przy zmianie).
  private func runProbe() {
    guard deps.isOn(), active, !probing else { return }
    probing = true
    let detect = deps.detect, path = loginPath
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let id = detect(path)
      log("mp.tailscale \(id == nil ? "none" : (id?.login == nil ? "no-login" : "ok"))")
      DispatchQueue.main.async {
        guard let self else { return }
        self.probing = false
        self.tailscaleMissing = id == nil
        self.controller.setSelf(address: id?.address, login: id?.login)
      }
    }
  }
}
