// Multiplayer z PRAWDZIWĄ usługą agentów: ramki z `MultiplayerController` (sejf na atrapie pęku kluczy, bramka bundla
// przepuszcza) idą rurą stdin do `dockd`, który biegnie drogą produkcyjną klucza (`keyPolicy: "supervisor-only"`
// nie zależy od katalogu). Tylko przy `MO_IT=1` + `MO_NODE` + `MO_DOCKD` (jak T-INT-1); inaczej pominięty.
// Piaskownica: własny `MC_DOCK_DIR` w /private/tmp, porty z 47960–47979 podane wprost, `MC_DOCK_NOTIFY=0`,
// `MC_DOCK_OFFLINE=1`. Żywej usługi (47823–47825), Tailscale ani prawdziwego pęku kluczy nie dotyka. Zatrzymanie po PID.
//
// Trzy dowody niezależne od strażnika wołającego: w `MC_DOCK_DIR/multiplayer` nie ma `identity.json`; port wejścia
// słucha; log usługi niesie `mp.state` z `enabled:true`. Dowód przez trasę ma dwa poprawne warianty: uruchomienie
// przez człowieka = `GET /api/multiplayer/status` 200 z `keyId` klucza z ramki; uruchomienie przez agenta = 403
// `agent-caller` (strażnik sprawdza łańcuch procesów przed wyjątkiem nadzorcy). Test wypisuje, który zaszedł.
import Foundation
import Testing
@testable import MOCore

/// Rura stdin dziecka jako ujście ramek.
final class PipeFrameSink: RemoteFrameSink {
  let handle: FileHandle
  init(_ h: FileHandle) { handle = h }
  func send(_ line: Data) { try? handle.write(contentsOf: line) }
}

@Suite struct MultiplayerDaemonIntegrationTests {
  static var env: [String: String] { ProcessInfo.processInfo.environment }
  static var enabled: Bool {
    env["MO_IT"] == "1" && !(env["MO_NODE"] ?? "").isEmpty && !(env["MO_DOCKD"] ?? "").isEmpty
  }

  @Test(.enabled(if: MultiplayerDaemonIntegrationTests.enabled,
                 "pominięty: ustaw MO_IT=1, MO_NODE=<node> i MO_DOCKD=<dockd.cjs>, żeby sprawdzić ramki z prawdziwą usługą"))
  func ramkiZAplikacjiWlaczajaMultiplayerBezPlikuKlucza() throws {
    let loc = try #require(DaemonLocation.development(env: Self.env))
    let ports = try #require(mpiFreePorts(3, in: 47960...47979), "brak trzech wolnych portów w 47960–47979")
    let (port, remotePort, peerPort) = (ports[0], ports[1], ports[2])
    for p in ports { #expect(!(47823...47825).contains(p)) }

    let dir = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("mo-mpit-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("codex"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Data(#"{"version":1,"bins":{"claude":null}}"#.utf8).write(to: dir.appendingPathComponent("settings.json"))

    let p = Process()
    p.executableURL = URL(fileURLWithPath: loc.node)
    p.arguments = [loc.dockd, "run"]
    p.environment = [
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": dir.path, "MC_DOCK_DIR": dir.path,
      "CODEX_HOME": dir.appendingPathComponent("codex").path, "MC_DOCK_PORT": String(port),
      "MC_DOCK_REMOTE_PORT": String(remotePort), "MC_DOCK_PEER_PORT": String(peerPort),
      "MC_DOCK_SUPERVISOR": "stdin", "MC_DOCK_NOTIFY": "0", "MC_DOCK_OFFLINE": "1", "LANG": "en_US.UTF-8",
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

    let up = waitUntil(20_000) {
      guard let r = mpiHTTP("http://127.0.0.1:\(port)/api/health"), r.status == 200 else { return false }
      return (mpiJSON(r.body)["mode"] as? String) == "daemon"
    }
    try #require(up != nil, "dockd nie odpowiedział na /api/health w 20 s")
    #expect(!mpiCanConnect(peerPort), "wejście Multiplayera otwarte przed ramkami")

    // Aplikacja: sejf na atrapie, przełącznik włączony (gest panelu), bramka bundla przepuszcza.
    let store = FakeSecretStore()
    let vault = MultiplayerVault(store: store)
    let sink = PipeFrameSink(stdin.fileHandleForWriting)
    let c = MultiplayerController(vault: vault, sink: sink, flag: { true }, displayName: { "Studio Mac" },
                                  checkBundle: { $0(.allow) }, panelShipped: true)
    #expect(c.enableFromPanel() == nil)
    let key = try #require(vault.load().keyToSend)
    sink.send(try RemoteFrames.hello(supKey: RemoteFrames.newSupKey()))
    c.helloSent()
    c.setSelf(address: "https://studio-mac.example.ts.net:8443", login: "someone@example.com")

    // Dowód 1: port wejścia słucha.
    #expect(waitUntil(5000) { mpiCanConnect(peerPort) } != nil, "wejście Multiplayera nie słucha po ramkach")
    // Dowód 2: log usługi niesie mp.state z enabled:true.
    let logPath = dir.appendingPathComponent("dockd.log").path
    let logged = waitUntil(5000) {
      let t = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
      return t.split(separator: "\n").contains { $0.contains(" mp.state ") && $0.contains("enabled=true") }
    }
    #expect(logged != nil, "brak mp.state z enabled:true w dockd.log")
    let logText = (try? String(contentsOfFile: logPath, encoding: .utf8)) ?? ""
    #expect(!logText.contains(key.d), "wartość klucza w logu usługi")
    // Dowód 3: brak pliku klucza.
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("multiplayer/identity.json").path),
            "usługa zapisała identity.json mimo klucza z aplikacji")

    // Dowód przez trasę: dwa poprawne warianty.
    let r = try #require(mpiHTTP("http://127.0.0.1:\(port)/api/multiplayer/status", headers: ["X-MC-Dock": "1"], timeout: 10))
    switch r.status {
    case 200:
      print("MultiplayerDaemonIntegrationTests: status = wariant 200 (uruchomienie przez człowieka)")
      let o = mpiJSON(r.body)
      #expect(o["keyId"] as? String == key.keyId, "keyId usługi inny niż klucza z ramki")
      #expect(o["enabled"] as? Bool == true)
    case 403:
      let err = mpiJSON(r.body)["error"] as? String ?? ""
      print("MultiplayerDaemonIntegrationTests: status = wariant 403 \(err) (uruchomienie przez agenta)")
      #expect(err == "agent-caller", "403 z nieoczekiwanym kodem: \(err)")
    default:
      Issue.record("status: nieoczekiwany kod \(r.status)")
    }

    // Wyłączenie gestem zamyka wejście.
    _ = c.disableFromPanel()
    #expect(waitUntil(5000) { !mpiCanConnect(peerPort) } != nil, "wejście otwarte po enabled:false")

    try stdin.fileHandleForWriting.close()
    stdinOpen = false
    let gone = waitUntil(3000) { !p.isRunning }
    #expect(gone != nil, "dockd żyje po zamknięciu rury")
    if gone == nil { kill(pid, SIGKILL); p.waitUntilExit() }
    // Po pełnym przebiegu żaden plik w katalogu usługi nie niesie wartości klucza.
    let all = FileManager.default.enumerator(atPath: dir.path)?.allObjects as? [String] ?? []
    for f in all {
      guard let d = FileManager.default.contents(atPath: dir.appendingPathComponent(f).path) else { continue }
      #expect(!String(decoding: d, as: UTF8.self).contains(key.d), "wartość klucza w pliku \(f)")
    }
  }
}

// MARK: - pomocnicze (przedrostek mpi)

private func mpiCanConnect(_ port: Int) -> Bool {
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

/// `n` wolnych portów z zakresu (nikt na nich nie słucha).
private func mpiFreePorts(_ n: Int, in range: ClosedRange<Int>) -> [Int]? {
  let free = range.filter { !mpiCanConnect($0) }
  return free.count >= n ? Array(free.prefix(n)) : nil
}

private struct MPIResponse { let status: Int; let body: Data }

private func mpiHTTP(_ url: String, headers: [String: String] = [:], timeout: TimeInterval = 2) -> MPIResponse? {
  guard let u = URL(string: url) else { return nil }
  var req = URLRequest(url: u, timeoutInterval: timeout)
  for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
  let cfg = URLSessionConfiguration.ephemeral
  cfg.connectionProxyDictionary = [:]
  let session = URLSession(configuration: cfg)
  defer { session.invalidateAndCancel() }
  let sem = DispatchSemaphore(value: 0)
  final class Box: @unchecked Sendable { var v: MPIResponse? }
  let box = Box()
  session.dataTask(with: req) { data, resp, _ in
    if let h = resp as? HTTPURLResponse { box.v = MPIResponse(status: h.statusCode, body: data ?? Data()) }
    sem.signal()
  }.resume()
  _ = sem.wait(timeout: .now() + timeout + 1)
  return box.v
}

private func mpiJSON(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
