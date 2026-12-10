// Ponowne uruchomienie aplikacji (K0-30, D3 v2 §3.1; WP2-07) — następca dawnego `exit(75)` + KeepAlive launchd.
// `Relaunch.now(reason:target:)`: (1) gdy w demonie są zadania w toku albo oczekujące decyzje → pytanie „N zadań
// w toku — przerwać?”; (2) zwolnienie blokady jednej instancji; (3) `posix_spawn` z `POSIX_SPAWN_SETSID`
// odłączonego `/bin/sh`, który czeka na wyjście tego procesu i dopiero wtedy wykonuje `open <bundel>` (argv
// z `MOCore/App/RelaunchCommand.swift`, dane wyłącznie w argv); (4) `NSApp.terminate` — zwykła ścieżka zamknięcia
// z zatrzymaniem demona, bez drugiego pytania o pracę w toku. Używane przy zgodzie Monitorowania wejścia (H-D3-04),
// zgodzie Nagrywania ekranu (K0-21, WP2-27) i po przeniesieniu do Aplikacji (K0-02). Tylko wątek główny.
import Cocoa
import MOCore

enum RelaunchReason: String {
  case inputMonitoring = "input-monitoring"
  case screenRecording = "screen-recording"
  case moveToApplications = "move-to-applications"
  /// Zmiana trybu aplikacji na `device` albo z niego (UX1 P2: sterownik modułu startuje tylko przy starcie).
  case modeChange = "mode-change"
}

enum Relaunch {
  /// Liczniki pracy w toku (AppDelegate: `DaemonClient.busySnapshot`); nil = demona nie ma, nic nie jest w toku.
  static var busyProbe: ((@escaping (BusySnapshot) -> Void) -> Void)?
  /// Tuż przed `NSApp.terminate` (AppDelegate: zamknięcie bez drugiego pytania o pracę w toku).
  static var willTerminate: (() -> Void)?

  private static var inProgress = false

  /// Ta sama kopia: bundel `.app` przez `open`, binarka z `.build/` wprost (z tymi samymi argumentami).
  static var currentTarget: RelaunchTarget {
    let b = Bundle.main.bundleURL
    if b.pathExtension.lowercased() == "app" { return .bundle(b.path) }
    return .executable(Bundle.main.executablePath ?? CommandLine.arguments[0], Array(CommandLine.arguments.dropFirst()))
  }

  /// `completion(false)` = nie uruchomiono ponownie (anulowane pytanie albo błąd `posix_spawn`); proces działa dalej.
  static func now(reason: RelaunchReason, target: RelaunchTarget = currentTarget, askIfBusy: Bool = true,
                  completion: ((Bool) -> Void)? = nil) {
    guard !inProgress else { completion?(false); return }
    inProgress = true
    // Zamiar z tej chwili (klik w menu, „Restart” na karcie, stoper zgody): pytanie i alert błędu przychodzą później.
    let intent = WindowRegistry.shared.intent()
    let go = { WindowRegistry.shared.raising(intent) { proceed(reason, target, completion) } }
    guard askIfBusy, let probe = busyProbe else { go(); return }
    probe { snap in
      DispatchQueue.main.async {
        var confirmed = true
        if snap.total > 0 { WindowRegistry.shared.raising(intent) { confirmed = confirm(snap) } }
        if !confirmed {
          inProgress = false
          log("lifecycle.relaunch \(reason.rawValue) odłożone (praca w toku)")
          completion?(false)
          return
        }
        go()
      }
    }
  }

  private static func proceed(_ reason: RelaunchReason, _ target: RelaunchTarget, _ completion: ((Bool) -> Void)?) {
    SingleInstance.release()
    let argv = RelaunchCommand.argv(waitingFor: getpid(), target: target)
    let (pid, err) = spawnDetached(argv)
    guard let pid else {
      log("lifecycle.relaunch \(reason.rawValue) nieudane: posix_spawn errno=\(err)")
      if case .busy = SingleInstance.acquire() { log("lifecycle.relaunch blokada przejęta przez inną kopię") }
      inProgress = false
      let a = NSAlert()
      a.messageText = L10n.t("relaunch.failed.title", "Couldn't restart modularOS")
      a.informativeText = L10n.t("relaunch.failed.body", "Quit modularOS and open it again from the Applications folder.")
      Modals.run(a, .relaunchFailed)
      completion?(false)
      return
    }
    log("lifecycle.relaunch \(reason.rawValue): proces \(pid) uruchomi moduleONE po wyjściu")
    willTerminate?()
    completion?(true)
    terminateOutsideMainQueue()
  }

  /// `NSApp.terminate` z pętli zdarzeń, nigdy z wnętrza bloku kolejki głównej. `applicationShouldTerminate` zwraca
  /// `.terminateLater`, a odpowiedź (`replyTerminate`, zabezpieczenie 10 s) przychodzi przez `DispatchQueue.main`.
  /// Wywołane z bloku tej kolejki (`busyProbe` → `main.async`, źródło SIGTERM na `.main`) `terminate` kręci
  /// zagnieżdżoną pętlę, ale kolejka główna jest w trakcie opróżniania i kolejnych bloków nie wykona: demon się
  /// zatrzymuje, proces zostaje na zawsze, a `inProgress` blokuje każde następne „Restart to apply”
  /// (próbka: `Relaunch.proceed` → `-[NSApplication terminate:]` → `_shouldTerminate` → `nextEventMatchingMask`).
  static func terminateOutsideMainQueue() {
    RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// „N zadań w toku — przerwać?” (D3 §3.1 pkt 1 Relaunch). true = uruchom ponownie mimo to.
  private static func confirm(_ s: BusySnapshot) -> Bool {
    let a = NSAlert()
    a.messageText = L10n.t("relaunch.busy.title", "Restart modularOS?")
    a.informativeText = L10n.busyDescription(s)
    a.addButton(withTitle: L10n.t("relaunch.busy.confirm", "Restart"))
    a.addButton(withTitle: L10n.t("common.cancel", "Cancel"))
    return Modals.run(a, .relaunchBusy) == .alertFirstButtonReturn
  }

  /// Odłączony proces: nowa sesja (`POSIX_SPAWN_SETSID`), żadnych odziedziczonych deskryptorów poza `/dev/null`
  /// na 0–2 (`POSIX_SPAWN_CLOEXEC_DEFAULT`: ani blokady, ani rury stdin demona), minimalne środowisko.
  static func spawnDetached(_ argv: [String]) -> (pid: pid_t?, errno: Int32) {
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
    let cEnv: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
    defer { (cArgs + cEnv).forEach { free($0) } }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, argv[0], &actions, &attr, cArgs, cEnv)
    return rc == 0 ? (pid, 0) : (nil, rc)
  }
}
