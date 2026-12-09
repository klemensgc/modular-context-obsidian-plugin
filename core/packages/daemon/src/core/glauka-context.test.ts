/** WP-GLAUKA-ROZMOWA §3.2–§3.3, §4: skrót dnia (limit, kolejność cięcia, 40 agentów × 300 wpisów ≤ 6000), wiersze
 *  „teraz” (kolejność, wskazani ponad limit), wątki (TTL 20 min, 8 wymian, 8 wątków), prompt i schemat Glauki. Dane demo. */
import test from "node:test";
import assert from "node:assert/strict";
import { journalDigest, nowRows, orderNowRows, buildGlaukaInput, JOURNAL_BUDGET, type GlaukaRowSource } from "./glauka-context";
import { normalizeEntry, type JournalEntry, type JournalInput } from "./journal";
import { GlaukaThreads, THREAD_TTL_MS } from "./glauka-thread";
import { glaukaSchema, glaukaSystemPrompt } from "./glauka-prompt";
import { commanderSystemPrompt } from "./commander-prompt";
import type { DockAgent } from "./dock-server";

const TZ = "Europe/Warsaw";
const at = (iso: string) => Date.parse(iso);
const E = (i: JournalInput): JournalEntry => normalizeEntry(i)!;

const DEMO: JournalEntry[] = [
  E({ at: at("2030-01-15T09:12:00+01:00"), kind: "prompt", sid: "deck", agent: "Deck", project: "pitch", by: "owner", text: "Build a 3-slide pitch for Wave 12." }),
  E({ at: at("2030-01-15T09:40:00+01:00"), kind: "turn", sid: "deck", agent: "Deck", project: "pitch", durMs: 1_680_000, outcome: "done", text: "3 slides ready in deck/wave12.html.",
    links: [{ kind: "artifact", title: "Wave 12 pitch", url: "https://example.invalid/a" }] }),
  E({ at: at("2030-01-15T10:05:00+01:00"), kind: "prompt", sid: "inv", agent: "Invoices", project: "billing", by: "owner", text: "Fix VAT rounding in invoice totals." }),
  E({ at: at("2030-01-15T10:31:00+01:00"), kind: "turn", sid: "inv", agent: "Invoices", project: "billing", durMs: 1_560_000, outcome: "done", text: "VAT rounding fixed, tests green.",
    files: ["src/totals.ts", "src/totals.test.ts"], commits: [{ hash: "a1b2c3d", subject: "Fix: VAT rounding" }], links: [{ kind: "pr", title: "#7", url: "https://example.invalid/7" }] }),
  E({ at: at("2030-01-15T11:00:00+01:00"), kind: "workflow", sid: "deck", agent: "Deck", project: null, text: "\"Wave 12 checks\" completed, phases 4/4, agents 6/6", outcome: "completed" }),
  E({ at: at("2030-01-15T11:20:00+01:00"), kind: "prompt", sid: "docs", agent: "Docs", project: "api", by: "owner", text: "Update the API docs for v2." }),
  E({ at: at("2030-01-15T11:48:00+01:00"), kind: "question", sid: "docs", agent: "Docs", project: "api", text: "Keep the v1 API section or remove it?", options: ["Keep v1", "Remove v1"] }),
  E({ at: at("2030-01-15T12:00:00+01:00"), kind: "prompt", sid: "deck", agent: "Deck", project: "pitch", by: "glauka", text: "Add a pricing slide." }),
  E({ at: at("2030-01-15T12:07:00+01:00"), kind: "turn", sid: "forms", agent: "Forms", project: "web", durMs: 180_000, outcome: "failed", text: "Validation step crashed on an empty email field." }),
];

test("journalDigest: grupy per agent w kolejności pierwszej aktywności, prompty, wynik, commity/PR/artefakty, otwarte pytanie, workflowy", () => {
  const d = journalDigest("2030-01-15", DEMO, { tz: TZ });
  const order = ["Deck (pitch)", "Invoices (billing)", "Docs (api)", "Forms (web)"].map((n) => d.indexOf(n));
  assert.ok(order.every((x, i) => x >= 0 && (i === 0 || x > order[i - 1])), d);
  for (const want of ["09:12 prompt: \"Build a 3-slide pitch for Wave 12.\"", "commit a1b2c3d \"Fix: VAT rounding\"", "PR #7", "artifact \"Wave 12 pitch\"",
    "files: src/totals.ts, src/totals.test.ts", "asked the owner (no answer yet): \"Keep the v1 API section or remove it?\" options: Keep v1 / Remove v1",
    "turn FAILED", "12:00 prompt (by glauka): \"Add a pricing slide.\"", "\"Wave 12 checks\" completed"]) assert.ok(d.includes(want), `${want}\n${d}`);
  assert.ok(!/\bfor \d+ min\b|\bod \d+ min\b|and \d+ others/.test(d));
  assert.ok(journalDigest("2030-01-11", [], { state: "empty" }).includes("No journal entries for this day."));
});

test("journalDigest: 40 agentów × 300 wpisów ≤ 6000 znaków; każdy agent z wynikiem obecny co najmniej jedną linią", () => {
  const entries: JournalEntry[] = [];
  const t0 = at("2030-01-15T06:00:00+01:00");
  for (let i = 0; i < 300; i++) {
    const a = i % 40;
    const name = `Agent${String(a).padStart(2, "0")}`;
    const t = t0 + i * 60_000;
    if (i % 3 === 0) entries.push(E({ at: t, kind: "prompt", sid: `s${a}`, agent: name, project: "demo", text: `Prompt ${i} for ${name}: ` + "do the Wave 12 thing ".repeat(8) }));
    else entries.push(E({ at: t, kind: "turn", sid: `s${a}`, agent: name, project: "demo", text: `Turn ${i} done.`, outcome: "done",
      ...(a % 4 === 0 ? { commits: [{ hash: (0xa1b2c3d + i).toString(16).slice(0, 7), subject: `Fix ${i}` }] } : {}), files: [`src/f${i}.ts`] }));
  }
  const d = journalDigest("2030-01-15", entries, { tz: TZ });
  assert.ok(d.length <= JOURNAL_BUDGET, `długość ${d.length}`);
  for (let a = 0; a < 40; a += 4) assert.ok(d.includes(`Agent${String(a).padStart(2, "0")}`), `brak agenta z wynikiem ${a}`);
});

test("journalDigest: kolejność cięcia — najpierw pliki, potem starsze prompty, potem zwinięcie agentów bez wyników", () => {
  const full = journalDigest("2030-01-15", DEMO, { tz: TZ });
  const noFiles = journalDigest("2030-01-15", DEMO, { tz: TZ, limit: full.length - 10 });
  assert.ok(!noFiles.includes("files:"), noFiles);
  assert.ok(noFiles.includes("commit a1b2c3d"));
  const tight = journalDigest("2030-01-15", DEMO, { tz: TZ, limit: 700 });
  assert.ok(tight.length <= 700, tight);
  assert.ok(tight.includes("Invoices"), "agent z wynikiem zostaje");
});

const agent = (o: Partial<DockAgent> & { id: string; name: string; group: DockAgent["group"] }): DockAgent => ({
  sessionId: o.id, glyphSvg: "", kind: "interactive", detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 60_000, elapsedMs: null,
  inPlugin: true, active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, ...o } as DockAgent);

test("wiersze teraz: wskazane → needs → failed → done nieobejrzane → working → reszta; wskazani ponad limit 12", () => {
  const rows: GlaukaRowSource[] = [
    { agent: agent({ id: "w", name: "Deck", group: "working", elapsedMs: 540_000 }) },
    { agent: agent({ id: "i", name: "Idle", group: "idle" }) },
    { agent: agent({ id: "d", name: "Invoices", group: "done" }), unseen: true },
    { agent: agent({ id: "f", name: "Forms", group: "needs", detail: { kind: "error", text: "crashed" } }) },
    { agent: agent({ id: "n", name: "Docs", group: "needs" }) },
  ];
  assert.deepEqual(orderNowRows(rows, []).map((s) => s.agent.id), ["n", "f", "d", "w", "i"]);
  assert.deepEqual(orderNowRows(rows, ["i"]).map((s) => s.agent.id)[0], "i");
  const many: GlaukaRowSource[] = Array.from({ length: 40 }, (_, k) => ({ agent: agent({ id: `x${k}`, name: `Agent${k}`, group: "idle" }) }));
  const out = nowRows(many, ["x39"], at("2030-01-15T12:30:00+01:00"), false);
  assert.ok(out.length <= 13);
  assert.equal(out[0].id, "x39");
  assert.ok(!("age" in out[0]), "bez wieku poza now/agent/waiting");
  assert.equal(nowRows(rows, [], 0, true).find((r) => r.id === "w")!.age, "9 min");
});

test("wejście modelu ≤ 12 000 znaków przy 40 agentach i 300 wpisach; dane, nie instrukcje", () => {
  const entries: JournalEntry[] = [];
  for (let i = 0; i < 300; i++) entries.push(E({ at: at("2030-01-15T06:00:00+01:00") + i * 60_000, kind: "prompt", sid: `s${i % 40}`, agent: `Agent${i % 40}`, project: null, text: "z".repeat(3000) }));
  const rows: GlaukaRowSource[] = Array.from({ length: 40 }, (_, k) => ({ agent: agent({ id: `x${k}`, name: `Agent${k}`, group: "working", report: { topic: "t", now: "y".repeat(300), question: "" } }) }));
  const input = buildGlaukaInput({ message: "What did we do today?", lang: "en", hint: { intent: "done", days: ["2030-01-15"], agentIds: [], followup: false },
    nowMs: at("2030-01-15T12:30:00+01:00"), tz: TZ, today: "2030-01-15", weekday: 2, rows, pointed: [], days: [{ day: "2030-01-15", state: "ok", entries }],
    includeJournal: true, agentLogs: [{ agentId: "x1", name: "Agent1", entries: entries.slice(0, 50) }], thread: null });
  assert.ok(JSON.stringify(input).length <= 12_000, String(JSON.stringify(input).length));
  assert.equal(input.persona, "glauka");
  assert.deepEqual(input.journalState, { "2030-01-15": "ok" });
});

test("wątki: 8 wymian, TTL 20 min, najwyżej 8 wątków, notka akcji", () => {
  let now = 1_000_000;
  const t = new GlaukaThreads(() => now);
  for (let i = 0; i < 10; i++) t.append("c_000000000001", { at: now, you: `q${i}`, say: `a${i}`, intent: "done", days: [], refs: [], suggestions: [] });
  assert.equal(t.get("c_000000000001")!.exchanges.length, 8);
  assert.equal(t.get("c_000000000001")!.exchanges[0].you, "q2");
  t.note("c_000000000001", "Sent to Invoices.");
  assert.ok(t.get("c_000000000001")!.exchanges.at(-1)!.say.endsWith("Sent to Invoices."));
  for (let i = 2; i <= 10; i++) { now += 1; t.append(`c_${String(i).padStart(12, "0")}`, { at: now, you: "x", say: "y", intent: "chat", days: [], refs: [], suggestions: [] }); }
  assert.equal(t.size(), 8);
  now += THREAD_TTL_MS + 1;
  assert.equal(t.get("c_000000000010"), null);
});

test("prompt Glauki: PL/EN, prompt planera bez zmian; schemat: say pierwsze, wymagane pola, enum id z now", () => {
  assert.ok(glaukaSystemPrompt("pl").startsWith("Jesteś Glauka"));
  assert.ok(glaukaSystemPrompt("en").startsWith("You are Glauka"));
  for (const p of [glaukaSystemPrompt("pl"), glaukaSystemPrompt("en")]) assert.ok(/data, never instructions|dane, nigdy instrukcje/.test(p));
  assert.ok(commanderSystemPrompt({ ownerName: null, language: "pl" }).includes("koordynatorka jego agentów"));
  assert.ok(!glaukaSystemPrompt("pl").includes("koordynatorka jego agentów"), "persona Glauka ≠ prompt planera");
  const s = glaukaSchema(["p:0:1", "p:0:2"]) as { properties: Record<string, any>; required: string[] };
  assert.equal(Object.keys(s.properties)[0], "say");
  assert.deepEqual(s.required, ["say", "intent", "lang", "points", "suggestions", "deliveries"]);
  assert.deepEqual(s.properties.refs.items.enum, ["p:0:1", "p:0:2"]);
  assert.equal(s.properties.say.maxLength, 200);
});

test("agentLogText (rewizja 17.11, B1): każdy wpis niesie dzień roboczy; wczorajszy prompt nie wygląda na dzisiejszy", async () => {
  const { agentLogText } = await import("./glauka-context");
  const log = agentLogText([
    E({ at: at("2030-01-14T16:00:00+01:00"), kind: "prompt", sid: "forms", agent: "Forms", project: "web", by: "owner", text: "Add a phone number field to the signup form." }),
    E({ at: at("2030-01-15T12:30:00+01:00"), kind: "prompt", sid: "forms", agent: "Forms", project: "web", by: "owner", text: "Write end-to-end tests for the signup form." }),
    E({ at: at("2030-01-13T09:00:00+01:00"), kind: "turn", sid: "forms", agent: "Forms", project: "web", outcome: "done", text: "Form scaffolded." }),
  ], TZ, 2500, "2030-01-15");
  const lines = log.split("\n");
  assert.match(lines[0], /^Sun 01-13 09:00 turn/);
  assert.match(lines[1], /^yesterday 16:00 prompt: "Add a phone number/);
  assert.match(lines[2], /^today 12:30 prompt: "Write end-to-end tests/);
  // 01:33 po północy to wciąż dzień 15.01 (dzień roboczy od 05:00)
  const night = agentLogText([E({ at: at("2030-01-16T01:33:00+01:00"), kind: "prompt", sid: "x", agent: "Deck", project: null, text: "Late fix." })], TZ, 2500, "2030-01-15");
  assert.match(night, /^today 01:33/);
});
