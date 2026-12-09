// Domknięcia okna „Get started”: skutek prośby o start usługi (czysta funkcja, którą wykonuje `AppDelegate`), start
// wymagający wyboru wobec budowy ze źródeł zawsze z oknem wyboru, ekran instalacji Claude Code po nieudanym otwarciu
// Terminala, zdanie pod nagłówkiem listy przy Codexie bez Claude Code i przed odpowiedzią pomocnika, Connect otwarty
// przed krokiem 1 z powrotem do listy.
import Foundation
import Testing
@testable import MOCore

private let starts: [ReadyAppStart] = [.normal, .waitForSetUp, .chooseFirst, .keepSource]
private let sources: [ServiceStartSource] = [.setUpWindow, .getStartedWindow, .elsewhere]

private final class Acts {
  var log: [String] = []
  var actions: ServiceStartEffect.Actions {
    .init(allowByGesture: { self.log.append("gesture") }, showGetStarted: { self.log.append("getStarted") },
          start: { self.log.append("start") }, retry: { self.log.append("retry") })
  }
}

@Suite struct PierwszeOknoSkutekStartuTests {
  /// Przed gestem menu paska, Settings i menu główne otwierają „Get started” i NIGDY nie uruchamiają usługi; gest
  /// w oknie daje zgodę (start idzie dalej drogą zgody); wybór wobec budowy ze źródeł niczego nie robi.
  @Test func skutekPrzedGestem() {
    for stopped in [true, false] {
      let a = Acts()
      #expect(ServiceStartEffect.request(.waitForSetUp, source: .elsewhere, supervisorStopped: stopped,
                                         actions: a.actions) == .showGetStarted)
      #expect(a.log == ["getStarted"], "menu przed gestem uruchomiło usługę: \(a.log)")
      for src in [ServiceStartSource.setUpWindow, .getStartedWindow] {
        let g = Acts()
        #expect(ServiceStartEffect.request(.waitForSetUp, source: src, supervisorStopped: stopped, actions: g.actions)
                == .allowByGesture)
        #expect(g.log == ["gesture"])
      }
      for st in [ReadyAppStart.chooseFirst, .keepSource] {
        for src in sources {
          let n = Acts()
          #expect(ServiceStartEffect.request(st, source: src, supervisorStopped: stopped, actions: n.actions) == .none)
          #expect(n.log.isEmpty, "\(st) \(src): \(n.log)")
        }
      }
    }
  }

  /// Nadzorca startuje albo ponawia wyłącznie przy `.normal` (po geście); w żadnym innym stanie żadna droga.
  @Test func startTylkoPoGescie() {
    for st in starts {
      for src in sources {
        for stopped in [true, false] {
          let a = Acts()
          ServiceStartEffect.request(st, source: src, supervisorStopped: stopped, actions: a.actions)
          let started = a.log.contains("start") || a.log.contains("retry")
          #expect(started == (st == .normal), "\(st) \(src) \(stopped): \(a.log)")
          #expect(a.log.count <= 1)
        }
      }
    }
    let a = Acts()
    ServiceStartEffect.request(.normal, source: .elsewhere, supervisorStopped: true, actions: a.actions)
    ServiceStartEffect.request(.normal, source: .elsewhere, supervisorStopped: false, actions: a.actions)
    #expect(a.log == ["start", "retry"])
  }

  /// Każdy skutek wykonuje dokładnie swoją akcję.
  @Test func wykonanieSkutku() {
    let cases: [(ServiceStartEffect, [String])] = [(.allowByGesture, ["gesture"]), (.showGetStarted, ["getStarted"]),
                                                   (.startSupervisor, ["start"]), (.retrySupervisor, ["retry"]), (.none, [])]
    for (e, want) in cases {
      let a = Acts()
      e.run(a.actions)
      #expect(a.log == want, "\(e)")
    }
  }
}

/// Start aplikacji jak w `AppDelegate`: okna i koniec kopii.
private struct Run {
  var w: FirstLaunchWindow
  var windows = 0
  var quit = false
  init(accepted: Bool) { w = FirstLaunchWindow(mode: .readyApp, accepted: accepted) }
  mutating func run(_ fx: [FirstLaunchWindow.Effect]) {
    for e in fx {
      switch e {
      case .showGetStarted: windows += 1; w.shown()
      case .refresh: break
      case .quitCopy: quit = true
      }
    }
  }
}

@Suite struct PierwszeOknoWyborTests {
  /// Start, w którym usługa nie może ruszyć bez wyboru człowieka (wybór wobec budowy ze źródeł, „keep the source
  /// build”), SAM otwiera okno z wyborem: po migawce okno stoi (krok 1 z „Choose” / „Change”) albo — gdy człowiek
  /// zamknął je w trakcie sprawdzania — kopia się kończy. Nigdy nie kończy się bez okna z działającą kopią.
  @Test func startZWyboremZawszeZOknem() {
    for accepted in [false, true] {
      for st in [ReadyAppStart.chooseFirst, .keepSource] {
        var r = Run(accepted: accepted)
        r.run(r.w.launched())
        r.run(r.w.probeDone(st, setUpOpen: false))
        #expect(r.windows >= 1 && r.w.open && !r.quit, "\(accepted) \(st): okno wyboru nie otworzyło się samo")
        // Okno pokazuje wybór w kroku 1.
        let row = FirstLaunchList.make(FirstLaunchFacts(service: FirstLaunchService.make(start: st, supervisor: nil),
                                                        hub: HubFacts())).steps[0]
        #expect(row.button?.action == .chooseSource, "\(st)")
        // Zamknięcie tego okna kończy kopię (regresja: kopia bez usługi trzymałaby blokadę jednej instancji).
        r.run(r.w.closed(start: st, choosing: false, setUpOpen: false))
        #expect(r.quit, "\(accepted) \(st): zamknięcie nie zakończyło kopii")

        // Okno zamknięte w trakcie sprawdzania: koniec kopii, nie cicha kopia bez okna.
        var c = Run(accepted: accepted)
        c.run(c.w.launched())
        if c.windows > 0 { c.run(c.w.closed(start: .normal, choosing: false, setUpOpen: false)) }
        c.run(c.w.probeDone(st, setUpOpen: false))
        #expect(c.w.open || c.quit, "\(accepted) \(st): start bez okna i bez końca kopii")
      }
    }
  }
}

private func hub(claude: Bool) -> HubFacts {
  HubFacts(daemonRunning: true, hooks: .missing, claude: claude, onboarding: OnboardingStatus(claudeAvailable: claude),
           tailscale: TailscaleState.none, obsidianFound: false)
}

@Suite struct PierwszeOknoWymaganieClaudeTests {
  /// Codex bez Claude Code: pod nagłówkiem nie ma zdania o płatnym planie Claude jako wymaganiu.
  @Test func codexBezClaudeCodeBezWymagania() {
    let l = FirstLaunchList.make(FirstLaunchFacts(service: .running, hub: hub(claude: false), claudeMissing: true, codex: true))
    #expect(l.requirement == HubCopy.claudeMissingCodex)
    #expect(!(l.requirement ?? "").contains("paid"))
    #expect(l.steps.allSatisfy { !$0.text.contains("paid") })
    // Bez Claude Code i bez Codexa wymaganie zostaje.
    let none = FirstLaunchList.make(FirstLaunchFacts(service: .running, hub: hub(claude: false), claudeMissing: true))
    #expect(none.requirement == HubCopy.claudeRequired)
  }

  /// Przed odpowiedzią pomocnika brak na dysku to „nie wiadomo”: żadnego wymagania, zanim pomocnik potwierdzi brak.
  @Test func wymaganieDopieroPoPomocniku() {
    #expect(FirstLaunchFacts.claudeMissing(helper: nil, onDisk: false) == nil)
    #expect(FirstLaunchFacts.claudeMissing(helper: nil, onDisk: nil) == nil)
    #expect(FirstLaunchFacts.claudeMissing(helper: nil, onDisk: true) == false)
    #expect(FirstLaunchFacts.claudeMissing(helper: false, onDisk: true) == true)
    #expect(FirstLaunchFacts.claudeMissing(helper: true, onDisk: false) == false)
    let before = FirstLaunchList.make(FirstLaunchFacts(service: .waitsForStart, hub: hub(claude: false),
                                                       claudeMissing: FirstLaunchFacts.claudeMissing(helper: nil, onDisk: false)))
    #expect(before.requirement == nil)
  }
}

@Suite struct PierwszeOknoInstalacjaClaudeTests {
  private func install() -> ConnectFlow {
    var f = ConnectFlow(hasNotch: true, codexFound: false)
    _ = f.handle(.start)
    _ = f.handle(.daemon(running: true))
    _ = f.handle(.claude(.missing))
    return f
  }

  /// Nieudane otwarcie Terminala: polecenie widoczne, komunikat o porażce, bez zdania „A Terminal window opens…”.
  @Test func terminalNieudany() {
    var f = install()
    let before = ConnectScreen.make(f, serviceWaits: false, serviceFailure: nil)
    #expect(before.commandHidden && before.note == ConnectCopy.installTerminal && before.message == nil)
    #expect(f.handle(.installClaude).contains { if case .openTerminal = $0 { return true }; return false })
    _ = f.handle(.terminal(opened: false, line: FirstSession.installLine))
    let s = ConnectScreen.make(f, serviceWaits: false, serviceFailure: nil)
    #expect(!s.commandHidden && s.command == FirstSession.installLine)
    #expect(s.message?.tone == .bad && s.message?.bold == ConnectCopy.terminalFailedBold)
    #expect(s.note == nil)
    let all = [s.title, s.lead, s.note ?? "", s.message?.text ?? ""] + s.rows.map(\.subtitle)
    #expect(!all.contains { $0.contains("Terminal window opens") })
    // Udane otwarcie: zdanie o oczekiwaniu, polecenie dalej pod „Show command”.
    var ok = install()
    _ = ok.handle(.terminal(opened: true, line: FirstSession.installLine))
    let o = ConnectScreen.make(ok, serviceWaits: false, serviceFailure: nil)
    #expect(o.commandHidden && o.message?.bold == ConnectCopy.terminalOpenBold)
  }
}

@Suite struct PierwszeOknoConnectPrzedStartemTests {
  /// Connect przed krokiem 1 prowadzi do listy „Get started” (krok „Start modularOS”), nie do okna Repair; przycisk
  /// niczego nie uruchamia i nie zapisuje decyzji o hookach.
  @Test func powrotDoListy() {
    var f = ConnectFlow(hasNotch: true, codexFound: false)
    _ = f.handle(.start)
    _ = f.handle(.daemon(running: false))
    _ = f.handle(.claude(.found(version: "2.1.330", minOk: true)))
    let s = ConnectScreen.make(f, serviceWaits: true, serviceFailure: nil)
    #expect(s.secondary == ConnectButton(ConnectCopy.backToStart, .backToStart))
    let events = [s.primary?.event, s.secondary?.event].compactMap { $0 } + s.links.compactMap(\.event)
    #expect(!events.contains(.openSetup))
    #expect(f.handle(.backToStart) == [.showList])
    // Po powrocie zamknięcie okna dalej liczy się jak przed decyzją (nic nie zostało zapisane po drodze).
    #expect(f.handle(.closed) == [.setHooksSkipped(true), .markConnectDone, .recheckHooks])
    // Z Codexem bez Claude Code drugi przycisk jest zajęty: powrót jako odnośnik.
    var c = ConnectFlow(hasNotch: true, codexFound: true)
    _ = c.handle(.start)
    _ = c.handle(.daemon(running: false))
    _ = c.handle(.claude(.missing))
    let cs = ConnectScreen.make(c, serviceWaits: true, serviceFailure: nil)
    #expect(cs.links.first == ConnectLink(ConnectCopy.backToStart, .backToStart))
  }
}
