// WidgetSettingsTests (DT-19; K0-79, K0-83, K0-86): ustawienia widgetu przeżywają restart (plik w katalogu demona,
// tylko wartości logiczne), wyłączenie widgetu zamyka panel bez restartu, wyłączenie czytania = syntezator wyłączony
// (zero `speak`), ciała `POST /api/config` i `POST /api/settings`, panel „moduleONE” (moduł opcjonalny) i „Claude Code”.
import Foundation
import Testing
@testable import MOCore

private final class AtrapaWidgetu: WidgetSwitching {
  var starty = 0, stopy = 0
  func startWidget() { starty += 1 }
  func stopWidget() { stopy += 1 }
}

/// Atrapa syntezatora z liczbą wypowiedzi: `say` mówi tylko przy `enabled` (jak `SpeechCoordinator`, DT-10).
private final class AtrapaMowy: SpeechSwitching {
  var enabled = true
  var readRemarks = true
  var wypowiedzi = 0
  func say() { if enabled { wypowiedzi += 1 } }
}

private func tmpPlik() -> String {
  let d = FileManager.default.temporaryDirectory.appendingPathComponent("mo-dt-onb-\(UUID().uuidString)")
  return d.appendingPathComponent("dock/widget-settings.json").path
}

@Suite struct WidgetSettingsTests {
  @Test func domyslneIOdpornyOdczyt() {
    #expect(WidgetSettings.defaults == WidgetSettings(widgetEnabled: true, readAloud: true, readRemarks: false))
    #expect(WidgetSettings.decode(nil) == .defaults)
    #expect(WidgetSettings.decode(Data("śmieci".utf8)) == .defaults)
    let s = WidgetSettings.decode(Data(#"{"widgetEnabled":false,"readAloud":"tak","nowe":1}"#.utf8))
    #expect(s == WidgetSettings(widgetEnabled: false, readAloud: true, readRemarks: false))
  }

  @Test func plikPrzezywaRestartIMaTylkoWartosciLogiczne() throws {
    let p = tmpPlik()
    defer { try? FileManager.default.removeItem(atPath: (p as NSString).deletingLastPathComponent) }
    let a = WidgetSettingsStore(path: p)
    #expect(a.value == .defaults)
    #expect(a.update { $0.widgetEnabled = false; $0.readAloud = false })
    let b = WidgetSettingsStore(path: p)                                   // „restart”
    #expect(b.value == WidgetSettings(widgetEnabled: false, readAloud: false, readRemarks: false))
    let o = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: p))) as? [String: Any])
    // `sides` tylko przy jawnym wyborze stron, `filterProject` tylko przy filtrze.
    #expect(Set(o.keys) == ["version", "widgetEnabled", "readAloud", "readRemarks", "cloudVoice", "appMode", "soundsOn"])
    // Bez treści: liczby i wartości logiczne, a tryb (UX1 P2) i strony (FOLLOW) to stałe z listy.
    #expect(o.filter { $0.key != "appMode" && $0.key != "sides" }.values.allSatisfy { $0 is NSNumber })
    #expect(o["sides"] == nil && b.value.sides == .default)
    #expect(o["version"] as? Int == 6)
    #expect((o["appMode"] as? String).flatMap(AppMode.init(rawValue:)) == .notchOnly)
    let perm = try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? Int
    #expect(perm == 0o600)
    #expect(WidgetSettingsStore.path(inDockDir: "/x/dock") == "/x/dock/widget-settings.json")
  }

  @Test func obserwatorTylkoPrzyZmianie() {
    let p = tmpPlik()
    defer { try? FileManager.default.removeItem(atPath: (p as NSString).deletingLastPathComponent) }
    let st = WidgetSettingsStore(path: p)
    var n = 0
    let id = st.observe { _ in n += 1 }
    st.update { $0.readAloud = true }                                      // bez zmiany
    #expect(n == 0 && !FileManager.default.fileExists(atPath: p))
    st.update { $0.readRemarks = true }
    #expect(n == 1)
    st.removeObserver(id)
    st.update { $0.readRemarks = false }
    #expect(n == 1)
  }

  @Test func wylaczenieWidgetuZamykaPanelBezRestartu() {
    let w = AtrapaWidgetu(), m = AtrapaMowy()
    let p = tmpPlik()
    defer { try? FileManager.default.removeItem(atPath: (p as NSString).deletingLastPathComponent) }
    let st = WidgetSettingsStore(path: p)
    let a = WidgetSettingsApplier(widget: w, speech: m)
    _ = st.observe { a.apply($0) }
    a.apply(st.value)
    #expect(w.starty == 1 && w.stopy == 0)
    st.update { $0.widgetEnabled = false }
    #expect(w.stopy == 1)
    st.update { $0.readAloud = false }                                     // inne pole — panel bez zmian
    #expect(w.starty == 1 && w.stopy == 1)
    st.update { $0.widgetEnabled = true }
    #expect(w.starty == 2)
    a.widgetAllowed = false                                                // np. onboarding w toku / brak wcięcia
    #expect(w.stopy == 2)
    a.widgetAllowed = true
    #expect(w.starty == 3)
  }

  @Test func wylaczenieCzytaniaToZeroWypowiedzi() {
    let m = AtrapaMowy()
    let a = WidgetSettingsApplier(widget: nil, speech: m)
    a.apply(WidgetSettings(readAloud: false))
    m.say()
    #expect(m.wypowiedzi == 0 && !m.enabled)
    #expect(!m.readRemarks)                                                // komentarze domyślnie nieczytane
    a.apply(WidgetSettings(readAloud: true, readRemarks: true))
    m.say()
    #expect(m.wypowiedzi == 1 && m.readRemarks)
  }

  @Test func cialaZadanDoDemona() throws {
    #expect(String(data: try #require(SettingsPatch.language("en")), encoding: .utf8) == #"{"language":"en"}"#)
    #expect(SettingsPatch.language("de") == nil)
    #expect(String(data: try #require(SettingsPatch.ownerName("  Tadeusz ")), encoding: .utf8) == #"{"owner":{"name":"Tadeusz"}}"#)
    #expect(String(data: try #require(SettingsPatch.ownerName("   ")), encoding: .utf8) == #"{"owner":{"name":null}}"#)
    #expect(SettingsPatch.ownerName(String(repeating: "a", count: 51)) == nil)
    #expect(SettingsPatch.ownerName("a\u{0007}b") == nil)
    #expect(SettingsPatch.ownerName("a\u{200B}b") == nil)                  // znak formatujący (Cf)
    #expect(SettingsPatch.checkOwnerName("Ze\u{0301}") == .name("Zé"))       // NFC
    #expect(String(data: SettingsPatch.glauka(false), encoding: .utf8) == #"{"glauka":false}"#)
    #expect(SettingsPatch.glauka(fromSettings: Data(#"{"ok":true,"settings":{"glauka":false}}"#.utf8)) == false)
    #expect(SettingsPatch.glauka(fromSettings: Data(#"{"ok":true,"settings":{"notify":true}}"#.utf8)) == nil)
  }

  // MARK: panele

  @Test func modulOpcjonalnyKolejnyWierszWygaszony() {
    // Artboard `Onb-Ustawienia-modul`: moduł podłączony, sterownik jest, Monitorowanie wejścia do nadania.
    var r = ModulePane.rows(ModulePaneInput(present: true, driver: .installed, inputMonitoring: .notDetermined))
    #expect(r.map(\.id) == ["module", "driver", "inputMonitoring", "touchTest"])
    #expect(r[0].trailing == .status("Connected", .ok, dot: true) && r[0].subtitle == "Connected over USB-C.")
    #expect(r[2].trailing == .button(OnbButton("Allow", action: .settings(.allowInputMonitoring))))
    #expect(r[3].look == .locked)
    // Bez modułu: brak modułu to nie błąd, sterownik nieaktywny.
    r = ModulePane.rows(ModulePaneInput(present: false, driver: .needsInstall(update: false), inputMonitoring: .notDetermined))
    #expect(r[0].trailing == .status("Not connected", .neutral, dot: false))
    #expect(r[1].look == .locked)
    #expect(r[1].trailing == .button(OnbButton("Install", style: .secondary, enabled: false, action: .settings(.installDriver))))
    #expect(!ModulePane.showsDisconnect(ModulePaneInput(present: false, driver: .installed, inputMonitoring: .allowed)))
    // Sterownik jako osobny przycisk (dawny krok 4).
    r = ModulePane.rows(ModulePaneInput(present: true, driver: .needsInstall(update: true), inputMonitoring: .notDetermined))
    #expect(r[1].trailing == .button(OnbButton("Update", action: .settings(.installDriver))))
    // Odmowa Monitorowania wejścia → „Open Settings”; wszystko gotowe → test dotyku aktywny.
    r = ModulePane.rows(ModulePaneInput(present: true, driver: .installed, inputMonitoring: .denied))
    #expect(r[2].trailing == .button(OnbButton("Open Settings", style: .secondary, action: .settings(.openInputMonitoringSettings))))
    r = ModulePane.rows(ModulePaneInput(present: true, driver: .installed, inputMonitoring: .allowed))
    #expect(r[3].trailing == .button(OnbButton("Start", style: .secondary, action: .settings(.touchTest))) && r[3].look == .normal)
    #expect(ModulePane.driverRow(from: .running(version: "1"), installing: false) == .installed)
    #expect(ModulePane.driverRow(from: .notInstalled, installing: true) == .installing)
  }

  @Test func panelClaudeCode() {
    #expect(ClaudePane.hooksRow(HooksVerdict(state: .current), skipped: false).trailing == .status("Connected", .ok, dot: true))
    #expect(ClaudePane.hooksRow(HooksVerdict(state: .outdated), skipped: false).trailing
      == .button(OnbButton("Update Hooks…", action: .settings(.updateHooks))))
    #expect(ClaudePane.hooksRow(HooksVerdict(state: .failed), skipped: false).trailing
      == .button(OnbButton(ClaudePane.failedButton, style: .secondary, action: .settings(.openStatus))))    // WP-ONBOARDING2
    #expect(ClaudePane.hooksRow(nil, skipped: false).subtitle == "Checking…")
    #expect(SettingsSection.allCases.map(\.title)
            == ["General", "Glauka", "Models", "Customize", "Notifications", "Voice", "Superagent", "Claude Code", "Remote access", "Multiplayer", "Mode & device", "Plugins", "About"])     // WP-ONBOARDING2 §4.2, FOLLOW §5, WP-REMOTE §11, F4-APP
  }
}
