// Agenci w menu paska (WP-ONBOARDING2 §3.5, D3–D4): czysta funkcja z migawki `GET /api/agents?monitor=1`
// (`AgentsSnapshot`) → liczby do nagłówka menu, do 3 czekających agentów (pozycje z akcją: skok do terminala), taby
// do podmenu Focus i liczba dzwonków (Settings › Notifications, Health Check › Your setup). Nagłówek liczy MOICH
// agentów (`mine.visible`), nie `sessions.count` z `/api/health` (tam są wszystkie sesje w magazynie demona, łącznie
// z zamkniętymi, przez co liczba bywa bardzo duża). Stary demon bez `mine` (sprzed R2): wszyscy żywi agenci liczą się jako moi.
// Bez AppKit; źródła migawki (hak widgetu, zapasowy odczyt) wybiera `StatusMenu`.
import Foundation

public enum MenuAsk: String, Sendable { case permission, question, waiting }

public struct MenuWaitingAgent: Equatable, Sendable {
  public var id: String
  public var name: String
  public var ask: MenuAsk

  public init(id: String, name: String, ask: MenuAsk) {
    self.id = id
    self.name = name
    self.ask = ask
  }
}

public struct MenuTab: Equatable, Sendable {
  public var id: String
  public var name: String
  public var focused: Bool

  public init(id: String, name: String, focused: Bool) {
    self.id = id
    self.name = name
    self.focused = focused
  }
}

public struct MenuAgents: Equatable, Sendable {
  /// Najwięcej czekających jako pozycje menu (reszta: „+N more waiting”).
  public static let waitingLimit = 3

  /// `mine.visible.count`; stary demon (`mine == nil`): wszyscy żywi agenci z migawki.
  public var mine: Int
  /// `mine.others.count`.
  public var others: Int
  /// Moi z `group == "needs"`.
  public var waitingMine: Int
  /// Moi z `group == "working"`.
  public var workingMine: Int
  /// `mine.othersWaiting.count`.
  public var waitingOthers: Int
  /// Najwyżej `waitingLimit`: moi czekający w kolejności `mine.visible`, potem `mine.othersWaiting`.
  public var waiting: [MenuWaitingAgent]
  public var moreWaiting: Int
  /// Taby pluginu w kolejności `order` z ✓ przy skupionych; skupione taby, których plugin już nie zgłasza, na końcu.
  public var tabs: [MenuTab]
  /// Nazwy skupionych tabów w kolejności włączenia (najstarszy pierwszy).
  public var focusNames: [String]
  /// `tabs != nil` (plugin Obsidiana zgłasza taby).
  public var pluginConnected: Bool
  /// Agenci z dzwonkiem: `pins[id].bell` albo `autoBell` (skupienie).
  public var bells: Int
  /// FOLLOW: demon ma `follow` (menu „Following: …”, Settings › Customize); false = stary demon (menu „Focus”).
  public var followAvailable = false
  /// Nazwy śledzonych w kolejności `at`.
  public var followNames: [String] = []
  /// Pozycje podmenu „Following”: grupy bieżącego źródła kropek (z ✓ przy śledzonych) i śledzeni agenci (✓).
  /// `id` = to, co idzie do `POST /api/follow`.
  public var followMenu: [MenuTab] = []
  /// Kropki ze stacku (Customize › Dots show).
  public var groups: WidgetGroupsState?
  /// `projects[]` (Customize › Projects).
  public var projects: [WidgetProjectRow] = []

  public init(mine: Int = 0, others: Int = 0, waitingMine: Int = 0, workingMine: Int = 0, waitingOthers: Int = 0,
              waiting: [MenuWaitingAgent] = [], moreWaiting: Int = 0, tabs: [MenuTab] = [], focusNames: [String] = [],
              pluginConnected: Bool = false, bells: Int = 0) {
    self.mine = mine
    self.others = others
    self.waitingMine = waitingMine
    self.workingMine = workingMine
    self.waitingOthers = waitingOthers
    self.waiting = waiting
    self.moreWaiting = moreWaiting
    self.tabs = tabs
    self.focusNames = focusNames
    self.pluginConnected = pluginConnected
    self.bells = bells
  }

  public static let empty = MenuAgents()

  /// Skupione taby (do „Clear Focus”).
  public var focusedTabs: [MenuTab] { tabs.filter(\.focused) }

  public static func from(_ s: AgentsSnapshot) -> MenuAgents {
    let live = s.agents.filter(\.isLive)
    var byId: [String: WidgetAgent] = [:]
    for a in s.agents where byId[a.id] == nil { byId[a.id] = a }
    var out = MenuAgents()

    let mineRows: [WidgetAgent]
    var othersWaitingRows: [WidgetAgent] = []
    if let m = s.mine {
      mineRows = m.visible.compactMap { byId[$0] }
      out.others = m.others.count
      // Model sprzątania (16.11): stare pytania (`mine.stale`) nie czekają — demon i tak ich nie liczy, tu podwójnie.
      let stale = Set(m.stale)
      let waitingIds = m.othersWaiting.filter { !stale.contains($0) }
      othersWaitingRows = waitingIds.compactMap { byId[$0] }
      out.waitingOthers = waitingIds.count
      let ids = Set(s.agents.map(\.id))
      let belled = Set(m.pins.filter { $0.value.bell }.map(\.key)).union(m.autoBell)
      out.bells = belled.intersection(ids).count
    } else {
      mineRows = live
    }
    out.mine = s.mine?.visible.count ?? live.count
    out.waitingMine = mineRows.filter { $0.group == "needs" }.count
    out.workingMine = mineRows.filter { $0.group == "working" }.count

    let waitingAll = mineRows.filter { $0.group == "needs" } + othersWaitingRows
    out.waiting = waitingAll.prefix(waitingLimit).map { a in
      MenuWaitingAgent(id: a.id, name: a.name, ask: a.permission != nil ? .permission : a.question != nil ? .question : .waiting)
    }
    out.moreWaiting = max(0, waitingAll.count - waitingLimit)

    let focus = s.focusMode?.tabs ?? []
    let focusIds = Set(focus.map(\.tabId))
    out.pluginConnected = s.tabs != nil
    let plugin = (s.tabs ?? []).sorted { $0.order < $1.order }
    out.tabs = plugin.map { MenuTab(id: $0.id, name: $0.name, focused: focusIds.contains($0.id)) }
    let known = Set(plugin.map(\.id))
    for f in focus where !known.contains(f.tabId) {
      out.tabs.append(MenuTab(id: f.tabId, name: f.name, focused: true))
    }
    out.focusNames = focus.map { f in
      let n = f.name.isEmpty ? (plugin.first { $0.id == f.tabId }?.name ?? "") : f.name
      return n.isEmpty ? "Tab" : n
    }
    out.groups = s.groups
    out.projects = s.projects ?? []
    if let f = s.follow {
      // FOLLOW (§2.5): jedno pojęcie zamiast dzwonków i skupienia.
      out.followAvailable = true
      out.followNames = f.names
      out.bells = f.items.count
      var items: [MenuTab] = (s.groups?.items ?? []).filter(\.followable).map {
        MenuTab(id: $0.id, name: $0.name.isEmpty ? "Group" : $0.name, focused: f.contains($0.id))
      }
      let known = Set(items.map(\.id))
      for it in f.items where !known.contains(it.id) && !known.contains(it.key) {
        items.append(MenuTab(id: it.id, name: it.name.isEmpty ? (it.kind == .agent ? "Agent" : "Group") : it.name,
                             focused: true))
      }
      out.followMenu = items
    }
    return out
  }
}
