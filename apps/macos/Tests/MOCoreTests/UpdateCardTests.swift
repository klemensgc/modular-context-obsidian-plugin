// Karta pytania o restart pod wcięciem: kursor nad kartą wstrzymuje termin (tego uprząż zachowania nie sprawdza —
// śledzenie kursora nie dostaje zdarzeń z uprzęży). Reszta (pojawienie się, termin 10 s, uzbrojenie, „Later”, restart
// tylko po kliknięciu, więcej pracy = okno) jest w uprzęży K9 prawdziwą drogą.
import Testing
@testable import MOCore

@Suite struct UpdateCardTests {
  @Test func kursorWstrzymujeTermin() {
    var s = UpdateCardSession(shownAt: 0)
    s.hover(true, now: 3_000)
    #expect(s.tick(now: 60_000) == nil, "kursor nad kartą: termin stoi")
    s.hover(false, now: 60_000)
    #expect(s.tick(now: 66_999) == nil, "po zjechaniu zostaje reszta z chwili wejścia (7 s)")
    #expect(s.tick(now: 67_000) == .expired)
    #expect(s.tick(now: 68_000) == nil && s.choose(.restart, now: 68_000) == nil, "po terminie nic więcej")

    var g = UpdateCardSession(shownAt: 0)
    g.hover(true, now: 9_990)
    g.hover(false, now: 20_000)
    #expect(g.tick(now: 20_000 + UpdateCardTiming.graceMs - 1) == nil, "zjechanie tuż przed terminem: co najmniej łaska")
    #expect(g.tick(now: 20_000 + UpdateCardTiming.graceMs) == .expired)
  }

  /// „Restart now” z karty: ta sama reguła co powiadomienie (n2). Te same liczniki nie znaczą tej samej pracy.
  @Test func restartZKartyTylkoBezPracy() {
    typealias I = RestartImpact
    let rows: [(shown: I, now: I, want: RestartPromptPolicy.NotificationChoice, why: String)] = [
      (I(working: 0, waiting: 0, tasks: 0), I(working: 0, waiting: 0, tasks: 0), .restart, "bez pracy: restart od razu"),
      (I(working: 2, waiting: 0, tasks: 0), I(working: 2, waiting: 0, tasks: 0), .restart, "agenci w terminalach zostają: restart"),
      (I(working: 0, waiting: 0, tasks: 1), I(working: 0, waiting: 0, tasks: 1), .ask, "te same liczniki, inne zadanie: okno"),
      (I(working: 0, waiting: 1, tasks: 0), I(working: 0, waiting: 1, tasks: 0), .ask, "te same liczniki, inne pytanie: okno"),
      (I(working: 0, waiting: 0, tasks: 2), I(working: 0, waiting: 0, tasks: 1), .ask, "mniej zadań, ale coś pracuje: okno"),
      (I(working: 0, waiting: 0, tasks: 0), I(working: 0, waiting: 0, tasks: 1), .ask, "przybyło zadanie: okno"),
      (I(working: 0, waiting: 0, tasks: 1), I(working: 0, waiting: 0, tasks: 0), .restart, "zadanie się skończyło: restart"),
    ]
    for r in rows {
      #expect(RestartPromptPolicy.cardRestart(shown: r.shown, now: r.now) == r.want, "\(r.why)")
    }
  }
}
