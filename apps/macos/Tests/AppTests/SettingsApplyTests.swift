// Zmiany ustawień poza oknem (`SettingsApply`): okno woła każdą funkcję i nie ma własnej kopii zapisu, zmiana
// z zewnątrz pokazuje się w otwartym oknie, język przełącza aplikację bez okna, ukrycie Glauki przestawia okna,
// wiersz „speech model” w Plugins › Voice w czterech stanach i notka mikrofonu przy wcięciu. Usługa na niby (zapis
// żądań), pobranie modelu na niby; nic nie idzie na porty aplikacji.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemFlags: FlagStorage {
  /// Multiplayer off: okno nie buduje panelu Multiplayera (czyta pęk kluczy).
  var d: [String: Any] = ["experimental.multiplayer": false]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private func tempStore() -> WidgetSettingsStore {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-apply-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
}

private func source(_ path: String) throws -> String {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")
  return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}

/// Usługa na niby: zapisuje ścieżki i ciała, odpowiada podanym statusem i ciałem.
private final class FakeService {
  var posts: [(path: String, body: String)] = []
  var status: Int? = 200
  var answer: (String) -> Data = { _ in Data("{}".utf8) }
  func install(_ a: SettingsApply) {
    a.poster = { [unowned self] path, body, done in
      self.posts.append((path, String(data: body, encoding: .utf8) ?? ""))
      done(self.status, self.answer(path))
    }
  }
}

private func controller() -> (SettingsController, FakeService) {
  let store = tempStore()
  let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
  c.pluginWiring = { _ in }
  let svc = FakeService()
  svc.install(c.apply)
  return (c, svc)
}

@Suite struct SettingsApplyTests {
  // MARK: okno woła SettingsApply

  /// Każda funkcja `SettingsApply` ma wołającego w oknie, a okno nie zapisuje niczego samo.
  @Test func windowCallsEveryApplyFunctionAndKeepsNoCopyOfTheWrites() throws {
    let apply = try source("Settings/SettingsApply.swift")
    let window = try source("Settings/SettingsWindow.swift")
    let re = try NSRegularExpression(pattern: #"^  func (\w+)\("#, options: [.anchorsMatchLines])
    let names = re.matches(in: apply, range: NSRange(apply.startIndex..., in: apply)).compactMap {
      Range($0.range(at: 1), in: apply).map { String(apply[$0]) }
    }
    #expect(names.count >= 40, "\(names)")
    for n in names {
      #expect(window.contains("apply.\(n)(") || window.contains("apply.\(n) {"), "okno nie woła SettingsApply.\(n)")
    }
    for own in ["store.update", "plugins.set(", "LocalHTTP.shared.request", "GlaukaShareGuard", "L10n.language =",
                "BoardWebConfig.setLanguage", "SettingsPatch.glauka(on)", "SettingsPatch.language(", "SettingsPatch.ownerName(", "AppModeWiring.shared.set", "GitUpdater.shared.checkNow",
                "setByGesture", "GlaukaDeskPrefs.shared.neverSendImages =", "Permissions.shared.setLoginItem",
                "VoiceAssets.shared.install", "StatusMenu.shared.unfollowAll", "StatusMenu.shared.setFocus",
                "client?.resetInstallId", "GlaukaJournalSetting.body(", "CustomizePane.dotsPatch(", "Patch(ms)", "Patch(on)",
                "autoApproveReadsBody(", "\"/api/glauka/models\", body"] {
      #expect(!window.contains(own), "okno ma własny zapis: \(own)")
    }
    // Okno aplikacji pracuje na wspólnym wykonawcy.
    #expect(window.contains("store === WidgetSettingsStore.app && plugins == nil ? .shared"))
  }

  // MARK: zmiana z zewnątrz w otwartym oknie

  @MainActor @Test func changeOutsideTheWindowShowsInTheOpenWindow() {
    let (c, svc) = controller()
    // Dodatek: przełącznik zmieniony nie z okna.
    #expect(c.state.plugins[.voice] != true)
    c.apply.setPlugin(.voice, true)
    #expect(c.state.plugins[.voice] == true)
    var s = c.state
    s.page = .plugins
    s.section = .plugins
    let row = SettingsRows.plugins(s, c.actions).items.first { $0.id == "plugin:voice" }
    #expect(row?.on == true)

    // Usługa: komentarze Glauki, dziennik, przypięte kropki, zgoda na odczyty.
    svc.answer = { path in
      switch path {
      case "/api/settings": return Data(#"{"glauka":true,"dotsSource":"projects"}"#.utf8)
      case "/api/config": return Data(#"{"agents":{"autoApproveReads":true},"language":"pl","owner":{"name":"Nora"}}"#.utf8)
      default: return Data("{}".utf8)
      }
    }
    c.apply.setGlauka(true)
    #expect(c.state.glauka == true)
    c.apply.setAutoApproveReads(true)
    #expect(c.state.autoApproveReads)
    c.apply.setDots(.projects)
    #expect(c.state.customize.setting == .projects)
    c.apply.setOwnerName("Nora")
    #expect(c.state.ownerName == "Nora")
    c.apply.appLanguage = { _ in }
    c.apply.setLanguage(c.state.language == "pl" ? "en" : "pl")
    #expect(svc.posts.last?.path == "/api/config")

    // Plik widgetu: obserwator kontrolera.
    c.apply.setKeyHints(true)
    #expect(c.state.widget.keyHints)

    // Odmowa usługi nie zmienia okna.
    svc.status = 403
    c.apply.setGlauka(false)
    #expect(c.state.glauka == true)
  }

  /// Odczyt co sekundę czyta też dodatki (przełącznik zmieniony całkiem bokiem, np. przez `defaults`).
  @Test func secondTickReadsPlugins() throws {
    let window = try source("Settings/SettingsWindow.swift")
    let r = try #require(window.range(of: "private func readLocal() {"))
    let body = String(window[r.lowerBound...].prefix(900))
    #expect(body.contains("readPlugins()") && body.contains("readSpeechModel()"))
    #expect(window.contains("let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.readLocal() }"))
  }

  // MARK: skutki uboczne bez okna

  @Test func languageSwitchesTheAppWithoutTheWindow() throws {
    let store = tempStore()
    let a = SettingsApply(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
    let svc = FakeService()
    svc.install(a)
    var switched: [String] = []
    a.appLanguage = { switched.append($0) }
    var seen: [String] = []
    _ = a.observe { if case let .language(l) = $0 { seen.append(l) } }
    #expect(a.setLanguage("pl"))
    #expect(svc.posts.map(\.path) == ["/api/config"] && svc.posts[0].body.contains("\"pl\""))
    #expect(switched == ["pl"] && seen == ["pl"])
    // Nieznany język nie wychodzi; odmowa usługi nie przełącza.
    #expect(!a.setLanguage("xx"))
    svc.status = 403
    a.setLanguage("en")
    #expect(switched == ["pl"])
    // Domyślne przełączenie to język aplikacji, tablica i głos.
    let src = try source("Settings/SettingsApply.swift")
    #expect(src.contains("var appLanguage: (String) -> Void = SettingsApply.switchAppLanguage"))
    let r = try #require(src.range(of: "static func switchAppLanguage("))
    let body = String(src[r.lowerBound...].prefix(250))
    #expect(body.contains("L10n.language = l") && body.contains("BoardWebConfig.setLanguage(l)")
      && body.contains("VoiceBridge.shared.refreshSettings()"))
  }

  @Test func hideFromCaptureMovesGlaukaWindows() throws {
    let store = tempStore()
    let a = SettingsApply(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
    var guarded: [Bool] = []
    a.shareGuard = { guarded.append($0) }
    a.setHideFromCapture(true)
    #expect(store.value.hideGlaukaFromCapture && guarded == [true])
    a.setHideFromCapture(false)
    #expect(!store.value.hideGlaukaFromCapture && guarded == [true, false])
    #expect(try source("Settings/SettingsApply.swift")
      .contains("var shareGuard: (Bool) -> Void = { GlaukaShareGuard.shared.apply(hide: $0) }"))
  }

  /// Złe imię nie wychodzi z aplikacji (ta sama reguła co usługa), dobre wychodzi przycięte.
  @Test func ownerNameIsCheckedBeforeItLeaves() {
    let store = tempStore()
    let a = SettingsApply(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
    let svc = FakeService()
    svc.install(a)
    #expect(!a.setOwnerName(String(repeating: "x", count: SettingsPatch.ownerNameMax + 1)))
    #expect(!a.setOwnerName("No\u{200B}ra"))
    #expect(svc.posts.isEmpty)
    svc.answer = { _ in Data(#"{"owner":{"name":"Sam"}}"#.utf8) }
    var got: OwnerNameResult?
    let sent = a.setOwnerName("  Sam ") { got = $0 }
    #expect(sent)
    #expect(svc.posts.first?.body.contains("\"Sam\"") == true)
    #expect(got == .saved("Sam"))
  }

  /// Przełącznik dodatku przez `SettingsApply` okablowuje dodatek tak samo jak klik w oknie.
  @Test func pluginSwitchWiresWithoutTheWindow() {
    let store = tempStore()
    let flags = MemFlags()
    let a = SettingsApply(store: store, plugins: Plugins(storage: flags, widget: store))
    var wired: [PluginID] = []
    a.pluginWiring = { wired.append($0) }
    a.setPlugin(.dictation, true)
    #expect(wired == [.dictation] && Plugins(storage: flags).isOn(.dictation))
  }

  // MARK: wiersz modelu mowy

  @MainActor @Test func speechModelRowInFourStatesAndNoActionWithoutAModel() throws {
    let (c, _) = controller()
    var installs: [VoiceLocale] = []
    var state = SpeechModelState(asset: .supported, download: .idle)
    c.apply.speechStatus = { _ in state }
    c.apply.speechLocale = { .enUS }
    c.apply.speechInstall = { installs.append($0) }
    func row(_ m: SpeechModelState) throws -> SettingsItem {
      var s = c.state
      s.speechModel = m
      s.voiceText = "Voice works on this Mac."
      let items = SettingsRows.voice(s, c.actions).items
      let i = try #require(items.firstIndex { $0.id == "speechModel" })
      #expect(items[i - 1].id == "mac", "zaraz po wierszu voice on this Mac")
      #expect(items[i].label == AgentCopy.speechModelRow)
      return items[i]
    }
    // Not on this Mac: pobranie przez prawdziwy przycisk wiersza.
    let missing = try row(state)
    #expect(missing.value == "not on this Mac")
    try #require(missing.buttons(c.actions).first { $0.word == "Download" }).run()
    #expect(installs == [.enUS])
    // W toku: procent, bez przycisku.
    let running = try row(SpeechModelState(asset: .supported, download: .running(fraction: 0.37)))
    #expect(running.value == "37%" && running.run == nil)
    // Nie wyszło: znowu można pobrać.
    state = SpeechModelState(asset: .supported, download: .failed)
    let failed = try row(state)
    #expect(failed.value == "didn't work" && failed.run != nil)
    // Gotowy: bez przycisku.
    let done = try row(SpeechModelState(asset: .installed, download: .idle))
    #expect(done.value == "downloaded" && done.run == nil && done.buttons(c.actions).isEmpty)
    // Ten Mac nie ma modelu dla języka: bez akcji, także przez wykonawcę.
    state = SpeechModelState(asset: .unsupported, download: .idle)
    let none = try row(state)
    #expect(none.run == nil && none.buttons(c.actions).isEmpty)
    #expect(!c.apply.downloadSpeechModel())
    #expect(installs == [.enUS])
    // Dwie przyczyny braku modelu, dwa zdania; słowo stanu inne niż przy modelu do pobrania.
    var u = c.state
    u.speechModel = state
    u.voiceText = "Voice works on this Mac."
    func help(_ systemHasSpeechModels: Bool) throws -> (value: String, lines: [String]) {
      let items = SettingsRows.voice(u, c.actions, systemHasSpeechModels: systemHasSpeechModels).items
      let i = try #require(items.first { $0.id == "speechModel" })
      return (i.value, i.help.map(\.text))
    }
    let oldSystem = try help(false), noLanguage = try help(true)
    #expect(oldSystem.lines.contains("Needs macOS 26 or later."))
    #expect(!oldSystem.lines.contains(SettingsRows.speechModelNoModel))
    #expect(noLanguage.lines.contains(SettingsRows.speechModelNoModel))
    #expect(!noLanguage.lines.contains("Needs macOS 26 or later."))
    #expect(oldSystem.value == noLanguage.value && oldSystem.value != missing.value)
    // Bez odczytanego stanu wiersza nie ma.
    var s = c.state
    s.speechModel = nil
    #expect(!SettingsRows.voice(s, c.actions).items.contains { $0.id == "speechModel" })
  }

  // MARK: notka mikrofonu przy wcięciu

  /// Notka wskazuje Settings › Plugins › Voice tylko wtedy, gdy ta strona jest (dodatek Voice); mikrofon działa też
  /// bez niego, więc wtedy notka nie podaje miejsca.
  @Test func micNoteNamesOnlyAPageThePersonSees() {
    let on = WidgetVoiceNotice.modelMissingText(voicePage: true)
    #expect(on == "The speech model isn't on this Mac yet. Download it in Settings › Plugins › Voice, or type instead.")
    #expect(on.hasSuffix(AgentCopy.speechModelMissing))
    let off = WidgetVoiceNotice.modelMissingText(voicePage: false)
    #expect(off == "The speech model isn't on this Mac yet. You can type instead.")
    #expect(!off.contains("Settings"))
    #expect(WidgetVoiceNotice.modelMissing.text == WidgetVoiceNotice.modelMissingText(voicePage: WidgetVoiceNotice.voicePageShown()))
    // Strona Voice jest w oknie dokładnie przy włączonym dodatku.
    #expect(SettingsState.detailSections(.voice) == [.voice] && SettingsSection.voice.plugin == .voice)
    #expect(SettingsState.detailSections(.dictation).isEmpty)
  }
}
