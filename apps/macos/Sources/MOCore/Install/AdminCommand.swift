// Jedno polecenie administratora (K0-34, D3 v2 §7.2; WP2-10): instalacja sterownika UsbDisplay z pkg w bundlu.
// Ten plik tylko **buduje** argv i rozpoznaje wynik — nic nie uruchamia (wykonanie: `moduleONE/Display/
// UsbDisplayDriver.swift`, na prośbę użytkownika w kroku 4 kreatora albo „napraw…” w menu statusu; testy nigdy).
//
// Postać (D3 §7.2): `/usr/bin/osascript -e <AppleScript> … <SKRYPT> <pkg> <sha256> <teamID> <tekst monitu>`.
// AppleScript i skrypt powłoki są stałymi bez żadnych danych: ścieżka pkg i oczekiwane wartości z `UsbDisplay.json`
// idą wyłącznie w argv, a AppleScript skleja polecenie z `quoted form of` każdego argumentu, więc spacje, `'`, `"`,
// `$(…)` i `;` w ścieżce nigdy nie są interpretowane przez powłokę. Odstępstwo od dosłownego tekstu D3 (świadome,
// to samo działanie): AppleScript przechodzi pętlą po argumentach 2…n−1 (ostatni = tekst monitu), zamiast wypisywać
// `item 2`, `item 3`, `item 4` — ten sam budowniczy obsłuży usunięcie sterownika (D3 §7.3, WP2-17) z dowolną liczbą
// argumentów.
//
// Skrypt roota (`installScript`, `$1` pkg, `$2` SHA-256, `$3` Team ID):
//   1. kopia pkg do katalogu z `mktemp` (należy do roota: zamyka okno TOCTOU między sprawdzeniem a instalacją;
//      stała nazwa `p.pkg`, więc nazwa pliku nie trafia do wyjścia `pkgutil`),
//   2. `pkgutil --check-signature` (kod ≠ 0 → 10), Team ID w nawiasie w łańcuchu podpisu (→ 11),
//      „Notarization: trusted” (→ 12) — **bez słów o ważności certyfikatu** (K0-34: certyfikat producenta wygasa
//      2027-02-01, podpis ze znacznikiem czasu zostaje ważny, H-D4-14),
//   3. `shasum -a 256` kopii = oczekiwana suma (→ 13),
//   4. `installer -pkg <kopia> -target /`.
// `grep -F` (stały tekst) zamiast `grep` z D3: Team ID i tak jest sprawdzony (`[A-Z0-9]{10}`), a nawiasy nie są wtedy
// wzorcem. Wszystkie programy ze ścieżką bezwzględną (root ma okrojone środowisko).
import Foundation

/// Odmowa skryptu roota (kody 10–13, D3 §7.2) — dla użytkownika zawsze „uszkodzona instalacja moduleONE”.
public enum AdminRefusal: Int32, CaseIterable, Sendable {
  case signature = 10
  case teamID = 11
  case notarization = 12
  case checksum = 13

  /// Klasa do logu i raportu (D3 §7.2: „podpis”, „Team ID”, „notaryzacja”, „suma”).
  public var logClass: String {
    switch self {
    case .signature: return "podpis"
    case .teamID: return "team-id"
    case .notarization: return "notaryzacja"
    case .checksum: return "suma"
    }
  }
}

/// Wynik polecenia administratora.
public enum AdminOutcome: Equatable, Sendable {
  case success
  case refused(AdminRefusal)
  /// Użytkownik anulował monit hasła (AppleScript `-128`) — stan bez zmian.
  case cancelled
  /// Inny błąd (`installer`, `cp`, brak `osascript`…) → zapas „Otwórz instalator” (D3 §7.2). `code` = numer błędu
  /// AppleScript (dla `do shell script` = kod wyjścia polecenia), nil = nierozpoznany.
  case failed(code: Int?)

  public var logClass: String {
    switch self {
    case .success: return "ok"
    case let .refused(r): return "odmowa-\(r.logClass)"
    case .cancelled: return "anulowane"
    case let .failed(c): return "błąd(\(c.map(String.init) ?? "?"))"
    }
  }
}

/// Gotowe wywołanie: program + argumenty (do `Process`/`posix_spawn` u wykonawcy).
public struct AdminInvocation: Equatable, Sendable {
  public let executable: String
  public let arguments: [String]
  /// Pełne argv (pierwszy element = program).
  public var argv: [String] { [executable] + arguments }
}

public enum AdminCommand {
  public static let osascript = "/usr/bin/osascript"

  /// AppleScript (linie dla kolejnych `-e`): `argv` = [skrypt, argumenty…, tekst monitu]. Bez danych.
  public static let appleScript: [String] = [
    "on run argv",
    #"set c to "/bin/sh -c " & quoted form of (item 1 of argv) & " sh""#,
    "repeat with i from 2 to ((count of argv) - 1)",
    #"set c to c & " " & quoted form of (item i of argv)"#,
    "end repeat",
    "do shell script c with administrator privileges with prompt (item -1 of argv)",
    "end run",
  ]

  /// Skrypt roota instalacji sterownika (K0-34): `$1` pkg, `$2` SHA-256, `$3` Team ID. Stała bez danych.
  public static let installScript = #"""
set -eu
d=$(/usr/bin/mktemp -d /private/tmp/moduleone-pkg.XXXXXX); trap '/bin/rm -rf "$d"' EXIT
/bin/cp "$1" "$d/p.pkg"
s=$(/usr/sbin/pkgutil --check-signature "$d/p.pkg") || exit 10
printf '%s\n' "$s" | /usr/bin/grep -qF "($3)" || exit 11
printf '%s\n' "$s" | /usr/bin/grep -qF 'Notarization: trusted' || exit 12
[ "$(/usr/bin/shasum -a 256 "$d/p.pkg" | /usr/bin/cut -d' ' -f1)" = "$2" ] || exit 13
/usr/sbin/installer -pkg "$d/p.pkg" -target /
"""#

  /// Tekst monitu hasła (D3 §7.2), wg `language` z ustawień demona (K0-13; `pl` domyślnie). Aplikacja = modularOS,
  /// urządzenie = moduleONE (K0-87, DT-15).
  public static func installPrompt(language: String) -> String {
    language == "en"
      ? "modularOS is installing the display driver for moduleONE (UsbDisplay)."
      : "modularOS instaluje sterownik ekranu modułu moduleONE (UsbDisplay)."
  }

  public enum BuildError: Error, Equatable, Sendable {
    /// Pusty skrypt albo tekst monitu, argument z bajtem NUL (nie przejdzie przez argv).
    case badArgument
  }

  /// Ogólne polecenie administratora: `script` dostaje `arguments` jako `$1…$n` (`sh -c <script> sh <arg…>`).
  public static func invocation(script: String, arguments: [String], prompt: String) throws -> AdminInvocation {
    guard !script.isEmpty, !prompt.isEmpty, !(arguments + [script, prompt]).contains(where: { $0.utf8.contains(0) }) else {
      throw BuildError.badArgument
    }
    let lines = appleScript.flatMap { ["-e", $0] }
    return AdminInvocation(executable: osascript, arguments: lines + [script] + arguments + [prompt])
  }

  /// Instalacja sterownika z bundla: pkg z `resourcesDirectory/<file>`, suma i Team ID z `UsbDisplay.json`.
  /// Rzuca `UsbDisplayPackageError` przy złym opisie albo braku pkg (= „uszkodzona instalacja moduleONE”).
  public static func installDriver(package: UsbDisplayPackage, resourcesDirectory: URL, language: String = "pl",
                                   fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) })
    throws -> AdminInvocation {
    try package.validate()
    let pkg = package.packageURL(in: resourcesDirectory).standardizedFileURL.path
    guard pkg.hasPrefix("/") else { throw UsbDisplayPackageError.invalidField("file") }
    guard fileExists(pkg) else { throw UsbDisplayPackageError.missingPackage }
    return try invocation(script: installScript, arguments: [pkg, package.sha256, package.teamID],
                          prompt: installPrompt(language: language))
  }

  /// Wynik z kodu wyjścia `osascript` i jego stderr. Błąd `do shell script` kończy `osascript` kodem 1 i linią
  /// „… execution error: <komunikat> (<numer>)”, gdzie numer = kod wyjścia skryptu roota albo `-128` (anulowano).
  public static func outcome(exitStatus: Int32, stderr: String) -> AdminOutcome {
    if exitStatus == 0 { return .success }
    let t = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let r = t.range(of: #"\((-?[0-9]{1,6})\)\z"#, options: .regularExpression),
          let code = Int(t[r].dropFirst().dropLast()) else { return .failed(code: nil) }
    if code == -128 { return .cancelled }
    if let refusal = AdminRefusal(rawValue: Int32(code)) { return .refused(refusal) }
    return .failed(code: code)
  }
}
