// Wysyłka promptu na własny Mac (`own/preview` → `own/send`) po stronie aplikacji: z odpowiedzi usługi wynika jedno
// zdanie dla człowieka i lista dostępnych akcji, według reguły z `testing/contract/states.json` w `core/`:
//   · `send`      = 200, `preview.previewToken` jest tekstem, bez `preview.blocked`, `preview.masked.hits` = 0;
//   · `reconfirm` = to samo, ale `hits` > 0: pokazać `preview.exact.text` (już zamaskowany), zapytać ponownie i wysłać
//     `own/send` z `confirm` = `preview.confirm` (usługa sprawdza to sama, 409 `reconfirm-required` bez niego);
//   · nic         = wszystko inne (podgląd zablokowany, błąd, odmowa): bez `Send`, nic nie wychodzi.
// `MultiplayerSendFlow` woła `own/send` wyłącznie z tokenem z decyzji `send` albo po ponownej zgodzie na `reconfirm`;
// po odmowie nie ma czego wysłać. Test `MultiplayerStatesTests` czyta stany wprost z `core/`.
import Foundation

public enum MPSendAction: String, Equatable, Sendable { case send, reconfirm }

public struct MPSendDecision: Equatable, Sendable {
  public var actions: [MPSendAction]
  public var text: String
  public var tone: MPTone
  /// Token jednorazowy; nil, gdy nie ma czego wysłać.
  public var previewToken: String?
  /// Tekst, który wyjdzie (już zamaskowany); pokazywany przy `reconfirm`.
  public var exactText: String?
  /// Druga zgoda dla usługi (`preview.confirm`); nil, gdy nic nie zamaskowano.
  public var confirm: String? = nil
}

public enum MultiplayerSendGate {
  public static func decide(_ r: MultiplayerCallResult, name: String = "that Mac") -> MPSendDecision {
    switch r {
    case let .ok(d):
      guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], o["ok"] as? Bool == true,
            let p = o["preview"] as? [String: Any] else {
        return none("the service answered oddly · nothing was sent", .amber)
      }
      let exact = (p["exact"] as? [String: Any])?["text"] as? String
      let hits = ((p["masked"] as? [String: Any])?["hits"] as? Int) ?? -1
      if p["blocked"] != nil || !(p["previewToken"] is String) {
        return none("looks like a secret · remove it, preview again · nothing was sent", .red)
      }
      let token = p["previewToken"] as? String
      if hits == 0 { return MPSendDecision(actions: [.send], text: "ready to send to \(name)", tone: .tx2, previewToken: token, exactText: exact) }
      if hits > 0, let confirm = p["confirm"] as? String {
        return MPSendDecision(actions: [.reconfirm], text: "parts were hidden · read the text, then send again", tone: .amber,
                              previewToken: token, exactText: exact, confirm: confirm)
      }
      return none("the service answered oddly · nothing was sent", .amber)
    case let .refused(status, code):
      let t = MultiplayerPane.refusalText(status: status, code: code, name: name)
      return none(t.map { "\($0.0) · nothing was sent" } ?? "refused · nothing was sent", t?.1 ?? .amber)
    case .failed:
      return none("the service didn’t answer · nothing was sent", .amber)
    }
  }

  private static func none(_ text: String, _ tone: MPTone) -> MPSendDecision {
    MPSendDecision(actions: [], text: text, tone: tone, previewToken: nil, exactText: nil)
  }
}

extension MultiplayerClient {
  public func preview(to peerId: String, sid: String, text: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "own/preview", ["to": peerId, "sid": sid, "text": text], done)
  }

  public func send(previewToken: String, confirm: String? = nil, _ done: @escaping (MultiplayerCallResult) -> Void) {
    var body: [String: Any] = ["previewToken": previewToken]
    if let confirm { body["confirm"] = confirm }
    call("POST", "own/send", body, done)
  }
}

/// Podgląd, potem wysyłka tylko z decyzji, która ją dopuszcza.
public final class MultiplayerSendFlow {
  private let client: MultiplayerClient
  public private(set) var decision: MPSendDecision?

  public init(client: MultiplayerClient) { self.client = client }

  public func preview(to peerId: String, name: String, sid: String, text: String, _ done: @escaping (MPSendDecision) -> Void) {
    decision = nil
    client.preview(to: peerId, sid: sid, text: text) { [weak self] r in
      let d = MultiplayerSendGate.decide(r, name: name)
      self?.decision = d
      done(d)
    }
  }

  /// `Send` (przy `reconfirm` dopiero z `reconfirmed == true`). Bez dopuszczającej decyzji nic nie wychodzi.
  @discardableResult
  public func send(reconfirmed: Bool = false, _ done: @escaping (MultiplayerCallResult) -> Void) -> Bool {
    guard let d = decision, let token = d.previewToken,
          d.actions.contains(.send) || (reconfirmed && d.actions.contains(.reconfirm)) else { return false }
    decision = nil
    client.send(previewToken: token, confirm: d.actions.contains(.reconfirm) ? d.confirm : nil, done)
    return true
  }
}
