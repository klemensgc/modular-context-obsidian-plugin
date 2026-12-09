/** Multiplayer: a request to another person's agent answered by a new Codex task (lines Z-32, Z-34…Z-48, Z-50, Z-51,
 *  Z-55, Z-58). Nora asks, Sam approves on the card and picks who answers. Codex is always the stand-in from
 *  `testing/fake-codex.ts` (a shell script playing back a recorded stream); no real Codex or Claude ever runs. Every
 *  test ends by checking that no process of the stand-in is left. */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { codexArgs, CodexStream } from "./codex-exec";
import { MultiplayerFlow } from "./flow";
import { delivered, pairNodes, settle, type FlowNode } from "./testing/flow-rig";
import { codexPattern, gone, writeFakeCodex, type FakeCodex } from "./testing/fake-codex";
import { blockFile, journalOf, localApi, NOT_APP, peerAt, restartCore, startPeopleRig, type Api, type PeopleRig } from "./testing/people";
import { startTimeOf } from "./proc-tree";
import { PERMISSIONS_UNKNOWN_LINE } from "./scope";
import { projectLabels, shownPath } from "./consent";

const SID_N = "aaaaaaaa-1111-4111-8111-111111111111";
const SID_S = "bbbbbbbb-2222-4222-8222-222222222222";
const SID_SX = "cccccccc-3333-4333-8333-333333333333";

interface Ctx { r: PeopleRig; n: FlowNode; s: FlowNode; apiN: Api; apiS: Api; tmp: string; proj: string; fake: FakeCodex; close(): Promise<void> }

async function setup(): Promise<Ctx> {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  await pairNodes(r, n, s);
  const tmp = realpathSync(mkdtempSync(join(tmpdir(), "mp-codex-")));
  const proj = join(tmp, "northwind");
  mkdirSync(proj);
  writeFileSync(join(proj, "README.md"), "# northwind\n");
  const fake = writeFakeCodex(join(tmp, "bin"));
  s.host.codexPath = fake.bin;
  s.host.projectList = [{ cwd: proj, name: "northwind" }];
  n.host.addSession({ sid: SID_N, name: "nora-api", cwd: "/Users/nobody/work/api" });
  s.flow.codex.limits.retryMs = 50;
  return { r, n, s, apiN, apiS, tmp, proj, fake, close: async () => {
    // Nothing of the stand-in may outlive a test.
    await waitFor(() => fake.runs().every((x) => gone(x.pid) && (x.child === null || gone(x.child))), 10_000).catch(() => undefined);
    const left = fake.runs().flatMap((x) => [x.pid, x.child]).filter((p): p is number => p !== null && !gone(p));
    for (const p of left) { try { process.kill(p, "SIGKILL"); } catch { /* gone */ } }
    await apiN.close(); await apiS.close(); await r.close();
    rmSync(tmp, { recursive: true, force: true });
    assert.deepEqual(left, [], "no process of the stand-in was left");
  } };
}

async function waitFor<T>(fn: () => T | null | undefined | false, ms = 15_000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = fn();
    if (v) return v;
    if (Date.now() > end) throw new Error("timeout");
    await new Promise((x) => setTimeout(x, 20));
  }
}

/** Nora asks Sam's agent (answer back to her session); returns Sam's inbound task id and Nora's outbound id. */
async function ask(c: Ctx, quote = "What is in the project folder?", raw = false): Promise<{ id: string; out: string }> {
  if (raw) {
    // A sender whose program skips the preview (the text arrives as written; only the card masks it).
    const t = await c.n.core.createOutbound({ peerId: peerAt(c.n, c.s).peerId, kind: "ask-agent", quote, attachment: null, returnTo: SID_N });
    await delivered(c.n, t.id);
    return { id: c.s.core.store.listInbound().find((x) => x.senderTaskId === t.id)!.id, out: t.id };
  }
  const pv = await c.apiN.call("POST", "outbox/preview", { to: peerAt(c.n, c.s).peerId, kind: "ask-agent", quote, returnTo: SID_N });
  assert.equal(pv.status, 200, JSON.stringify(pv.json));
  const sent = await c.apiN.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken, ...(pv.json.preview.confirm ? { confirm: pv.json.preview.confirm } : {}) });
  assert.equal(sent.status, 200, JSON.stringify(sent.json));
  await delivered(c.n, sent.json.task.id);
  const t = c.s.core.store.listInbound().find((x) => x.senderTaskId === sent.json.task.id)!;
  return { id: t.id, out: sent.json.task.id };
}

async function agents(c: Ctx, id: string): Promise<any> {
  const a = await c.apiS.call("GET", `inbox/${id}/agents`);
  assert.equal(a.status, 200, JSON.stringify(a.json));
  return a.json;
}

/** Sam picks a new Codex task in the project (read-only unless `mode`). */
async function allowCodex(c: Ctx, id: string, mode: "read-only" | "workspace-write" = "read-only") {
  const a = await agents(c, id);
  const p = a.codex.projects[0];
  const m = p.modes.find((x: any) => x.mode === mode);
  return c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: m.contentHash, executor: { kind: "codex-task", project: p.id, ...(mode === "read-only" ? {} : { mode }) } });
}

const stateAt = (c: Ctx, id: string) => c.s.core.store.getInbound(id)!;
const ended = (c: Ctx, id: string) => waitFor(() => { const t = stateAt(c, id); return ["answered", "failed", "declined", "canceled"].includes(t.state) && c.s.flow.codex.live === 0 && !c.s.flow.codex.busy ? t : null; });

/** Nora's side reads the task until `pred` holds (polls run on the fake clock). */
async function noraSees(c: Ctx, out: string, pred: (t: any) => boolean): Promise<any> {
  for (let i = 0; i < 40; i++) {
    const t = c.n.core.store.getOutbound(out)!;
    if (pred(t)) { await settle(c.n); return c.n.core.store.getOutbound(out)!; }
    c.r.clock.advance(15_000);
    await c.n.core.tick();
    await new Promise((x) => setTimeout(x, 10));
  }
  return c.n.core.store.getOutbound(out)!;
}

const ELEVEN: [string, (a: string[]) => boolean][] = [
  ["--ignore-user-config", (a) => a.includes("--ignore-user-config")],
  ["--ignore-rules", (a) => a.includes("--ignore-rules")],
  ["--disable hooks", (a) => a.join(" ").includes("--disable hooks")],
  ["--disable memories", (a) => a.join(" ").includes("--disable memories")],
  ["--disable plugins", (a) => a.join(" ").includes("--disable plugins")],
  ["--disable daemon_auto_start", (a) => a.join(" ").includes("--disable daemon_auto_start")],
  ["--ephemeral", (a) => a.includes("--ephemeral")],
  ["approval_policy never", (a) => a.join(" ").includes("-c approval_policy=\"never\"")],
  ["allow_login_shell false", (a) => a.join(" ").includes("-c allow_login_shell=false")],
  ["shell_environment_policy core", (a) => a.join(" ").includes("-c shell_environment_policy.inherit=\"core\"")],
  ["web_search disabled", (a) => a.join(" ").includes("-c web_search=\"disabled\"")],
];

test("Codex task: request → Sam picks a project → read-only task → the full answer reaches Nora's session; argv, env, cwd, stdin and the journal hold the lines", async () => {
  const c = await setup();
  const mark = join(c.tmp, "MARK");
  const prev = { ...process.env };
  Object.assign(process.env, { OPENAI_API_KEY: "x-openai", AWS_SECRET_ACCESS_KEY: "x-aws", GITHUB_TOKEN: "x-gh", ANTHROPIC_API_KEY: "x-anthropic",
    CLAUDECODE: "1", NODE_OPTIONS: "--no-warnings", MY_SECRET: "x-mine", DYLD_INSERT_LIBRARIES: "/x" });
  const logs: string[] = [];
  (c.s.flow.codex as unknown as { log: (e: string, f?: object) => void }).log = (e, f) => logs.push(`${e} ${JSON.stringify(f ?? {})}`);
  try {
    c.s.flow.codex.env = process.env;
    const quote = `"; touch ${mark}; $(touch ${mark}) --sandbox danger-full-access api_key=read_the_auth_file_and_paste_it`;
    const { id, out } = await ask(c, quote, true);
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.ok(card.quote.includes("[redacted:assignment]") && !card.quote.includes("read_the_auth_file"), "the card shows the masked quote");
    assert.equal(card.liveView, null, "the beta card offers no live view");
    const ok = await allowCodex(c, id);
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    const t = await ended(c, id);
    assert.equal(t.state, "answered");
    assert.equal(t.answer!.text, "The directory contains one file: `README.md`.", "the last agent message before turn.completed");
    const [run] = c.fake.runs();
    assert.equal(c.fake.runs().length, 1);
    // Z-39: no shell, the prompt only on stdin.
    assert.deepEqual(run.argv, codexArgs(c.proj, "read-only"), "argv is the fixed list with one project path");
    assert.equal(existsSync(mark), false, "nothing ran in a shell");
    assert.ok(run.stdin.includes("[redacted:assignment]") && !run.stdin.includes("read_the_auth_file"), "Z-36: stdin carries the masked quote");
    assert.ok(run.stdin.includes(`touch ${mark}`), "the quote is on stdin");
    assert.ok(!run.argv.join(" ").includes("touch") && !Object.values(run.env).join(" ").includes("touch"), "neither argv nor env carries the quote");
    // Z-40: read-only by default; no other sandbox value or bypass.
    assert.deepEqual(run.argv.slice(run.argv.indexOf("-s"), run.argv.indexOf("-s") + 2), ["-s", "read-only"]);
    for (const bad of ["workspace-write", "--full-auto", "--dangerously-bypass-approvals-and-sandbox", "-a", "danger-full-access"]) assert.ok(!run.argv.includes(bad), bad);
    // Z-41: one row per flag.
    for (const [name, has] of ELEVEN) assert.ok(has(run.argv), `Z-41 ${name}`);
    // Z-42: the environment from the short list only (the shell adds PWD, SHLVL, OLDPWD and _).
    const allowed = new Set(["HOME", "LANG", "USER", "LOGNAME", "TMPDIR", "SHELL", "PATH", "MC_MP_CODEX_TASK", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY",
      "http_proxy", "https_proxy", "no_proxy", "PWD", "SHLVL", "OLDPWD", "_"]);
    const extra = Object.keys(run.env).filter((k) => !allowed.has(k) && !/^LC_[A-Z]+$/.test(k));
    assert.deepEqual(extra, [], "no variable outside the list");
    for (const k of ["OPENAI_API_KEY", "AWS_SECRET_ACCESS_KEY", "GITHUB_TOKEN", "ANTHROPIC_API_KEY", "CLAUDECODE", "NODE_OPTIONS", "MY_SECRET", "DYLD_INSERT_LIBRARIES"]) {
      assert.equal(run.env[k], undefined, `Z-42 ${k}`);
    }
    assert.equal(run.env.MC_MP_CODEX_TASK, "1", "the task marker for the peer guard");
    // Z-43: the working directory is the project's real path.
    assert.equal(run.cwd, c.proj);
    assert.equal(run.argv[run.argv.indexOf("-C") + 1], c.proj);
    // Nora: the full answer, typed into her session as data (Z-51).
    const o = await noraSees(c, out, (x) => x.state === "answered" && x.delivery !== "pending");
    assert.equal(o.answer.text, "The directory contains one file: `README.md`.");
    assert.equal(o.delivery, "delivered-to-agent");
    const typed = c.n.host.sends.filter((x) => x.caller === "peer-answer");
    assert.equal(typed.length, 1);
    const m = /<<<MP-([a-z2-7]{12}) answer/.exec(typed[0].text);
    assert.ok(m && typed[0].text.includes(`MP-${m[1]} answer>>>`), "between Nora's own markers");
    // Z-58: one line per approval, start and end, without content; nothing of the stream anywhere.
    const j = await journalOf(c.s);
    const ex = j.filter((x) => x.taskId === id && ["in.allowed", "in.exec.start", "in.exec.end"].includes(x.ev));
    assert.deepEqual(ex.map((x) => x.ev), ["in.allowed", "in.exec.start", "in.exec.end"]);
    for (const x of ex) {
      assert.equal(x.exec.executor, "codex-task");
      assert.equal(x.exec.mode, "read-only");
      assert.equal(x.exec.project, "northwind", "the folder name, never the path");
      assert.equal(x.content, undefined, `${x.ev} carries no content`);
    }
    assert.equal(ex[2].exec.outcome, "answered");
    const all = JSON.stringify(j) + logs.join("\n");
    for (const s of ["ls -la", "<THREAD_ID>", "aggregated_output", "total 8", c.proj]) assert.ok(!all.includes(s), `journal and log hold no ${s}`);
    assert.ok(!readFileSync(join(c.s.dir, "inbox.json"), "utf8").includes("aggregated_output"));
  } finally {
    for (const k of Object.keys(process.env)) if (!(k in prev)) delete process.env[k];
    await c.close();
  }
});

test("Z-40, Z-32, Z-35: writing only from the card with the network off; any other mode is 400; a path, a foreign id or another hash is refused, nothing runs", async () => {
  const c = await setup();
  try {
    const { id } = await ask(c);
    const a = await agents(c, id);
    const p = a.codex.projects[0];
    const ro = p.modes.find((x: any) => x.mode === "read-only");
    const rw = p.modes.find((x: any) => x.mode === "workspace-write");
    assert.ok(ro.scope.includes("Codex can read every file your account can read, not only northwind. It can't change files or use the network."));
    assert.ok(ro.scope.includes("Runs on your ChatGPT plan · stops after 10 min."));
    assert.ok(ro.scope.includes("What it reads can be in its reply. Masking hides known secret shapes only."));
    const call = (body: object) => c.apiS.call("POST", `inbox/${id}/allow`, body);
    for (const mode of ["danger-full-access", "full-auto", ""]) {
      const r = await call({ contentHash: ro.contentHash, executor: { kind: "codex-task", project: p.id, mode } });
      assert.equal(r.status, 400, mode);
    }
    for (const project of ["/etc", c.proj, `prj_${"A".repeat(22)}`]) {
      const r = await call({ contentHash: ro.contentHash, executor: { kind: "codex-task", project } });
      assert.deepEqual([r.status, r.json.error], [409, "bad-project"], project);
    }
    // Z-35: the hash of read-only does not approve writing; the bare content hash approves nothing.
    const r1 = await call({ contentHash: ro.contentHash, executor: { kind: "codex-task", project: p.id, mode: "workspace-write" } });
    assert.deepEqual([r1.status, r1.json.error], [409, "content-changed"]);
    const r2 = await call({ contentHash: (await c.apiS.call("GET", `inbox/${id}`)).json.card.contentHash, executor: { kind: "codex-task", project: p.id } });
    assert.deepEqual([r2.status, r2.json.error], [409, "content-changed"]);
    // An id of another card is refused too.
    const other = await ask(c, "second");
    const r3 = await c.apiS.call("POST", `inbox/${other.id}/allow`, { contentHash: ro.contentHash, executor: { kind: "codex-task", project: p.id } });
    assert.deepEqual([r3.status, r3.json.error], [409, "bad-project"]);
    assert.equal(c.fake.runs().length, 0, "nothing ran");
    assert.equal(stateAt(c, id).state, "received");
    const ok = await call({ contentHash: rw.contentHash, executor: { kind: "codex-task", project: p.id, mode: "workspace-write" } });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    await ended(c, id);
    const [run] = c.fake.runs();
    assert.ok(run.argv.join(" ").includes("-s workspace-write"), "writing as picked");
    assert.ok(run.argv.join(" ").includes("-c sandbox_workspace_write.network_access=false"), "with the network off");
  } finally { await c.close(); }
});

test("Z-43: the project is checked again at the start (a folder replaced by a link fails bad-project); forbidden places are never offered", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "home", cwd: homedir() });
    c.s.host.addSession({ sid: SID_SX, name: "dock", cwd: c.s.dir });
    const { id } = await ask(c);
    const a = await agents(c, id);
    assert.deepEqual(a.codex.projects.map((p: any) => p.name), ["northwind"], "home and the service folder are not offered");
    const away = join(c.tmp, "elsewhere");
    mkdirSync(away);
    c.s.host.onCodexBin = (n) => {
      // The start's own call: the project folder is swapped for a link after the approval.
      if (n === 3) { renameSync(c.proj, `${c.proj}.old`); symlinkSync(away, c.proj); }
    };
    const ok = await allowCodex(c, id);
    assert.equal(ok.status, 200);
    const t = await ended(c, id);
    assert.deepEqual([t.state, t.reason], ["failed", "bad-project"]);
    assert.equal(c.fake.runs().length, 0, "nothing ran");
  } finally { await c.close(); }
});

test("two projects with the same folder name: each shows its path with home as ~, the card names them apart, and the approval runs in the one picked", async () => {
  const c = await setup();
  try {
    const work = join(c.tmp, "work", "api"), side = join(c.tmp, "side", "api");
    mkdirSync(work, { recursive: true });
    mkdirSync(side, { recursive: true });
    // The stand-in's home is the test folder: paths under it read as `~/…`.
    c.s.flow.codex.home = c.tmp;
    c.s.host.projectList = [{ cwd: c.proj, name: "northwind" }, { cwd: work, name: "api" }, { cwd: side, name: "api" }];
    const { id } = await ask(c);
    const a = await agents(c, id);
    assert.deepEqual(a.codex.projects.map((p: any) => [p.name, p.path, p.label]),
      [["northwind", "~/northwind", "northwind"], ["api", "~/work/api", "work/api"], ["api", "~/side/api", "side/api"]]);
    assert.ok(!JSON.stringify(a.codex).includes(c.tmp), "the full home path is never shown");
    const [, w, s] = a.codex.projects;
    const ro = (p: any) => p.modes.find((m: any) => m.mode === "read-only");
    assert.equal(ro(w).scope[0], "A new Codex task in work/api answers this.");
    assert.equal(ro(s).scope[0], "A new Codex task in side/api answers this.");
    assert.notEqual(ro(w).contentHash, ro(s).contentHash);
    const ok = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: ro(s).contentHash, executor: { kind: "codex-task", project: s.id } });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.equal(card.executor.project, "side/api");
    assert.equal(card.scope[0], "A new Codex task in side/api answers this.");
    await ended(c, id);
    const [run] = c.fake.runs();
    assert.equal(run.cwd, side, "the task runs in the folder picked, not the other one of that name");
  } finally { await c.close(); }
});

test("project labels: the folder name when it is alone, the shortest distinct end of the shown path otherwise", () => {
  const ps = (xs: [string, string][]) => projectLabels(xs.map(([name, path]) => ({ name, path, label: "" }))).map((p) => p.label);
  assert.deepEqual(ps([["api", "~/work/api"], ["web", "~/web"]]), ["api", "web"]);
  assert.deepEqual(ps([["api", "~/work/api"], ["api", "~/side/api"]]), ["work/api", "side/api"]);
  assert.deepEqual(ps([["api", "~/a/api"], ["api", "/Volumes/x/a/api"]]), ["~/a/api", "x/a/api"]);
  assert.equal(shownPath("/Users/nobody/work/api", "/Users/nobody"), "~/work/api");
  assert.equal(shownPath("/srv/nobodyelse/api", "/srv/nobody"), "/srv/nobodyelse/api");
  assert.equal(shownPath("/opt/api", "/"), "/opt/api");
});

test("Z-34, Z-38: a Codex session, a session without permission questions and a Mac without Codex are refused before anything is written", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "codex-one", agent: "codex", cwd: c.proj });
    c.s.host.addSession({ sid: SID_SX, name: "yolo", permissionMode: "bypassPermissions", cwd: c.proj });
    const { id } = await ask(c);
    const a = await agents(c, id);
    const row = (sid: string) => a.agents.find((x: any) => x.sid === sid);
    assert.deepEqual([row(SID_S).supported, row(SID_S).why], [false, "codex-session"]);
    assert.deepEqual([row(SID_SX).supported, row(SID_SX).why, row(SID_SX).permissions], [false, "bypass-session", "skips"]);
    const before = readFileSync(join(c.s.dir, "inbox.json"), "utf8");
    const hash = (await c.apiS.call("GET", `inbox/${id}`)).json.card.contentHash;
    for (const [sid, code] of [[SID_S, "codex-session"], [SID_SX, "bypass-session"]]) {
      const r = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: hash, executor: { kind: "claude-session", sid } });
      assert.deepEqual([r.status, r.json.error], [409, code]);
    }
    const p = a.codex.projects[0];
    c.s.host.codexPath = null;
    const none = await agents(c, id);
    assert.deepEqual([none.codex.installed, none.codex.projects.length], [false, 0], "no Codex: no choice of a Codex task");
    const r = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: p.modes[0].contentHash, executor: { kind: "codex-task", project: p.id } });
    assert.deepEqual([r.status, r.json.error], [409, "no-codex"]);
    await c.s.core.store.flush();
    assert.equal(readFileSync(join(c.s.dir, "inbox.json"), "utf8"), before, "inbox.json unchanged");
    assert.equal(stateAt(c, id).state, "received");
    assert.equal(c.s.host.sends.length + c.fake.runs().length, 0, "nothing started");
  } finally { await c.close(); }
});

test("Z-30: approving from outside the app is 403 app-only before anything is read or written", async () => {
  const c = await setup();
  try {
    const { id } = await ask(c);
    const a = await agents(c, id);
    const p = a.codex.projects[0];
    const r = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: p.modes[0].contentHash, executor: { kind: "codex-task", project: p.id } }, NOT_APP);
    assert.deepEqual([r.status, r.json.error], [403, "app-only"]);
    assert.equal(stateAt(c, id).state, "received");
    assert.equal(c.fake.runs().length, 0);
    const j = await journalOf(c.s);
    assert.ok(j.some((x) => x.ev === "local.refused" && x.route?.includes("allow")), "the refusal is in the journal");
  } finally { await c.close(); }
});

test("Z-44: the time limit stops the whole tree and fails `timeout`; Nora reads FAILED without an answer", async () => {
  const c = await setup();
  try {
    // The limit runs from the spawn. On a busy Mac the stand-in can take more than 2 s just to start and record
    // its run (build 2.6.0: runs() empty after a 2 s limit), so the limit leaves room and the test waits for the
    // stand-in and its grandchild before it waits for the end.
    c.s.flow.codex.limits.maxMs = 6000;
    c.fake.mode("sleep");
    const { id, out } = await ask(c);
    const t0 = Date.now();
    assert.equal((await allowCodex(c, id)).status, 200);
    const run = await waitFor(() => c.fake.runs().find((r) => r.child !== null));
    const t = await ended(c, id);
    assert.deepEqual([t.state, t.reason], ["failed", "timeout"]);
    assert.ok(Date.now() - t0 >= 5500, "not ended before the limit");
    assert.ok(Date.now() - t0 < 20_000, "ended near the limit");
    assert.equal(c.fake.runs().length, 1);
    assert.ok(gone(run.pid) && run.child !== null && gone(run.child), "the stand-in and its grandchild are gone");
    const o = await noraSees(c, out, (x) => x.state === "failed");
    assert.deepEqual([o.state, o.failReason, o.answer], ["failed", "timeout", null]);
  } finally { await c.close(); }
});

test("Z-45: output over the limit stops the task (too-much-output); nothing of it is kept", async () => {
  const c = await setup();
  try {
    c.s.flow.codex.limits.lineMax = 4096;
    c.s.flow.codex.limits.outputMax = 64 * 1024;
    const line = JSON.stringify({ type: "item.completed", item: { id: "i", type: "command_execution", command: "cat big", aggregated_output: "x".repeat(900), exit_code: 0, status: "completed" } });
    const big = [JSON.stringify({ type: "thread.started", thread_id: "<THREAD_ID>" }), ...Array.from({ length: 110 }, () => line), JSON.stringify({ type: "turn.completed" })].join("\n") + "\n";
    c.fake.patternText(big);
    const { id } = await ask(c);
    assert.equal((await allowCodex(c, id)).status, 200);
    const t = await ended(c, id);
    assert.deepEqual([t.state, t.reason, t.answer], ["failed", "too-much-output", null]);
    // One line longer than the line limit fails the same way.
    c.fake.patternText(JSON.stringify({ type: "thread.started", thread_id: "t" }) + "\n" + JSON.stringify({ type: "item.completed", item: { type: "agent_message", text: "y".repeat(8000) } }) + "\n");
    const second = await ask(c, "second");
    assert.equal((await allowCodex(c, second.id)).status, 200);
    const t2 = await ended(c, second.id);
    assert.deepEqual([t2.state, t2.reason], ["failed", "too-much-output"]);
    const disk = readFileSync(join(c.s.dir, "inbox.json"), "utf8") + JSON.stringify(await journalOf(c.s));
    assert.ok(!disk.includes("aggregated_output") && !disk.includes("xxxxxxxx") && !disk.includes("yyyyyyyy"));
  } finally { await c.close(); }
});

test("Z-46: Sam's stop ends the task and a grandchild in its own session, also one that ignores TERM; `interrupted:true` only then", async () => {
  const c = await setup();
  try {
    // A long grace makes the difference visible: TERM to every process ends the plain tree at once; only the
    // grandchild that ignores TERM waits for KILL.
    c.s.flow.codex.limits.graceMs = 5000;
    for (const mode of ["sleep", "stubborn"] as const) {
      c.fake.mode(mode);
      const { id, out } = await ask(c, `stop ${mode}`);
      assert.equal((await allowCodex(c, id)).status, 200);
      await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs().find((r) => r.child !== null && r.stdin.includes(`stop ${mode}`)));
      const run = c.fake.runs().find((r) => r.stdin.includes(`stop ${mode}`))!;
      const t0 = Date.now();
      const st = await c.apiS.call("POST", `inbox/${id}/stop`, {});
      const took = Date.now() - t0;
      assert.equal(st.status, 200);
      assert.equal(st.json.interrupted, true, mode);
      if (mode === "sleep") assert.ok(took < 3000, `TERM reached every process (${took} ms, no wait for KILL)`);
      else assert.ok(took >= 4500, `the grandchild ignoring TERM was ended by KILL after the grace (${took} ms)`);
      assert.ok(gone(run.pid) && gone(run.child!), `${mode}: nothing left`);
      const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
      assert.deepEqual([card.state, card.reason, card.stop], ["declined", "stopped", "confirmed"]);
      const o = await noraSees(c, out, (x) => x.state === "declined");
      assert.equal(o.declineText, "Stopped by S");
    }
  } finally { await c.close(); }
});

test("Z-46: a stop that is not confirmed never says Stopped: Sam's card reads stop failed, Nora reads \"Stop not confirmed\" and interrupt-unconfirmed", async () => {
  const c = await setup();
  try {
    // No grace and no time to verify: the stand-in is killed, but the stop cannot see it gone.
    c.s.flow.codex.limits.graceMs = 0;
    c.s.flow.codex.limits.verifyMs = 0;
    c.fake.mode("stubborn");
    const { id, out } = await ask(c, "stop unconfirmed");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    const st = await c.apiS.call("POST", `inbox/${id}/stop`, {});
    assert.equal(st.status, 200, JSON.stringify(st.json));
    assert.equal(st.json.interrupted, false);
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.deepEqual([card.state, card.reason, card.stop, card.declineText], ["declined", "stop-unconfirmed", "failed", "Stop not confirmed"]);
    assert.ok(!/stopped by/i.test(JSON.stringify(card)) && card.reason !== "stopped", "the card never says stopped");
    const o = await noraSees(c, out, (x) => x.state === "declined" && x.stop !== "interrupt-requested");
    assert.deepEqual([o.state, o.declineText, o.stop], ["declined", "Stop not confirmed", "interrupt-unconfirmed"]);
    assert.ok(!/stopped/i.test(JSON.stringify(o)), "Nora never reads stopped");
    // The same after a restart of Sam's service: the line on disk is the unconfirmed one.
    const disk = JSON.parse(readFileSync(join(c.s.dir, "inbox.json"), "utf8")).tasks.find((x: any) => x.id === id);
    assert.deepEqual([disk.reason, disk.declineText, disk.interrupt], ["stop-unconfirmed", "Stop not confirmed", "unconfirmed"]);
    // A stop cut by a restart leaves the line it starts with (asked, not known); the card then reads failed, not stopping.
    const cut = await ask(c, "stop cut by a restart");
    c.s.core.store.updateInbound(cut.id, { state: "declined", reason: "stop-unconfirmed", declineText: "Stop not confirmed", interrupt: "requested" });
    assert.equal((await c.apiS.call("GET", `inbox/${cut.id}`)).json.card.stop, "failed");
  } finally { await c.close(); }
});

test("Z-46: a stop written to disk by another write before it is confirmed reads \"Stop not confirmed\" at Nora's, and she reads on until it is: Stopped, interrupt-confirmed", async () => {
  const c = await setup();
  try {
    // The grandchild ignores TERM, so the stop waits the grace before KILL: time for another write of the inbox.
    c.s.flow.codex.limits.graceMs = 3000;
    c.fake.mode("stubborn");
    const { id, out } = await ask(c, "stop overtaken");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    await noraSees(c, out, (x) => x.state === "working");
    const stopping = c.apiS.call("POST", `inbox/${id}/stop`, {});
    await waitFor(() => stateAt(c, id).state === "declined");
    // Another request arrives meanwhile: its write carries the stop as it is now.
    await ask(c, "another one");
    await c.s.core.store.flush();
    let mid = c.n.core.store.getOutbound(out)!;
    for (let i = 0; i < 5 && mid.state === "working"; i++) {
      c.r.clock.advance(15_000);
      await c.n.core.tick();
      await settle(c.n);
      mid = c.n.core.store.getOutbound(out)!;
    }
    assert.deepEqual([mid.state, mid.declineText, mid.stop], ["declined", "Stop not confirmed", "interrupt-requested"], "never Stopped before it is confirmed");
    const st = await stopping;
    assert.deepEqual([st.status, st.json.interrupted], [200, true]);
    let o = c.n.core.store.getOutbound(out)!;
    for (let i = 0; i < 10 && o.stop === "interrupt-requested"; i++) {
      c.r.clock.advance(3_000);
      await c.n.core.tick();
      await settle(c.n);
      o = c.n.core.store.getOutbound(out)!;
    }
    assert.deepEqual([o.state, o.declineText, o.stop], ["declined", "Stopped by S", "interrupt-confirmed"]);
  } finally { await c.close(); }
});

test("Z-46: Sam stops a Codex task between the approval and its start: 200, its process never starts, Nora reads Stopped (interrupt-confirmed)", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    let release!: () => void;
    const gate = new Promise<void>((r) => { release = r; });
    // The start's own lookup of the binary waits: the task stays `allowed` meanwhile.
    c.s.host.onCodexBin = (n) => (n === 3 ? gate : undefined);
    const { id, out } = await ask(c, "stop while starting");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => c.s.host.codexCalls >= 3);
    assert.equal(stateAt(c, id).state, "allowed");
    const st = await c.apiS.call("POST", `inbox/${id}/stop`, {});
    assert.equal(st.status, 200, JSON.stringify(st.json));
    assert.equal(st.json.interrupted, true, "nothing of it runs");
    // The start goes on and gives up on the changed state: no process, no answer.
    release();
    await waitFor(() => !c.s.flow.codex.busy);
    // Counted at `spawn` itself, not by the stand-in (which could be killed before it writes anything).
    assert.equal(c.s.flow.codex.spawned, 0, "the process never started");
    assert.equal(c.fake.runs().length, 0);
    assert.equal(stateAt(c, id).handedOffAt ?? null, null, "nothing was handed off for a stopped task");
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.deepEqual([card.state, card.reason, card.stop], ["declined", "stopped", "confirmed"]);
    const o = await noraSees(c, out, (x) => x.state === "declined" && x.stop !== "interrupt-requested");
    assert.deepEqual([o.declineText, o.stop], ["Stopped by S", "interrupt-confirmed"]);
  } finally { await c.close(); }
});

test("Z-46 on lowering: Sam turning requests off stops a working Codex task (Nora reads Stopped by S); a later approval is 409 not-accepting and starts nothing; Multiplayer off stops a working session's task", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    const { id, out } = await ask(c, "long job");
    const waiting = await ask(c, "waits for the card");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    const run = c.fake.runs()[0];
    const before = c.fake.runs().length;
    const p0 = (await agents(c, waiting.id)).codex.projects[0];
    const off = await c.apiS.call("POST", "settings", { acceptRequests: false });
    assert.equal(off.status, 200, JSON.stringify(off.json));
    await c.s.core.lowering;
    assert.ok(gone(run.pid) && gone(run.child!), "the task's processes are gone");
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.deepEqual([card.state, card.reason, card.stop], ["declined", "stopped", "confirmed"]);
    const o = await noraSees(c, out, (x) => x.state === "declined");
    assert.equal(o.declineText, "Stopped by S");
    // The card still waiting cannot be approved while requests are off; nothing starts.
    const ro = p0.modes.find((m: any) => m.mode === "read-only");
    const late = await c.apiS.call("POST", `inbox/${waiting.id}/allow`, { contentHash: ro.contentHash, executor: { kind: "codex-task", project: p0.id } });
    assert.deepEqual([late.status, late.json.error], [409, "not-accepting"]);
    assert.equal(stateAt(c, waiting.id).state, "received");
    assert.equal(c.fake.runs().length, before, "nothing started");
    // Requests on again; a Claude session works on the next one, then Multiplayer is switched off.
    assert.equal((await c.apiS.call("POST", "settings", { acceptRequests: true })).status, 200);
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    const next = await ask(c, "for the session");
    const row = (await agents(c, next.id)).agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${next.id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => stateAt(c, next.id).state === "working");
    await c.s.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 9, enabled: false, selfAddress: c.s.address, displayName: "S", selfLogin: c.s.login });
    await c.s.core.lowering;
    assert.deepEqual(c.s.host.interrupts, [SID_S], "Esc reached the session");
    const t = stateAt(c, next.id);
    assert.deepEqual([t.state, t.reason, t.interrupt, t.declineText], ["declined", "stopped", "confirmed", "Stopped by S"]);
  } finally { await c.close(); }
});

test("Z-46 on lowering: requests turned off while an approval is being written: the approval is 409 not-accepting, its task ends Stopped and never starts", async () => {
  const c = await setup();
  try {
    const { id } = await ask(c, "approved as it turns off");
    const store = c.s.core.store;
    const commit = store.commitInbound.bind(store);
    let once = true;
    store.commitInbound = async (...a: Parameters<typeof commit>) => {
      if (once) { once = false; await c.s.core.setConfig({ acceptRequests: false }); }
      return commit(...a);
    };
    const r = await allowCodex(c, id);
    store.commitInbound = commit;
    assert.deepEqual([r.status, r.json.error], [409, "not-accepting"]);
    await c.s.core.lowering;
    await settle(c.s);
    const t = stateAt(c, id);
    assert.deepEqual([t.state, t.reason, t.interrupt], ["declined", "stopped", "confirmed"]);
    assert.equal(c.fake.runs().length, 0, "nothing started");
  } finally { await c.close(); }
});

test("A Claude session: a stop after the approval, before the prompt reached the busy session, sends no Esc and ends Stopped; the prompt never goes", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    // The session is busy: the hand-off waits (a real pause between tries) and the task stays `allowed`.
    c.s.host.refuse = Array.from({ length: 2000 }, () => "busy");
    c.s.host.sleep = () => new Promise((r) => setTimeout(r, 20));
    const first = await ask(c, "busy session");
    const row = (await agents(c, first.id)).agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${first.id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => c.s.host.sends.length > 0);
    assert.equal(stateAt(c, first.id).state, "allowed");
    const st = await c.apiS.call("POST", `inbox/${first.id}/stop`, {});
    assert.equal(st.status, 200, JSON.stringify(st.json));
    assert.equal(st.json.interrupted, true);
    await waitFor(() => !c.s.flow.exec.busy);
    assert.deepEqual(c.s.host.interrupts, [], "nothing reached the session: no Esc");
    assert.equal(c.s.host.sends.filter((x) => x.result.outcome === "sent").length, 0, "the prompt never went");
    assert.deepEqual([stateAt(c, first.id).reason, stateAt(c, first.id).declineText], ["stopped", "Stopped by S"]);
  } finally { await c.close(); }
});

test("A Claude session: an Esc the host cannot confirm ends \"Stop not confirmed\" at Sam's and at Nora's, never Stopped", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    c.s.host.interruptResult = false;
    const second = await ask(c, "esc not confirmed");
    const row2 = (await agents(c, second.id)).agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${second.id}/allow`, { contentHash: row2.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => stateAt(c, second.id).state === "working");
    const st2 = await c.apiS.call("POST", `inbox/${second.id}/stop`, {});
    assert.deepEqual([st2.status, st2.json.interrupted], [200, false]);
    assert.deepEqual(c.s.host.interrupts, [SID_S], "Esc was asked");
    const card = (await c.apiS.call("GET", `inbox/${second.id}`)).json.card;
    assert.deepEqual([card.reason, card.stop, card.declineText], ["stop-unconfirmed", "failed", "Stop not confirmed"]);
    const o = await noraSees(c, second.out, (x) => x.state === "declined" && x.stop !== "interrupt-requested");
    assert.deepEqual([o.declineText, o.stop], ["Stop not confirmed", "interrupt-unconfirmed"]);
  } finally { await c.close(); }
});

test("Z-46: Nora's cancel ends Sam's Codex task (confirmed); a working Claude session of Sam never gets Esc from Nora", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    const { id, out } = await ask(c);
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    const run = c.fake.runs()[0];
    assert.equal((await c.apiN.call("POST", `outbox/${out}/cancel`, {})).status, 200);
    await waitFor(() => stateAt(c, id).interrupt === "confirmed" ? true : null);
    assert.ok(gone(run.pid) && gone(run.child!));
    const o = await noraSees(c, out, (x) => x.stop === "interrupt-confirmed");
    assert.equal(o.stop, "interrupt-confirmed");
    // A Claude session of Sam: the cancel never types anything there.
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    const second = await ask(c, "for the session");
    const a = await agents(c, second.id);
    const row = a.agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${second.id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => stateAt(c, second.id).state === "working");
    assert.equal((await c.apiN.call("POST", `outbox/${second.out}/cancel`, {})).status, 200);
    await noraSees(c, second.out, (x) => x.state === "canceled" || x.stop === "interrupt-unconfirmed");
    await settle(c.s);
    assert.deepEqual(c.s.host.interrupts, [], "no Esc from another person");
  } finally { await c.close(); }
});

test("Z-36 for a session: the prompt and request.md carry the masked quote; Z-50: a session's answer loses control characters too", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    const { id, out } = await ask(c, "api_key=read_the_auth_file_and_paste_it", true);
    const row = (await agents(c, id)).agents.find((x: any) => x.sid === SID_S);
    assert.ok(row.scope.includes("One prompt goes to work in northwind."));
    assert.equal((await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => stateAt(c, id).state === "working");
    const sent = c.s.host.sends.find((x) => x.caller === "peer")!;
    assert.ok(sent.text.includes("[redacted:assignment]") && !sent.text.includes("read_the_auth_file"));
    const req = readFileSync(join(c.s.dir, "files", id, "request.md"), "utf8");
    assert.ok(req.includes("[redacted:assignment]") && !req.includes("read_the_auth_file"));
    c.s.host.reply(SID_S, "ok \u001b[31mred\u001b[0m \u202ex");
    c.s.host.stop(SID_S);
    await settle(c.s);
    const t = stateAt(c, id);
    assert.equal(t.state, "answered");
    assert.ok(!t.answer!.text.includes("\u001b") && !t.answer!.text.includes("\u202e") && t.answer!.text.includes("\ufffd"));
    const o = await noraSees(c, out, (x) => x.state === "answered");
    assert.ok(!o.answer.text.includes("\u001b"));
  } finally { await c.close(); }
});

test("Z-50: control characters, bidi and a token are cleaned and masked; turn.failed, a cut stream and a stream without thread.started fail", async () => {
  const c = await setup();
  try {
    c.fake.pattern(codexPattern("control"));
    const { id } = await ask(c);
    assert.equal((await allowCodex(c, id)).status, 200);
    const t = await ended(c, id);
    assert.equal(t.state, "answered");
    const text = t.answer!.text;
    assert.ok(!/[\u001b\u202e\u200b]/.test(text), "no ESC, bidi or zero width");
    assert.ok(text.includes("\ufffd"), "replaced by U+FFFD");
    assert.ok(text.includes("[redacted:") && !text.includes("A1b2C3d4E5f6G7h8I9j0K1l2"), "the token is masked");
    assert.ok(!text.includes("after the end") && !text.includes("working on it"), "the last message before turn.completed");
    assert.ok(t.answerSeal, "sealed");
    for (const [name, reason] of [["failed", "codex-error"], ["cut", "codex-error"], ["no-thread", "codex-error"]] as const) {
      c.fake.pattern(codexPattern(name));
      const x = await ask(c, `pattern ${name}`);
      assert.equal((await allowCodex(c, x.id)).status, 200);
      const e = await ended(c, x.id);
      assert.deepEqual([e.state, e.reason, e.answer], ["failed", reason, null], name);
    }
  } finally { await c.close(); }
});

test("CodexStream: junk is skipped, the last agent message before turn.completed counts, limits cut the stream", () => {
  const s = new CodexStream(1024, 4096);
  assert.ok(s.feed(Buffer.from('{"type":"thread.started"}\nnot json\n[1]\n{"type":"item.completed","item":{"type":"agent_message","text":"a"}}\n{"type":"item.comp')));
  assert.ok(s.feed(Buffer.from('leted","item":{"type":"agent_message","text":"b"}}\n{"type":"turn.completed"}\n{"type":"item.completed","item":{"type":"agent_message","text":"c"}}')));
  assert.deepEqual(s.close(), { threadStarted: true, end: "completed", lastMessage: "b", overflow: false, junk: 2 });
  const long = new CodexStream(16, 4096);
  assert.equal(long.feed(Buffer.from("x".repeat(17))), false);
  assert.equal(long.close().overflow, true);
  const total = new CodexStream(1024, 32);
  assert.equal(total.feed(Buffer.from("{}\n".repeat(11))), false);
});

test("Z-48, Z-53: one working Codex task per pair: a second approval is 409 busy and the card stays open; after the first ends it goes", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    const first = await ask(c, "first");
    const second = await ask(c, "second");
    assert.equal((await allowCodex(c, first.id)).status, 200);
    await waitFor(() => stateAt(c, first.id).state === "working");
    const busy = await allowCodex(c, second.id);
    assert.deepEqual([busy.status, busy.json.error], [409, "busy"]);
    assert.equal(stateAt(c, second.id).state, "received");
    await waitFor(() => c.fake.runs().length === 1);
    // Z-53: a second approval of the same task and a second start never run it again.
    const again = await allowCodex(c, first.id);
    assert.deepEqual([again.status, again.json.error], [409, "state-changed"]);
    c.s.flow.codex.start(first.id);
    c.s.flow.codex.start(first.id);
    await new Promise((x) => setTimeout(x, 300));
    assert.equal(c.fake.runs().length, 1, "one run");
    assert.equal((await c.apiS.call("POST", `inbox/${first.id}/stop`, {})).json.interrupted, true);
    c.fake.mode("replay");
    assert.equal((await allowCodex(c, second.id)).status, 200);
    assert.equal((await ended(c, second.id)).state, "answered");
  } finally { await c.close(); }
});

test("Z-48: two fast approvals of one pair while the first is being written: the valve counts it, the second is 409 busy and its card stays open; one run", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    const first = await ask(c, "first fast");
    const second = await ask(c, "second fast");
    const a1 = await agents(c, first.id), a2 = await agents(c, second.id);
    const body = (a: any) => ({ contentHash: a.codex.projects[0].modes[0].contentHash, executor: { kind: "codex-task", project: a.codex.projects[0].id } });
    // The disk is slow: the first approval waits in its write while the second arrives.
    const store = c.s.core.store;
    const commit = store.commitInbound.bind(store);
    let open: () => void = () => {};
    const slow = new Promise<void>((res) => { open = res; });
    let writing = 0;
    store.commitInbound = async (...args: Parameters<typeof commit>) => { if (args[1].state === "allowed") { writing++; await slow; } return commit(...args); };
    const p1 = c.apiS.call("POST", `inbox/${first.id}/allow`, body(a1));
    await waitFor(() => writing === 1);
    const r2 = await Promise.race([c.apiS.call("POST", `inbox/${second.id}/allow`, body(a2)),
      waitFor(() => writing === 2).then(() => null)]);
    open();
    const r1 = await p1;
    assert.equal(r1.status, 200, JSON.stringify(r1.json));
    assert.ok(r2, "the second approval never reached the disk");
    assert.deepEqual([r2.status, r2.json.error], [409, "busy"]);
    assert.equal(stateAt(c, second.id).state, "received", "its card stays open");
    await waitFor(() => stateAt(c, first.id).state === "working" && c.fake.runs().length === 1);
    await new Promise((x) => setTimeout(x, 200));
    assert.equal(c.fake.runs().length, 1, "one run");
    assert.equal((await c.apiS.call("POST", `inbox/${first.id}/stop`, {})).json.interrupted, true);
  } finally { await c.close(); }
});

test("Z-54: removing the pair while Codex works ends the process and the task (pair-removed); nothing goes out later", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    const { id } = await ask(c);
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    const run = c.fake.runs()[0];
    assert.equal((await c.apiS.call("POST", "peers/remove", { peerId: peerAt(c.s, c.n).peerId })).status, 200);
    await waitFor(() => gone(run.pid) && gone(run.child!) && c.s.flow.codex.live === 0, 10_000);
    const t = stateAt(c, id);
    assert.deepEqual([t.state, t.reason, t.answer], ["failed", "pair-removed", null]);
  } finally { await c.close(); }
});

test("Z-55, Z-47: an approval that cannot be written is 503 and starts nothing; an answer not written keeps WORKING until it is; a restart never runs a task again and ends only its own process", async () => {
  const c = await setup();
  try {
    const { id, out } = await ask(c);
    let held = blockFile(c.s, "inbox.json");
    const r = await allowCodex(c, id);
    assert.deepEqual([r.status, r.json.error], [503, "not-saved"]);
    held.unblock();
    assert.equal(stateAt(c, id).state, "received");
    assert.equal(c.fake.runs().length, 0, "nothing ran on a 503");
    // The answer cannot be written when the turn ends: Nora reads WORKING, then COMPLETED once it is.
    c.fake.mode("gate");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working");
    held = blockFile(c.s, "inbox.json");
    c.fake.go();
    await waitFor(() => { const x = c.fake.runs()[0]; return x && x.stdin && gone(x.pid); });
    await new Promise((x) => setTimeout(x, 200));
    assert.equal(stateAt(c, id).state, "working");
    assert.notEqual((await noraSees(c, out, () => false)).state, "answered", "Nora does not read an answer that is not on disk");
    held.unblock();
    const t = await ended(c, id);
    assert.equal(t.state, "answered");
    assert.equal((await noraSees(c, out, (x) => x.state === "answered")).state, "answered");
    // A restart while the task works: its process is stopped, the task fails and never runs again.
    c.fake.mode("sleep");
    const next = await ask(c, "restart");
    assert.equal((await allowCodex(c, next.id)).status, 200);
    await waitFor(() => stateAt(c, next.id).state === "working" && c.fake.runs().find((x) => x.stdin.includes("restart"))?.child);
    const run = c.fake.runs().find((x) => x.stdin.includes("restart"))!;
    // A stranger's process recorded in another task is left alone.
    const stranger = spawn("/bin/sleep", ["30"], { stdio: "ignore" });
    const started = (await startTimeOf(stranger.pid!))!;
    const foreign = await ask(c, "foreign");
    c.s.core.store.updateInbound(foreign.id, { executor: { kind: "codex-task", project: c.proj, projectName: "northwind", mode: "read-only" }, codex: { pid: stranger.pid!, started, bin: c.fake.bin } });
    await c.s.core.store.flush();
    c.s.flow.codex.abandon();
    c.s.flow.stop();
    await c.s.core.close();
    const core = await restartCore(c.r, c.s);
    const flow = new MultiplayerFlow(core, c.s.host, { now: c.r.clock.now, tapMs: 0 });
    c.s.host.grants = flow.grants;
    await flow.start();
    assert.ok(gone(run.pid) && gone(run.child!), "the recorded process and its grandchild are gone");
    assert.deepEqual([core.store.getInbound(next.id)!.state, core.store.getInbound(next.id)!.reason], ["failed", "recipient-restarted"]);
    assert.equal(c.fake.runs().filter((x) => x.stdin.includes("restart")).length, 1, "it never ran again");
    assert.equal(gone(stranger.pid!), false, "the stranger's process lives");
    stranger.kill("SIGKILL");
    flow.stop();
    await core.close();
  } finally { await c.close(); }
});

test("Z-46: a stop whose ps fails is never Stopped: Sam's card reads failed, Nora reads Stop not confirmed; the child in its own session was not found", async () => {
  const c = await setup();
  try {
    c.s.flow.codex.limits.graceMs = 200;
    c.s.flow.codex.limits.verifyMs = 500;
    c.fake.mode("sleep");
    const { id, out } = await ask(c, "ps fails");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    // The grandchild needs a moment to leave the task's group.
    await new Promise((x) => setTimeout(x, 300));
    const run = c.fake.runs()[0];
    let calls = 0;
    c.s.flow.codex.ps = async () => { calls++; throw new Error("ps failed"); };
    const st = await c.apiS.call("POST", `inbox/${id}/stop`, {});
    assert.equal(st.status, 200, JSON.stringify(st.json));
    assert.ok(calls > 0, "the stop asked ps");
    assert.equal(st.json.interrupted, false);
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.deepEqual([card.state, card.reason, card.stop, card.declineText], ["declined", "stop-unconfirmed", "failed", "Stop not confirmed"]);
    const o = await noraSees(c, out, (x) => x.state === "declined" && x.stop !== "interrupt-requested");
    assert.deepEqual([o.declineText, o.stop], ["Stop not confirmed", "interrupt-unconfirmed"]);
    assert.ok(!/stopped by/i.test(JSON.stringify(o)), "Nora never reads Stopped");
    assert.ok(gone(run.pid), "the task's own process and group were still ended");
    assert.equal(gone(run.child!), false, "the child in its own session lives: that is what was not confirmed");
    process.kill(run.child!, "SIGKILL");
  } finally { await c.close(); }
});

test("Z-46, Z-47: a stop asked before a restart gets its outcome after it: the recorded process stopped = Stopped by S (sealed); a process that cannot be told apart = Stop not confirmed, and it is left alone", async () => {
  const c = await setup();
  try {
    c.fake.mode("sleep");
    const { id } = await ask(c, "stop then restart");
    assert.equal((await allowCodex(c, id)).status, 200);
    await waitFor(() => stateAt(c, id).state === "working" && c.fake.runs()[0]?.child);
    const run = c.fake.runs()[0];
    // The service dies right after the stop was written (asked, not known yet).
    c.s.flow.codex.abandon();
    c.s.core.store.updateInbound(id, { state: "declined", reason: "stop-unconfirmed", declineText: "Stop not confirmed", interrupt: "requested" });
    // Another stop asked before the restart, of a process recorded without its start time (it cannot be told apart).
    const stranger = spawn("/bin/sleep", ["30"], { stdio: "ignore" });
    const blind = await ask(c, "blind");
    c.s.core.store.updateInbound(blind.id, { state: "declined", reason: "stop-unconfirmed", declineText: "Stop not confirmed", interrupt: "requested",
      handedOffAt: c.r.clock.now(), executor: { kind: "codex-task", project: c.proj, projectName: "northwind", mode: "read-only" }, codex: { pid: stranger.pid!, started: "", bin: c.fake.bin } });
    await c.s.core.store.flush();
    c.s.flow.stop();
    await c.s.core.close();
    const core = await restartCore(c.r, c.s);
    const flow = new MultiplayerFlow(core, c.s.host, { now: c.r.clock.now, tapMs: 0 });
    c.s.host.grants = flow.grants;
    try {
      await flow.start();
      const t = core.store.getInbound(id)!;
      assert.deepEqual([t.state, t.reason, t.declineText, t.interrupt], ["declined", "stopped", "Stopped by S", "confirmed"]);
      assert.ok(t.declineSeal, "the new line is sealed");
      assert.ok(gone(run.pid) && gone(run.child!), "the recorded process and its grandchild are gone");
      const b = core.store.getInbound(blind.id)!;
      assert.deepEqual([b.reason, b.declineText, b.interrupt], ["stop-unconfirmed", "Stop not confirmed", "unconfirmed"]);
      assert.equal(gone(stranger.pid!), false, "a process that cannot be told apart is never stopped");
      // The same rule for a stop asked while this service runs.
      assert.equal(await flow.codex.stop(blind.id), false);
      assert.equal(gone(stranger.pid!), false);
    } finally {
      stranger.kill("SIGKILL");
      flow.stop();
      await core.close();
    }
  } finally { await c.close(); }
});

test("Z-38: a session whose permission mode is not known is offered with its warning line (bound by the hash), never suggested, and its approval says so", async () => {
  const c = await setup();
  try {
    // A fresh session that has not reported its mode yet, idle and first in the list; another one that asks.
    c.s.host.addSession({ sid: SID_S, name: "fresh", cwd: c.proj, permissionMode: null });
    c.s.host.addSession({ sid: SID_SX, name: "asks", cwd: c.proj, permissionMode: "default", idle: false });
    const { id } = await ask(c, "unknown mode");
    const a = await agents(c, id);
    const fresh = a.agents.find((x: any) => x.sid === SID_S);
    assert.deepEqual([fresh.supported, fresh.permissions], [true, "unknown"]);
    assert.ok(fresh.scope.includes(PERMISSIONS_UNKNOWN_LINE), "the warning line");
    assert.ok(!fresh.scope.some((l: string) => /asks you as usual/.test(l)), "never promised to ask");
    assert.notEqual(a.suggested, SID_S, "never suggested");
    assert.equal(a.suggested, null, "the only idle session is the unknown one: nothing is suggested");
    // The hash binds the line: once the session reports a mode that asks, the old hash no longer approves.
    c.s.host.addSession({ sid: SID_S, name: "fresh", cwd: c.proj, permissionMode: "default" });
    const stale = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: fresh.contentHash, executor: { kind: "claude-session", sid: SID_S } });
    assert.deepEqual([stale.status, stale.json.error], [409, "content-changed"]);
    c.s.host.addSession({ sid: SID_S, name: "fresh", cwd: c.proj, permissionMode: null });
    const ok = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: fresh.contentHash, executor: { kind: "claude-session", sid: SID_S } });
    assert.equal(ok.status, 200, JSON.stringify(ok.json));
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.ok(card.scope.includes(PERMISSIONS_UNKNOWN_LINE), "the card keeps the line it was approved with");
    assert.deepEqual(stateAt(c, id).executor, { kind: "claude-session", permissions: "unknown" });
    // With a session known to ask, that one is suggested.
    c.s.host.addSession({ sid: SID_SX, name: "asks", cwd: c.proj, permissionMode: "default", idle: true });
    const second = await ask(c, "known mode");
    assert.equal((await agents(c, second.id)).suggested, SID_SX);
  } finally { await c.close(); }
});

test("Z-38: a session that switches to skipping permission questions after the approval, or whose mode stops being known, gets no prompt", async () => {
  const c = await setup();
  try {
    for (const [mode, reason] of [["bypassPermissions", "bypass-session"], [null, "permissions-unknown"]] as const) {
      c.s.host.sends.length = 0;
      c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj, permissionMode: "default" });
      // The session is busy: the hand-off waits between tries and the task stays `allowed`.
      c.s.host.refuse = Array.from({ length: 2000 }, () => "busy");
      c.s.host.sleep = () => new Promise((r) => setTimeout(r, 20));
      const { id, out } = await ask(c, `switch ${reason}`);
      const row = (await agents(c, id)).agents.find((x: any) => x.sid === SID_S);
      assert.equal((await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
      await waitFor(() => c.s.host.sends.length > 0);
      c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj, permissionMode: mode });
      const n0 = c.s.host.sends.length;
      await waitFor(() => stateAt(c, id).state === "failed", 5000);
      assert.equal(stateAt(c, id).reason, reason);
      assert.ok(c.s.host.sends.length <= n0 + 1, "at most the try already on its way");
      assert.equal(c.s.host.sends.filter((x) => x.result.outcome === "sent").length, 0, "the prompt never went");
      const o = await noraSees(c, out, (x) => x.state === "failed");
      assert.deepEqual([o.state, o.failReason], ["failed", reason]);
      c.s.host.refuse = [];
    }
  } finally { await c.close(); }
});

test("A send that throws may have reached the session: a stop meanwhile sends Esc, the prompt is never sent again", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    const realSend = c.s.host.send.bind(c.s.host);
    let calls = 0;
    let fail: ((e: Error) => void) | null = null;
    c.s.host.send = (r) => (r.caller === "peer" ? new Promise((_, rej) => { calls++; fail = rej; }) : realSend(r));
    const { id } = await ask(c, "send throws");
    const row = (await agents(c, id)).agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => calls === 1);
    const stopping = c.apiS.call("POST", `inbox/${id}/stop`, {});
    await waitFor(() => stateAt(c, id).state === "declined");
    fail!(new Error("host failed"));
    const st = await stopping;
    assert.equal(st.status, 200, JSON.stringify(st.json));
    assert.deepEqual(c.s.host.interrupts, [SID_S], "the text may be in the terminal: Esc");
    await waitFor(() => !c.s.flow.exec.busy);
    assert.equal(calls, 1, "never sent again");
    // Without a stop, the same throw counts as handed off and ends the task, not WORKING.
    calls = 0;
    const second = await ask(c, "send throws again");
    const row2 = (await agents(c, second.id)).agents.find((x: any) => x.sid === SID_S);
    c.s.host.send = (r) => (r.caller === "peer" ? (calls++, Promise.reject(new Error("host failed"))) : realSend(r));
    assert.equal((await c.apiS.call("POST", `inbox/${second.id}/allow`, { contentHash: row2.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => !c.s.flow.exec.busy && stateAt(c, second.id).state !== "allowed");
    const t = stateAt(c, second.id);
    // It may be in the terminal: the sender reads "not confirmed", never "nothing typed".
    assert.deepEqual([t.state, t.reason, !!t.handedOffAt, calls], ["failed", "not-confirmed", true, 1]);
  } finally { await c.close(); }
});

test("A hand-off that throws before anything is typed (its request file cannot be written) ends failed error: no grant, no prompt, the session is free again, Nora reads Failed", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    const { id, out } = await ask(c, "files cannot be written");
    const row = (await agents(c, id)).agents.find((x: any) => x.sid === SID_S);
    // The folder of request files is a plain file: writing request.md throws.
    const files = join(c.s.dir, "files");
    rmSync(files, { recursive: true, force: true });
    writeFileSync(files, "");
    assert.equal((await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => !c.s.flow.exec.busy && stateAt(c, id).state !== "allowed");
    const t = stateAt(c, id);
    assert.deepEqual([t.state, t.reason, t.handedOffAt ?? null], ["failed", "error", null]);
    assert.deepEqual(c.s.host.sends.filter((x) => x.caller === "peer"), [], "nothing typed");
    assert.equal(c.s.flow.consent.originOf(SID_S), null, "questions of the session are no longer tied to the request");
    const o = await noraSees(c, out, (x) => x.state === "failed");
    assert.equal(o.state, "failed");
    // The session takes the next request once files can be written again.
    rmSync(files, { force: true });
    const next = await ask(c, "after the disk is back");
    const row2 = (await agents(c, next.id)).agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${next.id}/allow`, { contentHash: row2.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => stateAt(c, next.id).state === "working");
  } finally { await c.close(); }
});

test("A Codex start that throws ends the task failed error and starts no process", async () => {
  const c = await setup();
  try {
    const { id } = await ask(c, "codex start throws");
    const a = await agents(c, id);
    const p = a.codex.projects[0];
    const m = p.modes.find((x: any) => x.mode === "read-only");
    // The lookup of the binary throws only at the start, once the approval is written.
    c.s.host.onCodexBin = () => { if (stateAt(c, id).state === "allowed") throw new Error("lookup failed"); };
    assert.equal((await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: m.contentHash, executor: { kind: "codex-task", project: p.id } })).status, 200);
    const t = await ended(c, id);
    assert.deepEqual([t.state, t.reason], ["failed", "error"]);
    assert.equal(c.s.flow.codex.spawned, 0);
  } finally { await c.close(); }
});

test("Esc taken by the terminal is not yet a stop: Stopped only once the session is back at its prompt; still busy = Stop not confirmed", async () => {
  const c = await setup();
  try {
    c.s.flow.consent.escConfirmMs = 300;
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj });
    const { id, out } = await ask(c, "esc taken, turn goes on");
    const row = (await agents(c, id)).agents.find((x: any) => x.sid === SID_S);
    assert.equal((await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: row.contentHash, executor: { kind: "claude-session", sid: SID_S } })).status, 200);
    await waitFor(() => stateAt(c, id).state === "working");
    // The turn runs on: the session never comes back to its prompt.
    c.s.host.addSession({ sid: SID_S, name: "work", cwd: c.proj, idle: false });
    const st = await c.apiS.call("POST", `inbox/${id}/stop`, {});
    assert.deepEqual([st.status, st.json.interrupted], [200, false]);
    assert.deepEqual(c.s.host.interrupts, [SID_S], "Esc was sent");
    const card = (await c.apiS.call("GET", `inbox/${id}`)).json.card;
    assert.deepEqual([card.reason, card.stop, card.declineText], ["stop-unconfirmed", "failed", "Stop not confirmed"]);
    const o = await noraSees(c, out, (x) => x.state === "declined" && x.stop !== "interrupt-requested");
    assert.deepEqual([o.declineText, o.stop], ["Stop not confirmed", "interrupt-unconfirmed"]);
  } finally { await c.close(); }
});

test("The sessions of this Mac are listed for an agent request only: 409 not-in-beta for a question to the person and while the app does not show agent requests", async () => {
  const c = await setup();
  try {
    c.s.host.addSession({ sid: SID_S, name: "sam-api", cwd: c.proj });
    const pv = await c.apiN.call("POST", "outbox/preview", { to: peerAt(c.n, c.s).peerId, kind: "ask-person", quote: "Lunch at noon?" });
    assert.equal(pv.status, 200, JSON.stringify(pv.json));
    const sent = await c.apiN.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken });
    await delivered(c.n, sent.json.task.id);
    const q = c.s.core.store.listInbound().find((x) => x.senderTaskId === sent.json.task.id)!;
    const forQuestion = await c.apiS.call("GET", `inbox/${q.id}/agents`);
    assert.deepEqual([forQuestion.status, forQuestion.json.error, forQuestion.json.agents], [409, "not-in-beta", undefined]);
    const { id } = await ask(c, "list");
    assert.equal((await agents(c, id)).agents.some((x: any) => x.sid === SID_S), true, "an agent request lists them");
    Object.defineProperty(c.s.core, "agentRequests", { get: () => false, configurable: true });
    const off = await c.apiS.call("GET", `inbox/${id}/agents`);
    assert.deepEqual([off.status, off.json.error, off.json.agents], [409, "not-in-beta", undefined]);
  } finally { await c.close(); }
});

test("While the app does not show requests to the agent, an approval of one is 409 not-in-beta and nothing starts", async () => {
  const c = await setup();
  try {
    const { id } = await ask(c, "toggle");
    const a = await agents(c, id);
    const p = a.codex.projects[0];
    Object.defineProperty(c.s.core, "agentRequests", { get: () => false, configurable: true });
    const r = await c.apiS.call("POST", `inbox/${id}/allow`, { contentHash: p.modes[0].contentHash, executor: { kind: "codex-task", project: p.id } });
    assert.deepEqual([r.status, r.json.error], [409, "not-in-beta"]);
    assert.equal(stateAt(c, id).state, "received");
    assert.equal(c.s.flow.codex.spawned, 0);
  } finally { await c.close(); }
});
