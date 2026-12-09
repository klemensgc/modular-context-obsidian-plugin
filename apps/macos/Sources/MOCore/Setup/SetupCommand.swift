// Zamknięta lista wywołań silnika `modularos-setup` z aplikacji (WP-ENABLER §2.3, §7 pkt 5, §8 zagrożenie 5):
// każde wywołanie to przypadek `SetupInvocation` → argv (argumenty w argv, bez powłoki), identyfikatory wyłącznie
// z zamkniętych zbiorów (`SetupStepID`, `SetupConsentID`), ścieżki po walidacji z §3. Aplikacja nigdy nie woła
// `run` (tryb rozmowy w Terminalu) i nigdy nie ustawia `MO_SETUP_ASSUME_TTY`.
//
// Lokalizacja silnika: `Contents/Resources/enabler/bin/modularos-setup` własnego bundla (K-1), a w trybie deweloperskim
// wyłącznie ścieżka podana jawnie (bez szukania w `PATH`). `SetupEngineClient` skleja wywołanie z procesem
// (`SetupProcessRunning`), dzielnikiem wierszy i dekoderem: zdarzenia na żywo i wynik z regułą `end.exit`.
import Foundation

/// Klucz `config get|set` (§2.3).
public enum SetupConfigKey: String, CaseIterable, Equatable, Sendable {
  case vaultPath = "vault.path"
  case repo
  case repoDir = "repo.dir"
  /// Gałąź klonu (K-6, etap 2): `config get|set repo.branch <nazwa>`.
  case repoBranch = "repo.branch"
}

/// Granice skanu WhatsApp z kreatora (K-2; ekstraktor ma własne, twardsze limity).
public enum SetupScanLimits {
  public static let maxChats = 20
  public static let defaultDays = 30
  public static let maxDays = 365
  public static let maxChatName = 200
}

/// Zamknięta lista wywołań silnika z aplikacji.
public enum SetupInvocation: Equatable, Sendable {
  case check(SetupPhaseScope, only: [SetupStepID])
  case plan(SetupPhaseScope)
  /// `eventsFile` tylko dla treści pliku `.command` (Terminal); aplikacja sama woła z `--json`.
  case fix([SetupStepID], dryRun: Bool)
  case undo(SetupStepID, dryRun: Bool)
  case ledger
  case consentCatalog
  case consentList
  case consentSet(SetupConsentID, on: Bool, paths: [String], source: SetupConsentSource)
  case configGet(SetupConfigKey)
  /// Wartość musi wcześniej przejść `SetupInvocation.configSet(_:value:rule:)`.
  case configSet(SetupConfigKey, value: String)
  case version
  /// `builder prepare --json [--dry-run]` (K-2): starter budowniczego w vaulcie, `zgody-do-vaulta.sh`, spis plików.
  case builderPrepare(dryRun: Bool)
  /// `builder stop` (K-2): plik STOP w vaulcie, kod 0.
  case builderStop
  /// `scan whatsapp --list --json` (K-2): po jednym zdarzeniu `chat` na rozmowę.
  case scanWhatsAppList
  /// `scan whatsapp --chat <nazwa>… --days <n> --json [--dry-run]` (K-2).
  case scanWhatsApp(chats: [String], days: Int, dryRun: Bool)

  /// Wywołanie zwraca NDJSON v1 (`--json`) — wynik czyta `SetupTranscript`.
  public var isJSON: Bool {
    switch self {
    case .check, .plan, .fix, .undo, .ledger, .consentCatalog, .consentList, .builderPrepare, .scanWhatsAppList,
         .scanWhatsApp: return true
    case .consentSet, .configGet, .configSet, .version, .builderStop: return false
    }
  }

  /// Wywołanie może zmienić Maca (nie „na sucho”) — okno pokazuje wcześniej podgląd.
  public var changesSystem: Bool {
    switch self {
    case let .fix(_, dry), let .undo(_, dry): return !dry
    default: return false
    }
  }

  /// argv bez nazwy programu. Złe wejście = błąd, nic nie jest uruchamiane.
  public func arguments() throws -> [String] {
    switch self {
    case let .check(phase, only):
      var a = ["check", "--json", "--phase", phase.rawValue]
      if !only.isEmpty { a += ["--only", SetupInvocation.uniq(only).map(\.rawValue).joined(separator: ",")] }
      return a
    case let .plan(phase):
      return ["plan", "--json", "--phase", phase.rawValue]
    case let .fix(ids, dry):
      guard !ids.isEmpty else { throw SetupInvocationError.noSteps }
      return ["fix"] + SetupInvocation.uniq(ids).map(\.rawValue) + ["--json"] + (dry ? ["--dry-run"] : [])
    case let .undo(id, dry):
      return ["undo", id.rawValue, "--json"] + (dry ? ["--dry-run"] : [])
    case .ledger:
      return ["ledger", "--json"]
    case .consentCatalog:
      return ["consent", "catalog", "--json"]
    case .consentList:
      return ["consent", "list", "--json"]
    case let .consentSet(id, on, paths, source):
      guard id.isAvailable else { throw SetupInvocationError.unavailableConsent(id.rawValue) }
      if !id.takesFolders && !paths.isEmpty { throw SetupInvocationError.foldersNotAllowed }
      if id.takesFolders && on && paths.isEmpty { throw SetupInvocationError.badValue }
      guard paths.count <= SetupFolderRule.maxFolders else { throw SetupInvocationError.badValue }
      var a = ["consent", "set", id.rawValue, on ? "on" : "off"]
      for p in paths {
        guard p.hasPrefix("/"), !SetupFolderRule.hasBadCharacters(p) else { throw SetupInvocationError.badValue }
        a += ["--path", p]
      }
      return a + ["--source", source.rawValue]
    case let .configGet(key):
      return ["config", "get", key.rawValue]
    case let .configSet(key, value):
      guard !value.isEmpty, !value.hasPrefix("-"), !SetupFolderRule.hasBadCharacters(value) else {
        throw SetupInvocationError.badValue
      }
      switch key {
      case .repo: guard SetupInvocation.isRepoSlug(value) else { throw SetupInvocationError.badValue }
      case .repoBranch: guard SetupInvocation.isBranchName(value) else { throw SetupInvocationError.badValue }
      case .vaultPath, .repoDir: guard value.hasPrefix("/") else { throw SetupInvocationError.badValue }
      }
      return ["config", "set", key.rawValue, value]
    case .version:
      return ["version"]
    case let .builderPrepare(dry):
      return ["builder", "prepare", "--json"] + (dry ? ["--dry-run"] : [])
    case .builderStop:
      return ["builder", "stop"]
    case .scanWhatsAppList:
      return ["scan", "whatsapp", "--list", "--json"]
    case let .scanWhatsApp(chats, days, dry):
      guard !chats.isEmpty, chats.count <= SetupScanLimits.maxChats,
            (1...SetupScanLimits.maxDays).contains(days) else { throw SetupInvocationError.badValue }
      var a = ["scan", "whatsapp"]
      var seen = Set<String>()
      for c in chats {
        guard !c.isEmpty, c.count <= SetupScanLimits.maxChatName, !SetupFolderRule.hasBadCharacters(c),
              seen.insert(c).inserted else { throw SetupInvocationError.badValue }
        // `--chat=<nazwa>` byłoby pewniejsze przy nazwie od „-”, ale K-2 obiecuje `--chat <nazwa>`; nazwa od „-”
        // trafia jako osobny argument po `--chat`, więc silnik nie weźmie jej za flagę.
        a += ["--chat", c]
      }
      return a + ["--days", String(days), "--json"] + (dry ? ["--dry-run"] : [])
    }
  }

  /// `config set` po walidacji: `vault.path` i `repo.dir` jak ścieżka vaulta (§5.3), `repo` = `właściciel/nazwa`.
  public static func configSet(_ key: SetupConfigKey, value: String, rule: SetupFolderRule) throws -> SetupInvocation {
    switch key {
    case .repo:
      guard isRepoSlug(value) else { throw SetupPathError.badRepo }
      return .configSet(.repo, value: value)
    case .vaultPath:
      return .configSet(.vaultPath, value: try SetupVaultPath.check(value, rule: rule).path)
    case .repoDir:
      return .configSet(.repoDir, value: try rule.insideHome(value))
    case .repoBranch:
      guard isBranchName(value) else { throw SetupPathError.badRepo }
      return .configSet(.repoBranch, value: value)
    }
  }

  /// Nazwa gałęzi gita w bezpiecznym podzbiorze (litery, cyfry, `-._/`, bez `..`, `//`, `-` i `/` na brzegach).
  public static func isBranchName(_ s: String) -> Bool {
    guard !s.isEmpty, s.count <= 120, !s.hasPrefix("-"), !s.hasPrefix("/"), !s.hasSuffix("/"), !s.hasSuffix("."),
          !s.contains(".."), !s.contains("//"), !s.hasSuffix(".lock") else { return false }
    return s.unicodeScalars.allSatisfy { u in
      u.value < 0x80 && (CharacterSet.alphanumerics.contains(u) || "-._/".unicodeScalars.contains(u))
    }
  }

  /// `właściciel/nazwa` jak w GitHubie (bez `..`, bez `-` na początku).
  public static func isRepoSlug(_ s: String) -> Bool {
    let parts = s.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    let owner = parts[0], name = parts[1]
    func ok(_ p: Substring, _ extra: String) -> Bool {
      guard !p.isEmpty, p.count <= 100, p.first != "-", p != ".", p != ".." else { return false }
      return p.unicodeScalars.allSatisfy { u in
        (u.value < 0x80 && (CharacterSet.alphanumerics.contains(u) || extra.unicodeScalars.contains(u)))
      }
    }
    return ok(owner, "-") && ok(name, "-._")
  }

  private static func uniq(_ ids: [SetupStepID]) -> [SetupStepID] {
    var seen = Set<SetupStepID>()
    return ids.filter { seen.insert($0).inserted }
  }
}

public enum SetupInvocationError: Error, Equatable, Sendable {
  case noSteps
  case badValue
  case foldersNotAllowed
  case unavailableConsent(String)
}

// MARK: - vault

/// Ostrzeżenie przy miejscu vaulta (§5.3: synchronizacja i zgody macOS).
public enum SetupVaultWarning: String, CaseIterable, Equatable, Sendable {
  case iCloud
  case desktop
  case documents
}

/// Sprawdzona ścieżka vaulta.
public struct SetupVaultPath: Equatable, Sendable {
  public var path: String
  public var warnings: [SetupVaultWarning]

  /// Domyślna propozycja kreatora (§5.3, Q-E10): `~/Vaults/<nazwa>`.
  public static func suggested(home: String, name: String) -> String {
    let safe = name.unicodeScalars.filter { !SetupFolderRule.hasBadCharacters(String($0)) && $0 != "/" && $0 != ":" }
    var n = String(safe).trimmingCharacters(in: .whitespaces)
    while n.hasPrefix(".") || n.hasPrefix("-") { n.removeFirst() }
    if n.isEmpty { n = "My vault" }
    return SetupFolderRule.clean(home + "/Vaults/" + n)
  }

  /// Vault: wewnątrz `~`, nie `~`, poza zakazanymi (z wyjątkiem iCloud Drive w `~/Library/Mobile Documents`,
  /// które jest dozwolone z ostrzeżeniem); Biurko i Dokumenty z ostrzeżeniem.
  public static func check(_ raw: String, rule: SetupFolderRule) throws -> SetupVaultPath {
    let icloud = SetupFolderRule.clean(rule.home + "/Library/Mobile Documents")
    let p: String
    do {
      p = try rule.insideHome(raw)
    } catch SetupPathError.forbidden(let what) {
      // iCloud Drive leży pod ~/Library — jedyny dozwolony wyjątek.
      var s = raw
      if s.hasPrefix("~/") { s = rule.home + String(s.dropFirst(1)) }
      let c = SetupFolderRule.clean(s)
      guard what == "~/Library", SetupFolderRule.isWithin(c, icloud), c.lowercased() != icloud.lowercased() else {
        throw SetupPathError.forbidden(what)
      }
      return SetupVaultPath(path: c, warnings: [.iCloud])
    }
    var w: [SetupVaultWarning] = []
    if SetupFolderRule.isWithin(p, rule.home + "/Desktop") { w.append(.desktop) }
    if SetupFolderRule.isWithin(p, rule.home + "/Documents") { w.append(.documents) }
    return SetupVaultPath(path: p, warnings: w)
  }
}

// MARK: - lokalizacja silnika i środowisko

public enum SetupEngineLocateError: Error, Equatable, Sendable {
  /// Brak pliku w bundlu (build bez silnika).
  case notInBundle
  /// Ścieżka deweloperska nie jest absolutna albo nie jest plikiem wykonywalnym.
  case badDeveloperPath
}

public enum SetupEngineLocator {
  public static let fileName = "modularos-setup"
  /// Układ bundla K-1 (WP-ENABLER etap 2): `Contents/Resources/enabler/bin/modularos-setup`; obok leżą `../vault`
  /// (skrypty vaulta) i `../plugin` (cztery pliki wtyczki), które silnik znajduje sam.
  public static let bundlePath = "enabler/bin/" + fileName

  /// `developerPath` (tylko jawnie podana, np. z ustawień deweloperskich) ma pierwszeństwo; inaczej
  /// `<resources>/enabler/bin/modularos-setup`. Nigdy `PATH`.
  public static func locate(resourcesDirectory: URL?, developerPath: String?,
                            isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) })
    -> Result<String, SetupEngineLocateError> {
    if let d = developerPath, !d.isEmpty {
      guard d.hasPrefix("/"), !SetupFolderRule.hasBadCharacters(d), isExecutable(d) else {
        return .failure(.badDeveloperPath)
      }
      return .success(d)
    }
    guard let r = resourcesDirectory else { return .failure(.notInBundle) }
    let p = r.appendingPathComponent(bundlePath).path
    return isExecutable(p) ? .success(p) : .failure(.notInBundle)
  }

  /// Zmienne przekazywane silnikowi: lista dozwolona, `PATH` systemowy (silnik ustawia własny, §2.1).
  /// `MO_SETUP_ASSUME_TTY` nie przechodzi nigdy — aplikacja nie jest terminalem.
  public static let passedVariables = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
                                       "MO_SETUP_ROOT", "MO_SETUP_HOME", "MO_SETUP_NOW", "MO_SETUP_SANDBOX_ONLY",
                                       "MO_REPO", "MO_REPO_DIR"]

  public static func environment(from base: [String: String], mode: InstallMode = .sourceBuild) -> [String: String] {
    var env: [String: String] = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    for k in passedVariables { if let v = base[k] { env[k] = v } }
    // Tryb wynika z paczki, nigdy ze środowiska procesu.
    if let m = mode.engineMode { env["MO_SETUP_MODE"] = m }
    return env
  }
}

// MARK: - wywołanie z wyjściem na żywo

/// Wynik wywołania silnika z aplikacji.
public enum SetupEngineOutcome: Equatable, Sendable {
  /// Proces skończył się, a strumień spełnia kontrakt (`end.exit` = kod procesu).
  case finished(SetupEndEvent)
  /// Wywołanie bez `--json` (`consent set`, `config`, `version`): kod i pierwsze 4 KiB stdout.
  case plain(exit: Int32, stdout: String)
  case contract(SetupContractError)
  case process(StreamingProcessFailure)
  case invalid(SetupInvocationError)
}

/// Skleja `SetupInvocation`, proces i dekoder. Zdarzenia przychodzą na `queue` w kolejności wierszy, wynik po nich.
public final class SetupEngineClient: @unchecked Sendable {
  public let executable: String
  public let environment: [String: String]
  public let cwd: String
  public let runner: SetupProcessRunning
  public let queue: DispatchQueue

  public init(executable: String, environment: [String: String], cwd: String, runner: SetupProcessRunning,
              queue: DispatchQueue = DispatchQueue(label: "modularos.setup.engine")) {
    self.executable = executable
    self.environment = environment
    self.cwd = cwd
    self.runner = runner
    self.queue = queue
  }

  /// Limit czasu wywołania: `fix` i `undo` do 60 min (Homebrew, budowa aplikacji), reszta 60 s.
  public static func timeoutMs(_ inv: SetupInvocation) -> Int {
    switch inv {
    case let .fix(_, dry), let .undo(_, dry): return dry ? 60_000 : 60 * 60_000
    default: return 60_000
    }
  }

  @discardableResult
  public func start(_ inv: SetupInvocation, onEvent: @escaping @Sendable (SetupEvent) -> Void,
                    completion: @escaping @Sendable (SetupEngineOutcome, SetupTranscript) -> Void) -> StreamingProcessHandle? {
    let args: [String]
    do { args = try inv.arguments() } catch {
      let e = error as? SetupInvocationError ?? .badValue
      queue.async { completion(.invalid(e), SetupTranscript()) }
      return nil
    }
    let spec = StreamingProcessSpec(executable: executable, arguments: args, environment: environment, cwd: cwd,
                                    timeoutMs: SetupEngineClient.timeoutMs(inv))
    let state = Collector(json: inv.isJSON)
    return runner.start(spec, queue: queue, onChunk: { chunk in
      for e in state.take(chunk) { onEvent(e) }
    }, completion: { result in
      for e in state.flush() { onEvent(e) }
      completion(state.outcome(result), state.transcript)
    })
  }

  /// Stan jednego wywołania (dostęp tylko z `queue`).
  private final class Collector: @unchecked Sendable {
    let json: Bool
    var splitter = NDJSONLineSplitter()
    var transcript = SetupTranscript()
    var lineNo = 0
    var plain = Data()
    var stderr = Data()

    init(json: Bool) { self.json = json }

    func take(_ chunk: StreamingChunk) -> [SetupEvent] {
      if case let .stderr(e) = chunk {
        // stderr nie jest kontraktem; okno pokazuje jego koniec tylko przy kodzie 2 (bezpiecznik, złe argumenty).
        stderr.append(e)
        if stderr.count > 4096 { stderr = stderr.suffix(4096) }
        return []
      }
      guard case let .stdout(d) = chunk else { return [] }
      guard json else {
        if plain.count < 4096 { plain.append(d.prefix(4096 - plain.count)) }
        return []
      }
      return lines(splitter.feed(d))
    }

    func flush() -> [SetupEvent] {
      transcript.stderrTail = String(decoding: stderr, as: UTF8.self)
      return json ? lines(splitter.finish()) : []
    }

    private func lines(_ ls: [Data]) -> [SetupEvent] {
      var out: [SetupEvent] = []
      for l in ls {
        lineNo += 1
        let before = transcript.events.count
        transcript.append(line: l, number: lineNo)
        if transcript.events.count > before, let e = transcript.events.last { out.append(e) }
      }
      transcript.overlongLines = splitter.overlong
      transcript.overflow = splitter.overflow
      return out
    }

    func outcome(_ r: StreamingProcessResult) -> SetupEngineOutcome {
      switch r.termination {
      case let .exited(code):
        if !json { return .plain(exit: code, stdout: String(decoding: plain, as: UTF8.self)) }
        switch transcript.verify(processExit: code) {
        case let .success(e): return .finished(e)
        case let .failure(c): return .contract(c)
        }
      case let .failed(f):
        return .process(f)
      }
    }
  }
}
