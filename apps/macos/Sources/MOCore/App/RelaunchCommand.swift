// Polecenie ponownego uruchomienia aplikacji (K0-30, D3 v2 §3.1 „App/Relaunch.swift”; WP2-07). Aplikacja nie może
// uruchomić nowej kopii sama, póki trzyma blokadę jednej instancji, a po wyjściu nie ma już kto jej uruchomić —
// więc przed `NSApp.terminate` zostawia odłączony `/bin/sh`, który czeka, aż jej pid zniknie, i dopiero wtedy wykonuje
// `/usr/bin/open <bundel>` (albo samą binarkę w trybie deweloperskim). Używane przy zgodzie Monitorowania wejścia
// (H-D3-04), zgodzie Nagrywania ekranu (K0-21, H-D3-15) i po przeniesieniu do Aplikacji (K0-02).
//
// Skrypt jest stałą bez żadnych danych: pid, limit czekania, program i jego argumenty idą wyłącznie w argv
// (`sh -c <skrypt> sh <pid> <limit> <program> [argumenty…]`), więc spacje, cudzysłowy, `$(…)` i średniki w ścieżce
// bundla nie są nigdy interpretowane przez powłokę (D3 §3.1: „dane wyłącznie w argv, nigdy w treści skryptu”).
// Odstępstwo od dosłownego skryptu D3 (świadome): limit czekania — gdy stara kopia nie zniknie w 60 s (zamknięcie
// przerwane), skrypt kończy się kodem 75 bez uruchamiania drugiej kopii obok żywej (blokada jest już zwolniona),
// oraz pauza 0,3 s po wyjściu, żeby LaunchServices zdążył wyrejestrować zakończony proces przed `open`.
import Foundation

/// Co uruchomić po wyjściu.
public enum RelaunchTarget: Equatable, Sendable {
  /// Bundel `.app` przez LaunchServices (`/usr/bin/open <ścieżka>`).
  case bundle(String)
  /// Binarka spoza bundla (tryb deweloperski: `.build/…/moduleONE`) z argumentami.
  case executable(String, [String])
}

public enum RelaunchCommand {
  public static let shell = "/bin/sh"
  public static let opener = "/usr/bin/open"
  /// Krok czekania na wyjście starej kopii (s, jako tekst dla `/bin/sleep`).
  public static let pollInterval = "0.2"
  /// Domyślny limit czekania w krokach (300 × 0,2 s = 60 s).
  public static let defaultMaxWaitTicks = 300
  /// Kod wyjścia skryptu, gdy stara kopia nie zniknęła w limicie.
  public static let waitTimeoutExit: Int32 = 75

  /// Treść skryptu `sh -c` — stała: `$1` pid, `$2` limit kroków, dalej program i jego argumenty.
  public static let script = #"p="$1"; n="$2"; shift 2; i=0; while /bin/kill -0 "$p" 2>/dev/null; do i=$((i+1)); if [ "$i" -gt "$n" ]; then exit 75; fi; /bin/sleep 0.2; done; /bin/sleep 0.3; exec "$@""#

  /// Pełne argv odłączonego procesu (pierwszy element = program do `posix_spawn`). `opener` podmieniają tylko testy.
  public static func argv(waitingFor pid: Int32, target: RelaunchTarget, maxWaitTicks: Int = defaultMaxWaitTicks,
                          opener: String = opener) -> [String] {
    var out = [shell, "-c", script, "sh", String(pid), String(max(1, maxWaitTicks))]
    switch target {
    case let .bundle(path): out += [opener, path]
    case let .executable(path, args): out += [path] + args
    }
    return out
  }
}
