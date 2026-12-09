// Sejf: ekran „settings” okna „secrets” — główny przełącznik (prośby agentów), czas domyślny, zachowanie przy blokadzie
// ekranu, Touch ID przy zgodzie, instalacja polecenia `mo` (na żądanie użytkownika), nakładka `op` (wyłączona, opis),
// „revoke all”. Ustawienia w pęku kluczy (`settings-v1`). Włączenie próśb agentów, wyłączenie Touch ID przy zgodzie
// i powrót do „keep access” przy blokadzie podnoszą zaufanie: ⌘↵ albo drugi klik w wiersz z fokusem. Nieudany zapis
// zostaje widoczny pod ekranem.
import AppKit
import MOCore
import SwiftUI

enum VaultSettingsView {
  /// Ścieżka w pakiecie — ta sama, którą kopiuje make-app.sh (strażnik w scripts/testy.sh).
  static let launcherInBundle = "Contents/Resources/vault/mo-launcher.sh"

  static var moTarget: String { NSHomeDirectory() + "/.local/bin/mo" }

  /// `~/.local/bin/mo` = cienki skrypt wołający `mo` z pakietu aplikacji. Tylko na gest użytkownika.
  static func installMo() -> String {
    let launcher = Bundle.main.bundlePath + "/" + Self.launcherInBundle
    guard FileManager.default.isExecutableFile(atPath: launcher) else { return "This build has no mo command inside." }
    let script = "#!/bin/sh\nexec \"\(launcher)\" \"$@\"\n"
    do {
      try FileManager.default.createDirectory(atPath: (moTarget as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try script.write(toFile: moTarget, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: moTarget)
      return "Installed at " + (moTarget as NSString).abbreviatingWithTildeInPath
    } catch {
      return "Couldn't write " + (moTarget as NSString).abbreviatingWithTildeInPath + "."
    }
  }
}

extension VaultScreens {
  static let savedNot = "Couldn't save to the keychain. This setting lasts until modularOS quits."

  static func settings(_ m: VaultWindowModel) -> VaultLayout {
    let c = m.controller
    let s = c.settings
    let mo = (VaultSettingsView.moTarget as NSString).abbreviatingWithTildeInPath
    var items: [VaultItem] = []
    // Główny przełącznik — domyślnie wyłączony; bez niego usługa nie dostaje klucza, a `mo` kończy kodem 123.
    items.append(.row(VaultRow("set:enabled", "let coding agents ask", value: s.enabled ? "on" : "off",
                               deliberate: !s.enabled,
                               help: s.enabled ? "Turning it off revokes every active grant."
                                 : "Agents on this Mac can ask for a secret. Each request waits for your click under the notch.",
                               verb: s.enabled ? "turn off" : "turn on")))
    items.append(.row(VaultRow("set:ttl", VaultCopy.defaultDuration.lowercased(), value: VaultCopy.duration(s.defaultTtl),
                               verb: "change")))
    // Powrót do „keep access” (dostęp trwa przy zablokowanym ekranie) obniża ochronę: ⌘↵ albo drugi klik.
    let weaker = next(VaultLockPolicy.allCases, after: s.onLock) == .keep
    items.append(.row(VaultRow("set:lock", VaultCopy.whenLocked.lowercased(), value: VaultCopy.lockPolicy(s.onLock).lowercased(),
                               deliberate: weaker, help: weaker ? "Next: keep access while the screen is locked." : "",
                               verb: "change")))
    items.append(.row(VaultRow("set:touchid", "require Touch ID to allow", value: s.touchIDToAllow ? "on" : "off",
                               deliberate: s.touchIDToAllow,
                               help: s.touchIDToAllow ? "Without it, 15 min and 1 h are allowed with a click; 8 h, 24 h, "
                                 + "project scope and terminal commands still ask for Touch ID." : "",
                               verb: s.touchIDToAllow ? "turn off" : "turn on")))
    items.append(.row(VaultRow("set:mo", "install the mo command", value: m.installNote ?? mo, help: VaultSettingsView.moTarget,
                               verb: "install")))
    items.append(.row(VaultRow("set:op", "use mo for op commands", value: "off", help: VaultCopy.opShimLater, enabled: false)))
    items.append(.row(VaultRow("set:revokeAll", VaultCopy.revokeAll.lowercased(), value: "\(c.activeCount) active",
                               enabled: c.activeCount > 0, verb: "revoke all")))
    return VaultLayout(header: WindowHeader(path: [windowName, "settings"], value: s.enabled ? "on" : "off"), items: items,
                       fallback: "set:enabled")
  }

  static func setting(_ id: String, _ m: VaultWindowModel) {
    let c = m.controller
    var n = c.settings
    switch id {
    case "set:enabled": n.enabled.toggle()
    case "set:ttl": n.defaultTtl = next(VaultLimits.durations, after: n.defaultTtl)
    case "set:lock": n.onLock = next(VaultLockPolicy.allCases, after: n.onLock)
    case "set:touchid": n.touchIDToAllow.toggle()
    case "set:mo": m.installNote = VaultSettingsView.installMo(); return
    case "set:revokeAll": c.revokeAll(); return
    default: return
    }
    // Pokazany stan = stan faktyczny: nieudany zapis zostaje widoczny (ustawienie działa do końca tej sesji).
    m.note = c.setSettings(n) ? nil : (savedNot, .failed)
  }

  static func next<T: Equatable>(_ all: [T], after v: T) -> T {
    guard let i = all.firstIndex(of: v) else { return all[0] }
    return all[(i + 1) % all.count]
  }
}
