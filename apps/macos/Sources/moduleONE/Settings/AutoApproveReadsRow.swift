// Settings › Agents: przełącznik automatycznej zgody na samo czytanie plików. Domyślnie wyłączony. Regułę stosuje
// usługa (core/read-auto-approve.ts): Read, Glob, Grep i LS wewnątrz katalogu projektu sesji, bez plików wyglądających
// na sekret, nigdy Bash, sieć, narzędzia MCP ani sesja omijająca zgody. Zmiana idzie trasą ustawień usługi, którą
// przyjmuje wyłącznie człowiek. Wiersz jest czystą funkcją: stan + akcja zapisu → wiersz.
import MOCore

enum AutoApproveReadsRow {
  static let id = "autoApproveReads"
  static let label = "Approve file reads automatically"
  static let help = "Claude Code may read, search and list files inside the session's project without asking. "
    + "Never shell commands, the web, MCP tools, files outside the project or files that look like keys and passwords."

  /// Wiersz przełącznika; `set` zapisuje nową wartość w ustawieniach usługi.
  static func item(on: Bool, _ set: @escaping (Bool) -> Void) -> SettingsItem {
    SettingsRows.toggle(id, label, on, help: help, set)
  }
}
