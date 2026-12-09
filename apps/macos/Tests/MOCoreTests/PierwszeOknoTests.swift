// Pierwsze uruchomienie gotowej aplikacji w JEDNYM oknie „Get started”: okno od razu (przed sondą), żadnego okna Set
// Up z drogi startu, usługa tylko po „Start modularOS”, ponowne otwarcie wysuwa
// okno; lista trzech kroków ze stanu faktów (krok 1 jedynym przyciskiem uruchamiającym, kroki 2 i 3 zablokowane
// z powodem, błąd startu z „Try again”, bez Claude Code zdanie o wymaganiu); pole „+” z przykładowym zdaniem bez
// uruchamiania; ekran instalacji Claude Code z poleceniem pod „Show command”.
import Foundation
import Testing
@testable import MOCore

/// Start aplikacji jak w `AppDelegate`: zdarzenia po kolei, okna na ekranie, usługa.
private struct Launch {
  var w: FirstLaunchWindow
  var log: [String] = []
  var getStarted = 0

  init(mode: InstallMode = .readyApp, accepted: Bool = false) { w = FirstLaunchWindow(mode: mode, accepted: accepted) }

  mutating func run(_ fx: [FirstLaunchWindow.Effect]) {
    for e in fx {
      switch e {
      case .showGetStarted:
        getStarted += 1
        log.append("getStarted")
        w.shown()
      case .refresh: log.append("refresh")
      case .quitCopy: log.append("quit")
      }
    }
  }
}

private let allStarts: [ReadyAppStart] = [.normal, .waitForSetUp, .chooseFirst, .keepSource]

@Suite struct PierwszeOknoStartTests {
  /// Okno „Get started” powstaje przy samym starcie, zanim skończy się sonda powłoki i migawka (stan sprawdzania),
  /// a koniec migawki tylko je odświeża.
  @Test func oknoPrzedKoncemSondy() {
    var l = Launch()
    l.run(l.w.launched())
    l.log.append("probe")
    #expect(FirstLaunchService.make(start: nil, supervisor: nil) == .checking)
    l.run(l.w.probeDone(.waitForSetUp, setUpOpen: false))
    #expect(l.log == ["getStarted", "probe", "refresh"])
    #expect(l.getStarted == 1 && l.w.settled)
  }

  /// Okno Set Up nie należy do drogi startu gotowej aplikacji w żadnej gałęzi: jedyne okno to „Get started”, a gdy
  /// usługa nie czeka na człowieka — żadne.
  @Test func zadnegoSetUpWZadnejGaleziStartu() {
    for accepted in [false, true] {
      for st in allStarts {
        var l = Launch(accepted: accepted)
        l.run(l.w.launched())
        l.run(l.w.probeDone(st, setUpOpen: false))
        #expect(l.log.allSatisfy { $0 == "getStarted" || $0 == "refresh" }, "\(accepted) \(st): \(l.log)")
        // Usługa czeka (gest albo wybór): dokładnie jedno okno „Get started”; inaczej po geście nic się nie otwiera.
        let want = !accepted || !st.startsService ? 1 : 0
        #expect(l.getStarted == want, "\(accepted) \(st)")
      }
    }
    // Budowa ze źródeł: nic nowego.
    var s = Launch(mode: .sourceBuild)
    s.run(s.w.launched())
    s.run(s.w.probeDone(.normal, setUpOpen: false))
    #expect(s.log.isEmpty && s.w.reopen() == nil)
  }

  /// Okno zamknięte przed „Start” nie wraca samo (ani po migawce), ale ponowne otwarcie aplikacji je wysuwa.
  @Test func zamkniecieIPonowneOtwarcieIDock() {
    var l = Launch()
    #expect(!l.w.open)
    l.run(l.w.launched())
    #expect(l.w.open)
    #expect(l.w.closed(start: .normal, choosing: false, setUpOpen: false).isEmpty)
    #expect(!l.w.open)
    l.run(l.w.probeDone(.waitForSetUp, setUpOpen: false))
    #expect(l.getStarted == 1, "zamknięte okno nie wraca samo")
    #expect(l.w.reopen() == .showGetStarted)
    l.run([l.w.reopen()!])
    #expect(l.w.open && l.getStarted == 2)
    // Po geście ponowne otwarcie wraca do dotychczasowej reguły.
    l.w.serviceAllowed()
    #expect(l.w.reopen() == nil)
  }

  /// Kopia bez usługi wobec budowy ze źródeł (wybór czeka albo „keep the source build”) kończy się z zamknięciem okna
  /// „Get started”, tak jak z zamknięciem okna Set Up: inaczej trzyma blokadę jednej instancji i budowa ze źródeł się
  /// nie otwiera. Nie kończy się, gdy usługa czeka na gest, gdy wybór trwa, gdy otwarte jest okno Set Up (ono kończy
  /// kopię przy swoim zamknięciu) ani w budowie ze źródeł. To samo, gdy okno zamknięto w trakcie sprawdzania.
  @Test func zamkniecieBezUslugiKonczyKopie() {
    for st in [ReadyAppStart.chooseFirst, .keepSource] {
      var l = Launch()
      l.run(l.w.launched())
      l.run(l.w.probeDone(st, setUpOpen: false))
      l.run(l.w.closed(start: st, choosing: false, setUpOpen: false))
      #expect(l.log.last == "quit", "\(st)")
      #expect(!l.w.open)
      var b = Launch()
      b.run(b.w.launched())
      #expect(b.w.closed(start: st, choosing: true, setUpOpen: false).isEmpty, "wybór w toku: \(st)")
      #expect(b.w.closed(start: st, choosing: false, setUpOpen: true).isEmpty, "Set Up otwarte: \(st)")
      // Zamknięte w trakcie sprawdzania: koniec kopii dopiero, gdy migawka powie, że usługi tu nie będzie.
      var e = Launch()
      e.run(e.w.launched())
      #expect(e.w.closed(start: .normal, choosing: false, setUpOpen: false).isEmpty)
      e.run(e.w.probeDone(st, setUpOpen: false))
      #expect(e.log == ["getStarted", "quit"], "\(st): \(e.log)")
      var f = Launch()
      f.run(f.w.launched())
      _ = f.w.closed(start: .normal, choosing: false, setUpOpen: false)
      #expect(f.w.probeDone(st, setUpOpen: true).isEmpty, "Set Up otwarte przy migawce: \(st)")
    }
    for st in [ReadyAppStart.waitForSetUp, .normal] {
      var l = Launch()
      l.run(l.w.launched())
      #expect(l.w.closed(start: st, choosing: false, setUpOpen: false).isEmpty, "\(st)")
      #expect(l.w.probeDone(st, setUpOpen: false).isEmpty, "\(st)")
    }
    var s = Launch(mode: .sourceBuild)
    #expect(s.w.closed(start: .keepSource, choosing: false, setUpOpen: false).isEmpty)
    // Wiersz kroku 1 przy „keep the source build”: zmiana wyboru i zakończenie tej kopii.
    let k = step(list(.keepSource), .start)
    #expect(k.button?.action == .chooseSource && k.links.map(\.action) == [.quitCopy])
    #expect(!actions(list(.keepSource)).contains { $0.1 == .startService })
  }

  /// Usługa nie startuje bez gestu: okno, migawka, decyzja o oknie startowym, zamknięcie Set Up, prośby z menu
  /// i Settings nie dają startu; „Start modularOS” idzie tą samą drogą zgody gestem co „Start” w oknie Set Up.
  @Test func uslugaTylkoPoGescie() {
    var m = FirstRunWindows(settled: false)
    var fx: [FirstRunWindows.Effect] = []
    fx += m.settle(gated: true)
    fx += m.decided(.connect)
    fx += m.setUpClosed()
    #expect(!fx.contains(.startService))
    #expect(ReadyAppStart.waitForSetUp.onStartRequest(from: .elsewhere) == .openGetStarted)
    #expect(ReadyAppStart.waitForSetUp.onStartRequest(from: .getStartedWindow) == .allowByGesture)
    #expect(ReadyAppStart.waitForSetUp.onStartRequest(from: .setUpWindow) == .allowByGesture)
    #expect(m.serviceAllowed(queueRunning: false).first == .startService)
  }
}

// MARK: - lista

private func hub(hooks: HooksState? = .missing, claude: Bool = true, tailscale: TailscaleState = .none) -> HubFacts {
  HubFacts(daemonRunning: true, hooks: hooks, claude: claude, onboarding: OnboardingStatus(claudeAvailable: claude),
           tailscale: tailscale, obsidianFound: false)
}

private func list(_ s: FirstLaunchService, hooks: HooksState? = .missing, claudeMissing: Bool? = false, codex: Bool = false,
                  firstAgent: Bool = false, more: Bool = false) -> FirstLaunchList {
  FirstLaunchList.make(FirstLaunchFacts(service: s, hub: hub(hooks: hooks), claudeMissing: claudeMissing, codex: codex,
                                        firstAgent: firstAgent, moreOpen: more))
}

private func step(_ l: FirstLaunchList, _ s: FirstLaunchStep) -> FirstLaunchRow { l.steps.first { $0.id == s.rawValue }! }

/// Każda akcja listy (przyciski, odnośniki, klik w wiersz) w kolejności.
private func actions(_ l: FirstLaunchList) -> [(String, FirstLaunchAction)] {
  (l.steps + l.more).flatMap { r in
    (r.button.map { [(r.id, $0.action)] } ?? []) + r.links.map { (r.id, $0.action) } + (r.opens.map { [(r.id, $0)] } ?? [])
  }
}

@Suite struct PierwszeOknoListaTests {
  @Test func trzyKrokiWStalejKolejnosciIStan() {
    let l = list(.waitsForStart)
    #expect(l.steps.map(\.id) == ["start", "connect", "firstAgent"])
    #expect(l.sub == "0 of 3 done." && !l.checking && !l.moreOpen)
    let s = step(l, .start)
    #expect(s.next && s.button == FirstLaunchButton("Start modularOS", .startService, primary: true))
    // Kroki 2 i 3 niedostępne przed krokiem 1 i mówią dlaczego.
    let c = step(l, .connect), a = step(l, .firstAgent)
    #expect(c.button?.enabled == false && c.text == HubCopy.connectLocked && c.opens == nil)
    #expect(a.button?.enabled == false && a.text == HubCopy.firstAgentLocked)
    // Sprawdzanie: okno w stanie „Checking this Mac…”, przycisk nieaktywny.
    let chk = list(.checking)
    #expect(chk.checking && step(chk, .start).button?.enabled == false)
  }

  /// „Start modularOS” jest jedynym miejscem listy, które uruchamia pomocnika (rozwinięte „More” też go nie ma).
  @Test func tylkoKrok1UruchamiaPomocnika() {
    for svc in [FirstLaunchService.waitsForStart, .failed(HubCopy.failLaunch), .stopped, .running, .starting] {
      let l = list(svc, hooks: .current, more: true)
      let starts = actions(l).filter { $0.1 == .startService }
      #expect(starts.allSatisfy { $0.0 == "start" }, "\(svc)")
    }
  }

  /// Start w toku, porażka z prawdziwym zdaniem i „Try again” w tym samym wierszu, sukces = „Running.”.
  @Test func krok1WTokuBladGotowe() {
    let st = step(list(.starting), .start)
    #expect(st.busy && st.text == HubCopy.starting && st.button == nil)
    let f = step(list(.failed(HubCopy.failPort)), .start)
    #expect(f.error && f.text == HubCopy.failPort && f.button?.label == "Try again" && f.button?.action == .startService)
    let ok = list(.running)
    #expect(step(ok, .start).mark == .done && step(ok, .start).text == "Running." && ok.sub == "1 of 3 done.")
    #expect(step(ok, .connect).button?.enabled == true && step(ok, .connect).next)
  }

  /// Stan nadzorcy → krok 1: porażka zna przyczynę, nie zostaje „Starting…” bez końca.
  @Test func stanPomocnikaZNadzorcy() {
    let mk = { (s: SupervisorState) in FirstLaunchService.make(start: .normal, supervisor: s) }
    #expect(mk(.starting) == .starting)
    #expect(mk(.fault(.launchFailed("node-missing"))) == .failed(HubCopy.failLaunch))
    #expect(mk(.fault(.crashLoop(lastExit: .code(1)))) == .failed(HubCopy.failCrashLoop))
    #expect(mk(.stopped) == .stopped)
    #expect(FirstLaunchService.make(start: .waitForSetUp, supervisor: .stopped) == .waitsForStart)
    #expect(FirstLaunchService.make(start: .chooseFirst, supervisor: nil) == .chooseFirst)
    #expect(FirstLaunchService.make(start: .normal, supervisor: nil, supervisorFailed: true) == .failed(HubCopy.failLaunch))
    // Wybór wobec budowy ze źródeł zostaje w oknie Set Up: krok 1 mówi to zdaniem i prowadzi tam przyciskiem.
    let c = step(list(.chooseFirst), .start)
    #expect(c.text == HubCopy.chooseFirstRow && c.button?.action == .chooseSource)
  }

  /// Bez Claude Code: zdanie o wymaganiu pod nagłówkiem od początku i w kroku 2 z „Install Claude Code”.
  @Test func bezClaudeCode() {
    let before = list(.waitsForStart, claudeMissing: true)
    #expect(before.requirement == "modularOS works with Claude Code. You need a paid Claude plan.")
    let l = list(.running, claudeMissing: true)
    let c = step(l, .connect)
    #expect(c.text == HubCopy.claudeRequired && c.button?.label == "Install Claude Code" && c.button?.action == .connect)
    // Z Codexem na Macu da się podłączyć bez Claude Code; pod nagłówkiem prawdziwe zdanie bez płatnego planu.
    let codex = list(.running, claudeMissing: true, codex: true)
    #expect(step(codex, .connect).button?.label == "Connect" && codex.requirement == HubCopy.claudeMissingCodex)
    #expect(list(.running, claudeMissing: false).requirement == nil && list(.running, claudeMissing: nil).requirement == nil)
  }

  @Test func krok3ShowMeIDwaZTrzech() {
    let l = list(.running, hooks: .current)
    #expect(l.sub == "2 of 3 done.")
    let a = step(l, .firstAgent)
    // Z Claude Code (albo póki brak nie jest wykryty) pierwszym agentem jest przewodnik.
    #expect(a.next && a.button == FirstLaunchButton("Set up with Claude", .meetGuide, primary: true) && a.text == HubCopy.firstAgentGuideLead)
    #expect(HubCopy.setUpWithClaude == AgentCopy.setUpWithClaude)
    // Sam Codex: przewodnik nie ruszy, krok 3 działa jak dotąd („Show me” z przykładowym zdaniem).
    let codex = step(list(.running, hooks: .current, claudeMissing: true, codex: true), .firstAgent)
    #expect(codex.button == FirstLaunchButton("Show me", .showMe, primary: true) && codex.text == HubCopy.firstAgentLead)
    // Pominięte hooki też wpuszczają widget: krok 3 dostępny.
    #expect(step(list(.running, hooks: .skipped), .firstAgent).button?.enabled == true)
    #expect(list(.running, hooks: .current, firstAgent: true).sub == "3 of 3 done.")
  }

  /// „More” zwinięte domyślnie, w środku dawne pozycje i naprawa na żądanie (okno Set Up tylko z tego przycisku).
  @Test func moreZwinieteIZawartosc() {
    let l = list(.running, hooks: .current, more: true)
    #expect(l.more.map(\.title) == ["Learn how you work", "Review what it learned", "Obsidian", "Tailscale", "Repair this install"])
    #expect(!l.more.contains { $0.next })
    #expect(l.more.last?.button?.action == .repair)
    #expect(!list(.running).moreOpen)
  }
}

// MARK: - pole „+” z przykładowym zdaniem

@Suite struct PierwszeOknoPlusTests {
  /// „Show me”: pole otwarte z przykładowym zdaniem, niczego nie uruchamia; pisanie zastępuje przykład; agent
  /// startuje dopiero po „Start”.
  @Test func przykladBezUruchamiania() {
    var p = WidgetPlus()
    let fx = p.openExample(HubCopy.firstAgentExample)
    #expect(p.open && p.phase == .compose && p.draft == HubCopy.firstAgentExample && p.example)
    #expect(!fx.contains { if case .spawn = $0 { return true } else { return false } })
    p.type("Fix the failing test")
    #expect(!p.example && p.draft == "Fix the failing test")
    // Drugie „Show me” przy otwartym polu nie zamyka go (nie działa jak klik w „+”) i nie kasuje tekstu człowieka.
    _ = p.openExample(HubCopy.firstAgentExample)
    #expect(p.open && !p.example && p.draft == "Fix the failing test")
    // Przy pustym polu przykład wraca.
    p.type("")
    _ = p.openExample(HubCopy.firstAgentExample)
    #expect(p.open && p.example && p.draft == HubCopy.firstAgentExample)
  }
}

// MARK: - Connect: instalacja Claude Code i błąd startu

@Suite struct PierwszeOknoConnectTests {
  @Test func bladStartuWWierszuUslugi() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    let s = ConnectScreen.make(f, serviceWaits: false, serviceFailure: HubCopy.failLaunch)
    let row = s.rows.first { $0.id == "service" }
    #expect(row?.subtitle == HubCopy.failLaunch)
    #expect(!s.rows.contains { $0.subtitle == ConnectCopy.serviceStarting })
    #expect(!s.links.contains { $0.event == .openSetup } && s.secondary?.event != .openSetup)
  }

  /// Okno otwarte przed „Start modularOS”: podgląd zmian nie wyszedł (brak pomocnika), więc start pomocnika zleca
  /// nowy podgląd — raz, przy przejściu; podgląd w toku nie jest dublowany.
  @Test func podgladPoStarciePomocnika() {
    var f = ConnectFlow(hasNotch: true)
    #expect(f.handle(.start) == [.preview(codex: false)])
    _ = f.handle(.previewOutput(.failure(.launchFailed("no-supervisor"))))
    #expect(f.preview == nil && !f.previewing)
    #expect(f.handle(.daemon(running: true)) == [.preview(codex: false)])
    #expect(f.handle(.daemon(running: true)) == [])
    var g = ConnectFlow(hasNotch: true)
    _ = g.handle(.start)
    #expect(g.handle(.daemon(running: true)) == [], "podgląd w toku: bez drugiego")
  }

  /// Błąd Terminala pokazuje polecenie od razu (bez „Show command”), jak dotąd.
  @Test func polecenieSchowaneTylkoNaEkranieInstalacji() {
    var f = ConnectFlow(hasNotch: true)
    _ = f.handle(.start)
    _ = f.handle(.claude(.missing))
    #expect(ConnectScreen.make(f).commandHidden)
    var g = ConnectFlow(hasNotch: true)
    _ = g.handle(.start)
    _ = g.handle(.claude(.found(version: "2.1.330", minOk: true)))
    _ = g.handle(.previewOutput(.success(HooksDocument(command: .install, dryRun: true, result: .preview, exitCode: 0,
                                                       expect: String(repeating: "a", count: 64), files: [], summary: ""))))
    _ = g.handle(.connect)
    _ = g.handle(.installOutput(.success(HooksDocument(command: .install, dryRun: false, result: .installed, exitCode: 0,
                                                       expect: nil, files: [], summary: ""))))
    _ = g.handle(.terminal(opened: false, line: FirstSession.sessionLine))
    let s = ConnectScreen.make(g)
    #expect(s.command == FirstSession.sessionLine && !s.commandHidden)
  }
}

/// Krok 3 po „Start”: zaliczenie dopiero po odpowiedzi Claude, zegar od „Start” i zdanie z „Show Terminal” po 60 s.
@Suite struct KrokTrzyOdpowiedzTests {
  let folder = "/tmp/mo-home-x/modularOS-guide"

  func rows(_ items: [(cwd: String, used: Bool, turns: Int)]) -> [OnboardingSession] {
    let json = "{\"agents\":[" + items.enumerated().map { i, r in
      "{\"id\":\"c:row-\(i)\",\"name\":\"s\(i)\",\"sessionId\":\"sid-\(i)\",\"cwd\":\"\(r.cwd)\",\"usedModularos\":\(r.used),\"turnsDone\":\(r.turns)}"
    }.joined(separator: ",") + "]}"
    return OnboardingSessions.sessions(fromAgents: Data(json.utf8))
  }

  /// Żywa sesja bez zakończonej tury i bez `modularos` nie zalicza; `modularos` z sesji przewodnika albo pierwsza
  /// skończona tura dowolnej sesji — tak. `modularos` spoza folderu przewodnika bez tury nie wystarcza.
  @Test func zaliczaDopieroOdpowiedz() {
    #expect(!OnboardingSessions.answered(rows([(folder, false, 0)]), guideFolder: folder), "sama żywa sesja")
    #expect(!OnboardingSessions.answered(rows([("/tmp/other", true, 0)]), guideFolder: folder))
    #expect(OnboardingSessions.answered(rows([(folder, true, 0)]), guideFolder: folder))
    #expect(OnboardingSessions.answered(rows([("/tmp/other", false, 1)]), guideFolder: folder))
    let r = rows([("/tmp/other", false, 0), (folder, false, 0)])
    #expect(r.map(\.id) == ["c:row-0", "c:row-1"] && r.map(\.turnsDone) == [0, 0])
    #expect(OnboardingSessions.terminalTarget(r, guideFolder: folder) == "c:row-1", "najpierw sesja przewodnika")
    // Bez sesji w folderze przewodnika: nil („Show Terminal” otwiera sam Terminal, nie okno niezwiązanej sesji).
    #expect(OnboardingSessions.terminalTarget(rows([("/tmp/other", false, 0)]), guideFolder: folder) == nil)
    #expect(OnboardingSessions.terminalTarget([], guideFolder: folder) == nil)
    // Wiersz bez liczników (starsza usługa): nic nie zalicza.
    let old = OnboardingSessions.sessions(fromAgents: Data("{\"agents\":[{\"name\":\"a\",\"cwd\":\"\(folder)\"}]}".utf8))
    #expect(old.count == 1 && !OnboardingSessions.answered(old, guideFolder: folder))
  }

  @Test func zegarOdStartu() {
    var w = GuideStartWatch()
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    w.observe(launches: 0, now: t0)
    #expect(!w.waiting(now: t0.addingTimeInterval(3_600)), "bez „Start” nie ma czego czekać")
    w.observe(launches: 1, now: t0)
    #expect(!w.waiting(now: t0.addingTimeInterval(59)))
    #expect(w.waiting(now: t0.addingTimeInterval(60)))
    // Ten sam licznik: zegar nie rusza od nowa; nowy „Start”: od nowa.
    w.observe(launches: 1, now: t0.addingTimeInterval(30))
    #expect(w.waiting(now: t0.addingTimeInterval(61)))
    w.observe(launches: 2, now: t0.addingTimeInterval(61))
    #expect(!w.waiting(now: t0.addingTimeInterval(100)))
    // Nowy sterownik pola (licznik od zera): zegar stoi.
    w.observe(launches: 0, now: t0.addingTimeInterval(200))
    #expect(!w.waiting(now: t0.addingTimeInterval(1_000)))
  }

  /// Wiersz kroku 3: po 60 s bez odpowiedzi zdanie i „Show Terminal” (z odnośnikiem do ponownego otwarcia pola);
  /// odpowiedź zawsze wygrywa; bez Claude Code („Show me”) zdanie nie pada.
  @Test func wierszPoSzesdziesieciuSekundach() {
    func row(waiting: Bool, done: Bool = false, missing: Bool? = false) -> FirstLaunchRow {
      let l = FirstLaunchList.make(FirstLaunchFacts(service: .running, hub: hub(hooks: .current), claudeMissing: missing,
                                                    codex: true, firstAgent: done, guideWaiting: waiting))
      return step(l, .firstAgent)
    }
    let w = row(waiting: true)
    #expect(w.text == "Claude hasn't answered yet. It may be waiting for you in the Terminal window: to sign in, to trust the folder or to confirm a one-time notice.")
    #expect(w.button?.label == "Show Terminal" && w.button?.action == .showTerminal && w.mark != .done)
    #expect(w.links.map(\.action) == [.meetGuide])
    #expect(row(waiting: false).button?.action == .meetGuide && row(waiting: false).text == HubCopy.firstAgentGuideLead)
    #expect(row(waiting: true, done: true).mark == .done)
    // Zaliczony krok (tura dowolnej sesji) zostawia cichy odnośnik do przewodnika; bez Claude Code — nie.
    let done = row(waiting: false, done: true)
    #expect(done.button == nil && done.links == [FirstLaunchButton(HubCopy.setUpWithClaude, .meetGuide)], "\(done.links)")
    #expect(row(waiting: false, done: true, missing: true).links.isEmpty)
    #expect(row(waiting: true, missing: true).button?.action == .showMe)
    // „Show Terminal” wysuwa okno innego programu: tylko kliknięcie, bez fokusu klawiatury.
    #expect(GetStartedKeys.changesMac(.first(.showTerminal)) && !GetStartedKeys.takesKeyboardFocus(.first(.showTerminal)))
    #expect(!GetStartedKeys.changesMac(.first(.meetGuide)))
  }
}
