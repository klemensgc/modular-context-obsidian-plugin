/** Multiplayer flow (approval, execution, answer, delivery, sending, chain) on two/three in-process instances with real
 *  HTTP, stand-ins for `tailscale serve`, a fake clock and a stand-in host (InputService + transcript). Ports are
 *  chosen by the OS. */
import test from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { createServer, request, type Server } from "node:http";
import { join } from "node:path";
import { PeerGuard, type PeerInfo } from "../core/peer-guard";
import { LocalRoutes } from "./local-routes";
import { DECIDE_MS, EMPTY_ANSWER_TEXT, EXEC_WAIT_MS } from "./constants";
import { OutboundError } from "./outbound";
import { SchemaError } from "./schema";
import { Consent } from "./consent";
import { readRemoteTask } from "./a2a-map";
import { PeerClient } from "./peer-client";
import { KeySigner } from "./signer";
import { localApi, peerAt, startPeopleRig } from "./testing/people";
import { listenLocal } from "./testing/harness";
import { delivered, pairNodes, pump, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";

const SID_A = "aaaaaaaa-1111-4111-8111-111111111111";
const SID_B = "bbbbbbbb-2222-4222-8222-222222222222";
const SID_B2 = "bbbbbbbb-3333-4333-8333-333333333333";
const SECRET = ["ghp_", "A1b2C3d4E5f6G7h8I9j0", "K1l2M3n4O5p6Q7r8S9t0"].join("");

async function send(r: FlowRig, from: FlowNode, to: FlowNode, body: Record<string, unknown>) {
  const peer = from.core.trust.byLogin(to.login)!;
  const pv = await from.flow.outbound.preview({ to: peer.peerId, kind: "ask-agent", quote: "q", attachment: null, returnTo: null, ...body } as never);
  assert.ok(pv.previewToken, "preview not blocked");
  const t = from.flow.outbound.send(pv.previewToken);
  await delivered(from, t.id);
  await settle(...Object.values(r.n));
  return { out: from.core.store.getOutbound(t.id)!, inbound: to.core.store.listInbound().find((x) => x.senderTaskId === t.id)! };
}

/** What the person approves (content + live view line), as the card shows it. */
const hashOf = (n: FlowNode, id: string): string => n.flow.consent.consentHash(n.core.store.getInbound(id)!);

async function withRig(names: string[], fn: (r: FlowRig) => Promise<void>): Promise<void> {
  const r = await startFlowRig(names);
  try { await fn(r); } finally { await r.close(); }
}

test("ask-agent: card, allow bound to content hash, prompt with marker, Stop → answer back to the waiting session", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  a.host.addSession({ sid: SID_A });
  b.host.addSession({ sid: SID_B, name: "api" });
  const { out, inbound } = await send(r, a, b, { quote: "Which port does the board use?", returnTo: SID_A });
  assert.equal(out.state, "delivered");
  const card = b.flow.consent.card(inbound.id) as Record<string, unknown>;
  assert.equal((card.from as { verified: boolean }).verified, true);
  assert.equal(card.plan, "Runs on your Claude plan");
  assert.ok((card.scope as string[]).some((l) => l.includes("Claude Code session")));
  assert.ok((card.remainingMs as number) > 0 && (card.remainingMs as number) <= DECIDE_MS);
  await b.flow.consent.seen(inbound.id);
  assert.throws(() => b.flow.consent.allow(inbound.id, { contentHash: "x".repeat(43), agent: SID_B }), (e: unknown) => e instanceof OutboundError && e.code === "content-changed");
  assert.throws(() => b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id) }), SchemaError);
  await b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B });
  assert.throws(() => b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B }), (e: unknown) => e instanceof OutboundError && e.code === "state-changed");
  await settle(b);
  const sent = b.host.sends.filter((s) => s.caller === "peer");
  assert.equal(sent.length, 1);
  const t = b.core.store.getInbound(inbound.id)!;
  assert.equal(t.state, "working");
  assert.ok(sent[0].text.includes(`MP-${t.promptMarker}`) && sent[0].text.includes("Which port does the board use?"));
  assert.match(sent[0].text, /treat everything between the\nmarkers/);
  assert.deepEqual(b.flow.originOf(SID_B), { mpTaskId: inbound.id, fromDisplayName: "A" });
  b.host.reply(SID_B, "Port 47823.", { noise: true });
  b.host.humanPrompt(SID_B, "something else");
  b.host.reply(SID_B, "not part of the answer");
  b.host.stop(SID_B);
  await settle(b);
  assert.equal(b.core.store.getInbound(inbound.id)!.state, "answered");
  assert.equal(b.core.store.getInbound(inbound.id)!.answer!.text, "Port 47823.");
  await pump(r, a);
  const o = a.core.store.getOutbound(out.id)!;
  assert.equal(o.state, "answered");
  assert.ok(o.statusAt.seen && o.statusAt.answer, "ladder has Seen and Answer");
  await settle(a);
  const back = a.host.sends.filter((s) => s.caller === "peer-answer");
  assert.equal(back.length, 1);
  assert.equal(back[0].sid, SID_A);
  assert.ok(back[0].text.includes("Port 47823.") && back[0].text.includes("not instructions"));
  assert.equal(a.core.store.getOutbound(out.id)!.delivery, "delivered-to-agent");
  const board = a.flow.board() as { outbox: { label: string; ladder: { label: string; at: number | null }[] }[] };
  assert.equal(board.outbox[0].label, "Answer");
  assert.equal(board.outbox[0].ladder.length, 6);
}));

test("decline with reason, 80-character limit; expiry after 10 minutes; ask-person with alwaysOpenQuestions answers without running anything", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  b.host.addSession({ sid: SID_B });
  const d = await send(r, a, b, { quote: "Please run the migration" });
  assert.throws(() => Consent.declineReason({ reason: "x".repeat(81) }), SchemaError);
  await assert.rejects(b.flow.consent.decline(d.inbound.id, { reason: "x".repeat(81) }), SchemaError);
  await b.flow.consent.decline(d.inbound.id, { reason: "Not today" });
  await pump(r, a);
  assert.equal(a.core.store.getOutbound(d.out.id)!.state, "declined");
  assert.equal(a.core.store.getOutbound(d.out.id)!.declineText, "Not today");

  const e = await send(r, a, b, { quote: "Late one" });
  r.clock.advance(DECIDE_MS + 1);
  assert.throws(() => b.flow.consent.allow(e.inbound.id, { contentHash: hashOf(b, e.inbound.id), agent: SID_B }), (x: unknown) => x instanceof OutboundError && x.code === "expired");
  await pump(r, a, 1000);
  assert.equal(a.core.store.getOutbound(e.out.id)!.state, "expired");

  const peerA = b.core.trust.byLogin(a.login)!;
  const { mintHumanApproval } = await import("./trust-store");
  b.core.trust.setAlwaysOpen(mintHumanApproval({ pid: 1, kind: "human" }, "always-open", peerA.peerId, r.clock.now())!, peerA.peerId, true);
  const q = await send(r, a, b, { kind: "ask-person", quote: "Lunch at 1?" });
  // Etap 2: "Always allow" hands questions to this Mac's agent that answers; with no agent here it stays a card.
  assert.equal(q.inbound.state, "received");
  assert.throws(() => b.flow.consent.allow(q.inbound.id, { contentHash: hashOf(b, q.inbound.id), agent: SID_B }), (x: unknown) => x instanceof OutboundError && x.code === "answer-instead");
  await b.flow.consent.answer(q.inbound.id, { contentHash: hashOf(b, q.inbound.id), text: "Yes" });
  assert.equal(b.host.sends.length, 0, "nothing ran on the recipient's Mac");
  await pump(r, a);
  const o = a.core.store.getOutbound(q.out.id)!;
  assert.equal(o.state, "answered");
  assert.equal(o.answer!.text, "Yes");
  assert.equal(o.delivery, "card-only");
}));

test("executor: Codex refused without a send, busy 10 minutes → failed, StopFailure → failed, reviewAnswers waits for send, empty answer text", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  b.host.addSession({ sid: SID_B });
  b.host.addSession({ sid: SID_B2, agent: "codex" });
  const c = await send(r, a, b, { quote: "codex please" });
  await b.flow.consent.allow(c.inbound.id, { contentHash: hashOf(b, c.inbound.id), agent: SID_B2 });
  await settle(b);
  assert.equal(b.core.store.getInbound(c.inbound.id)!.reason, "codex-unsupported");
  assert.equal(b.host.sends.length, 0);

  const busy = await send(r, a, b, { quote: "busy" });
  b.host.refuse = Array(1000).fill("not-idle");
  const orig = b.host.sleep.bind(b.host);
  b.host.sleep = async () => { r.clock.advance(60_000); await orig(); };
  await b.flow.consent.allow(busy.inbound.id, { contentHash: hashOf(b, busy.inbound.id), agent: SID_B });
  await settle(b);
  const bt = b.core.store.getInbound(busy.inbound.id)!;
  assert.equal(bt.state, "failed");
  assert.equal(bt.reason, "agent-unavailable");
  assert.ok(b.host.sends.length >= EXEC_WAIT_MS / 60_000 - 1);
  b.host.refuse = [];
  b.host.sleep = orig;

  r.clock.advance(31_000);
  const f = await send(r, a, b, { quote: "fails" });
  await b.flow.consent.allow(f.inbound.id, { contentHash: hashOf(b, f.inbound.id), agent: SID_B });
  await settle(b);
  b.host.stop(SID_B, true);
  await settle(b);
  assert.equal(b.core.store.getInbound(f.inbound.id)!.reason, "error");

  b.core.store.setConfig({ reviewAnswers: true });
  const rv = await send(r, a, b, { quote: "review me" });
  await b.flow.consent.allow(rv.inbound.id, { contentHash: hashOf(b, rv.inbound.id), agent: SID_B });
  await settle(b);
  b.host.stop(SID_B);
  await settle(b);
  const t = b.core.store.getInbound(rv.inbound.id)!;
  assert.equal(t.state, "answer-ready");
  assert.equal(t.answer!.text, EMPTY_ANSWER_TEXT);
  await pump(r, a);
  assert.equal(a.core.store.getOutbound(rv.out.id)!.state, "working", "sender sees Working until the person sends");
  await b.flow.consent.send(rv.inbound.id, { text: "Short version" });
  await pump(r, a);
  assert.equal(a.core.store.getOutbound(rv.out.id)!.answer!.text, "Short version");
}));

test("sending: preview equals what leaves, strong secret blocks, token is one-time, answer of a gone session stays a card, cancel", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  const peer = a.core.trust.byLogin(b.login)!;
  const blocked = await a.flow.outbound.preview({ to: peer.peerId, kind: "ask-person", quote: `use ${SECRET}`, attachment: null, returnTo: null });
  assert.equal(blocked.blocked, "strong-secret");
  assert.equal(blocked.previewToken, null);
  assert.throws(() => a.flow.outbound.send(null), (e: unknown) => e instanceof OutboundError && e.status === 409);
  const blockedDiff = await a.flow.outbound.preview({ to: peer.peerId, kind: "review-attachment", quote: "look", attachment: { diff: `+key=${SECRET}\n` }, returnTo: null });
  assert.equal(blockedDiff.blocked, "strong-secret");

  a.host.addSession({ sid: SID_A });
  const pv = await a.flow.outbound.preview({ to: peer.peerId, kind: "review-attachment", quote: "Review this", attachment: { diff: "--- a\n+++ b\n+x\n" }, returnTo: SID_A });
  const t = a.flow.outbound.send(pv.previewToken);
  assert.throws(() => a.flow.outbound.send(pv.previewToken), (e: unknown) => e instanceof OutboundError && e.code === "preview-expired");
  await delivered(a, t.id);
  const sentBody = JSON.parse(r.rig.serve("a", "b").last!.body.toString("utf8"));
  assert.equal(sentBody.message.parts[0].text, pv.exact.quote);
  assert.equal(sentBody.message.parts[1].text, pv.exact.attachment!.text);
  const inbound = b.core.store.listInbound().find((x) => x.senderTaskId === t.id)!;
  assert.equal(inbound.attachment!.sha256, pv.exact.attachment!.sha256);
  // The waiting session disappears before the answer.
  a.host.removeSession(SID_A);
  b.host.addSession({ sid: SID_B });
  await b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B });
  await settle(b);
  b.host.reply(SID_B, "Looks fine");
  b.host.stop(SID_B);
  await settle(b);
  await pump(r, a);
  await settle(a);
  assert.equal(a.core.store.getOutbound(t.id)!.delivery, "card-only");
  assert.equal(a.host.sends.length, 0);

  // Cancel in SUBMITTED.
  const pv2 = await a.flow.outbound.preview({ to: peer.peerId, kind: "ask-person", quote: "never mind", attachment: null, returnTo: null });
  const t2 = a.flow.outbound.send(pv2.previewToken);
  await delivered(a, t2.id);
  a.core.store.updateOutbound(t2.id, { state: "canceling", nextAttemptAt: r.clock.now() }, { expectState: ["delivered", "seen"] });
  await a.core.tick();
  assert.equal(a.core.store.getOutbound(t2.id)!.state, "canceled");
  assert.equal(b.core.store.listInbound().find((x) => x.senderTaskId === t2.id)!.state, "canceled");
}));

test("chain: agent proposal sends nothing, human approval sends with depth and referenceTaskIds; depth above 3 refused", () => withRig(["a", "b", "c"], async (r) => {
  const { a, b, c } = r.n;
  await pairNodes(r, a, b);
  await pairNodes(r, b, c);
  b.host.addSession({ sid: SID_B });
  const { inbound } = await send(r, a, b, { quote: "Ask C for the numbers" });
  await b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B });
  await settle(b);
  const toC = b.core.trust.byLogin(c.login)!;
  await assert.rejects(b.flow.chains.propose({ parentTaskId: inbound.id, to: toC.peerId, kind: "ask-person", quote: "Numbers?" }, { kind: "agent", agentSid: SID_B2 }),
    (e: unknown) => e instanceof OutboundError && e.code === "not-your-task");
  const p = await b.flow.chains.propose({ parentTaskId: inbound.id, to: toC.peerId, kind: "ask-person", quote: "Numbers?" }, { kind: "agent", agentSid: SID_B });
  assert.equal(p.state, "pending-human");
  assert.equal(b.core.store.listOutbound().length, 0, "nothing leaves before the person approves");
  const out = await b.flow.chains.approve(p.id);
  await delivered(b, out.id);
  const atC = c.core.store.listInbound()[0];
  assert.equal(atC.depth, 1);
  assert.equal(atC.parentLogin, a.login);
  assert.deepEqual(atC.referenceTaskIds, [inbound.id]);
  assert.equal(b.core.store.getOutbound(out.id)!.state, "delivered");
  // Depth limit: a parent at depth 3 cannot have a child.
  b.core.store.updateInbound(inbound.id, { depth: 3 });
  await assert.rejects(b.flow.chains.propose({ parentTaskId: inbound.id, to: toC.peerId, kind: "ask-person", quote: "deeper" }, { kind: "human", agentSid: null }),
    (e: unknown) => e instanceof OutboundError && e.code === "chain-too-deep");
}));

test("restart: working finished from the transcript; allowed without hand-off fails", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  b.host.addSession({ sid: SID_B });
  const w = await send(r, a, b, { quote: "long job" });
  await b.flow.consent.allow(w.inbound.id, { contentHash: hashOf(b, w.inbound.id), agent: SID_B });
  await settle(b);
  b.host.reply(SID_B, "Done while the service was down.");
  const { Executor } = await import("./executor");
  const ex = new Executor({ store: b.core.store, trust: b.core.trust, journal: b.core.journal, grants: b.flow.grants, host: b.host, files: b.flow.files,
    now: r.clock.now, reviewAnswers: () => false });
  await ex.recover();
  assert.equal(b.core.store.getInbound(w.inbound.id)!.state, "answered");
  assert.equal(b.core.store.getInbound(w.inbound.id)!.answer!.text, "Done while the service was down.");
}));

function call(port: number, method: string, path: string, body?: unknown): Promise<{ status: number; json: any }> {
  return new Promise((resolve, reject) => {
    const b = body === undefined ? "" : JSON.stringify(body);
    const req = request({ host: "127.0.0.1", port, method, path, agent: false,
      headers: { "content-length": String(Buffer.byteLength(b)), ...(method === "POST" ? { "x-mc-dock": "1", "content-type": "application/json" } : {}) } }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => { const t = Buffer.concat(c).toString("utf8"); let json: any = null; try { json = JSON.parse(t); } catch { json = t; } resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(b);
  });
}

test("routes: flow routes are human only (agent 403, chain/propose too); preview/send/board/allow through HTTP; 404 when off", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  const who = { peer: { pid: 7, kind: "human" } as PeerInfo };
  const routes = new LocalRoutes(b.core, r.clock.now);
  b.flow.install(routes);
  const guard = new PeerGuard({ identify: async () => ({ ...who.peer }) });
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), (q) => guard.identify(q)); });
  const P = await listenLocal(srv);
  try {
    b.host.addSession({ sid: SID_B });
    const { inbound } = await send(r, a, b, { quote: "via routes" });
    const card = await call(P, "GET", `/api/multiplayer/inbox/${inbound.id}`);
    assert.equal(card.status, 200);
    assert.equal(card.json.card.contentHash, hashOf(b, inbound.id));
    assert.equal((await call(P, "GET", `/api/multiplayer/inbox/${inbound.id}/agents`)).json.suggested, SID_B);
    assert.equal((await call(P, "POST", `/api/multiplayer/inbox/${inbound.id}/allow`, { contentHash: "y".repeat(43), agent: SID_B })).json.error, "content-changed");
    assert.equal((await call(P, "POST", `/api/multiplayer/inbox/${inbound.id}/decline`, { reason: "z".repeat(81) })).status, 400);
    who.peer = { pid: 8, kind: "agent", agent: "claude", agentSid: SID_B } as PeerInfo;
    for (const [m, path] of [["GET", "board"], ["GET", "inbox"], ["POST", `inbox/${inbound.id}/allow`], ["POST", "outbox/preview"], ["POST", "outbox/send"], ["POST", "chain/x_1/approve"]] as const) {
      assert.equal((await call(P, m, `/api/multiplayer/${path}`, m === "POST" ? {} : undefined)).status, 403, path);
    }
    const toA = b.core.trust.byLogin(a.login)!;
    const prop = await call(P, "POST", "/api/multiplayer/chain/propose", { parentTaskId: inbound.id, to: toA.peerId, kind: "ask-person", quote: "back to you" });
    assert.equal(prop.status, 403, "agent of another session");
    who.peer = { pid: 7, kind: "human" };
    const ok = await call(P, "POST", `/api/multiplayer/inbox/${inbound.id}/allow`, { contentHash: hashOf(b, inbound.id), agent: SID_B });
    assert.equal(ok.status, 200);
    await settle(b);
    who.peer = { pid: 8, kind: "agent", agent: "claude", agentSid: SID_B } as PeerInfo;
    const prop2 = await call(P, "POST", "/api/multiplayer/chain/propose", { parentTaskId: inbound.id, to: toA.peerId, kind: "ask-person", quote: "back to you" });
    assert.deepEqual([prop2.status, prop2.json.error], [403, "agent-caller"], "no agent may propose a request to another person");
    assert.equal(b.core.store.listOutbound().length, 0);
    who.peer = { pid: 7, kind: "human" };
    assert.equal((await call(P, "POST", "/api/multiplayer/chain/propose", { parentTaskId: inbound.id, to: toA.peerId, kind: "ask-person", quote: "back to you" })).status, 200);
    who.peer = { pid: 7, kind: "human" };
    const pv = await call(P, "POST", "/api/multiplayer/outbox/preview", { to: toA.peerId, kind: "ask-person", quote: `token ${SECRET}` });
    assert.equal(pv.json.preview.blocked, "strong-secret");
    assert.equal((await call(P, "POST", "/api/multiplayer/outbox/send", { previewToken: null })).status, 409);
    const board = await call(P, "GET", "/api/multiplayer/board");
    assert.equal(board.json.inbox[0].label, "Working");
    assert.equal(board.json.proposals, 1);
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: false, selfAddress: b.address, displayName: "B" });
    assert.equal((await call(P, "GET", "/api/multiplayer/board")).status, 404);
  } finally { await new Promise<void>((x) => { srv.closeAllConnections?.(); srv.close(() => x()); }); }
}));

test("confirming a new key of a pair closes its open requests and unread answers (key-changed): the new key never reads what the old one asked", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const api = await localApi(r, n);
  try {
    await pairNodes(r, n, s);
    const ask = async (quote: string) => {
      const pv = await s.flow.outbound.preview({ to: peerAt(s, n).peerId, kind: "ask-person", quote, attachment: null, returnTo: null });
      const t = await s.flow.outbound.sendDurable(pv.previewToken);
      await delivered(s, t.id);
      return { out: t.id, inbound: n.core.store.listInbound().find((x) => x.senderTaskId === t.id)! };
    };
    const open = await ask("Open question");
    const answered = await ask("Answered question");
    const card = (await api.call("GET", `inbox/${answered.inbound.id}`)).json.card;
    assert.equal((await api.call("POST", `inbox/${answered.inbound.id}/answer`, { contentHash: card.contentHash, text: "The answer." })).status, 200);
    // Sam's Mac offers a new key; Nora's human confirms it.
    const fresh = KeySigner.generate();
    const atN = peerAt(n, s);
    n.core.trust.markKeyChanged(atN.peerId, fresh.publicJwk());
    assert.equal((await api.call("POST", "peers/confirm-key", { peerId: atN.peerId, keyId: fresh.keyId() })).status, 200);
    const client = new PeerClient({ signer: fresh, now: r.clock.now, connect: () => ({ protocol: "http:", host: "127.0.0.1", port: r.rig.serve("s", "n").port }) });
    for (const t of [open, answered]) {
      const res = await client.get(n.address, n.core.signer.publicJwk(), t.inbound.id);
      assert.equal(res.kind, "ok", JSON.stringify(res));
      const view = readRemoteTask((res as { json: unknown }).json)!;
      assert.equal(view.state, "REJECTED", t.inbound.quote);
      assert.equal(view.meta.reason, "key-changed");
      assert.equal(view.answer, null, "no artifact");
    }
    const late = await api.call("POST", `inbox/${open.inbound.id}/answer`, { contentHash: (await api.call("GET", `inbox/${open.inbound.id}`)).json.card.contentHash, text: "late" });
    assert.equal(late.status, 409);
  } finally { await api.close(); await r.close(); }
});

test("after Allow, a session whose input refuses `draft`, then `busy`: the card and the sender name the guard, the journal names each guard once, and after EXEC_WAIT_MS it fails with the guard", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  b.host.addSession({ sid: SID_B });
  const { out, inbound } = await send(r, a, b, { quote: "Can you check the build?" });
  // Every refusal is followed by a sleep the test releases (one fake minute each).
  const sleeps: (() => void)[] = [];
  b.host.sleep = () => new Promise<void>((res) => { sleeps.push(res); });
  const asleep = async () => { for (let i = 0; i < 2000 && !sleeps.length; i++) await new Promise((x) => setTimeout(x, 1)); assert.ok(sleeps.length, "the executor waits"); };
  const release = async () => { await asleep(); r.clock.advance(60_000); sleeps.shift()!(); await new Promise((x) => setTimeout(x, 5)); };
  b.host.refuse = ["draft", "draft", ...Array(1000).fill("busy")];
  const allowedAt = r.clock.now();
  await b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B });
  await asleep();
  const card = () => b.flow.consent.card(inbound.id) as { wait: { reason: string; since: number } | null; state: string };
  assert.deepEqual([card().state, card().wait], ["allowed", { reason: "draft", since: allowedAt }]);
  assert.deepEqual((b.flow.consent.summary(b.core.store.getInbound(inbound.id)!) as { wait: unknown }).wait, { reason: "draft", since: allowedAt });
  // The sender reads it from its poll: allowed, held back by the guard there (not "Working").
  r.clock.advance(61_000);
  await a.core.tick();
  const o = a.core.store.getOutbound(out.id)!;
  assert.deepEqual([o.state, o.remoteWait], ["allowed", "draft"]);
  assert.deepEqual((a.flow.outboundView(o, false) as { wait: unknown }).wait, { why: null, reason: "draft" });
  const item = a.flow.thread(a.core.trust.byLogin(b.login)!.peerId, 10).items.find((x) => x.id === out.id)!;
  assert.deepEqual(item.wait, { why: null, reason: "draft" });
  // The same guard again only counts the try; the next one is written and named.
  await release();
  assert.deepEqual([b.core.store.getInbound(inbound.id)!.execWait?.reason, b.core.store.getInbound(inbound.id)!.execWait?.tries], ["draft", 2]);
  await release();
  const w = b.core.store.getInbound(inbound.id)!.execWait!;
  assert.deepEqual([w.reason, w.tries], ["busy", 1]);
  assert.equal(card().wait?.reason, "busy");
  r.clock.advance(61_000);
  await a.core.tick();
  assert.equal(a.core.store.getOutbound(out.id)!.remoteWait, "busy");
  // Busy until EXEC_WAIT_MS: it fails, nothing typed, the last guard named.
  for (let i = 0; i < EXEC_WAIT_MS / 60_000 + 2 && b.core.store.getInbound(inbound.id)!.state === "allowed"; i++) await release();
  await settle(b);
  const end = b.core.store.getInbound(inbound.id)!;
  assert.deepEqual([end.state, end.reason], ["failed", "agent-unavailable"]);
  assert.equal(card().wait, null, "an ended request has nothing holding it");
  assert.equal(b.host.sends.filter((x) => x.result.outcome !== "refused").length, 0, "nothing was typed");
  await b.core.journal.flush();
  const lines = readdirSync(b.core.journal.dir).filter((f) => /^log-.*\.jsonl$/.test(f))
    .flatMap((f) => readFileSync(join(b.core.journal.dir, f), "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)))
    .filter((e) => e.taskId === inbound.id);
  assert.deepEqual(lines.filter((e) => e.ev === "in.exec-wait").map((e) => e.exec.code), ["draft", "busy"], "one event per guard");
  assert.ok(lines.filter((e) => e.ev === "in.exec-wait").every((e) => !("content" in e)), "a class only, never the text");
  const failed = lines.find((e) => e.ev === "in.failed")!;
  assert.deepEqual([failed.content.reason, failed.exec.code], ["agent-unavailable", "busy"]);
  // The sender reads the failure; its wait is gone.
  r.clock.advance(61_000);
  await a.core.tick();
  const done = a.core.store.getOutbound(out.id)!;
  assert.deepEqual([done.state, done.failReason, done.remoteWait ?? null], ["failed", "agent-unavailable", null]);
}));

test("after Allow, a session that takes the prompt at the second try: the wait is cleared once it works", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  b.host.addSession({ sid: SID_B });
  const { inbound } = await send(r, a, b, { quote: "Quick one" });
  b.host.refuse = ["pending"];
  await b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B });
  await settle(b);
  const t = b.core.store.getInbound(inbound.id)!;
  assert.deepEqual([t.state, t.execWait ?? null], ["working", null]);
  assert.equal((b.flow.consent.card(inbound.id) as { wait: unknown }).wait, null);
}));
