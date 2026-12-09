// Skrót „Look” Glauki (autopilot etap 1, projekt §4 „Skrót ⌥V”; doprecyzowanie koordynatora 1): domyślnie ⌥V,
// zmienialny w Ustawieniach (krótka lista bezpiecznych kombinacji, zapis w `widget-settings.json` jako `lookHotkey`).
// Zarejestrowany skrót globalny zabiera znak, który ta kombinacja wpisuje na bieżącym układzie klawiatury — sonda
// 17.11: na „Polski Pro” ⌥V wpisuje √ (nie „, jak zakładał projekt). Aplikacja sprawdza znak przy rejestracji (UCKeyTranslate, bez
// wciskania klawiszy; warstwa AppKit/Carbon) i mówi raz: `takesCharacterSentence`. Czyste typy, bez Carbon.
import Foundation

public struct GlaukaHotkey: Equatable, Sendable, Identifiable {
  /// Wirtualny kod klawisza (kVK_ANSI_*), niezależny od układu.
  public var keyCode: UInt32
  public var option: Bool
  public var command: Bool
  public var control: Bool
  public var shift: Bool

  public init(keyCode: UInt32, option: Bool = false, command: Bool = false, control: Bool = false, shift: Bool = false) {
    self.keyCode = keyCode
    self.option = option
    self.command = command
    self.control = control
    self.shift = shift
  }

  /// kVK_ANSI_V = 0x09, kVK_ANSI_G = 0x05, kVK_ANSI_L = 0x25, kVK_Space = 0x31.
  public static let optionV = GlaukaHotkey(keyCode: 0x09, option: true)
  public static let controlOptionV = GlaukaHotkey(keyCode: 0x09, option: true, control: true)
  public static let commandShiftL = GlaukaHotkey(keyCode: 0x25, command: true, shift: true)
  public static let controlOptionG = GlaukaHotkey(keyCode: 0x05, option: true, control: true)
  public static let `default` = optionV
  /// Galeria 1A (projekt §3): drugi skrót — pokaż/schowaj Glaukę, domyślnie ⌥G.
  public static let optionG = GlaukaHotkey(keyCode: 0x05, option: true)
  public static let toggleDefault = optionG
  /// Runda 3 (K2): trzeci skrót — „Write” (pole pisania przy postaci), domyślnie ⌃⌥G.
  public static let writeDefault = controlOptionG
  public static let writeId: UInt32 = 3
  public static let sameAsWrite = "Already used for Write."

  /// Odmowa skrótu równego skrótowi Write (nil = wolno).
  public static func conflictWithWrite(_ hk: GlaukaHotkey?, write: GlaukaHotkey?) -> String? {
    guard let hk, let write, hk == write else { return nil }
    return sameAsWrite
  }

  /// Podpis wiersza „Write shortcut” w Ustawieniach › Glauka.
  public static func writeSub(_ hk: GlaukaHotkey?) -> String {
    guard let hk else { return "No shortcut. Hover over Glauka and click Write." }
    return "\(hk.display) opens the field to write to Glauka."
  }

  /// Podpowiedź przycisku Write przy postaci: ze skrótem z ustawień albo samo słowo.
  public static func writeHelp(_ display: String?) -> String {
    guard let d = display, !d.isEmpty else { return "Write" }
    return "Write \(d)"
  }
  /// `EventHotKeyID.id` dwóch skrótów Glauki (jeden podpis „GLKA”, rozróżnienie po `id`).
  public static let lookId: UInt32 = 1
  public static let toggleId: UInt32 = 2
  /// Esc na czas pytania o sekret na zrzucie (`GlaukaLoopKeyPolicy.escapeEverywhere`), bez modyfikatorów.
  public static let escapeId: UInt32 = 4
  public static let escape = GlaukaHotkey(keyCode: 53)
  public static let sameAsLook = "Already used for Look."
  public static let sameAsToggle = "Already used for Show and hide."

  /// Odmowa skrótu równego drugiemu skrótowi Glauki (nil = wolno). `other` = skrót drugiej akcji.
  public static func conflict(_ hk: GlaukaHotkey?, other: GlaukaHotkey?, otherIsLook: Bool) -> String? {
    guard let hk, let other, hk == other else { return nil }
    return otherIsLook ? sameAsLook : sameAsToggle
  }

  /// Podpis wiersza „Show and hide shortcut” w Ustawieniach › Glauka.
  public static func toggleSub(_ hk: GlaukaHotkey?, typed: String?) -> String {
    guard let hk else { return "No shortcut. Use the menu bar to show or hide Glauka." }
    if hk.takesCharacterSentence(typed: typed) != nil, let t = typed {
      return "\(hk.display) types \(t) on this keyboard. Glauka takes it now."
    }
    return "\(hk.display) shows or hides Glauka."
  }

  /// Zdanie, gdy rejestracja odmówiła (kombinacja zajęta przez inny program albo system).
  public func takenSentence() -> String { "\(display) is taken by another app. Pick another." }
  /// Wybór w Ustawieniach (kolejność wiersza) + „Off” osobno (`nil` w ustawieniach = wyłączony).
  public static let choices: [GlaukaHotkey] = [optionV, controlOptionV, controlOptionG, commandShiftL]

  /// `opt+v`, `ctrl+opt+v`… (zapis w pliku ustawień; bez treści użytkownika).
  public var id: String { storage }

  public var storage: String {
    var p: [String] = []
    if control { p.append("ctrl") }
    if option { p.append("opt") }
    if shift { p.append("shift") }
    if command { p.append("cmd") }
    p.append(GlaukaHotkey.keyName(keyCode) ?? String(keyCode))
    return p.joined(separator: "+")
  }

  public static func parse(_ s: String) -> GlaukaHotkey? {
    choices.first { $0.storage == s } ?? GlaukaShortcutKeys.parse(s)        // F4-APP: skrót z pola nagrywania
  }

  /// „⌃⌥V” — kolejność symboli jak w menu macOS.
  public var display: String {
    (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
      + (GlaukaHotkey.keyName(keyCode)?.uppercased() ?? "?")
  }

  /// Maska modyfikatorów Carbon (cmdKey 0x100, shiftKey 0x200, optionKey 0x800, controlKey 0x1000).
  public var carbonModifiers: UInt32 {
    (command ? 0x100 : 0) | (shift ? 0x200 : 0) | (option ? 0x800 : 0) | (control ? 0x1000 : 0)
  }

  static func keyName(_ code: UInt32) -> String? {
    GlaukaShortcutKeys.names[code]                                         // F4-APP: litery i cyfry ANSI
  }

  /// Znak, który kombinacja wpisuje na bieżącym układzie, zabiera skrót: zdanie raz przy rejestracji. Znaki
  /// niewidoczne (sterujące, puste) i skróty z ⌘/⌃ (nie wpisują tekstu) — bez zdania.
  public func takesCharacterSentence(typed: String?) -> String? {
    guard !command, !control, let t = typed, let c = t.unicodeScalars.first, t.unicodeScalars.count == 1,
          c.value >= 0x20, c.value != 0x7f, !CharacterSet.whitespacesAndNewlines.contains(c) else { return nil }
    return "\(display) types \(t) on this keyboard. Glauka takes it now. Change in Settings."
  }

  /// Z17a: podpis pola skrótu w Ustawieniach (dwa zdania i podpowiedź, jak zmienić); nil, gdy skrót nic nie wpisuje.
  public func settingsSentence(typed: String?) -> String? {
    guard takesCharacterSentence(typed: typed) != nil, let t = typed else { return nil }
    return "\(display) types \(t) on this keyboard. While Glauka uses it, that key no longer types \(t). "
      + "Click the field to record another shortcut."
  }
}

/// Wynik rejestracji skrótu (do Ustawień i raportu sondy; klasy, bez treści).
public enum GlaukaHotkeyStatus: Equatable, Sendable {
  case off
  case registered(takes: String?)
  /// `RegisterEventHotKey` odmówił (kombinacja zajęta przez inny program albo system).
  case failed(code: Int32)

  public var sentence: String? {
    switch self {
    case .off: return nil
    case let .registered(t): return t
    case .failed: return "This shortcut is taken by another app. Pick another one."
    }
  }
}

// MARK: - F3-APP: kiedy rejestrować i co powiedzieć (zmiana i kolizja skrótu)

/// Co aplikacja ma zrobić ze skrótem po zmianie ustawienia albo możliwości usługi. Bez `commander.glauka.draft`
/// (stara usługa) skrótu NIE rejestruje (projekt §13). Zdanie o zabranym znaku i o kolizji pada raz na kombinację.
public struct GlaukaHotkeyPlan: Equatable, Sendable {
  public enum Step: Equatable, Sendable {
    case none
    case register(GlaukaHotkey)
    case unregister
  }

  public private(set) var registered: GlaukaHotkey?
  /// Kombinacje, o których zdanie już padło.
  public private(set) var announced: Set<String> = []
  /// Ostatnia kolizja (kombinacja zajęta przez inny program albo system).
  public private(set) var collided: GlaukaHotkey?

  public init() {}

  public static func desired(setting: GlaukaHotkey?, draftAvailable: Bool) -> GlaukaHotkey? {
    draftAvailable ? setting : nil
  }

  public mutating func update(setting: GlaukaHotkey?, draftAvailable: Bool) -> Step {
    let want = GlaukaHotkeyPlan.desired(setting: setting, draftAvailable: draftAvailable)
    if want == registered { return .none }
    if want == nil { registered = nil; return .unregister }
    if want == collided {
      guard registered != nil else { return .none }
      registered = nil
      return .unregister
    }
    return want.map { .register($0) } ?? .none
  }

  /// Wynik rejestracji → zdanie do pokazania (raz na kombinację) albo nil.
  public mutating func registered(_ hk: GlaukaHotkey, status: GlaukaHotkeyStatus) -> String? {
    switch status {
    case .off:
      registered = nil
      return nil
    case .registered:
      registered = hk
      collided = nil
    case .failed:
      registered = nil
      collided = hk
    }
    guard let s = status.sentence, !announced.contains(hk.storage) else { return nil }
    announced.insert(hk.storage)
    return s
  }
}
