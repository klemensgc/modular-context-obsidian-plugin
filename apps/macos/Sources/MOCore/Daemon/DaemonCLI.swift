// CLI demona z aplikacji (D3 v2 §4.2, §4.8; D5 v2 §3.2; K0-01, K0-15, K0-15e, K0-14): `dockd hooks …` i
// `dockd config …` uruchamiane **tym samym** `node` i `dockd.cjs`, tym samym env (lista dozwolona K0-03b z powłoki
// logowania + `MC_DOCK_SUPERVISOR`; w testach także ten sam `extraEnv`) i tym samym `cwd` (= HOME) co demon pod
// nadzorcą — dlatego jedyny publiczny inicjalizator bierze je z `DaemonSupervisor` (inaczej CLI i demon
// zobaczyłyby inny `<dir>` albo port, R-11). Bez powłoki, zawsze `--json`, limit 15 s, stdout do 4 MiB
// (`BoundedProcess`: stdin i stderr = /dev/null, po limicie SIGKILL). `install` i `status` zawsze z `--node`
// = własny node (K0-01); `--codex` podaje wołający, ten sam dla `status` i `install` (K0-15e).
//
// Wynik: dokument kontraktu (`DaemonJSON`) + kod procesu. `exitCode` z JSON musi równać się kodowi procesu
// (`BoundedResult.exit`), a `command` dokumentu — wywołanej podkomendzie; inaczej błąd kontraktu (D5 v2 §3.2).
// Wywołanie blokuje do 15 s — nigdy z wątku głównego. Do logu tylko klasy (`logDescription`), nigdy stdout.
import Foundation

/// Uruchomienie polecenia z limitami (produkcja: `BoundedProcess`; testy: atrapa bez procesów).
public protocol DaemonCLIRunner: Sendable {
  func run(executable: String, arguments: [String], environment: [String: String], cwd: String,
           timeoutMs: Int, maxBytes: Int) -> BoundedResult
}

/// `BoundedProcess.run` (D3 v2 §4.2: bez powłoki, limit czasu i rozmiaru stdout).
public struct BoundedProcessRunner: DaemonCLIRunner {
  public init() {}

  public func run(executable: String, arguments: [String], environment: [String: String], cwd: String,
                  timeoutMs: Int, maxBytes: Int) -> BoundedResult {
    BoundedProcess.run(executable: executable, arguments: arguments, environment: environment, cwd: cwd,
                       timeoutMs: timeoutMs, maxBytes: maxBytes)
  }
}

/// Dlaczego wywołanie CLI nie dało dokumentu kontraktu (klasy, bez treści).
public enum DaemonCLIFailure: Error, Equatable, Sendable {
  /// Proces nie wystartował (klasa błędu `errorClass`, np. brak `Contents/Helpers/node`).
  case launchFailed(String)
  /// 15 s bez końca wyjścia (SIGKILL).
  case timeout
  /// stdout > 4 MiB (SIGKILL).
  case tooBig
  /// Proces zakończony sygnałem.
  case signal(Int32)
  /// Proces nie skończył się mimo SIGKILL.
  case noExit
  /// stdout nie jest dokumentem kontraktu (`exit` = kod procesu).
  case decode(DaemonJSONError, exit: Int32)
  /// `exitCode` w JSON ≠ kod procesu.
  case exitMismatch(json: Int, process: Int32)
  /// Zły argument wywołania po stronie aplikacji (`expect`, `hint`, klucz `config set`) — nic nie uruchomiono.
  case badInput(String)

  /// Błąd kontraktu z demonem → „Zaktualizuj moduleONE” (D3 v2 §4.8): brak JSON, `schema` ≠ 1, zły dokument,
  /// `exitCode` niezgodny. Pozostałe klasy to awaria uruchomienia, nie rozjazd wersji.
  public var isContract: Bool {
    switch self {
    case .decode, .exitMismatch: return true
    case .launchFailed, .timeout, .tooBig, .signal, .noExit, .badInput: return false
    }
  }

  /// Klasa do logu (bez treści).
  public var logDescription: String {
    switch self {
    case let .launchFailed(c): return "launch-failed(\(c))"
    case .timeout: return "timeout"
    case .tooBig: return "too-big"
    case let .signal(s): return "signal-\(s)"
    case .noExit: return "no-exit"
    case let .decode(e, exit): return "contract(\(e), kod \(exit))"
    case let .exitMismatch(json, process): return "contract(exitCode \(json) ≠ kod \(process))"
    case let .badInput(what): return "bad-input(\(what))"
    }
  }
}

/// Udane wywołanie: dokument i kod procesu (równy `exitCode` dokumentu).
public struct DaemonCLIOutput<Document> {
  public var document: Document
  public var exitCode: Int32
  public var elapsedMs: Int

  public init(document: Document, exitCode: Int32, elapsedMs: Int) {
    self.document = document
    self.exitCode = exitCode
    self.elapsedMs = elapsedMs
  }
}

extension DaemonCLIOutput: Equatable where Document: Equatable {}
extension DaemonCLIOutput: Sendable where Document: Sendable {}

/// `dockd hooks …` (D3 v2 §4.8; flagi K0-15, tabela D5 v2 §2.1).
public enum HooksCall: Equatable, Sendable {
  /// `hooks status --json --node <own> [--codex]` — przy każdym starcie (K0-16).
  case status(codex: Bool)
  /// `hooks install --json [--dry-run] [--expect <sha>] --node <own> [--codex]` — podgląd i zapis.
  case install(dryRun: Bool, expect: String?, codex: Bool)
  /// `hooks uninstall --json [--dry-run] [--expect <sha>]` (Codex sprzątany zawsze, 1:1).
  case uninstall(dryRun: Bool, expect: String?)
  /// `error.hint` (argv bez nazwy programu, np. `hooks uninstall --only claude --claude-settings <plik>`) z doklejonym
  /// `--json` i `--dry-run` albo `--expect`.
  case hint([String], dryRun: Bool, expect: String?)
}

/// Przypisanie `klucz=wartość` dla `dockd config set` (pusta wartość = usuń klucz, D5 v2 §8.3).
public struct ConfigAssignment: Equatable, Sendable {
  public var key: String
  public var value: String

  public init(_ key: String, _ value: String) {
    self.key = key
    self.value = value
  }
}

/// `dockd config …` (D5 v2 §8.3). `bins.*` i `nodePath` tylko przy zatrzymanym demonie (K0-14).
public enum ConfigCall: Equatable, Sendable {
  case get
  case set([ConfigAssignment])
}

public struct DaemonCLI: Sendable {
  /// Limit czasu wywołania (D3 v2 §4.2, D5 v2 §3.2: sonda serwera 2 × 0,5 s, `CLAUDE_CONFIG_DIR` ≤3 s, blokada ≤2 s).
  public static let timeoutMs = 15_000
  /// Limit stdout.
  public static let maxBytes = 4 * 1024 * 1024
  /// Najwięcej elementów `hint` i bajtów jednego elementu (argv z dokumentu demona).
  static let hintMaxItems = 16
  static let argMaxBytes = 4096

  public let location: DaemonLocation
  public let environment: [String: String]
  public let cwd: String
  let runner: DaemonCLIRunner
  let timeoutMs: Int
  let maxBytes: Int

  /// Ten sam node, `dockd.cjs`, env i `cwd` co demon pod nadzorcą (D3 v2 §4.2, WP2-05).
  public init(supervisor: DaemonSupervisor) {
    self.init(location: supervisor.location, environment: supervisor.environment, cwd: supervisor.cwd)
  }

  /// Pełny inicjalizator — `internal`: dowolny env i atrapy wyłącznie w testach (jak `extraEnv`, K0-37).
  init(location: DaemonLocation, environment: [String: String], cwd: String,
       runner: DaemonCLIRunner = BoundedProcessRunner(), timeoutMs: Int = DaemonCLI.timeoutMs,
       maxBytes: Int = DaemonCLI.maxBytes) {
    self.location = location
    self.environment = environment
    self.cwd = cwd
    self.runner = runner
    self.timeoutMs = timeoutMs
    self.maxBytes = maxBytes
  }

  // MARK: argv

  /// Argumenty po `dockd.cjs` (bez node i bez `dockd.cjs`).
  public func arguments(_ call: HooksCall) throws -> [String] {
    switch call {
    case let .status(codex):
      return ["hooks", "status", "--json", "--node", location.node] + (codex ? ["--codex"] : [])
    case let .install(dryRun, expect, codex):
      return ["hooks", "install", "--json"] + (dryRun ? ["--dry-run"] : []) + (try expectArgs(expect))
        + ["--node", location.node] + (codex ? ["--codex"] : [])
    case let .uninstall(dryRun, expect):
      return ["hooks", "uninstall", "--json"] + (dryRun ? ["--dry-run"] : []) + (try expectArgs(expect))
    case let .hint(hint, dryRun, expect):
      try DaemonCLI.checkHint(hint)
      var a = hint + ["--json"] + (dryRun ? ["--dry-run"] : []) + (try expectArgs(expect))
      if hint[1] == "install", !hint.contains("--node") { a += ["--node", location.node] }   // K0-01
      return a
    }
  }

  public func arguments(_ call: ConfigCall) throws -> [String] {
    switch call {
    case .get:
      return ["config", "get", "--json"]
    case let .set(pairs):
      guard !pairs.isEmpty else { throw DaemonCLIFailure.badInput("config-set-empty") }
      return try ["config", "set"] + pairs.map { p in
        guard DaemonCLI.isConfigKey(p.key), DaemonCLI.isArg(p.value) else { throw DaemonCLIFailure.badInput("config-key") }
        return "\(p.key)=\(p.value)"
      } + ["--json"]
    }
  }

  private func expectArgs(_ expect: String?) throws -> [String] {
    guard let e = expect else { return [] }
    guard DaemonJSON.isSha256Hex(e) else { throw DaemonCLIFailure.badInput("expect") }
    return ["--expect", e]
  }

  /// `hint` z dokumentu: `hooks install|uninstall …`, bez flag, które dokleja aplikacja, w granicach rozmiaru.
  static func checkHint(_ hint: [String]) throws {
    let own: Set<String> = ["--json", "--dry-run", "--expect"]
    guard hint.count >= 2, hint.count <= hintMaxItems, hint[0] == "hooks", hint[1] == "install" || hint[1] == "uninstall",
          hint.allSatisfy({ !$0.isEmpty && isArg($0) && !own.contains($0) && !$0.hasPrefix("--expect=") }) else {
      throw DaemonCLIFailure.badInput("hint")
    }
  }

  /// Element argv: bez NUL, ≤ 4096 B (pusta wartość dozwolona tylko w `config set`, gdzie znaczy „usuń”).
  static func isArg(_ s: String) -> Bool { s.utf8.count <= argMaxBytes && !s.utf8.contains(0) }

  /// Klucz `config set`: `[A-Za-z0-9.]`, nie zaczyna się od `-` (D5 v2 §8.3: `owner.name`, `bins.claude`, …).
  static func isConfigKey(_ k: String) -> Bool {
    !k.isEmpty && k.utf8.count <= 64 && k.utf8.allSatisfy { c in
      (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x2E
    }
  }

  // MARK: wywołania (blokują ≤ 15 s — nie z wątku głównego)

  public func hooks(_ call: HooksCall) -> Result<DaemonCLIOutput<HooksDocument>, DaemonCLIFailure> {
    let args: [String]
    do { args = try arguments(call) } catch { return .failure(error as? DaemonCLIFailure ?? .badInput("argv")) }
    let sub = HooksCommand(rawValue: args[1])
    return execute(args, decode: { data in
      let d = try HooksDocument.decode(data)
      // Dokument innej podkomendy = rozjazd kontraktu (nil dopuszczalne tylko przy błędzie użycia).
      if let c = d.command, c != sub { throw DaemonJSONError.badValue("command") }
      if d.command == nil, d.result != .refused, d.result != .error { throw DaemonJSONError.missing("command") }
      return d
    }, exitOf: \.exitCode)
  }

  public func config(_ call: ConfigCall) -> Result<DaemonCLIOutput<ConfigDocument>, DaemonCLIFailure> {
    let args: [String]
    do { args = try arguments(call) } catch { return .failure(error as? DaemonCLIFailure ?? .badInput("argv")) }
    return execute(args, decode: { try ConfigDocument.decode($0) }, exitOf: \.exitCode)
  }

  private func execute<D>(_ args: [String], decode: (Data) throws -> D,
                          exitOf: (D) -> Int) -> Result<DaemonCLIOutput<D>, DaemonCLIFailure> {
    let t0 = DispatchTime.now().uptimeNanoseconds
    let r = runner.run(executable: location.node, arguments: [location.dockd] + args, environment: environment,
                       cwd: cwd, timeoutMs: timeoutMs, maxBytes: maxBytes)
    let ms = Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
    if let e = r.error { return .failure(.launchFailed(e)) }
    if r.timedOut { return .failure(.timeout) }
    if r.truncated { return .failure(.tooBig) }
    guard let exit = r.exit else { return .failure(.noExit) }
    let code: Int32
    switch exit {
    case let .code(c): code = c
    case let .signal(s): return .failure(.signal(s))
    }
    let doc: D
    do { doc = try decode(r.stdout) } catch {
      return .failure(.decode(error as? DaemonJSONError ?? .notJSON, exit: code))
    }
    guard exitOf(doc) == Int(code) else { return .failure(.exitMismatch(json: exitOf(doc), process: code)) }
    return .success(DaemonCLIOutput(document: doc, exitCode: code, elapsedMs: ms))
  }
}
