// Follow (WP-FOLLOW-CUSTOMIZE §2): JEDEN tryb zamiast pinezki z dzwonkiem, „Watch” i skupienia tabów.
// Demon trzyma jeden zbiór (`follow` w `GET /api/agents?monitor=1`): śledzić można agenta (`agent:<sessionId>`) i grupę
// (`tab:…`, `proj:…`); limit 5 żywych pozycji; śledzone może przerwać (rozwinięcie, baner, dźwięk przy „Sounds: On”),
// reszta zmienia tylko kolor kropki (§9 odp. 1 → B: także workflow agenta nieśledzonego).
//
// Tu (czysta logika, testy bez AppKit):
//   · dekoder `follow` (pobłażliwy: zły kształt = brak pola; brak klucza = stary demon → UI R3 bez zmian);
//   · nadpisania optymistyczne (uogólnione `WidgetFocusOverrides`): zmiana widoczna od razu, demon potwierdza w ≤ 4 s,
//     inaczej cofnięcie i jedna szara linia;
//   · strona śledzonych (§2.3): koniec ważnego workflowu do obejrzenia > śledzone (najwyżej 3 wiersze przy wcięciu,
//     najstarszy `at` na górze), reszta jako kropki 4 pt na zewnętrznym końcu (razem z obejrzanymi końcami ≤ 3);
//     bez śledzonych i bez końca: śpiąca mini-Glauka (chyba że działa pet). Workflow agenta nieśledzonego NIE staje po
//     stronie śledzonych (§9 odp. 1 → B);
//   · wiersz śledzonych: kropka 7 pt przy wcięciu (kolor stanu; czeka = bursztyn z oddechem; nieobecna grupa
//     przygaszona), a gdy pozycja pracuje — linia i liczba mono 12 pt („2/4” fazy, „3/5” zadania; bez miary sama
//     linia z iskrą). Strona po prawej jest lustrzana; linia wypełnia się zawsze od lewej.
// Teksty po angielsku (§2.5). Identyfikatory kodu (`focus…`) zostają, jak każe §2.5.
import CoreGraphics
import Foundation

/// Agent albo grupa (tab, projekt).
public enum WidgetFollowKind: String, Equatable, Sendable { case agent, group }

/// Postęp pozycji śledzonej (`FollowItem.progress`).
public struct WidgetFollowProgress: Equatable, Sendable {
  public enum Kind: String, Equatable, Sendable { case workflow, tasks }
  public var kind: Kind
  /// Identyfikator przebiegu workflowu (zatrzask linii); nil = brak.
  public var id: String?
  /// „2/4” albo „3/5”; nil = bez liczby.
  public var label: String?
  public var fraction: Double

  public init(kind: Kind, id: String? = nil, label: String? = nil, fraction: Double) {
    self.kind = kind
    self.id = id
    self.label = label
    self.fraction = fraction
  }
}

/// Pozycja śledzona (`FollowItem` §6.1).
public struct WidgetFollowItem: Equatable, Sendable {
  /// `agent:<sessionId>`, `tab:<tabId>`, `proj:<projectId>`.
  public var key: String
  public var kind: WidgetFollowKind
  /// Agent: id wiersza (`p:…`, `c:…`); grupa: id grupy (`tab:…`, `proj:…`).
  public var id: String
  public var name: String
  /// Chwila włączenia (ms demona); najstarszy pierwszy.
  public var at: Double
  public var present: Bool
  public var state: WidgetTabState
  /// Najpilniejszy agent pozycji (klik w wiersz grupy prowadzi do niego przez demona).
  public var urgentId: String?
  public var agents: [String]
  public var progress: WidgetFollowProgress?

  public init(key: String, kind: WidgetFollowKind, id: String, name: String = "", at: Double = 0, present: Bool = true,
              state: WidgetTabState = .idle, urgentId: String? = nil, agents: [String] = [],
              progress: WidgetFollowProgress? = nil) {
    self.key = key
    self.kind = kind
    self.id = id
    self.name = name
    self.at = at
    self.present = present
    self.state = state
    self.urgentId = urgentId
    self.agents = agents
    self.progress = progress
  }

  /// Pozycja dotyczy identyfikatora (id wiersza, id grupy albo klucz).
  public func matches(_ target: String) -> Bool { id == target || key == target }
}

/// `follow` z demona.
public struct WidgetFollowState: Equatable, Sendable {
  public static let defaultMax = 5
  public var max: Int
  /// Kolejność `at` (najstarszy pierwszy), tylko żywe pozycje.
  public var items: [WidgetFollowItem]

  public init(max: Int = WidgetFollowState.defaultMax, items: [WidgetFollowItem] = []) {
    self.max = max
    self.items = items
  }

  public var isEmpty: Bool { items.isEmpty }
  public func contains(_ target: String) -> Bool { items.contains { $0.matches(target) } }
  public func item(_ target: String) -> WidgetFollowItem? { items.first { $0.matches(target) } }
  /// Nazwy do menu paska i ustawień.
  public var names: [String] { items.map { $0.name.isEmpty ? ($0.kind == .agent ? "Agent" : "Group") : $0.name } }
}

extension AgentsSnapshot {
  /// `follow`; nil = brak klucza albo zły kształt (stary demon).
  static func decodeFollow(_ r: JSONFields) -> WidgetFollowState? {
    guard let f = try? r.optObject("follow") else { return nil }
    var out = WidgetFollowState(max: Swift.max(1, ((try? f.optInt("max")) ?? nil) ?? WidgetFollowState.defaultMax))
    for t in lenientObjects(f, "items") {
      guard let key = (try? t.optString("key")) ?? nil, !key.isEmpty else { continue }
      let kind = ((try? t.optString("kind")) ?? nil).flatMap(WidgetFollowKind.init(rawValue:))
        ?? (key.hasPrefix("agent:") ? .agent : .group)
      let id = ((try? t.optString("id")) ?? nil).flatMap { $0.isEmpty ? nil : $0 } ?? key
      var progress: WidgetFollowProgress?
      if let p = (try? t.optObject("progress")) ?? nil,
         let pk = ((try? p.optString("kind")) ?? nil).flatMap(WidgetFollowProgress.Kind.init(rawValue:)) {
        progress = WidgetFollowProgress(kind: pk, id: (try? p.optString("id")) ?? nil,
                                        label: ((try? p.optString("label")) ?? nil).flatMap { $0.isEmpty ? nil : $0 },
                                        fraction: Swift.min(1, Swift.max(0, ((try? p.optDouble("fraction")) ?? nil) ?? 0)))
      }
      out.items.append(WidgetFollowItem(
        key: key, kind: kind, id: id, name: ((try? t.optString("name")) ?? nil) ?? "",
        at: ((try? t.optDouble("at")) ?? nil) ?? 0, present: ((try? t.optBool("present")) ?? nil) ?? true,
        state: ((try? t.optString("state")) ?? nil).flatMap(WidgetTabState.init(rawValue:)) ?? .idle,
        urgentId: (try? t.optString("urgentId")) ?? nil, agents: ((try? t.optStrings("agents")) ?? nil) ?? [],
        progress: progress))
    }
    // Kolejność `at` (stabilnie): kolejność nie skacze przy kolejnych migawkach.
    out.items = out.items.enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset }
      .map(\.element)
    return out
  }
}

// MARK: - nadpisania optymistyczne

/// Zmiana Follow kliknięta, zanim demon ją potwierdzi.
public struct WidgetFollowOverride: Equatable, Sendable {
  public var on: Bool
  /// Chwila kliknięcia (zegar monotoniczny wołającego, ms).
  public var atMs: Int
  public var kind: WidgetFollowKind
  public var name: String
  public var state: WidgetTabState

  public init(on: Bool, atMs: Int, kind: WidgetFollowKind = .agent, name: String = "", state: WidgetTabState = .idle) {
    self.on = on
    self.atMs = atMs
    self.kind = kind
    self.name = name
    self.state = state
  }
}

public struct WidgetFollowOverrides: Equatable, Sendable {
  /// Tyle czeka nadpisanie na potwierdzenie demona (jak skupienie R3).
  public static let timeoutMs = 4_000

  /// Klucz = identyfikator, na którym zadziałał człowiek (id wiersza albo id grupy).
  public private(set) var entries: [String: WidgetFollowOverride] = [:]
  private var order: [String] = []

  public init() {}

  public var isEmpty: Bool { entries.isEmpty }
  public func entry(_ id: String) -> WidgetFollowOverride? { entries[id] }

  public mutating func set(_ id: String, _ o: WidgetFollowOverride) {
    entries[id] = o
    order.removeAll { $0 == id }
    order.append(id)
  }

  public mutating func remove(_ id: String) {
    entries[id] = nil
    order.removeAll { $0 == id }
  }

  /// Stan widoczny: demon z nadpisaniami (nowe na końcu; limitu pilnuje demon — 409 cofa nadpisanie).
  public func apply(to s: WidgetFollowState?, daemonNow: Double?) -> WidgetFollowState? {
    guard var out = s else { return nil }
    guard !entries.isEmpty else { return out }
    for id in order {
      guard let o = entries[id] else { continue }
      if o.on {
        guard !out.contains(id) else { continue }
        let key = o.kind == .agent ? "agent:\(id)" : id
        out.items.append(WidgetFollowItem(key: key, kind: o.kind, id: id, name: o.name, at: daemonNow ?? 0,
                                          state: o.state))
      } else {
        out.items.removeAll { $0.matches(id) }
      }
    }
    return out
  }

  /// Zdejmuje nadpisania potwierdzone przez demona; zwraca ich identyfikatory.
  @discardableResult
  public mutating func settle(with s: WidgetFollowState?) -> [String] {
    guard let s else { return [] }
    let done = entries.filter { $0.value.on == s.contains($0.key) }.map(\.key)
    for id in done { remove(id) }
    return done.sorted()
  }

  /// Nadpisania bez potwierdzenia po `timeoutMs` (do cofnięcia z szarą linią).
  public func expired(nowMs: Int) -> [String] {
    entries.filter { nowMs - $0.value.atMs >= WidgetFollowOverrides.timeoutMs }.map(\.key).sorted()
  }

  public var nextDeadline: Int? { entries.values.map { $0.atMs + WidgetFollowOverrides.timeoutMs }.min() }
}

// MARK: - wiersze strony śledzonych

/// Jeden wiersz strony śledzonych (od wcięcia: kropka, a przy pracy linia i liczba).
public struct WidgetFollowLine: Equatable, Sendable {
  public var id: String
  public var kind: WidgetFollowKind
  public var name: String
  public var hue: WidgetHue
  /// „2/4” / „3/5”; nil = bez liczby.
  public var label: String?
  /// Wypełnienie linii; nil przy `line == true` = linia bez miary (sama iskra).
  public var fraction: Double?
  /// Pozycja pracuje: linia jest.
  public var line: Bool
  /// Czeka: bursztyn z oddechem.
  public var breathes: Bool
  /// Nieobecna grupa albo bezczynna pozycja: przygaszona.
  public var dimmed: Bool
  /// Superagent prowadzi agenta pozycji (W2: niebieska obwódka); ustawia kontroler z mostka.
  public var autoRing: Bool
  // terminal z ≥ 2 workflowami — odcinki zamiast linii i liczby.
  /// Odcinki (kolejność startu, ≤ 6); nil = wiersz jak przy jednym przebiegu.
  public var segments: [WidgetWorkflowSegment]?
  /// „+N” za odcinkami: tyle workflowów się nie zmieściło.
  public var more: Int?
  /// Jeden biegnący workflow z 2–6 fazami: odcinek na fazę zamiast linii (liczba zostaje); nil = linia.
  public var phases: [WidgetWorkflowSegment]?
  /// Znak workflowu w wierszu: biegnące przebiegi i nieobejrzane końce w odcinkach (dwuklik, „Dismiss”).
  public var runIds: [String] = []
  public var endIds: [String] = []

  /// Wiersz niesie znak workflowu, który da się zdjąć z pasa.
  public var sign: WidgetWorkflowSign? {
    runIds.isEmpty && endIds.isEmpty ? nil : .running(rowId: id, runs: runIds, ends: endIds)
  }

  public init(id: String, kind: WidgetFollowKind = .agent, name: String = "", hue: WidgetHue, label: String? = nil,
              fraction: Double? = nil, line: Bool = false, breathes: Bool = false, dimmed: Bool = false,
              autoRing: Bool = false) {
    self.id = id
    self.kind = kind
    self.name = name
    self.hue = hue
    self.label = label
    self.fraction = fraction
    self.line = line
    self.breathes = breathes
    self.dimmed = dimmed
    self.autoRing = autoRing
  }
}

/// Wymiary wierszy śledzonych (pt). Liczba mono 12 pt (nic poniżej 12 pt); trzy wiersze po 11 pt
/// bez odstępu (33 pt) mieszczą się w pasie 38 pt z zapasem 2,5 pt od obu krawędzi skorupy (cyfry 12 pt mają ok. 9 pt;
/// przy odstępie 1 pt wiersz „✓ 3/3” dotykał dolnej krawędzi). Gdy któryś wiersz ma
/// odcinki, wierszy jest najwyżej dwa (22 pt, zapas 8 pt z góry i z dołu).
public enum WidgetFollowLayout {
  public static let maxRows = 3
  public static let maxRowsSegments = 2
  public static let label: CGFloat = 12
  public static let lineSingle: CGFloat = 36
  public static let lineStacked: CGFloat = 30
  public static let gap: CGFloat = 5
  public static let dot: CGFloat = 7
  public static let rowSingle: CGFloat = 14
  public static let rowStacked: CGFloat = 11
  public static let rowGap: CGFloat = 0

  public static func lineWidth(rows: Int) -> CGFloat { rows <= 1 ? lineSingle : lineStacked }
  public static func rowHeight(rows: Int) -> CGFloat { rows <= 1 ? rowSingle : rowStacked }

  /// Szerokość tekstu mono 12 pt.
  public static func textWidth(_ s: String) -> CGFloat { (CGFloat(s.count) * WingLayout.monoAdvance * label).rounded(.up) }

  public static func width(_ l: WidgetFollowLine, rows: Int) -> CGFloat {
    // kropka, odstęp 5, odcinki, przy nadmiarze odstęp 5 i „+N”.
    if let s = l.segments {
      return dot + gap + WidgetSegmentLayout.strip(count: s.count) + (l.more.map { gap + textWidth("+\($0)") } ?? 0)
    }
    guard l.line else { return dot }
    var w = (l.phases.map { WidgetSegmentLayout.strip(count: $0.count) } ?? lineWidth(rows: rows)) + gap + dot
    if let s = l.label { w += textWidth(s) + gap }
    return w
  }

  public static func width(_ lines: [WidgetFollowLine]) -> CGFloat {
    lines.map { width($0, rows: lines.count) }.max() ?? 0
  }

  /// Wysokość bloku wierszy.
  public static func blockHeight(rows n: Int) -> CGFloat {
    guard n > 0 else { return 0 }
    return CGFloat(n) * rowHeight(rows: n) + CGFloat(n - 1) * rowGap
  }

  /// Wiersz pod punktem: `dy` = odległość od górnej krawędzi bloku (pt, w dół).
  public static func row(atOffset dy: CGFloat, rows n: Int) -> Int {
    guard n > 0 else { return 0 }
    let i = Int((dy / (rowHeight(rows: n) + rowGap)).rounded(.down))
    return Swift.min(n - 1, Swift.max(0, i))
  }
}

public enum WidgetFollowLines {
  /// Wiersz z pozycji (stan widoczny).
  public static func line(_ it: WidgetFollowItem, autoRing: Bool = false) -> WidgetFollowLine {
    let hue: WidgetHue = it.present ? it.state.hue : .dim
    let working = it.present && (it.progress != nil || it.state == .working)
    if working {
      return WidgetFollowLine(id: it.id, kind: it.kind, name: it.name, hue: hue, label: it.progress?.label,
                              fraction: it.progress?.fraction, line: true, breathes: it.state == .needs,
                              autoRing: autoRing)
    }
    return WidgetFollowLine(id: it.id, kind: it.kind, name: it.name, hue: hue, breathes: it.state == .needs && it.present,
                            dimmed: !it.present || it.state == .idle, autoRing: autoRing)
  }

  /// Menu prawego kliku na kropce albo wierszu: „Follow” / „Unfollow”.
  public static func menuTitle(id: String, follow: WidgetFollowState?) -> String {
    (follow?.contains(id) ?? false) ? unfollow : WidgetFollowCopy.follow
  }

  static let unfollow = WidgetFollowCopy.unfollow
}

/// Teksty przypinania w jednym miejscu (test pilnuje słów, które znikają). W interfejsie „Pin / Unpin / Pinned”, spójnie
/// z Ustawieniami i menu paska; nazwy stałych w kodzie zostają (porównania tytułów idą po stałych).
public enum WidgetFollowCopy {
  public static let follow = "Pin"
  public static let unfollow = "Unpin"
  public static let following = "Pinned"
  public static let customize = "Customize…"
  public static let unfollowAll = "Unpin All"
  public static let limitText = "5 agents pinned already. Unpin one first."
  public static let failedText = "Couldn't change pins."
  public static let goneText = "It's gone."
  public static let menuLead = "Pinned agents can interrupt you"
  public static let hint = "Pin agents in the notch to keep them on your list"
  public static func via(_ group: String) -> String { "Pinned via \(group.isEmpty ? "a group" : group)" }

  /// Nazwa listy przypiętych w menu paska i w Ustawieniach.
  public static let pinned = "Pinned agents"

  /// „Pinned agents: None” / „Pinned agents: Deck, Docs” / „Pinned agents: 3” (nazwy do 18 znaków).
  public static func menuTitle(_ names: [String]) -> String {
    switch names.count {
    case 0: return pinned + ": None"
    case 1, 2: return pinned + ": " + names.map { StatusMenuLayout.clip($0, 18) }.joined(separator: ", ")
    default: return pinned + ": \(names.count)"
    }
  }

  /// „3 pinned.” (Settings › Customize).
  public static func count(_ n: Int) -> String { n == 0 ? "Nothing pinned." : "\(n) pinned." }
}

// MARK: - strona śledzonych

public enum WidgetFollowWing {
  /// Najwięcej małych kropek na zewnętrznym końcu (pozostali śledzeni + obejrzane końce).
  public static let maxLosers = 3

  /// Składa stronę śledzonych (kolejność od zewnątrz do wcięcia; po prawej widok ją odwraca).
  /// - Parameters:
  ///   - follow: widoczny stan Follow (demon + nadpisania).
  ///   - sleeping: śpiąca mini-Glauka do wstawienia bez śledzonych (nil = brak: pet działa albo Glauka wyłączona).
  ///   - hidden: znaki workflowów zdjęte z pasa (dwuklik, „Dismiss”).
  public static func compose(model m: WidgetModel, follow: WidgetFollowState, sleeping: WidgetBandItem?,
                             autoRings: Set<String> = [],
                             hidden: WidgetHiddenWorkflows = WidgetHiddenWorkflows()) -> WidgetLeftWingResult {
    // śledzony agent z ≥ 2 przebiegami ma odcinki; jego końce (także nieobejrzane) stoją w odcinkach
    // (cały zielony / czerwony), więc nie zabierają strony śledzonych i nie stają obok jako przegrani.
    // Odcinki tylko w pierwszych dwóch pozycjach (najwyżej dwa rzędy): gdy kilka workflowów ma dopiero trzeci
    // śledzony, pas zostaje przy trzech rzędach jak przy jednym przebiegu (trzeci w zwykłym zapisie), zamiast zrzucać go do kropki.
    var stacks: [String: [WidgetWorkflowMini]] = [:]
    // Grupa z jednym agentem (tab z jednym terminalem) to ten sam terminal: jego workflowy też jako odcinki.
    for it in follow.items.prefix(WidgetFollowLayout.maxRowsSegments) where it.present {
      guard let rowId = it.kind == .agent ? it.id : (it.agents.count == 1 ? it.agents.first : nil) else { continue }
      if let s = WidgetWorkflowStack.stack(m.rows[rowId], ends: m.workflowEnds, hidden: hidden) { stacks[it.id] = s }
    }
    let rowsN = WidgetWorkflowStack.rowsFor(follow.items.prefix(WidgetFollowLayout.maxRowsSegments).map { stacks[$0.id] })
    let segMode = !stacks.isEmpty
    var followMore = 0
    let absorbed = Set(stacks.values.flatMap { $0.map(\.id) })
    let ends = hidden.visible(m.workflowEnds ?? []).filter { !absorbed.contains($0.id) }
    let unseen = ends.filter { !$0.seen }
    let seen = ends.filter(\.seen)
    var losers: [WidgetBandItem] = []
    func target(_ it: WidgetFollowItem) -> WidgetLeftTarget {
      it.kind == .agent ? .agent(it.id) : .group(it.id)
    }
    func loserHue(_ it: WidgetFollowItem) -> WidgetHue { it.present ? it.state.hue : .dim }

    var winner: (WidgetLeftKind, [WidgetBandItem])?
    if let e = unseen.first {
      winner = (.workflowEnd, [.endMark(id: e.id, hue: e.hue, label: e.bandLabel, seen: false)])
      losers += unseen.dropFirst().map { .loser(hue: $0.hue, target: .workflowEnd($0.id)) }
      losers += follow.items.map { .loser(hue: loserHue($0), target: target($0)) }
    } else if !follow.items.isEmpty {
      let shown = Array(follow.items.prefix(rowsN))
      let base = shown.map { WidgetFollowLines.line($0, autoRing: autoRings.contains($0.id)) }
      // jeden rząd na terminal, odcinki dla ≥ 2 workflowów (`WidgetWorkflowStack.bandRows`).
      let lines = WidgetWorkflowStack.bandRows(base, stacks: shown.map { stacks[$0.id] }).enumerated().map { i, l in
        WidgetWorkflowStack.decorate(l, item: shown[i], stack: stacks[shown[i].id], model: m, hidden: hidden)
      }
      winner = (.focus, [.followRows(lines, mirrored: false)])
      if segMode {
        // pozostali śledzeni jako „+N”, nie kropki.
        followMore = Swift.max(0, follow.items.count - rowsN)
      } else {
        losers += follow.items.dropFirst(rowsN).map { .loser(hue: loserHue($0), target: target($0)) }
      }
    }
    // WIDGET-R4: obejrzany koniec = ten sam znak „✓ x/x” (nie mała kropka); tylko najnowszy, starsze już obejrzane.
    losers += seen.prefix(1).map { .endMark(id: $0.id, hue: $0.hue, label: $0.bandLabel, seen: true) }
    let shownLosers = Array(losers.prefix(maxLosers))
    guard let (kind, items) = winner else {
      return WidgetLeftWingResult(kind: .empty, items: shownLosers.reversed() + (sleeping.map { [$0] } ?? []))
    }
    let more: [WidgetBandItem] = followMore > 0 ? [.followMore(followMore)] : []
    return WidgetLeftWingResult(kind: kind, items: more + shownLosers.reversed() + items)
  }

  /// Ta sama strona po prawej stronie wcięcia: od wcięcia na zewnątrz, wiersze lustrzane.
  public static func mirrored(_ items: [WidgetBandItem]) -> [WidgetBandItem] {
    items.reversed().map { i in
      if case let .followRows(l, _) = i { return .followRows(l, mirrored: true) }
      return i
    }
  }
}
