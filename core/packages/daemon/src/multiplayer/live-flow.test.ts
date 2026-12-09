/** Multiplayer live view (stage 1b) between in-process instances with real HTTP: the sender watches the recipient's
 *  agent work until the answer; what crosses the "network" is checked byte by byte (stand-in for `tailscale serve`). */
import test from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { createServer, request, type Server } from "node:http";
import { PeerGuard, type PeerInfo } from "../core/peer-guard";
import { LocalRoutes } from "./local-routes";
import { OutboundError } from "./outbound";
import { listenLocal } from "./testing/harness";
import { HUMAN, pairNodes, pump, settle, startFlowRig, delivered, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { mintHumanApproval } from "./trust-store";
import type { LiveEvent } from "./types";

const SID_A = "aaaaaaaa-1111-4111-8111-111111111111";
const SID_B = "bbbbbbbb-2222-4222-8222-222222222222";
const SECRET = ["ghp_", "Z9y8X7w6V5u4T3s2R1q0", "P9o8N7m6L5k4J3i2H1g0"].join("");
const TIMINGS = { hbMs: 200, silenceMs: 3000, reconnectMs: 30 };

const hashOf = (n: FlowNode, id: string): string => n.flow.consent.consentHash(n.core.store.getInbound(id)!);

async function until<T>(fn: () => T | null | undefined | false | Promise<T | null | undefined | false>, label: string, ms = 4000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) assert.fail(`timeout: ${label}`);
    await new Promise((r) => setTimeout(r, 10));
  }
}

async function withRig(names: string[], fn: (r: FlowRig) => Promise<void>, opts: { stage1?: string[] } = {}): Promise<void> {
  const r = await startFlowRig(names, undefined, { liveTimings: TIMINGS, ...opts });
  try { await fn(r); } finally { await r.close(); }
}

/** a asks b's agent; b allows (optionally without live view); returns ids once b works on it. */
async function working(r: FlowRig, a: FlowNode, b: FlowNode, quote: string, allow: Record<string, unknown> = {}) {
  const peer = a.core.trust.byLogin(b.login)!;
  const pv = await a.flow.outbound.preview({ to: peer.peerId, kind: "ask-agent", quote, attachment: null, returnTo: SID_A } as never);
  const out = a.flow.outbound.send(pv.previewToken);
  await delivered(a, out.id);
  const inbound = b.core.store.listInbound().find((x) => x.senderTaskId === out.id)!;
  await b.flow.consent.allow(inbound.id, { contentHash: hashOf(b, inbound.id), agent: SID_B, ...allow });
  await settle(b);
  assert.equal(b.core.store.getInbound(inbound.id)!.state, "working");
  return { outId: out.id, inId: inbound.id };
}

const kinds = (evs: LiveEvent[]) => evs.map((e) => `${e.kind}${e.kind === "state" ? `:${e.text}` : ""}`);
const seqs = (evs: LiveEvent[]) => evs.map((e) => e.seq);
const wire = (r: FlowRig) => Buffer.concat(r.rig.serve("a", "b").captured).toString("utf8");

test("live view: card says it, events arrive signed and in order, nothing of tool results crosses the network, answer as before", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  a.host.addSession({ sid: SID_A });
  b.host.addSession({ sid: SID_B, name: "api" });
  const peer = a.core.trust.byLogin(b.login)!;
  const pv = await a.flow.outbound.preview({ to: peer.peerId, kind: "ask-agent", quote: "Which port?", attachment: null, returnTo: SID_A } as never);
  const out = a.flow.outbound.send(pv.previewToken);
  await delivered(a, out.id);
  const inbound = b.core.store.listInbound().find((x) => x.senderTaskId === out.id)!;
  const card = b.flow.consent.card(inbound.id) as { liveView: { offered: boolean; text: string }; scope: string[]; contentHash: string };
  assert.deepEqual(card.liveView, { offered: true, text: "A will watch your agent work on this, live." });
  assert.ok(card.scope.includes("A will watch your agent work on this, live."));
  assert.notEqual(card.contentHash, inbound.contentHash, "the person approves content + live view");
  assert.throws(() => b.flow.consent.allow(inbound.id, { contentHash: inbound.contentHash, agent: SID_B }), (e: unknown) => e instanceof OutboundError && e.code === "content-changed");
  assert.throws(() => b.flow.consent.allow(inbound.id, { contentHash: card.contentHash, agent: SID_B, liveView: true }), /liveView/);
  // The sender subscribes from Delivered on (before the person decides).
  await until(() => b.core.hub!.openStreams === 1, "a subscribed");
  await b.flow.consent.allow(inbound.id, { contentHash: card.contentHash, agent: SID_B });
  await settle(b);
  b.host.tool(SID_B, "Read", { file_path: "/Users/nobody/work/api/src/server.ts" }, { text: `RESULT-NEEDLE token=${SECRET}` });
  b.host.tool(SID_B, "Bash", { command: `curl -H "Authorization: Bearer ${SECRET}" https://x.example` }, { text: "denied", error: true });
  b.host.push(SID_B, { type: "assistant", message: { content: [{ type: "thinking", thinking: "THINKING-NEEDLE" }] } },
    { type: "assistant", isSidechain: true, message: { content: [{ type: "text", text: "SIDECHAIN-NEEDLE" }] } });
  r.clock.advance(1000);
  await b.flow.liveTick();
  b.host.reply(SID_B, "The board listens on 47823.");
  r.clock.advance(1000);
  await b.flow.liveTick();
  const mid = await until(() => { const v = a.core.watcher!.view(out.id)!; return v.events.length >= 6 ? v : null; }, "events at a");
  assert.equal(mid.live, "on");
  assert.deepEqual(kinds(mid.events), ["state:working", "tool", "tool-end", "tool", "tool-end", "say"]);
  assert.deepEqual(seqs(mid.events), [1, 2, 3, 4, 5, 6]);
  assert.equal(mid.events[1].text, "Read server.ts");
  assert.equal(mid.steps, 2);
  b.host.stop(SID_B);
  await settle(b);
  await until(() => a.core.watcher!.view(out.id)!.live === "ended", "ended at a");
  await pump(r, a);
  const o = a.core.store.getOutbound(out.id)!;
  assert.equal(o.state, "answered");
  assert.equal(o.answer!.text, "The board listens on 47823.");
  assert.equal(o.live, "ended");
  const w = wire(r);
  for (const needle of ["RESULT-NEEDLE", SECRET, "THINKING-NEEDLE", "SIDECHAIN-NEEDLE", "/Users/nobody", "denied"]) assert.equal(w.includes(needle), false, needle);
  assert.ok(w.includes("text/event-stream") || w.includes("sig: "), "events crossed the stand-in");
  // The recipient journal keeps the full masked text of sent events; the sender's journal only counters.
  const jb = readFileSync(join(b.dir, readdirSync(b.dir).find((f) => f.startsWith("log-"))!), "utf8");
  assert.ok(jb.includes("\"ev\":\"in.live\"") && jb.includes("Read server.ts"));
  assert.equal(jb.includes(SECRET), false);
  const ja = readFileSync(join(a.dir, readdirSync(a.dir).find((f) => f.startsWith("log-"))!), "utf8");
  assert.ok(ja.includes("\"ev\":\"out.live.open\""));
  assert.equal(ja.includes("Read server.ts"), false, "sender journal without live content");
}));

test("live view: Stop sharing closes the stream for good, work and answer go on; reconnect after a cut has no duplicates or gaps", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  a.host.addSession({ sid: SID_A });
  b.host.addSession({ sid: SID_B });
  const x = await working(r, a, b, "cut me");
  b.host.tool(SID_B, "Grep", { pattern: "one" }, { text: "r" });
  await b.flow.liveTick();
  await until(() => a.core.watcher!.view(x.outId)!.lastSeq >= 3, "first events");
  r.rig.serve("a", "b").cutStreams();
  r.clock.advance(1000);
  b.host.tool(SID_B, "Grep", { pattern: "two" }, { text: "r" });
  await b.flow.liveTick();
  await until(() => a.core.watcher!.view(x.outId)!.lastSeq >= 5, "events after the cut");
  const v = a.core.watcher!.view(x.outId)!;
  assert.deepEqual(seqs(v.events), [1, 2, 3, 4, 5], "no duplicates, no gaps");
  assert.deepEqual(a.core.watcher!.view(x.outId, 3)!.events.map((e) => e.seq), [4, 5]);
  await b.flow.consent.stopSharing(x.inId);
  await until(() => a.core.watcher!.view(x.outId)!.live === "stopped", "stopped at a");
  assert.equal(b.core.store.getInbound(x.inId)!.live, "stopped");
  const before = a.core.watcher!.view(x.outId)!.lastSeq;
  r.clock.advance(1000);
  b.host.tool(SID_B, "Read", { file_path: "after-stop.ts" }, { text: "r" });
  b.host.reply(SID_B, "done anyway");
  await b.flow.liveTick();
  await new Promise((res) => setTimeout(res, 150));
  assert.equal(a.core.watcher!.view(x.outId)!.lastSeq, before, "nothing after Stop sharing");
  assert.equal(wire(r).includes("after-stop.ts"), false);
  b.host.stop(SID_B);
  await settle(b);
  await pump(r, a);
  assert.equal(a.core.store.getOutbound(x.outId)!.answer!.text, "done anyway");
  assert.equal(b.core.hub!.openStreams, 0);
}));

test("live view: off at approval, Review answers without agent text, Stop → Declined with Esc", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  a.host.addSession({ sid: SID_A });
  b.host.addSession({ sid: SID_B });
  const off = await working(r, a, b, "no live", { liveView: false });
  assert.equal(b.core.store.getInbound(off.inId)!.live, "off");
  b.host.reply(SID_B, "OFF-NEEDLE");
  await b.flow.liveTick();
  await until(() => a.core.watcher!.view(off.outId)!.live === "unavailable", "unavailable at a");
  b.host.stop(SID_B);
  await settle(b);
  await pump(r, a);
  assert.equal(a.core.store.getOutbound(off.outId)!.state, "answered");
  assert.equal(b.core.hub!.events(off.inId).length, 0);

  b.core.store.setConfig({ reviewAnswers: true });
  const rv = await working(r, a, b, "review");
  b.host.tool(SID_B, "Grep", { pattern: "x" }, { text: "r" });
  b.host.reply(SID_B, "DRAFT-NEEDLE");
  await b.flow.liveTick();
  b.host.stop(SID_B);
  await settle(b);
  assert.equal(b.core.store.getInbound(rv.inId)!.state, "answer-ready");
  const evs = await until(() => { const v = a.core.watcher!.view(rv.outId)!; return v.live === "ended" ? v.events : null; }, "ended");
  assert.equal(evs.some((e) => e.kind === "say"), false);
  assert.equal(wire(r).includes("DRAFT-NEEDLE"), false, "nothing of the answer before the review");
  b.core.store.setConfig({ reviewAnswers: false });

  const st = await working(r, a, b, "stop me");
  const res = await b.flow.consent.stop(st.inId) as { state: string; interrupted: boolean };
  assert.deepEqual(res, { ok: true, state: "declined", interrupted: true, reached: true });
  assert.deepEqual(b.host.interrupts, [SID_B]);
  await pump(r, a);
  const o = a.core.store.getOutbound(st.outId)!;
  assert.equal(o.state, "declined");
  assert.equal(o.declineText, "Stopped by B");
  await assert.rejects(() => b.flow.consent.stop(st.inId), (e: unknown) => e instanceof OutboundError && e.code === "state-changed");
}));

test("live view: pause and a key change close the stream at once", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  a.host.addSession({ sid: SID_A });
  b.host.addSession({ sid: SID_B });
  const x = await working(r, a, b, "pause me");
  await until(() => b.core.hub!.openStreams === 1, "stream open");
  const pa = b.core.trust.byLogin(a.login)!;
  b.core.trust.setState(mintHumanApproval(HUMAN, "pause", pa.peerId, r.clock.now())!, pa.peerId, "paused");
  await until(() => b.core.hub!.openStreams === 0, "closed on pause");
  await new Promise((res) => setTimeout(res, 100));
  assert.equal(b.core.hub!.openStreams, 0, "reconnect refused while paused");
  b.core.trust.setState(mintHumanApproval(HUMAN, "resume", pa.peerId, r.clock.now())!, pa.peerId, "active");
  void x;
  // Key change: a new key offered for A's login puts the pair into key-changed; open streams close.
  await new Promise((res) => setTimeout(res, 50));
  const x2 = await working(r, a, b, "rekey me");
  await until(() => b.core.hub!.openStreams >= 1, "stream open again");
  const { KeySigner } = await import("./signer");
  b.core.trust.markKeyChanged(b.core.trust.byLogin(a.login)!.peerId, KeySigner.generate().publicJwk());
  await until(() => b.core.hub!.openStreams === 0, "closed on key change");
  void x2;
}));

test("live view: 5000 transcript events → limit, answer still returns; a stage-1 recipient gives `unavailable`; a stage-1 sender never subscribes", async () => {
  await withRig(["a", "b"], async (r) => {
    const { a, b } = r.n;
    await pairNodes(r, a, b);
    a.host.addSession({ sid: SID_A });
    b.host.addSession({ sid: SID_B });
    const x = await working(r, a, b, "flood");
    for (let i = 0; i < 2500; i++) b.host.tool(SID_B, "Read", { file_path: `f${i}.ts` }, { text: "r" });
    await b.flow.liveTick();
    b.host.reply(SID_B, "flood done");
    b.host.stop(SID_B);
    await settle(b);
    const v = await until(() => { const v = a.core.watcher!.view(x.outId)!; return v.live === "limit" ? v : null; }, "limit at a");
    assert.equal(v.events[v.events.length - 1].text, "limit");
    await pump(r, a);
    assert.equal(a.core.store.getOutbound(x.outId)!.answer!.text, "flood done");
  });
  await withRig(["a", "b"], async (r) => {
    const { a, b } = r.n;
    await pairNodes(r, a, b);
    a.host.addSession({ sid: SID_A });
    b.host.addSession({ sid: SID_B });
    const x = await working(r, a, b, "old recipient");
    await until(() => a.core.watcher!.view(x.outId)!.live === "unavailable", "unavailable");
    b.host.reply(SID_B, "polled answer");
    b.host.stop(SID_B);
    await settle(b);
    await pump(r, a);
    assert.equal(a.core.store.getOutbound(x.outId)!.answer!.text, "polled answer");
    const card = b.flow.consent.card(x.inId) as { liveView: unknown };
    assert.equal(card.liveView, null, "a stage-1 card has no live view line");
  }, { stage1: ["b"] });
  await withRig(["a", "b"], async (r) => {
    const { a, b } = r.n;
    await pairNodes(r, a, b);
    a.host.addSession({ sid: SID_A });
    b.host.addSession({ sid: SID_B });
    const x = await working(r, a, b, "old sender");
    b.host.reply(SID_B, "fine");
    await b.flow.liveTick();
    assert.equal(b.core.hub!.openStreams, 0);
    assert.equal(a.core.watcher, null);
    b.host.stop(SID_B);
    await settle(b);
    await pump(r, a);
    assert.equal(a.core.store.getOutbound(x.outId)!.answer!.text, "fine");
  }, { stage1: ["a"] });
});

function call(port: number, method: string, path: string, body?: unknown): Promise<{ status: number; json: any }> {
  return new Promise((resolve, reject) => {
    const b = body === undefined ? "" : JSON.stringify(body);
    const req = request({ host: "127.0.0.1", port, method, path, agent: false,
      headers: { "content-length": String(Buffer.byteLength(b)), ...(method === "POST" ? { "x-mc-dock": "1", "content-type": "application/json" } : {}) } }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => { const t = Buffer.concat(c).toString("utf8"); let json: any = null; try { json = JSON.parse(t); } catch { /* text */ } resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(b);
  });
}

test("live view routes: outbox/{id}/live is human only (agent 403); the sender's agent never gets live content", () => withRig(["a", "b"], async (r) => {
  const { a, b } = r.n;
  await pairNodes(r, a, b);
  a.host.addSession({ sid: SID_A });
  b.host.addSession({ sid: SID_B });
  const who = { peer: { pid: 7, kind: "human" } as PeerInfo };
  const routes = new LocalRoutes(a.core, r.clock.now);
  a.flow.install(routes);
  const guard = new PeerGuard({ identify: async () => ({ ...who.peer }) });
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), (q) => guard.identify(q)); });
  const P = await listenLocal(srv);
  try {
    const x = await working(r, a, b, "watch me");
    b.host.tool(SID_B, "Grep", { pattern: "LIVEONLYPATTERN" }, { text: "r" });
    await b.flow.liveTick();
    await until(() => a.core.watcher!.view(x.outId)!.lastSeq >= 3, "events");
    const v = await call(P, "GET", `/api/multiplayer/outbox/${x.outId}/live?after=1&wait=0`);
    assert.equal(v.status, 200);
    assert.deepEqual(v.json.events.map((e: LiveEvent) => e.seq), [2, 3]);
    assert.equal(v.json.live, "on");
    assert.equal(v.json.steps, 1);
    assert.equal((await call(P, "GET", `/api/multiplayer/outbox/${x.outId}/live?wait=26`)).status, 400);
    // Long poll returns when the next event arrives.
    const waiting = call(P, "GET", `/api/multiplayer/outbox/${x.outId}/live?after=3&wait=5`);
    r.clock.advance(1000);
    b.host.reply(SID_B, "final words");
    await b.flow.liveTick();
    const w = await waiting;
    assert.ok(w.json.events.length >= 1 && w.json.events[0].seq === 4);
    const board = await call(P, "GET", "/api/multiplayer/board");
    const row = board.json.outbox.find((t: { id: string }) => t.id === x.outId);
    assert.equal(row.live.state, "on");
    assert.equal(JSON.stringify(board.json).includes("LIVEONLYPATTERN"), false, "board without live text");
    who.peer = { pid: 8, kind: "agent", agent: "claude", agentSid: SID_A } as PeerInfo;
    assert.equal((await call(P, "GET", `/api/multiplayer/outbox/${x.outId}/live`)).status, 403);
    who.peer = { pid: 7, kind: "human" };
    b.host.stop(SID_B);
    await settle(b);
    await pump(r, a);
    await settle(a);
    const t = a.core.store.getOutbound(x.outId)!;
    assert.equal(t.answer!.text, "final words");
    assert.equal(t.delivery, "delivered-to-agent");
    // The sender's agent got the answer only: not in its prompt, not in the files, not in the outbox on disk.
    assert.equal(a.host.sends.some((s) => s.text.includes("LIVEONLYPATTERN")), false);
    const files: string[] = [];
    const walk = (d: string) => { for (const f of readdirSync(d)) { const p = join(d, f); if (statSync(p).isDirectory()) walk(p); else files.push(p); } };
    walk(a.dir);
    for (const f of files) assert.equal(readFileSync(f, "utf8").includes("LIVEONLYPATTERN"), false, f);
  } finally {
    srv.closeAllConnections?.();
    await new Promise<void>((res) => srv.close(() => res()));
  }
}));
