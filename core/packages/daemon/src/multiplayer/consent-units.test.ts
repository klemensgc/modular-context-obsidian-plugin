/** Multiplayer consent, pure conditions without a rig, a network or a Codex process: an approval is bound to the
 *  executor the person saw (another session's hash = 409 `content-changed`, nothing written), and an answer with a
 *  strong secret never leaves (409 `strong-secret`, nothing written). A fast check, so a regression here is never
 *  mistaken for a slow or busy machine. */
import test from "node:test";
import assert from "node:assert/strict";
import { Consent } from "./consent";
import type { MultiplayerCore } from "./core";
import type { Executor } from "./executor";
import { GrantBook } from "./grants";
import type { FlowHost, FlowSession } from "./host";
import { OutboundError } from "./outbound";
import type { InboundTask, PeerRecord } from "./types";

const NOW = 1_700_000_000_000;
const SECRET = ["ghp_", "A1b2C3d4E5f6G7h8I9j0", "K1l2M3n4O5p6Q7r8S9t0"].join("");
const S1: FlowSession = { sid: "11111111-aaaa-4aaa-8aaa-111111111111", name: "api", cwd: "/Users/nobody/work/api", agent: "claude", idle: true, terminalApp: false, permissionMode: "default" };
const S2: FlowSession = { sid: "22222222-bbbb-4bbb-8bbb-222222222222", name: "web", cwd: "/Users/nobody/work/web", agent: "claude", idle: true, terminalApp: false, permissionMode: "default" };

function task(kind: InboundTask["kind"]): InboundTask {
  return { id: "in_0001", owner: "nora@example.test", peerId: "peer_0123456789abcdef", senderTaskId: "out_1", contextId: "ctx_1", messageId: "msg_1",
    kind, quote: "What changed in the build?", attachment: null, contentHash: "C".repeat(43), depth: 0, parentLogin: null, referenceTaskIds: [],
    hasReturnTo: false, state: "received", reason: null, declineText: null, decideBy: NOW + 600_000, deliveredAt: NOW, seenAt: null, allowedAt: null,
    workingAt: null, answeredAt: null, updatedAt: NOW, agentSid: null, promptMarker: null, answer: null };
}

/** A consent over stand-ins: the task, its pair and two sessions; every write is recorded (none is expected). */
function consentOf(t: InboundTask): { c: Consent; writes: string[] } {
  const writes: string[] = [];
  const peer = { peerId: t.peerId, login: t.owner, displayName: "Nora", state: "active", key: null } as unknown as PeerRecord;
  const core = {
    beta: true, agentRequests: true, enabled: true, hub: null, displayName: "Sam",
    store: {
      config: () => ({ acceptRequests: true, reviewAnswers: false }),
      getInbound: (id: string) => (id === t.id ? t : null),
      commitInbound: async () => { writes.push("commitInbound"); return t; },
      updateInbound: () => { writes.push("updateInbound"); return t; },
    },
    handler: { expireIfDue: (x: InboundTask) => x },
    trust: { byId: (id: string) => (id === t.peerId ? peer : null) },
    journal: { append: async () => undefined },
    sealText: async () => { writes.push("sealText"); return null; },
  } as unknown as MultiplayerCore;
  const host = { sessions: () => [S1, S2] } as unknown as FlowHost;
  const exec = { start: () => { writes.push("exec.start"); } } as unknown as Executor;
  return { c: new Consent(core, exec, new GrantBook(() => NOW), host, () => NOW, null), writes };
}

const refused = (status: number, code: string) => (e: unknown) => e instanceof OutboundError && e.status === status && e.code === code;

test("allow: the hash of one session's card never approves another session (409 content-changed, nothing written)", async () => {
  const t = task("ask-agent");
  const { c, writes } = consentOf(t);
  const rows = (await c.agents(t.id) as { agents: { sid: string; contentHash: string }[] }).agents;
  const h1 = rows.find((r) => r.sid === S1.sid)!.contentHash, h2 = rows.find((r) => r.sid === S2.sid)!.contentHash;
  assert.ok(h1 && h2 && h1 !== h2, "each session has its own hash");
  await assert.rejects(c.allow(t.id, { contentHash: h1, executor: { kind: "claude-session", sid: S2.sid } }), refused(409, "content-changed"));
  await assert.rejects(c.allow(t.id, { contentHash: t.contentHash, executor: { kind: "claude-session", sid: S1.sid } }), refused(409, "content-changed"),
    "the bare content hash is not the approval of any executor");
  assert.deepEqual(writes, []);
  // Control: the hash of the session picked passes the check and is written.
  await c.allow(t.id, { contentHash: h2, executor: { kind: "claude-session", sid: S2.sid } });
  assert.deepEqual(writes, ["commitInbound", "exec.start"]);
});

test("answer: a strong secret never leaves (409 strong-secret, nothing sealed or written), also with confirm", async () => {
  const t = task("ask-person");
  const { c, writes } = consentOf(t);
  const hash = c.consentHash(t);
  await assert.rejects(c.answer(t.id, { contentHash: hash, text: `use ${SECRET} for the build` }), refused(409, "strong-secret"));
  await assert.rejects(c.answer(t.id, { contentHash: hash, text: SECRET, confirm: "x".repeat(43) }), refused(409, "strong-secret"));
  assert.deepEqual(writes, []);
  // Control: a plain answer is sealed and written.
  await c.answer(t.id, { contentHash: hash, text: "The cache key changed." });
  assert.deepEqual(writes, ["sealText", "commitInbound"]);
});
