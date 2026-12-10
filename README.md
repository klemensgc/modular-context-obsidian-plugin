<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/wordmark-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/wordmark-light.svg">
  <img alt="modularOS" src="assets/readme/wordmark-light.svg" width="280">
</picture></p>

<h1 align="center">All your agents in one place. Multiplayer.</h1>
<p align="center">A Mac app at the notch for Claude Code and Codex.<br>See who is working and who is waiting for you. Answer with one click.<br>A teammate can ask you, or one of your agents, from their own Mac.</p>

<p align="center">
  <a href="https://github.com/klemensgc/modular-os/releases/latest"><b>Download</b></a> · <a href="https://moduleone.ai/os"><b>Website</b></a> · <a href="INSTALL.md"><b>Install guide</b></a> ·
  <a href="METHODOLOGY.md"><b>The method</b></a> · <a href="#what-leaves-your-mac"><b>Privacy</b></a>
</p>
<p align="center">
  <a href="https://github.com/klemensgc/modular-os/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/klemensgc/modular-os?color=222222"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-555555"></a>
  <img alt="macOS 14 or later, Apple Silicon" src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon-222222">
  <a href="https://github.com/klemensgc/modular-os/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/klemensgc/modular-os?color=555555"></a>
</p>
<p align="center"><img src="assets/readme/hero.gif" width="640" alt="Under the notch of a MacBook, the agent Deck needs you: Export the slides to PDF? with Allow and Deny. Allow is clicked and the card folds into three agent dots."></p>
<p align="center"><sub>Formerly <code>modular-context-obsidian-plugin</code>. BRAT keeps working.</sub></p>

## Install

You need a Mac with Apple Silicon, macOS 14 or later, and Claude Code or Codex.

1. Download the signed, notarized `modularOS-X.Y.Z.dmg` from [Releases](https://github.com/klemensgc/modular-os/releases/latest).
2. Open it, drag modularOS to Applications and open the app.
3. Follow **Get started**: **Start modularOS**, **Connect your agents**, **Start your first agent**.

Nothing runs before you click **Start modularOS**. No hook is written before you click **Connect**: **Show changes**
shows them first, and **Undo** puts your old files back. After that the app updates itself from the releases here.

**Already in Obsidian?** With [BRAT](https://github.com/TfTHacker/obsidian42-brat), run **BRAT: Add a beta plugin**,
enter `klemensgc/modular-os` and turn on **Modular Context**. The plugin then installs the app of the same version.
A short window says so first: **OK** lets it go on, **Don't install** stops it.

<details><summary><b>Build from source</b></summary>

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/klemensgc/modular-os/main/start.sh)"
```

Or read the code first: `git clone https://github.com/klemensgc/modular-os.git ~/modularos`, then
`bash ~/modularos/start.sh` (`--dry-run` only shows the plan). It builds the app on your Mac and signs it with a local
certificate. Allow 20 GB of free disk and 20 to 40 minutes. Building by hand, updates, uninstall: [INSTALL.md](INSTALL.md).
</details>

## Why

You already run more than one agent. They sit in terminal tabs you are not looking at. One finished a while ago.
One has waited ten minutes for a yes. One is working out again what you explained last week.

Two things are missing: a place that shows which agent needs you, and a memory on disk that agents read before
they act. modularOS is the first. Modular context, the method this repository started with, is the second.

```
         YOU · see every agent · answer · allow or deny
                                ▲
┌───────────────────────────────┴──────────────────────────────┐
│ modularOS     one dot per agent → the list → the question    │
└───────────────────────────────▲──────────────────────────────┘
                                │ hooks report to a service on 127.0.0.1
┌───────────────────────────────┴──────────────────────────────┐
│ AGENTS        Claude Code · Codex, in any terminal           │
└───────▲─────────────────────────────────────────────┬────────┘
        │ read first                       write back │
┌───────┴─────────────────────────────────────────────▼────────┐
│ YOUR VAULT    Markdown in git: Sources → Wiki → Schema       │
└──────────────────────────────────────────────────────────────┘
```

## What you get

| | What it does | After install |
|---|---|---|
| **Dots and the list** | One dot per agent next to the camera. Hover to see who is working, who is waiting for you and who has finished. | on |
| **Answer in place** | A question or a permission request opens as a card: click an answer, or **Allow** or **Deny** under the full command. | on |
| **+** | Start an agent from the notch: type the task, pick a folder, click **Start**. | on |
| **Ask Claude to change it** | Say "turn off the sound" in Claude Code; it runs `modularos set notch.sound=off` and asks you first. Every ordinary change prints an `undo:` line. | on after **Connect** |
| **[Multiplayer](#multiplayer)** | A teammate asks you, or your agent, from their own Mac or with `/ask` in Claude Code. | on, silent until you start it |
| **Phone** | Answer and prompt your agents from your phone, on a page your Mac serves over Tailscale. | off: **Settings › Plugins › Phone**, then **Remote access** |
| **Glauka** | An owl that turns what you say or type into a prompt and proposes the agent for it. Nothing is sent until you click. | off: **Settings › Plugins › Glauka** |
| **Advisors** | Four roles that give a second opinion when you ask: The Builder, The Physicist, The Closer, The Strategist. | off: **Settings › Plugins › Agent Gallery** |
| **Terminals in Obsidian** | The plugin runs Claude Code or Codex in terminal tabs next to your notes. With the app running, each agent there gets its dot at the notch. | with the plugin |

<p align="center"><img src="assets/readme/glance.gif" width="560" alt="The list under the notch: Landing is done, Deck needs you, Docs is working. It folds into three colored dots next to the camera."></p>

## Multiplayer

Ask a person you trust, or their agent, without leaving your session: `/ask <name> <question>` in Claude Code. A
request to your agent opens in your conversation with that person under the notch, and nothing runs on your Mac until
you click **Allow**, or **Always allow** for that person.

- **Your agent only reads.** A fresh Claude Code process answers with `Read`, `Glob` and `Grep`, in the projects you
  ticked for others, and nothing else: no shell, no writes, no network. **Hold answers for review** lets you read an
  answer before it leaves.
- **Nothing listens until you say so.** The plugin is on in **Settings › Plugins**, but nothing listens and nothing is
  sent until you turn Multiplayer on in its settings, invite someone, or click **Connect** on an invite link.
- **Tailscale on both Macs.** Requests travel over your Tailscale network, signed by each Mac, with no server of ours
  in between. Turning Multiplayer on opens the entrance in Tailscale, and the app keeps it open.
- **Your own Macs too.** Pair them the same way; with **Other Macs** on, they show next to the dots.
- **Text only.** Between two people it carries questions and requests to an agent: no files, no chains of requests.

## How it works

<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/architecture-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/architecture-light.svg">
  <img alt="Claude Code and Codex hooks report to the agents service on this Mac, which listens on 127.0.0.1 only. The service feeds the app at the notch and the Obsidian plugin, and your answer goes back the same way." src="assets/readme/architecture-light.svg" width="720">
</picture></p>

| Part | Where | What it does |
|---|---|---|
| Mac app (Swift) | `apps/macos/` | The widget, **Get started**, settings. Starts and supervises the agents service. |
| Agents service, `dockd` (Node), and its hooks | `core/packages/daemon/` | Tracks agent sessions from what the Claude Code and Codex hooks report (`src/hook-shim/`). Listens on `127.0.0.1:47823` only. |
| `modularos` command | `core/packages/shared/agent/` | The list of settings an agent may read and change. |
| Obsidian plugin | `core/packages/plugin/` | Terminals, skills, transcripts, the app installer. |
| Installer, starter vault | `start.sh`, `enabler/` | Builds from source; creates a vault with the method's schema. |

One version covers it all: a release `vX.Y.Z` carries the plugin files, the `.dmg`, its checksum and the update feed.

## The method

modularOS grew out of **modular context**: a way to keep a Markdown vault that agents can work in. Three layers
(credit: Andrej Karpathy, "LLM Wiki"):

```
 Sources ────────────→ Wiki ───────────────────→ Schema
 raw input,            a graph of typed          the contract,
 never rewritten       entities and edges        checked by code
    ▲ reads               ▲ writes back             ▼ checks every write
    └──── your agent ─────┴─ Claude Code or Codex ──┘
```

- **Entities, not notes.** Six types. A file's type is resolved in a fixed order where the first match wins: log,
  meeting, event, person, deal, and module as the default. In files the `type:` values keep the method's original
  names (`modul`, `osoba`, `spotkanie`).
- **Edges, not sentences.** Fields such as `owner:` point at entities, never at loose text. To ask what you know
  about a person, the agent follows an edge instead of searching prose.
- **Two edit contracts.** Living state (module, person) is rewritten in place: the file describes now. Records of
  time (meeting, event, log) are written once. A deal is living while open and frozen once it is won or lost.
- **The schema is code.** A hook after every write, then pre-commit, then CI; a failed check blocks the write. The
  honest part: this holds only where the hooks are installed. A vault created by modularOS's setup ships the first
  two. A vault you already have ships none, and until you add them the contract is agent discipline.

You curate the sources and make the calls; the agent does the bookkeeping. Full method: [METHODOLOGY.md](METHODOLOGY.md).

## What leaves your Mac

The agents service listens on `127.0.0.1` only. This is what goes out, and how to stop it:

| To | What | How to stop it |
|---|---|---|
| Us | Usage and error reports, **on from the first launch**. Before anything leaves, one line on the first screen of **Get started** says so, with a link to the switch (after an update, the line stands in **What's new**); reports start only once that line is on the screen. PostHog Cloud in the EU, a random installation ID. Never prompts, code, file names, paths, or the names of your machines and networks. | **Settings › About** (an update never turns them back on), `--no-telemetry` when installing, or `export DO_NOT_TRACK=1` in `~/.zprofile` |
| Anthropic or OpenAI | Everything that uses a model runs `claude -p` or `codex exec` on your own account. That includes the supervisor, when it is on: when a session finishes, waits for you or looks stuck, it sends the new part of that conversation and the bottom of its terminal screen, masked, and gets back a short status. | the supervisor is off by default without the Obsidian plugin; with the plugin's agent board on, **Agent board: supervisor** in its settings turns it off. Capped at 60 model calls an hour and 800 a day |
| `api.anthropic.com` | A connectivity check: one `HEAD` request every 30 seconds. | no switch; it carries no data |
| GitHub | Release downloads, the daily update check, the plugin's skills list. | **Install updates automatically** in **Settings › About** stops the install, not the check; in the Obsidian plugin's settings, **Install the modularOS app automatically** stops the plugin's own check and download of the app |
| Another Mac, your phone | Multiplayer requests and answers, including what your agent writes from the projects you ticked for others, with secrets of known shapes masked, and the Phone page, both over your Tailscale network. Phone notifications, when you turn them on, go through your phone's push service (Apple's, on an iPhone), end-to-end encrypted: an agent's name and "needs you" or "finished", never the question. | both stay silent until you start them |
| ElevenLabs | Only if you paste your own ElevenLabs key: the text Glauka says aloud, on your key. | **Glauka's voice**: **this Mac**, or remove the key |
| Us, when you press send | A report you write in **Report a problem…**, also when reports are off. | do not press send |

Every event and every switch: [TELEMETRY.md](TELEMETRY.md). Where the security line is: [SECURITY.md](SECURITY.md).

## Known limits

- **Early software.** Expect rough edges, and report them: see [Contributing](#contributing).
- **No notch.** On a Mac without a notch the widget sits at the top center. Tests cover it; people have not tried it.
- **Apple Silicon, macOS 14 or later, Claude Code and Codex.** Nothing else is supported: no Intel Macs, no other
  agents. On other systems the plugin installs nothing.
- **Codex.** **Allow** and **Deny** work from the widget: Codex waits up to 15 seconds, then asks in its terminal.
  A question with options you answer in Codex.
- **The jump to an agent** opens its exact tab in Terminal.app and iTerm (iTerm is untried), its terminal in
  Obsidian, or its conversation in the Codex app. Other terminal apps are only brought to the front.
- **Phone** has not been tried on a real iPhone, and its notifications are marked experimental.
- **Names.** The file is still `moduleONE.app`. Some script names and flags are Polish; [INSTALL.md](INSTALL.md)
  translates them.
- **Google Workspace MCP.** The bundled server is deprecated; use your own MCP server.

## FAQ

<details><summary><b>Does it send my code or prompts to you?</b></summary>
No. Usage and error reports never carry prompts, code, file names or paths, and you can turn them off. Anything that uses a model goes through your own Claude Code or Codex account.
</details>
<details><summary><b>Do I need Obsidian?</b></summary>
No. The app works on its own with agents in any terminal. The plugin adds terminals next to your notes and the vault method.
</details>
<details><summary><b>I installed the plugin with BRAT under the old name. What changes?</b></summary>
Nothing you have to do. The old address forwards here and BRAT keeps updating. On a Mac with Apple Silicon the plugin now installs the app after a short window; <b>Don't install</b> stops it and turns that off.
</details>
<details><summary><b>Can an agent change my settings behind my back?</b></summary>
An agent can run the <code>modularos</code> command, and Claude Code asks you first, as it does for any command. Changes that open your Mac to others always wait for your own click. <b>Settings › Agents › Let agents change modularOS</b> turns all of it off.
</details>

## Contributing

Reports from real Macs help the most, and small fixes are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first:
pull requests are applied by a maintainer, not merged with the button. What to try: [TESTING.md](TESTING.md).

## License

MIT: see [LICENSE](LICENSE). The license covers the code, not the names receptionOS, modularOS and moduleONE, the
signet or the app icon: [NOTICE.md](NOTICE.md). Changes per release: [CHANGELOG.md](CHANGELOG.md).
Made by [receptionOS](https://receptionos.com).
