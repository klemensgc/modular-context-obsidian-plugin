// Trasy superagenta i rozmowy z Glauką po stronie widgetu (R3 W2, kontrakt R3 §4.2, §11.2–11.3):
// ciała żądań, odpowiedzi → model albo JEDNO zdanie po angielsku, odczyt i zapis ustawień (`/api/superagent/settings`)
// oraz plan rozmowy `POST /api/commander/plan {message, mode, persona:"glauka", aboutId?}` z opcjonalną propozycją celu
// (`plan.goal`). Nagłówki jak komendant (`LocalDaemonPoster`: `X-MC-Dock: 1`, JSON, bez `Origin`), bez ponawiania.
// Propozycje z planu (wysyłka, cel) NIGDY nie są wykonywane bez kliknięcia — tu są tylko dane i trasy.
// Widget nie czyta kroniki bezpośrednio (§8.6): kontekst kroniki dokłada demon do planu z `persona:"glauka"`.
// Bez AppKit; transport wstrzykiwany (`DaemonPoster`, atrapa w testach).
// WP-GLAUKA-ROZMOWA §4–§5: plan niesie też `conversationId` (wątek per powierzchnia) i `surface:"widget"`; odpowiedź
// nowego demona ma pole `glauka` (krótkie `say` do przeczytania, `points` na ekran, `suggestions` = akcje z rozmowy,
// `lang` = język pytania); po wykonaniu akcji klient zgłasza ją `POST /api/glauka/did` (dziennik i wątek demona).
// Stary demon: brak pola `glauka` = dotychczasowe `reply` i `deliveries`; brak trasy `did` = klient pomija.
import Foundation

/// Trasy §4.2 (te, które woła widget).
public enum SuperagentRoute: String, CaseIterable, Sendable {
  case auto = "/api/superagent/auto"
  case goal = "/api/superagent/goal"
  case send = "/api/superagent/send"
  case cancel = "/api/superagent/cancel"
  case extend = "/api/superagent/extend"
  case stop = "/api/superagent/stop"
  case log = "/api/superagent/log"
  case settings = "/api/superagent/settings"
}

/// Wynik trasy superagenta: ok z ciałem albo odmowa jednym zdaniem (nic nie wysłano).
public enum SuperagentOutcome: Equatable, Sendable {
  case ok([String: SuperagentJSON])
  case refused(String)

  public var sentence: String? { if case let .refused(s) = self { return s } else { return nil } }
  public var isOK: Bool { if case .ok = self { return true } else { return false } }
}

/// Minimalny, porównywalny ślad wartości JSON (do testów i do `agent` z odpowiedzi).
public indirect enum SuperagentJSON: Equatable, Sendable {
  case string(String), number(Double), bool(Bool), null, array([SuperagentJSON]), object([String: SuperagentJSON])

  init(_ any: Any?) {
    switch any {
    case let s as String: self = .string(s)
    case let n as NSNumber:
      self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
    case let a as [Any]: self = .array(a.map { SuperagentJSON($0) })
    case let o as [String: Any]: self = .object(o.mapValues { SuperagentJSON($0) })
    default: self = .null
    }
  }

  public var string: String? { if case let .string(s) = self { return s } else { return nil } }
}

public enum SuperagentCommands {
  // MARK: ciała

  public static func body(_ o: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
  }

  public static func auto(id: String, on: Bool) -> Data { body(["id": id, "on": on]) }
  public static func goal(id: String, goal: String) -> Data { body(["id": id, "goal": goal]) }
  public static func send(decisionId: String) -> Data { body(["decisionId": decisionId]) }
  public static func cancel(decisionId: String) -> Data { body(["decisionId": decisionId]) }
  public static func extend(id: String) -> Data { body(["id": id]) }
  public static func stop() -> Data { body([:]) }
  public static func log(limit: Int = 200, agentId: String? = nil) -> Data {
    var o: [String: Any] = ["limit": min(200, max(1, limit))]
    if let a = agentId { o["agentId"] = a }
    return body(o)
  }
  /// `kronikaDir`: `.some(nil)` = wróć do domyślnego (`dir: null`), `nil` = bez zmiany.
  public static func settings(mode: SuperagentMode? = nil, kronikaEnabled: Bool? = nil,
                              kronikaDir: String?? = nil) -> Data {
    var o: [String: Any] = [:]
    if let m = mode { o["mode"] = m.rawValue }
    var k: [String: Any] = [:]
    if let e = kronikaEnabled { k["enabled"] = e }
    if let d = kronikaDir { k["dir"] = d ?? NSNull() }
    if !k.isEmpty { o["kronika"] = k }
    return body(o)
  }

  /// Plan rozmowy z Glauką (persona Glauki; stary demon ignoruje nieznane pola i odpowiada jak dotąd).
  /// `conversationId` (`c_` + 12 hex) i `surface` tylko poprawne — zły kształt demon odrzuca 400, więc go nie wysyłamy.
  public static func glaukaPlan(message: String, aboutId: String?, conversationId: String? = nil,
                                surface: String? = nil) -> Data {
    var o: [String: Any] = ["message": message, "mode": "model", "persona": "glauka"]
    if let a = aboutId, !a.isEmpty { o["aboutId"] = a }
    if let c = conversationId, GlaukaThread.isConversationId(c) { o["conversationId"] = c }
    if let s = surface, s == "widget" || s == "module" { o["surface"] = s }
    return body(o)
  }

  /// `POST /api/glauka/did` po wykonanej akcji z rozmowy (§5.3). `label` ≤ 80 (etykieta opcji przy `answer`).
  public static func glaukaDid(_ d: GlaukaDid) -> Data {
    var o: [String: Any] = ["conversationId": d.conversationId, "kind": d.kind.rawValue, "ok": d.ok]
    if let s = d.suggestionId { o["suggestionId"] = s }
    if let a = d.agentId, !a.isEmpty { o["agentId"] = a }
    if let l = d.label?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty { o["label"] = String(l.prefix(80)) }
    return body(o)
  }

  public static let didPath = "/api/glauka/did"
  /// Zgoda na odczyt pliku spoza projektów i notatek (karta „Read …?”).
  public static let readPath = "/api/glauka/read"
  /// Kod 409 trasy odczytu: prośby nie ma (wygasła, zużyta albo usługa wystartowała od nowa).
  public static let readExpired = "read-expired"

  /// Cel po regułach trasy (`/goal`: 3…500 znaków po przycięciu).
  public static func normalizeGoal(_ raw: String) -> String? {
    let t = raw.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard t.count >= 3, t.utf16.count <= 500 else { return nil }
    return t
  }

  // MARK: odpowiedzi → zdanie

  /// Kod HTTP + `error` (+ `category`) → wynik. Zdania po angielsku, jedno na odmowę, bez „needs you”.
  public static func outcome(_ r: LocalHTTPResult, route: SuperagentRoute) -> SuperagentOutcome {
    switch r {
    case let .failed(timeout):
      return .refused(timeout ? "The daemon didn't answer in time." : "Can't reach the daemon.")
    case let .response(status, data):
      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      if status == 200 {
        guard let o = json else { return .refused("Unexpected answer from the daemon.") }
        if jsonBool(o["ok"]) == false { return .refused(sentence(code: o["error"] as? String, category: o["category"] as? String, status: 409)) }
        // `/send` może odpowiedzieć 200 z `outcome:"refused"` (ponowna walidacja przy odpaleniu).
        if route == .send, (o["outcome"] as? String) == "refused" {
          return .refused(sentence(code: (o["reason"] as? String) ?? "changed", category: nil, status: 409))
        }
        return .ok(o.mapValues { SuperagentJSON($0) })
      }
      let code = json?["error"] as? String
      // Nowy demon bez modułu superagenta (C2: 501 `superagent-unavailable`) to nie „stary demon”.
      if code == "superagent-unavailable" { return .refused(unavailable) }
      if status == 404 && (code == nil || code == "Not found") || status == 405 || status == 501 {
        return .refused(oldDaemon)
      }
      return .refused(sentence(code: code, category: json?["category"] as? String, status: status))
    }
  }

  public static let oldDaemon = "Auto needs a newer modularOS background service."
  /// Demon zna trasy, ale superagent w nim nie działa (501 `superagent-unavailable`).
  public static let unavailable = "Auto isn't running in the background service right now."

  /// Kod błędu trasy → zdanie (§11.3 dosłownie dla czterech kodów).
  public static func sentence(code: String?, category: String?, status: Int) -> String {
    switch code {
    case "max-auto": return "Up to 3 agents on auto."
    case "unsafe-permission-mode": return "Auto is off for agents that skip permissions."
    case "not-eligible": return "Auto works only in Obsidian terminals."
    case "goal-forbidden": return "That goal touches the never-alone list (\(category ?? "blocked"))."
    case "bad goal": return "Say the goal in a few words."
    case "unknown", "session-gone": return "This agent is gone."
    case "unknown-decision", "expired": return "That prompt expired — nothing was sent."
    case "changed": return "The agent moved on — nothing was sent."
    case "not-prepared": return "Nothing is waiting to be sent."
    case "too-late": return "Already sent."
    case "not-at-limit": return "Not at the limit yet."
    case "agent-caller", "peer-unknown": return "Only you can change auto, not an agent."
    case "kronika-disabled": return "The chronicle is turned off."
    case "bad dir": return "That folder can't hold the chronicle."
    case "bad mode": return "Unknown mode."
    default:
      switch status {
      case 403: return "Only you can change auto, not an agent."
      case 404: return "This agent is gone."
      case 409: return "The agent moved on — nothing was sent."
      case 503: return oldDaemon
      default: return "Couldn't change auto. Try again."
      }
    }
  }

  /// Folder kroniki odrzucony przez demon: zdanie po regule (§8.5).
  public static func dirRule(_ rule: String?) -> String {
    switch rule {
    case "inside-vault": return "Not inside the Obsidian vault."
    case "icloud": return "Not in iCloud Drive."
    case "inside-repo": return "Not inside another git repository."
    case "outside-home": return "Pick a folder in your home folder."
    case "symlink": return "Pick a real folder, not a link."
    default: return "That folder can't hold the chronicle."
    }
  }
}

// MARK: - ustawienia superagenta i kroniki

public struct SuperagentSettings: Equatable, Sendable {
  public var mode: SuperagentMode = .countdown
  public var kronikaEnabled = true
  public var dir: String?
  public var defaultDir: String?
  public var effectiveDir: String?
  /// `ok|disabled|no-git|remote-present|refused|error`.
  public var git: String?

  public init(mode: SuperagentMode = .countdown, kronikaEnabled: Bool = true, dir: String? = nil,
              defaultDir: String? = nil, effectiveDir: String? = nil, git: String? = nil) {
    self.mode = mode
    self.kronikaEnabled = kronikaEnabled
    self.dir = dir
    self.defaultDir = defaultDir
    self.effectiveDir = effectiveDir
    self.git = git
  }

  public static func decode(_ data: Data) -> SuperagentSettings? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], jsonBool(o["ok"]) != false else {
      return nil
    }
    var s = SuperagentSettings()
    s.mode = (o["mode"] as? String).flatMap(SuperagentMode.init(rawValue:)) ?? .countdown
    if let k = o["kronika"] as? [String: Any] {
      s.kronikaEnabled = jsonBool(k["enabled"]) ?? true
      s.dir = k["dir"] as? String
      s.defaultDir = k["defaultDir"] as? String
      s.effectiveDir = k["effectiveDir"] as? String
      s.git = k["git"] as? String
    }
    return s
  }

  /// Stan lokalnego repozytorium kroniki jednym zdaniem.
  public var gitSentence: String {
    switch git {
    case "ok"?: return "Local git, no remote. Nothing leaves this Mac."
    case "disabled"?: return "Saved as plain files (git off)."
    case "no-git"?: return "Saved as plain files — git isn't installed."
    case "remote-present"?: return "Commits paused: this folder has a git remote."
    case "refused"?: return "Not saving: the folder breaks a safety rule."
    case "error"?: return "Git failed — files are still saved."
    default: return "Nothing leaves this Mac."
    }
  }
}

// MARK: - plan rozmowy (persona Glauki)

/// Propozycja celu z planu (`plan.goal`): pokazana jako „Start auto for X”, wykonywana dopiero po kliknięciu.
public struct GlaukaGoalProposal: Equatable, Sendable {
  public var agentId: String
  public var goal: String

  public init(agentId: String, goal: String) {
    self.agentId = agentId
    self.goal = goal
  }
}

public struct GlaukaPlanReply: Equatable, Sendable {
  public var plan: CommanderPlanReply
  public var goal: GlaukaGoalProposal?
  /// Pole `plan.glauka` nowego demona (§5.1); nil = stary demon (samo `reply` i `deliveries`).
  public var glauka: GlaukaPlanView?

  public init(plan: CommanderPlanReply, goal: GlaukaGoalProposal? = nil, glauka: GlaukaPlanView? = nil) {
    self.plan = plan
    self.goal = goal
    self.glauka = glauka
  }

  /// Dekoder `plan` komendanta + `plan.goal` (zły kształt celu = brak celu, plan zostaje) + `plan.glauka` (zły kształt
  /// = brak pola: klient wraca do `reply`).
  public static func decode(_ o: [String: Any]) throws -> GlaukaPlanReply {
    let reply = try CommanderClient.decodePlanReply(o)
    var goal: GlaukaGoalProposal?
    let p = o["plan"] as? [String: Any]
    if let g = p?["goal"] as? [String: Any],
       let id = g["agentId"] as? String, !id.isEmpty, let text = g["goal"] as? String,
       let t = SuperagentCommands.normalizeGoal(text) {
      goal = GlaukaGoalProposal(agentId: id, goal: t)
    }
    let view = (p?["glauka"] as? [String: Any]).flatMap(GlaukaPlanView.decode)
    return GlaukaPlanReply(plan: reply, goal: goal, glauka: view)
  }
}

// MARK: - pole `glauka` planu (WP-GLAUKA-ROZMOWA §5.1)

/// Akcja z rozmowy zaproponowana przez model i zwalidowana przez demon (§5.2). Klient wykonuje ją istniejącymi trasami
/// (§5.3): `open` = skok do terminala, `follow` = `/api/follow`, `answer` = `/api/answer`, `send` =
/// `/api/commander/send {planId}`, `stop` = `/api/interrupt`, `ask` = tekst jako kolejna wiadomość.
public struct GlaukaSuggestion: Equatable, Sendable, Identifiable {
  public enum Kind: String, Equatable, Sendable, CaseIterable { case open, follow, answer, send, stop, ask }
  public enum Run: String, Equatable, Sendable { case now, confirm, tap }

  public var id: String
  public var kind: Kind
  public var agentId: String?
  public var agentName: String?
  /// EN, ≤ 28 („Open Docs”, „Keep v1”, „Send to Invoices”, „Open Invoices · api”).
  public var label: String
  /// send/answer/stop: zdanie odliczania („Sending to Invoices”), ≤ 60.
  public var confirmText: String?
  public var requestId: String?
  public var option: Int?
  public var planId: String?
  /// ask: gotowe pytanie.
  public var text: String?
  public var run: Run

  public init(id: String, kind: Kind, agentId: String? = nil, agentName: String? = nil, label: String,
              confirmText: String? = nil, requestId: String? = nil, option: Int? = nil, planId: String? = nil,
              text: String? = nil, run: Run) {
    self.id = id
    self.kind = kind
    self.agentId = agentId
    self.agentName = agentName
    self.label = label
    self.confirmText = confirmText
    self.requestId = requestId
    self.option = option
    self.planId = planId
    self.text = text
    self.run = run
  }

  static func str(_ v: Any?, max: Int) -> String? {
    guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    return s.count > max ? String(s.prefix(max - 1)) + "…" : s
  }

  /// Sugestia z JSON; brak pola wymaganego dla rodzaju (agent, pytanie, plan, tekst) = nil (pomijana).
  public static func decode(_ o: [String: Any]) -> GlaukaSuggestion? {
    guard let id = o["id"] as? String, ["s1", "s2", "s3"].contains(id),
          let k = (o["kind"] as? String).flatMap(Kind.init(rawValue:)),
          let r = (o["run"] as? String).flatMap(Run.init(rawValue:)),
          let label = str(o["label"], max: 40) else { return nil }
    var s = GlaukaSuggestion(id: id, kind: k, agentId: str(o["agentId"], max: 200), agentName: str(o["agentName"], max: 80),
                             label: label, confirmText: str(o["confirmText"], max: 60),
                             requestId: str(o["requestId"], max: 200), planId: str(o["planId"], max: 200),
                             text: str(o["text"], max: 500), run: r)
    if let n = o["option"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue >= 0,
       n.doubleValue == n.doubleValue.rounded() { s.option = n.intValue }
    switch k {
    case .open, .follow, .stop: guard s.agentId != nil else { return nil }
    case .answer: guard s.agentId != nil, s.requestId != nil, s.option != nil else { return nil }
    case .send: guard s.agentId != nil, s.planId != nil else { return nil }
    case .ask: guard s.text != nil else { return nil }
    }
    // send/answer/stop wykonują się tylko po potwierdzeniu (demon to wymusza; klient też).
    if k == .send || k == .answer || k == .stop { s.run = .confirm }
    return s
  }

  /// Wymaga kliknięcia albo zgody słowem z odliczaniem.
  public var needsConfirm: Bool { run == .confirm }

  /// Pełna etykieta: usługa skraca ją do 28 znaków na końcu („Open Uruchomić sleep 40 &&…”), więc przy akcji z agentem
  /// składamy ją od nowa z czasownika i pełnej nazwy.
  public var fullLabel: String {
    guard label.hasSuffix("…"), let n = agentName, !n.isEmpty,
          let verb = ["Send to", "Open", "Follow", "Stop"].first(where: { label.hasPrefix($0 + " ") }) else { return label }
    return "\(verb) \(n)"
  }
}

public struct GlaukaRef: Equatable, Sendable {
  public var id: String
  public var name: String
  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// `plan.glauka.heldPrompt`: prompt, który nie stanął na karcie, bo pod wcięciem czeka inny szkic (`behind` = jego
/// adresat). Rozmowa pokazuje go jako zwykły tekst do skopiowania; wysyłki do niego nie ma.
public struct GlaukaHeldPrompt: Equatable, Sendable {
  public var agentId: String
  public var name: String
  public var prompt: String
  public var behind: String?
  /// Szkic w kolejce usługi (pominięta odpowiedź zamyka go po `draftId`, tylko w pierwszej wersji).
  public var draftId: String?
  public var rev = 1

  public init(agentId: String, name: String, prompt: String, behind: String?, draftId: String? = nil, rev: Int = 1) {
    self.agentId = agentId; self.name = name; self.prompt = prompt; self.behind = behind; self.draftId = draftId; self.rev = rev
  }

  /// „Draft for Invoices waits until the draft for Docs is sent or closed”.
  public var waitLine: String {
    "Draft for \(name) waits until " + (behind.map { "the draft for \($0)" } ?? "the other draft") + " is sent or closed"
  }

  static func decode(_ any: Any?) -> GlaukaHeldPrompt? {
    guard let o = any as? [String: Any], let id = GlaukaSuggestion.str(o["agentId"], max: 200),
          let prompt = GlaukaSuggestion.str(o["prompt"], max: GlaukaDraft.maxPrompt) else { return nil }
    let draftId = (o["draftId"] as? String).flatMap { $0.count <= 64 && $0.hasPrefix("d_") ? $0 : nil }
    return GlaukaHeldPrompt(agentId: id, name: GlaukaSuggestion.str(o["agentName"], max: 80) ?? "agent", prompt: prompt,
                            behind: GlaukaSuggestion.str(o["behind"], max: 80), draftId: draftId,
                            rev: min(max(jsonInt(o["rev"]) ?? 1, 1), GlaukaDraft.maxRev))
  }
}

/// `plan.glauka` (§5.1).
public struct GlaukaPlanView: Equatable, Sendable {
  public var conversationId: String
  /// `done|now|agent|waiting|command|chat`.
  public var intent: String
  /// `pl` | `en` — język pytania (i mowy).
  public var lang: String
  /// 1–2 zdania do przeczytania (≤ 200, oczyszczone przez demon).
  public var say: String
  /// ≤ 6 punktów na ekran (godziny, commity, PR, pliki — tylko tu, nie w `say`).
  public var points: [String]
  public var suggestions: [GlaukaSuggestion]
  public var refs: [GlaukaRef]
  /// `ok|empty|backfill|partial|off`.
  public var journal: String
  /// Plakietka modelu rozmowy (`model.label`): `opus`, `opus · high`; nil = model i wysiłek z Ustawień.
  public var modelLabel: String?
  /// Potwierdzenie zmiany modelu złożone przez usługę (`modelNote`), rysowane jako wiersz ze znakiem ✓.
  public var modelNote: String?
  /// Widżet: prompt z odpowiedzi jako szkic pod wcięciem (karta szkicu, wysyłka gestem na karcie); nil = brak.
  public var draft: GlaukaDraft?
  /// Odnośniki do wpisów historii pracy (≤ 3) albo do całej historii; składa je usługa z identyfikatorów wpisów.
  public var links: [GlaukaLink] = []
  /// Zdanie o źródle złożone przez usługę („from 2 work entries and the storefront index”).
  public var source: String?
  /// Pliki z wiadomości: prośba o odczyt albo odmowa.
  public var reads: [GlaukaReadAsk] = []
  /// Widżet: prompt bez karty, bo pod wcięciem czeka inny szkic; nil = brak.
  public var heldPrompt: GlaukaHeldPrompt?

  public init(conversationId: String, intent: String = "chat", lang: String = "en", say: String, points: [String] = [],
              suggestions: [GlaukaSuggestion] = [], refs: [GlaukaRef] = [], journal: String = "ok", draft: GlaukaDraft? = nil,
              modelLabel: String? = nil, modelNote: String? = nil, links: [GlaukaLink] = [], source: String? = nil, reads: [GlaukaReadAsk] = [],
              heldPrompt: GlaukaHeldPrompt? = nil) {
    self.conversationId = conversationId
    self.intent = intent
    self.lang = lang
    self.say = say
    self.points = points
    self.suggestions = suggestions
    self.refs = refs
    self.journal = journal
    self.modelLabel = modelLabel
    self.modelNote = modelNote
    self.draft = draft
    self.links = links
    self.source = source
    self.reads = reads
    self.heldPrompt = heldPrompt
  }

  public static func decode(_ o: [String: Any]) -> GlaukaPlanView? {
    guard (o["v"] as? NSNumber)?.intValue == 1, let say = o["say"] as? String else { return nil }
    let lang = (o["lang"] as? String) == "pl" ? "pl" : "en"
    let points = ((o["points"] as? [Any]) ?? []).compactMap { GlaukaSuggestion.str($0, max: 140) }.prefix(6)
    var seen = Set<String>()
    let sugg = ((o["suggestions"] as? [Any]) ?? []).compactMap { ($0 as? [String: Any]).flatMap(GlaukaSuggestion.decode) }
      .filter { seen.insert($0.id).inserted }.prefix(3)
    let refs = ((o["refs"] as? [Any]) ?? []).compactMap { r -> GlaukaRef? in
      guard let d = r as? [String: Any], let id = d["id"] as? String, !id.isEmpty else { return nil }
      return GlaukaRef(id: id, name: (d["name"] as? String) ?? "")
    }
    return GlaukaPlanView(conversationId: (o["conversationId"] as? String) ?? "", intent: (o["intent"] as? String) ?? "chat",
                          lang: lang, say: String(say.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)),
                          points: Array(points), suggestions: Array(sugg), refs: refs,
                          journal: (o["journal"] as? String) ?? "ok", draft: GlaukaDraft.decode(o["draft"]),
                          modelLabel: ((o["model"] as? [String: Any])?["label"]).flatMap { GlaukaSuggestion.str($0, max: 24) },
                          modelNote: GlaukaSuggestion.str(o["modelNote"], max: 80),
                          links: Array(((o["links"] as? [Any]) ?? []).compactMap(GlaukaLink.decode).prefix(3)),
                          source: GlaukaSuggestion.str(o["source"], max: 120).map(AgentCardData.oneLine),
                          reads: Array(((o["reads"] as? [Any]) ?? []).compactMap(GlaukaReadAsk.decode).prefix(3)),
                          heldPrompt: GlaukaHeldPrompt.decode(o["heldPrompt"]))
  }
}

/// Zgłoszenie wykonanej akcji (§5.3).
public struct GlaukaDid: Equatable, Sendable {
  public var conversationId: String
  public var suggestionId: String?
  public var kind: GlaukaSuggestion.Kind
  public var agentId: String?
  public var ok: Bool
  public var label: String?

  public init(conversationId: String, suggestionId: String?, kind: GlaukaSuggestion.Kind, agentId: String?, ok: Bool,
              label: String? = nil) {
    self.conversationId = conversationId
    self.suggestionId = suggestionId
    self.kind = kind
    self.agentId = agentId
    self.ok = ok
    self.label = label
  }
}

// MARK: - klient

public final class SuperagentClient: @unchecked Sendable {
  let poster: DaemonPoster
  let commander: CommanderClient

  public init(poster: DaemonPoster) {
    self.poster = poster
    commander = CommanderClient(poster: poster)
  }

  public func call(_ route: SuperagentRoute, _ body: Data,
                   completion: @escaping @Sendable (SuperagentOutcome) -> Void) {
    poster.postJSON(path: route.rawValue, body: body, timeoutMs: 10_000) { r in
      completion(SuperagentCommands.outcome(r, route: route))
    }
  }

  /// Pełny dziennik („Show all”): wpisy albo zdanie odmowy.
  public func fullLog(limit: Int = 200, completion: @escaping @Sendable ([SuperagentLogEntry]?, String?) -> Void) {
    poster.postJSON(path: SuperagentRoute.log.rawValue, body: SuperagentCommands.log(limit: limit), timeoutMs: 10_000) { r in
      if case let .response(200, data) = r, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
         jsonBool(o["ok"]) != false, let items = o["log"] as? [Any] {
        completion(items.compactMap(SuperagentView.decodeLog), nil)
        return
      }
      completion(nil, SuperagentCommands.outcome(r, route: .log).sentence ?? "No log yet.")
    }
  }

  /// Rozmowa z Glauką: plan z personą (≤ 70 s jak komendant). Zasady wiadomości jak `CommanderClient.normalize`.
  /// Pytanie do Glauki. Zwraca uchwyt przerwania: „esc stop” zrywa połączenie, a usługa przerywa wtedy model.
  @discardableResult
  public func plan(_ message: String, aboutId: String?, conversationId: String? = nil, surface: String? = nil,
                   completion: @escaping @Sendable (Result<GlaukaPlanReply, CommanderFailure>) -> Void) -> DaemonRequestCancel {
    switch commander.normalize(message) {
    case let .failure(f):
      completion(.failure(f))
      return .none
    case let .success(text):
      let body = SuperagentCommands.glaukaPlan(message: text, aboutId: aboutId, conversationId: conversationId,
                                               surface: surface)
      return poster.postJSONCancellable(path: CommanderRoute.plan.rawValue, body: body,
                                        timeoutMs: CommanderRoute.plan.timeoutMs) { r in
        completion(CommanderClient.interpret(r, route: .plan, decode: GlaukaPlanReply.decode))
      }
    }
  }

  /// Stuknięcie w kartę prośby o odczyt pliku (`POST /api/glauka/read`): odpowiedź to plan tej samej wiadomości z plikiem.
  @discardableResult
  public func readFile(_ id: String, conversationId: String,
                       completion: @escaping @Sendable (Result<GlaukaPlanReply, CommanderFailure>) -> Void) -> DaemonRequestCancel {
    let body = (try? JSONSerialization.data(withJSONObject: ["op": "read", "id": id, "conversationId": conversationId])) ?? Data()
    return poster.postJSONCancellable(path: SuperagentCommands.readPath, body: body, timeoutMs: CommanderRoute.plan.timeoutMs) { r in
      completion(SuperagentClient.readResult(r))
    }
  }

  /// Wynik stuknięcia w kartę prośby: 409 `read-expired` (po 10 min, po restarcie usługi, drugie stuknięcie) to nie
  /// „Glauka jeszcze odpowiada”, tylko prośba, której już nie ma.
  static func readResult(_ r: LocalHTTPResult) -> Result<GlaukaPlanReply, CommanderFailure> {
    if case let .response(409, body) = r,
       ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"] as? String == SuperagentCommands.readExpired {
      return .failure(.conflict(SuperagentCommands.readExpired))
    }
    return CommanderClient.interpret(r, route: .plan, decode: GlaukaPlanReply.decode)
  }

  /// „no” na karcie prośby: prośba przepada w usłudze (wynik pomijany).
  public func denyRead(_ id: String, conversationId: String) {
    let body = (try? JSONSerialization.data(withJSONObject: ["op": "deny", "id": id, "conversationId": conversationId])) ?? Data()
    poster.postJSON(path: SuperagentCommands.readPath, body: body, timeoutMs: 5000) { _ in }
  }

  /// `POST /api/glauka/did` — wynik pomijany (stary demon: 404; agent: 403). `done(true)` = demon przyjął.
  public func did(_ d: GlaukaDid, done: (@Sendable (Bool) -> Void)? = nil) {
    poster.postJSON(path: SuperagentCommands.didPath, body: SuperagentCommands.glaukaDid(d), timeoutMs: 5000) { r in
      if case .response(200, _) = r { done?(true) } else { done?(false) }
    }
  }

  /// „Send to X” z dymka Glauki (ta sama trasa co karta komendanta).
  public func sendPlan(_ planId: String, completion: @escaping @Sendable (Result<CommanderSendReply, CommanderFailure>) -> Void) {
    commander.send(planId: planId, completion: completion)
  }
}

/// Błąd planu rozmowy → jedno zdanie Glauki.
public enum GlaukaSentences {
  public static func planFailure(_ f: CommanderFailure) -> String {
    switch f {
    case .busy: return "I'm still answering the last one."
    case .unavailable: return "I can't think right now — the planner is off."
    case .needsClaude: return NeedsClaude.glaukaNothingSent
    case .tooLong(let max): return "That's too long — up to \(max) characters."
    case .invalidMessage: return "Say it in words, not a command."
    case .unreachable: return "Can't reach the daemon."
    case .timeout: return "That took too long. Try again."
    case let .modelTimeout(s): return "The model didn't answer in \(s) s."
    case .noPermission, .forbidden: return "Only you can talk to me from here."
    default: return "Something went wrong. Try again."
    }
  }

  /// Pytanie do Glauki bez odpowiedzi: zdanie mówi, kto ile czekał, a prośba zostaje w polu
  /// (`GlaukaConversation.planFailed`), więc klik w pole i `↵` pytają jeszcze raz (pole samo nie przejmuje klawiatury).
  public static func askFailure(_ f: CommanderFailure) -> String {
    switch f {
    case let .modelTimeout(s): return "The model didn't answer in \(s) s. Your message is still here — click it and press ↵ to ask again."
    case .timeout:
      return "The agents service didn't answer in \(CommanderRoute.plan.timeoutMs / 1000) s. Your message is still here — click it and press ↵ to ask again."
    case .conflict(SuperagentCommands.readExpired): return "That request to read a file has expired. Nothing was read — ask again."
    default: return planFailure(f)
    }
  }

  /// Wynik wysyłki „Send to X and Y” (jeden plan = wszystkie jego wiadomości; `results` per agent).
  public static func sent(_ r: Result<CommanderSendReply, CommanderFailure>, names: [String]) -> String {
    switch r {
    case let .success(reply):
      let failed = reply.results.filter { !$0.ok }.map { $0.agentName.isEmpty ? "agent" : $0.agentName }
      let okNames = reply.results.filter(\.ok).map { $0.agentName.isEmpty ? "agent" : $0.agentName }
      if reply.ok && failed.isEmpty { return "Sent to \(GlaukaProposal.recipients(okNames.isEmpty ? names : okNames))." }
      if okNames.isEmpty {
        return "Couldn't send to \(GlaukaProposal.recipients(failed.isEmpty ? names : failed)) — busy."
      }
      return "Sent to \(GlaukaProposal.recipients(okNames)). Couldn't send to \(GlaukaProposal.recipients(failed)) — busy."
    case .failure(.expired): return "That draft expired — nothing was sent."
    case let .failure(f): return planFailure(f)
    }
  }

  /// Wynik akcji z sugestii (open/follow/answer/stop) jednym zdaniem w języku rozmowy (§8, §9: linia wyniku).
  /// Po polsku w pierwszej osobie, jak „Nie wysłałam” (rewizja 17.11), spójnie ze stroną modułu.
  public static func done(_ kind: GlaukaSuggestion.Kind, name: String, ok: Bool, lang: String, refusal: String? = nil, option: String? = nil) -> String {
    let n = name.isEmpty ? (lang == "pl" ? "agenta" : "the agent") : name
    let o = option.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    if ok {
      switch kind {
      case .open: return lang == "pl" ? "Otworzyłam \(n)." : "Opened \(n)."
      case .follow: return lang == "pl" ? "Obserwuję \(n)." : "Following \(n)."
      case .answer:
        if let o { return lang == "pl" ? "Odpowiedziałam \(n): \(o)." : "Answered \(n): \(o)." }
        return lang == "pl" ? "Odpowiedziałam \(n)." : "Answered \(n)."
      case .send: return lang == "pl" ? "Wysłałam do \(n)." : "Sent to \(n)."
      case .stop: return lang == "pl" ? "Zatrzymałam \(n)." : "Stopped \(n)."
      case .ask: return ""
      }
    }
    if let r = refusal, !r.isEmpty { return r }
    switch kind {
    case .send: return lang == "pl" ? "Nie wysłano — \(n) jest zajęty. Otworzyć?" : "Couldn't send — \(n) is busy. Open it?"
    case .answer: return lang == "pl" ? "Nie udało się odpowiedzieć \(n)." : "Couldn't answer \(n)."
    case .stop: return lang == "pl" ? "Nie udało się zatrzymać \(n)." : "Couldn't stop \(n)."
    default: return lang == "pl" ? "Nie udało się." : "That didn't work."
    }
  }
}

// MARK: - dziennik pracy Glauki w demonie (WP-GLAUKA-ROZMOWA §5.5, §5.6, §10)

/// `commander.glauka` z `GET /api/capabilities` i sekcja `glauka.journal` ustawień demona. Brak klucza = stary demon
/// (przełącznik „Keep a work journal” niewidoczny).
public enum GlaukaJournalSetting {
  /// `commander.glauka.journal` (`on`|`off`); nil = demon bez dziennika.
  public static func fromCapabilities(_ data: Data) -> Bool? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let c = o["commander"] as? [String: Any], let g = c["glauka"] as? [String: Any],
          let j = g["journal"] as? String else { return nil }
    return j == "on"
  }

  /// `glauka.journal` z `GET /api/settings` (obiekt obok `settings`, nie w środku); nil = brak sekcji.
  public static func fromSettings(_ data: Data) -> Bool? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let g = o["glauka"] as? [String: Any], let n = g["journal"] as? NSNumber,
          CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
  }

  /// `POST /api/settings {glauka:{journal}}` (boolean `glauka` to dawny włącznik komentarzy — inne pole).
  public static func body(on: Bool) -> Data { SuperagentCommands.body(["glauka": ["journal": on]]) }
}
