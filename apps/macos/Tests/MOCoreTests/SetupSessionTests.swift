// Automat kreatora „Set up this Mac” (WP-ENABLER §6, §9 E2): start → `check` → gotowy / wszystko gotowe; „Fix”
// z wynikiem 0, 10 (z `reason: terminal` → przekazanie do Terminala, bez niego → czekanie na człowieka), 11, 12,
// 20, 21, 30, 40, 13, 14 i rozjazd kontraktu jako stany; „Show me first” i kroki z hasłem najpierw pokazują plan;
// kolejka „Fix everything” zatrzymywana przez Terminal, aplikację i błąd, wznawiana po końcu w Terminalu i po
// zielonej sondzie; „Stop”; wyniki o starym `token` pomijane; wznowienie po restarcie = nowy `check`.
// Bez procesów: wyniki silnika podawane jako zdarzenia (wzorcowe strumienie z Załącznika A i wiersze z tabeli §2.2).
import Foundation
@testable import MOCore
import Testing

private let tech: Set<SetupConsentID> = [.tools, .admin, .claude, .app, .obsidian]

/// Zdarzenia `check` z wierszami (wszystko `ok` poza podanymi) i kodem.
private func checkEvents(_ except: [SetupStepID: SetupState]) -> [SetupEvent] {
  let rows = SetupStepID.allCases.map { setupRow($0, except[$0] ?? .ok) }
  let left = rows.filter { $0.state != .ok }.count
  return [.start(SetupStartEvent(cmd: "check", engine: "1.0.0", dry: false, ts: ""))] + rows.map { .step($0) }
    + [.end(end("check", left == 0 ? 0 : 3))]
}

private func end(_ cmd: String, _ exit: Int32) -> SetupEndEvent {
  SetupEndEvent(cmd: cmd, exit: exit, ok: 0, warn: 0, fail: 0, info: 0, ts: "")
}

/// Zdarzenia jednego `fix` (krok przed, polecenie, krok po, `done`, `end`).
private func fixEvents(_ id: SetupStepID, after: SetupState, exit: Int32, code: Int = 0, reason: SetupDoneReason? = nil,
                       dry: Bool = false, wait: SetupWaitFor? = nil) -> [SetupEvent] {
  var e: [SetupEvent] = [.start(SetupStartEvent(cmd: "fix", engine: "1.0.0", dry: dry, ts: "")),
                         .step(setupRow(id, .missing)),
                         .cmd(SetupCmdEvent(id: id.rawValue, n: 1, sh: "do \(id.rawValue)", sudo: false, why: "Why.", dry: dry || reason == .terminal))]
  if let w = wait { e.append(.wait(SetupWaitEvent(id: id.rawValue, waitFor: w, hint: "Hint."))) }
  if !dry && reason == nil { e.append(.step(setupRow(id, after))) }
  e.append(.done(SetupDoneEvent(id: id.rawValue, ok: exit == 0, state: after, code: code, ms: 0, ledger: false, dry: dry,
                                reason: reason)))
  e.append(.end(end("fix", exit)))
  return e
}

/// Prowadzi automat: podaje zdarzenia i wynik do bieżącego wywołania.
private struct Driver {
  var s: SetupSession
  var effects: [SetupSessionEffect] = []

  init(consents: Set<SetupConsentID> = tech, showMeFirst: Bool = false) {
    s = SetupSession(consents: consents, showMeFirst: showMeFirst)
  }

  @discardableResult
  mutating func send(_ i: SetupSessionInput) -> [SetupSessionEffect] {
    let fx = s.handle(i)
    effects += fx
    return fx
  }

  /// Ostatnie `invoke` z efektów.
  var lastInvoke: (Int, SetupInvocation)? {
    for e in effects.reversed() { if case let .invoke(t, inv) = e { return (t, inv) } }
    return nil
  }

  /// Odpowiedź silnika na bieżące wywołanie.
  @discardableResult
  mutating func reply(_ events: [SetupEvent]) -> [SetupSessionEffect] {
    guard let t = s.runningToken else { Issue.record("nic nie biegnie"); return [] }
    for e in events { send(.engineEvent(token: t, e)) }
    let endEv = events.compactMap { if case let .end(x) = $0 { return x } else { return nil } }.last!
    return send(.engineFinished(token: t, .finished(endEv)))
  }
}

@Suite struct SetupSessionTests {
  @Test func startCheckGotowyAlboWszystkoGotowe() throws {
    var d = Driver()
    #expect(d.s.phase == .idle)
    let fx = d.send(.start)
    #expect(d.s.phase == .checking)
    guard case let .invoke(_, inv)? = fx.first else { Issue.record("invoke"); return }
    #expect(inv == .check(.all, only: []))
    d.reply(checkEvents([.packages: .missing]))
    #expect(d.s.phase == .ready)
    #expect(d.s.verdict == .left(1))
    d.send(.recheck)
    d.reply(checkEvents([:]))
    #expect(d.s.phase == .done)
    #expect(d.s.verdict == .ready)
  }

  @Test func fixUdanyWracaDoListy() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.packages: .missing]))
    let fx = d.send(.fix(.packages))
    #expect(fx.count == 1)
    #expect(d.lastInvoke?.1 == .fix([.packages], dryRun: false))
    #expect(d.s.phase == .running(.packages, dryRun: false))
    d.reply(fixEvents(.packages, after: .ok, exit: 0))
    #expect(d.s.phase == .done)
    #expect(d.s.live?.commands.map(\.sh) == ["do packages"])
    #expect(d.s.live?.done?.ok == true)
  }

  @Test func kod10ZPowodemTerminalToPrzekazanieDoTerminala() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.claudeLogin: .missing]))
    d.send(.fix(.claudeLogin))
    #expect(d.lastInvoke?.1 == .fix([.claudeLogin], dryRun: false))
    // Wzorcowy strumień A3 (bez terminala na wejściu).
    let fx = d.reply(SetupTranscript(output: SetupGolden.a3FixClaudeLoginNoTTY).events)
    #expect(fx == [.openTerminal(.claudeLogin)])
    #expect(d.s.phase == .waiting(.claudeLogin, .terminal))
    #expect(d.s.live?.commands.isEmpty == true)                       // nowy podgląd na wiersze z Terminala
    // Plik zdarzeń z Terminala: krok biegnie naprawdę, potem `end` 0 → pełny check.
    for e in fixEvents(.claudeLogin, after: .ok, exit: 0).dropLast() { d.send(.terminalEvent(e)) }
    #expect(d.s.live?.commands.count == 1)
    let after = d.send(.terminalEvent(.end(end("fix", 0))))
    #expect(d.s.phase == .checking)
    guard case let .invoke(_, inv)? = after.first else { Issue.record("check"); return }
    #expect(inv == .check(.all, only: []))
    d.reply(checkEvents([:]))
    #expect(d.s.phase == .done)
  }

  @Test func kod10BezTerminalaToCzekanieNaCzlowieka() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.repo: .waiting]))
    d.send(.fix(.repo))
    d.reply(fixEvents(.repo, after: .waiting, exit: 10, wait: .invite))
    #expect(d.s.phase == .waiting(.repo, .human(.invite, hint: "Hint.")))
    // „Check again” po przyjęciu zaproszenia.
    d.send(.recheck)
    d.reply(checkEvents([:]))
    #expect(d.s.phase == .done)
  }

  @Test func kody11i12IWstepneSprawdzenie() throws {
    var d = Driver(consents: [.claude])
    d.send(.start)
    d.reply(checkEvents([.packages: .missing, .vault: .missing, .obsidian: .missing]))
    // Bez t.tools okno nie woła silnika.
    let fx = d.send(.fix(.packages))
    #expect(fx.isEmpty)
    #expect(d.s.phase == .attention(.packages, .needsConsent(["t.tools"])))
    // Zależność niespełniona (vault ← obsidian).
    d.send(.consents(tech))
    #expect(d.send(.fix(.vault)).isEmpty)
    #expect(d.s.phase == .attention(.vault, .needsDeps([.obsidian])))
    // Silnik i tak ma ostatnie słowo: 11 i 12 z procesu.
    d.send(.fix(.obsidian))
    d.reply(fixEvents(.obsidian, after: .missing, exit: 11, reason: .consent))
    #expect(d.s.phase == .attention(.obsidian, .needsConsent([])))
    d.send(.fix(.obsidian))
    d.reply(fixEvents(.obsidian, after: .missing, exit: 12, reason: .deps))
    #expect(d.s.phase == .attention(.obsidian, .needsDeps([])))
  }

  @Test func kody20i21i30i40() throws {
    let cases: [(Int32, SetupAttention)] = [(20, .commandFailed(code: 1)), (21, .verifyFailed), (30, .cancelled),
                                           (40, .timedOut)]
    for (exit, want) in cases {
      var d = Driver()
      d.send(.start)
      d.reply(checkEvents([.packages: .missing]))
      d.send(.fix(.packages))
      d.reply(fixEvents(.packages, after: .missing, exit: exit, code: exit == 20 ? 1 : 0,
                        reason: exit == 21 ? .verify : nil))
      #expect(d.s.phase == .attention(.packages, want), "kod \(exit)")
      // Ponowne „Fix” z uwagi działa.
      d.send(.fix(.packages))
      #expect(d.s.phase == .running(.packages, dryRun: false))
    }
  }

  @Test func kody13i14IBledyKontraktu() throws {
    var d = Driver()
    d.send(.start)
    d.reply([.start(SetupStartEvent(cmd: "check", engine: "1.0.0", dry: false, ts: "")), .end(end("check", 13))])
    #expect(d.s.phase == .failed(.notAdmin))
    d.send(.start)
    d.reply([.start(SetupStartEvent(cmd: "check", engine: "1.0.0", dry: false, ts: "")), .end(end("check", 14))])
    #expect(d.s.phase == .failed(.unsupportedMac))
    d.send(.start)
    d.send(.engineFinished(token: d.s.runningToken!, .contract(.exitMismatch(json: 3, process: 0))))
    #expect(d.s.phase == .failed(.contract(.exitMismatch(json: 3, process: 0))))
    d.send(.start)
    d.reply([.end(end("check", 2))])
    #expect(d.s.phase == .failed(.engine(exit: 2)))
    d.send(.start)
    d.reply(checkEvents([.packages: .missing]))
    d.send(.fix(.packages))
    d.send(.engineFinished(token: d.s.runningToken!, .process(.launchFailed(2))))
    #expect(d.s.phase == .failed(.process(.launchFailed(2))))
  }

  @Test func stopAnulujeIDajeStanAnulowany() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.packages: .missing]))
    d.send(.fix(.packages))
    let t = d.s.runningToken!
    #expect(d.send(.stop) == [.cancel(token: t)])
    d.send(.engineFinished(token: t, .process(.cancelled)))
    #expect(d.s.phase == .attention(.packages, .cancelled))
    // Limit czasu procesu → ten sam rodzaj komunikatu co kod 40.
    d.send(.fix(.packages))
    d.send(.engineFinished(token: d.s.runningToken!, .process(.timedOut)))
    #expect(d.s.phase == .attention(.packages, .timedOut))
  }

  @Test func showMeFirstNajpierwPlanPotemRun() throws {
    var d = Driver(showMeFirst: true)
    d.send(.start)
    d.reply(checkEvents([.brewPath: .missing]))
    d.send(.fix(.brewPath))
    #expect(d.lastInvoke?.1 == .fix([.brewPath], dryRun: true))
    #expect(d.s.phase == .running(.brewPath, dryRun: true))
    d.reply(SetupTranscript(output: SetupGolden.a2FixBrewPathDry).events)
    #expect(d.s.phase == .preview(.brewPath))
    #expect(d.s.live?.commands.first?.dry == true)
    #expect(d.s.live?.commands.first?.why == "Tell Terminal where Homebrew is.")
    d.send(.run(.brewPath))
    #expect(d.lastInvoke?.1 == .fix([.brewPath], dryRun: false))
    d.reply(fixEvents(.brewPath, after: .ok, exit: 0))
    #expect(d.s.phase == .done)
  }

  @Test func krokZHaslemPokazujePlanPrzedTerminalem() throws {
    var d = Driver()                                                   // „Show me first” wyłączone
    d.send(.start)
    d.reply(checkEvents([.clt: .missing, .brew: .blocked]))
    d.send(.fix(.clt))
    #expect(d.lastInvoke?.1 == .fix([.clt], dryRun: false))           // bez terminala silnik i tak nic nie uruchamia
    let fx = d.reply(fixEvents(.clt, after: .missing, exit: 10, reason: .terminal, wait: .password))
    #expect(fx.isEmpty)
    #expect(d.s.phase == .preview(.clt))
    let open = d.send(.run(.clt))
    #expect(open == [.openTerminal(.clt)])
    #expect(d.s.phase == .waiting(.clt, .terminal))
    // W Terminalu: okno Apple → kod 10 bez powodu terminal → czekanie na człowieka.
    for e in fixEvents(.clt, after: .waiting, exit: 10, wait: .click) { d.send(.terminalEvent(e)) }
    #expect(d.s.phase == .waiting(.clt, .human(.click, hint: "Hint.")))
  }

  @Test func kolejkaFixEverything() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.packages: .missing, .claude: .missing, .ghLogin: .missing, .daemon: .broken,
                         .claudePerms: .missing]))
    d.send(.fixEverything)
    #expect(d.s.queueActive)
    #expect(d.lastInvoke?.1 == .fix([.packages], dryRun: false))
    d.reply(fixEvents(.packages, after: .ok, exit: 0))
    #expect(d.lastInvoke?.1 == .fix([.claude], dryRun: false))
    d.reply(fixEvents(.claude, after: .ok, exit: 0))
    // gh-login biegnie w Terminalu: kolejka staje na „Your turn”, nic nie otwiera sama.
    #expect(d.s.phase == .waiting(.ghLogin, .yourTurn))
    #expect(d.s.queueActive)
    #expect(d.s.runningToken == nil)
    // Człowiek klika „Open Terminal”: kolejka trwa dalej.
    d.send(.fix(.ghLogin))
    let fx = d.reply(fixEvents(.ghLogin, after: .missing, exit: 10, reason: .terminal, wait: .browser))
    #expect(fx == [.openTerminal(.ghLogin)])
    #expect(d.s.queueActive)
    for e in fixEvents(.ghLogin, after: .ok, exit: 0) { d.send(.terminalEvent(e)) }
    #expect(d.s.phase == .checking)
    d.reply(checkEvents([.daemon: .broken, .claudePerms: .missing]))
    // Następny: daemon (naprawia aplikacja) — kolejka czeka na sondę.
    #expect(d.effects.last == .appFix(.daemon))
    #expect(d.s.phase == .waiting(.daemon, .app))
    d.send(.appProbe(.daemon, SetupAppProbe(state: .ok, detail: "Running.")))
    #expect(d.lastInvoke?.1 == .fix([.claudePerms], dryRun: false))
    d.reply(fixEvents(.claudePerms, after: .ok, exit: 0))
    #expect(!d.s.queueActive)
    #expect(d.s.phase == .done)
  }

  @Test func kolejkaStajePrzyBledzie() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.packages: .missing, .claude: .missing]))
    d.send(.fixEverything)
    d.reply(fixEvents(.packages, after: .missing, exit: 20, code: 1))
    #expect(!d.s.queueActive)
    #expect(d.s.phase == .attention(.packages, .commandFailed(code: 1)))
    #expect(d.s.runningToken == nil)
  }

  @Test func kolejkaPomijaKrokiBezZgodyIGmailCzekaNaCzlowieka() throws {
    var d = Driver(consents: [.claude, .gmail])
    d.send(.start)
    d.reply(checkEvents([.packages: .missing, .gmail: .missing]))
    let fx = d.send(.fixEverything)
    #expect(fx == [.human(.gmail)])                                   // packages bez t.tools pominięte
    #expect(d.s.phase == .waiting(.gmail, .human(.browser, hint: "")))
    d.send(.recheck)
    d.reply(checkEvents([.packages: .missing]))
    #expect(!d.s.queueActive)                                          // nic więcej się nie da
    #expect(d.s.phase == .ready)
  }

  @Test func staryTokenPomijany() throws {
    var d = Driver()
    d.send(.start)
    let stary = d.s.runningToken!
    d.send(.recheck)                                                   // nowe wywołanie anuluje stare
    #expect(d.effects.contains(.cancel(token: stary)))
    d.send(.engineEvent(token: stary, .step(setupRow(.mac, .broken))))
    d.send(.engineFinished(token: stary, .finished(end("check", 3))))
    #expect(d.s.phase == .checking)
    #expect(d.s.checklist.row(.mac) == nil)
    d.reply(checkEvents([:]))
    #expect(d.s.phase == .done)
    // Zdarzenie Terminala bez przekazania jest pomijane.
    #expect(d.send(.terminalEvent(.end(end("fix", 0)))).isEmpty)
  }

  @Test func wznowieniePoRestarcieZawszeZNowegoCheck() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.claudeLogin: .missing]))
    d.send(.fix(.claudeLogin))
    d.reply(SetupTranscript(output: SetupGolden.a3FixClaudeLoginNoTTY).events)
    #expect(d.s.phase == .waiting(.claudeLogin, .terminal))
    // Aplikacja zamknięta i otwarta: nowy automat, stan wyłącznie z `check`.
    var nowy = Driver()
    nowy.send(.start)
    nowy.reply(checkEvents([:]))
    #expect(nowy.s.phase == .done)
    #expect(nowy.s.checklist.canContinueToTour)
  }

  @Test func sondaAplikacjiNakladaSieNaWiersz() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.pluginOn: .unknown]))
    #expect(d.s.verdict == .left(1))
    d.send(.appProbe(.pluginOn, SetupAppProbe(state: .ok, detail: "Connected.")))
    #expect(d.s.verdict == .ready)
    d.send(.recheck)
    d.reply(checkEvents([.pluginOn: .unknown]))
    #expect(d.s.phase == .done)                                        // nakładka przeżywa check
  }

  @Test func napisyOknaPrzypiete() throws {
    #expect(SetupCopy.consentsTitle == "What modularOS may do")
    #expect(SetupCopy.consentsSubtitle == "Tick what you want. You can change it later.")
    #expect(SetupCopy.dataGroupHeader == "Folders are read here on this Mac. Gmail and Google Calendar are read through the connectors of your Claude account, so Google passes them to Anthropic. Claude Code works on your own Claude account: the text goes to Anthropic, as with everything you do in Claude Code, and nowhere else.")
    #expect(SetupCopy.consentsFooter == "Nothing from your folders, Gmail or Calendar is sent to the authors of modularOS. Usage and error reports to the authors can be turned off in Settings › About. Your vault gets no online copy unless you decide to add one yourself later.")
    #expect(SetupCopy.claudePermsSummary == "In your vault Claude edits notes freely. For anything else it asks first, including deleting files. Pushing to GitHub, sudo and downloads are blocked.")
    #expect(SetupCopy.watchTheDots == "Follow the agents in the widget by the notch. When one needs you, its dot turns amber.")
    #expect(SetupCopy.unavailableSources == ["iMessage", "Apple Notes", "Slack", "Telegram"])
    #expect([SetupCopy.everythingReady, SetupCopy.fixEverything, SetupCopy.whatImRunning, SetupCopy.continueButton,
             SetupCopy.continueToTour, SetupCopy.readyTitle, SetupCopy.obsidianTrustButton]
            == ["Everything is ready", "Fix everything", "What I'm running", "Continue →", "Continue to the tour →",
                "This Mac is ready", "Trust author and enable plugins"])
  }
}

// MARK: - poprawka weryfikatora 2: „Fix everything” szanuje „Show me first”

extension SetupSessionTests {
  /// Przy „Show me first” kolejka najpierw robi `--dry-run` każdego kroku `run: direct`, staje na podglądzie i czeka
  /// na „Run”; po sukcesie rusza dalej (znowu od planu), a „Stop” na podglądzie ją kończy (§6).
  @Test func fixEverythingZShowMeFirstNajpierwPlan() throws {
    var d = Driver(showMeFirst: true)
    d.send(.start)
    d.reply(checkEvents([.packages: .missing, .claude: .missing]))
    d.send(.fixEverything)
    #expect(d.s.queueActive)
    #expect(d.lastInvoke?.1 == .fix([.packages], dryRun: true))       // nie `brew install` bez planu
    d.reply(fixEvents(.packages, after: .missing, exit: 0, dry: true))
    #expect(d.s.phase == .preview(.packages))
    #expect(d.s.queueActive)
    #expect(d.s.runningToken == nil)
    #expect(d.s.live?.commands.first?.dry == true)
    d.send(.run(.packages))
    #expect(d.lastInvoke?.1 == .fix([.packages], dryRun: false))
    d.reply(fixEvents(.packages, after: .ok, exit: 0))
    // Następny krok kolejki też zaczyna od planu.
    #expect(d.lastInvoke?.1 == .fix([.claude], dryRun: true))
    d.reply(fixEvents(.claude, after: .missing, exit: 0, dry: true))
    #expect(d.s.phase == .preview(.claude))
    #expect(d.send(.stop).isEmpty)
    #expect(!d.s.queueActive)
    #expect(d.s.phase == .ready)
    #expect(d.lastInvoke?.1 == .fix([.claude], dryRun: true))         // nic nie uruchomione naprawdę
  }

  /// Bez „Show me first” kolejka nadal biegnie bez podglądów (kroki direct nie mają `needs: admin`).
  @Test func fixEverythingBezShowMeFirstBezPodgladu() throws {
    var d = Driver()
    d.send(.start)
    d.reply(checkEvents([.packages: .missing]))
    d.send(.fixEverything)
    #expect(d.lastInvoke?.1 == .fix([.packages], dryRun: false))
  }
}

// MARK: - runda poprawek końcowych (recenzja osoby nietechnicznej, weryfikacja odbioru)

extension SetupSessionTests {
  /// Zdania okna nie obiecują więcej, niż robi produkt: poczta i kalendarz idą przez konektory konta Claude, a nie
  /// „czytają się na tym Macu”; błąd mówi, co kliknąć; zgoda na polecenia nazywa się tak, jak działa; cofanie
  /// Homebrew i narzędzi Apple ostrzega, co jeszcze przestanie działać.
  @Test func napisyPoRecenzji() throws {
    #expect(!SetupCopy.dataGroupHeader.contains("Whatever you turn on is read on this Mac"))
    #expect(SetupCopy.dataGroupHeader.contains("connectors of your Claude account"))
    #expect(SetupCopy.commandFailed.contains(SetupCopy.copyDetails))
    #expect(SetupCopy.verifyFailed.contains(SetupCopy.copyDetails))
    #expect(!SetupCopy.commandFailed.contains("Some parts may already be in place"))
    #expect(SetupCopy.showMeFirst == "Ask before each command")
    #expect(!SetupCopy.macLead.contains("before it runs"))
    #expect(!SetupCopy.consentsSubtitle.contains("in Settings"))
    #expect(SetupCopy.undoWarning(.brew) != nil && SetupCopy.undoWarning(.clt) != nil && SetupCopy.undoWarning(.app) != nil)
    #expect(SetupCopy.undoWarning(.vault) == nil)
    #expect(SetupCopy.vaultICloud.contains("iCloud") && !SetupCopy.vaultICloud.contains("stays on this Mac"))
    #expect(SetupCopy.techDone(["A", "B"]) == "Already done in Terminal: A, B.")
    #expect(SetupCopy.draftTotals == ["draft notes", "skipped", "questions for you"])
    #expect(!SetupCopy.reviewHow.contains("zrodlo") && !SetupCopy.reviewHow.contains("_transcripts-backlog"))
    #expect(!SetupCopy.claudePermsSummary.contains("never push, delete folders"))
  }
}
