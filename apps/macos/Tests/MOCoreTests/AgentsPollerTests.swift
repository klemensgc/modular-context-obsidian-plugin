// AgentsPollerTests (WP-DESKTOP DT-5; R1): odczyt na atrapie HTTP i ręcznym zegarze — ścieżka z `monitor=1`, rytm
// 2 s / 1 s, odstęp wykładniczy przy martwym demonie, „demon nie działa” po dwóch porażkach, powrót, jedno żądanie
// naraz, wynik po `stop()` odrzucony, klasy porażek (bez treści).
import Foundation
import Testing
@testable import MOCore

/// Atrapa: żądania czekają na ręczną odpowiedź, zegar to lista odroczeń.
private final class Rig {
  var requests: [(path: String, timeoutMs: Int, done: (LocalHTTPResult) -> Void)] = []
  var timers: [(delayMs: Int, fire: () -> Void, cancelled: Bool)] = []
  var snapshots: [AgentsSnapshot] = []
  var links: [AgentsLink] = []
  lazy var poller: AgentsPoller = {
    let p = AgentsPoller(fetch: { [unowned self] path, timeoutMs, done in self.requests.append((path, timeoutMs, done)) },
                         after: { [unowned self] delayMs, fire in
                           let i = self.timers.count
                           self.timers.append((delayMs, fire, false))
                           return { [unowned self] in self.timers[i].cancelled = true }
                         })
    p.onSnapshot = { [unowned self] s in self.snapshots.append(s) }
    p.onLinkChange = { [unowned self] l in self.links.append(l) }
    return p
  }()

  var pendingTimers: [Int] { timers.filter { !$0.cancelled }.map(\.delayMs) }

  /// Odpowiada na najstarsze żądanie.
  func respond(_ r: LocalHTTPResult) {
    let q = requests.removeFirst()
    q.done(r)
  }

  /// Odpala ostatni nieanulowany zegar.
  func fireTimer() {
    guard let i = timers.lastIndex(where: { !$0.cancelled }) else { Issue.record("brak zegara"); return }
    timers[i].cancelled = true
    timers[i].fire()
  }
}

private let okBody = widgetAgentsJSON(rows: [widgetRowJSON(id: "c:aaaaaaaa-1", name: "A", group: "working")])

@Suite struct AgentsPollerTests {
  @Test func rytmIOdstepy() {
    let s = AgentsPollSchedule()
    #expect(s.delayMs(expanded: false, failures: 0) == 2_000)
    #expect(s.delayMs(expanded: true, failures: 0) == 1_000)
    #expect((1...7).map { s.delayMs(expanded: true, failures: $0) } == [2_000, 4_000, 8_000, 15_000, 30_000, 30_000, 30_000])
    #expect(s.downAfterFailures == 2)
  }

  @Test func pierwszyOdczytOdRazuZMonitor() {
    let rig = Rig()
    rig.poller.start()
    #expect(rig.requests.count == 1)
    #expect(rig.requests[0].path == "/api/agents?monitor=1" && rig.requests[0].timeoutMs == 1_500)
    rig.respond(.response(status: 200, body: okBody))
    #expect(rig.snapshots.count == 1 && rig.snapshots[0].agents.count == 1)
    #expect(rig.links == [.up] && rig.poller.link == .up)
    #expect(rig.pendingTimers == [2_000])
    rig.fireTimer()
    #expect(rig.requests.count == 1 && rig.requests[0].path.hasSuffix("monitor=1"))
  }

  @Test func rozwiniecieCzytaCzesciejIOdRazu() {
    let rig = Rig()
    rig.poller.start()
    rig.respond(.response(status: 200, body: okBody))
    #expect(rig.pendingTimers == [2_000])
    rig.poller.expanded = true                     // odczyt od razu, zegar spoczynku anulowany
    #expect(rig.requests.count == 1 && rig.pendingTimers.isEmpty)
    rig.respond(.response(status: 200, body: okBody))
    #expect(rig.pendingTimers == [1_000])
    rig.poller.expanded = false
    #expect(rig.pendingTimers == [2_000] && rig.requests.isEmpty)
  }

  @Test func martwyDemonOdstepIStanDown() {
    let rig = Rig()
    rig.poller.start()
    rig.respond(.failed(timeout: false))
    #expect(rig.poller.link == .connecting && rig.links.isEmpty)    // jedna porażka: jeszcze nie „nie działa”
    #expect(rig.pendingTimers == [2_000] && rig.poller.lastFailure == .unreachable)
    rig.fireTimer()
    rig.respond(.failed(timeout: true))
    #expect(rig.poller.link == .down(failures: 2) && rig.links == [.down(failures: 2)])
    #expect(rig.pendingTimers == [4_000] && rig.poller.lastFailure == .timeout)
    rig.fireTimer()
    rig.respond(.response(status: 503, body: Data()))
    #expect(rig.links == [.down(failures: 2)])                     // dalsze porażki bez powtórnego zgłoszenia
    #expect(rig.poller.link == .down(failures: 3) && rig.pendingTimers == [8_000])
    rig.poller.expanded = true                                      // przy awarii rozwinięcie nie przyspiesza
    #expect(rig.requests.isEmpty && rig.pendingTimers == [8_000])
    rig.fireTimer()
    rig.respond(.response(status: 200, body: okBody))               // powrót
    #expect(rig.links == [.down(failures: 2), .up] && rig.poller.failures == 0 && rig.pendingTimers == [1_000])
  }

  @Test func klasyPorazek() {
    #expect(AgentsPoller.interpret(.failed(timeout: false)) == .failure(.unreachable))
    #expect(AgentsPoller.interpret(.failed(timeout: true)) == .failure(.timeout))
    #expect(AgentsPoller.interpret(.response(status: 403, body: Data("Forbidden".utf8))) == .failure(.status(403)))
    #expect(AgentsPoller.interpret(.response(status: 200, body: Data("<html>".utf8))) == .failure(.badJSON))
    let big = Data(count: LocalHTTP.maxBody + 1)
    #expect(AgentsPoller.interpret(.response(status: 200, body: big)) == .failure(.tooLarge))
    #expect(AgentsPollFailure.status(403).logName == "http-403" && AgentsPollFailure.badJSON.logName == "bad-json")
  }

  @Test func jednoZadanieNaraz() {
    let rig = Rig()
    rig.poller.start()
    rig.poller.pollNow()
    rig.poller.start()                                              // idempotentny
    #expect(rig.requests.count == 1)
  }

  @Test func stopOdrzucaOdpowiedzWLocie() {
    let rig = Rig()
    rig.poller.start()
    rig.respond(.response(status: 200, body: okBody))
    rig.fireTimer()
    #expect(rig.requests.count == 1)
    rig.poller.stop()
    #expect(rig.poller.link == .connecting && rig.links == [.up, .connecting] && rig.pendingTimers.isEmpty)
    rig.respond(.response(status: 200, body: okBody))               // spóźniona odpowiedź
    #expect(rig.snapshots.count == 1 && rig.pendingTimers.isEmpty)
    rig.poller.start()                                              // ponowny start działa
    #expect(rig.requests.count == 1)
  }

  @Test func zegarSprzedStopuNieOdczytuje() {
    let rig = Rig()
    rig.poller.start()
    rig.respond(.response(status: 200, body: okBody))
    let stale = rig.timers.last!.fire
    rig.poller.stop()
    rig.poller.start()
    #expect(rig.requests.count == 1)
    stale()                                                         // zegar starego pokolenia
    #expect(rig.requests.count == 1)
  }
}

