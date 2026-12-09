// Okna agentów czekające na człowieka (`asks` usługi: pytanie albo prośba o zgodę). Każde NOWE okno pokazuje się pod
// wcięciem od razu jako linia samoczynna `.alarm` tego agenta (pytanie i zgoda od razu rozłożone, `WidgetAutoOpen`),
// także u agenta, którego nie śledzisz, i po turze krótszej niż próg uwagi — alarmy usługi tego nie dają, bo regulują
// przerywanie i dźwięk (D6, FOLLOW). Dźwięk zostaje przy alarmach. W czasie nieobecności nic się nie rozwija (R3 S6):
// czekającego pokazuje kropka i karta powrotu. Tu czyste decyzje; kontroler woła je na każdej migawce.
import Foundation

/// Jedno okno z `asks`: id wiersza i nieprzezroczysty klucz okna (ten sam przez całe życie okna, także gdy usługa odda
/// hook, a pytanie stoi dalej w terminalu; inny dla następnego okna).
public struct WidgetAsk: Equatable, Sendable {
  public var id: String
  public var key: String

  public init(id: String, key: String) {
    self.id = id
    self.key = key
  }
}

/// Pamięć pokazanych okien: każde okno daje linię najwyżej raz.
public struct WidgetAskTracker: Equatable, Sendable {
  /// Ile kluczy pamiętamy (najstarsze wypadają; okna, których usługa już nie podaje, zapominamy od razu).
  public static let maxKeys = 256

  private(set) var shown: [String] = []

  public init() {}

  /// Wiersze z nowym oknem w tej migawce, w kolejności usługi, każdy raz. Liczą się tylko wiersze, które widget umie
  /// narysować (żywy wiersz z `mine.visible ∪ mine.others` z kartą pytania albo zgody). Stary demon bez `asks`: nic.
  public mutating func fresh(_ m: WidgetModel) -> [String] {
    guard let asks = m.asks, let mn = m.mine else { return [] }
    let listed = Set(mn.visible + mn.others)
    let present = Set(asks.map(\.key))
    shown.removeAll { !present.contains($0) }
    var out: [String] = []
    for a in asks where !shown.contains(a.key) {
      guard listed.contains(a.id), let row = m.rows[a.id], row.isLive, WidgetList.opensLine(row) else { continue }
      shown.append(a.key)
      if !out.contains(a.id) { out.append(a.id) }
    }
    if shown.count > WidgetAskTracker.maxKeys { shown.removeFirst(shown.count - WidgetAskTracker.maxKeys) }
    return out
  }
}

public enum WidgetAskOffers {
  /// Agenci do linii samoczynnej z nowych okien tej migawki: bez tych, których alarm już ją daje. Gdy linii nie da się
  /// teraz pokazać (nieobecność, brak ekranu z wcięciem), okna NIE są zużywane — pokażą się przy pierwszej migawce,
  /// w której to możliwe, jeśli dalej czekają.
  public static func take(_ tracker: inout WidgetAskTracker, model m: WidgetModel, loud: [String], away: Bool,
                          canShow: Bool) -> [String] {
    guard canShow, !away else { return [] }
    return tracker.fresh(m).filter { !loud.contains($0) }
  }
}
