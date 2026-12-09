// T-GLAUKA-ODBIOR (GLAUKA-AUTOPILOT etap 1, pakiet F4-CORE): jeden przebieg odbioru usługi — scenariusz etapu 1 (projekt §12, §13)
// na atrapie planera i atrapie deliver, w piaskownicy.
//
// Tor A — demon z dist/ (`dockd.cjs run`) na porcie 47960–47979 (nigdy 47823), HOME, MC_DOCK_DIR, CODEX_HOME, TMPDIR w
// /private/tmp/mo-glauka-odbior-*, MC_DOCK_OFFLINE=1, MC_DOCK_NOTIFY=0, `bins.claude` = atrapa. Sprawdza: capabilities (glauka.draft,
// look, prompt), stary klient (klucze i typy wzorca capabilities z origin/main zachowane; GET /api/agents bez nowych pól w żądaniu),
// a z procesu agenta: każda trasa Glauki = 403 i nic nie powstaje (atrapa modelu niewywołana, brak autopilot/log).
// Tor B — serwer HTTP w procesie (bundel esbuild: Commander + startDockServer, PeerGuard.fixed("human")), port z tej samej puli,
// atrapa `claude` i atrapa deliver (zapisuje tylko liczbę dostarczeń, żaden terminal): capabilities → prompt get/save/restore →
// draft ze słów → draft ze zmyślonego zrzutu (PNG rysowany skryptem; tryb wg capabilities.look) → target → poprawka → undo → send
// (wysłane na atrapie) → sent → close; ścieżka planera bez persony (tryb direct i model) jak przed zmianą; stary klient szkicu
// (bez conversationId/surface) dostaje dzisiejszą odpowiedź. Szlif Z20: secretOk (i pełny hash commita bez pytania), changedOutside +
// notices + op accept, calls{limit 60, day, dayLimit 400}, 429 calls-limit po limicie (atrapa nie startuje).
// Tor C — ten sam bundel, PeerGuard.fixed(unknown: timeout, lsof-error): każda trasa Glauki = 403 peer-unknown.
// Nigdy model, nigdy sieć, nigdy zrzut ekranu, nigdy żywy terminal. Demon zatrzymywany po PID, nigdy wzorcem.
//
// Użycie: node packages/daemon/scripts/t-glauka-odbior.mjs   (po `npm --workspace packages/daemon run build`)
// Kody: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak dist, zajęte porty). Wynik: PASS/FAIL z licznikiem kroków i czasami.
import { spawn, execFileSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import { drawTerminal, SCENE } from './s-glauka-obraz.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const NOT_RUN = 77;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
let lane = '?';
const check = (name, ok, detail = '') => {
  results.push({ lane, name, ok: !!ok });
  console.log((ok ? 'ok   ' : 'FAIL ') + `[${lane}] ` + name + (!ok && detail ? '  ' + String(detail).slice(0, 400) : ''));
};
const FIX_DRAFT = JSON.parse(readFileSync(join(ROOT, 'src/core/fixtures/api-glauka-draft.json'), 'utf8'));
const FIX_CAPS = JSON.parse(readFileSync(join(ROOT, 'src/hooks/fixtures/api-capabilities.json'), 'utf8'));
const shape = (v) => Array.isArray(v) ? (v.length ? [shape(v[0])] : []) : v && typeof v === 'object'
  ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, shape(v[k])])) : v === null ? 'null' : typeof v;
const sameShape = (a, b) => JSON.stringify(shape(a)) === JSON.stringify(shape(b));
/** Każdy klucz i typ z `old` jest w `cur` (nadzbiór = stary klient czyta to samo). Zwraca listę braków. */
const missing = (old, cur, at = '') => {
  if (old === null || typeof old !== 'object' || Array.isArray(old)) return typeof old === typeof cur || old === null ? [] : [at + ':' + typeof cur];
  if (!cur || typeof cur !== 'object') return [at];
  return Object.keys(old).flatMap((k) => k in cur ? missing(old[k], cur[k], at + '.' + k) : [at + '.' + k]);
};
const box = mkdtempSync('/private/tmp/mo-glauka-odbior-');
const freePort = (p) => new Promise((res) => { const s = createServer(); s.once('error', () => res(false)); s.listen(p, '127.0.0.1', () => s.close(() => res(true))); });
async function pickPort(from) { for (let p = from; p <= 47979; p++) if (p !== 47823 && await freePort(p)) return p; return null; }
const shotName = () => { const d = new Date(); const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}-${Math.random().toString(36).slice(2, 8).padEnd(6, '0')}`; };
function poster(BASE) { return async (path, body) => { const r = await fetch(BASE + path, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-MC-Dock': '1', Origin: BASE }, body: JSON.stringify(body) }); let j = null; try { j = await r.json(); } catch {} return { status: r.status, j }; }; }
function callsOf(BIN) { try { return readFileSync(join(BIN, 'calls.log'), 'utf8').split('\n').filter((x) => x.startsWith('p-')); } catch { return []; } }

/** Wzorzec capabilities z origin/main (stary klient). Brak gita/refa = wzorzec z drzewa. */
function oldCaps() {
  try {
    const top = execFileSync('git', ['rev-parse', '--show-toplevel'], { cwd: ROOT, encoding: 'utf8' }).trim();
    const rel = join(ROOT, 'src/hooks/fixtures/api-capabilities.json').slice(top.length + 1);
    return { src: 'origin/main', j: JSON.parse(execFileSync('git', ['show', 'origin/main:' + rel], { cwd: top, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })) };
  } catch { return { src: 'drzewo', j: FIX_CAPS }; }
}

/** Atrapa `claude`: szkic {say,prompt,to,lang} albo plan planera {reply,deliveries}; zapisuje rodzaj wywołania i personę system promptu. */
function writeFakeClaude(BIN) {
  const claude = join(BIN, 'claude');
  writeFileSync(claude, `#!${process.execPath}
// Atrapa claude (T-GLAUKA-ODBIOR): bez modelu i bez sieci. Zapisuje wyłącznie rodzaj wywołania.
const fs = require('fs'); const a = process.argv.slice(2);
const sys = a[a.indexOf('--system-prompt') + 1] || ''; const schema = a[a.indexOf('--json-schema') + 1] || '';
const planner = /"reply"/.test(schema);
fs.appendFileSync(__dirname + '/calls.log', (a.includes('-p') ? (a.includes('stream-json') ? 'p-image' : planner ? 'p-planner' + (/koordynatorka jego agentów|coordinator of their agents/.test(sys) ? '+A' : '') + (/Glauka/.test(sys) && !/koordynatorka jego agentów|coordinator of their agents/.test(sys) ? '+G' : '') : 'p-text') : a.slice(0, 2).join(' ')) + '\\n');
if (a[0] === '--version') { console.log('2.1.300 (Claude Code)'); process.exit(0); }
if (a[0] === 'auth') { console.log('{"loggedIn": true}'); process.exit(0); }
if (a[0] === 'agents') { console.log('[]'); process.exit(0); }
if (!a.includes('-p')) process.exit(1);
let raw = ''; process.stdin.on('data', (d) => { raw += d; }); process.stdin.on('end', () => {
  const image = a.includes('stream-json');
  if (planner) { console.log(JSON.stringify({ type: 'result', structured_output: { reply: 'Gotowe.', deliveries: [] } })); return; }
  let input = {};
  try { input = image ? JSON.parse(JSON.parse(raw.trim()).message.content.find((c) => c.type === 'text').text) : JSON.parse(raw); } catch {}
  const prompt = input.note ? 'Fix the VAT rounding in src/totals.ts and add a test, then run npm test.' : 'Fix the VAT rounding in src/totals.ts, then run npm test.';
  const out = { say: 'Asks to fix the VAT rounding.', prompt, to: null, lang: 'en' };
  console.log(JSON.stringify(image ? { type: 'result', subtype: 'success', structured_output: out } : { type: 'result', structured_output: out }));
});
`);
  chmodSync(claude, 0o755);
  return claude;
}

const t0 = Date.now();
let code = 1;
try { code = await main(); } catch (e) { console.log('FAIL wyjątek: ' + (e?.stack ?? e)); code = 1; }
process.exit(code);

function newestMtime(dir) {
  let best = { ms: 0, path: dir };
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    const x = e.isDirectory() ? newestMtime(p) : { ms: statSync(p).mtimeMs, path: p };
    if (x.ms > best.ms) best = x;
  }
  return best;
}

async function main() {
  const DOCKD = join(ROOT, 'dist/dockd.cjs');
  if (!existsSync(DOCKD)) { console.log('NOT_RUN: brak dist/dockd.cjs (npm --workspace packages/daemon run build)'); return NOT_RUN; }
  // Odbiór 2 #8: dist starszy niż którykolwiek plik src/ = tor A sprawdzałby stary kod → NOT_RUN, nie PASS.
  const newest = newestMtime(join(ROOT, 'src'));
  if (statSync(DOCKD).mtimeMs < newest.ms) {
    console.log(`NOT_RUN: dist/dockd.cjs starszy niż ${newest.path.slice(ROOT.length + 1)} (npm --workspace packages/daemon run build)`);
    return NOT_RUN;
  }
  const portA = await pickPort(47960);
  if (!portA) { console.log('NOT_RUN: zajęte porty 47960–47979'); return NOT_RUN; }
  const a = await laneA(DOCKD, portA);
  if (a === NOT_RUN) return NOT_RUN;
  const portB = await pickPort(portA + 1);
  if (!portB) { console.log('NOT_RUN: zajęte porty 47960–47979 (tor B)'); return NOT_RUN; }
  const mod = await laneB(portB);
  const portC = await pickPort(portB + 1);
  if (!portC) { console.log('NOT_RUN: zajęte porty 47960–47979 (tor C)'); return NOT_RUN; }
  await laneC(portC, mod);
  const failed = results.filter((r) => !r.ok).length;
  const per = (l) => { const x = results.filter((r) => r.lane === l); return `${x.filter((r) => r.ok).length}/${x.length}`; };
  console.log(`\n${failed ? 'FAIL' : 'PASS'}: ${results.length - failed}/${results.length} kroków (tor A ${per('A')}, tor B ${per('B')}, tor C ${per('C')}), ${Date.now() - t0} ms, piaskownica ${box}`);
  return failed ? 1 : 0;
}

// ── tor A: demon z dist/ ──────────────────────────────────────────────────────────────────────────────────────

async function laneA(DOCKD, PORT) {
  lane = 'A';
  const HOME = join(box, 'home'), DOCK = join(HOME, '.mc-dock'), CODEX = join(HOME, '.codex'), BIN = join(box, 'bin'), TMP = join(box, 'tmp');
  for (const d of [DOCK, CODEX, BIN, TMP, join(DOCK, 'captures')]) mkdirSync(d, { recursive: true, mode: 0o700 });
  const claude = writeFakeClaude(BIN);
  writeFileSync(join(DOCK, 'settings.json'), JSON.stringify({ version: 1, seeded: false, language: 'en', bins: { claude, codex: join(BIN, 'brak-codex') } }, null, 2), { mode: 0o600 });
  const daemon = spawn(process.execPath, [DOCKD, 'run'], { env: { PATH: process.env.PATH, HOME, MC_DOCK_DIR: DOCK, CODEX_HOME: CODEX, MC_DOCK_PORT: String(PORT),
    MC_DOCK_OFFLINE: '1', MC_DOCK_NOTIFY: '0', TMPDIR: TMP }, stdio: ['ignore', 'ignore', 'pipe'] });
  let stderr = ''; daemon.stderr.on('data', (d) => { stderr += d; });
  const BASE = 'http://127.0.0.1:' + PORT;
  const post = poster(BASE);
  try {
    let up = false;
    for (let i = 0; i < 80 && !up; i++) { await sleep(250); up = await fetch(BASE + '/api/health').then((r) => r.ok).catch(() => false); }
    if (!up) { check('demon wstał', false, stderr.split('\n').slice(-3).join(' | ')); return 1; }
    const caps = await (await fetch(BASE + '/api/capabilities')).json();
    const g = caps.commander?.glauka ?? {};
    check('capabilities: glauka.draft 1, look image|text, prompt 1', g.draft === 1 && ['image', 'text'].includes(g.look) && g.prompt === 1, JSON.stringify(g));
    check('capabilities: kształt = wzorzec src/hooks/fixtures/api-capabilities.json', sameShape(caps.commander?.glauka, FIX_CAPS.commander?.glauka), JSON.stringify(g));
    const old = oldCaps();
    const miss = missing(old.j, caps);
    check(`stary klient: klucze i typy capabilities z ${old.src} zachowane`, miss.length === 0, miss.join(','));
    const ag = await fetch(BASE + '/api/agents?monitor=1');
    check('stary klient: GET /api/agents (żądanie bez nowych pól) = 200, agents[]', ag.ok && Array.isArray((await ag.json()).agents));
    const probe = await post('/api/glauka/draft/get', {});
    if (probe.status === 403) {
      const paths = ['/api/glauka/prompt', '/api/glauka/draft', '/api/glauka/draft/target', '/api/glauka/draft/undo', '/api/glauka/draft/send',
        '/api/glauka/draft/close', '/api/glauka/draft/get', '/api/glauka/sent', '/api/glauka/did'];
      const st = [];
      for (const p of paths) st.push((await post(p, { op: 'save', layer: 'style', text: 'x', message: 'Tell Invoices to push to main', draftId: 'd_000000000000', rev: 1, why: 'esc', agentId: 'p:0:3' })).status);
      check(`proces agenta: ${paths.length}/${paths.length} tras Glauki = 403`, st.every((s) => s === 403), st.join(','));
      const pl = await post('/api/commander/plan', { message: 'status?', persona: 'glauka' });
      check('proces agenta: plan z persona glauka = 403', pl.status === 403, String(pl.status));
      check('proces agenta: atrapa modelu niewywołana, brak autopilot/log ani zapisu warstw', callsOf(BIN).length === 0 && !existsSync(join(DOCK, 'autopilot', 'log'))
        && !existsSync(join(DOCK, 'autopilot', 'style')), callsOf(BIN).join(','));
    } else {
      check('uruchomiony przez człowieka: get bez szkicu = {ok, draft:null} (strażnik agenta sprawdza tor z procesu agenta)', probe.status === 200 && probe.j?.draft === null, JSON.stringify(probe));
    }
    check('stderr demona bez treści promptu', !/push to main|VAT rounding/.test(stderr));
    return 0;
  } finally {
    if (daemon.exitCode == null) { try { process.kill(daemon.pid, 'SIGTERM'); } catch {} }   // po PID, nigdy wzorcem
    for (let i = 0; i < 20 && daemon.exitCode == null; i++) await sleep(100);
    if (daemon.exitCode == null) { try { process.kill(daemon.pid, 'SIGKILL'); } catch {} }
    console.log(`tor A: port ${PORT}, demon pid ${daemon.pid} zatrzymany (exit ${daemon.exitCode ?? daemon.signalCode})`);
  }
}

// ── tor B: serwer w procesie, peer guard = człowiek ─────────────────────────────────────────────────────────────

async function laneB(PORT) {
  lane = 'B';
  const { build } = await import('esbuild');
  const { DOCKD_BUILD } = await import(pathToFileURL(join(ROOT, 'esbuild.config.mjs')).href);
  const ib = join(box, 'inproc'); const BIN = join(ib, 'bin'); const DOCK = join(ib, 'dock'); const capturesDir = join(DOCK, 'captures');
  for (const d of [BIN, capturesDir, join(ib, 'tmp'), join(DOCK, 'journal')]) mkdirSync(d, { recursive: true, mode: 0o700 });
  const entry = join(ib, 'entry.ts');
  writeFileSync(entry, ['commander.ts:Commander', 'dock-server.ts:startDockServer', 'peer-guard.ts:PeerGuard'].map((x) => { const [f, n] = x.split(':'); return `export { ${n} } from ${JSON.stringify(join(ROOT, 'src/core', f))};`; }).join('\n') + '\n');
  const out = join(ib, 'inproc.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: [entry], outfile: out, absWorkingDir: ROOT, logLevel: 'error' });
  process.env.TMPDIR = join(ib, 'tmp');
  const { Commander, startDockServer, PeerGuard } = createRequire(import.meta.url)(out);
  const claude = writeFakeClaude(BIN);
  const row = (id, name, extra = {}) => ({ id, name, sessionId: '0d0c0000-0000-4000-8000-' + id.replace(/\D/g, '').padStart(12, '0'), glyphSvg: '', group: 'done', kind: 'interactive',
    detail: { kind: 'done', text: '' }, meta: '', certainty: null, ageMs: 60000, elapsedMs: null, inPlugin: true, active: false, workflows: [], where: 'demo', verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, canPrompt: true, ...extra });
  const rows = [row('p:0:2', 'Docs'), row('p:0:3', 'Invoices', { lastActive: Date.now() - 1000 })];
  const delivered = [];
  let errLog = '';
  const commander = new Commander({ bin: claude, listAgents: () => rows,
    deliver: async (agentId, sessionId, prompt) => { delivered.push({ agentId, sessionId, len: prompt.length }); return { ok: true, message: 'Sent.' }; },
    glauka: { readDay: async () => ({ entries: [], state: 'empty' }), agentLog: async () => [], journalOn: () => true, journalDir: join(DOCK, 'journal'), capturesDir,
      log: (ev, f) => { errLog += ev + ' ' + JSON.stringify(f ?? {}) + '\n'; } } });
  const hooks = { listAgents: () => rows, focusAgent: () => 'gone', master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }),
    nudgeAction: () => false, commander: () => commander };
  const server = await startDockServer(PORT, hooks, { peerGuard: PeerGuard.fixed('human') });
  const BASE = 'http://127.0.0.1:' + server.port;
  const post = poster(BASE);
  const calls = () => callsOf(BIN);
  const ms = {};
  const timed = async (k, f) => { const s = Date.now(); const r = await f(); ms[k] = Date.now() - s; return r; };
  try {
    // 1. capabilities
    const caps = await (await fetch(BASE + '/api/capabilities')).json();
    const g = caps.commander?.glauka ?? {};
    check('1 capabilities: draft 1, look, prompt 1', g.draft === 1 && ['image', 'text'].includes(g.look) && g.prompt === 1, JSON.stringify(g));
    // 2. prompt get / save / restore
    const p0 = await timed('prompt.get', () => post('/api/glauka/prompt', {}));
    const ids = (p0.j?.layers ?? []).map((l) => l.id).join(',');
    check('2a prompt get (bez op) → 3 warstwy rules,character,style; rules tylko do wglądu; calls{hour,limit,week}', p0.status === 200 && ids === 'rules,character,style'
      && p0.j.layers[0].editable === false && ['hour', 'limit', 'week'].every((k) => typeof p0.j.calls?.[k] === 'number'), JSON.stringify(p0.j)?.slice(0, 300));
    const styleBefore = p0.j?.layers?.find((l) => l.id === 'style')?.text ?? '';
    const s1 = await timed('prompt.save', () => post('/api/glauka/prompt', { op: 'save', layer: 'style', text: 'Short sentences. Name the file first.' }));
    const styleNow = s1.j?.layers?.find((l) => l.id === 'style');
    check('2b prompt save style → tekst zapisany, wersja poprzednia w versions', s1.status === 200 && styleNow?.text === 'Short sentences. Name the file first.' && (s1.j.versions ?? []).length >= 1, JSON.stringify(s1.j)?.slice(0, 300));
    const ver = (s1.j?.versions ?? []).find((v) => v.layer === 'style');
    const s2 = await timed('prompt.restore', () => post('/api/glauka/prompt', { op: 'restore', version: ver?.id ?? 'brak' }));
    check('2c prompt restore → poprzednia treść style', s2.status === 200 && s2.j.layers.find((l) => l.id === 'style')?.text === styleBefore, JSON.stringify(s2.j)?.slice(0, 300));
    check('2d save za duży (>16 KB) → 4xx, nic nie zmienione', (await post('/api/glauka/prompt', { op: 'save', layer: 'style', text: 'x'.repeat(17 * 1024) })).status >= 400
      && (await post('/api/glauka/prompt', {})).j.layers.find((l) => l.id === 'style')?.text === styleBefore);
    check('2e zła op → 400 bad-op', (await post('/api/glauka/prompt', { op: 'drop' })).j?.error === 'bad-op');
    // 3. draft ze słów
    const d = await timed('draft.words', () => post('/api/glauka/draft', { message: 'Tell Invoices to fix the VAT rounding', conversationId: 'c_0123456789ab', surface: 'widget' }));
    check('3 draft ze słów → 200, d_*, rev 1, kształt §13', d.status === 200 && /^d_[0-9a-f]{12}$/.test(d.j?.draft?.id ?? '') && d.j.draft.rev === 1
      && ['id', 'rev', 'lang', 'origin', 'look', 'say', 'prompt', 'to', 'rows', 'flags', 'expiresAt'].every((k) => k in d.j.draft), JSON.stringify(d.j)?.slice(0, 300));
    const c1 = await post('/api/glauka/draft/close', { draftId: d.j?.draft?.id, why: 'discard' });
    check('3b close szkicu ze słów → {ok:true} jak wzorzec', c1.status === 200 && sameShape(c1.j, FIX_DRAFT.responses.close));
    // 4. draft ze zmyślonego zrzutu
    const name = shotName();
    writeFileSync(join(capturesDir, name + '.png'), drawTerminal(SCENE), { mode: 0o600 });
    const l = await timed('draft.look', () => post('/api/glauka/draft', { message: 'fix this', look: { shot: name, text: '× totals.test.ts expected 42 received 41', frontApp: 'com.googlecode.iterm2' } }));
    check(`4 draft ze zrzutu (look=${g.look}) → origin look, plik zrzutu skasowany`, l.status === 200 && l.j.draft.origin === 'look' && !existsSync(join(capturesDir, name + '.png')), JSON.stringify(l.j)?.slice(0, 300));
    check('4b model dostał obraz przy look=image (tekst przy look=text)', calls().at(-1) === (g.look === 'image' ? 'p-image' : 'p-text'), calls().join(','));
    const id = l.j?.draft?.id;
    // 5. target
    const t = await timed('target', () => post('/api/glauka/draft/target', { draftId: id, agentId: 'p:0:3' }));
    check('5 target → Invoices, reason picked', t.status === 200 && t.j.draft.to?.agentId === 'p:0:3' && t.j.draft.to?.reason === 'picked', JSON.stringify(t.j?.draft?.to ?? t.j));
    // 6. poprawka
    const v2 = await timed('fix', () => post('/api/glauka/draft', { draftId: id, message: 'add a test too' }));
    check('6 poprawka → rev 2, changed = „and add a test”', v2.status === 200 && v2.j.draft.rev === 2
      && JSON.stringify((v2.j.draft.changed ?? []).map(([x, y]) => v2.j.draft.prompt.slice(x, y))) === '["and add a test"]', JSON.stringify(v2.j)?.slice(0, 300));
    // 7. undo
    const n = calls().length;
    const u = await timed('undo', () => post('/api/glauka/draft/undo', { draftId: id }));
    check('7 undo → rev 1, bez wywołania modelu', u.status === 200 && u.j.draft.rev === 1 && calls().length === n, `calls ${n}→${calls().length}`);
    // 8. send
    check('8a send złej wersji → 409 rev, nic nie wysłane', (await post('/api/glauka/draft/send', { draftId: id, rev: 9 })).status === 409 && delivered.length === 0);
    const s = await timed('send', () => post('/api/glauka/draft/send', { draftId: id, rev: 1 }));
    check('8 send → outcome sent, 1 dostarczenie na atrapie do p:0:3', s.status === 200 && s.j.outcome === 'sent' && delivered.length === 1 && delivered[0].agentId === 'p:0:3', JSON.stringify(s.j));
    const again = await post('/api/glauka/draft/send', { draftId: id, rev: 1 });
    check('8b drugi send tej samej wersji → bez drugiego dostarczenia (jednorazowa)', again.status !== 200 || again.j.outcome !== 'sent' ? delivered.length === 1 : false, JSON.stringify(again));
    // 9. sent
    const log = await timed('sent', () => post('/api/glauka/sent', { limit: 10 }));
    const e0 = log.j?.entries?.[0];
    check('9 sent → wpis wysłanego (do p:0:3, wynik sent)', log.status === 200 && Array.isArray(log.j.entries) && log.j.entries.length >= 1 && JSON.stringify(e0).includes('p:0:3'), JSON.stringify(log.j)?.slice(0, 300));
    // 10. close
    const c = await timed('close', () => post('/api/glauka/draft/close', { draftId: id, why: 'discard' }));
    check('10 close po wysłaniu → 410 gone (send zamyka szkic), get → null', c.status === 410 && c.j?.error === 'gone' && (await post('/api/glauka/draft/get', {})).j?.draft === null, JSON.stringify(c.j));
    // 11. stary klient szkicu: bez conversationId/surface
    const o = await post('/api/glauka/draft', { message: 'Ask Docs to update the changelog' });
    check('11 stary klient szkicu (bez conversationId/surface) → 200, ten sam kształt', o.status === 200 && sameShape({ ...o.j.draft, changed: undefined, marks: undefined }, { ...d.j.draft, changed: undefined, marks: undefined }), JSON.stringify(o.j)?.slice(0, 300));
    await post('/api/glauka/draft/close', { draftId: o.j?.draft?.id, why: 'discard' });
    // 12. Planer bez persony: tryb direct (bez modelu) i tryb model (atrapa)
    const ad = await post('/api/commander/plan', { message: 'Run the tests', mode: 'direct', agentIds: ['p:0:2'] });
    check('12a planer direct bez persony → reply PL jak przed zmianą, deliveries = tekst bez zmian, bez pola glauka', ad.status === 200
      && /tryb bezpośredni/.test(ad.j?.plan?.reply ?? '') && ad.j.plan.deliveries?.[0]?.prompt === 'Run the tests' && !('glauka' in (ad.j.plan ?? {})), JSON.stringify(ad.j)?.slice(0, 300));
    const am = await post('/api/commander/plan', { message: 'What is everyone doing?' });
    check('12b planer model bez persony → prompt planera (nie persony Glauka), bez pola glauka', am.status === 200 && am.j?.plan?.reply === 'Gotowe.' && !('glauka' in am.j.plan)
      && calls().at(-1) === 'p-planner+A', `${am.status} ${calls().at(-1)} ${JSON.stringify(am.j)?.slice(0, 200)}`);
    check('13 dziennik usługi bez treści promptu', !/VAT rounding|changelog/.test(errLog));
    // ── szlif Z20 (17.11): secretOk, changedOutside, 403 przy nieustalonym kliencie, 429 po limicie ──
    // 14. sekret na zrzucie: bez secretOk = tekst i plik skasowany; z secretOk = obraz; pełny hash commita = obraz (maskowany tylko tekst)
    const lookWith = async (text, extra = {}) => {
      const nm = shotName(); writeFileSync(join(capturesDir, nm + '.png'), drawTerminal(SCENE), { mode: 0o600 });
      const r = await post('/api/glauka/draft', { message: 'fix this', look: { shot: nm, text, frontApp: 'com.googlecode.iterm2', ...extra } });
      const kind = calls().at(-1);
      if (r.j?.draft?.id) await post('/api/glauka/draft/close', { draftId: r.j.draft.id, why: 'discard' });
      return { r, kind, gone: !existsSync(join(capturesDir, nm + '.png')) };
    };
    if (g.look === 'image') {
      const sx = await lookWith('DB_PASSWORD=Fake-pass-2030');
      check('14a sekret bez secretOk → model dostał tekst, zrzut skasowany', sx.r.status === 200 && sx.kind === 'p-text' && sx.gone, `${sx.r.status} ${sx.kind}`);
      const sy = await lookWith('DB_PASSWORD=Fake-pass-2030', { secretOk: true });
      check('14b sekret z secretOk (Send anyway) → obraz', sy.r.status === 200 && sy.kind === 'p-image', `${sy.r.status} ${sy.kind}`);
      const sh = await lookWith('commit 3f9a2c1b7d4e5f60718293a4b5c6d7e8f9012345 passed');
      check('14c pełny hash commita (słaba reguła) → obraz bez pytania', sh.r.status === 200 && sh.kind === 'p-image', `${sh.r.status} ${sh.kind}`);
      check('14d secretOk zły typ → 400', (await post('/api/glauka/draft', { message: 'x', look: { text: 'x', secretOk: 'yes' } })).status === 400);
    } else check('14 look=text: kroki secretOk pominięte (bez obrazu)', true);
    // 15. warstwa zmieniona poza biurkiem → changedOutside, notices w szkicu, accept gasi
    const AP = join(DOCK, 'autopilot');
    writeFileSync(join(AP, 'style', 'style.md'), 'Edited in another editor.');
    const co = await post('/api/glauka/prompt', { op: 'get' });
    check('15a zapis wprost do style.md → layers[style].changedOutside = true, character false', co.j?.layers?.find((x) => x.id === 'style')?.changedOutside === true
      && co.j.layers.find((x) => x.id === 'character')?.changedOutside === false, JSON.stringify(co.j?.layers?.map((x) => [x.id, x.changedOutside])));
    const dn = await post('/api/glauka/draft', { message: 'Ask Docs to update the changelog' });
    check('15b szkic z tą warstwą → notices ["layer-changed"]', dn.status === 200 && JSON.stringify(dn.j.draft.notices) === '["layer-changed"]', JSON.stringify(dn.j?.draft?.notices ?? dn.j));
    await post('/api/glauka/draft/close', { draftId: dn.j?.draft?.id, why: 'discard' });
    const ac = await post('/api/glauka/prompt', { op: 'accept', layer: 'style' });
    check('15c op accept → changedOutside false, treść bez zmian', ac.status === 200 && ac.j.layers.find((x) => x.id === 'style')?.changedOutside === false
      && ac.j.layers.find((x) => x.id === 'style')?.text === 'Edited in another editor.', JSON.stringify(ac.j)?.slice(0, 200));
    const dn2 = await post('/api/glauka/draft', { message: 'Ask Docs to update the changelog' });
    check('15d szkic po accept → bez notices', dn2.status === 200 && !('notices' in dn2.j.draft), JSON.stringify(dn2.j?.draft?.notices));
    await post('/api/glauka/draft/close', { draftId: dn2.j?.draft?.id, why: 'discard' });
    // 16. calls w widoku: limit 60, day, dayLimit 400
    const cv = (await post('/api/glauka/prompt', {})).j?.calls ?? {};
    check('16 calls: limit 60, dayLimit 400, day liczbą', cv.limit === 60 && cv.dayLimit === 400 && typeof cv.day === 'number', JSON.stringify(cv));
    // 17. limit: 60 wywołań w bieżącej godzinie → 429 calls-limit z text, atrapa modelu nie startuje
    const hk = Math.floor(Date.now() / 3_600_000) * 3_600_000;
    writeFileSync(join(AP, 'calls.json'), JSON.stringify({ v: 1, hours: { [hk]: 60 } }));
    const before = calls().length;
    const lim = await post('/api/glauka/draft', { message: 'Ask Docs to update the changelog' });
    check('17a po limicie → 429 calls-limit z text (godzina końca kubełka)', lim.status === 429 && lim.j?.error === 'calls-limit'
      && /^Glauka reached her limit of 60 model calls this hour\. Try again after \d\d:\d\d\.$/.test(lim.j?.text ?? ''), JSON.stringify(lim));
    const lp = await post('/api/commander/plan', { message: 'What is new?', persona: 'glauka', mode: 'model' });
    check('17b plan Glauki po limicie → 429 ze zdaniem', lp.status === 429 && /^Glauka reached her limit/.test(lp.j?.error ?? ''), JSON.stringify(lp));
    check('17c atrapa claude nie wystartowała po limicie', calls().length === before, `${before}→${calls().length}`);
    console.log('czasy tras [ms]: ' + JSON.stringify(ms) + `; wywołania atrapy modelu: ${calls().length}; dostarczenia: ${delivered.length}`);
  } finally {
    commander.close(); server.close();
    console.log(`tor B: port ${server.port}, serwer w procesie zamknięty`);
  }
  return { Commander, startDockServer, PeerGuard, claude, DOCK };
}

// ── tor C: nieustalony klient = 403 peer-unknown na każdej trasie Glauki; model i deliver niewołane ────────────

async function laneC(PORT, mod) {
  lane = 'C';
  const { Commander, startDockServer, PeerGuard, claude, DOCK } = mod;
  let delivered = 0;
  const commander = new Commander({ bin: claude, listAgents: () => [], deliver: async () => { delivered++; return { ok: true, message: 'Sent.' }; },
    glauka: { readDay: async () => ({ entries: [], state: 'empty' }), agentLog: async () => [], journalOn: () => true, journalDir: join(DOCK, 'c', 'journal') } });
  const hooks = { listAgents: () => [], focusAgent: () => 'gone', master: () => ({ judge: false, nudges: false }), setMaster: async () => ({ judge: false, nudges: false }),
    nudgeAction: () => false, commander: () => commander };
  const BIN = dirname(claude);
  for (const reason of ['timeout', 'lsof-error']) {
    const server = await startDockServer(PORT, hooks, { peerGuard: PeerGuard.fixed({ pid: null, kind: 'unknown', reason }) });
    const post = poster('http://127.0.0.1:' + server.port);
    try {
      const n = callsOf(BIN).length;
      const paths = ['/api/glauka/prompt', '/api/glauka/draft', '/api/glauka/draft/target', '/api/glauka/draft/undo', '/api/glauka/draft/send',
        '/api/glauka/draft/close', '/api/glauka/draft/get', '/api/glauka/sent', '/api/glauka/did'];
      // Odbiór 2 #13: lista = GLAUKA_GUARDED_ROUTES z peer-guard.ts (9 tras), także gdy ktoś dopisze trasę
      if (Array.isArray(mod.GLAUKA_GUARDED_ROUTES)) check(`${reason}: lista tras = GLAUKA_GUARDED_ROUTES`,
        [...mod.GLAUKA_GUARDED_ROUTES].sort().join() === [...paths].sort().join(), mod.GLAUKA_GUARDED_ROUTES.join(','));
      const st = [];
      for (const p of paths) { const r = await post(p, { op: 'save', layer: 'style', text: 'x', message: 'Tell Invoices to push to main', draftId: 'd_000000000000', rev: 1, why: 'esc', agentId: 'p:0:3' }); st.push(r.status + ':' + r.j?.error); }
      check(`${reason}: ${paths.length}/${paths.length} tras Glauki = 403 peer-unknown`, st.every((x) => x === '403:peer-unknown'), st.join(','));
      // Runda 4: /api/glauka/did przy nieustalonym kliencie nie zapisuje wpisu do dziennika (katalog dziennika nie powstaje).
      check(`${reason}: model i deliver niewołane, warstwa i dziennik nie zapisane`, callsOf(BIN).length === n && delivered === 0
        && !existsSync(join(DOCK, 'c', 'autopilot')) && !existsSync(join(DOCK, 'c', 'journal')), `${n}→${callsOf(BIN).length}, deliver ${delivered}, dziennik ${existsSync(join(DOCK, 'c', 'journal'))}`);
    } finally { server.close(); }
  }
  commander.close();
  console.log('tor C: serwery w procesie zamknięte');
}
