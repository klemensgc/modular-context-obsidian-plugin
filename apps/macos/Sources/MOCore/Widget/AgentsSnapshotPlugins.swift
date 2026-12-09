// Migawka agentów po przełącznikach dodatków. Wyłączony Codex = żadnego wiersza Codexa we wcięciu, w liście
// i w menu paska: wiersz z `provider == "codex"` znika razem z jego alarmami, oknami pytań, zamykaniem
// i miejscem na listach `mine`. Filtr stoi w jednym miejscu przyjęcia migawki (widget i zapasowy odczyt menu).
import Foundation

public extension AgentsSnapshot {
  /// Migawka bez wierszy dodatków, które są wyłączone. `codex: true` zwraca ją bez zmian.
  func withPlugins(codex: Bool) -> AgentsSnapshot {
    guard !codex else { return self }
    let hidden = Set(agents.filter { $0.provider == "codex" }.map(\.id))
    guard !hidden.isEmpty else { return self }
    var s = self
    s.agents.removeAll { hidden.contains($0.id) }
    s.watched.removeAll { hidden.contains($0) }
    s.alarms.removeAll { hidden.contains($0.id) }
    s.asks?.removeAll { hidden.contains($0.id) }
    s.closing = s.closing.compactMap { c in
      var c = c
      c.ids.removeAll { hidden.contains($0) }
      return c.ids.isEmpty ? nil : c
    }
    if var m = s.mine {
      m.visible.removeAll { hidden.contains($0) }
      m.others.removeAll { hidden.contains($0) }
      m.othersWaiting.removeAll { hidden.contains($0) }
      m.autoBell.removeAll { hidden.contains($0) }
      for id in hidden { m.pins[id] = nil }
      s.mine = m
    }
    return s
  }
}

public extension Plugins {
  /// Codex włączony teraz w aplikacji: zapisany wybór z Plugins, a bez niego wykrycie (`CodexChoice`). Tani odczyt
  /// bez pliku ustawień widgetu, do wołania przy każdej migawce.
  static func codexOn(storage: FlagStorage = UserDefaults.standard) -> Bool {
    CodexChoice.selected(storage: storage, detected: detectCodex())
  }
}
