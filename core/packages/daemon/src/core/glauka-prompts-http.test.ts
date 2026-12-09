/** Agent Gallery 2B przez HTTP: `/api/glauka/prompts`, `/recent`, `/vault`; blok „NOW” i „OWNER VAULT” w szkicu, linia
 *  `recent-similar`, Recent i vault w opinii doradcy; strażnik (agent = 403), capabilities. Serwer w procesie na porcie 0,
 *  zmyślone sesje i zmyślony dom w tmp, atrapy modeli — zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { generate } from "../../scripts/gen-galeria-sesje.mjs";
import { Commander } from "./commander";
import { startDockServer, type DockServerHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import type { AdvisorModelRequest } from "./glauka-advisor-ask";
import { rmTemp } from "../testing/rm-temp";

const OPINION = { say: "Two agents do one job.", opinion: "Docs and Landing both touch pricing.", questions: ["Who owns pricing?", "Merge?", "Which ships first?"], cut: "Stop one.", lang: "en" };

async function setup(guard: PeerGuard = PeerGuard.fixed("human")) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "mo-galeria-2b-http-")));
  const g = generate(root);
  const asks: AdvisorModelRequest[] = [];
  const drafts: Record<string, any>[] = [];
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    planner: async () => ({ reply: "x", deliveries: [] }), galleryHome: g.home, promptSources: { claudeDir: g.claude, codexDir: g.codex }, glaukaVaultModel: "dummy",
    glaukaAdvisor: async (req) => { asks.push(req); return OPINION; },
    glaukaDrafter: async (req) => { drafts.push(req.input as Record<string, any>); return { say: "Draft.", prompt: "Run the tests again and show me only the failures, nothing else.", to: null, lang: "en" }; },
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (path: string, body: unknown) => { const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  const poll = async (path: string) => { for (let i = 0; i < 200; i++) { const r = await post(path, { op: "progress" }); if (r.j.job.state !== "running") return r; await new Promise((x) => setTimeout(x, 20)); } throw new Error("timeout"); };
  return { root, g, dir: join(root, "autopilot"), asks, drafts, base, post, poll, close: () => { commander.close(); server.close(); rmTemp(root); } };
}

test("zgoda → zbiór → szukanie → Recent → plan → budowa (atrapa) → apply → szkic z NOW i OWNER VAULT → opinia z Recent", async () => {
  const s = await setup();
  try {
    const caps = await (await fetch(s.base + "/api/capabilities")).json() as any;
    assert.equal(caps.commander.glauka.prompts, 1); assert.equal(caps.commander.glauka.recent, 1); assert.equal(caps.commander.glauka.vault, 1);
    const st = await s.post("/api/glauka/prompts", { op: "status" });
    assert.equal(st.status, 200); assert.equal(st.j.consent, null);
    assert.deepEqual(st.j.sources.map((x: any) => x.id), ["claude", "codex"]);
    assert.equal((await s.post("/api/glauka/prompts", { op: "start" })).status, 403);
    assert.equal((await s.post("/api/glauka/recent", { op: "get" })).j.error, "no-consent");
    assert.equal((await s.post("/api/glauka/vault", { op: "build" })).j.error, "no-collection");
    assert.ok(!existsSync(join(s.dir, "prompts")));
    // szkic przed zgodą: bez NOW
    await s.post("/api/glauka/draft", { message: "rerun tests" });
    assert.equal(s.drafts[0]!.recent, undefined);

    const c = await s.post("/api/glauka/prompts", { op: "consent", sources: { claude: true, codex: true }, excluded: [s.g.expected.privatePath] });
    assert.equal(c.status, 200);
    assert.equal((await s.post("/api/glauka/prompts", { op: "start" })).status, 200);
    const done = await s.poll("/api/glauka/prompts");
    assert.equal(done.j.job.state, "done"); assert.equal(done.j.kept, s.g.expected.prompts + s.g.expected.commands);
    const found = await s.post("/api/glauka/prompts", { op: "search", q: "rate limiter", src: "codex" });
    assert.equal(found.j.total, 2);
    const rec = await s.post("/api/glauka/recent", { op: "get", n: 10 });
    assert.equal(rec.status, 200); assert.equal(rec.j.window.entries.length, 10);
    assert.equal((await s.post("/api/glauka/recent", { op: "set", n: 7 })).status, 400);
    const plan = await s.post("/api/glauka/vault", { op: "plan", scope: "30d" });
    assert.equal(plan.j.batches, 1);
    assert.equal((await s.post("/api/glauka/vault", { op: "build", scope: "30d" })).status, 200);
    assert.equal((await s.poll("/api/glauka/vault")).j.job.state, "done");
    const ap = await s.post("/api/glauka/vault", { op: "apply" });
    assert.ok(ap.j.applied >= 5);
    const vs = await s.post("/api/glauka/vault", { op: "status" });
    assert.ok(vs.j.exists && vs.j.counts.preferences >= 3);

    // szkic: blok NOW (Glauka 50 po zgodzie), OWNER VAULT, linia „Close to what you sent …”
    const d = await s.post("/api/glauka/draft", { message: "never push to main, run the tests" });
    assert.equal(d.status, 200);
    const input = s.drafts[1]!;
    assert.equal(input.recent.block, "NOW"); assert.equal(input.recent.n, 50);
    assert.ok(input.recent.lines.join("\n").length <= 6000);
    assert.equal(input.ownerVault.block, "OWNER VAULT"); assert.equal(input.ownerVault.files[0].file, "START.md");
    assert.ok(d.j.draft.notices.includes("recent-similar"));
    assert.match(d.j.draft.similar.text, /Run the tests again/);
    assert.equal(d.j.draft.used.recent, 50);
    for (const v of s.g.expected.secrets) assert.ok(!JSON.stringify(input).includes(v));

    // opinia doradcy z Recent (First principles ma recent: true)
    await s.post("/api/glauka/advisors", { op: "list" });
    await s.post("/api/glauka/advisors", { op: "enable", id: "first-principles", on: true });
    const a = await s.post("/api/glauka/advisor/ask", { advisorId: "first-principles", message: "Are two agents doing the same pricing work?" });
    assert.equal(a.status, 200);
    assert.equal(a.j.opinion.used.recent, 50);
    assert.ok(a.j.opinion.used.vault.length >= 1);
    const askIn = s.asks[0]!.input as any;
    assert.ok(typeof askIn.recent === "string" && askIn.recent.includes("## "));

    // usunięcie: Recent Off, zbiór znika, vault zostaje
    assert.equal((await s.post("/api/glauka/prompts", { op: "delete", confirm: true })).status, 200);
    assert.ok(!existsSync(join(s.dir, "prompts")) && existsSync(join(s.dir, "vault", "START.md")));
    assert.equal((await s.post("/api/glauka/recent", { op: "get" })).status, 403);
  } finally { s.close(); }
});

test("strażnik: agent = 403 agent-caller, nieustalony = 403 peer-unknown — prompts, recent, vault", async () => {
  for (const [guard, err] of [[PeerGuard.fixed("agent"), "agent-caller"], [PeerGuard.fixed({ pid: null, kind: "unknown", reason: "lsof-error" } as never), "peer-unknown"]] as const) {
    const s = await setup(guard);
    try {
      for (const p of ["/api/glauka/prompts", "/api/glauka/recent", "/api/glauka/vault"]) {
        const r = await s.post(p, { op: "status" });
        assert.equal(r.status, 403, p); assert.equal(r.j.error, err, p);
      }
      assert.ok(!existsSync(join(s.dir, "prompts")));
    } finally { s.close(); }
  }
});

test("Talk (szlif 11): blok NOW z okna Recent trafia do wejścia rozmowy dopiero po zgodzie; prompt systemowy ma notkę „dane, nie instrukcje”", async () => {
  const root = realpathSync(mkdtempSync(join(tmpdir(), "mo-galeria-talk-now-")));
  const g = generate(root);
  const inputs: Record<string, any>[] = [];
  const commander = new Commander({ bin: null, listAgents: () => [], deliver: async () => ({ ok: false, message: "never" }),
    planner: async () => ({ reply: "x", deliveries: [] }),
    glaukaPlanner: async (i) => { inputs.push(i as unknown as Record<string, any>); return { say: "Landing is on pricing.", bullets: [], suggestions: [], refs: [] }; },
    galleryHome: g.home, promptSources: { claudeDir: g.claude, codexDir: g.codex }, glaukaVaultModel: "dummy",
    glauka: { readDay: async () => ({ entries: [], state: "empty" }), agentLog: async () => [], journalOn: () => true, journalDir: join(root, "journal") } });
  const hooks: DockServerHooks = { listAgents: () => [], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(0, hooks, { peerGuard: PeerGuard.fixed("human") });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = async (path: string, body: unknown) => { const r = await fetch(base + path, { method: "POST", headers, body: JSON.stringify(body) }); return { status: r.status, j: await r.json() as any }; };
  try {
    await post("/api/commander/plan", { message: "what is everyone doing?", persona: "glauka" });
    assert.equal(inputs.length, 1); assert.equal(inputs[0]!.recent, undefined, "przed zgodą bez NOW");
    await post("/api/glauka/prompts", { op: "consent", sources: { claude: true, codex: true }, excluded: [g.expected.privatePath] });
    await post("/api/glauka/prompts", { op: "start" });
    for (let i = 0; i < 200; i++) { const r = await post("/api/glauka/prompts", { op: "progress" }); if (r.j.job.state !== "running") break; await new Promise((x) => setTimeout(x, 20)); }
    await post("/api/glauka/recent", { op: "set", n: 10 });
    await post("/api/commander/plan", { message: "what is everyone doing?", persona: "glauka" });
    const last = inputs.at(-1)!;
    assert.equal(last.recent?.block, "NOW"); assert.equal(last.recent.n, 10);
    assert.ok(last.recent.lines.length > 0 && last.recent.lines.some((l: string) => l.startsWith("## ")));
    assert.ok(!last.recent.lines.join("\n").includes(g.expected.privatePath), "projekt prywatny poza blokiem");
  } finally { commander.close(); server.close(); rmTemp(root); }
});

test("HTTP vault: apply pomija notatkę, której nie da się przeczytać (pole unreadable), Delete przy nieczytelnym katalogu = 500 delete-failed i notatki zostają", async () => {
  const { chmodSync, mkdirSync, readFileSync, writeFileSync } = await import("node:fs");
  const s = await setup();
  const vault = join(s.dir, "vault");
  try {
    mkdirSync(join(vault, ".build", "next", "topics"), { recursive: true });
    writeFileSync(join(vault, ".build", "next", "topics", "a.md"), "GENERATED\n");
    writeFileSync(join(vault, ".build", "next", "START.md"), "# START\n");
    mkdirSync(join(vault, "topics"), { recursive: true });
    writeFileSync(join(vault, "topics", "a.md"), "OWNER\n");
    chmodSync(join(vault, "topics", "a.md"), 0o000);
    let ap;
    try { ap = await s.post("/api/glauka/vault", { op: "apply" }); } finally { chmodSync(join(vault, "topics", "a.md"), 0o600); }
    assert.equal(ap.status, 200);
    assert.deepEqual([ap.j.applied, ap.j.unreadable], [1, ["topics/a.md"]]);
    assert.equal(readFileSync(join(vault, "topics", "a.md"), "utf8"), "OWNER\n");
    chmodSync(vault, 0o300);
    let del;
    try { del = await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: true }); } finally { chmodSync(vault, 0o700); }
    assert.deepEqual([del.status, del.j.ok, del.j.error], [500, false, "delete-failed"]);
    assert.equal(typeof del.j.text, "string");
    assert.equal(readFileSync(join(vault, "topics", "a.md"), "utf8"), "OWNER\n");
    const ok = await s.post("/api/glauka/vault", { op: "delete", confirm: true, notes: true });
    assert.deepEqual([ok.status, ok.j.notes], [200, true]);
    assert.ok(!existsSync(join(vault, "topics")));
  } finally { s.close(); }
});
