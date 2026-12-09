// Lease widza (K0-31, D3 v2 §3.6–3.7; WP2-08): logika bez AppKit dla `moduleONE/Board/ViewerLease.swift`. Każda
// powierzchnia ma stały `viewerId` (`mo-window-<16 hex>`, `mo-module-<16 hex>`, losowany raz, w UserDefaults); host
// wysyła `POST /api/viewer {viewerId, ready}` (z `X-MC-Dock: 1`; demon: `VIEWER_ID_RE`, lease 20 s) przy każdej zmianie
// wejść i co 8 s dla `ready:true`. Od `__mo` (WP1-F1, W11) strona przy hoście czyta `/api/agents?monitor=1`, więc
// widza prowadzi wyłącznie host — ukryte okno nie podtrzymuje go własnymi zapytaniami.
//   · Okno Maca: `ready` = otwarte, widoczne (`isVisible`), niezasłonięte (`occlusionState` ∋ `.visible`), ekran nie
//     zablokowany i nie uśpiony.
//   · Moduł: `ready` = właściciel transportu w `streaming` **i** tablica pokazana na module (nie Pulpit, nie
//     kalibracja) **i** dowód obrazu: dotyk w ostatnich 30 min albo „Widzę tablicę” po bieżącym podłączeniu (ważne
//     do odłączenia: `absent`/`detected` albo zmiana backendu kasuje potwierdzenie) — i ekran nie zablokowany ani
//     uśpiony. Bez dowodu `ready:false` (Stan i menu: „obraz niepotwierdzony”), bo w Compat `streaming` znaczy tylko
//     „jest `NSScreen` modułu” (krytyka W2).
//   · Zamknięcie powierzchni → `ready:false` od razu (`ViewerLeaseSchedule`: każda zmiana wysyłana natychmiast).
import Foundation

public enum ViewerLeaseRule {
  /// Odnowienie `ready:true` (lease demona: 20 s).
  public static let heartbeatMs: Double = 8_000
  /// Dowód obrazu z dotyku: raport HID w ostatnich 30 min (K0-31, D3 §3.6).
  public static let touchProofMs: Double = 30 * 60_000

  // MARK: identyfikator widza

  /// Klucz UserDefaults identyfikatora powierzchni.
  public static func storageKey(_ s: BoardSurface) -> String { "viewer.\(s.rawValue).id" }

  /// `mo-<powierzchnia>-<16 hex>` (26–27 znaków, w granicach `VIEWER_ID_RE` = `^[A-Za-z0-9_-]{16,128}$`).
  public static func viewerId(for s: BoardSurface, random: UInt64) -> String {
    let hex = String(random, radix: 16)
    return "mo-\(s.rawValue)-" + String(repeating: "0", count: max(0, 16 - hex.count)) + hex
  }

  /// Identyfikator tej powierzchni w postaci `viewerId(for:random:)` (bajt po bajcie, bez wyrażeń regularnych).
  public static func isValidViewerId(_ id: String, for s: BoardSurface) -> Bool {
    let prefix = Array("mo-\(s.rawValue)-".utf8), b = Array(id.utf8)
    guard b.count == prefix.count + 16, Array(b[0..<prefix.count]) == prefix else { return false }
    return b[prefix.count...].allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
  }

  /// Identyfikator z magazynu, a gdy go nie ma albo jest zepsuty — nowy, zapisany raz.
  public static func storedViewerId(_ s: BoardSurface, storage: FlagStorage, random: () -> UInt64) -> String {
    if let v = storage.object(forKey: storageKey(s)) as? String, isValidViewerId(v, for: s) { return v }
    let id = viewerId(for: s, random: random())
    storage.set(id, forKey: storageKey(s))
    return id
  }

  /// Ciało `POST /api/viewer`.
  public static func body(viewerId: String, ready: Bool) -> Data {
    (try? JSONSerialization.data(withJSONObject: ["viewerId": viewerId, "ready": ready], options: [.sortedKeys])) ?? Data()
  }

  // MARK: gotowość

  /// Dowód obrazu na module (K0-31).
  public static func imageProof(msSinceTouch: Double, confirmedSeen: Bool) -> Bool {
    confirmedSeen || (msSinceTouch >= 0 && msSinceTouch < touchProofMs)
  }

  public static func windowReady(_ w: WindowViewerInput, screen: ViewerScreenState) -> Bool {
    w.open && w.visible && w.occlusionVisible && screen.available
  }

  public static func moduleReady(_ m: ModuleViewerInput, screen: ViewerScreenState) -> Bool {
    m.owner != nil && m.state == .streaming && m.boardShown && screen.available
      && imageProof(msSinceTouch: m.msSinceTouch, confirmedSeen: m.confirmedSeen)
  }
}

/// Blokada i uśpienie ekranów (D3 §3.7: obie powierzchnie `ready:false`).
public struct ViewerScreenState: Equatable, Sendable {
  /// `com.apple.screenIsLocked` … `com.apple.screenIsUnlocked`.
  public var locked: Bool
  /// `NSWorkspace.screensDidSleep` … `screensDidWake`.
  public var asleep: Bool

  public init(locked: Bool = false, asleep: Bool = false) {
    self.locked = locked
    self.asleep = asleep
  }

  public var available: Bool { !locked && !asleep }
}

/// Wejścia okna tablicy na Macu.
public struct WindowViewerInput: Equatable, Sendable {
  /// Okno istnieje i nie jest w trakcie zamykania.
  public var open: Bool
  /// `NSWindow.isVisible` (fałsz po zminimalizowaniu i `orderOut`).
  public var visible: Bool
  /// `occlusionState.contains(.visible)` (fałsz po zasłonięciu, ukryciu aplikacji, na innym biurku).
  public var occlusionVisible: Bool

  public init(open: Bool, visible: Bool, occlusionVisible: Bool) {
    self.open = open
    self.visible = visible
    self.occlusionVisible = occlusionVisible
  }

  public static let closed = WindowViewerInput(open: false, visible: false, occlusionVisible: false)
}

/// Wejścia powierzchni modułu.
public struct ModuleViewerInput: Equatable, Sendable {
  /// Właściciel urządzenia (`CoordinatorSnapshot.phase == .active(k)`); nil = brak.
  public var owner: DisplayTransportKind?
  /// Stan łącza właściciela.
  public var state: DisplayLinkState
  /// Tablica stoi na module (Compat: panel widoczny; nie Pulpit, nie kalibracja; DirectUSB: WP2-20).
  public var boardShown: Bool
  /// ms od ostatniego raportu dotyku HID.
  public var msSinceTouch: Double
  /// „Widzę tablicę” po bieżącym podłączeniu (`ImageConfirmation`).
  public var confirmedSeen: Bool

  public init(owner: DisplayTransportKind?, state: DisplayLinkState, boardShown: Bool, msSinceTouch: Double,
              confirmedSeen: Bool) {
    self.owner = owner
    self.state = state
    self.boardShown = boardShown
    self.msSinceTouch = msSinceTouch
    self.confirmedSeen = confirmedSeen
  }
}

/// „Widzę tablicę” (karta na module po przejściu do `streaming`, kreator krok 4 — WP2-14): potwierdzenie ważne do
/// odłączenia. Kasuje je `absent` albo `detected` (moduł odłączony, ekran modułu zniknął) i każda zmiana właściciela
/// transportu (nowy tor obrazu); `recovering`/`fault`/`busy` przy tym samym właścicielu go nie kasują.
public struct ImageConfirmation: Equatable, Sendable {
  public private(set) var confirmed = false
  private var owner: DisplayTransportKind?

  public init() {}

  public mutating func observe(owner o: DisplayTransportKind?, state: DisplayLinkState) {
    if o != owner || o == nil { confirmed = false }
    owner = o
    switch state {
    case .absent, .detected: confirmed = false
    default: break
    }
  }

  /// Przyjęte tylko przy właścicielu w `streaming` (wtedy karta jest na module). Zwraca, czy przyjęto.
  @discardableResult
  public mutating func confirm(owner o: DisplayTransportKind?, state: DisplayLinkState) -> Bool {
    observe(owner: o, state: state)
    guard o != nil, state == .streaming else { return false }
    confirmed = true
    return true
  }
}

/// Kiedy wysłać `POST /api/viewer`: pierwsza ocena powierzchni i każda zmiana `ready` → od razu; `ready:true`
/// bez zmiany → co `heartbeatMs`; `ready:false` bez zmiany → nic (brak wpisu u demona = brak widza).
public struct ViewerLeaseSchedule: Equatable, Sendable {
  private struct Sent: Equatable, Sendable {
    var ready: Bool
    var atMs: Double
  }
  private var sent: [BoardSurface: Sent] = [:]

  public init() {}

  /// Ostatnio wysłana wartość (nil = jeszcze nic).
  public func lastSent(_ s: BoardSurface) -> Bool? { sent[s]?.ready }

  /// Czy wysłać teraz; przy „tak” zapamiętuje wysyłkę.
  public mutating func shouldSend(_ s: BoardSurface, ready: Bool, nowMs: Double) -> Bool {
    if let last = sent[s], last.ready == ready {
      guard ready, nowMs - last.atMs >= ViewerLeaseRule.heartbeatMs else { return false }
    }
    sent[s] = Sent(ready: ready, atMs: nowMs)
    return true
  }

  /// Zapomnienie (zatrzymanie lease, nowy demon).
  public mutating func reset() { sent = [:] }
}
