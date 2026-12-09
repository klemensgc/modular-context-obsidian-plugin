// Skupienie (R3 S1, kontrakt R3 §3.3, §4.1, §9.2): 1–3 taby pluginu przeniesione na
// lewą stronę wcięcia. Stan trzyma demon (`focusMode` w `GET /api/agents?monitor=1`, trwały aż do zdjęcia); widget
// tylko czyta, rysuje i zmienia go przez `POST /api/focus-mode {tabId, on}`.
//
// Tu (czysta logika, testy bez AppKit):
//   · dekoder `focusMode` (pobłażliwy: zły kształt = brak pola, zły wpis = pominięty; brak klucza = stary demon albo
//     funkcja wyłączona → widget bez gestu skupienia i bez menu prawego kliku);
//   · gest: wciśnięcie na kropce taba po prawej (albo linii po lewej), ruch ≥ 6 pt = przeciąganie, < 6 pt = klik (D4);
//     upuszczenie na lewo od lewej krawędzi wcięcia = skupienie, na prawo od prawej krawędzi = zdjęcie, nad wcięciem =
//     anulowanie;
//   · nadpisania optymistyczne (jak `pinOverrides`): zmiana widoczna od razu, demon potwierdza w ≤ 4 s, inaczej
//     cofnięcie i jedna szara linia;
//   · linie lewego skrzydła: tab z biegnącym workflowem = liczba faz („2/4”) + linia + kropka taba, bez workflowu =
//     SAMA kropka w kolorze stanu taba.
import CoreGraphics
import Foundation

/// Biegnący workflow taba w skupieniu (`focusMode.tabs[].workflow`).
public struct WidgetFocusWorkflow: Equatable, Sendable {
  public var id: String
  public var name: String
  /// Bieżąca faza (1-based) i liczba faz.
  public var phase: Int
  public var phases: Int
  public var fraction: Double

  public init(id: String, name: String = "", phase: Int, phases: Int, fraction: Double) {
    self.id = id
    self.name = name
    self.phase = phase
    self.phases = phases
    self.fraction = fraction
  }

  /// „2/4”; nil bez faz.
  public var label: String? { phases > 0 ? "\(max(0, min(phase, phases)))/\(phases)" : nil }
}

/// Tab w skupieniu (`FocusModeTab` kontraktu).
public struct WidgetFocusModeTab: Equatable, Sendable {
  public var tabId: String
  public var name: String
  /// Chwila włączenia (ms demona); najstarszy pierwszy.
  public var at: Double
  public var present: Bool
  public var state: WidgetTabState
  public var urgentId: String?
  public var agents: [String]
  public var workflow: WidgetFocusWorkflow?

  public init(tabId: String, name: String = "", at: Double = 0, present: Bool = true, state: WidgetTabState = .idle,
              urgentId: String? = nil, agents: [String] = [], workflow: WidgetFocusWorkflow? = nil) {
    self.tabId = tabId
    self.name = name
    self.at = at
    self.present = present
    self.state = state
    self.urgentId = urgentId
    self.agents = agents
    self.workflow = workflow
  }
}

/// `focusMode` z demona.
public struct WidgetFocusModeState: Equatable, Sendable {
  public static let defaultMax = 3
  public var max: Int
  /// Kolejność włączenia (najstarszy pierwszy).
  public var tabs: [WidgetFocusModeTab]

  public init(max: Int = WidgetFocusModeState.defaultMax, tabs: [WidgetFocusModeTab] = []) {
    self.max = max
    self.tabs = tabs
  }

  public var isActive: Bool { !tabs.isEmpty }
  public func contains(_ tabId: String) -> Bool { tabs.contains { $0.tabId == tabId } }
  public var tabIds: [String] { tabs.map(\.tabId) }
}

extension AgentsSnapshot {
  /// `focusMode`; nil = brak klucza albo zły kształt (stary demon).
  static func decodeFocusMode(_ r: JSONFields) -> WidgetFocusModeState? {
    guard let f = try? r.optObject("focusMode") else { return nil }
    var out = WidgetFocusModeState(max: Swift.max(1, (try? f.optInt("max")) ?? WidgetFocusModeState.defaultMax))
    for t in lenientObjects(f, "tabs") {
      guard let id = try? t.optString("tabId"), !id.isEmpty else { continue }
      var wf: WidgetFocusWorkflow?
      if let w = try? t.optObject("workflow"), let wid = try? w.optString("id"),
         let phases = try? w.optInt("phases") {
        wf = WidgetFocusWorkflow(id: wid, name: (try? w.optString("name")) ?? "",
                                 phase: Swift.max(0, (try? w.optInt("phase")) ?? 0), phases: Swift.max(0, phases),
                                 fraction: Swift.min(1, Swift.max(0, (try? w.optDouble("fraction")) ?? 0)))
      }
      out.tabs.append(WidgetFocusModeTab(
        tabId: id, name: (try? t.optString("name")) ?? "", at: (try? t.optDouble("at")) ?? 0,
        present: (try? t.optBool("present")) ?? true,
        state: ((try? t.optString("state")) ?? nil).flatMap(WidgetTabState.init(rawValue:)) ?? .idle,
        urgentId: (try? t.optString("urgentId")) ?? nil, agents: ((try? t.optStrings("agents")) ?? nil) ?? [],
        workflow: wf))
    }
    return out
  }
}

// MARK: - gest

/// Skąd zaczęło się przeciąganie: strona kropek (`right`, R3) albo strona śledzonych (`left`, R3). FOLLOW §5.1: nazwy
/// zostają, ale znaczą STRONY LOGICZNE — przy „Dots · Following” kropki leżą fizycznie po lewej (`followSide` w
/// `release`).
public enum WidgetDragSource: String, Equatable, Sendable {
  case right, left
  public static let dots = WidgetDragSource.right
  public static let follow = WidgetDragSource.left
}

/// Wynik puszczenia przycisku.
public enum WidgetGestureOutcome: Equatable, Sendable {
  /// Ruch < progu: zwykły klik (D4: `/api/focus-tab`).
  case click(String)
  case focus(String)
  case unfocus(String)
  case cancel
}

/// Przeciąganie kropki taba (wartość; trzyma ją kontroler między mouseDown, mouseDragged i mouseUp).
public struct WidgetTabDrag: Equatable, Sendable {
  /// Próg ruchu (pt), od którego wciśnięcie jest przeciąganiem.
  public static let threshold: CGFloat = 6

  public var tabId: String
  public var source: WidgetDragSource
  public var start: CGPoint
  public var current: CGPoint
  /// Ruch przekroczył próg (od tej chwili duch kropki idzie za kursorem, a klik już nie zajdzie).
  public private(set) var active = false

  public init(tabId: String, source: WidgetDragSource, start: CGPoint) {
    self.tabId = tabId
    self.source = source
    self.start = start
    self.current = start
  }

  /// Ruch kursora; zwraca true, gdy właśnie przekroczył próg.
  @discardableResult
  public mutating func move(to p: CGPoint) -> Bool {
    current = p
    guard !active else { return false }
    if hypot(p.x - start.x, p.y - start.y) >= WidgetTabDrag.threshold {
      active = true
      return true
    }
    return false
  }

  /// Strefa upuszczenia pod punktem (x ekranu): lewo od wcięcia, prawo od wcięcia albo nad wcięciem.
  public enum Zone: String, Equatable, Sendable { case left, right, notch }

  public static func zone(x: CGFloat, notch: CGRect) -> Zone {
    if x < notch.minX { return .left }
    if x > notch.maxX { return .right }
    return .notch
  }

  /// Puszczenie w punkcie `p`. `followSide` = fizyczna strona śledzonych (FOLLOW §5.1: strefy z `sides`, nie z
  /// „lewo/prawo”): puszczenie po stronie śledzonych = follow, po stronie kropek = unfollow, nad wcięciem = anulowanie.
  public mutating func release(at p: CGPoint, notch: CGRect, followSide: Zone = .left) -> WidgetGestureOutcome {
    move(to: p)
    guard active else { return .click(tabId) }
    let zone = WidgetTabDrag.zone(x: p.x, notch: notch)
    guard zone != .notch else { return .cancel }
    switch source {
    case .right: return zone == followSide ? .focus(tabId) : .cancel
    case .left: return zone != followSide ? .unfocus(tabId) : .cancel
    }
  }
}

// MARK: - nadpisania optymistyczne

/// Zmiana skupienia kliknięta, zanim demon ją potwierdzi.
public struct WidgetFocusOverride: Equatable, Sendable {
  public var on: Bool
  /// Chwila kliknięcia (zegar monotoniczny wołającego, ms).
  public var atMs: Int
  /// Nazwa i stan taba z chwili kliknięcia (linia po lewej, zanim demon ją policzy).
  public var name: String
  public var state: WidgetTabState

  public init(on: Bool, atMs: Int, name: String = "", state: WidgetTabState = .idle) {
    self.on = on
    self.atMs = atMs
    self.name = name
    self.state = state
  }
}

public struct WidgetFocusOverrides: Equatable, Sendable {
  /// Tyle czeka nadpisanie na potwierdzenie demona.
  public static let timeoutMs = 4_000
  public static let failedText = WidgetFollowCopy.failedText
  public static let goneText = "Tab is gone."

  public private(set) var entries: [String: WidgetFocusOverride] = [:]
  /// Kolejność kliknięć (do zastępowania najstarszego przy 4. tabie).
  private var order: [String] = []

  public init() {}

  public var isEmpty: Bool { entries.isEmpty }

  public mutating func set(_ tabId: String, _ o: WidgetFocusOverride) {
    entries[tabId] = o
    order.removeAll { $0 == tabId }
    order.append(tabId)
  }

  public mutating func remove(_ tabId: String) {
    entries[tabId] = nil
    order.removeAll { $0 == tabId }
  }

  /// Stan widoczny: stan demona z nadpisaniami (nowe na końcu, ponad limit odpada najstarszy). `daemonNow` daje `at`
  /// nowym wpisom; `tabs` = taby demona (nazwa, stan, obecność).
  public func apply(to s: WidgetFocusModeState?, tabs: [WidgetTab]?, daemonNow: Double?) -> WidgetFocusModeState? {
    guard var out = s else { return nil }
    guard !entries.isEmpty else { return out }
    for id in order {
      guard let o = entries[id] else { continue }
      if o.on {
        guard !out.contains(id) else { continue }
        let t = tabs?.first { $0.id == id }
        out.tabs.append(WidgetFocusModeTab(tabId: id, name: t?.name ?? o.name, at: daemonNow ?? 0, present: t != nil,
                                           state: t?.state ?? o.state))
        while out.tabs.count > out.max { out.tabs.removeFirst() }
      } else {
        out.tabs.removeAll { $0.tabId == id }
      }
    }
    return out
  }

  /// Zdejmuje nadpisania, które demon już potwierdził; zwraca ich identyfikatory.
  @discardableResult
  public mutating func settle(with s: WidgetFocusModeState?) -> [String] {
    guard let s else { return [] }
    let done = entries.filter { $0.value.on == s.contains($0.key) }.map(\.key)
    for id in done { remove(id) }
    return done.sorted()
  }

  /// Nadpisania bez potwierdzenia po `timeoutMs` (do cofnięcia z szarą linią).
  public func expired(nowMs: Int) -> [String] {
    entries.filter { nowMs - $0.value.atMs >= WidgetFocusOverrides.timeoutMs }.map(\.key).sorted()
  }

  /// Najbliższy termin wygaśnięcia (ms), nil = brak nadpisań.
  public var nextDeadline: Int? { entries.values.map { $0.atMs + WidgetFocusOverrides.timeoutMs }.min() }
}

// MARK: - linie lewego skrzydła

/// Jedna linia skupienia w lewym skrzydle (od zewnątrz do wcięcia: liczba faz, linia, kropka taba).
public struct WidgetFocusLine: Equatable, Sendable {
  public var tabId: String
  public var name: String
  public var hue: WidgetHue
  /// „2/4” przy biegnącym workflowie; nil = bez liczby i bez linii (sama kropka).
  public var label: String?
  /// Wypełnienie linii; nil = bez linii.
  public var fraction: Double?
  /// Tab z czekającym agentem oddycha (jak kropka taba po prawej).
  public var breathes: Bool
  /// Tab nieobecny (zamknięty w Obsidianie): kropka przygaszona.
  public var dimmed: Bool
  /// Superagent prowadzi agenta tego taba (W2: niebieska obwódka); ustawia kontroler z mostka.
  public var autoRing: Bool

  public init(tabId: String, name: String = "", hue: WidgetHue, label: String? = nil, fraction: Double? = nil,
              breathes: Bool = false, dimmed: Bool = false, autoRing: Bool = false) {
    self.tabId = tabId
    self.name = name
    self.hue = hue
    self.label = label
    self.fraction = fraction
    self.breathes = breathes
    self.dimmed = dimmed
    self.autoRing = autoRing
  }

  public var hasLine: Bool { fraction != nil }
}

/// Wymiary linii skupienia (pt).
public enum WidgetFocusLayout {
  /// Linia przy jednym tabie (dłuższa, „superfocus”) i przy 2–3 tabach.
  public static let lineSingle: CGFloat = 36
  public static let lineStacked: CGFloat = 30
  /// Liczba mono: 11 pt przy jednym tabie, 9 pt przy 2–3 (trzy wiersze mieszczą się w pasie 38 pt).
  public static let labelSingle: CGFloat = 11
  public static let labelStacked: CGFloat = 9
  public static let gap: CGFloat = 5
  /// Kropka taba po lewej (z obwódką „przeniesiona”).
  public static let dot: CGFloat = 7
  /// Odstęp pionowy między wierszami przy 2–3 tabach.
  public static let rowGap: CGFloat = 3

  public static func labelSize(rows: Int) -> CGFloat { rows <= 1 ? labelSingle : labelStacked }
  public static func lineWidth(rows: Int) -> CGFloat { rows <= 1 ? lineSingle : lineStacked }

  /// Szerokość jednego wiersza.
  public static func width(_ l: WidgetFocusLine, rows: Int) -> CGFloat {
    guard l.hasLine else { return dot }
    var w = lineWidth(rows: rows) + gap + dot
    if let s = l.label { w += (CGFloat(s.count) * WingLayout.monoAdvance * labelSize(rows: rows)).rounded(.up) + gap }
    return w
  }

  /// Szerokość bloku (najszerszy wiersz; wiersze wyrównane do wcięcia).
  public static func width(_ lines: [WidgetFocusLine]) -> CGFloat {
    lines.map { width($0, rows: lines.count) }.max() ?? 0
  }
}

public enum WidgetFocusLines {
  /// Linie z (widocznego) stanu skupienia, w kolejności włączenia (najstarszy na górze).
  public static func make(_ s: WidgetFocusModeState, autoRings: Set<String> = []) -> [WidgetFocusLine] {
    s.tabs.map { t in
      let hue: WidgetHue = t.present ? t.state.hue : .dim
      if let wf = t.workflow, let label = wf.label {
        return WidgetFocusLine(tabId: t.tabId, name: t.name, hue: hue, label: label, fraction: wf.fraction,
                               breathes: t.state == .needs, dimmed: !t.present, autoRing: autoRings.contains(t.tabId))
      }
      return WidgetFocusLine(tabId: t.tabId, name: t.name, hue: hue, breathes: t.state == .needs && t.present,
                             dimmed: !t.present || t.state == .idle, autoRing: autoRings.contains(t.tabId))
    }
  }

  /// Tytuł pozycji menu prawego kliku na kropce taba (FOLLOW §2.5: jedno słowo wszędzie, także przy starym demonie).
  public static func menuTitle(tabId: String, focus: WidgetFocusModeState?) -> String? {
    guard let focus else { return nil }
    return focus.contains(tabId) ? WidgetFollowCopy.unfollow : WidgetFollowCopy.follow
  }
}
