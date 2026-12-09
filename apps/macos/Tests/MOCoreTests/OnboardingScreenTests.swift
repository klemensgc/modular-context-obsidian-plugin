// OnboardingScreenTests (DT-17, DT-18; K0-88): `OnboardingFlow` doprowadzony
// zdarzeniami do stanu każdego artboardu → `OnboardingScreen` ma tytuł, akapit, wiersze, przycisk główny i odnośnik
// z artboardu. Do tego nazwy sesji z `/api/agents?monitor=1` (`OnboardingSessions`) i fala testu mikrofonu (`MicMeter`).
import Foundation
import Testing
@testable import MOCore

private let sha = String(repeating: "b", count: 64)
private let launcherOK = HooksLauncher(path: "/d/dock-hook.sh", status: .unchanged, node: "/app/node", nodeOk: true,
                                       shim: "/d/dock-hook.cjs", shimOk: true)
private func statusDoc(_ r: HooksResult) -> HooksDocument {
  HooksDocument(command: .status, result: r, exitCode: r == .ok ? 0 : 1, expect: String(repeating: "a", count: 64),
                launcher: launcherOK, summary: "status")
}
private let previewDoc = HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0, expect: sha,
                                       files: [HooksFile(target: "claude", path: "/h/.claude/settings.json",
                                                         status: .change, diff: "+ \"hooks\"")],
                                       launcher: launcherOK, summary: "preview", restartSessions: true)
private let wszystkie: [OnboardingPermission: OnboardingPermissionStatus] = [
  .microphone: .allowed, .speechRecognition: .allowed, .accessibility: .allowed, .inputMonitoring: .allowed,
]
private let sesje = ["api-gateway", "landing", "docs-site", "billing"]
private let info = OnboardingScreenInfo(
  sessions: sesje.enumerated().map {
    OnboardingSession(name: $0.element, sessionId: "0000000\($0.offset)-aaaa-4bbb-8ccc-dddddddddddd", cwd: "/p/\($0.element)")
  },
  micName: "MacBook Pro Microphone")

private func rows(_ s: OnboardingScreen) -> [OnbRow] {
  if case let .rows(r) = s.body { return r }
  return []
}

/// Krok 3 z gotowym podglądem (albo aktualnymi hookami).
private func krok3(_ status: HooksResult = .notInstalled) -> OnboardingFlow {
  var f = poPowitaniu(storage: PamiecFlag())
  _ = f.handle(.start)
  _ = f.handle(.permissions(wszystkie))
  _ = f.handle(.next)
  _ = f.handle(.micHeard)
  _ = f.handle(.sessions(sesje.count))
  _ = f.handle(.claude(.found(version: "2.1.311", minOk: true)))
  _ = f.handle(.hooksResult(.status(codex: false), .success(statusDoc(status))))
  if status != .ok {
    _ = f.handle(.hooksResult(.install(dryRun: true, expect: nil, codex: false), .success(previewDoc)))
  }
  return f
}

@Suite struct OnboardingScreenTests {
  // MARK: krok 1

  @Test func onb1MikrofonNadanyDostepnoscDoUstawienModulPominiety() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.start)
    _ = f.handle(.permissions([.microphone: .allowed, .accessibility: .notAllowed, .inputMonitoring: .notDetermined]))
    _ = f.handle(.allow(.accessibility))                                   // prośba bez skutku → „Open Settings”
    let s = OnboardingScreen.make(f, info: info)
    #expect(s.title == "A few permissions")
    #expect(s.lead == "One at a time. modularOS listens only after you click the mic.")
    #expect(s.progress == 2 && s.segments == 10 && s.counter == "2 of 10" && s.canGoBack)   // wstecz = powitanie
    #expect(s.note == OnboardingCopy.relaunchNote)
    let r = rows(s)
    // Rozpoznawanie mowy niepotrzebne i bez modułu Monitorowanie wejścia: oba bez wiersza.
    #expect(r.map(\.id) == ["microphone", "accessibility"])
    #expect(r[0].trailing == .status("Allowed", .ok, dot: true))
    #expect(r[0].subtitle == "So you can talk to Glauka, the built-in voice assistant.")
    #expect(r[1].subtitle == "Turn modularOS on in System Settings, then come back." && r[1].hint)
    #expect(r[1].trailing == .button(OnbButton("Open Settings", style: .secondary, action: .event(.allow(.accessibility)))))
    #expect(s.primary == OnbButton("Continue", enabled: false, action: .event(.next)))
    #expect(s.link == nil)
  }

  @Test func onb1OdmowaMikrofonuDajeWskazowkeIKontynuacjeBezGlosu() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.start)
    _ = f.handle(.permissions([.microphone: .denied, .accessibility: .notAllowed, .inputMonitoring: .notDetermined]))
    let s = OnboardingScreen.make(f, info: info)
    let r = rows(s)
    #expect(r[0].subtitle == "Turned off for modularOS. In System Settings open Privacy & Security › Microphone and switch modularOS on.")
    #expect(r[1].look == .locked)
    #expect(r[1].trailing == .button(OnbButton("Allow", style: .secondary, enabled: false, action: .event(.allow(.accessibility)))))
    #expect(s.link == OnbButton("Continue without voice", style: .secondary, action: .event(.continueWithoutVoice)))
  }

  @Test func onb1ZModulemMonitorowanieWejsciaAktywne() {
    var f = poPowitaniu(storage: PamiecFlag(), context: OnboardingContext(modulePresent: true))
    _ = f.handle(.start)
    _ = f.handle(.permissions([.microphone: .allowed, .accessibility: .allowed, .inputMonitoring: .notDetermined]))
    let r = rows(OnboardingScreen.make(f, info: info))
    #expect(r[1].subtitle == "Keeps the widget above your windows and stray windows off moduleONE.")
    #expect(r[2].trailing == .button(OnbButton("Allow", action: .event(.allow(.inputMonitoring)))))
    #expect(r[2].look == .normal)
  }

  @Test func rozpoznawanieMowyTylkoDlaSilnikowSF() {
    var f = poPowitaniu(storage: PamiecFlag(), context: OnboardingContext(speechRecognitionNeeded: true))
    _ = f.handle(.permissions([.microphone: .allowed, .speechRecognition: .notDetermined]))
    let r = rows(OnboardingScreen.make(f))
    #expect(r.map(\.id) == ["microphone", "speechRecognition", "accessibility"])
    #expect(r[1].trailing == .button(OnbButton("Allow", action: .event(.allow(.speechRecognition)))))
    #expect(r[2].look == .locked)
  }

  // MARK: krok 2

  @Test func onb2FalaIOdnosnikNothingMoves() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    let s = OnboardingScreen.make(f, info: info)
    #expect(s.title == "Say something" && s.lead == "If the bars move, modularOS can hear you.")
    #expect(s.body == .mic(device: "MacBook Pro Microphone", silent: false, voice: nil))
    #expect(s.primary == OnbButton("The bars move", action: .event(.micHeard)))
    #expect(s.link == OnbButton("Nothing moves", style: .secondary, action: .event(.micNothing)))
    #expect(s.smallLink == OnbButton("Skip voice", style: .secondary, action: .event(.micSkip)))   // mikrofon opcjonalny
    #expect(s.progress == 3 && s.canGoBack)
  }

  @Test func onb2CiszaWskazowkiIPominiecie() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    _ = f.handle(.micLevel(0, atMs: 0))
    _ = f.handle(.micLevel(0.01, atMs: OnboardingFlow.silenceMs))         // 5 s ciszy
    let s = OnboardingScreen.make(f, info: OnboardingScreenInfo())
    #expect(s.body == .mic(device: OnboardingCopy.micFallbackName, silent: true, voice: nil))
    #expect(s.link == OnbButton("Skip, set up voice later", style: .secondary, action: .event(.micSkip)))
    #expect(OnboardingCopy.silentTips.count == 3)
  }

  @Test func onb2WariantGlosuGdyNieDzialaOdReki() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    let v = VoiceSummary(variant: .serverConsent, action: .serverConsent(on: false))
    let s = OnboardingScreen.make(f, info: OnboardingScreenInfo(voice: v))
    guard case let .mic(_, _, note?) = s.body else { Issue.record("brak wariantu"); return }
    #expect(note.text == v.text(language: "en"))
    #expect(note.action == OnbButton("Allow sending recordings to Apple", style: .secondary,
                                     action: .voice(.serverConsent(on: false))))
    let gotowy = OnboardingScreen.make(f, info: OnboardingScreenInfo(voice: VoiceSummary(variant: .deviceReady, action: nil)))
    #expect(gotowy.body == .mic(device: OnboardingCopy.micFallbackName, silent: false, voice: nil))
  }

  // MARK: krok 3

  @Test func onb3PodgladInstalacji() {
    let s = OnboardingScreen.make(krok3(), info: info)
    #expect(s.title == "Connect your agents")
    #expect(s.lead == "modularOS sees your agents through hooks in Claude Code and Codex.")
    let r = rows(s)
    #expect(r[0].title == "Claude Code" && r[0].chip == "2.1.311" && r[0].trailing == .status("Found", .ok, dot: true))
    #expect(r[1].title == "4 sessions running" && r[1].subtitle == "api-gateway · landing · docs-site · billing")
    #expect(s.small == OnboardingCopy.hooksSmall)
    #expect(s.primary == OnbButton("Install hooks", action: .event(.installHooks)))
    #expect(s.link == OnbButton("Show changes", style: .secondary, action: .showChanges))
    #expect(s.diff == "+ \"hooks\"")
    #expect(s.progress == 4)
  }

  @Test func onb3BrakClaudeCode() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    _ = f.handle(.micHeard)
    _ = f.handle(.claude(.missing))
    let s = OnboardingScreen.make(f, info: info)
    #expect(s.lead == "Claude Code is not on this Mac yet. Paste this into Terminal, then run it once to sign in.")
    #expect(s.body == .command("curl -fsSL https://claude.ai/install.sh | bash"))
    #expect(s.small == "We check again every 3 seconds. This screen moves on by itself.")
    #expect(s.primary == OnbButton("Continue", enabled: false, action: .event(.next)))
    #expect(s.link == OnbButton("Skip, the widget stays empty until then", style: .secondary, action: .event(.skipHooks)))
  }

  @Test func onb3JuzPolaczone() {
    let s = OnboardingScreen.make(krok3(.ok), info: info)
    #expect(s.body == .message(OnbMessage(tone: .ok, bold: "Already connected.",
                                          text: "Hooks are up to date and all 4 sessions report.")))
    #expect(s.primary == OnbButton("Continue", action: .event(.next)))
    #expect(s.link == nil && s.small == nil && s.smallLink == nil)    // nic tu nie zapisaliśmy — nie ma czego cofać
  }

  @Test func onb3RestartSesjiPoZapisie() {
    var f = krok3()
    _ = f.handle(.installHooks)
    _ = f.handle(.hooksResult(.install(dryRun: false, expect: sha, codex: false),
                              .success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                     summary: "ok", restartSessions: true))))
    let s = OnboardingScreen.make(f, info: info)
    #expect(s.title == "Hooks are in")
    #expect(s.lead == "Started before the hooks. Restart each one to see it in the widget.")
    guard case let .restart(lista) = s.body else { Issue.record("brak listy"); return }
    #expect(lista.rows.map(\.name) == sesje)
    #expect(lista.rows[0].command == "cd /p/api-gateway && claude --resume 00000000-aaaa-4bbb-8ccc-dddddddddddd")
    #expect(lista.rows[0].display == "claude --resume 00000000…")
    #expect(!lista.rows.contains { $0.command.contains("--continue") })
    #expect(!lista.collapsible && lista.visible(expanded: false).count == 4)   // 4 sesje: bez zwijania
    #expect(lista.copyAll != nil)
    #expect(s.small == "modularOS closes nothing for you. Quit when it suits you, then paste the command.")
    #expect(s.primary == OnbButton("Continue", action: .event(.next)))
    #expect(s.link == OnbButton("Later", style: .secondary, action: .event(.next)))
    #expect(s.smallLink == OnbButton("Remove the hooks again", style: .secondary, action: .event(.undo)))
  }

  @Test func onb3OdmowaZHintemIBladZPonowieniem() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    _ = f.handle(.micHeard)
    _ = f.handle(.claude(.found(version: "2.1.311", minOk: true)))
    _ = f.handle(.hooksResult(.status(codex: false), .success(statusDoc(.notInstalled))))
    let odmowa = HooksDocument(command: .install, dryRun: true, result: .refused, exitCode: 2,
                               error: DaemonCLIErrorInfo(kind: "refusal", code: "duplicate-set", message: nil,
                                                         hint: ["hooks", "uninstall", "--only", "claude"]),
                               summary: "odmowa")
    _ = f.handle(.hooksResult(.install(dryRun: true, expect: nil, codex: false), .success(odmowa)))
    var s = OnboardingScreen.make(f)
    #expect(s.primary == OnbButton("Fix it", action: .event(.runHint)))
    #expect(s.link?.action == .event(.skipHooks))
    _ = f.handle(.runHint)
    _ = f.handle(.hooksResult(.hint(["hooks", "uninstall", "--only", "claude"], dryRun: true, expect: nil),
                              .failure(.timeout)))
    s = OnboardingScreen.make(f)
    guard case let .message(m) = s.body else { Issue.record("brak komunikatu"); return }
    #expect(m.tone == .bad)
    #expect(s.primary == OnbButton("Try again", action: .event(.start)))
  }

  @Test func demonNieOdpowiadaOdsylaDoStanu() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    _ = f.handle(.micHeard)
    _ = f.handle(.daemon(running: false))
    _ = f.handle(.claude(.unknown))
    let s = OnboardingScreen.make(f)
    guard case let .message(m) = s.body else { Issue.record("brak komunikatu"); return }
    #expect(m.button?.action == .openStatus)
    #expect(!s.primary.enabled)
  }

  @Test func zaStaryClaudeCodeToOstrzezenieNieBlokada() {
    let r = OnboardingScreen.hooksRows(.found(version: "1.0.0", minOk: false), [])
    #expect(r[0].trailing == .status("Update", .waiting, dot: true) && r[0].hint)
    #expect(r[1].title == "No sessions running")
  }

  @Test func wieluSesjiSkrot() {
    let r = OnboardingScreen.sessionsRow(["a", "b", "c", "d", "e", "f"])
    #expect(r.title == "6 sessions running" && r.subtitle == "a · b · c · d · 2 more")
    #expect(OnboardingScreen.sessionsRow(["x"]).title == "1 session running")
  }

  // MARK: przewodnik (WP-ONBOARDING2 §5.4)

  private func guide(_ s: OnboardingScreen) -> GuideBody? {
    if case let .guide(b) = s.body { return b }
    return nil
  }

  @Test func przewodnikTekstyPrzyciskiOdnosniki() {
    let next = OnbButton("Next →", action: .event(.next))
    let skip = OnbButton("Skip tour", style: .secondary, action: .event(.skipTour))
    // full: powitanie z „Set it up →” i „Later”.
    var f = OnboardingFlow(storage: PamiecFlag())
    var s = OnboardingScreen.make(f)
    #expect(s.title == "Your agents, next to the camera")
    #expect(s.lead == "modularOS shows your coding agents as dots by the notch. Glance up to see who is working, who is done and who needs you.")
    #expect(s.primary == OnbButton("Set it up →", action: .event(.next)))
    #expect(s.link == OnbButton("Later", style: .secondary, action: .event(.later)))
    #expect(guide(s) == GuideBody(scene: .welcome, extras: [.legend]) && !s.canGoBack && s.counter == "1 of 10")
    _ = f.handle(.notch(false))
    s = OnboardingScreen.make(f)
    #expect(guide(s)?.extras == [.legend, .note("This screen has no notch. The widget sits at the top center of the screen instead; the menu bar icon works everywhere.")])
    // guide: 7 segmentów, „Next →”, „Skip tour”.
    var g = OnboardingFlow(storage: PamiecFlag(), mode: .guide, persistent: false)
    s = OnboardingScreen.make(g)
    #expect(s.primary == next && s.link == skip && s.segments == 7 && s.progress == 1 && s.counter == "1 of 7")
    let want: [(OnboardingStep, String, String, String?)] = [
      (.sources, "How it sees your agents",
       "Hooks in Claude Code and Codex report each session to modularOS on this Mac. With the Obsidian plugin, each card running an agent is a dot on the left, in the order of your cards. Other agents wait in Others.", nil),
      (.card, "Hover to look, answer without leaving",
       "Rest the pointer on the notch to open your list. A waiting agent shows its question — answer with a click or with your voice.",
       "Try it: hover the notch, then pick an answer"),
      (.notify, "It interrupts only when you ask",
       "Follow the agents you care about. modularOS opens the widget for them only after a turn of 1\u{00A0}min or more; quick replies stay quiet.",
       "Try it: click the pin on an agent"),
      (.focus, "Follow a whole tab or project",
       "Drag a dot across the notch to the other side to follow everything in it. Drag it back to unfollow.",
       "Try it: drag a dot across the notch. Right-click works too."),
      (.glauka, "Glauka watches with you",
       "Glauka is an owl that speaks for the superagent. Once you turn her on, she speaks up when an agent you follow finishes, fails or needs you. Point at the right end of the widget to call her.",
       "Try it: move the pointer to the right end of the widget"),
    ]
    for (i, w) in want.enumerated() {
      _ = g.handle(.next)
      s = OnboardingScreen.make(g)
      #expect(g.step == w.0 && s.title == w.1 && s.lead == w.2 && guide(s)?.tryIt == w.3)
      #expect(s.primary == next && s.link == skip && s.canGoBack && s.progress == i + 2)
    }
    if case let .sentence(t)? = guide(s)?.extras.first { #expect(t == "She is off until you turn her on in Settings › Plugins. Turn her remarks off in Settings › Plugins › Glauka.") } else { Issue.record("glauka") }
    _ = g.handle(.next)
    s = OnboardingScreen.make(g, info: OnboardingScreenInfo(mode: .device, modeRestart: true))
    #expect(s.title == "Where to change things")
    #expect(s.lead == "Everything lives under the modularOS icon in the menu bar. Health Check tells you if it works; Settings holds the rules.")
    #expect(s.primary == OnbButton("Done", action: .event(.next)))
    #expect(s.link == OnbButton("Show me in the notch", style: .secondary, action: .event(.showInNotch)))
    #expect(guide(s)?.extras == [.modes(selected: .device, restart: true)])
    // Notch only bez modułu: bez wyboru trybu (zostaje w Settings) — ostatni ekran mówi jedną rzecz.
    #expect(guide(OnboardingScreen.make(g))?.extras == [])
    _ = g.handle(.notch(false))
    #expect(OnboardingScreen.make(g).link == nil)                           // bez wcięcia: bez odnośnika
  }

  @Test func przewodnikWierszeStanuIDzwiek() {
    var f = OnboardingFlow(storage: PamiecFlag(), mode: .guide)
    _ = f.handle(.next)
    var s = OnboardingScreen.make(f, info: OnboardingScreenInfo(hooksConnected: false, pluginTabs: nil))
    guard case let .rows(r)? = guide(s)?.extras.first else { Issue.record("wiersze"); return }
    #expect(r[0].title == "Agent hooks" && r[0].trailing == .button(OnbButton("Connect…", style: .secondary, action: .connectHooks)))
    #expect(r[1].title == "Obsidian plugin" && r[1].trailing == .status("Not connected", .neutral, dot: true))
    #expect(r[1].subtitle == "Optional. Without it, each dot is one agent.")
    s = OnboardingScreen.make(f, info: OnboardingScreenInfo(hooksConnected: true, pluginTabs: 4))
    guard case let .rows(r2)? = guide(s)?.extras.first else { Issue.record("wiersze"); return }
    #expect(r2[0].trailing == .status("Connected", .ok, dot: true) && r2[1].trailing == .status("Connected · 4 tabs", .ok, dot: true))
    #expect(GuideCopy.pluginTabs(1) == "Connected · 1 tab")
    _ = f.handle(.next)
    _ = f.handle(.next)
    s = OnboardingScreen.make(f, info: OnboardingScreenInfo(soundsOn: true))
    #expect(guide(s)?.extras == [.sounds(on: true)])
    #expect(guide(s)?.tryLink == OnbButton("More in Settings › Notch", style: .secondary,
                                           action: .openSettingsSection("notifications")))
  }

  @Test func przewodnikBezPluginu() {
    var f = OnboardingFlow(storage: PamiecFlag(), mode: .guide, persistent: false)
    // Przed pierwszą odpowiedzią demona plugin „nieznany” = wariant z pluginem.
    #expect(OnboardingScreenInfo(pluginTabs: nil).guideSetup == GuideSetup())
    let bez = OnboardingScreenInfo(hooksConnected: true, pluginTabs: nil, agentsRead: true)
    #expect(bez.guideSetup == GuideSetup(hooks: true, plugin: false))
    #expect(OnboardingScreenInfo(hooksConnected: false, agentsRead: true).guideSetup == GuideSetup(hooks: false, plugin: false))
    _ = f.handle(.plugin(false))
    _ = f.handle(.next)
    var s = OnboardingScreen.make(f, info: bez)
    #expect(s.lead == "Hooks in Claude Code and Codex report each session to modularOS on this Mac. Without the Obsidian plugin each dot is one agent. Follow the agents you care about.")
    #expect(guide(s)?.setup == GuideSetup(hooks: true, plugin: false) && s.counter == "2 of 6")
    _ = f.handle(.next)
    s = OnboardingScreen.make(f, info: bez)
    #expect(guide(s)?.tryIt == "Try it: hover the notch, follow an agent, then pick an answer")
    #expect(guide(s)?.extras == [.sentence("Click the pin on an agent to follow it. It stays on your list and next to the notch, up to 5.")])
    _ = f.handle(.next)
    _ = f.handle(.next)
    #expect(f.step == .glauka && OnboardingScreen.make(f, info: bez).counter == "5 of 6")       // focus pominięty
  }

  @Test func turnPhraseWAkapicieNotify() {
    var r = NotificationRules.defaults
    // Liczba z jednostką spięta twardą spacją („1 / min” nie łamie się między liniami).
    #expect(GuideCopy.notifyLead(r).contains("only after a turn of 1\u{00A0}min or more;"))
    r.minTurnMs = 30_000
    #expect(GuideCopy.notifyLead(r).contains("only after a turn of 30\u{00A0}s or more;"))
    r.minTurnMs = 0
    #expect(GuideCopy.notifyLead(r).contains("only after every turn;"))
  }

  @Test func statusToHealthCheckWTekstach() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    _ = f.handle(.micHeard)
    _ = f.handle(.daemon(running: false))
    _ = f.handle(.claude(.unknown))
    let s = OnboardingScreen.make(f)
    guard case let .message(m) = s.body else { Issue.record("brak komunikatu"); return }
    #expect(m.text.contains("Health Check") && !m.text.contains("Status"))
    #expect(m.button == OnbButton("Open Health Check", style: .secondary, action: .openStatus))
  }

  // MARK: sesje i fala

  @Test func sesjeTylkoZyweInteraktywneBezTresci() {
    let json = """
    {"agents":[
      {"id":"1","name":"api-gateway","kind":"interactive","closed":false,"empty":false,"cwd":"/tajne"},
      {"id":"2","name":"stara","kind":"interactive","closed":true,"empty":false},
      {"id":"3","name":"sedzia","kind":"background","closed":false,"empty":false},
      {"id":"4","name":"pusta","kind":"interactive","closed":false,"empty":true},
      {"id":"5","name":"  ","kind":"interactive"}
    ]}
    """
    #expect(OnboardingSessions.names(fromAgents: Data(json.utf8)) == ["api-gateway", "session"])
    #expect(OnboardingSessions.sessions(fromAgents: Data(json.utf8)).map(\.cwd) == ["/tajne", nil])
    #expect(OnboardingSessions.names(fromAgents: Data("[]".utf8)) == [])
    #expect(OnboardingSessions.names(fromAgents: Data("nie json".utf8)) == [])
    #expect(OnboardingSessions.path.contains("monitor=1"))
  }

  @Test func falaMikrofonu() {
    var m = MicMeter()
    #expect(m.heights.count == MicMeter.bars && m.heights.allSatisfy { $0 == MicMeter.minHeight })
    for _ in 0..<MicMeter.bars { m.push(1) }
    let h = m.heights
    #expect(h[MicMeter.bars / 2] == MicMeter.maxHeight)                    // środek najwyższy
    #expect(h[0] < h[MicMeter.bars / 2] && abs(h[0] - h[MicMeter.bars - 1]) < 0.001)   // obwiednia symetryczna
    m.push(.nan)
    m.push(7)
    #expect(m.levels.suffix(2) == [0, 1])                                  // przycięte
    #expect(m.opacities.min()! >= 0.35 && m.opacities.max()! <= 1)
  }

  // MARK: ONB3 — „Hooks are in” przy wielu sesjach

  /// Ekran „Hooks are in” po zapisie hooków przy podanych sesjach.
  private func restart(_ sesje: [OnboardingSession]) -> OnboardingScreen {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.start)
    _ = f.handle(.permissions(wszystkie))
    _ = f.handle(.next)
    _ = f.handle(.micHeard)
    _ = f.handle(.sessions(sesje.count))
    _ = f.handle(.claude(.found(version: "2.1.311", minOk: true)))
    _ = f.handle(.hooksResult(.status(codex: false), .success(statusDoc(.notInstalled))))
    _ = f.handle(.hooksResult(.install(dryRun: true, expect: nil, codex: false), .success(previewDoc)))
    _ = f.handle(.installHooks)
    _ = f.handle(.hooksResult(.install(dryRun: false, expect: sha, codex: false),
                              .success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                     summary: "ok", restartSessions: true))))
    return OnboardingScreen.make(f, info: OnboardingScreenInfo(sessions: sesje))
  }

  /// 15 sesji z długimi polskimi nazwami, część z apostrofem i spacją w folderze.
  static let pietnascie: [OnboardingSession] = (0..<15).map { i in
    OnboardingSession(name: "Podłączenie bardzo długiej nazwy sesji numer \(i) do planera (/planer-dev) i jeszcze dłużej",
                      sessionId: String(format: "%08x-1111-4222-8333-%012x", i + 1, i + 1),
                      cwd: i == 3 ? "/Users/x/Desktop/Tadeusz' notes" : "/Users/x/Desktop/proj-\(i)")
  }

  @Test func onb3PietnascieSesjiZwinieteDoCzterechContinueAktywne() {
    let s = restart(Self.pietnascie)
    #expect(s.title == "Hooks are in")
    #expect(s.lead == "15 sessions started before the hooks. Restart each one to see it in the widget.")
    guard case let .restart(l) = s.body else { Issue.record("brak listy"); return }
    #expect(l.rows.count == 15 && l.collapsible)
    #expect(l.visible(expanded: false).map(\.index) == [0, 1, 2, 3])
    #expect(l.visible(expanded: true).count == 15)
    #expect(l.toggleLabel(expanded: false) == "Show all 15" && l.toggleLabel(expanded: true) == "Show fewer")
    // Restart sesji to rada, nie warunek: Continue i Later aktywne niezależnie od listy.
    #expect(s.primary == OnbButton("Continue", action: .event(.next)))
    #expect(s.link == OnbButton("Later", style: .secondary, action: .event(.next)))
  }

  @Test func onb3PolecenieWznawiaTeSesjePoIdentyfikatorze() {
    guard case let .restart(l) = restart(Self.pietnascie).body else { Issue.record("brak listy"); return }
    for (r, sesja) in zip(l.rows, Self.pietnascie) {
      let id = sesja.sessionId!
      #expect(r.command.hasSuffix("claude --resume \(id)"))
      #expect(r.display == "claude --resume \(id.prefix(8))…")
      #expect(r.command.hasPrefix("cd "))
    }
    #expect(l.rows[0].command == "cd /Users/x/Desktop/proj-0 && claude --resume 00000001-1111-4222-8333-000000000001")
    #expect(l.rows[3].command == #"cd '/Users/x/Desktop/Tadeusz'\'' notes' && claude --resume 00000004-1111-4222-8333-000000000004"#)
    // „Copy all”: same polecenia z cd, po jednym na linię, bez linii komentarzy (zsh bez interactive_comments).
    let all = l.copyAll ?? ""
    for r in l.rows { #expect(all.contains(r.command + "\n")) }
    #expect(all.components(separatedBy: "\n").filter { $0.hasPrefix("cd ") }.count == 15)
    #expect(!all.components(separatedBy: "\n").contains { $0.hasPrefix("#") })
  }

  @Test func onb3BezFolderuSamoPolecenieBezIdZapas() {
    let bezCwd = OnboardingSession(name: "a", sessionId: "abc-123", cwd: nil)
    #expect(OnboardingResume.command(bezCwd) == "claude --resume abc-123")
    #expect(OnboardingResume.display(bezCwd) == "claude --resume abc-123")
    let bezId = OnboardingSession(name: "b", sessionId: nil, cwd: "/x/y z")
    #expect(OnboardingResume.command(bezId) == "cd '/x/y z' && claude --continue")
    #expect(OnboardingResume.command(OnboardingSession(name: "c")) == "claude --continue")
    // Jedna sesja: bez „Copy all”.
    guard case let .restart(l) = restart([bezCwd]).body else { Issue.record("brak listy"); return }
    #expect(l.copyAll == nil && !l.collapsible)
    #expect(restart([bezCwd]).lead == OnboardingCopy.restartLead)
  }

  @Test func onb3IdentyfikatorIFolderZDemonaTylkoBezpieczne() {
    let json = """
    {"agents":[
      {"name":"ok","kind":"interactive","sessionId":"5f0c2b1e-1111-4222-8333-444455556666","cwd":"/Users/x/a b"},
      {"name":"zly-id","kind":"interactive","sessionId":"x; rm -rf ~","cwd":"wzgledna/sciezka"},
      {"name":"opcja","kind":"interactive","sessionId":"--fork-session","cwd":"/a\\nb"},
      {"name":"brak","kind":"interactive","sessionId":null}
    ]}
    """
    let s = OnboardingSessions.sessions(fromAgents: Data(json.utf8))
    #expect(s.map(\.sessionId) == ["5f0c2b1e-1111-4222-8333-444455556666", nil, nil, nil])
    #expect(s.map(\.cwd) == ["/Users/x/a b", nil, nil, nil])
    #expect(OnboardingResume.shellQuote("/Users/x/a") == "/Users/x/a")
    #expect(OnboardingResume.shellQuote("/Users/x/Pulpit ąę") == "'/Users/x/Pulpit ąę'")
  }
}
