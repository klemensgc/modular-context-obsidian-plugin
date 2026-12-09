/** Terminal.app over AppleScript (step 11): list tabs, read a screen, focus, send text, open a window.
 *
 *  Locating a tab: a tab is identified by the pair (window `id`, tab number within that window). The
 *  locator handler walks the window ids Terminal reports and asks each window for the ttys of all its
 *  tabs in one request; the first position whose tty matches wins. Windows are always addressed by
 *  their `id`, never by index or by an ordinal reference, because focusing reorders windows. A window
 *  that fails while being inspected (closed meanwhile, or a hidden tab-less window Terminal keeps for
 *  "undo close") is skipped; error -1743 (Automation not allowed) is re-raised.
 *
 *  Step 11 E2E: a tab is never stored in a script variable. With a variable holding a reference,
 *  `contents of <variable>` is AppleScript's dereference operator rather than the tab property, so the
 *  screen read failed with -1700 and the screen comparison in `send` always reported "changed". Each
 *  operation therefore spells out the full `tab <n> of window id <w>` specifier.
 *
 *  Rules (step 1 spike):
 *  - skrypty są STAŁYMI; zmienne dane (tty, tekst, polecenie) idą wyłącznie w argv osascript
 *    („on run argv"), nigdy w treść skryptu — żadnego składania AppleScriptu z danych;
 *  - `do script "…" in tab` ZAWSZE dodaje Enter i trafia do stdin procesu pierwszoplanowego (TUI),
 *    więc tekstu dla TUI NIE cytujemy (`quoted form of` wpisałby apostrofy do edytora Claude);
 *    cytowanie powłoki (shq) ma sens tylko dla polecenia w NOWYM oknie (attach / resume);
 *  - TIOCSTI jest zablokowany (EPERM) — nie używamy; `busy of tab` z claude zawsze true — nie jest
 *    sygnałem gotowości;
 *  - błąd -1743 = brak zgody Automation (TCC) dla procesu wołającego osascript.
 *  Zero *Sync: osascript przez asynchroniczny execFile z limitem czasu i SIGKILL. stderr nie trafia
 *  do logu (może nieść fragmenty skryptu) — z błędu bierzemy tylko numer.
 *
 *  Wykonawca jest wymienny (OsaRunner): bez nadzorcy `defaultOsaRunner` (lokalny osascript, jak dziś);
 *  pod moduleONE.app (`MC_DOCK_SUPERVISOR=stdin`, K0-04) `hostOsaRunner` z host-osa.ts — ten sam skrypt
 *  (spakowany w jeden `-e`) i te same dane jadą ramką `osa` przez host.sock, a osascript uruchamia
 *  aplikacja (zgoda Automatyzacji z jej tożsamością). */
import { execFile } from "node:child_process";
import { claudeEditorShowsOnScreen, hasEmptyClaudePromptOnScreen, TERMINAL_UNSAFE_CHARS, type ScreenPromptOptions } from "@mc/shared";

export interface OsaResult {
  stdout: string;
  stderr: string;
  /** Kod wyjścia; null przy sygnale albo błędzie uruchomienia. */
  code: number | null;
  /** Przekroczony limit czasu (SIGKILL). */
  killed: boolean;
  /** Kod błędu uruchomienia (ENOENT…), gdy proces nie wystartował. */
  spawnError?: string;
}
export type OsaRunner = (args: string[], timeoutMs: number) => Promise<OsaResult>;
/** spawnError wykonawcy hosta (host-osa.ts): brak podłączonej aplikacji, rozłączenie albo przekroczony
 *  czas — bez lokalnego osascript (spec D5 v2 §9.2). */
export const OSA_NO_HOST = "NO_HOST";
/** spawnError wykonawcy hosta: argv poza HOST_OSA_LIMITS albo nie w kształcie `osaArgs` (nic nie wysłano). */
export const OSA_LIMIT = "OSA_LIMIT";

/** Limity czasu osascript (ms): odczyty i skok 3 s, wysyłka i nowe okno 5 s. */
export const OSA_TIMEOUT_MS = { list: 3000, read: 3000, focus: 3000, send: 5000, open: 5000, probe: 3000 } as const;

export type TerminalAppFailure = "not-running" | "notfound" | "tcc" | "error" | "timeout";
/** Stan zgody Automation (Terminal) widziany przez demona — doctor „tcc.terminal". */
export type TccState = "not-checked" | "not-running" | "ok" | "denied" | "error";

export interface TerminalTab {
  windowId: number;
  /** 1-based indeks karty w oknie. */
  tab: number;
  /** "/dev/ttysNNN" */
  tty: string;
  selected: boolean;
  /** 1-based kolejność okna (1 = na wierzchu). */
  windowIndex: number;
}

export type ListTabsResult = { ok: true; tabs: TerminalTab[] } | { ok: false; error: TerminalAppFailure };
export type ReadTabResult =
  /** windowId = okno, w którym jest karta (przypięcie wysyłki do tej samej karty); brak = nieznane. */
  | { ok: true; raw: string; lines: string[]; nonEmpty: string[]; windowId?: number }
  | { ok: false; error: TerminalAppFailure };
export type FocusTabResult = "focused" | "mismatch" | TerminalAppFailure;
/** bad-text = ostatnia bramka sendToTab: tekst ze znakiem sterującym / niewidocznym (nic nie wysłano). */
export type SendTabResult = "sent" | "changed" | "bad-text" | TerminalAppFailure;
export type OpenWindowResult = { ok: true; tty: string | null } | { ok: false; error: TerminalAppFailure };

/** To, czego rdzeń (DockCore, InputService) potrzebuje od Terminal.app — atrapa w testach. */
export interface TerminalAppLike {
  readonly lastTcc: TccState;
  listTabs(): Promise<ListTabsResult>;
  readTab(tty: string): Promise<ReadTabResult>;
  focusTab(tty: string): Promise<FocusTabResult>;
  /** windowId: karta musi być w tym oknie (inaczej „changed"); brak = dowolne okno z tym tty. */
  sendToTab(tty: string, text: string, expectedRaw: string, windowId?: number): Promise<SendTabResult>;
  openInNewWindow(shellCommand: string): Promise<OpenWindowResult>;
  probeTcc(): Promise<TccState>;
  /** Surowy osascript tym samym wykonawcą (skok do iTerm w core/host-app.ts — pod aplikacją ramką
   *  `osa`). Opcjonalne dla atrap w testach; brak = focusHost woła defaultOsaRunner (jak dziś). */
  osa?(args: string[], timeoutMs: number): Promise<OsaResult>;
}

const RS = "\x1e";
const US = "\x1f";
export const TTY_RE = /^\/dev\/ttys\d{3,4}$/;
/** Druga faza Entera (E2E 19.10, Claude Code 2.1.303): `do script ""` = sam Enter do karty, w której
 *  edytor Claude wciąż pokazuje nasz tekst. Po wklejce (tekst ~180+ znaków przez `do script`) TUI
 *  zamienia nasz Enter w nową linię; PIERWSZY osobny Enter zwykle też ginie (pusty wiersz z kursorem
 *  się zeruje), DRUGI wysyła edytor. Dlatego InputService ponawia go do TERMINAL_APP_PHASE2_MAX_ENTERS
 *  razy, za każdym razem dopiero po odczycie ekranu z naszym tekstem. */
export const TERMINAL_APP_SUBMIT_TEXT = "";
/** Ile najwyżej osobnych Enterów w drugiej fazie (E2E: wysyła drugi). */
export const TERMINAL_APP_PHASE2_MAX_ENTERS = 3;
/** Ile ostatnich linii ekranu bierze reguła pustego promptu (jak bufor hosta). */
export const SCREEN_LINES = 40;

// ── AppleScript sources ──────────────────────────────────────────────────────────────────────────
// Written from a behaviour specification (inputs, outputs, edge cases) and Apple's Terminal
// scripting dictionary. Every script is a constant: data only ever arrives through `on run argv`.

/** Output separators shared by all scripts (record = character 30, field = character 31). */
const SEPARATOR_PROPERTIES = ["property recSep : character id 30", "property fieldSep : character id 31"];

/** Guard that never launches Terminal: reading `running` does not start the application. */
const UNLESS_TERMINAL_UP = 'if running of application "Terminal" is false then return "not-running"';

/** Re-raise "Automation not allowed" (-1743); swallow anything else for the current window. */
const RERAISE_TCC_ONLY = ["on error errText number errNo", "if errNo is -1743 then error errText number errNo", "end try"];

/** Handler `tabLocation(wanted)` → `{windowId, tabNumber}` or `missing value`. One request per window
 *  fetches the ttys of all its tabs; the list is coerced locally in case a scalar comes back. */
const TAB_LOCATION_HANDLER = [
  "on tabLocation(wanted)",
  'tell application "Terminal" to set winIds to id of windows',
  "repeat with k from 1 to length of winIds",
  "set winNo to item k of winIds",
  "try",
  'tell application "Terminal" to set ttyList to tty of tabs of window id winNo',
  "set ttyList to ttyList as list",
  "repeat with p from 1 to length of ttyList",
  "if item p of ttyList is wanted then return {winNo, p}",
  "end repeat",
  ...RERAISE_TCC_ONLY,
  "end repeat",
  "return missing value",
  "end tabLocation",
];

/** Script acting on the tab whose tty is argv item 1. `body` runs with `winNo` (window id) and `tabNo`
 *  (tab number) bound and must address the tab only as `tab tabNo of window id winNo`. */
function scriptForTab(body: readonly string[]): string[] {
  return [
    ...SEPARATOR_PROPERTIES,
    "on run argv",
    UNLESS_TERMINAL_UP,
    "set hit to tabLocation(item 1 of argv)",
    'if hit is missing value then return "notfound"',
    "set winNo to item 1 of hit",
    "set tabNo to item 2 of hit",
    ...body,
    "end run",
    ...TAB_LOCATION_HANDLER,
  ];
}

/** Constant scripts (tests check that no data ever reaches their text). */
export const SCRIPTS = {
  /** Output: "ok" RS <window id> RS <contents>. */
  read: scriptForTab([
    'tell application "Terminal" to set screenText to contents of tab tabNo of window id winNo',
    'return "ok" & recSep & (winNo as text) & recSep & screenText',
  ]),
  /** Un-minimise, select the tab, raise the window, activate; output: "ok" US <front window id> US
   *  <tty of the front window's selected tab> (Node checks that it is the requested tty). */
  focus: scriptForTab([
    'tell application "Terminal"',
    "set miniaturized of window id winNo to false",
    "set selected of tab tabNo of window id winNo to true",
    "set index of window id winNo to 1",
    "activate",
    "set frontNo to id of front window",
    "set frontTty to tty of selected tab of front window",
    "end tell",
    'return "ok" & fieldSep & (frontNo as text) & fieldSep & frontTty',
  ]),
  /** argv: 1 = tty, 2 = text, 3 = raw screen from readTab (narrows the read→send TOCTOU window),
   *  4 = window id from readTab or "" (tab moved to another window / tty now elsewhere → changed).
   *  Order: window pin, then case-sensitive screen comparison, then `do script … in`. */
  send: scriptForTab([
    "set pinnedWin to item 4 of argv",
    'if pinnedWin is not "" and (winNo as text) is not pinnedWin then return "changed"',
    'tell application "Terminal" to set screenNow to contents of tab tabNo of window id winNo',
    "considering case",
    'if screenNow is not (item 3 of argv) then return "changed"',
    "end considering",
    'tell application "Terminal" to do script (item 2 of argv) in tab tabNo of window id winNo',
    'return "sent"',
  ]),
  /** Output: "ok" RS, then per tab <window id> US <tab number> US <tty> US <selected> US <window index> RS.
   *  A window is emitted whole or not at all (its records are collected before being appended). */
  list: [
    ...SEPARATOR_PROPERTIES,
    "on run argv",
    UNLESS_TERMINAL_UP,
    'set listing to "ok" & recSep',
    'tell application "Terminal" to set winIds to id of windows',
    "repeat with k from 1 to length of winIds",
    "set winNo to item k of winIds",
    "try",
    'tell application "Terminal"',
    "set winPos to index of window id winNo",
    "set ttyList to tty of tabs of window id winNo",
    "set pickedList to selected of tabs of window id winNo",
    "end tell",
    "set ttyList to ttyList as list",
    "set pickedList to pickedList as list",
    'set chunk to ""',
    "if (length of ttyList) is (length of pickedList) then",
    "repeat with p from 1 to length of ttyList",
    "set chunk to chunk & (winNo as text) & fieldSep & (p as text) & fieldSep & (item p of ttyList) & fieldSep & ((item p of pickedList) as text) & fieldSep & (winPos as text) & recSep",
    "end repeat",
    "end if",
    "set listing to listing & chunk",
    ...RERAISE_TCC_ONLY,
    "end repeat",
    "return listing",
    "end run",
  ],
  /** argv: 1 = shell command (built and quoted in Node). New window: `do script` without `in`. */
  open: [
    ...SEPARATOR_PROPERTIES,
    "on run argv",
    'tell application "Terminal"',
    "set newTab to do script (item 1 of argv)",
    "activate",
    "set newTty to tty of newTab",
    "end tell",
    'return "ok" & fieldSep & newTty',
    "end run",
  ],
  /** Side-effect-free TCC probe: never launches Terminal, only counts its windows. */
  probe: [
    UNLESS_TERMINAL_UP,
    'tell application "Terminal" to set winCount to count of windows',
    'return "ok" & winCount',
  ],
} as const;

/** argv osascript: każda linia skryptu jako -e, potem `--` i dane (tekst zaczynający się od „-"
 *  nie zostanie wzięty za opcję). */
export function osaArgs(script: readonly string[], argv: string[] = []): string[] {
  const out: string[] = [];
  for (const line of script) out.push("-e", line);
  if (argv.length) out.push("--", ...argv);
  return out;
}

export function defaultOsaRunner(args: string[], timeoutMs: number): Promise<OsaResult> {
  return new Promise((resolve) => {
    execFile("/usr/bin/osascript", args, { timeout: timeoutMs, killSignal: "SIGKILL", encoding: "utf8", maxBuffer: 1024 * 1024 },
      (err, stdout, stderr) => {
        if (!err) return resolve({ stdout: String(stdout), stderr: String(stderr), code: 0, killed: false });
        const e = err as NodeJS.ErrnoException & { killed?: boolean; signal?: string | null; code?: number | string };
        resolve({
          stdout: String(stdout ?? ""), stderr: String(stderr ?? ""),
          code: typeof e.code === "number" ? e.code : null,
          killed: !!e.killed || e.signal === "SIGKILL",
          ...(typeof e.code === "string" ? { spawnError: e.code } : {}),
        });
      });
  });
}

type Classified = { ok: true; out: string } | { ok: false; error: TerminalAppFailure; osaError?: number };

/** Wynik osascript → tekst (bez jednego końcowego \n dodanego przez osascript) albo klasa błędu. */
export function classifyOsa(r: OsaResult): Classified {
  if (r.killed) return { ok: false, error: "timeout" };
  if (r.spawnError || r.code !== 0) {
    const m = /\((-?\d+)\)\s*$/.exec(r.stderr.trim());
    const n = m ? Number(m[1]) : undefined;
    if (n === -1743) return { ok: false, error: "tcc", osaError: n };
    if (n === -600 || n === -609) return { ok: false, error: "not-running", osaError: n };
    return { ok: false, error: "error", ...(n !== undefined ? { osaError: n } : {}) };
  }
  const out = r.stdout.endsWith("\n") ? r.stdout.slice(0, -1) : r.stdout;
  if (out === "not-running") return { ok: false, error: "not-running" };
  if (out === "notfound") return { ok: false, error: "notfound" };
  return { ok: true, out };
}

/** Wyjście skryptu `list` (po „ok" + RS) → karty; null = wyjście zniekształcone.
 *  Review kroku 11: skrypt NIE zwraca już `custom title` — tytuł ustawia każdy, kto ma AppleScript,
 *  a RS/US w tytule podrabiały cały rekord (karta z cudzym window id/tty), czego żadne liczenie pól
 *  nie wykryje. Zostają wyłącznie pola, które ustala sam Terminal (id, indeksy, tty, selected).
 *  Rekord musi mieć DOKŁADNIE 5 poprawnych pól; inaczej odrzucamy CAŁĄ listę. */
export function parseTabList(out: string): TerminalTab[] | null {
  if (!out.startsWith("ok" + RS)) return null;
  const tabs: TerminalTab[] = [];
  for (const rec of out.slice(3).split(RS)) {
    if (!rec) continue;
    const f = rec.split(US);
    if (f.length !== 5) return null;
    const [wid, ti, tty, selected, widx] = f;
    if (!/^\d{1,12}$/.test(wid) || !/^\d{1,4}$/.test(ti) || !TTY_RE.test(tty) || !/^\d{1,4}$/.test(widx)
      || (selected !== "true" && selected !== "false")) return null;
    tabs.push({ windowId: Number(wid), tab: Number(ti), tty, selected: selected === "true", windowIndex: Number(widx) });
  }
  return tabs;
}

/** contents karty → linie dla reguły ekranu: podział po CRLF/CR/LF, bez końcowych pustych linii
 *  (Terminal dopełnia ekran pustymi), ostatnie SCREEN_LINES. Puste linie WEWNĄTRZ zostają — ich
 *  usunięcie mogłoby skleić ramkę edytora z czymś, co nad nią/pod nią nie sąsiaduje. */
export function screenLines(raw: string): { lines: string[]; nonEmpty: string[] } {
  const all = raw.split(/\r\n|\r|\n/);
  while (all.length && all[all.length - 1].trim() === "") all.pop();
  const lines = all.slice(-SCREEN_LINES);
  return { lines, nonEmpty: lines.filter((l) => l.trim() !== "") };
}

/** Pusty, jednowierszowy edytor Claude na ekranie karty (reguła z @mc/shared); `freshSessionHint` —
 *  podpowiedź `❯ Try "…"` sesji bez promptu liczy się jak pusty edytor. */
export function screenHasEmptyPrompt(lines: readonly string[], options: ScreenPromptOptions = {}): boolean {
  return hasEmptyClaudePromptOnScreen(lines, options);
}

/** Edytor Claude na ekranie pokazuje dokładnie `text` (zawinięcia złączone; reguła z @mc/shared). */
export function screenEditorShows(lines: readonly string[], text: string): boolean {
  return claudeEditorShowsOnScreen(lines, text);
}

/** Stan edytora Claude na ekranie po wysyłce: empty = pusty edytor (tekst przyjęty), draft = w ramce
 *  edytora („─" nad wierszem „❯") stoi tekst albo edytor ma więcej niż jedną linię (wklejka
 *  zamieniła Enter na nową linię), unknown = nie widać ramki (dialog, przewinięty ekran…). */
export function screenPromptState(lines: readonly string[]): "empty" | "draft" | "unknown" {
  if (screenHasEmptyPrompt(lines)) return "empty";
  let idx = -1;
  for (let i = lines.length - 1; i >= 0; i--) if (lines[i].startsWith("❯")) { idx = i; break; }
  if (idx < 1) return "unknown";
  const sep = (l: string | undefined) => l !== undefined && /^─{3,}$/.test(l.trim());
  if (!sep(lines[idx - 1])) return "unknown";
  return lines[idx].slice(1).trim() !== "" || !sep(lines[idx + 1]) ? "draft" : "unknown";
}

/** Cytowanie POSIX-owe dla polecenia w nowym oknie (zsh/bash): '…' z ' → '\''. */
export function shq(s: string): string {
  return "'" + s.replace(/'/g, "'\\''") + "'";
}

const safeAbsPath = (p: unknown): p is string => typeof p === "string" && p.startsWith("/") && p.length < 4096 && !/[\x00-\x1f\x7f]/.test(p);

/** `cd <cwd> && <claude> -r <sid>` — null, gdy cwd/bin nie są absolutne albo mają znaki sterujące
 *  (nowa linia = Enter w powłoce), albo sid nie jest UUID. */
export function resumeCommand(cwd: string, bin: string, sid: string): string | null {
  if (!safeAbsPath(cwd) || !safeAbsPath(bin) || !/^[0-9a-f-]{36}$/.test(sid)) return null;
  return `cd ${shq(cwd)} && ${shq(bin)} -r ${sid}`;
}

/** Nowy agent w oknie Terminal.app (WP-NOC K.5 pkt 5–6, K0-62): `cd '<cwd>' && '<claude>' --session-id <sid>
 *  [-n '<name>'] '<prompt>'` albo `cd '<cwd>' && '<codex>' '<prompt>'`. ZAWSZE bez pomijania uprawnień (bez
 *  --dangerously-skip-permissions i --full-auto). `mode` = `"auto"` (wyłącznie ta wartość, wyłącznie claude; o tym,
 *  czy sesja go dostaje, rozstrzyga DockCore: folder przewodnika) dokłada `--permission-mode auto` po identyfikatorze
 *  sesji; inna wartość = null. null także, gdy cwd/bin nie są absolutne, sid nie jest UUID (claude), a prompt/nazwa
 *  mają znaki sterujące albo zaczynają się od „-” (argument wzięty za opcję). */
export function spawnCommand(cwd: string, bin: string, provider: "claude" | "codex", sid: string | null,
  prompt: string | null, name: string | null, mode: "auto" | null = null): string | null {
  if (!safeAbsPath(cwd) || !safeAbsPath(bin)) return null;
  if (mode !== null && mode !== "auto") return null;
  const text = (v: string | null) => v === null || (typeof v === "string" && !TERMINAL_UNSAFE_CHARS.test(v) && !v.startsWith("-"));
  if (!text(prompt) || !text(name)) return null;
  const tail = prompt ? ` ${shq(prompt)}` : "";
  if (provider === "codex") return `cd ${shq(cwd)} && ${shq(bin)}${tail}`;
  if (!sid || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(sid)) return null;
  const flag = mode === "auto" ? " --permission-mode auto" : "";
  return `cd ${shq(cwd)} && ${shq(bin)} --session-id ${sid}${flag}${name ? ` -n ${shq(name)}` : ""}${tail}`;
}

/** `<claude> attach <shortId>` — shortId wyłącznie [0-9a-f-]{4,64} i zaczyna się od cyfry
 *  szesnastkowej (`-abc` CLI wziąłby za opcję). */
export function attachCommand(bin: string, shortId: string): string | null {
  if (!safeAbsPath(bin) || !/^[0-9a-f][0-9a-f-]{3,63}$/.test(shortId)) return null;
  return `${shq(bin)} attach ${shortId}`;
}

export interface TerminalAppOptions {
  run?: OsaRunner;
  /** Klasy zdarzeń (bez treści): terminal-app.failure {op, error, osa}. */
  log?: (event: string, fields?: Record<string, string | number | boolean | null>) => void;
}

export class TerminalApp implements TerminalAppLike {
  private readonly run: OsaRunner;
  private readonly log: NonNullable<TerminalAppOptions["log"]>;
  private tcc: TccState = "not-checked";

  constructor(opts: TerminalAppOptions = {}) {
    this.run = opts.run ?? defaultOsaRunner;
    this.log = opts.log ?? (() => undefined);
  }

  /** Ostatni znany stan zgody Automation (pasywnie, z dotychczasowych wywołań). */
  get lastTcc(): TccState { return this.tcc; }

  private async exec(op: keyof typeof OSA_TIMEOUT_MS, script: readonly string[], argv: string[] = []): Promise<Classified> {
    const r = await this.osa(osaArgs(script, argv), OSA_TIMEOUT_MS[op]);
    const c = classifyOsa(r);
    if (c.ok || c.error === "notfound") this.tcc = "ok";
    else if (c.error === "tcc") this.tcc = "denied";
    if (!c.ok && c.error !== "notfound" && c.error !== "not-running") {
      // Pod aplikacją: `host: "none"` = moduleONE nie jest podłączona (NO_HOST), lokalnego osascript nie ma.
      const extra: Record<string, string | boolean> = r.spawnError === OSA_NO_HOST ? { host: "none" } : r.spawnError === OSA_LIMIT ? { limit: true } : {};
      this.log("terminal-app.failure", { op, error: c.error, osa: c.osaError ?? null, ...extra });
    }
    return c;
  }

  /** Surowy osascript wykonawcą tej instancji (bez klasyfikacji i bez wpływu na lastTcc); wyjątek
   *  wykonawcy = spawnError EXEC. */
  async osa(args: string[], timeoutMs: number): Promise<OsaResult> {
    try { return await this.run(args, timeoutMs); }
    catch { return { stdout: "", stderr: "", code: null, killed: false, spawnError: "EXEC" }; }
  }

  async listTabs(): Promise<ListTabsResult> {
    const c = await this.exec("list", SCRIPTS.list);
    if (!c.ok) return { ok: false, error: c.error };
    const tabs = parseTabList(c.out);
    if (!tabs) { this.log("terminal-app.failure", { op: "list", error: "malformed", osa: null }); return { ok: false, error: "error" }; }
    return { ok: true, tabs };
  }

  async readTab(tty: string): Promise<ReadTabResult> {
    if (!TTY_RE.test(tty)) return { ok: false, error: "notfound" };
    const c = await this.exec("read", SCRIPTS.read, [tty]);
    if (!c.ok) return { ok: false, error: c.error };
    if (!c.out.startsWith("ok" + RS)) return { ok: false, error: "error" };
    const sep = c.out.indexOf(RS, 3);
    const wid = sep < 0 ? "" : c.out.slice(3, sep);
    if (!/^\d{1,12}$/.test(wid)) return { ok: false, error: "error" };
    const raw = c.out.slice(sep + 1);
    return { ok: true, raw, ...screenLines(raw), windowId: Number(wid) };
  }

  async focusTab(tty: string): Promise<FocusTabResult> {
    if (!TTY_RE.test(tty)) return "notfound";
    const c = await this.exec("focus", SCRIPTS.focus, [tty]);
    if (!c.ok) return c.error;
    const f = c.out.split(US);
    if (f[0] !== "ok") return "error";
    // Weryfikacja w Node: na wierzchu ma być okno z tą kartą, a w nim wybrana właśnie ta karta.
    return f[2] === tty ? "focused" : "mismatch";
  }

  async sendToTab(tty: string, text: string, expectedRaw: string, windowId?: number): Promise<SendTabResult> {
    if (!TTY_RE.test(tty)) return "notfound";
    if (windowId !== undefined && (!Number.isSafeInteger(windowId) || windowId < 0)) return "notfound";
    // Ostatnia bramka (jak w openInNewWindow): reguły tekstu InputService już to odrzucają, ale do
    // TUI nie może dojść nic sterującego ani niewidocznego, kimkolwiek jest wołający. Pusty tekst =
    // sam Enter (druga faza, TERMINAL_APP_SUBMIT_TEXT).
    if (typeof text !== "string" || TERMINAL_UNSAFE_CHARS.test(text)) return "bad-text";
    const c = await this.exec("send", SCRIPTS.send, [tty, text, expectedRaw, windowId === undefined ? "" : String(windowId)]);
    if (!c.ok) return c.error;
    return c.out === "sent" ? "sent" : c.out === "changed" ? "changed" : "error";
  }

  async openInNewWindow(shellCommand: string): Promise<OpenWindowResult> {
    // Znak nowej linii w poleceniu = dodatkowy Enter w powłoce; składacze (resume/attach) go nie
    // przepuszczają, a to jest ostatnia bramka.
    if (!shellCommand || /[\x00-\x1f\x7f]/.test(shellCommand)) return { ok: false, error: "error" };
    const c = await this.exec("open", SCRIPTS.open, [shellCommand]);
    if (!c.ok) return { ok: false, error: c.error };
    const f = c.out.split(US);
    if (f[0] !== "ok") return { ok: false, error: "error" };
    return { ok: true, tty: TTY_RE.test(f[1] ?? "") ? f[1] : null };
  }

  /** doctor --deep: `count windows` tylko, gdy Terminal działa (może wywołać prompt TCC). */
  async probeTcc(): Promise<TccState> {
    const c = await this.exec("probe", SCRIPTS.probe);
    if (c.ok) { this.tcc = "ok"; return "ok"; }
    if (c.error === "not-running") return "not-running";
    if (c.error === "tcc") return "denied";
    return "error";
  }
}
