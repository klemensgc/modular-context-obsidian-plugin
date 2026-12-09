/** „Hide” przy wcięciu → `POST /api/agents/mute`: wyciszona sesja nie gra dźwięku alarmu i nie dostaje banera, nieukryta
 *  gra jak dotąd; wyciszenie niczego nie odpowiada za człowieka i kończy się z sesją. Trasa tylko dla procesu aplikacji
 *  (nadzorcy): agent i zwykły klient dostają 403. DockCore na fixture'ach (bez procesów, sieci i HOME), dźwięk = licznik. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard, defaultPeerPolicy, type PeerInfo } from "./peer-guard";
import { MUTE_GRACE_MS, MUTE_MAX, SessionMutes } from "./session-mute";
import { NOW, r3Rig, rowId, SID, wfRun } from "../testing/r3-c1-rig";

const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };
const APP: PeerInfo = { pid: 4242, kind: "human", supervisor: true };

async function serve(t: { after(fn: () => void): void }, hooks: DockServerHooks, peer: PeerInfo | "agent" | "human" = APP) {
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed(peer) });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async (path: string) => (await fetch(base + path)).json() as Promise<any>;
  const post = async (path: string, body: unknown) => {
    const r = await fetch(base + path, { method: "POST", headers: JSON_HEADERS, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  return { get, post };
}

/** Pełna tura sesji n (praca → koniec po 90 s) z odczytami wierszy po drodze. */
async function longTurn(r: Awaited<ReturnType<typeof r3Rig>>, get: (p: string) => Promise<any>, n: number, at: number) {
  r.work(n, at);
  await get("/api/agents?monitor=1");
  r.finish(n, at + 90_000);
  await get("/api/agents?monitor=1");
}

test("mute: ukryty obserwowany i ukryty z workflowem nie grają ani nie dostają banera; nieukryty gra jak dotąd", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }, { n: 3 }]);
  const { get, post } = await serve(t, r.core);
  await get("/api/agents?monitor=1");
  for (const n of [1, 2, 3]) await r.core.setPin(rowId(n), { bell: true });
  r.runs(3, [wfRun("wf_mute0003")]);
  await get("/api/agents?monitor=1");
  for (const n of [1, 3]) {
    const m = await post("/api/agents/mute", { sessionId: SID(n), on: true });
    assert.deepEqual([m.status, m.body], [200, { ok: true, sessionId: SID(n), muted: true }]);
  }
  const banner = (n: number) => (r.core as unknown as { interruptSourceFor(sid: string): { bell: boolean } }).interruptSourceFor(SID(n)).bell;
  assert.equal(banner(1), false, "ukryty obserwowany: bez banera");
  assert.equal(banner(3), false, "ukryty z workflowem: bez banera");
  assert.equal(banner(2), true, "nieukryty: baner jak dotąd");
  await longTurn(r, get, 1, NOW + 1_000);
  await longTurn(r, get, 3, NOW + 1_000);
  assert.equal(r.sounds, 0, "ukryci nie grają");
  const quiet = (await get("/api/agents?monitor=1")).alarms.filter((a: any) => !a.quiet).map((a: any) => a.id);
  assert.deepEqual(quiet, [], "wpis ukrytego obserwowanego jest cichy");
  await longTurn(r, get, 2, NOW + 1_000);
  assert.equal(r.sounds, 1, "nieukryty gra");
  // Odciszenie („Show”): ta sama sesja znowu gra.
  assert.equal((await post("/api/agents/mute", { sessionId: SID(1), on: false })).status, 200);
  assert.equal(banner(1), true);
  await longTurn(r, get, 1, NOW + 200_000);
  assert.equal(r.sounds, 2);
});

test("mute nie odpowiada za człowieka: pytanie czeka dalej, wiersz nie zmienia grupy, nic nie idzie do terminala", async (t) => {
  const r = await r3Rig(t, [{ n: 1, working: true }]);
  const { get, post } = await serve(t, r.core);
  await get("/api/agents?monitor=1");
  r.finish(1, NOW + 90_000, { ask: true });
  const before = (await get("/api/agents?monitor=1")).agents.find((a: any) => a.sessionId === SID(1));
  assert.equal(before.group, "needs");
  const keys = ((r.host as unknown as { keys?: unknown[] }).keys?.length ?? 0);
  assert.equal((await post("/api/agents/mute", { sessionId: SID(1), on: true })).status, 200);
  const after = (await get("/api/agents?monitor=1")).agents.find((a: any) => a.sessionId === SID(1));
  assert.equal(after.group, "needs", "pytanie dalej czeka");
  assert.deepEqual(after.detail, before.detail);
  assert.equal(((r.host as unknown as { keys?: unknown[] }).keys?.length ?? 0), keys, "żadnego klawisza do terminala");
  assert.ok(!r.logs.some(([e]) => e === "respond" || e === "answer" || e === "permission"), "żadnej odpowiedzi");
});

test("mute: tylko proces aplikacji (agent → 403 agent-caller, inny klient → 403 peer-unknown); kody 400, 404, 501", async (t) => {
  const r = await r3Rig(t, [{ n: 1 }]);
  await r.core.listAgents();
  const agent = await serve(t, r.core, "agent");
  assert.deepEqual((await agent.post("/api/agents/mute", { sessionId: SID(1), on: true })).body, { ok: false, error: "agent-caller" });
  const human = await serve(t, r.core, "human");
  assert.deepEqual((await human.post("/api/agents/mute", { sessionId: SID(1), on: true })).body, { ok: false, error: "peer-unknown" });
  assert.equal(r.core.r3.mutes.has(SID(1)), false, "odmowa niczego nie wycisza");
  assert.equal(defaultPeerPolicy("/api/agents/mute", { pid: null, kind: "unknown", reason: "lsof-error" }, {}), "peer-unknown");
  const app = await serve(t, r.core);
  for (const [body, status, error] of [
    [{ sessionId: "", on: true }, 400, "bad sessionId"],
    [{ sessionId: "zła sesja", on: true }, 400, "bad sessionId"],
    [{ sessionId: SID(1), on: "yes" }, 400, "bad on"],
    [{ sessionId: SID(9), on: true }, 404, "unknown"],
  ] as const) {
    const res = await app.post("/api/agents/mute", body);
    assert.deepEqual([res.status, res.body], [status, { ok: false, error }], JSON.stringify(body));
  }
  // Odciszenie nieznanej sesji jest dozwolone (idempotentne).
  assert.equal((await app.post("/api/agents/mute", { sessionId: SID(9), on: false })).status, 200);
  const old = await serve(t, { listAgents: () => [] } as unknown as DockServerHooks);
  assert.deepEqual((await old.post("/api/agents/mute", { sessionId: SID(1), on: true })).body, { ok: false, error: "mute unavailable" });
});

test("SessionMutes: koniec z sesją (zamknięta od razu, nieobecna po karencji), limit, autoQuiet łączy wyciszenie z C2", async (t) => {
  let now = 1_000;
  const m = new SessionMutes(() => now);
  assert.equal(m.set("s1", true), true);
  assert.equal(m.set("s2", true), true);
  m.observe([{ sessionId: "s1" }, { sessionId: "s2", closed: true }]);
  assert.deepEqual(m.list(), ["s1"], "zamknięta sesja traci wyciszenie od razu");
  now += MUTE_GRACE_MS - 1;
  m.observe([]);
  assert.equal(m.has("s1"), true, "chwilowy brak wiersza nie zdejmuje");
  now += 2;
  m.observe([]);
  assert.equal(m.has("s1"), false, "dłuższy brak — tak");
  for (let i = 0; i < MUTE_MAX; i++) assert.equal(m.set(`x${i}`, true), true);
  assert.equal(m.set("over", true), false);
  assert.equal(m.set("x0", true), true, "ponowne wyciszenie tej samej sesji mieści się w limicie");
  const r = await r3Rig(t, [{ n: 1 }]);
  r.core.r3.autoQuiet = (sid) => sid === "c2";
  r.core.r3.mutes.set("hidden", true);
  assert.deepEqual(["c2", "hidden", "other"].map((s) => r.core.r3.autoQuiet(s)), [true, true, false]);
});
