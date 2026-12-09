// WP-REMOTE (plan §15.1, stanowisko H1): prawdziwy dockd pod atrapą nadzorcy, do sprawdzeń integratora, pakietu 4A
// i strony 2B. Nie dotyka żywej usługi (47823), Tailscale ani żadnego portu poza pętlą zwrotną.
//
//   node src/remote/testing/sandbox.mjs --port 47960 --gate 47961 [--bundle <dockd.cjs>] [--dir <katalog>] [--keep]
//
// 1. bundel: z --bundle albo budowany esbuildem (DOCKD_BUILD z esbuild.config.mjs, jak scripts/test.mjs);
// 2. katalog piaskownicy w /private/tmp (MC_DOCK_DIR = HOME = CODEX_HOME), settings.json z bins.claude:null;
// 3. dockd z MC_DOCK_SUPERVISOR=stdin, MC_DOCK_NOTIFY=0, MC_DOCK_OFFLINE=1, portami z argumentów (pula 47960–47979);
// 4. gra nadzorcę: remote.hello + remote.state (losowe hasło, origin http://localhost:<gate>, Mac „Studio Mac”);
// 5. trzyma jawny lease widza tablicy (decyzje czekają na telefon zamiast od razu oddać je terminalowi);
// 6. hookami /hook/decide tworzy sesję „Docs” z pytaniem AskUserQuestion (3 opcje) i „Landing” z prośbą o zgodę Bash;
//    po rozstrzygnięciu decyzji wypisuje linię {ev:"decided",…} i po 1,5 s zadaje ją od nowa (nowy requestId);
// 7. wypisuje JEDNĄ linię JSON {origin, password, mainPort, gatePort, pid, dir} i działa do SIGTERM/SIGINT;
// 8. stop: koniec rury nadzorcy (usługa kończy się sama ≤ 1 s), po 3 s SIGKILL po PID; katalog usuwany (chyba że --keep).
// Fala 4A — sterowanie z testu (zwracane przez startSandbox, nie przez CLI): enable({freshKey}) / disable() (nowa ramka
// remote.state), revoke(device) (urządzenie z revokedAt w nowym stanie), setInput(name, input) + rearm(name) (nowe pytanie,
// nowy requestId), observe(name, sid) (sesja z samego hooka SessionStart — bez terminala), addSession(def).
// Opcja enable:false = start bez remote.state (furtka nie istnieje, E1).
// Dane zmyślone i neutralne. Hasło jest jednorazowe dla piaskownicy.
import { spawn } from 'node:child_process';
import { pbkdf2Sync, randomBytes, webcrypto } from 'node:crypto';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { request } from 'node:http';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../..'); // packages/daemon

function args(argv) {
  const o = { keep: false };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--keep') o.keep = true;
    else if (a === '--port' || a === '--gate' || a === '--bundle' || a === '--dir') o[a.slice(2)] = argv[++i];
    else throw new Error(`nieznany argument: ${a}`);
  }
  const port = Number(o.port), gate = Number(o.gate);
  for (const [k, v] of [['--port', port], ['--gate', gate]]) {
    if (!Number.isInteger(v) || v < 1025 || v > 65535 || v === 47823 || v === 47824) throw new Error(`${k}: port 1025–65535, nigdy 47823/47824`);
  }
  if (port === gate) throw new Error('--port i --gate muszą się różnić');
  return { ...o, port, gate };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const b64u = (b) => Buffer.from(b).toString('base64url');
const hex = (n) => randomBytes(n).toString('hex');

function http(port, method, path, { headers = {}, body, host = `127.0.0.1:${port}`, signal } = {}) {
  return new Promise((resolve, reject) => {
    const r = request({ host: '127.0.0.1', port, method, path, agent: false, signal, headers: { Host: host, ...headers } }, (res) => {
      const parts = [];
      res.on('data', (c) => parts.push(c));
      res.on('end', () => {
        const text = Buffer.concat(parts).toString('utf8');
        let json = null;
        try { json = JSON.parse(text); } catch { /* tekst */ }
        resolve({ status: res.statusCode ?? 0, json });
      });
    });
    r.on('error', reject);
    if (body !== undefined) r.write(body);
    r.end();
  });
}

async function until(check, ms, what) {
  const end = Date.now() + ms;
  for (;;) {
    try { if (await check()) return; } catch { /* jeszcze nie */ }
    if (Date.now() > end) throw new Error(`${what}: brak w ${ms} ms`);
    await sleep(50);
  }
}

async function buildBundle(dir) {
  const { DOCKD_BUILD } = await import(pathToFileURL(join(root, 'esbuild.config.mjs')).href);
  const esbuild = 'esbuild';
  const { build } = await import(esbuild);
  const out = join(dir, 'dockd.cjs');
  await build({ ...DOCKD_BUILD, outfile: out });
  return out;
}

const WORDS = ['amber', 'birch', 'cedar', 'delta', 'ember', 'fjord', 'grove', 'harbor', 'island', 'juniper', 'kestrel', 'lantern', 'meadow', 'north', 'orchid', 'pebble'];
function makePassword() {
  const pick = () => WORDS[randomBytes(1)[0] % WORDS.length];
  return `${pick()} ${pick()} ${pick()} ${randomBytes(1)[0] % 90 + 10}`;
}

async function macEcdhPub() {
  const k = await webcrypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
  const j = await webcrypto.subtle.exportKey('jwk', k.publicKey);
  return { kty: 'EC', crv: 'P-256', x: j.x, y: j.y };
}

export async function startSandbox(opts) {
  const dir = opts.dir ?? mkdtempSync('/private/tmp/mc-remote-sbx-');
  mkdirSync(dir, { recursive: true });
  mkdirSync(join(dir, 'codex'), { recursive: true });
  writeFileSync(join(dir, 'settings.json'), JSON.stringify({ version: 1, bins: { claude: null } }));
  const bundle = opts.bundle ?? await buildBundle(dir);
  const child = spawn(process.execPath, [bundle, 'run'], {
    env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, CODEX_HOME: join(dir, 'codex'), MC_DOCK_PORT: String(opts.port),
      MC_DOCK_REMOTE_PORT: String(opts.gate), MC_DOCK_SUPERVISOR: 'stdin', MC_DOCK_NOTIFY: '0', MC_DOCK_OFFLINE: '1', LANG: 'en_US.UTF-8' },
    stdio: ['pipe', 'ignore', 'ignore'],
  });
  const exited = new Promise((r) => child.on('exit', (code) => r(code)));
  const timers = new Set();
  const aborts = new Set();
  let stopping = false;

  const stop = async () => {
    if (stopping) return;
    stopping = true;
    for (const t of timers) clearTimeout(t), clearInterval(t);
    for (const a of aborts) a.abort();
    try { child.stdin.end(); } catch { /* już zamknięta */ }
    const code = await Promise.race([exited, sleep(3000).then(() => 'timeout')]);
    if (code === 'timeout' && child.exitCode === null) { child.kill('SIGKILL'); await exited; }
    if (!opts.keep && !opts.dir) rmSync(dir, { recursive: true, force: true });
  };

  try {
    await until(async () => (await http(opts.port, 'GET', '/api/health')).json?.mode === 'daemon', 20_000, 'dockd /api/health');
    const password = opts.password ?? makePassword();
    const salt = randomBytes(16);
    const iter = 100_000;
    const hash = pbkdf2Sync(Buffer.from(password.normalize('NFC'), 'utf8'), salt, iter, 32, 'sha256');
    const origin = `http://localhost:${opts.gate}`;
    const now = Date.now();
    const state = {
      v: 1, rev: 1, ack: 0, enabled: true, origin, tailnetOnly: true,
      mac: { id: `mac_${hex(8)}`, name: 'Studio Mac', ecdhPub: await macEcdhPub() },
      sessionKey: b64u(randomBytes(32)),
      account: { id: `acct_${hex(8)}`, email: null, password: { alg: 'pbkdf2-sha256', iter, salt: b64u(salt), hash: b64u(hash), setAt: now }, passkeys: [], lock: null },
      devices: [], push: { enabled: false, vapid: null, subs: [] },
    };
    let frameN = 0;
    const sendState = (st) => { child.stdin.write(JSON.stringify({ t: 'remote.state', v: 1, n: ++frameN, state: st }) + '\n'); };
    const gateUp = () => http(opts.gate, 'GET', '/r/', { host: `localhost:${opts.gate}` }).then((r) => r.status === 200, () => false);
    const supKey = b64u(randomBytes(32));
    const decided = [];
    child.stdin.write(JSON.stringify({ t: 'remote.hello', v: 1, supKey }) + '\n');
    const enable = async ({ freshKey = false } = {}) => {
      if (freshKey) state.sessionKey = b64u(randomBytes(32));
      state.enabled = true; state.rev++;
      sendState(state);
      await until(gateUp, 10_000, 'furtka');
    };
    const disable = async () => {
      state.enabled = false; state.rev++;
      sendState(state);
      await until(async () => !(await gateUp()), 10_000, 'furtka zamknięta');
    };
    const revoke = (device) => {
      state.devices = state.devices.filter((d) => d.id !== device.id).concat([{ ...device, revokedAt: Date.now() }]);
      state.rev++;
      sendState(state);
    };
    if (opts.enable !== false) await enable();

    // Jawny lease widza tablicy (odnawiany co 10 s, lease = 20 s).
    const lease = () => http(opts.port, 'POST', '/api/viewer', { headers: { 'Content-Type': 'application/json', 'X-MC-Dock': '1' },
      body: JSON.stringify({ viewerId: 'sandbox-holder-000000000001', ready: true }) }).catch(() => undefined);
    await lease();
    const li = setInterval(lease, 10_000);
    li.unref?.();
    timers.add(li);

    const sessions = [
      { name: 'Docs', sid: '0d0c5000-0000-4000-8000-00000000d0c5', tool: 'AskUserQuestion',
        input: { questions: [{ question: 'Which heading style should the guide use?', header: 'Headings',
          options: [{ label: 'Sentence case', description: 'Only the first word capitalised' }, { label: 'Title Case' }, { label: 'Keep as is' }], multiSelect: false }] } },
      { name: 'Landing', sid: '1a2d1000-0000-4000-8000-0000001a2d10', tool: 'Bash',
        input: { command: 'npm run build -- --verbose', description: 'Rebuild the landing page' } },
    ];
    const arm = (s) => {
      if (stopping) return;
      const ac = new AbortController();
      aborts.add(ac);
      current?.set(s.name, ac);
      const body = JSON.stringify({ session_id: s.sid, hook_event_name: 'PermissionRequest', cwd: join(dir, 'work', s.name), permission_mode: 'default',
        tool_name: s.tool, tool_input: s.input, transcript_path: join(dir, 'work', `${s.name}.jsonl`), tool_use_id: `toolu_${hex(8)}` });
      http(opts.port, 'POST', '/hook/decide', { headers: { 'Content-Type': 'application/json', 'X-MC-Dock': '1' }, body, signal: ac.signal })
        .then((r) => {
          aborts.delete(ac);
          if (stopping) return;
          const d = r.json?.hookSpecificOutput?.decision;
          const line = { ev: 'decided', agent: s.name, behavior: d?.behavior ?? null, ...(d?.updatedInput?.answers ? { answers: d.updatedInput.answers } : {}) };
          decided.push(line);
          if (!opts.quiet) process.stdout.write(JSON.stringify(line) + '\n');
          const t = setTimeout(() => { timers.delete(t); arm(s); }, 1500);
          timers.add(t);
        }, () => { aborts.delete(ac); });
    };
    const current = new Map();
    for (const s of sessions) arm(s);
    // Obie decyzje widoczne w migawce tablicy, zanim ogłosimy gotowość.
    await until(async () => {
      const a = (await http(opts.port, 'GET', '/api/agents?monitor=1')).json?.agents ?? [];
      return sessions.every((s) => a.some((x) => x.id === `c:${s.sid}` && x.request));
    }, 10_000, 'sesje Docs i Landing');
    const byName = (name) => { const x = sessions.find((q) => q.name === name); if (!x) throw new Error(`brak sesji ${name}`); return x; };
    const control = {
      enable, disable, revoke, state: () => structuredClone(state),
      /** Tylko do przeszukania logów po przebiegu (S14) — nigdy nie wypisywane. */
      secrets: () => ({ supKey }),
      setInput: (name, input, tool) => { const x = byName(name); x.input = input; if (tool) x.tool = tool; },
      /** Przerywa bieżący hook sesji (decyzja znika) i zadaje pytanie od nowa — nowy requestId. */
      rearm: (name) => { const x = byName(name); const ac = current.get(name); if (ac) { ac.abort(); aborts.delete(ac); } arm(x); },
      addSession: (def) => { sessions.push(def); arm(def); },
      /** Sesja z samego SessionStart (bez decyzji i bez terminala): na telefonie „Can’t reach this agent”. */
      observe: (name, sid) => http(opts.port, 'POST', '/hook/observe', { headers: { 'Content-Type': 'application/json', 'X-MC-Dock': '1' },
        body: JSON.stringify({ session_id: sid, hook_event_name: 'SessionStart', source: 'startup', cwd: join(dir, 'work', name),
          transcript_path: join(dir, 'work', `${name}.jsonl`) }) }),
    };
    return { info: { origin, password, mainPort: opts.port, gatePort: opts.gate, pid: child.pid, dir }, stop, exited, control, decided };
  } catch (e) {
    await stop();
    throw e;
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const o = args(process.argv.slice(2));
  const sb = await startSandbox(o);
  process.stdout.write(JSON.stringify(sb.info) + '\n');
  let done = false;
  const quit = async () => {
    if (done) return;
    done = true;
    await sb.stop();
    process.exit(0);
  };
  process.on('SIGTERM', quit);
  process.on('SIGINT', quit);
  // Usługa padła sama → kończymy też (bez osieroconych procesów).
  sb.exited.then(() => { if (!done) { done = true; process.exit(1); } });
}
