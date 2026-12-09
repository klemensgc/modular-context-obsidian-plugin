// Pierwsze uruchomienie gotowej aplikacji: kolejność okien (`FirstRunWindows`: Set Up i „Get started” nigdy naraz,
// usługa tylko po geście, ponowne otwarcie, decyzja po ustaleniu stanu gotowej aplikacji), zamknięcie „Get started”
// krzyżykiem przed decyzją (= „Not now”), zdania tej ścieżki prawdziwe w swoim kontekście i błąd startu z „+” bez
// imienia Glauki.
import Foundation
import Testing
@testable import MOCore

/// Okna na ekranie po efektach modelu (jak `AppDelegate.runFirstRun`): zamknięcie Set Up wraca do modelu jako
/// `setUpClosed`, a każde otwarcie „Get started” sprawdza, że Set Up już nie stoi.
private final class Screen {
  var m: FirstRunWindows
  var setUp = false
  var hub: HubStart?
  var starts = 0
  var widget = 0
  var log: [String] = []
  var overlap = false

  init(settled: Bool) { m = FirstRunWindows(settled: settled) }

  func showSetUp() {
    setUp = true
    m.setUpShown()
    log.append("setUp")
  }

  func closeSetUp() {
    guard setUp else { return }
    setUp = false
    log.append("closeSetUp")
    run(m.setUpClosed())
  }

  func run(_ fx: [FirstRunWindows.Effect]) {
    for e in fx {
      switch e {
      case .startService: starts += 1; log.append("start")
      case .closeSetUp: closeSetUp()
      case let .showHub(h):
        if setUp { overlap = true }
        hub = h
        log.append("hub")
      case .reevaluateWidget: widget += 1
      }
    }
  }
}

private let previewDoc = HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0,
                                       expect: String(repeating: "a", count: 64), files: [], summary: "")

@Suite struct FirstRunWindowsTests {
  /// Gotowa aplikacja z .dmg, nowa osoba: Set Up, gest „Start”, Set Up się zamyka, dopiero potem „Get started”.
  @Test func poGescieNajpierwZamykaSetUpPotemGetStarted() {
    let s = Screen(settled: false)
    s.run(s.m.settle(gated: true))
    s.showSetUp()
    s.run(s.m.decided(.connect))                       // werdykt hooków przed gestem: nic nie wyskakuje
    #expect(s.hub == nil && s.starts == 0)
    s.run(s.m.serviceAllowed(queueRunning: false))                        // gest w oknie Set Up
    #expect(s.log == ["setUp", "start", "closeSetUp", "hub"])
    #expect(s.hub == .connect && !s.setUp && !s.overlap && s.starts == 1)
  }

  /// Gest przed decyzją: „Get started” przychodzi samo dopiero przy decyzji i nigdy nad otwartym Set Up.
  @Test func decyzjaPoGescieNieOtwieraNadSetUp() {
    let s = Screen(settled: false)
    s.run(s.m.settle(gated: true))
    s.showSetUp()
    s.run(s.m.serviceAllowed(queueRunning: false))
    #expect(!s.setUp && s.hub == nil && s.starts == 1)
    s.run(s.m.decided(.connect))
    #expect(s.hub == .connect && !s.overlap)

    // Budowa ze źródeł (bez bramki), Set Up otwarte z menu, a decyzja przychodzi sama: czeka na zamknięcie.
    let n = Screen(settled: true)
    n.showSetUp()
    n.run(n.m.decided(.connect))
    #expect(n.hub == nil)
    n.closeSetUp()
    #expect(n.hub == .connect && !n.overlap && n.starts == 0)
  }

  /// Nic nie startuje usługi poza gestem: każde inne zdarzenie, w każdej kolejności.
  @Test func uslugaTylkoPoGescie() {
    let s = Screen(settled: false)
    s.run(s.m.decided(.whatsNew))
    s.run(s.m.settle(gated: true))
    s.showSetUp()
    s.run(s.m.decided(.connect))
    s.closeSetUp()                                     // zamknięte bez gestu
    s.showSetUp()
    s.closeSetUp()
    s.run(s.m.decided(.none))
    _ = s.m.reopen(hubOpen: false)
    #expect(s.starts == 0 && s.hub == nil)             // przed gestem nie ma też „Get started”
    s.showSetUp()
    s.run(s.m.serviceAllowed(queueRunning: false))
    #expect(s.starts == 1)
  }

  /// Ponowne otwarcie aplikacji: okno pierwszego uruchomienia na wierzch, nie Ustawienia; zanim gotowa aplikacja
  /// pokaże pierwsze okno — nic nowego.
  @Test func ponowneOtwarcieWysuwaOknoPierwszegoUruchomienia() {
    var m = FirstRunWindows(settled: false)
    #expect(m.reopen(hubOpen: false) == .wait)
    _ = m.settle(gated: true)
    m.setUpShown()
    #expect(m.reopen(hubOpen: false) == .frontSetUp)
    _ = m.serviceAllowed(queueRunning: false)
    _ = m.setUpClosed()
    #expect(m.reopen(hubOpen: true) == .frontHub)
    #expect(m.reopen(hubOpen: false) == .usual)
    #expect(FirstRunWindows(settled: true).reopen(hubOpen: false) == .usual)
  }

  /// Wcześniejsza budowa ze źródeł (`connectDone`, nowości): decyzja zapada przy starcie, zanim migawka ustali stan
  /// gotowej aplikacji. Okno czeka na migawkę: przy bramce nie ma „What's new” przed Set Up, bez bramki przychodzi raz.
  @Test func decyzjaCzekaNaStanGotowejAplikacji() {
    let s = Screen(settled: false)
    s.run(s.m.decided(.whatsNew))
    #expect(s.hub == nil)
    s.run(s.m.settle(gated: true))
    s.showSetUp()
    #expect(s.hub == nil && s.log == ["setUp"])

    let n = Screen(settled: false)
    n.run(n.m.decided(.whatsNew))
    n.run(n.m.settle(gated: false))
    #expect(n.hub == .whatsNew && n.starts == 0)

    // Decyzja „nic” = tylko widget, także przy otwartym Set Up (bez okna).
    let w = Screen(settled: true)
    w.showSetUp()
    w.run(w.m.decided(.none))
    #expect(w.widget == 1 && w.hub == nil)
  }
}

// MARK: - „Fix everything” z usługą w środku kolejki

private let zgody: Set<SetupConsentID> = [.tools, .admin, .claude, .app, .obsidian]

private func koniec(_ cmd: String, _ exit: Int32) -> SetupEndEvent {
  SetupEndEvent(cmd: cmd, exit: exit, ok: 0, warn: 0, fail: 0, info: 0, ts: "")
}

/// Okno Set Up z prawdziwym automatem `SetupSession` i tym samym klejem co `SetupController` (`SetupQueueWatch`):
/// krok `daemon` z kolejki woła gest (`serviceAllowed(queueRunning:)` z bieżącym `queueActive`), koniec kolejki
/// woła `queueEnded`.
private final class OknoSetUp {
  let screen: Screen
  var s = SetupSession(consents: zgody, scope: .appWindow)
  var watch = SetupQueueWatch()
  var invokes: [SetupStepID] = []

  init(_ screen: Screen) { self.screen = screen }

  func send(_ i: SetupSessionInput) {
    watch.sent(i)
    effects(s.handle(i))
  }

  func probe(_ id: SetupStepID, _ st: SetupState) {
    effects(s.handle(.appProbe(id, SetupAppProbe(state: st, detail: ""))))
  }

  private func effects(_ fx: [SetupSessionEffect]) {
    for e in fx {
      switch e {
      case let .invoke(_, .fix(ids, _)): invokes += ids; screen.log.append("fix " + ids.map(\.rawValue).joined())
      case .appFix(.daemon): screen.run(screen.m.serviceAllowed(queueRunning: s.queueActive))
      default: break
      }
    }
    if let clean = watch.ended(s) { screen.run(screen.m.queueEnded(clean: clean)) }
  }

  func check(missing: Set<SetupStepID>) {
    send(.start)
    let t = s.runningToken!
    for id in SetupStepID.allCases { send(.engineEvent(token: t, .step(setupRow(id, missing.contains(id) ? .missing : .ok)))) }
    send(.engineFinished(token: t, .finished(koniec("check", 3))))
    probe(.daemon, .missing)
  }

  func finishFix(_ id: SetupStepID, ok: Bool) {
    let t = s.runningToken!
    send(.engineEvent(token: t, .step(setupRow(id, ok ? .ok : .missing))))
    send(.engineEvent(token: t, .done(SetupDoneEvent(id: id.rawValue, ok: ok, state: ok ? .ok : .missing, code: 0, ms: 0,
                                                     ledger: false, dry: false, reason: nil))))
    send(.engineFinished(token: t, .finished(koniec("fix", ok ? 0 : 1))))
  }
}

@Suite struct FixEverythingZUslugaTests {
  private func start() -> (Screen, OknoSetUp) {
    let sc = Screen(settled: false)
    sc.run(sc.m.settle(gated: true))
    sc.showSetUp()
    sc.run(sc.m.decided(.connect))
    let w = OknoSetUp(sc)
    w.check(missing: [.obsidian])
    return (sc, w)
  }

  /// Usługa (krok 110) przed Obsidianem (130): po geście kolejka idzie dalej, okno Set Up stoi do jej końca, a dopiero
  /// potem zamyka się i przychodzi „Get started”.
  @Test func oknoZamykaSieDopieroPoKoncuKolejki() {
    let (sc, w) = start()
    w.send(.fixEverything)
    #expect(sc.starts == 1 && sc.setUp)               // gest: usługa rusza, okno zostaje
    #expect(sc.m.closeAfterQueue)
    w.probe(.daemon, .ok)                             // usługa działa: kolejka do Obsidiana
    #expect(w.invokes == [.obsidian] && w.s.queueActive)
    #expect(sc.setUp && sc.hub == nil && !sc.log.contains("closeSetUp"))
    w.finishFix(.obsidian, ok: true)
    #expect(!w.s.queueActive)
    #expect(sc.log == ["setUp", "start", "fix obsidian", "closeSetUp", "hub"])
    #expect(sc.hub == .connect && !sc.overlap)
  }

  /// Błąd dalszego kroku: okno zostaje otwarte (widać błąd), „Get started” dopiero po zamknięciu go przez człowieka.
  @Test func bladKrokuZostawiaOkno() {
    let (sc, w) = start()
    w.send(.fixEverything)
    w.probe(.daemon, .ok)
    w.finishFix(.obsidian, ok: false)
    #expect(!w.s.queueActive && sc.setUp && sc.hub == nil && !sc.m.closeAfterQueue)
    sc.closeSetUp()
    #expect(sc.hub == .connect && !sc.overlap && sc.starts == 1)
  }

  /// „Stop” w trakcie kolejki też zostawia okno; pojedynczy „Start” poza kolejką zamyka od razu.
  @Test func stopZostawiaOknoAPojedynczyStartZamyka() {
    let (sc, w) = start()
    w.send(.fixEverything)
    w.send(.stop)
    #expect(!w.s.queueActive && sc.setUp && sc.hub == nil)

    let (p, v) = start()
    v.send(.fix(.daemon))
    #expect(p.log == ["setUp", "start", "closeSetUp", "hub"] && !p.overlap)
  }
}

@Suite struct ConnectKrzyzykTests {
  private func rows() -> ConnectFlow {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.daemon(running: true))
    _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    _ = f.handle(.previewOutput(.success(previewDoc)))
    return f
  }

  /// Krzyżyk przed decyzją działa jak „Not now” (bez zamykania, okno już się zamyka): widget nie czeka do startu.
  @Test func krzyzykPrzedDecyzjaJakNotNow() {
    var f = rows()
    #expect(f.handle(.closed) == [.setHooksSkipped(true), .markConnectDone, .recheckHooks])
    let s = PamiecFlag()
    #expect(WidgetGate.allowed(storage: s, hooks: .skipped, daemonRunning: true))
    #expect(!WidgetGate.allowed(storage: s, hooks: .missing, daemonRunning: true))
  }

  /// Zamknięcia, które zleca samo okno, nie są krzyżykiem: przewodnik, Set Up, Done; w trakcie zapisu nic.
  @Test func zamknieciaOknaNiePomijajaHookow() {
    var t = rows()
    #expect(t.handle(.tour) == [.close, .showTour])
    #expect(t.handle(.closed) == [])
    var o = rows()
    #expect(o.handle(.openSetup) == [.close, .openSetup])
    #expect(o.handle(.closed) == [])
    var d = rows()
    #expect(d.handle(.done) == [.close])
    #expect(d.handle(.closed) == [])
    var i = rows()
    #expect(i.handle(.connect).contains(.setHooksSkipped(false)))
    #expect(i.handle(.closed) == [])
    // Po zleconym zamknięciu następny krzyżyk (okno otwarte ponownie) znów liczy się jak „Not now”.
    #expect(t.handle(.closed) == [.setHooksSkipped(true), .markConnectDone, .recheckHooks])
  }
}

@Suite struct PierwszeUruchomienieZdaniaTests {
  @Test func setUpNieOdsylaDoNieistniejacegoMenuAniDoPrzewodnika() {
    // Menu paska ma „Get started…”, nie „Set Up…”: zdanie zgód nie odsyła do pozycji, której nie ma.
    #expect(StatusMenuLayout.setUp == "Get started…")
    #expect(!SetupCopy.consentsSubtitle.contains("Set Up…"))
    #expect(!SetupCopy.consentsSubtitle.contains("menu bar") || SetupCopy.consentsSubtitle.contains(StatusMenuLayout.setUp))
    // Okno Set Up żadną drogą nie prowadzi do przewodnika: ani wiersz hooków, ani zdanie „gotowe”.
    let hooks = SetupHooksRule.overlay(onboardingDone: false, hooks: nil)?.detail ?? ""
    for t in [hooks, SetupCopy.readyLead] { #expect(!t.lowercased().contains("tour"), "\(t)") }
    #expect(hooks.contains(HubCopy.menuItem.replacingOccurrences(of: "…", with: "")))
    #expect(hooks.contains(ConnectCopy.title))
  }

  private func flow(daemon: Bool, claude: OnboardingClaude = .found(version: "2.1.330", minOk: true),
                    codex: Bool = false) -> ConnectFlow {
    var f = ConnectFlow(hasNotch: true, codexFound: codex)
    _ = f.handle(.start)
    _ = f.handle(.daemon(running: daemon))
    _ = f.handle(.claude(claude))
    _ = f.handle(.previewOutput(.success(previewDoc)))
    return f
  }

  private func serviceRow(_ s: ConnectScreen) -> OnbRow? { s.rows.first { $0.id == "service" } }

  /// Przed gestem „Start” usługa sama nie ruszy: bez „Starting”, z przyciskiem do listy „Get started” (krok 1).
  @Test func uslugaPrzedGestemNieObiecujeStartu() {
    let s = ConnectScreen.make(flow(daemon: false), serviceWaits: true)
    #expect(serviceRow(s)?.subtitle == ConnectCopy.serviceNotStarted)
    let sub = serviceRow(s)?.subtitle ?? ""
    #expect(!sub.contains("Starting"))
    #expect(s.secondary == ConnectButton(ConnectCopy.backToStart, .backToStart))
    // Bez Claude Code (z Codexem) drugi przycisk jest zajęty: powrót do listy jako odnośnik.
    let m = ConnectScreen.make(flow(daemon: false, claude: .missing, codex: true), serviceWaits: true)
    #expect(m.secondary?.event == .installClaude)
    #expect(m.links.contains(ConnectLink(ConnectCopy.backToStart, .backToStart)))
    // Po geście (usługa rusza sama) zostaje „Starting”, bez przycisku powrotu; usługa działa: „Running”.
    let a = ConnectScreen.make(flow(daemon: false), serviceWaits: false)
    #expect(serviceRow(a)?.subtitle == ConnectCopy.serviceStarting && a.secondary == nil)
    let r = ConnectScreen.make(flow(daemon: true), serviceWaits: true)
    #expect(serviceRow(r)?.subtitle == ConnectCopy.serviceOn && r.secondary == nil)
  }

  /// „Not now” mówi to, co się dzieje: pominięte hooki wpuszczają widget z podstawowym stanem.
  @Test func notNowZgodneZDzialaniem() {
    #expect(WidgetGate.hooksReady(.skipped))
    #expect(!ConnectCopy.notNow.contains("empty"))
    #expect(ConnectCopy.notNow.contains("basic status"))
  }

  /// Po Connect „Continue” prowadzi do Learn (krok Glauki schowany): zdanie pod przyciskiem mówi o Learn.
  @Test func poConnectZdanieZgodneZContinue() {
    var f = flow(daemon: true)
    _ = f.handle(.connect)
    _ = f.handle(.installOutput(.success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                      expect: nil, files: [], summary: ""))))
    _ = f.handle(.hookEvents(0))
    _ = f.handle(.hookEvents(1))
    let s = ConnectScreen.make(f)
    #expect(f.scene == .firstDot && s.primary?.event == .continueSetup)
    #expect(HubStepID.hidden.contains(.glauka) && HubStepID.core.first == .connect && HubStepID.core.dropFirst().first == .learn)
    let small = s.small ?? ""
    #expect(small == ConnectCopy.nextLearn && !small.contains("Glauka") && small.contains("learn how you work"))
  }

  /// Błąd startu z „+” (i z planu) nie mówi o Glaukę; mówi, że agent nie wystartował i co zrobić.
  @Test func bladStartuZPlusaBezGlauki() {
    let all: [CommanderFailure] = [.badResponse, .unavailable, .needsClaude, .tooLong(max: 2000), .conflict("provider-unavailable"),
                                   .conflict("no-host"), .conflict("limit"), .rateLimited(retryAfterMs: nil), .notFound(nil),
                                   .noPermission("agent-caller"), .unreachable, .timeout]
    for f in all { #expect(!BubbleModel.spawnText(f).contains("Glauka"), "\(f)") }
    let bad = BubbleModel.spawnText(.badResponse)
    #expect(bad.contains("didn't start") && bad.contains("Try again"))
    #expect(BubbleModel.spawnText(.needsClaude).contains("Claude Code"))
    #expect(BubbleModel.spawnText(.conflict("provider-unavailable")).contains("isn't installed"))
  }
}
