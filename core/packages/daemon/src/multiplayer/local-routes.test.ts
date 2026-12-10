/** Multiplayer local routes on the board port: feature off = 404, human only (agent and unknown 403), X-MC-Dock,
 *  pairing through the routes, settings. Uses the real board server with a fixed peer guard. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { request } from "node:http";
import { join } from "node:path";
import { PeerGuard, multiplayerPeerVerdict, type PeerInfo } from "../core/peer-guard";
import type { FlowHost } from "./host";
import { LocalRoutes } from "./local-routes";
import { MultiplayerStore } from "./store";
import { listenLocal, startRig } from "./testing/harness";
import { createServer, type Server } from "node:http";
import { KeySigner } from "./signer";
import type { InboundTask } from "./types";
import { APP, delivered, pairNodes, pump, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { AGENT, journalOf, localApi, NOT_APP, peerAt, startPeopleRig, UNKNOWN, type Api } from "./testing/people";

function call(port: number, method: string, path: string, body?: unknown, headers: Record<string, string> = {}): Promise<{ status: number; json: any }> {
  return new Promise((resolve, reject) => {
    const b = body === undefined ? "" : JSON.stringify(body);
    const req = request({ host: "127.0.0.1", port, method, path, agent: false,
      headers: { host: `127.0.0.1:${port}`, "content-length": String(Buffer.byteLength(b)), ...(method === "POST" ? { "x-mc-dock": "1", "content-type": "application/json" } : {}), ...headers } }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => { const t = Buffer.concat(c).toString("utf8"); let json: any = null; try { json = JSON.parse(t); } catch { json = t; } resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(b);
  });
}

/** Minimal board stand-in: only the multiplayer prefix, guard identity switchable per test. */
async function board(routes: LocalRoutes, who: { peer: PeerInfo }): Promise<{ server: Server; port: number }> {
  const guard = new PeerGuard({ identify: async () => ({ ...who.peer }) });
  const s = createServer((req, res) => {
    const url = new URL(req.url ?? "/", "http://127.0.0.1");
    void routes.handle(req, res, url, (r) => guard.identify(r));
  });
  return { server: s, port: await listenLocal(s) };
}

test("verdict: human only; agent and unknown refused; human-or-agent opens agents only", () => {
  assert.equal(multiplayerPeerVerdict("human", { pid: 1, kind: "human" }), "allow");
  assert.equal(multiplayerPeerVerdict("human", { pid: 1, kind: "agent", agent: "claude" }), "agent-caller");
  assert.equal(multiplayerPeerVerdict("human", { pid: null, kind: "unknown", reason: "lsof-error" }), "peer-unknown");
  assert.equal(multiplayerPeerVerdict("human", { pid: null, kind: "human", remote: { device: "d" } }), "peer-unknown");
  assert.equal(multiplayerPeerVerdict("human-or-agent", { pid: 1, kind: "agent", agent: "codex" }), "allow");
  assert.equal(multiplayerPeerVerdict("human-or-agent", { pid: null, kind: "unknown", reason: "timeout" }), "peer-unknown");
});

test("routes: 404 when off; status, invite, accept, pause through routes; agents and unknown callers get 403", async () => {
  const rig = await startRig(["a", "b"], undefined, { enable: false });
  const who = { peer: { pid: 7, kind: "human" } as PeerInfo };
  const sa = await board(new LocalRoutes(rig.nodes.a.core, rig.clock.now), who);
  const sb = await board(new LocalRoutes(rig.nodes.b.core, rig.clock.now), who);
  try {
    assert.equal((await call(sa.port, "GET", "/api/multiplayer/status")).status, 404);
    for (const [n, name] of [[1, "a"], [1, "b"]] as const) {
      const node = rig.nodes[name];
      await node.core.acceptFrame({ t: "multiplayer.state", v: 1, n, enabled: true, selfAddress: node.address, displayName: name.toUpperCase() });
    }
    const st = await call(sa.port, "GET", "/api/multiplayer/status");
    assert.equal(st.status, 200);
    assert.equal(st.json.enabled, true);
    assert.equal(st.json.listening, true);
    assert.match(st.json.words, /·/);
    assert.equal((await call(sa.port, "GET", "/api/multiplayer/inbox")).status, 404);
    // No X-MC-Dock → 403.
    assert.equal((await call(sa.port, "POST", "/api/multiplayer/settings", {}, { "x-mc-dock": "0" })).status, 403);
    who.peer = { pid: 9, kind: "agent", agent: "claude" };
    const ag = await call(sa.port, "POST", "/api/multiplayer/peers/invite", { address: rig.nodes.b.address, displayName: "B" });
    assert.deepEqual([ag.status, ag.json.error], [403, "agent-caller"]);
    assert.equal((await call(sa.port, "GET", "/api/multiplayer/peers")).status, 403);
    who.peer = { pid: null, kind: "unknown", reason: "lsof-error" };
    assert.equal((await call(sa.port, "GET", "/api/multiplayer/status")).json.error, "peer-unknown");
    who.peer = { pid: 7, kind: "human" };
    assert.equal((await call(sa.port, "POST", "/api/multiplayer/peers/invite", { address: "https://evil.example.com", displayName: "B" })).status, 400);
    const inv = await call(sa.port, "POST", "/api/multiplayer/peers/invite", { address: rig.nodes.b.address, displayName: "B" });
    assert.equal(inv.status, 200); assert.equal(inv.json.delivered, true);
    const peersB = (await call(sb.port, "GET", "/api/multiplayer/peers")).json.peers;
    assert.equal(peersB[0].state, "invited-in");
    assert.equal(peersB[0].words, (await call(sa.port, "GET", "/api/multiplayer/status")).json.words);
    const acc = await call(sb.port, "POST", "/api/multiplayer/peers/accept", { peerId: peersB[0].peerId, keyId: peersB[0].keyId });
    assert.equal(acc.status, 200); assert.equal(acc.json.peer.state, "active");
    const atA = (await call(sa.port, "GET", "/api/multiplayer/peers")).json.peers[0];
    assert.equal(atA.state, "unconfirmed", "the inviting side compares the other person's code first");
    const conf = await call(sa.port, "POST", "/api/multiplayer/peers/confirm", { peerId: atA.peerId, keyId: atA.keyId });
    assert.equal(conf.status, 200);
    assert.equal((await call(sa.port, "GET", "/api/multiplayer/peers")).json.peers[0].state, "active");
    const pause = await call(sb.port, "POST", "/api/multiplayer/peers/pause", { peerId: peersB[0].peerId });
    assert.equal(pause.json.peer.state, "paused");
    assert.equal((await call(sb.port, "POST", "/api/multiplayer/peers/pause", { peerId: peersB[0].peerId })).status, 409);
    const set = await call(sb.port, "POST", "/api/multiplayer/settings", { acceptRequests: false });
    assert.equal(set.json.settings.acceptRequests, false);
    assert.equal((await call(sb.port, "POST", "/api/multiplayer/settings", { acceptRequests: "no" })).status, 400);
    assert.equal((await call(sb.port, "POST", "/api/multiplayer/peers/remove", { peerId: "peer_0000000000000000" })).status, 404);
  } finally {
    await new Promise((r) => sa.server.close(r)); await new Promise((r) => sb.server.close(r));
    await rig.close();
  }
});

// ── two people: who may raise trust, who may say something to the other person, who may lower ──

const HEX = "3f9a1c7e5b2d4086af1e9c3b7d5a2e4f6c8b0d1e";
const STRONG = ["ghp_", "Q1w2E3r4T5y6U7i8O9p0", "A1s2D3f4G5h6J7k8L9z0"].join("");
const wire = (r: FlowRig) => Object.keys(r.n).flatMap((x) => Object.keys(r.n).filter((y) => y !== x).map((y) => r.rig.serve(x, y).captured.length))
  .reduce((a, b) => a + b, 0);

/** Sam asks Nora through the app routes; returns the outbound id at Sam and the inbound task at Nora. */
async function ask(r: FlowRig, api: Api, from: FlowNode, to: FlowNode, quote: string): Promise<{ out: string; inbound: InboundTask }> {
  const pv = await api.call("POST", "outbox/preview", { to: peerAt(from, to).peerId, kind: "ask-person", quote });
  assert.equal(pv.status, 200, JSON.stringify(pv.json));
  const sent = await api.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken, ...(pv.json.preview.confirm ? { confirm: pv.json.preview.confirm } : {}) });
  assert.equal(sent.status, 200, JSON.stringify(sent.json));
  await delivered(from, sent.json.task.id);
  const inbound = to.core.store.listInbound().find((t) => t.senderTaskId === sent.json.task.id)!;
  assert.ok(inbound, "the question arrived");
  return { out: sent.json.task.id, inbound };
}

test("invite, accept, confirm, confirm-key, resume and acceptRequests:true give 403 app-only to a human outside the app; nothing changes, nothing leaves; the app gets 200", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    const refused = async (api: Api, path: string, body: unknown) => {
      const before = wire(r);
      const res = await api.call("POST", path, body, NOT_APP);
      assert.deepEqual([res.status, res.json?.error], [403, "app-only"], path);
      assert.equal(wire(r), before, `${path}: nothing left this Mac`);
    };
    await refused(apiN, "peers/invite", { address: s.address, displayName: "Sam" });
    assert.equal(n.core.trust.list().length, 0);
    assert.equal((await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" })).status, 200);
    const inc = peerAt(s, n);
    await refused(apiS, "peers/accept", { peerId: inc.peerId, keyId: inc.keyId });
    assert.equal(peerAt(s, n).state, "invited-in");
    assert.equal((await apiS.call("POST", "peers/accept", { peerId: inc.peerId, keyId: inc.keyId })).status, 200);
    const out = peerAt(n, s);
    assert.equal(out.state, "unconfirmed");
    await refused(apiN, "peers/confirm", { peerId: out.peerId, keyId: out.keyId });
    assert.equal(peerAt(n, s).state, "unconfirmed");
    assert.equal((await apiN.call("POST", "peers/confirm", { peerId: out.peerId, keyId: out.keyId })).json.peer.state, "active");
    const fresh = KeySigner.generate();
    n.core.trust.markKeyChanged(out.peerId, fresh.publicJwk());
    await refused(apiN, "peers/confirm-key", { peerId: out.peerId, keyId: fresh.keyId() });
    assert.equal(peerAt(n, s).state, "key-changed");
    assert.equal((await apiN.call("POST", "peers/confirm-key", { peerId: out.peerId, keyId: fresh.keyId() })).status, 200);
    assert.equal(peerAt(n, s).keyId, fresh.keyId());
    assert.equal((await apiS.call("POST", "peers/pause", { peerId: inc.peerId }, NOT_APP)).status, 200, "pausing is open");
    await refused(apiS, "peers/resume", { peerId: inc.peerId });
    assert.equal(peerAt(s, n).state, "paused");
    assert.equal((await apiS.call("POST", "peers/resume", { peerId: inc.peerId })).json.peer.state, "active");
    assert.equal((await apiS.call("POST", "settings", { acceptRequests: false }, NOT_APP)).status, 200, "turning off is open");
    await refused(apiS, "settings", { acceptRequests: true });
    assert.equal(s.core.store.config().acceptRequests, false);
    assert.equal((await apiS.call("POST", "settings", { acceptRequests: true })).json.settings.acceptRequests, true);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("peers/reconnect (etap 1): another human gets 403 app-only and an agent 403, nothing leaves; the app reconnects the same pair in place", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    assert.equal((await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" })).status, 200);
    const inc = peerAt(s, n);
    assert.equal((await apiS.call("POST", "peers/accept", { peerId: inc.peerId, keyId: inc.keyId })).status, 200);
    const out = peerAt(n, s);
    assert.equal((await apiN.call("POST", "peers/confirm", { peerId: out.peerId, keyId: out.keyId })).status, 200);
    const before = JSON.stringify(peerAt(n, s));
    const sent = wire(r);
    for (const [who, error] of [[NOT_APP, "app-only"], [AGENT, "agent-caller"], [UNKNOWN, "peer-unknown"]] as const) {
      const res = await apiN.call("POST", "peers/reconnect", { peerId: out.peerId }, who);
      assert.deepEqual([res.status, res.json?.error], [403, error]);
    }
    assert.equal(wire(r), sent, "nothing left this Mac");
    assert.equal(JSON.stringify(peerAt(n, s)), before, "nothing changed");
    const ok = await apiN.call("POST", "peers/reconnect", { peerId: out.peerId });
    assert.deepEqual([ok.status, ok.json.state, ok.json.peer.peerId, ok.json.peer.gone, ok.json.peer.canReconnect], [200, "active", out.peerId, false, true]);
    assert.equal((await apiN.call("POST", "peers/reconnect", { peerId: "peer_0000000000000000" })).status, 404);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("what the other person sees leaves only from the app: preview, send, answer, seen and a decline with a reason give 403 app-only to another human", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    const { out, inbound } = await ask(r, apiS, s, n, "When is the demo?");
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    const toS = peerAt(n, s).peerId;
    const pv = await apiN.call("POST", "outbox/preview", { to: toS, kind: "ask-person", quote: "Is Friday fine?" });
    for (const [path, body] of [
      ["outbox/preview", { to: toS, kind: "ask-person", quote: "Is Friday fine?" }],
      ["outbox/send", { previewToken: pv.json.preview.previewToken }],
      [`inbox/${inbound.id}/answer`, { contentHash: hash, text: "Friday at 10." }],
      [`inbox/${inbound.id}/seen`, {}],
      [`inbox/${inbound.id}/decline`, { reason: "Not this week" }],
    ] as const) {
      const res = await apiN.call("POST", path, body, NOT_APP);
      assert.deepEqual([res.status, res.json?.error], [403, "app-only"], path);
    }
    assert.equal(n.core.store.listOutbound().length, 0, "the queue is empty");
    const now = n.core.store.getInbound(inbound.id)!;
    assert.deepEqual([now.state, now.seenAt, now.answer, now.declineText], ["received", null, null, null]);
    await pump(r, s);
    const atS = s.core.store.getOutbound(out)!;
    assert.equal(atS.state, "delivered", "Sam's read shows no seen, no answer, no reason");
    assert.deepEqual([atS.statusAt.seen ?? null, atS.answer, atS.declineText], [null, null, null]);
    // A decline without a reason only lowers: open to any human.
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/decline`, {}, NOT_APP)).status, 200);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("pause, remove, declining an invite, turning acceptRequests off, a decline without a reason and canceling are open to any human and hold at the first request after", async () => {
  const r = await startPeopleRig(["n", "s", "t"]);
  const { n, s, t } = r.n;
  const apiN = await localApi(r, n, NOT_APP), apiS = await localApi(r, s, NOT_APP), apiT = await localApi(r, t);
  try {
    await pairNodes(r, s, n);
    // An invite from a third person, declined by a human outside the app.
    assert.equal((await apiT.call("POST", "peers/invite", { address: n.address, displayName: "Nora" })).status, 200);
    assert.equal((await apiN.call("POST", "peers/decline", { peerId: peerAt(n, t).peerId })).status, 200);
    assert.equal(n.core.trust.list().some((p) => p.address === t.address), false);
    const sAsk = async (quote: string) => {
      const pv = await apiS.call("POST", "outbox/preview", { to: peerAt(s, n).peerId, kind: "ask-person", quote }, APP);
      const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken }, APP)).json.task.id as string;
      await delivered(s, id);
      return s.core.store.getOutbound(id)!;
    };
    assert.equal((await apiN.call("POST", "peers/pause", { peerId: peerAt(n, s).peerId })).status, 200);
    assert.deepEqual([(await sAsk("one")).heldReason], ["paused"], "the gate refuses the paused pair at once");
    assert.equal((await apiN.call("POST", "peers/resume", { peerId: peerAt(n, s).peerId }, APP)).status, 200);
    assert.equal((await apiN.call("POST", "settings", { acceptRequests: false })).status, 200);
    assert.equal((await sAsk("two")).heldReason, "not-accepting");
    assert.equal((await apiN.call("POST", "settings", { acceptRequests: true }, APP)).status, 200);
    const q = await sAsk("three");
    assert.equal(q.state, "delivered");
    const inbound = n.core.store.listInbound().find((x) => x.senderTaskId === q.id)!;
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/decline`, {})).status, 200);
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(q.id)!.state, "declined");
    // Canceling a request still in the queue (Nora's Mac is off).
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 9, enabled: false, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    const pv = await apiS.call("POST", "outbox/preview", { to: peerAt(s, n).peerId, kind: "ask-person", quote: "four" }, APP);
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken }, APP)).json.task.id as string;
    await s.core.tick();
    assert.equal((await apiS.call("POST", `outbox/${id}/cancel`, {})).status, 200);
    assert.equal(s.core.store.getOutbound(id)!.state, "canceled");
    await n.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 10, enabled: true, selfAddress: n.address, displayName: "N", selfLogin: n.login });
    // Removing the pair: Sam's next question waits for a repair (Nora's Mac no longer knows his), it never ends.
    assert.equal((await apiN.call("POST", "peers/remove", { peerId: peerAt(n, s).peerId })).status, 200);
    const last = await sAsk("five");
    assert.deepEqual([last.state, last.heldReason, last.lastTry?.why, last.failReason], ["held", "not-paired", "repair", null]);
  } finally { await apiN.close(); await apiS.close(); await apiT.close(); await r.close(); }
});

test("removing a pair closes its open requests in the same write: no answer to them, nothing open after a restart, the next question waits not-paired", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, s, n);
    const pv = await apiS.call("POST", "outbox/preview", { to: peerAt(s, n).peerId, kind: "ask-person", quote: "Dinner?" });
    const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken })).json.task.id as string;
    await delivered(s, id);
    const inbound = n.core.store.listInbound().find((x) => x.senderTaskId === id)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    assert.equal((await apiN.call("POST", "peers/remove", { peerId: peerAt(n, s).peerId })).status, 200);
    assert.deepEqual([n.core.store.getInbound(inbound.id)!.state, n.core.store.getInbound(inbound.id)!.reason], ["declined", "pair-removed"]);
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Yes." })).status, 409, "no answer to a removed pair");
    const disk = new MultiplayerStore(n.dir);
    await disk.load();
    assert.equal(disk.listInbound().filter((t) => t.state === "received" || t.state === "answering").length, 0, "nothing open after a restart");
    const pv2 = await apiS.call("POST", "outbox/preview", { to: peerAt(s, n).peerId, kind: "ask-person", quote: "Hello?" });
    const id2 = (await apiS.call("POST", "outbox/send", { previewToken: pv2.json.preview.previewToken })).json.task.id as string;
    await delivered(s, id2);
    const t2 = s.core.store.getOutbound(id2)!;
    assert.deepEqual([t2.state, t2.heldReason, t2.lastTry?.why], ["held", "not-paired", "repair"]);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("acceptRequests off is the one switch: new questions and invites are refused, the answer to Nora's own invite lands, Sam still reads an earlier answer", async () => {
  const r = await startPeopleRig(["n", "s", "t"]);
  const { n, s, t } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s), apiT = await localApi(r, t);
  try {
    await pairNodes(r, s, n);
    const ask = async (quote: string) => {
      const pv = await apiS.call("POST", "outbox/preview", { to: peerAt(s, n).peerId, kind: "ask-person", quote });
      const id = (await apiS.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken })).json.task.id as string;
      await delivered(s, id);
      return id;
    };
    const first = await ask("Which room?");
    const inbound = n.core.store.listInbound().find((x) => x.senderTaskId === first)!;
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Room 2." })).status, 200);
    assert.equal((await apiN.call("POST", "settings", { acceptRequests: false })).status, 200);
    const second = await ask("And tomorrow?");
    assert.deepEqual([s.core.store.getOutbound(second)!.state, s.core.store.getOutbound(second)!.heldReason], ["held", "not-accepting"]);
    // A new invite from a third person is refused; Nora's own invite to that person still completes.
    const inv = await apiT.call("POST", "peers/invite", { address: n.address, displayName: "Nora" });
    assert.equal(inv.json.delivered, false);
    assert.equal(n.core.trust.list().some((p) => p.address === t.address), false, "no invite from Tom at Nora");
    await apiT.call("POST", "peers/remove", { peerId: peerAt(t, n).peerId });
    assert.equal((await apiN.call("POST", "peers/invite", { address: t.address, displayName: "Tom" })).json.delivered, true);
    const acc = await apiT.call("POST", "peers/accept", { peerId: peerAt(t, n).peerId, keyId: peerAt(t, n).keyId });
    assert.equal(acc.json.delivered, true, "the answer to Nora's invite lands while the switch is off");
    assert.equal(peerAt(n, t).state, "unconfirmed");
    // The earlier answer is still read.
    await pump(r, s);
    assert.equal(s.core.store.getOutbound(first)!.answer!.text, "Room 2.");
  } finally { await apiN.close(); await apiS.close(); await apiT.close(); await r.close(); }
});

/** The only routes an agent may call: an agent of this Mac asking a person (none of them sends anything). Any other
 *  route opened to agents fails the test below. */
const AGENT_ROUTES = ["GET agent/people", "POST agent/ask", "GET agent/ask/{id}"];

test("no route under /api/multiplayer/ lets an agent or an unidentified caller through (403 or 404 only), in the beta and with the whole protocol", async () => {
  for (const beta of [true, false]) {
    const r = beta ? await startPeopleRig(["n"]) : await startFlowRig(["n"]);
    const api = await localApi(r, r.n.n);
    try {
      const all = api.routes.routes();
      assert.ok(all.length >= 30, "the whole registry");
      assert.deepEqual(all.filter((x) => x.guard !== "human").map((x) => `${x.method} ${x.path}`).sort(), [...AGENT_ROUTES].sort(),
        "only the listed routes open themselves to agents");
      for (const caller of [AGENT, UNKNOWN]) {
        for (const route of all) {
          const path = route.path.split("{id}").join("x_1");
          const res = await api.call(route.method, path, route.method === "POST" ? {} : undefined, caller);
          assert.ok(res.status === 403 || res.status === 404, `${caller.kind} ${route.method} ${route.path}: ${res.status}`);
        }
      }
    } finally { await api.close(); await r.close(); }
  }
});

test("with agents asking people on, an agent still gets 403 or 404 on every route outside the list, and the listed ones queue nothing", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const api = await localApi(r, n);
  try {
    await pairNodes(r, n, s);
    const sid = "aaaaaaaa-1111-4111-8111-111111111111";
    n.host.addSession({ sid, name: "nora-api" });
    (n.host as FlowHost).sessionOfChain = (chain: number[]) => (chain.includes(7001) ? sid : null);
    assert.equal((await api.call("POST", "agent/settings", { agentAsks: true }, APP)).status, 200);
    const asking: PeerInfo = { ...AGENT, chain: [AGENT.pid!, 7001, 1] };
    const to = peerAt(n, s).peerId;
    for (const route of api.routes.routes()) {
      const path = route.path.split("{id}").join("x_1");
      const listed = AGENT_ROUTES.includes(`${route.method} ${route.path}`);
      const body = route.method === "POST" ? (listed ? { to, quote: "Which port?" } : {}) : undefined;
      const res = await api.call(route.method, path, body, asking);
      if (!listed) assert.ok(res.status === 403 || res.status === 404, `${route.method} ${route.path}: ${res.status}`);
      else assert.ok(res.status !== 403, `${route.method} ${route.path} is open to agents: ${res.status}`);
    }
    assert.equal(n.core.store.listOutbound().length, 0, "nothing queued by an agent");
  } finally { await api.close(); await r.close(); }
});

test("asks, send and decline are for the app process only on a supervisor-only core: a human caller without the supervisor gets 403", async () => {
  const r = await startPeopleRig(["n"]);
  const api = await localApi(r, r.n.n);
  try {
    assert.equal(r.n.n.core.sealed, true);
    assert.equal((await api.call("POST", "agent/settings", { agentAsks: true }, APP)).status, 200);
    for (const [m, p, b] of [["GET", "agent/asks"], ["POST", `agent/ask/mpa_${"0".repeat(24)}/send`, {}], ["POST", `agent/ask/mpa_${"0".repeat(24)}/decline`, {}]] as const) {
      const res = await api.call(m, p, b, NOT_APP);
      assert.deepEqual([res.status, res.json.error], [403, "app-only"], `${m} ${p}`);
      assert.notEqual((await api.call(m, p, b, APP)).status, 403, `${m} ${p} from the app`);
    }
    assert.ok((await journalOf(r.n.n)).some((l) => l.ev === "local.refused" && l.verdict === "app-only" && l.route === "POST agent/ask/{id}/send"));
  } finally { await api.close(); await r.close(); }
});

test("a masked question or answer leaves only after the second consent checked by the service; a strong secret blocks it, also in a decline reason", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    const toN = peerAt(s, n).peerId;
    const pv = await apiS.call("POST", "outbox/preview", { to: toN, kind: "ask-person", quote: `Did commit ${HEX} land?` });
    assert.ok(pv.json.preview.masked.hits > 0);
    assert.equal(typeof pv.json.preview.confirm, "string");
    const token = pv.json.preview.previewToken;
    const bare = await apiS.call("POST", "outbox/send", { previewToken: token });
    assert.deepEqual([bare.status, bare.json.error], [409, "reconfirm-required"]);
    assert.match(bare.json.masked.text, /\[redacted:hex\]/);
    assert.equal(s.core.store.listOutbound().length, 0, "nothing queued");
    assert.equal((await apiS.call("POST", "outbox/send", { previewToken: token, confirm: "y".repeat(43) })).json.error, "reconfirm-required");
    assert.equal(s.core.store.listOutbound().length, 0);
    const sent = await apiS.call("POST", "outbox/send", { previewToken: token, confirm: pv.json.preview.confirm });
    assert.equal(sent.status, 200, "the token was still valid");
    // Etap 3: the thread says how many fragments were hidden; the count never leaves this Mac.
    assert.equal(s.core.store.getOutbound(sent.json.task.id)!.hidden, pv.json.preview.masked.hits);
    const th = await apiS.call("GET", `thread/${toN}`);
    assert.equal(th.json.items.find((x: { id: string }) => x.id === sent.json.task.id).hidden, pv.json.preview.masked.hits);
    await delivered(s, sent.json.task.id);
    assert.equal((n.core.store.listInbound()[0] as unknown as { hidden?: number }).hidden, undefined, "not on the wire");
    const inbound = n.core.store.listInbound()[0];
    const hash = (await apiN.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    const weak = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: `Yes, ${HEX} is in.` });
    assert.deepEqual([weak.status, weak.json.error], [409, "reconfirm-required"]);
    await pump(r, s);
    assert.notEqual(s.core.store.getOutbound(sent.json.task.id)!.state, "answered", "Sam still waits (SUBMITTED)");
    const strong = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: `use ${STRONG}`, confirm: weak.json.confirm });
    assert.deepEqual([strong.status, strong.json.error], [409, "strong-secret"]);
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/decline`, { reason: `key ${STRONG}` })).json.error, "secret-in-reason");
    assert.equal(n.core.store.getInbound(inbound.id)!.state, "received");
    const good = await apiN.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: `Yes, ${HEX} is in.`, confirm: weak.json.confirm });
    assert.equal(good.status, 200);
    await pump(r, s);
    assert.match(s.core.store.getOutbound(sent.json.task.id)!.answer!.text, /\[redacted:hex\] is in/);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("the sender's list shows the head of the question and when it ended; a second send of one preview creates no second task", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    const toN = peerAt(s, n).peerId;
    const quote = "Which endpoint do you use for refunds? ".repeat(8).trim();
    const pv = await apiS.call("POST", "outbox/preview", { to: toN, kind: "ask-person", quote });
    const token = pv.json.preview.previewToken;
    // Two quick gestures: both reach the service, only one task exists.
    const [a, b] = await Promise.all([apiS.call("POST", "outbox/send", { previewToken: token }), apiS.call("POST", "outbox/send", { previewToken: token })]);
    assert.deepEqual([a.status, b.status].sort(), [200, 409]);
    assert.ok(["in-progress", "preview-expired"].includes((a.status === 409 ? a : b).json.error));
    const again = await apiS.call("POST", "outbox/send", { previewToken: token });
    assert.deepEqual([again.status, again.json.error], [409, "preview-expired"]);
    assert.equal(s.core.store.listOutbound().length, 1, "one task");
    const id = (a.status === 200 ? a : b).json.task.id;
    let row = (await apiS.call("GET", "outbox")).json.outbox[0];
    assert.equal(row.quoteHead, quote.slice(0, 160));
    assert.equal(row.endedAt, null, "open");
    await delivered(s, id);
    const inbound = n.core.store.listInbound()[0];
    assert.equal((await apiN.call("POST", `inbox/${inbound.id}/decline`, { reason: "Busy until Friday" })).status, 200);
    await pump(r, s);
    row = (await apiS.call("GET", "outbox")).json.outbox[0];
    assert.equal(row.state, "declined");
    assert.equal(row.side.reason, "Busy until Friday");
    assert.equal(row.endedAt, s.core.store.getOutbound(id)!.statusAt.declined);
    const full = (await apiS.call("GET", `outbox/${id}`)).json.task;
    assert.equal(full.quote, quote);
    assert.equal(full.endedAt, row.endedAt);
    assert.equal("quoteHead" in full, false, "the full view carries the whole question instead");
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("every trust change and every refused caller leaves exactly one journal line with the event, the pair and the caller class, never a body", async () => {
  const r = await startPeopleRig(["n", "s", "t"]);
  const { n, s, t } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s), apiT = await localApi(r, t);
  try {
    const count = async (node: FlowNode, ev: string) => (await journalOf(node)).filter((l) => l.ev === ev);
    const one = async (node: FlowNode, ev: string, caller: string, who: string | null) => {
      const lines = await count(node, ev);
      assert.equal(lines.length, 1, `${ev}: one line`);
      assert.equal(lines[0].caller, caller, `${ev}: caller`);
      if (who) assert.equal(lines[0].peer?.displayName, who, `${ev}: pair`);
    };
    await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    await one(n, "peer.invited-out", "app", "Sam");
    const inc = peerAt(s, n);
    await apiS.call("POST", "peers/accept", { peerId: inc.peerId, keyId: inc.keyId });
    await one(s, "peer.accepted", "app", "N");
    const out = peerAt(n, s);
    await apiN.call("POST", "peers/confirm", { peerId: out.peerId, keyId: out.keyId });
    await one(n, "peer.confirmed", "app", "Sam");
    const fresh = KeySigner.generate();
    n.core.trust.markKeyChanged(out.peerId, fresh.publicJwk());
    await apiN.call("POST", "peers/confirm-key", { peerId: out.peerId, keyId: fresh.keyId() });
    await one(n, "peer.key-confirmed", "app", "Sam");
    await apiS.call("POST", "peers/pause", { peerId: inc.peerId }, NOT_APP);
    await one(s, "peer.paused", "human", "N");
    await apiS.call("POST", "peers/resume", { peerId: inc.peerId });
    await one(s, "peer.resumed", "app", "N");
    await apiS.call("POST", "settings", { acceptRequests: false }, NOT_APP);
    await one(s, "settings.accept-requests", "human", null);
    await apiS.call("POST", "settings", { acceptRequests: true });
    assert.equal((await count(s, "settings.accept-requests")).length, 2, "on again: a second line, by the app");
    assert.equal((await count(s, "settings.accept-requests"))[1].caller, "app");
    await apiT.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    await apiS.call("POST", "peers/decline", { peerId: peerAt(s, t).peerId }, NOT_APP);
    await one(s, "peer.declined", "human", "T");
    await apiS.call("POST", "peers/remove", { peerId: inc.peerId }, NOT_APP);
    await one(s, "peer.removed", "human", "N");
    // Refusals: a human outside the app and an agent, with the route and the verdict, without the body.
    await apiN.call("POST", "peers/invite", { address: t.address, displayName: "Tess-secret-body" }, NOT_APP);
    await apiN.call("POST", "peers/remove", { peerId: out.peerId }, AGENT);
    const refusals = await count(n, "local.refused");
    assert.deepEqual(refusals.map((l) => [l.route, l.verdict, l.caller]), [["POST peers/invite", "app-only", "human"], ["POST peers/remove", "agent-caller", "agent"]]);
    assert.equal(JSON.stringify(refusals).includes("Tess-secret-body"), false, "no request body in the journal");
  } finally { await apiN.close(); await apiS.close(); await apiT.close(); await r.close(); }
});

test("a forged pair/accept claiming this Mac's own login stays unconfirmed: no pair seal, the gate answers not-confirmed, nothing reaches the inbox", async () => {
  // x is a local process on Nora's Mac: it reads the invite id from peers.json, signs with its own key, names Sam's
  // address and forges Nora's own login in the header.
  const r = await startPeopleRig(["n", "s", "x"], { logins: { x: "n@example.test" } });
  const { n, s, x } = r.n;
  const apiN = await localApi(r, n);
  try {
    await s.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: false, selfAddress: s.address, displayName: "S", selfLogin: s.login });
    const inv = await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    assert.deepEqual([inv.status, inv.json.delivered], [200, false], "Sam's service is not running");
    const file = JSON.parse(readFileSync(join(n.dir, "peers.json"), "utf8")) as { peers: { address: string; inviteId: string }[] };
    const inviteId = file.peers.find((p) => p.address === s.address)!.inviteId;
    const forged = await x.core.client.pairAccept(n.address, n.core.signer.publicJwk(),
      { v: 1, displayName: "Sam", address: s.address, key: x.core.signer.publicJwk(), invite: inviteId, version: "0.0.0-test" });
    assert.equal(forged.kind, "ok", JSON.stringify(forged));
    const rec = peerAt(n, s);
    assert.equal(rec.login, n.login, "the header claimed Nora's own login");
    assert.equal(rec.keyId, x.core.signer.keyId());
    assert.equal(rec.state, "unconfirmed", "the same login never replaces the code comparison");
    assert.equal(rec.pairSeal ?? null, null, "no pair seal before the gesture");
    const view = (await apiN.call("GET", "peers")).json.peers.find((p: { address: string }) => p.address === s.address);
    assert.deepEqual([view.state, view.sameLogin], ["unconfirmed", true], "the app shows the code to compare, marked same Tailscale login");
    const ask = await x.core.client.send(n.address, n.core.signer.publicJwk(), { message: {} });
    assert.deepEqual(ask.kind === "error" ? [ask.status, (ask.json as { error?: string }).error] : ask.kind, [403, "not-confirmed"], "a signed refusal");
    assert.equal(n.core.store.listInbound().length, 0, "nothing in Nora's inbox");
    const pv = await apiN.call("POST", "outbox/preview", { to: rec.peerId, kind: "ask-person", quote: "Hi?" });
    assert.equal(pv.status, 409, "nothing goes to the pair either");
  } finally { await apiN.close(); await r.close(); }
});

test("an invite refused by the other Mac only for our clock: peers/invite answers hint clock-skew, the invite stays owed through clock-skew retries and lands once the clocks agree", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n);
  try {
    // On the way back the answer of Sam's entrance becomes an unsigned 401 {error: clock-skew}.
    r.rig.serve("n", "s").mutateResponse = () => ({ status: 401, headers: { "content-type": "application/json" }, body: Buffer.from("{\"error\":\"clock-skew\"}") });
    const inv = await apiN.call("POST", "peers/invite", { address: s.address, displayName: "Sam" });
    assert.equal(inv.status, 200);
    assert.deepEqual([inv.json.delivered, inv.json.hint], [false, "clock-skew"]);
    const rec = peerAt(n, s);
    assert.equal(rec.state, "invited-out");
    assert.equal(typeof rec.owedInviteUntil, "number", "the invite is still owed");
    // The retry of the owed invite gets the same hint: still owed, never dropped.
    r.clock.advance(5_000);
    await n.core.tick();
    assert.equal(typeof peerAt(n, s).owedInviteUntil, "number", "a clock-skew retry keeps it owed");
    // Once the clocks agree the next retry lands and the debt is cleared.
    r.rig.serve("n", "s").mutateResponse = null;
    r.clock.advance(5_000);
    await n.core.tick();
    assert.equal(peerAt(n, s).owedInviteUntil ?? null, null);
  } finally { await apiN.close(); await r.close(); }
});

test("after the beta (sealed cores): approving a chain is content another person reads, so only the app process approves it", async () => {
  const r = await startPeopleRig(["s", "n", "t"], { beta: false });
  const { s, n, t } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, s, n);
    await pairNodes(r, n, t);
    const pv = await apiS.call("POST", "outbox/preview", { to: peerAt(s, n).peerId, kind: "ask-agent", quote: "Ask Tess for the numbers" });
    const sent = await apiS.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken });
    await delivered(s, sent.json.task.id);
    const parent = n.core.store.listInbound()[0];
    const prop = await apiN.call("POST", "chain/propose", { parentTaskId: parent.id, to: peerAt(n, t).peerId, kind: "ask-person", quote: "Numbers?" }, NOT_APP);
    assert.equal(prop.status, 200, JSON.stringify(prop.json));
    const before = wire(r);
    const no = await apiN.call("POST", `chain/${prop.json.proposal.id}/approve`, {}, NOT_APP);
    assert.deepEqual([no.status, no.json.error], [403, "app-only"]);
    assert.equal(n.core.store.listOutbound().length, 0, "nothing queued");
    assert.equal(wire(r), before, "nothing left this Mac");
    const yes = await apiN.call("POST", `chain/${prop.json.proposal.id}/approve`, {});
    assert.equal(yes.status, 200, JSON.stringify(yes.json));
    assert.equal(n.core.store.listOutbound().length, 1);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});
