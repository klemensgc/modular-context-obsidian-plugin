// ConnectFlowTests: start aplikacji i migracja stanu przewodnika, warunek
// widgetu bez przewodnika, wybór Codexa, automat okna „Connect your agents” (podgląd → zapis → ekran po podłączeniu
// sterowany stanem usługi → Undo), zdania z liczb `files[].changes` i plik `.command` pierwszej sesji; polecenie
// `modularos` i notka (`dockd agent-link`): podgląd z czterema pozycjami, zapis po hookach, Undo przed hookami,
// niepowodzenie drugiego zapisu w obu kierunkach, znacznik gestu tylko po udanym zapisie z kliknięcia, tryb „Set up…”.
import Foundation
import MOCore
import Testing

private func doc(_ result: HooksResult, command: HooksCommand = .install, dryRun: Bool? = true, expect: String? = nil,
                 files: [HooksFile] = [], backups: [String] = [], error: DaemonCLIErrorInfo? = nil,
                 summary: String = "", exit: Int = 0) -> HooksDocument {
  HooksDocument(command: command, dryRun: dryRun, result: result, exitCode: exit, expect: expect, files: files,
                error: error, summary: summary, backups: backups)
}

private let sha = String(repeating: "a", count: 64)
private let home = NSHomeDirectory()
private let claudeFile = HooksFile(target: "claude", path: home + "/.claude/settings.json", status: .change,
                                   diff: "+ dock-hook", changes: HooksFileChanges(added: Array(repeating: "x", count: 13),
                                                                                 foreignKept: 13))
private let codexFile = HooksFile(target: "codex", path: home + "/.codex/hooks.json", status: .new, diff: "+ codex",
                                  changes: HooksFileChanges(added: ["a", "b", "c"]))
private let linkSha = String(repeating: "b", count: 64)
private let commandFile = HooksFile(target: "command", path: home + "/.local/bin/modularos", status: .new,
                                    diff: "=== command", changes: HooksFileChanges(added: ["command"]))
private let noteFile = HooksFile(target: "note", path: home + "/.claude/skills/modularos/SKILL.md", status: .new,
                                 diff: "=== note", changes: HooksFileChanges(added: ["note"]))
private func linkDoc(_ result: HooksResult, command: HooksCommand = .install, dryRun: Bool? = true, expect: String? = nil,
                     files: [HooksFile] = [], error: DaemonCLIErrorInfo? = nil, exit: Int = 0) -> HooksDocument {
  HooksDocument(command: command, dryRun: dryRun, result: result, exitCode: exit, expect: expect, files: files,
                error: error, summary: "")
}
private let linkPreview = linkDoc(.preview, expect: linkSha, files: [commandFile, noteFile])

@Suite struct FirstRunTests {
  @Test func nowyUzytkownikDostajeConnectNieSetUp() {
    let s = PamiecFlag()
    #expect(FirstRun.needsHooksVerdict(storage: s))
    #expect(FirstRun.decide(storage: s, hooks: nil) == .connect)
    #expect(FirstRun.decide(storage: s, hooks: .missing) == .connect)
    // Akt 1 okna Set Up nie ma już znaczenia dla startu.
    SetupGate.markAct1Done(storage: s)
    #expect(FirstRun.decide(storage: s, hooks: .missing) == .connect)
  }

  @Test func hookiAktualneBezOkna() {
    #expect(FirstRun.decide(storage: PamiecFlag(), hooks: .current) == .alreadyConnected)
  }

  @Test func poDecyzjiOknoNieWraca() {
    let s = PamiecFlag()
    FirstRun.markConnectDone(storage: s)
    #expect(!FirstRun.needsHooksVerdict(storage: s))
    #expect(FirstRun.decide(storage: s, hooks: .missing) == .none)
  }

  @Test func migracjaStanuPrzewodnika() {
    let v1 = PamiecFlag()
    v1.set(1, forKey: OnboardingFlow.Key.completedVersion)
    // po aktualizacji z v1 przewodnik nie otwiera się sam (jest w menu i pod „Take the tour”); okno Connect też nie.
    #expect(FirstRun.decide(storage: v1, hooks: .missing) == .none)
    #expect(FirstRun.connectDone(storage: v1))
    #expect(FirstRun.decide(storage: v1, hooks: nil) == .none)
    let v2 = PamiecFlag()
    v2.set(OnboardingFlow.currentVersion, forKey: OnboardingFlow.Key.completedVersion)
    #expect(FirstRun.decide(storage: v2, hooks: nil) == .none)
    // Przerwany pełny przewodnik (zapisany ekran, wersja 0): teraz Connect, nie powrót do przewodnika.
    let mid = PamiecFlag()
    mid.set(OnboardingStep.card.rawValue, forKey: OnboardingFlow.Key.step2)
    #expect(FirstRun.decide(storage: mid, hooks: .missing) == .connect)
  }
}

@Suite struct WidgetGateTests {
  @Test func widgetZeStanuUslugiIHookowBezPrzewodnika() {
    let s = PamiecFlag()
    #expect(!WidgetGate.allowed(storage: s, hooks: nil, daemonRunning: true))
    #expect(!WidgetGate.allowed(storage: s, hooks: .current, daemonRunning: false))
    #expect(WidgetGate.allowed(storage: s, hooks: .current, daemonRunning: true))
    #expect(WidgetGate.allowed(storage: s, hooks: .outdated, daemonRunning: true))
    #expect(WidgetGate.allowed(storage: s, hooks: .skipped, daemonRunning: true))   // „Not now”
    #expect(!WidgetGate.allowed(storage: s, hooks: .missing, daemonRunning: true))
    #expect(!WidgetGate.allowed(storage: s, hooks: .failed, daemonRunning: true))
  }

  @Test func ukonczonyAlboOdlozonyPrzewodnikDalejMaWidget() {
    let done = PamiecFlag()
    done.set(2, forKey: OnboardingFlow.Key.completedVersion)
    #expect(WidgetGate.allowed(storage: done, hooks: nil, daemonRunning: false))
    let pastHooks = PamiecFlag()                                                    // przewodnik zamknięty na `card`
    pastHooks.set(OnboardingStep.card.rawValue, forKey: OnboardingFlow.Key.step2)
    #expect(WidgetGate.allowed(storage: pastHooks, hooks: nil, daemonRunning: false))
    let atPermissions = PamiecFlag()                                                // odłożony przed konfiguracją
    atPermissions.set(OnboardingStep.permissions.rawValue, forKey: OnboardingFlow.Key.step2)
    #expect(!WidgetGate.allowed(storage: atPermissions, hooks: nil, daemonRunning: false))
    #expect(WidgetGate.allowed(storage: atPermissions, hooks: .current, daemonRunning: true))
  }

  @Test func razWlaczonyZostaje() {
    let s = PamiecFlag()
    WidgetGate.markUnlocked(storage: s)
    #expect(WidgetGate.allowed(storage: s, hooks: .missing, daemonRunning: false))
  }
}

@Suite struct CodexChoiceTests {
  @Test func wykrytyToZaznaczony() {
    let s = PamiecFlag()
    #expect(CodexChoice.detected(codexDirExists: false, codexOnPath: true))
    #expect(!CodexChoice.detected(codexDirExists: false, codexOnPath: false))
    #expect(CodexChoice.selected(storage: s, detected: true))
    #expect(!CodexChoice.selected(storage: s, detected: false))
    CodexChoice.save(false, storage: s)
    #expect(!CodexChoice.selected(storage: s, detected: true))
    #expect(s.object(forKey: "hooks.codexSelected") as? Bool == false)
  }

  @Test func codexWPath() {
    let hit: Set = ["/opt/homebrew/bin/codex"]
    #expect(CodexChoice.onPath("/usr/bin:/opt/homebrew/bin", exists: { hit.contains($0) }))
    #expect(!CodexChoice.onPath("/usr/bin::", exists: { hit.contains($0) }))
    #expect(!CodexChoice.onPath(nil, exists: { _ in true }))
  }
}

@Suite struct ConnectFlowTests {
  @Test func podgladPotemZapisZExpectICodexem() {
    var f = ConnectFlow(hasNotch: true, codexFound: true)
    #expect(f.codexSelected)                                                 // wykryty = zaznaczony
    #expect(f.handle(.start) == [.preview(codex: true)])
    #expect(f.handle(.connect) == [])                                        // podgląd w toku
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile, codexFile]))))
    #expect(f.handle(link: .previewOutput(.success(linkPreview))) == [])
    #expect(f.preview?.expect == sha && f.preview?.linkExpect == linkSha)            // para sum
    #expect(f.handle(.connect) == [.setHooksSkipped(false), .install(expect: sha, codex: true)])
    #expect(f.phase == .installing)
    let fx = f.handle(.installOutput(.success(doc(.installed, dryRun: false,
                                                  backups: [home + "/.modular-context/dock/backups/settings.json.1"]))))
    // Najpierw hooki, potem polecenie i notka z sumą ich podglądu.
    #expect(fx == [.markConnectDone, .recheckHooks, .linkInstall(expect: linkSha)])
    #expect(f.phase == .connected && f.linking)
    #expect(f.installed?.codex == true)
    #expect(f.handle(link: .installOutput(.success(linkDoc(.installed, dryRun: false)))) == [.setLinkedByGesture(true)])
    #expect(!f.linking && f.linked && f.problem == nil)
  }

  /// Polecenie i notka nie weszły po hookach: główny przycisk „Next: …” zostaje, powód stoi w jednym cichym zdaniu.
  /// Przyczyna trwała (cudzy plik): zdanie mówi, co zrobić, bez „Try again” w pętli. Przyczyna chwilowa: cichy
  /// „Try again” obok zdania zapisuje tylko polecenie i notkę.
  @Test func drugiZapisPrzyConnectNieWyszedl() {
    var f = connected(sessions: 0, linked: false)
    let refused = linkDoc(.refused, dryRun: false, error: DaemonCLIErrorInfo(kind: "refusal", code: "foreign-file",
                                                                             path: home + "/.local/bin/modularos"), exit: 2)
    #expect(f.handle(link: .installOutput(.success(refused))) == [], "bez znacznika gestu")
    #expect(f.phase == .connected && !f.linked)
    var s = ConnectScreen.make(f)
    #expect(s.primary == ConnectButton("Next: set up with Claude", .meetGuide))
    #expect(s.message == nil)
    #expect(s.quiet == "The modularos command can't be added: a different file is already at ~/.local/bin/modularos. "
      + "Move that file, then choose Set up… in Settings › Agents.")
    #expect(s.quietLink == nil, "bez „Try again” przy przyczynie trwałej")
    #expect(f.handle(.connect) == [], "powtórka bez zmiany na dysku nie idzie")
    #expect(f.handle(.meetGuide) == [.markConnectDone, .meetGuide])
    // Awaria wywołania (usługa nie odpowiada): zdanie, cichy „Try again” i dalej główny przycisk.
    var g = connected(sessions: 0, linked: false)
    _ = g.handle(link: .installOutput(.failure(.timeout)))
    s = ConnectScreen.make(g)
    #expect(s.primary == ConnectButton("Next: set up with Claude", .meetGuide))
    #expect(s.quiet == "The agents service did not answer in time, so the command for Claude was not changed.")
    #expect(s.quietLink == ConnectLink("Try again", .connect))
    #expect(g.handle(.connect) == [.linkInstall(expect: nil)])
    #expect(g.handle(link: .installOutput(.success(linkDoc(.installed, dryRun: false)))) == [.setLinkedByGesture(true)])
    #expect(ConnectScreen.make(g).quiet == nil && ConnectScreen.make(g).quietLink == nil)
  }

  /// Podgląd agent-link odmówił (cudzy `~/.local/bin/modularos`): ekran obiecuje tylko ustawienia i mówi jednym cichym
  /// zdaniem, dlaczego polecenia nie będzie; Connect zapisuje hooki i nie próbuje drugiego zapisu.
  @Test func podgladOdmowilEkranObiecujeTylkoUstawienia() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile]))))
    let refused = linkDoc(.refused, error: DaemonCLIErrorInfo(kind: "refusal", code: "foreign-file", path: home + "/.local/bin/modularos"), exit: 2)
    _ = f.handle(link: .previewOutput(.success(refused)))
    var s = ConnectScreen.make(f)
    #expect(s.tips.map(\.title) == ["Claude Code settings"])
    #expect(s.lead == "Connect adds one thing to this Mac. Nothing else changes.")
    #expect(s.quiet == "The modularos command can't be added: a different file is already at ~/.local/bin/modularos.")
    #expect(s.small == nil)
    #expect(s.primary == ConnectButton("Connect", .connect))
    // „Show changes” stoi przy cichym zdaniu o odmowie (pokazuje, co Connect jednak zapisze), nie w stopce.
    #expect(s.quietLink == ConnectLink("Show changes", nil, showsDiff: true) && !s.links.contains { $0.showsDiff })
    #expect(f.handle(.connect) == [.setHooksSkipped(false), .install(expect: sha, codex: false)])
    #expect(f.handle(.installOutput(.success(doc(.installed, dryRun: false)))) == [.markConnectDone, .recheckHooks])
    #expect(!f.linking && !f.linked)
    s = ConnectScreen.make(f)
    #expect(s.title == "Connected." && s.primary == ConnectButton("Next: set up with Claude", .meetGuide))
    #expect(s.quiet?.hasSuffix("Move that file, then choose Set up… in Settings › Agents.") == true && s.quietLink == nil)
    // Notka: instalacja odmawia w całości, więc zdanie mówi o obu.
    var g = ConnectFlow(hasNotch: true)
    _ = g.handle(.start)
    let note = linkDoc(.refused, error: DaemonCLIErrorInfo(kind: "refusal", code: "foreign-file",
                                                           path: home + "/.claude/skills/modularos/SKILL.md"), exit: 2)
    _ = g.handle(link: .previewOutput(.success(note)))
    #expect(ConnectScreen.make(g).quiet == "The modularos command and note can't be added: a different file is already at "
      + "~/.claude/skills/modularos/SKILL.md.")
    // Odmowa chwilowa (usługa nie odpowiada) nie odbiera obietnicy: zapis i tak spróbuje.
    var h = ConnectFlow(hasNotch: true)
    _ = h.handle(.start)
    _ = h.handle(link: .previewOutput(.failure(.timeout)))
    #expect(ConnectScreen.make(h).tips.count == 3 && h.linkBlocked == nil)
  }

  /// „Set up…”: zapis po podglądzie dał `changed-since-preview`; „Try again” robi nowy podgląd (bez starej sumy),
  /// a dopiero następne „Set up” zapisuje z nową sumą.
  @Test func trybSetUpZmienionyPoPodgladzieTryAgainToNowyPodglad() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(link: .show(gesture: false))
    _ = f.handle(link: .previewOutput(.success(linkPreview)))
    #expect(f.handle(.connect) == [.linkInstall(expect: linkSha)])
    let stale = linkDoc(.error, dryRun: false, error: DaemonCLIErrorInfo(kind: "changed-since-preview", code: "changed-since-preview"), exit: 1)
    _ = f.handle(link: .installOutput(.success(stale)))
    #expect(ConnectScreen.make(f).primary == ConnectButton("Try again", .connect))
    #expect(f.handle(.connect) == [.linkPreview], "nowy podgląd, nie ta sama odmowa")
    #expect(f.phase == .rows)
    let fresh = String(repeating: "c", count: 64)
    _ = f.handle(link: .previewOutput(.success(linkDoc(.preview, expect: fresh, files: [commandFile, noteFile]))))
    #expect(f.handle(.connect) == [.linkInstall(expect: fresh)])
    // Cudzy plik w podglądzie „Set up…”: zdanie, co zrobić, a „Try again” sprawdza jeszcze raz (bez zapisu).
    var g = ConnectFlow(hasNotch: true)
    _ = g.handle(link: .show(gesture: false))
    _ = g.handle(link: .previewOutput(.success(linkDoc(.refused, error: DaemonCLIErrorInfo(kind: "refusal", code: "symlink",
                                                                                            path: home + "/.local/bin/modularos"), exit: 2))))
    let s = ConnectScreen.make(g)
    // Bez obietnicy dwóch rzeczy i bez zdania o zgodzie: jedno zdanie, co blokuje i co zrobić, z cichym „Try again”.
    #expect(s.lead == AgentCopy.setUpBlockedLead && s.tips.isEmpty && s.small == nil && s.primary == nil)
    #expect(s.quiet == "The modularos command can't be added: ~/.local/bin/modularos is a link. Move that link, then try again.")
    #expect(s.quietLink == ConnectLink("Try again", .connect))
    #expect(g.handle(.connect) == [.linkPreview])
    // W trakcie ponownego sprawdzania ekran dalej nie obiecuje dwóch rzeczy ani zgody.
    let checking = ConnectScreen.make(g)
    #expect(checking.lead == AgentCopy.setUpBlockedLead && checking.tips.isEmpty && checking.small == nil)
    #expect(checking.note == ConnectCopy.checkingChanges && checking.quietLink == nil && checking.primary == nil)
    // Cel nadal zajęty: ten sam ekran; zwolniony: zwykły podgląd z „Set up”.
    _ = g.handle(link: .previewOutput(.success(linkDoc(.refused, error: DaemonCLIErrorInfo(kind: "refusal", code: "symlink",
                                                                                            path: home + "/.local/bin/modularos"), exit: 2))))
    #expect(ConnectScreen.make(g).lead == AgentCopy.setUpBlockedLead)
    #expect(g.handle(.connect) == [.linkPreview])
    _ = g.handle(link: .previewOutput(.success(linkPreview)))
    #expect(ConnectScreen.make(g).lead != AgentCopy.setUpBlockedLead && ConnectScreen.make(g).primary?.event == .connect)
    // Zapis odmówił dopiero po podglądzie (cudza notka podłożona w międzyczasie): ten sam ekran, bez znacznika gestu.
    var h = ConnectFlow(hasNotch: true)
    _ = h.handle(link: .show(gesture: false))
    _ = h.handle(link: .previewOutput(.success(linkPreview)))
    #expect(h.handle(.connect) == [.linkInstall(expect: linkSha)])
    let foreignNote = linkDoc(.refused, dryRun: false, error: DaemonCLIErrorInfo(kind: "refusal", code: "foreign-file",
                                                                                 path: home + "/.claude/skills/modularos/SKILL.md"), exit: 2)
    #expect(h.handle(link: .installOutput(.success(foreignNote))) == [], "bez znacznika gestu")
    let t = ConnectScreen.make(h)
    #expect(t.lead == AgentCopy.setUpBlockedLead && t.tips.isEmpty && t.small == nil)
    #expect(t.quiet == "The modularos command and note can't be added: a different file is already at "
      + "~/.claude/skills/modularos/SKILL.md. Move that file, then try again.")
    #expect(h.handle(.connect) == [.linkPreview], "„Try again” robi nowy podgląd")
  }

  /// Undo: najpierw polecenie i notka (znacznik gestu zdjęty od razu), potem hooki. Drugi zapis (hooki) nie wyszedł:
  /// zdanie i „Try again”, które powtarza całe Undo (agent-link ma już nic do usunięcia).
  @Test func drugiZapisPrzyUndoNieWyszedl() {
    var f = connected(sessions: 1)
    #expect(f.handle(.undo) == [.setLinkedByGesture(false), .linkUninstallPreview])
    _ = f.handle(link: .undoPreviewOutput(.success(linkDoc(.preview, command: .uninstall, expect: linkSha))))
    #expect(f.handle(link: .undoOutput(.success(linkDoc(.uninstalled, command: .uninstall, dryRun: false)))) == [.uninstallPreview])
    _ = f.handle(.undoPreviewOutput(.success(doc(.preview, command: .uninstall, expect: sha))))
    let locked = doc(.error, command: .uninstall, dryRun: false,
                     error: DaemonCLIErrorInfo(kind: "locked", code: "locked", message: "Another writer."), exit: 1)
    #expect(f.handle(.undoOutput(.success(locked))) == [])
    #expect(f.phase == .connected && !f.linked)
    let s = ConnectScreen.make(f)
    #expect(s.quiet == "Another writer." && s.quietLink == ConnectLink("Try again", .undo))
    #expect(s.primary?.event != .undo, "główny przycisk prowadzi dalej")
    #expect(f.handle(.undo) == [.setLinkedByGesture(false), .linkUninstallPreview])
    #expect(f.handle(link: .undoPreviewOutput(.success(linkDoc(.nothingToRemove, command: .uninstall)))) == [.uninstallPreview])
  }

  @Test func odznaczenieCodexaToNowyPodgladBezFlagi() {
    var f = ConnectFlow(hasNotch: true, codexFound: true)
    _ = f.handle(.start)
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile, codexFile]))))
    #expect(f.handle(.toggleCodex(false)) == [.saveCodex(false), .preview(codex: false)])
    #expect(!f.codexSelected)
    // Zapisany wybór przeżywa późne wykrycie z PATH.
    var g = ConnectFlow(hasNotch: true, codexFound: false, codexChoice: false)
    _ = g.handle(.codexDetected(true))
    #expect(!g.codexSelected)
    var h = ConnectFlow(hasNotch: true)
    #expect(h.handle(.codexDetected(true)) == [.preview(codex: true)])
    #expect(h.codexSelected)
  }

  @Test func zmienionyPlikJedenPonownyPodglad() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile]))))
    _ = f.handle(.connect)
    let stale = doc(.error, dryRun: false, error: DaemonCLIErrorInfo(kind: "conflict", code: "changed-since-preview",
                                                                     message: "The file changed."), exit: 1)
    #expect(f.handle(.installOutput(.success(stale))) == [.preview(codex: false)])
    #expect(f.phase == .rows)
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile]))))
    _ = f.handle(.connect)
    _ = f.handle(.installOutput(.success(stale)))
    #expect(f.phase == .failed("The file changed."))
    // Zawsze droga dalej: Try again (= Connect) i Not now.
    let s = ConnectScreen.make(f)
    #expect(s.primary?.event == .connect && s.links.contains { $0.event == .notNow })
    // „Try again” to znów zapis: stała stopka okna niesie zdanie ostatniego podglądu z pełną ścieżką pliku (K6H).
    #expect(s.note != nil && s.note == f.preview?.sentence)
    let lay = HubConnectLines.layout(s)
    #expect(lay.mainWrite?.kind == .connectWrite(.connect) && lay.footer == [f.preview!.sentence])
  }

  @Test func notNowZamykaIPomijaHooki() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    #expect(f.handle(.notNow) == [.setHooksSkipped(true), .markConnectDone, .recheckHooks, .close])
    var g = ConnectFlow(hasNotch: true)
    // Krzyżyk przed decyzją = „Not now” (okno już się zamyka, więc bez `.close`); szczegóły: ConnectKrzyzykTests.
    #expect(g.handle(.closed) == [.setHooksSkipped(true), .markConnectDone, .recheckHooks])
  }

  @Test func ekranPoPodlaczeniuSterowanyStanemUslugi() {
    #expect(ConnectedScene.make(sessions: 3, liveEvent: false) == .restart(count: 3))
    #expect(ConnectedScene.make(sessions: 0, liveEvent: false) == .startSession)
    #expect(ConnectedScene.make(sessions: 2, liveEvent: true) == .firstDot)

    var f = connected(sessions: 3)
    var s = ConnectScreen.make(f)
    #expect(s.title == "Connected. Look up." && s.lead == "3 sessions are showing at the notch.")
    #expect(s.message?.bold == "Restart running sessions to see live status.")
    #expect(s.primary?.label == "Continue" && s.secondary?.label == "Done for now")
    #expect(s.links.map(\.label).contains("How modularOS works · 1 min") && !s.links.map(\.label).contains("More you can add in Setup"))

    _ = f.handle(.sessions(0))
    s = ConnectScreen.make(f)
    #expect(s.title == "Connected." && s.lead == AgentCopy.connectedLead)
    #expect(s.primary == ConnectButton("Next: set up with Claude", .meetGuide))
    #expect(ConnectCopy.meetGuide == "Next: set up with Claude")
    #expect(f.handle(.meetGuide) == [.markConnectDone, .meetGuide])
    #expect(!s.links.map(\.label).contains("Show a sample"))                // bez próbki
    #expect(s.links.map(\.label).contains("How modularOS works · 1 min"))

    // Pierwsze zdarzenie hooka po podłączeniu (licznik rośnie względem stanu z chwili podłączenia).
    _ = f.handle(.hookEvents(40))
    #expect(f.scene == .startSession)
    _ = f.handle(.hookEvents(41))
    #expect(f.scene == .firstDot)
    #expect(ConnectScreen.make(f).title == "That dot is your agent.")
  }

  @Test func startSessionOtwieraTerminalAOdmowaDajePolecenie() {
    var f = connected(sessions: 0)
    let fx = f.handle(.startSession)
    guard case let .openTerminal(file, line)? = fx.first else { Issue.record("brak efektu"); return }
    #expect(line == FirstSession.sessionLine)
    #expect(file.hasPrefix("#!/bin/sh\n") && file.contains("claude \"Say hello in one short sentence.\""))
    let exec = file.split(separator: "\n").first { $0.hasPrefix("exec ") } ?? ""
    #expect(exec.contains("\"$HOME\"/modularOS-first-session") && !exec.contains("~/"))  // HOME ze spacją
    _ = f.handle(.terminal(opened: false, line: line))
    let s = ConnectScreen.make(f)
    #expect(s.command == FirstSession.sessionLine && s.message?.bold == "Terminal did not open.")
    _ = f.handle(.terminal(opened: true, line: line))
    #expect(ConnectScreen.make(f).message?.bold == "Terminal is open.")
  }

  @Test func undoCofaWpisy() {
    var f = connected(sessions: 1)
    #expect(f.handle(.undo) == [.setLinkedByGesture(false), .linkUninstallPreview])
    #expect(f.handle(link: .undoPreviewOutput(.success(linkDoc(.preview, command: .uninstall, expect: linkSha))))
      == [.linkUninstall(expect: linkSha)])
    #expect(f.handle(link: .undoOutput(.success(linkDoc(.uninstalled, command: .uninstall, dryRun: false)))) == [.uninstallPreview])
    #expect(f.handle(.undoPreviewOutput(.success(doc(.preview, command: .uninstall, expect: sha)))) == [.uninstall(expect: sha)])
    let fx = f.handle(.undoOutput(.success(doc(.uninstalled, command: .uninstall, dryRun: false))))
    #expect(fx == [.recheckHooks, .preview(codex: false)])
    #expect(f.phase == .rows && f.installed == nil)
    // Nieudane cofnięcie polecenia: hooki zostają, ekran po podłączeniu z „Try again” i Undo.
    var g = connected(sessions: 1)
    _ = g.handle(.undo)
    #expect(g.handle(link: .undoPreviewOutput(.failure(.timeout))) == [])
    #expect(g.phase == .connected && ConnectScreen.make(g).links.contains { $0.event == .undo })
    #expect(ConnectScreen.make(g).quietLink == ConnectLink("Try again", .undo))
  }

  /// Znacznik gestu: wyłącznie udany zapis po kliknięciu. Podgląd, który mówi „już jest” (polecenie zainstalowane
  /// z Terminala), znacznika nie stawia; nieudany zapis też nie.
  @Test func znacznikGestuTylkoPoUdanymZapisieZKlikniecia() {
    var f = ConnectFlow(hasNotch: true)
    let all = { (fx: [ConnectEffect]) in fx.filter { if case .setLinkedByGesture(true) = $0 { return true }; return false } }
    var fx = f.handle(.start)
    fx += f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    fx += f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile]))))
    fx += f.handle(link: .previewOutput(.success(linkDoc(.unchanged, expect: linkSha))))
    fx += f.handle(.notNow)
    #expect(all(fx).isEmpty)
    // „Set up…” przy poleceniu z Terminala (brak znacznika): ekran zapisu, nie ekran z Undo.
    var g = ConnectFlow(hasNotch: true)
    #expect(g.handle(link: .show(gesture: false)) == [.linkPreview])
    _ = g.handle(link: .previewOutput(.success(linkDoc(.unchanged, expect: linkSha))))
    #expect(g.phase == .rows && !g.linked)
    #expect(ConnectScreen.make(g).primary == ConnectButton("Set up", .connect))
    #expect(g.handle(.connect) == [.linkInstall(expect: linkSha)])
    #expect(g.handle(link: .installOutput(.failure(.timeout))) == [])
    #expect(g.handle(.connect) == [.linkInstall(expect: linkSha)])
    #expect(g.handle(link: .installOutput(.success(linkDoc(.unchanged, dryRun: false)))) == [.setLinkedByGesture(true)])
  }

  /// „Set up…” (`showAgentLink`): sam podgląd polecenia i notki, zapis po kliknięciu, Undo zdejmuje tylko je.
  @Test func trybSetUpSamoPolecenieINotka() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    #expect(f.handle(link: .show(gesture: false)) == [.linkPreview])
    _ = f.handle(link: .previewOutput(.success(linkPreview)))
    var s = ConnectScreen.make(f)
    #expect(s.title == "Let Claude use modularOS")
    #expect(s.tips.map(\.title) == ["A small command", "A short note"])
    #expect(s.small == "Claude changes a setting only after you allow its command. "
      + "Some changes, like remote access, also ask you here at the top of the screen.")
    #expect(s.note == "Adds the modularos command at ~/.local/bin/modularos. "
      + "Adds a short note for Claude at ~/.claude/skills/modularos/SKILL.md. You can undo this here.")
    #expect(s.diff == "=== command\n=== note")
    #expect(f.handle(.connect) == [.linkInstall(expect: linkSha)])
    #expect(f.handle(link: .installOutput(.success(linkDoc(.installed, dryRun: false)))) == [.setLinkedByGesture(true)])
    s = ConnectScreen.make(f)
    #expect(f.phase == .connected && s.links.contains { $0.event == .undo })
    #expect(f.handle(.undo) == [.setLinkedByGesture(false), .linkUninstallPreview])
    _ = f.handle(link: .undoPreviewOutput(.success(linkDoc(.preview, command: .uninstall, expect: linkSha))))
    // Bez hooków: po usunięciu polecenia i notki nowy podgląd agent-link, nie `hooks uninstall`.
    #expect(f.handle(link: .undoOutput(.success(linkDoc(.uninstalled, command: .uninstall, dryRun: false)))) == [.linkPreview])
    #expect(f.phase == .rows)
    // Zamknięcie: z powrotem zwykły Connect, bez decyzji o hookach.
    #expect(f.handle(.closed) == [])
    #expect(!f.linkOnly)
    // Zainstalowane gestem: od razu ekran z Undo.
    var g = ConnectFlow(hasNotch: true)
    _ = g.handle(link: .show(gesture: true))
    _ = g.handle(link: .previewOutput(.success(linkDoc(.unchanged, expect: linkSha))))
    #expect(g.phase == .connected && ConnectScreen.make(g).links.contains { $0.event == .undo })
    #expect(g.handle(.notNow) == [.close])
  }

  /// Dowiązany katalog wyżej w łańcuchu: „Show changes” mówi, gdzie plik naprawdę trafi, ścieżki skrócone do `~`.
  @Test func podgladPokazujeCelDowiazaniaZeSciezkamiOdTyldy() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(link: .show(gesture: false))
    let viaLink = HooksFile(target: "note", path: home + "/.claude/skills/modularos/SKILL.md", status: .new,
                            diff: "=== \(home)/.claude/skills/modularos/SKILL.md (\(home)/.claude/skills → \(home)/dotfiles/claude/skills)\n"
                              + "name: modularos \(home)/x", changes: HooksFileChanges(added: ["note"]))
    _ = f.handle(link: .previewOutput(.success(linkDoc(.preview, expect: linkSha, files: [viaLink]))))
    #expect(ConnectScreen.make(f).diff == "=== ~/.claude/skills/modularos/SKILL.md (~/.claude/skills → ~/dotfiles/claude/skills)\n"
      + "name: modularos \(home)/x", "treść pliku bez zmian")
  }

  /// Dokument `agent-link status --json`: stan każdego pliku z `files[].state`.
  @Test func stanAgentLinkZDokumentu() throws {
    let json = #"{"schema":1,"command":"status","dryRun":false,"result":"broken","exitCode":1,"expect":null,"files":["#
      + #"{"target":"command","path":"/x/.local/bin/modularos","status":"unchanged","state":"installed","diff":null},"#
      + #"{"target":"note","path":"/x/.claude/skills/modularos/SKILL.md","status":"change","state":"foreign","diff":null}],"#
      + #""summary":"s","backups":[],"warnings":[]}"#
    let st = try AgentLinkState.from(Data(json.utf8))
    #expect(st.result == .broken && st.command == "installed" && st.note == "foreign" && !st.installed)
    #expect(st.notePath == "/x/.claude/skills/modularos/SKILL.md")
  }

  @Test func brakClaudeICodexaJednaAkcjaIWyjscie() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.missing))
    let s = ConnectScreen.make(f)
    // Wymaganie wprost, instalacja jednym przyciskiem, zdanie o oknie Terminala; polecenie schowane pod „Show command”.
    #expect(s.lead == "modularOS works with Claude Code. You need a paid Claude plan.")
    #expect(s.primary == ConnectButton("Install Claude Code", .installClaude))
    #expect(s.command == "curl -fsSL https://claude.ai/install.sh | bash" && s.commandHidden)
    #expect(s.note == "A Terminal window opens for the install and sign-in. Follow what it says, then come back here.")
    #expect(s.links.contains { $0.event == .notNow })
    // „Copy prompt”: prompt do ChatGPT, Claude albo Codexa z tym samym poleceniem instalacji.
    #expect(s.helpPrompt == ClaudeInstallPrompt.text)
    // Bez Claude Code i Codexa nie ma czego podłączyć: bez trzech rzeczy.
    #expect(s.tips.isEmpty)
    // Claude Code doinstalowany w trakcie: nowy podgląd, zwykły ekran.
    #expect(f.handle(.claude(.found(version: "2.1.326", minOk: true))) == [.preview(codex: false)])
    #expect(ConnectScreen.make(f).primary?.event == .connect)
  }

  @Test func wierszeIZdaniePodgladu() {
    var f = ConnectFlow(hasNotch: false, codexFound: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.found(version: "2.1.326", minOk: true)))
    _ = f.handle(.sessions(3))
    _ = f.handle(.daemon(running: true))
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile, codexFile]))))
    _ = f.handle(link: .previewOutput(.success(linkPreview)))
    let s = ConnectScreen.make(f)
    #expect(s.title == "Connect your agents")
    // Cztery pozycje podglądu: dwa pliki hooków, polecenie i notka.
    #expect(f.preview?.files.map(\.target) == ["claude", "codex", "command", "note"])
    #expect(s.tips.map(\.title) == ["Claude Code settings", "A small command", "A short note"])
    #expect(s.small == "Claude changes a setting only after you allow its command. "
      + "Some changes, like remote access, also ask you here at the top of the screen.")
    #expect(s.rows.map(\.id) == ["claude", "service", "widget"])
    #expect(s.rows[0].subtitle == "Found. 3 sessions running." && s.rows[0].chip == "2.1.326")
    #expect(s.codex?.subtitle == "Found. After this, approve the hooks once in Codex with /hooks." && s.codexOn)
    #expect(s.rows[2].subtitle.hasPrefix("This screen has no notch. The widget sits at the top center"))
    #expect(s.note == "Adds 13 entries to ~/.claude/settings.json. Your 13 own hooks stay as they are. "
      + "Creates 3 entries in ~/.codex/hooks.json. Adds the modularos command at ~/.local/bin/modularos. "
      + "Adds a short note for Claude at ~/.claude/skills/modularos/SKILL.md. "
      + "A copy of the file is saved first, and you can undo this here.")
    #expect(s.links.first == ConnectLink("Show changes", nil, showsDiff: true)
      && s.diff == "+ dock-hook\n+ codex\n=== command\n=== note")
    #expect(s.primary == ConnectButton("Connect", .connect))
  }

  @Test func kopiaPoZapisie() {
    #expect(ConnectInstalled(backups: [home + "/.modular-context/dock/backups/settings.json.20250101"], codex: false)
      .sentence == "A copy of your file is in ~/.modular-context/dock/backups/.")
    #expect(ConnectInstalled(backups: [], codex: false).sentence.contains("Undo simply removes them"))
    var f = connected(sessions: 0, codex: true)
    #expect(ConnectScreen.make(f).note?.contains("type /hooks in Codex") == true)
    _ = f.handle(.done)
  }

  @Test func awariaCliMaZdanieIWyjscie() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.previewOutput(.failure(.launchFailed("no-supervisor"))))
    #expect(f.previewError == "The agents service is not available yet. Wait a moment, then try again.")
    #expect(ConnectScreen.make(f).primary?.enabled == true)                 // Connect próbuje i tak
    _ = f.handle(.connect)
    _ = f.handle(.installOutput(.failure(.timeout)))
    let s = ConnectScreen.make(f)
    #expect(s.message?.tone == .bad && s.links.contains { $0.event == .notNow })
  }

  /// Po zapisie hooków; `linked` = także zapis polecenia i notki zakończony (bez niego `linking` trwa).
  private func connected(sessions: Int, codex: Bool = false, linked: Bool = true) -> ConnectFlow {
    var f = ConnectFlow(hasNotch: true, codexFound: codex)
    _ = f.handle(.start)
    _ = f.handle(.claude(.found(version: "2.1.326", minOk: true)))
    _ = f.handle(.previewOutput(.success(doc(.preview, expect: sha, files: [claudeFile]))))
    _ = f.handle(.connect)
    _ = f.handle(.installOutput(.success(doc(.installed, dryRun: false))))
    if linked { _ = f.handle(link: .installOutput(.success(linkDoc(.installed, dryRun: false)))) }
    _ = f.handle(.sessions(sessions))
    return f
  }
}

@Suite struct ConnectMessageTests {
  @Test func komunikatNiskopoziomowyPoAngielskuPoKodzie() {
    let d = doc(.error, dryRun: false, error: DaemonCLIErrorInfo(kind: "refusal", code: "node-missing",
                                                                 message: "Nie znaleziono Node.js"))
    let m = ConnectFlow.message(d)
    #expect(m.hasPrefix("Node.js was not found"))
    #expect(!m.contains("Nie znaleziono"))
  }

  @Test func zlyPlikCodexaMowiKtoryIJakNaprawic() {
    let codex = doc(.error, dryRun: false, error: DaemonCLIErrorInfo(kind: "bad-json", code: "syntax",
                                                                     message: "uszkodzony JSON", path: home + "/.codex/hooks.json"), exit: 3)
    let m = ConnectFlow.message(codex)
    #expect(m.hasPrefix("Codex's hooks file (~/.codex/hooks.json) is not valid JSON"))
    // Jedna droga dla każdego Maca: bez Claude Code odznaczenie Codexa nie zostawia niczego do podłączenia.
    #expect(m == "Codex's hooks file (~/.codex/hooks.json) is not valid JSON, so modularOS left it alone. Fix the file, then try again.")
    let link = doc(.refused, dryRun: false, error: DaemonCLIErrorInfo(kind: "refusal", code: "symlink",
                                                                      path: home + "/.claude/settings.json"), exit: 2)
    #expect(ConnectFlow.message(link).hasPrefix("Claude Code's settings file (~/.claude/settings.json) is a link"))
    // Bez ścieżki: dawne zdanie ogólne.
    let bare = doc(.error, dryRun: false, error: DaemonCLIErrorInfo(kind: "bad-json", code: "syntax"), exit: 3)
    #expect(ConnectFlow.message(bare).hasPrefix("The settings file is not valid JSON"))
  }

  @Test func zwyklyKomunikatZDemonaBezZmian() {
    let d = doc(.error, dryRun: false, error: DaemonCLIErrorInfo(kind: "refusal", code: "duplicate-set",
                                                                 message: "Two sets of hooks."))
    #expect(ConnectFlow.message(d) == "Two sets of hooks.")
  }

  @Test func apiHealthCzytaCliOnly() throws {
    let j = healthJSON.replacingOccurrences(of: #""sessions":{"count":3,"rev":9}"#,
                                            with: #""sessions":{"count":3,"rev":9,"live":2,"hooked":1,"cliOnly":1}"#)
    #expect(try APIHealth.decode(Data(j.utf8)).sessionsCliOnly == 1)
    #expect(try APIHealth.decode(Data(healthJSON.utf8)).sessionsCliOnly == nil)
  }
}
