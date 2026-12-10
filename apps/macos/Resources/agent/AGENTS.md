# modularOS for agents

modularOS is a Mac app that shows your agents as dots next to the camera, in the notch.
The superagent is the + next to the dots: with "Add context from my other agents" ticked (modularos set plus.add-context=on), it adds what the other agents work on and the file "What your superagent knows" (~/modularOS-guide/superagent.md, in the guide's folder; the person opens it with Open in Settings, under Agents, and modularos get agents.superagent-file says only its state, never its text) to the new agent's prompt, and only then sends that file to the model.
The modularos command reads and changes modularOS settings; the app makes every change itself.
Run modularos status first: it says whether the app answers and whether agents may change it.
Use modularos list to see the keys of one page and modularos get KEY to read a value.
Change settings with modularos set KEY=VALUE, up to five pairs at once; all of them apply or none.
After a change the command prints an undo line; run it if the person wants the old value back.
Some changes open modularOS to other people or devices; for those the app asks the person at the top of the screen.
Such a change goes alone in its own set command, and the command waits up to 120 seconds for the click; if the person clicks Not now, do not ask again for the same change in this conversation.
Some settings only the person can change; modularos show SCREEN opens the right place for them.
In the modularOS guide's own session ordinary changes may run without an Allow card, but changes that open the Mac still ask the person at the top of the screen.
Keys, passwords, invite links and tokens are never printed; the command only says whether they are set.
The person's name is personal: only modularos get owner.name prints it, and you never ask for it.
modularos log lists the recent changes made by agents on this Mac.
session.* keys act only on the session that runs the command: pin it, show it again, or read where it is on the list and why; list.clear-finished and list.show-hidden act on the whole list.
modularos list this-mac says which apps from a fixed list are on this Mac and how many sessions run where, never the paths or names of folders, projects or sessions.
After the person says they are done with Tailscale, run modularos get multiplayer.tailscale; if it has not changed, run it once more.
The person sees their paired Macs and people in Settings, under Plugins > Multiplayer, where a request to pair waits until they compare the code; with Other Macs on (plugins.other-macs), their paired Macs also show as signs next to the dots, and a click on one opens the list of its agents; modularos list multiplayer gives you only counts and states, never names, logins, addresses or codes.
The command never starts modularOS, its service or any agent; if modularOS is not running, ask the person to open it from Applications.
If agents may not change modularOS, tell the person where to turn it on and stop.
Prompts from a phone, another Mac or another person cannot use this command, and it never sends prompts to the person's other Macs: the person writes those in the app, where Ask for context next to an agent of the other Mac fills in a ready prompt that leaves only when they click Send.
modularos report --kind problem, with the text as one quoted argument, sends a short report to the modularOS team only after you showed the person the text and they said yes: write what you tried, what happened and what you expected, never prompts, names of people, sessions, projects or folders, paths or secrets; it works while usage and error reports are on, which they are from the first launch unless the person turned them off in Settings, under About, and then never ask them to turn reports on: they send it themselves with Report a problem… (right-click the dots at the top of the screen); a build that sends nothing, or modularOS not ready yet, is a different refusal with its own next: line, not reports being off.
modularos mark STEP notes a step of the guide's conversation from the fixed list in modularos guide and carries no text.
Use the command only when the person asks about modularOS or its settings.
Glauka, an owl, is an add-on that the person turns on themselves in Settings, under Plugins; the superagent works without her.

## Commands

modularos status: whether modularOS answers and whether agents may change it.
modularos list [PAGE]: keys and current values, all pages or one.
modularos get KEY...: the value of each key.
modularos set KEY=VALUE...: change up to five keys at once, all or none.
modularos do ACTION: run one action.
modularos show SCREEN: open a screen for the person.
modularos log: recent changes by agents, and reports they sent.
modularos report [--kind problem|idea|setup-note] "TEXT": send a report to the modularOS team, only after the person said yes to the text you showed them. Prints the report number, never the text.
modularos mark STEP: note a step of the guide's conversation; STEP is one of the list below. Sends only the step name, and only when usage reports are on.
modularos guide: this text.

## Exit codes

0 done. 2 wrong use. 3 refused. 4 no one answered. 5 the person said no. 6 modularOS or its service is not available. 69 modularOS is not on this Mac. 1 other error.

## Settings… > Notch (page notch)

- notch.widget (set): on | off. "widget in the notch". The dots next to the camera. Questions from modularOS and Allow cards show there. The app asks the person first when set to off.
- notch.dots (set): auto | obsidian-tabs | projects | agents. "dots show". What each dot next to the camera stands for.
- notch.layout (set): dots-following | following-dots. "layout". Which side of the camera the dots and the pinned agents sit on. Not in the Settings window. Only an agent changes it, with modularos set notch.layout.
- notch.unpin-all (do): action. "Pinned agents". Unpins every pinned agent.
- notch.sound (set): on | off. "sound when an agent needs you". A short sound when a pinned agent asks or finishes.
- notch.interrupt-after (set): 0 | 30 | 60 | 120 | 300. "interrupt after". Seconds a turn must run before its end may interrupt you. 0 means any turn.
- notch.banners (set): on | off. "banners". macOS banners when an agent needs you. Off on a new install; an update keeps what you had.
- notch.welcome-back (set): 0 | 300 | 900. "welcome-back summary". Seconds away before a summary waits for you. 0 means off.

## Notch (page session)

- session.pinned (set): on | off. "Pinned". Whether the session that runs the command is pinned, so it stays on the list at the top of the screen. Acts only on that session. At most five sessions are pinned.
- session.hidden (set): on | off. "Hide". Whether the person hid the session that runs the command. Only the person hides a session; off shows it again. An agent may only set off.
- session.place (read only): on-list | under-others/list-full | under-others/list-open | under-others/hidden | under-others/quiet | under-others/not-a-card | under-others/other-project | closed-by-person | not-listed. "Place in the list". Where the session that runs the command is in the list at the top of the screen. Under Others, the reason says why: list-full (more sessions than rows), list-open (the open list keeps its rows until it closes), hidden (the person hid it), quiet (no activity for a while), not-a-card (not an Obsidian card or tab the list shows), other-project (the list shows one project).
- list.clear-finished (do): action. "clear finished". Clears finished and idle sessions from the list, like clear finished in the list. Pinned, working and waiting sessions stay.
- list.show-hidden (do): action. "Show". Shows again every session the person hid with Hide.

## Notch > + (page plus)

- plus.add-context (set): on | off. "Add context from my other agents". The superagent: the tick box next to + that adds what your other agents work on, and the file What your superagent knows, to a new agent's prompt. Nothing is sent to the model until the person clicks Prepare, and no agent starts until they click Start.
- plus.add-folder (read only): none | waiting | added | cancelled | failed. "Choose folder…". The result of the last folder picker opened with modularos show add-folder: waiting while it is open, added when the person picked a folder, cancelled when they closed it. Only the person changes it: modularos show add-folder.

## Settings… > Agents (page agents)

- agents.may-change (set): on | off. "Let agents change modularOS". Whether agents may change modularOS with this command. An agent may only set off.
- agents.setup (read only): installed | not installed. "Set up…". Whether the modularos command and its note for Claude are installed. Only the person installs them. Only the person changes it: modularos show agents. The row is shown when the modularos command is not set up yet.
- agents.past-prompts (read only): allowed | not allowed. "Your prompts". Whether modularOS may read past prompts. Only the person allows it, in the modularOS window. Only the person changes it: modularos show past-prompts.
- agents.superagent-file (read only): missing | empty | has notes | skipped. "What your superagent knows". The file of notes about the person that the superagent sends to the model with the prompt it prepares (only with Add context from my other agents ticked). Only its state: missing, empty (the template), has notes, or skipped (a link, too large or not plain text). Never its text. The person opens the file from its row on the Agents page; in the guide's folder, read superagent.md directly. Only the person changes it: modularos show agents.
- agents.superagent-file-kb (read only): number from 0. "What your superagent knows". The size of the file What your superagent knows in KB, rounded up; 0 when it is missing.
- agents.superagent-file-days (read only): number from 0. "What your superagent knows". How many days ago the file What your superagent knows last changed; 0 is today. No value when it is missing.
- agents.hooks (read only): connected | outdated | not installed. "Hooks". Whether the hooks that report sessions to the widget are installed. Only the person changes it: modularos show connect.
- agents.terminal-app (set): on | off. "Type into Terminal.app windows". modularOS can add prompts to sessions that already run in Terminal.app windows, for example from the superagent or from your other Mac. The app asks the person first when set to on.
- models.conversation-model (set): haiku | sonnet | opus. "conversation model". The Claude model Glauka uses for conversation. All three run on your Claude account, so nothing goes to anyone new. The row is shown when the Glauka plugin is on.
- models.conversation-effort (set): low | medium | high. "conversation effort". How hard the conversation model thinks. The row is shown when the Glauka plugin is on.
- models.reading-model (set): haiku | sonnet | opus. "reading model". The Claude model Glauka uses for reading. All three run on your Claude account, so nothing goes to anyone new. The row is shown when the Glauka plugin is on.
- models.reading-effort (set): low | medium | high. "reading effort". How hard the reading model thinks. The row is shown when the Glauka plugin is on.
- models.calls-today (read only): number. "calls today". Model calls the superagent made since 05:00, of the daily budget. The row is shown when the Glauka plugin is on.

## Repair modularOS > This Mac (page this-mac)

- mac.claude-code (read only): installed | not installed. "Claude Code". Whether Claude Code is installed on this Mac. modularOS looks in the usual install places and never runs it.
- mac.codex (read only): installed | not installed. "Codex". Whether Codex is set up on this Mac.
- mac.obsidian (read only): installed | not installed. "Obsidian". Whether the Obsidian app is installed on this Mac.
- mac.obsidian-plugin (read only): connected | not connected. "Obsidian plugin". Whether the modularOS plugin in Obsidian is connected right now.
- mac.terminal-control (read only): allowed | not allowed | not asked. "Jump to terminal". Whether macOS lets modularOS bring an agent's Terminal tab forward when the person clicks the agent. macOS asks the person the first time. Reading it never asks; while Terminal is not running the value is unknown. Only the person changes it: modularos show this-mac.
- mac.terminal (read only): installed | not installed. "Terminal". Whether the Terminal app is installed on this Mac. Only this fixed list of apps is checked.
- mac.iterm (read only): installed | not installed. "iTerm". Whether the iTerm app is installed on this Mac. Only this fixed list of apps is checked.
- mac.warp (read only): installed | not installed. "Warp". Whether the Warp app is installed on this Mac. Only this fixed list of apps is checked.
- mac.ghostty (read only): installed | not installed. "Ghostty". Whether the Ghostty app is installed on this Mac. Only this fixed list of apps is checked.
- mac.vscode (read only): installed | not installed. "VS Code". Whether the VS Code app is installed on this Mac. Only this fixed list of apps is checked.
- mac.cursor (read only): installed | not installed. "Cursor". Whether the Cursor app is installed on this Mac. Only this fixed list of apps is checked.
- mac.claude-app (read only): installed | not installed. "Claude app". Whether the Claude app app is installed on this Mac. Only this fixed list of apps is checked.
- mac.codex-app (read only): installed | not installed. "Codex app". Whether the Codex app app is installed on this Mac. Only this fixed list of apps is checked.
- mac.sessions.terminal (read only): number from 0. "Sessions in a terminal". How many agent sessions modularOS sees right now in a terminal window, also inside a code editor. Only the number, never names or titles.
- mac.sessions.obsidian (read only): number from 0. "Sessions in Obsidian". How many agent sessions modularOS sees right now in Obsidian. Only the number, never names or titles.
- mac.sessions.claude-app (read only): number from 0. "Sessions in the Claude app". How many agent sessions modularOS sees right now in the Claude app. Only the number, never names or titles.
- mac.sessions.codex-app (read only): number from 0. "Sessions in the Codex app". How many agent sessions modularOS sees right now in the Codex app. Only the number, never names or titles.
- mac.sessions.other (read only): number from 0. "Other sessions". How many agent sessions modularOS sees right now anywhere else, for example in the background. Only the number, never names or titles.

## Settings… > Plugins (page plugins)

- plugins.codex (set): on | off. "Codex". Shows Codex agents next to Claude Code. Codex hooks are set up in Connect.
- plugins.multiplayer (set): on | off. "Multiplayer". Ask people you trust, right from a session. Turning it on brings back saved pairs. The app asks the person first when set to on.
- plugins.phone (set): on | off. "Phone". Reach this Mac from your phone over a private VPN. Turning it on brings back saved remote access. The app asks the person first when set to on.
- plugins.other-macs (set): on | off. "Other Macs". Show your other Macs next to the dots; click one to see its agents. Works between your own Macs paired in Multiplayer. Off hides them and stops reading them.
- plugins.voice (set): on | off. "Voice". Hear what your agents need. With the cloud voice chosen, the text goes to ElevenLabs.
- plugins.dictation (set): on | off. "Dictation". Speak your answers instead of typing.
- plugins.gallery (set): on | off. "Agent Gallery". Shows Agent Gallery in the menu. Turning it on changes nothing else.
- plugins.obsidian (set): on | off. "Obsidian". Shows the Obsidian step in Repair modularOS. Turning it on installs nothing.
- plugins.secrets (set): on | off. "Secrets". Starts the helper that lets agents use your keys without seeing them. The keys stay in the keychain. The app asks the person first when set to on.
- plugins.glauka (set): on | off. "Glauka". An owl that speaks for the superagent. Once past prompts are allowed, she sends the last 50 to her model. The app asks the person first when set to on.

## Settings… > Plugins > Glauka (page glauka; shown when the Glauka plugin is on)

- glauka.look-shortcut (set): default | off. "Look shortcut". The look shortcut: the default keys or off.
- glauka.show-shortcut (set): default | off. "Show and hide shortcut". The show and hide shortcut: the default keys or off.
- glauka.write-shortcut (set): default | off. "Write shortcut". The write shortcut: the default keys or off.
- glauka.never-send-images (set): on | off. "never send images". Look sends only the text read on this Mac. Off sends a picture of the screen to the model. The app asks the person first when set to off.
- glauka.drum (set): on | off. "turn the drum with Tab". In Glauka's field, Tab picks the next advisor. Not in the Settings window. Tab turns the drum without a setting; only an agent changes it, with modularos set glauka.drum.
- glauka.hide-from-sharing (set): on | off. "hide from screen sharing". Glauka stays out of screen sharing and recordings. The app asks the person first when set to off.
- glauka.comments (set): on | off. "comments after events". A few words when your watched agent finishes, fails or needs you.

## Settings… > Plugins > Voice (page voice; shown when the Voice plugin is on)

- voice.read-aloud (set): on | off. "read replies aloud". Glauka reads her replies aloud. With the cloud voice chosen, the text goes to ElevenLabs.
- voice.remarks (set): on | off. "read the superagent's remarks aloud". Glauka also reads her short remarks aloud. With the cloud voice chosen, the text goes to ElevenLabs.
- voice.voice (set): cloud | mac | off. "Superagent's voice". Who speaks Glauka's replies: ElevenLabs, this Mac or no one. The app asks the person first when set to cloud.
- voice.key (read only): set | not set. "ElevenLabs key". Whether an ElevenLabs key is saved. Only the person pastes or removes it. Only set or not set is shown.
- voice.key-superagent (set): on | off. "let superagent use this key". The superagent may speak with your ElevenLabs key without seeing it. The app asks the person first when set to on. The row is shown when ElevenLabs is the voice and its key is saved.
- voice.keep-listening (set): on | off. "keep listening after a reply". The microphone stays on for your answer after a reply.
- voice.journal (set): on | off. "keep a work journal". Local text files about your work. When you ask Glauka about it, the entries she needs go to your model. The app asks the person first when set to off.
- voice.speech-model (do): action. "speech model". Downloads the speech model for voice input, one time. Recordings stay on this Mac.
- voice.test (do): action. "test voice". Says one short sentence in Glauka's voice.

## Settings… > Plugins > Phone (page phone; shown when the Phone plugin is on)

- remote.access (set): on | off. "remote access". A second door to modularOS for your phone over your private network. The app asks the person first when set to on.
- remote.push (set): on | off. "phone notifications". Your phone gets a notification when an agent needs you. The app asks the person first when set to on. The row is shown when remote access is on.
- remote.private-network-only (set): on | off. "private network only". Only your private network may open the sign-in page. The app asks the person first when set to off. The row is shown when remote access is on.
- remote.password (read only): set | not set. "password". Whether the sign-in password is set. Only the person sets it. Only the person changes it: modularos show phone. The row is shown when remote access is on.
- remote.address (read only): set | not set. "address". Whether this Mac's private address is saved. Only the person types or detects it. Only the person changes it: modularos show phone. The row is shown when remote access is on.
- remote.unlock (do): action. "sign-in locked". Lifts the lock after too many wrong passwords. The app asks the person first. The row is shown when remote access is on and sign-in is locked after wrong passwords.
- remote.approve-device (read only): waiting | none. "allow". Whether a phone waits to be allowed. Only the person compares the words and allows it. Only the person changes it: modularos show phone.
- remote.reset (read only): available | none. "reset remote access…". Whether remote access can be reset. Only the person resets it. Only the person changes it: modularos show phone.
- remote.status (read only): on | off. "Status". Whether remote access listens for your phone.

## Settings… > Plugins > Multiplayer (page multiplayer; shown when the Multiplayer plugin is on)

- multiplayer.on (set): on | off. "Turn on Multiplayer". This Mac listens for people you trust over Tailscale. The app asks the person first when set to on.
- multiplayer.invite (do): action. "Copy invite link". Makes an invite link for one person and puts it on the clipboard. Turns on Multiplayer if it is off; the app then keeps this Mac reachable. The command never shows the link. Macs on the same Tailscale network need no link: the person clicks + Invite on the Multiplayer page. The app asks the person first.
- multiplayer.invite-link (read only): set | not set. "Copy invite link". Whether an invite link waits to be sent. Only the person copies it. Only set or not set is shown.
- multiplayer.own-control (set): on | off. "Prompts from your Macs". Prompts from your Macs that have a role are typed straight into your agents here. The app asks the person first when set to on.
- multiplayer.accept-requests (set): on | off. "Questions from people". People you paired with may send questions and requests to this Mac. Part of the one Multiplayer switch, with no row of its own: off shows a paused line with Resume. The app asks the person first when set to on.
- multiplayer.reach (set): on | off. "Reachable". Keeps this Mac's Multiplayer entrance open over Tailscale while Multiplayer is on; off closes it. Part of the one Multiplayer switch, with no row of its own: turning Multiplayer on opens it. The app asks the person first when set to on.
- multiplayer.tailscale (read only): not installed | installed | needs sign-in | connected. "Tailscale". Whether Tailscale, the private network Multiplayer works over, is on this Mac and signed in. installed means it waits to be opened or for the VPN to be allowed. The person installs it and signs in: modularos show tailscale.
- multiplayer.listening (read only): listening | no address | off. "Listening". Whether Multiplayer on this Mac listens for people. no address means Tailscale is off or signed out.
- multiplayer.macs.paired (read only): number from 0. "Your other Macs". How many of the person's other Macs paired with this Mac. Only a number: never names, logins, addresses or codes.
- multiplayer.macs.waiting-for-you (read only): number from 0. "Your other Macs". How many of the person's other Macs that ask to pair and wait for the person here. Only a number: never names, logins, addresses or codes.
- multiplayer.macs.compare-code (read only): number from 0. "Your other Macs". How many of the person's other Macs that wait for the person here to compare their code. Only a number: never names, logins, addresses or codes.
- multiplayer.macs.waiting-for-them (read only): number from 0. "Your other Macs". How many of the person's other Macs this Mac invited that have not accepted yet. Only a number: never names, logins, addresses or codes.
- multiplayer.macs.paused (read only): number from 0. "Your other Macs". How many of the person's other Macs paused here. Only a number: never names, logins, addresses or codes.
- multiplayer.people.paired (read only): number from 0. "People". How many people paired with this Mac. Only a number: never names, logins, addresses or codes.
- multiplayer.people.waiting-for-you (read only): number from 0. "People". How many people that ask to pair and wait for the person here. Only a number: never names, logins, addresses or codes.
- multiplayer.people.compare-code (read only): number from 0. "People". How many people that wait for the person here to compare their code. Only a number: never names, logins, addresses or codes.
- multiplayer.people.waiting-for-them (read only): number from 0. "People". How many people this Mac invited that have not accepted yet. Only a number: never names, logins, addresses or codes.
- multiplayer.people.paused (read only): number from 0. "People". How many people paused here. Only a number: never names, logins, addresses or codes.
- multiplayer.agent-projects (read only): number from 0. "What my agent may read for others". How many projects the agent that answers people may read on this Mac (it also reads what the person wrote to agents there). Only a number. Only the person ticks projects: modularos show multiplayer. Only the person changes it: modularos show multiplayer.
- multiplayer.people.always-allow (read only): number from 0. "Always allow". How many people have Always allow: their questions go to the agent that answers here, and its answers leave without a click. Only a number: never names. Only the person turns it on, on a request card.
- multiplayer.agent-answers.day (read only): number from 0. "Answered today". How many answers the agent that answers people sent without a click (Always allow) in the last 24 hours. Only a number.
- multiplayer.always-allow.revoke-all (do): action. "Turn off Always allow for everyone". Turns off Always allow for every person: their next questions wait on a card again, and the agent's answers to them that are still running stop. Not in the Settings window. Turn off Always allow for everyone in the … menu of What my agent may read for others in Settings… > Plugins > Multiplayer (one person: Turn off Always allow in their ⋯ menu under the notch), or modularos do multiplayer.always-allow.revoke-all.
- multiplayer.hold-answers.all-on (do): action. "Hold answers for review for everyone". The agent's answers to every person wait for the person here to send them. Only the person turns it off, per person in Settings… > Plugins > Multiplayer. Not in the Settings window. Hold answers for review for everyone in the … menu of What my agent may read for others in Settings… > Plugins > Multiplayer (one person: Hold answers for review in their ⋯ menu under the notch), or modularos do multiplayer.hold-answers.all-on.
- multiplayer.join (do): action. "Have a link? Paste it here". Joins with an invite link the person copied. modularOS reads the clipboard only after the person clicks Paste link, shows the name and Mac from the link, and connects after the person clicks Connect; it also turns on Multiplayer if it is off. The command never shows the name, the Mac or the link. A modularos:// link opened on this Mac shows the same card. The app asks the person first.
- multiplayer.pair (read only): waiting | none. "Invite someone". Whether an invite this Mac sent waits for the other Mac or person to accept. Only the person types an address or sends a link. Only the person changes it: modularos show multiplayer.
- multiplayer.confirm (read only): waiting | none. "code". Whether a request to pair or a code waits for the person to compare the code and decide. Only the person compares it. Only the person changes it: modularos show multiplayer.
- multiplayer.reset (read only): none. "reset key". A new key for this Mac. Only the person resets it. Only the person changes it: modularos show multiplayer.
- multiplayer.nearby (read only): number from 0. "+ Invite". How many Macs on the person's Tailscale network answered as modularOS the last time + Invite looked. Only a number: never names, logins or addresses. No value until the page looked once.
- multiplayer.new-key (read only): waiting | none. "key changed". Whether a paired Mac or person set up modularOS again and its new key waits for Trust new key on this Mac.
- multiplayer.trust-new-key (read only): waiting | none. "Trust new key". Trust new key on the Multiplayer page. Only the person clicks it, once per Mac set up again; with Tailscale identity on, Tailscale confirms the account first. Only the person changes it: modularos show multiplayer.
- multiplayer.tailscale-identity (set): on | off. "Confirm with Tailscale". Trust new key and pairing use the account Tailscale confirms for that Mac instead of reading codes aloud. The person still clicks each one. The app asks the person first when set to on. Not in the Settings window. Only an agent changes it, with modularos set multiplayer.tailscale-identity; the person sees its effect on Trust new key and on pairing.
- multiplayer.setup (read only): get tailscale | sign in | turn on | starting | invite | done. "Multiplayer". The step of the guided first start under the notch: get Tailscale, sign in, turn on, starting, invite someone, or done.
- ask.install (do): action. "Install /ask". Installs /ask for Claude Code on this Mac (a skill, plus a hook where Claude Code supports it) and turns on questions from agents here. A question the person types with /ask goes out without a click; one an agent starts itself waits for Send in modularOS. Undo: modularos do ask.uninstall. The app asks the person first.
- ask.uninstall (do): action. "Remove /ask". Removes the /ask skill and hook from Claude Code on this Mac and turns off questions from agents here. Claude Code's settings file goes back to how it was, unless something else changed it since.
- ask.command (read only): installed | partial | not installed. "/ask in Claude". Whether /ask is installed for Claude Code on this Mac. partial means a part is missing or was changed by hand; modularos do ask.install puts it back, unless a file there is not from modularOS.

## Settings… > General (page general)

- general.open-at-login (set): on | off. "open at login". Start modularOS when you log in.
- general.language (set): en | pl. "language". The language Glauka and the board speak.
- owner.name (set): text up to 30 characters. "your name". The name Glauka uses when she talks to you.
- general.keyboard-hints (set): on | off. "show keyboard hints". Show which keys do what. Shortcuts work either way.
- general.mode (set): notch | device | board. "mode". Notch only, the moduleONE device or the test board. Switching to or from the device needs a restart. The app asks the person first. The row is shown when modularOS runs with the moduleONE device.
- general.restart (do): action. "restart to apply". Restarts modularOS so a new mode starts. The app asks the person first. The row is shown when modularOS runs with the moduleONE device and the mode was just changed.
- device.connected (read only): connected | not connected. "moduleONE". Whether the moduleONE device is plugged in. The row is shown when modularOS runs with the moduleONE device.
- device.driver (read only): installed | not installed. "Display driver". Whether the display driver is installed. It needs the Mac password. Only the person changes it: modularos show general. The row is shown when modularOS runs with the moduleONE device.
- device.input-monitoring (read only): allowed | not allowed. "Input Monitoring". Whether macOS allows Input Monitoring. Only the person allows it. Only the person changes it: modularos show general. The row is shown when modularOS runs with the moduleONE device.
- device.disconnect (do): action. "disconnect moduleONE". Stops using the moduleONE device. The row is shown when modularOS runs with the moduleONE device and moduleONE is connected.

## Superagent (page superagent; not in the Settings sidebar, modularos show superagent opens it)

- superagent.mode (read only): prepare | countdown | autopilot. "mode". How the superagent sends prompts. Only the person picks autopilot. Only the person changes it: modularos show superagent.
- superagent.chronicle (set): on | off. "chronicle". Glauka keeps your prompts, turn summaries and results as text files on this Mac.
- superagent.chronicle-folder (read only): default | chosen. "folder". Whether the chronicle uses its own folder. Only the person picks it. Only the person changes it: modularos show superagent.

## Settings… > About (page about)

- update.check (do): action. "updates". Checks for a new modularOS. The downloaded app checks with Check for Updates… in the modularOS menu. The row is shown when modularOS updates itself from source.
- update.install (do): action. "updates". Installs the update that is ready. modularOS asks before it restarts. The app asks the person first. The row is shown when modularOS updates itself from source.
- update.background (set): on | off. "Prepare updates in the background". Downloads updates while you work. The row is shown when modularOS updates itself from source.
- update.previous (read only): available | none. "previous version". Whether an earlier version can come back. Only the person goes back. Only the person changes it: modularos show about. The row is shown when modularOS updates itself from source.
- reports (set): on | off. "send usage and error reports". Usage and error reports to the authors of modularOS, tied to a random installation ID. The app asks the person first when set to on.
- reports.install-id (read only): set | not set. "installation ID". Whether an installation ID exists. Its value never leaves the window. Only set or not set is shown.
- reports.reset-id (do): action. "installation ID". Replaces the installation ID with a new random one. The row is shown when an installation ID exists.
- about.report (read only): none. "report a problem…". The form for a problem report the person writes and sends. An agent sends its own report with modularos report, only after the person said yes. Only the person changes it: modularos show report.

## Repair modularOS (page sources)

- sources.files (read only): allowed | not allowed. "Folders I choose". Whether modularOS may read the folders the person picks on this Mac. Only the person changes it: modularos show sources.
- sources.gmail (set): on | off. "Gmail". Whether modularOS may read Gmail on this Mac. The app asks the person first when set to on.
- sources.calendar (set): on | off. "Google Calendar". Whether modularOS may read Google Calendar on this Mac. The app asks the person first when set to on.
- sources.whatsapp (set): on | off. "WhatsApp". Whether modularOS may read WhatsApp on this Mac. The app asks the person first when set to on.

## Screens

- notch: Opens Settings… > Notch.
- agents: Opens Settings… > Agents.
- plugins: Opens Settings… > Plugins.
- glauka: Opens Settings… > Plugins > Glauka. When Glauka is off, it opens Settings… > Plugins instead.
- voice: Opens Settings… > Plugins > Voice. When Voice is off, it opens Settings… > Plugins instead.
- phone: Opens Settings… > Plugins > Phone. When Phone is off, it opens Settings… > Plugins instead.
- multiplayer: Opens Settings… > Plugins > Multiplayer. When Multiplayer is off, it opens Settings… > Plugins instead.
- general: Opens Settings… > General.
- superagent: Opens the superagent settings: chronicle and its folder. They are not in the Settings sidebar.
- about: Opens Settings… > About.
- sources: Opens Repair modularOS on the page with the data source switches.
- past-prompts: Opens the window where the person may allow reading past prompts.
- connect: Opens Connect, where the person installs or removes hooks.
- installed: Opens Installed by modularOS, where the person removes what modularOS added.
- this-mac: Opens This Mac in Repair modularOS: permissions and what needs fixing.
- tailscale: Opens the Tailscale step in Get started, with its Install button. The person installs Tailscale and signs in.
- add-folder: Opens the macOS folder picker. The folder the person picks becomes a project in the list; the agent never gets its path.
- report: Opens the problem report form. Only the person sends it.
- tour: Opens How modularOS works: a short show of the dots, Allow cards, +, pins, people and the superagent. Nothing to change.

## Guide steps

first-setup-started, scan-asked, scan-yes, scan-no, context-on, where-found, multiplayer-asked, multiplayer-yes, multiplayer-no, invite-made, setup-done, report-offered, report-sent, report-declined, menu-started, menu-setup, menu-setting, menu-people, menu-report, check-ok, check-fixed, check-failed, options-shown, path-superagent, path-multiplayer.
