// Klient lokalnych tras Multiplayera (`/api/multiplayer/*`) dla panelu Settings › Multiplayer.
// Żywy transport to `LocalHTTP`, czyli `URLSession` w PROCESIE APLIKACJI: usługa rozpoznaje w nim swojego nadzorcę
// (`peer.supervisor`), a tylko taki wołający może podnieść zaufanie (`peers/own {on:true}`, `settings {ownControl:true}`;
// inaczej 403 `app-only`). Dlatego te wywołania nigdy nie idą z WKWebView ani ze strony tablicy: proces WebContent ma
// inny PID i dostałby 403. Tej odmowy nie wolno „naprawiać” poluzowaniem strażnika usługi.
// Każdy POST: `X-MC-Dock: 1` i JSON, bez `Origin` (jak `AlarmController`). Wynik zawsze na wątku głównym.
import Foundation

/// Wynik jednego wywołania trasy.
public enum MultiplayerCallResult: Equatable, Sendable {
  case ok(Data)
  /// Odpowiedź inna niż 200: kod HTTP i `error` z ciała (np. 409 `own-needs-stage-2`, 403 `app-only`).
  case refused(status: Int, code: String?)
  /// Brak połączenia albo limit czasu.
  case failed
}

/// Transport: metoda, ścieżka pod `/api/multiplayer/`, ciało JSON (POST), wynik raz.
public protocol MultiplayerTransport {
  func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void)
}

/// Transport, który oddaje też ciało odpowiedzi innej niż 200 (np. 409 `reconfirm-required` niesie tekst po
/// maskowaniu i znak drugiej zgody). Transport bez tej zdolności daje ciało nil.
public protocol MultiplayerBodyTransport: MultiplayerTransport {
  func callWithBody(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult, Data?) -> Void)
}

/// `LocalHTTP` na port usługi czytany przy każdym żądaniu; wynik na wątek główny.
public final class LocalMultiplayerTransport: MultiplayerBodyTransport {
  /// Limit trasy, która odpowiada z samego tego Maca.
  public static let timeoutMs = 5_000
  /// Limit trasy, której odpowiedź czeka na drugi Mac (`peerWaitRoutes`): usługa czeka na niego do 15 s, a klient
  /// dłużej, więc milczący drugi Mac kończy się prawdziwym zdaniem („can’t be reached yet”), nigdy „modularOS didn’t
  /// answer”. W tym czasie przycisk mówi „Connecting…”. Relację z limitami usługi pilnuje jej test `peer-wait.test.ts`.
  public static let peerWaitTimeoutMs = 20_000
  /// Trasy, które czekają na drugi Mac 15 s (metoda i ścieżka jak w rejestrze usługi). Trasy `own/{id}/…` też na niego
  /// czekają, ale usługa ma dla nich krótki limit (3 s) i mieszczą się w `timeoutMs`. Etap 5: `peers/nearby` pyta
  /// kilka Maców naraz (klucz, potem wizytówka: do 2 × 2,5 s), `peers/invite` z tożsamością dowodzi klucza do 3 s dłużej;
  /// `peers/identity`, `peers/confirm` i `peers/confirm-key` z dowodem klucza (3 s) mieszczą się w `timeoutMs`.
  public static let peerWaitRoutes: Set<String> = ["POST peers/invite", "POST peers/join", "POST peers/accept", "POST peers/nearby"]

  /// Limit dla jednego wywołania (ścieżka pod `/api/multiplayer/`, bez zapytania).
  public static func limitMs(method: String, path: String) -> Int {
    let bare = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
    return peerWaitRoutes.contains("\(method) \(bare)") ? peerWaitTimeoutMs : timeoutMs
  }

  private let port: () -> Int
  private let http: LocalHTTP

  public init(port: @escaping () -> Int, http: LocalHTTP = .shared) {
    self.port = port
    self.http = http
  }

  public func call(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult) -> Void) {
    callWithBody(method: method, path: path, body: body) { r, _ in done(r) }
  }

  public func callWithBody(method: String, path: String, body: Data?, done: @escaping (MultiplayerCallResult, Data?) -> Void) {
    var headers = ["X-MC-Dock": "1"]
    if body != nil { headers["Content-Type"] = "application/json" }
    http.request(method: method, port: port(), path: MultiplayerClient.prefix + path, headers: headers, body: body,
                 timeoutMs: Self.limitMs(method: method, path: path)) { r in
      let out: MultiplayerCallResult
      var raw: Data?
      switch r {
      case let .response(200, data): out = .ok(data); raw = data
      case let .response(status, data): out = .refused(status: status, code: MultiplayerDecode.errorCode(data)); raw = data
      case .failed: out = .failed
      }
      DispatchQueue.main.async { done(out, raw) }
    }
  }
}

public final class MultiplayerClient {
  public static let prefix = "/api/multiplayer/"
  private let transport: MultiplayerTransport

  public init(transport: MultiplayerTransport) { self.transport = transport }

  // MARK: odczyty

  public func status(_ done: @escaping (Result<MultiplayerStatus, MultiplayerCallError>) -> Void) {
    get("status", MultiplayerDecode.status, done)
  }

  public func peers(_ done: @escaping (Result<[MultiplayerPeer], MultiplayerCallError>) -> Void) {
    get("peers", MultiplayerDecode.peers, done)
  }

  // MARK: parowanie

  /// `tsLogin` (etap 5) = konto Tailscale, które aplikacja potwierdziła (`tailscale whois`) dla Maca z listy tej samej
  /// sieci: usługa najpierw dowodzi klucza pod tym adresem, a jego odpowiedź „Connect” robi parę aktywną bez kodu.
  public func invite(address: String, displayName: String, tsLogin: String? = nil, _ done: @escaping (MultiplayerCallResult) -> Void) {
    var body: [String: Any] = ["address": address, "displayName": displayName]
    if let tsLogin { body["identity"] = "tailscale"; body["tsLogin"] = tsLogin }
    post("peers/invite", body, done)
  }

  /// Etap 5: które Maki z listy tej samej sieci odpowiadają jako modularOS (`peers/nearby`; nic nie zapisuje).
  public func nearby(addresses: [String], _ done: @escaping (Result<[MPNearbyAnswer], MultiplayerCallError>) -> Void) {
    post("peers/nearby", ["addresses": addresses]) { r in
      switch r {
      case let .ok(d):
        if let v = MPNearbyAnswer.decodeList(d) { done(.success(v)) } else { done(.failure(.badShape)) }
      case let .refused(s, c): done(.failure(.refused(status: s, code: c)))
      case .failed: done(.failure(.unreachable))
      }
    }
  }

  /// Etap 5: jaki klucz odpowiada teraz pod adresem pary (`peers/identity`); nil = brak dowodu (starsza wersja, brak
  /// odpowiedzi).
  public func identity(peerId: String, _ done: @escaping (Result<String?, MultiplayerCallError>) -> Void) {
    post("peers/identity", ["peerId": peerId]) { r in
      switch r {
      case let .ok(d):
        let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        guard let o, o["ok"] as? Bool == true else { done(.failure(.badShape)); return }
        done(.success(o["proven"] as? Bool == true ? o["keyId"] as? String : nil))
      case let .refused(s, c): done(.failure(.refused(status: s, code: c)))
      case .failed: done(.failure(.unreachable))
      }
    }
  }

  /// `keyId` = klucz, którego słowa człowiek właśnie widział.
  public func accept(peerId: String, keyId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/accept", ["peerId": peerId, "keyId": keyId], done)
  }

  public func decline(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/decline", ["peerId": peerId], done)
  }

  public func remove(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/remove", ["peerId": peerId], done)
  }

  /// `tsLogin` (etap 5, za flagą `multiplayer.tailscaleIdentity`): konto, które dał `tailscale whois` adresu pary;
  /// usługa porówna je z loginem pary i dowiedzie klucza pod adresem (409 `identity-unconfirmed` = nic się nie zmieniło,
  /// wraca porównanie kodu). Bez niego jak dotąd.
  public func confirmKey(peerId: String, keyId: String, tsLogin: String? = nil, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/confirm-key", Self.withIdentity(["peerId": peerId, "keyId": keyId], tsLogin), done)
  }

  /// Strona zapraszająca: kod drugiej strony zgadza się (`keyId` klucza, którego słowa pokazano). `tsLogin` jak wyżej.
  public func confirmPair(peerId: String, keyId: String, tsLogin: String? = nil, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/confirm", Self.withIdentity(["peerId": peerId, "keyId": keyId], tsLogin), done)
  }

  static func withIdentity(_ body: [String: Any], _ tsLogin: String?) -> [String: Any] {
    guard let tsLogin else { return body }
    var b = body
    b["identity"] = "tailscale"
    b["tsLogin"] = tsLogin
    return b
  }

  // MARK: link z zaproszeniem (tworzenie i dołączenie tylko z procesu aplikacji, jak każde podniesienie zaufania)

  /// Nowy jednorazowy link dla jednej osoby (`peers/link`); działa raz i wygasa po dobie, sekret jest w odpowiedzi
  /// tylko ten jeden raz.
  /// `forLogin` (etap 5): link dla jednego konta Tailscale; jego prośba o parę wchodzi tu bez drugiego kliknięcia.
  public func link(forLogin: String? = nil, _ done: @escaping (Result<MultiplayerLinkMade, MultiplayerCallError>) -> Void) {
    post("peers/link", forLogin.map { ["forLogin": $0] } ?? [:]) { r in
      switch r {
      case let .ok(d):
        if let v = MultiplayerLinkMade.decode(d) { done(.success(v)) } else { done(.failure(.badShape)) }
      case let .refused(s, c): done(.failure(.refused(status: s, code: c)))
      case .failed: done(.failure(.unreachable))
      }
    }
  }

  /// Wszystkie otwarte linki przestają działać (obniżenie zaufania).
  public func revokeLinks(_ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/links/revoke", [:], done)
  }

  /// Dołączenie linkiem innego Maca (`peers/join`): zwykłe zaproszenie z sekretem linku. Odmowy: 409 `link-used`,
  /// `link-expired`, `link-invalid`, `update-needed` (tamten Mac potrzebuje aktualizacji), `own-link`; 400 `bad-link`.
  public func join(link: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/join", ["link": link], done)
  }

  // MARK: osoby: pauza (obniżenie), wznowienie i wyłącznik próśb (włączenie tylko z procesu aplikacji)

  public func pause(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/pause", ["peerId": peerId], done)
  }

  public func resume(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/resume", ["peerId": peerId], done)
  }

  /// Jedyny wyłącznik próśb i zaproszeń od osób (`acceptRequests`).
  public func setAcceptRequests(_ on: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("settings", ["acceptRequests": on], done)
  }

  // MARK: rola „takes prompts from” i przełącznik (podniesienie zaufania tylko stąd, z procesu aplikacji)

  /// Nadanie roli: `keyId` klucza, którego słowa pokazano przy uzbrojeniu.
  public func grantOwn(peerId: String, keyId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/own", ["peerId": peerId, "keyId": keyId, "on": true], done)
  }

  /// Zdjęcie roli (obniżenie zaufania, bez pytania).
  public func dropOwn(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("peers/own", ["peerId": peerId, "on": false], done)
  }

  /// Oddanie roli, którą ten Mac trzyma na tamtym (`own/{id}/revoke`, puste ciało): obniżenie zaufania.
  public func revokeOwn(peerId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("own/\(peerId)/revoke", [:], done)
  }

  public func setOwnControl(_ on: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("settings", ["ownControl": on], done)
  }

  // MARK: szkic odpowiedzi agenta (`inbox/{id}/draft*`): tylko proces aplikacji, nic nie wychodzi z Maca

  /// Start (albo ponowny start) szkicu po kliknięciu człowieka; `contentHash` = znak karty, którą człowiek widział.
  public func startDraft(taskId: String, contentHash: String, _ done: @escaping (Result<MPAnswerDraft, MultiplayerCallError>) -> Void) {
    post("inbox/\(taskId)/draft", ["contentHash": contentHash]) { Self.draftResult($0, done) }
  }

  /// Stan szkicu (404 `no-draft`: szkicu nie ma albo zniknął razem z prośbą).
  public func draft(taskId: String, _ done: @escaping (Result<MPAnswerDraft, MultiplayerCallError>) -> Void) {
    get("inbox/\(taskId)/draft", MPAnswerDraft.decodeBody, done)
  }

  /// Zatrzymanie pisania szkicu (proces wykonawcy kończy się, szkic czyta `stopped`).
  public func stopDraft(taskId: String, _ done: @escaping (Result<MPAnswerDraft, MultiplayerCallError>) -> Void) {
    post("inbox/\(taskId)/draft/stop", [:]) { Self.draftResult($0, done) }
  }

  /// Odrzucenie szkicu (znika z pamięci usługi).
  public func discardDraft(taskId: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("inbox/\(taskId)/draft/discard", [:], done)
  }

  private static func draftResult(_ r: MultiplayerCallResult, _ done: (Result<MPAnswerDraft, MultiplayerCallError>) -> Void) {
    switch r {
    case let .ok(d):
      if let v = try? MPAnswerDraft.decodeBody(d) { done(.success(v)) } else { done(.failure(.badShape)) }
    case let .refused(s, c): done(.failure(.refused(status: s, code: c)))
    case .failed: done(.failure(.unreachable))
    }
  }

  // MARK: wątek rozmowy (People pod wcięciem): jeden odczyt na cały wątek, wklejka odpowiedzi do własnej sesji

  /// Rozmowa z parą `peerId` (`GET thread/{peerId}`, usługa składa ją ze skrzynek obu kierunków; domyślnie 40 ostatnich
  /// wymian). 404 `unknown-peer`: pary nie ma i nie było wymian.
  public func thread(peerId: String, limit: Int? = nil, _ done: @escaping (Result<MPThread, MultiplayerCallError>) -> Void) {
    let q = limit.map { "?limit=\(min(100, max(1, $0)))" } ?? ""
    get("thread/\(peerId)\(q)", MultiplayerDecode.thread, done)
  }

  /// Odpowiedź wysłanej wiadomości do własnej sesji `sid` tego Maca (`POST outbox/{id}/give`): wklejona jako dane, bez
  /// Entera; tylko z procesu aplikacji po kliknięciu człowieka. Odmowy: 409 `no-answer`, `not-own-session`, `busy`,
  /// `terminal-app`, `codex`, `refused`, `unsure`; 404 `unknown-task`, `unknown-session`.
  public func give(taskId: String, sid: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("outbox/\(taskId)/give", ["sid": sid], done)
  }

  // MARK: prośby agentów tego Maca (etap 4, `/ask`)

  /// „Send” przy prośbie agenta (`POST agent/ask/{id}/send`): usługa jeszcze raz sprawdza treść; `confirm` z wiersza
  /// wątku, gdy coś zamaskowano. Tylko z procesu aplikacji po kliknięciu człowieka.
  public func agentAskSend(id: String, confirm: String?, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("agent/ask/\(id)/send", confirm.map { ["confirm": $0] } ?? [:], done)
  }

  /// „Not now” przy prośbie agenta (`POST agent/ask/{id}/decline`): sesja milczy chwilę.
  public func agentAskDecline(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("agent/ask/\(id)/decline", [:], done)
  }

  /// Ile próśb agentów tego Maca czeka na „Send” (`GET board`, pole `asksWaiting`; usługa bez pola = 0) i do których
  /// par (`asksWaitingPeers`; bez pola = żadnej). Licznik na ikonie w pasku menu i kropka przy osobie w kolumnie People.
  public func asksWaiting(_ done: @escaping (Result<MPAsksWaiting, MultiplayerCallError>) -> Void) {
    get("board", { d in
      guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], o["ok"] as? Bool == true else {
        throw MultiplayerCallError.badShape
      }
      let peers = ((o["asksWaitingPeers"] as? [Any]) ?? []).compactMap { $0 as? String }
      return MPAsksWaiting(count: max(0, (o["asksWaiting"] as? Int) ?? 0), peers: Set(peers))
    }, done)
  }

  /// „Install /ask”: pytania agentów tego Maca włączone albo wyłączone (`POST agent/settings`).
  public func agentAsks(on: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    post("agent/settings", ["agentAsks": on], done)
  }

  // MARK: transport

  private func get<T>(_ path: String, _ decode: @escaping (Data) throws -> T,
                      _ done: @escaping (Result<T, MultiplayerCallError>) -> Void) {
    transport.call(method: "GET", path: path, body: nil) { r in
      switch r {
      case let .ok(d):
        if let v = try? decode(d) { done(.success(v)) } else { done(.failure(.badShape)) }
      case let .refused(s, c): done(.failure(.refused(status: s, code: c)))
      case .failed: done(.failure(.unreachable))
      }
    }
  }

  func call(_ method: String, _ path: String, _ body: [String: Any], _ done: @escaping (MultiplayerCallResult) -> Void) {
    post(path, body, done)
  }

  func read<T>(_ path: String, _ decode: @escaping (Data) throws -> T, _ done: @escaping (Result<T, MultiplayerCallError>) -> Void) {
    get(path, decode, done)
  }

  /// POST z ciałem odpowiedzi także przy odmowie (gdy transport je zna).
  func callWithBody(_ method: String, _ path: String, _ body: [String: Any], _ done: @escaping (MultiplayerCallResult, Data?) -> Void) {
    guard let d = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { done(.failed, nil); return }
    if let t = transport as? MultiplayerBodyTransport {
      t.callWithBody(method: method, path: path, body: d, done: done)
    } else {
      transport.call(method: method, path: path, body: d) { done($0, nil) }
    }
  }

  private func post(_ path: String, _ body: [String: Any], _ done: @escaping (MultiplayerCallResult) -> Void) {
    guard let d = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { done(.failed); return }
    transport.call(method: "POST", path: path, body: d, done: done)
  }
}

public enum MultiplayerCallError: Error, Equatable, Sendable {
  case refused(status: Int, code: String?)
  case unreachable
  case badShape
}

/// Etap 5: odpowiedź `peers/nearby` dla jednego adresu.
public struct MPNearbyAnswer: Equatable, Sendable {
  public enum State: String, Sendable { case modularos, older, none }
  public let address: String
  public let state: State
  public let keyId: String?

  public init(address: String, state: State, keyId: String? = nil) { self.address = address; self.state = state; self.keyId = keyId }

  static func decodeList(_ d: Data) -> [MPNearbyAnswer]? {
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], o["ok"] as? Bool == true,
          let list = o["nearby"] as? [[String: Any]] else { return nil }
    return list.compactMap { e in
      guard let a = e["address"] as? String, let st = (e["state"] as? String).flatMap(State.init(rawValue:)) else { return nil }
      return MPNearbyAnswer(address: a, state: st, keyId: e["keyId"] as? String)
    }
  }
}

/// Etap 4: prośby agentów tego Maca czekające na „Send” (`GET board`): ile i do których par.
public struct MPAsksWaiting: Equatable, Sendable {
  public var count: Int
  public var peers: Set<String>
  public init(count: Int, peers: Set<String> = []) { self.count = count; self.peers = peers }
}
