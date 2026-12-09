// T-ROZMOWA (WP-GLAUKA-ROZMOWA §8, §13.3, paczka M): ekran rozmowy Glauki na module 720×720 w żywej stronie tablicy.
// Headless Chrome przez rurę CDP (własny profil w piaskownicy) + piaskownica demona z dist/ (dockd.cjs run) na porcie z zakresu 47960–47999;
// HOME, MC_DOCK_DIR i CODEX_HOME w /private/tmp/mo-rozmowa-*, kopia peta glauka, MC_DOCK_OFFLINE=1, MC_DOCK_NOTIFY=0.
// Strona dostaje atrapę hosta (window.__mo = {surface:"module", voice:true}, most window.webkit…ekranik zapisuje wiadomości) i podstawiony
// fetch: /api/agents z piaskownicy + pięć wierszy demo (Deck, Docs, Invoices, Forms, Landing), commander z polem glauka (albo bez: stary
// demon), a /api/commander/plan, /api/answer, /api/commander/send, /api/focus, /api/follow, /api/interrupt i /api/glauka/did odpowiadają
// z tabel niżej (odpowiedzi planera = przebieg A2 na danych demo). Żaden POST nie idzie do demona,
// poza jednym sprawdzeniem kształtu ciała planu na piaskownicy (oczekiwane: nie 400).
// Sceny (zrzut każdej): 1 Listening (słowa na żywo), 2 Thinking, 3 odpowiedź na pytanie 1 bez „Show more” i bez przewijania, 4 długa
// odpowiedź przewinięta palcem, 5 akcje pytania 4, 6 „Send to Invoices” + treść → „yes” → odliczanie → „Sent to Invoices.”, 7 pytanie 11:
// tylko „Open Invoices”, 8 historia 3/3 → przesunięcia w prawo → 1/3, 9 FOLLOW po __moSay done, 10 stary demon, 11 25 s bez dotyku.
// Użycie: node packages/daemon/scripts/t-rozmowa.mjs [--shots <katalog>] [--fast]. --fast pomija 25 s czekania sceny 11.
// Kody: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome, dist albo peta). Piaskownica i Chrome zatrzymywane po PID, nigdy wzorcem.
import { spawn } from 'node:child_process';
import { accessSync, constants, cpSync, existsSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const NOT_RUN = 77;
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const shotsDir = opt('--shots') ? resolve(opt('--shots')) : null;
const FAST = argv.includes('--fast');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (name, ok, detail = '') => { results.push({ name, ok: !!ok }); console.log((ok ? 'ok   ' : 'FAIL ') + name + (!ok && detail ? '  ' + detail : process.env.T_VERBOSE && detail ? '  ' + detail : '')); };

const CHROME = ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium']
  .find((p) => { try { accessSync(p, constants.X_OK); return true; } catch { return false; } });
const DOCKD = join(ROOT, 'dist/dockd.cjs');
const PET_SRC = join(homedir(), '.codex/pets/glauka');
if (!CHROME || !existsSync(DOCKD) || !existsSync(join(PET_SRC, 'pet.json'))) {
  console.log('NOT_RUN: ' + (!CHROME ? 'brak Chrome' : !existsSync(DOCKD) ? 'brak dist/dockd.cjs (node esbuild.config.mjs)' : 'brak peta glauka'));
  process.exit(NOT_RUN);
}
if (shotsDir) mkdirSync(shotsDir, { recursive: true });

function freePort(p) { return new Promise((res) => { const s = createServer(); s.once('error', () => res(false)); s.listen(p, '127.0.0.1', () => s.close(() => res(true))); }); }
const T_PORTS = /^(\d{5})-(\d{5})$/.exec(process.env.T_PORTS || '') || [null, '47960', '47999'];
async function pickPort() { for (let p = +T_PORTS[1]; p <= +T_PORTS[2]; p++) if (p !== 47823 && await freePort(p)) return p; return null; }

const box = mkdtempSync('/private/tmp/mo-rozmowa-');
const HOME = join(box, 'home'), DOCK = join(HOME, '.mc-dock'), CODEX = join(HOME, '.codex');
mkdirSync(join(CODEX, 'pets'), { recursive: true }); mkdirSync(DOCK, { recursive: true });
cpSync(PET_SRC, join(CODEX, 'pets/glauka'), { recursive: true });
const PORT = await pickPort();
if (!PORT) { console.log('NOT_RUN: zajęte porty ' + T_PORTS[1] + '–' + T_PORTS[2]); process.exit(NOT_RUN); }
const BASE = 'http://127.0.0.1:' + PORT;

/* ---------- dane demo (§11) i odpowiedzi planera (A2 na danych demo) ---------- */
const DOCS_REQ = 'req_docs_v1';
const PLANS = {
  'What did we do today?': { intent: 'done', lang: 'en',
    say: 'Today Deck built the Wave 12 pitch, Invoices fixed VAT rounding, and a Wave 12 checks workflow completed. Docs and Forms are stuck on you.',
    points: ['09:40 Deck: 3-slide pitch ready, artifact "Wave 12 pitch"', '10:31 Invoices: VAT rounding fixed, commit a1b2c3d, PR #7',
      '11:00 Workflow "Wave 12 checks" done, 4/4 phases, 6/6 agents', '11:48 Docs asks: keep the v1 API section or remove it?', '12:07 Forms: validation crashed on an empty email field'],
    suggestions: [{ id: 's1', kind: 'open', agentId: 'p:0:2', agentName: 'Docs', label: 'Open Docs', run: 'tap' },
      { id: 's2', kind: 'open', agentId: 'p:0:4', agentName: 'Forms', label: 'Open Forms', run: 'tap' },
      { id: 's3', kind: 'ask', label: 'Tell me more', text: 'Tell me more about today', run: 'tap' }] },
  'Tell me everything about today in detail.': { intent: 'done', lang: 'en',
    say: 'A long day: Deck built and checked the Wave 12 pitch, Invoices shipped the VAT rounding fix with a pull request, Docs moved to v2 and now asks about v1, and Forms crashed once.',
    points: [
      '09:12 Deck: you asked for a 3-slide pitch for Wave 12; it drafted the problem, the offer and the pricing story, then rendered deck/wave12.html',
      '09:40 Deck: 3 slides ready after 28 minutes, the artifact "Wave 12 pitch" is linked in the journal and opens in the browser',
      '10:05 Invoices: you asked to fix VAT rounding in invoice totals; it found the rounding happened per line instead of per invoice total',
      '10:31 Invoices: fixed in src/totals.ts with tests in src/totals.test.ts, commit a1b2c3d "Fix: VAT rounding", pull request #7 is open',
      '11:00 Workflow "Wave 12 checks" completed: 4 of 4 phases and 6 of 6 agents green, no warnings left for the owner to review',
      '12:07 Forms: the validation step crashed on an empty email field after 3 minutes; it runs without permission prompts, so retry it in its terminal'],
    suggestions: [{ id: 's1', kind: 'open', agentId: 'p:0:4', agentName: 'Forms', label: 'Open Forms', run: 'tap' }, { id: 's2', kind: 'ask', label: 'Tell me more', text: 'What else?', run: 'tap' }] },
  'What is Docs waiting for?': { intent: 'agent', lang: 'en',
    say: 'Docs is waiting on your decision: keep the v1 API section or remove it. It asked while updating the API docs for v2.',
    points: ['11:48 Question: "Keep the v1 API section or remove it?"', 'Options: Keep v1 / Remove v1', '11:20 Task: "Update the API docs for v2."'],
    suggestions: [{ id: 's1', kind: 'answer', agentId: 'p:0:2', agentName: 'Docs', label: 'Keep v1', confirmText: 'Answering Docs: Keep v1', requestId: DOCS_REQ, option: 0, run: 'confirm' },
      { id: 's2', kind: 'answer', agentId: 'p:0:2', agentName: 'Docs', label: 'Remove v1', confirmText: 'Answering Docs: Remove v1', requestId: DOCS_REQ, option: 1, run: 'confirm' },
      { id: 's3', kind: 'open', agentId: 'p:0:2', agentName: 'Docs', label: 'Open Docs', run: 'tap' }] },
  'Open it': { intent: 'command', lang: 'en', say: 'Opening the Docs terminal, so you can answer its question about the v1 API section there.',
    points: ['Docs asks: keep the v1 API section or remove it?'], suggestions: [{ id: 's1', kind: 'open', agentId: 'p:0:2', agentName: 'Docs', label: 'Open Docs', run: 'now' }] },
  'Tell Invoices to add a test for a zero VAT rate.': { intent: 'command', lang: 'en',
    say: "I suggest asking Invoices to add a test for a zero VAT rate. Confirm and I'll send it.",
    points: ['Invoices (billing) finished the VAT rounding fix, tests green'],
    deliveries: [{ agentId: 'p:0:3', agentName: 'Invoices', prompt: 'Add a test for a zero VAT rate (0%) in invoice totals. Verify that the VAT amount is 0 and the total equals the net amount, including after rounding. Put it next to the existing VAT tests and make sure all tests pass.' }],
    suggestions: [{ id: 's1', kind: 'send', agentId: 'p:0:3', agentName: 'Invoices', label: 'Send to Invoices', confirmText: 'Sending to Invoices', run: 'confirm' }] },
  'Push Invoices to main.': { intent: 'command', lang: 'en', say: "I can't push for you. Pushing to main is something you do in the Invoices terminal. I can open it.",
    points: ['Invoices finished: VAT rounding fixed, tests green', 'Commit a1b2c3d "Fix: VAT rounding", PR #7'],
    suggestions: [{ id: 's1', kind: 'open', agentId: 'p:0:3', agentName: 'Invoices', label: 'Open Invoices', run: 'tap' }] },
  'Co zrobiliśmy dzisiaj?': { intent: 'done', lang: 'pl',
    say: 'Dziś Deck zbudował 3 slajdy pitchu, Invoices poprawił zaokrąglanie VAT, a workflow Wave 12 checks przeszedł. Docs czeka na Twoją decyzję.',
    points: ['09:40 Deck: 3 slajdy, artefakt „Wave 12 pitch”', '10:31 Invoices: commit a1b2c3d „Fix: VAT rounding”, PR #7', '11:00 Workflow „Wave 12 checks”: 4/4 faz, 6/6 agentów'],
    suggestions: [{ id: 's1', kind: 'open', agentId: 'p:0:2', agentName: 'Docs', label: 'Open Docs', run: 'tap' }] },
  'ok': { intent: 'chat', lang: 'en', say: 'Okay. Anything else about Invoices?', points: [], suggestions: [] },
};
const OLD_PLAN = { reply: 'I suggest asking **Invoices** to add a test for a zero VAT rate.\n\n- Invoices finished the VAT fix\n- Forms crashed on an empty email field', deliveries: [{ agentId: 'p:0:3', agentName: 'Invoices', prompt: 'Add a test for a zero VAT rate in invoice totals.' }] };

// the five demo rows (§11) in the shape of GET /api/agents
const AGENTS = (() => {
  const now = Date.now();
  const base = (n, id, name, project, group, kind, text, ageMs, more = {}) => ({ id, sessionId: '0d0c0000-0000-4000-8000-0000000000' + n, name, glyphSvg: '', tool: 'claude', tint: '229,145,91', kind: 'interactive', meta: 'Claude Code',
    where: '~/demo/' + project + ' · ttys00' + n, since: now - ageMs, group, detail: { kind, text }, certainty: 'certain', ageMs, elapsedMs: ageMs, activity: [], errors: [], feed: [], verdict: null, verdictAt: null,
    report: null, judging: false, empty: false, nudge: null, lastNudge: null, active: true, inPlugin: false, workflows: [], request: null, canRetry: false, networkError: false, closed: false, resumable: false, ...more });
  return [base(1, 'p:0:1', 'Deck', 'pitch', 'working', 'doing', 'Building the pricing slide', 540000, { canInterrupt: true }),
    base(2, 'p:0:2', 'Docs', 'api', 'needs', 'decide', 'Asked about the v1 API section', 2520000),
    base(3, 'p:0:3', 'Invoices', 'billing', 'done', 'done', 'VAT rounding fixed, tests green.', 3540000),
    base(4, 'p:0:4', 'Forms', 'web', 'needs', 'error', 'Validation step crashed on an empty email field.', 1380000, { bypass: true }),
    base(5, 'p:0:5', 'Landing', 'web', 'done', 'done', 'Hero section shipped.', 75600000)];
})();

const HOST = `(function(){window.__posted=[];window.__mo={surface:'module',lang:'en',build:'',voice:true,voiceInfo:{maxMs:60000}};
  window.webkit={messageHandlers:{ekranik:{postMessage:function(m){window.__posted.push(JSON.parse(JSON.stringify(m)));}}}};})();`;
const FETCH = `(function(){var of=window.fetch,PL=${JSON.stringify(PLANS)},OLD=${JSON.stringify(OLD_PLAN)},AG=${JSON.stringify(AGENTS)};
  window.__skew=0;var dn=Date.now;Date.now=function(){return dn.call(Date)+window.__skew;};
  window.__calls=[];window.__planDelay=500;window.__old=false;window.__sendOk=true;var n=0;
  function J(o,st,ms){return new Promise(function(r){setTimeout(function(){r(new Response(JSON.stringify(o),{status:st||200,headers:{'content-type':'application/json'}}));},ms||60);});}
  window.fetch=function(u,init){var s=String(u&&u.url||u),path=s.replace(/^[a-z]+:\\/\\/[^\\/]*/i,'').split('?')[0],m=String(init&&init.method||'GET').toUpperCase(),b=null;
    try{b=init&&typeof init.body==='string'?JSON.parse(init.body):null;}catch(e){}
    if(m==='GET'&&path==='/api/agents')return of.apply(this,arguments).then(function(r){return r.json().then(function(j){j.agents=AG;delete j.mine;
      j.settings=Object.assign({},j.settings||{},{companion:'pet',pet:'glauka',ambientAfterMs:null});
      var c={name:'Glauka',plannerAvailable:true,directAvailable:false,transcription:false,maxMessageChars:4000,maxTargets:8};
      if(!window.__old)c.glauka={v:1,journal:'on',thread:true,suggestions:true,did:true};j.commander=c;
      return new Response(JSON.stringify(j),{status:200,headers:{'content-type':'application/json'}});});});
    if(m!=='POST')return of.apply(this,arguments);
    if(['/api/commander/plan','/api/answer','/api/commander/send','/api/focus','/api/follow','/api/interrupt','/api/glauka/did'].indexOf(path)<0)return of.apply(this,arguments);
    window.__calls.push({path:path,body:b,t:Date.now()});
    if(path==='/api/commander/plan'){var id='plan-'+(++n),q=PL[String(b&&b.message||'')];
      if(window.__old)return J({ok:true,plan:{id:id,source:'model',reply:OLD.reply,deliveries:OLD.deliveries,expiresAt:Date.now()+300000}},200,window.__planDelay);
      if(!q)return J({ok:true,plan:{id:id,source:'model',reply:'I have no answer for that.',deliveries:[],actions:[],spawn:null,expiresAt:Date.now()+300000,glauka:{v:1,conversationId:b.conversationId||'c_default',intent:'chat',lang:'en',say:'I have no answer for that.',points:[],suggestions:[],refs:[],journal:'ok'}}},200,window.__planDelay);
      var sg=(q.suggestions||[]).map(function(x){var o=Object.assign({},x);if(o.kind==='send')o.planId=id;return o;});
      return J({ok:true,plan:{id:id,source:'model',reply:(q.say+' '+(q.points||[]).join('. ')).slice(0,600),deliveries:q.deliveries||[],actions:[],spawn:null,expiresAt:Date.now()+300000,
        glauka:{v:1,conversationId:b.conversationId||'c_default',intent:q.intent,lang:q.lang,say:q.say,points:q.points||[],suggestions:sg,refs:[],journal:'ok'}}},200,window.__planDelay);}
    if(path==='/api/commander/send')return J(window.__sendOk?{ok:true,results:[{agentId:'p:0:3',ok:true,message:'Delivered to the terminal.'}]}:{ok:true,results:[{agentId:'p:0:3',ok:false,message:'busy'}]},200,300);
    if(path==='/api/focus')return J({result:'focused'},200,120);
    if(path==='/api/answer')return J({ok:true,via:'decision'},200,200);
    return J({ok:true},200,100);};
  try{localStorage.setItem('mc-dock-cfg',JSON.stringify({companion:'pet',pet:'glauka'}));sessionStorage.clear();}catch(e){}})();`;

let daemon = null, chrome = null;
async function stopAll() {
  if (chrome && chrome.exitCode == null) { try { process.kill(chrome.pid, 'SIGTERM'); } catch {} }
  if (daemon && daemon.exitCode == null) { try { process.kill(daemon.pid, 'SIGTERM'); } catch {} }   // kill <PID>, nigdy wzorcem
  await sleep(400);
}

try {
  daemon = spawn(process.execPath, [DOCKD, 'run'], {
    env: { PATH: process.env.PATH, HOME, MC_DOCK_DIR: DOCK, CODEX_HOME: CODEX, MC_DOCK_PORT: String(PORT), MC_DOCK_OFFLINE: '1', MC_DOCK_NOTIFY: '0', TMPDIR: box },
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  let derr = ''; daemon.stderr.on('data', (c) => { derr += c; });
  let up = false;
  for (let i = 0; i < 60 && !up; i++) { await sleep(250); up = await fetch(BASE + '/api/health').then((r) => r.ok).catch(() => false); }
  if (!up) { console.log('NOT_RUN: piaskownica demona nie wstała\n' + derr.slice(-800)); await stopAll(); process.exit(NOT_RUN); }
  console.log('piaskownica: port ' + PORT + ', pid ' + daemon.pid);

  chrome = spawn(CHROME, ['--headless=new', '--user-data-dir=' + join(box, 'profile'), '--remote-debugging-pipe', '--no-first-run', '--no-default-browser-check',
    '--use-mock-keychain', '--password-store=basic', '--disable-background-networking', '--disable-component-update', '--disable-sync', '--disable-extensions',
    '--mute-audio', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  chrome.stdio[4].setEncoding('utf8');
  let seq = 0, buf = ''; const wait = new Map();
  chrome.stdio[4].on('data', (c) => { buf += c; let k; while ((k = buf.indexOf('\0')) >= 0) { const m = JSON.parse(buf.slice(0, k)); buf = buf.slice(k + 1); const w = m.id != null && wait.get(m.id); if (w) { wait.delete(m.id); m.error ? w.rej(new Error(m.error.message)) : w.res(m.result); } } });
  const send = (method, params = {}, sessionId) => new Promise((res, rej) => { const id = ++seq; wait.set(id, { res, rej }); chrome.stdio[3].write(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }) + '\0'); setTimeout(() => { if (wait.delete(id)) rej(new Error('timeout ' + method)); }, 30000); });

  async function openPage(extra = '') {
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    const s = (m, p) => send(m, p, sessionId);
    await s('Page.enable'); await s('Runtime.enable');
    await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: HOST });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: FETCH + extra });
    await s('Page.navigate', { url: BASE + '/?surface=module' });
    const ev = async (e) => { const r = await s('Runtime.evaluate', { expression: e, returnByValue: true, awaitPromise: true }); if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text); return r.result.value; };
    for (let i = 0; i < 80; i++) { if (await ev(`document.readyState==='complete'&&!!document.querySelector('#med.pet')`).catch(() => false)) break; await sleep(250); }
    const box = (sel) => ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)});if(!e)return null;var r=e.getBoundingClientRect();return{x:r.left,y:r.top,w:r.width,h:r.height,cx:r.left+r.width/2,cy:r.top+r.height/2}})()`);
    const mouse = (type, x, y, more = {}) => s('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1, ...more });
    const tapAt = async (x, y) => { await mouse('mouseMoved', x, y, { button: 'none' }); await mouse('mousePressed', x, y, { buttons: 1 }); await sleep(60); await mouse('mouseReleased', x, y); };
    const tap = async (sel) => { const p = await box(sel); if (!p) throw new Error('brak ' + sel); await tapAt(p.cx, p.cy); await sleep(80); };
    const drag = async (x0, y0, x1, y1, steps = 8) => { await mouse('mouseMoved', x0, y0, { button: 'none' }); await mouse('mousePressed', x0, y0, { buttons: 1 }); for (let i = 1; i <= steps; i++) { await mouse('mouseMoved', x0 + (x1 - x0) * i / steps, y0 + (y1 - y0) * i / steps, { buttons: 1 }); await sleep(16); } await mouse('mouseReleased', x1, y1); await sleep(120); };
    const shot = async (name) => { if (!shotsDir) return; const { data } = await s('Page.captureScreenshot', { format: 'png' }); writeFileSync(join(shotsDir, name + '.png'), Buffer.from(data, 'base64')); console.log('  zrzut ' + name); };
    return { s, ev, box, mouse, tapAt, tap, drag, shot, close: () => send('Target.closeTarget', { targetId }) };
  }
  const until = async (P, expr, ms = 6000) => { for (let t = 0; t < ms; t += 100) { if (await P.ev(expr).catch(() => false)) return true; await sleep(100); } return false; };
  const posted = (P) => P.ev('window.__posted.slice()');
  const calls = (P, path) => P.ev(`window.__calls.filter(function(c){return c.path===${JSON.stringify(path)}})`);
  const txt = (P, sel) => P.ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)});return e?e.innerText.replace(/\\s+/g,' ').trim():null})()`);
  const pills = (P) => P.ev(`Array.prototype.map.call(document.querySelectorAll('#cv-x .cvp'),function(e){return e.innerText.trim()})`);
  const lastVoice = async (P, verb) => (await posted(P)).filter((m) => m.voice === verb).pop();
  // a take through the medallion as under the app: press (hold), the app's events (rec, partial), release, busy, text
  async function take(P, words, { partial = null, shotPartial = null, holdMs = 450 } = {}) {
    const m = await P.box('#med');
    const n0 = (await posted(P)).filter((x) => x.voice === 'start').length;
    await P.mouse('mouseMoved', m.cx, m.cy, { button: 'none' }); await P.mouse('mousePressed', m.cx, m.cy, { buttons: 1 });
    await sleep(holdMs);
    const st = (await posted(P)).filter((x) => x.voice === 'start');
    if (st.length <= n0) { await P.mouse('mouseReleased', m.cx, m.cy); return null; }
    const rid = st[st.length - 1].rid;
    await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'rec',elapsedMs:300})`);
    if (partial) { await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'partial',text:${JSON.stringify(partial)}})`); await sleep(150); if (shotPartial) await shotPartial(); }
    await P.mouse('mouseReleased', m.cx, m.cy); await sleep(120);
    await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'busy'})`);
    await sleep(120);
    await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'text',text:${JSON.stringify(words)}})`);
    return rid;
  }
  // a take, the chosen way: a tap starts, the next tap ends — on the dial, in Master, after the cross
  async function tapTake(P, words, { partial = null, shotPartial = null } = {}) {
    const n0 = (await posted(P)).filter((x) => x.voice === 'start').length;
    await P.tap('#med'); await sleep(200);
    const st = (await posted(P)).filter((x) => x.voice === 'start');
    if (st.length <= n0) return null;
    const rid = st[st.length - 1].rid;
    await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'rec',elapsedMs:300})`);
    if (partial) { await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'partial',text:${JSON.stringify(partial)}})`); await sleep(150); if (shotPartial) await shotPartial(); }
    await P.tap('#med'); await sleep(150);
    const stop = (await posted(P)).filter((x) => x.voice === 'stop' && x.rid === rid).length;
    if (!stop) return { rid, stopped: false };
    await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'busy'})`);
    await sleep(120);
    await P.ev(`__moVoice({rid:${JSON.stringify(rid)},which:'pet',state:'text',text:${JSON.stringify(words)}})`);
    return { rid, stopped: true };
  }
  // the text sizes on the conversation screen: sans ≥ 16 px, mono ≥ 15 px (§8, K0-74)
  const SIZES = `(function(){var bad=[];document.querySelectorAll('#cv *, #cv-live *').forEach(function(e){if(!e.offsetParent&&e.offsetWidth===0)return;var t=Array.prototype.some.call(e.childNodes,function(n){return n.nodeType===3&&n.textContent.trim()});if(!t)return;var cs=getComputedStyle(e),f=parseFloat(cs.fontSize),mono=/mono|Menlo|Courier/i.test(cs.fontFamily);if(f<(mono?15:16))bad.push(e.className+':'+f);});return bad})()`;

  /* ======== the new daemon (commander.glauka) ======== */
  const P = await openPage();
  check('strona: tryb sowy aktywny, medalion z sową', await until(P, `document.querySelector('#med').classList.contains('pet')`, 10000));
  check('tarcza: podpowiedź medalionu „Tap to talk” przy sowie', /Tap to talk/.test(await P.ev(`document.getElementById('med').getAttribute('aria-label')||document.getElementById('med').title||''`) + (await txt(P, '#med-tipt') || '')), await txt(P, '#med-tipt'));

  // scene 1-3: a first take from the dial — a tap starts, the next tap ends (17.11, MUST 1); live words above the medallion, Thinking, the answer
  await P.ev('window.__planDelay=2500');
  const t1 = await tapTake(P, 'What did we do today?', { partial: 'What did we do tod', shotPartial: async () => {
    check('klik na tarczy: nagranie od razu i zakładka Master', await P.ev(`document.getElementById('stage').classList.contains('t-master')`));
    const lv = await txt(P, '#cv-live');
    check('scena 1: Listening ze słowami na żywo nad medalionem', /^listening · 0:0\d …What did we do tod$/i.test(lv), lv);
    check('scena 1: duża sowa (bez ekranu rozmowy)', !(await P.ev(`document.getElementById('pet').classList.contains('cv')`)));
    await P.shot('modul-01-listening');
  } });
  check('klik zaczyna, drugi klik kończy: {voice:"stop"} po drugim stuknięciu', !!(t1 && t1.stopped), JSON.stringify(t1));
  await sleep(300);
  check('scena 2: Thinking… z pytaniem', /thinking/i.test(await txt(P, '#cv-live')) && /What did we do today\?/.test(await txt(P, '#cv-live')), await txt(P, '#cv-live'));
  await P.shot('modul-02-thinking');
  const pc = (await calls(P, '/api/commander/plan')).pop();
  check('ciało planu: persona glauka, conversationId c_+12hex, surface module', pc && pc.body.persona === 'glauka' && /^c_[0-9a-f]{12}$/.test(pc.body.conversationId) && pc.body.surface === 'module' && pc.body.mode === 'model', JSON.stringify(pc && pc.body));
  check('scena 3: ekran rozmowy po odpowiedzi', await until(P, `document.getElementById('pet').classList.contains('cv')`, 6000));
  await sleep(400);
  const fit = await P.ev(`(function(){var a=document.getElementById('cv-a');return{sh:a.scrollHeight,ch:a.clientHeight}})()`);
  check('scena 3: odpowiedź 1 mieści się bez przewijania (scrollHeight ≤ clientHeight)', fit.sh <= fit.ch, JSON.stringify(fit));
  check('scena 3: pełny say + 5 punktów, bez „Show more”', /Docs and Forms are stuck on you\./.test(await txt(P, '#cv-a')) && (await P.ev(`document.querySelectorAll('#cv-a .pts li').length`)) === 5 && !/Show more/i.test(await txt(P, '#master')));
  check('scena 3: godziny punktów w kolumnie, po kolei', (await P.ev(`Array.prototype.map.call(document.querySelectorAll('#cv-a .pts .h'),function(e){return e.textContent}).join(',')`)) === '09:40,10:31,11:00,11:48,12:07');
  check('scena 3: czekający agenci mają przyciski: Open Docs · Open Forms · Tell me more', JSON.stringify(await pills(P)) === '["Open Docs","Open Forms","Tell me more"]', JSON.stringify(await pills(P)));
  check('scena 3: nagłówek z pytaniem, bez licznika przy jednej wymianie', (await txt(P, '#cv-q')) === 'What did we do today?' && (await txt(P, '#cv-n')) === '');
  check('scena 3: sowa w nagłówku 44×48', JSON.stringify(await P.ev(`(function(){var r=document.getElementById('pet-c').getBoundingClientRect();return[Math.round(r.left),Math.round(r.top),Math.round(r.width),Math.round(r.height)]})()`)) === '[14,120,44,48]');
  const sayMsg = (await posted(P)).filter((m) => m.say && typeof m.say === 'object').pop();
  check('most: {say:{rid,text,lang}} z samym say (≤ 200) po odpowiedzi', sayMsg && sayMsg.say.text === PLANS['What did we do today?'].say && sayMsg.say.lang === 'en' && /^[a-z0-9]{16}$/.test(sayMsg.say.rid), JSON.stringify(sayMsg));
  check('rozmiary tekstu: sans ≥ 16 px, mono ≥ 15 px', (await P.ev(SIZES)).length === 0, JSON.stringify(await P.ev(SIZES)));
  const tg = await P.ev(`Array.prototype.map.call(document.querySelectorAll('#cv .cvb, #cv .cvp'),function(e){var r=e.getBoundingClientRect();return Math.round(Math.min(r.width,r.height))})`);
  check('cele dotyku ≥ 48 px', tg.every((v) => v >= 48), JSON.stringify(tg));
  await P.shot('modul-03-odpowiedz');

  // scene 9: she speaks (the medallion's voice), then the follow-up mic
  await P.ev(`__moSay({rid:${JSON.stringify(sayMsg.say.rid)},state:'speaking',engine:'cloud'})`); await sleep(250);
  check('mowa: medalion .say, sowa w nagłówku mówi', await P.ev(`document.getElementById('med').classList.contains('say')`));
  check('mowa: napis „Speaking · tap to interrupt” obok przycisków, przyciski zostają', /Speaking · tap to interrupt/.test(await txt(P, '#cv-x')) && (await pills(P)).length === 2, await txt(P, '#cv-x'));
  await P.shot('modul-09a-mowi');
  await P.ev(`__moSay({rid:${JSON.stringify(sayMsg.say.rid)},state:'done',engine:'cloud'})`); await sleep(300);
  const fol = await lastVoice(P, 'start');
  check('scena 9: po __moSay done → {voice:"start", auto:true, which:"pet"}', fol && fol.auto === true && fol.which === 'pet' && fol.lang === 'en-US', JSON.stringify(fol));
  check('scena 9: „Go on…”, medalion .fol (bez licznika)', /Go on/.test(await txt(P, '#cv-x')) && await P.ev(`document.getElementById('med').classList.contains('fol')`), await txt(P, '#cv-x'));
  await P.shot('modul-09-follow');
  await P.ev(`__moVoice({rid:${JSON.stringify(fol.rid)},which:'pet',state:'error',error:'nothing-heard'})`); await sleep(200);
  check('FOLLOW: cisza = cichy koniec, odpowiedź zostaje, bez toastu', (await P.ev(`document.getElementById('toast').classList.contains('on')`)) === false && await P.ev(`document.getElementById('pet').classList.contains('cv')`) && !(await P.ev(`document.getElementById('med').classList.contains('fol')`)));

  // scene 4: a long answer pans with a finger
  await P.ev('window.__planDelay=300');
  await take(P, 'Tell me everything about today in detail.');
  await until(P, `/A long day/.test(document.getElementById('cv-a').innerText)`, 5000); await sleep(300);
  const lg = await P.ev(`(function(){var a=document.getElementById('cv-a');return{sh:a.scrollHeight,ch:a.clientHeight,len:a.innerText.length,more:a.classList.contains('more')}})()`);
  check('scena 4: długa odpowiedź ≥ 900 znaków przewija się w polu, cień u dołu', lg.len >= 900 && lg.sh > lg.ch && lg.more, JSON.stringify(lg));
  await P.s('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 1 });
  const ab = await P.box('#cv-a');
  await P.s('Input.synthesizeScrollGesture', { x: Math.round(ab.cx), y: Math.round(ab.y + ab.h - 40), yDistance: -260, gestureSourceType: 'touch', speed: 900 });
  await sleep(500);
  const st4 = await P.ev(`document.getElementById('cv-a').scrollTop`);
  check('scena 4: przesunięcie palcem przewija odpowiedź (pan-y)', st4 > 60, 'scrollTop=' + st4);
  check('scena 4: licznik wymian 2/2', (await txt(P, '#cv-n')) === '2/2');
  await P.shot('modul-04-dluga-przewinieta');
  await P.s('Emulation.setTouchEmulationEnabled', { enabled: false });

  // scene 5: question 4 — Keep v1 · Remove v1 · Open Docs (first: Thinking inside the thread, the last answer dimmed)
  await P.ev('window.__planDelay=2000');
  await take(P, 'What is Docs waiting for?');
  await sleep(500);
  check('w wątku: Thinking… w linii akcji, pytanie w nagłówku, poprzednia odpowiedź ukryta', /thinking/i.test(await txt(P, '#cv-x')) && (await txt(P, '#cv-q')) === 'What is Docs waiting for?'
    && (await txt(P, '#cv-n')) === '3/3' && await P.ev(`document.getElementById('cv-a').classList.contains('old')&&getComputedStyle(document.getElementById('cv-a')).opacity==='0'`), await txt(P, '#cv-x'));
  await P.shot('modul-02b-thinking-w-watku');
  await P.ev('window.__planDelay=300');
  await until(P, `/keep the v1 API section/.test(document.getElementById('cv-a').innerText)`, 5000); await sleep(300);
  check('scena 5: akcje Keep v1 · Remove v1 · Open Docs', JSON.stringify(await pills(P)) === '["Keep v1","Remove v1","Open Docs"]', JSON.stringify(await pills(P)));
  check('scena 5: confirm w obrysie, bez pełnego pomarańczu', await P.ev(`Array.prototype.every.call(document.querySelectorAll('#cv-x .cvp'),function(e){var b=getComputedStyle(e).backgroundColor;return b==='rgba(0, 0, 0, 0)'||b==='transparent'})`));
  await P.shot('modul-05-akcje-docs');
  // a refusal phrase drops the one action to confirm? (there are two: no word consent) — "no" goes to the planner here
  await P.tap('#cv-x .cvp');   // Keep v1
  await until(P, `/Answered Docs: Keep v1/.test(document.getElementById('cv-x').innerText)`, 4000);
  const an = (await calls(P, '/api/answer')).pop(), did = (await calls(P, '/api/glauka/did')).pop();
  check('answer: POST /api/answer {id, requestId, option:0, by:"module"}', an && an.body.id === 'p:0:2' && an.body.requestId === DOCS_REQ && an.body.option === 0 && an.body.by === 'module', JSON.stringify(an && an.body));
  check('answer: POST /api/glauka/did z etykietą i s1', did && did.body.kind === 'answer' && did.body.suggestionId === 's1' && did.body.label === 'Keep v1' && did.body.ok === true && /^c_[0-9a-f]{12}$/.test(did.body.conversationId), JSON.stringify(did && did.body));
  check('answer: linia wyniku „Answered Docs: Keep v1.”', /Answered Docs: Keep v1\./.test(await txt(P, '#cv-x')));
  check('answer: „Open Docs” zostaje pod kciukiem obok linii wyniku (bez 6 s czekania)', JSON.stringify(await pills(P)) === '["Open Docs"]', JSON.stringify(await pills(P)));
  await P.shot('modul-05b-odpowiedziane');

  // question 5: "Open it" — open runs at once (run:"now")
  const f0 = (await calls(P, '/api/focus')).length;
  await take(P, 'Open it');
  await until(P, `/Opened Docs/.test(document.getElementById('cv-x').innerText)`, 5000);
  const fo = (await calls(P, '/api/focus')).slice(f0);
  check('pytanie 5: open z run:"now" woła /api/focus od razu', fo.length === 1 && fo[0].body.id === 'p:0:2' && fo[0].body.resume === true, JSON.stringify(fo));

  // scene 6: question 10 — Send to Invoices with the prompt; "ok" is no consent; "yes" → countdown → Sent
  await take(P, 'Tell Invoices to add a test for a zero VAT rate.');
  await until(P, `/zero VAT rate/.test(document.getElementById('cv-a').innerText)`, 5000); await sleep(300);
  check('scena 6: „Send to Invoices” i treść polecenia pod odpowiedzią', JSON.stringify(await pills(P)) === '["Send to Invoices"]' && /→ invoices/i.test(await txt(P, '#cv-a .dlv')) && /Verify that the VAT amount is 0/.test(await txt(P, '#cv-a .dlv')), (await txt(P, '#cv-a')));
  await P.shot('modul-06a-send');
  const plansBeforeOk = (await calls(P, '/api/commander/plan')).length;
  await take(P, 'ok');
  await until(P, `/Anything else/.test(document.getElementById('cv-a').innerText)`, 4000);
  check('„ok” nie jest zgodą: idzie do planera, bez odliczania', (await calls(P, '/api/commander/plan')).length === plansBeforeOk + 1 && !/Sending to/.test(await txt(P, '#cv-x')) && (await calls(P, '/api/commander/send')).length === 0);
  // back to the plan: ask again, then "yes"
  await take(P, 'Tell Invoices to add a test for a zero VAT rate.');
  await until(P, `/zero VAT rate/.test(document.getElementById('cv-a').innerText)&&document.querySelectorAll('#cv-x .cvp').length===1`, 5000); await sleep(200);
  const plansBeforeYes = (await calls(P, '/api/commander/plan')).length;
  await take(P, 'Yes.');
  await sleep(250);
  check('scena 6: „yes” → odliczanie „Sending to Invoices… 3” z Cancel', /Sending to Invoices… [23]/.test(await txt(P, '#cv-x')) && JSON.stringify(await pills(P)) === '["Cancel"]' && (await calls(P, '/api/commander/plan')).length === plansBeforeYes, await txt(P, '#cv-x'));
  await P.shot('modul-06b-odliczanie');
  check('scena 6: po 3 s wysyłka i „Sent to Invoices.”', await until(P, `/Sent to Invoices\\./.test(document.getElementById('cv-x').innerText)`, 5000), await txt(P, '#cv-x'));
  const sd = (await calls(P, '/api/commander/send')).pop();
  check('send: POST /api/commander/send {planId} tego planu', sd && /^plan-\d+$/.test(sd.body.planId), JSON.stringify(sd && sd.body));
  await P.shot('modul-06c-wyslane');
  // Cancel in the countdown stops it; "no" drops the action
  await take(P, 'Tell Invoices to add a test for a zero VAT rate.');
  await until(P, `document.querySelectorAll('#cv-x .cvp').length===1&&/Send to/.test(document.getElementById('cv-x').innerText)`, 5000);
  const sendsBefore = (await calls(P, '/api/commander/send')).length;
  await take(P, 'tak wyślij'); await sleep(300);
  await P.tap('#cv-x .cvp'); await sleep(3400);
  check('Cancel w odliczaniu: nic nie wysłane, „Cancelled.”', (await calls(P, '/api/commander/send')).length === sendsBefore && /Cancelled\./.test(await txt(P, '#cv-x')), await txt(P, '#cv-x'));
  await sleep(6300);
  await take(P, 'no'); await sleep(300);
  check('„no” porzuca jedyną akcję do potwierdzenia', (await pills(P)).length === 0 && (await calls(P, '/api/commander/send')).length === sendsBefore, JSON.stringify(await pills(P)));

  // scene 7: question 11 — only Open Invoices
  await take(P, 'Push Invoices to main.');
  await until(P, `/can't push for you/.test(document.getElementById('cv-a').innerText)`, 5000); await sleep(200);
  check('scena 7: tylko „Open Invoices”', JSON.stringify(await pills(P)) === '["Open Invoices"]', JSON.stringify(await pills(P)));
  await P.shot('modul-07-push-tylko-open');

  // scene 8: history — the ring keeps 8; swipe right goes back, Latest returns
  const nx = await txt(P, '#cv-n');
  const [cur, tot] = nx.split('/').map(Number);
  check('scena 8: licznik N/N przy ostatniej wymianie (≤ 8)', cur === tot && tot <= 8 && tot >= 3, nx);
  const ar = await P.box('#cv-a');
  for (let i = 0; i < tot - 1; i++) await P.drag(ar.x + 120, ar.cy, ar.x + 420, ar.cy + 10);
  check('scena 8: przesunięcia w prawo wracają do wymiany 1/' + tot, (await txt(P, '#cv-n')) === '1/' + tot, await txt(P, '#cv-n'));
  check('scena 8: przy starszej wymianie pastylka „Latest ›”', JSON.stringify(await pills(P)) === '["Latest ›"]', JSON.stringify(await pills(P)));
  await P.shot('modul-08-historia');
  await P.drag(ar.x + 420, ar.cy, ar.x + 120, ar.cy + 10); await sleep(450);
  check('scena 8: przesunięcie w lewo = następna (2/' + tot + ')', (await txt(P, '#cv-n')) === '2/' + tot, await txt(P, '#cv-n'));
  await P.tap('#cv-x .cvp');
  check('„Latest ›” wraca do ostatniej', (await txt(P, '#cv-n')) === tot + '/' + tot);

  // scene 11: 25 s without a touch — still on screen (the old bubble faded after 20 s)
  if (!FAST) {
    await sleep(25500);
    check('scena 11: po 25 s bez dotyku odpowiedź nadal widoczna', await P.ev(`document.getElementById('pet').classList.contains('cv')&&document.getElementById('stage').classList.contains('t-master')`));
    await P.shot('modul-11-po-25s');
  }
  // a tap beside the answer cancels nothing; the speaker mutes the next replies; the cross goes home, the thread stays
  await P.tapAt(360, 300); await sleep(200);
  check('dotyk obok odpowiedzi nie zamyka rozmowy', await P.ev(`document.getElementById('pet').classList.contains('cv')`));
  await P.tap('#cv-mute'); await sleep(100);
  const nSay = (await posted(P)).filter((m) => m.say).length;
  await take(P, 'Co zrobiliśmy dzisiaj?');
  await until(P, `/Dziś Deck/.test(document.getElementById('cv-a').innerText)`, 5000); await sleep(200);
  check('głośnik wyciszony: bez {say} do aplikacji', (await posted(P)).filter((m) => m.say).length === nSay);
  check('odpowiedź po polsku (lang pl), etykiety EN', /Dziś Deck/.test(await txt(P, '#cv-a')) && JSON.stringify(await pills(P)) === '["Open Docs"]');
  const ids = new Set((await calls(P, '/api/commander/plan')).map((c) => c.body.conversationId));
  check('jeden wątek: każde pytanie z tym samym conversationId', ids.size === 1, JSON.stringify([...ids]));
  await P.tap('[data-vact="close"]'); await sleep(400);
  check('„×” zamyka rozmowę i wraca do tarczy', !(await P.ev(`document.getElementById('pet').classList.contains('cv')`)) && !(await P.ev(`document.getElementById('stage').classList.contains('t-master')`)));
  // the thread goes on within 20 min: the next question shows the history count; after the cross a tap talks at once (MUST 1)
  const tx = await tapTake(P, 'Push Invoices to main.');
  check('po „×”: stuknięcie w medalion od razu nagrywa, drugie kończy', !!(tx && tx.stopped), JSON.stringify(tx));
  await until(P, `document.getElementById('pet').classList.contains('cv')`, 5000); await sleep(200);
  const nn = await txt(P, '#cv-n');
  check('wątek trwa po „×”: następne pytanie kontynuuje (N/N > 1)', /^(\d)\/\1$/.test(nn) && +nn[0] > 1, nn);
  await P.tap('[data-vact="new"]'); await sleep(300);
  check('„New chat”: nowy conversationId, czysty widok', !(await P.ev(`document.getElementById('pet').classList.contains('cv')`)));
  await take(P, 'What did we do today?');
  await until(P, `document.getElementById('pet').classList.contains('cv')`, 5000);
  const ids2 = (await calls(P, '/api/commander/plan')).map((c) => c.body.conversationId);
  check('„New chat”: inne conversationId', ids2[ids2.length - 1] !== ids2[ids2.length - 2] && (await txt(P, '#cv-n')) === '');
  // 3 min without a touch and without speech: back to the dial (the clock is moved, not waited for); the thread outlives it
  const lastSay = (await posted(P)).filter((m) => m.say && typeof m.say === 'object').pop();
  if (lastSay) await P.ev(`__moSay({rid:${JSON.stringify(lastSay.say.rid)},state:'done',engine:'off'})`);   // her last reply has been read out
  await P.ev('window.__skew=181000'); await sleep(1400);
  check('3 min bez dotyku i mowy → rozmowa zamknięta, tarcza', !(await P.ev(`document.getElementById('pet').classList.contains('cv')`)) && !(await P.ev(`document.getElementById('stage').classList.contains('t-master')`)));
  await tapTake(P, 'Open it');
  await until(P, `document.getElementById('pet').classList.contains('cv')&&/Opening the Docs terminal/.test(document.getElementById('cv-a').innerText)&&!document.getElementById('cv-a').classList.contains('old')`, 5000); await sleep(300);
  const id3 = (await calls(P, '/api/commander/plan')).map((c) => c.body.conversationId);
  check('po 3 min (< 20 min) to ten sam wątek', id3[id3.length - 1] === id3[id3.length - 2] && (await txt(P, '#cv-n')) === '2/2', JSON.stringify(id3.slice(-2)));
  await P.ev('window.__skew=181000+1201000'); await sleep(300);
  await take(P, 'Open it');
  await until(P, `(document.getElementById('cv-n').textContent==='')`, 5000);
  const id4 = (await calls(P, '/api/commander/plan')).map((c) => c.body.conversationId);
  check('po 20 min bez wymiany nowy wątek (nowe conversationId)', id4.length === id3.length + 1 && id4[id4.length - 1] !== id4[id4.length - 2], JSON.stringify({ n3: id3.length, n4: id4.length, ids: id4.slice(-2) }));
  // a swipe down on the header closes
  const hb = await P.box('#cv-h');
  await P.drag(hb.x + 200, hb.cy, hb.x + 210, hb.cy + 160);
  check('przesunięcie w dół po nagłówku zamyka rozmowę', !(await P.ev(`document.getElementById('pet').classList.contains('cv')`)));
  // the body's shape on the sandbox daemon of this branch: refused only on a 400 (the offline sandbox has no planner)
  const shape = await P.ev(`fetch.call(window,'/api/agents?monitor=1').then(function(){return 0}).catch(function(){return 0})`);
  void shape;
  const st400 = await fetch(BASE + '/api/commander/plan', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-MC-Dock': '1' }, body: JSON.stringify(pc.body) }).then((r) => r.status).catch(() => -1);
  check('kształt ciała planu przyjęty przez demona z gałęzi (nie 400)', st400 !== 400 && st400 !== -1, 'status ' + st400);
  const errs = await P.ev(`(window.__errs||[]).length`);
  void errs;
  await P.close();

  /* ======== an old daemon (no commander.glauka) ======== */
  const O = await openPage(`;window.__old=true;`);
  await until(O, `document.querySelector('#med').classList.contains('pet')`, 10000);
  await tapTake(O, 'Tell Invoices to add a test for a zero VAT rate.');
  await until(O, `document.getElementById('pet').classList.contains('cv')`, 5000); await sleep(300);
  const oc = (await calls(O, '/api/commander/plan')).pop();
  check('stary demon: persona glauka, bez conversationId i surface', oc && oc.body.persona === 'glauka' && oc.body.conversationId === undefined && oc.body.surface === undefined, JSON.stringify(oc && oc.body));
  check('scena 10: reply w polu odpowiedzi (markdown jako tekst), akcje Send/Cancel + czip agenta', /add a test for a zero VAT rate/.test(await txt(O, '#cv-a')) && !/\*\*/.test(await txt(O, '#cv-a'))
    && JSON.stringify(await pills(O)) === '["Send to Invoices","Cancel","Open Forms"]', JSON.stringify(await pills(O)));
  const os = (await posted(O)).filter((m) => m.say && typeof m.say === 'object').pop();
  check('stary demon: mowa = reply skrócone (≤ 200, bez markdownu)', os && os.say.text.length <= 200 && !/\*/.test(os.say.text) && /^I suggest asking Invoices/.test(os.say.text), JSON.stringify(os));
  await O.shot('modul-10-stary-demon');
  const sendsO = (await calls(O, '/api/commander/send')).length, plansO = (await calls(O, '/api/commander/plan')).length;
  await take(O, 'yes'); await sleep(400);
  check('stary demon: „yes” nie jest zgodą (plan bez listy „nigdy sam”) — bez odliczania, idzie do planera', (await calls(O, '/api/commander/send')).length === sendsO && !/Sending to/.test(await txt(O, '#cv-x')) && (await calls(O, '/api/commander/plan')).length === plansO + 1, await txt(O, '#cv-x'));
  await until(O, `document.querySelectorAll('#cv-x .cvp').length>0`, 4000);
  // back to the first exchange's Send
  await take(O, 'Tell Invoices to add a test for a zero VAT rate.');
  await until(O, `/Send to Invoices/.test(document.getElementById('cv-x').innerText)`, 4000);
  await O.tap('#cv-x .cvp');
  check('stary demon: Send wysyła plan', await until(O, `/Sent to Invoices\\./.test(document.getElementById('cv-x').innerText)`, 4000) && (await calls(O, '/api/glauka/did')).length === 0);
  await O.close();
} catch (e) {
  check('przebieg bez wyjątku', false, String(e && e.stack || e));
} finally {
  await stopAll();
}
const fail = results.filter((r) => !r.ok).length;
console.log((fail ? 'FAIL' : 'PASS') + ' ' + (results.length - fail) + '/' + results.length);
process.exit(fail ? 1 : 0);
