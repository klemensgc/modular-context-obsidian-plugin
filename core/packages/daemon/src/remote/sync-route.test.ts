/** WP-REMOTE §5.3: GET /api/remote/sync na porcie tablicy (501 bez opcji, 503 bez supKey, 200 z poprawnym MAC,
 *  tylko nadzorca) i pole `remote` w GET /api/capabilities bez sekretów. Atrapy guarda (PeerGuard.fixed). */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockServerHooks } from "../core/dock-server";
import { PeerGuard, type PeerInfo } from "../core/peer-guard";
import { Remote } from "./remote";
import { syncMac } from "./authority";
import { freePort, makeDeviceKeys, makeState } from "./testing/fixtures";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const hooks = (): DockServerHooks => ({
  listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
  setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false,
});
const SUP: PeerInfo = { pid: 4242, kind: "human", supervisor: true };
const NONCE = "AAECAwQFBgcICQoLDA0ODw";

let lastPort = 0;
async function serve(t: { after(fn: () => unknown): void }, guard: PeerGuard, remote?: Remote) {
  const server = await startDockServer(0, hooks(), { peerGuard: guard, mode: "daemon", ...(remote ? { remote: remote.serverHooks } : {}) });
  t.after(() => server.close());
  lastPort = server.port;
  return (headers: Record<string, string> = { "X-MC-Dock": "1", "X-MO-Sync-Nonce": NONCE }, path = "/api/remote/sync") =>
    fetch(`http://127.0.0.1:${server.port}${path}`, { headers }).then(async (r) => ({ status: r.status, json: await r.json() as any }));
}

function remote(t: { after(fn: () => unknown): void }, port: number | null = null): Remote {
  const r = new Remote({ remotePort: port, auditDir: join(mkdtempSync(join(tmpdir(), "mc-remote-")), "audit"), supervisor: true });
  t.after(() => r.close());
  return r;
}

test("sync: 501 bez opcji remote (embedded), 503 bez supKey, 200 z MAC; zły nonce 400; bez X-MC-Dock 403", async (t) => {
  assert.deepEqual(await (await serve(t, PeerGuard.fixed(SUP)))(), { status: 501, json: { ok: false, error: "remote-unavailable" } });
  const rem = remote(t);
  const get = await serve(t, PeerGuard.fixed(SUP), rem);
  assert.deepEqual(await get(), { status: 503, json: { ok: false, error: "no-supervisor" } });
  const key = Buffer.alloc(32, 7);
  rem.accept({ t: "remote.hello", supKey: key });
  const ok = await get();
  assert.equal(ok.status, 200);
  assert.equal(ok.json.ok, true);
  assert.equal(ok.json.mac, syncMac(key, ok.json.payload));
  const p = JSON.parse(ok.json.payload);
  assert.equal(p.nonce, NONCE);
  assert.equal(p.v, 1);
  assert.equal(p.status.gate, "off");
  assert.deepEqual(p.ops, []);
  assert.equal((await get({ "X-MC-Dock": "1", "X-MO-Sync-Nonce": "short" })).json.error, "bad-nonce");
  assert.equal((await get({ "X-MC-Dock": "1" })).json.error, "bad-nonce");
  const noHeader = await fetch(`http://127.0.0.1:${lastPort}/api/remote/sync`, { headers: { "X-MO-Sync-Nonce": NONCE } });
  assert.equal(noHeader.status, 403);
  assert.equal(await noHeader.text(), "Forbidden");
});

test("sync tylko dla nadzorcy: agent 403 agent-caller; human bez supervisor 403; unknown (także lsof-error) 403", async (t) => {
  const rem = remote(t);
  rem.accept({ t: "remote.hello", supKey: Buffer.alloc(32, 1) });
  const cases: Array<[PeerInfo, string]> = [
    [{ pid: 1, kind: "agent", agent: "claude" }, "agent-caller"],
    [{ pid: 1, kind: "agent", agent: "codex", supervisor: true } as PeerInfo, "agent-caller"],
    [{ pid: 1, kind: "human" }, "peer-unknown"],
    [{ pid: 1, kind: "human", self: true }, "peer-unknown"],
    [{ pid: null, kind: "unknown", reason: "lsof-error" }, "peer-unknown"],
    [{ pid: null, kind: "unknown", reason: "timeout" }, "peer-unknown"],
    [{ pid: null, kind: "unknown", reason: "no-chain" }, "peer-unknown"],
  ];
  for (const [peer, error] of cases) {
    const x = await (await serve(t, PeerGuard.fixed(peer), rem))();
    assert.deepEqual(x, { status: 403, json: { ok: false, error } }, JSON.stringify(peer));
  }
  // Wstrzyknięta polityka „wszystko wolno” nie otwiera trasy nie-nadzorcy (druga linia obrony).
  const x = await (await serve(t, PeerGuard.fixed({ pid: 1, kind: "human" }, () => "allow"), rem))();
  assert.equal(x.status, 403);
});

test("capabilities.remote: {available, enabled, gate, port} bez sekretów; brak klucza w trybie embedded", async (t) => {
  const embedded = await serve(t, PeerGuard.fixed(SUP));
  const e = await embedded({}, "/api/capabilities");
  assert.equal("remote" in e.json, false);
  const port = await freePort();
  const rem = remote(t, port);
  const get = await serve(t, PeerGuard.fixed(SUP), rem);
  assert.deepEqual((await get({}, "/api/capabilities")).json.remote, { available: true, enabled: false, gate: "no-supervisor", port });
  const mac = await makeDeviceKeys();
  const st = makeState({ origin: `http://localhost:${port}`, macEcdh: mac.ecdhPub });
  rem.accept({ t: "remote.hello", supKey: Buffer.alloc(32, 1) });
  rem.accept({ t: "remote.state", n: 1, state: st, bad: false });
  await rem.gate.settled();
  const caps = await get({}, "/api/capabilities");
  assert.deepEqual(caps.json.remote, { available: true, enabled: true, gate: "listening", port });
  const text = JSON.stringify(caps.json);
  for (const s of [st.sessionKey!, st.account.password!.hash, Buffer.alloc(32, 1).toString("base64url")]) assert.equal(text.includes(s), false);
});
