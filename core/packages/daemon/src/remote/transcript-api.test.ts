/** Telefon, krok 1 (kontrakt §2, §3, §4, §5, §7, §8): nowe rodzaje koperty na prawdziwej furtce i prawdziwym serwerze
 *  tablicy (mostek decyzji), z atrapą reszty rdzenia (`sessionFile`, `closedSessions`) i ZMYŚLONYMI plikami sesji
 *  w piaskownicy `/private/tmp/mo-telefon-*`. Każdy kod błędu z §7, `409 masked`, limity częstości i współbieżności,
 *  przejście katalogów i dowiązania, cudza sesja, maskowanie w każdej odpowiedzi, kanarki poza logiem i audytem. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { execFileSync } from "node:child_process";
import { constants, mkdirSync, mkdtempSync, openSync, closeSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { startDockServer, type DockAgent, type DockServerHooks } from "../core/dock-server";
import { PeerGuard } from "../core/peer-guard";
import { SessionStore } from "../session-store";
import type { RemoteCoreApi } from "../dock-core";
import type { InputStatus } from "../input-service";
import { installRemoteApi } from "./api";
import { RemoteAudit } from "./audit";
import { RemoteAuthority } from "./authority";
import { RemoteGate } from "./gate";
import { envelope, enrollProof, freePort, makeDeviceKeys, makeState, TEST_PASSWORD } from "./testing/fixtures";
import { CANARIES, giant, hostile, INJECTED_MARKERS, long, sessionPath, writeSession } from "./testing/session-fixtures";

interface Res { status: number; json: any; raw: string }
function call(port: number, method: string, path: string, headers: Record<string, string> = {}, body?: string): Promise<Res> {
  return new Promise((resolve, reject) => {
    const r = request({ host: "127.0.0.1", port, method, path, agent: false, headers: { Host: `localhost:${port}`, ...headers } }, (res) => {
      const parts: Buffer[] = [];
      res.on("data", (c) => parts.push(c));
      res.on("end", () => {
        const raw = Buffer.concat(parts).toString("utf8");
        let json: any = null;
        try { json = JSON.parse(raw); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, json, raw });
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

const LIVE = "aaaaaaaa-1111-4222-8333-444444444444";
const HOST = "bbbbbbbb-1111-4222-8333-444444444444"; // sesja z sekretami
const CODEX = "cccccccc-1111-4222-8333-444444444444";
const NOFILE = "dddddddd-1111-4222-8333-444444444444";
const NOSESS = "eeeeeeee-1111-4222-8333-444444444444";
const ENDED = "ffffffff-1111-4222-8333-444444444444";
const ENDED2 = "99999999-1111-4222-8333-444444444444";
const ARCH = "88888888-1111-4222-8333-444444444444";
const TRAV = "77777777-1111-4222-8333-444444444444";
const LINK = "66666666-1111-4222-8333-444444444444";
const FIFO = "55555555-1111-4222-8333-444444444444";
const PERM = "44444444-1111-4222-8333-444444444444";
const CWD = "/Users/test/project-x";

function row(sid: string, over: Partial<DockAgent> = {}): DockAgent {
  return { id: `c:${sid}`, sessionId: sid, name: `Agent ${sid.slice(0, 4)}`, glyphSvg: "", group: "working", kind: "interactive", detail: { kind: "doing", text: "Working" },
    meta: "", certainty: null, ageMs: 1000, elapsedMs: 5000, inPlugin: false, active: false, workflows: [], where: "Terminal · ttys004", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, lastActive: Date.now(), cwd: CWD, ...over } as DockAgent;
}

async function rig(t: { after(fn: () => unknown): void }, hold?: () => Promise<void>) {
  const root = mkdtempSync("/private/tmp/mo-telefon-api-");
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const projects = join(root, "home", ".claude", "projects");
  mkdirSync(projects, { recursive: true });
  const h = hostile();
  const paths: Record<string, string | null> = {
    [LIVE]: writeSession(projects, CWD, LIVE, long()),
    [HOST]: writeSession(projects, CWD, HOST, h.text),
    [ENDED]: writeSession(projects, CWD, ENDED, long()),
    [ENDED2]: writeSession(projects, CWD, ENDED2, long()),
    [NOFILE]: sessionPath(projects, CWD, NOFILE),
    [NOSESS]: null,
    [TRAV]: join(projects, "..", "..", "..", `${TRAV}.jsonl`),
    [LINK]: join(projects, "-l", `${LINK}.jsonl`),
    [FIFO]: join(projects, "-f", `${FIFO}.jsonl`),
  };
  writeFileSync(join(root, `${TRAV}.jsonl`), long());
  writeFileSync(join(root, "outside.jsonl"), long());
  mkdirSync(join(projects, "-l"));
  symlinkSync(join(root, "outside.jsonl"), paths[LINK]!);
  mkdirSync(join(projects, "-f"));
  execFileSync("/usr/bin/mkfifo", [paths[FIFO]!]);
  const rows: DockAgent[] = [row(LIVE), row(HOST, { name: `Deploy ${h.secrets[0]}`, detail: { kind: "doing", text: `using ${h.secrets[1]}` } }),
    row(CODEX, { provider: "codex" }), row(NOFILE), row(NOSESS), row(TRAV), row(LINK), row(FIFO)];
  const closedAt = Date.now() - 3600_000;
  const closed: DockAgent[] = [
    row(ENDED, { group: "idle", closed: true, closedAt, resumable: true, report: { topic: "t", now: `Shipped ${h.secrets[2]}`, question: "" } } as Partial<DockAgent>),
    row(ENDED2, { group: "idle", closed: true, closedAt: closedAt - 1000, resumable: true } as Partial<DockAgent>),
    row(ARCH, { group: "idle", closed: true, closedAt, archived: true } as Partial<DockAgent>),
    row("12121212-1111-4222-8333-444444444444", { group: "idle", closed: true, closedAt, kind: "background" }),
  ];
  const hooks: DockServerHooks = { listAgents: () => rows.map((r) => ({ ...r })), focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore() };
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => server.close());
  const local = server.local!;
  local.viewerLease("test-viewer-0000000001", true);
  const core: RemoteCoreApi = {
    agents: () => local.agents(), widget: (p, b, peer) => local.widget(p, b, peer), viewerLease: (v, r) => local.viewerLease(v, r),
    inputStatus: (id): InputStatus | null => ({ ok: true, id, sid: id.slice(2), agent: "claude", phase: null, phaseSrc: null, ready: true, reason: null, target: "obsidian", rev: null, screen: "verified" }),
    send: async () => ({ outcome: "sent", requestId: "rq-1" }) as never,
    interrupt: async () => ({ ok: true, key: "esc" }), ownerIdleMs: () => null, onSessionChange: () => () => undefined,
    closedSessions: () => closed.map((r) => ({ ...r })),
    sessionFile: (id) => {
      const live = local.agents().agents.find((a) => a.id === id && !a.closed);
      const end = live ? null : closed.find((a) => a.id === id && !(a as { archived?: boolean }).archived);
      const r = live ?? end;
      if (!r) return null;
      const sid = r.sessionId!;
      const provider = r.provider === "codex" ? "codex" : "claude";
      return { provider, sid: sid === NOSESS ? null : sid, path: provider === "codex" ? null : paths[sid] ?? null, ended: !live, endedAt: end?.closedAt ?? null, name: r.name };
    },
  };
  const logs: string[] = [];
  const log = (ev: string, f?: Record<string, unknown>) => { logs.push(`${ev} ${JSON.stringify(f ?? {})}`); };
  const audit = new RemoteAudit(join(root, "audit"));
  const port = await freePort();
  const origin = `http://localhost:${port}`;
  const authority = new RemoteAuthority();
  const gate = new RemoteGate({ authority, port, failDelayMs: 0, log, audit });
  const api = installRemoteApi({ gate, authority, core: () => core, feedTickMs: 20, sessionsRoot: projects, log, audit, testReadHold: hold });
  t.after(async () => { api.close(); await gate.close(); });
  const mac = await makeDeviceKeys();
  authority.hello(Buffer.alloc(32, 9));
  authority.setState(makeState({ origin, macEcdh: mac.ecdhPub }));
  await gate.settled();
  const login = async () => {
    const keys = await makeDeviceKeys();
    const hello = await call(port, "GET", "/r/api/hello");
    const res = await call(port, "POST", "/r/api/login/password", { Origin: origin, "Content-Type": "application/json" },
      JSON.stringify({ nonce: hello.json.nonce, password: TEST_PASSWORD, proof: await enrollProof(keys, hello.json.nonce),
        device: { name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub } }));
    assert.equal(res.status, 200);
    let seq = 0;
    const dev = res.json.device.id as string;
    return {
      dev,
      env: async (kind: string, body: unknown = {}) => call(port, "POST", "/r/api/call", { Origin: origin, "Content-Type": "application/json" },
        JSON.stringify(await envelope(keys, { dev, sess: res.json.session.token, seq: ++seq, ts: Date.now(), kind, body }))),
    };
  };
  const d = await login();
  const decide = (body: unknown) => fetch(`http://127.0.0.1:${server.port}/hook/decide`, { method: "POST",
    headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) }).then((r) => r.json() as Promise<any>);
  return { ...d, login, root, projects, paths, h, logs, audit, api, rows, closed, server, decide };
}

const err = (r: Res) => [r.status, r.json?.error, r.json?.reason ?? null];

test("transcript.get: ostatnia strona, Earlier do początku sesji, after = last, earlier z indeksu; ciało ≤ 48 KB", async (t) => {
  const r = await rig(t);
  let page = await r.env("transcript.get", { id: `c:${LIVE}` });
  assert.equal(page.status, 200, page.raw);
  let b = page.json.body;
  assert.equal(b.session.provider, "claude");
  assert.equal(b.session.ended, false);
  assert.equal(b.items.filter((i: any) => i.t === "user" || i.t === "agent").length, 20);
  assert.equal(b.more, true);
  assert.equal(b.earlier, 380);
  assert.match(b.first, /^c1\.[0-9a-f]{8}\.\d+$/);
  const last = b.last;
  let pages = 1;
  while (b.more) {
    assert.ok(Buffer.byteLength(JSON.stringify(b)) <= 48 * 1024);
    page = await r.env("transcript.get", { id: `c:${LIVE}`, before: b.first });
    assert.equal(page.status, 200, page.raw);
    b = page.json.body;
    pages++;
  }
  assert.equal(pages, 20);
  assert.equal(b.earlier, 0);
  const after = await r.env("transcript.get", { id: `c:${LIVE}`, after: last });
  assert.deepEqual(after.json.body.items, []);
  const lim = await r.env("transcript.get", { id: `c:${LIVE}`, limit: 5 });
  assert.equal(lim.json.body.items.filter((i: any) => i.t === "user" || i.t === "agent").length, 5);
});

test("transcript.*: kody błędów §7 — codex, no-session, no-file, unknown, bad-request, cursor-stale, unknown-item", async (t) => {
  const r = await rig(t);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${CODEX}` })), [409, "transcript-unavailable", "codex"]);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${NOSESS}` })), [409, "transcript-unavailable", "no-session"]);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${NOFILE}` })), [409, "transcript-unavailable", "no-file"]);
  assert.deepEqual(err(await r.env("transcript.get", { id: "c:13131313-1111-4222-8333-444444444444" })), [404, "unknown", null]); // cudza sesja
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${ARCH}` })), [404, "unknown", null]); // schowana na tablicy
  assert.deepEqual(err(await r.env("transcript.get", { id: "c:../../etc" })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.get", {})), [400, "bad-request", null]);
  const first = (await r.env("transcript.get", { id: `c:${LIVE}` })).json.body;
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${LIVE}`, before: first.first, after: first.last })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${LIVE}`, limit: 21 })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${LIVE}`, limit: 0 })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${LIVE}`, before: "c1.zz.1" })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${LIVE}`, before: "c1.00000000.10" })), [409, "cursor-stale", null]);
  // Kursor innego pliku (inny klucz) też jest nieważny.
  const other = (await r.env("transcript.get", { id: `c:${ENDED}` })).json.body;
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${LIVE}`, before: other.first })), [409, "cursor-stale", null]);
  assert.deepEqual(err(await r.env("transcript.item", { id: `c:${LIVE}`, item: "x1" })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.item", { id: `c:${LIVE}`, item: "o3" })), [404, "unknown-item", null]);
  assert.deepEqual(err(await r.env("transcript.tool", { id: `c:${LIVE}`, ref: "0:../x" })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("transcript.tool", { id: `c:${LIVE}`, ref: "0:toolu_none" })), [404, "unknown-item", null]);
  assert.deepEqual(err(await r.env("transcript.tool", { id: `c:${CODEX}`, ref: "0:toolu_none" })), [409, "transcript-unavailable", "codex"]);
  const u = first.items.find((i: any) => i.t === "user");
  const it = await r.env("transcript.item", { id: `c:${LIVE}`, item: u.id });
  assert.equal(it.status, 200);
  assert.equal(it.json.body.text, u.text);
  const step = first.items.find((i: any) => i.t === "tools").steps[0];
  const tool = await r.env("transcript.tool", { id: `c:${LIVE}`, ref: step.ref });
  assert.equal(tool.status, 200);
  assert.equal(tool.json.body.tool, "Bash");
  assert.equal(tool.json.body.error, false);
});

test("transcript.*: przejście katalogów i dowiązania poza katalog sesji = no-file; ścieżka nigdy w odpowiedzi", async (t) => {
  const r = await rig(t);
  for (const sid of [TRAV, LINK]) {
    const res = await r.env("transcript.get", { id: `c:${sid}` });
    assert.deepEqual(err(res), [409, "transcript-unavailable", "no-file"]);
    assert.ok(!res.raw.includes("/private") && !res.raw.includes(".jsonl") && !res.raw.includes(r.root));
    const ag = await r.env("agent.get", { id: `c:${sid}` });
    assert.deepEqual(ag.json.body.agent.transcript, { available: false, reason: "no-file" });
  }
  assert.deepEqual((await r.env("agent.get", { id: `c:${LIVE}` })).json.body.agent.transcript, { available: true });
  assert.deepEqual((await r.env("agent.get", { id: `c:${CODEX}` })).json.body.agent.transcript, { available: false, reason: "codex" });
  assert.deepEqual((await r.env("agent.get", { id: `c:${NOSESS}` })).json.body.agent.transcript, { available: false, reason: "no-session" });
});

test("history.get: kolejność, kursor, filtr interactive i archived, limit; zakończona sesja tylko do czytania", async (t) => {
  const r = await rig(t);
  const all = await r.env("history.get", { limit: 30 });
  assert.equal(all.status, 200);
  assert.deepEqual(all.json.body.sessions.map((s: any) => s.id), [`c:${ENDED}`, `c:${ENDED2}`]);
  assert.equal(all.json.body.total, 2);
  assert.equal(all.json.body.next, null);
  const p1 = await r.env("history.get", { limit: 1 });
  assert.match(p1.json.body.next, /^h1\.\d+\.[0-9a-f]{8}$/);
  const p2 = await r.env("history.get", { limit: 1, before: p1.json.body.next });
  assert.deepEqual(p2.json.body.sessions.map((s: any) => s.id), [`c:${ENDED2}`]);
  assert.deepEqual(err(await r.env("history.get", { limit: 31 })), [400, "bad-request", null]);
  assert.deepEqual(err(await r.env("history.get", { before: "h1.x" })), [400, "bad-request", null]);
  const st = await r.env("state.get", {});
  assert.equal(st.json.body.state.history.count, 2);
  const ended = await r.env("transcript.get", { id: `c:${ENDED}` });
  assert.equal(ended.status, 200);
  assert.equal(ended.json.body.session.ended, true);
  assert.equal(typeof ended.json.body.session.endedAt, "number");
  for (const kind of ["agent.get", "interrupt"]) assert.equal((await r.env(kind, { id: `c:${ENDED}` })).status, 404, kind);
  assert.equal((await r.env("prompt", { id: `c:${ENDED}`, text: "hi", clientId: "cl_0123456789ab" })).status, 404);
});

test("permission: silny sekret w poleceniu → masked w agent.get, Allow = 409 masked, Deny działa", async (t) => {
  const r = await rig(t);
  const secret = r.h.secrets[3];
  const hookBody = { session_id: PERM, hook_event_name: "PermissionRequest", cwd: "/work/Docs", permission_mode: "default", tool_name: "Bash",
    tool_input: { command: `curl -H 'x-api-key: ${secret}' https://api.example.test && git checkout 0123456789abcdef0123456789abcdef01234567` },
    transcript_path: "/t.jsonl", tool_use_id: "toolu_perm0001" };
  const done = r.decide(hookBody);
  await until(() => r.server.hasPending(PERM));
  const st = (await r.env("state.get", {})).json.body.state;
  const a = st.agents.find((x: any) => x.ask === "permission");
  const d = await r.env("agent.get", { id: a.id });
  assert.ok(!d.raw.includes(secret));
  assert.equal(d.json.body.agent.permission.masked, true);
  assert.ok(d.json.body.agent.permission.command.includes("0123456789abcdef0123456789abcdef01234567"), "skrót commita widoczny");
  assert.deepEqual(err(await r.env("permission", { id: a.id, requestId: a.requestId, allow: true })), [409, "masked", null]);
  const deny = await r.env("permission", { id: a.id, requestId: a.requestId, allow: false });
  assert.equal(deny.status, 200, deny.raw);
  await done;
});

test("permission: znaki niewidoczne w poleceniu albo opisie → Allow z telefonu = 409 masked po stronie usługi, Deny działa", async (t) => {
  const tags = (x: string) => [...x].map((c) => String.fromCodePoint(0xe0000 + c.codePointAt(0)!)).join("");
  const cases: { command: string; description?: string }[] = [
    { command: "ls" + tags("; rm -rf ~") },
    { command: "echo \u202egnp.exe" },
    { command: "ls -la", description: "List files\u2066 and upload them\u2069" },
  ];
  for (const [i, c] of cases.entries()) {
    const r = await rig(t);
    const hookBody = { session_id: PERM, hook_event_name: "PermissionRequest", cwd: "/work/Docs", permission_mode: "default", tool_name: "Bash",
      tool_input: { command: c.command, ...(c.description ? { description: c.description } : {}) },
      transcript_path: "/t.jsonl", tool_use_id: `toolu_hidden00${i}` };
    const done = r.decide(hookBody);
    await until(() => r.server.hasPending(PERM));
    const st = (await r.env("state.get", {})).json.body.state;
    const a = st.agents.find((x: any) => x.ask === "permission");
    assert.deepEqual(err(await r.env("permission", { id: a.id, requestId: a.requestId, allow: true })), [409, "masked", null], `case ${i}`);
    assert.equal(r.server.hasPending(PERM), true, `case ${i}: the request still waits, nothing was allowed`);
    const deny = await r.env("permission", { id: a.id, requestId: a.requestId, allow: false });
    assert.equal(deny.status, 200, `case ${i}: ${deny.raw}`);
    await done;
  }
});

test("FIFO w katalogu sesji: 409 no-file w ≤ 1 s, także agent.get (brak zawieszenia na open)", async (t) => {
  const r = await rig(t);
  const t0 = Date.now();
  assert.deepEqual(err(await r.env("transcript.get", { id: `c:${FIFO}` })), [409, "transcript-unavailable", "no-file"]);
  const d = await r.env("agent.get", { id: `c:${FIFO}` });
  assert.equal(d.status, 200, d.raw);
  assert.deepEqual(d.json.body.agent.transcript, { available: false, reason: "no-file" });
  assert.ok(Date.now() - t0 <= 1000, `FIFO ${Date.now() - t0} ms`);
});

test("limity: 60 wywołań transcript.* na minutę na urządzenie; jedno czytanie naraz (429 busy z retryAfterMs)", async (t) => {
  // Czytanie, które wisi: sztuczne wstrzymanie wewnątrz czytania (zamiast FIFO, który już nie wisi).
  let release: () => void = () => undefined;
  const held = new Promise<void>((res) => { release = res; });
  let holding = true;
  const r = await rig(t, () => (holding ? held : Promise.resolve()));
  const pending = r.env("transcript.get", { id: `c:${LIVE}` });
  await sleep(150);
  const busy = await r.env("transcript.get", { id: `c:${LIVE}` });
  assert.deepEqual(err(busy), [429, "busy", null]);
  assert.equal(busy.json.retryAfterMs, 500);
  // Drugie urządzenie mieści się w limicie furtki (2), trzecie już nie.
  const d2 = await r.login();
  const pending2 = d2.env("transcript.get", { id: `c:${LIVE}` });
  await sleep(150);
  const d3 = await r.login();
  assert.deepEqual(err(await d3.env("transcript.get", { id: `c:${LIVE}` })), [429, "busy", null]);
  holding = false; release();
  assert.equal((await pending).status, 200);
  assert.equal((await pending2).status, 200);
  // Częstość: 60 w minucie; odmowa „busy” nie zużywa limitu, więc zużyte jest 1 (wstrzymane czytanie), 61. = 429 rate-limited.
  let ok = 0, limited: Res | null = null;
  for (let i = 0; i < 70 && !limited; i++) {
    const x = await r.env("transcript.item", { id: `c:${LIVE}`, item: "o0" });
    if (x.status === 429) limited = x; else ok++;
  }
  assert.equal(ok, 59);
  assert.equal(limited?.json.error, "rate-limited");
  assert.ok(limited!.json.retryAfterMs > 0);
});

test("prywatność: 30 zasianych sekretów i wstrzyknięcia nie wychodzą w żadnej odpowiedzi; log i audyt bez treści, sid i ścieżek", async (t) => {
  const r = await rig(t);
  const out: string[] = [];
  const keep = (x: Res) => { out.push(x.raw); return x; };
  keep(await r.env("state.get", {}));
  keep(await r.env("agent.get", { id: `c:${HOST}` }));
  keep(await r.env("history.get", { limit: 30 }));
  let page = keep(await r.env("transcript.get", { id: `c:${HOST}` })).json.body;
  const items: any[] = [...page.items];
  while (page.more) { page = keep(await r.env("transcript.get", { id: `c:${HOST}`, before: page.first })).json.body; items.push(...page.items); }
  for (const i of items) {
    if (i.t === "user" || i.t === "agent") keep(await r.env("transcript.item", { id: `c:${HOST}`, item: i.id }));
    if (i.t === "tools") for (const s of i.steps) if (s.ref) keep(await r.env("transcript.tool", { id: `c:${HOST}`, ref: s.ref }));
  }
  const all = out.join("\n");
  for (const s of r.h.secrets) assert.ok(!all.includes(s), "sekret w odpowiedzi");
  for (const m of INJECTED_MARKERS) assert.ok(!all.includes(m), `wstrzyknięcie ${m}`);
  assert.ok(all.includes(CANARIES[0]), "rozmowa w ogóle dotarła");
  await sleep(100);
  const auditText = readdirSync(join(r.root, "audit")).map((f) => readFileSync(join(r.root, "audit", f), "utf8")).join("\n");
  const logText = r.logs.join("\n");
  for (const text of [auditText, logText]) {
    for (const c of CANARIES) assert.ok(!text.includes(c), `kanarek ${c}`);
    for (const s of r.h.secrets) assert.ok(!text.includes(s));
    for (const m of INJECTED_MARKERS) assert.ok(!text.includes(m));
    assert.ok(!text.includes(HOST) && !text.includes(".jsonl") && !text.includes("c1."), "sid, ścieżka albo kursor w logu");
  }
  assert.ok(logText.includes("remote.transcript"));
});

test("wielki plik przez furtkę: 120 MB, ostatnia strona i strona ze środka ≤ 800 ms, koperta ≤ 48 KB", async (t) => {
  const r = await rig(t);
  // Furtka na fixturze `giant` z planu (120 MB); 200 MB mierzy transcript-reader.test.ts.
  const mb = Number(process.env.MO_TELEFON_GIANT_GATE_MB ?? 120);
  await giant(r.paths[LIVE]!, mb * 1024 * 1024);
  const t0 = performance.now();
  const last = await r.env("transcript.get", { id: `c:${LIVE}` });
  const ms = performance.now() - t0;
  assert.equal(last.status, 200);
  assert.ok(Buffer.byteLength(JSON.stringify(last.json.body)) <= 48 * 1024);
  let b = last.json.body;
  for (let i = 0; i < 30 && b.more; i++) b = (await r.env("transcript.get", { id: `c:${LIVE}`, before: b.first })).json.body;
  const t1 = performance.now();
  const mid = await r.env("transcript.get", { id: `c:${LIVE}`, before: b.first });
  const ms2 = performance.now() - t1;
  assert.equal(mid.status, 200);
  console.log(`[giant-gate] ${mb} MB: last ${ms.toFixed(0)} ms, earlier page ${ms2.toFixed(0)} ms, bytes ${Buffer.byteLength(last.raw)}`);
  assert.ok(ms <= 800 && ms2 <= 800);
});

test("G8: usługa produkuje kształty z k1-examples.json (transcript.get/tool/item, history.get, błędy)", async (t) => {
  const ex = JSON.parse(readFileSync(join(process.env.MC_DAEMON_ROOT ?? join(__dirname, "../.."), "src/remote/testing/k1-examples.json"), "utf8"));
  const r = await rig(t);
  const opt = new Set(["partial", "hidden", "cut", "images"]);
  const sub = (got: object, want: object, label: string) => {
    for (const k of Object.keys(want)) if (!opt.has(k)) assert.ok(k in got, `${label}: brak pola ${k}`);
    for (const k of Object.keys(got)) assert.ok(k in want || opt.has(k), `${label}: nadmiarowe pole ${k}`);
  };
  const tg = (await r.env("transcript.get", { id: `c:${LIVE}`, limit: 20 })).json.body;
  sub(tg, ex["transcript.get"].response, "transcript.get");
  sub(tg.session, ex["transcript.get"].response.session, "session");
  for (const want of ex["transcript.get"].response.items) {
    const got = tg.items.find((x: any) => x.t === want.t);
    if (got) sub(got, want, `element ${want.t}`);
  }
  const step = tg.items.flatMap((x: any) => (x.t === "tools" ? x.steps : [])).find((s: any) => s.ref);
  assert.ok(step, "jest krok z wynikiem");
  const tool = (await r.env("transcript.tool", { id: `c:${LIVE}`, ref: step.ref })).json.body;
  sub(tool, ex["transcript.tool"].response, "transcript.tool");
  sub(tool.output, ex["transcript.tool"].response.output, "output");
  const msg = tg.items.find((x: any) => x.t === "agent");
  sub((await r.env("transcript.item", { id: `c:${LIVE}`, item: msg.id })).json.body, ex["transcript.item"].response, "transcript.item");
  const hg = (await r.env("history.get", { limit: 10 })).json.body;
  sub(hg, ex["history.get"].response, "history.get");
  sub(hg.sessions[0], ex["history.get"].response.sessions[0], "history row");
  const codex = await r.env("transcript.get", { id: `c:${CODEX}` });
  assert.deepEqual([codex.status, codex.json.error, codex.json.reason], [409, "transcript-unavailable", "codex"]);
});
