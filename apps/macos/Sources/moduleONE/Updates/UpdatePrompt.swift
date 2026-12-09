// Pytanie przed restartem po aktualizacji przy pracy w toku i czekanie na bezczynność (WP2-21a; D3 v2 §13.8,
// D4 v2 §10.2, K0-07). Woła je wyłącznie `AppUpdater` (Updater.swift), gdy `RelaunchPolicy.decide` zwróci `.ask(N)`.
//
// `ask(count:snapshot:version:interrupt:whenIdle:later:)` — alert na ekranie głównym (K0-30, `WindowPlacement`):
// tytuł „Przerwać pracę w toku?”, treść = liczby z `L10n.busyDescription` (te same teksty co przy zamykaniu aplikacji
// i `Relaunch`: „2 zadania w toku zostaną przerwane; 1 oczekujące pytanie wróci do terminala.”) + zdanie
// o ponownym uruchomieniu z wersją. Przyciski (umowne „Teraz / Po zadaniach / Później”):
//   · „Zainstaluj, gdy skończą” — domyślny (Return; bezpieczny: nie przerywa pracy) → `whenIdle`;
//   · „Przerwij i zainstaluj” — oznaczony jako niszczący → `interrupt`;
//   · „Później” — Esc → `later` (instalacja odłożona; kropka i pozycja „Zainstaluj aktualizację…” w menu statusu).
// `installWhenIdle(poll:probe:progress:then:)` — co `poll` s (10 s) liczniki demona; `RelaunchPolicy.idleCheck` →
// `.install` woła `then` raz, `.wait` → `progress` (wiersz „Aktualizacje” w Stanie). Jeden zegar naraz;
// `cancelWaiting()` przy końcu sesji Sparkle i przed każdą instalacją. Tylko wątek główny.
//
// Teksty przez `L10n` (klucze `updates.prompt.*` w `Resources/pl.lproj/Localizable.strings`, WP2-wpiecie-3); teksty
// menu statusu (`updates.menu.*`) są w `App/StatusMenu.swift`, wiersza „Aktualizacje” (`updates.status.*`)
// w `Status/StatusModel.swift` (`StatusTexts`).
import Cocoa
import MOCore

enum UpdatePrompt {
  private static var waitTimer: Timer?
  private static var waitGen = 0

  /// Pytanie „Przerwać pracę w toku?” z liczbami pracy w toku. Dokładnie jeden z bloków zostaje wywołany.
  static func ask(count: Int, snapshot: BusySnapshot, version: String?, interrupt: @escaping () -> Void,
                  whenIdle: @escaping () -> Void, later: @escaping () -> Void) {
    let a = NSAlert()
    a.messageText = L10n.t("updates.prompt.title", "Stop the work in progress?")
    let busy = L10n.busyDescription(snapshot)
    let unknown = String(format: L10n.t("updates.prompt.busyUnknown", "Work in progress: %ld."), count)
    a.informativeText = [busy.isEmpty ? unknown : busy, relaunchText(version)].joined(separator: " ")
    let idle = a.addButton(withTitle: L10n.t("updates.prompt.whenIdle", "Install when they finish"))
    idle.keyEquivalent = "\r"
    let now = a.addButton(withTitle: L10n.t("updates.prompt.interrupt", "Stop and install"))
    now.hasDestructiveAction = true
    now.keyEquivalent = ""
    let laterButton = a.addButton(withTitle: L10n.t("updates.prompt.later", "Later"))
    laterButton.keyEquivalent = "\u{1b}"
    NSApp.activate()
    switch a.runModal() {
    case .alertFirstButtonReturn: whenIdle()
    case .alertSecondButtonReturn: interrupt()
    default: later()
    }
  }

  /// Zdanie o ponownym uruchomieniu (z wersją, gdy Sparkle ją podał).
  private static func relaunchText(_ version: String?) -> String {
    guard let v = version, !v.isEmpty else {
      return L10n.t("updates.prompt.relaunch", "Installing the update restarts modularOS.")
    }
    return String(format: L10n.t("updates.prompt.relaunchVersion", "Installing version %@ restarts modularOS."), v)
  }

  /// „Zainstaluj, gdy skończą”: co `poll` s sprawdzenie bezczynności; `then` raz, gdy `RelaunchPolicy.idleCheck`
  /// = `.install`. `probe` daje migawkę demona i to, czy własny demon działa.
  static func installWhenIdle(poll: TimeInterval, probe: @escaping (@escaping (BusySnapshot, Bool) -> Void) -> Void,
                              progress: @escaping (Int?) -> Void, then: @escaping () -> Void) {
    cancelWaiting()
    waitGen += 1
    let gen = waitGen
    let t = Timer(timeInterval: poll, repeats: true) { _ in
      probe { snap, running in
        guard gen == waitGen else { return }
        switch RelaunchPolicy.idleCheck(snap, daemonRunning: running) {
        case .install:
          cancelWaiting()
          log("updates: agents idle — installing")
          then()
        case let .wait(busy):
          progress(busy)
        }
      }
    }
    RunLoop.main.add(t, forMode: .common)
    waitTimer = t
  }

  /// Koniec czekania (sesja Sparkle zakończona, instalacja ruszyła albo nowe czekanie).
  static func cancelWaiting() {
    waitGen += 1
    waitTimer?.invalidate()
    waitTimer = nil
  }
}
