// Teksty aplikacji dla sterowania przez agenta (polecenie `modularos`): wiersze Settings › Agents, wiersz modelu mowy,
// przyciski startu z Claude, karta pytania aplikacji przy wcięciu i szara linia śladu po zmianie. Jedno miejsce dla
// nowych etykiet, więc lista operacji (core/packages/shared/agent/operations.json) może je cytować dosłownie (test
// literałów w agent-ops/ops.test.ts). Teksty po angielsku, krótkie; żaden przycisk nie reaguje na Enter.
import Foundation

public enum AgentCopy {
  // MARK: Settings › Agents

  public static let switchRow = "Let agents change modularOS"
  public static let switchHelp = "Claude and Codex can change settings with the modularos command. Changes that open this Mac to other people still ask you at the top of the screen."
  public static let changesRow = "Changes by agents"
  public static let changesNone = "None yet."
  public static let setUpRow = "Set up…"
  public static let setUpHelp = "Installs the modularos command and a short note for Claude. You see both before anything is written."
  /// Ekran „Set up…”, gdy coś stoi w miejscu polecenia albo notki: bez obietnicy, że coś się doda.
  public static let setUpBlockedLead = "Set up can't add anything yet."
  public static let terminalAppRow = "Type into Terminal.app windows"
  /// Co włącza wiersz: to samo zdanie stoi w liście operacji jako `what` i `card` operacji `agents.terminal-app`.
  public static let terminalAppHelp = "modularOS can add prompts to sessions that already run in Terminal.app windows, for example from the superagent or from your other Mac."
  /// Zapis przełącznika nie przeszedł (usługa nie odpowiedziała albo odmówiła): wartość wraca do poprzedniej.
  public static let terminalAppFailed = "Didn’t save. Try again."

  /// Droga w oknie Ustawień w zdaniu dla człowieka: „Settings › Plugins › Voice”. Składana ze stron paska bocznego
  /// i nazw dodatków, nigdy z literału (strażnik w core/packages/daemon/src/agent-ops/settings-paths.test.ts).
  public static func settingsPath(_ page: SettingsPage, _ plugin: PluginID? = nil) -> String {
    (["Settings", page.title] + (plugin.map { [Plugins.info($0).title] } ?? [])).joined(separator: " › ")
  }
  /// Wynik `failed` w „Changes by agents”: zdanie przyczyny z zamkniętej listy (bez nazw, ścieżek i wartości).
  public static func causeText(_ c: AppOpsCause?) -> String {
    switch c {
    case .notConfirmed?: return "made, but modularOS couldn’t confirm it, so it was undone"
    case .applyError?: return "modularOS hit an error, nothing changed"
    case .keychainWaiting?: return "waiting for your answer in the macOS keychain window"
    case .keychainDenied?: return "the macOS keychain said no, not on yet; it turns on once modularOS can read it"
    case .serviceRefused?: return "the modularOS service didn’t accept it, nothing changed"
    case .pluginOff?: return "its plugin is off, nothing changed"
    case .notAvailable?: return "not available right now, nothing changed"
    case .noReading?: return "modularOS couldn’t read the current setting, nothing changed"
    case .deadline?: return "took too long, nothing changed"
    case .noLink?: return "no invite link on the clipboard, nothing was sent"
    case .notReady?: return "Multiplayer isn’t ready on this Mac, nothing was sent"
    case nil: return "didn’t work, no reason recorded"
    }
  }

  // MARK: Setup › Installed by modularOS

  /// Jeden wiersz na polecenie i notkę: jedno „Undo…” cofa oba pliki.
  public static let installedRow = "modularos command and note"
  public static let installedOlder = "From an older modularOS"
  public static let installedUndoWhat = "The modularos command and the note for Claude"
  public static func installedUndoLead(_ paths: [String]) -> String {
    paths.isEmpty ? "modularOS removes them, only if it wrote them."
      : "modularOS removes " + paths.joined(separator: " and ") + ", only if it wrote them."
  }
  public static let installedUndoWarning = "Claude can no longer change modularOS until you choose " + setUpRow + " in "
    + settingsPath(.agents) + "."
  public static let installedUndoDone = "Removed. Claude can no longer change modularOS."
  /// Po cofnięciu został plik zmieniony przez osobę (ścieżki `~/…`).
  public static func installedUndoKept(_ paths: [String]) -> String {
    paths.count == 1 ? "Removed what modularOS added. A file you changed stays: \(paths[0])."
      : "Removed what modularOS added. Files you changed stay: " + paths.joined(separator: " and ") + "."
  }
  /// Cofnięcie niczego nie usunęło: oba pliki zmieniła osoba (ścieżki `~/…`).
  public static func installedUndoNoneRemoved(_ paths: [String]) -> String {
    paths.count == 1 ? "Nothing was removed. The file you changed stays: \(paths[0])."
      : "Nothing was removed. Files you changed stay: " + paths.joined(separator: " and ") + "."
  }
  /// Wiersz pliku, który po cofnięciu został, bo zmieniła go osoba: bez „Undo…”, z „Show in Finder”.
  public static func installedKeptRow(_ count: Int) -> String {
    count == 1 ? "You changed this file, so modularOS left it. Delete it by hand if you do not need it."
      : "You changed these files, so modularOS left them. Delete them by hand if you do not need them."
  }
  public static let showInFinder = "Show in Finder"
  /// Cofnięcie bez plików do usunięcia (już ich nie było).
  public static let installedUndoNothing = "There was nothing to remove. Claude can no longer change modularOS."
  public static let installedUndoFailed = "modularOS could not remove the command and the note. Nothing else changed."

  // MARK: Settings › Plugins › Voice

  public static let speechModelRow = "speech model"
  public static let speechModelHelp = "Voice input needs it once. Recordings stay on this Mac."
  /// Cytowane dosłownie w TESTING.md (test dokumentów publicznych), więc zostaje literałem; droga jest prawdziwa.
  public static let speechModelMissing = "Download it in Settings › Plugins › Voice, or type instead."

  // MARK: Repair modularOS › What modularOS may do

  /// Nazwa zgody `d.files` w liście operacji (tytuł w oknie daje silnik).
  public static let filesSource = "Folders I choose"

  // MARK: Start z Claude

  public static let setUpWithClaude = "Set up with Claude"
  /// Przycisk po podłączeniu (krok 3 okna „Get started”).
  public static let nextSetUpWithClaude = "Next: set up with Claude"
  /// Ekran po podłączeniu z Claude Code: tytuł i zdanie zgodne z przyciskiem `nextSetUpWithClaude`.
  public static let connectedTitle = "Connected."
  public static let connectedLead = "The widget is on. Next, Claude checks that modularOS works and stays to answer your questions."
  public static let copyPrompt = "Copy prompt"
  /// „Copy prompt” po kliknięciu, przez chwilę (bez okna, bez dźwięku).
  public static let copied = "Copied"
  public static let copiedSeconds = 2.0
  public static let notNow = "Not now"

  // MARK: Pytanie aplikacji przy wcięciu

  public static let callerClaude = "Claude wants to change modularOS."
  public static let callerCodex = "Codex wants to change modularOS."
  public static let callerTerminal = "A command on this Mac wants to change modularOS."
  /// Stała etykieta przed nazwą folderu na karcie (nazwa nie czyta się jak zdanie karty).
  public static let folderLabel = "Folder"
  /// Najdłuższa nazwa folderu w szarym wierszu karty.
  public static let folderMax = 24
  /// Przycisk karty jest czynny dopiero po tym czasie (ms).
  public static let buttonDelayMs = 1000
  /// Karta czeka najwyżej tyle sekund; brak kliknięcia to odmowa.
  public static let askSeconds = 120

  /// Zdanie o wołającym nad treścią karty.
  public static func caller(_ a: AgentCaller) -> String {
    switch a {
    case .claude: return callerClaude
    case .codex: return callerCodex
    case .terminal: return callerTerminal
    }
  }

  /// Karta przed oknem wyboru folderu (`modularos show add-folder`): zdanie o wołającym i przycisk.
  public static func addFolderAsk(_ a: AgentCaller) -> String {
    switch a {
    case .claude: return "Claude asks to add a project folder."
    case .codex: return "Codex asks to add a project folder."
    case .terminal: return "A command on this Mac asks to add a project folder."
    }
  }
  public static let chooseFolder = "Choose folder…"

  /// Ciche zdanie na karcie, gdy za nią czekają prośby agentów (karty Allow i pytania): bez nazw.
  public static func agentsWaiting(_ n: Int) -> String? {
    guard n > 0 else { return nil }
    return n == 1 ? "1 agent is waiting" : "\(n) agents are waiting"
  }

  /// Szary wiersz z nazwą folderu: najwyżej `folderMax` znaków, dłuższa kończy się „…”.
  public static func folderLine(_ folder: String) -> String {
    let f = folder.trimmingCharacters(in: .whitespacesAndNewlines)
    return f.count <= folderMax ? f : String(f.prefix(folderMax - 1)) + "…"
  }

  // MARK: Propozycja dźwięku i banerów po okresie używania (`UsageOffer`)

  /// Zdanie karty z dzisiejszą sumą z linii powrotu („While away”): skończone i czekające.
  public static func usageOfferSentence(_ n: Int) -> String {
    n == 1 ? "While you were away today, an agent finished or waited for you once."
      : "While you were away today, agents finished or waited for you \(n) times."
  }

  /// Treść karty: pytanie o to, co jest wyłączone; bez przypiętego agenta jedno zdanie, że sygnały działają dla
  /// przypiętych.
  public static func usageOfferCard(sound: Bool, banners: Bool, pinned: Bool) -> String {
    let what: String
    switch (sound, banners) {
    case (true, false): what = "a sound"
    case (false, true): what = "a banner"
    default: what = "a sound and a banner"
    }
    let ask = "Want \(what) when a pinned agent needs you?"
    return pinned ? ask : ask + " They only work for agents you pin."
  }

  public static let usageOfferTurnOn = "Turn on"
  /// „Turn on” nie przeszło (zapis ustawienia nieudany): nic się nie zmieniło, propozycja wraca jutro.
  public static let usageOfferTurnOnFailed = "modularOS couldn't turn this on. It will ask again tomorrow."
  /// Tekst pola przewodnika po „Set up with Claude” na karcie (agent rusza dopiero po „Start”).
  public static let usageOfferPrompt = "/modularos-guide I want a sound or a banner when a pinned agent needs me."

  // MARK: Ślad zmiany

  /// Szara linia przy wcięciu po zastosowanej zmianie: „Claude changed “sound when an agent needs you” to on.”
  /// Wartość `personal` i `secret` nie stoi w linii.
  public static func trail(_ a: AgentCaller, label: String, value: String?) -> String {
    let who: String
    switch a {
    case .claude: who = "Claude"
    case .codex: who = "Codex"
    case .terminal: who = "A command"
    }
    guard let value else { return "\(who) changed “\(label)”." }
    return "\(who) changed “\(label)” to \(value)."
  }

  /// Szara linia przy wcięciu i wpis w Settings › Agents po zgłoszeniu, które agent wysłał (`modularos report`) po
  /// „tak” człowieka w rozmowie: „Claude sent a report: MO-ABC234.”
  public static func reportTrail(_ a: AgentCaller, code: String?) -> String {
    let who: String
    switch a {
    case .claude: who = "Claude"
    case .codex: who = "Codex"
    case .terminal: who = "A command"
    }
    guard let code else { return "\(who) sent a report." }
    return "\(who) sent a report: \(code)."
  }
  /// Nad tekstem zgłoszenia agenta w Settings › Agents (tekst po masce, dokładnie ten, który wyszedł).
  public static let reportSentText = "What it sent:"

  // MARK: Okno otwarte na prośbę agenta (`modularos show`)

  public static let shownClaude = "Claude asked to show this."
  public static let shownCodex = "Codex asked to show this."
  public static let shownTerminal = "A command on this Mac asked to show this."
  public static let shownDecide = "Only you decide here."

  /// Zdanie nad treścią okna otwartego na prośbę wołającego.
  public static func shownOnRequest(_ a: AgentCaller) -> String {
    let who: String
    switch a {
    case .claude: who = shownClaude
    case .codex: who = shownCodex
    case .terminal: who = shownTerminal
    }
    return "\(who) \(shownDecide)"
  }
}
