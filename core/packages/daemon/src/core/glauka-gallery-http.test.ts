/** Agent Gallery 1B przez HTTP: `/api/glauka/advisors`, `/advisors/context`, `/advisor/ask`, pole `advice` w
 *  `/api/glauka/draft`. Strażnik (agent = 403 `agent-caller`, klient nieustalony = 403 `peer-unknown`), limit wywołań 429
 *  na wspólnym liczniku, capabilities. Serwer w procesie na porcie 0, zmyślony dom w tmp, atrapa modelu, zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import type { AdvisorModelRequest } from "./glauka-advisor-ask";
import { rmTemp } from "../testing/rm-temp";

const OPINION = { say: "Ship one form.", opinion: "Two forms split attention.", questions: ["Who needs it?", "What if it goes?", "Which number moves?"], cut: "Drop the second form.", lang: "en" };

async function setup(guard: PeerGuard = PeerGuard.fixed("human")) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "mo-galeria-http-")));
  const home = join(root, "home"); mkdirSync(home);
  const asks: AdvisorModelRequest[] = [];
  const drafts: Record<string, any>[] = [];
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    planner: async () => ({ reply: "x", deliveries: [] }), galleryHome: home,
    glaukaAdvisor: async (req) => { asks.push(req); return OPINION; },
    glaukaDrafter: async (req) => { drafts.push(req.input as Record<string, any>); return { say: "Draft from advice.", prompt: "Remove the second form on the landing.", to: null, lang: "en" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (path: string, body: unknown) => { const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  return { root, home, dir: join(root, "autopilot"), asks, drafts, base, post, close: () => { commander.close(); server.close(); rmTemp(root); } };
}

test("capabilities + list + save + enable + select + context + ask (calls) + advice → szkic z via", async () => {
  const s = await setup();
  try {
    const caps = await (await fetch(s.base + "/api/capabilities")).json() as any;
    assert.equal(caps.commander.glauka.gallery, 1); assert.equal(caps.commander.glauka.advisors, 1);
    const l = await s.post("/api/glauka/advisors", { op: "list" });
    assert.equal(l.status, 200);
    assert.deepEqual(l.j.advisors.map((a: any) => [a.id, a.enabled]), [["glauka", true], ["first-principles", true], ["understanding", true], ["offer", true], ["leverage", true]]);
    assert.equal(l.j.dir, s.dir);
    writeFileSync(join(s.home, "brief.md"), "Landing has two forms.");
    mkdirSync(join(s.home, ".ssh")); writeFileSync(join(s.home, "app.env"), "x"); writeFileSync(join(s.home, ".env"), "x");
    symlinkSync("/etc/hosts", join(s.home, "hosts.md"));
    const saved = await s.post("/api/glauka/advisors", { op: "save", name: "Landing critic", perspective: "Reads the page as a stranger.", color: "clay",
      prompt: "You read pages as a stranger.", vault: false, recent: false, paths: ["~/brief.md", "~/.ssh", "~/.env", "~/hosts.md"] });
    assert.equal(saved.status, 200); assert.equal(saved.j.advisor.id, "landing-critic");
    // ścieżka dopisana w pliku poza trasą: nieczytana, doradca wstrzymany
    const f = join(s.dir, "characters", "landing-critic", "persona.md");
    writeFileSync(f, readFileSync(f, "utf8").replace("context:\n", "context:\n  - ~/later.md\n"));
    writeFileSync(join(s.home, "later.md"), "later");
    const ctx = await s.post("/api/glauka/advisors/context", { id: "landing-critic" });
    assert.equal(ctx.status, 200);
    assert.deepEqual(ctx.j.report.files.map((x: any) => [x.path, x.chars, x.clipped]), [[join(s.home, "brief.md"), 22, false]]);
    assert.deepEqual(ctx.j.report.skipped.map((x: any) => x.why), ["unconfirmed", "denied", "denied", "symlink"]);
    assert.equal((await s.post("/api/glauka/advisors", { op: "enable", id: "landing-critic", on: true })).j.error, "advisor-paused");
    assert.equal((await s.post("/api/glauka/advisors", { op: "confirm", id: "landing-critic", what: "paths" })).j.advisor.state, "ready");
    const en = await s.post("/api/glauka/advisors", { op: "enable", id: "landing-critic", on: true });
    assert.equal(en.status, 200); assert.equal(en.j.advisors[5].id, "landing-critic"); assert.equal(en.j.advisors[5].order, 5);
    assert.equal((await s.post("/api/glauka/advisors", { op: "select", id: "landing-critic" })).j.active, "landing-critic");
    const pv = await s.post("/api/glauka/advisors/context", { id: "landing-critic", path: join(s.home, "brief.md") });
    assert.equal(pv.j.preview, "Landing has two forms.");
    assert.equal((await s.post("/api/glauka/advisors/context", { id: "landing-critic", path: "/etc/hosts" })).status, 404);
    const a = await s.post("/api/glauka/advisor/ask", { advisorId: "landing-critic", message: "Is the landing clear?" });
    assert.equal(a.status, 200);
    assert.equal(a.j.opinion.opinion, OPINION.opinion);
    assert.equal(a.j.opinion.used.files, 2);
    assert.deepEqual(a.j.calls, { hour: 1, limit: 60, day: 1, dayLimit: 800 });
    // „Draft this with Glauka”
    const d = await s.post("/api/glauka/draft", { advice: { opinionId: a.j.opinion.id } });
    assert.equal(d.status, 200);
    assert.equal(d.j.draft.origin, "advice"); assert.equal(d.j.draft.via, "Landing critic");
    assert.equal(s.drafts[0]!.advice.opinion, OPINION.opinion);
    assert.equal((await s.post("/api/glauka/draft", { advice: { opinionId: "o_000000000000" } })).status, 410);
    assert.equal((await s.post("/api/glauka/draft", { advice: { opinionId: "nope" } })).j.error, "bad-advice");
  } finally { s.close(); }
});

test("limit 429 `calls-limit` z tekstem na wspólnym liczniku; atrapa nie startuje", async () => {
  const s = await setup();
  try {
    await s.post("/api/glauka/advisors", { op: "list" });
    await s.post("/api/glauka/advisors", { op: "enable", id: "leverage", on: true });
    const hour = Math.floor(Date.now() / 3_600_000) * 3_600_000;
    writeFileSync(join(s.dir, "calls.json"), JSON.stringify({ v: 1, hours: { [hour]: 60 } }));
    const r = await s.post("/api/glauka/advisor/ask", { advisorId: "leverage" });
    assert.equal(r.status, 429); assert.equal(r.j.error, "calls-limit"); assert.match(r.j.text, /limit of 60 model calls/);
    assert.equal(s.asks.length, 0);
  } finally { s.close(); }
});

test("błędy tras jako klasy: bad-op, bad-id, protected, no-advisor; bez treści", async () => {
  const s = await setup();
  try {
    assert.deepEqual(await s.post("/api/glauka/advisors", { op: "nuke" }), { status: 400, j: { ok: false, error: "bad-op" } });
    assert.deepEqual(await s.post("/api/glauka/advisors", { op: "delete", id: "leverage" }), { status: 400, j: { ok: false, error: "protected" } });
    assert.deepEqual(await s.post("/api/glauka/advisors", { op: "enable", id: "../x", on: true }), { status: 400, j: { ok: false, error: "bad-id" } });
    assert.deepEqual(await s.post("/api/glauka/advisors/context", { id: "nobody" }), { status: 404, j: { ok: false, error: "no-advisor" } });
    assert.deepEqual(await s.post("/api/glauka/advisor/ask", { advisorId: "nobody" }), { status: 404, j: { ok: false, error: "no-advisor" } });
  } finally { s.close(); }
});

test("strażnik: proces agenta = 403 agent-caller, klient nieustalony = 403 peer-unknown — na każdej nowej trasie", async () => {
  for (const [guard, err] of [[PeerGuard.fixed("agent"), "agent-caller"], [PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" } as never), "peer-unknown"]] as const) {
    const s = await setup(guard);
    try {
      for (const p of ["/api/glauka/advisors", "/api/glauka/advisors/context", "/api/glauka/advisor/ask"]) {
        const r = await s.post(p, { op: "list", id: "leverage", advisorId: "leverage" });
        assert.equal(r.status, 403, p); assert.equal(r.j.error, err, p);
      }
      assert.equal(s.asks.length, 0);
    } finally { s.close(); }
  }
});
