/** WP1-E4 (spec D2 v2 §5.1–5.3, §6.3, §10.1; K0-26): magazyn `routines.json` — pusty v1 bez pliku,
 *  uszkodzony → `.bad-<ts>`, `version: 2` → tylko-do-odczytu i plik nietknięty, migracja wstrzyknięta,
 *  sanityzacja, `rev` przez restart, limity 50/10/200/50/40, wygasanie 14 i 90 dni, `textFps` w
 *  `dismissed` i `from`, `mode` domyślnie `default`, zapis atomowy bez `.tmp`, `validateDraft`.
 *  Izolacja (K0-37): wyłącznie katalogi tymczasowe, zegar wstrzyknięty, bez `claude`. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, readFile, readdir, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fingerprint, templateRev } from "./routine-text";
import { dueRoutines, type ScheduleRoutine } from "./routine-schedule";
import {
  DISMISSED_TTL_MS, MAX_DISMISSED, MAX_EVIDENCE, MAX_EXCLUDED, MAX_OPEN_PROPOSALS, MAX_ROUTINES, PROPOSAL_ID_RE,
  PROPOSAL_TTL_MS, ROUTINE_ID_RE, RoutineStore, RoutineStoreError, SAMPLE_MAX_CHARS, STORE_MAX_BYTES, SUPPORTED_VERSION,
  emptyDetector, validateDraft, type Migration, type Proposal, type RoutineStoreOptions,
} from "./routine-store";

const DAY = 86_400_000;
const T0 = Date.UTC(2026, 9, 26, 8, 0, 0);
const PID = "p_9c1e7a20";
const PID2 = "p_0badc0de";
const PROJ = { root: "/Users/test/Desktop/proj", label: "proj" };
const PROJ2 = { root: "/Users/test/Desktop/inny", label: "inny" };
const TEMPLATE = "Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia bez odpowiedzi od {{dni}} dni.";

type LogEntry = { event: string; fields?: Record<string, string | number | boolean | null> };

interface Ctx {
  d: string;
  file: string;
  clock: { t: number };
  logs: LogEntry[];
  s: RoutineStore;
  open: (opts?: RoutineStoreOptions) => Promise<RoutineStore>;
}

/** Magazyn w świeżym katalogu tymczasowym; `open()` = drugi proces na tym samym pliku (restart). */
async function setup(opts: RoutineStoreOptions = {}, before?: (file: string) => Promise<void>): Promise<Ctx> {
  const d = await mkdtemp(join(tmpdir(), "mc-rt-"));
  const file = join(d, "routines.json");
  const clock = { t: T0 };
  const logs: LogEntry[] = [];
  const open = async (o: RoutineStoreOptions = {}) => {
    const s = new RoutineStore(file, { now: () => clock.t, log: (event, fields) => logs.push({ event, fields }), ...opts, ...o });
    await s.load();
    return s;
  };
  if (before) await before(file);
  return { d, file, clock, logs, s: await open(), open };
}

function draft(over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    title: "Przegląd zgłoszeń Acme", projectId: PID, template: TEMPLATE,
    placeholders: [{ name: "dni", label: "Ile dni bez kontaktu", example: "14" }], trigger: "manual", ...over,
  };
}

function proposalInput(over: Record<string, unknown> = {}, evidence: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    title: "Podsumowanie CI", projectId: PID, root: PROJ.root, projectLabel: "proj",
    template: "Zrób podsumowanie nieudanych buildów z ostatniej doby i wypisz, co wymaga poprawki.", placeholders: [],
    trigger: "manual", reminder: null,
    evidence: { count: 5, days: 4, first: T0 - 10 * DAY, last: T0 - DAY, ns: [1201, 1250], textFps: ["a1b2c3d4e5f6"], samples: ["Zrób podsumowanie CI"], ...evidence },
    reason: "5 razy w 4 dni.", ...over,
  };
}

const fpHex = (i: number) => i.toString(16).padStart(12, "0");
const pidHex = (i: number) => `p_${i.toString(16).padStart(8, "0")}`;
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const readJson = async (file: string) => JSON.parse(await readFile(file, "utf8"));

async function waitFor(cond: () => Promise<boolean>, ms = 3000): Promise<void> {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await cond()) return; await sleep(10); }
  assert.fail("warunek niespełniony w czasie");
}

/** Walidator `assert.throws`: `RoutineStoreError` o danym statusie i kodzie. */
function storeErr(status: number, code: string, extra?: Record<string, string>) {
  return (e: unknown) => {
    assert.ok(e instanceof RoutineStoreError, `oczekiwany RoutineStoreError, jest: ${String(e)}`);
    assert.equal(e.status, status);
    assert.equal(e.code, code);
    assert.equal(e.message, code, "komunikat = kod, bez treści");
    if (extra) assert.deepEqual(e.extra, extra);
    return true;
  };
}

/** Wszystkie mutacje — w trybie tylko-do-odczytu każda musi odmówić bez zapisu. */
function everyMutation(s: RoutineStore): Array<[string, () => unknown]> {
  return [
    ["createRoutine", () => s.createRoutine(draft(), PROJ)],
    ["approveProposal", () => s.approveProposal("rp_000000000000", { expect: "x" })],
    ["dismissProposal", () => s.dismissProposal("rp_000000000000")],
    ["updateRoutine", () => s.updateRoutine("rt_000000000000", {})],
    ["deleteRoutine", () => s.deleteRoutine("rt_000000000000")],
    ["recordRun", () => s.recordRun("rt_000000000000", { taskId: "t_00000000" })],
    ["snooze", () => s.snooze("rt_000000000000", { slot: "2026-10-26", until: T0 })],
    ["markNotified", () => s.markNotified("rt_000000000000", "2026-10-26")],
    ["addProposals", () => s.addProposals([proposalInput()])],
    ["clearProposals", () => s.clearProposals()],
    ["setExcluded", () => s.setExcluded(PID, true, PROJ.root)],
    ["updateDetector", () => s.updateDetector({ historyMark: 1 })],
    ["reset", () => s.reset()],
  ];
}

// ── odczyt: brak pliku, uszkodzony, nowsza wersja, migracje ──────────────────────────────────

test("brak pliku → pusty v1; bez mutacji nic nie powstaje na dysku", async () => {
  const { d, s } = await setup();
  assert.equal(SUPPORTED_VERSION, 1);
  assert.equal(s.isLoaded, true);
  assert.equal(s.readOnly, false);
  assert.equal(s.readOnlyReason, null);
  assert.equal(s.fileVersion, null);
  assert.equal(s.rev, 0);
  assert.deepEqual(s.routines(), []);
  assert.deepEqual(s.proposals(), []);
  assert.deepEqual(s.dismissed(), []);
  assert.deepEqual(s.excluded(), []);
  assert.deepEqual(s.detector(), emptyDetector());
  assert.equal(s.prune(), false);
  await s.flush();
  assert.deepEqual(await readdir(d), []);
});

test("pierwsza mutacja: zapis atomowy v1 (kształt §5.1, 0600, brak .tmp po sukcesie)", async () => {
  const { d, file, s } = await setup();
  const r = s.createRoutine(draft(), PROJ);
  assert.match(r.id, ROUTINE_ID_RE);
  assert.equal(r.templateRev, templateRev(TEMPLATE));
  assert.equal(r.fp, fingerprint("Przegląd zgłoszeń Acme", PID));
  assert.equal(r.mode, "default");
  assert.equal(r.trigger, "manual");
  assert.equal(r.reminder, null);
  assert.equal(r.enabled, true);
  assert.equal(r.root, PROJ.root);
  assert.equal(r.projectLabel, "proj");
  assert.deepEqual(r.from, { kind: "manual", evidence: [], textFps: [] });
  assert.deepEqual(r.runs, { count: 0 });
  assert.equal(r.createdAt, T0);
  assert.equal(r.updatedAt, T0);
  await s.flush();
  const raw = await readJson(file);
  assert.deepEqual(Object.keys(raw), ["version", "rev", "routines", "proposals", "dismissed", "excluded", "detector"]);
  assert.equal(raw.version, 1);
  assert.equal(raw.rev, 1);
  assert.deepEqual(raw.routines, [r]);
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  assert.deepEqual(await readdir(d), ["routines.json"], "bez .tmp i .bad");
  assert.equal(s.fileVersion, 1);
});

test("uszkodzony plik (zły JSON, nie-obiekt, version brak/0/napis/ułamek) → .bad-<ts> i pusty v1", async () => {
  const cases = ["{nie json", "[]", "\"x\"", "null", JSON.stringify({ rev: 3, routines: [] }), JSON.stringify({ version: 0 }),
    JSON.stringify({ version: "1" }), JSON.stringify({ version: 1.5 })];
  for (const [i, text] of cases.entries()) {
    const { d, file, logs, open } = await setup({}, async (f) => { await writeFile(f, text); });
    // setup() otworzył magazyn przy T0: plik odłożony pod tą chwilą.
    assert.deepEqual(await readdir(d), [`routines.json.bad-${T0}`], `przypadek ${i}`);
    assert.equal(await readFile(join(d, `routines.json.bad-${T0}`), "utf8"), text, "treść zachowana w .bad");
    assert.deepEqual(logs.map((l) => l.event), ["routines.corrupt"]);
    const s = await open();
    assert.equal(s.readOnly, false);
    assert.equal(s.rev, 0);
    s.createRoutine(draft(), PROJ);
    await s.flush();
    assert.equal((await readJson(file)).version, 1, "nowy plik v1 po pierwszej mutacji");
  }
});

test("plik > 4 MiB albo katalog w miejscu pliku → odłożony jak uszkodzony", async () => {
  const big = await setup({}, async (f) => {
    await writeFile(f, JSON.stringify({ version: 1, pad: "x".repeat(STORE_MAX_BYTES) }));
  });
  assert.deepEqual(await readdir(big.d), [`routines.json.bad-${T0}`]);
  assert.equal(big.s.readOnly, false);
  const dirCase = await setup({}, async (f) => { await mkdir(f); });
  assert.deepEqual(await readdir(dirCase.d), [`routines.json.bad-${T0}`]);
  assert.equal(dirCase.s.readOnly, false);
});

test("version: 2 → tylko-do-odczytu, plik nietknięty po próbie zapisu (test akceptacyjny WP1-E4)", async () => {
  const text = JSON.stringify({
    version: 2, rev: 9, routines: [{ id: "rt_4f9a1c2b7d3e", nowePole: { x: 1 } }], newShape: { a: [1, 2] },
  }, null, 2);
  const { d, file, logs, s } = await setup({ saveDelayMs: 5 }, async (f) => { await writeFile(f, text); });
  const before = await stat(file);
  assert.equal(s.readOnly, true);
  assert.equal(s.readOnlyReason, "newer");
  assert.equal(s.fileVersion, 2);
  assert.equal(s.rev, 0, "treści nowszego formatu nie interpretujemy");
  assert.deepEqual(s.routines(), []);
  assert.deepEqual(s.proposals(), []);
  assert.deepEqual(s.detector(), emptyDetector());
  for (const [name, fn] of everyMutation(s)) assert.throws(fn, storeErr(409, "store-newer"), name);
  assert.equal(s.prune(), false);
  await s.flush();
  await sleep(40); // dłużej niż odroczenie zapisu
  assert.equal(await readFile(file, "utf8"), text, "bajt w bajt");
  assert.equal((await stat(file)).mtimeMs, before.mtimeMs);
  assert.deepEqual(await readdir(d), ["routines.json"], "bez .tmp i .bad");
  assert.deepEqual(logs, [
    { event: "routines.newer-version", fields: { version: 2 } },
    { event: "routines.read-only", fields: { reason: "newer", version: 2 } },
  ]);
});

test("plik podmieniony na nowszy w trakcie pracy → zapis pominięty, magazyn przechodzi w tylko-do-odczytu", async () => {
  const { file, s } = await setup();
  s.createRoutine(draft(), PROJ);
  await s.flush();
  const newer = JSON.stringify({ version: 2, rev: 1, cokolwiek: true });
  await writeFile(file, newer);
  s.createRoutine(draft({ title: "Druga rutyna" }), PROJ);
  await s.flush();
  assert.equal(await readFile(file, "utf8"), newer, "nowszy plik nietknięty");
  assert.equal(s.readOnly, true);
  assert.equal(s.readOnlyReason, "newer");
  assert.equal(s.routines().length, 2, "pamięć zostaje do odczytu");
  assert.throws(() => s.deleteRoutine(s.routines()[0].id), storeErr(409, "store-newer"));
});

test("migracja wstrzyknięta: wykonana raz i zapisana od razu; wynik jest dla v1 plikiem nowszym", async () => {
  // Plik „starego” formatu: pełna rutyna v1, w której pole `title` nazywało się `name`.
  const seed = await setup();
  seed.s.createRoutine(draft(), PROJ);
  await seed.s.flush();
  const legacy = await readJson(seed.file);
  legacy.routines = legacy.routines.map((r: Record<string, unknown>) => { const { title, ...rest } = r; return { ...rest, name: title }; });
  await writeFile(seed.file, JSON.stringify(legacy));

  let calls = 0;
  const migrations: Record<number, Migration> = {
    1: (raw) => {
      calls++;
      const routines = (raw.routines as Record<string, unknown>[]).map((r) => { const { name, ...rest } = r; return { ...rest, title: name }; });
      return { ...raw, version: 2, routines };
    },
  };
  const v2 = await seed.open({ schemaVersion: 2, migrations });
  assert.equal(calls, 1);
  assert.equal(v2.readOnly, false);
  assert.equal(v2.routines().length, 1);
  assert.equal(v2.routines()[0].title, "Przegląd zgłoszeń Acme");
  const disk = await readJson(seed.file);
  assert.equal(disk.version, 2, "zapisane natychmiast po migracji");
  assert.equal(disk.routines[0].title, "Przegląd zgłoszeń Acme");
  assert.equal("name" in disk.routines[0], false);
  assert.ok(seed.logs.some((l) => l.event === "routines.migrated" && l.fields?.from === 1 && l.fields?.to === 2));

  const again = await seed.open({ schemaVersion: 2, migrations });
  assert.equal(calls, 1, "plik już w wersji docelowej — bez ponownej migracji");
  assert.equal(again.routines().length, 1);

  const old = await seed.open();
  assert.equal(old.readOnly, true, "aplikacja v1 widzi plik v2 jako nowszy");
  assert.equal(old.readOnlyReason, "newer");
});

test("migracja nieudana (wyjątek, brak ogniwa, zła wersja wyniku) → tylko-do-odczytu, plik nietknięty", async () => {
  const bad: Array<Record<number, Migration>> = [
    { 1: () => { throw new Error("boom"); } },
    {},
    { 1: (raw) => ({ ...raw, version: 3 }) },
  ];
  for (const migrations of bad) {
    const text = JSON.stringify({ version: 1, rev: 4, routines: [] });
    const { file, s } = await setup({ schemaVersion: 2, migrations }, async (f) => { await writeFile(f, text); });
    assert.equal(s.readOnly, true);
    assert.equal(s.readOnlyReason, "migrate-failed");
    assert.throws(() => s.createRoutine(draft(), PROJ), storeErr(409, "store-read-only"));
    await s.flush();
    assert.equal(await readFile(file, "utf8"), text);
  }
});

test("nieczytelny plik (EACCES) → tylko-do-odczytu, nic nie nadpisane", { skip: process.getuid?.() === 0 ? "root czyta każdy plik" : false }, async () => {
  const text = JSON.stringify({ version: 1, rev: 2, routines: [] });
  const { file, s } = await setup({}, async (f) => { await writeFile(f, text); await chmod(f, 0o000); });
  try {
    assert.equal(s.readOnly, true);
    assert.equal(s.readOnlyReason, "unreadable");
    assert.throws(() => s.createRoutine(draft(), PROJ), storeErr(409, "store-read-only"));
    await s.flush();
  } finally { await chmod(file, 0o600); }
  assert.equal(await readFile(file, "utf8"), text);
});

test("uszkodzony plik, którego nie da się odłożyć (katalog bez prawa zapisu) → tylko-do-odczytu, nic nie nadpisane", { skip: process.getuid?.() === 0 ? "root omija prawa katalogu" : false }, async () => {
  const d = await mkdtemp(join(tmpdir(), "mc-rt-"));
  const sub = join(d, "dock");
  await mkdir(sub);
  const file = join(sub, "routines.json");
  await writeFile(file, "{zły json");
  await chmod(sub, 0o500);
  try {
    const s = new RoutineStore(file, { now: () => T0 });
    await s.load();
    assert.equal(s.readOnly, true);
    assert.equal(s.readOnlyReason, "unreadable");
    assert.throws(() => s.createRoutine(draft(), PROJ), storeErr(409, "store-read-only"));
    await s.flush();
  } finally { await chmod(sub, 0o700); }
  assert.equal(await readFile(file, "utf8"), "{zły json");
  assert.deepEqual(await readdir(sub), ["routines.json"]);
});

test("propozycja z dowolnym mode (także bypassPermissions) → zawsze default, naprawiana, nie odrzucana", async () => {
  const { file, s, open } = await setup();
  const p = s.addProposals([proposalInput({ mode: "bypassPermissions" })]).added[0];
  assert.equal(p.mode, "default");
  await s.flush();
  const raw = await readJson(file);
  raw.proposals[0].mode = "bypassPermissions";
  await writeFile(file, JSON.stringify(raw));
  const s2 = await open();
  assert.equal(s2.proposals().length, 1);
  assert.equal(s2.proposals()[0].mode, "default");
  assert.equal(s2.stats.dropped, 0);
  assert.equal(s2.stats.repaired, 1);
});

test("zapis tworzy brakujący katalog magazynu (0700)", async () => {
  const d = await mkdtemp(join(tmpdir(), "mc-rt-"));
  const file = join(d, "nowy", "dock", "routines.json");
  const s = new RoutineStore(file, { now: () => T0 });
  await s.load();
  s.createRoutine(draft(), PROJ);
  await s.flush();
  assert.equal((await stat(join(d, "nowy", "dock"))).mode & 0o777, 0o700);
  assert.equal((await readJson(file)).version, 1);
});

test("mutacja przed load() → 503 not-loaded; flush przed load() nic nie pisze", async () => {
  const d = await mkdtemp(join(tmpdir(), "mc-rt-"));
  const s = new RoutineStore(join(d, "routines.json"));
  assert.equal(s.isLoaded, false);
  assert.throws(() => s.createRoutine(draft(), PROJ), storeErr(503, "not-loaded"));
  assert.equal(s.prune(), false);
  await s.flush();
  assert.deepEqual(await readdir(d), []);
});

// ── sanityzacja ──────────────────────────────────────────────────────────────────────────────

test("sanityzacja: zły element pominięty, reszta działa; pola pochodne przeliczone; log tylko z liczbami", async () => {
  const seed = await setup();
  const good = seed.s.createRoutine(draft(), PROJ);
  const okProp = seed.s.addProposals([proposalInput()]).added[0];
  await seed.s.flush();
  const raw = await readJson(seed.file);
  const g = raw.routines[0];
  const id = (n: number) => `rt_${fpHex(n)}`;
  raw.routines = [
    { ...g, templateRev: "000000000000", fp: "ffffffffffff", future: 1,
      placeholders: [{ ...g.placeholders[0], last: "21" }],
      runs: { count: 3, lastAt: T0 - DAY, lastTaskId: "zly-id" }, snooze: { slot: "wczoraj", until: T0 }, notified: { slot: "2026-10-25" } },
    { ...g, id: "rt_zzz" },                                                     // zły identyfikator
    { ...g, id: id(2), mode: "bypassPermissions" },                             // zły tryb
    { ...g, id: id(3), template: "/standup --all" },                              // komenda na początku
    { ...g, id: id(4), template: "Użyj klucza sk-" + "ant-api03-abcdefghijklmnop do wysyłki." }, // sekret
    { ...g, id: id(5), trigger: "reminder", reminder: null },                   // przypomnienie bez rytmu
    "nie obiekt",
    { ...g },                                                                   // zdublowany identyfikator
    { ...g, id: id(6), mode: undefined, enabled: undefined, projectLabel: "" }, // braki z wartością domyślną
  ];
  raw.proposals = [
    { ...raw.proposals[0], mode: "plan", expiresAt: 1, runId: "zły" },
    { ...raw.proposals[0], id: "rp_000000000001", evidence: { ...raw.proposals[0].evidence, count: 0 } },
  ];
  raw.dismissed = [
    { fp: "x", title: "Commit i push", projectId: PID, ns: [1180, -1, 1190], textFps: ["a1b2c3d4e5f6", "ZZZ"], at: T0 - DAY },
    { title: "Zły projekt", projectId: "projekt", ns: [], textFps: [], at: T0 },
  ];
  raw.excluded = [
    { projectId: PID2, root: "/Users/test/clients/acme", at: T0 },
    { projectId: PID2, root: "/Users/test/clients/acme2", at: T0 },
    { projectId: "p_00000003", root: "wzgledna/sciezka", at: T0 },
  ];
  raw.detector = { runs: [T0 - 1000], lastError: "Error: spawn /Users/x/claude ENOENT", historyMark: 1302, bogus: 1 };
  raw.future = { x: 1 };
  await writeFile(seed.file, JSON.stringify(raw));

  seed.logs.length = 0;
  const s = await seed.open();
  const routines = s.routines();
  assert.deepEqual(routines.map((r) => r.id), [good.id, id(6)]);
  const r = routines[0];
  assert.equal(r.templateRev, templateRev(TEMPLATE), "templateRev liczony, nie z pliku");
  assert.equal(r.fp, fingerprint(r.title, PID), "fp liczony, nie z pliku");
  assert.equal("future" in r, false, "nieznane pole elementu odpada");
  assert.equal(r.placeholders[0].last, "21");
  assert.deepEqual(r.runs, { count: 3, lastAt: T0 - DAY }, "zły lastTaskId wyzerowany");
  assert.equal(r.snooze, undefined, "zła drzemka wyzerowana");
  assert.deepEqual(r.notified, { slot: "2026-10-25" });
  assert.equal(routines[1].mode, "default", "brak mode → default");
  assert.equal(routines[1].enabled, true);
  assert.equal(routines[1].projectLabel, "proj", "pusta etykieta → nazwa katalogu");
  const props = s.proposals();
  assert.equal(props.length, 1);
  assert.equal(props[0].id, okProp.id);
  assert.equal(props[0].mode, "default", "propozycja zawsze default (R26)");
  assert.equal(props[0].expiresAt, props[0].createdAt + PROPOSAL_TTL_MS, "expiresAt pochodny");
  assert.equal(props[0].runId, undefined);
  const dis = s.dismissed();
  assert.equal(dis.length, 1);
  assert.deepEqual(dis[0], { fp: fingerprint("Commit i push", PID), title: "Commit i push", projectId: PID, ns: [1180, 1190], textFps: ["a1b2c3d4e5f6"], at: T0 - DAY });
  assert.deepEqual(s.excluded(), [{ projectId: PID2, root: "/Users/test/clients/acme", at: T0 }]);
  const det = s.detector();
  assert.deepEqual(det.runs, [T0 - 1000]);
  assert.equal(det.lastError, null, "klasa z treścią odrzucona");
  assert.equal(det.historyMark, 1302);
  assert.equal("bogus" in det, false);
  // routines: 7 pominiętych; proposals: 1; dismissed: 1; excluded: 2.
  assert.deepEqual(s.stats, { dropped: 11, repaired: s.stats.repaired, saveErrors: 0 });
  assert.ok(s.stats.repaired >= 6);
  const sanitized = seed.logs.filter((l) => l.event === "routines.sanitized");
  assert.equal(sanitized.length, 1);
  assert.deepEqual(Object.keys(sanitized[0].fields ?? {}), ["dropped", "repaired"]);
  assert.ok(Object.values(sanitized[0].fields ?? {}).every((v) => typeof v === "number"));
  const logText = JSON.stringify(seed.logs);
  for (const needle of ["Przegląd", "sk-ant", "/Users", "Acme", "pulse", "Commit"]) assert.equal(logText.includes(needle), false, needle);

  s.createRoutine(draft({ title: "Trzecia rutyna" }), PROJ);
  await s.flush();
  const out = await readJson(seed.file);
  assert.equal("future" in out, false, "nieznany klucz najwyższego poziomu nie przeżywa zapisu");
  assert.equal(out.routines.length, 3);
});

test("sanityzacja: ponad limit w pliku → przycięcie (10 najmocniejszych propozycji, 200 najnowszych odrzuconych)", async () => {
  const seed = await setup();
  seed.s.addProposals([proposalInput()]);
  await seed.s.flush();
  const raw = await readJson(seed.file);
  const base = raw.proposals[0];
  raw.proposals = Array.from({ length: 13 }, (_, i) => ({
    ...base, id: `rp_${fpHex(i + 1)}`, evidence: { ...base.evidence, count: i + 1 },
  }));
  raw.dismissed = Array.from({ length: MAX_DISMISSED + 5 }, (_, i) => ({ title: `Odrzucona ${i}`, projectId: PID, ns: [], textFps: [], at: T0 - DAY + i }));
  await writeFile(seed.file, JSON.stringify(raw));
  const s = await seed.open();
  assert.deepEqual(s.proposals().map((p) => p.evidence.count).sort((a, b) => a - b), [4, 5, 6, 7, 8, 9, 10, 11, 12, 13]);
  const dis = s.dismissed();
  assert.equal(dis.length, MAX_DISMISSED);
  assert.equal(Math.min(...dis.map((x) => x.at)), T0 - DAY + 5, "najstarsze odpadają");
  assert.equal(s.stats.dropped, 3 + 5);
});

// ── rev, limity, wygasanie ───────────────────────────────────────────────────────────────────

test("rev rośnie przy każdej mutacji i przeżywa restart; reset (Zapomnij wszystko) nie cofa rev", async () => {
  const { file, s, open } = await setup();
  const r = s.createRoutine(draft(), PROJ);
  assert.equal(s.rev, 1);
  s.updateRoutine(r.id, { title: "Nowy tytuł rutyny" });
  assert.equal(s.rev, 2);
  s.recordRun(r.id, { taskId: "t_9c1e5a7f" });
  assert.equal(s.rev, 3);
  s.setExcluded(PID2, true, PROJ2.root);
  s.updateDetector({ importedAt: T0, importStats: { files: 212, entries: 140 } });
  assert.equal(s.rev, 5);
  await s.flush();
  const s2 = await open();
  assert.equal(s2.rev, 5);
  s2.addProposals([proposalInput()]);
  assert.equal(s2.rev, 6);
  assert.equal(s2.clearProposals(), 1);
  assert.equal(s2.rev, 7);
  assert.equal(s2.clearProposals(), 0, "brak zmiany → bez rev++");
  assert.equal(s2.rev, 7);
  s2.reset();
  assert.equal(s2.rev, 8);
  assert.deepEqual(s2.routines(), []);
  assert.deepEqual(s2.excluded(), []);
  assert.deepEqual(s2.detector(), emptyDetector(), "łącznie z importedAt");
  await s2.flush();
  const s3 = await open();
  assert.equal(s3.rev, 8);
  assert.deepEqual((await readJson(file)).detector, emptyDetector());
});

test("limit 50 rutyn → 409 limit (create i approve); nic nie zmienione", async () => {
  const { s } = await setup();
  for (let i = 0; i < MAX_ROUTINES; i++) s.createRoutine(draft({ title: `Rutyna numer ${i}` }), PROJ);
  const p = s.addProposals([proposalInput()]).added[0];
  const rev = s.rev;
  assert.throws(() => s.createRoutine(draft(), PROJ), storeErr(409, "limit"));
  assert.throws(() => s.approveProposal(p.id, { expect: p.templateRev }), storeErr(409, "limit"));
  assert.equal(s.routines().length, MAX_ROUTINES);
  assert.equal(s.proposals().length, 1, "propozycja zostaje");
  assert.equal(s.rev, rev);
});

test("limit 10 otwartych propozycji: nadmiar odpada od najsłabszej (count, potem days; remis → zostaje starsza)", async () => {
  const { s, clock } = await setup();
  const res = s.addProposals(Array.from({ length: 12 }, (_, i) => proposalInput({ title: `Propozycja ${i + 1}` }, { count: i + 1, days: 1 })), { runId: "d_1761400000000" });
  assert.equal(res.added.length, MAX_OPEN_PROPOSALS);
  assert.equal(res.evicted, 2);
  assert.equal(res.invalid, 0);
  assert.ok(res.added.every((p) => PROPOSAL_ID_RE.test(p.id) && p.runId === "d_1761400000000" && p.mode === "default"));
  assert.deepEqual(s.proposals().map((p) => p.evidence.count).sort((a, b) => a - b), [3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
  clock.t += 1;
  const strong = s.addProposals([proposalInput({ title: "Mocna" }, { count: 100 })]);
  assert.equal(strong.added.length, 1);
  assert.equal(strong.evicted, 1);
  assert.equal(s.proposals().some((p) => p.evidence.count === 3), false, "najsłabsza (3) odpadła");
  // Równa najsłabszej obecnej (count 4, days 1) → odpada nowa, starsza zostaje.
  clock.t += 1;
  const tie = s.addProposals([proposalInput({ title: "Remis" }, { count: 4, days: 1 })]);
  assert.deepEqual(tie.added, []);
  assert.equal(tie.evicted, 1);
  assert.ok(s.proposals().some((p) => p.evidence.count === 4));
  assert.equal(s.proposals().length, MAX_OPEN_PROPOSALS);
});

test("limit 200 odrzuconych (najstarsze odpadają) i 50 wykluczonych (409 limit)", async () => {
  const { s, clock } = await setup();
  for (let i = 0; i <= MAX_DISMISSED; i++) {
    const p = s.addProposals([proposalInput({ title: `Odrzucana ${i}` })]).added[0];
    s.dismissProposal(p.id);
    clock.t += 1;
  }
  const dis = s.dismissed();
  assert.equal(dis.length, MAX_DISMISSED);
  assert.equal(Math.min(...dis.map((x) => x.at)), T0 + 1, "pierwsza odrzucona odpadła");
  for (let i = 0; i < MAX_EXCLUDED; i++) assert.equal(s.setExcluded(pidHex(i), true, `/Users/test/p${i}`), true);
  assert.equal(s.setExcluded(pidHex(0), true, "/Users/test/p0"), false, "ponowne wykluczenie = bez zmiany, nie limit");
  assert.throws(() => s.setExcluded(pidHex(999), true, "/Users/test/p999"), storeErr(409, "limit"));
  assert.equal(s.excluded().length, MAX_EXCLUDED);
});

test("limity dowodów: ns i textFps ≤40 (propozycja, dismissed, from), próbki ≤3 × 120 znaków", async () => {
  const { s } = await setup();
  const ns = Array.from({ length: 45 }, (_, i) => 1000 + i);
  const fps = Array.from({ length: 45 }, (_, i) => fpHex(i + 1));
  const samples = Array.from({ length: 5 }, (_, i) => `próbka ${i} ` + "x".repeat(200));
  const [a, b] = s.addProposals([
    proposalInput({ title: "Pierwsza z dowodami" }, { ns, textFps: fps, samples }),
    proposalInput({ title: "Druga z dowodami" }, { ns, textFps: fps, samples }),
  ]).added;
  assert.equal(a.evidence.ns.length, MAX_EVIDENCE);
  assert.equal(a.evidence.textFps.length, MAX_EVIDENCE);
  assert.deepEqual(a.evidence.ns, ns.slice(0, MAX_EVIDENCE));
  assert.equal(a.evidence.samples.length, 3);
  assert.ok(a.evidence.samples.every((x) => Array.from(x).length <= SAMPLE_MAX_CHARS));
  const routine = s.approveProposal(a.id, { expect: a.templateRev });
  assert.equal(routine.from.evidence.length, MAX_EVIDENCE);
  assert.equal(routine.from.textFps.length, MAX_EVIDENCE);
  const dis = s.dismissProposal(b.id);
  assert.equal(dis.ns.length, MAX_EVIDENCE);
  assert.equal(dis.textFps.length, MAX_EVIDENCE);
});

test("propozycja wygasa po 14 dniach (bez blokady); odrzucona blokuje 90 dni; prune zapisuje", async () => {
  const { file, s, clock, open } = await setup();
  const p = s.addProposals([proposalInput()]).added[0];
  assert.equal(p.expiresAt, T0 + PROPOSAL_TTL_MS);
  clock.t = T0 + PROPOSAL_TTL_MS - 1;
  assert.equal(s.proposals().length, 1);
  assert.ok(s.proposal(p.id));
  clock.t = T0 + PROPOSAL_TTL_MS;
  assert.deepEqual(s.proposals(), [], "wygasła znika z widoku od razu");
  assert.equal(s.proposal(p.id), null);
  assert.throws(() => s.approveProposal(p.id, { expect: p.templateRev }), storeErr(404, "unknown-proposal"));
  assert.equal(s.dismissed().length, 0, "wygasła nie trafia do odrzuconych (bez blokady)");
  await s.flush();
  assert.deepEqual((await readJson(file)).proposals, []);

  const q = s.addProposals([proposalInput({ title: "Do odrzucenia" })]).added[0];
  const t1 = clock.t;
  s.dismissProposal(q.id);
  clock.t = t1 + DISMISSED_TTL_MS - 1;
  assert.equal(s.dismissed().length, 1);
  clock.t = t1 + DISMISSED_TTL_MS;
  assert.deepEqual(s.dismissed(), []);
  const rev = s.rev;
  assert.equal(s.prune(), true);
  assert.equal(s.rev, rev + 1);
  assert.equal(s.prune(), false);
  await s.flush();
  assert.deepEqual((await readJson(file)).dismissed, []);

  // Wygasła w pliku → usuwana przy load() (rev++, zapis odroczony).
  const r = s.addProposals([proposalInput({ title: "Wygaśnie po restarcie" })]).added[0];
  await s.flush();
  clock.t = r.createdAt + PROPOSAL_TTL_MS + 5;
  const s2 = await open();
  assert.deepEqual(s2.proposals(), []);
  assert.equal(s2.rev, s.rev + 1);
  await s2.flush();
  assert.deepEqual((await readJson(file)).proposals, []);
});

// ── textFps, mode, approve, update, uruchomienia ────────────────────────────────────────────

test("textFps zapisane w dismissed i routine.from (K0-26), także po restarcie", async () => {
  const { s, open } = await setup();
  const [a, b] = s.addProposals([
    proposalInput({ title: "Przegląd zgłoszeń" }, { ns: [1201, 1250, 1302], textFps: ["aaaaaaaaaaaa", "bbbbbbbbbbbb"] }),
    proposalInput({ title: "Commit i push" }, { ns: [1180, 1190], textFps: ["cccccccccccc"] }),
  ]).added;
  const routine = s.approveProposal(a.id, { expect: a.templateRev });
  assert.deepEqual(routine.from, { kind: "proposal", proposalId: a.id, evidence: [1201, 1250, 1302], textFps: ["aaaaaaaaaaaa", "bbbbbbbbbbbb"] });
  assert.equal(routine.fp, a.fp);
  const dis = s.dismissProposal(b.id);
  assert.deepEqual(dis, { fp: fingerprint("Commit i push", PID), title: "Commit i push", projectId: PID, ns: [1180, 1190], textFps: ["cccccccccccc"], at: T0 });
  assert.deepEqual(s.proposals(), []);
  await s.flush();
  const s2 = await open();
  assert.deepEqual(s2.routines()[0].from, routine.from);
  assert.deepEqual(s2.dismissed(), [dis]);
});

test("mode: domyślnie default, propozycja zawsze default, zmiana przez update, bypassPermissions odrzucony", async () => {
  const { s, open } = await setup();
  assert.equal(s.createRoutine(draft(), PROJ).mode, "default");
  assert.equal(s.createRoutine(draft({ mode: "plan" }), PROJ).mode, "plan");
  assert.throws(() => s.createRoutine(draft({ mode: "bypassPermissions" }), PROJ), storeErr(400, "bad-mode"));
  const p = s.addProposals([proposalInput({ mode: "acceptEdits" })]).added[0];
  assert.equal(p.mode, "default", "model trybu nie proponuje (R26)");
  const r = s.approveProposal(p.id, { expect: p.templateRev });
  assert.equal(r.mode, "default");
  const u = s.updateRoutine(r.id, { mode: "acceptEdits" });
  assert.equal(u.mode, "acceptEdits");
  assert.throws(() => s.updateRoutine(r.id, { mode: "bypassPermissions" }), storeErr(400, "bad-mode"));
  await s.flush();
  const s2 = await open();
  assert.equal(s2.routine(r.id)?.mode, "acceptEdits");
});

test("approve: unknown-proposal, stale (expect ≠ templateRev), edycje, zmiana projektu tylko z ProjectRef", async () => {
  const { s } = await setup();
  const p = s.addProposals([proposalInput()]).added[0];
  assert.throws(() => s.approveProposal("rp_000000000000", { expect: p.templateRev }), storeErr(404, "unknown-proposal"));
  assert.throws(() => s.approveProposal(p.id, { expect: "000000000000" }), storeErr(409, "stale"));
  assert.throws(() => s.approveProposal(p.id, { expect: undefined }), storeErr(409, "stale"));
  assert.throws(() => s.approveProposal(p.id, { expect: p.templateRev, edits: { ...draft(), title: "x" } }), storeErr(400, "bad-title"));
  assert.throws(() => s.approveProposal(p.id, { expect: p.templateRev, edits: draft({ projectId: PID2 }) }), storeErr(400, "bad-project"));
  assert.throws(() => s.approveProposal(p.id, { expect: p.templateRev, edits: draft({ projectId: PID2 }), project: { root: "wzgledna" } }), storeErr(400, "bad-root"));
  assert.equal(s.proposals().length, 1, "odmowa nie zmienia magazynu");
  const r = s.approveProposal(p.id, { expect: p.templateRev, edits: draft({ projectId: PID2, mode: "plan" }), project: PROJ2 });
  assert.equal(r.projectId, PID2);
  assert.equal(r.root, PROJ2.root);
  assert.equal(r.projectLabel, "inny");
  assert.equal(r.template, TEMPLATE);
  assert.equal(r.templateRev, templateRev(TEMPLATE));
  assert.equal(r.mode, "plan", "wartość początkowa z edytora (guardowana trasa człowieka)");
  assert.equal(r.from.kind, "proposal");
  assert.deepEqual(s.proposals(), []);
  assert.throws(() => s.approveProposal(p.id, { expect: p.templateRev }), storeErr(404, "unknown-proposal"), "drugie okno → 404");
});

test("update: unknown-routine, stale ifUpdatedAt, enabled, nowy templateRev, label/example/last zachowane, updatedAt rośnie ściśle", async () => {
  const { s } = await setup();
  const r = s.createRoutine(draft(), PROJ);
  s.recordRun(r.id, { taskId: "t_9c1e5a7f", values: { dni: "21" } });
  assert.throws(() => s.updateRoutine("rt_000000000000", {}), storeErr(404, "unknown-routine"));
  assert.throws(() => s.updateRoutine(r.id, "x"), storeErr(400, "bad-draft"));
  assert.throws(() => s.updateRoutine(r.id, { title: "Nowy" }, { ifUpdatedAt: r.updatedAt - 1 }), storeErr(409, "stale"));
  const newTemplate = "Wypisz zgłoszenia bez odpowiedzi od {{dni}} dni i zaproponuj odpowiedź.";
  const u1 = s.updateRoutine(r.id, { template: newTemplate, placeholders: [{ name: "dni" }], runs: { count: 99 }, id: "rt_ffffffffffff" }, { ifUpdatedAt: r.updatedAt });
  assert.equal(u1.id, r.id, "klucze spoza Draft pominięte");
  assert.equal(u1.runs.count, 1);
  assert.equal(u1.templateRev, templateRev(newTemplate));
  assert.deepEqual(u1.placeholders, [{ name: "dni", label: "Ile dni bez kontaktu", example: "14", last: "21" }]);
  assert.ok(u1.updatedAt > r.updatedAt, "ta sama ms zegara → i tak większy znacznik");
  assert.throws(() => s.updateRoutine(r.id, { title: "Jeszcze inny" }, { ifUpdatedAt: r.updatedAt }), storeErr(409, "stale"));
  assert.throws(() => s.updateRoutine(r.id, { template: "Zrób {{klient}} raport." }), storeErr(400, "bad-placeholder", { name: "klient" }));
  assert.throws(() => s.updateRoutine(r.id, { enabled: "tak" }), storeErr(400, "bad-enabled"));
  assert.equal(s.updateRoutine(r.id, { enabled: false }).enabled, false);
  assert.throws(() => s.updateRoutine(r.id, { trigger: "reminder" }), storeErr(400, "bad-reminder"));
  const rem = s.updateRoutine(r.id, { trigger: "reminder", reminder: { cadence: "weekly", weekday: 1, time: "09:00" } });
  assert.deepEqual(rem.reminder, { cadence: "weekly", weekday: 1, time: "09:00" });
  s.snooze(r.id, { slot: "2026-10-26", until: T0 + 3_600_000 });
  s.markNotified(r.id, "2026-10-26");
  const man = s.updateRoutine(r.id, { trigger: "manual" });
  assert.equal(man.reminder, null, "manual bez reminder czyści przypomnienie");
  assert.equal(man.snooze, undefined);
  assert.equal(man.notified, undefined);
  assert.throws(() => s.updateRoutine(r.id, { projectId: PID2 }), storeErr(400, "bad-project"));
  const moved = s.updateRoutine(r.id, { projectId: PID2 }, { project: PROJ2 });
  assert.equal(moved.root, PROJ2.root);
  assert.equal(moved.fp, fingerprint(moved.title, PID2));
  s.deleteRoutine(r.id);
  assert.deepEqual(s.routines(), []);
  assert.throws(() => s.deleteRoutine(r.id), storeErr(404, "unknown-routine"));
});

test("recordRun: licznik, lastAt, lastTaskId, last bez sekretów, drzemka dzisiejszego slotu wyczyszczona", async () => {
  const { s, clock } = await setup();
  const r = s.createRoutine(draft({ trigger: "reminder", reminder: { cadence: "daily", time: "09:00" } }), PROJ);
  s.snooze(r.id, { slot: "2026-10-26", until: T0 + 3_600_000 });
  clock.t = T0 + 60_000;
  const a = s.recordRun(r.id, { taskId: "t_9c1e5a7f", values: { dni: "  30  ", obcy: "x" }, slot: "2026-10-26" });
  assert.deepEqual(a.runs, { count: 1, lastAt: T0 + 60_000, lastTaskId: "t_9c1e5a7f" });
  assert.equal(a.placeholders[0].last, "30");
  assert.equal(a.snooze, undefined);
  s.snooze(r.id, { slot: "2026-10-27", until: T0 + DAY });
  const b = s.recordRun(r.id, { taskId: "t_0000abcd", values: { dni: "sk-" + "ant-api03-abcdefghijklmnopqrstu" }, slot: "2026-10-26" });
  assert.equal(b.runs.count, 2);
  assert.equal(b.placeholders[0].last, "30", "wartość wyglądająca na sekret nie jest zapamiętywana");
  assert.deepEqual(b.snooze, { slot: "2026-10-27", until: T0 + DAY }, "drzemka innego slotu zostaje");
  const c = s.recordRun(r.id, { taskId: "t_0000abce", values: { dni: "linia\ndruga" } });
  assert.equal(c.placeholders[0].last, "30", "zła wartość pominięta");
  assert.throws(() => s.recordRun(r.id, { taskId: "t_xyz" }), storeErr(400, "bad-task-id"));
  assert.throws(() => s.recordRun("rt_000000000000", { taskId: "t_9c1e5a7f" }), storeErr(404, "unknown-routine"));
});

test("snooze i markNotified: not-a-reminder, złe wartości, oznaczenie slotu raz", async () => {
  const { s } = await setup();
  const manual = s.createRoutine(draft(), PROJ);
  const rem = s.createRoutine(draft({ title: "Z przypomnieniem", trigger: "reminder", reminder: { cadence: "weekdays", time: "08:45" } }), PROJ);
  assert.throws(() => s.snooze(manual.id, { slot: "2026-10-26", until: T0 }), storeErr(400, "not-a-reminder"));
  assert.throws(() => s.snooze(rem.id, { slot: "26.10.2026", until: T0 }), storeErr(400, "bad-snooze"));
  assert.throws(() => s.snooze(rem.id, { slot: "2026-10-26", until: -1 }), storeErr(400, "bad-snooze"));
  assert.throws(() => s.snooze("rt_000000000000", { slot: "2026-10-26", until: T0 }), storeErr(404, "unknown-routine"));
  assert.deepEqual(s.snooze(rem.id, { slot: "2026-10-26", until: T0 + 1 }).snooze, { slot: "2026-10-26", until: T0 + 1 });
  const rev = s.rev;
  assert.equal(s.markNotified(rem.id, "2026-10-26"), true);
  assert.equal(s.markNotified(rem.id, "2026-10-26"), false);
  assert.equal(s.rev, rev + 1);
  assert.throws(() => s.markNotified(rem.id, "dziś"), storeErr(400, "bad-slot"));
});

test("setExcluded: dodanie i zdjęcie idempotentne, zły projekt i korzeń", async () => {
  const { s } = await setup();
  assert.throws(() => s.setExcluded("projekt", true, PROJ.root), storeErr(400, "bad-project"));
  assert.throws(() => s.setExcluded(PID, true, "wzgledna"), storeErr(400, "bad-root"));
  assert.throws(() => s.setExcluded(PID, true), storeErr(400, "bad-root"));
  assert.equal(s.isExcluded(PID), false);
  assert.equal(s.setExcluded(PID, true, PROJ.root), true);
  assert.equal(s.isExcluded(PID), true);
  assert.deepEqual(s.excluded(), [{ projectId: PID, root: PROJ.root, at: T0 }]);
  assert.equal(s.setExcluded(PID, false), true);
  assert.equal(s.setExcluded(PID, false), false);
  assert.deepEqual(s.excluded(), []);
});

test("updateDetector: walidacja pól (klasy bez treści), przeżywa restart, nic nie zmienia przy odmowie", async () => {
  const { s, open } = await setup();
  const next = s.updateDetector({
    runs: [T0, T0 - 5000], manualRuns: [T0 - 1], lastRunAt: T0, lastOkAt: T0, lastSig: "ab12cd", lastError: null, lastSkip: "waiting-data",
    lastAdded: 1, lastRejected: { weak: 2, duplicate: 1 }, lastUsage: { input: 8120, output: 640 }, historyMark: 1302,
  });
  assert.deepEqual(next.runs, [T0 - 5000, T0], "posortowane rosnąco");
  const rev = s.rev;
  assert.throws(() => s.updateDetector({ lastError: "Error: spawn /Users/x/claude ENOENT" }), storeErr(400, "bad-detector", { field: "lastError" }));
  assert.throws(() => s.updateDetector({ lastRejected: { "Zły klucz": 1 } }), storeErr(400, "bad-detector", { field: "lastRejected" }));
  assert.throws(() => s.updateDetector({ runs: [0] }), storeErr(400, "bad-detector", { field: "runs" }));
  assert.throws(() => s.updateDetector({ bogus: 1 } as never), storeErr(400, "bad-detector", { field: "bogus" }));
  assert.throws(() => s.updateDetector(JSON.parse("{\"toString\": 1}")), storeErr(400, "bad-detector", { field: "toString" }));
  assert.throws(() => s.updateDetector(JSON.parse("{\"__proto__\": {\"x\": 1}}")), storeErr(400, "bad-detector", { field: "__proto__" }));
  assert.equal(s.rev, rev);
  assert.deepEqual(s.detector(), next);
  await s.flush();
  assert.deepEqual((await open()).detector(), next);
});

test("addProposals: złe pozycje liczone jako invalid, zły runId pominięty, pusty wynik bez rev++", async () => {
  const { s } = await setup();
  const res = s.addProposals([
    proposalInput(),
    proposalInput({ root: "wzgledna/sciezka" }),
    proposalInput({}, { count: 0 }),
    proposalInput({}, { first: T0, last: T0 - 1 }),
    proposalInput({ template: "!rm -rf build" }),
    "nie obiekt",
  ], { runId: "zły" });
  assert.equal(res.added.length, 1);
  assert.equal(res.invalid, 5);
  assert.equal(res.added[0].runId, undefined);
  assert.equal(res.added[0].reason, "5 razy w 4 dni.");
  assert.equal(res.added[0].templateRev, templateRev(res.added[0].template));
  const rev = s.rev;
  assert.deepEqual(s.addProposals([proposalInput({ title: "x" })]), { added: [], evicted: 0, invalid: 1 });
  assert.equal(s.rev, rev);
});

// ── zapis ────────────────────────────────────────────────────────────────────────────────────

test("zapis odroczony: mutacje scalone, plik dopiero po saveDelayMs; ponowny load() zapisuje zaległe zmiany", async () => {
  const { d, file, s } = await setup({ saveDelayMs: 40 });
  s.createRoutine(draft(), PROJ);
  s.createRoutine(draft({ title: "Druga rutyna" }), PROJ);
  assert.deepEqual(await readdir(d), [], "nie od razu");
  await sleep(10);
  assert.deepEqual(await readdir(d), [], "przed upływem odroczenia");
  await waitFor(async () => (await readdir(d)).includes("routines.json"));
  await s.flush();
  assert.equal((await readJson(file)).rev, 2);
  s.createRoutine(draft({ title: "Trzecia rutyna" }), PROJ);
  await s.load(); // bez flush: load() najpierw zapisuje zaległe
  assert.equal(s.routines().length, 3);
  assert.equal(s.rev, 3);
});

test("zapis nieudany → log klasy, brak .tmp, zmiany zostają do następnej próby", async () => {
  const { d, file, logs, s } = await setup();
  await mkdir(file);
  await writeFile(join(file, "blokada"), "x");
  s.createRoutine(draft(), PROJ);
  await s.flush();
  assert.equal(s.stats.saveErrors, 1);
  const failed = logs.filter((l) => l.event === "routines.save-failed");
  assert.equal(failed.length, 1);
  assert.match(String(failed[0].fields?.code), /^[A-Z0-9_]+$/);
  assert.deepEqual((await readdir(d)).filter((f) => f.includes(".tmp")), [], "tmp sprzątnięty");
  await rm(file, { recursive: true });
  await s.flush();
  const raw = await readJson(file);
  assert.equal(raw.routines.length, 1, "zaległa zmiana zapisana przy następnej próbie");
  assert.deepEqual(await readdir(d), ["routines.json"]);
});

test("Routine pasuje strukturalnie do ScheduleRoutine (tsc) i działa z dueRoutines", async () => {
  const { s, clock } = await setup();
  const r = s.createRoutine(draft({ trigger: "reminder", reminder: { cadence: "daily", time: "09:00" } }), PROJ);
  const list: readonly ScheduleRoutine[] = s.routines();
  const created = new Date(r.createdAt);
  clock.t = new Date(created.getFullYear(), created.getMonth(), created.getDate() + 2, 23, 0).getTime();
  assert.deepEqual(dueRoutines(list, clock.t).map((x) => x.id), [r.id]);
  const proposals: readonly Proposal[] = s.proposals();
  assert.deepEqual(proposals, []);
});

// ── validateDraft (§6.3) ─────────────────────────────────────────────────────────────────────

test("validateDraft: normalizacja (tytuł, szablon, etykiety, nieużyte placeholdery, mode, weekday)", () => {
  const r = validateDraft({
    title: "  Przegląd\nzgłoszeń  ", projectId: PID, template: "\r\n Zrób przegląd dla {{ a }} i {{a}}. \r\n",
    placeholders: [{ name: "b", label: "B" }, { name: "a", label: "", example: "klienta X" }], mode: null,
    trigger: "reminder", reminder: { cadence: "daily", weekday: 3, time: "07:30" }, extra: "pominięte",
  });
  assert.deepEqual(r, {
    ok: true,
    draft: {
      title: "Przegląd zgłoszeń", projectId: PID, template: "Zrób przegląd dla {{ a }} i {{a}}.",
      placeholders: [{ name: "a", label: "a", example: "klienta X" }], mode: "default",
      trigger: "reminder", reminder: { cadence: "daily", time: "07:30" },
    },
  });
  const weekly = validateDraft(draft({ trigger: "reminder", reminder: { cadence: "weekly", weekday: 7, time: "23:59" } }));
  assert.ok(weekly.ok && weekly.draft.reminder?.weekday === 7);
  const noExample = validateDraft(draft({ placeholders: [{ name: "dni", label: "Dni" }] }));
  assert.ok(noExample.ok && noExample.draft.placeholders[0].example === "", "edytor bez przykładu → próbna wartość = nazwa");
});

test("validateDraft: kody błędów bad-<pole> bez treści użytkownika", () => {
  const cases: Array<[Record<string, unknown> | string, string, Record<string, string>?]> = [
    ["nie obiekt", "bad-draft"],
    [draft({ title: " ab " }), "bad-title"],
    [draft({ title: 12 }), "bad-title"],
    [draft({ projectId: "p_XYZ" }), "bad-project"],
    [draft({ template: 7 }), "bad-template"],
    [draft({ template: "   ", placeholders: [] }), "bad-template", { reason: "empty" }],
    [draft({ template: "Zrób " + "x".repeat(2000), placeholders: [] }), "bad-template", { reason: "too-long" }],
    [draft({ template: "/standup raport", placeholders: [] }), "bad-template", { reason: "prompt" }],
    [draft({ template: "!ls -la", placeholders: [] }), "bad-template", { reason: "prompt" }],
    [draft({ template: "Wyślij z hasło: Tajne123!x", placeholders: [] }), "bad-template", { reason: "secret" }],
    [draft({ template: "{{cmd}} na repo", placeholders: [{ name: "cmd", example: "/deploy" }] }), "bad-template", { reason: "prompt" }],
    [draft({ template: "Zrób raport dla {{klient}}.", placeholders: [] }), "bad-placeholder", { name: "klient" }],
    [draft({ template: "Zrób {{Klient}}.", placeholders: [] }), "bad-placeholder", { name: "Klient" }],
    [draft({ placeholders: [{ name: "dni" }, { name: "dni" }] }), "bad-placeholder", { name: "dni" }],
    [draft({ template: "{{a}} {{b}} {{c}} {{d}} {{e}} razem", placeholders: ["a", "b", "c", "d", "e"].map((name) => ({ name })) }), "bad-placeholder", { name: "e" }],
    [draft({ placeholders: [{ name: "dni", example: "gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789" }] }), "bad-placeholder", { reason: "secret", name: "dni" }],
    [draft({ placeholders: [{ name: "dni", label: 5 }] }), "bad-placeholder", { name: "dni" }],
    [draft({ placeholders: "dni" }), "bad-placeholder"],
    [draft({ placeholders: ["dni"] }), "bad-placeholder"],
    [draft({ mode: "bypassPermissions" }), "bad-mode"],
    [draft({ trigger: "daily" }), "bad-trigger"],
    [draft({ trigger: undefined }), "bad-trigger"],
    [draft({ reminder: { cadence: "daily", time: "09:00" } }), "bad-reminder"],
    [draft({ trigger: "reminder" }), "bad-reminder"],
    [draft({ trigger: "reminder", reminder: { cadence: "weekly", time: "09:00" } }), "bad-reminder"],
    [draft({ trigger: "reminder", reminder: { cadence: "weekly", weekday: 8, time: "09:00" } }), "bad-reminder"],
    [draft({ trigger: "reminder", reminder: { cadence: "daily", time: "9:00" } }), "bad-reminder"],
    [draft({ trigger: "reminder", reminder: { cadence: "monthly", time: "09:00" } }), "bad-reminder"],
  ];
  for (const [input, error, more] of cases) {
    const r = validateDraft(input);
    assert.equal(r.ok, false, `${error}: ${JSON.stringify(input).slice(0, 80)}`);
    if (r.ok) continue;
    assert.equal(r.error, error, JSON.stringify(input).slice(0, 120));
    const { ok: _ok, error: _e, ...rest } = r;
    assert.deepEqual(rest, more ?? {}, JSON.stringify(input).slice(0, 120));
  }
});

test("nieudany zapis (przejściowa awaria katalogu) jest ponawiany sam; po restarcie bez close zmiana jest na dysku", async () => {
  const d = await mkdtemp(join(tmpdir(), "mc-rt-retry-"));
  const sub = join(d, "state"), file = join(sub, "routines.json");
  const logs: string[] = [];
  const s = new RoutineStore(file, { saveDelayMs: 20, log: (e) => logs.push(e) });
  await s.load();
  const r = s.createRoutine(draft(), PROJ);
  await s.flush();
  const saved = await readFile(file, "utf8");
  await rm(sub, { recursive: true }); await writeFile(sub, "x"); // w miejscu katalogu stanu leży plik
  const upd = s.updateRoutine(r.id, { enabled: false });
  assert.equal(upd.enabled, false);
  await sleep(150); // odroczony zapis padł
  assert.ok(s.stats.saveErrors >= 1);
  assert.equal(s.unsaved, true);
  assert.ok(logs.includes("routines.save-failed"));
  await rm(sub); await mkdir(sub, { mode: 0o700 }); await writeFile(file, saved); // awaria minęła, plik sprzed niej
  for (let i = 0; i < 40 && s.unsaved; i++) await sleep(50);
  assert.equal(s.unsaved, false, "magazyn sam ponowił zapis");
  const again = new RoutineStore(file); // restart bez close
  await again.load();
  assert.equal(again.routine(r.id)?.enabled, false);
});
