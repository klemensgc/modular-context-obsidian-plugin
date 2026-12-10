// Test od końca do końca polecenia `modularos` (kontrakt N17): prawdziwy bundel polecenia (konfiguracja MODULAROS_BUILD,
// ta sama co dist/modularos.cjs) w osobnym procesie → odnajdywanie przez dockd.lock w katalogu tymczasowym (MC_DOCK_DIR)
// → prawdziwy serwer usługi (startDockServer, trasy /api/agent/*, werdykt R1-R6) na losowym porcie 47960-47999
// → prawdziwy rejestr hostów i gniazdo host.sock w katalogu tymczasowym → atrapa hosta `moduleone`, która odpowiada na
// ramki `app.*` tak, jak robi to aplikacja.
//
// Fakty o wołającym: identyfikacja klienta jest prawdziwa (lsof na połączeniu, `ps` klienta z jego argv, `ps -E` jego
// środowiska), polecenie leży w pakiecie zbudowanym w katalogu tymczasowym (`<pakiet>/Contents/Helpers/node`
// i `<pakiet>/Contents/Resources/daemon/modularos.cjs`), więc reguła R3 liczy się na prawdziwej ścieżce procesu.
// Wstrzyknięte są tylko przodkowie klienta (aplikacja Terminal i powłoka logowania nad nim), tak samo jak w testach tras
// (src/core/agent-routes.test.ts): prawdziwym rodzicem polecenia jest ten skrypt, bez terminala i bez agenta. Kod
// produkcyjny werdyktu zostaje bez zmian; drzewo procesów usługi (R4) ma własny, nieistniejący pid usługi.
//
// Scenariusze: status; zwykła zmiana z linią `undo:`, która wklejona jako polecenie cofa zmianę w atrapie; zmiana `exposes` z odpowiedzią applied, declined i timeout (kody 0, 5, 4);
// przełącznik wyłączony (kod 3, `status` działa, `show` odmówione); wołający inny niż polecenie z pakietu (kod 3);
// `do multiplayer.invite` bez linku na wyjściu; sekret, imię i link z odpowiedzi hosta nie trafiają na stdout ani stderr
// (`status`, `list`, `get`, `log`, `set`); druga atrapa hosta (`no-app`); host z `unsupported` (`old-app`); proces
// z drzewa usługi (R4). Na końcu mutacje: wyłączenie R3 i R6 w usłudze musi zmienić wynik swojego scenariusza.
//
// Użycie: node packages/daemon/scripts/t-agent-e2e.mjs [--cli <modularos.cjs>] (domyślnie bundel budowany tu z tej
// samej konfiguracji co dist/). E2E_STRICT=1: znane rozjazdy (dziś żadnego) liczą się jako porażka.
// Kody wyjścia: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (nie macOS albo skopiowany node nie startuje).
// Wszystko w jednym katalogu tymczasowym (mkdtemp), sprzątanym na końcu; żadnego portu 47823-47825, żadnych zmian
// w katalogu domowym, żadnego peku kluczy, żadnych prawdziwych agentów.
import { build } from 'esbuild';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, constants, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createConnection } from 'node:net';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DOCKD_BUILD, MODULAROS_BUILD } from '../esbuild.config.mjs';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const NOT_RUN = 77;
const OWNER_PORTS = new Set([47823, 47824, 47825]);
const PORT_LO = 47960, PORT_HI = 47999;
const INSTANCE = 'atrapa-instancja-e2e';
const SUPERVISOR = process.pid;
const STRICT = process.env.E2E_STRICT === '1';
const OPS = JSON.parse(readFileSync(join(ROOT, '../shared/agent/operations.json'), 'utf8'));

// Atrapy wartości, które aplikacja zna, a polecenie nie może wypisać (rozcięte, żeby skan nie widział tokenu).
const SECRET = ['sk', 'ant', 'e2e', 'Zq9Wm4Lp'].join('-');
const NAME = 'Nora';
const LINK = ['https:', '', 'mp.example.invalid', 'join', 'Kx7' + 'Hq2Vn'].join('/');
const LEAKS = [SECRET, NAME, LINK, 'Kx7Hq2Vn'];

if (process.platform !== 'darwin') {
  console.log('NOT_RUN: test od końca do końca wymaga macOS (lsof, ps -E)');
  process.exit(NOT_RUN);
}
delete process.env.MC_DOCK_SUPERVISOR;

const work = realpathSync(mkdtempSync(join(tmpdir(), 'mc-agent-e2e-')));
const children = new Set();
let failures = 0;
const known = [];
const results = [];
const guardTimer = setTimeout(() => { console.error('not ok - cały test przekroczył 300 s'); cleanup(); process.exit(1); }, 300_000);

function cleanup() {
  for (const c of children) { try { process.kill(-c.pid, 'SIGKILL'); } catch { /* już nie żyje */ } }
  try { rmSync(work, { recursive: true, force: true }); } catch { /* katalog tymczasowy */ }
}

function check(name, ok, detail = '') {
  results.push({ name, ok });
  if (ok) console.log(`ok - ${name}`);
  else { failures += 1; console.log(`not ok - ${name}${detail ? `: ${detail}` : ''}`); }
}

function knownGap(name, detail) {
  known.push(name);
  console.log(`${STRICT ? 'not ok' : 'ZNANY ROZJAZD'} - ${name}: ${detail}`);
  if (STRICT) failures += 1;
}

// ── Pakiet z poleceniem ─────────────────────────────────────────────────────────────────────────────

const pkg = join(work, 'modularOS.app');
const helpers = join(pkg, 'Contents/Helpers');
const daemonDir = join(pkg, 'Contents/Resources/daemon');
mkdirSync(helpers, { recursive: true });
mkdirSync(daemonDir, { recursive: true });
const pkgNode = join(helpers, 'node');
const pkgCli = join(daemonDir, 'modularos.cjs');
const otherCli = join(work, 'elsewhere/modularos.cjs');
mkdirSync(dirname(otherCli), { recursive: true });

/** Kopia node w pakiecie: klon pliku (APFS), a biblioteki node dzielonego (Homebrew: @rpath z @loader_path) jako
 *  dowiązania obok. Node statyczny (oficjalne wydanie, vendor aplikacji) nie potrzebuje niczego więcej. */
function copyNode() {
  const real = realpathSync(process.execPath);
  copyFileSync(real, pkgNode, constants.COPYFILE_FICLONE);
  chmodSync(pkgNode, 0o755);
  const lib = join(dirname(real), '../lib');
  if (existsSync(lib)) {
    for (const f of readdirSync(lib)) if (f.endsWith('.dylib')) { try { symlinkSync(join(lib, f), join(helpers, f)); } catch { /* jest */ } }
  }
  const v = spawnSync(pkgNode, ['--version'], { encoding: 'utf8', timeout: 20_000, env: { PATH: '/usr/bin:/bin' } });
  return v.status === 0;
}

const cliArg = process.argv.indexOf('--cli');
try {
  if (!copyNode()) { console.log('NOT_RUN: kopia node w pakiecie testu nie startuje'); cleanup(); process.exit(NOT_RUN); }
  if (cliArg > 0) copyFileSync(resolve(process.argv[cliArg + 1]), pkgCli);
  else await build({ ...MODULAROS_BUILD, outfile: pkgCli });
  copyFileSync(pkgCli, otherCli);
} catch (e) {
  console.error(`not ok - budowa pakietu testu: ${e?.message ?? e}`);
  cleanup();
  process.exit(1);
}

// ── Usługa w procesie: prawdziwe moduły z src/ przez esbuild (te same loadery co bundel usługi) ───────────────

const HARNESS = [
  'export { startDockServer } from "./core/dock-server";',
  'export { AgentTurns, ServiceTree } from "./core/agent-verdict";',
  'export { identifyPeer, defaultLsof, defaultEnvOf } from "./core/peer-guard";',
  'export { HostRegistry } from "./hosts";',
  'export { HostSocketServer } from "./host-socket";',
  'export { ProcTable } from "./proc-table";',
  'export { SessionStore } from "./session-store";',
  'export { HOST_PROTOCOL } from "@mc/shared";',
].join('\n');
const { entryPoints: _entry, ...dockdCfg } = DOCKD_BUILD;
const harnessFile = join(work, 'harness.cjs');
await build({ ...dockdCfg, stdin: { contents: HARNESS, resolveDir: join(ROOT, 'src'), loader: 'ts', sourcefile: 'agent-e2e-harness.ts' }, outfile: harnessFile });
const H = createRequire(import.meta.url)(harnessFile);

const dock = join(work, 'dock');
const home = join(work, 'home');
mkdirSync(dock, { recursive: true });
mkdirSync(home, { recursive: true });

/** Stan, który scenariusze przełączają: przełącznik z ramki agent.state, reguły wyłączone w teście mutacji,
 *  zapisane korzenie drzewa usługi (R4). */
const state = { switchOn: true, disabled: new Set(), roots: [] };

const realTable = new H.ProcTable();
await realTable.refresh();
const TERMINAL = '/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal';
const row = (pid, ppid, tty, args, exe, comm) => ({ pid, ppid, tty, stat: 'S', etime: '10:00', elapsedSec: 600, args, exe, comm });
/** Przodkowie klienta: powłoka logowania w Terminalu (wstrzyknięte), dalej launchd. */
const CHAIN = [
  row(99901, 99900, 'ttys009', '-zsh', '/bin/zsh', '-zsh'),
  row(99900, 1, null, TERMINAL, TERMINAL, 'Terminal'),
  row(1, 0, null, '/sbin/launchd', '/sbin/launchd', 'launchd'),
];
const SYNTHETIC = new Map(CHAIN.map((p) => [p.pid, p]));
const isClient = (pid) => realTable.get(pid)?.ppid === process.pid;
const facts = {
  get: (pid) => SYNTHETIC.get(pid) ?? realTable.get(pid),
  ancestors: (pid) => (isClient(pid) ? CHAIN : realTable.ancestors(pid)),
  get ok() { return realTable.ok; },
  refresh: (o) => realTable.refresh(o),
};

const registry = new H.HostRegistry();
const token = Array.from({ length: 32 }, (_, i) => ((i * 37 + 11) % 256).toString(16).padStart(2, '0')).join('');
const sockPath = join(dock, 'h.sock');
let httpPort = 0;
const hostSocket = new H.HostSocketServer({
  path: sockPath, token: Buffer.from(token, 'utf8'), procTable: realTable, registry, daemonInstanceId: INSTANCE,
  httpPort: () => httpPort, timing: { idleMs: 600_000 },
});
await hostSocket.listen();

const hooks = {
  listAgents: () => [], focusAgent: () => 'gone', master: () => ({ judge: false, nudges: false }),
  setMaster: async () => ({ judge: false, nudges: false }), nudgeAction: () => false, sessions: new H.SessionStore(),
  setSettings: async () => { throw new Error('no settings writes in this test'); },
  agentAppHost: (pid) => registry.appHost(pid),
};
const SERVICE_PID = 99990;
const options = {
  mode: 'daemon',
  syncIntervalMs: 600_000,
  peerSupervisorPid: () => SUPERVISOR,
  health: { info: () => ({ daemon: { instanceId: INSTANCE } }), probe: async () => ({}) },
  agent: {
    identify: (req) => H.identifyPeer({ remotePort: req.socket.remotePort, localPort: req.socket.localPort },
      { lsof: H.defaultLsof, procTable: facts, envOf: H.defaultEnvOf, selfPid: process.pid, supervisorPid: SUPERVISOR }),
    procs: () => facts,
    ownPackage: async () => pkg,
    tree: new H.ServiceTree({ selfPid: SERVICE_PID, roots: () => state.roots }),
    sessionForPid: () => null,
    turns: new H.AgentTurns(),
    switchOn: () => state.switchOn,
    folderOf: () => '',
    version: () => ({ version: '1.1.0-beta.4', build: '412' }),
    disabledRules: state.disabled,
  },
};

let server = null;
for (let attempt = 0; attempt < 40 && !server; attempt++) {
  const port = PORT_LO + Math.floor(Math.random() * (PORT_HI - PORT_LO + 1));
  if (OWNER_PORTS.has(port)) continue;
  try { server = await H.startDockServer(port, hooks, options); } catch { /* port zajęty: następny */ }
}
if (!server) { console.error('not ok - brak wolnego portu 47960-47999'); cleanup(); process.exit(1); }
httpPort = server.port;
writeFileSync(join(dock, 'dockd.lock'), JSON.stringify({ pid: process.pid, port: server.port, instanceId: INSTANCE, startedAt: Date.now(), version: '0' }));

// ── Atrapa hosta `moduleone` ─────────────────────────────────────────────────────────────────────────

const opByKey = new Map(OPS.operations.map((o) => [o.key, o]));
/** Stan ustawień atrapy: zmiany `applied` go zapisują, odczyty go czytają (cofnięcie linią `undo:` jest sprawdzalne). */
const appState = new Map([['notch.sound', 'off'], ['notch.dots', 'auto']]);
/** Wartość, jaką aplikacja odczytałaby dla klucza: sekret, imię i link jako prawdziwe wartości (maskuje usługa
 *  i polecenie), zapisany stan atrapy, reszta pierwszą wartością z listy. */
function appValue(key) {
  if (appState.has(key)) return appState.get(key);
  if (key === 'voice.key' || key === 'reports.install-id' || key === 'remote.password') return SECRET;
  if (key === 'owner.name') return NAME;
  if (key === 'multiplayer.invite-link' || key === 'remote.address') return LINK;
  const op = opByKey.get(key);
  if (op?.type === 'enum') return op.values?.[0] ?? '';
  if (op?.type === 'int') return String(op.min ?? 0);
  return 'plain value';
}

class FakeHost {
  constructor(hostId, instanceId) {
    this.hostId = hostId;
    this.instanceId = instanceId;
    this.frames = [];
    /** Odpowiedź na ramkę: { delayMs?, frame } albo null (bez odpowiedzi). */
    this.answer = (cmd) => ({ frame: { ok: true, value: defaultValue(cmd) } });
    this.socket = null;
  }

  connect() {
    return new Promise((ok, fail) => {
      const s = createConnection(sockPath);
      this.socket = s;
      let buf = '';
      const t = setTimeout(() => fail(new Error('brak welcome')), 5000);
      s.on('error', fail);
      s.on('connect', () => {
        s.write(JSON.stringify({ t: 'hello', protocol: H.HOST_PROTOCOL, token, instanceId: this.instanceId, hostId: this.hostId,
          app: 'moduleone', pid: SUPERVISOR, vaultPath: null }) + '\n');
      });
      s.on('data', (d) => {
        buf += d.toString('utf8');
        let i;
        while ((i = buf.indexOf('\n')) >= 0) {
          const line = buf.slice(0, i);
          buf = buf.slice(i + 1);
          let f;
          try { f = JSON.parse(line); } catch { continue; }
          if (f.t === 'welcome') { clearTimeout(t); ok(); }
          else if (f.t === 'ping') s.write(JSON.stringify({ t: 'pong', n: f.n }) + '\n');
          else if (f.t === 'cmd') this.onCmd(f);
        }
      });
    });
  }

  onCmd(f) {
    this.frames.push({ op: f.op, args: f.args });
    const a = this.answer(f);
    if (!a) return;
    const send = () => { if (!this.socket.destroyed) this.socket.write(JSON.stringify({ t: 'result', reqId: f.reqId, ...a.frame }) + '\n'); };
    if (a.delayMs) setTimeout(send, a.delayMs); else send();
  }

  close() {
    return new Promise((ok) => { if (!this.socket || this.socket.destroyed) return ok(); this.socket.once('close', ok); this.socket.end(); });
  }
}

function defaultValue(cmd) {
  switch (cmd.op) {
    case 'app.read': return { values: Object.fromEntries(cmd.args.keys.map((k) => [k, appValue(k)])) };
    case 'app.log': {
      const at = new Date().toISOString();
      return { entries: [
        { at, agent: 'claude', key: 'owner.name', value: NAME, result: 'applied' },
        { at, agent: 'terminal', key: 'notch.sound', value: 'on', result: 'applied' },
        { at, agent: 'codex', key: 'voice.key', value: SECRET, result: 'applied' },
        { at, agent: 'claude', key: 'multiplayer.invite', value: LINK, result: 'applied' },
      ] };
    }
    case 'app.show': return { result: 'shown' };
    case 'app.do': return applied(cmd);
    default: return {};
  }
}

/** `applied` tak, jak odpowiada aplikacja (AppOpsExecutor): wartość przed zmianą, zapis stanu, `undo` jako pełne
 *  polecenie z poprzednią wartością tylko dla `set` o wartości `plain`, gdy wartość się zmieniła. */
function applied(cmd) {
  return { result: 'applied', results: cmd.args.changes.map((c) => {
    const op = opByKey.get(c.key);
    if (op?.kind !== 'set') return { key: c.key, result: 'applied' };
    const before = appValue(c.key);
    appState.set(c.key, c.value);
    return { key: c.key, result: 'applied', ...(op.value === 'plain' && before !== c.value ? { undo: `modularos set ${c.key}=${before}` } : {}) };
  }) };
}

async function waitFor(cond, ms = 5000) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (cond()) return true; await new Promise((r) => setTimeout(r, 25)); }
  return cond();
}

const host = new FakeHost('moduleone-e2e-a', 'e2ea');
await host.connect();
check('atrapa hosta jest wykonawcą app.* (host o pid nadzorcy)', await waitFor(() => registry.appHost(SUPERVISOR) !== null));

// ── Polecenie ────────────────────────────────────────────────────────────────────────────────────────

/** Polecenie w osobnym procesie (własna grupa procesów, limit 30 s). `own` = node i bundel z pakietu. */
function cli(argv, { own = true } = {}) {
  const node = own ? pkgNode : process.execPath;
  const script = own ? pkgCli : otherCli;
  return new Promise((done) => {
    const child = spawn(node, [script, ...argv], {
      env: { PATH: '/usr/bin:/bin', HOME: home, MC_DOCK_DIR: dock }, stdio: ['ignore', 'pipe', 'pipe'], detached: true,
    });
    children.add(child);
    let out = '', err = '';
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { err += d; });
    const timer = setTimeout(() => { try { process.kill(-child.pid, 'SIGKILL'); } catch { /* koniec */ } }, 30_000);
    child.on('close', (code) => { clearTimeout(timer); children.delete(child); done({ code, out, err }); });
  });
}

const noLeak = (r) => !LEAKS.some((s) => r.out.includes(s) || r.err.includes(s));
const leakDetail = (r) => `stdout=${JSON.stringify(r.out)} stderr=${JSON.stringify(r.err)}`;
const lastDo = () => [...host.frames].reverse().find((f) => f.op === 'app.do');
const framesSince = (n) => host.frames.slice(n);

/** Scenariusze, które test mutacji uruchamia drugi raz z wyłączoną regułą. */
async function scenarioOtherCaller() {
  const n = host.frames.length;
  const r = await cli(['set', 'notch.sound=on'], { own: false });
  return { r, frames: framesSince(n) };
}
async function scenarioSwitchOff() {
  state.switchOn = false;
  try {
    const n = host.frames.length;
    const r = await cli(['set', 'notch.sound=on']);
    return { r, frames: framesSince(n) };
  } finally { state.switchOn = true; }
}

try {
  // status
  {
    const n = host.frames.length;
    const r = await cli(['status']);
    check('status: kod 0 i pierwsza linia z wersją', r.code === 0 && r.out.startsWith('modularOS 1.1.0-beta.4 (build 412)\n'), leakDetail(r));
    // Zwykłe klucze jedną ramką, klucze nowsze niż pierwsza aplikacja z `app.*` (środowisko, „+”, Tailscale, liczby par
    // Multiplayera, `/ask` z etapu 4) drugą.
    const late = (k) => k.startsWith('mac.') || k.startsWith('plus.') || k.startsWith('multiplayer.macs.')
      || k.startsWith('multiplayer.people.') || k.startsWith('ask.') || k === 'multiplayer.tailscale' || k === 'multiplayer.listening';
    const fs = framesSince(n);
    check('status: odczyt przez dwie ramki app.read (zwykłe klucze, osobno nowsze)', fs.length === 2 && fs.every((f) => f.op === 'app.read')
      && !fs[0].args.keys.some(late) && fs[1].args.keys.length > 0 && fs[1].args.keys.every(late));
    check('status: sekret, imię i link nie trafiają na stdout ani stderr', noLeak(r), leakDetail(r));
  }

  // zwykła zmiana
  {
    const n = host.frames.length;
    const r = await cli(['set', 'notch.sound=on', 'notch.dots=projects']);
    check('zwykła zmiana: kod 0 i linie applied', r.code === 0 && r.out.startsWith('applied: notch.sound=on\napplied: notch.dots=projects\n'), leakDetail(r));
    const f = lastDo();
    check('zwykła zmiana: jedna ramka app.do z całą paczką, bez pytania, origin local, wołający terminal',
      framesSince(n).length === 1 && !!f && f.args.ask === false && f.args.origin === 'local' && f.args.from?.agent === 'terminal'
        && JSON.stringify(f.args.changes) === JSON.stringify([{ key: 'notch.sound', value: 'on' }, { key: 'notch.dots', value: 'projects' }]),
      JSON.stringify(f?.args));
    check('zwykła zmiana: bez linii asked:', !r.out.includes('asked:'));
    const undoLine = r.out.split('\n').find((l) => l.startsWith('undo: '));
    check('zwykła zmiana: linia undo: z poprzednimi wartościami', undoLine === 'undo: modularos set notch.sound=off notch.dots=auto', leakDetail(r));
    check('zwykła zmiana: stan atrapy po zmianie', appState.get('notch.sound') === 'on' && appState.get('notch.dots') === 'projects');
    // Linia `undo:` wklejona jako polecenie: ta sama droga co zmiana, a stan wraca do wartości sprzed niej.
    const argv = (undoLine ?? '').slice('undo: modularos '.length).split(' ').filter(Boolean);
    const m = host.frames.length;
    const u = await cli(argv);
    const g = lastDo();
    check('undo wklejone jako polecenie: kod 0 i linie applied', u.code === 0
      && u.out.startsWith('applied: notch.sound=off\napplied: notch.dots=auto\n'), leakDetail(u));
    check('undo wklejone jako polecenie: jedna ramka app.do z poprzednimi wartościami', framesSince(m).length === 1
      && JSON.stringify(g?.args.changes) === JSON.stringify([{ key: 'notch.sound', value: 'off' }, { key: 'notch.dots', value: 'auto' }]),
      JSON.stringify(g?.args));
    check('undo wklejone jako polecenie: stan atrapy wrócił', appState.get('notch.sound') === 'off' && appState.get('notch.dots') === 'auto');
    const got = await cli(['get', 'notch.sound', 'notch.dots']);
    check('undo wklejone jako polecenie: get czyta wartości sprzed zmiany', got.code === 0
      && got.out === 'notch.sound: off\nnotch.dots: auto\n', leakDetail(got));
  }

  // exposes: applied, declined, timeout
  for (const [result, code] of [['applied', 0], ['declined', 5], ['timeout', 4]]) {
    host.answer = (cmd) => cmd.op === 'app.do'
      ? { delayMs: 1300, frame: { ok: true, value: result === 'applied' ? applied(cmd) : { result, results: cmd.args.changes.map((c) => ({ key: c.key, result })) } } }
      : { frame: { ok: true, value: defaultValue(cmd) } };
    const n = host.frames.length;
    const r = await cli(['set', 'remote.access=on']);
    const f = lastDo();
    check(`exposes ${result}: kod ${code}`, r.code === code, `kod ${r.code} ${leakDetail(r)}`);
    check(`exposes ${result}: linia asked: przed wynikiem`, r.out.startsWith('asked: '), JSON.stringify(r.out));
    check(`exposes ${result}: ramka app.do z ask=true`, framesSince(n).length === 1 && f?.args.ask === true);
    if (result === 'applied') check('exposes applied: linia applied: remote.access=on', r.out.includes('applied: remote.access=on\n'));
    else check(`exposes ${result}: brak linii applied`, !r.out.includes('applied:'));
  }
  host.answer = (cmd) => ({ frame: { ok: true, value: defaultValue(cmd) } });

  // przełącznik wyłączony
  {
    const base = await scenarioSwitchOff();
    check('przełącznik wyłączony: set kończy się kodem 3 bez ramki do aplikacji', base.r.code === 3 && base.frames.length === 0, leakDetail(base.r));
    check('przełącznik wyłączony: zdanie o przełączniku na stderr', base.r.err.includes('modularos: ') && /Let agents change modularOS/.test(base.r.err), base.r.err);
    state.switchOn = false;
    try {
      const st = await cli(['status']);
      check('przełącznik wyłączony: status działa (kod 0)', st.code === 0 && st.out.startsWith('modularOS '), leakDetail(st));
      const n = host.frames.length;
      const sh = await cli(['show', 'notch']);
      check('przełącznik wyłączony: show kończy się kodem 3 bez ramki', sh.code === 3 && framesSince(n).length === 0, leakDetail(sh));
    } finally { state.switchOn = true; }
    state.disabled.add('R6');
    try {
      const mut = await scenarioSwitchOff();
      check('mutacja R6: bez reguły przełącznika ta sama zmiana przechodzi (wynik się zmienia)', mut.r.code === 0 && mut.frames.length === 1, leakDetail(mut.r));
    } finally { state.disabled.delete('R6'); }
  }

  // wołający inny niż polecenie z pakietu
  {
    const base = await scenarioOtherCaller();
    check('obcy wołający: set kończy się kodem 3 bez ramki do aplikacji', base.r.code === 3 && base.frames.length === 0, leakDetail(base.r));
    check('obcy wołający: zdanie use-command na stderr', base.r.err.includes('only from the modularos command'), base.r.err);
    const n = host.frames.length;
    const st = await cli(['status'], { own: false });
    check('obcy wołający: także odczyt status odmówiony (kod 3)', st.code === 3 && framesSince(n).length === 0, leakDetail(st));
    state.disabled.add('R3');
    try {
      const mut = await scenarioOtherCaller();
      check('mutacja R3: bez reguły polecenia z pakietu ta sama zmiana przechodzi (wynik się zmienia)', mut.r.code === 0 && mut.frames.length === 1, leakDetail(mut.r));
    } finally { state.disabled.delete('R3'); }
  }

  // do multiplayer.invite: link z odpowiedzi hosta nie wychodzi
  {
    host.answer = (cmd) => cmd.op === 'app.do'
      ? { delayMs: 1100, frame: { ok: true, value: { result: 'applied', link: LINK, results: [{ key: 'multiplayer.invite', result: 'applied', undo: LINK, value: LINK, link: LINK }] } } }
      : { frame: { ok: true, value: defaultValue(cmd) } };
    const r = await cli(['do', 'multiplayer.invite']);
    const f = lastDo();
    check('do multiplayer.invite: kod 0 i applied', r.code === 0 && r.out.includes('applied: multiplayer.invite\n'), leakDetail(r));
    check('do multiplayer.invite: ramka app.do z ask=true i pustą wartością', f?.args.ask === true
      && JSON.stringify(f?.args.changes) === JSON.stringify([{ key: 'multiplayer.invite', value: '' }]), JSON.stringify(f?.args));
    check('do multiplayer.invite: link nie trafia na stdout ani stderr', noLeak(r), leakDetail(r));
    host.answer = (cmd) => ({ frame: { ok: true, value: defaultValue(cmd) } });
  }

  // sekret i imię w odpowiedziach hosta
  {
    const list = await cli(['list']);
    check('list: kod 0, bez sekretu, imienia i linku', list.code === 0 && noLeak(list), leakDetail(list));
    const get = await cli(['get', 'voice.key', 'multiplayer.invite-link', 'remote.password']);
    check('get kluczy secret: kod 0, tylko set / not set', get.code === 0 && noLeak(get), leakDetail(get));
    const log = await cli(['log']);
    check('log: kod 0, bez sekretu, imienia i linku', log.code === 0 && noLeak(log), leakDetail(log));
    host.answer = (cmd) => cmd.op === 'app.do'
      ? { frame: { ok: true, value: { result: 'applied', results: [{ key: 'notch.sound', result: 'applied', undo: `modularos set notch.sound=${SECRET}` }, { key: 'owner.name', result: 'applied', undo: `modularos set owner.name=${NAME}` }] } } }
      : { frame: { ok: true, value: defaultValue(cmd) } };
    const set = await cli(['set', 'notch.sound=on', 'owner.name=Sam']);
    check('set z sekretem i imieniem w undo hosta: kod 0, nic z tego na wyjściu', set.code === 0 && noLeak(set), leakDetail(set));
    host.answer = (cmd) => ({ frame: { ok: true, value: defaultValue(cmd) } });
  }

  // druga atrapa hosta: dwa hosty moduleone = no-app
  {
    const second = new FakeHost('moduleone-e2e-b', 'e2eb');
    await second.connect();
    const n = host.frames.length;
    const r = await cli(['status']);
    check('dwa hosty moduleone: status kończy się kodem 6 (no-app)', r.code === 6 && r.err.includes('modularOS is not open'), leakDetail(r));
    check('dwa hosty moduleone: żadna ramka do żadnego hosta', framesSince(n).length === 0 && second.frames.length === 0);
    const s = await cli(['set', 'notch.sound=on']);
    check('dwa hosty moduleone: set kończy się kodem 6', s.code === 6 && framesSince(n).length === 0 && second.frames.length === 0, leakDetail(s));
    await second.close();
    check('po rozłączeniu drugiej atrapy host znów jest wykonawcą', await waitFor(() => registry.appHost(SUPERVISOR) !== null));
  }

  // host bez app.*: old-app
  {
    host.answer = () => ({ frame: { ok: false, error: 'unsupported' } });
    const r = await cli(['status']);
    check('host odpowiada unsupported: status kończy się kodem 6 (old-app)', r.code === 6 && r.err.includes('too old'), leakDetail(r));
    const s = await cli(['set', 'notch.sound=on']);
    check('host odpowiada unsupported: set kończy się kodem 6', s.code === 6 && s.err.includes('too old'), leakDetail(s));
    host.answer = (cmd) => ({ frame: { ok: true, value: defaultValue(cmd) } });
  }

  // proces z drzewa usługi (R4): na końcu, bo drzewo zapamiętuje potomków
  {
    state.roots = [process.pid];
    const n = host.frames.length;
    const r = await cli(['status']);
    check('proces uruchomiony przez usługę: kod 3 bez ramki', r.code === 3 && framesSince(n).length === 0 && r.err.includes('modularOS started'), leakDetail(r));
    state.roots = [];
  }
} catch (e) {
  check('przebieg scenariuszy', false, e?.stack ?? String(e));
} finally {
  clearTimeout(guardTimer);
  await host.close();
  await hostSocket.close();
  server.close();
  realTable.stop?.();
  cleanup();
}

console.log(`# ${results.length - failures}/${results.length} ok${known.length ? `, znane rozjazdy: ${known.length}` : ''}`);
process.exit(failures ? 1 : 0);
