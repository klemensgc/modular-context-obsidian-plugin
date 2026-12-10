/** Multiplayer entrance: filter order and refusals (OS-chosen ports), A2A version and extensions, the card,
 *  ownership of tasks, cancel, and serialization through the SDK. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { randomBytes } from "node:crypto";
import { Task } from "@a2a-js/sdk";
import type { PeerInfo } from "../core/peer-guard";
import { A2A_VERSION, EXT_MP, EXT_OWN, EXT_SIG, HELD_RETRY_MS, MP_PROTOCOL, MP_PROTOCOL_MIN, PAIR_ACCEPT_PATH, PAIR_BYE_PATH, PAIR_PATH, PEER_BODY_MAX, REQUEST_COMPONENTS } from "./constants";
import { EXTENSIONS_HEADER_VALUE, PeerClient } from "./peer-client";
import { matchRoute } from "./peer-gate";
import { parseSignatureHeaders, signRequest, verifyRequest, verifyResponse } from "./signature";
import { KeySigner } from "./signer";
import { mintHumanApproval } from "./trust-store";
import { writeJsonAtomic } from "./fsx";
import { startRig, type Rig, type RigOptions } from "./testing/harness";
import { delivered, pairNodes, startFlowRig } from "./testing/flow-rig";
import { AGENT, blockFile, journalOf, localApi, NOT_APP, peerAt, restartCore, startPeopleRig, UNKNOWN, type PeopleRig } from "./testing/people";
import { parseInviteLink } from "./schema";
import { MultiplayerCore } from "./core";
import { Outbound, OutboundError } from "./outbound";
import { FakeFlowHost } from "./testing/fake-flow-host";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const HUMAN: PeerInfo = { pid: 1, kind: "human" };
const HOST = "b.example.ts.net:8443";

function raw(port: number, method: string, path: string, headers: Record<string, string>, body: string | Buffer = ""): Promise<{ status: number; body: string; headers: Record<string, unknown> }> {
  return new Promise((resolve, reject) => {
    const b = typeof body === "string" ? Buffer.from(body) : body;
    const req = request({ host: "127.0.0.1", port, method, path, headers: { "content-length": String(b.length), ...headers }, agent: false }, (res) => {
      // An open stream never ends: its status and headers are the answer (an assertion fails instead of a hang).
      if (String(res.headers["content-type"] ?? "").startsWith("text/event-stream")) {
        resolve({ status: res.statusCode ?? 0, body: "", headers: res.headers });
        res.destroy();
        return;
      }
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => resolve({ status: res.statusCode ?? 0, body: Buffer.concat(c).toString("utf8"), headers: res.headers }));
    });
    req.on("error", reject);
    req.end(b);
  });
}

async function paired(opts: RigOptions = {}): Promise<Rig> {
  const rig = await startRig(["a", "b"], undefined, opts);
  await pairNodes(rig, rig.nodes.a, rig.nodes.b);
  return rig;
}

/** Signed request from A straight to B's entrance, with the login header the stand-in would add. */
async function signedFromA(rig: Rig, method: "GET" | "POST", path: string, body: string, over: { version?: string; ext?: string; nonce?: string; headers?: Record<string, string>; at?: number } = {}) {
  const a = rig.nodes.a;
  const buf = Buffer.from(body);
  const qi = path.indexOf("?");
  const h = await signRequest(a.core.signer, { method, authority: HOST, path: qi < 0 ? path : path.slice(0, qi), query: qi < 0 ? "?" : path.slice(qi), body: buf,
    a2aVersion: over.version ?? A2A_VERSION, extensions: over.ext ?? EXTENSIONS_HEADER_VALUE },
    { now: over.at ?? rig.clock.now(), nonce: over.nonce ?? `n${Math.random().toString(36).slice(2).padEnd(21, "x")}`.slice(0, 22) });
  return raw(rig.nodes.b.port, method, path, { host: HOST, "tailscale-user-login": a.login, ...(method === "POST" ? { "content-type": "application/a2a+json" } : {}), ...h, ...(over.headers ?? {}) }, buf);
}

const msg = (over: Record<string, unknown> = {}) => JSON.stringify({ message: { messageId: `m${Math.random().toString(36).slice(2, 10)}`, role: "ROLE_USER",
  parts: [{ text: "hello" }], extensions: [EXT_MP, EXT_SIG],
  metadata: { [EXT_MP]: { kind: "ask-person", senderTaskId: "mpo_x", ttlSeconds: 86400, returnContext: { hasReturnTo: false }, sentAt: 1 } }, ...over } });

test("route table: allow-list only", () => {
  assert.deepEqual(matchRoute("GET", "/.well-known/agent-card.json"), { r: "card" });
  assert.deepEqual(matchRoute("GET", "/a2a/v1/tasks/mpt_1"), { r: "get", id: "mpt_1" });
  assert.deepEqual(matchRoute("POST", "/a2a/v1/tasks/mpt_1:cancel"), { r: "cancel", id: "mpt_1" });
  assert.equal(matchRoute("DELETE", "/a2a/v1/tasks/mpt_1"), null);
  assert.equal(matchRoute("GET", "/a2a/v1/tasks/../x"), null);
  // Undeclared operations of the binding are routed (after authentication they answer with the matching A2A error).
  // Live view (stage 1b): the streaming operations are routed; a gate without a hub answers UnsupportedOperation.
  assert.deepEqual(matchRoute("POST", "/a2a/v1/message:stream"), { r: "send-stream" });
  assert.deepEqual(matchRoute("GET", "/a2a/v1/tasks/mpt_1:subscribe"), { r: "subscribe", id: "mpt_1" });
  assert.deepEqual(matchRoute("POST", "/a2a/v1/tasks/mpt_1:subscribe"), { r: "unsupported", why: "stream" });
  assert.deepEqual(matchRoute("POST", "/a2a/v1/tasks/mpt_1/pushNotificationConfigs"), { r: "unsupported", why: "push" });
  assert.deepEqual(matchRoute("DELETE", "/a2a/v1/tasks/mpt_1/pushNotificationConfigs/c1"), { r: "unsupported", why: "push" });
  assert.deepEqual(matchRoute("GET", "/a2a/v1/extendedAgentCard"), { r: "unsupported", why: "extended-card" });
  assert.equal(matchRoute("DELETE", "/a2a/v1/tasks/mpt_1/pushNotificationConfigs"), null);
  assert.equal(matchRoute("PUT", "/a2a/v1/message:stream"), null);
  assert.equal(matchRoute("GET", "/api/agents"), null);
  assert.deepEqual(matchRoute("POST", PAIR_BYE_PATH), { r: "pair-bye" });
  assert.equal(matchRoute("GET", PAIR_BYE_PATH), null);
});

test("filter order: 404 before Host, Host before tailnet, browser headers 403, 415, 413 without reading the body", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const port = rig.nodes.b.port;
    assert.equal((await raw(port, "GET", "/api/agents", { host: "evil" })).status, 404);
    assert.equal((await raw(port, "OPTIONS", "/a2a/v1/tasks", { host: HOST })).status, 403);
    const wh = await raw(port, "GET", "/a2a/v1/tasks", { host: "127.0.0.1:1" });
    assert.equal(wh.status, 403); assert.match(wh.body, /wrong-host/);
    const nt = await raw(port, "GET", "/a2a/v1/tasks", { host: HOST });
    assert.equal(nt.status, 403); assert.match(nt.body, /not-tailnet/);
    const br = await raw(port, "GET", "/a2a/v1/tasks", { host: HOST, "tailscale-user-login": "a@example.test", origin: "https://x" });
    assert.equal(br.status, 403); assert.match(br.body, /browser/);
    assert.equal((await raw(port, "POST", "/a2a/v1/message:send", { host: HOST, "tailscale-user-login": "a@example.test", "content-type": "text/plain" }, "x")).status, 415);
    const big = await raw(port, "POST", "/a2a/v1/message:send", { host: HOST, "tailscale-user-login": "a@example.test", "content-type": "application/json",
      "content-length": String(PEER_BODY_MAX + 1) }, "").catch((e) => ({ status: -1, body: String(e), headers: {} }));
    assert.ok(big.status === 413 || big.status === -1, `413 expected, got ${big.status}`);
    const card = await raw(port, "GET", "/.well-known/agent-card.json", { host: HOST, "tailscale-user-login": "a@example.test" });
    assert.equal(card.status, 200);
    const c = JSON.parse(card.body);
    assert.equal(c.supportedInterfaces[0].url, "https://b.example.ts.net:8443/a2a/v1");
    assert.equal(c.supportedInterfaces[0].protocolVersion, "1.0");
    assert.equal(c.capabilities.streaming, true);
    assert.deepEqual(c.capabilities.extensions.map((e: { uri: string; required: boolean }) => [e.uri, e.required]), [[EXT_MP, true], [EXT_SIG, true], [EXT_OWN, false]]);
    // Authentication is the signature extension, not an A2A security scheme: no mislabeled (e.g. mTLS) scheme.
    assert.equal(JSON.stringify(c.securitySchemes ?? {}).includes("mtls"), false);
    assert.deepEqual(c.securityRequirements ?? [], []);
    // Unsigned request from a known-shape client: 401 with no body (nobody is paired yet either).
    const uns = await raw(port, "GET", "/a2a/v1/tasks", { host: HOST, "tailscale-user-login": "a@example.test" });
    assert.equal(uns.status, 401); assert.equal(uns.body, "");
  } finally { await rig.close(); }
});

test("A2A: version and extensions required; malformed message; foreign tasks not visible; cancel; list", async () => {
  const rig = await paired();
  try {
    const v0 = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg(), { version: "0.3" });
    assert.equal(v0.status, 400); assert.match(v0.body, /VERSION_NOT_SUPPORTED/);
    const vNone = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg(), { version: "" });
    assert.equal(vNone.status, 400);
    const ext = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg(), { ext: EXT_MP });
    assert.equal(ext.status, 400); assert.match(ext.body, /EXTENSION_SUPPORT_REQUIRED/);
    const bad = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg({ contextId: "x" }));
    assert.equal(bad.status, 400); assert.match(bad.body, /invalid field: message.contextId/);
    assert.ok(bad.headers["signature"], "errors after verification are signed");
    const sent = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg());
    assert.equal(sent.status, 200);
    const task = Task.fromJSON(JSON.parse(sent.body).task);
    assert.equal(JSON.parse(sent.body).task.status.state, "TASK_STATE_SUBMITTED");
    assert.equal((task.metadata as Record<string, { awaiting: string }>)[EXT_MP].awaiting, "recipient-approval");
    const got = await signedFromA(rig, "GET", `/a2a/v1/tasks/${task.id}`, "");
    assert.equal(got.status, 200);
    const nf = await signedFromA(rig, "GET", "/a2a/v1/tasks/mpt_nope", "");
    assert.equal(nf.status, 404); assert.match(nf.body, /TASK_NOT_FOUND/);
    const list = await signedFromA(rig, "GET", "/a2a/v1/tasks?pageSize=10", "");
    assert.equal(JSON.parse(list.body).tasks.length, 1);
    const cancel = await signedFromA(rig, "POST", `/a2a/v1/tasks/${task.id}:cancel`, "{}");
    assert.equal(JSON.parse(cancel.body).status.state, "TASK_STATE_CANCELED");
    const again = await signedFromA(rig, "POST", `/a2a/v1/tasks/${task.id}:cancel`, "{}");
    assert.equal(again.status, 400); assert.match(again.body, /TASK_NOT_CANCELABLE/);
    // Another login with A's valid signature: header and key disagree → 403 with empty body.
    const spoof = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { headers: { "tailscale-user-login": "c@example.test" } });
    assert.equal(spoof.status, 403); assert.equal(spoof.body, "");
    // Replay of the same nonce.
    const r1 = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { nonce: "replayreplayreplayrepl" });
    const r2 = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { nonce: "replayreplayreplayrepl" });
    assert.equal(r1.status, 200); assert.equal(r2.status, 401);
  } finally { await rig.close(); }
});

test("valve: more than 120 requests a minute from one login → 429", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    let last = 0;
    for (let i = 0; i < 121; i++) last = (await raw(rig.nodes.b.port, "GET", "/.well-known/agent-card.json", { host: HOST, "tailscale-user-login": "a@example.test" })).status;
    assert.equal(last, 429);
  } finally { await rig.close(); }
});

// ── the beta between people, a wrong clock, valves for a person ──

const attachmentPart = { raw: Buffer.from("notes", "utf8").toString("base64"), filename: "notes.md", mediaType: "text/markdown" };
const metaOf = (kind: string, extra: Record<string, unknown> = {}) => ({ [EXT_MP]: { kind, senderTaskId: "mpo_x", ttlSeconds: 86400, returnContext: { hasReturnTo: false }, sentAt: 1, ...extra } });

test("beta: from a person a question to the person or a request to the agent, one text part, no chain; anything else gets a signed not-in-beta and creates nothing", async () => {
  const rig = await paired({ beta: true });
  try {
    const b = rig.nodes.b;
    const refused = [
      ["a request to the agent with a file", msg({ parts: [{ text: "look" }, attachmentPart], metadata: metaOf("ask-agent") })],
      ["a file for review", msg({ parts: [{ text: "look" }, attachmentPart], metadata: metaOf("review-attachment") })],
      ["a second part on a question", msg({ parts: [{ text: "look" }, attachmentPart] })],
      ["a chain", msg({ referenceTaskIds: ["mpt_parent"], metadata: metaOf("ask-person", { chain: { depth: 1, parentLogin: null } }) })],
      ["a chained request to the agent", msg({ referenceTaskIds: ["mpt_parent"], metadata: metaOf("ask-agent", { chain: { depth: 1, parentLogin: null } }) })],
    ] as const;
    for (const [label, body] of refused) {
      const r = await signedFromA(rig, "POST", "/a2a/v1/message:send", body);
      assert.equal(r.status, 403, label);
      assert.deepEqual(JSON.parse(r.body), { error: "not-in-beta" }, label);
      assert.ok(r.headers["signature"], `${label}: the refusal is signed`);
    }
    // Who answers, where and how is picked only by the person on the card: the request has no field for it.
    for (const key of ["cwd", "sid", "sandbox", "model", "project", "executor"]) {
      const r = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg({ metadata: metaOf("ask-agent", { [key]: key === "sid" ? "bbbbbbbb-2222-4222-8222-222222222222" : "/etc" }) }));
      assert.equal(r.status, 400, key);
      assert.match(r.body, /invalid field/, key);
    }
    assert.equal(b.core.store.listInbound().length, 0, "nothing was created");
    const filesDir = join(b.dir, "files");
    assert.equal(existsSync(filesDir) ? readdirSync(filesDir).length : 0, 0, "no file was written");
    // The card announces the question to the person and the request to the agent.
    const card = JSON.parse((await raw(b.port, "GET", "/.well-known/agent-card.json", { host: HOST, "tailscale-user-login": "a@example.test" })).body);
    assert.deepEqual(card.skills.map((x: { id: string }) => x.id), ["ask-person", "ask-agent"]);
    // ... and no live view, no stream and no diff input, which have no screen in the beta.
    assert.equal(card.capabilities.streaming, false);
    assert.deepEqual(card.defaultInputModes, ["text/plain"]);
    const mp = card.capabilities.extensions.find((e: { uri: string }) => e.uri === EXT_MP);
    assert.equal(/live view/i.test(mp.description), false, mp.description);
    // A plain question and a plain request to the agent pass.
    const ok = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg());
    assert.equal(ok.status, 200);
    const agent = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg({ metadata: metaOf("ask-agent") }));
    assert.equal(agent.status, 200, agent.body);
    assert.deepEqual(b.core.store.listInbound().map((t) => t.kind).sort(), ["ask-agent", "ask-person"]);
    // Subscribing to either is refused like message:stream (signed not-in-beta).
    for (const res of [ok, agent]) {
      const sub = await signedFromA(rig, "GET", `/a2a/v1/tasks/${JSON.parse(res.body).task.id as string}:subscribe`, "");
      assert.equal(sub.status, 403);
      assert.deepEqual(JSON.parse(sub.body), { error: "not-in-beta" });
      assert.ok(sub.headers["signature"], "the refusal is signed");
    }
  } finally { await rig.close(); }
});

test("beta: until the app's frame says it shows them, requests to the agent are neither announced nor taken (not-in-beta); the frame turns them on", async () => {
  const rig = await paired({ beta: true, agentRequests: false });
  try {
    const b = rig.nodes.b;
    const skills = async () => JSON.parse((await raw(b.port, "GET", "/.well-known/agent-card.json", { host: HOST, "tailscale-user-login": "a@example.test" })).body)
      .skills.map((x: { id: string }) => x.id);
    assert.deepEqual(await skills(), ["ask-person"], "not announced");
    const off = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg({ metadata: metaOf("ask-agent") }));
    assert.deepEqual([off.status, JSON.parse(off.body)], [403, { error: "not-in-beta" }]);
    assert.ok(off.headers["signature"], "the refusal is signed");
    assert.equal(b.core.store.listInbound().length, 0, "nothing waits where nobody could see it");
    // A sender whose app does not show them cannot start one either.
    await assert.rejects(new Outbound(rig.nodes.a.core, new FakeFlowHost(), rig.clock.now)
      .preview({ to: rig.nodes.a.core.trust.list()[0].peerId, kind: "ask-agent", quote: "hi", attachment: null, returnTo: null }),
    (e: OutboundError) => e.status === 409 && e.code === "not-in-beta");
    // A frame without the key keeps them off; with `agentRequests: true` they are announced and taken.
    assert.equal(b.core.agentRequests, false);
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login, agentRequests: true });
    assert.equal(b.core.agentRequests, true);
    assert.deepEqual(await skills(), ["ask-person", "ask-agent"]);
    const on = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg({ metadata: metaOf("ask-agent") }));
    assert.equal(on.status, 200, on.body);
    await b.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 3, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login });
    assert.equal(b.core.agentRequests, false, "a later frame without the key turns them off again");
  } finally { await rig.close(); }
});

test("beta: a prompt from another Mac of the same person still passes the entrance (own-prompt is not a person request)", async () => {
  const r = await startFlowRig(["a", "d"], undefined, { logins: { d: "a@example.test" }, beta: true });
  try {
    const { a, d } = r.n;
    await pairNodes(r, a, d);
    const pa = d.core.trust.list().find((p) => p.address === a.address)!;
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
    d.core.store.setConfig({ ownControl: true });
    d.host.addSession({ sid: "dddddddd-4444-4444-8444-444444444444", name: "api" });
    const pd = a.core.trust.list().find((p) => p.address === d.address)!;
    const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "run the tests", attachment: null, returnTo: null,
      ownSid: "dddddddd-4444-4444-8444-444444444444" }, mintHumanApproval(HUMAN, "own-send", pd.peerId, r.clock.now()));
    await delivered(a, t.id);
    assert.equal(a.core.store.getOutbound(t.id)!.state !== "failed", true, "not refused");
    assert.equal(d.core.store.listInbound().filter((x) => x.kind === "own-prompt").length, 1, "the own-prompt arrived");
  } finally { await r.close(); }
});

test("clock: a correct signature refused only for its time gets 401 clock-skew; a bad signature gets an empty 401", async () => {
  const rig = await paired();
  try {
    const old = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { at: rig.clock.now() - 120_000 });
    assert.equal(old.status, 401);
    assert.deepEqual(JSON.parse(old.body), { error: "clock-skew" });
    const ahead = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg(), { at: rig.clock.now() + 120_000 });
    assert.equal(ahead.status, 401);
    assert.deepEqual(JSON.parse(ahead.body), { error: "clock-skew" });
    assert.equal(rig.nodes.b.core.store.listInbound().length, 0);
    const bad = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { headers: { signature: "mo=:AAAA:" } });
    assert.equal(bad.status, 401);
    assert.equal(bad.body, "");
    // Old time AND a broken signature: no hint (the hint never helps someone without the key).
    const both = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { at: rig.clock.now() - 120_000, headers: { signature: "mo=:AAAA:" } });
    assert.equal(both.status, 401);
    assert.equal(both.body, "");
  } finally { await rig.close(); }
});

test("clock: an invite with a correct signature refused only for its time gets 401 clock-skew; a bad signature gets an empty 401; nothing is recorded", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const a = rig.nodes.a, b = rig.nodes.b;
    const body = JSON.stringify((a.core as unknown as { pairBody(id: string): object }).pairBody("I".repeat(22)));
    const old = await signedFromA(rig, "POST", PAIR_PATH, body, { at: rig.clock.now() - 120_000 });
    assert.equal(old.status, 401);
    assert.deepEqual(JSON.parse(old.body), { error: "clock-skew" });
    const bad = await signedFromA(rig, "POST", PAIR_PATH, body, { at: rig.clock.now() - 120_000, headers: { signature: "mo=:AAAA:" } });
    assert.equal(bad.status, 401);
    assert.equal(bad.body, "", "old time and a broken signature: no hint");
    const fresh = await signedFromA(rig, "POST", PAIR_PATH, body, { headers: { signature: "mo=:AAAA:" } });
    assert.equal(fresh.status, 401);
    assert.equal(fresh.body, "");
    assert.equal(b.core.trust.list().length, 0, "no invite recorded");
  } finally { await rig.close(); }
});

test("valve: at most 5 requests of one pair wait for the person; the sixth gets a signed 429 too-many-open and creates nothing", async () => {
  const rig = await paired({ beta: true });
  try {
    const b = rig.nodes.b;
    for (let i = 1; i <= 5; i++) assert.equal((await signedFromA(rig, "POST", "/a2a/v1/message:send", msg())).status, 200, `question ${i}`);
    const sixth = await signedFromA(rig, "POST", "/a2a/v1/message:send", msg());
    assert.equal(sixth.status, 429);
    assert.deepEqual(JSON.parse(sixth.body), { error: "too-many-open" });
    assert.ok(sixth.headers["signature"], "signed");
    assert.equal(b.core.store.listInbound().length, 5);
    // A retry of one of the five (same message id) still returns that task, not 429.
    const first = b.core.store.listInbound()[0];
    b.core.store.updateInbound(first.id, { state: "declined", reason: "declined" }, { expectState: "received" });
    assert.equal((await signedFromA(rig, "POST", "/a2a/v1/message:send", msg())).status, 200, "after one decline the next one passes");
    assert.equal(b.core.store.listInbound().length, 6);
  } finally { await rig.close(); }
});

test("valve under concurrency: 12 questions sent at once while inbox.json is busy give exactly 5 × 200 and 7 × 429, and 5 cards", async () => {
  const rig = await paired({ beta: true });
  try {
    const b = rig.nodes.b;
    // Another write of inbox.json is under way (a slow disk, an expiry, another request): the queue waits for it.
    const file = (b.core.store as unknown as { inboxFile: { queue: Promise<void> } }).inboxFile;
    let release!: () => void;
    const busy = new Promise<void>((r) => { release = r; });
    file.queue = file.queue.then(() => busy);
    const writing = (b.core as unknown as { handler: { writing: Map<string, unknown> } }).handler.writing;
    const sent = Array.from({ length: 12 }, () => signedFromA(rig, "POST", "/a2a/v1/message:send", msg()));
    const t0 = Date.now();
    while (writing.size < 12 && Date.now() - t0 < 10_000) await new Promise((r) => setTimeout(r, 10));
    assert.equal(writing.size, 12, "all twelve wait for the write queue");
    release();
    const res = await Promise.all(sent);
    const codes = res.map((r) => r.status).sort();
    assert.deepEqual(codes, [...Array(5).fill(200), ...Array(7).fill(429)]);
    for (const r of res.filter((x) => x.status === 429)) {
      assert.deepEqual(JSON.parse(r.body), { error: "too-many-open" });
      assert.ok(r.headers["signature"], "signed");
    }
    assert.equal(b.core.store.listInbound().length, 5, "five cards in the process");
    await b.core.store.flush();
    const disk = JSON.parse(readFileSync(join(b.dir, "inbox.json"), "utf8")) as { tasks: unknown[] };
    assert.equal(disk.tasks.length, 5, "five cards on disk");
  } finally { await rig.close(); }
});

test("replay: the same signed request after the recipient restarts is still 401; a repeated message id after a decline returns the same task", async () => {
  const rig = await paired({ beta: true });
  try {
    const { b } = rig.nodes;
    const body = msg();
    const id = JSON.parse(body).message.messageId as string;
    const first = await signedFromA(rig, "POST", "/a2a/v1/message:send", body, { nonce: "restartrestartrestart1" });
    assert.equal(first.status, 200);
    const taskId = JSON.parse(first.body).task.id as string;
    // Restart of B's service: same directory, a new core.
    await b.core.close();
    const again = new MultiplayerCore({ dir: b.dir, peerPort: 0, sandbox: true, version: "0", now: rig.clock.now, tickMs: 0, beta: true });
    await again.init();
    await again.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login });
    try {
      const port = again.gate.port!;
      const h = await signRequest(rig.nodes.a.core.signer, { method: "POST", authority: HOST, path: "/a2a/v1/message:send", query: "?", body: Buffer.from(body),
        a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE }, { now: rig.clock.now(), nonce: "restartrestartrestart1" });
      const replay = await raw(port, "POST", "/a2a/v1/message:send", { host: HOST, "tailscale-user-login": "a@example.test", "content-type": "application/a2a+json", ...h }, body);
      assert.equal(replay.status, 401, "a used nonce stays used after a restart");
      // Decline it, then the sender repeats the message id with a fresh signature: the same task, REJECTED, one card.
      const t = again.store.listInbound().find((x) => x.messageId === id)!;
      again.store.updateInbound(t.id, { state: "declined", reason: "declined" }, { expectState: "received" });
      const h2 = await signRequest(rig.nodes.a.core.signer, { method: "POST", authority: HOST, path: "/a2a/v1/message:send", query: "?", body: Buffer.from(body),
        a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE }, { now: rig.clock.now(), nonce: "restartrestartrestart2" });
      const dup = await raw(port, "POST", "/a2a/v1/message:send", { host: HOST, "tailscale-user-login": "a@example.test", "content-type": "application/a2a+json", ...h2 }, body);
      assert.equal(dup.status, 200);
      assert.equal(JSON.parse(dup.body).task.id, taskId);
      assert.equal(JSON.parse(dup.body).task.status.state, "TASK_STATE_REJECTED");
      assert.equal(again.store.listInbound().length, 1, "one card");
    } finally { await again.close(); }
  } finally { await rig.close(); }
});

test("replay: the same signed invite or answer to an invite sent again is 401 and changes nothing", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const b = rig.nodes.b;
    const body = JSON.stringify((rig.nodes.a.core as unknown as { pairBody(id: string): object }).pairBody("R".repeat(22)));
    const first = await signedFromA(rig, "POST", PAIR_PATH, body, { nonce: "pairreplaypairreplay01" });
    assert.equal(first.status, 202);
    const replay = await signedFromA(rig, "POST", PAIR_PATH, body, { nonce: "pairreplaypairreplay01" });
    assert.equal(replay.status, 401, "a used nonce is refused before the pair route looks at the body");
    assert.equal(replay.body, "");
    assert.equal(b.core.trust.list().length, 1, "one invite");
  } finally { await rig.close(); }
});

test("an answer to an invite nobody here sent leaves no nonce in memory or in nonces.json; a genuine answer still pairs", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const b = rig.nodes.b;
    await b.core.nonces.flush();
    const keysBefore = b.core.nonces.keys;
    const strangers: string[] = [];
    for (let i = 0; i < 40; i++) {
      // A fresh key each time, signed by that key (proof of possession passes), for an invite that does not exist.
      const k = KeySigner.generate();
      strangers.push(k.keyId());
      const body = Buffer.from(JSON.stringify({ v: 1, displayName: "X", address: rig.nodes.a.address, key: k.publicJwk(), invite: "S".repeat(22), version: "1.0.0" }));
      const h = await signRequest(k, { method: "POST", authority: HOST, path: PAIR_ACCEPT_PATH, query: "?", body, a2aVersion: A2A_VERSION, extensions: EXTENSIONS_HEADER_VALUE },
        { now: rig.clock.now(), nonce: `s${i}`.padEnd(22, "x") });
      const r = await raw(b.port, "POST", PAIR_ACCEPT_PATH, { host: HOST, "tailscale-user-login": rig.nodes.a.login, "content-type": "application/a2a+json", ...h }, body);
      assert.equal(r.status, 403);
    }
    await b.core.nonces.flush();
    assert.equal(b.core.nonces.keys, keysBefore, "no key of a refused answer is remembered");
    const file = existsSync(join(b.dir, "nonces.json")) ? readFileSync(join(b.dir, "nonces.json"), "utf8") : "";
    assert.ok(strangers.every((k) => !file.includes(k)), "no key of a refused answer reaches nonces.json");
    // Control: a genuine invite and its answer still pair, and the same answer sent again is a replay.
    await pairNodes(rig, rig.nodes.a, b);
    assert.ok(b.core.nonces.keys > keysBefore, "a genuine answer's nonce is remembered");
  } finally { await rig.close(); }
});

// ── the pair is checked again in the write queue of a request ──

/** Holds every later write of one file until `release` (a slow disk, or another write of that file). */
function holdQueue(store: unknown, file: "inboxFile"): () => void {
  const f = (store as Record<string, { queue: Promise<void> }>)[file];
  let release!: () => void;
  const gate = new Promise<void>((res) => { release = res; });
  f.queue = f.queue.then(() => gate);
  return release;
}
async function writingAtSam(core: MultiplayerCore): Promise<void> {
  const writing = (core.handler as unknown as { writing: Map<string, unknown> }).writing;
  for (let i = 0; i < 400 && writing.size === 0; i++) await new Promise((res) => setTimeout(res, 5));
  assert.equal(writing.size, 1, "Sam's entrance holds the write of the question");
}

test("a pair removed or paused while its question is being written: nothing is created, the sender is refused as after the change", async () => {
  const r = await startPeopleRig(["n", "s"]);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const pn = peerAt(n, s);
    // Paused during the write: a signed 403 paused, the question waits at Nora.
    let release = holdQueue(s.core.store, "inboxFile");
    const q1 = await n.core.createOutbound({ peerId: pn.peerId, kind: "ask-person", quote: "Paused meanwhile?", attachment: null, returnTo: null });
    let pass = n.core.tick();
    await writingAtSam(s.core);
    const ps = peerAt(s, n);
    s.core.trust.apply(s.core.trust.planSetState(mintHumanApproval(HUMAN, "pause", ps.peerId, r.clock.now())!, ps.peerId, "paused"));
    release();
    await pass;
    assert.equal(s.core.store.listInbound().length, 0, "nothing created while paused");
    assert.deepEqual([n.core.store.getOutbound(q1.id)!.state, n.core.store.getOutbound(q1.id)!.heldReason], ["held", "paused"]);
    // Removed during the write: refused like an unknown pair, so the question waits not-paired (for a repair).
    await s.core.trust.commit(s.core.trust.planSetState(mintHumanApproval({ ...HUMAN, supervisor: true }, "resume", ps.peerId, r.clock.now(), { sealed: true })!, ps.peerId, "active"));
    release = holdQueue(s.core.store, "inboxFile");
    const q2 = await n.core.createOutbound({ peerId: pn.peerId, kind: "ask-person", quote: "Still there?", attachment: null, returnTo: null });
    pass = n.core.tick();
    await writingAtSam(s.core);
    const removed = s.core.removePair(mintHumanApproval(HUMAN, "remove", ps.peerId, r.clock.now())!, ps.peerId);
    release();
    await removed;
    await pass;
    assert.deepEqual(s.core.store.listInbound().map((t) => [t.quote, t.state]), [], "no open question of a removed pair");
    assert.deepEqual([n.core.store.getOutbound(q2.id)!.state, n.core.store.getOutbound(q2.id)!.heldReason], ["held", "not-paired"]);
  } finally { await r.close(); }
});

test("acceptRequests or ownControl turned off while a request is being written: nothing is created, the sender is refused as after the change", async () => {
  const r = await startPeopleRig(["n", "s"]);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const release = holdQueue(s.core.store, "inboxFile");
    const q = await n.core.createOutbound({ peerId: peerAt(n, s).peerId, kind: "ask-person", quote: "Switched off meanwhile?", attachment: null, returnTo: null });
    const pass = n.core.tick();
    await writingAtSam(s.core);
    await s.core.setConfig({ acceptRequests: false });
    release();
    await pass;
    assert.equal(s.core.store.listInbound().length, 0, "nothing created after the switch went off");
    assert.deepEqual([n.core.store.getOutbound(q.id)!.state, n.core.store.getOutbound(q.id)!.heldReason], ["held", "not-accepting"]);
  } finally { await r.close(); }
  const own = await startFlowRig(["a", "d"], undefined, { logins: { d: "a@example.test" } });
  try {
    const { a, d } = own.n;
    await pairNodes(own, a, d);
    const pa = peerAt(d, a);
    await d.core.grantOwn(mintHumanApproval({ ...HUMAN, supervisor: true }, "own", pa.peerId, own.clock.now())!, pa.peerId, pa.keyId!);
    await d.core.setConfig({ ownControl: true });
    const SID = "dddddddd-4444-4444-8444-444444444444";
    d.host.addSession({ sid: SID, name: "api", cwd: "/Users/nobody/work/northwind-api" });
    const pd = peerAt(a, d);
    const release = holdQueue(d.core.store, "inboxFile");
    const t = a.core.enqueueOutbound({ peerId: pd.peerId, kind: "own-prompt", quote: "run the tests", attachment: null, returnTo: null, ownSid: SID },
      mintHumanApproval(HUMAN, "own-send", pd.peerId, own.clock.now()));
    const pass = a.core.tick();
    await writingAtSam(d.core);
    await d.core.setConfig({ ownControl: false });
    release();
    await pass;
    assert.equal(d.core.store.listInbound().length, 0, "nothing created after own control went off");
    const o = a.core.store.getOutbound(t.id)!;
    assert.deepEqual([o.state, o.failReason], ["failed", "own-off"]);
  } finally { await own.close(); }
});

/** Slow disk: the next write of inbox.json takes its snapshot, then waits on the gate before it reaches the disk. */
function slowNextWrite(store: unknown): { release: () => void; inWrite: Promise<void> } {
  type File = { path: string; queue: Promise<void>; commit(s: () => unknown, w?: () => void): Promise<void> };
  const f = (store as Record<string, File>).inboxFile;
  const real = f.commit.bind(f);
  let release!: () => void;
  const gate = new Promise<void>((res) => { release = res; });
  let entered!: () => void;
  const inWrite = new Promise<void>((res) => { entered = res; });
  let used = false;
  // The same step as AtomicJsonFile.commit, with a wait between the snapshot and the write.
  f.commit = (snapshot, written) => {
    if (used) return real(snapshot, written);
    used = true;
    const p = f.queue.then(async () => {
      const data = snapshot();
      entered();
      await gate;
      await writeJsonAtomic(f.path, data);
      written?.();
    });
    f.queue = p.catch(() => undefined);
    return p;
  };
  return { release, inWrite };
}

test("a pair removed while its question is on the way to the disk: no open question is left and nobody is told about it", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const apiS = await localApi(r, r.n.s);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const pn = peerAt(n, s), ps = peerAt(s, n);
    let told = 0;
    const events = (s.core as unknown as { events: { onInbound: ((t: unknown) => void) | null } }).events;
    const prev = events.onInbound;
    events.onInbound = (t) => { told++; prev?.(t); };
    const slow = slowNextWrite(s.core.store);
    const q = await n.core.createOutbound({ peerId: pn.peerId, kind: "ask-person", quote: "Still there?", attachment: null, returnTo: null });
    const pass = n.core.tick();
    await writingAtSam(s.core);
    await slow.inWrite;
    const removed = s.core.removePair(mintHumanApproval(HUMAN, "remove", ps.peerId, r.clock.now())!, ps.peerId);
    slow.release();
    await removed;
    await pass;
    assert.deepEqual(s.core.store.listInbound().filter((t) => t.state === "received").map((t) => t.quote), [], "no open question of a removed pair");
    assert.deepEqual((await apiS.call("GET", "inbox")).json.inbox, []);
    assert.equal(told, 0, "no notification for it");
    await s.core.store.flush();
    const disk = JSON.parse(readFileSync(join(s.dir, "inbox.json"), "utf8")) as { tasks: { state: string }[] };
    assert.deepEqual(disk.tasks.filter((t) => t.state === "received"), [], "nor on disk");
    assert.deepEqual([n.core.store.getOutbound(q.id)!.state, n.core.store.getOutbound(q.id)!.heldReason], ["held", "not-paired"]);
  } finally { await apiS.close(); await r.close(); }
});

test("a pair paused while its question is on the way to the disk: Nora reads paused, and neither the disk nor a restart leaves an open question", async () => {
  const r = await startPeopleRig(["n", "s"]);
  let back: MultiplayerCore | null = null;
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const pn = peerAt(n, s), ps = peerAt(s, n);
    let told = 0;
    const events = (s.core as unknown as { events: { onInbound: ((t: unknown) => void) | null } }).events;
    const prev = events.onInbound;
    events.onInbound = (t) => { told++; prev?.(t); };
    const slow = slowNextWrite(s.core.store);
    const q = await n.core.createOutbound({ peerId: pn.peerId, kind: "ask-person", quote: "Paused meanwhile?", attachment: null, returnTo: null });
    const pass = n.core.tick();
    await writingAtSam(s.core);
    await slow.inWrite;
    // Nothing else writes inbox.json after the pause: only the entrance can take the question off the disk again.
    await s.core.trust.commit(s.core.trust.planSetState(mintHumanApproval(HUMAN, "pause", ps.peerId, r.clock.now())!, ps.peerId, "paused"));
    slow.release();
    await pass;
    const o = n.core.store.getOutbound(q.id)!;
    assert.deepEqual([o.state, o.heldReason], ["held", "paused"], "Nora was told paused");
    assert.equal(told, 0, "no notification for it");
    await s.core.store.flush();
    const disk = JSON.parse(readFileSync(join(s.dir, "inbox.json"), "utf8")) as { tasks: { state: string }[] };
    assert.deepEqual(disk.tasks.filter((t) => t.state === "received"), [], "not on disk");
    s.flow.stop();
    await s.core.close();
    back = await restartCore(r, s);
    assert.deepEqual(back.store.listInbound().filter((t) => t.state === "received").map((t) => t.quote), [], "nor after a restart");
  } finally { await back?.close(); await r.close(); }
});

test("answering or declining a question of a pair that no longer exists is refused with 409 not-paired", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const apiS = await localApi(r, r.n.s);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const q = await n.core.createOutbound({ peerId: peerAt(n, s).peerId, kind: "ask-person", quote: "Lunch?", attachment: null, returnTo: null });
    await delivered(n, q.id);
    const inbound = s.core.store.listInbound()[0];
    const hash = (await apiS.call("GET", `inbox/${inbound.id}`)).json.card.contentHash;
    // The pair goes away without its requests being closed (the record of the pair alone).
    s.core.trust.remove(mintHumanApproval(HUMAN, "remove", inbound.peerId, r.clock.now())!, inbound.peerId);
    const ans = await apiS.call("POST", `inbox/${inbound.id}/answer`, { contentHash: hash, text: "Sure." });
    assert.deepEqual([ans.status, ans.json.error], [409, "not-paired"]);
    const dec = await apiS.call("POST", `inbox/${inbound.id}/decline`, {});
    assert.deepEqual([dec.status, dec.json.error], [409, "not-paired"]);
    assert.equal(s.core.store.getInbound(inbound.id)!.state, "received", "nothing was written");
  } finally { await apiS.close(); await r.close(); }
});

// ── invite links ──

/** Every byte a node keeps or shows: its files (journal, peers, links, inbox…), what crossed its stand-ins and the
 *  given extra outputs. A link secret must be in none of them. */
function everything(r: PeopleRig, extra: unknown[]): string {
  const files = (dir: string): string[] => readdirSync(dir, { withFileTypes: true }).flatMap((e) =>
    e.isDirectory() ? files(join(dir, e.name)) : [readFileSync(join(dir, e.name), "utf8")]);
  const wire = Object.keys(r.n).flatMap((x) => Object.keys(r.n).filter((y) => y !== x).map((y) => Buffer.concat(r.rig.serve(x, y).captured).toString("utf8")));
  return [...Object.values(r.n).flatMap((n) => files(n.dir)), ...wire, ...extra.map((x) => JSON.stringify(x))].join("\n");
}
const secretOf = (link: string): string => JSON.parse(Buffer.from(link.slice("modularos://join#v1.".length), "base64url").toString("utf8")).t;
const relink = (link: string, patch: Record<string, unknown>): string => {
  const o = JSON.parse(Buffer.from(link.slice("modularos://join#v1.".length), "base64url").toString("utf8"));
  return `modularos://join#v1.${Buffer.from(JSON.stringify({ ...o, ...patch }), "utf8").toString("base64url")}`;
};
type LogFn = (event: string, fields?: Record<string, unknown>) => void;
/** Captures the entrance log of a node (the lines the service writes to its log). */
function captureLog(node: { core: MultiplayerCore }, into: string[]): void {
  (node.core.gate as unknown as { log: LogFn }).log = (ev, f) => { into.push(JSON.stringify({ ev, ...(f ?? {}) })); };
}

test("invite link: Nora makes a link, Sam joins with it, Nora allows; both sides active without the code comparison; the secret is nowhere", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  const logs: string[] = [];
  captureLog(a, logs); captureLog(b, logs);
  try {
    const made = await apiA.call("POST", "peers/link", {});
    assert.equal(made.status, 200, JSON.stringify(made.json));
    const link: string = made.json.link;
    assert.equal(parseInviteLink(link, r.clock.now()).keyId, a.core.signer.keyId(), "the link names Nora's key");
    assert.equal(parseInviteLink(link, r.clock.now()).address, a.address);
    const joined = await apiB.call("POST", "peers/join", { link });
    assert.equal(joined.status, 200, JSON.stringify(joined.json));
    assert.equal(joined.json.delivered, true);
    assert.equal(joined.json.peer.viaLink, true);
    const atA = peerAt(a, b);
    assert.equal(atA.state, "invited-in", "a link never accepts by itself");
    assert.equal(atA.viaLink, true);
    const views = (await apiA.call("GET", "peers")).json.peers;
    assert.equal(views[0].viaLink, true);
    const acc = await apiA.call("POST", "peers/accept", { peerId: atA.peerId, keyId: atA.keyId });
    assert.equal(acc.status, 200, JSON.stringify(acc.json));
    assert.equal(acc.json.delivered, true);
    assert.equal(peerAt(a, b).state, "active");
    assert.equal(peerAt(b, a).state, "active", "Sam's side: active without comparing the code (the key the link named)");
    assert.ok(peerAt(b, a).pairSeal, "sealed like any trusted pair");
    // The other side asks a question at once (the pair works both ways).
    const viewsB = (await apiB.call("GET", "peers")).json.peers;
    const secret = secretOf(link);
    await a.core.journal.flush(); await b.core.journal.flush(); await a.core.trust.flush(); await b.core.trust.flush();
    const all = everything(r, [views, viewsB, joined.json, acc.json, ...logs]);
    assert.ok(!all.includes(secret), "the secret is in no file, journal line, log line, wire answer or view");
    assert.ok(!all.includes(link.slice(20)), "nor the link");
    assert.ok(logs.length > 0 && (await journalOf(a)).some((l) => l.ev === "peer.link-created") && (await journalOf(b)).some((l) => l.ev === "peer.joined-link"));
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link: a second use, a wrong secret, an expired and a revoked link get 403 and leave no invite; a retry of the same request is not a second use", async () => {
  const r = await startPeopleRig(["a", "b", "c"]);
  const { a, b, c } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b), apiC = await localApi(r, c);
  const logs: string[] = [];
  captureLog(a, logs);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    assert.equal((await apiB.call("POST", "peers/join", { link })).json.delivered, true);
    // Sam's request again (its answer lost): the same key, the same invite, answered as before.
    const again = await b.core.client.pair(a.address, { v: 1, displayName: "B", address: b.address, key: b.core.signer.publicJwk(),
      invite: peerAt(b, a).inviteId, version: "0.0.0-test", link: secretOf(link) });
    assert.equal(again.kind, "ok");
    assert.equal(a.core.trust.list().filter((p) => p.state === "invited-in").length, 1, "one invite, not two");
    // Another Mac with the same link.
    const second = await apiC.call("POST", "peers/join", { link });
    assert.deepEqual([second.status, second.json.error], [409, "link-used"]);
    assert.equal(peerAt(c, a), undefined, "the joining side drops its invite again");
    // A wrong secret.
    const fresh: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const wrong = await apiC.call("POST", "peers/join", { link: relink(fresh, { t: secretOf(fresh).slice(0, -2) + (secretOf(fresh).endsWith("AA") ? "BB" : "AA") }) });
    assert.deepEqual([wrong.status, wrong.json.error], [409, "link-invalid"]);
    // Revoked: every open link stops.
    const revoked = await apiA.call("POST", "peers/links/revoke", {}, NOT_APP);
    assert.deepEqual([revoked.status, revoked.json.revoked], [200, 1], "lowering: any human");
    const late = await apiC.call("POST", "peers/join", { link: fresh });
    assert.deepEqual([late.status, late.json.error], [409, "link-invalid"]);
    // Expired at Nora (the joining side would refuse it itself, so the time in the link is moved on).
    const old: string = (await apiA.call("POST", "peers/link", {})).json.link;
    r.clock.advance(24 * 60 * 60 * 1000 + 1);
    const exp = await apiC.call("POST", "peers/join", { link: relink(old, { e: r.clock.now() + 60_000 }) });
    assert.deepEqual([exp.status, exp.json.error], [409, "link-expired"]);
    const local = await apiC.call("POST", "peers/join", { link: old });
    assert.deepEqual([local.status, local.json.error], [409, "link-expired"], "an expired link is refused before anything is sent");
    assert.equal(a.core.trust.list().filter((p) => p.login === c.login).length, 0, "Nora has no invite from that Mac");
    assert.equal(c.core.trust.list().length, 0);
    assert.ok(logs.some((l) => l.includes("link-refused")));
    for (const l of [link, fresh, old]) assert.ok(!logs.join("\n").includes(secretOf(l)));
  } finally { await apiA.close(); await apiB.close(); await apiC.close(); await r.close(); }
});

test("invite link: spent on disk before the answer; a spending that cannot be written answers 503 and records no invite", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    // The use is on disk at the moment the 202 leaves Nora's entrance.
    let atReply: { usedBy: string | null } | null = null;
    r.rig.serve("b", "a").mutateResponse = (status, headers, body) => {
      atReply = JSON.parse(readFileSync(join(a.dir, "links.json"), "utf8")).links[0];
      return { status, headers, body };
    };
    assert.equal((await apiB.call("POST", "peers/join", { link })).json.delivered, true);
    assert.equal(atReply!.usedBy, b.core.signer.keyId(), "links.json holds the use when the answer is sent");
    r.rig.serve("b", "a").mutateResponse = null;
    await apiB.call("POST", "peers/remove", { peerId: peerAt(b, a).peerId });
    await apiA.call("POST", "peers/remove", { peerId: peerAt(a, b).peerId });
    const link2: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const held = blockFile(a, "links.json");
    try {
      const j = await apiB.call("POST", "peers/join", { link: link2 });
      assert.equal(j.status, 200);
      assert.deepEqual([j.json.delivered, j.json.hint], [false, "unreachable"], "Nora answered 503 not-saved");
      assert.equal(peerAt(a, b), undefined, "no invite at Nora");
    } finally { held.unblock(); }
    // The link stays spent although its write failed: Sam's retry is refused, nothing is created.
    await b.core.tick();
    assert.equal(peerAt(a, b), undefined);
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link: an answer with another key than the link named keeps the pair unconfirmed and says so", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const j = await apiB.call("POST", "peers/join", { link: relink(link, { k: KeySigner.generate().keyId() }) });
    assert.equal(j.json.delivered, true);
    const atA = peerAt(a, b);
    assert.equal((await apiA.call("POST", "peers/accept", { peerId: atA.peerId, keyId: atA.keyId })).status, 200);
    assert.equal(peerAt(b, a).state, "unconfirmed", "Sam's side waits for the code comparison");
    const view = (await apiB.call("GET", "peers")).json.peers[0];
    assert.deepEqual([view.state, view.linkKeyMismatch, view.viaLink], ["unconfirmed", true, true]);
    assert.equal(peerAt(b, a).pairSeal, undefined);
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link: a Mac whose service does not know links refuses the field; joining says it needs an update and keeps no invite", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    // What an older entrance answers to a pair body with a field it does not know (parsePairBody without links).
    r.rig.serve("b", "a").mutateResponse = (_s, headers) => {
      const body = Buffer.from("{\"error\":\"bad-request\"}");
      return { status: 400, headers: { ...headers, "content-length": String(body.length) }, body };
    };
    const j = await apiB.call("POST", "peers/join", { link });
    assert.deepEqual([j.status, j.json.error], [409, "update-needed"]);
    assert.equal(peerAt(b, a), undefined, "no invite kept, nothing sent again without the link");
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

/** Pair requests a node sends from now on (the body of each). */
function spyPairs(node: { core: MultiplayerCore }): Record<string, unknown>[] {
  const sent: Record<string, unknown>[] = [];
  const client = node.core.client as unknown as { pair: (address: string, body: unknown) => Promise<unknown> };
  const orig = client.pair.bind(client);
  client.pair = (address, body) => { sent.push(body as Record<string, unknown>); return orig(address, body); };
  return sent;
}
const pairBodyOf = (node: { core: MultiplayerCore; address: string }, link?: string): Record<string, unknown> => ({ v: 1, displayName: "B",
  address: node.address, key: node.core.signer.publicJwk(), invite: randomBytes(16).toString("base64url"), version: "0.0.0-test", ...(link !== undefined ? { link } : {}) });

test("invite link: a retry that finds the link refused ends the invite at once; the secret is never sent again and the app reads why", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    // Nora's entrance answers 503: the link is spent in memory there, Sam keeps the invite to try again.
    const held = blockFile(a, "links.json");
    try {
      const j = await apiB.call("POST", "peers/join", { link });
      assert.deepEqual([j.json.delivered, j.json.hint], [false, "unreachable"]);
    } finally { held.unblock(); }
    assert.equal(peerAt(b, a)?.state, "invited-out");
    const sent = spyPairs(b);
    await b.core.tick();
    assert.equal(sent.filter((x) => x.link !== undefined).length, 1, "one more try with the link");
    assert.equal(peerAt(b, a), undefined, "the refusal of the link ends the invite");
    const view = (await apiB.call("GET", "peers")).json;
    assert.deepEqual(view.peers, []);
    assert.deepEqual(view.linkEnded.map((e: { why: string; address: string }) => [e.why, e.address]), [["link-used", a.address]]);
    assert.ok(!JSON.stringify(view).includes(secretOf(link)), "the app never reads the secret");
    for (let i = 0; i < 4; i++) { r.clock.advance(60 * 60 * 1000); await b.core.tick(); }
    assert.equal(sent.length, 1, "nothing is sent again");
    assert.ok((await journalOf(b)).some((l) => l.ev === "peer.link-ended"));
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link: a pair removed while its invite waits is never sent again", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const held = blockFile(a, "links.json");
    try { assert.equal((await apiB.call("POST", "peers/join", { link })).json.delivered, false); } finally { held.unblock(); }
    assert.equal((await apiB.call("POST", "peers/remove", { peerId: peerAt(b, a).peerId }, NOT_APP)).status, 200);
    const sent = spyPairs(b);
    for (let i = 0; i < 3; i++) { r.clock.advance(60 * 60 * 1000); await b.core.tick(); }
    assert.deepEqual(sent, []);
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link: requests with a link pay the invite budget of their login before the link is looked at", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const answers: [number, string | null][] = [];
    for (let i = 0; i < 6; i++) {
      const res = await b.core.client.pair(a.address, pairBodyOf(b, randomBytes(32).toString("base64url")));
      answers.push(res.kind === "refused" || res.kind === "error" ? [res.status, res.kind === "refused" ? res.error : (res.json as { error?: string })?.error ?? null] : [0, res.kind]);
    }
    assert.deepEqual(answers, [...Array(5).fill([403, "link-invalid"]), [429, "rate-limited"]], "guessing costs the same as inviting");
    const real = await b.core.client.pair(a.address, pairBodyOf(b, secretOf(link)));
    assert.deepEqual(real.kind === "refused" ? [real.status, real.error] : [real.kind], [429, "rate-limited"], "the real link too, within the hour");
    assert.equal(a.core.trust.openLinks().length, 1, "a request refused for its budget does not spend the link");
    assert.equal(peerAt(a, b), undefined);
  } finally { await apiA.close(); await r.close(); }
});

test("invite link: switching Multiplayer off stops every open link, also after switching on again", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    const frame = (n: number, enabled: boolean) => a.core.acceptFrame({ t: "multiplayer.state", v: 1, n, enabled, selfAddress: a.address, displayName: "A", selfLogin: a.login });
    assert.equal(await frame(2, false), true);
    assert.deepEqual(a.core.trust.openLinks(), []);
    assert.equal(JSON.parse(readFileSync(join(a.dir, "links.json"), "utf8")).links.length, 0, "on disk too");
    assert.equal(await frame(3, true), true);
    const j = await apiB.call("POST", "peers/join", { link });
    assert.deepEqual([j.status, j.json.error], [409, "link-invalid"]);
    assert.equal(peerAt(a, b), undefined);
    assert.equal(peerAt(b, a), undefined);
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link: a Mac that takes no new invites ends the join without trying again and keeps the link; one that refuses the request is not 'needs an update'", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    assert.equal((await apiA.call("POST", "settings", { acceptRequests: false })).status, 200);
    const off = await apiB.call("POST", "peers/join", { link });
    assert.deepEqual([off.status, off.json.error], [409, "not-accepting"]);
    assert.equal(peerAt(b, a), undefined, "no invite left to send again");
    assert.equal(a.core.trust.openLinks().length, 1, "the link was not spent");
    assert.equal((await apiA.call("POST", "settings", { acceptRequests: true })).status, 200);
    // The entrance of a version that knows links, refusing a request with a link it could not read.
    const bad = await b.core.client.pair(a.address, { ...pairBodyOf(b, secretOf(link)), displayName: "" });
    assert.deepEqual(bad.kind === "refused" ? [bad.status, bad.error] : [bad.kind], [400, "link-bad-request"]);
    const plain = await b.core.client.pair(a.address, { ...pairBodyOf(b), displayName: "" });
    assert.deepEqual(plain.kind === "refused" ? [plain.status, plain.error] : [plain.kind], [400, "bad-request"], "without a link the answer is as before");
    const accept = await b.core.client.pairAccept(a.address, a.core.signer.publicJwk(), { ...pairBodyOf(b), link: secretOf(link) });
    assert.deepEqual(accept.kind === "refused" ? [accept.status, accept.error] : [accept.kind], [400, "bad-request"], "an answer to an invite carries no link");
    r.rig.serve("b", "a").mutateResponse = (_s, headers) => {
      const body = Buffer.from("{\"error\":\"link-bad-request\"}");
      return { status: 400, headers: { ...headers, "content-length": String(body.length) }, body };
    };
    const j = await apiB.call("POST", "peers/join", { link });
    assert.deepEqual([j.status, j.json.error], [409, "bad-request"]);
    assert.equal(peerAt(b, a), undefined);
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

test("invite link routes: only the app process with a human approval makes a link or joins; agents and unknown callers get 403", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  try {
    for (const who of [NOT_APP, AGENT, UNKNOWN]) {
      const res = await apiA.call("POST", "peers/link", {}, who);
      assert.equal(res.status, 403, `${who.kind} peers/link`);
      if (who === NOT_APP) assert.equal(res.json.error, "app-only");
    }
    assert.deepEqual(a.core.trust.openLinks(), [], "no link made");
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    for (const who of [NOT_APP, AGENT, UNKNOWN]) {
      const res = await apiB.call("POST", "peers/join", { link }, who);
      assert.equal(res.status, 403, `${who.kind} peers/join`);
    }
    for (const who of [AGENT, UNKNOWN]) assert.equal((await apiA.call("POST", "peers/links/revoke", {}, who)).status, 403);
    assert.equal(b.core.trust.list().length, 0, "nothing joined");
    assert.equal(a.core.trust.openLinks().length, 1, "the link is still open");
    assert.deepEqual([(await apiB.call("POST", "peers/join", { link: "modularos://join#v1.xyz" })).json.error], ["bad-link"]);
    assert.equal((await apiB.call("POST", "peers/join", { link, extra: 1 })).status, 400);
    assert.equal((await apiA.call("POST", "peers/join", { link })).json.error, "own-link");
    assert.ok((await journalOf(a)).some((l) => l.ev === "local.refused" && l.route === "POST peers/link" && l.verdict === "app-only"));
  } finally { await apiA.close(); await apiB.close(); await r.close(); }
});

// ── protocol number (etap 1): unsigned headers, the readable refusal, the expected key on disk ──

test("protocol headers: every answer says this build's protocol; a request with or without them verifies the same (they are not signed)", async () => {
  const rig = await paired();
  try {
    const plain = await signedFromA(rig, "GET", "/a2a/v1/tasks", "");
    assert.equal(plain.status, 200, "a request as protocol 1 sends it (no header) still verifies");
    assert.deepEqual([plain.headers["modularos-protocol"], plain.headers["modularos-protocol-min"]], [String(MP_PROTOCOL), String(MP_PROTOCOL_MIN)]);
    const withHeader = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { headers: { "modularos-protocol": "2", "modularos-protocol-min": "1" } });
    assert.equal(withHeader.status, 200);
    // Refusals before any verification carry them too.
    const nt = await raw(rig.nodes.b.port, "GET", "/a2a/v1/tasks", { host: HOST });
    assert.equal(nt.headers["modularos-protocol"], String(MP_PROTOCOL));
    // The client's signature base: exactly the components of protocol 1; the headers ride beside it.
    const client = new PeerClient({ signer: rig.nodes.a.core.signer, now: rig.clock.now });
    const p = await client.prepare("https://b.example.ts.net:8443", "GET", "/a2a/v1/tasks", "", undefined);
    assert.equal(p.headers["modularos-protocol"], String(MP_PROTOCOL));
    const input = String(p.headers["signature-input"]);
    assert.ok(input.startsWith(`mo=(${REQUEST_COMPONENTS.map((c) => `"${c}"`).join(" ")});`), input);
    assert.ok(!input.includes("modularos-protocol"));
    // A prepared request verifies at an entrance that ignores the headers (as an older one does).
    const parsed = parseSignatureHeaders(p.headers["signature-input"], p.headers["signature"]);
    const v = verifyRequest(parsed, { method: "GET", authority: HOST, path: "/a2a/v1/tasks", query: "?", body: Buffer.alloc(0), a2aVersion: A2A_VERSION,
      extensions: EXTENSIONS_HEADER_VALUE }, { contentDigest: p.headers["content-digest"] }, rig.nodes.a.core.signer.publicJwk(), rig.clock.now());
    assert.equal(v.ok, true);
  } finally { await rig.close(); }
});

test("readable refusal: an unknown key without the header gets the empty 403 of protocol 1; with protocol 2 a 403 not-paired signed by this Mac", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const nonce = "r".repeat(22);
    const old = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { nonce });
    assert.deepEqual([old.status, old.body, old.headers["signature"], old.headers["signature-input"]], [403, "", undefined, undefined], "byte for byte the refusal of protocol 1");
    const nonce2 = "s".repeat(22);
    const now = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { nonce: nonce2, headers: { "modularos-protocol": "2" } });
    assert.equal(now.status, 403);
    assert.deepEqual(JSON.parse(now.body), { error: "not-paired" });
    assert.equal(verifyResponse({ signatureInput: now.headers["signature-input"], signature: now.headers["signature"], contentDigest: now.headers["content-digest"] },
      403, Buffer.from(now.body), rig.nodes.b.core.signer.publicJwk(), nonce2, rig.clock.now()), true, "signed by B, bound to the request's nonce");
    // A higher number is read the same way; nothing is recorded for an unknown key.
    const later = await signedFromA(rig, "GET", "/a2a/v1/tasks", "", { headers: { "modularos-protocol": "7" } });
    assert.deepEqual(JSON.parse(later.body), { error: "not-paired" });
    assert.equal(rig.nodes.b.core.trust.list().length, 0);
    // The valve stays in front: an unsigned request gets 401 whatever it says.
    const uns = await raw(rig.nodes.b.port, "GET", "/a2a/v1/tasks", { host: HOST, "tailscale-user-login": "a@example.test", "modularos-protocol": "2" });
    assert.deepEqual([uns.status, uns.body], [401, ""]);
  } finally { await rig.close(); }
});

test("protocol of a pair: learned from verified requests and answers on both sides; GET peers shows it and who needs an update", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const apiN = await localApi(r, r.n.n);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    // Pairing alone tells both sides (the pair requests carry the header, the accept's answer too).
    assert.deepEqual([peerAt(n, s).peerProtocol, peerAt(s, n).peerProtocol], [MP_PROTOCOL, MP_PROTOCOL]);
    const view = (await apiN.call("GET", "peers")).json.peers[0];
    assert.deepEqual([view.protocol, view.needsUpdate], [MP_PROTOCOL, null]);
    const st = (await apiN.call("GET", "status")).json;
    assert.deepEqual([st.protocol, st.protocolMin], [MP_PROTOCOL, MP_PROTOCOL_MIN]);
    // Sam's Mac answers as protocol 1 from now on (an older build): the next verified answer says so.
    r.rig.serve("n", "s").mutateResponse = (status, headers, body) => {
      const h = { ...headers };
      delete h["modularos-protocol"]; delete h["modularos-protocol-min"];
      return { status, headers: h, body };
    };
    const q = await n.core.createOutbound({ peerId: peerAt(n, s).peerId, kind: "ask-person", quote: "Lunch?", attachment: null, returnTo: null });
    await delivered(n, q.id);
    assert.equal(peerAt(n, s).peerProtocol, 1);
    assert.equal((await apiN.call("GET", "peers")).json.peers[0].needsUpdate, null, "protocol 1 is still spoken here");
  } finally { await apiN.close(); await r.close(); }
});

test("update needed: a Mac older than 1.1.0-beta.2 (no protocol said) gets only the request to update; the rest waits as update-needed and goes once it answers", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const apiN = await localApi(r, r.n.n), apiS = await localApi(r, r.n.s);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const ps = n.core.trust.byId(peerAt(n, s).peerId)!;
    // What a pair made with 1.1.0-beta.1 looks like here: its version from pairing, no protocol ever said.
    ps.peerVersion = "1.1.0-beta.1";
    delete ps.peerProtocol;
    delete ps.peerProtocolMin;
    assert.equal((await apiN.call("GET", "peers")).json.peers[0].needsUpdate, "they");
    // Asking it for its protocol finds nobody for now.
    const realList = n.core.client.list.bind(n.core.client);
    let asked = 0;
    n.core.client.list = async () => { asked++; return { kind: "network", why: "unreachable" }; };
    const q1 = await n.core.createOutbound({ peerId: ps.peerId, kind: "ask-person", quote: "Lunch?", attachment: null, returnTo: null });
    await n.core.tick();
    const h1 = n.core.store.getOutbound(q1.id)!;
    // Held for the update guessed from the version; the last try says what it found (asleep), since it may have updated.
    assert.deepEqual([h1.state, h1.heldReason, h1.lastTry?.why], ["held", "update-needed", "offline"]);
    assert.equal(asked, 1);
    assert.equal(s.core.store.listInbound().length, 0, "nothing left for it");
    // The request to update goes. Its marker is left out: nothing said this Mac reads protocol 2.
    const pv = await apiN.call("POST", "outbox/preview", { to: ps.peerId, kind: "ask-person", quote: "Please update modularOS.", note: "update" });
    assert.equal(pv.status, 200, JSON.stringify(pv.json));
    const sent = await apiN.call("POST", "outbox/send", { previewToken: pv.json.preview.previewToken });
    assert.equal(sent.status, 200, JSON.stringify(sent.json));
    const upd = n.core.store.listOutbound().find((t) => t.quote === "Please update modularOS.")!;
    assert.equal(upd.note, "update");
    await delivered(n, upd.id);
    assert.equal(n.core.store.getOutbound(upd.id)!.state, "delivered");
    const first = s.core.store.listInbound().find((t) => t.quote === "Please update modularOS.")!;
    assert.equal(first.note, undefined, "no marker before the pair said protocol 2");
    // Its answer said protocol 2 (Sam updated meanwhile): the next request to update carries the marker.
    assert.equal(ps.peerProtocol, MP_PROTOCOL);
    const again = await n.core.createOutbound({ peerId: ps.peerId, kind: "ask-person", quote: "Update, please.", attachment: null, returnTo: null, note: "update" });
    await delivered(n, again.id);
    const marked = s.core.store.listInbound().find((t) => t.quote === "Update, please.")!;
    assert.equal(marked.note, "update");
    assert.equal((await apiS.call("GET", `inbox/${marked.id}`)).json.card.note, "update");
    assert.equal((await apiS.call("GET", "inbox")).json.inbox.find((x: { id: string }) => x.id === marked.id).note, "update");
    const thread = (await apiS.call("GET", `thread/${peerAt(s, n).peerId}`)).json.items as { quote: string; note?: string }[];
    assert.equal(thread.find((x) => x.quote === "Update, please.")!.note, "update");
    assert.equal(thread.find((x) => x.quote === "Please update modularOS.")!.note, undefined);
    // The held question goes at its next try; nothing changed about trust on either side.
    r.clock.advance(HELD_RETRY_MS);
    await n.core.tick();
    assert.equal(n.core.store.getOutbound(q1.id)!.state, "delivered");
    assert.deepEqual([peerAt(n, s).state, peerAt(s, n).state], ["active", "active"]);
    // A Mac updated since pairing (2.6.1, protocol 1) that never said so: one content-free read tells, the request goes.
    n.core.client.list = realList;
    ps.peerVersion = "1.1.0-beta.1";
    delete ps.peerProtocol;
    r.rig.serve("n", "s").mutateResponse = (status, headers, body) => {
      const h = { ...headers };
      delete h["modularos-protocol"]; delete h["modularos-protocol-min"];
      return { status, headers: h, body };
    };
    const q2 = await n.core.createOutbound({ peerId: ps.peerId, kind: "ask-person", quote: "Dinner?", attachment: null, returnTo: null });
    await delivered(n, q2.id);
    assert.equal(n.core.store.getOutbound(q2.id)!.state, "delivered");
    assert.equal(ps.peerProtocol, 1);
    // A request to update to a protocol-1 Mac never carries the marker (its strict reader would refuse the request).
    const q3 = await n.core.createOutbound({ peerId: ps.peerId, kind: "ask-person", quote: "Update?", attachment: null, returnTo: null, note: "update" });
    await delivered(n, q3.id);
    assert.equal(s.core.store.listInbound().find((t) => t.quote === "Update?")!.note, undefined);
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("update needed the other way: a Mac whose lowest protocol is above this one holds everything, the request to update too", async () => {
  const r = await startPeopleRig(["n", "s"]);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const ps = n.core.trust.byId(peerAt(n, s).peerId)!;
    n.core.trust.noteProtocol(ps.peerId, MP_PROTOCOL + 1, MP_PROTOCOL + 1);
    assert.equal((n.core.peerView(ps) as { needsUpdate: string | null }).needsUpdate, "you");
    const q = await n.core.createOutbound({ peerId: ps.peerId, kind: "ask-person", quote: "Hi", attachment: null, returnTo: null, note: "update" });
    await n.core.tick();
    assert.deepEqual([n.core.store.getOutbound(q.id)!.state, n.core.store.getOutbound(q.id)!.heldReason], ["held", "update-needed"]);
    assert.equal(s.core.store.listInbound().length, 0);
  } finally { await r.close(); }
});

test("note: the local preview takes only `update` and only on a question to the person", async () => {
  const r = await startPeopleRig(["n", "s"], { agentRequests: true });
  const apiN = await localApi(r, r.n.n);
  try {
    const { n, s } = r.n;
    await pairNodes(r, n, s);
    const to = peerAt(n, s).peerId;
    for (const body of [{ to, kind: "ask-person", quote: "x", note: "later" }, { to, kind: "ask-agent", quote: "x", note: "update" }, { to, kind: "ask-person", quote: "x", note: 1 }]) {
      const res = await apiN.call("POST", "outbox/preview", body);
      assert.equal(res.status, 400, JSON.stringify(body));
    }
  } finally { await apiN.close(); await r.close(); }
});

test("invite link: the joining Mac restarts before the other one allows; the key the link named is still expected, the pair becomes active", async () => {
  const r = await startPeopleRig(["a", "b"]);
  const { a, b } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  let back: MultiplayerCore | null = null;
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    assert.equal((await apiB.call("POST", "peers/join", { link })).json.delivered, true);
    const out = peerAt(b, a);
    assert.equal(out.expectKeyId, a.core.signer.keyId(), "on disk with the record");
    assert.ok(out.expectSeal);
    b.flow.stop();
    await b.core.close();
    back = await restartCore(r, b);
    (b as { core: MultiplayerCore }).core = back;
    assert.equal(back.trust.expectedKey(out.peerId), a.core.signer.keyId(), "read back under the installation key's seal");
    const atA = peerAt(a, b);
    const acc = await apiA.call("POST", "peers/accept", { peerId: atA.peerId, keyId: atA.keyId });
    assert.equal(acc.json.delivered, true, JSON.stringify(acc.json));
    const done = back.trust.byId(out.peerId)!;
    assert.equal(done.state, "active", "not unconfirmed after the restart");
    assert.equal(done.expectKeyId, undefined);
    assert.equal(back.trust.expectedKey(out.peerId), null);
  } finally { await apiA.close(); await apiB.close(); await back?.close(); await r.close(); }
});

test("invite link: an expected key edited in peers.json before a restart is dropped; the pair waits for the code comparison", async () => {
  const r = await startPeopleRig(["a", "b", "c"]);
  const { a, b, c } = r.n;
  const apiA = await localApi(r, a), apiB = await localApi(r, b);
  let back: MultiplayerCore | null = null;
  try {
    const link: string = (await apiA.call("POST", "peers/link", {})).json.link;
    assert.equal((await apiB.call("POST", "peers/join", { link })).json.delivered, true);
    const out = peerAt(b, a);
    b.flow.stop();
    await b.core.close();
    const file = join(b.dir, "peers.json");
    const data = JSON.parse(readFileSync(file, "utf8")) as { peers: Record<string, unknown>[] };
    for (const p of data.peers) if (p.peerId === out.peerId) p.expectKeyId = c.core.signer.keyId();
    await writeJsonAtomic(file, data);
    back = await restartCore(r, b);
    (b as { core: MultiplayerCore }).core = back;
    assert.equal(back.trust.expectedKey(out.peerId), null);
    const atA = peerAt(a, b);
    assert.equal((await apiA.call("POST", "peers/accept", { peerId: atA.peerId, keyId: atA.keyId })).json.delivered, true);
    assert.equal(back.trust.byId(out.peerId)!.state, "unconfirmed");
    assert.equal((back.peerView(back.trust.byId(out.peerId)!) as { state: string }).state, "unconfirmed");
  } finally { await apiA.close(); await apiB.close(); await back?.close(); await r.close(); }
});

// ── Etap 1: pair lifecycle at the entrance ──

test("pair/bye: an unknown key gets the refusal of any unknown key; the pinned key in any state marks the pair gone and closes its open requests; a bad body is a signed 400; a replay is 401", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const bye = JSON.stringify({ v: 1 });
    const unknown = await signedFromA(rig, "POST", PAIR_BYE_PATH, bye);
    assert.deepEqual([unknown.status, unknown.body, unknown.headers["signature"]], [403, "", undefined], "an unknown key: the empty 403 of protocol 1");
    const unknown2 = await signedFromA(rig, "POST", PAIR_BYE_PATH, bye, { headers: { "modularos-protocol": "2" } });
    assert.deepEqual([unknown2.status, JSON.parse(unknown2.body)], [403, { error: "not-paired" }]);
    await pairNodes(rig, rig.nodes.a, rig.nodes.b);
    const b = rig.nodes.b;
    const atB = () => b.core.trust.byLogin(rig.nodes.a.login)!;
    // An open request of A waits at B.
    assert.equal((await signedFromA(rig, "POST", "/a2a/v1/message:send", msg())).status, 200);
    assert.equal(b.core.store.listInbound()[0].state, "received");
    for (const body of ["{}", JSON.stringify({ v: 2 }), JSON.stringify({ v: 1, x: 1 }), "nope"]) {
      const bad = await signedFromA(rig, "POST", PAIR_BYE_PATH, body);
      assert.deepEqual([bad.status, JSON.parse(bad.body)], [400, { error: "bad-request" }], body);
    }
    assert.equal(atB().gone, undefined);
    // While a new key waits for B's person (any state counts), the pinned key says goodbye.
    b.core.trust.markKeyChanged(atB().peerId, KeySigner.generate().publicJwk());
    const nonce = "y".repeat(22);
    const ok = await signedFromA(rig, "POST", PAIR_BYE_PATH, bye, { nonce });
    assert.equal(ok.status, 200);
    assert.deepEqual(JSON.parse(ok.body), { state: "gone" });
    assert.equal(verifyResponse({ signatureInput: ok.headers["signature-input"], signature: ok.headers["signature"], contentDigest: ok.headers["content-digest"] },
      200, Buffer.from(ok.body), b.core.signer.publicJwk(), nonce, rig.clock.now()), true, "signed by B and bound to the nonce");
    assert.equal(atB().gone?.by, "peer");
    assert.equal(atB().state, "key-changed", "a lowering only: nothing else changes");
    assert.deepEqual([b.core.store.listInbound()[0].state, b.core.store.listInbound()[0].reason], ["declined", "pair-removed"]);
    const again = await signedFromA(rig, "POST", PAIR_BYE_PATH, bye, { nonce });
    assert.equal(again.status, 401, "the nonce was remembered");
    assert.ok((await journalOf(b as never)).some((l) => l.ev === "peer.bye-received"));
  } finally { await rig.close(); }
});

test("pair with the repair header: refused `removed` (signed) only for a key a person here removed; without the header the same request is an ordinary invite card", async () => {
  const rig = await startRig(["a", "b"]);
  try {
    const { a, b } = rig.nodes;
    await pairNodes(rig, a, b);
    const atB = b.core.trust.byLogin(a.login)!;
    await b.core.removePair(mintHumanApproval(HUMAN, "remove", atB.peerId, rig.clock.now())!, atB.peerId);
    await b.core.byes;
    const body = { v: 1, displayName: "A", address: a.address, key: a.core.signer.publicJwk(), invite: "R".repeat(22), version: "0.0.0-test" };
    const r = await a.core.client.pair(b.address, body, { key: b.core.signer.publicJwk(), repair: true });
    assert.deepEqual([r.kind, r.status, r.kind === "error" ? r.json : null], ["error", 403, { error: "removed" }], "signed by B");
    assert.equal(b.core.trust.byLogin(a.login), null, "no card for an automatic repair");
    const manual = await a.core.client.pair(b.address, { ...body, invite: "S".repeat(22) }, { key: b.core.signer.publicJwk() });
    assert.deepEqual([manual.kind, manual.status], ["ok", 202]);
    assert.equal(b.core.trust.byLogin(a.login)!.state, "invited-in", "a person's request shows the card");
    // A key nobody removed here with the header: an ordinary invite too.
    const c = KeySigner.generate();
    const other = new PeerClient({ signer: c, now: rig.clock.now, connect: () => ({ protocol: "http:", host: "127.0.0.1", port: rig.serve("a", "b").port }) });
    rig.serve("a", "b").login = "c@example.test";
    const fresh = await other.pair(b.address, { ...body, address: "https://c.example.ts.net:8443", key: c.publicJwk(), invite: "T".repeat(22) }, { repair: true });
    assert.deepEqual([fresh.kind, fresh.status], ["ok", 202]);
  } finally { await rig.close(); }
});
