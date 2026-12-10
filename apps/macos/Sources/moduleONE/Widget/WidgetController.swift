// Kontroler widgetu (WP-DESKTOP DT-4…DT-7, DT-13): spina obserwatora ekranów (`WidgetScreenWatcher`), maszynę stanów
// (`WidgetStateMachine`, MOCore), panel (`NotchPanel`) z widokiem SwiftUI (`WidgetView`), odczyt demona
// (`AgentsPoller` → `WidgetModel`), kolejkę alarmów (`AlarmFlow` + `AlarmController`, ack) i pamięć długości tury.
// Jeden zegar na terminy maszyny (najechanie, łaska, linia samoczynna). Wszystko na wątku głównym.
//
// Wpięcie (robi integrator, K0-29: jeden pisarz `AppDelegate`): `WidgetController.shared.start(port:)` po
// `startModule()` i przed `AppUpdater.shared.start()`; `WidgetController.shared.stop()` w `stopModule()` przed
// zatrzymaniem koordynatora. Klik w agenta prowadzi do jego terminala (UX1 P1: `POST /api/focus` z `open:false` przez
// `AgentFocusClient`; terminal w Obsidianie → Obsidian na wierzch, brak terminala → notka na 4 s, widget zostaje).
//
// Kierunek A „Jedna linia” (WP-MINIMAL-A; demon z polem `mine`):
// - treść = linie 26 pt (`WidgetLines`, MOCore): najechanie → do 3 linii wg pilności + „More · N”; „More” podmienia
//   treść (filtry, pełna lista, Recent, Clear finished); klik w linię z pytaniem albo zgodą rozkłada TYLKO ją (łaska
//   400 ms po zjechaniu); reszta linii = terminal agenta. Pod kursorem jedyna kontrolka: pinezka Follow;
// - sam z siebie widget pokazuje najwyżej jedną linię na 4 s (`WidgetAutoLines`): alarm, koniec ważnego workflowu,
//   powrót, odliczanie superagenta, notki. Kursor wstrzymuje. Bez OK: powrót potwierdza się sam po linii widzianej
//   (`POST /api/away/ack`), koniec workflowu zostaje znakiem w pasie do wejścia w terminal (sukces sam po 10 min);
// - narzędzia w prawym kliku (`WidgetMenus.swift`): linia (Follow · Auto · Stop turn · Close), linia superagenta
//   (Stop auto · Show log…), kropka i wiersz śledzonych (Follow · Keep open · Customize…), pas (Talk to Glauka ·
//   Keep open · Customize…), chip (Follow projektu);
// - rozmowa z Glauką otwarta → najechanie nie rozwija linii (sowa i linie nigdy razem).
// Demon sprzed R2 (bez `mine`): treść `ExpandedView` jak dawniej, alarm rozwija na `WidgetTiming.alarmMs`.
//
// R3 (W1, kontrakt R3 §9; S1–S6): skupienie (przeciąganie kropki taba, „Focus” / „Unfocus” w menu),
// lewe skrzydło (`WidgetLeftWing.compose`), „Stop turn” (`POST /api/interrupt`, teraz w menu), lease widza tylko przy
// rozłożonej linii z pytaniem/zgodą (`POST /api/viewer` co 8 s). FOLLOW (WP-FOLLOW-CUSTOMIZE §2–§5):
// pinezka = Follow, przeciąganie kropek, strony pasa z `widget-settings.json`, filtr projektu (teraz za „More”).
//
// Dziennik (K0-32): tylko klasy, bez nazw agentów, identyfikatorów, tekstów i nazw ekranów: `widget.show|hide`,
// `widget.daemon up|down`, `widget.alarm expand|line|quiet|no-bell`, `widget.focus ok app=<klasa>|<klasa>`,
// `widget.line show <rodzaj>|end`, `widget.wfend line|quiet|seen <via> <klasa>`, `widget.away line|ack <klasa>`,
// `widget.pin|answer|permission|focus-tab|interrupt|dismiss|tidy <klasa>`, `widget.lease ready=0|1`,
// `widget.focusmode …`, `widget.follow …`, `widget.filter set|clear|expired`, `widget.menu <rodzaj>`.
import AppKit
import Combine
import MOCore
import SwiftUI

final class WidgetController {
  static let shared = WidgetController()

  /// Bieżący model (pusty, gdy demon nie działa).
  /// Każda zmiana modelu ustawia opóźnienie najechania trybu (TEMPO 16.11: w obu trybach 0).
  private(set) var model: WidgetModel = .empty {
    didSet { machine.setHoverDelay(WidgetTiming.hoverDelayMs(mine: model.isMine)) }
  }
  private(set) var link: AgentsLink = .connecting
  private(set) var geometry: NotchGeometry?
  private(set) var machine = WidgetStateMachine()
  private(set) var flow = AlarmFlow()
  private(set) var turns = WidgetTurnMemory()
  /// Licznik akcji obserwowanego (iskra linii postępu, ANIM).
  private(set) var pulse = WidgetWingPulse()
  /// Stan widoku (to, co rysuje SwiftUI).
  private(set) var viewState = WidgetViewState.empty
  /// Zmiana modelu, łączności albo prezentacji (diagnostyka, testy palcem).
  var onUpdate: (() -> Void)?
  /// „Open board” (tylko tryb z tablicą testową, UX1 P2, treść sprzed R2).
  var onOpenBoard: ((_ agentId: String?) -> Void)?
  /// Migawka dla menu paska (WP-ONBOARDING2 §3.5): każda odebrana, nil przy zerwaniu łącza i przy `stop()`.
  var onSnapshotForMenu: ((AgentsSnapshot?) -> Void)?
  /// Wiersze agentów dla śladów sterowania z innego Twojego Maca (pusta lista przy zerwaniu łącza i przy `stop()`).
  var onAgents: (([WidgetAgent]) -> Void)?
  /// Wiersze pochodzenia po id agenta (Mac docelowy); bez Multiplayera puste, więc lista rysuje się jak dotąd.
  var trailOrigins: () -> [String: WidgetLineOrigin] = { [:] }
  /// Okno tablicy wolno otworzyć (tryb `testBoard`). Ustawia integrator.
  var boardAvailable = false { didSet { if boardAvailable != oldValue { refresh() } } }
  /// Klient fokusu terminala agenta (UX1 P1); podmiana tylko w testach ręcznych.
  var focusClient: AgentFocusClient?
  /// Ostatnie żądanie fokusu (identyfikator agenta) — diagnostyka i testy palcem.
  private(set) var lastFocusRequest: String?
  /// Notka po kliknięciu (§4.10; treść sprzed R2: w wierszu Glauki), znika po 4 s.
  private var note: WidgetNote?
  private var noteClear: DispatchWorkItem?
  /// Klik w mikrofon komendanta (treść sprzed R2, DT-8; K0-82: tylko klik).
  var onMic: (() -> Void)?
  var micAvailable = true { didSet { if micAvailable != oldValue { refresh() } } }
  /// Docelowa skorupa (układ ekranu) po każdej zmianie ramki, poszerzona do zasięgu rozwinięcia
  /// (`NotchGeometry.figureShell`); nil = widget schowany (dymek głosu, DT-22).
  var onShellFrame: ((CGRect?) -> Void)?
  /// Miejsce prawej powierzchni: ekran, dół pasa i prawa krawędź skorupy rozłożonej; nil = widget schowany.
  var onSurfaceAnchor: ((RightSurfaceAnchor?) -> Void)?
  /// Widget schowany (stop, ekran bez wcięcia): tor głosu anuluje nagranie i chowa dymek (DT-22).
  var onHidden: (() -> Void)?
  /// Przypięcie na czas dyktowania założył kod, nie człowiek (zdejmujemy je po dyktowaniu).
  private var autoPinned = false

  let store = WidgetStore()
  private let watcher = WidgetScreenWatcher()
  private var panel: NotchPanel?
  private var poller: AgentsPoller?
  private var acker: AlarmController?
  private var deadline: DispatchWorkItem?
  private var shrink: DispatchWorkItem?
  private var started = false
  /// Pierwsza migawka po starcie nie rozwija widgetu dla starych alarmów (`WidgetModel.newAlarms`).
  private var lastSnapshotModel: WidgetModel?

  // MARK: treść kierunku A
  /// Stan interakcji (linia pod kursorem, tryb treści, wysyłki, nadpisania pinezek).
  private(set) var interaction = WidgetInteraction()
  /// „+” przy kropkach: nowy agent z promptem przygotowanym przez superagenta (`PlusAgentDriver`).
  lazy var plus: PlusAgentDriver = {
    let d = PlusAgentDriver()
    d.onChange = { [weak self] in self?.plusChanged() }
    return d
  }()
  /// Ostatnia migawka (przeliczenie modelu po nadpisaniu pinezki bez czekania na demona).
  private var lastSnapshot: AgentsSnapshot?
  /// Model z migawki bez nadpisań (do porównań i alarmów).
  private var rawModel: WidgetModel = .empty
  /// Akcje linii (pin, answer, permission, focus-tab, …); podmiana tylko w testach ręcznych.
  var commands: WidgetCommandClient?
  private var workflows = WidgetWorkflowMemory()
  private var hoverIntent = WidgetHoverIntent()
  /// Ramki linii (układ hosta panelu, y w dół): najechanie (pinezka) i prawy klik.
  private var rowFrames: [String: CGRect] = [:]
  /// Ramki całych kart pytania albo zgody (osobny klucz widoku; tylko prawy klik w tło karty).
  private var cardFrames: [String: CGRect] = [:]
  private var overrideClear: [String: DispatchWorkItem] = [:]
  private var sendClear: [String: DispatchWorkItem] = [:]
  private var blinkClear: DispatchWorkItem?
  /// Linia samoczynna: kolejka i priorytety (MOCore), linia na ekranie.
  private(set) var autoLines = WidgetAutoLines()
  /// PYTANIE-OD-RAZU: agent, którego linia samoczynna stoi od razu rozłożona (nil = brak), klucz jego pytania,
  /// licznik zignorowań i odłożone pokazanie następnej linii (odstęp `autoOpenGapMs`).
  private var autoOpenId: String?
  private var autoOpenKey = ""
  private var autoOpenMemory = WidgetAutoOpenMemory()
  /// Chwila pokazania rozłożonej linii samoczynnej (uzbrojenie akcji po `autoOpenArmMs`).
  private var autoOpenShownAt = 0
  /// Użytkownik pokazał, że patrzy na rozłożoną linię samoczynną (kursor w skorupie); do tej chwili bez lease widza.
  private var autoOpenSeen = false
  private var autoGap: DispatchWorkItem?
  /// Pytanie aplikacji przy wcięciu (`AppAskPresenting`): kolejka kart z zegarem ciągłym (`askClockMs`, biegnie także
  /// w czasie uśpienia Maca, jak termin usługi). Karta stoi tylko przy włączonym widgecie z ekranem (wcięcie albo pas
  /// zastępczy); inaczej `noNotch` od razu.
  lazy var appAsks: AppAskDesk = {
    let d = AppAskDesk(now: { WidgetController.askClockMs() }, canShow: { [weak self] in
      guard let self else { return false }
      return AppAskPlace.canShow(widgetRunning: self.started,
                                 screen: self.geometry == nil ? .none : (self.geometry?.isVirtual == true ? .virtualBand : .notch))
    })
    d.onChange = { [weak self] in self?.appAskChanged() }
    d.onTrail = { [weak self] t in self?.showNote(t) }
    return d
  }()
  private var appAskTick: DispatchWorkItem?
  /// Planuje następne odliczanie kart (co 250 ms); testy podmieniają, żeby jedyną drogą do terminu było wybudzenie.
  var appAskSchedule: (DispatchWorkItem) -> Void = { item in
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
  }
  /// Obserwator wybudzenia Maca (karty po terminie dostają `timeout` od razu po wybudzeniu).
  private var appAskWake: (center: NotificationCenter, token: NSObjectProtocol)?
  /// Wiersze zdania i treści karty zmierzone krojem (id prośby → wiersze).
  private var appAskLines: [String: (sentence: Int, card: Int)] = [:]
  /// Propozycja dźwięku i banerów po okresie używania (`UsageOffer`): licznik lokalny (UserDefaults; w testach pamięć),
  /// zegar i kalendarz, odczyt sygnałów, „Turn on”, pole przewodnika i odłożone sprawdzenie (testy podmieniają).
  lazy var usageOffer = UsageOfferStore(storage: TestRun.isActive ? MemoryFlagStorage() : UserDefaults.standard)
  var usageNow: () -> Double = { Date().timeIntervalSince1970 }
  var usageCalendar = Calendar.current
  /// Dźwięk (ustawienie aplikacji) i banery (reguły usługi, `GET /api/settings`); nil = odczyt banerów nieudany.
  var usageSignals: (@escaping (_ sound: Bool, _ banners: Bool?) -> Void) -> Void = { done in
    let sound = WidgetSettingsStore.app.value.soundsOn
    guard !TestRun.isActive else { return done(sound, nil) }
    LocalHTTP.shared.get(port: AppConfig.paths.port, path: "/api/settings", headers: ["X-MC-Dock": "1"], timeoutMs: 2_000) { r in
      var banners: Bool?
      if case let .response(200, body) = r { banners = NotificationRules.decode(body)?.banners }
      DispatchQueue.main.async { done(sound, banners) }
    }
  }
  /// „Turn on”: włącza to, co wyłączone, tymi samymi drogami co Settings › Notch; `done(true)` dopiero po
  /// potwierdzonym zapisie (dźwięk: ustawienie aplikacji po zapisie; banery: reguły z odpowiedzi usługi).
  var usageTurnOn: (_ sound: Bool, _ banners: Bool, _ done: @escaping (Bool) -> Void) -> Void = { sound, banners, done in
    if sound { SettingsApply.shared.setSounds(true) }
    let soundOk = !sound || WidgetSettingsStore.app.value.soundsOn
    guard banners else { return done(soundOk) }
    SettingsApply.shared.setBanners(true) { rules, _ in
      DispatchQueue.main.async { done(soundOk && rules?.banners == true) }
    }
  }
  var usageGuideAvailable: () -> Bool = { HubController.guideAvailable() }
  /// „Set up with Claude”: pole przewodnika z tematem; agent rusza dopiero po „Start” w polu. `false` = pole się nie
  /// otworzyło (przewodnik niedostępny, wcięcie niegotowe, pole zajęte).
  var usageGuide: (String) -> Bool = { HubController.askClaudeAbout($0) }
  var usageSchedule: (TimeInterval, DispatchWorkItem) -> Void = { s, item in
    DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: item)
  }
  private var usageCheck: DispatchWorkItem?
  /// Dyktowanie odpowiedzi do agenta z wiersza głosu: `WidgetVoice` przejmuje mikrofon, wynik idzie do `answerText`.
  var onAnswerMic: ((_ agentId: String, _ requestId: String?) -> Void)?
  /// Jak długo nadpisanie pinezki czeka na potwierdzenie demona.
  static let pinOverrideMs = 4_000

  // MARK: FOLLOW — stan
  private var followOverrides = WidgetFollowOverrides()
  private var followTimer: DispatchWorkItem?
  private var filterMemory = WidgetFilterMemory()
  /// Ustawienia aplikacji (strony pasa, filtr). nil przed startem = `WidgetSettingsStore.app`; uprząż podaje własny plik.
  var settingsStore: WidgetSettingsStore?
  private var settingsObserver: UUID?
  private(set) var sides: WidgetSides = .default
  private(set) var filterProject: String?
  /// Ramki chipów (układ hosta panelu, y w dół): prawy klik w chip → Follow projektu.
  private var chipFrames: [String: CGRect] = [:]
  /// „Customize…” z menu; domyślnie Settings › Customize.
  var onCustomize: (() -> Void)?

  // MARK: R3 — stan
  private var focusOverrides = WidgetFocusOverrides()
  private var focusTimer: DispatchWorkItem?
  private var drag: WidgetTabDrag?
  private var endTracker = WidgetWorkflowEndTracker()
  /// Okna agentów czekające na człowieka (`asks`): każde nowe pokazuje się od razu, niezależnie od śledzenia i tury.
  private var askTracker = WidgetAskTracker()
  /// Końce obejrzane lokalnie, zanim demon to potwierdzi, i końce potwierdzone automatycznie (10 min).
  private var endSeenLocal: Set<String> = []
  private var autoSeenSent: Set<String> = []
  /// Znaki workflowów zdjęte z pasa (dwuklik, „Dismiss”): stan lokalny, biegnący przebieg wraca jako znak końca.
  private(set) var hiddenWorkflows = WidgetHiddenWorkflows()
  /// Agenci i grupy zbyci „Hide” (stan lokalny, plik obok ustawień widgetu; w testach tylko w pamięci).
  lazy var hiddenAgents: WidgetHiddenAgentsStore = WidgetHiddenAgentsStore(
    path: TestRun.isActive ? nil : WidgetHiddenAgentsStore.path(inDockDir: AppConfig.paths.dir), nowMs: Double(WidgetController.nowMs()))
  /// Ostatnia migawka przed ukryciem (przeliczenie po „Hide” / „Show” bez czekania na usługę).
  private var unhiddenSnapshot: AgentsSnapshot?
  /// Wiersze ukryte w ostatniej migawce.
  private(set) var hiddenRows: Set<String> = []
  /// Sesje zamknięte przez człowieka gestem listy („Close”, „clear finished”), do nowej aktywności (`session.place`).
  private(set) var closedSessions: Set<String> = []
  /// Sesje, których wyciszenie (dźwięk i baner) poszło do usługi; po utracie łącza wysyłane od nowa.
  private(set) var mutesSent: Set<String> = []
  /// Menu prawego kliku: domyślnie pod kursorem; testy podmieniają, żeby przechwycić menu bez pętli menu.
  var presentMenu: ((NSMenu, NSEvent) -> Void)?
  /// Nieobecności, dla których już była linia powrotu.
  private var awayShown: Set<String> = []
  private var awayMonitors: [Any] = []
  private var lease = WidgetLeaseSchedule()
  private var leaseTimer: DispatchWorkItem?
  /// Stały identyfikator widza na uruchomienie aplikacji (lease widgetu, S6).
  let viewerId = WidgetLease.viewerId(random: UInt64.random(in: UInt64.min...UInt64.max))
  private var wasExpanded = false
  private var wasLine = false
  private let bridge = WidgetR3Bridge.shared
  private var bridgeSubs: [AnyCancellable] = []
  /// F3-APP: panel karty szkicu Glauki pod skorupą (W1 rysuje stan `bridge.glaukaCard`) i ostatnia skorupa.
  private var cardPanel: GlaukaCardPanel?
  private var lastShell: CGRect?
  /// STYK (runda 3): wystająca pod skorupę część garbu Glauki (karta stoi pod nim) i czy karta albo pętla
  /// „patrzy i słucha” jest na ekranie (pierwszeństwo przed linią samoczynną, `WidgetGlaukaYield`).
  private var lastBelow: CGFloat = 0
  private var glaukaCardUp = false
  /// Karta pytania o restart po aktualizacji stoi pod skorupą (`UpdateCardPresenter`): widget ustępuje jak karcie Glauki.
  private var updateCardUp = false
  /// Karta Glauki albo karta aktualizacji na ekranie.
  private var cardUp: Bool { glaukaCardUp || updateCardUp }
  /// Zegar demona − zegar aplikacji (ms epoch), do terminów odliczania.
  private var daemonOffsetMs: Double = 0
  /// Superagent: decyzje odliczania i notki, które już miały linię; notka linii superagenta (4 s).
  private var countdownsShown: Set<String> = []
  private var noticesShown: Set<String> = []
  private var superNote: String?
  /// WIDGET-R4: Glauka słucha (przycisk Glauki): transkrypcja na żywo; nil = nie słucha.
  private var glaukaHeard: String?
  /// Notka superagenta wstrzymana do końca odliczania (`asLine`: w spoczynku jako linia samoczynna).
  private var deferredSuperNote: (text: String, asLine: Bool)?
  private var superNoteClear: DispatchWorkItem?

  /// Zegar monotoniczny w ms (jak `Touch.now()`).
  private static func nowMs() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }

  /// Zegar kart pytania aplikacji w ms: ciągły, biegnie także w czasie uśpienia Maca (`systemUptime` wtedy stoi, a
  /// usługa liczy swój termin dalej).
  static func askClockMs() -> Int { Int(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }

  /// Start (idempotentny). `port` czytany przy każdym odczycie (np. `AppConfig.paths.port`).
  func start(port: @escaping () -> Int) {
    guard !started else { return }
    started = true
    usageOffer.update { UsageOffer.launched(&$0, now: usageNow()) }
    observeWake(NSWorkspace.shared.notificationCenter)
    // WIDGET-R4: wysokość linii (26 / 44 pt) z pomiaru krojem linii, nie z szacunku znakami.
    WidgetLineFit.measure = WidgetController.measureLineText
    let p = AgentsPoller.live(port: port)
    p.onData = { d in WidgetR3Bridge.shared.onSnapshotData?(d) }
    p.onSnapshot = { [weak self] s in self?.received(s) }
    p.onLinkChange = { [weak self] l in self?.linkChanged(l) }
    poller = p
    acker = AlarmController.live(port: port)
    if focusClient == nil { focusClient = AgentFocusClient.live(port: port) }
    if commands == nil { commands = WidgetCommandClient.live(port: port) }
    commands?.viewerId = viewerId
    plus.port = port
    attachSettings()
    // „Hide from the notch” i podmenu „Visible in the notch”: pas przelicza się od razu.
    NotchVisibilityStore.shared.observe { [weak self] in self?.refresh() }
    p.filter = filterProject
    subscribeBridge()
    watcher.onChange = { [weak self] g in self?.screenChanged(g) }
    watcher.start()
    if geometry == nil { log("widget.hide reason=\(watcher.lastAbsence?.rawValue ?? "no-screen")") }
    if geometry?.isVirtual == true { log("widget.virtual reason=\(watcher.lastAbsence?.rawValue ?? "no-notch")") }
    p.start()
  }

  /// Stop (idempotentny): chowa panel, zatrzymuje odczyty i zegary.
  func stop() {
    guard started else { return }
    started = false
    usageCheck?.cancel()
    usageCheck = nil
    appAsks.drop(.noNotch)
    poller?.stop()
    poller = nil
    acker = nil
    watcher.stop()
    deadline?.cancel()
    deadline = nil
    shrink?.cancel()
    shrink = nil
    noteClear?.cancel()
    noteClear = nil
    note = nil
    plus.linkLost()
    panel?.acceptsKeys = false
    machine.handle(.collapse, now: WidgetController.nowMs())
    panel?.hide()
    if geometry != nil { log("widget.hide reason=stopped") }
    geometry = nil
    model = .empty
    flow.reset()
    turns = WidgetTurnMemory()
    pulse = WidgetWingPulse()
    lastSnapshotModel = nil
    autoPinned = false
    resetInteraction()
    lastSnapshot = nil
    onSnapshotForMenu?(nil)
    onAgents?([])
    rawModel = .empty
    workflows = WidgetWorkflowMemory()
    if lease.lastReady == true { commands?.viewer(id: viewerId, ready: false) }
    resetR3()
    bridgeSubs = []
    if let id = settingsObserver { settingsStore?.removeObserver(id) }
    settingsObserver = nil
    refresh()
    onShellFrame?(nil)
    onSurfaceAnchor?(nil)
    lastShell = nil
    glaukaCardChanged()
    onHidden?()
  }

  // MARK: FOLLOW — ustawienia aplikacji (strony, filtr)

  private func attachSettings() {
    let st = settingsStore ?? WidgetSettingsStore.app
    settingsStore = st
    applySettings(st.value)
    if settingsObserver == nil {
      settingsObserver = st.observe { [weak self] v in DispatchQueue.main.async { self?.applySettings(v) } }
    }
  }

  private func applySettings(_ v: WidgetSettings) {
    var changed = false
    if v.sides != sides { sides = v.sides; changed = true }
    if v.filterProject != filterProject {
      filterProject = v.filterProject
      filterMemory.reset()
      poller?.filter = v.filterProject
      changed = true
    }
    if changed { refresh() }
  }

  /// Wybór chipa: nil = „All”. Zapis na tym Macu (`filterProject`), odczyt od razu z `&filter=`.
  func setFilter(_ id: String?) {
    let next = (id?.isEmpty ?? true) ? nil : id
    log("widget.filter \(next == nil ? "clear" : "set")")
    filterProject = next
    filterMemory.reset()
    poller?.filter = next
    settingsStore?.update { $0.filterProject = next }
    interaction.hoverRow = nil
    // Wybór filtra to nowa intencja: linie i „More” układają się od nowa (zamrożenie z poprzednim filtrem znika).
    interaction.freeze = WidgetLineFreeze()
    refresh()
  }

  /// Zwinięcie z kodu (np. „Open board”, skok do terminala).
  func collapse() {
    autoPinned = false
    send(.collapse)
  }

  /// Podgląd z onboardingu („Show me in the notch”): demon z `mine` — lista linii na 4 s; stary demon — jak alarm.
  func previewExpand() {
    guard model.isMine, geometry != nil else { send(.alarm); return }
    interaction.mode = .lines
    send(.line(untilMs: WidgetController.nowMs() + WidgetLineTiming.autoMs))
  }

  /// Wiersz dyktowania komendanta w treści sprzed R2 (nil = zwykły wiersz Glauki) i dodatkowa wysokość. Dyktowanie
  /// trzyma widget rozwinięty (przypięcie z kodu, zdejmowane po dyktowaniu, jeśli człowiek go nie zdjął).
  func setDictation(_ v: AnyView?, extraHeight: CGFloat = 0) {
    let on = v != nil
    let was = store.dictation != nil
    if on != was { store.dictation = v }
    let extra = on ? extraHeight : 0
    if store.dictationExtra != extra { store.dictationExtra = extra }
    if on, !was, geometry != nil, !machine.isPinned {
      autoPinned = true
      send(.click)
    } else if !on, was {
      if autoPinned, machine.isPinned { send(.click) }
      autoPinned = false
      refresh()
    } else {
      refresh()
    }
  }

  /// Wiersz głosu rozłożonego pytania (MINIMAL-A §4.5 pkt 4): częściowa transkrypcja albo notka mikrofonu; nil = zdanie
  /// domyślne („Say your answer” / „Listening… click to send”). Bez dodatkowej wysokości. Dyktowanie trzyma widget
  /// otwarty (przypięcie z kodu jak dawniej).
  func setVoiceLine(_ text: String?, busy: Bool) {
    if store.voiceLine != text { store.voiceLine = text }
    if busy, !autoPinned, geometry != nil, !machine.isPinned {
      autoPinned = true
      send(.click)
    } else if !busy, autoPinned {
      if machine.isPinned { send(.click) }
      autoPinned = false
    }
  }

  /// Stan mikrofonu z mostu głosu (nagrywa / nie).
  func setMicActive(_ on: Bool) {
    guard store.micActive != on else { return }
    store.micActive = on
  }

  /// Zamiennik przycisku mikrofonu (tor głosu: `MicButton`), nil = wbudowany `WidgetMicButton`.
  func setMicSlot(_ v: AnyView?) { store.micSlot = v }

  // MARK: ekran

  /// Testy: geometria ekranu bez panelu i okna — gesty pasa liczą ramki tak samo jak w aplikacji.
  func useGeometryForTests(_ g: NotchGeometry) {
    geometry = g
    refresh()
  }

  private func screenChanged(_ g: NotchGeometry?) {
    let had = geometry != nil
    geometry = g
    guard g != nil else {
      appAsks.drop(.noNotch)
      machine.handle(.collapse, now: WidgetController.nowMs())
      shrink?.cancel()
      panel?.hide()
      if had { log("widget.hide reason=\(watcher.lastAbsence?.rawValue ?? "no-notch")") }
      refresh()
      onShellFrame?(nil)
      onSurfaceAnchor?(nil)
      if had { onHidden?() }
      return
    }
    let p = panel ?? makePanel()
    // ROZWIJANIE: host SwiftUI o stałej wysokości ekranu, więc rozwinięcie i zwinięcie nie zmieniają jego rozmiaru —
    // pas stoi, skorupa rośnie w dół (`NotchShellView`).
    p.shell.contentHeight = g?.screen.frame.height
    refresh(animated: false)
    p.show()
    if !had { log("widget.show screen=builtin notch=1") }
    onUpdate?()
  }

  private func makePanel() -> NotchPanel {
    let p = NotchPanel()
    p.onEvent = { [weak self] e in
      guard let self else { return }
      // Kierunek A: klik w skorupę nie przypina („Keep open” jest w menu prawego kliku).
      if e == .click, self.model.isMine { return }
      self.send(e)
    }
    p.onPointerMove = { [weak self] pt in self?.pointerMoved(pt) }
    p.onGesture = { [weak self] e, pt in self?.gesture(e, at: pt) ?? false }
    p.shell.hoverExclusion = { [weak self] pt in self?.excludesHover(pt) ?? false }
    let acts = makeActions()
    // Klawisz rozłożonej karty idzie tą samą trasą co klik w jej linię klawiszy (i przez te same akcje z uzbrojeniem).
    p.onKey = { [weak self] e in
      guard let self else { return false }
      return OpenLineKeys.handle(e, open: self.viewState.body?.lines?.open, actions: acts)
    }
    let host = WidgetHostingView(rootView: WidgetHostRoot(store: store, actions: acts))
    p.shell.install(content: host)
    panel = p
    return p
  }

  // MARK: uzbrojenie rozłożonej karty

  /// Karta na ekranie i chwila, w której pojawiła się albo zmieniła treść pod kursorem (`WidgetOpenCardArm`).
  private var cardArm = WidgetOpenCardArm()
  /// Wiersz rozłożony kliknięciem w tej chwili (jego karta przy najbliższym przeliczeniu jest uzbrojona od razu).
  private var cardOpenedByClick: String?

  /// Po każdym przeliczeniu widoku: karta widoczna tylko przy rozwiniętej skorupie. Inna karta, inny agent albo nowa
  /// prośba pod kursorem zeruje zegar uzbrojenia — odpowiedź (klik, klawisz) czeka `autoOpenArmMs`.
  private func syncCardArm() {
    let open = WidgetOpenCard.armedCard(viewState.body?.lines, expanded: machine.presentation == .expanded)
    let byClick = open != nil && open?.row.id == cardOpenedByClick
    cardOpenedByClick = nil
    if cardArm.observe(WidgetOpenCard.identity(open), nowMs: WidgetController.nowMs(), byClick: byClick) {
      log("widget.card changed\(byClick ? " by click" : "")")
    }
  }

  func makeActions() -> WidgetActions {
    var a = WidgetActions()
    a.shellTap = { [weak self] in
      guard let self, !self.model.isMine else { return }
      self.send(.click)
    }
    a.ackAlarm = { [weak self] key in self?.ack(key) }
    a.answer = { [weak self] id, key in self?.focusAgent(id, ackKey: key) }
    a.showLog = { [weak self] id, key in self?.focusAgent(id, ackKey: key) }
    a.openBoard = { [weak self] in self?.openBoard() }
    a.mic = { [weak self] in self?.onMic?() }
    a.nextAlarm = { [weak self] in
      self?.flow.next()
      self?.refresh()
    }
    a.bandTap = { [weak self] in self?.bandTapped() }
    a.leftWing = { [weak self] in self?.leftWingTapped() }
    a.focusTab = { [weak self] id in self?.dotTapped(id) }
    a.leftTarget = { [weak self] t in self?.leftTarget(t) }
    a.dismissWorkflow = { [weak self] s in self?.dismissWorkflow(s) }
    a.endMarkClick = { [weak self] id, n in self?.endMarkClick(id, clickCount: n) }
    // Sowa People idzie drogą kliku głowy osoby ze swoim identyfikatorem (`MacWingOwl.tapId`).
    a.personAsk = { id in
      if id == MacWingOwl.tapId { RightSurfaceController.shared.showPeople() } else { MultiplayerWiring.shared.openQuestion(id) }
    }
    a.macSign = { c in RightSurfaceController.shared.openSign(c) }
    a.macMore = { p in RightSurfaceController.shared.showList(peerId: p, focus: true) }
    a.trail = { id in RightSurfaceController.shared.showControl(taskId: id) }
    // Kierunek A.
    a.lineTap = { [weak self] l in self?.lineTapped(l) }
    a.showMore = { [weak self] id in
      guard let self else { return }
      self.showMoreIds.insert(id)
      self.refresh()
    }
    a.focus = { [weak self] id in
      guard let self, self.armed(id, action: "focus") else { return }
      self.enterTerminal(id)
    }
    a.openHeader = { [weak self] in
      // Nagłówek linii rozłożonej samoczynnie: blokowany przez pierwsze `autoOpenArmMs`; inna linia — zawsze.
      guard let self else { return }
      if let id = self.autoOpenId, !self.armed(id, action: "header") { return }
      self.setMode(.lines)
    }
    a.pin = { [weak self] id in self?.togglePin(id) }
    a.setGoal = { [weak self] id in
      let name = self?.model.rows[id]?.name ?? ""
      self?.bridge.superActions.setGoal(id, name.isEmpty ? "this agent" : name)
    }
    a.more = { [weak self] in self?.othersTapped() }
    a.back = { [weak self] in self?.setMode(.lines) }
    a.answerOption = { [weak self] id, opts, rid in
      guard let self, self.armed(id, action: "option") else { return }
      self.answer(id, options: opts, requestId: rid)
    }
    a.answerVoice = { [weak self] id, rid in
      guard let self, self.armed(id, action: "voice") else { return }
      self.adoptAutoOpen(id)
      self.onAnswerMic?(id, rid)
    }
    a.permission = { [weak self] id, allow, rid in
      guard let self, self.armed(id, action: allow ? "allow" : "deny") else { return }
      self.permission(id, allow: allow, requestId: rid)
    }
    a.rowFrames = { [weak self] f in self?.rowFrames = f }
    a.cardFrames = { [weak self] f in self?.cardFrames = f }
    a.tidy = { [weak self] in self?.tidyFinished() }
    a.selectChip = { [weak self] id in self?.chipTapped(id) }
    a.moreChips = { [weak self] in self?.showMoreChips() }
    a.chipFrames = { [weak self] f in self?.chipFrames = f }
    a.glauka = { [weak self] in self?.glaukaTapped() }
    // „+”: wszystko przez sterownik; uruchamia wyłącznie `plusStart` („Start”).
    a.plus = { [weak self] in self?.plus.toggle() }
    a.plusOpen = { [weak self] in self?.plus.state.open ?? false }
    a.plusType = { [weak self] t in self?.plus.type(t) }
    a.plusMenu = { [weak self] folders in self?.showPlusMenu(folders: folders) }
    a.plusPrepare = { [weak self] in self?.plus.prepare() }
    a.plusAssist = { [weak self] in self?.plus.toggleAssist() }
    a.plusSubmit = { [weak self] in self?.plus.submit() }
    a.plusEdit = { [weak self] in self?.plus.edit() }
    a.plusShowMore = { [weak self] in self?.plus.showMore() }
    a.plusCancel = { [weak self] in self?.plus.cancel() }
    a.plusStart = { [weak self] in self?.plus.start() }
    return a
  }

  /// „Open board” — tylko w trybie z tablicą testową (przycisk jest tylko w treści sprzed R2).
  private func openBoard() {
    guard boardAvailable else { return }
    collapse()
    onOpenBoard?(nil)
  }

  /// Terminal TEGO agenta (UX1 P1): ack alarmu, skok; terminal na wierzchu → zwinięcie; brak terminala albo demona →
  /// widget zostaje z notką na 4 s.
  /// `done` (rozmowa z Glauką, GLAUKA-ROZMOWA §5.3): wynik skoku do terminala — linia „Opened X.” dopiero po nim.
  func focusAgent(_ agentId: String, ackKey: String?, done: ((Bool) -> Void)? = nil) {
    if let ackKey { ack(ackKey) }
    lastFocusRequest = agentId
    guard let client = focusClient else {
      showNote(AgentFocus.unreachableText, agentId: agentId)
      done?(false)
      return
    }
    client.focus(agentId: agentId) { [weak self] o in
      guard let self else { done?(false); return }
      switch o {
      case let .focused(app):
        log("widget.focus ok app=\(WidgetController.appClass(app))")
        if let b = AgentFocus.bundleToActivate(o) { WidgetController.activate(bundleId: b) }
        done?(true)
        self.collapseAfterJump()
      case .noTerminal, .declined:
        log("widget.focus \(AgentFocus.logClass(o))")
        self.showNote(AgentFocus.notice(o), agentId: agentId)
        done?(false)
      case .unreachable:
        log("widget.focus unreachable")
        self.showNote(AgentFocus.notice(o), agentId: agentId)
        done?(false)
      }
    }
  }

  private static func appClass(_ app: String?) -> String {
    switch app {
    case "obsidian", "terminal", "other", "app": return app!
    default: return "-"
    }
  }

  /// Aplikacja hosta na pierwszy plan (Obsidian): tylko gdy już działa (LaunchServices aktywuje ją także z panelu
  /// nieaktywującego; zwykłe `activate()` z aplikacji w tle bywa ignorowane od macOS 14).
  static func activate(bundleId: String) {
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty,
          let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return }
    let c = NSWorkspace.OpenConfiguration()
    c.activates = true
    NSWorkspace.shared.openApplication(at: url, configuration: c) { _, _ in }
  }

  /// Notka po kliknięciu (§4.10): w spoczynku linia samoczynna priorytetu 5; w rozwiniętej skorupie podmienia zdanie
  /// linii agenta (albo szara linia bez agenta) na 4 s. Treść sprzed R2: w wierszu Glauki.
  private func showNote(_ text: String?, agentId: String? = nil) {
    noteClear?.cancel()
    noteClear = nil
    // Linia samoczynna już nie stoi (np. klik w nią i nieudany skok): skorupa pokazuje zwykłą listę.
    if interaction.mode == .auto, !machine.lineActive { interaction.mode = .lines }
    guard let text, !text.isEmpty else {
      note = nil
      refresh()
      return
    }
    if model.isMine, machine.presentation == .resting {
      note = nil
      offerLine(.note(text: text, agentId: agentId))
      return
    }
    note = WidgetNote(text: text, agentId: agentId)
    refresh()
    let item = DispatchWorkItem { [weak self] in
      self?.noteClear = nil
      self?.note = nil
      self?.refresh()
    }
    noteClear = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(WidgetLineTiming.autoMs), execute: item)
  }

  // MARK: widok i ramka

  /// Zmiana czekających pytań od osób (znak w pasie).
  func multiplayerChanged() { refresh() }

  /// Zmiana śladów sterowania (wiersz pochodzenia w liście, zegar tury).
  func trailsChanged() { refresh() }

  /// Znaki Twoich Maków w prawym skrzydle (puste bez Multiplayera); podaje je prawa powierzchnia.
  /// Sowa People (nil = Multiplayer wyłączony albo bez aktywnej pary z osobą): z `RightSurfaceStore`.
  private var peopleOwl: MacWingOwl?
  func setPeopleOwl(_ o: MacWingOwl?) {
    guard o != peopleOwl else { return }
    peopleOwl = o
    refresh()
    // Karta osoby w „Waiting for you” liczy się do licznika na ikonie w pasku menu (także przy ukrytej sowie).
    StatusMenu.shared.waitingChanged()
  }

  private var macCells: [MacSignCell] = []
  func setMacCells(_ c: [MacSignCell]) {
    guard c != macCells else { return }
    macCells = c
    refresh()
  }

  /// Sowa do pasa z liczbą czekających pytań od osób (ten sam odczyt skrzynki co dawna głowa osoby).
  private var owlNow: MacWingOwl? {
    guard var o = peopleOwl, OwnDraftStore.multiplayerShown() else { return nil }
    o.count = MultiplayerWiring.shared.bandAsk?.count ?? 0
    return o
  }

  /// Przelicza stan widoku z modelu, maszyny i kolejki; przestawia ramkę panelu.
  private func refresh(animated: Bool = true) {
    // Wcięcie zwinięte z kodu (skok do terminala, zmiana ekranu): pole i karta „+” zamykają się bez uruchamiania.
    if plus.state.open, machine.presentation == .resting, plus.state.phase != .starting {
      plus.cancel()
      return
    }
    let r3 = r3Context()
    // Lista nie skacze pod kursorem: przy rozwiniętej skorupie linie budują się z zamrożonego układu,
    // a po zwinięciu (albo przy „Keep open” bez kursora) ranking liczy się od nowa.
    let holds = model.isMine && WidgetLineFreeze.holds(expanded: machine.presentation == .expanded, keepOpen: keepOpen,
                                                       cursorOver: machine.cursorOver)
    if !holds, !interaction.freeze.isEmpty { interaction.freeze = WidgetLineFreeze() }
    // Prawy koniec prawego skrzydła: znaki Twoich aktywnych Maków (Multiplayer i dodatek Other Macs włączone; inaczej
    // sterownik daje pustą listę) i za nimi sowa People (włączony Multiplayer i aktywna para z osobą, z liczbą
    // czekających pytań od osób), jedną grupą w budżecie szerokości. Reszta pasa bez zmian; głowy osoby nie ma.
    let budget = SurfaceTokens.macWingBudget(screenWidth: geometry?.screen.frame.width ?? 0)
    var s = WidgetViewState.make(model: model, reason: machine.reason, flow: flow, link: link, turns: turns,
                                 micAvailable: micAvailable, pulse: pulse, boardAvailable: boardAvailable,
                                 notice: model.isMine ? nil : note?.text, interaction: interaction, r3: r3)
      .withPeers(macCells, owl: owlNow, budget: budget, visibility: NotchVisibilityStore.shared.value)
      .withPlus(plusShown, visible: WidgetPlus.visible(expanded: machine.presentation == .expanded, open: plus.state.open))
    let plusState: WidgetPlus? = plus.state.open ? plus.state : nil
    if store.plus != plusState { store.plus = plusState }
    // Karta (w liście albo rozłożona) z pytaniem, którego jeszcze nie zmierzono krojem: pomiar i przeliczenie raz.
    if let o = s.body?.lines?.open, measureCard(o.row.id) {
      refresh(animated: animated)
      return
    }
    if holds { interaction.freeze.hold(s.body?.lines) }
    s = s.withAppAsk(appAskBody(r3: r3))
    if s != viewState {
      viewState = s
      store.state = s
    }
    applyFrame(animated: animated)
    updateLease()
    syncCardArm()
  }

  /// Rozwinięcie: panel od razu w docelowym rozmiarze, skorupa rośnie w SwiftUI. Zwinięcie: najpierw skorupa maleje,
  /// panel zmniejsza się po `WidgetView.settleMs`. Okno ma stałą szerokość wyśrodkowaną na wcięciu
  /// (`NotchGeometry.panelFrame`); pole kliknięcia (`shellFrame` panelu) od razu bierze nową skorupę. Wysokość treści
  /// liczy MOCore (linie: co do punktu), skorupa nie wyższa niż sufit listy (520 pt, najwyżej 80 % ekranu; `expandedShell`).
  private func applyFrame(animated: Bool) {
    guard let g = geometry, let p = panel else { return }
    let expanded = machine.presentation == .expanded
    let glauka = glaukaButtonShown
    let variant = glaukaVariant
    let (lw, rw) = (g.wingWidth(viewState.leftWing), g.wingWidth(viewState.rightWing))
    let rest = viewState.bodyHeight + (viewState.body?.hasGlaukaRow == true ? store.dictationExtra : 0)
      + (glauka ? WidgetGlaukaButton.extraBody(variant, more: viewState.body?.lines?.more != nil) : 0)
    // „+”: pole albo karta nowego agenta (szerokość skorupy nie zależy od wysokości treści), nie wyżej niż miejsce pod
    // sufitem: dłuższy prompt przewija się w karcie, a otwarta karta zgody zostaje w widocznym obszarze.
    let room = WidgetPlusStack.room(maxBody: g.maxBodyHeight, rest: rest)
    if store.plusRoom != room { store.plusRoom = room }
    let plusHeight = expanded && store.plus != nil
      ? PlusAgentLayout.height(store.plus, width: g.shellFrames(expanded: true, bodyHeight: 0, left: lw, right: rw).shell.width,
                               room: room) : 0
    let body = rest + plusHeight
    // Skorupa ma szerokość pasa, najmniej 360 pt, w każdym trybie: krawędzie nie ruszają się przy rozkładaniu.
    let frames = g.shellFrames(expanded: expanded, bodyHeight: body, left: lw, right: rw)
    let shell = frames.shell
    // Postać dostaje skorupę z zasięgiem rozwinięcia: jej dom nie zależy od tego, czy lista jest rozwinięta.
    onShellFrame?(frames.figure)
    onSurfaceAnchor?(RightSurfaceAnchor(geometry: g, leftWing: lw, rightWing: rw))
    let belowNow = glauka ? WidgetGlaukaButton.below(variant) : 0
    if lastShell != shell || lastBelow != belowNow {
      lastShell = shell
      lastBelow = belowNow
      if cardPanel?.isVisible == true { glaukaCardChanged() }
      UpdateCardPresenter.shared.follow()
    }
    let radius = expanded ? g.metrics.expandedRadius : g.metrics.restingRadius
    var target = g.panelFrame(forShell: shell)
    // R2 (D4): nazwa grupy pod kropką w spoczynku wystaje pod skorupę — okno rośnie w dół o etykietę.
    if viewState.tabHover != nil, !expanded {
      let extra = WidgetListLayout.tabLabelGap + WidgetListLayout.tabLabel + 2
      target = CGRect(x: target.minX, y: target.minY - extra, width: target.width, height: target.height + extra)
    }
    // WIDGET-R4: garb Glauki wystaje pod skorupę — okno rośnie w dół o połowę przycisku, pole myszy też.
    let below = belowNow
    if below > 0 {
      target = CGRect(x: target.minX, y: target.minY - below, width: target.width, height: target.height + below)
    }
    p.shell.bumpBelow = below
    let gState = glauka ? WidgetGlaukaButtonState(variant: variant, listening: glaukaHeard != nil) : nil
    if store.glauka != gState { store.glauka = gState }
    let anchors = g.wingAnchors(left: lw, right: rw)
    let keepBig = animated && p.isVisible && p.frame != target && p.frame.contains(target)
    let host = keepBig ? p.frame : target
    let motion: WidgetCanvas.Motion = store.canvas.shellHeight == shell.height && !expanded ? .wing : .shell
    func canvas(in panelFrame: CGRect) -> WidgetCanvas {
      WidgetCanvas(shellWidth: shell.width, shellHeight: shell.height, bandHeight: g.bandHeight, radius: radius,
                   ear: g.metrics.ear, leftWing: lw, rightWing: rw, bandPadding: g.metrics.bandPadding,
                   shellX: shell.minX - panelFrame.minX, motion: motion,
                   leftWingX: anchors.left.minX - panelFrame.minX, rightWingX: anchors.right.minX - panelFrame.minX)
    }
    setCanvas(canvas(in: host), animated: animated)
    p.shellExpanded = expanded
    p.bandHeight = g.bandHeight
    shrink?.cancel()
    shrink = nil
    if keepBig {
      p.apply(panelFrame: p.frame, shellFrame: shell, cornerRadius: radius, ear: g.metrics.ear)
      let item = DispatchWorkItem { [weak self, weak p] in
        guard let self, let p else { return }
        self.shrink = nil
        p.apply(panelFrame: target, shellFrame: shell, cornerRadius: radius, ear: g.metrics.ear)
        self.setCanvas(canvas(in: target), animated: false)
      }
      shrink = item
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(WidgetView.settleMs), execute: item)
    } else {
      p.apply(panelFrame: target, shellFrame: shell, cornerRadius: radius, ear: g.metrics.ear)
    }
    // Mostek W1 → W2: strona śledzonych w punktach ekranu i dół skorupy (sowa z kapsułą staje pod linią samoczynną).
    let followRight = !viewState.sides.followOnLeft      // sowa idzie za stroną śledzonych
    let info = WidgetLeftWingInfo(frame: followRight ? anchors.right : anchors.left,
                                  occupant: WidgetLeftOccupant(rawValue: viewState.leftKind.rawValue) ?? .empty,
                                  focusActive: viewState.focus?.isActive ?? false,
                                  onRight: followRight, shellBottom: expanded ? shell.minY : nil)
    if bridge.leftWing != info { bridge.leftWing = info }
  }

  private func setCanvas(_ c: WidgetCanvas, animated: Bool) {
    guard store.canvas != c else { return }
    if animated {
      store.canvas = c
    } else {
      var t = Transaction()
      t.disablesAnimations = true
      withTransaction(t) { store.canvas = c }
    }
  }

  // MARK: maszyna

  private func send(_ e: WidgetEvent) {
    let now = WidgetController.nowMs()
    switch e {
    case .mouseEntered:
      autoLines.cursor(true)
      if autoOpenStanding, !autoOpenSeen {
        autoOpenSeen = true
        log("widget.line open seen")
        updateLease()
      }
    case .mouseExited: autoLines.cursor(false)
    default: break
    }
    let changed = machine.handle(e, now: now)
    afterMachine(changed: changed)
    syncCardArm()
  }

  private func afterMachine(changed: Bool) {
    let now = WidgetController.nowMs()
    // Linia samoczynna zgasła (termin, zjechanie po terminie): następna z kolejki albo koniec.
    if wasLine, !machine.lineActive, autoOpenStanding {
      // Rozłożona linia samoczynna schowała się sama (6 s, kursor wstrzymywał): zignorowana; następna po odstępie.
      finishAutoOpen(ignored: true, now: now)
    } else if wasLine, !machine.lineActive, interaction.mode == .auto {
      let r = autoLines.ended(now: now)
      perform(r.effects)
      if let next = r.next {
        present(next, now: now)
      } else {
        log("widget.line end")
      }
    }
    wasLine = machine.lineActive
    let expanded = machine.presentation == .expanded
    if expanded, !wasExpanded {
      let style = WidgetRevealStyle(defaultsValue: UserDefaults.standard.string(forKey: WidgetRevealStyle.defaultsKey))
      if store.reveal != style { store.reveal = style }
      // Najechanie w spoczynku zaczyna od linii; wejście kursora, gdy stoi linia samoczynna, niczego nie podmienia.
      if model.isMine, !machine.lineActive, interaction.mode == .auto { interaction.mode = .lines }
    } else if !expanded, wasExpanded {
      hoverIntent.reset()
      interaction.hoverRow = nil
      // Następne najechanie zaczyna od linii (przy „Keep open” widok „More” zostaje do „‹”) i od świeżego rankingu.
      interaction.mode = .lines
      interaction.freeze = WidgetLineFreeze()
      interaction.othersOpen = false
      showMoreIds = []
      cardMeasures = [:]
      if machine.openActive { machine.handle(.open(false), now: now) }
      // Zwinięcie to nie lista na ekranie: odłożone w kolejce (powrót, alarmy) pokażą się teraz jako linia samoczynna,
      // zamiast przepaść albo potwierdzić powrót bez obejrzenia (§6.1).
      if model.isMine, geometry != nil, !machine.lineActive, autoGap == nil, let next = autoLines.resume(now: now) {
        present(next, now: now)
        wasExpanded = false
        afterMachine(changed: true)
        return
      }
    }
    // Lista na ekranie (najechanie, „Keep open”, „More”) jest podsumowaniem: bieżąca linia i kolejka znikają, powroty
    // potwierdzone. Rozłożona linia listy nie pokazuje — kolejka czeka do zwinięcia.
    if expanded, listMode, autoLines.current != nil || !autoLines.pending.isEmpty {
      perform(autoLines.expandedElsewhere(now: now))
    }
    wasExpanded = expanded
    if changed {
      refresh()
      poller?.expanded = expanded
      onUpdate?()
    }
    bridgeExpanded()
    armDeadline()
  }

  private func armDeadline() {
    deadline?.cancel()
    deadline = nil
    guard let at = machine.nextDeadline else { return }
    let wait = max(0, at - WidgetController.nowMs())
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.deadline = nil
      let changed = self.machine.tick(now: WidgetController.nowMs())
      self.afterMachine(changed: changed)
    }
    deadline = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(wait), execute: item)
  }

  /// Widok wszystkich agentów z filtrami (tryb `.more`) osiągalny z wcięcia. Wyłączony: „Others” rozwija szufladę
  /// w miejscu; kod widoku i jego model zostają.
  static let moreViewEnabled = false

  /// Klik w „Others”: szuflada pod listą (drugi klik ją zwija); widok „More” tylko przy `moreViewEnabled`.
  func othersTapped() {
    if Self.moreViewEnabled { setMode(.more); return }
    interaction.othersOpen.toggle()
    interaction.hoverRow = nil
    refresh()
  }

  /// Tryb treści (klik w „More”, „‹”, nagłówek rozłożonej linii).
  func setMode(_ m: WidgetLinesBody.Mode) {
    if m == .more, !Self.moreViewEnabled { return }
    let now = WidgetController.nowMs()
    if machine.lineActive { machine.handle(.endLine, now: now) }
    wasLine = false
    interaction.mode = m
    interaction.hoverRow = nil
    if case .open = m {} else if machine.openActive { machine.handle(.open(false), now: now) }
    // Użytkownik sam zajął się rozłożoną linią samoczynną (nagłówek, „‹”): to nie zignorowanie.
    if let id = autoOpenId {
      autoOpenId = nil
      autoOpenMemory.engaged(id)
      perform(autoLines.clicked(now: now))
    }
    if listMode { perform(autoLines.expandedElsewhere(now: now)) }
    refresh()
    armDeadline()
  }

  /// Treść pokazuje listę (linie albo „More”), nie linię samoczynną ani rozłożoną linię.
  private var listMode: Bool { interaction.mode == .lines || interaction.mode == .more }

  // MARK: linia samoczynna

  /// Zdarzenie, które może pokazać linię samoczynną (§3.4). Przy rozwiniętej skorupie linii nie ma i nic się nie
  /// przestawia: widoczna linia agenta raz miga w swoim miejscu, niewidoczny daje bursztyn przy „More · N”
  /// i kropkę w pasie; powrót potwierdza się od razu.
  private func offerLine(_ k: WidgetAutoKind) {
    guard geometry != nil, model.isMine else { return }
    let now = WidgetController.nowMs()
    // STYK (runda 3): karta Glauki albo pętla „patrzy i słucha” na ekranie — otworzył ją sam użytkownik, więc ma
    // pierwszeństwo. Rozłożona linia czeka w kolejce (pokaże się `resumeAfterCardMs` po zamknięciu karty, czekanie to
    // nie zignorowanie); jednoliniowa zachowuje się jak przy rozwiniętej liście.
    switch WidgetGlaukaYield.offer(autoForm(k), cardUp: cardUp) {
    case .queue:
      perform(autoLines.offer(k, now: now, expanded: true, listShown: false).effects)
      log("widget.line queued under glauka card")
      return
    case .asList:
      perform(autoLines.offer(k, now: now, expanded: true, listShown: true).effects)
      if case let .alarm(id) = k { blink(id) }
      return
    case .normal:
      break
    }
    // Rozwinięta „z innego powodu” = rozwinięta, a linia samoczynna nie stoi. Tryb `.auto` bez stojącej linii (klik
    // w linię samoczynną, skok do terminala jeszcze trwa albo się nie udał) to zwykła lista — bez tego następny alarm
    // pokazałby linię samoczynną zamiast listy pod kursorem (§3.4).
    let elsewhere = !WidgetAutoOpen.mayTakeOver(expanded: machine.presentation == .expanded,
                                                singleAutoLineStanding: interaction.mode == .auto && machine.lineActive)
    if elsewhere, interaction.mode == .auto { interaction.mode = .lines }
    // Dwa razy z rzędu zignorowane to samo pytanie: bez linii samoczynnej (kropka w pasie, wiersz na liście).
    if !elsewhere, autoForm(k) == .none {
      log("widget.line skip ignored")
      return
    }
    let opened: Bool = { if case .open = interaction.mode { return true }; return false }()
    let r = autoLines.offer(k, now: now, expanded: elsewhere, listShown: !opened)
    perform(r.effects)
    if elsewhere {
      if !opened, case let .alarm(id) = k { blink(id) }
      return
    }
    guard let show = r.show else { return }
    // Nowa linia wyższego priorytetu zastąpiła rozłożoną samoczynną: ta zniknęła bez odpowiedzi (nie liczę zignorowania).
    autoOpenId = nil
    present(show, now: now)
    afterMachine(changed: true)
  }

  /// AKTUALIZACJA-W-TLE (17.11): jedna linia po udanej aktualizacji („modularOS updated · 12 changes”) — zwykła szara
  /// notka (`.note`, 4 s) przez `offerLine`. Przyjmuje tylko w spoczynku: rozwinięta lista albo rozłożone pytanie
  /// agenta = false (wołający ponawia), żeby linia nie przejmowała widoku ani nie przepadła na liście.
  @discardableResult
  func offerUpdateLine(_ text: String) -> Bool {
    guard geometry != nil, model.isMine,
          UpdatedLine.allowed(resting: machine.presentation == .resting, lineActive: machine.lineActive,
                              glaukaCard: glaukaCardUp)
    else { return false }
    offerLine(.note(text: text, agentId: nil))
    return true
  }

  /// Rozłożona linia samoczynna stoi (tryb `.open` tego agenta, termin linii w maszynie).
  private var autoOpenStanding: Bool {
    guard let id = autoOpenId, case .open(id) = interaction.mode else { return false }
    return true
  }

  private var anySending: Bool {
    interaction.sends.values.contains { if case .sending = $0 { return true }; return false }
  }

  private func autoForm(_ k: WidgetAutoKind) -> WidgetAutoForm {
    var agent: WidgetAgent?
    if case let .alarm(id) = k { agent = model.rows[id] }
    return WidgetAutoOpen.form(k, agent: agent, mine: model.isMine, linkUp: link == .up, sending: anySending,
                               memory: autoOpenMemory)
  }

  /// Pokazuje linię samoczynną `k` (już bieżącą w `autoLines`): agent czekający na odpowiedź do dania w widgecie —
  /// od razu rozłożony na `autoOpenMs`, reszta — jedna linia (§3.4). Termin w maszynie (`line`), kursor wstrzymuje.
  private func present(_ k: WidgetAutoKind, now: Int) {
    interaction.hoverRow = nil
    wasLine = true
    switch autoForm(k) {
    case let .open(id):
      log("widget.line show open")
      autoOpenId = id
      autoOpenKey = model.rows[id].map(WidgetAutoOpen.questionKey) ?? ""
      autoOpenMemory.shown(id, key: autoOpenKey)
      autoOpenShownAt = now
      // Kursor już w skorupie (np. stoi po zwinięciu, nad zastępowaną linią albo wszedł w odstępie między liniami):
      // `.mouseEntered` nie przyjdzie — zauważona od razu, lease idzie z `afterMachine` → `refresh` → `updateLease`.
      autoOpenSeen = WidgetAutoOpen.seenAtShow(cursorInside: autoLines.cursorInside)
      if autoOpenSeen { log("widget.line open seen at show") }
      interaction.mode = .open(id)
      measureOpen(id)
      machine.handle(.line(untilMs: now + WidgetLineTiming.autoOpenMs), now: now)
    case .line, .none:
      log("widget.line show \(WidgetController.lineClass(k))")
      autoOpenId = nil
      interaction.mode = .auto
      machine.handle(.line(untilMs: k.deadline(shownAt: now)), now: now)
    }
  }

  /// Koniec rozłożonej linii samoczynnej bez odpowiedzi w niej: termin (`ignored`) albo agent przestał czekać.
  /// Skorupa wraca do spoczynku (bursztyn w pasie zostaje), następna z kolejki po `autoOpenGapMs`.
  private func finishAutoOpen(ignored: Bool, now: Int) {
    guard let id = autoOpenId else { return }
    autoOpenId = nil
    if WidgetAutoOpen.countsAsIgnored(timedOut: ignored, linkUp: link == .up) {
      autoOpenMemory.ignored(id, key: autoOpenKey)
    } else if !ignored {
      autoOpenMemory.engaged(id)
    }
    perform(autoLines.dismiss(now: now))
    if machine.lineActive { machine.handle(.endLine, now: now) }
    wasLine = false
    interaction.mode = .lines
    log("widget.line end open")
    scheduleAutoResume(after: WidgetAutoOpen.gapAfter(.open(agentId: id)))
  }

  private func scheduleAutoResume(after ms: Int) {
    autoGap?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.autoGap = nil
      let now = WidgetController.nowMs()
      // Tylko ze spoczynku: lista pod kursorem albo ręcznie rozłożona linia nie są przestawiane (kolejka czeka na
      // zwinięcie albo znika z listą na ekranie).
      guard self.model.isMine, self.geometry != nil, !self.machine.lineActive, !self.cardUp,
            self.machine.presentation == .resting, let next = self.autoLines.resume(now: now) else { return }
      self.present(next, now: now)
      self.afterMachine(changed: true)
    }
    autoGap = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms), execute: item)
  }

  /// Użytkownik zaczął odpowiadać w rozłożonej linii samoczynnej (opcja, Allow/Deny, głos): od teraz to zwykła
  /// rozłożona linia (łaska po zjechaniu, odpowiedź jak po kliknięciu) — termin 6 s nie zamknie jej w trakcie wysyłki.
  /// Akcja odpowiedzi dla `id` może iść: linia rozłożona kliknięciem zawsze, samoczynna po `autoOpenArmMs`.
  private func armed(_ id: String, action: String) -> Bool {
    let now = WidgetController.nowMs()
    let shown: Int? = (autoOpenId == id && autoOpenStanding) ? autoOpenShownAt : nil
    if WidgetAutoOpen.armed(shownAtMs: shown, now: now), cardArm.armed(rowId: id, nowMs: now) { return true }
    log("widget.line open unarmed \(action)")
    return false
  }

  private func adoptAutoOpen(_ id: String) {
    guard autoOpenId == id, autoOpenStanding else { return }
    let now = WidgetController.nowMs()
    autoOpenId = nil
    autoOpenMemory.engaged(id)
    perform(autoLines.clicked(now: now))
    if machine.lineActive { machine.handle(.endLine, now: now) }
    wasLine = false
    machine.handle(.open(true), now: now)
    afterMachine(changed: true)
  }

  private static func lineClass(_ k: WidgetAutoKind) -> String {
    switch k {
    case .countdown: return "countdown"
    case .alarm: return "alarm"
    case .end: return "end"
    case .back: return "back"
    case .note: return "note"
    case .superNote: return "super-note"
    }
  }

  private func perform(_ effects: [WidgetAutoEffect]) {
    for e in effects {
      switch e {
      case let .awayAck(id):
        commands?.awayAck(id: id) { o in log("widget.away ack \(WidgetController.outcomeClass(o))") }
      }
    }
  }

  /// Linia agenta mignie raz w swoim miejscu (alarm przy rozwiniętej skorupie; linie są zamrożone, nie skaczą).
  private func blink(_ id: String) {
    interaction.blink.insert(id)
    refresh()
    blinkClear?.cancel()
    let item = DispatchWorkItem { [weak self] in
      self?.interaction.blink = []
      self?.refresh()
    }
    blinkClear = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
  }

  /// Klik w linię (§4.3): terminal, rozłożenie albo zwykła lista. Linia samoczynna działa tak samo, a klik w nią
  /// liczy się jako „widziana”.
  func lineTapped(_ l: WidgetLine) {
    let now = WidgetController.nowMs()
    if interaction.mode == .auto {
      perform(autoLines.clicked(now: now))
      if machine.lineActive { machine.handle(.endLine, now: now) }
      wasLine = false
    }
    switch l.action {
    case let .terminal(id):
      if l.kind == .end, let endId = l.id.split(separator: ":", maxSplits: 1).last.map(String.init) {
        markSeen(endId, via: .open)
      }
      enterTerminal(id)
    case let .open(id):
      // Kolejka (np. powrót) czeka do zwinięcia — rozłożona linia nie jest listą (§6.1).
      cardOpenedByClick = id
      interaction.mode = .open(id)
      interaction.hoverRow = nil
      measureOpen(id)
      machine.handle(.open(true), now: now)
      refresh()
    case .lines:
      setMode(.lines)
    case .none:
      break
    }
    afterMachine(changed: true)
  }

  /// Wejście w terminal agenta: alarm „skończył” gaśnie, nieobejrzany koniec workflowu → `seen via open`.
  private func enterTerminal(_ id: String) {
    // Skok do terminala z rozłożonej linii samoczynnej to zajęcie się nią, nie zignorowanie.
    if autoOpenId == id { finishAutoOpen(ignored: false, now: WidgetController.nowMs()) }
    if let a = model.rows[id], a.group == "done" { interaction.enteredDone.insert(WidgetInteraction.doneKey(a)) }
    if let e = model.workflowEnds?.first(where: { $0.rowId == id && !$0.seen }) { markSeen(e.id, via: .open) }
    focusAgent(id, ackKey: doneAlarmKey(id))
  }

  /// Liczba linii pytania rozłożonej karty zmierzona krojem (`NSString.boundingRect`), żeby wysokość z MOCore zgadzała
  /// się z tym, co narysuje SwiftUI. Wiersze polecenia zgody liczy MOCore w kolumnach kroju mono.
  private var openQuestionLines: Int?
  /// Karty R2: wiersze pytania (w całości) i kafli zmierzone krojem karty, po `WidgetCardMeasure.key`.
  private var cardMeasures: [String: WidgetCardMeasure] = [:]
  /// Pytania rozwinięte przyciskiem „Show more” (do zwinięcia skorupy).
  private var showMoreIds: Set<String> = []

  /// Wiersze tekstu `s` krojem `f` w szerokości `w`.
  private static func lines(_ s: String, font f: NSFont, width w: CGFloat, max m: Int) -> Int {
    let r = (s as NSString).boundingRect(with: CGSize(width: max(1, w), height: 10_000),
                                         options: [.usesLineFragmentOrigin], attributes: [.font: f])
    let natural = NSLayoutManager().defaultLineHeight(for: f)
    return min(m, max(1, Int((r.height / natural).rounded())))
  }

  private static func sansFont(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    if WidgetUI.hasInterTight, let f = NSFont(name: "Inter Tight", size: size) {
      return NSFontManager.shared.convert(f, toHaveTrait: weight == .regular ? [] : .boldFontMask)
    }
    return .systemFont(ofSize: size, weight: weight)
  }

  /// Karta R2: pytanie krojem zwykłym 15 pt, tytuły kafli 14 pt, opisy 13 pt, w szerokościach z `R2CardLayout`.
  @discardableResult
  private func measureCard(_ id: String) -> Bool {
    guard let a = model.rows[id], let g = geometry, let q = a.question else { return false }
    let key = WidgetCardMeasure.key(agentId: id, question: q)
    guard cardMeasures[key] == nil else { return false }
    let w = g.expandedWidth(left: g.wingWidth(viewState.leftWing), right: g.wingWidth(viewState.rightWing))
    let inner = R2CardLayout.innerWidth(listWidth: max(200, w - 2 * WidgetLineLayout.rowEdge))
    let tw = R2CardLayout.optionTextWidth(inner: inner)
    let label = Self.sansFont(14), desc = Self.sansFont(13)
    cardMeasures[key] = WidgetCardMeasure(
      questionLines: Self.lines(q.text, font: Self.sansFont(15, .medium), width: inner, max: R2CardLayout.questionFullMax),
      options: q.options.map { o in
        WidgetOptionLines(label: Self.lines(o.label, font: label, width: tw, max: R2CardLayout.optionLines),
                          desc: o.description.isEmpty ? 0
                            : Self.lines(o.description, font: desc, width: tw, max: R2CardLayout.optionLines))
      })
    return true
  }

  private func measureOpen(_ id: String) {
    openQuestionLines = nil
    measureCard(id)
    guard let a = model.rows[id], let g = geometry, let q = a.question else { return }
    let w = g.expandedWidth(left: g.wingWidth(viewState.leftWing), right: g.wingWidth(viewState.rightWing))
    // Karta: krój mono 12, interlinia 17, tekst za kolumną znaku, krawędzie 14 pt.
    let f = NSFont(name: "JetBrains Mono", size: SurfaceTokens.bodySize)
      ?? .monospacedSystemFont(ofSize: SurfaceTokens.bodySize, weight: .regular)
    let r = (q.text as NSString).boundingRect(
      with: CGSize(width: w - 2 * SurfaceTokens.rowEdge - SurfaceTokens.signColumn, height: 10_000),
      options: [.usesLineFragmentOrigin], attributes: [.font: f])
    let natural = NSLayoutManager().defaultLineHeight(for: f)
    openQuestionLines = min(WidgetLineLayout.maxQuestionLines, max(1, Int((r.height / natural).rounded())))
  }

  // MARK: alarmy (treść sprzed R2: kropki alarmów i ack)

  private func ack(_ key: String) {
    guard let acker, let agentId = flow.requestAck(key: key) else { return }
    refresh()
    acker.ack(agentId: agentId) { [weak self] status in
      guard let self, self.started else { return }
      self.flow.ackFinished(key: key, status: status)
      if status == 200 {
        log("widget.alarm ack ok")
      } else {
        log("widget.alarm ack failed reason=\(status.map { "http-\($0)" } ?? "unreachable")")
      }
      self.refresh()
      self.onUpdate?()
    }
  }

  // MARK: dane

  func received(_ s: AgentsSnapshot) {
    // Wyłączony dodatek Codex: jego wiersze nie wchodzą do wcięcia, listy ani menu paska (to samo `s` idzie dalej).
    let s0 = s.withPlugins(codex: Plugins.codexOn())
    // „Hide”: ukryci schodzą do „Others” zanim powstanie model (bez kropki, karty na górze, alarmu i linii).
    hiddenAgents.observe(s0, nowMs: Double(WidgetController.nowMs()))
    if !closedSessions.isEmpty {
      // Zamknięty wraca sam przy nowej aktywności: sesja znów w zbiorze „moich” = już nie zamknięta.
      let listed = Set((s0.mine?.visible ?? []) + (s0.mine?.others ?? []))
      closedSessions.subtract(s0.agents.filter { listed.contains($0.id) }.compactMap(\.sessionId))
    }
    unhiddenSnapshot = s0
    hiddenRows = hiddenAgents.value.rowIds(in: s0)
    syncMutes()
    let s = s0.withHidden(hiddenRows)
    let raw = WidgetModel(snapshot: s)
    let fresh = raw.newAlarms(since: lastSnapshotModel)
    let m = raw
    let loudAll = m.newLoudAlarms(since: lastSnapshotModel)
    workflows.observe(raw, nowMs: WidgetController.nowMs())
    // R2 (D6) / FOLLOW: przerywa tylko śledzony (wprost albo przez grupę) albo workflow; stary demon: każdy głośny.
    var loud = WidgetInterrupt.filter(loudAll, model: raw, workflows: workflows, pins: interaction.pinOverrides,
                                      follow: followOverrides.apply(to: raw.follow, daemonNow: raw.daemonNow))
    // R3 S6: w czasie nieobecności alarmy nie rozwijają widgetu (kropki zmieniają kolor; po powrocie linia zbiorcza).
    if WidgetAway.suppressesExpand(raw.away) { loud = [] }
    // Nowe pytanie albo prośba o zgodę: linia od razu, także agenta nieśledzonego i po krótkiej turze (dźwięk bez zmian).
    let asked = WidgetAskOffers.take(&askTracker, model: raw, loud: loud.map(\.agentId),
                                     away: WidgetAway.suppressesExpand(raw.away), canShow: geometry != nil && raw.isMine)
      .filter { !hiddenRows.contains($0) }
    // Nowy koniec ważnego workflowu → linia samoczynna (jego alarm „done” nie daje drugiej linii).
    let freshEnds = endTracker.fresh(raw.workflowEnds)
    var lineEnd: WidgetWorkflowEnd?
    if let e = freshEnds.first, !hiddenRows.contains(e.rowId) {
      if WidgetWorkflowEnds.interrupts(e, alarms: raw.alarms), !WidgetAway.suppressesExpand(raw.away) {
        lineEnd = e
        loud.removeAll { $0.agentId == e.rowId && $0.kind == "done" }
      } else {
        log("widget.wfend quiet")
      }
    }
    if let now = s.now { daemonOffsetMs = now - Date().timeIntervalSince1970 * 1000 }
    if store.daemonOffsetMs != daemonOffsetMs { store.daemonOffsetMs = daemonOffsetMs }
    if SuperagentDaemonClock.shared.offsetMs != daemonOffsetMs { SuperagentDaemonClock.shared.offsetMs = daemonOffsetMs }
    lastSnapshotModel = raw
    lastSnapshot = s
    plus.snapshot(s)
    rawModel = raw
    onSnapshotForMenu?(s)
    onAgents?(s.agents)
    settleInteraction(raw)
    focusOverrides.settle(with: raw.focusMode)
    followOverrides.settle(with: raw.follow)
    if filterMemory.observe(active: filterProject, model: raw, nowMs: WidgetController.nowMs()) {
      log("widget.filter expired")
      setFilter(nil)
    }
    if let ends = raw.workflowEnds {
      let unseen = Set(ends.filter { !$0.seen }.map(\.id))
      endSeenLocal = endSeenLocal.intersection(unseen)
      autoSeenSent = autoSeenSent.intersection(Set(ends.map(\.id)))
    }
    hiddenWorkflows.prune(raw)
    let shown = applySeen(raw.applying(pins: interaction.pinOverrides, snapshot: s))
    let changed = shown != model
    model = shown
    // Karta propozycji ustępuje agentowi, który właśnie zaczął czekać na człowieka.
    usageYield()
    turns.observe(shown)
    pulse.observe(shown)
    flow.update(alarms: raw.alarms, fresh: loud)
    if !loud.isEmpty || !asked.isEmpty, geometry != nil {
      if raw.isMine {
        if !loud.isEmpty { log("widget.alarm line") }
        for a in loud { offerLine(.alarm(agentId: a.agentId)) }
        if !asked.isEmpty { log("widget.ask line") }
        for id in asked { offerLine(.alarm(agentId: id)) }
      } else {
        log("widget.alarm expand")
        send(.alarm)
      }
    } else if !fresh.isEmpty {
      log(loudAll.isEmpty ? "widget.alarm quiet" : "widget.alarm no-bell")
    }
    if let e = lineEnd, geometry != nil {
      log("widget.wfend line")
      offerLine(.end(endId: e.id, rowId: e.rowId))
    }
    autoConfirmEnds(raw)
    observeAway(raw.away)
    refresh()
    if changed { onUpdate?() }
  }

  /// §6.2: ukończony, nieobejrzany koniec po 10 min od końca → `seen via ok` raz (tylko przy łączu `up`).
  private func autoConfirmEnds(_ m: WidgetModel) {
    guard link == .up else { return }
    for id in WidgetWorkflowEnds.autoSeen(m.workflowEnds, daemonNow: m.daemonNow, sent: autoSeenSent) {
      autoSeenSent.insert(id)
      commands?.workflowSeen(id: id, via: .ok) { o in log("widget.wfend seen ok-auto \(WidgetController.outcomeClass(o))") }
    }
  }

  func linkChanged(_ l: AgentsLink) {
    link = l
    switch l {
    case .up:
      log("widget.daemon up")
    case .down(let n):
      log("widget.daemon down failures=\(n) reason=\(poller?.lastFailure?.logName ?? "unknown")")
      plus.linkLost()
      // Usługa mogła ruszyć od nowa (wyciszenie żyje w jej pamięci): po powrocie łącza wyciszenia idą jeszcze raz.
      mutesSent = []
      model = .empty
      flow.reset()
      pulse = WidgetWingPulse()
      lastSnapshotModel = nil
      lastSnapshot = nil
      rawModel = .empty
      resetInteraction()
      resetR3()
      onSnapshotForMenu?(nil)
      onAgents?([])
    case .connecting:
      break
    }
    refresh()
    onUpdate?()
  }

  // MARK: linie, pinezka, odpowiedzi

  /// Po skoku do terminala: zwinięcie, chyba że skorupę trzyma „Keep open”.
  private func collapseAfterJump() {
    if model.isMine, machine.isPinned, !autoPinned { return }
    collapse()
  }

  private func resetInteraction() {
    for w in overrideClear.values { w.cancel() }
    overrideClear = [:]
    for w in sendClear.values { w.cancel() }
    sendClear = [:]
    blinkClear?.cancel()
    blinkClear = nil
    interaction = WidgetInteraction()
    hoverIntent.reset()
    rowFrames = [:]
    cardFrames = [:]
    store.voiceTarget = nil
    autoLines.reset()
    autoOpenId = nil
    autoGap?.cancel()
    autoGap = nil
    if machine.lineActive { machine.handle(.endLine, now: WidgetController.nowMs()) }
    wasLine = false
  }

  /// Po migawce: zdejmuje nadpisania pinezek, które demon już potwierdził, i nieaktualne „obejrzane skończył”.
  private func settleInteraction(_ m: WidgetModel) {
    guard let mn = m.mine else { return }
    for (id, p) in interaction.pinOverrides where mn.pin(id) == p {
      interaction.pinOverrides[id] = nil
      overrideClear[id]?.cancel()
      overrideClear[id] = nil
    }
    let done = Set(m.rows.values.filter { $0.group == "done" }.map(WidgetInteraction.doneKey))
    interaction.enteredDone = interaction.enteredDone.intersection(done)
    autoOpenMemory.prune(keep: Set(m.rows.keys))
    // Sprzątanie: schowanie potwierdzone (wiersza nie ma już w `mine`) — wróci sam przy nowej aktywności.
    let listed = Set(mn.visible + mn.others)
    interaction.dismissed = interaction.dismissed.intersection(listed)
    if let h = interaction.hoverRow, m.rows[h] == nil, h != "superagent" {
      interaction.hoverRow = nil
    }
    // Rozłożona linia, której agent przestał czekać, wraca do listy.
    // ta sama karta co akcja linii — pytanie sędziego bez opcji też trzyma linię otwartą.
    if case let .open(id) = interaction.mode, !WidgetList.opensLine(m.rows[id]), interaction.sends[id] == nil {
      if autoOpenId == id {
        // Rozłożona samoczynnie, a agent dostał odpowiedź gdzie indziej: chowa się jej własną drogą.
        finishAutoOpen(ignored: false, now: WidgetController.nowMs())
        afterMachine(changed: true)
        return
      }
      interaction.mode = .lines
      machine.handle(.open(false), now: WidgetController.nowMs())
    }
  }

  /// „Hide” na wierszu agenta (lista, karta pytania albo zgody, „Others”) i na kropce-agencie. Przypięty wprost
  /// zostaje też odpięty (ukryty nie stoi po stronie przypiętych). Nic nie idzie do agenta: pytanie i prośba o zgodę
  /// czekają dalej, odpowiedź z „Others” zwykłą drogą.
  func hideAgent(_ id: String) {
    guard let s = unhiddenSnapshot, hiddenAgents.hide(rowId: id, in: s, nowMs: Double(WidgetController.nowMs())) else { return }
    log("widget.hide agent")
    if let f = viewState.follow ?? r3Context().follow, f.items.contains(where: { $0.kind == .agent && $0.id == id }) {
      togglePin(id)
    } else if viewState.follow == nil, (interaction.pinOverrides[id] ?? rawModel.mine?.pin(id))?.pinned == true {
      togglePin(id)
    }
    reapplyHidden(closing: [id])
  }

  /// „Hide” na kropce grupy (tab, projekt): agenci tej grupy z chwili kliknięcia schodzą do „Others”, kropka znika.
  /// Agent, który dołączy do grupy później, jest widoczny normalnie.
  func hideGroup(_ id: String) {
    guard let s = unhiddenSnapshot, hiddenAgents.hide(group: id, in: s, nowMs: Double(WidgetController.nowMs())) else { return }
    log("widget.hide group")
    reapplyHidden(closing: hiddenAgents.value.rowIds(in: s))
  }

  /// „Show” w „Others”: ukryty wraca na swoje miejsce (ukryty razem z kropką-grupą — cały zbiór z tamtego kliknięcia).
  func showAgent(_ id: String) {
    guard let s = unhiddenSnapshot, hiddenAgents.show(rowId: id, in: s) else { return }
    log("widget.hide show")
    reapplyHidden(closing: [])
  }

  /// Przeliczenie modelu z ostatniej migawki po zmianie ukrytych. Linie układają się od nowa (zamrożenie znika), karta
  /// ukrytego się zamyka. Alarmy odsłoniętego nie liczą się jako nowe (bez linii samoczynnej po „Show”).
  private func reapplyHidden(closing: Set<String>) {
    guard let s0 = unhiddenSnapshot else { refresh(); return }
    hiddenRows = hiddenAgents.value.rowIds(in: s0)
    syncMutes()
    let s = s0.withHidden(hiddenRows)
    let raw = WidgetModel(snapshot: s)
    lastSnapshotModel = raw
    lastSnapshot = s
    rawModel = raw
    flow.update(alarms: raw.alarms, fresh: [])
    model = applySeen(raw.applying(pins: interaction.pinOverrides, snapshot: s))
    interaction.freeze = WidgetLineFreeze()
    if case let .open(id) = interaction.mode, closing.contains(id) { interaction.mode = .lines }
    if case let .alarm(agentId: a)? = autoLines.current, closing.contains(a), interaction.mode == .auto { interaction.mode = .lines }
    refresh()
    onUpdate?()
  }

  /// Dźwięk alarmu i baner gra usługa: ukryte sesje dostają tam wyciszenie, odsłonięte i zakończone — odciszenie.
  /// Tylko dźwięk i baner: prośba o zgodę zostaje czekająca, nic nie idzie do agenta. Odmowa usługi zostaje w dzienniku
  /// (bez ponawiania do utraty łącza); ukrycie w aplikacji działa wtedy jak dotąd.
  private func syncMutes() {
    guard link == .up, let c = commands else { return }
    let want = hiddenAgents.sessionIds
    for sid in want.subtracting(mutesSent).sorted() {
      mutesSent.insert(sid)
      c.mute(sessionId: sid, on: true) { o in log("widget.hide mute on \(WidgetController.outcomeClass(o))") }
    }
    for sid in mutesSent.subtracting(want).sorted() {
      mutesSent.remove(sid)
      c.mute(sessionId: sid, on: false) { o in log("widget.hide mute off \(WidgetController.outcomeClass(o))") }
    }
  }

  /// Model z nadpisaniami pinezek z ostatniej migawki (klik działa od razu).
  private func rebuildModel() {
    guard let s = lastSnapshot else { return }
    model = rawModel.applying(pins: interaction.pinOverrides, snapshot: s)
    refresh()
    onUpdate?()
  }

  /// Kropka grupy pod punktem ekranu (pole trafienia = kropka + odstęp, cała wysokość pasa).
  private func tabAt(_ p: CGPoint) -> String? {
    guard let g = geometry else { return nil }
    let (lw, rw) = (g.wingWidth(viewState.leftWing), g.wingWidth(viewState.rightWing))
    let dotsLeft = !viewState.sides.followOnLeft
    let anchors = g.wingAnchors(left: lw, right: rw)
    let zone = dotsLeft ? anchors.left : anchors.right
    let items = dotsLeft ? viewState.left : viewState.right
    let frames = WidgetBandLayout.frames(items, in: zone, leading: dotsLeft)
    for (i, item) in items.enumerated() where i < frames.count {
      guard case let .tab(id, _, _, _) = item else { continue }
      let f = frames[i]
      let hit = CGRect(x: f.midX - (WidgetLayout.dot + WidgetLayout.dotGap) / 2, y: zone.minY,
                       width: WidgetLayout.dot + WidgetLayout.dotGap, height: zone.height)
      if hit.contains(p) { return id }
    }
    return nil
  }

  /// D4: kropki w spoczynku nie rozwijają widgetu (najechanie = sama nazwa grupy). Strona śledzonych
  /// (linia postępu, kropki) też nie — najechanie daje etykietę „co się dzieje” pod pasem.
  private func excludesHover(_ p: CGPoint) -> Bool {
    model.isMine && machine.presentation == .resting && (tabAt(p) != nil || wingItemAt(p) != nil)
  }

  /// Linia pod punktem ekranu (ramki zgłasza widok w układzie hosta).
  private func rowAt(_ p: CGPoint) -> String? {
    guard let panel else { return nil }
    let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
    return WidgetHoverIntent.hit(point: local, headers: rowFrames, preferred: interaction.hoverRow)
  }

  /// Karta pytania albo zgody pod punktem ekranu (cała karta, nie tylko nagłówek): id jej wiersza. Tylko prawy klik.
  func cardAt(_ p: CGPoint) -> String? {
    guard let panel, machine.presentation == .expanded else { return nil }
    let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
    return cardFrames.first { $0.value.contains(local) }?.key
  }

  /// Ruch kursora nad panelem (układ ekranu; nil = poza skorupą): kropka grupy i linia pod kursorem (pinezka od razu,
  /// bez opóźnienia; ruch bez ruchu myszy odsiewa `WidgetHoverIntent`).
  private func pointerMoved(_ p: CGPoint?) {
    guard model.isMine, panel != nil else { return }
    let moved = hoverIntent.moved(to: p)
    let tab = p.flatMap(tabAt)
    // Strona śledzonych tylko w spoczynku: po rozwinięciu to samo mówią linie.
    let wing = machine.presentation == .resting ? p.flatMap(wingItemAt) : nil
    if tab != interaction.tabHover || wing != interaction.wingHover {
      interaction.tabHover = tab
      interaction.wingHover = wing
      refresh()
    }
    guard machine.presentation == .expanded, let p else {
      if interaction.hoverRow != nil, p == nil {
        interaction.hoverRow = nil
        refresh()
      }
      return
    }
    guard moved else { return }
    let id = rowAt(p)
    let row = id == "superagent" ? nil : id
    guard row != interaction.hoverRow else { return }
    interaction.hoverRow = row
    refresh()
  }

  /// Alarm „skończył” agenta do potwierdzenia przy wejściu w jego terminal (D5: gaśnie po wejściu).
  private func doneAlarmKey(_ id: String) -> String? {
    flow.queue.first { $0.agentId == id && $0.kind == "done" }?.key
  }

  /// D3: klik w pas = terminal najpilniejszego. Stary demon: przypnij / odepnij jak przed R2.
  private func bandTapped() {
    guard model.isMine else {
      send(.click)
      return
    }
    guard let id = model.urgentId else { return }
    enterTerminal(id)
  }

  /// D5: klik w lewe skrzydło = terminal przypiętego (najstarszy czekający, inaczej agent z motywu). R3: gdy skrzydło
  /// niesie biegnący workflow — jego agent.
  private func leftWingTapped() {
    if viewState.leftKind == .workflow, let row = WidgetLeftWing.runningWorkflowRow(model) {
      enterTerminal(row.id)
      return
    }
    guard let id = model.leftWingTarget else { return }
    enterTerminal(id)
  }

  /// D4: klik w kropkę tabu = ten tab w Obsidianie na najpilniejszym agencie.
  private func focusTab(_ tabId: String) {
    guard let c = commands else {
      showNote(AgentFocus.unreachableText)
      return
    }
    c.focusTab(tabId: tabId) { [weak self] o in
      guard let self else { return }
      log("widget.focus-tab \(WidgetController.outcomeClass(o))")
      if o == .ok {
        WidgetController.activate(bundleId: "md.obsidian")
        self.collapseAfterJump()
      } else {
        self.showNote(WidgetCommands.text(o))
      }
    }
  }

  static func outcomeClass(_ o: WidgetCommandOutcome) -> String {
    switch o {
    case .ok: return "ok"
    case .refused: return "refused"
    case .unsupported: return "unsupported"
    case .unreachable: return "unreachable"
    }
  }

  /// Pinezka (D5) i „Follow” / „Unfollow” w menu: demon z `follow` → `POST /api/follow`; demon R2/R3 → przypięcie
  /// (`POST /api/pin`, słownik jak po FOLLOW). Od razu w widoku (nadpisanie), potwierdza demon.
  func togglePin(_ id: String) {
    guard model.isMine else { return }
    if let f = viewState.follow ?? r3Context().follow {
      let row = model.rows[id]
      setFollow(id, on: !f.contains(id), kind: .agent, name: row?.name ?? "",
                state: row.map(WidgetChips.state) ?? .idle)
      return
    }
    var p = interaction.pinOverrides[id] ?? rawModel.mine?.pin(id) ?? WidgetPin()
    p.pinned.toggle()
    if p.pinned, model.pinnedIds.count >= 5 {
      showNote(WidgetCommands.pinLimitText)
      return
    }
    interaction.pinOverrides[id] = p
    overrideClear[id]?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.overrideClear[id] = nil
      self.interaction.pinOverrides[id] = nil
      self.rebuildModel()
    }
    overrideClear[id] = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(WidgetController.pinOverrideMs), execute: item)
    rebuildModel()
    guard let c = commands else { return }
    c.pin(agentId: id, pinned: p.pinned, bell: nil) { [weak self] o in
      guard let self else { return }
      log("widget.pin \(WidgetController.outcomeClass(o))")
      guard o != .ok else { return }
      self.overrideClear[id]?.cancel()
      self.overrideClear[id] = nil
      self.interaction.pinOverrides[id] = nil
      self.rebuildModel()
      self.showNote(WidgetCommands.text(o), agentId: id)
    }
  }

  private func setSend(_ id: String, _ st: WidgetSendState?) {
    if let st, case .sending = st { adoptAutoOpen(id) }
    interaction.sends[id] = st
    sendClear[id]?.cancel()
    sendClear[id] = nil
    if let st, case .sending = st {} else if st != nil {
      let item = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.sendClear[id] = nil
        self.interaction.sends[id] = nil
        self.refresh()
      }
      sendClear[id] = item
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(WidgetLineTiming.autoMs), execute: item)
    }
    refresh()
  }

  /// Po udanej odpowiedzi rozłożona linia składa się do jednej: „Docs · ✓ Answer sent” na 4 s (§4.5 pkt 7).
  private func answered(_ id: String, text: String) {
    let now = WidgetController.nowMs()
    if case .open(id) = interaction.mode {
      interaction.mode = .lines
      machine.handle(.open(false), now: now)
      // Kolejka odłożona przy rozłożonej linii zostaje: pokaże się po „Answer sent”.
      let r = autoLines.offer(.note(text: text, agentId: id), now: now, expanded: false)
      perform(r.effects)
      if let k = r.show {
        interaction.mode = .auto
        machine.handle(.line(untilMs: k.deadline(shownAt: now)), now: now)
        wasLine = true
      }
      afterMachine(changed: true)
    } else {
      showNote(text, agentId: id)
    }
  }

  /// D2: wybór opcji (`POST /api/answer {id, option}`).
  private func answer(_ id: String, options: [Int], requestId: String?) {
    guard let c = commands, !options.isEmpty else { return }
    if case .sending = interaction.sends[id] { return }
    let one = options.count == 1 ? options[0] : nil
    setSend(id, .sending(option: one))
    c.answer(agentId: id, options: options, requestId: requestId) { [weak self] o in
      guard let self else { return }
      log("widget.answer \(WidgetController.outcomeClass(o))")
      if o == .ok {
        self.setSend(id, .sent(option: one))
        self.answered(id, text: "✓ Answer sent")
      } else {
        self.setSend(id, .failed(WidgetCommands.text(o, codex: self.model.rows[id]?.provider == "codex") ?? WidgetCommands.failedText))
      }
    }
  }

  /// D9: „Allow” / „Deny” (`POST /api/permission {id, allow}`); w stanie wysyłki 1 = allow, 0 = deny.
  private func permission(_ id: String, allow: Bool, requestId: String?) {
    guard let c = commands else { return }
    if case .sending = interaction.sends[id] { return }
    setSend(id, .sending(option: allow ? 1 : 0))
    c.permission(agentId: id, allow: allow, requestId: requestId) { [weak self] o in
      guard let self else { return }
      log("widget.permission \(WidgetController.outcomeClass(o))")
      if o == .ok {
        self.setSend(id, .sent(option: allow ? 1 : 0))
        self.answered(id, text: allow ? "✓ Allowed" : "Denied")
      } else {
        self.setSend(id, .failed(WidgetCommands.text(o, codex: self.model.rows[id]?.provider == "codex") ?? WidgetCommands.failedText))
      }
    }
  }

  /// Wiersz głosu nagrywa dla agenta (`WidgetVoice`), nil = koniec.
  func setVoiceTarget(_ id: String?) {
    guard store.voiceTarget != id else { return }
    store.voiceTarget = id
  }

  /// D2: tekst z dyktowania do agenta (`POST /api/answer {id, text}`). `rid` = pytanie widoczne przy starcie nagrania;
  /// gdy w międzyczasie przyszło inne pytanie, usługa odpowiada „changed” zamiast przypisać tekst nowemu.
  func answerText(_ id: String, requestId rid: String?, _ text: String) {
    setVoiceTarget(nil)
    guard let c = commands else {
      showNote(AgentFocus.unreachableText, agentId: id)
      return
    }
    setSend(id, .sending(option: nil))
    c.answer(agentId: id, text: text, requestId: rid) { [weak self] o in
      guard let self else { return }
      log("widget.answer voice \(WidgetController.outcomeClass(o))")
      if o == .ok {
        self.setSend(id, .sent(option: nil))
        self.answered(id, text: "✓ Answer sent")
      } else {
        self.setSend(id, .failed(WidgetCommands.text(o, codex: self.model.rows[id]?.provider == "codex") ?? WidgetCommands.failedText))
      }
    }
  }

  // MARK: R3 — skupienie, koniec workflowu, powrót, lease, mostek

  /// Legendy klawiszy we wcięciu: ustawienie „Show keyboard hints” (domyślnie wyłączone). Tu jedyne miejsce odczytu.
  static var keyHintsOn: Bool { WidgetSettingsStore.app.value.keyHints }
  /// Dodatek dyktowania (domyślnie wyłączony): mikrofon i dyktowanie odpowiedzi w karcie. Tu jedyne miejsce odczytu.
  static var dictationOn: Bool { Plugins(storage: UserDefaults.standard).isOn(.dictation) }

  /// Stan rund 3 i kierunku A do widoku.
  private func r3Context() -> WidgetR3Context {
    let focus = focusOverrides.apply(to: model.focusMode, tabs: model.tabs, daemonNow: model.daemonNow)
    var c = WidgetR3Context(focus: focus, petActive: bridge.petActive, autoRings: Set(bridge.autoRings.keys))
    c.glaukaCharacter = WidgetSettingsStore.app.value.glaukaCharacter
    c.follow = followOverrides.apply(to: model.follow, daemonNow: model.daemonNow)
    c.sides = sides
    c.filterProject = filterProject
    c.superagent = link == .up ? bridge.superagent : nil
    c.mpRuns = link == .up ? bridge.mpRuns : []
    c.superNote = superNote
    c.autoLine = interaction.mode == .auto ? autoLines.current : nil
    c.note = note
    c.listening = glaukaHeard
    c.trails = trailOrigins()
    if case .open = interaction.mode {
      c.openQuestionLines = openQuestionLines
    }
    c.cardMeasures = cardMeasures
    c.showMore = showMoreIds
    c.hidden = hiddenWorkflows
    c.hiddenAgents = hiddenRows
    c.keyHints = WidgetController.keyHintsOn
    // Ten Mac i Maki, które sterują agentem z listy (sparowane Maki bez agentów w liście się nie liczą).
    c.macCount = WidgetListTitle.macCount(trails: c.trails, agents: Set(model.rows.keys))
    c.dictation = WidgetController.dictationOn
    if let g = geometry {
      c.bandHeight = g.bandHeight
      c.ceiling = WidgetLineLayout.ceiling(screenHeight: g.screen.frame.height)
      let w = g.expandedWidth(left: g.wingWidth(viewState.leftWing), right: g.wingWidth(viewState.rightWing))
      c.listWidth = max(200, w - 2 * WidgetLineLayout.rowEdge)
      c.cellWidth = SurfaceUI.cellWidth
    }
    if let g = geometry, g.bandHeight > 0 {
      c.listFocus = machine.cursorOver
    }
    return c
  }

  /// Lease widza: tylko rozłożona linia z pytaniem albo zgodą (S6, MINIMAL-A §4.5 pkt 9).
  private func updateLease() {
    guard let c = commands else { return }
    let want = WidgetLease.wants(viewState, autoOpenUnseen: autoOpenStanding && !autoOpenSeen)
    let now = WidgetController.nowMs()
    if lease.shouldSend(ready: want, nowMs: now) {
      log("widget.lease ready=\(want ? 1 : 0)")
      c.viewer(id: viewerId, ready: want)
    }
    leaseTimer?.cancel()
    leaseTimer = nil
    guard want else { return }
    let item = DispatchWorkItem { [weak self] in
      self?.leaseTimer = nil
      self?.updateLease()
    }
    leaseTimer = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(WidgetLease.renewMs), execute: item)
  }

  /// F3-APP (projekt §2 stany 1b–9): karta szkicu Glauki pod skorupą widgetu (520 pt, góra na dole skorupy). Bez
  /// widgetu przy wcięciu: dymek z promptem i Copy przy sowie (`bridge.glaukaAnchor`).
  func glaukaCardChanged() {
    let store = bridge.glaukaCard
    glaukaYieldChanged(bridge.glaukaCardVisible && (store.look.active || store.card.isOpen))
    guard bridge.glaukaCardVisible, store.visible else {
      if let p = cardPanel, p.isVisible { p.orderOut(nil) }
      return
    }
    let p = cardPanel ?? GlaukaCardPanel(root: GlaukaCardRoot(store: store, actions: bridge.glaukaCardActions))
    if cardPanel == nil { cardPanel = p }
    p.host.rootView = GlaukaCardRoot(store: store, actions: bridge.glaukaCardActions)
    let bubble = lastShell == nil
    if store.bubbleOnly != bubble { store.bubbleOnly = bubble }
    let hump = lastShell != nil && lastBelow > 0
    if store.underHump != hump { store.underHump = hump }
    // Projekt 2026-11-18, Z2: karta szkicu = lista pod wcięciem + rozszerzenie obok (strona z miejsca na ekranie).
    // Bez geometrii widgetu lista i tak staje środkiem na skorupie (szerokość domyślna albo skorupy).
    let screen = lastShell.flatMap { s in NSScreen.screens.first { $0.frame.contains(CGPoint(x: s.midX, y: s.maxY - 1)) } }
      ?? NSScreen.main
    let ext = GlaukaExtensionLayout.make(shell: lastShell, cardScene: store.isCardScene,
                                         expandedWidth: geometry?.metrics.expandedWidth,
                                         visible: screen?.visibleFrame ?? .infinite)
    if let l = ext, store.ext != l { store.ext = l }
    p.place(under: lastShell, below: lastBelow, near: bridge.glaukaAnchor, ext: ext)
    if !p.isVisible { p.stageFrontRegardless() }
    p.syncKey(bridge.glaukaCardKey)
  }

  /// STYK (runda 3): karta Glauki weszła na ekran albo z niego zeszła. Stojąca linia samoczynna nie gaśnie pod kartą
  /// (termin wstrzymany w maszynie); po zamknięciu wraca do swojego terminu, a kolejka rusza po `resumeAfterCardMs`.
  private func glaukaYieldChanged(_ up: Bool) {
    guard up != glaukaCardUp else { return }
    // Człowiek otworzył kartę Glauki: karta pytania o restart ustępuje (w menu zostaje „Restart to update”).
    if up { UpdateCardPresenter.shared.dismiss() }
    let before = cardUp
    glaukaCardUp = up
    log(up ? "widget.line yield to glauka card" : "widget.line glauka card gone")
    cardUpChanged(before: before)
  }

  /// Karta pytania o restart weszła na ekran albo z niego zeszła: to samo ustąpienie co przy karcie Glauki.
  func updateCardChanged(_ up: Bool) {
    guard up != updateCardUp else { return }
    let before = cardUp
    updateCardUp = up
    log(up ? "widget.line yield to update card" : "widget.line update card gone")
    cardUpChanged(before: before)
  }

  private func cardUpChanged(before: Bool) {
    guard cardUp != before else { return }
    let now = WidgetController.nowMs()
    let changed = machine.holdLine(cardUp, now: now)
    if !cardUp { scheduleAutoResume(after: WidgetGlaukaYield.resumeAfterCardMs) }
    if changed { afterMachine(changed: true) } else { armDeadline() }
  }

  /// Karta pytania o restart może stanąć pod skorupą: widget tego Maca w spoczynku, bez linii samoczynnej i bez karty
  /// Glauki (te same warunki co linia po aktualizacji).
  var updateCardAllowed: Bool {
    geometry != nil && model.isMine
      && UpdatedLine.allowed(resting: machine.presentation == .resting, lineActive: machine.lineActive, glaukaCard: glaukaCardUp)
  }

  /// Skorupa widgetu i wystająca pod nią część garbu (punkty ekranu); nil bez geometrii.
  var updateCardAnchor: (shell: CGRect, below: CGFloat)? {
    guard geometry != nil, let s = lastShell else { return nil }
    return (s, lastBelow)
  }

  /// Mostek W2 → W1: pet, obwódki, superagent (linia, odliczanie, notki), rozmowa.
  private func subscribeBridge() {
    bridgeSubs = [
      bridge.$petActive.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
        DispatchQueue.main.async { self?.refresh() }
      },
      bridge.$autoRings.receive(on: DispatchQueue.main).sink { [weak self] r in
        guard let self else { return }
        if self.store.autoRings != r { self.store.autoRings = r }
        DispatchQueue.main.async { self.refresh() }
      },
      bridge.$superagent.receive(on: DispatchQueue.main).sink { [weak self] v in
        DispatchQueue.main.async { self?.superagentChanged(v) }
      },
      bridge.$mpRuns.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
        DispatchQueue.main.async { self?.refresh() }
      },
      bridge.$superNote.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] n in
        DispatchQueue.main.async { if let n { self?.deliverSuperNote(n, asLine: false) } }
      },
      bridge.$superNotice.receive(on: DispatchQueue.main).sink { [weak self] n in
        DispatchQueue.main.async { if let n { self?.superNoticeArrived(n) } }
      },
      bridge.$conversationOpen.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] open in
        DispatchQueue.main.async { self?.conversationChanged(open) }
      },
      bridge.$glaukaListening.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] heard in
        DispatchQueue.main.async { self?.listeningChanged(heard) }
      },
      // F3-APP: karta szkicu — widoczność, klawiatura i każda zmiana stanu (wysokość panelu idzie za treścią).
      bridge.$glaukaCardVisible.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
        DispatchQueue.main.async { self?.glaukaCardChanged() }
      },
      bridge.$glaukaCardKey.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
        DispatchQueue.main.async { self?.glaukaCardChanged() }
      },
      bridge.glaukaCard.objectWillChange.debounce(for: .milliseconds(16), scheduler: DispatchQueue.main).sink { [weak self] _ in
        if self?.cardPanel?.isVisible == true { self?.glaukaCardChanged() }
      },
    ]
  }

  /// Skorupa rozwinięta z jakiegokolwiek powodu (lista, linia samoczynna, rozłożona linia) — sowa się chowa (§8.3:
  /// zerknięcie tylko w spoczynku; §8.4). Otwarta rozmowa i tak wygrywa w `GlaukaPetModel.resolve` (sowa z kapsułą
  /// stoi wtedy pod dołem skorupy).
  private func bridgeExpanded() {
    GlaukaPetController.shared.shellExpanded(machine.presentation == .expanded)
  }

  /// Nowe odliczanie superagenta → linia samoczynna priorytetu 1 do `fireAt` (dawne `holds[.autoCountdown]`).
  private func superagentChanged(_ v: SuperagentView?) {
    if let v, let st = SuperagentLineState.make(v), let d = st.decisionId, let f = st.fireAt, !countdownsShown.contains(d) {
      countdownsShown.insert(d)
      let nowEpoch = Date().timeIntervalSince1970 * 1000 + daemonOffsetMs
      let until = WidgetController.nowMs() + Int(max(0, f - nowEpoch))
      offerLine(.countdown(decisionId: d, untilMs: until))
    }
    // Odliczanie odwołane albo wysłane: linia znika od razu.
    if case let .countdown(d, _)? = autoLines.current, interaction.mode == .auto,
       v.flatMap(SuperagentLineState.make)?.decisionId != d, machine.lineActive {
      machine.handle(.endLine, now: WidgetController.nowMs())
      afterMachine(changed: true)
    }
    // Notka wstrzymana na czas odliczania idzie teraz.
    flushDeferredSuperNote()
    refresh()
  }

  /// Notka superagenta (nowe `notice.id`): zdanie w linii superagenta przez 4 s; w spoczynku linia samoczynna.
  private func superNoticeArrived(_ n: SuperagentNotice) {
    guard !noticesShown.contains(n.id) else { return }
    noticesShown.insert(n.id)
    deliverSuperNote(n.text, asLine: true)
  }

  /// Odliczanie trwa: linia superagenta niesie prompt. Termin minął o > 1 s (demon nie zdążył podać nowego stanu)
  /// = już nie odlicza, żeby wstrzymana notka nie czekała bez końca.
  private var superFireAt: Double? {
    guard let f = bridge.superagent.flatMap(SuperagentLineState.make)?.fireAt else { return nil }
    return f + 1_000 > Date().timeIntervalSince1970 * 1000 + daemonOffsetMs ? f : nil
  }
  private var superCountdown: Bool { superFireAt != nil }

  private func flushDeferredSuperNote() {
    guard let d = deferredSuperNote, !superCountdown else { return }
    deferredSuperNote = nil
    deliverSuperNote(d.text, asLine: d.asLine)
  }

  /// Notka superagenta nie zastępuje promptu w odliczaniu (czytałaby się jak „Deck ← notka”): czeka do końca
  /// odliczania (najwyżej 15 s), potem idzie zwykłą drogą. Linia samoczynna innego rodzaju → notka do kolejki.
  private func deliverSuperNote(_ text: String, asLine: Bool) {
    if let f = superFireAt {
      deferredSuperNote = (text, asLine)
      let wait = max(0, f + 1_000 - (Date().timeIntervalSince1970 * 1000 + daemonOffsetMs))
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(wait) + 50)) { [weak self] in
        self?.flushDeferredSuperNote()
      }
      return
    }
    if asLine, machine.presentation == .resting || (interaction.mode == .auto && machine.lineActive) {
      offerLine(.superNote(text: text))
    } else {
      showSuperNote(text)
    }
  }

  private func showSuperNote(_ text: String) {
    superNote = text
    superNoteClear?.cancel()
    let item = DispatchWorkItem { [weak self] in
      self?.superNote = nil
      if self?.bridge.superNote != nil { self?.bridge.superNote = nil }
      self?.refresh()
    }
    superNoteClear = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(WidgetLineTiming.autoMs), execute: item)
    refresh()
  }

  /// WIDGET-R4: Glauka zaczęła albo skończyła słuchać (przycisk Glauki). Powód `listening` trzyma skorupę rozwiniętą,
  /// choć otwarta rozmowa wyłącza najechanie; koniec słuchania oddaje skorupę zwykłym regułom (sowa z kapsułą prowadzi
  /// dalej rozmowę, jak przy „Talk to Glauka”).
  private func listeningChanged(_ heard: String?) {
    let was = glaukaHeard != nil
    glaukaHeard = heard
    if was != (heard != nil) {
      log("widget.glauka \(heard != nil ? "listening" : "listening-end")")
      let changed = machine.handle(.listen(heard != nil || plus.state.open || appAskUp), now: WidgetController.nowMs())
      afterMachine(changed: changed)
    }
    refresh()
  }

  /// WIDGET-R4: klik w przycisk Glauki — ta sama rozmowa co „Talk to Glauka”, tryb głosu (start / stop nagrania).
  func glaukaTapped() {
    guard glaukaOn else { return }
    if machine.isPinned, glaukaHeard == nil { send(.click) }
    bridge.talkVoice?()
  }

  /// Szerokość tekstu linii krojem linii (Inter Tight 13 pt; nazwa półgruba), jak rysuje `LineRowView`.
  static let measureLineText: WidgetLineFit.Measure = { text, bold in
    let f = bold ? lineFonts.bold : lineFonts.regular
    return (text as NSString).size(withAttributes: [.font: f]).width
  }
  /// Krój wiersza listy: JetBrains Mono 12 pt (nazwa 600), jak `SurfaceUI.body`.
  static let lineFonts: (regular: NSFont, bold: NSFont) = {
    let fm = NSFontManager.shared
    let r = fm.font(withFamily: "JetBrains Mono", traits: [], weight: 5, size: 12)
      ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
    let b = fm.font(withFamily: "JetBrains Mono", traits: [], weight: 8, size: 12)
      ?? .monospacedSystemFont(ofSize: 12, weight: .semibold)
    return (r, b)
  }()

  /// Wariant przycisku Glauki: `WidgetGlaukaButton.selected`, a w uprzęży zrzutów nadpisanie z `widget.glauka.variant`.
  var glaukaVariant: WidgetGlaukaButtonVariant {
    UserDefaults.standard.string(forKey: "widget.glauka.variant").flatMap(WidgetGlaukaButtonVariant.init(rawValue:))
      ?? WidgetGlaukaButton.selected
  }

  /// Przycisk Glauki na ekranie (rozwinięta skorupa z treścią kierunku A, Glauka włączona albo właśnie słucha).
  var glaukaButtonShown: Bool {
    WidgetGlaukaButton.shows(expanded: machine.presentation == .expanded, glaukaOn: glaukaOn,
                             body: viewState.body?.lines, listening: glaukaHeard != nil)
  }

  /// Rozmowa z Glauką otwarta: najechanie nie rozwija linii, skorupa z najechania się zwija (§8.4).
  private func conversationChanged(_ open: Bool) {
    let changed = machine.blockHover(open, now: WidgetController.nowMs())
    afterMachine(changed: changed)
  }

  /// Końce obejrzane lokalnie (klik w linię końca, znak w pasie, linię agenta), zanim demon potwierdzi.
  private func applySeen(_ m: WidgetModel) -> WidgetModel {
    guard !endSeenLocal.isEmpty, var ends = m.workflowEnds else { return m }
    for i in ends.indices where endSeenLocal.contains(ends[i].id) && ends[i].seenAt == nil {
      ends[i].seenAt = m.daemonNow ?? 0
    }
    var out = m
    out.workflowEnds = ends
    return out
  }

  private func markSeen(_ id: String, via: WidgetWorkflowEndVia, failed: (() -> Void)? = nil) {
    guard !endSeenLocal.contains(id) else { return }
    endSeenLocal.insert(id)
    model = applySeen(model)
    commands?.workflowSeen(id: id, via: via) { [weak self] o in
      log("widget.wfend seen \(via.rawValue) \(WidgetController.outcomeClass(o))")
      guard let self, o != .ok, o != .unsupported else { return }
      self.endSeenLocal.remove(id)
      failed?()
      self.rebuildModel()
    }
  }

  /// Zdjęcie znaku workflowu z pasa (dwuklik, „Dismiss”). Koniec: ta sama droga potwierdzenia co „ok”
  /// (`POST /api/workflow-ends/seen`, `via: "ok"`); odmowa usługi przywraca znak. Biegnący przebieg: tylko lokalnie, do
  /// jego końca — żadnego żądania, workflow i agent pracują dalej.
  func dismissWorkflow(_ sign: WidgetWorkflowSign) {
    hiddenWorkflows.hide(sign)
    let ends: [String]
    switch sign {
    case let .end(id): ends = [id]
    case let .running(_, _, e): ends = e
    }
    log("widget.wfend dismiss \(ends.isEmpty ? "run" : "end")")
    for id in ends where model.workflowEnds?.first(where: { $0.id == id })?.seen == false {
      markSeen(id, via: .ok) { [weak self] in self?.hiddenWorkflows.ends.remove(id) }
    }
    refresh()
  }

  /// Klik w znak końca workflowu: pierwszy klik od razu terminal agenta workflowu (jak przed dwuklikiem), drugi klik
  /// dwukliku zdejmuje znak.
  func endMarkClick(_ id: String, clickCount: Int) {
    if clickCount >= 2 { dismissWorkflow(.end(id)) } else { leftTarget(.workflowEnd(id)) }
  }

  /// Klik w wiersz śledzonych (zwolnienie bez przeciągnięcia), bez czekania: pierwszy klik od razu robi to samo co
  /// dotąd (terminal albo grupa), drugi klik dwukliku (`clickCount` 2 z systemu) zdejmuje znak workflowu z wiersza.
  func followRowClick(_ id: String, clickCount: Int) {
    if clickCount >= 2 {
      if let sign = viewState.followLine(id)?.sign { dismissWorkflow(sign) }
      return
    }
    guard let l = viewState.follow?.item(id) else { return }
    leftTarget(l.kind == .agent ? .agent(l.id) : .group(l.id))
  }

  /// Klik w element lewego skrzydła (S2): znak końca → terminal agenta workflowu (+ obejrzane), tab → jego terminal,
  /// agent → jego terminal, grupa → `/api/focus-group`.
  func leftTarget(_ t: WidgetLeftTarget) {
    switch t {
    case let .workflowEnd(id):
      guard let e = model.workflowEnds?.first(where: { $0.id == id }) else { return }
      markSeen(id, via: .open)
      enterTerminal(e.rowId)
    case let .tab(id): focusTab(id)
    case let .agent(id): enterTerminal(id)
    case let .group(id): focusGroup(id)
    }
  }

  /// „Stop turn” (S6, menu): Esc do terminala hosta; odmowa = notka na linii.
  func stopTurn(_ id: String) {
    guard let c = commands else { return }
    c.interrupt(agentId: id) { [weak self] o in
      log("widget.interrupt \(WidgetController.outcomeClass(o))")
      if o != .ok { self?.showNote(WidgetCommands.text(o), agentId: id) }
    }
  }

  // MARK: Sprzątanie — „Close” (menu) i „Clear finished”

  /// „Close”: linia od razu wyszarzona w swoim miejscu (znika po zwinięciu — lista nie skacze), demon chowa agenta
  /// do nowej aktywności; odmowa = linia wraca z notką.
  func dismissRow(_ id: String) {
    guard model.mine?.tidy == true, let c = commands else { return }
    interaction.dismissed.insert(id)
    if interaction.hoverRow == id { interaction.hoverRow = nil }
    refresh()
    c.dismiss(agentId: id) { [weak self] o in
      guard let self else { return }
      log("widget.dismiss \(WidgetController.outcomeClass(o))")
      guard o != .ok else { return self.noteClosed([id]) }
      self.interaction.dismissed.remove(id)
      self.refresh()
      self.showNote(WidgetCommands.text(o), agentId: id)
    }
  }

  /// „Clear finished”: demon chowa skończonych i bezczynnych; schowane znikają od razu.
  private func tidyFinished() {
    guard model.mine?.tidy == true, let c = commands else { return }
    c.tidy(projectId: model.filter?.projectId == filterProject ? filterProject : nil) { [weak self] o, ids in
      guard let self else { return }
      log("widget.tidy \(WidgetController.outcomeClass(o)) n=\(ids.count)")
      guard o == .ok else { self.showNote(WidgetCommands.text(o)); return }
      self.noteClosed(ids)
      self.interaction.dismissed.formUnion(ids)
      // „Clear finished” to prośba o nowy układ: schowani znikają od razu, reszta układa się od nowa.
      self.interaction.freeze = WidgetLineFreeze()
      self.refresh()
    }
  }

  // MARK: R3 — powrót po nieobecności (S6), kierunek A: linia samoczynna

  private func observeAway(_ a: WidgetAwayState?) {
    autoLines.prune(awayId: a?.id)
    guard let a else { removeAwayMonitors(); return }
    switch a.state {
    case .away:
      installAwayMonitors()
    case .returned:
      removeAwayMonitors()
      if WidgetAway.shouldShow(a, moved: false, shownIds: awayShown) { showReturn(a) }
    case .present:
      removeAwayMonitors()
    }
  }

  /// Pierwszy ruch myszy po nieobecności (globalny monitor aplikacji; bez zgody Dostępności).
  private func installAwayMonitors() {
    guard awayMonitors.isEmpty else { return }
    let handler: () -> Void = { [weak self] in
      guard let self, let a = self.model.away else { return }
      self.removeAwayMonitors()
      if WidgetAway.shouldShow(a, moved: true, shownIds: self.awayShown) { self.showReturn(a) }
    }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { _ in handler() }) {
      awayMonitors.append(g)
    }
    if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { e in handler(); return e }) {
      awayMonitors.append(l)
    }
  }

  private func removeAwayMonitors() {
    for m in awayMonitors { NSEvent.removeMonitor(m) }
    awayMonitors.removeAll()
  }

  /// Linia powrotu (4 s, raz na nieobecność); potwierdzenie do demona wysyła kolejka (`WidgetAutoLines`).
  private func showReturn(_ a: WidgetAwayState) {
    awayShown.insert(a.id)
    guard !a.isEmpty, geometry != nil else { return }
    log("widget.away line")
    offerLine(.back(awayId: a.id))
    usageReturned(finished: a.finished.count, waiting: a.waiting.count)
  }

  // MARK: R3 — gest skupienia (S1)

  /// Skupienie dostępne: demon podaje `focusMode` (inaczej przeciąganie bez reakcji, prawy klik bez menu).
  private var focusAvailable: Bool { model.isMine && viewState.focus != nil && link == .up }

  /// Linia skupienia pod punktem ekranu.
  private func focusLineAt(_ p: CGPoint) -> String? {
    guard let z = followZones() else { return nil }
    let zone = z.follow
    let frames = WidgetBandLayout.frames(z.followItems, in: zone, leading: !viewState.sides.followOnLeft)
    for (i, item) in z.followItems.enumerated() where i < frames.count {
      guard case let .focusLines(lines) = item, !lines.isEmpty else { continue }
      let f = frames[i]
      guard p.x >= f.minX - 4, p.x <= f.maxX + 4, p.y >= zone.minY, p.y <= zone.maxY else { continue }
      let n = lines.count
      let h: CGFloat = n <= 1 ? 14 : 9
      let block = CGFloat(n) * h + CGFloat(n - 1) * WidgetFocusLayout.rowGap
      let top = zone.midY + block / 2                      // y ekranu rośnie w górę
      let row = Int(((top - p.y) / (h + WidgetFocusLayout.rowGap)).rounded(.down))
      return lines[min(n - 1, max(0, row))].tabId
    }
    return nil
  }

  func gesture(_ e: NSEvent, at p: CGPoint) -> Bool {
    // „+” nie ma menu prawego kliku (ani „Hide”); lewy klik obsługuje sam znak.
    if e.type == .rightMouseDown, plusAt(p) { return true }
    // Znak Twojego Maca albo sowa People: prawy klik daje „Hide from the notch” (lewy klik obsługuje sam znak).
    if e.type == .rightMouseDown, let c = macWingCellAt(p) { return notchHideMenu(c, event: e) }
    if e.type == .rightMouseDown, model.isMine, link == .up, contentMenu(e, at: p) { return true }
    if viewState.follow != nil, model.isMine, link == .up { return followGesture(e, at: p) }
    switch e.type {
    case .rightMouseDown:
      if model.isMine, let id = workflowEndAt(p) { return bandMenu(e, dismiss: .end(id)) }
      guard focusAvailable else { return model.isMine && bandMenu(e) }
      if let id = tabAt(p) ?? focusLineAt(p) {
        showFocusMenu(tabId: id, event: e)
        return true
      }
      return bandMenu(e)
    case .leftMouseDown:
      guard focusAvailable else { return false }
      if let id = tabAt(p) {
        drag = WidgetTabDrag(tabId: id, source: .right, start: p)
      } else if let id = focusLineAt(p) {
        drag = WidgetTabDrag(tabId: id, source: .left, start: p)
      } else {
        return false
      }
      panel?.gestureActive = true
      return true
    case .leftMouseDragged:
      guard var d = drag else { return false }
      d.move(to: p)
      drag = d
      if d.active, let panel {
        if d.source == .right, interaction.draggingTab != d.tabId {
          interaction.draggingTab = d.tabId
          refresh()
        }
        let hue = model.tabs?.first { $0.id == d.tabId }?.state.hue ?? .dim
        store.ghost = WidgetGhost(x: p.x - panel.frame.minX, hue: hue)
      }
      return true
    case .leftMouseUp:
      guard var d = drag, let g = geometry else { return false }
      let outcome = d.release(at: p, notch: g.notch, followSide: viewState.sides.followZone)
      drag = nil
      store.ghost = nil
      interaction.draggingTab = nil
      panel?.gestureActive = false
      switch outcome {
      case let .click(id): focusTab(id)
      case let .focus(id): setFocus(id, on: true)
      case let .unfocus(id): setFocus(id, on: false)
      case .cancel: refresh()
      }
      return true
    default:
      return false
    }
  }

  /// Skupienie / zdjęcie: od razu w widoku (nadpisanie), potwierdza demon w ≤ 4 s, inaczej cofnięcie z notką.
  func setFocus(_ tabId: String, on: Bool) {
    guard let c = commands else { return }
    let t = model.tabs?.first { $0.id == tabId }
    focusOverrides.set(tabId, WidgetFocusOverride(on: on, atMs: WidgetController.nowMs(), name: t?.name ?? "",
                                                  state: t?.state ?? .idle))
    armFocusTimer()
    refresh()
    c.focusMode(tabId: tabId, on: on) { [weak self] o in
      guard let self else { return }
      log("widget.focusmode \(on ? "on" : "off") \(WidgetController.outcomeClass(o))")
      guard o != .ok else { return }
      self.focusOverrides.remove(tabId)
      self.refresh()
      self.showNote(o == .unsupported ? WidgetFocusOverrides.failedText : WidgetCommands.text(o))
    }
  }

  private func armFocusTimer() {
    focusTimer?.cancel()
    focusTimer = nil
    guard let at = focusOverrides.nextDeadline else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.focusTimer = nil
      let gone = self.focusOverrides.expired(nowMs: WidgetController.nowMs())
      for id in gone { self.focusOverrides.remove(id) }
      if !gone.isEmpty {
        log("widget.focusmode expired")
        self.showNote(WidgetFocusOverrides.failedText)
      }
      self.armFocusTimer()
      self.refresh()
    }
    focusTimer = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(0, at - WidgetController.nowMs())), execute: item)
  }

  private func resetR3() {
    followOverrides = WidgetFollowOverrides()
    followTimer?.cancel()
    followTimer = nil
    chipFrames = [:]
    focusOverrides = WidgetFocusOverrides()
    focusTimer?.cancel()
    focusTimer = nil
    drag = nil
    panel?.gestureActive = false
    store.ghost = nil
    endTracker = WidgetWorkflowEndTracker()
    endSeenLocal = []
    autoSeenSent = []
    removeAwayMonitors()
    leaseTimer?.cancel()
    leaseTimer = nil
    lease.reset()
    countdownsShown = []
    deferredSuperNote = nil
    superNote = nil
    superNoteClear?.cancel()
    superNoteClear = nil
  }

  // MARK: dostęp z rozszerzeń (FOLLOW, menu)

  func showNoteText(_ text: String?, agentId: String? = nil) { showNote(text, agentId: agentId) }
  func focusTabPublic(_ id: String) { focusTab(id) }
  func enterTerminalPublic(_ id: String) { enterTerminal(id) }
  func collapseAfterJumpPublic() { collapseAfterJump() }

  // MARK: „+” — nowy agent

  /// „+” w pasie: usługa odpowiada, demon z `mine`, uruchamianie dostępne, jest ekran.
  var plusShown: Bool {
    geometry != nil && WidgetPlus.available(linkUp: link == .up, mine: model.isMine, spawnAvailable: lastSnapshot?.spawnAvailable)
  }

  /// Zmiana pola albo karty: otwarte trzyma skorupę rozwiniętą (powód `listening`), pole przyjmuje klawiaturę.
  private func plusChanged() {
    let open = plus.state.open
    if open, interaction.mode == .auto { interaction.mode = .lines }
    let hold = open || glaukaHeard != nil || appAskUp
    if machine.listening != hold {
      let changed = machine.handle(.listen(hold), now: WidgetController.nowMs())
      afterMachine(changed: changed)
    }
    panel?.acceptsKeys = open && plus.state.phase == .compose
    refresh()
  }

  // MARK: pytanie aplikacji

  /// Po wybudzeniu Maca karty po terminie od razu dostają `timeout` (bez czekania na zegar odliczania).
  func observeWake(_ center: NotificationCenter) {
    if let w = appAskWake { w.center.removeObserver(w.token) }
    let token = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
      self?.appAskWoke()
    }
    appAskWake = (center, token)
  }

  /// Wybudzenie: termin kart liczony od nowa zegarem ciągłym.
  func appAskWoke() {
    guard !appAsks.queue.isEmpty else { return }
    log("widget.appask wake")
    appAsks.tick()
  }

  /// Karta pytania aplikacji stoi (skorupa zostaje rozwinięta, jak przy słuchaniu Glauki i polu „+”).
  private var appAskUp: Bool { appAsks.queue.current != nil }

  /// Kolejka kart się zmieniła: trzymanie skorupy, zegar odliczania i terminu, przerysowanie.
  private func appAskChanged() {
    let hold = appAskUp || plus.state.open || glaukaHeard != nil
    if machine.listening != hold {
      let changed = machine.handle(.listen(hold), now: WidgetController.nowMs())
      afterMachine(changed: changed)
    }
    let live = Set(appAsks.queue.all.map(\.ask.id))
    appAskLines = appAskLines.filter { live.contains($0.key) }
    appAskTick?.cancel()
    appAskTick = nil
    if !appAsks.queue.isEmpty {
      let item = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.appAskTick = nil
        self.appAsks.tick()
        // Odliczanie i uzbrojenie przycisku: przerysowanie co sekundę (tick bez zmian kolejki nie woła `onChange`).
        self.appAskChanged()
      }
      appAskTick = item
      appAskSchedule(item)
    }
    refresh()
  }

  /// Kliknięcie w kartę (jedyna droga odpowiedzi; przed przerwą i na innej karcie nic nie robi).
  func appAskTap(_ id: String, _ c: AppAskChoice) {
    if appAsks.tap(id, c) { log("widget.appask \(c == .button ? "button" : c == .second ? "second" : "not-now")") }
  }

  // MARK: propozycja dźwięku i banerów

  /// Linia powrotu pokazała skończonych i czekających: licznik dnia, potem sprawdzenie po zniknięciu linii.
  func usageReturned(finished: Int, waiting: Int) {
    let now = usageNow(), cal = usageCalendar
    usageOffer.update { UsageOffer.counted(&$0, finished: finished, waiting: waiting, now: now, calendar: cal) }
    usageLater(attempt: 0)
  }

  /// Sprawdzenie po czasie linii powrotu; dopóki coś stoi przy wcięciu, co `usageRetrySeconds`, najwyżej
  /// `usageRetries` razy.
  static let usageFirstSeconds: TimeInterval = Double(WidgetLineTiming.autoMs) / 1000 + 1
  static let usageRetrySeconds: TimeInterval = 15
  static let usageRetries = 8

  private func usageLater(attempt: Int) {
    usageCheck?.cancel()
    let item = DispatchWorkItem { [weak self] in
      self?.usageCheck = nil
      self?.usageTry(attempt: attempt)
    }
    usageCheck = item
    usageSchedule(attempt == 0 ? Self.usageFirstSeconds : Self.usageRetrySeconds, item)
  }

  /// Stan przy wcięciu dla reguły: linia powrotu (stoi albo czeka) i wszystko inne, co zajmuje wcięcie.
  func usageInputs(sound: Bool, banners: Bool) -> UsageOfferInputs {
    let back = autoLines.current?.awayId != nil || autoLines.pending.contains { $0.awayId != nil }
    let busy = !appAsks.queue.isEmpty || plus.state.open || glaukaHeard != nil || cardUp || machine.lineActive
      || machine.presentation != .resting || autoLines.current != nil || !autoLines.pending.isEmpty
      || UsageOffer.agentWaits(Array(model.rows.values))
    return UsageOfferInputs(sound: sound, banners: banners, present: model.away?.state != .away, busy: busy,
                            returnLineUp: back)
  }

  func usageTry(attempt: Int) {
    guard started || TestRun.isActive else { return }
    usageSignals { [weak self] sound, banners in
      guard let self, let banners else { return }
      self.usageOffer.update { UsageOffer.settle(&$0, sound: sound, banners: banners) }
      let i = self.usageInputs(sound: sound, banners: banners)
      switch UsageOffer.decide(self.usageOffer.load(), now: self.usageNow(), calendar: self.usageCalendar, i) {
      case .none: return
      case .wait:
        if attempt < Self.usageRetries { self.usageLater(attempt: attempt + 1) }
      case let .offer(count):
        self.usageShow(UsageOfferCard(count: count, soundOff: !sound, bannersOff: !banners, pinned: self.usagePinned,
                                      guide: self.usageGuideAvailable()))
      }
    }
  }

  /// Karta propozycji stoi, a agent zaczął czekać na człowieka (karta Allow, pytanie, błąd): karta schodzi od razu,
  /// bez kliknięcia; sprawdzenie wraca przy następnej linii powrotu.
  func usageYield() {
    guard appAsks.queue.current?.ask.id == UsageOffer.askId, UsageOffer.agentWaits(Array(model.rows.values)) else { return }
    log("widget.usage yield")
    appAsks.withdraw(UsageOffer.askId)
  }

  /// Jakiś agent przypięty (dźwięk i banery działają tylko dla przypiętych).
  private var usagePinned: Bool {
    if let f = r3Context().follow { return !f.items.isEmpty }
    return !model.pinnedIds.isEmpty
  }

  /// Karta propozycji i jej odpowiedź.
  func usageShow(_ card: UsageOfferCard) {
    let now = usageNow(), cal = usageCalendar
    appAsks.offer(AppAsk(offer: card)) { [weak self] r in
      guard let self else { return }
      let at = self.usageNow()
      switch r.choice {
      case .button?:
        log("widget.usage turn-on")
        self.usageTurnOn(card.soundOff, card.bannersOff) { [weak self] ok in
          guard let self else { return }
          log("widget.usage turn-on \(ok ? "saved" : "failed")")
          self.usageOffer.update { UsageOffer.answered(&$0, ok ? .turnOn : .failed, now: at) }
          if !ok { self.showNote(AgentCopy.usageOfferTurnOnFailed) }
        }
      case .second?:
        log("widget.usage set-up")
        let guide = self.usageGuide
        DispatchQueue.main.async { [weak self] in
          let opened = guide(AgentCopy.usageOfferPrompt)
          if !opened { log("widget.usage set-up unavailable") }
          self?.usageOffer.update { UsageOffer.answered(&$0, opened ? .setUp : .failed, now: at) }
        }
      case .notNow?:
        log("widget.usage not-now")
        self.usageOffer.update { UsageOffer.answered(&$0, .notNow, now: at) }
      case nil:
        log("widget.usage \(r.answer.rawValue)")
        if r.answer == .timeout { self.usageOffer.update { UsageOffer.answered(&$0, .timeout, now: at) } }
        // Ustąpiła agentowi (albo nie stanęła): dzień się nie liczy, karta wraca przy następnej okazji.
        if r.answer == .busy {
          let cal = self.usageCalendar
          self.usageOffer.update { UsageOffer.withdrawn(&$0, now: at, calendar: cal) }
        }
      }
    }
    if appAsks.queue.current?.ask.id == UsageOffer.askId {
      log("widget.usage shown")
      usageOffer.update { UsageOffer.shown(&$0, now: now, calendar: cal) }
    }
  }

  /// Treść karty na ekranie: w wierszu agenta wołającego (sesja z `sid8`), inaczej samodzielnie „modularOS”.
  private func appAskBody(r3: WidgetR3Context) -> WidgetLinesBody? {
    guard let e = appAsks.queue.current, machine.presentation == .expanded else {
      appAsks.observe(contentKey: nil)
      return nil
    }
    let now = appAsks.now()
    let agent = AppAskFace.row(sid8: e.ask.sid8, agents: Array(model.rows.values))
    let row = agent.map { a in
      (agentId: a.id, name: WidgetLineText.name(a.name), hue: WidgetList.state(a).hue)
    }
    var face = AppAskFace.make(e, row: row, nowMs: now, armed: appAsks.queue.armed(nowMs: now))
    appAsks.observe(contentKey: face.contentKey)
    face.armed = appAsks.queue.armed(nowMs: now)
    // Karta zasłania listę: liczba agentów z kartą Allow albo pytaniem (bez nazw, bez kolejki pytań aplikacji).
    face.waiting = AgentCopy.agentsWaiting(AppAskFace.waitingAgents(Array(model.rows.values), except: face.agentId))
    if let m = measureAppAsk(face, r3: r3) {
      face.sentenceLines = m.sentence
      face.cardLines = m.card
    }
    return WidgetLines.appAskBody(e.ask, face: face, r3: r3, keepOpen: keepOpen)
  }

  private func measureAppAsk(_ f: AppAskFace, r3: WidgetR3Context) -> (sentence: Int, card: Int)? {
    if let m = appAskLines[f.id] { return m }
    guard geometry != nil else { return nil }
    let m = Self.appAskMeasure(f, listWidth: r3.listWidth)
    appAskLines[f.id] = m
    return m
  }

  /// Wiersze zdania i treści karty pytania aplikacji krojem karty (wiersze ułożone przez `NSLayoutManager`, z zapasem
  /// 12 pt szerokości: tekst SwiftUI łamie odrobinę wcześniej, a karta nie może ucinać).
  static func appAskMeasure(_ f: AppAskFace, listWidth: CGFloat) -> (sentence: Int, card: Int) {
    let w = R2CardLayout.innerWidth(listWidth: listWidth) - 12
    return (sentence: min(3, appAskLineCount(f.sentence, font: sansFont(15, .medium), width: w)),
            card: min(16, appAskLineCount(f.card, font: sansFont(13), width: w)))
  }

  static func appAskLineCount(_ s: String, font: NSFont, width: CGFloat) -> Int {
    let storage = NSTextStorage(string: s, attributes: [.font: font])
    let lm = NSLayoutManager()
    let tc = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
    tc.lineFragmentPadding = 0
    lm.addTextContainer(tc)
    storage.addLayoutManager(lm)
    lm.ensureLayout(for: tc)
    var n = 0, i = 0
    while i < lm.numberOfGlyphs {
      var r = NSRange()
      lm.lineFragmentRect(forGlyphAt: i, effectiveRange: &r)
      i = max(i + 1, NSMaxRange(r))
      n += 1
    }
    return max(1, n)
  }

  /// Menu wyboru „+”: foldery z `canSpawn` i na końcu „Choose folder…” (systemowy wybór i `projects/add`) albo
  /// Claude Code / Codex (Codex tylko z włączonym i wykrytym dodatkiem). Wybór niczego nie uruchamia.
  func plusMenu(folders: Bool) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    let st = plus.state
    if folders {
      for f in st.folders {
        add(menu, f.label) { [weak self] in self?.plus.pickFolderId(f.id) }.state = f.id == st.folder?.id ? .on : .off
      }
      if !st.folders.isEmpty { menu.addItem(.separator()) }
      add(menu, WidgetPlusCopy.chooseFolder) { [weak self] in self?.plus.chooseFolder() }
    } else {
      for p in WidgetPlusProvider.allCases where p == .claude || st.codexAllowed {
        add(menu, p.title) { [weak self] in self?.plus.pickProvider(p) }.state = p == st.provider ? .on : .off
      }
    }
    return menu
  }

  private func showPlusMenu(folders: Bool) {
    let menu = plusMenu(folders: folders)
    if let e = NSApp.currentEvent, let presentMenu { presentMenu(menu, e); return }
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }

  /// Punkt ekranu nad WIDOCZNYM „+” w pasie (pole kliknięcia 22 × 22 pt na wysokości pasa). Ramki dosunięte do prawej
  /// krawędzi strefy (`leading: false`) w obu skrzydłach, tak jak rysuje je `WidgetView` (skrzydła wyrównane do
  /// `.trailing`). Niewidoczny znak (spoczynek) niczego nie przyjmuje: puste miejsce zachowuje się jak reszta pasa.
  func plusAt(_ p: CGPoint) -> Bool {
    guard let g = geometry, viewState.plusVisible else { return false }
    let (lw, rw) = (g.wingWidth(viewState.leftWing), g.wingWidth(viewState.rightWing))
    let a = g.wingAnchors(left: lw, right: rw)
    for (items, zone) in [(viewState.left, a.left), (viewState.right, a.right)] {
      let frames = WidgetBandLayout.frames(items, in: zone, leading: false)
      for (i, item) in items.enumerated() where i < frames.count {
        guard case .plus = item else { continue }
        if frames[i].insetBy(dx: -2, dy: -4).contains(p) { return true }
      }
    }
    return false
  }

  /// Komórka prawego skrzydła (znak Maca albo sowa) pod punktem ekranu. Komórki stoją w ramce elementu od lewej, co
  /// `macCellGap`, jak w `MacWingView`; `+N` i głowa osoby nie mają menu.
  func macWingCellAt(_ p: CGPoint) -> MacWingCell? {
    guard let g = geometry else { return nil }
    let a = g.wingAnchors(left: g.wingWidth(viewState.leftWing), right: g.wingWidth(viewState.rightWing))
    let frames = WidgetBandLayout.frames(viewState.right, in: a.right, leading: false)
    for (i, item) in viewState.right.enumerated() where i < frames.count {
      guard case let .macs(wing) = item else { continue }
      let f = frames[i]
      guard p.y >= a.right.minY, p.y <= a.right.maxY, p.x >= f.minX, p.x <= f.maxX else { continue }
      let step = SurfaceTokens.macCell.width + SurfaceTokens.macCellGap
      let k = Int(((p.x - f.minX) / step).rounded(.down))
      guard wing.cells.indices.contains(k), p.x - f.minX - CGFloat(k) * step <= SurfaceTokens.macCell.width else { return nil }
      switch wing.cells[k] {
      case .mac, .owl: return wing.cells[k]
      case .person: return nil
      }
    }
    return nil
  }

  /// Menu prawego kliku na znaku Maca albo sowie: jedna pozycja „Hide from the notch”. Tylko widok: para zostaje,
  /// pytania i prompty działają dalej; ukryta sowa sama nie wraca (czekające prośby liczy ikona modularOS w pasku
  /// menu); przywraca podmenu „Visible in the notch” w menu tej ikony.
  private func notchHideMenu(_ c: MacWingCell, event: NSEvent) -> Bool {
    let menu = NSMenu()
    switch c {
    case let .mac(m):
      add(menu, NotchVisibilityCopy.hide) { NotchVisibilityStore.shared.setMac(m.peerId, hidden: true) }
    case .owl:
      add(menu, NotchVisibilityCopy.hide) { NotchVisibilityStore.shared.setPeople(hidden: true) }
    case .person:
      return false
    }
    if let presentMenu { presentMenu(menu, event); return true }
    guard let v = panel?.contentView else { return true }
    NSMenu.popUpContextMenu(menu, with: event, for: v)
    return true
  }

  // MARK: menu — dostęp z `WidgetMenus.swift`

  /// Skorupa przypięta „Keep open” (przełącznik maszyny). Z „Keep open” skorupa stoi w trybie linii albo „More”.
  func toggleKeepOpen() {
    autoPinned = false
    if interaction.mode == .auto || { if case .open = interaction.mode { return true }; return false }() {
      interaction.mode = .lines
    }
    send(.click)
  }

  var keepOpen: Bool { machine.isPinned && !autoPinned }

  /// „Talk to Glauka”: wyłącza „Keep open”, sowa się wysuwa i od razu otwiera kapsułę.
  func talkToGlauka() {
    if machine.isPinned { send(.click) }
    bridge.talk?()
  }

  /// Linia pod punktem ekranu (id linii albo „superagent”).
  func lineAt(_ p: CGPoint) -> String? {
    guard machine.presentation == .expanded else { return nil }
    return rowAt(p) ?? cardAt(p)
  }

  /// Glauka włączona w Ustawieniach (pozycja „Talk to Glauka”).
  /// Autopilot etap 1 (projekt §4 w. 9): przycisk Glauki zależy od lokalnego ustawienia „Glauka” (cała postać), nie od
  /// komentarzy po zdarzeniach (`model.glauka` z usługi).
  var glaukaOn: Bool { WidgetSettingsStore.app.value.glaukaCharacter && bridge.talk != nil }
}

extension WidgetController {
  // MARK: FOLLOW — gesty, menu, kliki (§2.2, §3.4, §4)

  /// Strona śledzonych i strona kropek w punktach ekranu.
  private func followZones() -> (follow: CGRect, followItems: [WidgetBandItem], dots: CGRect)? {
    guard let g = geometry else { return nil }
    let (lw, rw) = (g.wingWidth(viewState.leftWing), g.wingWidth(viewState.rightWing))
    let a = g.wingAnchors(left: lw, right: rw)
    return viewState.sides.followOnLeft ? (a.left, viewState.left, a.right) : (a.right, viewState.right, a.left)
  }

  /// Wiersz śledzonych pod punktem ekranu: (id, rodzaj).
  func followRowAt(_ p: CGPoint) -> WidgetFollowLine? {
    guard let z = followZones() else { return nil }
    let left = viewState.sides.followOnLeft
    let frames = WidgetBandLayout.frames(z.followItems, in: z.follow, leading: !left)
    for (i, item) in z.followItems.enumerated() where i < frames.count {
      guard case let .followRows(lines, _) = item, !lines.isEmpty else { continue }
      let f = frames[i]
      guard p.x >= f.minX - 4, p.x <= f.maxX + 4, p.y >= z.follow.minY, p.y <= z.follow.maxY else { continue }
      let n = lines.count
      let top = z.follow.midY + WidgetFollowLayout.blockHeight(rows: n) / 2      // y ekranu rośnie w górę
      return lines[WidgetFollowLayout.row(atOffset: top - p.y, rows: n)]
    }
    return nil
  }

  /// Element strony śledzonych pod punktem ekranu (wiersz, mała kropka, znak końca) ze środkiem w układzie okna panelu.
  func wingItemAt(_ p: CGPoint) -> WidgetWingHover? {
    guard viewState.follow != nil, let z = followZones(), let panel else { return nil }
    guard p.y >= z.follow.minY, p.y <= z.follow.maxY else { return nil }
    let left = viewState.sides.followOnLeft
    let frames = WidgetBandLayout.frames(z.followItems, in: z.follow, leading: !left)
    for (i, item) in z.followItems.enumerated() where i < frames.count {
      let f = frames[i]
      guard p.x >= f.minX - 4, p.x <= f.maxX + 4 else { continue }
      var row = 0
      if case let .followRows(lines, _) = item, !lines.isEmpty {
        let top = z.follow.midY + WidgetFollowLayout.blockHeight(rows: lines.count) / 2
        row = WidgetFollowLayout.row(atOffset: top - p.y, rows: lines.count)
      }
      guard let t = WidgetWingHover.target(item, row: row) else { return nil }
      return WidgetWingHover(target: t, x: f.midX - panel.frame.minX,
                             maxChars: WidgetWingLabel.maxChars(width: panel.frame.width))
    }
    return nil
  }

  /// Chip pod punktem ekranu (ramki zgłasza widok w układzie hosta).
  private func chipAt(_ p: CGPoint) -> String? {
    guard let panel, machine.presentation == .expanded else { return nil }
    let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
    return chipFrames.first { $0.value.contains(local) }?.key
  }

  func followGesture(_ e: NSEvent, at p: CGPoint) -> Bool {
    let groups = model.groups
    switch e.type {
    case .rightMouseDown:
      if let id = tabAt(p) {
        guard let fid = WidgetDotTarget.followId(dotId: id, groups: groups) else { return true }   // „reszta”: bez menu
        let grp = groups?.group(id)
        showFollowMenu(id: fid, kind: fid.hasPrefix("agent:") ? .agent : .group, name: grp?.name ?? "",
                       state: grp?.state ?? .idle, event: e, customize: true, hide: hideDot(id))
        return true
      }
      if let l = followRowAt(p) {
        showFollowMenu(id: l.id, kind: l.kind, name: l.name, state: .idle, event: e, customize: true, sign: l.sign)
        return true
      }
      if let id = workflowEndAt(p) { return bandMenu(e, dismiss: .end(id)) }
      if let chip = chipAt(p), !chip.isEmpty, chip != "more" {
        let name = viewState.body?.lines?.moreView?.chips?.chips.first { $0.id == chip }?.name ?? ""
        showFollowMenu(id: "proj:\(chip)", kind: .group, name: name, state: .idle, event: e, customize: false)
        return true
      }
      return bandMenu(e)
    case .leftMouseDown:
      if let id = tabAt(p) {
        drag = WidgetTabDrag(tabId: id, source: .dots, start: p)
      } else if let l = followRowAt(p) {
        drag = WidgetTabDrag(tabId: l.id, source: .follow, start: p)
      } else {
        return false
      }
      panel?.gestureActive = true
      return true
    case .leftMouseDragged:
      guard var d = drag else { return false }
      d.move(to: p)
      drag = d
      if d.active, let panel {
        // „Reszta” i „Other” nie dają się śledzić: przeciąganie bez ducha (klik nadal działa).
        if d.source == .dots, WidgetDotTarget.followId(dotId: d.tabId, groups: groups) == nil { return true }
        if d.source == .dots, interaction.draggingTab != d.tabId {
          interaction.draggingTab = d.tabId
          refresh()
        }
        let hue = groups?.group(d.tabId)?.state.hue ?? model.tabs?.first { $0.id == d.tabId }?.state.hue
          ?? viewState.follow?.item(d.tabId).map { $0.present ? $0.state.hue : .dim } ?? .dim
        store.ghost = WidgetGhost(x: p.x - panel.frame.minX, hue: hue)
      }
      return true
    case .leftMouseUp:
      guard var d = drag, let g = geometry else { return false }
      let outcome = d.release(at: p, notch: g.notch, followSide: viewState.sides.followZone)
      drag = nil
      store.ghost = nil
      interaction.draggingTab = nil
      panel?.gestureActive = false
      switch outcome {
      case let .click(id):
        if d.source == .dots { dotTapped(id) } else { followRowClick(id, clickCount: e.clickCount) }
      case let .focus(id):
        guard let fid = WidgetDotTarget.followId(dotId: id, groups: groups) else { refresh(); break }
        let grp = groups?.group(id)
        setFollow(fid, on: true, kind: fid.hasPrefix("agent:") ? .agent : .group, name: grp?.name ?? "",
                  state: grp?.state ?? .idle)
      case let .unfocus(id):
        let it = viewState.follow?.item(id)
        setFollow(id, on: false, kind: it?.kind ?? .agent, name: it?.name ?? "", state: it?.state ?? .idle)
      case .cancel:
        refresh()
      }
      return true
    default:
      return false
    }
  }

  private func showFollowMenu(id: String, kind: WidgetFollowKind, name: String, state: WidgetTabState,
                              event: NSEvent, customize: Bool, sign: WidgetWorkflowSign? = nil, hide: (() -> Void)? = nil) {
    let menu = followMenu(id: id, kind: kind, name: name, state: state, customize: customize, sign: sign, hide: hide)
    if let presentMenu { presentMenu(menu, event); return }
    guard let v = panel?.contentView else { return }
    NSMenu.popUpContextMenu(menu, with: event, for: v)
  }

  /// „Hide” kropki w pasie: kropka-agent ukrywa agenta, kropka grupy (tab, projekt) — grupę.
  func hideDot(_ dotId: String) -> (() -> Void)? {
    guard let grp = model.groups?.group(dotId), grp.followable else { return nil }
    if grp.kind == .agent {
      let ids = grp.agents
      guard !ids.isEmpty else { return nil }
      return { [weak self] in for a in ids { self?.hideAgent(a) } }
    }
    return { [weak self] in self?.hideGroup(grp.id) }
  }

  /// Menu wiersza śledzonych: przy znaku workflowu pierwsza pozycja „Dismiss” (to samo co dwuklik), dalej bez zmian.
  /// Kropka w pasie: pierwsza pozycja „Hide” (`hide`); wiersz przypiętych jej nie ma (tam „Unpin”).
  func followMenu(id: String, kind: WidgetFollowKind, name: String, state: WidgetTabState, customize: Bool,
                  sign: WidgetWorkflowSign?, hide: (() -> Void)? = nil) -> NSMenu {
    let title = WidgetFollowLines.menuTitle(id: id, follow: viewState.follow)
    let on = title == WidgetFollowCopy.follow
    let menu = NSMenu()
    if let hide {
      add(menu, WidgetHideCopy.hide, hide)
      menu.addItem(.separator())
    }
    if let sign { addDismiss(menu, sign) }
    let t = WidgetMenuTarget { [weak self] in self?.setFollow(id, on: on, kind: kind, name: name, state: state) }
    let item = NSMenuItem(title: title, action: #selector(WidgetMenuTarget.fire), keyEquivalent: "")
    item.target = t
    item.representedObject = t
    menu.addItem(item)
    if customize {
      // MINIMAL-A §7: kropka grupy i wiersz śledzonych — Follow / Unfollow · — · Keep open · Customize….
      menu.addItem(.separator())
      appendKeepOpen(menu)
    }
    return menu
  }

  /// Znak końca workflowu pod punktem ekranu (duży znak albo mała kropka końca po stronie śledzonych).
  func workflowEndAt(_ p: CGPoint) -> String? {
    guard let z = followZones() else { return nil }
    guard p.y >= z.follow.minY, p.y <= z.follow.maxY else { return nil }
    let frames = WidgetBandLayout.frames(z.followItems, in: z.follow, leading: !viewState.sides.followOnLeft)
    for (i, item) in z.followItems.enumerated() where i < frames.count {
      guard p.x >= frames[i].minX - 4, p.x <= frames[i].maxX + 4 else { continue }
      if case let .endMark(id, _, _, _) = item { return id }
      if case let .loser(_, .workflowEnd(id)) = item { return id }
    }
    return nil
  }

  /// Follow / Unfollow: od razu w widoku, potwierdza demon w ≤ 4 s, inaczej cofnięcie z notką. `target` = id
  /// w prośbie do usługi, gdy inny niż id w widoku (polecenie przypina sesję kluczem `agent:<sesja>`); `done` = wynik
  /// usługi (false także przy pełnym limicie).
  func setFollow(_ id: String, on: Bool, kind: WidgetFollowKind, name: String = "", state: WidgetTabState = .idle,
                 target: String? = nil, done: ((Bool) -> Void)? = nil) {
    guard let c = commands else { done?(false); return }
    let visible = followOverrides.apply(to: model.follow, daemonNow: model.daemonNow)
    if on, let f = visible, !f.contains(id), f.items.filter(\.present).count >= f.max {
      showNoteText(WidgetFollowCopy.limitText, agentId: kind == .agent ? id : nil)
      done?(false)
      return
    }
    followOverrides.set(id, WidgetFollowOverride(on: on, atMs: WidgetController.nowMs(), kind: kind, name: name,
                                                 state: state))
    armFollowTimer()
    refresh()
    c.follow(id: target ?? id, on: on) { [weak self] o in
      done?(o == .ok)
      guard let self else { return }
      log("widget.follow \(on ? "on" : "off") \(WidgetController.outcomeClassFollow(o))")
      guard o != .ok else { return }
      self.followOverrides.remove(id)
      self.refresh()
      self.showNoteText(o == .unsupported ? WidgetFollowCopy.failedText : WidgetCommands.text(o),
                        agentId: kind == .agent ? id : nil)
    }
  }

  /// „Unfollow All” (menu paska, Settings › Customize).
  func unfollowAll(done: ((Bool) -> Void)? = nil) {
    guard let c = commands else { done?(false); return }
    c.followClear { [weak self] o in
      log("widget.follow clear \(WidgetController.outcomeClassFollow(o))")
      self?.poller?.pollNow()
      done?(o == .ok)
    }
  }

  static func outcomeClassFollow(_ o: WidgetCommandOutcome) -> String {
    switch o {
    case .ok: return "ok"
    case .refused: return "refused"
    case .unsupported: return "unsupported"
    case .unreachable: return "unreachable"
    }
  }

  private func armFollowTimer() {
    followTimer?.cancel()
    followTimer = nil
    guard let at = followOverrides.nextDeadline else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.followTimer = nil
      let gone = self.followOverrides.expired(nowMs: WidgetController.nowMs())
      for id in gone { self.followOverrides.remove(id) }
      if !gone.isEmpty {
        log("widget.follow expired")
        self.showNoteText(WidgetFollowCopy.failedText)
      }
      self.armFollowTimer()
      self.refresh()
    }
    followTimer = item
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(0, at - WidgetController.nowMs())), execute: item)
  }

  /// Klik w kropkę (§3.4): tab → `/api/focus-tab`, projekt / agent → `/api/focus-group`, „reszta” → najpilniejszy.
  func dotTapped(_ id: String) {
    guard viewState.follow != nil else { focusTabPublic(id); return }
    switch WidgetDotTarget.resolve(dotId: id, groups: model.groups) {
    case let .tab(t): focusTabPublic(t)
    case let .group(g): focusGroup(g)
    case let .agent(a): enterTerminalPublic(a)
    case .none: break
    }
  }

  /// Skok do grupy (`POST /api/focus-group`); stary demon bez trasy → najpilniejszy agent grupy przez `/api/focus`.
  func focusGroup(_ id: String) {
    guard let c = commands else {
      showNoteText(AgentFocus.unreachableText)
      return
    }
    c.focusGroup(id: id) { [weak self] o in
      guard let self else { return }
      log("widget.focus-group \(WidgetController.outcomeClassFollow(o))")
      switch o {
      case .ok:
        self.collapseAfterJumpPublic()
      case .unsupported:
        let urgent = self.model.groups?.group(id)?.urgentId ?? self.viewState.follow?.item(id)?.urgentId
        if let u = urgent { self.enterTerminalPublic(u) } else { self.showNoteText(WidgetCommands.text(o)) }
      default:
        self.showNoteText(WidgetCommands.text(o))
      }
    }
  }

  /// Klik w chip: aktywny albo „All” = bez filtra.
  func chipTapped(_ id: String?) {
    guard let id, !id.isEmpty, id != filterProject else { setFilter(nil); return }
    setFilter(id)
  }

  /// „+N”: menu z resztą projektów.
  func showMoreChips() {
    guard let row = viewState.body?.lines?.moreView?.chips, !row.more.isEmpty else { return }
    let menu = NSMenu()
    for chip in row.more {
      let t = WidgetMenuTarget { [weak self] in self?.chipTapped(chip.id) }
      let i = NSMenuItem(title: chip.name, action: #selector(WidgetMenuTarget.fire), keyEquivalent: "")
      i.target = t
      i.representedObject = t
      i.state = chip.id == row.active ? .on : .off
      menu.addItem(i)
    }
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }

  /// „Customize…”: Settings › Customize (integrator może podmienić).
  func openCustomize() {
    if let f = onCustomize { f(); return }
    SettingsWindow.show(section: .customize)
  }

  /// Ustawienia aplikacji, z których czyta widget (Settings › Customize zapisuje `sides` w tym samym pliku).
  var widgetSettings: WidgetSettingsStore? { settingsStore }
}

/// Pytanie aplikacji przy wcięciu i szara linia śladu (wykonawca `app.do` woła z dowolnego wątku; tu wątek główny).
extension WidgetController: AppAskPresenting {
  func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in
        guard let self else { return done(.noNotch) }
        self.ask(ask, done: done)
      }
      return
    }
    appAsks.ask(ask) { [weak self] a in
      log("widget.appask \(a.rawValue)")
      done(a)
    }
  }

  func showTrail(_ line: AppAskTrailLine) {
    guard Thread.isMainThread else {
      DispatchQueue.main.async { [weak self] in self?.showTrail(line) }
      return
    }
    appAsks.showTrail(line)
  }
}

/// Lista przy wcięciu jako wykonawca kluczy `session.*` i `list.*` polecenia `modularos` (wykonawca woła na wątku
/// głównym). Każda metoda działa na sesji z ramki usługi i tymi samymi drogami co gesty: przypięcie = Follow
/// `agent:<sesja>`, „Show” = zbiór ukrytych + wyciszenia w usłudze, „clear finished” = `/api/tidy`.
extension WidgetController: AppOpsListState {
  /// Wiersz sesji, na którym działa przypięcie (pierwszy z „moich” usługi).
  private func sessionRow(_ sid: String) -> String? {
    WidgetSessionPlaces.rows(of: sid, in: model).first { id in
      (model.mine?.visible ?? []).contains(id) || (model.mine?.others ?? []).contains(id)
    }
  }

  func listSnapshot(session sid: String) -> AppOpsListSnapshot {
    let r3 = r3Context()
    let rows = WidgetSessionPlaces.rows(of: sid, in: model)
    let pinned: Bool
    if let f = r3.follow {
      // Klucz sesji z usługi albo nadpisanie widoku na wierszu sesji (klik działa od razu, potwierdza usługa).
      pinned = f.contains("agent:\(sid)") || rows.contains { f.item($0)?.kind == .agent }
    } else {
      pinned = rows.contains { (interaction.pinOverrides[$0] ?? model.mine?.pin($0))?.pinned == true }
    }
    return AppOpsListSnapshot(pinned: pinned, hidden: hiddenAgents.isHidden(session: sid),
                              place: WidgetSessionPlaces.place(of: sid, model: model, interaction: interaction,
                                                               follow: r3.follow, r3: r3, closed: closedSessions))
  }

  func pinFull(session sid: String) -> Bool {
    guard let f = r3Context().follow else { return model.pinnedIds.count >= WidgetFollowState.defaultMax }
    return f.items.filter(\.present).count >= f.max
  }

  func pinSession(_ sid: String, on: Bool, done: @escaping (Bool) -> Void) {
    guard model.isMine, let id = sessionRow(sid) else { return done(false) }
    if r3Context().follow != nil {
      let row = model.rows[id]
      return setFollow(id, on: on, kind: .agent, name: row?.name ?? "", state: row.map(WidgetChips.state) ?? .idle,
                       target: "agent:\(sid)", done: done)
    }
    // Usługa sprzed Follow: przypięcie tą samą drogą co pinezka.
    let now = (interaction.pinOverrides[id] ?? rawModel.mine?.pin(id))?.pinned == true
    guard now != on else { return done(true) }
    togglePin(id)
    done((interaction.pinOverrides[id] ?? rawModel.mine?.pin(id))?.pinned == on)
  }

  func showSession(_ sid: String, done: @escaping (Bool) -> Void) {
    if hiddenAgents.show(session: sid) {
      log("widget.hide show session")
      reapplyHidden(closing: [])
    }
    done(true)
  }

  /// `list.clear-finished` od agenta: każdy wiersz z `AgentTidy.targets` osobno (`POST /api/dismiss`), bez wierszy
  /// z nieobejrzanym wynikiem. Gest człowieka („Clear finished”) idzie dalej przez `POST /api/tidy`.
  func clearFinished(done: @escaping (Bool) -> Void) {
    guard let mine = model.mine, mine.tidy, let c = commands else { return done(false) }
    let followed = Set((r3Context().follow?.items ?? []).flatMap(\.agents))
    let ids = AgentTidy.targets(mine: mine, rows: model.rows, followed: followed)
    guard !ids.isEmpty else {
      log("widget.tidy agent ok n=0")
      return done(true)
    }
    var left = ids.count
    var hidden: [String] = []
    for id in ids {
      c.dismiss(agentId: id) { [weak self] o in
        let step = {
          if o == .ok { hidden.append(id) }
          left -= 1
          guard left == 0 else { return }
          log("widget.tidy agent n=\(hidden.count)/\(ids.count)")
          guard let self, !hidden.isEmpty else { return done(false) }
          self.noteClosed(hidden)
          self.interaction.dismissed.formUnion(hidden)
          self.interaction.freeze = WidgetLineFreeze()
          self.refresh()
          done(hidden.count == ids.count)
        }
        if Thread.isMainThread { step() } else { DispatchQueue.main.async(execute: step) }
      }
    }
  }

  func showAllHidden(done: @escaping (Bool) -> Void) {
    if hiddenAgents.showAll() {
      log("widget.hide show all")
      reapplyHidden(closing: [])
    }
    done(true)
  }

  /// Wiersze zamknięte gestem listy → ich sesje (do `session.place`).
  fileprivate func noteClosed(_ ids: [String]) {
    closedSessions.formUnion(ids.compactMap { model.rows[$0]?.sessionId })
  }
}
