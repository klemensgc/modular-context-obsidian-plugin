// Autopilot Glauki, etap 1, pakiet F3-APP: klient tras szkicu (projekt §13) — `POST /api/glauka/draft`,
// `/draft/target`, `/draft/undo`, `/draft/send`, `/draft/close`, `/draft/get`. Nagłówki jak `CommanderClient`
// (`X-MC-Dock: 1`, JSON, bez `Origin`; agent = 403). Klient nigdy nie ponawia. Wysyłka (`send`) woła się wyłącznie
// po geście właściciela (Enter albo klik Send w karcie). Możliwości z `GET /api/capabilities` → `commander.glauka`:
// `draft:1` i `look:"image"|"text"`; brak pól = stara usługa: aplikacja nie rejestruje ⌥V i nie pokazuje karty.
// Bez AppKit; transport wstrzykiwany (atrapa w testach i uprzęży).
import Foundation

/// `commander.glauka` dla pętli szkicu.
public struct GlaukaDraftCapability: Equatable, Sendable {
  public var draft: Bool
  /// `image` | `text` | nil.
  public var look: String?

  public init(draft: Bool, look: String?) { self.draft = draft; self.look = look }

  public static func fromCapabilities(_ data: Data) -> GlaukaDraftCapability {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let c = o["commander"] as? [String: Any], let g = c["glauka"] as? [String: Any] else {
      return GlaukaDraftCapability(draft: false, look: nil)
    }
    let look = (g["look"] as? String).flatMap { $0 == "image" || $0 == "text" ? $0 : nil }
    return GlaukaDraftCapability(draft: jsonInt(g["draft"]) == 1, look: look)
  }
}

public enum GlaukaDraftRoute: String, Sendable, CaseIterable {
  case draft = "/api/glauka/draft"
  case target = "/api/glauka/draft/target"
  case undo = "/api/glauka/draft/undo"
  case send = "/api/glauka/draft/send"
  case close = "/api/glauka/draft/close"
  case get = "/api/glauka/draft/get"

  /// Szkic i poprawka wołają model (limit planera 60 s + zapas); reszta bez modelu.
  public var timeoutMs: Int { self == .draft ? 110_000 : 10_000 }
}

public struct GlaukaSendOutcome: Equatable, Sendable {
  public var sent: Bool
  public var reason: String?
  public var text: String
  /// Po wysłaniu: następny szkic z kolejki usługi, który stał się widoczny (nil = kolejka pusta).
  public var next: GlaukaDraft?
  public init(sent: Bool, reason: String? = nil, text: String, next: GlaukaDraft? = nil) {
    self.sent = sent; self.reason = reason; self.text = text; self.next = next
  }
}

public final class GlaukaDraftClient: @unchecked Sendable {
  let poster: DaemonPoster

  public init(poster: DaemonPoster) { self.poster = poster }

  /// Ciało nowego szkicu albo poprawki (`draftId`).
  public static func draftBody(message: String, conversationId: String? = nil, look: GlaukaLookPayload? = nil,
                               draftId: String? = nil, to: String? = nil) -> [String: Any] {
    var o: [String: Any] = ["message": message, "surface": "widget"]
    if let c = conversationId, GlaukaThread.isConversationId(c) { o["conversationId"] = c }
    if let l = look { o["look"] = l.json }
    if let d = draftId { o["draftId"] = d }
    if let t = to { o["to"] = t }
    return o
  }

  public func draft(message: String, conversationId: String? = nil, look: GlaukaLookPayload? = nil, draftId: String? = nil,
                    completion: @escaping @Sendable (Result<GlaukaDraft, GlaukaDraftFailure>) -> Void) {
    call(.draft, GlaukaDraftClient.draftBody(message: message, conversationId: conversationId, look: look, draftId: draftId),
         decode: GlaukaDraftClient.decodeDraft, completion: completion)
  }

  /// Galeria 2A: „Draft this with Glauka” — szkic z opinii doradcy (`advice.opinionId`), karta jak zwykle.
  public func adviceDraft(opinionId: String, message: String, conversationId: String? = nil,
                          completion: @escaping @Sendable (Result<GlaukaDraft, GlaukaDraftFailure>) -> Void) {
    call(.draft, GlaukaDraftClient.adviceDraftBody(opinionId: opinionId, message: message, conversationId: conversationId),
         decode: GlaukaDraftClient.decodeDraft, completion: completion)
  }

  public func target(draftId: String, agentId: String,
                     completion: @escaping @Sendable (Result<GlaukaDraft, GlaukaDraftFailure>) -> Void) {
    call(.target, ["draftId": draftId, "agentId": agentId], decode: GlaukaDraftClient.decodeDraft, completion: completion)
  }

  public func undo(draftId: String, completion: @escaping @Sendable (Result<GlaukaDraft, GlaukaDraftFailure>) -> Void) {
    call(.undo, ["draftId": draftId], decode: GlaukaDraftClient.decodeDraft, completion: completion)
  }

  /// `sig` (odcisk z karty, `GlaukaDraft.sig`): usługa wysyła tylko wtedy, gdy ma tego samego adresata i tę samą treść.
  public func send(draftId: String, rev: Int, sig: String? = nil,
                   completion: @escaping @Sendable (Result<GlaukaSendOutcome, GlaukaDraftFailure>) -> Void) {
    var body: [String: Any] = ["draftId": draftId, "rev": rev]
    if let sig { body["sig"] = sig }
    call(.send, body, decode: { o in
      guard let out = o["outcome"] as? String, out == "sent" || out == "refused" else { return nil }
      return GlaukaSendOutcome(sent: out == "sent", reason: o["reason"] as? String,
                               text: GlaukaDraft.clip((o["text"] as? String) ?? "", 240),
                               next: out == "sent" ? GlaukaDraft.decode(o["next"]) : nil)
    }, completion: completion)
  }

  /// Zamknięcie albo odłożenie szkicu; wynik = następny szkic z kolejki, który usługa pokazała w jego miejsce (nil = brak).
  public func close(draftId: String, why: String,
                    completion: @escaping @Sendable (Result<GlaukaDraft?, GlaukaDraftFailure>) -> Void = { _ in }) {
    call(.close, ["draftId": draftId, "why": why], decode: { o in .some(GlaukaDraft.decode(o["next"])) }, completion: completion)
  }

  /// Szkic otwarty albo odłożony (nil = brak).
  public func get(completion: @escaping @Sendable (Result<GlaukaDraft?, GlaukaDraftFailure>) -> Void) {
    call(.get, [:], decode: { o in .some(o["draft"].flatMap(GlaukaDraft.decode)) }, completion: completion)
  }

  static func decodeDraft(_ o: [String: Any]) -> GlaukaDraft? { GlaukaDraft.decode(o["draft"]) }

  private func call<T>(_ route: GlaukaDraftRoute, _ body: [String: Any], decode: @escaping ([String: Any]) -> T?,
                       completion: @escaping @Sendable (Result<T, GlaukaDraftFailure>) -> Void) {
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      completion(.failure(.other))
      return
    }
    poster.postJSON(path: route.rawValue, body: data, timeoutMs: route.timeoutMs) { r in
      completion(GlaukaDraftClient.interpret(r, decode: decode))
    }
  }

  static func interpret<T>(_ r: LocalHTTPResult, decode: ([String: Any]) -> T?) -> Result<T, GlaukaDraftFailure> {
    switch r {
    case .failed:
      return .failure(.unreachable)
    case let .response(status, body):
      let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      if status == 200 {
        guard let o = json, jsonBool(o["ok"]) != false, let v = decode(o) else { return .failure(.other) }
        return .success(v)
      }
      return .failure(failure(status: status, code: json?["error"] as? String, text: json?["text"] as? String))
    }
  }

  /// Kod HTTP i krótki kod `error` → błąd karty (§13: 400, 409 `busy`/`rev`/`max-versions`, 410 `gone`, 422, 503).
  public static func failure(status: Int, code: String?, text: String? = nil) -> GlaukaDraftFailure {
    switch status {
    case 409:
      switch code {
      case "rev": return .staleRev
      case "max-versions": return .maxVersions
      default:
        let t = GlaukaDraft.clip((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines), 160)
        return t.isEmpty ? .busy : .busySaying(t)
      }
    case 403 where code == "peer-unknown": return .notVerified
    case 410: return .gone
    case 422: return .badShot
    case 404: return code == "no-agent" ? .noAgent : .gone
    case 503 where code == NeedsClaude.errorCode: return .needsClaude
    case 501, 503: return .unavailable
    default: return .other
    }
  }
}
