/** `dockd ask-link install|uninstall|status [--json] [--claude-dir <abs>] [--claude-version <v>] [--client-dir <dir>] [--port <n>]`
 *  — the CLI over `runAskLink` (`link.ts`). `main.ts` hands `argv.slice(1)` here when `argv[0] === "ask-link"`.
 *
 *  Claude directory: `--claude-dir` > `CLAUDE_CONFIG_DIR` (env, then the login shell) > `~/.claude`. Claude Code
 *  version: `--claude-version` > the running service's `GET /api/health` (`claude.version`, 2 s; never `claude`
 *  itself). Not known = the skill without the hook. `<dir>` and port of the service from `resolveDockPaths(env)`.
 *
 *  `--json`: `{schema: 1, command, result, exitCode, skill, hook, paths, backups, warnings, summary, error?}`.
 *  Exit codes: 0 result (status: `ok`); 1 status other than `ok`, lock, I/O; 2 refusal and wrong usage. */
import { request } from "node:http";
import { homedir } from "node:os";
import { HooksLockedError } from "../hooks/hooks-lock";
import { absolutePath } from "../hooks/install";
import { DockPathsError, resolveDockPaths } from "../paths";
import { claudeConfigDir, processAgentLinkIo, type AgentLinkIo } from "../agent-link/cli";
import { AskLinkRefusal, runAskLink, type AskLinkCommand, type AskLinkDeps, type AskLinkReport } from "./link";

export const ASK_LINK_SCHEMA = 1;
const COMMANDS: readonly AskLinkCommand[] = ["install", "uninstall", "status"];
const VALUE = new Set(["--claude-dir", "--claude-version", "--client-dir", "--port"]);
const VERSION_RE = /^\d{1,4}\.\d{1,4}\.\d{1,5}$/;

export class AskLinkUsageError extends Error {}

export interface AskLinkArgs { command: AskLinkCommand; json: boolean; claudeDir: string | null; claudeVersion: string | null; clientDir: string | null; port: number | null }

export function parseAskLinkArgs(argv: readonly string[]): AskLinkArgs {
  let command: AskLinkCommand | null = null;
  const seen = new Map<string, string | true>();
  for (let i = 0; i < argv.length; i++) {
    const t = argv[i];
    if (!t.startsWith("-")) {
      if (command !== null || !(COMMANDS as readonly string[]).includes(t)) throw new AskLinkUsageError(`unexpected argument: ${t}`);
      command = t as AskLinkCommand;
      continue;
    }
    const eq = t.indexOf("=");
    const name = eq > 0 ? t.slice(0, eq) : t;
    if (name === "--json" && eq < 0) { seen.set(name, true); continue; }
    if (!VALUE.has(name)) throw new AskLinkUsageError(`unknown flag: ${name}`);
    const v = eq > 0 ? t.slice(eq + 1) : argv[++i];
    if (!v) throw new AskLinkUsageError(`${name} needs a value`);
    seen.set(name, v);
  }
  if (!command) throw new AskLinkUsageError("no command (install, uninstall or status)");
  const str = (n: string): string | null => { const v = seen.get(n); return typeof v === "string" ? v : null; };
  for (const n of ["--claude-dir", "--client-dir"]) { const v = str(n); if (v !== null && (!v.startsWith("/") || v.includes("\0"))) throw new AskLinkUsageError(`${n} must be an absolute path`); }
  const ver = str("--claude-version");
  if (ver !== null && !VERSION_RE.test(ver)) throw new AskLinkUsageError("--claude-version must look like 2.1.341");
  const portRaw = str("--port");
  const port = portRaw === null ? null : Number(portRaw);
  if (port !== null && (!Number.isInteger(port) || port < 1025 || port > 65535)) throw new AskLinkUsageError("--port must be 1025..65535");
  return { command, json: seen.has("--json"), claudeDir: str("--claude-dir"), claudeVersion: ver, clientDir: str("--client-dir"), port };
}

/** `claude.version` from the running service (2 s); null = not known. */
export function serviceClaudeVersion(port: number, timeoutMs = 2000): Promise<string | null> {
  return new Promise((resolve) => {
    const req = request({ host: "127.0.0.1", port, path: "/api/health", method: "GET", headers: { "X-MC-Dock": "1", Accept: "application/json" }, timeout: timeoutMs }, (res) => {
      const parts: Buffer[] = [];
      let size = 0;
      res.on("data", (c: Buffer) => { size += c.length; if (size < 256 * 1024) parts.push(c); });
      res.on("end", () => {
        try {
          const v = (JSON.parse(Buffer.concat(parts).toString("utf8")) as { claude?: { version?: unknown } })?.claude?.version;
          resolve(typeof v === "string" && VERSION_RE.test(v) ? v : null);
        } catch { resolve(null); }
      });
      res.on("error", () => resolve(null));
    });
    req.on("timeout", () => { req.destroy(); resolve(null); });
    req.on("error", () => resolve(null));
    req.end();
  });
}

export interface AskLinkOutcome { command: AskLinkCommand | null; report: AskLinkReport | null; error: { kind: "refusal" | "usage" | "locked" | "io"; code: string; message: string; path: string | null } | null }

export async function runAskLinkCli(argv: readonly string[], io: AgentLinkIo, deps: AskLinkDeps & { version?: (port: number) => Promise<string | null> } = {}): Promise<AskLinkOutcome> {
  let args: AskLinkArgs | null = null;
  try {
    args = parseAskLinkArgs(argv);
    const home = absolutePath(io.env.HOME || homedir(), { cwd: io.cwd });
    const dock = resolveDockPaths({ env: { ...io.env }, home });
    const port = args.port ?? dock.port;
    const claudeDir = await claudeConfigDir({ command: "status", json: false, dryRun: false, expect: null, claudeDir: args.claudeDir, app: null, clientDir: null }, io, home);
    const claudeVersion = args.claudeVersion ?? (args.command === "uninstall" ? null : await (deps.version ?? serviceClaudeVersion)(port));
    const report = await runAskLink({ command: args.command, claudeDir, clientDir: absolutePath(args.clientDir ?? dock.dir, { home, cwd: io.cwd }), port, claudeVersion }, deps);
    return { command: args.command, report, error: null };
  } catch (e) {
    const command = args?.command ?? (COMMANDS.find((c) => argv.includes(c)) ?? null);
    if (e instanceof AskLinkUsageError || e instanceof DockPathsError) return { command, report: null, error: { kind: "usage", code: "usage", message: e.message, path: null } };
    if (e instanceof AskLinkRefusal) return { command, report: null, error: { kind: "refusal", code: e.code, message: e.message, path: e.path } };
    if (e instanceof HooksLockedError) return { command, report: null, error: { kind: "locked", code: "locked", message: "Another modularOS step is writing these files. Try again in a moment.", path: e.path } };
    const errno = e as NodeJS.ErrnoException | null;
    const code = errno && typeof errno.code === "string" && /^E[A-Z0-9]+$/.test(errno.code) ? errno.code : "unexpected";
    return { command, report: null, error: { kind: "io", code, message: code, path: typeof errno?.path === "string" ? errno.path : null } };
  }
}

export function askLinkExitCode(o: AskLinkOutcome): number {
  if (o.error) return o.error.kind === "usage" || o.error.kind === "refusal" ? 2 : 1;
  if (o.report?.command === "status") return o.report.result === "ok" ? 0 : 1;
  return 0;
}

export function askLinkJson(o: AskLinkOutcome): Record<string, unknown> {
  const exitCode = askLinkExitCode(o);
  if (o.error || !o.report) {
    return { schema: ASK_LINK_SCHEMA, command: o.command, result: o.error?.kind === "refusal" ? "refused" : "error", exitCode, skill: null, hook: null,
      paths: null, backups: [], warnings: [], summary: o.error?.message ?? "error", error: o.error };
  }
  const r = o.report;
  return { schema: ASK_LINK_SCHEMA, command: r.command, result: r.result, exitCode, skill: r.skill, hook: r.hook, paths: r.paths,
    backups: r.backups, warnings: r.warnings, summary: r.summary };
}

export async function askLinkMain(argv: readonly string[], io: Partial<AgentLinkIo> = {}, deps: AskLinkDeps & { version?: (port: number) => Promise<string | null> } = {}): Promise<number> {
  const full: AgentLinkIo = { ...processAgentLinkIo(), ...io };
  if (!io.loginVar && io.env) delete full.loginVar;
  const o = await runAskLinkCli(argv, full, deps);
  if (argv.includes("--json")) await full.stdout(`${JSON.stringify(askLinkJson(o), null, 2)}\n`);
  else if (o.error) await full.stderr(`dockd ask-link: ${o.error.message}\n`);
  else {
    const r = o.report!;
    await full.stdout(`${r.command === "status" ? `skill: ${r.skill}\nhook: ${r.hook}\n` : ""}${r.summary}\n${r.backups.map((b) => `Backup: ${b}\n`).join("")}`);
    if (r.warnings.length) await full.stderr(r.warnings.map((w) => `warning: ${w.message}\n`).join(""));
  }
  return askLinkExitCode(o);
}
