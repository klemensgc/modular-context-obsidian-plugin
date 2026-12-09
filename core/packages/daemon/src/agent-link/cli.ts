/** `dockd agent-link install|uninstall|status|refresh [--dry-run] [--json] [--expect <sha>] [--claude-dir <abs>] [--app <abs>]`
 *  — warstwa CLI nad `runAgentLink` (`link.ts`). `main.ts` oddaje tu `argv.slice(1)`, gdy `argv[0] === "agent-link"`.
 *
 *  Katalog Claude: `--claude-dir` > `CLAUDE_CONFIG_DIR` z env (pusta wartość = domyślny, bez pytania powłoki) >
 *  `CLAUDE_CONFIG_DIR` z powłoki logowania (`io.loginVar`, tylko z jawnie podanego `io`, jak w `hooks/cli.ts`) >
 *  `~/.claude`. Pakiet aplikacji (pierwszy kandydat skryptu): `--app` > pakiet, z którego uruchomiono `dockd.cjs`.
 *  `<dir>` usługi z `resolveDockPaths(env)` (`MC_DOCK_DIR`), flaga deweloperska `--client-dir`.
 *
 *  Dokument `--json` ma kształt dokumentu `dockd hooks … --json` (`schema: 1`, `command`, `result`, `exitCode`,
 *  `expect`, `files[{target, path, status, diff, before, after, changes}]`, `summary`, `backups`, `warnings[{code, message, path}]`,
 *  `error?`), więc aplikacja czyta go tym samym dekoderem; `files[].state` dochodzi przy `status`.
 *  Kody wyjścia: 0 wynik; 1 `status` inny niż `ok`, `changed-since-preview`, blokada, błąd I/O; 2 odmowa i złe
 *  użycie. Polecenie niczego nie uruchamia i nie zmienia ustawień aplikacji. */
import { homedir } from "node:os";
import { loginShellVar } from "../core/login-env";
import { HooksLockedError } from "../hooks/hooks-lock";
import { absolutePath } from "../hooks/install";
import { EXPECT_RE } from "../hooks/plan";
import { locateDockd } from "../node-path";
import { DockPathsError, resolveDockPaths } from "../paths";
import { LinkChangedError, LinkRefusal, runAgentLink, type LinkCommand, type LinkDeps, type LinkReport } from "./link";

export const AGENT_LINK_SCHEMA = 1;

export interface AgentLinkArgs {
  command: LinkCommand;
  json: boolean;
  dryRun: boolean;
  expect: string | null;
  claudeDir: string | null;
  app: string | null;
  clientDir: string | null;
}

export class AgentLinkUsageError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "AgentLinkUsageError";
  }
}

const COMMANDS: ReadonlyArray<LinkCommand> = ["install", "uninstall", "status", "refresh"];
const BOOL = new Set(["--json", "--dry-run"]);
const VALUE = new Set(["--expect", "--claude-dir", "--app", "--client-dir"]);
const ACCEPTS: Readonly<Record<LinkCommand, ReadonlySet<string>>> = {
  install: new Set(["--json", "--dry-run", "--expect", "--claude-dir", "--app", "--client-dir"]),
  uninstall: new Set(["--json", "--dry-run", "--expect", "--claude-dir", "--client-dir"]),
  status: new Set(["--json", "--claude-dir", "--app", "--client-dir"]),
  refresh: new Set(["--json", "--dry-run", "--claude-dir", "--app", "--client-dir"]),
};

export const AGENT_LINK_USAGE = [
  "użycie: dockd agent-link install   [--json] [--dry-run] [--expect <sha>] [--claude-dir <abs>] [--app <abs>]",
  "        dockd agent-link uninstall [--json] [--dry-run] [--expect <sha>] [--claude-dir <abs>]",
  "        dockd agent-link status    [--json] [--claude-dir <abs>] [--app <abs>]",
  "        dockd agent-link refresh   [--json] [--dry-run] [--app <abs>]",
  "  deweloperskie: --client-dir <katalog>",
].join("\n") + "\n";

export function parseAgentLinkArgs(argv: ReadonlyArray<string>): AgentLinkArgs {
  let command: LinkCommand | null = null;
  const seen = new Map<string, string | true>();
  for (let i = 0; i < argv.length; i++) {
    const token = argv[i];
    if (!token.startsWith("-")) {
      if (command !== null) throw new AgentLinkUsageError(`nieoczekiwany argument: ${token}`);
      if (!(COMMANDS as ReadonlyArray<string>).includes(token)) throw new AgentLinkUsageError(`nieznane polecenie: ${token}`);
      command = token as LinkCommand;
      continue;
    }
    const eq = token.indexOf("=");
    const name = eq > 0 ? token.slice(0, eq) : token;
    if (BOOL.has(name)) {
      if (eq > 0) throw new AgentLinkUsageError(`flaga ${name} nie przyjmuje wartości`);
      seen.set(name, true);
    } else if (VALUE.has(name)) {
      const value = eq > 0 ? token.slice(eq + 1) : argv[++i];
      if (value === undefined || value === "") throw new AgentLinkUsageError(`flaga ${name} wymaga wartości`);
      seen.set(name, value);
    } else {
      throw new AgentLinkUsageError(`nieznana flaga: ${name}`);
    }
  }
  if (command === null) throw new AgentLinkUsageError("brak polecenia (install, uninstall, status albo refresh)");
  for (const name of seen.keys()) {
    if (!ACCEPTS[command].has(name)) throw new AgentLinkUsageError(`flaga ${name} nie dotyczy polecenia ${command}`);
  }
  const str = (n: string): string | null => { const v = seen.get(n); return typeof v === "string" ? v : null; };
  const expect = str("--expect");
  if (expect !== null && !EXPECT_RE.test(expect)) throw new AgentLinkUsageError("--expect musi mieć 64 znaki hex (pole expect z podglądu)");
  for (const n of ["--claude-dir", "--app", "--client-dir"]) {
    const v = str(n);
    if (v !== null && (!v.startsWith("/") || v.includes("\0"))) throw new AgentLinkUsageError(`${n} musi być ścieżką absolutną`);
  }
  return { command, json: seen.has("--json"), dryRun: seen.has("--dry-run"), expect, claudeDir: str("--claude-dir"),
    app: str("--app"), clientDir: str("--client-dir") };
}

export interface AgentLinkIo {
  stdout(text: string): void | Promise<void>;
  stderr(text: string): void | Promise<void>;
  env: Readonly<Record<string, string | undefined>>;
  cwd: string;
  /** Ścieżka uruchomionego `dockd.cjs` (pakiet aplikacji = pierwszy kandydat). */
  script: string;
  loginVar?: (name: string) => Promise<string | null>;
}

const write = (stream: NodeJS.WriteStream) => (text: string) =>
  new Promise<void>((resolve) => { stream.write(text, () => resolve()); });

export function processAgentLinkIo(): AgentLinkIo {
  return { stdout: write(process.stdout), stderr: write(process.stderr), env: process.env, cwd: process.cwd(),
    script: process.argv[1] ?? "", loginVar: (name) => loginShellVar(name, { env: process.env }) };
}

/** Katalog konfiguracji Claude (opis w nagłówku). */
export async function claudeConfigDir(args: AgentLinkArgs, io: AgentLinkIo, home: string): Promise<string> {
  if (args.claudeDir !== null) return absolutePath(args.claudeDir, { home, cwd: io.cwd });
  let value = io.env.CLAUDE_CONFIG_DIR;
  if (value === undefined && io.loginVar) value = (await io.loginVar("CLAUDE_CONFIG_DIR").catch(() => null)) ?? undefined;
  return absolutePath(value ? value : "~/.claude", { home, cwd: io.cwd });
}

export interface AgentLinkError { kind: "refusal" | "usage" | "changed-since-preview" | "locked" | "io"; code: string; message: string; path: string | null; exitCode: 1 | 2 }

export interface AgentLinkOutcome { command: LinkCommand | null; dryRun: boolean; report: LinkReport | null; error: AgentLinkError | null }

export function classifyAgentLinkError(e: unknown): AgentLinkError {
  if (e instanceof AgentLinkUsageError || e instanceof DockPathsError) return { kind: "usage", code: "usage", message: e.message, path: null, exitCode: 2 };
  if (e instanceof LinkRefusal) return { kind: "refusal", code: e.code, message: e.message, path: e.path, exitCode: 2 };
  if (e instanceof LinkChangedError) return { kind: "changed-since-preview", code: "changed-since-preview", message: e.message, path: null, exitCode: 1 };
  if (e instanceof HooksLockedError) return { kind: "locked", code: "locked", message: "Another modularOS step is writing these files. Try again in a moment.", path: e.path, exitCode: 1 };
  const errno = e as NodeJS.ErrnoException | null;
  if (errno && typeof errno.code === "string" && /^E[A-Z0-9]+$/.test(errno.code)) {
    const path = typeof errno.path === "string" ? errno.path : null;
    return { kind: "io", code: errno.code, message: path ? `${errno.code}: ${path}` : errno.code, path, exitCode: 1 };
  }
  return { kind: "io", code: "unexpected", message: "unexpected error", path: null, exitCode: 1 };
}

export async function runAgentLinkCli(argv: ReadonlyArray<string>, io: AgentLinkIo, deps: LinkDeps = {}): Promise<AgentLinkOutcome> {
  let args: AgentLinkArgs | null = null;
  try {
    args = parseAgentLinkArgs(argv);
    const home = absolutePath(io.env.HOME || homedir(), { cwd: io.cwd });
    const clientDir = args.clientDir ?? resolveDockPaths({ env: { ...io.env }, home }).dir;
    const claudeDir = await claudeConfigDir(args, io, home);
    const app = args.app ?? (await locateDockd(io.script)).bundleApp;
    const report = await runAgentLink({ command: args.command, dryRun: args.dryRun, expect: args.expect, home, claudeDir,
      clientDir: absolutePath(clientDir, { home, cwd: io.cwd }), app }, deps);
    return { command: args.command, dryRun: args.dryRun, report, error: null };
  } catch (e) {
    const command = args?.command ?? (COMMANDS.find((c) => argv.includes(c)) ?? null);
    return { command, dryRun: args?.dryRun ?? argv.includes("--dry-run"), report: null, error: classifyAgentLinkError(e) };
  }
}

export function agentLinkExitCode(o: AgentLinkOutcome): number {
  if (o.error) return o.error.exitCode;
  if (o.report?.command === "status") return o.report.result === "ok" ? 0 : 1;
  return 0;
}

/** Dokument `--json` (kształt dokumentu `dockd hooks`). */
export function agentLinkJson(o: AgentLinkOutcome): Record<string, unknown> {
  const exitCode = agentLinkExitCode(o);
  const base = { schema: AGENT_LINK_SCHEMA, command: o.command, dryRun: o.dryRun };
  if (o.error || !o.report) {
    const e = o.error ?? classifyAgentLinkError(null);
    return { ...base, result: e.kind === "refusal" ? "refused" : "error", exitCode, expect: null, files: [], launcher: null,
      server: null, claude: null, error: { kind: e.kind, code: e.code, message: e.message, path: e.path, hint: null },
      summary: e.message, backups: [], warnings: [], restartSessions: false, codexTrustInvalidated: false };
  }
  const r = o.report;
  return { ...base, command: r.command, dryRun: r.dryRun, result: r.result, exitCode, expect: r.expect,
    files: r.files.map((f) => ({ target: f.target, path: f.path, status: f.status, ...(f.state ? { state: f.state } : {}),
      diff: f.diff, before: f.before, after: f.after, changes: f.changes, reformat: false })),
    launcher: null, server: null, claude: null, summary: r.summary, backups: r.backups,
    warnings: r.warnings.map((w) => ({ code: w.code, message: w.message, path: w.path })), restartSessions: false, codexTrustInvalidated: false };
}

export function agentLinkText(o: AgentLinkOutcome): { stdout: string; stderr: string } {
  if (o.error || !o.report) {
    const e = o.error ?? classifyAgentLinkError(null);
    if (e.kind === "usage") return { stdout: "", stderr: `dockd agent-link: ${e.message}\n${AGENT_LINK_USAGE}` };
    return { stdout: "", stderr: `${e.kind === "refusal" ? "ODMOWA" : "BŁĄD"}: ${e.message}\n` };
  }
  const r = o.report;
  let stdout = "";
  if (r.command === "status") {
    for (const f of r.files) stdout += `${f.target}: ${f.state} (${f.path})\n`;
  } else if (r.dryRun) {
    for (const f of r.files) stdout += `=== ${f.path} (${f.status})\n`;
  }
  stdout += `${r.summary}\n`;
  if (r.dryRun) stdout += `Podgląd — nic nie zapisano. Zatwierdź: dockd agent-link ${r.command}\n`;
  for (const b of r.backups) stdout += `Kopia zapasowa: ${b}\n`;
  const stderr = r.warnings.map((w) => `ostrzeżenie: ${w.message}\n`).join("");
  return { stdout, stderr };
}

export async function agentLinkMain(argv: ReadonlyArray<string>, io: Partial<AgentLinkIo> = {}, deps: LinkDeps = {}): Promise<number> {
  const full: AgentLinkIo = { ...processAgentLinkIo(), ...io };
  if (!io.loginVar) delete full.loginVar;
  const outcome = await runAgentLinkCli(argv, full, deps);
  if (argv.includes("--json")) {
    await full.stdout(`${JSON.stringify(agentLinkJson(outcome), null, 2)}\n`);
  } else {
    const t = agentLinkText(outcome);
    if (t.stdout) await full.stdout(t.stdout);
    if (t.stderr) await full.stderr(t.stderr);
  }
  return agentLinkExitCode(outcome);
}
