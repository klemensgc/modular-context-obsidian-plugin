// UX1Tests:
//   P1 — klik „Answer” / „Show log” = `POST /api/focus {"id", "open": false}` z id TEGO agenta; terminal w Obsidianie →
//        aktywacja Obsidiana; brak terminala → „No terminal for this agent.” w wierszu Glauki; „Open board” tylko
//        w trybie z tablicą testową;
//   P2 — tryb domyślny = „Notch only” (bez sterownika modułu i okna tablicy), także dla pliku ustawień sprzed UX1;
//        menu paska bez wiersza modułu poza trybem urządzenia; zmiana na/z `device` = „Restart to apply”;
//   P3 — dźwięk domyślnie wyłączony (także dla starego pliku), „Mute / Unmute sounds” w menu paska, ciało do demona;
//   P4 — alarm po turze 20 s (`quiet` z demona) nie rozwija widgetu i nie ma znaczka dźwięku; po 90 s rozwija.
// Strażniki struktury (jak `LocalizableStringsTests`): kod aplikacji startuje sterownik tylko w trybie urządzenia,
// a „Answer” / „Show log” idą do `focusAgent`, nie do okna tablicy.
import Foundation
import Testing
@testable import MOCore

private let ekranik = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func zrodlo(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

/// Atrapa `Post`: zapisuje żądania, odpowiada podanym kodem i ciałem.
private final class AtrapaDemona {
  var zadania: [(path: String, body: [String: Any])] = []
  var status: Int?
  var odpowiedz: [String: Any]

  init(status: Int?, odpowiedz: [String: Any]) {
    self.status = status
    self.odpowiedz = odpowiedz
  }

  var klient: AgentFocusClient {
    AgentFocusClient { [self] path, body, done in
      zadania.append((path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
      done(status, (try? JSONSerialization.data(withJSONObject: odpowiedz)) ?? Data())
    }
  }
}

private func agent(_ id: String, _ group: String, name: String? = nil) -> WidgetAgent {
  WidgetAgent(id: id, name: name ?? id, group: group)
}

@Suite struct UX1Tests {
  // MARK: P2 — tryb

  @Test func trybDomyslnyToSamWidgetBezSterownikaITablicy() {
    #expect(AppMode.default == .notchOnly)
    #expect(WidgetSettings.defaults.appMode == .notchOnly)
    #expect(!AppMode.notchOnly.runsDevice && !AppMode.notchOnly.showsBoardWindow)
    #expect(AppMode.device.runsDevice && !AppMode.device.showsBoardWindow)
    #expect(!AppMode.testBoard.runsDevice && AppMode.testBoard.showsBoardWindow)
    // Plik sprzed UX1 (wersja 1, bez `appMode` i `soundsOn`) — „także po aktualizacji na tej maszynie”.
    let stary = WidgetSettings.decode(Data(#"{"version":1,"widgetEnabled":true,"readAloud":true,"readRemarks":false,"cloudVoice":true}"#.utf8))
    #expect(stary.appMode == .notchOnly && stary.soundsOn == false)
    #expect(WidgetSettings.decode(Data(#"{"appMode":"board"}"#.utf8)).appMode == .testBoard)
    #expect(WidgetSettings.decode(Data(#"{"appMode":"ekranik"}"#.utf8)).appMode == .notchOnly, "nieznany tryb = domyślny")
    let rt = WidgetSettings(appMode: .device, soundsOn: true)
    #expect(WidgetSettings.decode(rt.encoded()) == rt)
  }

  @Test func zmianaNaIZUrzadzeniaWymagaRestartu() {
    #expect(!AppMode.needsRestart(launched: .notchOnly, now: .testBoard))
    #expect(!AppMode.needsRestart(launched: .testBoard, now: .notchOnly))
    #expect(AppMode.needsRestart(launched: .notchOnly, now: .device))
    #expect(AppMode.needsRestart(launched: .device, now: .testBoard))
    #expect(!AppMode.needsRestart(launched: .device, now: .device))
    #expect(AppMode.allCases.map(\.title) == ["Notch only", "Notch + moduleONE device", "Notch + test board"])
  }

  /// WP-ONBOARDING2 D5 (zmienia UX1 P2 w części „podmenu w pasku”): tryb zmienia się w Settings › moduleONE, w menu
  /// zostaje tylko „Restart to Apply Mode”; wiersz modułu wyłącznie w trybie urządzenia.
  @Test func menuPaskaBezWierszaModuluPozaTrybemUrzadzenia() {
    func uklad(device: Bool, sounds: Bool = false, restart: Bool = false) -> [StatusMenuEntry] {
      StatusMenuLayout.entries(StatusMenuInput(agents: MenuAgents(mine: 2), runsDevice: device, module: .noDriver,
                                               soundsOn: sounds, restartNeeded: restart))
    }
    let notch = uklad(device: false)
    #expect(notch == [.header("2 agents · all quiet"), .separator, .settings, .setUp, .showGuide, .quit])
    #expect(!notch.contains { if case .module = $0 { return true } else { return false } }, "bez błędu sterownika")
    #expect(uklad(device: true).contains(.module(.noDriver)))
    #expect(uklad(device: false, restart: true).contains(.restartForMode))
  }

  // MARK: P3 — dźwięk

  @Test func dzwiekDomyslnieWylaczonyIJednoKlikniecieWMenu() throws {
    #expect(WidgetSettings.defaults.soundsOn == false)
    #expect(WidgetSettings.decode(nil).soundsOn == false)
    #expect(StatusMenuLayout.soundsTitle(on: true) == "Sounds: On")         // WP-ONBOARDING2 §3.3: stan, klik przełącza
    #expect(StatusMenuLayout.soundsTitle(on: false) == "Sounds: Off")
    #expect(StatusMenuEntry.sounds(on: false).isAction)
    let body = try #require(JSONSerialization.jsonObject(with: SettingsPatch.sounds(false)) as? [String: Any])
    #expect(body.count == 1 && body["alarmSound"] as? Bool == false)
  }

  // MARK: P1 — klik → terminal agenta

  @Test func klikWysylaFocusZIdAgentaIBezOtwieraniaNowegoTerminala() {
    let d = AtrapaDemona(status: 200, odpowiedz: ["ok": true, "result": "focused", "app": "obsidian"])
    var wynik: AgentFocusOutcome?
    d.klient.focus(agentId: "p:0:3") { wynik = $0 }
    #expect(d.zadania.count == 1)
    #expect(d.zadania.first?.path == "/api/focus")
    #expect(d.zadania.first?.body["id"] as? String == "p:0:3")
    #expect(d.zadania.first?.body["open"] as? Bool == false)
    #expect(wynik == .focused(app: "obsidian"))
    #expect(AgentFocus.bundleToActivate(wynik!) == "md.obsidian", "terminal w Obsidianie → Obsidian na wierzch")
    #expect(AgentFocus.notice(wynik!) == nil)
    // Terminal.app: demon aktywuje kartę sam.
    #expect(AgentFocus.bundleToActivate(.focused(app: "terminal")) == nil)
  }

  @Test func brakTerminalaToKomunikatWWidgecie() {
    for (status, ciało) in [(404, ["ok": false, "result": "gone"]), (200, ["ok": true, "result": "elsewhere"])] as [(Int, [String: Any])] {
      let d = AtrapaDemona(status: status, odpowiedz: ciało)
      var wynik: AgentFocusOutcome?
      d.klient.focus(agentId: "c:abc") { wynik = $0 }
      #expect(wynik == .noTerminal)
      #expect(AgentFocus.notice(.noTerminal) == "No terminal for this agent.")
    }
    let martwy = AtrapaDemona(status: nil, odpowiedz: [:])
    var w: AgentFocusOutcome?
    martwy.klient.focus(agentId: "c:abc") { w = $0 }
    #expect(w == .unreachable && AgentFocus.notice(.unreachable) != nil)
    // Informacja zastępuje zdanie Glauki w rozwiniętym widgecie (mina spokoju).
    let m = WidgetModel(snapshot: AgentsSnapshot(now: 1, watched: [], agents: [agent("a", "needs")]))
    let s = WidgetViewState.make(model: m, reason: .hover, flow: AlarmFlow(), link: .up,
                                 notice: AgentFocus.noTerminalText)
    #expect(s.body?.glauka?.text == "No terminal for this agent.")
    #expect(s.body?.glauka?.source == .notice && s.body?.glauka?.face == .calm)
  }

  @Test func openBoardTylkoWTrybieZTablicaTestowa() {
    let m = WidgetModel(snapshot: AgentsSnapshot(now: 1, watched: [], agents: [agent("a", "working")]))
    let bez = WidgetViewState.make(model: m, reason: .pinned, flow: AlarmFlow(), link: .up, boardAvailable: false)
    #expect(bez.body?.trailing.openBoard == false)
    let z = WidgetViewState.make(model: m, reason: .pinned, flow: AlarmFlow(), link: .up, boardAvailable: true)
    #expect(z.body?.trailing.openBoard == true)
  }

  @Test func strazniciKoduAplikacji() throws {
    let delegat = try zrodlo("Sources/moduleONE/App/AppDelegate.swift")
    let straz = try #require(delegat.range(of: "let device = AppModeWiring.shared.launched.runsDevice"))
    let blokUrzadzenia = try #require(delegat.range(of: "    if device {\n      // Transport obrazu"))
    let sterownik = try #require(delegat.range(of: "UsbDisplayDriver.shared.start()"))
    let koordynator = try #require(delegat.range(of: "DisplayCoordinator.shared.start()"))
    #expect(straz.lowerBound < blokUrzadzenia.lowerBound && blokUrzadzenia.lowerBound < sterownik.lowerBound
              && sterownik.lowerBound < koordynator.lowerBound, "sterownik i ekran modułu tylko w trybie urządzenia")
    #expect(delegat.components(separatedBy: "UsbDisplayDriver.shared.start()").count == 2)
    #expect(delegat.contains("guard device else {"), "Evict i płot kursora też tylko w trybie urządzenia")
    #expect(delegat.contains("MacBoardWindow.wasOpen, AppModeWiring.shared.current.showsBoardWindow"))
    let widget = try zrodlo("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(widget.contains("a.answer = { [weak self] id, key in self?.focusAgent(id, ackKey: key) }"))
    #expect(widget.contains("a.showLog = { [weak self] id, key in self?.focusAgent(id, ackKey: key) }"))
    #expect(widget.contains("m.newLoudAlarms(since: lastSnapshotModel)"))
    let tryb = try zrodlo("Sources/moduleONE/App/AppModeWiring.swift")
    #expect(tryb.contains("AppActions.shared.openBoard = m.showsBoardWindow ? { MacBoardWindow.show() } : nil"))
  }

  // MARK: P4 — próg minuty

  @Test func tura20sBezRozwinieciaTura90sRozwija() {
    let rows = [agent("w1", "done", name: "Effort")]
    let m0 = WidgetModel(snapshot: AgentsSnapshot(now: 1, watched: ["w1"], agents: rows))
    var s1 = AgentsSnapshot(now: 2, watched: ["w1"], alarms: [WidgetAlarm(id: "w1", kind: "done", at: 2, turnMs: 20_000, quiet: true)],
                            agents: rows)
    s1.alarmSound = true
    let m1 = WidgetModel(snapshot: s1)
    #expect(m1.newAlarms(since: m0).count == 1, "kropka i tak zmienia kolor (alarm w kolejce)")
    #expect(m1.newLoudAlarms(since: m0).isEmpty, "tura 20 s nie rozwija")
    var f = AlarmFlow()
    f.update(alarms: m1.alarms, fresh: [])
    let cicho = WidgetViewState.make(model: m1, reason: .alarm, flow: f, link: .up)
    #expect(cicho.body?.trailing.speaker == false, "cichy alarm bez znaczka dźwięku")
    var s2 = AgentsSnapshot(now: 3, watched: ["w1"], alarms: [WidgetAlarm(id: "w1", kind: "done", at: 3, turnMs: 90_000, quiet: false)],
                            agents: rows)
    s2.alarmSound = true
    let m2 = WidgetModel(snapshot: s2)
    let glosno = m2.newLoudAlarms(since: m1)
    #expect(glosno.count == 1)
    var machine = WidgetStateMachine()
    if !glosno.isEmpty { machine.handle(.alarm, now: 0) }
    #expect(machine.presentation == .expanded && machine.reason == .alarm)
    f.update(alarms: m2.alarms, fresh: glosno)
    #expect(WidgetViewState.make(model: m2, reason: .alarm, flow: f, link: .up).body?.trailing.speaker == true)
    // Stary demon bez `quiet` — każdy alarm rozwija, jak dawniej.
    let s3 = AgentsSnapshot(now: 4, watched: ["w1"], alarms: [WidgetAlarm(id: "w1", kind: "done", at: 4)], agents: rows)
    #expect(WidgetModel(snapshot: s3).newLoudAlarms(since: m2).count == 1)
  }

  @Test func dekodowaniePolQuietITurnMs() throws {
    let json = Data("""
    {"now":5,"watched":["w1"],"alarms":[{"id":"w1","kind":"needs","at":5,"turnMs":20000,"quiet":true},
     {"id":"w2","kind":"done","at":6}],"closing":[],"agents":[]}
    """.utf8)
    let s = try AgentsSnapshot.decode(json)
    #expect(s.alarms.first?.quiet == true && s.alarms.first?.turnMs == 20_000)
    #expect(s.alarms.last?.quiet == nil && s.alarms.last?.turnMs == nil)
  }
}
