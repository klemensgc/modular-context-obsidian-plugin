// Zmiany agenta prawdziwą drogą: ramka `app.do` → wykonawca (`AppOpsExecutor`) → prawdziwy backend ustawień
// (`AppOpsSettingsBackend`) z własnym magazynem w katalogu tymczasowym i atrapą usługi, która odpowiada KSZTAŁTEM
// prawdziwej usługi (wzorzec `core/packages/daemon/src/agent-ops/fixtures/api-settings.json`, pilnowany testem usługi).
// Wcześniej testy wykonawcy szły przez atrapę backendu, a odczyt po zmianie nigdy nie parsował prawdziwej odpowiedzi,
// więc `agents.terminal-app=on` i `notch.dots` zawsze się cofały. Tu:
//   · każda operacja `set` z listy pokrytej kończy się `applied` (odczyt po zmianie czyta to samo miejsce co zapis);
//     każda pozostała ma powód na liście wyjątków, więc nowa operacja nie przejdzie bez decyzji;
//   · `multiplayer.on=on` po kliknięciu czeka na skutek gestu; pęk kluczy czekający na człowieka daje
//     `keychain-waiting` bez zapisu `enabled:false` (prawdziwy kontroler Multiplayera na atrapie pęku);
//   · każda porażka ma przyczynę z zamkniętej listy w odpowiedzi i w dzienniku.
// Nic nie idzie na port usługi, nic się nie otwiera, prawdziwy pęk kluczy nie jest dotykany.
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

private final class Log: AgentChangeLogging {
  var entries: [AgentChangeEntry] = []
  func append(_ e: AgentChangeEntry) { entries.append(e) }
  func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
}

/// Karta pytania: człowiek klika przycisk.
private final class Clicker: AppAskPresenting {
  var asked = 0
  func ask(_ ask: AppAsk, done: @escaping (AppAskAnswer) -> Void) { asked += 1; done(.clicked) }
  func showTrail(_ line: AppAskTrailLine) {}
}

private final class Opener: AppScreenOpening {
  func open(_ screen: AppScreen, request: AgentShowRequest) {}
}

private final class Sink: RemoteFrameSink {
  func send(_ line: Data) {}
}

/// Pęk kluczy w pamięci: odczyt z wątku głównego od razu, odczyt w tle (jak okno systemowe pęku) może czekać.
private final class Keychain: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  private var hold = false
  private let gate = DispatchSemaphore(value: 0)
  private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
  func holdBackground() { locked { hold = true } }
  func release() { locked { hold = false }; gate.signal() }
  func read(account: String) -> SecretRead {
    if !Thread.isMainThread, locked({ hold }) { _ = gate.wait(timeout: .now() + 5) }
    return locked { items[account].map { .found($0) } ?? .missing }
  }
  func replace(account: String, label: String, data: Data) -> Bool { locked { items[account] = data; return true } }
  func update(account: String, data: Data) -> Bool {
    locked { guard items[account] != nil else { return false }; items[account] = data; return true }
  }
  func delete(account: String) -> Bool { locked { items[account] = nil; return true } }
  var switchEnabled: Bool? {
    locked {
      guard let d = items[MultiplayerVault.switchAccount],
            let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
      return o["enabled"] as? Bool
    }
  }
}

private let fixtureURL = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("core/packages/daemon/src/agent-ops/fixtures/api-settings.json")

/// Atrapa usługi o kształcie prawdziwej: `GET /api/settings` = wzorzec z bieżącymi polami tablicy pod `settings`
/// i sekcją `glauka` obok; `POST /api/settings` łączy pola i odpowiada `{ok, settings}` albo `{ok, glauka}`.
private final class Service {
  var top: [String: Any]
  var settings: [String: Any]
  var glauka: [String: Any]
  var posts: [String] = []

  init() throws {
    let o = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
    top = o
    settings = o["settings"] as! [String: Any]
    glauka = o["glauka"] as? [String: Any] ?? ["journal": true]
    // Stan startowy różny od tego, na co agent będzie zmieniał.
    settings["terminalAppSend"] = false
    settings["dotsSource"] = "auto"
  }

  func get(_ path: String) -> Data? {
    guard path == "/api/settings" else { return nil }
    var o = top
    o["settings"] = settings
    o["glauka"] = glauka
    return try? JSONSerialization.data(withJSONObject: o)
  }

  func post(_ path: String, _ body: Data) -> (Int?, Data) {
    posts.append(path)
    guard path == "/api/settings", let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return (404, Data()) }
    var out: [String: Any] = ["ok": true]
    for (k, v) in o {
      if k == "glauka", let g = v as? [String: Any] {
        for (gk, gv) in g { glauka[gk] = gv }
        out["glauka"] = glauka
      } else { settings[k] = v }
    }
    let sectionOnly = o.count == 1 && o["glauka"] is [String: Any]
    if !sectionOnly { out["settings"] = settings }
    return (200, (try? JSONSerialization.data(withJSONObject: out)) ?? Data())
  }
}

@MainActor
private final class Rig {
  let service: Service
  let flags = Flags()
  let log = Log()
  let ask = Clicker()
  let store: WidgetSettingsStore
  let apply: SettingsApply
  let backend = AppOpsSettingsBackend()
  let keychain = Keychain()
  lazy var mp: MultiplayerController = {
    MultiplayerController(vault: MultiplayerVault(store: keychain, now: { 1_700_000_000_000 }), sink: Sink(), flag: { true },
                          displayName: { "Mac" }, checkBundle: { done in DispatchQueue.main.async { done(.allow) } },
                          panelShipped: true, vaultQueue: .background(label: "test.app.mp"))
  }()
  lazy var ex: AppOpsExecutor = {
    let e = AppOpsExecutor(backend: backend, switchOn: { true }, presenter: { [unowned self] in ask }, trail: { _ in },
                           changes: log, show: AppShow(opener: Opener(), storage: flags, hubFlags: Flags(), now: { Date() }),
                           now: { Date(timeIntervalSince1970: 1_800_000_000) })
    e.scheduleDeadline = { _, _ in }
    return e
  }()

  init() throws {
    service = try Service()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-ops-przyczyny-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
    apply = SettingsApply(store: store, plugins: Plugins(storage: flags, widget: store, codexDetected: { true }))
    apply.pluginWiring = { _ in }
    apply.shareGuard = { _ in }
    apply.poster = { [unowned self] path, body, done in let r = service.post(path, body); done(r.0, r.1) }
    backend.apply = apply
    backend.getService = { [unowned self] path, _, done in done(service.get(path)) }
    backend.multiplayer = { [unowned self] in mp }
    backend.multiplayerGesture = {}
  }

  func `do`(_ key: AgentOpKey, _ value: String, wait: Double = 5) async -> [String: Any]? {
    let args: [String: Any] = ["id": "req1", "changes": [["key": key.rawValue, "value": value]], "ask": false,
                               "from": ["sid8": "abcd1234", "agent": "terminal", "folder": "proj"], "origin": "local"]
    var out: [String: Any]?
    ex.run("app.do", args: args) { r in if case let .value(v) = r { out = v } }
    let end = Date().addingTimeInterval(wait)
    while out == nil, Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    return out
  }

  func read(_ keys: [AgentOpKey]) async -> [AgentOpKey: String] {
    var out: [AgentOpKey: String]?
    backend.read(keys) { out = $0 }
    let end = Date().addingTimeInterval(4)
    while out == nil, Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    return out ?? [:]
  }

  func helloMultiplayer() async {
    mp.helloSent()
    let end = Date().addingTimeInterval(5)
    while mp.awaitingKeychain, Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
  }
}

/// Operacje `set`, których nie da się przejść prawdziwym backendem w przebiegu testów, z powodem.
private let notCovered: [AgentOpKey: String] = [
  .sessionPinned: "list at the notch, covered by SesjaStanAppTests",
  .sessionHidden: "list at the notch, covered by SesjaStanAppTests",
  .plusAddContext: "the + checkbox setting, covered by SrodowiskoAppTests",
  .agentsMayChange: "app-wide switch shared by every test",
  .modelsConversationModel: "own route /api/glauka/models; write and read decode the same answer",
  .modelsConversationEffort: "own route /api/glauka/models; write and read decode the same answer",
  .modelsReadingModel: "own route /api/glauka/models; write and read decode the same answer",
  .modelsReadingEffort: "own route /api/glauka/models; write and read decode the same answer",
  .notchSound: "writes the app-wide store through AppModeWiring",
  .generalMode: "writes the app-wide store through AppModeWiring",
  .glaukaNeverSendImages: "app-wide preference shared by every test",
  .voiceReadAloud: "reading the voice page reads the key status from the keychain",
  .voiceRemarks: "reading the voice page reads the key status from the keychain",
  .voiceVoice: "reading the voice page reads the key status from the keychain",
  .voiceKeySuperagent: "reading the voice page reads the key status from the keychain",
  .voiceKeepListening: "reading the voice page reads the key status from the keychain",
  .voiceJournal: "reading the voice page reads the key status from the keychain",
  .remoteAccess: "phone access lives in the keychain",
  .remotePush: "phone access lives in the keychain",
  .remotePrivateNetworkOnly: "phone access lives in the keychain",
  .multiplayerOn: "own tests below with a Multiplayer controller",
  .multiplayerOwnControl: "Multiplayer service route; the backend refuses it in test runs",
  .multiplayerAcceptRequests: "Multiplayer service route; the backend refuses it in test runs",
  .multiplayerReach: "Multiplayer serve model; the backend refuses it in test runs",
  .generalOpenAtLogin: "registers a real login item",
  .generalLanguage: "config route; read and write use DaemonConfigView",
  .ownerName: "config route; read and write use DaemonConfigView",
  .superagentChronicle: "superagent route",
  .updateBackground: "app-wide updater",
  .reports: "report switch lives in the keychain",
  .sourcesGmail: "setup engine process",
  .sourcesCalendar: "setup engine process",
  .sourcesWhatsapp: "setup engine process",
]

/// Wartość różna od bieżącej, dozwolona przez listę.
private func otherValue(_ spec: AgentOpSpec, current: String?) -> String? {
  var cands = spec.values
  if spec.type == .int {
    if let lo = spec.min { cands.append(String(lo)) }
    if let hi = spec.max { cands.append(String(hi)) }
  }
  return cands.first { $0 != current && AppOpsExecutor.valid(spec, $0) }
}

@Suite(.serialized) struct AppOpsPrzyczynyAppTests {
  /// Kanał Terminal.app i źródło kropek: zapis i odczyt po zmianie na kształcie prawdziwej usługi.
  @MainActor @Test func terminalAppIKropkiApplied() async throws {
    let r = try Rig()
    let t = await r.do(.agentsTerminalApp, "on")
    #expect(t?["result"] as? String == "applied", "\(t ?? [:])")
    #expect(r.ask.asked == 1, "włączenie kanału pyta")
    #expect(r.service.settings["terminalAppSend"] as? Bool == true, "zapis nie został cofnięty")
    let d = await r.do(.notchDots, "projects")
    #expect(d?["result"] as? String == "applied", "\(d ?? [:])")
    let v = await r.read([.notchDots, .agentsTerminalApp])
    #expect(v[.notchDots] == "projects")
    #expect(v[.agentsTerminalApp] == "on")
  }

  /// Każda operacja `set` z listy: prawdziwy wykonawca i backend kończą `applied`; reszta ma powód wyjątku.
  @MainActor @Test func kazdaOperacjaSetAppliedAlboWyjatek() async throws {
    let sets = AgentOpKey.allCases.filter { k in
      let s = AgentOperations.spec(k)
      return s.kind == .set && s.opClass != .secret && s.opClass != .personOnly
    }
    var checked = 0
    for k in sets where notCovered[k] == nil {
      let r = try Rig()
      let spec = AgentOperations.spec(k)
      let before = await r.read([k])[k]
      guard let v = otherValue(spec, current: before) else {
        Issue.record("\(k.rawValue): brak innej wartości niż \(before ?? "nil")")
        continue
      }
      let out = await r.do(k, v)
      #expect(out?["result"] as? String == "applied", "\(k.rawValue)=\(v): \(out ?? [:])")
      #expect(await r.read([k])[k] == v, "\(k.rawValue): odczyt po zmianie")
      checked += 1
    }
    #expect(checked >= 20, "pokryte operacje: \(checked)")
    for k in notCovered.keys { #expect(sets.contains(k), "wyjątek dla operacji spoza listy set: \(k.rawValue)") }
  }

  /// `multiplayer.on=on` po kliknięciu: stan ustala się po chwili (odczyt pęku w tle, paczka, klucz) i wynik to
  /// `applied`. Bez czekania na skutek odczyt po zmianie widział „off” i cofał włączenie.
  @MainActor @Test func multiplayerOnZOpoznieniemApplied() async throws {
    let r = try Rig()
    r.apply.setPlugin(.multiplayer, true)
    await r.helloMultiplayer()
    let out = await r.do(.multiplayerOn, "on")
    #expect(out?["result"] as? String == "applied", "\(out ?? [:])")
    #expect(r.mp.status.enabledOnThisMac)
    #expect(r.keychain.switchEnabled == true)
    #expect(r.log.entries.last?.result == "applied")
  }

  /// Pęk kluczy czeka na człowieka dłużej niż limit: `failed` z przyczyną `keychain-waiting`, bez zapisu
  /// `enabled:false` (przełącznik zostaje włączony i dokończy się po odpowiedzi człowieka).
  @MainActor @Test func multiplayerOnPekCzekaBezWylaczenia() async throws {
    let r = try Rig()
    r.apply.setPlugin(.multiplayer, true)
    r.backend.multiplayerLimit = 0.3
    await r.helloMultiplayer()
    r.keychain.holdBackground()
    let out = await r.do(.multiplayerOn, "on")
    #expect(out?["result"] as? String == "failed")
    #expect(out?["cause"] as? String == AppOpsCause.keychainWaiting.rawValue)
    #expect(r.keychain.switchEnabled == true, "żadnego enabled:false")
    #expect(r.log.entries.last?.knownCause == .keychainWaiting)
    #expect(SettingsRows.changeLine(r.log.entries.last!).contains(AgentCopy.causeText(.keychainWaiting)))
    r.keychain.release()
  }

  /// Dodatek wyłączony: bez karty, przyczyna `plugin-off`.
  @MainActor @Test func dodatekWylaczonyToPluginOff() async throws {
    let r = try Rig()
    r.apply.setPlugin(.multiplayer, false)
    let out = await r.do(.multiplayerOn, "on")
    #expect(out?["result"] as? String == "failed")
    #expect(out?["cause"] as? String == AppOpsCause.pluginOff.rawValue)
    #expect(r.ask.asked == 0)
  }

  /// Usługa odmawia zapisu: przyczyna `service-refused`.
  @MainActor @Test func uslugaOdmawiaToServiceRefused() async throws {
    let r = try Rig()
    r.apply.poster = { _, _, done in done(500, Data()) }
    let out = await r.do(.notchDots, "projects")
    #expect(out?["result"] as? String == "failed")
    #expect(out?["cause"] as? String == AppOpsCause.serviceRefused.rawValue)
    #expect(r.log.entries.last?.knownCause == .serviceRefused)
  }
}
