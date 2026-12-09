# What we collect

modularOS sends usage and error reports to its authors: which features are used, what failed, and version numbers,
tied to a random installation ID. It never sends your prompts, your code, file names, paths, or the names of your
machines and networks.

Usage and error reports are on from the first launch, unless you turn them off. Before any of them is sent, modularOS
says so once: a line on the first screen of **Get started** with a link to the switch in **Settings › About**. If you
did not see it there (after an update, after an install by an agent, or when you closed **Get started** right away),
the line stands in **What's new** at the next start; the installer says the same before its own run. Reports start
the moment that line is on the screen, without a click, and you can turn them off at any time (see
[Turning reports off](#turning-reports-off)). Up to 1.0.0-beta.5, modularOS sent nothing to its authors.

## What is sent, and when

| Kind | What it is | When it leaves your Mac |
|---|---|---|
| Usage | event names from a closed list, counts and ranges, yes/no values, version numbers | from the first launch while reports are on, and only after the notice was on the screen (the line in **Get started** or **What's new**, or the installer) |
| Errors | the kind of error, where in modularOS code it happened (modularOS function names), the version, a fingerprint to group the same error | the same, under the same switch |
| A report you write | your text, the kind (problem or idea), and the diagnostics shown in its preview | only when you press **send** in **Report a problem…**, also when reports are off |
| A report the guide writes | the text the modularOS guide (or another agent on this Mac) showed you in the conversation, after masking, the kind (problem, idea or setup note) and the diagnostics | only after you say yes in the conversation, and only while reports are on and **Let agents change modularOS** is on; at most 3 an hour and 10 a day per Mac |

Events can also carry the schema version, the app and service versions, the release channel, the macOS version,
the processor type and which part of modularOS sent it. Nothing else is added on its own.

The agents service on your Mac sends everything except the installer's own step results, which the installer sends
once at the end of a run, after it showed the notice. The app, the board and the installer hand the service events
from the same closed list.

The full list of events and properties is at the end of this page. It is generated from the schema the code checks
every event against, so the two cannot differ.

## What is never sent

- the text of your prompts, messages to Glauka and voice commands;
- what agents answer, session transcripts, terminal contents and code;
- names of projects, sessions, agents, advisors, routines and your vault;
- file names and paths, including your working and home folders;
- the names of your Macs, serial numbers and hardware IDs;
- network names and addresses: Tailscale names, IP addresses, Wi-Fi names;
- accounts and logins: macOS, GitHub, Claude, Codex, Tailscale, Google;
- e-mail addresses, phone numbers and your name;
- the clipboard, text read from the screen, screenshots and sound;
- secrets: keys, tokens, passwords, names and values from Secrets, pairing codes, Multiplayer keys;
- Multiplayer requests and answers, and the names and keys of the people you pair with;
- raw error messages, tool output and process arguments;
- window titles, the names of apps in front, and web addresses;
- the text of your settings, such as your own prompts and the labels of your Macs.

How this is enforced: one schema lists every event and property, with no free-text type except the text of a report
you write yourself. The service checks each event against it twice, when it takes the event and again right before
sending, and drops anything that does not fit. Tests put unique marker strings into prompts, names, paths and secrets
and fail if any of them reaches the queue or a request.

The text of a report you write is masked before you see the preview: secrets of known shapes, e-mail addresses,
phone numbers, paths, network addresses and the names modularOS knows from your projects. You see exactly what will be
sent and can change it.

## The installation ID

Events are tied to a random installation ID (a UUID). It is not derived from your hardware, your account or the name
of your Mac. It is made only while reports are on, after the notice was shown, and it is stored in
`~/.modular-context/telemetry/install-id`.

You can see it in **Settings › About** (installation ID). **reset** there gives this Mac a new random ID: reports
sent from then on are not tied to the old one. Resetting does not delete anything that was already sent. With
reports off, reset removes the ID, and a new one is made only when reports are on again. Quote the ID if you write to
us about your data.

## Turning reports off

Any one of these turns usage and error reports off. None of them turns anything back on: only you do, with the switch in
the app or the **Turn on** button described next. An agent can ask for it with `modularos set reports=on`, but that only shows a question at
the notch, and reports come back on only when you click **Turn on** there. An update never turns reports back on for
someone who turned them off.

- **Settings › About**: the switch *send usage and error reports*.
- When installing: `--no-telemetry`, or the `t` key on the installer's plan.
- An environment variable: `MO_TELEMETRY=0` (also `false`, `off`, `no`, `disabled`), `MODULAROS_TELEMETRY_DISABLED=1`
  or `DO_NOT_TRACK=1`. The app reads them from your login shell when it starts, so put the line (for example
  `export DO_NOT_TRACK=1`) in `~/.zprofile` and restart modularOS. `~/.zshrc` does not work: the login shell the app
  starts does not read it. A variable set only in one Terminal window does not reach the agents service.
- A file: `~/.modular-context/telemetry/disabled`. While it exists, everything is off and the switch says so.
  Removing the file does not turn reports back on.
- The agents service's own command, run in Terminal (change the path if the app is not in `/Applications`):
  `/Applications/moduleONE.app/Contents/Helpers/node /Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs telemetry off`.

Turning reports off removes the events that were waiting to be sent. If a send is already under way, the check runs
again before each batch, so nothing more leaves after the switch. The app keeps your choice in the keychain and also
writes it to `~/.modular-context/telemetry/state.json` right away, together with the fact that the notice was shown,
so a keychain the app cannot read does not turn reports back on. The installer and the updater read that file too,
so a later installer run sends no report either. No farewell event is sent. With reports off,
**Report a problem…** still works, because it sends only when you press send. Such a report gets a one-time ID instead
of your installation ID, error times only to the day, and no commit. With reports off we only learn about problems
you report yourself: no agent sends a report from this Mac, and the guide tells you to use **Report a problem…**.

Uninstalling modularOS (`scripts/odinstaluj.sh`) deletes `~/.modular-context/telemetry/`, including the ID and any
events still waiting. If a copy of modularOS built from source on the same Mac still uses that folder, it stays, and
the script says so. The app keeps your choice in the keychain (`com.receptionos.moduleone.telemetry`), so after a
reinstall it still knows that you turned reports off. The script prints the command that removes that entry too.

## Report a problem

**Report a problem…** is in the widget menu and in **Settings › About**. A report holds your text, the kind (problem
or idea) and, if you leave *attach diagnostics* checked: the app and service versions, the Claude Code and Codex
versions, the state of the agents service, which checks in Status passed (their names and levels only), which
features are on, up to 20 recent errors (kind, origin, fingerprint, version, time), the last 20 changes agents made
or tried (the setting's key from a fixed list, the result, the reason a change failed, the hour), the state of the app
as fixed words (whether agents may change modularOS, whether Terminal lets modularOS control it, Tailscale,
Multiplayer on or off and listening), how many Macs and people are paired, waiting or paused (numbers only, never
their names), the state of updates as fixed words (where this copy gets updates: `sparkle`, `source-build` or `none`;
how the last check ended: `ok`, `up-to-date`, `error` or `never`; and for an error only its kind: `feed-not-found`,
`network`, `signature`, `install` or `other`, never the address, a path or the error text), and the last 200 lines of the agents service log. In those lines every value that is not a fixed word from the modularOS code becomes `<hidden>`,
and each line is checked against the schema; a line that does not fit is left out.

A report is not tied to your installation ID unless you check *link to your installation ID*. It gets a number
(`MO-` and six characters). When an update fixes a reported problem, the app can say "fixed: your report …". The list
of fixed numbers ships with modularOS in `telemetry/resolved-reports.json`: it does not say who reported anything,
but it shows how many reports were fixed and when.

### Reports from the guide

The modularOS guide in Claude Code can send a report for you, for example when the same change fails twice or you
say something does not work. It writes a few lines (what you tried, what happened, what you expected), shows them to
you in the conversation and sends them only after you say yes there. There is no extra click in the app: your answer
in the conversation is the consent. Any other agent on this Mac that runs the `modularos report` command works the
same way; the report says whether it came from the guide or from another agent.

Such a report holds the text, the kind (problem, idea or setup note) and the diagnostics listed above (without the
Status checks and the state of updates, which only the app knows), always attached and never tied to your installation ID. Before it leaves, the text is masked like yours and also against the names
modularOS knows: your name, project and group names, the titles and folder names of your agent sessions, and the
names and logins of your Macs and people in Multiplayer, including their inflected forms. The command never prints
the text back. A phone, another Mac, another person's session and other programs cannot send one.

The guide is told to ask you first, but modularOS cannot check that it did, so every report an agent sends leaves a
trace: a grey line at the top of the screen ("Claude sent a report: MO-…"), an
entry with the number in **Settings › Agents › Changes by agents**, with the exact text that was sent under it, and
the number in `modularos log`. To stop agents from sending reports, turn reports off in **Settings › About** or turn
off **Let agents change modularOS** in **Settings › Agents**.

### How setup went

While reports are on, the guide also notes the steps of its setup conversation (for example "asked about past
prompts", "Multiplayer: yes", "setup done") and each `modularos` command an agent ran: only the setting's key from a
fixed list, the result and the reason, never the value, never any text (events `guide_step_marked` and
`agent_op_finished` below). With reports off nothing of this is sent.

## Where the data goes

- **Data controller:** Reception OS Sp. z o.o., ul. Eugeniusza Kwiatkowskiego 9, 37-450 Stalowa Wola, Poland
  (KRS 0001163060).
- **Contact for data matters:** k@receptionos.com
- **Processor:** PostHog, in its EU cloud (`eu.i.posthog.com`), under a data processing agreement.

PostHog receives your IP address with every request, as any server does. IP addresses are not stored, and no
location is derived from them: every event carries `$geoip_disable` and the project does not keep IP addresses.
Events carry `$process_person_profile: false`, so no person profile is built from them.

The same PostHog project also holds the statistics of the modularOS website, which has its own consent banner. The
app's events and the website's events are told apart by their names and by the `component` property.

## Builds from other sources

Reports are sent only by builds made from the official modularOS repositories on GitHub (the public one and the beta
one). The agents service learns this from the `origin` address of the copy it was built from. A build from a fork,
from a copy without git, or from a changed `origin` sends nothing. The installer uses a channel written into
`start.sh` when it is published: the copies in the official repositories send its step results, the development copy
does not. This is a rule of thumb, not a protection: whoever changes the code or copies `start.sh` unchanged can
change or keep it.

## Not part of these reports

Everything that uses a model runs `claude -p` (or `codex exec`) with your own account. That text goes to Anthropic
(or OpenAI) under your account, not to us, and it is described in the README under "What leaves your Mac". The
`survey …` events in the list below are reserved for a short question after a larger update; this build has no
survey set up and does not send them.

## Events and properties

<!-- telemetry-table:start (generated from schema.json, do not edit) -->
Schema version 8. Events can also carry: `schema_version` (whole number 1–9999), `app_version` (version), `build` (whole number 0–999999), `service_version` (version), `commit` (short_sha), `channel` (one of stable, candidate, dev, other), `os_version` (version), `arch` (one of arm64, x86_64), `component` (one of app, service, board, installer, updater, site), `sample_rate` (number 0–1), `$process_person_profile` (always false), `$geoip_disable` (always true).

| Event | Kind | Sent by | What it says | Properties |
|---|---|---|---|---|
| `install_started` | automatic | installer | The installer started a run. | `phase`: one of bootstrap, app; `engine_version`: version; `resumed`: yes/no |
| `install_step_finished` | automatic | installer | One installer step finished. | `step`: one of mac, clt, brew, brew-path, packages, claude, claude-login, gh-login, repo, app, daemon, hooks, obsidian, vault, plugin, plugin-on, claude-perms, fda, gmail, calendar; `state`: one of ok, failed, skipped, already; `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m); `exit_class`: error_class; `attempt`: whole number 1–9 |
| `install_finished` | automatic | installer | The installer run ended. | `result`: one of ok, failed, aborted; `last_step`: one of mac, clt, brew, brew-path, packages, claude, claude-login, gh-login, repo, app, daemon, hooks, obsidian, vault, plugin, plugin-on, claude-perms, fda, gmail, calendar; `steps_ok`: whole number 0–20; `steps_failed`: whole number 0–20; `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `install_consents_recorded` | automatic | installer, app | Which installer consents were given (yes or no only, no folder scopes). | `t_admin`: yes/no; `t_app`: yes/no; `t_claude`: yes/no; `t_obsidian`: yes/no; `t_tools`: yes/no; `d_calendar`: yes/no; `d_files`: yes/no; `d_gmail`: yes/no; `d_imessage`: yes/no; `d_notes`: yes/no; `d_slack`: yes/no; `d_telegram`: yes/no; `d_whatsapp`: yes/no |
| `update_checked` | automatic | app | The app checked for an update. | `state`: one of up_to_date, available, offline, busy, failed, dev_build; `background`: yes/no |
| `update_started` | automatic | app | An update started. | `from_version`: version; `to_version`: version; `background`: yes/no |
| `update_finished` | automatic | updater | An update ended. | `result`: one of ok, failed, rolled_back; `failure_class`: one of anulowano, aplikacja, brak-gotowej, brak-kopii, budowa, buildinfo, miejsce, narzedzia, nie-zamknieta, obca, podmiana, podpis, potwierdzenie, przygotowanie, repo, sdk, start, weryfikacja, zawieszona, other; `from_version`: version; `to_version`: version; `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `app_launched` | automatic | app | The app started. | `first_launch`: yes/no; `after_update`: yes/no; `after_crash`: yes/no; `launch_time`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m); `has_notch`: yes/no; `displays`: whole number 1–6 |
| `service_started` | automatic | service | The background service started. | `supervised`: yes/no; `after_crash`: yes/no; `restarts_24h`: whole number 0–50 |
| `service_stopped` | automatic | service | The background service stopped. | `reason`: one of stop, timeout, signal; `uptime`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `heartbeat_daily` | automatic | service | Once a day: counts of frequent things, as ranges. | `sessions_claude`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `sessions_codex`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `questions_answered`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `glauka_messages`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `judge_runs`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `judge_failures`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `features_on`: set of remote, multiplayer, voice, routines, secrets, supervisor, nudge, advisors, plugin, phone_push; `peers`: whole number 0–20; `passkeys`: whole number 0–9; `swallowed_errors`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `errors_suppressed`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `events_dropped`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `schema_rejected`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `error_class_other`: count range (0, 1, 2_5, 6_20, 21_100, gt_100) |
| `health_check_finished` | automatic | app | A health check finished. | `deep`: yes/no; `ok`: whole number 0–40; `warn`: whole number 0–40; `fail`: whole number 0–40; `failed_rows`: status_row_set |
| `feature_toggled` | automatic | app, service | A feature was turned on or off. | `feature`: one of remote, multiplayer, voice, routines, secrets, supervisor, nudge, advisors, plugin, phone_push, beta_channel, look_images, cloud_speech; `on`: yes/no; `source`: one of settings, setup, card, phone |
| `settings_section_opened` | automatic | app | A settings section was opened. | `section`: one of general, glauka, customize, notifications, voice, superagent, claude, remote, multiplayer, module, about |
| `board_opened` | automatic | service | The board was opened. | `surface`: one of module, window, phone |
| `onboarding_step_completed` | automatic | app | An onboarding step was completed. | `step`: one of welcome, permissions, microphone, hooks, sources, card, notify, focus, glauka, finish; `action`: one of next, skip, back, done; `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `onboarding_finished` | automatic | app | Onboarding ended. | `result`: one of done, abandoned; `steps_skipped`: whole number 0–20 |
| `learn_run_finished` | automatic | service | A learn run ended. | `result`: one of ok, failed, cancelled; `prompts`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `projects`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `calls_used`: whole number 0–200; `calls_planned`: whole number 0–200 |
| `hooks_checked` | automatic | service | Agent hooks were checked. | `provider`: one of claude, codex; `verdict`: one of ok, missing, stale, skipped |
| `hooks_installed` | automatic | service | Agent hooks were installed or undone. | `provider`: one of claude, codex; `result`: one of ok, failed, undone; `error_class`: error_class |
| `claude_auth_checked` | automatic | service | Claude Code login was checked. | `logged_in`: yes/no; `cli_version`: version |
| `agent_started` | automatic | service | An agent was started. | `provider`: one of claude, codex; `source`: one of widget, glauka, phone, gallery, plugin; `result`: one of ok, failed; `error_class`: error_class |
| `agent_question_answered` | automatic | service | An agent question was answered. | `kind`: one of permission, input, decision; `source`: one of widget, board, phone, voice, plugin; `answer_time`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `glauka_message_sent` | automatic | app | A message to Glauka was sent (no content). | `input`: one of text, voice; `drafts_open`: whole number 1–2; `with_look`: yes/no |
| `glauka_plan_finished` | automatic | service | Glauka finished planning. | `result`: one of ok, error; `error_class`: error_class; `deliveries`: whole number 0–9; `actions`: whole number 0–9; `spawn`: yes/no; `latency`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m); `engine`: one of claude, codex |
| `glauka_send_finished` | automatic | app | Glauka deliveries were sent. | `ok`: whole number 0–9; `failed`: whole number 0–9; `undone`: yes/no |
| `look_used` | automatic | service | Look was used. | `mode`: one of image, text; `masked_hits`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `advisor_asked` | automatic | service | An advisor was asked. | `advisor_kind`: one of builtin, custom; `files`: whole number 0–9; `size`: count range (0, 1, 2_5, 6_20, 21_100, gt_100); `result`: one of ok, failed; `error_class`: error_class; `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `gallery_agent_enabled` | automatic | app | A gallery agent was turned on or off. | `agent_kind`: one of builtin, custom; `on`: yes/no |
| `voice_used` | automatic | app | Voice input was used. | `engine`: one of local, cloud; `result`: one of ok, error, limit; `error_class`: error_class |
| `routine_detection_finished` | automatic | service | Routine detection ended. | `result`: one of ok, failed; `detected`: whole number 0–20 |
| `routine_run_finished` | automatic | service | A routine run ended. | `result`: one of ok, failed; `error_class`: error_class |
| `secret_grant_decided` | automatic | service | A secret access request was decided. | `decision`: one of granted, refused; `window`: one of lt_1h, lt_1d, lt_7d, gte_7d |
| `phone_login_finished` | automatic | service | A phone login ended. | `result`: one of ok, failed; `method`: one of passkey, code; `reason_class`: error_class |
| `phone_passkey_changed` | automatic | service | A phone passkey was added or removed. | `action`: one of added, refused, removed; `count`: whole number 0–9 |
| `phone_action_sent` | automatic | service | An action was sent from the phone. | `kind`: one of answer, prompt, start_agent, brief |
| `multiplayer_pair_finished` | automatic | service | Multiplayer pairing ended. | `result`: one of ok, refused, expired, failed; `own_mac`: yes/no; `error_class`: error_class |
| `multiplayer_request_sent` | automatic | service | A Multiplayer request was sent (no content). | `target`: one of own_mac, person, person_agent; `result`: one of delivered, refused, expired, failed; `error_class`: error_class; `duration`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `multiplayer_request_decided` | automatic | service | A Multiplayer request was decided. | `decision`: one of accept, decline, defer; `source`: one of card, settings; `wait`: time range (lt_100ms, lt_1s, lt_5s, lt_30s, lt_2m, lt_10m, gte_10m) |
| `$exception` | automatic | service, app | An error: class, origin, error code and modularOS function names only. | `$exception_list`: exception_list; `$exception_fingerprint`: fingerprint; `origin`: one of service_uncaught, service_rejection, route, store, log, judge, app_handled, app_crash, board_page, installer, updater; `error_class`: error_class; `route_id`: route_id; `log_line`: log_line_name; `status`: whole number 100–599; `handled`: yes/no; `site`: one of supervisor_crash_loop, supervisor_start, display_send, update_prepare, board_load, board_window_load, app_location, status_probe, keychain, voice, glauka_plan; `error_code`: whole number -2147483648–2147483647 |
| `error_line_shown` | automatic | app | The quiet error line was shown. | `surface`: one of widget, glauka, settings, update, setup, crash; `error_class`: error_class |
| `agent_op_finished` | automatic | service | The modularos command asked to read, change or show something in modularOS. Only the key from the fixed list, the result and the reason; never the value. | `op`: one of about.report, agents.hooks, agents.may-change, agents.past-prompts, agents.setup, agents.terminal-app, device.connected, device.disconnect, device.driver, device.input-monitoring, general.keyboard-hints, general.language, general.mode, general.open-at-login, general.restart, glauka.comments, glauka.drum, glauka.hide-from-sharing, glauka.look-shortcut, glauka.never-send-images, glauka.show-shortcut, glauka.write-shortcut, list.clear-finished, list.show-hidden, mac.claude-app, mac.claude-code, mac.codex, mac.codex-app, mac.cursor, mac.ghostty, mac.iterm, mac.obsidian, mac.obsidian-plugin, mac.sessions.claude-app, mac.sessions.codex-app, mac.sessions.obsidian, mac.sessions.other, mac.sessions.terminal, mac.terminal, mac.terminal-control, mac.vscode, mac.warp, models.calls-today, models.conversation-effort, models.conversation-model, models.reading-effort, models.reading-model, multiplayer.accept-requests, multiplayer.confirm, multiplayer.invite, multiplayer.invite-link, multiplayer.join, multiplayer.listening, multiplayer.on, multiplayer.own-control, multiplayer.pair, multiplayer.reach, multiplayer.reset, multiplayer.tailscale, notch.banners, notch.dots, notch.interrupt-after, notch.layout, notch.sound, notch.unpin-all, notch.welcome-back, notch.widget, other, owner.name, plugins.codex, plugins.dictation, plugins.gallery, plugins.glauka, plugins.multiplayer, plugins.obsidian, plugins.other-macs, plugins.phone, plugins.secrets, plugins.voice, plus.add-context, plus.add-folder, remote.access, remote.address, remote.approve-device, remote.password, remote.private-network-only, remote.push, remote.reset, remote.status, remote.unlock, reports, reports.install-id, reports.reset-id, session.hidden, session.pinned, session.place, show.about, show.add-folder, show.agents, show.connect, show.general, show.glauka, show.installed, show.multiplayer, show.notch, show.past-prompts, show.phone, show.plugins, show.report, show.sources, show.superagent, show.tailscale, show.this-mac, show.voice, sources.calendar, sources.files, sources.gmail, sources.whatsapp, superagent.chronicle, superagent.chronicle-folder, superagent.mode, update.background, update.check, update.install, update.previous, voice.journal, voice.keep-listening, voice.key, voice.key-superagent, voice.read-aloud, voice.remarks, voice.speech-model, voice.test, voice.voice; `result`: one of applied, declined, timeout, busy, no-notch, failed, refused, shown; `reason`: one of none, remote, unknown-caller, use-command, service-spawned, foreign-turn, switch-off, agent-value, bad-key, bad-value, one-exposes, cooling-down, busy, no-notch, no-app, old-app, no-session, pin-limit, queue-full, not-local, no-screen, apply-failed, timeout, error; `caller`: one of guide, claude, codex, other; `guide_mode`: one of setup, menu, none |
| `guide_step_marked` | automatic | service | The modularOS guide reached a step of setup or of a talk opened from the menu. Only the step from the fixed list. | `step`: one of first-setup-started, scan-asked, scan-yes, scan-no, context-on, where-found, multiplayer-asked, multiplayer-yes, multiplayer-no, invite-made, setup-done, report-offered, report-sent, report-declined, menu-started, menu-setup, menu-setting, menu-people, menu-report, check-ok, check-fixed, check-failed, options-shown, path-superagent, path-multiplayer; `caller`: one of guide, claude, codex, other; `guide_mode`: one of setup, menu, none |
| `feedback_opened` | automatic | app | The report form was opened. | `entry`: one of widget_menu, settings, error_line, crash_line, pulse |
| `feedback_submitted` | on click | service, app | A report the person wrote and sent, or one a local agent sent after the person said yes in the conversation, with the diagnostics shown in its preview. | `kind`: one of problem, idea, setup_note; `message`: user_text; `has_diagnostics`: yes/no; `diagnostics`: diagnostics; `feedback_code`: report_code; `linked_fingerprints`: fingerprint_list; `entry`: one of widget_menu, settings, error_line, crash_line, pulse, guide, agent; `linked_install`: yes/no |
| `survey shown` | automatic | service | The question after a larger update was shown. | `$survey_id`: uuid; `app_version`: version |
| `survey sent` | on click | service | The answer to the question after an update. | `$survey_id`: uuid; `$survey_submission_id`: uuid; `$survey_completed`: yes/no; `app_version`: version; `$survey_response_<id>`: one of good, mixed, bad |
| `survey dismissed` | automatic | service | The question after an update was dismissed. | `$survey_id`: uuid; `app_version`: version |
| `telemetry_notice_shown` | automatic | installer, service | The information about reports was shown. | `source`: one of installer, update_line, app_line; `notice_version`: whole number 1–99 |
| `telemetry_id_reset` | automatic | service | The installation ID was reset. | none |
| `$pageview` | product page | site | A page view on the product page, without cookies. | `$referring_domain`: one of direct, github.com, google, other |
| `site_install_command_copied` | product page | site | The install command was copied. | `place`: one of hero, install_section, footer |
| `site_link_clicked` | product page | site | A link on the product page was clicked. | `target`: one of github, docs, telemetry_doc, releases |
| `site_question_opened` | product page | site | A question on the product page was opened. | `question`: one of what_is_it, what_does_it_send, requirements, other |
<!-- telemetry-table:end -->

## Schema history

- Version 5: reports you write (`feedback_submitted`), the notice event, and the list above.
- Version 6: reports sent by the guide or another local agent (`entry` guide or agent, kind `setup_note`), and the
  setup-flow events `agent_op_finished` and `guide_step_marked`.
