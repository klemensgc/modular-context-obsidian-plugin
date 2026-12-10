// Prośba do Twojego agenta (Settings › Multiplayer › <imię>, stan `asks your agent`) jako dane: kto prosi, czym
// potwierdzono nadawcę, treść jako cytat, lista „who answers” (sesje Claude Code tego Maca i nowe zadanie Codexa
// w projekcie z listy usługi), linie zakresu wybranego wiersza, kroki `project?`, `access?` i `decline?`, a po
// decyzji praca, zatrzymanie i wynik. Rysuje ten sam `MultiplayerSettingsView` co sekcję; tu nie ma AppKit.
//
// Zasady, które ten plik pilnuje (testy w `MultiplayerAgentRequestTests`):
//   · zgoda (`allow`) stoi w linii klawiszy tylko jako `⌘↵` albo klik i tylko dla wiersza, dla którego usługa podała
//     linie zakresu i skrót zgody; sam Enter i spacja nigdy jej nie dają;
//   · zakres nad linią klawiszy to linie usługi dla wiersza z fokusem (ta sama treść wchodzi do skrótu zgody), więc
//     nie ma chwili, w której zgoda dotyczy innego wiersza niż pokazany zakres;
//   · zadanie Codexa ma projekt tylko z listy usługi dla tej karty i tryb tylko do odczytu, dopóki człowiek nie wybierze
//     zapisu w kroku `access?` (`⌘↵` albo klik); prośba nie wskazuje ani katalogu, ani sesji, ani trybu;
//   · `decline` jest wypisane i klikalne w każdym stanie przed decyzją; pierwszy gest otwiera krok powodu;
//   · „stopped” pochodzi wyłącznie z karty usługi (`stop: confirmed`); po geście stan to „stopping”, a zatrzymanie
//     niepotwierdzone mówi to wprost; hamulec to mała ikona w wierszu tytułu;
//   · odpowiedź agenta i każdy tekst od osoby są danymi: bez znaków sterujących i znaków zmiany kierunku pisma;
//   · kropka agenta, który skończył, zostaje zielona;
//   · sesja na liście „who answers” to krótki tytuł zadania (usługa: `sessionTitle` w dock-model.ts) i obok, osobną
//     przygaszoną kolumną, projekt; nazwa projektu nie stoi przed tytułem.
import Foundation

// MARK: odpowiedzi usługi

/// `GET /api/multiplayer/inbox/{id}/agents`: kto może odpowiedzieć na tę kartę. Każdy wybór niesie linie zakresu
/// i skrót, którego wymaga zgoda dokładnie na ten wybór (liczy je usługa; aplikacja ich nie składa).
public struct MultiplayerAnswerers: Decodable, Equatable, Sendable {
  public struct Session: Decodable, Equatable, Sendable {
    public var sid: String
    public var name: String
    public var project: String?
    public var agent: String
    public var idle: Bool?
    public var supported: Bool
    public var why: String?
    public var permissions: String?
    public var scope: [String]?
    public var contentHash: String?
  }
  public struct Mode: Decodable, Equatable, Sendable {
    public var mode: String
    public var scope: [String]
    public var contentHash: String
  }
  public struct Project: Decodable, Equatable, Sendable {
    public var id: String
    /// Nazwa folderu.
    public var name: String
    /// Ścieżka do pokazania (katalog domowy jako `~`, nigdy pełna ścieżka katalogu domowego); nil = starsza usługa.
    public var path: String?
    /// Jak karta nazywa projekt (nazwa folderu albo, gdy dwa projekty ją dzielą, koniec ścieżki, który je rozróżnia);
    /// tej samej nazwy używają linie zakresu usługi.
    public var label: String?
    public var modes: [Mode]

    public init(id: String, name: String, path: String? = nil, label: String? = nil, modes: [Mode]) {
      self.id = id; self.name = name; self.path = path; self.label = label; self.modes = modes
    }

    /// Nazwa projektu na karcie.
    public var shown: String { label ?? name }
    /// Klucz pamięci wyboru: ścieżka pokazana odbiorcy (różna dla różnych katalogów), bez niej nazwa.
    public var memoryKey: String { path ?? name }
  }
  public struct Codex: Decodable, Equatable, Sendable {
    public var installed: Bool
    public var projects: [Project]
  }
  public var agents: [Session]
  public var suggested: String?
  /// nil = starsza usługa (bez nowego zadania Codexa).
  public var codex: Codex?

  /// Sesje, które mogą odpowiedzieć: Claude Code, dopuszczone przez usługę, w kolejności usługi.
  public var sessions: [Session] { agents.filter { $0.supported && $0.agent == "claude" } }
  public var codexInstalled: Bool { codex?.installed == true }
}

extension MultiplayerDecode {
  private struct AnswerersBody: Decodable {
    var ok: Bool
    var agents: [MultiplayerAnswerers.Session]
    var suggested: String?
    var codex: MultiplayerAnswerers.Codex?
  }

  public static func answerers(_ d: Data) throws -> MultiplayerAnswerers {
    let b = try JSONDecoder().decode(AnswerersBody.self, from: d)
    return MultiplayerAnswerers(agents: b.agents, suggested: b.suggested, codex: b.codex)
  }
}

// MARK: klient

extension MultiplayerClient {
  public func answerers(id: String, _ done: @escaping (Result<MultiplayerAnswerers, MultiplayerCallError>) -> Void) {
    read("inbox/\(id)/agents", MultiplayerDecode.answerers, done)
  }

  /// Zgoda na prośbę do agenta z wyborem wykonawcy i skrótem pokazanej karty (tylko z procesu aplikacji).
  public func allowAgent(id: String, pick: MPAgentPick, _ done: @escaping (MultiplayerCallResult) -> Void) {
    var ex: [String: Any] = ["kind": pick.kind]
    if let sid = pick.sid { ex["sid"] = sid }
    if let p = pick.project { ex["project"] = p }
    if let m = pick.mode { ex["mode"] = m }
    call("POST", "inbox/\(id)/allow", ["contentHash": pick.contentHash, "executor": ex], done)
  }

  /// Zatrzymanie pracy agenta nad prośbą (obniżenie: sesja dostaje Esc, zadanie Codexa kończy całe drzewo procesów).
  public func stopAgent(id: String, _ done: @escaping (MultiplayerCallResult) -> Void) {
    call("POST", "inbox/\(id)/stop", [:], done)
  }
}

// MARK: stan ekranu

/// Wybór, który zatwierdza `allow`: rodzaj wykonawcy, sesja albo projekt i tryb (identyfikatory z listy usługi),
/// linie zakresu i skrót zgody. `key` zmienia się z każdą zmianą wyboru albo jego treści (uzbraja zgodę od nowa).
public struct MPAgentPick: Equatable, Sendable {
  public var kind: String
  public var sid: String?
  public var project: String?
  public var mode: String?
  public var scope: [String]
  public var contentHash: String
  public var key: String { [kind, sid ?? "", project ?? "", mode ?? "", contentHash].joined(separator: "|") }
}

/// Ekran prośby do agenta: karta z usługi, lista „who answers” i to, co człowiek wybrał albo wpisał. Wynik
/// (`allowed`, `working`, `answered`, `declined`, `failed`, `expired`, `canceled`) bierze się wyłącznie z karty.
public struct MPAgentRequestState: Equatable, Sendable {
  public enum Step: Equatable, Sendable {
    case card
    /// Po `decline`: pole powodu.
    case reason
    /// Wybór projektu nowego zadania Codexa.
    case project
    /// Wybór trybu nowego zadania Codexa.
    case access
    /// Etap 2: odpowiedź osoby tutaj na pytanie agenta (pole w `reason`).
    case ownerReply
  }
  /// Wiersz z fokusem na karcie.
  public enum Focus: Hashable, Sendable {
    case session(String)
    case codex
    /// Wiersze z wartością pod wierszem Codexa.
    case project, access
  }

  public var id: String
  public var card: MultiplayerInboxCard?
  /// Chwila odczytu karty (ms), od niej liczy się `remainingMs`.
  public var cardAt: Double = 0
  /// nil = lista jeszcze nie odczytana.
  public var answerers: MultiplayerAnswerers?
  public var step: Step = .card
  public var focus: Focus?
  /// Projekt nowego zadania Codexa wskazany na tej karcie (identyfikator z listy usługi dla tej karty).
  public var project: String?
  /// Zapis wybrany na tej karcie; każda karta zaczyna od trybu tylko do odczytu.
  public var write = false
  /// Wiersz z fokusem w kroku `project?` (identyfikator) i w kroku `access?` (true = zapis).
  public var pickFocus: String?
  public var accessWrite = false
  public var reason = ""
  /// Wywołanie w drodze (`saving…`).
  public var saving = false
  /// Zatrzymanie poproszone z tego ekranu, a karta jeszcze go nie pokazuje.
  public var stopping = false
  public var position = 1
  public var count = 1
  /// Jedna linia w miejscu linii klawiszy i czy `retry` ją powtarza.
  public var sentence: String?
  public var sentenceTone: MPTone = .amber
  public var retry = false
  /// Wybór widoczny na ekranie (`MPAgentPick.key`) i chwila, od której `allow` może go zatwierdzić.
  public var armKey = ""
  public var armedAt: Double = 0
  /// Etap 2: chwila, gdy „let my agent answer” stanęło na ekranie (zgoda dopiero po `armMs`, jak przy sesji).
  public var agentArmedAt: Double?
  /// Chwila, od której wiersz `can change files` stoi pod fokusem w kroku `access?` (zapis liczy się po `armMs`).
  public var writeArmedAt: Double = 0

  public init(id: String) { self.id = id }
}

public enum MultiplayerAgentRequestPane {
  /// `allow` liczy się dopiero po tej przerwie od pokazania wyboru (karta, zmiana wykonawcy, projektu albo trybu).
  public static let armMs: Double = MultiplayerQuestionPane.reconfirmPauseMs
  /// Najwięcej widocznych wierszy sesji; okno idzie za fokusem.
  static let sessionsShown = 4
  static let projectsShown = 6
  /// Szerokość wiersza treści w znakach (kolumna 360 pt, krój 12 pt).
  public static let width = 44
  public static let readOnly = "read-only"
  public static let workspaceWrite = "workspace-write"

  // MARK: wybór

  /// Wybór pod fokusem, który da się zatwierdzić (nil = nie ma czego: lista nieodczytana, wiersz nieczynny, projekt
  /// niewybrany albo usługa nie podała zakresu i skrótu).
  public static func pick(_ r: MPAgentRequestState) -> MPAgentPick? {
    guard let a = r.answerers, let f = r.focus else { return nil }
    switch f {
    case let .session(sid):
      guard let s = a.sessions.first(where: { $0.sid == sid }), let scope = s.scope, !scope.isEmpty, let h = s.contentHash
      else { return nil }
      return MPAgentPick(kind: "claude-session", sid: sid, project: nil, mode: nil, scope: scope, contentHash: h)
    case .codex, .project, .access:
      guard a.codexInstalled, let pid = r.project, let p = a.codex?.projects.first(where: { $0.id == pid }) else { return nil }
      let mode = r.write ? workspaceWrite : readOnly
      guard let m = p.modes.first(where: { $0.mode == mode }), !m.scope.isEmpty else { return nil }
      return MPAgentPick(kind: "codex-task", sid: nil, project: pid, mode: mode, scope: m.scope, contentHash: m.contentHash)
    }
  }

  /// Zgoda na wybór pod fokusem liczy się w chwili `now` (wybór był na ekranie co najmniej `armMs`).
  public static func armed(_ r: MPAgentRequestState, now: Double) -> Bool {
    guard let p = pick(r) else { return false }
    return p.key == r.armKey && now - r.armedAt >= armMs
  }

  /// Etap 2: „Allow”/„Always allow” dla agenta, który odpowiada, liczy się po `armMs` od pokazania tej propozycji.
  public static func agentArmed(_ r: MPAgentRequestState, now: Double) -> Bool {
    guard r.card?.superagent?.available == true, let at = r.agentArmedAt else { return false }
    return now - at >= armMs
  }

  /// Zapis plików w kroku `access?` liczy się w chwili `now`: wiersz zapisu był pod fokusem co najmniej `armMs`.
  public static func writeArmed(_ r: MPAgentRequestState, now: Double) -> Bool {
    r.step == .access && r.accessWrite && now - r.writeArmedAt >= armMs
  }

  /// Kolejność fokusu na karcie: sesje, wiersz Codexa, pod nim `project` i `access` (gdy fokus stoi na Codexie).
  public static func order(_ r: MPAgentRequestState) -> [MPAgentRequestState.Focus] {
    guard let a = r.answerers else { return [] }
    var out: [MPAgentRequestState.Focus] = a.sessions.map { .session($0.sid) } + [.codex]
    if a.codexInstalled, let f = r.focus, f == .codex || f == .project || f == .access { out += [.project, .access] }
    return out
  }

  static func mpFocus(_ f: MPAgentRequestState.Focus) -> MPFocus {
    switch f {
    case let .session(sid): return .answerer(sid)
    case .codex: return .answerer(codexRow)
    case .project: return .codexProject
    case .access: return .codexAccess
    }
  }

  /// Identyfikator wiersza Codexa w `MPFocus.answerer` (sesje mają `sid` usługi, który nigdy nie ma tej postaci).
  public static let codexRow = "+codex"

  // MARK: tekst

  /// Linia zakresu usługi jako fragmenty jednej kolumny: zdania łączone ` · `, mała litera na początku (poza nazwami
  /// własnymi), bez kropki na końcu, łamane na 44 znakach. Treść jest ta sama, którą obejmuje skrót zgody.
  public static func scopeRows(_ s: String) -> [String] {
    // Liczba z jednostką (`10 min`) nie rozdziela się między wiersze.
    let joined = scopeText(s).replacingOccurrences(of: #"(\d) (min|s)\b"#, with: "$1\u{00A0}$2", options: .regularExpression)
    return wrap(joined).map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
  }

  /// Linia zakresu usługi jako jeden wiersz bez łamania (zdania łączone ` · `); ta sama treść co `scopeRows`.
  public static func scopeText(_ s: String) -> String {
    var t = MultiplayerPane.clean(s).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "'", with: "’")
    while t.hasSuffix(".") { t.removeLast() }
    return t.components(separatedBy: ". ").map(lowerFirst).joined(separator: " · ")
  }

  private static func lowerFirst(_ s: String) -> String {
    let proper = ["Codex", "Claude", "ChatGPT", "Mac", "Tailscale", "modularOS"]
    if proper.contains(where: { s.hasPrefix($0) }) { return s }
    guard let f = s.first else { return s }
    return f.lowercased() + s.dropFirst()
  }

  /// Łamanie na słowach do `width` znaków (słowo dłuższe od wiersza dzielone twardo); najpierw na ` · `.
  public static func wrap(_ s: String, width: Int = width) -> [String] {
    var rows: [String] = []
    var cur = ""
    for w in s.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
      var word = w
      while word.count > width { rows.append(String(word.prefix(width))); word = String(word.dropFirst(width)) }
      if cur.isEmpty { cur = word; continue }
      if cur.count + 1 + word.count <= width { cur += " " + word } else { rows.append(cur); cur = word }
    }
    if !cur.isEmpty { rows.append(cur) }
    // `·` nie zaczyna ani nie kończy wiersza.
    for i in rows.indices.dropLast() where rows[i].hasSuffix(" ·") {
      rows[i].removeLast(2)
      rows[i + 1] = "· " + rows[i + 1]
    }
    return rows.map { $0.hasPrefix("· ") ? String($0.dropFirst(2)) : $0 }
  }

  /// Nazwa (sesji, projektu) w zdaniu: w jednej linii, ucięta wielokropkiem.
  /// Szerokość kolumn wiersza „who answers” w znakach: tytuł sesji i projekt obok niego.
  public static let titleChars = 18
  public static let projectChars = 16

  /// Tytuł sesji bez nazwy projektu z przodu. Regułę trzyma usługa (`sessionTitle`); tu tylko zabezpieczenie na starszą
  /// usługę, która jeszcze podaje „<projekt> · <tytuł>”: przedrostek równy projektowi (bez względu na wielkość liter)
  /// znika, każda inna nazwa zostaje.
  public static func sessionTitle(_ name: String, project: String?) -> String {
    let n = MultiplayerPane.clean(name).trimmingCharacters(in: .whitespaces)
    guard let p = project.map({ MultiplayerPane.clean($0).trimmingCharacters(in: .whitespaces) }), !p.isEmpty else { return n }
    let lead = p + " · "
    guard n.count > lead.count, n.lowercased().hasPrefix(lead.lowercased()) else { return n }
    return String(n.dropFirst(lead.count)).trimmingCharacters(in: .whitespaces)
  }

  static func short(_ s: String, _ max: Int = 20) -> String {
    let n = MultiplayerPane.clean(s)
    return n.count <= max ? n : String(n.prefix(max - 1)) + "…"
  }

  /// Ścieżka w jednej linii, ucięta z lewej wielokropkiem (koniec ścieżki zostaje widoczny).
  static func shortLeft(_ s: String, _ max: Int) -> String {
    let n = MultiplayerPane.clean(s)
    return n.count <= max ? n : "…" + String(n.suffix(max - 1))
  }

  /// Projekt zapamiętany dla osoby (`MultiplayerAnswerers.Project.memoryKey`) na liście tej karty. Nic, gdy nie ma go
  /// na liście albo gdy jego nazwa folderu stoi na liście więcej niż raz (wtedy projekt wybiera odbiorca od nowa).
  public static func remembered(_ key: String, in projects: [MultiplayerAnswerers.Project]) -> String? {
    let hits = projects.filter { $0.memoryKey == key }
    guard hits.count == 1, let p = hits.first, projects.filter({ $0.name == p.name }).count == 1 else { return nil }
    return p.id
  }

  static func modeWord(_ write: Bool) -> String { write ? "can change files" : "read only" }

  /// Ile zostało do wygaśnięcia (ms) w chwili `now`.
  public static func remaining(_ r: MPAgentRequestState, now: Double) -> Double {
    guard let c = r.card else { return 0 }
    return max(0, c.remainingMs - max(0, now - r.cardAt))
  }

  /// Stan wyniku: karta poza decyzją albo odliczanie doszło do zera (nil = czeka na decyzję).
  public static func outcome(_ r: MPAgentRequestState, now: Double) -> String? {
    guard let c = r.card else { return nil }
    if !c.isOpen { return c.state }
    return remaining(r, now: now) <= 0 ? "expired" : nil
  }

  /// Powód końca bez odpowiedzi → jedna linia (kod usługi, nigdy treść).
  public static func failedText(_ reason: String?, session: String?) -> String {
    switch reason {
    case "timeout"?: return "stopped at its time limit · no answer"
    case "codex-error"?: return "Codex ended with an error · no answer"
    case "too-much-output"?: return "its output was too long · no answer"
    case "agent-unavailable"?: return "\(short(session ?? "the session", 14)) was never free · nothing typed"
    case "not-confirmed"?: return "\(short(session ?? "the session", 14)) didn’t confirm it · may be typed"
    case "recipient-restarted"?: return "modularOS restarted mid-task · no answer"
    case "no-codex"?: return "Codex isn’t installed on this Mac"
    case "bad-project"?: return "that project is gone · nothing ran"
    case "bypass-session"?, "permissions-unknown"?: return "that session can’t take it · nothing ran"
    case "pair-removed"?: return "the pair was removed · no answer"
    case "key-changed"?: return "their key changed · no answer"
    default: return "ended without an answer · \(MultiplayerPane.clean(reason ?? "error"))"
    }
  }

  // MARK: model

  public static func make(_ r: MPAgentRequestState, now: Double, zone: TimeZone = .current) -> MultiplayerPaneModel {
    let name = MultiplayerQuestionPane.shortName(r.card?.from.displayName ?? "")
    var m = MultiplayerPaneModel(title: "\(MultiplayerPane.title) › \(name.isEmpty ? "…" : name)", state: "", stateTone: .tx,
                                 lines: [], keys: [], sentence: nil, focusOrder: [], focus: .question)
    m.stateWhole = true
    let back = MPKey(.esc, "esc", "back", .later)
    guard let c = r.card else {
      m.state = "…"; m.stateTone = .dim
      m.keys = [back]
      if let s = r.sentence { m.sentence = (s, r.sentenceTone) }
      return m
    }
    let who = MultiplayerPane.clean(c.from.displayName)
    let quote = MultiplayerQuestionPane.cleanMultiline(c.quote)
    let hour = { MultiplayerQuestionPane.hour(c.decidedAt, zone: zone) }
    let tail = { (s: String) in [s, hour()].compactMap { $0 }.joined(separator: " · ") }
    let codex = c.executor?.kind == "codex-task"
    let session = c.executor?.session.map { short($0) }
    let project = c.executor?.project.map { short($0) }
    let unreviewed = MultiplayerPane.fit("its answer goes back to \(who) unreviewed", "its answer goes back to them unreviewed", max: 44)

    switch outcome(r, now: now) {
    case nil:
      pending(&m, r, c, who: who, quote: quote, now: now)
    case "answer-ready"?:
      // Etap 2: odpowiedź agenta czeka na Ciebie („Hold answers for review”); wychodzi dopiero po kliknięciu.
      m.state = "your agent’s answer"; m.stateTone = .tx2
      m.lines = [.quote(quote, done: true), .gap]
      if let a = c.answer { m.lines.append(.signed("✓", MultiplayerQuestionPane.cleanMultiline(a.text), sign: .tx2, tone: .tx)) }
      m.lines.append(.text(MultiplayerPane.fit("\(who) gets it when you send it", "they get it when you send it", max: 44), .dim))
      m.keys = [MPKey(.cmdEnter, "⌘↵", "send", .sendHeldAnswer), back]
    case "allowed"? where c.executor?.kind == "superagent" && !r.stopping:
      // Etap 2: agent, który odpowiada innym. Propozycja pracy i pytanie do Ciebie czekają na Twój ruch.
      let sa = c.superagent
      m.lines = [.quote(quote, done: true), .gap]
      m.state = MPSuperagentText.stage(sa).lowercased(); m.stateTone = .tx2; m.stateDot = sa?.stage == "working" || sa?.stage == "queued"
      m.brake = MPBrake(enabled: true, help: "Stop ⌘.", action: .stopWork)
      m.keys = [back]
      switch sa?.stage {
      case "needs-person"?:
        if let p = sa?.proposal { m.lines.append(.signed("→", MultiplayerPane.clean(p.summary), sign: .tx2, tone: .tx)) }
        if c.startHash != nil { m.keys = [MPKey(.cmdEnter, "⌘↵", "start an agent", .startAgent), back] }
      case "asks-owner"?:
        if let q = sa?.ownerAsk { m.lines.append(.signed("?", MultiplayerPane.clean(q.text), sign: .tx2, tone: .tx)) }
        if r.step == .ownerReply {
          m.lines.append(.answerField(r.reason, placeholder: "your reply", focused: true))
          m.keys = [MPKey(.enter, "↵", "send", .sendOwnerReply), MPKey(.esc, "esc", "back", .back)]
        } else if sa?.ownerAsk?.replied != true {
          m.keys = [MPKey(.enter, "↵", "reply", .armOwnerReply), back]
        }
      default:
        m.lines.append(.text(sa?.projects.isEmpty == false ? "reads \(sa!.projects.joined(separator: ", ")) · only reads" : "only reads", .dim))
      }
    case "allowed"?, "working"?:
      let working = c.state == "working"
      m.lines = [.quote(quote, done: true), .gap] + executorRows(c, codex: codex, session: session, project: project)
      if !working, !codex, c.wait != nil, c.startHash != nil, !r.stopping {
        // Sesja zajęta: zamiast czekać, nowa sesja w tym samym projekcie.
        m.keys = [MPKey(.cmdEnter, "⌘↵", "start a new agent instead", .startAgent)]
      }
      if r.stopping {
        m.state = "stopping"; m.stateTone = .amber
        m.lines += [.text(codex ? "asked Codex to stop · waiting for it to end"
                                : "Esc was sent to \(session ?? "the session") · waiting", .tx2)]
        m.brake = MPBrake(enabled: false, help: "Stop", action: .stopWork)
      } else {
        m.state = working ? "working" : "allowed"; m.stateTone = .tx2; m.stateDot = true
        if !working, !codex, let w = c.wait {
          // Zgoda jest, prompt nie wpisany: która blokada sesji go trzyma i jak długo usługa próbuje.
          m.lines += [.text("waiting for \(session ?? "the session") · \(MPExecWait.why(w.reason))", .tx2),
                      .text("it tries for 10 min", .dim)]
        } else if !working {
          m.lines += [.text(codex ? "the Codex task is starting" : "waiting for \(session ?? "the session") to be free", .tx2)]
        } else {
          m.lines += [.text(codex ? "Codex works on it in \(project ?? "the project")"
                                  : "one prompt was typed into \(session ?? "the session")", .tx2)]
        }
        m.lines.append(.text(unreviewed, .dim))
        m.brake = MPBrake(enabled: true, help: working ? "Stop ⌘." : "Cancel ⌘.", action: .stopWork)
      }
      m.keys += [back]
    case "answered"?:
      m.state = tail("answered"); m.stateTone = .tx2
      m.lines = [.quote(quote, done: true), .gap,
                 .answerer(MPAnswererRow(id: "done", sign: .dot(.done), name: codex ? "Codex task" : (session ?? "Claude Code"),
                                         detail: codex ? (project ?? "") : "", state: "done", stateTone: .tx2, focused: false,
                                         dimmed: false))]
      if let a = c.answer {
        m.lines.append(.signed("✓", MultiplayerQuestionPane.cleanMultiline(a.text), sign: .tx2, tone: .tx2))
        if a.masked == 1 { m.lines.append(.text("1 value was masked before it left", .tx2)) }
        if a.masked > 1 { m.lines.append(.text("\(a.masked) values were masked before they left", .tx2)) }
        if a.truncated { m.lines.append(.text("cut at 16,000 characters", .tx2)) }
      }
      let to = codex ? "Codex in \(project ?? "the project")" : (session ?? "the session")
      // „went back” dopiero, gdy usługa zapisała, że druga osoba odpowiedź odebrała; wstrzymana nie wychodzi wcale.
      if c.withheld != nil {
        m.lines.append(.text(MultiplayerPane.fit("withheld · \(who) won’t get it", "withheld · they won’t get it", max: 44), .amber))
      } else if c.answerReadAt != nil {
        m.lines.append(.text(MultiplayerPane.fit("went back to \(who) · \(to)", "went back to them · \(to)", max: 44), .dim))
      } else {
        m.lines.append(.text(MultiplayerPane.fit("ready for \(who) · \(to)", "ready for them · \(to)", max: 44), .dim))
      }
      m.keys = (c.answer == nil ? [] : [MPKey(.cmdC, "⌘C", "copy answer", .copyAnswer, side: false)]) + [back]
    case "declined"? where c.reason == "stopped" || c.reason == "stop-unconfirmed" || c.stop != nil:
      stopped(&m, r, c, who: who, quote: quote, codex: codex, session: session, hour: hour())
      m.keys = [back]
    case "declined"?:
      m.state = tail("declined"); m.stateTone = .dim
      m.lines = [.quote(quote, done: true)]
      let reason = MultiplayerPane.clean(c.declineText ?? "")
      if !reason.isEmpty {
        m.lines.append(.signed("✗", reason, sign: .red, tone: .tx2))
        m.lines.append(peerSees(c, who: who, saved: ("saved · \(who) sees declined and this line", "saved · they see declined and this line")))
      } else {
        m.lines.append(peerSees(c, who: who, saved: ("saved · \(who) sees declined", "saved · they see declined")))
      }
      m.keys = [back]
    case "failed"?:
      m.state = tail("failed"); m.stateTone = .red
      m.lines = [.quote(quote, done: true), .gap] + executorRows(c, codex: codex, session: session, project: project)
      m.lines += [.text(failedText(c.reason, session: session), .tx2),
                  peerSees(c, who: who, saved: ("nothing went back · \(who) sees failed", "nothing went back · they see failed"))]
      m.keys = [back]
    case "canceled"?:
      m.state = tail("canceled"); m.stateTone = .dim
      m.lines = [.quote(quote, done: true), .text(MultiplayerPane.fit("\(who) took the request back", "they took the request back", max: 44), .tx2)]
      switch c.stop {
      case "confirmed"?: m.lines.append(.text(codex ? "the Codex task was ended" : "nothing more runs for it here", .dim))
      case "failed"?: m.lines.append(.text(codex ? "a Codex process may still run here" : "\(session ?? "the session") may still be working", .amber))
      case "requested"?: m.lines.append(.text(codex ? "asked Codex to stop · waiting for it" : "waiting for the session to stop", .dim))
      default: break
      }
      m.keys = [back]
    case let s?:
      // `expired` i każde inne zakończenie bez decyzji tutaj.
      m.state = s == "expired" ? "expired" : "closed"; m.stateTone = s == "expired" ? .red : .dim
      m.lines = [.quote(quote, done: true),
                 peerSees(c, who: who, saved: ("nothing ran · \(who) sees \(s == "expired" ? "expired" : "it closed")",
                                               "nothing ran · they see \(s == "expired" ? "expired" : "it closed")"))]
      m.keys = [back]
    }
    if let s = r.sentence {
      m.sentence = (s, r.sentenceTone)
      if r.retry { m.keys.insert(MPKey(.cmdR, "⌘R", "retry", .retry, keeps: true), at: 0) }
    }
    return m
  }

  /// Wiersze klucz–wartość wykonawcy po zgodzie: kto odpowiada, projekt i tryb (zadanie Codexa).
  static func executorRows(_ c: MultiplayerInboxCard, codex: Bool, session: String?, project: String?) -> [MPLine] {
    guard c.executor != nil else { return [] }
    var out: [MPLine] = [.kv(key: "answers", value: codex ? "new Codex task" : (session ?? "a Claude Code session"), strong: false)]
    if codex {
      out.append(.kv(key: "project", value: project ?? "—", strong: false))
      // Tryb tylko z karty: „read only” wyłącznie przy `read-only`; brak albo inny tryb nie udaje odczytu.
      switch c.executor?.mode {
      case readOnly?: out.append(.kv(key: "access", value: modeWord(false), strong: false))
      case workspaceWrite?: out.append(.kv(key: "access", value: modeWord(true), strong: true))
      default: out.append(.kv(key: "access", value: "not known", strong: true))
      }
    }
    return out + [.gap]
  }

  /// Linia o tym, co widzi druga osoba: `saved`, gdy usługa ma wynik na dysku; przy `declineSaved:false` druga osoba
  /// czyta zadanie tak, jak jest na dysku, więc linia mówi tylko, że wynik nie jest zapisany (`working` = zadanie było
  /// w pracy, gdy zatrzymanie go obniżyło).
  static func peerSees(_ c: MultiplayerInboxCard, who: String, saved: (String, String), working: Bool = false) -> MPLine {
    guard c.declineSaved == false else { return .text(MultiplayerPane.fit(saved.0, saved.1, max: 44), .dim) }
    return .text(working ? MultiplayerPane.fit("not saved · \(who) still sees it working", "not saved · they still see it working", max: 44)
                         : MultiplayerPane.fit("not saved · \(who) doesn’t see it yet", "not saved · they don’t see it yet", max: 44), .amber)
  }

  /// Zatrzymanie przez tego człowieka: słowo „stopped” tylko przy `stop: confirmed` z karty (bez pola nie ma
  /// potwierdzenia), a to, co widzi druga osoba, dopiero po zapisie.
  private static func stopped(_ m: inout MultiplayerPaneModel, _ r: MPAgentRequestState, _ c: MultiplayerInboxCard, who: String,
                              quote: String, codex: Bool, session: String?, hour: String?) {
    m.lines = [.quote(quote, done: true), .gap]
    switch c.stop ?? "failed" {
    case "confirmed":
      m.state = ["stopped", hour].compactMap { $0 }.joined(separator: " · "); m.stateTone = .dim
      m.lines += [.signed("■", codex ? "stopped by you · the Codex task ended" : "stopped by you · \(session ?? "the session") took Esc",
                          sign: .dim, tone: .tx2),
                  peerSees(c, who: who, saved: ("nothing went back · \(who) sees stopped", "nothing went back · they see stopped"),
                           working: true)]
    case "requested":
      m.state = "stopping"; m.stateTone = .amber
      m.lines += [.text(codex ? "asked Codex to stop · waiting for it to end" : "Esc was sent to \(session ?? "the session") · waiting", .tx2)]
      m.brake = MPBrake(enabled: false, help: "Stop", action: .stopWork)
    default:
      m.state = "stop not confirmed"; m.stateTone = .amber
      m.lines.append(.text(codex ? "a Codex process may still run here" : "\(session ?? "the session") may still be working", .tx2))
      // Bez pola `stop` karta nie mówi, co przeczyta druga osoba: zostaje tylko to, że odpowiedź nie wychodzi.
      m.lines.append(c.stop == nil && c.declineSaved != false
                     ? .text("nothing goes back", .dim)
                     : peerSees(c, who: who, saved: ("nothing goes back · \(who) sees not stopped", "nothing goes back · they see not stopped"),
                                working: true))
    }
  }

  /// Karta przed decyzją: kto prosi, prośba, lista „who answers”, zakres wybranego wiersza i linia klawiszy, albo krok
  /// powodu, projektu lub trybu.
  private static func pending(_ m: inout MultiplayerPaneModel, _ r: MPAgentRequestState, _ c: MultiplayerInboxCard, who: String,
                              quote: String, now: Double) {
    let left = remaining(r, now: now)
    m.side = MPSide(text: "expires \(MultiplayerPersonPane.left(left))", tone: (left / 1000).rounded(.up) < 120 ? .amber : .dim)
    let decline = MPKey(.cmdDelete, "⌘⌫", "decline", .armDecline, keeps: true)
    let later = MPKey(.esc, "esc", "later", .later)
    let projects = r.answerers?.codex?.projects ?? []
    switch r.step {
    case .ownerReply:
      // Krok pytania agenta stoi tylko po zgodzie; przed decyzją nie ma czego odpowiadać.
      m.lines = [.quote(quote, done: true)]
      m.keys = [later]
    case .reason:
      m.state = "decline?"; m.stateTone = .amber
      m.lines = [.quote(quote, done: true), .gap,
                 .answerField(r.reason, placeholder: MultiplayerPane.fit("reason for \(who) · optional", "reason · optional", max: 42), focused: true),
                 .text(MultiplayerPane.fit("\(who) sees this line · 80 characters at most", "they see this line · 80 characters at most", max: 44), .dim)]
      m.keys = [MPKey(.enter, "↵", "decline", .sendDecline, keeps: true), MPKey(.esc, "esc", "back", .back)]
    case .project:
      m.state = "project?"; m.stateTone = .amber
      m.lines = [.quote(quote, done: true), .gap]
      let shown = window(projects.map(\.id), focus: r.pickFocus, size: projectsShown)
      for p in projects where shown.contains(p.id) {
        // Po prawej ścieżka: dwa projekty o tej samej nazwie folderu różnią się tu katalogiem.
        m.lines.append(.choice(MPChoiceRow(id: p.id, label: nil, name: short(p.name, 20), value: shortLeft(p.path ?? "", 22),
                                           tone: .tx2, focused: r.pickFocus == p.id)))
      }
      m.focusOrder = projects.map { .choice($0.id) }
      if projects.isEmpty {
        m.lines.append(.text("no projects yet · add one in customize", .dim))
        m.keys = [MPKey(.esc, "esc", "back", .back)]
      } else {
        m.lines.append(.text(r.write ? "Codex starts in this folder" : "Codex starts in this folder · read only", .dim))
        m.keys = [MPKey(.enter, "↵", "choose", .chooseProject(r.pickFocus ?? projects[0].id)), MPKey(.esc, "esc", "back", .back)]
      }
      if let f = r.pickFocus { m.focus = .choice(f) }
    case .access:
      m.state = "access?"; m.stateTone = .amber
      let p = projects.first { $0.id == r.project }.map { short($0.shown) } ?? "the project"
      m.lines = [.quote(quote, done: true), .gap,
                 .choice(MPChoiceRow(id: "read", label: nil, name: "read only", value: "default", tone: .tx2, focused: !r.accessWrite)),
                 .choice(MPChoiceRow(id: "write", label: nil, name: "can change files", value: "", tone: r.accessWrite ? .amber : .tx2,
                                     focused: r.accessWrite))]
      m.focusOrder = [.choice("read"), .choice("write")]
      m.focus = .choice(r.accessWrite ? "write" : "read")
      if r.accessWrite {
        m.lines += [.text("Codex may edit files inside \(p)", .amber), .text(MultiplayerPane.fit("what it changes follows \(who)’s request",
                                                                                               "what it changes follows their request", max: 44), .amber)]
        m.keys = [MPKey(.cmdEnter, "⌘↵", "let it edit files", .allowChanges), MPKey(.esc, "esc", "back", .back)]
      } else {
        m.lines += [.text("Codex reads files in \(p)", .tx2), .text("it can’t change, create or delete anything", .dim)]
        m.keys = [MPKey(.enter, "↵", r.write ? "read only" : "keep read only", .keepReadOnly), MPKey(.esc, "esc", "back", .back)]
      }
    case .card:
      m.state = r.count > 1 ? "asks your agent · \(r.position) of \(r.count)" : "asks your agent"; m.stateTone = .tx
      var lines: [MPLine] = [.shield("verified by Tailscale · \(MultiplayerPane.clean(c.from.login))"),
                             .kv(key: "code", value: c.from.keyWords ?? "—", strong: false), .gap,
                             .quote(quote, done: false),
                             .title("who answers", right: "", tone: .tx2, focus: nil)]
      guard let a = r.answerers else {
        lines.append(.text("checking who can answer…", .dim))
        m.lines = lines
        m.keys = [decline, later]
        if r.saving { m.sentence = ("saving…", .dim) }
        return
      }
      let sessions = a.sessions
      let shown = window(sessions.map(\.sid), focus: { if case let .session(s)? = r.focus { return s } else { return nil } }(),
                         size: sessionsShown)
      let firstShown = sessions.firstIndex { shown.contains($0.sid) } ?? 0
      if firstShown > 0 {
        lines.append(.text(firstShown == 1 ? "1 more session · ↑ to see it" : "\(firstShown) more sessions · ↑ to see them", .dim))
      }
      for s in sessions where shown.contains(s.sid) {
        // Stan nieznany (usługa go nie podała) nie jest „idle”: kropka jak przy pracy i słowo `unknown`.
        let idle = s.idle == true
        // Tytuł sesji i projekt jako dwie kolumny (projekt przygaszony, nigdy przed tytułem).
        lines.append(.answerer(MPAnswererRow(id: s.sid, sign: .dot(idle ? .idle : .working),
                                             name: short(sessionTitle(s.name, project: s.project), titleChars),
                                             detail: s.project.map { short($0, projectChars) } ?? "",
                                             state: idle ? "idle" : (s.idle == false ? "working" : "unknown"),
                                             stateTone: s.idle == nil ? .dim : .tx2, focused: r.focus == .session(s.sid), dimmed: false)))
      }
      let lastShown = sessions.lastIndex { shown.contains($0.sid) } ?? (sessions.count - 1)
      let below = sessions.count - 1 - lastShown
      if below > 0 { lines.append(.text(below == 1 ? "1 more session · ↓ to see it" : "\(below) more sessions · ↓ to see them", .dim)) }
      let onCodex = r.focus == .codex || r.focus == .project || r.focus == .access
      let chosen = projects.first { $0.id == r.project }
      if a.codexInstalled {
        lines.append(.answerer(MPAnswererRow(id: codexRow, sign: .plus, name: "new Codex task",
                                             detail: chosen.map { short($0.shown, 16) } ?? "no project yet", state: modeWord(r.write),
                                             stateTone: r.write ? .amber : .tx2, focused: r.focus == .codex, dimmed: false)))
        if onCodex {
          lines.append(.choice(MPChoiceRow(id: "project", label: "project", name: "", value: chosen.map { short($0.shown, 26) } ?? "none yet",
                                           tone: .tx2, focused: r.focus == .project)))
          lines.append(.choice(MPChoiceRow(id: "access", label: "access", name: "", value: modeWord(r.write),
                                           tone: r.write ? .amber : .tx2, focused: r.focus == .access)))
        }
      } else {
        lines.append(.answerer(MPAnswererRow(id: codexRow, sign: .plus, name: "new Codex task", detail: "", state: "not installed",
                                             stateTone: .dim, focused: r.focus == .codex, dimmed: true)))
      }
      lines.append(.gap)
      let p = pick(r)
      if sessions.isEmpty && !a.codexInstalled {
        lines += [.text("no Claude Code session is open here", .tx2), .text("Codex isn’t installed on this Mac", .tx2),
                  .text("open a session, then choose it here", .dim)]
      } else if onCodex && !a.codexInstalled {
        lines.append(.text("Codex isn’t installed on this Mac", .tx2))
      } else if onCodex && chosen == nil {
        lines.append(.text("pick the project Codex may read", .dim))
      } else if let p {
        for (i, s) in p.scope.enumerated() {
          let tone: MPTone = i == 1 && r.write ? .amber : (i < 2 ? .tx : .tx2)
          let rows = scopeRows(s)
          // Wiersze jednego zdania usługi łamane na szerokość kolumny: okno klasyczne skleja je z powrotem.
          m.whole[lines.count] = scopeText(s)
          for (k, row) in rows.enumerated() {
            if k > 0 { m.joins.insert(lines.count) }
            lines.append(.text(row, tone))
          }
        }
      } else {
        lines.append(.text("this choice can’t be approved here", .dim))
      }
      m.lines = lines
      m.focusOrder = order(r).map(mpFocus)
      if let f = r.focus { m.focus = mpFocus(f) }
      switch r.focus {
      case .project?: m.keys = [MPKey(.enter, "↵", "change", .openProject), decline, later]
      case .access?: m.keys = [MPKey(.enter, "↵", "change", .openAccess), decline, later]
      case .codex? where a.codexInstalled && chosen == nil:
        // `↵ choose` (nie `project`): z czasem po prawej linia mieści `decline` w całości.
        m.keys = [MPKey(.enter, "↵", "choose", .openProject), decline, later]
      default:
        // Etap 2: gdy agent, który odpowiada, może wziąć prośbę, „Allow” to on (`⌘↵`), „Always allow” to `⌘G`,
        // a wybrana sesja zostaje pod `⌘R` (karta pokazuje ją pod „More”).
        if let sa = c.superagent, sa.available, sa.contentHash != nil {
          m.keys = [MPKey(.cmdEnter, "⌘↵", "let my agent answer", .allowSuperagent), MPKey(.cmdG, "⌘G", "always allow", .alwaysAllowSuperagent)]
            + (p == nil ? [] : [MPKey(.cmdR, "⌘R", "this session", .allowAgent, side: true)]) + [decline, later]
        } else {
          m.keys = (p == nil ? [] : [MPKey(.cmdEnter, "⌘↵", "allow", .allowAgent)]) + [decline, later]
        }
      }
      if r.saving { m.sentence = ("saving…", .dim) }
    }
  }

  /// Okno `size` kolejnych identyfikatorów, które zawiera fokus (bez fokusu: od początku).
  static func window(_ ids: [String], focus: String?, size: Int) -> Set<String> {
    guard ids.count > size else { return Set(ids) }
    let i = focus.flatMap { ids.firstIndex(of: $0) } ?? 0
    let start = min(max(0, i - size + 1), ids.count - size)
    return Set(ids[start..<(start + size)])
  }

  /// Odmowa usługi na karcie prośby do agenta → jedna linia (nil = bez interfejsu, tylko dziennik).
  public static func refusalText(status: Int?, code: String?, name: String) -> (String, MPTone)? {
    guard let status else { return ("the service didn’t answer · try again", .amber) }
    switch code {
    case "not-saved": return ("not saved · nothing ran", .red)
    case "content-changed": return ("the request changed · read it again", .amber)
    case "no-codex": return ("Codex isn’t installed on this Mac", .amber)
    case "unknown-session", "codex-session", "bypass-session": return ("that session is gone · choose again", .amber)
    case "bad-project": return ("that project is gone · choose again", .amber)
    case "busy": return ("a Codex task already runs · try later", .amber)
    case "secret-in-reason": return ("reason looks like a secret · remove it", .red)
    case "in-progress": return ("still saving · try again in a moment", .dim)
    case "unknown-task": return (MultiplayerPane.fit("\(name)’s request is no longer here", "this request is no longer here", max: 40), .dim)
    case "not-in-beta": return ("not in this beta", .dim)
    case "not-accepting": return ("requests from people are off · nothing ran", .amber)
    case "app-only", "agent-caller", "unidentified-caller": return nil
    default: return ("refused by the service · \(code ?? String(status))", .amber)
    }
  }
}
