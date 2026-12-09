// HealthSummaryTests (WP-ONBOARDING2 §4.1): każdy poziom każdego wiersza „Is it working” z tekstem i naprawą, werdykt
// (info się nie liczy), brak `health.device` poza trybem urządzenia, kolejność wierszy, „Your setup”.
import Foundation
import MOCore
import Testing

private func wiersz(_ id: String, _ i: HealthInput) -> StatusRow? { HealthSummary.rows(i).first { $0.id == "health." + id } }

private func w(_ id: String, _ i: HealthInput) -> (StatusLevel?, String?, StatusFix?) {
  let r = wiersz(id, i)
  return (r?.level, r?.detail, r?.fix)
}

@Suite struct HealthSummaryTests {
  @Test func kolejnoscIGrupa() {
    let r = HealthSummary.rows(HealthInput())
    #expect(r.map(\.id) == ["health.service", "health.claude", "health.hooks", "health.terminal", "health.obsidian",
                            "health.widget", "health.voice"])
    #expect(r.allSatisfy { $0.group == .health })
    #expect(r.map(\.label) == ["Agents service", "Claude Code", "Agent hooks", "Jump to terminal", "Obsidian plugin",
                               "Widget in the notch", "Voice"])
    let d = HealthSummary.rows(HealthInput(device: .absent))
    #expect(d.last?.id == "health.device" && d.last?.label == "moduleONE device")
  }

  @Test func uslugaAgentow() {
    #expect(w("service", HealthInput(service: .running)) == (.ok, "Running.", nil))
    #expect(w("service", HealthInput(service: .starting)) == (.warn, "Starting…", nil))
    #expect(w("service", HealthInput(service: .stopped)) == (.fail, "Stopped. Nothing reaches the widget until it runs.", .retryDaemon))
    #expect(w("service", HealthInput(service: .portTaken(port: 47823))) == (.fail, "Port 47823 is taken by another program.", .retryDaemon))
    #expect(HealthService.from(nil, reachable: true) == .running)
    #expect(HealthService.from(nil, reachable: false) == .stopped)
    #expect(HealthService.from(.starting, reachable: false) == .starting)
    #expect(HealthService.from(.stopped, reachable: false) == .stopped)
    #expect(HealthService.from(.portConflict(PortHolder(port: 47823)), reachable: false) == .portTaken(port: 47823))
  }

  @Test func claudeCode() {
    #expect(w("claude", HealthInput(claude: .installed(version: "2.1.303"))) == (.ok, "Installed, version 2.1.303.", nil))
    #expect(w("claude", HealthInput(claude: .tooOld(version: "1.0.2")))
            == (.warn, "Version 1.0.2 is older than modularOS needs. Run claude update.", nil))
    // Bez Claude Code (Mac tylko z Codexem) to informacja, nie błąd: widget działa, Glauka i doradcy czekają.
    #expect(w("claude", HealthInput(claude: .missing)) == (.info, "Not on this Mac. Glauka and advisors can use Codex instead.", .copyClaudeInstall))
    #expect(w("claude", HealthInput(claude: .checking)) == (.info, "Checking…", nil))
  }

  @Test func hooki() {
    #expect(w("hooks", HealthInput(hooks: .current, hooksLastEvent: "11:40")) == (.ok, "Connected. Last event 11:40.", nil))
    #expect(w("hooks", HealthInput(hooks: .current)) == (.ok, "Connected. Waiting for the first session.", nil))
    #expect(w("hooks", HealthInput(hooks: .outdated))
            == (.warn, "Out of date after an app update. New sessions won't report until you update.", .updateHooks))
    #expect(w("hooks", HealthInput(hooks: .missing)) == (.warn, "Not installed. The widget stays empty.", .installHooks))
    #expect(w("hooks", HealthInput(hooks: .skipped)) == (.info, "Skipped during setup.", .installHooks))
    #expect(w("hooks", HealthInput(hooks: .failed)) == (.fail, "Something is off. Details show what.", .recheckHooks))
    #expect(w("hooks", HealthInput(hooks: nil)) == (.info, "Checking…", nil))
  }

  @Test func terminalObsidianWidgetGlos() {
    #expect(w("terminal", HealthInput(automation: .allowed)) == (.ok, "Clicking an agent opens its Terminal tab.", nil))
    #expect(w("terminal", HealthInput(automation: .notAsked)) == (.info, "macOS will ask the first time you click an agent.", nil))
    #expect(w("terminal", HealthInput(automation: .denied)) == (.warn, "macOS blocks modularOS from controlling Terminal.", .openPrivacySettings))
    #expect(w("obsidian", HealthInput(pluginTabs: 1)) == (.ok, "Connected · 1 tab.", nil))
    #expect(w("obsidian", HealthInput(pluginTabs: 4)) == (.ok, "Connected · 4 tabs.", nil))
    #expect(w("obsidian", HealthInput(pluginTabs: nil)) == (.info, "Not connected. Optional — agents in Terminal show under Recent.", nil))
    #expect(w("widget", HealthInput(widget: .on)) == (.ok, "On, next to the camera.", nil))
    #expect(w("widget", HealthInput(widget: .noNotch)) == (.info, "This screen has no notch. The widget sits at the top center of the screen instead.", nil))
    #expect(w("widget", HealthInput(widget: .off)) == (.info, "Turned off in Settings.", .enableWidget))
    #expect(w("voice", HealthInput(microphone: .allowed)) == (.ok, "Microphone allowed. Mac voice.", nil))
    #expect(w("voice", HealthInput(microphone: .allowed, cloudVoice: true)) == (.ok, "Microphone allowed. Cloud voice.", nil))
    #expect(w("voice", HealthInput(microphone: .notAsked)) == (.info, "Off. Allow the microphone to talk to Glauka.", .openPrivacySettings))
    #expect(w("voice", HealthInput(microphone: .denied)) == (.warn, "Microphone is blocked for modularOS.", .openPrivacySettings))
    #expect(HealthPermission.from(.restricted) == .denied && HealthPermission.from(.notAllowed) == .notAsked)
  }

  @Test func modulTylkoWTrybieUrzadzenia() {
    #expect(wiersz("device", HealthInput(device: nil)) == nil)
    #expect(w("device", HealthInput(device: .okDirect)) == (.ok, "Connected, image on.", nil))
    #expect(w("device", HealthInput(device: .okCompat)) == (.ok, "Connected, image on.", nil))
    #expect(w("device", HealthInput(device: .unconfirmed)) == (.warn, "Connected, image not confirmed.", .confirmImage))
    #expect(w("device", HealthInput(device: .absent)) == (.info, "Not connected.", nil))
    #expect(w("device", HealthInput(device: .noDriver)) == (.fail, "Driver missing.", .installDriver))
  }

  @Test func werdykt() {
    let ok = HealthInput(claude: .installed(version: "2"), hooks: .current, automation: .allowed, microphone: .allowed)
    #expect(HealthSummary.verdict(HealthSummary.rows(ok)) == HealthVerdict(level: .ok, text: "Everything works"))
    #expect(HealthSummary.verdict(HealthSummary.rows(HealthInput())).level == .ok, "same info nie psują werdyktu")
    var one = ok
    one.hooks = .outdated
    #expect(HealthSummary.verdict(HealthSummary.rows(one)) == HealthVerdict(level: .warn, text: "1 thing needs attention"))
    one.microphone = .denied
    #expect(HealthSummary.verdict(HealthSummary.rows(one)) == HealthVerdict(level: .warn, text: "2 things need attention"))
    one.service = .stopped
    #expect(HealthSummary.verdict(HealthSummary.rows(one)) == HealthVerdict(level: .fail, text: "modularOS needs a fix"))
  }

  @Test func tytulyNapraw() {
    #expect(HealthSummary.fixTitle(.updateHooks, row: "health.hooks") == "Update…")
    #expect(HealthSummary.fixTitle(.installHooks, row: "health.hooks") == "Install…")
    #expect(HealthSummary.fixTitle(.recheckHooks, row: "health.hooks") == "Check again")
    #expect(HealthSummary.fixTitle(.copyClaudeInstall, row: "health.claude") == "Copy install command")
    #expect(HealthSummary.fixTitle(.enableWidget, row: "health.widget") == "Turn on")
    #expect(HealthSummary.fixTitle(.retryDaemon, row: "health.service") == "Restart")
    #expect(HealthSummary.fixTitle(.openPrivacySettings, row: "health.voice") == "Open Settings")
    #expect(StatusGroup.details == [.app, .daemon, .hooks, .claude, .permissions, .module, .settings, .routines])
  }

  // MARK: Your setup

  @Test func twojaKonfiguracja() {
    let i = HealthSetupInput(mode: .notchOnly, soundsOn: false, rules: .defaults, bells: 2, focusNames: ["Main"], mine: 4,
                             others: 5, glauka: true, readAloud: true, cloudVoice: false, nameSet: true, language: "en",
                             loginItem: true, version: "0.9.0 (41)", updaterStarted: false)
    let l = HealthSetup.lines(i)
    #expect(l.map(\.title) == ["Mode", "Notifications", "Pinned", "Agents", "Glauka & voice", "You", "Startup", "Version"])
    #expect(l.map(\.text) == [
      "Notch only", "Sounds off · banners off · interrupts after 1 min", "2 pinned",
      "4 on your list · 5 in Recent · quiet ones move to Recent after 4 h", "Glauka on · reads answers aloud · Mac voice",
      "Name set · English", "Opens at login", "0.9.0 (41) · built locally",
    ])
    #expect(l.map(\.change) == [.module, .notifications, .notifications, nil, .voice, .general, .general, nil])
    var j = i
    j.restartNeeded = true
    j.rules = NotificationRules(minTurnMs: 0, banners: false, sound: false, awayAfterMs: 0, hideAfterMs: 0)
    j.bells = 0
    j.focusNames = []
    j.bells = 1
    j.glauka = false
    j.readAloud = false
    j.cloudVoice = true
    j.nameSet = false
    j.language = "pl"
    j.loginItem = false
    j.updaterStarted = true
    j.updatesText = "checked 15.11.2026 11:40"
    let m = HealthSetup.lines(j)
    #expect(m.map(\.text) == [
      "Notch only · restart to apply", "Sounds off · banners off · interrupts on every turn", "1 pinned",
      "4 on your list · 5 in Recent · quiet ones stay", "Glauka off · silent · Cloud voice", "No name · Polski",
      "Doesn't open at login", "0.9.0 (41) · checked 15.11.2026 11:40",
    ])
    j.bells = 0
    #expect(HealthSetup.lines(j)[2].text == "Nothing pinned")
    // Model sprzątania (16.11): próg z `settings.tidy` (30 min), nie z dawnego `mineHideAfterMs` (4 h).
    var t = i
    t.rules?.quietMs = NotificationRules.tidyIdleDefaultMs
    #expect(HealthSetup.lines(t)[3].text == "4 on your list · 5 in Recent · quiet ones move to Recent after 30 min")
    t.rules?.quietMs = 7_200_000
    #expect(HealthSetup.lines(t)[3].text == "4 on your list · 5 in Recent · quiet ones move to Recent after 2 h")
    // Imię zamiast „Name set”; bez migawki agentów (usługa stoi) — nieznane, nie zera.
    var k = i
    k.name = "Alex"
    #expect(HealthSetup.lines(k)[5].text == "Alex · English")
    k.agentsKnown = false
    let u = HealthSetup.lines(k)
    #expect(u[2].text == "Unknown until the service runs" && u[3].text == "Unknown until the service runs")
  }

  /// usługa nie działa → skok do terminala i wtyczka są szare, bez naprawy (nie „Connected”).
  @Test func zaleznePrzyStojacejUsludze() {
    for svc in [HealthService.stopped, .starting, .portTaken(port: 47823)] {
      let r = HealthSummary.rows(HealthInput(service: svc, automation: .allowed, pluginTabs: 4))
      for id in ["health.terminal", "health.obsidian"] {
        let row = r.first { $0.id == id }
        #expect(row?.level == .info && row?.detail == "Can't check until the service runs." && row?.fix == nil)
      }
    }
    let ok = HealthSummary.rows(HealthInput(service: .running, automation: .allowed, pluginTabs: 4))
    #expect(ok.first { $0.id == "health.obsidian" }?.detail == "Connected · 4 tabs.")
    #expect(HealthSummary.deepCheck == "Run full check…")
  }
}
