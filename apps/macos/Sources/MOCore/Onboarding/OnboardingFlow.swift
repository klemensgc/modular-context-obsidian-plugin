// Onboarding modularOS v2 (WP-ONBOARDING2 §5, D9; wcześniej DT-16, K0-88, K0-86, K0-16, K0-15a;
// artboardy Onb): 10 ekranów — powitanie, 3 kroki konfiguracji (logika bez zmian
// względem v1) i 6 ekranów przewodnika z żywą miniaturą widgetu (scenariusz: `GuideDemo`).
//
//    1 welcome      przewodnik: co to jest i gdzie mieszka (full: „Set it up →” / „Later”; guide: „Next →” / „Skip tour”)
//    2 permissions  „A few permissions”: wiersze zgód, kolejny wygaszony do nadania poprzedniego; Mikrofon
//                   zawsze, Rozpoznawanie mowy tylko dla silników SF, Dostępność, Monitorowanie wejścia tylko z modułem;
//                   odmowa mikrofonu → „Continue without voice” (ekran 3 pominięty)
//    3 microphone   „Say something”: test mikrofonu z falą; cisza > 5 s → wskazówki; „I can hear myself” / „Skip”
//    4 hooks        „Connect Claude Code”: wykrycie `claude` (brak → `blocked(.needsClaude)` z poleceniem instalacji,
//                   ponowne sprawdzenie co 3 s) → `hooks status` → podgląd `install --dry-run` → zapis z `--expect`;
//                   `changed-since-preview` → jeden ponowny podgląd; odmowa z `error.hint` → `needsAction(.runHint)`;
//                   cofnięcie = `uninstall` podgląd → zapis; po zapisie, gdy sesje działały → „Hooks are in” (ONB3)
//    5 sources … 10 finish   przewodnik (bez logiki: stan `.ok`, „Next →”, „Skip tour”; `finish`: „Done”)
//
// Tryby (`OnboardingMode`): `full` = 10 ekranów, `guide` = 7 ekranów przewodnika (kto przeszedł v1, widzi raz sam
// przewodnik; „Show Guide” z menu i z Ustawień). Wersjonowanie (§5.2): `completedVersion` 0 → full, 1 → guide, ≥ 2 → nic;
// `setupDone` (≥ 1) pozwala pokazać widget już w trakcie przewodnika. Bieżący ekran żyje pod `onboarding.step2`
// (String); stary `onboarding.step` (Int 1…4) jest czytany tylko bez nowego klucza i przy `completedVersion == 0`.
// Przewodnik otwarty z menu (`persistent == false`) nie zapisuje ani ekranu, ani wersji.
//
// Automat bez AppKit, procesów i zegara: zdarzenie → zmiana stanu + lista efektów (`OnboardingEffect`), które
// wykonuje okno onboardingu (DT-17/DT-18): prośby o zgody, głębokie łącza, restart, start/stop testu mikrofonu,
// sprawdzenie `claude` (z opóźnieniem), wywołania `DaemonCLI.hooks(_:)` i ich wynik z powrotem jako `hooksResult`.
// Wynik niepasujący do oczekiwanego wywołania jest pomijany (stary, spóźniony). Każde wejście w krok jest
// idempotentne: kroki 1–2 nic nie zapisują, krok 3 zaczyna od `hooks status` (aktualne → „Already connected” bez zapisu).
//
// Wznowienie po restarcie wymuszonym przez macOS (Monitorowanie wejścia: „Quit & Reopen”): bieżący ekran, zgody,
// o które już pytano (Dostępność nie odróżnia odmowy od braku pytania), i „bez głosu” żyją w `FlagStorage`
// (`UserDefaults` w aplikacji; klucze `onboarding.*`, poza `Flags.Key`). Zakończenie zapisuje
// `onboarding.completedVersion = currentVersion`; `needsOnboarding` decyduje, czy pokazać okno przy starcie.
// Teksty interfejsu należą do okna (DT-17/DT-18, `L10n`, po angielsku) — tu tylko stan i dane z demona. Bez logu.
import Foundation

/// Ekran onboardingu v2 (`rawValue` = identyfikator w magazynie i w logu; kolejność = `allCases`).
public enum OnboardingStep: String, CaseIterable, Comparable, Sendable {
  case welcome
  case permissions
  case microphone
  case hooks
  case sources
  case card
  case notify
  case focus
  case glauka
  case finish

  /// Pozycja w pełnej sekwencji (0…9).
  public var order: Int { OnboardingStep.allCases.firstIndex(of: self) ?? 0 }

  public static func < (a: OnboardingStep, b: OnboardingStep) -> Bool { a.order < b.order }

  /// Ekran przewodnika (bez logiki konfiguracji; pokazywany także w trybie `guide`).
  public var isGuide: Bool {
    switch self {
    case .permissions, .microphone, .hooks: return false
    default: return true
    }
  }

  /// Krok v1 zapisany jako liczba (`onboarding.step`): 1…3 = te same kroki, 4 („widget”) → `sources`.
  public static func legacy(_ n: Int) -> OnboardingStep? {
    switch n {
    case 1: return .permissions
    case 2: return .microphone
    case 3: return .hooks
    case 4: return .sources
    default: return nil
    }
  }
}

/// Pełny onboarding (powitanie + konfiguracja + przewodnik) albo sam przewodnik.
public enum OnboardingMode: String, Equatable, Sendable {
  case full
  case guide
}

/// Zgoda w kroku 1 (kolejność wierszy = kolejność na artboardzie `Onb-1`).
public enum OnboardingPermission: String, CaseIterable, Sendable {
  case microphone
  case speechRecognition
  case accessibility
  case inputMonitoring

  /// Po nadaniu trzeba uruchomić aplikację ponownie (H-D3-04: przejęcie HID).
  public var relaunchAfterGrant: Bool { self == .inputMonitoring }
}

/// Stan zgody z `Permissions.status` (cel aplikacji mapuje swój `PermissionStatus`).
public enum OnboardingPermissionStatus: String, Equatable, Sendable {
  case allowed
  case denied
  case notDetermined
  case restricted
  /// API mówi tylko tak/nie (Dostępność) — o odmowie przesądza to, czy już pytaliśmy.
  case notAllowed
}

/// Dlaczego wiersz zgody jest pominięty.
public enum PermissionSkipReason: Equatable, Sendable {
  /// Monitorowanie wejścia bez modułu („No module connected, so we skip it.”).
  case noModule
  /// Rozpoznawanie mowy przy silniku, który go nie wymaga (dyktowanie macOS 26, whisper).
  case notNeeded
  /// „Continue without voice” po odmowie mikrofonu.
  case voiceDeclined
}

/// Wiersz zgody: nadana, aktywna („Allow” albo „Open Settings”), wygaszona albo pominięta.
public enum PermissionRowState: Equatable, Sendable {
  case allowed
  /// Prośba systemowa jeszcze nie padła — przycisk „Allow”.
  case ask
  /// Odmowa (albo prośba bez skutku) — „Open Settings” (głębokie łącze).
  case openSettings
  /// Wygaszony do nadania poprzedniego wiersza.
  case locked
  case skipped(PermissionSkipReason)
}

public struct PermissionRow: Equatable, Sendable {
  public let permission: OnboardingPermission
  public let state: PermissionRowState

  public init(permission: OnboardingPermission, state: PermissionRowState) {
    self.permission = permission
    self.state = state
  }
}

/// Test mikrofonu (krok 2).
public enum MicTestState: Equatable, Sendable {
  case idle
  /// Nasłuch; `heard` = poziom przekroczył próg co najmniej raz.
  case listening(heard: Bool)
  /// Cisza dłużej niż `silenceMs` albo „Nothing moves” — wskazówki (`Onb-2-cisza`).
  case silent
  case confirmed
  case skipped
}

/// Czy na tym Macu jest Claude Code (`/api/health` → `claude`, D5 v2 §2.6).
public enum OnboardingClaude: Equatable, Sendable {
  case found(version: String?, minOk: Bool?)
  case missing
  /// Demon nie odpowiada albo jeszcze szuka (`claude` = null do końca pierwszego wyszukiwania, K0-15e).
  case unknown

  /// `GET /api/health` → stan; nil (brak odpowiedzi) i `claude: null` → `unknown`, `claude.path: null` → `missing`.
  public static func from(health: APIHealth?) -> OnboardingClaude {
    guard let c = health?.claude else { return .unknown }
    guard let path = c.path, !path.isEmpty else { return .missing }
    return .found(version: c.version, minOk: c.minOk)
  }

  /// Wersja starsza niż `MIN_CLAUDE` — ostrzeżenie „claude update” (nie blokada, D3 v2 §5.2).
  public var tooOld: Bool { if case let .found(_, minOk) = self { return minOk == false }; return false }
}

/// Co użytkownik ma zrobić w bieżącym kroku.
public enum OnboardingAction: Equatable, Sendable {
  case allow(OnboardingPermission)
  case openSettings(OnboardingPermission)
  /// „I can hear myself” (krok 2).
  case confirmMic
  /// „Install hooks” + „Show changes” (diff z podglądu).
  case installHooks(summary: String, diff: String)
  /// Odmowa z `error.hint` (`legacy-other-file`, `duplicate-set`): przycisk wykonuje argv `hint` (najpierw podgląd).
  case runHint([String], message: String?)
  /// Podgląd `hint` gotowy — potwierdzenie zapisu.
  case confirmHint(summary: String, diff: String)
  /// Podgląd cofnięcia (`uninstall --dry-run`) gotowy — potwierdzenie.
  case confirmUndo(summary: String, diff: String)
  /// „Hooks are in”: sesje uruchomione przed hookami trzeba zrestartować (`Onb-3-restart`).
  case restartSessions(count: Int)
}

public enum OnboardingBlock: Equatable, Sendable {
  /// Brak Claude Code: polecenie instalacji do skopiowania; sprawdzenie co 3 s (`Onb-3-brak`).
  case needsClaude(hint: String)
  /// Demon nie odpowiada — nie da się ustalić, czy `claude` jest (D3 v2 §5.1: odesłanie do Stanu).
  case daemonDown
}

public enum OnboardingFailure: Equatable, Sendable {
  /// Dokument `hooks` z odmową bez `hint` albo błędem (`error.code`, zdanie dla człowieka).
  case hooks(code: String?, message: String?)
  /// CLI nie dało dokumentu (start, limit, kontrakt).
  case cli(DaemonCLIFailure)
  /// `changed-since-preview` także po ponownym podglądzie.
  case changedTwice
}

/// Stan kroku (D3 v2 §5.1 + `locked`).
public enum OnboardingStepState: Equatable, Sendable {
  /// Krok dalej niż bieżący.
  case locked
  case checking
  case ok
  case needsAction(OnboardingAction)
  case working
  case failed(OnboardingFailure)
  case skipped
  case blocked(OnboardingBlock)
}

/// Zdarzenie z okna onboardingu albo z usług aplikacji.
public enum OnboardingEvent: Equatable, Sendable {
  /// Okno pokazane (także po restarcie aplikacji) — efekty wejścia w bieżący krok.
  case start
  /// Odczyt zgód bez monitu (co 1 s w kroku 1, D3 v2 §5.2).
  case permissions([OnboardingPermission: OnboardingPermissionStatus])
  /// Przycisk w wierszu zgody.
  case allow(OnboardingPermission)
  /// „Continue without voice” (odmowa mikrofonu).
  case continueWithoutVoice
  /// Poziom z mikrofonu 0…1 i czas w ms (zegar wołającego, monotoniczny).
  case micLevel(Double, atMs: Int)
  /// „I can hear myself”.
  case micHeard
  /// „Nothing moves”.
  case micNothing
  /// „Skip, set up voice later”.
  case micSkip
  case daemon(running: Bool)
  case claude(OnboardingClaude)
  /// Liczba działających sesji Claude Code (`/api/agents?monitor=1`) — do ekranu „Hooks are in”.
  case sessions(Int)
  /// Wynik wywołania z efektu `.hooks(call)`.
  case hooksResult(HooksCall, Result<HooksDocument, DaemonCLIFailure>)
  case installHooks
  case runHint
  /// Cofnięcie hooków zapisanych w tym onboardingu (pierwsze: podgląd, drugie: zapis).
  case undo
  /// „Skip, the widget stays empty until then”.
  case skipHooks
  /// Czy ekran z widgetem ma wcięcie (`WidgetScreenWatcher`; krok 4 mówi wprost, gdy nie ma).
  case notch(Bool)
  /// Plugin Obsidiana podłączony (`tabs` w `/api/agents`); false = ekran `focus` wypada z trasy.
  case plugin(Bool)
  /// „Show me in the notch”.
  case showInNotch
  /// „Continue” / „Next →” / „Set it up →” / „Done”.
  case next
  case back
  /// „Skip tour” (ekrany przewodnika poza `finish`): koniec jak „Done”.
  case skipTour
  /// „Later” na powitaniu w trybie `full`: zamyka okno bez kończenia (wraca przy następnym starcie).
  case later
}

extension OnboardingEvent {
  /// Wynik `DaemonCLI.hooks(call)` wprost (wykonawca nie musi wyłuskiwać dokumentu).
  public static func hooksOutput(_ call: HooksCall,
                                 _ r: Result<DaemonCLIOutput<HooksDocument>, DaemonCLIFailure>) -> OnboardingEvent {
    .hooksResult(call, r.map(\.document))
  }
}

/// Co wykonać po zdarzeniu (wykonawca: okno onboardingu).
public enum OnboardingEffect: Equatable, Sendable {
  /// Prośba systemowa (`Permissions.request`).
  case request(OnboardingPermission)
  /// Głębokie łącze do Ustawień systemowych.
  case openSettings(OnboardingPermission)
  /// Restart aplikacji (`Relaunch.now`) — onboarding wznowi się w tym samym kroku.
  case relaunch
  case startMicTest
  case stopMicTest
  /// Sprawdź `claude` (np. `GET /api/health`) po `afterMs` i oddaj `.claude(…)`.
  case probeClaude(afterMs: Int)
  /// `DaemonCLI.hooks(call)` poza wątkiem głównym, wynik jako `.hooksResult(call, …)`.
  case hooks(HooksCall)
  /// `Flags.hooksSkipped` (K0-16: pominięte świadomie ≠ awaria).
  case setHooksSkipped(Bool)
  /// Pokaż widget przy wcięciu (podgląd z ekranu `finish`).
  case previewWidget
  /// Onboarding zakończony: zamknij okno, uruchom widget (DT-18).
  case finish
  /// „Later”: zamknij okno bez kończenia.
  case close
}

/// Co aplikacja wie o Macu przy starcie onboardingu.
public struct OnboardingContext: Equatable, Sendable {
  /// Moduł na USB — tylko wtedy wiersz Monitorowania wejścia (K0-86).
  public var modulePresent: Bool
  /// Silnik mowy wymaga zgody Rozpoznawanie mowy (SF: `sf-device`, `sf-server`).
  public var speechRecognitionNeeded: Bool
  /// `--codex` w `status` i `install` (K0-15e) — ten sam wybór co `HooksMonitor.codexSelected`.
  public var codex: Bool
  /// Node aplikacji (`Helpers/node`) do kontroli krzyżowej `hooks status` (`HooksStatusPolicy`).
  public var ownNode: String?

  public init(modulePresent: Bool = false, speechRecognitionNeeded: Bool = false, codex: Bool = false,
              ownNode: String? = nil) {
    self.modulePresent = modulePresent
    self.speechRecognitionNeeded = speechRecognitionNeeded
    self.codex = codex
    self.ownNode = ownNode
  }
}

/// Krok 3 dla okna: co pokazać obok stanu.
public struct HooksStepInfo: Equatable, Sendable {
  public var claude: OnboardingClaude = .unknown
  /// Hooki były aktualne przy wejściu („Already connected”).
  public var alreadyConnected = false
  /// Hooki zapisane w tym onboardingu — „Cofnij” dostępne.
  public var installedHere = false
  /// `summary` ostatniego dokumentu (zdanie demona dla człowieka; nigdy do logu).
  public var summary: String?

  public init() {}
}

public struct OnboardingFlow {
  /// Wersja treści onboardingu (v2 = przewodnik, WP-ONBOARDING2 D9). Po v1 przewodnik pokazuje się raz, sam.
  public static let currentVersion = 2
  /// Polecenie instalacji Claude Code (artboard `Onb-3-brak`).
  public static let claudeInstallHint = "curl -fsSL https://claude.ai/install.sh | bash"
  /// Ponowne sprawdzenie `claude` w kroku 3 („We check again every 3 seconds”).
  public static let claudeRecheckMs = 3000
  /// Próg poziomu mikrofonu (0…1) i czas ciszy do wskazówek.
  public static let micThreshold = 0.06
  public static let silenceMs = 5000

  /// Klucze `FlagStorage` (UserDefaults aplikacji).
  public enum Key {
    public static let completedVersion = "onboarding.completedVersion"
    /// Ekran v2 (`OnboardingStep.rawValue`).
    public static let step2 = "onboarding.step2"
    /// Krok v1 (Int 1…4) — tylko do migracji.
    public static let step = "onboarding.step"
    public static let voiceDeclined = "onboarding.voiceDeclined"
    public static let asked = "onboarding.asked"
  }

  /// Ekrany trybu w kolejności (`full` = 10, `guide` = 7).
  public static func sequence(_ m: OnboardingMode) -> [OnboardingStep] {
    m == .full ? OnboardingStep.allCases : OnboardingStep.allCases.filter(\.isGuide)
  }

  public static func completedVersion(storage: FlagStorage) -> Int {
    storage.object(forKey: Key.completedVersion) as? Int ?? 0
  }

  /// Co pokazać przy starcie: 0 → `full`, 1 (po v1) → sam przewodnik, ≥ `currentVersion` → nic.
  public static func startMode(storage: FlagStorage) -> OnboardingMode? {
    let v = completedVersion(storage: storage)
    if v >= currentVersion { return nil }
    return v <= 0 ? .full : .guide
  }

  /// Czy pokazać okno przy starcie (brak albo starsza ukończona wersja).
  public static func needsOnboarding(storage: FlagStorage) -> Bool { startMode(storage: storage) != nil }

  /// Konfiguracja zrobiona (v1 albo v2): widget wolno pokazać także w trakcie przewodnika (§5.2).
  public static func setupDone(storage: FlagStorage) -> Bool { completedVersion(storage: storage) >= 1 }

  /// Widget przy wcięciu wolno pokazać: konfiguracja skończona (`setupDone`) albo pełny onboarding minął już kroki
  /// konfiguracji (zgody, mikrofon, hooki) i stoi na ekranie przewodnika. Bez tego przerwany przewodnik (np. zamknięty
  /// na `sources`) zostawiał widget wyłączony bez śladu w UI — przełącznik w Ustawieniach był włączony.
  public static func widgetAllowed(storage: FlagStorage) -> Bool {
    if setupDone(storage: storage) { return true }
    guard let raw = storage.object(forKey: Key.step2) as? String, let s = OnboardingStep(rawValue: raw) else { return false }
    return pastConfiguration(s)
  }

  /// Ekran za ostatnim krokiem konfiguracji (`hooks`) — dalej już tylko przewodnik.
  public static func pastConfiguration(_ s: OnboardingStep) -> Bool { s > .hooks }

  public let storage: FlagStorage
  public var context: OnboardingContext
  public let mode: OnboardingMode
  /// Zapisuje ekran i wersję (false = przewodnik otwarty z menu: bez śladu w magazynie).
  public let persistent: Bool
  public private(set) var step: OnboardingStep
  public private(set) var voiceDeclined: Bool
  public private(set) var mic: MicTestState = .idle
  public private(set) var hooks = HooksStepInfo()
  public private(set) var hasNotch: Bool?
  /// Plugin Obsidiana (nil = jeszcze nie wiadomo; wtedy trasa pełna).
  public private(set) var plugin: Bool?
  public private(set) var finished = false
  public private(set) var statuses: [OnboardingPermission: OnboardingPermissionStatus] = [:]

  private var asked: Set<OnboardingPermission>
  private var micStartMs: Int?
  private var micSkipped = false
  private var hooksSkipped = false
  private var daemonRunning = true
  private var runningSessions = 0
  private var phase: HooksPhase = .idle
  private var pending: HooksCall?
  private var rePreviewed = false
  private var retried = false

  /// Faza kroku 3 (wewnętrzna; na zewnątrz `state(of: .hooks)`).
  enum HooksPhase: Equatable {
    case idle
    case probing
    case blocked(OnboardingBlock)
    case status
    case previewing
    case ready(summary: String, diff: String, expect: String)
    case writing(expect: String)
    case hintPrompt([String], message: String?)
    case hintPreviewing([String])
    case hintReady([String], summary: String, diff: String, expect: String)
    case hintWriting([String])
    case undoPreviewing
    case undoReady(summary: String, diff: String, expect: String)
    case undoWriting
    case restart(count: Int)
    case done
    case failed(OnboardingFailure)
    case skipped
  }

  /// Stan z magazynu: bieżący ekran (wznowienie po restarcie), „bez głosu”, zgody, o które już pytano.
  public init(storage: FlagStorage, context: OnboardingContext = OnboardingContext(), mode: OnboardingMode = .full,
              persistent: Bool = true) {
    self.storage = storage
    self.context = context
    self.mode = mode
    self.persistent = persistent
    let seq = OnboardingFlow.sequence(mode)
    var start = seq[0]
    if persistent {
      if let raw = storage.object(forKey: Key.step2) as? String, let s = OnboardingStep(rawValue: raw), seq.contains(s) {
        start = s
      } else if storage.object(forKey: Key.step2) == nil, mode == .full,
                OnboardingFlow.completedVersion(storage: storage) == 0,
                let n = storage.object(forKey: Key.step) as? Int, let s = OnboardingStep.legacy(n) {
        start = s                                                       // migracja kroku v1
      }
    }
    step = start
    voiceDeclined = storage.object(forKey: Key.voiceDeclined) as? Bool ?? false
    asked = Set((storage.object(forKey: Key.asked) as? [String] ?? []).compactMap(OnboardingPermission.init(rawValue:)))
    if step == .microphone && voiceDeclined { step = .hooks }
  }

  /// Ekrany tego trybu na tym Macu: bez pluginu Obsidiana bez `focus` (skupienie działa tylko na tabach pluginu),
  /// chyba że użytkownik już na nim stoi — wtedy licznik i strzałki się nie przestawiają pod nim.
  public var sequence: [OnboardingStep] {
    OnboardingFlow.sequence(mode).filter { $0 != .focus || plugin != false || step == .focus }
  }

  /// Numer bieżącego ekranu w trybie (1…`total`), licznik „5 of 10”.
  public var position: Int { position(of: step) }
  public var total: Int { sequence.count }

  public func position(of s: OnboardingStep) -> Int { (sequence.firstIndex(of: s) ?? 0) + 1 }

  // MARK: - odczyt

  /// Wiersze zgód kroku 1: kolejny wygaszony do nadania poprzedniego; pominięte bez modułu / bez potrzeby / bez głosu.
  public var permissionRows: [PermissionRow] {
    var out: [PermissionRow] = []
    var active = false
    for p in OnboardingPermission.allCases {
      if let reason = skipReason(p) { out.append(PermissionRow(permission: p, state: .skipped(reason))); continue }
      let st = status(p)
      if st == .allowed { out.append(PermissionRow(permission: p, state: .allowed)); continue }
      if active { out.append(PermissionRow(permission: p, state: .locked)); continue }
      active = true
      out.append(PermissionRow(permission: p, state: activeState(p, st)))
    }
    return out
  }

  /// „Continue without voice” — tylko przy odmowie mikrofonu.
  public var offersContinueWithoutVoice: Bool {
    !voiceDeclined && permissionRows.first { $0.permission == .microphone }?.state == .openSettings
  }

  /// Stan kroku: dalsze `locked`, wcześniejsze `ok`/`skipped`, bieżący z danych.
  public func state(of s: OnboardingStep) -> OnboardingStepState {
    if s == .microphone && voiceDeclined { return .skipped }
    if s > step && !finished { return .locked }
    if s < step || finished {
      if s == .microphone && micSkipped { return .skipped }
      if s == .hooks && hooksSkipped { return .skipped }
      return .ok
    }
    switch s {
    case .permissions:
      for r in permissionRows {
        switch r.state {
        case .ask: return .needsAction(.allow(r.permission))
        case .openSettings: return .needsAction(.openSettings(r.permission))
        default: continue
        }
      }
      return .ok
    case .microphone:
      switch mic {
      case .confirmed: return .ok
      case .skipped: return .skipped
      case .idle: return .checking
      case .listening, .silent: return .needsAction(.confirmMic)
      }
    case .hooks: return hooksState
    case .welcome, .sources, .card, .notify, .focus, .glauka, .finish: return .ok
    }
  }

  /// „Continue” aktywne (krok 3: także na ekranie restartu sesji — „Continue” / „Later”).
  public var canContinue: Bool {
    switch state(of: step) {
    case .ok, .skipped: return true
    case .needsAction(.restartSessions): return true
    default: return false
    }
  }

  /// „Cofnij” w kroku 3: hooki zapisane w tym onboardingu i nic w toku.
  public var canUndo: Bool {
    guard step == .hooks, hooks.installedHere else { return false }
    switch phase {
    case .done, .restart: return true
    default: return false
    }
  }

  private var hooksState: OnboardingStepState {
    switch phase {
    case .idle, .probing, .status, .previewing, .hintPreviewing, .undoPreviewing: return .checking
    case let .blocked(b): return .blocked(b)
    case let .ready(summary, diff, _): return .needsAction(.installHooks(summary: summary, diff: diff))
    case .writing, .hintWriting, .undoWriting: return .working
    case let .hintPrompt(hint, message): return .needsAction(.runHint(hint, message: message))
    case let .hintReady(_, summary, diff, _): return .needsAction(.confirmHint(summary: summary, diff: diff))
    case let .undoReady(summary, diff, _): return .needsAction(.confirmUndo(summary: summary, diff: diff))
    case let .restart(count): return .needsAction(.restartSessions(count: count))
    case .done: return .ok
    case let .failed(f): return .failed(f)
    case .skipped: return .skipped
    }
  }

  private func status(_ p: OnboardingPermission) -> OnboardingPermissionStatus {
    statuses[p] ?? (p == .accessibility ? .notAllowed : .notDetermined)
  }

  private func skipReason(_ p: OnboardingPermission) -> PermissionSkipReason? {
    switch p {
    case .microphone: return voiceDeclined ? .voiceDeclined : nil
    case .speechRecognition:
      if voiceDeclined { return .voiceDeclined }
      return context.speechRecognitionNeeded ? nil : .notNeeded
    case .accessibility: return nil
    case .inputMonitoring: return context.modulePresent ? nil : .noModule
    }
  }

  private func activeState(_ p: OnboardingPermission, _ st: OnboardingPermissionStatus) -> PermissionRowState {
    switch st {
    case .allowed: return .allowed
    case .notDetermined: return .ask
    case .denied, .restricted: return .openSettings
    case .notAllowed: return asked.contains(p) ? .openSettings : .ask
    }
  }

  // MARK: - zdarzenia

  /// Zdarzenie → zmiana stanu i efekty do wykonania (w tej kolejności).
  public mutating func handle(_ e: OnboardingEvent) -> [OnboardingEffect] {
    guard !finished else { return [] }
    switch e {
    case .start:
      return enter(step)

    case let .permissions(new):
      let before = statuses
      for (p, s) in new { statuses[p] = s }
      if statuses[.microphone] == .allowed, voiceDeclined {          // mikrofon nadany później: głos wraca
        voiceDeclined = false
        storage.set(false, forKey: Key.voiceDeclined)
      }
      var fx: [OnboardingEffect] = []
      for p in OnboardingPermission.allCases where p.relaunchAfterGrant && asked.contains(p) {
        if before[p] != .allowed && before[p] != nil && statuses[p] == .allowed { fx.append(.relaunch) }
      }
      return fx

    case let .allow(p):
      guard step == .permissions, let row = permissionRows.first(where: { $0.permission == p }) else { return [] }
      switch row.state {
      case .ask:
        asked.insert(p)
        storage.set(asked.map(\.rawValue).sorted(), forKey: Key.asked)
        return [.request(p)]
      case .openSettings: return [.openSettings(p)]
      case .allowed, .locked, .skipped: return []
      }

    case .continueWithoutVoice:
      guard step == .permissions, offersContinueWithoutVoice else { return [] }
      voiceDeclined = true
      storage.set(true, forKey: Key.voiceDeclined)
      return canContinue ? advance() : []

    case let .micLevel(level, at):
      guard step == .microphone else { return [] }
      switch mic {
      case let .listening(heard):
        if micStartMs == nil { micStartMs = at }
        if level >= OnboardingFlow.micThreshold {
          mic = .listening(heard: true)
        } else if !heard, let t0 = micStartMs, at - t0 >= OnboardingFlow.silenceMs {
          mic = .silent
        }
      case .silent:
        if level >= OnboardingFlow.micThreshold { mic = .listening(heard: true) }
      case .idle, .confirmed, .skipped: break
      }
      return []

    case .micHeard:
      guard step == .microphone else { return [] }
      mic = .confirmed
      return advance()

    case .micNothing:
      guard step == .microphone, mic != .confirmed else { return [] }
      mic = .silent
      return []

    case .micSkip:
      guard step == .microphone else { return [] }
      mic = .skipped
      micSkipped = true
      return advance()

    case let .daemon(running):
      daemonRunning = running
      return []

    case let .claude(c):
      guard step == .hooks else { return [] }
      switch phase {
      case .probing, .blocked: break
      default: return []                                                // spóźnione sprawdzenie
      }
      hooks.claude = c
      switch c {
      case .found:
        phase = .status
        return call(.status(codex: context.codex))
      case .missing:
        phase = .blocked(.needsClaude(hint: OnboardingFlow.claudeInstallHint))
        return [.probeClaude(afterMs: OnboardingFlow.claudeRecheckMs)]
      case .unknown:
        if !daemonRunning { phase = .blocked(.daemonDown) }
        return [.probeClaude(afterMs: daemonRunning ? 1000 : OnboardingFlow.claudeRecheckMs)]
      }

    case let .sessions(n):
      runningSessions = max(0, n)
      return []

    case let .hooksResult(c, r):
      guard step == .hooks, let p = pending, p == c else { return [] }
      pending = nil
      return hooksResult(c, r)

    case .installHooks:
      guard step == .hooks, case let .ready(_, _, expect) = phase else { return [] }
      phase = .writing(expect: expect)
      return call(.install(dryRun: false, expect: expect, codex: context.codex))

    case .runHint:
      guard step == .hooks else { return [] }
      switch phase {
      case let .hintPrompt(hint, _):
        phase = .hintPreviewing(hint)
        return call(.hint(hint, dryRun: true, expect: nil))
      case let .hintReady(hint, _, _, expect):
        phase = .hintWriting(hint)
        return call(.hint(hint, dryRun: false, expect: expect))
      default: return []
      }

    case .undo:
      guard step == .hooks else { return [] }
      if case let .undoReady(_, _, expect) = phase {
        phase = .undoWriting
        return call(.uninstall(dryRun: false, expect: expect))
      }
      guard canUndo else { return [] }
      retried = false
      phase = .undoPreviewing
      return call(.uninstall(dryRun: true, expect: nil))

    case .skipHooks:
      guard step == .hooks else { return [] }
      switch phase {
      case .writing, .hintWriting, .undoWriting: return []           // zapis w toku — nie przerywamy
      default: break
      }
      pending = nil
      phase = .skipped
      hooksSkipped = true
      return [.setHooksSkipped(true)] + advance()

    case let .notch(n):
      hasNotch = n
      return []

    case let .plugin(p):
      plugin = p
      return []

    case .showInNotch:
      return step == .finish ? [.previewWidget] : []

    case .next:
      guard canContinue else { return [] }
      return advance()

    case .back:
      guard let prev = previous(step) else { return [] }
      var fx = leave(step)
      step = prev
      save()
      fx += enter(step)
      return fx

    case .skipTour:
      guard offersSkipTour else { return [] }
      return leave(step) + finish()

    case .later:
      guard mode == .full, step == .welcome else { return [] }
      return [.close]
    }
  }

  /// „Skip tour” w stopce: każdy ekran przewodnika poza `finish`, w trybie `full` poza powitaniem (tam „Later”).
  public var offersSkipTour: Bool {
    guard step.isGuide, step != .finish else { return false }
    return !(mode == .full && step == .welcome)
  }

  /// Strzałka wstecz (pierwszy ekran trybu: wygaszona).
  public var canGoBack: Bool { previous(step) != nil }

  // MARK: - przejścia

  private func previous(_ s: OnboardingStep) -> OnboardingStep? {
    let seq = sequence
    guard var i = seq.firstIndex(of: s) else { return nil }
    while i > 0 {
      i -= 1
      if seq[i] == .microphone && voiceDeclined { continue }
      return seq[i]
    }
    return nil
  }

  private func following(_ s: OnboardingStep) -> OnboardingStep? {
    let seq = sequence
    guard var i = seq.firstIndex(of: s) else { return nil }
    while i < seq.count - 1 {
      i += 1
      if seq[i] == .microphone && voiceDeclined { continue }
      return seq[i]
    }
    return nil
  }

  private func save() {
    guard persistent else { return }
    storage.set(step.rawValue, forKey: Key.step2)
  }

  /// Koniec (`Done`, `Skip tour`): wersja 2, bez zapamiętanego ekranu (z menu: bez śladu), efekt `.finish`.
  private mutating func finish() -> [OnboardingEffect] {
    finished = true
    if persistent {
      storage.set(OnboardingFlow.currentVersion, forKey: Key.completedVersion)
      storage.removeObject(forKey: Key.step2)
      storage.removeObject(forKey: Key.step)
    }
    return [.finish]
  }

  private mutating func advance() -> [OnboardingEffect] {
    var fx = leave(step)
    guard let next = following(step) else { return fx + finish() }
    step = next
    save()
    fx += enter(step)
    return fx
  }

  private mutating func enter(_ s: OnboardingStep) -> [OnboardingEffect] {
    switch s {
    case .welcome, .permissions, .sources, .card, .notify, .focus, .glauka, .finish: return []
    case .microphone:
      mic = .listening(heard: false)
      micStartMs = nil
      micSkipped = false
      return [.startMicTest]
    case .hooks:
      pending = nil
      rePreviewed = false
      retried = false
      hooksSkipped = false
      hooks.alreadyConnected = false
      phase = .probing
      return [.probeClaude(afterMs: 0)]
    }
  }

  private mutating func leave(_ s: OnboardingStep) -> [OnboardingEffect] {
    switch s {
    case .microphone:
      if case .listening = mic { mic = .idle }
      if mic == .silent { mic = .idle }
      return [.stopMicTest]
    case .hooks:
      pending = nil                                                     // spóźnione wyniki pominięte
      return []
    case .welcome, .permissions, .sources, .card, .notify, .focus, .glauka, .finish: return []
    }
  }

  private mutating func call(_ c: HooksCall) -> [OnboardingEffect] {
    pending = c
    return [.hooks(c)]
  }

  private mutating func preview() -> [OnboardingEffect] {
    phase = .previewing
    return call(.install(dryRun: true, expect: nil, codex: context.codex))
  }

  /// Odmowa naprawialna przez `hint` (D5 v2 §3.3 pkt 2: `legacy-other-file`, `duplicate-set` → `uninstall --only claude`).
  private static func repairHint(_ d: HooksDocument) -> [String]? {
    guard d.result == .refused || d.result == .broken, let h = d.error?.hint, h.count >= 2, h[0] == "hooks" else { return nil }
    return h
  }

  private static func diff(_ d: HooksDocument) -> String { d.files.compactMap(\.diff).joined(separator: "\n") }

  private static func failure(_ d: HooksDocument) -> OnboardingFailure {
    .hooks(code: d.error?.code, message: d.error?.message ?? (d.summary.isEmpty ? nil : d.summary))
  }

  private mutating func hooksResult(_ c: HooksCall, _ r: Result<HooksDocument, DaemonCLIFailure>) -> [OnboardingEffect] {
    let d: HooksDocument
    switch r {
    case let .failure(f):
      phase = .failed(.cli(f))
      return []
    case let .success(doc): d = doc
    }
    hooks.summary = d.summary.isEmpty ? hooks.summary : d.summary
    switch c {
    case .status:
      let v = HooksStatusPolicy.evaluate(document: d, skipped: false, ownNode: context.ownNode)
      if v.state == .current {
        hooks.alreadyConnected = true
        phase = .done
        return [.setHooksSkipped(false)]
      }
      if case let .contract(field)? = v.failure { phase = .failed(.hooks(code: "contract-\(field)", message: nil)); return [] }
      return preview()                                                   // podgląd `install` mówi, co i dlaczego

    case .install(true, _, _):
      if d.result == .preview, let e = d.expect {
        phase = .ready(summary: d.summary, diff: OnboardingFlow.diff(d), expect: e)
      } else if d.result == .unchanged {
        hooks.alreadyConnected = true
        phase = .done
        return [.setHooksSkipped(false)]
      } else if let h = OnboardingFlow.repairHint(d) {
        phase = .hintPrompt(h, message: d.error?.message)
      } else {
        phase = .failed(OnboardingFlow.failure(d))
      }
      return []

    case .install(false, _, _):
      if d.result == .installed || d.result == .unchanged {
        hooks.installedHere = d.result == .installed || hooks.installedHere
        phase = d.restartSessions == true && runningSessions > 0 ? .restart(count: runningSessions) : .done
        return [.setHooksSkipped(false)]
      }
      if d.error?.kind == "changed-since-preview" {
        guard !rePreviewed else { phase = .failed(.changedTwice); return [] }
        rePreviewed = true                                               // jeden ponowny podgląd (D3 §4.8)
        return preview()
      }
      if let h = OnboardingFlow.repairHint(d) { phase = .hintPrompt(h, message: d.error?.message); return [] }
      phase = .failed(OnboardingFlow.failure(d))
      return []

    case let .hint(hint, dryRun, _):
      if dryRun {
        if d.result == .preview, let e = d.expect {
          phase = .hintReady(hint, summary: d.summary, diff: OnboardingFlow.diff(d), expect: e)
          return []
        }
        if d.result == .nothingToRemove || d.result == .unchanged { rePreviewed = false; return preview() }
        phase = .failed(OnboardingFlow.failure(d))
        return []
      }
      if d.result == .uninstalled || d.result == .nothingToRemove || d.result == .installed || d.result == .unchanged {
        rePreviewed = false
        return preview()                                                 // naprawione — znów podgląd instalacji
      }
      if d.error?.kind == "changed-since-preview", !retried {
        retried = true
        phase = .hintPreviewing(hint)
        return call(.hint(hint, dryRun: true, expect: nil))
      }
      phase = .failed(OnboardingFlow.failure(d))
      return []

    case .uninstall(true, _):
      if d.result == .preview, let e = d.expect {
        phase = .undoReady(summary: d.summary, diff: OnboardingFlow.diff(d), expect: e)
        return []
      }
      if d.result == .nothingToRemove { hooks.installedHere = false; rePreviewed = false; return preview() }
      phase = .failed(OnboardingFlow.failure(d))
      return []

    case .uninstall(false, _):
      if d.result == .uninstalled || d.result == .nothingToRemove {
        hooks.installedHere = false
        hooks.alreadyConnected = false
        rePreviewed = false
        return preview()                                                 // z powrotem ekran „Install hooks”
      }
      if d.error?.kind == "changed-since-preview", !retried {
        retried = true
        phase = .undoPreviewing
        return call(.uninstall(dryRun: true, expect: nil))
      }
      phase = .failed(OnboardingFlow.failure(d))
      return []
    }
  }
}
