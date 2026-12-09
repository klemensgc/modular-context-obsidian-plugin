// Lewe skrzydło w rundzie 3 (S2, wariant A; kontrakt §1, §9.2): kilka rzeczy chce naraz
// zająć lewą stronę wcięcia. Priorytet, od najsilniejszego:
//   1. koniec ważnego workflowu do obejrzenia (znak końca: mały pierścień z liczbą faz),
//   2. skupienie (1–3 linie tabów),
//   3. biegnący workflow (linia z fazami),
//   4. przypięty agent (motyw R2 + małe kropki pozostałych przypiętych, D5).
// Zwycięzca w pełnym rozmiarze przy wcięciu; przegrani jako małe kropki 4 pt na ZEWNĘTRZNYM (lewym) końcu skrzydła,
// najwyżej 3, w kolorze swojego stanu; obejrzany koniec = nieruchoma kropka zielona (porażka: czerwona) w strefie
// przegranych, najniższy priorytet. Klik w kropkę przegranego = jego cel (koniec → karta S3, tab → `/api/focus-tab`,
// agent → `/api/focus`). Czysta funkcja (testy na wszystkich kombinacjach).
//
// NAZWA = ROLA: „Left” w `WidgetLeftWing`, `WidgetLeftKind`, `WidgetLeftTarget` i
// `WidgetLeftWingResult` znaczy „strona śledzonych”, nie fizyczną lewą stronę. Fizyczną stronę wybiera
// `WidgetSides` (domyślnie „Dots · Following”: ta strona stoi PO PRAWEJ wcięcia, a `WidgetFollowWing.mirrored`
// odwraca kolejność, więc zwycięzca jest przy kamerze, a przegrani na zewnętrznym, prawym końcu). Zmiana nazw
// typów dotknęłaby ok. 30 plików i uprzęży, więc zostaje ten komentarz.
import CoreGraphics
import Foundation

/// Kto zajmuje lewe skrzydło (te same nazwy co `WidgetLeftOccupant` mostka W1 ↔ W2).
public enum WidgetLeftKind: String, Equatable, Sendable, CaseIterable { case workflowEnd, focus, workflow, pinned, empty }

/// Cel kliknięcia w element lewego skrzydła.
public enum WidgetLeftTarget: Equatable, Sendable {
  case workflowEnd(String)
  case tab(String)
  case agent(String)
  /// FOLLOW: grupa śledzona (`tab:…`, `proj:…`) → `POST /api/focus-group`.
  case group(String)
}

/// Złożone lewe skrzydło.
public struct WidgetLeftWingResult: Equatable, Sendable {
  public var kind: WidgetLeftKind
  /// Od lewej (zewnętrzny koniec: kropki przegranych) do wcięcia (zwycięzca).
  public var items: [WidgetBandItem]

  public init(kind: WidgetLeftKind, items: [WidgetBandItem]) {
    self.kind = kind
    self.items = items
  }

  /// Kropki przegranych (w kolejności rysowania).
  public var losers: [WidgetBandItem] { items.filter { if case .loser = $0 { return true }; return false } }
}

public enum WidgetLeftWing {
  public static let maxLosers = 3

  /// Wiersz z biegnącym workflowem do lewego skrzydła: najpierw przypięci, potem kolejność `mine.visible`.
  public static func runningWorkflowRow(_ m: WidgetModel, hidden: Set<String> = []) -> WidgetAgent? {
    guard let mn = m.mine else { return nil }
    let order = m.pinnedIds + mn.visible.filter { !m.pinnedIds.contains($0) }
    return order.compactMap { m.rows[$0] }.first {
      guard let w = $0.workflow, w.isRunning else { return false }
      return w.id.map { !hidden.contains($0) } ?? true
    }
  }

  /// Składa lewe skrzydło.
  /// - Parameters:
  ///   - pinnedItems: lewe skrzydło R2 (`WidgetList.leftWing`: motyw przypiętego + małe kropki); `.sleeping` = nikt
  ///     przypięty.
  ///   - focus: widoczny stan skupienia (z nadpisaniami optymistycznymi); nil/pusty = brak skupienia.
  ///   - petActive: pet Glauki (W2) działa — śpiąca mini-Glauka znika z lewego skrzydła.
  public static func compose(model m: WidgetModel, pinnedItems: [WidgetBandItem], focus: WidgetFocusModeState?,
                             pulse: WidgetWingPulse = WidgetWingPulse(), petActive: Bool = false,
                             autoRings: Set<String> = [],
                             hidden: WidgetHiddenWorkflows = WidgetHiddenWorkflows()) -> WidgetLeftWingResult {
    let ends = hidden.visible(m.workflowEnds ?? [])
    let unseen = ends.filter { !$0.seen }
    let seen = ends.filter(\.seen)

    // Kandydaci w kolejności priorytetu.
    var winner: (WidgetLeftKind, [WidgetBandItem])?
    var losers: [WidgetBandItem] = []

    func consider(_ kind: WidgetLeftKind, _ items: [WidgetBandItem], loser: [WidgetBandItem]) {
      if winner == nil { winner = (kind, items) } else { losers += loser }
    }

    if let e = unseen.first {
      consider(.workflowEnd, [.endMark(id: e.id, hue: e.hue, label: e.bandLabel, seen: false)], loser: [])
      // Pozostałe nieobejrzane końce: zawsze przegrani (zwycięzcą jest najnowszy).
      losers += unseen.dropFirst().map { .loser(hue: $0.hue, target: .workflowEnd($0.id)) }
    }
    if let f = focus, f.isActive {
      let lines = WidgetFocusLines.make(f, autoRings: autoRings)
      consider(.focus, [.focusLines(lines)], loser: lines.map { .loser(hue: $0.hue, target: .tab($0.tabId)) })
    }
    if let row = runningWorkflowRow(m, hidden: hidden.runs), let wf = row.workflow {
      let p: WingProgress
      if let f = m.focus, f.agentId == row.id {
        p = WidgetViewState.wingProgress(f, seq: pulse.seq, pulse: pulse)
      } else {
        let st = WingWorkflowStyle.selected.progress(wf, tasks: .unmeasured)
        p = WingProgress(label: st.label, fraction: st.fraction, source: .workflow)
      }
      consider(.workflow, [.motif(.progress(p))], loser: [.loser(hue: .cu, target: .agent(row.id))])
    }
    let pinnedReal = pinnedItems.filter { if case .motif(.sleeping) = $0 { return false }; return true }
    if !pinnedReal.isEmpty, let f = m.focus {
      // Przypięty jako przegrany: kropka w kolorze stanu najpilniejszego przypiętego.
      let hue = m.rows[f.agentId].map { WidgetList.state($0).hue } ?? .dim
      consider(.pinned, pinnedReal, loser: [.loser(hue: hue, target: .agent(f.agentId))])
    }
    // WIDGET-R4: obejrzany koniec = ten sam znak „✓ x/x” (nie mała kropka); tylko najnowszy, starsze już obejrzane.
    losers += seen.prefix(1).map { .endMark(id: $0.id, hue: $0.hue, label: $0.bandLabel, seen: true) }
    let shownLosers = Array(losers.prefix(maxLosers))

    guard let (kind, items) = winner else {
      // Bez zwycięzcy: śpiąca Glauka R2 (chyba że działa pet W2) i ewentualnie obejrzane końce.
      let sleeping = petActive ? [] : pinnedItems.filter { if case .motif(.sleeping) = $0 { return true }; return false }
      return WidgetLeftWingResult(kind: .empty, items: shownLosers.reversed() + sleeping)
    }
    return WidgetLeftWingResult(kind: kind, items: shownLosers.reversed() + items)
  }
}
