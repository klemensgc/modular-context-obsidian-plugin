// Klient komendanta (Glauki) w aplikacji (WP-DESKTOP DT-9; K0-58, K0-62, K0-84): te same trasy demona co strona
// tablicy, wołane natywnie z procesu aplikacji — `POST /api/commander/plan`, `/api/commander/send`, `/api/close`,
// `/api/close/undo`, `/api/spawn` (zawsze `confirm:true`, wołane dopiero po kliknięciu „Start”), `/api/alarm/ack`,
// `/api/watch`. Nagłówki jak `VoiceBridge`/`DyktowanieLogika`: `X-MC-Dock: 1` + `Content-Type: application/json`,
// bez `Origin` (peer guard demona rozpoznaje proces aplikacji jako człowieka; agent-caller = 403, bez ponawiania).
// Kształty odpowiedzi z `core/packages/daemon/src/core/{commander.ts,dock-server.ts,spawn.ts}` i `fixtures/api-spawn.json`
// (DT-zwiad §3.2–3.3). Błędy demona po polsku nie trafiają do interfejsu: klient zamienia kod HTTP
// i krótki kod `error` na `CommanderFailure`, a teksty (EN) daje `BubbleModel`. Dekodery na `JSONFields` (konwencja
// MOCore), nieznane pola pomijane. Limit wiadomości z `/api/capabilities` → `commander.maxMessageChars` (domyślnie 4000).
// Klient nigdy nie ponawia żądań sam. Bez AppKit; transport wstrzykiwany (atrapa w testach).
import Foundation

// MARK: - modele

/// Wysyłka tekstu do agenta (karta „Send” — nic nie wychodzi bez kliknięcia, K0-58).
public struct CommanderDelivery: Equatable, Sendable {
  public let agentId: String
  public let agentName: String
  public let prompt: String

  public init(agentId: String, agentName: String, prompt: String) {
    self.agentId = agentId
    self.agentName = agentName
    self.prompt = prompt
  }
}

/// Akcja wykonana przez demon od razu po planie (K0-58): zamknięcie (z „Undo”) albo obserwacja.
public enum CommanderAction: Equatable, Sendable {
  case close(ids: [String])
  case watch(id: String, on: Bool)
}

/// Propozycja nowego agenta (K0-62): tylko karta „Start”, nigdy tryb auto.
public struct CommanderSpawn: Equatable, Sendable {
  public let project: String
  public let projectLabel: String
  public let prompt: String
  /// `claude` | `codex`.
  public let provider: String
  /// Nazwa agenta przy wcięciu (`name` w `POST /api/spawn`, usługa przyjmuje do 48 znaków); nil = bez nazwy.
  public let name: String?

  public init(project: String, projectLabel: String, prompt: String, provider: String, name: String? = nil) {
    self.project = project
    self.projectLabel = projectLabel
    self.prompt = prompt
    self.provider = provider
    self.name = name
  }
}

/// `plan` z `POST /api/commander/plan`.
public struct CommanderPlan: Equatable, Sendable {
  public let id: String
  /// `model` | `direct`.
  public let source: String
  /// Odpowiedź Glauki (≤ 2000 znaków, w języku profilu).
  public let reply: String
  public let deliveries: [CommanderDelivery]
  public let actions: [CommanderAction]
  /// Nigdy razem z `deliveries` ani `actions` (demon to wymusza; klient też: `spawn` przy nich = pominięty).
  public let spawn: CommanderSpawn?
  /// ms epoch zegara demona.
  public let expiresAt: Double

  public init(id: String, source: String = "model", reply: String, deliveries: [CommanderDelivery] = [],
              actions: [CommanderAction] = [], spawn: CommanderSpawn? = nil, expiresAt: Double = 0) {
    self.id = id
    self.source = source
    self.reply = reply
    self.deliveries = deliveries
    self.actions = actions
    self.spawn = deliveries.isEmpty && actions.isEmpty ? spawn : nil
    self.expiresAt = expiresAt
  }
}

/// Uchwyt cofnięcia zamknięcia (`FocusClosing`): `at` = chwila SIGTERM w zegarze demona.
public struct CloseHandle: Equatable, Sendable {
  public let closeId: String
  public let ids: [String]
  public let at: Double

  public init(closeId: String, ids: [String], at: Double) {
    self.closeId = closeId
    self.ids = ids
    self.at = at
  }
}

/// Wynik jednej akcji planu (`actionResults[]`). Demon bez rundy focus łączy id zamknięć przecinkiem — tu lista.
public struct CommanderActionResult: Equatable, Sendable {
  /// `close` | `watch`.
  public let kind: String
  public let ids: [String]
  public let ok: Bool
  /// `needs-confirm` (pracujący agent) | `no-process` | `limit` | `unknown` | `unavailable` | …
  public let error: String?

  public init(kind: String, ids: [String], ok: Bool, error: String? = nil) {
    self.kind = kind
    self.ids = ids
    self.ok = ok
    self.error = error
  }
}

/// Odpowiedź `POST /api/commander/plan`.
public struct CommanderPlanReply: Equatable, Sendable {
  public let plan: CommanderPlan
  public let undo: CloseHandle?
  public let actionResults: [CommanderActionResult]
  public let watched: [String]?

  public init(plan: CommanderPlan, undo: CloseHandle? = nil, actionResults: [CommanderActionResult] = [], watched: [String]? = nil) {
    self.plan = plan
    self.undo = undo
    self.actionResults = actionResults
    self.watched = watched
  }
}

/// Wynik wysyłki do jednego agenta (`message` demona po polsku — tylko do logu klasy, nie do interfejsu).
public struct CommanderSendResult: Equatable, Sendable {
  public let agentId: String
  public let agentName: String
  public let ok: Bool

  public init(agentId: String, agentName: String, ok: Bool) {
    self.agentId = agentId
    self.agentName = agentName
    self.ok = ok
  }
}

public struct CommanderSendReply: Equatable, Sendable {
  public let ok: Bool
  public let results: [CommanderSendResult]

  public init(ok: Bool, results: [CommanderSendResult]) {
    self.ok = ok
    self.results = results
  }
}

/// `POST /api/close` → `{ok, closeId, ids, at}`.
public typealias CloseReply = CloseHandle

/// `POST /api/spawn` → `{ok, spawnId, provider, sessionId, target, id, project:{id,label}}`.
public struct SpawnReply: Equatable, Sendable {
  public let spawnId: String
  public let provider: String
  /// `obsidian` | `terminal`.
  public let target: String?
  /// Wiersz tablicy (`p:<view>:<n>`); nil przy Terminal.app.
  public let id: String?
  public let projectLabel: String?

  public init(spawnId: String, provider: String, target: String? = nil, id: String? = nil, projectLabel: String? = nil) {
    self.spawnId = spawnId
    self.provider = provider
    self.target = target
    self.id = id
    self.projectLabel = projectLabel
  }
}

/// Błąd trasy komendanta. Klient nie ponawia żadnego z nich.
public enum CommanderFailure: Error, Equatable, Sendable {
  /// 403 z JSON `{error:"agent-caller"|"peer-unknown"}`: peer guard nie uznał procesu za człowieka (np. aplikacja
  /// uruchomiona z powłoki agenta). Bez ponawiania.
  case noPermission(String)
  /// 403 zwykłym tekstem: brak `X-MC-Dock`/zły `Content-Type`/obcy `Origin` — kontrakt aplikacji zepsuty.
  case forbidden
  /// 409 przy planie: Glauka przygotowuje już inną odpowiedź.
  case busy
  /// 409 przy wysyłce: plan wygasł albo został już wysłany.
  case expired
  /// 409 innych tras z kodem (`limit`, `provider-unavailable`, `no-host`, `needs-confirm`…).
  case conflict(String?)
  /// 410 `too-late`: okno „Undo” minęło.
  case tooLate
  /// 429 `rate-limit` (spawn 3/min, 20/h).
  case rateLimited(retryAfterMs: Int?)
  /// 501/503: komendant albo trasa niedostępne (np. brak modelu, demon bez rundy).
  case unavailable
  /// 503 z przyczyną `no-claude`: na tym Macu nie ma Claude Code, nic nie wyszło.
  case needsClaude
  /// 400 z kodem albo polem.
  case badRequest(String?)
  /// 404 (`unknown`, `unknown-project`, `no-process`).
  case notFound(String?)
  /// 502 albo odpowiedź nie do odczytania.
  case badResponse
  /// Wiadomość dłuższa niż `maxMessageChars` (sprawdzone przed wysłaniem).
  case tooLong(max: Int)
  /// Pusta wiadomość albo komenda `/`, `!` na początku (reguła `validCommanderPrompt`).
  case invalidMessage
  /// Demon nie odpowiada (brak połączenia).
  case unreachable
  /// Usługa nie odpowiedziała w limicie trasy (`CommanderRoute.timeoutMs`).
  case timeout
  /// 504 `model-timeout`: usługa przerwała wywołanie modelu po `seconds` s (nic nie wyszło).
  case modelTimeout(seconds: Int)
  case status(Int)
}

/// Trasa (do klasyfikacji 409 i limitu czasu).
public enum CommanderRoute: String, Sendable, CaseIterable {
  case plan = "/api/commander/plan"
  case send = "/api/commander/send"
  case close = "/api/close"
  case undo = "/api/close/undo"
  case spawn = "/api/spawn"
  case ack = "/api/alarm/ack"
  case watch = "/api/watch"

  /// Plan Glauki w usłudze kończy się przed 60 s (peer guard, kontekst, okno Recent 8 s, model 45 s; planer 60 s);
  /// aplikacja czeka 70 s, żeby zawsze dostać odpowiedź usługi, także `model-timeout`. Reszta: krótkie operacje demona.
  /// Plan czeka dłużej niż najdłuższa droga usługi przy wysiłku high (model 90 s + kontekst).
  public var timeoutMs: Int { self == .plan ? 110_000 : 10_000 }
}

// MARK: - transport

/// `POST` do demona na 127.0.0.1 z nagłówkami aplikacji. Wynik raz, na dowolnej kolejce.
public protocol DaemonPoster: Sendable {
  func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void)
  /// Jak `postJSON`, ale z uchwytem przerwania (zerwanie połączenia). Domyślnie bez uchwytu.
  func postJSONCancellable(path: String, body: Data, timeoutMs: Int,
                           completion: @escaping @Sendable (LocalHTTPResult) -> Void) -> DaemonRequestCancel
}

/// Uchwyt przerwania żądania do usługi; `cancel()` drugi raz nic nie robi.
public struct DaemonRequestCancel: Sendable {
  private let run: @Sendable () -> Void
  public init(_ run: @escaping @Sendable () -> Void) { self.run = run }
  public static let none = DaemonRequestCancel {}
  public func cancel() { run() }
}

extension DaemonPoster {
  public func postJSONCancellable(path: String, body: Data, timeoutMs: Int,
                                  completion: @escaping @Sendable (LocalHTTPResult) -> Void) -> DaemonRequestCancel {
    postJSON(path: path, body: body, timeoutMs: timeoutMs, completion: completion)
    return .none
  }
}

/// `DaemonPoster` przez `LocalHTTP` (`X-MC-Dock: 1`, JSON, bez `Origin`).
public struct LocalDaemonPoster: DaemonPoster {
  public static let headers = ["X-MC-Dock": "1", "Content-Type": "application/json"]
  public let port: Int
  let http: LocalHTTP

  public init(port: Int, http: LocalHTTP = .shared) {
    self.port = port
    self.http = http
  }

  public func postJSON(path: String, body: Data, timeoutMs: Int, completion: @escaping @Sendable (LocalHTTPResult) -> Void) {
    http.request(method: "POST", port: port, path: path, headers: LocalDaemonPoster.headers, body: body,
                 timeoutMs: timeoutMs, completion: completion)
  }

  public func postJSONCancellable(path: String, body: Data, timeoutMs: Int,
                                  completion: @escaping @Sendable (LocalHTTPResult) -> Void) -> DaemonRequestCancel {
    let task = http.request(method: "POST", port: port, path: path, headers: LocalDaemonPoster.headers, body: body,
                            timeoutMs: timeoutMs, completion: completion)
    return DaemonRequestCancel { task?.cancel() }
  }
}

// MARK: - klient

public final class CommanderClient: @unchecked Sendable {
  /// `COMMANDER_MAX_MESSAGE` z `@mc/shared` (demon starszy niż pole `maxMessageChars`).
  public static let defaultMaxMessageChars = 4000

  let poster: DaemonPoster
  private let lock = NSLock()
  private var _maxMessageChars = CommanderClient.defaultMaxMessageChars

  public init(poster: DaemonPoster) {
    self.poster = poster
  }

  /// Limit długości wiadomości (z `commander.maxMessageChars`); wartości spoza 1…100 000 pomijane.
  public var maxMessageChars: Int {
    get { lock.lock(); defer { lock.unlock() }; return _maxMessageChars }
    set {
      guard (1...100_000).contains(newValue) else { return }
      lock.lock(); _maxMessageChars = newValue; lock.unlock()
    }
  }

  /// Limit z odpowiedzi `GET /api/capabilities` (albo trasy agentów, która też niesie `commander`); nil = brak pola.
  public static func maxMessageChars(fromCapabilities data: Data) -> Int? {
    guard let root = try? DaemonJSON.rootObject(data), let c = root["commander"] as? [String: Any],
          let n = jsonInt(c["maxMessageChars"]), n > 0 else { return nil }
    return n
  }

  /// Wiadomość po regułach demona (`validCommanderPrompt`): przycięta, `\r\n` → `\n`, niepusta, ≤ limit, bez
  /// znaków sterujących (poza `\t`, `\n`), bez `/` ani `!` na początku.
  public func normalize(_ raw: String) -> Result<String, CommanderFailure> {
    let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty || text.hasPrefix("/") || text.hasPrefix("!") { return .failure(.invalidMessage) }
    if text.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\t" && $0 != "\n") || $0.value == 0x7f }) {
      return .failure(.invalidMessage)
    }
    // Demon liczy `length` napisu JS, czyli jednostki UTF-16.
    if text.utf16.count > maxMessageChars { return .failure(.tooLong(max: maxMessageChars)) }
    return .success(text)
  }

  // MARK: trasy

  /// Plan Glauki (tryb modelu). Akcje `close`/`watch` demon wykonuje od razu; `deliveries` i `spawn` czekają na klik.
  /// Autopilot etap 1 (projekt §4 w. 8): każde ciało planu z aplikacji niesie `persona:"glauka"` — bez niej usługa
  /// odpowiada promptem planera. Stara usługa nieznane pola pomija.
  public func plan(_ message: String, conversationId: String? = nil, surface: String? = "widget",
                   completion: @escaping @Sendable (Result<CommanderPlanReply, CommanderFailure>) -> Void) {
    switch normalize(message) {
    case let .failure(f): completion(.failure(f))
    case let .success(text):
      call(.plan, CommanderClient.planBody(text, conversationId: conversationId, surface: surface),
           decode: CommanderClient.decodePlanReply, completion: completion)
    }
  }

  /// Ciało `POST /api/commander/plan` z aplikacji: zawsze `persona:"glauka"`; `conversationId` (`c_` + 12 hex)
  /// i `surface` (`widget` | `module`) tylko w poprawnym kształcie (zły kształt usługa odrzuca 400).
  public static func planBody(_ text: String, conversationId: String? = nil, surface: String? = nil) -> [String: Any] {
    var o: [String: Any] = ["message": text, "mode": "model", "persona": CommanderClient.glaukaPersona]
    if let c = conversationId, GlaukaThread.isConversationId(c) { o["conversationId"] = c }
    if let s = surface, s == "widget" || s == "module" { o["surface"] = s }
    return o
  }

  public static let glaukaPersona = "glauka"

  /// „+” we wcięciu: prośba do superagenta o prompt nowego agenta w projekcie `project` (pole `spawnFor`, BEZ persony
  /// Glauki). Usługa zawęża projekty do tego jednego i zwraca plan bez `deliveries` i `actions`; `spawn` to tylko
  /// propozycja do karty. Nic się tu nie uruchamia: start woła `spawn(_:)` po kliknięciu „Start”. Uchwyt przerywa
  /// żądanie (Cancel przy „Preparing…”), usługa przerywa wtedy wywołanie modelu.
  @discardableResult
  public func planSpawn(_ message: String, project: String,
                        completion: @escaping @Sendable (Result<CommanderPlanReply, CommanderFailure>) -> Void) -> DaemonRequestCancel {
    let text: String
    switch normalize(message) {
    case let .failure(f): completion(.failure(f)); return .none
    case let .success(t): text = t
    }
    guard let data = try? JSONSerialization.data(withJSONObject: CommanderClient.planSpawnBody(text, project: project),
                                                 options: [.sortedKeys]) else {
      completion(.failure(.badRequest(nil)))
      return .none
    }
    return poster.postJSONCancellable(path: CommanderRoute.plan.rawValue, body: data, timeoutMs: CommanderRoute.plan.timeoutMs) { r in
      completion(CommanderClient.interpret(r, route: .plan, decode: CommanderClient.decodePlanReply))
    }
  }

  /// Ciało planu przygotowania nowego agenta: `message`, `mode:"model"`, `spawnFor`; nigdy `persona`.
  public static func planSpawnBody(_ text: String, project: String) -> [String: Any] {
    ["message": text, "mode": "model", "spawnFor": project]
  }

  /// Pierwszy prompt nowego agenta po regułach usługi (`normalizeSpawnPrompt`): nowe linie → spacja, przycięty,
  /// niepusty, ≤ 2000 punktów kodowych, bez znaków sterujących i znaków kierunku, nie od „-”. nil = usługa by go odrzuciła.
  public static func spawnPrompt(_ raw: String) -> String? {
    let v = raw.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespaces)
    guard !v.isEmpty, !v.hasPrefix("-"), v.unicodeScalars.count <= 2000 else { return nil }
    let unsafe: Set<UInt32> = [0x2028, 0x2029, 0x061c, 0x200e, 0x200f, 0x202a, 0x202b, 0x202c, 0x202d, 0x202e,
                               0x2066, 0x2067, 0x2068, 0x2069]
    if v.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || unsafe.contains($0.value) }) {
      return nil
    }
    return v
  }

  /// Wysyłka planu (po kliknięciu „Send”); plan zużywany od razu, drugi raz → `expired`.
  /// `agentId`: tylko ten szkic planu; reszta zostaje w planie do osobnej wysyłki.
  public func send(planId: String, agentId: String? = nil,
                   completion: @escaping @Sendable (Result<CommanderSendReply, CommanderFailure>) -> Void) {
    var body: [String: Any] = ["planId": planId]
    if let a = agentId { body["agentId"] = a }
    call(.send, body, decode: CommanderClient.decodeSendReply, completion: completion)
  }

  /// Zamknięcie sesji z 5-sekundowym „Undo” (`confirm` — pracujący agent, tylko z karty).
  public func close(ids: [String], confirm: Bool = false,
                    completion: @escaping @Sendable (Result<CloseReply, CommanderFailure>) -> Void) {
    var body: [String: Any] = ["ids": ids]
    if confirm { body["confirm"] = true }
    call(.close, body, decode: { try CommanderClient.decodeClose(JSONFields($0, path: "")) }, completion: completion)
  }

  /// „Undo” zamknięcia: 200 → cofnięte, 410 → `tooLate`.
  public func undo(closeId: String, completion: @escaping @Sendable (Result<Void, CommanderFailure>) -> Void) {
    call(.undo, ["closeId": closeId], decode: { _ in () }, completion: completion)
  }

  /// Nowy agent po jawnym „Start” (K0-62): zawsze `confirm:true`, `target:"auto"`.
  public func spawn(_ s: CommanderSpawn, completion: @escaping @Sendable (Result<SpawnReply, CommanderFailure>) -> Void) {
    call(.spawn, Self.spawnBody(s), decode: CommanderClient.decodeSpawn, completion: completion)
  }

  /// To samo co `spawn`, a do tego: czy porażka to rozpoznana odmowa sterowania Terminalem (`automationDenied`).
  public func spawn(_ s: CommanderSpawn,
                    detailed completion: @escaping @Sendable (Result<SpawnReply, CommanderFailure>, Bool) -> Void) {
    guard let data = try? JSONSerialization.data(withJSONObject: Self.spawnBody(s), options: [.sortedKeys]) else {
      completion(.failure(.badRequest(nil)), false)
      return
    }
    poster.postJSON(path: CommanderRoute.spawn.rawValue, body: data, timeoutMs: CommanderRoute.spawn.timeoutMs) { result in
      completion(CommanderClient.interpret(result, route: .spawn, decode: CommanderClient.decodeSpawn),
                 CommanderClient.automationDenied(result))
    }
  }

  static func spawnBody(_ s: CommanderSpawn) -> [String: Any] {
    var body: [String: Any] = ["project": s.project, "provider": s.provider, "target": "auto", "confirm": true]
    if !s.prompt.isEmpty { body["prompt"] = s.prompt }
    if let n = s.name, !n.isEmpty { body["name"] = n }
    return body
  }

  /// Start agenta odmówiony przez macOS: 502 `host-error`, bo Terminal nie dał się sterować (Prywatność i ochrona ›
  /// Automatyzacja). Usługa mówi to przyczyną `tcc` (pole `reason` albo końcówka komunikatu „(tcc).”); inne 502, inne
  /// kody i odpowiedzi nie do odczytania to nie ta odmowa.
  public static func automationDenied(_ r: LocalHTTPResult) -> Bool {
    guard case let .response(status, body) = r, status == 502,
          let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          o["error"] as? String == "host-error" else { return false }
    if o["reason"] as? String == "tcc" { return true }
    return (o["message"] as? String)?.hasSuffix("(tcc).") == true
  }

  /// Potwierdzenie alarmu (idempotentne w demonie: nieznane id też 200).
  public func ackAlarm(id: String, completion: @escaping @Sendable (Result<Void, CommanderFailure>) -> Void) {
    call(.ack, ["id": id], decode: { _ in () }, completion: completion)
  }

  /// Obserwacja agenta (limit 5 → `conflict("limit")`); wynik = lista obserwowanych.
  public func watch(id: String, on: Bool, completion: @escaping @Sendable (Result<[String], CommanderFailure>) -> Void) {
    call(.watch, ["id": id, "on": on], decode: { try JSONFields($0, path: "").optStrings("watched") ?? [] },
         completion: completion)
  }

  // MARK: wspólne

  private func call<T>(_ route: CommanderRoute, _ body: [String: Any], decode: @escaping ([String: Any]) throws -> T,
                       completion: @escaping @Sendable (Result<T, CommanderFailure>) -> Void) {
    guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else {
      completion(.failure(.badRequest(nil)))
      return
    }
    poster.postJSON(path: route.rawValue, body: data, timeoutMs: route.timeoutMs) { result in
      completion(CommanderClient.interpret(result, route: route, decode: decode))
    }
  }

  /// Wynik HTTP → model albo błąd (bez ponawiania).
  static func interpret<T>(_ r: LocalHTTPResult, route: CommanderRoute,
                           decode: ([String: Any]) throws -> T) -> Result<T, CommanderFailure> {
    switch r {
    case let .failed(timeout):
      return .failure(timeout ? .timeout : .unreachable)
    case let .response(status, body):
      let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
      if status == 200 {
        // `send` odpowiada 200 z `ok:false`, gdy choć jedna wysyłka padła (wyniki per agent są w `results`).
        guard let o = json, route == .send || jsonBool(o["ok"]) != false, let v = try? decode(o) else {
          return .failure(.badResponse)
        }
        return .success(v)
      }
      return .failure(failure(status: status, json: json, route: route))
    }
  }

  /// Kod HTTP i krótki kod `error` → `CommanderFailure`. Długie komunikaty demona (po polsku) nie są kodami.
  static func failure(status: Int, json: [String: Any]?, route: CommanderRoute) -> CommanderFailure {
    let raw = json?["error"] as? String
    let code = raw.flatMap { s -> String? in
      s.count <= 40 && !s.isEmpty && s.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || $0 == "-" }) ? s : nil
    }
    switch status {
    case 403:
      if let c = code, c == "agent-caller" || c == "peer-unknown" { return .noPermission(c) }
      return json == nil ? .forbidden : .noPermission(code ?? "forbidden")
    case 400:
      return .badRequest(code == "bad-request" ? (json?["field"] as? String).map { "bad-request:\($0)" } ?? code : code)
    case 404:
      return .notFound(code)
    case 409:
      switch route {
      case .plan: return .busy
      case .send: return .expired
      default: return .conflict(code)
      }
    case 410:
      return .tooLate
    case 429:
      return .rateLimited(retryAfterMs: jsonInt(json?["retryAfterMs"]))
    case 501, 503:
      return code == NeedsClaude.errorCode || json?["reason"] as? String == NeedsClaude.errorCode ? .needsClaude : .unavailable
    case 502:
      return .badResponse
    case 504 where json?["reason"] as? String == "model-timeout":
      return .modelTimeout(seconds: jsonInt(json?["limitS"]).flatMap { (1...600).contains($0) ? $0 : nil } ?? 45)
    default:
      return .status(status)
    }
  }

  // MARK: dekodery

  static func decodePlanReply(_ o: [String: Any]) throws -> CommanderPlanReply {
    let r = JSONFields(o, path: "")
    let p = try r.object("plan")
    let deliveries = try (p.optObjects("deliveries") ?? []).map {
      CommanderDelivery(agentId: try $0.string("agentId"), agentName: try $0.optString("agentName") ?? "",
                        prompt: try $0.string("prompt"))
    }
    var actions: [CommanderAction] = []
    for a in try p.optObjects("actions") ?? [] {
      switch try a.optString("kind") {
      case "close"?: actions.append(.close(ids: try a.strings("ids")))
      case "watch"?: actions.append(.watch(id: try a.string("id"), on: try a.optBool("on") ?? true))
      default: continue                                    // nowy rodzaj akcji: pominięty, plan zostaje
      }
    }
    let spawn = try p.optObject("spawn").map {
      CommanderSpawn(project: try $0.string("project"), projectLabel: try $0.optString("projectLabel") ?? "",
                     prompt: try $0.optString("prompt") ?? "", provider: try $0.optString("provider") ?? "claude")
    }
    let plan = CommanderPlan(id: try p.string("id"), source: try p.optString("source") ?? "model", reply: try p.string("reply"),
                             deliveries: deliveries, actions: actions, spawn: spawn,
                             expiresAt: try p.optDouble("expiresAt") ?? 0)
    let undo = try r.optObject("undo").map(decodeClose)
    let results = try (r.optObjects("actionResults") ?? []).map { a -> CommanderActionResult in
      let id = try a.optString("id") ?? ""
      return CommanderActionResult(kind: try a.optString("kind") ?? "", ids: id.split(separator: ",").map(String.init),
                                   ok: try a.optBool("ok") ?? false, error: try a.optString("error"))
    }
    return CommanderPlanReply(plan: plan, undo: undo, actionResults: results, watched: try r.optStrings("watched"))
  }

  static func decodeClose(_ c: JSONFields) throws -> CloseHandle {
    CloseHandle(closeId: try c.string("closeId"), ids: try c.optStrings("ids") ?? [], at: try c.optDouble("at") ?? 0)
  }

  static func decodeSendReply(_ o: [String: Any]) throws -> CommanderSendReply {
    let r = JSONFields(o, path: "")
    let results = try r.objects("results").map {
      CommanderSendResult(agentId: try $0.string("agentId"), agentName: try $0.optString("agentName") ?? "",
                          ok: try $0.optBool("ok") ?? false)
    }
    return CommanderSendReply(ok: try r.optBool("ok") ?? false, results: results)
  }

  static func decodeSpawn(_ o: [String: Any]) throws -> SpawnReply {
    let r = JSONFields(o, path: "")
    return SpawnReply(spawnId: try r.string("spawnId"), provider: try r.optString("provider") ?? "claude",
                      target: try r.optString("target"), id: try r.optString("id"),
                      projectLabel: try r.optObject("project")?.optString("label"))
  }
}
