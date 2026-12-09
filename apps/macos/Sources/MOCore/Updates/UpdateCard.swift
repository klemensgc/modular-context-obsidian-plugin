// Pytanie o restart po aktualizacji w tle jako karta pod wcięciem (zamiast powiadomienia systemowego i cichego okna).
// Karta przychodzi sama, więc przyjmuje wyłącznie mysz: żadnych skrótów klawiszy na niej i żadnego fokusu. Czysta
// logika bez AppKit: treść karty z `RestartPrompt`, termin 10 s (kursor nad kartą go wstrzymuje), uzbrojenie po
// pokazaniu (klik celowany w pasek menu przy wcięciu nie restartuje) i wybór → skutek. Zegar w milisekundach
// wstrzykuje aplikacja; panel i widok: `moduleONE/Updates/UpdateCard.swift`.
//
// Zasady:
//   · po terminie karta znika bez skutku (w menu paska zostaje „Restart to update”); samo pokazanie liczy się jak
//     „Later” (`RestartPromptPolicy`, zapis robi aplikacja), więc pytanie wraca według dzisiejszej reguły;
//   · „Restart now” działa tylko uzbrojone i tylko raz; zanim restart ruszy, aplikacja liczy pracę od nowa
//     (`RestartPromptPolicy.cardRestart`): jakiekolwiek zadanie usługi albo czekające pytanie = okno pytania z aktualnym
//     zdaniem (ta sama liczba nie znaczy ta sama praca);
//   · „Later” zapisuje odłożenie z chwili kliknięcia; „what changed” otwiera okno aktualizacji z listą zmian.
import Foundation

public enum UpdateCardTiming {
  /// Karta stoi 10 s (tyle co rozłożona linia samoczynna agenta).
  public static let visibleMs = WidgetLineTiming.autoOpenMs
  /// Przez tyle ms od pokazania przyciski nic nie robią.
  public static let armMs = WidgetLineTiming.autoOpenArmMs
  /// Po zjechaniu kursora z karty zostaje co najmniej tyle, ile łaski otwartej linii.
  public static let graceMs = WidgetLineTiming.openGraceMs
  /// Co ile aplikacja sprawdza termin.
  public static let tickMs = 250
}

/// Treść karty. Zdania z `RestartPrompt` (te same co w oknie i w powiadomieniu), słowa karty małą literą.
public struct UpdateCardContent: Equatable, Sendable {
  public var name: String
  /// Stan po prawej w wierszu tytułu.
  public var state: String
  public var lead: String
  public var agents: String
  public var confirm: String
  public var cancel: String
  /// Odnośnik po prawej pod przyciskami: okno aktualizacji z listą zmian.
  public var aside: String

  public static let appName = "modularOS"
  public static let readyWord = "update ready"
  public static let whatChanged = "what changed"

  public static func make(_ p: RestartPrompt) -> UpdateCardContent {
    UpdateCardContent(name: appName, state: readyWord, lead: p.lead, agents: p.agents, confirm: p.confirm,
                      cancel: p.cancel, aside: whatChanged)
  }
}

public enum UpdateCardChoice: Equatable, Sendable { case restart, later, whatChanged }

public enum UpdateCardEffect: Equatable, Sendable {
  case restart
  case later
  case openWindow
  /// Termin minął bez gestu: nic się nie dzieje.
  case expired
}

/// Jedno pokazanie karty: termin, wstrzymanie kursorem, uzbrojenie i koniec (najwyżej jeden skutek).
public struct UpdateCardSession: Equatable, Sendable {
  public let shownAt: Int
  /// Termin; nil, gdy kursor stoi nad kartą.
  public private(set) var deadline: Int?
  /// Ile zostało w chwili wejścia kursora.
  public private(set) var remaining: Int
  public private(set) var finished = false

  public init(shownAt: Int) {
    self.shownAt = shownAt
    deadline = shownAt + UpdateCardTiming.visibleMs
    remaining = UpdateCardTiming.visibleMs
  }

  public func armed(now: Int) -> Bool { now - shownAt >= UpdateCardTiming.armMs }

  /// Kursor wszedł nad kartę (wstrzymuje termin) albo z niej zjechał (termin rusza od reszty, co najmniej łaska).
  public mutating func hover(_ inside: Bool, now: Int) {
    guard !finished else { return }
    if inside {
      if let d = deadline { remaining = max(0, d - now); deadline = nil }
    } else if deadline == nil {
      deadline = now + max(remaining, UpdateCardTiming.graceMs)
    }
  }

  /// Termin minął: `.expired` raz.
  public mutating func tick(now: Int) -> UpdateCardEffect? {
    guard !finished, let d = deadline, now >= d else { return nil }
    finished = true
    return .expired
  }

  /// Klik w kartę. nil = nic (karta jeszcze nieuzbrojona albo już skończona).
  public mutating func choose(_ c: UpdateCardChoice, now: Int) -> UpdateCardEffect? {
    guard !finished, armed(now: now) else { return nil }
    finished = true
    switch c {
    case .restart: return .restart
    case .later: return .later
    case .whatChanged: return .openWindow
    }
  }

  /// Karta zniknęła z innego powodu (restart z menu, aplikacja kończy): bez skutku.
  public mutating func dismiss() { finished = true }
}

extension RestartPromptPolicy {
  /// „Restart now” kliknięte w karcie, która mówiła o pracy `shown`. Ta sama reguła co `notificationRestart` (n2):
  /// same liczniki nie wystarczą (jedno zadanie się skończy, inne zacznie, liczba ta sama, praca inna), a migawka
  /// usługi nie niesie tożsamości zadań. Restart od razu tylko, gdy w chwili kliknięcia nie pracuje żadne zadanie
  /// usługi i nic nie czeka; inaczej okno pytania z aktualnym zdaniem.
  public static func cardRestart(shown: RestartImpact, now: RestartImpact) -> NotificationChoice {
    notificationRestart(sent: shown, now: now)
  }
}
