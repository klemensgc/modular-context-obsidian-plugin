// `app.show` (polecenie `modularos show SCREEN`): aplikacja otwiera swój ekran i niczego na nim nie zmienia. Okno
// dostaje znacznik `AgentShowRequest` (zdanie o wołającym zamiast stałego tekstu); otwarcie nie jest zgodą.
// Przełącznik sterowania sprawdza wykonawca przed tym typem (`AppOpsExecutor`), więc przy wyłączonym nic się nie otwiera.
//   · strony Settings → `SettingsWindow.show(section:)` (strona dodatku przy wyłączonym dodatku: Settings › Plugins);
//   · `past-prompts` → okno „Get started” na kroku nauki (`HubWindow.show(.learn)`), najwyżej raz na 10 minut,
//     a przez 7 dni po „Not now” na tym kroku odmowa `declined`; zgodę na dawne prompty daje wyłącznie człowiek
//     w tym oknie, a ten typ jej nie zapisuje;
//   · `connect` → krok Connect (`HubWindow.show(.connect)`) z podglądem polecenia i notki (`showAgentLink`);
//   · `installed`, `sources`, `this-mac` → okno Repair modularOS na swojej stronie (`setupPage`); okno pokazuje
//     `SetupPage.shown`, więc `sources` w gotowej aplikacji trafia na „Your vault”, a przy budowie ze źródeł na „What
//     modularOS may do”: w obu na stronę z przełącznikami źródeł; `report` → formularz zgłoszenia;
//   · `tailscale` → okno „Get started” na kroku Tailscale (`hubStep`) z jego przyciskiem Install; instaluje i loguje
//     człowiek;
//   · `tour` → pokaz „How modularOS works” w oknie „Get started” (`HubWindow.showHowItWorks`), ta sama droga co pozycja
//     menu; niczego nie zmienia;
//   · `add-folder` → najpierw karta aplikacji przy wcięciu w wierszu wołającego („Choose folder…” / „Not now”, bez
//     klawiszy, przycisk czynny po przerwie), systemowe okno wyboru folderu dopiero po kliknięciu „Choose folder…”
//     (`AgentAddFolder`): projekt powstaje wyłącznie z folderu wybranego przez człowieka; ramka nie niesie ścieżki,
//     a wynik (`plus.add-folder`) to sam stan. Te same limity co okno dawnych promptów: najwyżej raz na 10 minut,
//     przez 7 dni po „Not now” na karcie `declined`; przy stojącej karcie albo otwartym oknie `declined`; karta bez
//     miejsca (widget wyłączony, kolejka pełna) = `failed`;
// Każdy ekran to okno albo karta tej aplikacji: nic tu nie otwiera pliku, adresu ani innej aplikacji wprost
// (systemowym otwieraniem plików). Otwarcie Maca na zewnątrz idzie wyłącznie przez kartę z kliknięciem człowieka
// (jak `add-folder`); plik „What your superagent knows” otwiera tylko wiersz w Settings › Agents, a `show agents`
// pokazuje tę stronę.
// Wątek główny.
import AppKit
import MOCore

/// Ekran aplikacji z listy operacji (`screens`).
enum AppScreen: Equatable {
  case settings(SettingsSection)
  case pastPrompts, connect, installed, sources, thisMac, report, tailscale, addFolder, tour

  /// Ekran z identyfikatora listy; nil = spoza listy.
  init?(id: String) {
    switch id {
    case "notch": self = .settings(.customize)
    case "agents": self = .settings(.claude)
    case "plugins": self = .settings(.plugins)
    case "glauka": self = .settings(.glauka)
    case "voice": self = .settings(.voice)
    case "phone": self = .settings(.remote)
    case "multiplayer": self = .settings(.multiplayer)
    case "general": self = .settings(.general)
    case "superagent": self = .settings(.superagent)
    case "about": self = .settings(.about)
    case "sources": self = .sources
    case "past-prompts": self = .pastPrompts
    case "connect": self = .connect
    case "installed": self = .installed
    case "this-mac": self = .thisMac
    case "report": self = .report
    case "tailscale": self = .tailscale
    case "add-folder": self = .addFolder
    case "tour": self = .tour
    default: return nil
    }
  }

  /// Strona okna Repair modularOS, o którą ekran prosi; nil = inne okno.
  var setupPage: SetupPage? {
    switch self {
    case .installed: return .installed
    case .sources: return .permissions
    case .thisMac: return .mac
    default: return nil
    }
  }

  /// Krok okna „Get started”, o który ekran prosi; nil = inne okno.
  var hubStep: HubStepID? {
    switch self {
    case .pastPrompts: return .learn
    case .connect: return .connect
    case .tailscale: return .tailscale
    default: return nil
    }
  }

  /// Strona, którą okno naprawdę pokaże w danym rodzaju budowy (gotowa aplikacja nie ma osobnej strony zgód).
  func shownSetupPage(readyApp: Bool) -> SetupPage? {
    setupPage.map { SetupPage.shown($0, readyApp: readyApp) }
  }
}

/// Kto otwiera okna (w aplikacji `AppWindowsOpener`, w testach atrapa).
protocol AppScreenOpening: AnyObject {
  func open(_ screen: AppScreen, request: AgentShowRequest)
}

final class AppShow {
  /// Najwyżej jedno otwarcie okna dawnych promptów na tyle sekund.
  static let pastPromptsEvery: TimeInterval = 600
  /// Po „Not now” na kroku nauki tyle dni odmowy.
  static let notNowDays = 7

  static let shownAtKey = "agents.show.pastPrompts.at"
  /// Dawny znacznik stanu kroku przy otwarciu (już nieużywany; zdejmowany przy otwarciu).
  static let skippedAtShowKey = "agents.show.pastPrompts.skipped"
  static let notNowAtKey = "agents.show.pastPrompts.notNowAt"

  let opener: AppScreenOpening
  /// Pamięć znaczników okna dawnych promptów.
  let storage: FlagStorage
  /// Flagi kroków „Get started” (tam okno zapisuje „Not now” kroku nauki).
  let hubFlags: FlagStorage
  let now: () -> Date
  /// Wybór folderu dla `add-folder` (jedno okno naraz).
  let addFolder: AgentAddFolder
  /// Kto stawia kartę „Choose folder…” przy wcięciu (nil = nie ma gdzie zapytać).
  let presenter: () -> AppAskPresenting?

  static let addFolderAtKey = "agents.show.addFolder.at"
  static let addFolderNotNowAtKey = "agents.show.addFolder.notNowAt"

  init(opener: AppScreenOpening = AppWindowsOpener(), storage: FlagStorage = UserDefaults.standard,
       hubFlags: FlagStorage = HubWindow.storage, now: @escaping () -> Date = Date.init,
       addFolder: AgentAddFolder = AppShow.liveAddFolder,
       presenter: @escaping () -> AppAskPresenting? = { WidgetController.shared }) {
    self.opener = opener
    self.storage = storage
    self.hubFlags = hubFlags
    self.now = now
    self.addFolder = addFolder
    self.presenter = presenter
  }

  /// Wybór folderu aplikacji: okno systemowe, potem projekt tą samą drogą co „Choose folder…” przy „+”. W przebiegu
  /// testów okno się nie otwiera (wynik `cancelled`).
  static let liveAddFolder = AgentAddFolder(
    pick: { done in
      guard !TestRun.isActive else { return done(nil) }
      PlusAgentDriver.openPanel(message: AgentWorkplaceCopy.addFolderMessage, done)
    },
    add: { path, done in
      PlusAgentDriver.addProject(path, poster: LocalDaemonPoster(port: AppConfig.paths.port)) { folder in
        DispatchQueue.main.async {
          if folder != nil { StatusMenu.shared.refreshAgents() }
          done(folder != nil)
        }
      }
    })

  /// Wynik `app.show`: `shown`, `declined` albo `failed` z powodem.
  func show(_ r: AppOpsShowRequest) -> (result: String, reason: AppOpsReason?) {
    guard let screen = AppScreen(id: r.screen) else { return ("failed", .noScreen) }
    if screen == .pastPrompts, let refusal = pastPromptsRefusal() { return refusal }
    if screen == .addFolder { return showAddFolder(r) }
    let req = AgentShowRequest(screen: r.screen, caller: r.from.agent, at: now())
    AgentShowRequests.shared.mark(req)
    opener.open(screen, request: req)
    return ("shown", nil)
  }

  /// Karta „Choose folder…” w wierszu wołającego; systemowe okno dopiero po kliknięciu (`AgentAddFolder`).
  private func showAddFolder(_ r: AppOpsShowRequest) -> (result: String, reason: AppOpsReason?) {
    // Karta albo okno już stoi: nic nowego.
    guard !addFolder.open else { return ("declined", nil) }
    let t = now().timeIntervalSince1970
    if let n = storage.object(forKey: Self.addFolderNotNowAtKey) as? Double, t - n < Double(Self.notNowDays) * 86_400 {
      return ("declined", nil)
    }
    if let at = storage.object(forKey: Self.addFolderAtKey) as? Double, t - at < Self.pastPromptsEvery {
      return ("declined", .coolingDown)
    }
    guard let p = presenter() else { return ("failed", nil) }
    let ask = AppAsk(addFolderId: "add-folder-\(UUID().uuidString.prefix(8))", from: r.from)
    let storage = self.storage, clock = now
    var immediate: AppAskAnswer?
    addFolder.onDeclined = { answer in
      immediate = answer
      if answer == .notNow { storage.set(clock().timeIntervalSince1970, forKey: Self.addFolderNotNowAtKey) }
    }
    addFolder.start { done in p.ask(ask, done: done) }
    // Karta nie stanęła (widget wyłączony, kolejka pełna, sesja świeżo po „Not now”): bez okna i bez limitu.
    guard addFolder.open else { return immediate == .coolingDown ? ("declined", .coolingDown) : ("failed", nil) }
    storage.set(t, forKey: Self.addFolderAtKey)
    return ("shown", nil)
  }

  /// Odmowa otwarcia okna dawnych promptów (nil = można otworzyć; wtedy zapamiętuje otwarcie).
  func pastPromptsRefusal() -> (result: String, reason: AppOpsReason?)? {
    let t = now().timeIntervalSince1970
    let skipped = HubFlags.load(hubFlags).skipped.contains(.learn)
    let lastAt = storage.object(forKey: Self.shownAtKey) as? Double
    // „Not now” po otwarciu z polecenia: krok nauki nadal pominięty po ostatnim otwarciu. Liczy się każde otwarcie
    // z osobna, także gdy krok był pominięty już przed nim (ponowne „Not now” zapisuje tę samą flagę kroku, więc
    // krok pominięty po otwarciu okna to odmowa człowieka).
    let n0 = storage.object(forKey: Self.notNowAtKey) as? Double
    if let lastAt, skipped, n0.map({ $0 < lastAt }) ?? true {
      storage.set(t, forKey: Self.notNowAtKey)
    }
    if !skipped { storage.removeObject(forKey: Self.notNowAtKey) }
    if let n = storage.object(forKey: Self.notNowAtKey) as? Double, t - n < Double(Self.notNowDays) * 86_400 {
      return ("declined", nil)
    }
    if let lastAt, t - lastAt < Self.pastPromptsEvery { return ("declined", .coolingDown) }
    storage.set(t, forKey: Self.shownAtKey)
    storage.removeObject(forKey: Self.skippedAtShowKey)
    return nil
  }
}

/// Prawdziwe okna aplikacji. W przebiegu testów nic się nie otwiera.
final class AppWindowsOpener: AppScreenOpening {
  func open(_ screen: AppScreen, request: AgentShowRequest) {
    guard !TestRun.isActive else { return }
    switch screen {
    case let .settings(section):
      let plugin = section.plugin
      let shown = plugin.map { Plugins.standard.isOn($0) } ?? true
      SettingsWindow.show(section: shown ? section : .plugins).controller.showAgentRequest(request)
    case .pastPrompts, .tailscale:
      HubWindow.show(screen.hubStep)
    case .connect:
      AppWindowsOpener.showConnect()
    case .installed, .sources, .thisMac:
      if let page = screen.setupPage { SetupWindow.show(page: page) }
    case .report:
      ReportWindow.show(entry: .settings)
    case .tour:
      HubWindow.showHowItWorks()
    case .addFolder:
      // Otwiera `AppShow` przez `AgentAddFolder` (jedno okno naraz), nie ten typ.
      break
    }
  }

  /// Krok Connect z podglądem polecenia i notki (wiersz „Set up…” i `show connect`): najpierw okno, potem podgląd.
  static func showConnect() {
    HubWindow.show(.connect)
    HubWindow.openController?.connect.showAgentLink()
  }
}
