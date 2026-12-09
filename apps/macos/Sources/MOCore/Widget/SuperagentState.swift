// Superagent w widgecie (R3 W2, kontrakt R3 §3.6, §11.3): dekoder pola `superagent` z surowych bajtów
// `GET /api/agents?monitor=1` (mostek W1 → W2 `onSnapshotData`). Kierunek A (WP-MINIMAL-A §4.9): jedna linia
// superagenta 26 pt, jeden stan naraz (odliczanie > przygotowany prompt > limit > spokojny), pierwsza z trzech linii;
// blokada i brak celu to linie AGENTÓW (`agentNotes`, ranga 0). Dziennik decyzji znika z widgetu: zostaje „Show log…”
// w menu linii (`SuperagentLog.lines`, dymek sowy). Dekoder pobłażliwy jak cały MOCore: zły kształt pola = brak pola,
// zły agent albo wpis dziennika = pominięty; brak klucza `superagent` = stary demon (brak UI superagenta).
// Bez AppKit. Czas: ms epoch zegara demona (`now` migawki); przesunięcie zegarów liczy `SuperagentClock`.
import Foundation

public enum SuperagentMode: String, CaseIterable, Equatable, Sendable {
  case prepare, countdown, autopilot

  /// Etykieta w Ustawieniach.
  public var title: String {
    switch self {
    case .prepare: return "Prepare"
    case .countdown: return "Countdown"
    case .autopilot: return "Autopilot"
    }
  }

  /// Jedno zdanie opisu (kontrakt §11.3, dosłownie).
  public var sentence: String {
    switch self {
    case .prepare: return "Glauka writes the next prompt, you press Send."
    case .countdown: return "Sends after a 15-second countdown you can cancel."
    case .autopilot: return "Sends right away. The never-alone list and the 5-prompt limit still stop it."
    }
  }

  /// Wybór trybu na ekranie. W tym wydaniu go nie ma (okno klasyczne ukrywa wiersz trybu): superagent niczego nie
  /// wysyła bez kliknięcia człowieka.
  public static let choiceShown = false

  /// Tryb, który obowiązuje. Bez wyboru na ekranie każdy zapisany tryb (także Countdown albo Autopilot z wcześniejszej
  /// bety) działa jak Prepare; brak zapisu = Prepare.
  public static func effective(_ saved: SuperagentMode?, choiceShown: Bool = SuperagentMode.choiceShown) -> SuperagentMode {
    guard choiceShown, let saved else { return .prepare }
    return saved
  }
}

/// Stan sesji w auto (§3.6). Nieznany napis = `.other` (wiersz zostaje, bez karty).
public enum SuperagentAgentState: String, Equatable, Sendable {
  case needsGoal = "needs-goal", watching, thinking, countdown, prepared, sending, blocked, limit, paused, done, other

  /// Kolejność „najaktywniejszego” (mniej = ważniejszy dla wiersza).
  var rank: Int {
    switch self {
    case .countdown: return 0
    case .prepared: return 1
    case .sending: return 2
    case .blocked: return 3
    case .limit: return 4
    case .needsGoal: return 5
    case .thinking: return 6
    case .watching: return 7
    case .paused: return 8
    case .other: return 9
    case .done: return 10
    }
  }
}

public struct SuperagentPending: Equatable, Sendable {
  public var decisionId: String
  /// `send` | `choose`.
  public var kind: String
  public var text: String?
  public var optionIndex: Int?
  public var optionLabel: String?
  public var why: String
  public var createdAt: Double
  /// Tylko w `countdown`.
  public var fireAt: Double?

  public init(decisionId: String, kind: String = "send", text: String? = nil, optionIndex: Int? = nil,
              optionLabel: String? = nil, why: String = "", createdAt: Double = 0, fireAt: Double? = nil) {
    self.decisionId = decisionId
    self.kind = kind
    self.text = text
    self.optionIndex = optionIndex
    self.optionLabel = optionLabel
    self.why = why
    self.createdAt = createdAt
    self.fireAt = fireAt
  }

  /// Co pójdzie do agenta: prompt albo „Option N: etykieta”.
  public var shown: String {
    if kind == "choose" {
      let n = optionIndex.map { "Option \($0 + 1)" } ?? "Option"
      if let l = optionLabel, !l.isEmpty { return "\(n): \(l)" }
      return n
    }
    return text ?? ""
  }
}

public struct SuperagentBlocked: Equatable, Sendable {
  public var code: String
  /// Gotowe zdanie Glauki (po angielsku, nigdy „X needs you”).
  public var text: String

  public init(code: String, text: String) {
    self.code = code
    self.text = text
  }
}

public struct SuperagentAgent: Equatable, Sendable, Identifiable {
  public var id: String
  public var sessionId: String
  public var name: String
  public var goal: String?
  public var goalAt: Double?
  public var used: Int
  public var max: Int
  public var state: SuperagentAgentState
  public var stateAt: Double
  public var pending: SuperagentPending?
  public var blocked: SuperagentBlocked?

  public init(id: String, sessionId: String = "", name: String = "", goal: String? = nil, goalAt: Double? = nil,
              used: Int = 0, max: Int = 5, state: SuperagentAgentState, stateAt: Double = 0,
              pending: SuperagentPending? = nil, blocked: SuperagentBlocked? = nil) {
    self.id = id
    self.sessionId = sessionId
    self.name = name
    self.goal = goal
    self.goalAt = goalAt
    self.used = used
    self.max = max
    self.state = state
    self.stateAt = stateAt
    self.pending = pending
    self.blocked = blocked
  }

  /// Auto prowadzi teraz tę sesję (obwódka na kropce taba). `done` i `paused` już nie.
  public var driving: Bool {
    switch state {
    case .watching, .thinking, .countdown, .prepared, .sending, .needsGoal: return true
    default: return false
    }
  }
}

public struct SuperagentLogEntry: Equatable, Sendable, Identifiable {
  public var id: String
  public var at: Double
  public var agentId: String?
  public var sessionId: String?
  public var agentName: String
  /// `goal-set|sent|chose|prepared|cancelled|blocked|limit|extended|goal-met|stopped|error`.
  public var kind: String
  public var what: String
  public var why: String
  /// `superagent` | `owner`.
  public var by: String
  public var mode: String
  public var n: Int?

  public init(id: String, at: Double, agentId: String? = nil, sessionId: String? = nil, agentName: String = "",
              kind: String, what: String = "", why: String = "", by: String = "superagent", mode: String = "prepare",
              n: Int? = nil) {
    self.id = id
    self.at = at
    self.agentId = agentId
    self.sessionId = sessionId
    self.agentName = agentName
    self.kind = kind
    self.what = what
    self.why = why
    self.by = by
    self.mode = mode
    self.n = n
  }
}

public struct SuperagentNotice: Equatable, Sendable {
  public var id: String
  public var at: Double
  /// `goal-met|blocked|limit|stopped`.
  public var kind: String
  public var agentId: String?
  public var text: String

  public init(id: String, at: Double, kind: String, agentId: String? = nil, text: String) {
    self.id = id
    self.at = at
    self.kind = kind
    self.agentId = agentId
    self.text = text
  }
}

/// Pole `superagent` (§3.6).
public struct SuperagentView: Equatable, Sendable {
  public var v = 1
  public var mode: SuperagentMode = .prepare
  public var available = false
  /// `no-claude` | `disabled` | `error`; nil = dostępny.
  public var reason: String?
  public var maxAuto = 3
  public var maxPerGoal = 5
  public var countdownMs: Double = 15_000
  public var agents: [SuperagentAgent] = []
  public var log: [SuperagentLogEntry] = []
  public var notice: SuperagentNotice?

  public init(mode: SuperagentMode = .prepare, available: Bool = true, reason: String? = nil,
              agents: [SuperagentAgent] = [], log: [SuperagentLogEntry] = [], notice: SuperagentNotice? = nil) {
    self.mode = mode
    self.available = available
    self.reason = reason
    self.agents = agents
    self.log = log
    self.notice = notice
  }

  public func agent(_ id: String) -> SuperagentAgent? { agents.first { $0.id == id } }

  // MARK: dekoder

  /// Z surowych bajtów odpowiedzi trasy agentów; nil = brak pola (stary demon) albo zły korzeń.
  public static func decode(snapshot data: Data) -> SuperagentView? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    return decode(root["superagent"])
  }

  /// Z obiektu `superagent`; nil = brak albo nie-obiekt.
  public static func decode(_ raw: Any?) -> SuperagentView? {
    guard let o = raw as? [String: Any] else { return nil }
    var s = SuperagentView()
    s.v = jsonInt(o["v"]) ?? 1
    s.mode = SuperagentMode.effective((o["mode"] as? String).flatMap(SuperagentMode.init(rawValue:)))
    s.available = jsonBool(o["available"]) ?? false
    s.reason = o["reason"] as? String
    if let n = jsonInt(o["maxAuto"]), n > 0 { s.maxAuto = n }
    if let n = jsonInt(o["maxPerGoal"]), n > 0 { s.maxPerGoal = n }
    if let n = jsonDouble(o["countdownMs"]), n > 0 { s.countdownMs = n }
    s.agents = (o["agents"] as? [Any] ?? []).compactMap { decodeAgent($0, maxPerGoal: s.maxPerGoal) }
    s.log = (o["log"] as? [Any] ?? []).compactMap(decodeLog)
    s.notice = decodeNotice(o["notice"])
    return s
  }

  static func decodeAgent(_ raw: Any, maxPerGoal: Int) -> SuperagentAgent? {
    guard let a = raw as? [String: Any], let id = a["id"] as? String, !id.isEmpty else { return nil }
    let state = (a["state"] as? String).map { SuperagentAgentState(rawValue: $0) ?? .other } ?? .other
    var pending: SuperagentPending?
    if let p = a["pending"] as? [String: Any], let d = p["decisionId"] as? String, !d.isEmpty {
      pending = SuperagentPending(decisionId: d, kind: (p["kind"] as? String) ?? "send", text: p["text"] as? String,
                                  optionIndex: jsonInt(p["optionIndex"]), optionLabel: p["optionLabel"] as? String,
                                  why: (p["why"] as? String) ?? "", createdAt: jsonDouble(p["createdAt"]) ?? 0,
                                  fireAt: jsonDouble(p["fireAt"]))
    }
    var blocked: SuperagentBlocked?
    if let b = a["blocked"] as? [String: Any], let code = b["code"] as? String {
      blocked = SuperagentBlocked(code: code, text: (b["text"] as? String) ?? "")
    }
    let goal = (a["goal"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    return SuperagentAgent(id: id, sessionId: (a["sessionId"] as? String) ?? "", name: (a["name"] as? String) ?? "",
                           goal: goal, goalAt: jsonDouble(a["goalAt"]), used: max(0, jsonInt(a["used"]) ?? 0),
                           max: jsonInt(a["max"]).flatMap { $0 > 0 ? $0 : nil } ?? maxPerGoal, state: state,
                           stateAt: jsonDouble(a["stateAt"]) ?? 0, pending: pending, blocked: blocked)
  }

  static func decodeLog(_ raw: Any) -> SuperagentLogEntry? {
    guard let e = raw as? [String: Any], let id = e["id"] as? String, let kind = e["kind"] as? String,
          let at = jsonDouble(e["at"]) else { return nil }
    return SuperagentLogEntry(id: id, at: at, agentId: e["agentId"] as? String, sessionId: e["sessionId"] as? String,
                              agentName: (e["agentName"] as? String) ?? "", kind: kind, what: (e["what"] as? String) ?? "",
                              why: (e["why"] as? String) ?? "", by: (e["by"] as? String) ?? "superagent",
                              mode: (e["mode"] as? String) ?? "prepare", n: jsonInt(e["n"]))
  }

  static func decodeNotice(_ raw: Any?) -> SuperagentNotice? {
    guard let n = raw as? [String: Any], let id = n["id"] as? String, let kind = n["kind"] as? String,
          let text = n["text"] as? String else { return nil }
    return SuperagentNotice(id: id, at: jsonDouble(n["at"]) ?? 0, kind: kind, agentId: n["agentId"] as? String, text: text)
  }

  // MARK: pochodne dla mostka

  /// tabId → (fireAt, startedAt) dla tabów z agentem prowadzonym przez auto (`tabOf` = wiersz → tab z migawki).
  public func rings(tabOf: (String) -> String?) -> [String: (fireAt: Double?, startedAt: Double?)] {
    var out: [String: (fireAt: Double?, startedAt: Double?)] = [:]
    for a in agents where a.driving {
      guard let tab = tabOf(a.id) else { continue }
      let counting = a.state == .countdown ? a.pending : nil
      if let prev = out[tab], prev.fireAt != nil, counting?.fireAt == nil { continue }   // odliczanie wygrywa
      out[tab] = (counting?.fireAt, counting?.createdAt)
    }
    return out
  }
}

// MARK: - zegar

/// Przesunięcie zegara demona względem lokalnego (ms): `daemonNow = localNow + offset`.
public struct SuperagentClock: Equatable, Sendable {
  public var offsetMs: Double = 0

  public init(offsetMs: Double = 0) { self.offsetMs = offsetMs }

  /// Z `now` migawki i lokalnej chwili odbioru (ms).
  public init(daemonNow: Double?, localNowMs: Double) {
    offsetMs = daemonNow.map { $0 - localNowMs } ?? 0
  }

  public func daemon(localNowMs: Double) -> Double { localNowMs + offsetMs }
}

// MARK: - linia superagenta (kierunek A)

/// Stan jednej linii superagenta (pierwszy pasujący).
public enum SuperagentLineState: Equatable, Sendable {
  /// „Deck ←” · prompt · „10 s” · Cancel; pasek odliczania na dolnej krawędzi.
  case countdown(agentId: String, name: String, text: String, why: String, decisionId: String, fireAt: Double,
                 startedAt: Double)
  /// „Deck ←” · prompt · Send · Dismiss.
  case prepared(agentId: String, name: String, text: String, why: String, decisionId: String)
  /// „Auto” · „Deck used 5/5” · Continue.
  case limit(agentId: String, name: String, used: Int, max: Int)
  /// „Auto” · „Deck, Migration, Docs” · „2/5” · Stop auto.
  case calm(names: String, counter: String?)

  /// Kolejność agentów jak w demonie: ważność stanu, w odliczaniu najpierw to, które odpali pierwsze.
  static func ordered(_ s: SuperagentView) -> [SuperagentAgent] {
    s.agents.filter { $0.state != .done }.sorted { a, b in
      if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
      if a.state == .countdown, let fa = a.pending?.fireAt, let fb = b.pending?.fireAt, fa != fb { return fa < fb }
      return a.stateAt > b.stateAt
    }
  }

  /// Stan linii; nil = auto nie działa dla nikogo (bez linii).
  public static func make(_ s: SuperagentView) -> SuperagentLineState? {
    let live = ordered(s)
    guard !live.isEmpty else { return nil }
    func name(_ a: SuperagentAgent) -> String { a.name.isEmpty ? "Agent" : a.name }
    if let a = live.first(where: { $0.state == .countdown && $0.pending?.fireAt != nil }), let p = a.pending,
       let f = p.fireAt {
      return .countdown(agentId: a.id, name: name(a), text: p.shown, why: p.why, decisionId: p.decisionId, fireAt: f,
                        startedAt: p.createdAt > 0 ? p.createdAt : f - s.countdownMs)
    }
    if let a = live.first(where: { $0.state == .prepared && $0.pending != nil }), let p = a.pending {
      return .prepared(agentId: a.id, name: name(a), text: p.shown, why: p.why, decisionId: p.decisionId)
    }
    if let a = live.first(where: { $0.state == .limit }) {
      return .limit(agentId: a.id, name: name(a), used: a.used, max: a.max)
    }
    return .calm(names: live.map(name).joined(separator: ", "), counter: live.first.map { "\($0.used)/\($0.max)" })
  }

  /// Decyzja linii (odliczanie / Prepare).
  public var decisionId: String? {
    switch self {
    case let .countdown(_, _, _, _, d, _, _), let .prepared(_, _, _, _, d): return d
    default: return nil
    }
  }

  /// Termin odliczania (ms epoch demona); nil = nie odlicza.
  public var fireAt: Double? {
    if case let .countdown(_, _, _, _, _, f, _) = self { return f }
    return nil
  }

  /// „{name} used {u}/{m}”.
  public static func limitText(name: String, used: Int, max: Int) -> String { "\(name) used \(used)/\(max)" }

  /// Blokada i brak celu jako zdania linii agentów (ranga 0): „Auto paused: wants to run git push”, „No goal yet”.
  public static func agentNotes(_ s: SuperagentView) -> [String: SuperagentAgentNote] {
    var out: [String: SuperagentAgentNote] = [:]
    for a in s.agents {
      switch a.state {
      case .blocked:
        let t = a.blocked?.text ?? ""
        out[a.id] = SuperagentAgentNote(text: t.isEmpty ? "Auto paused" : t, setGoal: false)
      case .needsGoal:
        out[a.id] = SuperagentAgentNote(text: "No goal yet", setGoal: true)
      default:
        break
      }
    }
    return out
  }
}

/// Zdanie linii agenta od superagenta (blokada, brak celu).
public struct SuperagentAgentNote: Equatable, Sendable {
  public var text: String
  /// Akcja tekstowa „Set goal” (otwiera pole celu Glauki).
  public var setGoal: Bool
  public init(text: String, setGoal: Bool) {
    self.text = text
    self.setGoal = setGoal
  }
}

// MARK: - dziennik („Show log…”)

public struct SuperagentLogLine: Equatable, Sendable, Identifiable {
  public var id: String
  /// „14:02”.
  public var when: String
  public var who: String
  public var what: String
  public var why: String
  public var kind: String
  public var byOwner: Bool

  /// „14:02 · Deck · sent · Run the full API… · After the last turn…” (jedna linia; `kind` jako czasownik).
  public var line: String {
    [when, who, verb, what, why].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  public var verb: String {
    switch kind {
    case "goal-set": return "goal"
    case "sent": return "sent"
    case "chose": return "chose"
    case "prepared": return "ready"
    case "cancelled": return "cancelled"
    case "blocked": return "paused"
    case "limit": return "limit"
    case "extended": return "continued"
    case "goal-met": return "goal met"
    case "stopped": return "stopped"
    case "error": return "error"
    default: return kind
    }
  }
}

public enum SuperagentLog {
  /// Linie dziennika: najnowsze najpierw, najwyżej `limit`.
  public static func lines(_ log: [SuperagentLogEntry], limit: Int, timeZone: TimeZone = .current) -> [SuperagentLogLine] {
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_US_POSIX")
    fmt.timeZone = timeZone
    fmt.dateFormat = "HH:mm"
    return log.sorted { $0.at > $1.at }.prefix(limit).map { e in
      SuperagentLogLine(id: e.id, when: fmt.string(from: Date(timeIntervalSince1970: e.at / 1000)),
                        who: e.agentName, what: e.what, why: e.why, kind: e.kind, byOwner: e.by == "owner")
    }
  }

  /// Zdanie, gdy planer jest niedostępny.
  public static func unavailableSentence(_ reason: String?) -> String {
    switch reason {
    case "no-claude": return "Auto needs Claude Code on this Mac."
    case "disabled": return "Auto is turned off."
    default: return "Auto can't think right now."
    }
  }
}
