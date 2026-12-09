// Polityki aktualizacji moduleONE (WP2-21a; D4 v2 §10.2, D3 v2 §13.8, §6.1, K0-07) — czysta logika bez Sparkle
// i bez AppKit, testowana w `RelaunchPolicyTests`. Kod Sparkle (`AppUpdater`, za `#if canImport(Sparkle)`) i arkusz
// (`UpdatePrompt`) są w celu aplikacji i wołają tylko to, co jest tutaj:
//   · `RelaunchPolicy.decide(running:pending:)` — restart po aktualizacji od razu (`.now`) albo pytanie z liczbą
//     (`.ask(N)`). `running` = zadania `claude -p` w toku (`tasks.running` z `GET /api/capabilities`, D1 v2 §7.1),
//     `pending` = oczekujące decyzje na tablicy (`pending` z `GET /api/health`: pytania hooków, które po restarcie
//     demona wrócą do terminala). N = suma obu — ten sam licznik co przy zamykaniu aplikacji i `Relaunch`
//     (`BusySnapshot.total`, D3 §3.1). Wartości ujemne liczą się jako 0.
//   · `RelaunchPolicy.idleCheck(_:daemonRunning:)` — „Zainstaluj, gdy skończą”: co `idlePollSeconds` sprawdzenie, czy
//     już można (bezczynność = 0 zadań w toku i 0 oczekujących decyzji, K0-07 „instalacja natychmiast przy
//     bezczynności po zgodzie”). Własny demon działa, a nie odpowiada → czekamy dalej (nie wiadomo, czy coś
//     przerwiemy); demona pod aplikacją nie ma → nic się nie przerwie.
//   · `UpdaterGate.evaluate(…)` — czy aktualizator w ogóle startuje (K0-07): Sparkle wkompilowany, podpis z Team ID
//     (ad hoc i „lokalny” go nie mają), `SUPublicEDKey` = prawdziwy klucz EdDSA (32 bajty w base64, nie napis
//     zastępczy z szablonu D4 §6 — klucz generuje właściciel w G1), `SUFeedURL` = adres https.
//   · `UpdateTracker` — stan wiersza „Aktualizacje” w Stanie i kropki na ikonie z wywołań delegatów Sparkle.
//   · `UpdateChannels.allowed(betaOptIn:)` — kanał beta tylko dla testerów (`updates.betaChannel`).
//   · `UpdateErrorClass.classify(domain:code:)` — błąd Sparkle → klasa do logu i Stanu (bez komunikatu).
import Foundation

// MARK: - restart po aktualizacji

/// Co zrobić, gdy Sparkle chce zrestartować aplikację po instalacji.
public enum RelaunchDecision: Equatable, Sendable {
  /// Bezczynność: instalacja i restart od razu (zgoda już padła w oknie Sparkle).
  case now
  /// Praca w toku: pytanie „N … — przerwać?” (N = zadania + oczekujące decyzje).
  case ask(Int)
}

public enum RelaunchPolicy {
  /// Co ile sekund „Zainstaluj, gdy skończą” pyta demona (D4 v2 §10.2: `installWhenIdle(poll: 10, …)`).
  public static let idlePollSeconds: TimeInterval = 10

  /// `(0,0) → .now`, `(1,0) → .ask(1)`, `(0,2) → .ask(2)`, `(2,1) → .ask(3)` (D4 v2 §10.2, D3 v2 §13.8).
  public static func decide(running: Int, pending: Int) -> RelaunchDecision {
    let (n, overflow) = max(0, running).addingReportingOverflow(max(0, pending))
    let total = overflow ? Int.max : n
    return total == 0 ? .now : .ask(total)
  }

  /// To samo z migawki demona (`DaemonClient.busySnapshot`). Demon nieosiągalny = nic w toku (`BusySnapshot.unreachable`
  /// ma zera) — jak przy zamykaniu aplikacji.
  public static func decide(_ s: BusySnapshot) -> RelaunchDecision {
    decide(running: s.tasksRunning, pending: s.pending)
  }

  /// Wynik jednego sprawdzenia w trybie „Zainstaluj, gdy skończą”.
  public enum IdleCheck: Equatable, Sendable {
    /// Bezczynność — wywołać blok instalacji Sparkle.
    case install
    /// Jeszcze nie; `busy` = ile pracy w toku (nil = demon nie odpowiedział).
    case wait(busy: Int?)
  }

  /// `daemonRunning` = własny demon (dziecko nadzorcy) w stanie `running`. Obcy demon albo jego brak niczego nie
  /// przerwie (nie kończy się razem z aplikacją), więc wtedy instalacja.
  public static func idleCheck(_ s: BusySnapshot, daemonRunning: Bool) -> IdleCheck {
    guard daemonRunning else { return .install }
    guard s.reachable else { return .wait(busy: nil) }
    switch decide(s) {
    case .now: return .install
    case let .ask(n): return .wait(busy: n)
    }
  }
}

// MARK: - start aktualizatora

/// Dlaczego aktualizator nie startuje (kolejność = kolejność w Stanie).
public enum UpdaterDisabledReason: String, Equatable, Sendable, CaseIterable {
  /// Build bez `vendor/Sparkle-2.10.1` (kod aktualizacji niewkompilowany).
  case noSparkle
  /// Podpis bez Team ID (ad hoc albo „lokalny”; K0-07, K0-11).
  case noTeamID
  /// `SUPublicEDKey` brak, pusty, napis zastępczy z szablonu albo nie 32 bajty w base64 (G1 przed wydaniem).
  case noPublicKey
  /// `SUFeedURL` brak albo nie `https://<host>/…`.
  case noFeedURL
}

public enum UpdaterGate {
  /// Napis zastępczy z szablonu `Resources/Info.plist` (D4 v2 §6) do czasu G1.
  public static let placeholderKey = "SET-KEY-FROM-generate_keys"

  /// Puste = aktualizator może wystartować. Wszystkie powody naraz (Stan pokazuje każdy).
  public static func evaluate(sparkleCompiled: Bool, teamID: String?, publicEDKey: String?,
                              feedURL: String?) -> [UpdaterDisabledReason] {
    var out: [UpdaterDisabledReason] = []
    if !sparkleCompiled { out.append(.noSparkle) }
    if !isTeamID(teamID) { out.append(.noTeamID) }
    if !isPublicEDKey(publicEDKey) { out.append(.noPublicKey) }
    if !isFeedURL(feedURL) { out.append(.noFeedURL) }
    return out
  }

  /// Team ID Apple: dokładnie 10 znaków `A–Z0–9` (`kSecCodeInfoTeamIdentifier`; ad hoc go nie ma).
  public static func isTeamID(_ s: String?) -> Bool {
    guard let s, s.utf8.count == 10 else { return false }
    return s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }
  }

  /// Klucz publiczny EdDSA (ed25519) z `generate_keys`: base64 dokładnie 32 bajtów (44 znaki z „=”).
  public static func isPublicEDKey(_ s: String?) -> Bool {
    guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, s != placeholderKey,
          let d = Data(base64Encoded: s) else { return false }
    return d.count == 32
  }

  /// Kanał aktualizacji tylko przez https z hostem (SUFeedURL; Sparkle i tak odrzuca http bez wyjątku ATS).
  public static func isFeedURL(_ s: String?) -> Bool {
    guard let s, let u = URLComponents(string: s), u.scheme?.lowercased() == "https",
          let host = u.host, !host.isEmpty, u.user == nil, u.password == nil else { return false }
    return true
  }
}

// MARK: - kanały

public enum UpdateChannels {
  /// UserDefaults: „Wersje testowe” w Ustawieniach (testerzy WP6; przełącznik dokłada pakiet Ustawień).
  public static let betaDefaultsKey = "updates.betaChannel"

  /// `allowedChannels(for:)` Sparkle: kanał domyślny zawsze, `beta` tylko po zgodzie testera.
  public static func allowed(betaOptIn: Bool) -> Set<String> { betaOptIn ? ["beta"] : [] }
}

// MARK: - błędy Sparkle

/// Błąd z delegata Sparkle → klasa (bez komunikatu, który bywa po angielsku i z adresem kanału).
public enum UpdateErrorClass: Equatable, Sendable {
  /// `SUNoUpdateError` (1001) — Sparkle zgłasza „brak nowej wersji” jako błąd cyklu; to nie jest błąd.
  case noUpdate
  /// `SUInstallationCanceledError` (4007) / `SUInstallationAuthorizeLaterError` (4008) — decyzja użytkownika.
  case canceled
  /// Reszta: `<domena>:<kod>` (np. `SUSparkleErrorDomain:2001` = pobieranie, `NSURLErrorDomain:-1009` = offline).
  case failure(String)

  public static let sparkleDomain = "SUSparkleErrorDomain"

  public static func classify(domain: String, code: Int) -> UpdateErrorClass {
    if domain == sparkleDomain {
      switch code {
      case 1001: return .noUpdate
      case 4007, 4008: return .canceled
      default: break
      }
    }
    return .failure("\(domain):\(code)")
  }
}

// MARK: - stan wiersza „Aktualizacje” i kropki

/// Zdarzenia z delegatów Sparkle (kolejność dowolna, zdarzenia spóźnione nie psują stanu).
public enum UpdateEvent: Equatable, Sendable {
  /// Aktualizator wystartował (`SPUStandardUpdaterController(startingUpdater: true …)`); `lastCheck` z
  /// `SPUUpdater.lastUpdateCheckDate` (pamięć Sparkle z poprzednich uruchomień).
  case started(lastCheck: Date?)
  /// Sprawdzenie w toku (ręczne albo planowe).
  case checking
  /// `didFindValidUpdate` — wersja do pokazania (`displayVersionString`).
  case found(version: String)
  /// Koniec cyklu bez nowej wersji (`didNotFindUpdate` albo `SUNoUpdateError`).
  case notFound(at: Date)
  /// Koniec cyklu z błędem (klasa z `UpdateErrorClass.failure`).
  case failed(at: Date, errorClass: String)
  /// Łagodne przypomnienie: okno Sparkle nie wyskoczyło nad pracą → kropka na ikonie i wiersz w Stanie.
  case reminder(version: String)
  /// Użytkownik zobaczył aktualizację (okno Sparkle w centrum uwagi albo wybór) → kropka znika.
  case attention
  /// Koniec sesji Sparkle (odrzucenie, pominięcie wersji, błąd) → kropka znika, oczekiwanie na bezczynność
  /// i „instaluję” też (instalacja, która się nie udała, nie wisi w Stanie).
  case sessionFinished
  /// „Zainstaluj, gdy skończą” — czekamy na bezczynność (`busy` jak w `IdleCheck.wait`).
  case waitingForIdle(busy: Int?)
  /// Blok instalacji Sparkle wywołany (zaraz restart).
  case installing
}

/// Co pokazuje wiersz „Aktualizacje” (teksty w aplikacji).
public enum UpdateRowState: Equatable, Sendable {
  /// Aktualizator nie startuje (powody z `UpdaterGate`).
  case disabled([UpdaterDisabledReason])
  /// Bramka przepuszcza, a start nie padł (wpięcie w `AppDelegate` — D3 §3.1 pkt 12).
  case notStarted
  case neverChecked
  case checking
  case checked(at: Date)
  /// Ostatnie sprawdzenie nieudane (`lastOK` = poprzednie udane, jeśli było).
  case failed(errorClass: String, lastOK: Date?)
  /// Nowa wersja znaleziona (`reminder` = kropka na ikonie).
  case available(version: String, reminder: Bool)
  /// Zgoda na instalację jest, czekamy na koniec pracy w toku.
  case waitingForIdle(version: String?, busy: Int?)
  case installing(version: String?)
}

public struct UpdateTracker: Equatable, Sendable {
  public private(set) var started = false
  public private(set) var lastCheck: Date?
  public private(set) var checking = false
  public private(set) var available: String?
  public private(set) var reminder = false
  public private(set) var lastError: String?
  public private(set) var waiting = false
  public private(set) var waitingBusy: Int?
  public private(set) var installing = false

  public init() {}

  /// Kropka na ikonie paska menu (D3 §3.2: „przypomnienie o aktualizacji”).
  public var dot: Bool { reminder }

  public mutating func apply(_ e: UpdateEvent) {
    switch e {
    case let .started(last):
      started = true
      if let last { lastCheck = max(lastCheck ?? last, last) }
    case .checking:
      checking = true
    case let .found(v):
      checking = false
      available = v
      lastError = nil
    case let .notFound(at):
      checking = false
      lastCheck = max(lastCheck ?? at, at)
      lastError = nil
      if !waiting && !installing { available = nil }
    case let .failed(_, cls):
      checking = false
      lastError = cls
    case let .reminder(v):
      available = v
      reminder = true
    case .attention:
      reminder = false
    case .sessionFinished:
      checking = false
      reminder = false
      waiting = false
      waitingBusy = nil
      installing = false
    case let .waitingForIdle(busy):
      waiting = true
      waitingBusy = busy
      reminder = false
    case .installing:
      installing = true
      waiting = false
      waitingBusy = nil
      reminder = false
    }
  }

  /// Stan wiersza: najpierw bramka i start, potem instalacja > czekanie > dostępna > sprawdzanie > błąd > sprawdzono.
  public func row(gate: [UpdaterDisabledReason]) -> UpdateRowState {
    if !gate.isEmpty { return .disabled(gate) }
    if !started { return .notStarted }
    if installing { return .installing(version: available) }
    if waiting { return .waitingForIdle(version: available, busy: waitingBusy) }
    if let v = available { return .available(version: v, reminder: reminder) }
    if checking { return .checking }
    if let e = lastError { return .failed(errorClass: e, lastOK: lastCheck) }
    if let t = lastCheck { return .checked(at: t) }
    return .neverChecked
  }

  /// Poziom wiersza: zawsze INFO (D3 §6.1; przed pierwszym wydaniem błędy kanału są INFO, nie FAIL), poza jednym
  /// przypadkiem — podpis z Team ID, a brak klucza albo kanału (wydanie zbudowane bez G1) → WARN.
  public static func level(_ s: UpdateRowState) -> StatusLevel {
    if case let .disabled(r) = s, !r.contains(.noSparkle), !r.contains(.noTeamID) { return .warn }
    return .info
  }
}
