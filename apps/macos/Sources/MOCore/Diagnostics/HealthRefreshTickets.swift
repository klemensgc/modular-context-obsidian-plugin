// Numery przebiegów odświeżania okna Health. Lekki odczyt (zegar co 5 s) i sonda (`/api/health?probe=1`, do 15 s)
// mają osobne liczniki: lekki odczyt, który przyjdzie w trakcie sondy, nie odrzuca jej wyniku, a godzina „Checked”
// należy do sondy. Czysta logika; okno (`StatusModel`) wykonuje odczyty i pyta tu, co przyjąć.
import Foundation

public struct HealthRefreshTickets: Equatable, Sendable {
  public struct Ticket: Equatable, Sendable {
    public let read: Int
    /// nil = przebieg bez sondy.
    public let probe: Int?
  }

  public private(set) var read = 0
  public private(set) var probe = 0

  public init() {}

  /// Nowy przebieg; z sondą dostaje też nowy numer sondy (poprzednia sonda w drodze przestaje się liczyć).
  public mutating func begin(probe withProbe: Bool) -> Ticket {
    read += 1
    if withProbe { probe += 1 }
    return Ticket(read: read, probe: withProbe ? probe : nil)
  }

  /// Odczyty lekkie tego przebiegu są najnowsze.
  public func readCurrent(_ t: Ticket) -> Bool { t.read == read }

  /// Sonda tego przebiegu jest najnowszą sondą (nawet gdy po niej ruszył lżejszy odczyt).
  public func probeCurrent(_ t: Ticket) -> Bool { t.probe != nil && t.probe == probe }

  /// Zamknięcie okna: nic, co jest w drodze, nie zostanie przyjęte.
  public mutating func invalidate() {
    read += 1
    probe += 1
  }
}
