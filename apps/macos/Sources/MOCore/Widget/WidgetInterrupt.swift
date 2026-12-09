// Kto może przerwać (R2, D6): rozwinięcie widgetu z kartą po alarmie wolno tylko agentowi
// z WŁĄCZONYM DZWONKIEM albo workflowowi, i tylko po turze ≥ 60 s (próg uwagi demona: `quiet` alarmu, UX1 P4).
// Bez warunku „wygaszacza” (bezczynności właściciela). Dźwięk i banery liczy demon (ta sama reguła po jego stronie);
// widget decyduje wyłącznie o rozwinięciu. Stary demon bez `mine` → jak w UX1: każdy nie-cichy alarm rozwija.
//
// Workflow: alarm przychodzi zwykle PO końcu przebiegu, gdy wiersz nie niesie już biegnącego `workflows[]`, więc
// widget pamięta agentów, którzy niedawno prowadzili workflow (`WidgetWorkflowMemory`, 10 min).
import Foundation

/// Agenci, którzy niedawno prowadzili workflow (czas monotoniczny ms wołającego).
public struct WidgetWorkflowMemory: Equatable, Sendable {
  public static let keepMs = 10 * 60_000
  public private(set) var lastSeen: [String: Int] = [:]

  public init() {}

  public mutating func observe(_ m: WidgetModel, nowMs: Int) {
    // Tylko BIEGNĄCY przebieg: od WIDGET-FAZY wiersz niesie też najnowszy zakończony (`outcome`), który demon trzyma
    // bez końca; liczony tu odświeżałby pamięć w każdej migawce i agent bez dzwonka przerywałby zawsze (D6).
    for (id, a) in m.rows where a.workflow?.isRunning == true { lastSeen[id] = nowMs }
    if let f = m.focus, f.workflow?.isRunning == true { lastSeen[f.agentId] = nowMs }
    lastSeen = lastSeen.filter { nowMs - $0.value <= WidgetWorkflowMemory.keepMs }
  }

  public func contains(_ id: String) -> Bool { lastSeen[id] != nil }
}

public enum WidgetInterrupt {
  /// Alarmy (już po progu uwagi — `newLoudAlarms`), które wolno rozwinąć w widgecie.
  public static func filter(_ loud: [WidgetAlarmItem], model m: WidgetModel, workflows: WidgetWorkflowMemory,
                            pins over: [String: WidgetPin] = [:], follow: WidgetFollowState? = nil) -> [WidgetAlarmItem] {
    guard let mn = m.mine else { return loud }
    // FOLLOW (§2.1, §9 odp. 1 → B): przerywa tylko to, co śledzisz — agent wprost albo przez grupę (także zmiana
    // kliknięta, zanim demon ją potwierdził) — i alarm superagenta. Workflow agenta nieśledzonego zmienia tylko kolor.
    if let f = follow ?? m.follow {
      return loud.filter { a in
        let row = m.rows[a.agentId]
        return a.source == "superagent" || f.contains(a.agentId)
          || (row?.followedVia.map { f.contains($0) } ?? false)
          || f.items.contains { $0.agents.contains(a.agentId) }
      }
    }
    // R3: dzwonek skupienia (`autoBell`) i alarm superagenta (`source`) przerywają jak dzwonek; D6 bez zmian.
    let auto = Set(mn.autoBell)
    return loud.filter {
      (over[$0.agentId] ?? mn.pin($0.agentId)).bell || auto.contains($0.agentId) || $0.source == "superagent"
        || workflows.contains($0.agentId)
    }
  }
}
