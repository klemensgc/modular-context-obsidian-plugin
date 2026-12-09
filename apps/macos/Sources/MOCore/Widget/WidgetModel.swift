// Model widgetu (WP-DESKTOP DT-5; K0-77, K0-79, K0-80, K0-81): z migawki demona liczy to, co widget rysuje —
// kropki po bokach wcięcia, tarczę obserwowanego z pierścieniem, jedną linię „kto czeka” i kolejkę alarmów
// z tonem. Czysta funkcja migawki (bez zegara, bez AppKit); widok (DT-6) i alarm (DT-7) tylko czytają.
//
// Reguły (makieta `Notch-spoczynek`, decyzje 2, 5, 6):
// - kropki: lewa strona = pracujący (pomarańcz), prawa = czeka na Ciebie (bursztyn), błąd/utknięcie (czerwień),
//   skończył (zieleń); bezczynni, terminale, wiersze zamknięte i puste — bez kropki; agent na tarczy nie ma
//   osobnej kropki (jest pierścieniem); najwyżej `maxDotsPerSide` kropek na stronę, nadmiar jako liczba;
// - tarcza (focus) WYŁĄCZNIE z listy `watched` demona (dec. 5, K0-80): bez obserwowanego — brak tarczy, nawet gdy
//   wiersze mają `watched: true` (stary/rozjechany stan); kilku obserwowanych → najpilniejszy: pyta > pracuje >
//   reszta, remis = kolejność z `watched` (K0 założenia robocze); pierścień z `tasks`, bez `tasks` — bez miary;
// - „kto czeka”: jedna linia, żywe wiersze `needs` poza agentem z tarczy; najpierw czekający na decyzję/odpowiedź,
//   potem błędy, w obrębie — najdłużej czekający; tekst = pytanie sędziego albo `detail.text`; reszta jako liczba;
// - prawe skrzydło pasa (WIDGET2: kropki z prawej to taby pluginu Obsidiana, nie pojedynczy
//   agenci): `tabs` z demona (kolejność `order`, najwyżej `maxTabDots`, bez „+N”);
//   stary plugin bez pola `tabs` → `openDots`: tylko OTWARCI agenci (żywy terminal hosta, `inPlugin`, albo pracujący
//   gdziekolwiek), nie bezczynni, najwyżej `maxOpenDots`, bez „+N”. Sesje „Obsidian · closed terminal” i stare tty
//   ze stanem `done`/`needs` nie dają kropki (inaczej licznik „+N” puchnie);
// - ton alarmu: `remark.tone` z demona (DT-12), a bez niego z wiersza (DT-zwiad §5): `needs` + `stuck`/`error`
//   (detail albo werdykt) → fail, inne `needs` → urgent, `done` → ok; pierwszeństwo urgent > fail > ok.
import Foundation

/// Rodzaj kropki (kolor z tokenów `dock-page.ts`: `--cu`, `--amber`, `--red`, `--green`).
public enum WidgetDotKind: String, Equatable, Sendable, CaseIterable {
  case working, waiting, failed, done
}

public struct WidgetDot: Equatable, Sendable {
  public var agentId: String
  public var kind: WidgetDotKind

  public init(agentId: String, kind: WidgetDotKind) {
    self.agentId = agentId
    self.kind = kind
  }
}

/// Ton zdarzenia (Glauka, kropka po alarmie).
public enum WidgetTone: String, Equatable, Sendable, CaseIterable {
  case ok, fail, urgent

  /// urgent > fail > ok.
  public var rank: Int {
    switch self {
    case .urgent: return 2
    case .fail: return 1
    case .ok: return 0
    }
  }
}

/// Pierścień tarczy obserwowanego.
public enum WidgetRing: Equatable, Sendable {
  /// `tasks` jest: ile z ilu.
  case measured(done: Int, total: Int)
  /// Bez `tasks`: pierścień bez miary (sam stan).
  case unmeasured

  public var fraction: Double? {
    guard case let .measured(done, total) = self, total > 0 else { return nil }
    return min(1, max(0, Double(done) / Double(total)))
  }
}

/// Ślad aktywności obserwowanego: zmiana któregokolwiek pola między migawkami = akcja agenta
/// (iskra na czole linii postępu). `lastActive`, `detail` (rodzaj i tekst), postęp zadań i pod-agentów workflow.
public struct WidgetActivity: Equatable, Sendable {
  public var lastActive: Double?
  public var detailKind: String?
  public var detailText: String?
  public var tasksDone: Int?
  public var workflowDone: Int?

  public init(lastActive: Double? = nil, detailKind: String? = nil, detailText: String? = nil, tasksDone: Int? = nil,
              workflowDone: Int? = nil) {
    self.lastActive = lastActive
    self.detailKind = detailKind
    self.detailText = detailText
    self.tasksDone = tasksDone
    self.workflowDone = workflowDone
  }

  public init(_ a: WidgetAgent) {
    self.init(lastActive: a.lastActive, detailKind: a.detailKind, detailText: a.detailText, tasksDone: a.tasks?.done,
              workflowDone: a.workflow?.done)
  }
}

/// Tarcza obserwowanego agenta (K0-80).
public struct WidgetFocus: Equatable, Sendable {
  public var agentId: String
  public var name: String
  public var group: String
  public var ring: WidgetRing
  /// Linia pod nazwą: bieżące zadanie, słowa sędziego albo `detail.text` (pusty = brak).
  public var status: String
  /// Czas tury (tylko `working`).
  public var elapsedMs: Double?
  /// Ilu obserwowanych jest w sumie (tarcza pokazuje jednego).
  public var watchedCount: Int
  /// `needs` z błędem albo utknięciem (`detail.kind` / werdykt `stuck`/`error`): tarcza czerwona.
  public var failed: Bool
  /// Workflow obserwowanego (ANIM: lewe skrzydło liczy fazy i postęp): biegnący albo zakończony, którego koniec czeka
  /// na skrzydle (WIDGET-FAZY: ptaszek albo czerwona kropka); nil = brak albo nowa tura agenta go zostawiła.
  public var workflow: WidgetWorkflow?
  /// Ślad aktywności do iskry (ANIM).
  public var activity: WidgetActivity

  public init(agentId: String, name: String, group: String, ring: WidgetRing, status: String, elapsedMs: Double?,
              watchedCount: Int, failed: Bool = false, workflow: WidgetWorkflow? = nil,
              activity: WidgetActivity = WidgetActivity()) {
    self.failed = failed
    self.workflow = workflow
    self.activity = activity
    self.agentId = agentId
    self.name = name
    self.group = group
    self.ring = ring
    self.status = status
    self.elapsedMs = elapsedMs
    self.watchedCount = watchedCount
  }
}

/// Jedna linia „kto czeka” (K0-79).
public struct WidgetWaitingLine: Equatable, Sendable {
  public var agentId: String
  public var name: String
  public var text: String
  public var tone: WidgetTone
  /// Ilu jeszcze czeka poza tym jednym.
  public var more: Int

  public init(agentId: String, name: String, text: String, tone: WidgetTone, more: Int) {
    self.agentId = agentId
    self.name = name
    self.text = text
    self.tone = tone
    self.more = more
  }
}

/// Alarm w kolejce widgetu (K0-81; ack i kropka do kliknięcia: DT-7).
public struct WidgetAlarmItem: Equatable, Sendable {
  public var agentId: String
  public var kind: String
  public var at: Double
  public var tone: WidgetTone
  /// Nazwa agenta (pusty, gdy wiersza już nie ma).
  public var name: String
  /// Komentarz Glauki z demona (DT-12), jeśli jest.
  public var remark: String?
  /// Pytanie albo bieżąca linia wiersza (alarm „pyta”: pytanie sędziego; pusty = brak).
  public var detail: String
  /// Krótka tura (UX1 P4, pole `quiet` demona): alarm nie rozwija widgetu i nie ma znaczka dźwięku; kropka zostaje.
  /// Stary demon bez pola = false (jak dawniej).
  public var quiet: Bool
  /// R3: alarm podniesiony przez superagenta (blokada, limit, zgoda w sesji auto) — przerywa jak dzwonek.
  public var source: String?

  public init(agentId: String, kind: String, at: Double, tone: WidgetTone, name: String, remark: String?,
              detail: String = "", quiet: Bool = false, source: String? = nil) {
    self.source = source
    self.agentId = agentId
    self.kind = kind
    self.at = at
    self.tone = tone
    self.name = name
    self.remark = remark
    self.detail = detail
    self.quiet = quiet
  }

  /// Tożsamość wpisu: ten sam agent z nowym `at` to nowy alarm (demon nadpisuje alarm przy kolejnym przejściu).
  public var key: String { "\(agentId)@\(Int64(at))" }
}

/// Model widgetu z jednej migawki.
public struct WidgetModel: Equatable, Sendable {
  public static let maxDotsPerSide = 6
  /// Kropek tabów w prawym skrzydle (bez „+N”).
  public static let maxTabDots = 6
  /// Kropek otwartych agentów, gdy demon nie podaje tabów (bez „+N”).
  public static let maxOpenDots = 5

  public var leftDots: [WidgetDot]
  public var rightDots: [WidgetDot]
  /// Kropki niepokazane z braku miejsca (lewa, prawa).
  public var leftOverflow: Int
  public var rightOverflow: Int
  public var focus: WidgetFocus?
  public var waiting: WidgetWaitingLine?
  /// Alarmy od najstarszego.
  public var alarms: [WidgetAlarmItem]
  /// Zegar demona z migawki (odliczanie „Undo” względem niego, nie zegara aplikacji).
  public var daemonNow: Double?
  /// `settings.glauka` (nil = stary demon), `settings.alarmSound`, `commander.plannerAvailable` z migawki.
  public var glauka: Bool?
  public var alarmSound: Bool?
  public var plannerAvailable: Bool?
  /// Taby pluginu w kolejności `order` (nil = stary plugin/demon bez pola `tabs`).
  public var tabs: [WidgetTab]?
  /// Otwarci, nie-bezczynni agenci (bez tarczy) w kolejności kropek: błąd, czeka, pracuje, skończył. Pas pokazuje
  /// najwyżej `maxOpenDots` (po odjęciu agentów z alarmem), tylko gdy `tabs == nil`.
  public var openDots: [WidgetDot] = []
  /// `mine` z demona (R2, D7); nil = stary demon: tarcza z `watched`, treść jak przed R2.
  public var mine: WidgetMine?
  /// Wiersze agentów z `mine` (visible + others) po identyfikatorze; puste bez `mine`.
  public var rows: [String: WidgetAgent] = [:]
  /// `asks` usługi: okna czekające na człowieka (nil = stary demon); nowe pokazuje `WidgetAskTracker`.
  public var asks: [WidgetAsk]?
  /// R3: skupienie (S1), księga końców workflowów (S3), nieobecność (S6); nil = stary demon.
  public var focusMode: WidgetFocusModeState?
  public var workflowEnds: [WidgetWorkflowEnd]?
  public var away: WidgetAwayState?
  /// FOLLOW (§6.1): śledzone, kropki ze stacku, filtr, projekty; nil = stary demon.
  public var follow: WidgetFollowState?
  public var groups: WidgetGroupsState?
  public var filter: WidgetFilterState?
  public var projects: [WidgetProjectRow]?

  public init(leftDots: [WidgetDot] = [], rightDots: [WidgetDot] = [], leftOverflow: Int = 0, rightOverflow: Int = 0,
              focus: WidgetFocus? = nil, waiting: WidgetWaitingLine? = nil, alarms: [WidgetAlarmItem] = [],
              daemonNow: Double? = nil) {
    self.leftDots = leftDots
    self.rightDots = rightDots
    self.leftOverflow = leftOverflow
    self.rightOverflow = rightOverflow
    self.focus = focus
    self.waiting = waiting
    self.alarms = alarms
    self.daemonNow = daemonNow
  }

  /// Pusty model (demon nie działa, przed pierwszym odczytem): bez kropek, bez tarczy.
  public static let empty = WidgetModel()

  /// Najpilniejszy ton wśród alarmów (kropka po alarmie, DT-7); nil bez alarmów.
  public var topAlarmTone: WidgetTone? { alarms.map(\.tone).max { $0.rank < $1.rank } }

  /// Alarmy, których nie było w poprzednim modelu (po kluczu). Pierwszy model po starcie (`previous == nil`) nie
  /// zgłasza nic: alarm sprzed uruchomienia aplikacji zostaje kropką, bez samorzutnego rozwijania.
  public func newAlarms(since previous: WidgetModel?) -> [WidgetAlarmItem] {
    guard let previous else { return [] }
    let old = Set(previous.alarms.map(\.key))
    return alarms.filter { !old.contains($0.key) }
  }

  /// Nowe alarmy, które rozwijają widget (UX1 P4: „jak wygaszacz”): bez cichych — tura krótsza niż próg uwagi demona
  /// (`/effort`, szybka odpowiedź) zmienia tylko kolor kropki.
  public func newLoudAlarms(since previous: WidgetModel?) -> [WidgetAlarmItem] {
    newAlarms(since: previous).filter { !$0.quiet }
  }

  // MARK: budowa

  public init(snapshot s: AgentsSnapshot) {
    let live = s.agents.filter(\.isLive)
    let byId = Dictionary(s.agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    // Tarcza: tylko z `watched` (dec. 5). R2 (D5): przy `mine` lewe skrzydło niesie PRZYPIĘTYCH, najpilniejszy
    // (czeka > skończył > pracuje > reszta) — z tej samej tarczy liczą się motyw i liczby.
    mine = s.mine
    asks = s.asks
    let candidates = s.mine.map { mn in mn.visible.filter { mn.pin($0).pinned } } ?? s.watched
    let watchedRows = candidates.enumerated().compactMap { i, id -> (Int, WidgetAgent)? in
      guard let a = byId[id], a.isLive else { return nil }
      return (i, a)
    }
    let prio: (WidgetAgent) -> Int = s.mine != nil ? WidgetUrgency.rank : WidgetModel.focusPriority
    let focusRow = watchedRows.min { l, r in
      let (pl, pr) = (prio(l.1), prio(r.1))
      return pl != pr ? pl < pr : l.0 < r.0
    }?.1
    if let mn = s.mine {
      for id in mn.visible + mn.others { if let a = byId[id], a.isLive { rows[id] = a } }
    }
    if let f = focusRow {
      focus = WidgetFocus(
        agentId: f.id, name: f.name, group: f.group,
        ring: f.tasks.map { .measured(done: $0.done, total: $0.total) } ?? .unmeasured,
        status: f.group == "needs" ? WidgetModel.waitingText(f) : WidgetModel.statusLine(f),
        elapsedMs: f.group == "working" ? f.elapsedMs : nil,
        watchedCount: watchedRows.count, failed: f.group == "needs" && WidgetModel.isFailure(f),
        workflow: WidgetModel.focusWorkflow(f, now: s.now), activity: WidgetActivity(f))
    } else {
      focus = nil
    }

    // Kropki (bez agenta z tarczy).
    var left: [WidgetDot] = []
    var waitingDots: [WidgetDot] = [], failedDots: [WidgetDot] = [], doneDots: [WidgetDot] = []
    for a in live where a.id != focusRow?.id {
      guard let k = WidgetModel.dotKind(a) else { continue }
      let d = WidgetDot(agentId: a.id, kind: k)
      switch k {
      case .working: left.append(d)
      case .waiting: waitingDots.append(d)
      case .failed: failedDots.append(d)
      case .done: doneDots.append(d)
      }
    }
    let right = waitingDots + failedDots + doneDots
    let cap = WidgetModel.maxDotsPerSide
    leftOverflow = max(0, left.count - cap)
    rightOverflow = max(0, right.count - cap)
    leftDots = Array(left.prefix(cap))
    rightDots = Array(right.prefix(cap))

    // „Kto czeka”.
    let needs = live.filter { $0.group == "needs" && $0.id != focusRow?.id }
    let ordered = needs.enumerated().sorted { l, r in
      let (tl, tr) = (WidgetModel.rowTone(l.element), WidgetModel.rowTone(r.element))
      if tl.rank != tr.rank { return tl.rank > tr.rank }
      let (al, ar) = (l.element.lastActive ?? .infinity, r.element.lastActive ?? .infinity)
      return al != ar ? al < ar : l.offset < r.offset
    }.map(\.element)
    if let w = ordered.first {
      waiting = WidgetWaitingLine(agentId: w.id, name: w.name, text: WidgetModel.waitingText(w),
                                  tone: WidgetModel.rowTone(w), more: ordered.count - 1)
    } else {
      waiting = nil
    }

    // Alarmy.
    alarms = s.alarms.map { al in
      let row = byId[al.id]
      let detail = row.map { al.kind == "needs" ? WidgetModel.waitingText($0) : WidgetModel.statusLine($0) } ?? ""
      return WidgetAlarmItem(agentId: al.id, kind: al.kind, at: al.at, tone: WidgetModel.alarmTone(al, row: row),
                             name: row?.name ?? "", remark: al.remark?.text, detail: detail, quiet: al.quiet ?? false,
                             source: al.source)
    }.sorted { $0.at != $1.at ? $0.at < $1.at : $0.agentId < $1.agentId }
    daemonNow = s.now
    focusMode = s.focusMode
    workflowEnds = s.workflowEnds
    away = s.away
    follow = s.follow
    groups = s.groups
    filter = s.filter
    projects = s.projects
    glauka = s.glauka
    alarmSound = s.alarmSound
    plannerAvailable = s.plannerAvailable
    tabs = s.tabs.map { t in
      t.enumerated().sorted { $0.element.order != $1.element.order ? $0.element.order < $1.element.order : $0.offset < $1.offset }
        .map(\.element)
    }
    let open = live.filter { $0.id != focusRow?.id && WidgetModel.isOpen($0) }
      .compactMap { a in WidgetModel.dotKind(a).map { WidgetDot(agentId: a.id, kind: $0) } }
    let rank: [WidgetDotKind: Int] = [.failed: 0, .waiting: 1, .working: 2, .done: 3]
    openDots = open.enumerated().sorted { l, r in
      let (a, b) = (rank[l.element.kind] ?? 9, rank[r.element.kind] ?? 9)
      return a != b ? a < b : l.offset < r.offset
    }.map(\.element)
  }

  /// Agent „otwarty” (WIDGET2): ma żywy terminal hosta (`inPlugin`) albo właśnie pracuje (gdziekolwiek). Stary demon
  /// bez `inPlugin` — każdy żywy wiersz. Zamknięte terminale Obsidiana i stare sesje tty z `done`/`needs` odpadają.
  static func isOpen(_ a: WidgetAgent) -> Bool {
    guard a.isLive else { return false }
    guard let p = a.inPlugin else { return true }
    return p || a.group == "working"
  }

  // MARK: reguły

  /// Ile po końcu przebiegu nowa tura agenta jeszcze do niego należy (tura podsumowania przychodzi w sekundy); tura
  /// późniejsza zostawia koniec przebiegu za sobą (tarcza modułu, `wfFocus` w `dock-page.ts`: 60 s).
  static let workflowLeftBehindMs: Double = 60_000

  /// Przebieg na tarczę: biegnący zawsze; zakończony, dopóki agent nie zaczął tury ponad minutę po jego końcu.
  static func focusWorkflow(_ a: WidgetAgent, now: Double?) -> WidgetWorkflow? {
    guard let w = a.workflow else { return nil }
    if w.isRunning { return w }
    if a.group == "working", let now, let el = a.elapsedMs, let end = w.endedAt, now - el > end + workflowLeftBehindMs {
      return nil
    }
    return w
  }

  /// Pierwszeństwo tarczy: pyta (0) > pracuje (1) > reszta (2).
  static func focusPriority(_ a: WidgetAgent) -> Int {
    switch a.group {
    case "needs": return 0
    case "working": return 1
    default: return 2
    }
  }

  static func isFailure(_ a: WidgetAgent) -> Bool {
    let bad: Set<String> = ["stuck", "error"]
    return bad.contains(a.detailKind ?? "") || bad.contains(a.verdict ?? "")
  }

  /// Kropka wiersza; nil = bez kropki (bezczynny, terminal, nieznana grupa).
  static func dotKind(_ a: WidgetAgent) -> WidgetDotKind? {
    switch a.group {
    case "working": return .working
    case "needs": return isFailure(a) ? .failed : .waiting
    case "done": return .done
    default: return nil
    }
  }

  /// Ton wiersza (bez komentarza demona).
  static func rowTone(_ a: WidgetAgent) -> WidgetTone {
    switch a.group {
    case "needs": return isFailure(a) ? .fail : .urgent
    default: return .ok
    }
  }

  /// Ton alarmu: komentarz demona wygrywa; bez niego bieżący wiersz; bez wiersza sam rodzaj alarmu.
  static func alarmTone(_ al: WidgetAlarm, row: WidgetAgent?) -> WidgetTone {
    if let t = al.remark.flatMap({ WidgetTone(rawValue: $0.tone) }) { return t }
    if let row, row.group == "needs" || row.group == "done" { return rowTone(row) }
    return al.kind == "needs" ? .urgent : .ok
  }

  static func statusLine(_ a: WidgetAgent) -> String {
    let candidates = [a.tasks?.current, a.report?.now, a.detailText]
    return candidates.compactMap { $0?.trimmed }.first { !$0.isEmpty } ?? ""
  }

  static func waitingText(_ a: WidgetAgent) -> String {
    let candidates = [a.report?.question, a.detailText, a.report?.now]
    return candidates.compactMap { $0?.trimmed }.first { !$0.isEmpty } ?? ""
  }
}

private extension String {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
