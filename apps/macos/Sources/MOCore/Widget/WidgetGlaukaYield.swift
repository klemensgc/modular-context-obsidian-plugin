// STYK karta Glauki × linia samoczynna agenta (PR #30, runda 3, 17.11): obie mogą stać naraz, bo nic ich nie
// wykluczało — garb sowy nachodził na kartę, linia gasła pod kartą jako „zignorowana”, skorupa kurczyła się i karta
// podskakiwała w trakcie edycji szkicu. Reguła: pierwszeństwo ma karta Glauki, bo otworzył ją sam użytkownik.
//   (a) karta albo pętla „patrzy i słucha” na ekranie: nowa rozłożona linia czeka w kolejce i pokazuje się po
//       `autoOpenGapMs` od zamknięcia karty (czekanie to nie zignorowanie); linie jednoliniowe — jak przy liście;
//   (b) linia rozłożona wcześniej stoi pod kartą bez terminu i wraca do swojego terminu po jej zamknięciu
//       (`WidgetStateMachine.holdLine`);
//   (c) karta stoi pod garbem (dół skorupy minus wystająca część przycisku) i nie skacze: położenie zmienia się
//       skokiem tylko przy otwarciu, poza tym ruchem 0,18 s.
// Czyste decyzje; zegar, kolejka i okno — w `WidgetController`.
import CoreGraphics
import Foundation

public enum WidgetGlaukaYield {
  /// Co zrobić z nową linią samoczynną, gdy karta Glauki stoi (`cardUp`).
  public enum Offer: Equatable, Sendable {
    /// Bez karty: zwykła droga (`WidgetAutoOpen.mayTakeOver`, `form`).
    case normal
    /// Rozłożona linia czeka w kolejce do zamknięcia karty.
    case queue
    /// Linia jednoliniowa (koniec workflowu, notka, alarm bez pytania): jak przy rozwiniętej liście.
    case asList
  }

  public static func offer(_ form: WidgetAutoForm, cardUp: Bool) -> Offer {
    guard cardUp else { return .normal }
    if case .open = form { return .queue }
    return .asList
  }

  /// Nowa linia może przejąć widok: jak `WidgetAutoOpen.mayTakeOver`, ale nigdy pod kartą Glauki.
  public static func mayTakeOver(expanded: Bool, singleAutoLineStanding: Bool, cardUp: Bool) -> Bool {
    !cardUp && WidgetAutoOpen.mayTakeOver(expanded: expanded, singleAutoLineStanding: singleAutoLineStanding)
  }

  /// Odstęp od zamknięcia karty do pokazania linii z kolejki (ms).
  public static let resumeAfterCardMs = WidgetLineTiming.autoOpenGapMs

  /// Schowanie po terminie liczy się jako zignorowanie tylko, gdy linia naprawdę stała sama (nie pod kartą).
  public static func countsAsIgnored(timedOut: Bool, linkUp: Bool, heldByCard: Bool) -> Bool {
    !heldByCard && WidgetAutoOpen.countsAsIgnored(timedOut: timedOut, linkUp: linkUp)
  }

  /// Termin linii po zamknięciu karty: tyle, ile zostało w chwili przykrycia, liczone od teraz (co najmniej łaska
  /// `openGraceMs`, żeby linia nie mignęła i nie zgasła w tej samej klatce co karta).
  public static func releasedLineUntil(lineUntil: Int, heldSince: Int, now: Int) -> Int {
    now + max(lineUntil - heldSince, WidgetLineTiming.openGraceMs)
  }

  /// Górna krawędź karty (punkty ekranu, y w górę): pod garbem Glauki, nie na nim.
  public static func cardTop(shellMinY: CGFloat, below: CGFloat) -> CGFloat { shellMinY - max(0, below) }

  /// Czas ruchu karty przy zmianie skorupy (s).
  public static let moveSeconds = 0.18

  public enum Move: Equatable, Sendable { case jump, animate, stay }

  /// Jak przestawić kartę: przy otwarciu skokiem (pojawia się od razu na miejscu), potem tylko ruchem 0,18 s.
  public static func move(opening: Bool, oldTop: CGFloat?, newTop: CGFloat) -> Move {
    if opening || oldTop == nil { return .jump }
    return abs(oldTop! - newTop) < 0.5 ? .stay : .animate
  }
}
