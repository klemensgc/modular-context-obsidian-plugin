// T-NOC-GLAUKA (WP-NOC K.10, propozycja K0-66): reżyser animacji Glauki w żywej stronie tablicy. Headless Chrome 720×720 przez rurę CDP
// (bez portu debugowania, własny profil w piaskownicy) i piaskownica demona z dist/ (dockd.cjs run) na porcie z zakresu 47940–47949;
// HOME, MC_DOCK_DIR i CODEX_HOME w /private/tmp/mo-noc-glauka-*, kopia arkusza Glauki z katalogu Codexa, MC_DOCK_OFFLINE=1, MC_DOCK_NOTIFY=0.
// Hak na CanvasRenderingContext2D.drawImage zapisuje (wiersz, kolumna) komórki atlasu rysowanej na #pet-c (duża sowa, Master) i #med-pet
// (medalion w dolnym pasku). Sprawdza:
//  (a) Master, stan Working (strona bez demo, /api/agents z piaskownicy + trzech pracujących agentów dopisanych w fetch), 6 s: w oknach
//      100 ms pary (wiersz, kolumna) obu płócien pokrywają się ≤ 30 %, medalion stoi głównie na wierszu 9 kol. 0 (patrzy w górę, ≥ 50 % okien);
//  (b) Agents (demo, scena multi: stan stały, B czeka bez karty), 6 s: medalion ≥ 2 różne komórki z puli {0,5,7,8,9,10}, nigdy 1/2/3/4/6,
//      i patrzy w górę (14.11: w medalionie patrzy w górę): nigdy komórki spojrzenia w dół
//      (9,5–7 i 10,0–3) ani półprzymkniętego mrugnięcia wiersza 0, ≥ 70 % okien w niebie (9,0–2, 10,6–7), głowa w górze rysowana niżej (dy > 0);
//  (c) dotyk sowy: #pet-c rysuje wiersz 3, medalion nie;
//  (d) petEvent("done-verified") (hak window.__petEvent, tylko z ?petfast=1): duża rysuje wiersz 4 i pojawiają się iskry (#pet-fx i),
//      medalion rysuje wiersz 8 i znaczek ✓ (#med .pbd.on);
//  (e) CDP Emulation.setEmulatedMedia prefers-reduced-motion: reduce → obie powierzchnie tylko kolumna 0 (strona słucha zmiany);
//  ponadto: dotyk sceny (spojrzenie), „!” przy błędzie planu, spawned (machanie, przechadzka tam i z powrotem, medalion w stronę Agents).
// Zrzuty (opcjonalnie): --shots <katalog> (stałe kadry + seria 6 klatek, iskry i ✓, „!”, spojrzenie).
// Piaskownica zatrzymywana wyłącznie po PID dziecka (kill <PID>), nigdy wzorcem nazwy procesu.
// Użycie: node packages/daemon/scripts/t-noc-glauka.mjs [--shots <katalog>]. Kody: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome, dist albo peta).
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
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (name, ok, detail = '') => { results.push({ name, ok }); console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok && !process.env.T_VERBOSE ? '' : detail ? '  ' + detail : '')); };

const CHROME = ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium']
  .find((p) => { try { accessSync(p, constants.X_OK); return true; } catch { return false; } });
const DOCKD = join(ROOT, 'dist/dockd.cjs');
const PET_SRC = join(homedir(), '.codex/pets/glauka');
if (!CHROME || !existsSync(DOCKD) || !existsSync(join(PET_SRC, 'pet.json'))) {
  console.log('NOT_RUN: ' + (!CHROME ? 'brak Chrome' : !existsSync(DOCKD) ? 'brak dist/dockd.cjs (npm run build:daemon)' : 'brak ~/.codex/pets/glauka'));
  process.exit(NOT_RUN);
}

function freePort(p) { return new Promise((res) => { const s = createServer(); s.once('error', () => res(false)); s.listen(p, '127.0.0.1', () => s.close(() => res(true))); }); }
// T_PORTS="<od>-<do>": inny zakres portów piaskownicy (np. 47962-47969, gdy równoległe tory dzielą maszynę); domyślnie 47940–47949
const T_PORTS = /^(\d{5})-(\d{5})$/.exec(process.env.T_PORTS || '');
async function pickPort() {
  if (T_PORTS) { for (let p = +T_PORTS[1]; p <= +T_PORTS[2]; p++) if (p !== 47823 && await freePort(p)) return p; return null; }
  for (let p = 47941; p <= 47949; p++) if (await freePort(p)) return p; if (await freePort(47940)) return 47940; return null;
}

const box = mkdtempSync(process.env.T_BOX_PREFIX || '/private/tmp/mo-noc-glauka-');   // T_BOX_PREFIX: another sandbox prefix (e.g. /private/tmp/mo-taby-glauka-)
const HOME = join(box, 'home'), DOCK = join(HOME, '.mc-dock'), CODEX = join(HOME, '.codex');
mkdirSync(join(CODEX, 'pets'), { recursive: true }); mkdirSync(DOCK, { recursive: true });
cpSync(PET_SRC, join(CODEX, 'pets/glauka'), { recursive: true });
const PORT = await pickPort();
if (!PORT) { console.log('NOT_RUN: zajęte porty 47940–47949'); process.exit(NOT_RUN); }
const BASE = 'http://127.0.0.1:' + PORT;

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
  console.log('piaskownica: ' + BASE + ' pid ' + daemon.pid + ' (' + box + ')');

  chrome = spawn(CHROME, ['--headless=new', '--user-data-dir=' + join(box, 'profile'), '--remote-debugging-pipe', '--no-first-run', '--no-default-browser-check',
    '--use-mock-keychain', '--password-store=basic', '--disable-background-networking', '--disable-component-update', '--disable-sync', '--disable-extensions',
    '--mute-audio', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  chrome.stdio[4].setEncoding('utf8');
  let seq = 0, buf = ''; const wait = new Map();
  chrome.stdio[4].on('data', (c) => { buf += c; let k; while ((k = buf.indexOf('\0')) >= 0) { const m = JSON.parse(buf.slice(0, k)); buf = buf.slice(k + 1); const w = m.id != null && wait.get(m.id); if (w) { wait.delete(m.id); m.error ? w.rej(new Error(m.error.message)) : w.res(m.result); } } });
  const send = (method, params = {}, sessionId) => new Promise((res, rej) => { const id = ++seq; wait.set(id, { res, rej }); chrome.stdio[3].write(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }) + '\0'); setTimeout(() => { if (wait.delete(id)) rej(new Error('timeout ' + method)); }, 20000); });

  // the draw hook (before any page script): row/col of the atlas cell each canvas draws, by the source rectangle (the medallion crops inside the cell)
  const HOOK = `(function(){var o=CanvasRenderingContext2D.prototype.drawImage;window.__dl=[];
    CanvasRenderingContext2D.prototype.drawImage=function(im,sx,sy){try{var id=this.canvas&&this.canvas.id;if(!id&&this.canvas&&this.canvas.parentNode&&this.canvas.parentNode.id==='perch')id='perch';if((id==='pet-c'||id==='med-pet'||id==='perch')&&arguments.length>=9){var iw=im.naturalWidth||0;if(iw){var cw=iw/8,ch=cw*208/192;window.__dl.push({id:id,t:performance.now(),col:Math.floor(sx/cw+1e-6),row:Math.floor(sy/ch+1e-6),dy:arguments[6]});}}}catch(e){}return o.apply(this,arguments)}})();`;
  // three working agents added to the sandbox's (empty, offline) /api/agents, the pet chosen in its settings: a steady "Working" board
  const WORKING = `(function(){var of=window.fetch;function ag(n){var now=Date.now();return{id:'t:'+n,sessionId:'t-'+n,name:['Refactor the parser','Write the tests','Sync the docs'][n-1],glyphSvg:'',tool:'claude',tint:'229,145,91',kind:'claude',meta:'Claude Code',where:'~/x · ttys00'+n,since:now-600000*n,group:'working',detail:{kind:'doing',text:'Working'},certainty:'certain',ageMs:n*700,elapsedMs:600000*n,activity:[],errors:[],feed:[],verdict:null,verdictAt:null,report:null,judging:false,empty:false,nudge:null,lastNudge:null,active:true,inPlugin:false,workflows:[],request:null,canRetry:false,networkError:false,closed:false,resumable:false};}
    window.fetch=function(u){var s=String(u&&u.url||u);if(/\\/api\\/agents(\\?|$)/.test(s))return of.apply(this,arguments).then(function(r){return r.json().then(function(j){j.agents=(j.agents||[]).concat([ag(1),ag(2),ag(3)]);j.settings=Object.assign({},j.settings||{},{companion:'pet',pet:'glauka'});return new Response(JSON.stringify(j),{status:200,headers:{'content-type':'application/json'}});});});return of.apply(this,arguments);};
    try{localStorage.setItem('mc-dock-cfg',JSON.stringify({companion:'pet',pet:'glauka'}))}catch(e){}})();`;

  async function openPage(url, extra) {
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    const s = (m, p) => send(m, p, sessionId);
    await s('Page.enable'); await s('Runtime.enable');
    await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: HOOK });
    if (extra) await s('Page.addScriptToEvaluateOnNewDocument', { source: extra });
    await s('Page.navigate', { url });
    const ev = async (e) => { const r = await s('Runtime.evaluate', { expression: e, returnByValue: true, awaitPromise: true }); if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text); return r.result.value; };
    for (let i = 0; i < 80; i++) { if (await ev(`document.readyState==='complete'&&!!document.querySelector('#med.pet')`).catch(() => false)) break; await sleep(250); }
    const centre = (sel) => ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)});if(!e)return null;var r=e.getBoundingClientRect();return{x:r.left+r.width/2,y:r.top+r.height/2}})()`);
    const mouse = (type, x, y, more = {}) => s('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1, ...more });
    const tapAt = async (x, y) => { await mouse('mouseMoved', x, y, { button: 'none' }); await mouse('mousePressed', x, y, { buttons: 1 }); await sleep(50); await mouse('mouseReleased', x, y); };
    const tap = async (sel) => { const p = await centre(sel); if (!p) throw new Error('brak ' + sel); await tapAt(p.x, p.y); };
    const shot = async (name, clip, scale = 1) => { if (!shotsDir) return; const p = { format: 'png' }; if (clip) p.clip = { ...clip, scale }; const { data } = await s('Page.captureScreenshot', p); writeFileSync(join(shotsDir, name + '.png'), Buffer.from(data, 'base64')); console.log('  zrzut ' + name); };
    const tabNow = () => ev(`(document.querySelector('.tab.on')||{dataset:{}}).dataset.tab||''`);
    return { s, ev, tap, tapAt, centre, shot, tabNow, close: () => send('Target.closeTarget', { targetId }) };
  }
  // the (row,col) each canvas shows in each 100 ms window of [t0, t1)
  function windows(log, id, t0, t1) {
    const evs = log.filter((d) => d.id === id).sort((a, b) => a.t - b.t), out = [];
    let i = 0, cur = null;
    for (let t = t0; t < t1; t += 100) { while (i < evs.length && evs[i].t <= t) cur = evs[i++]; out.push(cur ? cur.row + ',' + cur.col : null); }
    return out;
  }
  const drawsSince = (P, t0) => P.ev(`window.__dl.filter(function(d){return d.t>=${t0}})`);
  if (shotsDir) mkdirSync(shotsDir, { recursive: true });

  // ---- (a) Master, Working, 6 s: two choreographies, the medallion looks up at the owl ----
  {
    const P = await openPage(BASE + '/?petfast=1', WORKING);
    await sleep(1500);
    await P.tap('#med'); await sleep(1200);
    const lab = await P.ev(`document.getElementById('pet-c').getAttribute('aria-label')`), tb = await P.tabNow();
    check('(a) Master z dużą sową w stanie Working', tb === 'master' && /Working/.test(lab || ''), JSON.stringify({ tab: tb, label: lab }));
    const t0 = await P.ev('performance.now()');
    await sleep(6000);
    const t1 = await P.ev('performance.now()'), log = await P.ev('window.__dl.slice()');
    const wb = windows(log, 'pet-c', t0, t1), wm = windows(log, 'med-pet', t0, t1);
    const same = wb.filter((x, i) => x && x === wm[i]).length, n = wb.length, up = wm.filter((x) => x === '9,0').length;
    check('(a) pary (wiersz,kolumna) obu płócien w tych samych oknach 100 ms pokrywają się ≤ 30 %', same / n <= 0.3, `wspólne ${same}/${n}`);
    check('(a) medalion na Master patrzy w górę (wiersz 9 kol. 0) w ≥ 50 % okien', up / n >= 0.5, `9,0: ${up}/${n}; rozkład ${JSON.stringify(wm.reduce((o, x) => (o[x] = (o[x] || 0) + 1, o), {}))}`);
    const bigRows = [...new Set(log.filter((d) => d.id === 'pet-c' && d.t >= t0).map((d) => d.row))];
    check('(a) duża sowa gra pracę (wiersz 7) i zerka w bok (9/10)', bigRows.includes(7) && (bigRows.includes(9) || bigRows.includes(10)), JSON.stringify(bigRows));
    await P.close();
  }

  // ---- the demo (scene multi: B waits without its card, nothing new comes in): (b) … (e) ----
  {
    const P = await openPage(BASE + '/?demo=1&scene=multi&companion=pet&pet=glauka&petfast=1');
    await sleep(1500);
    const tb = await P.tabNow();
    if (tb !== 'agents') { await P.tap('.tab[data-tab="agents"]'); await sleep(600); }
    await P.shot('01-agents-z-medalionem');
    const t0 = await P.ev('performance.now()');
    await sleep(6000);
    const t1 = await P.ev('performance.now()');
    const d = await drawsSince(P, t0), md = d.filter((x) => x.id === 'med-pet'), rows = [...new Set(md.map((x) => x.row))].sort((a, b) => a - b);
    const cells = [...new Set(md.map((x) => x.row + ',' + x.col))];
    check('(b) Agents, 6 s: medalion ≥ 2 różne komórki z puli', cells.length >= 2 && rows.every((r) => [0, 5, 7, 8, 9, 10].includes(r)), JSON.stringify(cells));
    check('(b) medalion nigdy nie rysuje wierszy 1/2/3/4/6', !md.some((x) => [1, 2, 3, 4, 6].includes(x.row)), JSON.stringify(rows));
    const DOWN = ['9,5', '9,6', '9,7', '10,0', '10,1', '10,2', '10,3', '0,2', '0,4'], SKY = ['9,0', '9,1', '9,2', '10,6', '10,7'];
    check('(b) medalion nie patrzy w dół (9,5–7, 10,0–3) i nie mruga półprzymkniętym okiem (0,2 / 0,4)', !cells.some((k) => DOWN.includes(k)), JSON.stringify(cells));
    const wmb = windows(await P.ev('window.__dl.slice()'), 'med-pet', t0, t1), sky = wmb.filter((x) => SKY.includes(x)).length;
    check('(b) medalion patrzy w górę (9,0–2, 10,6–7) w ≥ 70 % okien 100 ms', sky / wmb.length >= 0.7, `${sky}/${wmb.length}; ${JSON.stringify(wmb.reduce((o, x) => (o[x] = (o[x] || 0) + 1, o), {}))}`);
    check('(b) głowa w górze rysowana niżej w kole (dy > 0), pozostałe bez przesunięcia', md.filter((x) => ['9,0', '9,1', '10,7'].includes(x.row + ',' + x.col)).every((x) => x.dy > 0) && md.filter((x) => x.row < 9).every((x) => !x.dy),
      JSON.stringify(md.map((x) => x.row + ',' + x.col + '@' + x.dy)));
    check('(b) poza Master duża sowa nie jest rysowana', !d.some((x) => x.id === 'pet-c'), String(d.filter((x) => x.id === 'pet-c').length));
    if (shotsDir) await P.shot('05a-medalion-agents-zblizenie-x2', { x: 230, y: 560, width: 260, height: 160 }, 2);

    await P.tap('#med'); await sleep(1500);
    check('(c..e) Master z sową', (await P.tabNow()) === 'master' && (await P.ev(`document.getElementById('master').className`)).includes('pet'));
    await P.shot('02-master-pet-glowny-ekran');
    // a series of 6 frames, ~150 ms apart: the owl and the medallion at the same moments
    if (shotsDir) for (let i = 0; i < 6; i++) { await P.shot('06-seria-' + i, { x: 0, y: 0, width: 720, height: 720 }, 0.5); await sleep(150); }

    // (c) a tap on the owl: the big owl waves (row 3), the medallion never
    let ta = await P.ev('performance.now()');
    await P.tap('#pet-c'); await sleep(250); await P.shot('03-machanie-po-dotyku'); await sleep(1100);
    let dd = await drawsSince(P, ta);
    check('(c) dotyk sowy: #pet-c rysuje wiersz 3', dd.some((x) => x.id === 'pet-c' && x.row === 3), JSON.stringify(dd.filter((x) => x.id === 'pet-c').map((x) => x.row)));
    check('(c) dotyk sowy: medalion nie rysuje wiersza 3', !dd.some((x) => x.id === 'med-pet' && x.row === 3), JSON.stringify(dd.filter((x) => x.id === 'med-pet').map((x) => x.row)));

    // a tap on the stage to the left: the owl looks there (rows 9/10)
    ta = await P.ev('performance.now()');
    await P.tapAt(60, 200); await sleep(300); await P.shot('08-spojrzenie-za-dotykiem'); await sleep(400);
    dd = await drawsSince(P, ta);
    check('dotyk sceny: duża sowa patrzy w stronę dotyku (wiersz 9/10)', dd.some((x) => x.id === 'pet-c' && x.row >= 9), JSON.stringify(dd.filter((x) => x.id === 'pet-c').map((x) => x.row + ',' + x.col)));
    await sleep(1200);

    // (d) done-verified: the jump with sparks, the medallion's review row and its check
    ta = await P.ev('performance.now()');
    await P.ev('window.__petEvent("done-verified")');
    let sparks = 0, ok = '';
    for (let i = 0; i < 10; i++) {
      await sleep(60);
      const st = await P.ev(`(function(){var b=document.querySelector('#med .pbd.on');return{sp:document.querySelectorAll('#pet-fx i').length,ok:b?b.textContent:''}})()`);
      if (st.sp) sparks = Math.max(sparks, st.sp);
      if (st.ok) ok = st.ok;
      if (i === 5) await P.shot('04-skok-iskry-i-ptaszek');
    }
    await sleep(900);
    dd = await drawsSince(P, ta);
    check('(d) done-verified: duża rysuje wiersz 4 (skok)', dd.some((x) => x.id === 'pet-c' && x.row === 4), JSON.stringify(dd.filter((x) => x.id === 'pet-c').map((x) => x.row)));
    check('(d) done-verified: iskry (6–8 kropek)', sparks >= 6 && sparks <= 8, String(sparks));
    check('(d) done-verified: medalion rysuje wiersz 8', dd.some((x) => x.id === 'med-pet' && x.row === 8), JSON.stringify(dd.filter((x) => x.id === 'med-pet').map((x) => x.row)));
    check('(d) done-verified: znaczek ✓ na medalionie', ok === '✓', JSON.stringify(ok));
    check('(d) iskry znikają po efekcie (≤ 600 ms)', (await P.ev(`document.querySelectorAll('#pet-fx i').length`)) === 0);
    await sleep(800);

    // a planner error: "!" over the owl (red) and on the medallion
    await P.ev('window.__petEvent("plan-error")'); await sleep(200);
    const bang = await P.ev(`(function(){var a=document.getElementById('pet-bdg'),b=document.querySelector('#med .pbd.on');return{big:a&&a.className.indexOf('on')>=0?a.textContent:'',med:b?b.textContent+'|'+b.className:''}})()`);
    await P.shot('07-blad-planu-wykrzyknik');
    check('błąd planu: „!” nad sową i na medalionie (czerwony)', bang.big === '!' && /^!\|.*err/.test(bang.med), JSON.stringify(bang));
    await sleep(1600);
    if (shotsDir) await P.shot('05-medalion-zblizenie-x2', { x: 230, y: 560, width: 260, height: 160 }, 2);

    // (spawned) the wave, then a short stroll out and back (rows 1 and 2, the canvas slides with transform and comes back to none)
    ta = await P.ev('performance.now()');
    await P.ev('window.__petEvent("spawned")');
    let moved = '';
    for (let i = 0; i < 12; i++) { await sleep(150); const t = await P.ev(`document.getElementById('pet-c').style.transform`); if (t && !moved) { moved = t; await P.shot('10-uruchomiony-agent-przechadzka'); } }
    await sleep(1500);
    dd = await drawsSince(P, ta);
    const sr = dd.filter((x) => x.id === 'pet-c').map((x) => x.row);
    check('spawned: duża macha (3), potem chód (1 i 2) z przesunięciem', sr.includes(3) && sr.includes(1) && sr.includes(2) && /translateX/.test(moved), JSON.stringify({ rows: [...new Set(sr)], moved }));
    check('spawned: po przechadzce sowa wraca na miejsce', (await P.ev(`document.getElementById('pet-c').style.transform`)) === '');
    check('spawned: medalion patrzy w stronę zakładki Agents (wiersz 10, kierunek 12 = kol. 4)', dd.some((x) => x.id === 'med-pet' && x.row === 10 && x.col === 4), JSON.stringify(dd.filter((x) => x.id === 'med-pet').map((x) => x.row + ',' + x.col)));
    await sleep(500);

    // (e) reduced motion switched on while the page runs: frame 0 only on both (the page listens for the change and redraws at once)
    await P.ev(`window.__rmAt=0;matchMedia('(prefers-reduced-motion: reduce)').addEventListener('change',function(e){if(e.matches)window.__rmAt=performance.now()})`);
    await P.s('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] });
    await sleep(300);
    await P.ev('window.__petEvent("done-verified")');
    await sleep(3000);
    const rmAt = await P.ev('window.__rmAt');
    // the page's own listener runs first in the same dispatch, so its redraw lands within a few ms before __rmAt; 30 ms of slack also caught an
    // ordinary animation frame drawn just before the change (a race seen 14.11: "p6,4" then "p6,0"), so the window is 5 ms
    dd = await drawsSince(P, rmAt - 5);
    const redraw = ['pet-c', 'med-pet'].every((id) => dd.some((x) => x.id === id));
    check('(e) reduced motion: strona słucha zmiany i od razu przerysowuje obie powierzchnie', rmAt > 0 && redraw, JSON.stringify({ rmAt, n: dd.length }));
    check('(e) reduced motion: obie powierzchnie tylko kolumna 0', dd.length > 0 && dd.every((x) => x.col === 0), JSON.stringify(dd.map((x) => x.id[0] + x.row + ',' + x.col)));
    check('(e) reduced motion: bez iskier i bez przesunięć', (await P.ev(`document.querySelectorAll('#pet-fx i').length`)) === 0 && (await P.ev(`document.getElementById('pet-c').style.transform`)) === '');
    await P.s('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'no-preference' }] });
    await sleep(1500);
    ta = await P.ev('performance.now()'); await sleep(1500);
    dd = await drawsSince(P, ta);
    check('(e) po wyłączeniu redukcji klatki wracają', dd.some((x) => x.col > 0), String(dd.length));
    await P.close();
  }

  // ---- (f) Glauka at the card (#perch: a better place for Glauka at the card instead of the wide voice bar) ----
  // the question card of the demo (B asks at ~10.5 s), the sample take (&voice=script): she stands in the card's foot, a hold raises her head
  // with the glow and the wave, the release = the work row, the transcript = a quote and one nod (row 8); then the start card (New agent)
  {
    const VR = `(function(){var b=document.querySelector('#ask .dc .amic.avb, #spw-f .amic.avb');if(!b)return null;var p=document.getElementById('perch'),r=p.getBoundingClientRect(),cs=getComputedStyle(b),g=p.querySelector('.gl');
      return{owl:b.classList.contains('ow'),inRow:p.parentNode===b,shown:getComputedStyle(p).display!=='none',w:Math.round(r.width),h:Math.round(r.height),bg:cs.backgroundColor,bw:cs.borderTopWidth,
      rec:b.classList.contains('rec'),busy:b.classList.contains('busy'),glow:+getComputedStyle(g).opacity,bars:Array.prototype.map.call(b.querySelectorAll('.wv b'),function(x){return x.style.transform}).join('|'),
      lb:(b.querySelector('.lb')||{}).textContent||'',said:(document.querySelector('#ask .dc .avt')||{}).textContent||'',medRec:document.getElementById('med').classList.contains('rec'),
      field:!!document.querySelector('#ask .dc input,#ask .dc textarea,#spw input,#spw textarea')}})()`;
    const holdOn = async (P, sel, ms) => { const c = await P.centre(sel); await P.s('Input.dispatchMouseEvent', { type: 'mouseMoved', x: c.x, y: c.y, button: 'none' }); await P.s('Input.dispatchMouseEvent', { type: 'mousePressed', x: c.x, y: c.y, button: 'left', buttons: 1, clickCount: 1 }); await sleep(ms); return c; };
    const holdOff = (P, c) => P.s('Input.dispatchMouseEvent', { type: 'mouseReleased', x: c.x, y: c.y, button: 'left', clickCount: 1 });
    let P = await openPage(BASE + '/?demo=1&surface=module&view=list&companion=pet&pet=glauka&voice=script&clockAt=10:42&real=1');
    let on = false; for (let i = 0; i < 70 && !on; i++) { await sleep(250); on = await P.ev(`document.getElementById('ask').classList.contains('on')&&!!document.querySelector('#ask .dc .amic.avb.ow')`); }
    await sleep(700);
    let v = await P.ev(VR);
    check('(f) karta pytania: Glauka stoi w stopce karty (#perch w rzędzie głosu, 96×104), rząd bez tła i obwódki, bez pola', on && v && v.owl && v.inRow && v.shown && v.w === 96 && v.h === 104 && v.bg === 'rgba(0, 0, 0, 0)' && v.bw === '0px' && !v.field, JSON.stringify(v));
    check('(f) karta pytania: linia przy Glauce „Przytrzymaj mnie i odpowiedz”', v && v.lb === 'Przytrzymaj mnie i odpowiedz', JSON.stringify(v && v.lb));
    let ta = await P.ev('performance.now()'); await sleep(1500);
    let dd = (await drawsSince(P, ta)).filter((x) => x.id === 'perch');
    check('(f) w spoczynku: przód (wiersz 0) albo krótkie życie (mrugnięcie 0, spojrzenie 9/10), nigdy chód ani skok', dd.every((x) => [0, 9, 10].includes(x.row)), JSON.stringify(dd.map((x) => x.row + ',' + x.col)));
    await P.shot('11-karta-pytania-glauka');
    ta = await P.ev('performance.now()');
    const c = await holdOn(P, '#ask .dc .amic.avb', 900);
    v = await P.ev(VR);
    dd = (await drawsSince(P, ta)).filter((x) => x.id === 'perch');
    await P.shot('12-glauka-slucha');
    check('(f) przytrzymanie: nagrywa (rec), głowa uniesiona (9,0), poświata (opacity > 0,3), fala się rusza', v.rec && dd.some((x) => x.row === 9 && x.col === 0) && v.glow > 0.3 && /scaleY/.test(v.bars) && new Set(v.bars.split('|')).size > 2,
      JSON.stringify({ rec: v.rec, glow: v.glow, bars: v.bars.slice(0, 80), cells: dd.map((x) => x.row + ',' + x.col) }));
    check('(f) przytrzymanie: linia pokazuje podpis nagrania („Listening… 0:00”)', /^Listening… \d:\d\d$/.test(v.lb), v.lb);
    ta = await P.ev('performance.now()');
    await holdOff(P, c); await sleep(450);
    v = await P.ev(VR);
    dd = (await drawsSince(P, ta)).filter((x) => x.id === 'perch');
    check('(f) puszczenie: rozpoznaje (busy, wiersz pracy 7), poświata gaśnie', v.busy && dd.some((x) => x.row === 7) && v.glow < 0.05, JSON.stringify({ busy: v.busy, glow: v.glow, cells: dd.map((x) => x.row + ',' + x.col) }));
    ta = await P.ev('performance.now()');
    let said = false; for (let i = 0; i < 20 && !said; i++) { await sleep(150); said = !!(await P.ev(`(document.querySelector('#ask .dc .avt')||{}).textContent||''`)); }
    await sleep(1100);
    v = await P.ev(VR);
    dd = (await drawsSince(P, ta)).filter((x) => x.id === 'perch');
    await P.shot('13-glauka-cytat');
    check('(f) transkrypcja: cytat nad Glauką, jedno skinienie (wiersz 8), linia „Przytrzymaj mnie, by powtórzyć”, Glauka zostaje w karcie', said && v.said.length > 5 && dd.some((x) => x.row === 8) && v.lb === 'Przytrzymaj mnie, by powtórzyć' && v.owl && v.inRow && !v.field,
      JSON.stringify({ said: v.said, lb: v.lb, cells: dd.map((x) => x.row + ',' + x.col) }));
    await P.close();

    // the supervisor companion (no pet chosen): the card still has Glauka (from ~/.codex/pets), the medallion keeps its arcs
    P = await openPage(BASE + '/?demo=1&surface=module&view=list&companion=supervisor&voice=script&clockAt=10:42&real=1');
    on = false; for (let i = 0; i < 70 && !on; i++) { await sleep(250); on = await P.ev(`document.getElementById('ask').classList.contains('on')`); }
    await sleep(900);
    v = await P.ev(VR);
    check('(f) bez wybranego peta (nadzorca): w karcie i tak Glauka z ~/.codex/pets', on && v && v.owl && v.inRow && v.lb === 'Przytrzymaj mnie i odpowiedz', JSON.stringify(v));
    await P.close();

    // the start card: Glauka beside the first message; her hold records it (the medallion does not listen twice)
    P = await openPage(BASE + '/?demo=1&surface=module&scene=spawn&companion=pet&pet=glauka&voice=script&clockAt=10:42&real=1');
    on = false; for (let i = 0; i < 40 && !on; i++) { await sleep(250); on = await P.ev(`document.getElementById('spw').classList.contains('on')&&!!document.querySelector('#spw-f .amic.avb.ow')`); }
    await sleep(500);
    v = await P.ev(VR);
    check('(f) karta New agent: Glauka przy pierwszej wiadomości, „Hold me and say the first message”, bez pola', on && v.owl && v.inRow && v.lb === 'Hold me and say the first message' && !v.field, JSON.stringify(v));
    await P.shot('14-nowy-agent-glauka');
    const c2 = await holdOn(P, '#spw-f .amic.avb', 900);
    v = await P.ev(VR);
    await P.shot('15-nowy-agent-slucha');
    check('(f) karta New agent: przytrzymanie Glauki nagrywa do karty, medalion nie słucha drugi raz', v.rec && /^Listening/.test(v.lb) && !v.medRec, JSON.stringify({ rec: v.rec, lb: v.lb, medRec: v.medRec }));
    await holdOff(P, c2);
    const said2 = await (async () => { for (let i = 0; i < 25; i++) { await sleep(150); const t = await P.ev(`document.getElementById('spw-f').classList.contains('said')?document.getElementById('spw-f').textContent:''`); if (t) return t; } return ''; })();
    await sleep(300);
    await P.shot('16-nowy-agent-cytat');
    check('(f) karta New agent: tekst z nagrania jako cytat obok Glauki', said2.length > 5 && (await P.ev(VR)).owl, JSON.stringify(said2));
    // reduced motion: her frames settle on column 0, no entry animation
    await P.s('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] });
    await sleep(300);
    ta = await P.ev('performance.now()'); await sleep(2200);
    dd = (await drawsSince(P, ta)).filter((x) => x.id === 'perch');
    check('(f) reduced motion: Glauka przy karcie tylko kolumna 0, bez animacji wejścia', dd.every((x) => x.col === 0) && !(await P.ev(`document.getElementById('perch').classList.contains('in')`)), JSON.stringify(dd.map((x) => x.row + ',' + x.col)));
    await P.s('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'no-preference' }] });
    await P.close();
  }

  // ---- the plain demo (for the owner's eyes): A finishes at 6 s on the Master tab — the jump, the sparks, the check ----
  if (shotsDir) {
    const P = await openPage(BASE + '/?demo=1&companion=pet&pet=glauka');
    await sleep(800);
    await P.tap('#med');
    for (let i = 0; i < 90; i++) { await sleep(150); if (await P.ev(`document.querySelectorAll('#pet-fx i').length`)) { await sleep(120); await P.shot('09-demo-agent-skonczyl'); break; } }
    await P.close();
  }
} catch (e) {
  check('przebieg bez wyjątku', false, e.stack || e.message);
} finally {
  await stopAll();
}
const fail = results.filter((r) => !r.ok).length;
console.log(`\nT-NOC-GLAUKA: ${results.length - fail}/${results.length} ${fail ? 'FAIL' : 'PASS'}`);
process.exit(fail ? 1 : 0);
