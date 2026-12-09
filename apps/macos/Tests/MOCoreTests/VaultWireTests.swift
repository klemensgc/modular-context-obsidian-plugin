// Sejf 2A: pieczęć na wektorach z 1B (`core/packages/daemon/src/mo/testing/seal-vectors.json` — test pada, gdy
// pliku nie ma), ramki `vault.*`, weryfikacja `sync`, kontroler na atrapach nadzorcy i HTTP. Zmyślone dane.
import CryptoKit
import Foundation
import Testing
@testable import MOCore

final class VaultFakeSink: RemoteFrameSink {
  var lines: [[String: Any]] = []
  var raw: [String] = []
  func send(_ line: Data) {
    raw.append(String(decoding: line, as: UTF8.self))
    lines.append((try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:])
  }
  func of(_ t: String) -> [[String: Any]] { lines.filter { $0["t"] as? String == t } }
}

final class VaultFakeHTTP: RemoteHTTPClient {
  var calls: [(path: String, headers: [String: String], done: (Int?, Data) -> Void)] = []
  func get(path: String, headers: [String: String], completion: @escaping (Int?, Data) -> Void) { calls.append((path, headers, completion)) }
}

@Suite struct VaultSealTests {
  struct Vectors: Decodable {
    struct V: Decodable {
      let name: String; let moPrivate: String; let moPublic: String; let appEphemeralPrivate: String; let epk: String
      let nonce: String; let useId: String; let values: [String]; let box: String; let ok: Bool
    }
    let vectors: [V]
  }

  static func vectors() throws -> Vectors {
    var u = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { u.deleteLastPathComponent() }
    let f = u.appendingPathComponent("core/packages/daemon/src/mo/testing/seal-vectors.json")
    return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: f))
  }

  @Test func matchesVectorsBothWays() throws {
    let vs = try Self.vectors()
    #expect(vs.vectors.count >= 4)
    for v in vs.vectors {
      let mo = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: B64URL.decode(v.moPrivate)!)
      #expect(B64URL.encode(mo.publicKey.rawRepresentation) == v.moPublic)
      if v.ok {
        // Swift pieczętuje dokładnie tak jak Node.
        let eph = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: B64URL.decode(v.appEphemeralPrivate)!)
        let s = try VaultSeal.seal(values: v.values, pub: v.moPublic, useId: v.useId, ephemeral: eph, nonce: B64URL.decode(v.nonce)!)
        #expect(s.epk == v.epk, "\(v.name)")
        #expect(s.box == v.box, "\(v.name)")
        #expect(try VaultSeal.open(box: v.box, epk: v.epk, nonce: v.nonce, useId: v.useId, moPrivate: mo) == v.values)
      } else {
        #expect(throws: (any Error).self) { try VaultSeal.open(box: v.box, epk: v.epk, nonce: v.nonce, useId: v.useId, moPrivate: mo) }
      }
    }
  }

  @Test func wrongUseIdFails() throws {
    let mo = Curve25519.KeyAgreement.PrivateKey()
    let s = try VaultSeal.seal(values: ["fake"], pub: B64URL.encode(mo.publicKey.rawRepresentation), useId: "use_0000000000000001")
    #expect(throws: (any Error).self) { try VaultSeal.open(box: s.box, epk: s.epk, nonce: s.nonce, useId: "use_0000000000000002", moPrivate: mo) }
    #expect(throws: VaultSealError.badKey) { try VaultSeal.seal(values: ["x"], pub: "short", useId: "use_0000000000000001") }
  }
}

@Suite struct VaultFramesTests {
  @Test func shapes() throws {
    let rec = VaultFix.record()
    let c = String(decoding: try VaultFrames.catalog(n: 1, items: [rec], truncated: false), as: UTF8.self)
    #expect(c.hasSuffix("\n") && c.contains("\"t\":\"vault.catalog\"") && c.contains("\"v\":1"))
    #expect(!c.contains("agents") && !c.contains("createdAt"))
    let g = VaultGrant(id: VaultID.new("gr"), records: [rec.id], scope: .agent, reveal: false, subject: VaultFix.subject(),
                       project: nil, createdAt: 100, expiresAt: 100 + 86_400, maxUses: nil, uses: 0, bootTime: 1)
    var long = g; long.id = VaultID.new("gr"); long.expiresAt = 100 + 86_401
    let gf = try JSONSerialization.jsonObject(with: try VaultFrames.grants(n: 2, paused: false, grants: [g, long])) as! [String: Any]
    let arr = gf["grants"] as! [[String: Any]]
    #expect(arr.count == 1 && arr[0]["id"] as? String == g.id && gf["state"] as? String == "ready")
    #expect(arr[0]["maxUses"] is NSNull && arr[0]["project"] is NSNull)
    #expect((arr[0]["subject"] as! [String: Any])["cwd"] == nil)   // ścieżki nie idą do usługi
    let d = try JSONSerialization.jsonObject(with: try VaultFrames.decision(requestId: "req_0000000000000001", granted: false, grantId: nil)) as! [String: Any]
    #expect(d["decision"] as? String == "denied" && d["grantId"] == nil)
    let e = try JSONSerialization.jsonObject(with: try VaultFrames.sealedError(useId: "use_0000000000000001", .paused)) as! [String: Any]
    #expect(e["ok"] as? Bool == false && e["error"] as? String == "paused")
  }
}

@Suite struct VaultSyncTests {
  let key = Data(repeating: 7, count: 32)
  func body(_ payload: [String: Any], key: Data? = nil) -> Data {
    let p = String(decoding: try! JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
    return try! JSONSerialization.data(withJSONObject: ["ok": true, "payload": p, "mac": VaultSync.mac(payload: p, key: key ?? self.key)])
  }

  @Test func macThenNonce() {
    let p: [String: Any] = ["v": 1, "nonce": "N1", "seq": 3, "cursor": 1, "need": ["grants"], "requests": [], "uses": []]
    #expect(VaultSync.verify(body(p, key: Data(repeating: 8, count: 32)), key: key, nonce: "N1") == .failure(.badMAC))
    #expect(VaultSync.verify(body(p), key: key, nonce: "N2") == .failure(.badNonce))
    #expect(VaultSync.verify(Data("{}".utf8), key: key, nonce: "N1") == .failure(.badEnvelope))
    let ok = try? VaultSync.verify(body(p), key: key, nonce: "N1").get()
    #expect(ok?.need == ["grants"] && ok?.seq == 3)
  }

  @Test func lenientDecodeAndCleaning() {
    let good: [String: Any] = ["id": "req_00000000000000aa", "createdAt": 1, "expiresAt": 2,
      "subject": ["kind": "agent", "agent": "claude", "pid": 4312, "startedAtEst": 5, "label": "Do\u{202E}cs", "cwd": "/x"],
      "records": ["rec_00000000000000aa"], "names": ["A"], "reveal": false, "uses": NSNull(), "reason": "line1\nline2", "cmd": "gh", "burst": 0]
    var bad = good; bad["id"] = "nope"
    let p: [String: Any] = ["v": 1, "nonce": "N", "seq": 1, "cursor": 0, "need": [], "requests": [good, bad], "uses": [["useId": "x"]],
                            "revokes": [["grantId": "gr_00000000000000aa"]], "cancels": ["req_00000000000000bb"],
                            "events": [["at": 1, "kind": "refused", "why": "peer-unknown"]]]
    let r = try! VaultSync.verify(body(p), key: key, nonce: "N").get()
    #expect(r.requests.count == 1 && r.skipped == 2)
    #expect(r.requests[0].reason == "line1 line2" && r.requests[0].label == "Do cs")
    #expect(r.revokes == ["gr_00000000000000aa"] && r.cancels == ["req_00000000000000bb"] && r.refusals == ["peer-unknown"])
  }
}

@Suite struct VaultControllerTests {
  final class Rig {
    let secrets = FakeSecretStore()
    let sink = VaultFakeSink()
    let http = VaultFakeHTTP()
    let proc = VaultFakeProc()
    var t = VaultFix.t0
    lazy var c = VaultController(secrets: secrets, sink: sink, http: http, proc: proc, now: { [unowned self] in self.t })
    var key: Data { Data(B64URL.decode(sink.of("vault.hello").last!["key"] as! String)!) }

    init() {
      var s = VaultSettings(); s.enabled = true; _ = s.save(secrets)
      proc.starts[4312] = VaultFix.t0 - 100; proc.cwds[4312] = "/tmp/proj"; proc.parents[5000] = 4312
    }

    func respond(_ payload: [String: Any], status: Int = 200) {
      let call = http.calls.removeLast()
      var p = payload; p["v"] = 1; p["nonce"] = call.headers["X-MO-Sync-Nonce"]!
      let s = String(decoding: try! JSONSerialization.data(withJSONObject: p), as: UTF8.self)
      let b = try! JSONSerialization.data(withJSONObject: ["ok": true, "payload": s, "mac": VaultSync.mac(payload: s, key: key)])
      call.done(status, b)
    }

    func request(_ rec: VaultRecord, id: String = "req_00000000000000a1", start: Int64 = VaultFix.t0 - 100, reveal: Bool = false) -> [String: Any] {
      ["id": id, "createdAt": t, "expiresAt": t + 1800,
       "subject": ["kind": "agent", "agent": "claude", "pid": 4312, "startedAtEst": start, "label": "Docs", "cwd": "/tmp/proj"],
       "records": [rec.id], "names": [rec.name], "reveal": reveal, "reason": "push", "cmd": "gh", "burst": 0]
    }

    func click() -> VaultHumanClick { VaultHumanClick.from(sourcePid: 0, isMouseUp: true, shownMs: 0, nowMs: 500)! }
  }

  @Test func humanClickFilter() {
    #expect(VaultHumanClick.from(sourcePid: 0, isMouseUp: true, shownMs: 0, nowMs: 449) == nil)
    #expect(VaultHumanClick.from(sourcePid: 812, isMouseUp: true, shownMs: 0, nowMs: 900) == nil)
    #expect(VaultHumanClick.from(sourcePid: 0, isMouseUp: false, shownMs: 0, nowMs: 900) == nil)
    #expect(VaultHumanClick.from(sourcePid: 0, isMouseUp: true, shownMs: 0, nowMs: 450) != nil)
  }

  @Test func helloCatalogGrantsOnStartAndOn409() {
    let r = Rig()
    _ = r.c.add(VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: ["value": "fake-value-000111"]))
    r.c.childStarted()
    #expect(r.sink.of("vault.hello").count == 1 && r.sink.of("vault.catalog").count == 1 && r.sink.of("vault.grants").count == 1)
    #expect(!r.sink.raw.joined().contains("fake-value-000111"))
    r.c.poll { _ in }
    #expect(r.http.calls.last?.path.hasPrefix("/api/secrets/sync?wait=25") == true)
    r.http.calls.removeLast().done(409, Data())
    #expect(r.sink.of("vault.hello").count == 2)
  }

  @Test func fullFlowAllowUseRevoke() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: ["value": "fake-value-000111"])).get()
    r.c.childStarted()
    r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    #expect(r.c.pending.count == 1 && r.c.pending[0].subject.startedAt == VaultFix.t0 - 100)
    #expect(r.c.pendingSummary.headline == "Claude Code wants GITHUB_TOKEN")
    // Bez dowodu kliknięcia nie ma zgody (typ nie ma publicznego inicjatora).
    let res = r.c.allow(r.c.pending[0].id, ttl: 28_800, scope: .agent, click: r.click())
    let g = try #require(try res?.get())
    #expect(g.ttl == 28_800)
    let gf = r.sink.of("vault.grants").last!
    #expect((gf["grants"] as! [[String: Any]]).count == 1)
    let dec = r.sink.of("vault.decision").last!
    #expect(dec["decision"] as? String == "granted" && dec["grantId"] as? String == g.id)
    // Grant zapisany przed ramką decyzji.
    let gi = r.sink.lines.lastIndex { $0["t"] as? String == "vault.grants" }!, di = r.sink.lines.lastIndex { $0["t"] as? String == "vault.decision" }!
    #expect(gi < di)
    // Użycie: aplikacja pieczętuje, `mo` otwiera.
    let mo = Curve25519.KeyAgreement.PrivateKey()
    r.c.poll { _ in }
    r.respond(["seq": 2, "cursor": 0, "need": [], "requests": [], "uses": [[
      "useId": "use_00000000000000a1", "at": r.t, "grantIds": [g.id], "items": [["record": rec.id, "field": "value"]],
      "pub": B64URL.encode(mo.publicKey.rawRepresentation), "mode": "env", "cmd": "gh", "subjectPid": 4312, "callerPid": 5000]]])
    let s = r.sink.of("vault.sealed").last!
    #expect(s["ok"] as? Bool == true)
    #expect(try VaultSeal.open(box: s["box"] as! String, epk: s["epk"] as! String, nonce: s["nonce"] as! String,
                               useId: "use_00000000000000a1", moPrivate: mo) == ["fake-value-000111"])
    #expect(!r.sink.raw.joined().contains("fake-value-000111"))
    #expect(r.c.journal.entries.contains { $0.event == .use && $0.cmd == "gh" })
    // Ta sama pozycja w następnym `sync` nie jest pieczętowana drugi raz.
    let n = r.sink.of("vault.sealed").count
    r.c.poll { _ in }
    r.respond(["seq": 3, "cursor": 1, "need": [], "requests": [], "uses": [[
      "useId": "use_00000000000000a1", "at": r.t, "grantIds": [g.id], "items": [["record": rec.id, "field": "value"]],
      "pub": B64URL.encode(mo.publicKey.rawRepresentation), "mode": "env", "cmd": "gh", "subjectPid": 4312, "callerPid": 5000]],
      "revokes": [["grantId": g.id]]])
    #expect(r.sink.of("vault.sealed").count == n)
    #expect(r.c.activeCount == 0)
    #expect(r.c.journal.entries.contains { $0.event == .revoked })
    // Dziennik i spis w pęku bez wartości.
    r.c.flush(force: true)
    for (k, v) in r.secrets.items where !k.hasPrefix("rec_") {
      #expect(!String(decoding: v, as: UTF8.self).contains("fake-value-000111"), "\(k)")
    }
  }

  @Test func startMismatchIsDenied() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-a-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec, start: VaultFix.t0 - 50)], "uses": []])
    #expect(r.c.pending.isEmpty)
    #expect(r.sink.of("vault.decision").last?["decision"] as? String == "unverified")   // szlif 6: odmowa automatyczna, nie decyzja właściciela
    #expect(r.c.journal.entries.last?.note == "start-mismatch")
  }

  @Test func revealNeverIsDeniedAndRevealIsOnce() throws {
    let r = Rig()
    let never = try r.c.add(VaultNewRecord(name: "N", kind: .token, values: ["value": "fake-n-123456"], reveal: .never)).get()
    let ask = try r.c.add(VaultNewRecord(name: "P", kind: .token, values: ["value": "fake-p-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(never, reveal: true), r.request(ask, id: "req_00000000000000a2", reveal: true)], "uses": []])
    #expect(r.c.pending.map(\.id) == ["req_00000000000000a2"])
    #expect(r.c.durations(for: r.c.pending[0]) == [300])
    let g = try #require(try r.c.allow("req_00000000000000a2", ttl: 86_400, scope: .project, click: r.click())?.get())
    #expect(g.maxUses == 1 && g.ttl == 300 && g.scope == .agent)
  }

  @Test func needResendsAndUsesWrongGrantRefused() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-a-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    let before = (r.sink.of("vault.catalog").count, r.sink.of("vault.grants").count)
    r.respond(["seq": 1, "cursor": 0, "need": ["catalog", "grants"], "requests": [], "uses": [[
      "useId": "use_00000000000000b1", "at": r.t, "grantIds": ["gr_00000000000000ff"], "items": [["record": rec.id, "field": "value"]],
      "pub": B64URL.encode(Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation), "mode": "env", "subjectPid": 4312, "callerPid": 5000]]])
    #expect(r.sink.of("vault.catalog").count == before.0 + 1 && r.sink.of("vault.grants").count == before.1 + 1)
    #expect(r.sink.of("vault.sealed").last?["error"] as? String == "grant-gone")
  }

  @Test func lockPolicies() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-a-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    _ = r.c.allow("req_00000000000000a1", ttl: 3600, scope: .agent, click: r.click())
    // Domyślnie: blokada ekranu niczego nie zmienia.
    r.c.setScreenLocked(true)
    #expect(r.c.activeCount == 1 && r.sink.of("vault.grants").last?["state"] as? String == "ready")
    r.c.setScreenLocked(false)
    var s = r.c.settings; s.onLock = .pause; r.c.setSettings(s)
    r.c.setScreenLocked(true)
    #expect(r.sink.of("vault.grants").last?["state"] as? String == "paused")
    r.c.setScreenLocked(false)
    s.onLock = .revokeAll; r.c.setSettings(s)
    r.c.setScreenLocked(true)
    #expect(r.c.activeCount == 0)
  }

  @Test func appRestartKeepsGrantsUntilProcessEnds() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-a-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    _ = r.c.allow("req_00000000000000a1", ttl: 3600, scope: .agent, click: r.click())
    let c2 = VaultController(secrets: r.secrets, sink: VaultFakeSink(), http: VaultFakeHTTP(), proc: r.proc, now: { VaultFix.t0 + 10 })
    #expect(c2.activeCount == 1)
    r.proc.starts[4312] = nil
    let c3 = VaultController(secrets: r.secrets, sink: VaultFakeSink(), http: VaultFakeHTTP(), proc: r.proc, now: { VaultFix.t0 + 10 })
    #expect(c3.activeCount == 0)
  }

  /// Główny przełącznik domyślnie wyłączony: bez niego usługa nie dostaje hello, a zgoda jest niemożliwa.
  @Test func disabledByDefaultSendsNothing() throws {
    let secrets = FakeSecretStore(), sink = VaultFakeSink()
    #expect(VaultSettings.load(secrets).enabled == false)
    let c = VaultController(secrets: secrets, sink: sink, http: VaultFakeHTTP(), proc: VaultFakeProc(), now: { VaultFix.t0 })
    c.childStarted()
    #expect(sink.of("vault.hello").isEmpty && !c.wantsPoll)
    var s = c.settings; s.enabled = true; c.setSettings(s)
    #expect(sink.of("vault.hello").count == 1)        // włączenie bez restartu usługi
    s.enabled = false; c.setSettings(s)
    #expect(!c.wantsPoll)
  }

  /// Szlif 4: włącz → wyłącz → włącz bez restartu usługi. Usługa przyjmuje tylko pierwsze hello, więc klucz
  /// zostaje; po wyłączeniu usługa dostaje pusty spis (`mo list` bez nazw), a po ponownym sync się weryfikuje.
  @Test func toggleOffOnKeepsKeyAndSyncVerifies() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: ["value": "fake-value-000111"])).get()
    r.c.childStarted()
    let key1 = r.key
    var s = r.c.settings; s.enabled = false; r.c.setSettings(s)
    #expect(!r.c.wantsPoll)
    let emptied = try #require(r.sink.of("vault.catalog").last)
    #expect((emptied["items"] as? [Any])?.isEmpty == true)
    s.enabled = true; r.c.setSettings(s)
    s.enabled = false; r.c.setSettings(s)
    s.enabled = true; r.c.setSettings(s)
    #expect(r.sink.of("vault.hello").count == 1 && r.key == key1 && r.c.wantsPoll)
    #expect((r.sink.of("vault.catalog").last?["items"] as? [Any])?.count == 1)
    r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    #expect(r.c.pending.count == 1 && r.c.connection == .ready)
  }

  /// Szlif 1 i 2 (spięcie w aplikacji): zmiana stanu wznawia odpytywanie; „Install” wskazuje plik, który
  /// make-app.sh rzeczywiście kopiuje do pakietu.
  @Test func wiringResumesPollAndInstallPointsAtBundledLauncher() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let w = try String(contentsOf: root.appendingPathComponent("Sources/moduleONE/Vault/VaultWiring.swift"), encoding: .utf8)
    let changed = try #require(w.range(of: "private func changed() {"))
    let rest = w[changed.upperBound...]
    let body = rest[..<(rest.range(of: "\n  }")?.lowerBound ?? rest.endIndex)]
    #expect(body.contains("pollLoop()"))
    let v = try String(contentsOf: root.appendingPathComponent("Sources/moduleONE/Vault/VaultSettingsView.swift"), encoding: .utf8)
    #expect(v.contains("launcherInBundle = \"Contents/Resources/vault/mo-launcher.sh\""))
    let m = try String(contentsOf: root.appendingPathComponent("scripts/make-app.sh"), encoding: .utf8)
    #expect(m.contains("\"$R/vault/mo-launcher.sh\""))
  }

  /// Szlif 8: zakres projektu włączony — dzierżawa niesie katalog agenta; zmiana zakresu (w panelu) wymaga
  /// kliknięcia sprzętowego i ponownego uzbrojenia, a zgoda na zakres projektu zawsze Touch ID.
  @Test func projectScopeAllowedWithCwdAndOwnerCheck() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "P", kind: .token, values: ["value": "fake-p-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    #expect(VaultLimits.projectScopeEnabled)
    let req = r.c.pending[0]
    #expect(r.c.settings.ownerCheckRequired(ttl: 900, subject: req.subject, scope: .project))
    #expect(!r.c.settings.ownerCheckRequired(ttl: 900, subject: req.subject, scope: .agent))
    let g = try #require(try r.c.allow(req.id, ttl: 3600, scope: .project, click: r.click())?.get())
    #expect(g.scope == .project && g.project == "/tmp/proj")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let panel = try String(contentsOf: root.appendingPathComponent("Sources/moduleONE/Vault/VaultAskPanel.swift"), encoding: .utf8)
    let clickGuard = try #require(panel.range(of: "let click = VaultHumanClick.from("))
    let scopeCase = try #require(panel.range(of: "case let .scope(sc):"))
    #expect(clickGuard.lowerBound < scopeCase.lowerBound, "zmiana zakresu dopiero po dowodzie kliknięcia")
    #expect(panel[scopeCase.upperBound...].prefix(400).contains("arm()"), "ponowne uzbrojenie po zmianie zakresu")
    #expect(!panel.contains("if case .scope = a { return }"))
  }

  /// Szlif 5: podmiot „człowiek” zawsze z Touch ID i z ostrzeżeniem na karcie.
  @Test func humanSubjectAlwaysOwnerCheck() {
    let human = VaultSubject(kind: .human, agent: nil, pid: 400, startedAt: VaultFix.t0, label: nil, cwd: nil)
    let s = VaultSettings()
    #expect(s.ownerCheckRequired(ttl: 900, subject: human))
    #expect(VaultCopy.humanCheck == "Did you type this yourself? If not, click Deny.")
  }

  /// Szlif 6: odmowa automatyczna (proces zniknął) idzie jako `unverified`, nie `denied`; odmowa właściciela — `denied`.
  @Test func autoRefusalIsUnverifiedNotDenied() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "GITHUB_TOKEN", kind: .token, values: ["value": "fake-value-000111"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.proc.starts[4313] = nil
    var gone = r.request(rec, id: "req_00000000000000a2"); var sub = gone["subject"] as! [String: Any]; sub["pid"] = 4313; gone["subject"] = sub
    let skew = r.request(rec, id: "req_00000000000000a3", start: VaultFix.t0 - 900)
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [gone, skew, r.request(rec)], "uses": []])
    let ds = r.sink.of("vault.decision")
    #expect(ds.count == 2 && ds.allSatisfy { $0["decision"] as? String == "unverified" })
    #expect(r.c.pending.count == 1)
    r.c.deny(r.c.pending[0].id, click: r.click())
    #expect(r.sink.of("vault.decision").last?["decision"] as? String == "denied")
  }

  @Test func importSkipsExisting() throws {
    let r = Rig()
    _ = try r.c.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-a-123456"])).get()
    let res = r.c.addImported([VaultNewRecord(name: "A", kind: .token, values: ["value": "x"], source: .onePassword),
                               VaultNewRecord(name: "B", kind: .apiKey, values: ["value": "y"], source: .onePassword)])
    #expect(res == VaultImportResult(imported: 1, skippedExisting: 1, failed: 0))
    #expect(r.c.journal.entries.last?.event == .imported)
  }

  @Test func deleteRemovesFromGrants() throws {
    let r = Rig()
    let rec = try r.c.add(VaultNewRecord(name: "A", kind: .token, values: ["value": "fake-a-123456"])).get()
    r.c.childStarted(); r.c.poll { _ in }
    r.respond(["seq": 1, "cursor": 0, "need": [], "requests": [r.request(rec)], "uses": []])
    _ = r.c.allow("req_00000000000000a1", ttl: 3600, scope: .agent, click: r.click())
    #expect(r.c.delete(rec.id))
    #expect(r.c.activeCount == 0 && r.secrets.items[rec.id] == nil)
  }

  @Test func copyNeverHoldsNamesForModel() {
    #expect(!VaultCopy.modelLine.contains("GITHUB"))
    #expect(VaultCopy.menuItem(active: 0) == "Secrets…" && VaultCopy.menuItem(active: 2) == "Secrets — 2 active")
    #expect(VaultCopy.duration(900) == "15 min" && VaultCopy.duration(28_800) == "8 h")
  }
}

/// Szlif 3: czas startu i rodzic procesu NALEŻĄCEGO DO ROOTA (launchd, pid 1) — `proc_pidinfo` tu zawodził.
@Suite struct VaultKernelProcTests {
  @Test func rootProcessStartAndChain() throws {
    let k = KernelProcReader()
    let launchd = try #require(k.startTime(pid: 1), "start procesu roota musi być czytelny")
    // Po zimnym rozruchu jądro bywa starsze niż ustawiony zegar: start pid 1 wypada wtedy tuż po epoce,
    // daleko przed czasem rozruchu. Pewne jest tylko, że nie leży po rozruchu.
    #expect(launchd <= k.bootTime() + 120)
    let me = try #require(k.startTime(pid: getpid()))
    #expect(me >= launchd)
    let chain = k.chain(pid: getpid())
    #expect(chain.first == getpid() && chain.count >= 1)
    #expect(k.startTime(pid: 999_999) == nil)
    // Każdy przodek (także należący do roota, np. login albo launchd-owe usługi) ma czytelny start.
    #expect(chain.allSatisfy { k.startTime(pid: $0) != nil })
  }
}
