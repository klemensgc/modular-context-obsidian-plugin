// Zgodność kodera Swift z PRAWDZIWĄ usługą agentów (WP-REMOTE, PLAN §15.1 E18, pakiet 4B). Uruchamia zbudowany bundel
// `dockd.cjs` w piaskownicy (/private/tmp, porty 47980–47994, MC_DOCK_SUPERVISOR=stdin, MC_DOCK_NOTIFY=0,
// MC_DOCK_OFFLINE=1) i gra aplikację: ramki z `RemoteFrames` z rekordu `RemoteVault` (atrapa pęku kluczy).
//
// Działa tylko, gdy ustawione MO_TEST_DOCKD_BUNDLE (ścieżka do dockd.cjs) i MO_TEST_NODE (ścieżka do node); inaczej
// test jest pominięty z komunikatem. Żywej usługi (47823), Tailscale ani portu poza pętlą zwrotną nie dotyka.
//
// Sprawdza: (1) przed ramkami port furtki zamknięty; (2) po hello+state `GET /r/api/hello` (Host localhost:<port>)
// ma methods.password == true i mac.name z rekordu; (3) logowanie hasłem z kluczem P-256 z CryptoKit (dowód wg PLAN §6)
// daje żeton `mo1.…`; (4) `GET /api/remote/sync`: 200 z MAC sprawdzonym przez `RemoteSync` (uruchomienie przez
// człowieka) ALBO 403 agent-caller / peer-unknown (uruchomienie przez agenta — wymagana własność strażnika);
// (5) state z enabled:false zamyka port; (6) koniec rury kończy usługę ≤ 2 s. Zatrzymanie po PID, katalog usuwany.
import CryptoKit
import Foundation
import Testing
@testable import MOCore

@Suite struct RemoteBundleContractTests {
  static var env: [String: String] { ProcessInfo.processInfo.environment }
  static var enabled: Bool {
    !(env["MO_TEST_DOCKD_BUNDLE"] ?? "").isEmpty && !(env["MO_TEST_NODE"] ?? "").isEmpty
  }

  @Test(.enabled(if: RemoteBundleContractTests.enabled,
                 "pominięty: ustaw MO_TEST_DOCKD_BUNDLE=<dockd.cjs> i MO_TEST_NODE=<node>, żeby sprawdzić zgodność z prawdziwą usługą"))
  func koderSwiftOtwieraIZamykaPrawdziwaFurtke() throws {
    let bundle = try #require(Self.env["MO_TEST_DOCKD_BUNDLE"])
    let node = try #require(Self.env["MO_TEST_NODE"])
    #expect(FileManager.default.isExecutableFile(atPath: node), "MO_TEST_NODE nie jest plikiem wykonywalnym")
    #expect(FileManager.default.fileExists(atPath: bundle), "MO_TEST_DOCKD_BUNDLE nie istnieje")

    // Porty z puli pakietu 4B (47980–47994): pierwsza wolna para.
    let (port, gate) = try #require(rbcFreePair(in: 47980...47994), "brak wolnej pary portów w 47980–47994")
    #expect(port != 47823 && gate != 47823 && gate != 47824)

    // Piaskownica w /private/tmp.
    let dir = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("mo-rbc-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("codex"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(#"{"version":1,"bins":{"claude":null}}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))

    let p = Process()
    p.executableURL = URL(fileURLWithPath: node)
    p.arguments = [bundle, "run"]
    p.environment = [
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": dir.path, "MC_DOCK_DIR": dir.path,
      "CODEX_HOME": dir.appendingPathComponent("codex").path, "MC_DOCK_PORT": String(port),
      "MC_DOCK_REMOTE_PORT": String(gate), "MC_DOCK_SUPERVISOR": "stdin", "MC_DOCK_NOTIFY": "0",
      "MC_DOCK_OFFLINE": "1", "LANG": "en_US.UTF-8",
    ]
    let stdin = Pipe()
    p.standardInput = stdin
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    let pid = p.processIdentifier
    var stdinOpen = true
    defer {
      if stdinOpen { try? stdin.fileHandleForWriting.close() }
      if waitUntil(3000, { !p.isRunning }) == nil { kill(pid, SIGKILL); p.waitUntilExit() }
    }

    // Usługa wstała (tylko GET, tylko port piaskownicy).
    let up = waitUntil(20_000) {
      guard let r = rbcHTTP("http://127.0.0.1:\(port)/api/health"), r.status == 200 else { return false }
      return (rbcJSON(r.body)["mode"] as? String) == "daemon"
    }
    try #require(up != nil, "dockd nie odpowiedział na /api/health w 20 s")

    // (1) Bez ramek nadzorcy furtki nie ma.
    #expect(!rbcCanConnect(gate), "port furtki \(gate) przyjmuje połączenia przed ramkami")

    // Rekord z prawdziwego sejfu (atrapa pęku kluczy), hasło testowe, origin http://localhost:<port furtki>.
    let password = "plain test words 4821"
    let store = FakeSecretStore()
    let vault = RemoteVault(store: store, macName: { "Studio Mac" })
    _ = vault.enable()
    _ = vault.setPassword(password)
    _ = vault.setOrigin("http://localhost:\(gate)")
    let rec = try #require(vault.load().record)
    #expect(rec.enabled && rec.account.password != nil && rec.origin == "http://localhost:\(gate)")

    let supKey = RemoteFrames.newSupKey()
    let w = stdin.fileHandleForWriting
    try w.write(contentsOf: try RemoteFrames.hello(supKey: supKey))
    try w.write(contentsOf: try RemoteFrames.state(n: 1, state: rec.state))

    // (2) hello przez furtkę.
    let origin = "http://localhost:\(gate)"
    var hello: [String: Any] = [:]
    let opened = waitUntil(5000) {
      guard let r = rbcHTTP("\(origin)/r/api/hello"), r.status == 200 else { return false }
      hello = rbcJSON(r.body)
      return true
    }
    try #require(opened != nil, "furtka nie otworzyła się po hello+state (ramki ze Swifta odrzucone?)")
    let methods = hello["methods"] as? [String: Any] ?? [:]
    let mac = hello["mac"] as? [String: Any] ?? [:]
    #expect(methods["password"] as? Bool == true)
    #expect(methods["passkey"] as? Bool == false)
    #expect(mac["name"] as? String == rec.mac.name)
    #expect(mac["id"] as? String == rec.mac.id)
    let helloText = String(decoding: try JSONSerialization.data(withJSONObject: hello), as: UTF8.self)
    #expect(!helloText.contains(rec.sessionKey) && !helloText.contains(rec.account.password!.hash))
    let nonce = try #require(hello["nonce"] as? String)

    // (3) Logowanie hasłem z kluczem P-256 z CryptoKit; dowód = podpis P1363 napisu enroll (PLAN §6).
    let sign = P256.Signing.PrivateKey()
    let ecdh = P256.KeyAgreement.PrivateKey()
    let raw = sign.publicKey.rawRepresentation // x ‖ y, 64 B
    let x = B64URL.encode(raw.prefix(32)), y = B64URL.encode(raw.suffix(32))
    let xyHash = B64URL.encode(Data(SHA256.hash(data: raw)))
    let proofText = "mo-remote-enroll-v1\n\(rec.mac.id)\n\(nonce)\n\(xyHash)"
    let proof = B64URL.encode(try sign.signature(for: Data(proofText.utf8)).rawRepresentation)
    let ecdhPub = RemoteJWK(publicKey: ecdh.publicKey)
    let login: [String: Any] = [
      "nonce": nonce, "password": password, "proof": proof,
      "device": ["name": "Test phone", "kind": "iphone",
                 "signPub": ["kty": "EC", "crv": "P-256", "x": x, "y": y],
                 "ecdhPub": ["kty": "EC", "crv": "P-256", "x": ecdhPub.x, "y": ecdhPub.y]],
    ]
    let lr = try #require(rbcHTTP("\(origin)/r/api/login/password", method: "POST",
                                  headers: ["Origin": origin, "Content-Type": "application/json"],
                                  body: try JSONSerialization.data(withJSONObject: login), timeout: 10))
    let lj = rbcJSON(lr.body)
    #expect(lr.status == 200, "logowanie: \(lr.status) \(lj["error"] ?? "")")
    let token = ((lj["session"] as? [String: Any])?["token"] as? String) ?? ""
    #expect(token.range(of: #"^mo1\.dev_[0-9a-f]{16}\.\d+\.\d+\.[A-Za-z0-9_-]{16}\.[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil,
            "żeton nie w formacie mo1.…")
    let devId = (lj["device"] as? [String: Any])?["id"] as? String

    // (4) Kanał nadzorcy: dwa poprawne wyniki zależnie od tego, kto uruchomił test.
    let syncNonce = RemoteSync.newNonce()
    let sr = try #require(rbcHTTP("http://127.0.0.1:\(port)/api/remote/sync",
                                  headers: ["X-MC-Dock": "1", "X-MO-Sync-Nonce": syncNonce], timeout: 10))
    switch sr.status {
    case 200:
      switch RemoteSync.verify(sr.body, supKey: supKey, nonce: syncNonce) {
      case let .success(pl):
        print("RemoteBundleContractTests: sync = wariant 200 + MAC (uruchomienie przez człowieka)")
        #expect(pl.ops.contains { if case let .deviceAdd(_, d) = $0 { return d.id == devId }; return false },
                "sync bez device.add dla zalogowanego urządzenia")
      case let .failure(e):
        Issue.record("sync 200, ale RemoteSync odrzucił odpowiedź: \(e.rawValue)")
      }
    case 403:
      let err = rbcJSON(sr.body)["error"] as? String ?? ""
      print("RemoteBundleContractTests: sync = wariant 403 \(err) (uruchomienie przez agenta — strażnik odmawia)")
      #expect(err == "agent-caller" || err == "peer-unknown", "sync 403 z nieoczekiwanym kodem: \(err)")
    default:
      Issue.record("sync: nieoczekiwany status \(sr.status)")
    }

    // (5) Wyłączenie ramką ze Swifta zamyka port furtki.
    _ = vault.disable()
    let off = try #require(vault.load().record)
    #expect(!off.enabled)
    try w.write(contentsOf: try RemoteFrames.state(n: 2, state: off.state))
    #expect(waitUntil(2000) { !rbcCanConnect(gate) } != nil, "port furtki otwarty > 2 s po enabled:false")

    // (6) Koniec rury = koniec usługi ≤ 2 s.
    try w.close()
    stdinOpen = false
    let gone = waitUntil(2000) { !p.isRunning }
    #expect(gone != nil, "dockd żyje > 2 s po zamknięciu rury")
    if gone == nil { kill(pid, SIGKILL); p.waitUntilExit() }
    #expect(!rbcCanConnect(port) && !rbcCanConnect(gate))
  }
}

// MARK: - pomocnicze (przedrostek rbc, żeby nie zderzyć się z pomocnikami innych plików)

private func rbcCanConnect(_ port: Int) -> Bool {
  let fd = socket(AF_INET, SOCK_STREAM, 0)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  var addr = sockaddr_in()
  addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = in_port_t(UInt16(port).bigEndian)
  addr.sin_addr.s_addr = inet_addr("127.0.0.1")
  return withUnsafePointer(to: &addr) { p in
    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
  }
}

/// Pierwsza para kolejnych wolnych portów z zakresu (nikt nie słucha na żadnym z nich).
private func rbcFreePair(in range: ClosedRange<Int>) -> (Int, Int)? {
  var p = range.lowerBound
  while p + 1 <= range.upperBound {
    if !rbcCanConnect(p) && !rbcCanConnect(p + 1) { return (p, p + 1) }
    p += 2
  }
  return nil
}

private struct RBCResponse { let status: Int; let body: Data }

private func rbcHTTP(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                     timeout: TimeInterval = 2) -> RBCResponse? {
  guard let u = URL(string: url) else { return nil }
  var req = URLRequest(url: u, timeoutInterval: timeout)
  req.httpMethod = method
  for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
  req.httpBody = body
  let cfg = URLSessionConfiguration.ephemeral
  cfg.connectionProxyDictionary = [:]
  cfg.httpShouldUsePipelining = false
  let session = URLSession(configuration: cfg)
  defer { session.invalidateAndCancel() }
  let sem = DispatchSemaphore(value: 0)
  final class Box: @unchecked Sendable { var v: RBCResponse? }
  let box = Box()
  session.dataTask(with: req) { data, resp, _ in
    if let h = resp as? HTTPURLResponse { box.v = RBCResponse(status: h.statusCode, body: data ?? Data()) }
    sem.signal()
  }.resume()
  _ = sem.wait(timeout: .now() + timeout + 1)
  return box.v
}

private func rbcJSON(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
