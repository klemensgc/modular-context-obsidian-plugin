// Odczyt odpowiedzi `GET /api/settings` (i `POST /api/settings`) usługi w jednym miejscu. Usługa odpowiada
// `{ok, master, settings:{…pola tablicy…}, glauka?:{journal}}`: pola tablicy (`terminalAppSend`, `dotsSource`, reguły
// powiadomień, dawny włącznik komentarzy `glauka`) stoją pod `settings`, sekcja `glauka` pliku ustawień obok niej.
// Kształt pilnują dwa testy na tym samym wzorcu `core/packages/daemon/src/agent-ops/fixtures/api-settings.json`: test
// usługi (prawdziwy serwer daje pola tam, gdzie stoją we wzorcu) i test aplikacji (ta funkcja czyta wzorzec).
// Brak pola = nil (nie odczytano), nigdy wartość domyślna.
import Foundation

public struct DockSettingsRead: Equatable, Sendable {
  public var terminalAppSend: Bool?
  public var dots: WidgetDotsSetting?
  public var rules: NotificationRules?
  /// Dawny włącznik komentarzy Glauki (`settings.glauka`).
  public var glaukaComments: Bool?
  /// „Keep a work journal” (`glauka.journal` obok `settings`).
  public var journal: Bool?

  public init(terminalAppSend: Bool? = nil, dots: WidgetDotsSetting? = nil, rules: NotificationRules? = nil,
              glaukaComments: Bool? = nil, journal: Bool? = nil) {
    self.terminalAppSend = terminalAppSend
    self.dots = dots
    self.rules = rules
    self.glaukaComments = glaukaComments
    self.journal = journal
  }

  /// Czysta funkcja: dane odpowiedzi → pola; nie-JSON albo brak `settings` = pola tablicy nil.
  public static func parse(_ body: Data) -> DockSettingsRead {
    let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let s = o?["settings"] as? [String: Any]
    var r = DockSettingsRead()
    r.terminalAppSend = bool(s?["terminalAppSend"])
    r.dots = (s?["dotsSource"] as? String).flatMap(WidgetDotsSetting.init(rawValue:))
    r.rules = NotificationRules.decode(body)
    r.glaukaComments = SettingsPatch.glauka(fromSettings: body)
    r.journal = GlaukaJournalSetting.fromSettings(body)
    return r
  }

  /// Wyłącznie prawdziwe `true` / `false` JSON (liczba 0/1 to nie wartość przełącznika).
  static func bool(_ v: Any?) -> Bool? {
    guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
  }
}
