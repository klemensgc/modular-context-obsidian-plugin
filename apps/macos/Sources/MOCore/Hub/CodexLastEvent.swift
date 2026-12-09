// Ostatnie zdarzenie sesji Codexa dla wiersza „Codex” w „This Mac” („Connected. Last event 2 min ago.”).
// Źródło: wiersze `/api/agents?monitor=1`, które aplikacja już czyta (widget albo zapasowy odczyt menu paska):
// `provider == "codex"` i `lastActive` (ms zegara usługi), wiek liczony względem `now` tej samej odpowiedzi, więc
// różnica zegarów Maca i usługi nie ma znaczenia. Bez wiersza Codexa (usługa chowa sesje bez ruchu) wiersz mówi
// samo „Connected.”.
import Foundation

public struct CodexLastEvent: Equatable, Sendable {
  /// Wiek zdarzenia w chwili odpowiedzi usługi (ms).
  public var ageMs: Double
  /// Kiedy aplikacja dostała tę odpowiedź (zegar Maca).
  public var receivedAt: Date

  public init(ageMs: Double, receivedAt: Date) {
    self.ageMs = max(0, ageMs)
    self.receivedAt = receivedAt
  }

  /// Najświeższe zdarzenie spośród sesji Codexa w migawce; nil bez sesji Codexa albo bez zegara usługi.
  public static func from(_ s: AgentsSnapshot, receivedAt: Date) -> CodexLastEvent? {
    guard let now = s.now,
          let at = s.agents.filter({ $0.provider == "codex" }).compactMap(\.lastActive).filter({ $0 > 0 }).max()
    else { return nil }
    return CodexLastEvent(ageMs: now - at, receivedAt: receivedAt)
  }

  /// „just now”, „2 min ago”, „3 h ago”, „2 d ago” w chwili `now` (wiek z odpowiedzi plus czas od jej nadejścia).
  public func ago(now: Date) -> String {
    let s = Int((ageMs + max(0, now.timeIntervalSince(receivedAt)) * 1000) / 1000)
    if s < 60 { return "just now" }
    if s < 3600 { return "\(s / 60) min ago" }
    if s < 86_400 { return "\(s / 3600) h ago" }
    return "\(s / 86_400) d ago"
  }
}
