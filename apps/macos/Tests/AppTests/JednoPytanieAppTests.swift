// Jedno pytanie o dawne prompty i bez łańcucha ekranów, przez prawdziwy kontroler okna „Get started” (`HubController`,
// okno klasyczne) z atrapą usługi `/api/onboarding`:
//   · ekran otwarty z „More” kończy się powrotem do listy: „Continue” na „Reading your sessions”, „Not now” w Learn,
//     „Skip” na ekranie Tailscale — lista, nigdy ekran innej pozycji (Tailscale czeka niezrobiony, więc dawny automat
//     kroków trafiłby właśnie tam);
//   · „Set up with Claude” bez zgody: pole „+” przewodnika wprost, bez notatek i bez odczytu; Learn nadal pyta
//     („Allow and read” to jedyne miejsce tej zgody);
//   · Learn (zgoda i udany odczyt), potem „Set up with Claude”: pole z notatkami, bez drugiego odczytu; odczyt w toku
//     notatek jeszcze nie daje;
//   · nic nie czyta dawnych promptów przed kliknięciem zgody.
// W zestawie `HubAddFolderTests` (podmienia statyczne `HubController.sources`).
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

/// Atrapa `/api/onboarding` z pamięcią stanu: bez zgody `idle`; odpowiedź `learn-read` mówi `reading`, następny odczyt
/// stanu — `read` ze zbiorem. Zapisuje operacje.
private final class Svc: DaemonPoster, @unchecked Sendable {
  var ops: [String] = []
  var phase = "idle"
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    guard path == OnboardingClient.path, let op = o["op"] as? String else {
      DispatchQueue.main.async { completion(.response(status: 404, body: Data())) }
      return
    }
    ops.append(op)
    let notes = "\"notes\":{\"vault\":\"/tmp/mo-v\",\"prompts\":\"/tmp/mo-p\"}"
    func learn() -> String {
      switch phase {
      case "reading": return "{\"phase\":\"reading\",\"consented\":true,\"reading\":{\"done\":1,\"total\":1},\(notes)}"
      case "read": return "{\"phase\":\"read\",\"consented\":true,\"collection\":{\"prompts\":1240,\"projects\":3},\(notes)}"
      default: return "{\"phase\":\"idle\",\"consented\":false,\(notes)}"
      }
    }
    var reply = "{\"ok\":false,\"error\":\"internal\"}", status = 500
    switch op {
    case "status":
      status = 200
      reply = "{\"ok\":true,\"claude\":{\"available\":true},\"learn\":\(learn())}"
    case "learn-preview":
      status = 200
      reply = "{\"ok\":true,\"empty\":false,\"sources\":[{\"id\":\"claude\",\"path\":\"~/.claude\",\"files\":1,\"bytes\":900}],\"projects\":[{\"name\":\"site\",\"path\":\"/x/site\",\"count\":9,\"privateHint\":false}]}"
    case "learn-read":
      status = 200
      phase = "reading"
      reply = "{\"ok\":true,\"learn\":\(learn())}"
      phase = "read"
    default: break
    }
    let r = reply, st = status
    DispatchQueue.main.async { completion(.response(status: st, body: Data(r.utf8))) }
  }
  var readOps: Int { ops.filter { $0 == "learn-read" }.count }
  var previewOps: Int { ops.filter { $0 == "learn-preview" }.count }
}

private final class Opened: @unchecked Sendable {
  var guides: [GuideLaunchRequest] = []
  var closes = 0
}

@MainActor private func windowController(_ svc: Svc, _ o: Opened, _ flags: Mem) -> HubController {
  var s = HubController.Sources()
  s.poster = { _ in svc }
  s.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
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
  s.obsidianFound = { true }
  s.tailscale = { .none }
  s.openPlugins = {}
  s.openURL = { _ in Issue.record("strona pobierania bez kliknięcia") }
  s.openTailscale = {}
  s.service = { _ in .running }
  s.startService = {}
  s.openSetUp = {}
  s.quitCopy = {}
  s.claudeInstalled = { true }
  s.notchReady = { true }
  s.openPlusExample = { _ in }
  s.openGuide = { o.guides.append($0) }
  s.plusBusy = { false }
  s.home = { "/tmp/mo-guide-home-not-used" }
  HubController.sources = s
  let c = HubController(start: .connect, storage: flags)
  c.port = { 1 }
  c.classic = true
  c.closeWindow = { o.closes += 1 }
  return c
}

private func settle() async { try? await Task.sleep(nanoseconds: 200_000_000) }

/// Akcje ekranu kroku (główna, drugorzędne, odnośniki).
private func actions(_ s: HubScreen?) -> [HubAction] {
  guard let s else { return [] }
  return ([s.primary].compactMap { $0 } + s.secondary + s.links).map(\.action)
}

@MainActor private func learnRow(_ c: HubController) -> FirstLaunchRow? { c.first.more.first { $0.id == HubStepID.learn.rawValue } }

extension HubAddFolderTests {
  /// Learn z „More”: zgoda, „Reading your sessions”, „Continue” → lista (nie Tailscale, który czeka niezrobiony).
  @Test func poContinueNaOdczycieListaNieTailscale() async throws {
    let svc = Svc(), o = Opened()
    let c = await MainActor.run { windowController(svc, o, Mem()) }
    await MainActor.run {
      c.show(nil)
      c.poll()
      c.performFirst(.toggleMore)
    }
    await settle()
    await MainActor.run {
      #expect(c.first.more.contains { $0.id == HubStepID.tailscale.rawValue && $0.mark == .todo }, "Tailscale czeka: dawny automat poszedłby tam")
      #expect(learnRow(c)?.opens == .hub(.goTo(.learn)), "klik w wiersz Learn pod „More” otwiera jego ekran")
      c.performFirst(.hub(.goTo(.learn)))
    }
    await settle()
    #expect(svc.readOps == 0, "otwarcie Learn niczego nie czyta")
    await MainActor.run {
      #expect(!c.listShown && actions(c.model.screen).contains(.allowRead))
      c.perform(.allowRead)
    }
    await settle()
    await MainActor.run {
      #expect(c.model.screen?.title == HubCopy.readingTitle, "\(c.model.screen?.title ?? "-")")
      #expect(actions(c.model.screen).first == .next)
      c.perform(.next)   // „Continue”
    }
    await settle()
    await MainActor.run {
      #expect(c.listShown, "po „Continue” lista „Get started”")
      #expect(c.model.selected != .tailscale)
    }

    // Tailscale z „More”: „Skip” na ekranie pozycji wraca do listy, pozycja zostaje pominięta.
    await MainActor.run {
      c.performFirst(.hub(.goTo(.tailscale)))
      #expect(!c.listShown && c.model.screen?.title == HubCopy.tailscaleTitle)
      c.perform(.skipItem(.tailscale))
      #expect(c.listShown)
      #expect(c.first.more.first { $0.id == HubStepID.tailscale.rawValue }?.mark == .skipped)
    }
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// „Not now” na ekranie zgody w Learn: lista, a pozycja mówi prawdę („Skipped…”); nic nie przeczytane.
  @Test func notNowWLearnWracaDoListy() async throws {
    let svc = Svc(), o = Opened()
    let c = await MainActor.run { windowController(svc, o, Mem()) }
    await MainActor.run { c.show(nil); c.poll(); c.performFirst(.hub(.goTo(.learn))) }
    await settle()
    await MainActor.run {
      c.perform(.notNow)
      #expect(c.listShown && c.model.selected != .tailscale)
      #expect(learnRow(c)?.text == HubCopy.learnSkippedRow)
    }
    #expect(svc.readOps == 0)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// „Set up with Claude” bez zgody: pole wprost, bez notatek i bez odczytu. Learn potem nadal pyta o zgodę.
  @Test func setUpBezZgodyPoleWprostLearnNadalPyta() async throws {
    let svc = Svc(), o = Opened()
    let c = await MainActor.run { windowController(svc, o, Mem()) }
    await MainActor.run { c.show(nil); c.poll() }
    await settle()
    await MainActor.run { c.performFirst(.meetGuide) }
    await settle()
    #expect(o.guides == [GuideLaunchRequest(home: "/tmp/mo-guide-home-not-used", notes: nil)] && o.closes == 1)
    #expect(svc.readOps == 0 && svc.previewOps == 0, "nic przed kliknięciem zgody")
    await MainActor.run {
      c.perform(.showList)
      #expect(learnRow(c)?.text != HubCopy.learnSkippedRow, "otwarcie pola to nie odmowa")
      c.performFirst(.hub(.goTo(.learn)))
    }
    await settle()
    let scr = try #require(await MainActor.run { c.model.screen })
    #expect(actions(scr).contains(.allowRead), "\(actions(scr))")
    #expect(svc.readOps == 0)
    await MainActor.run { HubController.sources = HubController.Sources() }
  }

  /// Learn (zgoda), potem „Set up with Claude”: w trakcie odczytu pole bez notatek; po udanym odczycie pole z notatkami.
  /// Odczyt rusza raz. Folder przewodnika z obu próśb: skill notatek tylko przy zgodzie.
  @Test func learnZgodaPotemSetUpZNotatkami() async throws {
    let svc = Svc(), o = Opened()
    let c = await MainActor.run { windowController(svc, o, Mem()) }
    await MainActor.run { c.show(nil); c.poll(); c.performFirst(.hub(.goTo(.learn))) }
    await settle()
    await MainActor.run { c.perform(.allowRead) }
    await settle()
    await MainActor.run {
      #expect(c.learn.status?.phase == .reading)
      c.perform(.showList)
      c.performFirst(.meetGuide)
    }
    await settle()
    let early = try #require(o.guides.last)
    #expect(early.notes == nil, "odczyt jeszcze trwa: bez notatek")
    await MainActor.run { c.poll() }
    await settle()
    await MainActor.run {
      #expect(c.learn.status?.collection?.prompts == 1_240, "Learn przeczytany")
      c.performFirst(.meetGuide)
    }
    await settle()
    let with = try #require(o.guides.last)
    #expect(o.guides.count == 2 && with.notes == NotesPaths(vault: "/tmp/mo-v", prompts: "/tmp/mo-p"))
    #expect(svc.readOps == 1 && svc.previewOps == 1, "odczyt nie rusza drugi raz")
    await MainActor.run {
      c.perform(.showList)
      #expect(learnRow(c)?.text == HubCopy.learnRead(1_240), "\(learnRow(c)?.text ?? "-")")
    }

    // Folder przewodnika z obu próśb (ta sama instalacja co po „Start” w polu, katalog tymczasowy).
    let skills = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Resources/Skills").path
    func install(_ r: GuideLaunchRequest) throws -> Bool {
      let home = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-guide-choice-\(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(atPath: home) }
      let folder = AgentGuideSkill.folder(home: home)
      let notes = r.notes.map { AgentGuideNotes(source: skills + "/modularos-notes", paths: $0, node: nil) }
      let i = try AgentGuideSkill.install(source: skills + "/modularos-guide", folder: folder, notes: notes)
      let has = FileManager.default.fileExists(atPath: folder + "/.claude/skills/\(NotesSkill.name)")
      let settings = try String(contentsOfFile: folder + "/.claude/settings.json", encoding: .utf8)
      #expect(settings == AgentGuideSkill.settingsJSON(promptsConsent: r.notes != nil))
      #expect((i.notesSkillDir != nil) == has)
      return has
    }
    #expect(try install(early) == false, "bez promptów: brak skilla notatek w folderze")
    #expect(try install(with) == true, "z promptami: skill notatek w folderze")
    await MainActor.run { HubController.sources = HubController.Sources() }
  }
}
