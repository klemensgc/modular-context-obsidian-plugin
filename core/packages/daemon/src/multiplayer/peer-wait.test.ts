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
import { PeerClient } from "./peer-client";
import { KeySigner } from "./signer";
import { listenLocal } from "./testing/harness";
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
