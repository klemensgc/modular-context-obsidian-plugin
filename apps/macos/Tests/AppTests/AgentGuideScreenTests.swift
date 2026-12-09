// Krok 3 „Start your first agent” › „Set up with Claude” przez prawdziwy kontroler okna „Get started” (`HubController`)
// z atrapą usługi (`/api/onboarding`, `/api/health`, `/api/agents?monitor=1`):
//   · kliknięcie otwiera pole „+” przewodnika wprost (bez ekranu w oknie), niczego nie czyta i nie uruchamia; to samo
//     pole w prawdziwym automacie `WidgetPlus` rusza wyłącznie po „Start” (Enter przy podstawionym tekście nic nie robi);
//   · pole zajęte albo wcięcie niegotowe: okno zostaje na liście, wiersz kroku 3 mówi, co zrobić;
//   · krok 3 jest zrobiony (i `hub.firstAgentSeen` zapisany) dopiero po odpowiedzi Claude: `modularos` z sesji
//     przewodnika albo skończona tura; sama żywa sesja tego nie daje;
//   · po 60 s od „Start” bez odpowiedzi wiersz mówi, gdzie patrzeć, a „Show Terminal” idzie drogą klika w linię wcięcia;
//     zegar liczy od chwili „Start” w sterowniku pola, więc okno otwarte po zamknięciu pokazuje zdanie od razu, a samo
//     się nie wysuwa; bez sesji w folderze przewodnika „Show Terminal” otwiera sam Terminal;
//   · zaliczony krok 3 zostawia cichy odnośnik „Set up with Claude”;
//   · menu paska „Talk to the modularOS guide…”: pole przewodnika z przygotowanym tekstem, bez uruchamiania;
//   · krok Connect otwarty na prośbę agenta pokazuje zdanie o wołającym, a zamknięcie okna zdejmuje znacznik;
//   · Learn otwarty na prośbę agenta pokazuje zdanie o wołającym tylko przy znaczniku; zamknięcie okna zdejmuje znacznik;
//   · zgoda kliknięta w Learn w trakcie rozmowy przewodnika dociera do niej (skill notatek w folderze, bez nowego
//     „Start”), wyłącznie po zgodzie i udanym odczycie;
//   · zgoda na dawne prompty ma w źródłach aplikacji dwa miejsca zapisu, oba w oknach aplikacji: przycisk „Allow and
//     read” w Learn i zgoda w Agent Gallery;
//   · w źródłach aplikacji nie ma etykiet dawnego ekranu przewodnika.
// W zestawie `HubAddFolderTests` (podmienia statyczne `HubController.sources`).
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

/// Atrapa `/api/onboarding`: zapisuje operacje; bez zgody `idle`. Status zawsze niesie `learn.notes`, jak prawdziwa
/// usługa (ścieżki są znane także przed zgodą).
private final class Onb: DaemonPoster, @unchecked Sendable {
  var ops: [String] = []
  /// Zgoda i zbiór w odpowiedzi `status` (domyślnie bez zgody i bez zbioru); nil = usługa odpowiada błędem.
  var consented = false
  var prompts: Int?
  var statusFails = false
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    guard path == OnboardingClient.path, let op = o["op"] as? String else {
      DispatchQueue.main.async { completion(.response(status: 404, body: Data())) }
      return
    }
    ops.append(op)
    var reply = "{\"ok\":false,\"error\":\"internal\"}", status = 500
    if op == "status", !statusFails {
      status = 200
      let coll = prompts.map { ",\"collection\":{\"prompts\":\($0),\"projects\":1}" } ?? ""
      reply = "{\"ok\":true,\"claude\":{\"available\":true},\"learn\":{\"phase\":\"idle\",\"consented\":\(consented)\(coll),\"notes\":{\"vault\":\"/tmp/mo-v\",\"prompts\":\"/tmp/mo-p\"}}}"
    }
    let r = reply, st = status
    DispatchQueue.main.async { completion(.response(status: st, body: Data(r.utf8))) }
  }
  var reads: Int { ops.filter { $0 == "learn-read" || $0 == "learn-preview" }.count }
}

/// Stan atrap świata poza oknem: pole „+”, licznik „Start”, zegar, sesje z `/api/agents`, skok do terminala.
private final class World: @unchecked Sendable {
  var guides: [GuideLaunchRequest] = []
  var examples = 0
  var closes = 0
  var busy = false
  var notchReady = true
  var launches = 0
  var launchedAt: Date?
  var now = Date(timeIntervalSince1970: 2_000_000)
  var lists = 0
  var switchOn = true
  var claude = true
  var terminals = 0
  /// Wiersze `agents` odpowiedzi `/api/agents?monitor=1`.
  var agents = "[]"
  var focused: [String] = []
  var shown: AgentShowRequest?
  var shownConnect: AgentShowRequest?
  var cleared: [String] = []
}

private let home = "/tmp/mo-guide-home-not-used"
private let guideFolder = AgentGuideSkill.folder(home: home)

@MainActor private func guideController(_ svc: Onb, _ w: World, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in svc }
  s.get = { _, path, done in
    let body: (Int, String)
    switch path {
    case "/api/health": body = (200, "{\"ok\":true}")
    case OnboardingSessions.path: body = (200, "{\"agents\":\(w.agents)}")
    default: body = (404, "")
    }
    DispatchQueue.main.async { done(.response(status: body.0, body: Data(body.1.utf8))) }
  }
  s.remoteOn = { false }
  s.secretsOn = { false }
  s.pluginOn = { _ in false }
  s.installer = { _ in nil }
  s.hooks = { .current }
  s.noticeNeeded = { false }
  s.acknowledgeNotice = {}
  s.chooseItem = { nil }
  s.obsidianOn = { false }
  s.obsidianVault = { nil }
  s.loadObsidianVault = {}
  s.obsidianVaultChecking = { false }
  s.observeSetup = { _ in UUID() }
  s.unobserveSetup = { _ in }
  s.obsidianFound = { false }
  s.tailscale = { .none }
  s.openPlugins = {}
  s.openURL = { _ in }
  s.openTailscale = {}
  s.service = { _ in .running }
  s.startService = { Issue.record("pomocnik ruszył z kroku 3") }
  s.openSetUp = {}
  s.quitCopy = {}
  s.claudeInstalled = { w.claude }
  s.notchReady = { w.notchReady }
  s.openPlusExample = { _ in w.examples += 1 }
  s.openGuide = { w.guides.append($0) }
  s.plusBusy = { w.busy }
  s.home = { home }
  s.guideLaunches = { w.launches }
  s.guideLaunchedAt = { w.launchedAt }
  s.agentSwitchOn = { w.switchOn }
  s.port = { 1 }
  s.showList = { w.lists += 1; return nil }
  s.openTerminal = { w.terminals += 1 }
  s.now = { w.now }
  s.focusAgent = { w.focused.append($0) }
  s.showRequest = { $0 == w.shown?.screen ? w.shown : $0 == w.shownConnect?.screen ? w.shownConnect : nil }
  s.clearShowRequest = { w.cleared.append($0) }
  HubController.sources = s
  HubController.guideWatch = GuideStartWatch()
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  c.closeWindow = { w.closes += 1 }
  return c
}

@MainActor private func reset() {
  HubController.sources = HubController.Sources()
  HubController.guideWatch = GuideStartWatch()
}

private func settle() async { try? await Task.sleep(nanoseconds: 200_000_000) }

@MainActor private func step3(_ c: HubController) -> FirstLaunchRow? { c.first.steps.first { $0.id == FirstLaunchStep.firstAgent.rawValue } }

private func row(cwd: String, used: Bool, turns: Int, id: String = "c:guide-1") -> String {
  "{\"id\":\"\(id)\",\"name\":\"Guide\",\"sessionId\":\"5a9c2e10-0000-4000-8000-000000000001\",\"cwd\":\"\(cwd)\",\"usedModularos\":\(used),\"turnsDone\":\(turns)}"
}

extension HubAddFolderTests {
  /// Krok Learn w prawdziwym kontrolerze: flaga dodatku Glauka z `sources.pluginOn(.glauka)`. Wyłączony dodatek: ani
  /// zdanie pod tytułem, ani wiersz „Sends to a model” nie mówią o Glauce; włączony: zdania ze szkicami.
  @Test func learnBezGlaukiPrzezKontroler() async throws {
    let svc = Onb(), w = World()
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run {
      c.show(nil)
      c.select(.learn)
    }
    await settle()
    let off = try #require(await MainActor.run { c.model.screen })
    #expect(off.lead == HubCopy.learnLeadNoGlauka, "\(off.allText)")
    #expect(!off.allText.contains { $0.contains("Glauka") }, "\(off.allText)")
    await MainActor.run {
      HubController.sources.pluginOn = { $0 == .glauka }
      c.select(.learn)
    }
    await settle()
    let on = try #require(await MainActor.run { c.model.screen })
    #expect(on.lead == HubCopy.learnLead)
    await MainActor.run { reset() }
  }

  /// „Set up with Claude”: okno odsuwa się i otwiera pole „+” przewodnika, bez notatek, bez odczytu i bez startu. To samo
  /// pole w automacie `WidgetPlus`: otwarcie i Enter nie dają kroku startu; daje go wyłącznie „Start”.
  @Test func setUpOtwieraPoleWprostINiczegoNieUruchamia() async throws {
    let svc = Onb(), w = World()
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run { c.show(nil); c.poll() }
    await settle()
    let b = try #require(await MainActor.run { step3(c)?.button })
    #expect(b.label == "Set up with Claude" && b.action == .meetGuide && b.enabled)
    await MainActor.run { c.performFirst(b.action) }
    await settle()
    #expect(w.guides == [GuideLaunchRequest(home: home, notes: nil)] && w.closes == 1 && w.examples == 0)
    #expect(svc.reads == 0, "odczyt dawnych promptów bez zgody w Learn")
    #expect(await MainActor.run { c.listShown })

    let req = try #require(w.guides.first)
    var p = WidgetPlus()
    let opened = p.openGuide(GuideLaunch.field(for: req))
    func starts(_ fx: [WidgetPlusEffect]) -> Int {
      fx.filter { if case .launchGuide = $0 { return true }; if case .spawn = $0 { return true }; return false }.count
    }
    #expect(starts(opened) == 0 && p.open && p.guide?.note == AgentGuideCopy.noteNew)
    #expect(starts(p.submit()) == 0, "Enter przy podstawionym tekście")
    #expect(starts(p.start()) == 1, "„Start” przygotowuje folder, dopiero potem spawn")
    await MainActor.run { reset() }
  }

  /// Pole „+” zajęte albo wcięcie niegotowe: okno nie znika, wiersz kroku 3 mówi, co zrobić; po zwolnieniu pola to samo
  /// kliknięcie otwiera pole i dopiero wtedy okno się odsuwa. Z ekranu Connect okno wraca do listy, żeby zdanie było widać.
  @Test func poleZajeteOknoZostaje() async throws {
    let svc = Onb(), w = World()
    w.busy = true
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run {
      c.show(nil)
      c.performFirst(.meetGuide)
      #expect(w.closes == 0 && w.guides.isEmpty)
      #expect(step3(c)?.text == AgentGuideCopy.plusBusy && step3(c)?.error == true)
      w.busy = false
      w.notchReady = false
      c.performFirst(.connect)
      #expect(!c.listShown)
      c.performFirst(.meetGuide)
      #expect(c.listShown && step3(c)?.text == HubCopy.notchNotReady)
      w.notchReady = true
      c.performFirst(.meetGuide)
    }
    await settle()
    #expect(w.closes == 1 && w.guides.count == 1)
    #expect(await MainActor.run { step3(c)?.error } == false)
    await MainActor.run { reset() }
  }

  /// Żywa sesja przewodnika bez skończonej tury i bez `modularos` nie zalicza kroku 3 i nie zapisuje
  /// `hub.firstAgentSeen`; skończona tura albo `modularos` z sesji przewodnika — tak.
  @Test func krok3ZaliczaDopieroOdpowiedzClaude() async throws {
    for (agents, done) in [(row(cwd: guideFolder, used: false, turns: 0), false),
                           (row(cwd: "/tmp/elsewhere", used: true, turns: 0), false),
                           (row(cwd: guideFolder, used: true, turns: 0), true),
                           (row(cwd: "/tmp/elsewhere", used: false, turns: 1), true)] {
      let svc = Onb(), w = World(), flags = Mem()
      w.agents = "[\(agents)]"
      let c = await MainActor.run { guideController(svc, w, flags) }
      await MainActor.run { c.show(nil); c.poll() }
      await settle()
      await MainActor.run {
        #expect((step3(c)?.mark == .done) == done, "\(agents)")
        #expect((flags.d[HubController.firstAgentKey] as? Bool == true) == done, "\(agents)")
        #expect(c.first.sub == (done ? "3 of 3 done." : "2 of 3 done."))
        reset()
      }
    }
  }

  /// Po „Start” w polu przewodnika: do 60 s wiersz bez zmian; potem zdanie i „Show Terminal”, które skacze do sesji
  /// przewodnika drogą klika w linię wcięcia (bez sesji: sam Terminal nie jest tu otwierany, bo atrapa podaje sesję).
  /// Odpowiedź Claude zdejmuje zdanie i zalicza krok.
  @Test func poSzescdziesieciuSekundachZdanieIShowTerminal() async throws {
    let svc = Onb(), w = World(), flags = Mem()
    w.agents = "[\(row(cwd: guideFolder, used: false, turns: 0, id: "c:guide-7"))]"
    let c = await MainActor.run { guideController(svc, w, flags) }
    await MainActor.run { c.show(nil); c.poll() }
    await settle()
    let t0 = w.now
    w.launches = 1   // „Start” w polu
    await MainActor.run { c.poll() }
    await settle()
    w.now = t0.addingTimeInterval(59)
    await MainActor.run { c.poll() }
    await settle()
    await MainActor.run {
      #expect(step3(c)?.text == HubCopy.firstAgentGuideLead && step3(c)?.button?.action == .meetGuide)
    }
    w.now = t0.addingTimeInterval(61)
    await MainActor.run { c.poll() }
    await settle()
    await MainActor.run {
      let r = step3(c)
      #expect(r?.text == "Claude hasn't answered yet. It may be waiting for you in the Terminal window: to sign in, to trust the folder or to confirm a one-time notice.")
      #expect(r?.button?.label == "Show Terminal" && r?.mark != .done)
      c.performFirst(.showTerminal)
      #expect(w.focused == ["c:guide-7"])
    }
    #expect(flags.d[HubController.firstAgentKey] == nil)
    w.agents = "[\(row(cwd: guideFolder, used: false, turns: 1, id: "c:guide-7"))]"
    await MainActor.run { c.poll() }
    await settle()
    await MainActor.run {
      #expect(step3(c)?.mark == .done && step3(c)?.button == nil)
      // Cichy odnośnik zostaje i otwiera to samo pole przewodnika.
      let l = step3(c)?.links ?? []
      #expect(l.map(\.label) == ["Set up with Claude"] && l.map(\.action) == [.meetGuide])
      c.performFirst(l[0].action)
    }
    await settle()
    #expect(w.guides.count == 1 && w.closes == 1)
    await MainActor.run { reset() }
  }

  /// „Set up with Claude”, okno się zamyka, człowiek klika „Start”, a po 61 s otwiera okno znowu: zdanie i „Show Terminal”
  /// od razu (zegar od chwili „Start” w sterowniku pola), bez czekania kolejnej minuty. Okno nie otwiera się samo. Bez sesji
  /// w folderze przewodnika „Show Terminal” otwiera sam Terminal, nie okno niezwiązanej sesji.
  @Test func zegarOdKliknieciaStartPrzyZamknietymOknie() async throws {
    let svc = Onb(), w = World()
    w.agents = "[\(row(cwd: "/tmp/elsewhere", used: false, turns: 0, id: "c:other-1"))]"
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run { c.show(nil); c.poll() }
    await settle()
    await MainActor.run { c.performFirst(.meetGuide) }
    await settle()
    #expect(w.guides.count == 1 && w.closes == 1)
    await MainActor.run { c.windowClosing(); c.stop() }
    let t0 = w.now
    w.launches = 1
    w.launchedAt = t0   // „Start” przy zamkniętym oknie
    w.now = t0.addingTimeInterval(61)
    #expect(w.lists == 0 && w.closes == 1, "okno nie wysuwa się samo")
    await MainActor.run {
      c.show(nil)
      c.poll()
      // Od razu, przed odpowiedzią usługi.
      #expect(step3(c)?.text == HubCopy.guideNoAnswer, "\(step3(c)?.text ?? "")")
      #expect(step3(c)?.button?.label == "Show Terminal")
    }
    await settle()
    await MainActor.run {
      #expect(step3(c)?.text == HubCopy.guideNoAnswer)
      c.performFirst(.showTerminal)
    }
    #expect(w.focused.isEmpty && w.terminals == 1, "\(w.focused)")
    await MainActor.run { reset() }
  }

  /// Menu paska „Talk to the modularOS guide…”: pole przewodnika z przygotowanym tekstem; niczego nie czyta i nie
  /// uruchamia, a ten sam tekst w automacie pola rusza wyłącznie po „Start”. Wyłączony przełącznik: nic. Wcięcie
  /// niegotowe: okno z listą zamiast pola.
  @Test func menuAskClaudeOtwieraPoleZTekstem() async throws {
    let svc = Onb(), w = World()
    _ = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run { HubController.askClaudeFromMenu() }
    await settle()
    let req = try #require(w.guides.first)
    #expect(w.guides.count == 1 && req.prompt == StatusMenuLayout.askClaudePrompt && req.notes == nil && req.home == home)
    #expect(StatusMenuLayout.askClaudePrompt == "/modularos-guide I want to talk to the modularOS guide.")
    #expect(svc.ops.filter { $0 == "learn-read" }.isEmpty)
    let field = GuideLaunch.field(for: req)
    #expect(field.prompt == StatusMenuLayout.askClaudePrompt)
    var p = WidgetPlus()
    func starts(_ fx: [WidgetPlusEffect]) -> Int {
      fx.filter { if case .launchGuide = $0 { return true }; if case .spawn = $0 { return true }; return false }.count
    }
    #expect(starts(p.openGuide(field)) == 0 && p.draft == StatusMenuLayout.askClaudePrompt)
    #expect(starts(p.submit()) == 0, "Enter przy podstawionym tekście")
    #expect(starts(p.start()) == 1)
    w.switchOn = false
    await MainActor.run { HubController.askClaudeFromMenu() }
    await settle()
    #expect(w.guides.count == 1 && w.lists == 0)
    w.switchOn = true
    w.notchReady = false
    await MainActor.run { HubController.askClaudeFromMenu() }
    await settle()
    #expect(w.guides.count == 1 && w.lists == 1)
    // Claude Code zniknął od budowy menu: lista z krokiem 3, bez pola i bez odczytu.
    w.notchReady = true
    w.claude = false
    let statusReads = svc.ops.filter { $0 == "status" }.count
    await MainActor.run { HubController.askClaudeFromMenu() }
    await settle()
    #expect(w.guides.count == 1 && w.lists == 2)
    #expect(svc.ops.filter { $0 == "status" }.count == statusReads)
    await MainActor.run { reset() }
  }

  /// Ścieżki notatek trafiają do pola przewodnika tylko po zgodzie w Learn i z odczytanym zbiorem, w obu drogach:
  /// krok 3 „Set up with Claude” i menu paska „Ask Claude…”. Menu czyta stan zgody świeżo przy kliknięciu: zgoda
  /// udzielona po starcie aplikacji daje notatki; nieudany odczyt daje pole bez notatek.
  @Test func notatkiWPoluTylkoPoZgodzieObieDrogi() async throws {
    let notes = NotesPaths(vault: "/tmp/mo-v", prompts: "/tmp/mo-p")
    for (consented, prompts, expected) in [(false, 5, nil), (true, 0, nil), (false, nil, nil), (true, 5, notes)]
      as [(Bool, Int?, NotesPaths?)] {
      let svc = Onb(), w = World()
      svc.consented = consented
      svc.prompts = prompts
      let c = await MainActor.run { guideController(svc, w, Mem()) }
      await MainActor.run { c.show(nil); c.poll() }
      await settle()
      await MainActor.run { c.performFirst(.meetGuide) }
      await settle()
      #expect(w.guides.count == 1 && w.guides.first?.notes == expected, "krok 3: \(consented) \(String(describing: prompts))")
      await MainActor.run { HubController.askClaudeFromMenu() }
      await settle()
      #expect(w.guides.count == 2 && w.guides.last?.notes == expected, "menu: \(consented) \(String(describing: prompts))")
      #expect(w.guides.last?.prompt == StatusMenuLayout.askClaudePrompt)
      #expect(svc.reads == 0, "otwarcie pola niczego nie czyta")
      await MainActor.run { reset() }
    }
    // Zgoda udzielona po ostatnim odczycie menu: kliknięcie czyta świeży stan.
    let svc = Onb(), w = World()
    _ = await MainActor.run { guideController(svc, w, Mem()) }
    svc.consented = true
    svc.prompts = 5
    await MainActor.run { HubController.askClaudeFromMenu() }
    await settle()
    #expect(w.guides.last?.notes == notes)
    // Usługa nie odpowiada: pole bez notatek, jak przy nieznanym stanie.
    svc.statusFails = true
    await MainActor.run { HubController.askClaudeFromMenu() }
    await settle()
    #expect(w.guides.count == 2 && w.guides.last?.notes == nil)
    await MainActor.run { reset() }
  }

  /// Zgoda kliknięta w Learn w trakcie żywej rozmowy przewodnika dociera do niej: folder przewodnika założony wcześniej
  /// bez notatek dostaje skill notatek i pomocnika w regułach przy odczycie stanu po zgodzie, bez nowego „Start”,
  /// z zachowanym hookiem strażnika. Bez zgody albo bez odczytanego zbioru nic nie trafia do folderu (linia zgody: test
  /// pada, gdy dostarczenie nie sprawdza zgody); bez folderu przewodnika nic nie powstaje; bez portu usługi (reguły bez
  /// strażnika) nic się nie zmienia. Samo dostarczenie niczego nie czyta.
  @Test func zgodaWTrakcieRozmowyDocieraDoZywegoPrzewodnika() async throws {
    let fm = FileManager.default
    let skills = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Resources/Skills").path
    func tmpHome() throws -> String {
      let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-guide-live-\(UUID().uuidString.prefix(8))")
      try fm.createDirectory(atPath: d, withIntermediateDirectories: true)
      return (d as NSString).resolvingSymlinksInPath
    }
    let g = GuideLaunch.skillSource, n = NotesTerminal.skillSource, node = NotesTerminal.node, port = GuideLaunch.hookPort
    GuideLaunch.skillSource = { skills + "/modularos-guide" }
    NotesTerminal.skillSource = { skills + "/modularos-notes" }
    NotesTerminal.node = { nil }
    GuideLaunch.hookPort = { _ in 4242 }
    defer { GuideLaunch.skillSource = g; NotesTerminal.skillSource = n; NotesTerminal.node = node; GuideLaunch.hookPort = port }

    let h = try tmpHome(); defer { try? fm.removeItem(atPath: h) }
    let folder = AgentGuideSkill.folder(home: h)
    try AgentGuideSkill.install(source: skills + "/modularos-guide", folder: folder, notes: nil, home: h, hookPort: 4242)
    let settings = (folder as NSString).appendingPathComponent(".claude/settings.json")
    let notesSkill = (NotesSkill.skillDir(vault: folder) as NSString).appendingPathComponent("SKILL.md")
    let before = try #require(fm.contents(atPath: settings))
    #expect(AgentGuideSkill.awaitsNotes(folder: folder, home: h))

    let svc = Onb(), w = World()
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run { HubController.sources.home = { h } }
    for (consented, prompts) in [(false, 5), (true, 0), (false, nil)] as [(Bool, Int?)] {
      svc.consented = consented
      svc.prompts = prompts
      await MainActor.run { c.poll() }
      await settle()
      #expect(!fm.fileExists(atPath: notesSkill), "skill notatek bez zgody: \(consented) \(String(describing: prompts))")
      #expect(fm.contents(atPath: settings) == before, "reguły zmienione bez zgody")
    }
    svc.consented = true
    svc.prompts = 5
    await MainActor.run { c.poll() }
    await settle()
    #expect(fm.fileExists(atPath: notesSkill), "zgoda nie dotarła do żywej rozmowy")
    let after = String(decoding: try #require(fm.contents(atPath: settings)), as: UTF8.self)
    #expect(after.contains(AgentGuideSkill.notesHelperRule) && after.contains(AgentGuideSkill.hookURL(port: 4242)))
    #expect(!AgentGuideSkill.foreignSettings(folder: folder, home: h), "reguły po dostarczeniu to nadal reguły przewodnika")
    #expect(!AgentGuideSkill.awaitsNotes(folder: folder, home: h))
    #expect(svc.reads == 0, "dostarczenie niczego nie czyta")
    #expect(w.guides.isEmpty, "bez nowego pola i bez nowego „Start”")

    // Bez folderu przewodnika: nic nie powstaje, także z menu paska.
    let h2 = try tmpHome(); defer { try? fm.removeItem(atPath: h2) }
    await MainActor.run { HubController.sources.home = { h2 } }
    await MainActor.run { c.poll(); HubController.askClaudeFromMenu() }
    await settle()
    #expect(!fm.fileExists(atPath: AgentGuideSkill.folder(home: h2)))

    // Bez portu usługi reguły straciłyby hook strażnika: nic się nie zmienia.
    let h3 = try tmpHome(); defer { try? fm.removeItem(atPath: h3) }
    let folder3 = AgentGuideSkill.folder(home: h3)
    try AgentGuideSkill.install(source: skills + "/modularos-guide", folder: folder3, notes: nil, home: h3, hookPort: 4242)
    GuideLaunch.hookPort = { _ in nil }
    await MainActor.run { HubController.sources.home = { h3 } }
    await MainActor.run { c.poll() }
    await settle()
    #expect(!fm.fileExists(atPath: (NotesSkill.skillDir(vault: folder3) as NSString).appendingPathComponent("SKILL.md")))
    await MainActor.run { reset() }
  }

  /// Krok Connect otwarty na prośbę agenta (`show connect`): zdanie o wołającym nad ekranem; bez znacznika bez zdania.
  /// Zamknięcie okna zdejmuje znacznik.
  @Test func connectNaProsbeAgentaZdanieIZdjecieZnacznika() async throws {
    let svc = Onb(), w = World()
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run { c.show(.connect) }
    await settle()
    #expect(await MainActor.run { c.connectAsked } == nil)
    w.shownConnect = AgentShowRequest(screen: "connect", caller: .claude)
    await MainActor.run { c.show(.connect) }
    await settle()
    #expect(await MainActor.run { c.connectAsked } == "Claude asked to show this. Only you decide here.")
    #expect(AgentOperations.screens.contains(HubController.connectScreenId))
    await MainActor.run { c.windowClosing() }
    #expect(w.cleared.contains("connect") && w.cleared.contains(LearnScreen.agentScreen))
    await MainActor.run { reset() }
  }

  /// Learn otwarty na prośbę agenta: zdanie o wołającym nad treścią, przyciski bez zmian; bez znacznika bez zdania.
  /// Zamknięcie okna zdejmuje znacznik ekranu.
  @Test func learnNaProsbeAgentaZdanieTylkoPrzyZnaczniku() async throws {
    let svc = Onb(), w = World()
    let c = await MainActor.run { guideController(svc, w, Mem()) }
    await MainActor.run { c.show(nil); c.select(.learn) }
    await settle()
    let plain = try #require(await MainActor.run { c.model.screen })
    #expect(!plain.allText.contains { $0.contains("asked to show this") })
    w.shown = AgentShowRequest(screen: LearnScreen.agentScreen, caller: .claude)
    await MainActor.run { c.select(.learn) }
    await settle()
    let shown = try #require(await MainActor.run { c.model.screen })
    #expect(shown.blocks.first == .notice("Claude asked to show this. Only you decide here.", .none), "\(shown.allText)")
    #expect(shown.primary == plain.primary)
    #expect(svc.ops.filter { $0 == "learn-read" }.isEmpty, "otwarcie na prośbę niczego nie czyta")
    await MainActor.run { c.windowClosing() }
    #expect(w.cleared == [LearnScreen.agentScreen, HubController.connectScreenId])
    await MainActor.run { reset() }
  }
}

/// Źródła aplikacji: jedno miejsce zapisu zgody na dawne prompty i brak etykiet dawnego ekranu przewodnika.
@Suite struct ZgodaPromptowZrodlaTests {
  static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources")

  /// Pliki `.swift` aplikacji z treścią bez linii komentarzy.
  static func files() throws -> [(String, String)] {
    let fm = FileManager.default
    var out: [(String, String)] = []
    let e = try #require(fm.enumerator(atPath: sources.path))
    for case let rel as String in e where rel.hasSuffix(".swift") {
      let text = try String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)
      let code = text.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
      out.append((rel, code))
    }
    return out
  }

  static func hits(_ needle: String, _ files: [(String, String)]) -> [String] {
    files.flatMap { f, code in Array(repeating: f, count: code.components(separatedBy: needle).count - 1) }
  }

  /// Zgoda (`learn-read`) ma jedną drogę: przycisk „Allow and read” w Learn (`HubButton(…, .allowRead)` w `LearnFlow`)
  /// → `HubAction.allowRead` → `apply(learn: .allowRead)` w kontrolerze → efekt `.read` → `OnboardingClient.read`.
  /// Każde inne miejsce, które składa przycisk zgody, zdarzenie zgody albo żądanie odczytu, czerwieni test.
  @Test func zgodaTylkoPrzyciskiemWLearn() throws {
    let f = try Self.files()
    #expect(Self.hits("apply(learn: .allowRead)", f) == ["moduleONE/Hub/HubController.swift"], "\(Self.hits("apply(learn: .allowRead)", f))")
    #expect(Self.hits("handle(.allowRead)", f).isEmpty, "\(Self.hits("handle(.allowRead)", f))")
    #expect(Self.hits("LearnEvent.allowRead", f).isEmpty)
    let buttons = Self.hits(", .allowRead", f)
    #expect(buttons == ["MOCore/Hub/LearnFlow.swift", "MOCore/Hub/LearnFlow.swift"], "\(buttons)")
    #expect(Self.hits("HubAction.allowRead", f).isEmpty)
    #expect(Self.hits("\"learn-read\"", f) == ["MOCore/Hub/OnboardingStatus.swift"], "\(Self.hits("\"learn-read\"", f))")
    #expect(Self.hits("client.read(", f) == ["moduleONE/Hub/HubController.swift"], "\(Self.hits("client.read(", f))")
    // Drugie, dopuszczone miejsce zapisu tej samej zgody w oknie aplikacji: Agent Gallery (`op: consent` na trasie
    // promptów Glauki). Każde nowe miejsce czerwieni test.
    let gallery = Self.hits("\"op\": \"consent\"", f)
    #expect(gallery == ["moduleONE/Glauka/GlaukaDeskWindow.swift"], "\(gallery)")
    // Przycisk zgody nigdy nie bierze klawisza ani fokusu.
    #expect(GetStartedKeys.changesMac(.hub(.allowRead)) && !GetStartedKeys.takesKeyboardFocus(.hub(.allowRead)))
  }

  @Test func bezEtykietDawnegoEkranuPrzewodnika() throws {
    let f = try Self.files()
    for gone in ["\"Your guide\"", "\"Meet your guide\"", "\"Read my past prompts and open my guide\"", "\"Open my guide without them\""] {
      #expect(Self.hits(gone, f).isEmpty, "\(gone): \(Self.hits(gone, f))")
    }
    #expect(!FileManager.default.fileExists(atPath: Self.sources.appendingPathComponent("moduleONE/Hub/AgentGuideScreenView.swift").path))
  }
}
