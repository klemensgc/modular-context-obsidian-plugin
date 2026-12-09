/** Runda nocna (WP-NOC K.4, K0-65): „Stop turn” = Esc (operacja `keys`) do terminala hosta z caps `keys`.
 *  DockCore na atrapach: not-working, no-terminal (wiersz c:, host bez caps), busy (wysyłka w toku, świeży
 *  inputRev), sukces do właściwego hosta, odmowy hosta i pole canInterrupt. */
import test from "node:test";
import assert from "node:assert/strict";
import { HostRegistry } from "../hosts";
import { ProjectError } from "./agent-projects";
import { CapsHost, spawnRig } from "../testing/caps-host";
import { agent, transcript, VAULT } from "../testing/fixtures";

const Z = "dddddddd-1111-4222-8333-000000000004";
const working = { status: "working" as const, reason: null, lastActivityAt: 1, stateChangedAt: 1 };

function views(viewNo = 1) {
  return [{ viewNo, sessions: [
    { id: 1, pid: 101, cwd: VAULT, name: "busy one", tracker: working },
    { id: 2, pid: 102, cwd: VAULT, name: "quiet one" },
  ] }];
}

test("interrupt: Esc do właściwego hosta; canInterrupt tylko dla p: working z caps keys", async (t) => {
  const reg = new HostRegistry();
  const old = new CapsHost("obsidian:1:old", undefined, views());
  const keys = new CapsHost("obsidian:2:new", ["keys"], views(2));
  reg.add(old); reg.add(keys);
  const r = await spawnRig(t, { host: reg });
  const rows = r.core.listAgents();
  const by = (id: string) => rows.find((a) => a.id === id)!;
  assert.equal(by("p:0:1").group, "working");
  assert.equal(by("p:0:1").canInterrupt, false, "stary host bez caps");
  assert.equal(by("p:100:1").canInterrupt, true);
  assert.equal(by("p:100:2").canInterrupt, false, "nie pracuje");
  assert.deepEqual(await r.core.interruptAgent!("p:100:1", null), { ok: true, key: "esc" });
  assert.deepEqual(keys.keys, [{ termId: "obsidian:2:1", key: "esc" }]);
  assert.deepEqual(old.keys, []);
  assert.ok(r.logs.some(([e]) => e === "interrupt"));
});

test("interrupt: unknown-agent, not-working, no-terminal (c: i host bez caps), busy (sending, świeży inputRev), odmowy hosta", async (t) => {
  const host = new CapsHost("obsidian:1:aaa", ["keys"], views());
  const r = await spawnRig(t, { host, fx: {
    claude: [agent({ sessionId: Z, pid: 4001, status: "busy", state: "working", cwd: VAULT })],
    transcripts: { [Z]: transcript() },
  } });
  const fail = (id: string, status: number, error: string) =>
    assert.rejects(r.core.interruptAgent!(id, null), (e: unknown) => e instanceof ProjectError && e.status === status && e.body.error === error, `${id} ${error}`);
  await fail("p:9:9", 404, "unknown-agent");
  await fail("p:0:2", 409, "not-working");
  assert.equal(r.core.listAgents().find((a) => a.id === `c:${Z}`)?.group, "working");
  await fail(`c:${Z}`, 409, "no-terminal");
  // Wysyłka w toku na terminalu (fakt `sending`).
  (host as unknown as { locks: Map<string, unknown> }).locks.set("obsidian:1:1", { token: "t" });
  await fail("p:0:1", 409, "busy");
  (host as unknown as { locks: Map<string, unknown> }).locks.clear();
  // Człowiek pisał przed chwilą: inputRev rośnie między odczytami.
  r.core.listAgents();
  host.views[0].sessions[0].inputRev = 3;
  await fail("p:0:1", 409, "busy");
  r.tick(1600);
  host.keyResult = { ok: false, reason: "busy" };
  await fail("p:0:1", 409, "busy");
  host.keyResult = { ok: false, reason: "gone" };
  await fail("p:0:1", 409, "no-terminal");
  host.keyResult = { ok: false, reason: "write-failed" };
  await fail("p:0:1", 502, "host-error");
  host.keyResult = { ok: true };
  assert.deepEqual(await r.core.interruptAgent!("p:0:1", null), { ok: true, key: "esc" });
  const noCaps = await spawnRig(t, { host: new CapsHost("obsidian:1:bbb", ["spawn"], views()) });
  await assert.rejects(noCaps.core.interruptAgent!("p:0:1", null), (e: unknown) => e instanceof ProjectError && e.body.error === "no-terminal");
});
