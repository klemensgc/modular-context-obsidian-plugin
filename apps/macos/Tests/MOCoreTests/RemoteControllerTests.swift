// Spięcie aplikacji z furtką (WP-REMOTE PLAN §5.2, §5.3, §11) na atrapach: nadzorca zbierający linie stdin, klient
// HTTP odpowiadający od ręki, SecretStore w pamięci. Ramki, odpytywanie sync, MAC/nonce, ops→ack, Allow/Deny/Revoke,
// wyłączenie, restart usługi, brak czystego hasła w rekordzie, ramkach i logu.
import CryptoKit
import Foundation
import Testing
@testable import MOCore

final class LinesSink: RemoteFrameSink {
  var lines: [[String: Any]] = []
  var raw: [String] = []
  func send(_ line: Data) {
    raw.append(String(decoding: line, as: UTF8.self))
    lines.append((try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:])
  }
  var types: [String] { lines.map { $0["t"] as? String ?? "?" } }
}

final class FakeRemoteHTTP: RemoteHTTPClient {
  var calls: [(path: String, headers: [String: String])] = []
  var caps: (Int?, Data) = (200, Data(#"{"ok":true,"remote":{"available":true,"enabled":false,"gate":"off","port":null}}"#.utf8))
  /// Odpowiedź sync: (nonce z nagłówka) → ciało.
  var sync: ((String) -> (Int?, Data))?
  func get(path: String, headers: [String: String], completion: @escaping (Int?, Data) -> Void) {
    calls.append((path, headers))
    if path == "/api/capabilities" { completion(caps.0, caps.1); return }
    if path == "/api/remote/sync", let s = sync { let r = s(headers["X-MO-Sync-Nonce"] ?? ""); completion(r.0, r.1); return }
    completion(nil, Data())
  }
  var syncCalls: Int { calls.filter { $0.path == "/api/remote/sync" }.count }
}

final class ControllerHarness {
  let store = FakeSecretStore()
  let sink = LinesSink()
  let http = FakeRemoteHTTP()
  var now: Int64 = paneNow
  var logs: [String] = []
  var scheduled: [() -> Void] = []
  lazy var vault = RemoteVault(store: store, macName: { "Studio Mac" }, now: { [unowned self] in now },
                               log: { [unowned self] in logs.append($0) })
  lazy var c = RemoteController(vault: vault, sink: sink, http: http, now: { [unowned self] in now },
                                after: { [unowned self] _, f in scheduled.append(f) }, log: { [unowned self] in logs.append($0) })

  var lastState: [String: Any]? { sink.lines.last { $0["t"] as? String == "remote.state" } }
  var lastStateBody: [String: Any]? { lastState?["state"] as? [String: Any] }
  var stateNs: [Int] { sink.lines.filter { $0["t"] as? String == "remote.state" }.compactMap { $0["n"] as? Int } }
  var supKey: Data { c.supKey! }

  /// Payload sync podpisany bieżącym `supKey` (albo `key`), z echem nonce (albo `nonce`).
  func respond(pending: [[String: Any]] = [], ops: [[String: Any]] = [], gate: String = "listening",
               key: Data? = nil, nonce: String? = nil, tamper: Bool = false) {
    http.sync = { [unowned self] n in
      let p: [String: Any] = ["v": 1, "nonce": nonce ?? n, "at": now, "status": ["gate": gate, "port": 47824],
                              "pending": pending, "ops": ops]
      let s = String(decoding: try! JSONSerialization.data(withJSONObject: p, options: [.sortedKeys]), as: UTF8.self)
      var mac = RemoteSync.mac(payload: s, supKey: key ?? supKey)
      if tamper { mac = String(mac.reversed()) }
      return (200, try! JSONSerialization.data(withJSONObject: ["ok": true, "payload": s, "mac": mac]))
    }
  }
}

func jwkDict(_ k: RemoteJWK) -> [String: Any] { ["kty": k.kty, "crv": k.crv, "x": k.x, "y": k.y] }

func deviceDict(_ id: String, sign: RemoteJWK, ecdh: RemoteJWK) -> [String: Any] {
  ["id": id, "name": "Test phone", "kind": "iphone", "signPub": jwkDict(sign), "ecdhPub": jwkDict(ecdh),
   "createdAt": paneNow, "approvedVia": "password", "lastSeenAt": paneNow, "seq": 0, "validAfter": paneNow, "revokedAt": NSNull()]
}

func pendingDict(_ id: String, sign: RemoteJWK, ecdh: RemoteJWK, expiresAt: Int64) -> [String: Any] {
  ["id": id, "device": ["id": "dev_00000000000000dd", "name": "iPad", "kind": "ipad", "signPub": jwkDict(sign), "ecdhPub": jwkDict(ecdh)],
   "words": "amber · fox · 42", "via": "passkey", "createdAt": paneNow, "expiresAt": expiresAt]
}

@Suite struct RemoteControllerTests {
  @Test func startUslugiToHelloPotemStateTakzeWylaczony() throws {
    let h = ControllerHarness()
    _ = try h.vault.setOrigin("https://studio-mac.example.ts.net").get()   // rekord istnieje, enabled:false
    h.c.childStarted()
    #expect(h.sink.types == ["remote.hello", "remote.state"])
    #expect((h.sink.lines[0]["supKey"] as? String) == B64URL.encode(h.supKey))
    #expect(h.lastStateBody?["enabled"] as? Bool == false)
    #expect(h.lastStateBody?["macKeys"] == nil)
    // Bez rekordu: state null.
    let g = ControllerHarness()
    g.c.childStarted()
    #expect(g.sink.types == ["remote.hello", "remote.state"])
    #expect(g.lastState?["state"] is NSNull)
  }

  @Test func capabilitiesZPonowieniemIUslugaBezRemote() {
    let h = ControllerHarness()
    h.http.caps = (nil, Data())
    h.c.childStarted()
    #expect(h.sink.lines.isEmpty && h.scheduled.count == 1)
    h.http.caps = (200, Data(#"{"ok":true}"#.utf8))                  // starsza usługa
    h.scheduled.removeFirst()()
    #expect(h.sink.lines.isEmpty)
    #expect(h.c.snapshot.serviceSupportsRemote == false)
    #expect(h.c.setEnabled(true) == nil)
    #expect(h.sink.lines.isEmpty)                                    // nic nie idzie do starej usługi
    h.c.panelOpen = true
    h.c.tick()
    #expect(h.http.syncCalls == 0)
  }

  @Test func zmianaHaslaToNowyStateZWiekszymNIRev() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    let n0 = h.stateNs.last!, rev0 = h.lastStateBody?["rev"] as! Int
    #expect(h.c.setPassword("maple otter quartz river 42") == nil)
    #expect(h.stateNs.last! > n0)
    #expect((h.lastStateBody?["rev"] as! Int) > rev0)
    #expect((h.lastStateBody?["account"] as? [String: Any])?["password"] is [String: Any])
    #expect(h.c.setPassword("short") == .vault)
  }

  @Test func syncDeviceAddIAckIdempotentnie() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    let dev = deviceDict("dev_00000000000000a1", sign: realJWK(), ecdh: realJWK())
    h.respond(ops: [["n": 1, "op": "device.add", "device": dev]])
    let before = h.sink.lines.count
    h.c.tick()
    let get = h.http.calls.last!
    #expect(get.path == "/api/remote/sync" && get.headers["X-MC-Dock"] == "1")
    #expect(B64URL.decode(get.headers["X-MO-Sync-Nonce"]!)?.count == 16)
    #expect(h.vault.load().record?.devices.map(\.id) == ["dev_00000000000000a1"])
    #expect(h.sink.lines.count == before + 1)
    #expect(h.lastStateBody?["ack"] as? Int == 1)
    #expect(h.c.snapshot.status?.gate == "listening")
    // Ten sam sync drugi raz: bez zmian, bez ramki.
    let rev = h.vault.load().record!.rev
    h.c.tick()
    #expect(h.sink.lines.count == before + 1)
    #expect(h.vault.load().record!.rev == rev)
    // Nowy nonce przy każdym odpytaniu.
    let nonces = h.http.calls.filter { $0.path == "/api/remote/sync" }.map { $0.headers["X-MO-Sync-Nonce"]! }
    #expect(Set(nonces).count == nonces.count)
  }

  @Test func zlyMACAlboCudzyNonceAlboObcyKlucz() throws {
    for variant in 0..<3 {
      let h = ControllerHarness()
      h.c.setEnabled(true)
      h.c.childStarted()
      let rec0 = h.vault.load().record!
      let dev = deviceDict("dev_00000000000000a1", sign: realJWK(), ecdh: realJWK())
      switch variant {
      case 0: h.respond(ops: [["n": 1, "op": "device.add", "device": dev]], tamper: true)
      case 1: h.respond(ops: [["n": 1, "op": "device.add", "device": dev]], nonce: RemoteSync.newNonce())
      default: h.respond(ops: [["n": 1, "op": "device.add", "device": dev]], key: Data(repeating: 7, count: 32))
      }
      let n = h.sink.lines.count
      h.c.tick()
      #expect(h.vault.load().record == rec0, "wariant \(variant)")
      #expect(h.c.snapshot.rejectedSyncs == 1)
      #expect(h.sink.lines.count == n)
      #expect(h.logs.contains { $0.hasPrefix("remote.sync.bad-") })
    }
  }

  /// Szlif 5: błąd sync nie jest cichy — klasa błędu w migawce, po 3 kolejnych próbach wiersz Status „Can't confirm”.
  @Test func bladSyncWidocznyWPanelu() throws {
    for (variant, want) in [(0, "http-403"), (1, "http-503"), (2, "bad-mac"), (3, "no-response"), (4, "bad-nonce")] {
      let h = ControllerHarness()
      h.c.setEnabled(true)
      h.c.childStarted()
      let rec0 = h.vault.load().record!
      let dev = deviceDict("dev_00000000000000a1", sign: realJWK(), ecdh: realJWK())
      switch variant {
      case 0: h.http.sync = { _ in (403, Data()) }
      case 1: h.http.sync = { _ in (503, Data()) }
      case 2: h.respond(ops: [["n": 1, "op": "device.add", "device": dev]], tamper: true)
      case 3: h.http.sync = { _ in (nil, Data()) }
      default: h.respond(ops: [["n": 1, "op": "device.add", "device": dev]], nonce: RemoteSync.newNonce())
      }
      for _ in 0..<3 { h.c.tick() }
      #expect(h.c.snapshot.syncError == want, "wariant \(variant)")
      #expect(h.c.snapshot.syncErrorStreak == 3)
      #expect(h.vault.load().record == rec0, "rekord bez zmian: \(want)")
      // Panel z pełnym rekordem (hasło + adres): wiersz Status z klasą błędu.
      let s = h.c.snapshot
      let i = RemotePaneInput(vault: .record(paneRecord()), status: listening(), now: paneNow, timeZone: paneUTC,
                              syncError: s.syncError, syncErrorStreak: s.syncErrorStreak)
      let row = RemotePane.rows(i).first { $0.id == "status" }!
      #expect(shape([row]) == ["status · Status · \(RemotePane.syncErrorNote) · [Can't confirm (\(want))]"])
      #expect(RemotePane.status(i).1 == .bad)
      // Udany sync zeruje błąd.
      h.respond()
      h.c.tick()
      #expect(h.c.snapshot.syncError == nil && h.c.snapshot.syncErrorStreak == 0)
    }
  }

  @Test func allowDenyIWygasniecie() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    var news: [String] = []
    h.c.onNewPending = { news.append($0.id) }
    let (s, e) = (realJWK(), realJWK())
    h.respond(pending: [pendingDict("pend_00000000000000a1", sign: s, ecdh: e, expiresAt: paneNow + 120_000),
                        pendingDict("pend_00000000000000a2", sign: realJWK(), ecdh: realJWK(), expiresAt: paneNow + 120_000)])
    h.c.tick()
    h.c.tick()
    #expect(news == ["pend_00000000000000a1", "pend_00000000000000a2"])          // każde raz
    #expect(h.c.snapshot.pending.count == 2)
    // Allow → urządzenie approvedVia mac w state.
    #expect(h.c.allow("pend_00000000000000a1") == nil)
    let devs = h.lastStateBody?["devices"] as? [[String: Any]]
    #expect(devs?.first?["approvedVia"] as? String == "mac")
    #expect(devs?.first?["id"] as? String == "dev_00000000000000dd")
    // Deny → ramka remote.deny.
    #expect(h.c.deny("pend_00000000000000a2") == nil)
    #expect(h.sink.lines.last?["t"] as? String == "remote.deny")
    #expect(h.sink.lines.last?["pendingId"] as? String == "pend_00000000000000a2")
    #expect(h.c.snapshot.pending.isEmpty)
    #expect(h.c.deny("pend_nieznane") == .unknownPending)
  }

  @Test func allowPoWygasnieciuToOdmowa() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    h.respond(pending: [pendingDict("pend_00000000000000a1", sign: realJWK(), ecdh: realJWK(), expiresAt: paneNow + 5_000)])
    h.c.tick()
    let n = h.sink.lines.count
    h.now = paneNow + 6_000
    #expect(h.c.allow("pend_00000000000000a1") == .vault)
    #expect(h.vault.load().record?.devices.isEmpty == true)
    #expect(h.sink.lines.count == n)
  }

  @Test func allowZKluczemSpozaKrzywej() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    h.respond(pending: [pendingDict("pend_00000000000000a1", sign: remoteJWK(1), ecdh: realJWK(), expiresAt: paneNow + 60_000)])
    h.c.tick()
    #expect(h.c.allow("pend_00000000000000a1") == .badKey)
    #expect(h.vault.load().record?.devices.isEmpty == true)
    #expect(RemoteController.onCurve(realJWK()))
    #expect(!RemoteController.onCurve(remoteJWK(1)))
  }

  @Test func revokeWylaczeniePonowneWlaczenie() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    h.respond(ops: [["n": 1, "op": "device.add", "device": deviceDict("dev_00000000000000a1", sign: realJWK(), ecdh: realJWK())]])
    h.c.tick()
    h.now += 1000
    #expect(h.c.revoke("dev_00000000000000a1") == nil)
    let d = (h.lastStateBody?["devices"] as? [[String: Any]])?.first
    #expect(d?["revokedAt"] as? Int == Int(h.now))
    let key1 = h.lastStateBody?["sessionKey"] as? String
    #expect(h.c.setEnabled(false) == nil)
    #expect(h.lastStateBody?["enabled"] as? Bool == false)
    #expect(h.c.setEnabled(true) == nil)
    #expect(h.lastStateBody?["enabled"] as? Bool == true)
    #expect(h.lastStateBody?["sessionKey"] as? String != key1)
  }

  @Test func restartUslugiToNowySupKeyIHelloState() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    let k1 = h.supKey
    h.c.childStarted()
    #expect(h.supKey != k1)
    #expect(h.sink.types == ["remote.hello", "remote.state", "remote.hello", "remote.state"])
    #expect((h.sink.lines[2]["supKey"] as? String) == B64URL.encode(h.supKey))
    #expect(h.stateNs == h.stateNs.sorted() && Set(h.stateNs).count == 2)
    // Odpowiedź podpisana starym kluczem = odrzucona.
    h.respond(ops: [["n": 1, "op": "auth.lock", "at": paneNow]], key: k1)
    h.c.tick()
    #expect(h.c.snapshot.rejectedSyncs == 1 && h.vault.load().record?.account.lock == nil)
  }

  @Test func bezOdpytywaniaGdyWylaczoneIPanelZamkniety() throws {
    let h = ControllerHarness()
    h.c.childStarted()
    h.respond()
    h.c.tick()
    #expect(h.http.syncCalls == 0 && !h.c.shouldPoll)
    h.c.panelOpen = true
    h.c.tick()
    #expect(h.http.syncCalls == 1)
    h.c.panelOpen = false
    h.c.setEnabled(true)
    h.c.tick()
    #expect(h.http.syncCalls == 2)
    h.c.setEnabled(false)
    h.c.tick()
    #expect(h.http.syncCalls == 2)
  }

  @Test func resetToStateNull() throws {
    let h = ControllerHarness()
    h.c.setEnabled(true)
    h.c.childStarted()
    #expect(h.c.reset())
    #expect(h.lastState?["state"] is NSNull)
    #expect(h.vault.load() == .none)
  }

  @Test func czysteHasloNigdzie() throws {
    let h = ControllerHarness()
    let pw = "velvet harbor pine 73"
    h.c.setEnabled(true)
    h.c.childStarted()
    #expect(h.c.setPassword(pw) == nil)
    _ = h.c.setOrigin("https://studio-mac.example.ts.net")
    h.respond(ops: [["n": 1, "op": "auth.lock", "at": paneNow]])
    h.c.tick()
    #expect(h.c.unlock() == nil)
    let everything = h.sink.raw.joined() + h.logs.joined()
      + h.store.items.values.map { String(decoding: $0, as: UTF8.self) }.joined()
    for part in [pw, "velvet", "harbor pine"] { #expect(!everything.contains(part)) }
    #expect(h.vault.load().record?.account.password != nil)
  }
}

/// Start aplikacji bez monitu pęku kluczy: kontroler nie czyta rekordu przy tworzeniu, a bez dodatku Phone magazyn
/// nie dotyka pęku wcale (rekord zostaje nietknięty i wraca po włączeniu).
@Suite struct RemoteControllerStartTests {
  @Test func poInitZeroOdczytowPeku() throws {
    let h = ControllerHarness()
    _ = try h.vault.setOrigin("https://studio-mac.example.ts.net").get()
    h.store.reads = 0
    _ = h.c
    #expect(h.store.reads == 0)
    #expect(h.c.snapshot.vault == .none)
    // pierwszy odczyt dopiero przy ramce stanu po starcie usługi
    h.c.childStarted()
    #expect(h.store.reads > 0)
    #expect(h.lastStateBody?["enabled"] as? Bool == false)
  }

  @Test func bezDodatkuPhoneMagazynNieCzytaPeku() throws {
    let inner = FakeSecretStore()
    var on = true
    let gated = GatedSecretStore(inner, isOn: { on })
    let vault = RemoteVault(store: gated, macName: { "Studio Mac" }, now: { paneNow })
    _ = try vault.enable().get()                                       // rekord zapisany przy włączonym dodatku
    let saved = inner.items
    on = false
    inner.reads = 0
    let sink = LinesSink(), http = FakeRemoteHTTP()
    let c = RemoteController(vault: vault, sink: sink, http: http, now: { paneNow }, after: { _, f in f() })
    c.childStarted()
    c.tick()
    #expect(inner.reads == 0)
    #expect(sink.types == ["remote.hello", "remote.state"])            // rura dla Multiplayera i telemetrii zostaje
    #expect(sink.lines.last?["state"] is NSNull)                       // zdalny dostęp wyłączony
    #expect(!c.shouldPoll && http.syncCalls == 0)
    #expect(c.setEnabled(true) == .vault && inner.items == saved)      // zapis bez dodatku nie dotyka pęku
    #expect(!gated.delete(account: "x") && inner.items == saved)
    // po ponownym włączeniu rekord jest na miejscu
    on = true
    c.reload()
    #expect(c.snapshot.vault.enabled && inner.reads > 0)
  }
}
