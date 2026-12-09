// Model ekranu „Stan” i raportu diagnostycznego (D3 v2 §6.1–6.2, K0-32, K0-08a; WP2-16 → WP2-wpiecie-3, K0-32c/K0-40i).
//
// Wiersz Stanu = `{id, grupa, etykieta, poziom: ok|warn|fail|info, szczegół, naprawa?}` (`StatusRow`). Etykiety
// i szczegóły układa aplikacja (`Status/StatusModel.swift`, teksty przez `L10n`); tu są reguły poziomów (`StatusRules`
// — czyste funkcje nad typami MOCore: stan nadzorcy, werdykt hooków, migawka koordynatora obrazu, wskaźnik modułu,
// sterownik, rutyny W12, łączność, aktualizacje, dotyk, model mowy WP2-26) i raport.
//
// WP2-wpiecie-3 (luki Stanu z K0-32c): `StatusFix.installUpdate` („Zainstaluj teraz” w wierszu „Aktualizacje” przy
// instalacji odłożonej przyciskiem „Później” — ta sama ścieżka co pozycja menu statusu „Zainstaluj aktualizację
// X.Y.Z…”), `TouchOpenResult` + `StatusRules.touch` (wynik otwarcia dotyku: `kIOReturnNotPermitted` → FAIL
// i Monitorowanie wejścia, `kIOReturnExclusiveAccess` → „inna aplikacja trzyma dotyk”), `SupervisorHistory`
// (restarty demona liczone z publicznych stanów nadzorcy; kod wyjścia tylko z `fault(.crashLoop)`), `ProjectCount`
// (`GET /api/projects`, dziś 404 → „—” po WP1-D7) i `DoctorLabels` (etykiety techniczne sond `dockd doctor`, które
// aplikacja tłumaczy kluczami `doctor.*`).
//
// Raport (`DiagnosticReport`) = Stan (JSON `moduleone-diagnostics/1` + wersja tekstowa z tymi samymi wierszami)
// + ostatnie 400 linii trzech logów (`LogTail`) **po redakcji** (`Redaction`: ścieżka domowa → `~`, nazwa
// użytkownika → `<user>`, imię właściciela → `<owner>`, sekrety, tytuły okien i tekst spod palca w starym formacie).
// Redakcja obejmuje też etykiety i szczegóły wierszy. Imię właściciela nie trafia do raportu w żadnej postaci —
// tylko `ownerNameSet: true|false`; projekty tylko jako liczba; bez treści poleceń, transkrypcji, audio, zrzutów,
// tytułów sesji i okien (D3 §6.2). Log aplikacji jest bez treści z konstrukcji, redakcja to druga linia obrony.
import Foundation

// MARK: - wiersze

/// Grupa wiersza (kolejność z D3 v2 §6.1); `rawValue` = identyfikator w JSON i w raporcie tekstowym.
public enum StatusGroup: String, CaseIterable, Codable, Sendable {
  /// WP-ONBOARDING2 §4.1: sekcja „Is it working” okna Health Check (`HealthSummary`); w raporcie pierwsza.
  case health
  case app, daemon, hooks, claude, permissions, module, settings, routines

  /// Grupy „Details for support” (dawne wiersze Stanu, bez `health`).
  public static var details: [StatusGroup] { allCases.filter { $0 != .health } }
}

/// Wiersz Stanu.
public struct StatusRow: Equatable, Sendable, Identifiable {
  public var id: String
  public var group: StatusGroup
  public var label: String
  public var level: StatusLevel
  public var detail: String
  /// Identyfikator akcji naprawy (`StatusFix`); przycisk układa aplikacja.
  public var fix: StatusFix?

  public init(id: String, group: StatusGroup, label: String, level: StatusLevel, detail: String = "", fix: StatusFix? = nil) {
    self.id = id
    self.group = group
    self.label = label
    self.level = level
    self.detail = detail
    self.fix = fix
  }
}

/// Akcje naprawy z wiersza Stanu (D3 v2 §6.1).
public enum StatusFix: String, CaseIterable, Codable, Sendable {
  /// „Uruchom ponownie” demona (nadzorca `retry`/`start`).
  case retryDaemon
  /// Karta „Zaktualizuj hooki” (podgląd → zapis z `--expect`).
  case updateHooks
  /// Karta „Zainstaluj hooki”.
  case installHooks
  /// Nowe `hooks status`.
  case recheckHooks
  /// „Widzę tablicę” (dowód obrazu, K0-31).
  case confirmImage
  /// `DisplayCoordinator.retry()` po `fault`/`busy`.
  case retryTransport
  /// „Spróbuj DirectUSB ponownie” po powrocie do Compat (K0-35d).
  case retryDirect
  /// Sterownik UsbDisplay z bundla (K0-34).
  case installDriver
  /// „Kalibruj ponownie”.
  case calibrate
  /// Głębokie łącze do Ustawień systemowych dla zgody z wiersza.
  case openPrivacySettings
  /// Elementy logowania (`SMAppService.openSystemSettingsLoginItems`).
  case openLoginItems
  /// „Zainstaluj teraz”: aktualizacja odłożona przyciskiem „Później” (`AppUpdater.resumePendingInstall` — ta sama
  /// ścieżka co pozycja menu statusu „Zainstaluj aktualizację X.Y.Z…”; D3 v2 §6.1, K0-07).
  case installUpdate
  /// Monitorowanie wejścia z wiersza dotyku (otwarcie dotyku bez zgody = `kIOReturnNotPermitted`, D3 v2 §6.1).
  case openInputMonitoring
  /// „Pobierz model mowy” (`VoiceAssets.install`, macOS 26; D1 v2 §8.2, §11: `model-missing` odsyła do Stanu; WP2-26).
  case downloadSpeechModel
  /// „Copy install command”: polecenie instalacji Claude Code (`OnboardingFlow.claudeInstallHint`) do schowka
  /// (Health Check, WP-ONBOARDING2 §4.1).
  case copyClaudeInstall
  /// „Turn on”: widget przy wcięciu włączony z Health Check (`widgetEnabled`).
  case enableWidget
  /// „Open Setup…”: okno „Set Up This Mac” na stronie „Your Mac” (WP-ENABLER etap 2, D-3).
  case openSetup
}

// MARK: - reguły poziomów

public enum StatusRules {
  /// Stan nadzorcy demona (D3 §6.1: `fault`/`foreign`/`portConflict` → FAIL + „Uruchom ponownie”). nil = brak
  /// nadzorcy (tryb deweloperski: tablica z demona spoza aplikacji) → INFO.
  public static func supervisor(_ s: SupervisorState?) -> (StatusLevel, StatusFix?) {
    guard let s else { return (.info, nil) }
    switch s {
    case .running: return (.ok, nil)
    case .starting, .restarting, .unhealthy: return (.warn, nil)
    case .stopping: return (.info, nil)
    case .stopped: return (.warn, .retryDaemon)
    case .fault, .foreign, .portConflict: return (.fail, .retryDaemon)
    }
  }

  /// Hooki (D3 §4.8, §6.1): `nieaktualne` → WARN + karta „Zaktualizuj hooki”; `brak` → WARN + „Zainstaluj hooki”;
  /// `pominięte` → INFO + „Zainstaluj”; `błąd` → FAIL; bez werdyktu (przed sprawdzeniem, bez nadzorcy) → INFO.
  public static func hooks(_ v: HooksVerdict?) -> (StatusLevel, StatusFix?) {
    guard let v else { return (.info, nil) }
    switch v.state {
    case .current: return (.ok, nil)
    case .outdated: return (.warn, .updateHooks)
    case .missing: return (.warn, .installHooks)
    case .skipped: return (.info, .installHooks)
    case .failed: return (.fail, .recheckHooks)
    }
  }

  /// Ostrzeżenie `warnings[].code` z `hooks status` (osobny wiersz, stan bez zmian): `shim-silent` czerwony
  /// (WP2-06), `claude-missing`/`claude-too-old`/`daemon-down` WARN, reszta INFO.
  public static func hooksWarning(_ code: String) -> StatusLevel {
    switch code {
    case "shim-silent": return .fail
    case "claude-missing", "claude-too-old", "daemon-down", "disable-all-hooks", "managed-hooks-policy": return .warn
    default: return .info
    }
  }

  /// Ruch hooków (D3 §6.1): WARN, gdy hooki zainstalowane, sesje są, a żadne zdarzenie nie przyszło (`lastAt` pusty).
  public static func hooksTraffic(installed: Bool, stats: APIHooksStats?, sessions: Int?) -> StatusLevel {
    guard let stats else { return .info }
    if stats.lastAt != nil || stats.observed > 0 { return .ok }
    return installed && (sessions ?? 0) > 0 ? .warn : .info
  }

  /// Transport obrazu (D3 §6.1: `fault(*)` → opis i akcja per przyczyna).
  public static func transport(_ s: CoordinatorSnapshot) -> (StatusLevel, StatusFix?) {
    guard case .active = s.phase else { return (.info, nil) }
    switch s.status.state {
    case .streaming: return (.ok, nil)
    case .absent, .detected, .claimed, .authenticated: return (.info, nil)
    case .recovering: return (.warn, nil)
    case .busy: return (.warn, .retryTransport)
    case let .fault(f): return (.fail, f.isDriver ? .installDriver : .retryTransport)
    }
  }

  /// Obraz na module (K0-31): „obraz niepotwierdzony” = WARN + „Widzę tablicę”.
  public static func image(_ i: DisplayIndicator) -> (StatusLevel, StatusFix?) {
    switch i {
    case .okCompat, .okDirect: return (.ok, nil)
    case .unconfirmed: return (.warn, .confirmImage)
    case .absent: return (.info, nil)
    case .noDriver: return (.fail, .installDriver)
    }
  }

  /// Sterownik UsbDisplay (D3 §6.1): brak/przestarzały → przy Compat FAIL, przy DirectUSB INFO (sterownik to zapas).
  public static func driver(_ d: UsbDisplayDriverState, active: DisplayTransportKind?) -> (StatusLevel, StatusFix?) {
    guard d.needsInstall else { return (.ok, nil) }
    return active == .directUSB ? (.info, .installDriver) : (.fail, .installDriver)
  }

  /// Rutyny (W12): INFO; klasa `detector.lastError` → WARN; demon bez sekcji (bez WP1-E11) → INFO z „—”.
  public static func routines(_ r: APIRoutinesHealth?) -> StatusLevel {
    guard let r else { return .info }
    return r.detector?.lastError != nil ? .warn : .info
  }

  /// Łączność (`/api/agents?monitor=1` → `net.online`): `false` → INFO „offline” (D3 §6.1), nieznana → INFO.
  public static func network(online: Bool?) -> StatusLevel { online == true ? .ok : .info }

  /// Zaufany demon mostu (K0-31b): bez niego akcje z modułu są odrzucane.
  public static func trustedDaemon(_ trusted: Bool, supervised: Bool) -> StatusLevel {
    trusted ? .ok : supervised ? .warn : .info
  }

  /// Aktualizacje (D3 v2 §6.1, K0-07): poziom z `UpdateTracker.level` (INFO; WARN tylko przy wydaniu bez klucza G1
  /// albo kanału). „Zainstaluj teraz” (`installUpdate`) wyłącznie, gdy jest blok instalacji odłożony „Później”
  /// (`installDeferred`) i aktualizator nie jest wyłączony, nieuruchomiony ani w trakcie instalacji — akcja wraca do
  /// tej samej decyzji co pozycja menu (bezczynność → instalacja, praca w toku → pytanie).
  public static func updates(_ s: UpdateRowState, installDeferred: Bool) -> (StatusLevel, StatusFix?) {
    let level = UpdateTracker.level(s)
    switch s {
    case .disabled, .notStarted, .installing: return (level, nil)
    default: return (level, installDeferred ? .installUpdate : nil)
    }
  }

  /// Dotyk modułu 0x27C0:0x0859 (D3 v2 §6.1): `kIOReturnNotPermitted` → FAIL (moduł podłączony) / WARN + Monitorowanie
  /// wejścia; `kIOReturnExclusiveAccess` i inne kody → FAIL przy podłączonym module (dotyk nie działa), inaczej WARN;
  /// nieudane próby bez kodu (`retrying`) → WARN przy module, inaczej INFO; przed otwarciem → INFO.
  public static func touch(_ r: TouchOpenResult, modulePresent: Bool) -> (StatusLevel, StatusFix?) {
    switch r {
    case .opened: return (.ok, nil)
    case .notStarted: return (.info, nil)
    case .notPermitted: return (modulePresent ? .fail : .warn, .openInputMonitoring)
    case .exclusiveAccess, .failed: return (modulePresent ? .fail : .warn, nil)
    case .retrying: return (modulePresent ? .warn : .info, nil)
    }
  }

  /// Model mowy `DictationTranscriber` (D1 v2 §8.2 „Model mowy pl-PL”, §11 „Pobierz model mowy (moduleONE → Stan)”;
  /// WP2-26): przed macOS 26 → INFO bez akcji; pobieranie w toku → INFO bez akcji; zainstalowany → OK; do pobrania →
  /// „Pobierz” — WARN, gdy głos stoi z powodem `model-missing` albo ostatnie pobranie nie wyszło, inaczej INFO (głos
  /// działa zapasem, model poprawia prywatność i jakość); język nieobsługiwany i stan nieznany → INFO bez akcji.
  public static func speechModel(osMajor: Int, asset: AssetState, download: SpeechModelDownload,
                                 modelMissing: Bool) -> (StatusLevel, StatusFix?) {
    guard osMajor >= 26 else { return (.info, nil) }
    if case .running = download { return (.info, nil) }
    switch asset {
    case .installed: return (.ok, nil)
    case .supported: return (modelMissing || download == .failed ? .warn : .info, .downloadSpeechModel)
    case .unsupported, .unknown: return (.info, nil)
    }
  }

  /// Najgorszy poziom (podsumowanie okna).
  public static func worst(_ rows: [StatusRow]) -> StatusLevel {
    rows.map(\.level).max { $0.severity < $1.severity } ?? .ok
  }
}

// MARK: - dotyk, nadzorca, projekty, sondy doctor (luki Stanu K0-32c)

/// Wynik otwarcia dotyku modułu (`IOHIDManagerOpen` z `kIOHIDOptionsTypeSeizeDevice` — przejęcie na wyłączność,
/// `Touch/TouchInput.swift`; D3 v2 §6.1 „wynik `IOHIDDeviceOpen` z seize”).
public enum TouchOpenResult: Equatable, Sendable {
  /// Dotyk jeszcze nie otwierany (aplikacja czeka na zgodę albo moduł nie wystartował).
  case notStarted
  /// Urządzenie przejęte (otwarcie bez błędu albo dotyk już przyszedł).
  case opened
  /// `kIOReturnNotPermitted` — brak zgody Monitorowanie wejścia.
  case notPermitted
  /// `kIOReturnExclusiveAccess` — urządzenie trzyma inna aplikacja (np. starszy Ekranik).
  case exclusiveAccess
  /// Inny kod `IOReturn`.
  case failed(code: Int32)
  /// Otwarcie nie udało się `attempts` razy, kod znany tylko z dziennika, a od startu nie przyszedł żaden dotyk.
  case retrying(attempts: Int)

  /// `kIOReturnNotPermitted` = `iokit_common_err(0x2e2)`.
  public static let notPermittedCode = Int32(bitPattern: 0xE000_02E2)
  /// `kIOReturnExclusiveAccess` = `iokit_common_err(0x2c5)`.
  public static let exclusiveAccessCode = Int32(bitPattern: 0xE000_02C5)

  /// Kod `IOReturn` otwarcia → wynik (0 = `kIOReturnSuccess`).
  public static func classify(code: Int32) -> TouchOpenResult {
    switch code {
    case 0: return .opened
    case notPermittedCode: return .notPermitted
    case exclusiveAccessCode: return .exclusiveAccess
    default: return .failed(code: code)
    }
  }

  /// Wynik z tego, co aplikacja wie: `lastCode` (ostatni kod otwarcia, gdy `TouchInput` go wystawia) ma
  /// pierwszeństwo; bez niego — zgoda TCC (`IOHIDCheckAccess`: bez niej otwarcie z przejęciem kończy się
  /// `kIOReturnNotPermitted`, a aplikacja go nawet nie próbuje), start dotyku, liczba nieudanych otwarć
  /// (`Touch.openTries`) i to, czy od startu przyszedł dotyk (dowód, że urządzenie jest otwarte).
  public static func infer(accessGranted: Bool, started: Bool, failedOpens: Int, touchSeen: Bool,
                           lastCode: Int32? = nil) -> TouchOpenResult {
    if let c = lastCode { return classify(code: c) }
    if !accessGranted { return .notPermitted }
    if !started { return .notStarted }
    if failedOpens > 0, !touchSeen { return .retrying(attempts: failedOpens) }
    return .opened
  }
}

/// Restarty i ostatni kod wyjścia demona do wiersza „Demon” (D3 v2 §6.1). `DaemonSupervisor` nie wystawia licznika
/// restartów ani kodu wyjścia (WP2-05, `SupervisorPolicy` prywatne w nadzorcy) — historia liczy się z publicznych
/// stanów (`onStateChange`): każde wejście w `restarting(attempt:)` = jeden restart od startu aplikacji; kod wyjścia
/// znany tylko z `fault(.crashLoop(lastExit:))` (inaczej nil = „—”).
public struct SupervisorHistory: Equatable, Sendable {
  public private(set) var restarts = 0
  public private(set) var lastExit: ProcessExit?
  private var last: SupervisorState?

  public init() {}

  public mutating func observe(_ s: SupervisorState) {
    defer { last = s }
    guard s != last else { return }
    switch s {
    case .restarting: restarts += 1
    case let .fault(.crashLoop(e)): lastExit = e
    default: break
    }
  }
}

/// Liczba projektów do Stanu i raportu (D3 v2 §6.2: tylko liczba, nigdy lista) z `GET /api/projects` (D1 v2 §7.3:
/// `{ok, rev, projects:[…], suggestions:[…]}`; liczą się wyłącznie `projects`).
public enum ProjectCount: Equatable, Sendable {
  case known(Int)
  /// 404 — demon nie ma jeszcze trasy (przychodzi z WP1-D7).
  case routeMissing
  /// Brak odpowiedzi, inny status albo ciało bez tablicy `projects`.
  case unavailable

  public static func from(status: Int?, body: Data?) -> ProjectCount {
    guard let status else { return .unavailable }
    if status == 404 { return .routeMissing }
    guard status == 200, let body,
          let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          let list = o["projects"] as? [Any] else { return .unavailable }
    return .known(list.count)
  }

  public var count: Int? { if case let .known(n) = self { return n } else { return nil } }
}

/// Etykiety techniczne linii `dockd doctor` (`APIProbe.doctorLines()`, 1:1 z `doctor.ts`). Aplikacja pokazuje je
/// po polsku przez `L10n` (klucze `doctor.*`, `Status/StatusModel.swift`); identyfikator wiersza zostaje techniczny.
/// Nowa linia w `doctorLines()` bez wpisu tutaj = czerwony `ReportModelTests`.
public enum DoctorLabels {
  public static let all: [String] = [
    "bin claude", "bin codex", "bin whisper", "bin ffmpeg", "voice.wav", "claude.version", "claude.auth",
    "claude.flags", "claude agents --json", "lock", "host.sock", "hosty terminali", "port", "claude -p (deep)",
    "hooks.claude", "hooks.codex", "launcher", "stary shim Pythona", "nodePath", "tcc.terminal", "profil",
  ]
}

// MARK: - raport

/// Raport diagnostyczny (D3 v2 §6.2): Stan + ostatnie linie logu po redakcji.
public struct DiagnosticReport: Equatable, Sendable {
  public static let schema = "moduleone-diagnostics/1"

  /// ms od epoki Uniksa.
  public var generatedAt: Double
  /// `CFBundleShortVersionString`, `CFBundleVersion` (nil w binarce spoza bundla).
  public var appVersion: String?
  public var appBuild: String?
  public var buildInfo: BuildInfoLoad
  public var ownerNameSet: Bool
  /// Liczba projektów (bez listy); nil = nieznana.
  public var projectCount: Int?
  /// Powód „—” przy `projectCount == nil` (raport tekstowy i `projectCountNote` w JSON).
  public var projectCountNote: String?
  /// Wiersze po redakcji.
  public var rows: [StatusRow]
  /// Linie logu po redakcji (`LogLine.rendered`).
  public var log: [String]

  public init(generatedAt: Double, appVersion: String? = nil, appBuild: String? = nil, buildInfo: BuildInfoLoad = .missing,
              ownerNameSet: Bool = false, projectCount: Int? = nil, projectCountNote: String? = nil, rows: [StatusRow] = [],
              log: [String] = []) {
    self.generatedAt = generatedAt
    self.appVersion = appVersion
    self.appBuild = appBuild
    self.buildInfo = buildInfo
    self.ownerNameSet = ownerNameSet
    self.projectCount = projectCount
    self.projectCountNote = projectCount == nil ? projectCountNote : nil
    self.rows = rows
    self.log = log
  }

  /// Powód „—” w raporcie, gdy liczby projektów nie podano: demon nie ma jeszcze trasy `GET /api/projects`
  /// (WP1-D7; K0-32c). Liczbę z trasy przekazuje eksport raportu (`Status/ReportExporter.swift`), gdy trasa jest.
  public static let projectCountPending = "po WP1-D7 — demon nie ma jeszcze trasy GET /api/projects"

  /// Złożenie raportu: redakcja wierszy (etykieta, szczegół) i ostatnich `limit` linii logu. `projectCount == nil`
  /// → „—” z powodem `projectCountNote` (domyślnie `projectCountPending`).
  public static func make(rows: [StatusRow], log: [LogLine], redaction: Redaction, buildInfo: BuildInfoLoad,
                          appVersion: String?, appBuild: String?, projectCount: Int?,
                          projectCountNote: String? = DiagnosticReport.projectCountPending, generatedAt: Double,
                          limit: Int = LogTail.defaultLimit) -> DiagnosticReport {
    let safeRows = rows.map { r -> StatusRow in
      var x = r
      x.label = redaction.line(r.label)
      x.detail = redaction.text(r.detail)
      return x
    }
    let lines = (limit > 0 && log.count > limit ? Array(log.suffix(limit)) : log).map { redaction.line($0.rendered) }
    let ownerSet = !(redaction.ownerName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    return DiagnosticReport(generatedAt: generatedAt, appVersion: appVersion.map(redaction.line),
                            appBuild: appBuild.map(redaction.line), buildInfo: buildInfo, ownerNameSet: ownerSet,
                            projectCount: projectCount, projectCountNote: projectCountNote.map(redaction.line),
                            rows: safeRows, log: lines)
  }

  /// Obiekt JSON `moduleone-diagnostics/1`.
  public func jsonObject() -> [String: Any] {
    var app: [String: Any] = ["buildInfoState": buildInfo.stateName]
    if let v = appVersion { app["version"] = v }
    if let b = appBuild { app["build"] = b }
    if let b = buildInfo.info {
      var info: [String: Any] = [:]
      if let v = b.moduleONECommit { info["moduleONECommit"] = v }
      if let v = b.daemonCommit { info["daemonCommit"] = v }
      if let v = b.dockdSHA256 { info["dockdSHA256"] = v }
      if let v = b.nodeVersion { info["nodeVersion"] = v }
      if let v = b.sparkleVersion { info["sparkleVersion"] = v }
      if let v = b.buildNumber { info["buildNumber"] = v }
      if let v = b.daemonVersion { info[BuildInfo.daemonVersionKey] = v }
      app["buildInfo"] = info
    }
    var o: [String: Any] = [
      "schema": DiagnosticReport.schema,
      "generatedAt": LogLineFormat.timestamp(ms: generatedAt),
      "app": app,
      "ownerNameSet": ownerNameSet,
      "rows": rows.map { r -> [String: Any] in
        var x: [String: Any] = ["id": r.id, "group": r.group.rawValue, "label": r.label, "level": r.level.rawValue,
                                "detail": r.detail]
        if let f = r.fix { x["fix"] = f.rawValue }
        return x
      },
      "log": log,
    ]
    if let n = projectCount { o["projectCount"] = n } else if let note = projectCountNote { o["projectCountNote"] = note }
    return o
  }

  /// JSON (klucze posortowane, wcięcia) — deterministyczny dla testów i porównań.
  public func jsonData() -> Data {
    (try? JSONSerialization.data(withJSONObject: jsonObject(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
      ?? Data("{}".utf8)
  }

  /// Wersja tekstowa z tymi samymi wierszami („Kopiuj raport”).
  public func text() -> String {
    var out: [String] = []
    out.append("moduleONE — diagnostic report (\(DiagnosticReport.schema))")
    out.append("created: \(LogLineFormat.timestamp(ms: generatedAt))")
    out.append("version: \(appVersion ?? "-") (\(appBuild ?? "-"))")
    out.append("build: \(buildInfo.summary)")
    out.append("owner name set: \(ownerNameSet ? "yes" : "no")")
    if let n = projectCount {
      out.append("projects: \(n)")
    } else {
      out.append("projects: —" + (projectCountNote.map { " (\($0))" } ?? ""))
    }
    out.append("")
    out.append("== Status ==")
    for g in StatusGroup.allCases {
      for r in rows where r.group == g {
        let tag = r.level.rawValue.uppercased().padding(toLength: 4, withPad: " ", startingAt: 0)
        var line = "[\(g.rawValue)] \(tag) \(r.label)"
        if !r.detail.isEmpty { line += " — " + r.detail.replacingOccurrences(of: "\n", with: " ⏎ ") }
        if let f = r.fix { line += " (fix: \(f.rawValue))" }
        out.append(line)
      }
    }
    out.append("")
    out.append("== Log: last \(log.count) lines, redacted ==")
    out.append(contentsOf: log)
    return out.joined(separator: "\n") + "\n"
  }

  /// Nazwa pliku zapisu: `moduleONE-raport-RRRRMMDD-HHMM.zip` (czas lokalny).
  public static func fileName(at date: Date, timeZone: TimeZone = .current) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(format: "moduleONE-raport-%04d%02d%02d-%02d%02d.zip", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
  }
}
