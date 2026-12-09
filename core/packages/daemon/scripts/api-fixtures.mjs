// WP1-A5 (K0-16a): pliki wzorcowe odpowiedzi HTTP demona dla aplikacji — `src/hooks/fixtures/api-*.json`.
// Aplikacja (ekranik WP2-16, ekran „Stan”) czyta je tak, jak WP2-06 czyta `install-*`/`status-*`/`config-get`:
//   api-health.json         GET /api/health
//   api-health-probe.json   GET /api/health?probe=1  (nagłówek X-MC-Dock: 1, bez Origin — sonda `dockd doctor`)
//   api-capabilities.json   GET /api/capabilities
//   api-agents.json         GET /api/agents?monitor=1 (monitor=1: odczyt bez odnawiania obecności widza)
//
// Uruchamianie ręczne (NIE w `npm run test:daemon`), z katalogu packages/daemon po `npm run build`:
//   node scripts/api-fixtures.mjs [--bundle <ścieżka dockd.cjs>]   (domyślnie dist/dockd.cjs)
// Skrypt uruchamia prawdziwy bundel w piaskownicy, pobiera cztery trasy, normalizuje pola zmienne i przepisuje
// pliki. Dwa przebiegi dają identyczne bajty. Test `src/core/api-fixtures.test.ts` woła `captureApiFixtures`
// z bundlem testów (MC_DOCKD_BUNDLE) i porównuje ZESTAW KLUCZY i TYPY wartości z plikami (nie bajty).
//
// Piaskownica (K0-37, K0-40b): HOME = /private/tmp/mo-A5-<pid>/ (krótka ścieżka: sun_path gniazda ≤ 103 B),
// MC_DOCK_DIR = <HOME>/.modular-context/dock, wolny port od systemu (nigdy 47823), MC_DOCK_NOTIFY=0 (bez banerów),
// MC_DOCK_SYNC_TRIPWIRE=1, MC_DOCK_OFFLINE=1 (K0-39a, WP1-A6), TMPDIR w piaskownicy. Wszystkie binarki jawnie w settings.json piaskownicy, więc
// wynik nie zależy od /opt/homebrew tego Maca: atrapa `claude` (wersja, --help z flagami zadań, `auth status`,
// pusty feed `agents`; każde inne wywołanie, w tym `claude -p`, kończy się kodem 1 i trafia do calls.log),
// atrapa `whisper-cli` + syntetyczny model (transcriptionWav = true), brak ffmpeg i codex, `nodePath` w piaskownicy.
// `seeded:false` = sędzia i nudge wyłączone (żadnego `claude -p`). TZ=UTC (slot przypomnienia = data UTC). PATH = <HOME>/bin:/usr/bin:/bin, bez /usr/sbin:
// `ioreg` (bezczynność właściciela) jest niedostępny, więc `owner.idleMs` = null niezależnie od klawiatury tego Maca. Magazyn rutyn zasiany dwiema rutynami ręcznymi
// i jedną z przypomnieniem dziennym 00:00 (zaległe przez cały dzień) oraz jedną propozycją, żeby liczby `routines`
// w /api/health i /api/agents (W12: open, due ↔ sloty) nie były samymi zerami.
// Bez sieci: `MC_DOCK_OFFLINE=1` (K0-39a, WP1-A6) wyłącza monitor połączenia demona (`connection.ts`: bez HEAD
// https://api.anthropic.com/, `net.online` = null + `net.reason` = "offline-flag" w /api/agents i /api/health).
// `--require <HOME>/no-net.cjs` zostaje jako licznik i zapas: każde `http(s).request|get` do hosta spoza pętli
// zwrotnej idzie na 127.0.0.1:9 (odmowa lokalnie, bez DNS), a nazwa hosta trafia do net.log — przy fladze oczekiwane
// zero wpisów (`main` i test przerywają przy pierwszym). Bundel się nie zmienia.
//
// Normalizacja (deterministyczna, typy JSON zachowane — dekodery aplikacji czytają liczby jako liczby):
//   ścieżki piaskownicy → /HOME (jak pozostałe pliki wzorcowe), node demona → <node>;
//   serverInstanceId, instanceId, build, daemon.version, dockdSHA256 → "<…>";
//   pid → 4242, port → 47900, now → T0 + 1000, *At (liczby) → T0, uptimeMs i lastSuccessAgeMs → 1000,
//   data slotu w `routines.due` (`rt_…:RRRR-MM-DD`) → data T0; `net.checkedAt` = 0 (tryb offline: nic nie sprawdzano)
//   też → T0 jak każde `*At` — plik zachowuje wartość sprzed K0-39a (`DaemonJSONTests` w ekranik czyta T0);
//   T0 = 2026-01-01T00:00:00Z. Po normalizacji `leaks` (wołane w `captureApiFixtures`) odrzuca wynik z /Users/, katalogiem tymczasowym,
//   żywym pid/portem, tokenem host.token, imieniem właściciela albo treścią rutyn.
import { spawn } from 'node:child_process';
import { chmod, mkdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { createServer } from 'node:net';
import { homedir, tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

export const PACKAGE_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
export const FIXTURES_DIR = join(PACKAGE_ROOT, 'src/hooks/fixtures');
export const REFRESH_HINT = 'odśwież: node scripts/api-fixtures.mjs (w packages/daemon, po npm run build)';

/** Pliki wzorcowe: nazwa (bez `.json`), trasa i nagłówki żądania. */
export const API_FIXTURES = [
  { name: 'api-health', path: '/api/health', headers: {} },
  { name: 'api-health-probe', path: '/api/health?probe=1', headers: { 'X-MC-Dock': '1' } },
  { name: 'api-capabilities', path: '/api/capabilities', headers: {} },
  { name: 'api-agents', path: '/api/agents?monitor=1', headers: {} },
];

/** Stałe normalizacji. */
export const T0 = Date.UTC(2026, 0, 1);
export const FIXED = { pid: 4242, port: 47900, now: T0 + 1000, at: T0, uptimeMs: 1000, lastSuccessAgeMs: 1000 };
const STRING_FIELDS = { serverInstanceId: '<serverInstanceId>', instanceId: '<instanceId>', build: '<build>', dockdSHA256: '<sha256>' };

/** Dane piaskownicy, które nie mogą przeciec do plików (sprawdza `leaks` i test). */
export const SANDBOX = {
  ownerName: 'Zażółć Wzorcowa',
  claudeVersion: '2.1.310',
  routines: [
    { id: 'rt_a5a5a5a5a501', title: 'Wzorcowa rutyna QX1', template: 'Uruchom testy jednostkowe projektu i podsumuj wynik' },
    { id: 'rt_a5a5a5a5a502', title: 'Wzorcowa rutyna QX2', template: 'Przejrzyj otwarte zmiany w repozytorium i wypisz ryzyka' },
    { id: 'rt_a5a5a5a5a503', title: 'Wzorcowa rutyna QX3', template: 'Sprawdz kolejke zgloszen i oznacz pilne', reminder: { cadence: 'daily', time: '00:00' } },
  ],
  proposal: { id: 'rp_a5a5a5a5a501', title: 'Wzorcowa propozycja PZ3', template: 'Zaktualizuj dziennik zmian po ostatnich commitach' },
  projectId: 'p_a5a5a5a5',
  /** Wywołania atrapy `claude` dozwolone w przebiegu (sonda wersji, flagi, logowanie, feed agentów). */
  allowedClaudeCalls: ['--version', '--help', 'auth status', 'agents --json --all', 'agents --json'],
};

const OWNER_PORT = 47823;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** Wolny port od systemu (listen(0)); nigdy port demona właściciela. */
async function freePort() {
  for (let i = 0; i < 20; i++) {
    const s = createServer();
    await new Promise((r) => s.listen(0, '127.0.0.1', r));
    const port = s.address().port;
    await new Promise((r) => s.close(r));
    if (port !== OWNER_PORT) return port;
  }
  throw new Error('api-fixtures: brak wolnego portu po 20 próbach');
}

const CLAUDE_ATRAPA = [
  '#!/bin/sh',
  'echo "$*" >> "${0%/*}/calls.log"',
  'case "$1" in',
  `  --version) echo "${SANDBOX.claudeVersion} (Claude Code)" ;;`,
  '  --help) printf "%s\\n" "Usage: claude [options]" "Options:" "  --input-format <format>" "  --permission-prompt-tool <tool>" \\',
  '      "  --session-id <uuid>" "  -n, --name <name>" "  --append-system-prompt <prompt>" "  -h, --help  Display help" ;;',
  '  auth) echo \'{"loggedIn": true}\' ;;',
  '  agents) echo "[]" ;;',
  '  *) exit 1 ;;',
  'esac',
  '',
].join('\n');

const NO_NET = `// Piaskownica api-fixtures (WP1-A5; od WP1-A6 licznik i zapas przy MC_DOCK_OFFLINE=1): żądania http(s) do hostów spoza pętli zwrotnej → 127.0.0.1:9, host do net.log.
'use strict';
const fs = require('node:fs');
const LOG = process.env.MC_API_FIXTURES_NET_LOG;
const LOOP = /^(localhost|127(?:\\.\\d{1,3}){3}|::1|\\[::1\\])$/i;
function hostOf(a) {
  if (typeof a === 'string') { try { return new URL(a).hostname; } catch { return null; } }
  if (a instanceof URL) return a.hostname;
  if (a && typeof a === 'object') return a.hostname || a.host || 'localhost';
  return null;
}
for (const mod of [require('node:http'), require('node:https')]) {
  for (const name of ['request', 'get']) {
    const orig = mod[name];
    mod[name] = function guarded(...args) {
      const host = hostOf(args[0]) ?? (args[1] && typeof args[1] === 'object' ? hostOf(args[1]) : null);
      if (host && !LOOP.test(host)) {
        try { if (LOG) fs.appendFileSync(LOG, host + '\\n'); } catch {}
        const proto = mod === require('node:https') ? 'https:' : 'http:';
        if (typeof args[0] === 'string' || args[0] instanceof URL) args[0] = new URL(proto + '//127.0.0.1:9/');
        else args[0] = { ...args[0], host: '127.0.0.1', hostname: '127.0.0.1', port: 9 };
        if (args[1] && typeof args[1] === 'object' && !(args[1] instanceof URL)) args[1] = { ...args[1], host: '127.0.0.1', hostname: '127.0.0.1', port: 9 };
      }
      return orig.apply(this, args);
    };
  }
}
`;

/** Katalog piaskownicy z plikami wejściowymi demona. */
async function prepareSandbox(box) {
  const dock = join(box, '.modular-context', 'dock');
  const bin = join(box, 'bin');
  await mkdir(dock, { recursive: true, mode: 0o700 });
  await mkdir(bin, { recursive: true });
  await mkdir(join(box, 'tmp'), { recursive: true });
  await mkdir(join(box, '.cache', 'whisper'), { recursive: true });
  const proj = join(box, 'projekt');
  await mkdir(proj, { recursive: true });
  const claude = join(bin, 'claude');
  await writeFile(claude, CLAUDE_ATRAPA);
  await chmod(claude, 0o755);
  // Atrapa whisper-cli (nigdy nie uruchamiana: GET-y nie transkrybują) + model pod HOME: transcriptionWav = fakt o plikach.
  const whisper = join(bin, 'whisper-cli');
  await writeFile(whisper, '#!/bin/sh\nexit 99\n');
  await chmod(whisper, 0o755);
  await writeFile(join(box, '.cache', 'whisper', 'ggml-large-v3-turbo.bin'), 'synthetic model');
  const guard = join(box, 'no-net.cjs');
  await writeFile(guard, NO_NET);
  await writeFile(join(dock, 'settings.json'), JSON.stringify({
    version: 1, seeded: false, owner: { name: SANDBOX.ownerName }, language: 'pl',
    voice: { backend: 'auto', appleServerConsent: false }, routines: { enabled: true },
    bins: { claude, codex: join(bin, 'brak-codex'), whisper, ffmpeg: join(bin, 'brak-ffmpeg') },
    nodePath: join(bin, 'node'),
  }, null, 2), { mode: 0o600 });
  // Magazyn rutyn v1 (routine-store.ts `sanitizeFile`): dwie rutyny ręczne, jedna z przypomnieniem dziennym 00:00
  // utworzona przed dzisiejszym slotem (zaległa cały dzień, `routine-schedule.ts` `windowOn`) z `notified.slot` = dziś
  // (UTC) — bez tego demon woła `markNotified` także bez notifiera i `rev` rośnie w chwili zależnej od zegara —
  // oraz jedna otwarta propozycja (createdAt = teraz, TTL 14 dni). Treść nie wychodzi w żadnej z tras.
  const created = T0 - 86_400_000;
  const now = Date.now();
  const today = new Date(now).toISOString().slice(0, 10);
  const routine = (r) => ({
    id: r.id, title: r.title, projectId: SANDBOX.projectId, root: proj, projectLabel: 'projekt', template: r.template,
    placeholders: [], mode: 'default', trigger: r.reminder ? 'reminder' : 'manual', reminder: r.reminder ?? null, enabled: true,
    createdAt: created, updatedAt: created, from: { kind: 'manual', evidence: [], textFps: [] }, runs: { count: 0 },
    ...(r.reminder ? { notified: { slot: today } } : {}),
  });
  const p = SANDBOX.proposal;
  await writeFile(join(dock, 'routines.json'), JSON.stringify({
    version: 1, rev: 3, routines: SANDBOX.routines.map(routine),
    proposals: [{ id: p.id, title: p.title, projectId: SANDBOX.projectId, root: proj, projectLabel: 'projekt', template: p.template,
      placeholders: [], mode: 'default', trigger: 'manual', reminder: null, reason: 'powtarzalne polecenie', createdAt: now - 60_000,
      evidence: { count: 4, days: 3, first: now - 3 * 86_400_000, last: now - 60_000, ns: [1, 2, 3, 4], textFps: ['a5a5a5a5a5a5'], samples: ['próbka'] } }],
    dismissed: [], excluded: [],
  }, null, 2), { mode: 0o600 });
  return { dock, bin, guard };
}

async function getJson(port, path, headers = {}) {
  try {
    const r = await fetch(`http://127.0.0.1:${port}${path}`, { headers });
    return r.ok ? await r.json() : null;
  } catch { return null; }
}

async function until(check, ms, what, out) {
  const end = Date.now() + ms;
  for (;;) {
    const v = await check();
    if (v) return v;
    if (Date.now() > end) throw new Error(`api-fixtures: ${what} — brak w ${ms} ms\n${out()}`);
    await sleep(50);
  }
}

/** Ścieżka zapisana w pliku → zamiennik (dłuższe najpierw, żeby `/private/tmp/x` nie zostało jako `/private/HOME`). */
function replacements(ctx) {
  const pairs = [];
  for (const b of ctx.boxes) pairs.push([b, '/HOME']);
  for (const n of ctx.nodes) pairs.push([n, '<node>']);
  return pairs.filter(([from]) => from && from !== '/').sort((a, b) => b[0].length - a[0].length);
}

const SLOT_DAY = new Date(T0).toISOString().slice(0, 10);

function normalizeString(s, key, parentKey, ctx) {
  if (key && key in STRING_FIELDS) return STRING_FIELDS[key];
  if (key === 'version' && parentKey === 'daemon') return '<version>';
  if (parentKey === 'due' && /^rt_[0-9a-f]{12}:\d{4}-\d{2}-\d{2}$/.test(s)) return `${s.slice(0, 15)}:${SLOT_DAY}`;
  let out = s;
  for (const [from, to] of ctx.pairs) out = out.split(from).join(to);
  return out;
}

function normalizeNumber(n, key) {
  if (key === 'pid') return FIXED.pid;
  if (key === 'port') return FIXED.port;
  if (key === 'now') return FIXED.now;
  if (key === 'uptimeMs') return FIXED.uptimeMs;
  if (key === 'lastSuccessAgeMs') return FIXED.lastSuccessAgeMs;
  if (key && /At$/.test(key)) return FIXED.at;
  return n;
}

/** Normalizacja dokumentu (głęboka, kolejność kluczy bez zmian, typy JSON zachowane). */
export function normalizeApi(value, ctx, key = null, parentKey = null) {
  const c = ctx.pairs ? ctx : { ...ctx, pairs: replacements(ctx) };
  if (Array.isArray(value)) return value.map((v) => normalizeApi(v, c, null, key));
  if (value && typeof value === 'object') {
    const out = {};
    for (const [k, v] of Object.entries(value)) out[k] = normalizeApi(v, c, k, key);
    return out;
  }
  if (typeof value === 'string') return normalizeString(value, key, parentKey, c);
  if (typeof value === 'number') return normalizeNumber(value, key);
  return value;
}

/** Problemy w znormalizowanym tekście (pusta lista = czysto). `ctx`: boxes, nodes, pid, port, token. */
export function leaks(text, ctx) {
  const found = [];
  const needles = [
    ...ctx.boxes, ...ctx.nodes, '/Users/', '/private/', '/var/folders/', '/tmp/', homedir() !== '/' ? homedir() : null, tmpdir(),
    ctx.token, SANDBOX.ownerName, 'Zażółć', SANDBOX.proposal.title, SANDBOX.proposal.template, 'próbka', 'powtarzalne polecenie',
    ...SANDBOX.routines.flatMap((r) => [r.title, r.template]),
  ].filter((s) => typeof s === 'string' && s.length > 1);
  for (const s of needles) if (text.includes(s)) found.push(`zawiera ${JSON.stringify(s)}`);
  // Liczby sprawdzane tylko w polach pid/port (każda głębokość): inne stałe odpowiedzi (np. 4000, 20000) mogą
  // przypadkiem równać się żywemu pidowi. Wartość równa stałej normalizacji nie jest wyciekiem.
  const walk = (v, path, key) => {
    if (Array.isArray(v)) v.forEach((x, i) => walk(x, `${path}[${i}]`, key));
    else if (v && typeof v === 'object') for (const [k, x] of Object.entries(v)) walk(x, path ? `${path}.${k}` : k, k);
    else if (typeof v === 'number' && key && /pid|port/i.test(key)) {
      if (v === ctx.pid && v !== FIXED.pid && v !== FIXED.port) found.push(`${path} = żywy pid`);
      else if (v === ctx.port && v !== FIXED.pid && v !== FIXED.port) found.push(`${path} = żywy port`);
    }
  };
  walk(JSON.parse(text), '', null);
  if (/[0-9a-f]{32,}/i.test(text)) found.push('ciąg szesnastkowy ≥ 32 znaków (token albo suma)');
  return found;
}

/** Uruchamia `bundle` w piaskownicy `base` (tworzy, na końcu usuwa), zwraca znormalizowane dokumenty i teksty
 *  plików oraz fakty z przebiegu (żywy pid/port, wywołania atrapy `claude`, zablokowane hosty, log demona). */
export async function captureApiFixtures({ bundle, base, timeoutMs = 20_000 }) {
  if (!bundle || !existsSync(bundle)) throw new Error(`api-fixtures: brak bundla ${bundle} — zbuduj: npm --workspace packages/daemon run build`);
  if (!base) throw new Error('api-fixtures: brak katalogu piaskownicy');
  await rm(base, { recursive: true, force: true });
  await mkdir(base, { recursive: true, mode: 0o700 });
  let child = null;
  try {
    const { dock, bin, guard } = await prepareSandbox(base);
    const port = await freePort();
    const netLog = join(base, 'net.log');
    const env = {
      PATH: `${bin}:/usr/bin:/bin`, HOME: base, MC_DOCK_DIR: dock, MC_DOCK_PORT: String(port), MC_DOCK_SYNC_TRIPWIRE: '1',
      MC_DOCK_NOTIFY: '0', MC_DOCK_OFFLINE: '1', LANG: 'en_US.UTF-8', TZ: 'UTC', TMPDIR: join(base, 'tmp'), MC_API_FIXTURES_NET_LOG: netLog,
    };
    child = spawn(process.execPath, ['--require', guard, bundle, 'run'], { env, cwd: base, stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    child.stdout.on('data', (c) => { out += c; });
    child.stderr.on('data', (c) => { out += c; });
    const exited = new Promise((r) => child.on('exit', (code, signal) => r({ code, signal })));
    const tail = () => `--- wyjście demona ---\n${out.slice(-2000)}`;
    // Gotowość: demon (`mode: daemon`, sonda wersji atrapy), feed agentów, `auth status` i `claude --help` w pamięci
    // (inaczej sonda dokłada `claudeAgents.check`, a `loggedIn`/`claudeFlags.missing` bywają `null` — kształt zależałby
    // od chwili), monitor połączenia w trybie offline (`net.reason` = "offline-flag" w /api/agents i /api/health;
    // K0-39a — bez flagi demon wysłałby HEAD, a `net.checkedAt` zależałby od chwili).
    await until(async () => { const h = await getJson(port, '/api/health'); return h?.mode === 'daemon' && h?.claude?.version === SANDBOX.claudeVersion; },
      timeoutMs, 'health (mode daemon, claude.version z atrapy)', tail);
    await until(async () => { const p = await getJson(port, '/api/health?probe=1', { 'X-MC-Dock': '1' });
      return p?.probe?.claudeAgents?.ok === true && p?.probe?.claude?.loggedIn === true && Array.isArray(p?.probe?.claudeFlags?.missing); },
      timeoutMs, 'sonda (claudeAgents.ok, claude.loggedIn, claudeFlags.missing)', tail);
    await until(async () => (await getJson(port, '/api/agents?monitor=1'))?.net?.reason === 'offline-flag'
      && (await getJson(port, '/api/health'))?.net?.reason === 'offline-flag', timeoutMs, 'tryb offline monitora połączenia (net.reason)', tail);
    const token = (await readFile(join(dock, 'host.token'), 'utf8')).trim();
    const raw = {};
    for (const f of API_FIXTURES) {
      const doc = await getJson(port, f.path, f.headers);
      if (!doc) throw new Error(`api-fixtures: ${f.path} nie odpowiedział 200 z JSON\n${tail()}`);
      raw[f.name] = doc;
    }
    const pid = child.pid;
    child.kill('SIGTERM');
    let timer;
    const exit = await Promise.race([exited, new Promise((r) => { timer = setTimeout(() => r(null), 5000); })]);
    clearTimeout(timer);
    if (!exit) child.kill('SIGKILL');
    const read = async (p) => { try { return await readFile(p, 'utf8'); } catch { return ''; } };
    const calls = (await read(join(bin, 'calls.log'))).split('\n').filter(Boolean);
    const blocked = (await read(netLog)).split('\n').filter(Boolean);
    const log = await read(join(dock, 'dockd.log'));
    const ctx = {
      boxes: [...new Set([base, await realpath(base), base.replace(/^\/private\//, '/')])],
      nodes: [...new Set([process.execPath, await realpath(process.execPath)])],
      pid, port, token,
    };
    const docs = {};
    const texts = {};
    const problems = [];
    for (const f of API_FIXTURES) {
      docs[f.name] = normalizeApi(raw[f.name], ctx);
      texts[f.name] = JSON.stringify(docs[f.name], null, 2) + '\n';
      for (const p of leaks(texts[f.name], ctx)) problems.push(`${f.name}: ${p}`);
    }
    if (problems.length) throw new Error(`api-fixtures: normalizacja niepełna:\n  ${problems.join('\n  ')}`);
    return { docs, texts, raw, live: { pid, port, token }, calls, blocked, log, exit };
  } finally {
    if (child && child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
    await rm(base, { recursive: true, force: true });
  }
}

async function main(argv) {
  let bundle = join(PACKAGE_ROOT, 'dist/dockd.cjs');
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--bundle' && argv[i + 1]) bundle = resolve(argv[++i]);
    else { console.error('użycie: node scripts/api-fixtures.mjs [--bundle <dockd.cjs>]'); return 2; }
  }
  const base = `/private/tmp/mo-A5-${process.pid}`;
  const r = await captureApiFixtures({ bundle, base });
  const bad = r.calls.filter((c) => !SANDBOX.allowedClaudeCalls.includes(c));
  if (bad.length) throw new Error(`api-fixtures: nieoczekiwane wywołania atrapy claude: ${bad.length}`);
  if (r.blocked.length) throw new Error(`api-fixtures: demon próbował sieci mimo MC_DOCK_OFFLINE=1 (${r.blocked.length} żądań, licznik no-net.cjs)`);
  await mkdir(FIXTURES_DIR, { recursive: true });
  for (const f of API_FIXTURES) {
    const file = join(FIXTURES_DIR, `${f.name}.json`);
    const before = existsSync(file) ? await readFile(file, 'utf8') : null;
    await writeFile(file, r.texts[f.name]);
    console.log(`[api-fixtures] ${f.name}.json ${before === null ? 'nowy' : before === r.texts[f.name] ? 'bez zmian' : 'zmieniony'}`);
  }
  console.log(`[api-fixtures] demon: kod ${r.exit?.code ?? 'SIGKILL'}; zablokowane żądania sieciowe: ${r.blocked.length}; wywołania atrapy claude: ${r.calls.length}`);
  return 0;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === resolve(process.argv[1])) {
  main(process.argv.slice(2)).then((code) => { process.exitCode = code; }, (e) => { console.error(e?.message ?? e); process.exitCode = 1; });
}
