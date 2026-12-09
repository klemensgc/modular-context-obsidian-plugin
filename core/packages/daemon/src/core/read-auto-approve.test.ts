import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { autoApproveReadsSetting, autoReadAllowOutput, autoReadVerdict, looksSecret, type AutoReadEnv } from "./read-auto-approve";
import { HookIntake } from "./hook-intake";
import { ControlBridge } from "./control-bridge";
import { SessionStore } from "../session-store";
import { defaultPeerPolicy, type PeerInfo } from "./peer-guard";
import type { AgentEvent } from "../state";

const SID = "5a9c2e10-0000-4000-8000-0000000000aa";

/** Projekt w katalogu tymczasowym, osobny dom, plik poza projektem i dowiązanie do niego. */
function box(t: { after: (fn: () => void) => void }) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "auto-read-")));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const home = join(root, "home");
  const project = join(root, "work", "app");
  const outside = join(root, "work", "other");
  for (const d of [home, join(project, "src"), outside, join(project, ".ssh")]) mkdirSync(d, { recursive: true });
  writeFileSync(join(project, "src", "index.ts"), "export {};\n");
  writeFileSync(join(project, ".env"), "TOKEN=x\n");
  writeFileSync(join(project, "deploy.pem"), "x\n");
  writeFileSync(join(outside, "notes.txt"), "x\n");
  symlinkSync(join(outside, "notes.txt"), join(project, "link.txt"));
  symlinkSync(outside, join(project, "linkdir"));
  return { root, home, project, outside };
}

function req(project: string, tool: string, input: Record<string, unknown>, extra: Record<string, unknown> = {}): Record<string, unknown> {
  return { session_id: SID, hook_event_name: "PermissionRequest", cwd: project, permission_mode: "default",
    tool_name: tool, tool_input: input, mc_agent: "claude", ...extra };
}

const on = (home: string): AutoReadEnv => ({ enabled: true, home });

test("auto-read: Read, LS, Glob and Grep inside the project are approved", async (t) => {
  const b = box(t);
  const env = on(b.home);
  assert.deepEqual(await autoReadVerdict(req(b.project, "Read", { file_path: join(b.project, "src", "index.ts") }), env), { allow: true, tool: "Read" });
  assert.deepEqual(await autoReadVerdict(req(b.project, "Read", { file_path: "src/index.ts", offset: 1, limit: 20 }), env), { allow: true, tool: "Read" });
  assert.equal((await autoReadVerdict(req(b.project, "LS", { path: join(b.project, "src") }), env)).allow, true);
  assert.equal((await autoReadVerdict(req(b.project, "Glob", { pattern: "src/**/*.ts" }), env)).allow, true);
  assert.equal((await autoReadVerdict(req(b.project, "Grep", { pattern: "export", path: "src" }), env)).allow, true);
  assert.equal((await autoReadVerdict(req(b.project, "Grep", { pattern: "export", path: "src/index.ts", output_mode: "content" }), env)).allow, true);
});

test("auto-read: (a) the switch off (the default) always asks", async (t) => {
  const b = box(t);
  const r = req(b.project, "Read", { file_path: "src/index.ts" });
  assert.deepEqual(await autoReadVerdict(r, { enabled: false, home: b.home }), { allow: false, reason: "disabled" });
  assert.deepEqual(await autoReadVerdict(r, { home: b.home } as AutoReadEnv), { allow: false, reason: "disabled" });
  assert.equal(autoApproveReadsSetting(undefined), false);
  assert.equal(autoApproveReadsSetting({}), false);
  assert.equal(autoApproveReadsSetting({ autoApproveReads: "true" }), false);
  assert.equal(autoApproveReadsSetting({ autoApproveReads: true }), true);
});

test("auto-read: (b) only side-effect-free read tools; never Bash, web, MCP or Codex", async (t) => {
  const b = box(t);
  const env = on(b.home);
  for (const tool of ["Bash", "WebFetch", "WebSearch", "Write", "Edit", "NotebookEdit", "mcp__files__read_file", "Task", "AskUserQuestion"]) {
    assert.deepEqual(await autoReadVerdict(req(b.project, tool, { file_path: "src/index.ts" }), env), { allow: false, reason: "tool" }, tool);
  }
  assert.deepEqual(await autoReadVerdict(req(b.project, "Bash", { command: "cat src/index.ts" }), env), { allow: false, reason: "tool" });
  assert.deepEqual(await autoReadVerdict(req(b.project, "Read", { file_path: "src/index.ts" }, { mc_agent: "codex" }), env), { allow: false, reason: "not-claude" });
  assert.deepEqual(await autoReadVerdict(req(b.project, "Read", { file_path: "src/index.ts" }, { hook_event_name: "PreToolUse" }), env), { allow: false, reason: "not-permission-request" });
});

test("auto-read: (c) every path, after symlinks, stays inside the session project", async (t) => {
  const b = box(t);
  const env = on(b.home);
  const no = async (tool: string, input: Record<string, unknown>, reason: string) =>
    assert.deepEqual(await autoReadVerdict(req(b.project, tool, input), env), { allow: false, reason }, JSON.stringify(input));
  await no("Read", { file_path: "link.txt" }, "outside");
  await no("Read", { file_path: join(b.outside, "notes.txt") }, "outside");
  await no("LS", { path: "linkdir" }, "outside");
  await no("Read", { file_path: "../other/notes.txt" }, "dotdot");
  await no("Read", { file_path: "src/../../other/notes.txt" }, "dotdot");
  await no("Read", { file_path: "~/notes.txt" }, "dotdot");
  await no("Glob", { pattern: "../**" }, "dotdot");
  await no("Glob", { pattern: "/etc/*" }, "outside");
  await no("Grep", { pattern: "x", path: b.outside }, "outside");
  await no("Read", { file_path: "src/missing.ts" }, "disk-error");
  // A project that is the home folder, an ancestor of it or the disk root is not a project.
  for (const cwd of [b.home, b.root, "/"]) {
    assert.deepEqual(await autoReadVerdict(req(cwd, "Read", { file_path: join(b.project, "src", "index.ts") }), env), { allow: false, reason: "project-root" }, cwd);
  }
});

test("auto-read: (d) paths that look like secrets ask, also inside the project", async (t) => {
  const b = box(t);
  const env = on(b.home);
  for (const p of [".env", "deploy.pem", ".ssh"]) {
    const tool = p === ".ssh" ? "LS" : "Read";
    const key = tool === "LS" ? "path" : "file_path";
    assert.deepEqual(await autoReadVerdict(req(b.project, tool, { [key]: p }), env), { allow: false, reason: "secret" }, p);
  }
  assert.deepEqual(await autoReadVerdict(req(b.project, "Glob", { pattern: "**/.env*" }), env), { allow: false, reason: "secret" });
  assert.deepEqual(await autoReadVerdict(req(b.project, "Grep", { pattern: "x", glob: "*.pem" }), env), { allow: false, reason: "secret" });
  // Content search over a folder could print a secret file that lives in the project: names only.
  assert.deepEqual(await autoReadVerdict(req(b.project, "Grep", { pattern: "TOKEN", output_mode: "content" }), env), { allow: false, reason: "content-search" });
  for (const name of [".env.local", "id_rsa.pub", "server.key", "cert.p12", ".netrc", ".npmrc", "credentials.json", "secrets.yaml", "login.keychain-db", ".aws"]) {
    assert.equal(looksSecret(`a/${name}`), true, name);
  }
  assert.equal(looksSecret("src/index.ts"), false);
  // Agent configuration folders in the home folder are never a project.
  for (const d of [".claude", ".codex", ".modular-context"]) {
    const cwd = join(b.home, d, "proj");
    mkdirSync(cwd, { recursive: true });
    writeFileSync(join(cwd, "a.txt"), "x");
    assert.deepEqual(await autoReadVerdict(req(cwd, "Read", { file_path: "a.txt" }), env), { allow: false, reason: "secret" }, d);
  }
});

test("auto-read: (e) a session that bypasses permissions, or an unknown mode, asks", async (t) => {
  const b = box(t);
  const env = on(b.home);
  for (const mode of ["bypassPermissions", "dontAsk", "yolo", undefined, 1]) {
    assert.deepEqual(await autoReadVerdict(req(b.project, "Read", { file_path: "src/index.ts" }, { permission_mode: mode }), env), { allow: false, reason: "mode" }, String(mode));
  }
  for (const mode of ["default", "acceptEdits", "plan", "auto"]) {
    assert.equal((await autoReadVerdict(req(b.project, "Read", { file_path: "src/index.ts" }, { permission_mode: mode }), env)).allow, true, mode);
  }
});

test("auto-read: (f) an incomplete or unexpected request asks", async (t) => {
  const b = box(t);
  const env = on(b.home);
  const no = async (r: unknown, reason: string) => assert.deepEqual(await autoReadVerdict(r, env), { allow: false, reason }, JSON.stringify(r));
  await no(req(b.project, "Read", {}), "incomplete");
  await no(req(b.project, "Read", { file_path: "" }), "incomplete");
  await no(req(b.project, "Read", { file_path: 7 }), "incomplete");
  await no(req(b.project, "Read", { file_path: "src/index.ts\n" }), "incomplete");
  await no(req(b.project, "LS", {}), "incomplete");
  await no(req(b.project, "Glob", {}), "incomplete");
  await no(req(b.project, "Grep", { path: "src" }), "incomplete");
  await no(req(b.project, "Read", { file_path: "src/index.ts", follow: true }), "unknown-field");
  await no(req(b.project, "Read", { file_path: "src/index.ts" }, { tool_input: null }), "incomplete");
  await no(req(b.project, "Read", { file_path: "src/index.ts" }, { cwd: undefined }), "incomplete");
  await no(req(b.project, "Read", { file_path: "src/index.ts" }, { cwd: "relative/dir" }), "incomplete");
  await no(req(b.project, "Read", { file_path: "src/index.ts" }, { session_id: undefined }), "incomplete");
  await no(req(join(b.root, "nope"), "Read", { file_path: "a" }), "disk-error");
  await no(null, "incomplete");
  // A failing disk lookup never turns into an approval.
  assert.deepEqual(await autoReadVerdict(req(b.project, "Read", { file_path: "src/index.ts" }),
    { enabled: true, home: b.home, realpath: async () => { throw new Error("EIO"); } }), { allow: false, reason: "disk-error" });
});

// ── through the real consent path (HookIntake.decide) ─────────────────────────────────────────────

const HEADERS = { mcTerminalId: null, termSessionId: null, termProgram: null };

/** Czeka (najwyżej 2 s) aż warunek będzie prawdziwy: reguła sprawdza ścieżki na dysku asynchronicznie. */
async function until(cond: () => boolean, what: string): Promise<void> {
  const end = Date.now() + 2_000;
  while (!cond()) {
    if (Date.now() > end) assert.fail(`timed out: ${what}`);
    await new Promise((r) => setTimeout(r, 5));
  }
}

function intakeWith(t: { after: (fn: () => void) => void }, opts: { autoApproveReads?: () => boolean; home: string }) {
  const bridge = new ControlBridge();
  const sessions = new SessionStore();
  const events: AgentEvent[] = [];
  const dispatch = sessions.dispatch.bind(sessions);
  sessions.dispatch = (ev) => { events.push(ev); return dispatch(ev); };
  const intake = new HookIntake(bridge, sessions, Date.now, {
    viewerActive: () => true,
    ...(opts.autoApproveReads ? { autoApproveReads: opts.autoApproveReads } : {}),
    autoReadEnv: { home: opts.home },
  });
  t.after(() => { intake.close(); bridge.close(); });
  const outs: object[] = [];
  const decide = (raw: Record<string, unknown>) => intake.decide(raw, HEADERS, (o) => outs.push(o));
  return { bridge, sessions, events, outs, decide };
}

test("auto-read through decide: a project Read is approved without a card and leaves a trace in the session", async (t) => {
  const b = box(t);
  const k = intakeWith(t, { autoApproveReads: () => true, home: b.home });
  k.decide(req(b.project, "Read", { file_path: join(b.project, "src", "index.ts") }));
  await until(() => k.outs.length === 1, "approval");
  assert.deepEqual(k.outs, [autoReadAllowOutput()]);
  assert.deepEqual(k.outs[0], { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow" } } });
  assert.equal(k.bridge.size, 0, "no card for the human");
  const kinds = k.events.map((e) => e.kind);
  assert.deepEqual(kinds, ["decision.requested", "decision.answered"]);
  const requested = k.events[0] as Extract<AgentEvent, { kind: "decision.requested" }>;
  assert.match(requested.requestId, /^auto-read:/);
  assert.equal(requested.toolName, "Read");
  const rec = k.sessions.state.sessions[SID];
  assert.ok(rec, "the session knows about it");
  assert.deepEqual(rec.pending, []);
});

test("auto-read through decide: every doubtful request still goes to the human", async (t) => {
  const b = box(t);
  const k = intakeWith(t, { autoApproveReads: () => true, home: b.home });
  const cases: Array<[string, Record<string, unknown>]> = [
    [".env in the project", req(b.project, "Read", { file_path: ".env" })],
    ["symlink out of the project", req(b.project, "Read", { file_path: "link.txt" })],
    ["path with ..", req(b.project, "Read", { file_path: "../other/notes.txt" })],
    ["Bash cat", req(b.project, "Bash", { command: "cat src/index.ts" })],
    ["MCP tool", req(b.project, "mcp__files__read_file", { path: "src/index.ts" })],
    ["bypass mode", req(b.project, "Read", { file_path: "src/index.ts" }, { permission_mode: "bypassPermissions" })],
    ["no path", req(b.project, "Read", {})],
  ];
  for (const [name, raw] of cases) {
    const before = k.bridge.size;
    const detach = k.decide(raw);
    assert.equal(typeof detach, "function", `${name}: waits for a human`);
    await until(() => k.bridge.size === before + 1, `${name}: a card is open`);
  }
  assert.deepEqual(k.outs, [], "nothing was approved");
});

test("auto-read through decide: a hook that hangs up during the check gets neither an approval nor a card", async (t) => {
  const b = box(t);
  const k = intakeWith(t, { autoApproveReads: () => true, home: b.home });
  const detach = k.decide(req(b.project, "Read", { file_path: "src/index.ts" }));
  assert.equal(typeof detach, "function");
  detach!();
  await new Promise((r) => setTimeout(r, 50));
  assert.deepEqual(k.outs, []);
  assert.equal(k.bridge.size, 0);
});

test("auto-read through decide: a throwing switch counts as off", async (t) => {
  const b = box(t);
  const k = intakeWith(t, { autoApproveReads: () => { throw new Error("x"); }, home: b.home });
  k.decide(req(b.project, "Read", { file_path: "src/index.ts" }));
  assert.equal(k.bridge.size, 1);
  assert.deepEqual(k.outs, []);
});

test("auto-read through decide: with the switch off, consent behaves exactly as without the feature", async (t) => {
  const b = box(t);
  const run = (opts: { autoApproveReads?: () => boolean }) => {
    const k = intakeWith(t, { ...opts, home: b.home });
    const trail: unknown[] = [];
    const bodies = [
      req(b.project, "Read", { file_path: join(b.project, "src", "index.ts") }),
      req(b.project, "Glob", { pattern: "src/**" }),
      req(b.project, "Grep", { pattern: "export", path: "src" }),
      req(b.project, "LS", { path: "src" }),
      req(b.project, "Read", { file_path: ".env" }),
      req(b.project, "Bash", { command: "cat src/index.ts" }),
      { ...req(b.project, "Read", { file_path: "src/index.ts" }), mc_agent: "codex" },
    ];
    for (const raw of bodies) {
      const detach = k.decide(raw);
      trail.push({ waiting: typeof detach === "function", open: k.bridge.size, outs: k.outs.length });
    }
    const strip = (e: AgentEvent) => { const o: Record<string, unknown> = { ...e }; delete o.requestId; delete o.at; return o; };
    return { trail, outs: k.outs, events: k.events.map(strip), pending: k.sessions.state.sessions[SID]?.pending.length ?? 0 };
  };
  const without = run({});
  assert.deepEqual(run({ autoApproveReads: () => false }), without);
  assert.equal(without.outs.length, 0, "every request waits for a human, as before");
});

// ── changing the setting ──────────────────────────────────────────────────────────────────────────

test("auto-read setting: the service settings route refuses an agent caller", () => {
  const agent: PeerInfo = { pid: 4242, kind: "agent", agent: "claude" } as PeerInfo;
  const human: PeerInfo = { pid: 4343, kind: "human" } as PeerInfo;
  assert.equal(defaultPeerPolicy("/api/config", agent, {}), "agent-caller");
  assert.equal(defaultPeerPolicy("/api/config", human, {}), "allow");
});
