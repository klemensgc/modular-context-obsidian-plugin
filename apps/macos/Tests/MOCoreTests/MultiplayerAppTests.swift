// Multiplayer po stronie aplikacji na atrapach: ramki `multiplayer.key` i `multiplayer.state` (kształt, zgodność
// z usługą), kolejność na rurze po `remote.hello`, sejf w pęku kluczy (atrapa `SecretStore`), bramka klucza z faktów
// o bundlu, tożsamość z `tailscale status --json`, flaga i strażnik środowiska dziecka. Bez sieci, bez usługi, bez
// prawdziwego pęku kluczy.
import CryptoKit
import Foundation
import Testing
@testable import MOCore

/// Atrapa pęku kluczy, która zapisuje każdą operację (także usunięcia).
final class SpySecretStore: SecretStore {
  var items: [String: Data] = [:]
  var locked: Set<String> = []
  var failWrites = false
  var ops: [String] = []

  func read(account: String) -> SecretRead {
    if locked.contains(account) { return .unavailable(-25308) }
    return items[account].map { .found($0) } ?? .missing
  }
  func replace(account: String, label: String, data: Data) -> Bool {
    ops.append("replace:\(account)")
    guard !failWrites else { return false }
    items[account] = data
    return true
  }
  func update(account: String, data: Data) -> Bool {
    ops.append("update:\(account)")
    guard !failWrites, items[account] != nil else { return false }
    items[account] = data
    return true
  }
  func delete(account: String) -> Bool {
    ops.append("delete:\(account)")
    items[account] = nil
    return true
  }
  var writes: [String] { ops.filter { !$0.hasPrefix("read") } }
}

final class FakeBundleChecker {
  var decision: KeyGateDecision = .allow
  var calls = 0
  var deferred: [() -> Void] = []
  var async = false
  func check(_ done: @escaping (KeyGateDecision) -> Void) {
    calls += 1
    let d = decision
    if async { deferred.append { done(d) } } else { done(d) }
  }
}

final class MPHarness {
  let store = SpySecretStore()
  let sink = LinesSink()
  let bundle = FakeBundleChecker()
  var flag = true
  var logs: [String] = []
  var generated = 0
  lazy var vault = MultiplayerVault(store: store, now: { 1_700_000_000_000 },
                                    generate: { [unowned self] in generated += 1; return MultiplayerPrivateJWK.generate() },
                                    log: { [unowned self] in logs.append($0) })
  lazy var c = MultiplayerController(vault: vault, sink: sink, flag: { [unowned self] in flag },
                                     displayName: { "Studio Mac" },
                                     checkBundle: { [unowned self] done in bundle.check(done) },
                                     log: { [unowned self] in logs.append($0) }, panelShipped: true)

  /// Aplikacja po starcie dziecka: `remote.hello` na rurę, potem wywołanie zwrotne.
  func hello() {
    sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
  }
  var states: [[String: Any]] { sink.lines.filter { $0["t"] as? String == "multiplayer.state" } }
  var keys: [[String: Any]] { sink.lines.filter { $0["t"] as? String == "multiplayer.key" } }
  var mpTypes: [String] { sink.types.filter { $0.hasPrefix("multiplayer.") } }
}

/// Wektor zgodności z usługą: `d` = SHA-256 napisu poniżej; `x`, `y` i `keyId` policzone w Node przez `signerFromJwk`
/// i `jwkThumbprint` (`core/packages/daemon/src/multiplayer/signer.ts`), które ten JWK przyjmują.
enum MPVector {
  static let seed = "modularos multiplayer test vector"
  static let x = "qJPFwBlrr4aQHMp-7yX15LKR3J4J5Hkhpy-" + "ok_E2bqY"
  static let y = "xEt4dgL602d4BazgRDJHts7wz9XqgGFSUa6" + "yaOJUzI0"
  static let keyId = "BuforouBOLrjZtJgFoMH0_DuRpvf7szX9C" + "8eP9-YQm8"
  static var key: MultiplayerPrivateJWK {
    MultiplayerPrivateJWK.from(try! P256.Signing.PrivateKey(rawRepresentation: Data(SHA256.hash(data: Data(seed.utf8)))))
  }
}

@Suite struct MultiplayerFramesTests {
  @Test func ramkaStanuMaOsiemKluczyIJawneNulle() throws {
    let d = try MultiplayerFrames.state(n: 3, MultiplayerStateInput(enabled: false, selfAddress: nil, displayName: "Studio Mac", selfLogin: nil))
    #expect(d.last == 0x0A && !d.dropLast().contains(0x0A))
    let o = try #require(try JSONSerialization.jsonObject(with: d) as? [String: Any])
    #expect(Set(o.keys) == ["t", "v", "n", "enabled", "selfAddress", "displayName", "selfLogin", "agentRequests"])
    // Aplikacja pokazuje kartę zgody na prośbę do agenta; to niczego nie włącza (`enabled` zostaje false).
    #expect(o["agentRequests"] as? Bool == true)
    #expect(o["t"] as? String == "multiplayer.state" && o["v"] as? Int == 1 && o["n"] as? Int == 3)
    #expect(o["selfAddress"] is NSNull && o["selfLogin"] is NSNull && o["enabled"] as? Bool == false)
  }

  @Test func ramkaKluczaDokladnieTeKlucze() throws {
    let k = MultiplayerPrivateJWK.generate()
    let o = try #require(try JSONSerialization.jsonObject(with: MultiplayerFrames.key(k)) as? [String: Any])
    #expect(Set(o.keys) == ["t", "v", "jwk"])
    #expect(o["t"] as? String == "multiplayer.key" && o["v"] as? Int == 1)
    let j = try #require(o["jwk"] as? [String: String])
    #expect(Set(j.keys) == ["kty", "crv", "x", "y", "d"])
    #expect(j["kty"] == "EC" && j["crv"] == "P-256")
    for f in ["x", "y", "d"] { #expect(B64URL.decode(j[f]!)?.count == 32) }
  }

  @Test func kluczOZlymKsztalcieNieWychodzi() {
    let k = MultiplayerPrivateJWK.generate(), other = MultiplayerPrivateJWK.generate()
    #expect(throws: RemoteFrameError.self) { try MultiplayerFrames.key(MultiplayerPrivateJWK(x: other.x, y: other.y, d: k.d)) }
    #expect(throws: RemoteFrameError.self) { try MultiplayerFrames.key(MultiplayerPrivateJWK(crv: "P-384", x: k.x, y: k.y, d: k.d)) }
  }

  @Test func wektorZgodnosciZUsluga() throws {
    let k = MPVector.key
    #expect(k.x == MPVector.x && k.y == MPVector.y)
    #expect(k.keyId == MPVector.keyId)
    #expect(k.isValid)
  }

  @Test func adresZPortem8443ILoginWedlugRegulUslugi() {
    #expect(MultiplayerAddress.servePort == 8443)
    #expect(MultiplayerFields.address(dnsName: "Studio-Mac.example.ts.net.") == "https://studio-mac.example.ts.net:8443")
    #expect(MultiplayerFields.address("https://studio-mac.example.ts.net:443") == nil)
    #expect(MultiplayerFields.address("https://studio-mac.example.com:8443") == nil)
    #expect(MultiplayerFields.address("http://127.0.0.1:47960") == nil)
    #expect(MultiplayerFields.address("https://studio-mac.example.ts.net:8443/x") == nil)
    #expect(MultiplayerFields.login("someone@example.com") == "someone@example.com")
    #expect(MultiplayerFields.login("bad login") == nil)
    #expect(MultiplayerFields.login("") == nil)
    #expect(MultiplayerFields.displayName("  Studio\u{202E} Mac\n ") == "Studio Mac")
    #expect(MultiplayerFields.displayName("\u{0007}") == "modularOS")
    #expect(MultiplayerFields.displayName(String(repeating: "a", count: 80)).count == 60)
  }
}

@Suite struct TailscaleIdentityTests {
  static func status(tags: [String]? = nil, userId: Int = 42, users: [String: Any]? = nil) -> Data {
    var me: [String: Any] = ["DNSName": "studio-mac.example.ts.net.", "UserID": userId]
    if let tags { me["Tags"] = tags }
    let u = users ?? ["42": ["ID": 42, "LoginName": "someone@example.com"]]
    return try! JSONSerialization.data(withJSONObject: ["Self": me, "User": u])
  }

  @Test func adresILoginZeStatusu() {
    let id = TailscaleProbe.identity(fromStatusJSON: Self.status())
    #expect(id == TailscaleSelfIdentity(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com"))
  }

  @Test func loginNullDlaTaguIBrakuUzytkownika() {
    #expect(TailscaleProbe.identity(fromStatusJSON: Self.status(tags: ["tag:server"]))?.login == nil)
    #expect(TailscaleProbe.identity(fromStatusJSON: Self.status(userId: 7))?.login == nil)
    #expect(TailscaleProbe.identity(fromStatusJSON: Self.status(users: ["42": ["LoginName": "not a login"]]))?.login == nil)
    #expect(TailscaleProbe.identity(fromStatusJSON: Self.status(tags: []))?.login == "someone@example.com")
    #expect(TailscaleProbe.identity(fromStatusJSON: Data("{}".utf8)) == nil)
  }

  @Test func argumentySondyBezZmian() {
    #expect(TailscaleProbe.args == ["status", "--json"])
  }

  @Test func sondaTozsamosciWolaTylkoStatusJson() {
    final class Runner: TailscaleRunner, @unchecked Sendable {
      var calls: [[String]] = []
      func run(path: String, args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: Data)? {
        calls.append(args)
        return (0, TailscaleIdentityTests.status())
      }
    }
    let r = Runner()
    let p = TailscaleProbe(runner: r, pathEnv: "/opt/ts", baseEnv: [:], isExecutable: { $0 == "/opt/ts/tailscale" })
    #expect(p.detectIdentity()?.login == "someone@example.com")
    #expect(r.calls == [["status", "--json"]])
  }
}

@Suite struct MultiplayerVaultTests {
  @Test func brakObuWpisowNicNiePowstajeBezGestu() {
    let h = MPHarness()
    #expect(h.vault.load() == .empty)
    h.hello()
    h.c.refresh()
    #expect(h.store.writes.isEmpty && h.generated == 0)
    #expect(h.keys.isEmpty)
    #expect(h.states.last?["enabled"] as? Bool == false)
  }

  @Test func pierwszeWlaczenieZapisujeKluczPotemZnacznik() throws {
    let h = MPHarness()
    #expect(h.c.enableFromPanel() == nil)
    #expect(h.store.writes == ["replace:identity-v1", "replace:switch-v1"])
    guard case let .ready(i, s) = h.vault.load() else { Issue.record("nie ready"); return }
    #expect(s.enabled && s.keyId == i.jwk.keyId && h.generated == 1)
  }

  @Test func przelacznikBezKluczaAlboZInnymKeyIdToMissing() throws {
    let h = MPHarness()
    _ = h.vault.enable()
    let sw = try #require(h.store.items["switch-v1"])
    // Klucz usunięty spoza aplikacji.
    h.store.items["identity-v1"] = nil
    #expect(h.vault.load() == .missing)
    // Klucz podmieniony spoza aplikacji (inny keyId niż znacznik).
    let other = MultiplayerIdentityRecord(jwk: .generate(), createdAt: 1)
    h.store.items["identity-v1"] = try JSONEncoder().encode(other)
    h.store.items["switch-v1"] = sw
    #expect(h.vault.load() == .missing)
    h.store.ops = []
    let gen = h.generated
    h.hello()
    #expect(h.keys.isEmpty, "stan missing nie wysyła klucza")
    #expect(h.states.last?["enabled"] as? Bool == false)
    #expect(h.generated == gen && h.store.writes.isEmpty, "stan missing nie generuje klucza")
    #expect(h.c.enableFromPanel() == .needsReset)
    #expect(h.generated == gen && h.store.writes.isEmpty)
  }

  @Test func brakPrzelacznikaToWylaczone() {
    let h = MPHarness()
    let rec = MultiplayerIdentityRecord(jwk: .generate(), createdAt: 1)
    h.store.items["identity-v1"] = try! JSONEncoder().encode(rec)
    #expect(h.vault.load() == .keyOnly(keyId: rec.jwk.keyId))
    h.hello()
    #expect(h.keys.isEmpty && h.states.last?["enabled"] as? Bool == false)
    // Włączenie w panelu używa istniejącego klucza i dopisuje znacznik.
    h.store.ops = []
    #expect(h.c.enableFromPanel() == nil)
    #expect(h.store.writes == ["replace:switch-v1"] && h.generated == 0)
  }

  @Test func wpisNieczytelnyBezRamkiKlucza() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.store.locked = ["identity-v1"]
    #expect(h.vault.load() == .unreadable)
    h.store.ops = []
    h.hello()
    #expect(h.keys.isEmpty && h.states.last?["enabled"] as? Bool == false)
    #expect(h.store.writes.isEmpty && h.generated == 1)
    h.store.locked = []
    h.store.items["switch-v1"] = Data("{".utf8)
    #expect(h.vault.load() == .unreadable)
  }

  @Test func tryAgainIResetNieWolaneSamePrzyStarcieIRestarcie() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.store.items["identity-v1"] = nil                // stan „missing”
    h.store.ops = []
    for _ in 0..<3 { h.hello(); h.c.refresh() }       // start aplikacji i dwa restarty dziecka
    #expect(h.store.writes.isEmpty, "żaden zapis ani usunięcie bez gestu: \(h.store.writes)")
    #expect(h.generated == 1)
    #expect(!h.logs.contains("mp.vault reset"))
  }

  @Test func resetZapisujeObaWpisyOdNowa() {
    let h = MPHarness()
    _ = h.vault.enable()
    guard case let .ready(old, _) = h.vault.load() else { Issue.record("nie ready"); return }
    h.store.ops = []
    #expect(h.c.resetKeyFromPanel() == nil)
    #expect(h.store.writes == ["delete:switch-v1", "delete:identity-v1", "replace:identity-v1", "replace:switch-v1"])
    guard case let .ready(new, s) = h.vault.load() else { Issue.record("nie ready po resecie"); return }
    #expect(new.jwk.keyId != old.jwk.keyId && s.keyId == new.jwk.keyId && s.enabled)
  }

  @Test func nieudanyZapisNowegoKlucza() {
    let h = MPHarness()
    h.store.failWrites = true
    #expect(h.c.enableFromPanel() == .saveFailed)
    #expect(h.vault.load() == .empty)
  }

  @Test func wylaczenieZostawiaKluczIZnacznik() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.store.ops = []
    #expect(h.c.disableFromPanel() == nil)
    #expect(h.store.writes == ["replace:switch-v1"])
    guard case let .ready(_, s) = h.vault.load() else { Issue.record("nie ready"); return }
    #expect(!s.enabled)
  }
}

@Suite struct MultiplayerKeyGateTests {
  @Test func trzyWarunki() {
    #expect(MultiplayerKeyGate.decide(BundleFacts(runningFromAppBundle: true, signature: .signed, satisfiesDesignatedRequirement: true)) == .allow)
    #expect(MultiplayerKeyGate.decide(BundleFacts(runningFromAppBundle: false, signature: .signed, satisfiesDesignatedRequirement: true)) == .deny("not-bundle"))
    #expect(MultiplayerKeyGate.decide(BundleFacts(runningFromAppBundle: true, signature: .adhoc, satisfiesDesignatedRequirement: true)) == .deny("adhoc"))
    #expect(MultiplayerKeyGate.decide(BundleFacts(runningFromAppBundle: true, signature: .unsigned, satisfiesDesignatedRequirement: true)) == .deny("unsigned"))
    #expect(MultiplayerKeyGate.decide(BundleFacts(runningFromAppBundle: true, signature: .signed, satisfiesDesignatedRequirement: false)) == .deny("requirement"))
    #expect(MultiplayerKeyGate.decide(BundleFacts(runningFromAppBundle: true, signature: .signed, satisfiesDesignatedRequirement: nil)) == .deny("requirement"))
  }

  @Test(arguments: [KeyGateDecision.deny("not-bundle"), .deny("adhoc"), .deny("requirement")])
  func odmowaBramkiToBrakRamkiKlucza(_ d: KeyGateDecision) {
    let h = MPHarness()
    _ = h.vault.enable()
    h.bundle.decision = d
    h.hello()
    #expect(h.keys.isEmpty)
    #expect(h.states.count == 1 && h.states[0]["enabled"] as? Bool == false)
    #expect(h.logs.contains { $0.hasPrefix("mp.bundle denied=") })
  }
}

@Suite struct MultiplayerControllerTests {
  @Test func bezFlagiZadnejRamkiMultiplayer() {
    let h = MPHarness()
    h.flag = false
    _ = h.vault.enable()
    h.hello()
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com")
    h.c.refresh()
    #expect(h.mpTypes.isEmpty)
    #expect(h.sink.types == ["remote.hello"])
    #expect(h.bundle.calls == 0, "bez flagi nawet nie sprawdzamy bundla")
  }

  @Test func flagaBezPrzelacznikaTylkoEnabledFalse() {
    let h = MPHarness()
    h.hello()
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com")
    #expect(h.keys.isEmpty)
    #expect(h.states.allSatisfy { $0["enabled"] as? Bool == false })
    #expect(h.states.count == 2)
    #expect(h.bundle.calls == 0)
  }

  @Test func nicPrzedHello() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.c.refresh()
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: nil)
    _ = h.c.disableFromPanel()
    #expect(h.sink.lines.isEmpty)
  }

  @Test func kolejnoscHelloKluczStanIRosnaceN() throws {
    let h = MPHarness()
    _ = h.vault.enable()
    h.hello()
    #expect(h.sink.types == ["remote.hello", "multiplayer.key", "multiplayer.state"])
    #expect(h.states[0]["enabled"] as? Bool == true && h.states[0]["displayName"] as? String == "Studio Mac")
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com")
    h.c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com")   // bez zmiany: bez ramki
    #expect(h.states.count == 2)
    #expect(h.states[1]["selfAddress"] as? String == "https://studio-mac.example.ts.net:8443")
    #expect(h.states[1]["selfLogin"] as? String == "someone@example.com")
    let ns = h.states.compactMap { $0["n"] as? Int }
    #expect(ns == [1, 2])
  }

  @Test func ponowienieKluczaPoRestarcieDziecka() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.hello()
    h.hello()
    #expect(h.sink.types == ["remote.hello", "multiplayer.key", "multiplayer.state",
                             "remote.hello", "multiplayer.key", "multiplayer.state"])
    #expect(h.keys[0]["jwk"] as? [String: String] == h.keys[1]["jwk"] as? [String: String])
    let ns = h.states.compactMap { $0["n"] as? Int }
    #expect(ns == [1, 2], "n rośnie przez całe życie aplikacji, także po restarcie dziecka")
    #expect(h.bundle.calls == 2, "bundel sprawdzany przy każdym starcie dziecka")
  }

  @Test func kluczCzekaNaBramkeAStaryWynikPoRestarcieOdrzucony() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.bundle.async = true
    h.hello()
    #expect(h.mpTypes.isEmpty, "przed wynikiem bramki nic")
    h.hello()                                   // restart dziecka, zanim bramka odpowiedziała
    h.bundle.deferred[0]()                      // wynik dla starego dziecka: pominięty
    #expect(h.mpTypes.isEmpty)
    h.bundle.deferred[1]()
    #expect(h.sink.types == ["remote.hello", "remote.hello", "multiplayer.key", "multiplayer.state"])
  }

  @Test func wlaczenieGestemPoHelloDosylaKluczPrzedStanem() {
    let h = MPHarness()
    h.hello()
    #expect(h.mpTypes == ["multiplayer.state"])
    _ = h.c.enableFromPanel()
    #expect(h.mpTypes == ["multiplayer.state", "multiplayer.key", "multiplayer.state"])
    #expect(h.states.last?["enabled"] as? Bool == true)
    _ = h.c.disableFromPanel()
    _ = h.c.enableFromPanel()
    #expect(h.keys.count == 1, "klucz raz na dziecko")
    #expect(h.states.last?["enabled"] as? Bool == true)
  }

  @Test func nowyKluczPoResecieDopieroDlaNastepnegoDziecka() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.hello()
    _ = h.c.resetKeyFromPanel()
    #expect(h.keys.count == 1)
    #expect(h.states.last?["enabled"] as? Bool == false)
    h.hello()
    #expect(h.keys.count == 2 && h.states.last?["enabled"] as? Bool == true)
  }

  @Test func zdjecieFlagiPoRamkachToJednoEnabledFalse() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.hello()
    h.flag = false
    h.c.refresh()
    h.c.refresh()
    #expect(h.states.count == 2 && h.states[1]["enabled"] as? Bool == false)
  }

  @Test func samaFlagaNieUstawiaEnabled() {
    let m = PamiecFlag()
    let f = Flags(storage: m)
    #expect(f.multiplayer)                                    // dodatek domyślnie włączony
    m.wartosci["experimental.multiplayer"] = "no"
    #expect(!f.multiplayer)
    m.wartosci["experimental.multiplayer"] = "yes"
    #expect(f.multiplayer)
    let h = MPHarness()
    h.flag = f.multiplayer
    h.hello()
    #expect(h.states.count == 1 && h.states[0]["enabled"] as? Bool == false && h.keys.isEmpty)
  }

  @Test func logBezWartosciKlucza() throws {
    let h = MPHarness()
    _ = h.vault.enable()
    h.hello()
    let d = try #require((h.keys.first?["jwk"] as? [String: String])?["d"])
    #expect(!h.logs.joined(separator: "\n").contains(d))
  }

  @Test func remoteControllerWolaOnHelloZarazPoHello() throws {
    let rh = ControllerHarness()
    let h = MPHarness()
    _ = h.vault.enable()
    let c = MultiplayerController(vault: h.vault, sink: rh.sink, flag: { true }, displayName: { "Studio Mac" },
                                  checkBundle: { $0(.allow) }, panelShipped: true)
    rh.c.onHello = { c.helloSent() }
    rh.c.childStarted()
    #expect(rh.sink.types == ["remote.hello", "multiplayer.key", "multiplayer.state", "remote.state"])
  }

  @Test func usluga_bez_remote_nie_dostaje_hello_ani_ramek_multiplayer() {
    let rh = ControllerHarness()
    rh.http.caps = (200, Data(#"{"ok":true}"#.utf8))
    var called = false
    rh.c.onHello = { called = true }
    rh.c.childStarted()
    #expect(!called && rh.sink.types.isEmpty)
  }
}

@Suite struct MultiplayerChildEnvTests {
  @Test func srodowiskoDzieckaBezZmiennychPrzekierowujacych() {
    let login = ["HOME": "/Users/test", "PATH": "/usr/bin:/bin", "NODE_OPTIONS": "--require /tmp/x.js",
                 "MO_NODE": "/tmp/node", "MO_DOCKD": "/tmp/dockd.cjs", "MC_DOCK_DIR": "/tmp/dock",
                 "MC_DOCK_PORT": "47961", "DYLD_INSERT_LIBRARIES": "/tmp/x.dylib", "NODE_PATH": "/tmp"]
    let env = DaemonSupervisor.childEnvironment(loginEnv: login, extraEnv: [:])
    for k in ["NODE_OPTIONS", "MO_NODE", "MO_DOCKD", "MC_DOCK_DIR", "MC_DOCK_PORT", "DYLD_INSERT_LIBRARIES", "NODE_PATH"] {
      #expect(env[k] == nil, "\(k) w środowisku dziecka")
    }
    #expect(env["MC_DOCK_SUPERVISOR"] == "stdin" && env["HOME"] == "/Users/test")
  }

  @Test func wersjaAplikacjiTrafiaDoDemonaZNumeremBudowy() {
    let v = DaemonSupervisor.appVersion(info: ["CFBundleShortVersionString": "1.0.0-beta.5", "CFBundleVersion": "123"])
    #expect(v == "1.0.0-beta.5+123")
    #expect(DaemonSupervisor.appVersion(info: ["CFBundleShortVersionString": "1.0.0-beta.4"]) == "1.0.0-beta.4")
    #expect(DaemonSupervisor.appVersion(info: [:]) == nil)
    #expect(DaemonSupervisor.appVersion(info: ["CFBundleShortVersionString": "1.0 beta", "CFBundleVersion": "1"]) == nil)
    let env = DaemonSupervisor.childEnvironment(loginEnv: ["HOME": "/Users/test", "MC_APP_VERSION": "9.9.9"], extraEnv: [:], appVersion: v)
    #expect(env["MC_APP_VERSION"] == "1.0.0-beta.5+123")
    let none = DaemonSupervisor.childEnvironment(loginEnv: ["HOME": "/Users/test", "MC_APP_VERSION": "9.9.9"], extraEnv: [:])
    #expect(none["MC_APP_VERSION"] == nil, "nie z powłoki logowania")
    let bad = DaemonSupervisor.childEnvironment(loginEnv: ["HOME": "/Users/test"], extraEnv: [:], appVersion: "1.0\nX")
    #expect(bad["MC_APP_VERSION"] == nil)
  }

  @Test func bundelZawszeBierzeWlasnyNodeIDockd() {
    let loc = DaemonLocation.bundle("/Applications/modularOS.app")
    #expect(loc.node == "/Applications/modularOS.app/Contents/Helpers/node")
    #expect(loc.dockd == "/Applications/modularOS.app/Contents/Resources/daemon/dockd.cjs")
  }

  @Test func bezPaneluZgodneWpisyIFlagaDajaTylkoEnabledFalse() throws {
    let h = MPHarness()
    #expect(h.c.enableFromPanel() == nil)
    guard case .ready = h.vault.load() else { Issue.record("nie ready"); return }
    let sink = LinesSink()
    var checks = 0
    let c = MultiplayerController(vault: h.vault, sink: sink, flag: { true }, displayName: { "Studio Mac" },
                                  checkBundle: { checks += 1; $0(.allow) })
    #expect(c.panelShipped == false)
    sink.send(try RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
    c.refresh()
    c.setSelf(address: "100.64.0.1", login: "someone@example.test")
    c.helloSent()
    let keys = sink.lines.filter { $0["t"] as? String == "multiplayer.key" }
    let states = sink.lines.filter { $0["t"] as? String == "multiplayer.state" }
    #expect(keys.isEmpty)
    #expect(!states.isEmpty)
    #expect(states.allSatisfy { $0["enabled"] as? Bool == false })
    #expect(checks == 0)
  }
}

/// Rura z odroczonym wynikiem zapisu: każda linia czeka na `finish`, jak asynchroniczny zapis do stdin dziecka.
final class DeferredLinesSink: RemoteFrameSink {
  let inner = LinesSink()
  var pending: [(type: String, enabled: Bool?, done: (Bool) -> Void)] = []
  func send(_ line: Data) { send(line) { _ in } }
  func send(_ line: Data, completion: @escaping (Bool) -> Void) {
    inner.send(line)
    let o = inner.lines.last ?? [:]
    pending.append((o["t"] as? String ?? "?", o["enabled"] as? Bool, completion))
  }
  /// Kończy najstarszy oczekujący zapis.
  func finish(_ ok: Bool) { let p = pending.removeFirst(); p.done(ok) }
  func finishAll(_ ok: Bool) { while !pending.isEmpty { finish(ok) } }
}

final class MPDeferredHarness {
  let store = SpySecretStore()
  let sink = DeferredLinesSink()
  lazy var vault = MultiplayerVault(store: store, now: { 1_700_000_000_000 })
  lazy var c = MultiplayerController(vault: vault, sink: sink, flag: { true }, displayName: { "Studio Mac" },
                                     checkBundle: { $0(.allow) }, panelShipped: true)
  func hello() {
    sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    sink.finish(true)
    c.helloSent()
  }
  var states: [[String: Any]] { sink.inner.lines.filter { $0["t"] as? String == "multiplayer.state" } }
  var keys: [[String: Any]] { sink.inner.lines.filter { $0["t"] as? String == "multiplayer.key" } }
}

@Suite struct MultiplayerDurabilityTests {
  @Test func wylaczeniePrzyZablokowanymPekuDzialaOdRazuIPrzetrwaRestart() {
    let h = MPHarness()
    #expect(h.c.enableFromPanel() == nil)
    h.hello()
    #expect(h.states.last?["enabled"] as? Bool == true)
    // Pęk zablokowany: wyłączenie nie może udawać zapisu, ale działa od razu.
    h.store.locked = ["switch-v1"]
    #expect(h.c.disableFromPanel() == .unavailable)
    #expect(h.states.last?["enabled"] as? Bool == false)
    #expect(h.c.status.disablePending && !h.c.status.enabledOnThisMac)
    // Odblokowanie i zwykły odczyt: stan nie wraca do „włączone” bez nowego gestu.
    h.store.locked = []
    h.c.refresh()
    #expect(h.states.last?["enabled"] as? Bool == false)
    // Ponowienie zapisuje `enabled:false`.
    h.c.tryAgain()
    #expect(!h.c.status.disablePending)
    guard case let .ready(_, s) = h.vault.load() else { Issue.record("nie ready"); return }
    #expect(!s.enabled)
    // Ponowne uruchomienie aplikacji: nowy kontroler na tym samym pęku.
    let c2 = MultiplayerController(vault: h.vault, sink: h.sink, flag: { true }, displayName: { "Studio Mac" },
                                   checkBundle: { $0(.allow) }, panelShipped: true)
    c2.helloSent()
    #expect(h.states.last?["enabled"] as? Bool == false)
    #expect(!c2.status.enabledOnThisMac)
  }

  @Test func niezapisaneWylaczeniePrzetrwaRestartBezPonowienia() {
    let h = MPHarness()
    let pamiec = PamiecFlag()
    let c1 = MultiplayerController(vault: h.vault, sink: h.sink, flag: { true }, displayName: { "Studio Mac" },
                                   checkBundle: { $0(.allow) }, panelShipped: true, pendingStore: pamiec)
    #expect(c1.enableFromPanel() == nil)
    h.sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c1.helloSent()
    #expect(h.states.last?["enabled"] as? Bool == true)
    h.store.locked = ["switch-v1"]
    #expect(c1.disableFromPanel() == .unavailable)
    // Restart aplikacji bez ponowienia, pęk dalej zablokowany.
    let c2 = MultiplayerController(vault: h.vault, sink: h.sink, flag: { true }, displayName: { "Studio Mac" },
                                   checkBundle: { $0(.allow) }, panelShipped: true, pendingStore: pamiec)
    #expect(c2.status.disablePending)
    h.store.locked = []
    let keysBefore = h.keys.count
    h.sink.send(try! RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c2.helloSent()
    #expect(h.states.last?["enabled"] as? Bool == false)
    #expect(h.keys.count == keysBefore)
    // Zwykły odczyt po odblokowaniu sam dopisał `enabled:false` do pęku.
    #expect(!c2.status.disablePending)
    guard case let .ready(_, s) = h.vault.load() else { Issue.record("nie ready"); return }
    #expect(!s.enabled)
    // Kolejny restart: nic do ponawiania, nadal wyłączone.
    let c3 = MultiplayerController(vault: h.vault, sink: h.sink, flag: { true }, displayName: { "Studio Mac" },
                                   checkBundle: { $0(.allow) }, panelShipped: true, pendingStore: pamiec)
    #expect(!c3.status.disablePending)
    c3.helloSent()
    #expect(h.states.last?["enabled"] as? Bool == false)
    #expect(h.keys.count == keysBefore)
  }

  @Test func odmowaPoOdblokowaniuZapisujeSieBezTryAgain() {
    let h = MPHarness()
    #expect(h.c.enableFromPanel() == nil)
    h.hello()
    h.store.locked = ["switch-v1"]
    _ = h.c.disableFromPanel()
    h.store.locked = []
    h.c.refresh()
    #expect(!h.c.status.disablePending)
    guard case let .ready(_, s) = h.vault.load() else { Issue.record("nie ready"); return }
    #expect(!s.enabled)
  }

  @Test func wylaczeniePrzyNieczytelnymKluczuToBladNieSukces() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.store.locked = ["identity-v1"]
    #expect(h.vault.disable() == .failure(.unavailable))
  }

  @Test func wylaczeniePrzyBrakujacymKluczuZapisujeWylaczonyZnacznik() {
    let h = MPHarness()
    _ = h.vault.enable()
    h.store.items["identity-v1"] = nil
    #expect(h.vault.load() == .missing)
    #expect(h.c.disableFromPanel() == nil)
    let s = try? JSONDecoder().decode(MultiplayerSwitchRecord.self, from: h.store.items["switch-v1"] ?? Data())
    #expect(s?.enabled == false)
  }

  @Test func nieudanyZapisRamkiStanuNieZostawiaWyslanej() {
    let h = MPDeferredHarness()
    h.hello()
    #expect(h.states.count == 1)
    h.sink.finish(false)
    h.c.refresh()
    #expect(h.states.count == 2, "identyczna ramka po nieudanym zapisie musi wyjść ponownie")
    h.sink.finish(true)
    h.c.refresh()
    #expect(h.states.count == 2)
  }

  @Test func nieudanyZapisRamkiKluczaWysylaKluczPonownie() {
    let h = MPDeferredHarness()
    _ = h.vault.enable()
    h.hello()
    #expect(h.keys.count == 1 && h.states.last?["enabled"] as? Bool == true)
    h.sink.finish(false)          // klucz nie dotarł
    h.sink.finish(true)
    h.c.refresh()
    #expect(h.keys.count == 2)
    h.sink.finishAll(true)
  }

  @Test func restartDzieckaWysylaStanOdNowa() {
    let h = MPDeferredHarness()
    _ = h.vault.enable()
    h.hello()
    h.sink.finishAll(true)
    h.hello()
    h.sink.finishAll(true)
    #expect(h.keys.count == 2 && h.states.count == 2)
    #expect(h.states.last?["enabled"] as? Bool == true)
  }

  @Test func szybkieWlaczIWylaczKonczySieWyslanymWylaczeniem() {
    let h = MPDeferredHarness()
    h.hello()
    h.sink.finishAll(true)
    _ = h.c.enableFromPanel()
    _ = h.c.disableFromPanel()
    #expect(h.states.last?["enabled"] as? Bool == false)
    // Opóźniony wynik starszej ramki „on” (porażka) nie może jej przywrócić ani zgubić „off”.
    let order = h.sink.pending.map { $0.type }
    #expect(order.last == "multiplayer.state")
    let before = h.sink.inner.lines.count
    while !h.sink.pending.isEmpty { h.sink.finish(h.sink.pending.first?.enabled == false) }
    h.c.refresh()
    let after = h.sink.inner.lines.suffix(from: before).filter { $0["t"] as? String == "multiplayer.state" }
    #expect(after.allSatisfy { $0["enabled"] as? Bool == false })
    #expect(h.states.last?["enabled"] as? Bool == false)
  }
}
