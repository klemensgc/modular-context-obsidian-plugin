// Środowisko z powłoki logowania dla demona (D3 v2 §3.1 pkt 5, D29; K0-03, K0-03a, K0-03b): aplikacja z Findera
// dostaje od launchd tylko minimalny PATH, a demon i jego zadania `claude -p` mają widzieć te same narzędzia
// i ustawienia co Terminal. Tu: lista dozwolona K0-03b (`LoginEnvPolicy`), polecenie sondy i parsowanie jej wyjścia
// (`LoginShellParse`); uruchomienie powłoki = `LoginShellEnv` w aplikacji.
//
// Sonda: `/bin/zsh -lc 'printf %s "$1"; /usr/bin/env -0; printf %s "$2"' zsh <początek> <koniec>` — znaczniki
// `\036MO\036…` z losowym tokenem jako argumenty pozycyjne (bez cytowania w skrypcie), więc śmieci z `.zprofile`
// przed znacznikiem i wyjście `.zlogout` po nim są pomijane, a wartość zmiennej nie podrobi znacznika. `env -0`
// zamiast `printf "$PATH" "$LANG"` z D3 §3.1, bo K0-03a/b dokłada zmienne z przedrostkami (`ANTHROPIC_*`,
// `CLAUDE_CODE_*`, `AWS_*`), proxy i tożsamość. Zapas (D29), gdy sonda zawiedzie (brak znacznika, limit czasu, błąd
// uruchomienia, za dużo wyjścia) **albo da pusty wynik** (znaczniki są, ale między nimi ani jednego wpisu
// `KLUCZ=wartość\0` — np. `env` bez `-0` na starszym macOS, K0-03b): `HOME` = katalog domowy, `LANG` wg `language`,
// `PATH` = `~/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin`, a wynik jest oznaczony ostrzeżeniem
// (`LoginShellResult.isWarning`), nigdy jako cichy sukces. Pusty `HOME`/`PATH`/`LANG` z udanej sondy też dostaje
// wartość zapasową (bez ostrzeżenia).
import Foundation

/// Lista dozwolona env demona i zadań (K0-03b = K0-03a + `USER TMPDIR SHELL`): `HOME LANG PATH USER TMPDIR SHELL
/// CLAUDE_CONFIG_DIR ANTHROPIC_* CLAUDE_CODE_* AWS_*` + 6 zmiennych proxy. Nigdy `NODE_OPTIONS`, `NODE_PATH`, `DYLD_*`;
/// zawsze odpadają `CLAUDE_CODE_ENTRYPOINT` i `CLAUDECODE` (K0-03b: mogłyby pochodzić z zewnętrznej sesji Claude, z
/// której uruchomiono aplikację; odziedziczone `cli` zrobiłoby z zadania sesję interaktywną dla bramki rutyn K0-25,
/// K0-18). `TMPDIR` daje demonowi i `claude -p` prywatny katalog tymczasowy użytkownika zamiast `/tmp`.
public enum LoginEnvPolicy {
  public static let keys: Set<String> = [
    "HOME", "LANG", "PATH", "USER", "TMPDIR", "SHELL", "CLAUDE_CONFIG_DIR",
    "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
    // Telemetry off switches: read from the login shell, so a variable added to the shell profile reaches the service.
    "MO_TELEMETRY", "MODULAROS_TELEMETRY_DISABLED", "DO_NOT_TRACK",
  ]
  public static let prefixes = ["ANTHROPIC_", "CLAUDE_CODE_", "AWS_"]
  /// Odrzucane zawsze, także gdy pasują do przedrostka (K0-03b).
  public static let drop: Set<String> = ["CLAUDE_CODE_ENTRYPOINT", "CLAUDECODE"]
  /// Tożsamość potrzebna samej powłoce sondy. `USER`, `SHELL`, `TMPDIR` są też na liście (K0-03b); `LOGNAME`
  /// wyłącznie dla powłoki — nie trafia do wyniku ani do demona.
  public static let shellIdentityKeys = ["USER", "LOGNAME", "SHELL", "TMPDIR"]

  public static func allows(_ name: String) -> Bool {
    guard isEnvName(name), name != "NODE_OPTIONS", name != "NODE_PATH", !name.hasPrefix("DYLD_"),
          !drop.contains(name) else { return false }
    return keys.contains(name) || prefixes.contains { name.hasPrefix($0) && name.count > $0.count }
  }

  public static func filter(_ env: [String: String]) -> [String: String] {
    env.filter { allows($0.key) }
  }

  /// Env, z którym startuje powłoka sondy: lista K0-03b z env aplikacji + tożsamość użytkownika — wynik to profil
  /// użytkownika, a nie zmienne terminala, z którego ktoś uruchomił aplikację (`CLAUDECODE`, `TERM_*`).
  public static func probeBaseEnv(_ env: [String: String]) -> [String: String] {
    var out = filter(env)
    for k in shellIdentityKeys { if let v = env[k], !v.isEmpty { out[k] = v } }
    return out
  }

  /// `^[A-Za-z_][A-Za-z0-9_]*$` (nazwa przyjmowana przez powłokę).
  static func isEnvName(_ s: String) -> Bool {
    guard let first = s.unicodeScalars.first else { return false }
    func letter(_ c: Unicode.Scalar) -> Bool { ("A"..."Z").contains(c) || ("a"..."z").contains(c) || c == "_" }
    return letter(first) && s.unicodeScalars.allSatisfy { letter($0) || ("0"..."9").contains($0) }
  }
}

/// Dlaczego użyto zapasu D29.
public enum LoginShellFallback: String, Equatable, Sendable {
  case noMarker = "no-marker"
  case timeout
  case spawnFailed = "spawn-failed"
  case tooBig = "too-big"
  /// Znaczniki przyszły, ale `env -0` nie dało ani jednego wpisu `KLUCZ=wartość\0` (K0-03b, „pusty wynik”).
  case empty
}

public enum LoginShellSource: Equatable, Sendable {
  case loginShell
  case fallback(LoginShellFallback)
}

public struct LoginShellResult: Equatable, Sendable {
  /// Gotowe env dla demona: lista K0-03b, zawsze z niepustymi `HOME`, `LANG`, `PATH`.
  public var env: [String: String]
  public var source: LoginShellSource
  /// Które z `HOME`, `LANG`, `PATH` wzięto z zapasu (do logu: nazwy, nigdy wartości).
  public var filled: [String]

  public init(env: [String: String], source: LoginShellSource, filled: [String]) {
    self.env = env
    self.source = source
    self.filled = filled
  }

  /// Sonda nie dała środowiska użytkownika i demon dostanie sam zapas `HOME PATH LANG` (bez proxy, `ANTHROPIC_*`,
  /// `AWS_*`, `CLAUDE_CONFIG_DIR`) — ostrzeżenie w logu (i w Stanie), nie cichy sukces (K0-03b).
  public var isWarning: Bool { source != .loginShell }

  /// Do logu: źródło i liczby, bez wartości; przy zapasie z przedrostkiem „ostrzeżenie:”.
  public var logDescription: String {
    let src: String
    switch source {
    case .loginShell: src = "powłoka logowania"
    case let .fallback(r): src = "ostrzeżenie: zapas (\(r.rawValue)) zamiast środowiska powłoki logowania"
    }
    return "\(src), zmiennych \(env.count)" + (filled.isEmpty ? "" : ", z zapasu: \(filled.joined(separator: " "))")
  }
}

public enum LoginShellParse {
  /// Powłoka logowania macOS (K0-03).
  public static let shell = "/bin/zsh"
  /// Limit sondy (D3 v2 §3.1 pkt 5).
  public static let timeoutMs = 5000
  /// Skrypt sondy; `$1`/`$2` = znaczniki (argumenty pozycyjne po `$0`).
  public static let script = #"printf %s "$1"; /usr/bin/env -0; printf %s "$2""#

  /// Znaczniki z tokenem (16 znaków [0-9a-f] z `token()`).
  public static func markers(token: String) -> (start: String, end: String) {
    ("\u{1E}MO\u{1E}\(token)\u{1E}", "\u{1E}OM\u{1E}\(token)\u{1E}")
  }

  public static func token() -> String {
    (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
  }

  /// argv powłoki: `-lc <skrypt> zsh <początek> <koniec>`.
  public static func arguments(start: String, end: String) -> [String] { ["-lc", script, "zsh", start, end] }

  /// Treść między znacznikami jako słownik (`env -0`: `KLUCZ=wartość\0`); nil, gdy brak któregoś znacznika.
  /// Wszystko przed pierwszym znacznikiem początku (śmieci z profilu) i po znaczniku końca jest pomijane.
  /// Liczą się wyłącznie wpisy zakończone `\0` (tak pisze `env -0`): wyjście bez `\0` (np. `env` bez `-0`, wpisy
  /// rozdzielone nową linią) daje pusty słownik, a nie jeden sklejony wpis. Wpisy bez `=` albo z niedozwoloną nazwą
  /// odpadają; filtr listy K0-03b robi `resolve`. Pusty słownik = „pusty wynik” (`result` → zapas `.empty`).
  public static func parse(_ out: Data, start: String, end: String) -> [String: String]? {
    let s = Data(start.utf8), e = Data(end.utf8)
    guard let a = out.range(of: s), let b = out.range(of: e, in: a.upperBound..<out.endIndex) else { return nil }
    let between = out[a.upperBound..<b.lowerBound]
    // Fragment po ostatnim `\0` (albo całość, gdy `\0` brak) nie jest wpisem `env -0`.
    let body = between.lastIndex(of: 0).map { between[between.startIndex...$0] } ?? between.prefix(0)
    var env: [String: String] = [:]
    for entry in body.split(separator: 0, omittingEmptySubsequences: true) {
      guard let eq = entry.firstIndex(of: UInt8(ascii: "=")) else { continue }
      let name = String(decoding: entry[entry.startIndex..<eq], as: UTF8.self)
      guard LoginEnvPolicy.isEnvName(name) else { continue }
      env[name] = String(decoding: entry[entry.index(after: eq)...], as: UTF8.self)
    }
    return env
  }

  /// `LANG` wg `language` (K0-13: `pl` | `en`; inne → `pl`).
  public static func lang(for language: String) -> String { language == "en" ? "en_US.UTF-8" : "pl_PL.UTF-8" }

  /// `PATH` zapasowy (D29).
  public static func fallbackPath(home: String) -> String {
    ["\((home as NSString).appendingPathComponent(".local/bin"))", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
      .joined(separator: ":")
  }

  /// Wynik końcowy: lista K0-03b z sondy (albo nic przy zapasie) + niepuste `HOME`, `PATH`, `LANG`.
  public static func resolve(parsed: [String: String]?, reason: LoginShellFallback?, home: String,
                             language: String) -> LoginShellResult {
    var env = reason == nil ? LoginEnvPolicy.filter(parsed ?? [:]) : [:]
    var filled: [String] = []
    if (env["HOME"] ?? "").isEmpty { env["HOME"] = home; filled.append("HOME") }
    if (env["PATH"] ?? "").isEmpty { env["PATH"] = fallbackPath(home: env["HOME"] ?? home); filled.append("PATH") }
    if (env["LANG"] ?? "").isEmpty { env["LANG"] = lang(for: language); filled.append("LANG") }
    return LoginShellResult(env: env, source: reason.map { .fallback($0) } ?? .loginShell, filled: filled)
  }

  /// Z wyniku uruchomienia sondy (`BoundedProcess.run` z `until: koniec`). Pusty wynik między znacznikami → zapas
  /// `.empty` z ostrzeżeniem (K0-03b), nie sukces z samymi wartościami zapasowymi.
  public static func result(of run: BoundedResult, start: String, end: String, home: String,
                            language: String) -> LoginShellResult {
    if run.error != nil { return resolve(parsed: nil, reason: .spawnFailed, home: home, language: language) }
    if let parsed = parse(run.stdout, start: start, end: end) {
      if parsed.isEmpty { return resolve(parsed: nil, reason: .empty, home: home, language: language) }
      return resolve(parsed: parsed, reason: nil, home: home, language: language)
    }
    let reason: LoginShellFallback = run.timedOut ? .timeout : run.truncated ? .tooBig : .noMarker
    return resolve(parsed: nil, reason: reason, home: home, language: language)
  }
}
