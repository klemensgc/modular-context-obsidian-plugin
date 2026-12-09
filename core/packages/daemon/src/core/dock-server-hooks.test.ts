/** Krok 7: trasy hooków /hook/observe, /hook/observe-lite, /hook/decide, GET /api/sessions,
 *  liczniki w /api/health oraz cli.sync / proc.sync z serwera. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { SessionStore } from "../session-store";
import type { ProcTable } from "../proc-table";
import type { CliSessionInfo } from "../state";
import { PROC_GONE_AFTER_MS, PROC_GONE_STREAK } from "../state";
import { ControlBridge, HOOK_TIMEOUT_MS, type SettleHow } from "./control-bridge";
import { HookIntake, HOSTED_TIMEOUT_MS, hostedErrorReply, hostedReply, type HookPrompt, type HookSessionStart } from "./hook-intake";
import { RoutineGate } from "./routine-gate";
import type { RecordInput } from "./routine-history";
import { BUNDLED_SHIM } from "../doctor";
import { launcherScript } from "../hooks/launcher";

/** Prawdziwy shim Node (`BUNDLED_SHIM` = bajty `dist/dock-hook.cjs`) zapisany w katalogu tymczasowym, opcjonalnie
 *  z launcherem `<dir>/dock-hook.sh` (`launcherScript(process.execPath, shim)`, K0-01) — bez Pythona (WP1-C10). */
async function writeShim(t: { after(fn: () => void | Promise<void>): void }): Promise<{ shim: string; launcher: string }> {
  const { mkdtemp, rm, writeFile } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const dir = await mkdtemp(join(tmpdir(), "mc-dsh-shim-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const shim = join(dir, "dock-hook.cjs");
  const launcher = join(dir, "dock-hook.sh");
  await writeFile(shim, BUNDLED_SHIM);
  await writeFile(launcher, launcherScript(process.execPath, shim), { mode: 0o600 });
  return { shim, launcher };
}

/** Jedno wywołanie hooka jak Claude Code: `file args…` z payloadem na stdin; stdout i stderr muszą być puste. */
async function runHook(file: string, args: string[], payload: unknown, env: Record<string, string | undefined>): Promise<void> {
  const { execFile } = await import("node:child_process");
  await new Promise<void>((resolve, reject) => {
    const child = execFile(file, args, { env, timeout: 5000 }, (error, stdout, stderr) => {
      if (error) return reject(error);
      try { assert.equal(stdout, ""); assert.equal(stderr, ""); resolve(); } catch (e) { reject(e); }
    });
    child.stdin!.end(JSON.stringify(payload));
  });
}

const SID = "abcdef12-3456-7890-abcd-ef1234567890";
/** Below the shortest slow path (PEER_TOTAL_TIMEOUT_MS = 1500), well above a round trip on a loaded machine. */
const OBSERVE_REPLY_MAX_MS = 1000;
const LEASE = 5_000;
const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };

function hooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra };
}
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function pollUntil(check: () => boolean | Promise<boolean>, ms = 2000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}

interface SetupOpts { store?: boolean; extra?: Partial<DockServerHooks>; syncIntervalMs?: number; windowEvidenceMs?: number }
async function setup(t: { after(fn: () => void): void }, opts: SetupOpts = {}) {
  const sessions = opts.store === false ? undefined : new SessionStore();
  const server = await startDockServer(0, hooks({ ...(sessions ? { sessions } : {}), ...opts.extra }),
    { viewerTimeoutMs: LEASE, peerGuard: PeerGuard.fixed("human"), ...(opts.syncIntervalMs ? { syncIntervalMs: opts.syncIntervalMs } : {}),
      ...(opts.windowEvidenceMs ? { windowEvidenceMs: opts.windowEvidenceMs } : {}) });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async (path: string) => (await fetch(base + path)).json() as Promise<any>;
  const post = (path: string, body: unknown, headers: Record<string, string> = JSON_HEADERS) =>
    fetch(base + path, { method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body) });
  const rec = async (sid = SID) => (await get("/api/sessions")).sessions.find((s: any) => s.sid === sid);
  /** Żądanie decyzji z zegarem; output/ms wypełnione po odpowiedzi. */
  const decide = (body: unknown) => {
    const started = Date.now();
    const state: { status?: number; output?: unknown; ms?: number } = {};
    const done = post("/hook/decide", body).then(async (r) => {
      state.status = r.status; state.output = await r.json(); state.ms = Date.now() - started; return state;
    });
    return { done, state };
  };
  const ready = () => post("/api/viewer", { viewerId: "viewer-hooks-" + "a".repeat(16), ready: true });
  return { server, sessions, base, get, post, rec, decide, ready };
}

const observe = (hook_event_name: string, extra: Record<string, unknown> = {}) =>
  ({ session_id: SID, hook_event_name, cwd: "/w", transcript_path: "/t.jsonl", ...extra });
const permission = (tool_input: Record<string, unknown>, tool_name = "Bash", sid = SID) =>
  ({ session_id: sid, hook_event_name: "PermissionRequest", cwd: "/w", permission_mode: "default",
    tool_name, tool_input, transcript_path: "/t.jsonl" });

test("observe: prompt → working, stop → idle; odpowiedź {} bez czekania na wolną ścieżkę; liczniki w /api/health", async (t) => {
  const { post, rec, get } = await setup(t);
  for (const [name, phase] of [["SessionStart", "idle"], ["UserPromptSubmit", "working"], ["Stop", "idle"]] as const) {
    const started = Date.now();
    const r = await post("/hook/observe", observe(name, name === "UserPromptSubmit" ? { prompt: "tajny prompt" }
      : name === "Stop" ? { last_assistant_message: "Gotowe." } : { source: "startup" }));
    const ms = Date.now() - started;
    assert.equal(r.status, 200);
    assert.deepEqual(await r.json(), {});
    // The threshold catches waiting on a slow path: identifying the caller takes up to 1.5–2.5 s
    // (PEER_TOTAL_TIMEOUT_MS, PEER_CLASSIFY_TIMEOUT_MS) and a decision minutes. It is not a speed benchmark: on a
    // loaded Mac at background priority a plain round trip took over 300 ms.
    assert.ok(ms < OBSERVE_REPLY_MAX_MS, `${name}: odpowiedź po ${ms} ms`);
    await pollUntil(async () => (await rec())?.phase === phase);
  }
  const s = await rec();
  assert.equal(s.cwd, "/w");
  assert.equal(s.lastStop.messageHead, "Gotowe.");
  assert.equal(JSON.stringify(await get("/api/sessions")).includes("tajny prompt"), false, "treść promptu nie trafia do stanu");
  const health = await get("/api/health");
  assert.equal(health.hooks.observed, 3);
  assert.equal(health.hooks.rejected, 0);
  assert.equal(typeof health.hooks.lastAt, "number");
  assert.deepEqual(health.sessions, { count: 1, rev: (await get("/api/sessions")).rev, live: 1, hooked: 1, cliOnly: 0 });
  // Nieznane zdarzenie / zły JSON: nadal 200 {}, liczone jako odrzucone.
  const odd = await post("/hook/observe", observe("CośNowego"));
  assert.equal(odd.status, 200);
  assert.deepEqual(await odd.json(), {});
  const bad = await post("/hook/observe", "{nie json");
  assert.equal(bad.status, 200);
  await pollUntil(async () => (await get("/api/health")).hooks.rejected === 2);
});

test("observe: brak X-MC-Dock albo Origin → 403; nagłówki X-MC-Terminal trafiają do rekordu, pusty = null", async (t) => {
  const { post, rec, base } = await setup(t);
  assert.equal((await post("/hook/observe", observe("SessionStart"), { "Content-Type": "application/json" })).status, 403);
  const withOrigin = await fetch(base + "/hook/observe", { method: "POST",
    headers: { ...JSON_HEADERS, Origin: base }, body: JSON.stringify(observe("SessionStart")) });
  assert.equal(withOrigin.status, 403);
  const r = await post("/hook/observe", observe("SessionStart", { source: "startup" }),
    { ...JSON_HEADERS, "X-MC-Terminal": "mc-term-7", "X-MC-Term-Session": "", "X-MC-Term-Program": "iTerm.app" });
  assert.equal(r.status, 200);
  await pollUntil(async () => !!(await rec()));
  assert.deepEqual((await rec()).terminal, { mcTerminalId: "mc-term-7", termSessionId: null, termProgram: "iTerm.app", tty: null });
  // Shim: mc_agent i mc_env, gdy nagłówków brak.
  const CX = "019a0000-1111-7222-8333-444455556666";
  await post("/hook/observe", { session_id: CX, hook_event_name: "SessionStart", source: "startup", cwd: "/c",
    mc_agent: "codex", mc_pid: 1, mc_env: { MC_TERMINAL_ID: "mc-9", TERM_SESSION_ID: "w0t1p0:abc" } });
  await pollUntil(async () => !!(await rec(CX)));
  const cx = await rec(CX);
  assert.equal(cx.agent, "codex");
  assert.deepEqual(cx.terminal, { mcTerminalId: "mc-9", termSessionId: "w0t1p0:abc", termProgram: null, tty: null });
});

test("observe-lite: czyta tylko session_id, hook_event_name, tool_name, tool_use_id — reszta ignorowana", async (t) => {
  const { post, rec, get } = await setup(t);
  const big = "x".repeat(1024 * 1024);
  const r = await post("/hook/observe-lite", { session_id: SID, hook_event_name: "PostToolUse", tool_name: "Bash",
    tool_use_id: "toolu_1", cwd: "/sekret", transcript_path: "/t.jsonl", mc_agent: "codex",
    mc_env: { MC_TERMINAL_ID: "mc-1" }, tool_input: { command: "cat .env" }, tool_response: { stdout: big } });
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), {});
  await pollUntil(async () => !!(await rec()));
  const s = await rec();
  assert.equal(s.agent, "claude");
  assert.equal(s.cwd, null);
  assert.equal(s.transcriptPath, null);
  assert.equal(s.terminal.mcTerminalId, null);
  const dump = JSON.stringify(await get("/api/sessions"));
  assert.equal(dump.includes("cat .env") || dump.includes("xxxx"), false);
});

test("ciało > 4 MB → 413 bez treści (observe i decide)", async (t) => {
  const { post, get } = await setup(t);
  const huge = JSON.stringify(observe("PostToolUse", { tool_name: "Bash", tool_response: "y".repeat(4 * 1024 * 1024 + 10) }));
  for (const path of ["/hook/observe", "/hook/observe-lite", "/hook/decide"]) {
    const r = await post(path, huge);
    assert.equal(r.status, 413, path);
    assert.equal(await r.text(), "");
  }
  assert.equal((await get("/api/health")).hooks.rejected, 3);
  assert.equal((await get("/api/sessions")).sessions.length, 0);
});

test("decide: PermissionRequest bez tool_use_id dwa razy z tym samym tool_input → jeden pending, identyczne odpowiedzi", async (t) => {
  const { server, get, post, rec, decide, ready } = await setup(t);
  await ready();
  await post("/hook/observe", observe("UserPromptSubmit"));
  // Ta sama treść, inna kolejność kluczy — kanoniczny JSON daje ten sam klucz.
  const a = decide(permission({ command: "npm test", description: "testy" }));
  await pollUntil(() => server.hasPending(SID));
  const b = decide(permission({ description: "testy", command: "npm test" }));
  await pollUntil(async () => (await get("/api/health")).hooks.decided === 2);
  assert.equal((await get("/api/health")).pending, 1);
  const blocked = await rec();
  assert.equal(blocked.phase, "blocked");
  assert.equal(blocked.pending.length, 1);
  assert.deepEqual(blocked.waitTool, { toolUseId: null, toolName: "Bash" });
  const agents = (await get("/api/agents")).agents;
  assert.equal(agents.length, 1);
  const requestId = agents[0].request.id;
  assert.equal(blocked.pending[0], requestId);
  const resp = await post("/api/respond", { id: `c:${SID}`, requestId, action: "allow" });
  assert.equal(resp.status, 200);
  const [ra, rb] = await Promise.all([a.done, b.done]);
  assert.equal(ra.status, 200);
  assert.deepEqual(ra.output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow" } } });
  assert.deepEqual(rb.output, ra.output);
  await pollUntil(async () => (await rec()).phase === "working");
  assert.deepEqual((await rec()).pending, []);
  // Ten sam klucz po rozstrzygnięciu (w oknie 60 s) → {} od razu, bez nowego pending.
  const again = decide(permission({ command: "npm test", description: "testy" }));
  const r = await again.done;
  assert.deepEqual(r.output, {});
  assert.ok(r.ms! < 200, `po ${r.ms} ms`);
  assert.equal(server.hasPending(SID), false);
  // Duplikat bez karty, ale stan pokazuje okno w terminalu (permission.shown), nie „working”.
  const shown = await rec();
  assert.equal(shown.phase, "waiting");
  assert.equal(shown.detail, "dialog w terminalu");
  // PostToolUse niesie id, czekanie go nie zna — dopasowanie po nazwie.
  await post("/hook/observe-lite", { session_id: SID, hook_event_name: "PostToolUse", tool_name: "Bash", tool_use_id: "toolu_x" });
  await pollUntil(async () => (await rec()).phase === "working");
});

test("S0: to samo polecenie po oknie duplikatu (HASH_DEDUPE_MS = 1 s) to nowa decyzja na tablicy", async (t) => {
  let now = Date.now();
  const sessions = new SessionStore();
  const { HookIntake, HASH_DEDUPE_MS } = await import("./hook-intake");
  const { ControlBridge } = await import("./control-bridge");
  const bridge = new ControlBridge();
  t.after(() => bridge.close());
  const intake = new HookIntake(bridge, sessions, () => now);
  t.after(() => intake.close());
  const headers = { mcTerminalId: null, termSessionId: null, termProgram: null };
  const outs: object[] = [];
  const body = () => ({ ...permission({ command: "npm test" }), bridge_sent_at: now });
  intake.decide(body(), headers, (o) => outs.push(o));
  assert.equal(bridge.size, 1);
  bridge.settle(bridge.openFor(SID)[0].requestId, {}, "terminal");
  now += 200;
  assert.equal(intake.decide(body(), headers, (o) => outs.push(o)), null, "duplikat dostawy → {} od razu");
  assert.equal(bridge.size, 0);
  now += HASH_DEDUPE_MS;
  intake.decide(body(), headers, (o) => outs.push(o));
  assert.equal(bridge.size, 1, "ponowne wywołanie po chwili czeka na człowieka");
  assert.deepEqual(outs, [{}, {}]);
});

test("decide: dwa identyczne żądania w tym samym ticku → jeden pending; inny agent_id → osobna decyzja", async (t) => {
  const { server, get, post, decide, ready } = await setup(t);
  await ready();
  await post("/hook/observe", observe("UserPromptSubmit"));
  const body = permission({ command: "rm -rf build" });
  const [a, b] = [decide(body), decide(body)];
  await pollUntil(async () => (await get("/api/health")).hooks.decided === 2);
  assert.equal((await get("/api/health")).pending, 1);
  const sub = decide({ ...body, agent_id: "sub-1" });
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  const agents = (await get("/api/agents")).agents;
  const requestId = agents[0].request.id;
  await post("/api/respond", { id: `c:${SID}`, requestId, action: "deny", feedback: "nie" });
  const [ra, rb] = await Promise.all([a.done, b.done]);
  assert.deepEqual(rb.output, ra.output);
  assert.equal(server.hasPending(SID), true, "decyzja subagenta nadal otwarta");
  void sub;
});

test("decide: inny tool_input → dwa pending; tool_use_id (PermissionRequest AskUserQuestion) jest kluczem", async (t) => {
  const { server, get, decide, ready } = await setup(t);
  await ready();
  const a = decide(permission({ command: "ls" }));
  const b = decide(permission({ command: "pwd" }));
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  const ask = { session_id: SID, hook_event_name: "PermissionRequest", tool_name: "AskUserQuestion", tool_use_id: "toolu_ask",
    tool_input: { questions: [{ question: "Który?", options: [{ label: "A" }, { label: "B" }] }] } };
  const c = decide(ask);
  const d = decide({ ...ask, tool_input: { questions: [{ question: "Inne pytanie?", options: [{ label: "X" }] }] } });
  await pollUntil(async () => (await get("/api/health")).hooks.decided === 4);
  assert.equal((await get("/api/health")).pending, 3, "ten sam tool_use_id dołącza mimo innego tool_input");
  server.close();
  const outs = await Promise.all([a.done, b.done, c.done, d.done]);
  for (const o of outs) assert.deepEqual(o.output, {});
});

test("decide: prompt w trakcie pending → {} (superseded), /api/sessions pokazuje working", async (t) => {
  const { server, post, rec, decide, ready } = await setup(t);
  await ready();
  await post("/hook/observe", observe("UserPromptSubmit"));
  const a = decide(permission({ command: "rm -rf build" }));
  await pollUntil(() => server.hasPending(SID));
  await pollUntil(async () => (await rec()).phase === "blocked");
  const started = Date.now();
  await post("/hook/observe", observe("UserPromptSubmit"));
  const r = await a.done;
  assert.deepEqual(r.output, {});
  assert.ok(Date.now() - started < 500);
  assert.equal(server.hasPending(SID), false);
  const s = await rec();
  assert.equal(s.phase, "working");
  assert.deepEqual(s.pending, []);
});

test("S0: bez widza PermissionRequest czeka; AskUserQuestion i ExitPlanMode trzymane w PermissionRequest", async (t) => {
  const { server, post, rec, get, decide } = await setup(t);
  // Żadnego widza (ani GET /api/agents, ani /api/viewer): decyzja i tak czeka.
  await post("/hook/observe", observe("UserPromptSubmit"));
  const bash = decide(permission({ command: "ls" }));
  await pollUntil(() => server.hasPending(SID));
  await pollUntil(async () => (await rec()).phase === "blocked");
  const ask = decide({ ...permission({ questions: [{ question: "Który kolor?", options: [{ label: "Czerwony" }, { label: "Niebieski" }] }] }, "AskUserQuestion"),
    tool_use_id: "toolu_q" });
  const plan = decide({ ...permission({ plan: "# Plan\n1. krok", planFilePath: "/p.md" }, "ExitPlanMode", "fedcba98-3456-7890-abcd-ef1234567890"),
    tool_use_id: "toolu_p" });
  await pollUntil(async () => (await get("/api/health")).pending === 3);
  const rows = (await get("/api/agents?monitor=1")).agents;
  const planRow = rows.find((a: any) => a.sessionId === "fedcba98-3456-7890-abcd-ef1234567890");
  assert.equal(planRow.request.type, "plan");
  assert.equal(planRow.request.plan, "# Plan\n1. krok");
  // Odpowiedź na pytanie: allow + updatedInput z answers (tak Claude Code 2.1.303 pokazuje „User answered…”).
  const r0 = rows.find((a: any) => a.sessionId === SID);
  assert.equal(r0.request.type, "permission", "jedna widoczna decyzja na sesję, w kolejności przyjścia");
  assert.equal((await post("/api/respond", { id: `c:${SID}`, requestId: r0.request.id, action: "allow" })).status, 200);
  await bash.done;
  const q = (await get("/api/agents?monitor=1")).agents.find((a: any) => a.sessionId === SID).request;
  assert.equal(q.type, "question");
  assert.equal((await post("/api/respond", { id: `c:${SID}`, requestId: q.id, action: "answer", answers: { "Który kolor?": "Czerwony" } })).status, 200);
  assert.deepEqual((await ask.done).output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "allow",
    updatedInput: { questions: [{ question: "Który kolor?", options: [{ label: "Czerwony" }, { label: "Niebieski" }] }], answers: { "Który kolor?": "Czerwony" } } } } });
  assert.equal((await post("/api/respond", { id: planRow.id, requestId: planRow.request.id, action: "feedback", feedback: "Dodaj krok 2" })).status, 200);
  assert.deepEqual((await plan.done).output, { hookSpecificOutput: { hookEventName: "PermissionRequest", decision: { behavior: "deny", message: "Dodaj krok 2" } } });
});

test("S0: PreToolUse na /hook/decide (stare wpisy) → {} od razu, bez klucza — PermissionRequest tego samego wywołania czeka", async (t) => {
  const { server, post, rec, get, decide } = await setup(t);
  await post("/hook/observe", observe("UserPromptSubmit"));
  const ask = { session_id: SID, hook_event_name: "PreToolUse", tool_name: "AskUserQuestion", tool_use_id: "toolu_same",
    tool_input: { questions: [{ question: "Który?", options: [{ label: "A" }] }] } };
  const pre = await decide(ask).done;
  assert.equal(pre.status, 200);
  assert.deepEqual(pre.output, {});
  assert.ok(pre.ms! < 500, `po ${pre.ms} ms`);
  assert.equal(server.hasPending(SID), false);
  assert.equal((await rec()).detail, "AskUserQuestion", "PreToolUse to tylko obserwacja (tool.pre)");
  // Stary shim (/api/hooks/request) z PreToolUse — też od razu.
  const legacy = await post("/api/hooks/request", { ...ask, bridge_request_id: "l".repeat(24), bridge_sent_at: Date.now() });
  assert.deepEqual(await legacy.json(), {});
  // Ten sam tool_use_id w PermissionRequest: pełna decyzja (nie „duplikat rozstrzygniętej”).
  const held = decide({ ...ask, hook_event_name: "PermissionRequest" });
  await pollUntil(() => server.hasPending(SID));
  assert.equal((await get("/api/health")).pending, 1);
  server.close();
  assert.deepEqual((await held.done).output, {});
});

test("S0: odpowiedź w terminalu — PostToolUse (tool_use_id, nazwa+wejście, dialog po nazwie) zamyka kartę; potem 409", async (t) => {
  const { server, post, rec, get, decide } = await setup(t);
  await post("/hook/observe", observe("UserPromptSubmit"));
  // 1) PermissionRequest bez tool_use_id: dopasowanie po kanonicznym tool_input z trasy lite.
  const bash = decide(permission({ command: "touch /tmp/x", description: "dotknij" }));
  await pollUntil(() => server.hasPending(SID));
  const requestId = (await get("/api/agents")).agents[0].request.id;
  // Inne wejście tego samego narzędzia (równoległe wywołanie) nie zamyka cudzej decyzji.
  await post("/hook/observe-lite", { ...observe("PostToolUse"), tool_name: "Bash", tool_use_id: "toolu_other",
    tool_input: { command: "ls" }, tool_response: { stdout: "" } });
  await sleep(50);
  assert.equal(server.hasPending(SID), true);
  const t0 = Date.now();
  await post("/hook/observe-lite", { ...observe("PostToolUse"), tool_name: "Bash", tool_use_id: "toolu_real",
    tool_input: { description: "dotknij", command: "touch /tmp/x" }, tool_response: { stdout: "" } });
  const out = await bash.done;
  assert.deepEqual(out.output, {}, "zamknięcie w terminalu = pusta odpowiedź (decyzję podjął człowiek w terminalu)");
  assert.ok(Date.now() - t0 < 1000);
  assert.equal(server.hasPending(SID), false);
  const after = await get("/api/agents");
  assert.equal(after.agents.length, 0, "karta znika");
  assert.deepEqual(after.settled.map((x: any) => x.requestId), [requestId]);
  const late = await post("/api/respond", { id: `c:${SID}`, requestId, action: "allow" });
  assert.equal(late.status, 409);
  assert.equal((await late.json()).error, "answered in terminal");
  assert.equal((await rec()).phase, "working", "nie „dialog w terminalu”");
  // 2) tool_use_id znany obu stronom: rozstrzyga id (inne id tej samej nazwy nie zamyka).
  const ask = decide({ ...permission({ questions: [{ question: "Q?", options: [{ label: "A" }] }] }, "AskUserQuestion"), tool_use_id: "toolu_q1" });
  await pollUntil(() => server.hasPending(SID));
  await post("/hook/observe-lite", { ...observe("PostToolUse"), tool_name: "AskUserQuestion", tool_use_id: "toolu_q0", tool_input: {} });
  await sleep(50);
  assert.equal(server.hasPending(SID), true);
  await post("/hook/observe-lite", { ...observe("PostToolUseFailure"), tool_name: "AskUserQuestion", tool_use_id: "toolu_q1", tool_input: {} });
  assert.deepEqual((await ask.done).output, {});
  // 3) Plan bez tool_use_id: dialog po nazwie (PostToolUse ExitPlanMode bywa bez tool_input).
  const plan = decide(permission({ plan: "# P" }, "ExitPlanMode"));
  await pollUntil(() => server.hasPending(SID));
  await post("/hook/observe-lite", { ...observe("PostToolUse"), tool_name: "ExitPlanMode", tool_use_id: "toolu_p" });
  assert.deepEqual((await plan.done).output, {});
  // 4) Subagent: PostToolUse głównej sesji nie zamyka decyzji subagenta.
  const sub = decide({ ...permission({ command: "rm -rf build" }), agent_id: "sub-1" });
  await pollUntil(() => server.hasPending(SID));
  await post("/hook/observe-lite", { ...observe("PostToolUse"), tool_name: "Bash", tool_input: { command: "rm -rf build" } });
  await sleep(50);
  assert.equal(server.hasPending(SID), true);
  await post("/hook/observe-lite", { ...observe("PostToolUse"), tool_name: "Bash", agent_id: "sub-1", tool_input: { command: "rm -rf build" } });
  assert.deepEqual((await sub.done).output, {});
});

test("S0: Esc w terminalu — Claude zrywa hook: karta znika, sesja idle 'przerwane w terminalu', późne respond → 409", async (t) => {
  const { server, post, rec, get, base } = await setup(t);
  await post("/hook/observe", observe("UserPromptSubmit"));
  const controller = new AbortController();
  const hook = fetch(base + "/hook/decide", { method: "POST", headers: JSON_HEADERS, signal: controller.signal,
    body: JSON.stringify(permission({ command: "touch /tmp/e" })) }).catch(() => "aborted");
  await pollUntil(() => server.hasPending(SID));
  const requestId = (await get("/api/agents")).agents[0].request.id;
  controller.abort();
  assert.equal(await hook, "aborted");
  await pollUntil(() => !server.hasPending(SID));
  await pollUntil(async () => (await rec()).phase === "idle");
  assert.equal((await rec()).detail, "przerwane w terminalu");
  // Zerwany hook to nie dowód odpowiedzi człowieka (bywa zabitym procesem): „closed in terminal”.
  assert.deepEqual((await get("/api/agents")).settled.map((x: any) => [x.requestId, x.how]), [[requestId, "disconnect"]]);
  const late = await post("/api/respond", { id: `c:${SID}`, requestId, action: "allow" });
  assert.equal(late.status, 409);
  assert.equal((await late.json()).error, "closed in terminal");
});

test("S0: Stop, StopFailure, SessionEnd, prompt i nowy proces zamykają decyzję jako „gone” (okna nie ma, nie wiadomo kto)", async (t) => {
  const { server, sessions, post, get, decide } = await setup(t);
  const settled: string[] = [];
  server.onDecisionSettled?.((info) => settled.push(info.how));
  for (const [name, extra] of [["Stop", {}], ["StopFailure", { error: { type: "rate_limit" } }], ["SessionEnd", { reason: "exit" }],
    ["UserPromptSubmit", {}]] as const) {
    await post("/hook/observe", observe("SessionStart", { source: "startup" }));
    await post("/hook/observe", observe("UserPromptSubmit"));
    const d = decide(permission({ command: `echo ${name}` }));
    await pollUntil(() => server.hasPending(SID));
    const requestId = (await get("/api/agents")).agents[0].request.id;
    await post("/hook/observe", observe(name, extra));
    assert.deepEqual((await d.done).output, {}, name);
    const late = await post("/api/respond", { id: `c:${SID}`, requestId, action: "allow" });
    assert.equal(late.status, 409, name);
    assert.equal((await late.json()).error, "request expired or already answered", name);
    assert.deepEqual((await get("/api/agents")).settled, [], "„gone” nie jest „Answered in terminal”");
  }
  assert.deepEqual(settled, ["gone", "gone", "gone", "gone"]);
  // Nowy proces tej samej sesji (SessionStart) wypiera decyzję starego: „gone”, nie „terminal”.
  await post("/hook/observe", observe("UserPromptSubmit"));
  const d = decide(permission({ command: "echo gone" }));
  await pollUntil(() => server.hasPending(SID));
  await post("/hook/observe", observe("SessionStart", { source: "resume" }));
  assert.deepEqual((await d.done).output, {});
  assert.equal(settled.at(-1), "gone");
  void sessions;
});

test("bez sessions w hooks: trasy działają, /api/sessions puste, decyzja przez stary /api/hooks/request", async (t) => {
  const { server, get, post, decide, ready } = await setup(t, { store: false });
  const r = await post("/hook/observe", observe("UserPromptSubmit"));
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), {});
  assert.deepEqual(await get("/api/sessions"), { rev: 0, sessions: [] });
  assert.deepEqual((await get("/api/health")).sessions, { count: 0, rev: 0, live: 0, hooked: 0, cliOnly: 0 });
  await ready();
  const a = decide(permission({ command: "ls" }));
  await pollUntil(() => server.hasPending(SID));
  const old = post("/api/hooks/request", { ...permission({ command: "pwd" }), bridge_request_id: "n".repeat(24), bridge_sent_at: Date.now(),
    tool_use_id: "toolu_old" }).then((x) => x.json());
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  server.close();
  assert.deepEqual((await a.done).output, {});
  assert.deepEqual(await old, {});
});

test("cli.sync z cliSessions co syncIntervalMs; proc.sync z procTable (onChange i odświeżenia)", async (t) => {
  const CLI = "11111111-aaaa-bbbb-cccc-000000000001";
  let list: CliSessionInfo[] = [{ sid: CLI, state: "working", name: "Z CLI", cwd: "/cli", kind: "interactive", startedAt: Date.now() }];
  let cliCalls = 0;
  const listeners = new Set<() => void>();
  const fake = {
    ok: true, updatedAt: 1,
    agents: [{ pid: 4242, agent: "claude", sessionId: SID, tty: "ttys004", ppid: 1, cwdHint: null }],
    agentSessions() { return this.agents; },
    onChange(cb: () => void) { listeners.add(cb); return () => { listeners.delete(cb); }; },
  };
  const { post, rec } = await setup(t, { syncIntervalMs: 20,
    extra: { cliSessions: () => { cliCalls++; return list; }, procTable: fake as unknown as ProcTable } });
  await pollUntil(async () => (await rec(CLI))?.phase === "working");
  const c = await rec(CLI);
  assert.equal(c.phaseSrc, "cli");
  assert.equal(c.title, "Z CLI");
  list = [{ ...list[0], state: "idle" }];
  await pollUntil(async () => (await rec(CLI)).phase === "idle");
  assert.ok(cliCalls >= 2);
  await post("/hook/observe", observe("SessionStart", { source: "startup" }));
  fake.updatedAt = 2;
  for (const cb of listeners) cb();
  await pollUntil(async () => (await rec())?.pid === 4242);
  assert.equal((await rec()).terminal.tty, "ttys004");
});

test("/api/focus: focusAgent zwracający Promise (krok 8) — trasa czeka na wynik", async (t) => {
  let resolveFocus!: (r: "focused" | "gone") => void;
  const seen: string[] = [];
  const { post } = await setup(t, { store: false, extra: { focusAgent: (id: string) => {
    seen.push(id);
    return new Promise((r) => { resolveFocus = r; });
  } } });
  const pending = post("/api/focus", { id: "p:0:3" });
  await pollUntil(() => seen.length === 1);
  resolveFocus("focused");
  const r = await pending;
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { ok: true, result: "focused" });
  const gone = post("/api/focus", { id: "c:abcdef1234567890" });
  await pollUntil(() => seen.length === 2);
  resolveFocus("gone");
  const g = await gone;
  assert.equal(g.status, 404);
  assert.deepEqual(await g.json(), { ok: false, result: "gone" });
});

test("krok 10: SessionStart Claude'a przez shim Node (--observe --agent claude) wiąże terminal z env tak samo jak nagłówki http; liczniki hooks.shim/http", async (t) => {
  const { server, post, rec, get } = await setup(t);
  // Shim jak w bundlu: `node <S>` (spec D5 v2 §11.2: process.execPath <tmp>/dock-hook.cjs zapisany z BUNDLED_SHIM).
  const { shim } = await writeShim(t);
  await runHook(process.execPath, [shim, "--observe", "--agent", "claude", "--port", String(server.port)],
    { session_id: SID, hook_event_name: "SessionStart", source: "startup", cwd: "/w", transcript_path: "/t.jsonl" },
    { PATH: process.env.PATH, MC_TERMINAL_ID: "obsidian:abc:0:3", TERM_SESSION_ID: "w1t0p0:Y", TERM_PROGRAM: "Apple_Terminal" });
  await pollUntil(async () => !!(await rec()));
  const viaShim = await rec();
  assert.equal(viaShim.agent, "claude");
  assert.deepEqual(viaShim.terminal, { mcTerminalId: "obsidian:abc:0:3", termSessionId: "w1t0p0:Y", termProgram: "Apple_Terminal", tty: null });
  // Następny hook http z tymi samymi nagłówkami: ten sam terminal, faza z hooka.
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: "x" }),
    { ...JSON_HEADERS, "X-MC-Terminal": "obsidian:abc:0:3", "X-MC-Term-Session": "w1t0p0:Y", "X-MC-Term-Program": "Apple_Terminal" });
  await pollUntil(async () => (await rec())?.phase === "working");
  assert.deepEqual((await rec()).terminal, viaShim.terminal);
  // Sygnał życia (spec D5 v2 §9.3): SessionStart z shima → hooks.shim; hook http tej sesji → hooks.http, bez unknownSids.
  const h = (await get("/api/health")).hooks;
  assert.deepEqual([h.shim.observed, h.http.observed, h.http.unknownSids], [1, 1, 0]);
  assert.equal(typeof h.shim.lastAt, "number");
});

test("S0 poprawka: bez widza i bez okna w terminalu (claude -p, subagent w tle) decyzja dostaje {} po WINDOW_EVIDENCE_MS", async (t) => {
  const EVIDENCE = 150;
  const { server, post, get, rec, decide } = await setup(t, { windowEvidenceMs: EVIDENCE });
  const settled: string[] = [];
  server.onDecisionSettled?.((info) => settled.push(info.how));
  await post("/hook/observe", observe("UserPromptSubmit"));
  // 1) Nikt nie patrzy, brak Notification: szybkie {} (Claude: „Permission prompts are not available”).
  const lone = decide(permission({ command: "touch /tmp/p" }));
  await pollUntil(() => server.hasPending(SID));
  assert.ok((await get("/api/agents?monitor=1")).agents[0].request, "karta widoczna w czasie odliczania");
  const r = await lone.done;
  assert.deepEqual(r.output, {});
  assert.ok(r.ms! >= EVIDENCE - 20 && r.ms! < EVIDENCE + 1500, `po ${r.ms} ms`);
  assert.deepEqual(settled, ["unattended"]);
  assert.equal(server.hasPending(SID), false);
  assert.deepEqual((await get("/api/agents?monitor=1")).settled, [], "nie „Answered in terminal”");
  // 2) Terminal potwierdza okno (Notification permission_prompt tej sesji): trzymamy dalej.
  const shown = decide(permission({ command: "touch /tmp/q" }));
  await pollUntil(() => server.hasPending(SID));
  await post("/hook/observe", observe("Notification", { notification_type: "permission_prompt", message: "Claude needs your permission" }));
  await sleep(EVIDENCE * 3);
  assert.equal(server.hasPending(SID), true, "okno w terminalu potwierdzone — czeka do limitu hooka");
  assert.equal(shown.state.output, undefined);
  assert.equal((await rec()).phase, "blocked");
  // Notification innej sesji nie potwierdza cudzej decyzji.
  const OTHER = "11111111-2222-3333-4444-555555555555";
  const other = decide(permission({ command: "touch /tmp/o" }, "Bash", OTHER));
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  await post("/hook/observe", observe("Notification", { notification_type: "permission_prompt" }));
  assert.deepEqual((await other.done).output, {});
  assert.equal(settled.at(-1), "unattended");
  // Odpowiedź z tablicy na potwierdzoną decyzję działa bez widza.
  const agents = (await get("/api/agents?monitor=1")).agents;
  const card = agents.find((a: any) => a.sessionId === SID);
  const resp = await post("/api/respond", { id: card.id, requestId: card.request.id, action: "allow" });
  assert.equal(resp.status, 200);
  assert.equal(((await shown.done).output as any).hookSpecificOutput.decision.behavior, "allow");
});

test("S0 poprawka: widz tablicy wystarcza — decyzja bez okna w terminalu czeka; utrata widza jej nie zwalnia", async (t) => {
  const EVIDENCE = 150;
  const { server, post, decide, ready } = await setup(t, { windowEvidenceMs: EVIDENCE });
  await ready();
  const d = decide(permission({ command: "touch /tmp/v" }));
  await pollUntil(() => server.hasPending(SID));
  await post("/api/viewer", { viewerId: "viewer-hooks-" + "a".repeat(16), ready: false });
  await sleep(EVIDENCE * 3);
  assert.equal(server.hasPending(SID), true);
  assert.equal(d.state.output, undefined);
  // Widz pojawił się w trakcie odliczania: na końcu odliczania decyzja zostaje.
  await post("/api/viewer", { viewerId: "viewer-hooks-" + "a".repeat(16), ready: false });
  const late = decide(permission({ command: "touch /tmp/w" }, "Bash", "22222222-3333-4444-5555-666666666666"));
  await sleep(20);
  await ready();
  await sleep(EVIDENCE * 3);
  assert.equal(late.state.output, undefined, "widz w chwili końca odliczania — trzymamy");
  server.close();
  assert.deepEqual((await late.done).output, {});
  assert.deepEqual((await d.done).output, {});
});

test("S0 poprawka: decyzja subagenta w tle przeżywa prompt i Stop sesji głównej; zamyka ją SubagentStop jako „gone”", async (t) => {
  const { server, post, get, rec, decide, ready } = await setup(t);
  await ready();
  const settled: [string, string][] = [];
  server.onDecisionSettled?.((info) => settled.push([info.tool, info.how]));
  await post("/hook/observe", observe("UserPromptSubmit"));
  const sub = decide({ ...permission({ command: "touch /tmp/sub" }), agent_id: "agent-bg-1" });
  await pollUntil(() => server.hasPending(SID));
  const main = decide(permission({ file_path: "/w/a.md", content: "x" }, "Write"));
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  assert.deepEqual((await rec()).subPending.map((x: any) => x.agentId), ["agent-bg-1"]);
  await post("/hook/observe", observe("Stop"));
  assert.deepEqual((await main.done).output, {}, "decyzja sesji głównej wyparta Stopem");
  await post("/hook/observe", observe("UserPromptSubmit"));
  await sleep(30);
  assert.equal(server.hasPending(SID), true, "decyzja subagenta nadal czeka");
  assert.equal(sub.state.output, undefined);
  assert.equal((await rec()).pending.length, 1);
  assert.deepEqual(settled, [["Write", "gone"]]);
  assert.deepEqual((await get("/api/agents")).settled, [], "nic nie jest „Answered in terminal”");
  // SubagentStop innego agenta nic nie zmienia; tego — zamyka jego decyzję.
  await post("/hook/observe", observe("SubagentStop", { agent_id: "agent-other" }));
  await sleep(30);
  assert.equal(server.hasPending(SID), true);
  await post("/hook/observe", observe("SubagentStop", { agent_id: "agent-bg-1" }));
  assert.deepEqual((await sub.done).output, {});
  assert.deepEqual(settled.at(-1), ["Bash", "gone"]);
  const after = await rec();
  assert.deepEqual([after.pending, after.subPending], [[], []]);
});

test("S0 poprawka: nowy plan tej sesji zamyka stary jako „terminal” — stara karta nie zasłania nowej, jej Approve → 409", async (t) => {
  const { server, post, get, decide, ready } = await setup(t);
  await ready();
  await post("/hook/observe", observe("UserPromptSubmit"));
  const plan = (text: string, agent?: string) => ({ ...permission({ plan: text, planFilePath: "/p.md" }, "ExitPlanMode"),
    ...(agent ? { agent_id: agent } : {}) });
  const first = decide(plan("# PLAN 1"));
  await pollUntil(() => server.hasPending(SID));
  const oldId = (await get("/api/agents")).agents[0].request.id;
  // Plan subagenta nie zamyka planu sesji głównej (osobne okna).
  const subPlan = decide(plan("# PLAN S", "agent-1"));
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  const second = decide(plan("# PLAN 2"));
  assert.deepEqual((await first.done).output, {});
  await pollUntil(async () => (await get("/api/health")).pending === 2);
  // Jedna karta na sesję: widoczna jest teraz otwarta decyzja (nie PLAN 1).
  const card = (await get("/api/agents")).agents[0];
  assert.notEqual(card.request.id, oldId);
  assert.notEqual(card.request.plan, "# PLAN 1");
  const stale = await post("/api/respond", { id: card.id, requestId: oldId, action: "allow" });
  assert.equal(stale.status, 409);
  assert.equal((await stale.json()).error, "answered in terminal");
  assert.equal(subPlan.state.output, undefined);
  server.close();
  assert.deepEqual((await second.done).output, {});
  assert.deepEqual((await subPlan.done).output, {});
});

// ───────── WP1-D4: decyzje hostowane zadań `claude -p` (kanał stdio; spec D1 §5.5, D1-13/14/15/31/32, K0-18, K0-31) ─────────
// HookIntake i ControlBridge bez serwera (jak test HASH_DEDUPE_MS): wpięcie `hostedSession` w startDockServer
// i `tasks.bindIntake` należą do pakietów kolejki dock-server.ts (spec D1 §8.1, WP1-D7).

const MIN = 60_000;
const NO_TERMINAL = { mcTerminalId: null, termSessionId: null, termProgram: null };
type RigContext = { after(fn: () => void): void; mock: { timers: { enable(o: { apis: "setTimeout"[] }): void; tick(ms: number): void } } };

/** Wspólny sztuczny zegar dla mostka, przyjmowania hooków i stanu; `mockTimers` = atrapa setTimeout. */
function hostedRig(t: RigContext, opts: { mockTimers?: boolean; hostedSession?: (sid: string) => boolean } = {}) {
  if (opts.mockTimers) t.mock.timers.enable({ apis: ["setTimeout"] });
  const clock = { now: 1_800_000_000_000 };
  const sessions = new SessionStore({ now: () => clock.now });
  const bridge = new ControlBridge(HOOK_TIMEOUT_MS, () => clock.now);
  const intake = new HookIntake(bridge, sessions, () => clock.now, opts.hostedSession ? { hostedSession: opts.hostedSession } : {});
  t.after(() => { bridge.close(); intake.close(); });
  const settled: [string, SettleHow][] = [];
  bridge.onSettled((info) => settled.push([info.requestId, info.how]));
  const advance = (ms: number) => { clock.now += ms; if (opts.mockTimers) t.mock.timers.tick(ms); };
  const observe = (name: string, extra: Record<string, unknown> = {}, sid = SID) =>
    intake.observe(JSON.stringify({ session_id: sid, hook_event_name: name, cwd: "/w", transcript_path: "/t.jsonl", ...extra }), NO_TERMINAL, false, clock.now);
  let n = 0;
  /** Karta z kanału stdio (tak woła ją runner zadań, spec D1 §5.5 pkt 2). */
  const hosted = (tool_name = "Bash", tool_input: Record<string, unknown> = { command: "npm test" }, extra: Record<string, unknown> = {},
    decideOpts: { timeoutMs?: number } = {}) => {
    const seen: { calls: number; output?: any; how?: SettleHow } = { calls: 0 };
    const body = { hook_event_name: "PermissionRequest", session_id: SID, cwd: "/w", tool_name, tool_input,
      tool_use_id: `toolu_hosted_${++n}`, ...extra };
    const handle = intake.decideHosted(body, (output, how) => { seen.calls++; seen.output = output; seen.how = how; }, decideOpts);
    return { requestId: handle.requestId, settle: handle.settle, seen, body };
  };
  /** Zwykła karta z hooka PermissionRequest (/hook/decide) tej samej sesji — dla porównania. */
  const hook = (tool_input: Record<string, unknown>, extra: Record<string, unknown> = {}) => {
    const outs: object[] = [];
    const detach = intake.decide({ ...permission(tool_input), ...extra }, NO_TERMINAL, (o) => outs.push(o));
    const open = bridge.openFor(String(extra.session_id ?? SID));
    return { outs, detach, requestId: open[open.length - 1]?.requestId };
  };
  const rec = (sid = SID) => sessions.state.sessions[sid];
  return { clock, sessions, bridge, intake, settled, advance, observe, hosted, hook, rec };
}

test("D4 · `session.start` nie zamyka karty hostowanej — ani prompt, Stop, StopFailure, SubagentStop, PostToolUse(Failure), SessionEnd, koniec procesu; zwykłą kartę te same zdarzenia zamykają", (t) => {
  const rig = hostedRig(t);
  // Każda iteracja ma własne polecenie: to samo w ≤ HASH_DEDUPE_MS byłoby duplikatem dostawy bez karty.
  let input: Record<string, unknown> = {};
  const cases: [string, Record<string, unknown>, SettleHow, string?][] = [
    ["SessionStart", { source: "startup" }, "gone"],
    ["SessionStart", { source: "resume" }, "gone"],
    ["UserPromptSubmit", {}, "gone"],
    ["Stop", {}, "gone"],
    ["StopFailure", { error: { type: "rate_limit" } }, "gone"],
    ["SessionEnd", { reason: "exit" }, "gone"],
    // PostToolUse niesie tool_use_id hostowanej i to samo wejście: zwykła karta (bez id) zamyka się jako „terminal”.
    ["PostToolUse", { tool_name: "Bash" }, "terminal"],
    ["PostToolUseFailure", { tool_name: "Bash" }, "terminal"],
    ["SubagentStop", { agent_id: "agent-bg" }, "gone", "agent-bg"],
  ];
  const kept: ReturnType<typeof rig.hosted>[] = [];
  for (const [i, [name, extra, how, agentId]] of cases.entries()) {
    input = { command: `npm test ${i}` };
    rig.advance(1_000);
    rig.observe("SessionStart", { source: "startup" });
    rig.observe("UserPromptSubmit");
    const agent = agentId ? { agent_id: agentId } : {};
    const h = rig.hosted("Bash", input, agent);
    const d = rig.hook(input, agent);
    assert.ok(rig.rec().pending.includes(h.requestId) && rig.rec().pending.includes(d.requestId!), `${name}: obie karty w stanie`);
    assert.equal(rig.rec().phase, "blocked", "decision.requested z decideHosted trafia do stanu (banery, H-D1-26)");
    rig.advance(1_000);
    rig.observe(name, name.startsWith("PostToolUse") ? { ...extra, tool_input: input, tool_use_id: h.body.tool_use_id } : extra);
    assert.deepEqual(d.outs, [{}], `${name}: zwykła karta zamknięta`);
    assert.deepEqual(rig.settled[rig.settled.length - 1], [d.requestId, how], name);
    assert.equal(h.seen.calls, 0, `${name}: hostowana nadal otwarta`);
    kept.push(h);
  }
  // Koniec procesu z proc.sync: sesja była na liście procesów, zniknęła, hooki milczą.
  input = { command: "npm test proc" };
  rig.advance(1_000);
  rig.observe("SessionStart", { source: "startup" });
  rig.observe("UserPromptSubmit");
  rig.intake.dispatch({ kind: "proc.sync", at: rig.clock.now, sessions: [{ sid: SID, pid: 4242, tty: null }] });
  const h = rig.hosted("Bash", input);
  const d = rig.hook(input);
  rig.advance(PROC_GONE_AFTER_MS + 1);
  for (let i = 0; i < PROC_GONE_STREAK; i++) {
    rig.advance(100);
    rig.intake.dispatch({ kind: "proc.sync", at: rig.clock.now, sessions: [] });
  }
  assert.equal(rig.rec().phase, "ended");
  assert.deepEqual(d.outs, [{}], "proc.sync: zwykła karta zamknięta");
  assert.deepEqual(rig.settled[rig.settled.length - 1], [d.requestId, "gone"]);
  assert.equal(h.seen.calls, 0, "proc.sync: hostowana nadal otwarta");
  kept.push(h);
  // Wszystkie hostowane karty żyją; zamyka je tablica (pierwsza w kolejce sesji jest widoczna).
  assert.equal(rig.bridge.size, kept.length);
  assert.ok(kept.every((k) => k.seen.calls === 0));
  assert.ok(rig.bridge.openFor(SID).every((o) => o.hosted));
  assert.equal(rig.bridge.decorate([])[0].request?.id, kept[0].requestId);
  rig.bridge.respond({ id: `c:${SID}`, requestId: kept[0].requestId, action: "allow" }, []);
  assert.equal(kept[0].seen.how, "board");
  assert.equal(kept[0].seen.calls, 1);
});

test("D4 · odpowiedź w 11. minucie → allow: decyzja hostowana bez widza nie dostaje „unattended”, nie wygasa z limitem hooka; w 30. minucie → deny + interrupt", (t) => {
  const rig = hostedRig(t, { mockTimers: true });
  rig.observe("SessionStart", { source: "startup" });
  rig.observe("UserPromptSubmit");
  const input = { file_path: "/w/a.md", content: "x" };
  const h = rig.hosted("Write", input);
  // Dla porównania: zwykła karta innej sesji bez widza i bez okna w terminalu → `{}` po WINDOW_EVIDENCE_MS.
  const OTHER = "11111111-2222-3333-4444-555555555555";
  const d = rig.hook({ command: "ls" }, { session_id: OTHER });
  rig.advance(15_000);
  assert.deepEqual(d.outs, [{}]);
  assert.deepEqual(rig.settled, [[d.requestId, "unattended"]]);
  assert.equal(h.seen.calls, 0, "bez odliczania „unattended” (D1-14; moduł bez dowodu obrazu nie skraca limitu, K0-31)");
  rig.advance(11 * MIN - 15_000); // 11. minuta: limit hooka (10 min) minął, limit zadania (30 min) nie
  assert.equal(h.seen.calls, 0);
  rig.bridge.respond({ id: `c:${SID}`, requestId: h.requestId, action: "allow" }, []);
  assert.equal(h.seen.how, "board");
  assert.deepEqual(hostedReply(h.seen.output, h.seen.how!, { input, timeoutMs: HOSTED_TIMEOUT_MS }),
    { response: { behavior: "allow", updatedInput: input }, stop: false, endClass: null });
  // Druga karta: bez odpowiedzi do limitu 30 min → `{}` z „timeout” → odmowa z przerwaniem, zadanie `no-answer`.
  const late = rig.hosted("Write", input);
  rig.advance(30 * MIN - 1);
  assert.equal(late.seen.calls, 0);
  rig.advance(1);
  assert.equal(late.seen.how, "timeout");
  assert.deepEqual(late.seen.output, {});
  const reply = hostedReply(late.seen.output, "timeout", { input, timeoutMs: HOSTED_TIMEOUT_MS });
  assert.deepEqual(reply, { response: { behavior: "deny", interrupt: true,
    message: "Brak odpowiedzi na tablicy przez 30 min. Zakończ pracę i opisz, na co czekasz." }, stop: false, endClass: "no-answer" });
  // Jawny limit zadania (tasks.decisionTimeoutMin) zamiast domyślnego.
  const custom = rig.hosted("Write", input, {}, { timeoutMs: 45 * MIN });
  rig.advance(44 * MIN);
  assert.equal(custom.seen.calls, 0);
  rig.advance(MIN);
  assert.equal(custom.seen.how, "timeout");
  // Zły limit (NaN) = domyślne 30 min zadania, nie 10 min hooka.
  const bad = rig.hosted("Write", input, {}, { timeoutMs: Number.NaN });
  rig.advance(30 * MIN - 1);
  assert.equal(bad.seen.calls, 0);
  rig.advance(1);
  assert.equal(bad.seen.how, "timeout");
});

test("D4 · passthrough: PermissionRequest z hooka sesji z hostedSession → {} od razu, bez karty, passthrough +1; po wyjściu procesu → zwykła karta", (t) => {
  const live = new Set([SID]);
  let throws = false;
  const rig = hostedRig(t, { hostedSession: (sid) => { if (throws) throw new Error("runner"); return live.has(sid); } });
  rig.observe("UserPromptSubmit");
  const outs: object[] = [];
  assert.equal(rig.intake.decide(permission({ command: "npm test" }), NO_TERMINAL, (o) => outs.push(o)), null, "odpowiedź od razu");
  assert.deepEqual(outs, [{}]);
  assert.equal(rig.bridge.size, 0, "brak karty z hooka — kartę daje kanał stdio");
  assert.equal(rig.intake.stats.passthrough, 1);
  assert.equal(rig.intake.stats.decided, 1);
  assert.equal(rig.rec().phase, "working", "bez „dialogu w terminalu” w stanie");
  // PreToolUse tej sesji: dotychczasowa gałąź obserwacji (bez passthrough).
  rig.intake.decide({ ...permission({ command: "npm test" }), hook_event_name: "PreToolUse", tool_use_id: "toolu_pre" }, NO_TERMINAL, (o) => outs.push(o));
  assert.equal(rig.intake.stats.passthrough, 1);
  // Inna sesja (bez zadania) → zwykła karta.
  const other = rig.hook({ command: "ls" }, { session_id: "11111111-2222-3333-4444-555555555555" });
  assert.equal(rig.bridge.size, 1);
  assert.deepEqual(other.outs, []);
  // Proces zadania zakończony (hostedLive → false): ta sama sesja dostaje zwykłą kartę.
  live.delete(SID);
  const after = rig.hook({ command: "npm test" });
  assert.equal(rig.bridge.size, 2);
  assert.deepEqual(after.outs, []);
  assert.equal(rig.intake.stats.passthrough, 1);
  // Wyjątek wywołania zwrotnego = sesja nie jest hostowana (zwykła karta, nie awaria trasy).
  live.add(SID);
  throws = true;
  rig.hook({ command: "pwd" });
  assert.equal(rig.bridge.size, 3);
});

test("D4 · decideHosted: wyjątek = brak karty i brak finish; hostedErrorReply daje odmowę z klasą plan-missing / bridge-409 / bridge-503 / bridge-400", (t) => {
  const rig = hostedRig(t);
  let finished = 0;
  const call = (body: unknown) => {
    try { rig.intake.decideHosted(body, () => { finished++; }); return null; } catch (error) { return error; }
  };
  const base = { hook_event_name: "PermissionRequest", session_id: SID, cwd: "/w", tool_name: "Bash", tool_input: { command: "ls" } };
  const plan = hostedErrorReply(call({ ...base, tool_name: "ExitPlanMode", tool_input: { planFilePath: "/p.md" }, tool_use_id: "toolu_plan" }));
  assert.deepEqual(plan, { errorClass: "plan-missing", response: { behavior: "deny",
    message: "Tablica nie może pokazać planu (brak treści planu). Zakończ pracę i wypisz plan w odpowiedzi; właściciel odpowie przez »Kontynuuj«." } });
  assert.equal(call({ ...base, tool_use_id: "toolu_dup" }), null);
  const dup = hostedErrorReply(call({ ...base, tool_use_id: "toolu_dup" }));
  assert.equal(dup.errorClass, "bridge-409");
  assert.equal(dup.response.message, "Tablica nie mogła przyjąć tego pytania. Zakończ pracę i opisz, na co czekasz.");
  assert.equal(hostedErrorReply(call("nie obiekt")).errorClass, "bridge-400");
  assert.equal(hostedErrorReply(call({ ...base, hook_event_name: "PreToolUse", tool_use_id: "toolu_pre" })).errorClass, "bridge-400");
  for (let i = 1; i < 64; i++) assert.equal(call({ ...base, tool_use_id: `toolu_many_${i}` }), null);
  assert.equal(rig.bridge.size, 64);
  assert.equal(hostedErrorReply(call({ ...base, tool_use_id: "toolu_65" })).errorClass, "bridge-503", "65. otwarta decyzja");
  // Inny wyjątek: klasa ogólna, treść błędu nie trafia do komunikatu dla agenta.
  const other = hostedErrorReply(new Error("sekretna treść"));
  assert.equal(other.errorClass, "bridge-error");
  assert.equal(other.response.message.includes("sekretna"), false);
  assert.equal(finished, 0, "finish nie jest wołany przy wyjątku");
  assert.equal(rig.intake.stats.hosted, 64);
  rig.bridge.close();
  assert.equal(hostedErrorReply(call({ ...base, tool_use_id: "toolu_closed" })).errorClass, "bridge-503");
  assert.equal(finished, 64, "zamknięcie mostka rozstrzyga przyjęte karty (closed)");
});

test("D4 · HostedDecision.settle (control_cancel_request, wyjście procesu) → „gone” bez zapisu; zamknięcie mostka → stop zadania; liczniki hooków nietknięte", (t) => {
  const rig = hostedRig(t);
  rig.observe("UserPromptSubmit");
  const stats = { ...rig.intake.stats };
  const input = { command: "npm test" };
  const cancelled = rig.hosted("Bash", input);
  cancelled.settle();
  assert.equal(cancelled.seen.how, "gone");
  assert.deepEqual(cancelled.seen.output, {});
  assert.deepEqual(hostedReply({}, "gone", { input, timeoutMs: HOSTED_TIMEOUT_MS }), { response: null, stop: false, endClass: null });
  cancelled.settle("terminal");
  assert.equal(cancelled.seen.calls, 1, "settle idempotentne");
  // Wyjątek czekającego (np. zapis na stdin) nie przerywa rozstrzygnięcia ani słuchaczy mostka.
  const broken = rig.intake.decideHosted({ hook_event_name: "PermissionRequest", session_id: SID, tool_name: "Bash",
    tool_input: input, tool_use_id: "toolu_broken" }, () => { throw new Error("stdin"); });
  assert.doesNotThrow(() => rig.bridge.respond({ id: `c:${SID}`, requestId: broken.requestId, action: "deny" }, []));
  assert.deepEqual(rig.settled[rig.settled.length - 1], [broken.requestId, "board"]);
  // AskUserQuestion z tablicy: odpowiedzi w updatedInput (tak trafią do control_response).
  const question = { questions: [{ question: "Który?", options: [{ label: "A" }, { label: "B" }] }] };
  const ask = rig.hosted("AskUserQuestion", question);
  rig.bridge.respond({ id: `c:${SID}`, requestId: ask.requestId, action: "answer", answers: { "Który?": "B" } }, []);
  assert.deepEqual(JSON.parse(JSON.stringify(hostedReply(ask.seen.output, ask.seen.how!, { input: question, timeoutMs: HOSTED_TIMEOUT_MS }))),
    { response: { behavior: "allow", updatedInput: { ...question, answers: { "Który?": "B" } } }, stop: false, endClass: null });
  const open = rig.hosted("Bash", input);
  rig.bridge.close();
  assert.equal(open.seen.how, "closed");
  assert.deepEqual(hostedReply(open.seen.output, "closed", { input, timeoutMs: HOSTED_TIMEOUT_MS }), { response: { behavior: "deny",
    message: "Tablica agentów została zamknięta przed odpowiedzią. Zakończ pracę i opisz, na co czekasz.", interrupt: true },
    stop: true, endClass: "daemon-exit" });
  assert.deepEqual({ ...rig.intake.stats, hosted: stats.hosted }, stats, "decided, rejected, lastAt bez zmian — to nie hook");
  assert.equal(rig.intake.stats.hosted, 4);
});

test("D4 · hostedReply: mapowanie {} po how (D1-15) — nigdy zgoda bez jawnego allow z tablicy", () => {
  const input = { command: "npm test" };
  const ctx = { input, timeoutMs: 30 * MIN };
  const board = (decision: unknown) => hostedReply({ hookSpecificOutput: { hookEventName: "PermissionRequest", decision } }, "board", ctx);
  assert.deepEqual(board({ behavior: "allow" }).response, { behavior: "allow", updatedInput: input });
  assert.deepEqual(board({ behavior: "allow", updatedInput: { command: "npm test -- --x" } }).response, { behavior: "allow", updatedInput: { command: "npm test -- --x" } });
  assert.deepEqual(board({ behavior: "deny", message: "Dodaj krok 2" }).response, { behavior: "deny", message: "Dodaj krok 2" });
  assert.deepEqual(board({ behavior: "deny" }).response, { behavior: "deny", message: "Użytkownik odmówił na tablicy agentów." });
  for (const malformed of [{}, { hookSpecificOutput: {} }, { hookSpecificOutput: { decision: { behavior: "ALLOW" } } }]) {
    assert.equal(hostedReply(malformed, "board", ctx).response?.behavior, "deny", JSON.stringify(malformed));
  }
  assert.equal(hostedReply({}, "timeout", { input, timeoutMs: 45 * MIN }).response?.behavior, "deny");
  assert.match((hostedReply({}, "timeout", { input, timeoutMs: 45 * MIN }).response as { message: string }).message, /45 min/);
  for (const how of ["closed", "released"] as const) {
    const r = hostedReply({}, how, ctx);
    assert.deepEqual([r.response?.behavior, (r.response as { interrupt?: boolean }).interrupt, r.stop, r.endClass], ["deny", true, true, "daemon-exit"], how);
  }
  for (const how of ["gone", "terminal", "disconnect", "unattended"] as const) {
    assert.deepEqual(hostedReply({}, how, ctx), { response: null, stop: false, endClass: null }, how);
  }
});

// ── WP1-E3: callbacki rutyn (spec D2 §3.1, §10.2) ─────────────────────────────────────────────

/** Rejestrator `hooks.routines` (onHookPrompt / onHookSessionStart). */
function routineSpy() {
  const prompts: HookPrompt[] = [];
  const starts: HookSessionStart[] = [];
  return { prompts, starts, routines: { onHookPrompt: (p: HookPrompt) => { prompts.push(p); }, onHookSessionStart: (s: HookSessionStart) => { starts.push(s); } } };
}
const shimStart = (extra: Record<string, unknown> = {}) =>
  observe("SessionStart", { source: "startup", mc_agent: "claude", mc_pid: 4242, mc_env: { CLAUDE_CODE_ENTRYPOINT: "cli", TERM_PROGRAM: "iTerm.app" }, ...extra });

test("E3 · onPrompt dostaje surowy prompt tylko z /hook/observe (Claude): nie z observe-lite, nie dla mc_agent codex, nie bez napisu prompt; treść nie trafia do stanu", async (t) => {
  const spy = routineSpy();
  const { post, get } = await setup(t, { extra: { routines: spy.routines } });
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: "tajny prompt" }));
  await pollUntil(() => spy.prompts.length === 1);
  const [p] = spy.prompts;
  assert.deepEqual({ sid: p.sid, cwd: p.cwd, text: p.text }, { sid: SID, cwd: "/w", text: "tajny prompt" });
  assert.equal(typeof p.at, "number");
  await post("/hook/observe-lite", observe("UserPromptSubmit", { prompt: "z trasy lite" }));
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: "od codexa", mc_agent: "codex", mc_pid: 7 }));
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: 42 }));
  await post("/hook/observe", observe("UserPromptSubmit", { session_id: "zły sid", prompt: "zły sid" }));
  await post("/hook/observe", "{nie json");
  // Znacznik końca: po nim wiadomo, że wcześniejsze żądania już przeszły przez observe.
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: "znacznik", cwd: "\u0000zły" }));
  await pollUntil(() => spy.prompts.length === 2);
  assert.deepEqual(spy.prompts.map((x) => x.text), ["tajny prompt", "znacznik"]);
  assert.equal(spy.prompts[1].cwd, null, "cwd ze znakiem sterującym → null");
  assert.equal(spy.starts.length, 0);
  const dump = JSON.stringify(await get("/api/sessions"));
  assert.equal(dump.includes("tajny prompt") || dump.includes("znacznik"), false, "treść promptu nie trafia do stanu");
});

test("E3 · onSessionStart: entrypoint z mc_env.CLAUDE_CODE_ENTRYPOINT i surowe source tylko od shima (mc_agent + mc_pid/mc_tty); ciało jak z hooka http — nic", async (t) => {
  const spy = routineSpy();
  const { post } = await setup(t, { extra: { routines: spy.routines } });
  await post("/hook/observe", shimStart({ source: "resume" }));
  await pollUntil(() => spy.starts.length === 1);
  const [s] = spy.starts;
  assert.deepEqual({ ...s, at: 0 }, { at: 0, sid: SID, source: "resume", entrypoint: "cli", transcriptPath: "/t.jsonl" });
  assert.equal(typeof s.at, "number");
  await post("/hook/observe", observe("SessionStart", { source: "startup" }));                                   // hook http
  await post("/hook/observe", observe("SessionStart", { source: "startup", mc_agent: "claude" }));               // bez mc_pid/mc_tty
  await post("/hook/observe", shimStart({ mc_agent: "codex" }));                                                 // shim Codexa
  await post("/hook/observe-lite", shimStart());                                                                 // trasa lite
  await post("/hook/observe", observe("SessionStart", { mc_agent: "claude", mc_tty: "/dev/ttys001" }));          // znacznik tty, bez env
  await post("/hook/observe", shimStart({ mc_env: { CLAUDE_CODE_ENTRYPOINT: "x".repeat(65) }, source: 7 }));     // za długie, zły typ
  await post("/hook/observe", shimStart({ mc_pid: 1.5, mc_tty: "" }));                                           // niecałkowity pid, pusty tty
  await post("/hook/observe", shimStart({ mc_env: { CLAUDE_CODE_ENTRYPOINT: "sdk-cli" } }));                    // znacznik końca
  await pollUntil(() => spy.starts.length === 4);
  assert.deepEqual(spy.starts.slice(1).map((x) => [x.source, x.entrypoint]), [[null, null], [null, null], ["startup", "sdk-cli"]],
    "source bez domyślnego startup z normalizeHook; entrypoint tylko z mc_env");
  assert.equal(spy.prompts.length, 0);
});

test("E3 · wyjątek w callbacku rutyn nie psuje observe: odpowiedź {}, stan i liczniki jak zwykle", async (t) => {
  let calls = 0;
  const routines = {
    onHookPrompt: () => { calls++; throw new Error("rutyny"); },
    onHookSessionStart: () => { calls++; throw new Error("rutyny"); },
  };
  const { post, rec, get } = await setup(t, { extra: { routines } });
  for (const body of [shimStart(), observe("UserPromptSubmit", { prompt: "polecenie" })]) {
    const r = await post("/hook/observe", body);
    assert.equal(r.status, 200);
    assert.deepEqual(await r.json(), {});
  }
  await pollUntil(async () => (await rec())?.phase === "working");
  assert.equal(calls, 2);
  const health = await get("/api/health");
  assert.equal(health.hooks.observed, 2);
  assert.equal(health.hooks.rejected, 0);
  // Bez serwera (jego try/catch maskowałby wyciek): observe nie rzuca, a błąd reduktora nie gubi polecenia.
  const NO_TERM = { mcTerminalId: null, termSessionId: null, termProgram: null };
  const direct = new HookIntake(new ControlBridge(), new SessionStore(), Date.now,
    { onPrompt: routines.onHookPrompt, onSessionStart: routines.onHookSessionStart });
  t.after(() => direct.close());
  assert.doesNotThrow(() => direct.observe(JSON.stringify(shimStart()), NO_TERM, false));
  assert.doesNotThrow(() => direct.observe(JSON.stringify(observe("UserPromptSubmit", { prompt: "x" })), NO_TERM, false));
  assert.equal(calls, 4);
  const seen: string[] = [];
  const brokenStore = { dispatch: () => { throw new Error("reduktor"); }, onChange: () => () => undefined } as unknown as SessionStore;
  const broken = new HookIntake(new ControlBridge(), brokenStore, Date.now, { onPrompt: (p) => { seen.push(p.text); } });
  t.after(() => broken.close());
  assert.throws(() => broken.observe(JSON.stringify(observe("UserPromptSubmit", { prompt: "mimo błędu stanu" })), NO_TERM, false), /reduktor/);
  assert.deepEqual(seen, ["mimo błędu stanu"]);
});

test("E3 · hooks.routines czytane leniwie: usługa przypięta po starcie serwera dostaje zdarzenia; bez niej i przy null — nic", async (t) => {
  const spy = routineSpy();
  const h: DockServerHooks = hooks({ sessions: new SessionStore() });
  const server = await startDockServer(0, h, { viewerTimeoutMs: LEASE, peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const post = (body: unknown) => fetch(`http://127.0.0.1:${server.port}/hook/observe`, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
  assert.equal((await post(observe("UserPromptSubmit", { prompt: "przed usługą" }))).status, 200);
  h.routines = null;
  assert.equal((await post(observe("UserPromptSubmit", { prompt: "przy null" }))).status, 200);
  h.routines = spy.routines;
  await post(shimStart());
  await post(observe("UserPromptSubmit", { prompt: "po przypięciu" }));
  await pollUntil(() => spy.prompts.length === 1 && spy.starts.length === 1);
  assert.deepEqual(spy.prompts.map((p) => p.text), ["po przypięciu"]);
});

test("E3 · łańcuch /hook/observe → RoutineGate: SessionStart z shima (cli) + UserPromptSubmit z hooka http → do historii; sdk-cli → non-interactive", async (t) => {
  const admitted: RecordInput[] = [];
  const gate = new RoutineGate({ enabled: () => true, admit: (i) => { admitted.push(i); } });
  t.after(() => gate.close());
  const { post } = await setup(t, { extra: { routines: { onHookPrompt: (p) => gate.onPrompt(p), onHookSessionStart: (s) => gate.onSessionStart(s) } } });
  await post("/hook/observe", shimStart());
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: "Zrób przegląd otwartych zgłoszeń w Acme" }));
  await pollUntil(() => admitted.length === 1);
  assert.deepEqual({ ...admitted[0], at: 0 }, { src: "hook", sid: SID, cwd: "/w", text: "Zrób przegląd otwartych zgłoszeń w Acme", at: 0 });
  const AUTO = "fedcba98-7654-4321-8fed-cba987654321";
  await post("/hook/observe", shimStart({ session_id: AUTO, mc_env: { CLAUDE_CODE_ENTRYPOINT: "sdk-cli" } }));
  await post("/hook/observe", observe("UserPromptSubmit", { session_id: AUTO, prompt: "ten sam prompt automatu o 06:00" }));
  await pollUntil(() => gate.stats().skipped["non-interactive"] === 1);
  assert.equal(admitted.length, 1);
  assert.equal(gate.stats().pending, 0);
});

test("E3 · prawdziwy shim Node przez launcher (/bin/sh dock-hook.sh --observe --agent claude): SessionStart od shima; entrypoint z env CLAUDE_CODE_ENTRYPOINT, bez niego null", async (t) => {
  const spy = routineSpy();
  const { server, get } = await setup(t, { extra: { routines: spy.routines } });
  const { launcher } = await writeShim(t);
  const args = [launcher, "--observe", "--agent", "claude", "--port", String(server.port)];
  // Polecenie z settings.json: `MC_DOCK=2 /bin/sh <dir>/dock-hook.sh --observe …` (launcher zawsze exit 0, cisza na stdout/stderr).
  await runHook("/bin/sh", args, { session_id: SID, hook_event_name: "SessionStart", source: "clear", cwd: "/w", transcript_path: "/t.jsonl" },
    { PATH: process.env.PATH, MC_DOCK: "2", TERM_PROGRAM: "Apple_Terminal" });
  await pollUntil(() => spy.starts.length === 1);
  assert.deepEqual({ ...spy.starts[0], at: 0 }, { at: 0, sid: SID, source: "clear", entrypoint: null, transcriptPath: "/t.jsonl" });
  const SID2 = "bbbbbbbb-0000-4000-8000-000000000002";
  await runHook("/bin/sh", args, { session_id: SID2, hook_event_name: "SessionStart", source: "startup", cwd: "/w", transcript_path: "/t2.jsonl" },
    { PATH: process.env.PATH, MC_DOCK: "2", TERM_PROGRAM: "Apple_Terminal", CLAUDE_CODE_ENTRYPOINT: "cli", NODE_OPTIONS: "--require=/nie/ma.js" });
  await pollUntil(() => spy.starts.length === 2);
  assert.deepEqual({ ...spy.starts[1], at: 0 }, { at: 0, sid: SID2, source: "startup", entrypoint: "cli", transcriptPath: "/t2.jsonl" },
    "shim Node przekazuje CLAUDE_CODE_ENTRYPOINT (K0-15, O-12); launcher czyści NODE_OPTIONS (K0-01)");
  assert.equal((await get("/api/health")).hooks.shim.observed, 2);
});

// ── WP1-C8 · liczniki kanałów w /api/health (spec D5 v2 §9.3, D5-20; K0-15) ─────────────────

test("C8 · liczniki: ciało od shima (mc_agent + mc_pid/mc_tty) → hooks.shim, hook http i trasa lite → hooks.http; reszta pól /api/health bez zmian", async (t) => {
  const { post, get } = await setup(t);
  const before = await get("/api/health");
  assert.deepEqual(before.hooks.shim, { observed: 0, lastAt: null });
  assert.deepEqual(before.hooks.http, { observed: 0, lastAt: null, unknownSids: 0 });
  for (const k of ["observed", "decided", "lastAt", "rejected", "passthrough", "hosted"]) assert.ok(k in before.hooks, `hooks.${k} zostaje`);
  await post("/hook/observe", shimStart());                                                                  // shim
  await post("/hook/observe", observe("SessionStart", { mc_agent: "claude", mc_tty: "/dev/ttys004" }));      // shim (tty)
  await post("/hook/observe", observe("UserPromptSubmit", { prompt: "x" }));                                // http
  await post("/hook/observe", observe("Stop", { mc_agent: "claude" }));                                     // bez mc_pid/mc_tty → http
  await post("/hook/observe-lite", shimStart());                                                             // lite: zawsze http
  await post("/hook/observe", observe("CośNowego"));                                                         // odrzucone — poza kanałami
  await pollUntil(async () => (await get("/api/health")).hooks.observed === 5);
  const h = (await get("/api/health")).hooks;
  assert.equal(h.shim.observed, 2);
  assert.equal(h.http.observed, 3);
  assert.equal(h.rejected, 1);
  assert.equal(typeof h.shim.lastAt, "number");
  assert.equal(typeof h.http.lastAt, "number");
  assert.equal(h.http.unknownSids, 0, "sesja zaczęła się od SessionStart z shima — http jej nie odkrywa");
});

test("C8 · unknownSids: pierwsza sesja przez http bez shima +1 (raz na sesję); sesja znana stanowi albo widziana z shima — nie", async (t) => {
  const { post, get } = await setup(t);
  const A = "aaaaaaaa-0000-4000-8000-000000000001";
  const B = "bbbbbbbb-0000-4000-8000-000000000002";
  await post("/hook/observe", observe("UserPromptSubmit", { session_id: A, prompt: "x" }));
  await post("/hook/observe", observe("Stop", { session_id: A }));
  await post("/hook/observe-lite", observe("PostToolUse", { session_id: B, tool_name: "Bash" }));
  await post("/hook/observe", shimStart({ session_id: "cccccccc-0000-4000-8000-000000000003" }));
  await post("/hook/observe", observe("UserPromptSubmit", { session_id: "cccccccc-0000-4000-8000-000000000003", prompt: "y" }));
  await pollUntil(async () => (await get("/api/health")).hooks.observed === 5);
  const h = (await get("/api/health")).hooks;
  assert.deepEqual([h.shim.observed, h.http.observed, h.http.unknownSids], [1, 4, 2], "A i B nowe przez http, C zaczęła się od shima");
});

test("C8 · unknownSids: sesja odtworzona z state.json (restart demona) nie jest nieznana", async (t) => {
  const { mkdtemp, rm, writeFile } = await import("node:fs/promises");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const { snapshotForStorage } = await import("../state");
  const { normalizeHook } = await import("../hooks-ingest");
  const dir = await mkdtemp(join(tmpdir(), "mc-c8-health-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  // Stan sprzed restartu: sesja SID znana z poprzedniego życia demona.
  const old = new SessionStore();
  const ev = normalizeHook(observe("SessionStart", { source: "startup" }), { receivedAt: Date.now(), agent: "claude",
    terminal: { mcTerminalId: null, termSessionId: null, termProgram: null } });
  assert.ok(ev);
  old.dispatch(ev);
  const file = join(dir, "state.json");
  await writeFile(file, snapshotForStorage(old.state));
  const sessions = new SessionStore({ persistPath: file });
  await sessions.load();
  t.after(() => sessions.close());
  assert.ok(sessions.state.sessions[SID], "sesja odtworzona");
  const server = await startDockServer(0, hooks({ sessions }), { viewerTimeoutMs: LEASE, peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const r = await fetch(`${base}/hook/observe`, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(observe("UserPromptSubmit", { prompt: "x" })) });
  assert.equal(r.status, 200);
  let h: any = null;
  await pollUntil(async () => { h = (await (await fetch(`${base}/api/health`)).json()).hooks; return h.http.observed === 1; });
  assert.equal(h.http.unknownSids, 0, "znana ze state.json");
  assert.equal(h.shim.observed, 0);
});

test("C8 · HookIntake bez SessionStore: http bez shima liczy unknownSids; zbiór sesji ograniczony do SEEN_SIDS_MAX", async (t) => {
  const { SEEN_SIDS_MAX } = await import("./hook-intake");
  const NO_TERM = { mcTerminalId: null, termSessionId: null, termProgram: null };
  const intake = new HookIntake(new ControlBridge(), null, () => 1000);
  t.after(() => intake.close());
  const sid = (i: number) => `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
  for (let i = 0; i <= SEEN_SIDS_MAX; i++) intake.observe(JSON.stringify(observe("UserPromptSubmit", { session_id: sid(i), prompt: "p" })), NO_TERM, false);
  assert.equal(intake.stats.http.unknownSids, SEEN_SIDS_MAX + 1);
  assert.deepEqual(intake.stats.http.lastAt, 1000);
  // Najstarsza wypadła ze zbioru: wraca jako nieznana; najnowsza — nie.
  intake.observe(JSON.stringify(observe("Stop", { session_id: sid(0) })), NO_TERM, false);
  intake.observe(JSON.stringify(observe("Stop", { session_id: sid(SEEN_SIDS_MAX) })), NO_TERM, false);
  assert.equal(intake.stats.http.unknownSids, SEEN_SIDS_MAX + 2);
  assert.equal(intake.stats.shim.observed, 0);
});
