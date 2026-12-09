// Ścieżka „tylko Codex” (luki L40, L41, L43): bez Claude Code Learn, Glauka, galeria i doradcy pokazują spokojny stan
// „Needs Claude or Codex” zamiast błędu, gdy nie ma ani Claude Code, ani Codexa (z Codexem Glauka myśli przez `codex exec`); onboarding nie zakłada Claude Code; wiersz Codexa, który czeka, mówi „answer in Codex”.
// Teksty dosłownie z projektu tekstów (wiersze C, S, G, L, A, D, X, M); przy obecnym Claude Code zachowanie bez zmian.
import Foundation
import Testing
@testable import MOCore

private let codexPreview = LearnPreview(sources: [.init(id: "codex", path: "/Users/test/.codex", files: 120, bytes: 40_000_000)],
                                        oldest: "2026-09-01T00:00:00Z",
                                        projects: [.init(name: "web", path: "/w/web", count: 300, privateHint: false)])

private func readStatus() -> LearnStatus {
  var s = LearnStatus(phase: .read, consented: true)
  s.collection = .init(prompts: 12, projects: 2, from: nil, to: nil, skippedFiles: 0)
  return s
}

private func agentJSON(_ o: [String: Any]) throws -> WidgetAgent {
  try AgentsSnapshot.decodeAgent(JSONFields(o, path: "agents[0]"))
}

/// Okno Connect po podłączeniu samego Codexa, bez żadnej sesji (scena „Start a session”).
private func codexOnlyConnected() -> ConnectFlow {
  var f = ConnectFlow(hasNotch: true, codexFound: true)
  _ = f.handle(.claude(.missing))
  _ = f.handle(.connect)
  _ = f.handle(.installOutput(.success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                     files: [], summary: "", backups: []))))
  _ = f.handle(.sessions(0))
  return f
}

private func row(_ state: WidgetRowState, status: String) -> WidgetListRow {
  WidgetListRow(id: "c:1", name: "Deck", state: state, status: status, card: .waiting(status))
}

@Suite struct CodexStanyTeksty {
  /// §2.2: „Connect your agents” bez Claude Code (Codex jest pełnoprawnym wyborem).
  @Test func connectTeksty() {
    #expect(ConnectCopy.claudeMissingWithCodex == "Not installed. Your Codex sessions show without it, and Glauka thinks with Codex.")
    #expect(ConnectCopy.codexOff == "Found. Not connected. Turn on to show your Codex sessions.")
    #expect(ConnectCopy.turnCodexOn == "Turn Codex on to connect it.")
    #expect(ConnectCopy.startLeadCodex == "No session is running. Start Codex and watch the notch.")
    #expect(ConnectCopy.terminalOpenTextCodex == "Answer Codex there, then look at the top of your screen.")
    #expect(ConnectCopy.tipsCodex[2] == ConnectTip(title: "Jump to the question",
                                                  text: "When Codex asks, its line says answer in Codex. Click it."))
    #expect(ConnectCopy.restartTextCodex == "They started before modularOS, so they show after their next step. Sessions you start from now on report live.")
    #expect(ConnectCopy.nextLearn == "Next: learn how you work, 1 minute. Every step can be skipped, and Get started keeps your place.")
    #expect(HubCopy.connectNextLearn == ConnectCopy.nextLearn)
  }

  /// §2.3: okno Set Up, „Meet Glauka” i „Try this now”.
  @Test func setUpTeksty() {
    #expect(HubCopy.needsClaude == "Needs Claude or Codex")
    #expect(HubCopy.glaukaNeedsClaude == "Glauka needs Claude Code or Codex. She thinks with either one on your own plan. Your sessions show at the notch without her.")
    #expect(HubCopy.tryNeedsClaude == "Needs Claude Code or Codex.")
    #expect(HubCopy.try2Codex == "Jump to the question")
    #expect(HubCopy.try2CodexText == "When Codex asks, its line says answer in Codex. Click it.")
  }

  /// §2.4: Glauka na pulpicie i jej karta.
  @Test func glaukaTeksty() {
    #expect(NeedsClaude.label == "needs Claude or Codex")
    #expect(GlaukaFloatFlags.pill(look: true, needsClaude: true).map(\.word) == ["needs Claude or Codex", "Hide"])
    #expect(NeedsClaude.glaukaBubble == "Glauka needs Claude Code or Codex. Your sessions still show at the notch.")
    #expect(NeedsClaude.install == "Install Claude Code")
    #expect(GlaukaDraftFailure.needsClaude.sentence == "Glauka needs Claude Code or Codex. Nothing was sent.")
    #expect(BubbleModel.common(.needsClaude) == "Glauka needs Claude Code or Codex. Nothing was sent.")
    #expect(NeedsClaude.glaukaSettings == "Glauka needs Claude Code or Codex. These settings apply once one is installed.")
  }

  /// §2.5: „Learn how you work”.
  @Test func learnTeksty() {
    #expect(HubCopy.learnLeadNoClaude == "modularOS can read the prompts you already typed to your agents and keep them on this Mac. You can search them in Agent Gallery.")
    #expect(HubCopy.readsFromCodex == "~/.codex on this Mac")
    #expect(HubCopy.sendsValueNoClaude == "Nothing. This step reads on this Mac only.")
    #expect(HubCopy.nextIfNoClaude == "Notes need Claude Code. Without it this step only reads.")
    #expect(HubCopy.noClaudeNotes == "Notes need Claude Code. Your prompts are read and stay on this Mac.")
    #expect(HubCopy.notesNeedConnect == "Notes need Claude Code. Install it in Connect your agents, then come back here.")
  }

  /// §2.6–§2.7: Agent Gallery i doradcy.
  @Test func galeriaIDoradcyTeksty() {
    #expect(NeedsClaude.advisors == "Advisors need Claude Code or Codex. You can still read and edit their prompts.")
    // Notatki galerii budują się także na Codexie; notatki kroku Learn piszą się w sesji Claude Code (zdanie bez zmian).
    #expect(NeedsClaude.notes == "Notes need Claude Code or Codex. Your prompts are read and stay on this Mac.")
    #expect(HubCopy.noClaudeNotes == "Notes need Claude Code. Your prompts are read and stay on this Mac.")
    #expect(NeedsClaude.emptySent == "Nothing sent. Glauka needs Claude Code or Codex.")
    #expect(NeedsClaude.noSessions == "no sessions on this Mac")
    #expect(HubCopy.advisorsNeedClaude == "Advisors need Claude Code or Codex. They answer on your own plan. You can read their prompts in Agent Gallery.")
    #expect(NeedsClaude.advisorName("The Physicist") == "The Physicist · needs Claude or Codex")
    #expect(GalleryFailure.needsClaude.sentence == "Advisors need Claude Code or Codex.")
  }

  /// §2.8: wiersz Codexa, który czeka.
  @Test func codexCzekaTeksty() {
    #expect(WidgetLines.codexHint == "answer in Codex")
    #expect(WidgetWingLabel.stateWord(.needs, codex: true) == "waiting in Codex")
    #expect(WidgetViewState.waitingText(WidgetAgent(id: "c:1", group: "needs").withProvider("codex")) == "Waiting in Codex.")
    #expect(WidgetCommands.text(.unsupported, codex: true) == "Answer in Codex.")
  }

  /// §2.9: menu paska, „This Mac”, przewodnik.
  @Test func menuThisMacPrzewodnikTeksty() {
    #expect(HubCopy.claudeNotOnMac == "Not on this Mac. Glauka and advisors can use Codex instead.")
    #expect(ClaudePane.title == "Agents")
    #expect(ClaudePane.lead == "modularOS sees your agents through hooks in Claude Code and Codex.")
    #expect(GuideCopy.welcomeLead == "modularOS shows your coding agents as dots by the notch. Glance up to see who is working, who is done and who needs you.")
    #expect(GuideCopy.sourcesCardCodex == "codex · Terminal")
    #expect(GuideCopy.hooksRow == "Agent hooks")
    #expect(GuideCopy.cardTitleCodex == "Hover to look, click to jump")
    #expect(GuideCopy.cardLeadCodex == "Rest the pointer on the notch to open your list. A waiting Codex session says answer in Codex. Click the line to go there.")
    #expect(OnboardingCopy.hooksTitle == "Connect your agents")
  }

  /// Strażnik §1: tekst o możliwościach produktu nie obiecuje i nie mówi „jeszcze”.
  @Test func zadenTekstNieMowiYetSoonNotSupported() {
    let all: [String] = [
      ConnectCopy.claudeMissingWithCodex, ConnectCopy.codexOff, ConnectCopy.turnCodexOn, ConnectCopy.startLeadCodex,
      ConnectCopy.terminalOpenTextCodex, ConnectCopy.restartTextCodex, ConnectCopy.nextLearn,
    ] + ConnectCopy.tipsCodex.flatMap { [$0.title, $0.text] } + [
      HubCopy.glaukaNeedsClaude, HubCopy.tryNeedsClaude, HubCopy.try2Codex, HubCopy.try2CodexText,
      HubCopy.learnLeadNoClaude, HubCopy.readsFromCodex, HubCopy.sendsValueNoClaude, HubCopy.nextIfNoClaude,
      HubCopy.noClaudeNotes, HubCopy.notesNeedConnect, HubCopy.advisorsNeedClaude, HubCopy.claudeNotOnMac,
      NeedsClaude.label, NeedsClaude.glaukaBubble, NeedsClaude.glaukaNothingSent, NeedsClaude.glaukaSettings,
      NeedsClaude.advisors, NeedsClaude.advisorsShort, NeedsClaude.notes, NeedsClaude.emptySent, NeedsClaude.noSessions,
      WidgetLines.codexHint, WidgetWingLabel.stateWord(.needs, codex: true), WidgetCommands.unsupportedCodexText,
      StatusMenuHooks.outdated.title, StatusMenuHooks.connect(dot: true).title, StatusMenuHooks.failed.title,
      ClaudePane.lead, GuideCopy.welcomeLead, GuideCopy.sourcesLead, GuideCopy.sourcesLeadNoPlugin, GuideCopy.hooksRow,
      GuideCopy.cardTitleCodex, GuideCopy.cardLeadCodex, OnboardingCopy.hooksTitle, OnboardingCopy.hooksLead,
    ]
    let banned = ["yet", "soon", "for now", "coming", "not supported", "unavailable", "right now"]
    for t in all {
      let words = t.lowercased()
      for b in banned {
        let hit = words.range(of: "\\b\(b)\\b", options: .regularExpression) != nil
        #expect(!hit, "„\(b)” w: \(t)")
      }
    }
  }
}

@Suite struct CodexStanyModel {
  // MARK: wykrywanie (ten sam fakt co `claude.available` w /api/onboarding)

  @Test func plannerAvailableZCapabilities() {
    let off = Data(#"{"ok":true,"commander":{"name":"Glauka","plannerAvailable":false,"directAvailable":true}}"#.utf8)
    let on = Data(#"{"ok":true,"commander":{"name":"Glauka","plannerAvailable":true,"directAvailable":true}}"#.utf8)
    let onBezDirect = Data(#"{"ok":true,"commander":{"name":"Glauka","plannerAvailable":true}}"#.utf8)
    let old = Data(#"{"ok":true,"commander":{"name":"Glauka"}}"#.utf8)
    #expect(NeedsClaude.fromCapabilities(off) == true)
    #expect(NeedsClaude.fromCapabilities(on) == false)
    #expect(NeedsClaude.fromCapabilities(onBezDirect) == false)
    #expect(NeedsClaude.fromCapabilities(old) == nil, "stara usługa: bez stanu, zachowanie jak dotąd")
    #expect(NeedsClaude.fromCapabilities(Data("x".utf8)) == nil)
  }

  /// Kształt `defaultCommanderCapabilities()` usługi: komendant jeszcze nie wstał albo jest zatrzymany.
  /// Nie rozstrzyga o Claude Code — bez tego osoba z Claude Code widziałaby „needs Claude” w oknie startu usługi.
  @Test func komendantNieDzialaToNieBrakClaude() {
    let start = Data(#"{"ok":true,"commander":{"name":"Glauka","plannerAvailable":false,"directAvailable":false,"transcription":false,"transcriptionWav":false,"maxMessageChars":4000,"maxTargets":8,"voice":{"backend":"off","language":"pl"}}}"#.utf8)
    let bezDirect = Data(#"{"ok":true,"commander":{"name":"Glauka","plannerAvailable":false}}"#.utf8)
    #expect(NeedsClaude.fromCapabilities(start) == nil)
    #expect(NeedsClaude.fromCapabilities(bezDirect) == nil)
  }

  // MARK: Learn

  @Test func learnBezClaudeToStanNieBlad() {
    let f = LearnFlow(claude: false, status: readStatus())
    let s = LearnScreen.make(f)
    #expect(s.allText.contains(HubCopy.noClaudeNotes))
    #expect(!s.allText.contains(HubCopy.terminalBoxTitle), "bez pudełka Terminala")
    #expect(s.primary == HubButton(HubCopy.seeYourPrompts, .seePrompts))
    #expect(s.secondary == [HubButton(HubCopy.installClaude, .installClaude)])
    #expect(!s.allText.contains(HubCopy.internalError))
    // Błąd `no-claude` z budowy zaczętej wcześniej: ten sam komunikat, „Install Claude Code” i „Not now”.
    var failed = LearnStatus(phase: .failed, consented: true)
    failed.error = .noClaude
    let e = LearnScreen.make(LearnFlow(claude: false, status: failed))
    #expect(e.allText.contains(HubCopy.noClaudeNotes))
    #expect(e.primary?.action == .installClaude && e.secondary.map(\.label) == [HubCopy.notNow])
  }

  @Test func learnZgodaBezClaudeTylkoCzyta() {
    var f = LearnFlow(claude: false)
    _ = f.handle(.opened); _ = f.handle(.preview(codexPreview))
    let s = LearnScreen.make(f)
    #expect(s.lead == HubCopy.learnLeadNoClaude)
    #expect(s.allText.contains(HubCopy.readsFromCodex))
    #expect(s.allText.contains(HubCopy.sendsValueNoClaude) && s.allText.contains(HubCopy.nextIfNoClaude))
    #expect(s.primary?.action == .allowRead, "odczyt działa bez Claude")
  }

  @Test func learnZClaudeBezZmian() {
    var f = LearnFlow(claude: true)
    _ = f.handle(.opened); _ = f.handle(.preview(codexPreview))
    let s = LearnScreen.make(f)
    #expect(s.lead == HubCopy.learnLead)
    #expect(s.allText.contains(HubCopy.readsFromValue) && s.allText.contains(HubCopy.sendsValue) && s.allText.contains { $0.hasPrefix(HubCopy.nextIfValue) })
    let r = LearnScreen.make(LearnFlow(claude: true, status: readStatus()))
    #expect(r.primary?.action == .openNotesTerminal && r.allText.contains(HubCopy.terminalBoxTitle))
  }

  // MARK: Set Up: Glauka, doradcy, Try this now, This Mac

  @Test func krokiGlaukiIDoradcowBezClaude() {
    let g = GlaukaStep.make(GlaukaStepInput(needsClaude: true))
    #expect(g.allText.contains(HubCopy.glaukaNeedsClaude))
    #expect(g.primary?.action == .installClaude && g.secondary.map(\.action) == [.skip])
    let a = AdvisorsStep.make(AdvisorsStepInput(needsClaude: true))
    #expect(a.allText.contains(HubCopy.advisorsNeedClaude))
    #expect(a.primary?.action == .installClaude && a.links.map(\.action) == [.openGallery])
    let rows = HubSteps.derive(HubFacts(claude: false, codexOnly: true))
    #expect(rows.first { $0.id == .glauka }?.label == "Needs Claude or Codex")
    #expect(rows.first { $0.id == .advisors }?.label == "Needs Claude or Codex")
    #expect(HubSteps.next(after: .connect, HubFacts(claude: false, codexOnly: true)) == .learn, "Continue omija Glaukę")
    #expect(!HubStepID.core.contains(.glauka), "Glauka poza listą Get started")
  }

  @Test func krokiZClaudeBezZmian() {
    #expect(GlaukaStep.make(GlaukaStepInput()).primary?.action == .showGlauka)
    #expect(HubSteps.next(after: .connect, HubFacts()) == .learn, "lista Get started: po Connect zawsze Learn")
    let t = TryNow.make(glaukaReady: true, advisorsReady: true)
    #expect(t.allText.contains(HubCopy.try2) && t.allText.contains(HubCopy.try3Text) && t.allText.contains(HubCopy.try5Text))
  }

  @Test func tryThisNowBezClaude() {
    let t = TryNow.make(glaukaReady: false, advisorsReady: false, needsClaude: true, codexOnly: true)
    #expect(t.allText.contains(HubCopy.try2Codex) && t.allText.contains(HubCopy.try2CodexText))
    #expect(t.allText.filter { $0 == HubCopy.tryNeedsClaude }.count == 3, "punkty 3, 4 i 5")
    #expect(!t.allText.contains(HubCopy.tryNeedsGlauka) && !t.allText.contains(HubCopy.tryNeedsAdvisors))
  }

  @Test func thisMacBezClaude() {
    let f = HubFacts(hooks: .current, claude: false, codexOnly: true)
    let s = ThisMac.make(ThisMacInput(facts: f, codexConnected: true, codexLastEventAgo: "2 min ago", codexHookEntries: 4))
    let items = s.blocks.flatMap { b -> [HubItem] in if case let .items(_, i) = b { return i }; return [] }
    let claude = items.first { $0.title == HubCopy.claudeCode }
    #expect(claude?.text == HubCopy.claudeNotOnMac && claude?.button == HubButton(HubCopy.install, .installClaude))
    #expect(items.first { $0.title == HubCopy.codex }?.text == "Connected. Last event 2 min ago.")
    #expect(items.contains { $0.title == "~/.codex/hooks.json" && $0.text == "4 entries added. Undo removes only these." })
    #expect(!items.contains { $0.title == "~/.claude/settings.json" })
    // Z Claude Code: wiersz jak dotąd.
    let ok = ThisMac.make(ThisMacInput(facts: HubFacts(), lastEventAgo: "1 min ago"))
    let okItems = ok.blocks.flatMap { b -> [HubItem] in if case let .items(_, i) = b { return i }; return [] }
    #expect(okItems.first { $0.title == HubCopy.claudeCode }?.text == "Connected. Last event 1 min ago.")
  }

  @Test func thisMacBezClaudeZepsuteHookiMajaWierszNaprawy() {
    let f = HubFacts(hooks: .failed, claude: false, codexOnly: true)
    let n = HubSteps.thisMacProblems(f)
    #expect(n == 1)
    // Wybór Codexa dotarł (aplikacja) i nie dotarł: w obu przypadkach naprawa ma wiersz.
    for connected in [true, false] {
      let s = ThisMac.make(ThisMacInput(facts: f, codexConnected: connected))
      #expect(s.title == HubCopy.thingsNeedYou(n))
      let items = s.blocks.flatMap { b -> [HubItem] in if case let .items(_, i) = b { return i }; return [] }
      let fix = items.filter { $0.mark == .attention && $0.button?.action == .goTo(.connect) }
      #expect(fix.count >= 1)
      #expect(fix.first?.title == HubCopy.codex && fix.first?.text == HubCopy.hooksOutdatedRow
              && fix.first?.button?.label == HubCopy.update)
      #expect(items.first { $0.title == HubCopy.claudeCode }?.text == HubCopy.claudeNotOnMac)
    }
    // Z Claude Code zepsute hooki naprawia wiersz Claude, jak dotąd.
    let z = ThisMac.make(ThisMacInput(facts: HubFacts(hooks: .failed)))
    let zItems = z.blocks.flatMap { b -> [HubItem] in if case let .items(_, i) = b { return i }; return [] }
    #expect(zItems.first { $0.title == HubCopy.claudeCode }?.button == HubButton(HubCopy.update, .goTo(.connect), role: .primary))
    #expect(!zItems.contains { $0.title == HubCopy.codex })
  }

  // MARK: Connect your agents

  @Test func connectBezClaudeZOdznaczonymCodexem() {
    var f = ConnectFlow(hasNotch: true, codexFound: true, codexChoice: false)
    _ = f.handle(.start)
    _ = f.handle(.claude(.missing))
    let s = ConnectScreen.make(f)
    #expect(s.note == ConnectCopy.turnCodexOn)
    #expect(s.primary?.enabled == false)
    #expect(s.rows.first { $0.id == "claude" }?.subtitle == ConnectCopy.claudeMissingWithCodex)
    #expect(s.codex?.subtitle == ConnectCopy.codexOff)
  }

  @Test func connectPoPodlaczeniuTylkoCodex() {
    var f = ConnectFlow(hasNotch: true, codexFound: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.missing))
    let codexFile = HooksFile(target: "codex", path: NSHomeDirectory() + "/.codex/hooks.json", status: .new,
                              changes: HooksFileChanges(added: ["a", "b", "c"]))
    _ = f.handle(.previewOutput(.success(HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0,
                                                       expect: String(repeating: "a", count: 64), files: [codexFile],
                                                       summary: "", backups: []))))
    _ = f.handle(.connect)
    _ = f.handle(.installOutput(.success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                       files: [], summary: "", backups: []))))
    #expect(f.phase == .connected)
    _ = f.handle(.sessions(0))
    var s = ConnectScreen.make(f)
    // Pierwszy agent startuje w kroku 3 okna „Get started”, nie w osobnej sesji z ekranu Connect.
    #expect(s.lead == ConnectCopy.startLeadCodexNotch)
    #expect(s.primary == ConnectButton(ConnectCopy.firstAgentNext, .meetGuide))
    #expect(s.secondary == ConnectButton(ConnectCopy.continueSetup, .continueSetup))
    #expect(s.small == nil)
    _ = f.handle(.sessions(2))
    s = ConnectScreen.make(f)
    #expect(s.message?.text == ConnectCopy.restartTextCodex)
    #expect(s.tips == ConnectCopy.tipsCodex)
    _ = f.handle(.hookEvents(1)); _ = f.handle(.hookEvents(2))
    s = ConnectScreen.make(f)
    #expect(f.scene == .firstDot)
    #expect(s.small == ConnectCopy.nextLearn && s.tips == ConnectCopy.tipsCodex)
  }

  /// C6: „Start a session” u osoby z samym Codexem buduje polecenie Codexa (bez uruchamiania), tak jak dla Claude Code.
  @Test func startSessionDlaCodexaBudujePolecenieCodexa() {
    #expect(ConnectCopy.startSession == "Start a session")
    #expect(ConnectCopy.startSmallCodex == "Opens Terminal with Codex and one short prompt. It uses a few seconds of your "
      + "ChatGPT plan. Codex may first ask you to sign in or to trust the new folder.")
    #expect(FirstSession.codexSessionLine
      == "mkdir -p ~/modularOS-first-session && cd ~/modularOS-first-session && codex \"Say hello in one short sentence.\"")
    var f = codexOnlyConnected()
    let fx = f.handle(.startCodexSession)
    guard case let .openTerminal(file, line)? = fx.first, fx.count == 1 else { Issue.record("brak efektu"); return }
    #expect(line == FirstSession.codexSessionLine)
    #expect(file == FirstSession.commandFile(FirstSession.codexSessionLine))
    #expect(file.contains("codex \"Say hello in one short sentence.\"") && !file.contains("claude "))
    let exec = file.split(separator: "\n").first { $0.hasPrefix("exec ") } ?? ""
    #expect(exec.contains("\"$HOME\"/modularOS-first-session") && !exec.contains("~/"))
    // Nic nie startuje samo: automat zmienia stan Terminala dopiero po wyniku otwarcia.
    #expect(f.terminal == .idle)
    _ = f.handle(.terminal(opened: true, line: line))
    let s = ConnectScreen.make(f)
    #expect(s.message?.bold == ConnectCopy.terminalOpenBold && s.message?.text == ConnectCopy.terminalOpenTextCodex)
    _ = f.handle(.terminal(opened: false, line: line))
    #expect(ConnectScreen.make(f).command == FirstSession.codexSessionLine)
  }

  /// Przycisk Codexa tylko przy Codexie na Macu i zaznaczonym; przy Claude Code ekran jak dotąd.
  @Test func startSessionCodexaTylkoGdyCodexZaznaczony() {
    // Bez Codexa na Macu albo z odznaczonym Codexem akcja niczego nie otwiera.
    var none = ConnectFlow(hasNotch: true, codexFound: false)
    _ = none.handle(.claude(.missing))
    #expect(none.handle(.startCodexSession).isEmpty)
    var off = ConnectFlow(hasNotch: true, codexFound: true, codexChoice: false)
    _ = off.handle(.claude(.missing))
    #expect(off.handle(.startCodexSession).isEmpty)
    // Sam Claude Code i oba agenty: przycisk otwiera Claude Code, napis pod nim bez zmian.
    for codex in [false, true] {
      var f = ConnectFlow(hasNotch: true, codexFound: codex)
      _ = f.handle(.claude(.found(version: "2.1.0", minOk: true)))
      _ = f.handle(.connect)
      _ = f.handle(.installOutput(.success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                         files: [], summary: "", backups: []))))
      _ = f.handle(.sessions(0))
      let s = ConnectScreen.make(f)
      #expect(s.primary == ConnectButton(ConnectCopy.meetGuide, .meetGuide))
      #expect(s.secondary == ConnectButton(ConnectCopy.doneForNow, .done))
      #expect(s.small == nil && s.lead == AgentCopy.connectedLead && s.title == ConnectCopy.guideTitle)
      // Dawne „Start a session” zostaje w automacie, ale ekran go już nie pokazuje.
      guard case let .openTerminal(_, line)? = f.handle(.startSession).first else { Issue.record("brak efektu"); continue }
      #expect(line == FirstSession.sessionLine)
    }
  }

  // MARK: Glauka

  @Test func glaukaBezClaudePigulkaIMenu() {
    #expect(GlaukaFloatFlags.pill(look: true, needsClaude: true) == [.needsClaude, .hide])
    #expect(GlaukaFloatFlags.pill(look: true) == [.type, .talk], "z Claude Code bez zmian")
    let menu = GlaukaFloatFlags.menu(muted: false, look: true, lookKey: "⌥V")
    #expect(menu.filter { !$0.enabled(needsClaude: true) }.map(\.title) == ["Talk", "Look ⌥V"])
    #expect(menu.allSatisfy { $0.enabled(needsClaude: false) })
  }

  @Test func glaukaBezClaudeDymekToStanNieBlad() {
    var b = BubbleModel()
    b.needsClaude(now: 0)
    #expect(b.state?.text == NeedsClaude.glaukaBubble && b.state?.tone == .info && b.state?.needsClaude == true)
    #expect(GlaukaReplyRows.keys(state: b.state!, now: 0).left.map(\.word).contains(NeedsClaude.install))
    // Żądanie jednak wyszło: usługa mówi `no-claude` → zdanie „Needs Claude”, nie „isn't available right now”.
    let f = CommanderClient.failure(status: 503, json: ["ok": false, "error": "Glauka needs Claude Code or Codex. Nothing was sent.",
                                                        "reason": "no-claude"], route: .plan)
    #expect(f == .needsClaude)
    #expect(BubbleModel.planText(f) == NeedsClaude.glaukaNothingSent)
    #expect(CommanderClient.failure(status: 503, json: ["ok": false, "error": "x"], route: .plan) == .unavailable,
            "inna awaria 503: dawne zdanie")
    #expect(GlaukaDraftClient.failure(status: 503, code: "no-claude") == .needsClaude)
    #expect(GlaukaDraftClient.failure(status: 503, code: "model-unavailable") == .unavailable)
  }

  @Test func poleBezClaudeMowiNeedsClaude() {
    var p = GlaukaPerspectivePicker(ids: [Advisor.hostId], selectedId: Advisor.hostId, advisors: [Advisor.hostId: .host])
    #expect(p.fieldHint(base: "Ask Glauka") == "Ask Glauka")
    p.needsClaude = true
    #expect(p.fieldHint(base: "Ask Glauka") == "needs Claude or Codex")
  }

  // MARK: galeria i doradcy

  @Test func galeriaBezClaude() {
    let a = Advisor(id: "understanding", name: "The Physicist", perspective: "First principles", enabled: true)
    #expect(GalleryGrid.toggleLabel(a, needsClaude: true) == "needs Claude or Codex")
    #expect(GalleryGrid.toggleLabel(a) == "in menu", "z Claude Code bez zmian")
    var off = a; off.enabled = false
    #expect(GalleryGrid.toggleLabel(off, needsClaude: true) == "off")
    #expect(GalleryFailure.from(status: 503, code: "no-claude") == .needsClaude)
    #expect(GalleryFailure.from(status: 503, code: "model-failed") == .modelFailed)
    var desk = GlaukaDeskModel()
    #expect(desk.emptySentText == GlaukaDeskText.emptySent)
    desk.needsClaude = true
    #expect(desk.emptySentText == NeedsClaude.emptySent)
  }

  @Test func zrodlaPromptowBezHistoriiClaude() {
    let s = PromptsStatus(consented: false,
                          sources: [PromptSourceInfo(id: "claude", path: NSHomeDirectory() + "/.claude", files: 0, bytes: 0, lines: 0),
                                    PromptSourceInfo(id: "codex", path: NSHomeDirectory() + "/.codex", files: 12, bytes: 3_000_000, lines: 0)],
                          projects: 3, projectList: [], collection: nil, job: PromptJob.decode(nil))
    #expect(s.sources[0].absent && s.sources[0].title == "Claude Code")
    #expect(!s.sources[1].absent)
    let much = s.consentRows(needsClaude: true).first { $0.0 == "How much" }?.1
    #expect(much == "12 session files, \(GalleryPromptsModel.size(3_000_000)); 3 projects")
    #expect(s.sources[0].showsAbsent(needsClaude: true) && !s.sources[1].showsAbsent(needsClaude: true))
    #expect(s.consentRows(needsClaude: true).first { $0.0 == "Reads from" }?.1 == "~/.codex")
  }

  /// Przy obecnym Claude Code zakładka Your prompts jak na main: obie ścieżki, linie historii (także zero) i wiersz
  /// źródła ze ścieżką, liczbami i „Copy path”, nawet gdy na Macu nie ma ~/.codex.
  @Test func zrodlaPromptowZClaudeBezZmian() {
    let s = PromptsStatus(consented: false,
                          sources: [PromptSourceInfo(id: "claude", path: NSHomeDirectory() + "/.claude", files: 40, bytes: 9_000_000, lines: 1200),
                                    PromptSourceInfo(id: "codex", path: NSHomeDirectory() + "/.codex", files: 0, bytes: 0, lines: 0)],
                          projects: 3, projectList: [], collection: nil, job: PromptJob.decode(nil))
    for rows in [s.consentRows, s.consentRows(needsClaude: false)] {
      #expect(rows.first { $0.0 == "Reads from" }?.1 == "~/.claude and ~/.codex")
      #expect(rows.first { $0.0 == "How much" }?.1
        == "40 session files, \(GalleryPromptsModel.size(9_000_000)); 1,200 lines of Claude Code history, 3 projects")
    }
    #expect(!s.sources.contains { $0.showsAbsent(needsClaude: false) })
    // Claude Code jest, ale bez historii: zero linii zostaje w zdaniu, jak dotąd.
    let empty = PromptsStatus(consented: false,
                              sources: [PromptSourceInfo(id: "claude", path: NSHomeDirectory() + "/.claude", files: 0, bytes: 0, lines: 0),
                                        PromptSourceInfo(id: "codex", path: NSHomeDirectory() + "/.codex", files: 0, bytes: 0, lines: 0)],
                              projects: 0, projectList: [], collection: nil, job: PromptJob.decode(nil))
    #expect(empty.consentRows.first { $0.0 == "Reads from" }?.1 == "~/.claude and ~/.codex")
    #expect(empty.consentRows.first { $0.0 == "How much" }?.1
      == "0 session files, \(GalleryPromptsModel.size(0)); 0 lines of Claude Code history, 0 projects")
    #expect(!empty.sources.contains { $0.showsAbsent(needsClaude: false) })
  }

  // MARK: „This Mac”: czas ostatniego zdarzenia Codexa z odpowiedzi /api/agents

  /// Ta sama droga co w aplikacji: ciało `/api/agents?monitor=1` → `AgentsSnapshot.decode` → `CodexLastEvent.from`
  /// (menu paska trzyma wynik) → `ago` przy budowie ekranu → wiersz „Codex”.
  @Test func thisMacCzasCodexaZOdpowiedziAgentow() throws {
    let now = 1_763_000_000_000.0
    let body = try JSONSerialization.data(withJSONObject: [
      "now": now,
      "agents": [
        ["id": "a:1", "name": "Docs", "group": "working", "lastActive": now - 5_000],
        ["id": "c:old", "name": "Old", "group": "idle", "provider": "codex", "lastActive": now - 3_600_000],
        ["id": "c:new", "name": "Deck", "group": "done", "provider": "codex", "lastActive": now - 125_000],
      ],
    ])
    let snap = try AgentsSnapshot.decode(body)
    let got = Date(timeIntervalSince1970: 1_000)
    let ev = try #require(CodexLastEvent.from(snap, receivedAt: got))
    #expect(ev.ago(now: got) == "2 min ago")
    #expect(ev.ago(now: got.addingTimeInterval(60)) == "3 min ago")
    let f = HubFacts(hooks: .current, claude: false, codexOnly: true)
    let screen = ThisMac.make(ThisMacInput(facts: f, codexConnected: true, codexLastEventAgo: ev.ago(now: got)))
    let items = screen.blocks.flatMap { b -> [HubItem] in if case let .items(_, i) = b { return i }; return [] }
    #expect(items.first { $0.title == HubCopy.codex }?.text == "Connected. Last event 2 min ago.")

    // Bez sesji Codexa w odpowiedzi (albo bez zegara usługi): sam „Connected.”.
    let claudeOnly = try AgentsSnapshot.decode(JSONSerialization.data(withJSONObject: [
      "now": now, "agents": [["id": "a:1", "name": "Docs", "group": "working", "lastActive": now - 5_000]],
    ]))
    #expect(CodexLastEvent.from(claudeOnly, receivedAt: got) == nil)
    let noClock = try AgentsSnapshot.decode(JSONSerialization.data(withJSONObject: [
      "agents": [["id": "c:1", "name": "Deck", "group": "done", "provider": "codex", "lastActive": now]],
    ]))
    #expect(CodexLastEvent.from(noClock, receivedAt: got) == nil)
    let bare = ThisMac.make(ThisMacInput(facts: f, codexConnected: true, codexLastEventAgo: nil))
    let bareItems = bare.blocks.flatMap { b -> [HubItem] in if case let .items(_, i) = b { return i }; return [] }
    #expect(bareItems.first { $0.title == HubCopy.codex }?.text == "Connected.")
  }

  @Test func czasOstatniegoZdarzeniaSlowami() {
    let t = Date(timeIntervalSince1970: 0)
    #expect(CodexLastEvent(ageMs: 20_000, receivedAt: t).ago(now: t) == "just now")
    #expect(CodexLastEvent(ageMs: 61_000, receivedAt: t).ago(now: t) == "1 min ago")
    #expect(CodexLastEvent(ageMs: 7_200_000, receivedAt: t).ago(now: t) == "2 h ago")
    #expect(CodexLastEvent(ageMs: 2 * 86_400_000, receivedAt: t).ago(now: t) == "2 d ago")
    // Zegar usługi przed zdarzeniem (rozjazd) nie daje ujemnego wieku.
    #expect(CodexLastEvent(ageMs: -5_000, receivedAt: t).ago(now: t) == "just now")
  }

  // MARK: wiersz Codexa, który czeka

  @Test func wierszCodexaMowiAnswerInCodex() throws {
    let waiting = try agentJSON(["id": "c:1", "name": "Deck", "group": "needs", "provider": "codex",
                                 "pendingCodexAction": 1_700_000_000_000.0, "detail": ["kind": "confirm", "text": "allow Bash?"]])
    #expect(waiting.waitsInCodex && waiting.provider == "codex")
    #expect(WidgetLines.lineSentence(waiting, row(.waiting, status: "allow Bash?")) == "answer in Codex · allow Bash?")
    var blank = waiting; blank.detailText = "needs your input"
    #expect(WidgetLines.lineSentence(blank, row(.waiting, status: "needs your input")) == "answer in Codex")
    var q = waiting; q.detailKind = "answer"; q.detailText = "Which branch?"
    #expect(WidgetLines.lineSentence(q, row(.question, status: "Which branch?")) == "answer in Codex · Which branch?")
    var dl = waiting; dl.detailText = "check in Codex · pending download"
    #expect(WidgetLines.lineSentence(dl, row(.waiting, status: "check in Codex · pending download")) == "check in Codex · pending download")
    // Długie pytanie: wskazówka zostaje cała na początku, skraca się tylko treść.
    var long = waiting; long.detailText = String(repeating: "word ", count: 80)
    let line = WidgetLines.lineSentence(long, row(.question, status: long.detailText!))
    #expect(line.hasPrefix("answer in Codex · "))
    #expect(line.count <= WidgetLineText.fullMax + 4)
  }

  /// Zgoda Codexa z widgetu: wiersz z żywą decyzją (pole `permission` z usługi) ma kartę z Allow i Deny dla dokładnie
  /// tego polecenia i nie odsyła do Codexa; bez `permission` (hak oddany, Codex pyta w terminalu) karty nie ma.
  @Test func wierszCodexaZeZgodaMaKarteAllowDeny() throws {
    let live = try agentJSON(["id": "c:1", "name": "Deck", "group": "needs", "provider": "codex",
                              "detail": ["kind": "confirm", "text": "touch cx3-allow.txt"],
                              "permission": ["requestId": "r-1", "tool": "Bash", "command": "touch cx3-allow.txt",
                                             "description": "Create the probe file."]])
    #expect(!live.waitsInCodex)
    let card = WidgetList.row(live, pin: WidgetPin(), now: nil, send: nil, other: false)
    #expect(card.state == .permission)
    guard case let .permission(p) = card.card else { Issue.record("brak karty zgody"); return }
    #expect(p.command == "touch cx3-allow.txt" && p.requestId == "r-1")
    #expect(!WidgetLines.lineSentence(live, card).contains("answer in Codex"))
    let handedBack = try agentJSON(["id": "c:1", "name": "Deck", "group": "needs", "provider": "codex",
                                    "pendingCodexAction": 1_700_000_000_000.0, "detail": ["kind": "confirm", "text": "allow Bash?"]])
    let hint = WidgetList.row(handedBack, pin: WidgetPin(), now: nil, send: nil, other: false)
    #expect(hint.state != .permission)
    if case .permission = hint.card { Issue.record("karta zgody bez żywej decyzji") }
    #expect(WidgetLines.lineSentence(handedBack, hint).hasPrefix("answer in Codex"))
  }

  /// Karta zgody sesji z aplikacji Codex (klient `codex-app`, bez terminala): polecenie niepokazane w całości nie
  /// proponuje terminala, tylko Codex (ten sam przycisk otwiera rozmowę w aplikacji). Codex w terminalu i nieznany
  /// klient: jak dotąd.
  @Test func zgodaCodexaZAplikacjiBezTerminala() throws {
    let long = String(repeating: "mcp site data assets ", count: 30)
    for (client, title) in [("codex-app", "Open Codex"), ("terminal", "Open terminal"), (nil, "Open terminal")] as [(String?, String)] {
      var fields: [String: Any] = ["id": "c:1", "name": "Site", "group": "needs", "provider": "codex",
                                   "detail": ["kind": "confirm", "text": "allow?"],
                                   "permission": ["requestId": "r-3", "tool": "mcp__codex_apps__site__data", "command": long]]
      if let client { fields["client"] = client }
      let a = try agentJSON(fields)
      guard case let .permission(p) = WidgetList.row(a, pin: WidgetPin(), now: nil, send: nil, other: false).card else {
        Issue.record("brak karty zgody"); return
      }
      let c = WidgetOpenCard.command(p, listWidth: 354)
      #expect(!c.fullyShown && WidgetOpenCard.approveAction(c) == .terminal)
      #expect(WidgetOpenCard.approveTitle(c) == title, "\(client ?? "brak klienta")")
    }
  }

  @Test func ucietePolecenieCodexaBezAllow() throws {
    let long = try agentJSON(["id": "c:1", "name": "Deck", "group": "needs", "provider": "codex",
                              "detail": ["kind": "confirm", "text": "echo x"],
                              "permission": ["requestId": "r-2", "tool": "Bash", "command": "echo xxx", "truncated": true]])
    guard case let .permission(p) = WidgetList.row(long, pin: WidgetPin(), now: nil, send: nil, other: false).card else {
      Issue.record("brak karty zgody"); return
    }
    #expect(!p.allowable && p.answerInCodex, "Allow tylko dla polecenia pokazanego w całości")
    #expect(WidgetPermission.tooLongCodexText == "Command too long to show, answer in Codex")
    // Odmowa usługi `truncated` mówi to samo zdanie, nie „Question changed”.
    let refused = WidgetCommands.outcome(status: 409, body: Data(#"{"ok":false,"error":"truncated"}"#.utf8),
                                         path: WidgetCommands.permissionPath)
    #expect(WidgetCommands.text(refused, codex: true) == WidgetPermission.tooLongCodexText)
    // Całe polecenie Codexa i ucięte polecenie Claude Code: Allow jak dotąd.
    for (provider, truncated) in [("codex", false), ("claude", true)] {
      let a = try agentJSON(["id": "c:1", "name": "Deck", "group": "needs", "provider": provider,
                             "permission": ["requestId": "r-3", "tool": "Bash", "command": "ls", "truncated": truncated]])
      guard case let .permission(q) = WidgetList.row(a, pin: WidgetPin(), now: nil, send: nil, other: false).card else {
        Issue.record("brak karty zgody \(provider)"); continue
      }
      #expect(q.allowable, "\(provider) truncated=\(truncated)")
    }
  }

  @Test func wierszClaudeBezZmian() throws {
    let claude = try agentJSON(["id": "a:1", "name": "Docs", "group": "needs", "detail": ["kind": "confirm", "text": "allow Bash?"]])
    #expect(!claude.waitsInCodex)
    #expect(!WidgetLines.lineSentence(claude, row(.waiting, status: "allow Bash?")).contains("Codex"))
    #expect(WidgetWingLabel.stateWord(.needs) == "waiting for you")
    #expect(WidgetViewState.waitingText(claude) == "Waiting for your answer.")
    #expect(WidgetCommands.text(.unsupported) == "Answer in the terminal.")
  }

  // MARK: menu paska

  @Test func menuPaskaBezClaudeWyszarzaDoradcow() {
    var i = StatusMenuInput()
    i.glauka = true
    i.advisors = ["The Physicist"]
    i.advisorsNeedClaude = true
    #expect(StatusMenuLayout.entries(i).contains(.perspective(active: "Glauka", names: ["Glauka", "The Physicist"], advisorsNeedClaude: true)))
    i.advisorsNeedClaude = false
    #expect(StatusMenuLayout.entries(i).contains(.perspective(active: "Glauka", names: ["Glauka", "The Physicist"])))
  }

  @Test func przewodnikBezClaude() {
    let info = OnboardingScreenInfo(hooksConnected: true, agentsRead: false)
    var i2 = info; i2.claudeMissing = true
    #expect(i2.guideSetup.codexOnly && !info.guideSetup.codexOnly)
    #expect(GuideCopy.sourcesCard(codexOnly: true) == "codex · Terminal")
    #expect(GuideCopy.sourcesCard(codexOnly: false) == "claude · Terminal")
    #expect(HealthSummary.rows(HealthInput(claude: .missing)).first { $0.id == "health.claude" }?.level == .info)
  }
}

private extension WidgetAgent {
  func withProvider(_ p: String) -> WidgetAgent { var a = self; a.provider = p; return a }
}
