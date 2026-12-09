// Settings as a classic window: sidebar pages Notch to About (Superagent off the sidebar), the Notch page, the Plugins
// page from the registry, and every row action reachable
// with the mouse when keyboard hints are hidden. Actions go the real way: the row model the window draws
// (`SettingsItem.control` and `buttons`), the controller's actions, the registry in memory (never UserDefaults.standard).
import AppKit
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
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-classic-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
}

private func classicState() -> SettingsState {
  var s = SettingsState()
  s.classic = true
  s.screen = .section
  return s
}

private func button(_ it: SettingsItem, _ word: String, _ a: SettingsActions = SettingsActions()) -> SettingsButton? {
  it.buttons(a).first { $0.word == word }
}

@Suite struct SettingsClassicTests {
  // MARK: okno

  @MainActor @Test func settingsWindowIsClassicOthersStayBorderless() {
    let classic = SettingsPanelWindow.classic(size: WindowTokens.Classic.size, title: "Settings")
    #expect(classic.styleMask.contains(.titled) && classic.styleMask.contains(.closable))
    #expect(classic.isClassic)
    #expect(classic.contentRect(forFrameRect: classic.frame).size == WindowTokens.Classic.size)
    #expect(classic.titlebarAppearsTransparent, "the title bar is the same black as the page")
    let plain = SettingsPanelWindow(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    #expect(plain.styleMask == [.borderless], "Set Up and the guide keep the window without a title bar")
    #expect(!plain.isClassic)
  }

  @Test func sidebarPagesInOrder() {
    #expect(SettingsPage.sidebar == [.notch, .agents, .plugins, .general, .about])
    // Superagent and Notifications stay pages with their code, but the sidebar does not reach them.
    #expect(SettingsPage.allCases.contains(.superagent) && !SettingsPage.sidebar.contains(.superagent))
  }

  /// The classic windows take every color from the tokens: no hex, no system white, no fixed RGB in their code.
  @Test func classicWindowsHaveNoHardCodedColors() throws {
    let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
    let files = ["Settings/SettingsView.swift", "Settings/SettingsRowsView.swift", "Settings/SettingsNav.swift",
                 "Hub/HubClassicView.swift", "Hub/HubWindow.swift", "Settings/MultiplayerSettingsView.swift"]
    let banned = try NSRegularExpression(pattern: #"Color\.white|\bhex\(0x|srgbRed:|NSColor\(red:|Color\(red:"#)
    for f in files {
      let text = try String(contentsOf: src.appendingPathComponent(f), encoding: .utf8)
      let hits = banned.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
      #expect(hits == 0, "\(f): \(hits) hard-coded colors")
    }
  }

  // MARK: Notch, General, Notifications, Agents

  /// The window opens on Notch; its rows come from the real row model the window draws.
  @MainActor @Test func windowOpensOnTheNotchPageWithItsRows() throws {
    let store = tempStore()
    let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
    #expect(c.state.page == .notch)
    c.actions.selectPage(.notch)
    #expect(c.state.page == .notch && c.state.shown == [.customize])
    let items = SettingsRows.model(c.state.with(section: .customize), c.actions).items
    #expect(items.map(\.id) == ["widget", "dots", "following", "sounds", "minTurn", "banners", "away", "newProject"])
    #expect(items.first { $0.id == "following" }?.label == "pinned agents")
  }

  /// "Unpin all" stands next to the names of pinned agents and runs the same action as the menu bar.
  @Test func unpinAllWithTheMouse() throws {
    var s = classicState()
    s.page = .notch
    s.section = .customize
    s.notifications.reachable = true
    s.notifications.follow = true
    s.notifications.followNames = ["Main"]
    var cleared = 0
    var a = SettingsActions()
    a.notifications.clearFocus = { cleared += 1 }
    let pinned = try #require(SettingsRows.model(s, a).items.first { $0.id == "following" })
    #expect(pinned.help.first?.text.hasPrefix("Main.") == true)
    try #require(button(pinned, "Unpin all", a)).run()
    #expect(cleared == 1)
    s.notifications.followNames = []
    let none = try #require(SettingsRows.model(s, a).items.first { $0.id == "following" })
    #expect(button(none, "Unpin all", a) == nil)
  }

  @Test func generalNotificationsAndAgentsPages() {
    var s = classicState()
    s.section = .general
    #expect(SettingsRows.model(s, SettingsActions()).items.map(\.id) == ["login", "language", "name", "keyHints"])
    s.section = .notifications
    s.notifications.reachable = true
    let n = SettingsRows.model(s, SettingsActions())
    #expect(n.items.map(\.id) == ["banners", "away"], "sound, interrupt after and pinned agents stand on Notch")
    #expect(n.lead.first?.text == NotificationsPane.ruleIntro)
    s.section = .claude
    #expect(SettingsRows.model(s, SettingsActions()).items.map(\.id)
      == ["hooks", "agentsSwitch", "agentsTerminalApp", "agentsSetUp", "agentsChanges", "superagentFile", "yourPrompts", "learned"])
  }

  @Test func modeAndDeviceOnlyInDeviceMode() {
    var s = classicState()
    s.page = .general
    #expect(s.shown == [.general])
    s.deviceRunning = true
    #expect(s.shown == [.general, .module])
  }

  // MARK: Plugins

  @Test func pluginsPageListsTheRegistryAndSwitchesAtOnce() throws {
    var s = classicState()
    s.page = .plugins
    s.section = .plugins
    var set: [(PluginID, Bool)] = []
    var a = SettingsActions()
    a.setPlugin = { set.append(($0, $1)) }
    let items = SettingsRows.model(s, a).items
    #expect(items.map(\.id) == ["plugin:multiplayer", "plugin:otherMacs", "plugin:codex", "plugin:phone", "plugin:voice",
                                 "plugin:dictation", "plugin:gallery", "plugin:obsidian", "plugin:secrets", "plugin:glauka"])
    // The row of a plugin that is not available is greyed out and its switch does nothing.
    s.pluginAvailable[.codex] = false
    let other = try #require(SettingsRows.model(s, a).items.first { $0.id == "plugin:codex" })
    #expect(!other.enabled)
    other.space(a)
    #expect(set.isEmpty)
    // One click on the switch saves.
    let secrets = try #require(items.first { $0.id == "plugin:secrets" })
    #expect(secrets.control == .toggle(false))
    secrets.set?(true)
    #expect(set.count == 1 && set[0].0 == .secrets && set[0].1)
    // Other Macs is a real switch: one click turns the signs of your Macs off.
    s.plugins[.otherMacs] = true
    let macs = try #require(SettingsRows.model(s, a).items.first { $0.id == "plugin:otherMacs" })
    #expect(macs.enabled && macs.control == .toggle(true))
    macs.set?(false)
    #expect(set.count == 2 && set[1].0 == .otherMacs && !set[1].1)
  }

  @MainActor @Test func controllerWritesThePluginToTheRegistry() {
    let mem = MemFlags()
    let store = tempStore()
    let reg = Plugins(storage: mem, widget: store)
    let c = SettingsController(store: store, plugins: reg)
    #expect(c.state.plugins[.secrets] == false)
    c.actions.setPlugin(.secrets, true)
    #expect(reg.isOn(.secrets))
    #expect(c.state.plugins[.secrets] == true)
    c.actions.setPlugin(.glauka, true)
    #expect(store.value.glaukaCharacter, "Glauka goes to the same settings file the window watches")
    #expect(c.state.plugins[.glauka] == true)
  }

  @MainActor @Test func enabledPluginOpensItsSettingsAndComesBack() throws {
    let mem = MemFlags()
    let store = tempStore()
    let reg = Plugins(storage: mem, widget: store)
    reg.set(.voice, true)
    let c = SettingsController(store: store, plugins: reg)
    c.actions.selectPage(.plugins)
    let voice = try #require(SettingsRows.model(c.state, c.actions).items.first { $0.id == "plugin:voice" })
    try #require(button(voice, "Settings", c.actions)).run()
    #expect(c.state.page == .plugins && c.state.pluginDetail == .voice)
    #expect(c.state.shown == [.voice])
    c.actions.openPlugin(nil)
    #expect(c.state.pluginDetail == nil && c.state.shown == [.plugins])
    // A plugin that is off has no Settings button.
    let phone = try #require(SettingsRows.model(c.state, c.actions).items.first { $0.id == "plugin:phone" })
    #expect(button(phone, "Settings", c.actions) == nil)
  }

  @MainActor @Test func sectionOfAPluginThatIsOffOpensThePluginList() {
    let store = tempStore()
    let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
    c.actions.select(.voice)
    #expect(c.state.page == .plugins && c.state.pluginDetail == nil && c.state.shown == [.plugins])
  }

  @Test func multiplayerIsNotOnTheAgentsPage() {
    var s = classicState()
    s.multiplayerFlag = true
    s.plugins = [.multiplayer: true, .glauka: true]
    s.page = .agents
    #expect(!s.shown.contains(.multiplayer))
    #expect(SettingsState.place(.multiplayer) == (.plugins, .multiplayer))
  }

  // MARK: Agents › Models › calls

  /// The calls screen opened with a click has a way back with the mouse (the `‹ Models` button runs the same action)
  /// and does not stay behind another sidebar page.
  @MainActor @Test func modelsCallsScreenComesBackWithTheMouseAndWithThePage() {
    let store = tempStore()
    let reg = Plugins(storage: MemFlags(), widget: store)
    reg.set(.glauka, true)
    let c = SettingsController(store: store, plugins: reg)
    let snapshot: [String: Any] = [
      "ok": true, "claude": true,
      "models": ["conversation": ["model": "sonnet", "effort": "medium"], "reading": ["model": "sonnet", "effort": "low"]],
      "rejected": ["conversation": false, "reading": false],
      "calls": ["hour": 3, "limit": 60, "day": 12, "dayLimit": 800, "categories": ["talk": 2, "card": 10]]]
    let data = (try? JSONSerialization.data(withJSONObject: snapshot)) ?? Data()
    c.poster = { path, _, done in done(path == "/api/glauka/models" ? 200 : 404, data) }
    c.actions.selectPage(.agents)
    #expect(c.state.models.snapshot?.calls != nil)
    c.actions.models.tapRow(ModelsPane.Row.callsToday.rawValue)
    #expect(c.state.models.screen == .calls)
    // `‹ Models`
    c.actions.models.key(.escape, false)
    #expect(c.state.models.screen == .section)

    c.actions.models.tapRow(ModelsPane.Row.callsToday.rawValue)
    #expect(c.state.models.screen == .calls)
    c.actions.selectPage(.plugins)
    c.actions.selectPage(.agents)
    #expect(c.state.models.screen == .section)
  }

  // MARK: Plugins › Multiplayer bez nagłówka z esc

  /// The classic window has no header with a clickable `esc`, so the way back stays in the key line as a button.
  @Test func classicMultiplayerKeepsTheWayBackAsAButton() {
    let keys = [MPKey(.enter, "↵", "send", .sendQuestion), MPKey(.esc, "esc", "back", .leavePerson), MPKey(.esc, "esc", "", .cancel)]
    let classic = MultiplayerSettingsView.shown(keys, part: .keys, header: false)
    #expect(classic.contains { $0.stroke == .esc && $0.action == .leavePerson })
    #expect(classic.count == keys.count)
    let column = MultiplayerSettingsView.shown(keys, part: .keys, header: true)
    #expect(!column.contains { $0.stroke == .esc }, "the column window has esc in its header")
  }

  // MARK: Plugins › Codex

  /// Codex switched off in Plugins (the controller's real route, even with Codex on this Mac): a Codex row does not
  /// reach the widget model or the menu bar. Switched on, it does.
  @MainActor @Test func codexOffInPluginsHidesCodexRowsFromWidgetAndMenu() throws {
    let mem = MemFlags()
    let store = tempStore()
    let reg = Plugins(storage: mem, widget: store, codexDetected: { true })
    let c = SettingsController(store: store, plugins: reg)
    var wired: [PluginID] = []
    c.pluginWiring = { wired.append($0) }
    let json = """
    {"now": 1, "watched": ["cx1"], "alarms": [{"id": "cx1", "kind": "needs", "at": 1}], "agents": [
      {"id": "cl1", "name": "Main", "group": "needs", "provider": "claude"},
      {"id": "cx1", "name": "Codex task", "group": "needs", "provider": "codex"}],
     "mine": {"visible": ["cl1", "cx1"], "others": [], "othersWaiting": []}}
    """
    let snap = try AgentsSnapshot.decode(Data(json.utf8))

    c.actions.setPlugin(.codex, false)
    #expect(wired == [.codex])
    #expect(!Plugins.codexOn(storage: mem), "an explicit choice wins over detection")
    let off = snap.withPlugins(codex: Plugins.codexOn(storage: mem))
    #expect(WidgetModel(snapshot: off).rows["cx1"] == nil)
    #expect(WidgetModel(snapshot: off).rows["cl1"] != nil)
    #expect(!MenuAgents.from(off).waiting.contains { $0.id == "cx1" })
    #expect(off.alarms.isEmpty && off.watched.isEmpty)

    c.actions.setPlugin(.codex, true)
    let on = snap.withPlugins(codex: Plugins.codexOn(storage: mem))
    #expect(WidgetModel(snapshot: on).rows["cx1"] != nil)
    #expect(MenuAgents.from(on).waiting.contains { $0.id == "cx1" })
  }

  // MARK: mysz bez legendy klawiszy

  @Test func saveNameWithTheMouse() throws {
    var s = classicState()
    s.section = .general
    var saved: [String] = []
    var a = SettingsActions()
    a.setOwnerName = { v, done in saved.append(v); done(.saved(v)) }
    let name = try #require(SettingsRows.model(s, a).items.first { $0.id == "name" })
    guard case .field(secret: false, _) = name.control else { Issue.record("no field: \(name.control)"); return }
    // The field's Save button runs `commit` with the typed text.
    var result: SettingsSaveResult?
    name.commit?("Nora") { result = $0 }
    #expect(result == .saved("Nora"))
    #expect(saved == ["Nora"])
  }

  @Test func removeTheVoiceKeyWithTheMouse() throws {
    var s = classicState()
    s.section = .voice
    s.widget.replyVoice = .cloud
    s.voiceKey = VoiceKeyPane(cloudVoice: true, key: .stored(masked: "sk_…••••", superagent: false))
    var removed = 0
    var a = SettingsActions()
    a.voiceKey.remove = { removed += 1 }
    let key = try #require(SettingsRows.model(s, a).items.first { $0.id == "key" })
    try #require(button(key, "Remove", a)).run()
    #expect(removed == 1)
  }

  @Test func revokeADeviceAndCopyTheCommandWithTheMouse() throws {
    var r = RemoteRecord.fresh(macName: "Test Mac")
    r.enabled = true
    let jwk = RemoteJWK(x: "AAAA", y: "BBBB")
    r.devices = [RemoteDevice(id: "dev_00000000000000aa", name: "Test phone", kind: "iphone", signPub: jwk, ecdhPub: jwk,
                              createdAt: 0, approvedVia: "password", lastSeenAt: 0, seq: 1, validAfter: 0, revokedAt: nil)]
    var s = classicState()
    s.section = .remote
    s.remote = RemotePaneInput(vault: .record(r), now: 1_000)
    var revoked: [String] = []
    var copied: [String] = []
    var a = SettingsActions()
    a.remote.revoke = { revoked.append($0) }
    a.remote.copy = { copied.append($0) }
    let items = SettingsRows.model(s, a).items
    let device = try #require(items.first { $0.id == "device:dev_00000000000000aa" })
    try #require(button(device, "Revoke", a)).run()
    #expect(revoked == ["dev_00000000000000aa"])
    let command = try #require(items.first { $0.id == "command" })
    #expect(command.control == .none, "the raw command stands in the row: \(command.control)")
    try #require(button(command, "Copy command", a)).run()
    #expect(copied.count == 1 && copied[0].contains("tailscale serve"))
    // The way to close the door again: a quiet button that copies the command, never the raw value on screen.
    let close = try #require(button(command, "Copy command to close", a))
    #expect(close.role == .quiet)
    close.run()
    #expect(copied.count == 2 && copied[1].hasSuffix("serve --https=443 off"), "\(copied)")
    #expect(!command.help.contains { $0.text.contains("serve") }, "\(command.help.map(\.text))")
  }

  // MARK: zaufanie

  /// Turning off "private network only" lowers protection: the switch shows the state, but a click on it never turns
  /// it off; only the separate "Turn off" button does, with the effect in the row's description.
  @Test func privateNetworkOnlySwitchShowsTheStateButOnlyTheButtonTurnsItOff() throws {
    var r = RemoteRecord.fresh(macName: "Test Mac")
    r.enabled = true
    r.tailnetOnly = true
    var s = classicState()
    s.section = .remote
    s.remote = RemotePaneInput(vault: .record(r), now: 0)
    var tailnet: [Bool] = []
    var notes: [String?] = []
    var a = SettingsActions()
    a.remote.setTailnetOnly = { tailnet.append($0) }
    a.nav = { if case let .note(n) = $0 { notes.append(n) } }
    let it = try #require(SettingsRows.model(s, a).items.first { $0.id == "tailnet" })
    #expect(it.control == .toggle(true))
    #expect(it.help.contains { $0.text == SettingsRows.tailnetOffEffect })
    // The switch's binding (SettingsClassicRow) calls `set` with the new value.
    it.set?(false)
    #expect(tailnet.isEmpty, "a click on the switch lowered protection")
    #expect(notes == [SettingsRows.tailnetOffHint])
    try #require(button(it, "Turn off", a)).run()
    #expect(tailnet == [false])
  }

  /// With protection off the switch turns it back on at once (raising protection needs no question).
  @Test func privateNetworkOnlySwitchTurnsItBackOn() throws {
    var r = RemoteRecord.fresh(macName: "Test Mac")
    r.enabled = true
    r.tailnetOnly = false
    var s = classicState()
    s.section = .remote
    s.remote = RemotePaneInput(vault: .record(r), now: 0)
    var tailnet: [Bool] = []
    var a = SettingsActions()
    a.remote.setTailnetOnly = { tailnet.append($0) }
    let it = try #require(SettingsRows.model(s, a).items.first { $0.id == "tailnet" })
    #expect(it.control == .toggle(false) && button(it, "Turn off", a) == nil)
    it.set?(true)
    #expect(tailnet == [true])
  }

  /// A waiting phone is allowed only when the words to compare stand in the row; without them there is no Allow button.
  @Test func allowNeedsTheWordsInTheRow() throws {
    var it = SettingsItem("pending:x", "phone", .action)
    it.trust = SettingsAct("allow") {}
    it.trustWords = "apple river"
    it.help = [AboutHelpLine("Open this on your phone.")]
    #expect(button(it, "Allow") == nil)
    it.help.append(AboutHelpLine("words  apple river"))
    #expect(button(it, "Allow") != nil)
  }

  /// A phone waiting to sign in: the code to compare stands in full in the row, Allow and Deny are one click each,
  /// and the sign-in lock lifts with one click on Unlock, with its effect in the description.
  @Test func waitingPhoneShowsTheCodeAndLockedSignInUnlocksWithTheMouse() throws {
    var r = RemoteRecord.fresh(macName: "Test Mac")
    r.enabled = true
    r.account.lock = RemoteLock(at: 1, reason: "too-many-failures")
    let jwk = RemoteJWK(x: "AAAA", y: "BBBB")
    let p = RemotePending(id: "pend_1", device: RemotePendingDevice(id: "dev_00000000000000bb", name: "Test tablet", kind: "ipad",
                                                                    signPub: jwk, ecdhPub: jwk),
                          words: "amber · fox · 42", via: "password", createdAt: 0, expiresAt: 100_000)
    var s = classicState()
    s.section = .remote
    s.remote = RemotePaneInput(vault: .record(r), pending: [p], now: 1_000)
    var calls: [String] = []
    var a = SettingsActions()
    a.remote.allow = { calls.append("allow \($0)") }
    a.remote.deny = { calls.append("deny \($0)") }
    a.remote.unlock = { calls.append("unlock") }
    let items = SettingsRows.model(s, a).items
    let waiting = try #require(items.first { $0.id == "pending:pend_1" })
    #expect(waiting.help.first?.text == "Code to compare  amber · fox · 42", "\(waiting.help.map(\.text))")
    try #require(button(waiting, "Allow", a)).run()
    try #require(button(waiting, "Deny", a)).run()
    let lock = try #require(items.first { $0.id == "lock" })
    #expect(lock.help.contains { $0.text == SettingsRows.unlockEffect })
    try #require(button(lock, "Unlock", a)).run()
    #expect(calls == ["allow pend_1", "deny pend_1", "unlock"])
  }

  // MARK: legenda klawiszy

  @Test func keyLineWithoutHintsKeepsActionsAsWords() {
    let keys = [GlaukaSurface.Key("↑↓", "row"), GlaukaSurface.Key("⌘⌫", "remove"), GlaukaSurface.Key("⌘C", "copy"),
                GlaukaSurface.Key("esc", "")]
    let words = SurfaceKeyLine.wordsOnly(keys)
    #expect(words.map(\.word) == ["remove", "copy"])
    // The key stays: the click route recognizes the action by it.
    #expect(words.map(\.key) == ["⌘⌫", "⌘C"])
  }

  // MARK: wybór podnoszący zaufanie

  /// The menu of a choice never offers an option that raises trust: only its own button (`trust`) sets it. When the
  /// option is already selected it stays visible as the current value.
  @Test func choiceMenuLeavesOutOptionsThatNeedTrust() throws {
    var chosen: [String] = []
    let opts = [SettingsOption(id: "private", word: "private network only"),
                SettingsOption(id: "any", word: "any network", needsTrust: true)]
    var it = SettingsRows.choice("network", "network", opts, selected: "private", help: []) { chosen.append($0) }
    it.trust = SettingsAct("any network") { chosen.append("any") }
    guard case let .menu(shown, selected) = it.control else { Issue.record("not a menu"); return }
    #expect(shown.map(\.id) == ["private"])
    #expect(selected == "private")
    // Space and arrows skip it too.
    it.space(SettingsActions())
    it.step(-1)
    #expect(chosen.isEmpty)
    // Its own button does set it.
    try #require(button(it, "Any network")).run()
    #expect(chosen == ["any"])

    let on = SettingsRows.choice("network", "network", opts, selected: "any", help: []) { _ in }
    guard case let .menu(shownOn, _) = on.control else { Issue.record("not a menu"); return }
    #expect(shownOn.map(\.id) == ["private", "any"])
  }
}
