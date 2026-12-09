/** WP1-E2 (spec D2 v2 R-a2, §3.2–§3.4, §10.1; K0-25, K0-25a, K0-25b): `RoutineHistory` na plikach
 *  w katalogu tymczasowym. Bez `claude`, bez prawdziwego `~/.claude` i `~/.modular-context`; projekt
 *  rozstrzyga atrapa (`RoutineGate.projectOf` to WP1-E3), zegar i doba lokalna są wstrzyknięte.
 *  „Sekrety” w tekstach są syntetyczne. */
import test from "node:test";
import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, readFile, realpath, rm, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { LogFields } from "../logger";
import type { LocalClock } from "./routine-schedule";
import { fingerprint, looksSecret } from "./routine-text";
import {
  HISTORY_DAILY_MAX,
  HISTORY_MAX_BYTES,
  HISTORY_MAX_ENTRIES,
  HISTORY_PENDING_MAX,
  HISTORY_RETENTION_MS,
  RoutineHistory,
  parseHistoryEntry,
  type HistoryEntry,
  type ProjectResolution,
  type RecordInput,
  type RoutineHistoryOptions,
} from "./routine-history";

const DAY = 86_400_000;
const T0 = Date.UTC(2026, 9, 26, 9, 0, 0); // pon. 26.10.2026 09:00 UTC
const PROJ_A = "p_aaaaaaaa";
const PROJ_B = "p_bbbbbbbb";
const S1 = "11111111-1111-4111-8111-111111111111";
const S2 = "22222222-2222-4222-8222-222222222222";
const S3 = "33333333-3333-4333-8333-333333333333";

/** Doba lokalna = UTC (testy nie zależą od strefy Maca). */
const utcClock: LocalClock = {
  dateOf(ms) { const t = new Date(ms); return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }; },
  at(date, h, mi) { return Date.UTC(date.y, date.m - 1, date.d, h, mi); },
};

/** Atrapa §3.7: `/w/a/**` → projekt A, `/w/b/**` → projekt B, `/w` → not-a-project, reszta → neutral. */
async function fakeResolve(cwd: string): Promise<ProjectResolution> {
  if (cwd === "/w/a" || cwd.startsWith("/w/a/")) return { ok: true, real: cwd, root: "/w/a", projectId: PROJ_A };
  if (cwd === "/w/b" || cwd.startsWith("/w/b/")) return { ok: true, real: cwd, root: "/w/b", projectId: PROJ_B };
  if (cwd === "/w") return { ok: false, cls: "not-a-project" };
  return { ok: false, cls: "neutral" };
}

async function tmp(t: { after: (fn: () => Promise<void>) => void }): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "mc-rhist-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  return dir;
}

interface Harness {
  h: RoutineHistory;
  clock: { now: number };
  logs: Array<[string, LogFields | undefined]>;
  file: string;
}

function make(dir: string, o: Partial<RoutineHistoryOptions> = {}, clock = { now: T0 }): Harness {
  const logs: Array<[string, LogFields | undefined]> = [];
  const file = join(dir, "history.jsonl");
  const h = new RoutineHistory({
    file,
    enabled: () => true,
    resolveProject: fakeResolve,
    now: () => clock.now,
    clock: utcClock,
    log: (e, f) => { logs.push([e, f]); },
    ...o,
  });
  return { h, clock, logs, file };
}

function rec(text: string, o: Partial<RecordInput> = {}): RecordInput {
  return { src: "hook", sid: null, cwd: "/w/a", text, ...o };
}

/** Wiersz v1 w kolejności pól §3.3 (do plików wzorcowych). */
function entryLine(e: Partial<HistoryEntry> & { n: number }): string {
  return JSON.stringify({
    v: 1, n: e.n, at: e.at ?? T0, src: e.src ?? "hook", sid: e.sid ?? null, root: e.root ?? "/w/a",
    projectId: e.projectId ?? PROJ_A, text: e.text ?? `Przygotuj raport numer ${e.n} dla zespołu`,
    fp: e.fp ?? "0123456789ab", cmd: e.cmd ?? false,
  });
}

/** Wiersz v1 o długości dokładnie `bytes` bajtów (bez `\n`). */
function paddedLine(n: number, bytes: number): string {
  const pad = bytes - Buffer.byteLength(entryLine({ n, text: "" }));
  assert.ok(pad >= 1 && pad <= 1000, `pad ${pad}`);
  return entryLine({ n, text: "x".repeat(pad) });
}

function deferred<T>(): { promise: Promise<T>; resolve: (v: T) => void } {
  let resolve!: (v: T) => void;
  const promise = new Promise<T>((r) => { resolve = r; });
  return { promise, resolve };
}

const tick = () => new Promise<void>((r) => setImmediate(r));

async function fileLines(file: string): Promise<string[]> {
  const text = await readFile(file, "utf8");
  return text.split("\n").filter((l) => l !== "");
}

async function exists(p: string): Promise<boolean> {
  try { await stat(p); return true; } catch { return false; }
}

// ── pkt 1, R1, bufor startowy ───────────────────────────────────────────────────────────────

test("routines.enabled:false → zero zapisów i brak pliku (także przed load(), nic w buforze)", async (t) => {
  const dir = await tmp(t);
  const { h, file } = make(dir, { enabled: () => false });
  const before = await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia"));
  assert.deepEqual(before, { ok: false, cls: "off" }, "przed load() odrzucone od razu, bez bufora");
  await h.load();
  const after = await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { src: "task", sid: S1 }));
  assert.deepEqual(after, { ok: false, cls: "off" });
  await h.compact();
  await h.flush();
  assert.equal(await exists(file), false, "brak history.jsonl");
  assert.equal(h.stats().entries, 0);
  assert.equal(h.stats().skipped.off, 2);
  // wyjątek gettera = wyłączone
  const { h: h2, file: f2 } = make(await tmp(t), { enabled: () => { throw new Error("x"); } });
  await h2.load();
  assert.deepEqual(await h2.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia")), { ok: false, cls: "off" });
  assert.equal(await exists(f2), false);
});

test("R1: pierwsze kwalifikujące się polecenie sesji zapisane, kolejne nie; także po restarcie (mapa sid z load)", async (t) => {
  const dir = await tmp(t);
  const a = make(dir);
  await a.h.load();
  assert.equal((await a.h.record(rec("ok", { sid: S1 }))).ok, false, "trywialne nie zajmuje sesji");
  const first = await a.h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { sid: S1 }));
  assert.equal(first.ok, true);
  assert.deepEqual(await a.h.record(rec("A teraz popraw testy jednostkowe modułu", { sid: S1 })), { ok: false, cls: "not-first" });
  assert.equal((await a.h.record(rec("Napisz podsumowanie tygodnia dla zespołu", { sid: S2 }))).ok, true);
  // bez sid reguła R1 nie działa (każde polecenie liczone osobno)
  assert.equal((await a.h.record(rec("Sprawdź pocztę i wypisz pilne sprawy", { sid: null }))).ok, true);
  assert.equal((await a.h.record(rec("Sprawdź pocztę i wypisz pilne sprawy", { sid: null }))).ok, true);
  assert.equal(a.h.hasSid(S1), true);
  assert.equal(a.h.hasSid(S3), false);
  await a.h.close();

  const b = make(dir);
  await b.h.load();
  assert.equal(b.h.hasSid(S1), true, "mapa sid odbudowana z pliku");
  assert.deepEqual(await b.h.record(rec("Jeszcze jedno polecenie w starej sesji", { sid: S1 })), { ok: false, cls: "not-first" });
  const r3 = await b.h.record(rec("Zaktualizuj dokumentację projektu w README", { sid: S3 }));
  assert.equal(r3.ok, true);
  assert.equal(r3.ok && r3.entry.n, 5, "n rośnie dalej po restarcie");
  assert.deepEqual((await fileLines(b.file)).map((l) => JSON.parse(l).n), [1, 2, 3, 4, 5]);
});

test("bufor startowy: polecenia przed końcem load() czekają, potem idą w kolejności i podlegają R1", async (t) => {
  const dir = await tmp(t);
  await writeFile(join(dir, "history.jsonl"), entryLine({ n: 1, sid: S1 }) + "\n");
  const { h, file } = make(dir);
  const settled: string[] = [];
  const p1 = h.record(rec("Drugie polecenie sesji sprzed restartu demona", { sid: S1 })).then((o) => { settled.push("p1"); return o; });
  const p2 = h.record(rec("Pierwsze polecenie nowej sesji w buforze", { sid: S2 })).then((o) => { settled.push("p2"); return o; });
  const p3 = h.record(rec("Drugie polecenie nowej sesji w buforze", { sid: S2 })).then((o) => { settled.push("p3"); return o; });
  await tick();
  await tick();
  assert.deepEqual(settled, [], "nic nie rozstrzygnięte przed load()");
  assert.equal((await fileLines(file)).length, 1, "plik nietknięty przed load()");
  await h.load();
  const [o1, o2, o3] = await Promise.all([p1, p2, p3]);
  assert.deepEqual(o1, { ok: false, cls: "not-first" }, "mapa sid z pliku działa na poleceniach z bufora");
  assert.equal(o2.ok && o2.entry.n, 2);
  assert.deepEqual(o3, { ok: false, cls: "not-first" });
  assert.deepEqual(settled, ["p1", "p2", "p3"], "kolejność przyjęcia");
  // load() wielokrotnie = to samo
  assert.equal(h.load(), h.load());
});

test("bufor startowy ≤200 (nadmiar → flood); close() przed load() odrzuca bufor jako off", async (t) => {
  const dir = await tmp(t);
  const { h, file } = make(dir);
  const ps: Promise<unknown>[] = [];
  for (let i = 0; i < HISTORY_PENDING_MAX; i++) ps.push(h.record(rec(`Polecenie numer ${i} czekające w buforze`)));
  assert.deepEqual(await h.record(rec("Jedno polecenie za dużo w buforze startowym")), { ok: false, cls: "flood" });
  await h.close();
  const out = await Promise.all(ps);
  assert.ok(out.every((o) => JSON.stringify(o) === JSON.stringify({ ok: false, cls: "off" })));
  assert.equal(await exists(file), false);
  assert.deepEqual(await h.record(rec("Po zamknięciu historii nic nie wchodzi")), { ok: false, cls: "off" });
});

// ── pkt 4–10 ────────────────────────────────────────────────────────────────────────────────

test("filtry §3.2 pkt 4–10: każda klasa; komenda skilla zapisana z cmd:true", async (t) => {
  const dir = await tmp(t);
  const { h } = make(dir, { isExcluded: (p) => p === PROJ_B });
  await h.load();
  const cases: Array<[RecordInput, string]> = [
    [rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { cwd: "" }), "neutral"],
    [rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { cwd: "w/a" }), "neutral"],
    [rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { cwd: "/inne/miejsce" }), "neutral"],
    [rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { cwd: "/w" }), "not-a-project"],
    [rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { cwd: "/w/b/src" }), "excluded"],
    [rec("ok"), "trivial"],
    [rec("Kontynuuj!!!!!!!!!!"), "trivial"],
    [rec("krótkie..."), "trivial"],
    [rec("\u0001".repeat(20)), "trivial"],
    [rec("!ls -la /tmp/katalog-testowy"), "shell"],
    [rec("/compact zostaw tylko najważniejsze ustalenia"), "builtin"],
    [rec("/MODEL opus do końca tej sesji proszę"), "builtin"],
    [rec("użyj klucza sk-" + "ant-api03-Xy7Qw2Er5Ty8Ui1Op4As6Df9Gh3Jk0Lz do testu"), "secret"],
    [rec("hasło: Tajne123! do panelu administracyjnego"), "secret"],
    [rec("pokaż zmiany z 3f2a9c1b7d4e6f8a0b1c2d3e4f5a6b7c8d9e0f1a w repo"), "secret"],
  ];
  for (const [input, cls] of cases) {
    assert.deepEqual(await h.record(input), { ok: false, cls }, `${cls}: ${JSON.stringify(input.text).slice(0, 40)} @ ${input.cwd}`);
  }
  const skill = await h.record(rec("/daily-review wszystko, co wisi od tygodnia"));
  assert.equal(skill.ok && skill.entry.cmd, true);
  const plain = await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia", { cwd: "/w/a/docs/notes" }));
  assert.equal(plain.ok && plain.entry.cmd, false);
  assert.equal(plain.ok && plain.entry.root, "/w/a", "zapisany korzeń projektu, nie surowy cwd");
  assert.deepEqual(h.stats().skipped, { neutral: 3, "not-a-project": 1, excluded: 1, trivial: 4, shell: 1, builtin: 2, secret: 3 });
  assert.equal(h.stats().entries, 2);
});

test("kolejność filtrów: pierwszy pasujący wygrywa (neutral → projekt → not-first → trivial → komenda → sekret)", async (t) => {
  const dir = await tmp(t);
  const { h } = make(dir, { isExcluded: (p) => p === PROJ_B });
  await h.load();
  assert.equal((await h.record(rec("Pierwsze prawdziwe polecenie tej sesji", { sid: S1 }))).ok, true);
  assert.deepEqual(await h.record(rec("ok", { cwd: "względny" })), { ok: false, cls: "neutral" });
  assert.deepEqual(await h.record(rec("ok", { cwd: "/w" })), { ok: false, cls: "not-a-project" });
  assert.deepEqual(await h.record(rec("sk-" + "ant-api03-Xy7Qw2Er5Ty8Ui1Op4As6", { cwd: "/w/b" })), { ok: false, cls: "excluded" });
  assert.deepEqual(await h.record(rec("ok", { sid: S1 })), { ok: false, cls: "not-first" });
  assert.deepEqual(await h.record(rec("/login sk-" + "ant-api03-Xy7Qw2Er5Ty8Ui1Op4As6")), { ok: false, cls: "builtin" });
  assert.deepEqual(await h.record(rec("/standup")), { ok: false, cls: "trivial" }, "krótka komenda skilla odpada jako trywialna (spec pkt 7 przed 8)");
});

test("neutral (pkt 4): katalog sędziego/Glauki/detektora — równy, podkatalog, przez dowiązanie i jako korzeń", async (t) => {
  const dir = await tmp(t);
  const judge = join(dir, "judge-cwd");
  const commander = join(dir, "commander");
  await mkdir(join(judge, "sub"), { recursive: true });
  await mkdir(commander, { recursive: true });
  await symlink(judge, join(dir, "judge-link"));
  const realJudge = await realpath(judge);
  const resolveReal = async (cwd: string): Promise<ProjectResolution> => {
    if (cwd.startsWith("/w/")) return fakeResolve(cwd);
    const real = await realpath(cwd);
    return { ok: true, real, root: real, projectId: PROJ_A };
  };
  const { h } = make(dir, { resolveProject: resolveReal, neutralDirs: () => [join(dir, "judge-link"), commander, null, "względny", undefined] });
  await h.load();
  for (const cwd of [judge, join(judge, "sub"), join(dir, "judge-link", "sub"), commander]) {
    assert.deepEqual(await h.record(rec("Przejrzyj zgłoszenia i wypisz zaległe sprawy", { cwd })), { ok: false, cls: "neutral" }, cwd);
  }
  // korzeń projektu w katalogu sędziego (np. korzeń git) też jest neutralny
  const { h: h2 } = make(await tmp(t), {
    resolveProject: async (cwd) => ({ ok: true, real: cwd, root: realJudge, projectId: PROJ_A }),
    neutralDirs: () => [judge],
  });
  await h2.load();
  assert.deepEqual(await h2.record(rec("Przejrzyj zgłoszenia i wypisz zaległe sprawy", { cwd: "/w/a/x" })), { ok: false, cls: "neutral" });
  // zwykły projekt obok przechodzi
  assert.equal((await h.record(rec("Przejrzyj zgłoszenia i wypisz zaległe sprawy", { cwd: "/w/a" }))).ok, true);
});

test("flood (pkt 10): >200 zapisów na dobę lokalną; następna doba znów przyjmuje; import liczy doby swoich wiadomości", async (t) => {
  const dir = await tmp(t);
  const { h, clock } = make(dir);
  await h.load();
  for (let i = 0; i < HISTORY_DAILY_MAX; i++) {
    const o = await h.record(rec(`Polecenie numer ${i} z dzisiejszego dnia pracy`));
    assert.equal(o.ok, true, `#${i}`);
  }
  assert.deepEqual(await h.record(rec("Polecenie ponad limit dobowy dzisiaj")), { ok: false, cls: "flood" });
  const imported = await h.record(rec("Polecenie z transkryptu sprzed pięciu dni", { src: "import", at: T0 - 5 * DAY, sid: S1 }));
  assert.equal(imported.ok && imported.entry.at, T0 - 5 * DAY, "import zachowuje czas wiadomości");
  clock.now = T0 + DAY;
  assert.equal((await h.record(rec("Polecenie z kolejnego dnia pracy"))).ok, true);
  // limit przeżywa restart (liczniki dobowe z load)
  await h.close();
  const b = make(dir, {}, { now: T0 + 2 * 3_600_000 });
  await b.h.load();
  assert.deepEqual(await b.h.record(rec("Polecenie po restarcie tego samego dnia")), { ok: false, cls: "flood" });
});

test("wpis: schemat §3.3 (kolejność pól), fp = fingerprint(text, projectId), tekst ≤1000 z „…”, sterujące → spacja, \\n zostaje", async (t) => {
  const dir = await tmp(t);
  const { h, file } = make(dir);
  await h.load();
  const long = "Zrób\u0007przegląd zgłoszeń\nw Acme " + "i wypisz zgłoszenia bez odpowiedzi ".repeat(60);
  const o = await h.record({ src: "task", sid: S1, cwd: "/w/a/sub", text: long });
  assert.ok(o.ok);
  const e = o.entry;
  assert.equal(Array.from(e.text).length, 1000);
  assert.ok(e.text.endsWith("…"));
  assert.ok(e.text.startsWith("Zrób przegląd zgłoszeń\nw Acme"));
  assert.equal(e.fp, fingerprint(e.text, PROJ_A));
  assert.deepEqual(Object.keys(e), ["v", "n", "at", "src", "sid", "root", "projectId", "text", "fp", "cmd"]);
  assert.deepEqual({ v: e.v, n: e.n, at: e.at, src: e.src, sid: e.sid, root: e.root, projectId: e.projectId, cmd: e.cmd },
    { v: 1, n: 1, at: T0, src: "task", sid: S1, root: "/w/a", projectId: PROJ_A, cmd: false });
  const lines = await fileLines(file);
  assert.equal(lines.length, 1);
  assert.equal(lines[0], JSON.stringify(e), "wiersz w pliku = wpis");
  assert.ok(!lines[0].includes("/w/a/sub"), "surowy cwd nie jest zapisywany");
  assert.deepEqual(parseHistoryEntry(JSON.parse(lines[0])), e);
  assert.ok(Object.isFrozen(e));
  // zły sid → null (bez R1), zły `at` → now()
  const o2 = await h.record({ src: "hook", sid: "zły sid ze spacją", cwd: "/w/a", text: "Inne polecenie z dziwnym identyfikatorem sesji", at: Number.NaN });
  assert.ok(o2.ok && o2.entry.sid === null && o2.entry.at === T0);
});

test("0600: plik tworzony 0600, poprawiany przy pierwszym zapisie procesu, po kompakcji też 0600", async (t) => {
  const dir = await tmp(t);
  const { h, file, clock } = make(dir);
  await h.load();
  await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia"));
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  await h.close();
  await chmod(file, 0o644);
  const b = make(dir, {}, clock);
  await b.h.load();
  await b.h.record(rec("Kolejne polecenie po zmianie uprawnień pliku"));
  assert.equal((await stat(file)).mode & 0o777, 0o600, "chmod przy pierwszym zapisie");
  await chmod(file, 0o644);
  b.clock.now = T0 + 46 * DAY;
  const c = await b.h.compact();
  assert.equal(c.written, true);
  assert.equal((await stat(file)).mode & 0o777, 0o600, "plik po rename 0600");
});

test("dowiązanie w miejscu history.jsonl nie jest śledzone (O_NOFOLLOW): load i zapis odmawiają, cel nietknięty", async (t) => {
  const dir = await tmp(t);
  const target = join(dir, "cudzy.txt");
  await writeFile(target, "nie ruszać\n");
  await symlink(target, join(dir, "history.jsonl"));
  const { h, logs } = make(dir);
  await h.load();
  assert.deepEqual(await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia")), { ok: false, cls: "write-failed" });
  assert.equal((await h.compact()).reason, "load-failed", "plik, którego nie dało się przeczytać, nie jest przepisywany");
  assert.equal(await readFile(target, "utf8"), "nie ruszać\n");
  assert.equal(h.stats().writeErrors, 1);
  assert.ok(logs.some(([e]) => e === "routines.history-load-failed"));
});

// ── Kompakcja ───────────────────────────────────────────────────────────────────────────────

test("kompakcja (45 dni, wykluczone, uszkodzone): wiersze v:2 i v:3 przeżywają bajt w bajt", async (t) => {
  const dir = await tmp(t);
  const v2 = '{"v":2,  "n":7,"nowe":"zażółć gęślą jaźń","x":[1, 2 ,3]}';
  const v3 = '{"v":3,"n":2,"inny":"format"}';
  const recent = entryLine({ n: 3, at: T0 - DAY, sid: S1 });
  const content = [
    v2,
    entryLine({ n: 1, at: T0 - HISTORY_RETENTION_MS - 1 }),
    entryLine({ n: 2, at: T0 - DAY, projectId: PROJ_B, root: "/w/b" }),
    "to nie jest JSON",
    '{"v":1,"n":"x"}',
    '{"bez":"wersji"}',
    recent,
    v3,
  ].join("\n") + "\n";
  await writeFile(join(dir, "history.jsonl"), content);
  const { h, file } = make(dir, { isExcluded: (p) => p === PROJ_B });
  await h.load();
  const s = h.stats();
  assert.deepEqual([s.entries, s.unknownLines, s.corruptLines, s.truncated], [3, 2, 3, false]);
  const c = await h.compact();
  assert.deepEqual(c, { written: true, removed: 2, removedUnknown: 0 });
  const want = Buffer.from([v2, recent, v3].join("\n") + "\n", "utf8");
  assert.ok((await readFile(file)).equals(want), "plik = v2 + świeży wpis + v3, bajt w bajt");
  assert.deepEqual(h.entries().map((e) => e.n), [3]);
  // n dalej rośnie ponad n z wierszy nowszej wersji
  const o = await h.record(rec("Nowe polecenie po kompakcji pliku historii"));
  assert.equal(o.ok && o.entry.n, 8);
  // druga kompakcja bez zmian nie przepisuje pliku
  assert.equal((await h.compact()).reason, "unchanged");
  const back = make(dir);
  await back.h.load();
  assert.equal(back.h.stats().unknownLines, 2, "po restarcie wiersze nowszej wersji nadal są");
});

test("kompakcja: limit 3000 znanych wpisów (odpadają najstarsze po at, nie po n); wiersz v:2 poza limitem", async (t) => {
  const dir = await tmp(t);
  const total = HISTORY_MAX_ENTRIES + 5;
  const lines = ['{"v":2,"n":0,"przyszly":true}'];
  for (let n = 1; n <= total; n++) {
    const at = n > HISTORY_MAX_ENTRIES ? T0 - 30 * DAY - n : T0 - (total - n) * 60_000;
    lines.push(entryLine({ n, at }));
  }
  await writeFile(join(dir, "history.jsonl"), lines.join("\n") + "\n");
  const { h, file } = make(dir);
  await h.load();
  const c = await h.compact();
  assert.deepEqual(c, { written: true, removed: 5, removedUnknown: 0 });
  const ns = h.entries().map((e) => e.n);
  assert.equal(ns.length, HISTORY_MAX_ENTRIES);
  assert.ok(ns.includes(1) && ns.includes(5), "niskie n, ale świeże `at` zostają");
  for (let n = HISTORY_MAX_ENTRIES + 1; n <= total; n++) assert.ok(!ns.includes(n), `n=${n} (najstarsze at) usunięte`);
  const after = await fileLines(file);
  assert.equal(after[0], '{"v":2,"n":0,"przyszly":true}');
  assert.equal(after.length, HISTORY_MAX_ENTRIES + 1);
});

test("kompakcja: limit 3 MB liczy też wiersze nowszej wersji (odpadają najstarsze w kolejności pliku)", async (t) => {
  const dir = await tmp(t);
  const unknown: string[] = [];
  for (let i = 0; i < 2900; i++) {
    const base = `{"v":2,"n":${i},"pad":""}`;
    unknown.push(`{"v":2,"n":${i},"pad":"${"y".repeat(1023 - Buffer.byteLength(base))}"}`);
  }
  await writeFile(join(dir, "history.jsonl"), unknown.join("\n") + "\n");
  const { h, file } = make(dir);
  await h.load();
  assert.equal(h.stats().unknownLines, 2900);
  const words = "zrób przegląd zgłoszeń klientów i wypisz najważniejsze sprawy na dziś ";
  for (let i = 0; i < HISTORY_DAILY_MAX; i++) {
    const o = await h.record(rec(`${i} ${words.repeat(14)}`));
    assert.equal(o.ok, true, `#${i}`);
  }
  assert.ok((await stat(file)).size > HISTORY_MAX_BYTES, "przed kompakcją ponad limit");
  const c = await h.compact();
  assert.equal(c.written, true);
  assert.equal(c.removed, 0, "żaden znany (świeży) wpis nie odpadł");
  assert.ok(c.removedUnknown > 0);
  const size = (await stat(file)).size;
  assert.ok(size <= HISTORY_MAX_BYTES, `rozmiar ${size}`);
  const lines = await fileLines(file);
  const keptUnknown = lines.filter((l) => l.startsWith('{"v":2'));
  assert.equal(keptUnknown.length, 2900 - c.removedUnknown);
  assert.deepEqual(keptUnknown, unknown.slice(c.removedUnknown), "pozostałe wiersze v:2 bajt w bajt, najstarsze odpadły");
  assert.equal(lines.length - keptUnknown.length, HISTORY_DAILY_MAX);
});

test("store-newer: kompakcja nie pisze (plik nietknięty), record → store-newer, purgeProject tylko w pamięci", async (t) => {
  const dir = await tmp(t);
  const content = [entryLine({ n: 1, at: T0 - 60 * DAY }), entryLine({ n: 2, at: T0 - DAY, projectId: PROJ_B, root: "/w/b" }), "śmieci"].join("\n") + "\n";
  const file = join(dir, "history.jsonl");
  await writeFile(file, content);
  const before = await stat(file);
  let readOnly = true;
  const { h } = make(dir, { readOnly: () => readOnly });
  await h.load();
  assert.deepEqual(await h.compact(), { written: false, removed: 0, removedUnknown: 0, reason: "store-newer" });
  assert.equal(await h.compactIfDue().then((r) => r?.reason), "store-newer");
  assert.deepEqual(await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia")), { ok: false, cls: "store-newer" });
  assert.equal(await h.purgeProject(PROJ_B), 1);
  assert.equal(await readFile(file, "utf8"), content, "zero zapisów w trybie store-newer");
  assert.equal((await stat(file)).mtimeMs, before.mtimeMs);
  // wyjątek gettera = tylko odczyt
  const { h: h2 } = make(dir, { readOnly: () => { throw new Error("x"); } });
  await h2.load();
  assert.equal((await h2.compact()).reason, "store-newer");
  assert.equal(await readFile(file, "utf8"), content);
  // po wyjściu z trybu kompakcja dokańcza (stary wpis i uszkodzona linia znikają)
  readOnly = false;
  const c = await h.compactIfDue();
  assert.equal(c?.written, true);
  assert.equal((await fileLines(file)).length, 0);
});

test("compactIfDue: przy starcie zawsze, potem co ≥24 h; czysty plik bez zmian nie jest przepisywany", async (t) => {
  const dir = await tmp(t);
  const file = join(dir, "history.jsonl");
  await writeFile(file, entryLine({ n: 1, at: T0 - DAY }) + "\n");
  const { h, clock } = make(dir);
  await h.load();
  assert.deepEqual(await h.compactIfDue(), { written: false, removed: 0, removedUnknown: 0, reason: "unchanged" });
  clock.now = T0 + 23 * 3_600_000;
  assert.equal(await h.compactIfDue(), null, "przed upływem 24 h nic");
  clock.now = T0 + 45 * DAY;
  const c = await h.compactIfDue();
  assert.deepEqual(c, { written: true, removed: 1, removedUnknown: 0 }, "po 24 h kompakcja usuwa przeterminowany wpis");
  assert.equal(await readFile(file, "utf8"), "");
  assert.equal(h.stats().lastCompactAt, T0 + 45 * DAY);
});

// ── Odczyt ──────────────────────────────────────────────────────────────────────────────────

test("plik >3 MB czytany od ogona: pierwsza ucięta linia odrzucona, linia od granicy zachowana; kompakcja schodzi do ≤3 MB", async (t) => {
  const LINE = 1024; // 3 MiB = 3072 wiersze po 1024 B (z \n)
  const total = 3100;
  const build = (lastExtra: number) => {
    const out: string[] = [];
    for (let n = 1; n <= total; n++) out.push(paddedLine(n, LINE - 1 + (n === total ? lastExtra : 0)));
    return out.join("\n") + "\n";
  };
  // a) ogon zaczyna się dokładnie na granicy wiersza
  const dirA = await tmp(t);
  await writeFile(join(dirA, "history.jsonl"), build(0));
  const a = make(dirA);
  await a.h.load();
  const sa = a.h.stats();
  assert.equal(sa.truncated, true);
  assert.equal(sa.entries, HISTORY_MAX_BYTES / LINE);
  assert.equal(sa.corruptLines, 0);
  assert.equal(a.h.entries()[0].n, total - HISTORY_MAX_BYTES / LINE + 1);
  assert.equal(sa.lastN, total);
  const c = await a.h.compact();
  assert.equal(c.written, true, "ucięty plik jest przepisywany przy kompakcji");
  assert.equal(a.h.stats().entries, HISTORY_MAX_ENTRIES, "potem działa też limit 3000 (te same `at` → odpadają niższe n)");
  assert.equal(a.h.entries()[0].n, total - HISTORY_MAX_ENTRIES + 1);
  assert.equal((await stat(a.file)).size, HISTORY_MAX_ENTRIES * LINE);
  // b) ogon zaczyna się 1 bajt w głąb wiersza → ten wiersz odpada (nie liczy się jako uszkodzony)
  const dirB = await tmp(t);
  await writeFile(join(dirB, "history.jsonl"), build(1));
  const b = make(dirB);
  await b.h.load();
  assert.equal(b.h.stats().entries, HISTORY_MAX_BYTES / LINE - 1);
  assert.equal(b.h.stats().corruptLines, 0);
  assert.equal(b.h.entries()[0].n, total - HISTORY_MAX_BYTES / LINE + 2);
});

test("uszkodzone linie pominięte; ucięty ostatni zapis nie skleja się z następnym wpisem", async (t) => {
  const dir = await tmp(t);
  const file = join(dir, "history.jsonl");
  const partial = entryLine({ n: 5, sid: S2 }).slice(0, 40);
  await writeFile(file, entryLine({ n: 1, sid: S1 }) + "\nśmieci\n\n" + partial);
  const { h, clock } = make(dir);
  await h.load();
  assert.deepEqual([h.stats().entries, h.stats().corruptLines], [1, 2]);
  const o = await h.record(rec("Pierwsze polecenie po awarii zapisu", { sid: S3 }));
  assert.ok(o.ok && o.entry.n === 2);
  await h.close();
  const b = make(dir, {}, clock);
  await b.h.load();
  assert.deepEqual(b.h.entries().map((e) => e.n), [1, 2], "nowy wpis czytelny (osobna linia)");
  assert.equal(b.h.stats().corruptLines, 2);
});

// ── forget, purgeProject, kolejka ───────────────────────────────────────────────────────────

test("forget: kasuje plik, pamięć, mapę sid i bufor; n rośnie dalej; minNextN po restarcie", async (t) => {
  const dir = await tmp(t);
  const { h, file, clock } = make(dir);
  const buffered = h.record(rec("Polecenie w buforze przed load i forget", { sid: S3 }));
  await h.forget();
  assert.deepEqual(await buffered, { ok: false, cls: "off" }, "bufor startowy wyczyszczony");
  await h.load();
  assert.equal((await h.record(rec("Pierwsze polecenie sesji numer jeden", { sid: S1 }))).ok, true);
  assert.equal((await h.record(rec("Pierwsze polecenie sesji numer dwa", { sid: S2 }))).ok, true);
  await h.forget();
  assert.equal(await exists(file), false);
  assert.deepEqual([h.stats().entries, h.hasSid(S1), h.window(0).length], [0, false, 0]);
  const again = await h.record(rec("Znowu pierwsze polecenie sesji numer jeden", { sid: S1 }));
  assert.equal(again.ok && again.entry.n, 3, "n nie wraca do 1 (dowody w magazynie)");
  await h.close();
  const b = make(dir, { minNextN: () => 10 }, clock);
  await b.h.load();
  const o = await b.h.record(rec("Polecenie po restarcie z dolną granicą n", { sid: S2 }));
  assert.equal(o.ok && o.entry.n, 10);
  // forget na pustym katalogu (ENOENT) nie jest błędem
  await b.h.forget();
  await b.h.forget();
});

test("forget i discardPending unieważniają polecenia w kolejce (tekst nie trafia do pliku po zapomnieniu)", async (t) => {
  const dir = await tmp(t);
  const gate = deferred<ProjectResolution>();
  let slow = true;
  const { h, file } = make(dir, { resolveProject: (cwd) => (slow ? gate.promise : fakeResolve(cwd)) });
  await h.load();
  const p = h.record(rec("Polecenie czekające na rozstrzygnięcie projektu"));
  const f = h.forget();
  gate.resolve({ ok: true, real: "/w/a", root: "/w/a", projectId: PROJ_A });
  assert.deepEqual(await p, { ok: false, cls: "off" });
  await f;
  assert.equal(await exists(file), false);
  const gate2 = deferred<ProjectResolution>();
  const { h: h2, file: f2 } = make(await tmp(t), { resolveProject: () => gate2.promise });
  const early = h2.record(rec("Polecenie w buforze startowym do odrzucenia"));
  h2.discardPending();
  assert.deepEqual(await early, { ok: false, cls: "off" });
  await h2.load();
  const queued = h2.record(rec("Polecenie w kolejce do odrzucenia po wyłączeniu"));
  await tick();
  h2.discardPending();
  gate2.resolve({ ok: true, real: "/w/a", root: "/w/a", projectId: PROJ_A });
  assert.deepEqual(await queued, { ok: false, cls: "off" });
  assert.equal(await exists(f2), false);
  slow = false;
  assert.equal((await h.record(rec("Zwykłe polecenie po zapomnieniu historii"))).ok, true);
});

test("purgeProject: usuwa wpisy projektu z pamięci i pliku (bajty pozostałych wierszy bez zmian)", async (t) => {
  const dir = await tmp(t);
  const { h, file } = make(dir);
  await h.load();
  await h.record(rec("Polecenie w projekcie A numer jeden", { cwd: "/w/a" }));
  await h.record(rec("Polecenie w projekcie B do wykluczenia", { cwd: "/w/b", sid: S2 }));
  await h.record(rec("Polecenie w projekcie A numer dwa", { cwd: "/w/a" }));
  const keep = (await fileLines(file)).filter((l) => l.includes(PROJ_A));
  assert.equal(await h.purgeProject(PROJ_B), 1);
  assert.equal(await h.purgeProject(PROJ_B), 0);
  assert.deepEqual(await fileLines(file), keep);
  assert.deepEqual(h.entries().map((e) => e.projectId), [PROJ_A, PROJ_A]);
  assert.equal(h.hasSid(S2), false);
});

test("rozstrzyganie projektu: wyjątek, odrzucenie i przekroczony czas → neutral; zły wynik → not-a-project", async (t) => {
  const dir = await tmp(t);
  const variants: Array<[RoutineHistoryOptions["resolveProject"], string]> = [
    [() => { throw new Error("sync"); }, "neutral"],
    [() => Promise.reject(new Error("async")), "neutral"],
    [() => new Promise<ProjectResolution>(() => undefined), "neutral"],
    [async () => ({ ok: true, real: "/w/a", root: "/w/a", projectId: "zly-id" }), "not-a-project"],
    [async () => ({ ok: true, real: "/w/a", root: "wzgledny", projectId: PROJ_A }), "not-a-project"],
    [async () => (null as unknown as ProjectResolution), "neutral"],
  ];
  for (const [resolveProject, cls] of variants) {
    const { h } = make(dir, { resolveProject, resolveTimeoutMs: 20 });
    await h.load();
    assert.deepEqual(await h.record(rec("Zrób przegląd zgłoszeń w Acme i wypisz zgłoszenia")), { ok: false, cls });
    await h.close();
  }
  assert.equal(await exists(join(dir, "history.jsonl")), false);
});

test("kolejka: dwa równoczesne polecenia tej samej sesji → zapisane tylko pierwsze; close() czeka na zapis", async (t) => {
  const dir = await tmp(t);
  const slowResolve = (cwd: string) => new Promise<ProjectResolution>((r) => setTimeout(() => r(fakeResolve(cwd)), 5));
  const { h, file } = make(dir, { resolveProject: slowResolve });
  await h.load();
  const [a, b] = await Promise.all([
    h.record(rec("Pierwsze z dwóch równoczesnych poleceń sesji", { sid: S1 })),
    h.record(rec("Drugie z dwóch równoczesnych poleceń sesji", { sid: S1 })),
  ]);
  assert.equal(a.ok, true);
  assert.deepEqual(b, { ok: false, cls: "not-first" });
  const last = h.record(rec("Polecenie tuż przed zamknięciem historii", { sid: S2 }));
  await h.close();
  assert.equal((await last).ok, true);
  assert.equal((await fileLines(file)).length, 2, "close() czeka na kolejkę");
});

test("window(sinceMs) i entries(): wpisy z pamięci w kolejności n, bez dysku", async (t) => {
  const dir = await tmp(t);
  const { h, file } = make(dir);
  await h.load();
  await h.record(rec("Polecenie sprzed trzydziestu jeden dni z importu", { src: "import", at: T0 - 31 * DAY, sid: S1 }));
  await h.record(rec("Polecenie sprzed dwóch dni z importu", { src: "import", at: T0 - 2 * DAY, sid: S2 }));
  await h.record(rec("Dzisiejsze polecenie z tablicy", { src: "task", sid: S3 }));
  await rm(file);
  assert.deepEqual(h.window(T0 - 30 * DAY).map((e) => e.n), [2, 3]);
  assert.deepEqual(h.entries().map((e) => e.src), ["import", "import", "task"]);
});

// ── Poufność, K0-25b, zapadka *Sync ─────────────────────────────────────────────────────────

test("K0-25b: znane fałszywe negatywy looksSecret — token z samych małych liter i cyfr ≥40 znaków przechodzi do historii", async (t) => {
  // Heurystyka WP1-E1 (K0-25b zastępuje literalną regułę spec §3.2 pkt 9): ciąg ≥40 znaków alfabetu
  // base64 jest sekretem tylko z cyfrą, małą literą i ≥25 % wielkich liter. Poniższe NIE są
  // rozpoznawane — test dokumentuje koszt, nie jest życzeniem. Zmiana heurystyki = zmiana K0.
  const lowerDigits = "k7f3q9x2m4p8w1z6c5v0b3n7h2j9g4d8s1a6l5e0"; // 40 znaków [a-z0-9] (base36), poza hex
  const lowerDigitsLong = "q".repeat(8) + "0123456789abcdefghijklmnopqrstuvwxyz0123456789"; // 54 znaki
  const upperDigits = "K7F3Q9X2M4P8W1Z6C5V0B3N7H2J9G4D8S1A6L5E0"; // 40 znaków [A-Z0-9]
  const gluedPrefix = "my_sk-Ab12Cd34Ef56Gh78Ij90Kl12"; // `sk-` bez granicy słowa, krótszy niż 40
  for (const tok of [lowerDigits, lowerDigitsLong, upperDigits, gluedPrefix]) {
    assert.equal(looksSecret(`wklej klucz ${tok} do konfiguracji serwera`), false, `fałszywy negatyw: ${tok}`);
  }
  // kontrola: ten sam rozmiar z ≥25 % wielkich liter, hex ≥40 i prefiksy z granicą słowa są łapane
  assert.equal(looksSecret("wklej klucz k7F3q9X2m4P8w1Z6c5V0b3N7h2J9g4D8s1A6l5E0 do konfiguracji"), true);
  assert.equal(looksSecret(`wklej klucz ${"a1".repeat(20)} do konfiguracji`), true, "hex ≥40");
  assert.equal(looksSecret("wklej klucz sk-Ab12Cd34Ef56Gh78Ij90Kl12 do konfiguracji"), true);
  // skutek w historii: polecenie z takim tokenem jest zapisywane w history.jsonl
  const dir = await tmp(t);
  const { h, file } = make(dir);
  await h.load();
  const o = await h.record(rec(`wklej klucz ${lowerDigits} do konfiguracji serwera`));
  assert.ok(o.ok, "fałszywy negatyw trafia do historii (koszt przyjęty w K0-25b)");
  assert.ok((await readFile(file, "utf8")).includes(lowerDigits));
  assert.deepEqual(await h.record(rec("wklej klucz k7F3q9X2m4P8w1Z6c5V0b3N7h2J9g4D8s1A6l5E0 do konfiguracji")), { ok: false, cls: "secret" });
});

test("logi: tylko klasy i liczby — bez tekstu poleceń, sid, cwd, korzeni i ścieżek plików", async (t) => {
  const dir = await tmp(t);
  const secretText = "Tajny projekt Feniks: zrób przegląd umów z klientem Kowalski";
  await writeFile(join(dir, "history.jsonl"), entryLine({ n: 1, at: T0 - 50 * DAY, sid: S1, text: secretText }) + "\nśmieci\n");
  const { h, logs } = make(dir);
  await h.load();
  await h.record(rec(secretText, { sid: S2, cwd: "/w/a/feniks" }));
  await h.compact();
  await h.purgeProject(PROJ_A);
  await h.forget();
  assert.ok(logs.length >= 3);
  const dump = JSON.stringify(logs);
  for (const bad of ["Feniks", "Kowalski", S1, S2, "/w/a", dir, "history.jsonl"]) assert.ok(!dump.includes(bad), `log zawiera ${bad}`);
  for (const [, fields] of logs) {
    for (const v of Object.values(fields ?? {})) assert.ok(typeof v === "number" || typeof v === "boolean" || (typeof v === "string" && /^[A-Za-z0-9_]{1,40}$/.test(v)), `pole ${String(v)}`);
  }
});

test("zapadka: routine-history.ts bez wywołań *Sync i bez procesów potomnych (spec §3.4)", async (t) => {
  const roots = [process.env.MC_DAEMON_ROOT, process.cwd(), join(process.cwd(), "packages/daemon")].filter((r): r is string => !!r);
  let source: string | null = null;
  for (const r of roots) {
    try { source = await readFile(join(r, "src/core/routine-history.ts"), "utf8"); break; } catch { /* następny */ }
  }
  if (source === null) return t.skip("nie znaleziono źródła (test spoza pakietu)");
  assert.equal(/\b[A-Za-z]+Sync\s*\(/.test(source), false, "brak readFileSync/writeFileSync/…");
  assert.equal(/child_process|execFile|spawn\(/.test(source), false);
});
