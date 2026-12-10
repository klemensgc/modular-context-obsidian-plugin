// Układ menu paska stanu modularOS (WP-ONBOARDING2 §3, D3–D6; zastępuje artboard `Notch-menu-paska` z DT-14 i UX1 P2
// w części „podmenu Mode”). Czysta funkcja: stan → lista pozycji z tekstami; `StatusMenu` (cel aplikacji) zamienia ją
// na `NSMenuItem`. Kolejność (§3.3):
//
//   nagłówek (szary, jedno zdanie §3.2; klik = widget, gdy widać go przy wcięciu — `StatusMenu`)
//   [N requests are waiting for you ●]   Multiplayer: prośby czekające na Ciebie (`waitingCount`, z ukrytą sową People
//                                         i bez); klik otwiera prośbę (People pod wcięciem albo Settings › Multiplayer)
//   [podpowiedź „Follow agents in the widget to keep them on your list”]   są tylko agenci spoza listy (FOLLOW §2.5)
//   [Restart Agents Service ●]            usługa nie działa
//   [Update / Connect / Fix Claude Code Hooks… ● + zdanie]   hooki ≠ current, usługa działa (D6: tylko gdy trzeba)
//   [Install Update X… ●]                 aktualizacja Sparkle odłożona „Później” albo przypomnienie Sparkle
//   [Update modularOS… · N changes]       build lokalny: na main jest nowszy commit (symbol, bez
//                                         kropki: wyraźne, ale nie krzyczy)
//   [Restart to Apply Mode ●]             zmiana trybu czeka na restart (podmenu „Mode” usunięte, D5; naprawa z kropką
//                                         wcześniej przy Focus)
//   [agent czekający ● + zdanie] × ≤ 3, [+N more waiting]     D4: klik = skok do terminala
//   [N decisions waiting ●]               `pending` z `/api/health`, gdy nie widać żadnego czekającego agenta (sygnał
//                                         dawnej białej kropki na ikonie)
//   [wiersz modułu]                       tylko w trybie `device`
//   ───
//   Sounds: Off | On                      klik przełącza
//   [Following: … ▸]                      demon z `follow` (FOLLOW §2.5); stary demon: to samo słowo nad tabami skupienia
//   [Visible in the notch ▸]              co z prawego skrzydła widać przy wcięciu (sowa People, Twoje Maki); tylko
//                                         przy co najmniej jednej parze (`NotchMenu.make`)
//   ───
//   [Secrets…] · Settings… ⌘, · [Talk to the modularOS guide…] · Get started… · How modularOS works · [Check for Updates…]   (Onboarding 2, kadr 7.1:
//                                         bez „Help ▸”, „Set Up This Mac…” i „Health Check…” — wszystko w jednym oknie
//                                         „Get started”; „How modularOS works” = pokaz w tym oknie)
//   ───
//   Quit modularOS ⌘Q
//
// „Talk to the modularOS guide…” stoi tylko przy włączonym przełączniku sterowania (`AgentSwitch.enabled`) i obecnym
// Claude Code; otwiera pole przewodnika przy wcięciu z przygotowanym tekstem, a agent rusza dopiero po „Start”.
// Separator nigdy pierwszy, ostatni ani dwa razy z rzędu. Teksty po angielsku (K0-87), tu, bo są testowane.
//
// Liczba obok ikony (`badge`): czekające prośby Multiplayera (`waitingCount`), bo „Hide” sowy People chowa ją zawsze
// (MULTIPLAYER-OD-NOWA §3); zaległe rutyny są ukryte (`showsRoutineCount = false`) i niczego nie dokładają.
import Foundation

/// Stan usługi agentów (demona) w menu (`stopped` nadzorcy = `failed`, bo i tak trzeba ją ponowić).
public enum StatusMenuDaemon: Equatable, Sendable {
  case running, starting, failed
}

/// Wiersz aktualizacji (K0-07): „Check for Updates…” albo, po „Później”, „Install Update X…” (Sparkle); w buildzie
/// lokalnym „Update modularOS…” z liczbą zmian, gdy na main jest coś nowszego (AKTUALIZACJE).
public enum StatusMenuUpdate: Equatable, Sendable {
  case check
  case install(version: String?)
  /// nil = liczby nie da się ustalić (build spoza historii main).
  case available(changes: Int?)
  /// Aktualizacja w tle (17.11): budowa w toku, wersja gotowa do restartu, porażka przygotowania.
  case preparing(changes: Int?)
  case ready(changes: Int?)
  case prepareFailed
  /// Build deweloperski: szary wiersz zdania, „Check for Updates…” zostaje na dole.
  case devBuild

  /// Z wiersza drogi z gita (`GitMenuUpdate.make`); nil = pozycji nie ma.
  public static func from(_ g: GitMenuUpdate) -> StatusMenuUpdate? {
    switch g {
    case .none: return nil
    case .check: return .check
    case let .available(n): return .available(changes: n)
    case let .preparing(n): return .preparing(changes: n)
    case let .ready(n): return .ready(changes: n)
    case .prepareFailed: return .prepareFailed
    case .devBuild: return .devBuild
    }
  }
}

/// Pozycja naprawy hooków (§3.3 pozycja 3).
public enum StatusMenuHooks: Equatable, Sendable {
  case outdated
  /// `missing` albo `skipped`; `dot == false` przy świadomym pominięciu.
  case connect(dot: Bool)
  case failed

  public var title: String {
    switch self {
    case .outdated: return "Update Agent Hooks…"
    case .connect: return "Connect Your Agents…"
    case .failed: return "Fix Agent Hooks…"
    }
  }

  public var sentence: String {
    switch self {
    case .outdated: return "modularOS changed. Update so new sessions keep reporting."
    case .connect: return "Without hooks the widget stays empty."
    case .failed: return "Something is off. Opens " + HubCopy.windowTitle + " › " + Self.opens.title + "."
    }
  }

  /// Krok okna „Get started”, który otwiera każda pozycja hooków (`StatusMenu.updateHooks`); zdanie bierze z niego nazwę.
  public static let opens: HubStepID = .connect

  public var dot: Bool { if case let .connect(d) = self { return d } else { return true } }

  /// Stan hooków → pozycja; nil = pozycji nie ma (`current` albo jeszcze nie sprawdzono).
  public static func from(_ s: HooksState?) -> StatusMenuHooks? {
    switch s {
    case .outdated?: return .outdated
    case .missing?: return .connect(dot: true)
    case .skipped?: return .connect(dot: false)
    case .failed?: return .failed
    case .current?, nil: return nil
    }
  }
}

/// Pozycja menu paska stanu.
public enum StatusMenuEntry: Equatable, Sendable {
  /// Szary wiersz stanu (§3.2).
  case header(String)
  /// Szary wiersz-podpowiedź pod nagłówkiem („none pinned” był żargonem).
  case hint(String)
  case restartService
  case hooks(StatusMenuHooks)
  case installUpdate(version: String?)
  /// „Update modularOS… · N changes” (build lokalny, AKTUALIZACJE).
  case updateApp(changes: Int?)
  /// „Restart to update · N changes” (gotowa wersja z tła, 17.11) — ta sama akcja `updateApp`.
  case restartToUpdate(changes: Int?)
  /// „Preparing update… · N changes” (szary wiersz stanu).
  case preparingUpdate(changes: Int?)
  /// „Couldn't prepare the update · Details” — ta sama akcja `updateApp` (okno ze szczegółami).
  case prepareFailed
  /// „N decisions waiting” (szary, z kropką): `pending` bez widocznego czekającego agenta.
  case pendingRequests(Int)
  /// Agent czekający na odpowiedź (klik = skok do terminala).
  case waiting(MenuWaitingAgent)
  /// „+N more waiting” (szary).
  case moreWaiting(Int)
  /// Wiersz modułu; `noDriver` ma akcję naprawy, pozostałe są szare.
  case module(DisplayIndicator)
  case separator
  case sounds(on: Bool)
  /// GLAUKA-AUTOPILOT F2: „Show Glauka” / „Hide Glauka” — droga powrotu schowanej sowy także na Macu bez wcięcia.
  case glauka
  /// GLAUKA-AUTOPILOT F4: „Open Glauka's desk” — okno z promptem Glauki i dziennikiem wysłanych, zaraz pod „Show/Hide”.
  case glaukaDesk
  /// „Focus: …” z podmenu tabów (stary demon; tytuł i tak „Following: …”, FOLLOW §2.5).
  case focus(title: String, tabs: [MenuTab])
  /// FOLLOW: „Following: … ▸” — zdanie, pozycje z ✓, „Unfollow All”.
  case following(title: String, items: [MenuTab])
  case restartForMode
  case showGuide
  /// „Set Up This Mac…” (WP-ENABLER etap 2): okno listy kontrolnej, zawsze pod „Show Guide”, bez kropki.
  case setupMac
  case healthCheck
  case settings
  case checkUpdates
  case quit
  /// Galeria 1A (projekt §2): „Help ▸” — pomoc i serwis w jednym podmenu (Guide, Set Up, Health Check, aktualizacje).
  case help(items: [StatusMenuEntry])
  /// Galeria 1A: „Perspective: <kto> ▸” — włączeni doradcy z ✓ (tylko gdy jest choć jeden doradca).
  case perspective(active: String, names: [String], advisorsNeedClaude: Bool = false)
  /// Sejf (2A, 18.11): „Secrets…” albo „Secrets — N active”; otwiera okno Secrets na karcie Access.
  case secrets(active: Int)
  /// Onboarding 2: „Set Up…” — jedno okno zamiast Guide / Set Up This Mac / Health Check.
  case setUp
  /// Onboarding 2: „Learning how you work · N%” (szary wiersz stanu).
  case learning(percent: Int)
  /// Onboarding 2: „Your notes are ready · See what Glauka learned” (klik = Set Up na kroku Learn).
  case notesReady
  /// „Talk to the modularOS guide…”: pole przewodnika przy wcięciu z przygotowanym tekstem (bez uruchamiania).
  case askClaude
  /// „Visible in the notch ▸”: sowa People i Twoje Maki z ✓ (znacznik = widać przy wcięciu), klik przełącza.
  case notch(NotchMenu)
  /// „1 request is waiting for you” / „N requests are waiting for you” (Multiplayer, z kropką): klik otwiera prośbę.
  case peopleWaiting(Int)

  /// Pozycja z akcją (klikalna). Wiersze stanu i separatory — nie.
  public var isAction: Bool {
    switch self {
    case .header, .hint, .moreWaiting, .separator, .pendingRequests, .preparingUpdate, .learning: return false
    case let .module(m): return m == .noDriver
    case .restartService, .hooks, .installUpdate, .updateApp, .restartToUpdate, .prepareFailed, .waiting, .sounds, .focus,
         .following, .restartForMode, .showGuide, .setupMac, .healthCheck, .settings, .checkUpdates, .quit, .glauka,
         .glaukaDesk, .help, .perspective, .secrets, .setUp, .notesReady, .askClaude, .notch, .peopleWaiting:
      return true
    }
  }

  /// Symbol SF Symbols przy pozycji akcji (ikony przy wszystkich akcjach, nie tylko systemowa
  /// przy Quit; stan dźwięku widać na ikonie). nil = bez symbolu: wiersze stanu, separator, pozycje z kropką ●
  /// (kropka zajmuje miejsce ikony) i podmenu tabów.
  public var symbol: String? {
    switch self {
    case .header, .hint, .moreWaiting, .separator, .restartService, .installUpdate, .waiting, .restartForMode,
         .pendingRequests, .preparingUpdate, .learning, .peopleWaiting: return nil
    case .updateApp: return "arrow.down.circle"
    case .restartToUpdate: return "arrow.clockwise.circle"
    case .prepareFailed: return "exclamationmark.circle"
    case let .hooks(h): return h.dot ? nil : "link"
    case let .module(m): return m == .noDriver ? "wrench.and.screwdriver" : nil
    case let .sounds(on): return on ? "speaker.wave.2" : "speaker.slash"
    case .focus, .following: return "scope"
    case .showGuide: return "play.circle"
    case .setupMac: return "checklist"
    case .healthCheck: return "stethoscope"
    case .settings: return "gearshape"
    case .checkUpdates: return "arrow.down.circle"
    case .quit: return "power"
    case .glauka: return "bird"
    case .glaukaDesk: return "rectangle.stack.person.crop"
    case .help: return "questionmark.circle"
    case .perspective: return "person.2"
    case .secrets: return "key"
    case .setUp: return "checklist"
    case .notesReady: return "sparkles"
    case .askClaude: return "bubble.left"
    case .notch: return "eye"
    }
  }

  /// Bursztynowa kropka 8 pt („czeka na ciebie”) przy pozycji.
  public var dot: Bool {
    switch self {
    case .restartService, .installUpdate, .waiting, .restartForMode, .pendingRequests, .peopleWaiting: return true
    case let .hooks(h): return h.dot
    default: return false
    }
  }
}

/// Wejście układu (wszystko, co menu wie w chwili otwarcia).
public struct StatusMenuInput: Equatable, Sendable {
  public var daemon: StatusMenuDaemon
  public var agents: MenuAgents
  public var hooks: HooksState?
  /// nil = aktualizator nie działa (bez „Check for Updates…”, K0-07); `.install` = pozycja 4 zamiast 16.
  public var update: StatusMenuUpdate?
  /// Aplikacja wystartowała w trybie urządzenia (wiersz modułu).
  public var runsDevice: Bool
  public var module: DisplayIndicator
  /// `false` = USB modułu nieobecne („not connected”, nigdy błąd bez modułu, K0-86).
  public var modulePresent: Bool?
  public var soundsOn: Bool
  public var restartNeeded: Bool
  /// Oczekujące prośby na tablicy (`/api/health` → `pending`: pytania i zgody hooków).
  public var pending: Int
  /// „Version 2030-03-14 12:00 · 2c3b4a5” (`BuildVersionLabel`): szary wiersz pod pozycją aktualizacji, żeby było
  /// widać, którą budowę się ma. nil = bez wiersza.
  public var version: String?
  /// WP-REMOTE §11: urządzenie czeka na zgodę na Macu, a Ustawienia są zamknięte — jedna linia „A device wants to sign in”.
  public var remoteSignIn: Bool = false
  /// Galeria 1A: włączeni doradcy (nazwy); puste = brak pozycji „Perspective”. Zasila pakiet 2A.
  public var advisors: [String] = []
  /// Aktywna perspektywa (nazwa), domyślnie Glauka.
  public var perspective: String = "Glauka"
  /// Bez Claude Code pozycje doradców w „Perspective ▸” są wyszarzone (bez dopisku); „Glauka” zostaje.
  public var advisorsNeedClaude: Bool = false
  /// Sejf (2A): liczba aktywnych dzierżaw; nil = bez pozycji „Secrets…”.
  public var secretsActive: Int? = nil
  /// Onboarding 2: budowa notatek albo odczyt w toku (procent) — szary wiersz u góry; nil = bez wiersza.
  public var learnProgress: Int? = nil
  /// Onboarding 2: notatki gotowe i nieobejrzane — „Your notes are ready · See what Glauka learned”.
  public var notesReady: Bool = false
  /// Dodatek Glauka włączony: pozycje „Glauka” i „Perspective ▸”.
  public var glauka: Bool = false
  /// Dodatek Agent Gallery włączony: pozycja biurka superagenta.
  public var gallery: Bool = false
  /// Przełącznik sterowania przez agenta włączony (`AgentSwitch.enabled`).
  public var agentSwitch: Bool = false
  /// Claude Code na tym Macu (pozycja „Talk to the modularOS guide…” tylko razem z przełącznikiem).
  public var claudeCode: Bool = false
  /// Podmenu „Visible in the notch” (nil = żadnej pary, pozycji nie ma).
  public var notch: NotchMenu? = nil
  /// Prośby Multiplayera czekające na Ciebie (`NotchVisibility.waitingCount`; 0 bez Multiplayera): wiersz u góry menu
  /// i liczba obok ikony, także przy ukrytej sowie People.
  public var waitingCount: Int = 0
  /// Zaległe przypomnienia rutyn (`/api/health` → `routines.due`); przy ikonie tylko przy `showsRoutineCount`.
  public var routinesDue: Int = 0

  public init(daemon: StatusMenuDaemon = .running, agents: MenuAgents = .empty, hooks: HooksState? = .current,
              update: StatusMenuUpdate? = nil, runsDevice: Bool = false, module: DisplayIndicator = .absent,
              modulePresent: Bool? = nil, soundsOn: Bool = false, restartNeeded: Bool = false, pending: Int = 0,
              version: String? = nil) {
    self.daemon = daemon
    self.agents = agents
    self.hooks = hooks
    self.update = update
    self.runsDevice = runsDevice
    self.module = module
    self.modulePresent = modulePresent
    self.soundsOn = soundsOn
    self.restartNeeded = restartNeeded
    self.pending = pending
    self.version = version
  }
}

public enum StatusMenuLayout {
  public static func entries(_ i: StatusMenuInput) -> [StatusMenuEntry] {
    var out: [StatusMenuEntry] = [.header(header(i))]
    if i.waitingCount > 0 { out.append(.peopleWaiting(i.waitingCount)) }
    let running = i.daemon == .running
    if running, let h = hint(i) { out.append(.hint(h)) }
    if i.daemon == .failed { out.append(.restartService) }
    if running, let h = StatusMenuHooks.from(i.hooks) { out.append(.hooks(h)) }
    if case let .install(v)? = i.update { out.append(.installUpdate(version: v)) }
    switch i.update {
    case let .available(n)?: out.append(.updateApp(changes: n))
    case let .ready(n)?: out.append(.restartToUpdate(changes: n))
    case let .preparing(n)?: out.append(.preparingUpdate(changes: n))
    case .prepareFailed?: out.append(.prepareFailed)
    case .devBuild?: out.append(.hint(UpdateTrack.devBuildSentence))
    default: break
    }
    // Wersja pod pozycją akcji (dostępna / gotowa); przy budowie i porażce stoi pod „Check for Updates…” na dole.
    switch i.update {
    case .available?, .ready?: if let v = i.version { out.append(.hint(v)) }
    default: break
    }
    // Naprawa z kropką, nie pozycja przy Focus (zmiana trybu czeka na restart = „czeka na ciebie”).
    if i.restartNeeded { out.append(.restartForMode) }
    if running {
      for w in i.agents.waiting { out.append(.waiting(w)) }
      if i.agents.moreWaiting > 0 { out.append(.moreWaiting(i.agents.moreWaiting)) }
      if i.pending > 0, i.agents.waiting.isEmpty { out.append(.pendingRequests(i.pending)) }
    }
    if i.remoteSignIn { out.append(.hint(remoteSignIn)) }
    if i.notesReady { out.append(.notesReady) } else if let p = i.learnProgress { out.append(.learning(percent: p)) }
    if i.runsDevice { out.append(.module(i.modulePresent == false ? .absent : i.module)) }
    // Galeria 1A (projekt §2): cztery grupy MECE — Now · Glauka · Agents · App. „Sounds” jest w Settings › Notifications.
    // Wyłączony dodatek nie zostawia pozycji w menu.
    out.append(.separator)
    if i.glauka {
      out.append(.glauka)
      if !i.advisors.isEmpty {
        out.append(.perspective(active: i.perspective, names: ["Glauka"] + i.advisors, advisorsNeedClaude: i.advisorsNeedClaude))
      }
    }
    if i.gallery { out.append(.glaukaDesk) }
    out.append(.separator)
    let a = i.agents
    if running, a.followAvailable {
      out.append(.following(title: WidgetFollowCopy.menuTitle(a.followNames), items: a.followMenu))
    } else if running, (a.pluginConnected && !a.tabs.isEmpty) || !a.focusNames.isEmpty {
      out.append(.focus(title: focusTitle(a.focusNames), tabs: a.tabs))
    }
    if let n = i.notch { out.append(.notch(n)) }
    out.append(.separator)
    // Sejf (2A) w grupie App, nad Settings (scalenie onboarding-2).
    if let n = i.secretsActive { out.append(.secrets(active: n)) }
    out.append(.settings)
    if i.agentSwitch, i.claudeCode { out.append(.askClaude) }
    // Onboarding 2 (kadr 7.1): „Set Up…” zamiast podmenu „Help ▸”; „Check for Updates…” wraca do grupy App.
    out.append(.setUp)
    // Pokaz „How modularOS works” (dawny selektor „Show Guide”): zawsze, niczego nie uruchamia.
    out.append(.showGuide)
    if i.update == .check || ({ if case .preparing? = i.update { return true }; if case .prepareFailed? = i.update { return true }; if case .devBuild? = i.update { return true }; return false })() {
      out.append(.checkUpdates)
      if let v = i.version { out.append(.hint(v)) }
    }
    out.append(.quit)
    return compact(out)
  }

  /// Pozycje z podmenu „Help” rozwinięte na jeden poziom (testy, wyszukiwanie pozycji).
  public static func flat(_ list: [StatusMenuEntry]) -> [StatusMenuEntry] {
    list.flatMap { e -> [StatusMenuEntry] in
      if case let .help(items) = e { return [e] + items }
      return [e]
    }
  }

  /// Bez separatora na brzegu i dwóch pod rząd.
  static func compact(_ list: [StatusMenuEntry]) -> [StatusMenuEntry] {
    var out: [StatusMenuEntry] = []
    for e in list {
      if e == .separator, out.isEmpty || out.last == .separator { continue }
      out.append(e)
    }
    while out.last == .separator { out.removeLast() }
    return out
  }

  // MARK: teksty

  /// Liczba zaległych rutyn przy ikonie: rutyny są ukryte w interfejsie (kod i licznik z `/api/health` zostają).
  public static let showsRoutineCount = false

  /// Tekst obok ikony w pasku menu: „ N” przy czekających prośbach Multiplayera, inaczej pusto (rutyny tylko przy
  /// `showsRoutineCount`, dziś wyłączonym).
  public static func badge(_ i: StatusMenuInput) -> String {
    if i.waitingCount > 0 { return " \(i.waitingCount)" }
    return showsRoutineCount && i.routinesDue > 0 ? " \(i.routinesDue)" : ""
  }

  /// Wiersz u góry menu i dopisek w podpowiedzi ikony: „1 request is waiting for you” / „N requests are waiting for you”.
  public static func peopleWaiting(_ n: Int) -> String {
    n == 1 ? "1 request is waiting for you" : "\(n) requests are waiting for you"
  }

  /// Podpowiedź i etykieta dostępności ikony: „modularOS — <nagłówek>”, przy czekających prośbach z ich liczbą.
  public static func iconLine(_ i: StatusMenuInput) -> String {
    let line = "modularOS — " + header(i)
    return i.waitingCount > 0 ? line + " · " + peopleWaiting(i.waitingCount) : line
  }

  /// WP-REMOTE §11 (ten sam tekst co `RemotePane.menuLine`).
  public static let remoteSignIn = "A device wants to sign in"

  /// Nagłówek (§3.2): pierwszy pasujący wiersz wygrywa.
  public static func header(_ i: StatusMenuInput) -> String {
    let a = i.agents
    switch i.daemon {
    case .failed: return "Agents service isn't running"
    case .starting: return "Starting…"
    case .running: break
    }
    if let h = i.hooks, h == .missing || h == .skipped || h == .failed, a.mine + a.others == 0 {
      return "Not connected to your agents"
    }
    if a.mine >= 1 {
      let who = a.mine == 1 ? "1 agent" : "\(a.mine) agents"
      if a.waitingMine >= 1 { return who + " · " + needYou(a.waitingMine) }
      if a.waitingOthers >= 1 { return "\(who) · \(a.waitingOthers) waiting in Recent" }
      if a.workingMine >= 1 { return "\(who) · \(a.workingMine) working" }
      return who + " · all quiet"
    }
    if a.others >= 1 {
      let running = a.others == 1 ? "1 agent running" : "\(a.others) agents running"
      if a.waitingOthers >= 1 { return running + " · " + needYou(a.waitingOthers) }
      return running + " · none on your list"
    }
    return "No agents running"
  }

  /// Podpowiedź pod nagłówkiem: działają tylko agenci spoza listy (pierwszy widok testera: Notch only, bez wtyczki).
  public static func hint(_ i: StatusMenuInput) -> String? {
    i.daemon == .running && i.agents.mine == 0 && i.agents.others >= 1 ? pinHint : nil
  }

  public static let pinHint = WidgetFollowCopy.hint

  static func needYou(_ n: Int) -> String { n == 1 ? "1 needs you" : "\(n) need you" }

  /// „Sounds: Off” / „Sounds: On” (klik przełącza).
  public static func soundsTitle(on: Bool) -> String { on ? "Sounds: On" : "Sounds: Off" }

  /// Stary demon (skupienie tabów): od FOLLOW §2.5 ten sam tytuł co Follow — „Following: None / Main, Docs / 3”.
  public static func focusTitle(_ names: [String]) -> String { WidgetFollowCopy.menuTitle(names) }

  public static let focusLead = WidgetFollowCopy.menuLead
  public static let clearFocus = WidgetFollowCopy.unfollowAll
  public static let restartService = "Restart Agents Service"
  public static let restartForMode = "Restart to Apply Mode"
  public static let showGuide = HowItWorksCopy.menuItem
  public static let setupMac = SetupCopy.menuItem
  public static let healthCheck = "Health Check…"
  public static let checkUpdates = "Check for Updates…"
  public static let help = "Help"
  public static let setUp = HubCopy.menuItem
  public static func learning(_ p: Int) -> String { HubCopy.menuLearning(p) }
  public static let notesReady = HubCopy.menuNotesReady
  public static let askClaude = "Talk to the modularOS guide…"
  /// Tekst pola przewodnika z tej pozycji (edytowalny; Enter przy nim nic nie robi, rusza tylko „Start”). Skill
  /// przewodnika rozpoznaje po nim rozmowę z menu: jedno pytanie, bez pierwszej konfiguracji.
  public static let askClaudePrompt = "/" + AgentGuideSkill.name + " I want to talk to the modularOS guide."
  public static let glaukaDesk = "Agent Gallery…"
  public static func perspectiveTitle(_ active: String) -> String { "Perspective: \(active)" }
  /// „Hide Glauka ⌥G” — skrót pokaż/schowaj w tytule (nil = skrót wyłączony).
  public static func glaukaTitle(hidden: Bool, key: String?) -> String {
    let base = hidden ? "Show Glauka" : "Hide Glauka"
    guard let k = key, !k.isEmpty else { return base }
    return base + " " + k
  }

  public static func moreWaiting(_ n: Int) -> String { "+\(n) more waiting" }

  /// „1 decision waiting” / „N decisions waiting” (`pending`: pytania i zgody hooków trzymane przez demona).
  public static func pendingRequests(_ n: Int) -> String {
    n == 1 ? "1 decision waiting" : "\(n) decisions waiting"
  }

  /// „Update modularOS… · 3 changes”.
  public static func updateAppTitle(_ changes: Int?) -> String { GitUpdateCopy.menuTitle(changes: changes) }
  /// „Restart to update · 12 changes” i zdanie pod nim (makieta akt-tryb B: „Ready · … · takes about 10 seconds”).
  public static func restartToUpdateTitle(_ changes: Int?) -> String { BackgroundUpdateCopy.restartMenuTitle(changes: changes) }
  public static let restartToUpdateSentence = "Built and checked. Restarting takes a few seconds."
  public static func preparingTitle(_ changes: Int?) -> String {
    guard let n = changes, n > 0 else { return BackgroundUpdateCopy.preparingMenu }
    return BackgroundUpdateCopy.preparingMenu + " · " + (n == 1 ? "1 change" : "\(n) changes")
  }
  public static let prepareFailedTitle = BackgroundUpdateCopy.failedMenuTitle

  /// Tytuł agenta: nazwa do 36 znaków (dłuższa: 35 + „…”); pusta → „Agent”.
  public static func agentTitle(_ name: String) -> String {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return n.isEmpty ? "Agent" : clip(n, 36)
  }

  public static func agentSentence(_ ask: MenuAsk) -> String {
    switch ask {
    case .permission: return "Asks for permission"
    case .question: return "Asks a question"
    case .waiting: return "Waiting for you"
    }
  }

  /// „Install Update X.Y.Z…” (bez wersji: „Install Update…”).
  public static func installUpdateTitle(_ version: String?) -> String {
    guard let v = version, !v.isEmpty else { return "Install Update…" }
    return "Install Update \(v)…"
  }

  /// Wiersz modułu (nazwa urządzenia zamiast „Module”, bez żargonu „image not confirmed”).
  public static func moduleTitle(_ m: DisplayIndicator) -> String {
    switch m {
    case .okCompat, .okDirect: return "moduleONE: connected"
    case .unconfirmed: return "moduleONE: connected · check its screen"
    case .absent: return "moduleONE: not connected"
    case .noDriver: return "moduleONE: driver missing — fix…"
    }
  }

  /// Przycięcie do `max` znaków: `max - 1` + „…”.
  static func clip(_ s: String, _ max: Int) -> String {
    s.count > max ? String(s.prefix(max - 1)) + "…" : s
  }
}
