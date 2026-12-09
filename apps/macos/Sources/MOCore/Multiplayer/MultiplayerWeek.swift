// „This week” w Settings › Multiplayer: liczby z ostatnich 7 dni policzone na tym Macu z dwóch odczytów, które
// aplikacja i tak robi (`GET outbox`, `GET inbox`). Nic nie wychodzi poza lokalną usługę: czytnik ma wyłącznie
// odczyty, bez POST i bez telemetrii. Usługa trzyma wiersze skrzynek bez limitu czasu, więc okno 7 dni liczy się
// z chwil wierszy (`createdAt`, `deliveredAt`); wiersz pary usuniętej z usługi może z niej zniknąć i wtedy go nie
// widać. Teksty pytań nie są tu czytane ani trzymane: tylko rodzaj, stan i chwila.
import Foundation

public struct MultiplayerWeek: Equatable, Sendable {
  /// Pytania i prośby do agenta wysłane z tego Maca.
  public var asked: Int
  /// Te, na które przyszła odpowiedź.
  public var answered: Int
  /// Pytania i prośby, które przyszły od osób.
  public var received: Int
  /// Te, na które tu pozwolono (Allow) albo na które tu odpowiedziano.
  public var allowed: Int

  public init(asked: Int = 0, answered: Int = 0, received: Int = 0, allowed: Int = 0) {
    self.asked = asked; self.answered = answered; self.received = received; self.allowed = allowed
  }

  /// Okno liczenia w milisekundach.
  public static let windowMs: Double = 7 * 24 * 60 * 60 * 1000
  /// Stany prośby przychodzącej po zgodzie albo odpowiedzi tutaj.
  public static let allowedStates: Set<String> = ["allowed", "working", "answer-ready", "answered"]

  /// Liczby z wierszy obu skrzynek; `now` w ms. Rodzaje spoza pytań do osoby i próśb do agenta są pomijane.
  public static func count(outbox: [MultiplayerOutboxRow], inbox: [MultiplayerInboxRow], now: Double) -> MultiplayerWeek {
    let from = now - windowMs
    let out = outbox.filter { MultiplayerInboxRow.shownKinds.contains($0.kind) && $0.createdAt >= from && $0.createdAt <= now }
    let inn = inbox.filter { MultiplayerInboxRow.shownKinds.contains($0.kind) && $0.deliveredAt >= from && $0.deliveredAt <= now }
    return MultiplayerWeek(asked: out.count, answered: out.filter { $0.state == "answered" }.count,
                           received: inn.count, allowed: inn.filter { allowedStates.contains($0.state) }.count)
  }
}

/// Odczyt liczb tygodnia: `GET outbox` i `GET inbox` w procesie aplikacji, wynik raz na odczyt (nil = usługa nie
/// odpowiedziała na któryś z odczytów).
public final class MultiplayerWeekReader {
  private let client: MultiplayerClient
  private let now: () -> Date

  public init(client: MultiplayerClient, now: @escaping () -> Date = Date.init) {
    self.client = client
    self.now = now
  }

  public func read(_ done: @escaping (MultiplayerWeek?) -> Void) {
    client.outbox { [weak self] o in
      guard let self, case let .success(out) = o else { done(nil); return }
      self.client.inbox { [weak self] i in
        guard let self, case let .success(inn) = i else { done(nil); return }
        done(MultiplayerWeek.count(outbox: out, inbox: inn, now: self.now().timeIntervalSince1970 * 1000))
      }
    }
  }
}
