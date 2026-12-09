// Dziennik zmian wprowadzonych przez agenta (kontrakt N17 §8): jedyny, trzyma go aplikacja; czyta go `modularos log`
// (`app.log`) i Settings › Agents › „Changes by agents”. Wartość `personal` i `secret` nie trafia do wpisu (zostaje
// sam klucz). Dziennik nie jest obroną: niczego nie blokuje.
import Foundation

public struct AgentChangeEntry: Equatable, Sendable, Codable {
  public var at: Date
  public var agent: String
  public var key: String
  /// Pusta dla `personal` i `secret`.
  public var value: String
  public var result: String
  /// Przyczyna wyniku `failed` (id z `AppOpsCause`); nil = brak (wpis sprzed tego pola albo inny wynik).
  public var cause: String?

  public init(at: Date, agent: AgentCaller, key: AgentOpKey, value: String, result: AppOpsResult, cause: AppOpsCause? = nil) {
    self.at = at
    self.agent = agent.rawValue
    self.key = key.rawValue
    self.value = AgentOperations.spec(key).value == .plain ? value : ""
    self.result = result.rawValue
    self.cause = result == .failed ? cause?.rawValue : nil
  }

  /// Przyczyna z zamkniętej listy (inny tekst z pliku = brak).
  public var knownCause: AppOpsCause? { cause.flatMap(AppOpsCause.init(rawValue:)) }

  /// Wpis do ramki `app.log` (czas ISO 8601); `cause` tylko z zamkniętej listy.
  public var wire: [String: Any] {
    let f = ISO8601DateFormatter()
    var w: [String: Any] = ["at": f.string(from: at), "agent": agent, "key": key, "value": value, "result": result]
    if let c = knownCause { w["cause"] = c.rawValue }
    return w
  }
}

/// Dziennik zmian (wykonawca `app.do` dopisuje, `app.log` i Settings › Agents czytają).
public protocol AgentChangeLogging: AnyObject {
  func append(_ e: AgentChangeEntry)
  /// Najnowsze na końcu; najwyżej `limit`.
  func recent(limit: Int) -> [AgentChangeEntry]
}

public enum AgentChangeLog {
  /// Najwięcej wpisów w odpowiedzi `app.log`.
  public static let wireLimit = 50
  /// `value` wyniku `app.log`.
  public static func logValue(_ entries: [AgentChangeEntry]) -> [String: Any] {
    ["entries": entries.suffix(wireLimit).map(\.wire)]
  }
}
