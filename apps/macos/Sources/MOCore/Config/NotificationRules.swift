// Reguły powiadomień jako dane (WP-ONBOARDING2 §8.1): jedyny punkt styku torów MENU i ONBOARDING w MOCore.
// (Zamrożenie między torami minęło: tory MENU i ONBOARDING są scalone.) Źródło: `GET /api/settings` → `settings`
// (`attentionMinTurnMs`, `notify`, `alarmSound`, `awayAfterMs`, `mineHideAfterMs`, `tidy`; demon `core/attention.ts`,
// `core/tidy.ts`). Model sprzątania (16.11): demon z kluczem `tidy` liczy ciszę progiem `tidy.idleMs` (domyślnie 30 min),
// a nie `mineHideAfterMs` — wtedy `quietMs` = ten próg; stary demon bez `tidy` → `quietMs` nil i obowiązuje `hideAfterMs`.
// Reguła D6: przerywa agent z dzwonkiem albo workflow, i tylko po turze nie krótszej niż próg.
import Foundation

public struct NotificationRules: Equatable, Sendable {
  /// Próg tury w ms (0 = każda tura może przerwać).
  public var minTurnMs: Int
  /// Banery macOS.
  public var banners: Bool
  /// Dźwięk po stronie demona (właścicielem ustawienia jest aplikacja: `WidgetSettings.soundsOn`).
  public var sound: Bool
  /// Karta powrotu po nieobecności (0 = wyłączona).
  public var awayAfterMs: Int
  /// Cichy agent chowa się do szuflady po tylu ms (0 = nigdy) — dawny próg `mineHideAfterMs` (stary demon).
  public var hideAfterMs: Int
  /// Model sprzątania (16.11): próg ciszy listy z `settings.tidy.idleMs` (brak nadpisania = 30 min); nil = stary demon.
  public var quietMs: Int?

  public init(minTurnMs: Int, banners: Bool, sound: Bool, awayAfterMs: Int, hideAfterMs: Int) {
    self.minTurnMs = minTurnMs
    self.banners = banners
    self.sound = sound
    self.awayAfterMs = awayAfterMs
    self.hideAfterMs = hideAfterMs
  }

  /// Banery jak w usłudze na nowej instalacji: wyłączone (usługa wcześniejszej wersji podaje swoje `notify`).
  public static let defaults = NotificationRules(minTurnMs: 60_000, banners: false, sound: false,
                                                 awayAfterMs: 300_000, hideAfterMs: 14_400_000)
  /// Domyślny próg ciszy modelu sprzątania (`TIDY_DEFAULTS.idleMs` demona).
  public static let tidyIdleDefaultMs = 1_800_000
  /// Próg, po którym cichy agent naprawdę schodzi do „Recent”: model sprzątania albo dawne `hideAfterMs`.
  public var effectiveQuietMs: Int { quietMs ?? hideAfterMs }
  public static let minTurnOptions = [0, 30_000, 60_000, 120_000, 300_000]
  public static let awayOptions = [0, 300_000, 900_000]

  /// Ciało `GET /api/settings`; nil = zły JSON albo brak obiektu `settings`. Brak pola albo zły typ = wartość domyślna.
  public static func decode(_ data: Data) -> NotificationRules? {
    guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let s = o["settings"] as? [String: Any] else { return nil }
    var r = NotificationRules.defaults
    if let v = int(s["attentionMinTurnMs"]) { r.minTurnMs = v }
    if let v = bool(s["notify"]) { r.banners = v }
    if let v = bool(s["alarmSound"]) { r.sound = v }
    if let v = int(s["awayAfterMs"]) { r.awayAfterMs = v }
    if let v = int(s["mineHideAfterMs"]) { r.hideAfterMs = v }
    if let t = s["tidy"] as? [String: Any] { r.quietMs = int(t["idleMs"]) ?? tidyIdleDefaultMs }
    return r
  }

  /// Wartość logiczna JSON (liczba 0/1 nie jest wartością logiczną).
  private static func bool(_ v: Any?) -> Bool? {
    guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
  }

  private static func int(_ v: Any?) -> Int? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let d = n.doubleValue
    return d.isFinite && d >= 0 && d <= 86_400_000 ? Int(d) : nil
  }

  public static func minTurnPatch(_ ms: Int) -> Data { json(["attentionMinTurnMs": ms]) }
  public static func bannersPatch(_ on: Bool) -> Data { json(["notify": on]) }
  public static func awayPatch(_ ms: Int) -> Data { json(["awayAfterMs": ms]) }

  private static func json(_ o: [String: Any]) -> Data {
    (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
  }

  /// „Always”, „30 s”, „1 min”, „90 s”.
  public static func label(ms: Int) -> String {
    if ms <= 0 { return "Always" }
    return ms % 60_000 == 0 ? "\(ms / 60_000) min" : "\(ms / 1000) s"
  }

  /// „Off”, „5 min”.
  public static func awayLabel(ms: Int) -> String { ms <= 0 ? "Off" : label(ms: ms) }

  /// Do zdań: „a turn of 1 min or more” albo „every turn”.
  public var turnPhrase: String {
    minTurnMs <= 0 ? "every turn" : "a turn of \(NotificationRules.label(ms: minTurnMs)) or more"
  }
}
