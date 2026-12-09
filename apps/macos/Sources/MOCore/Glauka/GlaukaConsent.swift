// Autopilot Glauki, etap 1, pakiet F4-APP (projekt §4 w. 11–12): zgody zbierane raz, pole nagrywania skrótu „Look”
// i ustawienie „Never send images”. Czyste typy; arkusz i prośby systemowe są w aplikacji (GlaukaPermissionsSheet).
// Zasada: prośba systemowa pada WYŁĄCZNIE po kliknięciu „Allow” w arkuszu. Pętla ⌥V nigdy nie prosi sama: bez zgody
// mówi zdanie (`GlaukaLook.noPermission`), a arkusz pokazuje się raz, przy pierwszym Talk albo Look.
import Foundation

// MARK: - zgody

public enum GlaukaConsentUse: String, Sendable { case talk, look }

public enum GlaukaConsentItem: String, CaseIterable, Sendable, Identifiable {
  case microphone, speech, screen
  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .microphone: return "Microphone"
    case .speech: return "Speech Recognition"
    case .screen: return "Screen Recording"
    }
  }

  public var why: String {
    switch self {
    case .microphone: return "So Glauka hears you when you click her."
    case .speech: return "Turns your words into text on this Mac."
    case .screen: return "Lets her look at the window in front when you press the Look shortcut."
    }
  }
}

/// Stan jednej zgody, tak jak go widzi arkusz (bez monitu systemowego).
public enum GlaukaConsentStatus: Equatable, Sendable {
  case allowed
  case notAsked
  /// Odmowa albo blokada: tylko Ustawienia systemowe.
  case denied
  /// Nagrywanie ekranu nadane, działa po ponownym uruchomieniu aplikacji.
  case needsRelaunch
}

public struct GlaukaConsentRow: Equatable, Sendable, Identifiable {
  public enum Button: Equatable, Sendable { case allow, openSettings, none }
  public var item: GlaukaConsentItem
  public var status: GlaukaConsentStatus
  public var id: String { item.rawValue }

  public var statusText: String {
    switch status {
    case .allowed: return "Allowed"
    case .notAsked: return "Not yet"
    case .denied: return "Off"
    case .needsRelaunch: return "After restart"
    }
  }

  public var button: Button {
    switch status {
    case .allowed, .needsRelaunch: return .none
    case .notAsked: return .allow
    case .denied: return .openSettings
    }
  }
}

public enum GlaukaConsent {
  public static let title = "Before Glauka listens and looks"
  public static let lead = "Three permissions, asked once. Nothing is recorded until you click her or press the Look shortcut."
  public static let relaunchSentence = "Screen Recording starts working after modularOS restarts. Restart now or later — Talk works either way."

  /// Wszystkie trzy naraz, niezależnie od tego, czy pierwsze było Talk czy Look (zbierane raz).
  public static func rows(_ s: [GlaukaConsentItem: GlaukaConsentStatus]) -> [GlaukaConsentRow] {
    GlaukaConsentItem.allCases.map { GlaukaConsentRow(item: $0, status: s[$0] ?? .notAsked) }
  }

  /// Arkusz przy pierwszym użyciu: tylko gdy jeszcze go nie było i czegoś brakuje.
  public static func needsSheet(_ s: [GlaukaConsentItem: GlaukaConsentStatus], shownBefore: Bool) -> Bool {
    !shownBefore && GlaukaConsentItem.allCases.contains { (s[$0] ?? .notAsked) != .allowed }
  }

  public static func needsRelaunch(_ s: [GlaukaConsentItem: GlaukaConsentStatus]) -> Bool { s[.screen] == .needsRelaunch }

  /// Czy to użycie może ruszyć: Talk = mikrofon + mowa; Look = nagrywanie ekranu (mikrofon opcjonalny, idzie sam zrzut).
  public static func ready(_ use: GlaukaConsentUse, _ s: [GlaukaConsentItem: GlaukaConsentStatus]) -> Bool {
    switch use {
    case .talk: return s[.microphone] == .allowed && s[.speech] == .allowed
    case .look: return s[.screen] == .allowed
    }
  }
}

// MARK: - preferencje Glauki poza WidgetSettings

/// Ustawienia F4-APP trzymane w `UserDefaults` (domena aplikacji; w testach własny `suiteName`).
public final class GlaukaDeskPrefs: @unchecked Sendable {
  public static let shared = GlaukaDeskPrefs(defaults: .standard)
  static let neverImagesKey = "glauka.neverSendImages"
  static let consentShownKey = "glauka.consentShown"
  static let deskFrameKey = "glauka.deskFrame"
  let defaults: UserDefaults

  public init(defaults: UserDefaults) { self.defaults = defaults }

  /// „Never send images”: Look wysyła sam tekst odczytany lokalnie (Vision), bez obrazu. Domyślnie wyłączone.
  public var neverSendImages: Bool {
    get { defaults.bool(forKey: GlaukaDeskPrefs.neverImagesKey) }
    set { defaults.set(newValue, forKey: GlaukaDeskPrefs.neverImagesKey) }
  }

  public var consentShown: Bool {
    get { defaults.bool(forKey: GlaukaDeskPrefs.consentShownKey) }
    set { defaults.set(newValue, forKey: GlaukaDeskPrefs.consentShownKey) }
  }

  public var deskFrame: CGRect? {
    get { defaults.string(forKey: GlaukaDeskPrefs.deskFrameKey).map { NSCoderRect.parse($0) } ?? nil }
    set { defaults.set(newValue.map(NSCoderRect.string), forKey: GlaukaDeskPrefs.deskFrameKey) }
  }

  /// Tryb obrazu dla `look` w szkicu: usługa tekstowa albo „Never send images” = bez obrazu.
  public static func noImage(serviceLook: String?, neverSendImages: Bool) -> Bool { serviceLook == "text" || neverSendImages }
}

enum NSCoderRect {
  static func string(_ r: CGRect) -> String { "\(Int(r.minX)) \(Int(r.minY)) \(Int(r.width)) \(Int(r.height))" }
  static func parse(_ s: String) -> CGRect? {
    let p = s.split(separator: " ").compactMap { Double($0) }
    guard p.count == 4, p[2] > 0, p[3] > 0 else { return nil }
    return CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
  }
}

// MARK: - pole nagrywania skrótu

public enum GlaukaShortcutKeys {
  /// Kody klawiszy ANSI (Carbon kVK_ANSI_*) dla liter i cyfr.
  public static let names: [UInt32: String] = [
    0x00: "a", 0x0B: "b", 0x08: "c", 0x02: "d", 0x0E: "e", 0x03: "f", 0x05: "g", 0x04: "h", 0x22: "i", 0x26: "j",
    0x28: "k", 0x25: "l", 0x2E: "m", 0x2D: "n", 0x1F: "o", 0x23: "p", 0x0C: "q", 0x0F: "r", 0x01: "s", 0x11: "t",
    0x20: "u", 0x09: "v", 0x0D: "w", 0x07: "x", 0x10: "y", 0x06: "z",
    0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
  ]

  public static func code(for name: String) -> UInt32? { names.first { $0.value == name }?.key }

  public enum Recorded: Equatable, Sendable {
    case ok(GlaukaHotkey)
    /// Sam klawisz albo sam ⇧: wpisywałby tekst.
    case needsModifier
    /// ⌘+litera (bez ⌃/⌥/⇧): zabrałby skrót programom (⌘C, ⌘V…).
    case reserved
    case unsupportedKey
  }

  /// Wynik naciśnięcia w polu nagrywania (Esc i Delete obsługuje widok).
  public static func record(keyCode: UInt32, option: Bool, command: Bool, control: Bool, shift: Bool) -> Recorded {
    guard names[keyCode] != nil else { return .unsupportedKey }
    guard option || command || control else { return .needsModifier }
    if command && !option && !control && !shift { return .reserved }
    return .ok(GlaukaHotkey(keyCode: keyCode, option: option, command: command, control: control, shift: shift))
  }

  public static func sentence(_ r: Recorded) -> String? {
    switch r {
    case .ok: return nil
    case .needsModifier: return "Add ⌥, ⌃ or ⌘ to the key."
    case .reserved: return "⌘ with one letter belongs to apps. Add ⌥, ⌃ or ⇧."
    case .unsupportedKey: return "Use a letter or a digit."
    }
  }

  /// `storage` → skrót (np. „ctrl+opt+k”), z tymi samymi regułami co nagrywanie.
  public static func parse(_ s: String) -> GlaukaHotkey? {
    let parts = s.split(separator: "+").map(String.init)
    guard let key = parts.last, let code = code(for: key) else { return nil }
    let mods = Set(parts.dropLast())
    guard mods.isSubset(of: ["ctrl", "opt", "shift", "cmd"]), mods.count == parts.count - 1 else { return nil }
    if case let .ok(hk) = record(keyCode: code, option: mods.contains("opt"), command: mods.contains("cmd"),
                                 control: mods.contains("ctrl"), shift: mods.contains("shift")) { return hk }
    return nil
  }
}
