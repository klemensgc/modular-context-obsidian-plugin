// Lease widza widgetu (R3 S6, kontrakt §6.2 pkt 7, §9.2): demon zwalnia pytanie sesji bez okna, jeśli nikt go nie
// widzi. Widget trzyma jawny lease TYLKO wtedy, gdy na ekranie jest karta z pytaniem albo prośbą o pozwolenie:
// `POST /api/viewer {viewerId, ready:true}` od razu i co 8 s (lease demona: 20 s), `ready:false` przy chowaniu karty.
// `viewerId` stały na uruchomienie aplikacji (`mo-widget-<16 hex>`, wzór demona `[A-Za-z0-9_-]{16,128}`), dołączany
// do `/api/answer` i `/api/permission`. Uwaga: aktywny lease wycisza banery macOS (krok 12 demona) — zgodne z intencją,
// karta jest na ekranie.
import Foundation

public enum WidgetLease {
  public static let path = "/api/viewer"
  /// Odnowienie (lease demona 20 s; dwa odnowienia mieszczą się z zapasem na uśpioną pętlę).
  public static let renewMs = 8_000

  /// Identyfikator widza z 64 bitów losowych.
  public static func viewerId(random: UInt64) -> String {
    let hex = String(random, radix: 16)
    return "mo-widget-" + String(repeating: "0", count: max(0, 16 - hex.count)) + hex
  }

  /// Poprawny dla demona (`VIEWER_ID_RE`).
  public static func valid(_ id: String) -> Bool {
    (16...128).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
  }

  /// Kierunek A (WP-MINIMAL-A §4.5 pkt 9): tylko karta z pytaniem albo zgodą na ekranie (rozłożona linia albo karta
  /// w liście). Sama linia samoczynna i lista bez karty lease nie trzymają.
  /// PYTANIE-OD-RAZU: linia rozłożona SAMA nie trzyma lease, dopóki użytkownik nie pokaże, że patrzy (kursor
  /// w skorupie albo pierwsza akcja w linii) — inaczej demon wycisza baner i dźwięk innego agenta, który zacznie
  /// czekać w tych 6 s. `autoOpenUnseen` = rozłożona samoczynnie i jeszcze niezauważona.
  /// Karta najpilniejszego stojąca w liście (pytanie albo zgoda) to też karta na ekranie: trzyma lease jak rozłożona,
  /// niezależnie od `autoOpenUnseen` (listę pokazuje najechanie, nie samoczynne rozłożenie).
  public static func wants(_ s: WidgetViewState, autoOpenUnseen: Bool = false) -> Bool {
    guard s.presentation == .expanded, let l = s.body?.lines, let o = l.open,
          o.row.state == .question || o.row.state == .permission else { return false }
    if l.mode == .lines, l.inlineCardId != nil { return true }
    if autoOpenUnseen { return false }
    guard case .open = l.mode else { return false }
    return true
  }

  public static func body(viewerId: String, ready: Bool) -> Data {
    (try? JSONSerialization.data(withJSONObject: ["viewerId": viewerId, "ready": ready], options: [.sortedKeys])) ?? Data()
  }
}

/// Kiedy wysłać: zmiana `ready` → od razu; `ready:true` bez zmiany → co `renewMs`; `ready:false` bez zmiany → nic.
/// Pierwszy stan `false` (nic jeszcze nie wysłano) też nic — brak wpisu u demona = brak widza.
public struct WidgetLeaseSchedule: Equatable, Sendable {
  public private(set) var lastReady: Bool?
  public private(set) var lastAtMs: Int = 0

  public init() {}

  public mutating func shouldSend(ready: Bool, nowMs: Int) -> Bool {
    if lastReady == nil, !ready { return false }
    if let l = lastReady, l == ready {
      guard ready, nowMs - lastAtMs >= WidgetLease.renewMs else { return false }
    }
    lastReady = ready
    lastAtMs = nowMs
    return true
  }

  public mutating func reset() { self = WidgetLeaseSchedule() }
}
