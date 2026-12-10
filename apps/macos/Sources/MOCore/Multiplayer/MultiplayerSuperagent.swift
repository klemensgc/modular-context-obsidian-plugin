import Foundation

// Etap 2: agent, który odpowiada innym (Superagent). Po drugiej stronie pytanie nie trafia do sesji, w której ktoś
// pracuje: odpowiada świeży agent Claude Code, który tylko czyta projekty zaznaczone w „What my agent may read for
// others”. Ten plik: lista projektów z usługi, wywołania tras i zdania stanu (czat: Nora pyta, Sam odpowiada).

/// Wiersz listy „What my agent may read for others” (`GET /api/multiplayer/agent-projects`).
public struct MPAgentProject: Decodable, Equatable, Sendable, Identifiable {
  /// Prawdziwa ścieżka (klucz zmiany); ekran pokazuje `label` i `shown` (`~/…`).
  public var path: String
  public var name: String
  public var label: String
  public var shown: String
  public var on: Bool
  /// false = zaznaczony projekt, którego tablica już nie zna (zostaje do odznaczenia).
  public var known: Bool
  public var id: String { path }

  public init(path: String, name: String, label: String, shown: String, on: Bool, known: Bool = true) {
    self.path = path; self.name = name; self.label = label; self.shown = shown; self.on = on; self.known = known
  }
}

public struct MPAgentProjects: Decodable, Equatable, Sendable {
  public var projects: [MPAgentProject]
  public var ticked: Int
  public init(projects: [MPAgentProject], ticked: Int) { self.projects = projects; self.ticked = ticked }
}

extension MultiplayerDecode {
  public static func agentProjects(_ d: Data) throws -> MPAgentProjects { try JSONDecoder().decode(MPAgentProjects.self, from: d) }
}

extension MultiplayerClient {
  /// Zgoda na agenta, który odpowiada (`always`: także „Always allow” dla tej osoby). Tylko z procesu aplikacji.
  public func allowSuperagent(id: String, contentHash: String, always: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    var b: [String: Any] = ["contentHash": contentHash, "executor": ["kind": "superagent"]]
    if always { b["always"] = true }
    call("POST", "inbox/\(id)/allow", b, done)
  }

  /// „Start an agent”: nowa sesja Claude Code w projekcie dostaje prośbę (propozycja agenta albo zajęta sesja).
  public func startAgent(id: String, contentHash: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "inbox/\(id)/start-agent", ["contentHash": contentHash], done)
  }

  /// Wysyłka odpowiedzi trzymanej do przejrzenia (`answer-ready` → `answered`). Tylko z procesu aplikacji.
  public func sendHeld(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "inbox/\(id)/send", [:], done)
  }

  /// Odpowiedź osoby tutaj na pytanie agenta; agent czyta jeszcze raz z tą odpowiedzią.
  public func ownerReply(id: String, text: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "inbox/\(id)/owner-reply", ["text": text], done)
  }

  /// „Always allow” jednej osoby (włączenie tylko z aplikacji; wyłączenie od razu).
  public func setAlwaysAllow(peerId: String, on: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "peers/always-open", ["peerId": peerId, "on": on], done)
  }

  /// „Hold answers for review” jednej osoby (włączenie od razu; wyłączenie tylko z aplikacji).
  public func setHoldAnswers(peerId: String, on: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "peers/hold", ["peerId": peerId, "on": on], done)
  }

  public func agentProjects(_ done: @escaping (Result<MPAgentProjects, MultiplayerCallError>) -> Void) {
    read("agent-projects", MultiplayerDecode.agentProjects, done)
  }

  /// Zaznaczenie projektu (tylko z aplikacji, liczy się po zapisie) albo odznaczenie (od razu).
  public func setAgentProject(path: String, on: Bool, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "agent-projects", ["project": path, "on": on], done)
  }
}

/// Zdania o agencie, który odpowiada: krótko, jak w czacie.
public enum MPSuperagentText {
  /// Dlaczego agent nie weźmie prośby (karta zamiast „Allow”).
  public static func unavailable(_ why: String?) -> String {
    switch why {
    case "no-projects": return "Your agent has no projects to read yet"
    case "no-claude": return "Your agent needs Claude Code on this Mac"
    case "not-in-beta": return "Your agent can’t answer in this beta"
    default: return "Your agent can’t answer this"
    }
  }

  /// Stan po zgodzie (`stage` usługi) jednym zdaniem.
  public static func stage(_ s: MultiplayerInboxCard.Superagent?) -> String {
    let projects = s?.projects ?? []
    switch s?.stage {
    case "queued"?: return "Your agent will answer in a moment"
    case "working"?: return projects.isEmpty ? "Your agent is reading" : "Your agent is reading \(projects.joined(separator: ", "))"
    case "needs-person"?: return "Your agent says this needs changes"
    case "asks-owner"?: return "Your agent asks you"
    default: return "Your agent is answering"
    }
  }

  /// Po stronie pytającego: gdzie jest agent drugiej osoby (`agent.stage` z `outbox`).
  public static func remote(_ stage: String?, name: String) -> String? {
    switch stage {
    case "queued"?, "working"?: return "\(name)’s agent is answering"
    case "needs-person"?: return "\(name)’s agent passed it to \(name)"
    case "asks-owner"?: return "\(name)’s agent is checking with \(name)"
    default: return nil
    }
  }

  /// Powody końca, które daje agent (karta i wątek).
  public static func failed(_ reason: String?) -> String? {
    switch reason {
    case "secret-blocked"?: return "The answer looked like a secret · nothing went back"
    case "no-agent"?: return "Your agent couldn’t start"
    case "timeout"?: return "Your agent took too long"
    case "too-much-output"?: return "Your agent wrote too much"
    default: return nil
    }
  }
}
