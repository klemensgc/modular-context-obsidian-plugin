// Zmienne agenta w środowisku aplikacji (ODMOWY). Aplikacja otwarta
// `open` z powłoki agenta (Claude Code, Codex, terminal wtyczki) dostaje od macOS środowisko tej powłoki: `CLAUDECODE=1`,
// `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_SESSION_ID`, `MC_TERMINAL_ID`… Bez sprzątania dziedziczyłyby je procesy potomne
// (sonda powłoki logowania, silnik instalatora, eksport raportu, sterownik ekranu), a `CLAUDE_CODE_*` przechodzi listę
// K0-03b do demona. Usuwamy więc ze środowiska PROCESU (unsetenv) te zmienne, po których demon i hooki rozpoznają
// agenta albo wiążą sesję z terminalem — tak, żeby aplikacja z terminala zachowywała się jak otwarta z Findera.
// Uwaga: `ps -E` pokazuje środowisko z chwili `exec`, więc unsetenv NIE zmienia tego, co widzi peer guard demona o samym
// procesie aplikacji — to załatwia wyjątek dla pidu nadzorcy w demonie (`peer-guard.ts`). W logu wyłącznie nazwy.
import Foundation

public enum AgentEnvironment {
  /// Nazwy dokładne: znacznik sesji Claude Code i zmienne wiązania sesji z terminalem (hooki: `hooks/table.ts` ENV_VARS).
  public static let exact: Set<String> = ["CLAUDECODE", "MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM"]
  /// Przedrostki: Claude Code (`CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_SESSION_ID`…), terminal wtyczki, Codex.
  public static let prefixes = ["CLAUDE_CODE_", "MC_TERM_", "CODEX_"]

  public static func isAgentKey(_ name: String) -> Bool {
    exact.contains(name) || prefixes.contains { name.hasPrefix($0) && name.count > $0.count }
  }

  /// Nazwy zmiennych agenta w `env`, posortowane.
  public static func agentKeys(in env: [String: String]) -> [String] {
    env.keys.filter(isAgentKey).sorted()
  }

  /// Czy env niesie znaczniki, po których peer guard demona (`envHasAgent`) uznaje proces za agenta.
  public static func guardVisible(_ env: [String: String]) -> Bool {
    env["CLAUDECODE"] == "1" || env["CLAUDE_CODE_ENTRYPOINT"] != nil
  }

  /// Usuwa zmienne agenta ze środowiska procesu; zwraca usunięte nazwy. `unset` wstrzykiwane w testach.
  @discardableResult
  public static func scrub(env: [String: String] = ProcessInfo.processInfo.environment,
                           unset: (String) -> Void = { _ = unsetenv($0) }) -> [String] {
    let keys = agentKeys(in: env)
    keys.forEach(unset)
    return keys
  }

  /// Jedna linia do dziennika aplikacji (same nazwy, nigdy wartości); nil = nic nie usunięto.
  public static func logLine(removed: [String], guardVisible: Bool) -> String? {
    guard !removed.isEmpty else { return nil }
    return "środowisko: start z powłoki agenta — usunięto \(removed.count) zmiennych (\(removed.joined(separator: ", ")))"
      + (guardVisible ? "; był znacznik peer guard (CLAUDECODE/ENTRYPOINT), demon przepuszcza pid nadzorcy" : "")
  }
}
