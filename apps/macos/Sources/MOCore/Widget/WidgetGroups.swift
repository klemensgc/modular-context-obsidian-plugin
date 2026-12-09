// Kropki ze stacku i projekty jako filtry (WP-FOLLOW-CUSTOMIZE §3, §4, §5.1):
//   · `groups` z demona = to, co znaczy jedna kropka: tab Obsidiana (`obsidian-tabs`), projekt (`projects`) albo agent
//     (`agents`); źródło liczy demon (Auto z histerezą, ustawienie `dotsSource`), widget tylko rysuje. Najwyżej 6 kropek,
//     ostatnia może być „resztą” (`id: "rest"`, nie do śledzenia; „Outside Obsidian” / „Other projects” / „More”);
//   · `filter` (tylko przy `?filter=<projectId>`): zawężona lista, „Recent”, `tidyable`, `outsideWaiting`;
//   · pola wiersza: `project`, `client`, `groupId`, `followed`, `followedVia`;
//   · `projects[]` (grupy własne z `paths`) do Settings › Customize;
//   · strony pasa (`sides`, ustawienie aplikacji): „Dots · Following” (domyślnie: kropki po lewej od wycięcia,
//     śledzeni i przypięci po prawej) albo „Following · Dots”;
//   · chipy nad listą (§4): „All” + projekty z wierszem w `mine`, tylko przy ≥ 2 projektach, najwyżej 5 + „More”
//     (ile się mieści w szerokości listy; reszta w „More”), aktywny zawsze widoczny; filtr pamiętany na Macu, powrót do
//     „All”, gdy projektu nie ma w danych dłużej niż 60 s.
// Wszystko pobłażliwie: brak klucza = stary demon (UI jak dziś), zły wpis = pominięty.
import CoreGraphics
import Foundation

// MARK: - grupy (kropki)

public enum WidgetDotsSource: String, Equatable, Sendable, CaseIterable {
  case obsidianTabs = "obsidian-tabs", projects, agents
}

/// Ustawienie demona `dotsSource` (Settings › Customize › Dots show).
public enum WidgetDotsSetting: String, Equatable, Sendable, CaseIterable {
  case auto, obsidianTabs = "obsidian-tabs", projects, agents

  public var title: String {
    switch self {
    case .auto: return "Auto"
    case .obsidianTabs: return "Obsidian tabs"
    case .projects: return "Projects"
    case .agents: return "Agents"
    }
  }
}

extension WidgetDotsSource {
  public var title: String { WidgetDotsSetting(rawValue: rawValue)?.title ?? rawValue }
}

public enum WidgetGroupKind: String, Equatable, Sendable { case tab, project, agent, rest }

/// Grupa = jedna kropka.
public struct WidgetGroup: Equatable, Sendable {
  public static let restId = "rest"
  public var id: String
  public var kind: WidgetGroupKind
  public var name: String
  public var order: Int
  public var state: WidgetTabState
  public var open: Int
  public var urgentId: String?
  public var agents: [String]
  public var followed: Bool

  public init(id: String, kind: WidgetGroupKind, name: String = "", order: Int = 0, state: WidgetTabState = .idle,
              open: Int = 0, urgentId: String? = nil, agents: [String] = [], followed: Bool = false) {
    self.id = id
    self.kind = kind
    self.name = name
    self.order = order
    self.state = state
    self.open = open
    self.urgentId = urgentId
    self.agents = agents
    self.followed = followed
  }

  /// Da się śledzić (nie „reszta”, nie „Other”).
  public var followable: Bool { kind != .rest && id != "proj:other" }
}

public struct WidgetGroupsState: Equatable, Sendable {
  public static let defaultMax = 6
  public var source: WidgetDotsSource
  public var setting: WidgetDotsSetting
  /// Ustawienie jawne bez spełnienia (taby bez wtyczki): demon liczy jak Auto.
  public var fallback: Bool
  /// Źródła możliwe teraz (Customize wygasza resztę).
  public var available: [WidgetDotsSource]
  public var max: Int
  /// Kropki zawężone filtrem.
  public var filtered: Bool
  public var items: [WidgetGroup]

  public init(source: WidgetDotsSource, setting: WidgetDotsSetting = .auto, fallback: Bool = false,
              available: [WidgetDotsSource] = WidgetDotsSource.allCases, max: Int = WidgetGroupsState.defaultMax,
              filtered: Bool = false, items: [WidgetGroup] = []) {
    self.source = source
    self.setting = setting
    self.fallback = fallback
    self.available = available
    self.max = max
    self.filtered = filtered
    self.items = items
  }

  public func group(_ id: String) -> WidgetGroup? { items.first { $0.id == id } }
}

/// `filter` (tylko przy `?filter=`).
public struct WidgetFilterState: Equatable, Sendable {
  public var projectId: String
  public var label: String
  public var present: Bool
  public var visible: [String]
  public var others: [String]
  public var tidyable: Int
  public var outsideWaiting: Int

  public init(projectId: String, label: String = "", present: Bool = true, visible: [String] = [],
              others: [String] = [], tidyable: Int = 0, outsideWaiting: Int = 0) {
    self.projectId = projectId
    self.label = label
    self.present = present
    self.visible = visible
    self.others = others
    self.tidyable = tidyable
    self.outsideWaiting = outsideWaiting
  }
}

/// Projekt wiersza (`project: {id, label}`).
public struct WidgetProjectRef: Equatable, Sendable {
  public var id: String
  public var label: String

  public init(id: String, label: String) {
    self.id = id
    self.label = label
  }
}

/// Wiersz `projects[]` (Settings › Customize: grupy własne z folderami).
public struct WidgetProjectRow: Equatable, Sendable {
  public var id: String
  public var label: String
  /// `repo | folder | group`.
  public var kind: String
  public var cwd: String
  /// Foldery grupy własnej (§4); bez pola = sam `cwd`.
  public var paths: [String]
  /// W tym folderze wolno uruchomić agenta (`canSpawn`; stara usługa bez pola = tak, usługa i tak sprawdza przy starcie).
  public var canSpawn: Bool
  /// Ostatnia aktywność w projekcie (ms epoch zegara usługi); nil = brak pola.
  public var lastActive: Double?

  public init(id: String, label: String, kind: String, cwd: String = "", paths: [String] = [], canSpawn: Bool = true,
              lastActive: Double? = nil) {
    self.id = id
    self.label = label
    self.kind = kind
    self.cwd = cwd
    self.paths = paths
    self.canSpawn = canSpawn
    self.lastActive = lastActive
  }

  public var isCustomGroup: Bool { kind == "group" }
  /// Foldery do pokazania (bez `paths` — sam folder startowy).
  public var folders: [String] { paths.isEmpty ? (cwd.isEmpty ? [] : [cwd]) : paths }
}

extension AgentsSnapshot {
  static func decodeGroups(_ r: JSONFields) -> WidgetGroupsState? {
    guard let g = try? r.optObject("groups"),
          let src = ((try? g.optString("source")) ?? nil).flatMap(WidgetDotsSource.init(rawValue:)) else { return nil }
    var out = WidgetGroupsState(source: src)
    out.setting = ((try? g.optString("setting")) ?? nil).flatMap(WidgetDotsSetting.init(rawValue:)) ?? .auto
    out.fallback = ((try? g.optBool("fallback")) ?? nil) ?? false
    if let av = (try? g.optStrings("available")) ?? nil { out.available = av.compactMap(WidgetDotsSource.init(rawValue:)) }
    out.max = Swift.max(1, ((try? g.optInt("max")) ?? nil) ?? WidgetGroupsState.defaultMax)
    out.filtered = ((try? g.optBool("filtered")) ?? nil) ?? false
    for t in lenientObjects(g, "items") {
      guard let id = (try? t.optString("id")) ?? nil, !id.isEmpty else { continue }
      let kind = ((try? t.optString("kind")) ?? nil).flatMap(WidgetGroupKind.init(rawValue:))
        ?? (id == WidgetGroup.restId ? .rest : .project)
      out.items.append(WidgetGroup(
        id: id, kind: kind, name: ((try? t.optString("name")) ?? nil) ?? "", order: ((try? t.optInt("order")) ?? nil) ?? 0,
        state: ((try? t.optString("state")) ?? nil).flatMap(WidgetTabState.init(rawValue:)) ?? .idle,
        open: Swift.max(0, ((try? t.optInt("open")) ?? nil) ?? 0), urgentId: (try? t.optString("urgentId")) ?? nil,
        agents: ((try? t.optStrings("agents")) ?? nil) ?? [], followed: ((try? t.optBool("followed")) ?? nil) ?? false))
    }
    // „Reszta” zawsze ostatnia, reszta w kolejności `order` (stabilnie), najwyżej `max` razem.
    let rest = out.items.filter { $0.kind == .rest }
    let main = out.items.filter { $0.kind != .rest }.enumerated()
      .sorted { $0.element.order != $1.element.order ? $0.element.order < $1.element.order : $0.offset < $1.offset }
      .map(\.element)
    if let r = rest.first {
      out.items = Array(main.prefix(out.max - 1)) + [r]
    } else {
      out.items = Array(main.prefix(out.max))
    }
    return out
  }

  static func decodeFilter(_ r: JSONFields) -> WidgetFilterState? {
    guard let f = try? r.optObject("filter"), let pid = (try? f.optString("projectId")) ?? nil, !pid.isEmpty else {
      return nil
    }
    return WidgetFilterState(projectId: pid, label: ((try? f.optString("label")) ?? nil) ?? "",
                             present: ((try? f.optBool("present")) ?? nil) ?? true,
                             visible: ((try? f.optStrings("visible")) ?? nil) ?? [],
                             others: ((try? f.optStrings("others")) ?? nil) ?? [],
                             tidyable: Swift.max(0, ((try? f.optInt("tidyable")) ?? nil) ?? 0),
                             outsideWaiting: Swift.max(0, ((try? f.optInt("outsideWaiting")) ?? nil) ?? 0))
  }

  static func decodeProjects(_ r: JSONFields) -> [WidgetProjectRow]? {
    guard r.raw("projects") is [Any] else { return nil }
    return lenientObjects(r, "projects").compactMap { p in
      guard let id = (try? p.optString("id")) ?? nil, !id.isEmpty else { return nil }
      let name = ((try? p.optString("name")) ?? nil) ?? nil
      let label = name ?? ((try? p.optString("label")) ?? nil) ?? ""
      return WidgetProjectRow(id: id, label: label, kind: ((try? p.optString("kind")) ?? nil) ?? "folder",
                              cwd: ((try? p.optString("cwd")) ?? nil) ?? "", paths: ((try? p.optStrings("paths")) ?? nil) ?? [],
                              canSpawn: ((try? p.optBool("canSpawn")) ?? nil) ?? true,
                              lastActive: (try? p.optDouble("lastActive")) ?? nil)
    }
  }

  static func decodeProjectRef(_ a: JSONFields) -> WidgetProjectRef? {
    guard let p = (try? a.optObject("project")) ?? nil, let id = (try? p.optString("id")) ?? nil, !id.isEmpty else {
      return nil
    }
    return WidgetProjectRef(id: id, label: ((try? p.optString("label")) ?? nil) ?? "")
  }

  /// Ścieżka odczytu z filtrem projektu (§4: stan widoku, demon niczego nie zapamiętuje). `monitor=1` zawsze.
  public static func path(filter: String?) -> String {
    guard let f = filter, !f.isEmpty else { return path }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.~:")
    return path + "&filter=" + (f.addingPercentEncoding(withAllowedCharacters: allowed) ?? f)
  }
}

// MARK: - strony pasa

/// Która strona wcięcia niesie śledzone (§5, `widget-settings.json` → `sides`). JEDYNE źródło prawdy o stronach pasa:
/// z tej wartości wynikają szerokości skrzydeł po obu stronach kamery (`WidgetViewState.left/right` → `NotchGeometry`), kolejność
/// elementów strony śledzonych (po prawej lustro: kropka przy kamerze, licznik na zewnątrz), strefy najechania
/// i przeciągania, etykiety pod pasem, znak końca workflowu i stos workflowów, miejsce sowy Glauki i przewodnik.
/// Nazwy z „Left” w typach (`WidgetLeftWing`, `WidgetLeftKind`, `WidgetLeftTarget`, `leftKind`, `leftTarget`) znaczą
/// ROLĘ „strona śledzonych”, nie fizyczną stronę; `WidgetViewState.left/right` i `leftWing/rightWing` — stronę fizyczną.
public enum WidgetSides: String, Equatable, Sendable, CaseIterable {
  /// Kropki agentów po lewej, śledzony agent i workflowy po prawej.
  case dotsFollowing = "dots-following"
  /// Śledzone po lewej, kropki po prawej.
  case followingDots = "following-dots"

  /// Domyślnie kropki agentów po lewej, śledzony lub przypięty agent i workflowy po prawej.
  public static let `default` = WidgetSides.dotsFollowing
  public var followOnLeft: Bool { self == .followingDots }
  /// Fizyczna strona śledzonych i strona kropek.
  public var followSide: WidgetBandSide { followOnLeft ? .left : .right }
  public var dotsSide: WidgetBandSide { followOnLeft ? .right : .left }
  public var followZone: WidgetTabDrag.Zone { followOnLeft ? .left : .right }
  public var dotsZone: WidgetTabDrag.Zone { followOnLeft ? .right : .left }

  public var title: String {
    switch self {
    case .followingDots: return "Following · Dots"
    case .dotsFollowing: return "Dots · Following"
    }
  }
}

/// Fizyczna strona pasa.
public enum WidgetBandSide: String, Equatable, Sendable { case left, right }

// MARK: - kropki z grup

public enum WidgetGroupDots {
  /// Kropki strony kropek: śledzona grupa (albo przeciągana) zostawia lukę; „reszta” = zwykła kropka o id `rest`.
  public static func items(_ g: WidgetGroupsState, follow: WidgetFollowState?, dragging: String?) -> [WidgetBandItem] {
    g.items.prefix(g.max).map { grp in
      if grp.kind != .rest {
        let followed = follow.map { $0.contains(grp.id) } ?? grp.followed
        if followed || dragging == grp.id { return .gap(tabId: grp.id) }
      }
      return .tab(id: grp.id, name: grp.name, hue: grp.state.hue, dimmed: grp.kind != .rest && grp.state == .idle)
    }
  }
}

// MARK: - chipy (filtry projektów)

public struct WidgetChip: Equatable, Sendable, Identifiable {
  public static let allId = ""
  public var id: String
  public var name: String
  /// Kolor kropki stanu; nil = bez kropki („All” bez czekających spoza filtra).
  public var hue: WidgetHue?
  public var dimmed: Bool
  public var breathes: Bool

  public init(id: String, name: String, hue: WidgetHue?, dimmed: Bool = false, breathes: Bool = false) {
    self.id = id
    self.name = name
    self.hue = hue
    self.dimmed = dimmed
    self.breathes = breathes
  }

  public var isAll: Bool { id == WidgetChip.allId }
}

/// Wiersz chipów nad listą.
public struct WidgetChipRow: Equatable, Sendable {
  public var all: WidgetChip
  public var chips: [WidgetChip]
  /// Projekty w menu chipa przepełnienia „+N” (kolejność jak chipy).
  public var more: [WidgetChip]
  /// Aktywny filtr (nil = „All”).
  public var active: String?

  public init(all: WidgetChip, chips: [WidgetChip], more: [WidgetChip] = [], active: String? = nil) {
    self.all = all
    self.chips = chips
    self.more = more
    self.active = active
  }
}

public enum WidgetChips {
  public static let maxProjects = 5
  public static let nameMax = 14
  public static let allTitle = "All"
  /// Chip przepełnienia (MINIMAL-A §4.4: „+N”, żeby nie było dwóch „More”).
  public static func overflowTitle(_ n: Int) -> String { "+\(n)" }
  /// Tekst 13 pt, chip 22 pt (w wierszu filtrów 26 pt widoku „More”).
  public static let font: CGFloat = 13
  public static let height: CGFloat = 22
  public static let gap: CGFloat = 6
  public static let padH: CGFloat = 10
  public static let dot: CGFloat = 6
  /// Szacunek szerokości znaku Inter Tight 13 pt (tylko do upakowania; widok rysuje naturalną szerokość).
  public static let charWidth: CGFloat = 7.2

  public static func clip(_ s: String) -> String {
    s.count > nameMax ? String(s.prefix(nameMax - 1)) + "…" : s
  }

  /// Szerokość chipa (szacunek).
  public static func width(_ c: WidgetChip) -> CGFloat {
    (CGFloat(c.name.count) * charWidth).rounded(.up) + 2 * padH + (c.hue != nil ? dot + 6 : 0)
  }

  /// Słowo filtra w wierszu tytułu: znaki mono 12 pt; odstęp między słowami 8 pt.
  public static func wordWidth(_ c: WidgetChip) -> CGFloat { CGFloat(c.name.count) * SurfaceTokens.charWidth }
  public static let wordGap: CGFloat = SurfaceTokens.dotToName

  public static func state(_ a: WidgetAgent) -> WidgetTabState {
    switch a.group {
    case "needs": return WidgetModel.isFailure(a) ? .stuck : .needs
    case "working": return .working
    case "done": return .done
    default: return .idle
    }
  }

  /// Chipy z modelu (projekty wierszy `mine.visible ∪ mine.others`); nil przy < 2 projektach (bez wiersza chipów).
  /// - Parameters:
  ///   - active: zapamiętany filtr; projekt, którego nie ma w danych, zostaje widoczny jako chip (wraca do „All”
  ///     dopiero po 60 s, `WidgetFilterMemory`).
  ///   - width: szerokość listy (pt) — chipy, które się nie mieszczą, idą do „More”.
  ///   - words: filtry jako słowa mono 12 pt w wierszu tytułu (szerokość = znaki × 7,2, odstęp 8) zamiast pigułek.
  public static func make(model m: WidgetModel, active: String?, width avail: CGFloat = 396,
                          words: Bool = false) -> WidgetChipRow? {
    guard let mn = m.mine else { return nil }
    var byId: [String: (label: String, state: WidgetTabState)] = [:]
    var order: [String] = []
    for id in mn.visible + mn.others {
      guard let a = m.rows[id], let p = a.project else { continue }
      let st = state(a)
      if let cur = byId[p.id] {
        if st.rank > cur.state.rank { byId[p.id] = (cur.label, st) }
      } else {
        byId[p.id] = (p.label, st)
        order.append(p.id)
      }
    }
    var all = order.map { id -> WidgetChip in
      let v = byId[id]!
      return WidgetChip(id: id, name: clip(v.label.isEmpty ? "Project" : v.label), hue: v.state.hue,
                        dimmed: v.state == .idle, breathes: v.state == .needs)
    }
    // Zapamiętany filtr bez wiersza (np. projekt na chwilę zniknął): chip zostaje, żeby człowiek widział filtr.
    if let a = active, !a.isEmpty, byId[a] == nil {
      let label = m.filter?.projectId == a ? m.filter!.label : ""
      all.append(WidgetChip(id: a, name: clip(label.isEmpty ? "Project" : label), hue: .dim, dimmed: true))
    }
    guard all.count >= 2 || (active.map { !$0.isEmpty } ?? false) && all.count >= 1 else { return nil }
    // Najpilniejszy stan projektu pierwszy (czeka, błąd, pracuje, koniec, bezczynny), potem alfabetycznie.
    all.sort { l, r in
      let lr = byId[l.id]?.state.rank ?? -1, rr = byId[r.id]?.state.rank ?? -1
      if lr != rr { return lr > rr }
      return l.name.localizedCaseInsensitiveCompare(r.name) == .orderedAscending
    }
    let outsideWaiting = (m.filter?.outsideWaiting ?? 0) > 0 && active != nil && !(active!.isEmpty)
    let allChip = WidgetChip(id: WidgetChip.allId, name: allTitle, hue: outsideWaiting ? .amber : nil,
                             breathes: outsideWaiting)
    let shownCountHint = min(maxProjects, all.count)
    var shown = Array(all.prefix(maxProjects))
    var rest = Array(all.dropFirst(maxProjects))
    // Upakowanie w szerokość wiersza filtrów: „All” + chipy + „+N”.
    let moreChip = WidgetChip(id: "more", name: overflowTitle(max(1, all.count - shownCountHint)), hue: nil)
    func fits(_ list: [WidgetChip], more: Bool) -> Bool {
      let ws: [WidgetChip] = [allChip] + list + (more ? [moreChip] : [])
      let sum: CGFloat = ws.map { words ? wordWidth($0) : WidgetChips.width($0) }.reduce(0, +)
      return sum + (words ? wordGap : gap) * CGFloat(Swift.max(0, ws.count - 1)) <= avail
    }
    while !shown.isEmpty, !fits(shown, more: !rest.isEmpty) {
      rest.insert(shown.removeLast(), at: 0)
    }
    // Aktywny zawsze widoczny: zastępuje ostatni widoczny chip.
    if let a = active, !a.isEmpty, let i = rest.firstIndex(where: { $0.id == a }) {
      let chip = rest.remove(at: i)
      if let last = shown.popLast() { rest.insert(last, at: 0) }
      shown.append(chip)
    }
    return WidgetChipRow(all: allChip, chips: shown, more: rest, active: (active?.isEmpty ?? true) ? nil : active)
  }
}

/// Pamięć filtra: projekt nieobecny w danych dłużej niż 60 s → powrót do „All” (§4).
public struct WidgetFilterMemory: Equatable, Sendable {
  public static let absentMs = 60_000
  public private(set) var absentSince: Int?

  public init() {}

  /// Obserwacja migawki; true = czas wrócić do „All”.
  public mutating func observe(active: String?, model m: WidgetModel, nowMs: Int) -> Bool {
    guard let a = active, !a.isEmpty, let mn = m.mine else {
      absentSince = nil
      return false
    }
    let present = (mn.visible + mn.others).contains { m.rows[$0]?.project?.id == a }
      && (m.filter.map { $0.projectId != a || $0.present } ?? true)
    if present {
      absentSince = nil
      return false
    }
    let since = absentSince ?? nowMs
    absentSince = since
    return nowMs - since >= WidgetFilterMemory.absentMs
  }

  public mutating func reset() { absentSince = nil }
}

// MARK: - cel kropki

/// Co robi klik i gest na kropce (§3.4): tab → `/api/focus-tab` (surowe id taba), projekt / agent → `/api/focus-group`,
/// „reszta” → najpilniejszy agent (`/api/focus`).
public enum WidgetDotTarget: Equatable, Sendable {
  case tab(String)
  case group(String)
  case agent(String)
  case none

  public static func resolve(dotId: String, groups: WidgetGroupsState?) -> WidgetDotTarget {
    guard let g = groups else { return .tab(dotId) }
    guard let grp = g.group(dotId) else { return .none }
    switch grp.kind {
    case .tab: return .tab(dotId.hasPrefix("tab:") ? String(dotId.dropFirst(4)) : dotId)
    case .rest: return grp.urgentId.map { .agent($0) } ?? .none
    case .project, .agent: return .group(dotId)
    }
  }

  /// Identyfikator do `POST /api/follow` dla kropki; nil = nie do śledzenia („reszta”, „Other”). Bez `groups` kropka
  /// to tab R3, a grupa taba ma id `tab:<tabId>`.
  public static func followId(dotId: String, groups: WidgetGroupsState?) -> String? {
    guard let g = groups else { return "tab:\(dotId)" }
    guard let grp = g.group(dotId), grp.followable else { return nil }
    return grp.id
  }
}
