// Klient telemetrii aplikacji (bez AppKit, testowany na atrapach w `TelemetryClientTests`). Sam nigdy nie łączy się
// z siecią poza pętlą zwrotną: zdarzenia zgłasza usłudze (`POST /api/telemetry/event`, nagłówek `X-MC-Dock: 1`),
// a gdy usługa nie odpowiada, dopisuje wiersz do kolejki na dysku, którą wyśle usługa po starcie.
//
// Raporty są domyślnie włączone. Zanim cokolwiek powstanie (żądanie albo wiersz kolejki), muszą być spełnione
// wszystkie warunki naraz:
//   · usługa potwierdziła, że ta budowa w ogóle zbiera (`active` w `GET /api/telemetry/status`; pusty token, obcy
//     kanał i piaskownica dają `false`). Do pierwszej odpowiedzi zdarzenia czekają w pamięci (najwyżej `pendingMax`);
//   · pęk kluczy jest odczytany, a informacja pokazana w wersji wymaganej przez schemat (zapis w pęku albo w pliku
//     stanu, `TelemetryDefault`); zapis powstaje w chwili, gdy informacja stanęła na ekranie (`acknowledgeNotice`);
//   · nic nie wyłącza: wpis w pęku z `enabled:false`, plik blokady, wyłączająca zmienna środowiskowa, `enabled:false`
//     w pliku stanu, wyłączenie widziane przez usługę. Pusty albo nieczytelny pęk sam niczego nie wyłącza.
// Każde wyłączenie widziane po drodze (plik blokady, plik stanu, `offSeen` usługi, gest) trafia do pęku i do pliku
// stanu na stałe, zanim cokolwiek je pokaże albo wyśle ramkę; gdy zapis w pęku się nie uda, wyłączenie trzyma pamięć
// (ramki mówią „wyłączone”, nic nie wychodzi) i zapis jest ponawiany. Wraca do „włączone” wyłącznie gestem w Ustawieniach
// (`setByGesture`), i tylko po wyłączeniach, które człowiek widział przy ostatnim rysowaniu Ustawień
// (`aboutInput()`): gest zdejmuje z pliku stanu wyłącznie wyłączenie o tym identyfikatorze, a ramka
// „włączone” potwierdza usłudze identyfikator jej wyłączenia (`offAck`). Wyłączenie zobaczone później (przez
// aplikację albo przez usługę) ma inny identyfikator i wygrywa z gestem. Stan usługi jest czytany także w tle
// (`backgroundRefresh`, co `statusInterval`), niezależnie od otwartych Ustawień.
// Aplikacja nie tworzy identyfikatora instalacji (robi to wyłącznie usługa przy otwartej bramce).
//
// Ramki do usługi idą rurą stdin nadzorcy (`RemoteFrameSink`), po każdym `remote.hello`:
//   · `{t:"telemetry.state", v:1, n, enabled, noticeShown, noticeVersion, offAck?, offId?}`, `n` rośnie ściśle
//     w obrębie życia aplikacji; `offAck` = identyfikator wyłączenia usługi potwierdzony gestem dla tego dziecka;
//     `offId` = identyfikator wyłączenia zapisanego w aplikacji (tylko przy „wyłączone”);
//   · `{t:"telemetry.key", v:1, key}` raz na dziecko, tylko gdy ta budowa zbiera (klucz pieczęci z pęku, tworzony
//     przy pierwszej potrzebie). Treść tej ramki nigdy nie trafia do logu.
// Settings › About i informacja o raportach: `aboutInput` (stan z powodem wyłączenia), `acknowledgeNotice` (zapis
// „informacja pokazana” z wersją informacji ze schematu, dopiero potem cokolwiek może wyjść), `setByGesture`,
// `resetInstallId` (trasa tylko dla aplikacji).
// Log tylko klasami. Wątek: jeden (główny w aplikacji); adapter transportu przenosi odpowiedzi na ten wątek.
import Foundation

public protocol TelemetryTransport: AnyObject {
  /// `GET http://127.0.0.1:<port><path>` z `X-MC-Dock: 1`; `status` nil = brak odpowiedzi.
  func get(path: String, completion: @escaping (_ status: Int?, _ body: Data) -> Void)
  /// `POST` z ciałem JSON i `X-MC-Dock: 1`; `status` nil = brak odpowiedzi.
  func postJSON(path: String, body: Data, completion: @escaping (_ status: Int?) -> Void)
  /// To samo z ciałem odpowiedzi (podgląd i wysyłka zgłoszenia).
  func postJSONBody(path: String, body: Data, completion: @escaping (_ status: Int?, _ body: Data) -> Void)
}

public extension TelemetryTransport {
  /// Domyślnie bez ciała odpowiedzi (atrapy, które go nie potrzebują).
  func postJSONBody(path: String, body: Data, completion: @escaping (_ status: Int?, _ body: Data) -> Void) {
    postJSON(path: path, body: body) { completion($0, Data()) }
  }
}

public final class TelemetryClient {
  /// Sejf przełącznika. Każdy dostęp z zewnątrz (zapis poza klientem) unieważnia stan trzymany w pamięci, więc klient
  /// nigdy nie działa na starszym stanie niż ten zapisany przez kogoś innego.
  public var vault: TelemetryVault {
    cachedSwitch = nil
    return switchVault
  }
  private let switchVault: TelemetryVault
  public let files: TelemetryFiles
  private let transport: TelemetryTransport
  private let sink: RemoteFrameSink
  private let env: () -> [String: String]
  private let now: () -> Date
  private let log: (String) -> Void
  /// Właściwości wspólne, które podaje aplikacja (wersja, numer budowy, wersja systemu); sprawdzane jak każde inne.
  private let common: [TelemetryProperty: TelemetryValue]

  public static let pendingMax = 20
  /// Ile razy w życiu aplikacji wolno zgłosić ten sam błąd obsługiwany (miejsce + klasa).
  public static let perErrorMax = 5

  /// Odpowiedź usługi o tej budowie: nil = jeszcze nie wiadomo, false = nic nie zbiera.
  public private(set) var serviceActive: Bool?
  /// Ostatnia odpowiedź `GET /api/telemetry/status`; nil = usługa nie odpowiedziała przy ostatnim pytaniu.
  public private(set) var lastStatus: TelemetryServiceStatus?
  /// Zmiana stanu widocznego w Ustawieniach (odpowiedź usługi, gest, informacja pokazana).
  public var onChange: (() -> Void)?
  /// Co stanu usługi czytać w tle (`backgroundRefresh`).
  public static let statusInterval: TimeInterval = 20

  /// Wyłączenia widoczne przy ostatnim rysowaniu Settings › About (`aboutInput()`): tylko je zdejmuje gest „włącz”.
  struct ShownOff: Equatable {
    var fileOff = false
    var fileOffId: String?
    var serviceOffId: String?
  }
  private var shown = ShownOff()
  /// Wyłączenie usługi zdjęte gestem (ramka `offAck`). Odpowiedź usługi z tym samym identyfikatorem jest stara
  /// (sprzed ramki, bo ramka i pytanie idą różnymi drogami) i nie cofa gestu; każde inne wyłączenie się liczy.
  /// Zerowane przy każdym nowym dziecku usługi.
  private var ackedOffId: String?
  /// Wyłączenie widziane, ale niezapisane w pęku (błąd zapisu): pamięć trzyma „wyłączone”, zapis jest ponawiany.
  public private(set) var offUnsaved = false
  /// Identyfikator wyłączenia zapisanego w aplikacji (gest albo wpis w pęku), wysyłany w ramce „wyłączone”. Usługa
  /// zapisuje pod nim wyłączenie w pliku stanu; ramka bez niego (pusty pęk, sama zmienna) niczego tam nie zapisuje.
  /// Gest „włącz” zdejmuje wyłączenie z tym identyfikatorem także wtedy, gdy Ustawienia nie zdążyły go narysować.
  private var ownOffId: String?
  private var lastSentOffId: String?
  /// Ostatnie `n` wysłanej ramki `telemetry.state`.
  public private(set) var lastN: Int64 = 0
  private var lastSentState: TelemetrySwitchRecord?
  private var keySent = false
  private var pending: [(String, [String: TelemetryJSON])] = []
  private var errorCounts: [String: Int] = [:]
  /// Przełącznik z pęku kluczy trzymany w pamięci: jeden odczyt zamiast odczytu przy każdym zdarzeniu (każdy odczyt
  /// pęku na wątku głównym może skończyć się monitem). Zerowany po każdym własnym zapisie i przy nowym dziecku usługi.
  private var cachedSwitch: TelemetrySwitchState?

  /// Stan przełącznika (z pamięci; z pęku tylko przy pierwszym użyciu po zapisie albo nowym dziecku usługi).
  private func switchState() -> TelemetrySwitchState {
    if let c = cachedSwitch { return c }
    let st = switchVault.load()
    cachedSwitch = st
    return st
  }

  /// Po zapisie w pęku następny odczyt idzie do pęku.
  private func switchWritten() { cachedSwitch = nil }

  public init(vault: TelemetryVault, files: TelemetryFiles, transport: TelemetryTransport, sink: RemoteFrameSink,
              env: @escaping () -> [String: String], common: [TelemetryProperty: TelemetryValue] = [:],
              now: @escaping () -> Date = Date.init, log: @escaping (String) -> Void = { _ in }) {
    self.switchVault = vault
    self.files = files
    self.transport = transport
    self.sink = sink
    self.env = env
    self.common = common
    self.now = now
    self.log = log
  }

  // MARK: bramka po stronie aplikacji

  /// Wyłączenie widziane przez aplikację: najpierw zapis w pęku, potem ramka stanu. Błąd zapisu zostawia
  /// „wyłączone” w pamięci (`offUnsaved`); każde następne wyłączenie albo odczyt ponawia zapis.
  private func noteOff() {
    if switchState().record?.enabled == false {
      offUnsaved = false
    } else {
      offUnsaved = !switchVault.recordOff()
      switchWritten()
      // Zapis, którego nie da się odczytać z powrotem (pęk odmawia odczytu), nie jest zapisem.
      if !offUnsaved, !TelemetryDefault.vaultOff(switchState()) { offUnsaved = true }
      log(offUnsaved ? "tel.vault off-unsaved" : "tel.vault off-saved")
    }
    sendState()
  }

  /// Wyłącznik widziany teraz (plik blokady, zmienna, plik stanu); plik blokady i plik stanu trafiają do pęku.
  private func offNow() -> Bool {
    if files.lockPresent() || files.readState().off {
      noteOff()
      return true
    }
    if offUnsaved { noteOff() }
    return TelemetryEnv.off(env()) != nil
  }

  /// Czy wolno teraz zbierać (bez warunku odpowiedzi usługi).
  public var switchAllows: Bool {
    let off = offNow()
    return !off && !offUnsaved
      && TelemetryDefault.collecting(switchState(), ready: switchVault.isReady, files.readState())
  }

  /// Czy wolno otworzyć raport awarii systemu: tylko gdy usługa potwierdziła, że ta budowa zbiera, i raporty są
  /// włączone. Inaczej aplikacja nie zagląda do raportów wcale.
  public var mayReadCrashReports: Bool { serviceActive == true && switchAllows }

  // MARK: zdarzenia

  /// Zdarzenie ze schematu. Właściwość spoza schematu albo wartość spoza typu = zdarzenie nie powstaje; `$exception`
  /// nie powstaje tą drogą wcale (`TelemetrySchema.properties` zwraca nil).
  public func emit(_ event: TelemetryEvent, _ props: [TelemetryProperty: TelemetryValue] = [:]) {
    guard let p = TelemetrySchema.properties(event, props) else { log("tel.event rejected"); return }
    submit(event.rawValue, p)
  }

  /// Błąd obsługiwany: miejsce i klasa wyłącznie z enumów (kompilator nie przyjmie tu napisu z opisu błędu).
  public func noteError(site: TelemetrySite, class cls: TelemetryErrorClass) {
    let key = "\(site.rawValue)|\(cls.name)"
    let seen = errorCounts[key, default: 0]
    guard seen < Self.perErrorMax else { return }
    errorCounts[key] = seen + 1
    guard let p = TelemetryException.properties(origin: "app_handled", type: cls, errorClass: cls, site: site, handled: true) else { return }
    submit(TelemetryEvent.exception.rawValue, p)
  }

  /// Awaria z raportu systemu (tylko dozwolone pola, `TelemetryCrashReport`).
  public func noteCrash(_ s: TelemetryCrashSummary) {
    guard let p = s.properties else { return }
    submit(TelemetryEvent.exception.rawValue, p)
  }

  /// Właściwości wspólne podane przez aplikację, każda sprawdzona typem ze schematu; wartość spoza typu wypada
  /// (zdarzenie idzie bez niej).
  private func withCommon(_ event: String, _ p: [String: TelemetryJSON]) -> [String: TelemetryJSON] {
    guard let ev = TelemetryEvent(rawValue: event) else { return p }
    var out = p
    for (k, v) in common where out[k.rawValue] == nil {
      if let s = TelemetrySchema.spec(ev, k), let j = TelemetrySchema.check(v, s) { out[k.rawValue] = j }
    }
    return out
  }

  private func submit(_ event: String, _ props: [String: TelemetryJSON]) {
    guard serviceActive != false, switchAllows else { return }
    let p = withCommon(event, props)
    guard serviceActive == true else {
      if pending.count < Self.pendingMax { pending.append((event, p)) }
      return
    }
    deliver(event, p)
  }

  private func deliver(_ event: String, _ props: [String: TelemetryJSON]) {
    let body = TelemetryJSON.object(["event": .string(event), "properties": .object(props)])
    guard let data = try? JSONSerialization.data(withJSONObject: body.foundation) else { return }
    let at = now()
    transport.postJSON(path: "/api/telemetry/event", body: data) { [weak self] status in
      guard let self else { return }
      if status == nil { self.writeOutbox(event, props, at: at, buildActive: self.serviceActive == true) }
    }
  }

  /// Wiersz kolejki od aplikacji (usługa nie odpowiada). Tylko gdy ta budowa zbiera i bramka aplikacji jest otwarta.
  private func writeOutbox(_ event: String, _ props: [String: TelemetryJSON], at: Date, buildActive: Bool) {
    guard buildActive, switchAllows else { return }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    f.timeZone = TimeZone(identifier: "UTC")
    let row: [String: Any] = ["v": 1, "src": "app", "event": event, "timestamp": f.string(from: at),
                              "properties": TelemetryJSON.object(props).foundation]
    guard let line = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
    log(files.appendOutbox(line) ? "tel.outbox appended" : "tel.outbox write-failed")
  }

  // MARK: usługa

  /// Usługa nie odpowiada (nadzorca w stanie awarii albo brak startu): zdarzenia czekające na odpowiedź trafiają
  /// do kolejki, ale tylko wtedy, gdy ta budowa zbierała przy poprzednim życiu (`lastKnownActive`). Czekają wyłącznie
  /// zdarzenia sprzed pierwszej odpowiedzi usługi (po odpowiedzi kolejka w pamięci jest pusta).
  public func serviceUnavailable(lastKnownActive: Bool) {
    let items = pending
    pending.removeAll()
    guard lastKnownActive else { return }
    for (e, p) in items { writeOutbox(e, p, at: now(), buildActive: true) }
  }

  /// Nowe dziecko usługi (zaraz po `remote.hello`): stan, potem pytanie o budowę, potem klucz. Potwierdzenie
  /// wyłączenia dotyczyło poprzedniego dziecka, więc nowe zaczyna bez niego.
  public func helloSent(completion: ((Bool?) -> Void)? = nil) {
    switchWritten()
    keySent = false
    lastSentState = nil
    lastSentOffId = nil
    ackedOffId = nil
    sendState()
    refreshStatus(completion: completion)
  }

  /// Odczyt stanu usługi w tle (zegar w aplikacji, co `statusInterval`), także przy zamkniętych Ustawieniach.
  /// Budowa, która nie zbiera, i usługa, która jeszcze nie odpowiedziała, nie są pytane.
  public func backgroundRefresh() {
    guard serviceActive == true else { return }
    refreshStatus()
  }

  /// `GET /api/telemetry/status`: czy budowa zbiera i czy usługa widziała wyłączenie. Wyłączenie inne niż zdjęte
  /// gestem trafia do pęku, zanim odpowiedź stanie się widoczna (`lastStatus`, `onChange`).
  public func refreshStatus(completion: ((Bool?) -> Void)? = nil) {
    transport.get(path: "/api/telemetry/status") { [weak self] status, body in
      guard let self else { return }
      guard status == 200, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
        self.log("tel.status unreachable")
        self.lastStatus = nil
        completion?(self.serviceActive)
        self.onChange?()
        return
      }
      let active = TelemetryFiles.strictBool(o["active"]) == true
      var st = TelemetryServiceStatus(json: o)
      if let s = st, s.offSeen {
        if let id = s.offId, id == self.ackedOffId { st?.offSeen = false } else { self.noteOff() }
      }
      self.lastStatus = st
      self.serviceActive = active
      if active {
        if case .none = self.switchState() {
          self.switchVault.adoptInstallerChoice(self.files.readState())
          self.switchWritten()
        }
        _ = self.offNow()
        self.sendState()
        self.sendKey()
        let items = self.pending
        self.pending.removeAll()
        for (e, p) in items where self.switchAllows { self.deliver(e, p) }
      } else {
        self.pending.removeAll()
        self.sendState()
      }
      completion?(active)
      self.onChange?()
    }
  }

  // MARK: Settings › About i informacja

  /// Stan dla Ustawień i wiersza informacji. Plik blokady i `enabled:false` w pliku stanu, zobaczone tutaj, trafiają
  /// do pęku na stałe (kierunek bezpieczny, także w budowie, która nie zbiera). Z tego stanu rysuje się Settings ›
  /// About, więc zapamiętane tu wyłączenia to te, które może zdjąć następny gest „włącz”.
  public func aboutInput() -> TelemetryAboutInput { aboutState(remember: true) }

  /// Stan bez zapamiętania jako widziany (wiersz informacji, sprawdzenie w geście).
  private func aboutState(remember: Bool) -> TelemetryAboutInput {
    let lock = files.lockPresent()
    let file = files.readState()
    if lock || file.off || offUnsaved { noteOff() }
    if remember {
      shown = ShownOff(fileOff: file.off, fileOffId: file.offId,
                       serviceOffId: lastStatus?.offSeen == true ? lastStatus?.offId : nil)
    }
    var v = switchState()
    if offUnsaved {
      // Wyłączenie niezapisane w pęku jest wyłączeniem jak wpis z `enabled:false`.
      let r = v.record
      v = .record(TelemetrySwitchRecord(enabled: false, noticeShown: r?.noticeShown ?? false, noticeVersion: r?.noticeVersion ?? 0))
    }
    return TelemetryAboutInput(status: lastStatus, vault: v, lockFile: lock, fileOff: file.off, envVar: TelemetryEnv.off(env()),
                               fileNotice: file.noticeSeen(), vaultReady: switchVault.isReady)
  }

  /// Czy linia informacji ma stanąć (pierwszy ekran „Get started”, „What's new”): usługa potwierdziła, że budowa
  /// zbiera, nic nie wyłącza, a informacji nie pokazano.
  public var noticeNeeded: Bool { TelemetryNotice.needed(aboutState(remember: false)) }

  /// Informacja stanęła na ekranie: zapis „informacja pokazana” z wersją ze schematu w pęku i w pliku stanu (każdy
  /// z nich wystarcza, więc pusty albo nieczytelny pęk nie blokuje raportów), potem ramka stanu. Tylko w budowie,
  /// która zbiera; dopiero od tej chwili cokolwiek może wyjść, i tylko wtedy, gdy nic nie wyłącza. Wybór
  /// włączone/wyłączone zostaje bez zmian.
  @discardableResult public func acknowledgeNotice() -> Bool {
    guard lastStatus?.active == true, switchVault.isReady else { return false }
    let inVault = switchVault.markNoticeShown()
    switchWritten()
    let inFile = files.markNoticeShown(version: TelemetrySchema.noticeVersion)
    let ok = inVault || inFile
    log(ok ? "tel.notice shown" : "tel.notice save-failed")
    if ok, !(inVault && inFile) { log(inVault ? "tel.notice file-unsaved" : "tel.notice vault-unsaved") }
    sendState()
    onChange?()
    return ok
  }

  /// Gest w Settings › About. Przy budowie, która nie zbiera, pliku blokady albo zmiennej nic się nie zmienia (wiersz
  /// jest wyszarzony).
  /// Włączenie zapisuje też informację jako pokazaną: przy przełączniku stoją oba zdania albo zdanie o koszcie
  /// po informacji widzianej wcześniej. Zdejmuje wyłącznie wyłączenia widoczne przy ostatnim rysowaniu Ustawień:
  /// wyłączenie w pliku stanu albo w usłudze, którego człowiek nie widział, wygrywa (nic się nie zmienia, wiersz
  /// pokazuje „off”). Widziane wyłączenie z pliku stanu gest zdejmuje z pliku, zanim wyjdzie ramka „włączone”;
  /// zatrzask usługi zdejmuje ramka z „wyłączone” na „włączone” z jego identyfikatorem. Gdy pliku nie da się
  /// poprawić, nic się nie zmienia. Wyłączenie, którego nie da się zapisać w pęku, trzyma pamięć (`offUnsaved`).
  @discardableResult public func setByGesture(_ on: Bool) -> Bool {
    let seen = shown
    let i = aboutState(remember: false)
    guard i.status?.active != false, !i.lockFile, i.envVar == nil else { return false }
    // Wyłączenie z identyfikatorem aplikacji to to, które człowiek zrobił sam (albo widział jako „off” z pęku): gest
    // je zdejmuje, nawet gdy Ustawienia nie zdążyły się przerysować po zapisie usługi.
    let own = ownOffId
    let file = files.readState()
    let ownFile = own != nil && file.off && file.offId == own
    let serviceOff = lastStatus?.offSeen == true ? lastStatus?.offId : nil
    let ownService = own != nil && serviceOff == own
    if on {
      let unseenFile = file.off && !(seen.fileOff && file.offId == seen.fileOffId) && !ownFile
      let unseenService = lastStatus?.offSeen == true && serviceOff != seen.serviceOffId && !ownService
      if unseenFile || unseenService {
        log("tel.switch gesture on unseen-off")
        onChange?()
        return false
      }
      if !files.clearOff(expectedOffId: ownFile ? own : seen.fileOffId) {
        log("tel.switch gesture on file-failed")
        return false
      }
    }
    var ok = switchVault.setEnabledByGesture(on)
    switchWritten()
    if !on { offUnsaved = !ok || !TelemetryDefault.vaultOff(switchState()) }
    if on, ok {
      offUnsaved = false
      // Potwierdzenie trafia w zatrzask usługi: jej identyfikator, gdy człowiek go widział; wyłączenie zapisane przez
      // aplikację w pliku stanu usługa zatrzaskuje pod tym samym identyfikatorem.
      ackedOffId = ownService ? own : seen.serviceOffId ?? (ownFile ? own : nil) ?? (seen.fileOff ? seen.fileOffId : nil) ?? own
      ownOffId = nil
      if var s = lastStatus, s.offSeen, let id = s.offId, id == ackedOffId { s.offSeen = false; lastStatus = s }
      let inVault = switchVault.markNoticeShown()
      switchWritten()
      let inFile = files.markNoticeShown(version: TelemetrySchema.noticeVersion)
      ok = inVault || inFile
    }
    log("tel.switch gesture \(on ? "on" : "off") \(ok ? "saved" : "save-failed")")
    sendState()
    onChange?()
    return ok
  }

  /// `POST /api/telemetry/reset-id` (trasa tylko dla procesu aplikacji); potem świeży stan.
  public func resetInstallId(completion: @escaping (Bool) -> Void) {
    transport.postJSON(path: "/api/telemetry/reset-id", body: Data("{}".utf8)) { [weak self] status in
      guard let self else { return }
      self.log("tel.reset-id \(status == 200 ? "ok" : "failed")")
      self.refreshStatus { _ in completion(status == 200) }
    }
  }

  /// Ramka stanu, gdy się zmieniła od ostatniej wysłanej do tego dziecka. Wyłączenie niezapisane w pęku
  /// (`offUnsaved`) i zmienna wyłączająca widziana przez aplikację idą jako „wyłączone”: usługa może tej zmiennej nie
  /// widzieć (jej środowisko pochodzi z innej sondy albo z zapasu), a ma podjąć tę samą decyzję, którą pokazuje
  /// aplikacja. Zmienna nie trafia do pęku: po jej zdjęciu ramka znowu niesie zapis z pęku.
  public func sendState() {
    let st = switchState()
    let file = files.readState()
    // Raporty domyślnie włączone: ramka niesie „włączone”, gdy nikt nie wyłączył, i „informacja pokazana” z pęku albo
    // z pliku stanu; usługa podejmuje z niej tę samą decyzję co aplikacja. Pęk jeszcze nieodczytany = „wyłączone”
    // bez identyfikatora (nic nie zapisuje, a prawdziwy stan przychodzi następną ramką).
    var r = switchVault.isReady
      ? TelemetrySwitchRecord(enabled: !TelemetryDefault.vaultOff(st), noticeShown: TelemetryDefault.frameNoticeShown(st, file),
                              noticeVersion: TelemetryDefault.noticeVersion(st, file))
      : TelemetrySwitchRecord(enabled: false, noticeShown: false, noticeVersion: 0)
    // Wyłączenie zapisane w pęku albo widziane i niezapisane jest decyzją; „wyłączone” z samej zmiennej albo przed
    // odczytem pęku nią nie jest i idzie bez identyfikatora.
    let decided = offUnsaved || TelemetryDefault.vaultOff(st)
    if decided, ownOffId == nil { ownOffId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    // Decyzja „wyłączone” trafia też do pliku stanu, zanim wyjdzie ramka: nie zależy wtedy od pęku kluczy.
    if decided, !file.off, let id = ownOffId {
      log(files.writeOff(offId: id) ? "tel.file off-saved" : "tel.file off-unsaved")
    }
    if offUnsaved || TelemetryEnv.off(env()) != nil { r.enabled = false }
    let offId = !r.enabled && decided ? ownOffId : nil
    guard r != lastSentState || offId != lastSentOffId else { return }
    lastN += 1
    do {
      sink.send(try TelemetryFrames.state(n: lastN, r, offAck: r.enabled ? ackedOffId : nil, offId: offId))
      lastSentState = r
      lastSentOffId = offId
    } catch { log("tel.frame state-failed") }
  }

  /// Klucz pieczęci raz na dziecko. Woła go wyłącznie odpowiedź usługi z `active:true` (`refreshStatus`), więc
  /// budowa, która nie zbiera, klucza nie dostaje i nie tworzy.
  private func sendKey() {
    guard !keySent, let key = switchVault.sealKey(create: true) else { return }
    do {
      sink.send(try TelemetryFrames.key(key))
      keySent = true
      log("tel.frame key-sent")
    } catch { log("tel.frame key-failed") }
  }
}

public enum TelemetryFrames {
  /// `{t:"telemetry.state", v:1, n, enabled, noticeShown, noticeVersion, offAck?, offId?}` (dokładnie te klucze;
  /// `offAck` i `offId` tylko gdy są, `offId` wyłącznie przy „wyłączone”).
  public static func state(n: Int64, _ r: TelemetrySwitchRecord, offAck: String? = nil, offId: String? = nil) throws -> Data {
    struct F: Encodable {
      let t = "telemetry.state"; let v = 1; let n: Int64; let enabled: Bool; let noticeShown: Bool; let noticeVersion: Int
      let offAck: String?; let offId: String?
    }
    return try RemoteFrames.line(F(n: n, enabled: r.enabled, noticeShown: r.noticeShown, noticeVersion: r.noticeVersion,
                                   offAck: offAck.flatMap { TelemetryFileState.offId($0) },
                                   offId: r.enabled ? nil : offId.flatMap { TelemetryFileState.offId($0) }))
  }

  /// `{t:"telemetry.key", v:1, key}`; klucz o złej długości = błąd (nigdy nie wychodzi).
  public static func key(_ key: Data) throws -> Data {
    guard key.count == 32 else { throw RemoteFrameError.encodeFailed }
    struct F: Encodable { let t = "telemetry.key"; let v = 1; let key: String }
    return try RemoteFrames.line(F(key: B64URL.encode(key)))
  }
}

/// Fasada dla miejsc w aplikacji: wywołanie z dowolnego wątku, wykonanie na głównym. Bez klienta (testy, budowa
/// bez spięcia) nic się nie dzieje.
public enum Telemetry {
  public static var client: TelemetryClient?

  public static func emit(_ event: TelemetryEvent, _ props: [TelemetryProperty: TelemetryValue] = [:]) {
    DispatchQueue.main.async { client?.emit(event, props) }
  }

  public static func noteError(site: TelemetrySite, class cls: TelemetryErrorClass) {
    DispatchQueue.main.async { client?.noteError(site: site, class: cls) }
  }

  public static func errorClass(_ error: Error) -> TelemetryErrorClass { TelemetryErrors.errorClass(error) }
}
