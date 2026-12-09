// Rejestr dodatków (Settings › Plugins): jedna fasada nad istniejącymi magazynami, bez migracji danych.
//   · Codex → `CodexChoice` (zapisany wybór, a bez niego wykrycie Codexa na Macu),
//   · Multiplayer → `Flags.multiplayer`, Phone → `Flags.remote` (same flagi; włączenie usługi dalej żyje w pęku
//     kluczy i rejestr go NIE czyta ani nie zmienia),
//   · Glauka → `WidgetSettings.glaukaCharacter` (plik `widget-settings.json`),
//   · pozostałe → klucze `plugins.<id>` w tym samym `FlagStorage`, domyślnie wyłączone (poza Other Macs: bez
//     klucza włączony); Dictation dodatkowo przenosi stan na flagę dyktowania Pulpitu.
// Jednorazowe wyłączenie po aktualizacji (`disableAllOnce`): przy pierwszym starcie wersji z rejestrem wszystkie
// dodatki poza Codexem i Multiplayerem dostają `false`, a znacznik w UserDefaults pilnuje, żeby kolejny start niczego
// nie wyłączał. Multiplayer jest włączony od razu (flaga domyślnie `true`); instalacja, w której wcześniejsza wersja
// rejestru wyłączyła go tą operacją, dostaje go z powrotem raz (drugi znacznik), a późniejsze ręczne wyłączenie zostaje.
// Other Macs (znaki Twoich Maków przy wcięciu) tak samo: jednorazowe wyłączenie go nie dotyka, a instalacja, w której
// wcześniejsza wersja zapisała mu `false` (wtedy przełącznik był niedostępny, więc nikt go nie wyłączył ręcznie), dostaje
// go raz z powrotem (trzeci znacznik). Ani jedno, ani drugie przywrócenie nie zmienia innych dodatków.
// Sama flaga niczego nie otwiera: nasłuch i klucz zależą od `switch-v1` zapisanego gestem w panelu.
// Operacja zmienia tylko przełączniki: pary, hasła, klucze, sekrety i notatki zostają nietknięte, pęk kluczy nie jest
// czytany. Teksty po angielsku. Bez AppKit.
import Foundation

public enum PluginID: String, CaseIterable, Sendable, Identifiable {
  case codex, multiplayer, phone, otherMacs, voice, dictation, gallery, obsidian, secrets, glauka
  public var id: String { rawValue }
}

/// Wiersz zakładki Plugins: nazwa, jedno zdanie opisu, znaczek „beta”, dostępność przełącznika.
public struct PluginInfo: Equatable, Sendable {
  public var title: String
  public var help: String
  public var beta: Bool
  /// false = wiersz widoczny, przełącznik wygaszony (funkcja w kolejnej becie albo brak wymaganego programu).
  public var available: Bool

  public init(title: String, help: String, beta: Bool = false, available: Bool = true) {
    self.title = title
    self.help = help
    self.beta = beta
    self.available = available
  }
}

public struct Plugins {
  /// Znacznik jednorazowego wyłączenia dodatków (UserDefaults).
  public static let resetMarkerKey = "plugins.resetDone"
  /// Znacznik jednorazowego przywrócenia Multiplayera po wersji, której `disableAllOnce` go wyłączało.
  public static let multiplayerMarkerKey = "plugins.multiplayerOnDone"
  /// Znacznik jednorazowego włączenia Other Macs po wersji, w której dodatek był niedostępny i zapisany jako wyłączony.
  public static let otherMacsMarkerKey = "plugins.otherMacsOnDone"

  /// Klucz `plugins.<id>` dla dodatków bez własnego magazynu; nil = dodatek ma magazyn z innej warstwy.
  public static func key(_ id: PluginID) -> String? {
    switch id {
    case .codex, .multiplayer, .phone, .glauka: return nil
    case .otherMacs, .voice, .dictation, .gallery, .obsidian, .secrets: return "plugins.\(id.rawValue)"
    }
  }

  /// Plik ustawień widgetu żywej aplikacji. Aplikacja ustawia go przy starcie, żeby przełącznik Glauki trafiał do
  /// tego samego obiektu, który powiadamia widok; bez niego rejestr czyta i zapisuje plik w katalogu demona.
  nonisolated(unsafe) public static var widgetStore: WidgetSettingsStore?
  /// Wykrycie Codexa (aplikacja może podstawić wynik z PATH powłoki logowania); domyślnie katalog `~/.codex`.
  nonisolated(unsafe) public static var detectCodex: () -> Bool = {
    var dir: ObjCBool = false
    let p = (NSHomeDirectory() as NSString).appendingPathComponent(".codex")
    return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
  }

  public let storage: FlagStorage
  /// Ustawienia widgetu (przełącznik Glauki); nil = Glauka czytana jako wartość domyślna, zapis pomijany.
  public let widget: WidgetSettingsStore?
  private let codexDetected: () -> Bool

  public init(storage: FlagStorage, widget: WidgetSettingsStore? = nil, codexDetected: @escaping () -> Bool = { false }) {
    self.storage = storage
    self.widget = widget
    self.codexDetected = codexDetected
  }

  /// Rejestr aplikacji: `UserDefaults.standard`, plik ustawień widgetu (`widgetStore`, a bez niego plik w katalogu
  /// demona z `DockPaths`) i wykrycie Codexa.
  public static var standard: Plugins {
    Plugins(storage: UserDefaults.standard, widget: widgetStore ?? fileStore(), codexDetected: detectCodex)
  }

  private static func fileStore() -> WidgetSettingsStore? {
    guard let paths = try? DockPaths.resolve(env: ProcessInfo.processInfo.environment) else { return nil }
    return WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: paths.dir))
  }

  private var flags: Flags { Flags(storage: storage) }

  public func isOn(_ id: PluginID) -> Bool {
    switch id {
    case .codex: return CodexChoice.selected(storage: storage, detected: codexDetected())
    case .multiplayer: return flags.multiplayer
    case .phone: return flags.remote
    case .glauka: return widget?.value.glaukaCharacter ?? WidgetSettings.defaults.glaukaCharacter
    default:
      guard let k = Plugins.key(id) else { return false }
      return storage.object(forKey: k) as? Bool ?? (id == .otherMacs)
    }
  }

  public func set(_ id: PluginID, _ on: Bool) {
    switch id {
    case .codex: CodexChoice.save(on, storage: storage)
    case .multiplayer: flags.multiplayer = on
    case .phone: flags.remote = on
    case .glauka: widget?.update { $0.glaukaCharacter = on }
    default:
      guard let k = Plugins.key(id) else { return }
      storage.set(on, forKey: k)
      if id == .dictation { flags.pulpitDictation = on }
    }
  }

  /// Stan wszystkich dodatków w kolejności zakładki.
  public var states: [PluginID: Bool] {
    Dictionary(uniqueKeysWithValues: PluginID.allCases.map { ($0, isOn($0)) })
  }

  /// Dodatki, których jednorazowe wyłączenie nie dotyka: Codex (wykrycie), Multiplayer i Other Macs (włączone od razu).
  public static let keptOnReset: Set<PluginID> = [.codex, .multiplayer, .otherMacs]

  /// Jednorazowe wyłączenie wszystkich dodatków poza `keptOnReset`. true = wyłączono teraz; false = znacznik już był
  /// i nic się nie zmieniło. Kolejność: najpierw przełączniki, na końcu znacznik. Przedtem raz `restoreMultiplayerOnce`
  /// i `restoreOtherMacsOnce`.
  @discardableResult
  public func disableAllOnce() -> Bool {
    restoreMultiplayerOnce()
    restoreOtherMacsOnce()
    guard !(storage.object(forKey: Plugins.resetMarkerKey) as? Bool ?? false) else { return false }
    for id in PluginID.allCases where !Plugins.keptOnReset.contains(id) { set(id, false) }
    storage.set(true, forKey: Plugins.resetMarkerKey)
    return true
  }

  /// Raz na instalację: gdy wcześniejsza wersja rejestru już wykonała jednorazowe wyłączenie (jest `resetMarkerKey`),
  /// a flaga Multiplayera ma zapisane `false`, flaga wraca do wartości domyślnej (włączony). Zapisanego `false` nie da
  /// się odróżnić od ręcznego wyłączenia w tamtej wersji, więc przywrócenie dotyczy obu; od tej wersji ręczne
  /// wyłączenie zostaje, bo znacznik `multiplayerMarkerKey` stoi już przy pierwszym starcie. Zapisuje wyłącznie flagę
  /// i pęku kluczy tu nie czyta, ale skutek sięga dalej: kto ma w pęku włączony przełącznik `switch-v1` z wcześniejszej
  /// wersji, po tym przywróceniu znów nasłuchuje (usługa dostaje `enabled:true`) bez nowego kliknięcia, bo liczy się
  /// jego własny wcześniejszy gest: od startu, gdy aplikacja widzi ślad tego użycia poza pękiem (`MultiplayerArming`),
  /// inaczej od pierwszego otwarcia ekranu Multiplayer w Ustawieniach. Pary i klucz zostają nietknięte.
  func restoreMultiplayerOnce() {
    guard !(storage.object(forKey: Plugins.multiplayerMarkerKey) as? Bool ?? false) else { return }
    let earlierReset = storage.object(forKey: Plugins.resetMarkerKey) as? Bool ?? false
    if earlierReset, storage.object(forKey: Flags.Key.multiplayer.rawValue) != nil, !flags.multiplayer {
      flags.reset(.multiplayer)
    }
    storage.set(true, forKey: Plugins.multiplayerMarkerKey)
  }

  /// Raz na instalację: zapisane `false` dodatku Other Macs (z wersji, w której był niedostępny i dostawał `false`
  /// jednorazowym wyłączeniem) wraca do wartości domyślnej (włączony). Bez zapisanej wartości nic nie zapisuje poza
  /// znacznikiem. Od tej wersji ręczne wyłączenie zostaje, bo znacznik stoi już przy pierwszym starcie. Dotyka wyłącznie
  /// klucza `plugins.otherMacs`.
  func restoreOtherMacsOnce() {
    guard !(storage.object(forKey: Plugins.otherMacsMarkerKey) as? Bool ?? false) else { return }
    if let k = Plugins.key(.otherMacs), storage.object(forKey: k) as? Bool == false { storage.set(true, forKey: k) }
    storage.set(true, forKey: Plugins.otherMacsMarkerKey)
  }

  /// Wiersz zakładki Plugins; `available` dla Codexa zależy od wykrycia.
  public func info(_ id: PluginID) -> PluginInfo {
    var i = Plugins.info(id)
    if id == .codex { i.available = codexDetected() || isOn(.codex) }
    return i
  }

  /// Teksty wierszy zakładki Plugins (kolejność = `PluginID.allCases`).
  public static func info(_ id: PluginID) -> PluginInfo {
    switch id {
    case .codex: return PluginInfo(title: "Codex", help: "Show Codex agents next to Claude Code. Codex hooks are set up in Connect.")
    case .multiplayer: return PluginInfo(title: "Multiplayer", help: "Ask people you trust, right from a session.")
    case .phone: return PluginInfo(title: "Phone", help: "Reach this Mac from your phone over a private VPN.")
    case .otherMacs:
      return PluginInfo(title: "Other Macs",
                        help: "Show your other Macs next to the dots; click one to see its agents. Works between your own Macs paired in Multiplayer.")
    case .voice: return PluginInfo(title: "Voice", help: "Hear what your agents need.", beta: true)
    case .dictation: return PluginInfo(title: "Dictation", help: "Speak your answers instead of typing.", beta: true)
    case .gallery: return PluginInfo(title: "Agent Gallery", help: "Advisors that look at your work from different angles.")
    case .obsidian: return PluginInfo(title: "Obsidian", help: "Your notes next to your agents.")
    case .secrets: return PluginInfo(title: "Secrets", help: "Let agents use your keys without seeing them.")
    case .glauka: return PluginInfo(title: "Glauka", help: "An owl that speaks for the superagent, with a chat window.")
    }
  }
}
