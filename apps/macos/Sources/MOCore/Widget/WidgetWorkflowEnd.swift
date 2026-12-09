// Koniec ważnego workflowu (R3 S3, kontrakt R3 §3.4, §9.2): księgę końców liczy demon (`workflowEnds`,
// najnowszy pierwszy; „ważny” = przebieg ≥ 60 s sesji z `mine`; „obejrzane” liczy WYŁĄCZNIE demon z sześciu dróg).
// Kierunek A (WP-MINIMAL-A §4.7, §6.2): nowy nieobejrzany wpis → linia samoczynna na 4 s („Wave 12 · Finished 14:33 ·
// 4/4 phases · 11/11 agents”, porażka czerwona), bez OK i bez Open; w pasie zostaje znak końca (WIDGET-R4: zielony
// ptaszek „✓ 3/3”, porażka czerwony krzyżyk „✕ 2/3”) do wejścia w terminal. Upływ linii niczego nie wysyła; ukończony i nieobejrzany po 10 min potwierdza się sam
// (`via: "ok"`), porażka nigdy.
import CoreGraphics
import Foundation

public enum WidgetWorkflowEndVia: String, Equatable, Sendable { case focus, open, ok, ack, panel, prompt }

/// Wpis `workflowEnds[]`.
public struct WidgetWorkflowEnd: Equatable, Sendable {
  public var id: String
  public var rowId: String
  public var sessionId: String
  public var tabId: String?
  public var name: String
  public var outcome: WidgetWorkflowOutcome
  public var startedAt: Double
  public var endedAt: Double
  public var phasesDone: Int
  public var phasesTotal: Int
  public var agentsDone: Int
  public var agentsTotal: Int
  public var seenAt: Double?
  public var seenVia: WidgetWorkflowEndVia?

  public init(id: String, rowId: String, sessionId: String = "", tabId: String? = nil, name: String = "",
              outcome: WidgetWorkflowOutcome = .completed, startedAt: Double = 0, endedAt: Double = 0,
              phasesDone: Int = 0, phasesTotal: Int = 0, agentsDone: Int = 0, agentsTotal: Int = 0,
              seenAt: Double? = nil, seenVia: WidgetWorkflowEndVia? = nil) {
    self.id = id
    self.rowId = rowId
    self.sessionId = sessionId
    self.tabId = tabId
    self.name = name
    self.outcome = outcome
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.phasesDone = phasesDone
    self.phasesTotal = phasesTotal
    self.agentsDone = agentsDone
    self.agentsTotal = agentsTotal
    self.seenAt = seenAt
    self.seenVia = seenVia
  }

  public var failed: Bool { outcome != .completed }
  public var seen: Bool { seenAt != nil }
  public var hue: WidgetHue { failed ? .red : .green }

  /// Pierścień: ukończony pełny; porażka urwana na domkniętych fazach (bez faz: na agentach).
  public var ringFraction: Double {
    guard failed else { return 1 }
    if phasesTotal > 0 { return min(1, max(0, Double(phasesDone) / Double(phasesTotal))) }
    return agentsTotal > 0 ? min(1, max(0, Double(agentsDone) / Double(agentsTotal))) : 0
  }

  /// Liczba przy znaku końca w pasie (WIDGET-R4: gotowy workflow = zielony ptaszek z „x/x”):
  /// domknięte fazy z wszystkich („3/3”; porażka: „2/3” — tyle faz się domknęło), bez faz agenci,
  /// bez obu nic (sam glif).
  public var bandLabel: String? {
    if phasesTotal > 0 { return "\(min(phasesDone, phasesTotal))/\(phasesTotal)" }
    if agentsTotal > 0 { return "\(min(agentsDone, agentsTotal))/\(agentsTotal)" }
    return nil
  }
}

extension AgentsSnapshot {
  /// `workflowEnds`; nil = brak klucza (stary demon). Wpis bez `id`/`rowId`/znanego `outcome` pominięty.
  static func decodeWorkflowEnds(_ r: JSONFields) -> [WidgetWorkflowEnd]? {
    guard r.raw("workflowEnds") is [Any] else { return nil }
    return lenientObjects(r, "workflowEnds").compactMap { e in
      guard let id = try? e.optString("id"), !id.isEmpty, let row = try? e.optString("rowId"), !row.isEmpty,
            let oc = ((try? e.optString("outcome")) ?? nil).flatMap(WidgetWorkflowOutcome.init(rawValue:)) else { return nil }
      let ph = (try? e.optObject("phases")) ?? nil
      let ag = (try? e.optObject("agents")) ?? nil
      func n(_ o: JSONFields?, _ k: String) -> Int { Swift.max(0, ((try? o?.optInt(k)) ?? nil) ?? 0) }
      return WidgetWorkflowEnd(
        id: id, rowId: row, sessionId: ((try? e.optString("sessionId")) ?? nil) ?? "", tabId: (try? e.optString("tabId")) ?? nil,
        name: ((try? e.optString("name")) ?? nil) ?? "", outcome: oc,
        startedAt: ((try? e.optDouble("startedAt")) ?? nil) ?? 0, endedAt: ((try? e.optDouble("endedAt")) ?? nil) ?? 0,
        phasesDone: n(ph, "done"), phasesTotal: n(ph, "total"), agentsDone: n(ag, "done"), agentsTotal: n(ag, "total"),
        seenAt: (try? e.optDouble("seenAt")) ?? nil,
        seenVia: ((try? e.optString("seenVia")) ?? nil).flatMap(WidgetWorkflowEndVia.init(rawValue:)))
    }
  }
}

public enum WidgetWorkflowEnds {
  /// Znak końca w pasie (WIDGET-R4): glif (ptaszek / krzyżyk) i liczba mono 12 pt — ta sama skala co licznik
  /// biegnącego workflowu w wierszu śledzonych (`WidgetFollowLayout.label`). Zastąpił pierścień 12 pt z R3.
  public static let glyph: CGFloat = 10
  public static let glyphGap: CGFloat = 4
  public static var labelSize: CGFloat { WidgetFollowLayout.label }

  /// Szerokość znaku końca: glif + odstęp + liczba (bez liczby sam glif).
  public static func markWidth(label: String?) -> CGFloat {
    guard let l = label, !l.isEmpty else { return glyph }
    return glyph + glyphGap + (CGFloat(l.count) * WingLayout.monoAdvance * labelSize).rounded(.up)
  }
  /// Ukończony, nieobejrzany koniec potwierdza się sam po tylu ms od końca (`via: "ok"`); porażka nigdy.
  public static let autoSeenMs: Double = 600_000

  static func clock(_ ms: Double, timeZone: TimeZone) -> String {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = timeZone
    let d = c.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: ms / 1000))
    let h = d.hour ?? 0, m = d.minute ?? 0
    return (h < 10 ? "0\(h)" : "\(h)") + ":" + (m < 10 ? "0\(m)" : "\(m)")
  }

  /// Zdanie linii: „Finished 14:33 · 4/4 phases · 11/11 agents” / „Failed 14:33 · 2/4 phases · 6/9 agents”.
  public static func sentence(_ e: WidgetWorkflowEnd, timeZone: TimeZone = .current) -> String {
    let at = clock(e.endedAt, timeZone: timeZone)
    var parts: [String]
    if e.failed {
      parts = ["Failed \(at)"]
      // WIDGET-R4: ta sama liczba co znak w pasie („✕ 2/3”) — domknięte fazy z wszystkich.
      if e.phasesTotal > 0 { parts.append("\(min(e.phasesDone, e.phasesTotal))/\(e.phasesTotal) phases") }
    } else {
      parts = ["Finished \(at)"]
      if e.phasesTotal > 0 { parts.append("\(e.phasesDone)/\(e.phasesTotal) phases") }
    }
    if e.agentsTotal > 0 { parts.append("\(e.agentsDone)/\(e.agentsTotal) agents") }
    return parts.joined(separator: " · ")
  }

  /// Koniec przerywa (linia samoczynna), chyba że alarm „done” tego wiersza jest cichy (tura < progu demona).
  public static func interrupts(_ e: WidgetWorkflowEnd, alarms: [WidgetAlarmItem]) -> Bool {
    !(alarms.last { $0.agentId == e.rowId && $0.kind == "done" }?.quiet ?? false)
  }

  /// Końce do automatycznego „obejrzane” (`via: "ok"`): ukończone, nieobejrzane, `daemonNow − endedAt ≥ 600 000`,
  /// jeszcze nie wysłane. Porażki nigdy.
  public static func autoSeen(_ ends: [WidgetWorkflowEnd]?, daemonNow: Double?, sent: Set<String>) -> [String] {
    guard let ends, let now = daemonNow else { return [] }
    return ends.filter { !$0.failed && !$0.seen && !sent.contains($0.id) && now - $0.endedAt >= autoSeenMs }.map(\.id)
  }
}

/// Które końce widget już pokazał linią (pierwsza migawka po starcie: wszystkie istniejące jako pokazane — bez kart
/// sprzed uruchomienia aplikacji, jak `WidgetModel.newAlarms`).
public struct WidgetWorkflowEndTracker: Equatable, Sendable {
  public private(set) var shown: Set<String> = []
  public private(set) var primed = false

  public init() {}

  /// Nowe nieobejrzane końce (najnowszy pierwszy), od teraz zapamiętane jako pokazane.
  public mutating func fresh(_ ends: [WidgetWorkflowEnd]?) -> [WidgetWorkflowEnd] {
    guard let ends else { return [] }
    defer { shown = shown.intersection(Set(ends.map(\.id))).union(ends.map(\.id)) }
    guard primed else {
      primed = true
      return []
    }
    return ends.filter { !$0.seen && !shown.contains($0.id) }
  }
}
