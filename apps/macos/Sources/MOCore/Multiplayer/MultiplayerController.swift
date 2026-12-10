// Spięcie aplikacji z Multiplayerem usługi (bez AppKit, testowane na atrapach w `MultiplayerControllerTests`).
// Ramki idą rurą stdin nadzorcy (`RemoteFrameSink` → `DaemonSupervisor.sendToChild`), tą samą co `remote.hello` —
// nie gniazdem `host.sock`.
//
//   · Bez flagi `experimental.multiplayer`: żadnej ramki `multiplayer.*` (rura bajt w bajt jak bez tej funkcji).
//   · Po każdym `remote.hello` (nowe dziecko): klucz, potem stan. Kolejność zawsze `remote.hello` → `multiplayer.key`
//     → `multiplayer.state`; przed `hello` nic.
//   · `enabled` = flaga ∧ `switch-v1.enabled` zapisany gestem w panelu ∧ klucz dostępny i zgodny ze znacznikiem
//     ∧ bundel sprawdzony (`MultiplayerKeyGate`). Brak którejkolwiek z tych rzeczy = tylko `enabled:false`, bez ramki klucza.
//   · Klucz wychodzi raz na dziecko (usługa i tak przyjmuje go raz na życie procesu); nowy klucz po `Reset key…`
//     dociera dopiero do następnego dziecka, do tego czasu `enabled:false`.
//   · Stan wychodzi tylko, gdy się zmienił; `n` rośnie ściśle w obrębie życia aplikacji.
// `Try again` i `Reset key…` to wyłącznie gesty panelu: start aplikacji i restart usługi tylko czytają sejf.
// Bez panelu w aplikacji (`panelShipped == false`, domyślnie): klucz nigdy nie wychodzi, a stan zawsze ma
// `enabled:false`, niezależnie od zawartości pęku kluczy. Wpisu `switch-v1` nie da się wtedy zapisać gestem
// człowieka, więc jego obecność niczego nie dowodzi. Wartość `true` przekazuje wyłącznie spięcie z widokiem panelu.
// Log tylko klasami; treść ramki klucza nigdy nie trafia do logu. Wątek: jeden (główny w aplikacji).
// Pęk kluczy nie jest czytany na tym wątku: odczyt sejfu idzie przez `MultiplayerVaultQueue` (w aplikacji własna
// kolejka szeregowa), a wynik wraca na wątek kontrolera. Do tego czasu kontroler czeka na pęk kluczy
// (`awaitingKeychain`): nie wysyła ramek, nie zgłasza włączenia i nie zaczyna drugiego odczytu. Odczyt pada przy
// pierwszej potrzebie w tym przebiegu aplikacji i po każdym geście panelu (`refresh`, `Try again`, przełącznik,
// `Reset key…`); start dziecka i wynik sondy korzystają z ostatniego odczytu, więc nieczytelny pęk (także odmowa
// w oknie systemowym) nie wraca z pytaniem sam z siebie. Po `close()` (zamykanie aplikacji) nic nie czyta i nic
// nie wysyła; wynik wiszącego odczytu przepada.
// Panel (`MultiplayerPanel`) nigdy nie czyta pęku sam: bierze `vaultState`, `vaultKnown` i `awaitingKeychain`,
// a o każdym początku i końcu odczytu dowiaduje się przez `observe`. Otwarcie ekranu Multiplayer (`readByGesture`)
// i gesty panelu czytają w tle także przed pierwszym `remote.hello` (bez ramek do tego czasu).
import Foundation

/// Wynik jednego odczytu sejfu poza wątkiem kontrolera.
public struct MultiplayerVaultRead: Equatable, Sendable {
  public var state: MultiplayerVaultState
  /// Niezapisane wyłączenie trafiło do pęku w tym odczycie.
  public var disableSaved: Bool
  public init(state: MultiplayerVaultState, disableSaved: Bool) {
    self.state = state
    self.disableSaved = disableSaved
  }
}

/// Gdzie biegnie odczyt pęku kluczy: `work` poza wątkiem kontrolera, `done` z wynikiem z powrotem na jego wątku.
public struct MultiplayerVaultQueue {
  public let perform: (_ work: @escaping () -> MultiplayerVaultRead,
                       _ done: @escaping (MultiplayerVaultRead) -> Void) -> Void

  public init(perform: @escaping (_ work: @escaping () -> MultiplayerVaultRead,
                                  _ done: @escaping (MultiplayerVaultRead) -> Void) -> Void) {
    self.perform = perform
  }

  /// Od razu, na wątku wołającego (testy logiki na atrapach bez kolejek).
  public static let inline = MultiplayerVaultQueue { work, done in done(work()) }

  /// Własna kolejka szeregowa (jeden odczyt naraz), wynik na kolejce głównej. Tak działa aplikacja.
  public static func background(label: String = "com.receptionos.moduleone.multiplayer.keychain") -> MultiplayerVaultQueue {
    let q = DispatchQueue(label: label, qos: .userInitiated)
    return MultiplayerVaultQueue { work, done in
      q.async {
        let r = work()
        DispatchQueue.main.async { done(r) }
      }
    }
  }
}

public final class MultiplayerController {
  public let vault: MultiplayerVault
  private let sink: RemoteFrameSink
  private let flag: () -> Bool
  private let displayName: () -> String
  private let checkBundle: (@escaping (KeyGateDecision) -> Void) -> Void
  private let log: (String) -> Void
  /// Czy aplikacja ma panel, którym człowiek zapisuje `switch-v1`. Bez niego tylko `enabled:false`.
  public let panelShipped: Bool

  /// Ostatnie `n` wysłanej ramki `multiplayer.state`.
  public private(set) var lastN: Int64 = 0
  /// Ostatni odczyt sejfu (dla panelu; bez wartości klucza poza `.ready`).
  public private(set) var vaultState: MultiplayerVaultState = .empty
  /// Decyzja bramki klucza dla bieżącego dziecka (nil = jeszcze nie sprawdzano).
  public private(set) var gateDecision: KeyGateDecision?
  public private(set) var selfAddress: String?
  public private(set) var selfLogin: String?
  public var onChange: (() -> Void)?

  /// Stan dla panelu, rozdzielony na trzy rzeczy: czy sekcję w ogóle pokazywać (flaga), czy funkcja jest włączona
  /// na tym Macu (to, co idzie do usługi), i co jest w pęku kluczy.
  public struct Status: Equatable, Sendable {
    public var sectionVisible: Bool
    public var enabledOnThisMac: Bool
    public var vault: MultiplayerVaultState
    /// Wyłączenie działa, ale `enabled:false` nie jest jeszcze zapisane w pęku (czeka na ponowienie).
    public var disablePending: Bool
    /// Odczyt pęku kluczy w toku (np. systemowe okno pęku czeka na człowieka): nic nie jest włączone.
    public var awaitingKeychain: Bool = false
  }
  public var status: Status {
    Status(sectionVisible: flag(), enabledOnThisMac: wantEnabled && !reading, vault: vaultState,
           disablePending: disablePending, awaitingKeychain: reading)
  }

  /// Odczyt pęku kluczy w toku: do jego wyniku kontroler nic nie wysyła i niczego nie zgłasza jako włączone.
  public var awaitingKeychain: Bool { reading }
  /// W tym przebiegu aplikacji był już odczyt pęku, więc `vaultState` mówi prawdę o pęku (sprzed ostatniego gestu).
  public var vaultKnown: Bool { haveRead }
  /// Ponowny odczyt pęku przy Multiplayerze włączonym przed nim (gest w panelu, okno pęku czeka na człowieka):
  /// skrzynka i powiadomienia przeczekują zamiast gasnąć. Nic nie jest w tym czasie wysyłane. Wyłączenie i reset
  /// klucza gestem zdejmują ten stan od razu.
  public var inboxHolds: Bool { reading && wantEnabled && !disablePending }
  /// Multiplayer widać na tym Macu: włączony albo w ponownym odczycie pęku przy włączonym (`inboxHolds`, np. Enter
  /// w polu wątku czyta pęk przed wysyłką). Bramka widoczności powierzchni (People, sowa, pole wiadomości, okno po
  /// prawej), nie akcji: do wyniku odczytu nic nie wychodzi (panel odkłada gest), a wyłączenie i reset klucza gestem
  /// gaszą ją od razu. Bez niej każdy gest na ekranie osoby zamykał pole, okno i sowę, a odłożony gest przepadał.
  public var shownOnThisMac: Bool {
    let s = status
    return s.sectionVisible && (s.enabledOnThisMac || inboxHolds) && !s.disablePending
  }

  /// Obserwator początku i końca każdego odczytu pęku (panele Ustawień i karty pytania; słabe odniesienie do
  /// właściciela, więc zamknięty panel znika z listy sam).
  public func observe(_ owner: AnyObject, _ f: @escaping () -> Void) {
    observers.removeAll { $0.owner == nil || $0.owner === owner }
    observers.append(Observer(owner: owner, f: f))
  }
  private struct Observer {
    weak var owner: AnyObject?
    let f: () -> Void
  }
  private var observers: [Observer] = []
  private func readChanged() {
    observers.removeAll { $0.owner == nil }
    for o in observers { o.f() }
  }
  /// Wynik każdego odczytu sejfu (spięcie aplikacji zapamiętuje włączony przełącznik jako gest).
  public var onVaultRead: ((MultiplayerVaultState) -> Void)?

  private var generation = 0
  private var helloSeen = false
  private var sentKeyId: String?
  private var checking = false
  private var lastSent: MultiplayerStateInput?
  /// Wyłączenie gestem, którego nie udało się jeszcze zapisać w pęku. Do czasu zapisu odmowa trzyma się w pamięci:
  /// usługa dostaje `enabled:false`, a odblokowany pęk z dawnym `enabled:true` nie włącza niczego bez nowego gestu.
  /// Utrwalona poza pękiem kluczy (`pendingStore`), więc przeżywa restart aplikacji; zdejmuje ją udany zapis albo
  /// nowy gest włączenia. Każdy odczyt sejfu próbuje dopisać `enabled:false` (kierunek bezpieczny, bez gestu).
  private var disablePending = false {
    didSet { if disablePending { pendingStore?.set(true, forKey: Self.pendingKey) } else { pendingStore?.removeObject(forKey: Self.pendingKey) } }
  }
  private let pendingStore: FlagStorage?
  /// Klucz UserDefaults niezapisanego wyłączenia.
  public static let pendingKey = "multiplayer.disablePending"
  private var lastSentN: Int64 = 0
  /// Czy ostatnie wyliczenie dopuściło włączenie (dla panelu).
  private var wantEnabled = false
  private let vaultQueue: MultiplayerVaultQueue
  /// Odczyt pęku w toku. Jedno pytanie naraz: kolejne wywołania w tym czasie nie zaczynają drugiego odczytu.
  private var reading = false
  /// W tym przebiegu aplikacji był już odczyt pęku (wynik w `vaultState`).
  private var haveRead = false
  /// Aplikacja się zamyka: żadnego nowego odczytu ani ramki.
  private var closed = false
  /// Gest zapisał w pęku w czasie odczytu w tle: wynik tego odczytu jest starszy od zapisu.
  private var staleRead = false

  public init(vault: MultiplayerVault, sink: RemoteFrameSink, flag: @escaping () -> Bool,
              displayName: @escaping () -> String,
              checkBundle: @escaping (@escaping (KeyGateDecision) -> Void) -> Void,
              log: @escaping (String) -> Void = { _ in },
              panelShipped: Bool = false,
              pendingStore: FlagStorage? = nil,
              vaultQueue: MultiplayerVaultQueue = .inline) {
    self.vault = vault
    self.vaultQueue = vaultQueue
    self.pendingStore = pendingStore
    disablePending = (pendingStore?.object(forKey: Self.pendingKey) as? Bool) ?? false
    self.panelShipped = panelShipped
    self.sink = sink
    self.flag = flag
    self.displayName = displayName
    self.checkBundle = checkBundle
    self.log = log
  }

  // MARK: zdarzenia

  /// Wywołanie zwrotne `RemoteController` zaraz po wysłaniu `remote.hello` (nowe dziecko usługi).
  public func helloSent() {
    generation += 1
    helloSeen = true
    sentKeyId = nil
    checking = false
    gateDecision = nil
    lastSent = nil
    // Nowe dziecko nie ma jeszcze klucza.
    wantEnabled = false
    pump()
  }

  /// Wynik sondy Tailscale (`TailscaleProbe.identity`); ramka tylko, gdy coś się zmieniło.
  public func setSelf(address: String?, login: String?) {
    let a = MultiplayerFields.address(address), l = MultiplayerFields.login(login)
    guard a != selfAddress || l != selfLogin else { return }
    selfAddress = a
    selfLogin = l
    pump()
  }

  /// Ponowny odczyt flagi i sejfu (zmiana flagi). Przed pierwszym `remote.hello` nic nie czyta (cichy start).
  public func refresh() { pump(reread: true) }

  /// Otwarcie ekranu Multiplayer w Ustawieniach albo `Check again` (gest): jeden odczyt pęku w tle, także przed
  /// pierwszym `remote.hello`. W czasie odczytu nic nowego.
  public func readByGesture() { gestureRead() }

  /// Zamykanie aplikacji: od teraz żadnego odczytu pęku ani ramki; wiszący odczyt nie jest wstrzymywany ani
  /// oczekiwany, jego wynik przepada.
  public func close() {
    guard !closed else { return }
    closed = true
    log(reading ? "mp.close read-abandoned" : "mp.close")
  }

  // MARK: gesty panelu (nigdy przy starcie aplikacji ani po restarcie dziecka)

  // Gesty panelu piszą w pęku od razu, na wątku wołającego (odpowiedź na kliknięcie człowieka). Gest w czasie
  // odczytu w tle czyni ten odczyt nieaktualnym: jego wynik przepada, a po nim pada jeden świeży odczyt.

  @discardableResult public func enableFromPanel() -> MultiplayerVaultError? {
    if reading { staleRead = true }
    disablePending = false
    let r = vault.enable()
    gestureRead()
    if case let .failure(e) = r { return e }
    return nil
  }

  @discardableResult public func disableFromPanel() -> MultiplayerVaultError? {
    disablePending = true
    wantEnabled = false
    if reading { staleRead = true }
    let r = vault.disable()
    if case .success = r { disablePending = false }
    gestureRead()
    if case let .failure(e) = r { return e }
    return nil
  }

  /// `Try again`: ponowny odczyt pęku kluczy, nic nie powstaje. Niezapisane wyłączenie próbuje zapisać ponownie.
  public func tryAgain() {
    gestureRead()
  }

  /// `Reset key…` po potwierdzeniu w panelu.
  @discardableResult public func resetKeyFromPanel() -> MultiplayerVaultError? {
    if reading { staleRead = true }
    // Nowy klucz dociera dopiero do następnego dziecka: do tego czasu nic nie jest włączone.
    wantEnabled = false
    let r = vault.resetKey()
    gestureRead()
    if case let .failure(e) = r { return e }
    return nil
  }

  /// Świeży odczyt po geście panelu. Po `remote.hello` przez `pump` (ramki po wyniku); przed nim sam odczyt w tle,
  /// żeby panel pokazał prawdziwy stan pęku. Jedno pytanie naraz.
  private func gestureRead() {
    guard !closed else { return }
    if helloSeen { pump(reread: true); return }
    guard flag(), panelShipped, !reading else { return }
    readVault()
  }

  // MARK: ramki

  /// - Parameter reread: gest człowieka prosi o świeży odczyt pęku; bez niego (start dziecka, sonda) wystarcza
  ///   ostatni odczyt w tym przebiegu aplikacji.
  private func pump(reread: Bool = false) {
    guard !closed, helloSeen else { return }
    guard flag() else {
      // Flaga zdjęta po wysłaniu ramek temu dziecku: jedno `enabled:false`. Bez wcześniejszych ramek: nic.
      if let last = lastSent, last.enabled { send(MultiplayerStateInput(enabled: false, selfAddress: selfAddress,
                                                                        displayName: displayName(), selfLogin: selfLogin)) }
      return
    }
    guard panelShipped else {
      send(MultiplayerStateInput(enabled: false, selfAddress: selfAddress, displayName: displayName(), selfLogin: selfLogin))
      return
    }
    // Odczyt w toku: jego wynik dokończy ten przebieg. Bez drugiego pytania i bez ramki do tego czasu.
    if reading { return }
    if reread || !haveRead {
      readVault()
      return
    }
    var enabled = false
    if !disablePending, let key = vaultState.keyToSend {
      guard let gate = gateDecision else {
        startBundleCheck()
        return
      }
      if gate.allowed {
        if sentKeyId == nil {
          do {
            let frame = try MultiplayerFrames.key(key)
            let gen = generation, id = key.keyId
            sentKeyId = id
            sink.send(frame) { [weak self] ok in
              // Klucz nie dotarł do tego dziecka: nie jest wysłany, a stan trzeba policzyć i wysłać od nowa.
              guard let self, !ok, gen == self.generation, self.sentKeyId == id else { return }
              self.sentKeyId = nil
              self.lastSent = nil
              self.log("mp.frame key-write-failed")
              self.onChange?()
            }
            log("mp.key sent")
          } catch { log("mp.frame key-failed") }
        }
        if let id = sentKeyId, id == key.keyId { enabled = true }
        else if sentKeyId != nil { log("mp.key restart-needed") }
      }
    }
    wantEnabled = enabled
    send(MultiplayerStateInput(enabled: enabled, selfAddress: selfAddress, displayName: displayName(), selfLogin: selfLogin))
  }

  /// Odczyt sejfu poza wątkiem kontrolera. Każdy odczyt próbuje najpierw dopisać niezapisane wyłączenie.
  private func readVault() {
    reading = true
    let tryDisable = disablePending
    let vault = self.vault
    log("mp.vault read")
    onChange?()
    readChanged()
    vaultQueue.perform({
      var saved = false
      if tryDisable, case .success = vault.disable() { saved = true }
      return MultiplayerVaultRead(state: vault.load(), disableSaved: saved)
    }, { [weak self] r in self?.vaultRead(r) })
  }

  private func vaultRead(_ r: MultiplayerVaultRead) {
    reading = false
    guard !closed else { return }
    if staleRead {
      // Gest zapisał w pęku w trakcie: ten wynik jest sprzed zapisu. Jeden świeży odczyt (skutek gestu).
      staleRead = false
      log("mp.vault read-stale")
      gestureRead()
      if !reading { readChanged() }
      return
    }
    haveRead = true
    if r.disableSaved, disablePending { disablePending = false; log("mp.vault disable-saved") }
    let st = r.state
    if st != vaultState { log("mp.vault state=\(st.className)"); vaultState = st }
    onVaultRead?(st)
    onChange?()
    readChanged()
    pump()
  }

  private func startBundleCheck() {
    guard !checking else { return }
    checking = true
    let gen = generation
    checkBundle { [weak self] d in
      guard let self, gen == self.generation else { return }
      self.checking = false
      self.gateDecision = d
      if case let .deny(why) = d { self.log("mp.bundle denied=\(why)") }
      self.pump()
    }
  }

  /// Ramka stanu. `lastSent` znaczy „ostatnia ramka przekazana do zapisu i niezgłoszona jako nieudana”: porażka
  /// zapisu najnowszej ramki zdejmuje znacznik, więc następny odczyt wyśle ją ponownie. Wynik starszej ramki nie
  /// rusza nowszej (kolejność na rurze zostaje, ostatnia wysłana jest ostatnia zapisana).
  private func send(_ s: MultiplayerStateInput) {
    guard s != lastSent else { return }
    lastN += 1
    do {
      let n = lastN, gen = generation
      let frame = try MultiplayerFrames.state(n: n, s)
      lastSent = s
      lastSentN = n
      sink.send(frame) { [weak self] ok in
        guard let self, !ok, gen == self.generation, self.lastSentN == n else { return }
        self.lastSent = nil
        self.log("mp.frame state-write-failed")
        self.onChange?()
      }
    } catch { log("mp.frame state-failed") }
    onChange?()
  }
}
