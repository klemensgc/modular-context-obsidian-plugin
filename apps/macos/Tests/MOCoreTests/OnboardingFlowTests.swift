// OnboardingFlowTests (DT-16; K0-88, K0-86, K0-16, K0-15a; D3 v2 §4.8, §5.1; artboardy `Onb-*`; v2: WP-ONBOARDING2
// §5.1–5.2 — 10 ekranów, tryby full/guide, wersjonowanie, migracja kroku v1, `setupDone`): ekrany w porządku,
// wiersze zgód wygaszone do nadania poprzedniego, „Continue without voice”, wznowienie po restarcie wymuszonym przez
// macOS, test mikrofonu (cisza → wskazówki), krok 3: brak `claude` → `blocked(.needsClaude)`, odmowa hooków →
// `needsAction(.runHint)`, `changed-since-preview` → jeden ponowny podgląd, zapis i cofnięcie, idempotencja.
// Atrapa magazynu w pamięci (`PamiecFlag` z FlagsTests), dokumenty `hooks` budowane w teście — bez procesów.
// T-INT-2 (prawdziwy `dockd hooks …` na `HOME` w katalogu tymczasowym) tylko przy `MO_IT=1` + `MO_DOCKD` + `MO_NODE`.
import Foundation
import Testing
@testable import MOCore

// MARK: - dokumenty `hooks`

private let launcherOK = HooksLauncher(path: "/d/dock-hook.sh", status: .unchanged, node: "/app/node", nodeOk: true,
                                       shim: "/d/dock-hook.cjs", shimOk: true)

private func statusDoc(_ result: HooksResult) -> HooksDocument {
  HooksDocument(command: .status, result: result, exitCode: result == .ok ? 0 : 1, expect: String(repeating: "a", count: 64),
                launcher: launcherOK, summary: "status")
}

private let sha = String(repeating: "b", count: 64)

private func previewDoc(summary: String = "Claude: dodamy 13 wpisów tablicy.", diff: String = "+ \"hooks\"") -> HooksDocument {
  HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0, expect: sha,
                files: [HooksFile(target: "claude", path: "/h/.claude/settings.json", status: .change, diff: diff)],
                launcher: launcherOK, summary: summary, restartSessions: true)
}

private let hintArgv = ["hooks", "uninstall", "--only", "claude", "--claude-settings", "/h/.claude/settings.local.json"]

private func refusedDoc(hint: [String]? = hintArgv, code: String = "duplicate-set") -> HooksDocument {
  HooksDocument(command: .install, dryRun: true, result: .refused, exitCode: 2,
                error: DaemonCLIErrorInfo(kind: "refusal", code: code, message: "wpisy także w settings.local.json", hint: hint),
                summary: "odmowa")
}

private func writeDoc(_ result: HooksResult, restart: Bool = true, error: DaemonCLIErrorInfo? = nil,
                      command: HooksCommand = .install) -> HooksDocument {
  HooksDocument(command: command, dryRun: false, result: result, exitCode: result == .error ? 1 : 0, error: error,
                summary: "zapis", restartSessions: restart)
}

private let changed = DaemonCLIErrorInfo(kind: "changed-since-preview", code: "changed-since-preview",
                                         message: "plik zmienił się po podglądzie")

private let wszystkieZgody: [OnboardingPermission: OnboardingPermissionStatus] = [
  .microphone: .allowed, .speechRecognition: .allowed, .accessibility: .allowed, .inputMonitoring: .allowed,
]

/// Przepływ ustawiony w kroku 3 z gotowym `claude` i wynikiem `status` (bez zapisu do magazynu poza krokiem).
private func wKroku3(_ m: PamiecFlag = PamiecFlag(), status: HooksResult = .notInstalled,
                     ctx: OnboardingContext = OnboardingContext()) -> (OnboardingFlow, PamiecFlag) {
  m.wartosci[OnboardingFlow.Key.step] = 3
  var f = OnboardingFlow(storage: m, context: ctx)
  #expect(f.handle(.start) == [.probeClaude(afterMs: 0)])
  #expect(f.handle(.claude(.found(version: "2.1.311", minOk: true))) == [.hooks(.status(codex: ctx.codex))])
  let fx = f.handle(.hooksResult(.status(codex: ctx.codex), .success(statusDoc(status))))
  if status != .ok { #expect(fx == [.hooks(.install(dryRun: true, expect: nil, codex: ctx.codex))]) }
  return (f, m)
}

/// v2: przepływ po „Set it up →” (powitanie → zgody), czyli tam, gdzie zaczynał v1.
func poPowitaniu(storage: FlagStorage, context: OnboardingContext = OnboardingContext()) -> OnboardingFlow {
  var f = OnboardingFlow(storage: storage, context: context)
  _ = f.handle(.next)
  return f
}

private let podglad = HooksCall.install(dryRun: true, expect: nil, codex: false)
private let zapis = HooksCall.install(dryRun: false, expect: sha, codex: false)

@Suite struct OnboardingFlowTests {
  // MARK: kroki

  @Test func dziesiecEkranowWPorzadku() {
    #expect(OnboardingStep.allCases.map(\.rawValue)
            == ["welcome", "permissions", "microphone", "hooks", "sources", "card", "notify", "focus", "glauka", "finish"])
    #expect(OnboardingFlow.sequence(.full) == OnboardingStep.allCases)
    #expect(OnboardingFlow.sequence(.guide) == [.welcome, .sources, .card, .notify, .focus, .glauka, .finish])
    let m = PamiecFlag()
    #expect(OnboardingFlow.needsOnboarding(storage: m))
    var f = OnboardingFlow(storage: m)
    #expect(f.step == .welcome && f.position == 1 && f.total == 10 && !f.canGoBack && !f.offersSkipTour)
    #expect(f.handle(.start) == [])
    #expect(f.handle(.next) == [])                                           // „Set it up →”
    #expect(f.step == .permissions && f.position == 2 && f.canGoBack)
    #expect(m.wartosci[OnboardingFlow.Key.step2] as? String == "permissions")
    #expect(f.handle(.start) == [])
    #expect(f.state(of: .microphone) == .locked && f.state(of: .hooks) == .locked && f.state(of: .sources) == .locked)
    #expect(!f.canContinue)
    #expect(f.handle(.next) == [])                                           // „Continue” wygaszone
    _ = f.handle(.permissions(wszystkieZgody))
    #expect(f.state(of: .permissions) == .ok)
    #expect(f.handle(.next) == [.startMicTest])
    #expect(f.step == .microphone && m.wartosci[OnboardingFlow.Key.step2] as? String == "microphone")
    #expect(f.state(of: .permissions) == .ok)
    #expect(f.state(of: .microphone) == .needsAction(.confirmMic))
    #expect(f.handle(.micHeard) == [.stopMicTest, .probeClaude(afterMs: 0)])
    #expect(f.step == .hooks)
    #expect(f.handle(.claude(.found(version: "2.1.311", minOk: true))) == [.hooks(.status(codex: false))])
    #expect(f.state(of: .hooks) == .checking)
    #expect(f.handle(.hooksResult(.status(codex: false), .success(statusDoc(.ok)))) == [.setHooksSkipped(false)])
    #expect(f.state(of: .hooks) == .ok && f.hooks.alreadyConnected)          // „Already connected”, bez zapisu
    #expect(f.handle(.next) == [])
    #expect(f.step == .sources && f.state(of: .sources) == .ok && f.offersSkipTour)
    for s in [OnboardingStep.card, .notify, .focus, .glauka, .finish] {
      #expect(f.handle(.showInNotch) == [])                                  // tylko na `finish`
      #expect(f.handle(.next) == [])
      #expect(f.step == s && f.position == s.order + 1)
    }
    #expect(!f.offersSkipTour)                                               // `finish`: „Done”, bez „Skip tour”
    #expect(f.handle(.skipTour) == [])
    #expect(f.handle(.showInNotch) == [.previewWidget])
    #expect(f.handle(.next) == [.finish])
    #expect(f.finished)
    #expect(m.wartosci[OnboardingFlow.Key.completedVersion] as? Int == OnboardingFlow.currentVersion)
    #expect(OnboardingFlow.currentVersion == 2)
    #expect(m.wartosci[OnboardingFlow.Key.step2] == nil && m.wartosci[OnboardingFlow.Key.step] == nil)
    #expect(!OnboardingFlow.needsOnboarding(storage: m))
    #expect(f.handle(.next) == [] && f.handle(.start) == [])                  // po końcu nic
    for s in OnboardingStep.allCases { #expect(f.state(of: s) == .ok) }
  }

  @Test func wsteczIDalejBezPonownegoZapisu() {
    var (f, _) = wKroku3(status: .ok)
    #expect(f.state(of: .hooks) == .ok)
    #expect(f.handle(.back) == [.startMicTest])                               // z kroku 3 do testu mikrofonu
    #expect(f.step == .microphone)
    #expect(f.handle(.back) == [.stopMicTest])
    #expect(f.step == .permissions)
    #expect(f.handle(.back) == [] && f.step == .welcome)                      // v2: przed zgodami powitanie
    #expect(f.handle(.back) == [] && f.step == .welcome)                      // przed powitaniem nic
    _ = f.handle(.next)
    _ = f.handle(.permissions(wszystkieZgody))
    _ = f.handle(.next)
    // Ponowne wejście w krok 3: znów tylko `status` (aktualne → ok), żadnego `install`.
    #expect(f.handle(.micHeard) == [.stopMicTest, .probeClaude(afterMs: 0)])
    #expect(f.handle(.claude(.found(version: nil, minOk: nil))) == [.hooks(.status(codex: false))])
    #expect(f.handle(.hooksResult(.status(codex: false), .success(statusDoc(.ok)))) == [.setHooksSkipped(false)])
  }

  // MARK: krok 1 — zgody

  @Test func wierszeZgodWygaszoneDoNadaniaPoprzedniego() {
    let m = PamiecFlag()
    var f = poPowitaniu(storage: m)
    #expect(f.permissionRows == [
      PermissionRow(permission: .microphone, state: .ask),
      PermissionRow(permission: .speechRecognition, state: .skipped(.notNeeded)),
      PermissionRow(permission: .accessibility, state: .locked),
      PermissionRow(permission: .inputMonitoring, state: .skipped(.noModule)),
    ])
    #expect(f.state(of: .permissions) == .needsAction(.allow(.microphone)))
    #expect(f.handle(.allow(.accessibility)) == [])                           // wygaszony — bez prośby
    #expect(f.handle(.allow(.microphone)) == [.request(.microphone)])
    _ = f.handle(.permissions([.microphone: .allowed]))
    #expect(f.permissionRows[2] == PermissionRow(permission: .accessibility, state: .ask))
    #expect(f.handle(.allow(.accessibility)) == [.request(.accessibility)])
    #expect(m.wartosci[OnboardingFlow.Key.asked] as? [String] == ["accessibility", "microphone"])
    _ = f.handle(.permissions([.accessibility: .notAllowed]))
    // Dostępność: API mówi tylko tak/nie — po prośbie bez skutku zostaje „Open Settings” (`Onb-1`).
    #expect(f.permissionRows[2] == PermissionRow(permission: .accessibility, state: .openSettings))
    #expect(f.handle(.allow(.accessibility)) == [.openSettings(.accessibility)])
    #expect(!f.canContinue)
    _ = f.handle(.permissions([.accessibility: .allowed]))
    #expect(f.canContinue)
  }

  @Test func zModulemISilnikiemSFDochodzaWiersze() {
    var f = poPowitaniu(storage: PamiecFlag(), context: OnboardingContext(modulePresent: true, speechRecognitionNeeded: true))
    _ = f.handle(.permissions([.microphone: .allowed, .speechRecognition: .notDetermined, .accessibility: .allowed,
                               .inputMonitoring: .notDetermined]))
    #expect(f.permissionRows.map(\.state) == [.allowed, .ask, .allowed, .locked])   // nadana Dostępność zostaje nadana
    _ = f.handle(.permissions([.speechRecognition: .allowed]))
    #expect(f.permissionRows.map(\.state) == [.allowed, .allowed, .allowed, .ask])
    #expect(f.state(of: .permissions) == .needsAction(.allow(.inputMonitoring)))
  }

  @Test func odmowaMikrofonuContinueWithoutVoice() {
    let m = PamiecFlag()
    var f = poPowitaniu(storage: m)
    #expect(!f.offersContinueWithoutVoice)
    _ = f.handle(.permissions([.microphone: .denied, .accessibility: .notAllowed]))
    #expect(f.permissionRows.map(\.state) == [.openSettings, .skipped(.notNeeded), .locked, .skipped(.noModule)])
    #expect(f.offersContinueWithoutVoice)
    #expect(f.handle(.allow(.microphone)) == [.openSettings(.microphone)])
    #expect(f.handle(.continueWithoutVoice) == [])                            // Dostępność jeszcze brak
    #expect(f.voiceDeclined && m.wartosci[OnboardingFlow.Key.voiceDeclined] as? Bool == true)
    #expect(f.permissionRows.map(\.state) == [.skipped(.voiceDeclined), .skipped(.voiceDeclined), .ask, .skipped(.noModule)])
    _ = f.handle(.permissions([.accessibility: .allowed]))
    #expect(f.handle(.next) == [.probeClaude(afterMs: 0)])                    // krok 2 pominięty
    #expect(f.step == .hooks)
    #expect(f.state(of: .microphone) == .skipped)
    #expect(f.handle(.back) == [])
    #expect(f.step == .permissions)                                           // wstecz też omija krok 2
  }

  @Test func bezGlosuIOdmowaPoNadaniuDalejOdrazu() {
    var f = poPowitaniu(storage: PamiecFlag())
    _ = f.handle(.permissions([.microphone: .denied, .accessibility: .allowed]))
    #expect(f.handle(.continueWithoutVoice) == [.probeClaude(afterMs: 0)])    // nic więcej nie czeka — dalej
    #expect(f.step == .hooks)
    #expect(f.handle(.continueWithoutVoice) == [])                            // poza krokiem 1 bez skutku
  }

  @Test func wznowieniePoRestarcieWymuszonymPrzezMacOS() {
    let m = PamiecFlag()
    let ctx = OnboardingContext(modulePresent: true)
    var f = poPowitaniu(storage: m, context: ctx)
    _ = f.handle(.permissions([.microphone: .allowed, .accessibility: .allowed, .inputMonitoring: .notDetermined]))
    #expect(f.handle(.allow(.inputMonitoring)) == [.request(.inputMonitoring)])
    _ = f.handle(.permissions([.inputMonitoring: .denied]))
    #expect(f.handle(.permissions([.inputMonitoring: .allowed])) == [.relaunch])   // przejęcie HID wymaga restartu
    #expect(f.handle(.permissions([.inputMonitoring: .allowed])) == [])            // raz
    // Proces wstaje od nowa: ten sam krok, pamięta, o co już pytał.
    var g = OnboardingFlow(storage: m, context: ctx)
    #expect(g.step == .permissions)
    #expect(g.handle(.start) == [])
    _ = g.handle(.permissions(wszystkieZgody))
    #expect(g.canContinue)
    #expect(g.handle(.next) == [.startMicTest])
    // Restart w kroku 3 → wznowienie w kroku 3.
    m.wartosci[OnboardingFlow.Key.step2] = "hooks"
    var h = OnboardingFlow(storage: m, context: ctx)
    #expect(h.step == .hooks)
    #expect(h.state(of: .permissions) == .ok && h.state(of: .microphone) == .ok)
    #expect(h.handle(.start) == [.probeClaude(afterMs: 0)])
    // Dostępność, o którą już pytano przed restartem: od razu „Open Settings”.
    let n = PamiecFlag()
    n.wartosci[OnboardingFlow.Key.asked] = ["accessibility", "microphone"]
    var k = OnboardingFlow(storage: n)
    _ = k.handle(.permissions([.microphone: .allowed, .accessibility: .notAllowed]))
    #expect(k.permissionRows[2].state == .openSettings)
  }

  @Test func zapisanyKrok2ZOdmowaGlosuWznawiaW3() {
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.step] = 2
    m.wartosci[OnboardingFlow.Key.voiceDeclined] = true
    #expect(OnboardingFlow(storage: m).step == .hooks)
    m.wartosci[OnboardingFlow.Key.step] = 9
    #expect(OnboardingFlow(storage: m).step == .welcome)                    // śmieci w magazynie → od początku
  }

  // MARK: krok 2 — mikrofon

  @Test func testMikrofonuCiszaToWskazowki() {
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.step] = 2
    var f = OnboardingFlow(storage: m)
    #expect(f.handle(.start) == [.startMicTest])
    #expect(f.mic == .listening(heard: false))
    _ = f.handle(.micLevel(0.01, atMs: 1000))
    _ = f.handle(.micLevel(0.02, atMs: 5999))
    #expect(f.mic == .listening(heard: false))
    _ = f.handle(.micLevel(0.01, atMs: 6000))
    #expect(f.mic == .silent)                                                 // `Onb-2-cisza`
    #expect(f.state(of: .microphone) == .needsAction(.confirmMic))
    _ = f.handle(.micLevel(0.4, atMs: 7000))
    #expect(f.mic == .listening(heard: true))
    _ = f.handle(.micLevel(0.0, atMs: 20_000))
    #expect(f.mic == .listening(heard: true))                                 // raz słyszane — bez wskazówek
    _ = f.handle(.micNothing)
    #expect(f.mic == .silent)
    #expect(f.handle(.micSkip) == [.stopMicTest, .probeClaude(afterMs: 0)])
    #expect(f.state(of: .microphone) == .skipped)
  }

  // MARK: krok 3 — Claude Code i hooki

  @Test func krok3BezClaudeBlokadaZPodpowiedzia() {
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.step] = 3
    var f = OnboardingFlow(storage: m)
    _ = f.handle(.start)
    #expect(f.handle(.claude(.missing)) == [.probeClaude(afterMs: OnboardingFlow.claudeRecheckMs)])
    #expect(f.state(of: .hooks) == .blocked(.needsClaude(hint: "curl -fsSL https://claude.ai/install.sh | bash")))
    #expect(!f.canContinue)
    #expect(f.handle(.claude(.missing)) == [.probeClaude(afterMs: 3000)])     // co 3 s, aż się pojawi
    #expect(f.handle(.claude(.found(version: "2.1.311", minOk: false))) == [.hooks(.status(codex: false))])
    #expect(f.hooks.claude.tooOld)
    #expect(f.handle(.claude(.missing)) == [])                                // spóźnione sprawdzenie — pominięte
  }

  @Test func demonNieDzialaBlokada() {
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.step] = 3
    var f = OnboardingFlow(storage: m)
    _ = f.handle(.start)
    #expect(f.handle(.claude(.unknown)) == [.probeClaude(afterMs: 1000)])
    #expect(f.state(of: .hooks) == .checking)
    _ = f.handle(.daemon(running: false))
    #expect(f.handle(.claude(.unknown)) == [.probeClaude(afterMs: 3000)])
    #expect(f.state(of: .hooks) == .blocked(.daemonDown))
  }

  @Test func claudeZHealth() {
    #expect(OnboardingClaude.from(health: nil) == .unknown)
    #expect(OnboardingClaude.from(health: APIHealth()) == .unknown)
    #expect(OnboardingClaude.from(health: APIHealth(claude: HooksClaude(path: nil))) == .missing)
    #expect(OnboardingClaude.from(health: APIHealth(claude: HooksClaude(path: "/c", version: "2.1.3", minOk: true)))
            == .found(version: "2.1.3", minOk: true))
  }

  @Test func podgladZapisRestartSesjiICofniecie() {
    var (f, _) = wKroku3()
    #expect(f.state(of: .hooks) == .checking)
    #expect(f.handle(.installHooks) == [])                                    // przed podglądem nic
    #expect(f.handle(.hooksResult(podglad, .success(previewDoc()))) == [])
    #expect(f.state(of: .hooks) == .needsAction(.installHooks(summary: "Claude: dodamy 13 wpisów tablicy.", diff: "+ \"hooks\"")))
    #expect(!f.canUndo)
    _ = f.handle(.sessions(4))
    #expect(f.handle(.installHooks) == [.hooks(zapis)])
    #expect(f.state(of: .hooks) == .working)
    #expect(f.handle(.installHooks) == [])                                    // drugi klik w trakcie — nic
    #expect(f.handle(.skipHooks) == [])                                       // pominięcie w trakcie zapisu — nic
    #expect(f.handle(.hooksResult(zapis, .success(writeDoc(.installed)))) == [.setHooksSkipped(false)])
    #expect(f.state(of: .hooks) == .needsAction(.restartSessions(count: 4)))  // `Onb-3-restart`
    #expect(f.canContinue && f.canUndo && f.hooks.installedHere)
    // Cofnięcie: podgląd `uninstall --dry-run`, potem zapis z `--expect`, potem znów ekran instalacji.
    #expect(f.handle(.undo) == [.hooks(.uninstall(dryRun: true, expect: nil))])
    let undoPrev = HooksDocument(command: .uninstall, dryRun: true, result: .preview, exitCode: 0, expect: sha,
                                 files: [HooksFile(path: "/h/.claude/settings.json", status: .change, diff: "- x")], summary: "usuniemy")
    #expect(f.handle(.hooksResult(.uninstall(dryRun: true, expect: nil), .success(undoPrev))) == [])
    #expect(f.state(of: .hooks) == .needsAction(.confirmUndo(summary: "usuniemy", diff: "- x")))
    #expect(f.handle(.undo) == [.hooks(.uninstall(dryRun: false, expect: sha))])
    #expect(f.handle(.hooksResult(.uninstall(dryRun: false, expect: sha), .success(writeDoc(.uninstalled, command: .uninstall))))
            == [.hooks(podglad)])
    #expect(!f.hooks.installedHere && f.state(of: .hooks) == .checking)
  }

  @Test func zapisBezSesjiToOk() {
    var (f, _) = wKroku3()
    _ = f.handle(.hooksResult(podglad, .success(previewDoc())))
    _ = f.handle(.installHooks)
    _ = f.handle(.hooksResult(zapis, .success(writeDoc(.installed))))
    #expect(f.state(of: .hooks) == .ok)                                       // nic nie działało przed hookami
    #expect(f.handle(.next) == [])
    #expect(f.step == .sources)
  }

  @Test func odmowaHookowToRunHint() {
    var (f, _) = wKroku3(status: .broken)
    #expect(f.handle(.hooksResult(podglad, .success(refusedDoc()))) == [])
    #expect(f.state(of: .hooks) == .needsAction(.runHint(hintArgv, message: "wpisy także w settings.local.json")))
    #expect(!f.canContinue)
    // Przycisk: najpierw podgląd `hint` (`--dry-run`), potem zapis z `--expect`, potem ponowny podgląd instalacji.
    #expect(f.handle(.runHint) == [.hooks(.hint(hintArgv, dryRun: true, expect: nil))])
    let hintPrev = HooksDocument(command: .uninstall, dryRun: true, result: .preview, exitCode: 0, expect: sha,
                                 files: [HooksFile(path: "/h/.claude/settings.local.json", status: .change, diff: "- y")],
                                 summary: "usuniemy z local")
    #expect(f.handle(.hooksResult(.hint(hintArgv, dryRun: true, expect: nil), .success(hintPrev))) == [])
    #expect(f.state(of: .hooks) == .needsAction(.confirmHint(summary: "usuniemy z local", diff: "- y")))
    #expect(f.handle(.runHint) == [.hooks(.hint(hintArgv, dryRun: false, expect: sha))])
    #expect(f.handle(.hooksResult(.hint(hintArgv, dryRun: false, expect: sha), .success(writeDoc(.uninstalled, command: .uninstall))))
            == [.hooks(podglad)])
    #expect(f.handle(.hooksResult(podglad, .success(previewDoc()))) == [])
    #expect(f.state(of: .hooks) == .needsAction(.installHooks(summary: "Claude: dodamy 13 wpisów tablicy.", diff: "+ \"hooks\"")))
  }

  @Test func odmowaBezHintToBlad() {
    var (f, _) = wKroku3()
    _ = f.handle(.hooksResult(podglad, .success(refusedDoc(hint: nil, code: "symlink"))))
    #expect(f.state(of: .hooks) == .failed(.hooks(code: "symlink", message: "wpisy także w settings.local.json")))
    #expect(f.handle(.runHint) == [])
  }

  @Test func changedSincePreviewJedenPonownyPodglad() {
    var (f, _) = wKroku3()
    _ = f.handle(.hooksResult(podglad, .success(previewDoc())))
    _ = f.handle(.installHooks)
    let wyscig = writeDoc(.error, restart: false, error: changed)
    #expect(f.handle(.hooksResult(zapis, .success(wyscig))) == [.hooks(podglad)])   // jeden automatyczny podgląd
    #expect(f.state(of: .hooks) == .checking)
    _ = f.handle(.hooksResult(podglad, .success(previewDoc(summary: "nowy plan"))))
    #expect(f.state(of: .hooks) == .needsAction(.installHooks(summary: "nowy plan", diff: "+ \"hooks\"")))
    _ = f.handle(.installHooks)
    #expect(f.handle(.hooksResult(zapis, .success(wyscig))) == [])                  // drugi raz — koniec prób
    #expect(f.state(of: .hooks) == .failed(.changedTwice))
  }

  @Test func bladCLIIStaryWynikPominiety() {
    var (f, _) = wKroku3()
    // Wynik innego wywołania niż oczekiwane (spóźniony) nie zmienia stanu.
    #expect(f.handle(.hooksResult(zapis, .success(writeDoc(.installed)))) == [])
    #expect(f.state(of: .hooks) == .checking)
    _ = f.handle(.hooksResult(podglad, .failure(.timeout)))
    #expect(f.state(of: .hooks) == .failed(.cli(.timeout)))
    #expect(f.handle(.hooksResult(podglad, .success(previewDoc()))) == [])          // już nic nie czeka
  }

  @Test func pominiecieHookow() {
    var (f, m) = wKroku3()
    #expect(f.handle(.skipHooks) == [.setHooksSkipped(true)])
    #expect(f.step == .sources && f.state(of: .hooks) == .skipped)
    #expect(m.wartosci[OnboardingFlow.Key.step2] as? String == "sources")
    #expect(f.handle(.hooksResult(podglad, .success(previewDoc()))) == [])          // spóźniony podgląd
  }

  @Test func codexIdzieDoKazdegoWywolania() {
    let ctx = OnboardingContext(codex: true, ownNode: "/app/node")
    var (f, _) = wKroku3(ctx: ctx)
    let p = HooksCall.install(dryRun: true, expect: nil, codex: true)
    _ = f.handle(.hooksResult(p, .success(previewDoc())))
    #expect(f.handle(.installHooks) == [.hooks(.install(dryRun: false, expect: sha, codex: true))])
  }

  @Test func statusInnegoNodeTozNieaktualnePodglad() {
    // `launcher.node` ≠ node aplikacji → nieaktualne (HooksStatusPolicy) → podgląd, nie „Already connected”.
    var (f, _) = wKroku3(status: .ok, ctx: OnboardingContext(ownNode: "/inny/node"))
    #expect(f.state(of: .hooks) == .checking)
    #expect(!f.hooks.alreadyConnected)
  }
}

// MARK: - T-INT-2 (prawdziwy `dockd hooks`; tylko MO_IT=1 + MO_DOCKD + MO_NODE)

/// Wykonuje efekty `.hooks(call)` prawdziwym CLI i oddaje wyniki przepływowi, aż nic nie czeka.
private func wykonaj(_ fx: [OnboardingEffect], _ f: inout OnboardingFlow, _ cli: DaemonCLI) -> [OnboardingEffect] {
  var reszta: [OnboardingEffect] = []
  var kolejka = fx
  while !kolejka.isEmpty {
    let e = kolejka.removeFirst()
    if case let .hooks(c) = e { kolejka += f.handle(.hooksOutput(c, cli.hooks(c))) } else { reszta.append(e) }
  }
  return reszta
}

@Suite struct OnboardingHooksIntegrationTests {
  static var itEnabled: Bool { DaemonProcessTests.itEnabled }

  /// T-INT-2 (D3 v2 §14.3, DT-16): automat kroku 3 na prawdziwym `dockd hooks` z `HOME` i `MC_DOCK_DIR`
  /// w katalogu tymczasowym (nigdy `~/.claude`): status → podgląd → zapis z `--expect` → cofnięcie przywraca
  /// `settings.json` bajt w bajt; zmiana pliku między podglądem a zapisem → `changed-since-preview` → jeden ponowny
  /// podgląd → zapis → cofnięcie przywraca zmieniony plik bajt w bajt.
  @Test(.enabled(if: OnboardingHooksIntegrationTests.itEnabled), .tags(.integration))
  func tInt2HookiPodgladZapisCofniecie() throws {
    let loc = try #require(DaemonLocation.development(env: ProcessInfo.processInfo.environment))
    let dir = try makeTempDir("tint2")
    defer { try? FileManager.default.removeItem(at: dir) }
    let home = dir.appendingPathComponent("home"), dock = dir.appendingPathComponent("dock")
    let claudeDir = home.appendingPathComponent(".claude")
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dock, withIntermediateDirectories: true)
    let settings = claudeDir.appendingPathComponent("settings.json")
    let oryginal = Data("{\n  \"model\": \"opus\",\n  \"hooks\": {\n    \"Stop\": []\n  }\n}\n".utf8)
    try oryginal.write(to: settings)
    let port = 47979                                                          // piaskownica 47960–47999, nie 47823
    #expect(port != DOCK_PORT_DEFAULT)
    let cli = DaemonCLI(location: loc,
                        environment: ["HOME": home.path, "MC_DOCK_DIR": dock.path, "MC_DOCK_PORT": String(port),
                                      "MC_DOCK_NOTIFY": "0", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8"],
                        cwd: dir.path)
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.step] = 3
    var f = OnboardingFlow(storage: m, context: OnboardingContext(ownNode: loc.node))
    #expect(f.handle(.start) == [.probeClaude(afterMs: 0)])
    var reszta = wykonaj(f.handle(.claude(.found(version: nil, minOk: nil))), &f, cli)
    #expect(reszta.isEmpty)
    guard case .needsAction(.installHooks(_, let diff)) = f.state(of: .hooks) else {
      Issue.record("po podglądzie oczekiwane „Install hooks”, jest \(f.state(of: .hooks))"); return
    }
    #expect(!diff.isEmpty)
    #expect(try Data(contentsOf: settings) == oryginal)                       // podgląd niczego nie zapisał
    reszta = wykonaj(f.handle(.installHooks), &f, cli)
    #expect(reszta == [.setHooksSkipped(false)])
    #expect(f.state(of: .hooks) == .ok && f.hooks.installedHere)
    #expect(try Data(contentsOf: settings) != oryginal)
    // Cofnięcie: podgląd, potem zapis; plik bajt w bajt jak przed instalacją.
    _ = wykonaj(f.handle(.undo), &f, cli)
    guard case .needsAction(.confirmUndo) = f.state(of: .hooks) else {
      Issue.record("po podglądzie cofnięcia oczekiwane potwierdzenie, jest \(f.state(of: .hooks))"); return
    }
    _ = wykonaj(f.handle(.undo), &f, cli)
    #expect(try Data(contentsOf: settings) == oryginal, "uninstall nie przywrócił pliku bajt w bajt")
    guard case .needsAction(.installHooks) = f.state(of: .hooks) else {
      Issue.record("po cofnięciu oczekiwany znów ekran instalacji, jest \(f.state(of: .hooks))"); return
    }
    // Wyścig: plik zmienia się między podglądem a zapisem → jeden ponowny podgląd, potem zapis przechodzi.
    let zmieniony = Data("{\n  \"model\": \"sonnet\",\n  \"hooks\": {\n    \"Stop\": []\n  }\n}\n".utf8)
    try zmieniony.write(to: settings)
    var widzianyPonownyPodglad = false
    var kolejka = f.handle(.installHooks)
    while let e = kolejka.first {
      kolejka.removeFirst()
      guard case let .hooks(c) = e else { continue }
      let r = cli.hooks(c)
      if case let .success(o) = r, o.document.error?.kind == "changed-since-preview" { widzianyPonownyPodglad = true }
      kolejka += f.handle(.hooksOutput(c, r))
    }
    #expect(widzianyPonownyPodglad, "zapis po zmianie pliku powinien dać changed-since-preview")
    guard case .needsAction(.installHooks) = f.state(of: .hooks) else {
      Issue.record("po ponownym podglądzie oczekiwane „Install hooks”, jest \(f.state(of: .hooks))"); return
    }
    _ = wykonaj(f.handle(.installHooks), &f, cli)
    #expect(f.state(of: .hooks) == .ok)
    _ = wykonaj(f.handle(.undo), &f, cli)
    _ = wykonaj(f.handle(.undo), &f, cli)
    #expect(try Data(contentsOf: settings) == zmieniony, "uninstall po wyścigu nie przywrócił pliku bajt w bajt")
  }

  // MARK: v2 — tryby, wersje, migracja (WP-ONBOARDING2 §5.2)

  @Test func widgetPoKrokachKonfiguracji() {
    // Przewodnik przerwany na `sources` nie może trzymać widgetu wyłączonego.
    let m = PamiecFlag()
    #expect(!OnboardingFlow.widgetAllowed(storage: m))
    for s in [OnboardingStep.welcome, .permissions, .microphone, .hooks] {
      m.wartosci[OnboardingFlow.Key.step2] = s.rawValue
      #expect(!OnboardingFlow.widgetAllowed(storage: m), "\(s.rawValue): konfiguracja jeszcze trwa")
    }
    for s in [OnboardingStep.sources, .card, .notify, .focus, .glauka, .finish] {
      m.wartosci[OnboardingFlow.Key.step2] = s.rawValue
      #expect(OnboardingFlow.widgetAllowed(storage: m), "\(s.rawValue): za konfiguracją")
    }
    m.wartosci[OnboardingFlow.Key.step2] = nil
    m.wartosci[OnboardingFlow.Key.completedVersion] = 2
    #expect(OnboardingFlow.widgetAllowed(storage: m))
  }

  @Test func startWedlugWersji() {
    let m = PamiecFlag()
    #expect(OnboardingFlow.startMode(storage: m) == .full && !OnboardingFlow.setupDone(storage: m))
    m.wartosci[OnboardingFlow.Key.completedVersion] = 1
    #expect(OnboardingFlow.startMode(storage: m) == .guide && OnboardingFlow.setupDone(storage: m))
    #expect(OnboardingFlow.needsOnboarding(storage: m))
    m.wartosci[OnboardingFlow.Key.completedVersion] = 2
    #expect(OnboardingFlow.startMode(storage: m) == nil && OnboardingFlow.setupDone(storage: m))
    #expect(!OnboardingFlow.needsOnboarding(storage: m))
    m.wartosci[OnboardingFlow.Key.completedVersion] = 3
    #expect(OnboardingFlow.startMode(storage: m) == nil)
  }

  @Test func poV1SamPrzewodnikRazISkipTour() {
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.completedVersion] = 1
    m.wartosci[OnboardingFlow.Key.step] = 2                                  // stary krok po v1 — nie migruje
    var f = OnboardingFlow(storage: m, mode: .guide)
    #expect(f.step == .welcome && f.total == 7 && f.position == 1)
    #expect(f.offersSkipTour && !f.canGoBack)
    #expect(f.handle(.later) == [])                                          // „Later” tylko w trybie full
    #expect(f.handle(.next) == [])
    #expect(f.step == .sources && f.position == 2 && m.wartosci[OnboardingFlow.Key.step2] as? String == "sources")
    #expect(f.handle(.back) == [] && f.step == .welcome)                     // wstecz w obrębie przewodnika
    _ = f.handle(.next)
    // Zamknięcie okna: następny start wraca na zapamiętany ekran przewodnika.
    let g = OnboardingFlow(storage: m, mode: .guide)
    #expect(g.step == .sources)
    #expect(f.handle(.skipTour) == [.finish])
    #expect(m.wartosci[OnboardingFlow.Key.completedVersion] as? Int == 2 && m.wartosci[OnboardingFlow.Key.step2] == nil)
    #expect(OnboardingFlow.startMode(storage: m) == nil)
  }

  @Test func laterNaPowitaniuZamykaBezKonca() {
    let m = PamiecFlag()
    var f = OnboardingFlow(storage: m)
    #expect(!f.offersSkipTour)
    #expect(f.handle(.skipTour) == [])                                       // full + welcome: zamiast tego „Later”
    #expect(f.handle(.later) == [.close])
    #expect(!f.finished && m.wartosci[OnboardingFlow.Key.completedVersion] == nil)
    _ = f.handle(.next)
    #expect(f.handle(.later) == [])                                          // poza powitaniem bez skutku
    // Skip tour na ekranie przewodnika w trybie full kończy z wersją 2.
    var h = OnboardingFlow(storage: m)
    #expect(h.step == .permissions)
    m.wartosci[OnboardingFlow.Key.step2] = "card"
    h = OnboardingFlow(storage: m)
    #expect(h.step == .card && h.offersSkipTour)
    #expect(h.handle(.skipTour) == [.finish])
    #expect(OnboardingFlow.completedVersion(storage: m) == 2)
  }

  @Test func zMenuBezZapisuWersjiIEkranu() {
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.completedVersion] = 1
    m.wartosci[OnboardingFlow.Key.step2] = "focus"
    var f = OnboardingFlow(storage: m, mode: .guide, persistent: false)
    #expect(f.step == .welcome)                                              // z menu zawsze od powitania
    _ = f.handle(.next)
    _ = f.handle(.next)
    #expect(f.step == .card && m.wartosci[OnboardingFlow.Key.step2] as? String == "focus")
    #expect(f.handle(.skipTour) == [.finish])
    #expect(m.wartosci[OnboardingFlow.Key.completedVersion] as? Int == 1)    // wersja bez zmian
    #expect(m.wartosci[OnboardingFlow.Key.step2] as? String == "focus")      // krok bez zmian
    var d = OnboardingFlow(storage: PamiecFlag(), mode: .guide, persistent: false)
    for _ in 0..<6 { _ = d.handle(.next) }
    #expect(d.step == .finish && d.handle(.next) == [.finish] && d.storage.object(forKey: OnboardingFlow.Key.completedVersion) == nil)
  }

  @Test func migracjaKrokuV1() {
    for (n, want) in [(1, OnboardingStep.permissions), (2, .microphone), (3, .hooks), (4, .sources)] {
      let m = PamiecFlag()
      m.wartosci[OnboardingFlow.Key.step] = n
      #expect(OnboardingFlow(storage: m).step == want)
      #expect(OnboardingStep.legacy(n) == want)
    }
    #expect(OnboardingStep.legacy(0) == nil && OnboardingStep.legacy(5) == nil)
    // Nowy klucz wygrywa ze starym; stary czytany tylko przy `completedVersion == 0`.
    let m = PamiecFlag()
    m.wartosci[OnboardingFlow.Key.step] = 3
    m.wartosci[OnboardingFlow.Key.step2] = "permissions"
    #expect(OnboardingFlow(storage: m).step == .permissions)
    let v1 = PamiecFlag()
    v1.wartosci[OnboardingFlow.Key.step] = 3
    v1.wartosci[OnboardingFlow.Key.completedVersion] = 1
    #expect(OnboardingFlow(storage: v1).step == .welcome)
    // Zapisany ekran spoza trybu (`hooks` w trybie guide) → początek przewodnika.
    let g = PamiecFlag()
    g.wartosci[OnboardingFlow.Key.step2] = "hooks"
    #expect(OnboardingFlow(storage: g, mode: .guide).step == .welcome)
  }

  @Test func bezPluginuEkranFocusWypada() {
    var f = OnboardingFlow(storage: PamiecFlag(), mode: .guide, persistent: false)
    #expect(f.total == 7 && f.plugin == nil)
    _ = f.handle(.plugin(false))
    #expect(f.total == 6 && !f.sequence.contains(.focus))
    for _ in 0..<3 { _ = f.handle(.next) }
    #expect(f.step == .notify)
    _ = f.handle(.next)
    #expect(f.step == .glauka && f.position == 5)
    _ = f.handle(.back)
    #expect(f.step == .notify)
    // Plugin podłączony w trakcie: focus wraca do trasy.
    _ = f.handle(.plugin(true))
    _ = f.handle(.next)
    #expect(f.step == .focus && f.total == 7)
    // Plugin odłączony, gdy użytkownik stoi na focus: licznik się nie przestawia pod nim.
    _ = f.handle(.plugin(false))
    #expect(f.step == .focus && f.total == 7 && f.position == 5)
    _ = f.handle(.next)
    #expect(f.step == .glauka && f.total == 6)
  }
}
