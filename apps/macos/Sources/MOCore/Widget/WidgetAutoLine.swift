// Linia samoczynna kierunku A (WP-MINIMAL-A §3.4, §5, §6; D1: „alert znika sam po 4 s”): widget sam z siebie pokazuje
// najwyżej JEDNĄ linię (skorupa 400 × 74) i chowa ją po 4 000 ms; kursor w skorupie wstrzymuje chowanie (termin
// liczy maszyna stanów, `WidgetStateMachine.line`). Tu: rodzaje i priorytety, kolejka (najwyżej 2 oczekujące),
// zastępowanie wyższym priorytetem i polityka potwierdzeń bez OK:
//   · powrót (`POST /api/away/ack`) — tylko linia WIDZIANA: ≥ 1 000 ms na ekranie albo kursor albo klik; niewidziana
//     wraca do kolejki raz; powrót zastany przy rozwiniętej skorupie = potwierdzenie od razu; raz na `away.id`;
//   · koniec workflowu — upływ linii niczego nie wysyła; ukończony i nieobejrzany po 600 000 ms od końca → `ok` raz
//     (`WidgetWorkflowEnds.autoSeen`); porażka nigdy.
// Czas w ms zegara wołającego (monotoniczny). Bez AppKit, bez timerów.
import Foundation

/// Czasy kierunku A (ms). Jedna liczba dla wszystkiego, co samo znika.
public enum WidgetLineTiming {
  /// Linia samoczynna: alarm, koniec workflowu (także porażka), powrót, „Answer sent”, notki.
  public static let autoMs = 4_000
  /// PYTANIE-OD-RAZU (17.11): linia samoczynna agenta czekającego na odpowiedź stoi od razu rozłożona (więcej do
  /// przeczytania niż jedna linia); kursor w skorupie wstrzymuje chowanie jak przy `autoMs`. 6 s okazało się za krótkie
  /// (inaczej wiersz znikał, zanim dało się odpowiedzieć) — 10 s.
  public static let autoOpenMs = 10_000
  /// Odstęp między schowaną rozłożoną linią samoczynną a następną z kolejki (bez migania).
  public static let autoOpenGapMs = 600
  /// Uzbrojenie rozłożonej linii samoczynnej: przez tyle ms od pokazania Allow / Deny, opcje i głos nic nie wysyłają
  /// (klik celowany w pasek menu przy wcięciu nie może dać zgody). Linia rozłożona kliknięciem — od razu.
  public static let autoOpenArmMs = 450
  /// Łaska po zjechaniu kursora z otwartej linii.
  public static let openGraceMs = 400
  /// Linia powrotu jest „widziana” po tylu ms na ekranie (bez kursora i klika).
  public static let seenMs = 1_000
}

/// Rodzaj linii samoczynnej (§3.4).
public enum WidgetAutoKind: Equatable, Sendable {
  /// Odliczanie superagenta: linia do `fireAt` (termin w zegarze wołającego).
  case countdown(decisionId: String, untilMs: Int)
  /// Alarm „czeka”, „błąd” albo „skończył”: zwykła linia agenta.
  case alarm(agentId: String)
  /// Koniec ważnego workflowu.
  case end(endId: String, rowId: String)
  /// Powrót po nieobecności.
  case back(awayId: String)
  /// Notka po kliknięciu („Answer sent”, odmowa); `agentId` nil = szara linia bez nazwy.
  case note(text: String, agentId: String?)
  /// Notka superagenta („Auto · Deck reached its goal: …”).
  case superNote(text: String)

  /// Priorytet (mniej = ważniejszy).
  public var priority: Int {
    switch self {
    case .countdown: return 1
    case .alarm: return 2
    case .end: return 3
    case .back: return 4
    case .note, .superNote: return 5
    }
  }

  /// Termin linii pokazanej w chwili `now`.
  public func deadline(shownAt now: Int) -> Int {
    if case let .countdown(_, until) = self { return max(now, until) }
    return now + WidgetLineTiming.autoMs
  }

  public var awayId: String? { if case let .back(id) = self { return id }; return nil }
}

/// Skutek dla kontrolera.
public enum WidgetAutoEffect: Equatable, Sendable {
  case awayAck(String)
}

/// Kolejka linii samoczynnych: bieżąca + najwyżej 2 oczekujące.
public struct WidgetAutoLines: Equatable, Sendable {
  public static let maxPending = 2

  public private(set) var current: WidgetAutoKind?
  public private(set) var shownAt = 0
  public private(set) var pending: [WidgetAutoKind] = []
  /// Kursor był w skorupie, gdy linia stała.
  public private(set) var cursorSeen = false
  public private(set) var cursorInside = false
  /// Powroty, które już raz wróciły do kolejki, i potwierdzone.
  public private(set) var requeued: Set<String> = []
  public private(set) var acked: Set<String> = []

  public init() {}

  /// Nowe zdarzenie. `expanded` = skorupa już rozwinięta z innego powodu: linii samoczynnej nie ma.
  ///   · `listShown` (najechanie z listą, „Keep open”, „More”): zdarzenie widać na liście, powrót potwierdza się od
  ///     razu (lista na ekranie jest podsumowaniem, §6.1 pkt 2);
  ///   · rozłożona linia (`listShown == false`): listy nie widać — zdarzenie czeka w kolejce i pokaże się po zwinięciu
  ///     (`resume`), powrót NIE jest potwierdzany bez obejrzenia (§6.1).
  /// Zwraca rodzaj do pokazania teraz (nil = nic nowego).
  public mutating func offer(_ k: WidgetAutoKind, now: Int, expanded: Bool,
                             listShown: Bool = true) -> (show: WidgetAutoKind?, effects: [WidgetAutoEffect]) {
    if let id = k.awayId, acked.contains(id) { return (nil, []) }
    if expanded && listShown {
      if let id = k.awayId { return (nil, ack(id)) }
      return (nil, [])
    }
    if current == k || pending.contains(k) { return (nil, []) }
    if expanded {
      enqueue(k)
      return (nil, [])
    }
    guard let cur = current else {
      start(k, now: now)
      return (k, [])
    }
    if k.priority < cur.priority {
      let fx = finish(now: now, clicked: false, replaced: true)
      start(k, now: now)
      return (k, fx)
    }
    enqueue(k)
    return (nil, [])
  }

  /// Linia zgasła (termin maszyny, zjechanie kursora po terminie). Zwraca następną do pokazania.
  public mutating func ended(now: Int) -> (next: WidgetAutoKind?, effects: [WidgetAutoEffect]) {
    guard current != nil else { return (nil, []) }
    let fx = finish(now: now, clicked: false, replaced: false)
    return (popNext(now: now), fx)
  }

  /// Bieżąca linia zgasła bez pokazywania następnej (rozłożona linia samoczynna: następna po `autoOpenGapMs`,
  /// pobierana przez `resume`).
  public mutating func dismiss(now: Int) -> [WidgetAutoEffect] {
    guard current != nil else { return [] }
    return finish(now: now, clicked: false, replaced: false)
  }

  /// Klik w linię (działa jak klik w tę linię na liście): linia jest widziana.
  public mutating func clicked(now: Int) -> [WidgetAutoEffect] {
    guard current != nil else { return [] }
    return finish(now: now, clicked: true, replaced: false)
  }

  /// Skorupa rozwinęła się z innego powodu (lista, „Keep open”, otwarta linia): bieżąca linia i kolejka znikają;
  /// powroty potwierdzone (lista na ekranie jest podsumowaniem).
  public mutating func expandedElsewhere(now: Int) -> [WidgetAutoEffect] {
    var fx: [WidgetAutoEffect] = []
    if let id = current?.awayId { fx += ack(id) }
    for k in pending { if let id = k.awayId { fx += ack(id) } }
    current = nil
    pending = []
    cursorSeen = false
    return fx
  }

  /// Skorupa wróciła do spoczynku: następna z kolejki (zdarzenia odłożone, gdy skorupa była rozwinięta bez listy
  /// albo gdy linię zastąpiło kliknięcie). Nil = kolejka pusta albo linia już stoi.
  public mutating func resume(now: Int) -> WidgetAutoKind? {
    guard current == nil else { return nil }
    return popNext(now: now)
  }

  /// Kursor wszedł do skorupy albo z niej wyszedł (wstrzymanie liczy maszyna; tu tylko „widziana”).
  public mutating func cursor(_ inside: Bool) {
    cursorInside = inside
    if inside, current != nil { cursorSeen = true }
  }

  /// Wszystko od nowa (zerwane łącze, `stop()`).
  public mutating func reset() { self = WidgetAutoLines() }

  /// Zapomina potwierdzenia nieobecności, których demon już nie podaje.
  public mutating func prune(awayId: String?) {
    acked = acked.filter { $0 == awayId }
    requeued = requeued.filter { $0 == awayId }
  }

  // MARK: wewnętrzne

  private mutating func start(_ k: WidgetAutoKind, now: Int) {
    current = k
    shownAt = now
    cursorSeen = cursorInside
  }

  private mutating func enqueue(_ k: WidgetAutoKind) {
    pending.append(k)
    // Nadmiar wypada od najniższego priorytetu, najstarszy pierwszy.
    while pending.count > WidgetAutoLines.maxPending {
      let worst = pending.map(\.priority).max() ?? 5
      if let i = pending.firstIndex(where: { $0.priority == worst }) { pending.remove(at: i) }
    }
  }

  private mutating func popNext(now: Int) -> WidgetAutoKind? {
    // Odliczanie, którego termin minął w kolejce, już nie ma czego pokazać.
    pending.removeAll { if case let .countdown(_, until) = $0 { return until <= now }; return false }
    guard !pending.isEmpty else { return nil }
    let best = pending.map(\.priority).min() ?? 5
    let i = pending.firstIndex { $0.priority == best }!
    let k = pending.remove(at: i)
    start(k, now: now)
    return k
  }

  private mutating func finish(now: Int, clicked: Bool, replaced: Bool) -> [WidgetAutoEffect] {
    guard let k = current else { return [] }
    current = nil
    let seen = clicked || cursorSeen || now - shownAt >= WidgetLineTiming.seenMs
    cursorSeen = false
    guard let id = k.awayId else { return [] }
    if seen { return ack(id) }
    // Niewidziana: wraca do kolejki raz; drugi raz demon zamknie powrót sam (10 min).
    if !requeued.contains(id) {
      requeued.insert(id)
      enqueue(k)
    }
    return []
  }

  private mutating func ack(_ id: String) -> [WidgetAutoEffect] {
    guard !acked.contains(id) else { return [] }
    acked.insert(id)
    return [.awayAck(id)]
  }
}
