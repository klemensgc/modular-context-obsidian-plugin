// Środowisko pracy, Multiplayer i superagent w aplikacji: ramki `app.read` / `app.do` / `app.show` → wykonawca
// (`AppOpsExecutor`) → backend ustawień (`AppOpsSettingsBackend`) z podmienionymi źródłami (fakty o Macu, lista agentów,
// sprawdzenie Tailscale, pole „+”) i `AppShow` z atrapą okna wyboru folderu. Nic nie idzie na port usługi, nic się nie
// otwiera, prawdziwy `tailscale` nigdy nie rusza.
//   · odczyt `mac.*` to zamknięta lista i liczby, także gdy źródła niosą nazwy, ścieżki i nieznane programy;
//   · sprawdzenie programów pyta wyłącznie o pakiety z listy;
//   · stan Tailscale z pamięci: świeży od razu, starszy z limitem czekania, jedno sprawdzenie naraz;
//   · `plus.add-context` = to samo ustawienie co pole wyboru przy „+”, bez prośby do modelu i bez startu agenta;
//   · `show add-folder` stawia najpierw kartę „Choose folder…” (bez klawiszy, przycisk po przerwie; prawdziwe zdarzenia
//     myszy i klawiatury w oknie z prawdziwym widokiem karty), systemowe okno dopiero po kliknięciu; projekt wyłącznie
//     z folderu wybranego w oknie, jedno naraz, ścieżka z ramki nic nie znaczy; limity jak okno dawnych promptów;
//   · `mac.terminal-control` z sondy zgody bez monitu; brak odpowiedzi macOS = bez wartości, nie „not asked”;
//   · `show tailscale` otwiera krok Tailscale z przyciskiem Install.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Flags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Opener: AppScreenOpening {
  var opened: [AppScreen] = []
  func open(_ screen: AppScreen, request: AgentShowRequest) { opened.append(screen) }
}

private final class Log: AgentChangeLogging {
  var entries: [AgentChangeEntry] = []
  func append(_ e: AgentChangeEntry) { entries.append(e) }
  func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
}

/// Okno wyboru folderu: wynik podaje test (człowiek wybiera albo zamyka okno).
private final class Picker {
  var pending: [(String?) -> Void] = []
  var added: [String] = []
  lazy var folder = AgentAddFolder(pick: { [unowned self] done in pending.append(done) },
                                   add: { [unowned self] path, done in added.append(path); done(true) })
}

/// Karta „Choose folder…”: test odpowiada za człowieka.
private final class Asker: AppAskPresenting {
  var asks: [AppAsk] = []
  var answers: [(AppAskAnswer) -> Void] = []
  func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) {
    asks.append(ask)
    answers.append(done)
  }
  func showTrail(_ line: AppAskTrailLine) {}
}

private let names = ["Nora's deck", "acme-secret-project", "/Users/x", "Sam", "3.5.4", "Nora's IDE"]

private func waitFor(_ s: Double = 3, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return await MainActor.run(body: ok)
}

@MainActor
private final class Rig {
  let backend = AppOpsSettingsBackend()
  let opener = Opener()
  let picker = Picker()
  let asker = Asker()
  let flags = Flags()
  var clock = Date(timeIntervalSince1970: 1_800_000_000)
  let log = Log()
  lazy var ex: AppOpsExecutor = {
    let e = AppOpsExecutor(backend: backend, switchOn: { true }, presenter: { nil }, trail: { _ in }, changes: log,
                           show: AppShow(opener: opener, storage: flags, hubFlags: Flags(), now: { [unowned self] in clock },
                                         addFolder: picker.folder, presenter: { [unowned self] in asker }),
                           now: { Date(timeIntervalSince1970: 1_800_000_000) })
    e.scheduleDeadline = { _, _ in }
    return e
  }()
  var replies: [[String: Any]] = []

  init() {
    backend.addFolderResult = { [unowned self] in picker.folder.result }
    backend.tailscale = TailscaleStatusCache(probe: { .connected }, background: { $0() }, main: { $0() }, after: { _, _ in })
  }

  func run(_ op: String, _ args: [String: Any]) {
    ex.run(op, args: args) { [unowned self] r in if case let .value(v) = r { replies.append(v) } else { replies.append([:]) } }
  }

  func read(_ keys: [String]) async -> [String: String] {
    let n = replies.count
    run("app.read", ["keys": keys])
    _ = await waitFor { self.replies.count > n }
    return (replies.last?["values"] as? [String: String]) ?? [:]
  }

  func change(_ key: String, _ value: String) async -> [String: Any] {
    let n = replies.count
    run("app.do", ["id": "req1", "changes": [["key": key, "value": value]], "ask": false,
                   "from": ["sid8": "abcd1234", "agent": "claude", "folder": names[1]], "origin": "local"])
    _ = await waitFor { self.replies.count > n }
    return replies.last ?? [:]
  }

  func show(_ screen: String, extra: [String: Any] = [:]) -> [String: Any] {
    var a: [String: Any] = ["screen": screen, "from": ["sid8": "abcd1234", "agent": "claude", "folder": names[1]]]
    for (k, v) in extra { a[k] = v }
    run("app.show", a)
    return replies.last ?? [:]
  }
}

@Suite(.serialized) struct SrodowiskoAppTests {
  // MARK: środowisko pracy

  @Test func programyTylkoZZamknietejListy() {
    var asked: [String] = []
    let home = "/Users/x"
    let found = AgentWorkplace.installedApps(home: home) { p in
      asked.append(p)
      return p.hasSuffix("/Cursor.app") || p.hasSuffix("/Utilities/Terminal.app") || p.hasSuffix("/Secret Bank.app")
    }
    #expect(found[.cursor] == true && found[.terminal] == true && found[.iterm] == false && found[.claudeApp] == false)
    #expect(found.count == AgentWorkplace.App.allCases.count)
    // Pytanie tylko o pakiety z listy, w znanych miejscach; żadnego przeglądania katalogów.
    let bundles = Set(AgentWorkplace.App.allCases.flatMap { $0.places(home: home) })
    #expect(!asked.isEmpty && Set(asked).isSubset(of: bundles), "\(Set(asked).subtracting(bundles))")
    for p in asked { #expect(p.hasPrefix("/Applications/") || p.hasPrefix("/System/Applications/") || p.hasPrefix(home + "/Applications/"), "\(p)") }
    #expect(AgentWorkplace.App.allCases.map(\.key) == [.macTerminal, .macIterm, .macWarp, .macGhostty, .macVscode, .macCursor,
                                                         .macClaudeApp, .macCodexApp])
  }

  @Test func licznikiSesjiWedlugZamknietejListyKlientow() {
    let c = AgentWorkplace.sessionCounts(clients: ["terminal", "terminal", "obsidian", "background", names[5], nil, "codex-app"])
    #expect(c == [.terminal: 2, .obsidian: 1, .claudeApp: 0, .codexApp: 1, .other: 3])
  }

  @MainActor @Test func odczytSrodowiskaBezNazwSciezekIWersji() async {
    let r = Rig()
    r.backend.macFacts = {
      AppOpsMacFacts(claudeCode: true, codex: false, obsidian: true, obsidianPlugin: nil, terminalControl: .notAllowed,
                     apps: [.terminal: true, .cursor: true])
    }
    r.backend.agentsSnapshot = { done in
      var rows: [WidgetAgent] = []
      for (i, client) in ["terminal", "obsidian", names[5], "claude-app", "terminal"].enumerated() {
        var a = WidgetAgent(id: "c:\(i)", name: names[i % 4], group: "working", detailText: names[2])
        a.client = client
        a.folder = names[1]
        rows.append(a)
      }
      done(AgentsSnapshot(now: 1, agents: rows))
    }
    let keys = AgentOpKey.allCases.filter { $0.rawValue.hasPrefix("mac.") }.map(\.rawValue)
    let v = await r.read(keys)
    #expect(v["mac.claude-code"] == "installed" && v["mac.codex"] == "not installed" && v["mac.cursor"] == "installed")
    #expect(v["mac.iterm"] == "not installed", "brak wpisu = nie ma programu")
    #expect(v["mac.terminal-control"] == "not allowed")
    #expect(v["mac.obsidian-plugin"] == "unknown", "stan wtyczki nieznany, nie zgadujemy")
    #expect(v["mac.sessions.terminal"] == "2" && v["mac.sessions.obsidian"] == "1" && v["mac.sessions.claude-app"] == "1"
      && v["mac.sessions.other"] == "1" && v["mac.sessions.codex-app"] == "0")
    let text = String(describing: v)
    for n in names + ["/", ".app"] { #expect(!text.contains(n), "\(n)") }
    for (k, value) in v where value != "unknown" {
      let spec = AgentOperations.spec(AgentOpKey(rawValue: k)!)
      #expect(spec.type == .int ? Int(value) != nil : spec.values.contains(value), "\(k)=\(value)")
    }
  }

  // MARK: Multiplayer

  @Test func nasluchITailscaleJakoZamknieteStany() {
    #expect(MultiplayerRead.tailscale(TailscaleState.none) == "not installed" && MultiplayerRead.tailscale(.needsLogin) == "needs sign-in")
    #expect(MultiplayerRead.tailscale(.installed) == "installed" && MultiplayerRead.tailscale(.connected) == "connected")
    #expect(MultiplayerRead.tailscale(nil) == nil)
    let on = MultiplayerStatus(enabled: true, listening: true, gate: "listening", selfAddress: "https://sam.example.ts.net:8443")
    #expect(MultiplayerRead.listening(pluginOn: true, onThisMac: true, status: on) == "listening")
    #expect(MultiplayerRead.listening(pluginOn: false, onThisMac: true, status: on) == "off")
    #expect(MultiplayerRead.listening(pluginOn: true, onThisMac: false, status: nil) == "off")
    #expect(MultiplayerRead.listening(pluginOn: true, onThisMac: true, status: nil) == nil)
    #expect(MultiplayerRead.listening(pluginOn: true, onThisMac: true,
                                      status: MultiplayerStatus(enabled: true, listening: false, gate: "no-address")) == "no address")
    #expect(MultiplayerRead.listening(pluginOn: true, onThisMac: true,
                                      status: MultiplayerStatus(enabled: true, listening: false, gate: "port-busy")) == "off")
    for k in [AgentOpKey.multiplayerTailscale, .multiplayerListening] {
      let s = AgentOperations.spec(k)
      #expect(s.kind == .status && s.opClass == .local, "\(k.rawValue)")
    }
  }

  @MainActor @Test func tailscaleZPamieciJednoSprawdzenieNaraz() {
    var jobs: [() -> Void] = []
    var timers: [() -> Void] = []
    var now = Date(timeIntervalSince1970: 1_000)
    var state: TailscaleState? = .needsLogin
    let c = TailscaleStatusCache(freshFor: 20, probe: { state }, background: { jobs.append($0) }, main: { $0() },
                                 after: { _, f in timers.append(f) }, now: { now })
    var got: [TailscaleState?] = []
    // Brak wyniku: sprawdzenie w tle, a po limicie czekania odczyt oddaje „nie wiadomo” zamiast czekać.
    c.read(waitMs: 1_500) { got.append($0) }
    c.read(waitMs: 1_500) { got.append($0) }
    #expect(c.probes == 1 && jobs.count == 1, "jedno sprawdzenie naraz")
    timers.removeFirst()()
    #expect(got.count == 1 && got[0] == nil)
    // Wynik sprawdzenia przychodzi do drugiego czekającego i zostaje w pamięci.
    jobs.removeFirst()()
    #expect(got.count == 2 && got[1] == .needsLogin)
    timers.forEach { $0() }
    timers = []
    #expect(got.count == 2, "po wyniku limit czekania już nic nie oddaje")
    // Świeży wynik od razu, bez sprawdzenia.
    c.read(waitMs: 1_500) { got.append($0) }
    #expect(got.last == .needsLogin && c.probes == 1)
    // Starszy: nowe sprawdzenie, ale odczyt po limicie oddaje pamiętany stan.
    now = now.addingTimeInterval(30)
    state = .connected
    c.read(waitMs: 1_500) { got.append($0) }
    #expect(c.probes == 2)
    timers.removeFirst()()
    #expect(got.last == .needsLogin)
    jobs.removeFirst()()
    #expect(c.last?.state == .connected)
    // Sprawdzenie bez wyniku (program nie odpowiada) nie kasuje pamięci.
    now = now.addingTimeInterval(30)
    state = nil
    c.read(waitMs: 1_500) { got.append($0) }
    jobs.removeFirst()()
    #expect(got.last == .connected && c.last?.state == .connected)
  }

  @MainActor @Test func tailscaleNieBlokujeOdczytuPrawdziwymCzasem() async {
    // Sprawdzenie trwa 1 s (jak wolny `tailscale status`), odczyt czeka najwyżej 50 ms.
    let c = TailscaleStatusCache(probe: { Thread.sleep(forTimeInterval: 1); return .connected })
    let start = Date()
    var done: Date?
    c.read(waitMs: 50) { _ in done = Date() }
    #expect(await waitFor(0.8) { done != nil })
    #expect((done ?? .distantFuture).timeIntervalSince(start) < 0.5)
    #expect(AppOpsSettingsBackend.tailscaleWaitMs < AppOpsSettingsBackend.readMs)
    // W przebiegu testów domyślne sprawdzenie nigdy nie uruchamia programu.
    #expect(AppOpsSettingsBackend.probeTailscale() == nil)
  }

  // MARK: superagent

  @MainActor @Test func addContextToSamoUstawienieCoPoleWyboruINicNieWysyla() async {
    let r = Rig()
    let d = PlusAgentDriver()
    var stored = false
    d.loadAssist = { stored }
    d.saveAssist = { stored = $0 }
    d.deliver = { $0() }
    r.backend.plus = { d }
    let on = await r.change("plus.add-context", "on")
    #expect(on["result"] as? String == "applied")
    #expect(stored == true)
    // Człowiek otwiera „+”: pole wyboru zaznaczone; nic nie poszło do modelu i żaden agent nie ruszył.
    d.toggle()
    #expect(d.state.open && d.state.assist)
    #expect(d.prepareCalls == 0 && d.spawnCalls == 0)
    // Przy otwartym polu polecenie zmienia tylko zapis: widoczne pole (i znaczenie Enter) zostaje bez zmian.
    _ = await r.change("plus.add-context", "off")
    #expect(stored == false && d.state.assist == true)
    #expect(await r.read(["plus.add-context"])["plus.add-context"] == "off")
    // Klik człowieka w pole wyboru: przełącza widoczne pole i zapisuje jego stan; polecenie czyta to samo ustawienie.
    d.toggleAssist()
    #expect(stored == false && d.state.assist == false)
    d.toggleAssist()
    #expect(stored == true)
    #expect(await r.read(["plus.add-context"])["plus.add-context"] == "on")
    #expect(d.prepareCalls == 0 && d.spawnCalls == 0)
    let spec = AgentOperations.spec(.plusAddContext)
    #expect(spec.kind == .set && spec.opClass == .local && spec.values == ["on", "off"])
  }

  @MainActor @Test func addFolderTylkoZWyboruCzlowiekaJednoOknoNaraz() async {
    let r = Rig()
    // Ścieżka podana w ramce nic nie znaczy: karta staje bez niej, projekt powstaje z wyboru w oknie.
    #expect(r.show("add-folder", extra: ["path": "/Users/x/acme-secret-project", "cwd": "/tmp/x"])["result"] as? String == "shown")
    #expect(r.picker.folder.result == .waiting && r.picker.pending.isEmpty, "okno systemu przed kliknięciem karty")
    #expect(r.asker.asks.count == 1 && r.asker.asks[0].folderPick && r.asker.asks[0].sid8 == "abcd1234")
    #expect(r.asker.asks[0].sentence == AgentCopy.addFolderAsk(.claude) && r.asker.asks[0].button == AgentCopy.chooseFolder)
    #expect(!String(describing: r.asker.asks[0]).contains("acme-secret-project"))
    #expect(r.opener.opened.isEmpty)
    #expect(await r.read(["plus.add-folder"])["plus.add-folder"] == "waiting")
    // Druga karta ani okno nie stają, dopóki pierwsza karta stoi.
    #expect(r.show("add-folder")["result"] as? String == "declined")
    #expect(r.asker.asks.count == 1)
    // „Choose folder…”: dopiero teraz okno systemu.
    r.asker.answers.removeFirst()(.clicked)
    #expect(r.picker.pending.count == 1)
    #expect(r.show("add-folder")["result"] as? String == "declined", "drugie okno przy otwartym")
    // Człowiek zamyka okno: nic się nie dodaje.
    r.picker.pending.removeFirst()(nil)
    #expect(r.picker.folder.result == .cancelled && r.picker.added.isEmpty)
    // Najwyżej raz na 10 minut.
    #expect(r.show("add-folder")["reason"] as? String == "cooling-down")
    r.clock += AppShow.pastPromptsEvery
    // Człowiek wybiera folder: dodany jest dokładnie ten folder.
    #expect(r.show("add-folder")["result"] as? String == "shown")
    r.asker.answers.removeFirst()(.clicked)
    r.picker.pending.removeFirst()("/Users/x/Chosen")
    #expect(r.picker.added == ["/Users/x/Chosen"] && r.picker.folder.result == .added)
    let v = await r.read(["plus.add-folder"])
    #expect(v == ["plus.add-folder": "added"])
    // Zmiana przez polecenie nie istnieje: tylko ekran.
    let spec = AgentOperations.spec(.plusAddFolder)
    #expect(spec.kind == .status && spec.opClass == .personOnly && spec.show == "add-folder")
    #expect(await r.change("plus.add-folder", "added")["reason"] as? String == "bad-key")
  }

  @MainActor @Test func addFolderPoNieudanymDodaniuToFailed() {
    var pending: ((String?) -> Void)?
    let f = AgentAddFolder(pick: { pending = $0 }, add: { _, done in done(false) })
    #expect(f.start { $0(.clicked) })
    pending?("/Users/x/Chosen")
    #expect(f.result == .failed && !f.open)
  }

  /// Karta bez kliknięcia „Choose folder…” (Not now, termin, pełna kolejka, brak wcięcia): okna systemu nie ma.
  /// Po „Not now” 7 dni odmowy; karta bez miejsca = `failed` bez limitu.
  @MainActor @Test func addFolderBezKlikniecia() {
    for a in [AppAskAnswer.notNow, .timeout, .busy, .noNotch, .coolingDown] {
      var picks = 0
      let f = AgentAddFolder(pick: { _ in picks += 1 }, add: { _, done in done(true) })
      f.start { $0(a) }
      #expect(f.result == .cancelled && picks == 0, "\(a)")
    }
    let r = Rig()
    #expect(r.show("add-folder")["result"] as? String == "shown")
    r.asker.answers.removeFirst()(.notNow)
    #expect(r.picker.pending.isEmpty && r.picker.folder.result == .cancelled)
    r.clock += AppShow.pastPromptsEvery + 1
    #expect(r.show("add-folder")["result"] as? String == "declined" && r.asker.asks.count == 1)
    r.clock += Double(AppShow.notNowDays) * 86_400
    #expect(r.show("add-folder")["result"] as? String == "shown" && r.asker.asks.count == 2)
    // Nikt nie stawia karty (widget wyłączony): `failed`, następna próba bez czekania 10 minut.
    let quiet = AppShow(opener: Opener(), storage: Flags(), hubFlags: Flags(), now: { Date() },
                        addFolder: AgentAddFolder(pick: { _ in Issue.record("okno bez karty") }, add: { _, d in d(true) }),
                        presenter: { nil })
    let from = AppOpsCaller(sid8: "abcd1234", agent: .claude, folder: "")
    #expect(quiet.show(AppOpsShowRequest(screen: "add-folder", from: from)).result == "failed")
  }

  /// Zgoda na sterowanie Terminalem z sondy bez monitu: odpowiedź macOS wprost, brak odpowiedzi = bez wartości.
  @MainActor @Test func terminalControlZSondyBezZgadywania() async {
    let cases: [(PermissionStatus?, String)] = [(.notDetermined, "not asked"), (.allowed, "allowed"), (.denied, "not allowed"),
                                                (.restricted, "not allowed"), (.unknown, "unknown"), (nil, "unknown")]
    for (probe, want) in cases {
      let r = Rig()
      r.backend.macFacts = { AppOpsMacFacts(claudeCode: true, codex: false, obsidian: false, obsidianPlugin: nil, apps: [:]) }
      r.backend.terminalProbe = { $0(probe) }
      #expect(await r.read(["mac.terminal-control"])["mac.terminal-control"] == want, "\(String(describing: probe))")
    }
    // Sonda bez odpowiedzi: odczyt kończy się po limicie jako bez wartości.
    let r = Rig()
    r.backend.macFacts = { AppOpsMacFacts(claudeCode: true, codex: false, obsidian: false, obsidianPlugin: nil, apps: [:]) }
    r.backend.terminalProbe = { _ in }
    #expect(await r.read(["mac.terminal-control"])["mac.terminal-control"] == "unknown")
  }
}

extension HubAddFolderTests {
  /// `show tailscale` przez wykonawcę i prawdziwy kontroler okna „Get started”: krok Tailscale z przyciskiem Install.
  /// W zestawie testów, które podmieniają `HubController.sources` (jeden naraz).
  @MainActor @Test func showTailscaleOtwieraKrokZInstall() async {
    let r = Rig()
    #expect(r.show("tailscale")["result"] as? String == "shown")
    #expect(r.opener.opened == [.tailscale])
    #expect(AppScreen.tailscale.hubStep == .tailscale)
    var s = HubController.Sources()
    s.get = { _, _, done in DispatchQueue.main.async { done(.response(status: 404, body: Data())) } }
    s.tailscale = { .none }
    s.pluginOn = { _ in false }
    s.hooks = { .current }
    s.installer = { _ in nil }
    s.obsidianFound = { false }
    s.port = { 1 }
    HubController.sources = s
    defer { HubController.sources = HubController.Sources() }
    let c = HubController(start: .connect, storage: Flags())
    c.show(AppScreen.tailscale.hubStep)
    #expect(c.model.selected == .tailscale)
    #expect(c.model.screen?.primary?.action == .installTailscale)
    #expect(c.model.screen?.primary?.label == HubCopy.install)
    #expect(HubCopy.tailscaleTodo.contains("Multiplayer"))
  }
}
