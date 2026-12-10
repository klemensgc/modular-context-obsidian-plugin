/** The conversation with one pair (`buildThread`, I1) on stand-in rows: a damaged row (no text, no date) is left out
 *  and the rest of the pair still shows; only the rows of the window are built, so an incoming request is checked for
 *  expiry only when it is shown. The shape of an item stays as `testing/contract/thread.json` has it; `wait` and
 *  `decideBy` appear only while something holds the item. */
import test from "node:test";
import assert from "node:assert/strict";
import { remoteMeta, taskMeta } from "./a2a-map";
import { buildThread, outDecideBy, outWait, type ThreadDeps } from "./thread";
import type { InboundTask, OutboundTask } from "./types";

const PEER = "peer_0123456789abcdef";
const T0 = 1_800_000_000_000;

function inbound(n: number, over: Partial<InboundTask> = {}): InboundTask {
  return { id: `mpt_${String(n).padStart(24, "0")}`, owner: "sam@example.test", peerId: PEER, senderTaskId: `s${n}`, contextId: `c${n}`,
    messageId: `m${n}`, kind: "ask-person", quote: `question ${n}`, attachment: null, contentHash: "h", depth: 0, parentLogin: null,
    referenceTaskIds: [], hasReturnTo: false, state: "answered", reason: null, declineText: null, decideBy: T0 + n * 1000 + 600_000,
    deliveredAt: T0 + n * 1000, seenAt: null, allowedAt: null, workingAt: null, answeredAt: T0 + n * 1000 + 10, updatedAt: T0,
    agentSid: null, promptMarker: null, answer: { text: `answer ${n}`, truncated: false, masked: 0 }, ...over };
}

function outbound(n: number): OutboundTask {
  return { id: `mpo_${String(n).padStart(24, "0")}`, peerId: PEER, kind: "ask-person", quote: `mine ${n}`, state: "sent", createdAt: T0 + n * 1000 + 500,
    statusAt: {}, declineText: null, answer: null } as unknown as OutboundTask;
}

function deps(ins: InboundTask[], outs: OutboundTask[]): ThreadDeps & { checked: string[] } {
  const checked: string[] = [];
  return {
    checked,
    inbound: () => ins, outbound: () => outs, displayName: () => "Sam", known: () => true,
    current: (t) => { checked.push(t.id); return t; },
    ladder: () => [{ label: "Sent", at: T0 }], now: () => T0,
  };
}

test("300 rows with one damaged: the rest of the pair shows, the window keeps its size, expiry is checked only for the window", () => {
  const ins: InboundTask[] = [];
  for (let n = 1; n <= 300; n++) ins.push(inbound(n));
  // A damaged row in the window: no text.
  (ins[297] as unknown as { quote: unknown }).quote = undefined;
  // A damaged row out of order: no delivery date.
  (ins[10] as unknown as { deliveredAt: unknown }).deliveredAt = undefined;
  const d = deps(ins, []);
  const v = buildThread(d, PEER, 40);
  assert.equal(v.items.length, 40);
  assert.equal(v.more, true);
  assert.ok(!v.items.some((x) => x.id === ins[297].id), "the damaged row is left out");
  assert.deepEqual(v.items.map((x) => x.quote).slice(-3), ["question 297", "question 299", "question 300"]);
  assert.equal(v.items[0].quote, "question 260", "the window takes one older row in place of the damaged one");
  for (let i = 1; i < v.items.length; i++) assert.ok(v.items[i - 1].at <= v.items[i].at, "oldest first");
  // Expiry is asked only for the rows built (the window and the one damaged row tried in it), never for all 300.
  assert.ok(d.checked.length <= 41, `checked ${d.checked.length}`);
  assert.ok(!d.checked.includes(ins[0].id));
  // The item keeps the I1 shape.
  assert.deepEqual(Object.keys(v.items[0]).sort(), ["answer", "at", "declineText", "dir", "id", "kind", "ladder", "quote", "remainingMs", "state"]);
  assert.deepEqual(Object.keys(v.items[0].answer!).sort(), ["at", "masked", "text", "truncated", "viaAgent"]);
});

test("damaged rows of both directions are left out; a damaged answer too; the limit and more still hold", () => {
  const ins = [inbound(1), inbound(2, { answer: { text: undefined as unknown as string, truncated: false, masked: 0 } }), inbound(3)];
  const outs = [outbound(1), outbound(2), outbound(3)];
  (outs[1] as unknown as { quote: unknown }).quote = null;
  (outs[2] as unknown as { createdAt: unknown }).createdAt = "yesterday";
  const v = buildThread(deps(ins, outs), PEER, 100);
  assert.deepEqual(v.items.map((x) => [x.dir, x.quote]), [["in", "question 1"], ["out", "mine 1"], ["in", "question 3"]]);
  assert.equal(v.more, false);
  const two = buildThread(deps(ins, outs), PEER, 2);
  assert.deepEqual([two.items.map((x) => x.quote), two.more], [["mine 1", "question 3"], true]);
});

test("an outgoing item says why it waits and the other Mac's deadline only while that is so; the keys stay optional", () => {
  const base = { ...outbound(9), state: "held", heldReason: "not-paired", lastTry: { at: T0, why: "repair" } } as unknown as OutboundTask;
  assert.deepEqual(outWait(base), { why: "repair", reason: "not-paired" });
  assert.deepEqual(outWait({ ...base, state: "waiting-for-peer", heldReason: null, lastTry: { at: T0, why: "offline" } }), { why: "offline", reason: null });
  assert.equal(outWait({ ...base, state: "waiting-for-peer", heldReason: null, lastTry: null }), null, "a first try not made yet");
  assert.deepEqual(outWait({ ...base, state: "allowed", remoteWait: "draft" }), { why: null, reason: "draft" });
  assert.equal(outWait({ ...base, state: "working", remoteWait: "draft" }), null);
  assert.equal(outDecideBy({ ...base, state: "seen", remoteDecideBy: T0 + 600_000 }), T0 + 600_000, "an older Mac's 10 minutes, as it sent them");
  assert.equal(outDecideBy({ ...base, state: "allowed", remoteDecideBy: T0 + 600_000 }), null, "decided: no deadline");
  assert.equal(outDecideBy({ ...base, state: "delivered" }), null, "not told yet");
  const v = buildThread(deps([inbound(1, { state: "allowed", execWait: { reason: "busy", since: T0, tries: 3 } })],
    [{ ...base, state: "delivered", remoteDecideBy: T0 + 86_400_000 } as OutboundTask, outbound(2)]), PEER, 10);
  const byId = new Map(v.items.map((x) => [x.id, x]));
  assert.deepEqual(byId.get(inbound(1).id)!.wait, { why: null, reason: "busy" });
  assert.equal(byId.get(base.id)!.decideBy, T0 + 86_400_000);
  assert.equal("wait" in byId.get(base.id)!, false);
  assert.deepEqual(Object.keys(byId.get(outbound(2).id)!).sort(), ["answer", "at", "declineText", "dir", "id", "kind", "ladder", "quote", "remainingMs", "state"],
    "nothing waits: the item keeps the I1 shape");
});

test("the other Mac's task metadata: without `wait` and `decideBy` (an older Mac) it reads as before; `wait` only as a known guard name, any other text as `busy`", () => {
  const old = { kind: "ask-agent", awaiting: "recipient-approval", deliveredAt: T0, seenAt: null, allowedAt: null, workingAt: null, answeredAt: null,
    reason: null, declineText: null, depth: 0 };
  const parsed = remoteMeta(old);
  assert.deepEqual(parsed, { kind: "ask-agent", awaiting: "recipient-approval", deliveredAt: T0, depth: 0 });
  assert.equal("wait" in parsed, false);
  assert.equal("decideBy" in parsed, false);
  assert.equal(remoteMeta({ ...old, decideBy: T0 + 600_000 }).decideBy, T0 + 600_000, "an older Mac's own deadline is kept");
  assert.equal(remoteMeta({ ...old, wait: "draft" }).wait, "draft");
  assert.equal(remoteMeta({ ...old, wait: "something new\u0000" }).wait, "busy");
  assert.equal("wait" in remoteMeta({ ...old, wait: { reason: "x" } }), false, "not a string: dropped");
  // The recipient sends `wait` only while an approved request is held back.
  const held = { ...inbound(3, { state: "allowed", allowedAt: T0, execWait: { reason: "pending", since: T0, tries: 1 } }) };
  assert.equal(taskMeta(held).wait, "pending");
  assert.equal("wait" in taskMeta({ ...held, state: "working" }), false);
  assert.equal("wait" in taskMeta(inbound(4)), false);
});

test("etap 3: hidden, reason, needs, executor, workingAt and agentBar appear only where they say something", () => {
  const sa = (stage: string, over: Partial<InboundTask> = {}) => inbound(20, { state: "allowed", answer: null, answeredAt: null,
    executor: { kind: "superagent", auto: false, projects: ["/Users/you/clinic-site"] }, agentStage: { stage: stage as "working", since: T0 }, ...over });
  const d = { ...deps([
    inbound(1, { state: "received", answer: null, answeredAt: null }),
    sa("needs-person"),
    { ...sa("asks-owner"), id: "mpt_000000000000000000000021", ownerAsk: { text: "Which branch?", askedAt: T0 } },
    inbound(22, { state: "answer-ready", workingAt: T0 + 5 }),
    inbound(23, { state: "failed", reason: "no-agent", answer: null, answeredAt: null }),
    inbound(24, { state: "working", agentSid: "sess_1", workingAt: T0 + 7, answer: null, answeredAt: null }),
  ], [
    { ...outbound(30), state: "answered", hidden: 1, statusAt: { working: T0 + 40 } } as unknown as OutboundTask,
    { ...outbound(31), state: "failed", failReason: "not-in-beta" } as unknown as OutboundTask,
  ]), agentBar: () => "no-claude", alwaysAllow: () => false, sessionName: (sid: string) => sid === "sess_1" ? "billing" : null,
    projectLabels: (p: string[]) => p.map((x) => x.split("/").pop()!) };
  const v = buildThread(d, PEER, 100);
  const by = (id: string) => v.items.find((x) => x.id === id)!;
  assert.equal(by(inbound(1).id).needs, "decide");
  assert.equal(by(inbound(20).id).needs, "start");
  assert.deepEqual(by(inbound(20).id).executor, { kind: "superagent", projects: ["clinic-site"] });
  assert.equal(by("mpt_000000000000000000000021").needs, "reply");
  assert.equal(by(inbound(22).id).needs, "send");
  assert.equal(by(inbound(22).id).workingAt, T0 + 5);
  assert.equal(by(inbound(23).id).reason, "no-agent");
  assert.equal(by(inbound(23).id).needs, undefined);
  assert.deepEqual(by(inbound(24).id).executor, { kind: "claude-session", session: "billing" });
  assert.equal(by(outbound(30).id).hidden, 1);
  assert.equal(by(outbound(30).id).workingAt, T0 + 40);
  assert.equal(by(outbound(31).id).reason, "not-in-beta");
  assert.equal(v.agentBar, "no-claude", "an open card waits for a decision");
  // Without an open card and without Always allow nothing is said; with Always allow it is.
  const quiet = buildThread({ ...deps([inbound(2)], []), agentBar: () => "no-claude", alwaysAllow: () => false }, PEER, 100);
  assert.equal("agentBar" in quiet, false);
  const always = buildThread({ ...deps([inbound(2)], []), agentBar: () => "no-projects", alwaysAllow: () => true }, PEER, 100);
  assert.equal(always.agentBar, "no-projects");
  // Older deps (no etap 3 functions): the item and the view keep their shape.
  const old = buildThread(deps([inbound(24, { state: "working", agentSid: "sess_1", answer: null, answeredAt: null })], []), PEER, 100);
  assert.deepEqual(old.items[0].executor, { kind: "claude-session" });
  assert.equal("agentBar" in old, false);
});
