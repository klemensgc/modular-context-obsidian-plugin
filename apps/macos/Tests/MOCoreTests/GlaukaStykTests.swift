// GlaukaStykTests (runda 3, 17.11): styk karty Glauki z linią agenta rozłożoną samoczynnie. Pierwszeństwo ma karta
// Glauki, bo otworzył ją sam użytkownik — kolejka pod kartą, pytanie po 600 ms od zamknięcia, licznik zignorowań
// bez zmian, linia rozłożona wcześniej nie gaśnie pod kartą, uzbrojenie 450 ms bez zmian, karta pod garbem.
import CoreGraphics
import Foundation
import Testing
@testable import MOCore

private let perm = WidgetPermission(tool: "Bash", command: "npm test", requestId: "rq1")

private func asking(_ id: String) -> WidgetAgent {
  var a = WidgetAgent(id: id, name: id, group: "needs", lastActive: 1_000, inPlugin: true)
  a.permission = perm
  return a
}

@Suite struct GlaukaStykTests {
  @Test func kartaOtwartaNowePytanieIdzieDoKolejki() {
    let f = WidgetAutoOpen.form(.alarm(agentId: "p"), agent: asking("p"), mine: true, linkUp: true, sending: false,
                                memory: WidgetAutoOpenMemory())
    #expect(f == .open(agentId: "p"))
    #expect(WidgetGlaukaYield.offer(f, cardUp: true) == .queue)
    #expect(WidgetGlaukaYield.offer(f, cardUp: false) == .normal)
    #expect(!WidgetGlaukaYield.mayTakeOver(expanded: false, singleAutoLineStanding: false, cardUp: true))
    #expect(WidgetGlaukaYield.mayTakeOver(expanded: false, singleAutoLineStanding: false, cardUp: false))
    // Kolejka linii: pytanie czeka, nic nie wychodzi na ekran.
    var lines = WidgetAutoLines()
    let r = lines.offer(.alarm(agentId: "p"), now: 0, expanded: true, listShown: false)
    #expect(r.show == nil)
    #expect(lines.pending == [.alarm(agentId: "p")])
  }

  @Test func jednoliniowePodKartaJakPrzyLiscie() {
    #expect(WidgetGlaukaYield.offer(.line, cardUp: true) == .asList)
    #expect(WidgetGlaukaYield.offer(.none, cardUp: true) == .asList)
  }

  @Test func zamkniecieKartyPytaniePo600ms() {
    #expect(WidgetGlaukaYield.resumeAfterCardMs == 600)
    var lines = WidgetAutoLines()
    _ = lines.offer(.alarm(agentId: "p"), now: 0, expanded: true, listShown: false)
    // Karta zamknięta w 5 000, wznowienie z kolejki w 5 600.
    #expect(lines.resume(now: 5_000 + WidgetGlaukaYield.resumeAfterCardMs) == .alarm(agentId: "p"))
  }

  @Test func czekanieNieLiczySieJakoZignorowanie() {
    var m = WidgetAutoOpenMemory()
    m.shown("p", key: "p:rq1")
    // Linia schowana pod kartą (termin zatrzymany) nie dokłada zignorowania; bez karty — dokłada jak dotąd.
    if WidgetGlaukaYield.countsAsIgnored(timedOut: true, linkUp: true, heldByCard: true) { m.ignored("p", key: "p:rq1") }
    #expect(m.ignoredCount("p", key: "p:rq1") == 0)
    #expect(WidgetGlaukaYield.countsAsIgnored(timedOut: true, linkUp: true, heldByCard: false))
  }

  @Test func liniaRozlozonaWczesniejNieGasniePodKarta() {
    var m = WidgetStateMachine()
    _ = m.handle(.line(untilMs: 10_000), now: 0)
    m.holdLine(true, now: 4_000)                  // karta weszła po 4 s, zostało 6 s
    #expect(m.nextDeadline == nil)
    m.tick(now: 60_000)
    #expect(m.lineActive)
    m.holdLine(false, now: 60_000)                // karta zamknięta: termin wraca (6 s od teraz)
    #expect(m.nextDeadline == 66_000)
    m.tick(now: 65_999)
    #expect(m.lineActive)
    m.tick(now: 66_000)
    #expect(!m.lineActive)
  }

  @Test func terminPoZamknieciuCoNajmniejLaska() {
    #expect(WidgetGlaukaYield.releasedLineUntil(lineUntil: 10_000, heldSince: 9_990, now: 20_000) == 20_400)
    // Bez linii przykrycie nic nie robi.
    var m = WidgetStateMachine()
    m.holdLine(true, now: 0)
    #expect(m.lineHeldSince == nil)
  }

  @Test func uzbrojenie450msBezZmian() {
    #expect(WidgetLineTiming.autoOpenArmMs == 450)
    #expect(!WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_449))
    #expect(WidgetAutoOpen.armed(shownAtMs: 1_000, now: 1_450))
  }

  @Test func kartaPodGarbemIBezPodskoku() {
    #expect(WidgetGlaukaYield.cardTop(shellMinY: 800, below: 15) == 785)
    #expect(WidgetGlaukaYield.cardTop(shellMinY: 800, below: 0) == 800)
    #expect(WidgetGlaukaYield.move(opening: true, oldTop: 700, newTop: 785) == .jump)
    #expect(WidgetGlaukaYield.move(opening: false, oldTop: 785, newTop: 785) == .stay)
    #expect(WidgetGlaukaYield.move(opening: false, oldTop: 785, newTop: 700) == .animate)
    #expect(WidgetGlaukaYield.moveSeconds == 0.18)
  }

  @Test func podswietlenieGasniePrzezOstatnie400ms() {
    #expect(GlaukaDraftCard.highlightFadeMs == 800)
  }
}
