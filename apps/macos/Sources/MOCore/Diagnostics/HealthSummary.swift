// Okno „modularOS Health” (WP-ONBOARDING2 §4.1, D7): odpowiedź „czy działa” na pierwszym ekranie. Czyste funkcje:
//   · `HealthSummary.rows` — sekcja „Is it working” (grupa `StatusGroup.health`, stałe identyfikatory `health.*`,
//     dokładnie te wiersze i w tej kolejności co w specyfikacji; `health.device` tylko w trybie urządzenia),
//   · `HealthSummary.verdict` — werdykt z pierwszego wiersza okna (`info` się nie liczy),
//   · `HealthSetup.lines` — sekcja „Your setup” (tylko odczyt, „Change” otwiera sekcję Ustawień).
// Wejście to proste typy zebrane przez aplikację (`Status/StatusModel.swift`) z tych samych źródeł, z których korzystają
// wiersze szczegółów (`StatusRules`): nadzorca, werdykt hooków, Claude Code z `hooks status`/`/api/health`, zgody,
// migawka agentów, ustawienia widgetu i demona. Teksty po angielsku (K0-87), krótkie, bez żargonu.
import Foundation

/// Zgoda systemowa w uproszczeniu Health Check.
public enum HealthPermission: Equatable, Sendable {
  case allowed, notAsked, denied
  /// Mikrofon: zgoda jest, ale Mac nie ma żadnego wejścia audio (jedyny mikrofon odłączony).
  case noDevice

  /// Mikrofon z tego samego źródła co dyktowanie i `VoiceInfo` (`Permissions.micAccess`): brak urządzenia przed zgodą.
  public static func from(mic: MicAccess) -> HealthPermission {
    switch mic {
    case .granted: return .allowed
    case .undetermined: return .notAsked
    case .denied: return .denied
    case .absent: return .noDevice
    }
  }

  public static func from(_ s: OnboardingPermissionStatus) -> HealthPermission {
    switch s {
    case .allowed: return .allowed
    case .denied, .restricted: return .denied
    default: return .notAsked
    }
  }
}

/// Claude Code na tym Macu.
public enum HealthClaude: Equatable, Sendable {
  case checking
  case missing
  case installed(version: String)
  case tooOld(version: String)
}

/// Widget przy wcięciu.
public enum HealthWidget: Equatable, Sendable { case on, noNotch, off }

/// Usługa agentów (demon) w Health Check.
public enum HealthService: Equatable, Sendable {
  case running
  case starting
  case stopped
  case portTaken(port: Int)

  /// Stan nadzorcy → wiersz (nil = tryb deweloperski bez nadzorcy: wynik `/api/health`).
  public static func from(_ s: SupervisorState?, reachable: Bool) -> HealthService {
    guard let s else { return reachable ? .running : .stopped }
    switch s {
    case .running: return .running
    case .starting, .restarting, .unhealthy: return .starting
    case .stopping, .stopped, .fault, .foreign: return .stopped
    case let .portConflict(h): return .portTaken(port: h.port)
    }
  }
}

public struct HealthInput: Equatable, Sendable {
  public var service: HealthService
  public var claude: HealthClaude
  /// nil = hooków jeszcze nie sprawdzono.
  public var hooks: HooksState?
  /// Ostatnie zdarzenie hooków (tekst godziny); nil = bez zdarzeń.
  public var hooksLastEvent: String?
  /// Automatyzacja Terminala (skok do terminala).
  public var automation: HealthPermission
  /// Taby pluginu Obsidiana; nil = plugin niepodłączony.
  public var pluginTabs: Int?
  public var widget: HealthWidget
  public var microphone: HealthPermission
  public var cloudVoice: Bool
  /// Wiersz modułu tylko w trybie urządzenia (nil = poza nim).
  public var device: DisplayIndicator?
  /// Wiersz „This Mac” z werdyktem okna Setup (WP-ENABLER etap 2, D-3); nil = bez wiersza.
  public var thisMac: SetupHealthLine?
  /// Pliki stanu usługi, do których zmiany nie trafiają (`HealthStores.unsaved`); puste = bez wiersza.
  public var unsaved: [String]

  public init(service: HealthService = .running, claude: HealthClaude = .checking, hooks: HooksState? = nil,
              hooksLastEvent: String? = nil, automation: HealthPermission = .notAsked, pluginTabs: Int? = nil,
              widget: HealthWidget = .on, microphone: HealthPermission = .notAsked, cloudVoice: Bool = false,
              device: DisplayIndicator? = nil, thisMac: SetupHealthLine? = nil, unsaved: [String] = []) {
    self.service = service
    self.claude = claude
    self.hooks = hooks
    self.hooksLastEvent = hooksLastEvent
    self.automation = automation
    self.pluginTabs = pluginTabs
    self.widget = widget
    self.microphone = microphone
    self.cloudVoice = cloudVoice
    self.device = device
    self.thisMac = thisMac
    self.unsaved = unsaved
  }
}

/// Werdykt (pierwszy wiersz okna).
public struct HealthVerdict: Equatable, Sendable {
  public var level: StatusLevel
  public var text: String

  public init(level: StatusLevel, text: String) {
    self.level = level
    self.text = text
  }
}

public enum HealthSummary {
  public static let title = "modularOS Health"
  public static let isItWorking = "Is it working"
  public static let yourSetup = "Your setup"
  public static let details = "Details for support"
  public static let deepCheck = "Run full check…"
  public static let deepCheckHint = "One short model call. macOS may show a prompt."
  public static let report = "Report"
  public static let refresh = "Refresh"
  public static let restartService = "Restart Agents Service"
  /// Wiersze zależne od usługi (skok do terminala, wtyczka Obsidiana), gdy usługa nie działa: szare, bez naprawy —
  /// okno nie może pokazywać na zielono danych, których bez usługi nie da się sprawdzić.
  public static let needsService = "Can't check until the service runs."
  /// Wiersz głosu, gdy Mac nie ma żadnego mikrofonu.
  public static let noMicrophone = "No microphone found. Connect a microphone."

  public static func rows(_ i: HealthInput) -> [StatusRow] {
    var out: [StatusRow] = []
    func add(_ id: String, _ label: String, _ level: StatusLevel, _ detail: String, _ fix: StatusFix? = nil) {
      out.append(StatusRow(id: "health." + id, group: .health, label: label, level: level, detail: detail, fix: fix))
    }

    switch i.service {
    case .running: add("service", "Agents service", .ok, "Running.")
    case .starting: add("service", "Agents service", .warn, "Starting…")
    case .stopped: add("service", "Agents service", .fail, "Stopped. Nothing reaches the widget until it runs.", .retryDaemon)
    case let .portTaken(p): add("service", "Agents service", .fail, "Port \(p) is taken by another program.", .retryDaemon)
    }

    switch i.claude {
    case .checking: add("claude", "Claude Code", .info, "Checking…")
    case .missing: add("claude", "Claude Code", .info, "Not on this Mac. Glauka and advisors can use Codex instead.", .copyClaudeInstall)
    case let .installed(v): add("claude", "Claude Code", .ok, "Installed, version \(v).")
    case let .tooOld(v): add("claude", "Claude Code", .warn, "Version \(v) is older than modularOS needs. Run claude update.")
    }

    let hooksTitle = "Agent hooks"
    switch i.hooks {
    case nil: add("hooks", hooksTitle, .info, "Checking…")
    case .current?:
      add("hooks", hooksTitle, .ok, i.hooksLastEvent.map { "Connected. Last event \($0)." }
            ?? "Connected. Waiting for the first session.")
    case .outdated?:
      add("hooks", hooksTitle, .warn, "Out of date after an app update. New sessions won't report until you update.", .updateHooks)
    case .missing?: add("hooks", hooksTitle, .warn, "Not installed. The widget stays empty.", .installHooks)
    case .skipped?: add("hooks", hooksTitle, .info, "Skipped during setup.", .installHooks)
    case .failed?: add("hooks", hooksTitle, .fail, "Something is off. Details show what.", .recheckHooks)
    }

    let serviceUp = i.service == .running
    switch i.automation {
    case _ where !serviceUp: add("terminal", "Jump to terminal", .info, needsService)
    case .allowed: add("terminal", "Jump to terminal", .ok, "Clicking an agent opens its Terminal tab.")
    case .notAsked: add("terminal", "Jump to terminal", .info, "macOS will ask the first time you click an agent.")
    case .denied, .noDevice: add("terminal", "Jump to terminal", .warn, "macOS blocks modularOS from controlling Terminal.", .openPrivacySettings)
    }

    if !serviceUp {
      add("obsidian", "Obsidian plugin", .info, needsService)
    } else if let n = i.pluginTabs {
      add("obsidian", "Obsidian plugin", .ok, n == 1 ? "Connected · 1 tab." : "Connected · \(n) tabs.")
    } else {
      add("obsidian", "Obsidian plugin", .info, "Not connected. Optional — agents in Terminal show under Recent.")
    }

    switch i.widget {
    case .on: add("widget", "Widget in the notch", .ok, "On, next to the camera.")
    case .noNotch: add("widget", "Widget in the notch", .info, "This screen has no notch. The widget sits at the top center of the screen instead.")
    case .off: add("widget", "Widget in the notch", .info, "Turned off in Settings.", .enableWidget)
    }

    switch i.microphone {
    case .allowed: add("voice", "Voice", .ok, i.cloudVoice ? "Microphone allowed. Cloud voice." : "Microphone allowed. Mac voice.")
    case .notAsked: add("voice", "Voice", .info, "Off. Allow the microphone to talk to Glauka.", .openPrivacySettings)
    case .denied: add("voice", "Voice", .warn, "Microphone is blocked for modularOS.", .openPrivacySettings)
    case .noDevice: add("voice", "Voice", .warn, noMicrophone)
    }

    if let d = i.device {
      switch d {
      case .okCompat, .okDirect: add("device", "moduleONE device", .ok, "Connected, image on.")
      case .unconfirmed: add("device", "moduleONE device", .warn, "Connected, image not confirmed.", .confirmImage)
      case .absent: add("device", "moduleONE device", .info, "Not connected.")
      case .noDriver: add("device", "moduleONE device", .fail, "Driver missing.", .installDriver)
      }
    }
    if !i.unsaved.isEmpty { add("saving", "Saving changes", .warn, notSaving(i.unsaved)) }
    // Jeden wiersz listy kontrolnej (D-3): pełna lista 20 kroków żyje tylko w oknie Setup.
    if let m = i.thisMac {
      add("setup", SetupCopy.thisMacRow, m.level, m.detail, m.level == .info && m.detail == SetupCopy.noEngineShort ? nil : .openSetup)
    }
    return out
  }

  /// `fail` → „modularOS needs a fix”; `warn` → „1 thing / N things need attention”; inaczej „Everything works”.
  public static func verdict(_ rows: [StatusRow]) -> HealthVerdict {
    if rows.contains(where: { $0.level == .fail }) { return HealthVerdict(level: .fail, text: "modularOS needs a fix") }
    let warns = rows.filter { $0.level == .warn }.count
    if warns == 1 { return HealthVerdict(level: .warn, text: "1 thing needs attention") }
    if warns > 1 { return HealthVerdict(level: .warn, text: "\(warns) things need attention") }
    return HealthVerdict(level: .ok, text: "Everything works")
  }

  /// Tytuł przycisku naprawy w sekcji „Is it working”.
  public static func fixTitle(_ f: StatusFix, row id: String) -> String {
    switch f {
    case .retryDaemon: return "Restart"
    case .copyClaudeInstall: return "Copy install command"
    case .updateHooks: return "Update…"
    case .installHooks: return "Install…"
    case .recheckHooks: return "Check again"
    case .enableWidget: return "Turn on"
    case .confirmImage: return "I see the board"
    case .installDriver: return "Install"
    case .openPrivacySettings, .openInputMonitoring, .openLoginItems: return "Open Settings"
    // Otwiera okno „Repair modularOS”: przycisk nosi jego nazwę.
    case .openSetup: return SetupCopy.Classic.openRepair
    default: return "Fix"
    }
  }

  /// Wiersz trybu tylko do odczytu: usługa działa, ale zmian nie zapisuje do tych plików.
  public static func notSaving(_ files: [String]) -> String {
    "Changes are not being saved to \(files.joined(separator: ", ")). They are lost when the service restarts."
  }

  /// „Checked 11:42” obok werdyktu.
  public static func checked(_ clock: String) -> String { "Checked \(clock)" }
}

// MARK: - Your setup

/// Sekcja Ustawień, którą otwiera „Change” (`SettingsSection.rawValue`).
public struct HealthSetupLine: Equatable, Sendable, Identifiable {
  public var id: String
  public var title: String
  public var text: String
  /// nil = bez „Change”.
  public var change: SettingsSection?

  public init(id: String, title: String, text: String, change: SettingsSection? = nil) {
    self.id = id
    self.title = title
    self.text = text
    self.change = change
  }
}

public struct HealthSetupInput: Equatable, Sendable {
  public var mode: AppMode
  public var restartNeeded: Bool
  public var soundsOn: Bool
  /// nil = demon nie odpowiedział (wartości domyślne).
  public var rules: NotificationRules?
  public var bells: Int
  public var focusNames: [String]
  public var mine: Int
  public var others: Int
  /// false = migawki agentów nie ma (usługa stoi, łącze zerwane): liczby, dzwonki i skupienie są nieznane.
  public var agentsKnown: Bool
  public var glauka: Bool
  public var readAloud: Bool
  public var cloudVoice: Bool
  public var nameSet: Bool
  /// Imię właściciela (pokazywane w „You”); puste przy `nameSet == false`.
  public var name: String
  public var language: String
  public var loginItem: Bool
  /// „0.9.0 (41)”.
  public var version: String
  /// Aktualizator wystartował (inaczej „· built locally”).
  public var updaterStarted: Bool
  /// Tekst wiersza aktualizacji (gdy aktualizator działa).
  public var updatesText: String

  public init(mode: AppMode = .notchOnly, restartNeeded: Bool = false, soundsOn: Bool = false, rules: NotificationRules? = nil,
              bells: Int = 0, focusNames: [String] = [], mine: Int = 0, others: Int = 0, agentsKnown: Bool = true,
              glauka: Bool = true, readAloud: Bool = false, cloudVoice: Bool = false, nameSet: Bool = false,
              name: String = "", language: String = "en",
              loginItem: Bool = false, version: String = "", updaterStarted: Bool = false, updatesText: String = "") {
    self.mode = mode
    self.restartNeeded = restartNeeded
    self.soundsOn = soundsOn
    self.rules = rules
    self.bells = bells
    self.focusNames = focusNames
    self.mine = mine
    self.others = others
    self.agentsKnown = agentsKnown
    self.glauka = glauka
    self.readAloud = readAloud
    self.cloudVoice = cloudVoice
    self.nameSet = nameSet
    self.name = name
    self.language = language
    self.loginItem = loginItem
    self.version = version
    self.updaterStarted = updaterStarted
    self.updatesText = updatesText
  }
}

public enum HealthSetup {
  public static func lines(_ i: HealthSetupInput) -> [HealthSetupLine] {
    let r = i.rules ?? .defaults
    let interrupts = r.minTurnMs <= 0 ? "interrupts on every turn" : "interrupts after \(NotificationRules.label(ms: r.minTurnMs))"
    // FOLLOW §2.5: jedno pojęcie zamiast dzwonków i skupienia (demon z `follow`: `bells` = liczba śledzonych).
    let n = max(i.bells, i.focusNames.count)
    let following = !i.agentsKnown ? unknown : WidgetFollowCopy.count(n).replacingOccurrences(of: ".", with: "")
    // Model sprzątania (16.11): próg z `settings.tidy` (30 min); stary demon — dawne `mineHideAfterMs`.
    let quiet = r.effectiveQuietMs
    let hide = quiet <= 0 ? " · quiet ones stay" : " · quiet ones move to Recent after \(span(quiet))"
    var version = i.version.isEmpty ? "Development build" : i.version
    if !i.updaterStarted { version += " · built locally" } else if !i.updatesText.isEmpty { version += " · " + i.updatesText }
    return [
      HealthSetupLine(id: "mode", title: "Mode", text: i.mode.title + (i.restartNeeded ? " · restart to apply" : ""),
                      change: .module),
      HealthSetupLine(id: "notifications", title: "Notifications",
                      text: "Sounds \(i.soundsOn ? "on" : "off") · banners \(r.banners ? "on" : "off") · \(interrupts)",
                      change: .notifications),
      HealthSetupLine(id: "bells", title: WidgetFollowCopy.following, text: following, change: .notifications),
      HealthSetupLine(id: "agents", title: "Agents",
                      text: i.agentsKnown ? "\(i.mine) on your list · \(i.others) in Recent" + hide : unknown),
      HealthSetupLine(id: "glauka", title: "Glauka & voice",
                      text: "Glauka \(i.glauka ? "on" : "off") · \(i.readAloud ? "reads answers aloud" : "silent") · "
                        + (i.cloudVoice ? "Cloud voice" : "Mac voice"),
                      change: .voice),
      HealthSetupLine(id: "you", title: "You",
                      text: (i.nameSet ? (i.name.isEmpty ? "Name set" : i.name) : "No name") + " · "
                        + (i.language == "pl" ? "Polski" : "English"),
                      change: .general),
      HealthSetupLine(id: "startup", title: "Startup", text: i.loginItem ? "Opens at login" : "Doesn't open at login",
                      change: .general),
      HealthSetupLine(id: "version", title: "Version", text: version),
    ]
  }

  /// Bez migawki agentów (usługa stoi).
  public static let unknown = "Unknown until the service runs"

  /// Godziny z ms („4”, „1.5”).
  /// „30 min”, „4 h”, „1.5 h”.
  static func span(_ ms: Int) -> String {
    ms < 3_600_000 ? "\(max(1, ms / 60_000)) min" : "\(hours(ms)) h"
  }

  static func hours(_ ms: Int) -> String {
    let h = Double(ms) / 3_600_000
    return h == h.rounded() ? String(Int(h)) : String(format: "%.1f", h)
  }
}

// MARK: - Zapis stanu usługi

/// `stores` z `GET /api/health`: magazyny stanu usługi z licznikiem nieudanych zapisów i plikiem nieczytelnym przy starcie.
public enum HealthStores {
  /// Plik każdego znanego magazynu (w katalogu danych usługi); nieznany magazyn = jego nazwa.
  public static let files = ["follow": "settings.json", "tidy": "tidy.json", "workflowEnds": "workflow-ends.json",
                             "sessions": "state.json"]

  /// Pliki, do których zmiany nie trafiają: magazyn nieczytelny przy starcie (usługa go nie nadpisuje) albo zapis,
  /// który się nie udał i nadal czeka (`saveErrors` to licznik od startu, więc sam nie wystarcza). Kolejność stała
  /// (po nazwie pliku), bez powtórzeń. Brak `stores` albo nieczytelne ciało = pusto.
  public static func unsaved(fromHealth body: Data?) -> [String] {
    guard let body, let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          let stores = o["stores"] as? [String: Any] else { return [] }
    var out = Set<String>()
    for (name, raw) in stores {
      guard let st = raw as? [String: Any] else { continue }
      let errors = (st["saveErrors"] as? NSNumber)?.intValue ?? 0
      let waiting = st["pending"] as? Bool ?? false
      let unreadable = (st["unreadable"] as? String).map { !$0.isEmpty } ?? false
      if unreadable || (errors > 0 && waiting) { out.insert(files[name] ?? name) }
    }
    return out.sorted()
  }
}
