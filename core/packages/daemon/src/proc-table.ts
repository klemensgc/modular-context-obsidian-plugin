/** Asynchroniczna tabela procesów: jeden `ps -axo …` co intervalMs zamiast
 *  dziesiątek synchronicznych `ps -p` na każdy pid (jak dziś core/host-app.ts
 *  i core/terminal-input.ts). Z jednej migawki liczy przodków, potomków, procesy
 *  agentów (claude / codex) i aplikację-gospodarza terminala.
 *
 *  Podpięta do serwera tablicy (proc.sync) i do demona (hostApp, bramka potomków). Zero *Sync —
 *  wykonawca ps jest asynchroniczny i wstrzykiwalny (testy). */

import { execFile } from "node:child_process";
import type { HostApp } from "./core/host-app";

export const PS_ARGS: readonly string[] = ["-axo", "pid=,ppid=,tty=,stat=,etime=,args="];

export interface ProcInfo {
  pid: number;
  ppid: number;
  /** "ttys003"; "??" (brak terminala) → null. Bez prefiksu /dev/. */
  tty: string | null;
  /** Np. "S+", "Ss", "Z". */
  stat: string;
  /** Surowy etime z ps: "MM:SS", "HH:MM:SS" albo "DD-HH:MM:SS". */
  etime: string;
  /** etime w sekundach; null, gdy format nierozpoznany. */
  elapsedSec: number | null;
  args: string;
  /** Ścieżka wykonywalna (z uwzględnieniem spacji w paczkach .app/Contents/MacOS/…). */
  exe: string;
  /** Basename ścieżki wykonywalnej, np. "claude", "zsh", "Obsidian Helper (Renderer)". */
  comm: string;
}

export interface AgentProcess {
  pid: number;
  agent: "claude" | "codex";
  sessionId: string | null;
  tty: string | null;
  ppid: number;
  /** ps nie zna cwd procesu — wypełni to warstwa wyżej (hooki / lsof). */
  cwdHint: null;
}

export type ProcHostApp = "obsidian" | "app" | "terminal" | "iterm" | "unknown";

export interface ProcHost {
  app: ProcHostApp;
  /** Najbardziej zewnętrzny proces gospodarza (np. główny Obsidian, nie renderer). */
  hostPid: number | null;
}

export interface ProcTableOptions {
  intervalMs?: number;
  run?: (args: string[]) => Promise<string>;
  now?: () => number;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const LINE = /^\s*(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s+(\S+)(?:\s+(.*))?$/;

/** Podkomendy i tryby, które nie są sesją agenta (pomocnicze wywołania CLI). */
const CLAUDE_HELPER_SUBCOMMANDS = new Set([
  "agents", "mcp", "config", "doctor", "update", "upgrade", "install", "migrate-installer",
  "setup-token", "plugin", "plugins", "auth", "login", "logout",
]);
const CODEX_HELPER_SUBCOMMANDS = new Set([
  "exec", "e", "exec-server", "app-server", "mcp", "mcp-server", "login", "logout", "completion",
  "debug", "apply", "a", "cloud", "cloud-tasks", "sandbox", "proto", "features", "help",
  "generate-ts", "responses-api-proxy", "stdio-to-uds",
]);
const CLAUDE_VALUE_FLAGS = new Set([
  "--model", "--session-id", "--resume", "-r", "--permission-mode", "--add-dir", "--append-system-prompt",
  "--system-prompt", "--settings", "--mcp-config", "--allowedTools", "--allowed-tools", "--disallowedTools",
  "--disallowed-tools", "--output-format", "--input-format", "--agent", "--agents", "--fallback-model",
  "--setting-sources", "--plugin-dir", "--max-turns", "--name",
]);
const CODEX_VALUE_FLAGS = new Set([
  "-c", "--config", "-m", "--model", "-p", "--profile", "-C", "--cd", "-s", "--sandbox", "-a",
  "--ask-for-approval", "-i", "--image", "--local-provider", "--add-dir", "--enable", "--disable",
  "--remote", "--environment-id",
]);
const VERSION_OR_HELP = new Set(["-v", "-V", "--version", "-h", "--help"]);

/** "MM:SS" | "HH:MM:SS" | "DD-HH:MM:SS" → sekundy; inny format → null. */
export function parseEtime(etime: string): number | null {
  const m = /^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$/.exec(etime.trim());
  if (!m) return null;
  const [, d, h, min, s] = m;
  if (h === undefined && d !== undefined) return null;
  return (Number(d ?? 0) * 24 + Number(h ?? 0)) * 3600 + Number(min) * 60 + Number(s);
}

/** Ścieżka wykonywalna z args. ps nie cytuje argumentów, więc w paczkach
 *  macOS (…/X.app/Contents/MacOS/Nazwa ze spacjami) nazwę tniemy na pierwszym
 *  " -" albo " /" (początek flag / kolejnej ścieżki); poza paczkami — pierwszy token. */
export function exeOf(args: string): string {
  const bundle = /^(\/(?:(?! -| \/).)*?\.app\/Contents\/MacOS\/)(.*)$/.exec(args);
  if (bundle) {
    const rest = bundle[2];
    const cut = rest.search(/ -| \//);
    const name = (cut === -1 ? rest : rest.slice(0, cut)).trim();
    return bundle[1] + name;
  }
  return args.trim().split(/\s+/)[0] ?? "";
}

function basename(path: string): string {
  const i = path.lastIndexOf("/");
  return i === -1 ? path : path.slice(i + 1);
}

/** Wiersze `ps -axo pid=,ppid=,tty=,stat=,etime=,args=` → ProcInfo. Wiersze nieparsowalne odpadają. */
export function parsePsOutput(out: string): ProcInfo[] {
  const procs: ProcInfo[] = [];
  for (const line of out.split("\n")) {
    const m = LINE.exec(line);
    if (!m) continue;
    const args = m[6] ?? "";
    const exe = exeOf(args);
    procs.push({
      pid: Number(m[1]),
      ppid: Number(m[2]),
      tty: m[3] === "??" || m[3] === "-" ? null : m[3],
      stat: m[4],
      etime: m[5],
      elapsedSec: parseEtime(m[5]),
      args,
      exe,
      comm: basename(exe),
    });
  }
  return procs;
}

/** Pierwszy argument pozycyjny (podkomenda) z pominięciem flag i ich wartości. */
function firstPositional(tokens: string[], valueFlags: Set<string>): string | null {
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (t === "--") return tokens[i + 1] ?? null;
    if (t.startsWith("-")) {
      if (!t.includes("=") && valueFlags.has(t)) i++;
      continue;
    }
    return t;
  }
  return null;
}

function flagValue(tokens: string[], names: string[]): string | null {
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    for (const n of names) {
      if (t === n) return tokens[i + 1] ?? null;
      if (t.startsWith(`${n}=`)) return t.slice(n.length + 1);
    }
  }
  return null;
}

function stripQuotes(s: string): string {
  return s.replace(/^["']+|["']+$/g, "");
}

function uuidOrNull(s: string | null): string | null {
  if (!s) return null;
  const v = stripQuotes(s);
  return UUID.test(v) ? v.toLowerCase() : null;
}

function agentKind(p: ProcInfo): "claude" | "codex" | null {
  if (p.comm === "claude" || /\/claude\/versions\/[^/]+$/.test(p.exe)) return "claude";
  if (p.comm === "codex") return "codex";
  return null;
}

/** Proces agenta z ps albo null (procesy pomocnicze, zombie, inne programy). */
export function agentOf(p: ProcInfo): AgentProcess | null {
  const agent = agentKind(p);
  if (!agent || p.stat.startsWith("Z")) return null;
  const rest = p.args.slice(p.args.indexOf(p.exe) + p.exe.length).trim();
  const tokens = rest ? rest.split(/\s+/) : [];
  if (tokens.some((t) => VERSION_OR_HELP.has(t))) return null;
  let sessionId: string | null;
  if (agent === "claude") {
    if (tokens.some((t) => t === "-p" || t === "--print" || t.startsWith("--print="))) return null;
    const sub = firstPositional(tokens, CLAUDE_VALUE_FLAGS);
    if (sub && CLAUDE_HELPER_SUBCOMMANDS.has(sub)) return null;
    sessionId = uuidOrNull(flagValue(tokens, ["--session-id"]));
    // `claude --resume <uuid>` kontynuuje tę samą sesję — chyba że z --fork-session.
    if (!sessionId && !tokens.includes("--fork-session")) sessionId = uuidOrNull(flagValue(tokens, ["--resume", "-r"]));
  } else {
    const sub = firstPositional(tokens, CODEX_VALUE_FLAGS);
    if (sub && CODEX_HELPER_SUBCOMMANDS.has(sub)) return null;
    sessionId = uuidOrNull(flagValue(tokens, ["--session-id"]));
    if (!sessionId && sub === "resume") {
      const i = tokens.indexOf("resume");
      sessionId = uuidOrNull(firstPositional(tokens.slice(i + 1), CODEX_VALUE_FLAGS));
    }
  }
  return { pid: p.pid, agent, sessionId, tty: p.tty, ppid: p.ppid, cwdHint: null };
}

/** WP-FOLLOW-CUSTOMIZE C-7: wewnętrzna binarka agenta aplikacji Claude (`~/Library/Application Support/Claude/claude-code/
 *  <wersja>/<hash>/claude.app`) to sam agent, nie gospodarz — spacer w górę idzie dalej, do `Claude.app`. */
export const CLAUDE_AGENT_BUNDLE_RE = /\/claude-code\/[^/]+\/[^/]+\/claude\.app$/;

/** Rodzaj gospodarza dla jednego procesu; "bundle" = inna (nieznana) aplikacja .app,
 *  na której spacer w górę się zatrzymuje — jak core/host-app.ts. */
function classify(p: ProcInfo): ProcHostApp | "bundle" | null {
  const exe = p.exe;
  if (exe.includes("/Obsidian.app/")) return "obsidian";
  if (exe.startsWith("/Applications/Utilities/Terminal.app/") || exe.startsWith("/System/Applications/Utilities/Terminal.app/")) return "terminal";
  if (exe.includes("/iTerm")) return "iterm";
  if (exe.includes("ModularContext") || (exe.includes("Electron") && p.args.includes("/modular-context"))) return "app";
  const app = /^(.*?\/[^/]+\.app)\//.exec(exe);
  if (app && !/\.framework\//.test(app[1]) && !CLAUDE_AGENT_BUNDLE_RE.test(app[1])) return "bundle";
  return null;
}

function bundleRoot(exe: string): string | null {
  return /^(.*?\/[^/]+\.app)\//.exec(exe)?.[1] ?? null;
}

export class ProcTable {
  private readonly intervalMs: number;
  private readonly run: (args: string[]) => Promise<string>;
  private readonly now: () => number;
  private procs = new Map<number, ProcInfo>();
  private agents: AgentProcess[] = [];
  private bySession = new Map<string, AgentProcess>();
  private signature = "";
  private inFlight: Promise<void> | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private listeners = new Set<(agents: AgentProcess[]) => void>();
  /** Czas ostatniego udanego odświeżenia (ms); 0 = jeszcze nigdy. */
  updatedAt = 0;
  /** Czy ostatnie odświeżenie się udało. Po błędzie tabela trzyma poprzednią migawkę. */
  ok = false;

  constructor(opts: ProcTableOptions = {}) {
    this.intervalMs = opts.intervalMs ?? 2000;
    this.run = opts.run ?? defaultRun;
    this.now = opts.now ?? Date.now;
  }

  start(): void {
    if (this.timer) return;
    void this.refresh();
    this.timer = setInterval(() => void this.refresh(), this.intervalMs);
    this.timer.unref?.();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** Jedno odświeżenie; równoległe wywołania dostają tę samą obietnicę. Nigdy nie odrzuca.
   *  `fresh: true` gwarantuje migawkę z `ps` uruchomionego PO wywołaniu: gdy w locie jest
   *  odświeżenie (np. okresowe) wystartowane wcześniej, czeka na nie i odpala następne — peer guard
   *  szuka procesu-klienta, który mógł powstać już po starcie trwającego `ps`. */
  refresh(opts: { fresh?: boolean } = {}): Promise<void> {
    if (this.inFlight && opts.fresh) return this.inFlight.then(() => this.refresh());
    if (this.inFlight) return this.inFlight;
    const p = this.run([...PS_ARGS])
      .then((out) => this.apply(parsePsOutput(out)))
      .catch(() => { this.ok = false; })
      .finally(() => { this.inFlight = null; });
    this.inFlight = p;
    return p;
  }

  /** Subskrypcja zmian zbioru agentSessions (pid / sessionId / tty). Zwraca wypisanie. */
  onChange(cb: (agents: AgentProcess[]) => void): () => void {
    this.listeners.add(cb);
    return () => { this.listeners.delete(cb); };
  }

  get(pid: number): ProcInfo | undefined {
    return this.procs.get(pid);
  }

  /** Przodkowie od rodzica w górę; zatrzymuje się na brakującym pidzie, cyklu albo po `max`. */
  ancestors(pid: number, max = 32): ProcInfo[] {
    const out: ProcInfo[] = [];
    const seen = new Set<number>([pid]);
    let cur = this.procs.get(pid);
    while (cur && out.length < max) {
      const parent = this.procs.get(cur.ppid);
      if (!parent || seen.has(parent.pid)) break;
      seen.add(parent.pid);
      out.push(parent);
      cur = parent;
    }
    return out;
  }

  isDescendant(pid: number, ancestorPid: number): boolean {
    if (pid === ancestorPid) return false;
    return this.ancestors(pid).some((p) => p.pid === ancestorPid);
  }

  agentSessions(): AgentProcess[] {
    return this.agents;
  }

  ttyOf(sessionId: string): string | null {
    return this.bySession.get(sessionId.toLowerCase())?.tty ?? null;
  }

  pidOf(sessionId: string): number | null {
    return this.bySession.get(sessionId.toLowerCase())?.pid ?? null;
  }

  /** Aplikacja hostująca terminal procesu: spacer od pid w górę, pierwszy rozpoznany
   *  gospodarz wygrywa; hostPid to najbardziej zewnętrzny ciągły proces tego gospodarza.
   *  Nieznana paczka .app (Cursor, VS Code…) zatrzymuje spacer jako "unknown" — jak
   *  core/host-app.ts, który staje na pierwszej .app spoza .framework. `login` jest
   *  przezroczysty (Terminal/iTerm → login → shell). */
  hostOf(pid: number): ProcHost {
    const self = this.procs.get(pid);
    if (!self) return { app: "unknown", hostPid: null };
    const chain = [self, ...this.ancestors(pid)];
    for (let i = 0; i < chain.length; i++) {
      const kind = classify(chain[i]);
      if (!kind) continue;
      let top = chain[i];
      const root = bundleRoot(top.exe);
      for (let j = i + 1; j < chain.length; j++) {
        const k = classify(chain[j]);
        if (k !== kind || (kind === "bundle" && bundleRoot(chain[j].exe) !== root)) break;
        top = chain[j];
      }
      return { app: kind === "bundle" ? "unknown" : kind, hostPid: top.pid };
    }
    return { app: "unknown", hostPid: null };
  }

  /** Odpowiednik core/host-app.ts hostOf na migawce (bez `ps` na żądanie): tty procesu, łańcuch
   *  od pid w górę (maks. 14 poziomów, bez pid ≤ 1) aż do pierwszej paczki .app spoza .framework
   *  włącznie, jej nazwa i ścieżka. null, gdy tabela nie zna pid (wołający odświeża ją w tle). */
  hostApp(pid: number): HostApp | null {
    const self = this.procs.get(pid);
    if (!self) return null;
    const out: HostApp = { app: null, appPath: null, tty: self.tty ? `/dev/${self.tty}` : null, chain: [] };
    let cur = pid;
    for (let depth = 0; depth < 14 && cur > 1; depth++) {
      out.chain.push(cur);
      const p = this.procs.get(cur);
      if (!p) break;
      const app = /^(.*?\/([^/]+)\.app)\//.exec(p.exe);
      if (app && !/\.framework\//.test(app[1]) && !CLAUDE_AGENT_BUNDLE_RE.test(app[1])) {
        out.appPath = app[1];
        out.app = app[2];
        break;
      }
      cur = p.ppid;
    }
    return out;
  }

  private apply(list: ProcInfo[]): void {
    const procs = new Map<number, ProcInfo>();
    for (const p of list) procs.set(p.pid, p);
    const agents: AgentProcess[] = [];
    for (const p of list) {
      const a = agentOf(p);
      if (!a) continue;
      // Wrapper i jego dziecko tego samego agenta z tą samą sesją = jeden agent (zostaje zewnętrzny).
      const parent = procs.get(p.ppid);
      const pa = parent ? agentOf(parent) : null;
      if (pa && pa.agent === a.agent && pa.sessionId === a.sessionId) continue;
      agents.push(a);
    }
    agents.sort((x, y) => x.pid - y.pid);
    const bySession = new Map<string, AgentProcess>();
    for (const a of agents) if (a.sessionId && !bySession.has(a.sessionId)) bySession.set(a.sessionId, a);
    this.procs = procs;
    this.agents = agents;
    this.bySession = bySession;
    this.updatedAt = this.now();
    this.ok = true;
    const sig = agents.map((a) => `${a.pid}:${a.agent}:${a.sessionId ?? ""}:${a.tty ?? ""}`).join("|");
    if (sig === this.signature) return;
    this.signature = sig;
    for (const cb of [...this.listeners]) {
      try { cb(agents); } catch {}
    }
  }
}

function defaultRun(args: string[]): Promise<string> {
  return new Promise((resolve, reject) => {
    execFile("ps", args, { timeout: 5000, maxBuffer: 32 * 1024 * 1024, encoding: "utf8" }, (err, stdout) => {
      if (err) reject(err);
      else resolve(stdout);
    });
  });
}
