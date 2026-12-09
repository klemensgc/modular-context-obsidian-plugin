// Ścieżki tablicy i demona widziane z aplikacji (D3 v2 §11.1) — lustro resolveDockPaths z
// core/packages/daemon/src/paths.ts: <dir> = ~/.modular-context/dock, MC_DOCK_DIR przenosi tam wszystko (z rejestrem
// sesji, katalogiem sędziego i logami), MC_DOCK_PORT = liczba całkowita 1025…65535, ścieżka host.sock ≤ 103 B
// (sun_path macOS). Aplikacja i demon liczą te same ścieżki z tego samego env, więc testy z MC_DOCK_DIR=<tmp>
// (K0-37) nie dotykają prawdziwego ~/.modular-context. Bez efektów ubocznych: nic nie tworzy i nic nie czyta z dysku.
import Foundation

/// Port tablicy, gdy nie ma MC_DOCK_PORT (`DOCK_PORT_DEFAULT` w paths.ts).
public let DOCK_PORT_DEFAULT = 47823
/// Port furtki zdalnego dostępu przy katalogu domyślnym (WP-REMOTE, Z16; `DOCK_REMOTE_PORT_DEFAULT` w paths.ts).
public let DOCK_REMOTE_PORT_DEFAULT = 47824
/// Limit sun_path gniazda uniksowego na macOS (104 B z NUL-em), jak `SUN_PATH_MAX` w paths.ts.
let DOCK_SUN_PATH_MAX = 103

public enum DockPathsError: Error, Equatable, CustomStringConvertible {
  /// MC_DOCK_PORT nie jest liczbą całkowitą 1025…65535 (wartość przycięta do 20 znaków).
  case badPort(String)
  /// MC_DOCK_REMOTE_PORT nie jest liczbą całkowitą 1025…65535 (wartość przycięta do 20 znaków).
  case badRemotePort(String)
  /// MC_DOCK_REMOTE_PORT równy portowi tablicy.
  case remotePortEqualsPort(Int)
  /// Ścieżka host.sock dłuższa niż limit sun_path (liczba bajtów UTF-8).
  case socketPathTooLong(Int)

  public var description: String {
    switch self {
    case let .badPort(v): return "MC_DOCK_PORT musi być liczbą całkowitą 1025..65535 (jest: \(v))"
    case let .badRemotePort(v): return "MC_DOCK_REMOTE_PORT must be an integer from 1025 to 65535 (got: \(v))"
    case let .remotePortEqualsPort(p): return "MC_DOCK_REMOTE_PORT must differ from the board port (\(p))"
    case let .socketPathTooLong(n): return "ścieżka gniazda za długa (\(n) B > \(DOCK_SUN_PATH_MAX) B, limit sun_path macOS)"
    }
  }
}

public struct DockPaths: Equatable, Sendable {
  public let home: String
  /// Katalog danych tablicy (`<dir>`).
  public let dir: String
  /// true, gdy `dir` pochodzi z MC_DOCK_DIR.
  public let custom: Bool
  public let port: Int
  /// Port furtki zdalnego dostępu (WP-REMOTE, PLAN §4 „Port”): MC_DOCK_REMOTE_PORT albo 47824 przy katalogu
  /// domyślnym; przy MC_DOCK_DIR bez zmiennej = nil (furtka `no-port`). Nigdy równy `port`.
  public let remotePort: Int?

  /// Ścieżki bez sprawdzania env: `dir == nil` → `~/.modular-context/dock`. Port nie jest tu sprawdzany.
  /// `remotePort` nil = domyślny dla katalogu (47824 przy domyślnym, brak przy własnym; brak też, gdy 47824 = `port`).
  public init(home: String, dir: String? = nil, port: Int = DOCK_PORT_DEFAULT, remotePort: Int? = nil) {
    self.home = home
    self.custom = dir != nil
    self.dir = dir ?? DockPaths.join(home, ".modular-context", "dock")
    self.port = port
    self.remotePort = remotePort ?? ((dir == nil && port != DOCK_REMOTE_PORT_DEFAULT) ? DOCK_REMOTE_PORT_DEFAULT : nil)
  }

  /// Ścieżki z env (MC_DOCK_DIR, MC_DOCK_PORT) i katalogu domowego (`home`, potem `HOME` z env, potem
  /// NSHomeDirectory()). Względne MC_DOCK_DIR liczy się od `cwd` (jak path.resolve w demonie).
  public static func resolve(env: [String: String], home: String? = nil,
                             cwd: String = FileManager.default.currentDirectoryPath) throws -> DockPaths {
    let h = home ?? env["HOME"] ?? NSHomeDirectory()
    let rawDir = env["MC_DOCK_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var port = DOCK_PORT_DEFAULT
    let rawPort = env["MC_DOCK_PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !rawPort.isEmpty {
      guard rawPort.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let n = Int(rawPort), (1025...65535).contains(n) else {
        throw DockPathsError.badPort(String(rawPort.prefix(20)))
      }
      port = n
    }
    var remote: Int?
    let rawRemote = env["MC_DOCK_REMOTE_PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !rawRemote.isEmpty {
      guard rawRemote.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let n = Int(rawRemote), (1025...65535).contains(n) else {
        throw DockPathsError.badRemotePort(String(rawRemote.prefix(20)))
      }
      guard n != port else { throw DockPathsError.remotePortEqualsPort(n) }
      remote = n
    }
    let p = DockPaths(home: h, dir: rawDir.isEmpty ? nil : absolute(rawDir, cwd: cwd), port: port, remotePort: remote)
    let n = p.socket.utf8.count
    if n > DOCK_SUN_PATH_MAX { throw DockPathsError.socketPathTooLong(n) }
    return p
  }

  // ── <dir> (paths.ts i D3 v2 §11.1) ──
  public var settings: String { DockPaths.join(dir, "settings.json") }
  public var state: String { DockPaths.join(dir, "state.json") }
  public var lock: String { DockPaths.join(dir, "dockd.lock") }
  public var socket: String { DockPaths.join(dir, "host.sock") }
  public var token: String { DockPaths.join(dir, "host.token") }
  /// Launcher hooków `SessionStart` (K0-01).
  public var launcher: String { DockPaths.join(dir, "dock-hook.sh") }
  /// Blokada zapisu hooków `open wx` (K0-15).
  public var hooksLock: String { DockPaths.join(dir, "hooks.lock") }
  public var installState: String { DockPaths.join(dir, "install-state.json") }
  public var backups: String { DockPaths.join(dir, "backups") }
  /// Kalibracja dotyku (dawne `CAL_FILE` w main.swift).
  public var calibration: String { DockPaths.join(dir, "ekranik-kalibracja.json") }
  /// Zrzuty ekranu `<name>.png` (K0-21).
  public var captures: String { DockPaths.join(dir, "captures") }
  /// Historia poleceń rutyn — odinstalowanie zawsze ją usuwa (K0-27).
  public var history: String { DockPaths.join(dir, "history.jsonl") }
  public var routines: String { DockPaths.join(dir, "routines.json") }
  /// Kopia demona instalowana przez `dockd install` (stare instalacje, D3 v2 §11.2).
  public var daemonDir: String { DockPaths.join(dir, "daemon") }

  // ── poza <dir>, gdy bez MC_DOCK_DIR (wspólne z wtyczką Obsidiana w trybie embedded) ──
  public var sessionsRegistry: String {
    custom ? DockPaths.join(dir, "sessions.json") : DockPaths.join(home, ".claude", "mc-dock-sessions.json")
  }
  public var judgeCwd: String {
    custom ? DockPaths.join(dir, "judge-cwd") : DockPaths.join(home, ".claude", "mc-dock-judge")
  }

  // ── logi ──
  public var logDir: String { custom ? dir : DockPaths.join(home, "Library", "Logs", "modular-context") }
  public var daemonLog: String { DockPaths.join(logDir, "dockd.log") }
  public var daemonStdoutLog: String { DockPaths.join(logDir, "dockd.stdout.log") }
  public var daemonStderrLog: String { DockPaths.join(logDir, "dockd.stderr.log") }
  /// Log aplikacji (D3 v2 §11.1; zastępuje /tmp/ekranik.log).
  public var appLog: String { DockPaths.join(logDir, "moduleone-app.log") }

  // ── aplikacja i stare instalacje ──
  public var appSupportDir: String { DockPaths.join(home, "Library", "Application Support", "moduleONE") }
  /// Blokada jednej instancji aplikacji (zamiast /tmp/ekranik.lock), niezależna od MC_DOCK_DIR: dwie kopie
  /// z różnymi katalogami i tak przejęłyby ten sam dotyk.
  public var appLock: String { DockPaths.join(appSupportDir, "app.lock") }
  public var legacyDockPlist: String { DockPaths.join(home, "Library", "LaunchAgents", "com.modular-context.dock.plist") }
  public var legacyEkranikPlist: String { DockPaths.join(home, "Library", "LaunchAgents", "com.modular-context.ekranik.plist") }

  /// Adres tablicy na tym Macu.
  public var boardURL: URL { URL(string: "http://127.0.0.1:\(port)/")! }

  static func join(_ base: String, _ parts: String...) -> String {
    parts.reduce(base) { ($0 as NSString).appendingPathComponent($1) }
  }

  /// Ścieżka bezwzględna i znormalizowana jak path.resolve (POSIX): `.` i `..` zwinięte, bez końcowego `/`,
  /// bez rozwijania `~` i bez rozwiązywania dowiązań.
  static func absolute(_ path: String, cwd: String) -> String {
    let full = path.hasPrefix("/") ? path : cwd + "/" + path
    var out: [Substring] = []
    for c in full.split(separator: "/", omittingEmptySubsequences: true) {
      if c == "." { continue }
      if c == ".." { if !out.isEmpty { out.removeLast() }; continue }
      out.append(c)
    }
    return "/" + out.joined(separator: "/")
  }
}
