// Onboarding 2, pakiet A (plan.md §2): kontroler okna „Get started”. Zbiera fakty (usługa, hooki, Claude,
// `/api/onboarding`, doradcy z galerii, zgody Glauki bez monitu, sejf, telefon, Obsidian i Tailscale na tym Macu), składa
// `HubModel` i listę `HubChecklist` przez czyste funkcje MOCore i wykonuje akcje. Zasady: żadna zgoda systemowa bez
// kliknięcia na arkuszu; `learn-preview` i `learn-seen` tylko przy ekranie kroku przed człowiekiem (sama lista okna
// klasycznego niczego nie otwiera); status co 2 s wyłącznie przy otwartym oknie; Tailscale sprawdzany
// (`status --json`) tylko wtedy, gdy okno listy o to prosi (`probesOn`); wyłączony dodatek Secrets nie dotyka sejfu.
// „Install” uruchamia `AppInstaller`, pozycja jest zrobiona dopiero po wykryciu programu; strona pobierania zostaje
// zapasem po błędzie instalatora. Log tylko klasami, nigdy treścią ani ścieżką.
// Pokaz „How modularOS works” (`HowItWorksTour`, `HowItWorksPlayer`) stoi przed listą przy pierwszym otwarciu listy na
// nowej instalacji (`HowItWorksSeen.autoShow`), z odnośnika na liście, z odnośnika po kroku Connect, z menu paska
// i z „Show first-launch again”. Pokaz niczego nie uruchamia: jedyny zapis to znacznik obejrzenia, jedyny zegar to
// zegar odtwarzacza (stoi poza pokazem i po zamknięciu okna).
// Lista okna klasycznego to trzy kroki do pierwszego agenta (`FirstLaunchList`): „Start modularOS” (jedyny przycisk,
// który uruchamia pomocnika — ta sama droga zgody gestem co „Start” w oknie Set Up), „Connect your agents” i „Start
// your first agent” (pole „+” przy wcięciu z przykładowym zdaniem; agent rusza dopiero po „Start” w polu). Reszta
// dawnej listy jest w zwiniętej sekcji „More” i działa jak dotąd. Pod listą stoi linia informacji o raportach (budowa
// zbiera, informacji jeszcze nie pokazano): zapis „informacja pokazana” powstaje, gdy linia stanęła na widocznym oknie.
// Krok 3 z Claude Code: „Set up with Claude” od razu odsuwa okno i otwiera przy wcięciu pole „+” przewodnika
// (`PlusAgentDriver.openGuide`). Kliknięcie niczego nie czyta, nie zakłada ani nie uruchamia: folder, skill i wpis na
// liście projektów powstają dopiero po „Start” w tym polu (`GuideLaunch`). Ścieżki notatek idą do pola tylko wtedy,
// gdy zgoda w Learn („Allow and read”, jedyne miejsce tej zgody) już padła i odczyt się udał. Ta sama zgoda kliknięta
// w trakcie rozmowy przewodnika dociera do niej: folder przewodnika dostaje skill notatek przy pierwszym odczycie stanu
// po zgodzie (`deliverNotesToGuide`), bez ponownego „Start”. Krok 3 jest zrobiony
// dopiero, gdy Claude odpowiedział (`OnboardingSessions.answered`); po „Start” bez odpowiedzi przez
// `GuideStartWatch.waitSeconds` wiersz mówi, gdzie patrzeć, i daje „Show Terminal”. Zegar liczy od chwili „Start”
// zapisanej przez sterownik pola, więc działa także wtedy, gdy okno było zamknięte; okno samo się nie wysuwa.
// Kroki otwarte na prośbę agenta (`modularos show past-prompts`, `connect`) pokazują zdanie o wołającym, a zamknięcie
// okna zdejmuje oba znaczniki.
// Zegar pokazu stoi, gdy okno jest zasłonięte albo zminimalizowane i gdy okno pokazuje ekran kroku.
import AppKit
import Combine
import MOCore
import SwiftUI

/// Instalator jednej aplikacji widziany z listy: prawdziwy `AppInstaller` albo atrapa w testach.
@MainActor protocol HubAppInstalling: AnyObject {
  var state: AppInstallState { get }
  func install()
  func discardWorkDir()
  /// Zmiany stanu (wywołanie może przyjść przed zapisem nowej wartości; odbiorca czyta `state` później).
  func observeState(_ f: @escaping () -> Void) -> AnyCancellable
  /// „Cancel” bez blokowania wątku głównego (odmontowanie obrazu i sprzątanie potrafią trwać); `done` na wątku głównym.
  func cancelInBackground(done: @escaping () -> Void)
}

extension AppInstaller: HubAppInstalling {
  func observeState(_ f: @escaping () -> Void) -> AnyCancellable { $state.sink { _ in f() } }

  /// `AppInstaller.cancel()` żyje na wątku głównym i czeka na odmontowanie obrazu, więc lista przerywa samo zadanie
  /// (`AppInstallJob.cancel()` wolno wołać z dowolnego wątku); stan wraca do instalatora jego własną drogą.
  func cancelInBackground(done: @escaping () -> Void) {
    guard let job = Self.runningJob(self) else { cancel(); done(); return }
    DispatchQueue.global(qos: .userInitiated).async {
      job.cancel()
      DispatchQueue.main.async(execute: done)
    }
  }

  /// Bieżące zadanie instalatora (pole prywatne odczytane na wątku głównym); nil = brak zadania.
  static func runningJob(_ i: AppInstaller) -> AppInstallJob? {
    Mirror(reflecting: i).children.first { $0.label == "job" }?.value as? AppInstallJob
  }
}

final class HubController: ObservableObject {
  @Published private(set) var model: HubModel
  /// Lista „Get started” (okno klasyczne).
  @Published private(set) var checklist = HubChecklist(rows: [])
  /// Trzy kroki do pierwszego agenta i sekcja „More” (okno klasyczne).
  @Published private(set) var first = FirstLaunchList(checking: false, steps: [], requirement: nil, moreOpen: false,
                                                      more: [], tailscaleReady: false)
  /// Sekcja „More” rozwinięta (zwinięta przy każdym otwarciu okna).
  private var moreOpen = false
  /// „Show me” albo „Set up with Claude” nie otworzył pola „+” (wcięcie niegotowe, pole zajęte): zdanie w wierszu kroku 3.
  private var showMeProblem: String?
  /// Claude odpowiedział przy ostatnim odczycie sesji (krok 3 zrobiony).
  private var firstAnswered = false
  /// Wiersz sesji przewodnika do „Show Terminal” z ostatniego odczytu (nil = sam Terminal).
  private var terminalAgent: String?
  /// Ekran Connect stał przed człowiekiem (krzyżyk działa wtedy jak „Not now”).
  private(set) var connectShown = false
  /// Claude Code w znanych miejscach na dysku (odczyt przy każdym odpytaniu, nie przy każdym przeliczeniu).
  private var claudeFound: Bool?
  /// Okno klasyczne pokazuje listę (true) albo ekran wybranego kroku z powrotem do listy.
  @Published var listShown = true { didSet { syncPlayer(); noteNotices() } }
  /// Pokaz „How modularOS works” zamiast listy (nil = lista).
  @Published private(set) var tour: HowItWorksTour?
  /// Krok Connect otwarty na prośbę agenta (`modularos show connect`): zdanie o wołającym nad ekranem; nil = bez prośby.
  @Published private(set) var connectAsked: String?
  /// Okno stoi na ekranie (wysunięte, nie zasłonięte w całości, nie zminimalizowane). Podaje `HubWindow` z prawdziwego
  /// stanu okna: po wysunięciu i przy każdym powiadomieniu o zasłonięciu albo minimalizacji. Początkowo false: okno
  /// utworzone, ale jeszcze niepokazane, nie zapisuje informacji o raportach i nie uruchamia zegara pokazu.
  var windowVisible = false { didSet { if windowVisible != oldValue { syncPlayer(); noteNotices() } } }
  /// Odtwarzacz plansz pokazu (jedyny zegar pokazu).
  let player = HowItWorksPlayer()
  /// Okno listy prosi o sprawdzanie Tailscale przy każdym odczycie (tylko przy otwartym oknie, nigdy w testach).
  var probesOn = false
  private var tailscaleProbing = false
  /// Okno klasyczne: lista bez wskazanego kroku niczego nie otwiera (landing tylko dla dawnej kolumny).
  var classic = false
  /// Instalatory pozycji listy (Obsidian, Tailscale) i ich obserwacja; „Cancel” w toku.
  private var installers: [HubStepID: HubAppInstalling] = [:]
  private var installSubs: [HubStepID: AnyCancellable] = [:]
  private var cancelling: Set<HubStepID> = []
  private(set) var facts = HubFacts(daemonRunning: false, hooks: nil, claude: nil, onboarding: nil)
  private(set) var learn: LearnFlow
  /// Zdanie o błędzie zapisu przy usuwaniu w kroku Learn (nil = brak błędu).
  private(set) var learnProblem: String?
  /// Zdanie o odmowie albo błędzie zapisu przy „Add folder…” w kroku doradców (nil = brak).
  private(set) var advisorsProblem: String?
  private var advisors: [Advisor] = []
  private var advisorsUnavailable = false
  private var contextPath: String?
  private var contextChars = 0
  private var contextSkipped = 0
  private var contextAdded = 0
  private var contextOf = 0
  private var selected: HubStepID
  private var timer: Timer?
  private var started = false
  private var hasOnboardingRoute: Bool?
  private let storage: FlagStorage
  /// Wiersz informacji o raportach na ekranie „What's new”: zapis „informacja pokazana” w chwili, gdy wiersz stanął
  /// na ekranie; wiersz stoi do wyjścia z ekranu.
  private var telemetryNoticeScreen = TelemetryNoticeScreen()
  private var telemetryNoticeShown: TelemetryNoticeVariant?
  /// Wariant wiersza narysowany na ekranie „What's new” przy ostatniej przebudowie (nil = wiersza nie ma). Zapis pada
  /// dopiero, gdy ten ekran stoi na widocznym oknie (`noteWhatsNewRow`).
  private var whatsNewDrawn: TelemetryNoticeVariant?
  /// Linia informacji o raportach na pierwszym ekranie listy: zapis „informacja pokazana” w chwili, gdy linia stanęła
  /// na widocznym oknie; potem linia zostaje w tym oknie, dopóki raporty są włączone.
  private var reportsLineScreen = TelemetryNoticeScreen()
  private var reportsLineShown = false
  private var telemetryObserver: UUID?
  private var setupObserver: UUID?
  let connect: ConnectController
  var closeWindow: (() -> Void)?
  /// Pokazanie wyboru „Delete everything…” (uprząż pokazuje ten sam widok we własnym oknie poza ekranem).
  var presentDelete: (LearnDelete, @escaping (LearnDelete.Outcome) -> Void) -> Void = { m, done in
    LearnDeleteSheet.present(over: NSApp.keyWindow, model: m, done: done)
  }
  var port: () -> Int = { AppConfig.paths.port }
  /// „Open Agent Gallery” → okno galerii; „See your prompts” i „Open your vault” → okno warstw na zakładce.
  static var openWindow: (GalleryWindowRoute) -> Void = { r in
    switch r {
    case .gallery: GalleryWindow.show()
    case let .desk(t): GlaukaDeskWindow.show(tab: t)
    }
  }

  /// Źródła spoza okna: usługa (POST i GET), Sejf i zdalny dostęp. Uprząż podmienia je na atrapy przed zbudowaniem
  /// kontrolera (bez pęku kluczy i bez portu usługi).
  struct Sources {
    var poster: (Int) -> DaemonPoster = { LocalDaemonPoster(port: $0) }
    var get: (Int, String, @escaping (LocalHTTPResult) -> Void) -> Void = { port, path, done in
      LocalHTTP.shared.get(port: port, path: path, timeoutMs: 2000, completion: done)
    }
    var remoteOn: () -> Bool = { RemoteWiring.shared.snapshot.vault.enabled }
    /// Stan sejfu; wołany wyłącznie przy włączonym dodatku Secrets (wyłączony dodatek nie czyta pęku kluczy).
    var secretsOn: () -> Bool = { VaultWiring.shared.controller.settings.enabled }
    /// Dodatek włączony w Settings › Plugins.
    var pluginOn: (PluginID) -> Bool = { Plugins.standard.isOn($0) }
    /// Instalator pozycji listy; nil = pozycja bez instalatora (wtedy strona pobierania).
    var installer: (HubStepID) -> HubAppInstalling? = { s in
      MainActor.assumeIsolated { s == .obsidian ? AppInstaller.obsidian : s == .tailscale ? AppInstaller.tailscale : nil }
    }
    /// Werdykt hooków (`hooks status`); nil = jeszcze nie wiadomo.
    var hooks: () -> HooksState? = { HooksMonitor.shared.snapshot.verdict?.state }
    /// Wiersz informacji o raportach ma stanąć w „What's new” (budowa zbiera, informacji nie pokazano).
    var noticeNeeded: () -> Bool = { TelemetryWiring.shared.client?.noticeNeeded == true }
    /// Zapis „informacja pokazana”.
    var acknowledgeNotice: () -> Void = { TelemetryWiring.shared.client?.acknowledgeNotice() }
    /// Raporty włączone teraz (linia informacji zostaje na liście po pokazaniu).
    var reportsOn: () -> Bool = { TelemetryWiring.shared.client?.switchAllows == true }
    /// „Add folder…”: wybór folderu albo pliku (nil = anulowane).
    var chooseItem: () -> URL? = {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = true
      panel.allowsMultipleSelection = false
      return Modals.run(panel) == .OK ? panel.url : nil
    }
    /// Wtyczka Obsidiana podłączona: to samo źródło co krok „plugin on” w oknie Set Up.
    var obsidianOn: () -> Bool = { StatusMenu.shared.agents?.pluginConnected == true }
    /// Vault wybrany w Set Up (nil = nie wybrano albo jeszcze nie wiadomo) i jego odczyt przy zamkniętym oknie Set Up.
    var obsidianVault: () -> String? = { SetupController.shared.vault }
    var loadObsidianVault: () -> Void = { SetupController.shared.refreshVault() }
    /// Odczyt vaultu trwa, a wyniku jeszcze nie ma.
    var obsidianVaultChecking: () -> Bool = { SetupController.shared.vaultChecking }
    /// Zmiany stanu Set Up (koniec odczytu vaultu) i wypisanie się z nich.
    var observeSetup: (@escaping () -> Void) -> UUID = { SetupController.shared.observe($0) }
    var unobserveSetup: (UUID) -> Void = { SetupController.shared.removeObserver($0) }
    /// Aplikacja Obsidian na tym Macu (/Applications albo ~/Applications), jak wykrywa ją silnik Set Up.
    var obsidianFound: () -> Bool = {
      ["/Applications/Obsidian.app", NSHomeDirectory() + "/Applications/Obsidian.app"].contains {
        FileManager.default.fileExists(atPath: $0)
      }
    }
    /// Stan Tailscale (`status --json`, do 3 s); wołane poza wątkiem głównym.
    var tailscale: () -> TailscaleState = {
      TailscaleProbe(runner: ProcessTailscaleRunner(), pathEnv: RemoteWiring.shared.loginPath).state()
    }
    /// Settings › Plugins.
    var openPlugins: () -> Void = { _ = SettingsWindow.show(section: .plugins) }
    /// Strona pobierania w przeglądarce.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Tailscale otwarty na pierwszym planie: sam prosi o zgodę na VPN i o logowanie.
    var openTailscale: () -> Void = {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      p.arguments = ["-a", "Tailscale"]
      try? p.run()
    }
    /// Stan pomocnika dla kroku 1 (`healthRunning` z odczytu `/api/health`, gdy ta kopia nie ma nadzorcy).
    var service: (Bool) -> FirstLaunchService = { HubController.liveService(healthRunning: $0) }
    /// „Start modularOS” i „Try again”: ta sama droga zgody gestem co „Start” w oknie Set Up (podpina `AppDelegate`).
    var startService: () -> Void = { log("hub.start-service bez nadzorcy") }
    /// Wybór wobec budowy ze źródeł i naprawa: okno Set Up na żądanie, na stronie „Your Mac”.
    var openSetUp: () -> Void = { SetupWindow.show(page: .mac) }
    /// „Quit this copy” (wybrano budowę ze źródeł): koniec tej kopii po bieżącym zdarzeniu.
    var quitCopy: () -> Void = { DispatchQueue.main.async { NSApp.terminate(nil) } }
    /// Claude Code w znanych miejscach instalacji (tylko sprawdzenie plików; bez uruchamiania).
    var claudeInstalled: () -> Bool = { HubController.claudeOnDisk(home: NSHomeDirectory()) }
    /// Wcięcie gotowe na pole „+” (usługa odpowiada i umie uruchamiać agentów).
    var notchReady: () -> Bool = { WidgetController.shared.plusShown }
    /// Pole „+” z przykładowym zdaniem (bez uruchamiania).
    var openPlusExample: (String) -> Void = { WidgetController.shared.plus.openExample($0) }
    /// Pole „+” przewodnika (bez uruchamiania i bez zapisu).
    var openGuide: (GuideLaunchRequest) -> Void = { WidgetController.shared.plus.openGuide($0) }
    /// Pole „+” zajęte (karta, przygotowanie, uruchamianie albo tekst człowieka): pole przewodnika by się nie otworzyło.
    var plusBusy: () -> Bool = { WidgetController.shared.plus.guideBlocked }
    /// Katalog domowy (folder przewodnika powstaje w nim dopiero po „Start”).
    var home: () -> String = { NSHomeDirectory() }
    /// Licznik „Start” w polu przewodnika (sam odczyt licznika sterownika pola).
    var guideLaunches: () -> Int = { WidgetController.shared.plus.guideLaunches }
    /// Chwila ostatniego „Start” w polu przewodnika (sam odczyt sterownika pola).
    var guideLaunchedAt: () -> Date? = { WidgetController.shared.plus.lastGuideLaunchAt }
    /// Zegar kroku 3 (zdanie po `GuideStartWatch.waitSeconds` bez odpowiedzi).
    var now: () -> Date = { Date() }
    /// „Show Terminal”: ta sama droga co klik w linię wcięcia (`WidgetLineAction.terminal`).
    var focusAgent: (String) -> Void = { WidgetController.shared.enterTerminalPublic($0) }
    /// Okno otwarte na prośbę agenta (`modularos show`): znacznik i jego zdjęcie przy zamknięciu okna.
    var showRequest: (String) -> AgentShowRequest? = { AgentShowRequests.shared.request(for: $0) }
    var clearShowRequest: (String) -> Void = { AgentShowRequests.shared.clear($0) }
    /// Sam Terminal (`open -a Terminal`), bez sesji.
    var openTerminal: () -> Void = {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      p.arguments = ["-a", "Terminal"]
      try? p.run()
    }
    /// Przełącznik sterowania przez agenta (pozycja menu „Talk to the modularOS guide…”).
    var agentSwitchOn: () -> Bool = { AgentSwitch.standard.enabled }
    /// Port usługi dla odczytów bez okna (pole przewodnika z menu paska czyta świeży stan zgody).
    var port: () -> Int = { AppConfig.paths.port }
    /// Okno „Get started” z listą (pole przewodnika nie mogło się otworzyć: wiersz kroku 3 mówi dlaczego).
    var showList: () -> HubController? = { HubWindow.show(nil); return HubWindow.openController }
  }
  /// Identyfikator ekranu Connect na liście ekranów polecenia (`modularos show connect`).
  static let connectScreenId = "connect"
  /// Klucz: Claude odpowiedział w kroku 3 (krok zostaje odhaczony). Zapis dopiero po odpowiedzi, nie po samej sesji.
  static let firstAgentKey = "hub.firstAgentSeen"
  /// Czas od „Start” w polu przewodnika; żyje dłużej niż okno (pole otwiera się po jego zamknięciu).
  static var guideWatch = GuideStartWatch()
  static func firstAgentSeen(_ s: FlagStorage) -> Bool { s.object(forKey: firstAgentKey) as? Bool ?? false }

  /// Stan pomocnika z aplikacji: decyzja startu gotowej aplikacji (nil przed migawką) i stan nadzorcy.
  static func liveService(healthRunning: Bool) -> FirstLaunchService {
    let settled = ReadyAppWiring.mode != .readyApp || ReadyAppWiring.shared.probe != nil
    let sup = (NSApp?.delegate as? AppDelegate)?.supervisor
    return FirstLaunchService.make(start: settled ? ReadyAppWiring.shared.start : nil, supervisor: sup?.state,
                                   healthRunning: healthRunning,
                                   supervisorFailed: sup == nil && StatusMenu.shared.daemonRow == .failed)
  }

  /// Znane miejsca instalacji Claude Code (instalator, npm, Homebrew, volta, asdf, nvm). Tylko sprawdzenie plików, bez
  /// uruchamiania. Brak w tych miejscach nie znaczy braku (lista mówi to dopiero po odpowiedzi pomocnika).
  static func claudeOnDisk(home: String, exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                           list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] })
    -> Bool {
    var paths = [home + "/.local/bin/claude", home + "/.claude/local/claude", home + "/.npm-global/bin/claude",
                 home + "/.bun/bin/claude", home + "/.volta/bin/claude", home + "/.asdf/shims/claude",
                 "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
    // nvm: każda zainstalowana wersja Node ma własny katalog bin.
    let nvm = home + "/.nvm/versions/node"
    paths += list(nvm).sorted().map { nvm + "/" + $0 + "/bin/claude" }
    return paths.contains(where: exists)
  }

  static let obsidianDownload = URL(string: "https://obsidian.md/download")!
  static let tailscaleDownload = URL(string: "https://tailscale.com/download/mac")!
  static var sources = Sources()

  private var poster: DaemonPoster { Self.sources.poster(port()) }
  private var client: OnboardingClient { OnboardingClient(poster: poster) }
  private var gallery: GalleryClient { GalleryClient(poster: poster) }

  init(start: HubStepID, storage: FlagStorage = UserDefaults.standard) {
    self.storage = storage
    selected = start
    learn = LearnFlow(skipped: HubFlags.load(storage).skipped.contains(.learn))
    connect = ConnectController(hasNotch: OnboardingController.builtInNotch(), storage: storage)
    model = HubModel(rows: [], selected: start, screen: nil, connect: nil)
    connect.closeWindow = { [weak self] in self?.closeWindow?() }
    connect.goNext = { [weak self] in self?.goNext(from: .connect) }
    connect.meetGuide = { [weak self] in self?.connectMeetGuide() }
    connect.showList = { [weak self] in self?.perform(.showList) }
    refreshFacts()
    rebuild()
  }

  // MARK: cykl życia

  func start() {
    guard !started else { return }
    started = true
    log("hub.start step=\(selected.rawValue)")
    connect.start()
    checkCapabilities()
    poll()
    loadAdvisors()
    let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.poll() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
    telemetryObserver = TelemetryWiring.shared.observe { [weak self] in self?.refreshFacts(); self?.rebuild() }
    _ = installer(for: .obsidian)
    _ = installer(for: .tailscale)
    if stepVisible { enter(selected) }
  }

  func stop() {
    guard started else { return }
    started = false
    timer?.invalidate()
    timer = nil
    connect.stop()
    if let id = telemetryObserver { TelemetryWiring.shared.removeObserver(id) }
    telemetryObserver = nil
    if let id = setupObserver { Self.sources.unobserveSetup(id) }
    setupObserver = nil
    if selected == .whatsNew { WhatsNew.markSeen(storage) }
    player.stop()
    leaveTelemetryNotice()
    // Po błędzie sprzątamy od razu; paczki oddanej Instalatorowi nie ruszamy, dopóki on z niej korzysta.
    MainActor.assumeIsolated {
      for i in installers.values { if case .failed = i.state { i.discardWorkDir() } }
    }
    installSubs = [:]
    installers = [:]
  }

  /// Wariant wiersza informacji o raportach, gdy ma stanąć (budowa zbiera, informacji nie pokazano); nil = bez wiersza.
  private var telemetryNotice: TelemetryNoticeVariant? {
    Self.sources.noticeNeeded() ? TelemetryNotice.variant(storage) : nil
  }

  /// Wyjście z ekranu, na którym stał wiersz informacji (zapis „informacja pokazana” powstał, gdy wiersz stanął).
  private func leaveTelemetryNotice() {
    telemetryNoticeScreen.leave()
    telemetryNoticeShown = nil
    whatsNewDrawn = nil
  }

  /// Obie drogi informacji o raportach po zmianie tego, co stoi na ekranie (widoczność okna, lista albo krok, przebudowa).
  private func noteNotices() {
    noteReportsLine()
    noteWhatsNewRow()
  }

  /// Wiersz informacji na ekranie „What's new”: zapis „informacja pokazana” dopiero, gdy ekran z wierszem stoi na
  /// widocznym oknie (nie przy samej przebudowie modelu, nie przy oknie utworzonym, a jeszcze niepokazanym,
  /// zasłoniętym albo zminimalizowanym), raz na pokazanie.
  private func noteWhatsNewRow() {
    guard selected == .whatsNew, stepVisible, windowVisible, let n = whatsNewDrawn else { return }
    guard telemetryNoticeScreen.shown(n) else { return }
    telemetryNoticeShown = n
    Self.sources.acknowledgeNotice()
  }

  /// Linia informacji o raportach na pierwszym ekranie: stoi na widocznym oknie z listą (bez pokazu) = zapis
  /// „informacja pokazana” teraz, raz na pokazanie. Od tej chwili raporty wychodzą bez kliknięcia.
  private func noteReportsLine() {
    guard classic, listShown, tour == nil, windowVisible, first.reports != nil else { reportsLineScreen.leave(); return }
    guard reportsLineScreen.shown(.agentInstall) else { return }
    reportsLineShown = true
    if Self.sources.noticeNeeded() { Self.sources.acknowledgeNotice() }
  }

  func show(_ step: HubStepID?) {
    if classic, step == nil {
      showMeProblem = nil
      return showListOnly()
    }
    let s = step ?? HubSteps.landing(facts)
    select(s)
    listShown = step == nil
  }

  /// Zamknięcie okna. Krzyżyk działa jak „Not now” kroku Connect tylko wtedy, gdy człowiek ten krok widział; lista
  /// zamknięta przed „Start modularOS” (albo przed Connect) niczego nie zapisuje i wraca w tym samym miejscu.
  func windowClosing() {
    if connectShown { connect.perform(.closed) }
    Self.sources.clearShowRequest(LearnScreen.agentScreen)
    Self.sources.clearShowRequest(Self.connectScreenId)
    if let t = tour { applyTour(t.closed()) }
    player.stop()
  }

  // MARK: pokaz „How modularOS works”

  /// Nowe okno listy: pokaz stoi pierwszy, jeśli to pierwsze otwarcie na nowej instalacji.
  func openTourIfPending() {
    guard classic, HowItWorksSeen.autoShow(storage) else { return }
    showTour()
  }

  /// Pokaz od pierwszej planszy w tym oknie (lista wraca po „Skip” albo „Get started”). Tylko w oknie klasycznym:
  /// kolumna pokazu nie rysuje, więc zegar nie rusza.
  func showTour() {
    guard classic else { log("hub.tour column"); return }
    log("hub.tour show")
    tour = HowItWorksTour()
    listShown = true
    player.play(HowItWorksSlide.dots)
    syncPlayer()
  }

  /// Zegar pokazu chodzi tylko przy pokazie na widocznym oknie (nie przy ekranie kroku, zasłonięciu, minimalizacji).
  private func syncPlayer() {
    player.setVisible(windowVisible && listShown && tour != nil)
  }

  /// „Next”, na ostatniej planszy „Get started”.
  func tourNext() {
    guard var t = tour else { return }
    let fx = t.next()
    if fx.isEmpty { tour = t; player.play(t.slide) }
    applyTour(fx)
  }

  /// „Skip”: od razu lista.
  func tourSkip() {
    guard let t = tour else { return }
    log("hub.tour skip")
    applyTour(t.skip())
  }

  private func applyTour(_ fx: [HowItWorksTour.Effect]) {
    for e in fx {
      switch e {
      case .markSeen: HowItWorksSeen.mark(storage)
      case .showList:
        player.stop()
        tour = nil
        showListOnly()
      }
    }
  }

  /// Ekran kroku stoi przed człowiekiem (w oknie klasycznym nie, gdy widać samą listę).
  private var stepVisible: Bool { !classic || !listShown }

  /// Sama lista okna klasycznego: bez wyboru i bez wejścia w krok (żadnego `learn-preview`, `learn-seen` ani zapisu
  /// „Learn otwarty”). Wyjście z „What's new” zapisuje nowości jako obejrzane.
  private func showListOnly() {
    // Powrót z kroku Learn: sekcja „More” rozwinięta, żeby wiersz zgody był widać ze stanem (Read, Skipped).
    if selected == .learn, !listShown { moreOpen = true }
    if selected == .whatsNew {
      WhatsNew.markSeen(storage)
      leaveTelemetryNotice()
      selected = .connect
    }
    listShown = true
    refreshFacts()
    rebuild()
  }

  // MARK: wybór kroku

  func select(_ s: HubStepID) {
    if selected == .whatsNew, s != .whatsNew { WhatsNew.markSeen(storage); leaveTelemetryNotice() }
    if s == .connect { connectShown = true }
    selected = s
    enter(s)
    rebuild()
  }

  private func enter(_ s: HubStepID) {
    switch s {
    case .learn:
      HubFlags.markLearnOpened(storage)
      apply(learn: .opened)
      apply(learn: .resultShown)
    case .review:
      // Obejrzenie notatek: „seen” w usłudze dopiero, gdy ekran wyniku stoi przed człowiekiem.
      apply(learn: .resultShown)
    case .tryNow:
      HubFlags.markTrySeen(storage)
      refreshFacts()
    case .advisors:
      loadAdvisors()
    case .obsidian:
      if setupObserver == nil {
        setupObserver = Self.sources.observeSetup { [weak self] in
          guard let self, self.selected == .obsidian else { return }
          self.rebuild()
        }
      }
      Self.sources.loadObsidianVault()
    default: break
    }
  }

  /// „Continue”, „Skip”, „Not now” po kroku. Okno klasyczne: zawsze powrót do listy „Get started” — ekran otwarty
  /// z listy (także z „More”) nigdy nie prowadzi sam do ekranu innej pozycji; kolejną pozycję człowiek otwiera sam.
  /// Dawna kolumna (przełącznik okna klasycznego wyłączony) prowadzi dalej krok po kroku, a na końcu wraca do listy.
  private func goNext(from s: HubStepID) {
    if classic { showListOnly(); return }
    refreshFacts()
    if let n = HubSteps.next(after: s, facts) { select(n); listShown = false } else { listShown = true; rebuild() }
  }

  // MARK: akcje

  func perform(_ a: HubAction) {
    log("hub.action \(Self.actionClass(a))")
    switch a {
    case .next: goNext(from: selected)
    case .doneForNow, .close: closeWindow?()
    case .skip:
      HubFlags.skip(selected, storage)
      goNext(from: selected)
    case .notNow:
      if selected == .learn {
        // Okno otwarte na prośbę agenta: ekran zostaje z potwierdzeniem i „Done”; zdanie o prośbie znika (decyzja padła).
        let asked = Self.sources.showRequest(LearnScreen.agentScreen) != nil
        Self.sources.clearShowRequest(LearnScreen.agentScreen)
        apply(learn: asked ? .notNowAsked : .notNow)
      } else { HubFlags.skip(selected, storage); goNext(from: selected) }
    case let .goTo(s): select(s); listShown = false
    case .showList: if classic { showListOnly() } else { listShown = true; refreshFacts(); rebuild() }
    case .installObsidian: install(.obsidian)
    case .installTailscale: install(.tailscale)
    case let .cancelInstall(s): cancelInstall(s)
    case let .downloadPage(s): downloadPage(s)
    case .openPlugins: Self.sources.openPlugins()
    case let .skipItem(s):
      // Pozycja zostaje na liście jako pominięta; nigdy nie staje się zrobiona. „Skip” na ekranie pozycji w oknie
      // klasycznym wraca do listy (jak „Continue” i „Not now”).
      HubFlags.skip(s, storage)
      if classic, !listShown, selected == s { showListOnly() } else { refreshFacts(); rebuild() }
    case .openTailscale: Self.sources.openTailscale()
    case .showGlauka:
      GlaukaPetController.shared.show()
    case .changeShortcuts, .glaukaSettings: AppActions.shared.openSettings?()
    case .restartApp: Relaunch.now(reason: .screenRecording)
    case .learnStart: apply(learn: .startNow)
    case .allowRead:
      if selected == .learn { Self.sources.clearShowRequest(LearnScreen.agentScreen) }
      apply(learn: .allowRead)
    case .openProjects: apply(learn: .openProjects)
    case .projectsDone: apply(learn: .projectsDone)
    case let .toggleProject(p): apply(learn: .toggleProject(p))
    case .allProjectsOff: apply(learn: .allProjectsOff)
    case let .chooseScope(s): apply(learn: .chooseScope(s))
    case .build: apply(learn: .build)
    case .stop: apply(learn: .stop)
    case .continueReading: apply(learn: .continueReading)
    case .deleteRead: apply(learn: .deleteRead)
    case .deleteAll: confirmDelete()
    case .checkAgain: apply(learn: .checkAgain)
    case .tryAgain: apply(learn: .tryAgain)
    case .openVault, .seePrompts, .openGallery: if let r = GalleryWindowRoute.of(a) { Self.openWindow(r) }
    case .openTerminal: openTerminal()
    case .openNotesTerminal: apply(learn: .openNotes)
    case .copyNotesCommand: apply(learn: .copyNotes)
    case let .toggleAdvisor(id, on): toggleAdvisor(id, on)
    case .addFolder: addFolder()
    case .showDrum: GlaukaPetController.shared.show()
    case let .notForMe(s):
      HubFlags.notForMe(s, storage)
      refreshFacts(); rebuild()
    case .openRemote:
      storage.set(true, forKey: Flags.Key.remote.rawValue)      // tylko widoczność sekcji; dostępu nie włącza
      AppActions.shared.openSettings?()
    case .openSecrets: VaultWiring.shared.openWindow(tab: .settings)
    case .chooseObsidianVault, .addToObsidian, .startVaultFromMaterial:
      SetupWindow.show(page: .vault, title: SetupCopy.windowTitle(fromObsidian: true))
    case .restartService: AppActions.shared.retryDaemon?()
    case .undoHooks: select(.connect)
    case .uninstall: SetupWindow.show(page: .installed)
    case .details: StatusWindow.show()
    case .copyReport:
      // Etykieta obiecuje kopię: kopiujemy raport po pierwszym świeżym odczycie, okno stanu zostaje na wierzchu.
      StatusModel.shared.whenRefreshed { ReportExporter.copy() }
      StatusWindow.show()
    case .checkThisMac:
      HooksMonitor.shared.recheck()
      poll()
    case .checkUpdates:
      if GitUpdater.shared.enabled { GitUpdater.shared.checkNow(manual: true) } else { AppUpdater.shared.checkNow() }
    case .installClaude: select(.connect)
    case .gotIt:
      WhatsNew.markSeen(storage)
      leaveTelemetryNotice()
      refreshFacts()
      if classic { showListOnly() } else { select(HubSteps.landing(facts)); listShown = true }
    case .telemetrySettings:
      leaveTelemetryNotice()
      SettingsWindow.show(section: .about)
    }
  }

  /// Zdarzenia ekranu Connect. „How modularOS works · 1 min” otwiera pokaz w tym samym oknie (dawniej stary przewodnik
  /// w osobnym oknie); jak dawniej zapisuje „Connect zrobiony”, gdy agenci są podłączeni.
  func connectPerform(_ e: ConnectEvent) {
    if case .tour = e {
      if connect.flow.phase == .connected { FirstRun.markConnectDone(storage: storage) }
      selected = .connect
      showTour()
      return
    }
    connect.perform(e)
  }

  /// Akcje listy pierwszego okna. Pomocnika uruchamia wyłącznie `.startService`.
  func performFirst(_ a: FirstLaunchAction) {
    log("hub.first \(Self.firstClass(a))")
    switch a {
    case .startService:
      Self.sources.startService()
      refreshFacts(); rebuild()
    case .chooseSource, .repair: Self.sources.openSetUp()
    case .quitCopy: Self.sources.quitCopy()
    case .connect: perform(.goTo(.connect))
    case .showMe: showMe()
    case .meetGuide: meetGuide()
    case .showTerminal: showTerminal()
    case .toggleMore:
      moreOpen.toggle()
      rebuild()
    case .showTailscale:
      moreOpen = true
      rebuild()
    case let .hub(h): perform(h)
    case .howItWorks: showTour()
    }
  }

  /// Krok 3: okno odsuwa się (zamyka), żeby wcięcie było widoczne, a przy wcięciu otwiera się pole „+” z jednym
  /// przykładowym zdaniem. Wcięcie niegotowe: okno zostaje, wiersz mówi dlaczego.
  private func showMe() {
    guard Self.sources.notchReady() else {
      showMeProblem = HubCopy.notchNotReady
      rebuild()
      return
    }
    showMeProblem = nil
    closeWindow?()
    let open = Self.sources.openPlusExample
    DispatchQueue.main.async { open(HubCopy.firstAgentExample) }
  }

  // MARK: przewodnik

  /// „Set up with Claude”: okno odsuwa się, przy wcięciu otwiera się pole „+” przewodnika. Niczego nie czyta, nie
  /// zakłada i nie uruchamia. Ścieżki notatek tylko po zgodzie w Learn i udanym odczycie (zbiór z promptami).
  private func meetGuide() {
    openGuidePlus(notes: Self.guideNotes(learn.status) != nil)
  }

  /// Ścieżki notatek dla pola przewodnika: tylko po zgodzie w Learn i udanym odczycie (zbiór z promptami).
  static func guideNotes(_ s: LearnStatus?) -> NotesPaths? {
    guard let s, s.consented, (s.collection?.prompts ?? 0) > 0 else { return nil }
    return s.notes
  }

  /// Zgoda kliknięta w Learn („Allow and read”) w trakcie żywej rozmowy przewodnika: folder przewodnika, założony przy
  /// wcześniejszym „Start” bez skilla notatek, dostaje go teraz tą samą instalacją co przy „Start” (reguły z pomocnikiem
  /// notatek i z hookiem strażnika na port usługi). Wyłącznie po zgodzie i udanym odczycie (`guideNotes`): przed
  /// kliknięciem w oknie nic nie trafia do folderu. Bez folderu przewodnika, z cudzymi regułami, z już dostarczonym
  /// skillem albo bez portu usługi (reguły bez strażnika) nic się nie dzieje. `true` = skill notatek dostarczony.
  @discardableResult
  static func deliverNotesToGuide(_ s: LearnStatus?, fm: FileManager = .default) -> Bool {
    guard let notes = guideNotes(s) else { return false }
    let home = sources.home()
    guard AgentGuideSkill.awaitsNotes(folder: AgentGuideSkill.folder(home: home), home: home, fm: fm) else { return false }
    guard let port = GuideLaunch.hookPort(sources.poster(sources.port())) else {
      log("hub.guide notes no-port")
      return false
    }
    guard case let .success(i) = GuideLaunch.install(GuideLaunchRequest(home: home, notes: notes), hookPort: port, fm: fm),
          i.notesSkillDir != nil else { return false }
    log("hub.guide notes delivered")
    return true
  }

  /// Menu paska „Talk to the modularOS guide…”: pole przewodnika przy wcięciu z przygotowanym tekstem. Niczego nie
  /// zakłada i nie uruchamia (agent rusza dopiero po „Start” w polu). Przełącznik i Claude Code sprawdzane drugi raz przy
  /// kliknięciu; bez Claude Code okno „Get started” z listą. Stan zgody czytany świeżo z usługi przy kliknięciu; odczyt
  /// nieudany albo nieznany stan: pole bez notatek. Wcięcie niegotowe albo pole zajęte: okno z listą, wiersz kroku 3 mówi,
  /// co zrobić.
  static func askClaudeFromMenu() {
    guard sources.agentSwitchOn() else { return log("hub.ask switch-off") }
    guard sources.claudeInstalled() else {
      log("hub.ask no-claude")
      _ = sources.showList()
      return
    }
    // Okno po odpowiedzi usługi: zamiar z chwili kliknięcia w menu.
    let intent = WindowRegistry.shared.intent()
    OnboardingClient(poster: sources.poster(sources.port())).status { r in
      DispatchQueue.main.async {
        var learn: LearnStatus?
        if case let .success(s) = r {
          learn = s.learn
          HubMenuState.shared.update(s.learn)
          deliverNotesToGuide(s.learn)
        }
        WindowRegistry.shared.raising(intent) { openAskClaude(notes: guideNotes(learn)) }
      }
    }
  }

  /// Przewodnik dostępny: przełącznik sterowania przez agenta włączony i Claude Code na dysku.
  static func guideAvailable() -> Bool { sources.agentSwitchOn() && sources.claudeInstalled() }

  /// Pole przewodnika z gotowym tematem (np. „Set up with Claude” na karcie propozycji dźwięku i banerów), bez notatek.
  /// Niczego nie zakłada i nie uruchamia: agent rusza dopiero po „Start” w polu. Przewodnik niedostępny (przełącznik
  /// sterowania wyłączony albo brak Claude Code), wcięcie niegotowe albo pole zajęte: nic się nie otwiera (także okno
  /// „Get started”, bo temat by przepadł) i wynik `false`.
  @discardableResult
  static func askClaudeAbout(_ prompt: String) -> Bool {
    guard guideAvailable() else {
      log("hub.topic unavailable")
      return false
    }
    return openAskClaude(notes: nil, prompt: prompt, fallbackToList: false)
  }

  /// Druga połowa „Ask Claude…” po odczycie stanu zgody. `true` = pole przewodnika otwarte.
  @discardableResult
  private static func openAskClaude(notes: NotesPaths?, prompt: String = StatusMenuLayout.askClaudePrompt,
                                    fallbackToList: Bool = true) -> Bool {
    guard sources.agentSwitchOn() else {
      log("hub.ask switch-off")
      return false
    }
    guard sources.notchReady(), !sources.plusBusy() else {
      log("hub.ask list")
      if fallbackToList { sources.showList()?.performFirst(.meetGuide) }
      return false
    }
    let req = GuideLaunchRequest(home: sources.home(), notes: notes, prompt: prompt)
    log("hub.ask open notes=\(req.notes == nil ? 0 : 1)")
    sources.openGuide(req)
    return true
  }

  /// Connect po podłączeniu: „Next: set up with Claude” (z Claude Code), inaczej lista z krokiem 3.
  private func connectMeetGuide() {
    guard classic else { return goNext(from: .connect) }
    if FirstLaunchList.guideAvailable(firstFacts) { performFirst(.meetGuide) } else { showListOnly() }
  }

  /// Okno odsuwa się, przy wcięciu otwiera się pole „+” przewodnika. Gdy pole „+” nie może się otworzyć (wcięcie
  /// niegotowe albo pole zajęte), okno zostaje na liście i wiersz kroku 3 mówi, co zrobić.
  private func openGuidePlus(notes: Bool) {
    guard Self.sources.notchReady() else { return stepThreeProblem(HubCopy.notchNotReady) }
    guard !Self.sources.plusBusy() else {
      log("hub.guide plus-busy")
      return stepThreeProblem(AgentGuideCopy.plusBusy)
    }
    if showMeProblem != nil {
      showMeProblem = nil
      rebuild()
    }
    let req = GuideLaunchRequest(home: Self.sources.home(), notes: notes ? learn.status?.notes : nil)
    log("hub.guide open notes=\(req.notes == nil ? 0 : 1)")
    closeWindow?()
    let open = Self.sources.openGuide
    DispatchQueue.main.async { open(req) }
  }

  /// Zdanie w wierszu kroku 3; z ekranu kroku (np. Connect) okno wraca do listy, żeby zdanie było widać.
  private func stepThreeProblem(_ text: String) {
    showMeProblem = text
    if classic, !listShown { showListOnly() } else { rebuild() }
  }

  /// „Show Terminal”: okno Terminala z sesją przewodnika; bez niej sam Terminal.
  private func showTerminal() {
    if let id = terminalAgent { Self.sources.focusAgent(id) } else { openTerminal() }
  }

  static func firstClass(_ a: FirstLaunchAction) -> String {
    if case let .hub(h) = a { return "hub." + actionClass(h) }
    return String(describing: a)
  }

  /// „Install”: instalacja w aplikacji (pasek, potem sprawdzenie podpisu i kopiowanie); lista zauważa program przy
  /// odczycie i dopiero wtedy pozycja jest zrobiona. „Skip” z wcześniej znika.
  private func install(_ s: HubStepID) {
    HubFlags.unskip(s, storage)
    if let i = installer(for: s) {
      MainActor.assumeIsolated { i.install() }
    } else {
      downloadPage(s)
    }
    refreshFacts(); rebuild()
  }

  /// Zapas po błędzie instalatora: strona pobierania producenta.
  private func downloadPage(_ s: HubStepID) {
    Self.sources.openURL(s == .obsidian ? Self.obsidianDownload : Self.tailscaleDownload)
    if let i = installers[s] { MainActor.assumeIsolated { i.discardWorkDir() } }
    refreshFacts(); rebuild()
  }

  /// „Cancel”: przerwanie poza wątkiem głównym; do końca sprzątania wiersz mówi „Cancelling…”.
  private func cancelInstall(_ s: HubStepID) {
    guard let i = installers[s], !cancelling.contains(s) else { return }
    cancelling.insert(s)
    rebuild()
    MainActor.assumeIsolated {
      i.cancelInBackground { [weak self] in
        self?.cancelling.remove(s)
        self?.refreshFacts(); self?.rebuild()
      }
    }
  }

  /// Instalator pozycji z obserwacją stanu (jeden na pozycję).
  private func installer(for s: HubStepID) -> HubAppInstalling? {
    if let i = installers[s] { return i }
    guard let i = Self.sources.installer(s) else { return nil }
    installers[s] = i
    installSubs[s] = MainActor.assumeIsolated {
      i.observeState { DispatchQueue.main.async { [weak self] in self?.refreshFacts(); self?.rebuild() } }
    }
    return i
  }

  /// Wiersze w trakcie instalacji albo po niej (przed wykryciem programu).
  private var installing: [HubStepID: HubInstallProgress] {
    MainActor.assumeIsolated {
      var out: [HubStepID: HubInstallProgress] = [:]
      for (s, i) in installers {
        if cancelling.contains(s) { out[s] = HubInstallProgress(.cancelling) } else if let p = HubInstallProgress.of(i.state) { out[s] = p }
      }
      return out
    }
  }

  /// Program wykryty po instalacji: katalog roboczy instalatora do usunięcia, stan instalatora wraca do spoczynku.
  private func settleInstalls() {
    let found: [HubStepID: Bool] = [
      .obsidian: facts.obsidianFound == true,
      .tailscale: [.installed, .needsLogin, .connected].contains(facts.tailscale),
    ]
    MainActor.assumeIsolated {
      for (s, i) in installers where found[s] == true && !i.state.isActive { i.discardWorkDir() }
    }
  }

  private func apply(learn e: LearnEvent) {
    let fx = learn.handle(e)
    rebuild()
    for f in fx { run(f) }
  }

  private func run(_ f: LearnEffect) {
    switch f {
    case .preview:
      client.preview { [weak self] r in DispatchQueue.main.async { self?.learnResult(r.map { LearnEvent.preview($0) }) } }
    case let .read(excluded):
      client.read(excluded: excluded) { [weak self] r in DispatchQueue.main.async { self?.learnResult(r.map { .status($0) }) } }
    case .stop:
      client.stop { [weak self] r in DispatchQueue.main.async { self?.learnResult(r.map { .status($0) }) } }
    case .seen:
      client.seen { [weak self] r in DispatchQueue.main.async { self?.learnResult(r.map { .status($0) }) } }
    case .delete:
      client.delete { [weak self] r in DispatchQueue.main.async { self?.deleteResult(r) } }
    case let .deleteScoped(notes, work):
      client.delete(notes: notes, work: work) { [weak self] r in DispatchQueue.main.async { self?.deleteResult(r) } }
    case .skip: HubFlags.skip(.learn, storage); refreshFacts(); rebuild()
    case .unskip: HubFlags.unskip(.learn, storage); refreshFacts(); rebuild()
    case .next: goNext(from: .learn)
    case .refresh: poll()
    case let .notes(a, paths):
      let o = NotesTerminal.run(a, paths)
      _ = learn.handle(.notesDone(o))
      rebuild()
    }
  }

  /// Wynik usunięcia: błąd zapisu zostaje widoczny zdaniem w kroku Learn (stan pokazany = stan w usłudze), udane
  /// usunięcie zdejmuje dawne zdanie.
  private func deleteResult(_ r: Result<LearnStatus, HubServiceFailure>) {
    switch r {
    case .success: learnProblem = nil
    case .failure: learnProblem = HubWindowText.deleteFailed
    }
    learnResult(r.map { .status($0) })
  }

  private func learnResult(_ r: Result<LearnEvent, HubServiceFailure>) {
    switch r {
    case let .success(e):
      _ = learn.handle(e)
      if case let .preview(p) = e { facts.learnEmpty = p.empty }
    case let .failure(f): _ = learn.handle(.failure(f)); log("hub.learn failure")
    }
    if case let .status(s)? = try? r.get() {
      HubMenuState.shared.update(s)
      Self.deliverNotesToGuide(s)
    }
    rebuild()
  }

  /// „Delete everything…”: osobno notatki (domyślnie usuwane) i historia pracy (domyślnie zostaje). Usuwa tylko `⌘⌫`
  /// albo klik w czerwone słowa.
  private func confirmDelete() {
    let v = learn.status?.vault
    let model = LearnDelete(notesCount: (v?.topics ?? 0) + (v?.preferences ?? 0) + (v?.decisions ?? 0), workCount: v?.work ?? 0)
    presentDelete(model) { [weak self] out in
      guard case let .delete(notes, work) = out else { return }
      log("hub.learn delete notes=\(notes ? 1 : 0) work=\(work ? 1 : 0)")
      self?.apply(learn: .deleteChosen(notes: notes, work: work))
    }
  }

  private func openTerminal() { Self.sources.openTerminal() }

  // MARK: doradcy

  private func loadAdvisors() {
    gallery.list { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        switch r {
        case let .success(l): self.advisors = l.advisors; self.advisorsUnavailable = false
        case .failure(.oldService): self.advisorsUnavailable = true
        case .failure: break
        }
        self.rebuild()
      }
    }
  }

  private func toggleAdvisor(_ id: String, _ on: Bool) {
    gallery.enable(id: id, on: on) { [weak self] r in
      DispatchQueue.main.async {
        if case let .success(l) = r { self?.advisors = l.advisors }
        self?.poll()
        self?.rebuild()
      }
    }
  }

  /// „Add folder…”: jedna ścieżka dla włączonych doradców (limit galerii 12 ścieżek, 24 000 znaków). Usługa dopisuje
  /// i przyjmuje wyłącznie tę ścieżkę (`add-path`); prompt i inne ścieżki doradcy zostają, jakie były, także ich zgody.
  /// Po zapisie lista doradców jest czytana od nowa; odmowa albo błąd zapisu zostaje widoczny zdaniem w kroku.
  private func addFolder() {
    let on = advisors.filter { $0.enabled && !$0.isHost }
    guard !on.isEmpty, let url = Self.sources.chooseItem() else { return }
    let path = (url.path as NSString).abbreviatingWithTildeInPath
    advisorsProblem = nil
    rebuild()
    addPath(path, to: on[...], added: [], failed: [], failure: nil)
  }

  /// Ścieżka po kolei u każdego doradcy; na końcu zdanie o odmowie, raport kontekstu i świeża lista.
  private func addPath(_ path: String, to rest: ArraySlice<Advisor>, added: [String], failed: [String], failure: GalleryFailure?) {
    guard let a = rest.first else {
      log("hub.addFolder added=\(added.count) failed=\(failed.count)")
      if let f = failure { advisorsProblem = HubWindowText.addFolderFailed(failed, f) }
      if let first = added.first {
        contextPath = path
        contextAdded = added.count
        contextOf = added.count + failed.count
        gallery.context(id: first) { [weak self] r in
          DispatchQueue.main.async {
            if case let .success(rep) = r {
              self?.contextChars = rep.chars
              self?.contextSkipped = rep.skipped.filter { $0.why == "limit" || $0.why == "too-large" }.count
            }
            self?.rebuild()
          }
        }
      }
      loadAdvisors()
      return
    }
    gallery.addPath(id: a.id, path: path) { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        switch r {
        case .success: self.addPath(path, to: rest.dropFirst(), added: added + [a.id], failed: failed, failure: failure)
        case let .failure(f): self.addPath(path, to: rest.dropFirst(), added: added, failed: failed + [a.name], failure: failure ?? f)
        }
      }
    }
  }

  // MARK: odczyty

  private func checkCapabilities() {
    Self.sources.get(port(), "/api/capabilities") { [weak self] r in
      var ok: Bool?
      if case let .response(200, body) = r { ok = OnboardingCapability.available(fromCapabilities: body) }
      DispatchQueue.main.async {
        guard let self, let ok else { return }
        self.hasOnboardingRoute = ok
        if !ok { _ = self.learn.handle(.failure(.oldService)) }
        self.refreshFacts(); self.rebuild()
      }
    }
  }

  func poll() {
    let watch = Self.guideWatch
    Self.guideWatch.observe(launches: Self.sources.guideLaunches(), launchedAt: Self.sources.guideLaunchedAt(),
                            now: Self.sources.now())
    // Okno otwarte po „Start” sprzed ponad minuty: wiersz od razu, bez czekania na odczyt usługi.
    if Self.guideWatch != watch { rebuild() }
    probeTailscale()
    if classic, facts.onboarding == nil { claudeFound = Self.sources.claudeInstalled() }
    Self.sources.get(port(), "/api/health") { [weak self] r in
      var running = false
      if case .response(200, _) = r { running = true }
      DispatchQueue.main.async {
        guard let self else { return }
        self.facts.daemonRunning = running
        if !running, self.learn.status == nil { _ = self.learn.handle(.failure(.unreachable)) }
        if running, self.classic { self.pollSessions() }
        self.refreshFacts(); self.rebuild()
      }
    }
    guard hasOnboardingRoute != false else { return }
    client.status { [weak self] r in
      DispatchQueue.main.async {
        guard let self else { return }
        if case let .success(s) = r {
          self.facts.onboarding = s
          _ = self.learn.handle(.status(s.learn))
          _ = self.learn.handle(.claude(s.claudeAvailable))
          HubMenuState.shared.update(s.learn)
          Self.deliverNotesToGuide(s.learn)
          if self.selected == .learn, self.stepVisible { for f in self.learn.handle(.resultShown) { self.run(f) } }
        }
        self.refreshFacts(); self.rebuild()
      }
    }
  }

  /// Żywe sesje widoku usługi (ten sam odczyt co widget). Krok 3 jest zrobiony (i zapisany) dopiero, gdy Claude
  /// odpowiedział: sesja przewodnika wywołała `modularos` albo któraś sesja skończyła turę. Sama żywa sesja nie wystarcza
  /// (Claude może stać na logowaniu albo na pytaniu o zaufanie do folderu).
  private func pollSessions() {
    let folder = AgentGuideSkill.folder(home: Self.sources.home())
    Self.sources.get(port(), OnboardingSessions.path) { [weak self] r in
      var rows: [OnboardingSession]?
      if case let .response(200, body) = r, body.count <= LocalHTTP.maxBody {
        rows = OnboardingSessions.sessions(fromAgents: body)
      }
      DispatchQueue.main.async {
        guard let self, let rows else { return }
        self.firstAnswered = OnboardingSessions.answered(rows, guideFolder: folder)
        self.terminalAgent = OnboardingSessions.terminalTarget(rows, guideFolder: folder)
        if self.firstAnswered, !Self.firstAgentSeen(self.storage) { self.storage.set(true, forKey: Self.firstAgentKey) }
        self.rebuild()
      }
    }
  }

  /// Zmiana stanu pomocnika (migawka skończona, nadzorca zmienił stan): krok 1 od razu, bez czekania na odczyt.
  func serviceChanged() {
    refreshFacts(); rebuild()
  }

  /// Tailscale poza wątkiem głównym, jeden odczyt naraz, tylko gdy okno listy jest otwarte.
  private func probeTailscale() {
    guard probesOn, !tailscaleProbing else { return }
    tailscaleProbing = true
    let probe = Self.sources.tailscale
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let st = probe()
      DispatchQueue.main.async {
        guard let self else { return }
        self.tailscaleProbing = false
        if self.facts.tailscale != st { self.facts.tailscale = st; self.rebuild() }
      }
    }
  }

  private func refreshFacts() {
    facts.hooks = Self.sources.hooks()
    facts.obsidianFound = Self.sources.obsidianFound()
    facts.serviceMismatch = hasOnboardingRoute == false
    facts.remoteOn = Self.sources.remoteOn()
    facts.secretsOn = Self.sources.pluginOn(.secrets) && Self.sources.secretsOn()
    facts.obsidianPlugin = Self.sources.pluginOn(.obsidian)
    facts.obsidianOn = Self.sources.obsidianOn()
    facts.whatsNewPending = !WhatsNew.pending(seenLevel: HubFlags.seenLevel(storage)).isEmpty || telemetryNotice != nil
    facts.flags = HubFlags.load(storage)
    if let o = facts.onboarding { facts.claude = o.claudeAvailable }
    facts.codexOnly = facts.claude == false && ConnectController.sources.codexDir()
  }

  // MARK: model

  private func rebuild() {
    let rows = HubSteps.derive(facts)
    let screen: HubScreen?
    var drawn: TelemetryNoticeVariant?
    switch selected {
    case .connect: screen = nil
    case .glauka:
      screen = GlaukaStep.make(GlaukaStepInput(used: facts.onboarding?.glaukaUsed ?? false, needsClaude: facts.needsClaude,
                                               consent: GlaukaPermissionsSheet.statuses()))
    case .learn:
      screen = LearnScreen.make(learn, glauka: Self.sources.pluginOn(.glauka),
                                shown: Self.sources.showRequest(LearnScreen.agentScreen), guideRunning: terminalAgent != nil)
    case .advisors:
      screen = AdvisorsStep.make(AdvisorsStepInput(advisors: advisors, needsClaude: facts.needsClaude, contextPath: contextPath,
                                                   contextChars: contextChars, contextSkipped: contextSkipped,
                                                   contextAdded: contextAdded, contextOf: contextOf,
                                                   unavailable: advisorsUnavailable))
    case .tryNow:
      screen = TryNow.make(glaukaReady: !facts.needsClaude, advisorsReady: (facts.onboarding?.advisorsEnabled ?? 0) > 0,
                           needsClaude: facts.needsClaude, codexOnly: facts.codexOnly)
    case .review: screen = ReviewStep.make(learn)
    case .tailscale: screen = OptionalSteps.tailscale(facts.tailscale, skipped: facts.flags.skipped.contains(.tailscale))
    case .phone: screen = OptionalSteps.phone(on: facts.remoteOn)
    case .secrets: screen = OptionalSteps.secrets(on: facts.secretsOn)
    case .obsidian:
      let vault = Self.sources.obsidianVault().map { $0.hasPrefix(NSHomeDirectory() + "/") ? "~" + $0.dropFirst(NSHomeDirectory().count) : $0 }
      screen = OptionalSteps.obsidian(found: facts.obsidianFound == true,
                                      vault: vault, checking: vault == nil && Self.sources.obsidianVaultChecking(),
                                      on: facts.obsidianOn)
    case .thisMac:
      let codexFile = HooksMonitor.shared.snapshot.document?.files.first {
        $0.target == "codex" || ($0.target == nil && $0.path.contains("/.codex/"))
      }
      screen = ThisMac.make(ThisMacInput(facts: facts, codexConnected: CodexChoice.selected(storage: storage, detected: ConnectController.sources.codexDir())
                                           && [.current, .outdated, .failed].contains(facts.hooks),
                                         codexLastEventAgo: StatusMenu.shared.codexLastEvent?.ago(now: Date()),
                                         codexHookEntries: codexFile.flatMap { $0.after?.ours ?? $0.before?.ours }))
    case .whatsNew:
      // Wiersz, który już stoi, zostaje do wyjścia z ekranu (po zapisie informacji usługa mówi, że jej nie trzeba).
      let notice = telemetryNoticeScreen.onScreen ? telemetryNoticeShown : telemetryNotice
      drawn = notice
      screen = WhatsNewScreen.make(WhatsNew.pending(seenLevel: HubFlags.seenLevel(storage)), telemetry: notice)
    }
    let asked = selected == .connect ? Self.sources.showRequest(Self.connectScreenId)?.sentence : nil
    if asked != connectAsked { connectAsked = asked }
    var m = HubModel(rows: rows, selected: selected, screen: screen, connect: selected == .connect ? connectScreen(connect.screen) : nil)
    m.problem = selected == .learn ? learnProblem : selected == .advisors ? advisorsProblem : nil
    m.learnProjects = selected == .learn && learn.sub == .projects
    if m != model { model = m }
    settleInstalls()
    let c = HubChecklist.make(facts, installing: installing)
    if c != checklist { checklist = c }
    // Lista pierwszego okna tylko w oknie klasycznym (dawna kolumna jej nie rysuje).
    if classic {
      let fl = FirstLaunchList.make(firstFacts, installing: installing)
      if fl != first { first = fl }
    }
    whatsNewDrawn = drawn
    // Zapis informacji po złożeniu modelu i tylko wtedy, gdy wiersz albo linia stoi na widocznym oknie (odpowiedź
    // klienta przebudowuje okno jeszcze raz).
    noteNotices()
  }

  /// Fakty listy pierwszego okna: pomocnik, Claude Code (z usługi, a przed nią z dysku), odpowiedź Claude w kroku 3.
  private var firstFacts: FirstLaunchFacts {
    let service = Self.sources.service(facts.daemonRunning)
    let missing = FirstLaunchFacts.claudeMissing(helper: facts.onboarding.map(\.claudeAvailable), onDisk: claudeFound)
    let done = firstAnswered || Self.firstAgentSeen(storage)
    return FirstLaunchFacts(service: service, hub: facts, claudeMissing: missing,
                            codex: ConnectController.sources.codexDir(),
                            firstAgent: done, showMeProblem: showMeProblem, moreOpen: moreOpen,
                            guideWaiting: !done && Self.guideWatch.waiting(now: Self.sources.now()),
                            reportsNotice: Self.sources.noticeNeeded() || (reportsLineShown && Self.sources.reportsOn()))
  }

  /// Ekran Connect w oknie Set Up: przy hookach nieaktualnych po aktualizacji wariant „Update” (szlif 4).
  func connectScreen(_ live: ConnectScreen) -> ConnectScreen {
    facts.hooks == .outdated ? ConnectScreen.make(connect.flow, hooks: .outdated) : live
  }

  /// Odświeżenie ekranu Connect (automat Connect publikuje własny stan).
  func connectChanged() { rebuild() }

  static func actionClass(_ a: HubAction) -> String {
    switch a {
    case let .goTo(s): return "goTo.\(s.rawValue)"
    case .toggleProject: return "toggleProject"
    case .toggleAdvisor: return "toggleAdvisor"
    case let .notForMe(s): return "notForMe.\(s.rawValue)"
    case let .skipItem(s): return "skipItem.\(s.rawValue)"
    case let .cancelInstall(s): return "cancelInstall.\(s.rawValue)"
    case let .downloadPage(s): return "downloadPage.\(s.rawValue)"
    case let .chooseScope(s): return "scope.\(s.rawValue)"
    default: return String(describing: a)
    }
  }
}
