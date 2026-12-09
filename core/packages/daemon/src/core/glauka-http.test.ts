/** WP-GLAUKA-ROZMOWA §5 przez HTTP: `persona:"glauka"` w POST /api/commander/plan (pytania agentów z mostka, pole
 *  `glauka`), stary klient bez `persona` = planer, `commander.glauka` w capabilities, POST /api/glauka/did za peer guardem
 *  (agent-caller = 403), sekcja `glauka` w GET/POST /api/settings obok dawnego włącznika komentarzy, prompt z hooka do
 *  dziennika (Claude i Codex; rutyny tylko Claude). Dane demo, piaskownica w procesie (port 0), zero `claude -p`. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander } from "./commander";
import { startDockServer, type DockAgent, type DockServerHooks, type GlaukaJournalHooks } from "./dock-server";
import { PeerGuard } from "./peer-guard";
import { buildDockAgent } from "./dock-model";
import { Journal } from "./journal";
import { JournalReader } from "./journal-backfill";
import type { HookPrompt } from "./hook-intake";

async function setup(guard: PeerGuard = PeerGuard.fixed("human")) {
  const row = buildDockAgent(Date.now(), { id: "p:0:3", sid: "0d0c0000-0000-4000-8000-0000000001c5", tr: null, workflows: [], cwd: "/demo/billing", vaultPath: "/demo", seenAt: 0, where: "test" });
  row.name = "Invoices";
  row.canPrompt = true;
  const dir = join(mkdtempSync(join(tmpdir(), "mo-glauka-http-")), "journal");
  const journal = new Journal({ dir, timer: false });
  await journal.init();
  const reader = new JournalReader(journal, null);
  const records: string[] = [];
  let journalOn = true;
  const prompts: HookPrompt[] = [];
  const routinePrompts: HookPrompt[] = [];
  const inputs: unknown[] = [];
  const commander = new Commander({ bin: null, listAgents: () => [row], deliver: async () => ({ ok: true, message: "synthetic" }),
    planner: async (input) => { inputs.push(input); return "persona" in input
      ? { say: "Invoices fixed the VAT rounding today.", intent: "done", lang: "en", points: ["10:31 Invoices: VAT fix"], suggestions: [{ kind: "open", agentId: "p:0:3" }], deliveries: [] }
      : { reply: "Planer odpowiada.", deliveries: [] }; },
    glauka: { readDay: (d) => reader.readDay(d), agentLog: (s, h) => journal.forAgent(s, h), journalOn: () => journalOn, record: (e) => { records.push(e.text); } } });
  const glaukaJournal: GlaukaJournalHooks = {
    onPrompt: (p) => prompts.push(p), onRows: () => undefined, onAnswer: () => undefined,
    settings: () => ({ journal: journalOn }), setSettings: async (p) => { if (p.journal !== undefined) journalOn = p.journal; return { journal: journalOn }; },
  };
  let boardGlauka = true;
  const hooks: DockServerHooks = { listAgents: () => [row], focusAgent: () => "gone", master: () => ({ judge: false, nudges: false }),
    setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, commander: () => commander, glaukaJournal,
    settings: () => ({ glauka: boardGlauka }) as never,
    setSettings: async (p) => { if (typeof p.glauka === "boolean") boardGlauka = p.glauka; return { glauka: boardGlauka } as never; },
    routines: { onHookPrompt: (p: HookPrompt) => routinePrompts.push(p), onHookSessionStart: () => undefined } as never };
  const server = await startDockServer(0, hooks, { peerGuard: guard });
  const base = `http://127.0.0.1:${server.port}`;
  const headers = { "Content-Type": "application/json", "X-MC-Dock": "1", Origin: base };
  const post = (path: string, body: unknown, h: Record<string, string> = headers) => fetch(base + path, { method: "POST", headers: h, body: JSON.stringify(body) });
  return { row, commander, server, base, post, records, prompts, routinePrompts, inputs, journal, getBoardGlauka: () => boardGlauka,
    close: async () => { commander.close(); server.close(); await journal.shutdown(); } };
}

test("HTTP: persona glauka → pole `glauka`, stary klient → planer, capabilities.commander.glauka", async () => {
  const s = await setup();
  try {
    const caps = await (await fetch(s.base + "/api/capabilities")).json();
    assert.deepEqual(caps.commander.glauka, { v: 1, journal: "on", thread: true, suggestions: true, did: true });
    const g = await (await s.post("/api/commander/plan", { message: "What did we do today?", mode: "model", persona: "glauka", conversationId: "c_0123456789ab", surface: "widget" })).json();
    assert.equal(g.ok, true);
    assert.equal(g.plan.glauka.say, "Invoices fixed the VAT rounding today.");
    assert.deepEqual(g.plan.glauka.suggestions.map((x: { label: string; run: string }) => [x.label, x.run]), [["Open Invoices", "tap"]]);
    assert.equal(g.plan.reply, "Invoices fixed the VAT rounding today. 10:31 Invoices: VAT fix");
    assert.deepEqual(g.plan.actions, []);
    const planner = await (await s.post("/api/commander/plan", { message: "Co się dzieje?", mode: "model" })).json();
    assert.equal(planner.plan.reply, "Planer odpowiada.");
    assert.equal(planner.plan.glauka, undefined);
    assert.equal((await s.post("/api/commander/plan", { message: "x", persona: "glauka", conversationId: "nope" })).status, 400);
    assert.equal(s.records.length, 1, "wymiana Glauki w dzienniku");
  } finally { await s.close(); }
});

test("HTTP: POST /api/glauka/did — człowiek 200, agent 403 (peer guard)", async () => {
  const human = await setup();
  try {
    const r = await human.post("/api/glauka/did", { conversationId: "c_0123456789ab", suggestionId: "s1", kind: "open", agentId: "p:0:3", ok: true });
    assert.equal(r.status, 200);
    assert.equal(human.records.at(-1), "Opened Invoices.");
    assert.equal((await human.post("/api/glauka/did", { kind: "open", ok: "yes" })).status, 400);
  } finally { await human.close(); }
  const agent = await setup(PeerGuard.fixed("agent"));
  try {
    const r = await agent.post("/api/glauka/did", { conversationId: "c_0123456789ab", kind: "send", agentId: "p:0:3", ok: true });
    assert.equal(r.status, 403);
    assert.equal(agent.records.length, 0);
  } finally { await agent.close(); }
});

test("HTTP: ustawienie glauka.journal (obiekt) obok dawnego `glauka` (boolean komentarzy)", async () => {
  const s = await setup();
  try {
    assert.deepEqual((await (await fetch(s.base + "/api/settings")).json()).glauka, { journal: true });
    const off = await (await s.post("/api/settings", { glauka: { journal: false } })).json();
    assert.deepEqual(off.glauka, { journal: false });
    assert.equal(s.getBoardGlauka(), true, "włącznik komentarzy nietknięty");
    assert.equal((await (await fetch(s.base + "/api/capabilities")).json()).commander.glauka.journal, "off");
    assert.equal((await s.post("/api/settings", { glauka: { journal: "no" } })).status, 400);
    assert.equal((await s.post("/api/settings", { glauka: { folder: "/x" } })).status, 400);
    await s.post("/api/settings", { glauka: false });
    assert.equal(s.getBoardGlauka(), false, "boolean = dawny włącznik komentarzy");
  } finally { await s.close(); }
});

test("HTTP: agent nie zmienia dziennika ani w jedną, ani w drugą stronę (403 agent-caller); człowiek tak", async () => {
  const s = await setup(PeerGuard.fixed({ pid: 4242, kind: "agent", agent: "claude" }));
  try {
    for (const journal of [false, true]) {
      const r = await s.post("/api/settings", { glauka: { journal } });
      assert.deepEqual([r.status, (await r.json()).error], [403, "agent-caller"], String(journal));
    }
  } finally { await s.close(); }
  const h = await setup(PeerGuard.fixed("human"));
  try {
    assert.equal((await h.post("/api/settings", { glauka: { journal: false } })).status, 200);
    assert.equal((await h.post("/api/settings", { glauka: { journal: true } })).status, 200);
  } finally { await h.close(); }
});

test("HTTP: UserPromptSubmit z /hook/observe → dziennik (Claude i Codex z tekstem), rutyny tylko Claude", async () => {
  const s = await setup();
  try {
    const hook = { "Content-Type": "application/json", "X-MC-Dock": "1" };
    const send = (body: object) => fetch(s.base + "/hook/observe", { method: "POST", headers: hook, body: JSON.stringify(body) });
    await send({ session_id: "0d0c0000-0000-4000-8000-0000000001c5", hook_event_name: "UserPromptSubmit", cwd: "/demo/billing", prompt: "Fix VAT rounding in invoice totals." });
    await send({ session_id: "thr_demo_forms", hook_event_name: "UserPromptSubmit", cwd: "/demo/web", prompt: "Add Wave 12 form validation.", mc_agent: "codex" });
    for (let i = 0; i < 50 && s.prompts.length < 2; i++) await new Promise((r) => setTimeout(r, 10));
    assert.deepEqual(s.prompts.map((p) => [p.text, p.agent ?? "claude"]), [["Fix VAT rounding in invoice totals.", "claude"], ["Add Wave 12 form validation.", "codex"]]);
    assert.deepEqual(s.routinePrompts.map((p) => p.text), ["Fix VAT rounding in invoice totals."]);
  } finally { await s.close(); }
});

void (null as unknown as DockAgent);

test("HTTP (rewizja 17.11): plan persona glauka od agenta = 403 (skrót dnia z promptami innych sesji); stary klient bez zmian", async () => {
  const s = await setup(PeerGuard.fixed("agent"));
  try {
    assert.equal((await s.post("/api/commander/plan", { message: "What did we do today?", mode: "model", persona: "glauka" })).status, 403);
    assert.notEqual((await s.post("/api/commander/plan", { message: "What did we do today?", mode: "model" })).status, 403, "planer bez zmian");
  } finally { await s.close(); }
});

test("HTTP (rewizja 17.11): zła reszta ciała ustawień = 400 i sekcja glauka niezapisana", async () => {
  const s = await setup();
  try {
    assert.equal((await s.post("/api/settings", { glauka: { journal: false }, theme: "neon-bad" })).status, 400);
    assert.deepEqual((await (await fetch(s.base + "/api/settings")).json()).glauka, { journal: true });
  } finally { await s.close(); }
});
