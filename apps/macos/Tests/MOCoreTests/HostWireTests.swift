// HostWireTests (D3 v2 §4.7, §14.2; K0-04, K0-04a, K0-04b; WP2-09): ramki NDJSON hosta `moduleone` bez gniazd —
// `hello` (pola, `instanceId` `^[a-z0-9]{1,16}$`), `facts` z pustą listą, `cmd op:"osa"` w granicach (≤ 64 argv,
// ≤ 64 KiB, ≤ 10 000 ms) i poza nimi w kolejności `osaArgsProblem` z `host-wire.ts`, `resume`/`attach` →
// `HostOpenResult 404`, nieznane `op` → `unsupported`, dekoder linii z limitem `HOST_LINE_MAX_BYTES` (przepełnienie =
// rozłączenie po stronie klienta, `HostLinkClientTests`). Stałe porównane z `core/packages/shared/src/dock/
// host-protocol.ts` i `daemon/src/host-socket.ts`, gdy repo `core` leży obok (inaczej test pominięty z komunikatem).
import Foundation
import Testing
@testable import MOCore

/// Linia (bez `\n`) jako słownik JSON.
func jsonObject(_ line: Data) -> [String: Any]? {
  var d = line
  if d.last == 0x0A { d.removeLast() }
  return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
}

func jsonLine(_ obj: [String: Any]) -> String {
  String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
}

private func osaCmd(_ argv: Any?, _ timeoutMs: Any?, reqId: String = "1") -> DaemonFrame? {
  var args: [String: Any] = [:]
  if let argv { args["argv"] = argv }
  if let timeoutMs { args["timeoutMs"] = timeoutMs }
  return HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": reqId, "op": "osa", "args": args]))
}

private func problem(_ argv: Any?, _ timeoutMs: Any? = 3000) -> OsaArgsProblem? {
  HostWire.osaArgsProblem(argv: argv, timeoutMs: timeoutMs)
}

/// `core` obok `ekranik` (workspace moduleone); nil, gdy go nie ma.
private let coreRoot: URL? = {
  let u = URL(fileURLWithPath: #filePath)                         // …/ekranik/Tests/MOCoreTests/HostWireTests.swift
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("core")
  return FileManager.default.fileExists(atPath: u.appendingPathComponent("packages/shared/src/dock/host-protocol.ts").path)
    ? u : nil
}()

/// `ekranik/` (do strażników struktury).
private let ekranikRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()

@Suite struct HostWireTests {
  // MARK: hello, facts, identyfikatory, token

  @Test func helloMaDokladniePolaHostHelloFrame() throws {
    let id = "ab12cd34ef56gh78"
    let o = try #require(jsonObject(HostWire.helloLine(token: "f00d" + String(repeating: "a", count: 60), instanceId: id, pid: 4242)))
    #expect(Set(o.keys) == ["t", "protocol", "token", "hostId", "app", "pid", "vaultPath", "instanceId"])
    #expect(o["t"] as? String == "hello")
    #expect((o["protocol"] as? NSNumber)?.intValue == 1)
    #expect(o["token"] as? String == "f00d" + String(repeating: "a", count: 60))
    #expect(o["hostId"] as? String == "moduleone-ab12cd34ef56gh78")
    #expect(o["app"] as? String == "moduleone")
    #expect((o["pid"] as? NSNumber)?.int32Value == 4242)
    #expect(o["vaultPath"] is NSNull)
    #expect(o["instanceId"] as? String == id)
    // Jedna linia NDJSON: dokładnie jeden `\n`, na końcu.
    let line = HostWire.helloLine(token: "t\nx", instanceId: id, pid: 2)
    #expect(line.last == 0x0A && line.filter { $0 == 0x0A }.count == 1)
  }

  @Test func hostIdPasujeDoHOST_ID_RE() {
    let hostId = HostWire.hostId(instanceId: HostWire.newInstanceId())
    // HOST_ID_RE = ^[\w:.-]{1,128}$ (host-socket.ts).
    #expect(hostId.utf8.count <= 128)
    #expect(hostId.utf8.allSatisfy { b in
      (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || [0x5F, 0x3A, 0x2E, 0x2D].contains(b)
    })
    #expect(hostId.hasPrefix("moduleone-"))
  }

  @Test func instanceIdSzesnascieZnakowAZ09ILosowy() {
    var seen = Set<String>()
    for _ in 0..<200 {
      let id = HostWire.newInstanceId()
      #expect(id.utf8.count == 16)
      #expect(HostWire.isValidInstanceId(id))
      seen.insert(id)
    }
    #expect(seen.count == 200)
    for ok in ["a", "0", "abcdefghijklmnop", "0123456789abcdef"] { #expect(HostWire.isValidInstanceId(ok)) }
    for bad in ["", "abcdefghijklmnopq", "ABC", "ab-c", "ab_c", "abc\n", "ąbc", " abc"] {
      #expect(!HostWire.isValidInstanceId(bad), "\(bad.debugDescription)")
    }
  }

  @Test func tokenZPlikuPrzycietyJakTrim() {
    #expect(HostWire.token(fromFile: Data("abc123".utf8)) == "abc123")
    #expect(HostWire.token(fromFile: Data("  abc123\n".utf8)) == "abc123")
    #expect(HostWire.token(fromFile: Data()) == nil)
    #expect(HostWire.token(fromFile: Data("\n \t".utf8)) == nil)
    #expect(HostWire.token(fromFile: Data([0xFF, 0xFE])) == nil)                       // nie UTF-8
    #expect(HostWire.token(fromFile: Data(repeating: 0x61, count: 4096)) != nil)
    #expect(HostWire.token(fromFile: Data(repeating: 0x61, count: 4097)) == nil)
  }

  @Test func factsZPustaLista() throws {
    let o = try #require(jsonObject(HostWire.factsLine(seq: 7)))
    #expect(Set(o.keys) == ["t", "seq", "terminals"])
    #expect(o["t"] as? String == "facts")
    #expect((o["seq"] as? NSNumber)?.intValue == 7)
    #expect((o["terminals"] as? [Any])?.isEmpty == true)
    #expect(String(decoding: HostWire.factsLine(seq: 1), as: UTF8.self) == #"{"seq":1,"t":"facts","terminals":[]}"# + "\n")
  }

  // MARK: walidacja osa (osaArgsProblem z host-wire.ts)

  @Test func osaWGranicach() {
    #expect(problem(["-e", "return 1"]) == nil)
    #expect(problem(["-e", "a", "-e", "b", "--", "x", "y"]) == nil)
    #expect(problem(["-e", "a", "--"]) == nil)                                         // `--` bez danych
    #expect(problem(["-e", "a", "--", "-e", "--"]) == nil)                             // dane mogą wyglądać jak opcje
    // Dokładnie 64 elementy: 31 par -e, `--`, jedna dana.
    let at64 = Array(repeating: ["-e", "x"], count: 31).flatMap { $0 } + ["--", "d"]
    #expect(at64.count == 64 && problem(at64) == nil)
    // Dokładnie 64 KiB UTF-8 („ą” = 2 B).
    let bytes = 64 * 1024 - 2 - 2
    #expect(problem(["-e", String(repeating: "ą", count: bytes / 2), "--"]) == nil)
    #expect(problem(["-e", "a"], 1) == nil)
    #expect(problem(["-e", "a"], 10_000) == nil)
    #expect(problem(["-e", "a"], 5000.0) == nil)                                       // 5000.0 w JSON = liczba całkowita
  }

  @Test func osaPozaGranicamiWKolejnosciTS() {
    // count: 65 elementów (nawet bez kształtu -e — count przed kształtem, jak w TS).
    let at65 = Array(repeating: ["-e", "x"], count: 32).flatMap { $0 } + ["--"]
    #expect(at65.count == 65 && problem(at65) == .count)
    #expect(problem(Array(repeating: "zly", count: 65)) == .count)
    // bytes: 64 KiB + 1 (łącznie, z „-e”), przed kształtem i limitem czasu.
    #expect(problem(["-e", String(repeating: "a", count: 64 * 1024 - 2 + 1)]) == .bytes)
    #expect(problem(["-e", String(repeating: "ą", count: 32 * 1024)], "zły") == .bytes)
    #expect(problem([String(repeating: "a", count: 64 * 1024 + 1)]) == .bytes)
    // shape: typy elementów i NUL — przed count.
    #expect(problem(nil) == .shape)
    #expect(problem("-e x") == .shape)
    #expect(problem(["-e", 1]) == .shape)
    #expect(problem(["-e", true]) == .shape)
    #expect(problem(["-e", NSNull()]) == .shape)
    #expect(problem(["-e", "a\u{0}b"]) == .shape)
    #expect(problem(Array(repeating: 1, count: 65)) == .shape)
    // shape: kształt osaArgs.
    #expect(problem([String]()) == .shape)                                             // pusta tablica
    #expect(problem(["--", "x"]) == .shape)                                            // bez -e
    #expect(problem(["-e"]) == .shape)                                                 // -e bez linii
    #expect(problem(["/tmp/skrypt.scpt"]) == .shape)                                   // plik skryptu
    #expect(problem(["-l", "JavaScript", "-e", "1"]) == .shape)                        // -l
    #expect(problem(["-e", "a", "x"]) == .shape)                                       // po parach nie `--`
    #expect(problem(["-e", "a", "-e"]) == .shape)                                      // niedokończona para
    #expect(problem(["-e", "a", "-s", "o"]) == .shape)
    // timeout: po kształcie.
    #expect(problem(["-e", "a"], nil) == .timeout)
    #expect(problem(["-e", "a"], 0) == .timeout)
    #expect(problem(["-e", "a"], -1) == .timeout)
    #expect(problem(["-e", "a"], 10_001) == .timeout)
    #expect(problem(["-e", "a"], 1.5) == .timeout)
    #expect(problem(["-e", "a"], "3000") == .timeout)
    #expect(problem(["-e", "a"], true) == .timeout)
    #expect(problem(["-e", "a"], Double.infinity) == .timeout)
    #expect(problem(["x"], 0) == .shape)                                               // kształt przed limitem czasu
    // Wersja typowana.
    #expect(HostWire.osaArgsProblem(OsaRequest(argv: ["-e", "a"], timeoutMs: 10_001)) == .timeout)
    #expect(HostWire.osaArgsProblem(OsaRequest(argv: ["-e", "a", "--", "d"], timeoutMs: 5000)) == nil)
  }

  // MARK: ramki demona

  @Test func cmdOsaZJSON() throws {
    let f = osaCmd(["-e", "tell app \"Terminal\" to activate", "--", "a b", "zażółć"], 5000, reqId: "17")
    #expect(f == .cmd(reqId: "17", command: .osa(OsaRequest(argv: ["-e", "tell app \"Terminal\" to activate", "--", "a b", "zażółć"],
                                                             timeoutMs: 5000))))
    // Granice prosto z JSON.
    let at64 = Array(repeating: ["-e", "x"], count: 31).flatMap { $0 } + ["--", "d"]
    #expect(osaCmd(at64, 10_000) == .cmd(reqId: "1", command: .osa(OsaRequest(argv: at64, timeoutMs: 10_000))))
    #expect(osaCmd(at64 + ["e"], 10_000) == .cmd(reqId: "1", command: .badOsa(.count)))
    #expect(osaCmd(["-e", String(repeating: "a", count: 64 * 1024)], 3000) == .cmd(reqId: "1", command: .badOsa(.bytes)))
    #expect(osaCmd(["-e", "a"], 10_001) == .cmd(reqId: "1", command: .badOsa(.timeout)))
    #expect(osaCmd(["-e", "a"], nil) == .cmd(reqId: "1", command: .badOsa(.timeout)))
    #expect(osaCmd(nil, 3000) == .cmd(reqId: "1", command: .badOsa(.shape)))
    // args nie-obiekt → kształt.
    #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": "2", "op": "osa", "args": ["-e", "a"]]))
            == .cmd(reqId: "2", command: .badOsa(.shape)))
    #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": "2", "op": "osa"])) == .cmd(reqId: "2", command: .badOsa(.shape)))
    // Kształt dosłownie z demona (`packOsaArgs` w host-osa.ts: jeden -e z liniami złączonymi `\n`, potem `--` i dane).
    let packed = HostWire.parseDaemonFrame(#"{"t":"cmd","reqId":"9","op":"osa","args":{"argv":["-e","on run argv\nreturn 1\nend run","--","t1"],"timeoutMs":3000}}"#)
    #expect(packed == .cmd(reqId: "9", command: .osa(OsaRequest(argv: ["-e", "on run argv\nreturn 1\nend run", "--", "t1"], timeoutMs: 3000))))
  }

  @Test func resumeAttachINieznaneOp() {
    for op in ["resume", "attach"] {
      #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": "3", "op": op, "args": ["sessionId": "s", "cwd": "/x"]]))
              == .cmd(reqId: "3", command: .openTerminal))
      #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": "3", "op": op])) == .cmd(reqId: "3", command: .openTerminal))
    }
    // Operacje terminali (demon ich do moduleone nie trasuje) i nieznane → unsupported.
    for op in ["lines", "type", "submit", "release", "cancel", "focus", "bogus", "", "OSA"] {
      #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": "4", "op": op, "args": [String: Any]()]))
              == .cmd(reqId: "4", command: .unsupported), "\(op)")
    }
  }

  @Test func ramkiDemonaIZleRamki() {
    #expect(HostWire.parseDaemonFrame(#"{"t":"welcome","protocol":1,"daemonInstanceId":"abc","httpPort":47823}"#)
            == .welcome(protocolVersion: 1, daemonInstanceId: "abc", httpPort: 47823))
    #expect(HostWire.parseDaemonFrame(#"{"t":"welcome","protocol":2,"daemonInstanceId":"abc","httpPort":1}"#)
            == .welcome(protocolVersion: 2, daemonInstanceId: "abc", httpPort: 1))
    #expect(HostWire.parseDaemonFrame(#"{"t":"error","code":"token"}"#) == .error(code: "token"))
    // Ignorowane (nil): zły JSON, nie obiekt, nieznany `t`, brakujące albo złe pola.
    for bad in ["", "{", "[]", "1", "\"x\"", "null", #"{"t":"facts","seq":1,"terminals":[]}"#, #"{"t":"hello"}"#,
                #"{"t":"welcome","protocol":"1","daemonInstanceId":"a","httpPort":1}"#,
                #"{"t":"welcome","protocol":true,"daemonInstanceId":"a","httpPort":1}"#,
                #"{"t":"welcome","protocol":1,"httpPort":1}"#,
                #"{"t":"welcome","protocol":1,"daemonInstanceId":"a"}"#,
                #"{"t":"error"}"#, #"{"t":"error","code":1}"#,
                #"{"t":"cmd","op":"osa","args":{}}"#, #"{"t":"cmd","reqId":5,"op":"resume"}"#,
                #"{"t":"cmd","reqId":"","op":"resume"}"#, #"{"t":"cmd","reqId":"1"}"#, #"{"t":"cmd","reqId":"1","op":7}"#,
                #"{"t":1}"#, #"{"T":"welcome"}"#] {
      #expect(HostWire.parseDaemonFrame(bad) == nil, "\(bad)")
    }
    // reqId: 128 B przyjęty, 129 B — ramka ignorowana (nie ma czego odesłać).
    #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": String(repeating: "7", count: 128), "op": "resume"]))
            == .cmd(reqId: String(repeating: "7", count: 128), command: .openTerminal))
    #expect(HostWire.parseDaemonFrame(jsonLine(["t": "cmd", "reqId": String(repeating: "7", count: 129), "op": "resume"])) == nil)
  }

  // MARK: odpowiedzi

  @Test func odpowiedziNatychmiastowe() throws {
    #expect(HostWire.immediateReply(reqId: "1", command: .osa(OsaRequest(argv: ["-e", "a"], timeoutMs: 1))) == nil)
    let openLine = try #require(HostWire.immediateReply(reqId: "5", command: .openTerminal))
    let open = try #require(jsonObject(openLine))
    #expect(open["t"] as? String == "result" && open["reqId"] as? String == "5")
    #expect((open["ok"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } == true)
    let v = try #require(open["value"] as? [String: Any])
    #expect(Set(v.keys) == ["ok", "status", "error"])
    #expect((v["ok"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } == true)
    #expect((v["status"] as? NSNumber)?.intValue == 404)
    #expect(v["error"] as? String == "no terminal view")
    let unLine = try #require(HostWire.immediateReply(reqId: "6", command: .unsupported))
    let un = try #require(jsonObject(unLine))
    #expect(Set(un.keys) == ["t", "reqId", "ok", "error"])
    #expect((un["ok"] as? NSNumber)?.boolValue == false && un["error"] as? String == "unsupported")
    for p in OsaArgsProblem.allCases {
      let bLine = try #require(HostWire.immediateReply(reqId: "7", command: .badOsa(p)))
      let b = try #require(jsonObject(bLine))
      #expect((b["ok"] as? NSNumber)?.boolValue == false && b["error"] as? String == "bad-args:\(p.rawValue)")
    }
  }

  @Test func wynikOsaKsztaltHostCmdValue() throws {
    let o = try #require(jsonObject(HostWire.osaResultLine(reqId: "11", outcome: OsaOutcome(stdout: "ok1\n", stderr: "", code: 0, killed: false))))
    #expect(Set(o.keys) == ["t", "reqId", "ok", "value"])
    #expect((o["ok"] as? NSNumber)?.boolValue == true && o["reqId"] as? String == "11")
    let v = try #require(o["value"] as? [String: Any])
    #expect(Set(v.keys) == ["stdout", "stderr", "code", "killed"])
    #expect(v["stdout"] as? String == "ok1\n" && v["stderr"] as? String == "")
    #expect((v["code"] as? NSNumber)?.intValue == 0)
    #expect((v["killed"] as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } == true)
    // Sygnał: code = null, killed = true.
    let k = try #require(jsonObject(HostWire.osaResultLine(reqId: "12", outcome: OsaOutcome(stdout: "", stderr: "x", code: nil, killed: true))))
    let kv = try #require(k["value"] as? [String: Any])
    #expect(kv["code"] is NSNull)
    #expect((kv["killed"] as? NSNumber)?.boolValue == true)
    // Kod -1743 z błędem TCC w stderr przechodzi bez zmian (klasyfikacja po stronie demona, `classifyOsa`).
    let tcc = try #require(jsonObject(HostWire.osaResultLine(reqId: "13", outcome: OsaOutcome(stdout: "", stderr: "execution error: Not authorized to send Apple events to Terminal. (-1743)\n", code: 1, killed: false))))
    #expect(((tcc["value"] as? [String: Any])?["stderr"] as? String)?.hasSuffix("(-1743)\n") == true)
  }

  @Test func wynikPonadLimitLiniiToTooBig() throws {
    // stdout ~1 MiB po kodowaniu > HOST_LINE_MAX_BYTES (demon rozłączyłby `line-too-long`) → ok:false "too-big".
    let big = OsaOutcome(stdout: String(repeating: "x", count: HostProtocol.lineMaxBytes), stderr: "", code: 0, killed: false)
    let line = HostWire.osaResultLine(reqId: "21", outcome: big)
    let o = try #require(jsonObject(line))
    #expect((o["ok"] as? NSNumber)?.boolValue == false && o["error"] as? String == "too-big" && o["reqId"] as? String == "21")
    // Znaki sterujące rosną 6× w JSON (\u0001): 200 KiB surowych → > 1 MiB.
    let ctl = OsaOutcome(stdout: String(repeating: "\u{1}", count: 200 * 1024), stderr: "", code: 0, killed: false)
    #expect(jsonObject(HostWire.osaResultLine(reqId: "22", outcome: ctl))?["error"] as? String == "too-big")
    // Tuż pod limitem — normalny wynik.
    let fits = OsaOutcome(stdout: String(repeating: "x", count: HostProtocol.lineMaxBytes - 200), stderr: "", code: 0, killed: false)
    let fl = HostWire.osaResultLine(reqId: "23", outcome: fits)
    #expect(fl.count - 1 <= HostProtocol.lineMaxBytes)
    #expect((jsonObject(fl)?["ok"] as? NSNumber)?.boolValue == true)
  }

  // MARK: dekoder NDJSON

  @Test func dekoderLiniiKawalkiIPustelinie() {
    var d = NDJSONLineDecoder(maxBytes: 64)
    #expect(d.push(Data("{\"a\":1}\n{\"b\"".utf8)) == ["{\"a\":1}"])
    #expect(d.push(Data(":2}\n\n   \n\t\n".utf8)) == ["{\"b\":2}"])
    #expect(d.push(Data("x".utf8)).isEmpty)
    #expect(d.push(Data("y\nz\n".utf8)) == ["xy", "z"])
    #expect(!d.overflowed)
    // Znak UTF-8 rozcięty między kawałkami.
    let zolw = Array("żółw\n".utf8)
    var u = NDJSONLineDecoder(maxBytes: 64)
    #expect(u.push(Data(zolw[0..<1])).isEmpty)
    #expect(u.push(Data(zolw[1..<4])).isEmpty)
    #expect(u.push(Data(zolw[4...])) == ["żółw"])
    // Kawałek z przesuniętym startIndex (wycinek Data).
    let whole = Data("__a\nb\n".utf8)
    var s = NDJSONLineDecoder()
    #expect(s.push(whole[2...]) == ["a", "b"])
  }

  @Test func dekoderLimitLinii() {
    // Dokładnie limit (bez `\n`) — przyjęta; limit + 1 — przepełnienie.
    var a = NDJSONLineDecoder(maxBytes: 8)
    #expect(a.push(Data("12345678\n".utf8)) == ["12345678"])
    #expect(!a.overflowed)
    var b = NDJSONLineDecoder(maxBytes: 8)
    #expect(b.push(Data("123456789\n".utf8)).isEmpty)
    #expect(b.overflowed)
    #expect(b.push(Data("ok\n".utf8)).isEmpty)                                         // po przepełnieniu nic
    // Linie przed przepełnieniem w tym samym kawałku zostają oddane.
    var c = NDJSONLineDecoder(maxBytes: 8)
    #expect(c.push(Data("ok\n123456789\nnie\n".utf8)) == ["ok"])
    #expect(c.overflowed)
    // Niedokończona reszta ponad limit (bez `\n`) też przepełnia; złożona z kawałków.
    var e = NDJSONLineDecoder(maxBytes: 8)
    #expect(e.push(Data("12345".utf8)).isEmpty && !e.overflowed)
    #expect(e.push(Data("678".utf8)).isEmpty && !e.overflowed)
    #expect(e.push(Data("9".utf8)).isEmpty && e.overflowed)
    // Domyślny limit = HOST_LINE_MAX_BYTES.
    #expect(NDJSONLineDecoder().maxBytes == 1024 * 1024)
    var big = NDJSONLineDecoder()
    #expect(big.push(Data(repeating: 0x61, count: 1024 * 1024)).isEmpty && !big.overflowed)
    #expect(big.push(Data([0x61])).isEmpty && big.overflowed)
  }

  // MARK: zgodność z core i strażniki

  @Test(.enabled(if: coreRoot != nil, "brak ../core/packages/shared/src/dock/host-protocol.ts — stałe protokołu niesprawdzone"))
  func staleZgodneZCore() throws {
    let root = try #require(coreRoot)
    let proto = try String(contentsOf: root.appendingPathComponent("packages/shared/src/dock/host-protocol.ts"), encoding: .utf8)
    #expect(proto.contains("export const HOST_PROTOCOL = \(HostProtocol.version);"))
    #expect(proto.contains("export const HOST_LINE_MAX_BYTES = 1024 * 1024;") && HostProtocol.lineMaxBytes == 1024 * 1024)
    #expect(proto.contains("welcomeMs: \(HostProtocol.welcomeMs),"))
    #expect(proto.contains("heartbeatMs: \(HostProtocol.heartbeatMs),"))
    #expect(proto.contains("idleMs: \(HostProtocol.idleMs),"))
    #expect(proto.contains("export const HOST_OSA_LIMITS = { maxArgs: \(HostProtocol.osaMaxArgs), maxBytes: 64 * 1024, maxTimeoutMs: 10_000 } as const;"))
    #expect(HostProtocol.osaMaxBytes == 64 * 1024 && HostProtocol.osaMaxTimeoutMs == 10_000)
    #expect(proto.contains(#"app: "obsidian" | "app" | "moduleone";"#))
    #expect(proto.contains("osa: { argv: string[]; timeoutMs: number };"))
    #expect(proto.contains("osa: { stdout: string; stderr: string; code: number | null; killed: boolean };"))
    #expect(proto.contains(#"| { ok: false; status: 404 | 409 | 500; error: string };"#))
    let sock = try String(contentsOf: root.appendingPathComponent("packages/daemon/src/host-socket.ts"), encoding: .utf8)
    #expect(sock.contains(#"const INSTANCE_RE = /^[a-z0-9]{1,16}$/;"#))
    #expect(sock.contains(#"const HOST_ID_RE = /^[\w:.-]{1,128}$/;"#))
    #expect(sock.contains(#"["obsidian", "app", "moduleone"]"#))
    // Kolejność sprawdzeń osaArgsProblem (shape typów → count → bytes → kształt -e → timeout).
    let wire = try String(contentsOf: root.appendingPathComponent("packages/daemon/src/host-wire.ts"), encoding: .utf8)
    let order = ["return \"shape\";", "return \"count\";", "return \"bytes\";", "if (i === 0 || (i < argv.length && argv[i] !== \"--\")) return \"shape\";", "return \"timeout\";"]
    let idx = order.map { wire.range(of: $0)?.lowerBound }
    #expect(idx.allSatisfy { $0 != nil })
    #expect(zip(idx, idx.dropFirst()).allSatisfy { a, b in a! < b! })
  }

  @Test func atrapaOsascriptTylkoWTestach() throws {
    // `MO_OSASCRIPT` (T-INT-5) nigdy w kodzie aplikacji; wykonawca w aplikacji to wyłącznie /usr/bin/osascript.
    let sources = ekranikRoot.appendingPathComponent("Sources")
    let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" })
    #expect(files.count > 10)
    var executors: [String] = []
    for f in files {
      let text = try String(contentsOf: f, encoding: .utf8)
      #expect(!text.contains("MO_OSASCRIPT"), "\(f.lastPathComponent)")
      for line in text.split(separator: "\n") where line.contains("ProcessOsaExecutor(") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        executors.append(f.lastPathComponent + ": " + line.trimmingCharacters(in: .whitespaces))
      }
    }
    #expect(executors == [#"HostLink.swift: private let executor = ProcessOsaExecutor(executable: HostLink.osascriptPath)"#])
    let hostLink = try String(contentsOf: sources.appendingPathComponent("moduleONE/HostLink/HostLink.swift"), encoding: .utf8)
    #expect(hostLink.contains(#"static let osascriptPath = "/usr/bin/osascript""#))
  }
}
