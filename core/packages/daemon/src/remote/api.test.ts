/** WP-REMOTE (plan §8.2, stanowisko H2): rodzaje koperty telefonu na prawdziwej furtce i prawdziwym serwerze tablicy
 *  (`DockServerHandle.local` — mostek decyzji, hooki /hook/decide), z atrapą reszty rdzenia (InputService, Esc).
 *  Każdy rodzaj i każdy kod błędu z tabeli §8.2: answer, permission, prompt, queue.cancel, interrupt, state.get
 *  (także długie odpytywanie przez HTTP), agent.get. Dane zmyślone i neutralne. */
import test from "node:test";
import assert from "node:assert/strict";
import { closeFlags, visibleRow } from "./slim";
import { request } from "node:http";
import { startDockServer, type DockAgent, type DockServerHandle, type DockServerHooks } from "../core/dock-server";
import { PeerGuard, type PeerInfo } from "../core/peer-guard";
import { SessionStore } from "../session-store";
import type { RemoteCoreApi } from "../dock-core";
import type { InputReason, InputResult, InputStatus } from "../input-service";
import { installRemoteApi } from "./api";
import { installPush } from "./push-planner";
import type { PeopleAsk } from "./people";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { RemoteAuthority } from "./authority";
import { RemoteGate } from "./gate";
import { envelope, enrollProof, freePort, makeDeviceKeys, makeState, TEST_PASSWORD } from "./testing/fixtures";

interface Res { status: number; json: any }
function call(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        let json: any = null;
        try { json = JSON.parse(Buffer.concat(parts).toString("utf8")); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, json });
      });
    });
    r.on("error", reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function until(check: () => boolean | Promise<boolean>, ms = 3000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}

const SID = "abcdef12-3456-4890-abcd-ef1234567890";
const SID2 = "fedcba98-3456-4890-abcd-ef1234567890";
const IDLE = "c:11112222-3333-4444-8555-666677778888";
const Q1 = { question: "Which variant?", header: "Variant", options: [{ label: "A", description: "Fast" }, { label: "B" }, { label: "C" }] };

function idleRow(): DockAgent {
  return { id: IDLE, sessionId: IDLE.slice(2), name: "Deck", glyphSvg: "", group: "working", kind: "interactive", detail: { kind: "doing", text: "Exporting" },
    meta: "", certainty: null, ageMs: 1000, elapsedMs: 5000, inPlugin: false, active: false, workflows: [], where: "Terminal · ttys004", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, lastActive: Date.now() } as DockAgent;
}

interface Rig {
  server: DockServerHandle;
  rows: DockAgent[];
  fake: { ready: Map<string, InputReason | null>; sent: { id: string; text: string; mode: string }[]; interrupt: Map<string, string | null>; peers: PeerInfo[];
    audit: any[]; tidied: Set<string>; pending: Map<string, string[]>; closeCalls: { ids: string[]; confirm: boolean; partial: boolean }[]; noProcess: Set<string> };
  decide(body: unknown): Promise<any>;
  hookBody(input: Record<string, unknown>, tool: string, sid?: string): Record<string, unknown>;
  env(kind: string, body?: unknown): Promise<Res>;
  dev: string;
  port: number;
  gate: RemoteGate;
  people: PeopleAsk[];
  authority: RemoteAuthority;
  state: ReturnType<typeof makeState>;
  login(): Promise<(kind: string, body?: unknown) => Promise<Res>>;
  raw(over: Record<string, unknown>, kind: string, body: unknown): Promise<Res>;
}

async function rig(t: { after(fn: () => unknown): void }, people: PeopleAsk[] = []): Promise<Rig> {
  const rows: DockAgent[] = [idleRow()];
  const hooks: DockServerHooks = { listAgents: () => rows.map((r) => ({ ...r })), focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore() };
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const local = server.local!;
  local.viewerLease("test-viewer-0000000001", true); // decyzja czeka na tablicę (bez okna w terminalu)
  const fake: Rig["fake"] = { ready: new Map(), sent: [], interrupt: new Map(), peers: [], audit: [], tidied: new Set(), pending: new Map(), closeCalls: [], noProcess: new Set() };
  let closeSeq = 0;
  const core: RemoteCoreApi = {
    agents: () => local.agents(), widget: (p, b, peer) => { fake.peers.push(peer); return local.widget(p, b, peer); },
    viewerLease: (v, r) => local.viewerLease(v, r),
    inputStatus: (id): InputStatus | null => {
      if (!local.agents().agents.some((a) => a.id === id)) return null;
      const reason = fake.ready.has(id) ? fake.ready.get(id)! : "not-idle";
      return { ok: true, id, sid: id.slice(2), agent: "claude", phase: null, phaseSrc: null, ready: reason === null, reason, target: "obsidian", rev: null, screen: "verified" };
    },
    send: async (req, peer) => { fake.sent.push(req); fake.peers.push(peer); return { outcome: "sent", requestId: `rq-${fake.sent.length}` } as InputResult; },
    interrupt: async (id) => {
      const e = fake.interrupt.get(id);
      if (!e) return { ok: true, key: "esc" };
      return { ok: false, status: e === "host-error" ? 502 : e === "unknown-agent" ? 404 : 409, error: e };
    },
    ownerIdleMs: () => null,
    onSessionChange: () => () => undefined,
    // Etap I: atrapa `focus.close` / księgi `tidy` — nic nie sygnalizuje procesów, tylko zapisuje wywołania.
    closeInfo: () => ({ tidied: new Set(fake.tidied), closing: new Set([...fake.pending.values()].flat()) }),
    close: async (ids, opts) => {
      fake.closeCalls.push({ ids: [...ids], confirm: opts.confirm === true, partial: opts.partial === true });
      const live = local.agents().agents;
      const ok = ids.filter((id) => !fake.noProcess.has(id) && (opts.confirm || live.find((a) => a.id === id)?.group !== "working"));
      if (!opts.partial && ok.length !== ids.length) return { ok: false, status: 404, error: "no-process" };
      if (!ok.length) return { ok: true, closing: null, skipped: [] };
      const closeId = `0000000${++closeSeq}-aaaa-4bbb-8ccc-dddddddddddd`;
      fake.pending.set(closeId, ok);
      return { ok: true, closing: { closeId, ids: ok, at: Date.now() + 5000 }, skipped: [] };
    },
    undoClose: (id) => fake.pending.delete(id),
    dismiss: async (id) => { fake.tidied.add(id); return { ok: true }; },
    undismiss: (id) => fake.tidied.delete(id),
  };
  const port = await freePort();
  const origin = `http://localhost:${port}`;
  const authority = new RemoteAuthority();
  const gate = new RemoteGate({ authority, port, failDelayMs: 0 });
  const audit: any[] = fake.audit;
  const api = installRemoteApi({ gate, authority, core: () => core, people: () => people, feedTickMs: 20, audit: { write: (rec: unknown) => audit.push(rec) } as never });
  t.after(async () => { api.close(); await gate.close(); });
  const mac = await makeDeviceKeys();
  authority.hello(Buffer.alloc(32, 9));
  const state = makeState({ origin, macEcdh: mac.ecdhPub });
  authority.setState(state);
  await gate.settled();
  const keys = await makeDeviceKeys();
  const hello = await call(port, "GET", "/r/api/hello");
  const login = await call(port, "POST", "/r/api/login/password", { Origin: origin, "Content-Type": "application/json" },
    JSON.stringify({ nonce: hello.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, hello.json.nonce),
      device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } }));
  assert.equal(login.status, 200);
  const dev = login.json.device.id as string;
  let seq = 0;
  const env = async (kind: string, body: unknown = {}) => call(port, "POST", "/r/api/call", { Origin: origin, "Content-Type": "application/json" },
    JSON.stringify(await envelope(keys, { dev, sess: login.json.session.token, seq: ++seq, ts: Date.now(), kind, body })));
  const decide = (body: unknown) => fetch(`http://127.0.0.1:${server.port}/hook/decide`, { method: "POST",
    headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) }).then((r) => r.json() as Promise<any>);
  const hookBody = (tool_input: Record<string, unknown>, tool_name: string, sid = SID) => ({ session_id: sid, hook_event_name: "PermissionRequest",
    cwd: "/work/Docs", permission_mode: "default", tool_name, tool_input, transcript_path: "/t.jsonl", tool_use_id: `toolu_${Math.random().toString(36).slice(2, 10)}` });
  return { server, rows, fake, decide, hookBody, env, dev, port, gate, people, authority, state,
    raw: async (over: Record<string, unknown>, kind: string, body: unknown) => call(port, "POST", "/r/api/call", { Origin: origin, "Content-Type": "application/json" },
      JSON.stringify(await envelope(keys, { dev, sess: login.json.session.token, seq: ++seq, ts: Date.now(), kind, body, ...over }))),
    login: async () => {
    const k2 = await makeDeviceKeys();
    const h2 = await call(port, "GET", "/r/api/hello");
    const l2 = await call(port, "POST", "/r/api/login/password", { Origin: origin, "Content-Type": "application/json" },
      JSON.stringify({ nonce: h2.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(k2, h2.json.nonce),
        device: { name: "Second Phone", kind: "iphone", signPub: k2.signPub, ecdhPub: k2.ecdhPub } }));
    let q = 0;
    return async (kind: string, body: unknown = {}) => call(port, "POST", "/r/api/call", { Origin: origin, "Content-Type": "application/json" },
      JSON.stringify(await envelope(k2, { dev: l2.json.device.id, sess: l2.json.session.token, seq: ++q, ts: Date.now(), kind, body })));
  } };
}

const err = (r: Res) => [r.status, r.json?.error];

test("state.get i agent.get: pytanie w needs z requestId; since=rev → unchanged; agent.get niesie wszystkie części pytania", async (t) => {
  const r = await rig(t);
  const done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  const s = await r.env("state.get", {});
  assert.equal(s.status, 200);
  const st = s.json.body.state;
  assert.deepEqual(st.agents.map((a: any) => [a.name, a.group, a.ask]), [["Docs", "needs", "question"], ["Deck", "working", null]]);
  assert.equal(st.mac.name, "Studio Mac");
  const u = await r.env("state.get", { since: st.rev, waitMs: 100 });
  assert.deepEqual(u.json.body, { unchanged: true, rev: st.rev });
  const d = await r.env("agent.get", { id: `c:${SID}` });
  assert.equal(d.json.body.agent.question.parts[0].text, "Which variant?");
  assert.equal(d.json.body.agent.question.requestId, st.agents[0].requestId);
  assert.deepEqual(err(await r.env("agent.get", { id: `c:${SID2}` })), [404, "unknown"]);
  assert.deepEqual(err(await r.env("state.get", { waitMs: 99_999 })), [400, "bad-request"]);
  await r.env("answer", { id: `c:${SID}`, requestId: st.agents[0].requestId, option: 0 });
  await done;
});

test("state.get długie odpytywanie przez furtkę: nowe pytanie kończy czekanie od razu", async (t) => {
  const r = await rig(t);
  const s0 = (await r.env("state.get", {})).json.body.state;
  const t0 = Date.now();
  const waiting = r.env("state.get", { since: s0.rev, waitMs: 20_000 });
  await sleep(60);
  const done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  const w = await waiting;
  assert.ok(Date.now() - t0 < 3000, "odpowiedź przed końcem czekania");
  assert.notEqual(w.json.body.state.rev, s0.rev);
  assert.equal(w.json.body.state.counts.needs, 1);
  const q = w.json.body.state.agents[0];
  await r.env("answer", { id: q.id, requestId: q.requestId, option: 2 });
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "C" });
});

test("answer: option, option[], text, answers[]; changed, not-waiting, plan-in-terminal, not-a-question, multi-part, bad-option, not-multi, bad-answer, bad-request", async (t) => {
  const r = await rig(t);
  const reqId = async () => (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${SID}`)?.requestId as string;
  // option
  let done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  let id = await reqId();
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: "00000000-0000-4000-8000-000000000000", option: 1 })), [409, "changed"]);
  assert.equal(r.server.hasPending(SID), true, "nic nie wysłano");
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, option: 1 })), [400, "bad-request"], "requestId obowiązkowy");
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, option: 1, text: "x" })), [400, "bad-request"]);
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, option: 7 })), [400, "bad-option"]);
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, option: [0, 1] })), [400, "not-multi"]);
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, answers: [{}] })), [400, "bad-answer"]);
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, text: "   " })), [400, "bad-answer"]);
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID2}`, requestId: id, option: 1 })), [404, "unknown"]);
  const ok = await r.env("answer", { id: `c:${SID}`, requestId: id, option: 1 });
  assert.deepEqual([ok.status, ok.json.body], [200, { via: "decision" }]);
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "B" });
  assert.equal(r.fake.peers.at(-1)?.remote?.device, r.dev, "syntetyczny peer z id urządzenia");
  // option[] przy multiSelect
  done = r.decide(r.hookBody({ questions: [{ ...Q1, multiSelect: true }] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  assert.equal((await r.env("answer", { id: `c:${SID}`, requestId: await reqId(), option: [2, 0] })).status, 200);
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "A, C" });
  // text (dyktowanie)
  done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  assert.equal((await r.env("answer", { id: `c:${SID}`, requestId: await reqId(), text: " the second one " })).status, 200);
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "the second one" });
  // wieloczęściowe: option → multi-part, answers[] → OK
  done = r.decide(r.hookBody({ questions: [Q1, { question: "Ship?", options: [{ label: "Yes" }, { label: "No" }] }] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  id = await reqId();
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, option: 0 })), [409, "multi-part"]);
  assert.equal((await r.env("answer", { id: `c:${SID}`, requestId: id, answers: [2, "No"] })).status, 200);
  assert.deepEqual((await done).hookSpecificOutput.decision.updatedInput.answers, { "Which variant?": "C", "Ship?": "No" });
  // not-waiting: agent bez decyzji
  assert.deepEqual(err(await r.env("answer", { id: IDLE, requestId: id, option: 0 })), [409, "not-waiting"]);
  // plan-in-terminal
  done = r.decide(r.hookBody({ plan: "1. Do it" }, "ExitPlanMode"));
  await until(() => r.server.hasPending(SID));
  id = await reqId();
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID}`, requestId: id, option: 0 })), [409, "plan-in-terminal"]);
  assert.deepEqual(err(await r.env("permission", { id: `c:${SID}`, requestId: id, allow: true })), [409, "plan-in-terminal"]);
  // not-a-question: zgoda, odpowiedź z jej requestId
  done.catch(() => undefined);
  const p = r.decide(r.hookBody({ command: "ls" }, "Bash", SID2));
  await until(() => r.server.hasPending(SID2));
  const pid = (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${SID2}`).requestId;
  assert.deepEqual(err(await r.env("answer", { id: `c:${SID2}`, requestId: pid, option: 0 })), [409, "not-a-question"]);
  await r.env("permission", { id: `c:${SID2}`, requestId: pid, allow: false });
  await p;
});

test("permission: allow i deny dochodzą do hooka; changed; not-waiting; truncated tylko przy allow", async (t) => {
  const r = await rig(t);
  const rid = async (sid: string) => (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${sid}`)?.requestId as string;
  let done = r.decide(r.hookBody({ command: "npm run build", description: "Rebuild" }, "Bash"));
  await until(() => r.server.hasPending(SID));
  assert.deepEqual(err(await r.env("permission", { id: `c:${SID}`, requestId: "00000000-0000-4000-8000-000000000000", allow: true })), [409, "changed"]);
  assert.deepEqual(err(await r.env("permission", { id: `c:${SID}`, requestId: await rid(SID) })), [400, "bad-request"]);
  const a = await r.env("permission", { id: `c:${SID}`, requestId: await rid(SID), allow: true });
  assert.deepEqual([a.status, a.json.body], [200, { via: "decision", allow: true }]);
  assert.equal((await done).hookSpecificOutput.decision.behavior, "allow");
  done = r.decide(r.hookBody({ command: "rm -rf build" }, "Bash"));
  await until(() => r.server.hasPending(SID));
  assert.equal((await r.env("permission", { id: `c:${SID}`, requestId: await rid(SID), allow: false })).status, 200);
  assert.equal((await done).hookSpecificOutput.decision.behavior, "deny");
  assert.deepEqual(err(await r.env("permission", { id: IDLE, requestId: "00000000-0000-4000-8000-000000000000", allow: false })), [409, "not-waiting"]);
  // Polecenie dłuższe niż 8000 znaków: Allow zablokowane (409 truncated), Deny działa.
  done = r.decide(r.hookBody({ command: `echo ${"x".repeat(9000)}` }, "Bash"));
  await until(() => r.server.hasPending(SID));
  const id = await rid(SID);
  assert.deepEqual(err(await r.env("permission", { id: `c:${SID}`, requestId: id, allow: true })), [409, "truncated"]);
  assert.equal(r.server.hasPending(SID), true);
  const detail = (await r.env("agent.get", { id: `c:${SID}` })).json.body.agent;
  assert.equal(detail.permission.truncated, true);
  assert.equal((await r.env("permission", { id: `c:${SID}`, requestId: id, allow: false })).status, 200);
  assert.equal((await done).hookSpecificOutput.decision.behavior, "deny");
});

test("Allow i odpowiedź z telefonu przez prawdziwą trasę stawiają znacznik obcej tury; Deny i odmowa trasy nie", async (t) => {
  const { AGENT_TURNS, agentVerdict } = await import("../core/agent-verdict");
  const r = await rig(t);
  const rid = async (sid: string) => (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${sid}`)?.requestId as string;
  const fresh = (n: number) => `a1a1a1a${n}-3456-4890-abcd-ef1234567890`;
  const verdict = (sid: string) => agentVerdict({ route: "change", peer: { pid: 1, kind: "agent", agent: "claude" }, ownCommand: true, serviceSpawned: false,
    sid, sids: [sid], agent: "claude", agentUnknown: false, tty: false, terminalApp: false, foreignTurn: AGENT_TURNS.isForeign(sid), switchOn: true });
  const clear = (sid: string) => { const at = Date.now() + 3_600_000; AGENT_TURNS.vouch(sid, at); AGENT_TURNS.onPrompt(sid, at); };
  // Allow z telefonu na prośbę o zgodę.
  const allowed = fresh(1);
  t.after(() => clear(allowed));
  let done = r.decide(r.hookBody({ command: "npm test" }, "Bash", allowed));
  await until(() => r.server.hasPending(allowed));
  assert.equal(AGENT_TURNS.isForeign(allowed), false);
  assert.equal((await r.env("permission", { id: `c:${allowed}`, requestId: await rid(allowed), allow: true })).status, 200);
  await done;
  assert.equal(AGENT_TURNS.isForeign(allowed), true, "Allow z telefonu");
  assert.equal(verdict(allowed), "foreign-turn");
  // Deny z telefonu niczego nie otwiera.
  const denied = fresh(2);
  done = r.decide(r.hookBody({ command: "rm -rf build" }, "Bash", denied));
  await until(() => r.server.hasPending(denied));
  assert.equal((await r.env("permission", { id: `c:${denied}`, requestId: await rid(denied), allow: false })).status, 200);
  await done;
  assert.equal(AGENT_TURNS.isForeign(denied), false, "Deny");
  // Odpowiedź z telefonu na pytanie.
  const answered = fresh(3);
  t.after(() => clear(answered));
  done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion", answered));
  await until(() => r.server.hasPending(answered));
  const wrong = await r.env("answer", { id: `c:${answered}`, requestId: "00000000-0000-4000-8000-000000000000", option: 1 });
  assert.equal(wrong.status, 409);
  assert.equal(AGENT_TURNS.isForeign(answered), false, "odpowiedź na inne pytanie: bez znacznika");
  assert.equal((await r.env("answer", { id: `c:${answered}`, requestId: await rid(answered), option: 1 })).status, 200);
  await done;
  assert.equal(AGENT_TURNS.isForeign(answered), true, "odpowiedź z telefonu");
  assert.equal(verdict(answered), "foreign-turn");
});

test("prompt i queue.cancel przez kopertę: sent, queued, cancel, already-sent, pending-question, bad-text, unknown", async (t) => {
  const r = await rig(t);
  r.fake.ready.set(IDLE, null);
  const s = await r.env("prompt", { id: IDLE, text: "check the build", clientId: "c-000000000001" });
  assert.deepEqual([s.status, s.json.body.result], [200, "sent"]);
  assert.deepEqual(r.fake.sent[0], { id: IDLE, text: "check the build", mode: "line" });
  assert.equal(r.fake.peers.at(-1)?.remote?.device, r.dev);
  r.fake.ready.set(IDLE, "not-idle");
  const q = await r.env("prompt", { id: IDLE, text: "then the tests", clientId: "c-000000000002" });
  assert.deepEqual([q.status, q.json.body.result, q.json.body.position, q.json.body.waitingFor], [200, "queued", 1, "not-idle"]);
  const st = (await r.env("state.get", {})).json.body.state;
  assert.equal(st.agents.find((a: any) => a.id === IDLE).queued, 1);
  assert.deepEqual(st.queue.map((x: any) => [x.state, x.mine, x.preview]), [["sent", true, "check the build"], ["queued", true, "then the tests"]]);
  assert.deepEqual([(await r.env("queue.cancel", { queueId: q.json.body.queueId })).json.body], [{ canceled: true }]);
  assert.deepEqual(err(await r.env("queue.cancel", { queueId: q.json.body.queueId })), [404, "unknown"]);
  const sentId = st.queue[0].id;
  assert.deepEqual(err(await r.env("queue.cancel", { queueId: sentId })), [409, "already-sent"]);
  assert.deepEqual(err(await r.env("prompt", { id: IDLE, text: "", clientId: "c-000000000003" })), [400, "bad-text"]);
  assert.deepEqual(err(await r.env("prompt", { id: `c:${SID2}`, text: "x", clientId: "c-000000000004" })), [404, "unknown"]);
  r.fake.ready.set(IDLE, "unsupported");
  const cr = await r.env("prompt", { id: IDLE, text: "x", clientId: "c-000000000005" });
  assert.deepEqual([cr.status, cr.json.error, cr.json.reason], [409, "cant-reach", "unsupported"]);
  const done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  assert.deepEqual(err(await r.env("prompt", { id: `c:${SID}`, text: "x", clientId: "c-000000000006" })), [409, "pending-question"]);
  const rid = (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${SID}`).requestId;
  await r.env("answer", { id: `c:${SID}`, requestId: rid, option: 0 });
  await done;
});

test("interrupt: Esc; 404 unknown, 409 not-working, 409 no-terminal, 409 busy, 502 host-error", async (t) => {
  const r = await rig(t);
  const ok = await r.env("interrupt", { id: IDLE });
  assert.deepEqual([ok.status, ok.json.body], [200, { key: "esc" }]);
  for (const [e, status, code] of [["unknown-agent", 404, "unknown"], ["not-working", 409, "not-working"], ["no-terminal", 409, "no-terminal"],
    ["busy", 409, "busy"], ["host-error", 502, "host-error"]] as const) {
    r.fake.interrupt.set(IDLE, e);
    assert.deepEqual(err(await r.env("interrupt", { id: IDLE })), [status, code], e);
  }
  assert.deepEqual(err(await r.env("interrupt", { id: `c:${SID2}` })), [404, "unknown"]);
});

test("wyłączenie dostępu kończy długie odpytanie i kasuje kolejkę; odwołanie urządzenia → 403 w toku", async (t) => {
  const r = await rig(t);
  r.fake.ready.set(IDLE, "not-idle");
  await r.env("prompt", { id: IDLE, text: "later", clientId: "c-000000000010" });
  const s0 = (await r.env("state.get", {})).json.body.state;
  assert.equal(s0.queue.length, 1);
  const waiting = r.env("state.get", { since: s0.rev, waitMs: 20_000 }).catch(() => ({ status: 0, json: null }));
  await sleep(50);
  // Odwołanie urządzenia przez nowy stan z aplikacji: odpytanie kończy się 403, wpisy znikają.
  r.authority.setState({ ...r.state, rev: 2, devices: (r.authority.state?.devices ?? []).map((d) => ({ ...d, revokedAt: 1 })) });
  const w = await waiting;
  assert.deepEqual([w.status, w.json?.error], [403, "device-revoked"]);
});

// ── Etap I: Hide, Close, „Close all done”, Undo ──

const D1 = "c:aaaa1111-2222-4333-8444-555566667777";
const D2 = "c:bbbb1111-2222-4333-8444-555566667777";
const D3 = "c:cccc1111-2222-4333-8444-555566667777";
const CX = "p:1:4242";
function doneRow(id: string, name: string, extra: Partial<DockAgent> = {}): DockAgent {
  return { ...idleRow(), id, sessionId: id.startsWith("c:") ? id.slice(2) : null, name, group: "done", detail: { kind: "done", text: "Finished" },
    elapsedMs: null, ...extra } as DockAgent;
}

test("etap I: state.get niesie canClose / canHide / tidied; schowany poza licznikami grup", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"), doneRow(D2, "Beta", { followed: true } as Partial<DockAgent>),
    doneRow(CX, "Cx", { provider: "codex", sessionId: "cx-sess-0001" } as Partial<DockAgent>));
  r.fake.tidied.add(D1);
  const st = (await r.env("state.get", {})).json.body.state;
  const by = (id: string) => st.agents.find((a: any) => a.id === id);
  assert.deepEqual([by(D1).canClose, by(D1).canHide, by(D1).tidied], [true, false, true]);
  assert.deepEqual([by(D2).canClose, by(D2).canHide], [true, false]);
  assert.deepEqual([by(CX).canClose, by(CX).canHide], [false, true]);
  assert.deepEqual([by(IDLE).canClose, by(IDLE).canHide], [true, false]);
  assert.equal(st.counts.done, 2);
});

test("etap I: close — done bez pytania; pracujący i czekający bez confirm → 409 needs-confirm; Codex → unsupported", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"), doneRow(CX, "Cx", { provider: "codex", sessionId: "cx-sess-0001" } as Partial<DockAgent>));
  const ok = await r.env("close", { id: D1 });
  assert.equal(ok.status, 200);
  assert.deepEqual(ok.json.body.ids, [D1]);
  assert.ok(typeof ok.json.body.closeId === "string" && ok.json.body.at > Date.now());
  assert.deepEqual(err(await r.env("close", { id: D1 })), [409, "already-closing"]);
  assert.deepEqual(err(await r.env("close", { id: IDLE })), [409, "needs-confirm"]);
  assert.equal(r.fake.closeCalls.length, 1, "pracujący bez confirm nie dociera do focus.close");
  const w = await r.env("close", { id: IDLE, confirm: true });
  assert.equal(w.status, 200);
  assert.equal(r.fake.closeCalls.at(-1)!.confirm, true);
  assert.deepEqual(err(await r.env("close", { id: CX })), [409, "unsupported"]);
  assert.deepEqual(err(await r.env("close", { id: D2 })), [404, "unknown"]);
  assert.deepEqual(err(await r.env("close", { id: "nope" })), [400, "bad-request"]);
  assert.deepEqual(err(await r.env("close", { id: D1, confirm: "yes" })), [400, "bad-request"]);
  // Pytanie (needs) też wymaga potwierdzenia.
  const done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  assert.deepEqual(err(await r.env("close", { id: `c:${SID}` })), [409, "needs-confirm"]);
  const rid = (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${SID}`).requestId;
  await r.env("answer", { id: `c:${SID}`, requestId: rid, option: 0 });
  await done;
  // Brak procesu.
  r.rows.push(doneRow(D3, "Gamma"));
  r.fake.noProcess.add(D3);
  assert.deepEqual(err(await r.env("close", { id: D3 })), [404, "no-process"]);
});

test("etap I: close.undo — tylko urządzenie zamykające, w karencji; obcy i drugi raz → 410 too-late", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"));
  const id = (await r.env("close", { id: D1 })).json.body.closeId;
  const other = await r.login();
  assert.deepEqual(err(await other("close.undo", { closeId: id })), [410, "too-late"]);
  const u = await r.env("close.undo", { closeId: id });
  assert.deepEqual([u.status, u.json.body], [200, { undone: true }]);
  assert.equal(r.fake.pending.size, 0);
  assert.deepEqual(err(await r.env("close.undo", { closeId: id })), [410, "too-late"]);
  // Po karencji (focus wykonał zamknięcie) → too-late.
  const id2 = (await r.env("close", { id: D1 })).json.body.closeId;
  r.fake.pending.delete(id2);
  assert.deepEqual(err(await r.env("close.undo", { closeId: id2 })), [410, "too-late"]);
  assert.deepEqual(err(await r.env("close.undo", { closeId: "x" })), [400, "bad-request"]);
});

test("etap I: close.done — tylko done, bez śledzonych, schowanych i Codexa; asked; 409 nothing-to-close", async (t) => {
  const r = await rig(t);
  assert.deepEqual(err(await r.env("close.done", {})), [409, "nothing-to-close"]);
  r.rows.push(doneRow(D1, "Alpha"), doneRow(D2, "Beta"), doneRow(D3, "Gamma", { followed: true } as Partial<DockAgent>),
    doneRow(CX, "Cx", { provider: "codex", sessionId: "cx-sess-0001" } as Partial<DockAgent>),
    doneRow("c:dddd1111-2222-4333-8444-555566667777", "Hidden one"));
  r.fake.tidied.add("c:dddd1111-2222-4333-8444-555566667777");
  r.fake.noProcess.add(D2);
  const res = await r.env("close.done", {});
  assert.equal(res.status, 200);
  assert.deepEqual([res.json.body.ids, res.json.body.asked], [[D1], 2]);
  assert.deepEqual(r.fake.closeCalls.at(-1), { ids: [D1, D2], confirm: false, partial: true });
  const u = await r.env("close.undo", { closeId: res.json.body.closeId });
  assert.equal(u.status, 200);
});

test("etap I: hide / unhide — odmowy working, needs-you, followed, cant-hide; Codex done chowa się", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"), doneRow(D2, "Beta", { followed: true } as Partial<DockAgent>),
    doneRow(CX, "Cx", { provider: "codex", sessionId: null } as Partial<DockAgent>));
  const h = await r.env("hide", { id: D1 });
  assert.deepEqual([h.status, h.json.body], [200, { tidied: true }]);
  assert.ok(r.fake.tidied.has(D1));
  const st = (await r.env("state.get", {})).json.body.state;
  assert.equal(st.agents.find((a: any) => a.id === D1).tidied, true);
  const u = await r.env("unhide", { id: D1 });
  assert.deepEqual([u.status, u.json.body], [200, { tidied: false }]);
  assert.ok(!r.fake.tidied.has(D1));
  assert.deepEqual(err(await r.env("hide", { id: IDLE })), [409, "working"]);
  assert.deepEqual(err(await r.env("hide", { id: D2 })), [409, "followed"]);
  assert.deepEqual(err(await r.env("hide", { id: CX })), [409, "cant-hide"]);
  const done = r.decide(r.hookBody({ questions: [Q1] }, "AskUserQuestion"));
  await until(() => r.server.hasPending(SID));
  assert.deepEqual(err(await r.env("hide", { id: `c:${SID}` })), [409, "needs-you"]);
  const rid = (await r.env("state.get", {})).json.body.state.agents.find((a: any) => a.id === `c:${SID}`).requestId;
  await r.env("answer", { id: `c:${SID}`, requestId: rid, option: 0 });
  await done;
});

test("etap I: limit 30 akcji na minutę — 31. → 429; unhide i close.undo poza limitem", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"));
  for (let i = 0; i < 30; i++) assert.equal((await r.env("hide", { id: D1 })).status, 200, `hide ${i}`);
  assert.deepEqual(err(await r.env("hide", { id: D1 })), [429, "rate-limited"]);
  assert.deepEqual(err(await r.env("close", { id: D1 })), [429, "rate-limited"]);
  assert.equal((await r.env("unhide", { id: D1 })).status, 200);
  r.fake.pending.set("00000099-aaaa-4bbb-8ccc-dddddddddddd", [D1]);
  // Obcy uchwyt (nie zamykany przez to urządzenie) → too-late, ale nie 429.
  assert.deepEqual(err(await r.env("close.undo", { closeId: "00000099-aaaa-4bbb-8ccc-dddddddddddd" })), [410, "too-late"]);
});

test("etap I: nieznane urządzenie, cudzy żeton i nieznany agent nie wywołają close; audyt bez nazw i treści", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Secret Project Name"));
  const bad = await r.raw({ dev: "d_unknown000000000000" }, "close", { id: D1 });
  assert.ok(bad.status >= 400 && bad.status < 500);
  const tok = await r.raw({ sess: "forged.token" }, "close", { id: D1 });
  assert.ok(tok.status >= 400 && tok.status < 500);
  assert.deepEqual(err(await r.env("close", { id: "c:00000000-0000-4000-8000-000000000000" })), [404, "unknown"]);
  assert.equal(r.fake.closeCalls.length, 0);
  await r.env("close", { id: D1 });
  await r.env("hide", { id: IDLE });
  const recs = r.fake.audit.filter((a) => a.ev === "close" || a.ev === "hide");
  assert.ok(recs.some((a) => a.ev === "close" && a.kind === "close" && a.outcome === "ok" && a.row === D1 && a.len === 1));
  assert.ok(recs.some((a) => a.ev === "hide" && a.outcome === "refused" && a.reason === "working"));
  assert.ok(!JSON.stringify(recs).includes("Secret Project Name"));
});

test("etap I: close.done zużywa jedną akcję limitu; 404 nieznanego agenta też się liczy", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"), doneRow(D2, "Beta"));
  assert.equal((await r.env("close.done", {})).status, 200);
  assert.deepEqual(err(await r.env("close", { id: "c:00000000-0000-4000-8000-000000000000" })), [404, "unknown"]);
  for (let i = 0; i < 28; i++) assert.equal((await r.env("hide", { id: IDLE })).status, 409, `hide ${i}`);
  assert.deepEqual(err(await r.env("hide", { id: IDLE })), [429, "rate-limited"]);
});

test("etap I: unhide i close.undo — osobne okno 120 na minutę", async (t) => {
  const r = await rig(t);
  r.rows.push(doneRow(D1, "Alpha"));
  for (let i = 0; i < 120; i++) assert.equal((await r.env("unhide", { id: D1 })).status, 200, `unhide ${i}`);
  assert.deepEqual(err(await r.env("unhide", { id: D1 })), [429, "rate-limited"]);
  assert.deepEqual(err(await r.env("close.undo", { closeId: "00000099-aaaa-4bbb-8ccc-dddddddddddd" })), [429, "rate-limited"]);
  assert.equal((await r.env("close", { id: D1 })).status, 200, "zwykły limit niezależny");
});

test("etap I: wiersz w tle (kind background, widoczny tylko gdy czeka) nie ma Close", () => {
  const a = doneRow(D1, "Alpha", { kind: "background", group: "needs" } as Partial<DockAgent>);
  assert.equal(visibleRow(a), true);
  assert.deepEqual(closeFlags(a, { tidied: new Set(), closing: new Set() }), { canClose: false, canHide: false, tidied: false });
});

// ── Prośby od osób (Multiplayer): telefon wie, że ktoś czeka, i niczego nie rozstrzyga ──

const NORA = "peer_00000000000000a1";

test("state.get: prośba od osoby → `people` (imię, rodzaj, termin) bez treści; nowa prośba kończy długie odpytanie; po rozstrzygnięciu pole znika", async (t) => {
  const r = await rig(t);
  const s0 = (await r.env("state.get", {})).json.body.state;
  assert.equal("people" in s0, false, "nic nie czeka: brak pola");
  const waiting = r.env("state.get", { since: s0.rev, waitMs: 20_000 });
  await sleep(60);
  const now = Date.now();
  r.people.push({ peerId: NORA, name: `Nora${String.fromCharCode(0x202e)}`, kind: "agent", deliveredAt: now - 2000, expiresAt: now + 9 * 60_000, seen: false },
    { peerId: NORA, name: "Nora", kind: "question", deliveredAt: now - 1000, expiresAt: now + 9 * 60_000, seen: false },
    { peerId: "peer_00000000000000b2", name: "Sam", kind: "question", deliveredAt: now, expiresAt: now - 1, seen: false });
  const w = (await waiting).json.body.state;
  assert.notEqual(w.rev, s0.rev);
  assert.deepEqual(w.people, [{ peerId: NORA, name: "Nora", kind: "agent", expiresAt: now + 9 * 60_000 }], "jedna pozycja na osobę, najstarsza rzecz; przeterminowane pominięte");
  assert.deepEqual(Object.keys(w.people[0]).sort(), ["expiresAt", "kind", "name", "peerId"], "tylko te pola: bez treści, loginu i projektu");
  r.people.splice(0);
  const s2 = (await r.env("state.get", { since: w.rev, waitMs: 2000 })).json.body.state;
  assert.equal(s2?.people, undefined, "rozstrzygnięta: pole znika");
});

test("Z-31: żaden rodzaj koperty telefonu nie sięga Multiplayera; strona i furtka nie mają drogi do zgody ani odpowiedzi osobie", async (t) => {
  const r = await rig(t, [{ peerId: NORA, name: "Nora", kind: "agent", deliveredAt: Date.now(), expiresAt: Date.now() + 600_000, seen: false }]);
  const push = installPush({ gate: r.gate, authority: r.authority, view: () => null, idleMs: () => null, tickMs: 60_000, people: () => r.people });
  t.after(() => push.close());
  assert.deepEqual(r.gate.kindNames, ["agent.get", "answer", "brief.get", "close", "close.done", "close.undo", "device.me",
    "glauka.ask", "glauka.discard", "glauka.draft", "glauka.send", "hide", "history.get", "interrupt", "passkey.register.begin",
    "passkey.register.finish", "permission", "pet.get", "prompt", "push.subscribe", "push.test", "push.unsubscribe", "queue.cancel", "session.signout", "state.get",
    "transcript.get", "transcript.item", "transcript.tool", "unhide"], "nowy rodzaj koperty = przegląd zaufania (czy nie sięga Multiplayera)");
  for (const kind of ["inbox.allow", "inbox.decline", "inbox.answer", "outbox.send", "people.answer", "allow", "decline"]) {
    assert.deepEqual(err(await r.env(kind, { id: "x", contentHash: "0".repeat(64) })), [404, "unknown-kind"], kind);
  }
  // `answer` i `permission` przyjmują tylko wiersze agentów tej tablicy, nigdy parę.
  assert.deepEqual(err(await r.env("answer", { id: NORA, requestId: "req-00000001", option: 0 })), [400, "bad-request"]);
  assert.deepEqual(err(await r.env("permission", { id: NORA, requestId: "req-00000001", allow: true })), [400, "bad-request"]);
  // Kod furtki i strony: zero tras Multiplayera i zero importów jego modułów.
  const here = join(process.env.MC_DAEMON_ROOT ?? process.cwd(), "src");
  const files = [...readdirSync(join(here, "remote")).filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts")).map((f) => join(here, "remote", f)),
    ...readdirSync(join(here, "remote-page", "files")).filter((f) => f.endsWith(".txt")).map((f) => join(here, "remote-page", "files", f))];
  assert.ok(files.length > 20, "pliki furtki i strony znalezione");
  for (const f of files) {
    const src = readFileSync(f, "utf8");
    assert.doesNotMatch(src, /api\/multiplayer|from "\.\.\/multiplayer/, f);
  }
});
