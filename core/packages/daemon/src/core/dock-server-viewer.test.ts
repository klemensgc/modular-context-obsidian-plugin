/** Krok 2: odczyt monitorujący (?monitor=1), jawny lease widza, handshake/health.
 *  S0: lease widza nie warunkuje decyzji — hook czeka zawsze (okno jest też w terminalu agenta). */
import test from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";

const SID = "abcdef12-3456-7890-abcd-ef1234567890";
// 200 ms dawało fałszywe porażki (c) przy równoległych plikach testów pod obciążeniem CPU:
// odnowienie co LEASE/3 spóźniało się o >LEASE i lease wygasał przed asercją. Zapas 3×.
const LEASE = 600;
const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };

function hookInput() {
  return { bridge_request_id: randomUUID(), bridge_sent_at: Date.now(), hook_event_name: "PermissionRequest",
    session_id: SID, tool_name: "Bash", tool_use_id: randomUUID(), tool_input: { command: "npm test" } };
}
function hooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra };
}
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
async function pollUntil(check: () => boolean | Promise<boolean>, ms = 2000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await check()) return; await sleep(5); }
  assert.fail("warunek nie spełniony w czasie");
}

async function setup(t: { after(fn: () => void): void }, extra: Partial<DockServerHooks> = {}, options: { viewerTimeoutMs?: number } = {}) {
  const server = await startDockServer(0, hooks(extra), { viewerTimeoutMs: LEASE, peerGuard: PeerGuard.fixed("human"), ...options });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const get = async (path: string) => (await fetch(base + path)).json() as Promise<any>;
  const post = (path: string, body: unknown, headers: Record<string, string> = JSON_HEADERS) =>
    fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) });
  /** Hook z zegarem: settled = ms od wysłania do odpowiedzi. */
  const hook = () => {
    const started = Date.now();
    const state: { output?: unknown; ms?: number } = {};
    const done = post("/api/hooks/request", hookInput()).then(async (r) => {
      state.output = await r.json(); state.ms = Date.now() - started; return state;
    });
    return { done, state };
  };
  const health = () => get("/api/health");
  return { server, base, get, post, hook, health };
}

test("(a) GET /api/agents?monitor=1 nie odnawia lease, a hook i tak czeka (S0: zawsze trzymany)", async (t) => {
  const { server, get, post, hook, health } = await setup(t);
  const snap = await get("/api/agents?monitor=1");
  assert.equal(snap.monitorOnly, true);
  assert.equal(typeof snap.serverInstanceId, "string");
  for (const key of ["now", "build", "master", "agents", "net", "owner", "judge", "hidden", "settings", "commander", "settled"]) assert.ok(key in snap, key);
  const { done, state } = hook();
  await pollUntil(() => server.hasPending(SID));
  await sleep(LEASE + 100);
  assert.equal(state.output, undefined, "bez widza hook nadal czeka");
  assert.deepEqual((await health()).viewers, { legacyActive: false, explicit: 0 });
  // Odpowiedź bez żadnego lease (kliknięcie po powrocie do tablicy) działa.
  const requestId = (await get("/api/agents?monitor=1")).agents[0].request.id;
  assert.equal((await post("/api/respond", { id: `c:${SID}`, requestId, action: "deny" })).status, 200);
  assert.equal(((await done).output as any).hookSpecificOutput.decision.behavior, "deny");
});

test("(b) zwykły GET /api/agents trzyma hook, a POST /api/respond go rozstrzyga", async (t) => {
  const { server, get, post, hook } = await setup(t);
  const legacy = await get("/api/agents");
  assert.equal(legacy.monitorOnly, false);
  const { done, state } = hook();
  let requestId = "";
  await pollUntil(async () => { requestId = (await get("/api/agents")).agents[0]?.request?.id ?? ""; return !!requestId; });
  assert.equal(state.output, undefined);
  assert.equal(server.hasPending(SID), true);
  const decision = await post("/api/respond", { id: `c:${SID}`, requestId, action: "allow" });
  assert.equal(decision.status, 200);
  const r = await done;
  assert.equal((r.output as any).hookSpecificOutput.decision.behavior, "allow");
});

test("(c) jawny lease: ready:true/false liczy widzów, ale ani ready:false, ani wygaśnięcie nie zwalniają decyzji", async (t) => {
  const { server, post, hook, health } = await setup(t);
  const A = "viewer-A-" + "a".repeat(16), B = "viewer-B-" + "b".repeat(16);
  const ok = await post("/api/viewer", { viewerId: A, ready: true });
  assert.equal(ok.status, 200);
  assert.deepEqual(await ok.json(), { ok: true, leaseMs: LEASE });
  assert.equal((await post("/api/viewer", { viewerId: B, ready: true })).status, 200);
  assert.equal((await health()).viewers.explicit, 2);
  const { state } = hook();
  await pollUntil(() => server.hasPending(SID));
  assert.equal((await post("/api/viewer", { viewerId: A, ready: false })).status, 200);
  assert.equal((await health()).viewers.explicit, 1);
  assert.equal((await post("/api/viewer", { viewerId: B, ready: false })).status, 200);
  assert.equal((await health()).viewers.explicit, 0);
  await sleep(LEASE + 100);
  assert.equal(server.hasPending(SID), true, "utrata widzów nie zwalnia");
  assert.equal(state.output, undefined);
  // Nowy widz widzi starą decyzję (nie przepada przy powrocie).
  await post("/api/viewer", { viewerId: A, ready: true });
  assert.equal(server.hasPending(SID), true);
});

test("(d) /api/capabilities i /api/health nie odnawiają lease i mają oczekiwany kształt", async (t) => {
  const { server, get, hook } = await setup(t);
  const caps = await get("/api/capabilities");
  assert.equal(caps.ok, true);
  assert.equal(caps.protocol, 1);
  assert.equal(caps.mode, "embedded");
  assert.deepEqual(caps.controlBridge, { protocol: 1, monitorOnly: true, explicitViewer: true, leaseMs: LEASE, respond: true, terminalDialogs: true });
  // `bridge` to alias kanonicznego `controlBridge` (do usunięcia po migracji adaptera).
  assert.deepEqual(caps.bridge, caps.controlBridge);
  // K0-22d: domyślne zdolności bez planera = typowane `defaultCommanderCapabilities()` z commander.ts
  // (`transcriptionWav: false`, `voice.backend: "off"` — bez planera nikt nie transkrybuje).
  assert.deepEqual(caps.commander, { name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, transcriptionWav: false,
    maxMessageChars: 4000, maxTargets: 8, voice: { backend: "off", language: "pl" } });
  const h = await get("/api/health");
  assert.equal(h.ok, true);
  assert.equal(typeof h.build, "string");
  assert.deepEqual(h.viewers, { legacyActive: false, explicit: 0 });
  assert.equal(h.pending, 0);
  assert.ok(typeof h.uptimeMs === "number" && h.uptimeMs >= 0);
  assert.equal((await get("/api/health")).viewers.legacyActive, false, "health nie jest widzem");
  // Health widzi legacy widza i kolejkę.
  await get("/api/agents");
  const held = hook();
  await pollUntil(() => server.hasPending(SID));
  const h2 = await get("/api/health");
  assert.equal(h2.viewers.legacyActive, true);
  assert.equal(h2.pending, 1);
  server.close();
  assert.deepEqual((await held.done).output, {}, "zamknięcie serwera = brak decyzji, nigdy zgoda");
});

test("(e) serverInstanceId jest jeden w /api/agents, /api/capabilities, /api/health i różny między instancjami", async (t) => {
  const one = await setup(t);
  const two = await setup(t);
  const ids = [(await one.get("/api/agents?monitor=1")).serverInstanceId, (await one.get("/api/agents")).serverInstanceId,
    (await one.get("/api/capabilities")).serverInstanceId, (await one.get("/api/health")).serverInstanceId];
  assert.match(ids[0], /^[0-9a-f-]{36}$/);
  assert.equal(new Set(ids).size, 1);
  assert.notEqual((await two.get("/api/capabilities")).serverInstanceId, ids[0]);
});

test("(f) S0: nieobecność właściciela (ownerIdleMs) nie zwalnia decyzji", async (t) => {
  const { server, hook } = await setup(t, { ownerIdleMs: () => 999_999 });
  const { state } = hook();
  await pollUntil(() => server.hasPending(SID));
  await sleep(LEASE + 100);
  assert.equal(server.hasPending(SID), true);
  assert.equal(state.output, undefined);
});

test("(g) walidacja POST /api/viewer i guardy", async (t) => {
  const { base, post, health } = await setup(t);
  for (const viewerId of ["short", "x".repeat(129), "zle znaki!!!!!!!!!!", "ąęśćżźńół1234567890", 12345678901234567, null]) {
    assert.equal((await post("/api/viewer", { viewerId, ready: true })).status, 400, String(viewerId));
  }
  assert.equal((await post("/api/viewer", { viewerId: randomUUID(), ready: "yes" })).status, 400);
  assert.equal((await post("/api/viewer", { viewerId: randomUUID(), ready: true }, { "Content-Type": "application/json" })).status, 403);
  assert.equal((await post("/api/viewer", { viewerId: randomUUID(), ready: true }, { ...JSON_HEADERS, Origin: "https://evil.example" })).status, 403);
  assert.equal((await fetch(base + "/api/capabilities", { headers: { Origin: "https://evil.example" } })).status, 403);
  assert.equal((await fetch(base + "/api/health", { headers: { "Sec-Fetch-Site": "cross-site" } })).status, 403);
  assert.equal((await post("/api/viewer", { viewerId: "a".repeat(64), ready: true }, { ...JSON_HEADERS, Origin: base })).status, 200);
  assert.equal((await post("/api/viewer", { viewerId: "b".repeat(128), ready: true })).status, 200);
  // Mapa jest ograniczona do 32 widzów (najstarszy wypada).
  for (let i = 0; i < 40; i++) await post("/api/viewer", { viewerId: `viewer-${String(i).padStart(12, "0")}`, ready: true });
  assert.equal((await health()).viewers.explicit, 32);
});

test("krok 12: DockServerHandle.viewerActive — legacy GET i jawny lease włączają, monitor=1 nie, wygaśnięcie wyłącza", async (t) => {
  const { server, get, post } = await setup(t);
  assert.equal(server.viewerActive?.(), false);
  await get("/api/agents?monitor=1");
  assert.equal(server.viewerActive?.(), false, "monitor nie jest widzem");
  await get("/api/agents");
  assert.equal(server.viewerActive?.(), true);
  await sleep(LEASE + 50);
  assert.equal(server.viewerActive?.(), false);
  await post("/api/viewer", { viewerId: "viewer-notify-" + "b".repeat(16), ready: true });
  assert.equal(server.viewerActive?.(), true);
  await post("/api/viewer", { viewerId: "viewer-notify-" + "b".repeat(16), ready: false });
  assert.equal(server.viewerActive?.(), false);
});
