// Powrót po nieobecności (R3 S6, kontrakt §3.5, §9.2). Nieobecność liczy demon (`away`: bezczynność HID ≥ 5 min
// albo uśpienie). Widget:
//   · `state == "away"`: alarmy NIE rozwijają widgetu (kropki tylko zmieniają kolor);
//   · pierwszy ruch myszy po nieobecności (globalny monitor aplikacji) albo `state == "returned"` → kierunek A
//     (WP-MINIMAL-A §4.8): jedna linia samoczynna na 4 s („While away · 1 waiting · 2 finished”), raz na nieobecność
//     (`id`), bez OK; klik = zwykła lista; `POST /api/away/ack {id}` idzie sam po schowaniu linii widzianej
//     (`WidgetAutoLines`);
//   · pusta suma = brak linii (demon i tak przechodzi wtedy od razu do `present`).
import Foundation

public enum WidgetAwayPhase: String, Equatable, Sendable { case present, away, returned }

/// `away` z demona.
public struct WidgetAwayState: Equatable, Sendable {
  public var id: String
  public var state: WidgetAwayPhase
  public var since: Double?
  public var returnedAt: Double?
  public var finished: [String]
  public var waiting: [String]
  public var failed: [String]
  public var workflows: [String]

  public init(id: String, state: WidgetAwayPhase, since: Double? = nil, returnedAt: Double? = nil,
              finished: [String] = [], waiting: [String] = [], failed: [String] = [], workflows: [String] = []) {
    self.id = id
    self.state = state
    self.since = since
    self.returnedAt = returnedAt
    self.finished = finished
    self.waiting = waiting
    self.failed = failed
    self.workflows = workflows
  }

  public var isEmpty: Bool { finished.isEmpty && waiting.isEmpty && failed.isEmpty && workflows.isEmpty }
}

extension AgentsSnapshot {
  /// `away`; nil = brak klucza (stary demon albo `awayAfterMs = 0`) albo zły kształt.
  static func decodeAway(_ r: JSONFields) -> WidgetAwayState? {
    guard let a = try? r.optObject("away"), let id = try? a.optString("id"), !id.isEmpty,
          let st = ((try? a.optString("state")) ?? nil).flatMap(WidgetAwayPhase.init(rawValue:)) else { return nil }
    func list(_ k: String) -> [String] { ((try? a.optStrings(k)) ?? nil) ?? [] }
    return WidgetAwayState(id: id, state: st, since: (try? a.optDouble("since")) ?? nil,
                           returnedAt: (try? a.optDouble("returnedAt")) ?? nil, finished: list("finished"),
                           waiting: list("waiting"), failed: list("failed"), workflows: list("workflows"))
  }
}

public enum WidgetAway {
  /// Etykieta linii powrotu.
  public static let lineTitle = "While away"

  /// Alarmy nie rozwijają widgetu w czasie nieobecności.
  public static func suppressesExpand(_ a: WidgetAwayState?) -> Bool { a?.state == .away }

  /// Linia pokazuje się: demon mówi „returned” albo kursor ruszył się po nieobecności (`moved`). Raz na nieobecność.
  public static func shouldShow(_ a: WidgetAwayState?, moved: Bool, shownIds: Set<String>) -> Bool {
    guard let a, !a.isEmpty, !shownIds.contains(a.id) else { return false }
    return a.state == .returned || (a.state == .away && moved)
  }

  /// Liczniki linii powrotu w kolejności: czeka, błąd, skończył, workflow; zerowe pominięte.
  public static func counts(_ a: WidgetAwayState) -> [WidgetBackCount] {
    var out: [WidgetBackCount] = []
    if !a.waiting.isEmpty { out.append(WidgetBackCount(text: "\(a.waiting.count) waiting", hue: .amber)) }
    if !a.failed.isEmpty { out.append(WidgetBackCount(text: "\(a.failed.count) failed", hue: .red)) }
    if !a.finished.isEmpty { out.append(WidgetBackCount(text: "\(a.finished.count) finished", hue: .green)) }
    let w = a.workflows.count
    if w > 0 { out.append(WidgetBackCount(text: "\(w) \(w == 1 ? "workflow ended" : "workflows ended")", hue: .green)) }
    return out
  }
}
