// Pozycje menu prawego kliku pasa (poza kropkami) i pustego miejsca treści. Czysta lista: menu w aplikacji
// (`Widget/WidgetMenus.swift`) tylko ją rysuje. Pozycja listy Twoich Maków istnieje wyłącznie przy włączonym
// Multiplayerze i tylko wtedy, gdy ostatni odczyt `GET own` nie był pusty; bez Multiplayera menu jest takie jak przed
// nim.
import Foundation

public enum WidgetBandMenu {
  public enum Item: Equatable, Sendable {
    case talkToGlauka
    /// Lista agentów Twoich Maków po prawej (wybór adresata szkicu).
    case yourMacs
    case separator
    case keepOpen
    case customize
  }

  /// Tytuł pozycji listy Twoich Maków.
  public static let yourMacsTitle = "Your Macs"

  /// `glauka` = Glauka włączona; `multiplayer` = Multiplayer włączony na tym Macu (flaga i gest); `ownMacs` = liczba
  /// Twoich Maków z ostatniego odczytu (nil = jeszcze nie czytano). Bez żadnego Maca lista nie ma czego pokazać.
  public static func items(glauka: Bool, multiplayer: Bool, ownMacs: Int? = nil) -> [Item] {
    var out: [Item] = []
    if glauka { out += [.talkToGlauka, .separator] }
    if multiplayer, ownMacs != 0 { out += [.yourMacs, .separator] }
    return out + [.keepOpen, .customize]
  }
}
