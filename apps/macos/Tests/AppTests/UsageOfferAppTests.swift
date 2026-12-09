// Propozycja dźwięku i banerów przy wcięciu przez prawdziwy kontroler widgetu i prawdziwy widok karty:
//   · trzy przyciski karty („Not now”, „Set up with Claude”, „Turn on”) naciska prawdziwe zdarzenie myszy w oknie
//     przezroczystym; Enter i spacja w tym oknie nie naciskają żadnego;
//   · karta staje dopiero w odłożonym sprawdzeniu po linii powrotu, nie wchodzi na inne pytanie aplikacji, a „Turn on”
//     działa dopiero po przerwie i włącza tylko to, co wyłączone;
//   · „Turn on” zamyka propozycję na stałe dopiero po potwierdzonym zapisie; zapis nieudany = jedno zdanie i powrót
//     następnego dnia;
//   · karta nie staje, gdy agent czeka na człowieka (także w „Others”), przy nieobecności i przy otwartym polu „+”,
//     a stojąca ustępuje agentowi, który zaczął czekać, i prośbie agenta (bez liczenia jako „Not now”);
//   · „Not now” przeżywa restart (nowy kontroler na tym samym magazynie);
//   · „Set up with Claude” otwiera pole przewodnika z tematem i NIC nie uruchamia: bez „Start” zero wywołań usługi
//     i zero `spawn`; dopiero „Start” wysyła `POST /api/spawn` z tekstem tematu (zestaw `HubAddFolderTests`, bo
//     podmienia statyczne `HubController.sources`); przy wyłączonym przełączniku sterowania albo bez Claude Code
//     przycisku nie ma, a droga otwarcia przewodnika odmawia.
// Bez portów, bez dźwięków, magazyn w pamięci, zegar testu.
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

private let day = 86_400.0
private let t0 = 1_800_000_000.0

private func offerCard(guide: Bool = true) -> UsageOfferCard {
  UsageOfferCard(count: 4, soundOff: true, bannersOff: false, pinned: true, guide: guide)
}

/// Kontroler bez startu z magazynem w pamięci: pierwszy start 4 dni temu, dźwięk wyłączony, banery włączone,
/// odłożone sprawdzenia zbierane w `items` (biegną tylko na żądanie testu).
@MainActor private final class Rig {
  let c = WidgetController()
  let mem: MemoryFlagStorage
  var clock = 50_000
  var now = t0 + 4 * day
  var items: [DispatchWorkItem] = []
  var turnedOn: [(Bool, Bool)] = []
  /// Odpowiedzi zapisu „Turn on” (test woła je sam: udany albo nieudany zapis).
  var saves: [(Bool) -> Void] = []

  init(mem: MemoryFlagStorage = MemoryFlagStorage(), launched: Bool = true) {
    self.mem = mem
    c.usageOffer = UsageOfferStore(storage: mem)
    if launched { c.usageOffer.update { UsageOffer.launched(&$0, now: t0) } }
    c.usageNow = { [unowned self] in self.now }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    c.usageCalendar = cal
    c.usageSignals = { $0(false, true) }
    c.usageSchedule = { [unowned self] _, item in self.items.append(item) }
    c.usageGuideAvailable = { true }
    c.usageTurnOn = { [unowned self] s, b, done in
      self.turnedOn.append((s, b))
      self.saves.append(done)
    }
    c.hiddenAgents = WidgetHiddenAgentsStore(path: nil, nowMs: 0)
    c.appAsks.now = { [unowned self] in self.clock }
    c.appAsks.canShow = { true }
    c.appAskSchedule = { _ in }
  }

  /// Odłożone sprawdzenie (ostatnie zaplanowane).
  func runLater() { items.popLast()?.perform() }
  var cardUp: Bool { c.appAsks.queue.current?.ask.id == UsageOffer.askId }

  /// Karta propozycji po linii powrotu (dźwięk wyłączony, 3 z linii powrotu).
  func showCard() {
    c.usageReturned(finished: 3, waiting: 0)
    runLater()
  }
}

/// Migawka usługi: Sam pracuje; z `waits` Nora czeka na człowieka (karta Allow) na liście głównej albo w „Others”.
private func snapshot(waits: Bool = false, inOthers: Bool = false, away: WidgetAwayPhase? = nil) -> AgentsSnapshot {
  var sam = WidgetAgent(id: "c:sam00001", name: "Sam", group: "working", detailKind: "doing", detailText: "Working",
                        lastActive: 1, inPlugin: true)
  sam.sessionId = "S-SAM-00001"
  var rows = [sam]
  if waits {
    var nora = WidgetAgent(id: "c:nora0001", name: "Nora", group: "needs", detailKind: "permission", detailText: "Allow?",
                           lastActive: 1, inPlugin: true)
    nora.sessionId = "S-NORA-0001"
    rows.append(nora)
  }
  var s = AgentsSnapshot(now: 1, agents: rows)
  s.mine = WidgetMine(visible: rows.filter { !inOthers || $0.id == sam.id }.map(\.id),
                      others: inOthers ? rows.filter { $0.id != sam.id }.map(\.id) : [])
  s.mine?.unseenKnown = true
  s.glauka = false
  if let away { s.away = WidgetAwayState(id: "w1", state: away) }
  return s
}

@MainActor private func settle(_ w: NSWindow) {
  for _ in 0..<6 { w.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
}

/// Prawdziwe kliknięcie myszą (wciśnięcie i puszczenie) w punkcie okna.
@MainActor private func click(_ w: NSWindow, at p: NSPoint) {
  for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                     pressure: type == .leftMouseDown ? 1 : 0) else { return }
    w.sendEvent(e)
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
}

@MainActor private func key(_ w: NSWindow, _ code: UInt16, _ chars: String) {
  for type in [NSEvent.EventType.keyDown, .keyUp] {
    guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                   windowNumber: w.windowNumber, context: nil, characters: chars,
                                   charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
    w.sendEvent(e)
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
}

@MainActor
@Suite("Propozycja dźwięku i banerów · widget")
struct UsageOfferAppTests {
  /// Karta w oknie przezroczystym; klik co 3 pt wzdłuż rzędu przycisków (od lewej): trafione przyciski w kolejności.
  @Test func trzyPrzyciskiPrawdziwymKliknieciemBezKlawiszy() throws {
    let a = AppAsk(offer: offerCard())
    var q = AppAskQueue()
    _ = q.offer(a, nowMs: 0, canShow: true)
    let face = AppAskFace.make(try #require(q.current), row: nil, nowMs: 0, armed: true)
    var r3 = WidgetR3Context()
    r3.listWidth = 460
    let open = try #require(WidgetLines.appAskBody(a, face: face, r3: r3, keepOpen: false).open)
    var taps: [AppAskChoice] = []
    let host = NSHostingView(rootView: AppAskCardView(face: face, geometry: open.card) { taps.append($0) }
      .frame(width: 460))
    let size = host.fittingSize
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = host
    w.stageKeyAndFront()
    defer { w.close() }
    settle(w)
    let y = R2CardLayout.pad + R2CardLayout.action / 2
    var hits: [AppAskChoice] = []
    for x in stride(from: CGFloat(2), to: size.width - 2, by: 3) {
      taps = []
      click(w, at: NSPoint(x: x, y: y))
      if let t = taps.first, hits.last != t { hits.append(t) }
    }
    #expect(hits == [.notNow, .second, .button], "\(hits)")
    taps = []
    for (code, ch) in [(UInt16(36), "\r"), (49, " "), (76, "\u{3}"), (48, "\t")] {
      key(w, code, ch)
      key(w, code, ch)
    }
    #expect(taps.isEmpty, "klawisz nacisnął przycisk karty: \(taps)")
    #expect(w.firstResponder == nil || !(w.firstResponder is NSButton), "przycisk wziął fokus")
  }

  /// Karta dopiero w sprawdzeniu po linii powrotu; „Turn on” po przerwie włącza tylko dźwięk; propozycja nie wraca.
  @Test func poLiniiPowrotuTurnOnPoPrzerwie() {
    let r = Rig()
    r.c.usageReturned(finished: 2, waiting: 1)
    #expect(!r.cardUp, "karta przed zniknięciem linii powrotu")
    #expect(r.items.count == 1)
    r.runLater()
    #expect(r.cardUp)
    let face = AppAskFace.make(r.c.appAsks.queue.current!, row: nil, nowMs: r.clock, armed: true)
    #expect(face.sentence == AgentCopy.usageOfferSentence(3) && face.second == AgentCopy.setUpWithClaude)
    r.c.appAskTap(UsageOffer.askId, .button)
    r.clock += AgentCopy.buttonDelayMs - 1
    r.c.appAskTap(UsageOffer.askId, .button)
    #expect(r.turnedOn.isEmpty && r.cardUp, "przycisk przed przerwą")
    r.clock += 1
    r.c.appAskTap(UsageOffer.askId, .button)
    #expect(r.turnedOn.count == 1 && r.turnedOn.first! == (true, false))
    #expect(!r.cardUp && !r.c.usageOffer.load().done, "zamknięta na stałe przed potwierdzeniem zapisu")
    r.saves.removeFirst()(true)
    #expect(r.c.usageOffer.load().done)
    r.now += day
    r.c.usageReturned(finished: 5, waiting: 0)
    r.runLater()
    #expect(!r.cardUp, "po „Turn on” propozycja nie wraca")
  }

  /// Inne pytanie aplikacji na ekranie: karta propozycji nie staje, sprawdzenie odłożone na później.
  @Test func nieWchodziNaPytanieAplikacji() {
    let r = Rig()
    r.c.ask(AppAsk(id: "a1", from: AppOpsCaller(sid8: "sess0001", agent: .claude, folder: "site"),
                   spec: AgentOperations.spec(.remoteAccess))) { _ in }
    r.c.usageReturned(finished: 3, waiting: 0)
    r.runLater()
    #expect(r.c.appAsks.queue.all.map(\.ask.id) == ["a1"])
    #expect(r.items.count == 1, "sprawdzenie odłożone, nie porzucone")
  }

  /// „Turn on” bez potwierdzonego zapisu: propozycja nie jest zamknięta, dziś nie wraca, jutro tak.
  @Test func turnOnNieudanyWracaNastepnegoDnia() {
    let r = Rig()
    r.showCard()
    #expect(r.cardUp)
    r.clock += AgentCopy.buttonDelayMs
    r.c.appAskTap(UsageOffer.askId, .button)
    r.saves.removeFirst()(false)
    let st = r.c.usageOffer.load()
    #expect(!st.done && st.notNowAt == nil, "porażka zapisu zamknęła propozycję albo liczy się jak Not now")
    r.showCard()
    #expect(!r.cardUp, "drugi raz tego samego dnia")
    r.now += day
    r.showCard()
    #expect(r.cardUp, "po nieudanym zapisie propozycja wraca następnego dnia")
  }

  /// Agent czeka na człowieka (karta Allow), na liście głównej albo w „Others”: karta nie staje, sprawdzenie odłożone;
  /// po odpowiedzi agentowi karta staje.
  @Test(arguments: [false, true]) func czekajacyAgentWstrzymujeKarte(inOthers: Bool) {
    let r = Rig()
    r.c.received(snapshot(waits: true, inOthers: inOthers))
    r.showCard()
    #expect(!r.cardUp, "karta stanęła nad czekającym agentem")
    #expect(r.items.count == 1, "sprawdzenie odłożone, nie porzucone")
    r.c.received(snapshot())
    r.runLater()
    #expect(r.cardUp)
  }

  /// Stojąca karta ustępuje agentowi, który zaczął czekać: schodzi od razu, bez „Not now” i bez zniknięcia, a ten sam
  /// dzień jej nie liczy (wraca przy następnej linii powrotu).
  @Test func kartaUstepujeCzekajacemuAgentowi() {
    let r = Rig()
    r.c.received(snapshot())
    r.showCard()
    #expect(r.cardUp)
    r.c.received(snapshot(waits: true, inOthers: true))
    #expect(!r.cardUp, "karta zasłania czekającego agenta")
    let st = r.c.usageOffer.load()
    #expect(st.notNowAt == nil && st.timeouts == 0 && st.offerDay == nil && !st.done)
    r.c.received(snapshot())
    r.showCard()
    #expect(r.cardUp, "karta wraca przy następnej okazji")
  }

  /// Prośba agenta przy stojącej karcie propozycji: karta schodzi, prośba staje od razu.
  @Test func prosbaAgentaZdejmujeKarte() {
    let r = Rig()
    r.showCard()
    #expect(r.cardUp)
    var answer: AppAskAnswer?
    r.c.ask(AppAsk(id: "a1", from: AppOpsCaller(sid8: "sess0001", agent: .claude, folder: "site"),
                   spec: AgentOperations.spec(.remoteAccess))) { answer = $0 }
    #expect(r.c.appAsks.queue.current?.ask.id == "a1" && answer == nil)
    #expect(r.c.usageOffer.load().offerDay == nil && r.c.usageOffer.load().notNowAt == nil)
  }

  /// Nieobecność człowieka: karta nie staje (i nie czeka w kolejce).
  @Test func nieobecnoscBezKarty() {
    let r = Rig()
    r.c.received(snapshot(away: .away))
    r.showCard()
    #expect(!r.cardUp && r.items.isEmpty)
  }

  /// Otwarte pole „+” przy wcięciu: karta czeka.
  @Test func otwartePolePlusWstrzymujeKarte() {
    let r = Rig()
    r.c.plus.loadAssist = { false }
    r.c.plus.openExample("Sam's example")
    #expect(r.c.plus.state.open)
    r.showCard()
    #expect(!r.cardUp && r.items.count == 1)
  }

  /// Oba sygnały włączone: bez karty.
  @Test func obaWlaczoneBezKarty() {
    let r = Rig()
    r.c.usageSignals = { $0(true, true) }
    r.c.usageReturned(finished: 3, waiting: 0)
    r.runLater()
    #expect(!r.cardUp && r.c.usageOffer.load().done)
  }

  /// „Not now” przeżywa restart: nowy kontroler na tym samym magazynie przez 7 dni nie pokazuje karty.
  @Test func notNowPrzezywaRestart() {
    let mem = MemoryFlagStorage()
    let r = Rig(mem: mem)
    r.c.usageReturned(finished: 3, waiting: 0)
    r.runLater()
    #expect(r.cardUp)
    r.c.appAskTap(UsageOffer.askId, .notNow)
    #expect(!r.cardUp && r.turnedOn.isEmpty)
    let again = Rig(mem: mem, launched: false)
    again.now = r.now + 3 * day
    again.c.usageReturned(finished: 4, waiting: 0)
    again.runLater()
    #expect(!again.cardUp)
    again.now = r.now + 7 * day
    again.c.usageReturned(finished: 4, waiting: 0)
    again.runLater()
    #expect(again.cardUp, "po 7 dniach karta wraca")
  }

  /// Bez przewodnika (przełącznik albo Claude Code): karta bez „Set up with Claude”.
  @Test func bezPrzewodnikaBezDrugiegoPrzycisku() {
    let r = Rig()
    r.c.usageGuideAvailable = { false }
    r.c.usageReturned(finished: 3, waiting: 0)
    r.runLater()
    #expect(r.cardUp && r.c.appAsks.queue.current?.ask.second == nil)
  }
}

private final class Service: DaemonPoster, @unchecked Sendable {
  var calls: [(path: String, body: [String: Any])] = []
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    let b = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    calls.append((path, b))
    switch path {
    case "/api/projects/add":
      completion(.response(status: 200, body: Data("{\"ok\":true,\"project\":{\"id\":\"p_0123abcd\",\"name\":\"modularOS-guide\"}}".utf8)))
    case "/api/spawn":
      completion(.response(status: 200, body: Data("{\"ok\":true,\"spawnId\":\"s_1\",\"provider\":\"claude\",\"target\":\"terminal\"}".utf8)))
    default:
      completion(.response(status: 404, body: Data()))
    }
  }
}

extension HubAddFolderTests {
  /// „Set up with Claude” na karcie: pole przewodnika z tematem, bez wywołań usługi i bez `spawn`; agent rusza dopiero
  /// po „Start”. Pada, gdy przycisk karty uruchamia agenta albo gdy pole dostaje inny tekst niż temat.
  @Test @MainActor func setUpWithClaudeOtwieraPoleBezStartu() async throws {
    let home = (NSTemporaryDirectory() as NSString).appendingPathComponent("mo-usage-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: home) }
    let svc = Service()
    let d = PlusAgentDriver()
    d.poster = { svc }
    d.deliver = { $0() }
    d.loadAssist = { false }
    d.saveAssist = { _ in }
    d.codexOn = { false }
    d.pickFolder = { _ in Issue.record("systemowy wybór folderu w polu przewodnika") }
    d.launchGuide = { req, poster, done in GuideLaunch.run(req, poster: poster, done: done) }
    var s = HubController.Sources()
    s.agentSwitchOn = { true }
    s.claudeInstalled = { true }
    s.notchReady = { true }
    s.plusBusy = { false }
    s.home = { home }
    s.showList = { Issue.record("okno zamiast pola"); return nil }
    s.openGuide = { d.openGuide($0) }
    HubController.sources = s
    defer { HubController.sources = HubController.Sources() }
    let skills = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Resources/Skills").path
    let g = GuideLaunch.skillSource, hp = GuideLaunch.hookPort
    GuideLaunch.skillSource = { skills + "/modularos-guide" }
    GuideLaunch.hookPort = { _ in nil }
    defer { GuideLaunch.skillSource = g; GuideLaunch.hookPort = hp }

    let r = Rig()
    r.c.usageGuideAvailable = { HubController.guideAvailable() }
    r.c.usageGuide = { HubController.askClaudeAbout($0) }
    r.c.usageReturned(finished: 3, waiting: 0)
    r.runLater()
    #expect(r.c.appAsks.queue.current?.ask.second == AgentCopy.setUpWithClaude)
    r.clock += AgentCopy.buttonDelayMs
    r.c.appAskTap(UsageOffer.askId, .second)
    for _ in 0..<50 where !d.state.open { try await Task.sleep(nanoseconds: 20_000_000) }
    #expect(d.state.open && d.state.draft == AgentCopy.usageOfferPrompt && d.state.primary == .start)
    #expect(svc.calls.isEmpty && d.spawnCalls == 0 && d.guideLaunches == 0, "agent ruszył bez „Start”")
    #expect(r.turnedOn.isEmpty && r.c.usageOffer.load().notNowAt != nil)
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(svc.calls.isEmpty && d.spawnCalls == 0, "agent ruszył później bez „Start”")
    d.start()
    #expect(svc.calls.map(\.path) == ["/api/projects/add", "/api/spawn"])
    #expect(svc.calls.last?.body["prompt"] as? String == AgentCopy.usageOfferPrompt && d.spawnCalls == 1)
  }

  /// Przełącznik sterowania wyłączony albo brak Claude Code: na karcie z prawdziwego kontrolera nie ma „Set up with
  /// Claude”, kliknięcie drugiego przycisku nic nie robi, a droga otwarcia przewodnika odmawia bez pola, bez okna
  /// i bez wywołań usługi. Pada, gdy którykolwiek strażnik przewodnika przepuszcza.
  @Test(arguments: [(false, true), (true, false)]) @MainActor
  func setUpWithClaudeBezPrzelacznikaIBezClaudeCode(switchOn: Bool, claude: Bool) async throws {
    let svc = Service()
    let d = PlusAgentDriver()
    d.poster = { svc }
    d.deliver = { $0() }
    d.loadAssist = { false }
    d.saveAssist = { _ in }
    d.codexOn = { false }
    var s = HubController.Sources()
    s.agentSwitchOn = { switchOn }
    s.claudeInstalled = { claude }
    s.notchReady = { true }
    s.plusBusy = { false }
    s.home = { NSTemporaryDirectory() }
    s.showList = { Issue.record("okno „Get started” bez przewodnika"); return nil }
    s.openGuide = { d.openGuide($0) }
    HubController.sources = s
    defer { HubController.sources = HubController.Sources() }

    #expect(!HubController.guideAvailable())
    let r = Rig()
    r.c.usageGuideAvailable = { HubController.guideAvailable() }
    r.c.usageGuide = { HubController.askClaudeAbout($0) }
    r.showCard()
    #expect(r.cardUp && r.c.appAsks.queue.current?.ask.second == nil, "przycisk przewodnika bez przewodnika")
    r.clock += AgentCopy.buttonDelayMs
    r.c.appAskTap(UsageOffer.askId, .second)
    #expect(r.cardUp, "drugi przycisk, którego nie ma, zadziałał")
    #expect(!HubController.askClaudeAbout(AgentCopy.usageOfferPrompt))
    try await Task.sleep(nanoseconds: 50_000_000)
    #expect(!d.state.open && svc.calls.isEmpty && d.spawnCalls == 0 && d.guideLaunches == 0)
  }
}
