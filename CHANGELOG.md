# Changelog

One entry per public release. Fixes that came from a pull request link to it.

## 2.7.3

### `/ask` finds the person by a word of their name

- **A first name is enough.** `/ask nora …` now reaches a pair shown as `MacBook Pro Nora`. `/ask` matches the
  whole name of a pair or any run of whole words in it, without regard to case or diacritics (`lucja` finds `Łucja`).
  A name like `Sam's MacBook` is found by `sam`.
- **Mac words do not count.** Words such as `MacBook`, `Pro`, `Air`, `mini` or `Studio` on their own never point at a
  person; the whole name still does.
- **Clear answers when the name does not fit.** The longest match wins. When nobody matches, `/ask` stops with
  `nobody paired with this Mac has that name. you can ask: <names>.`; when two people match equally, it lists them
  and asks for more of the name. Your own Macs are not offered as people to ask.
- **Only the asking Mac needs 2.7.3.** The match is made on the Mac that asks; the other person does not have to
  update. The skill added by **Install /ask** (or `modularos do ask.install`) stays as it is.

## 2.7.2

### Multiplayer, rebuilt

- **A conversation under the notch.** People is now one panel with the people you paired with on the left and your
  conversation with one of them on the right, like a chat. A click on the People owl opens the last conversation.
  Questions, requests to your agent, answers and the reason a message is waiting all stand in that conversation;
  there are no separate Ask screens any more.
- **Your agent answers for you, read-only.** A request to your agent no longer goes into a session you are working
  in. A fresh Claude Code process answers it with `Read`, `Glob` and `Grep` only: no shell, no writes, no network.
  It reads only the projects you tick under **What my agent may read for others**, and files such as `.env` and keys
  stay out. The request shows **Allow**, **Always allow** (for that person), **More…** and **Decline**; **Hold answers
  for review** keeps answers until you press **Send**. The agent can also say a request needs changes (**Start an
  agent**) or ask you one question. While it works, the list under the notch shows `Answering <name>` with **Stop**.
  The other person sees `<name>’s agent is answering`. Without Claude Code on the Mac, the request says so and nothing
  runs.
- **`/ask` from the terminal.** **Install /ask** in People (or `modularos do ask.install`) adds a Claude Code skill.
  `/ask <name> <question>` in a Claude Code session sends the question, shows its progress in the terminal and brings
  the answer back into the same session as data, not instructions. A question you type goes out at once; a question
  an agent writes on its own waits in the conversation for **Send** or **Not now**. **Undo** or **Remove /ask** takes
  it out again.
- **A new settings page.** One switch, one line that says whether this Mac can be reached, **Waiting for you**,
  People (then **Your Macs**), **+ Invite** and folded **Details**. **+ Invite** lists the Macs and people on your
  Tailscale network that you have not paired with; for anyone else, **Copy invite link** puts a link on your
  clipboard. A `modularos://` link or an invite link opened on your Mac shows a **Connect** card under the notch.
  When someone sets up modularOS again, their row offers **Trust new key** or **Compare code**.
- **Messages wait instead of failing.** A request has 24 hours to arrive and be decided. When it waits, one line
  says why: the other Mac is asleep, modularOS is closed there, the connection is being repaired, or one of you needs
  to update (with **Ask <name> to update** or **Update modularOS**). **Reconnect** repairs a broken pair in one click.
  **Remove** tells the other Mac, and can be undone for a few seconds under the notch.
- **The app keeps the Tailscale entrance open.** While Multiplayer is on, the app checks `tailscale serve` on port
  8443 and opens it again when it is missing. It never touches a port used by something else, and turning
  Multiplayer off closes only the port it opened.
- **Waiting requests on the menu bar icon.** The icon shows how many requests wait for you, also when the People
  owl is hidden; **Hide** keeps the owl hidden.
- **Compatibility.** Both Macs need 2.7.2 for the other person's agent to answer; with an older Mac a question is
  answered by hand. The old "always open questions" setting of each person is turned off once, because **Always
  allow** now lets your agent answer.

### Windows

- **A window you open comes to the front with the keyboard.** On macOS 26 the app's windows could open without the
  keyboard and slip behind other apps. A window you open now comes to the front; windows the app opens on its own
  stay visible without taking the keyboard, also after a start at login.
- **No hidden dialog.** Confirming **Remove** in the Multiplayer settings could open a dialog outside the visible
  desktop and freeze the app. It is now a sheet on the Settings window.

### Fixes

- Sending a message to a person no longer closes the Multiplayer window or hides the owl.
- Session names in Multiplayer lists no longer start with the project name; the project stands next to them.
- `scripts/aktualizuj.sh` and `scripts/zbuduj.sh` keep only the 3 newest copies of the app in `~/modularOS-kopie`.

## 2.6.1

### One repository, one version

- **The Obsidian plugin and the Mac app are one product.** The Modular Context plugin (last released as 2.5.0) and
  the modularOS app (last released as 1.1.0-beta.7) now share one version number, starting with 2.6.1. One release,
  `v2.6.1`, carries both: `main.js`, `manifest.json`, `styles.css` and `mcp-server.js` for the plugin,
  `modularOS-2.6.1.dmg`, its `.sha256` and `appcast.xml` for the app.
- **One repository with all the code.** The plugin's repository is now `klemensgc/modular-os` and holds the code of
  the app, the agents service, the plugin and the installer. The old address of the plugin repository forwards here,
  and BRAT keeps updating from it. The former `klemensgc/modular-os` repository, which held only documents and app
  releases, is now `klemensgc/modular-os-legacy`. Copies of the app installed from earlier releases update from here
  as before.
- **New layout.** The plugin moved from `packages/plugin` to `core/packages/plugin`, together with `shared` and
  `mcp-google`; the app is in `apps/macos`, the agents service in `core/packages/daemon`, the installer in `start.sh`,
  `enabler/` and `scripts/`. The experimental Electron app (`packages/app`), the old architecture notes (`docs/`) and
  the plugin's own CI workflows are gone from the tree and stay in the history. There are no CI release workflows:
  releases are built, signed and notarized on a Mac and published by hand.
- **License: MIT, unchanged.** The repository stays under the MIT License, and the code that joins it (the app, the
  agents service and the installer) comes under MIT too (see LICENSE and NOTICE.md). The license does not cover the
  names receptionOS, modularOS and moduleONE, the signet or the app icon. The modularOS app was released earlier under
  GPL-3.0-or-later in its betas 1.0.0-beta.1 to 1.1.0-beta.7; those releases stay under GPL-3.0-or-later.

- **Google: bring your own OAuth client.** Releases no longer carry a shared Google client (Quick Connect is gone).
  The Google window starts with **Connect with your own Google OAuth client**: short steps, a link to the guide in
  `core/packages/mcp-google/README.md`, and fields for your Client ID and Client secret. Accounts you already
  connected keep the client they signed in with, and the plugin refreshes them with it; an account that has no client
  saved with it asks you to disconnect it and connect again with your own client.
- **Deprecated: the bundled Google Workspace MCP server.** `mcp-server.js` still ships in 2.6.1, so accounts you
  already connected keep working; it will be removed in a future version. For new setups, use your own MCP server
  for Google Workspace.

### The plugin installs the app

- **Automatic install on a Mac with Apple silicon and macOS 14 or later.** When the app is missing, or older and not
  running, the plugin installs the app of its own version. A short window says so once per version: **OK** closes it
  and the install goes on; **Don't install** stops it and turns off **Install the modularOS app automatically** in the
  plugin settings. When it is done, a notice says **modularOS 2.6.1 installed**, with a button to open it.
- **Checked before it is copied.** The plugin checks the checksum and the update signature from the release, the
  app's Developer ID signature and macOS's notarization check, and the app's identifier and version. It never asks
  for your password.
- **A running app is never replaced.** When the app is running, the plugin only asks it to check for updates; the app
  downloads the update itself and installs it when your agents are idle, or after they finish.
- **Nothing on other systems.** On Windows, Linux, an Intel Mac or macOS older than 14 the plugin installs nothing and
  makes no network requests about the app.

### The app updates itself

- **Updates install on their own.** The app from a release now downloads a new version without asking and installs
  it when your agents are idle, or after they finish. Turn this off with **Install updates automatically** in
  **Settings › About** (`modularos show about` opens that page); only you can change it, not your agents. Copies of
  the 1.1.0 betas ask one last time before they move to 2.6.1.

### Also in 2.6.1

- **Advisors are named after roles.** The four built-in advisors are now The Builder, The Physicist, The Closer and
  The Strategist. Unchanged advisor files get the new text (the previous one is in Versions); files you edited stay
  as they are.
- **Transcripts with accented letters in their names open.** In the plugin's TRANSCRIPTS section, a file whose name
  has letters such as ą or ś downloads and opens instead of failing with "path … does not exist".
- Everything listed under 1.1.0-beta.8 below. That version was never released on its own; 2.6.1 is the first release
  with those changes.

## 1.1.0-beta.8

### What's new in 1.1.0-beta.8

- Usage and error reports are on from the first launch, once a line on the first screen of **Get started** says so;
  turn them off in **Settings › About** (if you turned them off before, they stay off).
- **Save tells you it worked.** In **Settings › General**, **Save** next to your name says **Saving…** while
  modularOS stores the name, then **✓ Saved**, and stays dimmed until you change the text. If modularOS doesn't
  answer, one red sentence under the row says so and your text stays in the field. The **address** in **Settings ›
  Plugins › Phone** confirms the same way. A name set with `modularos set owner.name=Nora` shows in an open
  Settings window at once.
- **Pair two Macs by link from the terminal.** Ask the modularOS guide to invite someone: one question at the top
  of the screen, **Make an invite link?**, turns on Multiplayer and **Let people reach this Mac** and puts the link on
  your clipboard. On the other Mac the guide shows **Paste link**: modularOS reads the clipboard only after that
  click, shows the name and Mac from the link, and joins after **Connect**. Then you click **Connect** on the card
  **… opened your invite** at the top of the screen, next to the notch, without opening Settings; on the first
  pairing the People owl appears there to show that the card waits. Four clicks in all, no code to compare. The
  command never sees the link or any name.
- **A question from a person reads like a chat, and your agent can draft the reply.** The card under the notch is
  shorter: the name with a shield, the minutes left, the question as a bubble, a reply field and three buttons. Click
  the shield to see who sent it. **Draft with agent** lets the agent of this Mac read what modularOS knows about your
  agents and write a draft; you see it before anything leaves, can click to edit it, and only **Send** sends it.
- **Your own Mac by link:** when your other Mac opens your invite link, the card says **opened your invite** and the
  button is **Connect**; its code stays in the details.
- **People is a conversation.** Click a person under the notch to open your conversation with them: your messages on
  the right, theirs on the left, the newest at the bottom, with **Today** and dates between days. One field, **Message
  Nora…**, sends an ordinary message; the person decides whether to reply alone or with a draft from their agent.
  Under your message you see only what came back over the network (**Sending…**, **Delivered ✓✓**, **Seen**,
  **Declined**, **Expired**). A reply sent from a draft says **written with their agent**. **Reply** on a message
  from them opens its card. **Give to my agent** types their reply into a session you click, without pressing Enter.
- **The window you click is the window you see.** A modularOS window you open from the menu bar, the notch, a card,
  a notification or the Dock now comes out in front of Terminal, your browser or Finder instead of opening behind
  them; modularOS still never jumps in front of your work by itself.

### Fixes in 1.1.0-beta.8

- **A request to pair through your invite link is no longer silent.** When someone opens your invite link, you get
  one system notification, **… opened your invite**, without the link, a code or their login; a click opens
  **People** next to the notch with the card to **Connect** or **Decline**. A request by the code still sends no
  notification, and there are no reminders.
- **A notification is not lost when you allow notifications later.** If you first answered **Don't Allow** and
  turn notifications on later in System Settings, a question or pair request that still waits gets its one
  notification then.
- **Create invite link** and **Connect** on a pasted link also turn on **Let people reach this Mac** when it is off,
  in the same click; one sentence under the button says so. If Tailscale does not turn it on, the line to run in
  Terminal stays under that button.
- Turning on the Multiplayer plugin while modularOS runs now shows the People owl and its number without a restart.
- A click on a notification while Multiplayer is off on this Mac shows **Multiplayer is off on this Mac.** with
  **Open Settings** instead of a card that flashes and goes.
- Under a message that did not reach the other Mac yet, the conversation says **Their Mac can't be reached over
  Tailscale yet.**
- After the Mac wakes, waiting questions are read at once.

## 1.1.0-beta.7

### What's new in 1.1.0-beta.7

- **Choose what stands at the notch.** Right-click the sign of one of your other Macs, or the People owl, and choose
  **Hide from the notch**; the People page and the list of agents of each of your Macs on the right also have a
  **Hide from the notch** button at the top. The menu of the modularOS icon in the menu bar has **Visible in the
  notch**, with a checkmark next to **People** and next to each of your paired Macs: click one to hide it or bring it
  back. Hiding changes only the notch. The pair stays, prompts from that Mac and questions from people work as before,
  and a hidden Mac's agents are not read until you show it again. A hidden owl comes back while a question, a request
  to your agent or a request to pair waits for you. With **Other Macs** off in **Settings › Plugins**, the Macs in
  that menu are grey and one sentence says where to turn it on.
- **Connect by link tells you when the other Mac is away.** When you paste a link and click **Connect** while the
  other Mac is off, asleep or not on Tailscale, the button says **Connecting…** and then: "Their Mac can't be reached
  over Tailscale yet. modularOS keeps trying while it's open." The pair waits under **Connected** and the invite
  arrives by itself once that Mac is back. "modularOS didn't answer" now means only that modularOS on this Mac did not
  answer. Pasting the same link again says "Already asked…" and adds no second pair. Reading the agents of another Mac
  of yours that is away now says it is asleep within a few seconds.
- **Fewer permission cards for Codex.** When a Codex session lets Codex's automatic approval reviewer decide
  (`approvals_reviewer = "auto_review"`), modularOS shows no **Allow** card, no yellow dot, no sound and no banner for
  its permission requests: Codex decides them itself. For any other Codex session the card appears about 2 seconds
  after Codex asks, unless the turn ended or was stopped in that time. modularOS never answers a request for you; it
  only decides when to show the card. Known limit: when the automatic reviewer is set only for one app or tool, or
  modularOS cannot read the setting, the card still appears after those 2 seconds, also for a call Codex then
  approves on its own. A permission card for a session in the Codex app offers **Open Codex**, which opens that
  conversation, instead of **Open terminal**. Claude Code cards show at once, as before.
- **The app from the .dmg updates itself.** It checks for a newer version on its own about once a day, and at once
  with **Check for Updates…** in the menu of the modularOS icon. It downloads the signed version from the public
  releases page and installs it after you agree. Until now this check ended with an update error, because no release
  had been published there yet.
- **Updates in a report.** With *attach diagnostics* checked, **Report a problem…** also sends where this copy gets
  its updates, how the last check ended and, after an error, only its kind (for example `feed-not-found` or
  `network`), never the address or the error text. **Show what will be sent** lists it on the line **updates**.
  Telemetry schema version 8.
- **A clearer next step for Multiplayer.** When `modularos` reports that a Multiplayer change is not available, it now
  tells Claude to open the Multiplayer page for you instead of carrying on without it.

## 1.1.0-beta.6

### What's new in 1.1.0-beta.6

- **Your other Macs at the notch.** A Mac signed in to the same Tailscale account and paired with this one in
  Multiplayer shows as a small sign with a number next to the dots, before the People owl. Point at it to see the
  Mac's name; click it to see its agents. Only a pair that is fully set up gets a sign: an invite, a code still to
  compare or a paused pair does not. People still have only the owl at the notch.
- **Other Macs is a real switch.** **Settings › Plugins › Other Macs** turns these signs on and off. It is on by
  default, also after this update. Off hides the signs and stops reading your other Macs. `modularos set
  plugins.other-macs=on` (or `=off`) changes it without a question from the app, because it opens nothing to the outside;
  `modularos get` answers only `on` or `off`, never the names of your Macs.
- **Prompts to your other Mac without Glauka.** With the Glauka character off, picking an agent of your other Mac
  (click its sign, or **Your Macs** in the menu at the notch) opens the prompt on the right, under the notch, with the keyboard in its
  field and the buttons **Send** and **Cancel**. Send checks what leaves first, as before: a text the mask changed
  shows exactly what leaves and goes only with **Send as shown**, never with Enter alone. With Glauka on, the prompt
  stays next to her as before.
- **Ask for context.** Next to an agent of your other Mac that can take a prompt now, **Ask for context** fills in a
  ready prompt that asks for a short summary: the goal, what is done, what is left and what you need to know to carry
  on, without file contents or secrets. Nothing leaves until you click **Send**.
- **Buttons on the work view.** The view of the other Mac's agent at work has the buttons **Stop**, **Copy answer**,
  **Send another**, **Send again**, **Copy prompt** and **Close** instead of key names, and its status in full
  sentences. **Stop** works once and is off while the other Mac is out of reach.
- **What to do on the other Mac.** When your other Mac takes no prompts from this one, the right side says where to
  allow them there: **Settings › Plugins › Multiplayer**, under **My Macs**.
- **The first guide only makes modularOS work.** **Set up with Claude** still opens **+** at the notch, and nothing
  starts until you click **Start**. Claude checks that modularOS works: your agents' hooks and whether this chat is on
  the list at the top of the screen. It fixes only what does not work; the one question it may ask is whether you are
  done in the window where you connect your agents, and only when the hooks need it. When everything works, it asks nothing. Then it
  says in a few short lines what the dots mean and lists what it can help with, one line each: **Superagent**,
  **Multiplayer**, changing a setting, **How modularOS works** and reporting a problem. It stays in the chat to
  answer; it does not read your past prompts, ask about **Add context from my other agents**, where you work or
  Multiplayer, and it turns nothing on.
- **Setup steps on request.** Say what you want, in the first chat or from **Talk to the modularOS guide…**, and
  Claude walks you through it: the superagent (the question about your past prompts, decided in the modularOS
  window as before, then notes, **Add context from my other agents** and a look at your Mac) or Multiplayer (Tailscale,
  the invite and the code to compare). Once your other Mac is paired, it says in a few lines how that Mac shows at
  the notch, that **Ask for context** leaves only with **Send**, and that prompts from this Mac are turned on at the
  other Mac under **My Macs**; it never turns that on and never sends a prompt there itself. The guide from the menu asks what you need with the same options.
- **New setup steps in usage reports.** While reports are on, `modularos mark` also notes whether the check passed,
  needed a fix or failed, that the options were shown, and which path you started. Telemetry schema version 7.
- **A clearer Multiplayer page.** **Settings › Plugins › Multiplayer** now reads from top to bottom: whether
  Multiplayer works (one sentence and a switch), **Waiting for you** (a request to pair, with the code to compare and
  its two buttons, in view without scrolling), **Connected** (**My Macs**, **People**), **Invite**, **This week** and
  **Connection details** (folded). It uses the same rows and switches as the other pages, full sentences and no key
  names. A Mac that pasted your link waits as "waiting for … to accept" instead of showing as a person, and your own
  Macs show on this page under **My Macs** and, while **Other Macs** is on, also next to the dots at the notch. The actions and the consent behind them are the same as before; no
  consent button reacts to Enter or Space.
- **The screens under that page in the same style.** Asking a person, a question from a person and a request to
  your agent now use full sentences that wrap with the window, states in plain words (for example "Waiting to be
  delivered", "Read, 8:02 left", "Answered at 7:17"), the time left to answer, and a labelled button for every
  action (**Preview**, **Send**, **Send as shown**, **Cancel question**, **Send answer**, **Decline**, **Allow**).
  The preview, the masking and the pause before a masked text can be sent work as before; no send, answer, decline
  or allow button reacts to Enter or Space.
- **Claude points to the right part of that page.** When `modularos get multiplayer.confirm` or
  `modularos get multiplayer.join` reads `waiting`, Claude tells you the request waits under **Waiting for you** at
  the top of **Settings › Plugins › Multiplayer**. When `modularos get multiplayer.pair` reads `waiting`, it tells you
  the pair stands under **Connected** as waiting for the other side to accept.
- **Three more windows in the simple style.** **Delete everything…** in **Learn how you work**, the **Update
  modularOS** window and **Report a problem** now have one title (in the window, not twice), full sentences, switches and buttons instead of a
  column of rows with key names. **Delete everything…** has a switch for your notes and one for your work history,
  and its button names what goes. **Report a problem** shows what will be sent under **Show what will be sent**
  before you click **Send**. Deleting, updating, restarting and sending a report now take a click on their button;
  Enter, Space and ⌘Return do nothing there. What is deleted, how the update builds and restarts, and what a report
  sends and hides are the same as before.
- **Agent Gallery in the simple style.** **Agent Gallery…** opens a regular window with **Agents** and **Work** on
  the left. **Agents** lists Glauka and the advisors as rows with the whole character, full sentences and a switch
  that puts an advisor in the menu; an advisor's page has **Edit**, **Copy path**, **Add path…** and switches for your
  vault and recent prompts, saved with **Save**. Glauka's page shows **Rules**, **Character** and **Your style**.
  **Work** lists finished work as plain rows; an entry has **Open note**, **Resume** and **Delete…**. Waiting paths and
  a changed or unread prompt are shown in full above **Allow these paths**, **Keep it** or **I read it**; these buttons and
  the delete buttons do not react to Enter or Space. What is saved, allowed and deleted is the same as before.
- **A plainer Phone page.** In **Settings › Plugins › Phone** the Tailscale command is one sentence with a **Copy
  command** button, and the command that closes that way in again has its own quiet **Copy command to close** button; **Private network only** shows a switch (turning it off still takes the separate **Turn off**
  button, with the effect next to it), and a phone waiting to sign in shows its **Code to compare**. The actions are
  the same as before.
- **Cards under the notch with buttons and full sentences.** A question from a person now has **Send answer**,
  **Decline** and **Later** (and **Try again**, **Copy answer**, **Close** where they apply) instead of a key line,
  with sentences that wrap and the time left in words. Its states and sentences use the same words as the
  same question in **Settings › Plugins › Multiplayer** (for example "Asks you a question", "Declining", "Answered at
  7:17", "Verified by Tailscale as …"). A request to your agent says **Expires in** and has a
  **Later** button. In the prompt to your other Mac on the right, Enter alone sends nothing, also right after
  **Ask for context**: click **Send** or press ⌘Return. Send, Allow and Decline take no keyboard focus, so Enter
  and Space never press them. The key line comes back with **Show keyboard hints**.

## 1.1.0-beta.5

### What's new in 1.1.0-beta.5

This beta fixes what a first setup on a clean Mac showed. Changes you allow at the top of the screen stick, the guide
asks fewer questions, and it can report a problem to the modularOS team for you.

- **A shorter first setup with the guide.** **Set up with Claude** still opens **+** at the notch, and nothing
  starts until you click **Start**. Claude checks your agents' hooks, says two sentences about the dots and asks one
  question: whether modularOS may read your past prompts on this Mac. With **Not now** the setup ends there, and
  **Add context from my other agents** stays off. With **Yes** Claude opens **Learn how you work**, where you decide;
  when you click **Allow and read** there, the same chat gets the notes skill without a new **Start**, writes notes
  with you, turns on **Add context from my other agents** and says so in one sentence. Then it looks at your Mac by
  itself (only which of a fixed list of apps are on it and how many sessions run where, never folder or session
  names), says what it found, and asks whether you want to work with another person or with your other Mac: Claude
  checks Tailscale, opens its **Install** step if it is missing, makes the invite once this Mac listens, and tells
  you to compare the code on both Macs. At the end it asks whether it may send the modularOS team a short note about
  how the setup went, shows it first, and sends it only after your yes. It does not walk you through features;
  **How modularOS works** does that, and Claude can open it.
- **A menu item for the guide.** The menu bar menu item **Ask Claude to change modularOS…** is now **Talk to the
  modularOS guide…**. It opens **+** at the notch with a first message; nothing starts until you click **Start**.
  The guide then asks one question, what you need help with, and does not repeat the first setup. A first message
  that fits neither the first setup nor the menu also starts this talk.
- **The guide can report a problem for you.** In every chat the guide offers to report a problem when the same
  change fails twice or you say something does not work. It writes a few lines, shows them to you and, after you
  say yes in the conversation, sends them with `modularos report`; Claude Code does not ask you a second time in
  Terminal, so the text may hold only letters, digits, spaces and a few plain signs. It answers with a report
  number (`MO-…`). The text is masked like a report you write, plus the names of your sessions,
  projects, folders, Macs and people. It is sent only while reports and **Let agents change
  modularOS** are on, at most 3 an hour and 10 a day, also when an agent sends several at once. You see every one:
  a grey line at the notch, **Changes by agents** in **Settings… › Agents** with the text that was sent, and
  `modularos log`.
- **Setup steps in usage reports.** While reports are on, the guide notes the steps of its setup conversation
  (`modularos mark`) and each `modularos` command an agent ran, as fixed words only: never a value or any text.
  See [TELEMETRY.md](TELEMETRY.md).
- **What your superagent knows.** One Markdown file, `~/modularOS-guide/superagent.md`, holds what the superagent
  should know about you: **About me**, **How I work**, **My projects** and **Rules for prompts**. It starts as an
  empty template the first time you need it and is never overwritten. Each note you approve in **Learn how you
  work** is also added to its **Learned from your notes** part, between two markers, with the date; your own text
  outside the markers stays as it is, and if you save the file while modularOS writes that part, modularOS leaves
  the file as it is and says to try again. The superagent in **+** sends this file to the model only when you tick
  **Add context from my other agents** and click **Prepare**, with your task, up to 8 KB, with passwords, keys and
  personal data masked first; your guide in Claude Code reads it only when you ask it to open or edit the file. A
  link, a file over 256 KB or one that is not plain text is skipped, and Settings says so. **Settings… › Agents**
  has a **What your superagent knows** row with **Open** and the path to copy. `modularos get
  agents.superagent-file` tells Claude only whether the file is missing, empty or has notes, its size and when it
  changed, never its text.
- **Changes you allow at the top of the screen now stick.** Turning on **Type into Terminal.app windows** and
  Multiplayer used to undo itself right after you clicked the question. Changing the dots at the notch, which needs
  no question, used to undo itself right after the change. modularOS now reads these settings back from the right
  place and waits until Multiplayer is really on. If the macOS keychain window is still waiting for you, Multiplayer
  stays switched on and finishes after you answer. **Let people reach this Mac** now waits at most a few seconds
  after your click, so the change no longer runs out of time and undoes itself.
- **A change that fails says why.** **Changes by agents** in **Settings… › Agents**, `modularos log` and the
  command's own answer name one reason, such as "couldn't confirm it, so it was undone", "the macOS keychain said
  no, not on yet; it turns on once modularOS can read it" or "its plugin is off", instead of a bare "didn't work".
  Claude gets the same reason and a next step. In the app you download from the website, `modularos do
  update.check` now says it is not available there; use **Check for Updates…** in the menu bar menu.
- **A switch for typing into Terminal.** **Settings… › Agents** now has **Type into Terminal.app windows**. With it
  on, modularOS can add prompts to sessions that already run in Terminal.app windows, for example from the
  superagent or from your other Mac. It is off on a new install. Starting an agent and answering Allow cards work
  without it.
- **Claude can see how your pairs stand.** `modularos list multiplayer` now tells Claude how many of your other
  Macs and how many people are paired, wait for you, wait to compare a code, wait for the other side or are paused,
  and whether a request to pair waits for you. It gets numbers and states only, never a name, login, address or
  code. After **Create invite link**, and while something waits, Claude tells you the next step, and only you
  compare the code and pair in **Settings… › Plugins › Multiplayer**. While this Mac cannot listen (no address, or
  the port is taken), Claude hears that nothing waits and that the numbers are unknown, because the Multiplayer page
  does not show pairs then.
- **Claude points only to places that exist.** Where Claude or the app tells you to change something in
  **Settings…**, the page is one you can see in the sidebar. A row that shows only sometimes says when, for example
  only with the Voice plugin on. A setting with no row in the window says so instead of sending you to look for it.
  The phone page now sends you to **Settings › Plugins › Phone** on your Mac.

### If you update from 1.1.0-beta.4

Your settings stay as they were. The guide gets its new instructions, and the file **What your superagent knows**
appears from its template, the next time you click **Start** on the guide; a file that is already there is never
overwritten.

### Known limitations in this release

- In the guide's chat, your yes in the conversation is the only consent for a report: modularOS cannot check that
  the guide asked. Every report leaves a trace you can read. See [SECURITY.md](SECURITY.md).
- That a guide chat which is already running picks up the notes skill after you click **Allow and read**, without a
  new **Start**, has been checked by automated tests only, not yet by a person.
- The limitations listed for 1.1.0-beta.4 below still apply, except that a change that fails now says why.

## 1.1.0-beta.4

### What's new in 1.1.0-beta.4

This beta lets Claude change modularOS for you. Ask in an ordinary Claude Code chat, and Claude changes the setting
with a small command that comes with the app. The first launch is new too: one window, three steps, and Claude as
your first agent.

- **Claude can read and change your settings.** The app comes with a command, `modularos`. Claude runs it like any
  other command, so in its usual mode Claude Code first shows its **Allow** card for it. That card is your consent.
  If Claude Code runs without permission prompts, or you told it not to ask again for this command, ordinary
  settings change without a card; changes that open your Mac to others still always wait for modularOS's own
  question (below). The command covers what is in **Settings…**, Multiplayer included: for example "turn off the sound at the top of my screen" ends
  in `modularos set notch.sound=off`. The command never starts modularOS, its helper or an agent, never prints a key,
  password, invite link or token, and prints your name only when Claude asks for exactly that. Some things stay
  yours alone: reading your past prompts, accepting an invite, approving a device, your remote access password,
  autopilot, macOS permissions and removing what modularOS installed. For those, Claude can only open the right
  window (`modularos show past-prompts`, `modularos show installed`), and you decide there.
- **The command and the note come with Connect.** **Connect your agents** now says what it adds: Claude Code
  settings, **A small command** (`~/.local/bin/modularos`) and **A short note** for Claude
  (`~/.claude/skills/modularos/SKILL.md`), which tells Claude the command exists. Nothing is written before you
  click **Connect**. **Undo** on the same screen removes both again and turns agent changes off. **Repair
  modularOS** › **Installed by modularOS** shows them as one row, “modularos command and note”, with **Undo…**. A
  file you changed yourself is never overwritten or removed: it stays, and the page says so.
- **The app asks before it opens your Mac to others.** A change that lets other people or devices in, such as
  remote access, Phone, Multiplayer, an invite link, Secrets, Glauka, sending pictures to a model or turning the
  notch widget off, does not happen on Claude's Allow card alone. modularOS shows its own question at the top of the
  screen: who asks (“Claude wants to change modularOS.”, “Codex wants to change modularOS.” or “A command on this Mac
  wants to change modularOS.”), the folder, one sentence about what changes, one button and **Not now**. The button
  takes only a click, and only after a second; Return and Space do nothing. **Not now** works at once. The countdown
  turns amber in the last 30 seconds, and after 120 seconds without a click nothing changes. After **Not now**, the
  same chat cannot ask again for 10 minutes. This question comes in every agent mode, also when Claude Code runs
  without permission prompts.
- **You see every change.** After each change a grey line at the notch says who changed which setting.
  **Settings… › Agents** lists the last five under **Changes by
  agents**, and `modularos log` shows the same list. After an ordinary change the command also prints an `undo:`
  line with the command that puts the old value back, for example `modularos set notch.sound=on`; paste it to
  Claude, or say "undo that", and the change goes back.
- **A switch for all of it.** **Settings… › Agents** has **Let agents change modularOS**. With it off, Claude can
  still read settings, but every change and every `modularos show` is refused. **Set up…** on the same page adds the
  command and the note if you skipped them in **Connect**, after showing both.
- **Set up with Claude.** Step 3 of **Get started** is now **Set up with Claude**. It opens **+** at the notch with
  Claude's first message; nothing starts until you click **Start**. Claude then starts in a new Terminal window, in
  the folder `modularOS-guide` in your home folder, shows you around and helps you set modularOS up. It goes in a
  fixed order: your agents' hooks; the superagent, where after your yes Claude ticks **Add context from my other
  agents** itself and can open the folder picker so you add a project; where you usually work with your agents,
  with "Look at my Mac for me" as one answer (Claude sees only which of a fixed list of apps are on this Mac and how
  many sessions run where, never folder or session names); then Multiplayer if you want to work with someone:
  Claude checks Tailscale, opens its **Install** step if it is missing, and makes the invite once this Mac listens.
  It does not bring up Glauka, voice, your name, the sound or banners unless you ask, even though the command lists
  them. When the guide opens in Terminal and your Claude Code has auto mode, it starts in auto mode (otherwise, and
  in Obsidian's terminal, in the usual mode); ordinary changes then need no **Allow** card, and changes that open
  the Mac still wait for your click at the top of the screen. In every mode, the guide's folder refuses any shell
  command other than one plain `modularos` command before it runs. There is no separate guide screen any more. If
  Claude has not answered a minute after **Start**, the step says where to look and offers **Show Terminal**.
- **Your past prompts, only in Learn.** Reading your past prompts is allowed only in the app, with **Allow and read**
  in **Learn how you work**. Claude cannot give that consent. After you allow it, Claude can show your masked prompts
  in the chat, but only after you say yes there. When Claude asks to show the window for your past prompts and you
  click **Not now**, it does not open again on Claude's request for 7 days.
- **A menu item to ask Claude.** With the switch on and Claude Code on your Mac, the menu bar menu has **Ask
  Claude to change modularOS…**. It opens **+** at the notch with a first message; nothing starts until you click
  **Start**.
- **Without Claude Code.** The screens work as before. When neither Claude Code nor Codex is on your Mac, the
  **Connect your agents** screen has **Copy prompt**: it copies a prompt you can paste into ChatGPT, Claude or Codex,
  and that prompt walks you through the install.
- **Speech model in Settings.** With the Voice plugin on, **Settings… › Plugins › Voice** has a **speech model** row:
  whether it is on this Mac, and **download** when it can be downloaded. When voice input needs it, the line at the
  notch points to that page.
- **One Get started window on first launch.** The app from the website opens **Get started** right away. While it
  looks at your Mac, the window says “Checking this Mac…”. The old Set Up window no longer opens by itself.
- **How modularOS works.** On a new install the window first plays a one-minute show of the notch in six short
  slides. **Skip** goes straight to the list. The show changes nothing on your Mac. Play it again from the list,
  from **How modularOS works** in the menu bar, or with **Settings › About › Show first-launch again**, which resets
  nothing.
- **Three steps, in order.** **Start modularOS** runs a small helper on this Mac so the notch can show your agents;
  nothing runs before you click it. **Connect your agents** adds the hooks, the command and the note (see above);
  **Show changes** shows the lines first. Without Claude Code it offers **Install Claude Code**. **Start your first
  agent** › **Set up with Claude** (see above); with Codex and no Claude Code it says **Show me** and opens **+** with
  an example sentence. Below the steps is **Work with someone**. The rest is under **More**: **Learn how you work**,
  **Review what it learned**, **Obsidian**, **Tailscale** and **Repair this install**.
- **Consent and changes only by click.** In **Get started**, a button that gives consent or changes something on
  your Mac (**Start modularOS**, **Connect**, **Install Claude Code**, **Allow and read**, **Install**, **Invite**)
  reacts only to a click. In **+**, Return does nothing while the text is still the one modularOS put there.
- **Repair modularOS and modularOS Health in the new look.** The Set Up window is now **Repair modularOS**: a normal
  Mac window like Settings, with the pages **This Mac**, **Your vault** and **Installed by modularOS**. **This Mac**
  lists each step in plain words with its own button and **Fix everything**. The **modularOS Health** window is a
  normal window too.
- **True sentences about where your data goes.** Each source on **Your vault** says in one sentence what happens to
  its text.
- **The notch.** By default the dots are to the left of the camera and your pinned agent is to the right. After this
  update everyone starts with this layout once. With the modularOS Obsidian plugin connected, each dot is an Obsidian
  card that runs an agent, up to 12 dots. When there are more cards than rows in the list, working and pinned agents
  no longer drop under **Others**; the list still follows the order of your cards.
- **No more freeze on a keychain question.** On a Mac paired in Multiplayer, a macOS keychain window about the
  Multiplayer key no longer freezes the notch until you answer it.
- **modularOS in Finder.** Finder, Launchpad, Spotlight and the Dock show the app as modularOS. The file is still
  `moduleONE.app`, so nothing has to move.
- **The Obsidian plugin keeps its settings** after a restart of the Mac. The fixed plugin comes inside the app;
  replace the one in your vault from **Repair modularOS** › **This Mac**.
- **Glauka is a plugin you turn on yourself.** **Settings… › Plugins** always has a **Glauka** row, off on a new
  install; one click on its switch turns her on. The superagent in **+** (**Add context from my other agents**)
  works without her and does not mention her.
- **No banners on a new install.** macOS banners about your agents start off; turn them on in **Settings… › Notch**.
- **The app asks about sound and banners later.** After three days of use, on a day when agents finished or waited
  for you at least three times while you were away, a **modularOS asks** card at the notch offers to turn on what is
  off: **Turn on**, **Set up with Claude** (opens **+** with a ready prompt; Claude starts only when you click
  **Start**) or **Not now** (quiet for seven days). The count stays on your Mac.

### If you update from 1.1.0-beta.3

Claude cannot change anything until you set it up. After the update **Settings… › Agents** may show **Let agents
change modularOS** as on, but agents change nothing until you click **Set up…** on the same page, read what it adds
and click **Set up**. You can also run **Connect** again.

Banners stay as they were: if they were on before the update, they are still on.

### Known limitations in this release

- The app you download from the website does not update itself yet. Download the newest copy again from the
  website.
- The first launch and Claude changing settings have been checked by automated tests, not yet by a person on a clean
  Mac.
- To go back, use the `undo:` line the command prints after an ordinary change, or change the setting in
  **Settings…**. **Changes by agents** is a list only: it has no button to undo an entry, and the grey line at the
  notch takes no clicks.
- `modularos status` does not list problems such as missing hooks or a turned-off widget yet.
- Claude cannot disconnect a moduleONE display, give someone a role in Multiplayer or act on one person there; you do
  those yourself.
- If the notch widget is off, modularOS has nowhere to ask its question, so changes that need it are refused until
  you turn the widget on in **Settings… › Notch**.
- When a change cannot be made, for example remote access while the Phone plugin is off, the command only says it
  failed and does not say which plugin to turn on.
- The command finds the app where it was when you connected, in Applications or in Applications in your home folder.
  If you move the app, open it once from its new place.
- Codex can use the command only after you let it run outside its sandbox; otherwise the command says that the
  sandbox blocked it.
- **Set up with Claude** needs Claude Code. On its first start Claude Code asks in Terminal whether you trust the
  folder `modularOS-guide`; answer there with the keyboard.
- Claude from **Set up with Claude**, and a new agent from **+** while Obsidian with the modularOS plugin is not running, open in a new
  Terminal window. macOS asks once whether modularOS may control Terminal.
- On a new install Glauka is off and is not listed in **Settings › Plugins**: the list shows her only while she is
  on.
- The file is still called `moduleONE.app`; only the name you see is modularOS.
- Multiplayer is for people you trust, and both Macs need Tailscale.
- A question card under the notch has no "Or type your own answer…" field yet.
- If you update from 1.0.0-beta.9, every plugin except Codex and Multiplayer is off once, until you turn it on in
  **Settings › Plugins**.
- Settings, Get started, Repair modularOS and modularOS Health are normal Mac windows with a title bar. Agent Gallery,
  Secrets, Update and Report are only bigger.
- The limitations listed for 1.1.0-beta.3 and earlier below still apply, except where this entry says otherwise.
- What an agent can and cannot do with the command, and its known gaps: [SECURITY.md](SECURITY.md).

## 1.1.0-beta.3

### What's new in 1.1.0-beta.3

This beta lets you put an agent out of the way with one click, and start a new agent right from the notch.

- **Hide an agent.** Right-click a dot next to the notch, an agent's row in the list, or a question or permission
  card, and choose **Hide**. The agent moves to **Others · N**: no dot, no card on top of the list, no sound and no
  banner. On a dot that stands for a group of agents, **Hide** hides the agents in that group at that moment; an
  agent that joins the group later shows as usual. If a hidden agent waits for you, **Others · N** shows an amber
  dot, and you can still open its card there and answer or allow. Hiding sends nothing to the agent: its question or
  request keeps waiting. To bring it back, right-click it in **Others** and choose **Show**; agents hidden together
  come back together. Hiding ends by itself when the agent's session ends. Hiding a pinned agent unpins it.
- **A new agent from +.** Move the pointer over the notch and a small **+** shows up next to the dots. Click it, type
  what the new agent should do, pick a folder (or **Choose folder…**) and, when Codex is on, Claude Code or Codex,
  then click **Start**: the agent starts right away with your text as written. To have the superagent write the
  first prompt instead, tick **Add context from my other agents**; the button becomes **Prepare**. The superagent
  turns your words into a prompt that takes into account what your other agents are doing, and shows it on a card
  with a blue outline for you to read. If it can't, the card shows your text as written. **Edit** lets you change
  the prompt and **Cancel** closes the card. A prepared prompt starts only when you click **Start** on the card.
  The app remembers whether the box is ticked. A double click still starts only one agent. When an agent is waiting
  for your permission or answer, its card stays above the **+** field and card.
- **A click on a workflow mark acts at once.** Clicking a workflow mark or its row no longer waits to see if a
  double click follows. A double click still takes the mark off the strip.
- **Invite links connect only the card you clicked.** You can paste a link in **Have a link? Paste it here** without
  turning Multiplayer on first; pasting alone turns nothing on and sends nothing. When **Connect** will turn
  Multiplayer on, the card says so. **Connect** pairs only with the person on the card you clicked. Changing the
  link, clicking **Paste** again or clicking **Cancel** while it waits stops it.
- **Source builds can use your own Developer ID.** If you build modularOS from source and have a Developer ID, you
  can sign your builds with it. macOS then keeps your **Always Allow** answers for keys and permissions across
  updates. It is off until you turn it on. INSTALL.md, "Source builds signed with your Developer ID", has the steps
  and the way back.

### Known limitations in this release

- The app you download from the website does not update itself yet. To get a newer version, download it again from
  the website.
- Two people on different Tailscale accounts must share their Macs with each other in the Tailscale admin panel
  before they can pair.
- When Obsidian with the modularOS plugin is not running, a new agent from **+** opens in a new Terminal window. Its
  card says so before you click **Start**.
- A question card under the notch has no "Or type your own answer…" field yet. To answer in your own words, use the
  agent's terminal.
- A hidden agent can still make a sound when the superagent raises an alarm about it. If the agents service restarts
  very quickly, a hidden agent may make sounds again until you hide it again.
- If you update from 1.0.0-beta.9, every plugin except Codex and Multiplayer is off once, until you turn it on in
  **Settings › Plugins**. With Glauka off there is no superagent window: no chat, no **Write** and no **Look**.
- With the Secrets plugin on, modularOS still reads its keychain entries when it starts.
- **Other Macs** is shown in Plugins but is not available yet.
- An agent cannot ask a person through Multiplayer on its own yet. You ask from **People**.
- Commands for the superagent and shortening agent names with a model are not in this beta.
- With **Codex** off in Plugins, Codex agents no longer show under the notch, in the list or in the menu bar, but the
  agents service still reads Codex session details in the background while the `~/.codex` folder exists. Codex hooks
  you set up earlier stay until you remove them in **Connect**.
- Only Settings and Get started are normal Mac windows with a title bar. Agent Gallery, Secrets, Update and Report
  are only bigger.
- The limitations listed for 1.0.0-beta.9 below still apply, except where this entry or the 1.1.0-beta.2 and
  1.1.0-beta.1 entries say otherwise.

## 1.1.0-beta.2

### What's new in 1.1.0-beta.2

This beta tidies the list under the notch, gives the windows the notch's black and cream, and turns Multiplayer on,
so you can ask one person you trust a question right from the notch.

- **A ready app to download.** modularOS now comes as a signed and notarized disk image (.dmg) on the modularOS
  website, for Macs with Apple silicon and macOS 14 or later. It does not update itself yet: to get a newer version,
  download it again. Building from source stays as the second way to install.
- **The list under the notch is shorter.** It shows up to five agents: first the ones waiting for you, then the ones
  working, then the pinned ones, then the rest. The others sit behind **Others · N** at the bottom. Click it and they
  open right there, under the list; click again to close them. The view with filters is gone. The "this Mac" line
  and the marks for other Macs next to the notch are gone too.
- **Workflow marks next to the notch.** A running workflow with two to six phases shows as a bar cut into one
  segment per phase: done phases in cream, the current one in orange, the ones to come empty. Hover the mark to read
  what it is, for example "Workflow running · *name* · phase 1 of 2", "Workflow finished · *name*" or "Workflow failed
  · *name*". Double-click the mark, or choose **Dismiss** at the top of its menu, to take it off the strip. Dismissing
  a running workflow only hides its mark; the workflow itself goes on.
- **Hide an agent.** Right-click a dot next to the notch, a row in the list, or a question or permission card and
  choose **Hide**. The agent moves to **Others · N**: no dot, no card on top, no alert. If it waits for you there,
  **Others · N** shows an amber dot, and you can still answer or allow from there. Nothing is sent to the agent.
  **Show** brings it back; the hiding ends by itself when the session ends. Hiding a pinned agent unpins it.
- **Pin instead of follow.** Hover a row and click the pin to pin that agent. A pinned agent keeps an orange pin next
  to its name, sits to the left of the camera and shows its progress there. The menus say **Pin**, **Unpin** and
  **Pinned agents**.
- **A permission or question card goes away when the agent has moved on.** If the agent got its answer somewhere
  else (for example, Claude Code's own safety check said no) and went on with other work, the card under the notch
  closes by itself. Closing it never counts as Allow or Deny.
- **Black and cream windows.** Settings and Get started use the colors of the notch: black, cream and warm grey,
  with a title bar that blends into the window. The app has a new icon, a black tile with a cream mark.
- **Settings starts on Notch.** The sidebar has five pages: Notch, Agents, Plugins, General and About. **Notch** holds
  what you see next to the camera: the dots, your pinned agents with **Unpin all**, the sound when an agent needs
  you, when to interrupt you, banners, the welcome-back summary and your projects with **New project…**. There is no
  Notifications page any more: its settings are on Notch. **Agents** has your models, **Your prompts** and **What I
  learned about you**. The switch to approve file reads automatically is no longer shown. **About** looks like the
  other pages.
- **Multiplayer is on from the start.** Its plugin is on in **Settings › Plugins**, also after an update. Until you
  click something in Multiplayer for the first time (**Turn on**, **Invite** or accepting a pair), modularOS checks
  nothing for it when it starts: no Tailscale check, no keychain read, no notifications. Nothing listens and nothing
  is sent until you turn it on in its settings. If you turned the Multiplayer plugin off in 1.1.0-beta.1, it is on
  again after this update. If you had turned Multiplayer itself on before, it listens again as it did, with your pairs
  as they were: right after modularOS starts, or at the latest once you open its settings page. To turn the plugin
  off, use its switch in **Settings › Plugins**.
- **Multiplayer settings** look like the rest of Settings: **People**, **Invite someone**, **This week**, **Your other
  Macs** and **Connection details**. **This week** counts the questions you asked and got answered, and the requests
  you received and allowed, on this Mac.
- **Invite with a link.** In **Invite someone**, click **Create invite link** and send the link to one person. It works
  once and expires in 24 hours; **New link** stops the old one. The other person pastes it in **Have a link? Paste
  it here** on their Mac and clicks **Connect**. Neither of you has to turn Multiplayer on first: **Create invite
  link** and **Connect** turn it on, and pasting alone turns nothing on and sends nothing. The card shows the name and
  the Mac from the link on separate lines. Both of you click **Turn on** next to **Let people reach this Mac**: you,
  so their request can reach your Mac, and they, so your answer can reach theirs; their page points to it after
  **Connect**. You then see "*name* opened your invite" with **Connect** and **Decline**, and nothing is paired until
  you click **Connect**. Pasting a link never connects by itself. Pairing by comparing codes is still there, under
  **Pair with a code instead**.
- **Tailscale in one click.** **Let people reach this Mac** turns on the Multiplayer entrance in Tailscale with one
  click, instead of a command you copy into Terminal. It opens this Mac to your own Tailscale network only. If
  Tailscale does not answer, the page shows the command to run once in Terminal instead. After a restart the row
  reads **On · turned on from this Mac**, with **Turn off**. The switch for the whole of Multiplayer is called **Turn
  off Multiplayer**, so the two are not mixed up.
- **Get started** has a new item, **Work with someone**, with **Invite**. It opens Multiplayer at **Invite someone**.
  It needs Tailscale first, the item above it.
- **People, next to the notch.** After you pair with a person, an owl appears on the right side of the notch. A dot on
  it means an answer you have not opened yet; a number means questions waiting. Click the owl to open **People**:
  pick a person, type your question and click **Ask**. Nothing is sent until you click. Their answer comes back on a
  card with **Copy**, **Ask a follow-up** and **Done**. **In flight** lists what you sent and are still waiting for.
- **A request from another person comes to you as a card.** When someone you paired with asks for your agent's help,
  a card opens under the notch. **Allow** lets one of your agents work on it. **Choose another** picks a different
  agent. **Decline** says no, with a reason if you want. Nothing runs before you click **Allow**.

### Known limitations in this release

- The app you download from the website does not update itself yet. To get a newer version, download it again from
  the website.
- Two people on different Tailscale accounts must share their Macs with each other in the Tailscale admin panel
  before they can pair.
- A question card under the notch has no "Or type your own answer…" field yet. To answer in your own words, use the
  agent's terminal.
- If you update from 1.0.0-beta.9, every plugin except Codex and Multiplayer is off once, until you turn it on in
  **Settings › Plugins**. With Glauka off there is no superagent window: no chat, no **Write** and no **Look**.
- With the Secrets plugin on, modularOS still reads its keychain entries when it starts.
- **Other Macs** is shown in Plugins but is not available yet.
- An agent cannot ask a person through Multiplayer on its own yet. You ask from **People**.
- **+** (a new agent with a first prompt prepared by the superagent), commands for the superagent and shortening
  agent names with a model are not in this beta.
- With **Codex** off in Plugins, Codex agents no longer show under the notch, in the list or in the menu bar, but the
  agents service still reads Codex session details in the background while the `~/.codex` folder exists. Codex hooks
  you set up earlier stay until you remove them in **Connect**.
- Only Settings and Get started are normal Mac windows with a title bar. Agent Gallery, Secrets, Update and Report
  are only bigger.
- The limitations listed for 1.0.0-beta.9 below still apply, except where this entry or the 1.1.0-beta.1 entry says
  otherwise.

## 1.1.0-beta.1

This beta makes modularOS easier to use with the mouse alone. Everything you can do has a button you can click.
Keyboard shortcuts still work, but the lines that list them are hidden.

- **Plugins.** A new page, **Settings › Plugins**, lists the optional parts of modularOS, each with a switch: Codex,
  Multiplayer, Phone, Other Macs, Voice, Dictation, Agent Gallery, Obsidian, Secrets and Glauka. A plugin that is
  off is really off. It has no menu item, no row under the notch and no step in Get started. It does not start
  anything and does not read your keychain. A plugin that is on has a **Settings** button for its own options. On a
  new install every plugin is off, except Codex, which turns on by itself when Codex is on your Mac. **After this
  update every plugin is off once, also the ones you had on in beta 9.** Turn on the ones you want again in
  **Settings › Plugins**. Your pairs, phone password, keys, secrets and notes stay as they were.
- **Settings is a normal Mac window**, 760 × 520, with a title bar and a red close button. A sidebar has six pages:
  General, Notifications, Superagent, Agents, Plugins and About. Every row has a real switch, menu or button, and the
  help under each row is always shown. **Show keyboard hints** in **Settings › General** brings back the lines
  that list the shortcuts.
- **The list under the notch.** When an agent asks a question or asks for permission, its card opens inside the
  list, in its place. Answer options are large tiles you click. A permission card shows the whole command (up to 8
  lines) with **Allow** and **Deny**. When the command is too long to show in full, there is no **Allow** on the card,
  only **Open terminal**. A long question wraps to three lines with **Show more**. The "this Mac" line shows only
  when agents from more than one Mac are in the list. **follow** shows only when you hover over a row. Long agent
  names are shortened by a fixed rule (no model), and the full name shows when you hover.
- **Get started** replaces the Set Up window as the first window. It is a normal Mac window with five items in any
  order: Connect your agents, Learn how you work, Review what it learned, Obsidian and Tailscale. A green check
  means done; the next sensible step has an orange ring. **Install** next to Obsidian and Tailscale downloads the
  app from its maker, checks that it is signed by that maker, and installs it, with a progress bar and **Cancel**.
  Tailscale finishes in the macOS Installer window, where you type your password yourself. **Skip** leaves an item
  on the list. Reopen the list any time with **Get started…** in the menu bar.
- **Learn how you work** now also writes two fixed notes with you: how you work with agents, and who to ask about
  what. Nothing is written until you say yes. The notes helper refuses a note that contains an e-mail address or a
  phone number.
- **Fixes from beta 9.** With Phone and Secrets off, modularOS no longer reads the keychain when it starts: the phone
  record is read only with the Phone plugin on, Secrets only with the Secrets plugin on, and the reports switch is
  read once and kept in memory. Reading a key no longer writes to it,
  so macOS stops asking about the keychain again and again. The ElevenLabs key is read only when the Voice plugin is
  on.
- **Voice and the superagent.** Glauka speaks with an ElevenLabs voice only when the **Voice** plugin is on; until
  then she uses this Mac's voice. If you let the superagent use your ElevenLabs key in beta 9, turn **let superagent
  use this key** on again in the Voice settings: a key saved without the new marker counts as off. The superagent
  works in **Prepare** mode: it prepares, and you click to send. A Countdown or Autopilot choice saved by an earlier
  beta works like Prepare.
- **The strip next to the notch** goes back to the new default after this update, also if you had changed it in beta
  9: pinned agents on the left, the other dots on the right. Change it again in the strip's menu.

### Known limitations in this release

- After the update, every plugin is off until you turn it on in **Settings › Plugins** (see above). With Glauka off
  there is no superagent window: no chat, no **Write** and no **Look**.
- **Settings › Agents › Approve file reads automatically** does not work in this beta: the agents service does not
  save it yet, so the switch goes back to off. File reads keep asking you, as before.
- With the Secrets plugin on, modularOS still reads its keychain entries when it starts.
- **Other Macs** is shown in Plugins but is not available yet ("Coming in the next beta.").
- An agent asking a person through Multiplayer is not visible in this beta: the groundwork is in the agents service,
  turned off, and the screens come in the next beta.
- **+** (a new agent with a first prompt prepared by the superagent) and commands for the superagent come in 1.2.0.
  Shortening agent names with a model comes in 1.2.0 too.
- With **Codex** off in Plugins, Codex agents no longer show under the notch, in the list or in the menu bar, but the
  agents service still reads Codex session details in the background while the `~/.codex` folder exists. Codex hooks
  you set up earlier stay until you remove them in **Connect**.
- A question card under the notch has no "Or type your own answer…" field yet. To answer in your own words, use the
  agent's terminal.
- Customize is not split between General and Agents yet: your projects are in **Settings › General**.
- Only Settings and Get started are normal Mac windows with a title bar. Agent Gallery, Secrets, Update and Report
  are only bigger.
- Pins and the bell on rows under the notch are not in this beta; hovering a row shows **follow**, as before.
- The limitations listed for 1.0.0-beta.9 below still apply, except where this entry says otherwise.

## 1.0.0-beta.9

- Multiplayer (experimental, off by default): a pair now counts as trusted only with a seal over its key, login,
  address and state. What you see in **Settings › Multiplayer** after you update from beta 8:
  - A pair that was active (a person or one of your Macs) comes back **paused** with the line "paused by the update ·
    resume to trust again". This Mac takes no questions or prompts from it until you press ⌘↵ **resume**. Resume
    brings the pair back as it was: your own Mac gets its role back, and **prompts from your Macs** stays as you set
    it.
  - A pair you had paused yourself stays paused, without that line, and also needs only ⌘↵ **resume**.
  - A pair from beta 5 or earlier that no later version saved again (beta 8 showed it as **compare code** too) shows
    **compare code** with the line "from an older version · compare again" and its full address with the port.
    Nothing goes to that address until you act. Check that the address is the Mac you expect, compare the whole code
    with the code shown on the other Mac (or read it to the other person), and press ⌘↵ (**code matches · pair** for
    your Mac, **codes match · pair** for a person). For your own Mac the next line is "then allow its prompts here
    again": after the comparison it is paired without a role, so choose **allow prompts from** *name*… (space) and
    press ⌘↵ **allow** *name*.
- Multiplayer: a pair whose address or seal was changed outside the app shows "changed outside the app · compare
  again" and waits for the same code comparison. A pair whose state was changed outside the app comes back paused with
  "changed outside the app · resume to trust". Lowering trust (pause, remove, a changed key, taking a Mac's role
  away, turning off **prompts from your Macs**) now also stops the turn that is running ("stopping this turn…"), and
  requests already allowed for that pair end. **prompts from your Macs** turns on only with ⌘↵ or a click; space
  only shows what it would do. **confirm new key** confirms only the new code the row showed; if that code changes
  while you look, the row says "the new code changed · compare it again" and ⌘↵ works again only after a short pause.
  **Stop** on a Codex task is confirmed only when all its processes have ended.
- Multiplayer: after the agents service restarts, a request that was running and an answer waiting to be passed on
  now wait until the board has its sessions again (up to 30 seconds after the board starts), instead of ending as
  failed. An answer from Codex that can't be saved ends the request with an error and frees the pair. A failed start
  no longer keeps Multiplayer off until the service restarts. An invitation that did not arrive is sent again with
  pauses that grow up to 5 minutes, not every second.
- Phone: a prompt shows **Sent** only after your Mac confirms it reached the agent. Without that, the message stays
  on the screen as "Not confirmed. Can't reach your Mac." with **Retry** and **Copy text**. **Retry** asks about the
  same message, so it does not deliver it a second time (it is offered for 9 minutes; a restart of the agents service
  is an exception, see Known limitations). A late error no longer replaces what you are typing in the field (a
  prompt, an answer to a question, a question to Glauka).
- Phone: **Sign out** without a connection says "Signed out on this phone only. Your Mac didn't confirm it and may
  still send notifications here." with what to do next. A removed or signed-out phone loses its calls in progress,
  and notifications check before each delivery that the phone was not removed. Hidden and direction-changing
  characters are taken out of Glauka's drafts; a command with such characters cannot be allowed from the phone
  ("Part of this command is hidden. Allow it on your Mac, or deny it here."). Two answer options that looked the same
  now show their full text.
- Phone: a long list of revoked phones no longer cuts off the phone you use, and every revoked phone stays blocked.
  Under each phone in **Settings › Remote access**, the help now says "A phone that knows the password can sign in
  again, so change the password too."
- Voice: the ElevenLabs key is read from the keychain only when Glauka first speaks, once per session. After the
  app was built again (an update builds it from source), macOS may ask once for access to the keychain. When the
  saved key can't be read, Glauka uses this Mac's voice and **Settings** says "modularOS can't read the saved key, so
  Glauka uses this Mac's voice. Remove it and paste it again." Dictation recovers from a missing permission or a
  stalled speech engine without a restart. **New chat** cancels a recording, also while it is being
  recognized, and a chat takes text only from a recording started in it. The language you choose in the capsule now
  also reaches local Whisper.
- Glauka knows how modularOS is installed and set up: Set Up, Settings, Health Check, connecting agents, voice,
  phone, updates, uninstalling and reports. A new vault gets a section in its CLAUDE.md that points to the guides.
  A draft sent from the Mac goes to the agent named on its card; while the card switches to another agent it says
  "Switching to … Send again in a moment." **esc** while a draft card says "Looking…" cancels that draft: a late
  answer no longer opens the card again.
- Glauka's notes: deleting them reports success only when the files are gone, and the work history goes only after
  the notes. **Apply** no longer overwrites a note it could not read. A full refresh of prompts builds the new set
  next to the old one; **Stop** or an error keeps the old set. When Glauka reads an agent on her own and its project
  is private (a folder path with a word such as private, personal or finance), the model gets only the agent's state,
  not its conversation or screen. A late advisor opinion no longer reopens a card you closed. Glauka's history of
  sent drafts now also reads a month whose file grew past 4 MB (its most recent part).
- Health: with no microphone connected, the Voice row says "No microphone found. Connect a microphone." A check you
  start with **Refresh** keeps its result when an automatic check comes in at the same time, and **Checked** shows
  when your check ended. A **Saving changes** row tells you when changes to a settings or state file are not being
  saved ("They are lost when the service restarts."). Quitting or restarting modularOS now asks first while Glauka,
  an advisor, a phone brief or a transcription is still working. **Settings › Models** drops an old error once the
  service answers again, and after a failure it marks old data with "Showing values from HH:MM. The background
  service is not answering."
- Settings and saved state: a settings or state file that cannot be read is no longer overwritten; changes stay in
  memory until the next start. A failed save undoes only that change and reports an error. A settings file from a
  newer version is refused instead of changed. In **Settings › Remote access**, turning off **private network only**
  and unlocking **sign-in locked** run only with ⌘↵ or a click, and the row first says what will change. Closing a
  session with a double click starts one countdown, not two, so undo stops it. Workflow ends survive a failed save,
  and a workflow end you already saw is not reported again. An agent can no longer archive or bring back rows on the
  board.
- Obsidian plugin: Google accounts are separate for each vault. After the update the plugin may ask you once to sign
  in to Google again. **Reconnect** opens your accounts with a **Reconnect** button for each and changes nothing until
  Google confirms the sign-in. The window says Connected only when Claude Code tools can use the account; otherwise
  it says **Signed in, tools not ready** with the reason. An account signed in with your own Google client keeps that
  client, so it is refreshed. Your own changes to the Google entry in `.mcp.json` stay after a start. Starting an
  agent in Obsidian reports success only once its terminal has taken the command; otherwise the card shows an error
  and you can start the agent again.
- **Set Up**: the Obsidian step shows the vault you set up and whether the plugin is on ("Checking…" until the vault
  has been read), instead of off with a vault to choose again. **Add folder…** adds and confirms only the folder you chose. Paths you have not confirmed and a
  prompt changed outside **Agent Gallery** still wait for you, a second folder no longer drops the first, and a
  refusal stays on screen in its own sentence. When only some advisors got the folder, the row says "added for N of
  M".
- Updates: a stalled `git` is stopped with all its processes, so it no longer holds an update. **Cancel Update** while
  the update is being prepared means the updater never starts. Later, it shows "Cancelling…" until the updater
  answers; until then the update may still finish, and "Update cancelled" means your version was not changed. If the
  updater is stopped while it swaps the app, the old version is put back.
- Reports: if you turn reports off while reports are being sent, no further batch leaves. Turning them off in the app
  is also written to the state file once the agents service runs, so a later installer run sends no report.
- Hooks: a broken or unusual Codex hooks file no longer stops the hooks for Claude Code; you get a warning, and an
  error only when you asked for Codex by name.
- Uninstalling: `scripts/odinstaluj.sh` names the modularOS hook entries that stay and the file they are in, instead
  of saying there are none to remove, and asks before it moves the app. For the app from a disk image, it says the
  consent to start the service was cleared only after it checked; otherwise it prints the commands to run by hand.
- Reports and documents: turning reports off with a variable now names the right file: put `export DO_NOT_TRACK=1`
  in `~/.zprofile` (`~/.zshrc` does not work) and restart modularOS. TELEMETRY.md gives the full command for the
  service's own switch, and the variable now reaches the service. README, the work journal row in Settings and the
  onboarding text now say what goes to your model: after **Allow and read**, Glauka's chats and drafts include your
  50 most recent prompts (set it to 0 in **Agent Gallery**), and with the work journal on, its entries for the days
  you ask about. INSTALL.md lists what uninstalling deletes for good and the keychain entry that keeps your choice
  about reports.
- Changed, please note: after the update, pairs in Multiplayer wait for you as described above. In **Settings ›
  Multiplayer**, space no longer turns on **prompts from your Macs**. In **Settings › Remote access**, space no longer
  turns off **private network only** and Return no longer unlocks **sign-in locked**. Quitting modularOS asks first
  while Glauka is still working.

### Known limitations in this release

- A Google account connected with your own Google client before this version is still refreshed with the plugin's
  client and stops working after about an hour. **Reconnect** signs it in again with the plugin's client; to keep
  your own client, **Disconnect** it and connect it again under **Advanced: Bring Your Own OAuth Client**.
- If `gh` was signed in before the installer ran (over SSH, or without letting Git use it), background updates can
  be refused, although INSTALL.md says the sign-in is enough.
- After the agents service restarts, Codex sessions that finished in the last 12 hours come back as finished and
  not yet seen, even if you had looked at them.
- When only the shell that Codex started for a command is killed, the widget card can stay up to 15 seconds and
  **Allow** can show as accepted although Codex never gets it. With the widget turned off, Codex still waits up to
  15 seconds before it asks in its terminal.
- Codex installed after modularOS started is seen only after you quit and reopen modularOS.
- The cards under the notch (agent, update ready, secret request) take mouse clicks only; they have no keyboard
  shortcuts.
- Your prompts, Vault and Sent in Agent Gallery keep their earlier look.
- Updates: if the new version stops right after it starts, modularOS does not go back by itself. The previous
  version stays in `~/modularOS-kopie`, and **Go back to the previous version** restores it by hand. Each update
  keeps a full copy of the app there, and old copies are not removed: delete the old ones yourself when the disk fills
  up. If the power goes off in the short moment while the app is being swapped, the built-in restore can fail; the
  backup is still on disk.
- Reports: if you turn reports off in the app while the agents service is not running, the state file gets it only
  when the service next starts. An installer run in between still sends a report.
- The ready-made app in a disk image (.dmg) is not signed and is not offered for download; install as before. That
  app has no uninstall inside it yet.
- Phone: if the agents service restarts, **Retry** can deliver a message a second time.
- Phone: **revoke** in **Settings › Remote access** does not stop a phone that knows the password: it can sign in
  again as a new device. Change the password too. Passkeys added by a revoked phone stay until **reset remote
  access…**.
- Phone: "Passkey added" can show a few seconds before your Mac has saved the key. If the service stops in that
  moment, sign in with the password and add the passkey again.
- Phone: no agent start, no context bar, no Compact and no call budget yet. The phone page and remote access are
  experimental and off by default, and have not been tried on a real iPhone.
- When a settings or state file cannot be read, modularOS keeps your changes in memory only, and they are lost at
  the next start. Health shows this as **Saving changes**, but not for a settings file that is read-only.
- Multiplayer between people is meant for people you trust.
- Multiplayer: a prompt to your own other Mac can be sent by any local program that modularOS takes for a person,
  not only by the app. A local program can also take your Mac's role away from a pair with one request.
- Multiplayer: after a sudden power loss the pair list can come back empty, and you pair again. Many slow connections
  from your Tailscale network can use a lot of memory.
- The app does not check that the program at the agents service address is modularOS before it sends it questions
  and prompts.
- Once you turn on **Agent board: supervisor may type go-aheads** (Obsidian plugin settings, or on the board), the
  supervisor types a short go-ahead written by the model into an agent after a 15 s countdown, without asking each
  time.
- **Move modularOS to Applications** can replace a newer copy with an older one: **Replace** does not show the two
  versions.
- The **Something to read** row in **Set Up** shows only the last path.
- When an agent fails to start in Obsidian, the card shows the error but has no button to try again, and the empty
  terminal stays open. Start the agent again yourself.
- INSTALL.md says pairing with another person is not in the app; it is, as part of experimental Multiplayer.
- An installation updates from the repository it was installed from. To switch it to this one, run
  `bash ~/modularos/start.sh channel set klemensgc/modular-os` once.
- The Codex transcript and sending to a Codex session on the phone are not in this beta. What works where for Claude
  Code and for Codex: [TESTING.md](TESTING.md#claude-code-and-codex-what-works-where).

## 1.0.0-beta.8

- One look for the app's windows: **Set Up This Mac**, **Set Up** (with **Connect your agents**, **Learn how you
  work** and **What's new**), **Agent Gallery**, **Update modularOS**, **Secrets** and the first-run guide are now one
  black column like Settings: no title bar and no window buttons, **esc** in the top left corner (it goes back, and
  on the first screen closes the window), the height follows the content, rows with one value on the right and the
  full help under the row you are on, and one line of keys at the bottom. Paths and commands are shown in full, never
  cut. Everything works from the keyboard: ↑ and ↓ move, Return opens or runs the row, space switches, **esc** goes
  back, ⌘W closes. Clicking works as before.
- **Set Up This Mac**: a list of pages (permissions, your Mac, your vault, installed), each step as a row with its
  state. A step, **Start**, **Fix everything**, saving permissions and undoing run only with ⌘↵ or a click on the
  word, after the window shows what will change.
- **Connect your agents**: what connecting writes, with the full path of every settings file, stays at the bottom of
  the window whatever row you are on, also after a failed attempt next to **try again**. Writing and removing the
  hooks runs only with ⌘↵ or a click on a row you picked yourself. **Start a session** and **Install Claude Code**
  open Terminal only with ⌘↵ while you are on their row, where the command and how much of your plan it uses are
  shown. **Show changes** opens the changes to the file in the same column.
- **What's new** shows the text of each item under its name, including the note about usage reports.
- **Learn how you work**: **Allow and read** runs only with ⌘↵ or a click on the row, with everything it reads
  listed under it. **Delete what was read** runs only with ⌘⌫ or a click. **Delete everything…** is a screen in the
  column. A failed delete now says so; the notes stay.
- The first-run guide: permission rows show the full name of the permission and what macOS will do before you ask,
  and macOS is asked only with ⌘↵ or a click on the row. The microphone test starts only when you start it, and says
  first which input it listens to. Installing and removing the hooks show the full paths at the bottom and run only
  with ⌘↵ or a click. On the tour screens Return goes to the next screen and ⌘⌫ skips the tour.
- **Agent Gallery**: Glauka and the advisors as a list with the whole figure in each row, an advisor's card in the
  same column, editing a prompt and a new agent with ⌘S and **esc**. Letting in paths, "keep it" and "I read it" run
  only with ⌘↵ or a click on the row, with every path shown in full first.
- Updates: when an update prepared in the background is ready, the question about restarting comes as a card under
  the notch with **Restart now** and **Later**. It goes away after 10 seconds, or waits while the pointer is on it.
  If the card cannot show (the widget is busy, or the screen has no notch), you get the notification as before.
  **Restart now** checks again for running work and asks if there is some.
- Secrets: the card under the notch that asks for a secret shows everything in full when you decide: the names of
  the secrets, the process, the full folder, the command, the scope and the time, with **Allow** and **Deny**. The
  **Secrets** window is one list with access, activity, import and settings. Deleting a secret, turning on agent
  requests, turning off Touch ID for approvals, importing and deleting an export file need ⌘↵ or a second click.
  A revoked approval no longer comes back after a restart, and a failed save of the settings is shown.
- Changed, please note: in **Set Up This Mac**, **Fix everything** no longer runs on Return. In **Set Up**, connecting
  the hooks and **Allow and read** no longer run on Return. In the first-run guide, Return no longer asks macOS for a
  permission, and the microphone test no longer starts by itself when you open that step.
- The groundwork for a ready-made app in a disk image (.dmg) is in place: first run without build tools, a choice
  when a source install is on the same Mac, and `scripts/odinstaluj.sh` removes only what that app set up. The
  image is not signed yet and is not offered for download in this beta; install as before.

### Known limitations in this release

- A Google account connected in the Obsidian plugin with your own Google client is not refreshed by the plugin and
  stops working after about an hour.
- If `gh` was signed in before the installer ran (over SSH, or without letting Git use it), background updates can
  be refused, although INSTALL.md says the sign-in is enough.
- After the agents service restarts, Codex sessions that finished in the last 12 hours come back as finished and
  not yet seen, even if you had looked at them.
- When only the shell that Codex started for a command is killed, the widget card can stay up to 15 seconds and
  **Allow** can show as accepted although Codex never gets it. With the widget turned off, Codex still waits up to
  15 seconds before it asks in its terminal.
- Codex installed after modularOS started is seen only after you quit and reopen modularOS.
- The cards under the notch (agent, update ready, secret request) take mouse clicks only; they have no keyboard
  shortcuts.
- Your prompts, Vault and Sent in Agent Gallery keep their earlier look.
- Multiplayer between people is meant for people you trust.
- Phone: no agent start, no context bar, no Compact and no call budget yet. The phone page and remote access are
  experimental and off by default, and have not been tried on a real iPhone.
- An installation updates from the repository it was installed from. To switch it to this one, run
  `bash ~/modularos/start.sh channel set klemensgc/modular-os` once.
- The Codex transcript and sending to a Codex session on the phone are not in this beta. What works where for Claude
  Code and for Codex: [TESTING.md](TESTING.md#claude-code-and-codex-what-works-where).

## 1.0.0-beta.7

- Glauka on the phone: when you open the phone page after a break, a short brief from Glauka above the list of agents
  says what happened since you last looked, written from her agent cards (at most one model call every 5 minutes). In
  the message field below you talk to her as on the Mac. When she drafts a prompt, the phone shows the whole text and
  the agent it goes to, with **Send** and **Discard**: one tap on **Send** sends exactly the version on the screen. It
  is the same draft as under the notch on the Mac, in the same line of drafts, so sending it on one removes it from the
  other. An agent's view on the phone also shows Glauka's card for that agent. Reading a file and starting an agent
  stay on your Mac: on the phone Glauka says so instead.
- Settings in one column: the window has no title bar and no window buttons, **esc** sits in the top left corner,
  and the height follows the content. Each section is a list of rows with one value on the right and a short help
  line under the row you are on. Everything works from the keyboard: ↑ and ↓ move between rows, Return opens a section
  or runs the row's action, space and ← → change a choice, **esc** goes back and on the list closes the window, ⌘W
  closes it from anywhere. Clicking works as before.
- The perspectives menu (click the figure by the widget to choose Glauka or an advisor) has the same look: a black
  column with **esc** in the top left corner, rows with the whole figure, and a line of keys at the bottom: ↑ and ↓
  pick, Return chooses, ⌥↑ and ⌥↓ switch. The drum by the figure has no outlines.
- Changed, please note: in **Settings › remote access** a device waiting to be let in shows its verification words in
  full, and only ⌘↵ (or a click on **allow**) lets it in; Return and space no longer do. ⌘⌫ or **deny** refuses it.
  In **Settings › superagent** the **autopilot** mode, which sends right away, is chosen only with ⌘↵ or a click on
  the word; space and the arrows skip it.

### Known limitations in this release

- A Google account connected in the Obsidian plugin with your own Google client is not refreshed by the plugin and
  stops working after about an hour.
- If `gh` was signed in before the installer ran (over SSH, or without letting Git use it), background updates can
  be refused, although INSTALL.md says the sign-in is enough.
- After the agents service restarts, Codex sessions that finished in the last 12 hours come back as finished and
  not yet seen, even if you had looked at them.
- When only the shell that Codex started for a command is killed, the widget card can stay up to 15 seconds and
  **Allow** can show as accepted although Codex never gets it. With the widget turned off, Codex still waits up to
  15 seconds before it asks in its terminal.
- Codex installed after modularOS started is seen only after you quit and reopen modularOS.
- The agent card under the notch takes mouse clicks only; it has no keyboard shortcuts yet.
- Multiplayer between people is meant for people you trust.
- Phone: no agent start, no context bar, no Compact and no call budget yet. The phone page and remote access are
  experimental and off by default, and have not been tried on a real iPhone.
- An installation updates from the repository it was installed from. To switch it to this one, run
  `bash ~/modularos/start.sh channel set klemensgc/modular-os` once.
- The Codex transcript and sending to a Codex session on the phone are not in this beta. What works where for Claude
  Code and for Codex: [TESTING.md](TESTING.md#claude-code-and-codex-what-works-where).

## 1.0.0-beta.6

- Codex without Claude Code: when Codex is on your Mac and Claude Code is not, Glauka's conversation and drafts,
  Look, the advisors, building notes in Agent Gallery and the agent cards run through `codex exec` on your Codex
  sign-in: read-only, with no session saved, no hooks and none of your Codex settings. With neither Claude Code nor
  Codex, the owl, Set Up, Agent Gallery and the advisors say "Needs Claude or Codex" instead of showing an error.
  In **Connect your agents**, a Mac with only Codex gets **Start a session**. The README has a table of what works
  where for Claude Code and for Codex.
- Allow and Deny for Codex: when Codex asks to run a command and modularOS is running, the widget shows the full
  command with **Allow** and **Deny**. Codex waits up to 15 seconds for your click, then asks in its own terminal. A
  command too long to show in full gets **Deny** only. A Codex question with options still says "answer in Codex".
  Codex hooks connected before this version show as out of date: choose **Update hooks** and approve them again with
  `/hooks` in Codex.
- Glauka reads Codex sessions too: after a Codex turn ends, the line shows Glauka's topic for it, and a right click
  shows her card for that agent.
- A Glauka draft for a Codex session in a modularOS or Obsidian terminal can be sent with **Send** while that session
  is idle; it counts as sent only when Codex starts a new turn. For Codex in Terminal, iTerm or the Codex app the
  draft asks you to copy and paste it.
- What Glauka knows: right-click an agent's line to see Glauka's card for it (the goal, what is done, what it is
  doing now and what it asks). Glauka builds the card from the new part of the agent's conversation each time it
  ends a turn, masks secrets first, and writes only facts (project, branch, counts) for a private project or when the
  conversation holds a strong secret. Reading agents by itself uses at most half of the hourly model calls and stops
  near the daily budget, so talking to Glauka, drafts and advisors keep their own share.
- Work history: when an agent's session ends, Glauka keeps a short entry (goal, what was done, what was left open)
  in her notes folder under `work/`. **Agent Gallery › Work** lists the entries, opens their notes, resumes a session
  while its file exists, and deletes entries in two steps. Deleting never follows a link: when your notes folder is a
  link to another folder, only the link is removed and that folder stays untouched.
- Ask Glauka about earlier work ("what did we do last week on the phone app", "work history"): she answers from
  the work history, and up to three links under her answer open the entries in **Agent Gallery › Work**. Files you
  name in your message (up to three) are read for the answer: from your projects and her notes at once, from the rest
  of your home folder only after you allow it once on a card. Folders such as `.ssh`, `.aws` and `Library`, and
  files whose names look like a key, password or token, are never read.
- **Settings › Models** picks the model and the effort for talking to Glauka and, separately, for reading agents.
  `calls today` shows the model calls of the day by kind. In a conversation, "use Opus", "think hard" or "back to the
  usual model" change it for that conversation only. This applies when Glauka uses Claude Code.
- A question or a permission request from an agent now shows under the notch at once, also after a short turn and
  for agents you do not follow. Several questions at once show as "1 of 2" with **answer in terminal**.
- The list of agents: a finished short turn no longer pushes a working agent down, two sessions in the same folder get
  names you can tell apart, a session from Terminal shows its folder and time, and a background command no longer
  keeps a line "working": the line is done with "Background command running", and sending a prompt and the finished
  banner work as usual.
- Glauka's conversation: a draft made in the conversation opens under the notch as a quiet card, and Return sends it
  only after you click the card. A new version of a draft no longer takes the keyboard while you type a note. A prompt
  for another agent while a draft is open stays in the conversation with **Copy**, and its draft waits in line.
- One Glauka draft at a time: when a draft for another agent comes while one is under the notch, it waits in line
  (up to five) and comes up as a new card after you send or close the first one; the card shows `+1 waiting`. A draft
  you ask for yourself (⌥V Look, **Draft this with Glauka**) takes the place of the one you see, and that one goes back
  to the front of the line. A waiting draft is dropped when its agent's session ends or the agent starts a new turn.
- The agent card under the notch has a new look: a monospaced typeface, **Allow** and **Deny** side by side, and
  **Allow** only for a command shown in full. For now the card takes mouse clicks only, so it shows no keyboard
  shortcuts.
- The list of agents under the notch has rows of even height: a long line ends with an ellipsis instead of growing,
  and the owl no longer moves when you hover over the list.
- Fixed: drafts on a busy Mac no longer end with "That took too long"; after an error your request stays in the field
  and the field does not take the keyboard.
- Fixed: an advisor's card is no longer cut off at the bottom, and only one figure of the advisor stands by the
  widget.
- Building without the full Xcode on Command Line Tools 27 or newer: the build, the update (also in the background)
  and the installer use an installed macOS 26 SDK, or stop before building and say what to install.
- Usage and error reports: from this version modularOS sends usage and error reports to its authors: which features
  are used, what failed, and version numbers, tied to a random installation ID. It never sends your prompts, your
  code, file names, paths, or the names of your machines and networks. Reports are on unless you turn them off. The
  installer says so before anything is sent; after an update, **What's new** says so once, and nothing is sent before
  you see it. Turn reports off in **Settings › About**, with `--no-telemetry` when installing, or with
  `DO_NOT_TRACK=1` in your shell profile. **Settings › About** also shows the installation ID, which **reset**
  replaces with a new random one. Uninstalling removes the report files. What is sent, every way to turn it off and
  who controls the data: [TELEMETRY.md](TELEMETRY.md).
- **Report a problem…** in the widget menu and in **Settings › About**: describe a problem or an idea, see a preview
  with secrets, e-mail addresses, paths and names masked, change it, and press **send**. Diagnostics (versions, the
  state of the agents service, recent errors, the last lines of the service log with values hidden) go with it only
  while *attach diagnostics* is checked. A report goes only when you press send, also when usage reports are off, and
  gets a number that starts with `MO-`.
- Experimental, hidden and off by default, as before: Multiplayer. Between your own Macs, Glauka can draft a prompt
  for an agent on another of your Macs under the notch, a second list shows that Mac's agents, and a live view follows
  the work with a small stop button; your other Macs show as marks in the band. Between people you trust, one can ask
  the other a question and get an answer typed by hand, and can ask the other person's agent (Claude Code or Codex), which
  runs only after that person allows it on a card. Under **add a Mac** and **add a person** Settings now lists the
  steps for the other side. Turning off requests from people stops any of their requests that are still running.

### Known limitations in this release

- A Google account connected in the Obsidian plugin with your own Google client is not refreshed by the plugin and
  stops working after about an hour.
- If `gh` was signed in before the installer ran (over SSH, or without letting Git use it), background updates can
  be refused, although INSTALL.md says the sign-in is enough.
- After the agents service restarts, Codex sessions that finished in the last 12 hours come back as finished and
  not yet seen, even if you had looked at them.
- When only the shell that Codex started for a command is killed, the widget card can stay up to 15 seconds and
  **Allow** can show as accepted although Codex never gets it. With the widget turned off, Codex still waits up to
  15 seconds before it asks in its terminal.
- Codex installed after modularOS started is seen only after you quit and reopen modularOS.
- Keyboard shortcuts on the agent card under the notch are not available yet; click instead.
- Multiplayer between people is meant for people you trust.
- Phone: no agent start yet.
- An installation updates from the repository it was installed from. To switch it to this one, run
  `bash ~/modularos/start.sh channel set klemensgc/modular-os` once.
- The Codex transcript and sending to a Codex session on the phone are not in this beta.

## 1.0.0-beta.5

- Four built-in advisors (today named The Builder, The Physicist, The Closer and The Strategist), each drawn as a whole animal. On a new
  installation all four are on and wait in the drum by the owl; **Pick your advisors** in Set Up starts as done and
  is where you turn them off or on. After an update your list of advisors that are on and their order stay as they
  were; an unchanged First principles or Leverage gets the new text (the previous text is in
  Versions), files you edited stay as they are, and Subtraction stays as an ordinary advisor you can delete.
- Glauka and the advisors' drawings now ship inside the app, so a new Mac shows the real owl and animals without a
  pet folder of its own. A pet you added yourself under the same name still wins.
- Glauka's card: her conversation and drafts sit on one dark surface, always on her left and without frames
  inside. Under the notch it opens to the left of your list of agents, with Glauka between them; the line to the
  agent is gone, and a row at the top names the agent a draft is for. Look, Thinking and her answers appear on the
  same surface, and the bubble under the widget is gone. When she drafts prompts for several agents, ↑ and ↓ step through them and Return sends only
  the one you see; the others wait for their turn. Tab tells Glauka what to change, ⌘C copies, ⌘D speaks.
- Clicking Glauka now picks who answers (Glauka or an advisor). Hover over her for **Write** and **Speak**, or press
  ⌃⌥G to write without hovering (**Settings › Glauka › Write shortcut**). The setting "Click starts listening" is
  gone.
- The list of agents under the notch has a new form: a title row with "this Mac" and a counter ("5 agents", or
  "3 of 8" when not all fit; click it to see them all), lines in a monospaced typeface, and a workflow's phase as
  text ("phase 2 of 4"). Hovering a line shows **follow** in place of the pin. The view of all agents puts the
  project filters as words in its title row, with **clear finished** and **‹ back** at the bottom. A finished
  agent's dot stays green.
- Experimental, hidden and off by default: Multiplayer between your own Macs. Send a prompt from one of your Macs
  to an agent on another, for example a desktop Mac, over your own Tailscale network. To try it, run
  `defaults write com.receptionos.moduleone experimental.multiplayer -bool true` and quit and reopen modularOS; a
  **Settings › Multiplayer** panel appears. There you turn it on (this creates a key in the keychain of that Mac),
  copy the `tailscale serve` command to run once on each Mac, and add the other Mac by its Tailscale address. Both
  Macs must use the same Tailscale login, and pairing asks you to compare a code of two words and two digits shown
  on both screens. A Mac takes prompts only after you choose **allow prompts** for the other Mac in its own panel
  and turn on **prompts from your Macs** (off by default); from then on those prompts are typed straight into your
  agents' terminals there, without asking again. The Obsidian plugin then shows an **External** tab with the
  agents of your other Macs; **Stop** there says "stop requested" until the other Mac confirms the turn was
  interrupted. Turning Multiplayer off stays off, also after a restart when the keychain could not save the change
  at once. Pairing with another person is not available in the app.
- Installer: when Codex is already on your Mac, Claude Code is optional. The plan leaves it out unless you choose
  it, the setup finishes without it, and the summary says what waits for it (Glauka, notes and advisors). The hooks
  step is now called "Agent hooks" and no longer depends on Claude Code.
- Uninstall: `scripts/odinstaluj.sh` ends with a list of what it leaves on purpose (keychain entries, `tailscale
  serve` on `:8443` and `:443`, Multiplayer pairs on your other Macs, the signing identity), each with the command
  to remove it by hand.
- Updates follow the repository and branch that the installer recorded (by default this repository and `main`).
  `bash ~/modularos/start.sh channel` shows where updates come from, `channel set <owner/name> [<branch>]` changes
  it and `channel reset` goes back. The command only records the choice; nothing is downloaded until the next
  check.
- Fixed: after the agents service restarts, a Codex session that was working or had finished no longer looks idle.
- Fixed: a dictated answer goes to the question that was on screen when you clicked the microphone, even if the
  agent asked something new in the meantime.
- Fixed: a locally built Obsidian plugin no longer overwrites the stored Google client data with empty values when
  you connect or refresh a Google account, which made Gmail and Calendar for Claude Code fail. A local build can
  take the client data from `~/.modular-context/google-oauth-client.env`.
- Set Up › What's new lists this release's changes once after the update.

## 1.0.0-beta.4

- Learn how you work: notes are written together with you in Terminal. **Open in Terminal** starts Claude Code with
  the `modularos-notes` skill in your notes folder; it asks how you work and writes a note only after you say yes.
  The Set Up window no longer builds notes automatically (Agent Gallery still can, as a secondary action).
- Glauka's draft card opens as an extension next to the list of agents under the notch, with a line straight to the
  agent it proposes. The field by the owl shows who answers (Glauka or an advisor): pick from the pill, or step
  with ⌥↑ and ⌥↓. Glauka's windows now show up in screenshots and screen sharing; **Settings › Glauka › Hide Glauka
  from screenshots and screen sharing** hides them again.
- Phone page (experimental, off by default): swipe an agent to **Hide** it or **Close** its session, with **Undo**
  for 5 seconds; **Close all done** clears finished agents; long answers fold behind **Show more**; the screen no
  longer rebuilds under your finger while an agent works; the side drawer no longer slides in again on every
  refresh; the page shows Glauka from the same sheet the app uses.
- Remote access: **Detect** finds the Tailscale address when the app runs from Applications, and the `tailscale
  serve` line uses the full path when the `tailscale` command is not on your PATH.
- Updates no longer hang or fail on unit tests: a build on your Mac runs the smoke tests only (the full unit test
  suite runs with `scripts/zbuduj.sh --testy`), the build step stops after 10 minutes without output or 30 minutes
  in total, clicking **Update modularOS…** takes over a background preparation instead of saying another update is
  running, and the app quits within seconds when the updater asks it to.
- Set Up › What's new lists this release's changes once after the update.
- Experimental, off by default and without any interface in this version: Multiplayer in the agents service
  (requests between people and between your own Macs over Tailscale) and the matching External tab in the
  Obsidian plugin.

## 1.0.0-beta.3

- Glauka, the owl on your desktop: type, talk or use Look (⌥V); she drafts the prompt and proposes the agent, and
  nothing is sent until you click.
- Agent Gallery: up to five advisors (three built in: First principles, Leverage, Subtraction), each with a first
  prompt and files you choose.
- Learning from your prompts, off by default, with two separate consents: reading them on your Mac, and writing
  notes with a model. After the first one, Glauka's drafts include your latest 50 prompts; you can set that to 0.
- One Set Up window in the menu bar (**Set Up…**): Connect your agents first, every other step can be skipped.
- Updates prepared in the background, with **Restart to update** and **Go Back…** to the previous version.
- Experimental, off by default: the phone page over your own Tailscale network, and secrets on a timer
  (`mo run NAME -- command`). Each consent lasts a chosen time, 8 h and 24 h ask for Touch ID, and secrets can be
  imported from 1Password and Bitwarden exports.
- The installer, the update script and their help text are in English; the default language is English.
- TESTING.md, a pull request template and an updated bug report template.
