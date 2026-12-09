/** Multiplayer live view (stage 1b), units: SSE parser, signed event chain, transcript window, hub limits, consent
 *  hash. No network, no real transcript. */
import test from "node:test";
import assert from "node:assert/strict";
import { appendFileSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LIVE_BYTES_MAX, LIVE_EVENTS_MAX, LIVE_KEEP_MS, LIVE_RATE_PER_S, LIVE_SAY_MAX } from "./constants";
import { MpJournal } from "./journal";
import { LiveHub } from "./live-hub";
import { LiveWindow, readLiveFromTranscript } from "./live-tap";
import { LiveWatcher, parseStreamJson } from "./live-client";
import { canonicalHash } from "./request-handler";
import { SseParser, StreamSigner, StreamVerifier, type SseEvent } from "./sse";
import { KeySigner } from "./signer";
import { MultiplayerStore } from "./store";
import { FakeClock } from "./testing/harness";
import type { InboundTask } from "./types";

const SECRET = ["ghp_", "A1b2C3d4E5f6G7h8I9j0", "K1l2M3n4O5p6Q7r8S9t0"].join("");
const NONCE = "n0nce-n0nce-n0nce-01";

test("SSE parser: fields, comments, CRLF, events split across chunks, line limit", () => {
  const p = new SseParser(200);
  assert.deepEqual(p.feed(": hb\n\n"), []);
  const a = p.feed("id: e1.0\r\ndata: {\"a\":");
  assert.deepEqual(a, []);
  const b = p.feed("1}\r\nsig: abc\r\n\r\nid: e1.1\ndata: x\ndata: y\n\n");
  assert.deepEqual(b, [{ id: "e1.0", data: "{\"a\":1}", sig: "abc" }, { id: "e1.1", data: "x\ny", sig: null }]);
  assert.equal(new SseParser(10).feed(`data: ${"x".repeat(20)}\n`), "too-large");
  assert.equal(new SseParser(10).feed("data: xxxxxxxxxxxxxxxxxxxxxxxx"), "too-large", "an endless line without a newline is cut too");
});

async function chain(n: number, signer = KeySigner.generate(), nonce = NONCE): Promise<{ evs: SseEvent[]; signer: KeySigner }> {
  const s = new StreamSigner(signer, nonce, "epochAAAA1");
  const p = new SseParser();
  const evs: SseEvent[] = [];
  for (let i = 0; i < n; i++) {
    const out = p.feed(await s.event({ i }));
    assert.ok(Array.isArray(out));
    evs.push(...(out as SseEvent[]));
  }
  return { evs, signer };
}

test("signed chain: every event verifies in order; swapped, removed, altered, foreign-key and other-nonce events fail", async () => {
  const { evs, signer } = await chain(4);
  const v = new StreamVerifier(signer.publicJwk(), NONCE);
  for (const [i, e] of evs.entries()) {
    const r = v.check(e);
    assert.ok(r.ok, `event ${i}`);
    assert.deepEqual(r.ok && r.json, { i });
  }
  const swapped = new StreamVerifier(signer.publicJwk(), NONCE);
  assert.ok(swapped.check(evs[0]).ok);
  assert.equal(swapped.check(evs[2]).ok, false, "event 1 removed");
  const reorder = new StreamVerifier(signer.publicJwk(), NONCE);
  assert.equal(reorder.check(evs[1]).ok, false, "starts with event 1");
  // Same position, other content: id faked to fit, data from another event.
  const alt = new StreamVerifier(signer.publicJwk(), NONCE);
  assert.equal(alt.check({ ...evs[0], data: evs[1].data }).ok, false);
  const other = KeySigner.generate();
  assert.equal(new StreamVerifier(other.publicJwk(), NONCE).check(evs[0]).ok, false, "foreign key");
  const { evs: foreign } = await chain(1, other);
  assert.equal(new StreamVerifier(signer.publicJwk(), NONCE).check(foreign[0]).ok, false, "event signed by another key");
  assert.equal(new StreamVerifier(signer.publicJwk(), "another-nonce-12345").check(evs[0]).ok, false, "replayed stream of another request");
  assert.equal(new StreamVerifier(signer.publicJwk(), NONCE).check({ ...evs[0], sig: null }).ok, false, "unsigned");
  // Removing the middle of a chain is caught even when the ids are rewritten to look contiguous.
  const cut = new StreamVerifier(signer.publicJwk(), NONCE);
  assert.ok(cut.check(evs[0]).ok);
  assert.equal(cut.check({ ...evs[2], id: "epochAAAA1.1" }).ok, false);
});

const marker = "abcdefgh1234";
const prompt = { type: "user", message: { role: "user", content: `[modularOS] request MP-${marker}\nplease` } };
const say = (text: string) => ({ type: "assistant", message: { id: `m_${text.length}`, content: [{ type: "text", text }] } });
const toolUse = (id: string, name: string, input: Record<string, unknown>) => ({ type: "assistant", message: { id: `m_${id}`, content: [{ type: "tool_use", id, name, input }] } });
const toolResult = (id: string, text: string, error = false) => ({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: text, is_error: error }] } });

test("live window: from the marked prompt to the next prompt; no results, thinking, sub-agents or injected text; secrets masked", () => {
  const w = new LiveWindow(marker, { say: true });
  const evs = w.feed([
    say("before the request (never shown)"),
    prompt,
    { type: "assistant", message: { content: [{ type: "thinking", thinking: "private thoughts" }] } },
    { type: "assistant", isSidechain: true, message: { content: [{ type: "text", text: "sub-agent chatter" }] } },
    { type: "user", message: { role: "user", content: "<system-reminder>injected</system-reminder>" } },
    toolUse("toolu_1", "Read", { file_path: "/Users/nobody/private/project/src/app.ts" }),
    toolResult("toolu_1", `RESULT-NEEDLE ${SECRET}`),
    toolUse("toolu_2", "Bash", { command: `curl -H "Authorization: token ${SECRET}" https://api.example` }),
    toolResult("toolu_2", "boom", true),
    toolResult("toolu_9", "result of an unknown call"),
    say(`Found it. The token was ${SECRET}.`),
    say("x".repeat(LIVE_SAY_MAX + 50)),
    { type: "user", message: { role: "user", content: "a new prompt typed by the owner" } },
    say("after the window (never shown)"),
  ]);
  assert.equal(w.found, true);
  assert.equal(w.done, true);
  const all = JSON.stringify(evs);
  for (const bad of ["before the request", "private thoughts", "sub-agent", "injected", "RESULT-NEEDLE", "boom", "/Users/nobody", "a new prompt", "after the window", SECRET]) {
    assert.equal(all.includes(bad), false, bad);
  }
  assert.deepEqual(evs.map((e) => e.kind), ["tool", "tool-end", "tool", "tool-end", "say", "say"]);
  assert.equal(evs[0].text, "Read app.ts");
  assert.equal(evs[1].ok, true);
  assert.equal(evs[3].ok, false);
  assert.ok(evs[2].text.startsWith("$ curl"));
  assert.equal(evs[5].text.length, LIVE_SAY_MAX);
  assert.equal(evs[5].cut, true);
  // Review answers: no agent text at all.
  const r = new LiveWindow(marker, { say: false }).feed([prompt, say("draft answer"), toolUse("toolu_3", "Grep", { pattern: "port" })]);
  assert.deepEqual(r.map((e) => e.kind), ["tool"]);
  // Without the marker nothing is shown.
  assert.deepEqual(new LiveWindow(marker, { say: true }).feed([say("hello"), toolUse("toolu_4", "Read", { file_path: "a" })]), []);
});

function hubRig() {
  const clock = new FakeClock();
  const dir = mkdtempSync(join(tmpdir(), "mp-live-"));
  const store = new MultiplayerStore(dir, clock.now);
  const journal = new MpJournal(dir, clock.now);
  const t: InboundTask = {
    id: "mpt_1", owner: "a@example.test", peerId: "peer_0000000000000001", senderTaskId: "mpo_1", contextId: "mpc_1", messageId: "mpm_1", kind: "ask-agent",
    quote: "q", attachment: null, contentHash: "h", depth: 0, parentLogin: null, referenceTaskIds: [], hasReturnTo: false, state: "working", reason: null,
    declineText: null, decideBy: clock.now() + 1, deliveredAt: clock.now(), seenAt: null, allowedAt: clock.now(), workingAt: clock.now(), answeredAt: null,
    updatedAt: clock.now(), agentSid: "s", promptMarker: marker, answer: null, live: "ready",
  };
  store.createInbound(t);
  const hub = new LiveHub({ signer: KeySigner.generate(), store, trust: { byId: () => null } as never, journal, now: clock.now });
  return { clock, store, hub, t, close: async () => { await store.flush(); await journal.flush(); rmSync(dir, { recursive: true, force: true }); } };
}

test("hub: 4 events per second (agent text merged while over the rate), 400 events → limit, the work goes on", async () => {
  const h = hubRig();
  try {
    h.hub.begin(h.t);
    assert.equal(h.store.getInbound("mpt_1")!.live, "on");
    for (let i = 0; i < 10; i++) h.hub.push("mpt_1", { kind: "say", text: `part ${i}` });
    const first = h.hub.events("mpt_1");
    assert.equal(first.length, LIVE_RATE_PER_S, "state + 3 says in the first second");
    h.clock.advance(1000);
    h.hub.flush("mpt_1");
    const second = h.hub.events("mpt_1", first[first.length - 1].seq);
    assert.equal(second.length, 1, "the rest became one event");
    assert.match(second[0].text, /part 3[\s\S]*part 9/);
    for (let i = 0; i < LIVE_EVENTS_MAX * 2; i++) { h.clock.advance(300); h.hub.push("mpt_1", { kind: "tool", text: `Read f${i}.ts` }); }
    const evs = h.hub.events("mpt_1");
    assert.ok(evs.length <= LIVE_EVENTS_MAX, `${evs.length} events`);
    assert.deepEqual(evs[evs.length - 1], { ...evs[evs.length - 1], kind: "state", text: "limit" });
    assert.equal(h.store.getInbound("mpt_1")!.live, "limit");
    assert.deepEqual(evs.map((e) => e.seq), evs.map((_, i) => i + 1), "contiguous sequence");
    h.hub.push("mpt_1", { kind: "say", text: "after the limit" });
    assert.equal(h.hub.events("mpt_1").length, evs.length, "nothing after the limit");
  } finally { await h.close(); }
});

test("hub: 256 KB of text → limit; flood in one instant → limit without unbounded queue", async () => {
  const h = hubRig();
  try {
    h.hub.begin(h.t);
    const big = "y".repeat(LIVE_SAY_MAX);
    for (let i = 0; i < 200; i++) { h.clock.advance(1000); h.hub.push("mpt_1", { kind: "say", text: big }); }
    const evs = h.hub.events("mpt_1");
    assert.equal(evs[evs.length - 1].text, "limit");
    assert.ok(evs.reduce((s, e) => s + Buffer.byteLength(e.text), 0) <= LIVE_BYTES_MAX + 16);
    const g = hubRig();
    try {
      g.hub.begin(g.t);
      for (let i = 0; i < 5000; i++) g.hub.push("mpt_1", { kind: i % 2 ? "say" : "tool", text: `e${i}` });
      const e2 = g.hub.events("mpt_1");
      assert.equal(e2[e2.length - 1].text, "limit");
      assert.ok(e2.length <= LIVE_RATE_PER_S + 1);
    } finally { await g.close(); }
  } finally { await h.close(); }
});

test("stream events: parsed field by field (bad kinds, seq and states dropped; text cut and cleaned)", () => {
  const ev = (live: Record<string, unknown>, text = "hi") => ({ statusUpdate: { taskId: "t", contextId: "c",
    status: { state: "TASK_STATE_WORKING", message: { parts: [{ text, mediaType: "text/plain" }] } }, metadata: { "urn:modularos:a2a:ext:multiplayer:v1": { live } } } });
  assert.deepEqual(parseStreamJson(ev({ seq: 1, kind: "say", elapsedMs: 5 })), { t: "live", ev: { seq: 1, kind: "say", text: "hi", elapsedMs: 5 } });
  assert.equal(parseStreamJson(ev({ seq: 0, kind: "say", elapsedMs: 5 })).t, "other");
  assert.equal(parseStreamJson(ev({ seq: 1, kind: "result", elapsedMs: 5 })).t, "other");
  assert.equal(parseStreamJson(ev({ seq: 1, kind: "state", elapsedMs: 5 }, "rm -rf")).t, "other");
  const long = parseStreamJson(ev({ seq: 2, kind: "say", elapsedMs: -1 }, `a‮b${"z".repeat(5000)}`));
  assert.ok(long.t === "live" && long.ev.text.length === LIVE_SAY_MAX && !long.ev.text.includes("‮") && long.ev.elapsedMs === 0);
  assert.equal(parseStreamJson({ statusUpdate: { status: { state: "TASK_STATE_COMPLETED" } } }).t, "status");
  assert.equal(parseStreamJson({ artifactUpdate: {} }).t, "artifact");
  assert.equal(parseStreamJson("x").t, "other");
});

test("consent hash binds the live view line: what the person approves is content + live view", () => {
  const content = "OC8-wjQw20m9IrVfMoVjI_lwkGPx4jNnarcKcXyTtPg";
  const withLive = canonicalHash({ content, liveView: { offered: true, text: "A will watch your agent work on this, live." } });
  const without = canonicalHash({ content, liveView: null });
  assert.notEqual(withLive, without);
  assert.notEqual(withLive, content);
  assert.equal(withLive, canonicalHash({ liveView: { text: "A will watch your agent work on this, live.", offered: true }, content }), "key order does not matter");
});

test("transcript reader: finds the marked prompt once, then reads forward from the cursor; an incomplete last line waits", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-live-tr-"));
  const sid = "cccccccc-4444-4444-8444-444444444444";
  const file = join(root, `${sid}.jsonl`);
  try {
    const line = (o: unknown) => JSON.stringify(o) + "\n";
    writeFileSync(file, line(say("old turn")) + line(prompt) + line(toolUse("toolu_1", "Read", { file_path: "a.ts" })));
    const first = await readLiveFromTranscript(root, file, sid, marker, null);
    assert.equal(first.found, true);
    assert.equal(first.records.length, 2, "from the marked prompt on");
    appendFileSync(file, line(toolResult("toolu_1", "x")) + JSON.stringify(say("half")).slice(0, 20));
    const second = await readLiveFromTranscript(root, file, sid, marker, first.cursor);
    assert.equal(second.records.length, 1);
    const w = new LiveWindow(marker, { say: true });
    assert.deepEqual(w.feed([...first.records, ...second.records]).map((e) => e.kind), ["tool", "tool-end"]);
    assert.equal((await readLiveFromTranscript(root, file, sid, "zzzzzzzzzzzz", null)).found, false);
    assert.equal((await readLiveFromTranscript(root, join(tmpdir(), "elsewhere.jsonl"), sid, marker, null)).found, false, "outside the root");
  } finally { rmSync(root, { recursive: true, force: true }); }
});

/** A stand-in for the SSE response: collects what is written, ends on `end`. */
function fakeRes() {
  const out: string[] = [];
  const res = { writable: true, ended: false, out, writeHead() { return res; }, flushHeaders() {}, on() { return res; },
    write(s: string) { out.push(s); return true; }, end() { res.ended = true; res.writable = false; } };
  return res;
}
const PEER = { peerId: "peer_0000000000000001", keyId: "k1", state: "active" } as never;
const drain = () => new Promise((r) => setTimeout(r, 30));

test("stop sharing holds on reconnect: no replay from after=0, another epoch or a fresh process; one sharing-stopped, then the end", async () => {
  const h = hubRig();
  try {
    h.hub.begin(h.t);
    h.hub.push("mpt_1", { kind: "say", text: "BEFORE-STOP-NEEDLE" });
    h.clock.advance(1000);
    h.hub.push("mpt_1", { kind: "tool", text: "Read a.ts" });
    h.hub.stopSharing("mpt_1");
    h.store.updateInbound("mpt_1", { live: "stopped" });
    const task = h.store.getInbound("mpt_1")!;
    for (const [after, epoch] of [[0, null], [1, h.hub.epoch], [0, "other-epoch"]] as const) {
      const res = fakeRes();
      h.hub.serve(res as never, { peer: PEER, task, after, epoch, nonce: NONCE });
      await drain();
      const all = res.out.join("");
      assert.ok(!all.includes("BEFORE-STOP-NEEDLE") && !all.includes("Read a.ts"), `no replay (after=${after})`);
      assert.match(all, /sharing-stopped/);
      assert.equal(res.ended, true, "closed at once");
    }
    // A fresh process (no buffer) with the task still `stopped`: closed at once too.
    const fresh = new LiveHub({ signer: KeySigner.generate(), store: h.store, trust: { byId: () => null } as never, journal: new MpJournal(mkdtempSync(join(tmpdir(), "mp-live-j-")), h.clock.now), now: h.clock.now });
    const res = fakeRes();
    fresh.serve(res as never, { peer: PEER, task, after: 0, epoch: null, nonce: NONCE });
    await drain();
    assert.equal(res.ended, true);
    assert.equal(fresh.openStreams, 0);
  } finally { await h.close(); }
});

test("hub memory: the buffer of a task is freed when it ends (and when it is gone)", async () => {
  const h = hubRig();
  try {
    h.hub.begin(h.t);
    h.hub.push("mpt_1", { kind: "say", text: "x" });
    assert.equal(h.hub.buffered, 1);
    h.store.updateInbound("mpt_1", { state: "answered", answeredAt: h.clock.now() } as never);
    h.hub.onTaskChange(h.store.getInbound("mpt_1")!);
    assert.equal(h.hub.buffered, 0);
  } finally { await h.close(); }
});

test("hub streams: 2 per task, 8 per pair, 32 overall; heartbeat; one connection lives at most connMaxMs", async () => {
  const h = hubRig();
  try {
    const task = (id: string) => ({ ...h.t, id });
    const peer = (n: number) => ({ peerId: `peer_${String(n).padStart(16, "0")}`, keyId: "k", state: "active" }) as never;
    const serve = (id: string, p: number) => h.hub.serve(fakeRes() as never, { peer: peer(p), task: task(id), after: 0, epoch: null, nonce: NONCE });
    serve("t1", 1); serve("t1", 1);
    assert.equal(h.hub.admit("t1", "peer_0000000000000001"), false, "2 per task");
    for (let i = 2; i <= 7; i++) serve(`t${i}`, 1);
    assert.equal(h.hub.admit("t99", "peer_0000000000000001"), false, "8 per pair");
    assert.equal(h.hub.admit("t99", "peer_0000000000000002"), true);
    for (let p = 2; p <= 4; p++) for (let i = 0; i < 8; i++) serve(`p${p}t${i}`, p);
    assert.equal(h.hub.openStreams, 32);
    assert.equal(h.hub.admit("t99", "peer_0000000000000005"), false, "32 overall");
    h.hub.closeAll();
  } finally { await h.close(); }
  const g = hubRig();
  try {
    const hub = new LiveHub({ signer: KeySigner.generate(), store: g.store, trust: { byId: () => null } as never, journal: new MpJournal(mkdtempSync(join(tmpdir(), "mp-live-j-")), g.clock.now), now: g.clock.now, hbMs: 10, connMaxMs: 80 });
    const res = fakeRes();
    hub.serve(res as never, { peer: PEER, task: g.t, after: 0, epoch: null, nonce: NONCE });
    await new Promise((r) => setTimeout(r, 40));
    assert.ok(res.out.some((s) => s === ": hb\n\n"), "heartbeat");
    assert.equal(res.ended, false);
    await new Promise((r) => setTimeout(r, 100));
    assert.equal(res.ended, true, "lifetime cap");
  } finally { await g.close(); }
});

test("transcript reader: a tool result quoting the marker is not taken for the prompt", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-live-tr-"));
  const sid = "dddddddd-4444-4444-8444-444444444444";
  const file = join(root, `${sid}.jsonl`);
  try {
    const line = (o: unknown) => JSON.stringify(o) + "\n";
    writeFileSync(file, line(prompt) + line(toolUse("toolu_1", "Grep", { pattern: "MP-" })) + line(toolResult("toolu_1", `found MP-${marker}`)));
    const r = await readLiveFromTranscript(root, file, sid, marker, null);
    assert.equal(r.records.length, 3, "from the real prompt");
    assert.deepEqual(new LiveWindow(marker, { say: true }).feed(r.records).map((e) => e.kind), ["tool", "tool-end"]);
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("sender memory: a finished task's live view stays readable for a while, then it is freed; a removed task at once", () => {
  const clock = new FakeClock();
  const tasks = [{ id: "mpo_1", state: "answered" }, { id: "mpo_2", state: "working" }];
  const store = { listOutbound: () => tasks, getOutbound: (id: string) => tasks.find((t) => t.id === id) ?? null, updateOutbound: () => undefined };
  const w = new LiveWatcher({ store: store as never, trust: { byId: () => null } as never, client: {} as never, journal: { append: async () => undefined } as never, now: clock.now, poke: () => undefined });
  const inner = w as unknown as { create(id: string): unknown };
  inner.create("mpo_1"); inner.create("mpo_2");
  w.sync();
  assert.equal(w.watching, 2);
  assert.ok(w.view("mpo_1"), "readable right after the end");
  clock.advance(LIVE_KEEP_MS);
  w.sync();
  assert.equal(w.watching, 1, "the finished one is freed");
  tasks.splice(1, 1);
  w.sync();
  assert.equal(w.watching, 0, "a removed task is freed");
});
