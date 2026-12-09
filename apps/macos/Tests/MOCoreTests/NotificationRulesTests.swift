// NotificationRulesTests (WP-ONBOARDING2 §8.1, pakiet M0): plik pomostowy `NotificationRules` — dekodowanie wzorca
// `GET /api/settings` demona (`{ok, master, settings}`, `core/dock-server.ts` → `DOCK_SETTINGS_DEFAULTS`), wartości
// domyślne przy braku pól, odrzucenie `true` jako liczby, ciała PATCH, etykiety i `turnPhrase` dla progów 0 / 30 s /
// 1 min. Do tego teksty i stan Settings › Notifications (`NotificationsPane`, §4.2) i lista sekcji Ustawień (D12).
import Foundation
import MOCore
import Testing

/// Kształt odpowiedzi `GET /api/settings` demona c0ac49c (pola spoza reguł zostają, dekoder je pomija).
private let wzorzec = """
{"ok": true, "master": true, "settings": {
  "ambientAfterMs": 1800000, "fluxAmbient": true, "theme": "dark", "accent": "#eb670f", "tone": "warm",
  "watermark": true, "companion": "supervisor", "pet": null,
  "list": {"sort": "recent", "layout": "scroll", "showClosed": true, "showTerminals": true},
  "laneWindow": "3h", "clock": "minimal", "notify": true, "terminalAppSend": false, "alarmSound": false,
  "attentionMinTurnMs": 60000, "glauka": true, "mineHideAfterMs": 14400000, "awayAfterMs": 300000}}
"""

private func json(_ d: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }

@Suite struct NotificationRulesTests {
  @Test func dekodujeWzorzecDemona() throws {
    let r = try #require(NotificationRules.decode(Data(wzorzec.utf8)))
    var withBanners = NotificationRules.defaults
    withBanners.banners = true
    #expect(r == withBanners, "the service's own notify wins")
    // Bez pola `notify` banery jak na nowej instalacji: wyłączone.
    #expect(NotificationRules.defaults.banners == false)
    #expect(NotificationRules.decode(Data(#"{"settings": {}}"#.utf8))?.banners == false)
    #expect(r.minTurnMs == 60_000 && r.banners && !r.sound && r.awayAfterMs == 300_000 && r.hideAfterMs == 14_400_000)
    let inny = try #require(NotificationRules.decode(Data("""
    {"settings": {"attentionMinTurnMs": 0, "notify": false, "alarmSound": true, "awayAfterMs": 0, "mineHideAfterMs": 0}}
    """.utf8)))
    #expect(inny == NotificationRules(minTurnMs: 0, banners: false, sound: true, awayAfterMs: 0, hideAfterMs: 0))
  }

  /// Model sprzątania (16.11): `settings.tidy` (nawet pusty) = nowy demon — próg ciszy z `tidy.idleMs` albo 30 min,
  /// `mineHideAfterMs` (4 h) już nie mówi o liście; bez `tidy` (stary demon) obowiązuje dawny próg.
  @Test func progCiszyZModeluSprzatania() throws {
    let stary = try #require(NotificationRules.decode(Data(wzorzec.utf8)))
    #expect(stary.quietMs == nil && stary.effectiveQuietMs == 14_400_000)
    let nowy = try #require(NotificationRules.decode(Data(#"{"settings": {"mineHideAfterMs": 14400000, "tidy": {}}}"#.utf8)))
    #expect(nowy.quietMs == 1_800_000 && nowy.effectiveQuietMs == 1_800_000 && nowy.hideAfterMs == 14_400_000)
    let nadpisany = try #require(NotificationRules.decode(Data(#"{"settings": {"tidy": {"idleMs": 600000, "recentMax": 4}}}"#.utf8)))
    #expect(nadpisany.effectiveQuietMs == 600_000)
    let zly = try #require(NotificationRules.decode(Data(#"{"settings": {"tidy": {"idleMs": true}}}"#.utf8)))
    #expect(zly.effectiveQuietMs == NotificationRules.tidyIdleDefaultMs)
  }

  @Test func brakPolIZlyTypDajaWartosciDomyslne() throws {
    #expect(NotificationRules.decode(Data(#"{"settings": {}}"#.utf8)) == .defaults)
    let zle = try #require(NotificationRules.decode(Data("""
    {"settings": {"attentionMinTurnMs": true, "notify": 1, "awayAfterMs": "x", "mineHideAfterMs": -5}}
    """.utf8)))
    #expect(zle == .defaults, "true nie jest liczbą, 1 nie jest Bool, ujemne odrzucone")
    #expect(NotificationRules.decode(Data("{".utf8)) == nil)
    #expect(NotificationRules.decode(Data(#"{"ok": true}"#.utf8)) == nil)
    #expect(NotificationRules.decode(Data(#"{"settings": {"attentionMinTurnMs": 99999999999}}"#.utf8))?.minTurnMs == 60_000)
  }

  @Test func cialaPatch() throws {
    #expect(json(NotificationRules.minTurnPatch(30_000))?["attentionMinTurnMs"] as? Int == 30_000)
    #expect(json(NotificationRules.minTurnPatch(30_000))?.count == 1)
    #expect(json(NotificationRules.bannersPatch(false))?["notify"] as? Bool == false)
    #expect(json(NotificationRules.awayPatch(900_000))?["awayAfterMs"] as? Int == 900_000)
    #expect(String(decoding: NotificationRules.bannersPatch(true), as: UTF8.self) == #"{"notify":true}"#)
  }

  @Test func etykietyIOpcje() {
    #expect(NotificationRules.minTurnOptions == [0, 30_000, 60_000, 120_000, 300_000])
    #expect(NotificationRules.awayOptions == [0, 300_000, 900_000])
    #expect(NotificationRules.minTurnOptions.map { NotificationRules.label(ms: $0) } == ["Always", "30 s", "1 min", "2 min", "5 min"])
    #expect(NotificationRules.label(ms: 90_000) == "90 s")
    #expect(NotificationRules.awayOptions.map { NotificationRules.awayLabel(ms: $0) } == ["Off", "5 min", "15 min"])
    func fraza(_ ms: Int) -> String {
      NotificationRules(minTurnMs: ms, banners: true, sound: false, awayAfterMs: 0, hideAfterMs: 0).turnPhrase
    }
    #expect(fraza(0) == "every turn")
    #expect(fraza(30_000) == "a turn of 30 s or more")
    #expect(fraza(60_000) == "a turn of 1 min or more")
  }

  // MARK: Settings › Notifications (§4.2)

  @Test func panelNotifications() {
    #expect(NotificationsPane.ruleTwo(minTurnMs: 60_000) == "Its turn took 1 min or more. Quick replies stay quiet.")
    #expect(NotificationsPane.ruleTwo(minTurnMs: 0) == "Every finished turn counts, even quick replies.")
    #expect(NotificationsPane.interruptCustom(ms: 45_000) == "Currently 45 s. Pick a value to change it.")
    #expect(NotificationsPane.selected(45_000, in: NotificationRules.minTurnOptions) == "")
    #expect(NotificationsPane.selected(60_000, in: NotificationRules.minTurnOptions) == "60000")
    #expect(NotificationsPane.minTurnOptions.map(\.label) == ["Any turn", "30 s", "1 min", "2 min", "5 min"])
    #expect(NotificationsPane.awayOptions.map(\.label) == ["Off", "5 min", "15 min"])
    // FOLLOW §2.5: jeden wiersz „Following” zamiast „Bells” i „Focus”.
    #expect(NotificationsPane.following(names: [])
            == "Nothing yet. Click the pin on a row, or drag a dot across the notch.")
    #expect(NotificationsPane.following(names: ["Main", "Docs"])
            == "Main, Docs. Click the pin on a row, or drag a dot across the notch.")
    #expect(NotificationsPane.following(bells: 1, focusNames: ["Main"])
            == "1 agent, Main. Click the pin on a row, or drag a dot across the notch.")
    #expect(NotificationsPane.ruleOne(follow: true) == "You follow it.")
    #expect(NotificationsPane.ruleOne(follow: false) == "You follow it, or it runs a workflow.")
    #expect(NotificationsPane.saveFailed == "Couldn't save. Is the agents service running?")
    #expect(NotificationsPane.serviceDown == "Agents service isn't running, so these can't change.")
    #expect(NotificationsPane.ruleIntro.hasSuffix("when both are true:"))
    #expect(NotificationsPaneState().shown == .defaults)
  }

  /// D12 + §4.2 + FOLLOW §5: boczna lista General, Customize, Notifications, Voice, [Superagent], Claude Code, moduleONE, About.
  @Test func listaSekcjiUstawien() {
    #expect(SettingsSection.visible(superagent: false).map(\.title)
            == ["General", "Glauka", "Models", "Customize", "Notifications", "Voice", "Claude Code", "Mode & device", "Plugins", "About"])
    #expect(SettingsSection.visible(superagent: true).map(\.title)
            == ["General", "Glauka", "Models", "Customize", "Notifications", "Voice", "Superagent", "Claude Code", "Mode & device", "Plugins", "About"])
    #expect(SettingsSection(rawValue: "notifications") == .notifications)
    #expect(ClaudePane.hooksRow(nil, skipped: false).subtitle == "Checking…")
  }
}
