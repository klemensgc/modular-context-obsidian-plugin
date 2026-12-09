// „+” przy kropkach (nowy agent z wcięcia), czysty automat `WidgetPlus` i klient: agent startuje WYŁĄCZNIE z „Start”
// (nigdy z „Prepare”, wyniku przygotowania, zamknięcia ani drugi raz przy podwójnym kliknięciu), plan przygotowania
// idzie bez persony z `spawnFor`, porażka modelu daje kartę z tekstem człowieka, „Edit” uruchamia dokładnie tekst
// z pola, „+” w pasie nie przesuwa kropek, przypiętego ani sowy People. Pole wyboru „Add context from my other agents”:
// odznaczone (domyślnie) = „Start” z dosłownym tekstem od razu, bez modelu; zaznaczone = „Prepare” i karta; Enter =
// główny przycisk, ale tekst superagenta nigdy nie rusza z Enter.
import Foundation
import Testing
@testable import MOCore

@Suite("„+” — nowy agent z wcięcia (automat)")
struct WidgetPlusTests {
  private let site = WidgetPlusFolder(id: "p_0123abcd", label: "~/site")
  private let notes = WidgetPlusFolder(id: "p_89abcdef", label: "~/notes")

  /// Pole otwarte; `assist` = pole wyboru „Add context from my other agents” (droga superagenta).
  private func opened(_ text: String = "Write the changelog entry for the new pricing", assist: Bool = true) -> WidgetPlus {
    var p = WidgetPlus()
    p.update(folders: [site, notes], defaultId: site.id, codex: false, opensTerminal: false)
    p.restoreAssist(assist)
    _ = p.toggle()
    p.type(text)
    return p
  }

  private func reply(_ spawn: String?, project: String = "p_0123abcd", title: String = "Changelog") -> CommanderPlanReply {
    CommanderPlanReply(plan: CommanderPlan(id: "x", reply: title,
                                           spawn: spawn.map { CommanderSpawn(project: project, projectLabel: "site", prompt: $0, provider: "claude") }),
                       undo: nil, actionResults: [], watched: nil)
  }

  private func spawns(_ e: [WidgetPlusEffect]) -> [CommanderSpawn] {
    e.compactMap { if case let .spawn(_, s) = $0 { return s }; return nil }
  }

  private func prepareToken(_ e: [WidgetPlusEffect]) -> Int? {
    e.compactMap { if case let .prepare(t, _, _) = $0 { return t }; return nil }.first
  }

  @Test func prepareNigdyNieUruchamiaAKartaSuperagentaMaNiebieskaObwodke() throws {
    var p = opened()
    let e = p.prepare()
    #expect(spawns(e).isEmpty)
    #expect(e.contains(.prepare(token: try #require(prepareToken(e)), message: "Write the changelog entry for the new pricing", project: site.id)))
    #expect(p.phase == .preparing)
    // Drugie „Prepare”/Enter w trakcie: nic.
    #expect(p.prepare().isEmpty)
    let prompt = "Write the changelog entry for the new pricing. Main is changing pricing-page.ts, so read its diff first."
    let r = p.prepared(token: try #require(prepareToken(e)), .success(reply(prompt)))
    #expect(spawns(r).isEmpty, "wynik przygotowania nie uruchamia")
    let c = try #require(p.card)
    #expect(p.phase == .card && c.bySuperagent && c.prompt == prompt && c.note == nil)
    #expect(c.heading == "New agent · Changelog" && c.folder == site)
  }

  @Test func startTylkoZKlikuIPodwojnyKlikToJedenAgent() throws {
    var p = opened()
    let t = try #require(prepareToken(p.prepare()))
    _ = p.prepared(token: t, .success(reply("Do the thing")))
    let first = p.start()
    #expect(spawns(first) == [CommanderSpawn(project: site.id, projectLabel: site.label, prompt: "Do the thing", provider: "claude")])
    #expect(p.phase == .starting)
    #expect(spawns(p.start()).isEmpty, "drugie kliknięcie w trakcie uruchamiania nic nie robi")
    #expect(p.cancel().isEmpty, "w trakcie uruchamiania Cancel nic nie robi")
    let tok = first.compactMap { if case let .spawn(t, _) = $0 { return t }; return nil }.first!
    _ = p.started(token: tok, .success(SpawnReply(spawnId: "s_1", provider: "claude")))
    #expect(!p.open && p.card == nil)
    #expect(spawns(p.start()).isEmpty)
  }

  @Test func zamkniecieZmianaFolderuIWynikPoCancelNieUruchamiaja() throws {
    var p = opened()
    let t = try #require(prepareToken(p.prepare()))
    let cancel = p.cancel()
    #expect(cancel.contains(.cancelPrepare) && spawns(cancel).isEmpty)
    // Spóźniony wynik po Cancel: pominięty.
    #expect(p.prepared(token: t, .success(reply("late"))).isEmpty)
    #expect(!p.open && p.card == nil)
    // Bez otwartej karty „Start” nic nie robi; samo pole (bez „Edit”) też nie.
    var q = opened()
    #expect(spawns(q.start()).isEmpty)
    q.pickFolder(notes.id)
    #expect(spawns(q.start()).isEmpty && q.folder == notes)
  }

  /// Migawka w czasie „Preparing…” nie podmienia folderu prośby: karta superagenta (i tekst człowieka po porażce)
  /// powstaje w folderze z chwili „Prepare”, także gdy ten zniknął z listy.
  @Test func folderZChwiliPrepareNieZmieniaSieWCzasiePrzygotowania() throws {
    let other = WidgetPlusFolder(id: "p_44445555", label: "~/other")
    for ok in [true, false] {
      var p = opened()
      let t = try #require(prepareToken(p.prepare()))
      #expect(p.pendingProject == site)
      p.update(folders: [other, notes], defaultId: other.id, codex: false, opensTerminal: false)
      #expect(p.folder == site, "folder z nagłówka stoi")
      _ = p.prepared(token: t, ok ? .success(reply("Write it in site")) : .failure(.timeout))
      let c = try #require(p.card)
      #expect(c.folder == site && c.bySuperagent == ok)
      #expect(p.pendingProject == nil)
    }
  }

  @Test func porazkaModeluDajeKarteZDoslownymTekstemCzlowieka() throws {
    for failure in [Result<CommanderPlanReply, CommanderFailure>.failure(.unavailable), .failure(.timeout), .failure(.needsClaude),
                    .failure(.badResponse), .success(reply(nil)), .success(reply("Do it. knows: Main · editing")),
                    .success(reply("Other folder", project: "p_89abcdef"))] {
      var p = opened("Fix the flaky login test\nand keep the API as is")
      let t = try #require(prepareToken(p.prepare()))
      #expect(spawns(p.prepared(token: t, failure)).isEmpty)
      let c = try #require(p.card)
      #expect(!c.bySuperagent, "\(failure)")
      #expect(c.prompt == "Fix the flaky login test and keep the API as is")
      #expect(c.note == WidgetPlusCopy.asWritten)
      #expect(c.title == "Flaky")
    }
  }

  @Test func zajetySuperagentToJednoZdanieWPolu() throws {
    var p = opened()
    let t = try #require(prepareToken(p.prepare()))
    #expect(spawns(p.prepared(token: t, .failure(.busy))).isEmpty)
    #expect(p.phase == .compose && p.notice == WidgetPlusCopy.busy && p.card == nil)
    #expect(p.draft == "Write the changelog entry for the new pricing")
  }

  @Test func editUruchamiaDokladnieTekstZPolaBezPonownegoPrzepisania() throws {
    var p = opened()
    let t = try #require(prepareToken(p.prepare()))
    _ = p.prepared(token: t, .success(reply("Prepared text from the superagent.")))
    p.edit()
    #expect(p.phase == .compose && p.editing && p.draft == "Prepared text from the superagent.")
    p.type("My corrected text, exactly this.")
    let e = p.start()
    #expect(prepareToken(e) == nil, "Start po edycji nie prosi superagenta")
    #expect(spawns(e).map(\.prompt) == ["My corrected text, exactly this."])
    #expect(p.card?.bySuperagent == false)
  }

  @Test func bladUruchomieniaJednymZdaniemNaKarcie() throws {
    for (f, text) in [(CommanderFailure.rateLimited(retryAfterMs: 12_000), "Too many new agents. Try again in 12 s."),
                      (.conflict("provider-unavailable"), "That agent isn't installed on this Mac."),
                      (.noPermission("agent-caller"), BubbleModel.spawnText(.noPermission("agent-caller")))] {
      var p = opened()
      let t = try #require(prepareToken(p.prepare()))
      _ = p.prepared(token: t, .success(reply("Go")))
      let tok = p.start().compactMap { if case let .spawn(t, _) = $0 { return t }; return nil }.first!
      #expect(spawns(p.started(token: tok, .failure(f))).isEmpty)
      #expect(p.phase == .card && p.card?.error == text)
      #expect(!text.isEmpty && !text.contains("\n"))
    }
  }

  // MARK: pole wyboru, własny prompt, Enter

  @Test func domyslnieWlasnyPromptStartujeOdRazuZDoslownymTekstemBezModelu() throws {
    var p = WidgetPlus()
    p.update(folders: [site, notes], defaultId: site.id, codex: false, opensTerminal: false)
    _ = p.toggle()
    #expect(!p.assist && p.primary == .start, "pierwsze otwarcie: pole wyboru odznaczone, główny przycisk Start")
    #expect(p.start().isEmpty && p.submit().isEmpty, "pusty tekst niczego nie uruchamia")
    p.type("Fix the flaky login test\nand keep the API as is")
    p.pickFolder(notes.id)
    // Prepare przy odznaczonym polu wyboru: tekst nie idzie do modelu.
    #expect(p.prepare().isEmpty)
    let e = p.start()
    #expect(prepareToken(e) == nil, "własny prompt nie przechodzi przez model")
    #expect(spawns(e) == [CommanderSpawn(project: notes.id, projectLabel: notes.label,
                                         prompt: "Fix the flaky login test and keep the API as is", provider: "claude")])
    #expect(p.phase == .starting && p.direct)
    #expect(spawns(p.start()).isEmpty && spawns(p.submit()).isEmpty, "podwójne kliknięcie albo Enter = jeden agent")
    let tok = e.compactMap { if case let .spawn(t, _) = $0 { return t }; return nil }.first!
    _ = p.started(token: tok, .success(SpawnReply(spawnId: "s_1", provider: "claude")))
    #expect(!p.open && p.card == nil && !p.direct)
    // Enter przy odznaczonym polu wyboru = Start.
    var q = opened("Write the docs", assist: false)
    #expect(spawns(q.submit()).map(\.prompt) == ["Write the docs"])
    // Tekst od myślnika: jedno zdanie pod polem, nic nie startuje.
    var r = opened("--help me", assist: false)
    #expect(spawns(r.start()).isEmpty && r.notice == WidgetPlusCopy.badText && r.phase == .compose)
  }

  @Test func bladStartuWlasnegoPromptuWracaDoPolaJednymZdaniem() throws {
    var p = opened("Write the docs", assist: false)
    let tok = p.start().compactMap { if case let .spawn(t, _) = $0 { return t }; return nil }.first!
    #expect(spawns(p.started(token: tok, .failure(.rateLimited(retryAfterMs: 12_000)))).isEmpty)
    #expect(p.phase == .compose && !p.direct && p.card == nil)
    #expect(p.notice == "Too many new agents. Try again in 12 s." && p.draft == "Write the docs")
  }

  /// Linia zaufania: przy zaznaczonym polu wyboru ani „Prepare”, ani Enter, ani wynik przygotowania niczego nie
  /// uruchamiają; tekst superagenta rusza wyłącznie po „Start” (karta albo pole po „Edit”), nigdy z Enter.
  @Test func zaznaczonePoleWyboruPrepareIEnterNiczegoNieUruchamiaja() throws {
    var p = opened(assist: false)
    #expect(p.toggleAssist() == [.rememberAssist(true)])
    #expect(p.assist && p.primary == .prepare)
    #expect(spawns(p.start()).isEmpty, "Start z pola przy zaznaczonym polu wyboru nic nie robi")
    let e = p.submit()
    #expect(spawns(e).isEmpty && prepareToken(e) != nil, "Enter = Prepare")
    #expect(p.submit().isEmpty && p.toggleAssist().isEmpty, "w trakcie przygotowania Enter i pole wyboru nic nie robią")
    _ = p.prepared(token: try #require(prepareToken(e)), .success(reply("Prepared text from the superagent.")))
    #expect(p.phase == .card && spawns(p.submit()).isEmpty)
    // „Edit”: pole z treścią karty, pole wyboru zaznaczone, głównym przyciskiem „Start”; Enter nic nie robi.
    p.edit()
    #expect(p.editing && p.assist && p.primary == .start)
    #expect(p.submit().isEmpty, "Enter w polu po Edit nie uruchamia tekstu superagenta")
    // Ponowne „Prepare” po „Edit” wolno (bez startu).
    var again = p
    let e2 = again.prepare()
    #expect(prepareToken(e2) != nil && spawns(e2).isEmpty)
    // „Start” kliknięty: dokładnie tekst z pola.
    #expect(spawns(p.start()).map(\.prompt) == ["Prepared text from the superagent."])
  }

  @Test func poleWyboruPamietaWyborPoZamknieciu() {
    var p = opened(assist: false)
    #expect(p.toggleAssist() == [.rememberAssist(true)])
    _ = p.cancel()
    _ = p.toggle()
    #expect(p.assist && p.primary == .prepare)
    #expect(p.toggleAssist() == [.rememberAssist(false)])
    #expect(!p.assist && p.primary == .start)
    // Zamknięte pole: przełączenie nic nie robi (klik tylko w otwartym polu).
    _ = p.cancel()
    #expect(p.toggleAssist().isEmpty)
  }

  @Test func plusWidacTylkoPoNajechaniuAlboPrzyOtwartymPolu() {
    #expect(!WidgetPlus.visible(expanded: false, open: false))
    #expect(WidgetPlus.visible(expanded: true, open: false))
    #expect(WidgetPlus.visible(expanded: false, open: true))
  }

  @Test func pustaListaFolderowMaChooseFolder() {
    var p = WidgetPlus()
    p.update(folders: [], defaultId: nil, codex: false, opensTerminal: false)
    p.restoreAssist(true)
    _ = p.toggle()
    p.type("Start here")
    #expect(p.prepare().isEmpty)
    #expect(p.notice == WidgetPlusCopy.noFolders)
    #expect(p.chooseFolder() == [.chooseFolder])
    p.folderAdded(site)
    #expect(p.folder == site && p.notice == nil)
    // Kolejna migawka bez nowego folderu nie podmienia wyboru człowieka.
    p.update(folders: [notes], defaultId: notes.id, codex: false, opensTerminal: false)
    #expect(p.folder == site)
  }

  @Test func codexTylkoGdyDozwolony() {
    var p = opened()
    p.pickProvider(.codex)
    #expect(p.provider == .claude)
    p.update(folders: [site], defaultId: site.id, codex: true, opensTerminal: true)
    p.pickProvider(.codex)
    #expect(p.provider == .codex && p.opensTerminal)
    p.update(folders: [site], defaultId: site.id, codex: false, opensTerminal: false)
    #expect(p.provider == .claude)
  }

  @Test func domyslnyFolderToProjektNajswiezszegoWlasnegoAgenta() {
    var a = WidgetAgent(id: "a", name: "A", group: "working", lastActive: 100)
    a.project = WidgetProjectRef(id: "p_89abcdef", label: "notes")
    var b = WidgetAgent(id: "b", name: "B", group: "idle", lastActive: 50)
    b.project = WidgetProjectRef(id: "p_0123abcd", label: "site")
    var other = WidgetAgent(id: "c", name: "C", group: "idle", lastActive: 900)
    other.project = WidgetProjectRef(id: "p_0123abcd", label: "site")
    #expect(WidgetPlus.defaultFolder(agents: [a, b, other], mine: ["a", "b"], folders: [site, notes]) == notes.id)
    #expect(WidgetPlus.defaultFolder(agents: [], mine: [], folders: [site, notes]) == site.id)
    #expect(WidgetPlus.defaultFolder(agents: [], mine: [], folders: []) == nil)
  }

  @Test func krotkiTytulRegulaBezModelu() {
    #expect(WidgetPlus.shortTitle(reply: "Changelog", prompt: "x") == "Changelog")
    #expect(WidgetPlus.shortTitle(reply: "New agent", prompt: "Write the changelog entry") == "Changelog")
    #expect(WidgetPlus.shortTitle(reply: "a very long reply that is not a title", prompt: "fix the deploy script") == "Deploy")
    #expect(WidgetPlus.shortTitle(reply: nil, prompt: "") == "Task")
  }

  @Test func folderZeSciezkiZTylda() {
    let p = WidgetProjectRow(id: "p_0123abcd", label: "site", kind: "folder", cwd: "/Users/test/site")
    #expect(WidgetPlusFolder.from(p, home: "/Users/test").label == "~/site")
    let long = WidgetProjectRow(id: "p_0123abcd", label: "site", kind: "folder", cwd: "/Users/test/Projects/clients/very-long/site")
    #expect(WidgetPlusFolder.from(long, home: "/Users/test").label == "site")
  }

  @Test func plusWidocznyTylkoPrzyOdpowiadajacejUsludze() {
    #expect(WidgetPlus.available(linkUp: true, mine: true, spawnAvailable: true))
    #expect(WidgetPlus.available(linkUp: true, mine: true, spawnAvailable: nil))
    #expect(!WidgetPlus.available(linkUp: false, mine: true, spawnAvailable: true))
    #expect(!WidgetPlus.available(linkUp: true, mine: false, spawnAvailable: true))
    #expect(!WidgetPlus.available(linkUp: true, mine: true, spawnAvailable: false))
  }
}

@Suite("„+” — klient i migawka")
struct WidgetPlusClientTests {
  private final class Poster: DaemonPoster, @unchecked Sendable {
    var calls: [(path: String, body: [String: Any])] = []
    var reply: LocalHTTPResult
    init(_ r: LocalHTTPResult) { reply = r }
    func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
      calls.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
      completion(reply)
    }
  }

  @Test func planPrzygotowaniaBezPersonyZeSpawnFor() {
    let poster = Poster(.response(status: 200, body: Data(#"{"ok":true,"plan":{"id":"x","source":"model","reply":"Changelog","deliveries":[],"actions":[],"spawn":{"project":"p_0123abcd","projectLabel":"site","prompt":"Go","provider":"claude"},"expiresAt":1}}"#.utf8)))
    let c = CommanderClient(poster: poster)
    nonisolated(unsafe) var got: CommanderPlanReply?
    c.planSpawn("  Write the changelog  ", project: "p_0123abcd") { got = try? $0.get() }
    #expect(poster.calls.count == 1)
    let call = poster.calls[0]
    #expect(call.path == "/api/commander/plan")
    #expect(call.body["persona"] == nil)
    #expect(call.body["spawnFor"] as? String == "p_0123abcd")
    #expect(call.body["message"] as? String == "Write the changelog")
    #expect(call.body["mode"] as? String == "model")
    #expect(got?.plan.spawn?.prompt == "Go")
    // Droga Glauki bez zmian: zwykłe ciało planu dalej niesie personę.
    #expect(CommanderClient.planBody("x")["persona"] as? String == "glauka")
    #expect(CommanderClient.planBody("x")["spawnFor"] == nil)
  }

  @Test func zajetaUslugaToBusy() {
    let c = CommanderClient(poster: Poster(.response(status: 409, body: Data(#"{"ok":false,"error":"The superagent is busy. Try again in a moment."}"#.utf8))))
    nonisolated(unsafe) var got: CommanderFailure?
    c.planSpawn("x", project: "p_0123abcd") { if case let .failure(f) = $0 { got = f } }
    #expect(got == .busy)
  }

  @Test func promptStartuWedlugRegulUslugi() {
    #expect(CommanderClient.spawnPrompt("  a\nb\r\nc ") == "a b c")
    #expect(CommanderClient.spawnPrompt("-rf") == nil)
    #expect(CommanderClient.spawnPrompt("   ") == nil)
    #expect(CommanderClient.spawnPrompt("tab\there") == nil)
    #expect(CommanderClient.spawnPrompt("x\u{202e}y") == nil)
    #expect(CommanderClient.spawnPrompt(String(repeating: "a", count: 2000)) != nil)
    #expect(CommanderClient.spawnPrompt(String(repeating: "a", count: 2001)) == nil)
  }

  @Test func migawkaCzytaCanSpawnIOknoTerminala() throws {
    let raw = #"{"now":1,"agents":[],"projects":[{"id":"p_0123abcd","label":"site","kind":"folder","cwd":"/x/site","canSpawn":true,"lastActive":5},{"id":"p_89abcdef","label":"ro","kind":"folder","cwd":"/x/ro","canSpawn":false},{"id":"p_00000001","label":"old","cwd":"/x/old"}],"spawn":{"available":true,"providers":["claude"],"targets":["terminal"],"hosts":[]}}"#
    let s = try AgentsSnapshot.decode(Data(raw.utf8))
    #expect(s.projects?.map(\.canSpawn) == [true, false, true])
    #expect(s.projects?.first?.lastActive == 5)
    #expect(s.spawnOpensTerminal == true && s.spawnProviders == ["claude"])
    let obs = try AgentsSnapshot.decode(Data(#"{"now":1,"agents":[],"spawn":{"available":true,"providers":["claude","codex"],"targets":["obsidian","terminal"],"hosts":[{"hostId":"h","label":"Obsidian"}]}}"#.utf8))
    #expect(obs.spawnOpensTerminal == false)
    let old = try AgentsSnapshot.decode(Data(#"{"now":1,"agents":[],"spawn":{"available":true}}"#.utf8))
    #expect(old.spawnOpensTerminal == nil)
  }
}

@Suite("„+” — miejsce w pasie")
struct WidgetPlusBandTests {
  private static let screen = NotchScreenInfo(
    displayID: 1, isBuiltin: true, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 950, width: 663.5, height: 32),
    auxiliaryTopRight: CGRect(x: 848.5, y: 950, width: 663.5, height: 32))

  /// Ramki (układ ekranu) każdego elementu po obu stronach — tak jak rysuje je pas (skrzydło do zewnętrznej krawędzi).
  private func frames(_ s: WidgetViewState, _ g: NotchGeometry) -> (left: [CGRect], right: [CGRect]) {
    let a = g.wingAnchors(left: g.wingWidth(s.leftWing), right: g.wingWidth(s.rightWing))
    return (WidgetBandLayout.frames(s.left, in: a.left, leading: false), WidgetBandLayout.frames(s.right, in: a.right, leading: false))
  }

  @Test func plusNaZewnetrznymKoncuNiczegoNiePrzesuwa() throws {
    let g = try #require(NotchGeometry(screen: Self.screen))
    for followOnLeft in [true, false] {
      var s = WidgetViewState.empty
      s.sides = followOnLeft ? .followingDots : .dotsFollowing
      let dots: [WidgetBandItem] = [.tab(id: "a", name: "A", hue: .amber, dimmed: false), .tab(id: "b", name: "B", hue: .cu, dimmed: false)]
      let pinned: [WidgetBandItem] = [.mini(.cu)]
      s.left = followOnLeft ? pinned : dots
      s.right = followOnLeft ? dots : pinned
      s.leftWing = WidgetBandLayout.width(s.left)
      s.rightWing = WidgetBandLayout.width(s.right)
      let base = s.withOwl(MacWingOwl())
      let plus = base.withPlus(true, visible: true)
      // Spoczynek: miejsce zarezerwowane, znak niewidoczny — ramki wszystkiego identyczne jak po najechaniu.
      let resting = base.withPlus(true, visible: false)
      #expect(!resting.plusVisible && plus.plusVisible)
      #expect(frames(resting, g).left == frames(plus, g).left && frames(resting, g).right == frames(plus, g).right)
      #expect(resting.leftWing == plus.leftWing && resting.rightWing == plus.rightWing)
      let (b, p) = (frames(base, g), frames(plus, g))
      let onRight = followOnLeft
      // Kropki, przypięty i sowa People w tych samych punktach ekranu; „+” na zewnątrz po stronie kropek.
      if onRight {
        #expect(Array(p.right.prefix(b.right.count)) == b.right)
        #expect(p.left == b.left)
        #expect(plus.right.last == .plus)
        #expect((p.right.last?.minX ?? 0) >= (b.right.last?.maxX ?? .infinity))
      } else {
        #expect(Array(p.left.suffix(b.left.count)) == b.left)
        #expect(p.right == b.right)
        #expect(plus.left.first == .plus)
        #expect((p.left.first?.maxX ?? .infinity) <= (b.left.first?.minX ?? 0))
      }
      // Kamera wolna: nic nie wchodzi w wycięcie.
      for f in p.left + p.right { #expect(!f.intersects(g.notch.insetBy(dx: 1, dy: 0))) }
      // Pole kliknięcia co najmniej 22 pt.
      #expect(WidgetBandItem.plus.width >= 22)
      #expect(base.withPlus(false, visible: true) == base)
    }
  }
}

/// Wiersz przycisków pola „+”: czysty model szerokości (`WidgetPlusRow`). Przyciski nigdy nie są skracane, pigułka
/// folderu oddaje miejsce pierwsza, a gdy i tak się nie mieści — dwa wiersze; każdy wiersz mieści się w polu.
@Suite("„+” — wiersz przycisków w szerokości pola (model)")
struct WidgetPlusRowTests {
  private func check(width: CGFloat, folder: CGFloat, folderMin: CGFloat, tool: CGFloat, buttons: [CGFloat]) {
    let r = WidgetPlusRow.layout(width: width, folder: folder, folderMin: folderMin, tool: tool, buttons: buttons)
    for w in r.rowWidths(tool: tool, buttons: buttons) {
      #expect(w <= width + 0.001, "wiersz \(w) > pole \(width) (folder \(folder), narzędzie \(tool), przyciski \(buttons))")
    }
    #expect(r.folderWidth <= folder)
    let lower = min(folder, folderMin)
    let oneRow = lower + WidgetPlusRow.fixed(tool: tool, buttons: buttons) <= width
    #expect(r.twoRows == !oneRow, "dwa wiersze dokładnie wtedy, gdy nie mieści się nawet skrócony folder")
    if !r.twoRows { #expect(r.folderWidth >= lower, "w jednym wierszu folder nie schodzi poniżej minimum") }
  }

  @Test func kazdyWierszMiesciSieWPoluPrzyKazdejSzerokosci() {
    // Szerokości pola od najwęższej skorupy (360 − 2 × 14) wzwyż; folder od 3 do 60 znaków (ok. 7 pt na znak);
    // narzędzie: napis albo pigułka; przyciski: Cancel + Start / Prepare / Starting… albo Cancel + Prepare + Start.
    let buttonSets: [[CGFloat]] = [[46, 62], [46, 82], [46, 96], [46, 80, 62]]
    for width in stride(from: CGFloat(332), through: 600, by: 4) {
      for chars in [3, 6, 10, 15, 24, 40, 60] {
        let folder = CGFloat(chars) * 7 + 35
        let folderMin = CGFloat(min(chars, WidgetPlusRow.folderMinChars)) * 7 + 35
        for tool in [CGFloat(78), 112] {
          for b in buttonSets { check(width: width, folder: folder, folderMin: folderMin, tool: tool, buttons: b) }
        }
      }
    }
  }

  @Test func folderOddajeMiejscePierwszyAPotemDwaWiersze() {
    // Przypadek ze zrzutu: „modular-context”, pigułka „Claude Code”, Cancel i Prepare w polu 332 pt.
    let tool: CGFloat = 112, buttons: [CGFloat] = [46, 82]
    let fixed = WidgetPlusRow.fixed(tool: tool, buttons: buttons)
    // Mieści się w całości: folder w pełnej szerokości.
    let full = WidgetPlusRow.layout(width: fixed + 140, folder: 130, folderMin: 100, tool: tool, buttons: buttons)
    #expect(!full.twoRows && full.folderWidth == 130)
    // Brakuje 20 pt: folder skraca się w środku, przyciski bez zmian, jeden wiersz.
    let squeezed = WidgetPlusRow.layout(width: fixed + 110, folder: 130, folderMin: 100, tool: tool, buttons: buttons)
    #expect(!squeezed.twoRows && squeezed.folderWidth == 110)
    // Poniżej minimum folderu: dwa wiersze, folder znów w pełnej szerokości, jeśli mieści się obok narzędzia.
    let split = WidgetPlusRow.layout(width: 332, folder: 130, folderMin: 100, tool: tool, buttons: buttons)
    #expect(split.twoRows && split.folderWidth == 130)
    #expect(split.rowWidths(tool: tool, buttons: buttons).allSatisfy { $0 <= 332 })
  }
}
