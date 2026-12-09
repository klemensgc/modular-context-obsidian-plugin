// Hooki przy starcie (D3 v2 §3.1 pkt 10, §4.8; K0-16; WP2-06): po pierwszym `running` nadzorcy albo po 10 s bez
// niego jedno `hooks status --json --node <own> [--codex]` przez `DaemonCLI` (ten sam node, `dockd.cjs`, env i `cwd`
// co demon), werdykt `HooksStatusPolicy` (z `hooks.skipped` z UserDefaults) → kropka na ikonie paska menu tylko przy
// „nieaktualne” (`StatusMenu.badges.hooksOutdated`, opis „Hooki Claude Code wymagają aktualizacji”) i migawka dla
// Stanu. **Bez automatycznej instalacji** (D5 v2 §3.4: brak cichej naprawy) — zapis robi wyłącznie użytkownik:
// karta „Zaktualizuj hooki” (WP2-16) / kreator krok 2 (WP2-13) przez `preview` → `update(expect:)` tutaj, żeby
// `status` i `install` szły z tym samym `--codex` (K0-15e) i tym samym node (K0-01).
//
// API dla następnych pakietów (WP2-13/16/24): `snapshot` (faza, werdykt, ostatni dokument `status`), `observe`,
// `recheck()`, `preview(_:)`, `update(expect:_:)`, `codexSelected`. Wywołania CLI na własnej kolejce w tle (do 15 s),
// wyniki i obserwatorzy na wątku głównym; jednocześnie co najwyżej jedno `status` (kolejne prośby scalane w jedno
// ponowienie). Log: stan, wynik, powody i kody ostrzeżeń — bez ścieżek, `summary`, `message` i diffu (K0-32).
import Foundation
import MOCore

/// Co monitor wie o hookach (tylko wątek główny).
struct HooksSnapshot: Equatable {
  enum Phase: Equatable {
    /// Przed krokiem 10 startu.
    case idle
    /// `hooks status` w toku.
    case checking
    /// Jest werdykt.
    case done
    /// Nie ma czym sprawdzić: brak nadzorcy (tryb deweloperski bez `MO_NODE`/`MO_DOCKD`, błąd `DockPaths`).
    case unavailable
  }

  var phase: Phase = .idle
  var verdict: HooksVerdict?
  /// Ostatni dokument `status` (Stan: `launcher {node, nodeOk, shim, shimOk}`, `files[]`, `claude`, `health`).
  var document: HooksDocument?
  var checkedAt: Date?
  var elapsedMs: Int?

  /// Kropka na ikonie (K0-16): wyłącznie „nieaktualne”.
  var badge: Bool { verdict?.badge ?? false }
}

final class HooksMonitor {
  static let shared = HooksMonitor()

  private(set) var snapshot = HooksSnapshot() {
    didSet { if snapshot != oldValue { for o in observers.values { o(snapshot) } } }
  }
  /// CLI tego samego demona co nadzorca (nil przed `start` i bez nadzorcy).
  private(set) var cli: DaemonCLI?
  /// Codex w `status` i `install` z tym samym `--codex`. Wybór zapisuje okno Connect (`hooks.codexSelected`,
  /// przy zapisie hooków); bez zapisu `false` — `status` i tak dołącza Codexa, gdy jego plik ma nasze wpisy.
  /// Samo wykrycie Codexa NIE włącza tu flagi: inaczej stara instalacja bez hooków Codexa dostałaby kropkę
  /// „nieaktualne” po aktualizacji aplikacji.
  var codexSelected: () -> Bool = { CodexChoice.selected(storage: UserDefaults.standard, detected: false) }
  /// „Pominięte świadomie” (K0-16) — `hooks.skipped`.
  var isSkipped: () -> Bool = { Flags.standard.hooksSkipped }

  private var observers: [UUID: (HooksSnapshot) -> Void] = [:]
  private var inFlight = false
  private var again = false
  private let queue = DispatchQueue(label: "com.receptionos.moduleone.hooks", qos: .utility)

  private init() {}

  // MARK: start i sprawdzenie

  /// Krok 10 startu (D3 §3.1): CLI z nadzorcy i pierwsze `hooks status`. Bez nadzorcy — `unavailable` (bez kropki).
  func start(supervisor: DaemonSupervisor?) {
    guard let sup = supervisor else {
      cli = nil
      snapshot.phase = .unavailable
      log("hooks.status niedostępne — brak nadzorcy demona (CLI bez node/dockd.cjs aplikacji)")
      return
    }
    cli = DaemonCLI(supervisor: sup)
    recheck()
  }

  /// Nowe `hooks status` (Stan „Sprawdź ponownie”, po zapisie i po zmianie `hooks.skipped`). W toku → jedno ponowienie.
  func recheck() {
    guard let cli else { return }
    if inFlight { again = true; return }
    inFlight = true
    snapshot.phase = .checking
    let call = HooksCall.status(codex: codexSelected())
    let skipped = isSkipped()
    queue.async { [weak self] in
      let r = cli.hooks(call)
      let verdict = HooksStatusPolicy.evaluate(r.map(\.document), skipped: skipped, ownNode: cli.location.node)
      DispatchQueue.main.async { self?.finish(r, verdict) }
    }
  }

  private func finish(_ r: Result<DaemonCLIOutput<HooksDocument>, DaemonCLIFailure>, _ verdict: HooksVerdict) {
    inFlight = false
    var s = snapshot
    s.phase = .done
    s.verdict = verdict
    s.checkedAt = Date()
    switch r {
    case let .success(out):
      s.document = out.document
      s.elapsedMs = out.elapsedMs
      log("hooks.status \(verdict.logDescription) kod \(out.exitCode), \(out.elapsedMs) ms")
    case .failure:
      s.document = nil
      s.elapsedMs = nil
      log("hooks.status \(verdict.logDescription)")
    }
    snapshot = s
    if again { again = false; recheck() }
  }

  // MARK: zapis na prośbę użytkownika (karta „Zaktualizuj hooki”, kreator krok 2)

  /// Podgląd `hooks install --dry-run --json --node <own> [--codex]` (diff, `summary`, `expect`); wynik na wątku głównym.
  func preview(_ completion: @escaping (Result<DaemonCLIOutput<HooksDocument>, DaemonCLIFailure>) -> Void) {
    run(.install(dryRun: true, expect: nil, codex: codexSelected()), completion)
  }

  /// Zapis `hooks install --json --expect <sha> --node <own> [--codex]` (`expect` z podglądu, K0-15a), potem nowe
  /// `status`. `changed-since-preview` (exit 1) wraca jako dokument — wołający robi jeden ponowny podgląd (D3 §4.8).
  func update(expect: String, _ completion: @escaping (Result<DaemonCLIOutput<HooksDocument>, DaemonCLIFailure>) -> Void) {
    run(.install(dryRun: false, expect: expect, codex: codexSelected())) { [weak self] r in
      completion(r)
      self?.recheck()
    }
  }

  private func run(_ call: HooksCall, _ completion: @escaping (Result<DaemonCLIOutput<HooksDocument>, DaemonCLIFailure>) -> Void) {
    guard let cli else { completion(.failure(.launchFailed("no-supervisor"))); return }
    queue.async {
      let r = cli.hooks(call)
      DispatchQueue.main.async {
        switch r {
        case let .success(out): log("hooks.install result=\(out.document.result.rawValue) kod \(out.exitCode), \(out.elapsedMs) ms")
        case let .failure(f): log("hooks.install \(f.logDescription)")
        }
        completion(r)
      }
    }
  }

  // MARK: obserwatorzy

  /// Obserwator zmian migawki (wątek główny); od razu dostaje bieżącą migawkę.
  @discardableResult
  func observe(_ f: @escaping (HooksSnapshot) -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    f(snapshot)
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }
}
