// „Hide” przy wcięciu: agent (albo agenci kropki-grupy: tab, projekt) zbyty prawym klikiem. Stan lokalny aplikacji,
// kluczowany sesją agenta, zapisany w pliku obok ustawień widgetu (przeżywa restart aplikacji). Usługa dostaje tylko
// wyciszenie dźwięku i banera tej sesji (`WidgetCommandClient.mute`); „hidden” usługi (archiwum tablicy i telefonu:
// `POST /api/archive`) wyjmuje wiersz z listy całkiem i odmawia wiersza z otwartą decyzją, a tu wiersz ma zostać
// w „Others” razem ze swoim pytaniem albo prośbą o zgodę.
//
// „Hide” na kropce-grupie ukrywa agentów tej grupy z CHWILI kliknięcia (ich klucze sesji), nie samą grupę: agent, który
// dołączy do grupy później, jest widoczny normalnie (ma kropkę, może postawić kartę). Agenci ukryci razem wracają razem
// („Show” na jednym z nich).
//
// Skutek ukrycia liczy jedna funkcja na migawce (`AgentsSnapshot.withHidden`), zanim powstanie model wcięcia:
//   · `mine`: wiersz schodzi z `visible` na początek `others` (szuflada „Others · N”), wypada z `othersWaiting`
//     (czekający nie staje na górze listy), z przypięć i śledzonych wprost;
//   · `alarms`: bez alarmów ukrytego (bez linii samoczynnej i samoczynnego rozwinięcia);
//   · `groups`: bez kropki, której wszyscy agenci są ukryci.
// Wiersz agenta zostaje w migawce nietknięty: pytanie i prośba o zgodę dalej czekają, a karta otwiera się z „Others”
// zwykłą drogą (odpowiedź, Allow, Deny bez zmian). Ukrycie niczego nie wysyła do agenta.
//
// Koniec ukrycia: „Show” albo koniec sesji każdego agenta osobno — wiersz zamknięty (`closed`) albo nieobecny
// w migawkach dłużej niż `graceMs` (chwilowa przerwa usługi nie zdejmuje ukrycia). Wiersz bez `sessionId` (terminal,
// zanim podłączy się sesja; stara usługa) kluczowany id wiersza; gdy sesja się pojawi, klucz przechodzi na sesję.
import Foundation

/// Słowa menu ukrycia.
public enum WidgetHideCopy {
  public static let hide = "Hide"
  public static let show = "Show"
}

/// Zbiór ukrytych: agenci po kluczu sesji i zbiory agentów ukrytych razem z kropki-grupy.
public struct WidgetHiddenAgents: Equatable, Sendable, Codable {
  /// `s:<sessionId>` albo (bez sesji) `r:<id wiersza>`.
  public var agents: Set<String> = []
  /// Id grupy kropki (`tab:…`, `proj:…`) → klucze agentów ukrytych jednym „Hide” na tej kropce.
  public var together: [String: Set<String>] = [:]
  /// Zapis sprzed ukrywania po kluczach: id grup do przeliczenia na agentów przy pierwszej migawce.
  public var legacyGroups: Set<String> = []

  public init(agents: Set<String> = [], together: [String: Set<String>] = [:]) {
    self.agents = agents
    self.together = together
  }

  private enum CodingKeys: String, CodingKey { case agents, together, groups }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    agents = try c.decodeIfPresent(Set<String>.self, forKey: .agents) ?? []
    together = try c.decodeIfPresent([String: Set<String>].self, forKey: .together) ?? [:]
    legacyGroups = (try? c.decodeIfPresent(Set<String>.self, forKey: .groups)) ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(agents, forKey: .agents)
    if !together.isEmpty { try c.encode(together, forKey: .together) }
    if !legacyGroups.isEmpty { try c.encode(legacyGroups, forKey: .groups) }
  }

  public var isEmpty: Bool { agents.isEmpty && legacyGroups.isEmpty }

  /// Klucz ukrycia wiersza.
  public static func key(_ a: WidgetAgent) -> String { a.sessionId.map { "s:\($0)" } ?? "r:\(a.id)" }

  /// Id wierszy migawki ukrytych (wprost albo jednym „Hide” na kropce-grupie).
  public func rowIds(in s: AgentsSnapshot) -> Set<String> {
    guard !agents.isEmpty else { return [] }
    return Set(s.agents.filter { agents.contains(Self.key($0)) }.map(\.id))
  }

  /// Żywi agenci grupy kropki w migawce `s` (z `groupId` wiersza albo z listy kropki).
  public static func members(group id: String, in s: AgentsSnapshot) -> [WidgetAgent] {
    let listed = Set(s.groups?.items.first { $0.id == id }?.agents ?? [])
    return s.agents.filter { !$0.closed && ($0.groupId == id || listed.contains($0.id)) }
  }

  /// Grupa, z której wiersz został ukryty razem z innymi: „Show” zdejmuje wtedy ukrycie całego zbioru.
  public func group(of rowId: String, in s: AgentsSnapshot) -> String? {
    guard let a = s.agents.first(where: { $0.id == rowId }) else { return nil }
    let k = Self.key(a)
    return together.first { $0.value.contains(k) }?.key
  }
}

public extension AgentsSnapshot {
  /// Migawka wcięcia bez ukrytych wierszy w widocznych miejscach (opis na górze pliku). `ids` = `rowIds(in:)`.
  func withHidden(_ ids: Set<String>) -> AgentsSnapshot {
    guard !ids.isEmpty else { return self }
    var s = self
    if var mn = s.mine {
      let moved = mn.visible.filter { ids.contains($0) }
      mn.visible.removeAll { ids.contains($0) }
      mn.others = moved + mn.others.filter { !moved.contains($0) }
      mn.othersWaiting.removeAll { ids.contains($0) }
      mn.autoBell.removeAll { ids.contains($0) }
      mn.followed?.removeAll { ids.contains($0) }
      for id in ids where mn.pins[id] != nil { mn.pins[id] = WidgetPin() }
      s.mine = mn
    }
    s.watched.removeAll { ids.contains($0) }
    s.alarms.removeAll { ids.contains($0.id) }
    if var f = s.follow {
      f.items.removeAll { $0.kind == .agent && ids.contains($0.id) }
      s.follow = f
    }
    if var g = s.groups {
      // Kropka, której wszyscy agenci są ukryci, znika; nowy agent w grupie przywraca kropkę (on nie jest ukryty).
      g.items.removeAll { grp in !grp.agents.isEmpty && grp.agents.allSatisfy(ids.contains) }
      // Kropka grupy z ukrytym czekającym: bursztyn tylko wtedy, gdy czeka ktoś nieukryty (ukryty nie woła z pasa).
      let byId = Dictionary(s.agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
      for i in g.items.indices where g.items[i].agents.contains(where: ids.contains) {
        let rest = g.items[i].agents.filter { !ids.contains($0) }.compactMap { byId[$0] }
        if g.items[i].state == .needs, !rest.contains(where: { $0.group == "needs" }) {
          g.items[i].state = rest.contains { $0.group == "working" } ? .working
            : (rest.contains { $0.group == "done" } ? .done : .idle)
        }
        if let u = g.items[i].urgentId, ids.contains(u) { g.items[i].urgentId = rest.first?.id }
      }
      s.groups = g
    }
    if var flt = s.filter {
      let moved = flt.visible.filter { ids.contains($0) }
      flt.visible.removeAll { ids.contains($0) }
      flt.others = moved + flt.others.filter { !moved.contains($0) }
      s.filter = flt
    }
    return s
  }
}

/// Ukryci z zapisem i końcem z sesją. Wołać z jednego wątku (w aplikacji: główny). `path` nil = tylko w pamięci (testy).
public final class WidgetHiddenAgentsStore {
  public static let fileName = "widget-hidden.json"
  /// Ile wiersz może zniknąć z migawek, zanim jego ukrycie wygaśnie (restart usługi, chwilowa przerwa).
  public static let graceMs: Double = 120_000

  public let path: String?
  public private(set) var value: WidgetHiddenAgents
  /// Ostatnie zobaczenie klucza w migawce (ms); po starcie liczone od startu.
  private var lastSeen: [String: Double] = [:]

  public static func path(inDockDir dir: String) -> String { (dir as NSString).appendingPathComponent(fileName) }

  public init(path: String?, nowMs: Double) {
    self.path = path
    let data = path.flatMap { FileManager.default.contents(atPath: $0) }
    value = data.flatMap { try? JSONDecoder().decode(WidgetHiddenAgents.self, from: $0) } ?? WidgetHiddenAgents()
    for k in value.agents { lastSeen[k] = nowMs }
  }

  /// Klucze sesji ukrytych (`s:<sessionId>` bez przedrostka): wyciszenie dźwięku i banera w usłudze.
  public var sessionIds: Set<String> {
    Set(value.agents.filter { $0.hasPrefix("s:") }.map { String($0.dropFirst(2)) })
  }

  /// Ukrycie wiersza `rowId` z migawki `s`; false = nie ma takiego wiersza.
  @discardableResult
  public func hide(rowId: String, in s: AgentsSnapshot, nowMs: Double) -> Bool {
    guard let a = s.agents.first(where: { $0.id == rowId }) else { return false }
    let k = WidgetHiddenAgents.key(a)
    lastSeen[k] = nowMs
    return change { $0.agents.insert(k) }
  }

  /// „Hide” na kropce grupy: ukrywa agentów tej grupy widocznych w migawce `s` w chwili kliknięcia (nie samą grupę).
  /// false = grupa bez żywych agentów albo wszyscy już ukryci.
  @discardableResult
  public func hide(group id: String, in s: AgentsSnapshot, nowMs: Double) -> Bool {
    let keys = Set(WidgetHiddenAgents.members(group: id, in: s).map(WidgetHiddenAgents.key))
    guard !keys.isEmpty else { return false }
    for k in keys { lastSeen[k] = nowMs }
    return change { v in
      v.agents.formUnion(keys)
      v.together[id, default: []].formUnion(keys)
    }
  }

  /// „Show”: wiersz wraca na swoje miejsce (ukryty razem z grupą — wraca cały zbiór z tamtego kliknięcia).
  @discardableResult
  public func show(rowId: String, in s: AgentsSnapshot) -> Bool {
    let g = value.group(of: rowId, in: s)
    let k = s.agents.first { $0.id == rowId }.map(WidgetHiddenAgents.key)
    return change { v in
      if let k { v.agents.remove(k) }
      if let g, let batch = v.together.removeValue(forKey: g) { v.agents.subtract(batch) }
    }
  }

  /// Sesja ukryta („Hide” na niej albo na jej kropce-grupie).
  public func isHidden(session sid: String) -> Bool { value.agents.contains("s:\(sid)") }

  /// „Show” jednej sesji (polecenie `session.hidden=off` z tej sesji): wraca tylko ona, nie cały zbiór ukryty razem
  /// z nią. false = sesja nie była ukryta.
  @discardableResult
  public func show(session sid: String) -> Bool {
    let k = "s:\(sid)"
    return change { v in
      v.agents.remove(k)
      for g in Array(v.together.keys) {
        v.together[g]?.remove(k)
        if v.together[g]?.isEmpty == true { v.together[g] = nil }
      }
    }
  }

  /// Wszystkie ukryte wracają (`list.show-hidden`). false = nikt nie był ukryty.
  @discardableResult
  public func showAll() -> Bool { change { $0 = WidgetHiddenAgents() } }

  /// Migawka z usługi: koniec ukrycia sesji, która się skończyła; klucz wiersza przechodzi na sesję, gdy ta się
  /// pojawi; zapis sprzed ukrywania po kluczach przelicza się na agentów. true = zbiór się zmienił.
  @discardableResult
  public func observe(_ s: AgentsSnapshot, nowMs: Double) -> Bool {
    guard !value.isEmpty else { return false }
    var next = value
    if !next.legacyGroups.isEmpty {
      for g in next.legacyGroups {
        let keys = Set(WidgetHiddenAgents.members(group: g, in: s).map(WidgetHiddenAgents.key))
        next.agents.formUnion(keys)
        if !keys.isEmpty { next.together[g, default: []].formUnion(keys) }
        for k in keys { lastSeen[k] = nowMs }
      }
      next.legacyGroups = []
    }
    // Wiersz ukryty bez sesji (`r:<id>`), który dostał sesję: ukrycie idzie za sesją, nie za wierszem.
    for k in next.agents where k.hasPrefix("r:") {
      guard let a = s.agents.first(where: { $0.id == String(k.dropFirst(2)) }), let sid = a.sessionId else { continue }
      let moved = "s:\(sid)"
      next.agents.remove(k)
      next.agents.insert(moved)
      for g in next.together.keys where next.together[g]?.remove(k) != nil { next.together[g]?.insert(moved) }
      lastSeen[moved] = nowMs
    }
    let rows = Dictionary(s.agents.map { (WidgetHiddenAgents.key($0), $0) }, uniquingKeysWith: { a, b in a.isLive ? a : b })
    for k in next.agents {
      if let a = rows[k] {
        if a.closed { next.agents.remove(k) } else { lastSeen[k] = nowMs }
      } else if nowMs - (lastSeen[k] ?? nowMs) > Self.graceMs {
        next.agents.remove(k)
      }
    }
    for g in Array(next.together.keys) {
      let left = next.together[g]!.intersection(next.agents)
      next.together[g] = left.isEmpty ? nil : left
    }
    return change { $0 = next }
  }

  @discardableResult
  private func change(_ f: (inout WidgetHiddenAgents) -> Void) -> Bool {
    var next = value
    f(&next)
    guard next != value else { return false }
    value = next
    for k in Array(lastSeen.keys) where !next.agents.contains(k) { lastSeen[k] = nil }
    write()
    return true
  }

  /// Zapis atomowy, plik 0600, katalog 0700 (jak plik ustawień widgetu).
  private func write() {
    guard let path, let data = try? JSONEncoder().encode(value) else { return }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(atPath: url.deletingLastPathComponent().path,
                                             withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? data.write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
  }
}
