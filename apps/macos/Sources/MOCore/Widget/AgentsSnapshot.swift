// Migawka trasy agentów demona dla widgetu (WP-DESKTOP DT-5; K0-77, K0-80, K0-81): z odpowiedzi
// `GET /api/agents?monitor=1` zostają wyłącznie pola widgetu (DT-zwiad §4.1: `now`, `watched`, `alarms`, `closing`,
// per agent `id, name, group, watched, detail, verdict, tasks, report`), reszta (`cwd`, `feed`, `glyphSvg`, …) jest
// pomijana przy dekodowaniu i nigdzie nie trafia. Z `workflows` jeden przebieg z liczbami: `id`, `state`,
// `total`, `done` i per faza `total`/`done`/`running` (bez nazw faz i agentów); biegnący wygrywa, a bez niego
// (WIDGET-FAZY 14.11) najnowszy zakończony, ale tylko z polem `outcome` demona FOCUS-WF (`completed | failed | killed`,
// do tego `endedAt`): stary demon bez tych pól daje jak dawniej sam biegnący przebieg. Ręczne `JSONFields` jak cały dekoder demona
// w MOCore (DT-zwiad §0 pkt 8), nie `Codable`. Wszystkie pola opcjonalne dla starego demona (brak = pusta lista / nil);
// `null` = brak; nieznane pola i wartości ignorowane. Wiersz z błędnym typem pola jest pomijany (liczony w
// `droppedRows`), żeby jeden zły wiersz nie gasił całego widgetu; zły korzeń (nie obiekt JSON) = błąd dekodowania.
//
// `monitor=1` jest obowiązkowe (R1): bez niego demon liczy odczyt jako widza tablicy (`viewer.touch()`) i wycisza
// banery macOS. Ścieżka żyje tylko w `AgentsSnapshot.path`.
import Foundation

/// Postęp listy zadań agenta (`tasks` wiersza, K0-57): tylko przy ≥ 2 pozycjach, inaczej brak.
public struct WidgetTasks: Equatable, Sendable {
  public var done: Int
  public var total: Int
  /// Bieżąca pozycja (pusty napis = brak).
  public var current: String

  public init(done: Int, total: Int, current: String = "") {
    self.done = done
    self.total = total
    self.current = current
  }

  /// Ułamek 0…1 do pierścienia; nil przy `total <= 0`.
  public var fraction: Double? {
    guard total > 0 else { return nil }
    return min(1, max(0, Double(done) / Double(total)))
  }
}

/// Faza przebiegu workflow (tylko liczby; nazwy faz zostają w demonie).
public struct WidgetWorkflowPhase: Equatable, Sendable {
  public var total: Int
  public var done: Int
  public var running: Int

  public init(total: Int, done: Int, running: Int) {
    self.total = total
    self.done = done
    self.running = running
  }
}

/// Stan przebiegu (`state` w `workflows[]`): biegnie, ukończony albo przerwany.
public enum WidgetWorkflowState: String, Equatable, Sendable { case running, done, stopped }

/// Jak przebieg się skończył: `outcome` z rekordu Claude Code (demon FOCUS-WF, `core/.../workflows.ts`).
public enum WidgetWorkflowOutcome: String, Equatable, Sendable { case completed, failed, killed }

/// Przebieg workflow agenta (`workflows[]` wiersza, `core/.../workflows.ts`), wybór jak tarcza modułu (`dock-page.ts`
/// `wfFocus`): pierwszy ze `state: "running"` i `total > 0`; bez takiego najnowszy zakończony (`endedAt`, inaczej
/// `updatedAt`) z `outcome`. `total`/`done` = pod-agenci, `phases` = fazy z tytułem.
public struct WidgetWorkflow: Equatable, Sendable {
  public var total: Int
  public var done: Int
  public var phases: [WidgetWorkflowPhase]
  /// Identyfikator przebiegu (`wf_…`); nil = brak pola. Zatrzask linii (`WidgetWingPulse`) trzyma się jednego przebiegu.
  public var id: String?
  public var state: WidgetWorkflowState
  /// Tylko zakończony przebieg demona FOCUS-WF; nil = biegnie albo stary demon.
  public var outcome: WidgetWorkflowOutcome?
  /// Koniec przebiegu (ms epoch demona, rekord Claude Code); nil = biegnie albo brak pola.
  public var endedAt: Double?
  /// nazwa przebiegu (`meta.name` skryptu; pusty = brak), start i ostatni ruch (ms demona; nil = brak).
  public var name: String = ""
  public var startedAt: Double?
  public var updatedAt: Double?

  public init(total: Int, done: Int, phases: [WidgetWorkflowPhase] = [], id: String? = nil,
              state: WidgetWorkflowState = .running, outcome: WidgetWorkflowOutcome? = nil, endedAt: Double? = nil,
              name: String = "", startedAt: Double? = nil, updatedAt: Double? = nil) {
    self.name = name
    self.startedAt = startedAt
    self.updatedAt = updatedAt
    self.total = total
    self.done = done
    self.phases = phases
    self.id = id
    self.state = state
    self.outcome = outcome
    self.endedAt = endedAt
  }

  public var isRunning: Bool { state == .running }

  /// Przebieg skończył się porażką (jak tarcza: `stopped`, `failed` albo `killed`).
  public var failed: Bool { !isRunning && (state == .stopped || outcome == .failed || outcome == .killed) }

  /// Postęp wszystkich pod-agentów razem (0…1).
  public var agentFraction: Double { total > 0 ? min(1, max(0, Double(done) / Double(total))) : 0 }

  /// Linia skrzydła (WIDGET-FAZY 14.11, wzór tarczy modułu `wfFrac` w `dock-page.ts`): domknięte fazy plus udział
  /// bieżącej (pierwszej z pracującym pod-agentem) przez liczbę faz. Start następnej fazy z nowymi pod-agentami linii
  /// nie cofa (liczeni razem pod-agenci by cofali: 4/5 → 6/9). Bez faz = pod-agenci razem.
  public var fraction: Double {
    guard !phases.isEmpty else { return agentFraction }
    let cur = phases.firstIndex { $0.running > 0 }
    var closed = 0.0, part = 0.0
    for (i, p) in phases.enumerated() {
      if p.total > 0 && p.done >= p.total { closed += 1 }
      else if i == cur && p.total > 0 { part = min(1, max(0, Double(p.done) / Double(p.total))) }
    }
    return min(1, (closed + part) / Double(phases.count))
  }

  /// Bieżąca faza (1…N): pierwsza z pracującym pod-agentem; bez takiej — liczba domkniętych faz. nil bez faz.
  public var currentPhase: Int? {
    guard !phases.isEmpty else { return nil }
    if let i = phases.firstIndex(where: { $0.running > 0 }) { return i + 1 }
    return phases.filter { $0.total > 0 && $0.done >= $0.total }.count
  }
}

/// Słowa sędziego dla bieżącego stanu (`report` wiersza; `judge.ts`).
public struct WidgetReport: Equatable, Sendable {
  public var topic: String
  public var now: String
  public var question: String

  public init(topic: String = "", now: String = "", question: String = "") {
    self.topic = topic
    self.now = now
    self.question = question
  }
}

/// Ślad sterowania z `/api/agents`: kto steruje (nazwa Maca), numer zadania `own-prompt` na tym Macu i od kiedy.
public struct WidgetMpControl: Equatable, Sendable {
  public var byName: String
  public var taskId: String
  public var since: Double

  public init(byName: String, taskId: String, since: Double) {
    self.byName = byName
    self.taskId = taskId
    self.since = since
  }
}

/// Wiersz agenta, tylko pola widgetu.
public struct WidgetAgent: Equatable, Sendable {
  public var id: String
  public var name: String
  /// `needs | working | done | idle | terminal`; nieznana wartość zostaje dosłownie (model traktuje ją jak `idle`).
  public var group: String
  /// `detail.kind`: `answer | confirm | asked | decide | stuck | error | doing | done | claimed | start | shell`.
  public var detailKind: String?
  public var detailText: String?
  /// `verdict` sędziego (np. `done_verified`, `needs_decision`, `stuck`, `error`); nil przed werdyktem.
  public var verdict: String?
  public var verdictAt: Double?
  public var report: WidgetReport?
  public var tasks: WidgetTasks?
  /// Przebieg workflow: biegnący albo najnowszy zakończony z `outcome` (gdy demon go podaje); nil = brak.
  public var workflow: WidgetWorkflow?
  /// wszystkie przebiegi wiersza (biegnące i zakończone z `outcome`), w kolejności demona.
  public var workflowRuns: [WidgetWorkflow] = []
  /// ms od początku bieżącej tury (tylko `working`).
  public var elapsedMs: Double?
  /// Ostatni znak życia (ms epoch demona).
  public var lastActive: Double?
  /// Wiersz z pamięci sesji (już nigdzie nie działa).
  public var closed: Bool
  /// Nigdy nie wystartował (tablica go chowa).
  public var empty: Bool
  /// `watched` wiersza (brak = stary demon). Model bierze obserwowanych z listy `watched` na górze (dec. 5).
  public var watched: Bool?
  /// `inPlugin`: wiersz ma żywy terminal hosta (plugin Obsidiana). nil = stary demon bez pola.
  public var inPlugin: Bool?
  /// Pytanie z opcjami (R2); nil = brak albo stary demon.
  public var question: WidgetAgentQuestion?
  /// Prośba o pozwolenie (R2, D9); nil = brak albo stary demon.
  public var permission: WidgetPermission?
  /// Tab pluginu wiersza (`tabId`, także „…@<widok>”); nil = brak albo stary demon.
  public var tabId: String?
  /// Demon może przerwać turę (Esc do terminala hosta, `POST /api/interrupt`); nil = stary demon (= nie).
  public var canInterrupt: Bool?
  /// Długość ostatniej zakończonej tury (R3 C1, `TurnClock`); nil = nieznana.
  public var turnMs: Double?
  /// Ostatnia tura była krótka (R3 S7) — tylko diagnostyka i testy.
  public var shortTurn: Bool = false
  /// FOLLOW (§6.1): śledzony wprost; nil = stary demon.
  public var followed: Bool?
  /// Śledzony przez grupę (id grupy, np. `tab:…`, `proj:…`).
  public var followedVia: String?
  /// Grupa wiersza w bieżącym źródle kropek.
  public var groupId: String?
  /// Sesja agenta (klucz lokalnego ukrycia we wcięciu: kończy się z sesją); nil = brak pola.
  public var sessionId: String?
  /// Klient sesji: `obsidian | claude-app | codex-app | terminal | background | other`.
  public var client: String?
  /// Projekt wiersza (`project: {id, label}`; repo, folder albo grupa własna).
  public var project: WidgetProjectRef?
  /// Ostatni człon katalogu roboczego sesji (`cwd`); nil = brak pola. Etykieta wiersza, gdy demon nie podaje projektu.
  public var folder: String?
  /// Dostawca sesji (`claude` | `codex`); stary demon bez pola = nil.
  public var provider: String?
  /// Sesja Codexa czeka na odpowiedź w Codexie (chwila zdarzenia, ms); nil albo 0 = nie czeka.
  public var pendingCodexAction: Double?

  /// Pozycja karty wtyczki z agentem (`mine.cards`, tryb kart): lista i kropki w kolejności kart; nil = wiersz spoza
  /// kart albo usługa bez trybu kart.
  public var cardOrder: Int?

  /// Agent wykonuje prompt z innego Twojego Maca (`mpControl`); nil = nie albo stara usługa. Widget pokazuje go
  /// tylko z włączonym Multiplayerem (`WidgetR3Context.trails`).
  public var mpControl: WidgetMpControl?

  /// Codex czeka na odpowiedź, której widget nie przyjmie: wiersz mówi „answer in Codex”.
  public var waitsInCodex: Bool { (pendingCodexAction ?? 0) > 0 }

  public init(id: String, name: String = "", group: String, detailKind: String? = nil, detailText: String? = nil,
              verdict: String? = nil, verdictAt: Double? = nil, report: WidgetReport? = nil, tasks: WidgetTasks? = nil,
              workflow: WidgetWorkflow? = nil, elapsedMs: Double? = nil, lastActive: Double? = nil, closed: Bool = false, empty: Bool = false,
              watched: Bool? = nil, inPlugin: Bool? = nil) {
    self.id = id
    self.name = name
    self.group = group
    self.detailKind = detailKind
    self.detailText = detailText
    self.verdict = verdict
    self.verdictAt = verdictAt
    self.report = report
    self.tasks = tasks
    self.workflow = workflow
    self.elapsedMs = elapsedMs
    self.lastActive = lastActive
    self.closed = closed
    self.empty = empty
    self.watched = watched
    self.inPlugin = inPlugin
  }

  /// Wiersz żywy i widoczny na tablicy (nie zamknięty, nie pusty).
  public var isLive: Bool { !closed && !empty }

  /// Etykieta miejsca pracy: projekt z demona, a bez niego folder sesji; nil = nic nie wiadomo.
  public var placeLabel: String? {
    if let l = project?.label.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty { return l }
    return folder
  }

  /// Ostatni człon ścieżki bez znaków sterujących; „/”, pusta albo sam separator = nil.
  public static func folder(of cwd: String) -> String? {
    let last = cwd.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    let clean = last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    let s = String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespaces)
    return s.isEmpty ? nil : s
  }
}

/// Komentarz Glauki przy alarmie (`remark` z DT-12; stary demon go nie ma).
public struct WidgetRemark: Equatable, Sendable {
  /// `ok | fail | urgent` (inna wartość zostaje dosłownie, model ją pomija).
  public var tone: String
  public var text: String

  public init(tone: String, text: String) {
    self.tone = tone
    self.text = text
  }
}

/// Wpis `alarms[]` (K0-55, K0-81): obserwowany wszedł w `done` albo `needs`.
public struct WidgetAlarm: Equatable, Sendable {
  /// Identyfikator agenta (ten sam co `WidgetAgent.id`; ack: `POST /api/alarm/ack {id}`).
  public var id: String
  /// `done | needs`.
  public var kind: String
  /// Chwila alarmu (ms epoch demona).
  public var at: Double
  public var remark: WidgetRemark?
  /// Długość zakończonej tury w ms (UX1 P4); nil = nieznana albo stary demon.
  public var turnMs: Double?
  /// Krótka tura (poniżej progu uwagi demona `attentionMinTurnMs`, domyślnie 60 s): bez dźwięku i bez rozwinięcia
  /// widgetu, kropka zostaje. nil = stary demon (zachowanie jak dawniej: każdy alarm rozwija).
  public var quiet: Bool?
  /// Kto podniósł alarm (R3: `"superagent"` — blokada auto, limit, zgoda w sesji auto); nil = zwykły alarm.
  public var source: String?
  /// Kod blokady przy alarmie superagenta (np. `never:push`); nil = brak.
  public var reason: String?

  public init(id: String, kind: String, at: Double, remark: WidgetRemark? = nil, turnMs: Double? = nil,
              quiet: Bool? = nil) {
    self.id = id
    self.kind = kind
    self.at = at
    self.remark = remark
    self.turnMs = turnMs
    self.quiet = quiet
  }
}

/// Wpis `closing[]`: zamknięcie w toku z oknem „Undo” (K0-58).
public struct WidgetClosing: Equatable, Sendable {
  public var closeId: String
  public var ids: [String]
  /// Chwila wykonania SIGTERM (ms epoch demona; odliczać względem `AgentsSnapshot.now`).
  public var at: Double

  public init(closeId: String, ids: [String], at: Double) {
    self.closeId = closeId
    self.ids = ids
    self.at = at
  }
}

/// Stan tabu pluginu (WIDGET2, kontrakt tabów 14.11): najpilniejszy stan otwartych terminali agentów w tabie.
public enum WidgetTabState: String, Equatable, Sendable, CaseIterable {
  case needs, stuck, working, done, idle

  /// needs > stuck > working > done > idle (do testów i porządku; kolejność kropek = `order` tabu).
  public var rank: Int {
    switch self {
    case .needs: return 4
    case .stuck: return 3
    case .working: return 2
    case .done: return 1
    case .idle: return 0
    }
  }
}

/// Wpis `tabs[]` (WIDGET2): tab pluginu Obsidiana z liczbą OTWARTYCH terminali agentów. Demon liczy go tylko
/// z żywych terminali hostów; stary plugin (bez `tabId` w faktach terminala) = brak pola `tabs` w ogóle.
public struct WidgetTab: Equatable, Sendable {
  public var id: String
  /// Nazwa tabu przycięta przez plugin do 15 znaków („Main”, „Docs”, „Deck”).
  public var name: String
  public var order: Int
  /// Nieznana wartość = `idle`.
  public var state: WidgetTabState
  /// Otwarte terminale agentów w tabie.
  public var open: Int

  public init(id: String, name: String, order: Int, state: WidgetTabState, open: Int) {
    self.id = id
    self.name = name
    self.order = order
    self.state = state
    self.open = open
  }
}

/// Migawka `GET /api/agents?monitor=1` w kształcie widgetu.
public struct AgentsSnapshot: Equatable, Sendable {
  /// Jedyna ścieżka odczytu agentów w aplikacji (strażnik planu: każde trafienie trasy agentów ma `monitor=1`).
  public static let path = "/api/agents?monitor=1"

  /// Zegar demona (ms epoch); nil u bardzo starego demona.
  public var now: Double?
  /// Obserwowani w kolejności z demona (`watched` na górze; K0-55, limit 5).
  public var watched: [String]
  public var alarms: [WidgetAlarm]
  public var closing: [WidgetClosing]
  public var agents: [WidgetAgent]
  /// Wiersze pominięte przez zły typ pola (diagnostyka; liczba, bez treści).
  public var droppedRows: Int
  /// `settings.alarmSound` (dźwięk gra demon, K0-81; widget tylko pokazuje znaczek).
  public var alarmSound: Bool?
  /// `settings.glauka` (DT-12, klucz `dockGlauka`): `false` = wiersz Glauki schowany; nil = stary demon (szablon lokalny).
  public var glauka: Bool?
  /// `commander.voice.language` (`pl | en`): język czytania na głos (DT-10), bez `GET /api/config`.
  public var voiceLanguage: String?
  /// `commander.plannerAvailable` (mikrofon do Glauki ma sens tylko przy planerze).
  public var plannerAvailable: Bool?
  /// `commander.maxMessageChars`.
  public var maxMessageChars: Int?
  /// `spawn.available` (karta Start, DT-11).
  public var spawnAvailable: Bool?
  /// `spawn.providers` (`claude`, `codex`): binarki, którymi usługa umie uruchomić agenta; nil = brak pola.
  public var spawnProviders: [String]?
  /// Nowy agent otworzy się w oknie Terminala: usługa nie ma hosta z `spawn` (wtyczka Obsidiana), a ma drogę Terminala
  /// (`spawn.hosts` puste, `spawn.targets` z `terminal`). nil = nie wiadomo (stara usługa bez pól).
  public var spawnOpensTerminal: Bool?
  /// `net.online` (nil = jeszcze nie wiadomo).
  public var netOnline: Bool?
  /// `tabs` (WIDGET2): taby pluginu; nil = stary plugin/demon bez pola (widget pokazuje wtedy otwartych agentów).
  public var tabs: [WidgetTab]?
  /// `mine` (R2, D7): moi agenci policzeni w demonie; nil = stary demon (widget jak przed R2).
  public var mine: WidgetMine?
  /// `focusMode` (R3 S1); nil = stary demon albo funkcja wyłączona (bez gestu skupienia i bez menu prawego kliku).
  public var focusMode: WidgetFocusModeState?
  /// `workflowEnds` (R3 S3), najnowszy pierwszy; nil = stary demon (bez karty końca, zostaje alarm).
  public var workflowEnds: [WidgetWorkflowEnd]?
  /// `away` (R3 S6); nil = stary demon albo `awayAfterMs = 0`.
  public var away: WidgetAwayState?
  /// FOLLOW (§6.1): jeden zbiór śledzonych; nil = stary demon (UI R3 bez zmian).
  public var follow: WidgetFollowState?
  /// Kropki ze stacku (§3); nil = stary demon (kropki z `tabs`).
  public var groups: WidgetGroupsState?
  /// Zawężenie do projektu (tylko przy `?filter=`); nil = bez filtra albo stary demon.
  public var filter: WidgetFilterState?
  /// `projects[]` (Settings › Customize); nil = brak pola.
  public var projects: [WidgetProjectRow]?
  /// `asks`: okna agentów czekające na człowieka (pytanie, zgoda) z kluczem okna; nil = stary demon bez pola.
  public var asks: [WidgetAsk]?

  public init(now: Double? = nil, watched: [String] = [], alarms: [WidgetAlarm] = [], closing: [WidgetClosing] = [],
              agents: [WidgetAgent] = [], droppedRows: Int = 0) {
    self.now = now
    self.watched = watched
    self.alarms = alarms
    self.closing = closing
    self.agents = agents
    self.droppedRows = droppedRows
  }

  public static func decode(_ data: Data) throws -> AgentsSnapshot {
    let r = JSONFields(try DaemonJSON.rootObject(data), path: "")
    var s = AgentsSnapshot()
    s.now = try? r.optDouble("now")
    s.watched = (try? r.optStrings("watched")) ?? []
    s.alarms = lenientObjects(r, "alarms").compactMap { try? decodeAlarm($0) }
    s.closing = lenientObjects(r, "closing").compactMap { try? decodeClosing($0) }
    var dropped = 0
    for row in lenientObjects(r, "agents") {
      if let a = try? decodeAgent(row) { s.agents.append(a) } else { dropped += 1 }
    }
    s.droppedRows = dropped
    if let st = try? r.optObject("settings") {
      s.alarmSound = try? st.optBool("alarmSound")
      s.glauka = try? st.optBool("glauka")
    }
    if let c = try? r.optObject("commander") {
      s.plannerAvailable = try? c.optBool("plannerAvailable")
      s.maxMessageChars = try? c.optInt("maxMessageChars")
      if let v = try? c.optObject("voice") { s.voiceLanguage = try? v.optString("language") }
    }
    if let sp = try? r.optObject("spawn") {
      s.spawnAvailable = try? sp.optBool("available")
      s.spawnProviders = (try? sp.optStrings("providers")) ?? nil
      if let targets = (try? sp.optStrings("targets")) ?? nil, let hosts = sp.raw("hosts") as? [Any] {
        s.spawnOpensTerminal = hosts.isEmpty && targets.contains("terminal")
      }
    }
    if let n = try? r.optObject("net") { s.netOnline = try? n.optBool("online") }
    if r.raw("tabs") is [Any] {
      s.tabs = lenientObjects(r, "tabs").compactMap { try? decodeTab($0) }
    }
    s.mine = decodeMine(r)
    applyCards(r, to: &s)
    s.focusMode = decodeFocusMode(r)
    s.workflowEnds = decodeWorkflowEnds(r)
    s.away = decodeAway(r)
    s.follow = decodeFollow(r)
    s.groups = decodeGroups(r)
    s.filter = decodeFilter(r)
    s.projects = decodeProjects(r)
    if r.raw("asks") is [Any] {
      s.asks = lenientObjects(r, "asks").compactMap { o in
        guard let id = (try? o.optString("id")) ?? nil, let key = (try? o.optString("key")) ?? nil,
              !id.isEmpty, !key.isEmpty else { return nil }
        return WidgetAsk(id: id, key: key)
      }
    }
    return s
  }

  /// Tryb kart (`mine.cards`, `mine.cardNames`): wiersz karty dostaje pozycję karty i nazwę karty (wiersz bez wpisu
  /// nazwy zostaje przy swojej). Brak pól = stara usługa albo osoba bez wtyczki: wiersze bez zmian.
  static func applyCards(_ r: JSONFields, to s: inout AgentsSnapshot) {
    guard let m = (try? r.optObject("mine")) ?? nil, let cards = (try? m.optStrings("cards")) ?? nil, !cards.isEmpty else { return }
    var names: [String: String] = [:]
    if let n = (try? m.optObject("cardNames")) ?? nil {
      for (id, v) in n.object {
        if let t = v as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { names[id] = t }
      }
    }
    let order = Dictionary(cards.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    for i in s.agents.indices {
      guard let o = order[s.agents[i].id] else { continue }
      s.agents[i].cardOrder = o
      if let n = names[s.agents[i].id] { s.agents[i].name = n }
    }
  }

  /// Lista obiektów pod kluczem; brak, `null`, zły typ listy = pusta; elementy niebędące obiektami pomijane.
  static func lenientObjects(_ r: JSONFields, _ k: String) -> [JSONFields] {
    guard let a = r.raw(k) as? [Any] else { return [] }
    return a.enumerated().compactMap { i, e in
      (e as? [String: Any]).map { JSONFields($0, path: "\(r.key(k))[\(i)]") }
    }
  }

  static func decodeAgent(_ a: JSONFields) throws -> WidgetAgent {
    var w = WidgetAgent(id: try a.string("id"), name: try a.optString("name") ?? "", group: try a.string("group"))
    if let d = try a.optObject("detail") {
      w.detailKind = try d.optString("kind")
      w.detailText = try d.optString("text")
    }
    w.verdict = try a.optString("verdict")
    w.verdictAt = try a.optDouble("verdictAt")
    if let rp = try a.optObject("report") {
      w.report = WidgetReport(topic: try rp.optString("topic") ?? "", now: try rp.optString("now") ?? "",
                              question: try rp.optString("question") ?? "")
    }
    if let t = try a.optObject("tasks") {
      w.tasks = WidgetTasks(done: try t.int("done"), total: try t.int("total"), current: try t.optString("current") ?? "")
    }
    w.workflow = decodeWorkflow(a)
    w.workflowRuns = decodeWorkflowRuns(a)
    w.elapsedMs = try a.optDouble("elapsedMs")
    w.lastActive = try a.optDouble("lastActive")
    w.closed = try a.optBool("closed") ?? false
    w.empty = try a.optBool("empty") ?? false
    w.watched = try a.optBool("watched")
    w.inPlugin = try a.optBool("inPlugin")
    w.question = decodeQuestion(a)
    w.permission = decodePermission(a)
    // R3 (kontrakt §3.1): pola pobłażliwe — zły typ = brak pola, wiersz zostaje.
    w.tabId = (try? a.optString("tabId")) ?? nil
    w.canInterrupt = (try? a.optBool("canInterrupt")) ?? nil
    w.turnMs = (try? a.optDouble("turnMs")) ?? nil
    w.shortTurn = ((try? a.optBool("shortTurn")) ?? nil) ?? false
    // FOLLOW (§6.1): pobłażliwie jak R3.
    w.followed = (try? a.optBool("followed")) ?? nil
    w.followedVia = ((try? a.optString("followedVia")) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    w.groupId = (try? a.optString("groupId")) ?? nil
    w.sessionId = ((try? a.optString("sessionId")) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    w.client = (try? a.optString("client")) ?? nil
    w.project = decodeProjectRef(a)
    w.folder = ((try? a.optString("cwd")) ?? nil).flatMap(WidgetAgent.folder(of:))
    w.provider = (try? a.optString("provider")) ?? nil
    w.pendingCodexAction = (try? a.optDouble("pendingCodexAction")) ?? nil
    w.mpControl = decodeControl(a)
    return w
  }

  /// `mpControl {byName, taskId, since}` pobłażliwie: brak pola albo zły kształt = nil, wiersz zostaje.
  static func decodeControl(_ a: JSONFields) -> WidgetMpControl? {
    guard let c = (try? a.optObject("mpControl")) ?? nil,
          let task = (try? c.optString("taskId")) ?? nil, !task.isEmpty,
          let since = (try? c.optDouble("since")) ?? nil else { return nil }
    return WidgetMpControl(byName: ((try? c.optString("byName")) ?? nil) ?? "", taskId: task, since: since)
  }

  /// Przebieg z `workflows[]` jak tarcza modułu: pierwszy biegnący, bez niego najnowszy zakończony z `outcome`
  /// (pobłażliwie: zły kształt = pominięty, wiersz zostaje). Zakończony bez `outcome` (stary demon, przebieg bez
  /// rekordu) jest pomijany jak dawniej.
  static func decodeWorkflow(_ a: JSONFields) -> WidgetWorkflow? {
    var ended: (run: WidgetWorkflow, at: Double)?
    for w in lenientObjects(a, "workflows") {
      guard let state = (try? w.optString("state")).flatMap(WidgetWorkflowState.init(rawValue:)),
            let total = try? w.optInt("total"), total > 0 else { continue }
      let done = max(0, min(total, (try? w.optInt("done")) ?? 0))
      let phases = lenientObjects(w, "phases").compactMap { p -> WidgetWorkflowPhase? in
        guard let title = try? p.optString("title"), !title.isEmpty else { return nil }
        return WidgetWorkflowPhase(total: max(0, (try? p.optInt("total")) ?? 0), done: max(0, (try? p.optInt("done")) ?? 0),
                                   running: max(0, (try? p.optInt("running")) ?? 0))
      }
      let id = try? w.optString("id")
      if state == .running { return WidgetWorkflow(total: total, done: done, phases: phases, id: id) }
      guard let outcome = (try? w.optString("outcome")).flatMap(WidgetWorkflowOutcome.init(rawValue:)) else { continue }
      let endedAt = try? w.optDouble("endedAt")
      let at = endedAt ?? (try? w.optDouble("updatedAt")) ?? 0
      if let e = ended, e.at >= at { continue }
      ended = (WidgetWorkflow(total: total, done: done, phases: phases, id: id, state: state, outcome: outcome,
                              endedAt: endedAt), at)
    }
    return ended?.run
  }

  /// każdy przebieg z `workflows[]` (te same reguły co `decodeWorkflow`: `total > 0`, zakończony
  /// tylko z `outcome`), z nazwą i czasami. Stary demon (jeden przebieg albo bez nazw) = lista 0–1 elementów.
  static func decodeWorkflowRuns(_ a: JSONFields) -> [WidgetWorkflow] {
    lenientObjects(a, "workflows").compactMap { w -> WidgetWorkflow? in
      guard let state = (try? w.optString("state")).flatMap(WidgetWorkflowState.init(rawValue:)),
            let total = try? w.optInt("total"), total > 0 else { return nil }
      let outcome = (try? w.optString("outcome")).flatMap(WidgetWorkflowOutcome.init(rawValue:))
      if state != .running && outcome == nil { return nil }
      let phases = lenientObjects(w, "phases").compactMap { p -> WidgetWorkflowPhase? in
        guard let title = try? p.optString("title"), !title.isEmpty else { return nil }
        return WidgetWorkflowPhase(total: max(0, (try? p.optInt("total")) ?? 0), done: max(0, (try? p.optInt("done")) ?? 0),
                                   running: max(0, (try? p.optInt("running")) ?? 0))
      }
      return WidgetWorkflow(total: total, done: max(0, min(total, (try? w.optInt("done")) ?? 0)), phases: phases,
                            id: try? w.optString("id"), state: state, outcome: state == .running ? nil : outcome,
                            endedAt: state == .running ? nil : (try? w.optDouble("endedAt")) ?? nil,
                            name: ((try? w.optString("name")) ?? nil) ?? "",
                            startedAt: (try? w.optDouble("startedAt")) ?? nil, updatedAt: (try? w.optDouble("updatedAt")) ?? nil)
    }
  }

  /// Wpis `tabs[]`; bez `id` = pominięty, brak `order` = 0, nieznany `state` = `idle`, brak `open` = 0.
  static func decodeTab(_ t: JSONFields) throws -> WidgetTab {
    let state = (try t.optString("state")).flatMap(WidgetTabState.init(rawValue:)) ?? .idle
    return WidgetTab(id: try t.string("id"), name: try t.optString("name") ?? "", order: try t.optInt("order") ?? 0,
                     state: state, open: max(0, try t.optInt("open") ?? 0))
  }

  static func decodeAlarm(_ a: JSONFields) throws -> WidgetAlarm {
    var w = WidgetAlarm(id: try a.string("id"), kind: try a.string("kind"), at: try a.optDouble("at") ?? 0,
                        turnMs: try? a.optDouble("turnMs"), quiet: try? a.optBool("quiet"))
    if let rm = try a.optObject("remark"), let tone = try rm.optString("tone"), let text = try rm.optString("text"),
       !text.isEmpty {
      w.remark = WidgetRemark(tone: tone, text: text)
    }
    w.source = (try? a.optString("source")) ?? nil
    w.reason = (try? a.optString("reason")) ?? nil
    return w
  }

  static func decodeClosing(_ c: JSONFields) throws -> WidgetClosing {
    WidgetClosing(closeId: try c.string("closeId"), ids: try c.optStrings("ids") ?? [], at: try c.optDouble("at") ?? 0)
  }
}
