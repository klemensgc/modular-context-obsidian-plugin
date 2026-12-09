// Aktualizacja w tle: przygotowuje nową wersję w tle i pyta o restart. Czysta logika bez AppKit, testowana w `BackgroundUpdateTests`. Skrypt `scripts/aktualizuj.sh` ma dwa
// etapy: `--przygotuj` (pobierz, zbuduj w niskim priorytecie, sprawdź, odłóż do `<stan>/gotowa`; aplikacja działa
// dalej) i `--podmien` (sprawdź gotową wersję od nowa, zamknij, kopia, podmiana, start, powrót przy porażce). Tu:
//   · `BackgroundUpdateSettings` — przełącznik „Prepare updates in the background” (domyślnie włączony; wyłączony =
//     dotychczasowe zachowanie: pozycja w menu i budowa po kliknięciu),
//   · `PrepareRecord` / `PreparedMeta` — dekodery `przygotowanie.json` i `gotowa/gotowa.json` (podpowiedź dla UI —
//     `--podmien` sprawdza paczkę od nowa; czego to nie powstrzyma — komentarz w aktualizuj.sh),
//   · `BackgroundUpdateState.resolve` — idle / preparing / ready / failed ze stanu na dysku (trwały między
//     uruchomieniami; „preparing” po martwym procesie = idle),
//   · `BackgroundBuildPolicy.decide` — kiedy budować sam, a kiedy nie (wyłącznik, nic nowego, jedna budowa naraz, tryb
//     oszczędzania energii, bateria poniżej 50%, ta sama porażka najwyżej raz na dobę),
//   · `RestartPromptPolicy` — kiedy pytać „Restart now / Later” i kiedy przypomnieć (następne uruchomienie albo 24 h),
//   · `RestartImpact` + `BackgroundUpdateCopy` — co powiedzieć o agentach (prawda z kodu, niżej) i teksty interfejsu,
//   · `RestoreCandidate` — wynik `--kopia` („Go back to the previous version”).
//
// Co przeżywa restart aplikacji (ustalone z kodu):
//   · agenci w terminalach (Terminal.app, iTerm, terminale wtyczki Obsidiana) — osobne procesy, NIE dzieci aplikacji ani
//     usługi; usługa nie hostuje żadnego terminala (host.sock: hosty to wtyczka i aplikacja, `moduleone` bez terminali).
//     Pracują dalej; tablica łączy się z nimi po starcie nowej wersji (ProcTable, `mc-dock-sessions.json`);
//   · pytanie czekające na tablicy (`pending`, /hook/decide) — przy stopie usługi dostaje pustą odpowiedź `{}`
//     (`DockCore.shutdown`), więc agent pyta w swoim terminalu; na tablicę nie wraca (migawka bez `pending`);
//   · zadania `claude -p` usługi (`tasks.running`: planer, rutyny) — dzieci usługi, przerwane.
import Foundation

// MARK: - przełącznik

public enum BackgroundUpdateSettings {
  /// UserDefaults: „Prepare updates in the background” (Ustawienia › About).
  public static let defaultsKey = "updates.prepareInBackground"
  /// Brak wpisu = włączone (domyślnie). Tylko prawdziwe `false` wyłącza.
  public static func enabled(_ stored: Any?) -> Bool {
    if let b = stored as? Bool { return b }
    if let n = stored as? NSNumber { return n.boolValue }
    return true
  }
}

// MARK: - zasilanie

public struct PowerState: Equatable, Sendable {
  /// Tryb oszczędzania energii (`ProcessInfo.isLowPowerModeEnabled`).
  public var lowPowerMode: Bool
  /// Zasilanie z baterii (IOPowerSources: „Battery Power”).
  public var onBattery: Bool
  /// Poziom baterii 0–100; nil = nieznany (np. Mac bez baterii — wtedy `onBattery` = false).
  public var batteryPercent: Int?

  public init(lowPowerMode: Bool = false, onBattery: Bool = false, batteryPercent: Int? = nil) {
    self.lowPowerMode = lowPowerMode
    self.onBattery = onBattery
    self.batteryPercent = batteryPercent
  }

  public static let mains = PowerState()
}

// MARK: - pliki stanu skryptu

private enum JSONField {
  static func object(_ d: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
  static func string(_ o: [String: Any], _ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
  static func int(_ o: [String: Any], _ k: String) -> Int? {
    guard let v = o[k] as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID() else { return nil }
    return v.intValue >= 0 ? v.intValue : nil
  }
  static func bool(_ o: [String: Any], _ k: String) -> Bool {
    (o[k] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false
  }
  static func date(_ o: [String: Any], _ k: String) -> Date? { string(o, k).flatMap { ISO8601DateFormatter().date(from: $0) } }
}

/// `<stan>/przygotowanie.json` — co robi albo co zrobił etap „przygotuj”.
public struct PrepareRecord: Equatable, Sendable {
  public enum Status: String, Equatable, Sendable { case preparing, ready, failed }

  public var status: Status
  /// Pełne SHA main, które budowano.
  public var target: String?
  public var from: String?
  public var changes: Int?
  /// PID przebiegu (tylko `preparing`).
  public var pid: Int32?
  public var errorClass: String?
  public var sentence: String?
  public var log: String?
  public var at: Date?
  /// Uruchomione samo (w tle), nie kliknięciem.
  public var background: Bool

  public init(status: Status, target: String? = nil, from: String? = nil, changes: Int? = nil, pid: Int32? = nil,
              errorClass: String? = nil, sentence: String? = nil, log: String? = nil, at: Date? = nil,
              background: Bool = false) {
    self.status = status
    self.target = target
    self.from = from
    self.changes = changes
    self.pid = pid
    self.errorClass = errorClass
    self.sentence = sentence
    self.log = log
    self.at = at
    self.background = background
  }

  public static func decode(_ data: Data) -> PrepareRecord? {
    guard let o = JSONField.object(data), let st = JSONField.string(o, "status"), let s = Status(rawValue: st) else { return nil }
    let target = JSONField.string(o, "target").flatMap { GitUpdateLine.isSHA($0) ? $0 : nil }
    let pid = JSONField.int(o, "pid").flatMap { $0 > 0 && $0 <= Int(Int32.max) ? Int32($0) : nil }
    return PrepareRecord(status: s, target: target, from: JSONField.string(o, "from"), changes: JSONField.int(o, "changes"),
                         pid: pid, errorClass: JSONField.string(o, "class"), sentence: JSONField.string(o, "sentence"),
                         log: JSONField.string(o, "log"), at: JSONField.date(o, "at"),
                         background: JSONField.bool(o, "background"))
  }
}

/// `<stan>/gotowa/gotowa.json` — sprawdzona wersja odłożona do podmiany.
public struct PreparedMeta: Equatable, Sendable {
  public var commit: String
  public var from: String?
  public var changes: Int?
  public var pluginChanged: Bool
  public var at: Date?

  public init(commit: String, from: String? = nil, changes: Int? = nil, pluginChanged: Bool = false, at: Date? = nil) {
    self.commit = commit
    self.from = from
    self.changes = changes
    self.pluginChanged = pluginChanged
    self.at = at
  }

  /// nil, gdy brak pełnego SHA albo sumy (taki katalog `--podmien` i tak odrzuci).
  public static func decode(_ data: Data) -> PreparedMeta? {
    guard let o = JSONField.object(data), let c = JSONField.string(o, "commit"), GitUpdateLine.isSHA(c, full: true),
          let h = JSONField.string(o, "hash"), h.count == 64 else { return nil }
    return PreparedMeta(commit: c, from: JSONField.string(o, "from"), changes: JSONField.int(o, "changes"),
                        pluginChanged: JSONField.bool(o, "pluginChanged"), at: JSONField.date(o, "at"))
  }
}

// MARK: - stan

public enum BackgroundUpdateState: Equatable, Sendable {
  case idle
  /// Budowa w toku (proces żyje).
  case preparing(target: String?, since: Date?)
  /// Zbudowana i sprawdzona, czeka na „Restart now”.
  case ready(target: String, changes: Int?, preparedAt: Date?)
  /// Ostatnie przygotowanie nieudane (cicho dla pracy: wpis w menu i w About).
  case failed(target: String?, errorClass: String, sentence: String?, at: Date?, log: String?)

  /// Stan z dysku. Kolejność: żywa budowa > gotowa wersja (nowsza od zainstalowanej) > porażka > nic.
  /// - record: `przygotowanie.json` (nil = brak albo nieczytelny)
  /// - meta: `gotowa/gotowa.json` (nil = brak)
  /// - installed: commit działającej aplikacji (BUILDINFO, może mieć „-dirty”)
  /// - pidAlive: czy proces o danym PID żyje (wstrzykiwane: `kill(pid, 0)` w aplikacji)
  public static func resolve(record: PrepareRecord?, meta: PreparedMeta?, installed: String?,
                             pidAlive: (Int32) -> Bool) -> BackgroundUpdateState {
    if let r = record, r.status == .preparing, let p = r.pid, pidAlive(p) {
      return .preparing(target: r.target, since: r.at)
    }
    let inst = GitUpdateGate.commit(installed)
    if let m = meta, !(inst.map { m.commit.hasPrefix($0) } ?? false) {
      return .ready(target: m.commit, changes: m.changes, preparedAt: m.at)
    }
    if let r = record, r.status == .failed {
      if let t = r.target, let i = inst, t.hasPrefix(i) { return .idle }    // ta wersja jest już zainstalowana
      return .failed(target: r.target, errorClass: r.errorClass ?? "inny", sentence: r.sentence, at: r.at, log: r.log)
    }
    return .idle
  }

  /// „ready” tylko dla wersji, którą `aktualizuj.sh --sprawdz-gotowa` potwierdził (`@@ gotowa ok
  /// <commit>`: katalog nasz, podpis i tożsamość, commit, suma drzewa). Sam `gotowa.json` nie wywoła pytania
  /// „built and checked” — do potwierdzenia stan jest `idle`.
  public static func gated(_ s: BackgroundUpdateState, verifiedTarget: String?) -> BackgroundUpdateState {
    if case let .ready(t, _, _) = s, t != verifiedTarget { return .idle }
    return s
  }

  public var isReady: Bool { if case .ready = self { return true }; return false }
  public var isPreparing: Bool { if case .preparing = self { return true }; return false }
}

// MARK: - kiedy budować

/// Wynik `aktualizuj.sh --sprawdz-gotowa`: potwierdzony commit (nil = gotowej wersji nie ma albo nie przeszła).
public enum PreparedCheck {
  public static func parse(_ output: String) -> String? {
    for raw in output.split(separator: "\n") {
      guard let (w, rest) = GitUpdateLine.split(String(raw)), w == "gotowa" else { continue }
      let (st, c) = GitUpdateLine.splitFirst(rest)
      return st == "ok" && GitUpdateLine.isSHA(c, full: true) ? c : nil
    }
    return nil
  }

  /// PID z `przygotowanie.json` należy do żywego przebiegu tylko, gdy ten sam PID trzyma blokadę
  /// (`<stan>/blokada/pid`) i proces to aktualizator (`ps -o command=` z `aktualizuj.sh`). Numer PID ponownie użyty
  /// przez inny proces nie trzyma „preparing”.
  public static func preparingAlive(pid: Int32, lockPid: String?, command: String?) -> Bool {
    guard let l = lockPid?.trimmingCharacters(in: .whitespacesAndNewlines), l == String(pid) else { return false }
    return command?.contains("aktualizuj.sh") ?? false
  }
}

/// Czy ta kopia w ogóle należy do śledzonego repo (np. build z innego repo niż śledzone: śledzone
/// repo ma inną historię i STARSZY main). Wynik ostatniego `--sprawdz`:
///   · `tracked` — zainstalowany commit jest w historii śledzonej gałęzi (aktualna albo dostępna): normalnie;
///   · `devBuild` — commitu nie ma w historii (`@@ stan obca`): tryb w tle nie buduje, nie pyta, menu i About mówią
///     „This is a development build. Updates are off.”; skrypt i tak odmawia `--przygotuj`/`--aktualizuj`/`--podmien`;
///   · `unknown` — jeszcze nie sprawdzono, bez sieci, zajęte, błąd: bez budowy (nie wiadomo, czy wolno).
public enum UpdateTrack: Equatable, Sendable {
  case tracked, devBuild, unknown

  public static let devBuildSentence = "This is a development build. Updates are off."

  public static func status(_ c: GitUpdateCheck?) -> UpdateTrack {
    switch c?.state {
    case .available?, .upToDate?: return .tracked
    case .devBuild?: return .devBuild
    case .offline?, .busy?, .failed?, nil: return .unknown
    }
  }
}

public enum BackgroundSkipReason: Equatable, Sendable {
  case disabled
  /// Brak nowszej wersji (albo jeszcze nie sprawdzono).
  case nothingNew
  case alreadyPreparing
  /// Ta wersja (albo nowsza) jest już zbudowana i czeka.
  case alreadyReady
  /// Ręczna aktualizacja albo inny przebieg aktualizatora w toku.
  case updaterBusy
  case lowPowerMode
  /// Na baterii poniżej progu (albo poziom nieznany).
  case onBattery(percent: Int?)
  /// Build deweloperski: zainstalowanego commitu nie ma w historii śledzonego repo (`@@ stan obca`).
  case devBuild
  /// Budowa padła niedawno (dowolna wersja — przegląd m2); kolejna próba nie wcześniej niż `until`.
  case failedRecently(until: Date)
  /// Starsza gotowa wersja czeka na „Restart now”, zbudowana w ostatniej dobie: najwyżej jedna udana budowa w tle na
  /// dobę (przegląd m2), kolejna nie wcześniej niż `until`.
  case readyWaiting(until: Date)
}

public enum BackgroundBuildDecision: Equatable, Sendable {
  case build(target: String)
  case skip(BackgroundSkipReason)
}

public enum BackgroundBuildPolicy {
  /// Na baterii budujemy tylko od połowy w górę. Budowa to 3–5 min (pierwsza ok. 10 min) obciążenia wielu rdzeni
  /// (swift build + npm); od połowy baterii koszt to kilka procent, poniżej właściciel częściej potrzebuje reszty, a
  /// przygotowanie może poczekać na ładowarkę (sprawdzenie co 6 h i tak wróci). Poziom nieznany na baterii = nie.
  public static let minBatteryPercent = 50
  /// „Ta sama porażka najwyżej raz na dobę”.
  public static let retryAfterFailure: TimeInterval = 24 * 3600
  /// Porażki przejściowe (bez sieci, zajęte, brak miejsca, anulowane) — ponowna próba przy następnym sprawdzeniu
  /// (co 6 h), bo kosztują sekundy i mijają same. Reszta (budowa, weryfikacja, narzędzia, podpis…) — raz na dobę.
  public static let transientClasses: Set<String> = ["offline", "zajete", "miejsce", "anulowano"]

  /// - check: ostatnie sprawdzenie (`--sprawdz`)
  /// - updaterBusy: aplikacja ma w toku sprawdzenie, ręczną aktualizację albo podmianę
  public static func decide(enabled: Bool, check: GitUpdateCheck?, state: BackgroundUpdateState, updaterBusy: Bool,
                            power: PowerState, now: Date) -> BackgroundBuildDecision {
    guard enabled else { return .skip(.disabled) }
    switch UpdateTrack.status(check) {
    case .tracked: break
    case .devBuild: return .skip(.devBuild)
    case .unknown: return .skip(.nothingNew)
    }
    guard let c = check, c.state == .available, let target = c.target else { return .skip(.nothingNew) }
    switch state {
    case .preparing: return .skip(.alreadyPreparing)
    case let .ready(t, _, _) where t == target: return .skip(.alreadyReady)
    case let .ready(_, _, at?):
      // m2: main rośnie, a gotowa wersja czeka na klik — najwyżej jedna udana budowa w tle na dobę.
      let until = at.addingTimeInterval(retryAfterFailure)
      if now < until && now >= at { return .skip(.readyWaiting(until: until)) }
    case let .failed(_, cls, _, at?, _) where !transientClasses.contains(cls):
      // m2: nieudana budowa najwyżej raz na dobę NIEZALEŻNIE od celu (main rośnie co kilka godzin).
      let until = at.addingTimeInterval(retryAfterFailure)
      if now < until && now >= at { return .skip(.failedRecently(until: until)) }
    default: break
    }
    if updaterBusy { return .skip(.updaterBusy) }
    if power.lowPowerMode { return .skip(.lowPowerMode) }
    if power.onBattery, (power.batteryPercent ?? -1) < minBatteryPercent { return .skip(.onBattery(percent: power.batteryPercent)) }
    return .build(target: target)
  }
}

// MARK: - kiedy pytać o restart

/// „Later” zapisane przez aplikację (UserDefaults): dla której gotowej wersji i kiedy.
public struct RestartLater: Equatable, Sendable, Codable {
  public var target: String
  public var at: Date
  public init(target: String, at: Date) { self.target = target; self.at = at }
}

public enum RestartPromptPolicy {
  public static let defaultsKey = "updates.restartLater"
  /// „Later” = ponowne pytanie przy następnym uruchomieniu aplikacji albo po 24 h.
  public static let remindAfter: TimeInterval = 24 * 3600

  /// Pytać teraz? Tak, gdy: nie było „Later”, „Later” dotyczyło innej wersji, padło przed tym uruchomieniem aplikacji
  /// albo minęły 24 h (także zegar cofnięty).
  public static func shouldAsk(readyTarget: String, later: RestartLater?, launchedAt: Date, now: Date) -> Bool {
    guard let l = later, l.target == readyTarget else { return true }
    if l.at < launchedAt { return true }
    return now.timeIntervalSince(l.at) >= remindAfter || now < l.at
  }

  public enum NotificationChoice: Equatable, Sendable {
    /// Stan pracy się nie pogorszył od wysłania powiadomienia — restart od razu (zdanie było prawdziwe).
    case restart
    /// Pojawiła się praca, którą restart przerwie (zadania usługi, czekające pytania) albo nie wiadomo, co mówiło
    /// powiadomienie (np. z poprzedniego uruchomienia) — okno pytania z aktualnym zdaniem.
    case ask
  }

  /// „Restart now” kliknięte w powiadomieniu, które mogło wisieć godzinami.
  /// Przegląd 2 (n2): same liczniki nie wystarczą (jedno zadanie się skończy, inne zacznie) — przy JAKIMKOLWIEK zadaniu
  /// usługi albo pytaniu czekającym w chwili kliknięcia zawsze okno z aktualnym zdaniem.
  public static func notificationRestart(sent: RestartImpact?, now: RestartImpact) -> NotificationChoice {
    guard sent != nil else { return .ask }
    return now.tasks > 0 || now.waiting > 0 ? .ask : .restart
  }

  /// Kiedy przypomnieć po „Later” (do zaplanowania zegara w aplikacji).
  public static func reminderDate(after later: RestartLater) -> Date { later.at.addingTimeInterval(remindAfter) }
}

// MARK: - agenci przy restarcie

/// Liczniki do zdania w pytaniu o restart.
public struct RestartImpact: Equatable, Sendable {
  /// Agenci w terminalach, którzy teraz pracują (tura w toku).
  public var working: Int
  /// Agenci czekający na odpowiedź na tablicy (`pending`).
  public var waiting: Int
  /// Zadania `claude -p` usługi w toku (`tasks.running`).
  public var tasks: Int

  public init(working: Int, waiting: Int, tasks: Int) {
    self.working = max(0, working)
    self.waiting = max(0, waiting)
    self.tasks = max(0, tasks)
  }
}

// MARK: - teksty

public enum BackgroundUpdateCopy {
  static func changesWord(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }
  static func agents(_ n: Int) -> String { n == 1 ? "1 agent" : "\(n) agents" }

  public static let toggleTitle = "Prepare updates in the background"
  public static let toggleNote =
    "modularOS downloads and builds a new version on its own, at low priority, then asks before it restarts."
  public static let preparingMenu = "Preparing update…"

  /// Menu paska, gdy gotowa: „Restart to update · 3 changes”.
  public static func restartMenuTitle(changes: Int?) -> String {
    guard let n = changes, n > 0 else { return "Restart to update" }
    return "Restart to update · " + changesWord(n)
  }
  /// Menu i About po porażce w tle.
  public static let failedMenuTitle = "Couldn't prepare the update · Details"

  public static let promptTitle = "A new version of modularOS is ready"
  public static func promptLead(changes: Int?) -> String {
    guard let n = changes, n > 0 else { return "It's built and checked. Restarting takes a few seconds." }
    return "\(changesWord(n)), built and checked. Restarting takes a few seconds."
  }
  public static let restartNow = "Restart now"
  public static let later = "Later"
  /// Powiadomienie systemowe (bez kradzieży fokusu).
  public static func notificationBody(changes: Int?) -> String {
    guard let n = changes, n > 0 else { return "A new version is ready. Click to restart." }
    return "\(changesWord(n)) ready. Click to restart."
  }

  /// Jedno zdanie o agentach (prawda z kodu: terminale żyją dalej, czekające pytanie wraca do terminala, zadania usługi
  /// stają). nil, gdy nic nie pracuje i nic nie czeka.
  public static func agentsSentence(_ i: RestartImpact) -> String? {
    var who: [String] = []
    if i.working > 0 { who.append("\(agents(i.working)) \(i.working == 1 ? "is" : "are") working") }
    if i.waiting > 0 {
      who.append(i.working > 0 ? "\(i.waiting) \(i.waiting == 1 ? "is" : "are") waiting for you"
                               : "\(agents(i.waiting)) \(i.waiting == 1 ? "is" : "are") waiting for you")
    }
    var s = ""
    if !who.isEmpty {
      let they = (i.working + i.waiting) == 1 ? "it keeps" : "they keep"
      s = who.joined(separator: " and ") + ": \(they) running in \((i.working + i.waiting) == 1 ? "its terminal" : "their terminals")"
      if i.waiting > 0 { s += ", and \(i.waiting == 1 ? "the question moves" : "the questions move") back to the terminal" }
      s += "."
    }
    if i.tasks > 0 {
      let t = i.tasks == 1 ? "1 background task stops" : "\(i.tasks) background tasks stop"
      s += (s.isEmpty ? "" : " ") + t.prefix(1).uppercased() + t.dropFirst() + "."
    }
    return s.isEmpty ? nil : s
  }

  /// Linia w widgecie po fakcie (jednorazowo, po pierwszym uruchomieniu nowej wersji).
  public static func updatedLine(changes: Int?) -> String {
    guard let n = changes, n > 0 else { return "modularOS updated" }
    return "modularOS updated · " + changesWord(n)
  }
  public static let restoredLine = "modularOS went back to the previous version"

  public static let goBack = "Go back to the previous version"
  /// „Version a1b2c3d from Nov 16, 15:32” — do której wersji i z kiedy.
  public static func goBackDetail(commit: String, date: Date?, timeZone: TimeZone = .current) -> String {
    let sha = String(commit.prefix(7))
    guard let d = date else { return "Version \(sha)" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = timeZone
    f.dateFormat = "MMM d, HH:mm"
    return "Version \(sha) from \(f.string(from: d))"
  }
  public static let goBackUnavailable = "No earlier version saved yet"
}

// MARK: - „Go back to the previous version”

/// Wynik `aktualizuj.sh --kopia`: `@@ kopia <commit> <data ISO> <ścieżka>` albo `@@ kopia brak`.
public struct RestoreCandidate: Equatable, Sendable {
  public var commit: String
  public var date: Date?
  public var path: String

  public init(commit: String, date: Date?, path: String) {
    self.commit = commit
    self.date = date
    self.path = path
  }

  /// nil = brak kopii albo nieczytelne wyjście (przycisk niedostępny).
  public static func parse(_ output: String) -> RestoreCandidate? {
    for raw in output.split(separator: "\n") {
      guard let (w, rest) = GitUpdateLine.split(String(raw)), w == "kopia" else { continue }
      let (c, r1) = GitUpdateLine.splitFirst(rest)
      guard GitUpdateLine.isSHA(c) else { return nil }
      let (d, path) = GitUpdateLine.splitFirst(r1)
      guard path.hasPrefix("/") else { return nil }
      return RestoreCandidate(commit: c, date: ISO8601DateFormatter().date(from: d), path: path)
    }
    return nil
  }
}

// MARK: - część 2: pytanie, menu, About, linia w widgecie

extension RestartImpact {
  /// Z tego, co aplikacja wie: pracujący i czekający moi agenci z menu paska (`MenuAgents`) oraz migawka usługi
  /// (`BusySnapshot`: `pending`, `tasks.running`). Czekających liczymy raz: większa z dwóch liczb (pytanie na tablicy
  /// i agent w grupie „needs” to zwykle ten sam agent).
  public static func make(working: Int, waitingAgents: Int, busy: BusySnapshot?) -> RestartImpact {
    RestartImpact(working: working, waiting: max(waitingAgents, busy?.pending ?? 0), tasks: busy?.tasksRunning ?? 0)
  }
}

/// Treść pytania o restart (aktualizacja albo powrót do poprzedniej wersji). Widok tylko to rysuje.
public struct RestartPrompt: Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case update, goBack }
  public var kind: Kind
  public var title: String
  public var lead: String
  /// Zdanie o agentach albo „No agents are working right now.”.
  public var agents: String
  public var confirm: String
  public var cancel: String

  public static let noAgents = "No agents are working right now."

  public static func update(changes: Int?, impact: RestartImpact) -> RestartPrompt {
    RestartPrompt(kind: .update, title: BackgroundUpdateCopy.promptTitle, lead: BackgroundUpdateCopy.promptLead(changes: changes),
                  agents: BackgroundUpdateCopy.agentsSentence(impact) ?? noAgents,
                  confirm: BackgroundUpdateCopy.restartNow, cancel: BackgroundUpdateCopy.later)
  }

  public static func goBack(_ c: RestoreCandidate, impact: RestartImpact, timeZone: TimeZone = .current) -> RestartPrompt {
    RestartPrompt(kind: .goBack, title: "Go back to the previous version?",
                  lead: BackgroundUpdateCopy.goBackDetail(commit: c.commit, date: c.date, timeZone: timeZone)
                    + ". modularOS checks its signature, saves this version to ~/modularOS-kopie and restarts.",
                  agents: BackgroundUpdateCopy.agentsSentence(impact) ?? noAgents,
                  confirm: "Restart and Go Back", cancel: "Cancel")
  }

  /// Treść powiadomienia systemowego (tytuł + jedno-dwa zdania).
  public var notificationBody: String { lead + (agents == RestartPrompt.noAgents ? "" : " " + agents) }
}

/// Wiersz aktualizacji w menu paska przy drodze z gita.
public enum GitMenuUpdate: Equatable, Sendable {
  case none
  case check
  case available(changes: Int?)
  case preparing(changes: Int?)
  case ready(changes: Int?)
  case prepareFailed
  /// Build deweloperski: szary wiersz „This is a development build. Updates are off.” (bez akcji).
  case devBuild

  /// Pierwszeństwo: gotowa > budowa w toku > porażka w tle > dostępna > „Check for Updates…”. Przełącznik wyłączony:
  /// stan w tle się nie liczy (dotychczasowe zachowanie), chyba że wersja jest już gotowa — wtedy restart nic nie kosztuje.
  public static func make(enabled: Bool, background: Bool, state: BackgroundUpdateState, check: GitUpdateCheck?) -> GitMenuUpdate {
    guard enabled else { return .none }
    if UpdateTrack.status(check) == .devBuild { return .devBuild }       // przed „ready”: nic nie nadpisze tej kopii
    if case let .ready(_, n, _) = state { return .ready(changes: n) }
    if background {
      if state.isPreparing { return .preparing(changes: check?.changes) }
      if case .failed = state { return .prepareFailed }
    }
    if let c = check, c.state == .available { return .available(changes: c.changes) }
    return .check
  }
}

/// Stan sekcji „Updates” w Ustawieniach › About.
public struct AboutUpdatePane: Equatable, Sendable {
  public enum Button: Equatable, Sendable { case checkNow, update, restartNow, details }
  public var title: String
  public var detail: String
  public var button: Button?
  public var buttonTitle: String?
  /// Przełącznik widoczny tylko, gdy droga z gita działa.
  public var showsToggle: Bool
  public var toggleOn: Bool
  /// „Go back to the previous version”: opis („Version 7e3a9c1 from Nov 16, 15:32”) i dostępność.
  public var goBackDetail: String
  public var goBackEnabled: Bool

  public static func make(enabled: Bool, background: Bool, state: BackgroundUpdateState, check: GitUpdateCheck?,
                          checking: Bool, lastCheck: Date?, restore: RestoreCandidate?, now: Date,
                          timeZone: TimeZone = .current) -> AboutUpdatePane {
    let back = restore.map { BackgroundUpdateCopy.goBackDetail(commit: $0.commit, date: $0.date, timeZone: timeZone) }
      ?? BackgroundUpdateCopy.goBackUnavailable
    var p = AboutUpdatePane(title: "", detail: "", button: nil, buttonTitle: nil, showsToggle: enabled, toggleOn: background,
                            goBackDetail: back, goBackEnabled: enabled && restore != nil)
    guard enabled else {
      p.title = "Updates"
      p.detail = "This copy of modularOS doesn't update itself from source."
      return p
    }
    func set(_ t: String, _ d: String, _ b: Button?) {
      p.title = t; p.detail = d; p.button = b
      p.buttonTitle = b.map {
        switch $0 { case .checkNow: return "Check Now"; case .update: return "Update…"
                    case .restartNow: return "Restart now"; case .details: return "Details" }
      }
    }
    switch GitMenuUpdate.make(enabled: true, background: background, state: state, check: check) {
    case let .ready(n):
      set(BackgroundUpdateCopy.restartMenuTitle(changes: n).replacingOccurrences(of: "Restart to update", with: "Update ready"),
          "Built and checked. Restarting takes a few seconds.", .restartNow)
    case let .preparing(n):
      set(n.map { $0 > 0 ? "Preparing update · " + BackgroundUpdateCopy.changesWord($0) : "Preparing update" } ?? "Preparing update",
          "Building at low priority. modularOS keeps working and asks before it restarts.", nil)
    case .prepareFailed:
      if case let .failed(_, cls, sentence, _, _) = state {
        set("Couldn't prepare the update", sentence ?? GitUpdateCopy.sentence(errorClass: cls), .details)
      }
    case let .available(n):
      set(n.map { $0 > 0 ? "Update available · " + BackgroundUpdateCopy.changesWord($0) : "Update available" } ?? "Update available",
          background ? "It gets prepared in the background when your Mac is plugged in or charged above half."
                     : "Building takes a few minutes, then modularOS restarts.", .update)
    case .devBuild:
      set("Development build", UpdateTrack.devBuildSentence, checking ? nil : .checkNow)
    case .check, .none:
      set(checking ? "Checking for updates…" : "Up to date", AboutUpdatePane.checked(lastCheck, now: now), checking ? nil : .checkNow)
    }
    return p
  }

  /// „Checked 14 minutes ago” / „Not checked yet”.
  public static func checked(_ d: Date?, now: Date) -> String {
    guard let d else { return "Not checked yet." }
    let s = max(0, now.timeIntervalSince(d))
    if s < 60 { return "Checked just now." }
    let m = Int(s / 60)
    if m < 60 { return "Checked \(m == 1 ? "1 minute" : "\(m) minutes") ago." }
    let h = m / 60
    return h < 48 ? "Checked \(h == 1 ? "1 hour" : "\(h) hours") ago." : "Checked \(h / 24) days ago."
  }
}

/// Linia w widgecie po fakcie: tylko po udanym przebiegu (aktualizacja albo powrót), nigdy po porażce.
public enum UpdatedLine {
  /// UserDefaults: linia czeka na widget (tekst); usuwana, gdy widget ją przyjmie — „pokazano” przeżywa restart.
  public static let pendingKey = "updates.widgetLinePending"
  /// Widget przyjmuje linię tylko w spoczynku: zwinięty, bez stojącej linii samoczynnej i bez karty Glauki (rozwinięta
  /// lista, rozłożone pytanie agenta, karta Glauki = jeszcze nie; aplikacja ponawia). Pod kartą Glauki notka trafiłaby
  /// od razu na listę (`WidgetGlaukaYield`) i jednorazowa linia przepadłaby niewidziana (przegląd 2, n1).
  public static func allowed(resting: Bool, lineActive: Bool, glaukaCard: Bool = false) -> Bool {
    resting && !lineActive && !glaukaCard
  }

  public static func text(_ o: GitUpdateOutcome) -> String? {
    guard o.ok else { return nil }
    return o.restore ? BackgroundUpdateCopy.restoredLine : BackgroundUpdateCopy.updatedLine(changes: o.changes)
  }
}
