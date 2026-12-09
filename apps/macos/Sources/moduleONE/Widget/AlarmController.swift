// Potwierdzanie alarmów z widgetu (WP-DESKTOP DT-7; K0-81): `POST /api/alarm/ack {"id"}` do demona na 127.0.0.1
// z `X-MC-Dock: 1` i JSON (jak każdy POST strony; bez `Origin`). Wynik wraca na wątek główny jako kod HTTP albo nil
// (brak połączenia, limit czasu); o kolejce decyduje `AlarmFlow` (znika dopiero po 200). Widget nie gra dźwięku —
// dźwięk alarmu jest jeden, z demona (K0-81; strażnik planu: zero API dźwięku w `Widget/`).
// Peer guard: proces aplikacji = `human` (także otwarty `open` z powłoki agenta: demon przepuszcza pid
// swojego nadzorcy bez oceny env); aplikacja uruchomiona jako dziecko agenta = 403 `agent-caller` (H-D0).
import Foundation
import MOCore

final class AlarmController {
  /// Wysłanie: ścieżka, ciało, wynik raz (kod HTTP albo nil).
  typealias Post = (_ path: String, _ body: Data, _ done: @escaping (Int?) -> Void) -> Void

  static let timeoutMs = 3_000
  private let post: Post

  init(post: @escaping Post) { self.post = post }

  /// Żywe wysłanie przez `LocalHTTP` na port demona czytany przy każdym żądaniu.
  static func live(port: @escaping () -> Int) -> AlarmController {
    AlarmController { path, body, done in
      LocalHTTP.shared.request(method: "POST", port: port(), path: path,
                               headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body,
                               timeoutMs: timeoutMs) { r in
        let status: Int?
        switch r {
        case .response(let s, _): status = s
        case .failed: status = nil
        }
        DispatchQueue.main.async { done(status) }
      }
    }
  }

  /// Potwierdza alarm agenta; `done` na wątku głównym.
  func ack(agentId: String, done: @escaping (Int?) -> Void) {
    post(AlarmFlow.ackPath, AlarmFlow.ackBody(agentId: agentId), done)
  }
}
