/** peer-guard.ts (krok 11): atrapy lsof, ps -E i ProcTable — żadnego prawdziwego lsof w testach. */
import test from "node:test";
import assert from "node:assert/strict";
import { ProcTable } from "../proc-table";
import {
  defaultPeerPolicy, envHasAgent, GUARDED_ROUTES, identifyPeer, multiplayerPeerVerdict, parseLsofClients, PeerGuard, ROUTINE_GUARDED_ROUTES,
  type IdentifyDeps, type LsofResult, type PeerInfo,
} from "./peer-guard";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { supervisorPeerPid } from "../daemon";

const SELF = 900;
const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  683     1 ??       S    10:00 /Applications/Obsidian.app/Contents/MacOS/Obsidian",
  "  700   683 ??       S    10:00 /Applications/Obsidian.app/Contents/Frameworks/Obsidian Helper.app/Contents/MacOS/Obsidian Helper --type=utility",
  "  500     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  510   500 ttys003  Ss   10:00 login -pf x",
  "  511   510 ttys003  S    10:00 -zsh",
  "  512   511 ttys003  S+   09:00 claude --session-id aaaaaaaa-1111-4222-8333-000000000001",
  "  513   512 ttys003  S    00:01 /bin/zsh -c curl http://127.0.0.1:47823/api/respond",
  "  514   513 ttys003  S    00:01 curl -s http://127.0.0.1:47823/api/respond",
  "  520   511 ttys003  S+   00:01 curl -s http://127.0.0.1:47823/api/terminal/send",
  "  530   511 ttys003  S+   00:01 claude -p hej",
  "  531   530 ttys003  S    00:01 curl x",
  "  540   511 ttys003  S    00:01 node /opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js",
  "  541   540 ttys003  S    00:01 curl x",
  "  550   511 ttys003  S    00:01 codex",
  "  551   550 ttys003  S    00:01 curl x",
  "  560     1 ??       S    00:01 curl orphan",
  "  570  9999 ??       S    00:01 curl broken-chain",
].join("\n");

async function table(ps = PS): Promise<ProcTable> {
  const t = new ProcTable({ run: async () => ps });
  await t.refresh();
  return t;
}

const lsofOut = (pid: number, remote: number, local: number, serverPid = SELF) =>
  `p${serverPid}\nf20\nn127.0.0.1:${local}->127.0.0.1:${remote}\np${pid}\nf5\nn127.0.0.1:${remote}->127.0.0.1:${local}\n`;

function deps(t: ProcTable, lsof: (args: string[]) => LsofResult | Promise<LsofResult>, env: Record<number, string> = {}): IdentifyDeps {
  return { lsof: async (args) => lsof(args), procTable: t, envOf: async (pid) => env[pid] ?? "", selfPid: SELF };
}

const SOCK = { remotePort: 51000, localPort: 47823 };

test("parser lsof: strona klienta (odwrócone końce), obie strony, własny pid, śmieci", () => {
  assert.deepEqual(parseLsofClients(lsofOut(514, 51000, 47823), 51000, 47823), [514]);
  assert.deepEqual(parseLsofClients(lsofOut(SELF, 51000, 47823), 51000, 47823), [SELF]);
  assert.deepEqual(parseLsofClients("p1\nn127.0.0.1:1->127.0.0.1:2\n", 51000, 47823), []);
  assert.deepEqual(parseLsofClients("pX\nn127.0.0.1:51000->127.0.0.1:47823\n", 51000, 47823), []);
  assert.deepEqual(parseLsofClients("", 51000, 47823), []);
});

test("łańcuchy: claude, claude -p, node claude-code, codex, curl pod claude → agent (z sid); człowiek pod Terminalem/Obsidianem", async () => {
  const t = await table();
  const id = (pid: number, env: Record<number, string> = {}) => identifyPeer(SOCK, deps(t, () => ({ code: 0, stdout: lsofOut(pid, 51000, 47823) }), env));
  const a = await id(514);
  assert.equal(a.kind, "agent");
  assert.equal(a.agent, "claude");
  assert.equal(a.agentSid, "aaaaaaaa-1111-4222-8333-000000000001");
  assert.deepEqual(a.chain, [514, 513, 512, 511, 510, 500, 1]);
  assert.equal((await id(531)).kind, "agent", "claude -p (agentOf by go pominął)");
  assert.equal((await id(541)).kind, "agent", "node z paczką claude-code");
  const c = await id(551);
  assert.equal(c.kind, "agent");
  assert.equal(c.agent, "codex");
  const h = await id(520);
  assert.equal(h.kind, "human", "curl wpisany przez człowieka w zsh pod Terminalem");
  assert.equal((await id(700)).kind, "human", "okno tablicy w Obsidianie");
});

test("sierota z env CLAUDECODE (podwójny fork) → agent; ta sama sierota bez env → human", async () => {
  const t = await table();
  const one = (env: Record<number, string>) => identifyPeer(SOCK, deps(t, () => ({ code: 0, stdout: lsofOut(560, 51000, 47823) }), env));
  assert.equal((await one({ 560: "curl orphan PATH=/bin CLAUDECODE=1 HOME=/x" })).kind, "agent");
  assert.equal((await one({ 560: "curl orphan CLAUDE_CODE_ENTRYPOINT=cli" })).kind, "agent");
  assert.equal((await one({ 560: "curl orphan PATH=/bin" })).kind, "human");
  assert.equal(envHasAgent("x NOTCLAUDECODE=1"), false);
});

test("sierota z drzewa zadania Codexa na prośbę drugiej osoby (MC_MP_CODEX_TASK=1) → agent codex; bez znacznika → human", async () => {
  const t = await table();
  const one = (env: Record<number, string>) => identifyPeer(SOCK, deps(t, () => ({ code: 0, stdout: lsofOut(560, 51000, 47823) }), env));
  const orphan = await one({ 560: "curl orphan PATH=/usr/bin MC_MP_CODEX_TASK=1 HOME=/x" });
  assert.deepEqual([orphan.kind, orphan.kind === "agent" ? orphan.agent : null], ["agent", "codex"]);
  assert.equal((await one({ 560: "curl orphan PATH=/usr/bin MC_MP_CODEX_TASK=0" })).kind, "human");
  assert.equal(envHasAgent("x NOT_MC_MP_CODEX_TASK=1"), false);
});

test("klasy unknown: lsof-error, timeout (lsof i całość), no-match, no-chain (nieznany pid i urwany łańcuch), closed", async () => {
  const t = await table();
  const run = (lsof: () => LsofResult | Promise<LsofResult>, sock: { remotePort?: number; localPort?: number } = SOCK, timeoutMs?: number) =>
    identifyPeer(sock, { ...deps(t, lsof), ...(timeoutMs ? { timeoutMs } : {}) });
  assert.equal((await run(() => ({ code: null, stdout: "", failed: "spawn" }))).reason, "lsof-error");
  assert.equal((await run(() => ({ code: null, stdout: "", failed: "signal" }))).reason, "lsof-error");
  assert.equal((await run(() => ({ code: null, stdout: "", failed: "timeout" }))).reason, "timeout");
  assert.equal((await run(() => new Promise<LsofResult>(() => undefined), SOCK, 30)).reason, "timeout");
  assert.equal((await run(() => ({ code: 1, stdout: "" }))).reason, "no-match");
  let refreshed = 0;
  const t2 = await table();
  const orig = t2.refresh.bind(t2);
  t2.refresh = () => { refreshed++; return orig(); };
  const nochain = await identifyPeer(SOCK, deps(t2, () => ({ code: 0, stdout: lsofOut(4444, 51000, 47823) })));
  assert.equal(nochain.reason, "no-chain");
  assert.equal(refreshed, 1, "nieznany pid → jedno odświeżenie tabeli");
  assert.equal((await run(() => ({ code: 0, stdout: lsofOut(570, 51000, 47823) }))).reason, "no-chain", "łańcuch nie dochodzi do launchd");
  assert.equal((await run(() => ({ code: 0, stdout: "" }), {})).reason, "closed");
  const self = await run(() => ({ code: 0, stdout: lsofOut(SELF, 51000, 47823) }));
  assert.deepEqual([self.kind, self.self], ["human", true]);
});

test("tabela polityk: terminal/send fail-closed; respond i commander/send fail-open tylko przy lsof-error/timeout; settings fail-closed", () => {
  const P = (kind: PeerInfo["kind"], reason?: PeerInfo["reason"]): PeerInfo => ({ pid: 1, kind, ...(reason ? { reason } : {}) });
  const rows: [string, PeerInfo, string][] = [];
  for (const route of ["/api/terminal/send", "/api/commander/send", "/api/respond", "/api/settings"] as const) {
    rows.push([route, P("agent"), defaultPeerPolicy(route, P("agent"), {})]);
    rows.push([route, P("human"), defaultPeerPolicy(route, P("human"), {})]);
    for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) {
      rows.push([`${route} ${reason}`, P("unknown", reason), defaultPeerPolicy(route, P("unknown", reason), {})]);
    }
  }
  const verdict = (k: string) => rows.find((r) => r[0] === k)![2];
  for (const route of ["/api/terminal/send", "/api/commander/send", "/api/respond", "/api/settings"]) {
    assert.equal(rows.find((r) => r[0] === route && r[1].kind === "agent")![2], "agent-caller");
    assert.equal(rows.find((r) => r[0] === route && r[1].kind === "human")![2], "allow");
  }
  for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"]) {
    assert.equal(verdict(`/api/terminal/send ${reason}`), "peer-unknown");
    assert.equal(verdict(`/api/settings ${reason}`), "peer-unknown");
    const open = reason === "lsof-error" || reason === "timeout" ? "allow" : "peer-unknown";
    assert.equal(verdict(`/api/respond ${reason}`), open, reason);
    assert.equal(verdict(`/api/commander/send ${reason}`), open, reason);
  }
});

test("cache per gniazdo: keep-alive płaci lsof raz; unknown nie jest zapamiętywany", async () => {
  const t = await table();
  let calls = 0;
  let out: LsofResult = { code: 0, stdout: lsofOut(520, 51000, 47823) };
  const guard = new PeerGuard({ procTable: () => t, lsof: async () => { calls++; return out; }, envOf: null, selfPid: SELF });
  const sock = { remotePort: 51000, localPort: 47823 };
  const req = { socket: sock } as any;
  assert.equal((await guard.identify(req)).kind, "human");
  assert.equal((await guard.identify(req)).kind, "human");
  assert.equal(calls, 1);
  const sock2 = { remotePort: 51001, localPort: 47823 };
  out = { code: 1, stdout: "" };
  assert.equal((await guard.identify({ socket: sock2 } as any)).kind, "unknown");
  await new Promise((r) => setImmediate(r));
  out = { code: 0, stdout: lsofOut(520, 51001, 47823) };
  assert.equal((await guard.identify({ socket: sock2 } as any)).kind, "human");
  assert.equal(calls, 3);
});

function hooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra,
  };
}

test("HTTP: agent → 403 agent-caller na /api/respond, /api/terminal/send i /api/commander/send; nic nie jest wykonane", async (t) => {
  let sends = 0;
  let commanderSends = 0;
  const audits: string[] = [];
  const commander = { send: async () => { commanderSends++; return { ok: true, results: [] }; }, capabilities: () => ({}), plan: async () => ({}) } as any;
  const server = await startDockServer(0, hooks({
    terminalSend: async () => { sends++; return { outcome: "sent", requestId: "r" }; },
    commander: () => commander,
    auditInputRefusal: (caller, _peer, reason) => { audits.push(`${caller}:${reason}`); },
  }), { peerGuard: PeerGuard.fixed({ pid: 514, kind: "agent", agent: "claude", agentSid: null }) });
  t.after(() => server.close());
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${server.port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  for (const [path, body] of [
    ["/api/respond", { id: "c:aaaaaaaa-1111", requestId: "x", action: "allow" }],
    ["/api/terminal/send", { id: "c:aaaaaaaa-1111-4222-8333-000000000001", text: "hej" }],
    ["/api/commander/send", { planId: "p" }],
  ] as const) {
    const r = await post(path, body);
    assert.equal(r.status, 403, path);
    assert.deepEqual(await r.json(), { ok: false, error: "agent-caller" });
  }
  assert.equal(sends, 0);
  assert.equal(commanderSends, 0);
  assert.deepEqual(audits, ["api:agent-caller", "commander:agent-caller"]);
  // Trasy niechronione działają jak dawniej.
  assert.equal((await post("/api/focus", { id: "c:aaaaaaaa-1111" })).status, 404);
});

test("HTTP: lsof zawiódł → /api/respond i commander/send przechodzą (fail-open), /api/terminal/send 403 peer-unknown", async (t) => {
  const commander = { send: async () => ({ ok: true, results: [] }), capabilities: () => ({}), plan: async () => ({}) } as any;
  const server = await startDockServer(0, hooks({ commander: () => commander, terminalSend: async () => ({ outcome: "sent", requestId: "r" }) }),
    { peerGuard: PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" }) });
  t.after(() => server.close());
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${server.port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  assert.equal((await post("/api/commander/send", { planId: "p" })).status, 200);
  const r = await post("/api/terminal/send", { id: "c:aaaaaaaa-1111-4222-8333-000000000001", text: "hej" });
  assert.equal(r.status, 403);
  assert.deepEqual(await r.json(), { ok: false, error: "peer-unknown" });
  // /api/respond przechodzi guard i trafia do zwykłej ścieżki (brak widza → 409, nie 403).
  assert.equal((await post("/api/respond", { id: "c:aaaaaaaa-1111", requestId: "x", action: "allow" })).status, 409);
});

test("HTTP: klient rozłączony po identyfikacji → nic nie jest wykonane", async (t) => {
  let sends = 0;
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  const guard = new PeerGuard({ identify: async () => { await gate; return { pid: 1, kind: "human" }; } });
  const server = await startDockServer(0, hooks({ terminalSend: async () => { sends++; return { outcome: "sent", requestId: "r" }; } }), { peerGuard: guard });
  t.after(() => server.close());
  const ac = new AbortController();
  const p = fetch(`http://127.0.0.1:${server.port}/api/terminal/send`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
    body: JSON.stringify({ id: "c:aaaaaaaa-1111-4222-8333-000000000001", text: "hej" }), signal: ac.signal }).catch(() => null);
  await new Promise((r) => setTimeout(r, 50));
  ac.abort();
  await p;
  await new Promise((r) => setTimeout(r, 30));
  release();
  await new Promise((r) => setTimeout(r, 50));
  assert.equal(sends, 0);
});

// ── Review kroku 11 ───────────────────────────────────────────────────────────

test("review: limit lsof NIE obejmuje klasyfikacji — wolny ps po znalezieniu pidu agenta dalej daje agenta (sonda P1)", async () => {
  let slow = true;
  const t = new ProcTable({ run: async () => { if (slow) await new Promise((r) => setTimeout(r, 120)); return PS; } });
  const peer = await identifyPeer(SOCK, { lsof: async () => ({ code: 0, stdout: lsofOut(514, 51000, 47823) }), procTable: t, selfPid: SELF, timeoutMs: 30, envOf: async () => "" });
  assert.equal(peer.kind, "agent", "dawniej: reason=timeout → fail-open na /api/respond");
  assert.equal(defaultPeerPolicy("/api/respond", peer, {}), "agent-caller");
  slow = false;
});

test("review: klasyfikacja przekracza swój limit → no-chain (fail-closed) → 403 peer-unknown na respond/commander/retry", async () => {
  const t = new ProcTable({ run: () => new Promise<string>(() => undefined) });
  const peer = await identifyPeer(SOCK, { lsof: async () => ({ code: 0, stdout: lsofOut(514, 51000, 47823) }), procTable: t, selfPid: SELF, classifyTimeoutMs: 40, envOf: async () => "" });
  assert.deepEqual([peer.kind, peer.pid, peer.reason], ["unknown", 514, "no-chain"]);
  for (const route of ["/api/respond", "/api/commander/send", "/api/retry", "/api/nudge", "/api/master", "/api/terminal/send"] as const) {
    assert.equal(defaultPeerPolicy(route, peer, {}), "peer-unknown", route);
  }
});

test("review: ps -E zawiódł (null / wyjątek) dla procesu spod launchd → no-chain, nie human (sonda P2)", async () => {
  const t = await table();
  const lsof = () => ({ code: 0, stdout: lsofOut(560, 51000, 47823) });
  const one = (envOf: IdentifyDeps["envOf"]) => identifyPeer(SOCK, { ...deps(t, lsof), envOf });
  assert.deepEqual([(await one(async () => null)).kind, (await one(async () => null)).reason], ["unknown", "no-chain"]);
  assert.equal((await one(async () => { throw new Error("ps"); })).reason, "no-chain");
  assert.equal((await one(async () => "curl orphan PATH=/bin")).kind, "human");
  assert.equal(defaultPeerPolicy("/api/respond", await one(async () => null), {}), "peer-unknown");
});

test("review: odświeżenie okresowe w locie sprzed startu klienta → świeże ps, człowiek rozpoznany (sonda P3)", async () => {
  const BASE = PS.split("\n").filter((l) => !/^\s*(580)\s/.test(l)).join("\n");
  let calls = 0;
  const t = new ProcTable({ run: async () => {
    calls++;
    const snap = calls === 1 ? BASE : BASE + "\n  580   511 ttys003  S+   00:01 curl -s http://127.0.0.1:47823/api/respond";
    await new Promise((r) => setTimeout(r, 20));
    return snap;
  } });
  const periodic = t.refresh();
  const peer = await identifyPeer(SOCK, { lsof: async () => ({ code: 0, stdout: lsofOut(580, 51000, 47823) }), procTable: t, selfPid: SELF, envOf: async () => "" });
  await periodic;
  assert.equal(peer.kind, "human");
  assert.equal(calls, 2, "dołączenie do trwającego ps + jedno świeże");
});

test("review: ProcTable.refresh({fresh}) — bez lotu jedno ps; w locie czeka i odpala następne; zwykłe refresh dołącza", async () => {
  let calls = 0;
  const t = new ProcTable({ run: async () => { calls++; await new Promise((r) => setTimeout(r, 10)); return PS; } });
  await t.refresh({ fresh: true });
  assert.equal(calls, 1);
  const a = t.refresh();
  const b = t.refresh();
  await Promise.all([a, b]);
  assert.equal(calls, 2, "równoległe zwykłe = jedno ps");
  const c = t.refresh();
  const d = t.refresh({ fresh: true });
  await Promise.all([c, d]);
  assert.equal(calls, 4, "fresh w trakcie lotu = jeszcze jedno ps po nim");
});

test("review: polityka nowych tras — retry/nudge/master jak commander; focus/resume odmawiają tylko agentowi", () => {
  const P = (kind: PeerInfo["kind"], reason?: PeerInfo["reason"]): PeerInfo => ({ pid: 1, kind, ...(reason ? { reason } : {}) });
  for (const route of ["/api/retry", "/api/nudge", "/api/master"] as const) {
    assert.equal(defaultPeerPolicy(route, P("agent"), {}), "agent-caller");
    assert.equal(defaultPeerPolicy(route, P("human"), {}), "allow");
    assert.equal(defaultPeerPolicy(route, P("unknown", "lsof-error"), {}), "allow");
    assert.equal(defaultPeerPolicy(route, P("unknown", "timeout"), {}), "allow");
    assert.equal(defaultPeerPolicy(route, P("unknown", "no-chain"), {}), "peer-unknown");
    assert.equal(defaultPeerPolicy(route, P("unknown", "no-match"), {}), "peer-unknown");
  }
  for (const route of ["/api/focus", "/api/resume"] as const) {
    assert.equal(defaultPeerPolicy(route, P("agent"), {}), "agent-caller");
    for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) assert.equal(defaultPeerPolicy(route, P("unknown", reason), {}), "allow");
  }
});

test("review HTTP: agent → 403 na /api/retry, /api/nudge now, /api/master nudges:true, /api/resume; cancel i judge bez guardu; focus nie otwiera okna", async (t) => {
  const calls: string[] = [];
  const audits: string[] = [];
  let mayOpenSeen: boolean | null = null;
  const server = await startDockServer(0, hooks({
    retryAgents: async () => { calls.push("retry"); return { results: [] }; },
    nudgeAction: (_id, action) => { calls.push(`nudge:${action}`); return true; },
    setMaster: async (p) => { calls.push(`master:${JSON.stringify(p)}`); return { judge: false, nudges: false }; },
    resumeAgent: async () => { calls.push("resume"); return { ok: true }; },
    focusAgent: async (_id, opts) => { mayOpenSeen = opts?.mayOpen ? await opts.mayOpen() : null; return "elsewhere" as const; },
    auditInputRefusal: (caller, _peer, reason) => { audits.push(`${caller}:${reason}`); },
  }), { peerGuard: PeerGuard.fixed({ pid: 514, kind: "agent", agent: "claude", agentSid: null }) });
  t.after(() => server.close());
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${server.port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  for (const [path, body] of [
    ["/api/retry", { ids: ["c:aaaaaaaa-1111"] }],
    ["/api/nudge", { id: "c:aaaaaaaa-1111", action: "now" }],
    ["/api/master", { nudges: true }],
    ["/api/resume", { id: "c:aaaaaaaa-1111" }],
  ] as const) {
    const r = await post(path, body);
    assert.equal(r.status, 403, path);
    assert.deepEqual(await r.json(), { ok: false, error: "agent-caller" });
  }
  assert.deepEqual(calls, []);
  assert.deepEqual(audits, ["retry:agent-caller", "nudge:agent-caller"]);
  assert.equal((await post("/api/nudge", { id: "c:aaaaaaaa-1111", action: "cancel" })).status, 200);
  assert.equal((await post("/api/master", { judge: true })).status, 200);
  assert.equal((await post("/api/master", { nudges: false })).status, 200);
  assert.deepEqual(calls, ["nudge:cancel", 'master:{"judge":true}', 'master:{"nudges":false}']);
  assert.equal((await post("/api/focus", { id: "c:aaaaaaaa-1111" })).status, 200);
  assert.equal(mayOpenSeen, false, "agent nie otwiera okna `claude attach`");
});

test("review HTTP: człowiek — retry dostaje peer do audytu; nudge now z peerem; resume i focus przechodzą", async (t) => {
  const peers: unknown[] = [];
  let mayOpenSeen: boolean | null = null;
  const server = await startDockServer(0, hooks({
    listAgents: () => [{ id: "c:aaaaaaaa-1111", canRetry: true } as any],
    retryAgents: async (ids, peer) => { peers.push(peer); return { results: ids.map((id) => ({ id, ok: true })) }; },
    nudgeAction: (_id, _a, peer) => { peers.push(peer); return true; },
    resumeAgent: async () => ({ ok: true }),
    focusAgent: async (_id, opts) => { mayOpenSeen = opts?.mayOpen ? await opts.mayOpen() : null; return "opened" as const; },
  }), { peerGuard: PeerGuard.fixed({ pid: 4242, kind: "human" }) });
  t.after(() => server.close());
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${server.port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  assert.equal((await post("/api/retry", { ids: ["c:aaaaaaaa-1111"] })).status, 200);
  assert.equal((await post("/api/nudge", { id: "c:aaaaaaaa-1111", action: "now" })).status, 200);
  assert.deepEqual(peers, [{ pid: 4242, kind: "human" }, { pid: 4242, kind: "human" }]);
  assert.equal((await post("/api/resume", { id: "c:aaaaaaaa-1111" })).status, 200);
  assert.equal((await post("/api/focus", { id: "c:aaaaaaaa-1111" })).status, 200);
  assert.equal(mayOpenSeen, true);
});

// ── WP1-B3: /api/config (K0-14, spec D5 §8.4) i H-6 (§12.2) ─────────────────────

/** Łańcuchy moduleONE.app: CLI `dockd config set` uruchomione przez aplikację (node z bundla)
 *  i żądania z WKWebView, które wychodzą z procesu XPC `com.apple.WebKit.Networking` (dziecko launchd).
 *  Pid 830–832: to samo CLI, ale uruchomione z powłoki narzędzia Bash agenta. */
const PS_APP = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  800     1 ??       S    10:00 /Applications/moduleONE.app/Contents/MacOS/moduleONE",
  "  801   800 ??       S    00:01 /Applications/moduleONE.app/Contents/Helpers/node /Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs config set language=en --json",
  "  810     1 ??       S    10:00 /System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
  "  820     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  821   820 ttys005  S    10:00 -zsh",
  "  822   821 ttys005  S+   09:00 claude --session-id aaaaaaaa-1111-4222-8333-000000000002",
  "  830   822 ttys005  S    00:01 /bin/zsh -c dockd config set owner.name=x",
  "  831   830 ttys005  S    00:01 /Applications/moduleONE.app/Contents/Helpers/node /Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs config set owner.name=x",
  "  840     1 ??       S    00:01 /Applications/moduleONE.app/Contents/Helpers/node /Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs config set owner.name=y",
].join("\n");

test("H-6: moduleONE → node (dockd config) i com.apple.WebKit.Networking → human; /api/config allow", async () => {
  const t = await table(PS_APP);
  const id = (pid: number, env: Record<number, string> = {}) => identifyPeer(SOCK, deps(t, () => ({ code: 0, stdout: lsofOut(pid, 51000, 47823) }), env));
  const cli = await id(801, { 801: "node dockd.cjs config set HOME=/Users/x LANG=pl_PL.UTF-8 PATH=/usr/bin:/bin" });
  assert.equal(cli.kind, "human", "CLI uruchomione przez aplikację");
  assert.deepEqual(cli.chain, [801, 800, 1]);
  const web = await id(810, { 810: "com.apple.WebKit.Networking HOME=/Users/x" });
  assert.equal(web.kind, "human", "WKWebView tablicy w oknie aplikacji");
  assert.deepEqual(web.chain, [810, 1]);
  for (const peer of [cli, web]) assert.equal(defaultPeerPolicy("/api/config", peer, {}), "allow");
});

test("nadzorca (proces aplikacji) z odziedziczonym CLAUDECODE → human; inny pid z tym samym env → agent; nadzorca pod agentem → agent", async () => {
  const t = await table(PS_APP + "\n  850   822 ttys005  S    00:01 /Applications/moduleONE.app/Contents/MacOS/moduleONE");
  const agentEnv = "/Applications/moduleONE.app/Contents/MacOS/moduleONE CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli CLAUDE_CODE_SESSION_ID=x MC_TERMINAL_ID=y";
  const id = (pid: number, supervisorPid: number | null, env: Record<number, string>) =>
    identifyPeer(SOCK, { ...deps(t, () => ({ code: 0, stdout: lsofOut(pid, 51000, 47823) }), env), supervisorPid });
  // Aplikacja otwarta `open` z powłoki agenta: rodzic launchd, env z CLAUDECODE — dotąd 403 agent-caller na trasach widgetu.
  assert.equal((await id(800, null, { 800: agentEnv })).kind, "agent", "bez nadzorcy jak dawniej");
  const app = await id(800, 800, { 800: agentEnv });
  assert.deepEqual([app.kind, app.supervisor, app.chain], ["human", true, [800, 1]]);
  for (const route of ["/api/pin", "/api/focus-mode", "/api/dismiss", "/api/answer", "/api/terminal/send"] as const) {
    assert.equal(defaultPeerPolicy(route, app, {}), "allow", route);
  }
  // Ten sam env w innym procesie (sierota spod agenta, dziecko aplikacji) — bez zmian.
  const other = await id(840, 800, { 840: "node dockd.cjs CLAUDECODE=1 PATH=/bin" });
  assert.equal(other.kind, "agent");
  assert.equal(defaultPeerPolicy("/api/pin", other, {}), "agent-caller");
  const child = await id(801, 800, { 801: "node dockd.cjs config set CLAUDECODE=1" });
  assert.equal(child.kind, "agent", "dziecko aplikacji nie dziedziczy wyjątku");
  // Nadzorca uruchomiony jako dziecko agenta (łańcuch z claude) — agent mimo wyjątku dla env.
  const under = await id(850, 850, { 850: agentEnv });
  assert.deepEqual([under.kind, under.agent], ["agent", "claude"]);
  // ppid = 1 (aplikacji już nie ma) nie jest nadzorcą.
  assert.equal((await id(840, 1, { 840: "node dockd.cjs CLAUDECODE=1" })).kind, "agent");
});

test("PeerGuard czyta pid nadzorcy przy każdej identyfikacji; supervisorPeerPid odrzuca ppid ≤ 1", async () => {
  const t = await table(PS_APP);
  let sup: number | null = 800;
  const guard = new PeerGuard({ procTable: () => t, lsof: async (args) => {
    const port = Number(args.find((a) => a.startsWith("-iTCP:"))!.slice(6));
    return { code: 0, stdout: lsofOut(800, port, 47823) };
  }, envOf: async () => "moduleONE CLAUDECODE=1", selfPid: SELF, supervisorPid: () => sup });
  const req = (port: number) => ({ socket: { remotePort: port, localPort: 47823 } }) as unknown as import("node:http").IncomingMessage;
  assert.deepEqual(await guard.check("/api/pin", req(51001), {}).then((c) => c.allow), true);
  sup = null;
  const refused = await guard.check("/api/pin", req(51002), {});
  assert.deepEqual(refused.allow ? null : [refused.status, refused.error], [403, "agent-caller"]);
  assert.equal(supervisorPeerPid(4242), 4242);
  assert.equal(supervisorPeerPid(1), null);
  assert.equal(supervisorPeerPid(0), null);
});

test("H-6: agent w łańcuchu (CLI z powłoki claude) albo w env sieroty → agent-caller na /api/config", async () => {
  const t = await table(PS_APP);
  const id = (pid: number, env: Record<number, string> = {}) => identifyPeer(SOCK, deps(t, () => ({ code: 0, stdout: lsofOut(pid, 51000, 47823) }), env));
  const viaShell = await id(831);
  assert.deepEqual([viaShell.kind, viaShell.agent, viaShell.agentSid], ["agent", "claude", "aaaaaaaa-1111-4222-8333-000000000002"]);
  const orphan = await id(840, { 840: "node dockd.cjs config set CLAUDECODE=1 PATH=/bin" });
  assert.equal(orphan.kind, "agent", "podwójny fork spod agenta: env zdradza sesję");
  for (const peer of [viaShell, orphan]) assert.equal(defaultPeerPolicy("/api/config", peer, {}), "agent-caller");
});

test("/api/config: fail-closed przy każdej klasie unknown (także lsof-error/timeout); identyfikacja od razu po accept", () => {
  const P = (kind: PeerInfo["kind"], reason?: PeerInfo["reason"]): PeerInfo => ({ pid: 1, kind, ...(reason ? { reason } : {}) });
  assert.equal(defaultPeerPolicy("/api/config", P("human"), {}), "allow");
  assert.equal(defaultPeerPolicy("/api/config", P("agent"), {}), "agent-caller");
  for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) {
    assert.equal(defaultPeerPolicy("/api/config", P("unknown", reason), {}), "peer-unknown", reason);
  }
  assert.equal(GUARDED_ROUTES.has("/api/config"), true, "lsof równolegle z czytaniem ciała POST");
});

// ── WP1-E11: trasy rutyn (spec D2 v2 §6.4, R16) ─────────────────────────────────────────────

test("WP1-E11: trasy rutyn fail-closed — agent → agent-caller, każda klasa unknown (także lsof-error/timeout) → peer-unknown, człowiek → allow", () => {
  const P = (kind: PeerInfo["kind"], reason?: PeerInfo["reason"]): PeerInfo => ({ pid: 1, kind, ...(reason ? { reason } : {}) });
  assert.deepEqual([...ROUTINE_GUARDED_ROUTES].sort(), [
    "/api/routines/approve", "/api/routines/create", "/api/routines/delete", "/api/routines/exclude",
    "/api/routines/forget", "/api/routines/import", "/api/routines/run", "/api/routines/update",
  ]);
  for (const route of ROUTINE_GUARDED_ROUTES) {
    assert.equal(defaultPeerPolicy(route, P("agent"), {}), "agent-caller", route);
    assert.equal(defaultPeerPolicy(route, P("human"), {}), "allow", route);
    for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) {
      assert.equal(defaultPeerPolicy(route, P("unknown", reason), {}), "peer-unknown", `${route} ${reason}`);
    }
  }
  // Dotychczasowe trasy bez zmian: respond nadal fail-open przy awarii lsof, focus/resume odmawiają tylko agentowi.
  assert.equal(defaultPeerPolicy("/api/respond", P("unknown", "lsof-error"), {}), "allow");
  assert.equal(defaultPeerPolicy("/api/resume", P("unknown", "no-chain"), {}), "allow");
});

test("WP1-E11: GUARDED_ROUTES += strzeżone trasy rutyn poza exclude (ten pyta leniwie, tylko bez excluded:true)", () => {
  for (const route of ROUTINE_GUARDED_ROUTES) assert.equal(GUARDED_ROUTES.has(route), route !== "/api/routines/exclude", route);
  for (const route of ["/api/routines/list", "/api/routines/detect", "/api/routines/dismiss", "/api/routines/snooze"]) {
    assert.equal(GUARDED_ROUTES.has(route), false, route);
  }
  for (const route of ["/api/terminal/send", "/api/commander/send", "/api/respond", "/api/settings", "/api/retry", "/api/config"]) {
    assert.equal(GUARDED_ROUTES.has(route), true, route);
  }
});

test("WP1-E11 HTTP: lsof zawiódł → /api/routines/run 403 peer-unknown (fail-closed), /api/respond przechodzi guard jak dawniej", async (t) => {
  let runs = 0;
  const routines = {
    onHookPrompt: () => undefined, onHookSessionStart: () => undefined,
    badge: () => ({ rev: 0, enabled: true, open: 0, due: [], running: [] }),
    health: () => ({ enabled: true, due: 0, open: 0, history: 0, routines: 0, detector: { state: "idle", runs24h: 0, lastOkAt: null, lastError: null }, skipped: {} }),
    list: () => { throw new Error("nie"); }, detect: async () => ({ queued: true as const }),
    approve: () => { throw new Error("nie"); }, create: () => { throw new Error("nie"); },
    dismiss: () => ({}), update: () => { throw new Error("nie"); }, delete: () => ({}),
    run: async () => { runs++; return { duplicate: false, task: { id: "t_00000001", sid: null } }; },
    snooze: () => ({}), import: async () => { throw new Error("nie"); }, forget: async () => ({}), exclude: async () => ({}),
  } as any;
  const server = await startDockServer(0, hooks({ routines }), { mode: "daemon", peerGuard: PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" }) });
  t.after(() => server.close());
  const post = (path: string, body: unknown) => fetch(`http://127.0.0.1:${server.port}${path}`, {
    method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
  const r = await post("/api/routines/run", { id: "rt_0123456789ab", values: {}, clientId: "client_ABCDEFGH1234" });
  assert.equal(r.status, 403);
  assert.deepEqual(await r.json(), { ok: false, error: "peer-unknown" });
  assert.equal(runs, 0);
  assert.equal((await post("/api/respond", { id: "c:aaaaaaaa-1111", requestId: "x", action: "allow" })).status, 409, "respond: fail-open przy lsof-error bez zmian");
  assert.equal((await post("/api/routines/snooze", { id: "rt_0123456789ab", action: "hour" })).status, 200, "snooze bez guardu");
});

test("WP-REMOTE §5.3: /api/remote/sync → allow tylko dla {kind:human, supervisor:true}; agent agent-caller; reszta peer-unknown", () => {
  assert.equal(GUARDED_ROUTES.has("/api/remote/sync"), true, "identyfikacja od accept");
  const route = "/api/remote/sync" as const;
  assert.equal(defaultPeerPolicy(route, { pid: 7, kind: "human", supervisor: true }, null), "allow");
  assert.equal(defaultPeerPolicy(route, { pid: 7, kind: "agent", agent: "claude" }, null), "agent-caller");
  assert.equal(defaultPeerPolicy(route, { pid: 7, kind: "agent", agent: "codex", supervisor: true }, null), "agent-caller");
  assert.equal(defaultPeerPolicy(route, { pid: 7, kind: "human" }, null), "peer-unknown");
  assert.equal(defaultPeerPolicy(route, { pid: 7, kind: "human", self: true }, null), "peer-unknown");
  assert.equal(defaultPeerPolicy(route, { pid: 7, kind: "human", supervisor: false }, null), "peer-unknown");
  for (const reason of ["lsof-error", "timeout", "no-match", "no-chain", "closed"] as const) {
    assert.equal(defaultPeerPolicy(route, { pid: null, kind: "unknown", reason }, null), "peer-unknown", reason);
  }
  // Inne trasy bez zmian: zwykły człowiek dalej przechodzi.
  assert.equal(defaultPeerPolicy("/api/respond", { pid: 7, kind: "human" }, null), "allow");
});

test("multiplayer routes: a remote client never passes, whatever kind it carries; a local human passes, an agent only where allowed", () => {
  const remote = { device: "phone-1" };
  for (const guard of ["human", "human-or-agent"] as const) {
    assert.equal(multiplayerPeerVerdict(guard, { pid: null, kind: "human", remote }), "peer-unknown", `${guard}: remote human`);
    assert.equal(multiplayerPeerVerdict(guard, { pid: null, kind: "human", supervisor: true, remote }), "peer-unknown", `${guard}: remote as the app`);
    assert.equal(multiplayerPeerVerdict(guard, { pid: 9, kind: "agent", agent: "claude", remote } as PeerInfo), "peer-unknown", `${guard}: remote agent`);
    assert.equal(multiplayerPeerVerdict(guard, { pid: 7, kind: "human" }), "allow", `${guard}: local human`);
    assert.equal(multiplayerPeerVerdict(guard, { pid: null, kind: "unknown", reason: "lsof-error" }), "peer-unknown", `${guard}: unidentified`);
  }
  assert.equal(multiplayerPeerVerdict("human", { pid: 9, kind: "agent", agent: "claude" } as PeerInfo), "agent-caller");
  assert.equal(multiplayerPeerVerdict("human-or-agent", { pid: 9, kind: "agent", agent: "claude" } as PeerInfo), "allow");
});
