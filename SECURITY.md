# Security policy

## Reporting a vulnerability

Please report security issues privately through GitHub, with the form of this repository:
<https://github.com/klemensgc/modular-os/security/advisories/new> (**Report a vulnerability**, a private security
advisory). Don't open a public issue for a security problem.

Describe the problem, how to reproduce it, and which version you used (the **Version …** line in the menu bar icon menu, or the top of **Settings…**). We will
reply in the advisory.

## What agents may change

Claude can read and change every setting of modularOS with the command that comes with the app, `modularos`. Your
consent is the **Allow** card of the agent's own program: Claude Code asks before it runs the command, as it does for
any command. Changes that open your Mac to other people or devices (for example remote access, Phone, Multiplayer and its invite
links, Secrets, Glauka, sending pictures to a model, the cloud voice, usage reports, the sources of your vault,
turning the notch widget off) also need one click on modularOS's own question at the top of the screen. That
question comes in every agent mode, and without a click within 120 seconds nothing changes. Consent to read your
past prompts is given only in the modularOS window.

Some things only you can do; for those, the command can at most open the right window (`modularos show SCREEN`):
reading your past prompts, accepting an invite and confirming a pair, approving a device, the remote access address
and password, the superagent mode, the chronicle folder, removing the hooks or what modularOS installed, macOS
permissions, your administrator password and signing in to Tailscale. Giving someone a role in Multiplayer, and the
actions on one person there, are not in the command at all.

The command never prints a key, a password, an invite link or a token; it says only whether one is set. For the file
**What your superagent knows** it gives only its state (missing, empty, has notes or skipped), its size and the days
since it changed, never its text. The superagent in **+** sends that file to the model only when you tick **Add
context from my other agents** and click **Prepare**, masked first; your guide in Claude Code reads it only when you
ask it to open or edit the file. It prints
your name only for `modularos get owner.name`. It never starts modularOS, its service or an agent. Prompts that came
from your phone, another Mac or another person in Multiplayer cannot use it, not even to read, until you type on
this Mac again. Agents that modularOS started itself cannot use it either. **Settings… › Agents** › **Let agents
change modularOS** stops every change and every `modularos show`.

### Where the line is

The question at the top of the screen protects the command. It does not protect your Mac from an agent that can run
any command in a shell. An agent you let run other commands can change modularOS the way you could by hand, without
the command:

- the widget settings file, `~/.modular-context/dock/widget-settings.json`;
- `defaults write` on the app's own settings, including the plugin switches and **Let agents change modularOS**;
- `dockd config` while the agents service is stopped;
- `modularos-setup consent set`: turning a source on is refused when an agent runs it, but that check is a rule of
  thumb, and the file it writes can also be changed directly.

In a mode where Claude Code does not ask for permission, ordinary settings change without any click. Only the changes
that open your Mac to others still wait for the question at the top of the screen. The guide from **Set up with
Claude** starts in Claude Code's auto mode, so its setting changes do not go through the **Allow** card: the limits
there are the app's question for changes that open your Mac, your consent to past prompts in the app's window, and the
guide folder's guard below. You still see every change: a grey
line at the notch, **Changes by agents** in **Settings… › Agents**, and `modularos log`. That list records; it blocks
nothing.

A report to the modularOS team (`modularos report`) is the one thing the command sends out without a click in the
app: the guide shows you the text in the conversation and sends it after you say yes. In the guide's auto mode your
answer in the conversation is the only consent, so a text the agent read elsewhere could talk it into sending a
report. The limits are: only an agent session on this Mac, only while usage reports and **Let agents change
modularOS** are on, at most 3 reports an hour and 10 a day, the text masked against secrets, paths, addresses and the
names modularOS knows, and a trace of every report (a grey line at the notch, **Changes by agents** with the text that
was sent, and `modularos log`). The command never prints the text back. In the guide folder, `modularos report`
does not ask a second time in Claude Code after your yes in the conversation; `set`, `do` and `show` still ask.
Because it does not ask, modularOS refuses a report text with any sign the shell would expand or interpret, so a
report cannot carry the value of a variable or a file: only letters, digits, spaces and `. , : - _ / % + @`.

A prompt from your phone, another Mac or another person cannot use the command, but its text stays in the agent's
conversation. A later turn that you type on this Mac can still act on what that text asked for.

The rule "who runs the command" is a rule of thumb of the agents service: it looks at the processes around the
command to tell a person in a terminal from an agent. The hard line is the click in the app, for the changes that open
your Mac to others. Known ways around the rule of thumb:

- a process left behind by an agent can look like a person in a terminal, for example with a login shell name or a
  folder named like a terminal app;
- such a process can also start a shell through `script` or a similar program that gives it a terminal, and then it
  looks like a person typing in Terminal;
- an AI assistant built into an editor or IDE that modularOS does not recognise as an agent counts as a person;
- `defaults write` on the app's keys turns **Let agents change modularOS** on without your click and clears the
  7 quiet days after **Not now** in the window for past prompts;
- a background job under an agent can, after the agent's turn ends, clear the mark that a prompt came from elsewhere;
- in the folder `modularOS-guide`, the families of commands named in its Claude Code settings are refused, and a
  hook in that folder's settings makes modularOS refuse, before it runs and in every permission mode, any command
  through Claude Code's Bash tool other than one plain `modularos` command or the notes helper (no brackets,
  substitutions, redirections or chained commands), and every use of its Monitor tool. The hook watches only those two
  tools. The hook needs the agents service: while the service is not
  running, Claude Code runs the command without it, and only the refused families and Claude Code's own checks remain.

None of these skips the click in the app for a change that opens your Mac to others, and none of them gives consent
to read your past prompts: that consent is given only in the modularOS window.

## Scope

Things we especially want to hear about:

- the agents service (`dockd`) accepting requests from anything other than the local app and your own terminal
  sessions (it listens on `127.0.0.1:47823`),
- a change that opens your Mac to others happening without your click on modularOS's question,
- the `modularos` command printing a key, password, invite link or token, or working for a prompt from a phone,
  another Mac or another person,
- the hooks or the installer running commands you did not approve,
- secrets, tokens or file contents ending up in logs or in the Health Check report.

## Supported versions

Only the latest release, and the latest commit on `main` for builds from source, get fixes.

When you report a problem, you can attach a report: click the menu bar icon, open **Get started…**, then **This Mac**
› **Copy report**. The report replaces your home folder and user name and removes tokens, but read it before you send
it. Never attach session files, prompts or keys.
