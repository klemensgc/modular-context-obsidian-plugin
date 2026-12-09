// Zdrowie demona dla nadzorcy (D3 v2 §4.4): `GET http://127.0.0.1:<port>/api/health` z limitem 1 s, dekodowanie
// pól, z których korzysta aplikacja (`dock-server.ts` `/api/health` + `health.info()` z `daemon.ts`:
// `{ok, serverInstanceId, mode, pending, hosts, daemon:{pid, instanceId, version, dockdSHA256, startedAt}}`), reszta
// pól ignorowana. Wspólny klient HTTP do demona na pętli zwrotnej (`LocalHTTP`) — bez proxy systemowego, bez pamięci
// podręcznej i ciasteczek; Host = `127.0.0.1:<port>` (demon odrzuca inne, `dock-server.ts` `handle`).
import Foundation

/// `health.daemon` (`daemon.ts`: `{pid, instanceId, version, dockdSHA256, startedAt}`).
public struct DaemonHealth: Equatable, Sendable {
  public var pid: Int32?
  public var instanceId: String?
  public var version: String?
  public var dockdSHA256: String?
  /// Czas startu demona (ms od epoki Uniksa).
  public var startedAt: Double?

  public init(pid: Int32? = nil, instanceId: String? = nil, version: String? = nil, dockdSHA256: String? = nil,
              startedAt: Double? = nil) {
    self.pid = pid
    self.instanceId = instanceId
    self.version = version
    self.dockdSHA256 = dockdSHA256
    self.startedAt = startedAt
  }
}

/// Odpowiedź `/api/health` (pola używane przez aplikację).
public struct HealthInfo: Equatable, Sendable {
  public var ok: Bool
  /// `daemon` (dockd) albo `embedded` (wtyczka Obsidiana w procesie).
  public var mode: String?
  public var serverInstanceId: String?
  /// Oczekujące decyzje (`bridge.size`).
  public var pending: Int?
  public var hosts: Int?
  public var daemon: DaemonHealth?

  public init(ok: Bool = true, mode: String? = nil, serverInstanceId: String? = nil, pending: Int? = nil,
              hosts: Int? = nil, daemon: DaemonHealth? = nil) {
    self.ok = ok
    self.mode = mode
    self.serverInstanceId = serverInstanceId
    self.pending = pending
    self.hosts = hosts
    self.daemon = daemon
  }

  /// Obiekt JSON → pola; nil, gdy to nie obiekt JSON. Typy sprawdzane ściśle (bez `true` jako pid).
  public static func decode(_ data: Data) -> HealthInfo? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    var info = HealthInfo(ok: jsonBool(o["ok"]) ?? false, mode: o["mode"] as? String,
                          serverInstanceId: o["serverInstanceId"] as? String, pending: jsonInt(o["pending"]),
                          hosts: jsonInt(o["hosts"]))
    if let d = o["daemon"] as? [String: Any] {
      let pid = jsonInt(d["pid"]).flatMap { $0 > 0 && $0 <= Int(Int32.max) ? Int32($0) : nil }
      info.daemon = DaemonHealth(pid: pid, instanceId: d["instanceId"] as? String, version: d["version"] as? String,
                                 dockdSHA256: d["dockdSHA256"] as? String, startedAt: jsonDouble(d["startedAt"]))
    }
    return info
  }

  /// Nasz demon (D3 v2 §4.4): `mode == "daemon"` i `daemon.pid` = pid dziecka (`daemon.ts` `health.info`).
  public func matches(childPID: Int32) -> Bool { ok && mode == "daemon" && daemon?.pid == childPID }
}

/// Dlaczego sonda zdrowia się nie udała (klasy, bez treści).
public enum HealthFailure: String, Equatable, Sendable {
  /// Odmowa połączenia, brak sieci pętli zwrotnej, zerwane połączenie.
  case unreachable
  case timeout
  /// Kod HTTP inny niż 200.
  case badStatus = "bad-status"
  /// Ciało nie jest obiektem JSON albo przekracza limit.
  case badBody = "bad-body"
}

public enum HealthResult: Equatable, Sendable {
  case ok(HealthInfo)
  case failed(HealthFailure)
}

public protocol HealthClient {
  /// Jedno `GET /api/health`; wynik raz, na dowolnym wątku.
  func health(port: Int, timeoutMs: Int, completion: @escaping (HealthResult) -> Void)
}

// MARK: - HTTP na pętli zwrotnej

public enum LocalHTTPResult: Equatable, Sendable {
  case response(status: Int, body: Data)
  case failed(timeout: Bool)
}

/// Klient HTTP do demona na 127.0.0.1 (`URLSession` efemeryczna, bez proxy, bez pamięci podręcznej i ciasteczek).
public final class LocalHTTP: @unchecked Sendable {
  public static let shared = LocalHTTP()
  /// Górna granica ciała odpowiedzi czytanej przez aplikację.
  public static let maxBody = 4 * 1024 * 1024
  /// Całkowity limit sesji (`timeoutIntervalForResource`) obejmuje KAŻDE żądanie, także te z dłuższym `timeoutMs` —
  /// musi być większy od najdłuższego limitu trasy (plan i szkic Glauki: 70 s), inaczej aplikacja rezygnuje wcześniej,
  /// niż deklaruje trasa, a usługa liczy dalej. Właściwy limit niesie każde żądanie w `timeoutMs`.
  public static let sessionLimitMs = 120_000
  let session: URLSession

  public init() {
    let c = URLSessionConfiguration.ephemeral
    c.connectionProxyDictionary = [:]
    c.urlCache = nil
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.httpCookieStorage = nil
    c.httpShouldSetCookies = false
    c.waitsForConnectivity = false
    c.timeoutIntervalForRequest = 15
    c.timeoutIntervalForResource = Double(LocalHTTP.sessionLimitMs) / 1000
    session = URLSession(configuration: c)
  }

  /// Żądanie do `http://127.0.0.1:<port><path>`; wynik raz, na kolejce sesji.
  /// Zwraca zadanie sesji: `cancel()` zrywa połączenie (completion dostaje `.failed(timeout: false)`).
  @discardableResult
  public func request(method: String = "GET", port: Int, path: String, headers: [String: String] = [:],
                      body: Data? = nil, timeoutMs: Int, completion: @escaping (LocalHTTPResult) -> Void) -> URLSessionDataTask? {
    guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { completion(.failed(timeout: false)); return nil }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                         timeoutInterval: max(0.05, Double(timeoutMs) / 1000))
    req.httpMethod = method
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    req.httpBody = body
    let task = session.dataTask(with: req) { data, response, error in
      if let e = error as? URLError {
        completion(.failed(timeout: e.code == .timedOut))
        return
      }
      guard error == nil, let http = response as? HTTPURLResponse else { completion(.failed(timeout: false)); return }
      completion(.response(status: http.statusCode, body: data ?? Data()))
    }
    task.resume()
    return task
  }

  public func get(port: Int, path: String, headers: [String: String] = [:], timeoutMs: Int,
                  completion: @escaping (LocalHTTPResult) -> Void) {
    request(port: port, path: path, headers: headers, timeoutMs: timeoutMs, completion: completion)
  }
}

/// `HealthClient` przez `LocalHTTP` (bez nagłówka `X-MC-Dock`: zwykłe `/api/health`, bez `?probe=1`).
public final class URLSessionHealthClient: HealthClient {
  let http: LocalHTTP

  public init(http: LocalHTTP = .shared) { self.http = http }

  public func health(port: Int, timeoutMs: Int, completion: @escaping (HealthResult) -> Void) {
    http.get(port: port, path: "/api/health", timeoutMs: timeoutMs) { r in
      completion(URLSessionHealthClient.result(r))
    }
  }

  static func result(_ r: LocalHTTPResult) -> HealthResult {
    switch r {
    case let .failed(timeout): return .failed(timeout ? .timeout : .unreachable)
    case let .response(status, body):
      guard status == 200 else { return .failed(.badStatus) }
      guard body.count <= LocalHTTP.maxBody, let info = HealthInfo.decode(body) else { return .failed(.badBody) }
      return .ok(info)
    }
  }
}
