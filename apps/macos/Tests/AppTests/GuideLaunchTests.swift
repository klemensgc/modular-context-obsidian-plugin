// Pole „+” przewodnika przez prawdziwy `PlusAgentDriver` i `GuideLaunch` (katalog domowy tymczasowy, usługa
// podmieniona na nagrywający transport, bez Terminala i bez claude):
//   · otwarcie pola i Enter przy nietkniętym tekście nie zakładają folderu, plików ani wpisu projektu i nie wołają usługi;
//   · „Start” zakłada folder i skill, potem `projects/add`, potem `POST /api/spawn` drogą bezpośrednią z nazwą „Guide”
//     i tekstem z pola — nigdy `planSpawn`, także przy zapamiętanym „Add context…”;
//   · porażka `projects/add` = zdanie pod polem; ponowny „Start” niczego nie dubluje;
//   · wariant z notatkami tylko po zgodzie; cudze ustawienia folderu = zdanie w polu bez względu na zgodę, „Start” nie
//     zapisuje żadnego pliku i nie woła usługi, a po usunięciu przeszkody ponowny „Start” działa;
//   · folder przewodnika nie jest domyślnym folderem zwykłego pola: ani po udanym starcie przewodnika, ani gdy
//     przewodnik jest najświeższym agentem w migawce.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

@MainActor
@Suite(.serialized) struct GuideLaunchTests {
  private final class Service: DaemonPoster, @unchecked Sendable {
    var calls: [(path: String, body: [String: Any])] = []
    var addFails = 0
    func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
      let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
      calls.append((path, b))
      switch path {
      case "/api/projects/add":
        if addFails > 0 {
          addFails -= 1
          return completion(.response(status: 500, body: Data("{\"ok\":false}".utf8)))
        }
        completion(.response(status: 200, body: Data("{\"ok\":true,\"project\":{\"id\":\"p_0123abcd\",\"name\":\"modularOS-guide\"}}".utf8)))
      case "/api/spawn":
        completion(.response(status: 200, body: Data("{\"ok\":true,\"spawnId\":\"s_1\",\"provider\":\"claude\",\"target\":\"terminal\"}".utf8)))
      default:
        completion(.response(status: 404, body: Data()))
      }
    }
    func paths() -> [String] { calls.map(\.path) }
    var spawnBodies: [[String: Any]] { calls.filter { $0.path == "/api/spawn" }.map(\.body) }
  }

  static let skills = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Skills").path

  private func tmp() -> String {
    let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-guide-launch-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return (d as NSString).resolvingSymlinksInPath
  }
  private func tree(_ d: String) -> [String] { ((FileManager.default.enumerator(atPath: d)?.allObjects as? [String]) ?? []).sorted() }

  /// Sterownik z zapamiętanym „Add context…” = true (nie może zmienić drogi), usługą atrapą i synchronicznym przygotowaniem.
  private func driver(_ svc: Service) -> PlusAgentDriver {
    let d = PlusAgentDriver()
    d.poster = { svc }
    d.deliver = { $0() }
    d.loadAssist = { true }
    d.saveAssist = { _ in Issue.record("pole wyboru zapisane z pola przewodnika") }
    d.codexOn = { false }
    d.pickFolder = { _ in Issue.record("systemowy wybór folderu w polu przewodnika") }
    d.launchGuide = { req, poster, done in GuideLaunch.run(req, poster: poster, done: done) }
    return d
  }

  private func withSkills(_ body: () throws -> Void) rethrows {
    let g = GuideLaunch.skillSource, n = NotesTerminal.skillSource, node = NotesTerminal.node
    GuideLaunch.skillSource = { Self.skills + "/modularos-guide" }
    NotesTerminal.skillSource = { Self.skills + "/modularos-notes" }
    NotesTerminal.node = { nil }
    defer { GuideLaunch.skillSource = g; NotesTerminal.skillSource = n; NotesTerminal.node = node }
    try body()
  }

  @Test func bezStartuNicNiePowstajeStartIdzieDrogaBezposredniaZNazwaGuide() throws {
    try withSkills {
      let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
      let svc = Service()
      let d = driver(svc)
      d.openGuide(GuideLaunchRequest(home: home, notes: nil))
      #expect(d.state.open && d.state.guide?.folderLabel == AgentGuideCopy.folderNew && d.state.guide?.note == AgentGuideCopy.noteNew)
      #expect(d.state.draft == AgentGuideSkill.prompt && d.state.primary == .start)
      // Enter przy nietkniętym tekście, klik w pole wyboru i „Prepare”: nic.
      d.submit()
      d.toggleAssist()
      d.prepare()
      #expect(tree(home).isEmpty, "folder albo pliki przed kliknięciem Start")
      #expect(svc.calls.isEmpty && d.spawnCalls == 0 && d.prepareCalls == 0 && d.guideLaunches == 0)
      #expect(d.lastGuideLaunchAt == nil)
      // „Start”: folder i skill, potem wpis projektu, potem spawn z tekstem z pola i nazwą „Guide”. Chwila kliknięcia
      // zostaje w sterowniku (zegar kroku 3 liczy od niej, także przy zamkniętym oknie „Get started”).
      let clicked = Date(timeIntervalSince1970: 3_000_000)
      d.now = { clicked }
      d.start()
      #expect(d.lastGuideLaunchAt == clicked)
      #expect(svc.paths() == ["/api/projects/add", "/api/spawn"])
      #expect(svc.calls[0].body["cwd"] as? String == AgentGuideSkill.folder(home: home))
      let s = svc.calls[1].body
      #expect(s["prompt"] as? String == AgentGuideSkill.prompt && s["name"] as? String == "Guide")
      #expect(s["project"] as? String == "p_0123abcd" && s["provider"] as? String == "claude" && s["confirm"] as? Bool == true)
      #expect(d.prepareCalls == 0 && d.spawnCalls == 1 && d.guideLaunches == 1)
      let folder = AgentGuideSkill.folder(home: home)
      #expect(FileManager.default.fileExists(atPath: folder + "/.claude/skills/modularos-guide/SKILL.md"))
      #expect(!FileManager.default.fileExists(atPath: folder + "/.claude/skills/modularos-notes"), "bez zgody bez skilla notatek")
      let settings = try String(contentsOfFile: folder + "/.claude/settings.json", encoding: .utf8)
      #expect(settings == AgentGuideSkill.settingsJSON(promptsConsent: false, home: home), "reguły z odczytami polecenia w katalogu domowym prośby")
      #expect(settings.contains("Bash(\(home)/.local/bin/modularos status)") && !settings.contains("modularos set"))
      #expect(!FileManager.default.fileExists(atPath: folder + "/.claude/skills/modularos-guide/knowledge.md"), "skill bez dawnej wiedzy")
      #expect(!d.state.open, "sukces zamyka pole")
      // Ponowne otwarcie: folder już jest, nic nie powstaje ani nie startuje.
      let before = tree(home)
      d.openGuide(GuideLaunchRequest(home: home, notes: nil))
      #expect(d.state.guide?.folderLabel == AgentGuideCopy.folderExisting && d.state.guide?.note == AgentGuideCopy.noteExisting)
      #expect(tree(home) == before && svc.calls.count == 2)
    }
  }

  @Test func zmienionyTekstIdzieZPolaAEnterGoUruchamia() throws {
    try withSkills {
      let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
      let svc = Service()
      let d = driver(svc)
      d.openGuide(GuideLaunchRequest(home: home, notes: nil))
      let mine = AgentGuideSkill.prompt + " I mostly write docs."
      d.type(mine)
      d.submit()
      #expect(svc.spawnBodies.first?["prompt"] as? String == mine && d.prepareCalls == 0)
    }
  }

  @Test func porazkaProjectsAddToZdanieAPonownyStartNiczegoNieDubluje() throws {
    try withSkills {
      let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
      let svc = Service()
      svc.addFails = 1
      let d = driver(svc)
      d.openGuide(GuideLaunchRequest(home: home, notes: nil))
      d.start()
      #expect(d.spawnCalls == 0 && d.state.notice == AgentGuideCopy.addFailed && d.state.phase == .compose)
      #expect(d.state.draft == AgentGuideSkill.prompt)
      let after = tree(home)
      d.start()
      #expect(d.spawnCalls == 1 && svc.paths() == ["/api/projects/add", "/api/projects/add", "/api/spawn"])
      #expect(tree(home) == after, "ponowny Start nie dubluje plików")
      #expect(!after.contains { $0.hasSuffix(".tmp") })
    }
  }

  @Test func brakSkillaWPaczceToZdanieBezSpawnuIBezPlikow() throws {
    let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
    let g = GuideLaunch.skillSource
    GuideLaunch.skillSource = { nil }
    defer { GuideLaunch.skillSource = g }
    let svc = Service()
    let d = driver(svc)
    d.openGuide(GuideLaunchRequest(home: home, notes: nil))
    d.start()
    #expect(d.state.notice == AgentGuideCopy.noSkill && svc.calls.isEmpty && d.spawnCalls == 0 && tree(home).isEmpty)
  }

  @Test func notatkiTylkoPoZgodzie() throws {
    try withSkills {
      let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
      let paths = NotesPaths(vault: home + "/autopilot/vault", prompts: home + "/autopilot/prompts")
      // Zgoda i udany odczyt: skill notatek w folderze przewodnika, jedyny allow to pomocnik.
      let svc = Service()
      let d = driver(svc)
      d.openGuide(GuideLaunchRequest(home: home, notes: paths))
      #expect(d.state.guide?.warning == nil)
      d.start()
      let folder = AgentGuideSkill.folder(home: home)
      #expect(FileManager.default.fileExists(atPath: folder + "/.claude/skills/modularos-notes/paths.json"))
      let rules = try String(contentsOfFile: folder + "/.claude/settings.json", encoding: .utf8)
      #expect(rules == AgentGuideSkill.settingsJSON(promptsConsent: true, home: home))
      #expect(!FileManager.default.fileExists(atPath: home + "/autopilot"), "katalog notatek nie powstaje")

    }
  }

  /// Folder z cudzymi ustawieniami Claude Code: jedno zdanie w polu bez względu na zgodę, „Start” nie zapisuje
  /// żadnego pliku i nie woła usługi; po usunięciu przeszkody ponowny „Start” zakłada folder i uruchamia przewodnika.
  @Test func cudzeUstawieniaPrzewodnikNieRuszaINicNieZapisuje() throws {
    try withSkills {
      for consent in [false, true] {
        let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
        let paths = consent ? NotesPaths(vault: home + "/autopilot/vault", prompts: home + "/autopilot/prompts") : nil
        let f = AgentGuideSkill.folder(home: home)
        let settings = f + "/.claude/settings.json"
        try FileManager.default.createDirectory(atPath: f + "/.claude", withIntermediateDirectories: true)
        try Data("{\"permissions\":{}}".utf8).write(to: URL(fileURLWithPath: settings))
        let before = tree(home)
        let svc = Service()
        let d = driver(svc)
        d.openGuide(GuideLaunchRequest(home: home, notes: paths))
        #expect(d.state.guide?.warning == AgentGuideCopy.foreignSettings, "zgoda=\(consent)")
        d.start()
        #expect(d.spawnCalls == 0 && svc.calls.isEmpty, "zgoda=\(consent)")
        #expect(tree(home) == before, "zapis w folderze z cudzymi ustawieniami, zgoda=\(consent)")
        #expect(d.state.open && d.state.phase == .compose && d.state.notice == nil, "jedno zdanie, bez powtórzenia")
        #expect(try String(contentsOfFile: settings, encoding: .utf8) == "{\"permissions\":{}}")
        // Człowiek przeniósł swoje ustawienia: ponowny „Start” działa.
        try FileManager.default.removeItem(atPath: settings)
        d.start()
        #expect(svc.paths() == ["/api/projects/add", "/api/spawn"] && d.spawnCalls == 1, "zgoda=\(consent)")
        #expect(try String(contentsOfFile: settings, encoding: .utf8) == AgentGuideSkill.settingsJSON(promptsConsent: consent, home: home))
      }
    }
  }

  /// Migawka z projektami ~/site i folderem przewodnika; przewodnik może być najświeższym agentem.
  private func snapshot(home: String, guideFreshest: Bool) -> AgentsSnapshot {
    func agent(_ id: String, last: Double, project: String) -> WidgetAgent {
      var a = WidgetAgent(id: id, name: id, group: "working", lastActive: 1_000_000 - last)
      a.project = WidgetProjectRef(id: project, label: project)
      return a
    }
    let site = agent("p:1", last: guideFreshest ? 5_000 : 10, project: "p_89abcdef")
    let guide = agent("p:2", last: guideFreshest ? 10 : 5_000, project: "p_0123abcd")
    var s = AgentsSnapshot(now: 1_000_000, agents: [site, guide])
    s.mine = WidgetMine(visible: ["p:1", "p:2"], others: [])
    s.spawnAvailable = true
    s.spawnProviders = ["claude"]
    s.projects = [
      WidgetProjectRow(id: "p_0123abcd", label: "modularOS-guide", kind: "folder", cwd: AgentGuideSkill.folder(home: home)),
      WidgetProjectRow(id: "p_89abcdef", label: "site", kind: "folder", cwd: home + "/site"),
    ]
    return s
  }

  /// Po udanym starcie przewodnika zwykłe „+” wraca do folderu sprzed przewodnika, a nie proponuje folderu przewodnika.
  @Test func poPrzewodnikuZwyklePoleBezFolderuPrzewodnika() throws {
    try withSkills {
      let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
      let svc = Service()
      let d = driver(svc)
      d.home = { home }
      d.snapshot(snapshot(home: home, guideFreshest: false))
      #expect(d.state.folder?.id == "p_89abcdef")
      d.openGuide(GuideLaunchRequest(home: home, notes: nil))
      d.start()
      #expect(d.spawnCalls == 1 && !d.state.open)
      // Przewodnik jest teraz najświeższym agentem.
      d.snapshot(snapshot(home: home, guideFreshest: true))
      d.toggle()
      #expect(d.state.open && d.state.guide == nil)
      #expect(d.state.folder?.id == "p_89abcdef", "zwykłe pole proponuje folder przewodnika")
      // Człowiek może go wybrać sam; wybór zostaje.
      d.pickFolderId("p_0123abcd")
      d.snapshot(snapshot(home: home, guideFreshest: true))
      #expect(d.state.folder?.id == "p_0123abcd")
    }
  }

  /// Po restarcie aplikacji (nowy sterownik): przewodnik jako najświeższy agent nie ustawia domyślnego folderu.
  @Test func przewodnikNajswiezszymAgentemNieJestDomyslnymFolderem() throws {
    let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
    let d = driver(Service())
    d.home = { home }
    d.snapshot(snapshot(home: home, guideFreshest: true))
    d.toggle()
    #expect(d.state.folder?.id == "p_89abcdef")
    // Pole przewodnika nadal otwiera się w swoim folderze.
    d.cancel()
    d.openGuide(GuideLaunchRequest(home: home, notes: nil))
    #expect(d.state.guide?.folderLabel == AgentGuideCopy.folderNew)
  }

  @Test func otwarciePrzewodnikaNieKasujeSzkicu() throws {
    let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
    let svc = Service()
    let d = driver(svc)
    d.toggle()
    d.type("Fix the login page")
    d.openGuide(GuideLaunchRequest(home: home, notes: nil))
    #expect(d.state.draft == "Fix the login page" && d.state.guide == nil && d.state.notice == WidgetPlusCopy.guideKeptDraft)
    #expect(tree(home).isEmpty && svc.calls.isEmpty)
  }

  /// Tryb uprawnień przewodnika: plik reguł zawsze `default`, z hookiem strażnika na port usługi z lokalnego połączenia
  /// (atrapa portu); prośba o start (`POST /api/spawn`) nie niesie trybu (rozstrzyga usługa: wersja Claude Code,
  /// folder przewodnika, hook w regułach), więc aplikacja nie potrzebuje wersji Claude Code i nie czeka na nią.
  @Test func trybAutoRozstrzygaUslugaPlikDefaultZHookiem() throws {
    let p = GuideLaunch.hookPort
    defer { GuideLaunch.hookPort = p }
    try withSkills {
      var bodies: [[String: Any]] = []
      for port in [47823, nil] as [Int?] {
        let home = tmp(); defer { try? FileManager.default.removeItem(atPath: home) }
        GuideLaunch.hookPort = { _ in port }
        let svc = Service()
        let d = driver(svc)
        d.openGuide(GuideLaunchRequest(home: home, notes: nil))
        d.start()
        #expect(svc.paths() == ["/api/projects/add", "/api/spawn"])
        let settings = try String(contentsOfFile: AgentGuideSkill.folder(home: home) + "/.claude/settings.json", encoding: .utf8)
        #expect(settings == AgentGuideSkill.settingsJSON(promptsConsent: false, home: home, hookPort: port))
        #expect(settings.contains("\"defaultMode\": \"default\"") && !settings.contains("\"auto\""))
        #expect(settings.contains("/hook/decide") == (port != nil))
        bodies += svc.spawnBodies
        #expect(!d.state.open, "start bez błędu")
      }
      #expect(bodies.count == 2)
      for b in bodies {
        #expect(!b.keys.contains { $0.lowercased().contains("permission") || $0.lowercased().contains("mode") }, "aplikacja nie wysyła trybu")
      }
    }
    // Domyślny port: tylko z lokalnego połączenia z usługą; inny transport = bez hooka.
    GuideLaunch.hookPort = p
    #expect(GuideLaunch.hookPort(Service()) == nil)
    #expect(GuideLaunch.hookPort(LocalDaemonPoster(port: 47999)) == 47999)
  }
}
