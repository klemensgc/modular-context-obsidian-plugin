/** Odwołanie albo wylogowanie urządzenia w trakcie wywołania: furtka przerywa jego `signal` i po wykonaniu sprawdza
 *  żeton jeszcze raz, więc odwołany telefon nie dostaje wyniku (dotyczy każdego rodzaju, także planu Glauki). */
import test from "node:test";
import assert from "node:assert/strict";
import { installRemoteApi } from "./api";
import type { RemoteCoreApi } from "../dock-core";
import { makeRig, makeDeviceKeys, envelope } from "./testing/gate-rig";
import type { RemoteState } from "./state-schema";

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

test("Revoke during glauka.ask aborts the plan and the revoked phone gets no reply", async (t) => {
  const clock = { now: Date.now() };
  const r = await makeRig(t, clock);
  let release!: () => void;
  let planSignal: AbortSignal | null = null;
  let planCalled = false;
  const fakeGlauka = {
    ready: () => true,
    plan: async (_m: string, cid: string, signal: AbortSignal) => {
      planCalled = true; planSignal = signal;
      await new Promise<void>((res) => { release = res; });
      return { reply: "x", glauka: { conversationId: cid, lang: "en", say: "Deck is refactoring the billing module.", points: ["Billing tests: 3 failing"] } } as never;
    },
    draft: () => null, mark: () => null, send: async () => ({ status: 200, body: {} }), discard: async () => ({ status: 200, body: {} }),
    card: async () => null, work: async () => [], brief: async () => "", lang: () => "en" as const,
  };
  const core = { agents: () => ({ now: clock.now, agents: [] }), glauka: () => fakeGlauka, viewerLease: () => undefined, inputStatus: () => null } as unknown as RemoteCoreApi;
  const api = installRemoteApi({ gate: r.gate, authority: r.authority, core: () => core, feedTickMs: 20 });
  t.after(() => api.close());
  const keys = await makeDeviceKeys();
  const l = await r.login(keys);
  assert.equal(l.status, 200);
  const dev = l.json.device.id as string, sess = l.json.session.token as string;
  const pending = r.post("/r/api/call", await envelope(keys, { dev, sess, seq: 1, ts: clock.now, kind: "glauka.ask", body: { text: "What is Deck doing?" } }));
  for (let i = 0; i < 100 && !planCalled; i++) await sleep(10);
  assert.ok(planCalled, "plan called");
  await r.revoke(dev);
  assert.equal(planSignal!.aborted, true, "Revoke aborts the running plan");
  release();
  const res = await pending;
  assert.deepEqual([res.status, res.json?.error, res.json?.body], [403, "device-revoked", undefined]);
});

/** Furtka z jednym wolnym rodzajem (`test.slow`): handler czeka na zwolnienie i zwraca treść. */
async function slowRig(t: { after(fn: () => unknown): void }) {
  const clock = { now: Date.now() };
  const r = await makeRig(t, clock);
  let release!: () => void;
  let signal: AbortSignal | null = null;
  let started = false;
  r.gate.registerKind("test.slow", async (c) => {
    started = true; signal = c.signal;
    await new Promise<void>((res) => { release = res; });
    return { secret: "content for the phone" };
  });
  const keys = await makeDeviceKeys();
  const l = await r.login(keys);
  assert.equal(l.status, 200);
  const dev = l.json.device.id as string, sess = l.json.session.token as string;
  const start = async (seq: number) => {
    const p = r.post("/r/api/call", await envelope(keys, { dev, sess, seq, ts: clock.now, kind: "test.slow" }));
    for (let i = 0; i < 100 && !started; i++) await sleep(10);
    assert.ok(started, "handler started");
    started = false;
    return { p }; // w obiekcie: `await start()` nie może czekać na samą odpowiedź

  };
  return { r, clock, keys, dev, sess, start, release: () => release(), signal: () => signal };
}

test("any kind: Revoke while the handler runs refuses the result", async (t) => {
  const x = await slowRig(t);
  const { p } = await x.start(1);
  await x.r.revoke(x.dev);
  assert.equal(x.signal()!.aborted, true);
  x.release();
  const res = await p;
  assert.deepEqual([res.status, res.json?.error, res.json?.body], [403, "device-revoked", undefined]);
});

test("any kind: sign-out from another call while the handler runs refuses the result", async (t) => {
  const x = await slowRig(t);
  const { p } = await x.start(1);
  x.clock.now += 1500;
  const out = await x.r.post("/r/api/call", await envelope(x.keys, { dev: x.dev, sess: x.sess, seq: 2, ts: x.clock.now, kind: "session.signout" }));
  assert.equal(out.status, 200, "signout ok");
  assert.equal(x.signal()!.aborted, true, "sign-out aborts the running call");
  x.release();
  const res = await p;
  assert.deepEqual([res.status, res.json?.error, res.json?.body], [401, "no-session", undefined]);
});

test("any kind: a state change that keeps the device valid does not touch the call", async (t) => {
  const x = await slowRig(t);
  const { p } = await x.start(1);
  const st = structuredClone(x.r.authority.state!) as RemoteState;
  st.devices.find((d) => d.id === x.dev)!.name = "Renamed Phone";
  x.r.authority.setState(st);
  await x.r.gate.settled();
  assert.equal(x.signal()!.aborted, false);
  x.release();
  const res = await p;
  assert.deepEqual([res.status, res.json?.body], [200, { secret: "content for the phone" }]);
});
