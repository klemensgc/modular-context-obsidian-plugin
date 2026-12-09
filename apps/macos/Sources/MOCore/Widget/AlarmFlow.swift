// Kolejka alarmów widgetu (WP-DESKTOP DT-7; K0-81, R9): które alarmy obserwowanych widget pokazuje, który jest
// „bieżący” w rozszerzeniu (kolejka „1 z N”) i co dzieje się z potwierdzeniem (`POST /api/alarm/ack {id}`).
// Czysta logika bez zegara i bez HTTP: kontroler podaje migawki i wyniki żądań, czyta `queue`/`current`.
//
// Reguły:
// - źródłem prawdy jest `alarms[]` demona (ten sam wpis co na module, K0-81): alarm zdjęty gdziekolwiek (moduł,
//   strona, wyłączenie obserwacji) znika z widgetu przy następnej migawce;
// - klik (kropka alarmu, „Answer”, „Show log”) wysyła ack raz: wpis zostaje w kolejce jako „wysyłany”, a znika
//   dopiero po odpowiedzi 200 (R9: kolejkę czyści odpowiedź demona, nie kliknięcie). Błąd (403 peer guard,
//   501, brak połączenia) zwraca wpis do kolejki i zapamiętuje porażkę;
// - po 200 wpis jest ukryty, dopóki migawka go niesie (migawka sprzed ack bywa w drodze); gdy demon niesie go dalej
//   przez `staleSnapshots` kolejnych migawek, ack uznajemy za niebyły i alarm wraca (nie gubimy alarmu po cichu);
// - kolejność: urgent > fail > ok (jak komentarze Glauki, DT-12), w obrębie tonu najnowszy pierwszy;
// - nowy alarm (świeży w migawce) przestawia kursor na siebie (rozszerzenie pokazuje to, co właśnie się stało);
//   kursor znikający z kolejki przechodzi na pierwszy wpis.
import Foundation

public struct AlarmFlow: Equatable, Sendable {
  /// Po tylu migawkach z potwierdzonym (200) wpisem nadal obecnym alarm wraca do kolejki.
  public static let staleSnapshots = 3
  /// Trasa potwierdzenia (POST, `X-MC-Dock: 1`, JSON; peer guard demona: agent-caller = 403).
  public static let ackPath = "/api/alarm/ack"

  /// Ciało `{"id": "<agent>"}`.
  public static func ackBody(agentId: String) -> Data {
    (try? JSONSerialization.data(withJSONObject: ["id": agentId], options: [.sortedKeys])) ?? Data("{}".utf8)
  }

  public enum AckState: Equatable, Sendable {
    /// Żądanie w drodze.
    case sending
    /// Demon odpowiedział 200; `seen` = ile migawek od tej chwili nadal niosło wpis.
    case confirmed(seen: Int)
  }

  /// Wszystkie alarmy z ostatniej migawki (kolejność dowolna).
  public private(set) var all: [WidgetAlarmItem] = []
  /// Stan potwierdzeń po kluczu alarmu (`WidgetAlarmItem.key`).
  public private(set) var acks: [String: AckState] = [:]
  public private(set) var cursorKey: String?
  /// Klucz ostatniego nieudanego potwierdzenia (do jednej linii logu; czyści go udane potwierdzenie).
  public private(set) var lastAckFailure: String?

  public init() {}

  // MARK: odczyt

  /// Kolejka widoczna: bez potwierdzonych, urgent > fail > ok, w obrębie tonu najnowszy pierwszy.
  public var queue: [WidgetAlarmItem] {
    all.filter { !isConfirmed($0.key) }.sorted(by: AlarmFlow.order)
  }

  /// Bieżący alarm (kursor albo pierwszy w kolejce); nil = pusta kolejka.
  public var current: WidgetAlarmItem? {
    let q = queue
    return q.first { $0.key == cursorKey } ?? q.first
  }

  /// Pozycja bieżącego w kolejce (1…N) i długość kolejki; nil = pusta.
  public var position: (index: Int, count: Int)? {
    let q = queue
    guard let c = current, let i = q.firstIndex(where: { $0.key == c.key }) else { return nil }
    return (i + 1, q.count)
  }

  public func isSending(_ key: String) -> Bool { acks[key] == .sending }

  private func isConfirmed(_ key: String) -> Bool {
    if case .confirmed = acks[key] { return true }
    return false
  }

  // MARK: przejścia

  /// Nowa migawka: `alarms` = wszystkie wpisy, `fresh` = nowe względem poprzedniej (`WidgetModel.newAlarms`).
  public mutating func update(alarms: [WidgetAlarmItem], fresh: [WidgetAlarmItem] = []) {
    let keys = Set(alarms.map(\.key))
    for (k, st) in acks {
      guard keys.contains(k) else { acks[k] = nil; continue }        // demon zdjął: koniec historii
      if case .confirmed(let seen) = st {
        acks[k] = seen + 1 >= AlarmFlow.staleSnapshots ? nil : .confirmed(seen: seen + 1)
      }
    }
    all = alarms
    let visible = Set(queue.map(\.key))
    if let f = fresh.filter({ visible.contains($0.key) }).sorted(by: AlarmFlow.order).first {
      cursorKey = f.key
    } else if let c = cursorKey, !visible.contains(c) {
      cursorKey = queue.first?.key
    }
  }

  /// Klik potwierdzający: zwraca `agentId` do `POST /api/alarm/ack` albo nil (nieznany, już wysyłany, potwierdzony).
  public mutating func requestAck(key: String) -> String? {
    guard let a = all.first(where: { $0.key == key }), acks[key] == nil else { return nil }
    acks[key] = .sending
    return a.agentId
  }

  /// Wynik żądania: `status` = kod HTTP albo nil (brak połączenia, limit czasu). Tylko 200 ukrywa wpis.
  public mutating func ackFinished(key: String, status: Int?) {
    guard acks[key] == .sending else { return }
    if status == 200 {
      acks[key] = .confirmed(seen: 0)
      if lastAckFailure == key { lastAckFailure = nil }
      if cursorKey == key { cursorKey = queue.first?.key }
    } else {
      acks[key] = nil
      lastAckFailure = key
    }
  }

  /// Następny w kolejce (cyklicznie; „1 z N”).
  public mutating func next() {
    let q = queue
    guard q.count > 1, let c = current, let i = q.firstIndex(where: { $0.key == c.key }) else { return }
    cursorKey = q[(i + 1) % q.count].key
  }

  /// Demon nie działa / stop: wszystko od nowa.
  public mutating func reset() { self = AlarmFlow() }

  /// urgent > fail > ok, potem najnowszy, potem identyfikator (stała kolejność).
  static func order(_ l: WidgetAlarmItem, _ r: WidgetAlarmItem) -> Bool {
    if l.tone.rank != r.tone.rank { return l.tone.rank > r.tone.rank }
    if l.at != r.at { return l.at > r.at }
    return l.agentId < r.agentId
  }
}
