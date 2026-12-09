// Panele okna Ustawień jako dane (DT-19; K0-85, K0-86; artboard `Onb-Ustawienia-modul`): boczna lista sekcji
// i wiersze panelu „moduleONE” (moduł opcjonalny — tu żyje dawny krok 4 kreatora: sterownik ekranu jako osobny
// przycisk, Monitorowanie wejścia, test dotyku; każdy kolejny wiersz wygaszony do spełnienia poprzedniego) oraz panelu „Claude Code” (stan hooków). Okno (`Sources/moduleONE/Settings/`) rysuje wiersze
// tym samym komponentem co onboarding (`OnbRow`). Teksty po angielsku (K0-87). Bez AppKit.
import Foundation

/// Polecenie z panelu Ustawień (wykonawca: `SettingsWindow`).
public enum SettingsCommand: String, Equatable, Sendable {
  case installDriver
  case allowInputMonitoring
  case openInputMonitoringSettings
  case touchTest
  case disconnectModule
  case openStatus
  case updateHooks
  case setupAgain
  /// „Restart to apply” po zmianie trybu aplikacji (UX1 P2).
  case restartForMode
  /// „Show guide” (Settings › Notifications, Settings › Claude Code; WP-ONBOARDING2 §4.2).
  case showGuide
  /// „Setup and permissions…” (Settings › General; WP-ENABLER etap 2): okno „Set Up This Mac” na stronie zgód.
  case openSetup
  // WP-REMOTE PLAN §11: Settings › Remote access. Polecenia dotyczące konkretnego urządzenia albo oczekującego
  // (Revoke, Allow, Deny) niosą cel w `RemoteRow.target`; wykonawca: `RemoteSettingsView` → `RemoteWiring`.
  case remoteToggle, remoteSetPassword, remoteDetect, remoteRevoke, remoteAllow, remoteDeny, remoteUnlock
  case remotePush, remoteReset
}

/// Sekcje bocznej listy (kolejność z artboardu; WP-ONBOARDING2 §4.2: „Notifications” zaraz po „General”).
public enum SettingsSection: String, CaseIterable, Sendable, Identifiable {
  // R3 W2: „Superagent” (tryb auto i kronika Glauki) zaraz po „Voice”.
  // FOLLOW §5: „Customize” zaraz po „General”.
  // F4-APP: „Glauka” (postać, skrót Look, obrazy, nasłuch, komentarze) zaraz po „General”.
  // WP-REMOTE §11: „Remote access” zaraz po „Claude Code”, tylko przy fladze `experimental.remote`.
  // Multiplayer: zaraz po „Remote access”, tylko przy fladze `experimental.multiplayer` (sama flaga niczego nie
  // włącza; przełącznik żyje w pęku kluczy i zapisuje go gest w tym panelu).
  // Pamięć Glauki: „Models” (model i wysiłek rozmowy i czytania, licznik wywołań) zaraz po „Glauka”.
  // „Plugins” (rejestr dodatków) zaraz przed „About”.
  case general, glauka, models, customize, notifications, voice, superagent, claude, remote, multiplayer, module, plugins,
       about
  public var id: String { rawValue }

  /// Dodatek, od którego zależy sekcja; nil = sekcja bez dodatku.
  public var plugin: PluginID? {
    switch self {
    case .glauka, .models: return .glauka
    case .voice: return .voice
    case .remote: return .phone
    case .multiplayer: return .multiplayer
    default: return nil
    }
  }

  /// Boczna lista (D12): „Superagent” tylko, gdy demon ma `/api/superagent` (tor C2 nie wchodzi do pakietu —
  /// notka „old daemon” u testera wyglądałaby jak błąd). „Remote access” tylko przy `Flags.remote` (WP-REMOTE Z3):
  /// sama flaga niczego nie włącza, odsłania tylko sekcję. `plugins` = stan dodatków (`Plugins.states`): sekcja
  /// dodatku znika, gdy dodatek jest wyłączony; nil = bez filtra dodatków.
  public static func visible(superagent: Bool, remote: Bool = false, multiplayer: Bool = false,
                             plugins: [PluginID: Bool]? = nil) -> [SettingsSection] {
    allCases.filter {
      ($0 != .superagent || superagent) && ($0 != .remote || remote) && ($0 != .multiplayer || multiplayer)
        && (plugins == nil || $0.plugin.map { plugins?[$0] ?? false } ?? true)
    }
  }

  /// Strona paska bocznego, na której sekcja się pokazuje.
  public var page: SettingsPage {
    switch self {
    case .customize: return .notch
    case .general, .module: return .general
    case .notifications: return .notifications
    case .superagent: return .superagent
    case .models, .claude: return .agents
    case .glauka, .voice, .remote, .multiplayer, .plugins: return .plugins
    case .about: return .about
    }
  }

  public var title: String {
    switch self {
    case .general: return "General"
    case .glauka: return "Glauka"
    case .models: return "Models"
    case .customize: return "Customize"
    case .notifications: return "Notifications"
    case .voice: return "Voice"
    case .superagent: return "Superagent"
    case .claude: return "Claude Code"
    case .remote: return "Remote access"
    case .multiplayer: return "Multiplayer"
    case .module: return "Mode & device"
    case .plugins: return "Plugins"
    case .about: return "About"
    }
  }

  /// Nazwa w liście sekcji i w drodze nagłówka okna: małą literą, nazwy własne wielką (Glauka, Claude Code,
  /// Multiplayer).
  public var listName: String {
    switch self {
    case .glauka: return "Glauka"
    case .claude: return "Claude Code"
    case .multiplayer: return "Multiplayer"
    case .module: return "mode & device"
    default: return title.lowercased()
    }
  }
}

/// Pozycje paska bocznego okna Ustawień; dzisiejsze sekcje są ich treścią. Kolejność paska: Notch, Agents, Plugins,
/// General, About. „Superagent” i „Notifications” zostają stronami (sekcje i ich kod żyją dalej), ale pasek boczny
/// ich nie pokazuje (`sidebar`); wiersze Notifications stoją na stronie Notch.
public enum SettingsPage: String, CaseIterable, Sendable, Identifiable {
  case notch, notifications, superagent, agents, plugins, general, about
  public var id: String { rawValue }

  /// Pozycje paska bocznego: wszystkie strony poza „Superagent” i „Notifications”.
  public static let sidebar: [SettingsPage] = allCases.filter { $0 != .superagent && $0 != .notifications }

  public var title: String {
    switch self {
    case .notch: return "Notch"
    case .general: return "General"
    case .notifications: return "Notifications"
    case .superagent: return "Superagent"
    case .agents: return "Agents"
    case .plugins: return "Plugins"
    case .about: return "About"
    }
  }

  /// Sekcje strony w kolejności `SettingsSection.allCases`.
  public var sections: [SettingsSection] { SettingsSection.allCases.filter { $0.page == self } }

  /// Strony z co najmniej jedną widoczną sekcją (te same warunki co `SettingsSection.visible`).
  public static func visible(superagent: Bool, remote: Bool = false, multiplayer: Bool = false,
                             plugins: [PluginID: Bool]? = nil) -> [SettingsPage] {
    let shown = Set(SettingsSection.visible(superagent: superagent, remote: remote, multiplayer: multiplayer,
                                            plugins: plugins))
    return allCases.filter { p in p == .plugins || p.sections.contains(where: shown.contains) }
  }
}

/// Sterownik ekranu modułu (z `UsbDisplayDriverState` + instalacja w toku).
public enum ModuleDriverRow: Equatable, Sendable {
  case installed
  case needsInstall(update: Bool)
  case installing
  /// Instalacja nie wyszła (anulowanie monitu hasła to nie błąd — wraca `needsInstall`).
  case failed
}

public struct ModulePaneInput: Equatable, Sendable {
  public var present: Bool
  public var driver: ModuleDriverRow
  public var inputMonitoring: OnboardingPermissionStatus
  /// Pytaliśmy już o Monitorowanie wejścia (po odmowie: „Open Settings”).
  public var inputMonitoringAsked: Bool

  public init(present: Bool, driver: ModuleDriverRow, inputMonitoring: OnboardingPermissionStatus,
              inputMonitoringAsked: Bool = false) {
    self.present = present
    self.driver = driver
    self.inputMonitoring = inputMonitoring
    self.inputMonitoringAsked = inputMonitoringAsked
  }
}

public enum ModulePane {
  public static let title = "Connect moduleONE"
  public static let optional = "optional"
  public static let lead = "modularOS works fully without it. With moduleONE the board also sits on your desk and answers to touch."
  public static let note = "macOS may ask to quit and reopen modularOS. You land back here."

  public static func driverRow(from state: UsbDisplayDriverState, installing: Bool) -> ModuleDriverRow {
    if installing { return .installing }
    switch state {
    case .installed, .running: return .installed
    case .notInstalled: return .needsInstall(update: false)
    case .outdated: return .needsInstall(update: true)
    }
  }

  /// Wiersze: moduł → sterownik → Monitorowanie wejścia → test dotyku; pierwszy niespełniony aktywny, dalsze wygaszone.
  public static func rows(_ i: ModulePaneInput) -> [OnbRow] {
    var out: [OnbRow] = []
    var blocked = false

    // 1. moduł na USB
    if i.present {
      out.append(OnbRow(id: "module", icon: .module, title: "moduleONE", subtitle: "Connected over USB-C.",
                        trailing: .status("Connected", .ok, dot: true)))
    } else {
      out.append(OnbRow(id: "module", icon: .module, title: "moduleONE",
                        subtitle: "Plug moduleONE into a USB-C port on this Mac.",
                        trailing: .status("Not connected", .neutral, dot: false)))
      blocked = true
    }

    // 2. sterownik ekranu (osobny przycisk, DT-19)
    let dTitle = "Display driver"
    let dPurpose = "Lets macOS draw the board on moduleONE."
    switch i.driver {
    case .installed:
      out.append(OnbRow(id: "driver", icon: .driver, title: dTitle, subtitle: dPurpose,
                        trailing: .status("Installed", .ok, dot: true), look: blocked ? .locked : .normal))
    case .installing:
      out.append(OnbRow(id: "driver", icon: .driver, title: dTitle, subtitle: "macOS asks for your password once.",
                        trailing: .status("Installing…", .neutral, dot: false)))
      blocked = true
    case let .needsInstall(update):
      out.append(OnbRow(id: "driver", icon: .driver, title: dTitle,
                        subtitle: update ? "A newer driver ships with modularOS." : dPurpose,
                        trailing: .button(OnbButton(update ? "Update" : "Install", style: blocked ? .secondary : .primary,
                                                    enabled: !blocked, action: .settings(.installDriver))),
                        look: blocked ? .locked : .normal))
      blocked = true
    case .failed:
      out.append(OnbRow(id: "driver", icon: .driver, title: dTitle,
                        subtitle: "The driver did not install. Try again.", hint: true,
                        trailing: .button(OnbButton("Try again", style: .secondary, enabled: !blocked,
                                                    action: .settings(.installDriver))),
                        look: blocked ? .locked : .normal))
      blocked = true
    }

    // 3. Monitorowanie wejścia
    let imTitle = "Input Monitoring"
    let imPurpose = "So a tap on the module acts as a touch, not a cursor jump."
    let imAllowed = i.inputMonitoring == .allowed
    if imAllowed {
      out.append(OnbRow(id: "inputMonitoring", icon: .keyboard, title: imTitle, subtitle: imPurpose,
                        trailing: .status("Allowed", .ok, dot: true), look: blocked ? .locked : .normal))
    } else {
      let refused = i.inputMonitoring == .denied || i.inputMonitoring == .restricted
        || (i.inputMonitoring == .notAllowed && i.inputMonitoringAsked)
      if refused && !blocked {
        out.append(OnbRow(id: "inputMonitoring", icon: .keyboard, title: imTitle,
                          subtitle: "Turned off for modularOS. In System Settings open Privacy & Security › Input Monitoring and switch modularOS on.",
                          hint: true,
                          trailing: .button(OnbButton("Open Settings", style: .secondary,
                                                      action: .settings(.openInputMonitoringSettings)))))
      } else {
        out.append(OnbRow(id: "inputMonitoring", icon: .keyboard, title: imTitle, subtitle: imPurpose,
                          trailing: .button(OnbButton("Allow", style: blocked ? .secondary : .primary, enabled: !blocked,
                                                      action: .settings(.allowInputMonitoring))),
                          look: blocked ? .locked : .normal))
      }
      blocked = true
    }

    // 4. test dotyku
    out.append(OnbRow(id: "touchTest", icon: .touch, title: "Touch test", subtitle: "Tap three dots on the module.",
                      trailing: .button(OnbButton("Start", style: .secondary, enabled: !blocked,
                                                  action: .settings(.touchTest))),
                      look: blocked ? .locked : .normal))
    return out
  }

  /// „Disconnect moduleONE” tylko przy podłączonym module.
  public static func showsDisconnect(_ i: ModulePaneInput) -> Bool { i.present }
}

/// Panel „Claude Code”: stan hooków (`HooksVerdict` z `HooksMonitor`) jako jeden wiersz z przyciskiem.
public enum ClaudePane {
  public static let title = "Agents"
  public static let lead = "modularOS sees your agents through hooks in Claude Code and Codex."

  /// Krok okna „Get started”, który otwiera przycisk przy hookach w błędzie (`.settings(.openStatus)` w `SettingsWindow`).
  /// Zdanie nazywa tylko okno (tytuł paska okna): ekran kroku nie pokazuje nazwy kroku („N things need you” albo
  /// „Everything works”), a „This Mac” to także strona okna Repair, więc nazwa kroku prowadziłaby do złego okna.
  public static let failedOpens: HubStepID = .thisMac
  public static let failedSentence = "Something is off. " + HubCopy.windowTitle + " shows what and how to fix it."
  public static let failedButton = HubCopy.openAction

  public static func hooksRow(_ v: HooksVerdict?, skipped: Bool) -> OnbRow {
    let t = "Hooks"
    guard let v else {
      return OnbRow(id: "hooks", icon: .terminal, title: t, subtitle: "Checking…",
                    trailing: .status("Checking", .neutral, dot: false))
    }
    switch v.state {
    case .current:
      return OnbRow(id: "hooks", icon: .terminal, title: t, subtitle: "Up to date. Every new session reports to the widget.",
                    trailing: .status("Connected", .ok, dot: true))
    case .outdated:
      return OnbRow(id: "hooks", icon: .terminal, title: t, subtitle: "A newer version ships with modularOS.",
                    trailing: .button(OnbButton("Update Hooks…", style: .primary, action: .settings(.updateHooks))))
    case .missing, .skipped:
      return OnbRow(id: "hooks", icon: .terminal, title: t,
                    subtitle: skipped ? "Skipped during setup. The widget stays empty until they are in."
                      : "Not installed. The widget stays empty until they are in.",
                    trailing: .button(OnbButton("Install Hooks…", style: .primary, action: .settings(.updateHooks))))
    case .failed:
      return OnbRow(id: "hooks", icon: .terminal, title: t,
                    subtitle: failedSentence, hint: true,
                    trailing: .button(OnbButton(failedButton, style: .secondary, action: .settings(.openStatus))))
    }
  }
}

/// Settings › Agents: wiersze „Your prompts” i „What I learned about you”. Zdania powstają wyłącznie ze stanu nauki,
/// który usługa podaje operacją `status` (ta nie dotyka dawnych promptów przed zgodą); przycisk „Open” otwiera
/// istniejący ekran biurka (Your prompts, Vault), a dopóki nauki nie było, prowadzi do Get started.
public enum AgentsLearnPane {
  public enum Target: Equatable, Sendable { case prompts, vault, getStarted }

  public struct Row: Equatable, Sendable {
    public var id: String
    public var title: String
    public var help: String
    public var target: Target
  }

  public static let promptsTitle = "Your prompts"
  public static let learnedTitle = "What I learned about you"
  public static let notChecked = "Not checked yet. Nothing is read until you allow it in Get started."
  public static let promptsNone = "Not read yet. Nothing is read until you allow it in Get started."
  public static let learnedNone = "Nothing yet. Learning starts in Get started, after you allow it."

  static func count(_ n: Int, _ one: String, _ many: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(many)" }

  /// Dawne prompty: ile przeczytano na tym Macu albo że jeszcze nie czytano.
  public static func prompts(_ s: LearnStatus?) -> Row {
    func row(_ help: String, _ t: Target) -> Row { Row(id: "yourPrompts", title: promptsTitle, help: help, target: t) }
    guard let s else { return row(notChecked, .getStarted) }
    if s.phase == .reading, let r = s.reading {
      return row("Reading on this Mac: \(r.done) of \(r.total).", .prompts)
    }
    let read = s.collection.map { ($0.prompts, $0.projects) } ?? s.learned.map { ($0.prompts, $0.projects) }
    if let (n, p) = read, s.consented || s.collection != nil || s.learned != nil {
      return row("\(count(n, "past prompt", "past prompts")) from \(count(p, "project", "projects")), read on this Mac.",
                 .prompts)
    }
    return row(promptsNone, .getStarted)
  }

  /// Notatki z nauki: co powstało, nauka w toku albo że jeszcze jej nie było.
  public static func learned(_ s: LearnStatus?) -> Row {
    func row(_ help: String, _ t: Target) -> Row { Row(id: "learned", title: learnedTitle, help: help, target: t) }
    guard let s else { return row(notChecked, .getStarted) }
    switch s.phase {
    case .building, .paused:
      let b = s.building
      return row(b.map { "Learning now: \($0.done) of \($0.total)." } ?? "Learning now.", .getStarted)
    default: break
    }
    if s.phase == .learned || s.vault?.exists == true {
      guard let v = s.vault, v.exists else { return row("Notes are ready.", .vault) }
      return row("Notes on \(count(v.topics, "topic", "topics")), \(count(v.preferences, "preference", "preferences")) "
                 + "and \(count(v.decisions, "decision", "decisions")).", .vault)
    }
    return row(learnedNone, .getStarted)
  }
}

/// Settings › Agents: wiersz „What your superagent knows” (plik `~/modularOS-guide/superagent.md`, `SuperagentFile`).
/// Jedno zdanie o tym, kiedy plik idzie do modelu, stan pliku bez treści i ścieżka do skopiowania; „Open” otwiera plik
/// w domyślnym edytorze (wykonawca w aplikacji).
public enum SuperagentFilePane {
  public static let title = SuperagentFile.title
  public static let sends = "Notes about you and how you work. The superagent in + sends this file to the model with the prompt it prepares only when you tick “Add context from my other agents” and click Prepare; your guide in Claude Code reads it only when you ask it to open or edit the file."
  public static let shownPath = "~/modularOS-guide/superagent.md"
  public static let missing = "No file yet. Open creates it with a short template."
  public static let empty = "Only the template so far. Write what the superagent should know about you."
  public static let skipped = "modularOS skips this file: it is a link, larger than 256 KB, or not plain text."

  /// Stan po prawej stronie wiersza.
  public static func value(_ s: SuperagentFile.Status) -> String {
    switch s.state {
    case .missing: return "not created"
    case .empty: return "empty"
    case .notes: return "has notes"
    case .skipped: return "skipped"
    }
  }

  /// „changed today”, „changed yesterday”, „changed 3 days ago”.
  public static func changed(_ modified: Date?, now: Date) -> String? {
    guard let m = modified else { return nil }
    let cal = Calendar.current
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: m), to: cal.startOfDay(for: now)).day ?? 0
    switch days {
    case ...0: return "changed today"
    case 1: return "changed yesterday"
    default: return "changed \(days) days ago"
    }
  }

  /// Zdania pod wierszem: stan, potem zdanie o wysyłce, na końcu ścieżka.
  public static func help(_ s: SuperagentFile.Status, now: Date) -> [String] {
    let state: String
    switch s.state {
    case .missing: state = missing
    case .empty: state = empty
    case .skipped: state = skipped
    case .notes:
      let kb = (max(0, s.bytes) + 1023) / 1024
      state = (["Has notes", "\(kb) KB"] + [changed(s.modified, now: now)].compactMap { $0 }).joined(separator: " · ") + "."
    }
    return [state, sends, shownPath]
  }
}

/// Okno Ustawień mówi o superagencie, nie o personie: imię persony w tekstach stron i ustawień dodatków zastępuje
/// „superagent” (na początku zdania i w tytułach wielką literą), a zaimki „she/her” w tych zdaniach — „it/its”.
/// Nazwy w kodzie, w innych oknach i w dokumentach zostają.
public enum SettingsWording {
  static let persona = "Glauka"

  /// Zdanie (opis wiersza, zdania strony).
  public static func sentence(_ s: String) -> String {
    guard s.contains(persona) else { return s }
    var t = s.replacingOccurrences(of: persona + "'s", with: "the superagent's")
      .replacingOccurrences(of: persona + "’s", with: "the superagent’s")
      .replacingOccurrences(of: persona, with: "the superagent")
    t = replace(t, #"\bher(?= (answers|replies|reply|remarks|own|voice|field)\b)"#, "its")
    t = replace(t, #"\bher\b"#, "it")
    t = replace(t, #"\bshe\b"#, "it")
    t = replace(t, #"\bShe\b"#, "It")
    t = replace(t, #"(^|[.!?] )the superagent"#, "$1The superagent")
    return t
  }

  /// Tytuł (nazwa wiersza, strony, sekcji, dodatku): na początku „Superagent”.
  public static func title(_ s: String) -> String {
    guard s.contains(persona) else { return s }
    if s.hasPrefix(persona) { return "Superagent" + sentence(String(s.dropFirst(persona.count))) }
    return sentence(s)
  }

  static func replace(_ s: String, _ pattern: String, _ with: String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
    return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
  }
}
