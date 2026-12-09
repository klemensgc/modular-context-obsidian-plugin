/** Superagent = model widgetu: planer Glauki
 *  widzi wyłącznie zbiór „moich” (`mine.visible` + „Recent” bez `stale`), w kolejności „co teraz” i z wiekiem, a cele
 *  deliveries/actions są ograniczone do tych samych wierszy. Migawka przykładowa, z wymyślonymi nazwami.
 *  Planer to atrapa (`planner`), prawdziwe `claude -p` nie startuje. */
import test from "node:test";
import assert from "node:assert/strict";
import { Commander, CommanderError, commanderAge, commanderScope, type CommanderPlannerInput } from "./commander";
import { commanderSystemPrompt } from "./commander-prompt";
import { computeMine } from "./mine";
import { TIDY_DEFAULTS, type RowTidy } from "./tidy";
import type { DockAgent, DockGroup } from "./dock-server";

const NOW = 1_800_000_000_000;
const MIN = 60_000;
const H = 60 * MIN;
const SID = (n: number) => `bbbbbbbb-1111-4222-8333-${String(n).padStart(12, "0")}`;

function row(id: string, sid: number, name: string, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  const ageMs = over.ageMs ?? 1_000;
  return { id, sessionId: SID(sid), name, glyphSvg: "", group, kind: "interactive", detail: { kind: "doing", text: `${name}: stan` },
    meta: "", certainty: null, ageMs, elapsedMs: null, inPlugin: id.startsWith("p:"), active: false, workflows: [],
    where: id.startsWith("p:") ? "Obsidian · terminal 1/3" : "Terminal · ttys004", verdict: null, judging: false, empty: false,
    nudge: null, lastNudge: null, lastActive: NOW - ageMs, canPrompt: group === "done" || group === "idle", ...over } as DockAgent;
}

/** Migawka przykładowa: 1 pracujący, 1 skończony nieobejrzany, 1 czekający w terminalu Obsidiana, 3 stare pytania
 *  (sesje bez terminala, 13–20 h), 30 starych: 15 zamkniętych i 15 bezczynnych od 2–16 dni. `recent` dokłada świeżo
 *  bezczynne sesje spoza pluginu (trafiają do „Recent”). */
function snapshot(recent = 0): { rows: DockAgent[]; tidy: Map<string, RowTidy> } {
  const rows: DockAgent[] = [
    row("p:0:1", 1, "Raport kwartalny", "working", { ageMs: 2_000, elapsedMs: 4 * MIN, canPrompt: false }),
    row("p:0:2", 2, "Szkic oferty", "done", { ageMs: 25 * MIN }),
    row("p:0:3", 3, "Migracja bazy", "needs", { ageMs: 12 * MIN, canPrompt: false }),
  ];
  [13, 15, 20].forEach((h, i) => rows.push(row(`c:${SID(10 + i)}`, 10 + i, `Stare pytanie ${i + 1}`, "needs", { ageMs: h * H, canPrompt: false })));
  for (let i = 0; i < 30; i++) {
    const days = 2 + (i % 15);
    rows.push(row(`c:${SID(20 + i)}`, 20 + i, `Dawna sesja ${i + 1}`, "idle", { ageMs: days * 24 * H, ...(i < 15 ? { closed: true } : {}) }));
  }
  for (let i = 0; i < recent; i++) rows.push(row(`c:${SID(60 + i)}`, 60 + i, `Wczorajszy przegląd ${i + 1}`, "idle", { ageMs: (3 + i) * H }));
  const tidy = new Map<string, RowTidy>([["p:0:2", { doneAt: NOW - 25 * MIN, seenAt: null }]]);
  return { rows, tidy };
}

function commanderFor(rows: DockAgent[], tidy: Map<string, RowTidy>, output: unknown = { reply: "ok", deliveries: [] }, withMine = true) {
  const seen: CommanderPlannerInput[] = [];
  const commander = new Commander({
    bin: null, now: () => NOW, listAgents: () => rows,
    deliver: async () => ({ ok: true, message: "sent" }),
    planner: async (input) => { seen.push(input); return output; },
    ...(withMine ? { mine: (r: readonly DockAgent[]) => computeMine(r, { now: NOW, rules: { ...TIDY_DEFAULTS }, flags: () => ({ pinned: false, bell: false }), tidy: (a) => tidy.get(a.id) ?? {} }) } : {}),
  });
  return { commander, seen };
}

test("migawka przykładowa: kontekst = 3 aktywni (pracuje, czeka, nieobejrzany) z wiekiem; bez stale, zamkniętych i ogona historii", async () => {
  const { rows, tidy } = snapshot();
  const { commander, seen } = commanderFor(rows, tidy);
  await commander.plan({ message: "Zrób przegląd wszystkich moich agentów teraz." });
  const input = seen[0];
  assert.deepEqual(input.agents.map((a) => [a.name, a.group, a.list, a.age, a.unseen ?? false]), [
    ["Raport kwartalny", "working", "main", "4 min", false],
    ["Migracja bazy", "needs", "main", "12 min", false],
    ["Szkic oferty", "done", "main", "25 min", true],
  ], "kolejność „co teraz”: pracuje → czeka → skończył nieobejrzany");
  assert.equal(input.agents.some((a) => /Stare pytanie|Dawna sesja/.test(a.name)), false);
  assert.equal(input.agents.filter((a) => a.list === "recent").length, 0, "nic więcej → model nie ma kogo liczyć w „i N innych”");
  commander.close();
});

test("„i N innych” tylko z Recent: świeżo bezczynni spoza pluginu idą na koniec jako recent, zwięźle (detail ≤ 80, bez report)", async () => {
  const { rows, tidy } = snapshot(2);
  const long = rows.find((a) => a.name === "Wczorajszy przegląd 1")!;
  long.detail = { kind: "doing", text: "d".repeat(300) };
  long.report = { topic: "t", now: "zdanie nadzorcy", question: "" };
  const { commander, seen } = commanderFor(rows, tidy);
  await commander.plan({ message: "Co się dzieje?" });
  const input = seen[0];
  assert.deepEqual(input.agents.map((a) => [a.name, a.list, a.age]), [
    ["Raport kwartalny", "main", "4 min"], ["Migracja bazy", "main", "12 min"], ["Szkic oferty", "main", "25 min"],
    ["Wczorajszy przegląd 1", "recent", "3 h"], ["Wczorajszy przegląd 2", "recent", "4 h"],
  ]);
  const r = input.agents[3];
  assert.equal(r.detail.length, 80);
  assert.equal("report" in r, false);
  commander.close();
});

test("cele superagenta tylko z „moich”: delivery albo close do stale lub dawnej sesji = 502, do aktywnego przechodzi", async () => {
  const { rows, tidy } = snapshot(1);
  const stale = `c:${SID(10)}`, old = `c:${SID(40)}`;
  for (const output of [
    { reply: "x", deliveries: [{ agentId: stale, prompt: "Odpowiedz" }] },
    { reply: "x", deliveries: [], actions: [{ kind: "close", ids: [old] }] },
    { reply: "x", deliveries: [], actions: [{ kind: "watch", id: stale, on: true }] },
  ]) {
    const { commander } = commanderFor(rows, tidy, output);
    await assert.rejects(commander.plan({ message: "zamknij stare" }), (e: unknown) => e instanceof CommanderError && e.status === 502, JSON.stringify(output));
    commander.close();
  }
  const ok = commanderFor(rows, tidy, { reply: "Zamykam skończone.", deliveries: [], actions: [{ kind: "close", ids: ["p:0:2", `c:${SID(60)}`] }] });
  assert.deepEqual((await ok.commander.plan({ message: "zamknij skończone" })).actions, [{ kind: "close", ids: ["p:0:2", `c:${SID(60)}`] }]);
  const send = commanderFor(rows, tidy, { reply: "Proponuję.", deliveries: [{ agentId: "p:0:2", prompt: "Dopisz testy" }] });
  assert.equal((await send.commander.plan({ message: "każ dopisać testy" })).deliveries[0].agentName, "Szkic oferty");
  ok.commander.close(); send.commander.close();
});

test("zgodność: jawne agentIds (wybór na tablicy) i tryb direct bez zmian; bez `mine` albo przy wyjątku — dawny kontekst", async () => {
  const { rows, tidy } = snapshot();
  const stale = `c:${SID(11)}`;
  const { commander, seen } = commanderFor(rows, tidy);
  const direct = await commander.plan({ message: "Sprawdź", mode: "direct", agentIds: [stale] });
  assert.deepEqual(direct.deliveries.map((d) => d.agentId), [stale], "jawny wybór człowieka nie jest filtrowany");
  await commander.plan({ message: "Co tu?", agentIds: [stale] });
  assert.deepEqual(seen[0].agents.map((a) => a.id), [stale]);
  assert.equal("list" in seen[0].agents[0], false, "jawny wybór: kształt wiersza jak dotąd");
  commander.close();
  const old = commanderFor(rows, tidy, undefined, false);
  await old.commander.plan({ message: "Co się dzieje?" });
  assert.equal(old.seen[0].agents.length, 36, "bez `mine` planer widzi wszystkie wiersze (≤ 64), jak przed zmianą");
  assert.deepEqual(Object.keys(old.seen[0].agents[0]).sort(), ["canPrompt", "detail", "group", "id", "name"]);
  old.commander.close();
  const broken = new Commander({ bin: null, now: () => NOW, listAgents: () => rows, deliver: async () => ({ ok: true, message: "" }),
    mine: () => { throw new Error("tidy"); }, planner: async (input) => { seen.push(input); return { reply: "ok", deliveries: [] }; } });
  await broken.plan({ message: "Co się dzieje?" });
  assert.equal(seen.at(-1)!.agents.length, 36, "wyjątek modelu sprzątania nie wywraca planu");
  broken.close();
});

test("koszt: przy migawce przykładowej kontekst (prompt + wejście) jest krótszy niż dawny; reguły TERAZ tylko przy polach list", async () => {
  const { rows, tidy } = snapshot(2);
  const before = commanderFor(rows, tidy, undefined, false), after = commanderFor(rows, tidy);
  await before.commander.plan({ message: "Zrób przegląd" });
  await after.commander.plan({ message: "Zrób przegląd" });
  for (const language of ["pl", "en"] as const) {
    const oldSize = commanderSystemPrompt({ language }).length + JSON.stringify(before.seen[0]).length;
    const newSize = commanderSystemPrompt({ language, mine: true }).length + JSON.stringify(after.seen[0]).length;
    // Krótkie opisy atrapy (prawdziwy detail ma do 300 znaków na wiersz): już tu 33 wiersze mniej przeważają dopisek reguł.
    assert.ok(newSize < oldSize, `${language}: ${newSize} < ${oldSize}`);
  }
  const pl = commanderSystemPrompt({ language: "pl", mine: true });
  assert.ok(pl.startsWith(commanderSystemPrompt({ language: "pl" })), "dopisek na końcu, reszta promptu bez zmian");
  assert.match(pl, / TERAZ: .*czeka od 12 min.*i N innych liczy wyłącznie niewymienione wiersze z agents/);
  assert.match(commanderSystemPrompt({ language: "en", mine: true }), / NOW: .*waiting for 12 min.*and N others counts only unnamed rows from agents/);
  assert.doesNotMatch(commanderSystemPrompt({ language: "pl" }), / TERAZ: /);
  before.commander.close(); after.commander.close();
});

test("commanderAge i commanderScope: progi wieku, brak widoku = null, zamknięte i puste odpadają nawet z widoku", () => {
  assert.deepEqual([0, 59_000, MIN, 59 * MIN, H, 47 * H, 48 * H, 10 * 24 * H].map(commanderAge), ["<1 min", "<1 min", "1 min", "59 min", "1 h", "47 h", "2 d", "10 d"]);
  assert.equal(commanderAge(null), null);
  assert.equal(commanderAge(-5), null);
  assert.equal(commanderScope([], null), null);
  const a = row("p:0:1", 1, "A", "done"), b = row("p:0:2", 2, "B", "idle", { closed: true }), c = row("p:0:3", 3, "C", "idle", { empty: true });
  const view = { visible: ["p:0:1", "p:0:2", "p:0:3", "p:0:9"], others: [], pinned: [], pins: {}, hideAfterMs: 0, othersWaiting: [], autoBell: [] };
  assert.deepEqual(commanderScope([a, b, c], view)!.map((s) => s.agent.id), ["p:0:1"]);
});
