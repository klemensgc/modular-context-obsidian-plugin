/** Sprzątanie listy (16.11): gesty `POST /api/dismiss` i `POST /api/tidy` na prawdziwym serwerze tablicy — kody
 *  (400/501/403/404/409/200), guard agenta, `widget.tidy` w capabilities tylko przy hakach, flagi wiersza `stale`/`unseen`
 *  i `mine.rules` w GET /api/agents, progi z POST /api/settings {tidy}. Druga część: DockCore (atrapy źródeł) — schowanie
 *  trwałe po sessionId mimo restartu demona, powrót przy nowej aktywności, „Clear finished”, pusty terminal poza listą
 *  i bez pinezki. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { computeMine } from "./mine";
import { TIDY_DEFAULTS, TidyError } from "./tidy";
import { SessionStore } from "../session-store";
import { agent, baseFixture, coreFromFixture, transcript, VAULT, NOW } from "../testing/fixtures";

const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };
const SID = "abcdef12-3456-7890-abcd-ef1234567890";

function row(id: string, group: DockAgent["group"], over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: id.startsWith("c:") ? id.slice(2) : null, name: id, glyphSvg: "", group, kind: "interactive",
    detail: { kind: "decide", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"),
    active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, ...over } as DockAgent;
}

function baseHooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(), ...extra };
}

async function serve(t: { after(fn: () => void): void }, hooks: DockServerHooks, guard = PeerGuard.fixed("human")) {
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async (path: string) => (await fetch(base + path)).json() as Promise<any>;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  return { get, post };
}

test("trasy: kształt ciała 400, bez haków 501 (i bez widget.tidy), agent 403, stan 404/409, sukces 200", async (t) => {
  const old = await serve(t, baseHooks({ mineView: () => null }));
  assert.deepEqual(await old.post("/api/dismiss", { id: 7 }), { status: 400, body: { ok: false, error: "bad id" } });
  assert.deepEqual(await old.post("/api/dismiss", { id: "p:0:1" }), { status: 501, body: { ok: false, error: "dismiss unavailable" } });
  assert.deepEqual(await old.post("/api/tidy", { scope: "all" }), { status: 400, body: { ok: false, error: "bad scope" } });
  assert.deepEqual(await old.post("/api/tidy", { scope: "finished" }), { status: 501, body: { ok: false, error: "tidy unavailable" } });
  assert.equal((await old.get("/api/capabilities")).widget.tidy, undefined, "stary demon: brak klucza");

  const calls: string[] = [];
  const hooks = baseHooks({
    mineView: () => null,
    dismissAgent: async (id) => {
      calls.push(`dismiss ${id}`);
      if (id === "p:0:9") throw new TidyError(404, "unknown");
      if (id === "p:0:2") throw new TidyError(409, "pinned");
      if (id === "p:0:3") throw new TidyError(409, "working");
      return { id, sessionId: SID };
    },
    tidyAgents: async () => { calls.push("tidy"); return { hidden: 2, ids: ["p:0:1", `c:${SID}`], workflows: 1 }; },
  });
  const agentSrv = await serve(t, hooks, PeerGuard.fixed("agent"));
  assert.deepEqual(await agentSrv.post("/api/dismiss", { id: "p:0:1" }), { status: 403, body: { ok: false, error: "agent-caller" } });
  assert.deepEqual(await agentSrv.post("/api/tidy", { scope: "finished" }), { status: 403, body: { ok: false, error: "agent-caller" } });
  assert.deepEqual(calls, [], "odmowa guardu niczego nie wykonuje");
  const s = await serve(t, hooks);
  assert.deepEqual((await s.get("/api/capabilities")).widget.tidy, { dismiss: true, clearFinished: true });
  assert.deepEqual(await s.post("/api/dismiss", { id: "p:0:9" }), { status: 404, body: { ok: false, error: "unknown" } });
  assert.deepEqual(await s.post("/api/dismiss", { id: "p:0:2" }), { status: 409, body: { ok: false, error: "pinned" } });
  assert.deepEqual(await s.post("/api/dismiss", { id: "p:0:3" }), { status: 409, body: { ok: false, error: "working" } });
  assert.deepEqual(await s.post("/api/dismiss", { id: "p:0:1" }), { status: 200, body: { ok: true, id: "p:0:1", sessionId: SID } });
  assert.deepEqual(await s.post("/api/tidy", { scope: "finished" }),
    { status: 200, body: { ok: true, hidden: 2, ids: ["p:0:1", `c:${SID}`], workflows: 1 } });
});

test("GET /api/agents: mine.rules, tidyable, flagi wiersza stale/unseen (stary klient je pomija); bez rules — stary kształt", async (t) => {
  const rows = [row("p:0:1", "done", { sessionId: "11111111-1111-4111-8111-111111111111", lastActive: NOW - 1_000, detail: { kind: "done", text: "" } }),
    row(`c:${SID}`, "needs", { ageMs: 13 * 3_600_000, lastActive: NOW - 13 * 3_600_000 })];
  const s = await serve(t, baseHooks({ listAgents: () => rows,
    mineView: (r) => computeMine(r, { now: NOW, rules: { ...TIDY_DEFAULTS }, flags: () => ({ pinned: false, bell: false }) }) }));
  const a = await s.get("/api/agents?monitor=1");
  assert.deepEqual(a.mine.rules, TIDY_DEFAULTS);
  assert.deepEqual([a.mine.tidyable, a.mine.stale, a.mine.unseen, a.mine.othersWaiting], [1, [`c:${SID}`], ["p:0:1"], []]);
  const byId = Object.fromEntries(a.agents.map((x: any) => [x.id, x]));
  assert.deepEqual([byId["p:0:1"].unseen, byId["p:0:1"].stale, byId[`c:${SID}`].stale, byId[`c:${SID}`].unseen], [true, undefined, true, undefined]);
  const old = await serve(t, baseHooks({ listAgents: () => rows,
    mineView: (r) => computeMine(r, { now: NOW, hideAfterMs: 0, flags: () => ({ pinned: false, bell: false }) }) }));
  const b = await old.get("/api/agents?monitor=1");
  assert.equal("rules" in b.mine, false);
  assert.equal(b.agents.some((x: any) => "stale" in x || "unseen" in x), false);
});

// ── DockCore ─────────────────────────────────────────────────────────────────────────────────────

const A = "aaaaaaaa-1111-4222-8333-000000000001";
const B = "aaaaaaaa-1111-4222-8333-000000000002";
const C = "aaaaaaaa-1111-4222-8333-000000000003";
const E = "aaaaaaaa-1111-4222-8333-000000000005";

function fixture() {
  const working = { status: "working" as const, reason: null, lastActivityAt: NOW - 1_000, stateChangedAt: NOW - 1_000 };
  return baseFixture("tidy", {
    master: { judge: false, nudges: false },
    claude: [agent({ sessionId: C, kind: "background", status: "idle", state: "done", cwd: VAULT }),
      agent({ sessionId: E, kind: "interactive", status: "idle", cwd: VAULT, pid: 105 })],
    transcripts: {
      [A]: transcript({ mtime: NOW - 2_000, lastTool: "Edit a.ts", turns: 2, lastEvent: "tool", lastUserAt: NOW - 60_000 }),
      [B]: transcript({ mtime: NOW - 120_000, lastAssistant: "Gotowe.", turns: 2, lastEvent: "assistant-text" }),
      [C]: transcript({ mtime: NOW - 120_000, lastAssistant: "Gotowe.", turns: 2, lastEvent: "assistant-text" }),
    },
    views: [{ viewNo: 1, active: 1, sessions: [
      { id: 1, pid: 101, cwd: VAULT, name: "agent A", tracker: working, claudeSessionId: A, tab: { id: "main", name: "Main", order: 0 } },
      { id: 2, pid: 102, cwd: VAULT, name: "agent B", claudeSessionId: B, tab: { id: "main", name: "Main", order: 0 } },
      // Pusty terminal: claude czeka na pierwszy prompt (sesja bez tury).
      { id: 5, pid: 105, cwd: VAULT, name: "vault · terminal", claudeSessionId: E, tab: { id: "t_aaaaaaa1", name: "Empty", order: 1 } },
    ] }],
  });
}

test("DockCore: dismiss chowa wiersz, schowanie przeżywa restart demona (tidy.json po sessionId), wraca przy nowej pracy", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mo-tidy-core-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false };
  const persistence = { load: async () => ({ ...stored }), save: async (f: Record<string, unknown>) => { Object.assign(stored, JSON.parse(JSON.stringify(f))); } };
  const fx = fixture();
  const { core } = await coreFromFixture(fx, { persistence, r3StateDir: join(dir, "r3") });
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => { server.close(); core.stop(); });
  const base = `http://127.0.0.1:${server.port}`;
  const get = async () => (await (await fetch(`${base}/api/agents?monitor=1`)).json()) as any;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  const a0 = await get();
  const id = (sid: string) => a0.agents.find((r: any) => r.sessionId === sid).id;
  const [idA, idB, idE] = [id(A), id(B), id(E)];
  assert.equal(a0.agents.find((r: any) => r.id === idE).detail.kind, "start", "atrapa: terminal bez tury");
  assert.deepEqual(new Set(a0.mine.visible), new Set([idA, idB]), "pusty terminal poza listą");
  assert.deepEqual(a0.mine.others, [`c:${C}`]);
  assert.equal(a0.tabs.find((x: any) => x.id === "t_aaaaaaa1").open, 0, "tab z samym pustym terminalem: licznik 0");
  assert.deepEqual(await post("/api/pin", { id: idE, pinned: true }), { status: 409, body: { ok: false, error: "empty" } });
  assert.deepEqual(await post("/api/dismiss", { id: idE }), { status: 404, body: { ok: false, error: "unknown" } });
  assert.deepEqual(await post("/api/dismiss", { id: idA }), { status: 409, body: { ok: false, error: "working" } });
  // Przypięty nie daje się schować.
  assert.equal((await post("/api/pin", { id: `c:${C}`, pinned: true })).status, 200);
  assert.deepEqual(await post("/api/dismiss", { id: `c:${C}` }), { status: 409, body: { ok: false, error: "pinned" } });
  assert.equal((await post("/api/pin", { id: `c:${C}`, pinned: false })).status, 200);
  // Schowanie B (skończył): znika z listy głównej i z Recent; plik księgi trzyma sessionId.
  assert.deepEqual(await post("/api/dismiss", { id: idB }), { status: 200, body: { ok: true, id: idB, sessionId: B } });
  const a1 = await get();
  assert.equal([...a1.mine.visible, ...a1.mine.others].includes(idB), false);
  await (core as unknown as { tidyBook: { flush(): Promise<void> } }).tidyBook.flush();
  assert.deepEqual(Object.keys(JSON.parse(await readFile(join(dir, "r3", "tidy.json"), "utf8")).dismissed), [B]);
  core.stop();
  // Restart demona: nowe DockCore z tym samym katalogiem stanu — B dalej schowany.
  fx.now = NOW + 60_000;
  const { core: core2 } = await coreFromFixture(fx, { persistence, r3StateDir: join(dir, "r3") });
  const server2 = await startDockServer(0, core2, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => { server2.close(); core2.stop(); });
  const get2 = async () => (await (await fetch(`http://127.0.0.1:${server2.port}/api/agents?monitor=1`)).json()) as any;
  const a2 = await get2();
  assert.equal([...a2.mine.visible, ...a2.mine.others].includes(idB), false, "schowanie przeżywa restart");
  // Sama zmiana mtime transkryptu (bez tury) nie przywraca.
  fx.transcripts[B] = { ...fx.transcripts[B]!, mtime: NOW + 50_000 };
  assert.equal((await get2()).mine.visible.includes(idB), false);
  // Nowa praca: B pracuje → wraca na listę główną, a po końcu tury zostaje (schowanie zdjęte).
  fx.claude.push(agent({ sessionId: B, kind: "interactive", status: "busy", state: "working", cwd: VAULT, pid: 102 }));
  assert.equal((await get2()).mine.visible.includes(idB), true, "nowa aktywność → wraca sam");
  fx.claude = fx.claude.filter((x) => x.sessionId !== B);
  fx.transcripts[B] = transcript({ mtime: NOW + 190_000, lastAssistant: "Znowu gotowe.", turns: 3, lastEvent: "assistant-text" });
  fx.now = NOW + 200_000;   // tura 140 s (≥ próg krótkiej tury) → `done`
  const a3 = await get2();
  assert.equal(a3.mine.visible.includes(idB), true);
  assert.equal((core2 as unknown as { tidyBook: { isDismissed(s: string): boolean } }).tidyBook.isDismissed(B), false,
    "schowanie zdjęte z księgi (po końcu tury nie wraca do ukrycia)");
});

test("DockCore: POST /api/tidy chowa skończonych i bezczynnych (także nieobejrzanych), zostawia pracującego; progi z POST /api/settings {tidy}", async (t) => {
  const stored: Record<string, unknown> = { dockJudge: false, dockNudges: false };
  const persistence = { load: async () => ({ ...stored }), save: async (f: Record<string, unknown>) => { Object.assign(stored, JSON.parse(JSON.stringify(f))); } };
  const { core } = await coreFromFixture(fixture(), { persistence });
  const server = await startDockServer(0, core, { peerGuard: PeerGuard.fixed("human") });
  t.after(() => { server.close(); core.stop(); });
  const base = `http://127.0.0.1:${server.port}`;
  const get = async () => (await (await fetch(`${base}/api/agents?monitor=1`)).json()) as any;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  const a0 = await get();
  const idA = a0.agents.find((r: any) => r.sessionId === A).id, idB = a0.agents.find((r: any) => r.sessionId === B).id;
  assert.equal(a0.mine.tidyable, 2, "B (skończył) i C (tło)");
  const r = await post("/api/tidy", { scope: "finished" });
  assert.equal(r.status, 200);
  assert.deepEqual(new Set(r.body.ids), new Set([idB, `c:${C}`]));
  assert.equal(r.body.hidden, 2);
  const a1 = await get();
  assert.deepEqual([a1.mine.visible, a1.mine.others, a1.mine.tidyable], [[idA], [], 0]);
  // Progi bez kodu: POST /api/settings {tidy} (zła wartość = 400 z nazwą pola), zapis w dockTidy, null = domyślna.
  assert.deepEqual(await post("/api/settings", { tidy: { idleMs: 5 } }), { status: 400, body: { ok: false, error: "bad tidy.idleMs" } });
  assert.equal((await post("/api/settings", { tidy: { idleMs: 600_000, recentMax: 4 } })).status, 200);
  assert.deepEqual(stored.dockTidy, { idleMs: 600_000, recentMax: 4 });
  const a2 = await get();
  assert.deepEqual([a2.mine.rules.idleMs, a2.mine.rules.recentMax, a2.mine.hideAfterMs, a2.settings.tidy],
    [600_000, 4, 600_000, { idleMs: 600_000, recentMax: 4 }]);
  assert.equal((await post("/api/settings", { tidy: { idleMs: null } })).status, 200);
  assert.deepEqual(stored.dockTidy, { recentMax: 4 });
});
