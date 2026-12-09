// Pytanie aplikacji w widgecie: klawisz przy fokusie skorupy (`OpenLineKeys`) i każda akcja karty (`OpenLineView.perform`)
// nic nie robią na karcie `appAsk`; kontroler bez włączonego widgetu odpowiada `noNotch` od razu; kliknięcie idzie
// drogą przycisku karty (`WidgetController.appAskTap`) i działa dopiero po przerwie. Kontroler bez startu: bez portów,
// bez panelu, zegar testu.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private func appAsk(_ id: String, sid: String = "sess0001") -> AppAsk {
  AppAsk(id: id, from: AppOpsCaller(sid8: sid, agent: .claude, folder: "site"), spec: AgentOperations.spec(.remoteAccess))
}

private func openLine(_ a: AppAsk) -> WidgetOpenLine? {
  var q = AppAskQueue()
  _ = q.offer(a, nowMs: 0, canShow: true)
  let face = AppAskFace.make(q.current!, row: nil, nowMs: 0, armed: true)
  return WidgetLines.appAskBody(a, face: face, r3: WidgetR3Context(), keepOpen: false).open
}

private func key(_ code: UInt16, _ chars: String, command: Bool = false) -> NSEvent {
  NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? [.command] : [], timestamp: 0,
                   windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                   isARepeat: false, keyCode: code)!
}

@MainActor
@Suite("Pytanie aplikacji · widget")
struct AppAskViewTests {
  final class Log { var calls: [String] = [] }

  func actions(_ log: Log) -> WidgetActions {
    var a = WidgetActions()
    a.focus = { id in log.calls.append("focus \(id)") }
    a.openHeader = { log.calls.append("header") }
    a.answerVoice = { id, _ in log.calls.append("voice \(id)") }
    a.answerOption = { id, _, _ in log.calls.append("option \(id)") }
    a.permission = { id, allow, _ in log.calls.append("permission \(id) \(allow)") }
    return a
  }

  /// Enter, spacja, cyfry, ⌘↵ i esc przy fokusie skorupy (np. otwarte pole „+” obok karty) nie odpowiadają na kartę.
  @Test func klawiszeNieOdpowiadaja() throws {
    let open = try #require(openLine(appAsk("a1")))
    let log = Log()
    for e in [key(36, "\r"), key(76, "\u{3}"), key(49, " "), key(18, "1"), key(19, "2"), key(83, "1"),
              key(36, "\r", command: true), key(53, "\u{1b}"), key(51, "\u{7f}", command: true), key(2, "d", command: true)] {
      #expect(!OpenLineKeys.handle(e, open: open, actions: actions(log)), "kod \(e.keyCode)")
    }
    for a: WidgetOpenCard.Action in [.allow, .deny, .option(0), .sendPicked, .later, .speak, .terminal, .none] {
      OpenLineView.perform(a, open: open, picked: [0], actions: actions(log))
    }
    #expect(log.calls.isEmpty, "karta pytania aplikacji nie ma akcji poza kliknięciem przycisku")
  }

  /// Widget wyłączony (kontroler bez startu): `noNotch` od razu, karta nie staje.
  @Test func widgetWylaczonyNoNotch() {
    let c = WidgetController()
    var got: [AppAskAnswer] = []
    c.ask(appAsk("a1")) { got.append($0) }
    #expect(got == [.noNotch])
    #expect(c.appAsks.queue.isEmpty)
  }

  /// Kliknięcie przycisku karty drogą widoku: przed przerwą nic, po przerwie `clicked`, dokładnie raz.
  @Test func klikniecieDrogaPrzycisku() {
    let c = WidgetController()
    var clock = 50_000
    c.appAsks.now = { clock }
    c.appAsks.canShow = { true }
    var got: [AppAskAnswer] = []
    c.ask(appAsk("a1")) { got.append($0) }
    #expect(got.isEmpty && c.appAsks.queue.current?.ask.id == "a1")
    c.appAskTap("a1", .button)
    clock += 999
    c.appAskTap("a1", .button)
    #expect(got.isEmpty, "kliknięcie przed przerwą")
    clock += 1
    c.appAskTap("a1", .button)
    c.appAskTap("a1", .button)
    #expect(got == [.clicked])
    #expect(c.appAsks.queue.isEmpty)
  }

  /// „Not now” drogą widoku działa od pierwszej chwili, przycisk zgody nie; odmowa dokładnie raz.
  @Test func notNowDrogaPrzyciskuOdRazu() {
    let c = WidgetController()
    var clock = 50_000
    c.appAsks.now = { clock }
    c.appAsks.canShow = { true }
    var got: [AppAskAnswer] = []
    c.ask(appAsk("a1")) { got.append($0) }
    c.appAskTap("a1", .button)
    #expect(got.isEmpty, "przycisk zgody przed przerwą")
    clock += 10
    c.appAskTap("a1", .notNow)
    c.appAskTap("a1", .notNow)
    #expect(got == [.notNow])
    #expect(c.appAsks.queue.isEmpty)
    var again: [AppAskAnswer] = []
    c.ask(appAsk("a2")) { again.append($0) }
    #expect(again == [.coolingDown])
  }

  /// Mac śpi dłużej niż termin karty: po wybudzeniu karta od razu znika z `timeout` (bez czekania na zegar
  /// odliczania), a kliknięcie po terminie nie daje zgody. Zegar i wybudzenie to atrapy; odliczanie jest wstrzymane
  /// (zaplanowane kroki nie ruszają), więc jedyną drogą do terminu jest obsługa wybudzenia.
  @Test func poWybudzeniuKartaPoTerminieToTimeout() async throws {
    let c = WidgetController()
    var ticks: [DispatchWorkItem] = []
    c.appAskSchedule = { ticks.append($0) }
    var clock = 50_000
    c.appAsks.now = { clock }
    c.appAsks.canShow = { true }
    let center = NotificationCenter()
    c.observeWake(center)
    var got: [AppAskAnswer] = []
    c.ask(appAsk("a1")) { got.append($0) }
    clock += 2_000
    #expect(got.isEmpty && c.appAsks.queue.armed(nowMs: clock))
    // Uśpienie: zegar ciągły biegnie dalej, nikt nie woła odliczania.
    clock += AgentCopy.askSeconds * 1000 + 75_000
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    for _ in 0..<10 where got.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(got == [.timeout])
    #expect(c.appAsks.queue.isEmpty)
    c.appAskTap("a1", .button)
    #expect(got == [.timeout], "kliknięcie po terminie")
    // Kontrola: wybudzenie przed terminem zostawia kartę.
    c.ask(appAsk("a2", sid: "sess0002")) { got.append($0) }
    center.post(name: NSWorkspace.didWakeNotification, object: nil)
    for _ in 0..<5 { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(c.appAsks.queue.current?.ask.id == "a2" && got == [.timeout])
    #expect(!ticks.isEmpty, "odliczanie zaplanowane, ale wstrzymane")
    ticks.forEach { $0.cancel() }
  }

  /// Kliknięcie po terminie także bez wybudzenia (zegar przeskoczył, odliczanie jeszcze nie ruszyło): nie daje zgody.
  @Test func klikniecieKontroleraPoTerminieNieDajeZgody() {
    let c = WidgetController()
    var clock = 50_000
    c.appAsks.now = { clock }
    c.appAsks.canShow = { true }
    var got: [AppAskAnswer] = []
    c.ask(appAsk("a1")) { got.append($0) }
    clock += AgentCopy.askSeconds * 1000
    c.appAskTap("a1", .button)
    #expect(!got.contains(.clicked))
  }

  /// Zegar kart pytania biegnie w czasie uśpienia Maca: zegar ciągły `CLOCK_MONOTONIC`, nie `systemUptime`, który we
  /// śnie stoi. Domyślny zegar kontrolera to ten sam zegar.
  @Test func zegarKartCiaglyTakzeWeSnie() {
    let mono = Int(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000)
    #expect(abs(WidgetController.askClockMs() - mono) < 1_000)
    #expect(abs(WidgetController().appAsks.now() - mono) < 1_000)
  }

  /// Szara linia śladu z kontrolera: zdanie aplikacji w jednym wierszu, bez zgłaszania błędu przy wyłączonym widgecie.
  @Test func sladBezWidgetu() {
    let c = WidgetController()
    var shown: [String] = []
    c.appAsks.onTrail = { shown.append($0) }
    c.showTrail(AppAskTrailLine(caller: .codex, key: .notchSound, value: "off"))
    #expect(shown == ["Codex changed “\(AgentOperations.spec(.notchSound).label)” to off."])
  }
}
