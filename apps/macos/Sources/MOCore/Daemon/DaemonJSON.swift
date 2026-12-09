// Dokumenty `--json` CLI demona (D3 v2 §4.8, D5 v2 §2.5–2.6, §8.3; K0-15, K0-15a, K0-15c, K0-15d, K0-14c):
// `dockd hooks install|uninstall|status --json` i `dockd config get|set --json`. Kontrakt `schema: 1` — inny numer
// (albo brak) = „Zaktualizuj moduleONE”. Pola K0-15 dokładnie pod tymi nazwami (`result`, `exitCode`,
// `files[{path,status,diff}]`, `launcher{node,nodeOk,shim,shimOk}`, `server{ok,url}`, `claude{path,version,minOk}`,
// `error?{kind,code,hint}`, `summary`, `backups`) plus dodatki D5 v2 §2.5, z których korzysta aplikacja (`schema`,
// `command`, `dryRun`, `expect`, `launcher.status`, `warnings[].code`, `restartSessions`, `codexTrustInvalidated`,
// `health`, `legacyPythonShim`). Wartość do `--expect` = pole `expect` (suma całego planu, K0-15a), nigdy
// `files[].before.sha256`.
//
// Odczyt odporny na rozwój kontraktu (K0-15d, K0-14c): nieznane pola są ignorowane, `null` w polu opcjonalnym =
// brak (dokument błędu ma `launcher`, `server`, `claude`, `expect` = null; błąd `config` ma `config`, `via` = null).
// Ściśle: typy (bez `true` jako liczby i `1` jako wartości logicznej), słowniki `result`, `files[].status`,
// `launcher.status`, `command`, postać `expect` (64 znaki hex — trafia do argv `--expect`) i `hint` (argv napisów).
// Błąd dekodowania niesie wyłącznie ścieżkę pola, nigdy treści dokumentu (`summary`, `diff` i ścieżki plików
// nie trafiają do logu).
//
// Trasy HTTP demona dla ekranu „Stan” (K0-16a/b, WP2-16; pliki wzorcowe `api-*.json` z WP1-A5): `GET /api/health`
// (`APIHealth`), `GET /api/health?probe=1` z `X-MC-Dock: 1` (`APIHealth.probe` = sondy `dockd doctor`, linie 1:1
// przez `APIProbe.doctorLines()`), `GET /api/capabilities` (`APICapabilities`), `GET /api/agents?monitor=1`
// (`APIAgents`). Te same zasady: nieznane pola ignorowane, `null` = brak, typy ścisłe, błąd = ścieżka pola.
// Wymagane jest wyłącznie `ok` w `/api/health` i `/api/capabilities` — reszta opcjonalna, bo trasy rosną z WP1
// (`routines` dopiero od E11 → wiersz „—”, `tasks` od D7/D8). Pola puste w piaskownicy A5 (`hostList`,
// `probe.hosts.list`, `agents`, `settled`, `claudeFlags.missing`, `owner.idleMs`, `net.online`) są opcjonalne,
// a z list o treści użytkownika (`agents`: tytuły sesji i zadań, `settled`, `routines.due`) dekoder bierze
// wyłącznie liczbę elementów — tytuły nie wchodzą do modelu Stanu ani do raportu.
import Foundation

/// Wersja kontraktu JSON CLI demona (`HOOKS_JSON_SCHEMA` w `core/packages/daemon/src/hooks/render.ts`).
public let DAEMON_JSON_SCHEMA = 1

/// Dokument niezgodny z kontraktem (bez treści dokumentu — tylko ścieżka pola).
public enum DaemonJSONError: Error, Equatable, Sendable, CustomStringConvertible {
  /// stdout nie jest obiektem JSON.
  case notJSON
  /// `schema` ≠ 1 (nil: brak pola albo zły typ) → „Zaktualizuj moduleONE”.
  case schema(Int?)
  /// Wymagane pole brakuje albo jest `null`.
  case missing(String)
  /// Zły typ albo wartość spoza słownika.
  case badValue(String)

  public var description: String {
    switch self {
    case .notJSON: return "not-json"
    case let .schema(n): return "schema-\(n.map(String.init) ?? "brak")"
    case let .missing(f): return "missing(\(f))"
    case let .badValue(f): return "bad-value(\(f))"
    }
  }
}

// MARK: - słowniki

/// Podkomenda `dockd hooks` (pole `command`).
public enum HooksCommand: String, Equatable, Sendable, CaseIterable {
  case install, uninstall, status
}

/// `result` (D5 v2 §2.5): `install`/`uninstall` — `preview … error`; `status` (§2.6) — `ok … broken`.
public enum HooksResult: String, Equatable, Sendable, CaseIterable {
  case preview, installed, unchanged, uninstalled
  case nothingToRemove = "nothing-to-remove"
  case refused, error
  case ok, outdated
  case notInstalled = "not-installed"
  case broken

  /// Kod wyjścia, który kontrakt przypisuje wynikowi (§2.2, §2.6): `error` ma 1 (I/O, wyścig, blokada), 2 (błąd
  /// użycia: `kind: usage` daje `result: error`, `render.ts` `hooksJsonDocument`) albo 3 (zły JSON, zła struktura).
  public var allowedExitCodes: Set<Int> {
    switch self {
    case .preview, .installed, .unchanged, .uninstalled, .nothingToRemove, .ok: return [0]
    case .outdated, .notInstalled, .broken: return [1]
    case .refused: return [2]
    case .error: return [1, 2, 3]
    }
  }
}

/// `files[].status` (IH `FilePlan.status()`): nowy plik, zmiana, bez zmian, brak pliku, usunięcie pliku instalatora.
public enum HooksFileStatus: String, Equatable, Sendable, CaseIterable {
  case new, change, unchanged, absent, delete
}

/// `launcher.status`.
public enum HooksLauncherStatus: String, Equatable, Sendable, CaseIterable {
  case new, change, unchanged, absent
}

// MARK: - części dokumentu hooks

/// `files[].before` / `files[].after`.
public struct HooksFileSide: Equatable, Sendable {
  public var exists: Bool
  public var sha256: String?
  /// Liczba naszych wpisów.
  public var ours: Int?
  /// Liczba starych wpisów `MC_DESK_BOARD` (tylko `before`).
  public var legacy: Int?

  public init(exists: Bool, sha256: String? = nil, ours: Int? = nil, legacy: Int? = nil) {
    self.exists = exists
    self.sha256 = sha256
    self.ours = ours
    self.legacy = legacy
  }
}

/// `files[].changes` (`summarizePlan`): nazwy zdarzeń dodanych, usuniętych, podmienionych; liczniki.
public struct HooksFileChanges: Equatable, Sendable {
  public var added: [String]
  public var removed: [String]
  public var replaced: [String]
  public var legacyRemoved: Int?
  public var foreignKept: Int?

  public init(added: [String] = [], removed: [String] = [], replaced: [String] = [], legacyRemoved: Int? = nil,
              foreignKept: Int? = nil) {
    self.added = added
    self.removed = removed
    self.replaced = replaced
    self.legacyRemoved = legacyRemoved
    self.foreignKept = foreignKept
  }
}

public struct HooksFile: Equatable, Sendable {
  /// `claude` | `codex`.
  public var target: String?
  public var path: String
  public var status: HooksFileStatus
  /// Diff poddrzewa `hooks` — tylko przy `--dry-run` i zmianie; nigdy do logu.
  public var diff: String?
  public var before: HooksFileSide?
  public var after: HooksFileSide?
  public var changes: HooksFileChanges?
  /// Plik zostanie przepisany z wcięciem 2.
  public var reformat: Bool?

  public init(target: String? = nil, path: String, status: HooksFileStatus, diff: String? = nil,
              before: HooksFileSide? = nil, after: HooksFileSide? = nil, changes: HooksFileChanges? = nil,
              reformat: Bool? = nil) {
    self.target = target
    self.path = path
    self.status = status
    self.diff = diff
    self.before = before
    self.after = after
    self.changes = changes
    self.reformat = reformat
  }
}

/// `launcher` (K0-01): `<dir>/dock-hook.sh` po zapisie — `node`, `shim` i ich sprawdzenie.
public struct HooksLauncher: Equatable, Sendable {
  public var path: String?
  public var status: HooksLauncherStatus?
  public var node: String?
  public var nodeOk: Bool
  public var shim: String?
  public var shimOk: Bool

  public init(path: String? = nil, status: HooksLauncherStatus? = nil, node: String? = nil, nodeOk: Bool,
              shim: String? = nil, shimOk: Bool) {
    self.path = path
    self.status = status
    self.node = node
    self.nodeOk = nodeOk
    self.shim = shim
    self.shimOk = shimOk
  }
}

/// `server` (sonda portu tablicy); `state` ∈ `ok | none | old | stale | unknown`.
public struct HooksServer: Equatable, Sendable {
  public var ok: Bool
  public var url: String
  public var state: String?

  public init(ok: Bool, url: String, state: String? = nil) {
    self.ok = ok
    self.url = url
    self.state = state
  }
}

/// `claude` (z `/api/health` demona): ścieżka, wersja, `minOk` (≥ `MIN_CLAUDE`).
public struct HooksClaude: Equatable, Sendable {
  public var path: String?
  public var version: String?
  public var minOk: Bool?

  public init(path: String? = nil, version: String? = nil, minOk: Bool? = nil) {
    self.path = path
    self.version = version
    self.minOk = minOk
  }
}

/// `error` dokumentu `hooks` i `config`: `kind` (`refusal`, `usage`, `bad-json`, `bad-structure`, `io`, `race`,
/// `changed-since-preview`, `locked`), `code` (§2.4), `hint` = argv bez nazwy programu (tylko `hooks`), `key`
/// (tylko `config`: klucz błędu walidacji).
public struct DaemonCLIErrorInfo: Equatable, Sendable {
  public var kind: String
  public var code: String
  /// Zdanie po polsku dla człowieka (Stan); nigdy do logu.
  public var message: String?
  public var path: String?
  public var hint: [String]?
  public var key: String?

  public init(kind: String, code: String, message: String? = nil, path: String? = nil, hint: [String]? = nil,
              key: String? = nil) {
    self.kind = kind
    self.code = code
    self.message = message
    self.path = path
    self.hint = hint
    self.key = key
  }
}

/// `warnings[]` — osobne wiersze Stanu; `code` do logu, `message` tylko do UI.
public struct DaemonWarning: Equatable, Sendable {
  public var code: String
  public var message: String?
  /// Plik, którego dotyczy ostrzeżenie (`agent-link`: `edited`); brak = ostrzeżenie bez pliku.
  public var path: String?

  public init(code: String, message: String? = nil, path: String? = nil) {
    self.code = code
    self.message = message
    self.path = path
  }
}

/// `health` (`hooks status`, D5 v2 §2.6, §9.3): liczniki zdarzeń z shima i z http.
public struct HooksHealth: Equatable, Sendable {
  public var shimObserved: Int
  public var shimLastAt: Double?
  public var httpObserved: Int
  public var httpLastAt: Double?
  public var unknownSids: Int?

  public init(shimObserved: Int, shimLastAt: Double? = nil, httpObserved: Int, httpLastAt: Double? = nil,
              unknownSids: Int? = nil) {
    self.shimObserved = shimObserved
    self.shimLastAt = shimLastAt
    self.httpObserved = httpObserved
    self.httpLastAt = httpLastAt
    self.unknownSids = unknownSids
  }
}

/// `legacyPythonShim` (`hooks status`): stary `dock-hook.py` istnieje / jest wskazywany przez wpis.
public struct LegacyPythonShim: Equatable, Sendable {
  public var present: Bool
  public var referenced: Bool

  public init(present: Bool, referenced: Bool) {
    self.present = present
    self.referenced = referenced
  }
}

// MARK: - dokument hooks

/// Dokument `dockd hooks install|uninstall|status --json` (D5 v2 §2.5; status: §2.6).
public struct HooksDocument: Equatable, Sendable {
  public var schema: Int
  /// nil: polecenie nierozpoznane (błąd użycia).
  public var command: HooksCommand?
  public var dryRun: Bool?
  public var result: HooksResult
  public var exitCode: Int
  /// Wartość do `--expect <sha>` (K0-15a); nil, gdy planu nie da się policzyć (`refused`/`error`/`broken`).
  public var expect: String?
  public var files: [HooksFile]
  public var launcher: HooksLauncher?
  /// nil przy `uninstall` i w dokumencie błędu.
  public var server: HooksServer?
  /// nil, gdy demon nie odpowiada, przy `uninstall` i w dokumencie błędu.
  public var claude: HooksClaude?
  public var error: DaemonCLIErrorInfo?
  /// Gotowe zdanie po polsku (UI); nigdy do logu.
  public var summary: String
  public var backups: [String]
  public var warnings: [DaemonWarning]
  public var restartSessions: Bool?
  public var codexTrustInvalidated: Bool?
  /// Tylko `status`.
  public var health: HooksHealth?
  /// Tylko `status`.
  public var legacyPythonShim: LegacyPythonShim?

  public init(schema: Int = DAEMON_JSON_SCHEMA, command: HooksCommand?, dryRun: Bool? = nil, result: HooksResult,
              exitCode: Int, expect: String? = nil, files: [HooksFile] = [], launcher: HooksLauncher? = nil,
              server: HooksServer? = nil, claude: HooksClaude? = nil, error: DaemonCLIErrorInfo? = nil,
              summary: String = "", backups: [String] = [], warnings: [DaemonWarning] = [],
              restartSessions: Bool? = nil, codexTrustInvalidated: Bool? = nil, health: HooksHealth? = nil,
              legacyPythonShim: LegacyPythonShim? = nil) {
    self.schema = schema
    self.command = command
    self.dryRun = dryRun
    self.result = result
    self.exitCode = exitCode
    self.expect = expect
    self.files = files
    self.launcher = launcher
    self.server = server
    self.claude = claude
    self.error = error
    self.summary = summary
    self.backups = backups
    self.warnings = warnings
    self.restartSessions = restartSessions
    self.codexTrustInvalidated = codexTrustInvalidated
    self.health = health
    self.legacyPythonShim = legacyPythonShim
  }

  /// Kody ostrzeżeń (do logu i testów).
  public var warningCodes: [String] { warnings.map(\.code) }

  /// stdout CLI → dokument (jeden obiekt JSON, końcowe `\n` dozwolone).
  public static func decode(_ data: Data) throws -> HooksDocument {
    try decode(object: try DaemonJSON.rootObject(data))
  }

  /// Obiekt JSON (`JSONSerialization`) → dokument.
  public static func decode(object: [String: Any]) throws -> HooksDocument {
    let r = JSONFields(object, path: "")
    try DaemonJSON.checkSchema(r)
    var d = HooksDocument(command: try r.optEnum("command"), result: try r.enumValue("result"),
                          exitCode: try r.int("exitCode"))
    d.dryRun = try r.optBool("dryRun")
    d.expect = try DaemonJSON.expect(r.optString("expect"), field: r.key("expect"))
    d.files = try r.objects("files").map(DaemonJSON.file)
    d.launcher = try r.optObject("launcher").map(DaemonJSON.launcher)
    d.server = try r.optObject("server").map { s in
      HooksServer(ok: try s.bool("ok"), url: try s.string("url"), state: try s.optString("state"))
    }
    d.claude = try r.optObject("claude").map { c in
      HooksClaude(path: try c.optString("path"), version: try c.optString("version"), minOk: try c.optBool("minOk"))
    }
    d.error = try r.optObject("error").map(DaemonJSON.errorInfo)
    d.summary = try r.string("summary")
    d.backups = try r.strings("backups")
    d.warnings = try DaemonJSON.warnings(r)
    d.restartSessions = try r.optBool("restartSessions")
    d.codexTrustInvalidated = try r.optBool("codexTrustInvalidated")
    d.health = try r.optObject("health").map { h in
      let shim = try h.object("shim"), http = try h.object("http")
      return HooksHealth(shimObserved: try shim.int("observed"), shimLastAt: try shim.optDouble("lastAt"),
                         httpObserved: try http.int("observed"), httpLastAt: try http.optDouble("lastAt"),
                         unknownSids: try http.optInt("unknownSids"))
    }
    d.legacyPythonShim = try r.optObject("legacyPythonShim").map { l in
      LegacyPythonShim(present: try l.bool("present"), referenced: try l.bool("referenced"))
    }
    return d
  }
}

// MARK: - dokument config

/// `result` dokumentu `dockd config` (D5 v2 §8.3).
public enum ConfigResult: String, Equatable, Sendable, CaseIterable {
  case ok, refused, error

  /// §8.3: 0 OK; 2 zła wartość / nieznany klucz / odmowa; 1 I/O albo demon nie odpowiada.
  public var allowedExitCodes: Set<Int> {
    switch self {
    case .ok: return [0]
    case .refused: return [2]
    case .error: return [1, 2]
    }
  }
}

/// `config.bins.<klucz>`: ścieżka (nil = wyłączone albo brak), wykonywalna?, źródło (`settings` | `default`).
public struct ConfigBin: Equatable, Sendable {
  public var path: String?
  public var ok: Bool
  public var source: String?

  public init(path: String? = nil, ok: Bool, source: String? = nil) {
    self.path = path
    self.ok = ok
    self.source = source
  }
}

/// `config.tasks` (limity zadań D1, sekcja CLI K0-13a).
public struct ConfigTasks: Equatable, Sendable {
  public var version: Int
  public var maxConcurrent: Int
  public var perHour: Int
  public var maxMinutes: Int
  public var decisionTimeoutMin: Int

  public init(version: Int, maxConcurrent: Int, perHour: Int, maxMinutes: Int, decisionTimeoutMin: Int) {
    self.version = version
    self.maxConcurrent = maxConcurrent
    self.perHour = perHour
    self.maxMinutes = maxMinutes
    self.decisionTimeoutMin = decisionTimeoutMin
  }
}

/// Widok ustawień demona: pole `config` dokumentu `dockd config` = treść `GET /api/config` (D5 v2 §8.4) + `tasks`.
/// Wszystkie pola opcjonalne (K0-14c); wartości słownikowe (`language`, `voice.backend`) jako napisy — waliduje
/// konsument (kreator, Ustawienia), bo aplikacja nie zmienia ich zachowania przy nowej wartości.
public struct DaemonConfigView: Equatable, Sendable {
  /// `owner.name`; nil, gdy brak (albo `owner: null`).
  public var ownerName: String?
  /// `pl` | `en`.
  public var language: String?
  /// `auto` | `speech-device` | `speech-server` | `whisper` | `off`.
  public var voiceBackend: String?
  public var appleServerConsent: Bool?
  /// Demon sam transkrybuje (`CommanderVoice.available()`).
  public var daemonTranscription: Bool?
  public var routinesEnabled: Bool?
  /// `claude`, `codex`, `whisper`, `ffmpeg` (i ewentualne nowe klucze).
  public var bins: [String: ConfigBin]
  public var nodePath: String?
  /// Tylko w dokumencie CLI (nil, gdy pliku nie da się odczytać).
  public var tasks: ConfigTasks?

  public init(ownerName: String? = nil, language: String? = nil, voiceBackend: String? = nil,
              appleServerConsent: Bool? = nil, daemonTranscription: Bool? = nil, routinesEnabled: Bool? = nil,
              bins: [String: ConfigBin] = [:], nodePath: String? = nil, tasks: ConfigTasks? = nil) {
    self.ownerName = ownerName
    self.language = language
    self.voiceBackend = voiceBackend
    self.appleServerConsent = appleServerConsent
    self.daemonTranscription = daemonTranscription
    self.routinesEnabled = routinesEnabled
    self.bins = bins
    self.nodePath = nodePath
    self.tasks = tasks
  }

  /// Ciało `GET/POST /api/config` (200) → widok (dla `ConfigClient`, WP2-12).
  public static func decode(_ data: Data) throws -> DaemonConfigView {
    try decode(fields: JSONFields(try DaemonJSON.rootObject(data), path: ""))
  }

  static func decode(fields c: JSONFields) throws -> DaemonConfigView {
    var v = DaemonConfigView()
    v.ownerName = try c.optObject("owner").flatMap { try $0.optString("name") }
    v.language = try c.optString("language")
    if let voice = try c.optObject("voice") {
      v.voiceBackend = try voice.optString("backend")
      v.appleServerConsent = try voice.optBool("appleServerConsent")
      v.daemonTranscription = try voice.optBool("daemonTranscription")
    }
    v.routinesEnabled = try c.optObject("routines").flatMap { try $0.optBool("enabled") }
    if let bins = try c.optObject("bins") {
      for key in bins.object.keys.sorted() {
        guard let b = try bins.optObject(key) else { continue }
        v.bins[key] = ConfigBin(path: try b.optString("path"), ok: try b.bool("ok"), source: try b.optString("source"))
      }
    }
    v.nodePath = try c.optString("nodePath")
    v.tasks = try c.optObject("tasks").map { t in
      ConfigTasks(version: try t.int("version"), maxConcurrent: try t.int("maxConcurrent"), perHour: try t.int("perHour"),
                  maxMinutes: try t.int("maxMinutes"), decisionTimeoutMin: try t.int("decisionTimeoutMin"))
    }
    return v
  }
}

/// Dokument `dockd config get|set --json` (D5 v2 §8.3; dodatki `action`, `keys`, `warnings`, `error.key`,
/// `config.tasks`, K0-14c). W błędzie `config` i `via` = null.
public struct ConfigDocument: Equatable, Sendable {
  public var schema: Int
  /// `get` | `set` (nil przy błędzie użycia).
  public var action: String?
  public var result: ConfigResult
  public var exitCode: Int
  public var config: DaemonConfigView?
  public var restartRequired: Bool?
  /// `daemon` | `file`.
  public var via: String?
  /// Klucze `set` (bez wartości).
  public var keys: [String]
  public var warnings: [DaemonWarning]
  public var error: DaemonCLIErrorInfo?

  public init(schema: Int = DAEMON_JSON_SCHEMA, action: String? = nil, result: ConfigResult, exitCode: Int,
              config: DaemonConfigView? = nil, restartRequired: Bool? = nil, via: String? = nil, keys: [String] = [],
              warnings: [DaemonWarning] = [], error: DaemonCLIErrorInfo? = nil) {
    self.schema = schema
    self.action = action
    self.result = result
    self.exitCode = exitCode
    self.config = config
    self.restartRequired = restartRequired
    self.via = via
    self.keys = keys
    self.warnings = warnings
    self.error = error
  }

  public static func decode(_ data: Data) throws -> ConfigDocument {
    try decode(object: try DaemonJSON.rootObject(data))
  }

  public static func decode(object: [String: Any]) throws -> ConfigDocument {
    let r = JSONFields(object, path: "")
    try DaemonJSON.checkSchema(r)
    if let c = try r.optString("command"), c != "config" { throw DaemonJSONError.badValue(r.key("command")) }
    var d = ConfigDocument(action: try r.optString("action"), result: try r.enumValue("result"),
                           exitCode: try r.int("exitCode"))
    d.config = try r.optObject("config").map(DaemonConfigView.decode(fields:))
    d.restartRequired = try r.optBool("restartRequired")
    d.via = try r.optString("via")
    d.keys = try r.optStrings("keys") ?? []
    d.warnings = try DaemonJSON.warnings(r)
    d.error = try r.optObject("error").map(DaemonJSON.errorInfo)
    return d
  }
}

// MARK: - wspólne części dekodera

enum DaemonJSON {
  static func rootObject(_ data: Data) throws -> [String: Any] {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw DaemonJSONError.notJSON }
    return o
  }

  /// `schema` sprawdzane przed resztą: dokument innej wersji ma prawo mieć inne pola.
  static func checkSchema(_ r: JSONFields) throws {
    let n = jsonInt(r.raw("schema"))
    guard n == DAEMON_JSON_SCHEMA else { throw DaemonJSONError.schema(n) }
  }

  /// `expect`: 64 znaki `[0-9a-f]` (jak walidacja `--expect` w CLI, §2.1) albo brak.
  static func expect(_ v: String?, field: String) throws -> String? {
    guard let v else { return nil }
    guard isSha256Hex(v) else { throw DaemonJSONError.badValue(field) }
    return v
  }

  static func isSha256Hex(_ s: String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  static func file(_ f: JSONFields) throws -> HooksFile {
    func side(_ k: String) throws -> HooksFileSide? {
      try f.optObject(k).map { s in
        HooksFileSide(exists: try s.bool("exists"), sha256: try s.optString("sha256"), ours: try s.optInt("ours"),
                      legacy: try s.optInt("legacy"))
      }
    }
    return HooksFile(
      target: try f.optString("target"), path: try f.string("path"), status: try f.enumValue("status"),
      diff: try f.optString("diff"), before: try side("before"), after: try side("after"),
      changes: try f.optObject("changes").map { c in
        HooksFileChanges(added: try c.optStrings("added") ?? [], removed: try c.optStrings("removed") ?? [],
                         replaced: try c.optStrings("replaced") ?? [], legacyRemoved: try c.optInt("legacyRemoved"),
                         foreignKept: try c.optInt("foreignKept"))
      },
      reformat: try f.optBool("reformat"))
  }

  static func launcher(_ l: JSONFields) throws -> HooksLauncher {
    HooksLauncher(path: try l.optString("path"), status: try l.optEnum("status"), node: try l.optString("node"),
                  nodeOk: try l.bool("nodeOk"), shim: try l.optString("shim"), shimOk: try l.bool("shimOk"))
  }

  static func errorInfo(_ e: JSONFields) throws -> DaemonCLIErrorInfo {
    DaemonCLIErrorInfo(kind: try e.string("kind"), code: try e.string("code"), message: try e.optString("message"),
                       path: try e.optString("path"), hint: try e.optStrings("hint"), key: try e.optString("key"))
  }

  /// `warnings` (brak = pusta lista).
  static func warnings(_ r: JSONFields) throws -> [DaemonWarning] {
    try (r.optObjects("warnings") ?? []).map { w in DaemonWarning(code: try w.string("code"), message: try w.optString("message"),
                                                                                path: try w.optString("path")) }
  }
}

/// Odczyt pól obiektu JSON z kontrolą typów; błąd = ścieżka pola (`files[1].status`).
struct JSONFields {
  let object: [String: Any]
  let path: String

  init(_ object: [String: Any], path: String) {
    self.object = object
    self.path = path
  }

  func key(_ k: String) -> String { path.isEmpty ? k : "\(path).\(k)" }

  /// Wartość pola; nil przy braku klucza i przy `null`.
  func raw(_ k: String) -> Any? {
    guard let v = object[k], !(v is NSNull) else { return nil }
    return v
  }

  private func required(_ k: String) throws -> Any {
    guard let v = raw(k) else { throw DaemonJSONError.missing(key(k)) }
    return v
  }

  func string(_ k: String) throws -> String {
    guard let s = try required(k) as? String else { throw DaemonJSONError.badValue(key(k)) }
    return s
  }

  func optString(_ k: String) throws -> String? {
    guard let v = raw(k) else { return nil }
    guard let s = v as? String else { throw DaemonJSONError.badValue(key(k)) }
    return s
  }

  func int(_ k: String) throws -> Int {
    guard let n = jsonInt(try required(k)) else { throw DaemonJSONError.badValue(key(k)) }
    return n
  }

  func optInt(_ k: String) throws -> Int? {
    guard let v = raw(k) else { return nil }
    guard let n = jsonInt(v) else { throw DaemonJSONError.badValue(key(k)) }
    return n
  }

  func optDouble(_ k: String) throws -> Double? {
    guard let v = raw(k) else { return nil }
    guard let n = jsonDouble(v) else { throw DaemonJSONError.badValue(key(k)) }
    return n
  }

  func bool(_ k: String) throws -> Bool {
    guard let b = jsonBool(try required(k)) else { throw DaemonJSONError.badValue(key(k)) }
    return b
  }

  func optBool(_ k: String) throws -> Bool? {
    guard let v = raw(k) else { return nil }
    guard let b = jsonBool(v) else { throw DaemonJSONError.badValue(key(k)) }
    return b
  }

  func enumValue<E: RawRepresentable>(_ k: String) throws -> E where E.RawValue == String {
    guard let e = E(rawValue: try string(k)) else { throw DaemonJSONError.badValue(key(k)) }
    return e
  }

  func optEnum<E: RawRepresentable>(_ k: String) throws -> E? where E.RawValue == String {
    guard let s = try optString(k) else { return nil }
    guard let e = E(rawValue: s) else { throw DaemonJSONError.badValue(key(k)) }
    return e
  }

  func object(_ k: String) throws -> JSONFields {
    guard let o = try required(k) as? [String: Any] else { throw DaemonJSONError.badValue(key(k)) }
    return JSONFields(o, path: key(k))
  }

  func optObject(_ k: String) throws -> JSONFields? {
    guard let v = raw(k) else { return nil }
    guard let o = v as? [String: Any] else { throw DaemonJSONError.badValue(key(k)) }
    return JSONFields(o, path: key(k))
  }

  /// Wymagana lista napisów.
  func strings(_ k: String) throws -> [String] {
    guard let list = try optStrings(k) else { throw DaemonJSONError.missing(key(k)) }
    return list
  }

  func optStrings(_ k: String) throws -> [String]? {
    guard let v = raw(k) else { return nil }
    guard let a = v as? [Any] else { throw DaemonJSONError.badValue(key(k)) }
    return try a.enumerated().map { i, e in
      guard let s = e as? String else { throw DaemonJSONError.badValue("\(key(k))[\(i)]") }
      return s
    }
  }

  /// Wymagana lista obiektów.
  func objects(_ k: String) throws -> [JSONFields] {
    guard let list = try optObjects(k) else { throw DaemonJSONError.missing(key(k)) }
    return list
  }

  func optObjects(_ k: String) throws -> [JSONFields]? {
    guard let v = raw(k) else { return nil }
    guard let a = v as? [Any] else { throw DaemonJSONError.badValue(key(k)) }
    return try a.enumerated().map { i, e in
      guard let o = e as? [String: Any] else { throw DaemonJSONError.badValue("\(key(k))[\(i)]") }
      return JSONFields(o, path: "\(key(k))[\(i)]")
    }
  }
}

// MARK: - trasy HTTP demona dla Stanu (K0-16a/b, WP2-16)

/// Poziom linii `dockd doctor` i wiersza Stanu (D3 v2 §6.1: `ok | warn | fail | info`).
public enum StatusLevel: String, Codable, Equatable, Sendable, CaseIterable {
  case ok, warn, fail, info

  /// Kolejność ważności (najgorszy najpierw): fail > warn > info > ok.
  public var severity: Int {
    switch self {
    case .fail: return 3
    case .warn: return 2
    case .info: return 1
    case .ok: return 0
    }
  }
}

/// `{observed, lastAt}` (kanał hooków).
public struct APIChannelCounter: Equatable, Sendable {
  public var observed: Int
  public var lastAt: Double?
  public var unknownSids: Int?

  public init(observed: Int, lastAt: Double? = nil, unknownSids: Int? = nil) {
    self.observed = observed
    self.lastAt = lastAt
    self.unknownSids = unknownSids
  }
}

/// `health.hooks` (`HookIntake.stats`, D3 §6.1 „ruch hooków”).
public struct APIHooksStats: Equatable, Sendable {
  public var observed: Int
  public var decided: Int?
  public var rejected: Int?
  public var passthrough: Int?
  public var hosted: Int?
  public var lastAt: Double?
  public var shim: APIChannelCounter?
  public var http: APIChannelCounter?

  public init(observed: Int, decided: Int? = nil, rejected: Int? = nil, passthrough: Int? = nil, hosted: Int? = nil,
              lastAt: Double? = nil, shim: APIChannelCounter? = nil, http: APIChannelCounter? = nil) {
    self.observed = observed
    self.decided = decided
    self.rejected = rejected
    self.passthrough = passthrough
    self.hosted = hosted
    self.lastAt = lastAt
    self.shim = shim
    self.http = http
  }
}

/// `health.routines.detector` (W12, D2 v2 §12.3): stan i klasy, bez treści.
public struct APIRoutineDetector: Equatable, Sendable {
  public var state: String
  public var runs24h: Int?
  public var lastOkAt: Double?
  /// Klasa błędu ostatniego przebiegu (nil = brak).
  public var lastError: String?

  public init(state: String, runs24h: Int? = nil, lastOkAt: Double? = nil, lastError: String? = nil) {
    self.state = state
    self.runs24h = runs24h
    self.lastOkAt = lastOkAt
    self.lastError = lastError
  }
}

/// `health.routines` (W12 = WP1-E11): same liczby i klasy; brak sekcji (demon bez E11) → wiersz Stanu „—”.
public struct APIRoutinesHealth: Equatable, Sendable {
  public var enabled: Bool
  public var due: Int
  public var open: Int
  public var history: Int?
  public var routines: Int
  public var detector: APIRoutineDetector?
  /// Liczniki pominięć detektora po kodzie (`interval`, `few-entries`, …).
  public var skipped: [String: Int]

  public init(enabled: Bool, due: Int, open: Int, history: Int? = nil, routines: Int, detector: APIRoutineDetector? = nil,
              skipped: [String: Int] = [:]) {
    self.enabled = enabled
    self.due = due
    self.open = open
    self.history = history
    self.routines = routines
    self.detector = detector
    self.skipped = skipped
  }
}

/// Element `hostList` / `probe.hosts.list` (`HostSummary` w `hosts.ts`; w piaskownicy A5 listy są puste, więc
/// wszystkie pola opcjonalne).
public struct APIHostSummary: Equatable, Sendable {
  /// `obsidian` | `moduleone` | …
  public var app: String?
  public var pid: Int?
  public var slot: Int?
  public var terminals: Int?

  public init(app: String? = nil, pid: Int? = nil, slot: Int? = nil, terminals: Int? = nil) {
    self.app = app
    self.pid = pid
    self.slot = slot
    self.terminals = terminals
  }

  /// Host aplikacji moduleONE (bez terminali, K0-04c) — Stan nie liczy go jako „hosta terminali” (D3 §6.1).
  public var isModuleONE: Bool { app == "moduleone" }
}

/// Odpowiedź `GET /api/health` (i `?probe=1`: `probe` niepuste).
public struct APIHealth: Equatable, Sendable {
  public var ok: Bool
  public var serverInstanceId: String?
  public var build: String?
  /// `daemon` | `embedded`.
  public var mode: String?
  public var pending: Int?
  public var uptimeMs: Double?
  public var viewersExplicit: Int?
  public var viewersLegacyActive: Bool?
  public var hooks: APIHooksStats?
  public var sessionsCount: Int?
  /// `sessions.cliOnly`: żywe sesje bez żadnego zdarzenia hooka (sprzed podłączenia). nil = starszy demon.
  public var sessionsCliOnly: Int?
  /// nil = demon bez W12 (WP1-E11) — wiersz „Rutyny” = „—”.
  public var routines: APIRoutinesHealth?
  public var daemon: DaemonHealth?
  public var hosts: Int?
  public var hostList: [APIHostSummary]
  /// `tcc.terminal` (`not-checked` | `not-running` | `ok` | `denied` | `error`).
  public var tccTerminal: String?
  /// `claude` = null do końca pierwszego wyszukiwania (K0-15e).
  public var claude: HooksClaude?
  /// Tylko `?probe=1`.
  public var probe: APIProbe?

  public init(ok: Bool = true, serverInstanceId: String? = nil, build: String? = nil, mode: String? = nil,
              pending: Int? = nil, uptimeMs: Double? = nil, viewersExplicit: Int? = nil, viewersLegacyActive: Bool? = nil,
              hooks: APIHooksStats? = nil, sessionsCount: Int? = nil, routines: APIRoutinesHealth? = nil,
              daemon: DaemonHealth? = nil, hosts: Int? = nil, hostList: [APIHostSummary] = [], tccTerminal: String? = nil,
              claude: HooksClaude? = nil, probe: APIProbe? = nil) {
    self.ok = ok
    self.serverInstanceId = serverInstanceId
    self.build = build
    self.mode = mode
    self.pending = pending
    self.uptimeMs = uptimeMs
    self.viewersExplicit = viewersExplicit
    self.viewersLegacyActive = viewersLegacyActive
    self.hooks = hooks
    self.sessionsCount = sessionsCount
    self.routines = routines
    self.daemon = daemon
    self.hosts = hosts
    self.hostList = hostList
    self.tccTerminal = tccTerminal
    self.claude = claude
    self.probe = probe
  }

  /// Hosty terminali bez hosta moduleONE (D3 §6.1).
  public var terminalHosts: [APIHostSummary] { hostList.filter { !$0.isModuleONE } }

  public static func decode(_ data: Data) throws -> APIHealth {
    try decode(fields: JSONFields(try DaemonJSON.rootObject(data), path: ""))
  }

  static func decode(fields r: JSONFields) throws -> APIHealth {
    var h = APIHealth(ok: try r.bool("ok"))
    h.serverInstanceId = try r.optString("serverInstanceId")
    h.build = try r.optString("build")
    h.mode = try r.optString("mode")
    h.pending = try r.optInt("pending")
    h.uptimeMs = try r.optDouble("uptimeMs")
    if let v = try r.optObject("viewers") {
      h.viewersExplicit = try v.optInt("explicit")
      h.viewersLegacyActive = try v.optBool("legacyActive")
    }
    h.hooks = try r.optObject("hooks").map { k in
      func channel(_ name: String) throws -> APIChannelCounter? {
        try k.optObject(name).map { c in
          APIChannelCounter(observed: try c.int("observed"), lastAt: try c.optDouble("lastAt"), unknownSids: try c.optInt("unknownSids"))
        }
      }
      return APIHooksStats(observed: try k.int("observed"), decided: try k.optInt("decided"), rejected: try k.optInt("rejected"),
                           passthrough: try k.optInt("passthrough"), hosted: try k.optInt("hosted"),
                           lastAt: try k.optDouble("lastAt"), shim: try channel("shim"), http: try channel("http"))
    }
    h.sessionsCount = try r.optObject("sessions").flatMap { try $0.optInt("count") }
    h.sessionsCliOnly = try r.optObject("sessions").flatMap { try $0.optInt("cliOnly") }
    h.routines = try r.optObject("routines").map { o in
      APIRoutinesHealth(
        enabled: try o.bool("enabled"), due: try o.int("due"), open: try o.int("open"), history: try o.optInt("history"),
        routines: try o.int("routines"),
        detector: try o.optObject("detector").map { d in
          APIRoutineDetector(state: try d.string("state"), runs24h: try d.optInt("runs24h"), lastOkAt: try d.optDouble("lastOkAt"),
                             lastError: try d.optString("lastError"))
        },
        skipped: try o.optIntMap("skipped") ?? [:])
    }
    h.daemon = try r.optObject("daemon").map { d in
      let pid = try d.optInt("pid")
      if let p = pid, p <= 0 || p > Int(Int32.max) { throw DaemonJSONError.badValue(d.key("pid")) }
      return DaemonHealth(pid: pid.map { Int32($0) }, instanceId: try d.optString("instanceId"), version: try d.optString("version"),
                          dockdSHA256: try d.optString("dockdSHA256"), startedAt: try d.optDouble("startedAt"))
    }
    h.hosts = try r.optInt("hosts")
    h.hostList = try (r.optObjects("hostList") ?? []).map(DaemonJSON.host)
    h.tccTerminal = try r.optObject("tcc").flatMap { try $0.optString("terminal") }
    h.claude = try r.optObject("claude").map { c in
      HooksClaude(path: try c.optString("path"), version: try c.optString("version"), minOk: try c.optBool("minOk"))
    }
    h.probe = try r.optObject("probe").map(APIProbe.decode(fields:))
    return h
  }
}

/// `probe.bins.<nazwa>` (`BinProbe` w `doctor.ts`).
public struct APIProbeBin: Equatable, Sendable {
  public var path: String?
  public var ok: Bool
  public var disabled: Bool?
  /// `settings` | `default`.
  public var source: String?

  public init(path: String? = nil, ok: Bool, disabled: Bool? = nil, source: String? = nil) {
    self.path = path
    self.ok = ok
    self.disabled = disabled
    self.source = source
  }
}

/// `{level, detail}` (`HookCheck`): poziom i opis liczone przez demona.
public struct APIProbeCheck: Equatable, Sendable {
  public var level: StatusLevel
  public var detail: String

  public init(level: StatusLevel, detail: String) {
    self.level = level
    self.detail = detail
  }
}

/// `probe` z `GET /api/health?probe=1` (`DaemonProbe` w `doctor.ts`; sondy `dockd doctor`). Sekcje opcjonalne —
/// JSON starszego demona część z nich pomija (renderer `doctor.ts` też je pomija).
public struct APIProbe: Equatable, Sendable {
  public var bins: [String: APIProbeBin]
  public var claudeAgentsOk: Bool?
  public var claudeAgentsDisabled: Bool?
  public var claudeAgentsLastSuccessAgeMs: Double?
  /// `check` (gdy feed jeszcze nie przyszedł albo `deep=1`): wynik i klasa błędu.
  public var claudeAgentsCheck: Check?
  public var lockOk: Bool?
  public var lockPid: Int?
  public var socketOk: Bool?
  public var socketIsSocket: Bool?
  public var socketMode: String?
  public var hostsCount: Int?
  public var hostsList: [APIHostSummary]
  public var portListening: Bool?
  public var port: Int?
  public var deep: Deep?
  public var tccTerminal: String?
  public var hooksClaude: APIProbeCheck?
  public var hooksCodex: APIProbeCheck?
  /// Linia `launcher` (`shim` w JSON): poziom, opis, `node`/`shim` i ich sprawdzenie.
  public var launcher: APIProbeCheck?
  public var launcherNodeOk: Bool?
  public var launcherShimOk: Bool?
  public var legacyShimPy: LegacyShim?
  public var voice: Voice?
  /// `found` | `missing` | `pending`.
  public var claudeState: String?
  public var claudeVersion: String?
  public var claudeMinOk: Bool?
  public var claudeMin: String?
  public var claudeLoggedIn: Bool?
  public var claudeFlagsRequired: [String]?
  /// nil = nie da się ustalić (`claude --help` bez odpowiedzi); [] = komplet flag.
  public var claudeFlagsMissing: [String]?
  public var claudeFlagsPresent: Bool
  /// `profil`: `ownerName` = `set` | `unset` (bez imienia, K0-32).
  public var config: Profile?
  public var nodePath: NodePath?

  /// `claudeAgents.check`: wynik i klasa błędu.
  public struct Check: Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public init(ok: Bool, error: String? = nil) { self.ok = ok; self.error = error }
  }

  /// `deep` (`?probe=1&deep=1`: `claude -p --model haiku`).
  public struct Deep: Equatable, Sendable {
    public var ok: Bool
    public var ms: Int?
    public var error: String?
    public init(ok: Bool, ms: Int? = nil, error: String? = nil) { self.ok = ok; self.ms = ms; self.error = error }
  }

  /// `legacyShimPy`: stary `dock-hook.py`.
  public struct LegacyShim: Equatable, Sendable {
    public var path: String?
    public var present: Bool
    public var referenced: Bool
    public init(path: String? = nil, present: Bool, referenced: Bool) { self.path = path; self.present = present; self.referenced = referenced }
  }

  /// `voice` (`VoiceProbe`): tor WAV z aplikacji i tor strony.
  public struct Voice: Equatable, Sendable {
    public var wav: Bool
    public var page: Bool?
    public var modelPath: String?
    public var modelOk: Bool?
    public var backend: String?
    public var language: String?
    public init(wav: Bool, page: Bool? = nil, modelPath: String? = nil, modelOk: Bool? = nil, backend: String? = nil,
                language: String? = nil) {
      self.wav = wav
      self.page = page
      self.modelPath = modelPath
      self.modelOk = modelOk
      self.backend = backend
      self.language = language
    }
  }

  /// `config` (`ProfileProbe`): bez imienia — tylko czy ustawione.
  public struct Profile: Equatable, Sendable {
    public var ownerNameSet: Bool
    public var language: String?
    public var voiceBackend: String?
    public var routinesEnabled: Bool?
    public init(ownerNameSet: Bool, language: String? = nil, voiceBackend: String? = nil, routinesEnabled: Bool? = nil) {
      self.ownerNameSet = ownerNameSet
      self.language = language
      self.voiceBackend = voiceBackend
      self.routinesEnabled = routinesEnabled
    }
  }

  /// `nodePath` (`NodePathProbe`).
  public struct NodePath: Equatable, Sendable {
    public var path: String?
    public var source: String?
    public var bundle: Bool?
    public init(path: String? = nil, source: String? = nil, bundle: Bool? = nil) { self.path = path; self.source = source; self.bundle = bundle }
  }

  public init() {
    bins = [:]
    hostsList = []
    claudeFlagsPresent = false
  }

  static func decode(fields p: JSONFields) throws -> APIProbe {
    var o = APIProbe()
    if let bins = try p.optObject("bins") {
      for key in bins.object.keys.sorted() {
        guard let b = try bins.optObject(key) else { continue }
        o.bins[key] = APIProbeBin(path: try b.optString("path"), ok: try b.bool("ok"), disabled: try b.optBool("disabled"),
                                  source: try b.optString("source"))
      }
    }
    if let ca = try p.optObject("claudeAgents") {
      o.claudeAgentsOk = try ca.bool("ok")
      o.claudeAgentsDisabled = try ca.optBool("disabled")
      o.claudeAgentsLastSuccessAgeMs = try ca.optDouble("lastSuccessAgeMs")
      if let c = try ca.optObject("check") { o.claudeAgentsCheck = Check(ok: try c.bool("ok"), error: try c.optString("error")) }
    }
    if let l = try p.optObject("lock") {
      o.lockOk = try l.bool("ok")
      o.lockPid = try l.optInt("pid")
    }
    if let s = try p.optObject("socket") {
      o.socketOk = try s.bool("ok")
      o.socketIsSocket = try s.optBool("isSocket")
      o.socketMode = try s.optString("mode")
    }
    if let h = try p.optObject("hosts") {
      o.hostsCount = try h.optInt("count")
      o.hostsList = try (h.optObjects("list") ?? []).map(DaemonJSON.host)
    }
    if let pt = try p.optObject("port") {
      o.portListening = try pt.bool("listening")
      o.port = try pt.optInt("port")
    }
    if let d = try p.optObject("deep") { o.deep = Deep(ok: try d.bool("ok"), ms: try d.optInt("ms"), error: try d.optString("error")) }
    o.tccTerminal = try p.optObject("tcc").flatMap { try $0.optString("terminal") }
    func check(_ c: JSONFields) throws -> APIProbeCheck {
      APIProbeCheck(level: try c.enumValue("level"), detail: try c.optString("detail") ?? "")
    }
    o.hooksClaude = try p.optObject("hooksClaude").map(check)
    o.hooksCodex = try p.optObject("hooksCodex").map(check)
    if let s = try p.optObject("shim") {
      o.launcher = try check(s)
      o.launcherNodeOk = try s.optBool("nodeOk")
      o.launcherShimOk = try s.optBool("shimOk")
    }
    if let l = try p.optObject("legacyShimPy") {
      o.legacyShimPy = LegacyShim(path: try l.optString("path"), present: try l.bool("present"), referenced: try l.bool("referenced"))
    }
    if let v = try p.optObject("voice") {
      let m = try v.optObject("model")
      o.voice = Voice(wav: try v.bool("wav"), page: try v.optBool("page"), modelPath: try m?.optString("path"),
                      modelOk: try m?.optBool("ok"), backend: try v.optString("backend"), language: try v.optString("language"))
    }
    if let c = try p.optObject("claude") {
      o.claudeState = try c.string("state")
      o.claudeVersion = try c.optString("version")
      o.claudeMinOk = try c.optBool("minOk")
      o.claudeMin = try c.optString("min")
      o.claudeLoggedIn = try c.optBool("loggedIn")
    }
    if let f = try p.optObject("claudeFlags") {
      o.claudeFlagsPresent = true
      o.claudeFlagsRequired = try f.optStrings("required")
      o.claudeFlagsMissing = try f.optStrings("missing")
    }
    if let c = try p.optObject("config") {
      o.config = Profile(ownerNameSet: try c.optString("ownerName") == "set", language: try c.optString("language"),
                         voiceBackend: try c.optString("voiceBackend"), routinesEnabled: try c.optBool("routinesEnabled"))
    }
    if let n = try p.optObject("nodePath") {
      o.nodePath = NodePath(path: try n.optString("path"), source: try n.optString("source"), bundle: try n.optBool("bundle"))
    }
    return o
  }
}

/// Linia `dockd doctor` (`DoctorLine` w `doctor.ts`): etykieta techniczna jak w CLI, poziom i opis.
public struct DoctorLine: Equatable, Sendable {
  public var level: StatusLevel
  public var label: String
  public var detail: String

  public init(level: StatusLevel, label: String, detail: String) {
    self.level = level
    self.label = label
    self.detail = detail
  }
}

extension APIProbe {
  /// Linie `dockd doctor` 1:1 z `doctorLines()` w `core/packages/daemon/src/doctor.ts` (te same etykiety, poziomy
  /// i opisy), z jednym odstępstwem D3 v2 §6.1: „hosty terminali” liczone bez hosta `moduleone`, a ich brak to INFO
  /// (aplikacja sama nie jest hostem terminali, K0-04c). Sekcje nieobecne w JSON — bez linii (jak renderer CLI).
  public func doctorLines() -> [DoctorLine] {
    var lines: [DoctorLine] = []
    func bin(_ name: String, required: Bool) {
      guard let b = bins[name] else { return }
      let fromDefault = b.source != "default" ? "" : name == "claude"
        ? " (wyszukana — brak bins.claude w settings.json)" : " (domyślna — brak w settings.json, uruchom dockd install)"
      let detail = b.ok ? (b.path ?? "?") : b.disabled == true ? "wyłączony w settings.json"
        : b.path.map { "\($0) (brak albo niewykonywalny)" } ?? "nie znaleziono"
      lines.append(DoctorLine(level: b.ok ? .ok : required ? .fail : .warn, label: "bin \(name)", detail: detail + fromDefault))
    }
    bin("claude", required: true)
    bin("codex", required: false)
    bin("whisper", required: false)
    bin("ffmpeg", required: false)
    if let v = voice { lines.append(voiceLine(v)) }
    lines.append(contentsOf: claudeLines())
    if claudeState == "found", claudeFlagsPresent { lines.append(flagsLine()) }
    if let ok = claudeAgentsOk {
      let detail: String
      if ok {
        detail = "odpowiada (ostatni sukces \(Int(((claudeAgentsLastSuccessAgeMs ?? 0) / 1000).rounded())) s temu)"
      } else if claudeAgentsDisabled == true {
        detail = "wyłączone (brak claude)"
      } else if let c = claudeAgentsCheck {
        detail = c.ok ? "odpowiada na żądanie, feed jeszcze nie" : "błąd: \(c.error ?? "?")"
      } else {
        detail = "feed nie działa"
      }
      lines.append(DoctorLine(level: ok ? .ok : .fail, label: "claude agents --json", detail: detail))
    }
    if let ok = lockOk {
      lines.append(DoctorLine(level: ok ? .ok : .fail, label: "lock",
                              detail: ok ? "pid \(lockPid.map(String.init) ?? "-")" : "obcy albo brak (pid \(lockPid.map(String.init) ?? "-"))"))
    }
    if let ok = socketOk {
      lines.append(DoctorLine(level: ok ? .ok : .fail, label: "host.sock",
                              detail: socketIsSocket == true ? "tryb \(socketMode ?? "?")" : "brak gniazda"))
    }
    if hostsCount != nil || !hostsList.isEmpty {
      let terminals = hostsList.filter { !$0.isModuleONE }
      lines.append(DoctorLine(
        level: terminals.isEmpty ? .info : .ok, label: "hosty terminali",
        detail: terminals.isEmpty ? "żaden host nie jest podłączony"
          : terminals.map { "\($0.app ?? "?") pid \($0.pid.map(String.init) ?? "?") (\($0.terminals.map(String.init) ?? "?") term.)" }
            .joined(separator: ", ")))
    }
    if let listening = portListening {
      lines.append(DoctorLine(level: listening ? .ok : .fail, label: "port",
                              detail: "\(port.map(String.init) ?? "?") \(listening ? "nasłuchuje" : "nie nasłuchuje (backoff)")"))
    }
    if let d = deep {
      lines.append(DoctorLine(level: d.ok ? .ok : .fail, label: "claude -p (deep)",
                              detail: d.ok ? "\(d.ms.map(String.init) ?? "?") ms" : d.error ?? "błąd"))
    }
    if let c = hooksClaude { lines.append(DoctorLine(level: c.level, label: "hooks.claude", detail: c.detail)) }
    if let c = hooksCodex { lines.append(DoctorLine(level: c.level, label: "hooks.codex", detail: c.detail)) }
    if let c = launcher { lines.append(DoctorLine(level: c.level, label: "launcher", detail: c.detail)) }
    if let l = legacyShimPy, l.present || l.referenced {
      let p = l.path ?? "dock-hook.py"
      lines.append(DoctorLine(level: .info, label: "stary shim Pythona", detail: l.referenced
        ? "\(p)\(l.present ? "" : " (brak pliku)") — wskazywany przez hooki; dockd hooks install przełączy je na node"
        : "\(p) — nieużywany (zostaje na dysku do odinstalowania)"))
    }
    if let n = nodePath {
      let source = n.bundle == true ? "node aplikacji moduleONE; nodePath z settings.json pomijany"
        : n.source == "settings" ? "nodePath z settings.json" : "domyślna: node demona — dockd config set nodePath=… zmienia"
      lines.append(DoctorLine(level: .info, label: "nodePath",
                              detail: "\(n.path ?? "?") (\(source)) — node dla dockd install i dockd hooks install bez --node"))
    }
    let tcc = tccTerminal ?? "not-checked"
    let tccDetail: [String: String] = [
      "not-checked": "nie sprawdzano (dockd doctor --deep sprawdza; może pokazać prompt systemu)",
      "not-running": "Terminal nie działa — nie sprawdzono",
      "ok": "zgoda na sterowanie Terminal.app",
      "denied": "brak zgody (-1743): Ustawienia systemowe → Prywatność i ochrona → Automatyzacja → node → Terminal",
      "error": "błąd osascript",
    ]
    lines.append(DoctorLine(level: tcc == "ok" ? .ok : tcc == "denied" ? .warn : .info, label: "tcc.terminal",
                            detail: tccDetail[tcc] ?? tcc))
    if let c = config {
      let routines = c.routinesEnabled.map { $0 ? "włączone" : "wyłączone" } ?? "nieznane"
      lines.append(DoctorLine(level: .info, label: "profil",
                              detail: "imię właściciela: \(c.ownerNameSet ? "ustawione" : "brak"); język: \(c.language ?? "?"); voice.backend: \(c.voiceBackend ?? "?"); rutyny: \(routines)"))
    }
    return lines
  }

  private func flagsLine() -> DoctorLine {
    let label = "claude.flags"
    guard let missing = claudeFlagsMissing else {
      return DoctorLine(level: .info, label: label, detail: "nie da się ustalić (claude --help bez odpowiedzi w 5 s albo nieznane wyjście)")
    }
    if !missing.isEmpty {
      return DoctorLine(level: .warn, label: label,
                        detail: "claude --help nie wymienia: \(missing.joined(separator: ", ")) — zadania z tablicy mogą nie ruszyć; zaktualizuj Claude Code (claude update)")
    }
    return DoctorLine(level: .ok, label: label, detail: "flagi zadań w claude --help: \((claudeFlagsRequired ?? []).joined(separator: " "))")
  }

  private func claudeLines() -> [DoctorLine] {
    guard let state = claudeState else { return [] }
    if state == "pending" {
      return [DoctorLine(level: .info, label: "claude.version", detail: "wyszukiwanie binarki jeszcze trwa — sprawdź ponownie za chwilę")]
    }
    if state == "missing" {
      return bins["claude"]?.ok == true
        ? [DoctorLine(level: .warn, label: "claude.version", detail: "zadania nie znalazły binarki claude, którą widzi feed — uruchom ponownie tablicę")]
        : []
    }
    let min = claudeMin ?? "?"
    let version: DoctorLine
    if let v = claudeVersion {
      version = claudeMinOk == false
        ? DoctorLine(level: .warn, label: "claude.version", detail: "\(v) < \(min) — zaktualizuj Claude Code (claude update)")
        : DoctorLine(level: .ok, label: "claude.version", detail: "\(v) (≥ \(min))")
    } else {
      version = DoctorLine(level: .warn, label: "claude.version", detail: "wersja nieznana (claude --version bez odpowiedzi w 5 s albo nieznane wyjście)")
    }
    let auth: DoctorLine
    switch claudeLoggedIn {
    case true?: auth = DoctorLine(level: .ok, label: "claude.auth", detail: "zalogowany (claude auth status)")
    case false?: auth = DoctorLine(level: .fail, label: "claude.auth", detail: "Claude Code nie jest zalogowany. Otwórz Terminal, wpisz claude i /login.")
    case nil: auth = DoctorLine(level: .info, label: "claude.auth", detail: "nie da się ustalić (claude auth status bez jednoznacznej odpowiedzi albo w toku)")
    }
    return [version, auth]
  }

  private func voiceLine(_ v: Voice) -> DoctorLine {
    let label = "voice.wav"
    let page = "; tor strony (ffmpeg): \(v.page == true ? "tak" : "nie")"
    if let b = v.backend, b != "auto", b != "whisper" {           // `voiceBackendUsesDaemon` w commander-voice.ts
      return DoctorLine(level: .info, label: label,
                        detail: "nieużywany: voice.backend=\(b) (demon nie transkrybuje)\(v.wav ? "; whisper-cli i model są" : "")")
    }
    if v.wav {
      return DoctorLine(level: .ok, label: label,
                        detail: "whisper-cli + model: WAV 16 kHz mono z aplikacji bez ffmpeg\(v.language.map { ", -l \($0)" } ?? "")\(page)")
    }
    let whisper = bins["whisper"]
    let missing = whisper?.ok != true ? "brak whisper-cli (\(whisper?.path ?? "nie znaleziono"))" : "brak modelu \(v.modelPath ?? "?")"
    if v.backend == "whisper" { return DoctorLine(level: .warn, label: label, detail: "voice.backend=whisper, ale \(missing)") }
    return whisper?.ok == true
      ? DoctorLine(level: .warn, label: label, detail: "\(missing) (whisper-cli jest)")
      : DoctorLine(level: .info, label: label, detail: "\(missing) — opcja zaawansowana; bez niej głos rozpoznaje aplikacja albo tylko tekst")
  }
}

/// `commander` z `/api/capabilities` i trasy agentów (pola używane przez aplikację: transkrypcja WAV, K0-22d).
public struct APICommander: Equatable, Sendable {
  public var name: String?
  public var plannerAvailable: Bool?
  public var directAvailable: Bool?
  public var transcription: Bool?
  public var transcriptionWav: Bool?
  public var voiceBackend: String?
  public var voiceLanguage: String?

  public init(name: String? = nil, plannerAvailable: Bool? = nil, directAvailable: Bool? = nil, transcription: Bool? = nil,
              transcriptionWav: Bool? = nil, voiceBackend: String? = nil, voiceLanguage: String? = nil) {
    self.name = name
    self.plannerAvailable = plannerAvailable
    self.directAvailable = directAvailable
    self.transcription = transcription
    self.transcriptionWav = transcriptionWav
    self.voiceBackend = voiceBackend
    self.voiceLanguage = voiceLanguage
  }

  static func decode(fields c: JSONFields) throws -> APICommander {
    var m = APICommander(name: try c.optString("name"), plannerAvailable: try c.optBool("plannerAvailable"),
                         directAvailable: try c.optBool("directAvailable"), transcription: try c.optBool("transcription"),
                         transcriptionWav: try c.optBool("transcriptionWav"))
    if let v = try c.optObject("voice") {
      m.voiceBackend = try v.optString("backend")
      m.voiceLanguage = try v.optString("language")
    }
    return m
  }
}

/// `tasks` z `/api/capabilities` (D1 v2 §7.1; od WP1-D7/D8 — wcześniej brak sekcji): dostępność zadań i Claude Code.
public struct APITasks: Equatable, Sendable {
  public var available: Bool
  /// `no-claude` | `not-logged-in` | `cli-protocol` | `embedded` | nil.
  public var reason: String?
  public var running: Int?
  public var maxConcurrent: Int?
  public var claudeFound: Bool?
  public var claudeVersion: String?
  public var claudeLoggedIn: Bool?
  public var claudeBelowVerified: Bool?

  public init(available: Bool, reason: String? = nil, running: Int? = nil, maxConcurrent: Int? = nil,
              claudeFound: Bool? = nil, claudeVersion: String? = nil, claudeLoggedIn: Bool? = nil,
              claudeBelowVerified: Bool? = nil) {
    self.available = available
    self.reason = reason
    self.running = running
    self.maxConcurrent = maxConcurrent
    self.claudeFound = claudeFound
    self.claudeVersion = claudeVersion
    self.claudeLoggedIn = claudeLoggedIn
    self.claudeBelowVerified = claudeBelowVerified
  }

  static func decode(fields t: JSONFields) throws -> APITasks {
    var x = APITasks(available: try t.bool("available"), reason: try t.optString("reason"), running: try t.optInt("running"),
                     maxConcurrent: try t.optInt("maxConcurrent") ?? t.optInt("max"))
    if let c = try t.optObject("claude") {
      x.claudeFound = try c.optBool("found")
      x.claudeVersion = try c.optString("version")
      x.claudeLoggedIn = try c.optBool("loggedIn")
      x.claudeBelowVerified = try c.optBool("belowVerified")
    }
    return x
  }
}

/// Odpowiedź `GET /api/capabilities` (handshake bez efektów ubocznych).
public struct APICapabilities: Equatable, Sendable {
  public var ok: Bool
  public var protocolVersion: Int?
  public var serverInstanceId: String?
  public var mode: String?
  public var leaseMs: Int?
  public var terminalDialogs: Bool?
  public var commander: APICommander?
  public var routinesAvailable: Bool?
  public var routinesVersion: Int?
  public var routinesImport: Bool?
  /// Sekcja `input` (tylko demon): wysyłka do terminala i strażnik peer.
  public var inputTerminalSend: Bool?
  public var inputPeerGuard: Bool?
  /// nil = demon bez zadań D1 (sekcja dochodzi w WP1-D7/D8).
  public var tasks: APITasks?

  public init(ok: Bool = true, protocolVersion: Int? = nil, serverInstanceId: String? = nil, mode: String? = nil,
              leaseMs: Int? = nil, terminalDialogs: Bool? = nil, commander: APICommander? = nil,
              routinesAvailable: Bool? = nil, routinesVersion: Int? = nil, routinesImport: Bool? = nil,
              inputTerminalSend: Bool? = nil, inputPeerGuard: Bool? = nil, tasks: APITasks? = nil) {
    self.ok = ok
    self.protocolVersion = protocolVersion
    self.serverInstanceId = serverInstanceId
    self.mode = mode
    self.leaseMs = leaseMs
    self.terminalDialogs = terminalDialogs
    self.commander = commander
    self.routinesAvailable = routinesAvailable
    self.routinesVersion = routinesVersion
    self.routinesImport = routinesImport
    self.inputTerminalSend = inputTerminalSend
    self.inputPeerGuard = inputPeerGuard
    self.tasks = tasks
  }

  public static func decode(_ data: Data) throws -> APICapabilities {
    let r = JSONFields(try DaemonJSON.rootObject(data), path: "")
    var c = APICapabilities(ok: try r.bool("ok"), protocolVersion: try r.optInt("protocol"),
                            serverInstanceId: try r.optString("serverInstanceId"), mode: try r.optString("mode"))
    // Kanoniczny klucz `controlBridge`; `bridge` to alias starszego demona.
    if let b = try r.optObject("controlBridge") ?? r.optObject("bridge") {
      c.leaseMs = try b.optInt("leaseMs")
      c.terminalDialogs = try b.optBool("terminalDialogs")
    }
    c.commander = try r.optObject("commander").map(APICommander.decode(fields:))
    if let rt = try r.optObject("routines") {
      c.routinesAvailable = try rt.optBool("available")
      c.routinesVersion = try rt.optInt("version")
      c.routinesImport = try rt.optBool("import")
    }
    if let i = try r.optObject("input") {
      c.inputTerminalSend = try i.optBool("terminalSend")
      c.inputPeerGuard = try i.optBool("peerGuard")
    }
    c.tasks = try r.optObject("tasks").map(APITasks.decode(fields:))
    return c
  }
}

/// Odpowiedź `GET /api/agents?monitor=1` (bez dotykania widza). Z list treści użytkownika (`agents` — tytuły sesji
/// i zadań, `settled`, `routines.due`/`running`) zostają wyłącznie liczby.
public struct APIAgents: Equatable, Sendable {
  public var now: Double?
  public var build: String?
  public var agentCount: Int
  /// `net.online`: nil = jeszcze nie wiadomo (piaskownica A5, pierwsze 30 s po starcie).
  public var netOnline: Bool?
  public var netTarget: String?
  public var netCheckedAt: Double?
  public var netOutages: Int
  /// Przerwa sieci w toku (`outages[].to == null`).
  public var netOutageOpen: Bool
  public var netStalled: Int
  /// `owner.idleMs`: nil w piaskownicy (brak `ioreg`), liczba w produkcji.
  public var ownerIdleMs: Double?
  public var judgeQueued: Int?
  public var judgeRunning: Int?
  public var judgeCallsLastHour: Int?
  public var judgeCapPerHour: Int?
  public var hidden: Int?
  public var commander: APICommander?
  public var settledCount: Int
  public var routinesEnabled: Bool?
  public var routinesOpen: Int?
  public var routinesDue: Int?
  public var routinesRunning: Int?
  public var monitorOnly: Bool?
  public var serverInstanceId: String?
  public var tasks: APITasks?

  public init(agentCount: Int = 0) {
    self.agentCount = agentCount
    netOutages = 0
    netOutageOpen = false
    netStalled = 0
    settledCount = 0
  }

  public static func decode(_ data: Data) throws -> APIAgents {
    let r = JSONFields(try DaemonJSON.rootObject(data), path: "")
    var a = APIAgents(agentCount: try r.optArrayCount("agents") ?? 0)
    a.now = try r.optDouble("now")
    a.build = try r.optString("build")
    if let n = try r.optObject("net") {
      a.netOnline = try n.optBool("online")
      a.netTarget = try n.optString("target")
      a.netCheckedAt = try n.optDouble("checkedAt")
      let outages = try n.optObjects("outages") ?? []
      a.netOutages = outages.count
      a.netOutageOpen = try outages.contains { o in
        _ = try o.optDouble("from")
        return try o.optDouble("to") == nil
      }
      a.netStalled = try n.optStrings("stalled")?.count ?? 0
    }
    a.ownerIdleMs = try r.optObject("owner").flatMap { try $0.optDouble("idleMs") }
    if let j = try r.optObject("judge") {
      a.judgeQueued = try j.optInt("queued")
      a.judgeRunning = try j.optInt("running")
      a.judgeCallsLastHour = try j.optInt("callsLastHour")
      a.judgeCapPerHour = try j.optInt("capPerHour")
    }
    a.hidden = try r.optInt("hidden")
    a.commander = try r.optObject("commander").map(APICommander.decode(fields:))
    a.settledCount = try r.optArrayCount("settled") ?? 0
    if let rt = try r.optObject("routines") {
      a.routinesEnabled = try rt.optBool("enabled")
      a.routinesOpen = try rt.optInt("open")
      a.routinesDue = try rt.optArrayCount("due")
      a.routinesRunning = try rt.optArrayCount("running")
    }
    a.monitorOnly = try r.optBool("monitorOnly")
    a.serverInstanceId = try r.optString("serverInstanceId")
    a.tasks = try r.optObject("tasks").map(APITasks.decode(fields:))
    return a
  }
}

extension DaemonJSON {
  static func host(_ h: JSONFields) throws -> APIHostSummary {
    APIHostSummary(app: try h.optString("app"), pid: try h.optInt("pid"), slot: try h.optInt("slot"),
                   terminals: try h.optInt("terminals"))
  }
}

extension JSONFields {
  /// Liczba elementów listy (elementy nieczytane); nil przy braku klucza i `null`.
  func optArrayCount(_ k: String) throws -> Int? {
    guard let v = raw(k) else { return nil }
    guard let a = v as? [Any] else { throw DaemonJSONError.badValue(key(k)) }
    return a.count
  }

  /// Słownik liczb całkowitych (`routines.skipped`).
  func optIntMap(_ k: String) throws -> [String: Int]? {
    guard let v = raw(k) else { return nil }
    guard let o = v as? [String: Any] else { throw DaemonJSONError.badValue(key(k)) }
    var out: [String: Int] = [:]
    for (name, n) in o {
      guard let i = jsonInt(n) else { throw DaemonJSONError.badValue("\(key(k)).\(name)") }
      out[name] = i
    }
    return out
  }
}
