// Teksty przewodnika onboardingu v2 (WP-ONBOARDING2 §5.4), po angielsku jak reszta onboardingu (K0-87). Jedno miejsce:
// `OnboardingScreen` (ekrany), `GuideDemo` (podpisy w scenie) i testy (`OnboardingScreenTests`) czytają stąd.
// Bez AppKit, bez `L10n` (onboarding nie używa `L10n.t`, jak dotychczas).
import Foundation

/// Strony w tekstach („dots on the left”, „right end”) opisują układ domyślny `WidgetSides.default`
/// (kropki po lewej, śledzone i Glauka po prawej); przewodnik rysuje ten sam układ (`GuideStageModel.sides`).
public enum GuideCopy {
  // MARK: 1 · welcome

  public static let welcomeTitle = "Your agents, next to the camera"
  public static let welcomeLead = "modularOS shows your coding agents as dots by the notch. Glance up to see who is "
    + "working, who is done and who needs you."
  public static let welcomeNoNotch = "This screen has no notch. The widget sits at the top center of the screen instead; "
    + "the menu bar icon works everywhere."
  /// Legenda pod sceną: kolory `cu`, `amber`, `green`, `dim` (wszystkie pełne kropki, jak w widgecie).
  public static let legend = ["Working", "Needs you", "Done", "Idle"]

  // MARK: 5 · sources

  public static let sourcesTitle = "How it sees your agents"
  /// Z pluginem Obsidiana kropka = karta z agentem, w kolejności kart; agenci spoza Obsidiana w „Others”.
  public static let sourcesLead = "Hooks in Claude Code and Codex report each session to modularOS on this Mac. With the Obsidian "
    + "plugin, each card running an agent is a dot on the left, in the order of your cards. Other agents wait in Others."
  /// Bez pluginu Obsidiana: kropka = agent (domyślne „Dots show”), a Follow trzyma agenta przy wcięciu.
  public static let sourcesLeadNoPlugin = "Hooks in Claude Code and Codex report each session to modularOS on this Mac. Without the "
    + "Obsidian plugin each dot is one agent. Follow the agents you care about."
  public static let sourcesCardClaude = "claude · Terminal"
  /// Bez Claude Code na Macu karta przykładowa pokazuje sesję Codexa.
  public static let sourcesCardCodex = "codex · Terminal"
  public static func sourcesCard(codexOnly: Bool) -> String { codexOnly ? sourcesCardCodex : sourcesCardClaude }
  public static let sourcesCardTab = "Main · Obsidian tab"
  public static let hooksRow = "Agent hooks"
  public static let hooksOn = "Each session reports to modularOS."
  public static let hooksOff = "Without hooks the widget stays empty."
  public static let pluginRow = "Obsidian plugin"
  public static let pluginOn = "Each card running an agent is a dot on the left."
  public static let pluginOff = "Optional. Without it, each dot is one agent."
  public static func pluginTabs(_ n: Int) -> String { n == 1 ? "Connected · 1 tab" : "Connected · \(n) tabs" }

  // MARK: 6 · card

  public static let cardTitle = "Hover to look, answer without leaving"
  public static let cardLead = "Rest the pointer on the notch to open your list. A waiting agent shows its question — "
    + "answer with a click or with your voice."
  /// Bez Claude Code: sesja Codexa odpowiada w Codexie, wiersz prowadzi do niej kliknięciem.
  public static let cardTitleCodex = "Hover to look, click to jump"
  public static let cardLeadCodex = "Rest the pointer on the notch to open your list. A waiting Codex session says answer "
    + "in Codex. Click the line to go there."
  public static let cardTry = "Try it: hover the notch, then pick an answer"
  /// Bez pluginu — najpierw Follow.
  public static let cardTryNoPlugin = "Try it: hover the notch, follow an agent, then pick an answer"
  /// Pinezka = Follow (FOLLOW §2.2).
  public static let cardPin = "Click the pin on an agent to follow it. It stays on your list and next to the notch, up to 5."
  public static let cardVoice = "Speak your answer — modularOS types it into the agent's terminal."

  // MARK: 7 · notify

  public static let notifyTitle = "It interrupts only when you ask"
  /// `{turnPhrase}` = `NotificationRules.turnPhrase` (domyślnie „a turn of 1 min or more”); liczba z jednostką
  /// spięta twardą spacją, żeby „1 min” nie łamało się między liniami.
  public static func notifyLead(_ rules: NotificationRules) -> String {
    "Follow the agents you care about. modularOS opens the widget for them only after "
      + "\(nbsp(rules.turnPhrase)); quick replies stay quiet."
  }
  /// „1 min” → „1\u{00A0}min” (także „30 s”, „2 h”).
  static func nbsp(_ s: String) -> String {
    s.replacingOccurrences(of: #"(\d) (min|s|h)\b"#, with: "$1\u{00A0}$2", options: .regularExpression)
  }
  public static let notifySounds = "Sounds"
  public static let notifySoundsCaption = "Off by default. The widget still opens."
  public static let notifyMore = "More in " + AgentCopy.settingsPath(.notch)
  public static let notifyTry = "Try it: click the pin on an agent"
  public static let barQuick = "Quick reply · 12 s"
  public static let barLong = "Long turn · 4 min"
  public static let barQuiet = "stays quiet"
  public static let barWakes = "opens the widget"

  // MARK: 8 · focus

  public static let focusTitle = "Follow a whole tab or project"
  public static let focusLead = "Drag a dot across the notch to the other side to follow everything in it. "
    + "Drag it back to unfollow."
  public static let focusTry = "Try it: drag a dot across the notch. Right-click works too."
  public static let focusOn = WidgetFollowCopy.follow
  public static let focusOff = WidgetFollowCopy.unfollow
  /// Podpis strony śledzonych w lupie: „Main · following”; bez śledzonych — gdzie upuścić.
  public static func focusLabel(_ names: [String]) -> String {
    names.isEmpty ? "Drop a dot here" : names.joined(separator: ", ") + " · following"
  }
  public static let focusTabsLabel = "Your tabs"

  // MARK: 9 · glauka

  public static let glaukaTitle = "Glauka watches with you"
  public static let glaukaLead = "Glauka is an owl that speaks for the superagent. Once you turn her on, she speaks up "
    + "when an agent you follow finishes, fails or needs you. Point at the right end of the widget to call her."
  /// Glauka jest domyślnie wyłączona (`WidgetSettings.glaukaCharacter`), więc zdanie mówi najpierw, gdzie ją włączyć.
  public static let glaukaSentence = "She is off until you turn her on in " + AgentCopy.settingsPath(.plugins)
    + ". Turn her remarks off in " + AgentCopy.settingsPath(.plugins, .glauka) + "."
  public static let glaukaTry = "Try it: move the pointer to the right end of the widget"
  public static let glaukaSays = "Tests are green so far, 3 of 5."
  public static let glaukaListens = "Here she listens. In the real widget this opens a chat with her."

  // MARK: 10 · finish

  public static let finishTitle = "Where to change things"
  public static let finishLead = "Everything lives under the modularOS icon in the menu bar. Health Check tells you if it "
    + "works; Settings holds the rules."
  public static let finishRestart = "Restart to apply — you can do it after the tour."
  public static let showInNotch = "Show me in the notch"
  /// Rysunek menu paska (§3.1 „spokój”, po rundzie poprawek toru MENU: symbol przy każdej pozycji akcji, ten sam co
  /// `StatusMenuEntry.symbol`); pozycja `nil` = separator. Pierwsza pozycja to nagłówek (wyszarzony). Bez pluginu
  /// Obsidiana menu nie ma pozycji „Following” (jak `StatusMenuLayout` przy starym demonie).
  public static func menuItems(soundsOn: Bool, plugin: Bool = true) -> [GuideMenuItem?] {
    var out: [GuideMenuItem?] = [GuideMenuItem(id: "header", title: "4 agents · all quiet", disabled: true), nil,
                                 GuideMenuItem(id: "sounds", title: soundsOn ? "Sounds: On" : "Sounds: Off",
                                               symbol: soundsOn ? "speaker.wave.2" : "speaker.slash")]
    if plugin { out.append(GuideMenuItem(id: "focus", title: WidgetFollowCopy.menuTitle([]), symbol: "scope", submenu: true)) }
    out += [nil,
            GuideMenuItem(id: "guide", title: "Show Guide", symbol: "book"),
            GuideMenuItem(id: "health", title: "Health Check…", symbol: "stethoscope"),
            GuideMenuItem(id: "settings", title: "Settings…", symbol: "gearshape", shortcut: "⌘,"), nil,
            GuideMenuItem(id: "quit", title: "Quit modularOS", symbol: "power", shortcut: "⌘Q")]
    return out
  }
  /// Kolejność podświetlenia w animacji (`GuideMenuItem.id`) i zdanie obok podświetlonej pozycji.
  public static let menuTour: [(id: String, note: String)] = [
    ("sounds", "One click to mute or unmute."),
    ("health", "Is it working, and how to fix it."),
    ("settings", "Notification rules, voice, mode."),
    ("guide", "This tour, any time."),
  ]

  // MARK: przyciski

  public static let setItUp = "Set it up →"
  public static let next = "Next →"
  public static let done = "Done"
  public static let later = "Later"
  public static let skipTour = "Skip tour"
  /// Licznik po prawej stronie paska postępu: „5 of 10”.
  public static func counter(_ position: Int, _ total: Int) -> String { "\(position) of \(total)" }
}

/// Pozycja rysunku menu na ekranie `finish`.
public struct GuideMenuItem: Equatable, Sendable {
  /// Stały identyfikator (podświetlenie w animacji nie zależy od kolejności ani od tytułu „Sounds: On/Off”).
  public var id: String
  public var title: String
  /// Symbol SF Symbols (szablon) — ten sam co w prawdziwym menu; nil = bez ikony (nagłówek).
  public var symbol: String?
  public var shortcut: String?
  public var submenu: Bool
  public var disabled: Bool

  public init(id: String, title: String, symbol: String? = nil, shortcut: String? = nil, submenu: Bool = false,
              disabled: Bool = false) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.shortcut = shortcut
    self.submenu = submenu
    self.disabled = disabled
  }
}
