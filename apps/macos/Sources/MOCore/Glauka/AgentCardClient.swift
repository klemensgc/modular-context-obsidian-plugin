// Klient karty agenta: `POST /api/glauka/card` z `op` get albo refresh i identyfikatorem wiersza. Nagłówki jak
// `GlaukaDeskClient` (`X-MC-Dock: 1`, JSON, bez `Origin`; agent = 403). Bez ponawiania; transport wstrzykiwany (atrapa w
// testach i uprzęży kadrów). `get` nie woła modelu; `refresh` prosi usługę o czytanie na żądanie (rezerwa godzinowa).
import Foundation

public final class AgentCardClient: @unchecked Sendable {
  public static let path = "/api/glauka/card"
  let poster: DaemonPoster

  public init(poster: DaemonPoster) { self.poster = poster }

  public func get(id: String, completion: @escaping @Sendable (Result<AgentCardData, GlaukaDeskFailure>) -> Void) {
    call(["op": "get", "id": id], completion: completion)
  }

  public func refresh(id: String, completion: @escaping @Sendable (Result<AgentCardData, GlaukaDeskFailure>) -> Void) {
    call(["op": "refresh", "id": id], completion: completion)
  }

  private func call(_ body: [String: Any], completion: @escaping @Sendable (Result<AgentCardData, GlaukaDeskFailure>) -> Void) {
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      completion(.failure(.other(nil)))
      return
    }
    poster.postJSON(path: AgentCardClient.path, body: data, timeoutMs: 10_000) { r in
      completion(GlaukaDeskClient.interpret(r, decode: AgentCardData.decode))
    }
  }
}
