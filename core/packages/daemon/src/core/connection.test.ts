import { test } from "node:test";
import { strict as assert } from "node:assert";
import { EventEmitter } from "node:events";
import type * as https from "node:https";
import { ClaudeConnectionMonitor, offlineFlag } from "./connection";

test("connection requires consecutive failures and closes one outage on recovery", () => {
  const m = new ClaudeConnectionMonitor();
  assert.equal(m.snapshot().online, null);
  m.record(true, 10);
  m.record(false, 20);
  assert.equal(m.snapshot().online, true);
  m.record(true, 30);
  m.record(false, 40);
  m.record(false, 50);
  m.record(false, 60);
  assert.deepEqual(m.snapshot().outages, [{ from: 40, to: null }]);
  m.record(true, 70);
  assert.equal(m.snapshot().online, true);
  assert.deepEqual(m.snapshot().outages, [{ from: 40, to: 70 }]);
  const copy = m.snapshot();
  copy.outages[0].from = 999;
  assert.equal(m.snapshot().outages[0].from, 40);
});

// ── K0-39a (WP1-A6): MC_DOCK_OFFLINE=1 — bez sondy sieci, `online: null` + `reason: "offline-flag"` ─────────────

type RequestFn = typeof https.request;
interface Call { url: string; method: string | undefined }

/** Atrapa `https.request`: zapisuje wywołanie, nie otwiera gniazda; `fail()` symuluje błąd połączenia. */
function fakeRequest(calls: Call[]) {
  const reqs: EventEmitter[] = [];
  const fn = ((url: string, opts: { method?: string }) => {
    calls.push({ url: String(url), method: opts?.method });
    const req = Object.assign(new EventEmitter(), { end() {}, destroy() {} });
    reqs.push(req);
    return req;
  }) as unknown as RequestFn;
  return { fn, fail: () => { for (const r of reqs) r.emit("error", new Error("ECONNREFUSED")); } };
}

const SHAPE_BEFORE_K0_39A = ["checkedAt", "online", "outages", "stalled", "target"];

test("offlineFlag: tylko MC_DOCK_OFFLINE=1", () => {
  assert.equal(offlineFlag({ MC_DOCK_OFFLINE: "1" }), true);
  for (const v of [undefined, "", "0", "true", "yes", " 1"]) assert.equal(offlineFlag({ MC_DOCK_OFFLINE: v }), false, String(v));
});

test("offline: start() nie woła request, stan online null + reason offline-flag (nie fałszywe offline)", () => {
  const calls: Call[] = [];
  const m = new ClaudeConnectionMonitor({ offline: true, request: fakeRequest(calls).fn });
  // stop() w finally: gdyby monitor jednak założył timer, nieudana asercja nie zostawi żywego setInterval.
  try {
    m.start();
    m.start();
    assert.deepEqual(calls, [], "zero żądań");
    const s = m.snapshot();
    assert.equal(s.online, null);
    assert.equal(s.reason, "offline-flag");
    assert.equal(s.checkedAt, 0, "nic nie sprawdzano");
    assert.equal(s.target, "api.anthropic.com");
    assert.deepEqual(s.outages, []);
    assert.deepEqual(m.health(), { online: null, target: "api.anthropic.com", checkedAt: 0, outages: [], reason: "offline-flag" });
    m.stop();
    m.start();
    assert.deepEqual(calls, [], "także po stop/start");
    assert.equal(m.snapshot().reason, "offline-flag");
  } finally { m.stop(); }
});

test("bez flagi: start() wysyła jeden HEAD do api.anthropic.com; kształt stanu jak przed K0-39a (bez reason)", () => {
  const calls: Call[] = [];
  const fake = fakeRequest(calls);
  const m = new ClaudeConnectionMonitor({ offline: false, request: fake.fn });
  assert.deepEqual(Object.keys(m.snapshot()).sort(), SHAPE_BEFORE_K0_39A);
  m.start();
  try {
    assert.deepEqual(calls, [{ url: "https://api.anthropic.com/", method: "HEAD" }]);
    fake.fail();
    const s = m.snapshot();
    assert.equal(s.online, null, "jedna porażka ≠ offline");
    assert.ok(s.checkedAt > 0);
    assert.ok(!("reason" in s), "bez flagi pola reason nie ma");
    assert.deepEqual(Object.keys(m.health()).sort(), ["checkedAt", "online", "outages", "target"]);
  } finally { m.stop(); }
});

test("domyślnie z process.env i bez wstrzykniętego request: licznik na http(s).request (jak --require w A5) — z flagą 0, bez flagi 1", () => {
  const calls: Call[] = [];
  const counted = fakeRequest(calls).fn;
  // Surowe moduły CJS (te same obiekty, które czyta bundel — jak `installSyncTripwire`): licznik zamiast prawdziwego
  // `request`/`get` (bez gniazda, bez DNS) na http i https, jak no-net.cjs w piaskownicy A5.
  const mods = [require("node:https"), require("node:http")] as Array<{ request: RequestFn; get: RequestFn }>;
  const saved = mods.map((mod) => ({ request: mod.request, get: mod.get }));
  const prev = process.env.MC_DOCK_OFFLINE;
  try {
    for (const mod of mods) { mod.request = counted; mod.get = counted; }
    assert.equal(mods[0]!.request, counted, "licznik założony");
    process.env.MC_DOCK_OFFLINE = "1";
    const off = new ClaudeConnectionMonitor();
    try {
      off.start();
      assert.deepEqual(calls, [], "MC_DOCK_OFFLINE=1: zero wywołań http(s).request");
      assert.equal(off.snapshot().reason, "offline-flag");
    } finally { off.stop(); }
    // Kontrola licznika: bez flagi ten sam monitor domyślny woła request raz (do atrapy, nie do sieci).
    delete process.env.MC_DOCK_OFFLINE;
    const on = new ClaudeConnectionMonitor();
    on.start();
    on.stop();
    assert.deepEqual(calls, [{ url: "https://api.anthropic.com/", method: "HEAD" }], "bez flagi: jeden HEAD (licznik działa)");
    assert.ok(!("reason" in on.snapshot()));
  } finally {
    mods.forEach((mod, i) => { mod.request = saved[i]!.request; mod.get = saved[i]!.get; });
    if (prev === undefined) delete process.env.MC_DOCK_OFFLINE; else process.env.MC_DOCK_OFFLINE = prev;
  }
});
