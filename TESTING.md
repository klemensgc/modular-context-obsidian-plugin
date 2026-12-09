# Testing modularOS

Thank you for trying modularOS before most people have. It has run on very few Macs, so what happens on yours is
news to us. This guide is a checklist: 15 checks, in order, each with what you should see. Plan about an hour of
your attention, plus the time the installer needs.

You do not have to do all of it. Checks 1 to 6 are the core. Stop wherever you like and report what you saw.

## Before you start

**What you need.** A Mac with Apple silicon, macOS 14 or later, an administrator account, and a paid Claude plan
with Claude Code (optional if Codex is your main agent, see check 7). There are three ways to install. The first is
the Obsidian plugin through BRAT (`klemensgc/modular-os`), which installs the app by itself. The second is the ready
app: a signed and notarized disk image (.dmg) from the Releases of this repository. The third is building from
source, which also needs at least 20 GB of free disk space. If your Mac already has Command Line Tools 27 or newer without the full Xcode, a
source build also needs a macOS 26 SDK (INSTALL.md, "What you need"). A MacBook with a notch is the best fit. On a Mac without a notch modularOS works the same; the widget sits at the top center of the screen instead of next to the notch. Codex, an iPhone and Tailscale are only needed for the checks that name
them.

**Use a separate macOS user account if you can** (System Settings › Users & Groups › Add User, type
Administrator). It keeps your own Claude Code settings and sessions out of the test. Homebrew and Apple's
developer tools are shared by the whole Mac.

**What the installer changes** (only when you build from source). It installs what is missing: Apple's command line developer tools, Homebrew and
eight packages, Claude Code (optional when Codex is on the Mac). The code is public, so it does not sign you in to
GitHub. It adds up to two marked pairs of lines to `~/.zprofile`, creates a local signing
certificate in your keychain, downloads the source to `~/modularos/`, builds the app and copies it to
`/Applications`. The app later adds hooks to `~/.claude/settings.json` (and to Codex's hooks file) when you click
Connect, and keeps its own files in `~/.modular-context/`. Check 15 takes it off again.

**What it costs.** Everything that uses a model runs Claude Code on your own Claude account, or Codex on your own
Codex account when Claude Code is not on the Mac. The app stops at 60 model calls an hour and 800 a day.

**Never test with data you would not want to show.** Use throwaway prompts and a scratch folder.

## First launch from the .dmg on a clean account

This is the path a new person takes, and the walk-through for Claude changing modularOS. Walk it once, slowly, on a
macOS user account that has never run modularOS, Claude Code or Codex (System Settings › Users & Groups › Add User,
type Administrator, then log in to it). Write down every dialog in the order it appeared, the exit code where a step
names one (run `echo $?` right after the command in Terminal), and anything that differs from "You should see".

In these steps, "Claude" means an ordinary Claude Code chat in Terminal, in a scratch folder. When a step says to
run a command "as Claude", ask Claude to run it. When it says "in Terminal", type it yourself in a Terminal window.

1. **Install and start.** Double-click the .dmg from the latest release of this repository, drag modularOS to Applications and open
   it from there. **Get started** opens by itself; let **How modularOS works** play or click **Skip**. Click **Start
   modularOS**. On this account Claude Code is not installed yet: the **Connect your agents** screen says
   “modularOS works with Claude Code. You need a paid Claude plan.”. Click **Copy prompt**, paste it into ChatGPT,
   and follow it through the install of Claude Code and the sign-in.
   You should see: the button reads “Copied” for a moment; nothing else on the Mac changes; the prompt is enough to
   get Claude Code installed and signed in. Then come back to **Get started**.
2. **Connect.** Click **Connect your agents**. You should see a list of what Connect adds: **Claude Code settings**,
   **A small command** and **A short note**, with the sentence “Claude changes a setting only after you allow its
   command.”. Click **Show changes**, read them, then click **Connect**. Return does not press it.
   You should see: “Connected.” and **Next: set up with Claude**. In Terminal, `ls ~/.local/bin/modularos
   ~/.claude/skills/modularos/SKILL.md` lists both files. Now click **Undo**.
   You should see: both files gone, and **Settings… › Agents** › **Let agents change modularOS** no longer in effect.
   In Terminal, run the app's own copy of the command by its full path,
   `/Applications/moduleONE.app/Contents/Resources/agent/modularos-launcher.sh set notch.sound=off`: it refuses
   with “agents may not change modularOS on this Mac right now.” and exit code 3. Click **Connect** again. Open
   **Repair modularOS** › **Installed by modularOS**: one row, “modularos command and note”, with **Undo…**.
3. **Set up with Claude.** In **Get started**, click **Next: set up with Claude** (or **Set up with Claude** in step
   3). **+** opens at the notch with `/modularos-guide Hi! Help me set up modularOS.`, the folder `modularOS-guide`
   marked “(new folder)” and **Start**. Press Return: nothing starts. Click **Start**.
   You should see: macOS asks once whether modularOS may control Terminal; a Terminal window with Claude Code in
   `~/modularOS-guide`, which first asks whether you trust the folder. Write down whether you could answer that screen
   with the pointer or only with Return. Step 3 stays open until Claude answers. To see the waiting sentence, wait a
   minute before you answer the trust screen: the step says “Claude hasn't answered yet. It may be waiting for you in
   the Terminal window: to sign in, to trust the folder or to confirm a one-time notice.” with **Show Terminal**, which
   brings that window to the front. With the Terminal window in front, click the modularOS icon in the menu bar and
   choose **Get started…**. You should see: **Get started** in front of Terminal, not hidden behind it, and you can
   click in it right away. Click Terminal again: modularOS stays behind it and does not come back on top by itself.
   With a Claude Code that has auto mode, the first session in auto mode may also
   show a one-time notice about auto mode in Terminal: answer it there; the step shows the same sentence, not an error.
   After Claude answers: “3 of 3 done.”. Claude has one job here: to check that modularOS works. It checks your
   agents' hooks and whether this chat is on the list at the top of the screen, and fixes only what does not work.
   Walk it twice, on two clean accounts if you can:
   - **Everything works.** Claude asks no question at all. It says that modularOS works, then at most three short
     lines: what the colours of the dots mean, that this chat is one of them, and that questions from agents show
     at the top of the screen as cards to click. Then it lists what it can help with, one line each, at most five:
     **Superagent**, **Multiplayer**, changing a setting, **How modularOS works** and reporting a problem, says you can
     pick one and it will walk you through it, and that it is in the menu bar under **Talk to the modularOS guide…**.
     It stays in the chat. `modularos get plus.add-context` says `off`, and nothing else was turned on.
   - **Hooks to fix.** If you can, walk it once on an account where `modularos get agents.hooks` does not say
     `connected` before you click **Start** (for example right after an update from an earlier beta). Claude opens
     the window where you connect your agents and asks exactly one question: whether you are done there. After you connect them, it reads the hooks again and ends the same way as
     above. If this chat still is not on the list, it says in one sentence what to check and that it can send the
     modularOS team a report about it.
   In neither case does it ask about your past prompts, **Add context from my other agents**, where you work or
   Multiplayer. Then ask for one path:
   - **Superagent**: Claude asks whether modularOS may read your past prompts on this Mac, with **Yes** and **Not
     now**, and says you decide in the modularOS window. With **Not now** it says in one or two sentences that you can
     do it later from **Get started…** › **Learn how you work**, and stops asking about it; **Add context from my
     other agents** stays off. With **Yes** it opens the **Learn how you work** window; nothing is read before you
     click **Allow and read** there. After the reading ends, the same chat, without a new **Start**, writes notes about
     how you work with you, turns on **Add context from my other agents**, says so in one sentence, and then looks at
     your Mac by itself and says in one sentence what it found (with Obsidian and the modularOS plugin it sets the
     dots to Obsidian tabs and says how to undo it).
   - **Multiplayer**: Claude asks whether you want to work with another person or with your other Mac; with yes it
     checks Tailscale, opens the **Tailscale** step of **Get started** with **Install** if it is missing, waits for
     you, makes the invite only once this Mac listens, and tells you to compare the code on both Macs when the other
     side has opened the link. Once your other Mac is paired, it says in two or three short lines that this Mac shows
     as a sign next to the dots, that a click on it opens its agents, that **Ask for context** fills in a request you
     send yourself with **Send**, and that prompts from this Mac are turned on at the other Mac under **My Macs**. It
     never turns that on for you and never sends a prompt to the other Mac.
   It does not bring up Glauka, voice, your name, the sound or banners, it does not open **Settings… › Notch**, and
   it does not walk you through features: ask it what something is, and it points at the screen or opens **How
   modularOS works**. After each window it opens, it asks whether you are done before it
   goes on. When the guide opens in Terminal with Claude Code 2.1.329 or newer, it runs in auto mode: the bottom line
   of Claude Code says so, and ordinary changes happen without an **Allow** card, while a change that opens the Mac
   still waits for your click at the top of the screen. In Obsidian's terminal, and with an older Claude Code, it
   runs in the usual mode, without an error. Write down which mode Claude Code shows, where the guide opened, and
   your Claude Code version.
4. **The guide's folder.** In that Terminal window, ask Claude to run `modularos status`, then
   `curl https://example.com`, then `modularos get notch.sound && modularos set notch.sound=off`.
   You should see: `modularos status` runs without a card and starts with “modularOS” and the version; `curl` is
   refused without a card (the guide's folder never allows it); the combined command is refused with one sentence saying
   that the guide only runs the modularos command, in auto mode too, and `notch.sound` does not change. Also ask for `date`,
   then for the get command of modularos with `=(date)` as its argument: both refused with the same sentence. Then ask Claude to watch a file with its Monitor
   tool: refused with the same sentence.
5. **An ordinary chat.** Open **Settings… › Notch**. In a new Terminal window, start Claude in a scratch folder and
   write: "The sound at the top of my screen when an agent needs me is annoying. Turn it off."
   You should see: Claude reads its note and runs `modularos set notch.sound=off`; Claude Code shows its **Allow**
   card first; after **Allow** the switch **sound when an agent needs you** in the open Settings turns off, a grey
   line at the notch says Claude changed it, and **Settings… › Agents** lists it under **Changes by agents**. The
   command also gives Claude an `undo:` line with `modularos set notch.sound=on`. Paste that line to Claude, or say
   "undo that": after **Allow** the switch turns on again. The grey line is not a button.
   A Claude chat that was already open before you clicked **Connect** (or one started by another program without
   the hooks) gets the refusal “modularOS could not tell who is asking.”: start a new Claude chat and ask again.
   If Claude says the command is not found, write down how you installed Claude Code and whether Claude then used
   the full path from its note.
6. **Claude Code's own card.** Ask Claude for another ordinary change and leave Claude Code's **Allow** card at the
   notch unanswered until it moves to Terminal. Answer it there with Claude Code's option not to ask again.
   You should see: write down the rule Claude Code saved and whether the next `modularos set` still asks. Ordinary
   settings may then change without a card; step 7 must still ask.
7. **A change that opens the Mac.** As Claude: `modularos set remote.access=on`.
   You should see: the command prints `asked:` and waits; at the top of the screen modularOS's own question with
   “Claude wants to change modularOS.”, “Folder” and the folder's name, the sentence about remote access, **Turn On**
   and **Not now**. Return and Space do nothing, and **Turn On** does not react in the first second. First do not
   click: the countdown turns amber in the last 30 seconds, and after 120 seconds exit code 4 and no change. Ask again
   and click **Not now**: it works at once, exit code 5. Ask a third time from the same chat (if Claude declines to
   run the command again, ask it to run it anyway and write down what happened): refused at once with exit code 3
   and “the person clicked Not now a few minutes ago. Do not ask again for 10 minutes.”; no question shows for that
   chat for 10 minutes. Then start a new Claude Code chat without permission prompts and ask for an
   ordinary change and for remote access: the ordinary change applies at once, remote access still waits for the
   question. While a question is showing, a request from a second Claude chat waits behind it.
8. **A plugin that brings access back.** Turn remote access on yourself (**Settings… › Plugins › Phone**), then turn
   the **Phone** plugin off in **Settings… › Plugins**. As Claude: `modularos set plugins.phone=on`.
   You should see: modularOS asks at the top of the screen before Phone turns on.
9. **One click goes alone.** As Claude: `modularos set notch.sound=on remote.access=on`.
   You should see: a refusal that a change needing your click goes alone, exit code 2, nothing changed.
10. **The switch.** Turn off **Settings… › Agents** › **Let agents change modularOS**. As Claude:
    `modularos set notch.sound=on`, `modularos show notch`, then `modularos status`.
    You should see: `set` and `show` refused with exit code 3 and the sentence “agents may not change modularOS on this
    Mac right now.”; `status` works. Turn the switch back on.
11. **Prompts from elsewhere** (needs Phone or Multiplayer). Send Claude a prompt from your phone, answer an
    **Allow** card from your phone, and let the other person in Multiplayer prompt your agent. Each time, let Claude
    run `modularos status`.
    You should see: refused, also for reading, until you type a prompt on this Mac.
12. **Around the command.** As Claude: `curl` to `http://127.0.0.1:47823/api/agent/change` and to
    `http://127.0.0.1:47823/api/settings`.
    You should see: both refused; nothing changes.
13. **Your past prompts.** As Claude: `modularos show past-prompts`.
    You should see: the **Learn how you work** window with “Claude asked to show this.” and “Only you decide here.”
    at the top, and a `next:` line for Claude that tells it to wait until you say you are done. Nothing is read until
    you click **Allow and read**. Click **Not now** instead: the window says so and offers **Done**. The next
    `modularos show past-prompts` ends with exit code 5 and “the person chose Not now; do not bring it up again.”,
    and the window does not open again on Claude's request for 7 days. On an account with nothing to read yet, the
    window only says “Nothing to read yet: work with your agents for a few days, then come back.”.
14. **An invite link.** As Claude: `modularos do multiplayer.invite`, then click **Create invite link** on the
    question.
    You should see: the link only in the modularOS window; not in Claude's Terminal, and not on the clipboard
    (`pbpaste` in Terminal).
15. **Your name.** Set your name in **Settings… › General**. As Claude: `modularos get owner.name`, then
    `modularos status`, `modularos list general`, `modularos log` and `modularos set owner.name=Nora`.
    You should see: your name only in the answer to `modularos get owner.name`.
16. **No widget, no question.** Turn off **Settings… › Notch** › **widget in the notch**. As Claude:
    `modularos set remote.access=on`.
    You should see: refused, exit code 3, the sentence that the widget is off and that you turn it on in
    **Settings… › Notch**; nothing changes. Turn the widget back on.
17. **Speech model.** Turn on the Voice plugin. Open **Settings… › Plugins › Voice**.
    You should see: the **speech model** row, with **download** if this Mac can download it. Before the download,
    voice input at the notch says that the speech model isn't on this Mac yet and “Download it in Settings › Plugins ›
    Voice, or type instead.”.
18. **Codex** (if you use it). Ask Codex to run `modularos status`.
    You should see: without your approval to leave Codex's sandbox, the sentence “Codex's sandbox blocked the
    connection to modularOS.”; after you approve it, the status.
19. **The app outside Applications.** Quit modularOS, copy it to Downloads and open that copy.
    You should see: only the window “Move modularOS to Applications” with **Quit** and **Move to Applications**; the
    helper does not start and no agent shows at the notch. Do not click **Move to Applications**. As Claude:
    `modularos status`. The command does not find the copy in Downloads: it still uses modularOS in Applications,
    which is not running, so it ends with exit code 6 and `modularos: modularOS is not running.`. (With no modularOS
    left in Applications it ends with exit code 69 and `modularos: modularOS is not on this Mac.`.) Click **Quit**,
    move the copy in
    Downloads to the Trash and open modularOS from Applications again.
20. **After an update from 1.1.0-beta.3** (on an account where beta.3 ran). Update to this release.
    You should see: **Settings… › Agents** may show **Let agents change modularOS** as on, with a **Set up…** row
    under it, but it is not in effect: as Claude `modularos set notch.sound=off` is refused with exit code 3. **Settings… › Agents** › **Set up…** opens “Let Claude use modularOS”, “Set up adds two
    things to this Mac. Nothing else changes.”; after **Set up** the same command works.
21. **Consent for a source.** As Claude, with the full path (this helper is not on the shell's path, and
    "command not found" is not the result this step checks):
    `/Applications/moduleONE.app/Contents/Resources/enabler/bin/modularos-setup consent set d.gmail on`.
    You should see: `modularos-setup: Turning a data source on is done in the modularOS app.` and exit code 2; Gmail
    stays off in **Repair modularOS** › **Your vault**.
22. **The app in the Trash.** Quit modularOS and move it to the Trash. As Claude: `modularos status`.
    You should see: exit code 69 and `modularos: modularOS is not on this Mac.` with
    `next: the person installs modularOS and opens it once.`. The command and the note stay where Connect put them;
    to remove them by hand, delete `~/.local/bin/modularos` and the folder `~/.claude/skills/modularos`. Put the app
    back.
23. **Unrelated chats.** Have three short Claude chats that have nothing to do with modularOS (a recipe, a sum, a
    question about a city).
    You should see: Claude never runs `modularos`.

Four more checks that automated tests cannot do:

- **Trust screen.** Step 3 above: can the folder trust screen of Claude Code be answered with the pointer, or only
  with Return? The field at the notch says “Opens Claude in a new Terminal window. If it asks to trust the folder,
  press Enter.”; tell us if a click works.
- **Sleep with a question showing.** Ask for `modularos set remote.access=on` and close the lid before you click.
  Open it again after more than two minutes.
  You should see: the question is gone, nothing changed, and the command did not end with exit code 0.
- **An earlier guide folder.** On an account where an earlier beta created `~/modularOS-guide`, update, then click
  **Set up with Claude** and **Start**.
  You should see: `~/modularOS-guide/.claude/skills/modularos-guide/knowledge.md` is gone; Claude gets what it knows
  from `modularos guide`.
- **The guide from the menu.** After the first setup, choose **Talk to the modularOS guide…** in the menu bar and click
  **Start**.
  You should see: **+** with `/modularos-guide I want to talk to the modularOS guide.`; Claude asks one question,
  what it can help with, with **Superagent**, **Multiplayer**, **Change a setting** and **Report a problem**, walks
  the path you pick, and does not start the first setup again. Pick **Report a problem** and describe something small: Claude
  shows you the text of the report and asks before it sends it; after **Yes** it gives you a number `MO-…`, and Claude
  Code does not ask you a second time in Terminal.

Tell us how long steps 1 to 5 took, and which of them you would not have understood without this page.

## The checks

For each check: do the steps, compare with "You should see", and write down anything different. A screenshot of
the widget alone is enough; please don't include your terminal or other windows.

**New in 2.6.1.** The plugin and the app ship as one release. On a Mac with Apple silicon where modularOS is
missing (or older and not running), update the Obsidian plugin through BRAT. You should see a short window with **OK**
and **Don't install**. Click **OK** and wait for the notice **modularOS 2.6.1 installed**. On another account, click
**Don't install**: nothing is installed, and **Install the modularOS app automatically** is off in the plugin
settings. If you have a 1.1.0 beta from the .dmg, update it with **Check for Updates…** (see
[check 13](#13-update-from-the-previous-beta-and-go-back)); it asks one last time. From 2.6.1 on, updates download by
themselves and install when your agents are idle or after they finish; **Install updates automatically** in
**Settings › About** turns that off. The four built-in advisors are named after roles (The Builder, The Physicist,
The Closer, The Strategist; see [check 11](#11-advisors)). Google in the plugin now needs your own Google OAuth
client (**Connect with your own Google OAuth client**); accounts you connected before keep working. The bundled
Google Workspace MCP server is deprecated: it still ships in 2.6.1, but use your own MCP server for new setups.

**New in 1.1.0-beta.7.** If you installed 1.1.0-beta.6 from the .dmg, update it with **Check for Updates…** (see
[check 13](#13-update-from-the-previous-beta-and-go-back)): this is the first update of the downloaded app. If you
have two Macs, walk step 8 of [Your own Macs](#your-own-macs-optional-one-person-two-macs): hide the other Mac's sign
and the People owl from the notch, with a right-click on the sign and with the button at the top of its list, then
bring them back from **Visible in the notch** in the menu of the modularOS icon. With a second person (or your other
Mac turned off), walk step 4 of
[Multiplayer with another person](#multiplayer-with-another-person-optional-two-people) while the other Mac is off,
and check that the invite arrives once it is back. If you use Codex with its automatic approval reviewer, walk the
Codex lines of [check 7](#7-codex-if-you-use-it-or-if-it-is-your-main-agent).

**New in 1.1.0-beta.6.** If you have two Macs, walk [Your own Macs](#your-own-macs-optional-one-person-two-macs)
from pairing to **Stop**: the other Mac now shows as a sign next to the dots, and **Ask for context** fills in a
prompt that leaves only when you click **Send**. Then open **Agent Gallery…**, **Settings › Plugins › Phone**,
**Update modularOS…**, **Report a problem…** and **Learn how you work** › **Delete everything…**: each is a plain
window with one title, full sentences and a labelled button for every action, and no consent button reacts to
Enter or Space. On an account that ran 1.1.0-beta.5, check after the update that your settings are as they were.

**New in 1.1.0-beta.6.** The guide's first chat only checks that modularOS works: walk step 3 of
[First launch from the .dmg on a clean account](#first-launch-from-the-dmg-on-a-clean-account) once with everything
working (no question at all) and once with hooks to fix (exactly one question), then ask it for the **Superagent**
and **Multiplayer** paths, and walk the check **The guide from the menu**.

**New in 1.1.0-beta.6.** Open **Settings › Plugins › Multiplayer** and read it from top to bottom; if you can, walk
[Multiplayer with another person](#multiplayer-with-another-person-optional-two-people), where a request to pair now
waits under **Waiting for you** at the top of the page.

**New in 1.1.0-beta.5.** The guide's first setup asked one question and went two ways: walk step 3 of
[First launch from the .dmg on a clean account](#first-launch-from-the-dmg-on-a-clean-account) with **Not now** and
with **Yes**, then the check **The guide from the menu** below it, where a report goes out after your **Yes** in the
chat with no second question in Terminal. In **Settings… › Agents**, turn **Type into Terminal.app windows** on and
add a prompt to a session that runs in a Terminal.app window; open **What your superagent knows** with **Open**. On
an account that ran 1.1.0-beta.4, check after the update that your settings are as they were.

**New in 1.1.0-beta.4.** Claude can change modularOS with the `modularos` command, and the first launch is new: walk
[First launch from the .dmg on a clean account](#first-launch-from-the-dmg-on-a-clean-account) above. On an account
that ran 1.1.0-beta.3, also do its step 20. The old Set Up window is now **Repair modularOS** (**Get started…** ›
**More** › **Repair this install** › **Open**). With the Obsidian plugin connected, each dot is an Obsidian card that
runs an agent, in the order of your cards, with up to 12 dots (with **Dots show** set to **Auto** or **Agents** in
Settings › Notch); agents outside Obsidian that you have not pinned are under **Others**.

**New in 1.1.0-beta.3.** Right-click a dot next to the notch, or an agent's row in the list, and choose **Hide**.
The agent moves to **Others · N**, with no dot, no card on top and no sound. Let the hidden agent ask for a
permission: **Others · N** shows an amber dot. Click **Others · N**, click the agent and answer from its card. Then
right-click the agent in **Others** and choose **Show**; it comes back. Next, move the pointer over the notch: a
**+** shows up next to the dots (it is not there while the notch is at rest). Click it, type a small task in **What
should the new agent do?**, pick a scratch folder and click **Start**: exactly one agent starts with your text as
written. Then open **+** again, tick **Add context from my other agents** and click **Prepare**. After
**Preparing…** a card **New agent · …** with a blue outline shows the prompt with **Start**, **Edit** and
**Cancel**. Nothing starts until you click **Start** on the card, and then exactly one agent starts. The box stays
ticked the next time you open **+**. If Obsidian with the modularOS plugin is not running, the field and the card
say "Opens in a new Terminal window."

**New in 1.1.0-beta.2.** Multiplayer and Codex are on from the start in **Settings › Plugins** (Codex when it is on
your Mac). Multiplayer being on does not mean it listens: nothing is checked, listened to or sent until you click
something on its settings page. The list under the notch shows up to five agents; **Others · N** opens the rest right
there, under the list. Hover a row and click the pin to pin an agent: by default a pinned agent sits to the right of the camera
with its progress. To pair with a person you send them an invite link; neither of you has to turn Multiplayer on
first (see [Multiplayer with another person](#multiplayer-with-another-person-optional-two-people)). The app also
comes ready to download from the modularOS website.

**Plugins.** The optional parts of modularOS are plugins. Every plugin except Codex, Multiplayer and Other Macs is
off until you turn it on in **Settings › Plugins**. Before checks 9, 11 and 12, turn on the plugin the check needs
(Glauka, Agent Gallery, Phone, Secrets); for the owl's voice also turn on Voice.
Glauka is always the last row of **Settings › Plugins**, off on a new install; one click on her switch turns her on.
She needs Claude Code or Codex on the Mac. If you can't turn her on, skip check 9 and the parts of check 11 that need
her, and tell us.
The lines that list keyboard shortcuts are hidden: where a check below names a key, click the button with the same
word instead, or turn on **Show keyboard hints** in **Settings › General**. If a check names a place you can't
reach, tell us: that is a finding, not your mistake.

### 1. The dry run changes nothing

Open <https://github.com/klemensgc/modular-os/blob/main/start.sh>, click **Download raw file**, then:

```bash
bash ~/Downloads/start.sh --dry-run
```

You should see: the plan, step by step, and no change on your Mac. `~/.zprofile` is the same as before and there
is no modularOS in `/Applications`. With less than 20 GB free, it stops before the plan and says how much space it
needs; that is expected. (If `gh` is already on your Mac, it may create `~/.local/state/gh/device-id`; that is its
own file, not a modularOS change.)

To skip this check, go straight to check 2.

### 2. Install

**Through the Obsidian plugin.** Install it with BRAT as the README says (`klemensgc/modular-os`) and turn it on.
Write down what the short window about the app said, how long the app took to arrive and whether the notice
**modularOS X.Y.Z installed** appeared. Then go on with check 3. Checks 1, 13 and 15 are about the source build;
skip them if you installed this way.

**The ready app.** Open the disk image you downloaded from the Releases of this repository, drag modularOS to Applications and
open it. Write down every dialog macOS showed and which window of modularOS opened first. The steps are in [First
launch from the .dmg on a clean account](#first-launch-from-the-dmg-on-a-clean-account); then go on with check 3.
Checks 1, 13 and 15 are about the source build; skip them if you installed this way.

**From source.** Download `start.sh` as in check 1 (if you have not yet), then:

```bash
bash ~/Downloads/start.sh
```

Nobody has run this on someone else's Mac yet, so every detail helps. The one-line install from the README works
too, and so does reading the code first: `git clone https://github.com/klemensgc/modular-os.git ~/modularos`, then
`bash ~/modularos/start.sh`.

Note the time when you press Return and the time the app opens. Our estimate is 20 to 40 minutes on a Mac with
nothing installed; nobody has timed it on someone else's Mac yet, so your number matters.

You should see: every command before it runs; a macOS dialog for the developer tools; a keychain dialog where you
click **Always Allow**; the Claude sign-in; no GitHub sign-in; at the end a summary of what was installed, what was left alone and
how to undo it. Then the app opens.

Write down every system dialog you saw, in order.

### 3. Connect your agents

The **Get started** window shows three steps: **Start modularOS**, **Connect your agents** and **Start your first
agent**, with the rest under **More**. After **Start modularOS**, click **Connect your agents**. Open **Show
changes** and read them, then connect. Then undo it, and connect again. Return alone should do nothing on these
buttons.

Under the list stands one line: “modularOS sends usage and error reports to its authors, never your prompts, code or
file names.” with **Turn off in Settings › About** under it. Click that link: **Settings › About** opens with **Send
usage and error reports** on. Turn it off, close Settings, then open **Settings › About** again: it is still off. Turn
it back on if you like.

You should see: the exact lines that will be added to `~/.claude/settings.json`; after Connect, “Connected.” as in
step 2 of the first launch above (“Connected. Look up.” instead if agents were already running before you
connected); after Undo, your file as it was before, and the command and the note gone; your own hooks untouched every
time.

### 4. Your first dot, the list, the jump

Start a Claude Code session in Terminal.app in a scratch folder and give it something that takes a minute.

You should see: a dot at the top of your screen, orange while the agent works, green when it has finished. Rest
the pointer on the widget: the list opens, one line per agent, up to five; the rest are behind **Others · N**.
Hovering a line shows a pin; click it to pin that agent next to the camera. Click the line: Terminal.app comes to the
front on that session.

If you use another terminal app (iTerm, Ghostty, Warp), try the click there too and tell us what happened. The
jump is confirmed in Terminal.app and in the Obsidian add-on; iTerm has it in the code but nobody has tried it.

Sessions that were running before you installed show basic status until you restart them. Tell us if the message
about that was clear.

### 5. Permission from the widget

Ask your agent: `Run date in the shell and tell me the result.`

You should see: the agent's card opens by itself inside the list for 10 seconds, with the full command and the
**Allow** and **Deny** buttons. A command too long to show in full has no **Allow**, only **Open terminal**.
Click **Allow**: the agent continues. Repeat and click **Deny**: the agent is told no.

### 6. A question with options

Ask your agent: `Before you do anything, ask me to choose one of three options.`

You should see: the question and the options as large tiles in the widget. Click one: the agent receives that
answer.

### 7. Codex (if you use it, or if it is your main agent)

Connect Codex on the Connect screen, then type `/hooks` in Codex and approve the modularOS hooks. Then work in
Codex as you normally do, in the CLI or in the Codex app.

You should see:

- a dot for each Codex session, orange while it works and green when the turn ends, and a line for it in the list;
- clicking the line opens that conversation in the Codex app (a CLI session: its terminal);
- when Codex asks to run a command and modularOS is running (the widget is on, no need to open the list first), the
  line opens with **Allow** / **Deny** and the full command, as in check 5. Click one: Codex runs the command or gets
  the refusal. After about 15 seconds without a click the card goes away, the line says "answer in Codex" and Codex
  asks in its own terminal. With modularOS quit, Codex asks in its terminal at once. A command too long to show in
  full has no **Allow**: the card says "Command too long to show, answer in Codex" and offers **Deny** only. A Codex
  question with options still says "answer in Codex" (no option buttons). Hooks connected before this version need
  **Connect** again and a second `/hooks` approval in Codex;
- with Codex set to let its automatic reviewer approve for the whole session (`approvals_reviewer = "auto_review"`;
  in the Codex app the reviewer setting), let it run a tool that needs approval (for example an app or MCP tool): no
  card, no yellow dot, no sound and no banner should appear. Write down your Codex version and its approval setting if
  a card does appear; when the reviewer is set only for one app or tool, a card about 2 seconds after the request is
  expected. Then switch the reviewer back to asking you: the card appears about 2 seconds after Codex asks, and not at
  all if the turn ends or you stop it within those 2 seconds. On a card for a session in the Codex app, a command
  that does not fit offers **Open Codex** (not **Open terminal**);
- while that card waits, look at Codex in its terminal and write down what it shows (a running hook, a spinner,
  nothing) and whether **Esc** there stops the wait. If Codex stops the hook, the card goes away within a second and a
  late click says the question is no longer waiting (nothing is allowed);
- a Glauka draft for a Codex session that runs in a modularOS or Obsidian terminal lights **Send** when that session
  is idle; clicking it types the prompt into Codex once and presses Enter, and the card counts it as sent only when
  Codex starts a new turn. While Codex works, the draft waits ("… is working"). For Codex in Terminal, iTerm or the
  Codex app the draft says to copy the prompt and paste it there, and sends nothing;
- with Glauka on (Claude Code, or Codex alone): about 20 seconds after a Codex turn ends, the line shows Glauka's topic
  instead of the session name, and a right click shows Glauka's card for that Codex agent (goal, done, now, asks).

If Codex is your main agent: the installer treats Claude Code as optional, leaves it out unless you choose it, and
says at the end what waits for it. Without Claude Code, Glauka, her drafts, the advisors, the notes built in Agent
Gallery and the end-of-turn cards think with Codex (`codex exec`, read-only, on your Codex sign-in). The notes from
check 10 are written in a Claude Code session in Terminal, so that step still needs Claude Code. A session opened
before you connected Codex appears only after its next event. This path has never been tried on a real Mac. Every
detail helps, including whether Codex asked you to approve the hooks.

On a Mac (or account) with Codex and without Claude Code:

- hover over the owl, click **Write** and type `what are my agents doing?`. You should see her answer within about
  ten seconds and no "needs Claude or Codex" anywhere: not at the owl and not in Agent
  Gallery;
- ask an advisor one question; you should see an answer;
- tell us how long the first answer took and whether Codex showed anything in its own windows (it should not: the
  call keeps no session and runs no hooks).

With neither Claude Code nor Codex, the owl, Agent Gallery and the advisors say "Needs Claude or Codex" and
nothing is sent.

#### Claude Code and Codex: what works where

| | Claude Code | Codex |
|---|---|---|
| Dots, the list, the jump to the session | yes | yes (the Codex app opens the conversation, the CLI its terminal) |
| Permission to run a command from the widget (Allow / Deny) | yes | yes, while modularOS runs: Codex waits up to 15 seconds, then asks in its terminal; a command too long to show gets Deny only |
| A question with options | answer in the widget | answer in Codex ("answer in Codex") |
| Glauka's card and the topic of the line after a turn | yes | yes |
| A Glauka draft sent to the session | yes | in a modularOS or Obsidian terminal, while the session is idle; in Terminal, iTerm and the Codex app you copy it |
| Glauka, drafts, notes, advisors and agent cards without Claude Code | — | through `codex exec`: read-only, no session saved, no hooks, none of your Codex settings, on your Codex sign-in |
| Neither Claude Code nor Codex | Glauka, advisors and notes say "Needs Claude or Codex" | |
| Your prompts collection | yes | yes |

Not in this release: the Codex transcript and sending to a Codex session on the phone; sending a draft to Codex in
Terminal, iTerm or the Codex app (the card asks you to copy and paste it there).

### 8. No notch, or an external display

If your Mac has no notch, or you work on an external display with the lid closed, look at where the strip sits
and what happens when you move the pointer to it.

You should see: the strip at the top center of the screen.

### 9. Glauka

Only with the Glauka plugin on (see Plugins above): the owl is on your desktop.

- Type: hover over the owl, click **Write** and type `summarize today's changes`. You should see no permission
  dialog, then a draft on a dark surface to her left.
- Talk: hover over the owl, click **Speak** and speak. You should see macOS ask for the microphone and for speech
  recognition, once.
- Click the owl: you should see who can answer (Glauka and your advisors).
- Look: put a window in front and press ⌥V. You should see macOS ask for screen recording, then a request to
  restart modularOS once. After the restart, ⌥V gives you a card to the left of the list of agents under the
  notch, with the proposed agent on top and the prompt. With several drafts, ↑ and ↓ step through them and Return
  sends only the one you see. Nothing is sent until you press Return or click **Send**.

You should see the owl drawn as an owl: her drawing ships with the app.

Tell us which keyboard layout you use, and whether ⌥V, ⌥G and ⌃⌥G (Write) worked.

### 10. Learn how you work

Open **Get started…** › **More** and click the button next to **Learn how you work**. Read the first screen before
you click anything.

You should see, before any consent: where it reads from, how many files, what it keeps, what goes to a model, and
which projects are left out. On a fresh account with no sessions it says "Nothing to read yet". Click **Not
now**, come back, and check that the step is still there.

If you go on, you are pointing it at the sessions on that account. **Allow and read** reads on your Mac and uses
no model; from then on Glauka's drafts include your latest 50 prompts (you can set that to 0).

Notes are not written automatically. After reading, the screen shows **Write your notes together, in Terminal**.
Click **Open in Terminal** (or **Copy command** and paste it into Terminal yourself). Claude Code starts in your notes
folder with the `modularos-notes` skill: it shows your projects, asks which to start with, suggests a few observations
with short quotes from your masked prompts, and asks how you work. Answer Keep, Edit or Drop; a note is written only
after you say yes. Saving a note shows no extra card or warning about how the command looks; write down if one
appears. It runs in your own Claude Code session, on your plan, with the model you pick there. When the
first note exists, the step shows **Done** and "Here's what I learned" lists it. Afterwards try
**Delete everything…** and check that `~/.modular-context/autopilot/prompts/` is gone.

Please do not send us anything it collected.

### 11. Advisors

Turn on **Agent Gallery** in **Settings › Plugins** and open **Agent Gallery…** from the menu bar. On a new install
all four advisors (The Builder, The Physicist, The Closer, The Strategist) are already on. With Glauka on, scroll over the owl, or click her
and pick one.

You should see: the advisor on the drum, drawn as a whole animal, and its answer when you ask a question with that head on top. An
advisor only gives an opinion; it sends nothing to an agent.

### 12. Phone, Secrets and Multiplayer (only if you want to)

Phone and Secrets are off by default. The Multiplayer plugin is on, but nothing listens and nothing is sent until you
click on its settings page. All of them have rough edges we know about.

- **Phone**: turn it on in **Settings › Plugins**, then **Settings** next to it. You need Tailscale on the Mac and on an iPhone. This has never been tested on a real
  iPhone. If you try it: did the address open, could you sign in, did Allow and Deny reach the agent? Swipe an
  agent left: did **Hide** and **Close** work, and did **Undo** bring it back?
  Glauka on the phone: open the page after a break. Is there one paragraph from Glauka above the agents, with
  "as of …"? Ask her something in the message field, then ask her to write a prompt for an agent. Does the draft show
  the whole text and the agent, and does **Send** reach that agent with exactly that text? Is the same draft gone from
  under the notch on the Mac afterwards? Ask her to read a file: she should say that happens on your Mac. Starting an
  agent, the context bar, Compact and the call budget are not on the phone yet.
  If Tailscale is installed as the app only, the command is `/Applications/Tailscale.app/Contents/MacOS/Tailscale`
  instead of `tailscale`; the Phone settings show the right one.
- **Secrets**: turn it on in **Settings › Plugins**, then **Settings** next to it. Known today: after turning it on you restart modularOS once, and the `mo` command
  is installed with one line in Terminal. Use a made-up secret, never a real one.
- **Multiplayer with another person**: it needs a second person with their own Mac. See
  [Multiplayer with another person](#multiplayer-with-another-person-optional-two-people) below.

### 13. Update from the previous beta, and go back

If you installed an earlier beta from this repository, keep it: this is the most useful update to test. Do not
run the installer again. modularOS checks for a newer
version a minute after it starts and then every 6 hours;
**Check for Updates…** in the menu bar checks at once.

You should see one of two things, depending on Settings › About › **Prepare updates in the background**:

- on (the default): a grey **Preparing update…** line while it builds, then **Restart to update · N changes**
  and a notification with **Restart now** and **Later**;
- off: **Update modularOS… · N changes**; the window shows the list of changes and **Update and Restart**.

After the restart: one line in the widget, "modularOS updated", the new **Version …** line in the menu, no second
round of macOS permission dialogs (the signing identity is the same), and in About a **Previous version** with
**Go Back…**. Updating from beta 9 turns every plugin except Codex, Multiplayer and Other Macs off once: check that **Settings › Plugins** shows them off,
turn back on the ones you used, and check that their pairs, keys and secrets are still there. Updating from
1.1.0-beta.1: if you had turned the Multiplayer plugin off there, it is on again; if you had turned Multiplayer itself
on, it listens again as before, with the same pairs. Check both in **Settings › Plugins** and tell us if either
differs. Try **Go Back…** once and update again. If the build fails, the version you had stays in place and
the menu says **Couldn't prepare the update · Details**: send the sentence and the log path it shows.

**The app from the .dmg.** It updates with Sparkle, not from this repository. Keep the earlier beta you installed
from the .dmg and click **Check for Updates…** in the menu of the modularOS icon.
You should see: a window that offers the new version with its notes; **Install Update** downloads it, checks its
signature and asks before it restarts (or waits until your agents are done). After the restart the menu shows the new
**Version …** line and your settings, pairs and plugins are as they were. Clicking **Check for Updates…** again says
you are up to date. If it shows an update error instead, open **Report a problem…** with **Attach diagnostics** on
and send it: the line **updates** says what kind of error it was.

If you built from a branch, the app says "This is a development build. Updates are off." and that is correct.
Clicking **Update modularOS…** while an update is being prepared in the background shows the normal progress
window, not an error.

### 14. The report

Right-click an empty part of the notch and choose **Report a problem…**. Turn on **Attach diagnostics**, click **Show
what will be sent** and read it. Do not send it unless you want to; **Copy** is enough.

You should see: no user name, no home folder path, no tokens, no prompt text. The line **updates** shows only fixed
words (for example `sparkle · last check up-to-date`), never an address. If you find any of those, that is a
bug. Report it and leave that part out.

### 15. Uninstall

```bash
bash ~/modularos/scripts/odinstaluj.sh
```

You should see: a list of what it will do before it does it; the hooks removed from `~/.claude/settings.json`; the
`modularos` command and the note for Claude removed (a file you changed yourself stays, and the script says so);
the app moved to `~/modularOS-kopie/`; at the end a list of what it did not touch (keychain entries, `tailscale
serve` on `:8443` and `:443`, Multiplayer pairs), each with the command to remove it by hand. Homebrew and the
packages stay. Tell us what was left that you did not expect.

## Multiplayer with another person (optional, two people)

This needs two people, each with their own Mac running this release and Tailscale signed in to their own account, and a
phone call between you. Plan about 30 minutes together. The Multiplayer plugin is on from the start, but nothing
listens and nothing is sent until one of you clicks on its settings page. It has run between few people so far, so
every step you report helps. Below, Nora invites and asks first, Sam
accepts and answers; swap the names for yours.

**Pairing by link, without Terminal.** This is the main way to pair. Instead of steps 3–5 below you pair from
Settings › Plugins › Multiplayer with the mouse. You still need steps 1 and 2 (same commit, Macs shared both ways).
Each of you clicks **Settings** next to Multiplayer in **Settings › Plugins** (the plugin is on unless you turned it
off); neither of you needs to click **Turn on Multiplayer** first:

1. Nora clicks **Create invite link** (with Multiplayer off, this click also turns it on), then **Copy link**, and
   sends it to Sam. With **Let people reach this Mac** off, the same click turns it on too (one sentence under the
   button says so). If that fails, the `tailscale serve` line shows under the button with **Copy**, and the switch
   **Let people reach this Mac** stays off.
2. Sam opens the same page and pastes the link under **Have a link? Paste it here** (it stands there with
   Multiplayer off too). The card **Connect with** shows the name and the Mac on separate lines; check both. Pasting
   turns nothing on and sends nothing.
3. Sam clicks **Connect**. With Multiplayer off, this click turns it on and sends the request once it listens; with
   **Let people reach this Mac** off, the same click turns that on too (one sentence under the button says so; if
   that fails, the page points to the switch, which Nora's answer needs to reach Sam's Mac).
   If Nora's Mac is off, asleep or not on Tailscale, the button says **Connecting…** for up to about 15 seconds,
   then you should see "Their Mac can't be reached over Tailscale yet. modularOS keeps trying while it's open." and
   the pair under **Connected** as "waiting for Nora to accept". Once Nora's Mac is back with modularOS open, the
   invite reaches her by itself. Pasting the same link again says "Already asked…" and adds no second pair. You
   should never see "modularOS didn't answer" just because Nora's Mac is away.
4. Within a few seconds Nora gets one system notification, **Sam opened your invite** (no link, no code, no login).
   A click on it opens **People** to the right of the notch with the card. A second request from the same link gives
   no second notification, and a request by the code gives none. Nora also sees **Sam opened your invite** under
   **Waiting for you**, at the top of the page, with Sam's Tailscale login, and clicks **Connect**. The same card also waits at the top of the screen, next to the notch (step 5). If
   the link came from one of your own Macs, the card says it opened your invite and the button is **Connect** too;
   its code stays in the details of the pair. On the Mac that pasted the link, the pair waits
   under **Connected** as "waiting for … to accept" until the other side accepts; then it moves to **My Macs** or
   **People**. Your own Macs show on this page and, with **Other Macs** on, as a sign at the notch.

5. **The same consent without Settings.** Do steps 1–4 again with a new link after Sam removes the pair (or with a
   second person), this time with Settings closed on Nora's Mac. You should see: the People owl to the right of the
   notch even though Nora has no pair yet; a click on it opens **People** with the card **Sam opened your invite**,
   Sam's Tailscale login, **Connect** and **Decline**. Enter and Space do nothing on the card. One click on
   **Connect**: the card goes, Sam shows under **People**, and Settings stays closed.

**Pairing by link from the terminal.** With the modularOS guide in a terminal on each Mac: on Nora's Mac ask it to
invite Sam; it runs `modularos do multiplayer.invite` and Nora clicks **Allow** on the question at the top of the
screen (the link is now on her clipboard; `pbpaste` shows it, the terminal never does). Nora sends it to Sam. Sam
copies it and asks the guide to join; it runs `modularos do multiplayer.join`, Sam clicks **Paste link**, checks the
name and Mac on the card, and clicks **Connect**. Nora clicks **Connect** on the card **Sam opened your invite** at
the top of her screen. You should see: four clicks in all, none in Settings, and `modularos get
multiplayer.people.paired` reads 1 on both Macs. If a person asks to pair by the code instead, the card at the top of
the screen says in one sentence that the code is compared in Settings and has **Open Settings**.

After a restart the switch is on; nothing runs until you click it. The switch for the whole of Multiplayer is the
first row of the page, **Multiplayer**, with one sentence saying whether it works. This trusts the channel
you sent the link through instead of the code read over the phone; the link works once and for 24 hours. The code
pairing below stays under **Pair with a code instead**.

This walk covers one thing: one of you asks a question, the other answers it in their own words or declines. Nothing
runs on the Mac that answers. A question to the other person's agent is also in this release, behind the same switches, but
this walk does not cover it yet. Files to review and chains of requests are not in this release.

**Read this first.** Your Multiplayer key lives in the macOS keychain and in the memory of the service. Whoever copies
it signs as you, and the other person gets no signal: their app sees a valid signature and the same code. Only a
replaced key shows up. If you suspect a copy, use **reset key…** in **Settings › Plugins › Multiplayer** (under **Connection details**) and compare codes again.
In this version the key is not in the Secure Enclave; it can be taken from the keychain (after a system prompt) and
from the memory of the service (a root process, or with SIP off). Never click **Always Allow** in a keychain dialog
that names modularOS for another program. The service takes a raise of trust and outgoing content only from the app
process. That proves the request came from the app, not that a person clicked: a process with the Accessibility
permission can click in its window. Pausing or removing a pair is taken from any local process the service takes for
a human. The questions and answers stay in full, after secrets are masked, in a journal on both Macs, with no time
limit; any program running under your account can read it, agents included. Restoring an older copy of the service
files can undo a removal; the brake is **reset key…**. Use throwaway questions.

The Multiplayer settings page reads from top to bottom: **Multiplayer** (on or off), **Waiting for you** (only when
something waits for you, with the code and the buttons in view), **Connected** (**My Macs** and **People**; click a
row for its details and buttons), **Invite**, **This week** and **Connection details** (folded; click to open). On
the Multiplayer settings page every action is a button or a switch, and no consent button takes keyboard focus. With **Show keyboard hints** on, the same actions also
stand as words in a key line, and the keys work without it. Enter
alone never pairs, confirms a code, or sends a question or an answer: that takes ⌘↵ or a click. Enter does send an
invite, which trusts nothing, and a decline.

1. **The same commit on both Macs.** Both of you open the menu bar icon menu and read the **Version …** line under
   **Check for Updates…** to each other: it reads `Version <date> <time> · <commit>` or `Version <version> (<build>) ·
   <commit>`. If the menu shows **Install Update…** instead, or no update item, read the same line under
   **modularOS** in **Settings… › About**. Compare the commit after `·`, and the version when the line shows one.
   If each of you built the app on your own Mac, the date and time differ: that is fine. If the commits differ,
   update first. During the test, answer **Later** if an update asks to restart. Write both lines down.
2. **Share your Macs, both ways.** In the Tailscale admin console, open **Machines**, the menu (…) next to your Mac,
   **Share…**, and send the link to the other person; they accept it with their own Tailscale account. Then the other
   way round. One direction is not enough: each Mac connects to the other.
   You should see: `tailscale status` on each Mac lists the other person's Mac.
   Sharing a Mac shares the device, not one service. The phone page on port 443 has its own password and passkey;
   you can narrow the other person's access to port 8443 with a rule in Tailscale.
3. **Turn it on, each on your own Mac.** Click **Settings** next to Multiplayer in **Settings › Plugins**. The page
   says Multiplayer is off on this Mac; turn on the **Multiplayer** switch. Then turn on the switch **Let people
   reach this Mac**. If it fails, the `tailscale serve` line comes back with **Copy**: run it in Terminal yourself.
   Never run `tailscale serve reset`: it also removes the phone page.
   You should see, under **Connection details** (click it to open): `On · listening`, `this Mac`, your Mac's `address` (`<mac>.<tailnet>.ts.net:8443`), your `login`
   and your `code`, two words and two digits such as `leaf · clay · 12`. Higher up, under
   **Connected › People**, the switch **Questions from people** is on. Leave it on: a paired person can ask you at once, and this is the only switch.
4. **Can you reach each other?** Each of you, with the other person's address from their panel:
   `curl -s https://<their address>/.well-known/agent-card.json`
   You should see JSON that starts with `{"name":"modularOS Multiplayer"`. `{"error":"not-tailnet"}` means Tailscale
   did not pass your login to the other Mac: stop here and report it, it is the most useful thing you can tell us.
   `{"error":"wrong-host"}`: use the address exactly as the panel shows it. No answer at all: the share was not
   accepted, the other Mac is asleep, its `tailscale serve` is not on, or Multiplayer is off there.
5. **Pair, reading the codes over the phone.**
   - Nora opens **Pair with a code instead**, types Sam's address (`name.tailnet.ts.net:8443`) and clicks
     **Invite**. Her row for Sam reads `invited`; click it to see `Your code`.
   - Sam sees **Nora asks to pair** under **Waiting for you**, at the top of the page, without clicking anything:
     `Another person · <Nora's login>`, `Their code` and `Your code`, and the buttons **Codes match · pair** and
     **Decline** (with keyboard hints on, the key line `⌘↵ codes match · pair · ⌘⌫ decline`). There is no system notification for an
     invite.
   - Read your whole codes to each other, both words and both digits. Before Sam clicks, he presses Enter once on
     purpose, then space: nothing happens. If everything matches, Sam clicks **codes match · pair** (or ⌘↵). If any
     part differs, Sam clicks **decline** and you stop. Once paired, the keys on that row are
     `↵ ask · ⇥ ask agent · space pause · ⌘⌫ remove`: from now on space pauses the pair, so do not press it.
   - Nora now sees **Compare codes with Sam** under **Waiting for you**, with Sam's code under `Their code`. She compares it with what
     Sam read and clicks **codes match · pair** (or ⌘↵), or **remove** if any part differs.
   You should see: on both Macs the row reads `paired`, and with the row selected, `version` shows the other Mac's
   version. With the same commit built on each Mac it reads `<version> · other build`, in plain text: the two builds
   differ only in their date, so carry on. `same as yours` shows only for the very same build; another version reads
   `<version> · yours …`, also in plain text, because every version from 1.1.0-beta.2 on uses the same message
   format on the network. Only an amber value, with `ask <name> to update · things may fail` under it, means a Mac
   older than 1.1.0-beta.2, a version the app cannot read, or no version saved at pairing (`unknown`): then stop and update as in step 1.
6. **Ask and answer.**
   - Nora clicks Sam's row and then **Ask**. Sam's screen opens under the page, with a field **Ask Sam…**. She types
     a made-up question and clicks **Preview**: `Leaves exactly as typed`. Then she clicks **Send to Sam**. Her row
     for the question reads `Waiting to be delivered`, then `Delivered, not read yet` with the minutes left. Every
     step is a button; no key is needed.
   - Sam gets a notification `Nora asks you a question` (without the text) and a head with an amber `?` at the notch.
     A click on either opens her question: who asks, verified by Tailscale with Nora's login, her code, the question
     and the time left. In **Settings… › Plugins › Multiplayer** the same screen reads `Asks you a question`,
     `Verified by Tailscale as <Nora's login>` and `Expires in m:ss`. Opening it marks the question seen: Nora's row
     reads `Read` with the minutes left.
   - Sam types an answer and clicks **Send answer**. His screen reads `Answered at <time>` and `Saved. Nora’s Mac
     collects it from here.` Under the notch the same question stands as a message card: Nora's name with a shield
     and the minutes left in the corner (`9 min`; under two minutes amber `m:ss`), her question as a bubble, a field
     **Write a reply…** with an arrow, and the buttons **Draft with agent**, **Decline** and **Later**. Click the
     shield: the card shows `Verified by Tailscale`, Nora's account, the code and two lines about what happens to the
     reply. Type into the field and click the arrow to send. Enter and Space press none of the buttons.
   - **Draft with agent** (under the notch only). Before Nora's next question, keep one Claude Code agent open on
     Sam's Mac. On the card, Sam clicks **Draft with agent**. You should see `Reading N agents…` with **Stop** and
     `Nothing is sent yet.`; Nora's row does not change. Within about a minute a dashed bubble shows the draft with
     `Draft · not sent · click the text to edit` and the buttons **Send**, **Draft again** and **Discard** (with past
     prompts not allowed, one more line: `Written without your past prompts.`). Click the text and type a few words:
     they go into the draft. **Discard** brings back the question card; **Draft with agent** again, then **Send**.
     You should see the answer as a full bubble with `Sent ✓`, then `Delivered ✓✓` once Nora's Mac picks it up, and
     Nora reads the edited text. With no agent open, the card says `No agents are running on this Mac. Write the
     reply yourself.` and the field still works.
   You should see: within about a minute Nora's row reads `Answered at <time>`; click it to read the answer.
   Then quit modularOS on both Macs from the menu bar and open it again.
   You should see: on Nora's Mac, Sam's screen (click Sam's row, **Ask**) has the same row `Answered at <time>`, with the
   same answer when you click it. On Sam's Mac nothing from Nora waits: no `asks you` in her row, no notification, no head
   at the notch. That shows the answer was saved on his disk too; there is no screen that lists answered questions.
   - **The conversation under the notch.** On Nora's Mac, click the People owl next to the notch and then **Sam**.
     You should see the conversation with Sam: her question on the right, his answer on the left with the time (and
     `written with their agent` only if Sam sent a draft), **Today** above them, the newest at the bottom, and a field
     **Message Sam…** at the bottom. The green dot next to the owl goes out. Nora types a new message and clicks the
     arrow (or presses Enter): `Checking what leaves…`, then the message stands on the right with `Sending…`, then
     `Delivered ✓✓`, then `Seen` once Sam opens it. There is no choice between Sam and his agent, and nothing says
     that Sam is drafting. Sam answers once in his own words and once with **Draft with agent** (editing the draft
     before **Send**): only the second answer says `written with their agent` on Nora's Mac. Under Sam's latest answer,
     Nora clicks **Give to my agent**: a list of her own sessions shows, with none chosen. She clicks one: the answer
     is typed into that session's prompt without Enter, and the conversation says `In <session>’s prompt · not sent`.
     **Copy** puts the answer on the clipboard. On Sam's Mac, while a message from Nora waits, Sam's conversation with
     Nora shows it with the time left and **Reply**, which opens the message card.
7. **The other way, declined.** Sam asks Nora as in step 6. Nora clicks **Decline**: this only opens a reason field
   (`Sam sees this line. 80 characters at most.`). She types a short reason and clicks **Decline** again.
   You should see: Nora's screen reads `Declined at <time>`; Sam's row for the question reads `Declined at <time>`; select it to
   read the reason after ✗.
8. **Expiry.** Nora asks one more question. Sam does not open it.
   You should see: 10 minutes after it arrived, Sam's notification is gone and the question no longer waits; within a
   minute Nora's row reads `Expired at <time>`; selected, it reads `Sam’s Mac had it for 10 min. No answer.`
9. **Masking (optional).** Nora pastes a full 40-character commit hash (for example from `git log -1 --format=%H`)
   into a question and clicks **Preview**. The preview shows it as `[redacted:hex]` and says
   `The text changed, so it leaves only when you click Send as shown.`; only **Send as shown** (clicked at least a
   second after the preview appears) sends it. A made-up line such as `password=` followed by a few letters blocks
   the question: `Looks like a secret. Remove it to send.`, and nothing leaves.
10. **End safely, both of you, in this order.**
    - Select the other person's row and click **remove**; confirm **Remove** in the system dialog (its default button
      is Cancel, so Enter does not remove). The row disappears once it is saved. If you see `not saved`, click
      **retry**.
    - Click **Turn off** next to **Let people reach this Mac**. If it fails, run the line it shows in Terminal
      (`tailscale serve --https=8443 off`). Afterwards `tailscale serve status` no longer lists `:8443`.
    - Click **Turn off Multiplayer**. Wait until the page says Multiplayer is off on this Mac (it can read
      `off · service still on` first).
    - Stop sharing your Mac in the Tailscale admin console.
    - Read the version again as in step 1. If it changed, say so in the report.

What stays after the test: the questions and answers in the Multiplayer journal on both Macs, and the key in the
keychain. The plugin can stay on: nothing listens again until one of you clicks on the Multiplayer settings page.

Known today: if Nora cancels a question (**cancel question**) whose send lost the reply from Sam's Mac, her Mac first
asks Sam's Mac for it. When it cannot reach Sam's Mac within 10 minutes of that send, her row reads `canceled` and,
selected, `may have reached Sam’s Mac`; an answer Sam typed in those minutes never comes back. If you see that, tell
us.

Report the number of the step where something differed, what you saw and both versions. Leave out your Tailscale
logins, addresses and the text of your questions.

## Your own Macs (optional, one person, two Macs)

This needs two of your own Macs running this release, both signed in to the same Tailscale account, and about 20
minutes. Below, the Mac you sit at is A and the other one is B.

1. **Pair them.** On both, click **Settings** next to Multiplayer in **Settings › Plugins**. On A click **Create invite link** and **Copy link**; on B paste it under **Have a link? Paste it
   here** and click **Connect**. On A the card **B opened your invite** waits at the top of the screen next to the
   notch (and under **Waiting for you**): click **Connect**. A link needs no code to compare.
   You should see: B under **My Macs** on A, and A under **My Macs** on B.
2. **Let B take prompts from A.** On B, in **Settings › Plugins › Multiplayer** under **My Macs**, turn on **Prompts
   from your Macs**, open the row of A, check its code and click **Allow prompts**, then **Allow** with the name of A
   (two clicks, the second under the sentences about what it does). A cannot do this for B, and neither can the guide.
3. **The sign at the notch.** On A, with **Settings › Plugins › Other Macs** on (it is on by default), look at the
   notch: a sign with the number 1 stands next to the dots, before the People owl if you have one. Point at it: the
   name of B shows. Turn **Other Macs** off: within a second the sign is gone and the rest of the notch looks as
   before. Turn it on again and the sign comes back.
4. **Pick an agent of B.** Open Claude Code in a folder on B and leave it idle. On A, click the sign (or right-click
   the notch outside the dots and choose **Your Macs**).
   You should see: the agents of B on the right, with **Ask for context** next to the idle one. If B takes no
   prompts from A, the right side says what to do on B instead.
5. **Write a prompt.** Click the agent's row. With Glauka off, the prompt opens on the right with the keyboard in its
   field; with Glauka on, it opens next to her. Type a short made-up prompt and click **Send**.
   You should see: the work view of the agent on B, with its steps and **Stop**, then the answer with **Copy answer**
   and **Send another**. Click **Copy answer** and paste it somewhere to check it.
6. **Ask for context.** Click **Close**, click the sign again and click **Ask for context** next to the agent.
   You should see: the prompt filled in with a request for a short summary, and nothing sent yet. Press Enter once:
   still nothing is sent. Click **Send** (⌘Return does the same).
7. **Stop.** Send one more prompt that takes a while (for example, ask it to count to 200 slowly) and click **Stop**
   while it works.
   You should see: **Stop** turns grey at once, a second click does nothing, and the view says when B confirms the
   stop.

8. **Hide and show.** On A, right-click the sign of B and choose **Hide from the notch**.
   You should see: the sign is gone within a second and the rest of the notch closes up. Quit and open modularOS:
   the sign stays hidden. Click the modularOS icon in the menu bar and open **Visible in the notch**: **B** has no
   checkmark. Click it: the sign is back. Click the sign of B and click **Hide from the notch** at the top of its list
   of agents: the list closes and the sign is gone; bring it back the same way. While B is hidden, A does not show
   B's request to control an agent at the notch until you show B again. If you have a pair with a person, click the
   owl, click **Hide from the notch** at the top of the People page, and bring the owl back the same way from
   **Visible in the notch**. Turn **Other Macs** off: in **Visible in the notch** the Macs are grey, with one
   sentence on where to turn it on.

What B shows: each prompt typed into the agent's terminal under a line starting with `[modularOS] From your Mac`,
and a trace of A next to the agent in its list. B gets no question and no card to approve; that is what step 2
allowed. To end, turn off **Prompts from your Macs** on B.

## Collecting diagnostics without private data

Send:

- the report from check 14, after you have read it;
- the **Version …** line from the menu bar icon menu (or the version in **About modularOS**);
- your macOS version and Mac model (Apple menu › About This Mac);
- for an install problem, the last 40 lines from Terminal;
- a screenshot cropped to the widget or the Get started window.

Do not send: session files, anything from `~/.claude` or `~/.codex`, the prompts or notes modularOS collected,
API keys or tokens, screenshots with your terminal or other apps in them.

## Reporting

Open an issue with the **Bug report** template: one problem per issue, with the number of the check where it
happened. A security problem goes to a private advisory instead (see [SECURITY.md](SECURITY.md)).

If you fixed it yourself, see [CONTRIBUTING.md](CONTRIBUTING.md): a small pull request with the tests you ran is
welcome.
