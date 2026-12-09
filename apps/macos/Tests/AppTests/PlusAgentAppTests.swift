// „+” przy kropkach wcięcia, trasa w prawdziwym `WidgetController` i `PlusAgentDriver`. Usługa podmieniona na
// nagrywający transport (nic nie wychodzi z procesu: ani plan, ani `POST /api/spawn`), geometria ekranu bez panelu
// i okna, wybór folderu podmieniony, menu przechwycone zamiast pętli menu systemu.
//   · „+” stoi na zewnętrznym końcu strony kropek, nie przesuwa kropek; w spoczynku niewidoczny i nie przyjmuje
//     kliknięć, po rozwinięciu widoczny w tym samym miejscu; prawy klik w „+” nie ma menu (ani „Hide”);
//   · klik w „+” otwiera pole z folderem domyślnym (projekt najświeższego własnego agenta);
//   · domyślnie (pole wyboru odznaczone) „Start” i Enter uruchamiają od razu dosłowny tekst, bez modelu, raz;
//   · pole wyboru „Add context from my other agents” jest pamiętane w ustawieniach (także po „restarcie”);
//   · zaznaczone: „Prepare” (i Enter) prosi superagenta planem z `spawnFor`, bez persony — i NIE uruchamia;
//     zamknięcie i Cancel nie uruchamiają; agent startuje dopiero z „Start”, a podwójne „Start” daje jedno żądanie;
//   · porażka modelu = karta z tekstem człowieka; błąd startu jednym zdaniem; pusta lista folderów ma „Choose folder…”.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite("Wcięcie · „+” nowy agent")
struct PlusAgentAppTests {
  private static let now: Double = 50_000_000
  private static let screen = NotchScreenInfo(
    displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

  /// Transport usługi: zapisuje żądania; odpowiedź z `reply` (nil = żądanie wisi, `release` odpowiada później).
  private final class Service: DaemonPoster, @unchecked Sendable {
    var calls: [(path: String, body: [String: Any])] = []
    var reply: (String, [String: Any]) -> LocalHTTPResult? = { _, _ in nil }
    var held: [@Sendable (LocalHTTPResult) -> Void] = []
    func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
      let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
      calls.append((path, b))
      if let r = reply(path, b) { completion(r) } else { held.append(completion) }
    }
    var spawns: [[String: Any]] { calls.filter { $0.path == "/api/spawn" }.map(\.body) }
    var plans: [[String: Any]] { calls.filter { $0.path == "/api/commander/plan" }.map(\.body) }
  }

  private static func json(_ status: Int, _ s: String) -> LocalHTTPResult { .response(status: status, body: Data(s.utf8)) }
  private static let prepared = "Write the changelog entry for the new pricing. Main is changing pricing-page.ts to three tiers, so read its diff first and describe only what ships. Release is in the middle of a build: don't touch the release branch."

  /// Magazyn ustawień w pamięci (nigdy ustawienia aplikacji); ten sam obiekt w dwóch kontrolerach = „restart”.
  private final class Settings: @unchecked Sendable {
    var assist: Bool?
  }

  private func controller(projects: Bool = true, settings: Settings = Settings()) throws
    -> (WidgetController, Service, NotchGeometry) {
    let c = WidgetController()
    c.plus.loadAssist = { settings.assist ?? false }
    c.plus.saveAssist = { settings.assist = $0 }
    c.hiddenAgents = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    c.commands = WidgetCommandClient { _, _, done in done(200, Data("{\"ok\":true}".utf8)) }
    let svc = Service()
    c.plus.poster = { svc }
    c.plus.deliver = { $0() }
    c.plus.codexOn = { false }
    c.plus.pickFolder = { _ in Issue.record("systemowy wybór folderu bez prośby") }
    c.linkChanged(.up)
    let g = try #require(NotchGeometry(screen: Self.screen))
    c.useGeometryForTests(g)
    c.received(snapshot(projects: projects))
    return (c, svc, g)
  }

  /// Main pracuje w ~/site (najświeższy), Notes bezczynny w ~/notes, Release czeka; kropki = agenci; Pinned przypięty.
  private func snapshot(projects: Bool, spawn: Bool = true) -> AgentsSnapshot {
    func agent(_ id: String, _ name: String, _ group: String, last: Double, project: String) -> WidgetAgent {
      var a = WidgetAgent(id: id, name: name, group: group, detailKind: "doing", detailText: "Working",
                          lastActive: Self.now - last, inPlugin: true)
      a.sessionId = "S-\(id)"
      a.groupId = "agent:\(id)"
      a.project = WidgetProjectRef(id: project, label: project == "p_0123abcd" ? "site" : "notes")
      return a
    }
    let main = agent("p:1", "Main", "working", last: 1_000, project: "p_0123abcd")
    let notes = agent("p:2", "Notes", "idle", last: 90_000, project: "p_89abcdef")
    var pinned = agent("p:3", "Pinned", "working", last: 500_000, project: "p_89abcdef")
    pinned.followed = true
    var s = AgentsSnapshot(now: Self.now, agents: [main, notes, pinned])
    s.mine = WidgetMine(visible: ["p:1", "p:2", "p:3"], others: [])
    s.mine?.unseenKnown = true
    s.glauka = false
    s.spawnAvailable = spawn
    s.spawnProviders = ["claude"]
    s.spawnOpensTerminal = false
    s.groups = WidgetGroupsState(source: .agents, setting: .agents, items: [
      WidgetGroup(id: "agent:p:1", kind: .agent, name: "Main", order: 0, state: .working, open: 1, agents: ["p:1"]),
      WidgetGroup(id: "agent:p:2", kind: .agent, name: "Notes", order: 1, state: .idle, open: 1, agents: ["p:2"]),
    ])
    s.follow = WidgetFollowState(items: [
      WidgetFollowItem(key: "agent:S-p:3", kind: .agent, id: "p:3", name: "Pinned", at: 1, state: .working, agents: ["p:3"]),
    ])
    s.projects = projects ? [
      WidgetProjectRow(id: "p_89abcdef", label: "notes", kind: "folder", cwd: "/Users/test/notes"),
      WidgetProjectRow(id: "p_0123abcd", label: "site", kind: "folder", cwd: "/Users/test/site"),
      WidgetProjectRow(id: "p_ffff0000", label: "readonly", kind: "folder", cwd: "/Users/test/ro", canSpawn: false),
    ] : []
    return s
  }

  private func plusPoint(_ c: WidgetController, _ g: NotchGeometry) -> CGPoint? {
    let v = c.viewState
    let a = g.wingAnchors(left: g.wingWidth(v.leftWing), right: g.wingWidth(v.rightWing))
    for (items, zone) in [(v.left, a.left), (v.right, a.right)] {
      let f = WidgetBandLayout.frames(items, in: zone, leading: false)
      if let i = items.firstIndex(of: .plus), i < f.count { return CGPoint(x: f[i].midX, y: f[i].midY) }
    }
    return nil
  }

  private func tabFrames(_ c: WidgetController, _ g: NotchGeometry) -> [CGRect] {
    let v = c.viewState
    let a = g.wingAnchors(left: g.wingWidth(v.leftWing), right: g.wingWidth(v.rightWing))
    var out: [CGRect] = []
    for (items, zone) in [(v.left, a.left), (v.right, a.right)] {
      let f = WidgetBandLayout.frames(items, in: zone, leading: false)
      for (i, it) in items.enumerated() where i < f.count { if case .tab = it { out.append(f[i]) } }
    }
    return out
  }

  private func rightClick(at p: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: 0,
                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  }

  /// Wszystkie ramki pasa poza „+” (kropki, przypięty, sowa): te same w spoczynku i po najechaniu.
  private func bandFrames(_ c: WidgetController, _ g: NotchGeometry) -> [CGRect] {
    let v = c.viewState
    let a = g.wingAnchors(left: g.wingWidth(v.leftWing), right: g.wingWidth(v.rightWing))
    var out: [CGRect] = []
    for (items, zone) in [(v.left, a.left), (v.right, a.right)] {
      let f = WidgetBandLayout.frames(items, in: zone, leading: false)
      for (i, it) in items.enumerated() where i < f.count && it != .plus { out.append(f[i]) }
    }
    return out
  }

  @Test func plusPrzyKropkachBezMenuIPoleZFolderemDomyslnym() throws {
    let (c, svc, g) = try controller()
    let withPlus = tabFrames(c, g)
    let p = try #require(plusPoint(c, g))
    // Spoczynek: miejsce „+” stoi, znak niewidoczny i nie przyjmuje kliknięć (prawy klik nie trafia w „+”).
    #expect(c.machine.presentation == .resting && !c.viewState.plusVisible)
    #expect(!c.plusAt(p))
    let restingBand = bandFrames(c, g)
    // Najechanie (ten sam stan rozwinięcia co przypięcie): „+” widoczny w tym samym miejscu, nic się nie przesuwa.
    c.toggleKeepOpen()
    #expect(c.machine.presentation == .expanded && c.viewState.plusVisible)
    #expect(plusPoint(c, g) == p && c.plusAt(p))
    #expect(bandFrames(c, g) == restingBand)
    c.toggleKeepOpen()
    #expect(c.machine.presentation == .resting && !c.viewState.plusVisible)
    // Ta sama migawka bez możliwości uruchamiania: „+” znika, kropki stoją w tych samych punktach.
    c.received(snapshot(projects: true, spawn: false))
    #expect(plusPoint(c, g) == nil)
    #expect(tabFrames(c, g) == withPlus)
    c.received(snapshot(projects: true))
    // Usługa nie odpowiada: bez „+”.
    c.linkChanged(.down(failures: 3))
    #expect(plusPoint(c, g) == nil)
    c.linkChanged(.up)
    c.received(snapshot(projects: true))
    #expect(plusPoint(c, g) == p)
    // Prawy klik w widoczny „+”: obsłużony bez żadnego menu.
    c.toggleKeepOpen()
    var menus: [NSMenu] = []
    c.presentMenu = { m, _ in menus.append(m) }
    #expect(c.gesture(rightClick(at: p), at: p))
    #expect(menus.isEmpty)
    // Klik w „+”: wcięcie rozwinięte z polem, foldery tylko z canSpawn, domyślnie projekt najświeższego agenta (Main).
    c.makeActions().plus()
    #expect(c.plus.state.open && c.plus.state.phase == .compose)
    #expect(c.machine.presentation == .expanded)
    #expect(c.store.plus?.open == true)
    #expect(c.plus.state.folders.map(\.id) == ["p_89abcdef", "p_0123abcd"])
    #expect(c.plus.state.folder?.id == "p_0123abcd")
    #expect(!c.plus.state.codexAllowed)
    // Menu folderu: foldery i na końcu „Choose folder…”; menu narzędzia bez Codexa ma samo Claude Code.
    let folderMenu = c.plusMenu(folders: true)
    #expect(folderMenu.items.map { $0.isSeparatorItem ? "—" : $0.title }
      == c.plus.state.folders.map(\.label) + ["—", WidgetPlusCopy.chooseFolder])
    #expect(folderMenu.items.filter { $0.state == .on }.map(\.title) == [c.plus.state.folder?.label ?? "?"])
    #expect(c.plusMenu(folders: false).items.map(\.title) == ["Claude Code"])
    // Drugi klik w „+” zamyka bez żadnego żądania.
    c.makeActions().plus()
    #expect(!c.plus.state.open && c.store.plus == nil)
    // Zwinięcie wcięcia z kodu (skok do terminala) też zamyka pole bez żadnego żądania.
    c.makeActions().plus()
    c.makeActions().plusType("Write the changelog")
    c.collapse()
    #expect(!c.plus.state.open && c.machine.presentation == .resting)
    #expect(svc.calls.isEmpty)
  }

  @Test func agentStartujeWylacznieZeStartIRazPrzyPodwojnymKliknieciu() throws {
    let (c, svc, _) = try controller()
    svc.reply = { path, _ in
      path == "/api/commander/plan"
        ? Self.json(200, #"{"ok":true,"plan":{"id":"x","source":"model","reply":"Changelog","deliveries":[],"actions":[],"spawn":{"project":"p_0123abcd","projectLabel":"site","prompt":"\#(Self.prepared)","provider":"claude"},"expiresAt":1}}"#)
        : nil
    }
    let a = c.makeActions()
    a.plus()
    a.plusType("Write the changelog entry for the new pricing")
    // Pole wyboru „Add context from my other agents”: zaznaczenie niczego nie wysyła, główny przycisk = Prepare.
    a.plusAssist()
    #expect(c.plus.state.primary == .prepare && svc.calls.isEmpty)
    // Enter przy zaznaczonym polu wyboru = Prepare: plan z spawnFor, bez persony — i żadnego startu.
    a.plusSubmit()
    #expect(svc.plans.count == 1)
    #expect(svc.plans[0]["persona"] == nil && svc.plans[0]["spawnFor"] as? String == "p_0123abcd")
    #expect(svc.spawns.isEmpty)
    let card = try #require(c.plus.state.card)
    #expect(card.bySuperagent && card.prompt == Self.prepared && card.heading == "New agent · Changelog")
    #expect(c.machine.presentation == .expanded)
    // Ponowne „Prepare”/Enter na karcie i „Show more” niczego nie uruchamiają.
    a.plusPrepare()
    a.plusSubmit()
    a.plusShowMore()
    #expect(svc.spawns.isEmpty && svc.plans.count == 1)
    // Start: jedno żądanie mimo podwójnego kliknięcia (odpowiedź wisi).
    a.plusStart()
    a.plusStart()
    #expect(svc.spawns.count == 1)
    let body = svc.spawns[0]
    #expect(body["confirm"] as? Bool == true && body["project"] as? String == "p_0123abcd")
    #expect(body["provider"] as? String == "claude" && body["prompt"] as? String == Self.prepared)
    #expect(body["target"] as? String == "auto")
    let done = try #require(svc.held.first)
    done(Self.json(200, #"{"ok":true,"spawnId":"s_1","provider":"claude","target":"obsidian","id":"p:9","project":{"id":"p_0123abcd","label":"site"}}"#))
    #expect(!c.plus.state.open && c.store.plus == nil)
    #expect(svc.spawns.count == 1)
  }

  @Test func cancelIZamkniecieNieUruchamiajaAPorazkaModeluToTekstCzlowieka() throws {
    let (c, svc, _) = try controller()
    let a = c.makeActions()
    // Cancel w trakcie „Preparing…”: spóźniona odpowiedź niczego nie pokazuje ani nie uruchamia.
    a.plus()
    a.plusType("Fix the flaky login test")
    a.plusAssist()
    a.plusPrepare()
    #expect(c.plus.state.phase == .preparing)
    a.plusCancel()
    svc.held.removeFirst()(Self.json(200, #"{"ok":true,"plan":{"id":"x","source":"model","reply":"Login","deliveries":[],"actions":[],"spawn":{"project":"p_0123abcd","prompt":"late"},"expiresAt":1}}"#))
    #expect(!c.plus.state.open && svc.spawns.isEmpty)
    // Model zawiódł (503): karta z tekstem człowieka bez zmian, zwykła obwódka, jedno zdanie.
    svc.reply = { path, _ in path == "/api/commander/plan" ? Self.json(503, #"{"ok":false,"error":"The model did not answer."}"#) : nil }
    a.plus()
    a.plusType("Fix the flaky login test\nkeep the API as is")
    a.plusPrepare()
    let card = try #require(c.plus.state.card)
    #expect(!card.bySuperagent && card.prompt == "Fix the flaky login test keep the API as is")
    #expect(card.note == WidgetPlusCopy.asWritten)
    #expect(svc.spawns.isEmpty)
    // Edit → poprawka → Start: dokładnie tekst z pola, bez ponownej prośby do superagenta.
    a.plusEdit()
    a.plusType("Fix only the login test")
    let plans = svc.plans.count
    a.plusStart()
    #expect(svc.plans.count == plans)
    #expect(svc.spawns.map { $0["prompt"] as? String } == ["Fix only the login test"])
    // Błąd startu (limit): jedno zdanie na karcie, bez nowego żądania.
    svc.held.removeFirst()(Self.json(429, #"{"ok":false,"error":"rate-limit","retryAfterMs":20000}"#))
    #expect(c.plus.state.card?.error == "Too many new agents. Try again in 20 s.")
    #expect(c.plus.state.phase == .card && svc.spawns.count == 1)
    // Cancel na karcie: zamknięte, nic więcej nie poszło.
    a.plusCancel()
    #expect(!c.plus.state.open && svc.spawns.count == 1)
  }

  @Test func zajetySuperagentIPustaListaFolderowZChooseFolder() throws {
    let (c, svc, _) = try controller(projects: false)
    let a = c.makeActions()
    a.plus()
    a.plusType("Start here")
    a.plusAssist()
    a.plusPrepare()
    #expect(c.plus.state.notice == WidgetPlusCopy.noFolders && svc.calls.isEmpty)
    // „Choose folder…”: systemowy wybór (podmieniony) i projects/add; folder wybrany od razu.
    c.plus.pickFolder = { done in done("/Users/test/site") }
    svc.reply = { path, body in
      switch path {
      case "/api/projects/add":
        return body["cwd"] as? String == "/Users/test/site"
          ? Self.json(200, #"{"ok":true,"existed":false,"project":{"id":"p_0123abcd","name":null,"label":"site","cwd":"/Users/test/site"}}"#) : nil
      case "/api/commander/plan": return Self.json(409, #"{"ok":false,"error":"The superagent is busy. Try again in a moment."}"#)
      default: return nil
      }
    }
    // Pusta lista: menu folderu ma tylko „Choose folder…”.
    let menu = c.plusMenu(folders: true)
    #expect(menu.items.map(\.title) == [WidgetPlusCopy.chooseFolder])
    (menu.items.first?.target as? WidgetMenuTarget)?.fire()
    #expect(c.plus.state.folder?.id == "p_0123abcd")
    a.plusPrepare()
    // Zajęta usługa: jedno zdanie przy polu, tekst zostaje, nic nie startuje.
    #expect(c.plus.state.phase == .compose && c.plus.state.notice == WidgetPlusCopy.busy)
    #expect(c.plus.state.draft == "Start here" && svc.spawns.isEmpty)
  }

  // MARK: własny prompt i pamięć pola wyboru

  /// „Show me” z okna „Get started”: sam sterownik „+” (bez kontrolera wcięcia) otwiera pole z jednym przykładowym
  /// zdaniem; nic nie idzie do usługi, dopóki człowiek nie kliknie „Start” w polu.
  @Test func showMeOtwieraPoleZPrzyklademBezUruchamiania() throws {
    let d = PlusAgentDriver()
    let svc = Service()
    d.poster = { svc }
    d.deliver = { $0() }
    d.codexOn = { false }
    d.loadAssist = { false }
    d.saveAssist = { _ in }
    d.pickFolder = { _ in Issue.record("systemowy wybór folderu bez prośby") }
    d.snapshot(snapshot(projects: true))
    d.openExample(HubCopy.firstAgentExample)
    #expect(d.state.open && d.state.example && d.state.draft == HubCopy.firstAgentExample)
    #expect(svc.calls.isEmpty && d.spawnCalls == 0 && d.prepareCalls == 0, "bez gestu Start nic nie rusza")
    d.start()
    #expect(svc.spawns.count == 1 && svc.spawns[0]["prompt"] as? String == HubCopy.firstAgentExample)
  }

  @Test func wlasnyPromptStartujeOdRazuRazIBezModelu() throws {
    let (c, svc, _) = try controller()
    let a = c.makeActions()
    a.plus()
    #expect(!c.plus.state.assist && c.plus.state.primary == .start, "pierwsze uruchomienie: odznaczone, Start")
    // Pusty tekst: Start i Enter nic nie robią.
    a.plusStart()
    a.plusSubmit()
    a.plusType("Fix the flaky login test\nkeep the API as is")
    // Wybór folderu z menu pola (ta sama pozycja menu, którą klika człowiek).
    let label = try #require(c.plus.state.folders.first { $0.id == "p_89abcdef" }?.label)
    let notes = try #require(c.plusMenu(folders: true).items.first { $0.title == label })
    (notes.target as? WidgetMenuTarget)?.fire()
    #expect(c.plus.state.folder?.id == "p_89abcdef")
    // Pole wyboru tam i z powrotem: nic nie idzie do usługi.
    a.plusAssist()
    a.plusAssist()
    #expect(svc.calls.isEmpty, "bez gestu Start nic nie rusza")
    // Start (podwójny klik): jedno żądanie z dosłownym tekstem, w wybranym folderze, bez planu superagenta.
    a.plusStart()
    a.plusStart()
    a.plusSubmit()
    #expect(svc.plans.isEmpty, "własny prompt nie przechodzi przez model")
    #expect(svc.spawns.count == 1)
    let body = svc.spawns[0]
    #expect(body["confirm"] as? Bool == true && body["project"] as? String == "p_89abcdef")
    #expect(body["prompt"] as? String == "Fix the flaky login test keep the API as is" && body["provider"] as? String == "claude")
    #expect(c.plus.state.phase == .starting && c.plus.state.direct && c.store.plus?.phase == .starting)
    let done = try #require(svc.held.first)
    done(Self.json(200, #"{"ok":true,"spawnId":"s_1","provider":"claude","target":"obsidian","id":"p:9","project":{"id":"p_89abcdef","label":"notes"}}"#))
    #expect(!c.plus.state.open && c.store.plus == nil && svc.spawns.count == 1)
    // Enter przy odznaczonym polu wyboru = Start.
    a.plus()
    a.plusType("Write the docs")
    a.plusSubmit()
    #expect(svc.spawns.map { $0["prompt"] as? String } == ["Fix the flaky login test keep the API as is", "Write the docs"])
    #expect(svc.plans.isEmpty)
  }

  @Test func poleWyboruPamietaneMiedzyOtwarciamiIRestartem() throws {
    let settings = Settings()
    let (c, svc, _) = try controller(settings: settings)
    let a = c.makeActions()
    a.plus()
    #expect(!c.plus.state.assist)
    a.plusAssist()
    a.plusCancel()
    a.plus()
    #expect(c.plus.state.assist && c.plus.state.primary == .prepare, "pamięta po zamknięciu pola")
    a.plusCancel()
    // „Restart”: nowy kontroler z tym samym magazynem ustawień.
    #expect(settings.assist == true, "zapisane w ustawieniach")
    let (c2, svc2, _) = try controller(settings: settings)
    c2.makeActions().plus()
    #expect(c2.plus.state.assist && c2.plus.state.primary == .prepare, "pamięta po restarcie")
    c2.makeActions().plusAssist()
    #expect(settings.assist == false)
    #expect(svc.calls.isEmpty && svc2.calls.isEmpty)
  }

  // MARK: ustawienie pola wyboru z polecenia przy otwartym polu

  /// `modularos set plus.add-context` przy otwartym polu: tylko zapis. Enter pod ręką człowieka znaczy to samo co
  /// przed poleceniem; tekst superagenta nie rusza z Enter, a własny tekst nie idzie do modelu bez zaznaczenia.
  @Test func addContextZPoleceniaNieZmieniaEnterWOtwartymPolu() throws {
    let settings = Settings()
    let (c, svc, _) = try controller(settings: settings)
    svc.reply = { path, _ in
      path == "/api/commander/plan"
        ? Self.json(200, #"{"ok":true,"plan":{"id":"x","source":"model","reply":"Changelog","deliveries":[],"actions":[],"spawn":{"project":"p_0123abcd","projectLabel":"site","prompt":"\#(Self.prepared)","provider":"claude"},"expiresAt":1}}"#)
        : nil
    }
    let a = c.makeActions()
    // (1) Karta superagenta → Edit: Enter nic nie robi; polecenie „off” tego nie zmienia.
    a.plus()
    a.plusType("Write the changelog entry for the new pricing")
    a.plusAssist()
    a.plusPrepare()
    #expect(c.plus.state.card?.bySuperagent == true && svc.plans.count == 1)
    a.plusEdit()
    #expect(c.plus.state.editing && c.plus.state.assist)
    a.plusSubmit()
    #expect(svc.spawns.isEmpty)
    c.plus.setAddContext(false)
    #expect(settings.assist == false, "zapis zmieniony")
    #expect(c.plus.state.assist, "otwarte pole bez zmian")
    a.plusSubmit()
    #expect(svc.spawns.isEmpty, "tekst superagenta nie rusza z Enter po poleceniu")
    #expect(svc.plans.count == 1)
    a.plusCancel()
    // (3) Ponowne otwarcie: pole bierze nową wartość z zapisu.
    a.plus()
    #expect(!c.plus.state.assist && c.plus.state.primary == .start)
    // (2) Własny tekst przy odznaczonym polu → polecenie „on” → Enter = Start własnego tekstu, bez modelu.
    a.plusType("Write the docs")
    c.plus.setAddContext(true)
    #expect(settings.assist == true && !c.plus.state.assist && c.plus.state.primary == .start)
    a.plusSubmit()
    #expect(svc.plans.count == 1, "własny tekst nie idzie do modelu bez zaznaczenia przez człowieka")
    #expect(svc.spawns.map { $0["prompt"] as? String } == ["Write the docs"])
    svc.held.removeFirst()(Self.json(200, #"{"ok":true,"spawnId":"s_1","provider":"claude","target":"obsidian","id":"p:9","project":{"id":"p_0123abcd","label":"site"}}"#))
    #expect(!c.plus.state.open)
    // (3) Po zamknięciu i ponownym otwarciu: zaznaczone (nowa wartość z polecenia), główny przycisk Prepare.
    a.plus()
    #expect(c.plus.state.assist && c.plus.state.primary == .prepare)
    #expect(svc.spawns.count == 1 && svc.plans.count == 1)
  }

  // MARK: wiersz przycisków pola w szerokości wcięcia

  /// Stan pola: folder `label`, Codex albo nie, główny przycisk Start / Prepare / Starting… albo pole po „Edit”.
  private enum Kind: CaseIterable { case start, prepare, starting, edit }
  private func field(_ label: String, codex: Bool, _ k: Kind) throws -> WidgetPlus {
    let f = WidgetPlusFolder(id: "p_x", label: label)
    var p = WidgetPlus()
    p.update(folders: [f], defaultId: f.id, codex: codex, opensTerminal: false)
    p.restoreAssist(k == .prepare || k == .edit)
    _ = p.toggle()
    p.type("Write the changelog entry for the new pricing")
    switch k {
    case .start, .prepare: break
    case .starting:
      // Sam automat: efekt `.spawn` nie jest wykonywany.
      _ = p.start()
      #expect(p.phase == .starting)
    case .edit:
      guard case let .prepare(token, _, _)? = p.prepare().last else { throw TestFail() }
      let reply = CommanderPlanReply(plan: CommanderPlan(id: "x", reply: "Changelog", spawn: CommanderSpawn(
        project: f.id, projectLabel: label, prompt: "Write the changelog entry", provider: "claude")),
                                     undo: nil, actionResults: [], watched: nil)
      _ = p.prepared(token: token, .success(reply))
      p.edit()
      #expect(p.editing && p.phase == .compose)
    }
    return p
  }
  private struct TestFail: Error {}

  @Test func wierszPolaMiesciSieWKazdejSzerokosciWciecia() throws {
    // Szerokości z kodu: najwęższa rozwinięta skorupa (ekran z wcięciem i pas zastępczy bez wcięcia mają tę samą
    // dolną granicę), typowa (domyślna lista + krawędzie) i rozwinięcie tego ekranu z kropkami; dalej co 12 pt.
    let g = try #require(NotchGeometry(screen: Self.screen))
    let virtual = try #require(NotchGeometry.virtual(screen: NotchScreenInfo(isBuiltin: false, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                                                safeAreaTop: 0, auxiliaryTopLeft: nil, auxiliaryTopRight: nil,
                                                                menuBarHeight: 25)))
    let typical = WidgetR3Context().listWidth + 2 * WidgetLineLayout.rowEdge
    let widths = [g.expandedWidth, virtual.expandedWidth, NotchMetrics().expandedWidth, typical]
      + Array(stride(from: CGFloat(360), through: 520, by: 12))
    #expect(widths.min() == 360)
    let labels = ["~/a", "~/site", "modular-context", String(repeating: "client-portal-", count: 5).prefix(60).description]
      + (3...60).filter { $0 % 7 == 0 }.map { String(repeating: "w", count: $0) }
    for width in widths {
      for label in labels {
        for codex in [true, false] {
          for k in Kind.allCases {
            let p = try field(label, codex: codex, k)
            let row = PlusAgentLayout.composeRow(p, width: width)
            let buttons = PlusAgentLayout.composeButtons(p)
            let bw = buttons.map(PlusAgentLayout.buttonWidth)
            let inner = PlusAgentLayout.inner(width)
            for w in row.rowWidths(tool: PlusAgentLayout.toolWidth(p), buttons: bw) {
              #expect(w <= inner, "\(Int(width)) pt, \(label), codex=\(codex), \(k): wiersz \(w) > \(inner)")
            }
            // Przyciski w pełnym napisie: główny i Cancel zawsze, po „Edit” także „Prepare” obok „Start”.
            let titles = buttons.map(\.title)
            switch k {
            case .start: #expect(titles == ["Cancel", "Start"])
            case .prepare: #expect(titles == ["Cancel", "Prepare"])
            case .starting: #expect(titles == ["Cancel", WidgetPlusCopy.starting])
            case .edit: #expect(titles == ["Cancel", "Prepare", "Start"])
            }
            // Pigułka folderu nie schodzi poniżej skrótu do 10 znaków, chyba że w drugim wierszu brakuje miejsca.
            let f = PlusAgentLayout.folderText(p)
            let natural = PlusAgentLayout.pillWidth(f.text, mono: f.mono)
            #expect(row.folderWidth <= natural)
            if !row.twoRows {
              #expect(row.folderWidth >= PlusAgentLayout.pillWidth(PlusAgentLayout.middle(f.text, chars: WidgetPlusRow.folderMinChars), mono: f.mono) - 0.5)
            }
            // Wysokość pola rośnie o drugi wiersz dokładnie wtedy, gdy model wybiera dwa wiersze.
            let one = PlusAgentLayout.top + PlusAgentLayout.fieldHeight(p, width: width) + PlusAgentLayout.gap
              + PlusAgentLayout.checkRow + PlusAgentLayout.gap / 2 + PlusAgentLayout.row + PlusAgentLayout.bottom
            #expect(PlusAgentLayout.height(p, width: width)
              == one + (row.twoRows ? WidgetPlusRow.rowGap + PlusAgentLayout.row : 0))
          }
        }
      }
    }
  }

  @Test func ukladPolaStalyPrzyZmianieStanu() throws {
    // Pole wyboru (Start ↔ Prepare), „Starting…” i pole po „Edit” nie zmieniają liczby wierszy ani skrótu folderu:
    // dla każdej szerokości z kodu, każdej długości nazwy 3–60 znaków i z Codexem albo bez.
    let g = try #require(NotchGeometry(screen: Self.screen))
    let typical = WidgetR3Context().listWidth + 2 * WidgetLineLayout.rowEdge
    let widths = [g.expandedWidth, NotchMetrics().expandedWidth, typical] + Array(stride(from: CGFloat(360), through: 520, by: 8))
    let words = "customer-onboarding-portal-redesign-annual-billing-and-pricing-v2"
    for width in widths {
      for n in 3...60 {
        let label = String(words.prefix(n))
        for codex in [true, false] {
          var seen: (WidgetPlusRow, String)?
          for k in Kind.allCases {
            let p = try field(label, codex: codex, k)
            let row = PlusAgentLayout.composeRow(p, width: width)
            let shown = PlusAgentLayout.folderShown(p, width: row.folderWidth)
            #expect(PlusAgentLayout.pillWidth(shown, mono: false) <= row.folderWidth + 0.5)
            if let (r0, s0) = seen {
              #expect(r0 == row && s0 == shown, "\(Int(width)) pt, \(n) znaków, codex=\(codex), \(k): układ inny niż przy Start")
            } else {
              seen = (row, shown)
            }
          }
        }
      }
    }
  }

  @Test func przypadekZeZrzutuNaNajwezszymWcieciu() throws {
    // „modular-context”, pigułka „Claude Code”, Cancel i Prepare w najwęższym wcięciu: w jednym wierszu się nie
    // mieszczą, więc przyciski schodzą do drugiego wiersza w pełnym napisie, a wysokość pola rośnie o ten wiersz.
    let p = try field("modular-context", codex: true, .prepare)
    let row = PlusAgentLayout.composeRow(p, width: 360)
    #expect(row.twoRows)
    #expect(!PlusAgentLayout.composeRow(p, width: 800).twoRows)
    #expect(PlusAgentLayout.height(p, width: 360) == PlusAgentLayout.height(p, width: 800) + WidgetPlusRow.rowGap + PlusAgentLayout.row)
    // Karta nowego agenta: Start / Starting…, Edit i Cancel mieszczą się w karcie przy najwęższym wcięciu.
    let card = [PlusRowButton.start(starting: true)].map(PlusAgentLayout.buttonWidth).reduce(0, +)
      + PlusAgentLayout.textWidth("Edit", size: 14, weight: .semibold) + 24 + PlusAgentLayout.slack
      + PlusAgentLayout.buttonWidth(.cancel) + 2 * WidgetPlusRow.spacing
    #expect(card <= PlusAgentLayout.inner(360) - 2 * PlusAgentLayout.boxPad)
    // Czekanie: „Preparing…” i Cancel.
    let wait = PlusAgentLayout.textWidth(WidgetPlusCopy.preparing, size: 13) + WidgetPlusRow.minGap + WidgetPlusRow.spacing * 2
      + PlusAgentLayout.buttonWidth(.cancel)
    #expect(wait <= PlusAgentLayout.inner(360) - 2 * PlusAgentLayout.boxPad)
  }
}
