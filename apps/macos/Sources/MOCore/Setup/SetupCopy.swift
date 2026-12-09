// Angielskie napisy okna „Repair modularOS” (WP-ENABLER §2.7, §3, §5.2, §6) jako stałe, żeby testy przypinały je
// dosłownie, a okno brało je z jednego miejsca. Nazwy stron, okna i przycisków w zdaniach pochodzą ze stałych
// `Classic` i z `SetupPage.title`, nigdy z literału w zdaniu. Teksty zgód (tytuły i treści pól) nie są tu powielane: mieszkają
// w silniku (`consent catalog --json`), aplikacja i Terminal czytają je stamtąd (§3).
import Foundation

public enum SetupCopy {
  // MARK: okno i akty
  public static let windowTitle = Classic.windowTitle
  /// Szlif 14: przy wejściu z kroku Obsidian okna Set Up stare okno nosi nazwę tego kroku, żeby nie było dwóch „Set Up”.
  public static func windowTitle(fromObsidian: Bool) -> String { fromObsidian ? HubCopy.obsidianTitle : windowTitle }
  public static let menuItem = "Set Up This Mac…"
  public static let act1Title = "Set up this Mac"
  public static let act2Title = "Build your vault"

  // MARK: S1 zgody
  public static let consentsTitle = "What modularOS may do"
  /// Bez odesłania do pozycji menu: menu paska nie ma „Set Up…”, a „Get started…” nie prowadzi wprost do tej strony.
  public static let consentsSubtitle = "Tick what you want. You can change it later."
  public static let techGroupTitle = "Setting up this Mac"
  public static let dataGroupTitle = "Building your vault from your data"
  /// Dawne zdanie o konektorach, przypięte w teście logiki; okno pokazuje `Classic.connectorsLine`.
  public static let dataGroupHeader = "Folders are read here on this Mac. Gmail and Google Calendar are read through the connectors of your Claude account, so Google passes them to Anthropic. Claude Code works on your own Claude account: the text goes to Anthropic, as with everything you do in Claude Code, and nowhere else."
  public static let consentsFooter = "Nothing from your folders, Gmail or Calendar is sent to the authors of modularOS. Usage and error reports to the authors can be turned off in Settings › About. Your vault gets no online copy unless you decide to add one yourself later."
  public static let notAvailableYet = "Not available yet"
  public static let doneInTerminal = "Done in Terminal"
  public static let skippedOff = "Skipped. You turned this off."
  public static let advanced = "Advanced"
  /// Zgody techniczne już spełnione w Terminalu, zwinięte do jednego wiersza (recenzja: ekran pierwszy bez przewijania).
  public static func techDone(_ names: [String]) -> String { "Already done in Terminal: " + names.joined(separator: ", ") + "." }
  public static let continueButton = "Continue →"
  /// Pola widoczne jako niedostępne (§3.2), w tej kolejności.
  public static let unavailableSources = ["iMessage", "Apple Notes", "Slack", "Telegram"]

  // MARK: S2 lista kontrolna
  public static let everythingReady = "Everything is ready"
  public static func thingsLeft(_ n: Int) -> String { n == 1 ? "1 thing left" : "\(n) things left" }
  public static let checking = "Checking this Mac…"
  public static let fixEverything = "Fix everything"
  public static let fix = "Fix"
  public static let openTerminal = "Open Terminal"
  public static let openSettings = "Open Settings"
  public static let yourTurn = "Your turn"
  public static let showMeFirst = "Ask before each command"
  public static let checkAgain = "Check again"

  // MARK: S2a podgląd
  public static let whatImRunning = "What I'm running"
  /// Podgląd przed uruchomieniem (nic jeszcze nie działa).
  public static let whatIllRun = "What I'll run"
  public static let run = "Run"
  public static let stop = "Stop"
  public static let passwordHint = "macOS asks for your Mac password. Nothing shows while you type, that is normal."

  // MARK: S3–S5
  public static let vaultTitle = "Your vault"
  public static let createVault = "Create a new vault"
  public static let useExistingVault = "Use a vault I already have"
  public static let obsidianClickTitle = "One click in Obsidian"
  public static let obsidianTrustButton = "Trust author and enable plugins"
  public static let obsidianTrustNote = "After you trust it, the plugin runs with the same rights as you on this Mac."
  public static let skipForNow = "Skip for now"
  public static let readyTitle = "This Mac is ready"
  public static let whatWasInstalled = "What was installed"
  public static let continueToTour = "Continue to the tour →"

  // MARK: pozwolenia Claude Code (§2.7)
  public static let claudePermsSummary = "In your vault Claude edits notes freely. For anything else it asks first, including deleting files. Pushing to GitHub, sudo and downloads are blocked."
  public static let showTheFile = "Show the file"
  public static let bypassWarning = "Claude Code is set to skip permission prompts on this Mac. modularOS does not change that setting, but we recommend turning it off."

  // MARK: „What was installed”
  public static let undo = "Undo…"
  public static let copyCommand = "Copy command"
  public static let neverDeleted = "Your vault and your notes are never deleted by modularOS."

  // MARK: akt 2 (§6, §5.2)
  public static let buildFromTitle = "What to build from"
  public static let addFolder = "Add folder…"
  public static let accessTitle = "Access"
  public static let buildingTitle = "Building your vault"
  public static let watchTheDots = "Follow the agents in the widget by the notch. When one needs you, its dot turns amber."
  public static let reviewTitle = "Review the drafts"
  public static let openInObsidian = "Open in Obsidian"
  public static let nothingFinal = "Nothing is final until you approve it."
  /// Jak zatwierdzać szkice (recenzja osoby nietechnicznej, must 5).
  public static let reviewHow = "To approve a draft, open it in Obsidian and change status: draft to status: stable, or ask Claude to do it. To reject one, delete the note. Questions for you are at the end of each agent's report in Obsidian. Skipped files were empty, duplicates or held passwords; the reports say which."
  public static let draftTotals = ["draft notes", "skipped", "questions for you"]
  public static let planLimits = "The builder works within the limits of your Claude plan, one agent at a time. If the limit runs out, the agent stops; press Start later and it goes on with the next unfinished step."
  /// Pod listą źródeł, gdy konektor czeka (recenzja, nice 8).
  public static let connectorsHow = "Open Claude connectors opens Claude in your browser. Next to Gmail or Google Calendar press Connect and sign in to Google, then come back here."
  public static let continueQuestion = "Continue?"

  // MARK: stany automatu (komunikaty pod listą)
  /// Krok bez zgody. Gdzie stoi przełącznik, mówi osobne zdanie (`Classic.turnOnIn`), bo strona zależy od trybu.
  public static let needsConsent = "This step is off."
  public static let needsDeps = "Another step has to finish first."
  public static let verifyFailed = "The fix ran, but the check still fails. Press Copy details and send them to whoever helps you with modularOS."
  /// Nie twierdzi, że nic się nie zmieniło: częściowy `brew install` mógł już coś zainstalować (uwaga z weryfikacji).
  public static let commandFailed = "This step did not work. Press Copy details and send them to whoever helps you with modularOS, or paste them into a GitHub issue. Steps that already finished are listed under Installed."
  public static let copyDetails = "Copy details"
  public static let detailsTitle = "Details from the setup tool"
  public static let logFolder = "~/.modular-context/setup/log/"
  public static let cancelled = "Stopped. You can run it again any time."
  public static let timedOut = "This took too long and was stopped."
  public static let terminalOpened = "This step runs in Terminal. Follow it there; this list updates by itself."
  public static let notAdmin = "Ask the owner of this Mac to run this line."
  public static let unsupportedMac = "This Mac is not supported. modularOS needs Apple silicon and macOS 14 or later."
  public static let updateApp = "This copy of modularOS does not understand its setup tool. Update modularOS."

  // MARK: etap 2 (okno w czterech stronach)
  public static let permissionsLead = consentsSubtitle
  public static let macLead = "modularOS checks this Mac and fixes what it can. You see every command while it runs."
  /// Okno Set Up nie prowadzi do przewodnika (żadna ścieżka nie otwiera go z `firstRun`): bez obietnicy przewodnika.
  public static let readyLead = "This Mac is ready. Get started in the menu bar shows what to try next."
  public static let done = "Done"
  public static let change = "Change…"
  public static let show = "Show"
  public static let hide = "Hide"
  public static let tryAgain = "Try again"
  public static let continueShort = "Skip to the tour"
  /// D-5: przed przewodnikiem hooki zakłada krok „Connect your agents” okna „Get started” (pozycja menu paska).
  public static let hooksInTour = "Connect your agents in Get started sets these up."
  /// D-6: `repo` i `app` bez przycisku.
  public static let updateInTerminal = "To update, paste this line in Terminal: bash ~/modularos/start.sh"
  public static let updateLine = "bash ~/modularos/start.sh"
  /// Krok w Terminalu (`run: terminal`).
  public static let terminalTurn = "This step runs in Terminal. Press Open Terminal and follow it there; this list updates by itself."
  public static let terminalStopped = "Checking again after Terminal…"
  public static let obsidianTurnTitle = "Your turn · one click in Obsidian"
  public static let obsidianTurnBody = "Obsidian is open with your vault. Click Trust author and enable plugins. This row turns green by itself."
  public static let openObsidianAgain = "Open Obsidian again"
  public static func openFolderAsVault(_ path: String) -> String {
    "Vault not listed? In Obsidian choose Open folder as vault and pick \(path)."
  }
  /// Bezpiecznik albo awaria przed pierwszym wierszem (pusty strumień).
  public static let emptyStream = "The setup tool stopped before it could check anything. Check again; if it repeats, ask for help."
  /// Kod 2 silnika (zły argument, bezpiecznik): zdanie nad komunikatem silnika.
  public static let engineRefused = "The setup tool refused this request:"
  /// Build bez silnika w `Contents/Resources/enabler/` (setup-16).
  public static let noEngine = "This copy of modularOS was built without its setup tool, so it cannot check this Mac. Install modularOS with the line from the guide: bash ~/modularos/start.sh"
  public static let noEngineShort = "This build has no setup tool."
  /// Cofnięcie zgody na dane działa od razu i nie usuwa notatek.
  public static let revokedNote = "Turned off. Notes already in your vault stay; delete them yourself if you want."
  public static let foldersMax = "Up to 10 folders."
  public static let folderMissing = "This folder does not exist anymore."
  public static let removeFolder = "Remove"
  public static let vaultSheetTitle = "Where should your vault live?"
  public static let vaultName = "Name"
  public static let vaultLocal = "The vault stays on this Mac; nothing is synced or shared. An existing vault is never overwritten."
  /// Folder w iCloud Drive: zdanie „stays on this Mac” byłoby nieprawdą (recenzja, must 3).
  public static let vaultICloud = "This folder syncs through iCloud Drive, so your notes also go to Apple's iCloud. Choose a folder outside iCloud Drive to keep the vault only on this Mac."
  public static let chooseFolder = "Choose folder…"
  public static let useThisVault = "Use this vault"
  public static let cancel = "Cancel"
  public static let whatInstalledLead = "Only what modularOS installed itself. Things that were already on this Mac are not listed and are never removed."
  /// Kolejność cofania (weryfikacja, minor): cofnięcie vaulta i wtyczki używa skryptów z aplikacji.
  public static let undoOrder = "To remove everything, undo from the top of the list down. The modularOS app goes last: undoing the vault and the plugin uses files inside it."
  /// Ostrzeżenia przy cofaniu (recenzja, nice 11).
  public static func undoWarning(_ step: SetupStepID) -> String? {
    switch step {
    case .brew: return "Everything installed with Homebrew stops working too: Python, Node, Git helpers and Obsidian."
    case .clt: return "Git and the build tools stop working. Homebrew and modularOS updates need them."
    case .app: return "Undo the vault and the plugin first: their undo uses files inside the app."
    case .packages: return "modularOS and its Claude Code hooks may stop working without Node and Python."
    default: return nil
    }
  }
  public static let nothingInstalled = "modularOS has not installed anything on this Mac yet."
  public static let undoConfirmTitle = "Undo this?"
  public static let undoConfirmRun = "Undo"
  public static let copied = "Copied."
  // Budowniczy (strona „Your vault”).
  public static let builderLead = "Claude reads only the sources you turn on and writes drafts into your vault. Nothing is final until you approve it."
  public static let start = "Start"
  public static let buildAgain = "Build again"
  public static let openConnectors = "Open Claude connectors"
  public static let openFullDiskAccess = "Open Settings"
  public static let fullDiskRestart = "After you switch it on, quit and reopen modularOS."
  public static let interviewSource = "Always on · 3–4 questions about you and your work."
  public static let whatsAppNotInBuild = "Coming later"
  public static let builderNeedsVault = "Set up your vault on " + Classic.thisMac + " first."
  public static let builderNeedsService = "The " + Classic.helper + " is not running. Start it on " + Classic.thisMac + " first."
  public static let builderStopped = "Stopped. Press Start to continue where it left off."
  public static let buildVaultButton = "Build your vault…"
  public static let buildVaultHint = "Optional, any time later: Build your vault… lets Claude draft your first notes from the sources you choose."
  public static let thisMacRow = "This Mac"

  // MARK: gotowa aplikacja z obrazu .dmg

  /// Usługa przed gestem: co „Start” zmieni (ścieżki).
  public static let serviceStartDetail = "Not started. Start keeps its data in ~/.modular-context/dock."
  public static let serviceStart = "Start"
  public static let serviceWaitsForChoice = "Waits for your choice above."

  // Wiersz wyboru wobec instalacji ze źródeł.
  public static let sourceTitle = "modularOS built from source is on this Mac"
  public static let sourceLead = "Choose which copy runs. Until you choose, nothing changes. Closing this window quits this copy."
  public static let sourceRow = "Source build"
  public static let sourceAsk = "Found on this Mac."
  public static let useThisApp = "Use this app"
  public static let keepSourceBuild = "Keep the source build"
  public static let sourceChecking = "Checking what would change…"
  public static let sourceConfirm = "These get a backup first, then point to this app. Your data stays."
  public static let switchButton = "Switch"
  public static let sourceSwitching = "Switching…"
  public static let sourceSwitched = "This app is in use. The previous entries are kept in a backup."
  public static let goBackToSource = "Go back to the source build"
  public static let sourceKept = "Kept. This copy does not start its service."
  public static let sourceKeptNext = "Quit this copy and open the source build."
  public static let quitThisCopy = "Quit this copy"
  public static let sourceReverting = "Putting the source build back…"

  /// Ślad instalacji ze źródeł jednym zdaniem (ścieżki z `tilde`).
  public static func evidence(_ e: SourceInstallEvidence, tilde: (String) -> String) -> String {
    switch e {
    case .serviceRunning: return "Its service is running."
    case let .launchAgent(p): return "Login item: " + tilde(p)
    case let .hooksPointElsewhere(p): return "Agent hooks point to " + tilde(p)
    case .hooksEditedByHand: return "Agent hooks were edited by hand."
    case let .otherBundle(p): return "Another copy: " + tilde(p)
    case let .sourceCode(p): return "Source code: " + tilde(p) + " (kept)"
    case let .dataFolder(p): return "Data: " + tilde(p) + " (kept either way)"
    }
  }

  /// Okno w nowym wyglądzie (zwykłe okno z paskiem tytułu i paskiem bocznym stron): wszystkie jego teksty, także dla
  /// stron „What modularOS may do”, „Your vault” i „Installed by modularOS”. Dawne stałe wyżej zostają dla starego
  /// przewodnika, Health Check i testów silnika.
  public enum Classic {
    // MARK: okno i pasek boczny
    public static let windowTitle = "Repair modularOS"
    /// Przy wyborze wobec budowy ze źródeł.
    public static let chooseTitle = "Choose which modularOS runs"
    public static let thisMac = "This Mac"
    public static let consents = "What modularOS may do"
    public static let vault = "Your vault"
    public static let installed = "Installed by modularOS"

    // MARK: strona This Mac
    /// Zdanie pod tytułem strony. Prawdziwe w obu trybach: z „Show each step before it runs” polecenia są widoczne
    /// przed uruchomieniem, bez niego w trakcie.
    public static func macLead(showFirst: Bool) -> String {
      "modularOS checks what it needs and fixes it when you click. You see every command "
        + (showFirst ? "before it runs." : "while it runs.")
    }
    public static let fixEverything = "Fix everything"
    public static let checkAgain = "Check again"
    public static let done = "Done"
    public static func fixEverythingHelp(_ n: Int) -> String {
      (n == 1 ? "1 step" : "\(n) steps") + ", one after another."
    }
    /// Przed gestem kolejka uruchamia też pomocnika: zdanie przy „Fix everything”.
    public static let fixEverythingStartsHelper = "This also starts the modularOS helper."
    public static let doneInTerminal = "Done in Terminal"
    public static let show = "Show"
    public static let hide = "Hide"

    // MARK: kroki po ludzku (tytuł, zdanie, przycisk)
    public static let helper = "modularOS helper"
    public static let helperBody = "Runs on this Mac so the notch can show your agents. Nothing leaves this Mac."
    public static let startHelper = "Start modularOS"
    public static let restart = "Restart"
    public static let hooks = "Connection to your agents"
    public static let hooksBody = "Lets modularOS see what Claude Code and Codex need from you."
    public static let connect = "Connect…"
    public static let hooksFailed = "Something is off. Press Connect… to see what."
    public static let signedIn = "Signed in to Claude"
    public static let signIn = "Sign in…"
    public static let signInBody = "A Terminal window opens. Follow what it says, then come back here."
    public static let plugin = "Obsidian plugin"
    public static let pluginOn = "Obsidian plugin turned on"
    public static let claudePerms = "What Claude may do in your vault"
    public static let showEachStep = "Show each step before it runs"
    public static let showEachStepBody = "modularOS shows the commands of each step and waits for Run before it changes anything."
    public static let fix = "Fix"

    // MARK: stan wiersza (dla czytnika ekranu; na ekranie mówi to znak)
    public static let stateDone = "Done"
    public static let stateToDo = "To do"
    public static let stateWaits = "Waits"
    public static let stateWorking = "Working"
    public static let stateError = "Error"
    public static let stateOff = "Off"
    public static let stateNeedsPermission = "Needs permission"

    // MARK: szuflada kroku
    public static let willRun = "modularOS will run:"
    public static let run = "Run"
    public static let cancel = "Cancel"
    public static let working = "Working…"
    public static let stop = "Stop"
    public static let tryAgain = "Try again"
    public static let showDetails = "Show details"
    public static let hideDetails = "Hide details"
    public static let copyDetails = "Copy details"
    public static let copy = "Copy"
    public static let copied = "Copied."
    public static let openTerminal = "Open Terminal"
    public static let openObsidian = "Open Obsidian"
    /// Kod wyjścia w szczegółach błędu.
    public static func exitCode(_ c: Int) -> String { "Exit code: \(c)" }

    // MARK: zdania, które wskazują stronę albo przycisk (oba tryby; nazwy ze stałych)

    /// Strona z przełącznikami zgód: przy budowie ze źródeł „What modularOS may do”, w gotowej aplikacji „Your vault”.
    public static func consentsPage(readyApp: Bool) -> String { SetupPage.shown(.permissions, readyApp: readyApp).title }
    /// Krok albo źródło bez zgody: gdzie włączyć.
    public static func turnOnIn(readyApp: Bool) -> String {
      "Turn on its switch on the “" + consentsPage(readyApp: readyApp) + "” page, then click " + save + "."
    }
    /// Źródło albo etap budowniczego wyłączony.
    public static func offTurnOn(readyApp: Bool) -> String { "Off. " + turnOnIn(readyApp: readyApp) }
    /// Dopisek do zdania silnika o kroku zależnym od zgody („Only needed if you turn on …”).
    public static func switchIsOn(readyApp: Bool) -> String {
      "Its switch is on the “" + consentsPage(readyApp: readyApp) + "” page."
    }
    /// Krok czeka na inne kroki (nazwy po ludzku, jak w wierszach strony).
    public static func waitsFor(_ names: [String]) -> String { "Waits for " + names.joined(separator: ", ") + "." }
    /// Gotowa aplikacja bez Pythona albo Gita: wiersz na This Mac bez poleceń Terminala (zaczyna się od prefiksu
    /// zdania silnika, więc strona „Your vault” rozpoznaje ten stan tak samo).
    public static let noVaultToolsRow = engineNoVaultToolsPrefix + " 3.10 or newer and Git, which this Mac does not have yet."
    /// Przygotowanie vaulta przerwane przez narzędzie instalacji.
    public static func prepareStopped(_ code: Int32, retry: Bool) -> String {
      "Preparing the vault stopped (code \(code))." + (retry ? " Check " + thisMac + ", then click " + SetupCopy.start + " again." : "")
    }

    /// Błąd trasy budowniczego na stronie „Your vault”: usługa nosi nazwę wiersza tego okna („modularOS helper” na
    /// This Mac), a zdanie wskazuje stronę, która istnieje; dwa zdania bez nazwy miejsca jak w `VaultBuilderClient.sentence`.
    public static func builderSentence(_ code: String) -> String {
      switch code {
      case "unreachable", "timeout": return "The " + helper + " did not answer. Start it on " + thisMac + ", then click " + SetupCopy.start + " again."
      case "provider-unavailable": return "Claude Code was not found. Check " + thisMac + ", then click " + SetupCopy.start + " again."
      case "agent-caller", "peer-unknown": return "The " + helper + " did not trust this request. Quit and reopen modularOS."
      case "rate-limit", "no-host": return VaultBuilderClient.sentence(code)
      default: return "The " + helper + " said no (\(code)). Click " + SetupCopy.start + " to try again."
      }
    }

    // MARK: okno Health (wiersz This Mac i przycisk, który otwiera to okno)
    public static let openRepair = "Open Repair…"
    public static func healthLeft(_ n: Int) -> String { SetupCopy.thingsLeft(n) + "." }
    public static let healthCheckFailed = "The setup check did not finish. Click " + openRepair + " to see why."

    // MARK: brak silnika
    public static let noEngineTitle = "This copy cannot check this Mac"

    // MARK: strony S2 (zgody, vault, Installed)
    public static let consentsLead = "Turn on what you want. Nothing changes until you click Save."
    public static let save = "Save"
    public static let addFolder = "Add folder…"
    public static let foldersHelp = "Up to 10 folders."
    public static let remove = "Remove"
    public static let undo = "Undo…"
    public static let copyCommand = "Copy command"
    public static let installedLead = "Only what modularOS installed itself. Things that were already on this Mac are not listed and are never removed."

    // MARK: zgody (strona „What modularOS may do” przy budowie ze źródeł, strona „Your vault” w gotowej aplikacji)
    /// Grupy przełączników.
    public static let setupGroup = "What modularOS may set up"
    public static let sourcesGroup = "Sources for your vault"
    /// Jedno zdanie po ludzku przy każdym źródle: co modularOS z nim zrobi (tytuł zostaje z silnika).
    public static func consentLine(_ id: SetupConsentID, codexOnMac: Bool = false) -> String {
      switch id {
      case .claude:
        return codexOnMac
          ? "Optional, because Codex is already on this Mac: installs Claude Code and opens the sign-in page for your Claude account."
          : "Installs Claude Code on this Mac and opens the sign-in page for your Claude account."
      case .obsidian: return "Installs Obsidian with the modular-context plugin and makes a vault folder on this Mac where your notes live."
      case .tools: return "Installs Apple's developer tools, Homebrew, Python, Node and Git, each listed under Installed by modularOS."
      case .admin: return "Lets Terminal ask for your Mac password for two installs; you type it there and modularOS never sees it."
      case .app: return "Downloads the source code and builds modularOS on this Mac."
      case .files:
        return "Claude reads documents from the folders you add and writes draft notes into your vault; their text goes to Anthropic through your Claude account, and modularOS tells Claude never to change or move the files."
      case .gmail:
        return "Claude reads your email from the last 30 days through your Claude account and writes draft notes about people and projects into your vault; modularOS never asks it to send or delete mail."
      case .calendar:
        return "Claude reads your events from 30 days back to 30 days ahead through your Claude account and writes draft notes about who you meet into your vault; modularOS never asks it to create or change events."
      case .whatsapp, .imessage, .notes, .slack, .telegram: return comingLater
      }
    }
    public static let comingLater = "Coming later"
    /// Wiersze źródeł, których nie ma w tym wydaniu (wyszarzone): WhatsApp osobno, reszta jednym wierszem.
    public static let comingLaterSources = ["WhatsApp", SetupCopy.unavailableSources.joined(separator: ", ")]
    public static let interview = "Interview"
    public static let interviewLine = "Always on: when you press Start, Claude asks you 3–4 questions about you and your work."
    /// „Save” nieaktywny: dlaczego.
    public static let saveNothing = "Nothing to save."
    public static let saving = "Saving…"
    public static let saveMissingFolder = "Remove the folder that no longer exists, then click Save."
    public static let saveHelp = "Your choices are kept only after you click Save."
    /// Zapis przerwany przez silnik: po ludzku, co się stało (stan zapisany odczytany na nowo).
    public static let savePartial = "Only some of your choices were saved. Click Save to try the rest again."
    public static let saveNone = "Nothing was saved. Click Save to try again."
    /// Pod zdaniem o przerwanym zapisie: źródło, którego nie zapisano (tytuł z katalogu zgód, nie identyfikator).
    public static func notSaved(_ title: String) -> String { title + " was not saved." }
    /// Przy włączonym źródle danych: wyłączenie działa od razu i nie kasuje notatek.
    public static let revokeNow = "Turning this off stops it right away; notes already in your vault stay."
    public static let folderMissingValue = "No longer exists"
    public static func foldersCount(_ n: Int) -> String { "\(n) of 10 folders." }
    /// Zdanie o konektorach pod źródłami: zgodne ze zdaniem przy folderach (ich tekst też idzie do Anthropic).
    public static let connectorsLine = "Claude reads your folders on this Mac, and their text goes to Anthropic through your Claude account. Gmail and Google Calendar are read through the connectors of your Claude account, so Google passes them to Anthropic. Claude Code works on your own Claude account: the text goes to Anthropic, as with everything you do in Claude Code, and nowhere else."
    public static let openConnectorsNote = "Opens claude.ai in your browser; nothing is sent from this Mac."

    // MARK: strona „Your vault”
    public static let vaultLead = "Claude reads only the sources you turn on and writes drafts into your vault. Nothing is final until you approve it."
    /// Gotowa aplikacja bez Pythona albo Gita: jedno zdanie bez poleceń Terminala.
    public static let vaultNoTools = "This Mac does not have Python and Git yet, which the vault builder needs, so it cannot start here."
    /// Prefiks zdania silnika o braku narzędzi vaulta (rozpoznanie stanu, nie tekst na ekranie).
    public static let engineNoVaultToolsPrefix = "Not available in this build without Python"
    public static let buildGroup = "Build"
    public static let startLine = "The builder works within the limits of your Claude plan, one agent at a time."
    public static let building = "Building your vault"
    public static let watchTheDots = "Follow the agents in the widget by the notch. When one needs you, its dot turns amber."
    public static let canClose = "You can close this window. The agents keep working in Obsidian; Stop pauses them after the current step."
    public static let review = "Review the drafts"
    public static let consentsLink = "Choose sources…"

    // MARK: arkusz vaulta
    public static let vaultKind = "Vault"
    public static let newVault = "New vault"
    public static let existingVault = "A vault I have"
    public static let vaultFolder = "Folder"
    public static let noFolderChosen = "No folder chosen."
    public static let vaultSheetNote = "Nothing is saved until you click Use this vault."

    // MARK: Installed
    public static let undoTitle = "Undo this?"
    public static let undoRuns = "modularOS will run exactly this:"
    public static let undoNoCommand = "No command is needed; modularOS only updates its list."
    public static let noCommand = "No command to copy."
  }

  /// Błąd przepięcia albo powrotu jednym zdaniem.
  public static func switchError(_ e: SourceSwitchError, tilde: (String) -> String) -> String {
    switch e {
    case .blocked(.serviceRunningElsewhere):
      return "The source build's service is running. Quit the source build of modularOS first, then press Use this app."
    case let .blocked(.notAFile(p)): return tilde(p) + " is a link or not a plain file. Nothing was changed; switch it by hand."
    case .blocked(.previewFailed): return "The hooks preview did not finish. Nothing was changed."
    case .backupFailed: return "The backup could not be written. Nothing was changed."
    case let .switchFailed(_, restored):
      return restored ? "Switching stopped. Everything was put back as it was." : "Switching stopped and not everything was put back. The backup is in ~/Library/Application Support/moduleONE/source-switch."
    case let .changedSince(paths):
      return paths.isEmpty ? "There is no backup to go back to." : "Changed since the switch, so nothing was put back: " + paths.map(tilde).joined(separator: ", ")
    case let .restoreFailed(paths): return "Could not put back: " + paths.map(tilde).joined(separator: ", ") + ". The backup is in ~/Library/Application Support/moduleONE/source-switch."
    }
  }
}
