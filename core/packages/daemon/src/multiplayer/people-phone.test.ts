/** Multiplayer → phone: the list of requests from people that the phone may know about (`MultiplayerCore.peopleAsks`)
 *  and the notification plan fed from it (line Z-56). Nora asks Sam and Sam's agent; Sam's Mac tells his phone only the
 *  name it shows for Nora, the kind and the time left; nothing while Multiplayer or accepting requests is off; an item
 *  that no longer waits leaves the list, and the planner forgets it. No network: the push sender is a stand-in. */
import test from "node:test";
import assert from "node:assert/strict";
import { DECIDE_MS } from "./constants";
import { delivered, pairNodes, type FlowNode } from "./testing/flow-rig";
import { peerAt, startPeopleRig, type PeopleRig } from "./testing/people";
import { PushPlanner } from "../remote/push-planner";
import type { SlimAgent } from "../remote/slim";
import { generateVapid } from "../remote/webpush";
import { deviceRecord, makeDeviceKeys, makeState } from "../remote/testing/fixtures";

const QUOTE = "Which port does billing-api use? see /Users/nobody/work/billing-api SEED_PASS=hunter2";

async function ask(r: PeopleRig, from: FlowNode, to: FlowNode, kind: "ask-agent" | "ask-person", quote = QUOTE): Promise<string> {
  const t = await from.core.createOutbound({ peerId: peerAt(from, to).peerId, kind, quote, attachment: null, returnTo: null });
  await delivered(from, t.id);
  const inbound = to.core.store.listInbound().find((x) => x.senderTaskId === t.id || x.quote === quote && x.kind === kind && x.state === "received");
  assert.ok(inbound, `delivered ${kind}`);
  return inbound.id;
}

test("peopleAsks: the name on this Mac, kind and time only; off with Multiplayer or accepting; gone once decided or expired", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  try {
    await pairNodes(r, n, s);
    assert.deepEqual(s.core.peopleAsks(), []);
    const a = await ask(r, n, s, "ask-agent");
    const q = await ask(r, n, s, "ask-person", "Lunch at noon?");
    const list = s.core.peopleAsks();
    const nora = peerAt(s, n);
    assert.deepEqual(list.map((x) => [x.peerId, x.name, x.kind, x.seen]), [[nora.peerId, nora.displayName, "agent", false], [nora.peerId, nora.displayName, "question", false]]);
    for (const x of list) assert.ok(x.expiresAt > r.clock.now() && x.expiresAt - r.clock.now() <= DECIDE_MS);
    const wire = JSON.stringify(list);
    for (const leak of ["billing", "port", "hunter2", "Lunch", "@example.test", nora.login!]) assert.ok(!wire.includes(leak), `no ${leak}`);
    // Kinds without a screen in the beta and prompts from another Mac of the same person are never "a person asks".
    const base = s.core.store.getInbound(a)!;
    s.core.store.createInbound({ ...base, id: `${base.id}-r`, messageId: `${base.messageId}-r`, kind: "review-attachment" });
    s.core.store.createInbound({ ...base, id: `${base.id}-o`, messageId: `${base.messageId}-o`, kind: "own-prompt" });
    assert.equal(s.core.peopleAsks().length, 2, "review-attachment and own-prompt left out");
    // Opened on the Mac: still waiting, now seen.
    s.core.store.updateInbound(a, { seenAt: r.clock.now() });
    assert.deepEqual(s.core.peopleAsks().map((x) => [x.kind, x.seen]), [["agent", true], ["question", false]]);
    // Accepting off → nothing; on again → back.
    s.core.store.setConfig({ acceptRequests: false });
    assert.deepEqual(s.core.peopleAsks(), []);
    s.core.store.setConfig({ acceptRequests: true });
    assert.equal(s.core.peopleAsks().length, 2);
    // Multiplayer off → nothing.
    await s.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: false, selfAddress: s.address, displayName: "S", selfLogin: s.login });
    assert.deepEqual(s.core.peopleAsks(), []);
    await s.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 6, enabled: true, selfAddress: s.address, displayName: "S", selfLogin: s.login });
    assert.equal(s.core.peopleAsks().length, 2);
    // Decided → gone; the other one expires with the clock.
    s.core.store.updateInbound(a, { state: "declined", reason: "declined" });
    assert.deepEqual(s.core.peopleAsks().map((x) => x.kind), ["question"]);
    s.core.store.updateInbound(q, { state: "answering" });
    assert.deepEqual(s.core.peopleAsks().map((x) => x.kind), ["question"], "answering still waits");
    r.clock.advance(DECIDE_MS + 60_000);
    assert.deepEqual(s.core.peopleAsks(), []);
  } finally { await r.close(); }
});

test("Z-56 through the real list: two requests from one pair → one push without the text or login; seen → the next gives a second; decided → forgotten", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  try {
    await pairNodes(r, n, s);
    const keys = await makeDeviceKeys();
    const state = makeState({ origin: "http://localhost:4000", macEcdh: keys.ecdhPub, devices: [deviceRecord("dev_00000000000000a1", keys)] });
    state.push = { enabled: true, vapid: generateVapid(), subs: [{ deviceId: "dev_00000000000000a1", endpoint: "http://127.0.0.1:9/p/1", p256dh: "x", auth: "y", createdAt: 1 }] };
    const sent: any[] = [];
    const planner = new PushPlanner({
      view: () => ({ agents: [] as SlimAgent[] }), people: () => s.core.peopleAsks(), idleMs: () => 300_000, state: () => state, lastPollAt: () => null,
      send: async (_sub, payload) => { sent.push(JSON.parse(payload.toString("utf8"))); return { ok: true, status: 201, error: null, gone: false }; },
      unsub: () => undefined, now: () => r.clock.now(),
    });
    const a = await ask(r, n, s, "ask-agent");
    const b = await ask(r, n, s, "ask-agent", "And the staging host?");
    assert.equal(await planner.tick(), 1);
    assert.equal(await planner.tick(), 0);
    const nora = peerAt(s, n);
    assert.equal(sent.length, 1);
    assert.deepEqual(sent[0], { v: 1, agentId: "", kind: "peer-agent", title: `${nora.displayName} asks your agent`, body: "Answer on your Mac", peer: nora.peerId, open: [nora.peerId] });
    for (const leak of ["billing", "staging", "hunter2", nora.login!]) assert.ok(!JSON.stringify(sent).includes(leak), `no ${leak}`);
    // Both seen on the Mac, then a new one arrives: a second push (after the per-pair minute).
    s.core.store.updateInbound(a, { seenAt: r.clock.now() });
    s.core.store.updateInbound(b, { seenAt: r.clock.now() });
    assert.equal(await planner.tick(), 0);
    r.clock.advance(61_000);
    const c = await ask(r, n, s, "ask-person", "Coffee?");
    assert.equal(await planner.tick(), 1);
    assert.equal(sent[1].title, `${nora.displayName} asks you`);
    // Everything decided: the pair is forgotten, nothing goes out later.
    for (const id of [a, b, c]) s.core.store.updateInbound(id, { state: "declined", reason: "declined" });
    r.clock.advance(61_000);
    assert.equal(await planner.tick(), 0);
    assert.equal(sent.length, 2);
  } finally { await r.close(); }
});
