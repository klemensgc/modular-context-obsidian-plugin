/** /api/archive i /api/unarchive mają ten sam strażnik co /api/dismiss: agent nie ukrywa ani nie przywraca cudzych
 *  wierszy. Serwer tablicy na porcie 0, PeerGuard.fixed(...) ustala rodzaj wołającego. */
import test from "node:test";
import assert from "node:assert/strict";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { ARCHIVE_GUARDED_ROUTES, GUARDED_ROUTES, PeerGuard } from "./peer-guard";
import { SessionStore } from "../session-store";

const H = { "Content-Type": "application/json", "X-MC-Dock": "1" };

async function rig(t: { after(fn: () => unknown): void }, kind: "agent" | "human") {
  const calls: string[] = [];
  const hooks = {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new SessionStore(),
    dismissAgent: async (id: string) => { calls.push(`dismiss ${id}`); return { id, sessionId: null } as any; },
    archiveAgent: async (id: string) => { calls.push(`archive ${id}`); return true; },
    unarchiveAgents: async (id?: string) => { calls.push(`unarchive ${id ?? "*"}`); return id ? [id] : []; },
  } as unknown as DockServerHooks;
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed(kind) });
  t.after(() => server.close());
  const post = async (p: string, b: unknown) => {
    const r = await fetch(`http://127.0.0.1:${server.port}${p}`, { method: "POST", headers: H, body: JSON.stringify(b) });
    return { status: r.status, body: await r.json() as any };
  };
  return { calls, post };
}

test("archive routes are on the guarded list", () => {
  for (const r of ARCHIVE_GUARDED_ROUTES) assert.ok(GUARDED_ROUTES.has(r), r);
});

test("an agent caller cannot archive or restore rows (same as /api/dismiss)", async (t) => {
  const { calls, post } = await rig(t, "agent");
  assert.equal((await post("/api/dismiss", { id: "p:0:1" })).status, 403, "baseline: dismiss from an agent = 403");
  const archive = await post("/api/archive", { id: "p:0:1" });
  const one = await post("/api/unarchive", { id: "p:0:1" });
  const all = await post("/api/unarchive", {});
  assert.deepEqual([archive.status, archive.body.error], [403, "agent-caller"]);
  assert.deepEqual([one.status, one.body.error], [403, "agent-caller"]);
  assert.deepEqual([all.status, all.body.error], [403, "agent-caller"]);
  assert.deepEqual(calls, [], "a refused call runs nothing");
});

test("a human caller still archives and restores", async (t) => {
  const { calls, post } = await rig(t, "human");
  assert.equal((await post("/api/archive", { id: "p:0:1" })).status, 200);
  const one = await post("/api/unarchive", { id: "p:0:1" });
  assert.deepEqual([one.status, one.body.restored], [200, ["p:0:1"]]);
  assert.equal((await post("/api/unarchive", {})).status, 200);
  assert.deepEqual(calls, ["archive p:0:1", "unarchive p:0:1", "unarchive *"]);
});
