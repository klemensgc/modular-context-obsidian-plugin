// Pole z przyciskiem „Save” w oknie klasycznym potwierdza zapis: „Saving…” do odpowiedzi usługi (kolejne kliknięcia
// nic nie wysyłają), „✓ Saved” i przycisk nieczynny, dopóki tekst równa się zapisanej wartości, „Save” po zmianie
// tekstu, zdanie „modularOS didn't save it. Try again.” przy milczeniu usługi albo odmowie innej niż zła wartość,
// zdanie reguły przy złej wartości. Droga prawdziwa: wiersz z modelu, który okno rysuje (`SettingsRows`), akcje
// kontrolera okna (`SettingsController.actions`), zapis przez `SettingsApply` do usługi na niby, która trzyma
// odpowiedzi do chwili, gdy test je wypuści; przycisk i Enter wołają `SettingsFieldModel.press`. Bez portów, bez okien.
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

/// Usługa na niby: każdy zapis czeka na `reply`.
private final class HeldService {
  var posts: [(path: String, body: String)] = []
  private var waiting: [(Int?, Data) -> Void] = []
  func install(_ a: SettingsApply) {
    a.poster = { [unowned self] path, body, done in
      self.posts.append((path, String(data: body, encoding: .utf8) ?? ""))
      self.waiting.append(done)
    }
  }
  func reply(_ status: Int?, _ body: String = "{}") {
    guard !waiting.isEmpty else { Issue.record("brak zapisu do odpowiedzi"); return }
    waiting.removeFirst()(status, Data(body.utf8))
  }
}

private func controller() -> (SettingsController, HeldService) {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("settings-zapis-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
  let c = SettingsController(store: store, plugins: Plugins(storage: MemFlags(), widget: store))
  c.pluginWiring = { _ in }
  let svc = HeldService()
  svc.install(c.apply)
  return (c, svc)
}

private func nameRow(_ c: SettingsController) throws -> SettingsItem {
  var s = c.state
  s.classic = true
  s.screen = .section
  s.section = .general
  return try #require(SettingsRows.model(s, c.actions).items.first { $0.id == "name" })
}

/// Pole tak, jak rysuje je wiersz: model pola z bieżącą wartością i zapis wiersza.
private func field(_ it: SettingsItem) -> (SettingsFieldModel, (String, @escaping (SettingsSaveResult) -> Void) -> Void) {
  guard case let .field(secret, initial) = it.control, let commit = it.commit else {
    Issue.record("wiersz \(it.id) bez pola: \(it.control)")
    return (SettingsFieldModel(secret: false, initial: ""), { _, _ in })
  }
  return (SettingsFieldModel(secret: secret, initial: initial), commit)
}

private let owner = #"{"owner":{"name":"Nora"}}"#

@Suite struct SettingsZapisPolaTests {
  /// Kryterium 1 i 2: „Saving…”, jeden zapis mimo wielu kliknięć, „✓ Saved” z wartością po normalizacji, przycisk
  /// nieczynny przy tekście równym zapisanej wartości, „Save” po zmianie tekstu.
  @MainActor @Test func imieSavingPotemSavedJedenZapis() throws {
    let (c, svc) = controller()
    let (f, commit) = field(try nameRow(c))
    // Bez zmiany tekstu przycisk jest przygaszony: klik nic nie wysyła.
    #expect(f.title == "Save")
    #expect(!f.canSave)
    f.press(commit)
    #expect(svc.posts.isEmpty)

    f.draft = "  Nora "
    #expect(f.canSave)
    f.press(commit)
    #expect(f.title == "Saving…")
    #expect(!f.canSave)
    f.press(commit)
    f.press(commit)
    #expect(svc.posts.count == 1, "kolejne kliknięcia w czasie zapisu nic nie wysyłają")
    #expect(svc.posts.first?.path == "/api/config")

    svc.reply(200, owner)
    #expect(c.state.ownerName == "Nora")
    #expect(f.draft == "Nora", "pole pokazuje wartość po normalizacji usługi")
    #expect(f.title == "✓ Saved")
    #expect(!f.canSave)
    f.press(commit)
    #expect(svc.posts.count == 1)
    // Wiersz po odświeżeniu ma tę samą wartość: nadal „Saved”.
    f.initialChanged(c.state.ownerName)
    #expect(f.title == "✓ Saved")

    f.draft = "Nora S"
    #expect(f.title == "Save")
    #expect(f.canSave)
    f.press(commit)
    #expect(svc.posts.count == 2)
  }

  /// Kryterium 3: milczenie usługi i odmowa inna niż 400 dają zdanie pod wierszem; tekst zostaje, „Save” czynny;
  /// zdanie znika przy kolejnej próbie i po udanym zapisie.
  @MainActor @Test func imieNiezapisaneZdaniePodWierszem() throws {
    let (c, svc) = controller()
    let (f, commit) = field(try nameRow(c))
    f.draft = "Sam"
    f.press(commit)
    svc.reply(nil)
    #expect(c.state.nameSaveFailed)
    let failed = try nameRow(c).help
    #expect(failed.map(\.text) == [SettingsRows.notSaved])
    #expect(failed.first?.tone == .red)
    #expect(SettingsRows.notSaved == "modularOS didn't save it. Try again.")
    #expect(f.draft == "Sam")
    #expect(f.title == "Save")
    #expect(f.canSave)

    f.press(commit)
    #expect(!c.state.nameSaveFailed, "zdanie znika przy kolejnej próbie")
    svc.reply(403)
    #expect(c.state.nameSaveFailed)
    #expect(!c.state.nameInvalid)
    #expect(f.draft == "Sam")

    f.press(commit)
    svc.reply(200, #"{"owner":{"name":"Sam"}}"#)
    #expect(!c.state.nameSaveFailed)
    let help = try nameRow(c).help
    #expect(help.count == 1)
    #expect(!help.contains { $0.text == SettingsRows.notSaved || $0.tone == .red }, "\(help)")
    #expect(f.title == "✓ Saved")
  }

  /// Kryterium 3: zła wartość (400 albo odrzucenie przed wysłaniem) daje zdanie reguły, tekst zostaje.
  @MainActor @Test func imieZlaWartoscZdanieReguly() throws {
    let (c, svc) = controller()
    let (f, commit) = field(try nameRow(c))
    let long = String(repeating: "a", count: 51)
    f.draft = long
    f.press(commit)
    #expect(svc.posts.isEmpty, "zła wartość nie wychodzi z aplikacji")
    #expect(c.state.nameInvalid)
    #expect(try nameRow(c).help.map(\.text) == ["Up to 50 characters, no control characters."])
    #expect(f.draft == long)
    #expect(f.title == "Save")

    f.draft = "Nora"
    f.press(commit)
    svc.reply(400)
    #expect(c.state.nameInvalid)
    #expect(!c.state.nameSaveFailed)
    #expect(f.draft == "Nora")
    #expect(f.canSave)
  }

  /// Kryterium A7: zmiana imienia drogą polecenia (`SettingsApply`, jak `AppOpsExecutor`) przy otwartym oknie: wiersz
  /// i pole pokazują nową wartość, bez zdania o niezapisaniu.
  @MainActor @Test func imieZPoleceniaWOtwartymOknie() throws {
    let (c, svc) = controller()
    let (f, commit) = field(try nameRow(c))
    f.draft = "Sam"
    f.press(commit)
    svc.reply(nil)
    #expect(c.state.nameSaveFailed)
    var answered: Bool?
    #expect(c.apply.setOwnerName("Nora") { r in if case .saved = r { answered = true } else { answered = false } })
    svc.reply(200, owner)
    #expect(answered == true)
    #expect(c.state.ownerName == "Nora")
    #expect(!c.state.nameSaveFailed)
    f.initialChanged(try nameRow(c).value)
    #expect(f.draft == "Nora")
    #expect(!f.canSave)
  }

  /// Kryterium 4: wiersz „address” (zapis lokalny) potwierdza od razu, bez „Saving…”; odmowa zostawia tekst.
  @MainActor @Test func adresSavedOdRazu() throws {
    var origins: [String?] = []
    var a = SettingsActions()
    a.remote.setOrigin = { o in
      origins.append(o)
      return o?.hasPrefix("https://") ?? true
    }
    var s = SettingsState()
    s.classic = true
    s.screen = .section
    s.section = .remote
    var r = RemoteRecord.fresh(macName: "Test Mac")
    r.enabled = true
    s.remote = RemotePaneInput(vault: .record(r), now: 0)
    let row = try #require(SettingsRows.remote(s, a).items.first { $0.id == "address" })
    let (f, commit) = field(row)
    f.draft = "studio.example.ts.net"
    f.press(commit)
    #expect(f.title == "Save")
    #expect(f.draft == "studio.example.ts.net", "odmowa zostawia tekst")
    f.draft = " https://studio.example.ts.net "
    f.press(commit)
    #expect(origins == ["studio.example.ts.net", "https://studio.example.ts.net"])
    #expect(f.title == "✓ Saved")
    #expect(f.draft == "https://studio.example.ts.net")
    #expect(!f.canSave)
  }

  /// Kryterium 4: pole klucza nie zostawia klucza w polu, ani po zapisie, ani przy odmowie.
  @MainActor @Test func kluczNieZostajeWPolu() throws {
    var keys: [String] = []
    var a = SettingsActions()
    a.voiceKey.save = { keys.append($0) }
    var s = SettingsState()
    s.classic = true
    s.screen = .section
    s.section = .voice
    s.widget.replyVoice = .cloud
    s.voiceKey = VoiceKeyPane(cloudVoice: true, key: .none)
    let row = try #require(SettingsRows.model(s, a).items.first { $0.id == "key" })
    let (f, commit) = field(row)
    #expect(f.draft.isEmpty)
    #expect(!f.canSave)
    f.draft = "fake-voice-key"
    f.press(commit)
    #expect(keys == ["fake-voice-key"])
    #expect(f.draft.isEmpty)
    #expect(f.title == "Save")
    f.draft = "fake-wrong-key"
    f.press { _, done in done(.invalid) }
    #expect(f.draft.isEmpty)
  }
}
