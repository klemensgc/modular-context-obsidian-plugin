// Settings after the owner's look: no Notifications page (its rows on Notch, the rule sentences gone), no
// "Approve file reads automatically" row on Agents, "Your prompts" and "What I learned about you" with Open, and the
// word "superagent" instead of the persona's name in every text of the window. Actions go the real way: the row model
// the window draws, the controller's actions, a stand-in service that records every request.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemFlags: FlagStorage {
  /// Multiplayer is on by default; these tests keep it off so the window never builds the app's Multiplayer panel,
  /// which reads the real keychain.
  var d: [String: Any] = ["experimental.multiplayer": false]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private func tempStore() -> WidgetSettingsStore {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-poprawki-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
}

private func classicState(_ page: SettingsPage) -> SettingsState {
  var s = SettingsState()
  s.classic = true
  s.screen = .section
  s.page = page
  return s
}

/// Usługa na niby: zapisuje ciała żądań, odpowiada stanem nauki.
private final class RecordingPoster: DaemonPoster, @unchecked Sendable {
  let lock = NSLock()
  private var _bodies: [String] = []
  var bodies: [String] { lock.lock(); defer { lock.unlock() }; return _bodies }
  let reply: Data
  init(learn: [String: Any]) {
    reply = try! JSONSerialization.data(withJSONObject: ["ok": true, "learn": learn, "claude": ["available": true]])
  }
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    lock.lock(); _bodies.append(path + " " + (String(data: body, encoding: .utf8) ?? "")); lock.unlock()
    completion(.response(status: 200, body: reply))
  }
}

private final class Opened { var targets: [AgentsLearnPane.Target] = [] }

// MARK: pasek boczny i strona Notch

@Test func sidebarHasFivePagesWithoutNotifications() {
  #expect(SettingsPage.sidebar == [.notch, .agents, .plugins, .general, .about])
  // The page and its code stay; entering it from outside lands on Notch.
  #expect(SettingsPage.allCases.contains(.notifications))
  #expect(SettingsState.place(.notifications).page == .notch)
}

@Test func bannersAndWelcomeBackSummaryWorkFromTheNotchPage() throws {
  var s = classicState(.notch)
  s.section = .customize
  s.notifications.reachable = true
  var banners: [Bool] = []
  var away: [Int] = []
  var a = SettingsActions()
  a.notifications.setBanners = { banners.append($0) }
  a.notifications.setAway = { away.append($0) }
  let m = SettingsRows.model(s, a)
  let b = try #require(m.items.first { $0.id == "banners" })
  #expect(b.label == "banners")
  #expect(b.help.map(\.text) == [NotificationsPane.bannersNotch])
  b.set?(!b.on)
  #expect(banners == [!NotificationRules.defaults.banners])
  let w = try #require(m.items.first { $0.id == "away" })
  guard case let .menu(opts, _) = w.control else { Issue.record("no menu: \(w.control)"); return }
  let pick = try #require(opts.last)
  w.choose?(pick.id)
  #expect(away == [Int(pick.id)])
  // The rule with numbered conditions is not shown anywhere, and the descriptions do not say "follow".
  let texts = (m.lead + m.notes + m.items.flatMap(\.help)).map(\.text)
  for t in texts {
    #expect(!t.contains(NotificationsPane.ruleIntro) && !t.contains("You follow it") && !t.contains(NotificationsPane.ruleOutro))
  }
  #expect(!(b.help + w.help).map(\.text).joined().lowercased().contains("follow"))
  // A failed save says so under the row, as before.
  s.notifications.failed = "banners"
  let failed = try #require(SettingsRows.model(s, a).items.first { $0.id == "banners" })
  #expect(failed.help.last?.text == NotificationsPane.saveFailed)
}

@MainActor @Test func notificationsSectionFromOutsideOpensTheNotchPage() {
  let store = tempStore()
  let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
  c.actions.select(.notifications)
  #expect(c.state.page == .notch && c.state.shown == [.customize])
}

// MARK: Agents

@Test func agentsPageHasNoAutoApproveRowAndHasPromptsAndLearned() {
  var s = classicState(.agents)
  s.section = .claude
  let ids = SettingsRows.model(s, SettingsActions()).items.map(\.id)
  #expect(ids == ["hooks", "agentsSwitch", "agentsTerminalApp", "agentsSetUp", "agentsChanges", "superagentFile", "yourPrompts", "learned"])
  #expect(!ids.contains(AutoApproveReadsRow.id))
}

@Test func openGoesToGetStartedUntilLearningHappened() throws {
  let opened = Opened()
  var a = SettingsActions()
  a.openLearn = { opened.targets.append($0) }
  var s = classicState(.agents)
  s.section = .claude
  func open(_ id: String) throws {
    let it = try #require(SettingsRows.model(s, a).items.first { $0.id == id })
    try #require(it.buttons(a).first { $0.word == "Open" }).run()
  }
  // Nothing known yet.
  try open("yourPrompts"); try open("learned")
  #expect(opened.targets == [.getStarted, .getStarted])
  // Prompts read, notes not built yet.
  var read = LearnStatus(phase: .read, consented: true)
  read.collection = .init(prompts: 1284, projects: 3, from: nil, to: nil, skippedFiles: 0)
  s.learn = read
  let p = try #require(SettingsRows.model(s, a).items.first { $0.id == "yourPrompts" })
  #expect(p.help.first?.text == "1284 past prompts from 3 projects, read on this Mac.")
  try open("yourPrompts"); try open("learned")
  #expect(opened.targets.suffix(2) == [.prompts, .getStarted])
  // Learned: the vault.
  var done = read
  done.phase = .learned
  done.vault = .init(exists: true, topics: 4, preferences: 1, decisions: 2, builtAt: nil, pending: false)
  s.learn = done
  try open("learned")
  #expect(opened.targets.last == .vault)
}

/// The Agents page asks the service only for `status` (no read, no preview), then Open goes to the existing screen.
@MainActor @Test func agentsPageReadsOnlyTheStatusAndOpensTheExistingScreen() async throws {
  let store = tempStore()
  let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
  let poster = RecordingPoster(learn: ["phase": "learned", "consented": true,
                                       "learned": ["prompts": 12, "projects": 1, "seen": true],
                                       "vault": ["exists": true, "topics": 2, "preferences": 0, "decisions": 1]])
  c.learnPoster = { _ in poster }
  let opened = Opened()
  c.openLearnTarget = { opened.targets.append($0) }
  c.actions.selectPage(.agents)
  for _ in 0..<100 where c.state.learn == nil { try await Task.sleep(nanoseconds: 10_000_000) }
  #expect(c.state.learn?.phase == .learned)
  #expect(!poster.bodies.isEmpty)
  #expect(poster.bodies.allSatisfy { $0 == OnboardingClient.path + #" {"op":"status"}"# }, "\(poster.bodies)")
  let rows = SettingsRows.model(c.state.with(section: .claude), c.actions).items
  let learned = try #require(rows.first { $0.id == "learned" })
  #expect(learned.help.first?.text == "Notes on 2 topics, 0 preferences and 1 decision.")
  try #require(learned.buttons(c.actions).first { $0.word == "Open" }).run()
  #expect(opened.targets == [.vault])
}

// MARK: superagent zamiast imienia persony

@Test func settingsWindowSaysSuperagentNotThePersonaName() {
  var s = classicState(.notch)
  s.plugins = Dictionary(uniqueKeysWithValues: PluginID.allCases.map { ($0, true) })
  s.pluginAvailable = Dictionary(uniqueKeysWithValues: PluginID.allCases.map { ($0, true) })
  s.remoteFlag = true
  s.multiplayerFlag = true
  s.glauka = true
  s.journal = true
  s.glaukaNeedsClaude = true
  s.superagent.available = true
  s.superagent.settings = SuperagentSettings.decode(Data(#"{"mode":"prepare","kronikaEnabled":true}"#.utf8))
  s.widget.glaukaCharacter = true
  s.widget.replyVoice = .cloud
  s.voiceText = "Speech on this Mac."
  var texts: [String] = []
  func collect(_ st: SettingsState, _ sec: SettingsSection) {
    texts.append(SettingsWording.title(sec.title))
    let m = SettingsRows.model(st.with(section: sec), SettingsActions())
    texts += (m.lead + m.notes).map(\.text)
    for it in m.items {
      // The Glauka plugin keeps its own name in the Plugins list: the superagent works without it.
      if it.id == SettingsRows.glaukaPluginRow { #expect(it.label == "Glauka") } else { texts.append(it.label) }
      texts += [it.value] + it.help.map(\.text) + it.buttons(SettingsActions()).map(\.word)
      if case let .choice(o, _) = it.kind { texts += o.map(\.word) }
    }
  }
  for page in SettingsPage.allCases {
    var st = s
    st.page = page
    texts.append(page.title)
    for sec in st.shown { collect(st, sec) }
  }
  for p in PluginID.allCases where !SettingsState.detailSections(p).isEmpty {
    var st = s
    st.page = .plugins
    st.pluginDetail = p
    texts.append(SettingsWording.title(Plugins.info(p).title))
    for sec in st.shown { collect(st, sec) }
  }
  // Models (shown with the superagent's plugin): every line, help and notice.
  var models = ModelsPane(snapshot: ModelsSnapshot(conversation: ModelsPane.defaultConversation, reading: ModelsPane.defaultReading,
                                                   rejectedConversation: true,
                                                   calls: ModelsCalls(hour: 60, limit: 60, day: 700, dayLimit: 800, categories: [:],
                                                                      readingBlocked: "day", readingResumesAt: nil)))
  for i in 0..<ModelsPane.Row.allCases.count {
    _ = models.tapRow(i)
    if let h = models.help { texts.append(h.text) }
    _ = models.key(.escape)
  }
  models.saved(nil, ok: false)
  texts += [models.failure ?? "", models.limitNotice ?? ""] + ModelsPane.categories.map(\.help)
  texts += AboutPane.classic(AboutPaneInput(version: "1", update: nil, telemetry: TelemetryAboutInput(status: nil, vault: .none)))
    .rows.flatMap { [$0.title] + $0.help.map(\.text) }
  for t in texts { #expect(!t.contains("Glauka"), "\(t)") }
  #expect(texts.contains("Superagent"), "the plugin row and its settings say Superagent")
  #expect(texts.contains { $0.hasPrefix("The superagent uses it when it talks to you") })
}

@Test func wordingKeepsSentencesReadable() {
  #expect(SettingsWording.title("Glauka") == "Superagent")
  #expect(SettingsWording.title("Glauka's voice") == "Superagent's voice")
  #expect(SettingsWording.sentence("Glauka reads her answers aloud. A click stops her.")
            == "The superagent reads its answers aloud. A click stops it.")
  #expect(SettingsWording.sentence("Glauka can speak. She never sees the key.") == "The superagent can speak. It never sees the key.")
  #expect(SettingsWording.sentence("Nora asks you.") == "Nora asks you.")
}

// MARK: Models na stronie Agents

/// Models in the classic window are rows with menus: picking a value sends the same change to the service as the
/// column did, and "Details" opens the calls screen.
@MainActor @Test func modelsRowsChangeTheModelWithTheMouse() throws {
  let store = tempStore()
  let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
  var posts: [(String, String)] = []
  let snapshot = #"{"models":{"conversation":{"model":"sonnet","effort":"medium"},"reading":{"model":"sonnet","effort":"low"}},"calls":{"hour":3,"limit":60,"day":40,"dayLimit":800,"categories":{"talk":2}},"claude":true}"#
  c.poster = { path, body, done in posts.append((path, String(data: body, encoding: .utf8) ?? "")); done(200, Data(snapshot.utf8)) }
  c.actions.setPlugin(.glauka, true)
  c.actions.selectPage(.agents)
  #expect(c.state.shown.contains(.models))
  let rows = SettingsRows.model(c.state.with(section: .models), c.actions).items
  #expect(rows.map(\.id) == ["models:0", "models:1", "models:2", "models:3", "models:calls"])
  let model = try #require(rows.first)
  guard case let .menu(opts, sel) = model.control else { Issue.record("no menu: \(model.control)"); return }
  #expect(sel == "sonnet" && opts.map(\.id) == ModelsPane.models)
  model.choose?("opus")
  let set = try #require(posts.last { $0.1.contains("\"op\":\"set\"") })
  #expect(set.0 == "/api/glauka/models" && set.1.contains("\"conversation\"") && set.1.contains("opus"))
  let calls = try #require(SettingsRows.model(c.state.with(section: .models), c.actions).items.last)
  try #require(calls.buttons(c.actions).first { $0.word == "Details" }).run()
  #expect(c.state.models.screen == .calls)
  #expect(SettingsRows.model(c.state.with(section: .models), c.actions).items.first?.id == "calls:talk")
}
