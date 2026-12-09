/** Sejf 1A: tabela tras × wołający (kontrakt §4, §8) na prawdziwym serwerze tablicy z atrapą strażnika i nadzorcy. */
import test from "node:test";
import assert from "node:assert/strict";
import { moKeys, startLab, type Lab, type LabPeer } from "./testing/lab";

const REC = { id: "rec_00000000000000a1", name: "FAKE_TOKEN", value: "fake-value-not-a-secret" };

async function ready(t: { after(fn: () => unknown): void }, opts: Parameters<typeof startLab>[0] = {}): Promise<Lab> {
  const lab = await startLab(opts);
  t.after(() => lab.close());
  await lab.hello();
  await lab.catalog([REC]);
  await lab.grants([]);
  return lab;
}

test("tabela: każda trasa × człowiek / agent / nieustalony / nadzorca", async (t) => {
  const lab = await ready(t);
  const pub = moKeys().pub;
  const routes: { m: "GET" | "POST"; p: string; body?: unknown; want: Record<LabPeer, [number, string | null]> }[] = [
    { m: "GET", p: "/api/secrets/whoami", want: { human: [200, null], agentA: [200, null], agentA2: [200, null], agentB: [200, null], envAgent: [403, "peer-unknown"], unknown: [403, "peer-unknown"], supervisor: [403, "peer-unknown"], humanNoTty: [403, "peer-unknown"] } },
    { m: "GET", p: "/api/secrets/list", want: { human: [200, null], agentA: [200, null], agentA2: [200, null], agentB: [200, null], envAgent: [403, "peer-unknown"], unknown: [403, "peer-unknown"], supervisor: [403, "peer-unknown"], humanNoTty: [403, "peer-unknown"] } },
    { m: "GET", p: "/api/secrets/status", want: { human: [200, null], agentA: [200, null], agentA2: [200, null], agentB: [200, null], envAgent: [403, "peer-unknown"], unknown: [403, "peer-unknown"], supervisor: [403, "peer-unknown"], humanNoTty: [403, "peer-unknown"] } },
    { m: "GET", p: "/api/secrets/request?id=req_0000000000000000", want: { human: [404, "unknown-request"], agentA: [404, "unknown-request"], agentA2: [404, "unknown-request"], agentB: [404, "unknown-request"], envAgent: [403, "peer-unknown"], unknown: [403, "peer-unknown"], supervisor: [403, "peer-unknown"], humanNoTty: [403, "peer-unknown"] } },
    { m: "POST", p: "/api/secrets/cancel", body: { id: "req_0000000000000000" }, want: { human: [200, null], agentA: [200, null], agentA2: [200, null], agentB: [200, null], envAgent: [403, "peer-unknown"], unknown: [403, "peer-unknown"], supervisor: [403, "peer-unknown"], humanNoTty: [403, "peer-unknown"] } },
    { m: "POST", p: "/api/secrets/use", body: { refs: ["FAKE_TOKEN"], pub, mode: "env" }, want: { human: [403, "no-grant"], agentA: [403, "no-grant"], agentA2: [403, "no-grant"], agentB: [403, "no-grant"], envAgent: [403, "peer-unknown"], unknown: [403, "peer-unknown"], supervisor: [403, "peer-unknown"], humanNoTty: [403, "peer-unknown"] } },
    { m: "POST", p: "/api/secrets/revoke", body: { all: true }, want: { human: [200, null], agentA: [403, "agent-caller"], agentA2: [403, "agent-caller"], agentB: [403, "agent-caller"], envAgent: [403, "agent-caller"], unknown: [403, "peer-unknown"], supervisor: [200, null], humanNoTty: [200, null] } },
    { m: "GET", p: "/api/secrets/sync", want: { human: [403, "peer-unknown"], agentA: [403, "agent-caller"], agentA2: [403, "agent-caller"], agentB: [403, "agent-caller"], envAgent: [403, "agent-caller"], unknown: [403, "peer-unknown"], supervisor: [200, null], humanNoTty: [403, "peer-unknown"] } },
  ];
  for (const r of routes) {
    for (const [peer, [status, error]] of Object.entries(r.want) as [LabPeer, [number, string | null]][]) {
      const got = await lab.call(peer, r.m, r.p, r.body, r.p.endsWith("/sync") ? { "X-MO-Sync-Nonce": "AAECAwQFBgcICQoLDA0ODw" } : {});
      assert.equal(got.status, status, `${r.m} ${r.p} jako ${peer}: ${got.text}`);
      if (error) assert.equal(got.json.error, error, `${r.p} jako ${peer}`);
    }
  }
  // POST request jako ostatni (zakłada prośby)
  assert.equal((await lab.call("human", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"] })).status, 202);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"] })).status, 202);
  assert.equal((await lab.call("unknown", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"] })).json.error, "peer-unknown");
});

test("bez X-MC-Dock 403 tekstem; zła metoda 405; ciało: Content-Type, ≤16 KB, JSON", async (t) => {
  const lab = await ready(t);
  const r = await fetch(`http://127.0.0.1:${lab.port}/api/secrets/whoami`, { headers: { "X-Test-Peer": "agentA" } });
  assert.equal(r.status, 403);
  assert.equal(await r.text(), "Forbidden");
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/whoami", {})).status, 405);
  assert.equal((await lab.call("agentA", "GET", "/api/secrets/use")).status, 405);
  const big = await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["FAKE_TOKEN"], reason: "x".repeat(17_000) });
  assert.equal(big.json.error, "bad-request");
  const noCt = await fetch(`http://127.0.0.1:${lab.port}/api/secrets/request`, { method: "POST", headers: { "X-MC-Dock": "1", "X-Test-Peer": "agentA" }, body: "{}" });
  assert.equal(noCt.status, 400);
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: "short", mode: "env" })).json.error, "bad-request");
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/use", { refs: ["FAKE_TOKEN"], pub: moKeys().pub, mode: "file" })).json.error, "bad-request");
  assert.equal((await lab.call("agentA", "POST", "/api/secrets/request", { refs: ["NOT_THERE"] })).json.error, "not-available");
});

test("bez nadzorcy: stdin nieczytany, trasy 503 (nieustalony nadal 403)", async (t) => {
  const lab = await startLab({ supervised: false });
  t.after(() => lab.close());
  await lab.hello();
  await lab.catalog([REC]);
  assert.equal(lab.stdin.listenerCount("data"), 0);
  for (const p of ["/api/secrets/whoami", "/api/secrets/list", "/api/secrets/status"]) {
    const r = await lab.call("agentA", "GET", p);
    assert.deepEqual([r.status, r.json.error], [503, "vault-unavailable"]);
  }
  assert.equal((await lab.call("unknown", "GET", "/api/secrets/list")).json.error, "peer-unknown");
  assert.equal((await lab.call("supervisor", "GET", "/api/secrets/sync", undefined, { "X-MO-Sync-Nonce": "AAECAwQFBgcICQoLDA0ODw" })).status, 503);
});

test("sync: 409 bez hello, 400 zły nonce, MAC zgodny, `need` po starcie", async (t) => {
  const lab = await startLab();
  t.after(() => lab.close());
  assert.deepEqual((await lab.call("supervisor", "GET", "/api/secrets/sync", undefined, { "X-MO-Sync-Nonce": "AAECAwQFBgcICQoLDA0ODw" })).json, { ok: false, error: "no-hello" });
  await lab.hello();
  assert.equal((await lab.call("supervisor", "GET", "/api/secrets/sync", undefined, { "X-MO-Sync-Nonce": "short" })).json.error, "bad-nonce");
  const s = await lab.sync();
  assert.deepEqual(s.payload.need, ["catalog", "grants"]);
  assert.equal(s.payload.nonce, "AAECAwQFBgcICQoLDA0ODw");
  // drugie hello ignorowane: MAC nadal z pierwszego klucza
  await lab.frame({ t: "vault.hello", key: Buffer.alloc(32, 1).toString("base64url") });
  await lab.catalog([REC]); await lab.grants([]);
  assert.deepEqual((await lab.sync()).payload.need, []);
});
