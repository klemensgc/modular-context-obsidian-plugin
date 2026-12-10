// Aplikacja jako wykonawca polecenia `modularos` (`AppOpsExecutor`, `AppShow`, `AgentChangeStore`, wiersze
// Settings › Agents). Linie zaufania mają testy, które padają po wyłączeniu swojego warunku: pytanie aplikacji
// liczone w aplikacji i wykonanie tylko po kliknięciu, odmowa ramki spoza tego Maca, wyłączony przełącznik
// zatrzymuje każde `do` i `show`, okno dawnych promptów niczego nie zapisuje, sekret i link nie wychodzą, paczka
// w całości albo wcale. Atrapy: magazyn ustawień, karta, okna; nic nie idzie na port usługi i nic się nie otwiera.
import AppKit
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class MemFlags: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

/// Magazyn ustawień: odczyt to stan, zmiana go przestawia; `failOn` odmawia, `lies` przyjmuje bez zmiany stanu.
private final class FakeBackend: AppOpsBackend {
  var state: [AgentOpKey: String] = [:]
  var failOn: Set<AgentOpKey> = []
  /// Warunek wstępny niespełniony (np. dodatek wyłączony, brak gotowej aktualizacji).
  var notReady: Set<AgentOpKey> = []
  var lies: Set<AgentOpKey> = []
  var applied: [AppOpsChange] = []
  var reads = 0
  /// Zmiana wchodzi od razu, ale `done` czeka w `held` (warstwa pod spodem odpowiada z opóźnieniem).
  var holdDone = false
  var held: [() -> Void] = []
  /// Odczyt asynchroniczny jak w aplikacji: od odczytu o tym numerze (1 = pierwszy) `done` czeka w `heldReads`,
  /// a stan czyta dopiero przy zwolnieniu.
  var holdReadFrom = Int.max
  var heldReads: [() -> Void] = []

  func read(_ keys: [AgentOpKey], done: @escaping ([AgentOpKey: String]) -> Void) {
    reads += 1
    let answer = { [unowned self] in
      var out: [AgentOpKey: String] = [:]
      for k in keys { if let v = state[k] { out[k] = v } }
      done(out)
    }
    if reads >= holdReadFrom { heldReads.append(answer) } else { answer() }
  }

  func releaseReads() {
    let h = heldReads
    heldReads = []
    h.forEach { $0() }
  }

  func apply(_ c: AppOpsChange, done: @escaping (Bool) -> Void) {
    if failOn.contains(c.key) { return done(false) }
    applied.append(c)
    if !lies.contains(c.key), AgentOperations.spec(c.key).kind == .set { state[c.key] = c.value }
    if holdDone { held.append { done(true) } } else { done(true) }
  }

  func ready(_ c: AppOpsChange) -> Bool { !notReady.contains(c.key) }

  /// Kolejne odczyty schowka po „Paste link” (pusta lista = schowek bez linku) i zdjęcia linku z pamięci. Link w
  /// pamięci jak w aplikacji: pod kluczem wywołania; `joined` = nazwa i Mac linku, którym „Connect” dołączył.
  var pastes: [AppOpsJoinPaste] = []
  var pasteReads = 0
  var forgot = 0
  var links: [String: AppOpsJoinPaste] = [:]
  var joined: [(name: String, host: String)] = []
  func pasteJoin(call: String) -> AppOpsJoinPaste {
    pasteReads += 1
    let p = pastes.isEmpty ? AppOpsJoinPaste.noLink(MultiplayerInviteModel.Copy.terminalNoLink) : pastes.removeFirst()
    if case .connect = p { links[call] = p } else { links[call] = nil }
    return p
  }
  func forgetJoin(call: String) { forgot += 1; links[call] = nil }
  func join(call: String, name: String, host: String, done: @escaping (AppOpsCause?) -> Void) {
    guard case let .connect(n, h, _)? = links.removeValue(forKey: call), n == name, h == host else { return done(.noLink) }
    applied.append(AppOpsChange(key: .multiplayerJoin, value: ""))
    joined.append((n, h))
    if holdDone { held.append { done(nil) } } else { done(nil) }
  }

  func releaseHeld() {
    let h = held
    held = []
    h.forEach { $0() }
  }
}

private final class FakeAsk: AppAskPresenting {
  var answer: AppAskAnswer = .clicked
  var asked: [AppAsk] = []
  /// Karta czeka na odpowiedź (człowiek kliknie później): `done` w `pending` (ostatnia) i w `waiting` (każda, po id).
  var hold = false
  var pending: ((AppAskAnswer) -> Void)?
  var waiting: [(ask: AppAsk, done: (AppAskAnswer) -> Void)] = []
  /// Kolejne odpowiedzi kart jednego wywołania (pusta = `answer`).
  var answers: [AppAskAnswer] = []
  func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) {
    asked.append(ask)
    let a = answers.isEmpty ? answer : answers.removeFirst()
    if hold { pending = done; waiting.append((ask, done)) } else { done(a) }
  }
  func showTrail(_ line: AppAskTrailLine) {}
}

private final class MemLog: AgentChangeLogging {
  var entries: [AgentChangeEntry] = []
  func append(_ e: AgentChangeEntry) { entries.append(e) }
  func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
}

private final class FakeOpener: AppScreenOpening {
  var opened: [AppScreen] = []
  func open(_ screen: AppScreen, request: AgentShowRequest) { opened.append(screen) }
}

@MainActor
private final class Rig {
  let backend = FakeBackend()
  let ask = FakeAsk()
  let log = MemLog()
  let opener = FakeOpener()
  let showStore = MemFlags()
  let hub = MemFlags()
  var on = true
  var trails: [String] = []
  var t = Date(timeIntervalSince1970: 1_800_000_000)
  /// Termin `app.do` zaplanowany przez wykonawcę (test wywołuje go sam).
  var deadlines: [DispatchWorkItem] = []
  /// Czas (s), na który wykonawca zaplanował kolejne zadania terminu.
  var deadlineSeconds: [TimeInterval] = []
  /// Zegar ciągły terminu (ms); sen Maca to skok tego zegara bez wywołania zaplanowanego terminu.
  var mono = 5_000_000
  lazy var ex: AppOpsExecutor = {
    let e = makeExecutor()
    e.scheduleDeadline = { [unowned self] s, item in deadlines.append(item); deadlineSeconds.append(s) }
    e.clockMs = { [unowned self] in mono }
    return e
  }()
  private func makeExecutor() -> AppOpsExecutor { AppOpsExecutor(backend: backend, switchOn: { [unowned self] in on }, presenter: { [unowned self] in ask },
                               trail: { [unowned self] in trails.append(AppOpsExecutor.trailText($0.caller, AppOpsChange(key: $0.key, value: $0.value))) }, changes: log,
                               show: AppShow(opener: opener, storage: showStore, hubFlags: hub, now: { [unowned self] in t }),
                               now: { [unowned self] in t }) }

  func run(_ op: String, _ args: Any?) -> AppOpsReply? {
    var out: AppOpsReply?
    ex.run(op, args: args) { out = $0 }
    return out
  }

  func `do`(_ changes: [(String, String)], ask: Bool = false, origin: String = "local", agent: String = "claude",
            folder: String = "proj", id: String = "req1") -> [String: Any]? {
    let args: [String: Any] = ["id": id, "changes": changes.map { ["key": $0.0, "value": $0.1] }, "ask": ask,
                               "from": ["sid8": "abcd1234", "agent": agent, "folder": folder], "origin": origin]
    if case let .value(v)? = run("app.do", args) { return v }
    return nil
  }

  func show(_ screen: String) -> [String: Any]? {
    if case let .value(v)? = run("app.show", ["screen": screen, "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"]]) {
      return v
    }
    return nil
  }
}

/// Wartość, która przy danej operacji wymaga pytania aplikacji (akcja: pusta).
private func askingValue(_ s: AgentOpSpec) -> String {
  if s.kind == .do { return "" }
  return s.exposesWhen.first ?? s.values.first ?? ""
}

private let exposesOps = AgentOpKey.allCases.map(AgentOperations.spec).filter { $0.opClass == .exposes && $0.kind != .status }

@Suite(.serialized) struct AppOpsExecutorTests {
  // MARK: terminy

  /// „Let people reach this Mac” czeka po kliknięciu karty najwyżej tyle co włączenie Multiplayera: karta i czekanie
  /// mieszczą się w terminie `app.do`, więc zmiana nie kończy się cofnięciem z braku czasu.
  @MainActor @Test func reachCzekaWBudzecieTerminu() {
    let r = Rig()
    #expect(AppOpsSettingsBackend.reachLimit <= AgentMultiplayerConfirm.limit)
    #expect(TimeInterval(AgentCopy.askSeconds) + AppOpsSettingsBackend.reachLimit < r.ex.doDeadline)
    #expect(AppOpsSettingsBackend.reachEvery > 0 && AppOpsSettingsBackend.reachEvery <= AppOpsSettingsBackend.reachLimit)
  }

  /// `update.check` w aplikacji z .dmg (bez aktualizacji z gita): przyczyna `not-available`, nie samo „failed”.
  @MainActor @Test func updateCheckZDmgMaPrzyczyne() async {
    let b = AppOpsSettingsBackend()
    b.gitUpdates = { false }
    let cause: AppOpsCause? = await withCheckedContinuation { k in
      b.change(AppOpsChange(key: .updateCheck, value: "", session: nil)) { k.resume(returning: $0) }
    }
    #expect(cause == .notAvailable)
  }

  /// Etap 4: `do ask.install` (exposes, po kliknięciu karty) i `do ask.uninstall` (local) idą tą samą drogą co
  /// „Install /ask” w People i w Settings › Multiplayer; instalacja wymaga dodatku Multiplayer (bez niego przyczyna
  /// `plugin-off` i nic się nie dzieje), zdjęcie nie. `get ask.command` to sam stan instalacji.
  @MainActor @Test func askInstallUninstallICommandIdaDrogaAplikacji() async {
    #expect(AgentOperations.spec(.askInstall).opClass == .exposes && AgentOperations.spec(.askInstall).kind == .do)
    #expect(AgentOperations.spec(.askUninstall).opClass == .local && AgentOperations.spec(.askUninstall).kind == .do)
    #expect(AgentOperations.spec(.askCommand).opClass == .local && AgentOperations.spec(.askCommand).kind == .status)
    #expect(AppOpsSettingsBackend.plugin(of: .askInstall) == .multiplayer && AppOpsSettingsBackend.plugin(of: .askUninstall) == nil)
    let b = AppOpsSettingsBackend()
    var calls: [String] = []
    b.askInstall = { calls.append("install"); $0(true) }
    b.askUninstall = { calls.append("uninstall"); $0(true) }
    b.askCommand = { calls.append("status"); $0("partial") }
    let multiplayer = b.apply.plugins.isOn(.multiplayer)
    let installed: AppOpsCause?? = await withCheckedContinuation { k in
      b.change(AppOpsChange(key: .askInstall, value: "", session: nil)) { k.resume(returning: .some($0)) }
    }
    if multiplayer {
      #expect(installed == .some(nil) && calls == ["install"])
    } else {
      #expect(installed == .some(.pluginOff) && calls.isEmpty, "bez dodatku Multiplayer nic nie instaluje")
      #expect(!b.ready(AppOpsChange(key: .askInstall, value: "", session: nil)))
    }
    calls = []
    let removed: AppOpsCause?? = await withCheckedContinuation { k in
      b.change(AppOpsChange(key: .askUninstall, value: "", session: nil)) { k.resume(returning: .some($0)) }
    }
    #expect(removed == .some(nil) && calls == ["uninstall"])
    b.askUninstall = { $0(false) }
    let failed: AppOpsCause?? = await withCheckedContinuation { k in
      b.change(AppOpsChange(key: .askUninstall, value: "", session: nil)) { k.resume(returning: .some($0)) }
    }
    #expect(failed == .some(.applyError))
    calls = []
    let values: [AgentOpKey: String] = await withCheckedContinuation { k in b.read([.askCommand]) { k.resume(returning: $0) } }
    #expect(values == [.askCommand: "partial"] && calls == ["status"])
    // Domyślne wiązanie w przebiegu testów: nigdy prawdziwe CLI (odczyt bez wartości, zmiana nieudana).
    let d = AppOpsSettingsBackend()
    let none: [AgentOpKey: String] = await withCheckedContinuation { k in d.read([.askCommand]) { k.resume(returning: $0) } }
    #expect(none.isEmpty)
    let off: AppOpsCause?? = await withCheckedContinuation { k in
      d.change(AppOpsChange(key: .askUninstall, value: "", session: nil)) { k.resume(returning: .some($0)) }
    }
    #expect(off == .some(.applyError))
  }

  // MARK: pytanie aplikacji

  @MainActor @Test func exposesPytaMimoAskFalseIBezKliknieciaNicNieZmienia() {
    #expect(!exposesOps.isEmpty)
    for spec in exposesOps {
      let v = askingValue(spec)
      for answer in [AppAskAnswer.timeout, .notNow, .busy, .noNotch, .coolingDown] {
        let r = Rig()
        r.ask.answer = answer
        let before = r.backend.state
        let out = r.do([(spec.key.rawValue, v)], ask: false)
        #expect(r.ask.asked.count == 1, "\(spec.key.rawValue) bez pytania")
        #expect(r.backend.applied.isEmpty && r.backend.state == before, "\(spec.key.rawValue) zmienione po \(answer)")
        #expect(out?["result"] as? String != "applied")
        #expect(r.trails.isEmpty)
      }
      // Kontrola: kliknięcie wykonuje (`multiplayer.join`: link w schowku i drugie kliknięcie, „Connect”).
      let r = Rig()
      if spec.key == .multiplayerJoin { r.backend.pastes = [Self.nora] }
      let out = r.do([(spec.key.rawValue, v)])
      #expect(out?["result"] as? String == "applied", "\(spec.key.rawValue)")
      #expect(r.backend.applied.map(\.key) == [spec.key])
    }
  }

  @MainActor @Test func phoneOnPrzyZapisanymZdalnymDostepiePyta() {
    let r = Rig()
    r.backend.state = [.remoteAccess: "on", .pluginsPhone: "off"]
    r.ask.answer = .timeout
    let out = r.do([("plugins.phone", "on")], ask: false)
    #expect(r.ask.asked.first?.button == AgentOperations.spec(.pluginsPhone).button)
    #expect(out?["result"] as? String == "timeout")
    #expect(r.backend.state[.pluginsPhone] == "off" && r.backend.applied.isEmpty)
    // Dziennik zapisuje brak odpowiedzi, bez zmiany.
    #expect(r.log.entries.map(\.result) == ["timeout"])
  }

  @MainActor @Test func restartMonitAktualizacjiITrybTylkoPoKliknieciu() {
    for (key, value) in [("general.restart", ""), ("update.install", ""), ("general.mode", "device"), ("general.mode", "notch")] {
      let r = Rig()
      r.ask.answer = .timeout
      _ = r.do([(key, value)])
      #expect(r.ask.asked.count == 1 && r.backend.applied.isEmpty, "\(key)=\(value)")
    }
  }

  /// Warunek wstępny niespełniony: od razu `failed` z powodem, karta nie staje i nic się nie zmienia.
  @MainActor @Test func warunekWstepnyOdmawiaBezKarty() {
    let keys: [AgentOpKey] = [.generalRestart, .updateInstall, .remoteAccess, .remotePush, .remoteUnlock, .multiplayerOn,
                              .multiplayerInvite, .multiplayerJoin, .multiplayerOwnControl, .multiplayerAcceptRequests, .multiplayerReach]
    var tested = 0
    for k in keys {
      let spec = AgentOperations.spec(k)
      guard spec.opClass == .exposes, spec.kind != .status else { continue }
      tested += 1
      let v = askingValue(spec)
      let r = Rig()
      r.backend.notReady = [k]
      let out = r.do([(k.rawValue, v)], ask: true)
      #expect(out?["result"] as? String == "failed" && out?["reason"] as? String == "apply-failed", "\(k.rawValue)")
      #expect(out?["cause"] as? String == AppOpsCause.notAvailable.rawValue, "\(k.rawValue) przyczyna")
      #expect(r.ask.asked.isEmpty && r.backend.applied.isEmpty, "\(k.rawValue) karta albo zmiana")
      // Kontrola: spełniony warunek pyta kartą.
      let ok = Rig()
      ok.ask.answer = .notNow
      _ = ok.do([(k.rawValue, v)], ask: true)
      #expect(ok.ask.asked.count == 1, "\(k.rawValue)")
    }
    #expect(tested >= 5)
  }

  @MainActor @Test func odmowaWOknieToCoolingDownNieDecyzjaCzlowieka() {
    let r = Rig()
    r.ask.answer = .coolingDown
    let out = r.do([("remote.access", "on")])
    #expect(out?["result"] as? String == "declined" && out?["reason"] as? String == "cooling-down")
    let n = Rig()
    n.ask.answer = .notNow
    let v = n.do([("remote.access", "on")])
    #expect(v?["result"] as? String == "declined" && v?["reason"] == nil)
  }

  @MainActor @Test func pozycjaZPytaniemZawszeSama() {
    let r = Rig()
    let out = r.do([("notch.sound", "on"), ("remote.access", "on")])
    #expect(out?["reason"] as? String == "one-exposes")
    #expect(r.ask.asked.isEmpty && r.backend.applied.isEmpty)
  }

  @MainActor @Test func kartaMaOczyszczonyFolderIKlaseZListy() {
    let r = Rig()
    r.ask.answer = .notNow
    _ = r.do([("remote.access", "on")], folder: "safe\u{202E}kcilc\u{0007}-very-long-folder-name-here")
    let a = r.ask.asked.first
    #expect(a?.card == AgentOperations.spec(.remoteAccess).card)
    #expect(a.map { !$0.folder.unicodeScalars.contains { $0.value == 0x202E || $0.value == 7 } } == true)
    #expect((a?.folder.count ?? 99) <= AgentCopy.folderMax)
  }

  // MARK: ramka spoza tego Maca i przełącznik

  @MainActor @Test func originInnyNizLocalNicNieZmienia() {
    for origin in ["remote", "peer", ""] {
      let r = Rig()
      let out = r.do([("notch.sound", "on")], origin: origin)
      #expect(out?["result"] as? String == "failed" && out?["reason"] as? String == "not-local", "\(origin)")
      #expect(r.backend.applied.isEmpty && r.ask.asked.isEmpty && r.backend.reads == 0)
    }
    // Kontrola: z tego Maca przechodzi.
    let r = Rig()
    #expect(r.do([("notch.sound", "on")])?["result"] as? String == "applied")
  }

  @MainActor @Test func wylaczonyPrzelacznikZatrzymujeKazdeDoIShow() {
    for spec in AgentOpKey.allCases.map(AgentOperations.spec) where spec.kind != .status {
      let r = Rig()
      r.on = false
      let v = spec.kind == .do ? "" : (spec.values.first ?? "Nora")
      let out = r.do([(spec.key.rawValue, v)], ask: spec.opClass == .exposes)
      #expect(out?["reason"] as? String == "switch-off", "\(spec.key.rawValue)")
      #expect(r.backend.applied.isEmpty && r.ask.asked.isEmpty)
    }
    for screen in AgentOperations.screens {
      let r = Rig()
      r.on = false
      let out = r.show(screen)
      #expect(out?["result"] as? String == "failed" && out?["reason"] as? String == "switch-off", "\(screen)")
      #expect(r.opener.opened.isEmpty)
    }
    // Kontrola: włączony przełącznik otwiera ekran.
    let r = Rig()
    #expect(r.show("phone")?["result"] as? String == "shown" && r.opener.opened == [.settings(.remote)])
  }

  @MainActor @Test func przelacznikWylaczonyWCzasieKartyNicNieZmienia() {
    let r = Rig()
    final class Late: AppAskPresenting {
      var rig: Rig?
      func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) { MainActor.assumeIsolated { rig?.on = false }; done(.clicked) }
      func showTrail(_ line: AppAskTrailLine) {}
    }
    let late = Late()
    late.rig = r
    r.ex.presenter = { late }
    let out = r.do([("remote.access", "on")])
    #expect(out?["reason"] as? String == "switch-off" && r.backend.applied.isEmpty)
  }

  // MARK: termin app.do

  /// Warstwa pod spodem odpowiada po terminie: wynik `failed`, stan sprzed wywołania, jeden wpis, bez linii śladu.
  @MainActor @Test func poTerminieZadnaZmianaSieNieStosuje() {
    // Paczka dwóch zmian: pierwsza weszła, jej `done` przychodzi po terminie.
    let r = Rig()
    r.backend.state = [.notchSound: "off", .notchDots: "auto"]
    let before = r.backend.state
    r.backend.holdDone = true
    var replies: [[String: Any]] = []
    r.ex.run("app.do", args: ["id": "req1", "changes": [["key": "notch.sound", "value": "on"], ["key": "notch.dots", "value": "projects"]],
                              "ask": false, "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { replies.append(v) }
    }
    #expect(replies.isEmpty && r.deadlines.count == 1)
    r.mono += Int(r.ex.doDeadline * 1000)
    r.deadlines.forEach { $0.perform() }
    #expect(replies.count == 1 && replies.first?["result"] as? String == "failed")
    #expect(replies.first?["cause"] as? String == AppOpsCause.deadline.rawValue)
    r.backend.holdDone = false
    r.backend.releaseHeld()
    #expect(r.backend.state == before, "zmiana po terminie cofnięta")
    #expect(!r.backend.applied.contains { $0.key == .notchDots }, "druga pozycja po terminie nie weszła")
    #expect(replies.count == 1)
    #expect(r.log.entries.map(\.result) == ["failed", "failed"] && !r.log.entries.contains { $0.result == "applied" })
    #expect(r.trails.isEmpty)
    // Kontrola: bez terminu ta sama paczka wchodzi.
    let ok = Rig()
    ok.backend.state = before
    #expect(ok.do([("notch.sound", "on"), ("notch.dots", "projects")])?["result"] as? String == "applied")
  }

  /// Mac śpi w trakcie paczki dłużej niż termin: zaplanowany termin jeszcze nie ruszył, ale zegar ciągły jest za
  /// terminem. Następny krok po wybudzeniu kończy polecenie jak zwykły termin: druga pozycja nie wchodzi, pierwsza
  /// wraca, jeden wynik `failed` na pozycję, bez `applied` i bez linii śladu.
  @MainActor @Test func poSnieDluzszymNizTerminNicSieNieStosuje() {
    let r = Rig()
    r.backend.state = [.notchSound: "off", .notchDots: "auto"]
    let before = r.backend.state
    r.backend.holdDone = true
    var replies: [[String: Any]] = []
    r.ex.run("app.do", args: ["id": "req1", "changes": [["key": "notch.sound", "value": "on"], ["key": "notch.dots", "value": "projects"]],
                              "ask": false, "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { replies.append(v) }
    }
    #expect(replies.isEmpty && r.backend.applied.map(\.key) == [.notchSound])
    // Sen: zegar ciągły przeskakuje o czas snu, zaplanowany termin nie zostaje wywołany.
    r.mono += Int(r.ex.doDeadline * 1000) + 60_000
    r.backend.holdDone = false
    r.backend.releaseHeld()
    #expect(replies.count == 1 && replies.first?["result"] as? String == "failed", "termin zgłoszony po wybudzeniu")
    #expect(r.backend.state == before, "stan sprzed wywołania")
    #expect(!r.backend.applied.contains { $0.key == .notchDots }, "druga pozycja po terminie nie weszła")
    #expect(r.log.entries.map(\.result) == ["failed", "failed"] && !r.log.entries.contains { $0.result == "applied" })
    #expect(r.trails.isEmpty)
    // Zaplanowany termin wywołany później niczego nie dopisuje.
    r.deadlines.forEach { $0.perform() }
    #expect(replies.count == 1 && r.log.entries.count == 2)
    // Kontrola: krótki sen (przed terminem) nie przerywa paczki.
    let ok = Rig()
    ok.backend.state = before
    ok.backend.holdDone = true
    var got: [String: Any]?
    ok.ex.run("app.do", args: ["id": "req2", "changes": [["key": "notch.sound", "value": "on"], ["key": "notch.dots", "value": "projects"]],
                               "ask": false, "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { got = v }
    }
    ok.mono += Int(ok.ex.doDeadline * 1000) - 1
    ok.backend.holdDone = false
    ok.backend.releaseHeld()
    #expect(got?["result"] as? String == "applied" && ok.trails.count == 2)
  }

  /// Termin mija w czasie odczytu po zmianie (odczyt asynchroniczny, jak w aplikacji): paczka wraca, jedna
  /// odpowiedź `failed`, jeden wynik w dzienniku, bez `applied` i bez linii śladu. Raz przez zaplanowany termin,
  /// raz przez sen Maca (zegar ciągły za terminem).
  @MainActor @Test func terminWCzasieOdczytuPoZmianieNicNieZostawia() {
    for sleep in [false, true] {
      let r = Rig()
      r.backend.state = [.notchSound: "off"]
      let before = r.backend.state
      r.backend.holdReadFrom = 2
      var replies: [[String: Any]] = []
      r.ex.run("app.do", args: ["id": "req1", "changes": [["key": "notch.sound", "value": "on"]], "ask": false,
                                "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
        if case let .value(v) = $0 { replies.append(v) }
      }
      #expect(r.backend.state[.notchSound] == "on" && r.backend.heldReads.count == 1, "zmiana weszła, odczyt czeka")
      if sleep { r.mono += Int(r.ex.doDeadline * 1000) + 1 } else {
        r.mono += Int(r.ex.doDeadline * 1000)
        r.deadlines.forEach { $0.perform() }
      }
      r.backend.releaseReads()
      #expect(replies.count == 1 && replies.first?["result"] as? String == "failed", "sen: \(sleep)")
      #expect(r.backend.state == before, "sen: \(sleep)")
      #expect(r.log.entries.map(\.result) == ["failed"], "sen: \(sleep)")
      #expect(r.trails.isEmpty, "sen: \(sleep)")
    }
    // Kontrola: zwolniony odczyt przed terminem kończy się `applied` z linią śladu.
    let ok = Rig()
    ok.backend.state = [.notchSound: "off"]
    ok.backend.holdReadFrom = 2
    var got: [String: Any]?
    ok.ex.run("app.do", args: ["id": "req2", "changes": [["key": "notch.sound", "value": "on"]], "ask": false,
                               "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { got = v }
    }
    ok.backend.releaseReads()
    #expect(got?["result"] as? String == "applied" && ok.trails.count == 1 && ok.log.entries.map(\.result) == ["applied"])
  }

  /// Zadanie terminu wywołane przed terminem zegara ciągłego (przestawiony zegar systemowy, korekta czasu): nic się
  /// nie kończy, zadanie planuje się ponownie na pozostały czas. Dopiero za terminem odpowiedź `failed`.
  @MainActor @Test func zadanieTerminuPrzedTerminemZegaraCiaglegoNicNieKonczy() {
    let r = Rig()
    r.backend.state = [.remoteAccess: "off"]
    r.ask.hold = true
    var replies: [[String: Any]] = []
    r.ex.run("app.do", args: ["id": "req1", "changes": [["key": "remote.access", "value": "on"]], "ask": true,
                              "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { replies.append(v) }
    }
    #expect(r.deadlines.count == 1 && r.deadlineSeconds == [r.ex.doDeadline])
    // Zegar ścienny przestawiony do przodu: zadanie rusza po 30 s zegara ciągłego.
    r.mono += 30_000
    r.deadlines[0].perform()
    #expect(replies.isEmpty && r.log.entries.isEmpty, "przed terminem nic się nie kończy")
    #expect(r.deadlines.count == 2 && r.deadlineSeconds.last == r.ex.doDeadline - 30, "ponownie na pozostały czas")
    // Za terminem zegara ciągłego to samo zadanie kończy polecenie.
    r.mono += Int(r.ex.doDeadline * 1000) - 30_000
    r.deadlines[1].perform()
    #expect(replies.count == 1 && replies.first?["result"] as? String == "failed")
    #expect(r.log.entries.map(\.result) == ["failed"])
    r.ask.pending?(.clicked)
    #expect(replies.count == 1 && r.backend.applied.isEmpty)
    // Kontrola: kliknięcie po przedwczesnym zadaniu terminu wykonuje zmianę.
    let ok = Rig()
    ok.backend.state = [.remoteAccess: "off"]
    ok.ask.hold = true
    var got: [String: Any]?
    ok.ex.run("app.do", args: ["id": "req2", "changes": [["key": "remote.access", "value": "on"]], "ask": true,
                               "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { got = v }
    }
    ok.deadlines.forEach { $0.perform() }
    #expect(got == nil)
    ok.ask.pending?(.clicked)
    #expect(got?["result"] as? String == "applied" && ok.log.entries.map(\.result) == ["applied"])
    ok.deadlines.forEach { $0.perform() }
    #expect(ok.log.entries.count == 1)
  }

  /// Kliknięcie karty po terminie wykonawcy: nic się nie zmienia, bez drugiej odpowiedzi i wpisu.
  @MainActor @Test func klikniecieKartyPoTerminieNicNieZmienia() {
    let r = Rig()
    r.backend.state = [.remoteAccess: "off"]
    r.ask.hold = true
    var replies: [[String: Any]] = []
    r.ex.run("app.do", args: ["id": "req1", "changes": [["key": "remote.access", "value": "on"]], "ask": true,
                              "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { replies.append(v) }
    }
    r.mono += Int(r.ex.doDeadline * 1000)
    r.deadlines.forEach { $0.perform() }
    r.ask.pending?(.clicked)
    #expect(replies.count == 1 && replies.first?["result"] as? String == "failed")
    #expect(r.backend.applied.isEmpty && r.backend.state[.remoteAccess] == "off")
    #expect(r.log.entries.map(\.result) == ["failed"])
    #expect(r.trails.isEmpty)
    // Skok zegara ciągłego za termin (sen), zadanie terminu jeszcze nie ruszyło: odpowiedź karty sama sprawdza termin.
    // „Allow” niczego nie zmienia, a „Not now” nie zamienia terminu w odmowę człowieka.
    for answer in [AppAskAnswer.clicked, .notNow] {
      let j = Rig()
      j.backend.state = [.remoteAccess: "off"]
      j.ask.hold = true
      var out: [[String: Any]] = []
      j.ex.run("app.do", args: ["id": "req3", "changes": [["key": "remote.access", "value": "on"]], "ask": true,
                                "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
        if case let .value(v) = $0 { out.append(v) }
      }
      j.mono += Int(j.ex.doDeadline * 1000) + 1
      j.ask.pending?(answer)
      #expect(out.count == 1 && out.first?["result"] as? String == "failed", "\(answer)")
      #expect(j.backend.applied.isEmpty && j.backend.state[.remoteAccess] == "off", "\(answer)")
      #expect(j.log.entries.map(\.result) == ["failed"], "\(answer)")
      #expect(j.trails.isEmpty, "\(answer)")
      j.deadlines.forEach { $0.perform() }
      #expect(out.count == 1 && j.log.entries.count == 1, "\(answer)")
    }
    // Kontrola: kliknięcie przed terminem wykonuje.
    let ok = Rig()
    ok.ask.hold = true
    var got: [String: Any]?
    ok.ex.run("app.do", args: ["id": "req2", "changes": [["key": "remote.access", "value": "on"]], "ask": true,
                               "from": ["sid8": "abcd1234", "agent": "claude", "folder": "p"], "origin": "local"]) {
      if case let .value(v) = $0 { got = v }
    }
    ok.ask.pending?(.clicked)
    #expect(got?["result"] as? String == "applied")
    ok.deadlines.forEach { $0.perform() }
    #expect(ok.log.entries.map(\.result) == ["applied"])
  }

  // MARK: klasa i wartości

  @MainActor @Test func sekretTylkoCzlowiekIStatusOdrzucone() {
    for k in ["voice.key", "remote.password", "sources.files", "agents.past-prompts", "superagent.mode", "multiplayer.invite-link"] {
      let r = Rig()
      let spec = AgentOperations.spec(AgentOpKey(rawValue: k)!)
      let out = r.do([(k, spec.values.first ?? "set")])
      #expect(out?["reason"] as? String == "bad-key", "\(k)")
      #expect(r.backend.applied.isEmpty)
    }
  }

  @MainActor @Test func agentValuesWiazaAgentaNieTerminal() {
    let r = Rig()
    #expect(r.do([("agents.may-change", "on")], agent: "claude")?["reason"] as? String == "agent-value")
    #expect(r.do([("agents.may-change", "on")], agent: "codex")?["reason"] as? String == "agent-value")
    #expect(r.backend.applied.isEmpty)
    #expect(r.do([("agents.may-change", "off")], agent: "claude")?["result"] as? String == "applied")
    #expect(r.do([("agents.may-change", "on")], agent: "terminal")?["result"] as? String == "applied")
  }

  @MainActor @Test func zlaWartoscOdrzucona() {
    let r = Rig()
    #expect(r.do([("notch.sound", "loud")])?["reason"] as? String == "bad-value")
    #expect(r.do([("owner.name", "Nora\u{202E}")])?["reason"] as? String == "bad-value")
    #expect(r.do([("notch.interrupt-after", "45")])?["reason"] as? String == "bad-value")
    #expect(r.backend.applied.isEmpty)
  }

  @MainActor @Test func doPrzyjmujeRunIPustaWartosc() {
    for v in ["run", ""] {
      let r = Rig()
      #expect(r.do([("update.check", v)])?["result"] as? String == "applied", "\(v)")
      #expect(r.backend.applied.first?.value == "")
    }
    let r = Rig()
    #expect(r.do([("update.check", "now")])?["reason"] as? String == "bad-value")
  }

  // MARK: paczka w całości albo wcale

  @MainActor @Test func bladWTrzeciejZPieciuZostawiaStanSprzed() {
    let r = Rig()
    r.backend.state = [.notchSound: "off", .notchDots: "auto", .notchBanners: "on", .notchLayout: "dots-following",
                       .generalKeyboardHints: "off"]
    let before = r.backend.state
    r.backend.failOn = [.notchBanners]
    let out = r.do([("notch.sound", "on"), ("notch.dots", "projects"), ("notch.banners", "off"),
                    ("notch.layout", "following-dots"), ("general.keyboard-hints", "on")])
    #expect(out?["result"] as? String == "failed" && out?["reason"] as? String == "apply-failed")
    #expect(out?["cause"] as? String == AppOpsCause.applyError.rawValue)
    #expect(r.backend.state == before)
    #expect(r.trails.isEmpty)
    #expect(r.log.entries.allSatisfy { $0.result == "failed" && $0.knownCause == .applyError })
  }

  @MainActor @Test func appliedDopieroPoOdczycieStanu() {
    let r = Rig()
    r.backend.state = [.notchSound: "off", .notchDots: "auto"]
    r.backend.lies = [.notchDots]
    let out = r.do([("notch.sound", "on"), ("notch.dots", "projects")])
    #expect(out?["result"] as? String == "failed")
    #expect(out?["cause"] as? String == AppOpsCause.notConfirmed.rawValue)
    #expect(r.log.entries.allSatisfy { $0.knownCause == .notConfirmed })
    #expect(r.backend.state[.notchSound] == "off")
    // Kontrola: warstwa, która naprawdę zmienia stan, daje `applied` z `undo`.
    let ok = Rig()
    ok.backend.state = [.notchSound: "off", .notchDots: "auto"]
    let v = ok.do([("notch.sound", "on"), ("notch.dots", "projects")])
    #expect(v?["result"] as? String == "applied")
    let undo = (v?["results"] as? [[String: Any]])?.compactMap { $0["undo"] as? String }
    #expect(undo == ["modularos set notch.sound=off", "modularos set notch.dots=auto"])
    #expect(ok.trails.count == 2 && ok.log.entries.map(\.result) == ["applied", "applied"])
  }

  @MainActor @Test func switchPoKluczuBezDefault() throws {
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/AppOps/AppOpsExecutor.swift"), encoding: .utf8)
    for start in ["  func apply(_ c: AppOpsChange, done: @escaping (Bool) -> Void) {", "  static func value(_ k: AgentOpKey, _ s: AppOpsSnapshot) -> String? {"] {
      let from = try #require(src.range(of: start))
      let rest = src[from.upperBound...]
      let end = try #require(rest.range(of: "\n  }\n"))
      let body = String(rest[..<end.lowerBound])
      #expect(body.contains("switch c.key {") || body.contains("switch k {"))
      #expect(!body.contains("default:"), "\(start)")
    }
  }

  // MARK: sekret, wartość osobista, link

  @MainActor @Test func wartoscOsobistaWDziennikuIWynikuJakoChanged() {
    let r = Rig()
    r.backend.state = [.ownerName: "Sam"]
    let out = r.do([("owner.name", "Nora")])
    #expect(out?["result"] as? String == "applied")
    let text = String(describing: out ?? [:])
    #expect(!text.contains("Nora") && !text.contains("Sam"))
    #expect(r.log.entries.first?.value == AgentChangeStore.personalShown)
    #expect(r.trails.allSatisfy { !$0.contains("Nora") })
    // `app.read` z jawnym kluczem oddaje imię.
    if case let .value(v)? = r.run("app.read", ["keys": ["owner.name"]]) {
      #expect((v["values"] as? [String: String])?["owner.name"] == "Nora")
    } else { Issue.record("brak odczytu") }
  }

  @MainActor @Test func zaproszenieBezLinkuWWynikuDziennikuIOdczycie() {
    let link = ["mo", "://join/", "AAAA", "BBBB"].joined()
    let r = Rig()
    r.backend.state = [.multiplayerInviteLink: link]
    let out = r.do([("multiplayer.invite", "")])
    #expect(out?["result"] as? String == "applied")
    let log = String(describing: AgentChangeLog.logValue(r.log.entries))
    #expect(!String(describing: out ?? [:]).contains("join") && !log.contains("join"))
    if case let .value(v)? = r.run("app.read", ["keys": ["multiplayer.invite-link", "voice.key"]]) {
      #expect((v["values"] as? [String: String])?["multiplayer.invite-link"] == "set")
      #expect(!String(describing: v).contains("join"))
    }
    #expect(!r.trails.joined().contains("join"))
  }

  // MARK: parowanie linkiem z terminala

  private static let nora = AppOpsJoinPaste.connect(name: "Nora", host: "nora-mac.example.ts.net", turnsOn: true)

  /// Pełna droga przyjmującego: „Paste link” (schowek czytany dopiero po kliknięciu), karta z nazwą i Makiem z linku,
  /// „Connect”, dołączenie. Wynik, dziennik i linia śladu bez nazwy, hosta i linku.
  @MainActor @Test func dolaczenieLinkiemDwaKlikniecia() {
    let r = Rig()
    r.backend.pastes = [Self.nora]
    let out = r.do([("multiplayer.join", "run")], ask: true)
    #expect(out?["result"] as? String == "applied")
    #expect(r.ask.asked.count == 2)
    #expect(r.ask.asked.first?.button == "Paste link" && r.ask.asked.first?.seconds == AppOpsExecutor.joinPasteSeconds)
    let card = r.ask.asked.last
    #expect(card?.sentence == "Connect with Nora?" && card?.button == "Connect")
    #expect(card?.card == "nora-mac.example.ts.net · from the link you pasted. Connect also turns on Multiplayer and lets them reach this Mac.")
    #expect(card.map(AppAskFace.fromList) == true)
    #expect(r.backend.pasteReads == 1)
    #expect(r.backend.applied.map(\.key) == [.multiplayerJoin])
    let seen = String(describing: out ?? [:]) + String(describing: AgentChangeLog.logValue(r.log.entries)) + r.trails.joined()
    #expect(!seen.contains("Nora") && !seen.contains("ts.net") && !seen.contains("join#"))
  }

  /// Linia zgody: bez kliknięcia żadnej karty nic nie wychodzi i schowek nie jest czytany; bez „Connect” link znika.
  @MainActor @Test func dolaczenieBezKliknieciaNicNieRobi() {
    for first in [AppAskAnswer.timeout, .notNow, .busy, .noNotch, .coolingDown] {
      let r = Rig()
      r.backend.pastes = [Self.nora]
      r.ask.answers = [first]
      let out = r.do([("multiplayer.join", "run")], ask: true)
      #expect(out?["result"] as? String != "applied", "\(first)")
      #expect(r.backend.pasteReads == 0 && r.backend.applied.isEmpty, "\(first): schowek albo zmiana bez kliknięcia")
    }
    for second in [AppAskAnswer.timeout, .notNow] {
      let r = Rig()
      r.backend.pastes = [Self.nora]
      r.ask.answers = [.clicked, second]
      let out = r.do([("multiplayer.join", "run")], ask: true)
      #expect(out?["result"] as? String == (second == .notNow ? "declined" : "timeout"))
      #expect(r.backend.applied.isEmpty && r.backend.forgot == 1, "\(second): Connect bez kliknięcia")
    }
    // Kontrola: oba kliknięcia dołączają.
    let ok = Rig()
    ok.backend.pastes = [Self.nora]
    _ = ok.do([("multiplayer.join", "run")], ask: true)
    #expect(ok.backend.applied.map(\.key) == [.multiplayerJoin])
  }

  /// Zły albo pusty schowek: zdanie na karcie i „Paste link” jeszcze raz; po odmowie albo `joinTries` kartach
  /// `failed` z przyczyną `no-link`, nic nie wychodzi.
  @MainActor @Test func dolaczenieZlySchowekToKlasaNoLink() {
    let r = Rig()
    r.ask.answers = [.clicked, .notNow]
    let out = r.do([("multiplayer.join", "run")], ask: true)
    #expect(out?["result"] as? String == "failed" && out?["cause"] as? String == "no-link")
    #expect(r.ask.asked.last?.card == MultiplayerInviteModel.Copy.terminalNoLink && r.ask.asked.last?.button == "Paste link")
    #expect(r.ask.asked.last.map(AppAskFace.fromList) == true)
    #expect(r.backend.applied.isEmpty)
    let tries = Rig()
    let out2 = tries.do([("multiplayer.join", "run")], ask: true)
    #expect(out2?["cause"] as? String == "no-link" && tries.ask.asked.count == AppOpsExecutor.joinTries)
    // Drugie wklejenie z linkiem przechodzi.
    let again = Rig()
    again.backend.pastes = [.noLink(MultiplayerInviteModel.Copy.expired), Self.nora]
    #expect(again.do([("multiplayer.join", "run")], ask: true)?["result"] as? String == "applied")
    #expect(again.ask.asked.map(\.button) == ["Paste link", "Paste link", "Connect"])
  }

  /// Dwa przeplatane wywołania `multiplayer.join` (Paste X, Paste Y, Connect X, Connect Y): każde dołącza swoim linkiem,
  /// a karta „Connect with” pokazuje nazwę i Maca dokładnie tego linku, którym dołączy. Odmowa jednej karty nie zdejmuje
  /// linku drugiego wywołania. Pada, gdy link jest jeden na cały wykonawcę albo karta nie niesie swojego wywołania.
  @MainActor @Test func dwaPrzeplataneDolaczeniaKazdeSwoimLinkiem() {
    let sam = AppOpsJoinPaste.connect(name: "Sam", host: "sam-mac.example.ts.net", turnsOn: false)
    func start(_ r: Rig, _ id: String, sid8: String, into outs: @escaping ([String: Any]) -> Void) {
      let args: [String: Any] = ["id": id, "changes": [["key": "multiplayer.join", "value": ""]], "ask": true,
                                 "from": ["sid8": sid8, "agent": "claude", "folder": "proj"], "origin": "local"]
      r.ex.run("app.do", args: args) { if case let .value(v) = $0 { outs(v) } }
    }
    for order in [["reqX", "reqY"], ["reqY", "reqX"]] {
      let r = Rig()
      r.ask.hold = true
      r.backend.pastes = [Self.nora, sam]
      var outs: [String: [String: Any]] = [:]
      start(r, "reqX", sid8: "aaaa1111") { outs["reqX"] = $0 }
      start(r, "reqY", sid8: "bbbb2222") { outs["reqY"] = $0 }
      // „Paste link” na obu kartach: X czyta schowek pierwszy (link Nory), Y drugi (link Sama).
      #expect(r.ask.waiting.count == 2)
      r.ask.waiting[0].done(.clicked)
      r.ask.waiting[1].done(.clicked)
      let connects = r.ask.waiting.filter { $0.ask.join != nil }
      #expect(Set(connects.map(\.ask.id)).count == 2, "karty dwóch wywołań mają różne id")
      guard let cx = connects.first(where: { $0.ask.id.contains("reqX") }),
            let cy = connects.first(where: { $0.ask.id.contains("reqY") }) else { Issue.record("brak kart Connect"); continue }
      #expect(cx.ask.sentence == "Connect with Nora?" && cx.ask.card.hasPrefix("nora-mac.example.ts.net"))
      #expect(cy.ask.sentence == "Connect with Sam?" && cy.ask.card.hasPrefix("sam-mac.example.ts.net"))
      for id in order { (id == "reqX" ? cx : cy).done(.clicked) }
      let expected = order.map { $0 == "reqX" ? "Nora" : "Sam" }
      #expect(r.backend.joined.map(\.name) == expected, "\(order)")
      #expect(r.backend.joined.map(\.host) == expected.map { "\($0.lowercased())-mac.example.ts.net" })
      #expect(outs["reqX"]?["result"] as? String == "applied" && outs["reqY"]?["result"] as? String == "applied")
      #expect(r.backend.links.isEmpty)
    }
    // Odmowa karty Y nie zdejmuje linku X: X dołącza linkiem Nory, Y niczym.
    let d = Rig()
    d.ask.hold = true
    d.backend.pastes = [Self.nora, sam]
    var res: [String: String] = [:]
    start(d, "reqX", sid8: "aaaa1111") { res["reqX"] = $0["result"] as? String }
    start(d, "reqY", sid8: "bbbb2222") { res["reqY"] = $0["result"] as? String }
    d.ask.waiting[0].done(.clicked)
    d.ask.waiting[1].done(.clicked)
    let cards = d.ask.waiting.filter { $0.ask.join != nil }
    cards.first { $0.ask.id.contains("reqY") }?.done(.notNow)
    cards.first { $0.ask.id.contains("reqX") }?.done(.clicked)
    #expect(res["reqY"] == "declined" && res["reqX"] == "applied")
    #expect(d.backend.joined.map(\.name) == ["Nora"])
  }

  /// Zapraszający: jedna karta z każdym skutkiem i „Allow”; bez kliknięcia nic się nie dzieje.
  @MainActor @Test func zaproszenieJednaKartaZeSkutkami() {
    let r = Rig()
    r.ask.answer = .timeout
    let out = r.do([("multiplayer.invite", "run")], ask: true)
    #expect(out?["result"] as? String == "timeout" && r.backend.applied.isEmpty)
    let card = r.ask.asked.first
    #expect(card?.card == "Make an invite link? Turns on Multiplayer and lets one person reach this Mac. The link goes to your clipboard.")
    #expect(card?.button == "Allow" && card?.seconds == AppOpsExecutor.inviteAskSeconds)
    let ok = Rig()
    #expect(ok.do([("multiplayer.invite", "run")], ask: true)?["result"] as? String == "applied")
    #expect(ok.backend.applied.map(\.key) == [.multiplayerInvite])
  }

  @MainActor @Test func utworzenieLinkuNieDotykaSchowka() {
    final class LinkTransport: MultiplayerTransport {
      func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
        let l = ["mo", "://join/", "CCCC"].joined()
        done(.ok(Data(#"{"link":"\#(l)","expiresAt":1}"#.utf8)))
      }
    }
    var copied = 0
    let m = MultiplayerInviteModel(client: MultiplayerClient(transport: LinkTransport()), copy: { _ in copied += 1 })
    let before = NSPasteboard.general.changeCount
    m.create(on: true, listening: true) {}
    if case .made = m.stage {} else { Issue.record("link nie powstał") }
    #expect(copied == 0 && NSPasteboard.general.changeCount == before)
    // Kontrola: „Copy link” (gest człowieka) kopiuje.
    m.copyLink()
    #expect(copied == 1)
    // „Allow” na karcie `do multiplayer.invite` (gest człowieka): link i schowek naraz.
    let n = MultiplayerInviteModel(client: MultiplayerClient(transport: LinkTransport()), copy: { _ in copied += 1 })
    n.createAndCopy(on: true, listening: true) {}
    #expect(copied == 2 && n.copied)
    #expect(NSPasteboard.general.changeCount == before)
  }

  @MainActor @Test func sladBezWartosciOsobistejTekstuISekretu() {
    #expect(AppOpsExecutor.trailText(.claude, AppOpsChange(key: .notchSound, value: "on")).hasSuffix("to on."))
    #expect(!AppOpsExecutor.trailText(.claude, AppOpsChange(key: .ownerName, value: "Nora")).contains("Nora"))
    #expect(!AppOpsExecutor.trailText(.codex, AppOpsChange(key: .multiplayerInvite, value: "")).contains(" to "))
  }

  // MARK: odczyt każdego klucza

  @MainActor @Test func odczytKazdegoKluczaMiesciSieWLiscie() {
    var s = AppOpsSnapshot()
    s.widget = WidgetSettings()
    for id in PluginID.allCases { s.plugins[id] = true }
    s.dots = .projects
    s.rules = NotificationRules(minTurnMs: 60_000, banners: true, sound: false, awayAfterMs: 300_000, hideAfterMs: 0)
    s.glaukaComments = true; s.journal = false; s.terminalAppSend = false
    s.language = "en"; s.ownerName = "Nora"
    s.models = ModelsSnapshot(conversation: ModelsChoice(model: "sonnet", effort: "medium"),
                              reading: ModelsChoice(model: "haiku", effort: "low"),
                              calls: ModelsCalls(hour: 1, limit: 60, day: 7, dayLimit: 800, categories: [:]))
    s.superagent = SuperagentSettings()
    s.neverSendImages = true; s.loginItem = false; s.agentRow = true; s.installedByGesture = true
    s.pastPromptsAllowed = false; s.hooks = .current; s.voiceKey = true; s.voiceKeySuperagent = false
    s.remote = RemoteSnapshot()
    s.multiplayerOn = false
    s.multiplayer = MultiplayerStatus(enabled: true, listening: true, gate: "listening")
    s.multiplayer?.agent = .init(alwaysAllow: 1, projects: 2, answersDay: 3)
    s.reach = false; s.inviteMade = false; s.confirmWaiting = false; s.pairWaiting = false
    s.pairs = MultiplayerRead.Pairs(macs: [.paired: 1], people: [.waitingForYou: 2])
    s.newKeyWaiting = false; s.nearby = 2
    s.deviceConnected = false; s.driverInstalled = false; s.inputMonitoring = true
    s.updateBackground = true; s.previousAvailable = false; s.reports = false; s.installId = true
    s.sources = [.files: true, .gmail: false, .calendar: true, .whatsapp: false]
    s.list = AppOpsListSnapshot(pinned: false, hidden: true, place: .listFull)
    s.mac = AppOpsMacFacts(claudeCode: true, codex: false, obsidian: true, obsidianPlugin: false, terminalControl: .notAsked,
                           apps: Dictionary(uniqueKeysWithValues: AgentWorkplace.App.allCases.map { ($0, $0 == .iterm) }))
    s.sessions = AgentWorkplace.sessionCounts(clients: ["terminal", "obsidian", nil])
    s.tailscale = .needsLogin
    s.addContext = true
    s.addFolder = .cancelled
    s.superagentFile = AppOpsSuperagentFile(SuperagentFile.Status(state: .notes, bytes: 10, modified: Date()), now: Date())
    s.askCommand = AskLinkState(result: "partial", skill: "edited", hook: "installed").commandWord
    for k in AgentOpKey.allCases {
      let spec = AgentOperations.spec(k)
      let v = AppOpsValues.value(k, s)
      if spec.kind == .do { #expect(v == nil, "\(k.rawValue)"); continue }
      guard let v else { Issue.record("\(k.rawValue) bez odczytu"); continue }
      switch spec.type {
      case .enum?: #expect(spec.values.contains(v), "\(k.rawValue)=\(v)")
      case .int?: #expect(Int(v) != nil, "\(k.rawValue)=\(v)")
      case .text?, nil: #expect(!v.isEmpty)
      }
    }
  }

  // MARK: okno dawnych promptów

  @MainActor @Test func showPastPromptsNiczegoNieZapisujeIPoNotNowOdmawia() {
    let r = Rig()
    #expect(r.show("past-prompts")?["result"] as? String == "shown")
    #expect(r.opener.opened == [.pastPrompts])
    // Zgoda na dawne prompty i flagi kroków stoją jak przed otwarciem.
    #expect(r.hub.d.isEmpty)
    #expect(r.backend.applied.isEmpty)
    // Najwyżej raz na 10 minut.
    r.t = r.t.addingTimeInterval(60)
    #expect(r.show("past-prompts")?["reason"] as? String == "cooling-down")
    // Człowiek klika „Not now” w oknie: przez 7 dni odmowa.
    HubFlags.skip(.learn, r.hub)
    r.t = r.t.addingTimeInterval(11 * 60)
    #expect(r.show("past-prompts")?["result"] as? String == "declined")
    r.t = r.t.addingTimeInterval(6 * 86_400)
    #expect(r.show("past-prompts")?["result"] as? String == "declined")
    r.t = r.t.addingTimeInterval(2 * 86_400)
    #expect(r.show("past-prompts")?["result"] as? String == "shown")
    #expect(r.opener.opened == [.pastPrompts, .pastPrompts])
  }

  @MainActor @Test func notNowSiedemDniTakzeGdyKrokPominietyPrzedPierwszymOtwarciem() {
    let r = Rig()
    // Krok nauki pominięty, zanim agent pierwszy raz poprosił o okno.
    HubFlags.skip(.learn, r.hub)
    #expect(r.show("past-prompts")?["result"] as? String == "shown")
    // Człowiek znów klika „Not now” (ta sama flaga kroku): przez 7 dni odmowa, nie co 10 minut nowe okno.
    HubFlags.skip(.learn, r.hub)
    for minutes in [11, 30, 60 * 24, 60 * 24 * 5] {
      r.t = r.t.addingTimeInterval(Double(minutes) * 60)
      #expect(r.show("past-prompts")?["result"] as? String == "declined", "po \(minutes) min")
    }
    #expect(r.opener.opened == [.pastPrompts])
    // Po 7 dniach okno wraca raz, a kolejne „Not now” znów daje 7 dni ciszy.
    r.t = r.t.addingTimeInterval(2 * 86_400)
    #expect(r.show("past-prompts")?["result"] as? String == "shown")
    r.t = r.t.addingTimeInterval(11 * 60)
    #expect(r.show("past-prompts")?["result"] as? String == "declined")
    #expect(r.opener.opened == [.pastPrompts, .pastPrompts])
  }

  @Test func zadnaGalazWykonawcyNieZapisujeZgodyNaDawnePrompty() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/moduleONE/AppOps")
    let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }
    #expect(files.count >= 3)
    for f in files {
      let t = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
      for word in ["allowRead", "learn-read", "learnRead", "consented = true", "\"op\": \"learn", "LearnFlow"] {
        #expect(!t.contains(word), "\(f): \(word)")
      }
    }
  }

  /// `show tour`: pokaz „How modularOS works” (ta sama droga co pozycja menu); niczego nie zmienia.
  @MainActor @Test func showTourOtwieraPokaz() {
    let r = Rig()
    #expect(r.show("tour")?["result"] as? String == "shown" && r.opener.opened == [.tour])
    #expect(AppScreen(id: "tour") == .tour && AppScreen.tour.hubStep == nil && AppScreen.tour.setupPage == nil)
  }

  @MainActor @Test func showConnectIEkranySpozaListy() {
    let r = Rig()
    #expect(r.show("connect")?["result"] as? String == "shown" && r.opener.opened == [.connect])
    #expect(AgentShowRequests.shared.request(for: "connect")?.sentence == AgentCopy.shownOnRequest(.claude))
    for id in AgentOperations.screens { #expect(AppScreen(id: id) != nil, "\(id)") }
  }

  // MARK: dziennik aplikacji

  @MainActor @Test func dziennikPlik0600Limit200IWiek90Dni() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agent-changes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let path = dir.appendingPathComponent("agent-changes.json").path
    let s = AgentChangeStore(path: path, now: { now })
    s.append(AgentChangeStore.entry(at: now.addingTimeInterval(-91 * 86_400), agent: .claude, key: .notchSound, value: "on", result: .applied))
    for i in 0..<205 {
      s.append(AgentChangeStore.entry(at: now, agent: .codex, key: .notchDots, value: i % 2 == 0 ? "auto" : "projects", result: .applied))
    }
    s.append(AgentChangeStore.entry(at: now, agent: .claude, key: .ownerName, value: "Nora", result: .applied))
    s.append(AgentChangeStore.entry(at: now, agent: .claude, key: .remoteAccess, value: "on", result: .declined))
    let attrs = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let again = AgentChangeStore(path: path, now: { now })
    let all = again.recent(limit: 1000)
    #expect(all.count == AgentChangeStore.maxEntries)
    #expect(all.allSatisfy { $0.at >= now.addingTimeInterval(-90 * 86_400) })
    #expect(all.last?.result == "declined")
    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(!text.contains("Nora") && text.contains(AgentChangeStore.personalShown))
    now = now.addingTimeInterval(91 * 86_400)
    #expect(again.recent(limit: 1000).isEmpty)
  }

  // MARK: Settings › Agents

  @MainActor @Test func wierszeAgentsWTrzechStanach() {
    var setUp = 0
    var row: Bool?
    var a = SettingsActions()
    a.setUpAgents = { setUp += 1 }
    a.setAgentsMayChange = { row = $0 }
    // 1: bez znacznika gestu — przełącznik, „Set up…”, pusta lista.
    var p = AgentsPaneState()
    let ids1 = SettingsRows.agentRows(p, a).map(\.id)
    #expect(ids1 == ["agentsSwitch", "agentsTerminalApp", "agentsSetUp", "agentsChanges"])
    let items1 = SettingsRows.agentRows(p, a)
    #expect(items1[0].label == AgentCopy.switchRow && items1[2].label == AgentCopy.setUpRow)
    #expect(items1[1].label == AgentCopy.terminalAppRow)
    #expect(items1[3].help.map(\.text) == [AgentCopy.changesNone])
    items1[2].run?.run()
    items1[0].set?(false)
    #expect(setUp == 1 && row == false)
    // 2: po geście — bez „Set up…”.
    p.installedByGesture = true
    #expect(SettingsRows.agentRows(p, a).map(\.id) == ["agentsSwitch", "agentsTerminalApp", "agentsChanges"])
    // 3: wyłączony wiersz i lista wpisów (wartość osobista bez imienia).
    p.mayChange = false
    p.changes = [AgentChangeStore.entry(at: Date(), agent: .claude, key: .notchSound, value: "on", result: .applied),
                 AgentChangeStore.entry(at: Date(), agent: .claude, key: .ownerName, value: "Nora", result: .applied),
                 AgentChangeStore.entry(at: Date(), agent: .codex, key: .remoteAccess, value: "on", result: .timeout)]
    let items3 = SettingsRows.agentRows(p, a)
    #expect(items3[0].value == "off")
    let lines = items3[2].help.map(\.text)
    #expect(lines.count == 3 && lines.contains { $0.contains("to on.") } && !lines.joined().contains("Nora"))
    #expect(lines.contains { $0.contains("no answer") })
    // 4: porażka mówi przyczynę z listy; wpis sprzed przyczyn mówi, że jej nie zapisano. Nigdy gołe „didn’t work”.
    for c in AppOpsCause.allCases {
      let line = SettingsRows.changeLine(AgentChangeStore.entry(at: Date(), agent: .claude, key: .multiplayerOn, value: "on",
                                                                 result: .failed, cause: c))
      #expect(line.contains(AgentCopy.causeText(c)) && line.hasSuffix("(Claude)"), "\(c.rawValue)")
      #expect(!line.hasSuffix("didn’t work (Claude)"), "\(c.rawValue)")
    }
    #expect(Set(AppOpsCause.allCases.map(AgentCopy.causeText)).count == AppOpsCause.allCases.count)
    let old = SettingsRows.changeLine(AgentChangeStore.entry(at: Date(), agent: .claude, key: .notchSound, value: "on", result: .failed))
    #expect(old.contains(AgentCopy.causeText(nil)))
  }

  @MainActor @Test func setUpWOknieOtwieraConnect() {
    let flags = MemFlags()
    let store = WidgetSettingsStore(path: FileManager.default.temporaryDirectory
      .appendingPathComponent("agents-\(UUID().uuidString).json").path)
    let c = SettingsController(store: store, plugins: Plugins(storage: flags, widget: store))
    c.agentSwitch = AgentSwitch(storage: flags)
    c.agentChanges = MemLog()
    var opened = 0
    c.openAgentSetUp = { opened += 1 }
    c.actions.setUpAgents()
    c.actions.setAgentsMayChange(false)
    #expect(opened == 1)
    #expect(c.agentSwitch.row == false && c.state.agents.mayChange == false)
  }
}

// MARK: - zgłoszenie agenta (`modularos report`)

/// Ramka `app.do` z kluczem `about.report` (wartość = numer): aplikacja sprawdza wołającego, przełącznik i raporty
/// użycia, potem zostawia ślad (szara linia, wpis z numerem). Każda linia ma przypadek, który pada po jej wyłączeniu.
@Suite(.serialized) struct AgentReportAppTests {
  private static let code = "MO-ABC234"

  @MainActor private func withReports<T>(_ on: Bool, _ body: () -> T) -> T {
    let saved = AppOpsExecutor.reportsAllowed
    AppOpsExecutor.reportsAllowed = { on }
    defer { AppOpsExecutor.reportsAllowed = saved }
    return body()
  }

  @MainActor @Test func zgloszenieAgentaZostawiaSladINumerWDzienniku() {
    let r = Rig()
    let out = withReports(true) { r.do([("about.report", Self.code)]) }
    #expect(out?["result"] as? String == "applied")
    #expect(r.ask.asked.isEmpty, "zgłoszenie nie pokazuje pytania: zgodą było „tak” w rozmowie")
    #expect(r.trails == ["Claude sent a report: \(Self.code)."])
    #expect(r.log.entries.map(\.key) == ["about.report"] && r.log.entries.first?.value == Self.code)
    #expect(r.log.entries.first?.result == "applied")
    // `modularos log` dostaje numer.
    if case let .value(v)? = r.run("app.log", [:] as [String: Any]),
       let entries = v["entries"] as? [[String: Any]] {
      #expect(entries.last?["value"] as? String == Self.code)
    } else { Issue.record("app.log") }
    #expect(r.backend.applied.isEmpty, "zgłoszenie niczego nie zmienia w ustawieniach")
  }

  @MainActor @Test func czlowiekWTerminaluNieWysylaZgloszeniaAgenta() {
    let r = Rig()
    let out = withReports(true) { r.do([("about.report", Self.code)], agent: "terminal") }
    #expect(out?["reason"] as? String == "no-session")
    #expect(r.trails.isEmpty && r.log.entries.isEmpty)
  }

  @MainActor @Test func wylaczonyPrzelacznikZatrzymujeZgloszenie() {
    let r = Rig()
    r.on = false
    let out = withReports(true) { r.do([("about.report", Self.code)]) }
    #expect(out?["reason"] as? String == "switch-off")
    #expect(r.trails.isEmpty && r.log.entries.isEmpty)
  }

  @MainActor @Test func wylaczoneRaportyUzyciaZatrzymujaZgloszenie() {
    let r = Rig()
    let out = withReports(false) { r.do([("about.report", Self.code)]) }
    #expect(out?["result"] as? String == "failed")
    #expect(r.trails.isEmpty && r.log.entries.isEmpty)
  }

  @MainActor @Test func numerSpozaWzoruIRamkaZdalnaSaOdrzucone() {
    let r = Rig()
    for v in ["MO-abc234", "ZNACZNIK", ""] {
      let out = withReports(true) { r.do([("about.report", v)]) }
      #expect(out?["reason"] as? String == "bad-value", "\(v)")
    }
    let remote = withReports(true) { r.do([("about.report", Self.code)], origin: "phone") }
    #expect(remote?["reason"] as? String == "not-local")
    #expect(r.trails.isEmpty && r.log.entries.isEmpty)
  }

  @MainActor @Test func settingsAgentsPokazujeNumerITekstPoMasce() {
    let saved = SettingsRows.reportText
    SettingsRows.reportText = { $0 == Self.code ? "It said failed twice in <name>." : nil }
    defer { SettingsRows.reportText = saved }
    var p = AgentsPaneState()
    p.changes = [AgentChangeStore.entry(at: Date(), agent: .claude, key: .aboutReport, value: Self.code, result: .applied)]
    let help = SettingsRows.agentRows(p, SettingsActions()).first { $0.id == "agentsChanges" }?.help.map(\.text) ?? []
    #expect(help.count == 2)
    #expect(help.first?.hasSuffix("Claude sent a report: \(Self.code).") == true)
    #expect(help.last == AgentCopy.reportSentText + " It said failed twice in <name>.")
  }
}
