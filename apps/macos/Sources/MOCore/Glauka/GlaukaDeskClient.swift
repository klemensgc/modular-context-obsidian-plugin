// Autopilot Glauki, etap 1, pakiet F4-APP (projekt §13): klient `POST /api/glauka/prompt` (`op` get/save/restore)
// i `POST /api/glauka/sent` (`limit` ≤ 100). Nagłówki jak `CommanderClient` (`X-MC-Dock: 1`, JSON, bez `Origin`;
// agent = 403). Bez ponawiania; transport wstrzykiwany (atrapa w testach i uprzęży). Bez modelu: żadna z tych tras
// nie woła modelu.
import Foundation

public final class GlaukaDeskClient: @unchecked Sendable {
  public static let promptPath = "/api/glauka/prompt"
  public static let sentPath = "/api/glauka/sent"
  public static let sentLimit = 100
  let poster: DaemonPoster

  public init(poster: DaemonPoster) { self.poster = poster }

  public func get(completion: @escaping @Sendable (Result<GlaukaPromptSnapshot, GlaukaDeskFailure>) -> Void) {
    prompt(["op": "get"], completion: completion)
  }

  public func save(layer: String, text: String,
                   completion: @escaping @Sendable (Result<GlaukaPromptSnapshot, GlaukaDeskFailure>) -> Void) {
    prompt(["op": "save", "layer": layer, "text": text], completion: completion)
  }

  public func restore(version: String, completion: @escaping @Sendable (Result<GlaukaPromptSnapshot, GlaukaDeskFailure>) -> Void) {
    prompt(["op": "restore", "version": version], completion: completion)
  }

  /// Z7: zmiana warstwy poza biurkiem przyjęta („Keep it”) — usługa zapisuje nową pieczęć.
  public func accept(layer: String, completion: @escaping @Sendable (Result<GlaukaPromptSnapshot, GlaukaDeskFailure>) -> Void) {
    prompt(["op": "accept", "layer": layer], completion: completion)
  }

  public func sent(limit: Int = GlaukaDeskClient.sentLimit,
                   completion: @escaping @Sendable (Result<[GlaukaSentItem], GlaukaDeskFailure>) -> Void) {
    call(GlaukaDeskClient.sentPath, ["limit": max(1, min(GlaukaDeskClient.sentLimit, limit))],
         decode: GlaukaSentItem.decodeList, completion: completion)
  }

  private func prompt(_ body: [String: Any], completion: @escaping @Sendable (Result<GlaukaPromptSnapshot, GlaukaDeskFailure>) -> Void) {
    call(GlaukaDeskClient.promptPath, body, decode: GlaukaPromptSnapshot.decode, completion: completion)
  }

  private func call<T>(_ path: String, _ body: [String: Any], decode: @escaping ([String: Any]) -> T?,
                       completion: @escaping @Sendable (Result<T, GlaukaDeskFailure>) -> Void) {
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      completion(.failure(.other(nil)))
      return
    }
    poster.postJSON(path: path, body: data, timeoutMs: 10_000) { r in completion(GlaukaDeskClient.interpret(r, decode: decode)) }
  }

  public static func interpret<T>(_ r: LocalHTTPResult, decode: ([String: Any]) -> T?) -> Result<T, GlaukaDeskFailure> {
    switch r {
    case .failed: return .failure(.unreachable)
    case let .response(status, body):
      let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      if status == 200 {
        guard let o = json, jsonBool(o["ok"]) != false, let v = decode(o) else { return .failure(.other("shape")) }
        return .success(v)
      }
      return .failure(.from(status: status, code: json?["error"] as? String))
    }
  }
}
