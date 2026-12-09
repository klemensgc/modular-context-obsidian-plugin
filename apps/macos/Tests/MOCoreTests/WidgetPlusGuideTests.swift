// Pole „+” przewodnika (`WidgetPlus.openGuide`): otwarcie niczego nie uruchamia ani nie zakłada; nigdy „Prepare”, także
// przy zaznaczonym polu wyboru; Enter przy nietkniętym, podstawionym tekście nie startuje (startuje wyłącznie „Start”);
// szkic człowieka zostaje; „Start” daje najpierw przygotowanie folderu, a `.spawn` z nazwą „Guide” dopiero z jego
// udanego wyniku; porażka przed spawnem = zdanie pod polem i ponowny „Start”; rozpoznana odmowa Automatyzacji = zdanie
// o Terminalu, inne błędy = zwykłe zdanie błędu startu; pole zajęte (`guideBlocked`); po polu przewodnika wraca folder
// zwykłego pola, a projekt przewodnika nie jest domyślnym folderem.
import Foundation
import Testing
@testable import MOCore

@Suite struct WidgetPlusGuideTests {
  /// Zdanie pola: co zrobi „Start” i ekran zaufania do folderu, który Claude Code może pokazać przed odpowiedzią.
  @Test func zdaniePola() {
    #expect(guide.note == AgentGuideCopy.noteNew && AgentGuideCopy.noteNew == AgentGuideCopy.noteExisting)
  }

  let guide = WidgetPlusGuide(prompt: AgentGuideSkill.prompt, folderLabel: "modularOS-guide (new folder)",
                              note: "Opens Claude in a new Terminal window. If it asks to trust the folder, press Enter.")
  let folder = WidgetPlusFolder(id: "p_0123abcd", label: "modularOS-guide")

  func spawns(_ e: [WidgetPlusEffect]) -> [CommanderSpawn] {
    e.compactMap { if case let .spawn(_, s) = $0 { return s } else { return nil } }
  }
  func launches(_ e: [WidgetPlusEffect]) -> [(Int, String)] {
    e.compactMap { if case let .launchGuide(t, p) = $0 { return (t, p) } else { return nil } }
  }
  func prepares(_ e: [WidgetPlusEffect]) -> Int { e.filter { if case .prepare = $0 { return true } else { return false } }.count }

  @Test func otwarcieNiczegoNieUruchamiaINieZaklada() {
    var p = WidgetPlus()
    p.restoreAssist(true)
    let fx = p.openGuide(guide)
    #expect(fx == [.log("plus.open"), .log("plus.guide")] || fx == [.log("plus.guide")])
    #expect(p.open && p.phase == .compose && p.draft == AgentGuideSkill.prompt && p.guide == guide)
    #expect(!p.example, "prompt przewodnika nie jest zaznaczony")
    #expect(p.untouched)
    // Zapamiętane „Add context…” nie zmienia drogi: główny przycisk to „Start”, „Prepare” nic nie robi.
    #expect(p.primary == .start)
    #expect(p.prepare().isEmpty && p.toggleAssist().isEmpty)
    // Folder i narzędzie przewodnika są stałe.
    p.update(folders: [WidgetPlusFolder(id: "p_89abcdef", label: "~/site")], defaultId: "p_89abcdef", codex: true, opensTerminal: true)
    p.pickFolder("p_89abcdef")
    p.pickProvider(.codex)
    #expect(p.folder == nil && p.provider == .claude && p.chooseFolder().isEmpty)
  }

  @Test func enterPrzyNietknietymTekscieNieStartuje() {
    var p = WidgetPlus()
    _ = p.openGuide(guide)
    #expect(p.submit().isEmpty, "Enter wysłałby zdanie, którego człowiek nie napisał")
    #expect(p.phase == .compose)
    // To samo dla przykładu z „Show me” (Codex bez Claude Code).
    var e = WidgetPlus()
    e.update(folders: [folder], defaultId: folder.id, codex: false, opensTerminal: true)
    _ = e.openExample(HubCopy.firstAgentExample)
    #expect(e.submit().isEmpty && e.phase == .compose)
    // Po zmianie tekstu pole zachowuje się jak zwykle: Enter = „Start” (u przewodnika: przygotowanie folderu).
    p.type(AgentGuideSkill.prompt + " I mostly write docs.")
    #expect(!p.untouched)
    let fx = p.submit()
    #expect(launches(fx).count == 1 && spawns(fx).isEmpty && prepares(fx) == 0)
  }

  @Test func startPrzygotowujeFolderPotemSpawnZNazwaGuide() throws {
    var p = WidgetPlus()
    p.restoreAssist(true)
    _ = p.openGuide(guide)
    let fx = p.start()
    let l = try #require(launches(fx).first)
    #expect(l.1 == AgentGuideSkill.prompt, "Start bez zmian tekstu wysyła stały prompt przewodnika")
    #expect(spawns(fx).isEmpty && prepares(fx) == 0 && p.phase == .starting)
    // Drugi klik w trakcie: nic.
    #expect(p.start().isEmpty)
    // Stary token nic nie robi.
    #expect(p.guideReady(token: l.0 - 1, .success(folder)).isEmpty)
    let go = p.guideReady(token: l.0, .success(folder))
    let s = try #require(spawns(go).first)
    #expect(s == CommanderSpawn(project: folder.id, projectLabel: folder.label, prompt: AgentGuideSkill.prompt,
                                provider: "claude", name: "Guide"))
    #expect(p.started(token: l.0, .success(SpawnReply(spawnId: "s_1", provider: "claude", target: "terminal", id: nil,
                                                      projectLabel: nil))) == [.log("plus.started ok")])
    #expect(!p.open && p.guide == nil)
  }

  @Test func porazkaPrzedSpawnemToZdanieIPonownyStart() throws {
    var p = WidgetPlus()
    _ = p.openGuide(guide)
    let l = try #require(launches(p.start()).first)
    let fx = p.guideReady(token: l.0, .failure(.init(AgentGuideCopy.addFailed)))
    #expect(spawns(fx).isEmpty)
    #expect(p.phase == .compose && p.notice == AgentGuideCopy.addFailed && p.draft == AgentGuideSkill.prompt && p.guide != nil)
    // Ponowny „Start” idzie tą samą drogą (nowy token).
    let again = try #require(launches(p.start()).first)
    #expect(again.0 != l.0)
  }

  @Test func odmowaTerminalaToZdanieOTerminaluNieOGlauce() throws {
    var p = WidgetPlus()
    _ = p.openGuide(guide)
    let l = try #require(launches(p.start()).first)
    _ = p.guideReady(token: l.0, .success(folder))
    _ = p.started(token: l.0, .failure(.badResponse), automationDenied: true)
    let n = try #require(p.notice)
    #expect(n == WidgetPlusCopy.guideTerminal)
    #expect(n.contains("Terminal") && n.contains("Automation") && !n.contains("Glauka"))
    #expect(p.phase == .compose && p.guide != nil)
  }

  /// Inny błąd startu (inne 502, inne 5xx, odpowiedź nie do odczytania): zwykłe zdanie błędu, bez zdania o Automation.
  @Test func innyBladStartuToZwykleZdanie() throws {
    for e in [CommanderFailure.badResponse, .status(500), .unavailable] {
      var p = WidgetPlus()
      _ = p.openGuide(guide)
      let l = try #require(launches(p.start()).first)
      _ = p.guideReady(token: l.0, .success(folder))
      _ = p.started(token: l.0, .failure(e))
      #expect(p.notice == BubbleModel.spawnText(e) && p.notice != WidgetPlusCopy.guideTerminal, "\(e)")
    }
  }

  /// Pole zajęte: przewodnik by go nie zastąpił (okno „Get started” zostaje i mówi, co zrobić).
  @Test func poleZajeteDlaPrzewodnika() throws {
    var p = WidgetPlus()
    #expect(!p.guideBlocked, "zamknięte pole")
    _ = p.toggle()
    #expect(!p.guideBlocked, "puste pole")
    p.type("Fix the login page")
    #expect(p.guideBlocked, "tekst człowieka")
    _ = p.cancel()
    _ = p.openGuide(guide)
    #expect(!p.guideBlocked, "nietknięty prompt przewodnika")
    _ = p.start()
    #expect(p.guideBlocked, "Starting…")
    // Karta i „Preparing…”.
    var c = WidgetPlus()
    c.update(folders: [folder], defaultId: folder.id, codex: false, opensTerminal: true)
    c.restoreAssist(true)
    _ = c.toggle()
    c.type("Fix the login page")
    _ = c.prepare()
    #expect(c.phase == .preparing && c.guideBlocked)
  }

  /// Po polu przewodnika (sukces albo Cancel) zwykłe pole ma folder sprzed niego; projekt przewodnika z udanego
  /// startu nie zostaje domyślnym folderem, choćby migawka go wskazała jako najświeższy.
  @Test func poPrzewodnikuWracaFolderZwyklegoPola() throws {
    let site = WidgetPlusFolder(id: "p_89abcdef", label: "~/site")
    var p = WidgetPlus()
    p.update(folders: [site, folder], defaultId: site.id, codex: false, opensTerminal: true)
    #expect(p.folder == site)
    _ = p.openGuide(guide)
    let l = try #require(launches(p.start()).first)
    _ = p.guideReady(token: l.0, .success(folder))
    _ = p.started(token: l.0, .success(SpawnReply(spawnId: "s_1", provider: "claude", target: "terminal", id: nil, projectLabel: nil)))
    #expect(!p.open && p.folder == site && p.guideFolders == [folder.id])
    p.update(folders: [site, folder], defaultId: folder.id, codex: false, opensTerminal: true)
    _ = p.toggle()
    #expect(p.folder == site, "zwykłe pole z folderem przewodnika")
    // Bez folderu sprzed przewodnika: domyślny z migawki, bez projektu przewodnika.
    var q = WidgetPlus()
    _ = q.openGuide(guide)
    let m = try #require(launches(q.start()).first)
    _ = q.guideReady(token: m.0, .success(folder))
    _ = q.started(token: m.0, .success(SpawnReply(spawnId: "s_2", provider: "claude", target: "terminal", id: nil, projectLabel: nil)))
    q.update(folders: [folder, site], defaultId: folder.id, codex: false, opensTerminal: true)
    _ = q.toggle()
    #expect(q.folder == site)
    // Człowiek wybiera folder przewodnika sam: wybór zostaje przy kolejnej migawce.
    q.pickFolder(folder.id)
    q.update(folders: [folder, site], defaultId: site.id, codex: false, opensTerminal: true)
    #expect(q.folder == folder)
  }

  @Test func domyslnyFolderPomijaFolderPrzewodnika() {
    let site = WidgetPlusFolder(id: "p_89abcdef", label: "~/site")
    var g = WidgetAgent(id: "p:2", group: "working", lastActive: 900)
    g.project = WidgetProjectRef(id: folder.id, label: "modularOS-guide")
    var a = WidgetAgent(id: "p:1", group: "idle", lastActive: 100)
    a.project = WidgetProjectRef(id: site.id, label: "site")
    #expect(WidgetPlus.defaultFolder(agents: [g, a], mine: ["p:1", "p:2"], folders: [folder, site]) == folder.id)
    #expect(WidgetPlus.defaultFolder(agents: [g, a], mine: ["p:1", "p:2"], folders: [folder, site], avoid: [folder.id]) == site.id)
    #expect(WidgetPlus.defaultFolder(agents: [g], mine: ["p:2"], folders: [folder, site], avoid: [folder.id]) == site.id)
    #expect(WidgetPlus.defaultFolder(agents: [g], mine: ["p:2"], folders: [folder], avoid: [folder.id]) == nil)
  }

  @Test func szkicCzlowiekaZostaje() {
    var p = WidgetPlus()
    _ = p.toggle()
    p.type("Fix the login page")
    let fx = p.openGuide(guide)
    #expect(fx == [.log("plus.guide kept-draft")])
    #expect(p.draft == "Fix the login page" && p.guide == nil && p.notice == WidgetPlusCopy.guideKeptDraft)
    // Pole z przykładem (podstawionym, nie napisanym) przewodnik może zastąpić.
    var e = WidgetPlus()
    _ = e.openExample(HubCopy.firstAgentExample)
    _ = e.openGuide(guide)
    #expect(e.draft == AgentGuideSkill.prompt && e.guide == guide && !e.example)
  }

  @Test func zlyTekstNieStartuje() {
    var p = WidgetPlus()
    _ = p.openGuide(guide)
    p.type("-rm everything")
    #expect(p.start().isEmpty && p.notice == WidgetPlusCopy.badText)
  }
}
