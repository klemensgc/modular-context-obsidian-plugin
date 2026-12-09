// Settings › Notifications (WP-ONBOARDING2 §4.2, D8): reguła przerywania zapisana zdaniami i cztery ustawienia —
// próg tury (`attentionMinTurnMs`), dźwięk (właściciel: aplikacja, `soundsOn` → `alarmSound`), banery (`notify`),
// karta powrotu (`awayAfterMs`) — oraz dwa wiersze informacyjne: dzwonki i skupienie. Demon już przyjmuje wszystkie
// pola (`POST /api/settings`), core bez zmian. Czyste teksty i stan; widok: `Settings/NotificationsSettingsView.swift`.
import Foundation

/// Stan sekcji (część `SettingsState` aplikacji).
public struct NotificationsPaneState: Equatable, Sendable {
  /// Reguły z `GET /api/settings`; nil = jeszcze nie odczytane albo demon nie odpowiada.
  public var rules: NotificationRules?
  /// Demon odpowiedział na ostatni odczyt (inaczej kontrolki wygaszone + notka).
  public var reachable: Bool
  /// Wiersz, którego zapis się nie udał (`minTurn`, `banners`, `away`, `focus`); nil = brak błędu.
  public var failed: String?
  public var bells: Int
  public var focusNames: [String]
  public var pluginConnected: Bool
  /// FOLLOW: demon ma `follow` — reguła 1 i jeden wiersz „Following” zamiast „Bells” i „Focus”.
  public var follow = false
  public var followNames: [String] = []

  public init(rules: NotificationRules? = nil, reachable: Bool = true, failed: String? = nil, bells: Int = 0,
              focusNames: [String] = [], pluginConnected: Bool = false) {
    self.rules = rules
    self.reachable = reachable
    self.failed = failed
    self.bells = bells
    self.focusNames = focusNames
    self.pluginConnected = pluginConnected
  }

  /// Reguły do pokazania (przed odczytem: wartości domyślne demona).
  public var shown: NotificationRules { rules ?? .defaults }
}

public enum NotificationsPane {
  public static let title = "Notifications"
  public static let ruleHeader = "WHEN IT INTERRUPTS"
  public static let ruleIntro = "An agent opens the widget, shows a banner and plays a sound when both are true:"
  /// FOLLOW §2.5 + §9 odp. 1 → B: przerywa tylko to, co śledzisz (workflow agenta nieśledzonego zmienia tylko kolor).
  public static let ruleOne = "You follow it."
  /// Stary demon (bez `follow`): reguła D6 z workflowem, słowami Follow.
  public static let ruleOneLegacy = "You follow it, or it runs a workflow."

  public static func ruleOne(follow: Bool) -> String { follow ? ruleOne : ruleOneLegacy }
  public static let ruleOutro = "Everything else just changes the color of its dot."

  /// Zdanie 2 reguły: próg z `NotificationRules.label(ms:)`; przy 0 każda tura.
  public static func ruleTwo(minTurnMs: Int) -> String {
    minTurnMs <= 0 ? "Every finished turn counts, even quick replies."
      : "Its turn took \(NotificationRules.label(ms: minTurnMs)) or more. Quick replies stay quiet."
  }

  public static let interruptTitle = "Interrupt after"
  /// Jedna linia obok segmentów (trzy linie spychały sekcję pod krawędź okna).
  public static let interruptSub = "Minimum turn length."
  /// Wartość spoza listy (ustawiona ręcznie w pliku): żaden segment nie jest zaznaczony.
  public static func interruptCustom(ms: Int) -> String {
    "Currently \(NotificationRules.label(ms: ms)). Pick a value to change it."
  }

  public static let soundsTitle = "Sounds"
  public static let soundsSub = "A sound with the interruption. Off by default."
  public static let bannersTitle = "Banners"
  public static let bannersSub = "A macOS banner when the terminal isn't in front."
  public static let awayTitle = "Welcome-back summary"
  public static let awaySub = "After time away."
  /// Strona Notch okna klasycznego: banery i podsumowanie po powrocie, każde jednym zdaniem.
  public static let bannersNotch = "A macOS banner when an agent needs you and its terminal isn't in front."
  public static let awayNotch = "A short summary of what your agents did while you were away."
  public static let followingTitle = WidgetFollowCopy.following
  public static let unfollowAll = WidgetFollowCopy.unfollowAll
  public static let clear = "Clear"
  public static let showGuide = "Show guide"
  public static let saveFailed = "Couldn't save. Is the agents service running?"
  public static let serviceDown = "Agents service isn't running, so these can't change."
  public static let restart = "Restart"

  /// Wiersz „Following” (FOLLOW §2.5): kogo śledzisz i jak to zmienić.
  public static func following(names: [String]) -> String {
    let how = " Click the pin on a row, or drag a dot across the notch."
    return names.isEmpty ? "Nothing yet." + how : names.joined(separator: ", ") + "." + how
  }

  /// Stary demon: ten sam wiersz z przypiętych z dzwonkiem i tabów skupienia.
  public static func following(bells: Int, focusNames: [String]) -> String {
    let agents = bells == 0 ? [] : [bells == 1 ? "1 agent" : "\(bells) agents"]
    return following(names: agents + focusNames)
  }

  /// Segmenty progu: (`ms` jako tekst, etykieta); zaznaczony = `selected(…)`. 0 = „Any turn” („Always” mówiło
  /// „zawsze przerywa”, a reguła nadal wymaga dzwonka).
  public static var minTurnOptions: [(id: String, label: String)] {
    NotificationRules.minTurnOptions.map { (String($0), $0 <= 0 ? anyTurn : NotificationRules.label(ms: $0)) }
  }

  public static let anyTurn = "Any turn"

  public static var awayOptions: [(id: String, label: String)] {
    NotificationRules.awayOptions.map { (String($0), NotificationRules.awayLabel(ms: $0)) }
  }

  /// Identyfikator zaznaczonego segmentu; „” = wartość spoza listy (nic nie zaznaczone).
  public static func selected(_ ms: Int, in options: [Int]) -> String { options.contains(ms) ? String(ms) : "" }
}
