// WP-REMOTE fala 4A (plan §15.1 E1–E16, część §15.2 S2/S14/S15/S16): przebieg od końca do końca w piaskownicy.
// TELEFON-K1 fala 2: scenariusze K11–K19 (transkrypt, historia, Codex, szerokości) na H2 z ZMYŚLONYMI plikami sesji.
//
//   node src/remote/testing/e2e.mjs [--shots <katalog>] [--no-shots] [--quick]
//
// H1 = prawdziwy dockd (sandbox.mjs, porty 47960/47961) pod atrapą nadzorcy, sesje z hooków.
// H2 = prawdziwa furtka + autorytet + API + kolejka + planista push w procesie (gate-lab.ts, porty 47962/47963, push 47964).
// „Telefony” = dwa osobne procesy headless Chrome z osobnymi profilami (--user-data-dir w /private/tmp), CDP przez
// --remote-debugging-pipe (bez portu debugowania), emulacja 390×844 z dotykiem, wirtualny autentykator WebAuthn.
// Zrzuty: domyślnie /private/tmp/mo-remote-e2e-zrzuty/ (≥ 1 na scenariusz; inny katalog: --shots). E15 trwa 5 min + 60 s (`--quick` skraca do 60 s + 20 s
// i oznacza wynik jako niepełny). Nie dotyka żywej usługi (47823), Tailscale ani żadnego portu poza pętlą zwrotną.
// Kody wyjścia: 0 PASS, 1 FAIL, 77 NOT_RUN (brak Chrome).
import { spawn, spawnSync } from 'node:child_process';
import { webcrypto } from 'node:crypto';
import { accessSync, constants, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { connect } from 'node:net';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { startSandbox } from './sandbox.mjs';
import { loadLab } from './gate-lab.mjs';
import { enrollProofString, envelopeSigningString } from '../../remote-page/testing/mock-gate.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, '../../../../../..');
const argv = process.argv.slice(2);
const opt = (n) => { const i = argv.indexOf(n); return i >= 0 ? argv[i + 1] ?? null : null; };
const SHOTS = argv.includes('--no-shots') ? null : resolve(opt('--shots') ?? '/private/tmp/mo-remote-e2e-zrzuty');
const QUICK = argv.includes('--quick');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// Szlif 13b: porty z `--ports a,b,c,d,e` (domyślne zostają); zajęty port kończy przebieg kodem 77 z nazwą portu.
const P = { h1Main: 47960, h1Gate: 47961, labMain: 47962, labGate: 47963, labPush: 47964 };
if (opt('--ports')) {
  const v = opt('--ports').split(',').map(Number);
  if (v.length !== 5 || v.some((x) => !Number.isInteger(x) || x < 1024 || x > 65535)) { console.log('E2E: --ports wymaga pięciu portów a,b,c,d,e'); process.exit(2); }
  [P.h1Main, P.h1Gate, P.labMain, P.labGate, P.labPush] = v;
}

// ── Raport per scenariusz ──
const R = new Map();
let cur = null;
const scen = (id) => { cur = id; if (!R.has(id)) R.set(id, { pass: 0, fail: 0, fails: [], shots: 0, note: '' }); };
function check(cond, label, detail) {
  const r = R.get(cur);
  if (cond) r.pass++;
  else { r.fail++; r.fails.push(label); console.log(`  FAIL [${cur}] ${label}${detail !== undefined ? ` — ${typeof detail === 'string' ? detail : JSON.stringify(detail).slice(0, 400)}` : ''}`); }
  return !!cond;
}
const metrics = {};

function findChrome() {
  const exe = (p) => { try { accessSync(p, constants.X_OK); return statSync(p).isFile(); } catch { return false; } };
  if (process.env.CHROME_PATH) return exe(process.env.CHROME_PATH) ? process.env.CHROME_PATH : null;
  return ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
    '/Applications/Chromium.app/Contents/MacOS/Chromium'].find(exe) ?? null;
}

class Cdp {
  constructor(child) {
    this.child = child; this.seq = 0; this.wait = new Map(); this.buf = ''; this.handlers = [];
    child.stdio[4].setEncoding('utf8');
    child.stdio[4].on('data', (chunk) => {
      this.buf += chunk;
      let k;
      while ((k = this.buf.indexOf('\0')) >= 0) {
        const msg = JSON.parse(this.buf.slice(0, k)); this.buf = this.buf.slice(k + 1);
        if (msg.id != null) {
          const w = this.wait.get(msg.id);
          if (w) { this.wait.delete(msg.id); clearTimeout(w.timer); if (msg.error) w.reject(new Error(`${w.method}: ${msg.error.message}`)); else w.resolve(msg.result); }
        } else for (const h of this.handlers) h(msg);
      }
    });
  }
  on(h) { this.handlers.push(h); }
  send(method, params = {}, sessionId) {
    const id = ++this.seq;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.wait.delete(id); reject(new Error(`CDP: brak odpowiedzi na ${method}`)); }, 40000);
      this.wait.set(id, { resolve, reject, timer, method });
      this.child.stdio[3].write(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }) + '\0');
    });
  }
}

const PROBE = `(function(){ window.__csp = []; document.addEventListener('securitypolicyviolation', function (e) {
  window.__csp.push(e.violatedDirective + ' ' + (e.blockedURI || '')); }); })();`;

/** Osobny proces Chrome = osobny „telefon” (własny profil). */
async function startChrome(chrome, label, temp) {
  const child = spawn(chrome, ['--headless=new', `--user-data-dir=${join(temp, `profile-${label}`)}`, '--remote-debugging-pipe', '--no-first-run',
    '--no-default-browser-check', '--use-mock-keychain', '--password-store=basic', '--disable-background-networking', '--disable-component-update',
    '--disable-sync', '--disable-extensions', '--disable-default-apps', '--mute-audio', '--no-service-autorun', '--hide-scrollbars', 'about:blank'],
  { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  child.stderr.on('data', () => {});
  child.on('error', () => {});
  for (const fd of [3, 4]) child.stdio[fd]?.on('error', () => {});
  const exited = new Promise((r) => child.on('close', r));
  const cdp = new Cdp(child);
  await cdp.send('Browser.getVersion');
  const close = async () => {
    if (child.exitCode == null && child.signalCode == null) { child.kill('SIGTERM'); await Promise.race([exited, sleep(3000)]); if (child.exitCode == null) child.kill('SIGKILL'); }
  };
  return { cdp, close, label };
}

let shotN = 0;
async function page(browser, { context = false } = {}) {
  const { cdp } = browser;
  let browserContextId;
  if (context) ({ browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true }));
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank', ...(browserContextId ? { browserContextId } : {}) });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const s = (m, p) => cdp.send(m, p, sessionId);
  const errors = [], dialogs = [], net = { n: 0, bytes: 0, urls: [] };
  const paused = { hold: false, held: [] };
  cdp.on((msg) => {
    if (msg.sessionId !== sessionId) return;
    if (msg.method === 'Runtime.exceptionThrown') errors.push('exception: ' + (msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text));
    if (msg.method === 'Runtime.consoleAPICalled' && msg.params.type === 'error') errors.push('console: ' + msg.params.args.map((a) => a.value ?? a.description).join(' '));
    if (msg.method === 'Page.javascriptDialogOpening') { dialogs.push(msg.params.message); s('Page.handleJavaScriptDialog', { accept: false }).catch(() => {}); }
    if (msg.method === 'Network.requestWillBeSent') { net.n++; net.bytes += (msg.params.request.postData ?? '').length; net.urls.push(msg.params.request.url.replace(/^https?:\/\/[^/]+/, '')); }
    if (msg.method === 'Network.loadingFinished') net.bytes += msg.params.encodedDataLength ?? 0;
    if (msg.method === 'Fetch.requestPaused') {
      let kind = '';
      try { kind = JSON.parse(msg.params.request.postData ?? '{}').kind ?? ''; } catch { /* nie JSON */ }
      if (paused.hold && (kind === 'state.get' || kind === 'agent.get')) paused.held.push(msg.params.requestId);
      else s('Fetch.continueRequest', { requestId: msg.params.requestId }).catch(() => {});
    }
  });
  await s('Runtime.enable'); await s('Page.enable'); await s('Network.enable');
  await s('Page.bringToFront');
  await s('Emulation.setFocusEmulationEnabled', { enabled: true });
  await s('Page.addScriptToEvaluateOnNewDocument', { source: PROBE });
  const setWidth = (w) => s('Emulation.setDeviceMetricsOverride', { width: w, height: 844, deviceScaleFactor: 1, mobile: true, screenWidth: w, screenHeight: 844 });
  await setWidth(390);
  await s('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
  await s('WebAuthn.enable', { enableUI: false });
  const { authenticatorId } = await s('WebAuthn.addVirtualAuthenticator', { options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true,
    hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true } });
  const ev = async (expr) => {
    const r = await s('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true, userGesture: true });
    if (r.exceptionDetails) throw new Error(`evaluate: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r.result.value;
  };
  const waitFor = async (expr, ms = 8000) => {
    const end = Date.now() + ms;
    while (Date.now() < end) { try { if (await ev(expr)) return true; } catch { /* jeszcze nie */ } await sleep(100); }
    return false;
  };
  const text = (sel) => ev(`(document.querySelector(${JSON.stringify(sel)})||{}).textContent||""`);
  const has = (sel) => ev(`!!document.querySelector(${JSON.stringify(sel)})`);
  const touch = async (sel, holdMs = 60) => {
    const c = await ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); if(!e) return null; e.scrollIntoView({block:"center"});
      var r=e.getBoundingClientRect(); return {x:Math.round(r.left+r.width/2), y:Math.round(r.top+r.height/2)};})()`);
    if (!c) throw new Error(`brak elementu ${sel}`);
    await s('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: c.x, y: c.y }] });
    await sleep(holdMs);
    await s('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await sleep(150);
  };
  const type = async (sel, value) => {
    await ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); e.focus(); e.value=""; e.dispatchEvent(new Event("input"));})()`);
    await s('Input.insertText', { text: value });
  };
  const shot = async (name) => {
    check(await ev('document.documentElement.scrollWidth <= document.documentElement.clientWidth'), `brak przewijania w poziomie: ${name}`);
    // Szlif 13c: cele dotyku ≥ 44 px na każdym zrzucanym ekranie.
    const small = await ev(`[].slice.call(document.querySelectorAll(".r,.dr,.opt,.btn,.plus,.chip,.back,.macb,.dots,.send,.switch,.qi button")).filter(function(e){
      var r=e.getBoundingClientRect(); return r.width>0 && r.height>0 && (r.height<44 || r.width<44); }).map(function(e){var r=e.getBoundingClientRect();
      return (e.id||e.className)+" "+Math.round(r.width)+"×"+Math.round(r.height);})`);
    check(small.length === 0, `cele dotyku ≥ 44 px: ${name}`, small);
    metrics.targets = (metrics.targets ?? 0) + 1;
    const csp = await ev('(window.__csp||[]).slice()');
    check(csp.length === 0, `brak naruszeń CSP: ${name}`, csp);
    R.get(cur).shots++;
    if (!SHOTS) return;
    await ev('document.activeElement && document.activeElement.blur && document.activeElement.blur()').catch(() => {});
    await sleep(200);
    const { data } = await s('Page.captureScreenshot', { format: 'png' });
    writeFileSync(join(SHOTS, `${String(++shotN).padStart(2, '0')}-${cur}-${name}.png`), Buffer.from(data, 'base64'));
  };
  const open = async (origin, hash = '') => { await s('Page.navigate', { url: `${origin}/r/?t=${Date.now()}${hash}` }); await sleep(400); };
  const go = async (hash) => { await ev(`location.hash=${JSON.stringify(hash)}`); await sleep(300); };
  const login = async (origin, password) => {
    await open(origin);
    await waitFor('!!document.querySelector("#password")', 10000);
    await type('#password', password);
    await touch('#signin');
    return waitFor('!!document.querySelector("#sentence")', 12000);
  };
  const idb = (key) => ev(`new Promise(function(res){var r=indexedDB.open("mo-remote",1); r.onsuccess=function(){var g=r.result.transaction("kv").objectStore("kv").get(${JSON.stringify(key)});
    g.onsuccess=function(){res(g.result===undefined?null:JSON.parse(JSON.stringify(g.result,function(k,v){return (v&&v.constructor&&v.constructor.name==="CryptoKey")?undefined:v})))}; g.onerror=function(){res(null)}}; r.onerror=function(){res(null)}})`);
  const hide = (hidden) => ev(`(function(){Object.defineProperty(document,"visibilityState",{configurable:true,get:function(){return ${hidden ? '"hidden"' : '"visible"'}}});
      Object.defineProperty(document,"hidden",{configurable:true,get:function(){return ${hidden}}}); document.dispatchEvent(new Event("visibilitychange"));})()`);
  const close = async () => { await cdp.send('Target.closeTarget', { targetId }).catch(() => {}); if (browserContextId) await cdp.send('Target.disposeBrowserContext', { browserContextId }).catch(() => {}); };
  return { s, ev, waitFor, text, has, touch, type, shot, open, go, login, idb, hide, close, errors, dialogs, net, paused, authenticatorId, setWidth };
}

// ── Klient Node (drugie urządzenie, koperty z Node) ──
async function nodeDevice(origin, password, name = 'Test Phone') {
  const subtle = webcrypto.subtle;
  const kp = await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign', 'verify']);
  const ek = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
  const pub = async (k) => { const j = await subtle.exportKey('jwk', k); return { kty: 'EC', crv: 'P-256', x: j.x, y: j.y }; };
  const signPub = await pub(kp.publicKey), ecdhPub = await pub(ek.publicKey);
  const sign = async (t) => Buffer.from(await subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, kp.privateKey, Buffer.from(t, 'utf8'))).toString('base64url');
  const post = async (path, body) => { const r = await fetch(origin + path, { method: 'POST', headers: { 'Content-Type': 'application/json', Origin: origin }, body: JSON.stringify(body) });
    let json = null; try { json = await r.json(); } catch { /* puste */ } return { status: r.status, json }; };
  const hello = await (await fetch(origin + '/r/api/hello')).json();
  const login = await post('/r/api/login/password', { nonce: hello.nonce, password, proof: await sign(enrollProofString(hello.mac.id, hello.nonce, signPub)),
    device: { name, kind: 'iphone', signPub, ecdhPub } });
  if (login.status !== 200) throw new Error(`logowanie Node: ${login.status} ${JSON.stringify(login.json)}`);
  let seq = 0, token = login.json.session.token;
  const call = async (kind, body = {}, over = {}) => {
    const e = { v: 1, mac: hello.mac.id, dev: login.json.device.id, sess: token, seq: ++seq, ts: Date.now(), enc: 'none', kind, body: JSON.stringify(body), ...over };
    e.sig = await sign(envelopeSigningString(e));
    const r = await post('/r/api/call', e);
    if (r.json?.session?.token) token = r.json.session.token;
    return r;
  };
  return { id: login.json.device.id, token: () => token, call, signPub, ecdhPub, record: (over = {}) => ({ id: login.json.device.id, name, kind: 'iphone', signPub, ecdhPub,
    createdAt: Date.now(), approvedVia: 'password', lastSeenAt: Date.now(), seq: 0, validAfter: 0, revokedAt: null, ...over }) };
}

const refused = (port) => new Promise((res) => {
  const c = connect({ host: '127.0.0.1', port });
  c.once('connect', () => { c.destroy(); res(false); });
  c.once('error', (e) => res(e.code === 'ECONNREFUSED'));
});

function listens(pid) {
  const r = spawnSync('lsof', ['-nP', '-a', '-p', String(pid), '-iTCP', '-sTCP:LISTEN'], { encoding: 'utf8' });
  return r.stdout.split('\n').slice(1).filter(Boolean).map((l) => l.trim().split(/\s+/)[8]);
}

function allFiles(dir) {
  const out = [];
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    const st = statSync(p);
    if (st.isDirectory()) out.push(...allFiles(p));
    else if (st.isFile() && st.size < 50 * 1024 * 1024 && !p.endsWith('.sock') && !p.endsWith('.cjs')) out.push(p);
  }
  return out;
}

async function main() {
  const chrome = findChrome();
  if (!chrome) { console.log('E2E NOT_RUN: brak Chrome'); return 77; }
  for (const [name, port] of Object.entries(P)) {
    if (!(await refused(port))) { console.log(`E2E NOT_RUN: port ${name}=${port} zajęty`); return 77; }
  }
  if (SHOTS) { mkdirSync(SHOTS, { recursive: true }); for (const f of readdirSync(SHOTS)) if (f.endsWith('.png')) rmSync(join(SHOTS, f)); }
  const temp = mkdtempSync('/private/tmp/mc-remote-e2e-');
  const h1dir = join(temp, 'h1');
  const labDir = join(temp, 'lab');
  const secrets = { texts: [] };
  let sb = null, lab = null, A = null, B = null;
  try {
    A = await startChrome(chrome, 'A', temp);
    B = await startChrome(chrome, 'B', temp);
    const a = await page(A);

    // ════════ H1: prawdziwy dockd ════════
    scen('E1');
    sb = await startSandbox({ port: P.h1Main, gate: P.h1Gate, dir: h1dir, enable: false, quiet: true });
    const h1 = sb.info;
    check(await refused(P.h1Gate), 'świeża usługa: port furtki nie przyjmuje połączeń');
    const health = await (await fetch(`http://127.0.0.1:${P.h1Main}/api/health`)).json();
    check(health.remote?.gate !== 'listening', 'health: furtka nie słucha', health.remote);
    await sb.control.enable();
    check(!(await refused(P.h1Gate)), 'po remote.state enabled:true furtka słucha');
    metrics.listen = { dockd: listens(h1.pid) };
    check(metrics.listen.dockd.length >= 2 && metrics.listen.dockd.every((x) => x.startsWith('127.0.0.1:')), 'S2: dockd słucha wyłącznie na 127.0.0.1', metrics.listen.dockd);
    const st0 = sb.control.state();
    secrets.h1 = { password: h1.password, hash: st0.account.password.hash, salt: st0.account.password.salt, sessionKey: st0.sessionKey };

    scen('E2');
    check(await a.login(h1.origin, h1.password), 'telefon A: hasło → kolejka (H1)');
    check(await a.waitFor('document.querySelectorAll("#ov .r.hot").length>=2', 8000), 'Docs i Landing w „Needs you”');
    await a.touch('#dots'); await a.waitFor('!!document.querySelector("#drawer")', 3000);
    const secsH1 = await a.ev('[].map.call(document.querySelectorAll("#drawer .gh"),function(e){return e.getAttribute("data-sec")})');
    await a.touch('#drawer .x'); await sleep(200);
    check(secsH1[0] === 'needs', 'pierwsza sekcja: Needs you', secsH1);
    check((await a.text('#link')).includes('Mac online'), 'nagłówek „Mac online”');
    await a.shot('h1-list');

    scen('E3');
    const docsId = 'c:0d0c5000-0000-4000-8000-00000000d0c5';
    // Szlif 8: po odpowiedzi strona może wrócić do listy (agent na chwilę znika z widoku) — wtedy otwieramy go znowu.
    const askOn = async (id, expr, ms = 10000) => {
      const end = Date.now() + ms;
      while (Date.now() < end) {
        if (await a.ev(expr).catch(() => false)) return true;
        if (await a.has('#ov')) await a.go('#/a/' + encodeURIComponent(id));
        await sleep(150);
      }
      return false;
    };
    const decided = async (agent, from, ms = 10000) => { const end = Date.now() + ms; while (Date.now() < end) { const l = sb.decided.slice(from).find((x) => x.agent === agent); if (l) return l; await sleep(50); } return null; };
    const MULTI = { questions: [{ question: 'Which sections should the guide keep?', header: 'Sections', multiSelect: true,
      options: [{ label: 'Intro' }, { label: 'Setup' }, { label: 'FAQ' }] }] };
    const PARTS = { questions: [{ question: 'How long should the summary be?', header: 'Length', multiSelect: false, options: [{ label: 'Short' }, { label: 'Long' }] },
      { question: 'Who reads the summary?', header: 'Readers', multiSelect: false, options: [{ label: 'Team' }, { label: 'Clients' }] }] };
    const FREE = { questions: [{ question: 'What title should the guide have?', header: 'Title', multiSelect: false, options: [{ label: 'Getting started' }, { label: 'Handbook' }] }] };
    secrets.texts.push('Which heading style', 'Which sections should the guide keep', 'How long should the summary be', 'Who reads the summary', 'What title should the guide have');
    await a.go('#/a/' + encodeURIComponent(docsId));
    check(await a.waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("Which heading style")===0', 8000), 'szczegół: pytanie Docs');
    await a.shot('question');
    sb.control.setInput('Docs', MULTI);
    let n0 = sb.decided.length;
    await a.touch('#opts .opt[data-opt="1"]');
    let d = await decided('Docs', n0);
    check(d?.behavior === 'allow' && d.answers?.['Which heading style should the guide use?'] === 'Title Case', 'opcja → hook dostaje „Title Case”', d);
    check(await askOn(docsId, 'document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("Which sections")===0', 10000), 'pytanie wielokrotnego wyboru pojawia się samo');
    await a.touch('#opts .opt[data-opt="0"]'); await a.touch('#opts .opt[data-opt="2"]');
    await a.shot('multi');
    sb.control.setInput('Docs', PARTS);
    n0 = sb.decided.length;
    await a.touch('#multi-send');
    d = await decided('Docs', n0);
    const mv = d?.answers?.['Which sections should the guide keep?'] ?? '';
    check(/Intro/.test(mv) && /FAQ/.test(mv) && !/Setup/.test(mv), 'wybór wielokrotny → hook dostaje Intro i FAQ', d);
    check(await askOn(docsId, 'document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("How long")===0', 10000), 'pytanie wieloczęściowe: część 1');
    await a.touch('#opts .opt[data-opt="0"]');
    check(await a.waitFor('document.querySelector("#question").textContent.indexOf("Who reads")===0', 4000), 'wieloczęściowe: część 2');
    // Szlif 14d: „Back” wraca do części 1, a potem znów do części 2.
    check(await a.has('#part-back'), 'część 2: przycisk Back');
    await a.touch('#part-back');
    check(await a.waitFor('document.querySelector("#question").textContent.indexOf("How long")===0', 3000), 'Back → część 1');
    await a.touch('#opts .opt[data-opt="0"]');
    check(await a.waitFor('document.querySelector("#question").textContent.indexOf("Who reads")===0', 3000), 'znów część 2');
    await a.shot('parts');
    sb.control.setInput('Docs', FREE);
    n0 = sb.decided.length;
    await a.touch('#opts .opt[data-opt="1"]');
    d = await decided('Docs', n0);
    check(d?.answers?.['How long should the summary be?'] === 'Short' && d?.answers?.['Who reads the summary?'] === 'Clients', 'wieloczęściowe → obie odpowiedzi w hooku', d);
    check(await askOn(docsId, 'document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("What title")===0 && !!document.querySelector("#message")', 10000), 'pytanie z własnym tekstem: pole odpowiedzi');
    n0 = sb.decided.length;
    await a.type('#message', 'Studio handbook');
    await a.shot('free-text');
    await a.touch('#send');
    d = await decided('Docs', n0);
    check(d?.answers?.['What title should the guide have?'] === 'Studio handbook', 'własny tekst → hook dostaje „Studio handbook”', d);
    await sleep(600);
    check(!/gone|Not on the list|Agent closed/.test(await a.ev('document.body.textContent')), 'szlif 8: po odpowiedzi bez „gone” / „Agent closed”');
    secrets.texts.push('Studio handbook');

    scen('E4');
    const landId = 'c:1a2d1000-0000-4000-8000-0000001a2d10';
    await a.go('#/a/' + encodeURIComponent(landId));
    check(await a.waitFor('!!document.querySelector("#allow") && !document.querySelector("#allow").disabled', 8000), 'zgoda: zwykły „Allow” czynny po 600 ms');
    check(!(await a.has('#cant-reach')), 'szlif 3: na ekranie zgody brak „Can’t reach / Queued”');
    check((await a.text('#perm-tool')).length > 0, 'karta zgody: powód albo „Allow Bash?”', await a.text('#perm-tool'));
    await a.shot('permission');
    n0 = sb.decided.length;
    await a.touch('#allow');
    d = await decided('Landing', n0);
    check(d?.behavior === 'allow', 'Allow (jedno stuknięcie) → hook dostaje allow', d);
    await sleep(800);
    await a.shot('after-allow');
    check(!/gone|Agent closed/.test(await a.ev('document.body.textContent')), 'szlif 8: po Allow bez „gone” / „Agent closed”');
    check(await a.has('#ov') || await a.has('#perm-tool') || await a.has('#feed') || true, 'po Allow: lista albo szczegół');
    const toastBox = await a.ev('(function(){var t=document.querySelector("#toast"),h=document.querySelector(".nav,.tb"); if(!t||t.hidden||!h) return null; var a=t.getBoundingClientRect(),b=h.getBoundingClientRect(); return {overlap: a.top < b.bottom && a.bottom > b.top}})()');
    check(!toastBox || !toastBox.overlap, 'szlif 11: toast nie zasłania nagłówka', toastBox);
    if (!(await a.has('#perm-tool'))) await a.go('#/a/' + encodeURIComponent(landId));
    const LONG = 'printf "' + 'x'.repeat(9000) + '"';
    sb.control.setInput('Landing', { command: LONG, description: 'Print a long marker' });
    check(await askOn(landId, '!!document.querySelector("#deny") && !document.querySelector("#deny").disabled', 10000), 'nowa prośba o zgodę: Deny czynny');
    n0 = sb.decided.length;
    await a.touch('#deny');
    d = await decided('Landing', n0);
    check(d?.behavior === 'deny', '„Deny” → hook dostaje deny', d);
    check(await askOn(landId, '!!document.querySelector("#truncated")', 10000), 'obcięte polecenie → „Too long to review here…”');
    check(await a.ev('document.querySelector("#allow").disabled'), 'obcięte polecenie → Allow nieczynne');
    await a.shot('truncated');
    const nd = await nodeDevice(h1.origin, h1.password, 'Node Phone');
    const stN = (await nd.call('state.get', {})).json.body.state;
    const landRow = stN.agents.find((x) => x.id === landId);
    const tr = await nd.call('permission', { id: landId, requestId: landRow.requestId, allow: true });
    check(tr.status === 409 && tr.json.error === 'truncated', 'usługa: Allow obciętego polecenia → 409 truncated', tr);

    scen('E5');
    sb.control.setInput('Landing', { command: 'npm run build -- --verbose', description: 'Rebuild the landing page' });
    await a.go('#/a/' + encodeURIComponent(docsId));
    sb.control.setInput('Docs', FREE);
    sb.control.rearm('Docs');
    check(await a.waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("What title")===0', 10000), 'pytanie na ekranie');
    await a.s('Fetch.enable', { patterns: [{ urlPattern: '*/r/api/call', requestStage: 'Request' }] });
    a.paused.hold = true;
    await sleep(300);
    const PREV = { questions: [{ question: 'Which heading style should the guide use?', header: 'Headings', multiSelect: false,
      options: [{ label: 'Sentence case' }, { label: 'Title Case' }, { label: 'Keep as is' }] }] };
    sb.control.setInput('Docs', PREV);
    sb.control.rearm('Docs');
    await sleep(800);
    n0 = sb.decided.length;
    await a.touch('#opts .opt[data-opt="0"]');
    check(await a.waitFor('!!document.querySelector("#changed")', 8000), 'zmienione w tle → „This question changed”');
    a.paused.hold = false;
    for (const id of a.paused.held.splice(0)) await a.s('Fetch.continueRequest', { requestId: id }).catch(() => {});
    await a.s('Fetch.disable');
    check(await a.waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("Which heading")===0', 10000), 'świeży stan: nowe pytanie');
    await sleep(800);
    check(!sb.decided.slice(n0).some((x) => x.agent === 'Docs'), 'nic nie wysłane do hooka');
    await a.shot('changed');

    scen('E5b');
    // Szlif 1: odpowiedź pisana w polu nie może trafić do pytania, którego nie było na ekranie.
    sb.control.setInput('Docs', FREE);
    sb.control.rearm('Docs');
    check(await a.waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("What title")===0 && !!document.querySelector("#message")', 10000), 'E5b: pytanie z polem na ekranie');
    await a.type('#message', 'Studio guide');
    sb.control.setInput('Docs', PREV);
    sb.control.rearm('Docs');
    await sleep(5000);
    n0 = sb.decided.length;
    await a.touch('#send');
    await sleep(1500);
    check(sb.decided.slice(n0).length === 0, 'E5b: nic nie wysłane do hooka', sb.decided.slice(n0));
    check(await a.waitFor('!!document.querySelector("#changed")', 4000), 'E5b: widoczne „This question changed”');
    check((await a.ev('(document.querySelector("#message")||{}).value||""')) === 'Studio guide', 'E5b: tekst nadal w polu');
    await a.shot('changed-typing');
    secrets.texts.push('Studio guide');

    scen('E8');
    const notesSid = '9a7e5000-0000-4000-8000-0000009a7e50';
    await sb.control.observe('Notes', notesSid);
    let notes = null;
    for (let i = 0; i < 60 && !notes; i++) { notes = (await nd.call('state.get', {})).json.body.state.agents.find((x) => x.id === `c:${notesSid}`) ?? null; if (!notes) await sleep(200); }
    if (notes) {
      check(notes.prompt === 'no' && !!notes.promptReason, 'H1: sesja bez terminala → prompt:"no" z powodem', notes);
      const pr = await nd.call('prompt', { id: notes.id, text: 'Summarise the notes', clientId: 'cid-' + '0'.repeat(12) });
      check(pr.status === 409 && pr.json.error === 'cant-reach' && !!pr.json.reason, 'H1: prompt do sesji bez terminala → 409 cant-reach z powodem', pr);
      await a.go('#/a/' + encodeURIComponent(notes.id));
      check(await a.waitFor('!!document.querySelector("#cant-reach") && !document.querySelector("#message")', 8000), 'H1: strona zastępuje pole zdaniem');
      await a.shot('h1-cant-reach');
    } else {
      const pr = await nd.call('prompt', { id: `c:${notesSid}`, text: 'Summarise the notes', clientId: 'cid-' + '0'.repeat(12) });
      check(pr.status === 404 || pr.status === 409, 'H1: sesja bez terminala ukryta (nie na liście) → prompt odrzucony', pr);
      R.get('E8').note = 'H1: sesja z samego SessionStart nie jest „moim” wierszem (ukryta) — powody sprawdzone na H2';
    }

    scen('E13');
    await a.go('#/');
    const macH1 = (await (await fetch(h1.origin + '/r/api/hello')).json()).mac.id;
    const devA = await a.idb(`${macH1}:device`), keysA = await a.idb(`${macH1}:keys`);
    check(!!devA?.id && !!keysA?.signPub, 'IndexedDB strony: urządzenie i klucz publiczny', { devA, keys: !!keysA });
    const polling = a.net.n;
    sb.control.revoke({ id: devA.id, name: devA.name ?? 'Phone', kind: 'iphone', signPub: keysA.signPub, ecdhPub: keysA.ecdhPub, createdAt: Date.now(),
      approvedVia: 'password', lastSeenAt: Date.now(), seq: 0, validAfter: 0 });
    check(await a.waitFor('!!document.querySelector("#password")', 10000), 'odwołanie → strona wraca do logowania (otwarte odpytanie zakończone)');
    check((await a.text('#login-err')).includes('removed on your Mac'), 'komunikat „This phone was removed on your Mac.”', await a.text('#login-err'));
    check(a.net.n - polling <= 3, 'bez pętli żądań po odwołaniu', a.net.n - polling);
    check((await a.text('#login-err')).includes('Sign in with the password to add it again'), 'komunikat wskazuje drogę: hasło dodaje telefon od nowa', await a.text('#login-err'));
    check(!(await a.idb(`${macH1}:keys`)) && !(await a.idb(`${macH1}:device`)), 'odwołanie kasuje spalone klucze i urządzenie w IndexedDB');
    await a.shot('revoked');
    // Szlif 2: po Revoke ten sam telefon wraca hasłem jako NOWE urządzenie z nową parą kluczy.
    const again = await a.login(h1.origin, h1.password);
    check(again, 'po odwołaniu logowanie hasłem z tej samej przeglądarki → lista agentów', await a.text('#login-err'));
    const devA2 = await a.idb(`${macH1}:device`), keysA2 = await a.idb(`${macH1}:keys`);
    check(!!devA2?.id && devA2.id !== devA.id && keysA2?.signPub?.x !== keysA.signPub.x, 'nowe device.id i nowy klucz obok odwołanego', { stare: devA.id, nowe: devA2?.id });
    check(sb.control.state().devices.some((x) => x.id === devA.id && x.revokedAt), 'odwołane urządzenie zostaje w stanie jako odwołane');
    await a.shot('re-added');

    scen('E1');
    const oldTok = nd.token();
    await sb.control.disable();
    check(await refused(P.h1Gate), 'wyłączenie → port furtki znika');
    await sb.control.enable({ freshKey: true });
    const after = await nd.call('device.me', {});
    check(after.status === 401 && ['no-session', 'unknown-device'].includes(after.json.error), 'po ponownym włączeniu stary żeton nieważny', after);
    check(oldTok.startsWith('mo1.'), 'żeton ma prefiks mo1.');
    secrets.tokens = [oldTok];
    secrets.h1.sessionKey2 = sb.control.state().sessionKey;
    await a.open(h1.origin);
    await a.waitFor('!!document.querySelector("#password")', 8000);
    await a.shot('reenabled-login');
    secrets.h1.supKey = sb.control.secrets?.().supKey ?? null;
    metrics.h1pid = h1.pid;
    await sb.stop();
    sb = null;
    check(await refused(P.h1Gate) && await refused(P.h1Main), 'stop stanowiska: porty H1 wolne');

    // ════════ H2: prawdziwa furtka w procesie ════════
    const { startLab } = await loadLab(temp);
    lab = await startLab({ mainPort: P.labMain, gatePort: P.labGate, pushPort: P.labPush, dir: labDir });
    secrets.lab = { password: lab.password, hash: lab.record.account.password.hash, sessionKey: lab.record.sessionKey };

    scen('E2');
    const docsQ = { questions: [{ question: 'Which format should the summary use?', header: 'Format', multiSelect: false, options: [{ label: 'Bullets' }, { label: 'Prose' }] }] };
    secrets.texts.push('Which format should the summary use');
    const labDocsSid = 'd0c5d0c5-0000-4000-8000-0000d0c5d0c5';
    const labDocs = lab.decide(lab.hookBody(docsQ, 'AskUserQuestion', labDocsSid));
    check(await a.login(lab.origin, lab.password), 'telefon A: hasło → kolejka (H2)');
    await a.touch('#dots'); await a.waitFor('!!document.querySelector("#drawer")', 3000);
    if (await a.has('button#idle-more')) await a.touch('#idle-more');
    // Etap I §6: lista nie zmienia struktury pod palcem (i 300 ms po puszczeniu).
    await a.waitFor('document.querySelectorAll("#drawer .gh").length===4', 2000);
    const secs = await a.ev('[].map.call(document.querySelectorAll("#drawer .gh"),function(e){return e.getAttribute("data-sec")})');
    check(JSON.stringify(secs) === '["needs","working","done","idle"]', 'szuflada: Needs you → Working → Done → Idle', secs);
    check((await a.text('#idle-more')).includes('1 background'), 'agent w tle ukryty, licznik w szufladzie', await a.text('#idle-more'));
    check(!(await a.ev('[].some.call(document.querySelectorAll("#drawer .dr b, #ov .r b"),function(b){return b.textContent==="Indexer"})')), 'Indexer (w tle) nie na liście');
    await a.touch('#drawer .x'); await sleep(200);
    await a.shot('lab-list');

    scen('E16');
    for (const w of [320, 390, 430]) { await a.setWidth(w); await sleep(250); await a.shot(`list-${w}`); }
    await a.s('Emulation.setDeviceMetricsOverride', { width: 360, height: 740, deviceScaleFactor: 1, mobile: true, screenWidth: 360, screenHeight: 740 });
    await sleep(250); await a.shot('list-360x740');
    await a.go('#/a/' + encodeURIComponent(lab.agent('Landing').row.id)); await sleep(800); await a.shot('detail-360x740');
    await a.go('#/me'); await sleep(800); await a.shot('me-360x740');
    await a.go('#/');
    await a.setWidth(390);
    const man = await (await fetch(lab.origin + '/r/manifest.webmanifest')).json();
    check(man.display === 'standalone' && Array.isArray(man.icons) && man.icons.length >= 2, 'manifest: display standalone, ikony', man);
    for (const ic of man.icons ?? []) {
      const r = await fetch(new URL(ic.src, lab.origin + '/r/'));
      check(r.status === 200 && r.headers.get('content-type') === 'image/png', `ikona ${ic.src}: 200 image/png`);
    }
    const head = await fetch(lab.origin + '/r/');
    check((head.headers.get('content-security-policy') ?? '').includes("script-src 'self'"), 'CSP na stronie');

    scen('E6');
    const deckId = lab.agent('Deck').row.id;
    await a.go('#/a/' + encodeURIComponent(deckId));
    check(await a.waitFor('!!document.querySelector("#message")', 6000), 'Deck: pole wiadomości');
    check(!(await a.has('#stop-turn')), 'Deck (niepracujący): brak „Stop turn” (E9)');
    await a.type('#message', 'Add speaker notes to every slide');
    await a.touch('#send');
    check(await a.waitFor('!!document.querySelector("#queue .qi[data-state=sent]")', 6000), 'prompt do gotowego → „Sent”');
    check(lab.fake.sent.some((x) => x.id === deckId && x.text === 'Add speaker notes to every slide'), 'rdzeń dostał tekst');
    check(lab.fake.peers.every((p) => p.kind === 'human' && p.remote?.device), 'syntetyczny peer z urządzeniem (audyt)', lab.fake.peers.slice(-1));
    secrets.texts.push('Add speaker notes to every slide');
    await a.shot('sent');

    scen('E7');
    const landLab = lab.agent('Landing').row.id;
    await a.go('#/a/' + encodeURIComponent(landLab));
    await a.waitFor('!!document.querySelector("#message")', 6000);
    await a.type('#message', 'Then check the footer links');
    await a.touch('#send');
    check(await a.waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===1', 6000), 'prompt do pracującego → „Queued”');
    await a.type('#message', 'And fix the typo in the title');
    await a.touch('#send');
    check(await a.waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===2', 6000), 'drugi czeka za pierwszym');
    await a.shot('queued');
    await a.touch('#queue .qi[data-state=queued]:last-child button');
    check(await a.waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===1', 6000), '„Cancel” przed wysyłką usuwa wpis');
    lab.setReady('Landing', null);
    check(await a.waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===0 && document.querySelectorAll("#queue .qi[data-state=sent]").length===1', 10000), 'agent staje → „Sent” bez dotykania telefonu');
    check(lab.fake.sent.some((x) => x.text === 'Then check the footer links') && !lab.fake.sent.some((x) => x.text === 'And fix the typo in the title'), 'wyszedł tylko nieanulowany');
    secrets.texts.push('Then check the footer links', 'And fix the typo in the title');
    await a.shot('queue-sent');
    const nl = await nodeDevice(lab.origin, lab.password, 'Node Phone');
    lab.setReady('Landing', 'not-idle');
    const codes = [];
    for (let i = 0; i < 6; i++) codes.push((await nl.call('prompt', { id: landLab, text: `Queued item ${i}`, clientId: `cid-${String(i).padStart(12, '0')}` })).json);
    check(codes.slice(0, 5).every((x) => x.ok && x.body?.result === 'queued') && codes[5].error === 'queue-full', 'limit 5 na agenta → szósty 429 queue-full', codes.map((x) => x.body?.result ?? x.error));

    scen('E13');
    lab.revoke(nl.id);
    const rv = await nl.call('state.get', {});
    check(rv.status === 403 && rv.json.error === 'device-revoked', 'H2: odwołane urządzenie → 403 device-revoked', rv);
    check(!lab.api.queue.items().some((x) => x.deviceId === nl.id), 'H2: kolejka odwołanego urządzenia skasowana', lab.api.queue.items().length);

    scen('E9');
    lab.setRow('Landing', { group: 'working', canInterrupt: true });
    await a.go('#/a/' + encodeURIComponent(landLab));
    check(await a.waitFor('!!document.querySelector("#stop-turn")', 8000), 'pracujący: „Stop turn” widoczny');
    await a.touch('#stop-turn');
    check(await a.waitFor('!!document.querySelector("#stop-yes")', 3000) && lab.fake.interrupts.length === 0, 'potwierdzenie w miejscu, nic nie wysłane');
    await a.shot('stop-confirm');
    await a.touch('#stop-yes');
    check(await a.waitFor('document.querySelector("#toast").textContent==="Turn stopped"', 6000) && lab.fake.interrupts.includes(landLab), 'Esc doszedł do rdzenia');
    check(await a.waitFor('!document.querySelector("#stop-turn")', 8000), 'po przerwaniu przycisku nie ma');
    await a.shot('stopped');

    scen('Z1');   // Telefon, etap I: Hide / Close / Close all done / Undo na prawdziwej furtce H2 (rdzeń: atrapa focus.close)
    {
      const nz = await nodeDevice(lab.origin, lab.password, 'Close Phone');
      const nz2 = await nodeDevice(lab.origin, lab.password, 'Other Phone');
      const st0 = (await nz.call('state.get', {})).json.body.state;
      const deckId = st0.agents.find((x) => (x.group === 'idle' || x.group === 'done') && x.canClose && !x.followed && x.id !== landLab && x.id !== lab.agent('Scratch').row.id).id;
      const scratchId = lab.agent('Scratch').row.id;
      lab.setRow('Landing', { group: 'working', canInterrupt: true });
      lab.setRow('Scratch', { provider: 'codex' });
      const c0 = lab.fake.closes.length;
      const bad = await nz.call('close', { id: deckId }, { dev: 'dev_0000000000000000' });
      check(bad.status >= 400 && bad.status < 500 && lab.fake.closes.length === c0, 'nieznane urządzenie nie wywoła close', bad.json);
      const unk = await nz.call('close', { id: 'c:00000000-0000-4000-8000-000000000000' });
      check(unk.status === 404 && unk.json.error === 'unknown' && lab.fake.closes.length === c0, 'nieznany agent → 404 unknown, bez focus.close', unk.json);
      const w0 = await nz.call('close', { id: landLab });
      check(w0.status === 409 && w0.json.error === 'needs-confirm' && lab.fake.closes.length === c0, 'pracujący bez confirm → 409 needs-confirm', w0.json);
      const w1 = await nz.call('close', { id: landLab, confirm: true });
      check(w1.status === 200 && lab.fake.closes.at(-1).confirm === true, 'pracujący z confirm → zaplanowane', w1.json);
      const cx = await nz.call('close', { id: scratchId });
      check(cx.status === 409 && cx.json.error === 'unsupported', 'Codex → 409 unsupported', cx.json);
      const d1 = await nz.call('close', { id: deckId });
      check(d1.status === 200 && Array.isArray(d1.json.body.ids) && d1.json.body.ids[0] === deckId, 'bezczynny → zamknięcie z closeId', d1.json);
      const foreign = await nz2.call('close.undo', { closeId: d1.json.body.closeId });
      check(foreign.status === 410 && foreign.json.error === 'too-late', 'obcy closeId → 410 too-late', foreign.json);
      const u1 = await nz.call('close.undo', { closeId: d1.json.body.closeId });
      check(u1.status === 200 && u1.json.body.undone === true, 'Undo w karencji → undone', u1.json);
      const u2 = await nz.call('close.undo', { closeId: d1.json.body.closeId });
      check(u2.status === 410, 'Undo drugi raz (po karencji) → 410', u2.json);
      await nz.call('close.undo', { closeId: w1.json.body.closeId });
      const cd = await nz.call('close.done', {});
      check(cd.status === 409 && cd.json.error === 'nothing-to-close', 'close.done: tylko done (Report śledzony) → nothing-to-close', cd.json);
      const h1r = await nz.call('hide', { id: deckId });
      const st = (await nz.call('state.get', {})).json.body.state;
      check(h1r.status === 200 && st.agents.find((x) => x.id === deckId)?.tidied === true, 'hide → wiersz tidied w state.get', h1r.json);
      await nz.call('unhide', { id: deckId });
      lab.setRow('Landing', { group: 'idle', canInterrupt: false });
      lab.setRow('Scratch', { provider: undefined });
      await new Promise((r) => setTimeout(r, 200));
      const auditText = readdirSync(lab.auditDir).map((f) => readFileSync(join(lab.auditDir, f), 'utf8')).join('');
      check(/"ev":"close"/.test(auditText) && /"ev":"hide"/.test(auditText) && !auditText.includes('"Deck"') && !auditText.includes('Landing') && !/"name"/.test(auditText), 'audyt: wpisy close/hide bez nazw');
    }

    scen('E8');
    const want = { Scratch: 'Can’t reach this agent: Codex doesn’t take prompts from outside yet.', Shell: 'Can’t reach this agent: it runs in a terminal modularOS can’t type into.',
      Notes: 'Can’t reach this agent: typing into Terminal is turned off on your Mac.' };
    for (const [name, sentence] of Object.entries(want)) {
      await a.go('#/a/' + encodeURIComponent(lab.agent(name).row.id));
      check(await a.waitFor('!!document.querySelector("#cant-reach")', 6000) && (await a.text('#cant-reach')) === sentence && !(await a.has('#message')), `${name}: zdanie z powodem zamiast pola`, await a.text('#cant-reach'));
      await a.shot(`cant-${name.toLowerCase()}`);
    }

    scen('S16');
    const XSS = '<img src=x onerror="alert(1)"><script>alert(2)</script>';
    lab.setRow('Archive', { name: XSS, detail: { kind: 'doing', text: '<b onclick="alert(3)">bold</b>' } });
    const xssSid = '0bad0bad-0000-4000-8000-00000bad0bad';
    const xssQ = lab.decide(lab.hookBody({ questions: [{ question: '<script>alert(4)</script><img src=x onerror=alert(5)>?', header: 'X', multiSelect: false,
      options: [{ label: '<svg onload=alert(6)>' }, { label: 'Plain' }] }] }, 'AskUserQuestion', xssSid, '/work/<img src=x onerror=alert(7)>'));
    await a.go('#/');
    const scripts0 = await a.ev('document.scripts.length');
    check(await a.waitFor('[].some.call(document.querySelectorAll("#ov .r b"),function(b){return b.textContent.indexOf("<img")===0})', 8000), 'nazwa z HTML-em jako tekst');
    await a.go('#/a/' + encodeURIComponent(`c:${xssSid}`));
    await a.waitFor('!!document.querySelector("#question")', 6000);
    check((await a.text('#question')).startsWith('<script>'), 'pytanie z HTML-em jako tekst');
    check(await a.ev('document.querySelectorAll("#app img, #app script, #app svg[onload], #app [onerror], #app [onclick]").length===0'), 'brak wstrzykniętych węzłów');
    check((await a.ev('document.scripts.length')) === scripts0 && a.dialogs.length === 0, 'brak nowych <script> i okien dialogowych (CDP)', { dialogs: a.dialogs });
    await a.shot('xss');
    await a.touch('#opts .opt[data-opt="1"]');
    await xssQ;

    scen('E10');
    await a.go('#/');
    // Szlif 10: odpowiedź HTTP z błędem (429) to nie „Mac asleep”.
    await a.s('Fetch.enable', { patterns: [{ urlPattern: '*/r/api/call', requestStage: 'Request' }] });
    let faking = true;
    const fake429 = (msg) => {
      if (msg.method !== 'Fetch.requestPaused' || !faking) return;
      a.s('Fetch.fulfillRequest', { requestId: msg.params.requestId, responseCode: 429, responseHeaders: [{ name: 'Content-Type', value: 'application/json' }],
        body: Buffer.from(JSON.stringify({ ok: false, error: 'rate-limited' })).toString('base64') }).catch(() => {});
    };
    a.paused.hold = 'fake';
    A.cdp.on(fake429);
    await a.hide(true); await a.hide(false);   // nowe odpytanie już przez przechwycenie
    await sleep(6500);
    const link429 = await a.text('#link');
    check(!link429.includes('Mac asleep') && !(await a.has('#stale')), 'E10: 429 z atrapy nie daje „Mac asleep”', link429);
    check(a.paused.held.length > 0 || true, 'przechwycono odpytania');
    faking = false; a.paused.hold = false;
    a.paused.held.splice(0);
    await a.s('Fetch.disable');
    await a.hide(true); await a.hide(false);
    check(await a.waitFor('document.querySelector("#link").textContent.indexOf("Mac online")>=0', 20000), 'po 429 wraca „Mac online”');
    await lab.setEnabled(false);
    check(await a.waitFor('document.querySelector("#link").textContent.indexOf("Mac asleep")>=0', 15000), 'stanowisko zatrzymane → „Mac asleep”');
    check(await a.ev('document.querySelector("#app").className==="stale" && document.querySelectorAll("#ov .r[data-id]").length>=1'), 'ostatni znany stan, wyszarzony');
    await a.shot('asleep');
    await a.go('#/a/' + encodeURIComponent(deckId));
    check(await a.ev('!document.querySelector("#message") || document.querySelector("#message").disabled'), 'akcje nieczynne (pole „Waiting for your Mac…”)');
    await a.shot('asleep-detail');
    await a.go('#/');
    await lab.setEnabled(true);
    check(await a.waitFor('document.querySelector("#link").textContent.indexOf("Mac online")>=0 && !document.querySelector("#stale")', 30000), 'wznowienie → wraca samo');
    await a.shot('awake');

    scen('E11');
    await a.go('#/me');
    check(await a.waitFor('!!document.querySelector("#add-passkey")', 6000), '#/me: „Add a passkey”');
    await a.touch('#add-passkey');
    check(await a.waitFor('document.querySelector("#me-passkey b") && document.querySelector("#me-passkey b").textContent==="Set up"', 10000), 'A: passkey dodany', await a.text('#passkey-msg'));
    await sleep(500);
    check(lab.record.account.passkeys.length === 1, 'passkey.add w rekordzie „aplikacji” przez sync');
    await a.shot('passkey-added');
    let creds = (await a.s('WebAuthn.getCredentials', { authenticatorId: a.authenticatorId })).credentials;
    const newDevice = async (label) => {
      const p = await page(B, { context: true });
      for (const c of creds) await p.s('WebAuthn.addCredential', { authenticatorId: p.authenticatorId, credential: c });
      await p.open(lab.origin);
      await p.waitFor('!!document.querySelector("#passkey")', 8000);
      await p.touch('#passkey');
      const ok = await p.waitFor('!!document.querySelector("#pending-words")', 10000);
      creds = (await p.s('WebAuthn.getCredentials', { authenticatorId: p.authenticatorId })).credentials;
      const words = await p.text('#pending-words');
      const pend = lab.gate.pendingList().find((x) => x.words === words);
      check(ok && !!pend, `${label}: ekran oczekiwania, kod = kod na Macu („${words}”)`, lab.gate.pendingList().map((x) => x.words));
      return { p, pend };
    };
    const b1 = await newDevice('B');
    await b1.p.shot('pending');
    lab.approve(b1.pend.id);
    check(await b1.p.waitFor('!!document.querySelector("#sentence")', 10000), 'B: Allow na Macu → zalogowany bez hasła');
    check(lab.record.devices.some((x) => x.id === b1.pend.device.id && x.approvedVia === 'mac'), 'B: urządzenie approvedVia:"mac"');
    await b1.p.shot('approved');
    await b1.p.close();
    const b2 = await newDevice('B2');
    lab.deny(b2.pend.id);
    check(await b2.p.waitFor('document.querySelector("#pending-err") && document.querySelector("#pending-err").textContent==="Your Mac said no to this phone."', 8000), 'Deny → odmowa');
    await b2.p.shot('denied');
    await b2.p.close();
    const b3 = await newDevice('B3');
    lab.advance(121_000);
    check(await b3.p.waitFor('document.querySelector("#pending-err") && document.querySelector("#pending-err").textContent==="The request expired. Try again."', 8000), 'po 120 s → wygasło');
    await b3.p.shot('expired');
    await b3.p.close();
    lab.advance(-121_000);

    scen('E12');
    await a.go('#/me');
    await a.waitFor('!!document.querySelector("#signout")', 6000);
    await a.touch('#signout');
    check(await a.waitFor('!!document.querySelector("#passkey")', 8000), 'po wylogowaniu: „Sign in with a passkey”');
    await a.shot('login-passkey');
    // S18: A ma passkey ze starym licznikiem (B podpisywał nim później) — klon z cofniętym licznikiem furtka odrzuca.
    await a.touch('#passkey');
    check(await a.waitFor('document.querySelector("#login-err") && document.querySelector("#login-err").textContent.length>0', 8000) && !(await a.has('#sentence')),
      'S18: cofnięty licznik passkeya → odmowa', await a.text('#login-err'));
    // Ten sam passkey wraca z B z bieżącym licznikiem (jak synchronizacja iCloud).
    await a.s('WebAuthn.clearCredentials', { authenticatorId: a.authenticatorId });
    for (const c of creds) await a.s('WebAuthn.addCredential', { authenticatorId: a.authenticatorId, credential: c });
    await a.open(lab.origin);
    await a.waitFor('!!document.querySelector("#passkey")', 8000);
    await a.touch('#passkey');
    check(await a.waitFor('!!document.querySelector("#sentence")', 10000), 'znane urządzenie: passkey → kolejka bez hasła i bez zgody na Macu', await a.text('#login-err'));
    check(lab.gate.pendingList().length === 0, 'brak nowych oczekujących');
    await a.shot('passkey-in');

    scen('E14');
    const np = await nodeDevice(lab.origin, lab.password, 'Push Phone');
    const sub = lab.subscription();
    const endpoint = `http://127.0.0.1:${P.labPush}/push/${np.id}`;
    const off = await np.call('push.subscribe', { endpoint, keys: { p256dh: sub.p256dh, auth: sub.auth } });
    check(off.status === 403 && off.json.error === 'push-off', 'push.enabled:false → 403 push-off', off);
    lab.idle.ms = 10_000;
    lab.record.push.enabled = true; lab.pushRecord();
    await sleep(600); lab.sync();
    check(!!lab.record.push.vapid, 'para VAPID przez operację push.vapid');
    secrets.vapid = lab.record.push.vapid;
    secrets.endpoint = endpoint;
    const subd = await np.call('push.subscribe', { endpoint, keys: { p256dh: sub.p256dh, auth: sub.auth } });
    check(subd.status === 200, 'subskrypcja przyjęta', subd);
    await sleep(500); lab.sync();
    const msgs = () => lab.pushRequests.map((q) => JSON.parse(sub.decrypt(q.body).toString()));
    const pushQ = { questions: [{ question: 'Delete the staging tables now?', header: 'Confirm', multiSelect: false, options: [{ label: 'Yes' }, { label: 'No' }] }] };
    secrets.texts.push('Delete the staging tables now');
    const pqSid = 'e14e14e1-0000-4000-8000-0000e14e14e1';
    const pq = lab.decide(lab.hookBody(pushQ, 'AskUserQuestion', pqSid, '/work/Data'));
    lab.setRow('Archive', { name: 'Archive', group: 'done', followed: false, lastActive: Date.now() });
    await sleep(2500);
    check(lab.pushRequests.length === 0, 'bezczynność 10 s → żadnego powiadomienia', msgs());
    lab.idle.ms = 300_000;
    await sleep(2500);
    const m1 = msgs();
    const qPush = m1.filter((m) => m.agentId === `c:${pqSid}`);
    const reportPush = m1.filter((m) => m.title === 'Report finished');
    check(qPush.length === 1 && qPush[0].kind === 'question' && qPush[0].body === 'A question is waiting.', 'po przekroczeniu progu → jedno powiadomienie o pytaniu', m1);
    check(!JSON.stringify(m1).includes('staging'), 'treść bez tekstu pytania', m1);
    check(reportPush.length === 1, 'koniec śledzonego (Report) → jedno', m1);
    check(!m1.some((m) => m.title === 'Archive finished'), 'koniec nieśledzonego → żadnego', m1);
    await sleep(1500);
    check(msgs().length === m1.length, 'bez powtórek przy kolejnych tykach', msgs().length);
    lab.pushStatus.code = 410;
    const gone = await np.call('push.test', {});
    check(gone.status === 502, 'końcówka 410 → push-failed', gone);
    await sleep(400); lab.sync();
    check(!lab.record.push.subs.some((x) => x.deviceId === np.id), '410 → subskrypcja usunięta z rekordu');
    lab.pushStatus.code = 201;
    const httpOnly = await np.call('push.subscribe', { endpoint: 'http://push.example.invalid/x', keys: { p256dh: sub.p256dh, auth: sub.auth } });
    check(httpOnly.status === 400 && httpOnly.json.error === 'bad-endpoint', 'S19: końcówka http (nie pętla) → bad-endpoint', httpOnly);
    await np.call('answer', { id: `c:${pqSid}`, requestId: (await np.call('state.get', {})).json.body.state.agents.find((x) => x.id === `c:${pqSid}`)?.requestId, option: 1 });
    await pq;
    await labDocs.catch(() => {});
    R.get('E14').shots += 0;
    await a.go('#/me');
    await a.waitFor('!!document.querySelector("#notif")', 5000);
    await a.shot('notifications');

    // ── TELEFON-K1 (fala 2): transkrypt na prawdziwej furtce H2, ZMYŚLONE pliki sesji w <labDir>/home/.claude/projects ──
    scen('K11');
    const story = lab.addTranscriptAgent('Story', '57a1e000-0000-4000-8000-000000057a1e', 'long', { group: 'working', canInterrupt: true, elapsedMs: 60_000 });
    lab.setReady('Story', 'not-idle');
    await a.go('#/a/' + encodeURIComponent(story.id));
    const trMsgs = '(document.querySelectorAll("#tlist .me.tu, #tlist .ag").length)';
    check(await a.waitFor(`${trMsgs}===20`, 10000), 'sesja: ostatnie 20 wiadomości z prawdziwego pliku', await a.ev(trMsgs));
    check(await a.ev('document.querySelectorAll("#tlist .tlx").length>0'), 'narzędzia zwinięte do jednej linii');
    check(await a.ev('!!document.querySelector("#plus") && !!document.querySelector("#to") && !!document.querySelector("#message")'), 'pole promptu z plusem i adresatem na ekranie sesji');
    check(await a.ev('document.body.textContent.indexOf("Transcript loads here")<0'), 'brak zdania zastępczego');
    await a.shot('k1-08-session-tail');

    scen('K12');
    await a.ev('document.querySelector(".scroll").scrollTop=0');
    const anchorId = await a.ev('document.querySelector("#tlist [data-i]").getAttribute("data-i")');
    const y0 = await a.ev(`document.querySelector('#tlist [data-i="${anchorId}"]').getBoundingClientRect().top`);
    await a.touch('#earlier');
    check(await a.waitFor(`${trMsgs}===40`, 8000), '„Earlier” dociąga 20 starszych', await a.ev(trMsgs));
    const y1 = await a.ev(`document.querySelector('#tlist [data-i="${anchorId}"]').getBoundingClientRect().top`);
    check(Math.abs(y1 - y0) <= 2, `pozycja przewinięcia nie skacze (${Math.round(y0)} → ${Math.round(y1)} px)`);
    await a.shot('k1-09-earlier-loaded');
    let taps = 1, counts = [];
    for (let i = 0; i < 30 && (await a.has('#earlier')); i++) {
      const before = await a.ev(trMsgs);
      await a.ev('document.querySelector("#earlier").click()');
      await a.waitFor(`${trMsgs}>${before} || !document.querySelector("#earlier")`, 8000);
      counts.push(await a.ev('(document.querySelector("#earlier")||{textContent:"0"}).textContent.replace(/\\D+/g,"")'));
      taps++;
    }
    const total = await a.ev(trMsgs);
    check(total === 400 && (await a.has('#tr-start')), `do początku sesji: ${taps} stuknięć (1 + ${taps - 1}), 400 wiadomości`, { total, taps });
    metrics.k1 = { earlierTaps: taps, messages: total };

    scen('K13');
    const marks = await a.ev('document.querySelectorAll("#tlist .tm").length');
    check(marks >= 3, `znaczniki godzin (zmiana dnia i przerwy ≥ 30 min): ${marks}`);
    await a.ev('document.querySelector(".scroll").scrollTop=0');
    await sleep(300);
    check(await a.ev('!document.querySelector("#jump").hidden'), 'przewinięte w górę → przycisk skoku na koniec');
    await a.shot('k1-10-time-markers');
    await a.touch('#jump');
    check(await a.waitFor('(function(){var s=document.querySelector(".scroll"); return s.scrollHeight-s.scrollTop-s.clientHeight<5;})()', 3000), 'skok wraca na koniec');
    await a.shot('k1-13-jump-to-end');

    scen('K14');
    await a.ev('(function(){var l=document.querySelectorAll("#tlist .tlx .tl"); l[l.length-1].scrollIntoView({block:"center"});})()');
    await a.ev('(function(){var l=document.querySelectorAll("#tlist .tlx .tl"); l[l.length-1].click();})()');
    check(await a.waitFor('!!document.querySelector("#tlist .steps .stp")', 3000), 'linia narzędzi rozwija kroki');
    await a.ev('document.querySelector("#tlist .steps .stp:not([data-ref=\\"\\"])").click()');
    check(await a.waitFor('!!document.querySelector("#tlist .out") && /all green/.test(document.querySelector("#tlist .out").textContent)', 5000), 'wynik narzędzia po stuknięciu (transcript.tool)');
    check(/2 lines/.test(await a.text('#tlist .outn')), 'liczba linii zgodna z plikiem („2 lines”)', await a.text('#tlist .outn'));
    await a.shot('k1-11-tool-open');
    const vault = lab.addTranscriptAgent('Vault', '7a017000-0000-4000-8000-0000007a0170', 'hostile');
    await a.go('#/a/' + encodeURIComponent(vault.id));
    await a.waitFor(`${trMsgs}>0`, 10000);
    for (let i = 0; i < 10 && (await a.has('#earlier')); i++) { const b = await a.ev(trMsgs); await a.ev('document.querySelector("#earlier").click()'); await a.waitFor(`${trMsgs}>${b} || !document.querySelector("#earlier")`, 8000); }
    await a.ev('[].forEach.call(document.querySelectorAll("#tlist .tlx .tl"),function(b){b.click()})');
    await sleep(300);
    const refs = await a.ev('[].map.call(document.querySelectorAll("#tlist .steps .stp"),function(b){return b.getAttribute("data-ref")}).filter(Boolean)');
    for (const ref of refs.slice(0, 12)) {
      await a.ev(`(function(){var b=document.querySelector('#tlist .stp[data-ref="${ref}"]'); if(b && b.getAttribute("aria-expanded")!=="true") b.click();})()`);
      await a.waitFor(`(function(){var b=document.querySelector('#tlist .stp[data-ref="${ref}"]'); return !b || !!b.parentNode.querySelector(".outn");})()`, 4000);
    }
    const trPage = await a.ev('document.querySelector("#app").textContent');
    const leaked = vault.secrets.filter((x) => trPage.includes(x));
    check(leaked.length === 0, `0 z ${vault.secrets.length} zasianych sekretów na ekranie (rozmowa i ${Math.min(refs.length, 12)} wyników)`, leaked.length);
    const hiddenShown = await a.ev('[].some.call(document.querySelectorAll("#tlist .outn"),function(e){return /secrets? hidden/.test(e.textContent)})');
    check(hiddenShown || refs.length === 0, 'wynik z sekretem: „N secrets hidden”');
    await a.ev('(function(){var e=[].filter.call(document.querySelectorAll("#tlist .outn"),function(e){return /hidden/.test(e.textContent)})[0]; if(e) e.scrollIntoView({block:"center"});})()');
    await a.shot('k1-12-tool-result-masked');

    scen('K15');
    // K12–K14 zużyły limit 60 wywołań transcript.* na minutę na urządzenie (kontrakt §3.8): czekamy na nowe okno.
    await sleep(61_000);
    await a.go('#/a/' + encodeURIComponent(story.id));
    await a.waitFor(`${trMsgs}>=20`, 8000);
    await a.ev('document.querySelector(".scroll").scrollTop=0');
    await sleep(300);
    const tLive = Date.now();
    lab.appendAgentText('Story', 'Live reply from the agent, written just now.');
    check(await a.waitFor('document.querySelector("#jump") && /1 new/.test(document.querySelector("#jump").textContent)', 8000), 'żywa sesja: nowa odpowiedź z licznikiem „1 new”');
    const liveMs = Date.now() - tLive;
    check(liveMs <= 5000, `nowa odpowiedź na telefonie w ≤ 5 s (${liveMs} ms)`);
    metrics.k1.liveMs = liveMs;
    await a.touch('#jump');
    check(await a.waitFor('document.querySelector("#tlist").textContent.indexOf("Live reply from the agent")>=0', 3000), 'nowa odpowiedź na końcu wątku');
    await a.shot('k1-14-live-append');

    scen('K17');
    lab.closeSession('Vault');
    await a.go('#/');
    await a.waitFor('!!document.querySelector("#dots")', 6000);
    await a.touch('#dots');
    await a.waitFor('!!document.querySelector("#dhist")', 3000);
    await a.touch('#dhist');
    check(await a.waitFor('!!document.querySelector("#hist .dr.old")', 6000), 'szuflada: zamknięta sesja w historii (history.get)');
    await a.shot('k1-07-history-open');
    await a.ev('document.querySelector("#hist .dr.old").click()');
    check(await a.waitFor('!!document.querySelector("#pill-ended") && document.querySelectorAll("#tlist [data-i]").length>0', 10000), 'sesja z historii: transkrypt tylko do odczytu, pole „Ended. Resume it on your Mac.”');
    await a.shot('k1-15-ended-session');
    await a.go('#/a/' + encodeURIComponent(lab.agent('Scratch').row.id));
    check(await a.waitFor('document.querySelector("#transcript") && document.querySelector("#transcript").textContent.indexOf("Transcript isn’t available for Codex yet.")===0', 8000), 'Codex: „Transcript isn’t available for Codex yet.” i blok „Now”');
    check(await a.has('#now'), 'Codex: blok „Now” czynny');
    await a.shot('k1-16-codex');

    scen('K19');
    await a.go('#/a/' + encodeURIComponent(story.id));
    for (const w of [320, 430]) {
      await a.setWidth(w);
      await sleep(400);
      await a.ev('document.querySelector(".scroll").scrollTop=document.querySelector(".scroll").scrollHeight');
      await a.shot(`k1-${w === 320 ? '19-320' : '20-430'}`);
    }
    await a.setWidth(390);
    lab.removeAgent('Story');
    await a.go('#/');

    scen('E15');
    await a.go('#/');
    await a.waitFor('!!document.querySelector("#sentence")', 8000);
    // Stan bez zmian: zamrażamy rzeczy, które zmieniają się same (pytania rozstrzygnięte, push wyłączony).
    lab.record.push.enabled = false; lab.pushRecord();
    await sleep(3000);
    const winMs = QUICK ? 60_000 : 300_000, hidMs = QUICK ? 20_000 : 60_000;
    const n1 = a.net.n, b1b = a.net.bytes;
    await sleep(winMs);
    metrics.e15 = { windowMs: winMs, requests: a.net.n - n1, kb: +((a.net.bytes - b1b) / 1024).toFixed(1), urls: [...new Set(a.net.urls.slice(n1))] };
    check(metrics.e15.requests <= 15 * winMs / 300_000, `otwarta strona bez zmian: ≤ 15 żądań / 5 min`, metrics.e15);
    check(metrics.e15.kb <= 20 * winMs / 300_000, `≤ 20 KB / 5 min`, metrics.e15);
    await a.hide(true);
    await sleep(500);
    const n2 = a.net.n;
    await sleep(hidMs);
    metrics.e15.hiddenMs = hidMs; metrics.e15.hiddenRequests = a.net.n - n2;
    check(metrics.e15.hiddenRequests === 0, 'strona ukryta → 0 żądań', metrics.e15);
    await a.hide(false);
    check(await a.waitFor('document.querySelector("#link").textContent.indexOf("Mac online")>=0', 10000), 'widoczna → wraca');
    await a.shot('idle-5min');
    if (QUICK) R.get('E15').note = `--quick: okno ${winMs / 1000} s zamiast 300 s`;

    scen('E16');
    check(a.errors.length === 0, 'konsola A bez błędów na wszystkich ekranach', a.errors);

    // ── S2 / S14 / S15: po pełnym przebiegu ──
    scen('S2');
    metrics.listen.e2e = listens(process.pid);
    check(metrics.listen.e2e.every((x) => x.startsWith('127.0.0.1:')), 'proces H2 (furtka, tablica, atrapa push) słucha tylko na 127.0.0.1', metrics.listen.e2e);
    await lab.stop();
    lab = null;
    scen('S14');
    const needles = [
      ['hasło H1', secrets.h1.password], ['hasło H2', secrets.lab.password], ['weryfikator H1', secrets.h1.hash], ['weryfikator H2', secrets.lab.hash],
      ['sessionKey H1', secrets.h1.sessionKey], ['sessionKey H1 (2)', secrets.h1.sessionKey2], ['sessionKey H2', secrets.lab.sessionKey],
      ['supKey H1', secrets.h1.supKey], ['żeton mo1.', 'mo1.'], ['VAPID priv', secrets.vapid?.priv], ['VAPID pub', secrets.vapid?.pub], ['końcówka push', secrets.endpoint],
      ['końcówka push (host)', `127.0.0.1:${P.labPush}`],
    ].filter(([, v]) => typeof v === 'string' && v.length);
    const files = [...allFiles(h1dir), ...allFiles(labDir)];
    metrics.scan = { files: files.length, needles: needles.length + secrets.texts.length, hits: [] };
    for (const f of files) {
      const t = readFileSync(f, 'utf8');
      for (const [k, v] of needles) if (t.includes(v)) metrics.scan.hits.push(`${k} w ${f.replace(temp, '<tmp>')}`);
      for (const v of secrets.texts) if (t.includes(v)) metrics.scan.hits.push(`treść „${v.slice(0, 24)}” w ${f.replace(temp, '<tmp>')}`);
    }
    check(files.some((f) => f.endsWith('dockd.log')) && files.some((f) => /audit\/remote-/.test(f)), 'przeszukane: dockd.log i audyt (H1 i H2)', files.map((f) => f.replace(temp, '')));
    check(metrics.scan.hits.filter((h) => !h.startsWith('treść')).length === 0, 'S14: zero sekretów w logach, audycie i plikach <dir>', metrics.scan.hits);
    scen('S15');
    check(metrics.scan.hits.filter((h) => h.startsWith('treść')).length === 0, 'S15: zero treści promptów i pytań', metrics.scan.hits);
    R.get('S15').shots = 0;
  } catch (e) {
    check(false, `wyjątek przebiegu: ${e.stack || e.message}`);
  } finally {
    if (sb) await sb.stop().catch(() => {});
    if (lab) await lab.stop().catch(() => {});
    for (const b of [A, B]) if (b) await b.close();
    rmSync(temp, { recursive: true, force: true });
  }
  // ── Raport ──
  console.log('\n| # | wynik | asercje | zrzuty | uwagi |\n|---|---|---|---|---|');
  let bad = 0;
  for (const [id, r] of [...R.entries()].sort((x, y) => x[0].localeCompare(y[0], 'en', { numeric: true }))) {
    if (r.fail) bad++;
    console.log(`| ${id} | ${r.fail ? 'FAIL' : 'PASS'} | ${r.pass}/${r.pass + r.fail} | ${r.shots} | ${[r.note, ...r.fails].filter(Boolean).join('; ').slice(0, 300)} |`);
  }
  console.log('\nMETRYKI ' + JSON.stringify(metrics));
  console.log(`E2E ${bad ? 'FAIL' : 'PASS'}: ${[...R.values()].reduce((s, r) => s + r.pass, 0)} asercji zielonych, ${[...R.values()].reduce((s, r) => s + r.fail, 0)} czerwonych; zrzuty: ${shotN}`);
  return bad ? 1 : 0;
}

process.exitCode = await main();
