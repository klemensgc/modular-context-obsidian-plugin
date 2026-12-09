// Sterownik „+” (nowy agent z wcięcia): trzyma automat `WidgetPlus` (MOCore) i wykonuje jego efekty — prośbę
// o prompt do superagenta (`CommanderClient.planSpawn`, plan z `spawnFor`, BEZ persony Glauki), start agenta
// (`CommanderClient.spawn`, `POST /api/spawn` z `confirm:true`, wyłącznie z efektu `.spawn`, który daje tylko
// „Start”: przycisk albo Enter w polu, gdy głównym przyciskiem jest „Start”), zapamiętanie pola wyboru
// „Add context from my other agents” (ustawienie aplikacji) i dodanie folderu (systemowy wybór folderu, `POST /api/projects/add`). Wyniki wracają na wątek
// główny z tym samym `token`. Gdzie otworzy się agent, decyduje usługa jak dotąd (wtyczka Obsidiana, inaczej okno
// Terminala); karta mówi o oknie Terminala tylko na podstawie migawki (`spawn.hosts` i `spawn.targets`).
// Pole przewodnika (`openGuide`): zawsze droga bezpośrednia — nigdy `planSpawn`, także przy zapamiętanym polu wyboru;
// po „Start” najpierw `GuideLaunch.run` (folder, skill, `projects/add`), potem `POST /api/spawn` z nazwą „Guide”.
// Projekt folderu przewodnika (`~/modularOS-guide` z migawki) nigdy nie jest domyślnym folderem zwykłego pola, także
// gdy przewodnik jest najświeższym agentem; człowiek może go wybrać sam z listy.
// Dziennik: tylko klasy (`plus.*`), bez tekstu, nazw i ścieżek.
import AppKit
import MOCore

final class PlusAgentDriver {
  private(set) var state = WidgetPlus()
  /// Zmiana stanu (kontroler przelicza widok i ramkę).
  var onChange: (() -> Void)?
  /// Port usługi; podmiana transportu w testach (`poster`).
  var port: () -> Int = { AppConfig.paths.port }
  var poster: (() -> DaemonPoster)?
  /// Systemowy wybór folderu (ścieżka albo nil); podmiana w testach.
  var pickFolder: (_ done: @escaping (String?) -> Void) -> Void = PlusAgentDriver.openPanel
  /// Dodatek Codex włączony i wykryty (`Plugins`); podmiana w testach.
  var codexOn: () -> Bool = { Plugins.standard.isOn(.codex) && Plugins.detectCodex() }
  /// Powrót wyniku na wątek główny; w testach od razu.
  var deliver: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
  /// Stan pola wyboru „Add context from my other agents” w ustawieniach aplikacji (`UserDefaults`, brak wpisu =
  /// odznaczone); podmiana w testach (magazyn w pamięci).
  var loadAssist: () -> Bool = { UserDefaults.standard.bool(forKey: PlusAgentDriver.assistKey) }
  var saveAssist: (Bool) -> Void = { UserDefaults.standard.set($0, forKey: PlusAgentDriver.assistKey) }
  static let assistKey = "widget.plus.addContext"

  /// Przygotowanie folderu przewodnika po „Start” (podmiana w testach: katalog tymczasowy i atrapa usługi).
  var launchGuide: (GuideLaunchRequest, DaemonPoster, @escaping @Sendable (Result<WidgetPlusFolder, WidgetPlusGuideFailure>) -> Void) -> Void = {
    req, poster, done in DispatchQueue.global(qos: .userInitiated).async { GuideLaunch.run(req, poster: poster, done: done) }
  }
  /// Prośba bieżącego pola przewodnika (katalog domowy, notatki po zgodzie).
  private(set) var guideRequest: GuideLaunchRequest?
  /// Katalog domowy, w którym leży folder przewodnika (rozpoznanie jego projektu w migawce); podmiana w testach.
  var home: () -> String = { NSHomeDirectory() }

  private var prepareCancel: DaemonRequestCancel?
  /// Liczniki wywołań (testy i diagnostyka): ile razy poszło `POST /api/spawn`, prośba o przygotowanie i przygotowanie
  /// folderu przewodnika.
  private(set) var spawnCalls = 0
  private(set) var prepareCalls = 0
  private(set) var guideLaunches = 0
  /// Chwila ostatniego „Start” w polu przewodnika (zegar kroku 3 w oknie „Get started” liczy od niej, także gdy okno
  /// było wtedy zamknięte); nil = jeszcze nie było „Start”.
  private(set) var lastGuideLaunchAt: Date?
  /// Zegar chwili „Start”; podmiana w testach.
  var now: () -> Date = { Date() }

  private func client() -> CommanderClient {
    CommanderClient(poster: poster?() ?? LocalDaemonPoster(port: port()))
  }

  // MARK: wejścia z kontrolera

  /// Migawka usługi: foldery z `canSpawn`, domyślny folder, Codex, okno Terminala.
  func snapshot(_ s: AgentsSnapshot) {
    let rows = (s.projects ?? []).filter(\.canSpawn)
    let folders = rows.map { WidgetPlusFolder.from($0) }
    let guidePath = AgentGuideSkill.folder(home: guideRequest?.home ?? home())
    let guideIds = Set(rows.filter { $0.cwd == guidePath }.map(\.id))
    let def = WidgetPlus.defaultFolder(agents: s.agents, mine: s.mine.map { $0.visible + $0.others } ?? [],
                                       folders: folders, avoid: guideIds.union(state.guideFolders))
    let codex = codexOn() && (s.spawnProviders?.contains("codex") ?? true)
    let before = state
    state.update(folders: folders, defaultId: def, codex: codex, opensTerminal: s.spawnOpensTerminal == true,
                 guideFolders: guideIds)
    if state != before, state.open { onChange?() }
  }

  /// Usługa przestała odpowiadać: pole i karta znikają, przygotowanie jest przerywane.
  func linkLost() {
    perform(state.linkLost())
  }

  // MARK: akcje widoku

  /// Klik w „+”: przy otwieraniu pole wyboru dostaje zapamiętany stan.
  func toggle() {
    if !state.open { state.restoreAssist(loadAssist()) }
    perform(state.toggle())
  }
  func toggleAssist() { perform(state.toggleAssist()) }
  /// `modularos set plus.add-context=on|off`: sam zapis tego samego ustawienia co pole wyboru. Otwarte pole zostaje
  /// nietknięte (od pola wyboru zależy, co robi Enter pod ręką człowieka) i bierze nową wartość przy następnym otwarciu.
  /// Niczego nie przygotowuje ani nie uruchamia: prośba idzie dopiero po „Prepare”, agent po „Start”.
  func setAddContext(_ on: Bool) {
    saveAssist(on)
    if !state.open { state.restoreAssist(on) }
  }
  /// „Show me” z okna „Get started”: pole z przykładowym zdaniem; bez `POST /api/spawn` (ten idzie tylko ze „Start”).
  func openExample(_ text: String) {
    if !state.open { state.restoreAssist(loadAssist()) }
    perform(state.openExample(text))
  }
  /// „Set up with Claude” (krok 3) albo „Talk to the modularOS guide…” (menu paska): pole z promptem przewodnika
  /// (tekst prośby albo `AgentGuideSkill.prompt`). Niczego nie zakłada ani nie uruchamia.
  func openGuide(_ r: GuideLaunchRequest) {
    if !state.open { state.restoreAssist(loadAssist()) }
    let fx = state.openGuide(GuideLaunch.field(for: r))
    if fx.contains(.log("plus.guide")) { guideRequest = r }
    perform(fx)
  }
  /// Pole zajęte (karta, przygotowanie, uruchamianie albo tekst człowieka): przewodnik by go nie zastąpił.
  var guideBlocked: Bool { state.guideBlocked }
  /// Enter w polu: to samo co główny przycisk.
  func submit() { perform(state.submit()) }
  func type(_ t: String) { mutate { $0.type(t) } }
  func pickFolderId(_ id: String) { mutate { $0.pickFolder(id) } }
  func pickProvider(_ p: WidgetPlusProvider) { mutate { $0.pickProvider(p) } }
  func chooseFolder() { perform(state.chooseFolder()) }
  func prepare() { perform(state.prepare()) }
  func edit() { mutate { $0.edit() } }
  func showMore() { mutate { $0.showMore() } }
  func cancel() { perform(state.cancel()) }
  /// „Start” — jedyna droga do `POST /api/spawn`.
  func start() { perform(state.start()) }

  private func mutate(_ f: (inout WidgetPlus) -> Void) {
    let before = state
    f(&state)
    if state != before { onChange?() }
  }

  // MARK: efekty

  func perform(_ effects: [WidgetPlusEffect]) {
    for e in effects {
      switch e {
      case let .prepare(token, message, project):
        prepareCalls += 1
        prepareCancel?.cancel()
        prepareCancel = client().planSpawn(message, project: project) { [weak self] r in
          self?.deliver {
            guard let self else { return }
            self.perform(self.state.prepared(token: token, r))
          }
        }
      case .cancelPrepare:
        prepareCancel?.cancel()
        prepareCancel = nil
      case let .spawn(token, s):
        spawnCalls += 1
        client().spawn(s, detailed: { [weak self] r, automation in
          self?.deliver {
            guard let self else { return }
            self.perform(self.state.started(token: token, r, automationDenied: automation))
          }
        })
      case let .launchGuide(token, _):
        guard let req = guideRequest else {
          perform(state.guideReady(token: token, .failure(.init(AgentGuideCopy.installFailed))))
          continue
        }
        guideLaunches += 1
        lastGuideLaunchAt = now()
        launchGuide(req, poster?() ?? LocalDaemonPoster(port: port())) { [weak self] r in
          self?.deliver {
            guard let self else { return }
            self.perform(self.state.guideReady(token: token, r))
          }
        }
      case .chooseFolder:
        pickFolder { [weak self] path in
          guard let self, let path else { return }
          self.addFolder(path)
        }
      case let .rememberAssist(on):
        saveAssist(on)
      case let .log(c):
        log(c)
      }
    }
    onChange?()
  }

  /// `POST /api/projects/add {cwd}` (ta sama trasa co budowniczy vaulta); wynik = folder wybrany od razu.
  private func addFolder(_ path: String) {
    Self.addProject(path, poster: poster?() ?? LocalDaemonPoster(port: port())) { [weak self] folder in
      self?.deliver { self?.mutate { $0.folderAdded(folder) } }
    }
  }

  /// Folder wybrany w systemowym oknie jako projekt (`POST /api/projects/add {cwd}`); wynik na dowolnym wątku, nil =
  /// odmowa albo usługa niedostępna. Ta sama droga dla „Choose folder…” i `modularos show add-folder`.
  static func addProject(_ path: String, poster: DaemonPoster, done: @escaping (WidgetPlusFolder?) -> Void) {
    guard let body = try? VaultBuilderPlan.projectsAddBody(vault: path) else { return done(nil) }
    log("plus.folder add")
    poster.postJSON(path: "/api/projects/add", body: body, timeoutMs: 10_000) { r in
      done(PlusAgentDriver.addedFolder(r, path: path))
    }
  }

  /// Odpowiedź `projects/add` → folder (`project.id` + nazwa); nil = odmowa albo usługa niedostępna.
  static func addedFolder(_ r: LocalHTTPResult, path: String) -> WidgetPlusFolder? {
    guard case let .response(status, body) = r, status == 200,
          let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          let p = o["project"] as? [String: Any], let id = p["id"] as? String, VaultBuilderPlan.isProjectID(id) else { return nil }
    let label = (p["name"] as? String) ?? (p["label"] as? String) ?? (path as NSString).lastPathComponent
    return WidgetPlusFolder.from(WidgetProjectRow(id: id, label: label, kind: "folder", cwd: path))
  }

  /// Systemowy wybór jednego folderu (aplikacja na chwilę z przodu, bo panel wcięcia nie aktywuje aplikacji; okno
  /// przez `WindowRegistry.front`, czyli nad oknami innych aplikacji, gdy wybór przyszedł z kliknięcia).
  static func openPanel(_ done: @escaping (String?) -> Void) {
    openPanel(message: "Choose a folder for the new agent.", done)
  }

  /// To samo okno z własnym zdaniem (`modularos show add-folder`: folder staje się projektem).
  static func openPanel(message: String, _ done: @escaping (String?) -> Void) {
    let p = NSOpenPanel()
    p.canChooseFiles = false
    p.canChooseDirectories = true
    p.allowsMultipleSelection = false
    p.canCreateDirectories = true
    p.prompt = "Choose"
    p.message = message
    p.begin { resp in done(resp == .OK ? p.url?.path : nil) }
    WindowRegistry.shared.front(p)
  }
}
