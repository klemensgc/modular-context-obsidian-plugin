// Automat kreatora „Set up this Mac” (WP-ENABLER §6, S2/S2a; wzór: `OnboardingFlow` — wejście → zmiana stanu +
// lista efektów, bez AppKit, procesów i zegara). Okno wykonuje efekty: wywołania silnika (`SetupEngineClient`),
// anulowanie, otwarcie Terminala z plikiem `.command` (`TerminalHandoff`), naprawy po stronie aplikacji
// (`retryDaemon`, karta hooków, wskazówka w Obsidianie, panel pełnego dostępu do dysku) i ruchy człowieka.
//
//   bezczynny → sprawdzam (`check --phase all`) → gotowy | wszystko gotowe
//   gotowy → krok w toku (`fix <id>`; przy „Show me first” albo `needs: admin` najpierw `--dry-run` → podgląd → Run)
//   krok w toku → gotowy (0) | czekam na człowieka (10: Terminal, przeglądarka, okno systemowe) |
//                 uwaga (11 zgoda, 12 zależność, 20 polecenie, 21 wykrycie, 30 anulowane, 40 limit czasu) |
//                 błąd (13 konto bez administratora, 14 Mac niewspierany, 1/2/inne, rozjazd kontraktu)
//
// „Fix everything” to kolejka: kolejny wiersz z `SetupChecklist.nextStep`; krok w Terminalu, krok aplikacji i ruch
// człowieka zatrzymują ją („Your turn”), a po powrocie (koniec w Terminalu, zielona sonda, „Check again”)
// kolejka rusza dalej. Każdy błąd zatrzymuje kolejkę. Przy „Show me first” kolejka też najpierw pokazuje plan
// każdego kroku (`--dry-run` → podgląd) i czeka na „Run” (§6: „każdy Fix pokazuje najpierw plan”); po „Run” i sukcesie
// rusza dalej, a „Stop” na podglądzie ją kończy. Kroki z hasłem i tak biegną w Terminalu, z planem przed otwarciem.
//
// Wznowienie po restarcie: `start` zawsze zaczyna od nowego `check` — stan wierszy nigdy nie pochodzi z pamięci,
// a każdy krok jest idempotentny, więc nic nie jest „w połowie”. Wynik o nieaktualnym `token` jest pomijany.
import Foundation

/// Na co czeka wiersz.
public enum SetupHumanWait: Equatable, Sendable {
  /// Kolejka doszła do kroku w Terminalu — przycisk „Open Terminal” (nic jeszcze nie otwarto).
  case yourTurn
  /// Krok przekazany do Terminala; postęp z pliku zdarzeń.
  case terminal
  /// Silnik czeka na człowieka (kod 10 bez Terminala: okno Apple, zaproszenie GitHub, przeglądarka).
  case human(SetupWaitFor, hint: String)
  /// Naprawia aplikacja (`fixer: app`) albo człowiek w aplikacji (`fixer: human`).
  case app
}

/// Komunikat pod wierszem, po którym można spróbować ponownie.
public enum SetupAttention: Equatable, Sendable {
  case needsConsent([String])
  case needsDeps([SetupStepID])
  case commandFailed(code: Int)
  case verifyFailed
  case cancelled
  case timedOut
}

/// Błąd, przy którym lista nie ma sensu (okno pokazuje jedno zdanie i „Check again”).
public enum SetupSessionFailure: Equatable, Sendable {
  case notAdmin
  case unsupportedMac
  case engine(exit: Int32)
  case contract(SetupContractError)
  case process(StreamingProcessFailure)
  case badInvocation
}

public enum SetupSessionPhase: Equatable, Sendable {
  case idle
  case checking
  case ready
  case running(SetupStepID, dryRun: Bool)
  /// Plan kroku pokazany (`--dry-run` skończony), czeka na „Run”.
  case preview(SetupStepID)
  case waiting(SetupStepID, SetupHumanWait)
  case attention(SetupStepID, SetupAttention)
  /// Werdykt „Everything is ready”.
  case done
  case failed(SetupSessionFailure)
}

public enum SetupSessionInput: Equatable, Sendable {
  /// Otwarcie okna albo powrót po restarcie.
  case start
  case consents(Set<SetupConsentID>)
  case showMeFirst(Bool)
  case fix(SetupStepID)
  /// „Run” po podglądzie.
  case run(SetupStepID)
  case fixEverything
  case stop
  /// „Check again” (także po ruchu człowieka).
  case recheck
  case engineEvent(token: Int, SetupEvent)
  case engineFinished(token: Int, SetupEngineOutcome)
  /// Wiersz z pliku zdarzeń kroku w Terminalu.
  case terminalEvent(SetupEvent)
  /// Sonda aplikacji dla wiersza `fixer: app` (nil = zdejmij nakładkę).
  case appProbe(SetupStepID, SetupAppProbe?)
}

public enum SetupSessionEffect: Equatable, Sendable {
  case invoke(token: Int, SetupInvocation)
  case cancel(token: Int)
  /// Zapisz `.command` (`TerminalHandoff.plan`), utwórz pusty plik zdarzeń, `open -a Terminal`, czytaj zdarzenia.
  case openTerminal(SetupStepID)
  /// `daemon` → `retryDaemon`; `hooks` → karta hooków; `plugin-on` → ekran S4; `fda` → panel Ustawień.
  case appFix(SetupStepID)
  /// `gmail`, `calendar` — instrukcja połączenia konektora w Claude.
  case human(SetupStepID)
}

/// Podgląd „What I'm running” jednego kroku (S2a).
public struct SetupLiveStep: Equatable, Sendable {
  public static let maxLines = 500

  public var id: SetupStepID
  public var dryRun: Bool
  public var commands: [SetupCmdEvent] = []
  /// Ostatnie `maxLines` wierszy wyjścia (po redakcji silnika).
  public var lines: [SetupOutEvent] = []
  public var droppedLines = 0
  public var wait: SetupWaitEvent?
  public var done: SetupDoneEvent?
  /// Polecenia z planu (`cmd` z `dry: true`) sprzed przekazania do Terminala — szuflada pokazuje je, zanim plik
  /// zdarzeń z Terminala przyniesie własne.
  public var planned: [SetupCmdEvent] = []

  public init(id: SetupStepID, dryRun: Bool) {
    self.id = id
    self.dryRun = dryRun
  }

  mutating func apply(_ e: SetupEvent) {
    switch e {
    case let .cmd(c) where c.id == id.rawValue: commands.append(c)
    case let .out(o) where o.id == id.rawValue:
      lines.append(o)
      if lines.count > SetupLiveStep.maxLines {
        lines.removeFirst(lines.count - SetupLiveStep.maxLines)
        droppedLines += 1
      }
    case let .wait(w) where w.id == id.rawValue: wait = w
    case let .done(d) where d.id == id.rawValue: done = d
    default: return
    }
  }
}

/// Zakres automatu: cały silnik (Terminal, testy E2) albo okno aplikacji (WP-ENABLER etap 2, K-9).
public enum SetupSessionScope: Equatable, Sendable {
  /// Wszystkie widoczne wiersze w werdykcie i w kolejce (zachowanie z etapu 1).
  case engine
  /// Okno „Set Up This Mac”: werdykt z fazy `app` oraz `claude` i `claude-login`; kolejka tylko po nich i nigdy
  /// `repo`, `app`, `gh-login` (D-6: aplikacja nie podmienia samej siebie); `repo` i `app` bez przycisku.
  case appWindow

  public func inVerdict(_ id: SetupStepID) -> Bool { self == .engine || SetupAppScope.inVerdict(id) }

  public func queues(_ id: SetupStepID) -> Bool {
    self == .engine || (SetupAppScope.inVerdict(id) && !SetupAppScope.neverQueued.contains(id))
  }

  public func hasButton(_ id: SetupStepID) -> Bool { self == .engine || !SetupAppScope.noButton.contains(id) }
}

public struct SetupSession: Equatable, Sendable {
  public private(set) var phase: SetupSessionPhase = .idle
  public private(set) var scope: SetupSessionScope = .engine
  public private(set) var checklist = SetupChecklist()
  public private(set) var consents: Set<SetupConsentID> = []
  public private(set) var showMeFirst = false
  /// Podgląd bieżącego albo ostatniego kroku.
  public private(set) var live: SetupLiveStep?
  /// „Fix everything” trwa (także wstrzymane na „Your turn”).
  public private(set) var queueActive = false
  public private(set) var attempted: Set<SetupStepID> = []

  private var token = 0
  private var pending: Pending?
  private var previewed: Set<SetupStepID> = []
  /// Krok w Terminalu, dla którego najpierw pokazujemy plan (zamiast od razu otwierać Terminal).
  private var previewBeforeTerminal: SetupStepID?

  private enum Pending: Equatable, Sendable {
    case check
    case fix(SetupStepID, dryRun: Bool)
  }

  public init(consents: Set<SetupConsentID> = [], showMeFirst: Bool = false, scope: SetupSessionScope = .engine) {
    self.consents = consents
    self.showMeFirst = showMeFirst
    self.scope = scope
  }

  /// Bieżący `token` wywołania (nil = nic nie biegnie z aplikacji).
  public var runningToken: Int? { pending == nil ? nil : token }

  public var verdict: SetupVerdict { checklist.verdict(consents: consents, include: scope.inVerdict) }

  /// Ostatni krok przekazany do Terminala (nil = żaden). Okno wie z tego, który plik zdarzeń czytać.
  public var terminalStep: SetupStepID? {
    if case let .waiting(id, .terminal) = phase { return id }
    return nil
  }

  // MARK: - wejście

  public mutating func handle(_ input: SetupSessionInput) -> [SetupSessionEffect] {
    switch input {
    case .start:
      queueActive = false
      attempted = []
      return beginCheck()
    case .recheck:
      return beginCheck()
    case let .consents(c):
      consents = c
      return []
    case let .showMeFirst(on):
      showMeFirst = on
      return []
    case let .fix(id):
      return fix(id, fromQueue: false)
    case let .run(id):
      guard case .preview(id) = phase, pending == nil else { return [] }
      if checklist.row(id)?.run == .terminal { return handOff(id) }
      return startFix(id, dryRun: false)
    case .fixEverything:
      guard pending == nil else { return [] }
      queueActive = true
      attempted = []
      return advanceQueue()
    case .stop:
      queueActive = false
      if pending != nil { return [.cancel(token: token)] }
      // Stop przy kroku w Terminalu: Terminal mógł już coś zrobić (albo dalej robi), więc lista nie zostaje na starym
      // stanie — nowy `check`.
      if case .waiting(_, .terminal) = phase { return beginCheck() }
      switch phase {
      case .waiting, .preview: phase = verdictPhase()
      default: break
      }
      return []
    case let .engineEvent(t, e):
      guard t == token, pending != nil else { return [] }
      checklist.apply(e)
      live?.apply(e)
      return []
    case let .engineFinished(t, outcome):
      guard t == token, let p = pending else { return [] }
      pending = nil
      switch p {
      case .check: return checkFinished(outcome)
      case let .fix(id, dry): return fixFinished(id, dryRun: dry, outcome)
      }
    case let .terminalEvent(e):
      guard case let .waiting(id, .terminal) = phase else { return [] }
      checklist.apply(e)
      live?.apply(e)
      guard case let .end(end) = e else { return [] }
      return terminalFinished(id, end)
    case let .appProbe(id, probe):
      checklist.overlay(id, probe)
      guard case .waiting(id, .app) = phase, probe?.state == .ok else { return [] }
      phase = verdictPhase()
      return queueActive ? advanceQueue() : []
    }
  }

  // MARK: - wnętrze

  private mutating func next() -> Int {
    token += 1
    return token
  }

  private mutating func beginCheck() -> [SetupSessionEffect] {
    var fx: [SetupSessionEffect] = []
    if pending != nil { fx.append(.cancel(token: token)) }
    let t = next()
    pending = .check
    phase = .checking
    return fx + [.invoke(token: t, .check(.all, only: []))]
  }

  private func verdictPhase() -> SetupSessionPhase {
    verdict == .ready ? .done : .ready
  }

  private func needsPreview(_ id: SetupStepID) -> Bool {
    guard !previewed.contains(id) else { return false }
    return showMeFirst || (checklist.row(id)?.needsAdmin ?? false)
  }

  private mutating func fix(_ id: SetupStepID, fromQueue: Bool) -> [SetupSessionEffect] {
    guard pending == nil else { return [] }
    // D-6: w oknie aplikacji `repo` i `app` nie mają przycisku (aktualizacja = ta sama linia w Terminalu).
    guard scope.hasButton(id) else { return [] }
    // Kliknięcie „Open Terminal” na „Your turn” kolejki nie kończy kolejki; każde inne ręczne „Fix” — tak.
    if !fromQueue, phase != .waiting(id, .yourTurn) { queueActive = false }
    switch checklist.fixability(id, consents: consents) {
    case let .failure(why):
      queueActive = false
      switch why {
      case let .consent(c): phase = .attention(id, .needsConsent(c))
      case let .deps(d): phase = .attention(id, .needsDeps(d))
      case .nothingToDo, .notFixable: phase = verdictPhase()
      }
      return []
    case let .success(action):
      switch action {
      case .engine:
        // Także z kolejki: „Fix everything” nie jest zgodą na pominięcie planu, gdy włączone jest „Show me first”.
        if needsPreview(id) { return startFix(id, dryRun: true) }
        return startFix(id, dryRun: false)
      case .terminal:
        // Bez terminala silnik i tak niczego nie uruchamia (kod 10, `cmd` z `dry: true`), więc to jedno wywołanie
        // jest zarazem planem: przy „Show me first” albo `needs: admin` pokazujemy go i czekamy na „Run”.
        previewBeforeTerminal = needsPreview(id) ? id : nil
        return startFix(id, dryRun: false)
      case .app:
        phase = .waiting(id, .app)
        return [.appFix(id)]
      case .human:
        phase = .waiting(id, .human(.browser, hint: ""))
        return [.human(id)]
      }
    }
  }

  private mutating func startFix(_ id: SetupStepID, dryRun: Bool) -> [SetupSessionEffect] {
    guard pending == nil else { return [] }
    let t = next()
    pending = .fix(id, dryRun: dryRun)
    phase = .running(id, dryRun: dryRun)
    live = SetupLiveStep(id: id, dryRun: dryRun)
    if !dryRun { previewed.remove(id) }
    return [.invoke(token: t, .fix([id], dryRun: dryRun))]
  }

  private mutating func advanceQueue() -> [SetupSessionEffect] {
    guard queueActive, pending == nil else { return [] }
    guard let action = checklist.nextStep(consents: consents, skipping: attempted, include: scope.queues) else {
      queueActive = false
      phase = verdictPhase()
      return []
    }
    switch action {
    case let .engine(id):
      attempted.insert(id)
      return fix(id, fromQueue: true)
    case let .terminal(id):
      attempted.insert(id)
      phase = .waiting(id, .yourTurn)
      return []
    case let .app(id), let .human(id):
      attempted.insert(id)
      return fix(id, fromQueue: true)
    }
  }

  private mutating func checkFinished(_ outcome: SetupEngineOutcome) -> [SetupSessionEffect] {
    switch outcome {
    case let .finished(end):
      switch SetupExitCode(rawValue: end.exit) {
      case .ok?, .actionNeeded?:
        phase = verdictPhase()
        return queueActive ? advanceQueue() : []
      case .notAdmin?: phase = .failed(.notAdmin)
      case .unsupportedMac?: phase = .failed(.unsupportedMac)
      default: phase = .failed(.engine(exit: end.exit))
      }
    case let .contract(c): phase = .failed(.contract(c))
    case let .process(f): phase = .failed(.process(f))
    case .invalid, .plain: phase = .failed(.badInvocation)
    }
    queueActive = false
    return []
  }

  private mutating func fixFinished(_ id: SetupStepID, dryRun: Bool, _ outcome: SetupEngineOutcome) -> [SetupSessionEffect] {
    switch outcome {
    case let .finished(end):
      return exitCode(id, dryRun: dryRun, end.exit)
    case let .process(f):
      queueActive = false
      switch f {
      case .cancelled: phase = .attention(id, .cancelled)
      case .timedOut: phase = .attention(id, .timedOut)
      default: phase = .failed(.process(f))
      }
    case let .contract(c):
      queueActive = false
      phase = .failed(.contract(c))
    case .invalid, .plain:
      queueActive = false
      phase = .failed(.badInvocation)
    }
    return []
  }

  /// Wspólne dla wyniku procesu i wiersza `end` z pliku zdarzeń Terminala.
  private mutating func exitCode(_ id: SetupStepID, dryRun: Bool, _ code: Int32) -> [SetupSessionEffect] {
    guard let c = SetupExitCode(rawValue: code) else {
      queueActive = false
      phase = .failed(.engine(exit: code))
      return []
    }
    switch c {
    case .ok:
      if dryRun {
        previewed.insert(id)
        phase = .preview(id)
        return []
      }
      phase = verdictPhase()
      return queueActive ? advanceQueue() : []
    case .waitingForHuman:
      if live?.done?.reason == .terminal {
        if previewBeforeTerminal == id {
          previewBeforeTerminal = nil
          previewed.insert(id)
          phase = .preview(id)
          return []
        }
        return handOff(id)
      }
      let w = live?.wait
      phase = .waiting(id, .human(w?.waitFor ?? .click, hint: w?.hint ?? ""))
      return []
    case .noConsent:
      queueActive = false
      phase = .attention(id, .needsConsent(checklist.missingConsents(id, consents: consents)))
    case .depsUnmet:
      queueActive = false
      phase = .attention(id, .needsDeps(checklist.unmetDeps(id)))
    case .fixFailed:
      queueActive = false
      phase = .attention(id, .commandFailed(code: live?.done?.code ?? Int(code)))
    case .verifyFailed:
      queueActive = false
      phase = .attention(id, .verifyFailed)
    case .cancelled:
      queueActive = false
      phase = .attention(id, .cancelled)
    case .timeout:
      queueActive = false
      phase = .attention(id, .timedOut)
    case .notAdmin:
      queueActive = false
      phase = .failed(.notAdmin)
    case .unsupportedMac:
      queueActive = false
      phase = .failed(.unsupportedMac)
    case .actionNeeded, .internalError, .usage, .targetNotEmpty:
      queueActive = false
      phase = .failed(.engine(exit: code))
    }
    return []
  }

  /// Przekazanie kroku do Terminala: nowy podgląd (wiersze przyjdą z pliku zdarzeń) i efekt dla okna.
  private mutating func handOff(_ id: SetupStepID) -> [SetupSessionEffect] {
    previewBeforeTerminal = nil
    previewed.remove(id)
    let planned = live?.id == id ? (live?.commands ?? []) : []
    live = SetupLiveStep(id: id, dryRun: false)
    live?.planned = planned
    phase = .waiting(id, .terminal)
    return [.openTerminal(id)]
  }

  /// Koniec kroku w Terminalu (wiersz `end` z pliku zdarzeń): wynik jak z procesu, a po sukcesie pełny `check`,
  /// bo krok w Terminalu mógł zmienić też inne wiersze (np. `brew` → `brew-path`).
  private mutating func terminalFinished(_ id: SetupStepID, _ end: SetupEndEvent) -> [SetupSessionEffect] {
    if end.exit == SetupExitCode.waitingForHuman.rawValue, live?.done?.reason == .terminal {
      // Silnik w Terminalu nie widział terminala (nie powinno się zdarzyć) — nie otwieramy drugiego okna w pętli.
      queueActive = false
      phase = .failed(.engine(exit: end.exit))
      return []
    }
    guard end.exit == SetupExitCode.ok.rawValue else { return exitCode(id, dryRun: false, end.exit) }
    // Kolejka (jeśli trwa) ruszy po `check`.
    return beginCheck()
  }
}
