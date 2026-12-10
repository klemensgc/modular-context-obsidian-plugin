// Testy samego daemona: bundluje src/*.test.ts, src/core/*.test.ts, src/hooks/*.test.ts, src/hook-shim/*.test.ts, src/remote/*.test.ts, src/remote-page/*.test.ts, src/secrets/*.test.ts, src/mo/*.test.ts, src/multiplayer/*.test.ts, src/telemetry/*.test.ts, src/agent-ops/*.test.ts, src/agent-cli/*.test.ts, src/agent-link/*.test.ts, src/ask-link/*.test.ts
// oraz ../shared/src/{dock,terminal}/*.test.ts esbuildem (konfiguracja DOCKD_BUILD z esbuild.config.mjs — te same
// loadery i wtyczki co bundel demona) i uruchamia każdy plik przez osobny node --test z limitem czasu na plik
// (FILE_TIMEOUT_S, domyślnie 120 s; zawieszony plik = porażka z nazwą); potem scripts/t-agent-e2e.mjs (test od końca
// do końca polecenia `modularos`; kod 77 = NOT_RUN poza macOS, pominięty z komunikatem), potem hooks/test-dock-hook.py
// i hooks/test-install-dock-hooks.py (kod wyjścia: pierwszy niezerowy), o ile python3 jest użyteczny
// (pythonUsable(): na czystym macOS /usr/bin/python3 to zaślepka Command Line Tools, która przy pierwszym
// użyciu otwiera okno instalacji — wtedy testy Pythona są pomijane z komunikatem, nie liczone jako błąd).
// Najpierw bundel CLI (src/main.ts → <temp>/dockd.cjs, jak esbuild.config.mjs) i obok niego shim hooków
// <temp>/dock-hook.cjs (ten sam tekst co osadzony `mc:dock-hook-shim`, jak dist/ — spec D5 v2 §6.4):
// dzieci dostają ścieżkę bundla w MC_DOCKD_BUNDLE (test integracyjny dockd.integration.test.ts uruchamia
// go jako proces; testy shima i E2E `hooks install` biorą `dock-hook.cjs` z tego samego katalogu),
// katalog pakietu w MC_DAEMON_ROOT, a ścieżkę użytecznego python3 w MC_TEST_PYTHON3 (pusty = nieużyteczny).
// MC_TEST_TIMING=skip pomija testy czasowe z scripts/timing-tests.mjs, MC_TEST_TIMING=only uruchamia wyłącznie je
// (bez testów Pythona); bez tej zmiennej biegnie wszystko.
import { build } from 'esbuild';
import { accessSync, constants, existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { availableParallelism, tmpdir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawn, spawnSync } from 'node:child_process';
import { DOCKD_BUILD, shimText } from '../esbuild.config.mjs';
import { TIMING_TESTS } from './timing-tests.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const dirs = [join(root, 'src'), join(root, 'src/core'), join(root, 'src/hooks'), join(root, 'src/hook-shim'), join(root, 'src/remote'), join(root, 'src/remote-page'),
  join(root, 'src/secrets'), join(root, 'src/mo'), join(root, 'src/multiplayer'), join(root, 'src/telemetry'), join(root, 'src/agent-ops'), join(root, 'src/agent-cli'), join(root, 'src/agent-link'), join(root, 'src/ask-link'),
  join(root, '../shared/src/dock'), join(root, '../shared/src/terminal')];
const sources = dirs.filter((d) => existsSync(d)).flatMap((d) => readdirSync(d).filter((f) => f.endsWith('.test.ts')).map((f) => join(d, f)));

/** Tryb testów czasowych: '' = wszystkie testy, 'skip' = bez nich, 'only' = tylko one. Filtr to dokładne nazwy
 *  testów (--test-skip-pattern / --test-name-pattern, Node ≥ 22.1); treść testów się nie zmienia. */
const TIMING = process.env.MC_TEST_TIMING ?? '';
if (!['', 'skip', 'only'].includes(TIMING)) {
  console.error(`[test] MC_TEST_TIMING="${TIMING}": expected skip or only`);
  process.exit(2);
}
if (TIMING) {
  const [major, minor] = process.versions.node.split('.').map(Number);
  if (major < 22 || (major === 22 && minor < 1)) {
    console.error(`[test] MC_TEST_TIMING needs Node 22.1 or newer (name filters), this is ${process.versions.node}`);
    process.exit(2);
  }
  // Każdy wpis trafia w jeden plik i jego tekst zawiera dokładną nazwę testu: filtr bez trafienia nic by nie
  // przeniósł (node --test liczy wtedy sam plik jako jeden zielony test), więc nieaktualna lista = błąd.
  for (const t of TIMING_TESTS) {
    const hits = sources.filter((s) => s.endsWith(`/${t.file}`));
    if (hits.length !== 1) {
      console.error(`[test] timing-tests.mjs: ${t.file} matches ${hits.length} test files, expected exactly one`);
      process.exit(2);
    }
    if (!readFileSync(hits[0], 'utf8').includes(t.name)) {
      console.error(`[test] timing-tests.mjs: no test named "${t.name}" in ${t.file}: update the list`);
      process.exit(2);
    }
  }
}
const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
/** Argumenty filtra nazw dla jednego pliku źródłowego; pusta tablica = plik bez testów czasowych albo tryb pełny. */
function timingArgs(source) {
  if (!TIMING) return [];
  const flag = TIMING === 'skip' ? '--test-skip-pattern' : '--test-name-pattern';
  return TIMING_TESTS.filter((t) => source.endsWith(`/${t.file}`)).map((t) => `${flag}=^${escapeRe(t.name)}$`);
}
const selected = TIMING === 'only' ? sources.filter((s) => timingArgs(s).length > 0) : sources;

/** python3 z PATH (pierwszy wykonywalny plik, jak execvp), gdy można go uruchomić bez okna instalacji CLT:
 *  inny niż /usr/bin/python3, albo /usr/bin/python3 przy zainstalowanych narzędziach (`xcode-select -p` → 0).
 *  Zaślepka istnieje tylko na macOS, więc na innych systemach /usr/bin/python3 jest zwykłym interpreterem. */
function pythonUsable() {
  const found = (process.env.PATH ?? '').split(delimiter).filter(Boolean).map((d) => join(d, 'python3')).find((p) => {
    try { accessSync(p, constants.X_OK); return statSync(p).isFile(); } catch { return false; }
  });
  if (!found) return { path: null, reason: 'brak python3 w PATH' };
  if (found !== '/usr/bin/python3' || process.platform !== 'darwin') return { path: found, reason: '' };
  const xcode = spawnSync('/usr/bin/xcode-select', ['-p'], { stdio: 'ignore', timeout: 5000 });
  return xcode.status === 0 ? { path: found, reason: '' }
    : { path: null, reason: '/usr/bin/python3 to zaślepka Command Line Tools (xcode-select -p ≠ 0)' };
}

/** Limit czasu na jeden plik testowy (s): plik, który go przekroczy, jest zabijany (cała grupa procesów) i liczony
 *  jako porażka z nazwą — zawieszony plik nie wstrzymuje całego przebiegu. MC_TEST_FILE_TIMEOUT_S zmienia limit. */
const FILE_TIMEOUT_S = Number(process.env.MC_TEST_FILE_TIMEOUT_S) > 0 ? Number(process.env.MC_TEST_FILE_TIMEOUT_S) : 120;
const KEYS = ['tests', 'suites', 'pass', 'fail', 'cancelled', 'skipped', 'todo'];

/** Każdy plik w osobnym `node --test` (reporter spec, własna grupa procesów), najwyżej `availableParallelism() - 1`
 *  naraz, jak domyślny runner. Wyjście pliku drukowane w całości po jego końcu (bez przeplatania), na końcu suma
 *  w formacie reportera spec („ℹ tests N”…), którą czyta make-app.sh. `files`: { path, args } (args = filtr nazw
 *  node --test). Wynik: 0 albo 1. */
async function runFiles(files, env) {
  const total = Object.fromEntries(KEYS.map((k) => [k, 0]));
  const failedFiles = [];
  const started = Date.now();
  const queue = [...files];
  const children = new Set();
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, () => { for (const c of children) killGroup(c, 'SIGKILL'); process.exit(1); });
  }
  const runOne = ({ path: file, args }) => new Promise((done) => {
    const child = spawn(process.execPath, ['--test', '--test-reporter=spec', ...args, file],
      { env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    children.add(child);
    let out = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    let timedOut = false;
    const timer = setTimeout(() => {
      timedOut = true;
      killGroup(child, 'SIGTERM');
      setTimeout(() => killGroup(child, 'SIGKILL'), 5000).unref();
    }, FILE_TIMEOUT_S * 1000);
    child.on('close', (code, signal) => {
      clearTimeout(timer);
      children.delete(child);
      const counts = Object.fromEntries(KEYS.map((k) => {
        const m = [...out.matchAll(new RegExp(`^ℹ ${k} (\\d+)$`, 'gm'))].pop();
        return [k, m ? Number(m[1]) : 0];
      }));
      const name = file.split('/').pop();
      process.stdout.write(out.endsWith('\n') || out === '' ? out : `${out}\n`);
      let bad = code !== 0;
      if (timedOut) {
        process.stdout.write(`✖ ${name}: no result within ${FILE_TIMEOUT_S} s, stopped (counted as a failure)\n`);
        counts.tests += 1; counts.fail += 1; bad = true;
      } else if (code !== 0 && counts.fail === 0 && counts.cancelled === 0) {
        process.stdout.write(`✖ ${name}: exited with ${signal ?? `code ${code}`} (counted as a failure)\n`);
        counts.tests += 1; counts.fail += 1;
      }
      if (bad) failedFiles.push(name);
      for (const k of KEYS) total[k] += counts[k];
      done();
    });
  });
  const worker = async () => { while (queue.length) await runOne(queue.shift()); };
  const width = Math.max(1, Math.min(files.length, availableParallelism() - 1));
  await Promise.all(Array.from({ length: width }, worker));
  process.stdout.write('\n');
  if (failedFiles.length) process.stdout.write(`✖ failing files: ${failedFiles.join(', ')}\n`);
  process.stdout.write(`ℹ files ${files.length}\n`);
  for (const k of KEYS) process.stdout.write(`ℹ ${k} ${total[k]}\n`);
  process.stdout.write(`ℹ duration_ms ${Date.now() - started}\n`);
  return failedFiles.length || total.fail || total.cancelled ? 1 : 0;
}

function killGroup(child, signal) {
  try { process.kill(-child.pid, signal); } catch { try { child.kill(signal); } catch { /* już nie żyje */ } }
}

const python = pythonUsable();
const temp = mkdtempSync(join(tmpdir(), 'mc-daemon-'));
try {
  const bundle = join(temp, 'dockd.cjs');
  await build({ ...DOCKD_BUILD, outfile: bundle });
  writeFileSync(join(temp, 'dock-hook.cjs'), await shimText());
  const files = [];
  for (const [i, source] of sources.entries()) {
    if (!selected.includes(source)) continue;
    const output = join(temp, `${i}-${source.split('/').pop().replace('.ts', '.cjs')}`);
    await build({ ...DOCKD_BUILD, entryPoints: [source], outfile: output });
    files.push({ path: output, args: timingArgs(source) });
  }
  const code = await runFiles(files, { ...process.env, MC_DOCKD_BUNDLE: bundle, MC_DAEMON_ROOT: root, MC_TEST_PYTHON3: python.path ?? '' });
  {
    rmSync(temp, { recursive: true, force: true });
    // Po testach TS: test od końca do końca polecenia `modularos` (scripts/t-agent-e2e.mjs, własny katalog tymczasowy,
    // kod 77 = NOT_RUN poza macOS, nie liczony jako błąd), potem testy klienta hooków i instalatora (python3,
    // biblioteka standardowa), po kolei.
    const scripts = TIMING !== 'only' ? [{ bin: process.execPath, file: 'scripts/t-agent-e2e.mjs', notRun: 77 }] : [];
    if (python.path && TIMING !== 'only') scripts.push({ bin: python.path, file: 'hooks/test-dock-hook.py' }, { bin: python.path, file: 'hooks/test-install-dock-hooks.py' });
    if (!python.path) console.error(`[test] pominięto testy Pythona (hooks/test-*.py): ${python.reason}`);
    const codes = [code ?? 1];
    const next = () => {
      const script = scripts.shift();
      if (!script) { process.exitCode = codes.every((c) => c === 0) ? 0 : (codes.find((c) => c !== 0) || 1); return; }
      const child = spawn(script.bin, [join(root, script.file)], { stdio: 'inherit' });
      child.on('error', () => { codes.push(1); next(); });
      child.on('exit', (exitCode) => {
        if (script.notRun !== undefined && exitCode === script.notRun) console.error(`[test] ${script.file}: NOT_RUN`);
        else codes.push(exitCode ?? 1);
        next();
      });
    };
    next();
  }
} catch (error) {
  rmSync(temp, { recursive: true, force: true });
  throw error;
}
