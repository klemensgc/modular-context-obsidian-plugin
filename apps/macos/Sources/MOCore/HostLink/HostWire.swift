// HostWire (D3 v2 §4.7, K0-04, K0-04a, K0-04b; WP2-09): ramki NDJSON gniazda `<dir>/host.sock` po stronie hosta
// `moduleone` — lustro `core/packages/shared/src/dock/host-protocol.ts` (typy i stałe) i `daemon/src/host-wire.ts`
// (dekoder linii z limitem, `parseDaemonFrame`, `osaArgsProblem`). Czysta logika bez gniazd i procesów: klient
// (`HostLinkClient`) i testy (`HostWireTests`) składają z tego hello, `facts`, wyniki poleceń i walidację `osa`.
//
// moduleONE nie ma terminali (fakty zawsze puste, `facts` = sygnał życia) i przyjmuje od demona tylko trzy rodzaje
// poleceń (D3 §4.7 pkt 3, K0-04b):
//   - `{t:"cmd", reqId, op:"osa", args:{argv, timeoutMs}}` → po walidacji (≤ 64 elementy, ≤ 64 KiB UTF-8, kształt
//     `osaArgs`: pary `-e <linia>`, potem opcjonalnie `--` i dane; `timeoutMs` całkowite 1…10 000) wykonanie
//     `/usr/bin/osascript` i `{t:"result", reqId, ok:true, value:{stdout, stderr, code, killed}}`;
//   - `resume` / `attach` → `{ok:true, value:{ok:false, status:404, error:"no terminal view"}}` (`HostOpenResult`), żeby
//     demon poszedł ścieżką „nowe okno Terminal.app”, czyli przez `osa`;
//   - `keys.use` (GLOS) → wywołanie z kluczem z pęku kluczy wykonane przez aplikację w imieniu superagenta, bez
//     klucza w ramce ani w odpowiedzi; kontrakt i odmowy w `Keys/KeysUse.swift`, złe argumenty → `bad-args:<powód>`;
//   - `app.read`, `app.do`, `app.show`, `app.log` (polecenie `modularos`) → argumenty idą bez zmian do wykonawcy
//     aplikacji (`AppOpsHandling`), który czyta je przez `AppOpsWire` i sam liczy klasę zmiany;
//   - każde inne `op` → `{ok:false, error:"unsupported"}`.
// Odmowy z walidacji (`bad-args:<powód>`), przepełnienie (`busy`), błąd uruchomienia (`spawn-failed`) i wynik
// ponad limit linii (`too-big`) jadą jako `ok:false` — demon (`hosts.ts`, `handleResult`) traktuje je jak wyjątek
// hosta: wynik `null` → `spawnError NO_HOST`, nigdy zmyślony kod wyjścia.
//
// Różnice wobec `host-wire.ts` (świadome): `parseDaemonFrame` w TS ignoruje polecenie o nieznanym `op` albo z
// argumentami `osa` poza limitami (demon czekałby wtedy 6 s na limit RPC); host odpowiada od razu `ok:false`. `reqId`
// musi mieć 1…128 bajtów UTF-8 (demon nadaje kolejne liczby), inaczej ramka jest ignorowana, bo nie ma czego odesłać.
import Foundation

/// Stałe protokołu `host.sock` (`host-protocol.ts`: `HOST_PROTOCOL`, `HOST_LINE_MAX_BYTES`, `HOST_TIMING`,
/// `HOST_OSA_LIMITS`; `host-socket.ts`: `INSTANCE_RE`, `HOST_ID_RE`).
public enum HostProtocol {
  /// Wersja protokołu gniazda (`HOST_PROTOCOL`).
  public static let version = 1
  /// Limit jednej linii NDJSON w bajtach, bez `\n` (`HOST_LINE_MAX_BYTES`), w obie strony.
  public static let lineMaxBytes = 1024 * 1024
  /// Rodzaj hosta w `hello` (K0-04a).
  public static let app = "moduleone"
  /// `HOST_TIMING.welcomeMs` — klient czeka tyle na `welcome` po wysłaniu `hello`.
  public static let welcomeMs = 3000
  /// `HOST_TIMING.heartbeatMs` — `facts` co tyle (demon rozłącza po `idleMs` ciszy).
  public static let heartbeatMs = 5000
  /// `HOST_TIMING.idleMs` po stronie demona.
  public static let idleMs = 15000
  /// `HOST_OSA_LIMITS`: liczba elementów argv, łączny rozmiar argv (UTF-8), limit czasu `osascript`.
  public static let osaMaxArgs = 64
  public static let osaMaxBytes = 64 * 1024
  public static let osaMaxTimeoutMs = 10_000
  /// `reqId` dłuższy niż tyle bajtów UTF-8 = ramka ignorowana.
  public static let reqIdMaxBytes = 128
  /// Treść `HostOpenResult` dla `resume`/`attach` (D3 §4.7).
  public static let openTerminalError = "no terminal view"
  /// Rozmiar pliku `host.token` ponad to = brak tokenu (demon pisze 64 znaki hex).
  public static let tokenMaxBytes = 4096
}

/// Powód odrzucenia argumentów `osa` — te same klasy i ta sama kolejność sprawdzeń co `osaArgsProblem` w
/// `host-wire.ts`: `shape` (argv nie jest tablicą napisów bez NUL albo nie ma kształtu `osaArgs`), `count` (> 64),
/// `bytes` (> 64 KiB UTF-8), `timeout` (`timeoutMs` nie jest liczbą całkowitą 1…10 000).
public enum OsaArgsProblem: String, Equatable, Sendable, CaseIterable {
  case shape, count, bytes, timeout
}

/// Zwalidowane polecenie `osa`: argv dokładnie od demona i limit czasu.
public struct OsaRequest: Equatable, Sendable {
  public let argv: [String]
  public let timeoutMs: Int

  public init(argv: [String], timeoutMs: Int) {
    self.argv = argv
    self.timeoutMs = timeoutMs
  }
}

/// Wynik `osascript` (kształt `HostCmdValue.osa`): `code == nil` = zakończenie sygnałem; `killed` = przekroczony limit
/// czasu albo wyjścia (SIGKILL od hosta) lub SIGKILL z zewnątrz (jak `killed || signal === "SIGKILL"` w demonie).
public struct OsaOutcome: Equatable, Sendable {
  public var stdout: String
  public var stderr: String
  public var code: Int32?
  public var killed: Bool

  public init(stdout: String, stderr: String, code: Int32?, killed: Bool) {
    self.stdout = stdout
    self.stderr = stderr
    self.code = code
    self.killed = killed
  }
}

/// Polecenie demona widziane przez host `moduleone`.
public enum HostCommand: Equatable, Sendable {
  case osa(OsaRequest)
  /// `op:"osa"` z argumentami poza limitami albo kształtem — odmowa bez uruchomienia.
  case badOsa(OsaArgsProblem)
  /// `resume` / `attach` — moduleONE nie ma widoku terminali (404).
  case openTerminal
  /// `keys.use` (GLOS): wywołanie z kluczem w imieniu superagenta (wykonawca: `KeysUseHandling`).
  case keysUse(KeysUseRequest)
  /// `op:"keys.use"` ze złymi argumentami — odmowa bez wykonania.
  case badKeys(KeysArgsProblem)
  /// `app.read` / `app.do` / `app.show` / `app.log` (wykonawca: `AppOpsHandling`).
  case app(AppOpsFrame)
  /// Każde inne `op` (operacje terminali i nieznane).
  case unsupported
}

/// Ramka `app.*`: nazwa operacji i argumenty w postaci JSON (czyta je `AppOpsWire` po stronie wykonawcy).
public struct AppOpsFrame: Equatable, Sendable {
  public let op: String
  public let args: Data

  public init(op: String, args: Any?) {
    self.op = op
    if let a = args, JSONSerialization.isValidJSONObject(a),
       let d = try? JSONSerialization.data(withJSONObject: a, options: [.sortedKeys]) {
      self.args = d
    } else {
      self.args = Data()
    }
  }

  /// Argumenty jako obiekt JSON; nil = brak albo nie obiekt ani tablica.
  public var argsObject: Any? { args.isEmpty ? nil : try? JSONSerialization.jsonObject(with: args) }
}

/// Ramka demon → host (`DaemonFrame` w `host-protocol.ts`, z poleceniem zawężonym do `HostCommand`).
public enum DaemonFrame: Equatable, Sendable {
  case welcome(protocolVersion: Double, daemonInstanceId: String, httpPort: Double)
  case error(code: String)
  case cmd(reqId: String, command: HostCommand)
}

public enum HostWire {
  // MARK: identyfikatory i token

  private static let instanceAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789".utf8)

  /// Znacznik instancji hosta: 16 znaków `[a-z0-9]`, losowy na proces (D3 §4.7 pkt 2, `INSTANCE_RE`).
  public static func newInstanceId() -> String {
    var g = SystemRandomNumberGenerator()
    return newInstanceId(using: &g)
  }

  public static func newInstanceId<G: RandomNumberGenerator>(using g: inout G) -> String {
    String(decoding: (0..<16).map { _ in instanceAlphabet[Int.random(in: 0..<instanceAlphabet.count, using: &g)] },
           as: UTF8.self)
  }

  /// `^[a-z0-9]{1,16}$` bajt po bajcie (bez pułapki ICU z końcowym `\n`).
  public static func isValidInstanceId(_ s: String) -> Bool {
    let b = Array(s.utf8)
    return (1...16).contains(b.count) && b.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) }
  }

  /// `hostId` w hello: `moduleone-<instanceId>` (pasuje do `HOST_ID_RE ^[\w:.-]{1,128}$`).
  public static func hostId(instanceId: String) -> String { "moduleone-" + instanceId }

  /// Token z zawartości `host.token`: UTF-8, bez białych znaków na brzegach (jak `.trim()` klienta TS), 1…4096 B.
  public static func token(fromFile data: Data) -> String? {
    guard data.count <= HostProtocol.tokenMaxBytes, let s = String(data: data, encoding: .utf8) else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }

  // MARK: ramki host → demon

  /// `hello` (pola `HostHelloFrame`, D3 §4.7 pkt 2): `vaultPath` zawsze `null`, bez `pluginDir`/`settingsSeed`.
  public static func helloLine(token: String, instanceId: String, pid: Int32) -> Data {
    line(["t": "hello", "protocol": HostProtocol.version, "token": token, "hostId": hostId(instanceId: instanceId),
          "app": HostProtocol.app, "pid": Int(pid), "vaultPath": NSNull(), "instanceId": instanceId])
  }

  /// `facts` bez terminali — sygnał życia (heartbeat).
  public static func factsLine(seq: Int) -> Data {
    line(["t": "facts", "seq": seq, "terminals": [Any]()])
  }

  /// `result` z `ok:true` i wartością.
  public static func resultLine(reqId: String, value: Any) -> Data {
    line(["t": "result", "reqId": reqId, "ok": true, "value": value])
  }

  /// `result` z `ok:false` (wyjątek hosta: demon oddaje wartość awaryjną).
  public static func failureLine(reqId: String, error: String) -> Data {
    line(["t": "result", "reqId": reqId, "ok": false, "error": error])
  }

  /// Wartość `HostCmdValue.osa`.
  public static func osaValue(_ o: OsaOutcome) -> [String: Any] {
    ["stdout": o.stdout, "stderr": o.stderr, "code": o.code.map { Int($0) as Any } ?? NSNull(), "killed": o.killed]
  }

  /// Wynik `osa`; linia ponad `HOST_LINE_MAX_BYTES` (demon rozłączyłby `line-too-long`) → `ok:false "too-big"`.
  public static func osaResultLine(reqId: String, outcome: OsaOutcome) -> Data {
    let d = resultLine(reqId: reqId, value: osaValue(outcome))
    return d.count - 1 > HostProtocol.lineMaxBytes ? failureLine(reqId: reqId, error: "too-big") : d
  }

  /// `HostOpenResult` 404 dla `resume`/`attach`.
  public static var openTerminalValue: [String: Any] {
    ["ok": false, "status": 404, "error": HostProtocol.openTerminalError]
  }

  /// Natychmiastowa odpowiedź na polecenie, które nie wymaga uruchomienia `osascript`; `nil` dla poprawnego `osa`.
  public static func immediateReply(reqId: String, command: HostCommand) -> Data? {
    switch command {
    case .osa, .keysUse, .app: return nil
    case let .badOsa(p): return failureLine(reqId: reqId, error: "bad-args:" + p.rawValue)
    case let .badKeys(p): return failureLine(reqId: reqId, error: "bad-args:" + p.rawValue)
    case .openTerminal: return resultLine(reqId: reqId, value: openTerminalValue)
    case .unsupported: return failureLine(reqId: reqId, error: "unsupported")
    }
  }

  /// JSON w jednej linii z `\n` na końcu: klucze posortowane (stałe bajty w testach), `/` bez ucieczki. Treść ramek
  /// to wyłącznie napisy, liczby, wartości logiczne, `null`, tablice i słowniki, więc kodowanie nie zawodzi; gdyby
  /// jednak zawiodło — pusta linia (`\n`), którą demon pomija.
  static func line(_ obj: [String: Any]) -> Data {
    var d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    d.append(0x0A)
    return d
  }

  // MARK: ramki demon → host

  /// Ramka demona z linii; nil = zły JSON, nie obiekt, nieznany `t` albo brakujące pola (ignorowane, jak w TS).
  public static func parseDaemonFrame(_ line: String) -> DaemonFrame? {
    guard let data = line.data(using: .utf8),
          let any = try? JSONSerialization.jsonObject(with: data),
          let o = any as? [String: Any] else { return nil }
    switch o["t"] as? String {
    case "welcome":
      guard let p = number(o["protocol"]), let id = o["daemonInstanceId"] as? String, let port = number(o["httpPort"])
      else { return nil }
      return .welcome(protocolVersion: p, daemonInstanceId: id, httpPort: port)
    case "error":
      guard let code = o["code"] as? String else { return nil }
      return .error(code: code)
    case "cmd":
      guard let reqId = o["reqId"] as? String, (1...HostProtocol.reqIdMaxBytes).contains(reqId.utf8.count),
            let op = o["op"] as? String else { return nil }
      return .cmd(reqId: reqId, command: command(op: op, args: o["args"]))
    default:
      return nil
    }
  }

  static func command(op: String, args: Any?) -> HostCommand {
    switch op {
    case "osa":
      guard let a = args as? [String: Any] else { return .badOsa(.shape) }
      if let p = osaArgsProblem(argv: a["argv"], timeoutMs: a["timeoutMs"]) { return .badOsa(p) }
      // Po walidacji argv to tablica napisów, a timeoutMs liczba całkowita 1…10 000.
      guard let argv = a["argv"] as? [String], let t = number(a["timeoutMs"]) else { return .badOsa(.shape) }
      return .osa(OsaRequest(argv: argv, timeoutMs: Int(t)))
    case "resume", "attach":
      return .openTerminal
    case KeysUse.wireOp:
      switch KeysUse.parse(args: args) {
      case let .success(r): return .keysUse(r)
      case let .failure(p): return .badKeys(p)
      }
    case let op where AppOpsWire.ops.contains(op):
      return .app(AppOpsFrame(op: op, args: args))
    default:
      return .unsupported
    }
  }

  /// `osaArgsProblem` z `host-wire.ts` 1:1 na wartościach JSON (`JSONSerialization`); nil = w granicach.
  public static func osaArgsProblem(argv: Any?, timeoutMs: Any?) -> OsaArgsProblem? {
    guard let list = argv as? [Any] else { return .shape }
    var strings: [String] = []
    strings.reserveCapacity(list.count)
    for item in list {
      // NSNumber (także wartość logiczna) nie jest napisem; napis z NUL odpada (osascript uciąłby argument).
      guard !(item is NSNumber), let s = item as? String, !s.utf8.contains(0) else { return .shape }
      strings.append(s)
    }
    if strings.count > HostProtocol.osaMaxArgs { return .count }
    if strings.reduce(0, { $0 + $1.utf8.count }) > HostProtocol.osaMaxBytes { return .bytes }
    var i = 0
    while i < strings.count && strings[i] == "-e" && i + 1 < strings.count { i += 2 }
    if i == 0 || (i < strings.count && strings[i] != "--") { return .shape }
    guard let t = number(timeoutMs), t.rounded(.towardZero) == t, t >= 1, t <= Double(HostProtocol.osaMaxTimeoutMs)
    else { return .timeout }
    return nil
  }

  /// To samo dla argumentów już typowanych (wywołania z kodu Swift i testy).
  public static func osaArgsProblem(_ request: OsaRequest) -> OsaArgsProblem? {
    osaArgsProblem(argv: request.argv, timeoutMs: request.timeoutMs)
  }

  /// Liczba JSON (jak `typeof v === "number"` i skończona): NSNumber, ale nie `true`/`false`.
  static func number(_ v: Any?) -> Double? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let d = n.doubleValue
    return d.isFinite ? d : nil
  }
}

/// Dekoder strumienia NDJSON z limitem linii (`NdjsonDecoder` w `host-wire.ts`): linia dłuższa niż limit (bez `\n`)
/// albo niedokończona reszta ponad limit → `overflowed` i od tej chwili nic więcej (połączenie i tak jest zamykane).
/// Linie składane z bajtów przed dekodowaniem UTF-8 (znak rozcięty między kawałkami nie psuje treści); puste
/// i z samych białych znaków pomijane.
public struct NDJSONLineDecoder {
  public let maxBytes: Int
  public private(set) var overflowed = false
  private var pending = Data()

  public init(maxBytes: Int = HostProtocol.lineMaxBytes) {
    self.maxBytes = maxBytes
  }

  /// Kompletne linie z kawałka (bez `\n`). Po przepełnieniu linie sprzed niego zostają oddane, kolejne już nie.
  public mutating func push(_ chunk: Data) -> [String] {
    guard !overflowed else { return [] }
    var out: [String] = []
    var start = chunk.startIndex
    while let nl = chunk[start...].firstIndex(of: 0x0A) {
      let part = chunk[start..<nl]
      if pending.count + part.count > maxBytes { overflow(); return out }
      let bytes = pending.isEmpty ? Data(part) : pending + part
      pending.removeAll(keepingCapacity: false)
      start = chunk.index(after: nl)
      let text = String(decoding: bytes, as: UTF8.self)
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(text) }
    }
    let rest = chunk[start...]
    if rest.isEmpty { return out }
    if pending.count + rest.count > maxBytes { overflow(); return out }
    pending.append(contentsOf: rest)
    return out
  }

  private mutating func overflow() {
    overflowed = true
    pending = Data()
  }
}
