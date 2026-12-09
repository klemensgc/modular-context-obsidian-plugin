// Onboarding 2, pakiet A (projekt.md §1 reguła 6, §4.7): okno „Set Up” otwiera się samo dwa razy w życiu instalacji —
// przy pierwszym uruchomieniu (krok Connect) i raz po aktualizacji, która przyniosła nowości („What's new”).
// Korzysta z `FirstRun.decide` (etap 1) i niczego w nim nie zmienia.
import Foundation

public enum HubStart: Equatable, Sendable {
  case connect
  case whatsNew
  case none

  /// `hooks` jak w `FirstRun.decide`. Nowa instalacja (Connect albo hooki już aktualne przy pierwszym starcie)
  /// dostaje bieżący poziom nowości od razu i ekranu „What's new” nie widzi; zapamiętuje też, że informacja
  /// o raportach (jeśli instalator jej nie pokazał) ma wariant instalacji, nie aktualizacji.
  public static func decide(storage: FlagStorage, hooks: HooksState?, level: Int = WhatsNew.currentLevel) -> HubStart {
    switch FirstRun.decide(storage: storage, hooks: hooks) {
    case .connect:
      HubFlags.saveSeenLevel(level, storage)
      TelemetryNotice.markFreshInstall(storage)
      return .connect
    case .alreadyConnected:
      FirstRun.markConnectDone(storage: storage)
      HubFlags.saveSeenLevel(level, storage)
      TelemetryNotice.markFreshInstall(storage)
      return .none
    case .none:
      return WhatsNew.pending(seenLevel: HubFlags.seenLevel(storage), current: level).isEmpty ? .none : .whatsNew
    }
  }
}

public struct WhatsNewItem: Equatable, Sendable, Identifiable {
  public var level: Int
  public var title: String
  public var text: String
  public var action: HubButton?
  public var id: String { title }
}

public enum WhatsNew {
  /// Bieżący poziom nowości tej wersji aplikacji (3, 4, 5, a 6 = lista Get started). Podnosi go wersja, która ma coś
  /// nowego do pokazania.
  public static let currentLevel = 6

  public static let all: [WhatsNewItem] = [
    WhatsNewItem(level: 3, title: "Advisors for Glauka", text: "Four advisors who give a second opinion from one angle.",
                 action: HubButton("Pick advisors", .goTo(.advisors))),
    WhatsNewItem(level: 3, title: "Learn how you work", text: "Glauka can read the prompts you already typed. Only after you allow it.",
                 action: HubButton("See what it reads", .goTo(.learn))),
    WhatsNewItem(level: 3, title: "One window to get started",
                 text: HubCopy.stepConnect + " and " + HubCopy.setUpWithClaude + " now live in " + HubCopy.windowTitle + ".", action: nil),
    WhatsNewItem(level: 3, title: "Phone and Secrets", text: "Experimental, and off until you turn them on.", action: nil),
    WhatsNewItem(level: 4, title: "Notes in Terminal", text: "Your notes are written together with you, in Claude Code in Terminal. Nothing is written until you say yes.",
                 action: HubButton("Open Learn", .goTo(.learn))),
    WhatsNewItem(level: 4, title: "Glauka's card", text: "The draft opens next to your agents. The field by the owl shows who answers. Glauka now shows in screenshots and screen sharing; to hide her, turn on “\(GlaukaShareVisibility.settingTitle)” in Settings.", action: nil),
    WhatsNewItem(level: 4, title: "Phone: Hide and Close", text: "Still experimental and off. Swipe an agent to hide it or close its session.", action: nil),
    WhatsNewItem(level: 5, title: "Four advisors", text: "The Builder, The Physicist, The Closer and The Strategist are built in. The advisors you had stay on.",
                 action: HubButton("Pick advisors", .goTo(.advisors))),
    WhatsNewItem(level: 5, title: "Click Glauka to pick who answers", text: "Hover over her for Write and Speak. Write also has a shortcut, \(GlaukaHotkey.writeDefault.display) by default.", action: nil),
    WhatsNewItem(level: 5, title: "Glauka's card on her left", text: "Her answers and drafts share one surface. With several drafts, ↑↓ picks one and Return sends only that one.", action: nil),
    WhatsNewItem(level: 5, title: "Your list of agents", text: "“this Mac” and a count on top. Click the count to see all agents. Hover a line to follow it.", action: nil),
    WhatsNewItem(level: 6, title: "Get started", text: "One list of five things to set up, in any order. Each one can be skipped. Reopen it from the menu bar.",
                 action: HubButton("Open the list", .showList)),
    WhatsNewItem(level: 6, title: "Who to ask", text: "Learn how you work now also writes down who should be asked about what. Nothing is written until you say yes.",
                 action: HubButton("Open Learn", .goTo(.learn))),
  ]

  /// Nowości powyżej obejrzanego poziomu (pusta = okno nie otwiera się samo).
  public static func pending(seenLevel: Int, current: Int = currentLevel) -> [WhatsNewItem] {
    guard seenLevel < current else { return [] }
    return all.filter { $0.level > seenLevel && $0.level <= current }
  }

  /// „Got it” albo zamknięcie okna na tym ekranie.
  public static func markSeen(_ storage: FlagStorage, level: Int = currentLevel) { HubFlags.saveSeenLevel(level, storage) }
}

// MARK: - okno pierwszego uruchomienia gotowej aplikacji

/// Pierwsze uruchomienie gotowej aplikacji z .dmg w JEDNYM oknie „Get started”. Okno staje od razu przy starcie (przed
/// sondą powłoki i migawką instalacji), ze stanem sprawdzania; po migawce pokazuje listę. Okno Set Up nie otwiera się
/// z tej drogi nigdy, a usługi nic tu nie uruchamia: robi to wyłącznie „Start modularOS” w kroku 1. Ikonę w Docku
/// przy otwartym oknie daje `WindowRegistry` (okno rejestrowane jak każde inne); ponowne otwarcie aplikacji wysuwa okno
/// (zamknięte przed „Start” — otwiera je znowu).
/// Osoba po geście (`readyApp.setupAccepted`) i budowa ze źródeł przechodzą starą drogą (`HubStart`, `FirstRunWindows`),
/// chyba że migawka powie, że usługa i tak czeka (wybór wobec budowy ze źródeł): wtedy raz „Get started”.
public struct FirstLaunchWindow: Equatable, Sendable {
  public enum Effect: Equatable, Sendable {
    /// Pokaż „Get started” (albo wysuń otwarte).
    case showGetStarted
    /// Odśwież stan kroku 1 w otwartym oknie (migawka skończona, zmiana stanu usługi).
    case refresh
    /// Zakończ tę kopię: bez usługi (wybór wobec budowy ze źródeł albo „keep the source build”) trzymałaby blokadę
    /// jednej instancji, a budowa ze źródeł by się nie otworzyła. Ta sama reguła co przy zamknięciu okna Set Up.
    case quitCopy
  }

  public let readyApp: Bool
  /// Gotowa aplikacja przed gestem: okno od razu przy starcie.
  public let active: Bool
  public private(set) var open = false
  /// Okno pokazane choć raz w tym uruchomieniu (zamknięte nie wraca samo).
  public private(set) var shownOnce = false
  /// Migawka gotowej aplikacji skończona.
  public private(set) var settled = false
  /// Usługa czeka na człowieka (gest albo wybór) według migawki.
  public private(set) var waiting = false

  public init(mode: InstallMode, accepted: Bool) {
    readyApp = mode == .readyApp
    active = readyApp && !accepted
    waiting = active
  }

  /// Start aplikacji: wywoływane synchronicznie, zanim ruszy sonda powłoki logowania.
  public func launched() -> [Effect] { active ? [.showGetStarted] : [] }

  public mutating func shown() { open = true; shownOnce = true }
  /// Zamknięcie okna. `start` = bieżący stan gotowej aplikacji (po ewentualnym wyborze), `choosing` = wybór wobec
  /// budowy ze źródeł w toku, `setUpOpen` = okno Set Up otwarte (wtedy to ono kończy kopię przy zamknięciu).
  public mutating func closed(start: ReadyAppStart, choosing: Bool, setUpOpen: Bool) -> [Effect] {
    open = false
    return quits(start, choosing: choosing, setUpOpen: setUpOpen) ? [.quitCopy] : []
  }

  /// Koniec sondy i migawki. Żadnego okna Set Up w żadnej gałęzi; zamknięte okno nie wraca samo. Okno zamknięte
  /// w trakcie sprawdzania, a migawka mówi, że ta kopia nie ma uruchomić usługi: koniec kopii jak przy zamknięciu.
  public mutating func probeDone(_ start: ReadyAppStart, setUpOpen: Bool) -> [Effect] {
    settled = true
    guard readyApp else { return [] }
    waiting = !start.startsService
    if open { return [.refresh] }
    if shownOnce, quits(start, choosing: false, setUpOpen: setUpOpen) { return [.quitCopy] }
    return waiting && !shownOnce ? [.showGetStarted] : []
  }

  /// Gotowa aplikacja bez usługi wobec budowy ze źródeł, bez wyboru w toku i bez otwartego okna Set Up.
  private func quits(_ start: ReadyAppStart, choosing: Bool, setUpOpen: Bool) -> Bool {
    readyApp && start.quitsWithWindow && !choosing && !setUpOpen
  }

  /// Ponowne otwarcie aplikacji (Finder, Launchpad, Dock): gdy usługa czeka na człowieka, okno „Get started”;
  /// nil = decyzja należy do dotychczasowej reguły.
  public func reopen() -> Effect? { readyApp && waiting ? .showGetStarted : nil }

  /// Gest „Start modularOS” padł: dalej jak po geście (ponowne otwarcie wraca do dotychczasowej reguły).
  public mutating func serviceAllowed() { waiting = false }
}
