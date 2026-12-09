// Ramka stdin `agent.state` (kontrakt N17 §6): aplikacja podaje usłudze stan przełącznika sterowania przez agenta
// (`AgentSwitch.enabled`: wiersz „Let agents change modularOS” i znacznik gestu). Ramka idzie tą samą rurą stdin co
// `remote.hello` (`RemoteFrameSink`): po każdym `remote.hello` (start i restart usługi), po każdej zmianie wiersza
// i po każdej zmianie znacznika gestu (Connect, Undo). `n` rośnie ściśle w obrębie procesu aplikacji; usługa pomija
// ramkę sprzed `hello` i ramkę z niższym albo powtórzonym `n`, a przed pierwszą ramką traktuje przełącznik jako
// wyłączony. Ramka nie niesie nic poza stanem: bez nazw, ścieżek i sekretów. Wątek główny.
import Foundation

public enum AgentFrames {
  public static let stateType = "agent.state"

  /// `{"enabled":…,"n":…,"t":"agent.state","v":1}\n` (klucze posortowane).
  public static func state(n: Int64, enabled: Bool) -> Data {
    let o: [String: Any] = ["t": stateType, "v": 1, "n": n, "enabled": enabled]
    var d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
    d.append(0x0A)
    return d
  }
}

/// Nadawca ramek `agent.state`: rosnące `n`, zapis do rury stdin dziecka, nasłuch zmian `AgentSwitch`.
public final class AgentStateSender {
  public weak var sink: RemoteFrameSink?
  private let enabled: () -> Bool
  private var observer: UUID?
  /// `n` ostatniej wysłanej ramki.
  public private(set) var n: Int64 = 0

  /// `listen` = wysyłaj po każdym zapisie `AgentSwitch` (aplikacja); false = tylko `send()` (testy w izolacji).
  public init(enabled: @escaping () -> Bool, listen: Bool = true) {
    self.enabled = enabled
    guard listen else { return }
    observer = AgentSwitch.observe { [weak self] in
      if Thread.isMainThread { self?.send() } else { DispatchQueue.main.async { self?.send() } }
    }
  }

  deinit { if let o = observer { AgentSwitch.removeObserver(o) } }

  /// Bieżący stan jedną ramką z następnym `n`.
  public func send() {
    n += 1
    sink?.send(AgentFrames.state(n: n, enabled: enabled()))
  }
}
