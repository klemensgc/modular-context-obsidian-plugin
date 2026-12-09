// Ustawienia widgetu po stronie aplikacji (DT-19; K0-79, K0-83, K0-86; artboard `Onb-Ustawienia-modul`):
//   · `widgetEnabled` — widget przy wcięciu (wyłączenie zamyka panel od razu, bez restartu),
//   · `readAloud` — czytanie odpowiedzi Glauki na głos (dymek zostaje niezależnie, K0-83),
//   · `readRemarks` — czytanie także komentarzy Glauki po zdarzeniach (domyślnie nie, K0 v1.34 założenia),
//   · `cloudVoice` — głos z chmury (ElevenLabs), gdy w pęku kluczy jest klucz; false = zawsze głos Maca i tekst nie
//     wychodzi z Maca (GLOS). Sam klucz NIGDY tutaj — żyje w pęku kluczy (`KeyVault`),
//   · `appMode` (UX1 P2) — tryb aplikacji (`AppMode`: `notch` domyślnie, `device`, `board`); brak pola = `notch`,
//     także po aktualizacji z wersji 1 pliku,
//   · `soundsOn` (UX1 P3, „default bez dzwonka”) — dźwięk alarmów i powiadomień; domyślnie wyłączony (brak pola =
//     wyłączony). Dźwięk gra demon (`alarmSound`), więc aplikacja przenosi to ustawienie do demona
//     (`POST /api/settings {alarmSound}`, `SettingsPatch.sounds`) po każdym starcie demona i po każdej zmianie,
//   · `sides` (wersja 3, FOLLOW §5) — strony pasa: „Dots · Following” (domyślnie) albo „Following · Dots”; od
//     wersji 6 zapisywane tylko jako wybór człowieka (brak pola = układ domyślny `WidgetSides.default`),
//   · `filterProject` (wersja 3, FOLLOW §4) — filtr projektu widgetu, zapamiętany na tym Macu (brak pola = „All”).
//     Identyfikator projektu demona (`p_…`, `g_…`), bez nazwy,
//   · `replyVoice` (WP-GLAUKA-ROZMOWA §10) — głos odpowiedzi Glauki w rozmowie: `cloud` | `mac` | `off`; brak pola =
//     ElevenLabs, gdy jest klucz (i `cloudVoice`), inaczej głos Maca (`ReplyVoice.resolved`),
//   · `keepListening` (§10) — nasłuch 6 s po odpowiedzi Glauki (FOLLOW); od autopilota etap 1 domyślnie WYŁĄCZONY
//     (projekt §4 w. 7; zapis tylko `true`),
//   · `glaukaCharacter` (autopilot etap 1, §4 w. 9) — cała postać Glauki (sowa, rozmowa, mikrofon) na tym Macu;
//     dodatek Glauka w Settings › Plugins, domyślnie wyłączony (zapis tylko `true`; starsze wersje zapisywały tylko
//     `false`, więc plik bez pola = wyłączona). Komentarze po zdarzeniach to osobny przełącznik w demonie,
//   · `keyHints` — legendy klawiszy w interfejsie („Show keyboard hints” w Settings › General); domyślnie ukryte
//     (zapis tylko `true`), skróty działają niezależnie,
//   · `lookHotkey` (§4 „Skrót ⌥V”) — skrót „Look”: `opt+v` domyślnie, inna kombinacja z `GlaukaHotkey.choices`
//     albo `off`,
//   · `elevenDay` + `elevenChars` (§7.2, G18) — licznik znaków wysłanych do ElevenLabs w dniu roboczym (data i liczba).
// Plik `~/.modular-context/dock/widget-settings.json` (katalog demona, `DockPaths.dir`): wartości logiczne, tryb
// (stała z listy) i numer wersji, bez treści (imion, nazw, tekstów). Przełącznik Glauki NIE jest tutaj: żyje w demonie
// (`POST /api/settings {glauka}`, DT-12), bo to demon dokleja `remark` do `alarms[]`. Język i imię też w demonie
// (`POST /api/config`, K0-13) — tu tylko ciała żądań (`SettingsPatch`).
//
// `WidgetSettingsApplier` przenosi zmianę na żywe obiekty przez protokoły (`WidgetSwitching`: start/stop panelu,
// `SpeechSwitching`: wyłącznik syntezatora) — integrator dopina do nich `WidgetController` (DT-4) i
// `SpeechCoordinator` (DT-10). Zapis tylko przy zmianie; zły plik = wartości domyślne (bez wyjątku na zewnątrz).
import Foundation

public struct WidgetSettings: Equatable, Sendable {
  public static let fileName = "widget-settings.json"
  /// Wersja 6: `sides` w pliku tylko jako wybór człowieka. Wersje 3–5 zapisywały `sides` zawsze, więc z takiego
  /// pliku nie da się odróżnić wyboru od dawnej domyślnej wartości — `load` traktuje `sides` z v ≤ 5 jak brak pola.
  public static let version = 6

  public var widgetEnabled: Bool
  public var readAloud: Bool
  public var readRemarks: Bool
  public var cloudVoice: Bool
  /// Tryb aplikacji (UX1 P2); domyślnie sam widget przy wcięciu.
  public var appMode: AppMode
  /// Dźwięk alarmów i powiadomień (UX1 P3); domyślnie wyłączony.
  public var soundsOn: Bool
  /// Wybór stron pasa zapisany przez człowieka; nil = układ domyślny, pole `sides` nie trafia do pliku.
  public var sidesChoice: WidgetSides?
  /// Strony pasa; bez wyboru `WidgetSides.default` („Dots · Following”). Przypisanie zapisuje jawny wybór.
  public var sides: WidgetSides {
    get { sidesChoice ?? .default }
    set { sidesChoice = newValue }
  }
  /// Filtr projektu widgetu (FOLLOW §4); nil = „All”.
  public var filterProject: String?
  /// Głos odpowiedzi Glauki (§10); nil = wybór domyślny (`ReplyVoice.resolved`).
  public var replyVoice: ReplyVoice?
  /// Nasłuch po odpowiedzi Glauki (§10); domyślnie wyłączony (autopilot etap 1).
  public var keepListening = false
  /// Cała postać Glauki (lokalnie; dodatek Glauka); komentarze po zdarzeniach żyją w demonie.
  public var glaukaCharacter = false
  /// Legendy klawiszy widoczne; domyślnie ukryte.
  public var keyHints = false
  /// Skrót „Look”; nil = wyłączony.
  public var lookHotkey: GlaukaHotkey? = .default
  /// Galeria 1A (projekt §3): skrót pokaż/schowaj Glaukę; nil = wyłączony. Domyślnie ⌥G.
  public var toggleHotkey: GlaukaHotkey? = .toggleDefault
  /// Runda 3 (K2): skrót „Write”; nil = wyłączony. Domyślnie ⌃⌥G.
  public var writeHotkey: GlaukaHotkey? = .writeDefault
  /// Galeria 2A (projekt §5): Tab / ⇧Tab w polu Glauki obraca bęben perspektyw. Domyślnie włączone.
  public var drumTab = true
  /// Okna Glauki (karta, sowa, narożniki, biurko) poza zrzutami i udostępnianiem ekranu. Domyślnie wyłączone = widać.
  public var hideGlaukaFromCapture = false
  /// Znaki wysłane do ElevenLabs w dniu roboczym (§7.2).
  public var eleven = ElevenLabsBudget()

  public init(widgetEnabled: Bool = true, readAloud: Bool = true, readRemarks: Bool = false, cloudVoice: Bool = true,
              appMode: AppMode = .default, soundsOn: Bool = false, sides: WidgetSides? = nil,
              filterProject: String? = nil) {
    self.sidesChoice = sides
    self.filterProject = filterProject
    self.widgetEnabled = widgetEnabled
    self.readAloud = readAloud
    self.readRemarks = readRemarks
    self.cloudVoice = cloudVoice
    self.appMode = appMode
    self.soundsOn = soundsOn
  }

  public static let defaults = WidgetSettings()

  /// Odczyt odporny: brak pliku, zły JSON, zły typ pola → wartość domyślna tego pola; nieznane klucze pomijane.
  public static func decode(_ data: Data?) -> WidgetSettings {
    var s = WidgetSettings.defaults
    guard let data, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return s }
    if let v = o["widgetEnabled"] as? Bool { s.widgetEnabled = v }
    if let v = o["readAloud"] as? Bool { s.readAloud = v }
    if let v = o["readRemarks"] as? Bool { s.readRemarks = v }
    if let v = o["cloudVoice"] as? Bool { s.cloudVoice = v }
    if let v = o["appMode"] as? String, let m = AppMode(rawValue: v) { s.appMode = m }
    if let v = o["soundsOn"] as? Bool { s.soundsOn = v }
    if let v = o["sides"] as? String, let x = WidgetSides(rawValue: v) { s.sidesChoice = x }
    if let v = o["filterProject"] as? String, !v.isEmpty, v.count <= 64 { s.filterProject = v }
    if let v = o["replyVoice"] as? String, let r = ReplyVoice(rawValue: v) { s.replyVoice = r }
    if let v = o["keepListening"] as? Bool { s.keepListening = v }
    if let v = o["glaukaCharacter"] as? Bool { s.glaukaCharacter = v }
    if let v = o["keyHints"] as? Bool { s.keyHints = v }
    if let v = o["lookHotkey"] as? String { s.lookHotkey = v == "off" ? nil : (GlaukaHotkey.parse(v) ?? .default) }
    if let v = o["toggleHotkey"] as? String {
      s.toggleHotkey = v == "off" ? nil : (GlaukaHotkey.parse(v) ?? .toggleDefault)
    }
    if let v = o["writeHotkey"] as? String {
      s.writeHotkey = v == "off" ? nil : (GlaukaHotkey.parse(v) ?? .writeDefault)
    }
    if let v = o["drumTab"] as? Bool { s.drumTab = v }
    if let v = o["hideGlaukaFromCapture"] as? Bool { s.hideGlaukaFromCapture = v }
    // Dwa skróty Glauki nie mogą być równe: przy kolizji w pliku wygrywa Look, Show/Hide jest wyłączony.
    if s.toggleHotkey != nil, s.toggleHotkey == s.lookHotkey { s.toggleHotkey = nil }
    // Write ustępuje Look i Show/Hide (np. Look ustawiony na ⌃⌥G).
    if s.writeHotkey != nil, s.writeHotkey == s.lookHotkey || s.writeHotkey == s.toggleHotkey { s.writeHotkey = nil }
    if let d = o["elevenDay"] as? String, d.count == 10, let n = o["elevenChars"] as? Int, n >= 0 {
      s.eleven = ElevenLabsBudget(day: d, chars: n)
    }
    return s
  }

  /// JSON z posortowanymi kluczami (stabilny diff), zakończony nową linią.
  public func encoded() -> Data {
    var o: [String: Any] = ["version": WidgetSettings.version, "widgetEnabled": widgetEnabled,
                            "readAloud": readAloud, "readRemarks": readRemarks, "cloudVoice": cloudVoice,
                            "appMode": appMode.rawValue, "soundsOn": soundsOn]
    if let x = sidesChoice { o["sides"] = x.rawValue }
    if let f = filterProject, !f.isEmpty { o["filterProject"] = f }
    if let r = replyVoice { o["replyVoice"] = r.rawValue }
    if keepListening { o["keepListening"] = true }
    if glaukaCharacter { o["glaukaCharacter"] = true }
    if keyHints { o["keyHints"] = true }
    if lookHotkey != .default { o["lookHotkey"] = lookHotkey?.storage ?? "off" }
    if toggleHotkey != .toggleDefault { o["toggleHotkey"] = toggleHotkey?.storage ?? "off" }
    if writeHotkey != .writeDefault { o["writeHotkey"] = writeHotkey?.storage ?? "off" }
    if !drumTab { o["drumTab"] = false }
    if hideGlaukaFromCapture { o["hideGlaukaFromCapture"] = true }
    if !eleven.day.isEmpty { o["elevenDay"] = eleven.day; o["elevenChars"] = eleven.chars }
    var d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted])) ?? Data()
    d.append(0x0a)
    return d
  }
}

public extension WidgetSettings {
  /// Odczyt pliku z migracją: `sides` z pliku w wersji ≤ 5 nie jest wyborem (v3–v5 zapisywały pole zawsze),
  /// więc dostaje układ domyślny. Wybór zapisany od wersji 6 zostaje.
  static func load(_ data: Data?) -> WidgetSettings {
    var s = decode(data)
    let o = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    if let o, (o["version"] as? Int ?? 0) < 6 { s.sidesChoice = nil }
    return s
  }
}

/// Plik ustawień + obserwatorzy. Wołać z jednego wątku (w aplikacji: główny).
public final class WidgetSettingsStore {
  public let path: String
  public private(set) var value: WidgetSettings
  private var observers: [UUID: (WidgetSettings) -> Void] = [:]

  /// Ścieżka pliku w katalogu demona.
  public static func path(inDockDir dir: String) -> String {
    (dir as NSString).appendingPathComponent(WidgetSettings.fileName)
  }

  public init(path: String) {
    self.path = path
    value = WidgetSettings.load(FileManager.default.contents(atPath: path))
  }

  /// Zmiana; zapis i powiadomienie tylko, gdy wartość się zmieniła. Zwraca, czy zapis się udał (brak zmiany = true).
  @discardableResult
  public func update(_ change: (inout WidgetSettings) -> Void) -> Bool {
    var next = value
    change(&next)
    guard next != value else { return true }
    value = next
    let ok = write(next)
    for f in observers.values { f(next) }
    return ok
  }

  public func observe(_ f: @escaping (WidgetSettings) -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  public func removeObserver(_ id: UUID) { observers[id] = nil }

  /// Zapis atomowy, plik 0600, katalog 0700 (jak inne pliki demona).
  private func write(_ s: WidgetSettings) -> Bool {
    let url = URL(fileURLWithPath: path)
    let dir = url.deletingLastPathComponent().path
    do {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
      try s.encoded().write(to: url, options: .atomic)
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
      return true
    } catch {
      return false
    }
  }
}

/// Panel widgetu (w aplikacji: `WidgetController`, DT-4).
public protocol WidgetSwitching: AnyObject {
  func startWidget()
  func stopWidget()
}

/// Czytanie na głos (w aplikacji: `SpeechCoordinator`, DT-10 — te same nazwy pól).
public protocol SpeechSwitching: AnyObject {
  var enabled: Bool { get set }
  var readRemarks: Bool { get set }
}

/// Przeniesienie ustawień na żywe obiekty: pierwsze `apply` ustawia wszystko, kolejne tylko to, co się zmieniło.
public final class WidgetSettingsApplier {
  public weak var widget: WidgetSwitching?
  public weak var speech: SpeechSwitching?
  /// Widget wolno pokazać (onboarding zakończony, jest ekran z wcięciem — decyduje wołający).
  public var widgetAllowed: Bool {
    didSet { if oldValue != widgetAllowed, let last { applyWidget(last.widgetEnabled && widgetAllowed) } }
  }
  private var last: WidgetSettings?
  private var widgetOn: Bool?

  public init(widget: WidgetSwitching?, speech: SpeechSwitching?, widgetAllowed: Bool = true) {
    self.widget = widget
    self.speech = speech
    self.widgetAllowed = widgetAllowed
  }

  public func apply(_ s: WidgetSettings) {
    let first = last == nil
    if first || last?.readAloud != s.readAloud { speech?.enabled = s.readAloud }
    if first || last?.readRemarks != s.readRemarks { speech?.readRemarks = s.readRemarks }
    last = s
    applyWidget(s.widgetEnabled && widgetAllowed)
  }

  private func applyWidget(_ on: Bool) {
    guard widgetOn != on else { return }
    widgetOn = on
    if on { widget?.startWidget() } else { widget?.stopWidget() }
  }
}

// MARK: - ciała żądań do demona

/// Imię właściciela jak `normalizeOwnerName` w demonie (`settings-store.ts`): NFC, przycięte, 1–50 znaków, bez znaków
/// sterujących i formatujących; puste = usunięcie imienia (`null`).
public enum OwnerNameCheck: Equatable, Sendable {
  case clear
  case name(String)
  case invalid
}

public enum SettingsPatch {
  public static let ownerNameMax = 50
  public static let languages = ["pl", "en"]

  public static func checkOwnerName(_ raw: String) -> OwnerNameCheck {
    let s = raw.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return .clear }
    if s.unicodeScalars.count > ownerNameMax { return .invalid }
    let bad: Set<Unicode.GeneralCategory> = [.control, .format, .privateUse, .surrogate, .unassigned]
    if s.unicodeScalars.contains(where: { bad.contains($0.properties.generalCategory) }) { return .invalid }
    return .name(s)
  }

  /// `POST /api/config {"language": …}`; nieznany język → nil.
  public static func language(_ l: String) -> Data? {
    guard languages.contains(l) else { return nil }
    return json(["language": l])
  }

  /// `POST /api/config {"owner": {"name": …|null}}`; złe imię → nil (pole pokazuje błąd, nic nie wychodzi).
  public static func ownerName(_ raw: String) -> Data? {
    switch checkOwnerName(raw) {
    case .invalid: return nil
    case .clear: return json(["owner": ["name": NSNull()]])
    case let .name(n): return json(["owner": ["name": n]])
    }
  }

  /// `POST /api/settings {"glauka": …}` (DT-12: komentarze Glauki w demonie).
  public static func glauka(_ on: Bool) -> Data { json(["glauka": on]) ?? Data() }

  /// `POST /api/settings {"alarmSound": …}` (UX1 P3: dźwięk gra demon; aplikacja jest właścicielem ustawienia).
  public static func sounds(_ on: Bool) -> Data { json(["alarmSound": on]) ?? Data() }

  /// `glauka` z `GET /api/settings` (`{settings:{glauka}}`); nil = demon bez DT-12 (przełącznik wygaszony).
  public static func glauka(fromSettings data: Data) -> Bool? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let s = o["settings"] as? [String: Any] else { return nil }
    return s["glauka"] as? Bool
  }

  static func json(_ o: [String: Any]) -> Data? {
    try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
  }
}
