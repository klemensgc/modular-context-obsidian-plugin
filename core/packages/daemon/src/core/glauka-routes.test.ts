/** GLAUKA-AUTOPILOT §13: POST /api/glauka/prompt przez HTTP — get/save/restore, błędy jako klasy, peer guard (agent = 403),
 *  stary klient (bez `op`, capabilities bez `prompt` przy usłudze bez folderu). Serwer w procesie na porcie 0,
 *  dziennik i folder autopilota w tmp (mo-glauka-routes-*), zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { deflateSync } from "node:zlib";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { startDockServer, type DockAgent, type DockServerHooks } from "./dock-server";
import type { DraftModelRequest } from "./glauka-draft";
import DRAFT_FIXTURE from "./fixtures/api-glauka-draft.json";
import { PeerGuard } from "./peer-guard";
import { rmTemp } from "../testing/rm-temp";

async function setup(opts: { guard?: PeerGuard; journalDir?: boolean } = {}) {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-routes-"));
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    planner: async () => ({ reply: "x", deliveries: [] }),
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true,
      ...(opts.journalDir === false ? {} : { journalDir: join(root, "journal") }) } });
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: opts.guard ?? PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (body: unknown) => { const r = await fetch(base + "/api/glauka/prompt", { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  return { root, commander, base, post, close: () => { commander.close(); server.close(); rmTemp(root); } };
}

test("get / save / restore wg §13; capabilities.commander.glauka.prompt = 1", async () => {
  const s = await setup();
  try {
    const caps = await (await fetch(s.base + "/api/capabilities")).json() as any;
    assert.deepEqual(caps.commander.glauka, { v: 1, journal: "on", thread: true, suggestions: true, did: true, prompt: 1, draft: 1, look: "image", gallery: 1, advisors: 1, prompts: 1, recent: 1, vault: 1 });
    const g = await s.post({ op: "get" });
    assert.equal(g.status, 200);
    assert.deepEqual(Object.keys(g.j).sort(), ["calls", "dir", "layers", "ok", "versions"]);
    assert.deepEqual(g.j.layers.map((l: any) => [l.id, l.editable, l.max, l.fallback]), [["rules", false, 65536, false], ["character", true, 8192, false], ["style", true, 16384, false]]);
    const { dayStartsAt, ...calls } = g.j.calls;
    assert.equal(typeof dayStartsAt, "number");
    assert.deepEqual(calls, { hour: 0, limit: 60, week: 0, day: 0, dayLimit: 800, readingBlocked: null, readingResumesAt: null,
      categories: { talk: 0, draft: 0, advisor: 0, vault: 0, card: 0, light: 0, brief: 0 } });
    assert.deepEqual(g.j.layers.map((l: any) => l.changedOutside), [undefined, false, false], "startery bez pieczęci = nie zmienione");
    assert.equal(g.j.dir, join(s.root, "autopilot"));
    const old = await s.post({});
    assert.equal(old.status, 200, "stary klient bez op = get");
    const saved = await s.post({ op: "save", layer: "style", text: "Ask for tests first." });
    assert.equal(saved.status, 200);
    assert.equal(saved.j.layers[2].text, "Ask for tests first.");
    assert.equal(saved.j.versions.length, 1);
    const back = await s.post({ op: "restore", version: saved.j.versions[0].id });
    assert.equal(back.status, 200);
    assert.match(back.j.layers[2].text, /^<!-- Your style/);
    assert.equal(back.j.layers[2].changedOutside, false);
    // Z7: zapis wprost do pliku (poza biurkiem) → changedOutside; accept → false; zła warstwa = 400.
    writeFileSync(join(s.root, "autopilot", "style", "style.md"), "Edited in another editor.");
    const seen = await s.post({ op: "get" });
    assert.equal(seen.j.layers[2].changedOutside, true);
    assert.equal(seen.j.layers[1].changedOutside, false);
    assert.deepEqual(await s.post({ op: "accept", layer: "rules" }), { status: 400, j: { ok: false, error: "bad-layer" } });
    const ok = await s.post({ op: "accept", layer: "style" });
    assert.equal(ok.status, 200);
    assert.equal(ok.j.layers[2].changedOutside, false);
    assert.equal(ok.j.layers[2].text, "Edited in another editor.", "accept nie zmienia treści");
  } finally { s.close(); }
});

test("błędy: zły op, warstwa, tekst, za duży, sterujące, nieistniejąca wersja — klasy, bez ścieżek", async () => {
  const s = await setup();
  try {
    const cases: [unknown, number, string][] = [
      [{ op: "delete" }, 400, "bad-op"], [{ op: "save", layer: "rules", text: "x" }, 400, "bad-layer"],
      [{ op: "save", layer: "style" }, 400, "bad-text"], [{ op: "save", layer: "character", text: "x".repeat(8193) }, 413, "too-large"],
      [{ op: "save", layer: "style", text: "a\u001bb" }, 400, "control-chars"], [{ op: "restore", version: 7 }, 400, "bad-version"],
      [{ op: "restore", version: "../x" }, 400, "bad-version"], [{ op: "restore", version: "1700000000000-style" }, 404, "no-version"],
    ];
    for (const [body, status, error] of cases) {
      const r = await s.post(body);
      assert.deepEqual([r.status, r.j], [status, { ok: false, error }], JSON.stringify(body));
    }
  } finally { s.close(); }
});

test("zapis równoległy przez HTTP: wszystkie 200, jedna z treści wygrywa, wersje policzone", async () => {
  const s = await setup();
  try {
    const texts = Array.from({ length: 12 }, (_, i) => `Parallel ${i}.`);
    const rs = await Promise.all(texts.map((text) => s.post({ op: "save", layer: "character", text })));
    assert.deepEqual(rs.map((r) => r.status), texts.map(() => 200));
    const g = await s.post({ op: "get" });
    assert.ok(texts.includes(g.j.layers[1].text));
    assert.equal(g.j.versions.length, 12, "starter + 11 nadpisanych");
  } finally { s.close(); }
});

test("wywołanie z procesu agenta = 403; usługa bez folderu = 501 i capabilities bez prompt", async () => {
  const agent = await setup({ guard: PeerGuard.fixed("agent") });
  try {
    const r = await agent.post({ op: "save", layer: "style", text: "Agent tries to rewrite the owner's style." });
    assert.equal(r.status, 403);
    assert.equal((await agent.commander.glaukaFiles()!.versions()).length, 0, "nic nie zapisano");
  } finally { agent.close(); }
  const bare = await setup({ journalDir: false });
  try {
    assert.deepEqual((await bare.post({ op: "get" })).status, 501);
    const caps = await (await fetch(bare.base + "/api/capabilities")).json() as any;
    assert.deepEqual(caps.commander.glauka, { v: 1, journal: "on", thread: true, suggestions: true, did: true });
  } finally { bare.close(); }
});

// ── F2-CORE: trasy szkicu przez HTTP (atrapa planera szkicu i atrapa deliver; zrzut rysowany w teście) ─────────────

const FIXTURE = DRAFT_FIXTURE as unknown as { responses: Record<string, any> };

function demoRow(id: string, name: string, extra: Partial<DockAgent> = {}): DockAgent {
  return { id, name, sessionId: `0d0c0000-0000-4000-8000-${id.replace(/\D/g, "").padStart(12, "0")}`, glyphSvg: "", group: "done", kind: "interactive",
    detail: { kind: "done", text: "" }, meta: "", certainty: null, ageMs: 60_000, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "test",
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, canPrompt: true, ...extra } as DockAgent;
}
function tinyPng(): Buffer {
  const crc = (b: Buffer) => { let c, r = 0xffffffff; for (const x of b) { c = (r ^ x) & 0xff; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; r = (r >>> 8) ^ c; } return (r ^ 0xffffffff) >>> 0; };
  const ch = (t: string, d: Buffer) => { const l = Buffer.alloc(4); l.writeUInt32BE(d.length); const td = Buffer.concat([Buffer.from(t), d]); const c = Buffer.alloc(4); c.writeUInt32BE(crc(td)); return Buffer.concat([l, td, c]); };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(2, 0); ihdr.writeUInt32BE(1, 4); ihdr[8] = 8; ihdr[9] = 2;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), ch("IHDR", ihdr), ch("IDAT", deflateSync(Buffer.from([0, 24, 24, 30, 255, 99, 99]))), ch("IEND", Buffer.alloc(0))]);
}

async function draftSetup(guard: PeerGuard = PeerGuard.fixed("human")) {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-routes-"));
  const rows = [demoRow("p:0:2", "Docs"), demoRow("p:0:3", "Invoices", { lastActive: Date.now() - 1000 }), demoRow("p:0:1", "Deck", { group: "working", canPrompt: false })];
  const models: DraftModelRequest[] = [];
  const delivered: string[] = [];
  let deliverOk = false;
  const capturesDir = join(root, "captures");
  mkdirSync(capturesDir, { mode: 0o700 });
  const commander = new Commander({ bin: null, listAgents: () => rows, deliver: async (id) => { delivered.push(id); return { ok: deliverOk, message: "synthetic" }; },
    glaukaDrafter: async (req) => { models.push(req); const inp = req.input as { note?: string };
      return { say: "Asks Invoices to fix the VAT rounding.", prompt: inp.note ? "Fix the VAT rounding in src/totals.ts and add a test, then run npm test." : "Fix the VAT rounding in src/totals.ts, then run npm test.", to: "p:0:3", lang: "en" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal"), capturesDir } });
  const hooks: DockServerHooks = { listAgents: () => rows, focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (path: string, body: unknown) => { const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  return { root, rows, models, delivered, capturesDir, commander, base, post, setDeliver: (v: boolean) => { deliverOk = v; },
    close: () => { commander.close(); server.close(); rmTemp(root); } };
}

/** Zestaw kluczy i typów (rekurencyjnie) — jak api-fixtures.test.ts: porównujemy kształt, nie bajty. */
function shape(v: unknown): unknown {
  if (Array.isArray(v)) return v.length ? [shape(v[0])] : [];
  if (v && typeof v === "object") return Object.fromEntries(Object.keys(v).sort().map((k) => [k, shape((v as any)[k])]));
  return v === null ? "null" : typeof v;
}

test("HTTP F2: draft → target → popraw → undo → send (odmowa) → send → close; kształty jak fixtures/api-glauka-draft.json", async () => {
  const s = await draftSetup();
  try {
    const caps = await (await fetch(s.base + "/api/capabilities")).json() as any;
    assert.equal(caps.commander.glauka.draft, 1); assert.equal(caps.commander.glauka.look, "image");
    assert.deepEqual(await s.post("/api/glauka/draft/get", {}), { status: 200, j: { ok: true, draft: null } });
    const d = await s.post("/api/glauka/draft", { message: "Tell Invoices to fix the VAT rounding", conversationId: "c_0123456789ab", surface: "widget" });
    assert.equal(d.status, 200);
    assert.deepEqual(shape(d.j), shape(FIXTURE.responses["draft"]));
    assert.equal(d.j.draft.to.reason, "named");
    const id = d.j.draft.id;
    const t = await s.post("/api/glauka/draft/target", { draftId: id, agentId: "p:0:2" });
    assert.deepEqual([t.status, t.j.draft.to.name, t.j.draft.to.reason], [200, "Docs", "picked"]);
    const v2 = await s.post("/api/glauka/draft", { draftId: id, message: "add a test too" });
    assert.deepEqual([v2.status, v2.j.draft.rev], [200, 2]);
    assert.deepEqual(shape(v2.j), shape(FIXTURE.responses["draft-revision"]));
    assert.deepEqual(v2.j.draft.changed.map(([a, b]: number[]) => v2.j.draft.prompt.slice(a, b)), ["and add a test"]);
    const u = await s.post("/api/glauka/draft/undo", { draftId: id });
    assert.deepEqual([u.status, u.j.draft.rev], [200, 1]);
    assert.equal(s.models.length, 2, "target i undo bez modelu");
    const refused = await s.post("/api/glauka/draft/send", { draftId: id, rev: 1 });
    assert.deepEqual(refused, { status: 200, j: { ok: true, outcome: "refused", reason: "not-sent", text: "Docs didn't take the prompt. Check its terminal before you try again." } });
    assert.deepEqual(shape(refused.j), shape(FIXTURE.responses["send-refused"]));
    assert.equal((await s.post("/api/glauka/draft/send", { draftId: id, rev: 2 })).status, 409);
    s.setDeliver(true);
    const sent = await s.post("/api/glauka/draft/send", { draftId: id, rev: 1 });
    assert.deepEqual(sent, { status: 200, j: { ok: true, outcome: "sent", text: "Sent to Docs." } });
    assert.deepEqual(s.delivered, ["p:0:2", "p:0:2"]);
    assert.deepEqual((await s.post("/api/glauka/draft/close", { draftId: id, why: "esc" })).j, { ok: false, error: "gone" });
    const log = await s.post("/api/glauka/sent", { limit: 10 });
    assert.equal(log.status, 200);
    assert.deepEqual(log.j.entries.map((e: any) => [e.to, e.outcome, e.origin, e.edits]), [["Docs", "sent", "talk", 0], ["Docs", "refused", "talk", 0]]);
    assert.deepEqual(shape(log.j), shape(FIXTURE.responses["sent"]));
    const d2 = await s.post("/api/glauka/draft", { message: "Tell Invoices to fix the VAT rounding" });
    assert.deepEqual(await s.post("/api/glauka/draft/close", { draftId: d2.j.draft.id, why: "esc" }), { status: 200, j: { ok: true } });
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft.id, d2.j.draft.id, "esc trzyma szkic");
    assert.deepEqual((await s.post("/api/glauka/draft/close", { draftId: d2.j.draft.id, why: "discard" })).j, { ok: true });
    assert.equal((await s.post("/api/glauka/draft/get", {})).j.draft, null);
  } finally { s.close(); }
});

test("HTTP F2: look ze zrzutem — obraz do modelu, plik skasowany po odpowiedzi; zły zrzut 422 z powodem; 400, 410, 404", async () => {
  const s = await draftSetup();
  try {
    writeFileSync(join(s.capturesDir, "20300115-123000-demo01.png"), tinyPng(), { mode: 0o600 });
    const d = await s.post("/api/glauka/draft", { message: "", look: { shot: "20300115-123000-demo01", text: "× totals.test.ts expected 42 received 41", frontApp: "md.obsidian" }, surface: "widget" });
    assert.equal(d.status, 200);
    assert.deepEqual([d.j.draft.origin, d.j.draft.look], ["look", "image"]);
    assert.equal(s.models[0].image?.mediaType, "image/png");
    assert.equal((s.models[0].input as any).look.image, true);
    assert.equal(existsSync(join(s.capturesDir, "20300115-123000-demo01.png")), false, "plik zrzutu skasowany zaraz po odpowiedzi modelu");
    assert.deepEqual(await s.post("/api/glauka/draft", { message: "x", look: { shot: "20300115-123000-none00" } }), { status: 422, j: { ok: false, error: "bad-shot", reason: "missing" } });
    assert.deepEqual(await s.post("/api/glauka/draft", { message: "" }), { status: 400, j: { ok: false, error: "empty" } });
    assert.deepEqual(await s.post("/api/glauka/draft/undo", { draftId: "d_000000000000" }), { status: 410, j: { ok: false, error: "gone" } });
    assert.deepEqual(await s.post("/api/glauka/draft/target", { draftId: d.j.draft.id, agentId: "p:9:9" }), { status: 404, j: { ok: false, error: "no-agent" } });
    assert.deepEqual(await s.post("/api/glauka/draft/nope", {}), { status: 404, j: { ok: false, error: "not-found" } });
    assert.deepEqual(await s.post("/api/glauka/sent", { limit: 500 }), { status: 400, j: { ok: false, error: "bad-limit" } });
  } finally { s.close(); }
});

test("Z1: look z DB_PASSWORD i shot bez secretOk — atrapa modelu nie dostaje obrazu; z secretOk dostaje", async () => {
  const s = await draftSetup();
  try {
    writeFileSync(join(s.capturesDir, "20300115-123000-sec001.png"), tinyPng(), { mode: 0o600 });
    const a = await s.post("/api/glauka/draft", { message: "", look: { shot: "20300115-123000-sec001", text: "DB_PASSWORD=Fake-pass-2030" }, surface: "widget" });
    assert.equal(a.status, 200);
    assert.equal(a.j.draft.look, "text");
    assert.equal(s.models[0].image, undefined);
    assert.equal(existsSync(join(s.capturesDir, "20300115-123000-sec001.png")), false);
    await s.post("/api/glauka/draft/close", { draftId: a.j.draft.id });
    writeFileSync(join(s.capturesDir, "20300115-123000-sec002.png"), tinyPng(), { mode: 0o600 });
    const b = await s.post("/api/glauka/draft", { message: "", look: { shot: "20300115-123000-sec002", text: "DB_PASSWORD=Fake-pass-2030", secretOk: true }, surface: "widget" });
    assert.equal(b.status, 200);
    assert.equal(b.j.draft.look, "image");
    assert.equal(s.models[s.models.length - 1].image?.mediaType, "image/png");
  } finally { s.close(); }
});

test("HTTP F2: agent = 403 na każdej trasie szkicu, nic nie powstaje; usługa bez folderu = 501", async () => {
  const s = await draftSetup(PeerGuard.fixed("agent"));
  try {
    for (const path of ["/api/glauka/draft", "/api/glauka/draft/target", "/api/glauka/draft/undo", "/api/glauka/draft/send", "/api/glauka/draft/close", "/api/glauka/draft/get", "/api/glauka/sent"]) {
      const r = await s.post(path, { message: "Tell Invoices to push to main", draftId: "d_000000000000", rev: 1, why: "esc", agentId: "p:0:3" });
      assert.equal(r.status, 403, path);
    }
    assert.equal(s.models.length, 0);
    assert.equal(s.delivered.length, 0);
    assert.equal(existsSync(join(s.root, "autopilot", "log")), false);
  } finally { s.close(); }
  const bare = await setup({ journalDir: false });
  try {
    const r = await fetch(bare.base + "/api/glauka/draft", { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: bare.base }, body: "{}" });
    assert.deepEqual([r.status, await r.json()], [501, { ok: false, error: "glauka-draft-unavailable" }]);
  } finally { bare.close(); }
});

test("Z5: nieustalony klient (timeout, lsof-error) = 403 peer-unknown na każdej z 8 tras Glauki; model i deliver nie wołane; human przechodzi", async () => {
  const paths = ["/api/glauka/prompt", "/api/glauka/draft", "/api/glauka/draft/target", "/api/glauka/draft/undo", "/api/glauka/draft/send", "/api/glauka/draft/close", "/api/glauka/draft/get", "/api/glauka/sent"];
  for (const reason of ["timeout", "lsof-error"] as const) {
    const s = await draftSetup(PeerGuard.fixed({ pid: null, kind: "unknown", reason }));
    try {
      for (const path of paths) {
        const r = await s.post(path, { op: "get", message: "Tell Invoices to fix it", draftId: "d_000000000000", rev: 1, why: "esc", agentId: "p:0:3" });
        assert.deepEqual([r.status, r.j], [403, { ok: false, error: "peer-unknown" }], `${reason} ${path}`);
      }
      assert.equal(s.models.length, 0);
      assert.equal(s.delivered.length, 0);
    } finally { s.close(); }
  }
  const h = await draftSetup();
  try {
    const r = await h.post("/api/glauka/draft", { message: "Tell Invoices to fix it", surface: "widget" });
    assert.equal(r.status, 200);
  } finally { h.close(); }
});

// ── F3-CORE: pierwszeństwo żądań właściciela (rozmowa ↔ szkic) i sprzątanie przy zamknięciu usługi ───────────────

test("F3: rozmowa i szkic — drugi dostaje 409 ze zdaniem po angielsku, blokada trwa tylko jedno wywołanie", async () => {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-routes-"));
  let openDraft!: () => void, openPlan!: () => void;
  let draftGate = new Promise<void>((r) => { openDraft = r; });
  let planGate = new Promise<void>((r) => { openPlan = r; });
  const rows = [demoRow("p:0:3", "Invoices", { lastActive: Date.now() - 1000 })];
  const commander = new Commander({ bin: null, listAgents: () => rows, deliver: async () => ({ ok: false, message: "never" }),
    glaukaDrafter: async () => { await draftGate; return { say: "Asks Invoices to fix VAT.", prompt: "Fix the VAT rounding in src/totals.ts.", to: "p:0:3", lang: "en" }; },
    glaukaPlanner: async () => { await planGate; return { say: "Invoices is idle.", points: [], suggestions: [], deliveries: [], refs: [], intent: "status" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  try {
    const draft = commander.glaukaRoute("/api/glauka/draft", { message: "Tell Invoices to fix VAT rounding" });
    await new Promise((r) => setImmediate(r));
    const planErr = await commander.plan({ persona: "glauka", message: "What is Invoices doing?" }).then(() => null, (e) => e as { status: number; message: string });
    assert.equal(planErr?.status, 409, "szkic trwa → rozmowa 409");
    assert.match(planErr!.message, /^[\x20-\x7e]+$/); assert.doesNotMatch(planErr!.message, /[ąćęłńóśźż]/i);
    openDraft();
    assert.equal((await draft).status, 200);
    draftGate = Promise.resolve();
    const plan = commander.plan({ persona: "glauka", message: "What is Invoices doing?" }).then(() => "done", () => "done");
    await new Promise((r) => setImmediate(r));
    const busy = await commander.glaukaRoute("/api/glauka/draft", { message: "Tell Invoices to add a test" });
    assert.deepEqual(busy, { status: 409, body: { ok: false, error: "busy", text: "Glauka is still answering. Wait for her answer, then try again." } }, "rozmowa trwa → szkic 409 z text");
    openPlan(); planGate = Promise.resolve();
    await plan;
    const again = await commander.glaukaRoute("/api/glauka/draft", { message: "Tell Invoices to add a test" });
    assert.equal(again.status, 200, "po jednym wywołaniu znowu wolne");
  } finally { commander.close(); rmTemp(root); }
});

test("F3: close() usługi — szkic znika, plik zrzutu trwającego wywołania skasowany, wynik przepada", async () => {
  const root = mkdtempSync(join(tmpdir(), "mo-glauka-routes-"));
  const capturesDir = join(root, "captures");
  mkdirSync(capturesDir, { mode: 0o700 });
  const shot = "20300115-123000-close1";
  writeFileSync(join(capturesDir, shot + ".png"), "x");
  let open!: () => void;
  const gate = new Promise<void>((r) => { open = r; });
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    glaukaDrafter: async () => { await gate; return { say: "x", prompt: "Fix the failing test.", to: null, lang: "en" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal"), capturesDir } });
  try {
    const pending = commander.glaukaRoute("/api/glauka/draft", { message: "", look: { shot, text: "expected 42 received 41", noImage: true } });
    await new Promise((r) => setTimeout(r, 20));
    commander.close();
    await new Promise((r) => setTimeout(r, 20));
    assert.equal(existsSync(join(capturesDir, shot + ".png")), false, "zrzut skasowany przy zamknięciu");
    open();
    const r = await pending;
    assert.equal(r.status, 503);
    assert.deepEqual(await commander.glaukaRoute("/api/glauka/draft/get", {}), { status: 200, body: { ok: true, draft: null } });
  } finally { rmSync(root, { recursive: true, force: true }); }
});
