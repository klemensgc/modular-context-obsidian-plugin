// Wszystkie zdania polecenia `modularos` (jedyne miejsce tekstów, na wzór src/mo/messages.ts). Pisane do agenta:
// każde zdanie na stderr to `modularos: <zdanie>` i `next: <krok>`. Zdania niosą wyłącznie klucze, ekrany i ścieżki
// Settings z listy operacji; nigdy wartości, nazw projektów, imion ani argumentów spoza listy.
import { findOp, OPS } from "../agent-ops/ops";
import { pagePath as listPagePath, rowPath } from "../agent-ops/render";
import type { AgentCause, AgentOp, AgentOpsList, AgentRefusal } from "../agent-ops/wire";

export interface Say { sentence: string; next: string }

/** Dwie linie stderr. */
export function said(s: Say): string {
  return `modularos: ${s.sentence}\nnext: ${s.next}\n`;
}

const SAFE_ARG_RE = /^[a-z][a-z0-9.-]{0,63}$/;
/** Argument wołającego w zdaniu: tylko gdy wygląda jak klucz z listy, inaczej opis. */
export function arg(s: string | undefined, fallback = "that key"): string {
  return s !== undefined && SAFE_ARG_RE.test(s) ? s : fallback;
}

/** Drogi do stron i wierszy z listy operacji (agent-ops/render.ts): jedyne źródło dróg w zdaniach polecenia. */
export const pagePath = (id: string, list: AgentOpsList = OPS): string => listPagePath(list, id);
export const where = (list: AgentOpsList, op: AgentOp): string => rowPath(list, op);

/** Krok dla człowieka: wiersz w aplikacji albo, gdy okno go nie ma (`noRow`), prawdziwa droga z listy. */
function personChanges(list: AgentOpsList, op: AgentOp): string {
  return op.noRow ? `there is no row for ${op.key} in the Settings window. ${op.noRow}` : `the person changes it in ${where(list, op)}.`;
}

/** Droga wiersza operacji z listy (zdania stałe poniżej). */
function rowOf(key: string): string {
  const op = findOp(key);
  return op ? where(OPS, op) : pagePath("agents");
}

function allowed(op: AgentOp): string {
  if (op.type === "enum") return `use one of: ${(op.values ?? []).join(", ")}.`;
  if (op.type === "int") {
    const from = op.min !== undefined ? ` from ${op.min}` : "";
    const to = op.max !== undefined ? ` to ${op.max}` : "";
    return `use a whole number${from}${to}.`;
  }
  return `use plain text of up to ${op.max ?? 200} characters, without line breaks.`;
}

const ASK_SECONDS = 120;

export const M = {
  // ── stdout ──
  asked: () => `asked: modularOS shows a question at the top of the screen. Waiting up to ${ASK_SECONDS} s.`,

  // ── użycie (kod 2) ──
  usage: (): Say => ({ sentence: "this is not a modularos command.", next: "run modularos guide." }),
  unknownCommand: (cmd: string): Say => ({ sentence: `there is no command named ${arg(cmd, "like that")}.`, next: "run modularos guide." }),
  needKeys: (): Say => ({ sentence: "name at least one key.", next: "run modularos list to see the keys." }),
  tooManyKeys: (n: number): Say => ({ sentence: `get reads up to ${n} keys at once.`, next: "split the keys into several get commands." }),
  unknownPage: (page: string): Say => ({ sentence: `there is no page named ${arg(page, "like that")}.`, next: "run modularos guide to see the pages." }),
  unknownKey: (key?: string): Say => ({ sentence: `there is no setting named ${arg(key)}.`, next: "run modularos list to see the keys." }),
  unknownAction: (key: string): Say => ({ sentence: `there is no action named ${arg(key, "like that")}.`, next: "run modularos guide to see the actions." }),
  unknownScreen: (screen: string): Say => ({ sentence: `there is no screen named ${arg(screen, "like that")}.`, next: "run modularos guide to see the screens." }),
  /** `show add-folder` z czymkolwiek po nazwie ekranu: folder wybiera człowiek w oknie, ścieżki polecenie nie przyjmuje. */
  addFolderTakesNoPath: (): Say => ({
    sentence: "the person picks the folder in the macOS window, so show add-folder takes no path.",
    next: "run modularos show add-folder.",
  }),
  badPairs: (): Say => ({ sentence: "set takes KEY=VALUE pairs.", next: "run modularos set KEY=VALUE, for example modularos set notch.sound=off." }),
  pairCount: (max: number): Say => ({ sentence: `set takes one to ${max} KEY=VALUE pairs, each key once.`, next: "split the changes into several set commands." }),
  isAction: (key: string): Say => ({ sentence: `${key} is an action, not a setting.`, next: `run modularos do ${key}.` }),
  notAction: (key: string): Say => ({ sentence: `${key} is a setting, not an action.`, next: `run modularos set ${key}=VALUE.` }),
  personOnly: (key: string, screen: string): Say => ({
    sentence: `only the person can change ${key}.`, next: `run modularos show ${screen} and tell the person what to change.`,
  }),
  secret: (list: AgentOpsList, op: AgentOp): Say => ({
    sentence: `${op.key} is secret, so the command only says whether it is set.`, next: personChanges(list, op),
  }),
  readOnly: (list: AgentOpsList, op: AgentOp): Say => ({ sentence: `${op.key} can only be read.`, next: personChanges(list, op) }),
  badValue: (op: AgentOp): Say => ({ sentence: `${op.key} cannot be set to that value.`, next: allowed(op) }),
  agentValue: (list: AgentOpsList, op?: AgentOp): Say => op
    ? { sentence: `an agent may only set ${op.key} to ${(op.agentValues ?? []).join(" or ")}.`, next: personChanges(list, op) }
    : { sentence: "an agent may not set that value.", next: "tell the person which setting to change in modularOS." },
  oneExposes: (key?: string, value?: string): Say => ({
    sentence: `${arg(key, "one of these changes")} needs the person's click in modularOS, so it goes alone.`,
    next: `run modularos set ${arg(key, "KEY")}=${value !== undefined ? arg(value, "VALUE") : "VALUE"} by itself, then set the rest.`,
  }),

  // ── odmowy usługi (kod 3, 2 albo 6) ──
  refusal: (r: AgentRefusal): Say => REFUSALS[r],

  // ── wyniki zmiany ──
  timeout: (): Say => ({
    sentence: "no one clicked the question in modularOS. Nothing changed. Ask the person before trying again.",
    next: "ask the person in this conversation whether they want this change.",
  }),
  declined: (): Say => ({
    sentence: "the person clicked Not now. Do not ask again for 10 minutes.",
    next: "carry on without this change.",
  }),
  busy: (): Say => ({ sentence: "modularOS is already asking the person something.", next: "wait until the person answers, then run the command once more." }),
  noNotch: (list: AgentOpsList, op?: AgentOp): Say => ({
    sentence: "the widget at the top of the screen is off, so modularOS cannot ask the person.",
    next: op ? `the person turns on ${where(list, op)}.` : `the person turns on the widget in ${pagePath("notch", list)}.`,
  }),
  failed: (): Say => ({ sentence: "modularOS could not make the change.", next: "tell the person what you tried." }),
  /** `failed` z przyczyną z zamkniętej listy: jedno prawdziwe zdanie i krok z istniejącą drogą (ekran `show`). */
  failedBecause: (cause: AgentCause, list: AgentOpsList, op?: AgentOp): Say => CAUSES[cause](list, op),
  showDeclined: (): Say => ({ sentence: "modularOS did not open the screen.", next: "tell the person where to find it in modularOS." }),
  /** Linia `next:` pod wartością z wcześniejszego sprawdzenia (`checked: earlier`). */
  checkAgain: (key: string): string => `wait a few seconds, then run modularos get ${key} again.`,
  /** `show past-prompts`, gdy aplikacja otworzyła to okno mniej niż 10 minut temu: człowiek mógł jeszcze nie zdecydować. */
  pastPromptsOpenedRecently: (): Say => ({
    sentence: "modularOS opened this window a few minutes ago; the person may still be deciding.",
    next: "wait for the person, then run modularos get agents.past-prompts.",
  }),
  /** `show` ponad limit usługi (trzy ekrany na minutę, wszyscy wołający razem). */
  showPerMinute: (): Say => ({
    sentence: "agents asked modularOS to open three screens in the last minute, so it did not open another one.",
    next: "wait a minute, then run the command once more.",
  }),
  /** `show past-prompts` po „Not now” człowieka w oknie (aplikacja odmawia wtedy przez 7 dni): decyzja, nie błąd. */
  pastPromptsNotNow: (): Say => ({
    sentence: "the person chose Not now; do not bring it up again.",
    next: "carry on without past prompts.",
  }),
  noReply: (): Say => ({
    sentence: "modularOS did not answer in time.",
    next: "run modularos log to see whether anything changed, and ask the person before trying again.",
  }),

  // ── `report` i `mark` ──
  reportUsage: (): Say => ({
    sentence: "report takes --kind problem, idea or setup-note and the text on stdin or as one quoted argument.",
    next: "run modularos report --kind problem \"what you tried, what happened, what you expected\".",
  }),
  reportEmpty: (): Say => ({ sentence: "the report has no text.", next: "write what you tried, what happened and what you expected, then run it again." }),
  reportTooLong: (max: number): Say => ({ sentence: `a report has at most ${max} characters.`, next: "shorten it to the steps and the result, then run it again." }),
  unknownStep: (step: string): Say => ({ sentence: `there is no guide step named ${arg(step, "like that")}.`, next: "run modularos guide to see the steps." }),
  reportNotSent: (): Say => ({ sentence: "modularOS did not send the report.", next: "tell the person; they can send it themselves with \"Report a problem…\" in modularOS." }),

  // ── usługa albo aplikacja niedostępna (kod 6) ──
  notRunning: (): Say => ({ sentence: "modularOS is not running.", next: "ask the person to open modularOS from Applications." }),
  starting: (): Say => ({ sentence: "modularOS is starting or does not answer.", next: "wait a few seconds, then run modularos status once." }),
  foreign: (): Say => ({
    sentence: "the modularOS service on this Mac does not belong to this modularOS.",
    next: "ask the person to click Quit in the modularOS menu, then open modularOS from Applications.",
  }),
  // Usługa bez tras `/api/agent/*` (starsza od polecenia) albo z odmową spoza listy klas: inna wersja niż polecenie.
  needsRestart: (): Say => ({
    sentence: "modularOS needs a restart or an update for the modularos command.",
    next: "ask the person to click Quit in the modularOS menu, then open modularOS from Applications.",
  }),
  sandboxed: (): Say => ({
    sentence: "Codex's sandbox blocked the connection to modularOS.",
    next: "ask the person to approve running modularos outside the sandbox, then run the same command again.",
  }),

  // ── inne (kod 1) ──
  unexpected: (): Say => ({ sentence: "modularOS gave an answer this command does not understand.", next: "tell the person what you tried." }),

  // ── stderr `status` ──
  /** Polecenie szuka usługi poza domyślnym miejscem (MC_DOCK_DIR / MC_DOCK_PORT); bez ścieżki i portu. */
  otherLocation: () => "note: using a non-default modularOS service location.",
} as const;

const REFUSALS: Record<AgentRefusal, Say> = {
  "remote": { sentence: "this request did not come from this Mac, so modularOS did not change anything.", next: "ask the person to type the request on this Mac." },
  "unknown-caller": { sentence: "modularOS could not tell who is asking.", next: "open the Terminal app and run it there, or ask your agent to run it." },
  "use-command": { sentence: "modularOS accepts this only from the modularos command that came with it.", next: "run modularos by its name, as modularos guide says." },
  "service-spawned": { sentence: "agents that modularOS started itself cannot use this command.", next: "tell the person to ask in their own Claude or Codex session." },
  "foreign-turn": {
    sentence: "this request came from a phone, another Mac or another person's message, so modularOS did not change anything.",
    next: "ask the person to type the request on this Mac.",
  },
  "switch-off": {
    sentence: "agents may not change modularOS on this Mac right now.",
    next: `the person can turn it on in ${rowOf("agents.may-change")}.`,
  },
  "agent-value": { sentence: "an agent may not set that value.", next: "tell the person which setting to change in modularOS." },
  "bad-key": { sentence: "modularOS does not know that key.", next: "run modularos list to see the keys." },
  "bad-value": { sentence: "modularOS does not accept that value.", next: "run modularos guide to see the allowed values." },
  "one-exposes": { sentence: "a change that needs the person's click goes alone.", next: "run that change in its own set command, then set the rest." },
  "cooling-down": { sentence: "the person clicked Not now a few minutes ago. Do not ask again for 10 minutes.", next: "carry on without this change." },
  "busy": { sentence: "modularOS is already asking the person something.", next: "wait until the person answers, then run the command once more." },
  "no-notch": {
    sentence: "the widget at the top of the screen is off, so modularOS cannot ask the person.",
    next: `the person turns on the widget in ${pagePath("notch")}.`,
  },
  "no-app": { sentence: "modularOS is not open, so nothing can be read or changed.", next: "ask the person to open modularOS from Applications." },
  "old-app": { sentence: "this modularOS is too old for the modularos command.", next: `ask the person to update modularOS in ${pagePath("about")}.` },
  "no-session": {
    sentence: "session keys act only on the agent session that runs the command, and modularOS found none here.",
    next: "run the command from your Claude or Codex session; the person changes the list in modularOS.",
  },
  "pin-limit": { sentence: "the pinned list is full, so this session was not pinned.", next: "carry on, or ask the person to unpin a session in modularOS." },
  "reports-off": {
    sentence: "usage reports are off on this Mac, so an agent may not send a report from it.",
    next: `the person can send it themselves: right-click the dots at the top of the screen and choose "Report a problem…", or ${rowOf("about.report")}.`,
  },
  "reports-inactive": {
    sentence: "this build of modularOS sends nothing, so no report can be sent from it.",
    next: "tell the person the report was not sent; \"Report a problem…\" in this build does not send either, it only copies the text and the diagnostics to the clipboard.",
  },
  "reports-not-ready": {
    sentence: "modularOS is not ready to send reports yet, so nothing was sent.",
    next: "try again in a moment. If it is refused again, the person can send it themselves: right-click the dots at the top of the screen and choose \"Report a problem…\".",
  },
  "report-limit": {
    sentence: "agents already sent 3 reports this hour or 10 today from this Mac.",
    next: "do not send it now; the person can send it themselves with \"Report a problem…\" in modularOS.",
  },
};

/** Ręczna droga dla człowieka: ekran operacji, gdy ma wiersz w aplikacji; inaczej zgłoszenie problemu. */
function byHand(list: AgentOpsList, op?: AgentOp): string {
  if (op && !op.noRow && (op.rows ?? []).length && list.screens.some((s) => s.id === op.page)) {
    return `run modularos show ${op.page} so the person can change "${op.label}" by hand, and offer to report the problem with modularos show report.`;
  }
  return "tell the person what you tried and offer to report the problem with modularos show report.";
}

/** Zdanie i krok dla każdej przyczyny `failed` (`AGENT_CAUSES`). Bez wartości, nazw i ścieżek spoza listy operacji. */
const CAUSES: Readonly<Record<AgentCause, (list: AgentOpsList, op?: AgentOp) => Say>> = Object.freeze({
  "not-confirmed": (l: AgentOpsList, op?: AgentOp) => ({
    sentence: "modularOS made the change but could not confirm it, so it undid it. This is a modularOS problem, not the person's mistake.",
    next: byHand(l, op),
  }),
  "apply-error": (l: AgentOpsList, op?: AgentOp) => ({ sentence: "modularOS hit an error while making the change, so nothing changed.", next: byHand(l, op) }),
  "keychain-waiting": (_l: AgentOpsList, op?: AgentOp) => ({
    sentence: "macOS is still waiting for the person to answer a keychain window. The change finishes after they allow it; nothing was undone.",
    next: `ask the person to answer the macOS keychain window, then run modularos get ${op?.key ?? "multiplayer.on"}.`,
  }),
  "keychain-denied": (l: AgentOpsList, op?: AgentOp) => ({
    sentence: "macOS did not let modularOS read the keychain, so this is not on yet; it turns on once modularOS can read it.",
    next: byHand(l, op),
  }),
  "service-refused": (l: AgentOpsList, op?: AgentOp) => ({
    sentence: "the modularOS background service did not accept the change, so nothing changed.", next: byHand(l, op),
  }),
  "plugin-off": () => ({
    sentence: "the plugin this belongs to is off, so nothing changed.",
    next: "run modularos show plugins and ask the person whether they want to turn the plugin on.",
  }),
  "not-available": (_l: AgentOpsList, op?: AgentOp) => ({
    sentence: "this is not available on this Mac right now, so nothing changed.",
    // Multiplayer: człowiek włącza i ustawia go na stronie Multiplayera (Tailscale, przełącznik), więc „carry on” byłoby
    // złą wskazówką.
    next: op && op.key.startsWith("multiplayer.")
      ? `run modularos show multiplayer so the person can turn on what this needs in ${pagePath("multiplayer")} (${rowOf("multiplayer.on")} and Tailscale); ask them to tell you when it is on, then run modularos get multiplayer.on.`
      : op && op.kind === "set" ? `carry on without it; modularos get ${op.key} shows the current state.` : "carry on without it.",
  }),
  "no-reading": () => ({
    sentence: "modularOS could not read the current settings first, so nothing changed.",
    next: "run the same command once more; if it fails again, tell the person what you tried.",
  }),
  "deadline": () => ({
    sentence: "the change did not finish in time, so nothing changed.",
    next: "run modularos log to see what happened, and ask the person before trying again.",
  }),
  // `do multiplayer.join`: schowek bez linku, którego da się użyć (pusty, zły, wygasły, zużyty). Zdanie na karcie
  // powiedziało człowiekowi, co jest nie tak; agent dostaje wyłącznie klasę.
  "no-link": () => ({
    sentence: "there was no invite link modularOS could use on the clipboard, so nothing was sent.",
    next: "ask the person to copy the whole invite link again, or to ask for a new one, then run modularos do multiplayer.join once more.",
  }),
  "not-ready": () => ({
    sentence: "Multiplayer is not ready on this Mac yet, so nothing was sent.",
    next: "run modularos get multiplayer.tailscale multiplayer.listening; if Tailscale is not connected, run modularos show tailscale and wait for the person.",
  }),
});

/** Krok po otwartym ekranie, na którym decyduje człowiek (stderr, linia `next:`): agent czeka na jego słowo, potem czyta
 *  wynik. Wyłącznie klucze z listy operacji. */
export const AFTER_SHOWN: Readonly<Record<string, Say["next"]>> = Object.freeze({
  "past-prompts": "the person looks at the modularOS window. Ask them to tell you when they are done, then run modularos get agents.past-prompts.",
  "tailscale": "the person installs Tailscale and signs in. Ask them to tell you when they are done, then run modularos get multiplayer.tailscale.",
  "add-folder": "the person clicks Choose folder… at the top of the screen and picks a folder in the macOS window. Ask them to tell you when they are done, then run modularos get plus.add-folder.",
});

/** Krok po zastosowanej zmianie, gdy człowiek musi jeszcze coś zrobić sam (stderr, linia `next:`). */
export const AFTER_APPLIED: Record<string, Say["next"]> = {
  "remote.access=on": `the person sets a password in ${pagePath("phone")}.`,
};

/** Nazwy części strony Multiplayera i zdanie pary czekającej na drugą stronę, tak jak stoją w widoku
 *  (`MultiplayerSettingsClassic.Copy` i `personEntry` w `MultiplayerSettingsClassic.swift`); zgodność z widokiem
 *  pilnuje test w main.test.ts. */
export const MP_PAGE = Object.freeze({
  waiting: "Waiting for you",
  // Etap 5: jedna lista kontaktów pod „People” (osoby, potem „Your Macs”).
  connected: "People",
  pending: "Waiting for …",
});

/** Krok po wykonanej akcji `do`, gdy dalej działa już tylko człowiek (stderr, linia `next:`). Link i nazwy nigdy nie
 *  trafiają do zdania: link leży w schowku człowieka, a wynik pary czyta się liczbami (`multiplayer.*.paired`). */
export const AFTER_DONE: Readonly<Record<string, Say["next"]>> = Object.freeze({
  "multiplayer.invite": `the invite link is on the person's clipboard, and you never see it. They send it to one person in any chat, or to their other Mac, where the modularOS guide runs modularos do multiplayer.join. Then run modularos get multiplayer.people.waiting-for-you multiplayer.macs.waiting-for-you: above 0 means the other side clicked Connect; run modularos show multiplayer so the person clicks Connect under "${MP_PAGE.waiting}". Then run modularos get multiplayer.people.paired multiplayer.macs.paired.`,
  "multiplayer.join": "the request went to the Mac that made the link and waits for its Connect (waiting-for-them). If that Mac can't be reached yet, modularOS keeps trying while it's open. Run modularos get multiplayer.people.waiting-for-them multiplayer.macs.waiting-for-them multiplayer.people.paired multiplayer.macs.paired: paired above 0 means connected.",
});

/** Krok przy odczycie `waiting` (stderr, linia `next:`): co człowiek robi teraz. Kod i imiona zostają w oknie. */
export const AFTER_WAITING: Readonly<Record<string, Say["next"]>> = Object.freeze({
  "multiplayer.pair": `the other Mac or person has not accepted yet; on this Mac the pair shows under "${MP_PAGE.connected}" in ${pagePath("multiplayer")} as "${MP_PAGE.pending}". They open modularOS there and accept in ${pagePath("multiplayer")}. Then run modularos get multiplayer.confirm.`,
  "multiplayer.confirm": `a request to pair waits for the person under "${MP_PAGE.waiting}" at the top of ${pagePath("multiplayer")}: when it came by their invite link, they click Connect there; otherwise they compare the whole code with the code on the other Mac and pair only if every word and digit matches. Run modularos show multiplayer to open the page; you never see the code.`,
  "multiplayer.new-key": `a paired Mac or person set up modularOS again; its new key waits for the person under "${MP_PAGE.waiting}" at the top of ${pagePath("multiplayer")}, where they click Trust new key (or Compare code first, when Tailscale can't confirm it is the same person). Run modularos show multiplayer to open the page.`,
  "multiplayer.trust-new-key": `the person clicks Trust new key under "${MP_PAGE.waiting}" at the top of ${pagePath("multiplayer")}. Run modularos show multiplayer to open the page.`,
});

/** Zamknięta lista problemów `status`: id → zdanie polecenia. Polecenie nie drukuje tekstu `fix` ani id od usługi:
 *  drukuje tylko id z tej listy i zawsze własne zdanie; każde inne id staje się jedną pozycją `other`. */
export const PROBLEMS: Readonly<Record<string, string>> = Object.freeze({
  "hooks": "ask the person to open modularOS and choose Connect.",
  "notch-widget": `the person turns on ${rowOf("notch.widget")}.`,
  "switch": `the person can turn it on in ${rowOf("agents.may-change")}.`,
});
export const PROBLEM_OTHER = { id: "other", fix: "ask the person to open modularOS and look at this." } as const;
