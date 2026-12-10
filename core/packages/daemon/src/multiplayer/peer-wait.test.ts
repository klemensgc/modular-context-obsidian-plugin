/** Local routes that wait on the other Mac, against the app's limits: the app's client gives each of them more time
 *  than the service may wait on the other Mac there (plus the time the route spends on its own), so a silent other Mac
 *  ends in a true sentence ("can't be reached yet", "asleep"), never in "modularOS didn't answer". The app's limits are
 *  read from its client (`MultiplayerClient.swift`), the service's from `PEER_WAIT_ROUTES`. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import { join } from "node:path";
import { CLIENT_TIMEOUT_MS, OWN_PEER_TIMEOUT_MS, PEER_WAIT_MARGIN_MS, PEER_WAIT_ROUTES } from "./constants";
import { connectFailure, mayHaveReached, PeerClient, type ConnectTarget } from "./peer-client";
import { KeySigner } from "./signer";
import { listenLocal, startRig } from "./testing/harness";
import { pairNodes } from "./testing/flow-rig";
import { localApi, startPeopleRig } from "./testing/people";

function repoRoot(): string | null {
  const pkg = process.env.MC_DAEMON_ROOT;
  return pkg ? join(pkg, "..", "..", "..") : null;
}

/** The app's limits: every route, the longer one and the routes that get it. */
function appLimits(text: string): { short: number; long: number; routes: string[] } {
  const num = (name: string) => {
    const m = new RegExp(`static let ${name} = ([0-9_]+)`).exec(text);
    assert.ok(m, `the app's client names ${name}`);
    return Number(m[1].replace(/_/g, ""));
  };
  const list = /static let peerWaitRoutes: Set<String> = \[([^\]]*)\]/.exec(text);
  assert.ok(list, "the app's client lists the routes that wait on the other Mac");
  return { short: num("timeoutMs"), long: num("peerWaitTimeoutMs"), routes: [...list[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]) };
}

test("every local route that waits on the other Mac: the app waits longer than the service may wait there", (t) => {
  const repo = repoRoot();
  if (!repo) return t.skip("no MC_DAEMON_ROOT (run through npm run test)");
  const app = appLimits(readFileSync(join(repo, "apps/macos/Sources/MOCore/Multiplayer/MultiplayerClient.swift"), "utf8"));
  for (const r of app.routes) assert.ok(r in PEER_WAIT_ROUTES, `the app gives ${r} the longer limit, but the service does not list it`);
  for (const [route, wait] of Object.entries(PEER_WAIT_ROUTES)) {
    const client = app.routes.includes(route) ? app.long : app.short;
    assert.ok(wait + PEER_WAIT_MARGIN_MS <= client, `${route}: the service may wait ${wait} ms on the other Mac, the app gives up after ${client} ms`);
  }
  // A pairing message keeps the service's whole limit: a slow Mac still gets the invite at the first try.
  assert.equal(PEER_WAIT_ROUTES["POST peers/join"], CLIENT_TIMEOUT_MS);
});

test("the listed routes exist in the registry, and the own routes reach the other Mac with the short limit", async () => {
  const r = await startPeopleRig(["n"]);
  const api = await localApi(r, r.n.n);
  try {
    const all = new Set(api.routes.routes().map((x) => `${x.method} ${x.path}`));
    for (const route of Object.keys(PEER_WAIT_ROUTES)) assert.ok(all.has(route), `${route} is a registered route`);
  } finally { await api.close(); await r.close(); }

  // A Mac that takes the connection and never answers.
  const held: import("node:http").ServerResponse[] = [];
  const silent: Server = createServer((_req, res) => { held.push(res); });
  const port = await listenLocal(silent);
  const signer = KeySigner.generate();
  const client = new PeerClient({ signer, connect: () => ({ protocol: "http:", host: "127.0.0.1", port }) });
  try {
    for (const call of [() => client.ownAgents("https://mac.example.ts.net:8443", signer.publicJwk()),
      () => client.ownRevoke("https://mac.example.ts.net:8443", signer.publicJwk())]) {
      const t0 = Date.now();
      const res = await call();
      const took = Date.now() - t0;
      assert.equal(res.kind, "network");
      assert.ok(took >= OWN_PEER_TIMEOUT_MS - 50 && took < OWN_PEER_TIMEOUT_MS + 1_000, `ended after ${took} ms`);
    }
  } finally {
    for (const res of held) res.destroy();
    silent.closeAllConnections?.();
    await new Promise<void>((done) => silent.close(() => done()));
  }
});

// ── Why a delivery did not get through (etap 1): the cause the sender shows next to "it waits" ──

test("outgoing client: a refused connection is `connect`, an address that does not answer is `unreachable`, a 502 is `bad-gateway`; none of them may have reached", async () => {
  for (const code of ["ECONNREFUSED", "ECONNRESET", "EPIPE"]) assert.equal(connectFailure(code), "connect", code);
  for (const code of ["ETIMEDOUT", "EHOSTUNREACH", "ENETUNREACH", "ENOTFOUND", "EAI_AGAIN", "EHOSTDOWN", undefined]) assert.equal(connectFailure(code), "unreachable", String(code));
  const closed = createServer(() => undefined);
  const closedPort = await listenLocal(closed);
  await new Promise<void>((done) => closed.close(() => done()));
  const proxy = createServer((_req, res) => { res.writeHead(502); res.end(); });
  const proxyPort = await listenLocal(proxy);
  const signer = KeySigner.generate();
  const key = KeySigner.generate().publicJwk();
  try {
    const cases: [string, ConnectTarget, string][] = [
      ["nothing takes the port", { protocol: "http:", host: "127.0.0.1", port: closedPort }, "connect"],
      // TEST-NET-1 (RFC 5737) is never routed: no answer within the limit (or no route at all).
      ["the address does not answer", { protocol: "http:", host: "192.0.2.1", port: 9 }, "unreachable"],
      ["the proxy answers 502", { protocol: "http:", host: "127.0.0.1", port: proxyPort }, "bad-gateway"],
    ];
    for (const [name, target, why] of cases) {
      const client = new PeerClient({ signer, connect: () => target, timeoutMs: 300 });
      const r = await client.send("https://nora.example.ts.net", key, { message: {} });
      // An answer that came keeps its status and the protocol its headers said (here: none, a proxy's 502).
      assert.deepEqual({ kind: r.kind, why: (r as { why?: string }).why }, { kind: "network", why }, name);
      if (why === "bad-gateway") assert.deepEqual([(r as { status?: number }).status, r.protocol], [502, 1], name);
      else assert.equal("status" in r, false, name);
      assert.equal(mayHaveReached(r), false, name);
    }
  } finally { proxy.closeAllConnections?.(); await new Promise<void>((done) => proxy.close(() => done())); }
});

test("sender queue: the last failed try names the cause (502 and a refused connection → closed, no answer → offline), nothing is marked as reached, and it clears on delivery", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pairNodes(rig, a, b);
    const peerId = a.core.trust.byLogin(b.login)!.peerId;
    const client = a.core.client as unknown as { d: { connect?: (addr: string) => ConnectTarget; timeoutMs?: number } };
    const viaServe = client.d.connect!;
    const t = a.core.enqueueOutbound({ peerId, kind: "ask-person", quote: "Are you there?", attachment: null, returnTo: null });
    const read = () => a.core.store.getOutbound(t.id)!;
    const again = async () => { rig.clock.advance(6 * 60_000); await a.core.tick(); };

    // B's service does not listen: the stand-in for `tailscale serve` answers 502 (the Mac is awake, the app is closed).
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: false, selfAddress: b.address, displayName: "B" });
    await a.core.tick();
    assert.deepEqual([read().state, read().lastTry?.why, read().mayHaveReachedAt ?? null], ["waiting-for-peer", "closed", null], "502");
    assert.equal(read().lastTry?.at, rig.clock.now());

    // Nothing takes the port at that address (the entrance is closed).
    const closed = createServer(() => undefined);
    const closedPort = await listenLocal(closed);
    await new Promise<void>((done) => closed.close(() => done()));
    client.d.connect = () => ({ protocol: "http:", host: "127.0.0.1", port: closedPort });
    await again();
    assert.deepEqual([read().state, read().lastTry?.why, read().mayHaveReachedAt ?? null], ["waiting-for-peer", "closed", null], "refused");

    // The address does not answer at all (asleep, off the network).
    client.d.connect = () => ({ protocol: "http:", host: "192.0.2.1", port: 9 });
    client.d.timeoutMs = 300;
    await again();
    assert.deepEqual([read().state, read().lastTry?.why, read().mayHaveReachedAt ?? null], ["waiting-for-peer", "offline", null], "no answer");

    // Back: delivered, and the cause is gone.
    client.d.connect = viaServe;
    delete client.d.timeoutMs;
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 3, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login });
    await again();
    assert.deepEqual([read().state, read().lastTry ?? null], ["delivered", null]);
  } finally { await rig.close(); }
});
