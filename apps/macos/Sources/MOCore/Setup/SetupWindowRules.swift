// Reguły okna „Set Up This Mac” (WP-ENABLER etap 2, D-2…D-7, K-9) bez AppKit: które wiersze liczą się do werdyktu
// i do kolejki „Fix everything”, które są w zwiniętej grupie „Done in Terminal”, bramka pierwszego uruchomienia
// (okno przed onboardingiem v2, bez zmiany jego automatu), wiersz hooków przed przewodnikiem (D-5), domyślny vault
// (D-7), jedno zdanie werdyktu dla Health Check (D-3) i stany kroków do raportu (bez logów).
import Foundation

// MARK: - K-9: zakres wierszy w aplikacji

public enum SetupAppScope {
  /// Werdykt strony „Your Mac”: wiersze fazy `app` oraz `claude` i `claude-login` (K-9).
  public static func inVerdict(_ id: SetupStepID) -> Bool {
    id.spec.phase == .app || id == .claude || id == .claudeLogin
  }

  /// Kolejka „Fix everything” nigdy ich nie bierze.
  public static let neverQueued: Set<SetupStepID> = [.repo, .app, .ghLogin]

  /// Wiersze bez przycisku w oknie (D-6: aktualizacja to linia `bash ~/modularos/start.sh` w Terminalu).
  public static let noButton: Set<SetupStepID> = [.repo, .app]

  /// Główna lista strony „Your Mac” (po kolei) i grupa „Done in Terminal” (pozostała faza `bootstrap`).
  public static func split(_ rows: [SetupStepRow]) -> (main: [SetupStepRow], doneInTerminal: [SetupStepRow]) {
    (rows.filter { inVerdict($0.id) }, rows.filter { !inVerdict($0.id) })
  }

  /// Grupa „Done in Terminal” rozwija się sama, gdy coś w niej wymaga uwagi (np. brak Homebrew blokuje Obsidiana).
  public static func groupNeedsAttention(_ rows: [SetupStepRow]) -> Bool {
    rows.contains { $0.state != .ok && $0.state != .off }
  }

  /// Gotowa aplikacja z obrazu .dmg: wiersze budowy znikają z okna (silnik i tak zgłasza je jako niepotrzebne).
  public static let readyAppHidden: Set<SetupStepID> = [.clt, .brew, .brewPath, .packages, .ghLogin, .repo, .app]

  /// Polecenie aktualizacji dla wierszy `repo` i `app` (D-6).
  public static let updateLine = "bash ~/modularos/start.sh"
}

// MARK: - pierwsze uruchomienie

/// Akt 1 okna przed onboardingiem v2 (D-2, zlecenie pkt 6a). Klucz `setup.act1Done` w ustawieniach aplikacji.
public enum SetupGate {
  public static let act1DoneKey = "setup.act1Done"

  /// Okno Setup otwiera się przed onboardingiem tylko u osoby, która onboardingu nigdy nie ukończyła
  /// (`completedVersion == 0`) i jeszcze nie zamknęła aktu 1. Osobie po onboardingu (v1 albo v2) nic nie wyskakuje.
  public static func opensBeforeOnboarding(storage: FlagStorage) -> Bool {
    OnboardingFlow.completedVersion(storage: storage) == 0 && !act1Done(storage: storage)
  }

  public static func act1Done(storage: FlagStorage) -> Bool { storage.object(forKey: act1DoneKey) as? Bool ?? false }

  public static func markAct1Done(storage: FlagStorage) { storage.set(true, forKey: act1DoneKey) }

  /// Pierwsze uruchomienie (okno otwarte przez bramkę): „Continue to the tour →” i zamknięcie okna z ukończonym
  /// minimum (`claude` + `claude-login`) zamykają akt 1 i startują onboarding v2 w trybie `full`. Zamknięcie bez
  /// minimum niczego nie zapisuje: okno wróci przy następnym starcie.
  public static func startsTour(firstRun: Bool, canContinue: Bool) -> Bool { firstRun && canContinue }
}

// MARK: - kolejność okien pierwszego uruchomienia

/// Okno Set Up i okno „Get started” nigdy nie stoją naraz. „Get started” (albo „What's new”) czeka, aż stan gotowej
/// aplikacji będzie ustalony (migawka po starcie), aż padnie gest w oknie Set Up i aż okno Set Up się zamknie. Gest
/// „Start” uruchamia usługę i zamyka Set Up; dopiero zamknięcie wpuszcza „Get started”. Usługę uruchamia wyłącznie
/// `serviceAllowed` (gest człowieka), żadne inne zdarzenie.
public struct FirstRunWindows: Equatable, Sendable {
  public enum Effect: Equatable, Sendable {
    /// Start usługi (tylko po geście).
    case startService
    /// Zamknij okno Set Up (jego zamknięcie wraca jako `setUpClosed`).
    case closeSetUp
    /// Pokaż „Get started” albo „What's new”.
    case showHub(HubStart)
    /// Decyzja „nic”: tylko ponowna ocena widgetu.
    case reevaluateWidget
  }

  /// Co zrobić przy ponownym otwarciu aplikacji (Finder, Launchpad, Dock).
  public enum Reopen: Equatable, Sendable {
    /// Okno pierwszego uruchomienia jest w drodze (stan gotowej aplikacji jeszcze nieustalony): nic nowego.
    case wait
    case frontSetUp
    case frontHub
    /// Jak dotąd: okno tablicy albo Ustawienia.
    case usual
  }

  /// Stan gotowej aplikacji ustalony (budowa ze źródeł: od początku).
  public private(set) var settled: Bool
  /// Usługa czeka na gest w oknie Set Up (gotowa aplikacja przed gestem albo przy wyborze wobec źródeł).
  public private(set) var gated = false
  public private(set) var setUpOpen = false
  /// Decyzja o oknie startowym, która jeszcze czeka.
  public private(set) var pending: HubStart?
  /// Gest padł w trakcie „Fix everything”: okno Set Up zamyka się dopiero po końcu kolejki (bez błędu).
  public private(set) var closeAfterQueue = false

  public init(settled: Bool) { self.settled = settled }

  /// Stan gotowej aplikacji ustalony (`gated` = usługa czeka na gest).
  public mutating func settle(gated g: Bool) -> [Effect] {
    settled = true
    gated = g
    return release()
  }

  /// Decyzja o oknie startowym (pierwsze uruchomienie albo nowości).
  public mutating func decided(_ h: HubStart) -> [Effect] {
    pending = h
    return release()
  }

  public mutating func setUpShown() { setUpOpen = true }

  public mutating func setUpClosed() -> [Effect] {
    setUpOpen = false
    closeAfterQueue = false
    return release()
  }

  /// Gest człowieka w oknie Set Up („Start”, „Fix everything”, „Switch”): usługa rusza, okno Set Up się zamyka,
  /// a „Get started” przychodzi po jego zamknięciu. `queueRunning`: gest padł jako krok „Fix everything”; wtedy okno
  /// zostaje otwarte do końca kolejki (dalsze kroki, ich polecenia i błędy są widoczne), zamyka je `queueEnded`.
  public mutating func serviceAllowed(queueRunning: Bool) -> [Effect] {
    gated = false
    guard setUpOpen else { return [.startService] + release() }
    if queueRunning {
      closeAfterQueue = true
      return [.startService]
    }
    return [.startService, .closeSetUp]
  }

  /// Koniec kolejki „Fix everything” (`clean`: bez błędu i bez „Stop”). Odłożone zamknięcie Set Up wykonuje się tylko
  /// po czystym końcu; przy błędzie okno zostaje, a „Get started” przyjdzie po zamknięciu go przez człowieka.
  public mutating func queueEnded(clean: Bool) -> [Effect] {
    guard closeAfterQueue else { return [] }
    closeAfterQueue = false
    return clean && setUpOpen ? [.closeSetUp] : []
  }

  public func reopen(hubOpen: Bool) -> Reopen {
    if setUpOpen { return .frontSetUp }
    if hubOpen { return .frontHub }
    if !settled { return .wait }
    return .usual
  }

  private mutating func release() -> [Effect] {
    guard settled, !gated, let p = pending else { return [] }
    if p == .none { pending = nil; return [.reevaluateWidget] }
    guard !setUpOpen else { return [] }
    pending = nil
    return [.showHub(p)]
  }
}

/// Koniec kolejki „Fix everything” widziany przez okno Set Up: zgłaszany raz, przy przejściu `queueActive` z `true`
/// na `false`. Czysty koniec to werdykt (`ready` albo `done`) bez „Stop”; błąd, uwaga przy kroku albo ręczny inny krok
/// czystym końcem nie są.
public struct SetupQueueWatch: Equatable, Sendable {
  private var wasActive = false
  private var stopped = false

  public init() {}

  /// Wejście automatu od człowieka albo silnika (przed `handle`).
  public mutating func sent(_ i: SetupSessionInput) {
    switch i {
    case .stop: stopped = true
    case .fixEverything: stopped = false
    default: break
    }
  }

  /// `nil`: kolejka się nie skończyła; `true`/`false`: właśnie się skończyła (czysto / nie).
  public mutating func ended(_ s: SetupSession) -> Bool? {
    defer { wasActive = s.queueActive }
    guard wasActive, !s.queueActive else { return nil }
    if stopped { return false }
    switch s.phase {
    case .ready, .done: return true
    default: return false
    }
  }
}

// MARK: - D-5: hooki w przewodniku

public enum SetupHooksRule {
  /// Przed przewodnikiem (onboarding nieukończony) hooki ustawia ekran 4 onboardingu, więc w oknie wiersz jest
  /// informacją bez przycisku i nie liczy się do werdyktu (`off`). Po przewodniku: stan z `HooksMonitor` i przycisk
  /// wołający istniejącą kartę hooków.
  public static func overlay(onboardingDone: Bool, hooks: HooksState?) -> SetupAppProbe? {
    guard onboardingDone else { return SetupAppProbe(state: .off, detail: SetupCopy.hooksInTour) }
    switch hooks {
    case .current?: return SetupAppProbe(state: .ok, detail: "Connected.")
    case .outdated?: return SetupAppProbe(state: .outdated, detail: "Out of date after an app update.")
    case .missing?: return SetupAppProbe(state: .missing, detail: "Not installed. The widget stays empty.")
    case .skipped?: return SetupAppProbe(state: .missing, detail: "Skipped during the tour.")
    case .failed?: return SetupAppProbe(state: .broken, detail: SetupCopy.Classic.hooksFailed)
    case nil: return nil
    }
  }
}

// MARK: - D-7: vault bez pytań

public enum SetupVaultDefault {
  public static let name = "My vault"

  /// Wartość dla pustego `vault.path` przed pierwszą naprawą (D-7): `~/Vaults/My vault`.
  public static func path(home: String) -> String { SetupVaultPath.suggested(home: home, name: name) }

  /// Zdanie pod ostrzeżeniem miejsca vaulta (`SetupVaultWarning`).
  public static func warning(_ w: SetupVaultWarning) -> String {
    switch w {
    case .iCloud: return "This folder is in iCloud Drive. Syncing can clash with Claude writing notes. A folder in Vaults is safer."
    case .desktop: return "The Desktop asks macOS for extra permission and is often synced. A folder in Vaults is safer."
    case .documents: return "Documents asks macOS for extra permission and is often synced. A folder in Vaults is safer."
    }
  }
}

// MARK: - D-3: Health Check

/// Wiersz „This Mac” w oknie Health (D-3): werdykt z listy kontrolnej i przycisk, który otwiera okno Repair.
public struct SetupHealthLine: Equatable, Sendable {
  public var level: StatusLevel
  public var detail: String

  public init(level: StatusLevel, detail: String) {
    self.level = level
    self.detail = detail
  }

  /// Werdykt okna → wiersz. `noEngine` = build bez silnika (wiersz informacyjny, bez naprawy). `repair`: zdania
  /// z dzisiejszą nazwą okna (przycisk obok to `SetupCopy.Classic.openRepair`); bez niego dawne zdania, które przypinają
  /// testy logiki.
  public static func make(verdict: SetupVerdict?, noEngine: Bool = false, failed: Bool = false,
                          repair: Bool = false) -> SetupHealthLine {
    if noEngine { return SetupHealthLine(level: .info, detail: SetupCopy.noEngineShort) }
    if failed {
      return SetupHealthLine(level: .warn, detail: repair ? SetupCopy.Classic.healthCheckFailed
                               : "The setup check did not finish. Open Setup to see why.")
    }
    switch verdict {
    case nil, .checking?: return SetupHealthLine(level: .info, detail: "Checking…")
    case .ready?: return SetupHealthLine(level: .ok, detail: SetupCopy.everythingReady + ".")
    case let .left(n)?:
      return SetupHealthLine(level: .warn, detail: repair ? SetupCopy.Classic.healthLeft(n) : SetupCopy.thingsLeft(n) + " in Setup.")
    }
  }

  /// Do raportu: same stany kroków (`id=state`), bez logów, ścieżek i treści `detail`.
  public static func reportLine(_ rows: [SetupStepRow]) -> String {
    rows.map { "\($0.id.rawValue)=\($0.state.rawValue)" }.joined(separator: " ")
  }
}

// MARK: - strony okna

/// Cztery strony okna (D-2). Kolejność w pasku bocznym okna: `sidebar` (This Mac pierwsza).
public enum SetupPage: String, CaseIterable, Equatable, Sendable {
  case permissions
  case mac
  case vault
  case installed

  public var title: String {
    switch self {
    case .permissions: return SetupCopy.Classic.consents
    case .mac: return SetupCopy.Classic.thisMac
    case .vault: return SetupCopy.Classic.vault
    case .installed: return SetupCopy.Classic.installed
    }
  }

  /// Pasek boczny okna przy budowie ze źródeł: This Mac, What modularOS may do, Your vault, Installed by modularOS.
  public static let sidebar: [SetupPage] = [.mac, .permissions, .vault, .installed]

  /// Pasek boczny w danym trybie. Gotowa aplikacja nie ma osobnej strony zgód: przełączniki stoją przy źródłach na
  /// stronie „Your vault”. Budowa ze źródeł zachowuje wszystkie cztery strony.
  public static func sidebar(readyApp: Bool) -> [SetupPage] {
    readyApp ? sidebar.filter { $0 != .permissions } : sidebar
  }

  /// Strona, którą okno pokazuje dla `page`: w gotowej aplikacji prośba o stronę zgód pokazuje „Your vault”. Jedyne
  /// miejsce tej decyzji (okno przy otwarciu, kontroler przy każdej zmianie strony, pasek boczny, zdania).
  public static func shown(_ page: SetupPage, readyApp: Bool) -> SetupPage {
    readyApp && page == .permissions ? .vault : page
  }
}
