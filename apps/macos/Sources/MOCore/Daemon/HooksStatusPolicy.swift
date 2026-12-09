// Polityka hooków przy starcie (D3 v2 §4.8, D27; D5 v2 §2.6, §3.4; K0-16, K0-15a, K0-15d, K0-15e): wynik
// `dockd hooks status --json` → stan aplikacji. Czysta funkcja (bez procesów i UserDefaults), testy:
// `HooksStatusPolicyTests`.
//
//   `result`         | stan D3        | co widać
//   ok               | aktualne       | nic (Stan OK)
//   outdated         | nieaktualne    | kropka na ikonie + karta „Zaktualizuj hooki” (podgląd z diffem → zapis z `--expect`)
//   not-installed    | brak / pominięte (`hooks.skipped`) | brak: kreator krok 2 albo „Zainstaluj hooki” w Stanie;
//                    |                | pominięte: tylko INFO, bez kropki (świadomy wybór ≠ awaria, K0-16)
//   broken           | błąd           | Stan FAIL z `error.message`, przyciski wg `error.code` (jak krok 2)
//   brak JSON, `schema` ≠ 1, `exitCode` niezgodny, sprzeczny dokument | błąd | „błąd kontraktu — zaktualizuj moduleONE”
//
// Kontrola krzyżowa dokumentu `ok` (CLI liczy plan z naszym `--node`, więc `launcher` opisuje stan PO zapisie):
// `launcher.node` ≠ nasz node, plik `new`/`change`/`delete` albo launcher `new`/`change` → `nieaktualne` (zapis
// `install --node <own>` to naprawi); `nodeOk`/`shimOk` fałszywe → `błąd` (tak rozstrzyga CLI, WP1-C8: karta
// „Zaktualizuj hooki” byłaby bez skutku). Ostrzeżenia `warnings[].code` nie zmieniają stanu — każde to osobny
// wiersz Stanu. Wartość do `--expect` = pole `expect` (K0-15a), nigdy `files[].before.sha256`; karta i tak robi
// podgląd `install --dry-run` przed zapisem (D3 §4.8), a `status` liczy ten sam plan (D5 §2.7).
// Automatycznej instalacji nie ma (D5 §3.4: brak cichej naprawy) — polityka tylko opisuje.
import Foundation

/// Stan hooków w aplikacji (D3 v2 §4.8).
public enum HooksState: String, Equatable, Sendable, CaseIterable {
  /// aktualne
  case current
  /// nieaktualne — kropka + karta „Zaktualizuj hooki”
  case outdated
  /// brak — kreator krok 2 albo „Zainstaluj hooki” w Stanie
  case missing
  /// pominięte świadomie (`hooks.skipped`) — INFO, bez kropki
  case skipped
  /// błąd — Stan FAIL
  case failed

  /// Nazwa z D3 (log, Stan).
  public var label: String {
    switch self {
    case .current: return "aktualne"
    case .outdated: return "nieaktualne"
    case .missing: return "brak"
    case .skipped: return "pominięte"
    case .failed: return "błąd"
    }
  }
}

/// Dlaczego `nieaktualne`.
public enum HooksOutdatedReason: Equatable, Sendable {
  /// CLI zgłosiło `outdated`.
  case reported
  /// Plik ustawień, który `install` by zmienił (`new`/`change`/`delete`) — cel (`claude`/`codex`) i ścieżka do Stanu.
  case file(target: String?, path: String, status: HooksFileStatus)
  /// Launcher `new`/`change` (np. przeniesienie aplikacji, M-05).
  case launcher(HooksLauncherStatus)
  /// `launcher.node` ≠ node aplikacji.
  case otherNode

  var logName: String {
    switch self {
    case .reported: return "reported"
    case let .file(target, _, status): return "file-\(target ?? "?")-\(status.rawValue)"
    case let .launcher(s): return "launcher-\(s.rawValue)"
    case .otherNode: return "other-node"
    }
  }
}

/// Dlaczego `błąd`.
public enum HooksFailure: Equatable, Sendable {
  /// `result: broken` — odmowa planu, uszkodzony plik, ręcznie zmieniony launcher, inna wersja shima (`error.code`).
  case broken(DaemonCLIErrorInfo?)
  /// `status` skończył się dokumentem błędu (`refused`/`error`: np. `node-missing`, `node-too-old`, błąd użycia).
  case refused(DaemonCLIErrorInfo?)
  /// Launcher bez działającego node albo shima mimo `ok` (sprzeczność; CLI dałoby `broken`).
  case launcher(nodeOk: Bool, shimOk: Bool)
  /// Dokument sprzeczny z kontraktem (`command` ≠ `status`, wynik spoza `status`, `exitCode` ≠ wynikowi, brak
  /// `launcher` przy `ok`/`outdated`) — nazwa pola.
  case contract(String)
  /// CLI nie dało dokumentu (`DaemonCLIFailure`: start, limit, sygnał, JSON, `exitCode`).
  case cli(DaemonCLIFailure)

  /// „Błąd kontraktu z demonem — zaktualizuj moduleONE” (D3 v2 §4.8).
  public var updateApp: Bool {
    switch self {
    case .contract: return true
    case let .cli(f): return f.isContract
    case .broken, .refused, .launcher: return false
    }
  }

  /// `error.code` dla przycisków (D5 v2 §3.3 pkt 2: `legacy-other-file`/`duplicate-set` → wykonanie `hint`, …).
  public var errorInfo: DaemonCLIErrorInfo? {
    switch self {
    case let .broken(e), let .refused(e): return e
    case .launcher, .contract, .cli: return nil
    }
  }

  var logName: String {
    switch self {
    case let .broken(e): return "broken(\(e?.code ?? "-"))"
    case let .refused(e): return "refused(\(e?.kind ?? "-")/\(e?.code ?? "-"))"
    case let .launcher(n, s): return "launcher(nodeOk=\(n), shimOk=\(s))"
    case let .contract(f): return "contract(\(f))"
    case let .cli(f): return f.logDescription
    }
  }
}

/// Werdykt dla menu i Stanu.
public struct HooksVerdict: Equatable, Sendable {
  public var state: HooksState
  /// Tylko przy `outdated` (co najmniej jeden powód).
  public var outdatedReasons: [HooksOutdatedReason]
  /// Tylko przy `failed`.
  public var failure: HooksFailure?
  /// `result` dokumentu (nil, gdy CLI nie dało dokumentu).
  public var result: HooksResult?
  /// Wartość do `--expect` z dokumentu `status` (K0-15a); nil przy `broken`/błędzie.
  public var expect: String?
  /// Osobne wiersze Stanu (`shim-silent`, `claude-missing`, `claude-too-old`, `daemon-down`, …), stanu nie zmieniają.
  public var warnings: [DaemonWarning]

  public init(state: HooksState, outdatedReasons: [HooksOutdatedReason] = [], failure: HooksFailure? = nil,
              result: HooksResult? = nil, expect: String? = nil, warnings: [DaemonWarning] = []) {
    self.state = state
    self.outdatedReasons = outdatedReasons
    self.failure = failure
    self.result = result
    self.expect = expect
    self.warnings = warnings
  }

  /// Kropka na ikonie paska menu (K0-16): wyłącznie `nieaktualne`.
  public var badge: Bool { state == .outdated }

  /// Linia logu: stan, wynik, powody, kody ostrzeżeń — bez ścieżek, `summary`, `message` i diffu.
  public var logDescription: String {
    var s = "\(state.label) result=\(result?.rawValue ?? "-")"
    if !outdatedReasons.isEmpty { s += " powody=\(outdatedReasons.map(\.logName).joined(separator: ","))" }
    if let f = failure { s += " błąd=\(f.logName)" }
    if !warnings.isEmpty { s += " ostrzeżenia=\(warnings.map(\.code).joined(separator: ","))" }
    return s
  }
}

public enum HooksStatusPolicy {
  /// Wynik wywołania `hooks status` → werdykt. `skipped` = `Flags.hooksSkipped`; `ownNode` = node aplikacji (ten sam,
  /// który poszedł w `--node`).
  public static func evaluate(_ outcome: Result<HooksDocument, DaemonCLIFailure>, skipped: Bool,
                              ownNode: String?) -> HooksVerdict {
    switch outcome {
    case let .success(d): return evaluate(document: d, skipped: skipped, ownNode: ownNode)
    case let .failure(f): return HooksVerdict(state: .failed, failure: .cli(f))
    }
  }

  public static func evaluate(document d: HooksDocument, skipped: Bool, ownNode: String?) -> HooksVerdict {
    var v = HooksVerdict(state: .failed, result: d.result, expect: d.expect, warnings: d.warnings)
    func fail(_ f: HooksFailure) -> HooksVerdict {
      var x = v
      x.state = .failed
      x.failure = f
      x.expect = nil
      return x
    }
    guard d.schema == DAEMON_JSON_SCHEMA else { return fail(.contract("schema")) }
    guard d.command == .status else { return fail(.contract("command")) }
    guard d.result.allowedExitCodes.contains(d.exitCode) else { return fail(.contract("exitCode")) }

    switch d.result {
    case .refused, .error:
      return fail(.refused(d.error))
    case .broken:
      return fail(.broken(d.error))
    case .notInstalled:
      v.state = skipped ? .skipped : .missing
      return v
    case .outdated, .ok:
      guard let l = d.launcher else { return fail(.contract("launcher")) }
      // `ok` wymaga `nodeOk && shimOk` (§2.6); bez tego zapis nic nie naprawi — błąd, jak `broken` w CLI. Przy
      // `outdated` decyduje CLI (sprawdza zmiany przed launcherem), więc tu bez tej kontroli.
      if d.result == .ok, !(l.nodeOk && l.shimOk) { return fail(.launcher(nodeOk: l.nodeOk, shimOk: l.shimOk)) }
      var reasons: [HooksOutdatedReason] = d.result == .outdated ? [.reported] : []
      for f in d.files where f.status == .new || f.status == .change || f.status == .delete {
        reasons.append(.file(target: f.target, path: f.path, status: f.status))
      }
      if let s = l.status, s == .new || s == .change { reasons.append(.launcher(s)) }
      if let own = ownNode, l.node != own { reasons.append(.otherNode) }
      if reasons.isEmpty {
        v.state = .current
      } else {
        v.state = .outdated
        v.outdatedReasons = reasons
      }
      return v
    case .preview, .installed, .unchanged, .uninstalled, .nothingToRemove:
      return fail(.contract("result"))
    }
  }
}
