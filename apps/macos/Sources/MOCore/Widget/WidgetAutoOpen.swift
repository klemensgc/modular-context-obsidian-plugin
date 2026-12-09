// PYTANIE-OD-RAZU (17.11): gdy agent czeka na odpowiedź („one of them needs your ok”), pytanie ma się pokazać od
// razu, bez dwóch kliknięć. Linia samoczynna agenta, który CZEKA NA
// ODPOWIEDŹ możliwą do dania w widgecie (zgoda, pytanie z jednym wyborem, pytanie otwarte z głosem), pokazuje się od
// razu w postaci rozłożonej (ten sam widok i te same akcje co rozłożenie kliknięciem) na `WidgetLineTiming.autoOpenMs`.
// Reszta linii samoczynnych zostaje jednoliniowa (§3.4). Tu tylko czyste decyzje; zegar i widok trzyma kontroler.
import Foundation

/// Postać linii samoczynnej.
public enum WidgetAutoForm: Equatable, Sendable {
  /// Jedna linia (400 × 74, `autoMs`).
  case line
  /// Od razu rozłożona (geometria rozłożonej linii: 520 pt, sufit 240, `autoOpenMs`).
  case open(agentId: String)
  /// Nic: ten sam agent dwa razy z rzędu zignorował to samo pytanie — zostaje kropka w pasie i wiersz na liście.
  case none
}

public enum WidgetAutoOpen {
  /// Agent czeka na odpowiedź, którą widget umie dać jednym kliknięciem: zgoda, pytanie z jednym wyborem (jedna
  /// część), pytanie otwarte sędziego (głos). Pytanie wieloczęściowe, wielokrotny wybór i plan zostają w terminalu.
  public static func answerable(_ a: WidgetAgent?) -> Bool {
    guard let a, WidgetList.opensLine(a) else { return false }
    switch WidgetList.row(a, pin: WidgetPin(), now: nil, send: nil, other: false).card {
    case let .question(q): return q.steps <= 1 && !q.multi
    case let .permission(p): return p.tool != "ExitPlanMode"
    default: return false
    }
  }

  /// Linia samoczynna agenta rozkłada się sama: odpowiedź do dania w widgecie (`answerable`) albo pytanie z opcjami do
  /// przeczytania, na które odpowiada się w terminalu (kilka pytań naraz, okno oddane przez usługę: treść, opcje, „1 of N”
  /// i jeden gest do terminala). Wielokrotny wybór w jednym pytaniu i plan — jedna linia.
  public static func opensOnItsOwn(_ a: WidgetAgent?) -> Bool {
    if answerable(a) { return true }
    guard let a, WidgetList.opensLine(a), case let .question(q) = WidgetList.row(a, pin: WidgetPin(), now: nil, send: nil,
                                                                                   other: false).card else { return false }
    return q.inTerminal
  }

  /// Tożsamość pytania (to samo pytanie = ta sama decyzja demona; bez identyfikatora — treść).
  public static func questionKey(_ a: WidgetAgent) -> String {
    if let p = a.permission { return "p:" + (p.requestId ?? p.command) }
    if let q = a.question { return "q:" + (q.requestId ?? q.text) }
    return "r:" + (a.report?.question ?? "")
  }

  /// Postać linii samoczynnej `k` w chwili pokazania. `mine` = demon R2 (stary demon: bez zmian), `linkUp` = łącze,
  /// `sending` = trwa wysyłanie jakiejś odpowiedzi (nie przejmujemy widoku).
  public static func form(_ k: WidgetAutoKind, agent: WidgetAgent?, mine: Bool, linkUp: Bool, sending: Bool,
                          memory: WidgetAutoOpenMemory) -> WidgetAutoForm {
    guard case let .alarm(id) = k, mine, linkUp, let a = agent, a.id == id, opensOnItsOwn(a) else { return .line }
    if memory.suppressed(id, key: questionKey(a)) { return .none }
    return sending ? .line : .open(agentId: id)
  }

  /// Nowe zdarzenie może przejąć widok (pokazać linię samoczynną, także rozłożoną) tylko w spoczynku albo w miejsce
  /// stojącej linii samoczynnej. Lista pod kursorem, „Keep open”, „More”, linia rozłożona ręcznie albo samoczynnie
  /// i trwająca wysyłka: nic się nie przestawia (zamrożona lista, §3.2) — zdarzenie zostaje wierszem albo w kolejce.
  public static func mayTakeOver(expanded: Bool, singleAutoLineStanding: Bool) -> Bool {
    !expanded || singleAutoLineStanding
  }

  /// Rozłożona samoczynnie linia jest „zauważona” (trzyma lease widza) już w chwili pokazania, gdy kursor stoi wtedy
  /// w skorupie: `.mouseEntered` nie przyjdzie, a bez tego linia stoi bez końca (kursor wstrzymuje termin), demon po
  /// okresie próbnym uznaje pytanie za „unattended” i je zwalnia. Kursor poza skorupą: dopiero wejście albo akcja.
  /// Nie dotyczy uzbrojenia (`armed`): kursor stojący przy pokazaniu NIE skraca `autoOpenArmMs`.
  public static func seenAtShow(cursorInside: Bool) -> Bool { cursorInside }

  /// Akcja odpowiedzi w rozłożonej linii samoczynnej pokazanej w `shownAtMs` jest uzbrojona (≥ `autoOpenArmMs`).
  /// `shownAtMs` nil = linia rozłożona kliknięciem albo już przejęta: uzbrojona od razu.
  public static func armed(shownAtMs: Int?, now: Int) -> Bool {
    guard let t = shownAtMs else { return true }
    return now - t >= WidgetLineTiming.autoOpenArmMs
  }

  /// Schowanie po terminie liczy się jako zignorowanie tylko przy żywym łączu z usługą (zerwane łącze = użytkownik
  /// i tak nie mógł odpowiedzieć).
  public static func countsAsIgnored(timedOut: Bool, linkUp: Bool) -> Bool { timedOut && linkUp }

  /// Odstęp przed następną linią z kolejki po schowaniu bieżącej (ms).
  public static func gapAfter(_ form: WidgetAutoForm) -> Int {
    if case .open = form { return WidgetLineTiming.autoOpenGapMs }
    return 0
  }
}

/// Licznik zignorowań rozłożonej linii samoczynnej: per agent, dla jednego pytania. Dwa zignorowania z rzędu
/// (schowała się sama, bez odpowiedzi) = koniec rozkładania dla tego pytania; nowe pytanie albo odpowiedź zerują.
public struct WidgetAutoOpenMemory: Equatable, Sendable {
  public static let maxIgnored = 2

  struct Entry: Equatable, Sendable { var key: String; var ignored: Int }
  var entries: [String: Entry] = [:]

  public init() {}

  public func ignoredCount(_ agentId: String, key: String) -> Int {
    guard let e = entries[agentId], e.key == key else { return 0 }
    return e.ignored
  }

  public func suppressed(_ agentId: String, key: String) -> Bool {
    ignoredCount(agentId, key: key) >= WidgetAutoOpenMemory.maxIgnored
  }

  /// Rozłożona linia pokazała się dla pytania `key` (inne pytanie niż zapamiętane zeruje licznik).
  public mutating func shown(_ agentId: String, key: String) {
    if entries[agentId]?.key != key { entries[agentId] = Entry(key: key, ignored: 0) }
  }

  /// Schowała się sama (termin), bez odpowiedzi.
  public mutating func ignored(_ agentId: String, key: String) {
    var e = entries[agentId].flatMap { $0.key == key ? $0 : nil } ?? Entry(key: key, ignored: 0)
    e.ignored += 1
    entries[agentId] = e
  }

  /// Użytkownik odpowiedział albo sam zajął się linią (klik, głos, nagłówek): licznik od zera.
  public mutating func engaged(_ agentId: String) { entries[agentId] = nil }

  /// Zapomina agentów, których demon już nie podaje.
  public mutating func prune(keep: Set<String>) { entries = entries.filter { keep.contains($0.key) } }
}
