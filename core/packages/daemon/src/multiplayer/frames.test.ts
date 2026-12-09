/** Multiplayer switch: only the supervisor frame turns it on; files planted in the directory do not; paths. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { connect } from "node:net";
import { parseFrameLine, SupervisorLink, type SupervisorFrame } from "../remote/supervisor-frames";
import { resolveDockPaths, DockPathsError } from "../paths";
import { parseMultiplayerFrame } from "./frames";
import { MultiplayerCore } from "./core";
import { helloLine, multiplayerLine } from "./testing/fake-supervisor";
import { rmTemp } from "../testing/rm-temp";

const portOpen = (port: number) => new Promise<boolean>((r) => { const s = connect(port, "127.0.0.1"); s.on("connect", () => { s.destroy(); r(true); }); s.on("error", () => r(false)); });

test("frame parsing: shape, unknown keys, address rules", () => {
  const f = parseFrameLine(multiplayerLine(1, true, "https://b.example.ts.net:8443").trim());
  assert.equal((f as SupervisorFrame).t, "multiplayer.state");
  const raw = (f as { raw: Record<string, unknown> }).raw;
  assert.deepEqual(parseMultiplayerFrame(raw), { t: "multiplayer.state", n: 1, enabled: true, selfAddress: "https://b.example.ts.net:8443", displayName: "Tester", selfLogin: null, agentRequests: false });
  // Requests to an agent: an optional boolean the app sends once it shows them; absent = off, any other value rejects.
  assert.equal(parseMultiplayerFrame({ ...raw, agentRequests: true })!.agentRequests, true);
  assert.equal(parseMultiplayerFrame({ ...raw, agentRequests: false })!.agentRequests, false);
  assert.equal(parseMultiplayerFrame({ ...raw, agentRequests: "yes" }), null);
  assert.equal(parseMultiplayerFrame({ ...raw, agentRequests: 1 }), null);
  // Stage 1c: the login of this Mac (optional; a bad value rejects the whole frame).
  assert.equal(parseMultiplayerFrame({ ...raw, selfLogin: "ada@northwind.example" })!.selfLogin, "ada@northwind.example");
  assert.equal(parseMultiplayerFrame({ ...raw, selfLogin: "bad login" }), null);
  assert.equal(parseMultiplayerFrame({ ...raw, selfLogin: 7 }), null);
  assert.equal(parseMultiplayerFrame({ ...raw, extra: 1 }), null);
  assert.equal(parseMultiplayerFrame({ ...raw, enabled: "yes" }), null);
  assert.equal(parseMultiplayerFrame({ ...raw, selfAddress: "https://example.com" }), null);
  assert.equal(parseMultiplayerFrame({ ...raw, selfAddress: "http://127.0.0.1:47990" }), null);
  assert.notEqual(parseMultiplayerFrame({ ...raw, selfAddress: "http://127.0.0.1:47990" }, { sandbox: true }), null);
  assert.equal(parseFrameLine(JSON.stringify({ t: "multiplayer.state", v: 2 })), "bad-shape");
});

test("frame before remote.hello is ignored; after it reaches the sink", () => {
  const got: unknown[] = [];
  const ignored: string[] = [];
  const link = new SupervisorLink({ hello: () => undefined, state: () => undefined, deny: () => undefined, multiplayer: (r) => got.push(r) }, (w) => ignored.push(w));
  const mp = parseFrameLine(multiplayerLine(1, true, null).trim()) as SupervisorFrame;
  link.accept(mp);
  assert.deepEqual([got.length, ignored], [0, ["before-hello"]]);
  link.accept(parseFrameLine(helloLine().trim()) as SupervisorFrame);
  link.accept(mp);
  assert.equal(got.length, 1);
});

test("planted files without the frame do not open the entrance; frame on/off opens and closes it; stale n ignored", async () => {
  const root = mkdtempSync(join(tmpdir(), "mp-frame-"));
  const dir = join(root, "multiplayer");
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  writeFileSync(join(dir, "config.json"), JSON.stringify({ v: 1, acceptRequests: true, enabled: true }), { mode: 0o600 });
  writeFileSync(join(root, "settings.json"), JSON.stringify({ experimental: { multiplayer: true } }), { mode: 0o600 });
  const core = new MultiplayerCore({ dir, peerPort: 0, sandbox: true, version: "t", tickMs: 0 });
  try {
    await core.init();
    assert.equal(core.enabled, false);
    assert.equal(core.gateStatus, "off");
    assert.equal(await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 5, enabled: true, selfAddress: "https://b.example.ts.net:8443" }), true);
    const bound = core.gate.port!;
    assert.ok(bound > 0);
    assert.equal(await portOpen(bound), true);
    assert.equal(await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 4, enabled: false, selfAddress: null }), false);
    assert.equal(await portOpen(bound), true);
    await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 6, enabled: false, selfAddress: null });
    assert.equal(core.gateStatus, "off");
    assert.equal(await portOpen(bound), false);
    await core.acceptFrame({ t: "multiplayer.state", v: 1, n: 7, enabled: true, selfAddress: null });
    assert.equal(core.gateStatus, "no-address");
  } finally { await core.close(); rmTemp(root); }
});

test("paths: MC_DOCK_PEER_PORT range and collisions; custom dir without it = no entrance", () => {
  const home = "/Users/test";
  assert.equal(resolveDockPaths({ env: {}, home }).peerPort, 47825);
  assert.equal(resolveDockPaths({ env: {}, home }).multiplayerDir, "/Users/test/.modular-context/dock/multiplayer");
  assert.equal(resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/x" }, home }).peerPort, null);
  assert.equal(resolveDockPaths({ env: { MC_DOCK_DIR: "/tmp/x", MC_DOCK_PEER_PORT: "47971" }, home }).peerPort, 47971);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_PEER_PORT: "80" }, home }), DockPathsError);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_PEER_PORT: "47823" }, home }), DockPathsError);
  assert.throws(() => resolveDockPaths({ env: { MC_DOCK_REMOTE_PORT: "47900", MC_DOCK_PEER_PORT: "47900" }, home }), DockPathsError);
  assert.equal(resolveDockPaths({ env: { MC_DOCK_PORT: "47825" }, home }).peerPort, null);
});
