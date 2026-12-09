// Okno „Set Up This Mac” (WP-ENABLER etap 2, odbiór A-3): bramka pierwszego uruchomienia, werdykt wg K-9, kolejka bez
// `repo`, `app`, `gh-login`, „Show me first” w oknie, przekazanie do Terminala dla `fix` i `undo` (K-7), Stop przy
// kroku w Terminalu → nowy `check`, hooki przed przewodnikiem (D-5), wiersz Health Check (D-3), wywołania K-2
// (`builder`, `scan`, `repo.branch`), zdarzenie `chat`, stderr silnika przy kodzie 2, przebieg budowniczego (kolejność
// etapów, ciała spawn, dzwonek, Stop, wznowienie) i klient HTTP budowniczego na atrapie. Bez procesów i sieci.
import Foundation
@testable import MOCore
import Testing

private let tech: Set<SetupConsentID> = [.tools, .admin, .claude, .app, .obsidian]

private final class Mem: FlagStorage {
  var v: [String: Any] = [:]
  func object(forKey k: String) -> Any? { v[k] }
  func set(_ value: Any?, forKey k: String) { v[k] = value }
  func removeObject(forKey k: String) { v[k] = nil }
}

private func endEv(_ cmd: String, _ exit: Int32) -> SetupEndEvent {
  SetupEndEvent(cmd: cmd, exit: exit, ok: 0, warn: 0, fail: 0, info: 0, ts: "")
}

private func checkEvents(_ except: [SetupStepID: SetupState]) -> [SetupEvent] {
  let rows = SetupStepID.allCases.map { setupRow($0, except[$0] ?? .ok) }
  return [.start(SetupStartEvent(cmd: "check", engine: "1.0.0", dry: false, ts: ""))] + rows.map { .step($0) }
    + [.end(endEv("check", rows.contains { $0.state != .ok } ? 3 : 0))]
}

private func fixEvents(_ id: SetupStepID, after: SetupState, exit: Int32, reason: SetupDoneReason? = nil,
                       dry: Bool = false) -> [SetupEvent] {
  var e: [SetupEvent] = [.start(SetupStartEvent(cmd: "fix", engine: "1.0.0", dry: dry, ts: "")),
                         .step(setupRow(id, .missing)),
                         .cmd(SetupCmdEvent(id: id.rawValue, n: 1, sh: "do \(id.rawValue)", sudo: false, why: "Why.",
                                            dry: dry || reason == .terminal))]
  if !dry && reason == nil { e.append(.step(setupRow(id, after))) }
  e.append(.done(SetupDoneEvent(id: id.rawValue, ok: exit == 0, state: after, code: 0, ms: 0, ledger: false, dry: dry,
                                reason: reason)))
  e.append(.end(endEv("fix", exit)))
  return e
}

private struct Win {
  var s: SetupSession
  var fx: [SetupSessionEffect] = []

  init(showMeFirst: Bool = false) { s = SetupSession(consents: tech, showMeFirst: showMeFirst, scope: .appWindow) }

  @discardableResult mutating func send(_ i: SetupSessionInput) -> [SetupSessionEffect] {
    let f = s.handle(i)
    fx += f
    return f
  }

  var lastInvoke: SetupInvocation? {
    for e in fx.reversed() { if case let .invoke(_, inv) = e { return inv } }
    return nil
  }

  @discardableResult mutating func reply(_ events: [SetupEvent]) -> [SetupSessionEffect] {
    guard let t = s.runningToken else { Issue.record("nic nie biegnie"); return [] }
    for e in events { send(.engineEvent(token: t, e)) }
    let x = events.compactMap { if case let .end(v) = $0 { return v } else { return nil } }.last!
    return send(.engineFinished(token: t, .finished(x)))
  }
}

@Suite struct SetupWindowRulesTests {
  // MARK: bramka pierwszego uruchomienia (zlecenie pkt 6a)

  @Test func bramkaPierwszegoUruchomienia() {
    let m = Mem()
    #expect(SetupGate.opensBeforeOnboarding(storage: m))                      // nowa osoba: Setup przed przewodnikiem
    SetupGate.markAct1Done(storage: m)
    #expect(!SetupGate.opensBeforeOnboarding(storage: m))                     // akt 1 zamknięty: od razu onboarding
    for v in [1, 2, 3] {
      let po = Mem()
      po.set(v, forKey: OnboardingFlow.Key.completedVersion)
      #expect(!SetupGate.opensBeforeOnboarding(storage: po), "osoba po onboardingu v\(v): nic nie wyskakuje")
    }
    #expect(SetupGate.startsTour(firstRun: true, canContinue: true))
    #expect(!SetupGate.startsTour(firstRun: true, canContinue: false))       // bez claude + claude-login: okno wróci
    #expect(!SetupGate.startsTour(firstRun: false, canContinue: true))       // z menu: tylko „Done”
    #expect(OnboardingFlow.currentVersion == 2)
  }

  // MARK: K-9

  @Test func werdyktWgK9() {
    var c = SetupChecklist()
    c.apply(checkEvents([.brewPath: .missing, .ghLogin: .missing, .repo: .outdated, .app: .outdated]))
    // Wiersze bootstrap poza claude/claude-login nie liczą się do werdyktu okna.
    #expect(c.verdict(consents: tech, include: SetupSessionScope.appWindow.inVerdict) == .ready)
    #expect(c.verdict(consents: tech) == .left(4))
    c.apply(.step(setupRow(.claudeLogin, .missing)))
    c.apply(.step(setupRow(.vault, .missing)))
    #expect(c.verdict(consents: tech, include: SetupSessionScope.appWindow.inVerdict) == .left(2))
    let (main, group) = SetupAppScope.split(c.rows)
    #expect(main.map(\.id) == [.claude, .claudeLogin, .daemon, .hooks, .obsidian, .vault, .plugin, .pluginOn, .claudePerms,
                               .fda, .gmail, .calendar])
    #expect(group.map(\.id) == [.mac, .clt, .brew, .brewPath, .packages, .ghLogin, .repo, .app])
    #expect(SetupAppScope.groupNeedsAttention(group))
    #expect(!SetupAppScope.groupNeedsAttention([setupRow(.mac, .ok), setupRow(.repo, .ok)]))
  }

  @Test func kolejkaBezRepoAppGhLogin() {
    var w = Win()
    w.send(.start)
    w.reply(checkEvents([.repo: .outdated, .app: .outdated, .ghLogin: .missing, .brewPath: .missing,
                         .obsidian: .missing]))
    #expect(w.s.verdict == .left(1))
    w.send(.fixEverything)
    #expect(w.lastInvoke == .fix([.obsidian], dryRun: false))
    w.reply(fixEvents(.obsidian, after: .ok, exit: 0))
    // Po Obsidianie kolejka kończy: repo, app, gh-login i brew-path (grupa „Done in Terminal”) nie są brane.
    #expect(!w.s.queueActive)
    #expect(w.s.phase == .done)
    #expect(!w.fx.contains { if case let .invoke(_, .fix(ids, _)) = $0 { return ids.contains(where: [.repo, .app, .ghLogin].contains) } else { return false } })
    // Ręcznie: repo i app bez przycisku (D-6), gh-login z przyciskiem (Terminal).
    #expect(w.send(.fix(.repo)).isEmpty && w.send(.fix(.app)).isEmpty)
    #expect(w.s.runningToken == nil)
    let gh = w.send(.fix(.ghLogin))
    #expect(gh == [.invoke(token: w.s.runningToken ?? -1, .fix([.ghLogin], dryRun: false))])
    // W zakresie silnika (Terminal, etap 1) kolejka dalej bierze wszystko.
    var e = SetupSession(consents: tech, scope: .engine)
    _ = e.handle(.start)
    _ = e.handle(.engineFinished(token: e.runningToken!, .finished(endEv("check", 3))))
    #expect(SetupSessionScope.engine.queues(.repo) && !SetupSessionScope.appWindow.queues(.repo))
    #expect(!SetupSessionScope.appWindow.queues(.ghLogin) && !SetupSessionScope.appWindow.queues(.brewPath))
    #expect(SetupSessionScope.appWindow.queues(.claudeLogin) && SetupSessionScope.appWindow.queues(.vault))
  }

  @Test func showMeFirstWOknie() {
    var w = Win(showMeFirst: true)
    w.send(.start)
    w.reply(checkEvents([.obsidian: .missing]))
    w.send(.fix(.obsidian))
    #expect(w.lastInvoke == .fix([.obsidian], dryRun: true))                 // najpierw plan
    w.reply(fixEvents(.obsidian, after: .missing, exit: 0, dry: true))
    #expect(w.s.phase == .preview(.obsidian))
    #expect(w.s.live?.commands.first?.sh == "do obsidian")
    w.send(.run(.obsidian))
    #expect(w.lastInvoke == .fix([.obsidian], dryRun: false))                // dopiero „Run”
  }

  @Test func przekazanieDoTerminalaIStopToNowyCheck() throws {
    var w = Win()
    w.send(.start)
    w.reply(checkEvents([.claudeLogin: .missing]))
    w.send(.fixEverything)
    #expect(w.s.phase == .waiting(.claudeLogin, .yourTurn))                 // kolejka staje na „Your turn”
    w.send(.fix(.claudeLogin))                                                 // „Open Terminal”
    w.reply(fixEvents(.claudeLogin, after: .missing, exit: 10, reason: .terminal))
    #expect(w.fx.last == .openTerminal(.claudeLogin))
    #expect(w.s.terminalStep == .claudeLogin)
    #expect(w.s.live?.planned.map(\.sh) == ["do claude-login"])          // plan widoczny w szufladzie
    let stop = w.send(.stop)
    #expect(w.s.phase == .checking)                                            // nie zostaje na starym stanie
    #expect(stop.count == 1 && w.lastInvoke == .check(.all, only: []))
    // Plik .command: fix i (K-7) undo, z piaskownicą w tej samej linii.
    let env = ["MO_SETUP_ROOT": "/private/tmp/mo-enabler-app/root", "MO_SETUP_SANDBOX_ONLY": "1"]
    let fix = try TerminalHandoff.plan(step: .claudeLogin, engine: "/A/enabler/bin/modularos-setup",
                                       eventsPath: "/tmp/e.ndjson", environment: env)
    #expect(fix.commandLine == "MO_SETUP_ROOT='/private/tmp/mo-enabler-app/root' MO_SETUP_SANDBOX_ONLY='1' "
            + "'/A/enabler/bin/modularos-setup' fix claude-login --events '/tmp/e.ndjson'")
    let undo = try TerminalHandoff.plan(step: .brew, engine: "/A/enabler/bin/modularos-setup",
                                        eventsPath: "/tmp/u.ndjson", environment: [:], command: .undo)
    #expect(undo.commandLine == "'/A/enabler/bin/modularos-setup' undo brew --events '/tmp/u.ndjson'")
    #expect(throws: TerminalHandoffError.notTerminalStep) {
      try TerminalHandoff.plan(step: .packages, engine: "/x", eventsPath: "/y", environment: [:], command: .undo)
    }
  }

  @Test func cofniecieZPotwierdzeniemIK7() {
    let brew = SetupLedgerRow(ts: "2026-11-15T12:04:00Z", step: .brew, rawID: "brew", what: "Homebrew", undo: "uninstall")
    var u = SetupUndoRun()
    let plan = u.begin(brew)
    #expect(plan == [.invoke(token: 1, .undo(.brew, dryRun: true))])          // najpierw plan, bez zmian
    _ = u.finished(token: 1, exit: 0, events: [.cmd(SetupCmdEvent(id: "brew", n: 1, sh: "sudo /bin/bash uninstall.sh",
                                                                   sudo: true, why: "", dry: true))])
    #expect(u.phase == .confirm(.brew, commands: ["sudo /bin/bash uninstall.sh"]))
    #expect(u.confirm() == [.invoke(token: 2, .undo(.brew, dryRun: false))])
    let done = SetupDoneEvent(id: "brew", ok: false, state: .ok, code: 0, ms: 0, ledger: false, dry: false, reason: .terminal)
    #expect(u.finished(token: 2, exit: 10, events: [.done(done)]) == [.openTerminal(.brew)])
    #expect(u.terminalEnded(exit: 0) == [.refresh])
    #expect(u.phase == .done(.brew))
    // Krok bez hasła: zwykłe cofnięcie w procesie aplikacji.
    var v = SetupUndoRun()
    let obs = SetupLedgerRow(ts: "", step: .obsidian, rawID: "obsidian", what: "Obsidian", undo: "brew uninstall --cask obsidian")
    _ = v.begin(obs)
    _ = v.finished(token: 1, exit: 0, events: [])
    _ = v.confirm()
    #expect(v.finished(token: 2, exit: 0, events: []) == [.refresh])
    // Wiersz bez znanego kroku: bez Undo.
    var x = SetupUndoRun()
    #expect(x.begin(SetupLedgerRow(ts: "", step: nil, rawID: "nowy", what: "?", undo: "x")).isEmpty)
  }

  // MARK: D-5, D-3, D-7

  @Test func hookiPrzedIPoPrzewodniku() {
    #expect(SetupHooksRule.overlay(onboardingDone: false, hooks: .missing) == SetupAppProbe(state: .off, detail: "Connect your agents in Get started sets these up."))
    #expect(SetupHooksRule.overlay(onboardingDone: true, hooks: .current)?.state == .ok)
    #expect(SetupHooksRule.overlay(onboardingDone: true, hooks: .missing)?.state == .missing)
    #expect(SetupHooksRule.overlay(onboardingDone: true, hooks: nil) == nil)
    // Wiersz „off” nie psuje werdyktu przed przewodnikiem.
    var c = SetupChecklist()
    c.apply(checkEvents([.hooks: .missing]))
    c.overlay(.hooks, SetupHooksRule.overlay(onboardingDone: false, hooks: .missing))
    #expect(c.verdict(consents: tech, include: SetupSessionScope.appWindow.inVerdict) == .ready)
    #expect(c.fixability(.hooks, consents: tech) == .failure(.nothingToDo))   // bez przycisku
  }

  @Test func wierszHealthCheck() {
    #expect(SetupHealthLine.make(verdict: .ready) == SetupHealthLine(level: .ok, detail: "Everything is ready."))
    #expect(SetupHealthLine.make(verdict: .left(3)) == SetupHealthLine(level: .warn, detail: "3 things left in Setup."))
    #expect(SetupHealthLine.make(verdict: nil, noEngine: true).level == .info)
    let rows = HealthSummary.rows(HealthInput(thisMac: SetupHealthLine.make(verdict: .left(1))))
    let r = rows.last
    #expect(r?.id == "health.setup" && r?.label == "This Mac" && r?.fix == .openSetup)
    #expect(HealthSummary.fixTitle(.openSetup, row: "health.setup") == SetupCopy.Classic.openRepair)
    #expect(!HealthSummary.rows(HealthInput()).contains { $0.id == "health.setup" })   // bez danych: bez wiersza
    let noEngine = HealthSummary.rows(HealthInput(thisMac: .make(verdict: nil, noEngine: true))).last
    #expect(noEngine?.fix == nil)
    #expect(SetupHealthLine.reportLine([setupRow(.claude, .ok), setupRow(.vault, .missing)]) == "claude=ok vault=missing")
  }

  @Test func domyslnyVault() {
    #expect(SetupVaultDefault.path(home: "/Users/alex") == "/Users/alex/Vaults/My vault")
    #expect(SetupVaultDefault.warning(.iCloud).contains("iCloud"))
  }

  // MARK: K-2

  @Test func wywolaniaBuilderScanIRepoBranch() throws {
    #expect(try SetupInvocation.builderPrepare(dryRun: false).arguments() == ["builder", "prepare", "--json"])
    #expect(try SetupInvocation.builderPrepare(dryRun: true).arguments() == ["builder", "prepare", "--json", "--dry-run"])
    #expect(try SetupInvocation.builderStop.arguments() == ["builder", "stop"])
    #expect(try SetupInvocation.scanWhatsAppList.arguments() == ["scan", "whatsapp", "--list", "--json"])
    #expect(try SetupInvocation.scanWhatsApp(chats: ["Family", "-rm"], days: 30, dryRun: true).arguments()
            == ["scan", "whatsapp", "--chat", "Family", "--chat", "-rm", "--days", "30", "--json", "--dry-run"])
    for bad in [SetupInvocation.scanWhatsApp(chats: [], days: 30, dryRun: false),
                .scanWhatsApp(chats: ["a\nb"], days: 30, dryRun: false),
                .scanWhatsApp(chats: ["a", "a"], days: 30, dryRun: false),
                .scanWhatsApp(chats: ["a"], days: 0, dryRun: false),
                .configSet(.repoBranch, value: "feat/x..y"), .configSet(.repoBranch, value: "-x")] {
      #expect(throws: SetupInvocationError.badValue) { try bad.arguments() }
    }
    #expect(try SetupInvocation.configSet(.repoBranch, value: "feat/enabler-repo").arguments()
            == ["config", "set", "repo.branch", "feat/enabler-repo"])
    #expect(SetupInvocation.builderPrepare(dryRun: false).isJSON && !SetupInvocation.builderStop.isJSON)
    #expect(!SetupInvocation.builderPrepare(dryRun: false).changesSystem)
  }

  @Test func zdarzenieChat() {
    let t = SetupTranscript(output: #"""
{"v":1,"ev":"start","cmd":"scan","engine":"1.0.0","dry":false,"ts":"2026-11-15T12:00:00Z"}
{"v":1,"ev":"chat","name":"Family","last":"2026-11-14","count":412}
{"v":1,"ev":"chat","name":"Gym","count":3}
{"v":1,"ev":"chat","name":"bad\u0007name","count":1}
{"v":1,"ev":"end","cmd":"scan","exit":0,"counts":{"ok":0,"warn":0,"fail":0,"info":0},"ts":"2026-11-15T12:00:00Z"}

"""#)
    #expect(t.chats == [SetupChatEvent(name: "Family", last: "2026-11-14", count: 412),
                        SetupChatEvent(name: "Gym", last: "", count: 3)])
    #expect(t.errors.count == 1)                                             // znak sterujący w nazwie odrzucony
    #expect(SetupEventDecoder.decode(#"{"v":1,"ev":"chat","count":3}"#) == .failure(.badField(ev: "chat", field: "name")))
    #expect(!t.isEmpty && SetupTranscript().isEmpty)
  }

  /// stderr silnika trafia do transkryptu (okno pokazuje go przy kodzie 2), stdout dalej jest jedynym kontraktem.
  @Test func stderrSilnikaPrzyKodzie2() async throws {
    struct Fake: SetupProcessRunning {
      final class H: StreamingProcessHandle, @unchecked Sendable { func cancel() {}; var pid: Int32 { 0 } }
      func start(_ spec: StreamingProcessSpec, queue: DispatchQueue, onChunk: @escaping @Sendable (StreamingChunk) -> Void,
                 completion: @escaping @Sendable (StreamingProcessResult) -> Void) -> StreamingProcessHandle {
        queue.async {
          onChunk(.stderr(Data("modularos-setup: MO_SETUP_SANDBOX_ONLY=1 needs MO_SETUP_ROOT\n".utf8)))
          completion(StreamingProcessResult(termination: .exited(2), elapsedMs: 1, killed: false))
        }
        return H()
      }
    }
    let c = SetupEngineClient(executable: "/x", environment: [:], cwd: "/", runner: Fake())
    let (outcome, tr): (SetupEngineOutcome, SetupTranscript) = await withCheckedContinuation { k in
      c.start(.check(.all, only: []), onEvent: { _ in }, completion: { o, t in k.resume(returning: (o, t)) })
    }
    #expect(outcome == .contract(.missingStart))
    #expect(tr.isEmpty)
    #expect(tr.stderrTail.contains("MO_SETUP_SANDBOX_ONLY"))
  }
}

// MARK: - budowniczy

private let planJSON = #"""
{"stages":[
 {"id":"01-interview","agent":"Vault · Interview","consents":[],"prompt":"Read _claude/budowniczy/01-interview.md and follow it exactly.","done":"_claude/budowniczy/stan/01-interview.done"},
 {"id":"02-files","agent":"Vault · Files","consents":["d.files"],"prompt":"Read _claude/budowniczy/02-files.md and follow it exactly.","done":"_claude/budowniczy/stan/02-files.done"},
 {"id":"03-mail","agent":"Vault · Mail & calendar","consents":["d.gmail","d.calendar"],"prompt":"Read _claude/budowniczy/03-mail.md and follow it exactly.","done":"_claude/budowniczy/stan/03-mail.done"},
 {"id":"04-whatsapp","agent":"Vault · WhatsApp","consents":["d.whatsapp"],"prompt":"Read _claude/budowniczy/04-whatsapp.md and follow it exactly.","done":"_claude/budowniczy/stan/04-whatsapp.done"},
 {"id":"05-weave","agent":"Vault · Weave","consents":[],"prompt":"Read _claude/budowniczy/05-weave.md and follow it exactly.","done":"_claude/budowniczy/stan/05-weave.done"}
]}
"""#

private func json(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }

@Suite struct VaultBuilderRunTests {
  @Test func kolejnoscEtapowICialaSpawn() throws {
    let plan = try VaultBuilderPlan.decode(Data(planJSON.utf8))
    var r = VaultBuilderRun(vault: "/Users/alex/Vaults/My vault", plan: plan, consents: [.files, .gmail, .whatsapp],
                            fullDiskAccessOK: false)
    #expect(r.handle(.start) == [.invokePrepare(token: 1)])
    let add = r.handle(.prepareFinished(token: 1, exit: 0))
    guard case let .projectsAdd(_, body)? = add.first else { Issue.record("projects/add"); return }
    #expect(json(body) as NSDictionary == ["cwd": "/Users/alex/Vaults/My vault"])
    var spawned: [String] = []
    var bodies: [[String: Any]] = []
    func take(_ fx: [VaultBuilderEffect]) {
      for e in fx { if case let .spawn(_, stage, b) = e { spawned.append(stage); bodies.append(json(b)) } }
    }
    take(r.handle(.projectAdded(token: 1, .success("p_1a2b3c4d"))))
    #expect(r.phase == .spawning("01-interview"))
    #expect(r.handle(.spawned(token: 1, .success(VaultBuilderSpawned(rowID: "p:0:7")))) == [.watch(rowID: "p:0:7")])
    #expect(r.phase == .running("01-interview"))
    #expect(r.handle(.markers([])).isEmpty)                                   // bez znacznika: dalej ten sam agent
    take(r.handle(.markers(["01-interview"])))
    _ = r.handle(.spawned(token: 1, .success(VaultBuilderSpawned(rowID: nil))))  // Terminal.app: bez dzwonka
    take(r.handle(.markers(["01-interview", "02-files"])))
    _ = r.handle(.spawned(token: 1, .success(VaultBuilderSpawned(rowID: "p:0:9"))))
    take(r.handle(.markers(["01-interview", "02-files", "03-mail"])))
    _ = r.handle(.spawned(token: 1, .success(VaultBuilderSpawned(rowID: "p:0:10"))))
    take(r.handle(.markers(["01-interview", "02-files", "03-mail", "05-weave"])))
    // WhatsApp bez pełnego dostępu do dysku pominięty; Weave na końcu, bo biegł etap ze źródłem.
    #expect(spawned == ["01-interview", "02-files", "03-mail", "05-weave"])
    #expect(r.phase == .finished)
    for (b, st) in zip(bodies, spawned) {
      #expect(b["confirm"] as? Bool == true && b["provider"] as? String == "claude" && b["target"] as? String == "auto")
      #expect(b["project"] as? String == "p_1a2b3c4d")
      #expect(b["prompt"] as? String == "Read _claude/budowniczy/\(st).md and follow it exactly.")
      #expect((b["name"] as? String)?.hasPrefix("Vault · ") == true)
    }
    #expect(bodies.first?.keys.sorted() == ["confirm", "name", "project", "prompt", "provider", "target"])
  }

  @Test func stopIWznowienie() throws {
    let plan = try VaultBuilderPlan.decode(Data(planJSON.utf8))
    var r = VaultBuilderRun(vault: "/Users/alex/Vaults/v", plan: plan, consents: [], fullDiskAccessOK: false)
    _ = r.handle(.start)
    _ = r.handle(.prepareFinished(token: 1, exit: 0))
    _ = r.handle(.projectAdded(token: 1, .success("g_9e8d7c6b")))
    _ = r.handle(.spawned(token: 1, .success(VaultBuilderSpawned(rowID: "p:1:2"))))
    #expect(r.handle(.stop) == [.invokeStop, .interrupt(rowID: "p:1:2")])
    #expect(r.phase == .stopped)
    #expect(r.handle(.spawned(token: 1, .success(VaultBuilderSpawned(rowID: "p:9:9")))).isEmpty)  // spóźniony wynik
    // Wznowienie: Interview ma znacznik, nic ze źródłem nie biegło → Weave pominięty → koniec bez nowego agenta.
    _ = r.handle(.markers(["01-interview"]))
    #expect(r.handle(.start) == [.invokePrepare(token: 3)])
    #expect(r.handle(.prepareFinished(token: 3, exit: 0)).isEmpty)           // projekt już dodany
    #expect(r.phase == .finished)
  }

  @Test func bledyPrzygotowaniaIDemona() throws {
    let plan = try VaultBuilderPlan.decode(Data(planJSON.utf8))
    var r = VaultBuilderRun(vault: "/Users/alex/Vaults/v", plan: plan, consents: [], fullDiskAccessOK: false)
    _ = r.handle(.start)
    _ = r.handle(.prepareFinished(token: 1, exit: 12))
    #expect(r.phase == .failed(.prepare(exit: 12)))
    _ = r.handle(.start)
    _ = r.handle(.prepareFinished(token: 2, exit: 0))
    _ = r.handle(.projectAdded(token: 2, .failure(VaultBuilderHTTPFailure("unreachable"))))
    #expect(r.phase == .failed(.project("unreachable")))
    _ = r.handle(.start)
    _ = r.handle(.prepareFinished(token: 3, exit: 0))
    _ = r.handle(.projectAdded(token: 3, .success("p_00000000")))
    _ = r.handle(.spawned(token: 3, .failure(VaultBuilderHTTPFailure("rate-limit"))))
    #expect(r.phase == .failed(.spawn("rate-limit")))
    #expect(VaultBuilderClient.sentence("rate-limit").contains("Wait a minute"))
    #expect(VaultBuilderRun.line(VaultBuilderMarker(created: 4, skipped: 0, pending: 1)) == "4 notes, 1 question for you")
    #expect(VaultBuilderRun.totals([VaultBuilderMarker(created: 1, skipped: 2, pending: 3),
                                    VaultBuilderMarker(created: 10, skipped: 0, pending: 1)])
            == VaultBuilderMarker(created: 11, skipped: 2, pending: 4))
  }

  /// Klient HTTP: ścieżki, nagłówki przez `DaemonPoster`, dekodowanie odpowiedzi i kodów błędów (atrapa, bez sieci).
  @Test func klientNaAtrapie() async throws {
    final class Poster: DaemonPoster, @unchecked Sendable {
      var calls: [(String, [String: Any])] = []
      let replies: [String: LocalHTTPResult]
      init(_ r: [String: LocalHTTPResult]) { replies = r }
      func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
        calls.append((path, json(body)))
        completion(replies[path] ?? .failed(timeout: false))
      }
    }
    let p = Poster([
      "/api/projects/add": .response(status: 200, body: Data(#"{"ok":true,"existed":false,"project":{"id":"p_1a2b3c4d","label":"My vault"}}"#.utf8)),
      "/api/spawn": .response(status: 429, body: Data(#"{"ok":false,"error":"rate-limit","retryAfterMs":41000}"#.utf8)),
      "/api/watch": .response(status: 200, body: Data(#"{"ok":true,"watched":["p:0:7"]}"#.utf8)),
    ])
    let c = VaultBuilderClient(poster: p)
    let id: Result<String, VaultBuilderHTTPFailure> = await withCheckedContinuation { k in
      c.addProject(body: try! VaultBuilderPlan.projectsAddBody(vault: "/Users/a/Vaults/v")) { k.resume(returning: $0) }
    }
    #expect(id == .success("p_1a2b3c4d"))
    let sp: Result<VaultBuilderSpawned, VaultBuilderHTTPFailure> = await withCheckedContinuation { k in
      c.spawn(body: Data("{}".utf8)) { k.resume(returning: $0) }
    }
    #expect(sp == .failure(VaultBuilderHTTPFailure("rate-limit")))
    let ok: Bool = await withCheckedContinuation { k in c.watch(rowID: "p:0:7") { k.resume(returning: $0) } }
    #expect(ok)
    let off: Bool = await withCheckedContinuation { k in c.interrupt(rowID: "p:0:7") { k.resume(returning: $0) } }
    #expect(!off)                                                            // demon nie odpowiada: false, bez ponowień
    #expect(p.calls.map(\.0) == ["/api/projects/add", "/api/spawn", "/api/watch", "/api/interrupt"])
    #expect(p.calls[2].1["on"] as? Bool == true && p.calls[3].1["id"] as? String == "p:0:7")
  }
}

// MARK: - wpięcie (źródła aplikacji czytane przez #filePath, jak `AppTerminateOrderTests`)

private let appSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE")

private func source(_ rel: String) throws -> String {
  try String(contentsOf: appSources.appendingPathComponent(rel), encoding: .utf8)
}

@Suite struct SetupWiringTests {
  /// Pierwsze uruchomienie otwiera „Connect your agents” (`FirstRun.decide`), a okno Set Up
  /// nie otwiera się samo — tylko z menu (`openSetup`). Pełny przewodnik nie startuje sam.
  @Test func appDelegateOtwieraConnectNieSetup() throws {
    let s = try source("App/AppDelegate.swift")
    #expect(!s.contains("SetupWindow.show(page: .permissions, firstRun: true)"))
    #expect(!s.contains("SetupGate.opensBeforeOnboarding"))
    // Onboarding 2: `HubStart` (korzysta z `FirstRun.decide`); okno klasyczne na liście, dawna kolumna na Connect.
    #expect(s.contains("HubStart.decide(storage:"))
    #expect(s.contains("HubWindow.show(HubWindow.classic() ? nil : .connect)"))
    #expect(!s.contains("showOnboarding(mode: mode)"))
    #expect(s.contains("AppActions.shared.openSetup = { page in SetupWindow.show(page: page) }"))
  }

  /// Menu paska, Health Check, Settings › General i ostatni ekran przewodnika wołają okno Setup.
  @Test func punktyWejscia() throws {
    #expect(try source("App/StatusMenu.swift").contains("@objc func setupMac(_ sender: Any?) { HubWindow.show(nil) }"))
    #expect(try source("App/StatusMenuItems.swift").contains("case .setupMac: return item(StatusMenuLayout.setupMac"))
    #expect(try source("Status/StatusModel.swift").contains("case .openSetup: AppActions.shared.openSetup?(.mac)"))
    #expect(try source("Settings/SettingsWindow.swift").contains("case .openSetup:\n      HubWindow.show(nil)"))
    let onb = try source("Onboarding/OnboardingView.swift")
    #expect(onb.contains("if screen.step == .finish, let build = buildVault"))
    #expect(try source("Onboarding/OnboardingWindow.swift").contains("open(.vault)"))
  }
}
