/** Where an agent running outside Obsidian lives: the app that hosts its
 *  terminal (walked up the process tree from the claude pid) and its tty — so the
 *  board can say "Terminal · ttys004" and a tap can bring that exact tab forward.
 *
 *  Krok 11: zero synchronicznego `ps` — łańcuch i aplikacja pochodzą z migawki ProcTable
 *  (hostOfTable), a fokus idzie asynchronicznym osascriptem z tty w argv. WP1-C9 (K0-04): osascript
 *  (Terminal i iTerm) wyłącznie wykonawcą TerminalApp demona — pod moduleONE.app to ramka `osa` do
 *  aplikacji, więc tu nie ma bezpośredniego wywołania `/usr/bin/osascript`. */
import { execFile } from "node:child_process";
import type { ProcTable } from "../proc-table";
import { defaultOsaRunner, osaArgs, OSA_TIMEOUT_MS, TerminalApp, type OsaRunner, type TerminalAppLike } from "../terminal-app";

export interface HostApp {
  /** Display name, e.g. "Terminal", "iTerm", "Cursor". */
  app: string | null;
  /** Bundle path, e.g. /Applications/iTerm.app. */
  appPath: string | null;
  /** e.g. /dev/ttys004 */
  tty: string | null;
  /** The pid and its ancestors up to the app — finds the plugin terminal a claude runs in. */
  chain: number[];
}

/** hostOf na ProcTable (przeniesione z daemon.ts): tabela zna pid → pełny HostApp; nie zna (świeży
 *  proces) → sam pid teraz i odświeżenie w tle, pełny łańcuch po następnym cyklu (≤ 2 s). */
export function hostOfTable(getTable: () => Pick<ProcTable, "hostApp" | "refresh"> | undefined): (pid: number) => HostApp {
  return (pid: number): HostApp => {
    const table = getTable();
    const h = table?.hostApp(pid);
    if (h) return h;
    if (table) void table.refresh();
    return { app: null, appPath: null, tty: null, chain: [pid] };
  };
}

const ITERM_FOCUS = [
  "on run argv",
  "set target to item 1 of argv",
  'tell application "iTerm2"',
  "repeat with w in windows",
  "repeat with t in tabs of w",
  "repeat with s in sessions of t",
  "if tty of s is target then",
  "select w",
  "tell t to select",
  "tell s to select",
  "end if",
  "end repeat",
  "end repeat",
  "end repeat",
  "activate",
  "end tell",
  "end run",
];

/** Aplikacje-terminale (klient `terminal` w GET /api/agents, WP-FOLLOW-CUSTOMIZE §6.1). */
const TERMINAL_APPS = /^(?:Terminal|iTerm2?|Warp|Ghostty|kitty|Alacritty|WezTerm|Hyper|Tabby|Rio)$/i;

/** Klient sesji spoza Obsidiana z łańcucha procesów: aplikacja Claude (`Claude.app` albo jej wewnętrzna binarka agenta
 *  `…/claude-code/<wersja>/<hash>/claude.app`), terminal (znana aplikacja-terminal albo proces z tty) albo inna aplikacja. */
export function hostClient(h: Pick<HostApp, "app" | "appPath" | "tty"> | null | undefined): "claude-app" | "terminal" | "other" {
  const path = h?.appPath ?? "";
  if (/\/Claude\.app$/.test(path) || /\/claude-code\/[^/]+\/[^/]+\/claude\.app$/.test(path)) return "claude-app";
  if ((h?.app && TERMINAL_APPS.test(h.app)) || (h?.tty && /^\/dev\/ttys\d+$/.test(h.tty))) return "terminal";
  return "other";
}

let defaultTerminalApp: TerminalAppLike | null = null;

/** Bring the host app forward — Terminal: karta po tty (terminal-app.ts focusTab); iTerm: sesja
 *  po tty (tty w argv, nie w treści skryptu) wykonawcą `terminalApp.osa` (pod aplikacją: ramka `osa`;
 *  bez terminalApp albo bez `osa`: defaultOsaRunner jak dawniej), bez czekania na wynik; inna
 *  aplikacja: `open -a`. */
export async function focusHost(h: HostApp, terminalApp?: TerminalAppLike | null): Promise<boolean> {
  const tty = h.tty && /^\/dev\/ttys\d+$/.test(h.tty) ? h.tty : null;
  if (h.app === "Terminal" && tty) {
    const ta = terminalApp ?? (defaultTerminalApp ??= new TerminalApp());
    let r = await ta.focusTab(tty);
    if (r === "mismatch") r = await ta.focusTab(tty);
    return r === "focused";
  }
  if (/^iTerm/.test(h.app ?? "") && tty) {
    const ta = terminalApp;
    const run: OsaRunner = ta?.osa ? (args, ms) => ta.osa!(args, ms) : defaultOsaRunner;
    try { void run(osaArgs(ITERM_FOCUS, [tty]), OSA_TIMEOUT_MS.focus).catch(() => undefined); } catch {}
    return true;
  }
  if (h.appPath) {
    execFile("open", ["-a", h.appPath], { timeout: 5000 }, () => undefined);
    return true;
  }
  return false;
}
