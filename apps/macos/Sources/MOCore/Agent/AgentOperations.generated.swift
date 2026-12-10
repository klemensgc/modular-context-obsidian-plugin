// Wygenerowane przez core/packages/daemon/scripts/gen-agent-ops-swift.mjs z core/packages/shared/agent/operations.json.
// Nie edytuj ręcznie: zmień listę i uruchom generator (test usługi sprawdza świeżość: --check).
import Foundation

/// Klucz operacji polecenia `modularos`. Klucz nie zmienia się po wydaniu.
public enum AgentOpKey: String, CaseIterable, Sendable {
  case notchWidget = "notch.widget"
  case notchDots = "notch.dots"
  case notchLayout = "notch.layout"
  case notchUnpinAll = "notch.unpin-all"
  case notchSound = "notch.sound"
  case notchInterruptAfter = "notch.interrupt-after"
  case notchBanners = "notch.banners"
  case notchWelcomeBack = "notch.welcome-back"
  case sessionPinned = "session.pinned"
  case sessionHidden = "session.hidden"
  case sessionPlace = "session.place"
  case listClearFinished = "list.clear-finished"
  case listShowHidden = "list.show-hidden"
  case plusAddContext = "plus.add-context"
  case plusAddFolder = "plus.add-folder"
  case agentsMayChange = "agents.may-change"
  case agentsSetup = "agents.setup"
  case agentsPastPrompts = "agents.past-prompts"
  case agentsSuperagentFile = "agents.superagent-file"
  case agentsSuperagentFileKb = "agents.superagent-file-kb"
  case agentsSuperagentFileDays = "agents.superagent-file-days"
  case agentsHooks = "agents.hooks"
  case agentsTerminalApp = "agents.terminal-app"
  case modelsConversationModel = "models.conversation-model"
  case modelsConversationEffort = "models.conversation-effort"
  case modelsReadingModel = "models.reading-model"
  case modelsReadingEffort = "models.reading-effort"
  case modelsCallsToday = "models.calls-today"
  case macClaudeCode = "mac.claude-code"
  case macCodex = "mac.codex"
  case macObsidian = "mac.obsidian"
  case macObsidianPlugin = "mac.obsidian-plugin"
  case macTerminalControl = "mac.terminal-control"
  case macTerminal = "mac.terminal"
  case macIterm = "mac.iterm"
  case macWarp = "mac.warp"
  case macGhostty = "mac.ghostty"
  case macVscode = "mac.vscode"
  case macCursor = "mac.cursor"
  case macClaudeApp = "mac.claude-app"
  case macCodexApp = "mac.codex-app"
  case macSessionsTerminal = "mac.sessions.terminal"
  case macSessionsObsidian = "mac.sessions.obsidian"
  case macSessionsClaudeApp = "mac.sessions.claude-app"
  case macSessionsCodexApp = "mac.sessions.codex-app"
  case macSessionsOther = "mac.sessions.other"
  case pluginsCodex = "plugins.codex"
  case pluginsMultiplayer = "plugins.multiplayer"
  case pluginsPhone = "plugins.phone"
  case pluginsOtherMacs = "plugins.other-macs"
  case pluginsVoice = "plugins.voice"
  case pluginsDictation = "plugins.dictation"
  case pluginsGallery = "plugins.gallery"
  case pluginsObsidian = "plugins.obsidian"
  case pluginsSecrets = "plugins.secrets"
  case pluginsGlauka = "plugins.glauka"
  case glaukaLookShortcut = "glauka.look-shortcut"
  case glaukaShowShortcut = "glauka.show-shortcut"
  case glaukaWriteShortcut = "glauka.write-shortcut"
  case glaukaNeverSendImages = "glauka.never-send-images"
  case glaukaDrum = "glauka.drum"
  case glaukaHideFromSharing = "glauka.hide-from-sharing"
  case glaukaComments = "glauka.comments"
  case voiceReadAloud = "voice.read-aloud"
  case voiceRemarks = "voice.remarks"
  case voiceVoice = "voice.voice"
  case voiceKey = "voice.key"
  case voiceKeySuperagent = "voice.key-superagent"
  case voiceKeepListening = "voice.keep-listening"
  case voiceJournal = "voice.journal"
  case voiceSpeechModel = "voice.speech-model"
  case voiceTest = "voice.test"
  case remoteAccess = "remote.access"
  case remotePush = "remote.push"
  case remotePrivateNetworkOnly = "remote.private-network-only"
  case remotePassword = "remote.password"
  case remoteAddress = "remote.address"
  case remoteUnlock = "remote.unlock"
  case remoteApproveDevice = "remote.approve-device"
  case remoteReset = "remote.reset"
  case remoteStatus = "remote.status"
  case multiplayerOn = "multiplayer.on"
  case multiplayerInvite = "multiplayer.invite"
  case multiplayerInviteLink = "multiplayer.invite-link"
  case multiplayerOwnControl = "multiplayer.own-control"
  case multiplayerAcceptRequests = "multiplayer.accept-requests"
  case multiplayerReach = "multiplayer.reach"
  case multiplayerTailscale = "multiplayer.tailscale"
  case multiplayerListening = "multiplayer.listening"
  case multiplayerMacsPaired = "multiplayer.macs.paired"
  case multiplayerMacsWaitingForYou = "multiplayer.macs.waiting-for-you"
  case multiplayerMacsCompareCode = "multiplayer.macs.compare-code"
  case multiplayerMacsWaitingForThem = "multiplayer.macs.waiting-for-them"
  case multiplayerMacsPaused = "multiplayer.macs.paused"
  case multiplayerPeoplePaired = "multiplayer.people.paired"
  case multiplayerPeopleWaitingForYou = "multiplayer.people.waiting-for-you"
  case multiplayerPeopleCompareCode = "multiplayer.people.compare-code"
  case multiplayerPeopleWaitingForThem = "multiplayer.people.waiting-for-them"
  case multiplayerPeoplePaused = "multiplayer.people.paused"
  case multiplayerAgentProjects = "multiplayer.agent-projects"
  case multiplayerPeopleAlwaysAllow = "multiplayer.people.always-allow"
  case multiplayerAgentAnswersDay = "multiplayer.agent-answers.day"
  case multiplayerAlwaysAllowRevokeAll = "multiplayer.always-allow.revoke-all"
  case multiplayerHoldAnswersAllOn = "multiplayer.hold-answers.all-on"
  case multiplayerJoin = "multiplayer.join"
  case multiplayerPair = "multiplayer.pair"
  case multiplayerConfirm = "multiplayer.confirm"
  case multiplayerReset = "multiplayer.reset"
  case multiplayerNearby = "multiplayer.nearby"
  case multiplayerNewKey = "multiplayer.new-key"
  case multiplayerTrustNewKey = "multiplayer.trust-new-key"
  case multiplayerTailscaleIdentity = "multiplayer.tailscale-identity"
  case multiplayerSetup = "multiplayer.setup"
  case askInstall = "ask.install"
  case askUninstall = "ask.uninstall"
  case askCommand = "ask.command"
  case generalOpenAtLogin = "general.open-at-login"
  case generalLanguage = "general.language"
  case ownerName = "owner.name"
  case generalKeyboardHints = "general.keyboard-hints"
  case generalMode = "general.mode"
  case generalRestart = "general.restart"
  case deviceConnected = "device.connected"
  case deviceDriver = "device.driver"
  case deviceInputMonitoring = "device.input-monitoring"
  case deviceDisconnect = "device.disconnect"
  case superagentMode = "superagent.mode"
  case superagentChronicle = "superagent.chronicle"
  case superagentChronicleFolder = "superagent.chronicle-folder"
  case updateCheck = "update.check"
  case updateInstall = "update.install"
  case updateBackground = "update.background"
  case updatePrevious = "update.previous"
  case reports = "reports"
  case reportsInstallId = "reports.install-id"
  case reportsResetId = "reports.reset-id"
  case aboutReport = "about.report"
  case sourcesFiles = "sources.files"
  case sourcesGmail = "sources.gmail"
  case sourcesCalendar = "sources.calendar"
  case sourcesWhatsapp = "sources.whatsapp"
}

public enum AgentOpKind: String, Sendable { case set, `do`, status }
public enum AgentOpType: String, Sendable { case `enum`, int, text }
/// `local` od razu; `exposes` po kliknięciu pytania aplikacji; `secret` tylko „set / not set”; `person-only` tylko
/// odczyt i ekran do otwarcia.
public enum AgentOpClass: String, Sendable { case local, exposes, secret, personOnly = "person-only" }
/// Jak wartość wychodzi: `personal` tylko przez jawne `get KEY`, `secret` nigdy.
public enum AgentOpValueKind: String, Sendable { case plain, personal, secret }

public struct AgentOpSpec: Equatable, Sendable {
  public let key: AgentOpKey
  public let kind: AgentOpKind
  public let type: AgentOpType?
  public let values: [String]
  public let min: Int?
  public let max: Int?
  public let pattern: String?
  public let page: String
  public let label: String
  public let opClass: AgentOpClass
  /// Wartości wymagające pytania aplikacji; pusta lista przy `exposes` = każda wartość.
  public let exposesWhen: [String]
  /// Wartości dla wołającego z agentem; pusta lista = wszystkie z `values`.
  public let agentValues: [String]
  public let card: String?
  public let button: String?
  public let value: AgentOpValueKind
  public let show: String?

  /// Zmiana na `value` wymaga kliknięcia w pytanie aplikacji.
  public func needsAsk(_ value: String) -> Bool {
    opClass == .exposes && (exposesWhen.isEmpty || exposesWhen.contains(value))
  }
}

public enum AgentOperations {
  public static let schema = 1
  /// Strony: id → droga w aplikacji.
  public static let pages: [String: [String]] = [
    "notch": ["Settings…", "Notch"],
    "session": ["Notch"],
    "plus": ["Notch", "+"],
    "agents": ["Settings…", "Agents"],
    "this-mac": ["Repair modularOS", "This Mac"],
    "plugins": ["Settings…", "Plugins"],
    "glauka": ["Settings…", "Plugins", "Glauka"],
    "voice": ["Settings…", "Plugins", "Voice"],
    "phone": ["Settings…", "Plugins", "Phone"],
    "multiplayer": ["Settings…", "Plugins", "Multiplayer"],
    "general": ["Settings…", "General"],
    "superagent": ["Superagent"],
    "about": ["Settings…", "About"],
    "sources": ["Repair modularOS"],
  ]
  /// Ekrany, które `modularos show` może otworzyć.
  public static let screens: [String] = ["notch", "agents", "plugins", "glauka", "voice", "phone", "multiplayer", "general", "superagent", "about", "sources", "past-prompts", "connect", "installed", "this-mac", "tailscale", "add-folder", "report", "tour"]
  public static let specs: [AgentOpKey: AgentOpSpec] = [
    .notchWidget: AgentOpSpec(
      key: .notchWidget, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "widget in the notch",
      opClass: .exposes, exposesWhen: ["off"], agentValues: [],
      card: "The notch widget turns off. Questions from modularOS and Allow cards stop showing at the top of the screen.", button: "Turn off", value: .plain, show: nil),
    .notchDots: AgentOpSpec(
      key: .notchDots, kind: .set, type: .`enum`, values: ["auto", "obsidian-tabs", "projects", "agents"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "dots show",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .notchLayout: AgentOpSpec(
      key: .notchLayout, kind: .set, type: .`enum`, values: ["dots-following", "following-dots"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "layout",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .notchUnpinAll: AgentOpSpec(
      key: .notchUnpinAll, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "notch", label: "Pinned agents",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .notchSound: AgentOpSpec(
      key: .notchSound, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "sound when an agent needs you",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .notchInterruptAfter: AgentOpSpec(
      key: .notchInterruptAfter, kind: .set, type: .`enum`, values: ["0", "30", "60", "120", "300"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "interrupt after",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .notchBanners: AgentOpSpec(
      key: .notchBanners, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "banners",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .notchWelcomeBack: AgentOpSpec(
      key: .notchWelcomeBack, kind: .set, type: .`enum`, values: ["0", "300", "900"],
      min: nil, max: nil, pattern: nil, page: "notch", label: "welcome-back summary",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .sessionPinned: AgentOpSpec(
      key: .sessionPinned, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "session", label: "Pinned",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .sessionHidden: AgentOpSpec(
      key: .sessionHidden, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "session", label: "Hide",
      opClass: .local, exposesWhen: [], agentValues: ["off"],
      card: nil, button: nil, value: .plain, show: nil),
    .sessionPlace: AgentOpSpec(
      key: .sessionPlace, kind: .status, type: .`enum`, values: ["on-list", "under-others/list-full", "under-others/list-open", "under-others/hidden", "under-others/quiet", "under-others/not-a-card", "under-others/other-project", "closed-by-person", "not-listed"],
      min: nil, max: nil, pattern: nil, page: "session", label: "Place in the list",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .listClearFinished: AgentOpSpec(
      key: .listClearFinished, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "session", label: "clear finished",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .listShowHidden: AgentOpSpec(
      key: .listShowHidden, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "session", label: "Show",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .plusAddContext: AgentOpSpec(
      key: .plusAddContext, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plus", label: "Add context from my other agents",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .plusAddFolder: AgentOpSpec(
      key: .plusAddFolder, kind: .status, type: .`enum`, values: ["none", "waiting", "added", "cancelled", "failed"],
      min: nil, max: nil, pattern: nil, page: "plus", label: "Choose folder…",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "add-folder"),
    .agentsMayChange: AgentOpSpec(
      key: .agentsMayChange, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "Let agents change modularOS",
      opClass: .local, exposesWhen: [], agentValues: ["off"],
      card: nil, button: nil, value: .plain, show: nil),
    .agentsSetup: AgentOpSpec(
      key: .agentsSetup, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "Set up…",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "agents"),
    .agentsPastPrompts: AgentOpSpec(
      key: .agentsPastPrompts, kind: .status, type: .`enum`, values: ["allowed", "not allowed"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "Your prompts",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "past-prompts"),
    .agentsSuperagentFile: AgentOpSpec(
      key: .agentsSuperagentFile, kind: .status, type: .`enum`, values: ["missing", "empty", "has notes", "skipped"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "What your superagent knows",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "agents"),
    .agentsSuperagentFileKb: AgentOpSpec(
      key: .agentsSuperagentFileKb, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "agents", label: "What your superagent knows",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .agentsSuperagentFileDays: AgentOpSpec(
      key: .agentsSuperagentFileDays, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "agents", label: "What your superagent knows",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .agentsHooks: AgentOpSpec(
      key: .agentsHooks, kind: .status, type: .`enum`, values: ["connected", "outdated", "not installed"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "Hooks",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "connect"),
    .agentsTerminalApp: AgentOpSpec(
      key: .agentsTerminalApp, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "Type into Terminal.app windows",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "modularOS can add prompts to sessions that already run in Terminal.app windows, for example from the superagent or from your other Mac.", button: "Turn on", value: .plain, show: nil),
    .modelsConversationModel: AgentOpSpec(
      key: .modelsConversationModel, kind: .set, type: .`enum`, values: ["haiku", "sonnet", "opus"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "conversation model",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .modelsConversationEffort: AgentOpSpec(
      key: .modelsConversationEffort, kind: .set, type: .`enum`, values: ["low", "medium", "high"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "conversation effort",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .modelsReadingModel: AgentOpSpec(
      key: .modelsReadingModel, kind: .set, type: .`enum`, values: ["haiku", "sonnet", "opus"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "reading model",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .modelsReadingEffort: AgentOpSpec(
      key: .modelsReadingEffort, kind: .set, type: .`enum`, values: ["low", "medium", "high"],
      min: nil, max: nil, pattern: nil, page: "agents", label: "reading effort",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .modelsCallsToday: AgentOpSpec(
      key: .modelsCallsToday, kind: .status, type: .int, values: [],
      min: nil, max: nil, pattern: nil, page: "agents", label: "calls today",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macClaudeCode: AgentOpSpec(
      key: .macClaudeCode, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Claude Code",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macCodex: AgentOpSpec(
      key: .macCodex, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Codex",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macObsidian: AgentOpSpec(
      key: .macObsidian, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Obsidian",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macObsidianPlugin: AgentOpSpec(
      key: .macObsidianPlugin, kind: .status, type: .`enum`, values: ["connected", "not connected"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Obsidian plugin",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macTerminalControl: AgentOpSpec(
      key: .macTerminalControl, kind: .status, type: .`enum`, values: ["allowed", "not allowed", "not asked"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Jump to terminal",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "this-mac"),
    .macTerminal: AgentOpSpec(
      key: .macTerminal, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Terminal",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macIterm: AgentOpSpec(
      key: .macIterm, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "iTerm",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macWarp: AgentOpSpec(
      key: .macWarp, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Warp",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macGhostty: AgentOpSpec(
      key: .macGhostty, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Ghostty",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macVscode: AgentOpSpec(
      key: .macVscode, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "VS Code",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macCursor: AgentOpSpec(
      key: .macCursor, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Cursor",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macClaudeApp: AgentOpSpec(
      key: .macClaudeApp, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Claude app",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macCodexApp: AgentOpSpec(
      key: .macCodexApp, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "this-mac", label: "Codex app",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macSessionsTerminal: AgentOpSpec(
      key: .macSessionsTerminal, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "this-mac", label: "Sessions in a terminal",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macSessionsObsidian: AgentOpSpec(
      key: .macSessionsObsidian, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "this-mac", label: "Sessions in Obsidian",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macSessionsClaudeApp: AgentOpSpec(
      key: .macSessionsClaudeApp, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "this-mac", label: "Sessions in the Claude app",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macSessionsCodexApp: AgentOpSpec(
      key: .macSessionsCodexApp, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "this-mac", label: "Sessions in the Codex app",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .macSessionsOther: AgentOpSpec(
      key: .macSessionsOther, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "this-mac", label: "Other sessions",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsCodex: AgentOpSpec(
      key: .pluginsCodex, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Codex",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsMultiplayer: AgentOpSpec(
      key: .pluginsMultiplayer, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Multiplayer",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Multiplayer turns on. People you paired with before can reach this Mac again.", button: "Turn on", value: .plain, show: nil),
    .pluginsPhone: AgentOpSpec(
      key: .pluginsPhone, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Phone",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Phone turns on. Remote access you set up before comes back, so a signed-in phone can prompt your agents.", button: "Turn on", value: .plain, show: nil),
    .pluginsOtherMacs: AgentOpSpec(
      key: .pluginsOtherMacs, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Other Macs",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsVoice: AgentOpSpec(
      key: .pluginsVoice, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Voice",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsDictation: AgentOpSpec(
      key: .pluginsDictation, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Dictation",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsGallery: AgentOpSpec(
      key: .pluginsGallery, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Agent Gallery",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsObsidian: AgentOpSpec(
      key: .pluginsObsidian, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Obsidian",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .pluginsSecrets: AgentOpSpec(
      key: .pluginsSecrets, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Secrets",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Secrets turns on. Agents can ask to use keys saved in Secrets, and access you allowed before works again until its time runs out. Each new request waits for your click.", button: "Turn on Secrets", value: .plain, show: nil),
    .pluginsGlauka: AgentOpSpec(
      key: .pluginsGlauka, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "plugins", label: "Glauka",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Glauka turns on. Once you allow past prompts, she sends your last 50 prompts to her Claude model.", button: "Turn on", value: .plain, show: nil),
    .glaukaLookShortcut: AgentOpSpec(
      key: .glaukaLookShortcut, kind: .set, type: .`enum`, values: ["default", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "Look shortcut",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .glaukaShowShortcut: AgentOpSpec(
      key: .glaukaShowShortcut, kind: .set, type: .`enum`, values: ["default", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "Show and hide shortcut",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .glaukaWriteShortcut: AgentOpSpec(
      key: .glaukaWriteShortcut, kind: .set, type: .`enum`, values: ["default", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "Write shortcut",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .glaukaNeverSendImages: AgentOpSpec(
      key: .glaukaNeverSendImages, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "never send images",
      opClass: .exposes, exposesWhen: ["off"], agentValues: [],
      card: "Look will send pictures of your screen to Glauka's model.", button: "Send pictures", value: .plain, show: nil),
    .glaukaDrum: AgentOpSpec(
      key: .glaukaDrum, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "turn the drum with Tab",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .glaukaHideFromSharing: AgentOpSpec(
      key: .glaukaHideFromSharing, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "hide from screen sharing",
      opClass: .exposes, exposesWhen: ["off"], agentValues: [],
      card: "Glauka will show in screen sharing and recordings.", button: "Show", value: .plain, show: nil),
    .glaukaComments: AgentOpSpec(
      key: .glaukaComments, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "glauka", label: "comments after events",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .voiceReadAloud: AgentOpSpec(
      key: .voiceReadAloud, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "read replies aloud",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .voiceRemarks: AgentOpSpec(
      key: .voiceRemarks, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "read the superagent's remarks aloud",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .voiceVoice: AgentOpSpec(
      key: .voiceVoice, kind: .set, type: .`enum`, values: ["cloud", "mac", "off"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "Superagent's voice",
      opClass: .exposes, exposesWhen: ["cloud"], agentValues: [],
      card: "Glauka's replies will be spoken by ElevenLabs. The text of each reply goes to ElevenLabs.", button: "Use ElevenLabs", value: .plain, show: nil),
    .voiceKey: AgentOpSpec(
      key: .voiceKey, kind: .status, type: .`enum`, values: ["set", "not set"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "ElevenLabs key",
      opClass: .secret, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .secret, show: nil),
    .voiceKeySuperagent: AgentOpSpec(
      key: .voiceKeySuperagent, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "let superagent use this key",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "The superagent may use your ElevenLabs key. What it says goes to ElevenLabs.", button: "Allow", value: .plain, show: nil),
    .voiceKeepListening: AgentOpSpec(
      key: .voiceKeepListening, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "keep listening after a reply",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .voiceJournal: AgentOpSpec(
      key: .voiceJournal, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "voice", label: "keep a work journal",
      opClass: .exposes, exposesWhen: ["off"], agentValues: [],
      card: "Glauka stops keeping a work journal on this Mac.", button: "Turn off", value: .plain, show: nil),
    .voiceSpeechModel: AgentOpSpec(
      key: .voiceSpeechModel, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "voice", label: "speech model",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .voiceTest: AgentOpSpec(
      key: .voiceTest, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "voice", label: "test voice",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .remoteAccess: AgentOpSpec(
      key: .remoteAccess, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "remote access",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "This opens a second door to modularOS. It still listens only on this Mac; your private network carries it to your phone. Anyone who signs in can answer and prompt your agents, which means running commands on this Mac. Nothing goes through our servers.", button: "Turn On", value: .plain, show: nil),
    .remotePush: AgentOpSpec(
      key: .remotePush, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "phone notifications",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Your phone will get notifications from this Mac.", button: "Turn on", value: .plain, show: nil),
    .remotePrivateNetworkOnly: AgentOpSpec(
      key: .remotePrivateNetworkOnly, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "private network only",
      opClass: .exposes, exposesWhen: ["off"], agentValues: [],
      card: "Turning it off lets any network that reaches this Mac's address open the sign-in page.", button: "Turn off", value: .plain, show: nil),
    .remotePassword: AgentOpSpec(
      key: .remotePassword, kind: .status, type: .`enum`, values: ["set", "not set"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "password",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .secret, show: "phone"),
    .remoteAddress: AgentOpSpec(
      key: .remoteAddress, kind: .status, type: .`enum`, values: ["set", "not set"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "address",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .secret, show: "phone"),
    .remoteUnlock: AgentOpSpec(
      key: .remoteUnlock, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "phone", label: "sign-in locked",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "Unlocking lets anyone who reaches the sign-in page try passwords again.", button: "Unlock", value: .plain, show: nil),
    .remoteApproveDevice: AgentOpSpec(
      key: .remoteApproveDevice, kind: .status, type: .`enum`, values: ["waiting", "none"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "allow",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "phone"),
    .remoteReset: AgentOpSpec(
      key: .remoteReset, kind: .status, type: .`enum`, values: ["available", "none"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "reset remote access…",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "phone"),
    .remoteStatus: AgentOpSpec(
      key: .remoteStatus, kind: .status, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "phone", label: "Status",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerOn: AgentOpSpec(
      key: .multiplayerOn, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Turn on Multiplayer",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Multiplayer turns on. This Mac listens for people you trust over Tailscale.", button: "Turn on Multiplayer", value: .plain, show: nil),
    .multiplayerInvite: AgentOpSpec(
      key: .multiplayerInvite, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Copy invite link",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "Make an invite link? Turns on Multiplayer and lets one person reach this Mac. The link goes to your clipboard.", button: "Allow", value: .plain, show: nil),
    .multiplayerInviteLink: AgentOpSpec(
      key: .multiplayerInviteLink, kind: .status, type: .`enum`, values: ["set", "not set"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Copy invite link",
      opClass: .secret, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .secret, show: nil),
    .multiplayerOwnControl: AgentOpSpec(
      key: .multiplayerOwnControl, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Prompts from your Macs",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Prompts from your Macs that have a role will be typed straight into your agents' terminals here. No one is asked.", button: "Turn on", value: .plain, show: nil),
    .multiplayerAcceptRequests: AgentOpSpec(
      key: .multiplayerAcceptRequests, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Questions from people",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "People you paired with will be able to send questions and requests to this Mac.", button: "Turn on", value: .plain, show: nil),
    .multiplayerReach: AgentOpSpec(
      key: .multiplayerReach, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Reachable",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "People you paired with will be able to reach this Mac over Tailscale.", button: "Turn on", value: .plain, show: nil),
    .multiplayerTailscale: AgentOpSpec(
      key: .multiplayerTailscale, kind: .status, type: .`enum`, values: ["not installed", "installed", "needs sign-in", "connected"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Tailscale",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerListening: AgentOpSpec(
      key: .multiplayerListening, kind: .status, type: .`enum`, values: ["listening", "no address", "off"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Listening",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerMacsPaired: AgentOpSpec(
      key: .multiplayerMacsPaired, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Your other Macs",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerMacsWaitingForYou: AgentOpSpec(
      key: .multiplayerMacsWaitingForYou, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Your other Macs",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerMacsCompareCode: AgentOpSpec(
      key: .multiplayerMacsCompareCode, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Your other Macs",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerMacsWaitingForThem: AgentOpSpec(
      key: .multiplayerMacsWaitingForThem, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Your other Macs",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerMacsPaused: AgentOpSpec(
      key: .multiplayerMacsPaused, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Your other Macs",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerPeoplePaired: AgentOpSpec(
      key: .multiplayerPeoplePaired, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "People",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerPeopleWaitingForYou: AgentOpSpec(
      key: .multiplayerPeopleWaitingForYou, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "People",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerPeopleCompareCode: AgentOpSpec(
      key: .multiplayerPeopleCompareCode, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "People",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerPeopleWaitingForThem: AgentOpSpec(
      key: .multiplayerPeopleWaitingForThem, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "People",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerPeoplePaused: AgentOpSpec(
      key: .multiplayerPeoplePaused, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "People",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerAgentProjects: AgentOpSpec(
      key: .multiplayerAgentProjects, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "What my agent may read for others",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "multiplayer"),
    .multiplayerPeopleAlwaysAllow: AgentOpSpec(
      key: .multiplayerPeopleAlwaysAllow, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Always allow",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerAgentAnswersDay: AgentOpSpec(
      key: .multiplayerAgentAnswersDay, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "Answered today",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerAlwaysAllowRevokeAll: AgentOpSpec(
      key: .multiplayerAlwaysAllowRevokeAll, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Turn off Always allow for everyone",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerHoldAnswersAllOn: AgentOpSpec(
      key: .multiplayerHoldAnswersAllOn, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Hold answers for review for everyone",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerJoin: AgentOpSpec(
      key: .multiplayerJoin, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Have a link? Paste it here",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "Paste the invite link? modularOS reads your clipboard only when you click Paste link, then shows who it is from.", button: "Paste link", value: .plain, show: nil),
    .multiplayerPair: AgentOpSpec(
      key: .multiplayerPair, kind: .status, type: .`enum`, values: ["waiting", "none"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Invite someone",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "multiplayer"),
    .multiplayerConfirm: AgentOpSpec(
      key: .multiplayerConfirm, kind: .status, type: .`enum`, values: ["waiting", "none"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "code",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "multiplayer"),
    .multiplayerReset: AgentOpSpec(
      key: .multiplayerReset, kind: .status, type: .`enum`, values: ["none"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "reset key",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "multiplayer"),
    .multiplayerNearby: AgentOpSpec(
      key: .multiplayerNearby, kind: .status, type: .int, values: [],
      min: 0, max: nil, pattern: nil, page: "multiplayer", label: "+ Invite",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerNewKey: AgentOpSpec(
      key: .multiplayerNewKey, kind: .status, type: .`enum`, values: ["waiting", "none"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "key changed",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .multiplayerTrustNewKey: AgentOpSpec(
      key: .multiplayerTrustNewKey, kind: .status, type: .`enum`, values: ["waiting", "none"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Trust new key",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "multiplayer"),
    .multiplayerTailscaleIdentity: AgentOpSpec(
      key: .multiplayerTailscaleIdentity, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Confirm with Tailscale",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "Tailscale will confirm who is on the other Mac. Trust new key and pairing then need one click, without comparing codes.", button: "Turn on", value: .plain, show: nil),
    .multiplayerSetup: AgentOpSpec(
      key: .multiplayerSetup, kind: .status, type: .`enum`, values: ["get tailscale", "sign in", "turn on", "starting", "invite", "done"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Multiplayer",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .askInstall: AgentOpSpec(
      key: .askInstall, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Install /ask",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "Install /ask? Claude can then ask people you paired with. A question you type with /ask goes out without a click; one Claude starts itself waits for Send.", button: "Install /ask", value: .plain, show: nil),
    .askUninstall: AgentOpSpec(
      key: .askUninstall, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "Remove /ask",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .askCommand: AgentOpSpec(
      key: .askCommand, kind: .status, type: .`enum`, values: ["installed", "partial", "not installed"],
      min: nil, max: nil, pattern: nil, page: "multiplayer", label: "/ask in Claude",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .generalOpenAtLogin: AgentOpSpec(
      key: .generalOpenAtLogin, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "general", label: "open at login",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .generalLanguage: AgentOpSpec(
      key: .generalLanguage, kind: .set, type: .`enum`, values: ["en", "pl"],
      min: nil, max: nil, pattern: nil, page: "general", label: "language",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .ownerName: AgentOpSpec(
      key: .ownerName, kind: .set, type: .text, values: [],
      min: nil, max: 30, pattern: "^[\\p{L}][\\p{L} '’-]{0,29}$", page: "general", label: "your name",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .personal, show: nil),
    .generalKeyboardHints: AgentOpSpec(
      key: .generalKeyboardHints, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "general", label: "show keyboard hints",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .generalMode: AgentOpSpec(
      key: .generalMode, kind: .set, type: .`enum`, values: ["notch", "device", "board"],
      min: nil, max: nil, pattern: nil, page: "general", label: "mode",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "modularOS switches the mode. Switching to or from the device needs a restart.", button: "Switch", value: .plain, show: nil),
    .generalRestart: AgentOpSpec(
      key: .generalRestart, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "general", label: "restart to apply",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "modularOS restarts so the new mode starts. It asks first if agents are working.", button: "Restart", value: .plain, show: nil),
    .deviceConnected: AgentOpSpec(
      key: .deviceConnected, kind: .status, type: .`enum`, values: ["connected", "not connected"],
      min: nil, max: nil, pattern: nil, page: "general", label: "moduleONE",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .deviceDriver: AgentOpSpec(
      key: .deviceDriver, kind: .status, type: .`enum`, values: ["installed", "not installed"],
      min: nil, max: nil, pattern: nil, page: "general", label: "Display driver",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "general"),
    .deviceInputMonitoring: AgentOpSpec(
      key: .deviceInputMonitoring, kind: .status, type: .`enum`, values: ["allowed", "not allowed"],
      min: nil, max: nil, pattern: nil, page: "general", label: "Input Monitoring",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "general"),
    .deviceDisconnect: AgentOpSpec(
      key: .deviceDisconnect, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "general", label: "disconnect moduleONE",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .superagentMode: AgentOpSpec(
      key: .superagentMode, kind: .status, type: .`enum`, values: ["prepare", "countdown", "autopilot"],
      min: nil, max: nil, pattern: nil, page: "superagent", label: "mode",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "superagent"),
    .superagentChronicle: AgentOpSpec(
      key: .superagentChronicle, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "superagent", label: "chronicle",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .superagentChronicleFolder: AgentOpSpec(
      key: .superagentChronicleFolder, kind: .status, type: .`enum`, values: ["default", "chosen"],
      min: nil, max: nil, pattern: nil, page: "superagent", label: "folder",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "superagent"),
    .updateCheck: AgentOpSpec(
      key: .updateCheck, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "about", label: "updates",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .updateInstall: AgentOpSpec(
      key: .updateInstall, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "about", label: "updates",
      opClass: .exposes, exposesWhen: [], agentValues: [],
      card: "modularOS shows the ready update. It asks again before it restarts.", button: "Show update", value: .plain, show: nil),
    .updateBackground: AgentOpSpec(
      key: .updateBackground, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "about", label: "Prepare updates in the background",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .updatePrevious: AgentOpSpec(
      key: .updatePrevious, kind: .status, type: .`enum`, values: ["available", "none"],
      min: nil, max: nil, pattern: nil, page: "about", label: "previous version",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "about"),
    .reports: AgentOpSpec(
      key: .reports, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "about", label: "send usage and error reports",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "modularOS will send usage and error reports to its authors. It never sends your prompts, your code, file names, paths, or the names of your machines and networks.", button: "Turn on", value: .plain, show: nil),
    .reportsInstallId: AgentOpSpec(
      key: .reportsInstallId, kind: .status, type: .`enum`, values: ["set", "not set"],
      min: nil, max: nil, pattern: nil, page: "about", label: "installation ID",
      opClass: .secret, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .secret, show: nil),
    .reportsResetId: AgentOpSpec(
      key: .reportsResetId, kind: .`do`, type: nil, values: [],
      min: nil, max: nil, pattern: nil, page: "about", label: "installation ID",
      opClass: .local, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: nil),
    .aboutReport: AgentOpSpec(
      key: .aboutReport, kind: .status, type: .`enum`, values: ["none"],
      min: nil, max: nil, pattern: nil, page: "about", label: "report a problem…",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "report"),
    .sourcesFiles: AgentOpSpec(
      key: .sourcesFiles, kind: .status, type: .`enum`, values: ["allowed", "not allowed"],
      min: nil, max: nil, pattern: nil, page: "sources", label: "Folders I choose",
      opClass: .personOnly, exposesWhen: [], agentValues: [],
      card: nil, button: nil, value: .plain, show: "sources"),
    .sourcesGmail: AgentOpSpec(
      key: .sourcesGmail, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "sources", label: "Gmail",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "modularOS will read Gmail on this Mac. Turn it off any time in Repair modularOS.", button: "Allow", value: .plain, show: nil),
    .sourcesCalendar: AgentOpSpec(
      key: .sourcesCalendar, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "sources", label: "Google Calendar",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "modularOS will read Google Calendar on this Mac. Turn it off any time in Repair modularOS.", button: "Allow", value: .plain, show: nil),
    .sourcesWhatsapp: AgentOpSpec(
      key: .sourcesWhatsapp, kind: .set, type: .`enum`, values: ["on", "off"],
      min: nil, max: nil, pattern: nil, page: "sources", label: "WhatsApp",
      opClass: .exposes, exposesWhen: ["on"], agentValues: [],
      card: "modularOS will read WhatsApp on this Mac. Turn it off any time in Repair modularOS.", button: "Allow", value: .plain, show: nil),
  ]

  public static func spec(_ key: AgentOpKey) -> AgentOpSpec { specs[key]! }
}
