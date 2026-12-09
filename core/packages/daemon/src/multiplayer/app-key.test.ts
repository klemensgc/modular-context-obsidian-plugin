/** Multiplayer: the installation key from the app (frame `multiplayer.key`). The real service never reads or writes a
 *  key file; the key arrives once, after `remote.hello`, and lives in memory. Logs carry classes, never the key. Cores
 *  are built in-process with real HTTP, stand-ins for `tailscale serve` and a fake clock; ports are chosen by the OS. */
import test from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { createServer, request, type Server } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DOCKD_VERSION, multiplayerCoreOptions } from "../daemon";
import { Remote } from "../remote/remote";
import { SupervisorFrameDecoder, SupervisorLink, parseFrameLine } from "../remote/supervisor-frames";
import { MultiplayerCore } from "./core";
import { parseMultiplayerKeyFrame } from "./frames";
import { LocalRoutes } from "./local-routes";
import { KeySigner, retireIdentityFile, signerFromJwk } from "./signer";
import { listenLocal } from "./testing/harness";
import { delivered, HUMAN, pairNodes, settle, startFlowRig, type FlowNode, type FlowRig } from "./testing/flow-rig";
import { mintHumanApproval } from "./trust-store";
import type { OutboundTask } from "./types";
import { rmTemp } from "../testing/rm-temp";

type Jwk = { kty: string; crv: string; x: string; y: string; d: string };

function appJwk(): Jwk {
  const j = generateKeyPairSync("ec", { namedCurve: "P-256" }).privateKey.export({ format: "jwk" }) as Jwk;
  return { kty: j.kty, crv: j.crv, x: j.x, y: j.y, d: j.d };
}

const keyFrame = (jwk: unknown) => ({ t: "multiplayer.key", v: 1, jwk });
const stateFrame = (n: number, enabled: boolean, extra: Record<string, unknown> = {}) =>
  ({ t: "multiplayer.state", v: 1, n, enabled, selfAddress: "https://mini.example.ts.net:8443", displayName: "MINI", ...extra });

function tmp(prefix: string): string { return mkdtempSync(join(tmpdir(), prefix)); }

/** Every file under `dir`, recursively, as raw bytes. */
function filesUnder(dir: string): { p: string; bytes: Buffer }[] {
  const out: { p: string; bytes: Buffer }[] = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) out.push(...filesUnder(p));
    else if (st.isFile()) out.push({ p, bytes: readFileSync(p) });
  }
  return out;
}

/** Files that hold the private part `d`, as base64url text or as raw bytes. */
function filesWithKey(dir: string, jwk: Jwk): string[] {
  const text = Buffer.from(jwk.d, "utf8"), raw = Buffer.from(jwk.d, "base64url");
  return filesUnder(dir).filter((f) => f.bytes.includes(text) || f.bytes.includes(raw)).map((f) => f.p);
}

function capture(): { lines: string[]; log: (ev: string, f?: Record<string, unknown>) => void } {
  const lines: string[] = [];
  return { lines, log: (ev, f) => { lines.push(JSON.stringify({ ev, ...(f ?? {}) })); } };
}

// ── frame and JWK ──

test("frame line: multiplayer.key is a known frame; the key frame is checked by exact keys", () => {
  const k = appJwk();
  const f = parseFrameLine(JSON.stringify(keyFrame(k)));
  assert.equal(typeof f === "object" && f.t, "multiplayer.key");
  assert.deepEqual(parseMultiplayerKeyFrame(keyFrame(k)), { jwk: k });
  assert.equal(parseMultiplayerKeyFrame({ ...keyFrame(k), extra: 1 }), null, "extra frame key");
  assert.equal(parseMultiplayerKeyFrame({ t: "multiplayer.key", v: 2, jwk: k }), null, "version");
  assert.equal(parseMultiplayerKeyFrame({ t: "multiplayer.key", v: 1, jwk: [k] }), null, "array");
  assert.equal(parseFrameLine(JSON.stringify({ t: "multiplayer.key", v: 2, jwk: k })), "bad-shape");
});

test("signerFromJwk: exactly {kty,crv,x,y,d}, 32-byte coordinates, x/y must belong to d", () => {
  const k = appJwk();
  const s = signerFromJwk(k);
  assert.ok(s);
  assert.deepEqual([s!.publicJwk().x, s!.publicJwk().y], [k.x, k.y]);
  assert.equal(signerFromJwk({ ...k, alg: "ES256" }), null, "extra JWK key");
  const { d: _d, ...pub } = k;
  assert.equal(signerFromJwk(pub), null, "public key only");
  assert.equal(signerFromJwk({ ...k, d: appJwk().d }), null, "d of another key");
  assert.equal(signerFromJwk({ ...k, crv: "P-384" }), null, "curve");
  assert.equal(signerFromJwk({ ...k, d: `${k.d}A` }), null, "not 32 bytes");
  assert.equal(signerFromJwk(null), null);
});

test("supervisor link: the key frame before hello and a second one are ignored by class", () => {
  const got: unknown[] = [];
  const ignored: string[] = [];
  const link = new SupervisorLink({ hello: () => undefined, state: () => undefined, deny: () => undefined, multiplayerKey: (r) => got.push(r) }, (why) => ignored.push(why));
  const k = appJwk();
  link.accept({ t: "multiplayer.key", raw: keyFrame(k) });
  assert.deepEqual([got.length, ignored], [0, ["before-hello"]]);
  link.accept({ t: "remote.hello", supKey: Buffer.alloc(32, 1) });
  link.accept({ t: "multiplayer.key", raw: keyFrame(k) });
  link.accept({ t: "multiplayer.key", raw: keyFrame(appJwk()) });
  assert.equal(got.length, 1);
  assert.deepEqual(ignored, ["before-hello", "key-again"]);
});

test("no log line ever holds the private key: bad JSON, bad shape, before hello, second frame, bad JWK, public only, key-unwanted", async () => {
  const dir = tmp("mp-keylog-");
  try {
    const k = appJwk();
    for (const policy of ["supervisor-only", "file-ok"] as const) {
      const c = capture();
      const core = new MultiplayerCore({ dir: join(dir, policy, "multiplayer"), peerPort: null, sandbox: false, keyPolicy: policy, version: "0", log: c.log, tickMs: 0 });
      mkdirSync(join(dir, policy, "audit"), { recursive: true });
      const remote = new Remote({ remotePort: null, auditDir: join(dir, policy, "audit"), supervisor: true, log: c.log, petSheet: null,
        onMultiplayerKey: (raw) => { void core.acceptKey(raw); } });
      const dec = new SupervisorFrameDecoder((f) => remote.accept(f), (why) => c.log("remote.frame.skipped", { why }));
      const line = (o: unknown) => dec.push(`${JSON.stringify(o)}\n`);
      line(keyFrame(k));                                            // before hello
      dec.push(`{"t":"multiplayer.key","v":1,"jwk":{"d":"${k.d}"\n`); // bad JSON
      line({ ...keyFrame(k), extra: k.d });                         // before hello, with an extra key
      line({ t: "remote.hello", v: 1, supKey: Buffer.alloc(32, 7).toString("base64url") });
      line({ ...keyFrame({ ...k, x: appJwk().x }) });              // first after hello: bad JWK (the one frame is spent)
      line(keyFrame(k));                                            // second: key-again
      await new Promise((r) => setTimeout(r, 20));
      const all = c.lines.join("\n");
      assert.ok(!all.includes(k.d), `${policy}: no d in the log`);
      assert.ok(!all.includes(Buffer.from(k.d, "base64url").toString("hex")), `${policy}: no d as hex`);
      assert.match(all, /before-hello/);
      assert.match(all, /"why":"json"/);
      assert.match(all, /key-again/);
      assert.match(all, policy === "file-ok" ? /key-unwanted/ : /"why":"bad"/);
      assert.equal(core.keyFromApp, false);
      // Public part only, straight to the core: refused by class.
      const c2 = capture();
      const core2 = new MultiplayerCore({ dir: join(dir, policy, "m2"), peerPort: null, sandbox: false, keyPolicy: policy, version: "0", log: c2.log, tickMs: 0 });
      const { d: _d, ...pub } = k;
      assert.equal(await core2.acceptKey(keyFrame(pub)), policy === "file-ok" ? "key-unwanted" : "bad");
      assert.ok(!c2.lines.join("\n").includes(k.d));
      await core.close();
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

// ── policy ──

test("dockd core options: the version shown to the other side is the app version from MC_APP_VERSION, not the package version", () => {
  const paths = { multiplayerDir: "/x/multiplayer", peerPort: null, custom: false };
  assert.equal(multiplayerCoreOptions(paths, undefined, { MC_APP_VERSION: "1.0.0-beta.5+123" }).version, "1.0.0-beta.5+123");
  assert.equal(multiplayerCoreOptions(paths, undefined, {}).version, DOCKD_VERSION, "without the app: the package version");
  assert.equal(multiplayerCoreOptions(paths, undefined, { MC_APP_VERSION: "1.0 beta\n" }).version, DOCKD_VERSION, "a malformed value is not sent");
  assert.equal(new MultiplayerCore(multiplayerCoreOptions(paths, undefined, { MC_APP_VERSION: "1.0.0-beta.5+123" })).card().version, "1.0.0-beta.5+123");
});

test("dockd core options: supervisor-only whatever the directory (custom or not)", () => {
  for (const custom of [true, false]) {
    const o = multiplayerCoreOptions({ multiplayerDir: "/x/multiplayer", peerPort: null, custom });
    assert.equal(o.keyPolicy, "supervisor-only", `custom=${custom}`);
    assert.equal(o.sandbox, custom, "sandbox only allows test addresses");
    assert.equal(new MultiplayerCore(o).keyPolicy, "supervisor-only");
  }
  assert.equal(new MultiplayerCore({ dir: "/x", peerPort: null, sandbox: false, version: "0" }).keyPolicy, "supervisor-only", "default outside the sandbox");
  assert.equal(new MultiplayerCore({ dir: "/x", peerPort: null, sandbox: true, version: "0" }).keyPolicy, "file-ok", "default in the sandbox (older tests)");
});

async function localCall(core: MultiplayerCore, path: string): Promise<number> {
  const routes = new LocalRoutes(core);
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), async () => ({ ...HUMAN })); });
  const port = await listenLocal(srv);
  try {
    return await new Promise<number>((resolve, reject) => {
      const req = request({ host: "127.0.0.1", port, method: "GET", path: `/api/multiplayer/${path}`, agent: false }, (res) => { res.resume(); resolve(res.statusCode ?? 0); });
      req.on("error", reject);
      req.end();
    });
  } finally { srv.closeAllConnections?.(); srv.close(); }
}

test("supervisor-only without a key: the state frame cannot switch the feature on; routes 404; no identity.json", async () => {
  const root = tmp("mp-nokey-");
  const dir = join(root, "multiplayer");
  const c = capture();
  const core = new MultiplayerCore({ dir, peerPort: 0, sandbox: false, keyPolicy: "supervisor-only", version: "0", log: c.log, tickMs: 0 });
  try {
    assert.equal(await core.acceptFrame(stateFrame(1, true)), true);
    assert.equal(core.enabled, false);
    assert.equal(core.gateStatus, "off");
    await assert.rejects(core.init(), /mp-no-key/);
    for (const p of ["status", "peers", "board"]) assert.equal(await localCall(core, p), 404, p);
    assert.equal(existsSync(join(dir, "identity.json")), false);
    assert.ok(c.lines.some((l) => l.includes("mp.no-key")));
    // The key arriving later still works with the next state frame.
    assert.equal(await core.acceptKey(keyFrame(appJwk())), "ok");
    await core.acceptFrame(stateFrame(2, true));
    assert.equal(core.enabled, true);
    assert.equal(core.keyFromApp, true);
    assert.equal(existsSync(join(dir, "identity.json")), false);
  } finally { await core.close(); rmTemp(root); }
});

test("a test signer with supervisor-only is not a key from the app; a key frame after init is refused (key-late)", async () => {
  const root = tmp("mp-late-");
  const core = new MultiplayerCore({ dir: join(root, "multiplayer"), peerPort: null, sandbox: false, keyPolicy: "supervisor-only", version: "0", signer: KeySigner.generate(), tickMs: 0 });
  try {
    await core.init();
    assert.equal(core.keyFromApp, false);
    assert.equal(await core.acceptKey(keyFrame(appJwk())), "key-late");
    assert.equal(core.keyFromApp, false);
  } finally { await core.close(); rmTemp(root); }
});

// ── production path in-process: d is built like dockd (no sandbox, supervisor-only, key from the frame) ──

const LOGINS = { d: "a@example.test" };
const SID_D = "dddddddd-4444-4444-8444-444444444444";
const peerAt = (on: FlowNode, of: FlowNode) => on.core.trust.list().find((p) => p.address === of.address)!;

const SUPERVISOR = { ...HUMAN, supervisor: true };

/** A local route call on `core` as `who` (POST bodies as the board sends them). */
async function routeCall(routes: LocalRoutes, who: () => object, method: "GET" | "POST", path: string, body?: unknown):
  Promise<{ status: number; json: Record<string, any> }> {
  const srv: Server = createServer((req, res) => { void routes.handle(req, res, new URL(req.url ?? "/", "http://127.0.0.1"), async () => ({ ...who() }) as never); });
  const port = await listenLocal(srv);
  try {
    const b = body === undefined ? "" : JSON.stringify(body);
    return await new Promise((resolve, reject) => {
      const req = request({ host: "127.0.0.1", port, method, path: `/api/multiplayer/${path}`, agent: false,
        headers: method === "POST" ? { "content-length": String(Buffer.byteLength(b)), "x-mc-dock": "1", "content-type": "application/json" } : {} }, (rs) => {
        const c: Buffer[] = [];
        rs.on("data", (x: Buffer) => c.push(x));
        rs.on("end", () => resolve({ status: rs.statusCode ?? 0, json: JSON.parse(Buffer.concat(c).toString("utf8") || "{}") }));
      });
      req.on("error", reject);
      req.end(b);
    });
  } finally { srv.closeAllConnections?.(); srv.close(); }
}

async function ownPromptOutcome(r: FlowRig, a: FlowNode, d: FlowNode): Promise<OutboundTask> {
  const peerId = peerAt(a, d).peerId;
  const own: OutboundTask = a.core.enqueueOutbound({ peerId, kind: "own-prompt", quote: "run", attachment: null, returnTo: null, ownSid: SID_D },
    mintHumanApproval(HUMAN, "own-send", peerId, r.clock.now()));
  await delivered(a, own.id);
  await settle(a, d);
  return a.core.store.getOutbound(own.id)!;
}

test("a test signer with supervisor-only is not a key from the app: both role locks stay (409 own-needs-stage-2, 403 own-off)", async () => {
  const r: FlowRig = await startFlowRig(["a", "d"], undefined, { logins: LOGINS, testSigners: ["d"] });
  try {
    const { a, d } = r.n;
    assert.equal(d.core.keyFromApp, false);
    assert.equal(d.core.keyPolicy, "supervisor-only");
    assert.equal(d.core.ownReady, false);
    await pairNodes(r, a, d);
    const routes = new LocalRoutes(d.core, r.clock.now);
    d.flow.install(routes);
    const pa = peerAt(d, a);
    // Lock 1: the local route that gives the role (even for the app process).
    const res = await routeCall(routes, () => SUPERVISOR, "POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true });
    assert.deepEqual([res.status, res.json.error], [409, "own-needs-stage-2"]);
    // Lock 2: the entrance refuses an own-prompt even with a sealed role and switch made by the core itself.
    await d.core.grantOwn(mintHumanApproval({ ...HUMAN, supervisor: true }, "own", pa.peerId, r.clock.now())!, pa.peerId, pa.keyId!);
    await d.core.setConfig({ ownControl: true });
    assert.equal(d.core.ownRoleValid(d.core.trust.byId(pa.peerId)!), true);
    assert.equal(d.core.ownControlOn, true);
    d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/api" });
    const out = await ownPromptOutcome(r, a, d);
    assert.deepEqual([out.state, out.failReason], ["failed", "own-off"]);
  } finally { await r.close(); }
});

test("key from the frame: the role and the switch only from the app process (403 app-only), sealed; an own-prompt runs; lowering is open; the key is in no file", async () => {
  const k = appJwk();
  const r: FlowRig = await startFlowRig(["a", "d"], undefined, { logins: LOGINS, appKeys: { d: k } });
  try {
    const { a, d } = r.n;
    assert.equal(d.core.keyFromApp, true);
    assert.equal(d.core.sandbox, false);
    assert.equal(d.core.keyPolicy, "supervisor-only");
    assert.equal(d.core.ownReady, true);
    assert.equal(d.core.signer.keyId(), signerFromJwk(k)!.keyId());
    await pairNodes(r, a, d);
    assert.equal(peerAt(a, d).state, "active");
    assert.equal(peerAt(a, d).keyId, d.core.signer.keyId());
    const t = a.core.enqueueOutbound({ peerId: peerAt(a, d).peerId, kind: "ask-person", quote: "Key from the app?", attachment: null, returnTo: null });
    await delivered(a, t.id);
    await settle(a, d);
    assert.ok(d.core.store.listInbound().some((x) => x.senderTaskId === t.id), "request reached d");

    const routes = new LocalRoutes(d.core, r.clock.now);
    d.flow.install(routes);
    let who: object = HUMAN;
    const call = (m: "GET" | "POST", p: string, b?: unknown) => routeCall(routes, () => who, m, p, b);
    const pa = peerAt(d, a);
    // A human that is not the app process: refused on both raises.
    const r1 = await call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true });
    assert.deepEqual([r1.status, r1.json.error], [403, "app-only"]);
    const r2 = await call("POST", "settings", { ownControl: true });
    assert.deepEqual([r2.status, r2.json.error], [403, "app-only"]);
    assert.equal(d.core.trust.byId(pa.peerId)!.role ?? "person", "person");
    assert.equal((await call("GET", "status")).json.ownControl, false);
    // Other settings stay open to a human.
    assert.equal((await call("POST", "settings", { reviewAnswers: false })).status, 200);
    // Still the switch off while the role is refused: an own-prompt is refused.
    d.host.addSession({ sid: SID_D, name: "api", cwd: "/Users/nobody/work/api" });
    assert.equal((await ownPromptOutcome(r, a, d)).failReason, "own-off");
    // The app process: both raises pass and are sealed.
    who = SUPERVISOR;
    const g = await call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true });
    assert.deepEqual([g.status, g.json.peer.role], [200, "own"]);
    const s = await call("POST", "settings", { ownControl: true });
    assert.deepEqual([s.status, s.json.settings.ownControl, "ownControlSeal" in s.json.settings], [200, true, false]);
    const rec = d.core.trust.byId(pa.peerId)!;
    assert.equal(rec.ownGrant?.v, 1);
    assert.equal(d.core.store.config().ownControlSeal?.v, 1);
    const ran = a.core.enqueueOutbound({ peerId: peerAt(a, d).peerId, kind: "own-prompt", quote: "run the tests", attachment: null, returnTo: null, ownSid: SID_D },
      mintHumanApproval(HUMAN, "own-send", peerAt(a, d).peerId, r.clock.now()));
    await delivered(a, ran.id);
    await settle(a, d);
    assert.ok(d.core.store.listInbound().some((x) => x.senderTaskId === ran.id && x.kind === "own-prompt"), "own-prompt reached d");
    // Lowering is open to any human: the switch off and the role off.
    who = HUMAN;
    assert.equal((await call("POST", "settings", { ownControl: false })).json.settings.ownControl, false);
    assert.equal(d.core.store.config().ownControlSeal ?? null, null, "turning off drops the seal");
    const off = await call("POST", "peers/own", { peerId: pa.peerId, on: false });
    assert.deepEqual([off.status, off.json.peer.role], [200, "person"]);
    assert.equal(d.core.trust.byId(pa.peerId)!.ownGrant ?? null, null, "dropping the role drops the seal");
    // ... and remotely: a revoke from a drops a sealed role.
    who = SUPERVISOR;
    await call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true });
    const rv = await a.core.client.ownRevoke(d.address, peerAt(a, d).key!);
    assert.equal(rv.kind, "ok");
    assert.equal(d.core.trust.byId(pa.peerId)!.role, "person");
    // An agent never reaches the guard.
    who = { pid: 9, kind: "agent", agent: "claude", agentSid: SID_D };
    assert.equal((await call("POST", "peers/own", { peerId: pa.peerId, keyId: pa.keyId, on: true })).status, 403);

    // Restart of d's core with the same app key: same identity, still nothing on disk.
    await d.core.close();
    const d2 = new MultiplayerCore({ dir: d.dir, peerPort: 0, sandbox: false, keyPolicy: "supervisor-only", version: "0", now: r.clock.now, tickMs: 0 });
    assert.equal(await d2.acceptKey(keyFrame(k)), "ok");
    await d2.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: d.address, displayName: "D", selfLogin: "a@example.test" });
    assert.equal(d2.signer.keyId(), d.core.signer.keyId());
    assert.equal(d2.trust.list().length, 1, "pairs survive the restart");
    await d2.close();

    assert.equal(existsSync(join(d.dir, "identity.json")), false, "no identity.json");
    assert.deepEqual(filesWithKey(join(d.dir, ".."), k), [], "the private key is in no file of d");
    assert.ok(filesUnder(join(d.dir, "..")).length > 2, "the scan saw the stores");
  } finally { await r.close(); }
});

test("sealed guards: content to a person only from the app; own/preview and own/send from any human; the own role and the switch only from the app", async () => {
  const r: FlowRig = await startFlowRig(["a", "d"], undefined, { logins: LOGINS, appKeys: { d: appJwk() } });
  try {
    const { d } = r.n;
    assert.equal(d.core.sealed, true);
    const routes = new LocalRoutes(d.core, r.clock.now);
    d.flow.install(routes);
    const call = (p: string, b: unknown) => routeCall(routes, () => HUMAN, "POST", p, b);
    // Between people: a human that is not the app process gets 403 app-only before the body is read.
    for (const p of ["outbox/preview", "outbox/send"]) assert.deepEqual([(await call(p, {})).json.error], ["app-only"], p);
    // The own role and the switch: app only.
    const role = await call("peers/own", { peerId: "peer_0000000000000001", keyId: "A".repeat(43), on: true });
    assert.deepEqual([role.status, role.json.error], [403, "app-only"]);
    assert.deepEqual([(await call("settings", { ownControl: true })).json.error], ["app-only"]);
    // A prompt to an own Mac: the same human gets past the guard and is refused only for the body.
    for (const p of ["own/preview", "own/send"]) {
      const res = await call(p, {});
      assert.notEqual(res.status, 403, p);
      assert.notEqual(res.json.error, "app-only", p);
    }
  } finally { await r.close(); }
});

// ── migration of an old key file ──

test("migration: a plain identity.json is removed (journal identity.file-retired), never imported", async () => {
  const root = tmp("mp-mig-");
  const dir = join(root, "multiplayer");
  try {
    const old = new MultiplayerCore({ dir, peerPort: null, sandbox: true, version: "0", tickMs: 0 });
    await old.init();
    const oldId = old.signer.keyId();
    await old.close();
    assert.equal(existsSync(join(dir, "identity.json")), true);
    const k = appJwk();
    const c = capture();
    const core = new MultiplayerCore({ dir, peerPort: null, sandbox: false, keyPolicy: "supervisor-only", version: "0", log: c.log, tickMs: 0 });
    assert.equal(await core.acceptKey(keyFrame(k)), "ok");
    await core.acceptFrame(stateFrame(1, true));
    assert.equal(existsSync(join(dir, "identity.json")), false);
    assert.notEqual(core.signer.keyId(), oldId, "a new key, not the file's");
    await core.journal.flush();
    const j = readdirSync(dir).filter((f) => f.startsWith("log-")).map((f) => readFileSync(join(dir, f), "utf8")).join("");
    assert.match(j, /identity\.file-retired/);
    assert.ok(c.lines.some((l) => l.includes("mp.identity.retired") && l.includes('"kind":"file"')));
    assert.ok(!c.lines.join("").includes(k.d));
    await core.close();
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("migration: a symlinked identity.json is removed as a link; its target stays untouched", async () => {
  const root = tmp("mp-migl-");
  const dir = join(root, "multiplayer");
  try {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const target = join(root, "elsewhere.json");
    writeFileSync(target, "precious");
    symlinkSync(target, join(dir, "identity.json"));
    assert.equal(await retireIdentityFile(dir), "symlink");
    assert.equal(existsSync(join(dir, "identity.json")), false);
    assert.equal(readFileSync(target, "utf8"), "precious");
    mkdirSync(join(dir, "identity.json"));
    assert.equal(await retireIdentityFile(dir), "kept", "a directory stays");
    assert.equal(await retireIdentityFile(join(root, "none")), "none");
  } finally { rmSync(root, { recursive: true, force: true }); }
});

test("migration: a read-only directory → retire-failed in the journal and the log, the service runs on the app key", async () => {
  const root = tmp("mp-migro-");
  const dir = join(root, "multiplayer");
  try {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    writeFileSync(join(dir, "identity.json"), "{}", { mode: 0o600 });
    chmodSync(dir, 0o500);
    const c = capture();
    const core = new MultiplayerCore({ dir, peerPort: null, sandbox: false, keyPolicy: "supervisor-only", version: "0", log: c.log, tickMs: 0 });
    assert.equal(await core.acceptKey(keyFrame(appJwk())), "ok");
    await core.acceptFrame(stateFrame(1, true));
    assert.equal(core.enabled, true);
    assert.equal(core.keyFromApp, true);
    await core.journal.flush();
    const j = readdirSync(dir).filter((f) => f.startsWith("log-")).map((f) => readFileSync(join(dir, f), "utf8")).join("");
    assert.match(j, /identity\.file-retire-failed/);
    assert.ok(c.lines.some((l) => l.includes("mp.identity.retire-failed")));
    await core.close();
  } finally { try { chmodSync(dir, 0o700); } catch { /* gone */ } rmSync(root, { recursive: true, force: true }); }
});

test("migration: the new key is a key change for the paired Mac (key-changed, compare the words again)", async () => {
  const r: FlowRig = await startFlowRig(["a", "b"]);
  let b2: MultiplayerCore | null = null;
  try {
    const { a, b } = r.n;
    await pairNodes(r, a, b);
    const oldId = b.core.signer.keyId();
    assert.equal(existsSync(join(b.dir, "identity.json")), true, "b started with a key file (older build)");
    b.flow.stop();
    await b.core.close();
    const toA = r.rig.serve("b", "a").port;
    b2 = new MultiplayerCore({ dir: b.dir, peerPort: 0, sandbox: false, keyPolicy: "supervisor-only", version: "0", now: r.clock.now, tickMs: 0,
      connect: () => ({ protocol: "http:", host: "127.0.0.1", port: toA }) });
    assert.equal(await b2.acceptKey(keyFrame(appJwk())), "ok");
    await b2.acceptFrame({ t: "multiplayer.state", v: 1, n: 1, enabled: true, selfAddress: b.address, displayName: "B", selfLogin: b.login });
    assert.equal(existsSync(join(b.dir, "identity.json")), false);
    assert.notEqual(b2.signer.keyId(), oldId);
    const pa = b2.trust.list().find((p) => p.address === a.address)!;
    // The pair was written without a seal of this installation key: it is shown, not trusted, until the human here
    // compares A's code again.
    assert.equal(pa.untrusted, true);
    assert.equal((b2.peerView(pa) as { state: string }).state, "unconfirmed");
    await b2.confirmPair(mintHumanApproval({ ...HUMAN, supervisor: true }, "confirm-pair", pa.peerId, r.clock.now(), { sealed: true })!, pa.peerId, pa.keyId!);
    const t = b2.enqueueOutbound({ peerId: pa.peerId, kind: "ask-person", quote: "new key", attachment: null, returnTo: null });
    for (let i = 0; i < 20 && b2.store.getOutbound(t.id)!.state !== "held"; i++) { await b2.tick(); await new Promise((x) => setTimeout(x, 5)); }
    assert.equal(b2.store.getOutbound(t.id)!.heldReason, "key-changed");
    let atA = peerAt(a, b);
    for (let i = 0; i < 40 && atA.state !== "key-changed"; i++) { r.clock.advance(6000); await b2.tick(); await new Promise((x) => setTimeout(x, 10)); atA = peerAt(a, b); }
    assert.equal(atA.state, "key-changed");
    assert.equal(atA.candidateKeyId, b2.signer.keyId());
  } finally { await b2?.close(); await r.close(); }
});
