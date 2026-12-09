// Przełącznik sterowania przez agenta (kontrakt N17 §6): `enabled` = wiersz „Let agents change modularOS” włączony
// ORAZ polecenie i notka zainstalowane gestem (Connect z nowym podglądem albo „Set up…” w Settings › Agents). Wiersz
// jest domyślnie włączony, znacznik gestu domyślnie wyłączony, więc po aktualizacji z beta.3 przełącznik jest zamknięty
// do pierwszego gestu. Undo instalacji zdejmuje znacznik. Magazyn: `FlagStorage` (UserDefaults aplikacji).
// Każdy zapis wiersza albo znacznika przez ten typ (okno Settings, Connect, Undo) budzi słuchaczy, więc usługa
// dostaje nowy stan ramką `agent.state` bez czekania na następny start (`observe`).
import Foundation

public struct AgentSwitch {
  public enum Key: String, CaseIterable {
    /// Wiersz „Let agents change modularOS”.
    case row = "agents.mayChange"
    /// Polecenie i notka zainstalowane gestem człowieka.
    case gesture = "agents.installedByGesture"
  }

  /// Słuchacze zapisu wiersza albo znacznika gestu (wołani na wątku zapisu).
  private static let lock = NSLock()
  private static var listeners: [UUID: () -> Void] = [:]

  @discardableResult
  public static func observe(_ f: @escaping () -> Void) -> UUID {
    let id = UUID()
    lock.lock(); listeners[id] = f; lock.unlock()
    return id
  }

  public static func removeObserver(_ id: UUID) { lock.lock(); listeners[id] = nil; lock.unlock() }

  static func changed() {
    lock.lock(); let fs = Array(listeners.values); lock.unlock()
    for f in fs { f() }
  }

  public let storage: FlagStorage
  public init(storage: FlagStorage) { self.storage = storage }

  public static var standard: AgentSwitch { AgentSwitch(storage: UserDefaults.standard) }

  /// Wiersz w Settings › Agents (domyślnie włączony).
  public var row: Bool {
    get { storage.object(forKey: Key.row.rawValue) as? Bool ?? true }
    nonmutating set {
      storage.set(newValue, forKey: Key.row.rawValue)
      Self.changed()
    }
  }

  /// Instalacja gestem (domyślnie brak).
  public var installedByGesture: Bool {
    get { storage.object(forKey: Key.gesture.rawValue) as? Bool ?? false }
    nonmutating set {
      storage.set(newValue, forKey: Key.gesture.rawValue)
      Self.changed()
    }
  }

  /// Agent może zmieniać aplikację: oba warunki naraz.
  public var enabled: Bool { row && installedByGesture }
}
