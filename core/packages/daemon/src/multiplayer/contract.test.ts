/** Multiplayer: the shape of local route answers the app reads (status, peers, own, own/{id}/agents, own/preview,
 *  the outbound view in `outbox` and `outbox/{id}`, `outbox/{id}/live`). The patterns live in `testing/contract/*.json`
 *  and are the only source: the app's tests read these same files, there is no copy elsewhere.
 *
 *  Pattern file: `route` (documentation), `sample` (a decodable example answer with every key; nullable values carry a
 *  non-null example), `nullable` and `optional` (paths, `a.b` for keys, `a[]` for array elements). A route answer
 *  matches when every object has exactly the sample's keys (an optional key may be missing), every value has the
 *  sample's JSON type (a nullable one may also be null) and every array element matches the first sample element.
 *  So a route that adds, drops, renames or retypes a field fails here until its pattern changes with it.
 *
 *  A pattern says what an answer looks like, not what it means: `own-preview.json` carries every key at once. The
 *  meaning lives in `testing/contract/states.json`: answers produced here by the real routes (allowed, masked, blocked,
 *  role dropped, no address, expired preview), each with the actions a client may offer for it (`send`, `reconfirm`
 *  or none), and the rule that derives them. */
import test from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { createServer, request, type Server } from "node:http";
import type { PeerInfo } from "../core/peer-guard";
import { PREVIEW_TTL_MS } from "./constants";
import { LocalRoutes } from "./local-routes";
import { listenLocal } from "./testing/harness";
import { HUMAN, delivered, pairNodes, pump, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { mintHumanApproval } from "./trust-store";
import { localApi, peerAt as peerOf, restartCore, startPeopleRig } from "./testing/people";
import { writeFileSync } from "node:fs";

export interface Pattern { route: string; sample: unknown; nullable: string[]; optional: string[] }

const PATTERN_NAMES = ["status", "peers", "own", "own-agents", "own-preview", "outbox", "outbox-task", "outbox-live",
  "inbox", "inbox-card", "inbox-agents", "outbox-preview", "inbox-answer", "reconfirm", "thread"] as const;

function contractDir(): string {
  const root = process.env.MC_DAEMON_ROOT;
  assert.ok(root, "MC_DAEMON_ROOT missing (run through npm run test:daemon)");
  return join(root, "src/multiplayer/testing/contract");
}

function loadPattern(name: string): Pattern {
  const p = JSON.parse(readFileSync(join(contractDir(), `${name}.json`), "utf8")) as Pattern;
  assert.deepEqual(Object.keys(p).sort(), ["nullable", "optional", "route", "sample"], `${name}: pattern keys`);
  return p;
}

const kindOf = (v: unknown): string => (v === null ? "null" : Array.isArray(v) ? "array" : typeof v);

/** Differences between a value and a pattern (empty = matches). */
export function shapeErrors(actual: unknown, p: Pattern): string[] {
  const errs: string[] = [];
  const nullable = new Set(p.nullable), optional = new Set(p.optional);
  const walk = (a: unknown, s: unknown, path: string): void => {
    const where = path || "(root)";
    if (a === null && nullable.has(path)) return;
    const ka = kindOf(a), ks = kindOf(s);
    if (ka !== ks) { errs.push(`${where}: ${ka} instead of ${ks}`); return; }
    if (ks === "array") {
      const sa = s as unknown[];
      if (sa.length === 0) { errs.push(`${where}: empty sample array`); return; }
      (a as unknown[]).forEach((x) => walk(x, sa[0], `${path}[]`));
      return;
    }
    if (ks !== "object") return;
    const ao = a as Record<string, unknown>, so = s as Record<string, unknown>;
    const sub = (k: string) => (path ? `${path}.${k}` : k);
    for (const k of Object.keys(ao)) if (!(k in so)) errs.push(`${sub(k)}: key not in the pattern`);
    for (const k of Object.keys(so)) {
      if (!(k in ao)) { if (!optional.has(sub(k))) errs.push(`${sub(k)}: key missing`); continue; }
      walk(ao[k], so[k], sub(k));
    }
  };
  walk(actual, p.sample, "");
  return errs;
}

/** Every path a sample defines (to check that `nullable` and `optional` name real keys). */
function samplePaths(s: unknown, path = "", out: Set<string> = new Set()): Set<string> {
  if (Array.isArray(s)) { if (s.length) { out.add(`${path}[]`); samplePaths(s[0], `${path}[]`, out); } }
  else if (s && typeof s === "object") for (const [k, v] of Object.entries(s)) { const sub = path ? `${path}.${k}` : k; out.add(sub); samplePaths(v, sub, out); }
  return out;
}

const assertShape = (actual: unknown, name: string): void => {
  const errs = shapeErrors(actual, loadPattern(name));
  assert.deepEqual(errs, [], `${name}: the route answer differs from testing/contract/${name}.json`);
};

test("contract patterns: the directory holds exactly the known patterns, each sample matches itself and names only real paths", () => {
  const files = readdirSync(contractDir()).filter((f) => f.endsWith(".json")).map((f) => f.slice(0, -5)).sort();
  assert.deepEqual(files, [...PATTERN_NAMES, "states"].sort());
  for (const name of PATTERN_NAMES) {
    const p = loadPattern(name);
    assert.equal(typeof p.route, "string");
    assert.deepEqual(shapeErrors(p.sample, p), [], `${name}: sample matches itself`);
    const paths = samplePaths(p.sample);
    for (const x of [...p.nullable, ...p.optional]) assert.ok(paths.has(x), `${name}: ${x} is not a path of the sample`);
    assert.equal(JSON.stringify(p.sample).includes("null"), false, `${name}: the sample carries no null (nullable values get an example)`);
  }
});

test("contract matcher: an added, dropped or retyped field fails; null only where nullable; optional may be missing", () => {
  const p: Pattern = { route: "x", sample: { a: "s", b: { c: 1 }, d: [{ e: true }], f: "o" }, nullable: ["b.c"], optional: ["f"] };
  assert.deepEqual(shapeErrors({ a: "x", b: { c: null }, d: [] }, p), []);
  assert.deepEqual(shapeErrors({ a: "x", b: { c: 2 }, d: [{ e: false }], f: "y" }, p), []);
  assert.deepEqual(shapeErrors({ a: "x", b: { c: 2 }, d: [], z: 1 }, p), ["z: key not in the pattern"]);
  assert.deepEqual(shapeErrors({ b: { c: 2 }, d: [] }, p), ["a: key missing"]);
  assert.deepEqual(shapeErrors({ a: 1, b: { c: 2 }, d: [] }, p), ["a: number instead of string"]);
  assert.deepEqual(shapeErrors({ a: null, b: { c: 2 }, d: [] }, p), ["a: null instead of string"]);
  assert.deepEqual(shapeErrors({ a: "x", b: { c: 2 }, d: [{ e: "no" }] }, p), ["d[].e: string instead of boolean"]);
});

// ── the real routes: a controls d (two Macs of one login, role own on d for a, switch on) ──

const LOGINS = { d: "a@example.test" };
const SID_D = "dddddddd-4444-4444-8444-444444444444";
const SECRET = ["ghp_", "Q1w2E3r4T5y6U7i8O9p0", "A1s2D3f4G5h6J7k8L9z0"].join("");

const peerAt = (on: FlowNode, of: FlowNode) => on.core.trust.list().find((p) => p.address === of.address)!;

interface Api { call(method: string, path: string, body?: unknown): Promise<{ status: number; json: any }>; close(): Promise<void> }

async function routesOf(r: FlowRig, node: FlowNode): Promise<Api> {
  const routes = new LocalRoutes(node.core, r.clock.now);
  node.flow.install(routes);
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), async () => ({ ...HUMAN } as PeerInfo)); });
  const port = await listenLocal(srv);
  const call = (method: string, path: string, body?: unknown) => new Promise<{ status: number; json: any }>((resolve, reject) => {
    const b = body === undefined ? "" : JSON.stringify(body);
    const req = request({ host: "127.0.0.1", port, method, path: `/api/multiplayer/${path}`, agent: false,
      headers: { "content-length": String(Buffer.byteLength(b)), ...(method === "POST" ? { "x-mc-dock": "1", "content-type": "application/json" } : {}) } }, (res) => {
      const c: Buffer[] = [];
      res.on("data", (d: Buffer) => c.push(d));
      res.on("end", () => { let json: any = null; try { json = JSON.parse(Buffer.concat(c).toString("utf8")); } catch { /* none */ } resolve({ status: res.statusCode ?? 0, json }); });
    });
    req.on("error", reject);
    req.end(b);
  });
  return { call, close: () => new Promise((res) => { srv.closeAllConnections?.(); srv.close(() => res()); }) };
}

async function until<T>(fn: () => T | null | undefined | false | Promise<T | null | undefined | false>, label: string, ms = 4000): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v;
    if (Date.now() > end) assert.fail(`timeout: ${label}`);
    await new Promise((res) => setTimeout(res, 10));
  }
}

const get200 = async (api: Api, method: string, path: string, body?: unknown) => {
  const res = await api.call(method, path, body);
  assert.equal(res.status, 200, `${method} ${path}: ${JSON.stringify(res.json)}`);
  return res.json;
};

test("contract: local route answers have the shape of testing/contract/*.json", async () => {
  const r = await startFlowRig(["a", "d"], undefined, { logins: LOGINS });
  const api = await routesOf(r, r.n.a);
  try {
    const { a, d } = r.n;
    // Before any pair: empty lists still match.
    assertShape(await get200(api, "GET", "status"), "status");
    assertShape(await get200(api, "GET", "peers"), "peers");
    assertShape(await get200(api, "GET", "own"), "own");
    await pairNodes(r, a, d);
    const pa = peerAt(d, a), pd = peerAt(a, d);
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
    d.core.store.setConfig({ ownControl: true });
    d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });

    const status = await get200(api, "GET", "status");
    assert.equal(status.counts.peers, 1);
    assertShape(status, "status");
    const peers = await get200(api, "GET", "peers");
    assert.equal(peers.peers.length, 1);
    assertShape(peers, "peers");
    const own = await get200(api, "GET", "own");
    assert.equal(own.macs.length, 1);
    assertShape(own, "own");
    const agents = await get200(api, "GET", `own/${pd.peerId}/agents`);
    assert.ok(agents.agents.length >= 1, "the session on d is listed");
    assertShape(agents, "own-agents");

    const blocked = await get200(api, "POST", "own/preview", { to: pd.peerId, sid: SID_D, text: `use ${SECRET}` });
    assert.equal(blocked.preview.blocked, "strong-secret");
    assertShape(blocked, "own-preview");
    const pv = await get200(api, "POST", "own/preview", { to: pd.peerId, sid: SID_D, text: "Run the unit tests and tell me the count." });
    assert.equal(typeof pv.preview.previewToken, "string");
    assertShape(pv, "own-preview");

    const sent = await get200(api, "POST", "own/send", { previewToken: pv.preview.previewToken });
    const id = sent.task.id as string;
    assertShape({ ok: true, outbox: [sent.task] }, "outbox");
    await delivered(a, id);
    await settle(a, d);
    d.host.tool(SID_D, "Read", { file_path: "/Users/nobody/work/northwind-api/src/server.ts" }, { text: "ok" });
    r.clock.advance(1000);
    await d.flow.liveTick();
    const live = await until(async () => { const v = await get200(api, "GET", `outbox/${id}/live?after=0`); return v.events.length >= 2 ? v : null; }, "live events at a");
    assertShape(live, "outbox-live");
    assertShape(await get200(api, "GET", "outbox"), "outbox");
    assertShape(await get200(api, "GET", `outbox/${id}`), "outbox-task");

    d.host.reply(SID_D, "412 tests passed.");
    d.host.stop(SID_D);
    await settle(d);
    for (let i = 0; i < 5 && a.core.store.getOutbound(id)!.state !== "answered"; i++) { r.clock.advance(15_000); await a.core.tick(); }
    const done = await get200(api, "GET", `outbox/${id}`);
    assert.equal(done.task.state, "answered");
    assert.equal(done.task.answer.text, "412 tests passed.");
    assertShape(done, "outbox-task");
    const list = await get200(api, "GET", "outbox");
    assert.equal(typeof list.outbox[0].answerHead, "string");
    assertShape(list, "outbox");
    assertShape(await get200(api, "GET", `outbox/${id}/live?after=0`), "outbox-live");
  } finally { await api.close(); await r.close(); }
});

// ── states with a meaning: what a client may do with an answer (testing/contract/states.json) ──

interface StateCase { name: string; route: string; status: number; answer: unknown; actions: string[] }
interface StatesFile { about: string; rule: string; states: StateCase[] }

const STATE_NAMES = ["preview-allowed", "preview-masked", "preview-blocked", "role-revoked", "no-address", "preview-expired", "reconfirm-required"] as const;

function loadStates(): StatesFile {
  const f = JSON.parse(readFileSync(join(contractDir(), "states.json"), "utf8")) as StatesFile;
  assert.deepEqual(Object.keys(f).sort(), ["about", "rule", "states"], "states.json: keys");
  return f;
}

/** The client rule written in `states.json` → `rule`. */
export function actionsOf(status: number, body: any): string[] {
  const p = status === 200 ? body?.preview : null;
  if (!p || typeof p.previewToken !== "string" || p.blocked !== undefined) return [];
  return p.masked?.hits > 0 ? ["reconfirm"] : ["send"];
}

/** Values that change per run become the placeholders the file uses. */
const normalize = (v: unknown, peer: string): unknown => JSON.parse(JSON.stringify(v)
  .replace(/mpw_[0-9a-f]{36}/g, "<previewToken>").split(JSON.stringify(peer).slice(1, -1)).join("<peer>"));

test("contract states: real routes give the answers of states.json, and the client rule gives their actions", async () => {
  const file = loadStates();
  assert.deepEqual(file.states.map((s) => s.name), [...STATE_NAMES]);
  const want = new Map(file.states.map((s) => [s.name, s]));
  const r = await startFlowRig(["a", "d", "c"], undefined, { logins: { d: LOGINS.d, c: LOGINS.d } });
  const api = await routesOf(r, r.n.a);
  const apiC = await routesOf(r, r.n.c);
  try {
    const { a, d, c } = r.n;
    await pairNodes(r, a, d);
    const pa = peerAt(d, a), pd = peerAt(a, d);
    await d.core.trust.grantOwn(mintHumanApproval(HUMAN, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!, d.core.selfLogin);
    d.core.store.setConfig({ ownControl: true });
    d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
    const sentCount = () => a.core.store.listOutbound().length;
    const seen = new Map<string, { status: number; json: unknown }>();
    const check = (name: string, res: { status: number; json: unknown }) => {
      seen.set(name, res);
      const w = want.get(name)!;
      assert.equal(res.status, w.status, `${name}: status (${JSON.stringify(res.json)})`);
      assert.deepEqual(normalize(res.json, pd.peerId), w.answer, `${name}: answer differs from states.json`);
      assert.deepEqual(actionsOf(res.status, res.json), w.actions, `${name}: actions`);
      if (res.status === 200 && (res.json as any)?.preview) assertShape(res.json, "own-preview");
    };

    const allowed = await api.call("POST", "own/preview", { to: pd.peerId, sid: SID_D, text: "Run the unit tests and tell me the count." });
    check("preview-allowed", allowed);
    const hash = "3f9a1c7e5b2d4086af1e9c3b7d5a2e4f6c8b0d1e";
    const masked = await api.call("POST", "own/preview", { to: pd.peerId, sid: SID_D, text: `Check commit ${hash} and tell me what it changed.` });
    check("preview-masked", masked);
    // The second consent is checked by the service: without `confirm`, or with another one, nothing leaves and the token stays.
    const unsent = sentCount();
    check("reconfirm-required", await api.call("POST", "own/send", { previewToken: masked.json.preview.previewToken }));
    assert.equal((await api.call("POST", "own/send", { previewToken: masked.json.preview.previewToken, confirm: "x".repeat(43) })).json.error, "reconfirm-required");
    assert.equal(sentCount(), unsent, "a masked text without the second consent sends nothing");
    const confirmed = await api.call("POST", "own/send", { previewToken: masked.json.preview.previewToken, confirm: masked.json.preview.confirm });
    assert.equal(confirmed.status, 200, "the token survived the refusals; with confirm it sends");
    assert.equal(sentCount(), unsent + 1);
    const before = sentCount();
    check("preview-blocked", await api.call("POST", "own/preview", { to: pd.peerId, sid: SID_D, text: `use ${SECRET}` }));
    assert.equal(sentCount(), before, "a blocked preview sends nothing");

    const late = await api.call("POST", "own/preview", { to: pd.peerId, sid: SID_D, text: "Run the linter." });
    r.clock.advance(PREVIEW_TTL_MS + 60_000);
    check("preview-expired", await api.call("POST", "own/send", { previewToken: late.json.preview.previewToken }));
    assert.equal(sentCount(), before, "an expired preview sends nothing");

    d.core.trust.dropOwn(pa.peerId);
    check("role-revoked", await api.call("GET", `own/${pd.peerId}/agents`));

    await c.core.acceptFrame({ t: "multiplayer.state", v: 1, n: 2, enabled: true, selfAddress: null, displayName: "C", selfLogin: LOGINS.d });
    check("no-address", await apiC.call("POST", "peers/invite", { address: d.address, displayName: "D" }));
    assert.equal(c.core.trust.list().length, 0, "no address: no invite is recorded");
    assert.equal(seen.size, STATE_NAMES.length);
  } finally { await api.close(); await apiC.close(); await r.close(); }
});

test("contract: comparison words are two words and two digits, the same on both Macs, and a key change shows both codes", async () => {
  const WORDS_RE = /^[a-z]+ · [a-z]+ · \d{2}$/;
  assert.match((loadPattern("status").sample as { words: string }).words, WORDS_RE);
  const pp = loadPattern("peers").sample as { peers: { words: string; candidateWords: string }[] };
  assert.match(pp.peers[0].words, WORDS_RE);
  assert.match(pp.peers[0].candidateWords, WORDS_RE);
  const r = await startFlowRig(["a", "d"], undefined, { logins: LOGINS });
  const apiA = await routesOf(r, r.n.a), apiD = await routesOf(r, r.n.d);
  try {
    const { a, d } = r.n;
    await pairNodes(r, a, d);
    const statusD = await get200(apiD, "GET", "status");
    assert.match(statusD.words, WORDS_RE);
    const peersA = await get200(apiA, "GET", "peers");
    assert.equal(peersA.peers[0].words, statusD.words, "a shows the same code that d shows for its own key");
    const other = await startFlowRig(["x"], undefined, {});
    try {
      const candidate = (other.n.x.core as any).signer.publicJwk();
      a.core.trust.markKeyChanged(peerAt(a, d).peerId, candidate);
      const changed = (await get200(apiA, "GET", "peers")).peers[0];
      assert.equal(changed.words, statusD.words, "words = the pinned key");
      assert.match(changed.candidateWords, WORDS_RE);
      assert.notEqual(changed.candidateWords, changed.words, "candidateWords = the offered key, a different code");
      const apiX = await routesOf(other, other.n.x);
      try { assert.equal(changed.candidateWords, (await get200(apiX, "GET", "status")).words); } finally { await apiX.close(); }
    } finally { await other.close(); }
  } finally { await apiA.close(); await apiD.close(); await r.close(); }
});

// ── two people: the answers of the person routes, and what the beta refuses ──

test("contract: person routes (inbox, card, preview, answer, the second consent) have the shape of testing/contract/*.json", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    assertShape(await get200(apiN, "GET", "inbox"), "inbox");
    const hex = "3f9a1c7e5b2d4086af1e9c3b7d5a2e4f6c8b0d1e";
    const pv = await get200(apiS, "POST", "outbox/preview", { to: peerOf(s, n).peerId, kind: "ask-person", quote: `Did ${hex} land?` });
    assertShape(pv, "outbox-preview");
    const re = await apiS.call("POST", "outbox/send", { previewToken: pv.preview.previewToken });
    assert.equal(re.status, 409);
    assertShape(re.json, "reconfirm");
    const sent = await get200(apiS, "POST", "outbox/send", { previewToken: pv.preview.previewToken, confirm: pv.preview.confirm });
    await delivered(s, sent.task.id);
    const list = await get200(apiN, "GET", "inbox");
    assert.equal(list.inbox.length, 1);
    assertShape(list, "inbox");
    const id = list.inbox[0].id as string;
    const card = await get200(apiN, "GET", `inbox/${id}`);
    assertShape(card, "inbox-card");
    const weak = await apiN.call("POST", `inbox/${id}/answer`, { contentHash: card.card.contentHash, text: `yes, ${hex}` });
    assert.equal(weak.status, 409);
    assertShape(weak.json, "reconfirm");
    const ans = await get200(apiN, "POST", `inbox/${id}/answer`, { contentHash: card.card.contentHash, text: `yes, ${hex}`, confirm: weak.json.confirm });
    assertShape(ans, "inbox-answer");
    const done = await get200(apiN, "GET", `inbox/${id}`);
    assertShape(done, "inbox-card");
    // The conversation with the pair, on both Macs (an incoming item here, an outgoing one with its ladder there).
    assertShape(await get200(apiN, "GET", `thread/${peerOf(n, s).peerId}`), "thread");
    await pump(r, s);
    const th = await get200(apiS, "GET", `thread/${peerOf(s, n).peerId}`);
    assertShape(th, "thread");
    assert.deepEqual(th.items.map((x: { dir: string; state: string }) => [x.dir, x.state]), [["out", "answered"]]);
    // The card names the pair and when the request ended (the app draws "answered · hh:mm" from it).
    assert.equal(done.card.peerId, peerOf(n, s).peerId);
    assert.equal(list.inbox[0].peerId, peerOf(n, s).peerId);
    assert.equal(done.card.state, "answered");
    assert.equal(typeof done.card.decidedAt, "number");
    assert.equal(card.card.decidedAt, null, "an open request has not ended");
    const blocked = await get200(apiS, "POST", "outbox/preview", { to: peerOf(s, n).peerId, kind: "ask-person", quote: `token ${SECRET}` });
    assert.equal(blocked.preview.blocked, "strong-secret");
    assertShape(blocked, "outbox-preview");
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("contract: an agent request (who may answer, the card after a Codex task was picked and stopped) has the shape of testing/contract/*.json", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  try {
    await pairNodes(r, n, s);
    n.host.addSession({ sid: SID_D, name: "api", cwd: n.dir });
    n.host.addSession({ sid: "eeeeeeee-5555-4555-8555-555555555555", name: "codex-one", agent: "codex", cwd: null });
    n.host.projectList = [{ cwd: mkdtempSync(join(tmpdir(), "mp-contract-")), name: "work" }];
    n.host.codexPath = "/nonexistent/codex";
    const pv = await get200(apiS, "POST", "outbox/preview", { to: peerOf(s, n).peerId, kind: "ask-agent", quote: "Which port?" });
    const sent = await get200(apiS, "POST", "outbox/send", { previewToken: pv.preview.previewToken });
    await delivered(s, sent.task.id);
    const id = n.core.store.listInbound()[0].id;
    const a = await get200(apiN, "GET", `inbox/${id}/agents`);
    assertShape(a, "inbox-agents");
    assert.deepEqual([a.codex.installed, a.codex.projects.length, a.codex.projects[0].modes.map((m: { mode: string }) => m.mode)], [true, 1, ["read-only", "workspace-write"]]);
    assert.deepEqual(a.agents.map((x: { supported: boolean; why: string | null }) => [x.supported, x.why]), [[true, null], [false, "codex-session"]]);
    const card = await get200(apiN, "GET", `inbox/${id}`);
    assertShape(card, "inbox-card");
    assert.deepEqual([card.card.executor, card.card.stop, card.card.liveView], [null, null, null]);
    const none = (n.host.codexPath = null, await get200(apiN, "GET", `inbox/${id}/agents`));
    assertShape(none, "inbox-agents");
  } finally { await apiN.close(); await apiS.close(); await r.close(); }
});

test("in the beta nothing outside it starts locally, not even from the app; reviewAnswers:true in the file reads as off; an answer stays a card", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiN = await localApi(r, n), apiS = await localApi(r, s);
  let back: import("./core").MultiplayerCore | null = null;
  try {
    await pairNodes(r, n, s);
    n.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
    const toS = peerOf(n, s).peerId;
    const pv = await get200(apiS, "POST", "outbox/preview", { to: peerOf(s, n).peerId, kind: "ask-person", quote: "When is the demo?" });
    const sent = await get200(apiS, "POST", "outbox/send", { previewToken: pv.preview.previewToken });
    await delivered(s, sent.task.id);
    const id = n.core.store.listInbound()[0].id;
    const hash = (await get200(apiN, "GET", `inbox/${id}`)).card.contentHash;
    const refused: [string, string, unknown][] = [
      ["POST", "outbox/preview", { to: toS, kind: "ask-agent", quote: "q", attachment: { diff: "+a\n" } }],
      ["POST", "outbox/preview", { to: toS, kind: "review-attachment", quote: "q", attachment: { diff: "+a\n" } }],
      ["POST", "outbox/preview", { to: toS, kind: "ask-person", quote: "q", attachment: { diff: "+a\n" } }],
      ["POST", "outbox/preview", { to: toS, kind: "ask-person", quote: "q", returnTo: SID_D }],
      ["POST", "settings", { reviewAnswers: true }],
      // Etap 2: "Always allow" (`peers/always-open`) and sending a held answer (`inbox/{id}/send`) are no longer beta-only.
      ["POST", "chain/propose", { parentTaskId: id, to: toS, kind: "ask-person", quote: "q" }],
      ["GET", "chain", undefined],
      ["POST", "chain/x_1/approve", {}],
      ["POST", "chain/x_1/decline", {}],
    ];
    for (const [m, path, body] of refused) {
      const res = await apiN.call(m, path, body);
      assert.deepEqual([res.status, res.json?.error], [409, "not-in-beta"], `${m} ${path} ${JSON.stringify(body)}`);
    }
    assert.equal(n.core.store.listOutbound().length, 0);
    // A request to the agent is in the beta now, but only with an executor picked on its card: the older body is
    // refused, and a question to the person is answered, never run.
    assert.equal((await apiN.call("POST", `inbox/${id}/allow`, { contentHash: hash, agent: SID_D })).status, 400);
    const asked = await apiN.call("POST", `inbox/${id}/allow`, { contentHash: hash, executor: { kind: "claude-session", sid: SID_D } });
    assert.deepEqual([asked.status, asked.json?.error], [409, "answer-instead"]);
    assert.equal(n.core.store.getInbound(id)!.state, "received");
    // Nora asks Sam; Sam answers; the answer is a card at Nora, never typed into a terminal there.
    const q = await get200(apiN, "POST", "outbox/preview", { to: toS, kind: "ask-person", quote: "Is Friday fine?" });
    const out = await get200(apiN, "POST", "outbox/send", { previewToken: q.preview.previewToken });
    await delivered(n, out.task.id);
    const inS = s.core.store.listInbound()[0];
    await get200(apiS, "POST", `inbox/${inS.id}/answer`, { contentHash: (await get200(apiS, "GET", `inbox/${inS.id}`)).card.contentHash, text: "Yes." });
    for (let i = 0; i < 5 && n.core.store.getOutbound(out.task.id)!.state !== "answered"; i++) { r.clock.advance(15_000); await n.core.tick(); }
    await settle(n);
    assert.equal(n.core.store.getOutbound(out.task.id)!.delivery, "card-only");
    assert.equal(n.host.sends.filter((x) => x.caller === "peer-answer").length, 0, "nothing typed into a terminal");
    // reviewAnswers:true written into the file is read as off.
    n.flow.stop();
    await n.core.close();
    writeFileSync(join(n.dir, "config.json"), JSON.stringify({ v: 1, acceptRequests: true, reviewAnswers: true, ownControl: false }), { mode: 0o600 });
    back = await restartCore(r, n);
    assert.equal((back.status() as { reviewAnswers: boolean }).reviewAnswers, false);
    assert.equal(back.store.config().reviewAnswers, false);
  } finally { await back?.close(); await apiN.close(); await apiS.close(); await r.close(); }
});

test("in the beta the other person's text reaches no terminal: an answer to a task carrying returnTo stays a card, and returnTo added to outbox.json fails the task at start", async () => {
  const r = await startPeopleRig(["n", "s"]);
  const { n, s } = r.n;
  const apiS = await localApi(r, s);
  let back: import("./core").MultiplayerCore | null = null;
  let backFlow: import("./flow").MultiplayerFlow | null = null;
  try {
    await pairNodes(r, n, s);
    n.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
    const toS = peerOf(n, s).peerId;
    const answer = async (quote: string) => {
      const inS = s.core.store.listInbound().find((t) => t.quote === quote)!;
      await get200(apiS, "POST", `inbox/${inS.id}/answer`, { contentHash: (await get200(apiS, "GET", `inbox/${inS.id}`)).card.contentHash, text: "Yes." });
    };
    // A task with returnTo saved and sealed by an earlier version: its answer still stays a card.
    const old = await n.core.createOutbound({ peerId: toS, kind: "ask-person", quote: "Saved before the update?", attachment: null, returnTo: SID_D });
    n.core.runner.poke(old.id);
    await delivered(n, old.id);
    await answer("Saved before the update?");
    for (let i = 0; i < 5 && n.core.store.getOutbound(old.id)!.state !== "answered"; i++) { r.clock.advance(15_000); await n.core.tick(); }
    await settle(n);
    assert.equal(n.core.store.getOutbound(old.id)!.state, "answered");
    assert.equal(n.core.store.getOutbound(old.id)!.delivery, "card-only");
    assert.equal(n.host.sends.filter((x) => x.caller === "peer-answer").length, 0, "nothing typed into a terminal");
    // returnTo written into outbox.json for a task already delivered: the seal no longer matches, the task fails at start.
    const t = await n.core.createOutbound({ peerId: toS, kind: "ask-person", quote: "Tampered later?", attachment: null, returnTo: null });
    n.core.runner.poke(t.id);
    await delivered(n, t.id);
    assert.equal(n.core.store.getOutbound(t.id)!.state, "delivered");
    n.flow.stop();
    await n.core.close();
    const file = join(n.dir, "outbox.json");
    const raw = JSON.parse(readFileSync(file, "utf8")) as { v: 1; tasks: { id: string; returnTo: string | null }[] };
    raw.tasks.find((x) => x.id === t.id)!.returnTo = SID_D;
    writeFileSync(file, JSON.stringify(raw), { mode: 0o600 });
    back = await restartCore(r, n);
    const { MultiplayerFlow } = await import("./flow");
    const { FakeFlowHost } = await import("./testing/fake-flow-host");
    const host = new FakeFlowHost();
    host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/northwind-api" });
    backFlow = new MultiplayerFlow(back, host, { now: r.clock.now, tapMs: 0 });
    host.grants = backFlow.grants;
    await backFlow.start();
    const after = back.store.getOutbound(t.id)!;
    assert.deepEqual([after.state, after.failReason], ["failed", "unsealed"]);
    await answer("Tampered later?");
    for (let i = 0; i < 5; i++) { r.clock.advance(15_000); await back.tick(); }
    await new Promise((d) => setTimeout(d, 20));
    assert.equal(back.store.getOutbound(t.id)!.state, "failed");
    assert.equal(host.sends.filter((x) => x.caller === "peer-answer").length, 0, "the answer is never typed into the session named in the file");
  } finally { backFlow?.stop(); await back?.close(); await apiS.close(); await r.close(); }
});
