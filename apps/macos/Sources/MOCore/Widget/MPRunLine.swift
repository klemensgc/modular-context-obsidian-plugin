// Wiersz agenta, który odpowiada innym (Superagent, etap 2/3), na liście agentów w skorupie: usługa podaje `mpRuns`
// w `GET /api/agents` (imię osoby, etap, od kiedy, para; bez treści pytania). Czysta logika: dekoder z surowych bajtów
// migawki i słowa wiersza. Rysunek: `MPRunLineView` (aplikacja); Stop idzie trasą `inbox/{id}/stop`, klik w wiersz
// otwiera rozmowę z tą osobą pod wcięciem. Brak pola = starsza usługa (brak wierszy).
import Foundation

public struct MPRunLine: Equatable, Sendable {
  public var taskId: String
  public var name: String
  /// `queued` | `working` | `needs-person` | `asks-owner`.
  public var state: String
  public var since: Double
  /// Para (klik otwiera jej rozmowę); nil = starsza usługa.
  public var peerId: String?

  public init(taskId: String, name: String, state: String, since: Double, peerId: String? = nil) {
    self.taskId = taskId; self.name = name; self.state = state; self.since = since; self.peerId = peerId
  }

  /// Najwyżej tyle wierszy; reszta jako „+N” przy ostatnim.
  public static let shown = 2
  public static let stop = "Stop"

  /// „Answering Sam”.
  public var title: String {
    let n = MultiplayerPane.clean(name).trimmingCharacters(in: .whitespaces)
    return n.isEmpty ? "Answering someone" : MultiplayerPane.fit("Answering \(n)", "Answering", max: 28)
  }

  /// „reading · 2 min”, „waiting for a slot”, „needs you”.
  public func detail(now: Double) -> String {
    let m = Int(max(0, now - since) / 60_000)
    let t = m >= 1 ? " · \(m) min" : ""
    switch state {
    case "queued": return "starting"
    case "working": return "reading" + t
    case "needs-person": return "needs you"
    case "asks-owner": return "asks you"
    default: return ""
    }
  }

  /// Z surowych bajtów odpowiedzi trasy agentów (to samo źródło co `superagent`); brak pola albo zły wiersz = pominięty.
  public static func decode(snapshot data: Data) -> [MPRunLine] {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
    return decode(root["mpRuns"])
  }

  public static func decode(_ raw: Any?) -> [MPRunLine] {
    guard let list = raw as? [[String: Any]] else { return [] }
    return list.compactMap { o in
      guard let id = o["taskId"] as? String, !id.isEmpty, id.count <= 80, let state = o["state"] as? String,
            let since = (o["since"] as? NSNumber)?.doubleValue else { return nil }
      let peer = (o["peerId"] as? String).flatMap { $0.hasPrefix("peer_") ? $0 : nil }
      return MPRunLine(taskId: id, name: (o["name"] as? String) ?? "", state: state, since: since, peerId: peer)
    }
  }
}
