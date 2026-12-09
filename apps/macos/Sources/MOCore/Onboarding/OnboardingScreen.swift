// Ekran onboardingu jako dane (DT-17, DT-18; K0-88;
// v2: WP-ONBOARDING2 §5 — 10 ekranów, przewodnik z żywą miniaturą widgetu, teksty w `GuideCopy`):
// `OnboardingFlow` (stan kroków) + to, co aplikacja wie o Macu (`OnboardingScreenInfo`: nazwy sesji, nazwa wejścia
// audio, wariant głosu) → `OnboardingScreen` (tytuł, akapit, wiersze, przycisk główny, odnośnik). Okno
// (`Sources/moduleONE/Onboarding/`) tylko to rysuje i oddaje akcje (`OnbAction`) wykonawcy. Dzięki temu teksty
// i przyciski każdego artboardu są przypięte testem (`OnboardingScreenTests`), a widok nie podejmuje decyzji.
//
// Teksty interfejsu po angielsku. Nazwy sesji pochodzą z demona i są pokazywane tylko w oknie
// (nigdy w logu, K0-32). Bez AppKit.
import Foundation

/// Ikona wiersza (rysunek: `OnbGlyph` w aplikacji, ścieżki 1:1 z artboardów).
public enum OnbIcon: String, Sendable, CaseIterable {
  case mic, speech, accessibility, keyboard, terminal, sessions, module, touch, driver, check, warn
}

/// Kolor stanu (tokeny `--green`, `--amber`, `--red`, `--dim`).
public enum OnbTone: String, Sendable {
  case neutral, ok, waiting, bad
}

public enum OnbButtonStyle: String, Sendable {
  case primary, secondary
}

/// Co robi przycisk albo odnośnik (wykonawca: `OnboardingController`).
public enum OnbAction: Equatable, Sendable {
  /// Zdarzenie automatu.
  case event(OnboardingEvent)
  /// „Show changes”: diff z ostatniego podglądu (`OnboardingScreen.diff`).
  case showChanges
  /// „Copy”: tekst do schowka (polecenie instalacji, `claude --resume <id>`, „Copy all”).
  case copy(String)
  /// Okno Health Check (demon nie odpowiada).
  case openStatus
  /// „Change ↗”: Ustawienia systemowe › Dźwięk › Wejście.
  case changeInput
  /// Akcja wariantu głosu (`VoiceSummaryAction`: pobranie modelu, zgoda serwerów Apple).
  case voice(VoiceSummaryAction)
  /// Polecenie panelu Ustawień (`SettingsCommand`).
  case settings(SettingsCommand)
  /// Ekran „Better voice (optional)” (GLOS, `VoicePane.swift`).
  case betterVoice(BetterVoiceAction)
  /// Przewodnik `sources`: „Connect…” — karta hooków w Health Check (`StatusMenu.updateHooks`).
  case connectHooks
  /// Przewodnik `notify`: prawdziwy przełącznik dźwięku (`AppModeWiring.setSounds`).
  case sounds(Bool)
  /// Przewodnik `finish`: prawdziwy wybór trybu (`AppModeWiring.setMode`).
  case mode(AppMode)
  /// Ustawienia na sekcji o tym `rawValue` (`GuideBridge.openSettings`), np. „More in Settings › Notifications”.
  case openSettingsSection(String)
}

public struct OnbButton: Equatable, Sendable {
  public var label: String
  public var style: OnbButtonStyle
  public var enabled: Bool
  public var action: OnbAction

  public init(_ label: String, style: OnbButtonStyle = .primary, enabled: Bool = true, action: OnbAction) {
    self.label = label
    self.style = style
    self.enabled = enabled
    self.action = action
  }
}

/// Prawa strona wiersza: stan („● Allowed”, „Skipped”), przycisk albo nic.
public enum OnbTrailing: Equatable, Sendable {
  case none
  case status(String, OnbTone, dot: Bool)
  case button(OnbButton)
}

/// Wygląd wiersza: zwykły, wygaszony do nadania poprzedniego (`.lock`, 40%), pominięty (`.skip`, 55%).
public enum OnbRowLook: String, Sendable {
  case normal, locked, skipped
}

public struct OnbRow: Equatable, Sendable, Identifiable {
  public var id: String
  public var icon: OnbIcon
  public var title: String
  /// Szary znacznik obok tytułu (wersja `claude`).
  public var chip: String?
  public var subtitle: String
  /// Podpowiedź do zrobienia (jaśniejszy tekst, `.s.hint`).
  public var hint: Bool
  public var trailing: OnbTrailing
  public var look: OnbRowLook

  public init(id: String, icon: OnbIcon, title: String, chip: String? = nil, subtitle: String, hint: Bool = false,
              trailing: OnbTrailing = .none, look: OnbRowLook = .normal) {
    self.id = id
    self.icon = icon
    self.title = title
    self.chip = chip
    self.subtitle = subtitle
    self.hint = hint
    self.trailing = trailing
    self.look = look
  }
}

/// Wiersz wariantu głosu pod falą (gdy na tym Macu głos nie działa od ręki).
public struct OnbVoiceNote: Equatable, Sendable {
  public var text: String
  public var action: OnbButton?

  public init(text: String, action: OnbButton? = nil) {
    self.text = text
    self.action = action
  }
}

/// Komunikat z kółkiem (`.big` z `Onb-3-polaczony`): pogrubiony początek + zdanie, opcjonalny przycisk.
public struct OnbMessage: Equatable, Sendable {
  public var tone: OnbTone
  public var bold: String
  public var text: String
  public var button: OnbButton?

  public init(tone: OnbTone, bold: String, text: String, button: OnbButton? = nil) {
    self.tone = tone
    self.bold = bold
    self.text = text
    self.button = button
  }
}

/// Wiersz „Hooks are in” (`Onb-3-restart`): nazwa sesji (pełna w podpowiedzi), skrót polecenia na wierszu
/// i pełne polecenie do skopiowania (`OnboardingResume.command`).
public struct OnbRestartRow: Equatable, Sendable, Identifiable {
  public var id: String { "\(index)" }
  public var index: Int
  public var name: String
  /// Kopiowane przez „Copy” (i pokazywane w podpowiedzi).
  public var command: String
  /// Tekst na wierszu (skrót identyfikatora).
  public var display: String

  public init(index: Int, name: String, command: String, display: String? = nil) {
    self.index = index
    self.name = name
    self.command = command
    self.display = display ?? command
  }
}

/// Lista „Hooks are in” (ONB3): przy więcej niż `collapsedLimit` sesjach zwinięta do pierwszych czterech
/// z „Show all”; rozwinięta przewija się w oknie (stała wysokość, stopka zawsze widoczna). „Copy all” = wszystkie
/// polecenia z `cd` (`OnboardingResume.copyAll`), tylko przy więcej niż jednej sesji.
public struct OnbRestartList: Equatable, Sendable {
  public static let collapsedLimit = 4
  public var rows: [OnbRestartRow]
  /// Tekst „Copy all” (nil = jedna sesja albo żadna).
  public var copyAll: String?

  public init(rows: [OnbRestartRow], copyAll: String? = nil) {
    self.rows = rows
    self.copyAll = copyAll
  }

  public var collapsible: Bool { rows.count > OnbRestartList.collapsedLimit }

  /// Wiersze widoczne bez przewijania listy w zależności od „Show all”.
  public func visible(expanded: Bool) -> [OnbRestartRow] {
    expanded || !collapsible ? rows : Array(rows.prefix(OnbRestartList.collapsedLimit))
  }

  /// Odnośnik pod listą: „Show all 15” / „Show fewer” (nil = nie ma czego zwijać).
  public func toggleLabel(expanded: Bool) -> String? {
    guard collapsible else { return nil }
    return expanded ? "Show fewer" : "Show all \(rows.count)"
  }
}

/// Treść środka ekranu.
public enum OnbBody: Equatable, Sendable {
  /// „Better voice (optional)”: klucz ElevenLabs, test głosu, przełącznik superagenta (GLOS).
  case betterVoice(VoiceKeyPane)
  /// Wiersze (krok 1, krok 3 przed zapisem).
  case rows([OnbRow])
  /// Test mikrofonu: wejście audio, cisza (wskazówki zamiast fali), wariant głosu.
  case mic(device: String, silent: Bool, voice: OnbVoiceNote?)
  /// Polecenie do skopiowania (`Onb-3-brak`).
  case command(String)
  case message(OnbMessage)
  case restart(OnbRestartList)
  /// Ekran przewodnika: scena z żywą miniaturą widgetu (`GuideStage`) i to, co pod nią.
  case guide(GuideBody)
}

/// Klocek pod sceną przewodnika (kolejność = kolejność na ekranie).
public enum GuideExtra: Equatable, Sendable {
  /// Legenda kolorów kropek (`welcome`).
  case legend
  /// Notka z ikoną (`OnbNote`), np. ekran bez wcięcia.
  case note(String)
  /// Prawdziwe wiersze stanu (`sources`: hooki i plugin).
  case rows([OnbRow])
  /// Jedno zdanie 14 pt.
  case sentence(String)
  /// Prawdziwy przełącznik `Sounds` z podpisem (`notify`).
  case sounds(on: Bool)
  /// Cichy odnośnik.
  case link(OnbButton)
  /// Prawdziwy wybór trybu (`finish`) i zdanie o restarcie.
  case modes(selected: AppMode, restart: Bool)
}

public struct GuideBody: Equatable, Sendable {
  public var scene: GuideScene
  /// Wiersz „◦ Try it: …” pod sceną (nil = scena tylko do oglądania).
  public var tryIt: String?
  /// Cichy odnośnik w tej samej linii co „Try it”, z prawej (`notify`: „More in Settings › Notifications”).
  public var tryLink: OnbButton?
  public var extras: [GuideExtra]
  /// Ekran z wcięciem (scena działa także bez niego; `welcome` dokłada wtedy notkę).
  public var hasNotch: Bool
  /// Co jest podłączone na tym Macu — scena pokazuje wariant, który użytkownik naprawdę zobaczy.
  public var setup: GuideSetup

  public init(scene: GuideScene, tryIt: String? = nil, tryLink: OnbButton? = nil, extras: [GuideExtra] = [],
              hasNotch: Bool = true, setup: GuideSetup = GuideSetup()) {
    self.scene = scene
    self.tryIt = tryIt
    self.tryLink = tryLink
    self.extras = extras
    self.hasNotch = hasNotch
    self.setup = setup
  }
}

/// Jeden ekran okna onboardingu.
public struct OnboardingScreen: Equatable, Sendable {
  public var step: OnboardingStep
  /// Strzałka wstecz aktywna (krok 1: wygaszona, `.back.off`).
  public var canGoBack: Bool
  public var title: String
  public var lead: String
  public var body: OnbBody
  /// Szary akapit pod treścią (`.small`).
  public var small: String?
  /// Odnośnik pod `small` (cofnięcie hooków zapisanych w tym onboardingu).
  public var smallLink: OnbButton?
  /// Notka z ikoną odświeżenia nad przyciskiem (`.note`, krok 1).
  public var note: String?
  public var primary: OnbButton
  /// Odnośnik pod przyciskiem (`.link`).
  public var link: OnbButton?
  /// Diff do „Show changes” (nil = brak podglądu).
  public var diff: String?
  /// Numer ekranu w trybie i liczba ekranów (nil = pozycja w pełnej sekwencji / 10 ekranów).
  public var position: Int? = nil
  public var total: Int? = nil

  /// Liczba wypełnionych segmentów paska postępu (bieżący włącznie).
  public var progress: Int { position ?? step.order + 1 }
  /// Liczba segmentów paska (10 w trybie `full`, 7 w trybie `guide`).
  public var segments: Int { total ?? OnboardingStep.allCases.count }
  /// Licznik „5 of 10” po prawej stronie paska.
  public var counter: String { GuideCopy.counter(progress, segments) }
}

/// Co aplikacja wie poza automatem.
public struct OnboardingScreenInfo: Equatable, Sendable {
  /// Działające sesje (`/api/agents?monitor=1`, `OnboardingSessions`): nazwa, identyfikator, folder; tylko do okna.
  public var sessions: [OnboardingSession]
  /// Nazwa wejścia audio (`AVCaptureDevice.default(for: .audio)?.localizedName`).
  public var micName: String?
  /// Wariant głosu z `VoiceCapability.describe` (nil = jeszcze nie wiadomo).
  public var voice: VoiceSummary?
  /// Przewodnik `sources`: hooki aktualne (`HooksMonitor`), nil = jeszcze nie wiadomo.
  public var hooksConnected: Bool?
  /// Przewodnik `sources`: liczba tabów pluginu Obsidiana (`tabs` w `/api/agents`), nil = plugin niepodłączony.
  public var pluginTabs: Int?
  /// Pierwsza odpowiedź `/api/agents` już przyszła (do tego czasu brak `pluginTabs` nie znaczy „bez pluginu”).
  public var agentsRead: Bool
  /// Przewodnik `notify` i `finish`: dźwięk, reguły powiadomień, tryb aplikacji i czy jego zmiana czeka na restart.
  public var soundsOn: Bool
  public var rules: NotificationRules
  public var mode: AppMode
  public var modeRestart: Bool
  /// Claude Code nie ma na tym Macu (dokument hooków: `claude.path == nil`); nil = jeszcze nie wiadomo.
  public var claudeMissing: Bool?

  public init(sessions: [OnboardingSession] = [], micName: String? = nil, voice: VoiceSummary? = nil,
              hooksConnected: Bool? = nil, pluginTabs: Int? = nil, agentsRead: Bool = false, soundsOn: Bool = false,
              rules: NotificationRules = .defaults, mode: AppMode = .default, modeRestart: Bool = false) {
    self.sessions = sessions
    self.agentsRead = agentsRead
    self.micName = micName
    self.voice = voice
    self.hooksConnected = hooksConnected
    self.pluginTabs = pluginTabs
    self.soundsOn = soundsOn
    self.rules = rules
    self.mode = mode
    self.modeRestart = modeRestart
  }

  public var sessionNames: [String] { sessions.map(\.name) }

  /// Wariant scen przewodnika: hooki nieznane albo aktualne = podłączone; plugin nieznany (przed pierwszą odpowiedzią
  /// demona) = podłączony, potem z `tabs`.
  public var guideSetup: GuideSetup {
    GuideSetup(hooks: hooksConnected != false, plugin: pluginTabs != nil || !agentsRead, codexOnly: claudeMissing == true)
  }
}

public enum OnboardingCopy {
  public static let permissionsTitle = "A few permissions"
  public static let permissionsLead = "One at a time. modularOS listens only after you click the mic."
  public static let relaunchNote = "macOS may ask to quit and reopen modularOS after a switch. Setup picks up right here."
  public static let micTitle = "Say something"
  public static let micLead = "If the bars move, modularOS can hear you."
  /// Mikrofon w trybie Notch only jest opcjonalny: odnośnik pod falą.
  public static let micSkipVoice = "Skip voice"
  public static let micFallbackName = "Built-in Microphone"
  public static let silentTitle = "Nothing is coming in. Usually one of these:"
  public static let silentTips = [
    "The wrong input is picked. Use Change and choose the one you speak into.",
    "Another app holds the mic: a call, a browser tab, a recorder.",
    "The headset is muted on its own button.",
  ]
  public static let hooksTitle = "Connect your agents"
  public static let hooksLead = "modularOS sees your agents through hooks in Claude Code and Codex."
  public static let hooksMissingLead = "Claude Code is not on this Mac yet. Paste this into Terminal, then run it once to sign in."
  public static let hooksMissingSmall = "We check again every 3 seconds. This screen moves on by itself."
  public static let hooksSmall = "Adds modularOS entries to ~/.claude/settings.json. Your own hooks stay. You can remove them in Settings."
  public static let hooksSkip = "Skip, the widget stays empty until then"
  public static let restartTitle = "Hooks are in"
  public static let restartLead = "Started before the hooks. Restart each one to see it in the widget."
  public static let restartSmall = "modularOS closes nothing for you. Quit when it suits you, then paste the command."
  /// Akapit przy więcej niż `OnbRestartList.collapsedLimit` sesjach (zwięźle, z liczbą).
  public static func restartLead(count n: Int) -> String {
    n > OnbRestartList.collapsedLimit
      ? "\(n) sessions started before the hooks. Restart each one to see it in the widget." : restartLead
  }
}

extension OnboardingScreen {
  /// Ekran dla bieżącego stanu automatu (z pozycją w trybie, wstecz i „Skip tour” z automatu).
  public static func make(_ flow: OnboardingFlow, info: OnboardingScreenInfo = OnboardingScreenInfo()) -> OnboardingScreen {
    var s: OnboardingScreen
    switch flow.step {
    case .permissions: s = permissions(flow)
    case .microphone: s = microphone(flow, info)
    case .hooks: s = hooks(flow, info)
    case .welcome, .sources, .card, .notify, .focus, .glauka, .finish: s = guide(flow, info)
    }
    s.position = flow.position
    s.total = flow.total
    s.canGoBack = flow.canGoBack
    return s
  }

  // MARK: krok 1

  static func permissions(_ flow: OnboardingFlow) -> OnboardingScreen {
    let rows = flow.permissionRows.compactMap { permissionRow($0, modulePresent: flow.context.modulePresent) }
    return OnboardingScreen(
      step: .permissions, canGoBack: false, title: OnboardingCopy.permissionsTitle, lead: OnboardingCopy.permissionsLead,
      body: .rows(rows), small: nil, smallLink: nil, note: OnboardingCopy.relaunchNote,
      primary: OnbButton("Continue", enabled: flow.canContinue, action: .event(.next)),
      link: flow.offersContinueWithoutVoice
        ? OnbButton("Continue without voice", style: .secondary, action: .event(.continueWithoutVoice)) : nil,
      diff: nil)
  }

  /// Wiersz zgody; `nil` = niepotrzebny na tym Macu (Rozpoznawanie mowy przy silniku bez tej zgody — artboard go nie ma).
  static func permissionRow(_ r: PermissionRow, modulePresent: Bool) -> OnbRow? {
    if case .skipped(.notNeeded) = r.state { return nil }
    // Bez modułu Monitorowanie wejścia nic nie robi — wiersz „Skipped” tylko mylił.
    if case .skipped(.noModule) = r.state { return nil }
    let p = r.permission
    let (icon, title, purpose, pane): (OnbIcon, String, String, String) = {
      switch p {
      case .microphone:
        return (.mic, "Microphone", "So you can talk to Glauka, the built-in voice assistant.", "Microphone")
      case .speechRecognition:
        return (.speech, "Speech Recognition", "Turns what you say into text on this Mac.", "Speech Recognition")
      case .accessibility:
        return (.accessibility, "Accessibility",
                modulePresent ? "Keeps the widget above your windows and stray windows off moduleONE."
                  : "Keeps the widget above your windows.", "Accessibility")
      case .inputMonitoring:
        return (.keyboard, "Input Monitoring", "So a tap on moduleONE acts as a touch, not a cursor jump.", "Input Monitoring")
      }
    }()
    let id = p.rawValue
    switch r.state {
    case .allowed:
      return OnbRow(id: id, icon: icon, title: title, subtitle: purpose, trailing: .status("Allowed", .ok, dot: true))
    case .ask:
      return OnbRow(id: id, icon: icon, title: title, subtitle: purpose,
                    trailing: .button(OnbButton("Allow", style: .primary, action: .event(.allow(p)))))
    case .openSettings:
      let hint = p == .accessibility
        ? "Turn modularOS on in System Settings, then come back."
        : "Turned off for modularOS. In System Settings open Privacy & Security › \(pane) and switch modularOS on."
      return OnbRow(id: id, icon: icon, title: title, subtitle: hint, hint: true,
                    trailing: .button(OnbButton("Open Settings", style: .secondary, action: .event(.allow(p)))))
    case .locked:
      return OnbRow(id: id, icon: icon, title: title, subtitle: purpose,
                    trailing: .button(OnbButton("Allow", style: .secondary, enabled: false, action: .event(.allow(p)))),
                    look: .locked)
    case let .skipped(reason):
      let why: String
      switch reason {
      case .noModule: why = "Only for moduleONE touch. No module connected, so we skip it."
      case .voiceDeclined: why = "Voice is off for now. You can turn it on later in Settings."
      case .notNeeded: why = purpose
      }
      return OnbRow(id: id, icon: icon, title: title, subtitle: why, trailing: .status("Skipped", .neutral, dot: false),
                    look: .skipped)
    }
  }

  // MARK: krok 2

  static func microphone(_ flow: OnboardingFlow, _ info: OnboardingScreenInfo) -> OnboardingScreen {
    let silent = flow.mic == .silent
    var voice: OnbVoiceNote?
    if let v = info.voice, v.variant != .deviceReady {
      voice = OnbVoiceNote(text: v.text(language: "en"),
                           action: v.action.flatMap { a in
                             v.actionLabel(language: "en").map { OnbButton($0, style: .secondary, action: .voice(a)) }
                           })
    }
    let name = (info.micName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
    return OnboardingScreen(
      step: .microphone, canGoBack: true, title: OnboardingCopy.micTitle, lead: OnboardingCopy.micLead,
      body: .mic(device: name ?? OnboardingCopy.micFallbackName, silent: silent, voice: voice), small: nil,
      smallLink: silent ? nil : OnbButton(OnboardingCopy.micSkipVoice, style: .secondary, action: .event(.micSkip)),
      note: nil,
      primary: OnbButton("The bars move", action: .event(.micHeard)),
      link: silent ? OnbButton("Skip, set up voice later", style: .secondary, action: .event(.micSkip))
        : OnbButton("Nothing moves", style: .secondary, action: .event(.micNothing)),
      diff: nil)
  }

  // MARK: krok 3

  static func hooks(_ flow: OnboardingFlow, _ info: OnboardingScreenInfo) -> OnboardingScreen {
    var s = OnboardingScreen(
      step: .hooks, canGoBack: true, title: OnboardingCopy.hooksTitle, lead: OnboardingCopy.hooksLead,
      body: .rows(hooksRows(flow.hooks.claude, info.sessionNames)), small: OnboardingCopy.hooksSmall, smallLink: nil,
      note: nil, primary: OnbButton("Install hooks", enabled: false, action: .event(.installHooks)), link: nil, diff: nil)
    let skip = OnbButton(OnboardingCopy.hooksSkip, style: .secondary, action: .event(.skipHooks))
    let undo = flow.canUndo ? OnbButton("Remove the hooks again", style: .secondary, action: .event(.undo)) : nil

    switch flow.state(of: .hooks) {
    case .locked, .checking, .skipped:
      s.primary.label = flow.hooks.claude == .unknown ? "Checking…" : "Install hooks"

    case .working:
      s.primary.label = "One moment…"

    case let .blocked(.needsClaude(hint)):
      s.lead = OnboardingCopy.hooksMissingLead
      s.body = .command(hint)
      s.small = OnboardingCopy.hooksMissingSmall
      s.primary = OnbButton("Continue", enabled: false, action: .event(.next))
      s.link = skip

    case .blocked(.daemonDown):
      s.body = .message(OnbMessage(
        tone: .waiting, bold: "modularOS is not running in the background.",
        text: "Without it we can't look for Claude Code. Health Check shows why.",
        button: OnbButton("Open Health Check", style: .secondary, action: .openStatus)))
      s.small = nil
      s.primary = OnbButton("Continue", enabled: false, action: .event(.next))
      s.link = skip

    case let .needsAction(.installHooks(_, diff)):
      s.primary = OnbButton("Install hooks", action: .event(.installHooks))
      s.link = OnbButton("Show changes", style: .secondary, action: .showChanges)
      s.diff = diff

    case let .needsAction(.runHint(_, message)):
      s.body = .message(OnbMessage(
        tone: .waiting, bold: "Another copy of these hooks is in the way.",
        text: message ?? "modularOS can remove that copy first, then add its own."))
      s.primary = OnbButton("Fix it", action: .event(.runHint))
      s.link = skip

    case let .needsAction(.confirmHint(_, diff)):
      s.body = .message(OnbMessage(
        tone: .waiting, bold: "Ready to fix.", text: "modularOS removes the old copy, then adds its own hooks."))
      s.primary = OnbButton("Apply fix", action: .event(.runHint))
      s.link = OnbButton("Show changes", style: .secondary, action: .showChanges)
      s.diff = diff

    case let .needsAction(.confirmUndo(_, diff)):
      s.body = .message(OnbMessage(
        tone: .waiting, bold: "Remove the hooks?", text: "Your own hooks stay. Sessions stop showing in the widget."))
      s.small = nil
      s.primary = OnbButton("Remove hooks", action: .event(.undo))
      s.link = OnbButton("Show changes", style: .secondary, action: .showChanges)
      s.diff = diff

    case .needsAction(.restartSessions):
      s.title = OnboardingCopy.restartTitle
      s.lead = OnboardingCopy.restartLead(count: info.sessions.count)
      s.body = .restart(restartList(info.sessions))
      s.small = OnboardingCopy.restartSmall
      s.smallLink = undo
      s.primary = OnbButton("Continue", action: .event(.next))
      s.link = OnbButton("Later", style: .secondary, action: .event(.next))

    case .needsAction:
      break                                                            // akcje kroków 1–2 nie trafiają tutaj

    case .ok:
      let n = info.sessions.count
      let text: String
      if flow.hooks.alreadyConnected {
        text = n > 0 ? "Hooks are up to date and all \(n) \(n == 1 ? "session reports" : "sessions report")."
          : "Hooks are up to date. New sessions show up in the widget."
      } else {
        text = "New sessions show up in the widget."
      }
      s.body = .message(OnbMessage(tone: .ok, bold: flow.hooks.alreadyConnected ? "Already connected." : "Hooks are in.",
                                   text: text))
      s.small = nil
      s.smallLink = undo
      s.primary = OnbButton("Continue", action: .event(.next))

    case let .failed(f):
      s.body = .message(OnbMessage(tone: .bad, bold: "That didn't work.", text: failureText(f)))
      s.small = nil
      s.primary = OnbButton("Try again", action: .event(.start))
      s.link = skip
    }
    return s
  }

  /// Lista „Hooks are in”: polecenie wznowienia każdej sesji po identyfikatorze, w jej folderze (ONB3).
  public static func restartList(_ sessions: [OnboardingSession]) -> OnbRestartList {
    let rows = sessions.enumerated().map {
      OnbRestartRow(index: $0.offset, name: $0.element.name, command: OnboardingResume.command($0.element),
                    display: OnboardingResume.display($0.element))
    }
    return OnbRestartList(rows: rows, copyAll: sessions.count > 1 ? OnboardingResume.copyAll(sessions) : nil)
  }

  static func hooksRows(_ claude: OnboardingClaude, _ sessions: [String]) -> [OnbRow] {
    let c: OnbRow
    switch claude {
    case let .found(version, minOk):
      let old = minOk == false
      c = OnbRow(id: "claude", icon: .terminal, title: "Claude Code", chip: version,
                 subtitle: old ? "Older than modularOS needs. Run claude update in Terminal." : "Installed on this Mac.",
                 hint: old, trailing: .status(old ? "Update" : "Found", old ? .waiting : .ok, dot: true))
    case .missing:
      c = OnbRow(id: "claude", icon: .terminal, title: "Claude Code", subtitle: "Not on this Mac yet.",
                 trailing: .status("Missing", .waiting, dot: true))
    case .unknown:
      c = OnbRow(id: "claude", icon: .terminal, title: "Claude Code", subtitle: "Looking on this Mac.",
                 trailing: .status("Checking", .neutral, dot: false))
    }
    return [c, sessionsRow(sessions)]
  }

  static func sessionsRow(_ sessions: [String]) -> OnbRow {
    let n = sessions.count
    let title = n == 0 ? "No sessions running" : n == 1 ? "1 session running" : "\(n) sessions running"
    var sub: String
    if n == 0 {
      sub = "Start one any time. It shows up in the widget."
    } else {
      let shown = sessions.prefix(4)
      sub = shown.joined(separator: " · ")
      if n > shown.count { sub += " · \(n - shown.count) more" }
    }
    return OnbRow(id: "sessions", icon: .sessions, title: title, subtitle: sub)
  }

  static func failureText(_ f: OnboardingFailure) -> String {
    switch f {
    case .changedTwice:
      return "~/.claude/settings.json kept changing while we wrote it. Close other setup tools and try again."
    case let .hooks(_, message):
      return message ?? "The hooks could not be written."
    case .cli:
      return "The modularOS helper did not answer."
    }
  }

  // MARK: przewodnik (WP-ONBOARDING2 §5.4)

  static func guide(_ flow: OnboardingFlow, _ info: OnboardingScreenInfo) -> OnboardingScreen {
    let notch = flow.hasNotch != false
    let next = OnbButton(GuideCopy.next, action: .event(.next))
    let skip = flow.offersSkipTour ? OnbButton(GuideCopy.skipTour, style: .secondary, action: .event(.skipTour)) : nil
    func screen(_ title: String, _ lead: String, _ body: GuideBody, primary: OnbButton? = nil,
                link: OnbButton? = nil) -> OnboardingScreen {
      OnboardingScreen(step: flow.step, canGoBack: flow.canGoBack, title: title, lead: lead, body: .guide(body),
                       small: nil, smallLink: nil, note: nil, primary: primary ?? next, link: link ?? skip, diff: nil)
    }
    let setup = info.guideSetup
    switch flow.step {
    case .welcome:
      let full = flow.mode == .full
      var extras: [GuideExtra] = [.legend]
      if !notch { extras.append(.note(GuideCopy.welcomeNoNotch)) }
      return screen(GuideCopy.welcomeTitle, GuideCopy.welcomeLead,
                    GuideBody(scene: .welcome, extras: extras, hasNotch: notch, setup: setup),
                    primary: full ? OnbButton(GuideCopy.setItUp, action: .event(.next)) : next,
                    link: full ? OnbButton(GuideCopy.later, style: .secondary, action: .event(.later)) : skip)
    case .sources:
      return screen(GuideCopy.sourcesTitle, setup.plugin ? GuideCopy.sourcesLead : GuideCopy.sourcesLeadNoPlugin,
                    GuideBody(scene: .sources, extras: [.rows(sourcesRows(info))], hasNotch: notch, setup: setup))
    case .card:
      // Pinezka mieszka tutaj: bez pluginu agent jest pod Others, więc „Try it” zaczyna od niej.
      return screen(setup.codexOnly ? GuideCopy.cardTitleCodex : GuideCopy.cardTitle,
                    setup.codexOnly ? GuideCopy.cardLeadCodex : GuideCopy.cardLead,
                    GuideBody(scene: .card, tryIt: setup.plugin ? GuideCopy.cardTry : GuideCopy.cardTryNoPlugin,
                              extras: [.sentence(GuideCopy.cardPin)], hasNotch: notch, setup: setup))
    case .notify:
      // Jedna rzecz: dzwonek i próg tury; pod sceną tylko prawdziwy przełącznik dźwięku, odnośnik w linii „Try it”.
      return screen(GuideCopy.notifyTitle, GuideCopy.notifyLead(info.rules),
                    GuideBody(scene: .notify, tryIt: GuideCopy.notifyTry,
                              tryLink: OnbButton(GuideCopy.notifyMore, style: .secondary,
                                                 action: .openSettingsSection("notifications")),
                              extras: [.sounds(on: info.soundsOn)], hasNotch: notch, setup: setup))
    case .focus:
      return screen(GuideCopy.focusTitle, GuideCopy.focusLead,
                    GuideBody(scene: .focus, tryIt: GuideCopy.focusTry, hasNotch: notch, setup: setup))
    case .glauka:
      return screen(GuideCopy.glaukaTitle, GuideCopy.glaukaLead,
                    GuideBody(scene: .glauka, tryIt: GuideCopy.glaukaTry, extras: [.sentence(GuideCopy.glaukaSentence)],
                              hasNotch: notch, setup: setup))
    case .finish:
      // Wybór trybu tylko przy wykrytym module (albo gdy tryb już nie jest „Notch only”): build bez sterownika nie
      // obsłuży `moduleONE` ani `Test board`, a ostatni ekran ma mówić jedną rzecz. Reszta zostaje w Settings.
      let modes = flow.context.modulePresent || info.mode != .notchOnly
      var s = screen(GuideCopy.finishTitle, GuideCopy.finishLead,
                     GuideBody(scene: .finish, extras: modes ? [.modes(selected: info.mode, restart: info.modeRestart)] : [],
                               hasNotch: notch, setup: setup),
                     primary: OnbButton(GuideCopy.done, action: .event(.next)))
      s.link = notch ? OnbButton(GuideCopy.showInNotch, style: .secondary, action: .event(.showInNotch)) : nil
      return s
    case .permissions, .microphone, .hooks:
      return permissions(flow)                                         // nie trafia tutaj (make rozdziela)
    }
  }

  /// `sources`: prawdziwe wiersze stanu hooków i pluginu Obsidiana.
  static func sourcesRows(_ info: OnboardingScreenInfo) -> [OnbRow] {
    let hooks: OnbRow
    switch info.hooksConnected {
    case true?:
      hooks = OnbRow(id: "guide.hooks", icon: .terminal, title: GuideCopy.hooksRow, subtitle: GuideCopy.hooksOn,
                     trailing: .status("Connected", .ok, dot: true))
    case false?:
      hooks = OnbRow(id: "guide.hooks", icon: .terminal, title: GuideCopy.hooksRow, subtitle: GuideCopy.hooksOff, hint: true,
                     trailing: .button(OnbButton("Connect…", style: .secondary, action: .connectHooks)))
    case nil:
      hooks = OnbRow(id: "guide.hooks", icon: .terminal, title: GuideCopy.hooksRow, subtitle: GuideCopy.hooksOn,
                     trailing: .status("Checking", .neutral, dot: false))
    }
    let plugin: OnbRow
    if let n = info.pluginTabs {
      plugin = OnbRow(id: "guide.plugin", icon: .sessions, title: GuideCopy.pluginRow, subtitle: GuideCopy.pluginOn,
                      trailing: .status(GuideCopy.pluginTabs(n), .ok, dot: true))
    } else {
      plugin = OnbRow(id: "guide.plugin", icon: .sessions, title: GuideCopy.pluginRow, subtitle: GuideCopy.pluginOff,
                      trailing: .status("Not connected", .neutral, dot: true))
    }
    return [hooks, plugin]
  }
}

// MARK: - fala testu mikrofonu

/// Fala kroku 2 (`.wave` z `Onb-2`): 57 słupków, środek głośniejszy i jaśniejszy (obwiednia), historia poziomów
/// przesuwa się od prawej. Cisza (`Onb-2-cisza`): same kropki 6 px w kolorze `--faint`.
public struct MicMeter: Equatable, Sendable {
  public static let bars = 57
  public static let minHeight = 6.0
  public static let maxHeight = 96.0
  public private(set) var levels: [Double]

  public init() { levels = Array(repeating: 0, count: MicMeter.bars) }

  /// Nowy poziom 0…1 (wartości spoza zakresu przycięte).
  public mutating func push(_ level: Double) {
    levels.removeFirst()
    levels.append(min(1, max(0, level.isFinite ? level : 0)))
  }

  public mutating func reset() { self = MicMeter() }

  /// Obwiednia 0,35…1: symetryczna, największa w środku (jak przezroczystości na artboardzie).
  public static func envelope(_ i: Int) -> Double {
    let x = Double(i) / Double(bars - 1)                               // 0…1
    let w = 0.5 - 0.5 * cos(2 * Double.pi * x)                         // okno Hanna 0…1…0
    return 0.35 + 0.65 * w
  }

  /// Wysokości słupków w punktach (minimum = kropka).
  public var heights: [Double] {
    levels.enumerated().map { i, l in
      MicMeter.minHeight + (MicMeter.maxHeight - MicMeter.minHeight) * min(1, l * 1.6) * MicMeter.envelope(i)
    }
  }

  /// Krycie słupków (= obwiednia).
  public var opacities: [Double] { (0..<MicMeter.bars).map(MicMeter.envelope) }
}
