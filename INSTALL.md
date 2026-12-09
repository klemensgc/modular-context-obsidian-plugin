# Installing modularOS

There are three ways to get modularOS. All of them use this repository, `klemensgc/modular-os`, and its `main`
branch; none of them needs a GitHub account.

- **The app from Releases (recommended).** Download `modularOS-X.Y.Z.dmg` from
  <https://github.com/klemensgc/modular-os/releases/latest>: a signed and notarized disk image. Open it, drag modularOS
  to Applications and open it. It updates itself. The checksum is in `modularOS-X.Y.Z.dmg.sha256` in the same release.
- **The Obsidian plugin.** Install BRAT from Community plugins, run **BRAT: Add a beta plugin** and enter
  `klemensgc/modular-os`, then turn on **Modular Context**. On a Mac with Apple silicon and macOS 14 or later the plugin
  then installs the modularOS app of the same version, after a short window that says so. See the README.
- **Build from source.** The installer, `start.sh`, compiles the app on your Mac, signs it with a certificate it
  creates there, and puts it in Applications. The rest of this file is about this way.

## What you need

- A Mac with Apple Silicon, macOS 14 or later. A MacBook with a notch is the best fit. On a Mac without a notch
  modularOS works the same; the widget sits at the top center of the screen instead of next to the notch.
- An administrator account on that Mac. You type your Mac password yourself, in Terminal.
- A paid Claude plan (Pro or Max) with Claude Code. The installer installs Claude Code and asks you to sign in.
  If Codex is already on your Mac, Claude Code is optional: the installer leaves it out unless you choose it. Glauka
  and advisors then think with Codex (`codex exec`, read-only, on your Codex sign-in); writing your notes in Learn how
  you work still needs Claude Code.
- An internet connection for the first build (Homebrew packages, npm dependencies, and about 44 MB of app
  components: the Node runtime embedded in the app and the Sparkle framework).
- At least 20 GB of free disk space. With less, the installer stops before changing anything.
- Apple's command line developer tools. The full Xcode is usually not needed. The exception is Command Line
  Tools 27 or newer: their macOS SDK compiles the app's SwiftUI views only with the full Xcode, so the build
  uses an older macOS 26 SDK when one is installed. Without one, install the full Xcode from the App Store, or
  Command Line Tools for Xcode 26 from developer.apple.com/download/all. The installer and the build check this
  and say so before they build anything.
- 20 to 40 minutes in total (an estimate). The build itself takes 5 to 10 minutes; Apple's developer tools and
  Homebrew take most of the rest.

## Install from source

Open Terminal (press Cmd+Space, type "Terminal", press Return), paste this line and press Return:

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/klemensgc/modular-os/main/start.sh)"
```

It works on a Mac with nothing installed. The installer downloads the rest of the code into `~/modularos` with
`git clone`; it does not ask you to sign in to GitHub.

You can also download the file first: open <https://github.com/klemensgc/modular-os/blob/main/start.sh>, click
**Download raw file**, then run `bash ~/Downloads/start.sh`. If the file landed under another name, type `bash` and
a space, drag the file from Finder into Terminal, and press Return.

### Read the code first

If you would rather look at the code before running anything:

```bash
git clone https://github.com/klemensgc/modular-os.git ~/modularos
bash ~/modularos/start.sh
```

Clone into `~/modularos` exactly. The installer looks for the code there; a clone somewhere else still works, but
the installer then downloads a second copy into `~/modularos`. On a Mac without Apple's developer tools, `git` asks
to install them first; the downloaded `start.sh` does not need them to start.

Want to see the plan before anything changes? Run `bash ~/Downloads/start.sh --dry-run` (or
`bash ~/modularos/start.sh --dry-run`).

### What the installer does

`start.sh` checks your Mac (on a Mac without a notch it says so in one line and goes on), shows the plan, and after you press Return installs, in this order:

1. Apple's command line developer tools.
2. Homebrew, and the line in `~/.zprofile` that puts it on your PATH.
3. Homebrew packages: python3, node, ripgrep, gh, jq, uv and wget, plus git when Apple's developer tools do not
   bring it.
4. Claude Code, then the Claude sign-in (optional when Codex is on your Mac).
5. The source code into `~/modularos` with `git clone` (already there if you cloned it). The code is public, so
   there is no GitHub sign-in.
6. The app: `scripts/zbuduj.sh --instaluj` builds modularOS, signs it, and copies it to `/Applications`.
7. It opens modularOS.

Every command is shown before it runs. Steps that are already done are skipped.

On the first build, the script creates a self-signed code signing identity called **modularOS Local Signing** in
your login keychain. macOS then asks whether the build tools may use that key. Click **Always Allow** (not
"Allow") and type your Mac password. Keeping one identity means macOS keeps the permissions you give the app
(Accessibility, Microphone and so on) across later builds.

### After the install

When the app opens for the first time, it shows the **Get started** window: five items in any order (Connect your
agents, Learn how you work, Review what it learned, Obsidian, Tailscale), each of which can be skipped. **Get
started…** in the menu bar opens it again. Click **Connect your agents**:

- It lists Claude Code, and Codex if Codex is on this Mac (ticked when found). **Show changes** shows what will
  change in `~/.claude/settings.json` (and in Codex's hooks file); your own hooks stay.
- **Connect** adds the modularOS hooks and keeps a copy of the
  previous files in `~/.modular-context/dock/backups/`. **Undo** puts them back the same way. **Not now** closes the screen without changes; you
  can connect later from the menu bar.
- The widget turns on by itself once the hooks are in place. Sessions that were already running need a restart
  to show their live status; with no session running, **Start a session** opens Terminal with Claude Code.
- If you connected Codex: Codex asks you to approve new hooks. In Codex, type `/hooks` and approve the modularOS
  ones once.

**Obsidian** and **Tailscale** in Get started have an **Install** button: it downloads the app from its maker over
https, checks that it is signed by that maker, and installs it to `/Applications` (or `~/Applications`), with a
progress bar and **Cancel**. Tailscale is a package that finishes in the macOS Installer window, where you type
your password yourself. modularOS never asks for your password and runs no installer as administrator.

Obsidian, a starter vault, the Obsidian plugin and conservative Claude Code permissions are an optional add-on,
off by default: turn on **Obsidian** in **Settings › Plugins** first. Each of them asks first.

The optional parts of modularOS (Multiplayer, Other Macs, Codex, Phone, Voice, Dictation, Agent Gallery, Obsidian,
Secrets, Glauka) are plugins in **Settings › Plugins**. On a new install they are all off, except Codex, which turns
on when Codex is on your Mac, and Multiplayer and Other Macs. Multiplayer being on does not mean it listens: nothing
is checked, listened to or sent until you turn it on in its settings, create an invite link or connect with one.
Updating from 1.0.0-beta.9 turns every plugin except Codex, Multiplayer and Other Macs off once; turn back on the ones you use.
Their data (pairs, keys, secrets, notes) stays.

### Connect Google (deprecated)

The bundled Google Workspace MCP server is deprecated and will leave a later release; use your own MCP server
for Google instead. Until then it works as described here.

Gmail, Calendar, Drive, Docs, Sheets and Slides tools for Claude Code come with the Obsidian plugin. modularOS ships
without a shared Google OAuth client: you create your own once in Google Cloud Console (a project, the six APIs, a
consent screen with yourself as a test user, an OAuth client of type **Desktop app**) and paste its Client ID and
Client secret into the window that **Google Workspace: Connect (or add account)** opens from Obsidian's command
palette. Step by step:
[Connect Google with your own OAuth client](core/packages/mcp-google/README.md#connect-google-with-your-own-oauth-client).

## Update

The app from Releases, and the app the plugin installed, update themselves from the releases of this repository
(**Check for Updates…** in the menu checks at once; **Install updates automatically** in **Settings › About** turns
off the automatic install). Everything below is about the app built from source.

- By itself: modularOS checks `main` (or the branch you set with `bash ~/modularos/start.sh channel set`) a minute
  after it starts and every 6 hours, builds a new version in the
  background and then shows **Restart to update** in the menu bar. It asks before it restarts. The previous version
  stays on disk: **Settings › About › Go Back…**. Turn off **Prepare updates in the background** to build only when
  you click.
- From the app: the menu bar item **Update modularOS… · N changes** appears when `main` has something new. It
  builds the new version in the background from its own copy of the code
  (`~/Library/Application Support/modularOS/update/repo`), swaps the app, and puts the old one back if
  anything fails. A stuck build is stopped after 10 minutes without output (30 minutes in total) and your current
  version stays.
- From Terminal: run `bash ~/modularos/start.sh` again. It does `git pull --ff-only` and rebuilds.
- `bash ~/modularos/start.sh channel` shows where updates come from; `channel set <owner/name> [<branch>]` changes
  it and `channel reset` goes back. It only records the choice; the next check uses it.

### Source builds signed with your Developer ID

Why: a build signed with the local certificate has no Team ID, so macOS ties every **Always Allow** in the keychain
(and the system permissions) to that one build, and after each update it asks again for every key. A build signed
with your own Developer ID keeps those answers across updates. Off unless you turn it on; it needs a
"Developer ID Application" identity in your keychain. It is still a local build: not notarized, Sparkle off. The
downloadable app from the .dmg is never replaced this way (it updates itself).

Turn it on (once):

1. `security find-identity -v -p codesigning` shows the exact name, `Developer ID Application: <name> (<TEAMID>)`.
2. `bash ~/modularos/scripts/aktualizuj.sh --developer-id "Developer ID Application: <name> (<TEAMID>)"` allows
   updates of a copy signed with exactly this identity. It writes that setting and notes the local identity of the
   installed copy (the only one a way back with `--przywroc` accepts); it builds and replaces nothing.
3. Quit modularOS, then `cd ~/modularos && scripts/zbuduj.sh --tozsamosc "Developer ID Application: <name> (<TEAMID>)" --instaluj --zmien-podpis`.
   The old app goes to `~/modularOS-kopie/` first. macOS asks for the permissions and the keys one last time.

From then on updates build, sign with the same identity and refuse a new version whose identity, Team ID or
designated requirement differs (macOS also checks that the new version meets the running app's requirement).

Go back right after the switch, before any update: `bash ~/modularos/scripts/aktualizuj.sh --przywroc` puts back
the backup signed with the local identity noted at the switch (a backup signed with any other local identity is
refused), then `bash ~/modularos/scripts/aktualizuj.sh --developer-id off`. After updates with the Developer ID,
`--przywroc` puts back the newest backup, which is the previous Developer ID version. Then go back by rebuilding:
quit modularOS, `cd ~/modularos && scripts/zbuduj.sh --instaluj --zmien-podpis` (the local identity, or
`--tozsamosc "<your local identity>"`), then `bash ~/modularos/scripts/aktualizuj.sh --developer-id off`.

## Undo and uninstall

- The installer keeps a list of everything it added and how to undo each item. In Terminal:
  `~/modularos/enabler/bin/modularos-setup ledger`.
- `~/modularos/scripts/odinstaluj.sh` removes the app: it shows the change to the Claude Code hooks (and to
  `~/.codex/hooks.json`, if there is a `~/.codex` folder), takes the modularOS entries out after you type `yes`, and
  moves the app to `~/modularOS-kopie/`, so you can move it back. Entries it cannot take out (in another Claude Code
  settings file, or in a Codex hooks file that is a link or damaged) stay: the script names each file and asks before
  it moves the app. Quit modularOS first. With `--wszystko` it also
  moves the service data (`~/.modular-context/dock/`) there.
  Deleted for good: the report files in `~/.modular-context/telemetry/` (reports not sent yet, the installation ID
  and the reports setting). For the app downloaded ready to use (`.dmg`), also its update cache and two settings: the
  consent to start its service and the choice about a build from source. If modularOS built from source on the same
  Mac still uses the report files, the update cache or the service data, they stay, and the script says so.
  Left in place: `~/.claude/mc-dock-sessions.json`, `~/.claude/mc-dock-judge/`, logs in
  `~/Library/Logs/modular-context/`, `~/Library/Application Support/moduleONE/`, the rest of the app's preferences,
  the macOS permissions you granted (System Settings › Privacy & Security), the login item, if you turned it on
  (System Settings › General › Login Items) and your notes in your vault.

### What the uninstall script does not touch

At the end `odinstaluj.sh` prints this list with the exact commands. It removes none of it on purpose: a reinstall
with the same signing identity keeps the macOS permissions, and the Tailscale entries and the pairs involve other
Macs too.

- **Multiplayer pairs.** Every Mac you paired with still lists this one. On each of them: Settings › Plugins ›
  Multiplayer, select this Mac, **remove**. The list of pairs on this Mac is in `~/.modular-context/dock/multiplayer/` (moved
  out with `--wszystko`).
- **Tailscale serve.** If you turned on Multiplayer or the phone page, Tailscale keeps forwarding to a port nothing
  listens on. Look first with `tailscale serve status`, then `tailscale serve --https=8443 off` (Multiplayer) and
  `tailscale serve --https=443 off` (phone page; skip it if you use `:443` for something else). With the Tailscale
  app only, the command is `/Applications/Tailscale.app/Contents/MacOS/Tailscale`.
- **Keychain entries.** `security delete-generic-password -s <service>` removes one entry per call; repeat it until
  it says the item could not be found. Services: `com.receptionos.moduleone.multiplayer` (Multiplayer key),
  `com.receptionos.moduleone.remote` (phone access), `com.receptionos.modularos.keys` (API keys),
  `com.receptionos.moduleone.secrets` (secrets), `com.receptionos.moduleone.telemetry` (the reports switch and the
  key that seals reports; it keeps your choice to turn reports off if you install again). The signing identity: `security delete-identity -c "modularOS
  Local Signing"` (or the name you gave with `--tozsamosc`). Keep it if you may install again: a new identity
  makes macOS ask for its permissions again.

## Plan B: build by hand

If you prefer to install the tools yourself:

- Xcode command line tools (`xcode-select --install`); the full Xcode is usually not needed (see "What you need":
  with Command Line Tools 27 or newer `scripts/zbuduj.sh` builds with an installed macOS 26 SDK, and without one it
  stops with exit code 4 and says what to install). Your own `SDKROOT` is used as is.
- Node.js 22 or later with npm, and git.
- Claude Code installed and signed in (`claude` works in Terminal).
- Optional: `gpg`, to verify the Node download signature. Without it the script skips that check; the checksum
  pinned in `apps/macos/scripts/vendor.lock` is still verified.

Then, in `~/modularos`:

```bash
scripts/zbuduj.sh --sprawdz      # checks the tools and shows the plan; changes nothing
scripts/zbuduj.sh                # builds only (the app lands in apps/macos/dist/)
scripts/zbuduj.sh --instaluj     # builds, signs and copies the app to /Applications
scripts/zbuduj.sh --testy        # also runs the full unit test suite (for development)
```

A build runs the smoke tests on the built app; the unit tests run only with `--testy`.

`--cel ~/Applications` installs into your home Applications folder instead. If an app signed with a different
certificate is already installed, the script refuses to replace it, because macOS would drop its permissions.
Pass that identity with `--tozsamosc "<name>"`, or add `--zmien-podpis` to replace it on purpose.

## Script names

Some script names are Polish, because the project started in Polish and the installer calls them by name:
`zbuduj.sh` = build, `aktualizuj.sh` = update, `odinstaluj.sh` = uninstall, `zainstaluj-wtyczke.sh` = install
the Obsidian plugin. Their flags are Polish too: `--instaluj` = install, `--sprawdz` = check only, `--tak` = yes
(skip the confirmation question), `--cel` = target folder, `--tozsamosc` = signing identity, `--zmien-podpis` =
allow a different signature, `--sterownik` = display driver, `--bez-sterownika` = build without the display driver ("Notch only").
Each script explains itself with `--help`.

## The moduleONE display (optional)

modularOS runs on its own: the widget at the top of the screen is the whole app. moduleONE is an optional 720 × 720 USB touch
display for the same board. It needs the display vendor's macOS driver, which is not part of this repository.
If you have the display and the driver package, build with:

```bash
scripts/zbuduj.sh --instaluj --sterownik <path to the driver .pkg>
```

## Known limitations

- This is early software. Expect rough edges.
- Not yet tried on a real Mac by anyone outside the automated tests: the install from the downloaded `start.sh` in
  a real Terminal window, the widget on a Mac without a notch, and approving the modularOS hooks in Codex with `/hooks`. Each of
  them is covered by tests in a sandbox only. If one of them fails for you, please open an issue.
- A build from source is not notarized: it is built and signed on your Mac with a local certificate. The Sparkle
  update channel in the code is inactive in these builds; updates come from the `main` branch of this repository
  (see "Update"). The notarized app is the one from Releases.
- Jumping from the widget to an agent opens its exact tab in Terminal.app and iTerm (through macOS Automation; iTerm is untried), its
  terminal in the optional Obsidian plugin, or its conversation in the Codex app. Other apps that host a terminal
  are only brought to the front.
- Some details in Health Check are still in Polish. The rest of the app, and the messages the installer and the
  build, update and uninstall scripts print (including `--help`), are in English. Names quoted inside those
  messages keep their Polish form: script and file names (`zaloz-vault.sh`, `ekranik-kalibracja.json`), flags and
  their values (`--bez-sterownika`, `--podpis lokalny`), internal function names in error messages, and the
  `+noc.` part of the plugin build tag. Developer-only tools (the `dockd` command line, older scripts in
  `apps/macos/scripts/`) still speak Polish.
- The moduleONE display needs a vendor driver from outside this repository.
- Multiplayer pairs your own Macs and people you trust; both Macs need Tailscale. Its plugin is on in **Settings ›
  Plugins**, and nothing listens until you turn it on in its settings (the **Settings** button next to it); see
  TESTING.md.
