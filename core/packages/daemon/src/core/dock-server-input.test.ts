/** Krok 11: trasy kanału „wpisz do terminala" na serwerze tablicy — POST /api/terminal/send,
 *  GET /api/input/<id>, sekcje `input` w /api/capabilities i /api/health oraz włączenie kanału
 *  Terminal.app w /api/settings (tylko klient-człowiek). Zabezpieczenia jak inne POST /api/*. */
import test from "node:test";
import assert from "node:assert/strict";
import { request } from "node:http";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import type { InputResult, InputStatus } from "../input-service";

const SID = "aaaaaaaa-1111-4222-8333-000000000001";
const JSON_HEADERS = { "Content-Type": "application/json", "X-MC-Dock": "1" };

function hooks(extra: Partial<DockServerHooks> = {}): DockServerHooks {
  return {
    listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, ...extra,
  };
}

function status(id: string, over: Partial<InputStatus> = {}): InputStatus {
  return { ok: true, id, sid: SID, agent: "claude", phase: "idle", phaseSrc: "hook", ready: true, reason: null,
    target: "terminal-app", rev: "3-0-0", screen: "unchecked", ...over };
}

async function setup(t: { after(fn: () => void): void }, extra: Partial<DockServerHooks> = {}, guard = PeerGuard.fixed("human")) {
  const server = await startDockServer(0, hooks(extra), { peerGuard: guard });
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.port}`;
  const post = (path: string, body: unknown, headers: Record<string, string> = JSON_HEADERS) =>
    fetch(base + path, { method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body) });
  return { server, base, post };
}

/** Surowe żądanie (fetch nie pozwala ustawić dowolnego Host/Origin). */
function raw(port: number, method: string, path: string, headers: Record<string, string>, body = ""): Promise<number> {
  return new Promise((resolve, reject) => {
    const req = request({ host: "127.0.0.1", port, method, path, headers: { ...headers, "Content-Length": Buffer.byteLength(body) } }, (res) => {
      res.resume();
      res.on("end", () => resolve(res.statusCode ?? 0));
    });
    req.on("error", reject);
    req.end(body);
  });
}

test("POST /api/terminal/send: walidacja pól (400), brak hooka (501), nieznany cel (404), wynik InputService (200)", async (t) => {
  const calls: { body: unknown; peer: unknown }[] = [];
  let next: InputResult = { outcome: "sent", requestId: "r1", target: "terminal-app", rev: "1-0-0" };
  const { post } = await setup(t, {
    terminalSend: async (body, peer) => { calls.push({ body, peer }); return next; },
  });
  for (const [body, error] of [
    [{ id: "x", text: "hej" }, "bad id"],
    [{ id: `c:${SID}`, text: "" }, "bad text"],
    [{ id: `c:${SID}`, text: 5 }, "bad text"],
    [{ id: `c:${SID}`, text: "a".repeat(8001) }, "bad text"],
    [{ id: `c:${SID}`, text: "hej", mode: "nudge" }, "bad mode"],
    [{ id: `c:${SID}`, text: "hej", rev: "abc" }, "bad rev"],
    [{ id: `c:${SID}`, text: "hej", rev: 7 }, "bad rev"],
  ] as const) {
    const r = await post("/api/terminal/send", body);
    assert.equal(r.status, 400, JSON.stringify(body));
    assert.deepEqual(await r.json(), { ok: false, error });
  }
  assert.equal(calls.length, 0, "błędne ciało nie dociera do InputService");
  // Goły UUID, domyślny tryb line, rev przekazany; peer z guardu.
  const ok = await post("/api/terminal/send", { id: SID, text: "Odpowiedz jednym słowem: ok", rev: "1-0-0" });
  assert.equal(ok.status, 200);
  assert.deepEqual(await ok.json(), { ok: true, outcome: "sent", requestId: "r1", target: "terminal-app", rev: "1-0-0" });
  assert.deepEqual(calls[0].body, { id: SID, text: "Odpowiedz jednym słowem: ok", mode: "line", rev: "1-0-0" });
  assert.equal((calls[0].peer as { kind: string }).kind, "human");
  next = { outcome: "refused", reason: "rate-limited", requestId: "r2", retryAfterMs: 4000, target: "terminal-app" };
  const limited = await post("/api/terminal/send", { id: `c:${SID}`, text: "hej", mode: "commander" });
  assert.equal(limited.status, 200);
  assert.deepEqual(await limited.json(), { ok: false, outcome: "refused", reason: "rate-limited", requestId: "r2", retryAfterMs: 4000, target: "terminal-app" });
  next = { outcome: "refused", reason: "unknown-target", requestId: "r3" };
  const unknown = await post("/api/terminal/send", { id: "p:9:9", text: "hej" });
  assert.equal(unknown.status, 404);
  assert.deepEqual(await unknown.json(), { ok: false, outcome: "refused", reason: "unknown-target", requestId: "r3" });
});

test("POST /api/terminal/send: 501 bez InputService; 413 za duże ciało; 400 zły JSON", async (t) => {
  const { post } = await setup(t);
  assert.equal((await post("/api/terminal/send", { id: SID, text: "hej" })).status, 501);
  assert.equal((await post("/api/terminal/send", JSON.stringify({ id: SID, text: "x".repeat(600 * 1024) }))).status, 413);
  assert.equal((await post("/api/terminal/send", "{nie json")).status, 400);
});

test("POST /api/terminal/send: bez X-MC-Dock, obcy Origin, cross-site, zły Host → 403 i nic nie wysłane", async (t) => {
  let sends = 0;
  const { server, post } = await setup(t, { terminalSend: async () => { sends++; return { outcome: "sent", requestId: "r" }; } });
  const body = JSON.stringify({ id: SID, text: "hej" });
  assert.equal((await post("/api/terminal/send", body, { "Content-Type": "application/json" })).status, 403);
  assert.equal((await post("/api/terminal/send", body, { "X-MC-Dock": "1", "Content-Type": "text/plain" })).status, 403);
  const host = `127.0.0.1:${server.port}`;
  const base = { Host: host, "Content-Type": "application/json", "X-MC-Dock": "1" };
  assert.equal(await raw(server.port, "POST", "/api/terminal/send", { ...base, Origin: "http://evil.example" }, body), 403);
  assert.equal(await raw(server.port, "POST", "/api/terminal/send", { ...base, "Sec-Fetch-Site": "cross-site" }, body), 403);
  assert.equal(await raw(server.port, "POST", "/api/terminal/send", { ...base, Host: "evil.example:1" }, body), 403);
  assert.equal(await raw(server.port, "POST", "/api/terminal/send", { ...base, Host: `127.0.0.1:${server.port + 1}` }, body), 403);
  assert.equal(sends, 0);
  // Ta sama strona (Origin = host) przechodzi.
  assert.equal(await raw(server.port, "POST", "/api/terminal/send", { ...base, Origin: `http://${host}` }, body), 200);
  assert.equal(sends, 1);
});

test("GET /api/input/<id>: dekodowanie id, 400/404/501, bez efektów ubocznych", async (t) => {
  const asked: string[] = [];
  const { base } = await setup(t, {
    inputStatus: (id) => { asked.push(id); return id.endsWith("000000000001") ? status(id) : null; },
  });
  const get = (path: string) => fetch(base + path);
  const enc = await get(`/api/input/${encodeURIComponent(`c:${SID}`)}`);
  assert.equal(enc.status, 200);
  assert.deepEqual(await enc.json(), status(`c:${SID}`));
  assert.equal((await get(`/api/input/c:${SID}`)).status, 200);
  assert.equal((await get(`/api/input/${SID}`)).status, 200);
  assert.equal((await get("/api/input/p:1:2")).status, 404);
  for (const bad of ["%E0%A4%A", "..%2Fsettings", "c%3A..%2F..", "", "c:" + "z".repeat(200), "p:1:2%0A"]) {
    assert.equal((await get(`/api/input/${bad}`)).status, 400, bad);
  }
  assert.deepEqual(asked, [`c:${SID}`, `c:${SID}`, SID, "p:1:2"], "błędne id nie docierają do InputService");
  const { base: bare } = await setup(t);
  assert.equal((await fetch(`${bare}/api/input/${SID}`)).status, 501);
});

test("/api/capabilities i /api/health: sekcja input tylko z InputService; wyjątek w inputInfo → null", async (t) => {
  const caps = { protocol: 1, terminalSend: true, terminalApp: false, codex: "unsupported" };
  const stats = { sent: 2, refused: 1, typedNotSubmitted: 0, confirmed: 1, unconfirmed: 0, auditErrors: 0 };
  const { base } = await setup(t, { inputInfo: () => ({ capabilities: caps, stats }) });
  assert.deepEqual((await (await fetch(`${base}/api/capabilities`)).json()).input, caps);
  assert.deepEqual((await (await fetch(`${base}/api/health`)).json()).input, stats);
  const { base: bare } = await setup(t);
  assert.equal("input" in (await (await fetch(`${bare}/api/capabilities`)).json()), false);
  assert.equal("input" in (await (await fetch(`${bare}/api/health`)).json()), false);
  const { base: broken } = await setup(t, { inputInfo: () => { throw new Error("x"); } });
  assert.equal((await (await fetch(`${broken}/api/capabilities`)).json()).input, null);
});

test("/api/settings: terminalAppSend:true tylko od człowieka (unknown → 403); agent → 403 agent-caller przy każdym kluczu", async (t) => {
  const patches: unknown[] = [];
  const setSettings = async (p: unknown) => { patches.push(p); return {} as any; };
  // Agent zmienia aplikację wyłącznie poleceniem `modularos`: wołający z agentem w łańcuchu dostaje 403 przy każdym kluczu.
  for (const agent of ["claude", "codex"] as const) {
    const { post } = await setup(t, { setSettings }, PeerGuard.fixed({ pid: 4242, kind: "agent", agent }));
    for (const body of [{ terminalAppSend: true }, { terminalAppSend: false }, { theme: "light" }]) {
      const r = await post("/api/settings", body);
      assert.deepEqual([r.status, (await r.json()).error], [403, "agent-caller"], `${agent} ${JSON.stringify(body)}`);
    }
  }
  for (const [kind, expect] of [["unknown", 403], ["human", 200]] as const) {
    const guard = kind === "unknown" ? PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" }) : PeerGuard.fixed(kind);
    const { post } = await setup(t, { setSettings }, guard);
    const on = await post("/api/settings", { terminalAppSend: true });
    assert.equal(on.status, expect, kind);
    if (expect === 403) assert.equal((await on.json()).error, "peer-unknown");
    // Wyłączenie kanału i zwykłe ustawienia nie pytają guardu.
    assert.equal((await post("/api/settings", { terminalAppSend: false })).status, 200, kind);
    assert.equal((await post("/api/settings", { theme: "light" })).status, 200, kind);
  }
  const { post } = await setup(t, { setSettings });
  assert.equal((await post("/api/settings", { terminalAppSend: "tak" })).status, 400);
  assert.deepEqual(patches, [
    { terminalAppSend: false }, { theme: "light" },
    { terminalAppSend: true }, { terminalAppSend: false }, { theme: "light" },
  ]);
});
