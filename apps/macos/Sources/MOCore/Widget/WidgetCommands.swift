// Akcje karty i wierszy widgetu (R2, kontrakt core ↔ widget 14.11): HTTP do demona, `X-MC-Dock: 1`, JSON.
//   · `POST /api/pin {id, pinned?, bell?}` — pinezka i dzwonek (D6), demon trzyma je po sessionId;
//   · `POST /api/answer {id, option | text, requestId?}` — wybór opcji (indeks od 0; tablica indeksów przy wyborze
//     wielokrotnym) albo tekst z dyktowania; demon wpisuje przez input-service jak tablica i rejestruje widza, żeby
//     pytanie nie było zwalniane;
//   · `POST /api/permission {id, allow, requestId?}` — „Allow / Deny” (D9);
//   · `POST /api/focus-tab {tabId}` — plugin otwiera tab na najpilniejszym agencie (D4);
//   · sprzątanie (16.11): `POST /api/dismiss {id}` — „×” chowa wiersz do nowej aktywności; `POST /api/tidy {scope:"finished"}`
//     — „Clear finished” chowa skończonych i bezczynnych (odpowiedź: `ids` schowanych).
// `POST /api/focus {id}` jest w `AgentFocus` (UX1 P1). Czysta logika (ciała, wyniki, zdania) + klient z wstrzykiwanym
// `Post` (testy bez sieci). Zasada: nieaktualna akcja nie jest wysyłana i kończy się jedną szarą linią
// („Question changed — nothing was sent.”), a nie cichą porażką.
import Foundation

/// Wynik akcji.
public enum WidgetCommandOutcome: Equatable, Sendable {
  case ok
  /// Demon odmówił z powodem dla człowieka (jedno zdanie).
  case refused(String)
  /// Brak trasy (stary demon): akcja tylko w terminalu.
  case unsupported
  case unreachable
}

public enum WidgetCommands {
  public static let pinPath = "/api/pin"
  public static let answerPath = "/api/answer"
  public static let permissionPath = "/api/permission"
  public static let focusTabPath = "/api/focus-tab"
  /// R3 (kontrakt §4.1): skupienie, „obejrzane” końca workflowu, zamknięcie karty powrotu, Stop turn.
  public static let focusModePath = "/api/focus-mode"
  public static let workflowSeenPath = "/api/workflow-ends/seen"
  public static let awayAckPath = "/api/away/ack"
  public static let interruptPath = "/api/interrupt"
  /// Sprzątanie (16.11): „×” na wierszu i „Clear finished” pod listą.
  public static let dismissPath = "/api/dismiss"
  public static let tidyPath = "/api/tidy"
  /// FOLLOW (§6.2): jeden zbiór śledzonych, czyszczenie, skok do grupy kropki.
  public static let followPath = "/api/follow"
  public static let followClearPath = "/api/follow/clear"
  public static let focusGroupPath = "/api/focus-group"
  /// „Hide” przy wcięciu: wyciszenie dźwięku alarmu i banera sesji ukrytego agenta (tylko aplikacja).
  public static let mutePath = "/api/agents/mute"
  public static let pinnedStaysText = "Followed agents stay on the list."
  public static let stillWorkingText = "Still working — nothing was hidden."
  public static let tabGoneText = "Tab is gone."
  public static let notWorkingText = "Not working anymore."
  public static let timeoutMs = 4_000

  public static let staleText = "Question changed — nothing was sent."
  public static let notWaitingText = "This agent isn't waiting anymore."
  public static let multiPartText = "Several questions — answer in the terminal."
  public static let pinLimitText = "Up to 5 pinned agents."
  public static let unsupportedText = "Answer in the terminal."
  /// Sesja Codexa nie przyjmuje odpowiedzi z widgetu.
  public static let unsupportedCodexText = "Answer in Codex."
  public static let failedText = "Couldn't send. Try the terminal."
  public static let noTabText = "No terminal in this tab."
  /// 403 `agent-caller`: peer guard wziął aplikację za agenta — dziś już tylko, gdy aplikację uruchomił
  /// proces agenta (pid aplikacji z odziedziczonym env przepuszcza demon jako nadzorcę).
  public static let agentCallerText = "modularOS was started from an agent's terminal. Quit and open it again from the Dock or Finder."
  /// 403 `peer-unknown`: demon nie ustalił, kto wysłał akcję (zniknął klient, zawiodła identyfikacja).
  public static let peerUnknownText = "Couldn't confirm this came from you. Try again."

  static func json(_ o: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
  }

  public static func pinBody(agentId: String, pinned: Bool? = nil, bell: Bool? = nil) -> Data {
    var o: [String: Any] = ["id": agentId]
    if let pinned { o["pinned"] = pinned }
    if let bell { o["bell"] = bell }
    return json(o)
  }

  /// Wybór opcji: jedna = indeks, kilka = tablica indeksów (rosnąco, bez powtórek). `viewerId` (R3 S6) odnawia lease
  /// widza widgetu u demona.
  public static func answerBody(agentId: String, options: [Int], requestId: String? = nil,
                                viewerId: String? = nil) -> Data {
    let sorted = Array(Set(options)).sorted()
    var o: [String: Any] = ["id": agentId]
    o["option"] = sorted.count == 1 ? sorted[0] as Any : sorted as Any
    if let requestId { o["requestId"] = requestId }
    if let viewerId { o["viewerId"] = viewerId }
    return json(o)
  }

  /// Tekst z dyktowania.
  public static func answerBody(agentId: String, text: String, requestId: String? = nil, viewerId: String? = nil) -> Data {
    var o: [String: Any] = ["id": agentId, "text": text]
    if let requestId { o["requestId"] = requestId }
    if let viewerId { o["viewerId"] = viewerId }
    return json(o)
  }

  public static func permissionBody(agentId: String, allow: Bool, requestId: String? = nil,
                                    viewerId: String? = nil) -> Data {
    var o: [String: Any] = ["id": agentId, "allow": allow]
    if let requestId { o["requestId"] = requestId }
    if let viewerId { o["viewerId"] = viewerId }
    return json(o)
  }

  public static func focusModeBody(tabId: String, on: Bool) -> Data { json(["tabId": tabId, "on": on]) }
  public static func workflowSeenBody(id: String, via: WidgetWorkflowEndVia) -> Data { json(["id": id, "via": via.rawValue]) }
  public static func awayAckBody(id: String) -> Data { json(["id": id]) }
  public static func interruptBody(agentId: String) -> Data { json(["id": agentId]) }
  public static func dismissBody(agentId: String) -> Data { json(["id": agentId]) }
  public static func tidyBody(projectId: String? = nil) -> Data {
    var o: [String: Any] = ["scope": "finished"]
    if let projectId, !projectId.isEmpty { o["projectId"] = projectId }
    return json(o)
  }
  public static func followBody(id: String, on: Bool) -> Data { json(["id": id, "on": on]) }
  public static func followClearBody() -> Data { json([:]) }
  public static func focusGroupBody(id: String) -> Data { json(["id": id]) }
  public static func muteBody(sessionId: String, on: Bool) -> Data { json(["sessionId": sessionId, "on": on]) }

  /// Pozycje Follow z odpowiedzi `POST /api/follow` (`items: [{key, at}]`); zły kształt = nil.
  public static func followItems(_ body: Data) -> [String]? {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    return (o?["items"] as? [Any])?.compactMap { ($0 as? [String: Any])?["key"] as? String }
  }

  /// Identyfikatory schowanych wierszy z odpowiedzi `POST /api/tidy` (pobłażliwie: zły kształt = pusta lista).
  public static func tidyIds(_ body: Data) -> [String] {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    return (o?["ids"] as? [Any])?.compactMap { $0 as? String } ?? []
  }

  public static func focusTabBody(tabId: String) -> Data { json(["tabId": tabId]) }

  public static let typedNotSentText = "Typed, not sent — press Enter in the terminal."
  public static let busyText = "Agent is busy — nothing was sent."
  public static let draftText = "Unsent draft in the terminal — nothing was sent."
  public static let planText = "Review the plan in the terminal."
  public static let pinNoSessionText = "Can't pin yet — no session."
  public static let goneText = "This agent is gone."

  /// Powody odmowy InputService, przy których agent jest zajęty (spróbuj za chwilę).
  static let busyReasons: Set<String> = ["busy", "not-idle", "pending", "unstable", "rate-limited", "not-ready"]

  /// Odmowa wpisania tekstu przez InputService (`via: "terminal"`) → jedno zdanie. `typed-not-submitted` = tekst
  /// stoi w edytorze terminala, ale nie poszedł do agenta.
  static func inputRefusalText(outcome: String?, reason: String?) -> String {
    if outcome == "typed-not-submitted" { return typedNotSentText }
    if let reason, busyReasons.contains(reason) { return busyText }
    if reason == "draft" { return draftText }
    if reason == "unknown-target" || reason == "no-session" { return goneText }
    return failedText
  }

  /// Odpowiedź demona → wynik. 200 z `ok: false` (tekst z dyktowania przez InputService: busy, szkic, nie zatwierdzony)
  /// = odmowa, nie sukces; 409 = zmienione pytanie / limit pinów / agent już nie czeka; 404 z kodem = agent nie czeka
  /// albo zniknął; 404 bez kodu, 405, 501 = stary demon bez trasy; brak statusu = brak połączenia.
  public static func outcome(status: Int?, body: Data, path: String) -> WidgetCommandOutcome {
    guard let status else { return .unreachable }
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let viaTerminal = (o?["via"] as? String) == "terminal"
    if status == 200 {
      guard (o?["ok"] as? Bool) == false else { return .ok }
      return .refused(viaTerminal ? inputRefusalText(outcome: o?["outcome"] as? String, reason: o?["reason"] as? String)
                                  : failedText)
    }
    let code = (o?["code"] as? String) ?? (o?["error"] as? String) ?? (o?["result"] as? String)
    let tab = path == focusTabPath
    let pin = path == pinPath
    if status == 405 || status == 501 { return .unsupported }
    // Peer guard: zdanie z prawdziwym powodem zamiast „Couldn't send”.
    if status == 403, code == "agent-caller" { return .refused(agentCallerText) }
    if status == 403, code == "peer-unknown" { return .refused(peerUnknownText) }
    // R3 (kontrakt §4.1): `unknown-tab` / `no-tabs` (404) → tab zniknął; 409 przy skupieniu też.
    if path == focusModePath, status == 404 || status == 409 {
      if code == nil || code == "not found" || code == "not-found" { return .unsupported }
      return .refused(tabGoneText)
    }
    // FOLLOW (§6.2): 409 `limit` = jedno zdanie o limicie; `unknown`/`unknown-group` = pozycja zniknęła; brak trasy =
    // stary demon. Reszta odmów: „Couldn't change Following.”.
    if path == followPath || path == followClearPath {
      if status == 404, code == nil || code == "not found" || code == "not-found" { return .unsupported }
      if code == "limit" { return .refused(WidgetFollowCopy.limitText) }
      if status == 404 || code == "unknown" { return .refused(WidgetFollowCopy.goneText) }
      return .refused(WidgetFollowCopy.failedText)
    }
    if path == focusGroupPath, status == 404 {
      if code == nil || code == "not found" || code == "not-found" { return .unsupported }
      return .refused(WidgetFollowCopy.goneText)
    }
    // Sprzątanie: 409 pinned/working → jedno zdanie; 404 `unknown` = wiersza już nie ma na liście (cel osiągnięty).
    if path == dismissPath || path == tidyPath {
      if status == 404 { return code == "unknown" ? .ok : .unsupported }
      if status == 409 { return .refused(code == "pinned" ? pinnedStaysText : code == "working" ? stillWorkingText : failedText) }
    }
    if path == interruptPath, status == 409 || status == 404 {
      if status == 404, code == nil || code == "not found" || code == "not-found" { return .unsupported }
      return .refused(notWorkingText)
    }
    if viaTerminal { return .refused(inputRefusalText(outcome: o?["outcome"] as? String, reason: o?["reason"] as? String)) }
    if code == "limit" { return .refused(pinLimitText) }
    if code == "multi-part" { return .refused(multiPartText) }
    if code == "plan-in-terminal" { return .refused(planText) }
    if pin, code == "no-session" { return .refused(pinNoSessionText) }
    if status == 410 || code == "not-waiting" || code == "not-a-question" || code == "gone" {
      return .refused(tab ? noTabText : notWaitingText)
    }
    if code == "truncated" { return .refused(WidgetPermission.tooLongCodexText) }
    if status == 409 || code == "stale" || code == "changed" { return .refused(staleText) }
    if status == 404 {
      // Stary demon bez trasy odpowiada 404 bez kodu (albo „not found”).
      if code == nil || code == "not found" || code == "not-found" { return .unsupported }
      if pin { return .refused(goneText) }
      return .refused(tab ? noTabText : notWaitingText)
    }
    return .refused(failedText)
  }

  /// Zdanie do karty / wiersza Glauki; nil = bez komunikatu. `codex`: akcja dotyczyła sesji Codexa.
  public static func text(_ o: WidgetCommandOutcome, codex: Bool = false) -> String? {
    switch o {
    case .ok: return nil
    case let .refused(t): return t
    case .unsupported: return codex ? unsupportedCodexText : unsupportedText
    case .unreachable: return AgentFocus.unreachableText
    }
  }
}

/// Klient akcji; `done` na wątku, na którym `Post` je woła (żywy: główny).
public final class WidgetCommandClient {
  private let post: AgentFocusClient.Post

  public init(post: @escaping AgentFocusClient.Post) { self.post = post }

  /// Żywe żądania przez `LocalHTTP` (port czytany przy każdym kliknięciu), wynik na wątku głównym.
  public static func live(port: @escaping () -> Int) -> WidgetCommandClient {
    WidgetCommandClient { path, body, done in
      LocalHTTP.shared.request(method: "POST", port: port(), path: path,
                               headers: ["X-MC-Dock": "1", "Content-Type": "application/json"], body: body,
                               timeoutMs: WidgetCommands.timeoutMs) { r in
        DispatchQueue.main.async {
          switch r {
          case let .response(status, data): done(status, data)
          case .failed: done(nil, Data())
          }
        }
      }
    }
  }

  private func send(_ path: String, _ body: Data, _ done: @escaping (WidgetCommandOutcome) -> Void) {
    post(path, body) { status, data in done(WidgetCommands.outcome(status: status, body: data, path: path)) }
  }

  public func pin(agentId: String, pinned: Bool? = nil, bell: Bool? = nil, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.pinPath, WidgetCommands.pinBody(agentId: agentId, pinned: pinned, bell: bell), done)
  }

  /// `viewerId` lease widza widgetu (R3 S6), dołączany do odpowiedzi i zgód; nil = bez pola.
  public var viewerId: String?

  public func answer(agentId: String, options: [Int], requestId: String?, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.answerPath, WidgetCommands.answerBody(agentId: agentId, options: options, requestId: requestId,
                                                              viewerId: viewerId), done)
  }

  public func answer(agentId: String, text: String, requestId: String?, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.answerPath, WidgetCommands.answerBody(agentId: agentId, text: text, requestId: requestId,
                                                              viewerId: viewerId), done)
  }

  public func permission(agentId: String, allow: Bool, requestId: String?, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.permissionPath, WidgetCommands.permissionBody(agentId: agentId, allow: allow,
                                                                      requestId: requestId, viewerId: viewerId), done)
  }

  public func focusMode(tabId: String, on: Bool, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.focusModePath, WidgetCommands.focusModeBody(tabId: tabId, on: on), done)
  }

  public func workflowSeen(id: String, via: WidgetWorkflowEndVia, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.workflowSeenPath, WidgetCommands.workflowSeenBody(id: id, via: via), done)
  }

  public func awayAck(id: String, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.awayAckPath, WidgetCommands.awayAckBody(id: id), done)
  }

  /// „Stop turn” (Esc do terminala hosta).
  public func interrupt(agentId: String, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.interruptPath, WidgetCommands.interruptBody(agentId: agentId), done)
  }

  /// Sprzątanie: „×” — schowanie wiersza do nowej aktywności agenta.
  public func dismiss(agentId: String, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.dismissPath, WidgetCommands.dismissBody(agentId: agentId), done)
  }

  /// Sprzątanie: „Clear finished”; `done` dostaje wynik i identyfikatory schowanych wierszy. `projectId` = przy filtrze
  /// sprząta tylko ten projekt (FOLLOW §4).
  public func tidy(projectId: String? = nil, done: @escaping (WidgetCommandOutcome, [String]) -> Void) {
    let path = WidgetCommands.tidyPath
    post(path, WidgetCommands.tidyBody(projectId: projectId)) { status, data in
      let o = WidgetCommands.outcome(status: status, body: data, path: path)
      done(o, o == .ok ? WidgetCommands.tidyIds(data) : [])
    }
  }

  /// Lease widza (`POST /api/viewer`); wynik bez znaczenia dla widoku.
  public func viewer(id: String, ready: Bool, done: @escaping (WidgetCommandOutcome) -> Void = { _ in }) {
    send(WidgetLease.path, WidgetLease.body(viewerId: id, ready: ready), done)
  }

  /// FOLLOW: follow / unfollow agenta (id wiersza) albo grupy (`tab:…`, `proj:…`, `agent:…`).
  public func follow(id: String, on: Bool, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.followPath, WidgetCommands.followBody(id: id, on: on), done)
  }

  /// FOLLOW: „Unfollow All”.
  public func followClear(done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.followClearPath, WidgetCommands.followClearBody(), done)
  }

  /// FOLLOW: skok do najpilniejszego agenta grupy (wiersz śledzonej grupy, kropka projektu albo agenta).
  public func focusGroup(id: String, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.focusGroupPath, WidgetCommands.focusGroupBody(id: id), done)
  }

  /// „Hide” / „Show”: wyciszenie albo odciszenie sesji (dźwięk alarmu i baner). Nic nie idzie do agenta.
  public func mute(sessionId: String, on: Bool, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.mutePath, WidgetCommands.muteBody(sessionId: sessionId, on: on), done)
  }

  public func focusTab(tabId: String, done: @escaping (WidgetCommandOutcome) -> Void) {
    send(WidgetCommands.focusTabPath, WidgetCommands.focusTabBody(tabId: tabId), done)
  }
}
