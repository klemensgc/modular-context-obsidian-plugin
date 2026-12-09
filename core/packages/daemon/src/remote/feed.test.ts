/** WP-REMOTE (plan §8.4): długie odpytywanie — odpowiedź od razu przy innym rev, `unchanged` po czasie, zero pracy
 *  bez czekających, zerwanie przy rozłączeniu i odwołaniu, najwyżej 2 czekające na urządzenie, lease widza. */
import test from "node:test";
import assert from "node:assert/strict";
import { RemoteFeed, viewerIdOf } from "./feed";
import { RemoteCallError } from "./gate";
import type { SlimState } from "./slim";

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

function harness(tickMs = 10) {
  let rev = "aaaaaaaaaaaa";
  let computes = 0;
  const leases: string[] = [];
  const state = (): SlimState => ({ v: 1, rev, now: Date.now(), mac: { id: "mac_1", name: "Studio Mac" },
    counts: { needs: 0, working: 0, done: 0, idle: 0, hidden: 0 }, agents: [], queue: [] });
  const feed = new RemoteFeed({ compute: () => { computes++; return state(); }, lease: (v) => leases.push(v), tickMs });
  return { feed, leases, setRev: (r: string) => { rev = r; }, computes: () => computes };
}

test("inny rev albo waitMs 0 → stan od razu, bez timera", async () => {
  const h = harness();
  const r1 = await h.feed.wait({ deviceId: "dev_a", since: null, waitMs: 25_000 });
  assert.ok("state" in r1);
  const r2 = await h.feed.wait({ deviceId: "dev_a", since: "bbbbbbbbbbbb", waitMs: 25_000 });
  assert.ok("state" in r2 && r2.state.rev === "aaaaaaaaaaaa");
  const r3 = await h.feed.wait({ deviceId: "dev_a", since: "aaaaaaaaaaaa", waitMs: 0 });
  assert.ok("state" in r3);
  assert.equal(h.feed.ticking, false);
  assert.equal(h.feed.recomputes, 0);
});

test("ten sam rev: czeka; zmiana → stan; po czasie → unchanged; bez czekających zero przeliczeń", async () => {
  const h = harness();
  const p = h.feed.wait({ deviceId: "dev_a", since: "aaaaaaaaaaaa", waitMs: 5_000 });
  assert.equal(h.feed.waiting, 1);
  assert.equal(h.feed.ticking, true);
  await sleep(35);
  h.setRev("cccccccccccc");
  const r = await p;
  assert.ok("state" in r && r.state.rev === "cccccccccccc");
  assert.equal(h.feed.ticking, false, "timer zatrzymany po ostatnim czekającym");
  const u = await h.feed.wait({ deviceId: "dev_a", since: "cccccccccccc", waitMs: 40 });
  assert.deepEqual(u, { unchanged: true, rev: "cccccccccccc" });
  const n = h.feed.recomputes;
  await sleep(60);
  assert.equal(h.feed.recomputes, n, "bez czekających nic się nie liczy");
  assert.equal(h.feed.ticking, false);
});

test("rozłączenie klienta i odwołanie urządzenia przerywają czekanie", async () => {
  const h = harness();
  const ac = new AbortController();
  const p = h.feed.wait({ deviceId: "dev_a", since: "aaaaaaaaaaaa", waitMs: 20_000, signal: ac.signal });
  ac.abort();
  assert.deepEqual(await p, { unchanged: true, rev: "aaaaaaaaaaaa" });
  const q = h.feed.wait({ deviceId: "dev_b", since: "aaaaaaaaaaaa", waitMs: 20_000 });
  const other = h.feed.wait({ deviceId: "dev_c", since: "aaaaaaaaaaaa", waitMs: 30 });
  h.feed.dropDevice("dev_b");
  await assert.rejects(q, (e: unknown) => e instanceof RemoteCallError && e.status === 403 && e.code === "device-revoked");
  assert.deepEqual(await other, { unchanged: true, rev: "aaaaaaaaaaaa" }, "inne urządzenie bez zmian");
  const s = h.feed.wait({ deviceId: "dev_d", since: "aaaaaaaaaaaa", waitMs: 20_000 });
  h.feed.closeAll();
  assert.deepEqual(await s, { unchanged: true, rev: "aaaaaaaaaaaa" });
  assert.equal(h.feed.waiting, 0);
  assert.equal(h.feed.ticking, false);
});

test("trzecie żądanie tego samego urządzenia kończy najstarsze; lease widza r-<id> odnawiany", async () => {
  const h = harness();
  const order: number[] = [];
  const a = h.feed.wait({ deviceId: "dev_a", since: "aaaaaaaaaaaa", waitMs: 20_000 }).then((r) => { order.push(1); return r; });
  const b = h.feed.wait({ deviceId: "dev_a", since: "aaaaaaaaaaaa", waitMs: 20_000 }).then((r) => { order.push(2); return r; });
  assert.equal(h.feed.waiting, 2);
  const c = h.feed.wait({ deviceId: "dev_a", since: "aaaaaaaaaaaa", waitMs: 20_000 }).then((r) => { order.push(3); return r; });
  assert.deepEqual(await a, { unchanged: true, rev: "aaaaaaaaaaaa" });
  assert.equal(h.feed.waiting, 2);
  h.setRev("dddddddddddd");
  await Promise.all([b, c]);
  assert.deepEqual(order, [1, 2, 3]);
  assert.ok(h.leases.length >= 3);
  assert.ok(h.leases.every((v) => v === viewerIdOf("dev_a") && v === "r-dev_a"));
});
