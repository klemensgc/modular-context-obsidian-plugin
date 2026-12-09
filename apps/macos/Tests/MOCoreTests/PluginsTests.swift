// Rejestr dodatków (Settings › Plugins): wartości domyślne świeżej instalacji, fasada nad istniejącymi magazynami,
// jednorazowe wyłączenie dodatków po aktualizacji (bez pęku kluczy, bez kasowania danych) i teksty wierszy.
// Na atrapach: magazyn flag w pamięci, plik ustawień widgetu w katalogu tymczasowym.
import Foundation
import MOCore
import Testing

/// Pęk kluczy, który liczy każde wywołanie (także odczyty).
private final class LicznikPeku: SecretStore {
  var items: [String: Data] = [:]
  var calls = 0
  func read(account: String) -> SecretRead { calls += 1; return items[account].map { .found($0) } ?? .missing }
  func replace(account: String, label: String, data: Data) -> Bool { calls += 1; items[account] = data; return true }
  func update(account: String, data: Data) -> Bool { calls += 1; items[account] = data; return true }
  func delete(account: String) -> Bool { calls += 1; items[account] = nil; return true }
}

/// Magazyn flag, który zapisuje każde usunięcie klucza.
private final class MagazynFlag: FlagStorage {
  var values: [String: Any] = [:]
  var removed: [String] = []
  func object(forKey k: String) -> Any? { values[k] }
  func set(_ v: Any?, forKey k: String) { values[k] = v }
  func removeObject(forKey k: String) { removed.append(k); values[k] = nil }
}

private func katalog() -> String {
  let d = (NSTemporaryDirectory() as NSString).appendingPathComponent("plugins-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
  return d
}

@Suite struct PluginsTests {
  @Test func swiezaInstalacjaWszystkoWylaczoneCodexWedlugWykrycia() {
    let dir = katalog()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir))
    let bez = Plugins(storage: MagazynFlag(), widget: store, codexDetected: { false })
    // Multiplayer i Other Macs włączone od razu (sama flaga: nasłuch i klucz dopiero po geście w panelu), reszta
    // wyłączona.
    #expect(bez.isOn(.multiplayer) && bez.isOn(.otherMacs))
    for id in PluginID.allCases where id != .multiplayer && id != .otherMacs { #expect(!bez.isOn(id), "\(id)") }
    let zCodexem = Plugins(storage: MagazynFlag(), widget: store, codexDetected: { true })
    #expect(zCodexem.isOn(.codex) && zCodexem.isOn(.multiplayer) && zCodexem.isOn(.otherMacs))
    for id in PluginID.allCases where ![.codex, .multiplayer, .otherMacs].contains(id) {
      #expect(!zCodexem.isOn(id), "\(id)")
    }
    #expect(!WidgetSettings.defaults.glaukaCharacter)
    #expect(!WidgetSettings.defaults.keyHints)
  }

  @Test func fasadaCzytaIstniejaceMagazynyBezMigracji() {
    let m = MagazynFlag()
    m.values["experimental.multiplayer"] = true
    m.values["experimental.remote"] = "yes"
    let p = Plugins(storage: m)
    #expect(p.isOn(.multiplayer))
    #expect(p.isOn(.phone))
    p.set(.secrets, true)
    #expect(m.values["plugins.secrets"] as? Bool == true)
    p.set(.dictation, true)
    #expect(Flags(storage: m).pulpitDictation)
    p.set(.codex, false)
    #expect(!Plugins(storage: m, codexDetected: { true }).isOn(.codex))
  }

  @Test func betaDziewiecPierwszyStartWylaczaDrugiNie() throws {
    let dir = katalog()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let path = WidgetSettingsStore.path(inDockDir: dir)
    // Plik ustawień jak w becie 9: Glauka nigdy nie była zapisywana jako true, inne pola ustawione przez człowieka.
    let beta9: [String: Any] = ["version": 4, "widgetEnabled": true, "readAloud": false, "readRemarks": true,
                                "cloudVoice": true, "appMode": "notch", "soundsOn": true, "sides": "dots-following",
                                "lookHotkey": "off"]
    try JSONSerialization.data(withJSONObject: beta9).write(to: URL(fileURLWithPath: path))
    let m = MagazynFlag()
    m.values = ["experimental.multiplayer": true, "experimental.remote": true, "experimental.pulpit": true,
                "experimental.pulpitDictation": true, ConnectKeys.codexSelected: true]
    let store = WidgetSettingsStore(path: path)
    let p = Plugins(storage: m, widget: store, codexDetected: { true })

    #expect(p.disableAllOnce())
    for id in PluginID.allCases where ![.codex, .multiplayer, .otherMacs].contains(id) { #expect(!p.isOn(id), "\(id)") }
    #expect(p.isOn(.codex))                                   // Codex = wykrycie, nie dodatek do wyłączenia
    #expect(p.isOn(.multiplayer))                             // Multiplayer włączony od razu, wyłączenie go pomija
    #expect(p.isOn(.otherMacs))                               // Other Macs tak samo
    #expect(m.values["experimental.multiplayer"] as? Bool == true)
    #expect(m.values[ConnectKeys.codexSelected] as? Bool == true)
    #expect(m.removed.isEmpty)                                // nic nie jest kasowane, tylko przełączane
    #expect(m.values["experimental.pulpit"] as? Bool == true) // flagi spoza rejestru nietknięte
    // Pola widgetu ustawione przez człowieka zostają; układ pasa z pliku v4 to dawna domyślna, więc nowy układ.
    let w = WidgetSettings.load(FileManager.default.contents(atPath: path))
    #expect(!w.readAloud && w.readRemarks && w.soundsOn && w.lookHotkey == nil && w.sides == .dotsFollowing)

    // Ręczne włączenie w Plugins i drugi start: nic nie wraca do wyłączonych.
    for id in PluginID.allCases { p.set(id, true) }
    let drugi = Plugins(storage: m, widget: WidgetSettingsStore(path: path), codexDetected: { true })
    #expect(!drugi.disableAllOnce())
    for id in PluginID.allCases { #expect(drugi.isOn(id), "\(id)") }
  }

  @Test func jednorazoweWylaczenieNieDotykaPekuKluczyAniDanych() {
    // Dane dodatków żyją w pęku kluczy (pary Multiplayera, hasło telefonu, klucze, sekrety). Rejestr nie ma do nich
    // drogi: po wyłączeniu wpisy są te same, a pęk nie dostał ani jednego wywołania.
    let pek = LicznikPeku()
    pek.items = ["switch-v1": Data("on".utf8), "remote-v1": Data("pair".utf8), "secret-a": Data("x".utf8)]
    let przed = pek.items
    let m = MagazynFlag()
    m.values = ["experimental.multiplayer": true, "experimental.remote": true, "plugins.secrets": true]
    #expect(Plugins(storage: m).disableAllOnce())
    #expect(pek.calls == 0)
    #expect(pek.items == przed)
    #expect(m.removed.isEmpty)
    #expect(m.values[Plugins.resetMarkerKey] as? Bool == true)
  }

  /// Instalacja po wersji, której jednorazowe wyłączenie zapisało Multiplayerowi `false` (znacznik wyłączenia już
  /// stoi): pierwszy start tej wersji przywraca wartość domyślną (włączony), drugi niczego nie zmienia, a ręczne
  /// wyłączenie po tym starcie zostaje. Pęk kluczy nie dostaje ani jednego wywołania, `switch-v1` zostaje.
  @Test func poWersjiZWylaczeniemMultiplayerWracaRazNieWiecej() {
    let pek = LicznikPeku()
    pek.items = ["switch-v1": Data("off".utf8)]
    let przed = pek.items
    let m = MagazynFlag()
    m.values = ["experimental.multiplayer": false, "experimental.remote": false, "plugins.secrets": false,
                Plugins.resetMarkerKey: true]
    let p = Plugins(storage: m)
    #expect(!p.disableAllOnce())                              // wyłączenie było w poprzedniej wersji
    #expect(p.isOn(.multiplayer))
    #expect(m.removed == ["experimental.multiplayer"])        // tylko flaga wraca do domyślnej
    #expect(!p.isOn(.phone) && !p.isOn(.secrets))             // reszta jak była
    #expect(m.values[Plugins.multiplayerMarkerKey] as? Bool == true)
    #expect(pek.calls == 0 && pek.items == przed)

    // Ręczne wyłączenie po aktualizacji przeżywa kolejne starty.
    p.set(.multiplayer, false)
    #expect(!Plugins(storage: m).disableAllOnce())
    #expect(!Plugins(storage: m).isOn(.multiplayer))
  }

  /// Świeża instalacja: znacznik przywrócenia stoi od pierwszego startu, więc ręczne wyłączenie Multiplayera nigdy nie
  /// jest cofane przez kolejny start.
  @Test func swiezaInstalacjaReczneWylaczenieMultiplayeraZostaje() {
    let m = MagazynFlag()
    let p = Plugins(storage: m)
    #expect(p.disableAllOnce())
    #expect(p.isOn(.multiplayer))
    p.set(.multiplayer, false)
    #expect(!Plugins(storage: m).disableAllOnce())
    #expect(!Plugins(storage: m).isOn(.multiplayer))
    #expect(m.removed.isEmpty)
  }

  /// Beta 9 z flagą Multiplayera wpisaną ręcznie jako `false` (bez znacznika wyłączenia, bo tamta wersja nie miała
  /// rejestru): to wybór człowieka, więc zostaje.
  @Test func betaDziewiecZRecznymFalseZostajeWylaczony() {
    let m = MagazynFlag()
    m.values = ["experimental.multiplayer": false]
    #expect(Plugins(storage: m).disableAllOnce())
    #expect(!Plugins(storage: m).isOn(.multiplayer))
    #expect(m.removed.isEmpty)
  }

  /// Instalacja po wersji, w której Other Macs był niedostępny, a jednorazowe wyłączenie zapisało mu `false`: pierwszy
  /// start tej wersji włącza go raz, drugi niczego nie zmienia, a ręczne wyłączenie po tym starcie zostaje. Inne
  /// dodatki, flagi i ustawienia (także Multiplayer i Phone) zostają takie, jakie były.
  @Test func poWersjiZNiedostepnymOtherMacsWlaczonyRazNieWiecej() {
    let m = MagazynFlag()
    m.values = ["experimental.multiplayer": true, "experimental.remote": false, "plugins.otherMacs": false,
                "plugins.secrets": true, "plugins.voice": false, "experimental.pulpit": true,
                Plugins.resetMarkerKey: true, Plugins.multiplayerMarkerKey: true]
    var przed = m.values
    let p = Plugins(storage: m)
    #expect(!p.disableAllOnce())                              // wyłączenie było w poprzedniej wersji
    #expect(p.isOn(.otherMacs))
    przed["plugins.otherMacs"] = true
    przed[Plugins.otherMacsMarkerKey] = true
    #expect(NSDictionary(dictionary: m.values) == NSDictionary(dictionary: przed)) // poza tym kluczem nic się nie zmienia
    #expect(m.removed.isEmpty)

    p.set(.otherMacs, false)
    #expect(!Plugins(storage: m).disableAllOnce())
    #expect(!Plugins(storage: m).isOn(.otherMacs))
  }

  /// Świeża instalacja: Other Macs włączony bez zapisu przełącznika, a ręczne wyłączenie przeżywa kolejne starty.
  @Test func swiezaInstalacjaOtherMacsWlaczonyReczneWylaczenieZostaje() {
    let m = MagazynFlag()
    let p = Plugins(storage: m)
    #expect(p.disableAllOnce())
    #expect(p.isOn(.otherMacs) && m.values["plugins.otherMacs"] == nil)
    p.set(.otherMacs, false)
    #expect(!Plugins(storage: m).disableAllOnce())
    #expect(!Plugins(storage: m).isOn(.otherMacs))
  }

  @Test func tekstyWierszyIKolejnosc() {
    #expect(PluginID.allCases.map { Plugins.info($0).title } == [
      "Codex", "Multiplayer", "Phone", "Other Macs", "Voice", "Dictation", "Agent Gallery", "Obsidian", "Secrets",
      "Glauka",
    ])
    #expect(PluginID.allCases.filter { Plugins.info($0).beta } == [.voice, .dictation])
    #expect(Plugins.info(.otherMacs).available)
    #expect(Plugins.info(.dictation).available)
    #expect(!Plugins(storage: MagazynFlag(), codexDetected: { false }).info(.codex).available)
    #expect(Plugins(storage: MagazynFlag(), codexDetected: { true }).info(.codex).available)
  }

  @Test func sekcjeUstawienDodatkowZnikajaPoWylaczeniu() {
    let off = Dictionary(uniqueKeysWithValues: PluginID.allCases.map { ($0, false) })
    let s = SettingsSection.visible(superagent: true, remote: true, multiplayer: true, plugins: off)
    #expect(!s.contains(.glauka) && !s.contains(.models) && !s.contains(.voice) && !s.contains(.remote)
      && !s.contains(.multiplayer))
    #expect(s.contains(.plugins))
    #expect(Array(SettingsSection.allCases.suffix(2)) == [.plugins, .about])    // przedostatnia
    #expect(TelemetryMapping.settingsSection(.plugins) == "general")             // zamknięta lista schematu bez zmian
    // Bez filtra dodatków podpis i wynik jak dotąd.
    #expect(SettingsSection.visible(superagent: true, remote: true, multiplayer: true) == SettingsSection.allCases)
    #expect(SettingsPage.sidebar.map(\.title) == ["Notch", "Agents", "Plugins", "General", "About"])
    #expect(SettingsSection.customize.page == .notch)
    #expect(Set(SettingsPage.allCases.flatMap(\.sections)) == Set(SettingsSection.allCases))
  }
}
