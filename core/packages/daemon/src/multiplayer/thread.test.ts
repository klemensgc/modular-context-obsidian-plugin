/** The conversation with one pair (`buildThread`, I1) on stand-in rows: a damaged row (no text, no date) is left out
 *  and the rest of the pair still shows; only the rows of the window are built, so an incoming request is checked for
 *  expiry only when it is shown. The shape of an item stays as `testing/contract/thread.json` has it. */
import test from "node:test";
import assert from "node:assert/strict";
import { buildThread, type ThreadDeps } from "./thread";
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
