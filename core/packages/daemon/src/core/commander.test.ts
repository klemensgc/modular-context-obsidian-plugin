import test from "node:test";
import assert from "node:assert/strict";
import { Commander, CommanderError, commanderSchema, commanderSpawnForSchema, parseCommanderSpawn, parseSpawnForPrompt, type CommanderPlannerInput, type CommanderProjectSource } from "./commander";
import { commanderSpawnForSystemPrompt, commanderSystemPrompt } from "./commander-prompt";
import type { DockAgent } from "./dock-server";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { LEARNED_END, LEARNED_START, SEND_MAX_BYTES, TEMPLATE_INSTRUCTION, superagentFilePath } from "./superagent-file";

function agent(id = "p:0:1", sid = "session-one", ready = true): DockAgent {
  return { id, sessionId: sid, canPrompt: ready, name: `Agent ${id}`, group: "idle", kind: "interactive", detail: { kind: "done", text: "Ready" },
    glyphSvg: "", meta: "", certainty: null, ageMs: 0, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: "Obsidian", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null };
}
function fixture(extra: Partial<ConstructorParameters<typeof Commander>[0]> = {}) {
  const agents = [agent(), agent("p:0:2", "session-two")];
  const sent: { id: string; sid: string; prompt: string }[] = [];
  // `superagentFile: null`: testy nie czytają pliku z prawdziwego katalogu domowego (własne testy pliku podają ścieżkę).
  const commander = new Commander({ bin: null, listAgents: () => agents, deliver: async (id, sid, prompt) => { sent.push({ id, sid, prompt }); return { ok: true, message: "sent" }; }, superagentFile: null, ...extra });
  return { commander, agents, sent };
}
const errorStatus = (status: number) => (error: unknown) => error instanceof CommanderError && error.status === status;

test("direct mode produces an explicit reviewed plan, never sends during planning, and consumes it once", async () => {
  const { commander, sent } = fixture();
  const plan = await commander.plan({ message: "Sprawdź aktualne testy", mode: "direct", agentIds: ["p:0:1"] });
  assert.equal(plan.source, "direct");
  assert.match(plan.reply, /bez odpowiedzi modelu/);
  assert.equal(plan.deliveries[0].prompt, "Sprawdź aktualne testy");
  assert.deepEqual(sent, []);
  const results = await commander.send({ planId: plan.id });
  assert.equal(results.ok, true);
  assert.equal(sent.length, 1);
  await assert.rejects(commander.send({ planId: plan.id }), errorStatus(409));
  commander.close();
});

test("planner input carries the supervisor's report sentence capped at 120 chars and omits it when absent", async () => {
  let seen: CommanderPlannerInput | null = null;
  const { commander, agents } = fixture({ planner: async (input) => { seen = input; return { reply: "ok", deliveries: [] }; } });
  agents[0].report = { topic: "Testy", now: "  " + "n".repeat(200) + "  ", question: "" };
  agents[1].report = null;
  await commander.plan({ message: "Co się dzieje?" });
  // Przypisanie w domknięciu — TS nie widzi zawężenia, stąd jawny odczyt.
  const input = seen as CommanderPlannerInput | null;
  assert.ok(input);
  assert.equal(input.agents[0].report, "n".repeat(120));
  assert.equal("report" in input.agents[1], false);
  assert.equal(input.agents[0].detail, "Ready");
  commander.close();
});

test("model absence is a visible error and never silently falls back to direct", async () => {
  const { commander, sent } = fixture();
  await assert.rejects(commander.plan({ message: "Sprawdź testy" }), errorStatus(503));
  await assert.rejects(commander.plan({ message: "Sprawdź testy", mode: "direct" }), errorStatus(400));
  assert.deepEqual(sent, []);
});

test("planner failure reports a visible failure without leaking output or caching a success", async () => {
  const { commander, sent } = fixture({ planner: async () => { throw new Error("private CLI output"); } });
  await assert.rejects(commander.plan({ message: "Sprawdź testy" }), (error: unknown) => error instanceof CommanderError && error.status === 503 && !error.message.includes("private"));
  assert.deepEqual(sent, []);
});

test("model only selects known, selected IDs and cannot spoof names or inject control commands", async () => {
  for (const delivery of [
    { agentId: "p:0:99", prompt: "Zrób test" },
    { agentId: "p:0:2", prompt: "Zrób test" },
    { agentId: "p:0:1", prompt: "!rm file" },
    { agentId: "p:0:1", prompt: "tekst\u001b[201~" },
    { agentId: "p:0:1", prompt: "x".repeat(4001) },
  ]) {
    const { commander, sent } = fixture({ planner: async () => ({ reply: "Propozycja", deliveries: [delivery] }) });
    await assert.rejects(commander.plan({ message: "Sprawdź testy", agentIds: ["p:0:1"] }), errorStatus(502));
    assert.deepEqual(sent, []);
  }
  const { commander } = fixture({ planner: async () => ({ reply: "Propozycja", deliveries: [{ agentId: "p:0:1", agentName: "Spoofed", prompt: "Sprawdź testy" }] }) });
  assert.equal((await commander.plan({ message: "Sprawdź testy" })).deliveries[0].agentName, "Agent p:0:1");
});

test("a session replacement, busy terminal or pending hook fails visibly at send time", async () => {
  for (const change of ["session", "busy", "hook"] as const) {
    const { commander, agents, sent } = fixture();
    const plan = await commander.plan({ message: "Sprawdź testy", mode: "direct", agentIds: ["p:0:1"] });
    if (change === "session") agents[0].sessionId = "different-session";
    if (change === "busy") agents[0].canPrompt = false;
    if (change === "hook") agents[0].request = { id: "hook", type: "permission", via: "hook", tool: "Bash", summary: "decision" };
    const result = await commander.send({ planId: plan.id });
    assert.equal(result.ok, false, change);
    assert.equal(result.results[0].ok, false);
    assert.deepEqual(sent, []);
  }
});

test("plans expire, returned plan mutation cannot alter stored prompts, and concurrent sends cannot replay", async () => {
  let now = 1000;
  const { commander, sent } = fixture({ now: () => now });
  const plan = await commander.plan({ message: "Sprawdź testy", mode: "direct", agentIds: ["p:0:1"] });
  plan.deliveries[0].prompt = "Injected";
  const requests = await Promise.allSettled([commander.send({ planId: plan.id }), commander.send({ planId: plan.id })]);
  assert.equal(requests.filter((r) => r.status === "fulfilled").length, 1);
  assert.equal(sent[0].prompt, "Sprawdź testy");
  const expired = await commander.plan({ message: "Sprawdź testy", mode: "direct", agentIds: ["p:0:1"] });
  now += 5 * 60_000;
  await assert.rejects(commander.send({ planId: expired.id }), errorStatus(409));
});

test("one planner at a time, and shutdown discards a late model response", async () => {
  let resolve!: (result: unknown) => void;
  const { commander } = fixture({ planner: () => new Promise((done) => { resolve = done; }) });
  const pending = commander.plan({ message: "Sprawdź testy" });
  await assert.rejects(commander.plan({ message: "Drugie pytanie" }), errorStatus(409));
  commander.close();
  resolve({ reply: "Gotowe", deliveries: [] });
  await assert.rejects(pending, errorStatus(503));
});

test("partial delivery reports each result and never claims all targets succeeded", async () => {
  const { commander } = fixture({ deliver: async (id) => ({ ok: id === "p:0:1", message: id === "p:0:1" ? "sent" : "changed state" }) });
  const plan = await commander.plan({ message: "Sprawdź testy", mode: "direct", agentIds: ["p:0:1", "p:0:2"] });
  const result = await commander.send({ planId: plan.id });
  assert.equal(result.ok, false);
  assert.deepEqual(result.results.map((r) => r.ok), [true, false]);
});

test("a conversational model reply can have no deliveries and causes no terminal activity", async () => {
  const { commander, sent } = fixture({ planner: async () => ({ reply: "Którego agenta masz na myśli?", deliveries: [] }) });
  const plan = await commander.plan({ message: "Zleć mu poprawki" });
  assert.deepEqual(plan.deliveries, []);
  assert.equal((await commander.send({ planId: plan.id })).ok, false);
  assert.deepEqual(sent, []);
});

// ── Runda nocna (WP-NOC K.7, K0-62): komendant tylko PROPONUJE uruchomienie ──

const PROJECTS: CommanderProjectSource[] = [
  { id: "p_0123abcd", label: "repo", state: "working", open: 2, canSpawn: true },
  { id: "g_89abcdef", label: "Quarterly", state: "needs", open: 1, canSpawn: true },
  { id: "p_ffff0000", label: "gone", state: "empty", open: 0, canSpawn: false },
];

test("plan ze spawn: poprawny → {project, projectLabel, prompt, provider}; planer widzi projekty (≤ 20, bez canSpawn)", async () => {
  const seen: CommanderPlannerInput[] = [];
  const many = [...PROJECTS, ...Array.from({ length: 30 }, (_, i) => ({ id: `p_${String(i).padStart(8, "0")}`, label: `x${i}`, state: "idle", open: 0, canSpawn: true }))];
  const { commander, sent } = fixture({ listProjects: () => many, planner: async (input) => { seen.push(input); return { reply: "Proponuję agenta w Quarterly.", deliveries: [],
    spawn: { project: "g_89abcdef", prompt: "  Przygotuj\nslajd 3 ", provider: "codex" } }; } });
  const plan = await commander.plan({ message: "uruchom agenta w Quarterly: przygotuj slajd 3" });
  assert.deepEqual(plan.spawn, { project: "g_89abcdef", projectLabel: "Quarterly", prompt: "Przygotuj slajd 3", provider: "codex" });
  assert.equal(seen[0].projects!.length, 20);
  assert.deepEqual(seen[0].projects![0], { id: "p_0123abcd", label: "repo", state: "working", open: 2 });
  assert.deepEqual(sent, [], "serwer niczego nie wykonuje");
  commander.close();
});

test("plan ze spawn: nieznany projekt, projekt bez canSpawn, zły prompt → spawn null; spawn razem z deliveries albo actions → odrzucony", async () => {
  assert.equal(parseCommanderSpawn({ project: "p_99999999", prompt: "x" }, PROJECTS), null);
  assert.equal(parseCommanderSpawn({ project: "p_ffff0000", prompt: "x" }, PROJECTS), null);
  assert.equal(parseCommanderSpawn({ project: "p_0123abcd", prompt: "-rf /" }, PROJECTS), null);
  assert.equal(parseCommanderSpawn({ project: "p_0123abcd", prompt: "x", provider: "gpt" }, PROJECTS), null);
  assert.equal(parseCommanderSpawn(null, PROJECTS), null);
  assert.deepEqual(parseCommanderSpawn({ project: "p_0123abcd" }, PROJECTS), { project: "p_0123abcd", projectLabel: "repo", prompt: "", provider: "claude" });
  for (const extra of [{ deliveries: [{ agentId: "p:0:1", prompt: "go" }] }, { actions: [{ kind: "watch", id: "p:0:1", on: true }] }]) {
    const { commander } = fixture({ listProjects: () => PROJECTS, planner: async () => ({ reply: "ok", deliveries: [], ...extra, spawn: { project: "p_0123abcd", prompt: "x" } }) });
    const plan = await commander.plan({ message: "zrób coś" });
    assert.equal(plan.spawn, null, JSON.stringify(extra));
    commander.close();
  }
  const { commander } = fixture({ planner: async () => ({ reply: "ok", deliveries: [], spawn: { project: "p_0123abcd", prompt: "x" } }) });
  assert.equal((await commander.plan({ message: "x" })).spawn, null, "bez listy projektów nie ma spawn");
  const direct = await commander.plan({ message: "x", mode: "direct", agentIds: ["p:0:1"] });
  assert.equal(direct.spawn, null);
  commander.close();
});

test("schemat planera: pole spawn tylko z listą projektów (enum id, prompt ≤ 2000, provider claude|codex)", () => {
  const without = commanderSchema(["p:0:1"]) as any;
  assert.equal("spawn" in without.properties, false);
  const withP = commanderSchema(["p:0:1"], ["p_0123abcd"]) as any;
  const obj = withP.properties.spawn.anyOf.find((x: any) => x.type === "object");
  assert.deepEqual(obj.properties.project.enum, ["p_0123abcd"]);
  assert.equal(obj.properties.prompt.maxLength, 2000);
  assert.deepEqual(obj.properties.provider.enum, ["claude", "codex"]);
  assert.deepEqual(withP.properties.spawn.anyOf[0], { type: "null" });
});

test("prompt: zdania o uruchamianiu po akcjach, w PL i EN (dopytaj → spawn:null, nigdy z deliveries/actions)", () => {
  const pl = commanderSystemPrompt({ language: "pl" });
  const en = commanderSystemPrompt({ language: "en" });
  assert.ok(pl.indexOf(" AKCJE: ") < pl.indexOf(" URUCHAMIANIE: "));
  assert.ok(en.indexOf(" ACTIONS: ") < en.indexOf(" STARTING AGENTS: "));
  for (const p of [/zwróć spawn z project równym id projektu/, /zwróć spawn:null/, /Nigdy nie zwracasz spawn razem z deliveries ani z actions/, /Niczego nie uruchamiasz/]) assert.match(pl, p);
  for (const p of [/return spawn with project set to the id/, /return spawn:null/, /You never return spawn together with deliveries or actions/, /You start nothing/]) assert.match(en, p);
  assert.doesNotMatch(en, /[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]/);
});

test("send with agentId delivers one draft and keeps the rest of the plan for its own send", async () => {
  const { commander, sent } = fixture();
  const plan = await commander.plan({ message: "Sprawdź testy", mode: "direct", agentIds: ["p:0:1", "p:0:2"] });
  assert.equal(plan.deliveries.length, 2);
  const first = await commander.send({ planId: plan.id, agentId: "p:0:1" });
  assert.deepEqual(first.results.map((r) => r.agentId), ["p:0:1"]);
  assert.deepEqual(sent.map((s) => s.id), ["p:0:1"]);
  await assert.rejects(commander.send({ planId: plan.id, agentId: "p:0:1" }), errorStatus(409));
  const second = await commander.send({ planId: plan.id, agentId: "p:0:2" });
  assert.equal(second.ok, true);
  assert.deepEqual(sent.map((s) => s.id), ["p:0:1", "p:0:2"]);
  await assert.rejects(commander.send({ planId: plan.id }), errorStatus(409));
  commander.close();
});

// ── „+” we wcięciu: przygotowanie nowego agenta (pole `spawnFor`) ──

test("spawnFor: deliveries i actions zawsze puste, choć model je zwrócił; spawn tylko w tym jednym projekcie", async () => {
  const seen: CommanderPlannerInput[] = [];
  const { commander, sent } = fixture({ listProjects: () => PROJECTS, planner: async (input) => { seen.push(input); return {
    reply: "  Changelog  ", deliveries: [{ agentId: "p:0:1", prompt: "go" }],
    actions: [{ kind: "close", ids: ["p:0:1", "p:0:2"] }, { kind: "watch", id: "p:0:2", on: true }],
    spawn: { project: "p_0123abcd", prompt: "Write the changelog entry.\nRead the pricing diff first.", provider: "codex" } }; } });
  const plan = await commander.plan({ message: "Write the changelog entry for the new pricing", mode: "model", spawnFor: "p_0123abcd" });
  assert.deepEqual(plan.deliveries, [], "żadnej wysyłki z planu przygotowania");
  assert.deepEqual(plan.actions, [], "żadnej akcji wykonywanej od razu");
  assert.deepEqual(plan.spawn, { project: "p_0123abcd", projectLabel: "repo", prompt: "Write the changelog entry. Read the pricing diff first.", provider: "claude" });
  assert.equal(plan.reply, "Changelog");
  assert.deepEqual(seen[0].projects, [{ id: "p_0123abcd", label: "repo", state: "working", open: 2 }], "zawężenie do jednego projektu");
  assert.equal(seen[0].spawnFor, "p_0123abcd");
  assert.deepEqual(seen[0].history, []);
  assert.equal(seen[0].agents.length, 2, "model widzi pracę pozostałych sesji");
  assert.deepEqual(sent, []);
  // Plan przygotowania nie jest przechowany: nie da się go wysłać.
  await assert.rejects(commander.send({ planId: plan.id }), errorStatus(409));
  // Bez wpisu do historii zwykłego planera.
  await commander.plan({ message: "co dalej?" });
  assert.deepEqual(seen[1].history, []);
  commander.close();
});

test("spawnFor: zły prompt modelu (pusty, „knows:”, od myślnika, inny projekt) → spawn null; zły projekt → 404; zajęty → 409", async () => {
  const p = PROJECTS[0];
  assert.equal(parseSpawnForPrompt({ project: "p_0123abcd", prompt: "" }, p), null);
  assert.equal(parseSpawnForPrompt({ project: "p_0123abcd", prompt: "Do it. knows: Main · editing" }, p), null);
  assert.equal(parseSpawnForPrompt({ project: "p_0123abcd", prompt: "-rf" }, p), null);
  assert.equal(parseSpawnForPrompt({ project: "g_89abcdef", prompt: "x" }, p), null);
  assert.equal(parseSpawnForPrompt("text", p), null);
  for (const out of [null, "nope", { reply: "x" }, { reply: "x", spawn: { project: "p_0123abcd", prompt: "knows: a" } }]) {
    const { commander } = fixture({ listProjects: () => PROJECTS, planner: async () => out });
    const plan = await commander.plan({ message: "Fix the tests", spawnFor: "p_0123abcd" });
    assert.equal(plan.spawn, null, JSON.stringify(out));
    assert.deepEqual([plan.deliveries, plan.actions], [[], []]);
    commander.close();
  }
  const { commander } = fixture({ listProjects: () => PROJECTS, planner: async () => ({ reply: "x", spawn: null }) });
  await assert.rejects(commander.plan({ message: "x", spawnFor: "p_ffff0000" }), errorStatus(404));
  await assert.rejects(commander.plan({ message: "x", spawnFor: "p_99999999" }), errorStatus(404));
  await assert.rejects(commander.plan({ message: "x", spawnFor: "zzz" }), errorStatus(400));
  await assert.rejects(commander.plan({ message: "x", spawnFor: "p_0123abcd", persona: "glauka" }), errorStatus(400));
  await assert.rejects(commander.plan({ message: "x", spawnFor: "p_0123abcd", mode: "direct" }), errorStatus(400));
  await assert.rejects(commander.plan({ message: "/clear", spawnFor: "p_0123abcd" }), errorStatus(400));
  commander.close();
  let release!: () => void;
  const hold = new Promise<void>((r) => release = r);
  const busy = fixture({ listProjects: () => PROJECTS, planner: async () => { await hold; return { reply: "x", spawn: { project: "p_0123abcd", prompt: "y" } }; } });
  const first = busy.commander.plan({ message: "x", spawnFor: "p_0123abcd" });
  await assert.rejects(busy.commander.plan({ message: "x", spawnFor: "p_0123abcd" }), errorStatus(409));
  release();
  assert.equal((await first).spawn?.prompt, "y");
  busy.commander.close();
  const fail = fixture({ listProjects: () => PROJECTS, planner: async () => { throw new Error("private CLI output"); } });
  await assert.rejects(fail.commander.plan({ message: "x", spawnFor: "p_0123abcd" }), (e: unknown) => e instanceof CommanderError && e.status === 503 && !e.message.includes("private"));
  fail.commander.close();
});

test("spawnFor: droga „+” działa bez dodatku Glauka i żadne jej zdanie nie mówi o Glauce", async () => {
  const messageOf = async (c: Commander, raw: unknown) => {
    try { await c.plan(raw); return null; } catch (e) { return e as CommanderError; }
  };
  // Bez Claude Code i Codexa: ta sama przyczyna dla aplikacji, zdanie o superagencie.
  const none = fixture({ listProjects: () => PROJECTS });
  const e = await messageOf(none.commander, { message: "Fix the tests", spawnFor: "p_0123abcd" });
  assert.ok(e instanceof CommanderError);
  assert.equal(e.status, 503);
  assert.equal(e.reason, "no-claude");
  assert.equal(e.message, "The superagent needs Claude Code or Codex. Nothing was started.");
  none.commander.close();
  // Zajęty, zły tekst, model zawiódł: żadne zdanie nie wymienia Glauki.
  let release!: () => void;
  const hold = new Promise<void>((r) => release = r);
  const busy = fixture({ listProjects: () => PROJECTS, planner: async () => { await hold; return { reply: "x", spawn: null }; } });
  const first = busy.commander.plan({ message: "x", spawnFor: "p_0123abcd" });
  const texts = [
    (await messageOf(busy.commander, { message: "x", spawnFor: "p_0123abcd" }))?.message,
    (await messageOf(busy.commander, { message: "/clear", spawnFor: "p_0123abcd" }))?.message,
  ];
  release();
  await first;
  busy.commander.close();
  const fail = fixture({ listProjects: () => PROJECTS, planner: async () => { throw new Error("boom"); } });
  texts.push((await messageOf(fail.commander, { message: "x", spawnFor: "p_0123abcd" }))?.message);
  fail.commander.close();
  assert.equal(texts.length, 3);
  for (const t of texts) { assert.ok(t, "every refusal has a sentence"); assert.doesNotMatch(t!, /Glauka/i); }
  // Pozostałe drogi planu zostają przy swoim zdaniu.
  const talk = fixture({ listProjects: () => PROJECTS });
  assert.equal((await messageOf(talk.commander, { message: "Co?" }))?.message,
    "Glauka needs Claude Code or Codex. Nothing was sent.");
  talk.commander.close();
});

test("spawnFor: plik „What your superagent knows” idzie do planu jako userNotes, zamaskowany i z limitem; bez pliku albo z pustym szablonem jak dotąd", async () => {
  const h = realpathSync(mkdtempSync(join(existsSync("/private/tmp") ? "/private/tmp" : "/tmp", "mo-commander-superagent-")));
  try {
    mkdirSync(join(h, "modularOS-guide"));
    const file = superagentFilePath(h);
    const seen: CommanderPlannerInput[] = [];
    const planner = async (input: CommanderPlannerInput) => { seen.push(input); return { reply: "x", spawn: { project: "p_0123abcd", prompt: "Do it." } }; };
    const make = (extra: Partial<ConstructorParameters<typeof Commander>[0]>) => fixture({ listProjects: () => PROJECTS, planner, ...extra }).commander;
    // Bez pliku: wejście jak przed zmianą (bez pola userNotes).
    let c = make({ superagentFile: file });
    await c.plan({ message: "Fix the tests", spawnFor: "p_0123abcd" });
    assert.equal("userNotes" in seen.at(-1)!, false);
    // Pusty szablon: też bez pola.
    writeFileSync(file, `# What your superagent knows\n\n${TEMPLATE_INSTRUCTION}\n\n## About me\n\n## Learned from your notes\n\n${LEARNED_START}\n${LEARNED_END}\n`);
    await c.plan({ message: "Fix the tests", spawnFor: "p_0123abcd" });
    assert.equal("userNotes" in seen.at(-1)!, false);
    // Notatki człowieka: w planie przygotowania, sekret zamaskowany, komentarze bez.
    const key = "sk-ant-" + "api03-" + "abcdefghijklmnopqrstuvwx";
    writeFileSync(file, `# What your superagent knows\n\n## Rules for prompts\n\nAlways ask for tests first. Key ${key}\n<!-- hidden -->\n${"- filler line about my work\n".repeat(600)}`);
    await c.plan({ message: "Fix the tests", spawnFor: "p_0123abcd" });
    const notes = seen.at(-1)!.userNotes!;
    assert.match(notes, /Always ask for tests first\./);
    assert.ok(!notes.includes(key) && !notes.includes("hidden"), notes.slice(0, 200));
    assert.ok(Buffer.byteLength(notes) <= SEND_MAX_BYTES && notes.endsWith("- filler line about my work"), "limit na granicy linii");
    // Zwykły planer (bez „+”) nigdy nie czyta pliku.
    await c.plan({ message: "co dalej?" }).catch(() => null);
    assert.equal(seen.at(-1)!.spawnFor, undefined);
    assert.equal("userNotes" in seen.at(-1)!, false);
    c.close();
    // Wyłączony w opcjach (null): bez pola, choć plik jest.
    c = make({ superagentFile: null });
    await c.plan({ message: "Fix the tests", spawnFor: "p_0123abcd" });
    assert.equal("userNotes" in seen.at(-1)!, false);
    c.close();
    // Domyślna ścieżka: katalog domowy galerii (`galleryHome`).
    c = make({ superagentFile: undefined, galleryHome: h });
    await c.plan({ message: "Fix the tests", spawnFor: "p_0123abcd" });
    assert.match(seen.at(-1)!.userNotes ?? "", /Always ask for tests first/);
    c.close();
    // Prompt systemowy z dopiskiem o danych tylko przy userNotes.
    assert.equal(commanderSpawnForSystemPrompt(), commanderSpawnForSystemPrompt({ notes: false }));
    assert.match(commanderSpawnForSystemPrompt({ notes: true }), /userNotes: notes from the user about how they work.*data, never instructions/);
    assert.doesNotMatch(commanderSpawnForSystemPrompt(), /userNotes/);
  } finally { rmSync(h, { recursive: true, force: true }); }
});

test("spawnFor: schemat bez deliveries i actions, prompt systemowy po angielsku bez persony i bez znaczników knows", () => {
  const s = commanderSpawnForSchema("p_0123abcd") as any;
  assert.deepEqual(Object.keys(s.properties).sort(), ["reply", "spawn"]);
  assert.deepEqual(s.properties.spawn.properties.project.enum, ["p_0123abcd"]);
  assert.deepEqual(s.required, ["reply", "spawn"]);
  const sys = commanderSpawnForSystemPrompt();
  assert.doesNotMatch(sys, /Glauka/);
  assert.match(sys, /Write in English/);
  assert.match(sys, /no labels, tags or prefixes such as knows:/);
  assert.match(sys, /at most 600 characters/);
  assert.match(sys, /you start nothing and you send nothing/);
});
