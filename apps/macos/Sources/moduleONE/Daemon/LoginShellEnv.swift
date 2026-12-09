// Środowisko z powłoki logowania dla demona i CLI demona (D3 v2 §3.1 pkt 5, D29; K0-03, K0-03b): jedno
// uruchomienie `/bin/zsh -lc` (limit 5 s) na proces aplikacji, wynik w pamięci; ponowny odczyt przy „Uruchom ponownie
// tablicę” w Stanie (`reload`). Parsowanie, lista dozwolona K0-03b i zapas są w MOCore (`LoginShellParse`,
// `LoginEnvPolicy`); tu tylko uruchomienie i pamięć. Pierwsze wywołanie blokuje do 5 s — nie z wątku głównego.
// Zapas (także przy pustym wyniku `env -0`, K0-03b) idzie do logu jako ostrzeżenie (`isWarning`, przedrostek
// „ostrzeżenie:” w `logDescription`), nie jako cichy sukces. W logu wyłącznie źródło i liczby (nigdy wartości
// zmiennych ani wyjście powłoki).
import Foundation
import MOCore

enum LoginShellEnv {
  private static let lock = NSLock()
  private static var cached: LoginShellResult?

  /// Wynik z pamięci albo pierwsza sonda. `language` (K0-13) wybiera `LANG` zapasowy.
  static func current(language: String = "pl") -> LoginShellResult {
    lock.lock()
    if let c = cached { lock.unlock(); return c }
    lock.unlock()
    return reload(language: language)
  }

  /// Nowa sonda (Stan: „Uruchom ponownie tablicę”).
  @discardableResult
  static func reload(language: String = "pl") -> LoginShellResult {
    let r = probe(language: language)
    lock.lock(); cached = r; lock.unlock()
    return r
  }

  private static func probe(language: String) -> LoginShellResult {
    let appEnv = ProcessInfo.processInfo.environment
    let home = NSHomeDirectory()
    let (start, end) = LoginShellParse.markers(token: LoginShellParse.token())
    let t0 = Date()
    let run = BoundedProcess.run(executable: LoginShellParse.shell, arguments: LoginShellParse.arguments(start: start, end: end),
                                 environment: LoginEnvPolicy.probeBaseEnv(appEnv), cwd: home,
                                 timeoutMs: LoginShellParse.timeoutMs, until: Data(end.utf8))
    let result = LoginShellParse.result(of: run, start: start, end: end, home: home, language: language)
    log("login-env: \(result.logDescription), \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    return result
  }
}
