/** Etap 4: the status line of `modularos ask --wait`, from the outgoing task (codes only) to the sentence. */
import test from "node:test";
import assert from "node:assert/strict";
import { ASK_FINAL, ASK_STAGES, askLine, askStage, safeAskName } from "./ask-line";
import type { OutboundTask } from "./types";

const MIN = 60_000;
const task = (o: Partial<OutboundTask>) => ({ state: "queued", lastTry: null, heldReason: null, remoteAgent: null, statusAt: {}, executorKind: null, ...o }) as unknown as OutboundTask;

test("main path: Sent → Delivered → Sam's agent started → Working N min → Answered", () => {
  const now = 10 * MIN;
  const lines = [
    task({ state: "queued" }),
    task({ state: "delivered" }),
    task({ state: "allowed", remoteAgent: { stage: "queued", since: 0 } as never }),
    task({ state: "allowed", remoteAgent: { stage: "working", since: now - 3 * MIN - 5 } as never }),
    task({ state: "answered" }),
  ].map((t) => askLine(askStage(t, now), "Sam"));
  assert.deepEqual(lines, ["Sent", "Delivered", "Sam’s agent started", "Working 3 min", "Answered"]);
});

test("why it waits and what the other side does", () => {
  const now = 0;
  const l = (o: Partial<OutboundTask>, byHand = false) => askLine(askStage(task(o), now, { byHand }), "Sam");
  assert.equal(l({ state: "waiting-for-peer", lastTry: { at: 0, why: "offline" } as never }), "Waiting for Sam’s Mac · asleep or offline");
  assert.equal(l({ state: "queued", lastTry: { at: 0, why: "closed" } as never }), "Waiting for Sam’s Mac · app closed");
  assert.equal(l({ state: "held", heldReason: "update-needed" as never }), "Waiting for Sam’s Mac · update needed");
  assert.equal(l({ state: "held", heldReason: "not-paired" as never }), "Waiting for Sam’s Mac · needs reconnect");
  assert.equal(l({ state: "delivered" }, true), "Delivered · Sam answers by hand", "protocol 1: the old path");
  assert.equal(l({ state: "seen" }), "Waiting for Sam to allow");
  assert.equal(l({ state: "allowed", remoteAgent: { stage: "needs-person", since: 0 } as never }), "Sam’s agent passed it to Sam");
  assert.equal(l({ state: "allowed", remoteAgent: { stage: "asks-owner", since: 0 } as never }), "Sam’s agent is checking with Sam");
  assert.equal(l({ state: "working", statusAt: { working: 0 } as never }), "Working");
  for (const s of ["declined", "expired", "failed", "canceled"] as const) assert.equal(ASK_FINAL.has(askStage(task({ state: s }), 0).stage), true);
  for (const s of ASK_STAGES) assert.equal(typeof askLine({ stage: s }, ""), "string");
});

test("a name from another person reaches the terminal only as letters, digits and a few signs", () => {
  assert.equal(safeAskName("Sam\u001b[31m Ó'Brien-Lee‮"), "Sam31m Ó'Brien-Lee");
  assert.equal(safeAskName("x".repeat(80)).length, 32);
  assert.equal(safeAskName(5), "");
  assert.equal(askLine({ stage: "allow" }, "\u0007"), "Waiting for them to allow");
});
