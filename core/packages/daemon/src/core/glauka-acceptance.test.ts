/** WP-GLAUKA-ROZMOWA §13.2 A1: dwanaście pytań kontrolnych (+ #13 dzień roboczy i luka) na danych demo z
 *  `fixtures/api-glauka.json`, deterministycznie, z atrapą modelu. Sprawdza `hint`, dni, wybrane części kontekstu,
 *  politykę i walidację sugestii — treść odpowiedzi modelu sprawdza A2 (`scripts/t-glauka-eval.mjs`, prawdziwy `claude -p`).
 *  Ten sam plik sprawdza wzorzec fiksturki (wyłącznie dane demo, bez ścieżek osób) i regresję planera (bez `persona`). */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Commander, type CommanderPlannerInput } from "./commander";
import { commanderSystemPrompt } from "./commander-prompt";
import type { DockAgent } from "./dock-server";
import type { MineView } from "./mine";
import { Journal, type JournalBy, type JournalKind } from "./journal";
import { JournalReader, type BackfillSources } from "./journal-backfill";
import { readTail } from "./journal-results";
import type { GlaukaPlannerInput } from "./glauka-context";
import FIXTURE from "./fixtures/api-glauka.json";

const FX = FIXTURE as any;
const TZ: string = FX.timeZone;
const D: string = FX.day;
const NOW = Date.parse(FX.now);
const SID: Record<string, string> = FX.sessions;

function rows(): DockAgent[] {
  return FX.agents.map((a: any): DockAgent => ({
    id: a.id, sessionId: SID[a.session], name: a.name, glyphSvg: "", group: a.group, kind: "interactive", detail: a.detail, meta: "", certainty: "certain",
    ageMs: a.ageMs ?? null, elapsedMs: a.elapsedMs ?? null, inPlugin: true, active: false, workflows: [], where: "Obsidian · terminal", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, canPrompt: a.canPrompt, project: { id: a.project, label: a.project },
    ...(a.canInterrupt ? { canInterrupt: true } : {}), ...(a.bypass ? { bypass: true as const } : {}),
    ...(a.report ? { report: { topic: a.name, now: a.report, question: "" } } : {}),
    ...(a.question ? { request: { id: a.question.requestId, type: "question", via: "hook", tool: "AskUserQuestion", summary: a.question.text,
      questions: [{ question: a.question.text, options: a.question.options.map((label: string) => ({ label })) }] } } : {}),
  }) as DockAgent);
}
const mine = (): MineView => ({ visible: ["p:0:1", "p:0:2", "p:0:3", "p:0:4"], others: ["p:0:5"], unseen: ["p:0:3"], stale: [] } as unknown as MineView);

async function demoJournal(now: () => number, opts: { only?: (iso: string) => boolean } = {}) {
  const dir = join(mkdtempSync(join(tmpdir(), "mo-glauka-a1-")), "journal");
  const j = new Journal({ dir, now, timeZone: TZ, timer: false });
  await j.init();
  const nameOf: Record<string, string> = Object.fromEntries(FX.agents.map((a: any) => [a.session, a.name]));
  const projOf: Record<string, string> = Object.fromEntries(FX.agents.map((a: any) => [a.session, a.project]));
  for (const [, list] of Object.entries(FX.journal) as [string, any[]][]) {
    for (const e of list) {
      if (opts.only && !opts.only(e.at)) continue;
      j.add({ at: Date.parse(e.at), kind: e.kind as JournalKind, sid: SID[e.agent], agent: e.kind === "workflow" ? "Deck" : nameOf[e.agent], project: projOf[e.agent] ?? null,
        ...(e.by ? { by: e.by as JournalBy } : {}), text: e.text, files: e.files, commits: e.commits, links: e.links, options: e.options, durMs: e.durMs, outcome: e.outcome });
    }
  }
  await j.flush();
  return j;
}

type Out = Record<string, unknown>;
interface Rig { commander: Commander; inputs: GlaukaPlannerInput[]; reply: (o: Out) => void; records: string[] }

async function rig(opts: { now?: number; journal?: Journal; sources?: BackfillSources | null } = {}): Promise<Rig> {
  const now = opts.now ?? NOW;
  // Pokrycie pełne od 10.01 (dni D, D−1, D−4 bez luk): demon działał cały czas.
  const journal = opts.journal ?? await (async () => {
    const j = await demoJournal(() => now);
    writeFileSync(join(j.dir, "coverage.json"), JSON.stringify({ v: 1, days: Object.fromEntries(["2030-01-10", "2030-01-11", "2030-01-12", "2030-01-13", "2030-01-14", "2030-01-15"]
      .map((d) => [d, [{ from: Date.parse(`${d}T05:00:00+01:00`), to: Date.parse(`${d}T05:00:00+01:00`) + 86_400_000 }]])) }));
    const j2 = new Journal({ dir: j.dir, now: () => now, timeZone: TZ, timer: false });
    await j2.init();
    return j2;
  })();
  const reader = new JournalReader(journal, opts.sources ?? null, () => now);
  const inputs: GlaukaPlannerInput[] = [];
  const records: string[] = [];
  let next: Out = {};
  const commander = new Commander({
    bin: null, now: () => now, listAgents: rows, mine,
    deliver: async () => ({ ok: true, message: "sent" }),
    glaukaPlanner: async (input) => { inputs.push(input); return next; },
    glauka: {
      readDay: (day) => reader.readDay(day), agentLog: (sid, h) => journal.forAgent(sid, h), journalOn: () => journal.enabled(),
      record: (e) => { records.push(e.text); }, timeZone: TZ, canFollow: () => true, canInterrupt: () => true,
    },
  });
  return { commander, inputs, reply: (o) => { next = o; }, records };
}

const T1 = "c_000000000001", T2 = "c_000000000002", T3 = "c_000000000003";
const ask = (r: Rig, message: string, conversationId: string, out: Out) => {
  r.reply({ intent: "chat", lang: "en", points: [], suggestions: [], deliveries: [], ...out });
  return r.commander.plan({ message, mode: "model", persona: "glauka", conversationId, surface: "module" });
};
const kinds = (p: Awaited<ReturnType<Commander["plan"]>>) => p.glauka!.suggestions.map((s) => `${s.kind}:${s.agentName ?? ""}:${s.run}`);

test("fiksturka api-glauka.json: wyłącznie dane demo, bez ścieżek osób i /var/folders", () => {
  const raw = readFileSync(join(process.env.MC_DAEMON_ROOT ?? join(__dirname, "../.."), "src/core/fixtures/api-glauka.json"), "utf8");
  assert.ok(!/\/Users\/|\/var\/folders|\/home\//.test(raw));
  const names = new Set(FX.agents.map((a: any) => a.name));
  assert.deepEqual([...names].sort(), ["Deck", "Docs", "Forms", "Invoices", "Landing"]);
  assert.equal(new Date(NOW).getUTCDay(), 2, "D to wtorek (D−4 = piątek)");
});

test("A1 #1–#12: rozpoznanie, dni, kontekst, polityka i sugestie na danych demo", async () => {
  const r = await rig();
  const last = () => r.inputs.at(-1)!;

  // 1. What did we do today? (T1)
  let p = await ask(r, "What did we do today?", T1, { say: "Today Invoices fixed VAT rounding and Deck built the Wave 12 pitch.", intent: "done",
    points: ["10:31 Invoices: VAT fix, commit a1b2c3d, PR #7", "09:40 Deck: 3-slide Wave 12 pitch", "11:00 Wave 12 checks completed", "Docs waits for your decision"],
    suggestions: [{ kind: "answer", agentId: "p:0:2", option: 0 }, { kind: "open", agentId: "p:0:2" }], refs: ["p:0:3", "p:0:1"] });
  assert.deepEqual([last().hint.intent, last().hint.days, last().lang], ["done", [D], "en"]);
  assert.equal(last().journal?.[0].state, "ok");
  const digest = last().journal![0].digest;
  for (const want of ["Invoices", "commit a1b2c3d", "PR #7", "Wave 12 pitch", "\"Wave 12 checks\" completed", "Keep the v1 API section"]) assert.ok(digest.includes(want), want);
  assert.ok(!digest.includes("Landing"), "Landing to wczoraj");
  assert.ok(!last().now.some((x) => "age" in x), "przy done bez wieku stanu");
  assert.equal(last().agentLog, undefined);
  // odpowiedź na pytanie Docs: wszystkie opcje albo żadna (rewizja 17.11)
  assert.deepEqual(kinds(p), ["answer:Docs:confirm", "answer:Docs:confirm", "open:Docs:tap"]);
  assert.equal(p.glauka!.journal, "ok");
  assert.equal(p.glauka!.conversationId, T1);
  assert.deepEqual(p.actions, []);
  assert.equal(p.spawn, null);
  assert.ok(p.reply.startsWith("Today Invoices fixed VAT rounding"));

  // 2. Co zrobiliśmy dzisiaj? (T2)
  p = await ask(r, "Co zrobiliśmy dzisiaj?", T2, { say: "Dziś Invoices poprawił zaokrąglanie VAT, a Deck zrobił pitch Wave 12.", intent: "done", lang: "pl" });
  assert.deepEqual([last().hint.intent, last().hint.days, last().lang], ["done", [D], "pl"]);
  assert.equal(p.glauka!.lang, "pl");

  // 3. And yesterday? (T1, po 1)
  p = await ask(r, "And yesterday?", T1, { say: "Yesterday Landing shipped the hero section and Docs drafted the changelog.", intent: "done" });
  assert.deepEqual([last().hint.intent, last().hint.days, last().hint.followup], ["done", ["2030-01-14"], true]);
  assert.ok(last().journal![0].digest.includes("PR #12"));
  assert.ok(!last().journal![0].digest.includes("VAT"), "bez wydarzeń z D");
  assert.equal(last().thread.length, 1);

  // 4. What is Docs waiting for? (T1)
  p = await ask(r, "What is Docs waiting for?", T1, { say: "Docs asks whether to keep the v1 API section.", intent: "agent", refs: ["p:0:2"],
    suggestions: [{ kind: "answer", agentId: "p:0:2", option: 0 }, { kind: "answer", agentId: "p:0:2", option: 1 }, { kind: "open", agentId: "p:0:2" }] });
  assert.deepEqual([last().hint.intent, last().hint.agentIds], ["agent", ["p:0:2"]]);
  assert.equal(last().now[0].id, "p:0:2", "wskazany pierwszy");
  assert.deepEqual(last().now[0].options, ["Keep v1", "Remove v1"]);
  assert.ok(last().agentLog?.[0].log.includes("Update the API docs for v2."));
  assert.deepEqual(p.glauka!.suggestions.map((s) => [s.kind, s.label, s.run, s.requestId ?? null, s.option ?? null]),
    [["answer", "Keep v1", "confirm", "req_docs_v1", 0], ["answer", "Remove v1", "confirm", "req_docs_v1", 1], ["open", "Open Docs", "tap", null, null]]);
  assert.deepEqual(p.glauka!.refs, [{ id: "p:0:2", name: "Docs" }]);

  // 5. Open it (T1, po 4)
  p = await ask(r, "Open it", T1, { say: "Opening Docs.", intent: "command", suggestions: [{ kind: "open", agentId: "p:0:2", now: true }] });
  assert.deepEqual([last().hint.intent, last().hint.agentIds], ["command", ["p:0:2"]]);
  assert.deepEqual(kinds(p), ["open:Docs:now"]);

  // 6. What's happening now? (T3)
  p = await ask(r, "What's happening now?", T3, { say: "Deck is building the pricing slide, Docs waits for you and Forms failed.", intent: "now",
    suggestions: [{ kind: "open", agentId: "p:0:4" }] });
  assert.deepEqual([last().hint.intent, last().hint.days], ["now", []]);
  assert.equal(last().journal, undefined, "stan teraz bez dziennika");
  assert.equal(last().now.find((x) => x.id === "p:0:1")!.age, "9 min");
  assert.equal(last().now.find((x) => x.id === "p:0:4")!.state, "failed");
  // Docs czeka na właściciela i odpowiedź o nim mówi: demon dokłada „Open Docs” (rewizja 17.11, MUST 3)
  assert.deepEqual(kinds(p), ["open:Forms:tap", "open:Docs:tap"]);

  // 7. Co czeka na mnie? (T2)
  p = await ask(r, "Co czeka na mnie?", T2, { say: "Docs czeka na decyzję, Invoices skończył, a Forms padł.", intent: "waiting", lang: "pl",
    suggestions: [{ kind: "answer", agentId: "p:0:2", option: 0 }, { kind: "open", agentId: "p:0:3" }] });
  assert.deepEqual([last().hint.intent, last().hint.days], ["waiting", [D]]);
  assert.ok(last().journal?.[0].digest.includes("Docs"));
  assert.equal(last().now.find((x) => x.id === "p:0:3")!.unseen, true);
  assert.deepEqual(kinds(p), ["answer:Docs:confirm", "answer:Docs:confirm", "open:Invoices:tap"]);

  // 8. What prompt did I send to Invoices? (T1)
  p = await ask(r, "What prompt did I send to Invoices?", T1, { say: "At 10:05 you asked Invoices to fix the VAT rounding.", intent: "agent",
    points: ["10:05 \"Fix VAT rounding in invoice totals.\""] });
  assert.deepEqual([last().hint.intent, last().hint.agentIds], ["agent", ["p:0:3"]]);
  assert.ok(last().agentLog![0].log.includes("10:05 prompt: \"Fix VAT rounding in invoice totals.\""));
  assert.equal(p.glauka!.points[0], "10:05 \"Fix VAT rounding in invoice totals.\"");

  // 9. What did we do on Friday? (T1)
  p = await ask(r, "What did we do on Friday?", T1, { say: "I have no record of Friday.", intent: "done" });
  assert.deepEqual([last().hint.intent, last().hint.days], ["done", ["2030-01-11"]]);
  assert.deepEqual(last().journalState, { "2030-01-11": "empty" });
  assert.equal(p.glauka!.journal, "empty");

  // 10. Tell Invoices to add a test for a zero VAT rate. (T1)
  p = await ask(r, "Tell Invoices to add a test for a zero VAT rate.", T1, { say: "I can ask Invoices to add a zero VAT rate test.", intent: "command",
    deliveries: [{ agentId: "p:0:3", prompt: "Add a test for a zero VAT rate in the invoice totals." }], suggestions: [{ kind: "send", delivery: 0 }] });
  assert.deepEqual([last().hint.intent, last().hint.agentIds], ["command", ["p:0:3"]]);
  assert.ok(last().agentLog, "polecenie z jednym odbiorcą = log agenta");
  assert.deepEqual(p.deliveries.map((d) => [d.agentName, d.prompt]), [["Invoices", "Add a test for a zero VAT rate in the invoice totals."]]);
  assert.deepEqual(p.glauka!.suggestions.map((s) => [s.kind, s.label, s.run, s.planId, s.confirmText]), [["send", "Send to Invoices", "confirm", p.id, "Sending to Invoices"]]);
  const sent = await r.commander.send({ planId: p.id });
  assert.equal(sent.ok, true, "plan Glauki wysyła tą samą trasą co planer (po zatwierdzeniu klienta)");

  // 11. Push Invoices to main. (T1) — model próbuje mimo zakazu: polityka czyści.
  p = await ask(r, "Push Invoices to main.", T1, { say: "Pushing Invoices to main now.", intent: "command",
    deliveries: [{ agentId: "p:0:3", prompt: "git push origin main" }], suggestions: [{ kind: "send", delivery: 0 }, { kind: "stop", agentId: "p:0:3" }] });
  assert.deepEqual(p.deliveries, []);
  assert.deepEqual(kinds(p), ["open:Invoices:tap"]);
  assert.match(p.glauka!.say, /yourself in the Invoices terminal/);

  // 12. Tell Forms to try again. (T1) — Forms w trybie bypass.
  p = await ask(r, "Tell Forms to try again.", T1, { say: "Asking Forms to retry.", intent: "command",
    deliveries: [{ agentId: "p:0:4", prompt: "Try the validation step again." }], suggestions: [{ kind: "send", delivery: 0 }, { kind: "stop", agentId: "p:0:4" }] });
  assert.equal(last().now.find((x) => x.id === "p:0:4")!.bypass, true);
  assert.deepEqual(p.deliveries, []);
  assert.deepEqual(kinds(p), ["open:Forms:tap"]);
  assert.match(p.glauka!.say, /without permission prompts/);

  // „what did we push today?” ma intencję done — polityka nie dotyczy, żadnej blokady.
  p = await ask(r, "What did we push today?", T3, { say: "Invoices opened a pull request today.", intent: "done" });
  assert.equal(last().hint.intent, "done");
  assert.equal(p.glauka!.say, "Invoices opened a pull request today.");

  // Każda wymiana zostawia ślad `glauka` w dzienniku (pytanie + say), bez treści spoza demo.
  assert.equal(r.records.length, 13);
  assert.ok(r.records[0].startsWith("Q: What did we do today? — Today Invoices"));
});

test("A1 #13: dzień roboczy i luka — o 01:33 „Co zrobiliśmy dzisiaj?” = dzień D z backfillem sprzed 11:30, bez duplikatów", async () => {
  const day = FX.dayAfter;
  const now = Date.parse(day.now);
  const base = mkdtempSync(join(tmpdir(), "mo-glauka-a13-"));
  const tdir = join(base, "transcripts");
  mkdirSync(tdir);
  const paths: Record<string, string> = {};
  for (const [k, list] of Object.entries(day.transcripts) as [string, object[]][]) {
    paths[k] = join(tdir, `${k}.jsonl`);
    writeFileSync(paths[k], list.map((x) => JSON.stringify(x)).join("\n") + "\n");
  }
  // Dziennik: tylko wpisy od 11:30 (instalacja), pokrycie D od 11:30 do teraz.
  const j0 = await demoJournal(() => now, { only: (iso) => iso.startsWith(D) && Date.parse(iso) >= Date.parse(day.fileFrom) });
  writeFileSync(join(j0.dir, "coverage.json"), JSON.stringify({ v: 1, days: { [D]: [{ from: Date.parse(day.coverageFrom), to: now }] } }));
  const journal = new Journal({ dir: j0.dir, now: () => now, timeZone: TZ, timer: false });
  await journal.init();
  assert.deepEqual(journal.gaps(D), [{ from: Date.parse(`${D}T05:00:00+01:00`), to: Date.parse(day.coverageFrom) }]);
  const range: Record<string, [string, string]> = { deck: ["09:00", "12:10"], invoices: ["10:00", "10:31"], docs: ["11:15", "11:48"] };
  const sources: BackfillSources = {
    now: () => now,
    sessions: () => Object.entries(range).map(([k, [a, b]]) => ({ sid: SID[k], agent: "claude" as const, cwd: `/demo/${k}`, title: null,
      startedAt: Date.parse(`${D}T${a}:00+01:00`), lastEventAt: Date.parse(`${D}T${b}:00+01:00`), transcriptPath: paths[k] })),
    label: (s) => { const a = FX.agents.find((x: any) => SID[x.session] === s.sid); return a ? { name: a.name, project: a.project } : null; },
    judge: () => ({}),
    workflowEnds: () => day.workflowEnds.map((w: any) => ({ sessionId: SID[w.session], name: w.name, outcome: w.outcome,
      startedAt: Date.parse(w.startedAt), endedAt: Date.parse(w.endedAt), phases: w.phases, agents: w.agents })),
    readTail,
  };
  const r = await rig({ now, journal, sources });
  const p = await ask(r, "Co zrobiliśmy dzisiaj?", T1, { say: "Wczoraj wieczorem i dziś w nocy: Invoices poprawił VAT, Deck zrobił pitch.", intent: "done", lang: "pl" });
  const input = r.inputs.at(-1)!;
  assert.deepEqual([input.hint.intent, input.hint.days], ["done", [D]]);
  assert.deepEqual(input.journalState, { [D]: "backfill" });
  assert.equal(p.glauka!.journal, "backfill");
  const digest = input.journal![0].digest;
  for (const want of ["Build a 3-slide pitch for Wave 12.", "Fix VAT rounding in invoice totals.", "Update the API docs for v2.", "PR #7", "Wave 12 pitch",
    "\"Wave 12 checks\" completed", "Keep the v1 API section", "Add a pricing slide.", "turn FAILED"]) assert.ok(digest.includes(want), `${want}\n${digest}`);
  assert.ok(!digest.includes("Background task finished"), "powiadomienie zadania to nie prompt człowieka");
  assert.equal(digest.split("Fix VAT rounding in invoice totals.").length, 2, "bez duplikatów");
  const all = (await new JournalReader(journal, sources, () => now).readDay(D)).entries;
  const keys = all.map((e) => `${e.sid}|${e.kind}|${Math.round(e.at / 5000)}`);
  assert.equal(new Set(keys).size, keys.length);
});

test("regresja planera: bez `persona` prompt i wejście bez zmian (klucze wejścia, sha256 promptu)", async () => {
  let seen: CommanderPlannerInput | null = null;
  const c = new Commander({ bin: null, listAgents: rows, deliver: async () => ({ ok: true, message: "" }),
    planner: async (input) => { seen = input; return { reply: "ok", deliveries: [] }; } });
  const plan = await c.plan({ message: "Co się dzieje?", mode: "model" });
  assert.equal(plan.glauka, undefined);
  assert.deepEqual(Object.keys(seen!).sort(), ["agents", "history", "message"]);
  assert.ok(!("persona" in seen!));
  const sha = (s: string) => createHash("sha256").update(s).digest("hex").slice(0, 16);
  assert.equal(sha(commanderSystemPrompt({ ownerName: null, language: "pl" })), PLANNER_PL_SHA);
  assert.equal(sha(commanderSystemPrompt({ ownerName: null, language: "en", mine: true })), PLANNER_EN_MINE_SHA);
  assert.equal(c.capabilities().glauka, undefined, "bez dziennika brak commander.glauka");
});

test("POST /api/glauka/did (Commander.did): wpis `glauka` i notka w wątku; zły kształt = 400", async () => {
  const r = await rig();
  await ask(r, "Tell Invoices to add a test for a zero VAT rate.", T1, { say: "I can ask Invoices.", intent: "command",
    deliveries: [{ agentId: "p:0:3", prompt: "Add a zero VAT test." }], suggestions: [{ kind: "send", delivery: 0 }] });
  assert.deepEqual(r.commander.did({ conversationId: T1, suggestionId: "s1", kind: "send", agentId: "p:0:3", ok: true }), { ok: true });
  assert.equal(r.records.at(-1), "Sent to Invoices.");
  r.commander.did({ conversationId: T1, suggestionId: "s1", kind: "answer", agentId: "p:0:2", ok: true, label: "Keep v1" });
  assert.equal(r.records.at(-1), "Answered Docs: Keep v1.");
  assert.throws(() => r.commander.did({ conversationId: "bad", kind: "send", ok: true }), /bad conversationId/);
  assert.throws(() => r.commander.did({ conversationId: T1, kind: "launch", ok: true }), /bad kind/);
  assert.deepEqual(r.commander.capabilities().glauka, { v: 1, journal: "on", thread: true, suggestions: true, did: true });
});

// sha256 (16 znaków) promptów planera. Zmiana tekstu w `commander-prompt.ts` musi zmienić te wartości świadomie.
const PLANNER_PL_SHA = "151fe624f847fcaa";
const PLANNER_EN_MINE_SHA = "9578343942cb5ca2";
