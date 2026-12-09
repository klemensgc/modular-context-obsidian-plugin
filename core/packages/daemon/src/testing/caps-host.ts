/** Atrapy rundy nocnej (WP-NOC K.5, K.6): host terminali z możliwościami (`caps`) i wywołaniami spawn/keys,
 *  atrapa Terminal.app i DockCore z projektami w tymczasowym $HOME (/private/tmp/mo-noc-demon-*). Nigdy
 *  prawdziwy claude/codex ani osascript. */
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { join } from "node:path";
import type { HostCap, HostCmdArgs, HostOpenResult, SpawnRequest } from "@mc/shared";
import { AgentProjects, ProjectError } from "../core/agent-projects";
import { ProjectRegistry } from "../core/projects";
import type { TerminalAppLike } from "../terminal-app";
import type { HostRegistry } from "../hosts";
import type { DockCore, DockCoreDeps } from "../dock-core";
import { FakeHost } from "./fake-host";
import { baseFixture, coreFromFixture } from "./fixtures";
import type { DockFixture } from "./legacy-collect";

/** FakeHost z możliwościami i rejestrem wywołań spawn/keys. */
export class CapsHost extends FakeHost {
  spawns: HostCmdArgs["spawn"][] = [];
  keys: HostCmdArgs["keys"][] = [];
  spawnResult: HostOpenResult = { ok: true, termId: "obsidian:1:9", view: { index: 0 }, slot: { termNo: 9, index: 1 } };
  keyResult: { ok: true } | { ok: false; reason: "busy" | "gone" | "write-failed" } = { ok: true };
  throwOnSpawn = false;
  constructor(hostId: string, readonly caps: HostCap[] | undefined, views: ConstructorParameters<typeof FakeHost>[0] = []) {
    super(views);
    (this as { hello: unknown }).hello = { hostId, app: "obsidian", pid: 1, vaultPath: "/Users/x/vault", ...(caps ? { caps } : {}) };
  }
  async openSpawn(req: HostCmdArgs["spawn"]): Promise<HostOpenResult> {
    if (this.throwOnSpawn) throw new Error("boom /secret/path");
    this.spawns.push(req);
    return this.spawnResult;
  }
  async sendKey(req: HostCmdArgs["keys"]) { this.keys.push(req); return this.keyResult; }
}

export function fakeTerminal(): TerminalAppLike & { opened: string[]; result: { ok: true; tty: null } | { ok: false; error: "tcc" } } {
  const t = {
    opened: [] as string[], result: { ok: true, tty: null } as { ok: true; tty: null } | { ok: false; error: "tcc" },
    lastTcc: "not-checked" as const,
    listTabs: async () => ({ ok: false as const, error: "error" as const }),
    readTab: async () => ({ ok: false as const, error: "error" as const }),
    focusTab: async () => "error" as const,
    sendToTab: async () => "error" as const,
    openInNewWindow: async (cmd: string) => { t.opened.push(cmd); return t.result; },
    probeTcc: async () => "error" as const,
  };
  return t as never;
}

export async function spawnRig(t: { after(fn: () => void): void }, o: { host?: FakeHost | HostRegistry; terminal?: boolean; codex?: boolean; claude?: boolean; now?: () => number; fx?: Partial<DockFixture>; deps?: Partial<DockCoreDeps> } = {}) {
  const H = mkdtempSync("/private/tmp/mo-noc-demon-sp-");
  t.after(() => rmSync(H, { recursive: true, force: true }));
  for (const d of ["proj/x", "dock", "Library/y"]) mkdirSync(join(H, d), { recursive: true });
  const logs: [string, Record<string, unknown> | undefined][] = [];
  const projects = new AgentProjects({ file: join(H, "dock/agent-projects.json"), home: H, exclude: [join(H, "dock")],
    registry: new ProjectRegistry(join(H, "dock/projects.json"), { home: H, exclude: [join(H, "dock")] }) });
  await projects.load();
  const group = await projects.group({ name: "G", cwd: join(H, "proj/x") }, () => []);
  const term = fakeTerminal();
  const fx = baseFixture("spawn", o.fx ?? {});
  let clock = 1_800_000_000_000;
  const { core, host } = await coreFromFixture(fx, {
    ...(o.host ? { host: o.host as never } : {}),
    projects,
    claudeBin: o.claude === false ? null : "/opt/fake/claude",
    codexBin: () => (o.codex ? "/opt/fake/codex" : null),
    terminalApp: o.terminal ? term : null,
    log: (e, f) => { logs.push([e, f as Record<string, unknown> | undefined]); },
    now: o.now ?? (() => clock),
    ...(o.deps ?? {}),
  });
  t.after(() => core.stop());
  const req = (over: Partial<SpawnRequest> = {}): SpawnRequest =>
    ({ project: group.id, prompt: "Fix the README", provider: "claude", name: null, target: "auto", hostId: null, ...over });
  const spawn = (over: Partial<SpawnRequest> = {}) => core.spawnAgent!(req(over), null);
  const fail = async (p: Promise<unknown>, status: number, error: string) => {
    await assert.rejects(p, (e: unknown) => e instanceof ProjectError && e.status === status && e.body.error === error, `${status} ${error}`);
  };
  return { H, fx, core: core as DockCore, host, projects, group, term, logs, spawn, fail, tick: (ms: number) => { clock += ms; fx.now = clock; } };
}

