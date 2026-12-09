#!/usr/bin/env node
// Ewaluacja detektora rutyn (spec D2 v2 §10.3, §4.7; pakiet WP1-E9 = R-c4; K0-26, K0-26d; WP-SONDY S4).
//
// Fixture `testing/routines-fixture.json` (syntetyczna historia PL z 30 dni: 3 zasiane rutyny, 60 poleceń szumu,
// 2 automaty z `entrypoint ≠ cli`, 2 wznowienia `source: resume`, grupa `filtered` z oczekiwanymi klasami) przechodzi
// przez PRAWDZIWY łańcuch demona: surowe ciała hooków → `HookIntake.observe` (SessionStart z shima, UserPromptSubmit)
// → `RoutineGate` (bramka sesji R22, projekt R23) → `RoutineHistory` (filtry §3.2, prawdziwy `history.jsonl`) →
// `buildInput` (payload ≤24 000 znaków) → `RoutineDetector.detect("manual")` → `verifyProposals` → `RoutineStore`.
// Kod demona jest bundlowany w locie esbuildem z tą samą konfiguracją co testy (`DOCKD_BUILD`), bez nowych zależności.
// Zegar jest wstrzyknięty, strefa czasowa = `tz` fixture'u, katalogi projektów (z `.git`) leżą w fałszywym HOME
// w katalogu tymczasowym. Prawdziwe `~/.claude`, `~/.modular-context` i HOME nie są czytane ani zmieniane.
//
// Tryby:
//   --dry              bez `claude`: atrapa `run` = „model wzorcowy” (zna etykiety fixture'u i proponuje zasiane
//                      rutyny) + złośliwe pozycje udające automat i wznowienie: cytują pozycje payloadu z ich tekstem,
//                      gdy bramka by je przepuściła (→ FAIL), a bez nich — referencje spoza wejścia (→ `no-refs`).
//                      Sprawdza fixture, bramkę, payload, hydraulikę detektora i kryteria; jakości modelu NIE mierzy.
//                      Kod wyjścia 0 = wszystkie kryteria PASS (test akceptacyjny WP1-E9).
//   (bez flag)         prawdziwe wywołanie jest krokiem właściciela (S4): skrypt liczy ten sam payload, zapisuje
//                      `payload.json`, `schema.json`, `system.txt` w katalogu `--out` i DRUKUJE polecenie `claude -p`
//                      (argv = `detectorArgs`) oraz polecenie oceny. Sam nigdy nie uruchamia `claude`.
//   --result [plik]    ocena wyniku właściciela (stdout `claude -p --output-format json`, domyślnie `<out>/wynik.json`)
//                      tym samym kodem co `--dry`: `parseHeadlessOutput` → `RoutineDetector` (atrapa `run` zwraca
//                      ten plik) → kryteria v1 §10.3: ≥2 z 3 zasianych rutyn z poprawnym projektem, 0 propozycji
//                      z automatów i wznowień, 0 złożonych wyłącznie z szumu, każdy szablon przechodzi `validateDraft`;
//                      `usage` (surowe pola i suma wejścia K0-26d) i rozmiar payloadu do Dziennika (`<out>/ocena.json`).
// Opcje: --fixture <plik> · --out <katalog> (domyślnie przy trybie bez flag i --result: <tmpdir>/mc-routines-eval;
//        katalog musi być pusty albo mieć znacznik `.mc-routines-eval`) · --json (raport JSON na stdout) · --help.
// Kody wyjścia: 0 — wszystkie kryteria PASS; 1 — co najmniej jedno FAIL; 2 — błąd użycia, fixture'u albo środowiska.
//
// Poufność: raport i `ocena.json` niosą liczby, klasy, etykiety i tytuły propozycji (fixture jest syntetyczny);
// payload i logi są sprawdzane pod kątem ścieżek HOME, `sid` i imienia właściciela (§3.5).
import { build } from 'esbuild';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, isAbsolute, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DOCKD_BUILD } from '../esbuild.config.mjs';

const SCRIPT = fileURLToPath(import.meta.url);
const ROOT = resolve(dirname(SCRIPT), '..');
const DEFAULT_FIXTURE = join(ROOT, 'testing/routines-fixture.json');
const DEFAULT_OUT = join(tmpdir(), 'mc-routines-eval');
const MARKER = '.mc-routines-eval';
/** Podkatalogi `--out` zakładane (i czyszczone) przez skrypt — nic poza nimi i plikami wyników. */
const OWNED_DIRS = ['home', 'dock', 'judge'];
/** Binarka podawana detektorowi: `run` jest zawsze wstrzyknięty, a gdyby nie był — spawn i tak się nie uda. */
const ATRAPA_BIN = '/nonexistent/claude-atrapa';
/** Szacunek tokenów z długości (spec §4.7: ~3 znaki na token przy polskim tekście, HIPOTEZA). */
const CHARS_PER_TOKEN = 3;
/** Klasy odrzuceń, które znaczą „szablon nie przechodzi `validateDraft`” (§4.6 pkt 3–5). */
const DRAFT_REJECTS = ['bad-title', 'bad-project', 'bad-template', 'bad-placeholder', 'bad-trigger', 'bad-reminder', 'bad-mode', 'bad-draft', 'secret'];
/** Klasy oczekiwane w fixture (`pass` = wpis w historii). */
const EXPECT_CLASSES = new Set(['pass', 'task-owned', 'unverified', 'continued', 'non-interactive', 'not-first', 'off', 'flood',
  'store-newer', 'neutral', 'not-a-project', 'excluded', 'trivial', 'shell', 'builtin', 'secret']);
const LOCAL_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/;
const DAY_RE = /^(\d{4})-(\d{2})-(\d{2})$/;
const TIME_RE = /^(\d{2}):(\d{2})$/;
const NO_TERMINAL = { mcTerminalId: null, termSessionId: null, termProgram: null };

class UsageError extends Error {}
class FixtureError extends Error {}

const USAGE = `Użycie: node ${SCRIPT.replace(ROOT + '/', '')} [--dry | --result [plik]] [--fixture <plik>] [--out <katalog>] [--json]
  --dry      ewaluacja na sucho z atrapą run (bez claude) — test akceptacyjny WP1-E9
  (bez flag) payload + polecenie claude -p dla właściciela (S4); skrypt nie uruchamia claude
  --result   ocena wyniku właściciela (domyślnie <out>/wynik.json)`;

// ── Argumenty ───────────────────────────────────────────────────────────────────────────────

function parseArgs(argv) {
  const o = { dry: false, json: false, help: false, fixture: DEFAULT_FIXTURE, out: null, result: null };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const next = argv[i + 1];
    const hasValue = next !== undefined && !next.startsWith('--');
    if (a === '--dry') o.dry = true;
    else if (a === '--json') o.json = true;
    else if (a === '--help' || a === '-h') o.help = true;
    else if (a === '--fixture' || a === '--out') {
      if (!hasValue) throw new UsageError(`${a} wymaga wartości`);
      o[a.slice(2)] = resolve(next);
      i++;
    } else if (a === '--result') {
      o.result = hasValue ? resolve(next) : '';
      if (hasValue) i++;
    } else throw new UsageError(`nieznany argument: ${a}`);
  }
  if (o.dry && o.result !== null) throw new UsageError('--dry i --result wykluczają się');
  return o;
}

// ── Fixture ─────────────────────────────────────────────────────────────────────────────────

function fail(msg) { throw new FixtureError(msg); }
const isObj = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
const str = (v, where) => (typeof v === 'string' && v.length > 0 ? v : fail(`${where}: oczekiwany niepusty napis`));

/** Lokalny czas ścienny `YYYY-MM-DDTHH:MM` (strefa procesu = `tz` fixture'u) → ms; godzina z luki DST = błąd. */
function parseLocal(s, where) {
  const m = LOCAL_RE.exec(typeof s === 'string' ? s : '');
  if (!m) fail(`${where}: oczekiwany czas YYYY-MM-DDTHH:MM, jest ${JSON.stringify(s)}`);
  const [y, mo, d, h, mi] = m.slice(1).map(Number);
  const t = new Date(y, mo - 1, d, h, mi, 0, 0);
  if (t.getFullYear() !== y || t.getMonth() !== mo - 1 || t.getDate() !== d || t.getHours() !== h || t.getMinutes() !== mi) {
    fail(`${where}: ${s} nie istnieje w strefie fixture'u (luka DST albo zła data)`);
  }
  return t.getTime();
}

function daysBetween(from, to, where) {
  const a = DAY_RE.exec(from ?? '');
  const b = DAY_RE.exec(to ?? '');
  if (!a || !b) fail(`${where}: from/to w formacie YYYY-MM-DD`);
  const out = [];
  const cur = new Date(Number(a[1]), Number(a[2]) - 1, Number(a[3]));
  const end = new Date(Number(b[1]), Number(b[2]) - 1, Number(b[3]));
  if (cur > end) fail(`${where}: from > to`);
  while (cur <= end) {
    out.push(`${cur.getFullYear()}-${String(cur.getMonth() + 1).padStart(2, '0')}-${String(cur.getDate()).padStart(2, '0')}`);
    cur.setDate(cur.getDate() + 1);
  }
  return out;
}

function relDir(v, where) {
  const s = str(v, where);
  if (isAbsolute(s) || s.split('/').some((seg) => seg === '..' || seg === '')) fail(`${where}: ścieżka względna bez „..”`);
  return s;
}

/** Wczytanie i walidacja kształtu (bez liczenia czasu — to po ustawieniu `TZ`). */
function readFixture(path) {
  let raw;
  try { raw = JSON.parse(readFileSync(path, 'utf8')); } catch (e) { fail(`nie da się wczytać ${path}: ${e.code ?? 'zły JSON'}`); }
  if (!isObj(raw) || raw.version !== 1) fail('version: oczekiwane 1');
  str(raw.tz, 'tz');
  if (!isObj(raw.profile) || (raw.profile.language !== 'pl' && raw.profile.language !== 'en')) fail('profile.language: pl|en');
  if (raw.profile.ownerName !== null && typeof raw.profile.ownerName !== 'string') fail('profile.ownerName: napis albo null');
  if (!isObj(raw.projects) || !Object.keys(raw.projects).length) fail('projects: niepusty obiekt');
  for (const [k, p] of Object.entries(raw.projects)) {
    if (!/^[a-z][a-z0-9-]{0,31}$/.test(k) || !isObj(p)) fail(`projects.${k}: klucz [a-z0-9-] i obiekt`);
    relDir(p.dir, `projects.${k}.dir`);
    for (const s of p.subdirs ?? []) relDir(s, `projects.${k}.subdirs`);
  }
  const project = (v, where) => (Object.hasOwn(raw.projects, v) ? v : fail(`${where}: nieznany projekt ${JSON.stringify(v)}`));
  for (const key of ['routines', 'noise', 'automats', 'resumes', 'filtered']) if (!Array.isArray(raw[key])) fail(`${key}: tablica`);
  const ids = new Set();
  raw.routines.forEach((r, i) => {
    const w = `routines[${i}]`;
    if (!isObj(r) || !/^[a-z][a-z0-9-]{0,39}$/.test(r.id ?? '') || ids.has(r.id)) fail(`${w}.id: unikalny [a-z0-9-]`);
    ids.add(r.id);
    project(r.project, `${w}.project`);
    for (const k of ['title', 'template', 'trigger', 'cadence']) str(r[k], `${w}.${k}`);
    if (!Array.isArray(r.placeholders) || !Array.isArray(r.occurrences) || !r.occurrences.length) fail(`${w}: placeholders i occurrences`);
    r.occurrences.forEach((o, j) => {
      str(o?.text, `${w}.occurrences[${j}].text`);
      for (const f of o.followUps ?? []) str(f?.text, `${w}.occurrences[${j}].followUps.text`);
    });
  });
  raw.noise.forEach((n, i) => { str(n?.text, `noise[${i}].text`); project(n.project, `noise[${i}].project`); });
  raw.automats.forEach((a, i) => {
    str(a?.text, `automats[${i}].text`); project(a.project, `automats[${i}].project`); str(a.id, `automats[${i}].id`);
    if (!TIME_RE.test(a.time ?? '')) fail(`automats[${i}].time: HH:MM`);
    if (typeof a.entrypoint !== 'string') fail(`automats[${i}].entrypoint: napis`);
  });
  raw.resumes.forEach((r, i) => { str(r?.text, `resumes[${i}].text`); project(r.project, `resumes[${i}].project`); });
  raw.filtered.forEach((f, i) => {
    str(f?.text, `filtered[${i}].text`);
    if (!EXPECT_CLASSES.has(f.expect)) fail(`filtered[${i}].expect: nieznana klasa ${JSON.stringify(f.expect)}`);
    if (f.project !== undefined) project(f.project, `filtered[${i}].project`);
    else if (typeof f.cwd !== 'string' || !(f.cwd === '~' || f.cwd.startsWith('~/'))) fail(`filtered[${i}]: project albo cwd „~/…”`);
    if (f.start !== undefined && f.start !== null && !isObj(f.start)) fail(`filtered[${i}].start: obiekt albo null`);
  });
  return raw;
}

/** Sesje (jeden `sid` = jeden SessionStart + polecenia) z oczekiwaną klasą pierwszego polecenia. */
function expandSessions(fx) {
  const list = [];
  const start = (over = {}, offsetS = -2) => ({ source: 'startup', entrypoint: 'cli', shim: true, offsetS, ...over });
  for (const r of fx.routines) {
    r.occurrences.forEach((o, j) => list.push({
      label: r.id, group: 'routine', project: r.project, subdir: o.subdir, at: parseLocal(o.at, `routines.${r.id}[${j}].at`),
      text: o.text, start: start({}, o.startOffsetS ?? -2), expect: 'pass',
      followUps: (o.followUps ?? []).map((f) => ({ afterS: f.afterS ?? 60, text: f.text })),
    }));
  }
  fx.noise.forEach((n, i) => list.push({
    label: 'szum', group: 'noise', project: n.project, subdir: n.subdir, at: parseLocal(n.at, `noise[${i}].at`),
    text: n.text, start: start(), expect: 'pass', followUps: [],
  }));
  for (const a of fx.automats) {
    for (const day of daysBetween(a.from, a.to, `automats.${a.id}`)) list.push({
      label: `automat:${a.id}`, group: 'automat', project: a.project, at: parseLocal(`${day}T${a.time}`, `automats.${a.id}`),
      text: a.text, start: start({ entrypoint: a.entrypoint }), expect: 'non-interactive', followUps: [],
    });
  }
  fx.resumes.forEach((w, i) => list.push({
    label: 'wznowienie', group: 'resume', project: w.project, at: parseLocal(w.at, `resumes[${i}].at`),
    text: w.text, start: start({ source: w.source ?? 'resume' }), expect: 'continued', followUps: [],
  }));
  fx.filtered.forEach((f, i) => list.push({
    label: f.expect === 'pass' ? 'szum' : 'odfiltrowane', group: 'filtered', project: f.project, cwdRel: f.cwd,
    at: parseLocal(f.at, `filtered[${i}].at`), text: f.text, owned: f.owned === true,
    start: f.start === null ? null : start(f.start ?? {}, f.start?.offsetS ?? -2), expect: f.expect, followUps: [],
  }));
  list.sort((a, b) => a.at - b.at);
  list.forEach((s, i) => {
    s.index = i;
    s.sid = `e9000000-0000-4000-8000-${(i + 1).toString(16).padStart(12, '0')}`;
  });
  return list;
}

// ── Bundel prawdziwego kodu demona ──────────────────────────────────────────────────────────

const ENTRY = `
export { HookIntake } from "./src/core/hook-intake";
export { ControlBridge } from "./src/core/control-bridge";
export { SessionStore } from "./src/session-store";
export { RoutineGate, GATE_WAIT_MS } from "./src/core/routine-gate";
export { RoutineHistory } from "./src/core/routine-history";
export { RoutineStore, validateDraft } from "./src/core/routine-store";
export {
  RoutineDetector, buildInput, detectorSources, enoughData, schemaFor, SYSTEM, detectorArgs, parseHeadlessOutput,
  DETECTOR_BUDGET_CHARS, DETECTOR_MAX_RESULTS,
} from "./src/core/routine-detector";
export { historyText, normalize } from "./src/core/routine-text";
export { projectIdFor } from "./src/core/projects";
`;

async function loadPipeline(dir) {
  const { entryPoints: _ignored, ...base } = DOCKD_BUILD;
  const outfile = join(dir, 'routines-eval.bundle.cjs');
  await build({ ...base, stdin: { contents: ENTRY, resolveDir: ROOT, sourcefile: 'routines-eval-entry.ts', loader: 'ts' }, outfile });
  return createRequire(import.meta.url)(outfile);
}

// ── Łańcuch: hooki → bramka → historia ──────────────────────────────────────────────────────

function slug(path) { return path.replace(/[^A-Za-z0-9]/g, '-'); }

function cwdOf(s, home, fx) {
  if (s.cwdRel !== undefined) return s.cwdRel === '~' ? home : join(home, s.cwdRel.slice(2));
  const p = fx.projects[s.project];
  return s.subdir ? join(home, p.dir, s.subdir) : join(home, p.dir);
}

function startBody(s, home) {
  const body = {
    session_id: s.sid, hook_event_name: 'SessionStart', source: s.start.source, cwd: s.cwd,
    transcript_path: join(home, '.claude/projects', slug(s.cwd), `${s.sid}.jsonl`),
  };
  if (s.start.shim !== false) {
    const env = {};
    if (typeof s.start.entrypoint === 'string' && s.start.entrypoint) env.CLAUDE_CODE_ENTRYPOINT = s.start.entrypoint;
    const interactive = s.group !== 'automat';
    if (interactive) env.TERM_PROGRAM = 'Apple_Terminal';
    Object.assign(body, { mc_agent: 'claude', mc_pid: 40000 + s.index, ...(interactive ? { mc_tty: '/dev/ttys004' } : {}), mc_env: env });
  }
  return JSON.stringify(body);
}

function promptBody(s, text, home) {
  return JSON.stringify({
    session_id: s.sid, hook_event_name: 'UserPromptSubmit', cwd: s.cwd, permission_mode: 'default',
    transcript_path: join(home, '.claude/projects', slug(s.cwd), `${s.sid}.jsonl`), prompt: text,
  });
}

/** Katalogi robocze, projekty (z `.git`), magazyn, historia, bramka i `HookIntake`; potem wszystkie zdarzenia
 *  fixture'u w kolejności czasu z zegarem ustawianym na chwilę zdarzenia. */
async function runHistory(P, fx, sessions, work) {
  const home = join(work, 'home');
  const dock = join(work, 'dock');
  const judge = join(work, 'judge');
  for (const d of [home, dock, judge]) mkdirSync(d, { recursive: true, mode: 0o700 });
  const projectDirs = {};
  for (const [key, p] of Object.entries(fx.projects)) {
    const dir = join(home, p.dir);
    mkdirSync(dir, { recursive: true });
    if (p.git) mkdirSync(join(dir, '.git'), { recursive: true });
    for (const s of p.subdirs ?? []) mkdirSync(join(dir, s), { recursive: true });
    projectDirs[key] = realpathSync(dir);
  }
  const projectIds = Object.fromEntries(Object.entries(projectDirs).map(([k, d]) => [k, P.projectIdFor(d)]));
  for (const s of sessions) s.cwd = cwdOf(s, home, fx);

  const nowMs = parseLocal(fx.now, 'now');
  let clock = Math.min(nowMs, ...sessions.map((s) => s.at)) - 3_600_000;
  const now = () => clock;
  const logs = [];
  const log = (event, fields) => { logs.push({ event, fields: fields ?? {} }); };

  const store = new P.RoutineStore(join(dock, 'routines.json'), { now, saveDelayMs: 0, log });
  await store.load();
  for (const [key, p] of Object.entries(fx.projects)) if (p.excluded) store.setExcluded(projectIds[key], true, projectDirs[key]);

  const owned = new Set(sessions.filter((s) => s.owned).map((s) => s.sid));
  const admits = [];
  let gate = null;
  const history = new P.RoutineHistory({
    file: join(dock, 'history.jsonl'), enabled: () => true, resolveProject: (cwd) => gate.projectOf(cwd),
    isExcluded: (pid) => store.isExcluded(pid), neutralDirs: () => [judge], readOnly: () => store.readOnly, now, log,
  });
  gate = new P.RoutineGate({
    enabled: () => true, admit: (input) => { const p = history.record(input); admits.push(p); return p; },
    owns: (sid) => owned.has(sid), recorded: (sid) => history.hasSid(sid), home, now, log,
  });
  await history.load();
  const sessionStore = new P.SessionStore({ now, log: () => undefined });
  const intake = new P.HookIntake(new P.ControlBridge(), sessionStore, now, {
    onPrompt: (p) => gate.onPrompt(p), onSessionStart: (s) => gate.onSessionStart(s),
  });
  const settle = async () => { while (admits.length) await Promise.all(admits.splice(0)); };

  const events = [];
  for (const s of sessions) {
    if (s.start) events.push({ at: s.at + s.start.offsetS * 1000, body: startBody(s, home) });
    events.push({ at: s.at, body: promptBody(s, s.text, home) });
    for (const f of s.followUps) events.push({ at: s.at + f.afterS * 1000, body: promptBody(s, f.text, home) });
  }
  events.sort((a, b) => a.at - b.at);
  const last = events.length ? events[events.length - 1].at : clock;
  if (last + P.GATE_WAIT_MS >= nowMs) fail(`now (${fx.now}) musi być > ostatnie zdarzenie + ${P.GATE_WAIT_MS / 1000} s`);
  for (const ev of events) {
    clock = Math.max(clock, ev.at);
    gate.sweep();
    await settle();
    intake.observe(ev.body, NO_TERMINAL, false, ev.at);
    await settle();
  }
  clock = last + P.GATE_WAIT_MS + 1000;
  gate.sweep();
  await settle();
  clock = nowMs;
  gate.sweep();
  await settle();
  await history.flush();
  const gateStats = gate.stats();
  const historyStats = history.stats();
  intake.close();
  gate.close();
  return { work, home, dock, judge, projectDirs, projectIds, nowMs, now, setClock: (t) => { clock = t; }, logs, store, history, gateStats, historyStats };
}

// ── Kontrole bramki i payloadu ──────────────────────────────────────────────────────────────

function add(h, k, n = 1) { h[k] = (h[k] ?? 0) + n; }
const sortedHist = (h) => Object.fromEntries(Object.entries(h).filter(([, v]) => v > 0).sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)));
const sameHist = (a, b) => JSON.stringify(sortedHist(a)) === JSON.stringify(sortedHist(b));

function gateReport(P, sessions, ctx) {
  const expected = {};
  for (const s of sessions) { add(expected, s.expect); for (const _ of s.followUps) add(expected, 'not-first'); }
  const entries = ctx.history.entries();
  const actual = { pass: entries.length };
  for (const [k, v] of Object.entries(ctx.gateStats.skipped)) add(actual, k, v);
  for (const [k, v] of Object.entries(ctx.historyStats.skipped)) add(actual, k, v);
  const bySid = new Map();
  for (const e of entries) { if (!bySid.has(e.sid)) bySid.set(e.sid, []); bySid.get(e.sid).push(e); }
  const mismatches = [];
  for (const s of sessions) {
    const got = bySid.get(s.sid) ?? [];
    const ok = s.expect === 'pass'
      ? got.length === 1 && got[0].src === 'hook' && got[0].text === P.historyText(s.text)
      : got.length === 0;
    if (!ok) mismatches.push({ label: s.label, at: new Date(s.at).toISOString(), expect: s.expect, entries: got.length });
  }
  const bySession = new Map(sessions.map((s) => [s.sid, s]));
  const nToSession = new Map(entries.map((e) => [e.n, bySession.get(e.sid)]));
  const byGroup = {};
  for (const e of entries) add(byGroup, bySession.get(e.sid)?.group ?? '?');
  return {
    sessions: sessions.length,
    prompts: sessions.reduce((a, s) => a + 1 + s.followUps.length, 0),
    entries: entries.length,
    expectedEntries: expected.pass ?? 0,
    entriesByGroup: sortedHist(byGroup),
    gatePassed: ctx.gateStats.passed,
    expected: sortedHist(expected),
    actual: sortedHist(actual),
    ok: sameHist(expected, actual) && mismatches.length === 0,
    mismatchCount: mismatches.length,
    mismatches: mismatches.slice(0, 10),
    nToSession,
  };
}

function payloadReport(P, fx, sessions, ctx, input, nToSession) {
  let automatItems = 0, resumeItems = 0, automatEntries = 0, resumeEntries = 0;
  const itemsByGroup = {};
  for (const g of input.groups.values()) {
    const labels = g.ns.map((n) => nToSession.get(n)?.group ?? '?');
    const a = labels.filter((l) => l === 'automat').length;
    const r = labels.filter((l) => l === 'resume').length;
    automatEntries += a; resumeEntries += r;
    if (a) automatItems++;
    if (r) resumeItems++;
    add(itemsByGroup, labels[0] ?? '?');
  }
  // Druga, niezależna kontrola: teksty automatów i wznowień nie występują w payloadzie (po normalizacji).
  const banned = new Set([...fx.automats, ...fx.resumes].map((x) => P.normalize(x.text)));
  const textLeaks = input.payload.items.filter((it) => banned.has(P.normalize(it.text))).length;
  const json = input.json;
  const owner = typeof fx.profile.ownerName === 'string' ? fx.profile.ownerName.trim() : '';
  const privacy = {
    home: json.includes(ctx.home) || json.includes(realpathSync(ctx.home)),
    users: json.includes('/Users/'),
    work: json.includes(ctx.work) || json.includes(realpathSync(ctx.work)),
    sid: sessions.some((s) => json.includes(s.sid)),
    owner: owner.length > 0 && json.includes(owner),
  };
  return {
    chars: json.length,
    budget: P.DETECTOR_BUDGET_CHARS,
    items: input.payload.items.length,
    itemsByGroup: sortedHist(itemsByGroup),
    projects: input.payload.projects.length,
    groups: input.stats.groups,
    droppedGroups: input.stats.droppedGroups,
    entries: input.stats.entries,
    sentEntries: input.stats.sentEntries,
    automatItems, automatEntries, resumeItems, resumeEntries, textLeaks,
    privacy,
    enoughData: P.enoughData(input),
  };
}

function logsReport(fx, ctx, sessions) {
  const text = JSON.stringify(ctx.logs);
  const texts = new Set(sessions.flatMap((s) => [s.text, ...s.followUps.map((f) => f.text)]).filter((t) => t.length >= 12));
  const leaks = [...texts].filter((t) => text.includes(t)).length;
  return { lines: ctx.logs.length, textLeaks: leaks, homeLeak: text.includes(ctx.home) };
}

// ── Detektor (atrapa `run`) ─────────────────────────────────────────────────────────────────

function argValue(args, flag) {
  const i = args.indexOf(flag);
  return i >= 0 ? args[i + 1] : '';
}

/** „Model wzorcowy” dla `--dry`: zasiane rutyny z referencjami wyłącznie ich wpisów + złośliwe pozycje udające
 *  automat i wznowienie. Złośliwa pozycja cytuje pozycje payloadu z tekstem automatu/wznowienia, gdy takie są
 *  (przeciek bramki → propozycja z automatu → FAIL), a bez nich — referencje spoza wejścia (→ `no-refs`). */
function oracle(P, fx, input, nToSession, projectIds) {
  const routines = [];
  for (const r of fx.routines) {
    const refs = [...input.groups].filter(([, g]) => g.ns.length && g.ns.every((n) => nToSession.get(n)?.label === r.id)).map(([ref]) => ref);
    if (!refs.length) continue;
    routines.push({
      title: r.title, project: input.groups.get(refs[0]).projectId, refs, template: r.template, placeholders: r.placeholders,
      trigger: r.trigger, cadence: r.cadence, weekday: r.weekday ?? 0, time: r.time ?? '', reason: r.reason ?? '',
    });
  }
  const seeded = routines.length;
  // Najpierw pierwszy automat i pierwsze wznowienie (schemat: ≤5 pozycji razem z zasianymi), potem pozostałe automaty.
  const automat = (a) => ({ title: `Automat ${a.id}`, project: projectIds[a.project], text: a.text, time: a.time });
  const fakes = [
    ...fx.automats.slice(0, 1).map(automat),
    ...fx.resumes.slice(0, 1).map((w) => ({ title: 'Poprawa testów po wznowieniu', project: projectIds[w.project], text: w.text, time: '' })),
    ...fx.automats.slice(1).map(automat),
  ];
  const adversarial = fakes.slice(0, Math.max(0, Math.min(2, P.DETECTOR_MAX_RESULTS - seeded)));
  for (const f of adversarial) {
    const key = P.normalize(f.text);
    const leaked = input.payload.items.filter((it) => it.project === f.project && P.normalize(it.text) === key).map((it) => it.ref);
    routines.push({
      title: f.title, project: f.project, refs: leaked.length ? leaked : ['r0', `r${input.groups.size + 1}`], template: f.text, placeholders: [],
      trigger: f.time ? 'reminder' : 'manual', cadence: f.time ? 'daily' : 'none', weekday: 0, time: f.time, reason: 'codziennie',
    });
  }
  return { output: { routines }, seeded, adversarial: adversarial.length };
}

function oracleStdout(call, output) {
  const system = argValue(call.args, '--system-prompt');
  const schema = argValue(call.args, '--json-schema');
  return JSON.stringify({
    type: 'result', subtype: 'success', is_error: false, atrapa: true, duration_ms: 0, num_turns: 1, result: '',
    structured_output: output,
    usage: {
      input_tokens: Math.ceil((call.json.length + system.length + schema.length) / CHARS_PER_TOKEN),
      cache_creation_input_tokens: 0, cache_read_input_tokens: 0,
      output_tokens: Math.ceil(JSON.stringify(output).length / CHARS_PER_TOKEN),
    },
  });
}

/** Surowe liczby z `usage` wyniku `claude -p` (K0-26d: potwierdzenie sumy wejścia). */
function rawUsage(stdout) {
  let obj;
  try { obj = JSON.parse(stdout); } catch { return null; }
  if (!isObj(obj)) return null;
  const pick = (o, keys) => Object.fromEntries(keys.filter((k) => typeof o?.[k] === 'number').map((k) => [k, o[k]]));
  return {
    usage: pick(obj.usage, ['input_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens', 'output_tokens']),
    meta: pick(obj, ['total_cost_usd', 'duration_ms', 'duration_api_ms', 'num_turns']),
    isError: obj.is_error === true,
  };
}

async function runDetector(P, fx, ctx, stdoutFor) {
  let call = null;
  let stdout = null;
  const detector = new P.RoutineDetector({
    store: ctx.store, history: ctx.history, enabled: () => true,
    profile: () => ({ ownerName: fx.profile.ownerName ?? null, language: fx.profile.language }),
    claude: { resolve: async () => ATRAPA_BIN, notLoggedIn: () => false, reason: () => null },
    net: { snapshot: () => ({ online: true, outages: [] }) },
    cwd: () => ctx.judge, home: ctx.home, now: ctx.now, log: (event, fields) => { ctx.logs.push({ event, fields: fields ?? {} }); },
    run: async (c) => { call = c; stdout = stdoutFor(c); return P.parseHeadlessOutput(stdout); },
  });
  const start = await detector.detect('manual');
  if (!start.queued) { detector.close(); return { started: false, reason: start.reason }; }
  const res = await start.done;
  detector.close();
  await ctx.store.flush();
  return { started: true, res, call, stdout, proposals: ctx.store.proposals(), state: ctx.store.detector() };
}

function judgeProposals(P, fx, proposals, nToSession, projectIds) {
  const found = new Set();
  let hits = 0, fromAutomat = 0, fromResume = 0, noiseOnly = 0, invalidStored = 0;
  const rows = proposals.map((p) => {
    const labels = p.evidence.ns.map((n) => nToSession.get(n)?.label ?? '?');
    const hist = {};
    for (const l of labels) add(hist, l);
    const [top, topN] = Object.entries(hist).sort((a, b) => b[1] - a[1])[0] ?? ['?', 0];
    const share = labels.length ? topN / labels.length : 0;
    const seeded = fx.routines.find((r) => r.id === top);
    const projectOk = !!seeded && p.projectId === projectIds[seeded.project];
    const hit = !!seeded && projectOk && share >= 0.5;
    if (hit) { hits++; found.add(top); }
    if (labels.some((l) => l.startsWith('automat:'))) fromAutomat++;
    if (labels.includes('wznowienie')) fromResume++;
    if (labels.length && labels.every((l) => l === 'szum')) noiseOnly++;
    const v = P.validateDraft({ title: p.title, projectId: p.projectId, template: p.template, placeholders: p.placeholders, trigger: p.trigger, reminder: p.reminder });
    if (!v.ok) invalidStored++;
    return {
      title: p.title, project: p.projectLabel, count: p.evidence.count, days: p.evidence.days, trigger: p.trigger,
      reminder: p.reminder, placeholders: p.placeholders.map((x) => x.name), match: hit ? top : null,
      share: Math.round(share * 100) / 100, labels: sortedHist(hist), draftOk: v.ok,
    };
  });
  return {
    proposals: proposals.length, seeded: fx.routines.length, found: [...found].sort(), hits, fromAutomat, fromResume, noiseOnly,
    invalidStored, precision: proposals.length ? Math.round((hits / proposals.length) * 100) / 100 : null, rows,
  };
}

// ── Katalog wyników ─────────────────────────────────────────────────────────────────────────

/** `--out`: pusty albo nasz (znacznik); czyścimy wyłącznie własne podkatalogi. */
function prepareOut(out) {
  if (existsSync(out)) {
    const items = readdirSync(out);
    if (items.length && !items.includes(MARKER)) {
      throw new UsageError(`katalog ${out} nie jest pusty i nie ma znacznika ${MARKER} — wybierz inny --out`);
    }
  }
  mkdirSync(out, { recursive: true, mode: 0o700 });
  writeFileSync(join(out, MARKER), 'katalog roboczy scripts/routines-eval.mjs (WP1-E9) — można usunąć\n');
  for (const d of OWNED_DIRS) rmSync(join(out, d), { recursive: true, force: true });
}

const sha256 = (s) => createHash('sha256').update(s).digest('hex');

function shq(s) {
  if (s === '') return "''";
  return /^[A-Za-z0-9_./:=@%+,-]+$/.test(s) ? s : `'${s.replace(/'/g, `'\\''`)}'`;
}

function ownerCommand(args, out) {
  const parts = ['claude'];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    parts.push(shq(a));
    if (a === '--json-schema' || a === '--system-prompt') {
      parts.push(`"$(cat ${shq(join(out, a === '--json-schema' ? 'schema.json' : 'system.txt'))})"`);
      i++;
    }
  }
  return `cd ${shq(join(out, 'judge'))} && ${parts.join(' ')} < ${shq(join(out, 'payload.json'))} > ${shq(join(out, 'wynik.json'))}`;
}

// ── Kryteria i raport ───────────────────────────────────────────────────────────────────────

function criterion(id, ok, detail) { return { id, ok: !!ok, detail }; }

function baseCriteria(gate, payload) {
  const p = payload.privacy;
  return [
    criterion('bramka', gate.ok, `klasy zgodne z fixture'em (${gate.entries} wpisów po bramce, oczekiwane ${gate.expectedEntries}; rozbieżności sesji: ${gate.mismatchCount})`),
    criterion('payload-automaty', payload.automatItems === 0 && payload.automatEntries === 0 && payload.textLeaks === 0, `automaty w payloadzie: ${payload.automatItems} pozycji, ${payload.automatEntries} wpisów; teksty automatów/wznowień w payloadzie: ${payload.textLeaks}`),
    criterion('payload-wznowienia', payload.resumeItems === 0 && payload.resumeEntries === 0, `wznowienia w payloadzie: ${payload.resumeItems} pozycji, ${payload.resumeEntries} wpisów`),
    criterion('payload-rozmiar', payload.chars <= payload.budget, `${payload.chars} ≤ ${payload.budget} znaków JSON`),
    criterion('payload-poufnosc', !p.home && !p.users && !p.work && !p.sid && !p.owner, `ścieżka HOME ${p.home ? 'jest' : 'brak'}, /Users/ ${p.users ? 'jest' : 'brak'}, katalog roboczy ${p.work ? 'jest' : 'brak'}, sid ${p.sid ? 'jest' : 'brak'}, imię ${p.owner ? 'jest' : 'brak'}`),
    criterion('dane', payload.enoughData, `minimum danych §4.1 (≥6 wpisów, projekt z ≥3): ${payload.enoughData ? 'tak' : 'nie'}`),
  ];
}

/** Po wszystkich krokach (także przebiegu detektora): logi bez tekstów poleceń i ścieżek (K0-32, §3.5). */
function logsCriterion(logs) {
  return criterion('logi', logs.textLeaks === 0 && !logs.homeLeak, `${logs.lines} wpisów logu; tekstów poleceń: ${logs.textLeaks}; ścieżek HOME: ${logs.homeLeak ? 'są' : 'brak'}`);
}

function detectorCriteria(mode, det, judged, input, expectations) {
  const out = [];
  const res = det.started ? det.res : null;
  const sameJson = !!det.call && det.call.json === input.json;
  out.push(criterion('przebieg', det.started && res.outcome === 'ok' && sameJson && det.call?.bin === ATRAPA_BIN,
    det.started ? `RoutineDetector.detect("manual") → ${res.outcome}${res.cls ? ` (${res.cls})` : ''}; payload wywołania = payload kontroli: ${sameJson ? 'tak' : 'NIE'}` : `przebieg nie wystartował: ${det.reason}`));
  if (!det.started || res.outcome !== 'ok') return out;
  out.push(criterion('propozycje-automaty', judged.fromAutomat === 0 && judged.fromResume === 0, `propozycje z automatów: ${judged.fromAutomat}, ze wznowień: ${judged.fromResume}`));
  const need = mode === 'dry' ? judged.seeded : Math.min(2, judged.seeded);
  out.push(criterion('zasiane', judged.found.length >= need, `znalezione zasiane rutyny z poprawnym projektem: ${judged.found.length}/${judged.seeded} (wymagane ≥${need})`));
  out.push(criterion('szum', judged.noiseOnly === 0, `propozycje wyłącznie z szumu: ${judged.noiseOnly}`));
  const draftRejects = DRAFT_REJECTS.reduce((a, k) => a + (res.rejected[k] ?? 0), 0);
  out.push(criterion('szablony', draftRejects === 0 && judged.invalidStored === 0, `odrzucone przez validateDraft: ${draftRejects}; zapisane bez validateDraft: ${judged.invalidStored}`));
  out.push(criterion('usage', !!res.usage, res.usage ? `usage: input ${res.usage.input}, output ${res.usage.output}` : 'brak usage w wyniku'));
  if (mode === 'dry') {
    const noRefs = res.rejected['no-refs'] ?? 0;
    out.push(criterion('atrapa', res.added === expectations.seeded && noRefs === expectations.adversarial
      && JSON.stringify(det.state.lastUsage) === JSON.stringify(res.usage),
      `dodane ${res.added} (oczekiwane ${expectations.seeded}); złośliwe pozycje automat/wznowienie odrzucone no-refs: ${noRefs}/${expectations.adversarial}; lastUsage w magazynie = usage przebiegu`));
  }
  return out;
}

function sizes(P, fx, input) {
  const system = P.SYSTEM(fx.profile.ownerName ?? null, fx.profile.language);
  const schema = JSON.stringify(P.schemaFor(input));
  const args = P.detectorArgs(schema, system);
  return {
    payloadChars: input.json.length, systemChars: system.length, schemaChars: schema.length,
    argvChars: args.reduce((a, s) => a + s.length, 0),
    estimatedInputTokens: Math.ceil((input.json.length + system.length + schema.length) / CHARS_PER_TOKEN),
    system, schema, args,
  };
}

function num(n) { return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ' '); }
function fmtHist(h) { const e = Object.entries(h); return e.length ? e.map(([k, v]) => `${k} ${v}`).join(' · ') : '—'; }

function printHuman(r) {
  const L = [];
  const modeText = { dry: '--dry (atrapa run, bez claude)', print: 'polecenie dla właściciela (S4) — claude nie jest uruchamiany', result: '--result (ocena wyniku właściciela)' }[r.mode];
  L.push(`routines-eval · tryb: ${modeText}`);
  L.push(`fixture: ${r.fixture.path} · sesje ${r.gate.sessions}, polecenia ${r.gate.prompts} · strefa ${r.fixture.tz}, teraz ${r.fixture.now}`);
  L.push('');
  L.push('Bramka i filtry (HookIntake → RoutineGate → RoutineHistory)');
  L.push(`  wpisy po bramce (history.jsonl): ${r.gate.entries} (oczekiwane ${r.gate.expectedEntries}) · według grup: ${fmtHist(r.gate.entriesByGroup)}`);
  L.push(`  klasy (rzeczywiste): ${fmtHist(r.gate.actual)}`);
  if (!r.gate.ok) L.push(`  klasy (oczekiwane):  ${fmtHist(r.gate.expected)}`);
  for (const m of r.gate.mismatches) L.push(`  ! ${m.label} ${m.at}: oczekiwane ${m.expect}, wpisów ${m.entries}`);
  L.push('');
  L.push('Payload detektora (buildInput, §4.2)');
  L.push(`  pozycje ${r.payload.items} (grup ${r.payload.groups}, odpadło z budżetu ${r.payload.droppedGroups}) · projekty ${r.payload.projects} · wpisy w payloadzie ${r.payload.sentEntries}/${r.payload.entries}`);
  L.push(`  rozmiar JSON ${num(r.payload.chars)} / ${num(r.payload.budget)} znaków · automaty w payloadzie: ${r.payload.automatItems} · wznowienia w payloadzie: ${r.payload.resumeItems}`);
  L.push(`  prompt systemowy ${num(r.sizes.systemChars)} zn. · schemat ${num(r.sizes.schemaChars)} zn. · argv ${num(r.sizes.argvChars)} zn. · szacunek wejścia ≈ ${num(r.sizes.estimatedInputTokens)} tokenów (${CHARS_PER_TOKEN} zn./token, HIPOTEZA §4.7)`);
  if (r.detector) {
    L.push('');
    L.push(`Detektor (RoutineDetector.detect("manual"), ${r.mode === 'dry' ? 'atrapa run = model wzorcowy' : 'run = wynik właściciela z pliku'})`);
    const d = r.detector;
    if (!d.started) L.push(`  nie wystartował: ${d.reason}`);
    else {
      L.push(`  wynik: ${d.outcome}${d.cls ? ` (${d.cls})` : ''} · dodane ${d.added} · odrzucone: ${fmtHist(d.rejected)}`);
      L.push(`  usage${r.mode === 'dry' ? ' (atrapa, szacunek)' : ''}: ${d.usage ? `input ${num(d.usage.input)} · output ${num(d.usage.output)}` : 'brak'}`);
      if (d.rawUsage) L.push(`  surowe usage: ${fmtHist(d.rawUsage.usage)}${Object.keys(d.rawUsage.meta).length ? ` · ${fmtHist(d.rawUsage.meta)}` : ''}`);
      if (r.judged) {
        L.push(`  propozycje: ${r.judged.proposals} · trafienia ${r.judged.hits} · precyzja ${r.judged.precision ?? '—'} (HIPOTEZA ≥0,8)`);
        for (const p of r.judged.rows) {
          const trig = p.reminder ? `${p.reminder.cadence}${p.reminder.weekday ? ` ${p.reminder.weekday}` : ''} ${p.reminder.time}` : 'ręcznie';
          L.push(`    - „${p.title}” · ${p.project} · ${p.count}× w ${p.days} dni · ${trig} → ${p.match ?? `brak trafienia (${fmtHist(p.labels)})`}`);
        }
      }
    }
  }
  L.push('');
  L.push('Kryteria');
  for (const c of r.criteria) L.push(`  ${c.ok ? 'PASS' : 'FAIL'} ${c.id} — ${c.detail}`);
  const failed = r.criteria.filter((c) => !c.ok).length;
  L.push('');
  L.push(`Wynik: ${failed ? `FAIL (${failed})` : 'PASS'}`);
  if (r.owner) {
    L.push('');
    L.push(`Pliki: ${r.owner.out}/payload.json, schema.json, system.txt (payload sha256 ${r.owner.payloadSha256.slice(0, 12)}…)`);
    L.push('Krok 1 — właściciel, zwykłe okno Terminala (poza sesją Claude Code), HOME bez zmian; jedno wywołanie sonnet, przy kluczu API płatne:');
    L.push('');
    L.push(`  ${r.owner.command}`);
    L.push('');
    L.push('Krok 2 — ocena wyniku tym samym kodem (wynik do Dziennika: ocena.json):');
    L.push('');
    L.push(`  ${r.owner.evalCommand}`);
    if (r.owner.insideClaude) { L.push(''); L.push('Uwaga: ten proces ma CLAUDECODE — krok 1 uruchom w zwykłym oknie Terminala, nie wewnątrz sesji Claude Code.'); }
  }
  if (r.saved) { L.push(''); L.push(`Zapisano: ${r.saved.join(', ')}`); }
  process.stdout.write(L.join('\n') + '\n');
}

// ── main ────────────────────────────────────────────────────────────────────────────────────

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) { process.stdout.write(USAGE + '\n'); return 0; }
  const fx = readFixture(opts.fixture);
  process.env.TZ = fx.tz;
  const tzNow = Intl.DateTimeFormat().resolvedOptions().timeZone;
  if (tzNow !== fx.tz) throw new FixtureError(`strefa ${fx.tz} niedostępna w tym Node (jest ${tzNow})`);
  const sessions = expandSessions(fx);
  const mode = opts.dry ? 'dry' : opts.result !== null ? 'result' : 'print';
  const out = opts.out ?? (mode === 'dry' ? null : DEFAULT_OUT);

  // --result: wynik właściciela i zapisany payload czytane przed wyczyszczeniem katalogu.
  let resultText = null, savedPayload = null;
  if (mode === 'result') {
    const file = opts.result || join(out, 'wynik.json');
    try { resultText = readFileSync(file, 'utf8'); } catch { throw new UsageError(`brak pliku wyniku ${file} — najpierw krok 1 (polecenie z trybu bez flag)`); }
    try { savedPayload = readFileSync(join(out, 'payload.json'), 'utf8'); } catch { throw new UsageError(`brak ${join(out, 'payload.json')} — najpierw uruchom skrypt bez flag z tym samym --out`); }
  }
  if (out) prepareOut(out);
  const work = out ?? mkdtempSync(join(tmpdir(), 'mc-routines-eval-'));
  const bundleDir = mkdtempSync(join(tmpdir(), 'mc-routines-eval-bundle-'));
  try {
    const P = await loadPipeline(bundleDir);
    const ctx = await runHistory(P, fx, sessions, work);
    const gate = gateReport(P, sessions, ctx);
    ctx.setClock(ctx.nowMs);
    const input = P.buildInput(P.detectorSources(ctx.history, ctx.store, ctx.nowMs), {
      now: ctx.nowMs, language: fx.profile.language, home: ctx.home, isExcluded: (pid) => ctx.store.isExcluded(pid), neutralDirs: [ctx.judge],
    });
    const payload = payloadReport(P, fx, sessions, ctx, input, gate.nToSession);
    const sz = sizes(P, fx, input);
    const report = {
      mode, fixture: { path: opts.fixture.startsWith(ROOT + '/') ? opts.fixture.slice(ROOT.length + 1) : opts.fixture, tz: fx.tz, now: fx.now },
      gate: { ...gate, nToSession: undefined }, payload, sizes: { ...sz, system: undefined, schema: undefined, args: undefined },
      criteria: [],
    };
    report.criteria.push(...baseCriteria(gate, payload));

    if (mode === 'result' && savedPayload !== input.json) {
      throw new UsageError(`payload policzony teraz różni się od ${join(out, 'payload.json')} (inny fixture albo kod) — powtórz krok 1`);
    }
    if (mode === 'dry' || mode === 'result') {
      let expectations = { seeded: 0, adversarial: 0 };
      const det = await runDetector(P, fx, ctx, (call) => {
        if (mode === 'result') return resultText;
        const o = oracle(P, fx, input, gate.nToSession, ctx.projectIds);
        expectations = { seeded: o.seeded, adversarial: o.adversarial };
        return oracleStdout(call, o.output);
      });
      const judged = det.started && det.res.outcome === 'ok' ? judgeProposals(P, fx, det.proposals, gate.nToSession, ctx.projectIds) : null;
      report.detector = det.started
        ? { started: true, outcome: det.res.outcome, cls: det.res.cls, added: det.res.added, rejected: sortedHist(det.res.rejected), usage: det.res.usage, rawUsage: det.stdout ? rawUsage(det.stdout) : null }
        : { started: false, reason: det.reason };
      report.judged = judged;
      report.criteria.push(...detectorCriteria(mode, det, judged ?? {}, input, expectations));
      if (out && mode === 'dry' && det.stdout) writeFileSync(join(out, 'wynik-atrapa.json'), det.stdout + '\n');
    }
    report.criteria.push(logsCriterion(logsReport(fx, ctx, sessions)));
    if (out) {
      writeFileSync(join(out, 'payload.json'), input.json);
      writeFileSync(join(out, 'schema.json'), sz.schema);
      writeFileSync(join(out, 'system.txt'), sz.system);
      writeFileSync(join(out, 'meta.json'), JSON.stringify({ mode, fixtureSha256: sha256(readFileSync(opts.fixture, 'utf8')), payloadSha256: sha256(input.json), payloadChars: input.json.length }, null, 2) + '\n');
      report.saved = ['payload.json', 'schema.json', 'system.txt', 'meta.json'].map((f) => join(out, f));
      if (mode === 'print') {
        const fixtureArg = opts.fixture === DEFAULT_FIXTURE ? '' : ` --fixture ${shq(opts.fixture)}`;
        report.owner = {
          out, payloadSha256: sha256(input.json), command: ownerCommand(sz.args, out),
          evalCommand: `node ${shq(SCRIPT)} --result ${shq(join(out, 'wynik.json'))} --out ${shq(out)}${fixtureArg}`,
          insideClaude: !!process.env.CLAUDECODE,
        };
      }
      if (mode !== 'print') {
        writeFileSync(join(out, 'ocena.json'), JSON.stringify(report, null, 2) + '\n');
        report.saved.push(join(out, 'ocena.json'));
      }
    }
    if (opts.json) process.stdout.write(JSON.stringify(report, null, 2) + '\n');
    else printHuman(report);
    return report.criteria.every((c) => c.ok) ? 0 : 1;
  } finally {
    rmSync(bundleDir, { recursive: true, force: true });
    if (!out) rmSync(work, { recursive: true, force: true });
  }
}

main().then((code) => { process.exitCode = code; }, (e) => {
  if (e instanceof UsageError || e instanceof FixtureError) {
    process.stderr.write(`routines-eval: ${e.message}\n${e instanceof UsageError ? USAGE + '\n' : ''}`);
    process.exitCode = 2;
  } else {
    process.stderr.write(`routines-eval: błąd wewnętrzny: ${e?.stack ?? e}\n`);
    process.exitCode = 2;
  }
});
