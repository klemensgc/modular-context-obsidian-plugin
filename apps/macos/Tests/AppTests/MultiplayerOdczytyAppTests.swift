// Odczyt par Multiplayera dla polecenia `modularos`: liczby własnych Maków i osób według stanu
// (`multiplayer.macs.*`, `multiplayer.people.*`), `multiplayer.pair` i `multiplayer.confirm`.
//   · podział na Maki i osoby jak na stronie Multiplayera (login albo zapamiętany zamiar), zaproszenie od osoby przy
//     wyłączonych pytaniach od ludzi pominięte jak na stronie;
//   · surowe wartości aplikacji (to, co idzie ramką do usługi) nie niosą nazwy, loginu, adresu ani kodu pary;
//   · `multiplayer.confirm` = `waiting`, gdy prośba albo kod czeka na człowieka, `none`, gdy nie czeka;
//   · Multiplayer wyłączony albo pary nieodczytane: liczby `unknown` (nie zgadujemy), nic nie czeka przy wyłączonym;
//   · prawdziwa droga: ramka `app.read` → wykonawca → backend ustawień z prawdziwym kontrolerem Multiplayera na
//     atrapie pęku kluczy i atrapą odczytu par; nic nie idzie na port usługi, nic się nie otwiera.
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
  func open(_ screen: AppScreen, request: AgentShowRequest) {}
}

private final class Log: AgentChangeLogging {
  var entries: [AgentChangeEntry] = []
  func append(_ e: AgentChangeEntry) { entries.append(e) }
  func recent(limit: Int) -> [AgentChangeEntry] { Array(entries.suffix(limit)) }
}

private final class Sink: RemoteFrameSink {
  func send(_ line: Data) {}
}

/// Pęk kluczy w pamięci (nigdy prawdziwy).
private final class Keychain: SecretStore, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  func read(account: String) -> SecretRead {
    lock.lock(); defer { lock.unlock() }
    return items[account].map { .found($0) } ?? .missing
  }
  func replace(account: String, label: String, data: Data) -> Bool { lock.lock(); items[account] = data; lock.unlock(); return true }
  func update(account: String, data: Data) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard items[account] != nil else { return false }
    items[account] = data
    return true
  }
  func delete(account: String) -> Bool { lock.lock(); items[account] = nil; lock.unlock(); return true }
}

/// Nazwy, loginy, adresy i kody par: żadne z nich nie może wyjść odczytem.
private let secretBits = ["Nora", "Sam", "MacBook", "studio-mini", "nora@example.com", "sam@example.com",
                          "tail1234", "ts.net", "8443", "valley", "salmon", "67", "otter", "maple", "k1", "k2", "p-"]

private func peer(_ id: String, _ state: String, name: String, login: String?, same: Bool, address: String,
                  words: String = "valley · salmon · 67") -> MultiplayerPeer {
  MultiplayerPeer(peerId: id, login: login, displayName: name, address: address, state: state, keyId: "k1", words: words,
                  candidateKeyId: "k2", candidateWords: "otter · maple · 12", sameLogin: same)
}

/// Dwa własne Maki (jeden czeka na porównanie kodu, jeden prosi o parę), Mac z linku bez loginu zapamiętany jako Mac
/// (czeka na tamten), osoba sparowana, osoba wstrzymana, osoba czekająca na tamtą stronę, zaproszenie od osoby.
private let fixture: [MultiplayerPeer] = [
  peer("p-1", "active", name: "Nora's MacBook", login: "nora@example.com", same: true, address: "https://nora-mac.tail1234.ts.net:8443"),
  peer("p-2", "unconfirmed", name: "studio-mini", login: "nora@example.com", same: true, address: "https://studio-mini.tail1234.ts.net:8443"),
  peer("p-3", "invited-in", name: "MacBook Pro", login: "nora@example.com", same: true, address: "https://mbp.tail1234.ts.net:8443"),
  peer("p-4", "invited-out", name: "Nora's iMac", login: nil, same: true, address: "https://imac.tail1234.ts.net:8443"),
  peer("p-5", "active", name: "Sam", login: "sam@example.com", same: false, address: "https://sam.tail1234.ts.net:8443"),
  peer("p-6", "paused", name: "Sam's laptop", login: "sam@example.com", same: false, address: "https://sam2.tail1234.ts.net:8443"),
  peer("p-7", "invited-out", name: "Sam's desk", login: nil, same: true, address: "https://desk.tail1234.ts.net:8443"),
  peer("p-8", "invited-in", name: "Sam's studio", login: "sam@example.com", same: false, address: "https://st.tail1234.ts.net:8443"),
  peer("p-9", "key-changed", name: "Sam's old Mac", login: "sam@example.com", same: false, address: "https://old.tail1234.ts.net:8443"),
]
private let fixtureIntents = ["p-4": "mac", "p-7": "person"]

private let pairKeys: [AgentOpKey] = AgentOpKey.allCases.filter { AppOpsValues.pairCount($0) != nil }
private let multiplayerKeys: [AgentOpKey] = AgentOpKey.allCases.filter { $0.rawValue.hasPrefix("multiplayer.") }

private func waitFor(_ s: Double = 5, _ ok: @escaping @MainActor () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(s)
  while Date() < end {
    if await MainActor.run(body: ok) { return true }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }
  return await MainActor.run(body: ok)
}

@MainActor
private final class Rig {
  let flags = Flags()
  let store: WidgetSettingsStore
  let apply: SettingsApply
  let backend = AppOpsSettingsBackend()
  let keychain = Keychain()
  var peers: [MultiplayerPeer]? = fixture
  var status: MultiplayerStatus? = MultiplayerStatus(enabled: true, listening: true, gate: "listening",
                                                      selfAddress: "https://studio-mini.tail1234.ts.net:8443",
                                                      words: "valley · salmon · 67", selfLogin: "nora@example.com")
  var pairReads = 0
  lazy var mp: MultiplayerController = {
    MultiplayerController(vault: MultiplayerVault(store: keychain, now: { 1_700_000_000_000 }), sink: Sink(), flag: { true },
                          displayName: { "Mac" }, checkBundle: { done in DispatchQueue.main.async { done(.allow) } },
                          panelShipped: true, vaultQueue: .background(label: "test.app.mp.odczyty"))
  }()
  lazy var ex: AppOpsExecutor = {
    let e = AppOpsExecutor(backend: backend, switchOn: { true }, presenter: { nil }, trail: { _ in }, changes: Log(),
                           show: AppShow(opener: Opener(), storage: flags, hubFlags: Flags(), now: { Date() }),
                           now: { Date(timeIntervalSince1970: 1_800_000_000) })
    e.scheduleDeadline = { _, _ in }
    return e
  }()
  var replies: [[String: Any]] = []

  init() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mp-odczyty-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    store = WidgetSettingsStore(path: WidgetSettingsStore.path(inDockDir: dir.path))
    apply = SettingsApply(store: store, plugins: Plugins(storage: flags, widget: store, codexDetected: { true }))
    apply.pluginWiring = { _ in }
    apply.shareGuard = { _ in }
    apply.poster = { _, _, done in done(404, Data()) }
    backend.apply = apply
    backend.getService = { _, _, done in done(nil) }
    backend.multiplayer = { [unowned self] in mp }
    backend.multiplayerGesture = {}
    backend.multiplayerIntents = { fixtureIntents }
    backend.multiplayerPairs = { [unowned self] done in
      pairReads += 1
      done(status, peers)
    }
  }

  /// Multiplayer włączony w dodatku i na tym Macu (gest jak „Turn on” w panelu, pęk kluczy w pamięci).
  func turnOn() async {
    apply.setPlugin(.multiplayer, true)
    mp.helloSent()
    _ = await waitFor { !self.mp.awaitingKeychain }
    mp.enableFromPanel()
    _ = await waitFor { self.mp.status.enabledOnThisMac }
  }

  /// Ramka `app.read`, jak od usługi; surowe wartości odpowiedzi aplikacji.
  func read(_ keys: [AgentOpKey]) async -> [String: String] {
    let n = replies.count
    ex.run("app.read", args: ["keys": keys.map(\.rawValue)]) { [unowned self] r in
      if case let .value(v) = r { replies.append(v) } else { replies.append([:]) }
    }
    _ = await waitFor { self.replies.count > n }
    return (replies.last?["values"] as? [String: String]) ?? [:]
  }
}

@Suite(.serialized) struct MultiplayerOdczytyAppTests {
  @Test func liczbyParJakStronaMultiplayera() {
    let on = MultiplayerStatus(enabled: true, listening: true, gate: "listening", acceptRequests: true)
    let p = MultiplayerRead.pairs(fixture, status: on, intents: fixtureIntents)
    #expect(p.macs == [.paired: 1, .compareCode: 1, .waitingForYou: 1, .waitingForThem: 1])
    #expect(p.people == [.paired: 1, .paused: 1, .waitingForThem: 1, .waitingForYou: 1, .compareCode: 1])
    #expect(p.waitsForPerson && p.waitsForThem)
    // Pytania od ludzi wyłączone: zaproszenia od osoby strona nie pokazuje i nie da się go przyjąć.
    let off = MultiplayerStatus(enabled: true, listening: true, gate: "listening", acceptRequests: false)
    #expect(MultiplayerRead.pairs(fixture, status: off, intents: fixtureIntents).people[.waitingForYou] == nil)
    // Mac z linku bez loginu i bez zamiaru stoi w osobach, jak na stronie.
    #expect(MultiplayerRead.pairs([fixture[3]], status: on, intents: [:]).people == [.waitingForThem: 1])
    // Nic nie czeka: sparowane i wstrzymane.
    let calm = MultiplayerRead.pairs([fixture[0], fixture[4], fixture[5]], status: on, intents: [:])
    #expect(!calm.waitsForPerson && !calm.waitsForThem)
    #expect(MultiplayerRead.pairs([peer("p-x", "dziwny", name: "Nora", login: nil, same: true, address: "x")], status: on, intents: [:]) == .init())
  }

  /// Surowe wartości aplikacji (przed jakimkolwiek maskowaniem usługi i polecenia): same liczby i słowa z listy.
  @Test func wartosciBezNazwLoginowAdresowIKodow() {
    var s = AppOpsSnapshot()
    s.plugins[.multiplayer] = true
    s.multiplayerOn = true
    s.multiplayer = MultiplayerStatus(enabled: true, listening: true, gate: "listening",
                                      selfAddress: "https://studio-mini.tail1234.ts.net:8443", keyId: "k1",
                                      words: "valley · salmon · 67", selfLogin: "nora@example.com")
    let p = MultiplayerRead.pairs(fixture, status: s.multiplayer, intents: fixtureIntents)
    s.pairs = p
    s.confirmWaiting = p.waitsForPerson
    s.pairWaiting = p.waitsForThem
    var out: [String: String] = [:]
    for k in multiplayerKeys { if let v = AppOpsValues.value(k, s) { out[k.rawValue] = v } }
    #expect(pairKeys.count == 10)
    for k in pairKeys { #expect(out[k.rawValue] != nil, "\(k.rawValue)") }
    #expect(out["multiplayer.macs.paired"] == "1" && out["multiplayer.macs.compare-code"] == "1"
      && out["multiplayer.macs.waiting-for-you"] == "1" && out["multiplayer.macs.paused"] == "0")
    #expect(out["multiplayer.people.paired"] == "1" && out["multiplayer.people.paused"] == "1"
      && out["multiplayer.people.compare-code"] == "1")
    #expect(out["multiplayer.confirm"] == "waiting" && out["multiplayer.pair"] == "waiting")
    let text = String(describing: out)
    for b in secretBits { #expect(!text.contains(b), "\(b)") }
    for (k, v) in out {
      let spec = AgentOperations.spec(AgentOpKey(rawValue: k)!)
      #expect(spec.type == .int ? Int(v) != nil : spec.values.contains(v), "\(k)=\(v)")
    }
  }

  @Test func confirmNoneGdyNicNieCzeka() {
    var s = AppOpsSnapshot()
    let p = MultiplayerRead.pairs([fixture[0], fixture[3], fixture[4]], status: nil, intents: fixtureIntents)
    s.pairs = p
    s.confirmWaiting = p.waitsForPerson
    s.pairWaiting = p.waitsForThem
    #expect(AppOpsValues.value(.multiplayerConfirm, s) == "none")
    #expect(AppOpsValues.value(.multiplayerPair, s) == "waiting")
    // Bez odczytu par: bez wartości (nie zgadujemy).
    #expect(AppOpsValues.value(.multiplayerConfirm, AppOpsSnapshot()) == nil)
    #expect(AppOpsValues.value(.multiplayerMacsPaired, AppOpsSnapshot()) == nil)
  }

  /// Prawdziwa droga ramki `app.read`: Multiplayer wyłączony = nic nie czeka i bez liczb, bez pytania o pary;
  /// włączony = liczby z par, `confirm` `waiting`, a po decyzji człowieka `none`.
  @MainActor @Test func ramkaAppReadPrawdziwaDroga() async throws {
    let r = try Rig()
    let keys = pairKeys + [.multiplayerConfirm, .multiplayerPair]
    let off = await r.read(keys)
    #expect(off["multiplayer.confirm"] == "none" && off["multiplayer.pair"] == "none", "\(off)")
    for k in pairKeys { #expect(off[k.rawValue] == "unknown", "\(k.rawValue)") }
    #expect(r.pairReads == 0, "wyłączony Multiplayer: bez odczytu par")

    await r.turnOn()
    let on = await r.read(keys)
    #expect(r.pairReads == 1)
    #expect(on["multiplayer.confirm"] == "waiting" && on["multiplayer.pair"] == "waiting", "\(on)")
    #expect(on["multiplayer.macs.paired"] == "1" && on["multiplayer.macs.waiting-for-you"] == "1"
      && on["multiplayer.people.waiting-for-them"] == "1" && on["multiplayer.people.paused"] == "1", "\(on)")
    let text = String(describing: on)
    for b in secretBits { #expect(!text.contains(b), "\(b)") }

    // Człowiek przyjął i porównał kody: nic nie czeka.
    r.peers = fixture.filter { !["invited-in", "unconfirmed", "key-changed"].contains($0.state) }
    let after = await r.read([.multiplayerConfirm, .multiplayerMacsWaitingForYou])
    #expect(after["multiplayer.confirm"] == "none" && after["multiplayer.macs.waiting-for-you"] == "0", "\(after)")
    // Usługa nie oddała par: wartość nieznana, nie `none`.
    r.peers = nil
    let lost = await r.read([.multiplayerConfirm, .multiplayerPeoplePaired])
    #expect(lost["multiplayer.confirm"] == "unknown" && lost["multiplayer.people.paired"] == "unknown", "\(lost)")

    // Bramka inna niż nasłuch (brak adresu, zajęty albo brak portu): strona nie pokazuje par, więc nic nie czeka,
    // a liczby są nieznane, choć usługa oddała pary, które czekają.
    r.peers = fixture
    for gate in ["no-address", "port-busy", "no-port"] {
      r.status = MultiplayerStatus(enabled: true, listening: false, gate: gate)
      let g = await r.read(keys)
      #expect(g["multiplayer.confirm"] == "none" && g["multiplayer.pair"] == "none", "\(gate) \(g)")
      for k in pairKeys { #expect(g[k.rawValue] == "unknown", "\(gate) \(k.rawValue)") }
    }
  }
}
