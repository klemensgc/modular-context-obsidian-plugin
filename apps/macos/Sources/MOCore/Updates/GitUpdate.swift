// Aktualizacja jednym przyciskiem dla buildów podpisanych lokalnie. Czysta logika bez
// AppKit, testowana w `GitUpdateTests`. Całą robotę robi skrypt `scripts/aktualizuj.sh` (w bundlu:
// `Contents/Resources/update/aktualizuj.sh`); aplikacja (`Updates/GitUpdater.swift`) go uruchamia i czyta jego wiersze
// maszynowe „@@ <słowo> [wartości]”:
//   · `GitUpdateCheck.parse` — wynik `--sprawdz`: aktualna / dostępna (liczba zmian, tytuły, pierwsza budowa) /
//     offline / zajęte / błąd z klasą,
//   · `GitUpdateProgress` — postęp `--aktualizuj` z pliku logu (etap, wiersze dla człowieka, prośba o zamknięcie,
//     błąd z klasą, koniec); ten sam dekoder czyta wynik `--wtyczka`,
//   · `GitUpdateOutcome` — `ostatnia.json` po przebiegu (nowa aplikacja: „Updated to <sha> · N changes”, stara przy
//     błędzie: zdanie, „Copy Details” i ścieżka logu),
//   · `GitUpdateGate` — kiedy ta droga w ogóle działa (Sparkle nie wystartował, skrypt w bundlu, BUILDINFO z commitem),
//   · `GitUpdateSchedule` — sprawdzenie minutę po starcie i co 6 h,
//   · `GitUpdatePaths` — katalog stanu `~/Library/Application Support/modularOS/update`, log przebiegu
//     `~/Library/Logs/modular-context/aktualizacja-<data>.log`,
//   · `GitUpdateEnv` — env procesu aktualizatora (pełny PATH użytkownika, bez zmiennych agentów),
//   · `BuildVersionLabel` — „Version <data> · <commit>” w menu i w Settings,
//   · `GitUpdateCopy` — teksty (po angielsku, K0-87), tu, bo są testowane.
// Sparkle (`RelaunchPolicy.swift`, `UpdaterGate`) zostaje bez zmian: gdy build będzie miał Developer ID i notaryzację,
// Sparkle wystartuje, a ta droga sama się wyłączy (`GitUpdateGate`).
import Foundation

// MARK: - bramka

public enum GitUpdateGate {
  /// Ścieżka skryptu w `Contents/Resources/`.
  public static let bundledScript = "update/aktualizuj.sh"

  /// Ta droga działa, gdy Sparkle nie wystartował (build lokalny), bundel niesie skrypt, aplikacja leży w Aplikacjach,
  /// a BUILDINFO mówi, z jakiego commitu jest zbudowana. Gotowa aplikacja z obrazu .dmg nigdy: nie ma narzędzi budowy
  /// ani klonu, a jej `moduleONECommit` to odcisk drzewa eksportu, nie commit (aktualizacje tylko przez Sparkle).
  public static func enabled(sparkleStarted: Bool, scriptPresent: Bool, buildCommit: String?, inApplications: Bool,
                             installMode: InstallMode = .sourceBuild) -> Bool {
    installMode == .sourceBuild && !sparkleStarted && scriptPresent && inApplications && commit(buildCommit) != nil
  }

  /// `moduleONECommit` bez „-dirty”; nil, gdy to nie skrót commitu (7–40 znaków hex, małe litery).
  public static func commit(_ raw: String?) -> String? {
    guard var c = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty else { return nil }
    if c.hasSuffix("-dirty") { c.removeLast(6) }
    return GitUpdateLine.isSHA(c) ? c : nil
  }
}

// MARK: - wiersze maszynowe

public enum GitUpdateLine {
  /// „@@ słowo reszta” → (słowo, reszta); inne wiersze → nil.
  public static func split(_ line: String) -> (word: String, rest: String)? {
    guard line.hasPrefix("@@ ") else { return nil }
    let body = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
    let p = splitFirst(body)
    return p.0.isEmpty ? nil : (p.0, p.1)
  }

  /// „klasa zdanie” albo „abc1234 Tytuł” → (pierwsze słowo, reszta).
  public static func splitFirst(_ s: String) -> (String, String) {
    guard let sp = s.firstIndex(of: " ") else { return (s, "") }
    return (String(s[..<sp]), String(s[s.index(after: sp)...]).trimmingCharacters(in: .whitespaces))
  }

  public static func isSHA(_ s: String, full: Bool = false) -> Bool {
    let ok = !s.isEmpty && s.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    return ok && (full ? s.count == 40 : (7...40).contains(s.count))
  }

  /// Bez sekwencji ANSI (kolory zbuduj.sh przy terminalu) i znaków sterujących.
  public static func clean(_ s: String) -> String {
    var out = "", esc = false
    for u in s.unicodeScalars {
      if esc { if (0x40...0x7e).contains(u.value) && u != "[" { esc = false }; continue }
      if u == "\u{1b}" { esc = true; continue }
      if u.value < 0x20 && u != "\t" { continue }
      out.unicodeScalars.append(u)
    }
    return out
  }
}

// MARK: - sprawdzenie

public struct GitUpdateCheck: Equatable, Sendable {
  public enum State: String, Equatable, Sendable {
    case upToDate = "aktualna"
    case available = "dostepna"
    /// Bez sieci albo GitHub nieosiągalny: cicho, bez kosztu.
    case offline
    /// Inny przebieg trzyma blokadę (aktualizacja w toku).
    case busy = "zajete"
    case failed = "blad"
    /// Zainstalowany commit spoza historii śledzonej gałęzi (build deweloperski / z innego repo, 17.11).
    case devBuild = "obca"
  }

  public var state: State
  /// Commit zainstalowanej aplikacji (z BUILDINFO).
  public var installed: String?
  /// Pełne SHA czubka gałęzi kanału na GitHubie (wiersz `@@ main` niezależnie od nazwy gałęzi).
  public var target: String?
  /// Gałąź kanału aktualizacji (`@@ galaz`); nil = skrypt jej nie podał (starsza wersja), czyli main.
  public var branch: String?
  /// nil = nie da się policzyć (zainstalowany commit spoza historii main albo tryb na sucho).
  public var changes: Int?
  /// „abc1234 Tytuł”, najwyżej 20.
  public var titles: [String]
  /// Pierwsza budowa w klonie aktualizatora (pobiera narzędzia: dłużej).
  public var firstBuild: Bool
  public var errorClass: String?
  public var sentence: String?

  public init(state: State, installed: String? = nil, target: String? = nil, changes: Int? = nil, titles: [String] = [],
              firstBuild: Bool = false, errorClass: String? = nil, sentence: String? = nil) {
    self.state = state
    self.installed = installed
    self.target = target
    self.changes = changes
    self.titles = titles
    self.firstBuild = firstBuild
    self.errorClass = errorClass
    self.sentence = sentence
  }

  /// Nazwa gałęzi z wiersza `@@ galaz` (te same znaki co w skrypcie) albo nil.
  static func branchName(_ s: String) -> String? {
    let ok = !s.isEmpty && s.count <= 200 && !s.hasPrefix("-") && !s.hasPrefix("/") && !s.contains("..")
      && s.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/-").contains($0) }
    return ok ? s : nil
  }

  /// Wyjście `aktualizuj.sh --sprawdz`. Brak wiersza „@@ stan” = błąd (skrypt nie doszedł do końca).
  public static func parse(_ output: String, exitCode: Int32 = 0) -> GitUpdateCheck {
    var c = GitUpdateCheck(state: .failed)
    var stan = ""
    for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
      guard let (w, rest) = GitUpdateLine.split(String(raw)) else { continue }
      switch w {
      case "stan": stan = rest
      case "zainstalowana": c.installed = GitUpdateLine.isSHA(rest) ? rest : nil
      case "main": c.target = GitUpdateLine.isSHA(rest, full: true) ? rest : nil
      case "galaz": c.branch = GitUpdateCheck.branchName(rest)
      case "zmian": c.changes = Int(rest).flatMap { $0 >= 0 ? $0 : nil }
      case "pierwsza": c.firstBuild = rest == "tak"
      case "zmiana":
        let t = GitUpdateLine.clean(rest)
        if c.titles.count < 20, GitUpdateLine.isSHA(GitUpdateLine.splitFirst(t).0) { c.titles.append(t) }
      case "blad":
        let p = GitUpdateLine.splitFirst(rest)
        c.errorClass = p.0
        c.sentence = p.1.isEmpty ? nil : p.1
      default: break
      }
    }
    switch State(rawValue: stan) {
    case .available? where c.target == nil:
      c.state = .failed
      c.errorClass = "inny"
    case let s?: c.state = s
    case nil:
      c.state = .failed
      if c.errorClass == nil { c.errorClass = exitCode == 0 ? "inny" : "kod-\(exitCode)" }
    }
    if c.state == .failed, c.errorClass == nil { c.errorClass = "inny" }
    if c.state != .failed { c.errorClass = c.state == .offline ? "offline" : nil; c.sentence = nil }
    return c
  }
}

// MARK: - postęp aktualizacji

public enum GitUpdateStage: String, Equatable, Sendable, CaseIterable {
  case checking = "sprawdzam"
  case fetching = "pobieram"
  case building = "buduje"
  case verifying = "weryfikuje"
  /// `--przygotuj`: sprawdzona wersja odkładana do `<stan>/gotowa` (17.11, aktualizacja w tle).
  case storing = "odkladam"
  case closing = "zamykam"
  case swapping = "podmieniam"
  case launching = "uruchamiam"
}

/// Stan okna postępu złożony z kolejnych wierszy dziennika.
public struct GitUpdateProgress: Equatable, Sendable {
  public static let maxLines = 400

  /// nil przed pierwszym „@@ etap”.
  public var stage: GitUpdateStage?
  /// Skrypt prosi aplikację o zamknięcie (`@@ zamknij`: nowa wersja zbudowana i sprawdzona).
  public var quitRequested = false
  public var target: String?
  public var changes: Int?
  /// `@@ koniec gotowe|aktualna|na-sucho`.
  public var finished: String?
  public var errorClass: String?
  public var sentence: String?
  /// Wiersze dla człowieka (bez `@@`, bez ANSI), najwyżej `maxLines` ostatnich.
  public private(set) var lines: [String] = []

  public init() {}

  public var failed: Bool { errorClass != nil }
  public var done: Bool { failed || finished != nil }

  public mutating func consume(_ line: String) {
    guard let (w, rest) = GitUpdateLine.split(line) else {
      let t = GitUpdateLine.clean(line)
      if !t.trimmingCharacters(in: .whitespaces).isEmpty {
        lines.append(t)
        if lines.count > GitUpdateProgress.maxLines { lines.removeFirst(lines.count - GitUpdateProgress.maxLines) }
      }
      return
    }
    switch w {
    case "etap": if let s = GitUpdateStage(rawValue: rest) { stage = s }
    case "zamknij": quitRequested = true
    case "cel": target = GitUpdateLine.isSHA(rest) ? rest : nil
    case "zmian": changes = Int(rest)
    case "koniec": finished = GitUpdateLine.splitFirst(rest).0
    case "blad":
      let p = GitUpdateLine.splitFirst(rest)
      errorClass = p.0
      sentence = p.1.isEmpty ? nil : p.1
    default: break
    }
  }
}

// MARK: - wynik po restarcie

/// `ostatnia.json` w katalogu stanu aktualizatora.
public struct GitUpdateOutcome: Equatable, Sendable {
  public var ok: Bool
  public var from: String
  public var to: String
  public var changes: Int?
  public var log: String?
  public var errorClass: String?
  public var sentence: String?
  public var pluginChanged: Bool
  public var vault: String?
  public var googleAccounts: Int?
  public var appClosed: Bool
  /// Przebieg `--przywroc` („Go back to the previous version”, 17.11).
  public var restore: Bool

  public init(ok: Bool, from: String = "", to: String = "", changes: Int? = nil, log: String? = nil,
              errorClass: String? = nil, sentence: String? = nil, pluginChanged: Bool = false, vault: String? = nil,
              googleAccounts: Int? = nil, appClosed: Bool = false, restore: Bool = false) {
    self.restore = restore
    self.ok = ok
    self.from = from
    self.to = to
    self.changes = changes
    self.log = log
    self.errorClass = errorClass
    self.sentence = sentence
    self.pluginChanged = pluginChanged
    self.vault = vault
    self.googleAccounts = googleAccounts
    self.appClosed = appClosed
  }

  public static func decode(_ data: Data) -> GitUpdateOutcome? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let st = o["status"] as? String,
          st == "ok" || st == "failed" else { return nil }
    func s(_ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    func n(_ k: String) -> Int? {
      guard let v = o[k] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID() else { return nil }
      return v.intValue >= 0 ? v.intValue : nil
    }
    func b(_ k: String) -> Bool { (o[k] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false }
    return GitUpdateOutcome(ok: st == "ok", from: s("from") ?? "", to: s("to") ?? "", changes: n("changes"), log: s("log"),
                            errorClass: s("class"), sentence: s("sentence"), pluginChanged: b("pluginChanged"),
                            vault: s("vault"), googleAccounts: n("googleAccounts"), appClosed: b("appClosed"),
                            restore: b("restore"))
  }

  /// Wtyczkę proponujemy tylko, gdy jej kod się zmienił i jest zapisany vault (config vault.path silnika).
  public var offersPlugin: Bool { ok && pluginChanged && !(vault ?? "").isEmpty }
}

// MARK: - jeden przebieg z oknem postępu: identyfikator i anulowanie

/// Jeden przebieg aktualizacji z oknem postępu. Każdy ma własny identyfikator: skrypt dostaje go w `--przebieg`,
/// a „Cancel Update” zapisuje go w pliku `anuluj`, więc znacznik z wcześniejszego przebiegu nic nie zatrzymuje.
/// Przygotowanie (env powłoki, kopia skryptu) trwa poza wątkiem głównym: Cancel w tym czasie kończy przebieg, zanim
/// skrypt ruszy. Po starcie skryptu Cancel to tylko prośba — wynik zna dopiero skrypt („Cancelling…”), a aplikacja
/// nie zamyka się do podmiany. Tylko wątek główny.
public final class GitUpdateRunControl {
  public enum Phase: Equatable { case idle, preparing, started, ended }
  public enum CancelResult: Equatable {
    /// Skrypt jeszcze nie ruszył i już nie ruszy: przebieg zakończony.
    case cancelled
    /// Znacznik zapisany; skrypt kończy przy następnym sprawdzeniu przed podmianą albo kończy aktualizację.
    case cancelling
    /// Znacznika nie udało się zapisać: skrypt idzie dalej.
    case notDelivered
    /// Nic nie trwa.
    case ignored
  }
  public private(set) var id = ""
  public private(set) var phase = Phase.idle
  public private(set) var cancelRequested = false
  private let cancelFile: String

  public init(cancelFile: String) { self.cancelFile = cancelFile }

  /// Nowy przebieg (klik „Update and Restart”, „Restart now”, „Go back”).
  public func begin(id: String = UUID().uuidString) {
    self.id = id
    phase = .preparing
    cancelRequested = false
  }

  /// Tuż przed startem skryptu, z identyfikatorem przebiegu, który zaczął przygotowanie. false = ten przebieg anulowano
  /// w czasie przygotowania, zastąpił go nowszy albo nic nie trwa: nie startować.
  public func mayLaunch(run: String) -> Bool {
    guard run == id, phase == .preparing, !cancelRequested else { return false }
    phase = .started
    return true
  }

  /// Klik „Cancel Update”.
  public func cancel() -> CancelResult {
    switch phase {
    case .idle, .ended: return .ignored
    case .preparing:
      cancelRequested = true
      phase = .ended
      return .cancelled
    case .started:
      let written = FileManager.default.createFile(atPath: cancelFile, contents: Data((id + "\n").utf8),
                                                   attributes: [.posixPermissions: 0o600])
      guard written else { return .notDelivered }
      cancelRequested = true
      return .cancelling
    }
  }

  /// „@@ zamknij” od skryptu: po zgłoszonym anulowaniu aplikacja się nie zamyka (skrypt i tak kończy przed podmianą).
  public var mayQuitForUpdate: Bool { phase == .started && !cancelRequested }

  /// Skrypt skończył (wynik, błąd albo kod wyjścia) albo nie wystartował.
  public func end() { phase = .ended }
}

// MARK: - harmonogram i ścieżki

public enum GitUpdateSchedule {
  /// Pierwsze sprawdzenie po starcie (aplikacja i demon zdążą wstać).
  public static let firstDelay: TimeInterval = 60
  /// Potem co 6 h.
  public static let interval: TimeInterval = 6 * 3600
  /// Limit jednego sprawdzenia (ls-remote 20 s + ewentualny fetch historii).
  public static let checkTimeoutMs = 120_000

  /// Czy czas na sprawdzenie w tle: pierwszy raz, minął interwał od ostatniej próby albo zegar cofnięto.
  public static func isDue(lastCheck: Date?, now: Date) -> Bool {
    guard let l = lastCheck else { return true }
    return now.timeIntervalSince(l) >= interval || now < l
  }
}

public enum GitUpdatePaths {
  /// `~/Library/Application Support/modularOS/update` (klon w `repo/`, logi w `log/`).
  public static func stateDir(home: String) -> String {
    (home as NSString).appendingPathComponent("Library/Application Support/modularOS/update")
  }
  public static func outcome(_ state: String) -> String { (state as NSString).appendingPathComponent("ostatnia.json") }
  public static func shown(_ state: String) -> String { (state as NSString).appendingPathComponent("ostatnia-pokazana.json") }
  public static func cancel(_ state: String) -> String { (state as NSString).appendingPathComponent("anuluj") }
  public static func scriptCopy(_ state: String) -> String { (state as NSString).appendingPathComponent("aktualizuj.sh") }
  /// Etap „przygotuj” (17.11): stan dla interfejsu (`przygotowanie.json`) i sprawdzona wersja (`gotowa/`, 0700, z
  /// `moduleONE.app` i `gotowa.json`). Oba to podpowiedź — `--podmien` sprawdza paczkę od nowa.
  public static func prepareRecord(_ state: String) -> String { (state as NSString).appendingPathComponent("przygotowanie.json") }
  public static func prepared(_ state: String) -> String { (state as NSString).appendingPathComponent("gotowa") }
  public static func preparedMeta(_ state: String) -> String { (prepared(state) as NSString).appendingPathComponent("gotowa.json") }
  /// Katalog domowy i katalog stanu aktualizatora. Zwykle `NSHomeDirectory()` (ignoruje $HOME). Próba w piaskownicy
  /// (aplikacja z MO_UPDATE_SANDBOX_ONLY=1, $HOME i MO_UPDATE_HOME w /private/tmp — te same warunki co w skrypcie):
  /// $HOME i MO_UPDATE_HOME, więc aplikacja i skrypt patrzą w ten sam katalog, a nie w katalogi właściciela.
  public static func resolve(process env: [String: String], home: String) -> (home: String, state: String, sandbox: Bool) {
    func tmp(_ p: String?) -> Bool { p.map { $0.hasPrefix("/private/tmp/") || $0.hasPrefix("/tmp/") } ?? false }
    if env["MO_UPDATE_SANDBOX_ONLY"] == "1", tmp(env["HOME"]), tmp(env["MO_UPDATE_HOME"]), tmp(env["MO_UPDATE_APPS_DIR"]) {
      return (env["HOME"]!, env["MO_UPDATE_HOME"]!, true)
    }
    return (home, stateDir(home: home), false)
  }

  /// Log jednego przebiegu: `~/Library/Logs/modular-context/aktualizacja-<rrrrMMdd-HHmmss>.log` (obok
  /// `moduleone-app.log`, gdzie szuka go człowiek i Health Check). Zakłada go aplikacja PRZED startem skryptu i pisze
  /// tam swój nagłówek, więc nawet nieudany start procesu zostawia ślad.
  public static func log(home: String, at date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd-HHmmss"
    return (home as NSString).appendingPathComponent("Library/Logs/modular-context/aktualizacja-\(f.string(from: date)).log")
  }
}

// MARK: - środowisko procesu aktualizatora

/// Env skryptu aktualizacji. Aplikacja startuje przez `env -i … PATH=/usr/bin:/bin:/usr/sbin:/sbin open` (tak ją
/// uruchamia sam aktualizator), więc PATH procesu nie zna Homebrew. Bazą jest env powłoki
/// logowania (`LoginShellEnv`, jak demon); PATH = PATH powłoki + katalogi narzędzi użytkownika (Homebrew, /usr/local,
/// ~/.local/bin, Volta, asdf, mise, Bun) + systemowe, bez powtórzeń. Bez zmiennych agentów (CLAUDECODE, CLAUDE_*,
/// CODEX_*, MC_*) i bez atrap piaskownicy (MO_UPDATE_*, MO_KOPIE, MO_CODESIGN, MO_SETUP_HOME) — atrapy przechodzą
/// wyłącznie, gdy sama aplikacja działa z MO_UPDATE_SANDBOX_ONLY=1 (próba w /private/tmp; skrypt i tak sprawdza katalogi).
public enum GitUpdateEnv {
  public static func userToolDirs(home: String) -> [String] {
    let h = home.hasSuffix("/") ? String(home.dropLast()) : home
    return ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", h + "/.local/bin", h + "/.volta/bin",
            h + "/.asdf/shims", h + "/.local/share/mise/shims", h + "/.bun/bin"]
  }
  public static let systemDirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

  static func isAgentVar(_ k: String) -> Bool {
    k == "CLAUDECODE" || ["CLAUDE_", "CODEX_", "MC_"].contains(where: { k.hasPrefix($0) })
  }
  static func isSandboxVar(_ k: String) -> Bool {
    k.hasPrefix("MO_UPDATE_") || k == "MO_KOPIE" || k == "MO_CODESIGN" || k == "MO_SETUP_HOME"
  }

  /// PATH: najpierw wpisy powłoki logowania, potem brakujące katalogi narzędzi i systemowe.
  public static func path(login: String?, home: String) -> String {
    var out: [String] = []
    for d in (login ?? "").split(separator: ":").map(String.init) + userToolDirs(home: home) + systemDirs
    where !d.isEmpty && !out.contains(d) { out.append(d) }
    return out.joined(separator: ":")
  }

  /// - login: env powłoki logowania (nil = sonda nieudana); process: env tej aplikacji.
  public static func make(login: [String: String]?, process: [String: String], home: String) -> [String: String] {
    var env = login ?? [:]
    for k in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"] where env[k] == nil { env[k] = process[k] }
    if (env["HOME"] ?? "").isEmpty { env["HOME"] = home }
    env["PATH"] = path(login: login?["PATH"], home: env["HOME"] ?? home)
    for k in env.keys where isAgentVar(k) || isSandboxVar(k) { env[k] = nil }
    if process["MO_UPDATE_SANDBOX_ONLY"] == "1" {
      for (k, v) in process where isSandboxVar(k) { env[k] = v }
    }
    return env
  }
}

// MARK: - czytelna wersja

/// „Version 2030-03-14 12:00 · 2c3b4a5” — data budowy z CFBundleVersion buildu lokalnego (X.Y.Z.<rrrrMMddHHmm> UTC,
/// make-app.sh) w czasie lokalnym i krótki commit (BUILDINFO). Bez daty (stary build, devid): „Version 1.0.0-beta.1
/// (1.0.0.1) · 4d5e6f7”.
public enum BuildVersionLabel {
  /// Data z ostatniego członu CFBundleVersion, gdy to rrrrMMddHHmm (UTC).
  public static func buildDate(bundleVersion: String?) -> Date? {
    guard let last = bundleVersion?.split(separator: ".").last, last.count == 12, last.allSatisfy(\.isNumber) else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyyMMddHHmm"
    return f.date(from: String(last))
  }

  public static func text(bundleVersion: String?, shortVersion: String?, commit: String?,
                          timeZone: TimeZone = .current) -> String? {
    let sha = commit.map { c -> String in
      let d = c.hasSuffix("-dirty")
      let base = String((d ? String(c.dropLast(6)) : c).prefix(7))
      return d ? base + "-dirty" : base
    }
    var head: String?
    if let d = buildDate(bundleVersion: bundleVersion) {
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_US_POSIX")
      f.timeZone = timeZone
      f.dateFormat = "yyyy-MM-dd HH:mm"
      head = f.string(from: d)
    } else if let v = shortVersion {
      head = bundleVersion.map { "\(v) (\($0))" } ?? v
    }
    switch (head, sha) {
    case let (h?, s?): return "Version \(h) · \(s)"
    case let (h?, nil): return "Version \(h)"
    case let (nil, s?): return "Version \(s)"
    default: return nil
    }
  }
}

// MARK: - teksty

public enum GitUpdateCopy {
  static func changesWord(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }

  /// Pozycja menu: „Update modularOS… · 3 changes” (bez liczby: „Update modularOS…”).
  public static func menuTitle(changes: Int?) -> String {
    guard let n = changes, n > 0 else { return "Update modularOS…" }
    return "Update modularOS… · " + changesWord(n)
  }

  public static let windowTitle = "Update modularOS"
  public static let confirmTitle = "Update modularOS"
  public static func confirmLead(changes: Int?, installed: String?, branch: String? = nil) -> String {
    let yours = installed.map { "Your version is \(String($0.prefix(7)))." } ?? ""
    let b = branch ?? "main"
    guard let n = changes, n > 0 else { return ("A newer version is on \(b). " + yours).trimmingCharacters(in: .whitespaces) }
    return ("\(changesWord(n)) on \(b) since your version. " + yours).trimmingCharacters(in: .whitespaces)
  }
  public static func moreChanges(_ n: Int) -> String { "+\(n) more" }

  /// Ok. czas: pierwsza budowa pobiera narzędzia (Node, Sparkle, zależności) — dłużej.
  public static func timeEstimate(firstBuild: Bool) -> String {
    firstBuild ? "Takes about 10 minutes the first time (it downloads build tools), later 3–5 minutes."
               : "Takes about 3–5 minutes."
  }
  public static let confirmNote =
    "modularOS keeps working while the new version builds. Then it quits, swaps itself and opens again. "
    + "Your current version is backed up to ~/modularOS-kopie."
  public static let updateAndRestart = "Update and Restart"
  public static let notNow = "Not Now"

  public static let progressTitle = "Updating modularOS"
  public static let starting = "Starting the updater…"
  /// Szacunek pod etapem: łączny czas (pierwsza budowa ~10 min, kolejne 3–5) minus to, co już minęło.
  public static func remaining(elapsed: TimeInterval, firstBuild: Bool, stage: GitUpdateStage?) -> String {
    let m = Int(elapsed / 60)
    let done = m < 1 ? "under a minute so far" : m == 1 ? "1 minute so far" : "\(m) minutes so far"
    switch stage {
    case .closing?, .swapping?, .launching?: return "Almost done (\(done))."
    default:
      let total = firstBuild ? 10 : 5
      let left = total - m
      return left >= 2 ? "About \(left) minutes left (\(done))." : "A minute or two left (\(done))."
    }
  }
  /// Proces skończył się bez wiersza „@@ koniec” ani „@@ blad” (np. zabity, brak bash, wyjątek przed pierwszym logiem).
  public static func exitedEarly(code: Int32) -> String {
    "The updater stopped unexpectedly (exit code \(code)). Your current version is untouched."
  }
  public static func stageText(_ s: GitUpdateStage?) -> String {
    switch s {
    case nil, .checking?: return "Checking this copy of modularOS…"
    case .fetching?: return "Downloading the new code…"
    case .building?: return "Building the new version. This takes a few minutes…"
    case .verifying?: return "Checking the new version…"
    case .storing?: return "Putting the checked version aside…"
    case .closing?: return "Built and checked. modularOS quits and opens again now."
    case .swapping?: return "Swapping in the new version…"
    case .launching?: return "Opening the new version…"
    }
  }
  public static let hide = "Hide"
  public static let cancelUpdate = "Cancel Update"
  /// Cancel po starcie skryptu: zdanie do czasu, aż skrypt potwierdzi (anulowano) albo skończy inaczej.
  public static let cancelling = "Cancelling… Waiting for the updater to stop. Until it confirms, the update may still finish."
  /// Nie udało się zapisać znacznika anulowania: skrypt go nie zobaczy.
  public static let cancelNotDelivered = "Could not cancel: the updater did not get the request and keeps going."
  public static let quitBusyTitle = "Restart modularOS now?"
  public static let quitBusyConfirm = "Restart Now"

  public static let failedTitle = "The update didn't finish"
  public static let copyDetails = "Copy Details"
  public static let showLog = "Show Log"
  public static let close = "Close"
  public static let ok = "OK"
  public static let stillInstalled = "Your current version of modularOS is still installed."
  /// Zdanie o błędzie już mówi, że obecna wersja jest cała (bez powtórki „still installed”).
  public static func saysCurrentIsSafe(_ s: String) -> Bool {
    s.contains("untouched") || s.contains("previous version was put back")
  }

  public static let doneTitle = "modularOS is updated"
  /// „Updated to abc1234 · 3 changes” (jedno zdanie po restarcie).
  public static func doneSentence(to: String, changes: Int?) -> String {
    let sha = String(to.prefix(7))
    guard let n = changes, n > 0 else { return "Updated to \(sha)." }
    return "Updated to \(sha) · " + changesWord(n) + "."
  }
  public static let pluginChanged = "The Obsidian plugin changed too."
  public static let updatePlugin = "Update the Obsidian plugin too"
  public static let pluginWhat =
    "Replaces only main.js and styles.css in your vault, after a backup to ~/modularOS-kopie. Reload the plugin in Obsidian afterwards."
  public static func pluginGoogleWarning(_ n: Int) -> String {
    "You have \(n == 1 ? "1 Google account" : "\(n) Google accounts") connected in the plugin. A local build can't refresh "
      + "them, so Gmail and Calendar in Obsidian stop updating after about an hour. Claude Code's Google access keeps working."
  }
  public static let pluginDone = "Plugin updated. Reload it in Obsidian: Settings › Community plugins › Modular Context, off and on."
  public static let pluginSame = "The plugin in your vault already matches this version."

  public static let upToDateTitle = "modularOS is up to date"
  public static func upToDate(_ commit: String?, branch: String? = nil) -> String {
    let b = branch ?? "main"
    guard let c = commit, !c.isEmpty else { return "Your version is the newest on \(b)." }
    return "Your version (\(String(c.prefix(7)))) is the newest on \(b)."
  }
  public static let checkFailedTitle = "Can't check for updates"
  public static let offlineTitle = "You're offline"

  /// Zdanie na klasę błędu (te same teksty co `zdanie()` w aktualizuj.sh; skrypt zwykle przysyła swoje).
  public static func sentence(errorClass: String?) -> String {
    switch errorClass {
    case "offline": return "Can't reach GitHub. Check your connection and try again."
    case "dostep": return "GitHub didn't let this Mac read the modularOS code. Sign in again: open Get started… from the menu bar, then More › Repair this install › Open."
    case "klon-obcy": return "The updater's copy of the code points to another repository. Delete it and try again."
    case "repo": return "The registered modularOS repository name looks wrong."
    case "galaz": return "The update channel's branch name looks wrong. See it with: bash ~/modularos/start.sh channel"
    case "brak-galezi": return "The update channel's branch isn't on GitHub. See it with: bash ~/modularos/start.sh channel"
    case "aplikacja": return "modularOS runs only from Applications."
    case "podpis": return "This copy of modularOS isn't signed with a local identity on this Mac, so it can't rebuild itself."
    case "budowa": return "The new version didn't build. Your current version is untouched."
    case "weryfikacja": return "The new version built, but its signature or version didn't check out. Your current version is untouched."
    case "nie-zamknieta": return "modularOS didn't quit, so nothing was replaced."
    case "anulowano": return "Update cancelled. Your current version is untouched."
    case "podmiana": return "Replacing the app failed, so the previous version was put back."
    case "start": return "The new version didn't start, so the previous version was put back."
    case "zajete": return "An update is already in progress. Wait for it to finish."
    case "zawieszona": return "The update stopped responding and was cancelled. Your current version is untouched."
    case "uruchomienie": return "The updater didn't start. Try again, or update by hand (see the Update section of INSTALL.md)."
    case "przygotowanie": return "modularOS couldn't prepare the update folder or its log. Your current version is untouched."
    case "sdk": return "Apple's developer tools on this Mac can't build modularOS: their macOS SDK needs the full Xcode, and no macOS 26 SDK is installed. Install Xcode from the App Store, or Command Line Tools for Xcode 26 from developer.apple.com/download/all, then try again. Your current version is untouched."
    case "narzedzia": return "Some build tools are missing. Install them from Get started… in the menu bar (More › Repair this install › Open), then try again."
    case "miejsce": return "There isn't enough free disk space to update. Your current version is untouched."
    case "brak-gotowej": return "There's no prepared update to install. modularOS will prepare it again."
    case "brak-kopii": return "There's no earlier version in ~/modularOS-kopie to go back to."
    case "obca": return "This is a development build. Updates are off."
    case "potwierdzenie": return "Couldn't confirm this version with GitHub. Try again when you're online."
    default: return "Something went wrong while updating. The log has the details."
    }
  }
}

/// Quitting when the updater asks for it (`@@ zamknij`, or the script's osascript quit while a run with a window
/// waits for the app to go away). The user already chose to update, so there is no second question about work in
/// progress: an alert nobody answers (the app has no Dock icon, the alert can sit behind other windows) kept the app
/// running until the script gave up with "nie-zamknieta". State is still saved by the normal terminate path.
public enum UpdateQuitPolicy {
  /// Seconds after the quit request before the app exits even if the normal terminate path has not finished
  /// (an open modal session, a stuck stop). The script waits 30 s before its osascript request and 120 s in total.
  public static let forceExitAfter: TimeInterval = 20

  /// Ask "N tasks in progress will stop" before quitting?
  /// - updaterQuitting: the updater asked this app to quit (`@@ zamknij` seen during a run with a window)
  /// - skipRequested: a quit that must not ask (SIGTERM, relaunch, restart for an update)
  /// - daemonRunning: the app's own daemon runs (only its work counts)
  public static func asksAboutBusyWork(updaterQuitting: Bool, skipRequested: Bool, daemonRunning: Bool) -> Bool {
    !updaterQuitting && !skipRequested && daemonRunning
  }
}
