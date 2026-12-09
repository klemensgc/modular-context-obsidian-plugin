// Glauka-pet (R3 W2, G1; kontrakt R3 §11.2): pływająca cała sowa, która SAMA SIĘ CHOWA. Ten plik to jej
// mózg bez AppKit: (1) lekki, pobłażliwy odczyt surowej migawki `GET /api/agents?monitor=1` (tylko to, czego pet
// potrzebuje: grupy wierszy, `mine.visible`, `workflowEnds`, `focusMode`, `away`, `settings.glauka`, `superagent`),
// niezależny od dekodera W1; (2) nastrój ze stanu pracy (pracują / czeka / koniec / błąd / noc); (3) widoczność.
// Autopilot etap 1 (projekt §3, pakiet F2-APP): sowa PŁYWA po pulpicie i jest domyślnie widoczna (`out`). Chowa ją
// wyłącznie właściciel (Hide, upuszczenie na wcięcie, menu) — `userHidden`, przeżywa restart (pamięć
// `GlaukaFloatMemory`). Samoczynnego chowania po 4 s, wychylania (peek) i reguły „sowa i linie nigdy razem” już nie
// ma; skupienie i rozwinięta skorupa nie chowają pływającej sowy. Schowana: `pending` = coś na właściciela czeka
// (bursztynowa kropka przy głowie w pasie); zdanie Glauki przy schowanej nie wysuwa sowy, tylko zapala kropkę.
// Koniec workflowu i notka superagenta zmieniają tylko nastrój. Pierwsza migawka to punkt odniesienia. Czas w ms.
import Foundation

// MARK: - migawka dla peta

public struct GlaukaPetSnapshot: Equatable, Sendable {
  public struct Row: Equatable, Sendable {
    public var id: String
    public var sessionId: String?
    public var name: String
    public var group: String
    public var detailKind: String?
    public var verdict: String?
    public var tabId: String?

    public init(id: String, sessionId: String? = nil, name: String = "", group: String, detailKind: String? = nil,
                verdict: String? = nil, tabId: String? = nil) {
      self.id = id
      self.sessionId = sessionId
      self.name = name
      self.group = group
      self.detailKind = detailKind
      self.verdict = verdict
      self.tabId = tabId
    }

    /// Błąd albo utknięcie (grupa, `detail.kind` albo werdykt sędziego).
    public var failing: Bool {
      group == "stuck" || detailKind == "stuck" || detailKind == "error" || verdict == "stuck" || verdict == "error"
    }
  }

  public struct End: Equatable, Sendable {
    public var id: String
    public var rowId: String?
    /// `completed|failed|killed`.
    public var outcome: String
    public var seenAt: Double?

    public init(id: String, rowId: String? = nil, outcome: String, seenAt: Double? = nil) {
      self.id = id
      self.rowId = rowId
      self.outcome = outcome
      self.seenAt = seenAt
    }

    public var failed: Bool { outcome != "completed" }
  }

  public var now: Double?
  public var rows: [Row] = []
  public var mineVisible: [String]?
  public var ends: [End] = []
  /// Liczba tabów w skupieniu (`focusMode.tabs`), 0 = brak skupienia albo stary demon.
  public var focusTabs = 0
  public var awayState: String?
  public var awaySince: Double?
  /// `settings.glauka`: false = Glauka wyłączona w Ustawieniach.
  public var glauka: Bool?
  public var superagent: SuperagentView?

  public init(now: Double? = nil, rows: [Row] = [], mineVisible: [String]? = nil, ends: [End] = [], focusTabs: Int = 0,
              awayState: String? = nil, awaySince: Double? = nil, glauka: Bool? = nil, superagent: SuperagentView? = nil) {
    self.now = now
    self.rows = rows
    self.mineVisible = mineVisible
    self.ends = ends
    self.focusTabs = focusTabs
    self.awayState = awayState
    self.awaySince = awaySince
    self.glauka = glauka
    self.superagent = superagent
  }

  /// nil = zły korzeń (nie obiekt JSON). Złe wiersze pomijane, reszta zostaje.
  public static func decode(_ data: Data) -> GlaukaPetSnapshot? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    var s = GlaukaPetSnapshot()
    s.now = jsonDouble(o["now"])
    s.rows = (o["agents"] as? [Any] ?? []).compactMap { raw in
      guard let a = raw as? [String: Any], let id = a["id"] as? String, let group = a["group"] as? String else { return nil }
      if jsonBool(a["closed"]) == true || jsonBool(a["empty"]) == true { return nil }
      let detail = a["detail"] as? [String: Any]
      return Row(id: id, sessionId: a["sessionId"] as? String, name: (a["name"] as? String) ?? "", group: group,
                 detailKind: detail?["kind"] as? String, verdict: a["verdict"] as? String, tabId: a["tabId"] as? String)
    }
    if let m = o["mine"] as? [String: Any], let v = m["visible"] as? [Any] { s.mineVisible = v.compactMap { $0 as? String } }
    s.ends = (o["workflowEnds"] as? [Any] ?? []).compactMap { raw in
      guard let e = raw as? [String: Any], let id = e["id"] as? String, let outcome = e["outcome"] as? String else { return nil }
      return End(id: id, rowId: e["rowId"] as? String, outcome: outcome, seenAt: jsonDouble(e["seenAt"]))
    }
    if let f = o["focusMode"] as? [String: Any], let t = f["tabs"] as? [Any] { s.focusTabs = t.count }
    if let a = o["away"] as? [String: Any] {
      s.awayState = a["state"] as? String
      s.awaySince = jsonDouble(a["since"])
    }
    if let st = o["settings"] as? [String: Any] { s.glauka = jsonBool(st["glauka"]) }
    s.superagent = SuperagentView.decode(o["superagent"])
    return s
  }

  /// Wiersze, które liczą się do nastroju: `mine.visible` (R2), a ze starym demonem wszystkie.
  public var mine: [Row] {
    guard let v = mineVisible else { return rows }
    let set = Set(v)
    return rows.filter { set.contains($0.id) }
  }

  public func tabOf(_ rowId: String) -> String? { rows.first { $0.id == rowId }?.tabId }
  public func row(_ id: String) -> Row? { rows.first { $0.id == id } }
}

// MARK: - widoczność i nastrój

public enum GlaukaVisibility: String, Equatable, Sendable { case hidden, peek, out }

public enum GlaukaPetTiming {
  /// Po zejściu kursora, po rozmowie i po zdaniu Glauki: tyle zostaje na wierzchu (MINIMAL-A §5: było 6 s).
  public static let outMs: Double = 4_000
  /// Wychylenie głowy przy mniejszej chwili (MINIMAL-A §5: było 4 s).
  public static let peekMs: Double = 2_000
  /// Ruch: wysunięcie w dół 0,35 s easeOut, schowanie 0,3 s easeIn.
  public static let slideOut = 0.35
  public static let slideIn = 0.30
  /// Nieobecność dłuższa niż tyle = sen.
  public static let awaySleepMs: Double = 30 * 60_000
}

/// Zdarzenia dla dziennika klas (bez treści) i dla dymka.
public enum GlaukaPetEvent: Equatable, Sendable {
  case workflowEnd(failed: Bool)
  /// `notice` superagenta: rodzaj i gotowe zdanie Glauki.
  case notice(kind: String, text: String)
  case waiting
  case failure
}

public struct GlaukaPetModel: Equatable, Sendable {
  public private(set) var visibility: GlaukaVisibility = .out
  public private(set) var baseMood: GlaukaMood = .calm
  public private(set) var once: GlaukaMood?
  public private(set) var onceUntil: Double = 0
  /// Zdanie w dymku przy ważnej chwili (`notice` superagenta) i jego termin.
  public private(set) var bubble: String?
  public private(set) var bubbleUntil: Double = 0
  /// Rozmowa trzyma nastrój (słucha / myśli).
  public var conversationMood: GlaukaMood?
  /// Skupienie: z mostka W1 albo z `focusMode` migawki (którekolwiek).
  public var focusActive: Bool { focusBridge || focusSnapshot }
  public private(set) var conversationOpen = false
  public private(set) var hovering = false
  /// Schowana do pasa przez właściciela (F2-APP).
  public private(set) var userHidden = false
  /// Schowana, a coś czeka na właściciela (bursztynowa kropka przy głowie w pasie).
  public private(set) var pending = false
  public private(set) var shellExpanded = false

  private var focusBridge = false
  private var focusSnapshot = false
  private var baselined = false
  private var knownEnds = Set<String>()
  private var knownNotices = Set<String>()
  private var waitingIds = Set<String>()
  private var failingIds = Set<String>()

  public init() {}

  /// Nastrój teraz: rozmowa > jednorazowy > bazowy.
  public func mood(now: Double) -> GlaukaMood {
    if let c = conversationMood { return c }
    if let o = once, now < onceUntil { return o }
    return baseMood
  }

  /// Najbliższa chwila, w której coś się zmieni (jeden budzik zamiast taktu); nil = nic nie czeka.
  public func nextDeadline(now: Double) -> Double? {
    [onceUntil, bubbleUntil].filter { $0 > now }.min()
  }

  /// Nowa migawka. `hour` = godzina lokalna 0…23.
  @discardableResult
  public mutating func observe(_ s: GlaukaPetSnapshot, now: Double, hour: Int) -> [GlaukaPetEvent] {
    let mine = s.mine
    let working = mine.filter { $0.group == "working" }.count
    let waiting = Set(mine.filter { $0.group == "needs" }.map(\.id))
    let failing = Set(mine.filter(\.failing).map(\.id))
    focusSnapshot = s.focusTabs > 0

    // Bazowy nastrój.
    let night = (hour >= 23 || hour < 7) && working == 0 && waiting.isEmpty
    let longAway = s.awayState == "away" && s.awaySince.map { (s.now ?? now) - $0 > GlaukaPetTiming.awaySleepMs } == true
    baseMood = night || longAway ? .sleeping : !waiting.isEmpty ? .looking : working > 0 ? .working : .calm

    var events: [GlaukaPetEvent] = []
    let unseenEnds = s.ends.filter { $0.seenAt == nil }
    if !baselined {
      baselined = true
      knownEnds = Set(s.ends.map(\.id))
      if let n = s.superagent?.notice { knownNotices.insert(n.id) }
      waitingIds = waiting
      failingIds = failing
      resolve(now: now)
      return []
    }
    // Koniec workflowu i notka superagenta: tylko nastrój (widać go, gdy sowa i tak stoi); bez wysunięcia i bez dymka.
    for e in unseenEnds where !knownEnds.contains(e.id) {
      events.append(.workflowEnd(failed: e.failed))
      play(e.failed ? .ruffled : .waving, now: now)
    }
    knownEnds.formUnion(s.ends.map(\.id))
    if let n = s.superagent?.notice, !knownNotices.contains(n.id) {
      knownNotices.insert(n.id)
      events.append(.notice(kind: n.kind, text: n.text))
      switch n.kind {
      case "goal-met": play(.waving, now: now)
      case "blocked", "limit": play(.ruffled, now: now)
      default: break
      }
    }
    if !waiting.subtracting(waitingIds).isEmpty { events.append(.waiting) }
    if !failing.subtracting(failingIds).isEmpty {
      events.append(.failure)
      if once == nil || now >= onceUntil { play(.ruffled, now: now) }
    }
    waitingIds = waiting
    failingIds = failing
    resolve(now: now)
    return events
  }

  /// Skorupa widgetu rozwinięta (linie, „More”, otwarta linia). F2-APP: pływającej sowy nie chowa (tylko stan).
  public mutating func setShellExpanded(_ on: Bool, now: Double) {
    guard on != shellExpanded else { return }
    shellExpanded = on
    resolve(now: now)
  }

  /// Kursor nad samą sową albo kapsułą (strefy najechania w pasie już nie ma, MINIMAL-A §8.2).
  public mutating func setHover(_ inside: Bool, now: Double) {
    guard inside != hovering else { return }
    hovering = inside
    resolve(now: now)
  }

  /// Skupienie z mostka W1 (`leftWing.focusActive`) albo z migawki.
  public mutating func setFocus(_ on: Bool, now: Double) {
    guard on != focusBridge else { return }
    focusBridge = on
    resolve(now: now)
  }

  /// Kapsuła otwarta / zamknięta.
  public mutating func setConversation(_ open: Bool, now: Double) {
    guard open != conversationOpen else { return }
    conversationOpen = open
    if !open { conversationMood = nil }
    resolve(now: now)
  }

  /// Jawne wywołanie („Talk”, przycisk Glauki w widgecie, klik w głowę w pasie): sowa wraca na pulpit.
  public mutating func summon(now: Double) {
    setHidden(false, now: now)
  }

  /// Schowanie / powrót (Hide, upuszczenie na wcięcie, menu, klik w głowę). Powrót gasi kropkę oczekiwania.
  public mutating func setHidden(_ on: Bool, now: Double) {
    userHidden = on
    if !on { pending = false }
    resolve(now: now)
  }

  /// Coś czeka na właściciela (szkic, odpowiedź). Liczy się tylko przy schowanej sowie.
  public mutating func setPending(_ on: Bool) { pending = on && userHidden }

  /// Jedno zdanie Glauki bez rozmowy (wynik akcji, odmowa trasy, „Show all”): dymek na `ms`; przy schowanej sowie
  /// zamiast dymku bursztynowa kropka przy głowie (sowa sama nie wyskakuje, projekt §3).
  public mutating func say(_ text: String, now: Double, ms: Double = GlaukaPetTiming.outMs) {
    if userHidden { pending = true; return }
    bubble = text
    bubbleUntil = now + ms
    resolve(now: now)
  }

  /// Budzik: wygasza przytrzymania, jednorazowy nastrój i dymek. true = coś się zmieniło.
  @discardableResult
  public mutating func tick(now: Double) -> Bool {
    let before = (visibility, mood(now: now), bubble)
    if bubbleUntil <= now { bubble = nil }
    if onceUntil <= now { once = nil }
    resolve(now: now)
    return before.0 != visibility || before.1 != mood(now: now) || before.2 != bubble
  }

  /// Runda 3 (K3): raz machanie (wiersz 3) po wyborze perspektywy z menu.
  public mutating func waveOnce(now: Double) { play(.waving, now: now) }

  // MARK: wewnętrzne

  private mutating func play(_ m: GlaukaMood, now: Double) {
    once = m
    onceUntil = now + Double(GlaukaAtlas.duration(m))
  }

  /// Domyślnie widoczna; schowana tylko decyzją właściciela.
  private mutating func resolve(now: Double) {
    visibility = userHidden ? .hidden : .out
  }
}
