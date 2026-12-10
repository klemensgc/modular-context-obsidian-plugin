// Aktualizacja jednym przyciskiem dla buildu podpisanego lokalnie (AKTUALIZACJE). Całą robotę robi skrypt z bundla
// `Contents/Resources/update/aktualizuj.sh` (`scripts/aktualizuj.sh`); tu tylko:
//   · sprawdzanie: minutę po starcie i co 6 h (`GitUpdateSchedule`), bez sieci nic (`NWPathMonitor`), ręcznie z menu
//     „Check for Updates…”. `aktualizuj.sh --sprawdz` przez `StreamingProcess` (limit 120 s): `git ls-remote` na main
//     i — tylko gdy jest coś nowszego — fetch samej historii do WŁASNEGO klonu aktualizatora (liczba zmian i tytuły).
//     Nic nie buduje i nic nie instaluje bez kliknięcia.
//   · „Update modularOS… · N changes” → okno potwierdzenia (prawdziwe tytuły commitów) → NATYCHMIAST okno postępu,
//     potem kopia skryptu do katalogu stanu (`~/Library/Application Support/modularOS/update/`), log przebiegu
//     `~/Library/Logs/modular-context/aktualizacja-<data>.log` z nagłówkiem aplikacji (wersja, PATH) i ODŁĄCZONY proces
//     (`posix_spawn` + `POSIX_SPAWN_SETSID`, deskryptory na `/dev/null`, wyjście do logu przez `--log`), więc przeżywa
//     zamknięcie aplikacji. Okno postępu czyta ten log co 0,4 s (bez procesu `tail`) i pilnuje procesu (`waitpid`
//     WNOHANG): koniec bez „@@ koniec”/„@@ blad” = błąd z kodem wyjścia. Każdy błąd startu też ląduje w logu i w oknie.
//   · Env procesu: `GitUpdateEnv.make` — env powłoki logowania + pełny PATH narzędzi użytkownika (Homebrew itd.), bez
//     zmiennych agentów. Aplikacja startowana przez `env -i … open` ma w procesie tylko PATH=/usr/bin:/bin….
//   · Okno w prostym stylu z paskiem tytułu (`GitUpdateView`, klawiatura okna z `GitUpdatePanel`); wysokość idzie
//     za treścią (górna krawędź stoi), dłuższa treść przewija się nad stopką z przyciskami.
//   · Pytanie o restart po przygotowaniu w tle staje jako karta pod wcięciem (`UpdateCardPresenter`, tylko mysz, 10 s);
//     powiadomienie systemowe i ciche okno zostają drogą zapasową, gdy karta nie może stanąć.
//   · „@@ zamknij” (nowa wersja zbudowana i sprawdzona): zamknięcie od razu, bez pytania o pracę w toku
//     (`UpdateQuitPolicy`; klik „Update and Restart” był zgodą), z wyjściem awaryjnym po 20 s. „Cancel Update”
//     (`GitUpdateRunControl`): przed startem skryptu przebieg kończy się od razu i skrypt nie rusza; po starcie
//     identyfikator przebiegu (`--przebieg`) trafia do pliku `anuluj`, okno mówi „Cancelling…”, aplikacja nie zamyka
//     się do podmiany, a wynik pokazuje dopiero odpowiedź skryptu.
//   · po restarcie `ostatnia.json` → „Updated to <sha> · N changes” (i propozycja wtyczki Obsidiana, gdy jej kod się
//     zmienił) albo błąd z jednym zdaniem, „Copy details” i ścieżką logu. Plik zmienia nazwę na
//     `ostatnia-pokazana.json`, więc pokazuje się raz.
//   · W TLE (17.11, przełącznik `BackgroundUpdateSettings`, domyślnie włączony): po sprawdzeniu z wynikiem „dostępna”
//     `BackgroundBuildPolicy` decyduje (energia, bateria, raz na dobę po porażce, jedna budowa naraz) i aplikacja SAMA
//     uruchamia odłączony `aktualizuj.sh --przygotuj --w-tle` (taskpolicy -b + nice 15). Stan idle / preparing / ready /
//     failed czyta z dysku (`przygotowanie.json`, `gotowa/gotowa.json`) przy starcie, co 10 s w trakcie budowy i po
//     każdym sprawdzeniu — przeżywa restart aplikacji. „Restart now” = `restartToUpdate()` (`--podmien`), „Go back to
//     the previous version” = `restorePrevious()` (`--przywroc`), kandydat do powrotu = `restoreCandidate` (`--kopia`).
//     Interfejs (pytanie, menu, About, linia w widgecie) buduje się na `backgroundState` i `observe`.
// Sparkle (`Updater.swift`) bez zmian: gdy wystartuje (Developer ID, klucz G1, kanał), ta droga się wyłącza
// (`GitUpdateGate`). W logu aplikacji tylko klasy (K0-32), nigdy ścieżki osoby ani wyjście gita. Tylko wątek główny.
import Cocoa
import IOKit.ps
import MOCore
import Network
import SwiftUI
import UserNotifications

/// Wyjście skryptu zbierane na kolejce procesu, czytane raz w `completion` (pod zamkiem).
private final class GitUpdateOutput: @unchecked Sendable {
  private var data = Data()
  private let lock = NSLock()
  func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }
  var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

final class GitUpdater: NSObject, NSWindowDelegate, UNUserNotificationCenterDelegate {
  /// Źródła spoza pytania o restart (zegar, zapis „Later”, liczniki agentów, powiadomienie, podmiana, bramka),
  /// wstrzykiwane przez uprząż zachowania przed pierwszym użyciem `shared`. Domyślnie te same wywołania co dotąd.
  struct Sources {
    var now: () -> Date = Date.init
    var defaults: UserDefaults = .standard
    /// nil = prawdziwa bramka (`enabled`).
    var enabled: (() -> Bool)?
    /// nil = menu paska i migawka usługi (`impact`).
    var impact: ((@escaping (RestartImpact) -> Void) -> Void)?
    /// nil = powiadomienie systemowe (`notify`).
    var notify: ((RestartPrompt, @escaping (Bool) -> Void) -> Void)?
    /// nil = prawdziwy przebieg skryptu (`startInstall`); argumenty: tryb (`--podmien`, `--przywroc`) i `busyAsked`.
    var install: ((String, Bool) -> Void)?
    /// nil = `WindowRegistry` (aktywacja aplikacji i okno na wierzch).
    var showWindow: ((NSWindow) -> Void)?
    /// nil = env procesu liczony poza wątkiem głównym (`environment`); gotowy env trafia do callbacku na wątku głównym.
    var prepareEnv: ((@escaping ([String: String]) -> Void) -> Void)?
    /// nil = odłączony proces aktualizatora (`spawnDetached`).
    var spawn: (([String], [String: String]) -> (pid_t?, Int32))?
    /// nil = zamknięcie aplikacji do podmiany (`quitForUpdate`).
    var quit: (() -> Void)?
    /// nil = skrypt z bundla (`Contents/Resources/update/aktualizuj.sh`).
    var script: String?
    /// nil = `GitUpdatePaths.resolve` z env procesu i `NSHomeDirectory()`.
    var paths: (home: String, state: String, sandbox: Bool)?
  }
  static var sources = Sources()
  static let shared = GitUpdater()

  var lastCheck: GitUpdateCheck?
  private(set) var lastCheckAt: Date?
  private(set) var checking = false
  private(set) var running = false
  var busy: Bool { checking || running }

  /// Dom i katalog stanu (`GitUpdatePaths.resolve`: w próbie w piaskownicy — katalogi z /private/tmp).
  private let paths = GitUpdater.sources.paths
    ?? GitUpdatePaths.resolve(process: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
  var stateDir: String { paths.state }
  private var timer: Timer?
  private var path = NWPathMonitor()
  private var online = true
  private var window: NSWindow?
  private let model = GitUpdateModel(.message(title: "", text: ""))
  private var tailTimer: Timer?
  private var tailHandle: FileHandle?
  private var tailBuffer = Data()
  private var progress = GitUpdateProgress()
  private var childPid: pid_t = 0
  private var startedAt = Date()
  private var firstBuild = false
  private var logPath = ""
  private var quitAsked = false
  private var outcome: GitUpdateOutcome?
  private var showResultOfManualCheck = false
  private var observers: [UUID: () -> Void] = [:]
  /// Argumenty przebiegu z oknem postępu: `--aktualizuj` (klik), `--podmien` (Restart now), `--przywroc` (Go back).
  private var installMode = "--aktualizuj"
  /// Pytanie o pracę w toku padło już w pytaniu „Restart now / Later” — przy „@@ zamknij” bez drugiego.
  private var busyAlreadyAsked = false
  /// Identyfikator i stan anulowania bieżącego przebiegu z oknem postępu.
  private lazy var runControl = GitUpdateRunControl(cancelFile: GitUpdatePaths.cancel(stateDir))
  /// Stan przygotowania w tle (z dysku; `refreshBackgroundState`).
  var backgroundState: BackgroundUpdateState = .idle
  private var backgroundTimer: Timer?
  /// Kiedy ta instancja aplikacji wystartowała (`RestartPromptPolicy.shouldAsk`: „Later” do następnego uruchomienia).
  let launchedAt = GitUpdater.sources.now()

  /// Aplikacja używa `shared`; osobna instancja tylko w próbach (z `sources` ustawionymi przed utworzeniem).
  override init() { super.init() }

  // MARK: bramka

  var scriptInBundle: String? {
    if let s = GitUpdater.sources.script { return FileManager.default.isReadableFile(atPath: s) ? s : nil }
    guard let r = Bundle.main.resourceURL else { return nil }
    let p = r.appendingPathComponent(GitUpdateGate.bundledScript).path
    return FileManager.default.isReadableFile(atPath: p) ? p : nil
  }

  /// „Version <data budowy> · <commit>” tej aplikacji (menu paska, Settings, nagłówek logu aktualizacji).
  static let versionLabel: String? = {
    let info = Bundle.main.infoDictionary ?? [:]
    return BuildVersionLabel.text(bundleVersion: info["CFBundleVersion"] as? String,
                                  shortVersion: info["CFBundleShortVersionString"] as? String,
                                  commit: BuildInfoLoad.load(resourcesDirectory: Bundle.main.resourceURL).info?.moduleONECommit)
  }()

  private lazy var buildCommit: String? = BuildInfoLoad.load(resourcesDirectory: Bundle.main.resourceURL).info?.moduleONECommit

  /// Ta droga działa: build lokalny (Sparkle nie wystartował), skrypt w bundlu, BUILDINFO z commitem, bundel w Aplikacjach.
  /// Miejsce z `AppDelegate` (policzone przy starcie), a bez niego (uprząż próby) — `AppLocation.check()`.
  var enabled: Bool {
    if let e = GitUpdater.sources.enabled { return e() }
    if paths.sandbox {
      // Próba: bundel musi leżeć w MO_UPDATE_APPS_DIR (tam szuka go skrypt), Aplikacje właściciela nietknięte.
      let dir = ProcessInfo.processInfo.environment["MO_UPDATE_APPS_DIR"] ?? "-"
      func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
      guard real((Bundle.main.bundlePath as NSString).deletingLastPathComponent) == real(dir) else { return false }
    } else {
      guard case .allowed = (NSApp.delegate as? AppDelegate)?.location ?? AppLocation.check() else { return false }
    }
    return GitUpdateGate.enabled(sparkleStarted: AppUpdater.shared.started, scriptPresent: scriptInBundle != nil,
                                 buildCommit: buildCommit, inApplications: true, installMode: ReadyAppWiring.mode)
  }

  // MARK: start i harmonogram

  /// Z `AppDelegate` po `AppUpdater.start()`.
  func start() {
    if UserDefaults.standard.string(forKey: UpdatedLine.pendingKey) != nil {
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.deliverWidgetLine(attempt: 0) }
    }
    guard enabled else {
      log("aktualizacje-git: wyłączone (\(AppUpdater.shared.started ? "sparkle" : scriptInBundle == nil ? "brak-skryptu" : "brak-commitu-albo-miejsca"))")
      return
    }
    log("aktualizacje-git: włączone")
    path.pathUpdateHandler = { [weak self] p in
      DispatchQueue.main.async { self?.online = p.status == .satisfied }
    }
    path.start(queue: DispatchQueue(label: "mo.gitupdate.path"))
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.showOutcomeIfAny() }
    refreshBackgroundState()
    let t = Timer(timeInterval: GitUpdateSchedule.firstDelay, repeats: false) { [weak self] _ in self?.tick() }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  private func tick() {
    if online, !busy, GitUpdateSchedule.isDue(lastCheck: lastCheckAt, now: Date()) { checkNow(manual: false) }
    askRestartIfDue()                                      // „Later” → ponownie po 24 h (sprawdzane co 15 min)
    let t = Timer(timeInterval: 15 * 60, repeats: false) { [weak self] _ in self?.tick() }   // sprawdzenie terminu co 15 min
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  @discardableResult
  func observe(_ f: @escaping () -> Void) -> UUID {
    let id = UUID()
    observers[id] = f
    return id
  }

  func removeObserver(_ id: UUID) { observers[id] = nil }

  private func changed() {
    StatusMenu.shared.updatesChanged()
    observers.values.forEach { $0() }
  }

  // MARK: środowisko skryptu

  /// Env skryptu: `GitUpdateEnv.make` (env powłoki logowania z sondy demona, pełny PATH użytkownika, bez zmiennych
  /// agentów). Sonda jest w pamięci po starcie demona; bez niej (uprząż, demon nie wstał) liczona tu — do 5 s, dlatego
  /// woła się to poza wątkiem głównym.
  func environment() -> [String: String] {
    let login = (NSApp.delegate as? AppDelegate)?.loginEnv ?? LoginShellEnv.current(language: L10n.language)
    return GitUpdateEnv.make(login: login.env, process: ProcessInfo.processInfo.environment, home: paths.home)
  }

  private func run(_ args: [String], timeoutMs: Int, done: @escaping (String, Int32) -> Void) {
    guard let script = scriptInBundle else { done("", 127); return }
    let out = GitUpdateOutput()
    let q = DispatchQueue(label: "mo.gitupdate.run")
    q.async { [self] in
    _ = StreamingProcess().start(StreamingProcessSpec(executable: "/bin/bash", arguments: [script] + args,
                                                      environment: environment(), cwd: NSHomeDirectory(),
                                                      timeoutMs: timeoutMs),
                                 queue: q,
                                 onChunk: { c in if case let .stdout(d) = c { out.append(d) } },
                                 completion: { r in
                                   let text = out.text
                                   let code: Int32
                                   if case let .exited(c) = r.termination { code = c } else { code = -1 }
                                   DispatchQueue.main.async { done(text, code) }
                                 })
    }
  }

  // MARK: sprawdzenie

  func checkNow(manual: Bool) {
    guard enabled else { return }
    if manual { showResultOfManualCheck = true }
    guard !busy else { return }
    if manual, !online {
      show(.message(title: GitUpdateCopy.offlineTitle, text: GitUpdateCopy.sentence(errorClass: "offline")))
      showResultOfManualCheck = false
      return
    }
    checking = true
    changed()
    run(["--sprawdz", "--aplikacja", Bundle.main.bundlePath], timeoutMs: GitUpdateSchedule.checkTimeoutMs) { [weak self] text, code in
      guard let self else { return }
      self.checking = false
      var c = GitUpdateCheck.parse(text)
      if code == -1 { c = GitUpdateCheck(state: .offline) }        // limit czasu: jak brak sieci
      self.lastCheckAt = Date()
      if c.state != .offline || self.lastCheck == nil { self.lastCheck = c }
      log("aktualizacje-git: sprawdzenie \(c.state.rawValue)\(c.errorClass.map { " (\($0))" } ?? "")")
      Telemetry.emit(.updateChecked, [.state: .literal(TelemetryMapping.updateState(c.state)), .background: .bool(!manual)])
      self.refreshBackgroundState()
      self.changed()
      self.considerBackgroundBuild()
      if self.showResultOfManualCheck {
        self.showResultOfManualCheck = false
        self.presentCheck(c)
      }
    }
  }

  private func presentCheck(_ c: GitUpdateCheck) {
    switch c.state {
    case .available: show(.confirm(c))
    case .upToDate: show(.message(title: GitUpdateCopy.upToDateTitle, text: GitUpdateCopy.upToDate(c.installed, branch: c.branch)))
    case .offline: show(.message(title: GitUpdateCopy.offlineTitle, text: GitUpdateCopy.sentence(errorClass: "offline")))
    case .busy: show(.message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.sentence(errorClass: "zajete")))
    case .devBuild: show(.message(title: "Development build", text: UpdateTrack.devBuildSentence))
    case .failed:
      show(.message(title: GitUpdateCopy.checkFailedTitle,
                    text: c.sentence ?? GitUpdateCopy.sentence(errorClass: c.errorClass)))
    }
  }

  /// Pozycja menu „Update modularOS…”: potwierdzenie z ostatniego sprawdzenia (inaczej świeże sprawdzenie).
  func showConfirm() {
    if running { showWindow(); return }
    if let c = lastCheck, c.state == .available { show(.confirm(c)) } else { checkNow(manual: true) }
  }

  // MARK: aktualizacja

  /// „Update and Restart”. Okno postępu pokazuje się OD RAZU (zanim cokolwiek się przygotuje), każdy błąd startu kończy
  /// się ekranem błędu z jednym zdaniem, „Copy Details” i ścieżką logu — nigdy ciszą.
  private func startUpdate() { startInstall(mode: "--aktualizuj", busyAsked: false) }

  /// Przebieg z oknem postępu i zamknięciem aplikacji: `--aktualizuj`, `--podmien` albo `--przywroc`.
  private func startInstall(mode: String, busyAsked: Bool) {
    guard !running else { showWindow(); return }
    installMode = mode
    busyAlreadyAsked = busyAsked
    running = true
    quitAsked = false
    runControl.begin()
    progress = GitUpdateProgress()
    progress.consume(GitUpdateCopy.starting)
    startedAt = Date()
    firstBuild = lastCheck?.firstBuild ?? false
    logPath = GitUpdatePaths.log(home: paths.home, at: startedAt)
    changed()
    show(progressScreen())
    log("aktualizacje-git: start aktualizacji")
    let run = runControl.id
    let ready: ([String: String]) -> Void = { [weak self] env in self?.launch(env: env, run: run) }
    if let p = GitUpdater.sources.prepareEnv { p(ready); return }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      let env = self.environment()
      DispatchQueue.main.async { ready(env) }
    }
  }

  private func launch(env: [String: String], run: String) {
    guard runControl.mayLaunch(run: run) else {
      log("aktualizacje-git: anulowano przed startem aktualizatora")
      return
    }
    guard scriptInBundle != nil else {
      launchFailed(cls: "uruchomienie", detail: "brak skryptu w bundlu (\(GitUpdateGate.bundledScript))")
      return
    }
    let copy: String
    do {
      copy = try prepareRun(logPath: logPath, env: env)
      try? FileManager.default.removeItem(atPath: GitUpdatePaths.cancel(stateDir))
    } catch {
      Telemetry.noteError(site: .updatePrepare, class: Telemetry.errorClass(error))
      launchFailed(cls: "przygotowanie", detail: "przygotowanie: \(error.localizedDescription)")
      return
    }
    let argv = ["/bin/bash", copy, installMode, "--aplikacja", Bundle.main.bundlePath, "--pid", String(getpid()),
                "--log", logPath, "--przebieg", runControl.id]
    let (pid, err) = GitUpdater.sources.spawn?(argv, env) ?? GitUpdater.spawnDetached(argv, env: env)
    guard let pid else {
      launchFailed(cls: "uruchomienie", detail: "posix_spawn: \(String(cString: strerror(err))) (\(err))")
      return
    }
    childPid = pid
    log("aktualizacje-git: aktualizator uruchomiony")
    startTail()
  }

  /// Log przebiegu z nagłówkiem i kopia skryptu w katalogu stanu (0700; podmiana bundla w trakcie jej nie dotyka).
  private func prepareRun(logPath: String, env: [String: String]) throws -> String {
    let fm = FileManager.default
    guard let script = scriptInBundle else { throw CocoaError(.fileNoSuchFile) }
    let copy = GitUpdatePaths.scriptCopy(stateDir)
    try fm.createDirectory(atPath: (logPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try fm.createDirectory(atPath: stateDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDir)
    guard fm.createFile(atPath: logPath, contents: Data(logHeader(env: env).utf8)) else { throw CocoaError(.fileWriteUnknown) }
    try? fm.removeItem(atPath: copy)
    try fm.copyItem(atPath: script, toPath: copy)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: copy)
    return copy
  }

  /// Nagłówek logu od aplikacji: kiedy, która wersja, jaki PATH dostaje skrypt (bez innych zmiennych).
  private func logHeader(env: [String: String]) -> String {
    let version = GitUpdater.versionLabel ?? "-"
    return "modularOS app · update started \(ISO8601DateFormatter().string(from: Date()))\n"
      + "  app: \(Bundle.main.bundlePath) · \(version)\n"
      + "  updater PATH: \(env["PATH"] ?? "-")\n"
  }

  /// Błąd przed startem procesu: zapis do logu (jeśli się da), jedna linia w dzienniku aplikacji, okno błędu.
  private func launchFailed(cls: String, detail: String) {
    let line = "@@ blad \(cls) \(GitUpdateCopy.sentence(errorClass: cls))\n  \(detail)\n"
    if let h = FileHandle(forWritingAtPath: logPath) {
      h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
    } else {
      _ = FileManager.default.createFile(atPath: logPath, contents: Data(line.utf8))
    }
    log("aktualizacje-git: błąd startu (\(cls))")
    runControl.end()
    running = false
    changed()
    progress.consume("  " + detail)
    failed(sentence: GitUpdateCopy.sentence(errorClass: cls), cls: cls, lines: progress.lines)
  }

  private func progressScreen() -> GitUpdateScreen {
    .progress(progress, estimate: GitUpdateCopy.remaining(elapsed: Date().timeIntervalSince(startedAt),
                                                          firstBuild: firstBuild, stage: progress.stage))
  }

  /// Odłączony proces: nowa sesja, deskryptory 0–2 na `/dev/null`, bez dziedziczenia innych (blokada, rury demona).
  /// Wynik: (pid, 0) albo (nil, errno z posix_spawn). `argv[0]` = ścieżka programu.
  static func spawnDetached(_ argv: [String], env: [String: String]) -> (pid_t?, Int32) {
    var attr: posix_spawnattr_t?
    var actions: posix_spawn_file_actions_t?
    posix_spawnattr_init(&attr)
    posix_spawn_file_actions_init(&actions)
    defer {
      posix_spawnattr_destroy(&attr)
      posix_spawn_file_actions_destroy(&actions)
    }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let cEnv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { (cArgs + cEnv).forEach { free($0) } }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
    return rc == 0 ? (pid, 0) : (nil, rc)
  }

  private func startTail() {
    tailHandle = FileHandle(forReadingAtPath: logPath)
    tailBuffer = Data()
    let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.readTail() }
    RunLoop.main.add(t, forMode: .common)
    tailTimer = t
  }

  private func stopTail() {
    tailTimer?.invalidate()
    tailTimer = nil
    try? tailHandle?.close()
    tailHandle = nil
  }

  /// Co 0,4 s z zegara okna postępu (próby wołają to samo bezpośrednio).
  func readTail() {
    guard let h = tailHandle else { return }
    // Proces skończył się? (`waitpid` sprząta zombie; odczyt logu niżej łapie jeszcze ostatnie wiersze.)
    var exitCode: Int32?
    if childPid > 0 {
      var st: Int32 = 0
      if waitpid(childPid, &st, WNOHANG) == childPid {
        childPid = 0
        exitCode = (st & 0x7f) == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f)
      }
    }
    let d = h.readDataToEndOfFile()
    if d.isEmpty, exitCode == nil {
      if case .progress = model.screen { model.screen = progressScreen() }
      return
    }
    tailBuffer.append(d)
    while let nl = tailBuffer.firstIndex(of: 0x0a) {
      let line = String(decoding: tailBuffer[tailBuffer.startIndex..<nl], as: UTF8.self)
      tailBuffer.removeSubrange(tailBuffer.startIndex...nl)
      progress.consume(GitUpdateLine.clean(line))
    }
    if !progress.done, let code = exitCode {
      if !tailBuffer.isEmpty { progress.consume(GitUpdateLine.clean(String(decoding: tailBuffer, as: UTF8.self))) }
      stopTail()
      runControl.end()
      running = false
      changed()
      log("aktualizacje-git: aktualizator skończył bez wyniku (kod \(code))")
      failed(sentence: GitUpdateCopy.exitedEarly(code: code), cls: "kod-\(code)", lines: progress.lines)
      return
    }
    if progress.failed {
      stopTail()
      runControl.end()
      running = false
      changed()
      log("aktualizacje-git: błąd \(progress.errorClass ?? "-")")
      failed(sentence: progress.sentence ?? GitUpdateCopy.sentence(errorClass: progress.errorClass),
             cls: progress.errorClass ?? "inny", lines: progress.lines)
      return
    }
    if let f = progress.finished {
      stopTail()
      runControl.end()
      running = false
      changed()
      if f == "aktualna" {
        show(.message(title: GitUpdateCopy.upToDateTitle, text: GitUpdateCopy.upToDate(buildCommit)))
      }
      return
    }
    if case .progress = model.screen { model.screen = progressScreen() }
    if progress.quitRequested, !quitAsked, runControl.mayQuitForUpdate {
      quitAsked = true
      if let q = GitUpdater.sources.quit { q() } else { quitForUpdate() }
    }
  }

  /// The updater asked this app to quit (`@@ zamknij`): `applicationShouldTerminate` does not ask about work in
  /// progress (an osascript quit from the script included).
  private(set) var quittingForUpdate = false

  /// New version built and checked: quit now, without a question (`UpdateQuitPolicy`). Any open modal session
  /// (an alert, a sheet run modally) is ended first so it can't hold the quit; if the normal terminate path still
  /// hasn't finished after `UpdateQuitPolicy.forceExitAfter`, the app exits (the daemon stops on its own when the
  /// app's end of its stdin closes).
  private func quitForUpdate() {
    quittingForUpdate = true
    log("aktualizacje-git: zamknięcie do podmiany")
    Relaunch.willTerminate?()
    RunLoop.main.perform(inModes: [.common]) {
      if NSApp.modalWindow != nil { NSApp.abortModal() }
      NSApp.terminate(nil)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + UpdateQuitPolicy.forceExitAfter) {
      log("aktualizacje-git: zamknięcie nie skończyło się w \(Int(UpdateQuitPolicy.forceExitAfter)) s — wyjście")
      SingleInstance.release()
      exit(0)
    }
  }

  /// „Cancel Update”: przed startem skryptu kończy przebieg od razu; po starcie „Cancelling…”, aż skrypt odpowie.
  private func cancelUpdate() {
    switch runControl.cancel() {
    case .cancelled:
      log("aktualizacje-git: anulowano przed startem aktualizatora")
      running = false
      changed()
      model.screen = .message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.sentence(errorClass: "anulowano"))
    case .cancelling:
      log("aktualizacje-git: anulowanie zgłoszone")
      model.screen = .message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.cancelling)
    case .notDelivered:
      log("aktualizacje-git: anulowania nie zapisano")
      model.screen = .message(title: GitUpdateCopy.progressTitle, text: GitUpdateCopy.cancelNotDelivered)
    case .ignored:
      break
    }
  }

  // MARK: w tle (17.11)

  /// Przełącznik „Prepare updates in the background” (brak wpisu = włączony).
  var prepareInBackground: Bool {
    get { BackgroundUpdateSettings.enabled(UserDefaults.standard.object(forKey: BackgroundUpdateSettings.defaultsKey)) }
    set {
      UserDefaults.standard.set(newValue, forKey: BackgroundUpdateSettings.defaultsKey)
      log("aktualizacje-git: w tle \(newValue ? "włączone" : "wyłączone")")
      changed()
      if newValue { considerBackgroundBuild() }
    }
  }

  /// Stan z dysku: `przygotowanie.json` + `gotowa/gotowa.json` + commit tej aplikacji.
  func refreshBackgroundState() {
    let fm = FileManager.default
    let record = fm.contents(atPath: GitUpdatePaths.prepareRecord(stateDir)).flatMap(PrepareRecord.decode)
    let meta = fm.contents(atPath: GitUpdatePaths.preparedMeta(stateDir)).flatMap(PreparedMeta.decode)
    let lock = (stateDir as NSString).appendingPathComponent("blokada/pid")
    let raw = BackgroundUpdateState.resolve(record: record, meta: meta, installed: buildCommit, pidAlive: { pid in
      guard kill(pid, 0) == 0 || errno == EPERM else { return false }
      return PreparedCheck.preparingAlive(pid: pid, lockPid: try? String(contentsOfFile: lock, encoding: .utf8),
                                          command: GitUpdater.command(of: pid))
    })
    // M1: „ready” dopiero po `--sprawdz-gotowa` (katalog nasz, podpis, commit, suma) — sam gotowa.json nie wystarczy.
    if case let .ready(t, _, _) = raw, t != verifiedTarget { verifyPrepared(t) }
    let s = BackgroundUpdateState.gated(raw, verifiedTarget: verifiedTarget)
    if s != backgroundState {
      backgroundState = s
      log("aktualizacje-git: stan w tle \(GitUpdater.stateClass(s))")
      changed()
    }
    if s.isPreparing { followBackground() } else { backgroundTimer?.invalidate(); backgroundTimer = nil }
    askRestartIfDue()
  }

  /// Commit gotowej wersji potwierdzony przez `--sprawdz-gotowa` (w pamięci; po restarcie aplikacji sprawdzany od nowa).
  private var verifiedTarget: String?
  private var verifying: String?

  private func verifyPrepared(_ target: String) {
    guard verifying != target else { return }
    verifying = target
    run(["--sprawdz-gotowa", "--aplikacja", Bundle.main.bundlePath], timeoutMs: 60_000) { [weak self] text, _ in
      guard let self else { return }
      self.verifying = nil
      let ok = PreparedCheck.parse(text)
      log("aktualizacje-git: gotowa wersja \(ok == target ? "potwierdzona" : "odrzucona")")
      if ok == target { self.verifiedTarget = target; self.refreshBackgroundState() }
    }
  }

  /// `ps -o command= -p <pid>` (m1: czy PID to wciąż aktualizator).
  static func command(of pid: Int32) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-o", "command=", "-p", String(pid)]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    p.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  }

  static func stateClass(_ s: BackgroundUpdateState) -> String {
    switch s {
    case .idle: return "idle"
    case .preparing: return "preparing"
    case .ready: return "ready"
    case let .failed(_, cls, _, _, _): return "failed (\(cls))"
    }
  }

  private func followBackground() {
    guard backgroundTimer == nil else { return }
    let t = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.refreshBackgroundState() }
    RunLoop.main.add(t, forMode: .common)
    backgroundTimer = t
  }

  /// Po sprawdzeniu (i po włączeniu przełącznika): budować samemu? Decyzja w `BackgroundBuildPolicy`.
  func considerBackgroundBuild() {
    guard enabled else { return }
    let d = BackgroundBuildPolicy.decide(enabled: prepareInBackground, check: lastCheck, state: backgroundState,
                                         updaterBusy: busy, power: GitUpdater.power(), now: Date())
    guard case let .build(target) = d else {
      if case let .skip(r) = d, r != .nothingNew, r != .disabled { log("aktualizacje-git: w tle pominięte (\(r))") }
      return
    }
    startBackgroundBuild(target: target)
  }

  /// Odłączony `--przygotuj --w-tle` (bez okna; przeżywa zamknięcie aplikacji, blokada skryptu pilnuje „jedna naraz”).
  private func startBackgroundBuild(target: String) {
    let logFile = GitUpdatePaths.log(home: paths.home, at: Date())
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      let env = self.environment()
      DispatchQueue.main.async {
        do {
          let copy = try self.prepareRun(logPath: logFile, env: env)
          let argv = ["/bin/bash", copy, "--przygotuj", "--w-tle", "--aplikacja", Bundle.main.bundlePath, "--log", logFile]
          let (pid, err) = GitUpdater.spawnDetached(argv, env: env)
          guard let pid else { log("aktualizacje-git: w tle błąd startu (errno \(err))"); return }
          log("aktualizacje-git: w tle przygotowuję \(String(target.prefix(7)))")
          // Sprzątanie zombie: proces jest dzieckiem tej aplikacji, choć w osobnej sesji.
          DispatchQueue.global(qos: .utility).async { var st: Int32 = 0; _ = waitpid(pid, &st, 0) }
          self.backgroundState = .preparing(target: target, since: Date())
          self.changed()
          self.followBackground()
        } catch {
          log("aktualizacje-git: w tle błąd przygotowania katalogu")
        }
      }
    }
  }

  /// „Restart now”: podmiana na wersję przygotowaną w tle. `busyAsked` = pytanie o agentów już padło (bez drugiego).
  func restartToUpdate(busyAsked: Bool = true) {
    guard enabled, backgroundState.isReady else { return }
    install(mode: "--podmien", busyAsked: busyAsked)
  }

  /// „Go back to the previous version”: ostatnia kopia z ~/modularOS-kopie/ tą samą drogą (podpis kopii sprawdzony).
  func restorePrevious(busyAsked: Bool = true) {
    guard enabled else { return }
    install(mode: "--przywroc", busyAsked: busyAsked)
  }

  private func install(mode: String, busyAsked: Bool) {
    UpdateCardPresenter.shared.dismiss()
    if let i = GitUpdater.sources.install { i(mode, busyAsked); return }
    startInstall(mode: mode, busyAsked: busyAsked)
  }

  /// Kandydat do powrotu (`--kopia`, tylko odczyt); nil = brak kopii (przycisk niedostępny).
  func restoreCandidate(_ done: @escaping (RestoreCandidate?) -> Void) {
    guard enabled else { done(nil); return }
    let done = WindowRegistry.shared.carrying(done)            // okno po odczycie z zamiarem z chwili kliknięcia
    run(["--kopia", "--aplikacja", Bundle.main.bundlePath], timeoutMs: 20_000) { text, _ in done(RestoreCandidate.parse(text)) }
  }

  /// Zasilanie: tryb oszczędzania energii, bateria i jej poziom (IOPowerSources).
  static func power() -> PowerState {
    var p = PowerState(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return p }
    if let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
      p.onBattery = src == kIOPSBatteryPowerValue
    }
    let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
    for ps in list {
      guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
            let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
      p.batteryPercent = cur * 100 / max
      break
    }
    return p
  }

  // MARK: pytanie o restart, menu, powrót (17.11, część 2)

  /// Pozycja menu z akcją `updateApp`: gotowa → pytanie o restart, porażka w tle → szczegóły, inaczej potwierdzenie.
  func menuAction() {
    switch backgroundState {
    case .ready: showRestartPrompt()
    case let .failed(_, cls, sentence, _, log) where prepareInBackground:
      logPath = log ?? ""
      let lines = (log.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "")
        .split(separator: "\n").suffix(60).map { GitUpdateLine.clean(String($0)) }
      show(.failed(sentence: sentence ?? GitUpdateCopy.sentence(errorClass: cls), errorClass: cls, log: logPath, lines: lines))
    default: showConfirm()
    }
  }

  /// Ile agentów pracuje i czeka: menu paska (`MenuAgents`) + migawka usługi (`Relaunch.busyProbe`).
  private func impact(_ done: @escaping (RestartImpact) -> Void) {
    let done = WindowRegistry.shared.carrying(done)            // okno po odpowiedzi usługi z zamiarem z tej chwili
    if let i = GitUpdater.sources.impact { i(done); return }
    let a = StatusMenu.shared.agents
    let working = a?.workingMine ?? 0, waiting = (a?.waitingMine ?? 0) + (a?.waitingOthers ?? 0)
    guard let probe = Relaunch.busyProbe else { done(.make(working: working, waitingAgents: waiting, busy: nil)); return }
    probe { snap in DispatchQueue.main.async { done(.make(working: working, waitingAgents: waiting, busy: snap)) } }
  }

  /// Okno pytania (klik w menu, w powiadomienie albo w About). `activate: false` = bez kradzieży fokusu.
  func showRestartPrompt(activate: Bool = true) {
    guard case let .ready(_, n, _) = backgroundState else { return }
    impact { [weak self] i in
      guard let self else { return }
      self.model.changes = self.changesForReady()
      self.model.screen = .restart(.update(changes: n, impact: i))
      if activate { self.showWindow() } else { self.showWindowQuietly() }
    }
  }

  /// Tytuły zmian gotowej wersji (z ostatniego sprawdzenia, gdy dotyczyło tej samej wersji) do okna pytania.
  private func changesForReady() -> [String] {
    guard case let .ready(t, _, _) = backgroundState, let c = lastCheck, let ct = c.target, t.hasPrefix(ct) || ct.hasPrefix(t)
    else { return [] }
    return c.titles
  }

  /// Gotowa wersja: zapytaj od razu, także gdy agenci pracują — raz na wersję do następnego uruchomienia albo 24 h
  /// (`RestartPromptPolicy`). Pytanie staje jako karta pod wcięciem (10 s, tylko mysz); gdy karta nie może stanąć
  /// (widget zajęty albo ekran bez wcięcia) — powiadomienie systemowe z Restart now / Later, a bez niego ciche okno.
  /// Samo pokazanie pytania liczy się jak „Later”: zignorowane pytanie wraca dopiero po 24 h albo po restarcie
  /// aplikacji, nie co 15 min.
  func askRestartIfDue() {
    guard enabled, !running, case let .ready(t, n, _) = backgroundState else { return }
    guard UpdateTrack.status(lastCheck) != .devBuild else { return }   // build deweloperski: nie pytamy
    guard RestartPromptPolicy.shouldAsk(readyTarget: t, later: loadLater(), launchedAt: launchedAt, now: GitUpdater.sources.now()) else { return }
    saveLater(t)
    log("aktualizacje-git: pytanie o restart")
    impact { [weak self] i in
      guard let self else { return }
      let p = RestartPrompt.update(changes: n, impact: i)
      self.notifiedImpact = i
      if UpdateCardPresenter.shared.show(UpdateCardContent.make(p), then: { [weak self] e in self?.cardChose(e, shown: i) }) {
        return
      }
      self.notify(p) { delivered in
        if !delivered { self.model.changes = self.changesForReady(); self.model.screen = .restart(p); self.showWindowQuietly() }
      }
    }
  }

  /// Skutek karty pod wcięciem. Restart tylko po kliknięciu „Restart now”; termin niczego nie robi.
  private func cardChose(_ e: UpdateCardEffect, shown: RestartImpact) {
    switch e {
    case .expired: log("aktualizacje-git: karta zniknęła po terminie")
    case .later: if case let .ready(t, _, _) = backgroundState { saveLater(t) }
    case .openWindow: showRestartPrompt()
    case .restart:
      // Karta mogła stać dłużej (kursor nad nią): praca liczona od nowa; przybyło coś do przerwania = okno pytania.
      impact { [weak self] now in
        guard let self else { return }
        switch RestartPromptPolicy.cardRestart(shown: shown, now: now) {
        case .restart: self.restartToUpdate(busyAsked: true)
        case .ask: self.showRestartPrompt()
        }
      }
    }
  }

  private func loadLater() -> RestartLater? {
    GitUpdater.sources.defaults.data(forKey: RestartPromptPolicy.defaultsKey).flatMap { try? JSONDecoder().decode(RestartLater.self, from: $0) }
  }

  private func saveLater(_ target: String) {
    if let d = try? JSONEncoder().encode(RestartLater(target: target, at: GitUpdater.sources.now())) {
      GitUpdater.sources.defaults.set(d, forKey: RestartPromptPolicy.defaultsKey)
    }
  }

  /// Zdanie o agentach z chwili wysłania powiadomienia; nil = powiadomienie z poprzedniego uruchomienia.
  private var notifiedImpact: RestartImpact?

  // Powiadomienie systemowe: kategoria z dwoma przyciskami; klik w treść = okno pytania.
  private static let category = "modularos.update.ready"
  private static let actionRestart = "restart-now"
  private static let actionLater = "later"

  private func notify(_ p: RestartPrompt, delivered: @escaping (Bool) -> Void) {
    if let n = GitUpdater.sources.notify { n(p, delivered); return }
    let c = UNUserNotificationCenter.current()
    c.delegate = self
    c.setNotificationCategories([UNNotificationCategory(
      identifier: GitUpdater.category,
      actions: [UNNotificationAction(identifier: GitUpdater.actionRestart, title: p.confirm, options: []),
                UNNotificationAction(identifier: GitUpdater.actionLater, title: p.cancel, options: [])],
      intentIdentifiers: [])])
    c.requestAuthorization(options: [.alert]) { granted, _ in
      guard granted else { DispatchQueue.main.async { delivered(false) }; return }
      let content = UNMutableNotificationContent()
      content.title = p.title
      content.body = p.notificationBody
      content.categoryIdentifier = GitUpdater.category
      c.add(UNNotificationRequest(identifier: GitUpdater.category, content: content, trigger: nil)) { err in
        DispatchQueue.main.async { delivered(err == nil) }
      }
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    defer { completionHandler() }
    // Klik w powiadomienie to gest człowieka: okno, które z niego wynika, wychodzi nad okna innych aplikacji (zamiar
    // niesiony też przez odpowiedź `impact`).
    let notice = { (body: @escaping () -> Void) in
      DispatchQueue.main.async {
        WindowRegistry.shared.noteInput(.notification)        // krótkie ogony asynchroniczne (Multiplayer) też
        WindowRegistry.shared.raising(.gesture, source: .notification, body)
      }
    }
    // Centrum powiadomień ma jednego delegata: klik w powiadomienie Multiplayera idzie do jego obsługi.
    if response.notification.request.content.categoryIdentifier == MultiplayerNotices.category {
      notice { MultiplayerNotices.shared.open(response) }
      return
    }
    guard response.notification.request.content.categoryIdentifier == GitUpdater.category else { return }
    notice { [self] in
      switch response.actionIdentifier {
      case GitUpdater.actionRestart:
        // M2: powiadomienie mogło wisieć godzinami — stan liczony od nowa; nowa praca do przerwania = okno pytania.
        impact { [self] now in
          switch RestartPromptPolicy.notificationRestart(sent: notifiedImpact, now: now) {
          case .restart: restartToUpdate(busyAsked: true)
          case .ask: showRestartPrompt()
          }
        }
      case GitUpdater.actionLater: if case let .ready(t, _, _) = backgroundState { saveLater(t) }
      default: showRestartPrompt()
      }
    }
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    let cat = notification.request.content.categoryIdentifier
    completionHandler(cat == GitUpdater.category || cat == MultiplayerNotices.category ? [.banner] : [])
  }

  /// „Go back to the previous version” (About): kandydat z `--kopia`, pytanie o restart z agentami, potem `--przywroc`.
  func askGoBack() {
    restoreCandidate { [weak self] c in
      guard let self else { return }
      guard let c else {
        self.show(.message(title: BackgroundUpdateCopy.goBack, text: GitUpdateCopy.sentence(errorClass: "brak-kopii")))
        return
      }
      self.impact { i in self.show(.restart(.goBack(c, impact: i))) }
    }
  }

  /// Okno bez aktywowania aplikacji: na wierzchu, ale fokus zostaje tam, gdzie pracuje właściciel.
  private func showWindowQuietly() {
    if window == nil {
      let w = GitUpdater.makeWindow(model: model) { [weak self] a in self?.perform(a) }
      w.delegate = self
      w.center()
      window = w
    }
    window?.level = .normal                                // m5: na wierzchu raz, nie ponad pracą na stałe
    window?.stageFrontRegardless()
  }

  // MARK: linia w widgecie po fakcie

  /// Po udanej aktualizacji: linia czeka w UserDefaults, aż widget ją przyjmie (spoczynek, nic rozłożonego).
  private func queueWidgetLine(_ o: GitUpdateOutcome) {
    guard let t = UpdatedLine.text(o) else { return }
    UserDefaults.standard.set(t, forKey: UpdatedLine.pendingKey)
    deliverWidgetLine(attempt: 0)
  }

  /// Co 5 s przez 10 min: widget przyjmuje linię tylko w spoczynku (`WidgetController.offerUpdateLine`).
  private func deliverWidgetLine(attempt: Int) {
    guard let t = UserDefaults.standard.string(forKey: UpdatedLine.pendingKey) else { return }
    if WidgetController.shared.offerUpdateLine(t) {
      UserDefaults.standard.removeObject(forKey: UpdatedLine.pendingKey)
      log("aktualizacje-git: linia w widgecie pokazana")
      return
    }
    guard attempt < 120 else { return }                    // zostaje w UserDefaults: następne uruchomienie
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.deliverWidgetLine(attempt: attempt + 1) }
  }

  // MARK: wynik po restarcie

  private func showOutcomeIfAny() {
    let p = GitUpdatePaths.outcome(stateDir)
    guard let d = FileManager.default.contents(atPath: p) else { return }
    let shown = GitUpdatePaths.shown(stateDir)
    try? FileManager.default.removeItem(atPath: shown)
    try? FileManager.default.moveItem(atPath: p, toPath: shown)
    guard let o = GitUpdateOutcome.decode(d) else { return }
    outcome = o
    if o.ok {
      log("aktualizacje-git: po aktualizacji (wtyczka \(o.offersPlugin ? "do decyzji" : "bez zmian"))")
      try? FileManager.default.removeItem(atPath: GitUpdatePaths.prepared(stateDir))   // stara gotowa nieaktualna
      GitUpdater.sources.defaults.removeObject(forKey: RestartPromptPolicy.defaultsKey)
      // 17.11: w trybie w tle po fakcie tylko linia w widgecie; okno tylko, gdy jest decyzja (wtyczka Obsidiana).
      if prepareInBackground {
        queueWidgetLine(o)
        if o.offersPlugin { show(.done(o, plugin: .offered)) }
      } else {
        show(.done(o, plugin: o.offersPlugin ? .offered : nil))
      }
    } else {
      log("aktualizacje-git: poprzednia aktualizacja nieudana (\(o.errorClass ?? "-"))")
      let lines = (o.log.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "")
        .split(separator: "\n").suffix(60).map { GitUpdateLine.clean(String($0)) }
      logPath = o.log ?? ""
      failed(sentence: o.sentence ?? GitUpdateCopy.sentence(errorClass: o.errorClass), cls: o.errorClass ?? "inny",
             lines: lines)
    }
  }

  private func updatePlugin() {
    guard let o = outcome else { return }
    model.screen = .done(o, plugin: .running)
    run(["--wtyczka", "--aplikacja", Bundle.main.bundlePath], timeoutMs: 60_000) { [weak self] text, code in
      guard let self else { return }
      var p = GitUpdateProgress()
      text.split(separator: "\n").forEach { p.consume(String($0)) }
      let state: GitUpdatePluginState
      if p.finished == "gotowe" { state = .done(GitUpdateCopy.pluginDone) }
      else if p.finished == "aktualna" { state = .done(GitUpdateCopy.pluginSame) }
      else { state = .failed(p.sentence ?? GitUpdateCopy.sentence(errorClass: p.errorClass)) }
      log("aktualizacje-git: wtyczka \(p.finished ?? p.errorClass ?? "kod-\(code)")")
      self.model.screen = .done(o, plugin: state)
    }
  }

  // MARK: okno

  private func failed(sentence: String, cls: String, lines: [String]) {
    show(.failed(sentence: sentence, errorClass: cls, log: logPath, lines: lines))
  }

  private func show(_ s: GitUpdateScreen) {
    model.screen = s
    showWindow()
  }

  private func showWindow() {
    if window == nil {
      let w = GitUpdater.makeWindow(model: model) { [weak self] a in self?.perform(a) }
      w.delegate = self
      w.center()
      window = w
    }
    window?.level = .normal
    guard let w = window else { return }
    if let s = GitUpdater.sources.showWindow { s(w) } else { WindowRegistry.shared.show(w, kind: .update) }
  }

  /// Okno aktualizacji (też dla uprzęży próby): okno w prostym stylu ze standardowym paskiem tytułu, szerokość
  /// `GitUpdateView.width`, wysokość = treść (gospodarz dopasowuje okno przy każdej zmianie ekranu, górna krawędź
  /// stoi). Klawiatura okna z `GitUpdatePanel` (tylko `esc` i ⌘W).
  static func makeWindow(model: GitUpdateModel, perform: @escaping (GitUpdateAction) -> Void) -> NSWindow {
    let w = GitUpdatePanel(contentRect: NSRect(x: 0, y: 0, width: GitUpdateView.width, height: 300),
                           styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    w.title = GitUpdateCopy.windowTitle
    // Tytuł stoi raz, w treści (jak w arkuszu Learn); nazwa okna zostaje dla menu Window i VoiceOver.
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .black
    w.appearance = NSAppearance(named: .darkAqua)
    w.isReleasedWhenClosed = false
    w.tabbingMode = .disallowed
    w.model = model
    w.perform = perform
    let host = ClassicFitHostingView(rootView: GitUpdateRoot(model: model, perform: perform, close: { [weak w] in w?.close() }))
    host.sizingOptions = [.intrinsicContentSize]
    w.contentView = host
    w.setContentSize(host.fittingSize)
    return w
  }

  func windowWillClose(_ notification: Notification) { window = nil }

  // Odczyt dla uprzęży próby (scripts/test-aktualizacja-e2e.sh): bieżący ekran i okno.
  var currentScreen: GitUpdateScreen { model.screen }
  var currentWindow: NSWindow? { window }

  /// Akcje przycisków okna (uprząż próby woła to samo, co przycisk: `perform(.update)`).
  func perform(_ a: GitUpdateAction) {
    switch a {
    case .update: startUpdate()
    case .notNow, .hide, .close: window?.close()
    case .cancel:
      cancelUpdate()
    case let .copy(t):
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(t, forType: .string)
    case let .showLog(p): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    case .updatePlugin: updatePlugin()
    case .restartNow:
      guard case let .restart(p) = model.screen else { return }
      if p.kind == .update { restartToUpdate(busyAsked: true) } else { restorePrevious(busyAsked: true) }
    case .later:
      if case let .restart(p) = model.screen, p.kind == .update, case let .ready(t, _, _) = backgroundState { saveLater(t) }
      window?.close()
    }
  }
}
