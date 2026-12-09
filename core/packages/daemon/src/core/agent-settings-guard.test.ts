/** `POST /api/settings` i wołający z agentem: agent zmienia aplikację wyłącznie poleceniem `modularos`, więc tutaj
 *  dostaje 403 `agent-caller` przy każdym kluczu, także kosmetycznym, i nic nie zostaje zapisane. Człowiek bez zmian;
 *  nieustalony wołający jak dotąd (odmowa tylko przy kanale Terminal.app i wyłączeniu dziennika Glauki). `GET
 *  /api/settings` nie niesie danych osobowych i zostaje bez guardu. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, DOCK_SETTINGS_DEFAULTS, type DockServerHooks } from "./dock-server";
import { PeerGuard, type PeerInfo } from "./peer-guard";
import { SessionStore } from "../session-store";

async function serve(t: { after(fn: () => void): void }, peer: PeerInfo["kind"] | PeerInfo) {
  const writes: unknown[] = [];
  const hooks: DockServerHooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    settings: () => DOCK_SETTINGS_DEFAULTS,
    setSettings: async (p) => { writes.push(p); return { ...DOCK_SETTINGS_DEFAULTS, ...(p as object) } as never; },
  };
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed(peer) });
  t.after(() => server.close());
  const post = async (body: unknown) => {
    const r = await fetch(`http://127.0.0.1:${server.port}/api/settings`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" }, body: JSON.stringify(body) });
    return { status: r.status, body: await r.json() as any };
  };
  const get = async () => { const r = await fetch(`http://127.0.0.1:${server.port}/api/settings`); return { status: r.status, body: await r.json() as any }; };
  return { post, get, writes };
}

/** Wołający z agentem tak, jak go daje identyfikacja lsof: nazwany proces agenta w łańcuchu. */
const CLAUDE: PeerInfo = { pid: 4242, kind: "agent", agent: "claude", agentSid: null, chain: [4242, 4200, 1] };
const CODEX: PeerInfo = { pid: 4343, kind: "agent", agent: "codex", agentSid: null, chain: [4343, 4300, 1] };

test("agent: 403 agent-caller przy kluczu kosmetycznym i przy każdym innym; nic nie zapisane", async (t) => {
  for (const peer of [CLAUDE, CODEX]) {
    const s = await serve(t, peer);
    for (const body of [{ theme: "light" }, { accent: "#4f8cff" }, { notify: false }, { alarmSound: true }, { terminalAppSend: true }, { list: { sort: "state" } },
      { terminalAppSend: false }, { glauka: { journal: true } }]) {
      assert.deepEqual(await s.post(body), { status: 403, body: { ok: false, error: "agent-caller" } }, JSON.stringify(body));
    }
    assert.deepEqual(s.writes, []);
  }
});

test("człowiek zmienia ustawienia jak dotąd; nieustalony wołający zmienia kosmetykę, ale nie otwiera kanału Terminal.app", async (t) => {
  const human = await serve(t, "human");
  assert.equal((await human.post({ theme: "light" })).status, 200);
  assert.equal((await human.post({ terminalAppSend: true })).status, 200);
  assert.equal(human.writes.length, 2);
  const unknown = await serve(t, { pid: null, kind: "unknown", reason: "no-match" });
  assert.equal((await unknown.post({ theme: "light" })).status, 200);
  assert.deepEqual(await unknown.post({ terminalAppSend: true }), { status: 403, body: { ok: false, error: "peer-unknown" } });
  assert.equal(unknown.writes.length, 1);
});

test("GET /api/settings nie niesie danych osobowych (imienia, folderów, kluczy), więc zostaje bez guardu", async (t) => {
  const s = await serve(t, CLAUDE);
  const r = await s.get();
  assert.equal(r.status, 200);
  assert.deepEqual(Object.keys(r.body).sort(), ["master", "ok", "settings"]);
  assert.deepEqual(Object.keys(r.body.settings).sort(), Object.keys(DOCK_SETTINGS_DEFAULTS).sort());
});
