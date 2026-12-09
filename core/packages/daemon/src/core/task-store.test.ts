/** WP1-D3 (spec D1 v2 §5.1, §5.7–5.8, §9.1; K0-17a, K0-17b, K0-21a, K0-28a): magazyn zadań `tasks.json` —
 *  `version:1`, zapis atomowy 0600 odroczony, nieznane pola zachowane, `version: 2` → tylko odczyt,
 *  uszkodzony plik → `.bad-<ts>`, limit 500, TTL 180 dni, aktywne → `lost` przy starcie, `runs[]` przy
 *  „Kontynuuj”, identyfikatory zgodne z TASK_ID_RE. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { TASK_ID_RE } from "@mc/shared/src/dock/text-rules";
import { resolveDockPaths } from "../paths";
import {
  TASK_MODES, TASK_PROMPT_MAX, TASK_RESULT_HEAD_MAX, TASK_RUNS_MAX, TASK_SOURCES, TASK_STATUSES, TASK_STORE_MAX_RECORDS,
  TASK_STORE_PERSIST_DELAY_MS, TASK_STORE_TTL_MS, TASKS_FILE_VERSION, TaskStore, TaskStoreError,
  type TaskCreateInput, type TaskPatch,
} from "./task-store";

const T = Date.UTC(2026, 9, 26, 10, 0, 0);
const DAY = 86_400_000;
const NAME = "20261025-213512-k3f9qz";

const sid = (n: number) => `0b6f6a0e-8a3c-4c1e-9f55-${n.toString(16).padStart(12, "0")}`;
const tid = (n: number) => `t_${n.toString(16).padStart(8, "0")}`;
const cid = (n: number) => `client-${String(n).padStart(10, "0")}`;
const sleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

type Log = Array<{ event: string; fields?: Record<string, unknown> }>;

async function tempDir(t: { after: (fn: () => Promise<void>) => void }): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "mc-tasks-"));
  t.after(async () => {
    await chmod(dir, 0o700).catch(() => undefined);
    await rm(dir, { recursive: true, force: true });
  });
  return dir;
}

function input(n: number, over: Partial<TaskCreateInput> = {}): TaskCreateInput {
  return {
    clientId: cid(n), sid: sid(n), projectId: "p_3f9a1c2b", projectLabel: "modular-context",
    title: `Popraw literówkę ${n}`, prompt: `Popraw literówkę w nagłówku strony ${n}`, source: "board", mode: "default", ...over,
  };
}

function diskRec(n: number, over: Record<string, unknown> = {}): Record<string, unknown> {
  const created = T - DAY + n;
  return {
    id: tid(n), clientId: cid(n), sid: sid(n), projectId: "p_3f9a1c2b", projectLabel: "core", title: `Zadanie ${n}`,
    prompt: `Polecenie numer ${n}`, source: "board", mode: "default", status: "done", createdAt: created,
    startedAt: created + 10, endedAt: created + 1000,
    runs: [{ startedAt: created, endedAt: created + 1000, resume: false, status: "done" }], ...over,
  };
}

function storeAt(file: string, clock: { now: number }, log: Log = [], extra: Record<string, unknown> = {}): TaskStore {
  return new TaskStore(file, {
    now: () => clock.now, persistDelayMs: 10, log: (event, fields) => { log.push({ event, fields }); }, ...extra,
  });
}

async function readJson(file: string): Promise<any> {
  return JSON.parse(await readFile(file, "utf8"));
}

function code(fn: () => unknown): string {
  try { fn(); } catch (e) {
    assert.ok(e instanceof TaskStoreError, String(e));
    return e.field ? `${e.code}:${e.field}` : e.code;
  }
  assert.fail("brak wyjątku");
}

test("stałe zgodne ze spec D1 v2 §5.1 i §5.4: version 1, 500 rekordów, 180 dni, 2 s, resultHead 160, polecenie 4000", () => {
  assert.equal(TASKS_FILE_VERSION, 1);
  assert.equal(TASK_STORE_MAX_RECORDS, 500);
  assert.equal(TASK_STORE_TTL_MS, 180 * DAY);
  assert.equal(TASK_STORE_PERSIST_DELAY_MS, 2_000);
  assert.equal(TASK_RESULT_HEAD_MAX, 160);
  assert.equal(TASK_PROMPT_MAX, 4000);
  assert.deepEqual([...TASK_SOURCES], ["board", "voice", "routine"]);
  assert.deepEqual([...TASK_MODES], ["default", "acceptEdits", "plan"]);
  assert.deepEqual([...TASK_STATUSES], ["starting", "running", "waiting", "done", "failed", "stopped", "lost"]);
});

test("create: id z TASK_ID_RE (K0-17b), `version:1`, plik 0600, zapis odroczony i atomowy (tmp → rename)", async (t) => {
  const dir = await tempDir(t);
  const file = resolveDockPaths({ env: { MC_DOCK_DIR: dir }, home: dir }).tasks;
  assert.equal(file, join(dir, "tasks.json"));
  const clock = { now: T };
  const store = new TaskStore(file, { now: () => clock.now, persistDelayMs: 60 });
  const load = await store.load();
  assert.deepEqual(load, { lost: [], records: 0, readOnly: null });
  const a = store.create(input(1));
  assert.match(a.id, TASK_ID_RE);
  assert.equal(a.status, "starting");
  assert.equal(a.createdAt, T);
  assert.deepEqual(a.runs, [{ startedAt: T, resume: false, status: "starting" }]);
  assert.equal(a.endedAt, undefined);
  store.create(input(2));
  // Odroczenie: tuż po zmianie pliku jeszcze nie ma.
  await assert.rejects(stat(file), { code: "ENOENT" });
  await sleep(250);
  const first = await stat(file);
  assert.equal(first.mode & 0o777, 0o600);
  const disk = await readJson(file);
  assert.equal(disk.version, 1);
  assert.deepEqual(disk.tasks.map((r: any) => r.sid), [sid(1), sid(2)]);
  assert.equal(disk.tasks[0].prompt, input(1).prompt);
  assert.deepEqual(await readdir(dir), ["tasks.json"], "bez pozostałości .tmp");
  // Kolejny zapis podmienia plik przez rename (nowy i-węzeł), nie nadpisuje go w miejscu.
  await chmod(file, 0o644);
  store.update(a.id, { status: "running", startedAt: T + 5 });
  await store.flush();
  const second = await stat(file);
  assert.notEqual(second.ino, first.ino);
  assert.equal(second.mode & 0o777, 0o600);
  assert.equal((await readJson(file)).tasks[0].status, "running");
  await store.close();
});

test("domyślne odroczenie 2 s: bez flush pliku nie ma, close() zapisuje zaległą zmianę", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const store = new TaskStore(file, { now: () => T });
  await store.load();
  store.create(input(1));
  await sleep(150);
  await assert.rejects(stat(file), { code: "ENOENT" });
  await store.close();
  assert.equal((await readJson(file)).tasks.length, 1);
  // Po close() zmiany zostają w pamięci, bez zapisu.
  store.create(input(2));
  await sleep(50);
  assert.equal(store.size, 2);
  assert.equal((await readJson(file)).tasks.length, 1);
});

test("plik z nieznanymi polami zachowany po zapisie (korzeń, rekord, przebieg, shot); wołający ich nie widzi", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const rec1 = {
    ...diskRec(1), future: { queue: "q1", n: 3 }, shot: { name: NAME, bytes: 812345, width: 720 },
    runs: [{ startedAt: T - DAY, endedAt: T - DAY + 500, resume: false, status: "done", tokensIn: 1234 }],
  };
  const rec2 = diskRec(2, { routineId: "rt_4f9a1c2b7d3e", source: "routine", laterField: [1, 2, 3], constructor: "c", toString: "s" });
  const root = { version: 1, meta: { app: "moduleONE 1.1", flags: [1, 2] }, tasks: [rec1, rec2] };
  await writeFile(file, JSON.stringify(root, null, 2), { mode: 0o600 });
  const clock = { now: T };
  const log: Log = [];
  const store = storeAt(file, clock, log);
  const load = await store.load();
  assert.equal(load.records, 2);
  const seen = store.get(tid(1))!;
  assert.equal("future" in seen, false);
  assert.deepEqual(seen.shot, { name: NAME, bytes: 812345 });
  assert.equal("tokensIn" in seen.runs[0]!, false);
  assert.equal(store.get(tid(2))!.routineId, "rt_4f9a1c2b7d3e");
  // Zmiany pól znanych: nowy przebieg, koniec, wskazówka.
  clock.now = T + 1000;
  store.beginRun(tid(1));
  clock.now = T + 2000;
  store.endRun(tid(1), { status: "done", costUsd: 0.12, turns: 3, durationMs: 900 });
  store.update(tid(1), { hint: "folder-denied" });
  await store.flush();
  const disk = await readJson(file);
  assert.deepEqual(disk.meta, root.meta);
  const [d1, d2] = disk.tasks;
  assert.deepEqual(d1.future, rec1.future);
  assert.deepEqual(d1.shot, rec1.shot);
  assert.equal(d1.runs.length, 2);
  assert.equal(d1.runs[0].tokensIn, 1234);
  assert.deepEqual(d1.runs[1], { startedAt: T + 1000, endedAt: T + 2000, resume: true, status: "done", costUsd: 0.12, durationMs: 900, turns: 3 });
  assert.equal(d1.hint, "folder-denied");
  assert.equal(d1.endedAt, T + 2000);
  assert.deepEqual(d2, rec2, "rekord bez zmian zostaje taki sam");
  assert.deepEqual(await readdir(dir), ["tasks.json"], "brak kopii .bad przy samych nieznanych polach");
  assert.equal(log.some((l) => l.event === "tasks.invalid"), false);
  await store.close();
});

test("`version: 2` → tylko odczyt: rekordy zgodne z v1 widoczne, zmiany w pamięci, plik nietknięty bajt w bajt", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const running = diskRec(3, { status: "running", osPid: 4242, runs: [{ startedAt: T - 50, resume: false, status: "running" }] });
  delete running.endedAt;
  const text = JSON.stringify({ version: 2, index: { by: "sid" }, tasks: [diskRec(1), { id: "nowy-format", v2: true }, running] }, null, 2) + "\n";
  await writeFile(file, text, { mode: 0o600 });
  const before = await stat(file);
  const clock = { now: T };
  const log: Log = [];
  const store = storeAt(file, clock, log);
  const load = await store.load();
  assert.equal(load.readOnly, "newer-version");
  assert.equal(store.readOnly, "newer-version");
  assert.equal(load.records, 2);
  assert.deepEqual(load.lost.map((r) => [r.id, r.status, r.osPid]), [[tid(3), "lost", 4242]]);
  assert.equal(store.get(tid(1))!.prompt, "Polecenie numer 1");
  const created = store.create(input(9));
  store.beginRun(tid(1));
  store.update(created.id, { status: "running" });
  await store.flush();
  await store.close();
  assert.equal(await readFile(file, "utf8"), text);
  assert.equal((await stat(file)).mtimeMs, before.mtimeMs);
  assert.deepEqual(await readdir(dir), ["tasks.json"]);
  assert.equal(log.filter((l) => l.event === "tasks.newer-version").length, 1);
  assert.deepEqual(log.filter((l) => l.event === "tasks.read-only"), [{ event: "tasks.read-only", fields: { reason: "newer-version" } }]);
  assert.equal(log.some((l) => l.event === "tasks.write-error"), false);
});

test("uszkodzony plik → `.bad-<ts>` (oryginał bez zmian), pusty magazyn, następny zapis tworzy poprawny plik", async (t) => {
  const cases: Array<[string, string]> = [
    ["json", "{ nie json"],
    ["root", "[]"],
    ["version", JSON.stringify({ tasks: [] })],
    ["version", JSON.stringify({ version: 0, tasks: [] })],
    ["version", JSON.stringify({ version: 1.5, tasks: [] })],
    ["version", JSON.stringify({ version: "1", tasks: [] })],
    ["tasks", JSON.stringify({ version: 1, tasks: { a: 1 } })],
  ];
  for (const [reason, text] of cases) {
    const dir = await tempDir(t);
    const file = join(dir, "tasks.json");
    await writeFile(file, text, { mode: 0o600 });
    const log: Log = [];
    const store = storeAt(file, { now: T }, log);
    const load = await store.load();
    assert.deepEqual(load, { lost: [], records: 0, readOnly: null }, text);
    assert.deepEqual(await readdir(dir), [`tasks.json.bad-${T}`], text);
    assert.equal(await readFile(join(dir, `tasks.json.bad-${T}`), "utf8"), text);
    assert.deepEqual(log, [{ event: "tasks.corrupt", fields: { reason } }], text);
    store.create(input(1));
    await store.close();
    const disk = await readJson(file);
    assert.equal(disk.version, 1);
    assert.equal(disk.tasks.length, 1);
  }
});

test("uszkodzony plik: druga kopia z tej samej milisekundy nie nadpisuje pierwszej; katalog w miejscu pliku też odsunięty", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  for (const text of ["zepsute 1", "zepsute 2"]) {
    await writeFile(file, text);
    await storeAt(file, { now: T }).load();
  }
  assert.deepEqual((await readdir(dir)).sort(), [`tasks.json.bad-${T}`, `tasks.json.bad-${T}-1`]);
  assert.equal(await readFile(join(dir, `tasks.json.bad-${T}`), "utf8"), "zepsute 1");
  assert.equal(await readFile(join(dir, `tasks.json.bad-${T}-1`), "utf8"), "zepsute 2");
  const dir2 = await tempDir(t);
  await mkdir(join(dir2, "tasks.json"));
  const log: Log = [];
  assert.equal((await storeAt(join(dir2, "tasks.json"), { now: T }, log).load()).records, 0);
  assert.deepEqual(await readdir(dir2), [`tasks.json.bad-${T}`]);
  assert.deepEqual(log, [{ event: "tasks.corrupt", fields: { reason: "not-file" } }]);
});

test("plik nieczytelny → odsunięty; plik, którego nie da się odsunąć → tylko odczyt `unreadable` bez nadpisania", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  await writeFile(file, JSON.stringify({ version: 1, tasks: [diskRec(1)] }), { mode: 0o000 });
  const log: Log = [];
  const store = storeAt(file, { now: T }, log);
  assert.equal((await store.load()).records, 0);
  assert.deepEqual(await readdir(dir), [`tasks.json.bad-${T}`]);
  assert.equal(log[0]?.event, "tasks.corrupt");
  assert.equal(log[0]?.fields?.reason, "read");
  assert.equal(log[0]?.fields?.code, "EACCES");
  const dir2 = await tempDir(t);
  const file2 = join(dir2, "tasks.json");
  await writeFile(file2, "{ zepsuty", { mode: 0o600 });
  await chmod(dir2, 0o500);
  const log2: Log = [];
  const store2 = storeAt(file2, { now: T }, log2);
  const load = await store2.load();
  assert.equal(load.readOnly, "unreadable");
  store2.create(input(1));
  await store2.close();
  await chmod(dir2, 0o700);
  assert.deepEqual(await readdir(dir2), ["tasks.json"]);
  assert.equal(await readFile(file2, "utf8"), "{ zepsuty");
  assert.equal(log2[0]?.event, "tasks.corrupt");
  assert.equal(log2[0]?.fields?.moved, false);
});

test("rekord niepoprawny (id spoza TASK_ID_RE, duplikat, routine bez routineId) pominięty, zła wartość pola opcjonalnego pominięta; oryginał w kopii `.bad-<ts>`", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const goodRun = { startedAt: T - DAY, endedAt: T - DAY + 10, resume: false, status: "done" };
  const tasks = [
    diskRec(1),
    diskRec(2, { id: "t_12345" }),
    diskRec(3, { id: "task-3" }),
    diskRec(4, { id: tid(1) }),
    diskRec(5, { source: "routine" }),
    diskRec(6, { sid: "nie-uuid" }),
    diskRec(7, { osPid: -5, errorClass: "Error: brak pliku /Users/ktos/tajne.txt", cwdSeen: "wzgledna/sciezka" }),
    diskRec(8, { routineId: "rt_4f9a1c2b7d3e" }),
    diskRec(9, { runs: [goodRun, { startedAt: "wczoraj", resume: false, status: "done" }] }),
  ];
  const text = JSON.stringify({ version: 1, tasks });
  await writeFile(file, text, { mode: 0o600 });
  const log: Log = [];
  const store = storeAt(file, { now: T }, log);
  const load = await store.load();
  assert.equal(load.records, 4);
  assert.deepEqual(store.list().map((r) => r.id).sort(), [tid(1), tid(7), tid(8), tid(9)]);
  const r7 = store.get(tid(7))!;
  assert.equal(r7.osPid, undefined);
  assert.equal(r7.errorClass, undefined);
  assert.equal(r7.cwdSeen, undefined);
  assert.equal(store.get(tid(8))!.routineId, undefined, "routineId przy source board pominięty");
  assert.equal(store.get(tid(9))!.runs.length, 1);
  assert.deepEqual(log.find((l) => l.event === "tasks.invalid")?.fields, { records: 5, fields: 5 });
  assert.equal(await readFile(join(dir, `tasks.json.bad-${T}`), "utf8"), text, "kopia oryginału bajt w bajt");
  await store.flush();
  const disk = await readJson(file);
  assert.deepEqual(disk.tasks.map((r: any) => r.id).sort(), [tid(1), tid(7), tid(8), tid(9)]);
  assert.equal("osPid" in disk.tasks.find((r: any) => r.id === tid(7)), false);
  const logged = JSON.stringify(log);
  for (const secret of ["/Users/ktos", "Polecenie numer", "Zadanie 7", sid(7), cid(7)]) assert.equal(logged.includes(secret), false, secret);
  await store.close();
});

test("`starting/running/waiting` → `lost` przy starcie; kopie dla sprawdzenia sierot (osPid, sid); zakończone bez zmian", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const open = (n: number, status: string, over: Record<string, unknown> = {}) => {
    const r = diskRec(n, { status, runs: [{ startedAt: T - 100, resume: false, status }], ...over });
    delete r.endedAt;
    return r;
  };
  const done = diskRec(4);
  await writeFile(file, JSON.stringify({ version: 1, tasks: [open(1, "starting"), open(2, "running", { osPid: 4242 }), open(3, "waiting"), done] }));
  const log: Log = [];
  const store = storeAt(file, { now: T }, log);
  const load = await store.load();
  assert.deepEqual(load.lost.map((r) => r.id), [tid(1), tid(2), tid(3)]);
  for (const r of load.lost) {
    assert.equal(r.status, "lost");
    assert.equal(r.endedAt, T);
    assert.deepEqual(r.runs.at(-1), { startedAt: T - 100, endedAt: T, resume: false, status: "lost" });
  }
  assert.equal(load.lost[1]!.osPid, 4242);
  assert.equal(load.lost[1]!.sid, sid(2));
  assert.deepEqual(store.get(tid(4)), done);
  assert.deepEqual(store.active(), []);
  assert.deepEqual(log.filter((l) => l.event === "tasks.lost"), [{ event: "tasks.lost", fields: { count: 3 } }]);
  await store.flush();
  assert.deepEqual((await readJson(file)).tasks.map((r: any) => r.status), ["lost", "lost", "lost", "done"]);
  await store.close();
});

test("retencja: TTL 180 dni od ostatniej aktywności (wznowione stare zadanie zostaje), limit 500 — najstarsze zakończone pierwsze", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const old = diskRec(1, { createdAt: T - 181 * DAY, startedAt: T - 181 * DAY, endedAt: T - 181 * DAY + 5,
    runs: [{ startedAt: T - 181 * DAY, endedAt: T - 181 * DAY + 5, resume: false, status: "done" }] });
  const recent = diskRec(2, { createdAt: T - 179 * DAY, startedAt: T - 179 * DAY, endedAt: T - 179 * DAY,
    runs: [{ startedAt: T - 179 * DAY, endedAt: T - 179 * DAY, resume: false, status: "done" }] });
  const resumed = diskRec(3, { createdAt: T - 200 * DAY, startedAt: T - 200 * DAY, endedAt: T - DAY, runs: [
    { startedAt: T - 200 * DAY, endedAt: T - 200 * DAY + 5, resume: false, status: "done" },
    { startedAt: T - DAY - 5, endedAt: T - DAY, resume: true, status: "done" }] });
  await writeFile(file, JSON.stringify({ version: 1, tasks: [old, recent, resumed] }));
  const log: Log = [];
  const store = storeAt(file, { now: T }, log);
  assert.equal((await store.load()).records, 2);
  assert.equal(store.get(tid(1)), null);
  assert.ok(store.get(tid(2)) && store.get(tid(3)));
  assert.deepEqual(log.find((l) => l.event === "tasks.pruned")?.fields, { ttl: 1, limit: 0 });
  await store.close();

  const dir2 = await tempDir(t);
  const file2 = join(dir2, "tasks.json");
  const many = Array.from({ length: 505 }, (_, i) => diskRec(i, {
    createdAt: T - (505 - i) * 1000, startedAt: T - (505 - i) * 1000, endedAt: T - (505 - i) * 1000 + 1,
    runs: [{ startedAt: T - (505 - i) * 1000, endedAt: T - (505 - i) * 1000 + 1, resume: false, status: "done" }],
  }));
  await writeFile(file2, JSON.stringify({ version: 1, tasks: many }));
  const store2 = storeAt(file2, { now: T });
  assert.equal((await store2.load()).records, 500);
  for (let i = 0; i < 5; i++) assert.equal(store2.get(tid(i)), null, `najstarszy ${i}`);
  assert.ok(store2.get(tid(5)) && store2.get(tid(504)));
  await store2.flush();
  assert.equal((await readJson(file2)).tasks.length, 500);
  await store2.close();
});

test("retencja nigdy nie usuwa zadań aktywnych (limit i TTL); po zakończeniu limit działa", async (t) => {
  const dir = await tempDir(t);
  const clock = { now: T };
  const store = storeAt(join(dir, "tasks.json"), clock, [], { maxRecords: 3, ttlMs: 1000 });
  await store.load();
  const ids = [1, 2, 3, 4].map((n) => { clock.now = T + n; return store.create(input(n)).id; });
  assert.equal(store.size, 4, "4 aktywne > limit 3 — zostają");
  clock.now = T + 10_000;
  store.create(input(5));
  assert.equal(store.size, 5, "TTL nie dotyczy aktywnych");
  for (const [i, id] of ids.entries()) { clock.now = T + 20_000 + i; store.endRun(id, { status: "done" }); }
  clock.now = T + 20_500;
  store.create(input(6));
  // 4 zakończone + 2 aktywne, limit 3 → zostaje 1 najświeższy zakończony i 2 aktywne.
  assert.deepEqual(store.list({ limit: 10 }).map((r) => r.id).sort(), [ids[3]!, store.bySid(sid(5))!.id, store.bySid(sid(6))!.id].sort());
  clock.now = T + 40_000;
  store.endRun(store.bySid(sid(5))!.id, { status: "stopped", errorClass: "no-answer" });
  await store.flush();
  // TTL 1 s: zakończony 20 s temu znika przy zapisie, zakończony przed chwilą zostaje.
  assert.deepEqual(store.list({ limit: 10 }).map((r) => r.sid).sort(), [sid(5), sid(6)]);
  await store.close();
});

test("„Kontynuuj”: `runs[]` dostaje przebieg `resume:true`, rekord wraca do `starting`; endRun/beginRun pilnują cyklu życia", async (t) => {
  const dir = await tempDir(t);
  const clock = { now: T };
  const store = storeAt(join(dir, "tasks.json"), clock);
  await store.load();
  const rec = store.create(input(1, { mode: "plan", source: "voice", shot: { name: NAME, bytes: 812345 } }));
  clock.now = T + 100;
  store.update(rec.id, { status: "running", startedAt: T + 100, osPid: 777, claudeVersion: "2.1.310", model: "claude-opus-4-1", cwdSeen: "/Users/x/projekt" });
  store.update(rec.id, { status: "waiting" });
  assert.equal(store.get(rec.id)!.runs[0]!.status, "waiting");
  store.update(rec.id, { status: "running" });
  clock.now = T + 5000;
  const failed = store.endRun(rec.id, { status: "failed", errorClass: "exit-1", costUsd: 0.05, durationMs: 1200, turns: 2, resultHead: "x".repeat(300) });
  assert.equal(failed.status, "failed");
  assert.equal(failed.endedAt, T + 5000);
  assert.equal(failed.errorClass, "exit-1");
  assert.equal(failed.resultHead!.length, TASK_RESULT_HEAD_MAX);
  assert.deepEqual(failed.runs, [{ startedAt: T, endedAt: T + 5000, resume: false, status: "failed", errorClass: "exit-1", costUsd: 0.05, durationMs: 1200, turns: 2 }]);
  assert.equal(code(() => store.endRun(rec.id, { status: "done" })), "not-running");
  assert.equal(code(() => store.update(rec.id, { status: "running" })), "not-running");
  clock.now = T + 9000;
  const again = store.beginRun(rec.id);
  assert.equal(again.status, "starting");
  assert.equal(again.endedAt, undefined);
  assert.equal(again.errorClass, undefined);
  assert.equal(again.sid, rec.sid);
  assert.equal(again.prompt, rec.prompt);
  assert.deepEqual(again.shot, { name: NAME, bytes: 812345 });
  assert.deepEqual(again.runs[1], { startedAt: T + 9000, resume: true, status: "starting" });
  assert.equal(code(() => store.beginRun(rec.id)), "task-running");
  clock.now = T + 9500;
  const done = store.endRun(rec.id, { status: "done" });
  assert.equal(done.errorClass, undefined);
  assert.equal(done.runs[1]!.status, "done");
  assert.deepEqual(store.runStartsSince(T), [T, T + 9000]);
  assert.deepEqual(store.runStartsSince(T + 1), [T + 9000]);
  assert.equal(store.bySid(rec.sid)!.id, rec.id);
  assert.equal(store.byClientId(rec.clientId)!.id, rec.id);
  for (let i = 0; i < TASK_RUNS_MAX + 1; i++) {
    clock.now = T + 10_000 + i * 10;
    store.beginRun(rec.id);
    store.endRun(rec.id, { status: "done" });
  }
  const capped = store.get(rec.id)!;
  assert.equal(capped.runs.length, TASK_RUNS_MAX);
  assert.ok(capped.runs.every((r) => r.resume), "najstarszy przebieg (start) wypadł jako pierwszy");
  await store.close();
});

test("create: walidacja pól (K0-17a, K0-17b, K0-21a), duplikaty id i sid, nieznane klucze; komunikat bez wartości", async (t) => {
  const dir = await tempDir(t);
  const store = storeAt(join(dir, "tasks.json"), { now: T });
  await store.load();
  const bad: Array<[Partial<TaskCreateInput> & Record<string, unknown>, string]> = [
    [{ id: "t_123" }, "bad-record:id"],
    [{ id: "t_0000000g" }, "bad-record:id"],
    [{ id: "T_0000000A" }, "bad-record:id"],
    [{ id: "task-1" }, "bad-record:id"],
    [{ clientId: "krotki" }, "bad-record:clientId"],
    [{ sid: "nie-uuid" }, "bad-record:sid"],
    [{ projectId: "p_xyz" }, "bad-record:projectId"],
    [{ prompt: "" }, "bad-record:prompt"],
    [{ prompt: "x".repeat(TASK_PROMPT_MAX + 1) }, "bad-record:prompt"],
    [{ source: "routine" }, "bad-record:routineId"],
    [{ source: "board", routineId: "rt_4f9a1c2b7d3e" }, "bad-record:routineId"],
    [{ source: "routine", routineId: "rt_xyz" }, "bad-record:routineId"],
    [{ source: "terminal" as never }, "bad-record:source"],
    [{ mode: "bypassPermissions" as never }, "bad-record:mode"],
    [{ shot: { name: `${NAME}.png`, bytes: 1 } }, "bad-record:shot"],
    [{ shot: { name: NAME, bytes: -1 } }, "bad-record:shot"],
    [{ foo: 1 }, "bad-record:foo"],
    [{ status: "done" } as never, "bad-record:status"],
    [{ createdAt: 1 } as never, "bad-record:createdAt"],
  ];
  for (const [over, expected] of bad) assert.equal(code(() => store.create(input(1, over))), expected, JSON.stringify(over).slice(0, 80));
  assert.equal(store.size, 0);
  const routine = store.create(input(2, { source: "routine", routineId: "rt_4f9a1c2b7d3e", mode: "acceptEdits" }));
  assert.equal(routine.routineId, "rt_4f9a1c2b7d3e");
  const fixed = store.create(input(3, { id: "t_9c1e5a7f", shot: { name: NAME, bytes: 10 } }));
  assert.equal(fixed.id, "t_9c1e5a7f");
  assert.deepEqual(fixed.shot, { name: NAME, bytes: 10 });
  assert.equal(code(() => store.create(input(4, { id: "t_9c1e5a7f" }))), "duplicate-id");
  assert.equal(code(() => store.create(input(5, { sid: sid(3) }))), "duplicate-sid");
  const fresh = storeAt(join(dir, "inny.json"), { now: T });
  assert.equal(code(() => fresh.create(input(7))), "not-loaded", "zmiana przed load() nie nadpisze pliku pustym stanem");
  assert.equal(code(() => fresh.beginRun(tid(1))), "not-loaded");
  const ids = new Set<string>();
  for (let i = 0; i < 200; i++) { const id = store.newId(); assert.match(id, TASK_ID_RE); assert.notEqual(id, "t_9c1e5a7f"); ids.add(id); }
  assert.ok(ids.size > 190);
  try { store.create(input(6, { clientId: "zly", prompt: "TAJNE polecenie właściciela" })); assert.fail("brak wyjątku"); }
  catch (e) { assert.ok(e instanceof TaskStoreError); assert.equal(e.message.includes("TAJNE"), false); assert.equal(e.message.includes("zly"), false); }
  await store.close();
});

test("update: tylko pola przebiegu; usuwanie przez undefined; klasy zamiast tekstu; błąd nie zmienia rekordu", async (t) => {
  const dir = await tempDir(t);
  const store = storeAt(join(dir, "tasks.json"), { now: T });
  await store.load();
  const rec = store.create(input(1));
  const p = (x: Record<string, unknown>) => x as TaskPatch;
  const bad: Array<[Record<string, unknown>, string]> = [
    [{ prompt: "inne polecenie" }, "bad-record:prompt"],
    [{ sid: sid(9) }, "bad-record:sid"],
    [{ source: "voice" }, "bad-record:source"],
    [{ shot: { name: NAME, bytes: 1 } }, "bad-record:shot"],
    [{ errorClass: "exit-1" }, "bad-record:errorClass"],
    [{ hint: "Operation not permitted: /Users/x/tajne" }, "bad-record:hint"],
    [{ title: undefined }, "bad-record:title"],
    [{ status: "done" }, "bad-record:status"],
    [{ osPid: 0 }, "bad-record:osPid"],
    [{ cwdSeen: "wzgledna/sciezka" }, "bad-record:cwdSeen"],
    [{ claudeVersion: "2.1 beta" }, "bad-record:claudeVersion"],
    [{ hint: "folder-denied", osPid: -1 }, "bad-record:osPid"],
  ];
  for (const [patch, expected] of bad) assert.equal(code(() => store.update(rec.id, p(patch))), expected, JSON.stringify(patch));
  assert.deepEqual(store.get(rec.id), rec, "nieudane zmiany niczego nie zapisały");
  assert.equal(store.update(rec.id, { hint: "folder-denied" }).hint, "folder-denied");
  assert.equal("hint" in store.update(rec.id, { hint: undefined }), false);
  assert.equal(Array.from(store.update(rec.id, { resultHead: "ą".repeat(300) }).resultHead!).length, TASK_RESULT_HEAD_MAX);
  const emoji = store.update(rec.id, { resultHead: "😀".repeat(200) }).resultHead!;
  assert.equal(Array.from(emoji).length, TASK_RESULT_HEAD_MAX);
  assert.equal(emoji, "😀".repeat(TASK_RESULT_HEAD_MAX), "bez rozcinania par zastępczych");
  assert.equal(store.update(rec.id, { mode: "acceptEdits", title: "Nowy tytuł" }).mode, "acceptEdits");
  for (const op of [() => store.update(tid(99), {}), () => store.beginRun(tid(99)), () => store.endRun(tid(99), { status: "done" })]) {
    assert.equal(code(op), "unknown-task");
  }
  assert.equal(store.get(tid(99)), null);
  assert.equal(code(() => store.endRun(rec.id, { status: "running" as never })), "bad-record:status");
  assert.equal(code(() => store.endRun(rec.id, { status: "failed", errorClass: "Error: ENOENT /Users/x" })), "bad-record:errorClass");
  assert.equal(code(() => store.endRun(rec.id, { status: "done", costUsd: -1 })), "bad-record:costUsd");
  assert.equal(store.get(rec.id)!.status, "starting");
  await store.close();
});

test("list: bez `prompt`, od najnowszego, `limit`/`before`/`clientId` (najwyżej jeden); kopie odłączone od magazynu", async (t) => {
  const dir = await tempDir(t);
  const clock = { now: T };
  const store = storeAt(join(dir, "tasks.json"), clock);
  await store.load();
  const recs = [1, 2, 3].map((n) => { clock.now = T + n; return store.create(input(n)); });
  store.endRun(recs[1]!.id, { status: "done" });
  clock.now = T + 4;
  const reused = store.create(input(4, { clientId: cid(2) }));
  const all = store.list();
  assert.deepEqual(all.map((r) => r.id), [reused.id, recs[2]!.id, recs[1]!.id, recs[0]!.id]);
  for (const r of all) assert.equal("prompt" in r, false);
  assert.equal(store.list({ limit: 2 }).length, 2);
  assert.deepEqual(store.list({ before: T + 3 }).map((r) => r.id), [recs[1]!.id, recs[0]!.id]);
  assert.deepEqual(store.list({ clientId: cid(2) }).map((r) => r.id), [reused.id]);
  assert.deepEqual(store.list({ clientId: cid(2), before: T + 4 }), []);
  assert.deepEqual(store.list({ clientId: cid(77) }), []);
  assert.equal(store.byClientId(cid(2))!.id, reused.id);
  assert.equal(store.get(recs[0]!.id)!.prompt, input(1).prompt);
  assert.deepEqual(store.active().map((r) => r.id), [reused.id, recs[2]!.id, recs[0]!.id]);
  assert.equal(store.active()[0]!.prompt, input(4).prompt);
  const got = store.get(recs[0]!.id)!;
  got.title = "zmienione";
  got.runs.push({ startedAt: 1, resume: true, status: "done" });
  assert.equal(store.get(recs[0]!.id)!.title, input(1).title);
  assert.equal(store.get(recs[0]!.id)!.runs.length, 1);
  await store.close();
});

test("błąd zapisu → `tasks.write-error` z klasą, bez wyjątku; kolejna zmiana ponawia zapis; logi bez treści", async (t) => {
  const dir = await tempDir(t);
  const file = join(dir, "tasks.json");
  const log: Log = [];
  const clock = { now: T };
  const store = storeAt(file, clock, log);
  await store.load();
  await chmod(dir, 0o500);
  const rec = store.create(input(1, { prompt: "Usuń TAJNY_PLIK z projektu" }));
  await store.flush();
  assert.deepEqual(log.filter((l) => l.event === "tasks.write-error"), [{ event: "tasks.write-error", fields: { code: "EACCES" } }]);
  await chmod(dir, 0o700);
  store.update(rec.id, { status: "running" });
  await sleep(80);
  assert.equal((await readJson(file)).tasks[0].status, "running");
  const logged = JSON.stringify(log);
  for (const secret of ["TAJNY_PLIK", input(1).title, rec.sid, rec.clientId, rec.id, dir]) assert.equal(logged.includes(secret), false, secret);
  await store.close();
});
