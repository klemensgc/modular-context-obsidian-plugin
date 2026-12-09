// Onboarding 2, pakiet A: teksty okna „Set Up” dosłownie z projekt.md §5–§6 (EN, proste zdania). Testy przypinają
// je w `HubCopyTests`; zmiana tekstu = zmiana tu i w projekcie.
import Foundation

public enum HubCopy {
  public static let windowTitle = "Get started"
  public static let menuItem = "Get started…"
  public static let groupStart = "Get started"
  public static let groupOptional = "Optional"

  // stany w pasku
  public static let done = "Done", skipped = "Skipped", needsYou = "Needs you", needsClaude = "Needs Claude or Codex"
  public static let reading = "Reading", oneOfTwo = "1 of 2", readNoNotesYet = "Read", writing = "Writing", later = "Later", new = "New"
  public static let seen = "Seen", off = "Off", on = "On", notForMe = "Not for me", allGood = "All good"
  public static let afterLearn = "After Learn", installed = "Installed", connected = "Connected", signIn = "Sign in"
  public static func nOn(_ n: Int) -> String { "\(n) on" }
  public static func nToFix(_ n: Int) -> String { "\(n) to fix" }

  // przyciski
  public static let `continue` = "Continue", doneForNow = "Done for now", skip = "Skip", notNow = "Not now"
  public static let tryAgain = "Try again", stop = "Stop", close = "Close", gotIt = "Got it"

  // nazwy kroków (pasek)
  public static let stepConnect = "Connect your agents", stepGlauka = "Meet Glauka", stepLearn = "Learn how you work"
  public static let stepAdvisors = "Pick your advisors", stepTry = "Try this now", stepPhone = "Phone"
  public static let stepSecrets = "Secrets", stepObsidian = "Obsidian", stepThisMac = "This Mac", stepWhatsNew = "What's new"
  public static let stepReview = "Review what it learned", stepTailscale = "Tailscale"

  // lista „Get started”: pięć pozycji, zielony znak = zrobione, pomarańczowa obwódka = następny krok
  public static func checklistSub(_ done: Int, _ total: Int) -> String { "\(done) of \(total) done. Take them in any order." }
  public static let checklistFooter = "You can reopen this list from the menu bar at any time."
  public static let back = "Get started"
  public static let connectTodo = "Lets modularOS see what Claude Code and Codex need from you."
  public static let connectDone = "Your agents report to modularOS."
  public static let connectOutdated = "Connected, but out of date after an app update."
  public static let connectAction = "Connect", updateAction = "Update", startAction = "Start", openAction = "Open"
  public static let learnTodo = "Reads the prompts you already typed, on this Mac, after you allow it. Then you write notes together with Claude."
  public static func learnRead(_ prompts: Int) -> String {
    "Read \(count(prompts, "past prompt")) on this Mac. Next: write your notes together with Claude."
  }
  public static func learnDone(_ prompts: Int) -> String { "Read \(count(prompts, "past prompt")) on this Mac. Nothing left your computer." }
  public static let learnReadingRow = "Reading on this Mac. You can close this window."
  public static let learnSkippedRow = "Skipped. Start it whenever you like."
  public static let reviewText = "How you work, and who should be asked about what."
  public static let reviewWaiting = "Available after Learn writes your first notes."
  public static let reviewAction = "Review"
  public static let reviewTitle = "Review what it learned"
  public static let obsidianTodo = "Your notes next to your agents. modularOS installs it for you."
  public static let obsidianPluginOff = "Turn on the Obsidian plugin first. It's off in Settings › Plugins."
  public static let openPlugins = "Open Plugins"
  public static let obsidianDone = "Found on this Mac."
  public static let tailscaleTodo = "Needed for Multiplayer and to reach this Mac from your phone. You'll sign in once in your browser."
  public static let tailscaleInstalled = "Installed. Open it and allow the VPN when macOS asks. This may wait for you in System Settings."
  public static let tailscaleNeedsLogin = "Sign in once in your browser. This list notices when you're connected."
  public static let tailscaleDone = "This Mac is on your private network."
  public static let skippedRow = "Skipped. It stays on this list."
  public static let download = "Download", openTailscale = "Open Tailscale", cancel = "Cancel"
  public static func downloading(_ pct: Int?) -> String { pct.map { "Downloading… \($0)%" } ?? "Downloading…" }
  public static let verifying = "Checking the download is genuine…"
  public static let installingNow = "Installing…"
  public static let finishInInstaller = "Finish in the Installer window. This list notices when it's done."
  public static let cancelling = "Cancelling…"
  public static let installFailed = "Couldn't install it here. Download it from the maker's website instead."
  public static let tailscaleTitle = "Tailscale"
  public static let tailscaleLead = "Tailscale is a private network between your own devices. modularOS uses it for Multiplayer and to reach this Mac from your phone. Nothing is opened to the internet."

  // pierwsze okno: trzy kroki do pierwszego agenta, reszta pod „More”
  public static func firstSub(_ done: Int) -> String { "\(done) of 3 done." }
  public static let checking = "Checking this Mac…"
  public static let claudeRequired = "modularOS works with Claude Code. You need a paid Claude plan."
  /// Codex na Macu, Claude Code brak: co działa, bez wymagania (sesje Codexa pokazują się bez Claude Code).
  public static let claudeMissingCodex = "Claude Code isn't on this Mac. Your Codex sessions show without it."
  public static let stepStart = "Start modularOS"
  public static let startLead = "Runs a small helper on this Mac so the notch can show your agents. Nothing leaves this Mac."
  public static let startButton = "Start modularOS"
  public static let starting = "Starting…"
  public static let running = "Running."
  public static let stoppedRow = "The helper is not running. Start it again."
  public static let chooseFirstRow = "This Mac also has modularOS built from source. Choose which one to use before you start."
  public static let keepSourceRow = "This Mac uses modularOS built from source, so this copy stays off."
  public static let quitThisCopy = "Quit this copy"
  public static let connectLocked = "Available after Start modularOS."
  public static let connectSkippedRow = "Skipped. The notch shows basic status only."
  public static let stepFirstAgent = "Start your first agent"
  public static let firstAgentLead = "From the notch, in one click."
  /// Krok 3 z Claude Code: pierwszym agentem jest Claude w folderze przewodnika („Set up with Claude”).
  public static let firstAgentGuideLead = "Your first agent is Claude, in a Terminal window. It checks that modularOS works and stays to answer your questions."
  /// Krok 3: przycisk otwiera pole „+” przewodnika; agent rusza dopiero po „Start” w polu.
  public static let setUpWithClaude = AgentCopy.setUpWithClaude
  /// Krok 3: minęło `GuideStartWatch.waitSeconds` od „Start”, a Claude nie odpowiedział.
  public static let guideNoAnswer = "Claude hasn't answered yet. It may be waiting for you in the Terminal window: to sign in, to trust the folder or to confirm a one-time notice."
  public static let showTerminal = "Show Terminal"
  public static let firstAgentLocked = "Available after you connect your agents."
  public static let firstAgentDone = "Your first agent is at the notch."
  public static let notchNotReady = "The notch isn't ready yet. Wait a moment, then try again."
  /// Przykładowe zadanie w polu „+” (zaznaczone: pisanie je zastępuje).
  public static let firstAgentExample = "Look at this folder and tell me in three sentences what it is."
  public static let more = "More"
  public static let repairTitle = "Repair this install"
  public static let repairText = "Checks what modularOS needs on this Mac and fixes it, one step at a time."
  public static let repairAction = "Open"
  /// Prawdziwe zdanie o tym, dlaczego pomocnik nie ruszył (bez nazw procesów i portów).
  public static let failCrashLoop = "The helper stopped several times in a row. Try again. If it keeps stopping, restart your Mac."
  public static let failLaunch = "The helper couldn't start on this Mac. Try again."
  public static let failOrphan = "An earlier helper is still running and couldn't be stopped. Restart your Mac, then try again."
  public static let failForeign = "Another copy of modularOS is already running on this Mac. Quit it, then try again."
  public static let failPort = "Another app is using the connection modularOS needs. Quit that app, then try again."

  // Connect (zmiany)
  public static let connectNext = "Next: meet Glauka, 1 minute. Every step can be skipped, and " + windowTitle + " keeps your place."
  /// Bez Claude Code „Continue” omija Glaukę i prowadzi do Learn.
  public static let connectNextLearn = "Next: learn how you work, 1 minute. Every step can be skipped, and " + windowTitle + " keeps your place."
  public static let takeTour = "Take the tour · 1 min"
  public static let undo = "Undo"
  public static let hooksOutdatedLead = "modularOS changed in the last update. Update the connection so new sessions keep reporting."
  public static let hooksOutdatedRow = "Connected, but out of date after an app update."
  public static let update = "Update"
  /// „Replaces N entries in ~/.claude/settings.json. …” — N i ścieżka z podglądu `install --dry-run`.
  public static func hooksOutdatedNote(_ n: Int?, path: String?) -> String {
    let what = n.map { $0 == 1 ? "1 entry" : "\($0) entries" } ?? "the modularOS entries"
    return "Replaces \(what) in \(path ?? "~/.claude/settings.json"). Your own hooks stay as they are."
  }

  // Meet Glauka
  public static let glaukaTitle = "Meet Glauka"
  public static let glaukaLead = "Glauka is the owl on your desktop. Tell her what you want; she writes the prompt and offers to send it to the right agent. Nothing is sent until you click."
  public static let glaukaType = "Type", glaukaTypeText = "Hover over her, click Write and start typing.", glaukaTypeTrail = "No permission needed"
  public static let glaukaTalk = "Talk", glaukaTalkText = "Hover over her, click Speak and talk.", glaukaAsks = "macOS asks the first time"
  public static let glaukaLook = "Look ⌥V", glaukaLookText = "She reads the window in front and drafts from it."
  public static let glaukaTry = "Try it: click Write next to the owl and type", glaukaTryExample = "summarize today's changes"
  public static let glaukaShortcuts = "Glauka thinks with Claude Code or Codex on your own plan. Two shortcuts are on: ⌥V looks, ⌥G shows or hides her."
  public static let changeShortcuts = "Change shortcuts", showMeGlauka = "Show me Glauka"
  public static let glaukaMetTitle = "You've met Glauka"
  public static let glaukaMetLead = "She stays on your desktop. ⌥G hides her and brings her back."
  public static let glaukaMetUsed = "You sent her your first sentence.", used = "Used"
  public static let glaukaMetMic = "Microphone and speech recognition are allowed.", allowed = "Allowed"
  public static let glaukaMetScreen = "Screen recording is allowed. It starts working after modularOS restarts.", restart = "Restart"
  /// Limity wywołań modelu w usłudze (`CALLS_HARD_HOUR` i `CALLS_HARD_DAY` w `core/packages/daemon/src/core/glauka-files.ts`);
  /// test `HubLimitTests` porównuje je z plikiem usługi.
  public static let callsPerHour = 60, callsPerDay = 800
  public static let glaukaLimits = "Glauka thinks with Claude Code or Codex on your own plan. modularOS stops at \(callsPerHour) model calls an hour and \(fmt(callsPerDay)) a day."
  public static let glaukaSettings = "Glauka settings"
  /// Brak Claude Code: osobne zdanie dla Glauki, doradców i notatek (każdy ekran mówi, co działa bez Claude).
  public static let glaukaNeedsClaude = "Glauka needs Claude Code or Codex. She thinks with either one on your own plan. Your sessions show at the notch without her."
  public static let installClaude = "Install Claude Code"

  // arkusze zgód (wspólny wzór: `PermissionCopy`)
  public static let talkSheetTitle = "Talking to Glauka needs two permissions"
  public static let talkSheetLead = PermissionCopy.lead + " Nothing is recorded until you click Speak."
  public static let talkMicWhy = "So Glauka hears you when you click Speak."
  public static let talkSpeechWhy = "Turns your words into text on this Mac."
  public static let talkTypeStillWorks = "You can still type to Glauka."
  public static let allow = PermissionCopy.allow
  public static let lookSheetTitle = "Look needs one permission"
  public static let lookSheetLead = PermissionCopy.lead + " Glauka looks only when you ask, and only at the window in front."
  public static let lookScreenWhy = "Lets her read the window in front."
  public static let openSettings = PermissionCopy.openSettings

  // Learn
  public static let learnTitle = "Let modularOS learn how you work"
  public static let learnLead = "Glauka can read the prompts you already typed to your agents, so her drafts and your advisors start from how you really work."
  /// Z Claude Code przy wyłączonym dodatku Glauka: bez szkiców Glauki i doradców; dawne prompty służą notatkom, które
  /// piszesz z Claude (pole „+” superagenta czyta je dopiero z pliku „What your superagent knows”, o czym mówi `nextIfValue`).
  public static let learnLeadNoGlauka = "modularOS can read the prompts you already typed to your agents and keep them on this Mac, so your notes start from how you really work."
  /// Bez Claude Code: sam odczyt, jak `sendsValueNoClaude`.
  public static let learnLeadNoClaude = "modularOS can read the prompts you already typed to your agents and keep them on this Mac. You can search them in Agent Gallery."
  public static let readsFrom = "Reads from", readsFromValue = "~/.claude and ~/.codex on this Mac"
  public static let readsFromCodex = "~/.codex on this Mac"
  public static let howMuch = "How much"
  public static let keeps = "Keeps", keepsValue = "Only the prompts you typed, with passwords, keys and personal data masked. Stays on this Mac."
  public static let sends = "Sends to a model", sendsValue = "Nothing. This step reads on this Mac only. Later, Glauka's drafts include your latest 50 prompts. You can set that to 0. Notes you approve go to your file “What your superagent knows”, which the superagent sends with the prompts it prepares."
  /// Bez szkiców Glauki (bez Claude Code albo z wyłączonym dodatkiem Glauka): ta sama stała na ekranie Learn i u przewodnika.
  public static let sendsValueNoClaude = "Nothing. This step reads on this Mac only."
  /// Jedno zdanie: notatki piszą się w osobnej sesji Claude Code w Terminalu, otwieranej z ekranu wyniku.
  /// Zdanie mówi też, że zatwierdzone notatki trafiają do pliku superagenta (wysyłanego do modelu przy „Prepare”).
  public static let nextIf = "Next, if you want", nextIfValue = "Write notes about how you work with Claude, in Terminal, in your own Claude Code session; the notes you approve also go to your file “What your superagent knows”, which the superagent sends to the model only when it prepares a prompt."
  /// Dopisek tylko wtedy, gdy przewodnik ruszy dopiero po zgodzie (skill notatek trafia do jego folderu przy „Start”).
  /// Okno otwarte z trwającej rozmowy przewodnika (`show past-prompts`) albo przy żywej sesji przewodnika go nie ma:
  /// ta rozmowa skilla notatek już nie dostanie.
  public static let nextIfGuide = "When you ask the modularOS guide to set up the superagent, it can show your masked prompts to Claude in that chat, only after you say yes there."
  public static let nextIfNoClaude = "Notes need Claude Code. Without it this step only reads."
  public static let leavesOut = "Leaves out", change = "Change…"
  public static func leavesOutValue(_ k: Int, _ n: Int) -> String { "\(k) of \(count(n, "project")) that \(n == 1 ? "looks" : "look") private" }
  public static let learnSoFar = "So far modularOS has only counted files and read folder names. You can delete everything later."
  public static let allowAndRead = "Allow and read"
  public static let projectsTitle = "Which projects may be read?"
  public static let projectsLead = "Projects with “private”, “personal”, “finance” or “secret” in their path are off. Turn any project on or off."
  public static let looksPrivate = "looks private · off"
  public static func moreProjects(_ n: Int) -> String {
    "\(count(n, "more project", plural: "more projects")) \(n == 1 ? "is" : "are") included. Counts are lines of history, not prompt text."
  }
  public static let turnAllOff = "Turn all off"
  public static let readingTitle = "Reading your sessions", readingLead = "Nothing leaves this Mac in this step."
  public static func filesProgress(_ d: Int, _ t: Int) -> String { "\(fmt(d)) of \(count(t, "file"))" }
  public static let readingNote = "You can close this window. Reading continues in the background, and " + windowTitle + " shows the progress when you come back."
  public static let readTitle = "Read. This is your work right now."
  /// `local == false`, gdy automat z wcześniejszej wersji wysłał już prompty do modelu albo budowa trwa — wtedy zdanie
  /// o tym, że nic nie opuściło Maca, byłoby nieprawdą i go nie ma.
  public static func readLead(_ p: Int, _ n: Int, _ since: String, local: Bool = true) -> String {
    "modularOS has read your past prompts: \(fmt(p)) from \(count(n, "project")), \(since) to today." + (local ? " Nothing has left this Mac." : "")
  }
  public static let terminalBoxTitle = "Write your notes together, in Terminal"
  public static let terminalBoxText = "Claude Code opens in your notes folder with the modularOS notes skill. It shows what it found in your prompts, asks how you work, and writes a note only after you say yes. Each note you approve is also added to your file “What your superagent knows”. It runs in your own Claude Code session, on your plan, with the model you pick there."
  public static let openInTerminal = "Open in Terminal", copyCommand = "Copy command", goToConnect = "Go to Connect"
  public static let notesNeedConnect = "Notes need Claude Code. Install it in Connect your agents, then come back here."
  public static let notesFailed = "modularOS could not prepare the notes folder. Try again, or copy the command and run it yourself."
  public static let notesOpened = "Terminal is open. Answer Claude there; this window updates when the first note is written."
  public static let notesCopied = "Copied. Paste it into Terminal and press Return."
  public static let earlierBuildTitle = "Automatic notes"
  public static func earlierBuild(_ used: Int, _ planned: Int) -> String {
    "Started in an earlier version. \(used) of \(max(used, planned)) model calls used."
  }
  public static let notesBoxTitle = "Turn them into notes?"
  public static let notesBoxText = "Glauka sends your masked prompts to Claude on your account and writes short notes: your topics, preferences and decisions."
  public static let last30 = "Last 30 days", everything = "Everything"
  public static func planLine(_ p: LearnPlanItem) -> String {
    "\(fmt(p.prompts)) prompts · about \(p.calls) model calls · about \(p.minutes) min"
  }
  public static let buildMyVault = "Build my vault", seeYourPrompts = "See your prompts"
  public static let writingTitle = "Writing your notes"
  public static let writingLead30 = "Masked prompts from the last 30 days go to Claude on your account, in batches."
  public static let writingLeadAll = "All your masked prompts go to Claude on your account, in batches."
  public static func batch(_ x: Int, _ y: Int) -> String { "batch \(x) of \(y)" }
  public static func callsUsed(_ u: Int, _ c: Int) -> String { "\(u) of \(max(u, c)) model calls used" }
  public static let writingNote = "You can close this window. The menu bar tells you when the notes are ready."
  public static let learnedTitle = "Here's what I learned"
  public static func learnedLead(_ p: Int, _ n: Int, _ from: String, _ to: String) -> String {
    "From \(count(p, "prompt")) in \(count(n, "project")), \(from) to \(to)."
  }
  public static func notesCount(_ total: Int, _ t: Int, _ p: Int, _ d: Int) -> String {
    "\(count(total, "note")) in your vault: \(count(t, "topic")), \(count(p, "preference")), \(count(d, "decision")). They are plain files. Edit or delete any of them."
  }
  public static let openYourVault = "Open your vault", deleteEverything = "Delete everything…"
  public static let learnSkipped = "Skipped. Nothing was read except file counts and folder names."
  /// „Not now” w oknie otwartym na prośbę agenta: ekran zostaje z tym zdaniem i przyciskiem „Done”.
  public static let learnSkippedConfirm = "Skipped: nothing was read, and you can start this any time from the Get started list."
  public static let startNow = "Start now"
  public static let readNoNotes = "Your prompts are read. Notes are not written."
  public static let readSavedNoNotes = "Your prompts are read and saved on this Mac. The notes are not written yet."
  public static func menuLearning(_ percent: Int) -> String { "Learning how you work · \(percent)%" }
  public static let menuNotesReady = "Your notes are ready · See what Glauka learned"

  // błędy Learn (§5)
  /// Jedno zdanie, także gdy jedyną rozmową na Macu jest przewodnik (jej usługa nie liczy).
  public static let nothingToRead = "Nothing to read yet: work with your agents for a few days, then come back."
  public static let checkAgain = "Check again"
  public static func filesLeftOut(_ n: Int) -> String {
    "\(count(n, "file")) could not be read and \(n == 1 ? "was" : "were") left out. The rest is saved."
  }
  public static func readStopped(_ d: Int, _ t: Int) -> String {
    "Stopped. \(fmt(d)) of \(count(t, "file")) read and saved. Continue any time."
  }
  public static let continueReading = "Continue reading", deleteWhatWasRead = "Delete what was read"
  public static let notSignedIn = "Claude Code is not signed in. In Terminal, run claude and sign in. Then press Try again. Nothing was sent."
  public static let openTerminal = "Open Terminal"
  public static let noAnswer = "Claude did not answer. Check in Terminal that claude works and your plan is active. Nothing was saved from this batch."
  public static func paused(_ at: String) -> String { "Paused at your Claude limit. It continues by itself at \(at). Nothing is lost." }
  public static func buildStopped(_ x: Int, _ y: Int) -> String {
    "Stopped after batch \(x) of \(y). Nothing is in your vault yet. Continue any time."
  }
  public static let serviceDown = "The agents service is not running. It usually starts by itself in a few seconds."
  public static let mismatch = "This app and its agents service do not match. Update modularOS, then try again."
  public static let checkForUpdates = "Check for Updates…"
  public static let internalError = "Something went wrong on this Mac. Nothing was sent. Try again."
  public static let noClaudeNotes = "Notes need Claude Code. Your prompts are read and stay on this Mac."

  // doradcy
  public static let advisorsTitle = "Pick your advisors"
  public static let advisorsLead = "An advisor gives you a second opinion from one angle. They only advise. Nothing reaches an agent without your click."
  public static let advisorsPick = "Turn any of them on or off. You can change this any time in Agent Gallery."
  public static let advisorsNeedClaude = "Advisors need Claude Code or Codex. They answer on your own plan. You can read their prompts in Agent Gallery."
  public static let somethingToRead = "Something to read"
  /// `added` z `of` doradców dostało ścieżkę; mniej niż wszyscy — wiersz to mówi.
  public static func readLimit(_ path: String, _ n: Int, added: Int = 0, of: Int = 0) -> String {
    let part = added < of ? " · added for \(added) of \(of)" : ""
    return "\(path)\(part) · \(fmt(n)) of 24,000 characters"
  }
  public static let addFolder = "Add folder…"
  public static func tooLarge(_ files: Int) -> String {
    "Only the first 24,000 characters are read. \(files) file\(files == 1 ? " was" : "s were") left out."
  }
  public static let drumTitle = "Turn the drum to choose who answers"
  public static let drumText = "Scroll over the owl, or press Tab in her field. The head on top answers."
  public static let drumAnswer = "Their answer appears next to Glauka."
  public static let showMe = "Show me", openAgentGallery = "Open Agent Gallery"

  // opcjonalne
  public static let experimentalOff = "Experimental · off", experimentalOn = "Experimental · on"
  public static let phoneLead = "Answer, hide and close your agents from your iPhone over your own private network. It has not been tested on a real iPhone yet."
  public static let whatItTakes = "What it takes"
  public static let phoneTailscale = "Tailscale on this Mac and on your phone", phoneTailscaleText = "A private network between your own devices."
  public static let phonePassword = "A password of 10 characters or more", phonePasswordText = "You set it when you turn remote access on."
  public static let phoneLine = "One line pasted into Terminal", phoneLineText = "modularOS shows the line. It never changes Tailscale itself."
  public static let phoneWarning = "This opens a second door to modularOS. Anyone who signs in can answer and prompt your agents, which means running commands on this Mac. Nothing goes through our servers."
  public static let openRemote = "Open Remote access"
  public static let secretsLead = "Let an agent use a password or an API key without seeing it. It asks, you click Allow, and the value is masked in what the agent reads."
  public static let secretsHowLong = "You decide for how long", secretsHowLongText = "15 minutes, 1 hour, 8 hours or 24 hours. The long ones ask for Touch ID."
  public static let secretsKeychain = "Stays in your Mac's keychain", secretsKeychainText = "Values never go into files modularOS writes."
  public static let secretsWhole = "Open access covers the whole agent", secretsWholeText = "While access is open, every process of that agent can use the secret."
  public static let secretsRough = "Two rough edges today. After you turn it on, restart modularOS once. The mo command is installed with one line in Terminal."
  public static let openSecrets = "Open Secrets settings"
  public static let obsidianTitle = "Obsidian add-on"
  public static let obsidianLead = "Run your agents in terminal tabs inside Obsidian, next to your notes. modularOS adds one plugin to one vault you choose."
  public static let obsidian = "Obsidian", obsidianFound = "Found on this Mac.", obsidianMissing = "Not installed. modularOS can install it."
  public static let obsidianVault = "Obsidian vault", obsidianVaultText = "Choose the vault that gets the plugin. Nothing in your notes is changed."
  public static let obsidianVaultChecking = "Checking…"
  public static let choose = "Choose…"
  public static let obsidianClick = "One click in Obsidian", obsidianClickText = "Obsidian asks you to trust the plugin author. modularOS waits for that click."
  public static let obsidianChanges = "Changes two things in the vault you pick: a plugin folder and one line in its plugin list. A copy is saved first."
  public static let noVaultYet = "No vault yet?", startFromMaterial = "Start one from your own material…"
  public static let addToVault = "Add to a vault"

  // This Mac
  public static let everythingWorks = "Everything works"
  public static func thingsNeedYou(_ n: Int) -> String { n == 1 ? "1 thing needs you" : "\(n) things need you" }
  public static let thisMacDownLead = "Your agents keep working. The widget cannot see them right now."
  public static let agentsService = "Agents service", serviceRunning = "Running on this Mac only."
  public static let claudeCode = "Claude Code", codex = "Codex"
  public static func connectedAgo(_ ago: String?) -> String { ago.map { "Connected. Last event \($0)." } ?? "Connected." }
  public static let notConnected = "Not connected."
  public static let claudeNotOnMac = "Not on this Mac. Glauka and advisors can use Codex instead.", install = "Install"
  public static let widget = "Widget", widgetNotch = "On, at the notch.", widgetTop = "On, at the top center of the screen."
  public static let widgetWaiting = "Waiting for the agents service."
  public static let updates = "Updates", upToDate = "Up to date. New versions are prepared in the background."
  public static let changedOnMac = "What modularOS changed on this Mac"
  public static func entriesAdded(_ n: Int) -> String { "\(n) entries added. Undo removes only these." }
  public static let inApplications = "modularOS in Applications", uninstallText = "Uninstall moves the app to a backup folder."
  public static let uninstall = "Uninstall…"
  public static let supportNote = "If Restart does not help, press Copy report and send it to whoever helps you with modularOS."
  public static let detailsForSupport = "Details for support", copyReport = "Copy report"
  public static let checkedMoment = "Checked a moment ago", checkThisMacAgain = "Check again"

  // Try this now
  public static let tryTitle = "You're set", tryLead = "Five things to try, in any order."
  public static let try1 = "Rest the pointer on the notch", try1Text = "The list of your agents opens."
  public static let try2 = "Answer from the widget", try2Text = "When an agent asks, Allow and Deny are right there."
  public static let try2Codex = "Jump to the question", try2CodexText = "When Codex asks, its line says answer in Codex. Click it."
  public static let try3 = "Click Write next to the owl and type what you want", try3Text = "Glauka drafts the prompt and offers an agent."
  public static let try4 = "Press ⌥V on any window", try4Text = "Glauka reads it and proposes the next step."
  public static let try5 = "Scroll over the owl", try5Text = "Pick the advisor who answers."
  public static let tryFooter = "Get started stays in the menu bar under modularOS › Get started…"
  public static let tryNeedsGlauka = "Needs Glauka. Meet her first.", tryNeedsAdvisors = "Needs an advisor. Pick one first."
  public static let tryNeedsClaude = "Needs Claude Code or Codex."

  // What's new
  public static let whatsNewTitle = "What's new in modularOS"
  /// „This update added four things. …” — liczba z pokazanej listy (po beta.4 → beta.5 cztery, po starszej wersji więcej).
  public static func whatsNewLead(_ n: Int) -> String {
    let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    let what = n == 1 ? "one thing" : "\(n < words.count ? words[n] : String(n)) things"
    return "This update added \(what). None of them is required. Your widget works as before."
  }
  public static let whatsNewSilent = "One thing changed without asking. ⌥G now shows or hides Glauka."

  /// „1 project”, „2 projects”, „1,240 projects” (liczba z separatorem tysięcy i słowo w liczbie pojedynczej albo mnogiej).
  public static func count(_ n: Int, _ one: String, plural: String? = nil) -> String {
    "\(fmt(n)) \(n == 1 ? one : plural ?? one + "s")"
  }

  /// „1,240” (separator tysięcy, jak galeria).
  public static func fmt(_ n: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.groupingSeparator = ","
    f.usesGroupingSeparator = true
    f.locale = Locale(identifier: "en_US")
    return f.string(from: NSNumber(value: n)) ?? String(n)
  }

  /// „23.1 GB”, „640 MB”.
  public static func size(_ bytes: Int64) -> String {
    let b = Double(bytes)
    if b >= 1e9 { return String(format: "%.1f GB", b / 1e9) }
    if b >= 1e6 { return String(format: "%.0f MB", b / 1e6) }
    return String(format: "%.0f KB", max(1, b / 1e3))
  }

  static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                           "October", "November", "December"]
  static let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

  /// „2025-03-14…” → „March 2025”.
  public static func monthYear(_ iso: String?) -> String {
    guard let iso, iso.count >= 7, let y = Int(iso.prefix(4)), let m = Int(iso.dropFirst(5).prefix(2)), (1...12).contains(m) else {
      return "the start"
    }
    return "\(monthNames[m - 1]) \(y)"
  }

  /// „2026-11-12…” → „12 Nov”.
  public static func dayMonth(_ iso: String?) -> String {
    guard let iso, iso.count >= 10, let m = Int(iso.dropFirst(5).prefix(2)), let d = Int(iso.dropFirst(8).prefix(2)),
          (1...12).contains(m) else { return "today" }
    return "\(d) \(shortMonths[m - 1])"
  }
}
