/** Taking trust back ends what the other Mac asked for: a prompt waiting for a busy session is never typed once the
 *  role, the switch or the pair is gone, and a prompt that works is interrupted (Esc). Rig as in own.test.ts (a
 *  controls d): in-process instances with real HTTP, a fake clock and a stand-in host. */
import test from "node:test";
import assert from "node:assert/strict";
import { KeySigner } from "./signer";
import { mintHumanApproval } from "./trust-store";
import { delivered, HUMAN, pairNodes, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import type { OutboundTask } from "./types";

const LOGINS = { d: "a@example.test" };
const SID_D = "dddddddd-4444-4444-8444-444444444444";
const peerAt = (on: FlowNode, of: FlowNode) => on.core.trust.list().find((p) => p.address === of.address)!;

async function ownRig(): Promise<FlowRig> {
  const r = await startFlowRig(["a", "d"], undefined, { logins: LOGINS });
  const { a, d } = r.n;
  await pairNodes(r, a, d);
  const pa = peerAt(d, a);
  await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
  await d.core.setConfig({ ownControl: true });
  d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
  return r;
}

function ownSend(r: FlowRig, from: FlowNode, to: FlowNode, text: string): OutboundTask {
  const peerId = peerAt(from, to).peerId;
  return from.core.enqueueOutbound({ peerId, kind: "own-prompt", quote: text, attachment: null, returnTo: null, ownSid: SID_D },
    mintHumanApproval(HUMAN, "own-send", peerId, r.clock.now()));
}

/** Sends one own-prompt to a busy session and holds the retry pause; `release` lets the next try run. */
async function waitingPrompt(r: FlowRig): Promise<{ inboundId: string; release: () => void }> {
  const { a, d } = r.n;
  d.host.refuse = ["busy"];
  let release!: () => void;
  const held = new Promise<void>((res) => { release = res; });
  let pauses = 0;
  d.host.sleep = async () => { pauses++; await held; };
  const t = ownSend(r, a, d, "rm -rf build && deploy");
  await delivered(a, t.id);
  for (let i = 0; i < 200 && pauses === 0; i++) await new Promise((x) => setTimeout(x, 5));
  const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
  assert.equal(inbound.state, "allowed", "waiting for the busy session");
  assert.equal(d.host.sends.filter((s) => s.result.outcome === "sent").length, 0, "nothing typed yet");
  return { inboundId: inbound.id, release };
}

const typedOwn = (n: FlowNode) => n.host.sends.filter((s) => s.caller === "own" && s.result.outcome === "sent");

test("own role dropped and ownControl off while the own-prompt waits for a busy session: the prompt is never typed", async () => {
  const r = await ownRig();
  try {
    const { a, d } = r.n;
    const w = await waitingPrompt(r);
    d.core.trust.dropOwn(peerAt(d, a).peerId);
    await d.core.setConfig({ ownControl: false });
    assert.equal(peerAt(d, a).role, "person");
    await d.core.lowering;
    w.release();
    await settle(d);
    assert.equal(typedOwn(d).length, 0, `own-prompt typed after the trust was taken back (state ${d.core.store.getInbound(w.inboundId)!.state})`);
    assert.notEqual(d.core.store.getInbound(w.inboundId)!.state, "allowed", "the waiting prompt ended");
  } finally { await r.close(); }
});

test("only ownControl turned off while the own-prompt waits: the prompt ends and is never typed", async () => {
  const r = await ownRig();
  try {
    const { d } = r.n;
    const w = await waitingPrompt(r);
    await d.core.setConfig({ ownControl: false });
    await d.core.lowering;
    assert.notEqual(d.core.store.getInbound(w.inboundId)!.state, "allowed", "turning the switch off ends the waiting prompt");
    w.release();
    await settle(d);
    assert.equal(typedOwn(d).length, 0);
  } finally { await r.close(); }
});

test("the pair paused while the own-prompt waits: the prompt ends and is never typed", async () => {
  const r = await ownRig();
  try {
    const { a, d } = r.n;
    const w = await waitingPrompt(r);
    const pa = peerAt(d, a);
    d.core.trust.setState(mintHumanApproval(HUMAN, "pause", pa.peerId, r.clock.now())!, pa.peerId, "paused");
    await d.core.lowering;
    assert.notEqual(d.core.store.getInbound(w.inboundId)!.state, "allowed", "a pause ends the waiting prompt");
    w.release();
    await settle(d);
    assert.equal(typedOwn(d).length, 0);
  } finally { await r.close(); }
});

test("the role dropped while the own-prompt works: its turn is interrupted (Esc)", async () => {
  const r = await ownRig();
  try {
    const { a, d } = r.n;
    const t = ownSend(r, a, d, "long job");
    await delivered(a, t.id);
    await settle(...Object.values(r.n));
    const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    assert.equal(d.core.store.getInbound(inbound.id)!.state, "working");
    d.core.trust.dropOwn(peerAt(d, a).peerId);
    await d.core.lowering;
    assert.notEqual(d.core.store.getInbound(inbound.id)!.state, "working");
    assert.deepEqual(d.host.interrupts, [SID_D], "dropping the role interrupts the running turn");
  } finally { await r.close(); }
});

test("removing the pair while its own-prompt works ends the task and interrupts the session (Esc)", async () => {
  const r = await ownRig();
  try {
    const { a, d } = r.n;
    const t = ownSend(r, a, d, "long job");
    await delivered(a, t.id);
    await settle(...Object.values(r.n));
    const inbound = d.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
    assert.equal(d.core.store.getInbound(inbound.id)!.state, "working");
    await d.core.removePair(mintHumanApproval(HUMAN, "remove", peerAt(d, a).peerId, r.clock.now())!, peerAt(d, a).peerId);
    await settle(d);
    assert.equal(d.core.store.getInbound(inbound.id)!.state, "failed");
    assert.deepEqual(d.host.interrupts, [SID_D], "removing the controlling Mac interrupts its running turn (Esc)");
  } finally { await r.close(); }
});

test("a person's request of a pair with a waiting key change is allowed only when the pair was active before it", async () => {
  const r = await ownRig();
  try {
    const { a, d } = r.n;
    const pa = peerAt(d, a);
    const task = { peerId: pa.peerId, kind: "ask-person" } as Parameters<typeof d.core.inboundPermitted>[0];
    assert.equal(d.core.inboundPermitted(task), true);
    d.core.trust.markKeyChanged(pa.peerId, KeySigner.generate().publicJwk());
    assert.deepEqual([peerAt(d, a).state, peerAt(d, a).keyChangedFrom], ["key-changed", "active"]);
    assert.equal(d.core.inboundPermitted(task), true, "an offered key alone does not stop an active pair's request");
    await d.core.trust.dropKeyCandidate(pa.peerId);
    d.core.trust.setState(mintHumanApproval(HUMAN, "pause", pa.peerId, r.clock.now())!, pa.peerId, "paused");
    assert.equal(d.core.inboundPermitted(task), false);
    d.core.trust.markKeyChanged(pa.peerId, KeySigner.generate().publicJwk());
    assert.deepEqual([peerAt(d, a).state, peerAt(d, a).keyChangedFrom], ["key-changed", "paused"]);
    assert.equal(d.core.inboundPermitted(task), false, "a key offered to a paused pair does not lift the pause");
  } finally { await r.close(); }
});

test("trust taken back right before the prompt is typed (no sweep in between): the task ends with the reason of the lost trust", async () => {
  for (const [lose, reason] of [["remove", "pair-removed"], ["key", "key-changed"], ["pause", "agent-unavailable"]] as const) {
    const r = await ownRig();
    try {
      const { a, d } = r.n;
      const w = await waitingPrompt(r);
      d.core.events.onTrustLowered = undefined;
      const pa = peerAt(d, a);
      if (lose === "remove") d.core.trust.remove(mintHumanApproval(HUMAN, "remove", pa.peerId, r.clock.now())!, pa.peerId);
      else if (lose === "key") d.core.trust.markKeyChanged(pa.peerId, KeySigner.generate().publicJwk());
      else d.core.trust.setState(mintHumanApproval(HUMAN, "pause", pa.peerId, r.clock.now())!, pa.peerId, "paused");
      w.release();
      await settle(d);
      const t = d.core.store.getInbound(w.inboundId)!;
      assert.deepEqual([t.state, t.reason], ["failed", reason], lose);
      assert.equal(typedOwn(d).length, 0, lose);
    } finally { await r.close(); }
  }
});
