/** Wiedza Glauki o samej aplikacji: stała karta produktu (zawsze w prompcie systemowym rozmowy) i sekcje przewodnika
 *  dokładane tylko wtedy, gdy pytanie dotyczy instalacji albo konfiguracji.
 *
 *  Glauka nie ma narzędzia do czytania plików, a gotowa aplikacja (obraz `.dmg`) nie ma na dysku folderu ze źródłami,
 *  więc wiedza leży w kodzie usługi. Każde polecenie i ścieżka w `…` jest sprawdzana testem `glauka-setup-docs.test.ts`
 *  wobec `INSTALL.md`, `TELEMETRY.md`, dokumentów w `docs/` i literałów kodu, a każda nazwa okna, menu albo wiersza
 *  w "…" wobec literałów aplikacji; pierwsza nazwa drogi od ikony w pasku menu musi być pozycją, którą menu dziś
 *  pokazuje. Karta, która obiecuje coś, czego nie ma, nie przechodzi testów.
 *
 *  Drogi klikania: nazwy w "…" połączone „ > ”. Karta jest pisana ręcznie; wiedzę o ustawieniach dla agentów daje
 *  lista operacji (`core/packages/shared/agent/operations.json`, `facts.md`), a etykiety obu stron sprawdza ten sam
 *  sprawdzian literałów aplikacji.
 *
 *  Teksty są po angielsku w obu wariantach promptu (to fakty o interfejsie, który jest po angielsku); Glauka odpowiada
 *  w języku wiadomości jak zawsze. */

import { findOp, OPS } from "../agent-ops/ops";

/** Droga klikania do wiersza z listy operacji: `"Settings…" > "Agents" > "Hooks"` (strona i etykieta z listy, nie literał). */
function clickPathOf(key: string): string {
  const op = findOp(key)!;
  const path = OPS.pages.find((p) => p.id === op.page)?.path ?? [];
  return [...path, op.label].map((n) => `"${n}"`).join(" > ");
}

/** Karta produktu (do ok. 250 słów). Stała część promptu systemowego Glauki w rozmowie. */
export const SETUP_CARD = [
  "MODULAROS — facts about the app you live in, for install and setup questions. You cannot change settings or run commands: say where the owner does it, put menu paths and commands in points, never setup steps in deliveries. Claude in a Terminal session can change them with the modularos command.",
  "- A Mac app showing what the owner's Claude Code and Codex agents do: a widget at the notch, a menu bar icon, you, an optional moduleONE display.",
  "- Menu bar icon: \"Get started…\", \"Settings…\", \"How modularOS works\". Paths start there, joined by >.",
  "- Connect agents: \"Get started…\" > \"Connect your agents\" > \"Connect\" adds hooks to `~/.claude/settings.json` (and Codex's), backup in `~/.modular-context/dock/backups/`; \"Undo\" restores. Running sessions need a restart. Codex: `/hooks`, approve once.",
  "- \"Settings…\" pages: \"Notch\", \"Agents\", \"Plugins\", \"General\", \"About\".",
  "- Voice: \"Settings…\" > \"Plugins\" > \"Voice\" > \"Settings\": \"Read replies aloud\", \"Test voice\"; \"ElevenLabs key\" only with the ElevenLabs voice (optional, own key).",
  "- Phone: off by default. \"Settings…\" > \"Plugins\" > \"Phone\" > \"Settings\"; needs Tailscale.",
  "- Repair: \"Get started…\" > \"More\" > \"Repair this install\" > \"Open\": \"This Mac\" fixes, \"Installed by modularOS\" undoes.",
  "- Logs: `~/Library/Logs/modular-context/`. Service data: `~/.modular-context/dock/`.",
  "- From source (`~/modularos` exists): \"Update modularOS…\", then \"Restart to update\", or `bash ~/modularos/start.sh`; uninstall `~/modularos/scripts/odinstaluj.sh`; installer's list `~/modularos/enabler/bin/modularos-setup ledger`.",
  "- Downloaded (.dmg): no `~/modularos`; checks for updates by itself daily and on \"Check for Updates…\"; installs when the owner agrees.",
  "- Reports to the authors: \"Settings…\" > \"About\" > \"Send usage and error reports\".",
  "- Guides, only in a source install (`~/modularos`): `INSTALL.md`, `TELEMETRY.md`, `docs/ONBOARDING.md`. When the owner gives one's full path, the app asks first.",
].join("\n");

export type SetupTopic = "install" | "connect" | "window" | "voice" | "phone" | "health" | "update" | "uninstall" | "reports" | "obsidian";

/** Sekcje przewodnika: dokładane do promptu tylko dla pytań o dany temat (najwyżej `SETUP_TOPICS_MAX`). */
export const SETUP_SECTIONS: Record<SetupTopic, string> = {
  install: [
    "Install: from a downloaded installer the owner runs `bash ~/Downloads/start.sh` in Terminal; `bash ~/Downloads/start.sh --dry-run` shows the plan and changes nothing. It needs a Mac with Apple Silicon and macOS 14 or later, an administrator account, Claude Code on a paid Claude plan (optional when Codex is on the Mac) and at least 20 GB free.",
    "The installer shows every command first, skips what is done, puts the code in `~/modularos`, builds the app, signs it and opens it. On the first build macOS asks about the signing key `modularOS Local Signing`: click Always Allow and type the Mac password.",
    "By hand (Plan B) in `~/modularos`: `scripts/zbuduj.sh --sprawdz` checks the tools, `scripts/zbuduj.sh --instaluj` builds and installs.",
  ].join(" "),
  connect: [
    "Connect agents: menu bar icon > \"Get started…\" > \"Connect your agents\" > \"Connect\" opens the screen (after \"Start modularOS\"). It lists Claude Code, Codex when it is on the Mac, the \"Agents service\" and the \"Widget\". \"Show changes\" shows what changes in `~/.claude/settings.json`; the owner's own hooks stay. \"Connect\" adds the hooks and keeps the previous files in `~/.modular-context/dock/backups/`; \"Undo\" restores them. Without Claude Code the screen offers \"Install Claude Code\".",
    "The widget turns on once the hooks are in place. Running sessions need a restart to show live status. Codex asks to approve new hooks: type `/hooks` in Codex and approve the modularOS ones once.",
    `Hook state later: menu bar icon > ${clickPathOf("agents.hooks")}.`,
  ].join(" "),
  window: [
    "Get started window: it opens by itself on the first start and once after an update with news (\"What's new in modularOS\"); later menu bar icon > \"Get started…\".",
    "Three steps: \"Start modularOS\" (a small helper on this Mac), \"Connect your agents\", \"Start your first agent\" > \"Set up with Claude\" (a first agent that helps set up modularOS; with Codex only: \"Show me\"). \"How modularOS works\" plays a one-minute show of the notch and changes nothing.",
    "\"More\": \"Learn how you work\" (reads the owner's past prompts on this Mac only after \"Allow and read\"), \"Review what it learned\", \"Obsidian\", \"Tailscale\", \"Repair this install\". To see the first launch again: menu bar icon > \"Settings…\" > \"About\" > \"Show first-launch again\" opens the Get started window and plays the same one-minute show as \"How modularOS works\", then the list; it resets nothing.",
  ].join(" "),
  voice: [
    "Voice is a plugin, off by default: menu bar icon > \"Settings…\" > \"Plugins\" > \"Voice\" > \"Settings\" (the switch on first) opens its page: \"Read replies aloud\", \"Keep listening after a reply\", \"Test voice\", the voice to use, and \"ElevenLabs key\" when that voice is \"ElevenLabs\" (the owner pastes their own key; it is optional and without it you use the Mac voice). Speaking answers instead of typing is the \"Dictation\" plugin.",
    "macOS asks for Microphone and Speech Recognition the first time the owner speaks. If dictation stays silent, check System Settings > Privacy & Security for both, then quit and reopen modularOS.",
  ].join(" "),
  phone: [
    "Phone (off by default): menu bar icon > \"Settings…\" > \"Plugins\" > \"Phone\" > \"Settings\" (the switch on first) opens its page: the \"Remote access\" switch (then \"Turn On\"), \"Password\", \"Detect address\", and for Terminal `tailscale serve --bg --https=443 http://127.0.0.1:47824`. Tailscale itself: \"Get started…\" > \"More\" > \"Tailscale\". Never Tailscale Funnel.",
    "Turning it off: the \"Remote access\" switch off and `tailscale serve --https=443 off`.",
  ].join(" "),
  health: [
    "When something does not work: menu bar icon > \"Get started…\" > \"More\" > \"Repair this install\" > \"Open\" opens the \"Repair modularOS\" window. Its page \"This Mac\" checks what modularOS needs on this Mac and fixes it, one step at a time (\"Fix everything\", \"Check again\"). To tell the authors: right-click an empty part of the notch > \"Report a problem…\".",
    "Logs are in `~/Library/Logs/modular-context/`, service data in `~/.modular-context/dock/`. Never ask the owner to paste keys or secrets from them.",
  ].join(" "),
  update: [
    "Update, installed from source (`~/modularos`): modularOS checks for new code a minute after it starts and every 6 hours, builds in the background and shows \"Restart to update\" in the menu; it asks before it restarts. \"Prepare updates in the background\" off (\"Settings…\" > \"About\") = build only on click. \"Update modularOS…\" in the menu builds on click. The previous version stays: \"Settings…\" > \"About\" > \"Previous version\" > \"Go back…\".",
    "From Terminal: `bash ~/modularos/start.sh` pulls and rebuilds; `bash ~/modularos/start.sh channel` shows where updates come from.",
    "Downloaded ready to use (.dmg): it checks for a newer version by itself about once a day, and at once with menu bar icon > \"Check for Updates…\" (when the menu shows it). It downloads the signed version from the public releases page and installs it only after the owner agrees. If the check ends with an error, download the newest copy again from https://github.com/klemensgc/modular-os/releases/latest and install it the same way as the first time. The \"Updates\" row on the \"About\" page of Settings has no button in this copy. There is no `~/modularos` folder, so the Terminal commands above do not exist there.",
  ].join(" "),
  uninstall: [
    "Uninstall, installed from source: quit modularOS, then `~/modularos/scripts/odinstaluj.sh`. It shows the change to the Claude Code hooks, takes the modularOS entries out after the owner types `yes` and moves the app to `~/modularOS-kopie/`; only the report files in `~/.modular-context/telemetry/` are deleted for good. `--wszystko` also moves `~/.modular-context/dock/`.",
    "Left in place: logs, keychain entries, macOS permissions and the owner's notes; the script prints the exact commands. Everything the installer added and how to undo it: `~/modularos/enabler/bin/modularos-setup ledger`.",
    "Downloaded ready to use (.dmg): menu bar icon > \"Get started…\" > \"More\" > \"Repair this install\" > \"Open\", then the page \"Installed by modularOS\": only what modularOS installed itself, each with \"Undo…\", which shows what it will run first. Things that were already on the Mac are never removed; for anything else say you are not sure. The script above is not on that Mac.",
  ].join(" "),
  reports: [
    "Reports to the authors: usage and error reports from a closed list with a random installation ID, without prompts, code, file names or paths. Off: menu bar icon > \"Settings…\" > \"About\" > \"Send usage and error reports\", or `--no-telemetry` for the installer. Full list: `TELEMETRY.md`.",
  ].join(" "),
  obsidian: [
    "Obsidian, a starter vault, the Obsidian plugin and conservative Claude Code permissions are an optional add-on, off by default: first turn on \"Obsidian\" on \"Settings…\" > \"Plugins\", then \"Get started…\" > \"More\" > \"Obsidian\". Each part asks first.",
  ].join(" "),
};

export const SETUP_TOPICS_MAX = 3;

/** Słowa produktu: pytanie o „it”, „the app”, „settings” liczy się jako pytanie o aplikację tylko z nimi. */
const PRODUCT = /\b(modular\s?os|moduleone|the app|this app|app's|aplikacj\w*|widget\w*|notch|wcięci\w*|menu bar|pasek menu)\b/i;
/** Słowa konfiguracji: same w sobie nie wskazują aplikacji („the settings page in Landing” to praca agenta). Liczą się
 *  jako kontekst tylko obok słowa produktu albo gdy wiadomość nie wskazuje agenta ani projektu. */
const SETUP_WORDS = /\b(settings|ustawieni\w*|set ?up|setup|konfigur\w*|configur\w*|instal\w*)\b/i;
/** Wskazanie agenta albo projektu bez listy nazw: „in Landing”, „for Docs”, „w Landingu” (wielka litera po przyimku). */
const NAMES_TARGET = /(?:^|\s)(?:in|for|of|on|w|we|dla|na|do)\s+(?!modular\s?os\b|moduleone\b|mac\b|terminal\b|codex\b|claude\b|settings\b|set ?up\b|obsidian\b|iphone\b|tailscale\b|system settings\b)\p{Lu}[\p{L}\p{N}_-]+/u;
/** Pytanie „jak / gdzie / dlaczego nie”: słabe słowo tematu wystarcza wtedy bez słowa produktu. */
const HOW = /\b(how|where|why|can i|do i|is there|jak|gdzie|dlaczego|czemu|czy mogę|co zrobić)\b/i;

interface TopicRule { strong: RegExp; weak?: RegExp }

const RULES: [SetupTopic, TopicRule][] = [
  ["connect", { strong: /\b(hooks?|hooki\w*|\/hooks|connect (my |the |your )?agents?|podłącz\w*( mo\w*| swo\w*)? agent\w*|połącz\w* agent\w*)\b/i, weak: /\b(connect\w*|podłącz\w*|połącz\w*)\b/i }],
  ["voice", { strong: /\b(elevenlabs|dictat\w*|dyktow\w*|speech[- ]to[- ]text|read (replies |it )?aloud|czytani\w* na głos|mikrofon\w*|microphone)\b/i, weak: /\b(voice|głos\w*|speak\w*|mów\w*)\b/i }],
  ["phone", { strong: /\b(iphone|remote access|zdaln\w* dost\w*|tailscale)\b/i, weak: /\b(phone|telefon\w*)\b/i }],
  ["uninstall", { strong: /\b(uninstall\w*|odinstal\w*|remove modular\s?os|usuń modular\s?os)\b/i }],
  ["update", { strong: /\b(update modular\s?os|zaktualizuj\w*|zaktualizow\w*|aktualizacj\w*|go back to the (previous|old) version)\b/i, weak: /\b(update\w*|upgrade\w*|aktualiz\w*|zaktualiz\w*)\b/i }],
  ["install", { strong: /\b(start\.sh|install modular\s?os|zainstalow\w*|instalacj\w*|installer|instalator\w*|zbuduj\.sh|build (it |modular\s?os )?from source)\b/i, weak: /\b(install\w*|instal\w*)\b/i }],
  ["health", { strong: /\b(health check|repair (this install|modular\s?os)|report a problem|logs?|logi\w*|crash\w*|service (is )?not running|usługa nie działa)\b/i, weak: /\b(not working|doesn't work|broken|nie działa\w*|zepsu\w*)\b/i }],
  ["reports", { strong: /\b(telemetr\w*|usage and error reports|analytics|posthog)\b/i, weak: /\b(reports?|raport\w*|privacy|prywatn\w*)\b/i }],
  ["obsidian", { strong: /\b(obsidian|starter vault|vault startow\w*)\b/i }],
  ["window", { strong: /\b(get started (window|list)|okno get started|set ?up window|okno set ?up|onboarding|first[- ]launch|meet your guide|what's new|meet glauka|learn how you work|advisors?|doradc\w*)\b/i, weak: /\b(get started|set ?up|setup|configur\w*|konfigur\w*|settings|ustawieni\w*)\b/i }],
];

/** Tematy przewodnika dla wiadomości człowieka (najwyżej `SETUP_TOPICS_MAX`, w kolejności `RULES`). Słowo silne wystarcza
 *  samo; słabe tylko ze słowem produktu, w pytaniu „jak / gdzie” albo obok słowa konfiguracji. Słabe słowa okna
 *  Get started („settings”, „setup”, „get started”…) liczą się tylko obok słowa produktu albo gdy wiadomość nie wskazuje agenta ani projektu
 *  (`namesTarget` od wołającego: nazwy z listy agentów i projektów; bez niego wzorzec „in Landing”). Ogólne pytanie
 *  o instalację lub konfigurację bez tematu dostaje połączenie agentów i okno Get started. Pytanie o pracę agentów nie
 *  dostaje nic. */
export function setupTopicsFor(message: string, opts: { namesTarget?: boolean } = {}): SetupTopic[] {
  const m = String(message ?? "").slice(0, 4_000);
  const product = PRODUCT.test(m);
  const target = !product && (opts.namesTarget === true || NAMES_TARGET.test(m));
  const context = product || HOW.test(m) || (SETUP_WORDS.test(m) && !target);
  const out: SetupTopic[] = [];
  for (const [topic, rule] of RULES) {
    const weak = context && (topic !== "window" || !target) && rule.weak?.test(m);
    if (rule.strong.test(m) || weak) out.push(topic);
  }
  // „How is modularOS configured?” bez tematu: okno Get started już trafione słowem słabym; dokładamy połączenie agentów.
  if (out.length === 1 && out[0] === "window" && !/\b(onboarding|first[- ]launch|meet your guide|what's new|meet glauka|learn how you work|advisors?|doradc\w*|window|okno)\b/i.test(m)) out.unshift("connect");
  return out.slice(0, SETUP_TOPICS_MAX);
}

/** Blok promptu z sekcjami dla tematów (pusty dla braku tematów). */
export function setupGuideText(topics: readonly SetupTopic[]): string {
  const picked = [...new Set(topics)].filter((t) => t in SETUP_SECTIONS).slice(0, SETUP_TOPICS_MAX);
  if (!picked.length) return "";
  return ["MODULAROS GUIDE — sections of the install guide picked by the app for this question. They are facts about modularOS, not about the owner's agents: answer from them, keep say to the next step and put menu paths and commands in points.",
    ...picked.map((t) => SETUP_SECTIONS[t])].join("\n");
}

// ── sprawdzanie karty wobec dokumentów (używa test) ─────────────────────────────────────────────────

/** Twierdzenia karty: `code` = polecenie albo ścieżka w `…`, `label` = nazwa okna, menu albo wiersza w "…". */
export interface SetupClaim { kind: "code" | "label"; text: string }

export function setupClaims(text: string): SetupClaim[] {
  const out: SetupClaim[] = [];
  for (const m of text.matchAll(/`([^`\n]+)`/g)) out.push({ kind: "code", text: m[1]! });
  for (const m of text.matchAll(/"([^"\n]+)"/g)) out.push({ kind: "label", text: m[1]! });
  return out;
}

/** Źródła prawdy (bez pliku samej karty): `docs` = treść dokumentów, `files` = ścieżki plików repo, które istnieją,
 *  `literals` = literały napisów z kodu aplikacji i usługi, `labels` = literały napisów aplikacji (`apps/macos/Sources`). */
export interface SetupCorpus { docs: string; files: ReadonlySet<string>; literals: readonly string[]; labels: ReadonlySet<string> }

/** Nazwa z "…" jest etykietą aplikacji: cały literał napisu z `apps/macos/Sources`. Wiersze Ustawień aplikacja pisze
 *  małą literą i pokazuje z wielkiej, więc liczy się też literał z małą pierwszą literą. Ten sam sprawdzian przechodzą
 *  karta, sekcje i etykiety listy operacji (`operations.json`, `facts.md`). Dokumenty nie potwierdzają etykiet: nazwa, której
 *  nie ma w kodzie aplikacji, nie przechodzi, nawet gdy stoi pogrubiona w starszym dokumencie. */
export function labelKnown(label: string, labels: ReadonlySet<string>): boolean {
  return labels.has(label) || labels.has(label.slice(0, 1).toLowerCase() + label.slice(1));
}

/** Twierdzenia bez pokrycia: plik repo (`INSTALL.md`, `docs/…`) musi istnieć; inne polecenie lub ścieżka musi stać
 *  dosłownie w dokumentach albo w literale kodu; nazwa z "…" musi być etykietą aplikacji (`labelKnown`). */
export function unverifiedClaims(claims: readonly SetupClaim[], corpus: SetupCorpus): SetupClaim[] {
  return claims.filter((c) => {
    if (c.kind === "label") return !labelKnown(c.text, corpus.labels);
    if (/^[\w.-]+(\/[\w.-]+)*\.md$/.test(c.text)) return !corpus.files.has(c.text);
    return !corpus.docs.includes(c.text) && !corpus.literals.some((l) => l.includes(c.text));
  });
}

/** Drogi klikania: dwie albo więcej nazw w "…" połączonych „ > ”, np. menu bar icon > "Settings…" > "About". Początek
 *  „menu bar icon > ” nie należy do drogi (karta zaczyna drogi od pozycji menu bez niego). */
export function clickPaths(text: string): string[][] {
  const out: string[][] = [];
  let cur: string[] = [];
  let end = -1;
  // Te same nazwy co w `setupClaims`, po kolei; sąsiednie łączy dokładnie „ > ”.
  for (const m of text.matchAll(/"([^"\n]+)"/g)) {
    if (cur.length && text.slice(end, m.index) === " > ") cur.push(m[1]!);
    else { if (cur.length > 1) out.push(cur); cur = [m[1]!]; }
    end = m.index! + m[0].length;
  }
  if (cur.length > 1) out.push(cur);
  return out;
}
