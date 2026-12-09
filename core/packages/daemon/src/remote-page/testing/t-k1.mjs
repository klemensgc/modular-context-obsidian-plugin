// TELEFON-K1 pakiet 1B: nowy wygląd strony telefonu w headless Chrome na atrapie furtki (mock-gate.mjs, sceny z makiet).
// Każdy ekran z listy planu (§3.2, zrzuty 1B) w trzech rozmiarach: 390×844, 320×568, 430×932. Przy każdym zrzucie:
// brak przewijania w poziomie, brak naruszeń CSP, każdy widoczny element klikalny ≥ 44×44 px. Do tego zachowanie:
// zgoda zwykłym przyciskiem (stuknięcie w pierwszych 600 ms nic nie wysyła, potem dokładnie jedna koperta), karta
// zwija się do linii po odpowiedzi, szuflada i historia, arkusz plusa z „Soon”, adresat i tryb odpowiedzi, „Queued · Cancel”.
// Chrome: własny profil w /private/tmp (--user-data-dir), CDP przez rurę (--remote-debugging-pipe), bez portu debugowania.
// Atrapa: 127.0.0.1, pula 47980–47994. Nie dotyka żywej usługi (47823) ani portu 47824.
//
//   node src/remote-page/testing/t-k1.mjs [--shots <katalog>] [--no-shots] [--only 390|320|430]
//   --pet-sheet <plik>  arkusz Glauki atrapy do zrzutów poglądowych (domyślnie sztuczny arkusz testowy)
// Kody wyjścia: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome).
import { spawn } from 'node:child_process';
import { accessSync, constants, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createMockGate, TEST_PASSWORD, testPetSheet } from './mock-gate.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, '../../../../../..');
const NOT_RUN = 77;
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const SHOTS = argv.includes('--no-shots') ? null : resolve(opt('--shots') ?? '/private/tmp/mo-telefon-k1-zrzuty');
const ONLY = opt('--only');
const VERBOSE = process.env.T_VERBOSE === '1';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const SIZES = [[390, 844, ''], [320, 568, '-320'], [430, 932, '-430']].filter(([w]) => !ONLY || String(w) === ONLY);

function findChrome() {
  const exe = (p) => { try { accessSync(p, constants.X_OK); return statSync(p).isFile(); } catch { return false; } };
  if (process.env.CHROME_PATH) return exe(process.env.CHROME_PATH) ? process.env.CHROME_PATH : null;
  const names = ['google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser'];
  const fromPath = (process.env.PATH ?? '').split(delimiter).filter(Boolean).flatMap((d) => names.map((n) => join(d, n)));
  return ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
    '/Applications/Chromium.app/Contents/MacOS/Chromium', ...fromPath].find(exe) ?? null;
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

const report = { pass: 0, fail: 0, failures: [] };
function check(cond, label, detail) {
  if (cond) { report.pass++; if (VERBOSE) console.log(`  ok   ${label}`); }
  else { report.fail++; report.failures.push(label); console.log(`  FAIL ${label}${detail !== undefined ? ` — ${typeof detail === 'string' ? detail : JSON.stringify(detail)}` : ''}`); }
  return !!cond;
}

/** Elementy klikalne mniejsze niż 44×44 px (widoczne, nie zasłonięte nakładką). */
const SMALL_TARGETS = `(function(){
  var out = [];
  [].forEach.call(document.querySelectorAll("button, a[href], input, textarea, [role=switch]"), function (e) {
    if (e.id === "scrim" || e.closest("[hidden]")) return;
    var r = e.getBoundingClientRect();
    if (!r.width || !r.height || r.bottom <= 0 || r.top >= innerHeight) return;
    if (r.width < 43.5 || r.height < 43.5) out.push((e.id || e.className || e.tagName) + " " + Math.round(r.width) + "x" + Math.round(r.height));
  });
  return out;
})()`;
const NO_HSCROLL = '(function(){var d=document.documentElement; if (d.scrollWidth > d.clientWidth || document.body.scrollWidth > d.clientWidth) return false;'
  + ' return [].every.call(document.querySelectorAll(".scroll,.dsc"), function(e){ return e.scrollWidth <= e.clientWidth + 1; }); })()';

async function main() {
  const chrome = findChrome();
  if (!chrome) { console.log('T-K1 NOT_RUN: brak Chrome'); return NOT_RUN; }
  const PET = opt('--pet-sheet') ? readFileSync(resolve(opt('--pet-sheet'))) : testPetSheet();
  const mock = createMockGate({ petSheet: PET });
  await mock.start();
  const origin = mock.origin;
  const temp = mkdtempSync(join('/private/tmp', 'mo-telefon-k1-'));
  if (SHOTS) mkdirSync(SHOTS, { recursive: true });
  const child = spawn(chrome, ['--headless=new', `--user-data-dir=${join(temp, 'profile')}`, '--remote-debugging-pipe',
    '--no-first-run', '--no-default-browser-check', '--use-mock-keychain', '--password-store=basic', '--disable-background-networking',
    '--disable-component-update', '--disable-sync', '--disable-extensions', '--disable-default-apps', '--mute-audio', '--metrics-recording-only',
    '--no-service-autorun', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  child.stderr.on('data', () => {});
  child.on('error', () => {});
  for (const fd of [3, 4]) child.stdio[fd]?.on('error', () => {});
  const exited = new Promise((r) => child.on('close', r));
  const shots = [];
  try {
    const cdp = new Cdp(child);
    try { await cdp.send('Browser.getVersion'); } catch (e) { console.log(`T-K1 NOT_RUN: Chrome nie odpowiada (${e.message})`); return NOT_RUN; }
    const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
    const s = (m, p) => cdp.send(m, p, sessionId);
    const consoleErrors = [];
    cdp.on((msg) => {
      if (msg.sessionId !== sessionId) return;
      if (msg.method === 'Runtime.exceptionThrown') consoleErrors.push('exception: ' + (msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text));
      if (msg.method === 'Runtime.consoleAPICalled' && msg.params.type === 'error') consoleErrors.push('console: ' + msg.params.args.map((a) => a.value ?? a.description).join(' '));
    });
    await s('Runtime.enable'); await s('Page.enable');
    await s('Page.addScriptToEvaluateOnNewDocument', { source: PROBE });
    await s('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
    const metrics = (width, height) => s('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: true, screenWidth: width, screenHeight: height });
    const ev = async (expr) => {
      const r = await s('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
      if (r.exceptionDetails) throw new Error(`evaluate: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text} :: ${expr.slice(0, 120)}`);
      return r.result.value;
    };
    const waitFor = async (expr, ms = 8000, label) => {
      const end = Date.now() + ms;
      while (Date.now() < end) { try { if (await ev(expr)) return true; } catch {} await sleep(80); }
      if (label) check(false, label, `czekano ${ms} ms na: ${expr}`);
      return false;
    };
    const text = (sel) => ev(`(document.querySelector(${JSON.stringify(sel)})||{}).textContent||""`);
    const tap = async (sel) => {
      const c = await ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); if(!e) return null; e.scrollIntoView({block:"nearest"});
        var r=e.getBoundingClientRect(); return {x:Math.round(r.left+r.width/2), y:Math.round(r.top+r.height/2)};})()`);
      if (!c) throw new Error(`brak elementu ${sel}`);
      await s('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: c.x, y: c.y }] });
      await sleep(50);
      await s('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
      await sleep(150);
    };
    const type = async (sel, value) => {
      await ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); e.focus(); e.value=""; e.dispatchEvent(new Event("input"));})()`);
      await s('Input.insertText', { text: value });
      await sleep(80);
    };
    const toBottom = () => ev('(function(){var s=document.querySelector(".scroll"); if(s) s.scrollTop=s.scrollHeight; return true})()');
    const mockLog = async () => (await fetch(`${origin}/__test/log`)).json();
    const clearKey = (suffix) => ev(`new Promise(function(res){ var r=indexedDB.open("mo-remote",1); r.onsuccess=function(){ var d=r.result, t=d.transaction("kv","readwrite"), st=t.objectStore("kv");
      st.getAllKeys().onsuccess=function(e){ e.target.result.forEach(function(k){ if (String(k).slice(-${suffix.length})===${JSON.stringify(suffix)}) st.delete(k); }); };
      t.oncomplete=function(){res(true)}; t.onerror=function(){res(false)}; }; r.onerror=function(){res(false)}; })`);
    let loads = 0;
    const reload = async (hash = '#/') => {
      // Zapytanie zmienia się przy każdym wywołaniu: pełne załadowanie strony (sama zmiana # zostawiłaby pamięć strony).
      await s('Page.navigate', { url: `${origin}/r/?n=${++loads}${hash}` });
      await waitFor('!!document.querySelector("#password") || !!document.querySelector(".tb") || !!document.querySelector(".nav")', 10000);
      await sleep(250);
    };
    let tag = '';
    const shot = async (name) => {
      const full = name + tag;
      check(await ev(NO_HSCROLL), `brak przewijania w poziomie: ${full}`);
      const small = await ev(SMALL_TARGETS);
      check(small.length === 0, `cele dotyku ≥ 44 px: ${full}`, small);
      const csp = await ev('(window.__csp||[]).slice()');
      check(csp.length === 0, `brak naruszeń CSP: ${full}`, csp);
      if (!SHOTS) return;
      await sleep(200);
      const { data } = await s('Page.captureScreenshot', { format: 'png' });
      const file = join(SHOTS, `1B-${full}.png`);
      writeFileSync(file, Buffer.from(data, 'base64'));
      shots.push(file);
    };
    const scene = async (name, extra = []) => {
      mock.step('fast-prompt'); mock.step('history-full'); mock.step(`scene-${name}`);
      for (const x of extra) mock.step(x);
      await clearKey(':to');
      await reload('#/');
      await waitFor('!!document.querySelector("#sentence") && document.querySelector("#sentence").textContent.indexOf("Loading")<0', 8000, `scena ${name}: zdanie`);
    };

    // ── G8: atrapa podaje te same kształty co k1-examples.json (klucze odpowiedzi i elementów) ──
    {
      const ex = JSON.parse(readFileSync(join(REPO, 'core/packages/daemon/src/remote/testing/k1-examples.json'), 'utf8'));
      const keys = (o) => Object.keys(o).sort().join();
      mock.step('scene-quiet'); // c:deck istnieje dopiero w scenie (initialAgents go nie ma → 404 'unknown')
      const tg = mock.shape('transcript.get', { id: 'c:deck' });
      const need = Object.keys(ex['transcript.get'].response);
      check(need.every((k) => k in tg), 'atrapa: transcript.get ma pola przykładu', need.filter((k) => !(k in tg)));
      for (const it of ex['transcript.get'].response.items) {
        const m = tg.items.find((x) => x.t === it.t);
        if (m) check(Object.keys(m).every((k) => k in it || k === 'cut' || k === 'images'), `atrapa: element ${it.t} w kształcie przykładu`, keys(m));
      }
      const tt = mock.shape('transcript.tool', { id: 'c:deck', ref: '1:toolu_x' });
      check(keys(tt) === keys(ex['transcript.tool'].response) && keys(tt.output) === keys(ex['transcript.tool'].response.output), 'atrapa: transcript.tool w kształcie przykładu');
      check(keys(mock.shape('transcript.item', { id: 'c:deck', item: 'o1' })) === keys(ex['transcript.item'].response), 'atrapa: transcript.item w kształcie przykładu');
      const hg = mock.shape('history.get', { limit: 10 });
      check(keys(hg) === keys(ex['history.get'].response) && keys(hg.sessions[0]) === keys(ex['history.get'].response.sessions[0]), 'atrapa: history.get w kształcie przykładu');
    }

    // ── Logowanie (w każdym rozmiarze: zrzut ekranu logowania z błędem) ──
    let first = true;
    for (const [w, h, suffix] of SIZES) {
      tag = suffix;
      await metrics(w, h);
      if (!first) { await clearKey(':token'); }
      await reload('#/');
      check(await waitFor('!!document.querySelector("#password")', 10000), `logowanie: pole hasła${tag}`);
      // Glauka: przed zalogowaniem sowy nie ma (ani uproszczonej, ani z arkusza); furtka nie podała arkusza.
      check((await ev('document.querySelectorAll(".owl, .mark, .glauka, #login-icon").length')) === 0, `logowanie: bez sowy przed zalogowaniem${tag}`);
      if (first) check(((await mockLog()).counts.petSheet ?? 0) === 0, 'logowanie: arkusz Glauki nie pobrany przed zalogowaniem');
      await type('#password', 'not the password');
      await tap('#signin');
      await waitFor('document.querySelector("#login-err").textContent.length>0', 6000);
      check((await text('#login-err')) === 'Wrong password.', `złe hasło → „Wrong password.”${tag}`, await text('#login-err'));
      await shot('25-login');
      await type('#password', TEST_PASSWORD);
      await tap('#signin');
      check(await waitFor('!!document.querySelector("#sentence")', 10000), `dobre hasło → ekran startowy${tag}`);
      first = false;

      // ── 1. Ekran po otwarciu ──
      await scene('quiet');
      check((await text('#sentence')) === 'All quiet. Two are working.', 'start: „All quiet. Two are working.”', await text('#sentence'));
      check((await ev('document.querySelectorAll("#ov .r[data-id]").length')) === 3, 'start: przegląd z pasa widgetu (3 wiersze)');
      check((await text('#hist-toggle time')) === '14', 'start: „History 14”');
      check((await text('#choose')) === 'Choose an agent', 'pigułka bez adresata: „Choose an agent”');
      // Glauka: ta sama sowa co w aplikacji — wycinek arkusza z furtki (wiersz 0), bez uproszczonego rysunku.
      check(await waitFor('!!document.querySelector("#hero .glauka")', 6000), `start: Glauka z arkusza w nagłówku${tag}`);
      check(/\/r\/pet\/glauka\?t=/.test(await ev('getComputedStyle(document.querySelector("#hero .glauka")).backgroundImage')), `start: tło Glauki = arkusz z furtki${tag}`);
      check((await ev('document.querySelectorAll(".owl, .mark").length')) === 0, `start: brak uproszczonej sowy w DOM${tag}`);
      check((await ev('(function(){var c=getComputedStyle(document.querySelector("#hero .glauka")); return c.backgroundSize+"|"+c.backgroundPositionY;})()')).replace('0px', '0%') === '800% auto|0%', `start: komórka 1/8 szerokości, wiersz 0${tag}`,
        await ev('(function(){var c=getComputedStyle(document.querySelector("#hero .glauka")); return c.backgroundSize+"|"+c.backgroundPositionY;})()'));
      await shot('01-start-quiet');
      if (!tag) {
        check((await ev('getComputedStyle(document.querySelector("#hero .glauka")).animationName')) === 'glauka-calm', 'start: spoczynek z mrugnięciem (animacja wiersza 0)');
        await s('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'reduce' }] });
        check((await ev('getComputedStyle(document.querySelector("#hero .glauka")).animationName')) === 'none', 'start: prefers-reduced-motion = bez ruchu');
        await s('Emulation.setEmulatedMedia', { features: [] });
        const before = (await mockLog()).counts['pet.get'] ?? 0;
        await sleep(1500);
        check(((await mockLog()).counts['pet.get'] ?? 0) === before, 'start: arkusz pytany raz, nie przy każdym odpytaniu stanu');
        // Brak arkusza (albo błąd): w miejscu sowy nie ma nic, uproszczony rysunek nie wraca.
        mock.setPetSheet(null);
        await scene('quiet');
        await sleep(400);
        check((await ev('document.querySelectorAll(".glauka, .owl, .mark").length')) === 0, 'start bez arkusza: brak sowy (żadnej)');
        check((await text('#sentence')) === 'All quiet. Two are working.', 'start bez arkusza: zdanie na miejscu');
        await shot('01b-start-no-sheet');
        mock.setPetSheet(PET);
        await scene('quiet');
        await waitFor('!!document.querySelector("#hero .glauka")', 6000, 'start: Glauka wraca z arkuszem');
      }
      if (!tag) {
        await scene('quiet', ['strip-null']);
        check((await ev('document.querySelectorAll("#ov .r[data-id]").length')) >= 3, 'bez pasa (strip null): przegląd w porządku kolejki, ≥ 3 wiersze',
          await ev('document.querySelectorAll("#ov .r[data-id]").length'));
      }
      await scene('two');
      check((await text('#sentence')) === 'Two are waiting for you.', 'start: „Two are waiting for you.”', await text('#sentence'));
      check((await text('#sentence-sub')) === '1 working', 'start: linia „1 working”', await text('#sentence-sub'));
      await waitFor('document.querySelectorAll(".card .opt").length===3', 6000, 'karta pytania z opcjami');
      await shot('02-start-two-waiting');
      if (!tag) {
        await metrics(320, 568); await sleep(300);
        const vis = await ev('(function(){var c=document.querySelector(".card"); if(!c) return 0; var b=c.getBoundingClientRect(), p=document.querySelector("#composer"); var lim=p?p.getBoundingClientRect().top:innerHeight; return Math.round(Math.max(0, Math.min(b.bottom, lim)-Math.max(b.top,0)));})()');
        check(vis >= 180, `niski ekran 320×568: widoczne ≥ 180 px karty pytania (${vis} px)`);
        await shot('02b-start-320x568');
        await metrics(390, 844); await sleep(250);
      }
      await scene('five');
      check((await text('#sentence')) === 'Docs is waiting for you.', 'start: „Docs is waiting for you.”', await text('#sentence'));
      check((await ev('document.querySelectorAll("#ov .r[data-id]").length')) === 5, 'start: pięć wierszy pasa (recent i null poza przeglądem)');
      check((await text('#ov-more b')) === '+3 more', 'start: „+3 more”', await text('#ov-more b'));
      check((await text('#dots .n')) === '+3', 'kapsuła: 5 kropek i „+3”', await text('#dots .n'));
      await shot('03-start-five-agents');
      await scene('quiet');
      await tap('#hist-toggle');
      check(await waitFor('document.querySelectorAll("#ov .r.sub").length===3', 6000), 'History rozwija trzy ostatnie sesje');
      check((await text('#hist-all b')) === 'Show all 14', '„Show all 14”', await text('#hist-all b'));
      await shot('04-start-history-open');

      // ── 2. Szuflada ──
      await scene('five');
      await tap('#dots');
      check(await waitFor('!!document.querySelector("#drawer")', 3000), 'kropki → szuflada z lewej');
      check((await ev('[].map.call(document.querySelectorAll("#drawer .gh"),function(e){return e.getAttribute("data-sec")}).join()')) === 'needs,working,done', 'szuflada: Needs you → Working → Done');
      check((await text('#idle-more')) === '+4 idle · 1 background', 'szuflada: „+4 idle · 1 background”', await text('#idle-more'));
      check((await ev('document.querySelector("#dots").getAttribute("aria-expanded")')) === 'true', 'kropki: aria-expanded=true');
      await shot('07-drawer-live');
      // Pracujący agent zmienia linię co ~0,5 s; każde przerysowanie odtwarzało wtedy wjazd szuflady z lewej.
      await ev('(function(){var d=document.querySelector("#drawer"); window.__anims=0; document.addEventListener("animationstart",function(e){ if (e.target && (e.target.id==="drawer"||e.target.id==="scrim")) window.__anims++; }); return !!d;})()');
      await sleep(400);
      for (let i = 0; i < 3; i++) { mock.step('working-tick'); await sleep(250); }
      check(!!(await ev('!!document.querySelector("#drawer")')), 'szuflada: zostaje otwarta przy zmianach stanu');
      check((await ev('window.__anims')) === 0, 'szuflada: przerysowanie przy zmianie linii agenta nie odtwarza wjazdu z lewej', await ev('window.__anims'));
      await tap('#dhist');
      check(await waitFor('document.querySelectorAll("#hist .dr.old").length===10', 6000), 'historia: pierwsze 10 sesji');
      check((await ev('[].map.call(document.querySelectorAll("#hist .dday"),function(e){return e.textContent}).slice(0,2).join()')) === 'Today,Yesterday', 'historia: dni „Today”, „Yesterday”',
        await ev('[].map.call(document.querySelectorAll("#hist .dday"),function(e){return e.textContent}).join()'));
      check((await ev('[].map.call(document.querySelectorAll("#drawer .gh"),function(e){return e.getAttribute("data-sec")}).join()')) === 'needs',
        'historia rozwinięta: żywa lista zwinięta do Needs you');
      check((await text('#idle-more')) === '+3 live · +4 idle · 1 background', 'historia rozwinięta: „+3 live · +4 idle · 1 background”', await text('#idle-more'));
      await sleep(400);
      check((await ev('(function(){var e=document.querySelector("#idle-more"); var r=document.createRange(); r.selectNodeContents(e); var t={}; [].forEach.call(r.getClientRects(),function(x){ if (x.width>1) t[Math.round(x.top)]=1; }); return Object.keys(t).length;})()')) === 1, 'szuflada: linia zbiorcza w jednej linii (390 px)', await ev('JSON.stringify({w:document.querySelector("#idle-more").clientWidth, d:document.querySelector("#drawer").clientWidth, iw:innerWidth, ff:getComputedStyle(document.querySelector("#idle-more")).fontFamily, fs:getComputedStyle(document.querySelector("#idle-more")).fontSize, pad:getComputedStyle(document.querySelector("#idle-more")).padding, n:document.querySelectorAll("#idle-more").length})'));
      if (!tag) { await metrics(320, 568); await sleep(250);
        check((await ev('(function(){var e=document.querySelector("#idle-more"); var r=document.createRange(); r.selectNodeContents(e); var t={}; [].forEach.call(r.getClientRects(),function(x){ if (x.width>1) t[Math.round(x.top)]=1; }); return Object.keys(t).length;})()')) === 1, 'szuflada: linia zbiorcza w jednej linii (320 px)', await ev('JSON.stringify({w:document.querySelector("#idle-more").clientWidth, d:document.querySelector("#drawer").clientWidth, iw:innerWidth, ff:getComputedStyle(document.querySelector("#idle-more")).fontFamily, fs:getComputedStyle(document.querySelector("#idle-more")).fontSize, pad:getComputedStyle(document.querySelector("#idle-more")).padding, n:document.querySelectorAll("#idle-more").length})'));
        await metrics(390, 844); await sleep(250); }
      if (!tag) check(await ev('(function(){var r=document.querySelectorAll("#hist .dr.old"),n=0; [].forEach.call(r,function(e){ if (e.getBoundingClientRect().bottom<=innerHeight) n++; }); return n>=5;})()'),
        'historia rozwinięta (390×844): ≥ 5 wierszy historii bez przewijania');
      await shot('08-drawer-history');
      await tap('#hist-more');
      check(await waitFor('document.querySelectorAll("#hist .dr.old").length===14 && !document.querySelector("#hist-more")', 6000), 'historia: „Show 4 more” dociąga resztę');
      await tap('#hist .dr.old');
      check(await waitFor('!!document.querySelector("#ended")', 4000), 'sesja z historii: ekran tylko do czytania');
      check((await text('#pill-ended')) === 'Ended. Resume it on your Mac.', 'sesja z historii: „Ended. Resume it on your Mac.”');
      check(await waitFor('document.querySelectorAll("#tlist [data-i]").length>0', 6000), 'sesja z historii: transkrypt tylko do odczytu');
      check(await ev('!document.querySelector("#message")'), 'sesja z historii: bez pola wiadomości');
      await shot('30-session-ended');
      mock.step('history-empty');
      await reload('#/');
      await tap('#dots'); await tap('#dhist');
      check(await waitFor('document.querySelector("#hist") && document.querySelector("#hist").textContent.indexOf("No earlier sessions yet")===0', 4000), 'pusta historia: jedno zdanie');
      await shot('09-drawer-history-empty');
      mock.step('history-full');

      // ── 3. Karty w wątku ──
      await scene('two');
      await waitFor('document.querySelectorAll(".card .opt").length===3', 6000);
      await toBottom();
      await shot('11-card-question');
      await scene('permission');
      await waitFor('!!document.querySelector(".card [data-allow]")', 6000, 'karta zgody');
      await toBottom(); await sleep(700);
      check(await ev('!document.querySelector("[data-allow]").disabled'), 'zgoda: Allow czynny po 600 ms');
      await shot('12-card-permission');
      await scene('two');
      await waitFor('document.querySelectorAll(".card .opt").length===3', 6000);
      await tap('.card[data-card="c:docs"] .opt[data-opt="0"]');
      check(await waitFor('!!document.querySelector(".did[data-done=\\"c:docs\\"]")', 6000), 'po odpowiedzi karta zwija się do linii');
      check((await text('.did[data-done="c:docs"] span')) === 'you picked main', 'linia: „you picked main”', await text('.did[data-done="c:docs"] span'));
      await waitFor('!!document.querySelector(".card [data-allow]")', 6000);
      await toBottom(); await sleep(700);
      await shot('13-card-collapsed');
      await scene('masked');
      await waitFor('!!document.querySelector(".card [data-allow]")', 6000);
      await toBottom(); await sleep(700);
      check(await ev('document.querySelector("[data-allow]").disabled && !document.querySelector("[data-deny]").disabled'), 'zasłonięty sekret: Allow wyłączony, Deny czynny');
      check((await ev('document.querySelector(".card").textContent')).includes('Part of this command is hidden.'), 'zasłonięty sekret: zdanie pod kartą');
      await shot('14-card-masked');
      await scene('two');
      await waitFor('!!document.querySelector("[data-own=\\"c:docs\\"]")', 6000);
      await tap('[data-own="c:docs"]');
      check(await waitFor('document.querySelector("#to b") && document.querySelector("#to b").textContent==="Docs" && document.querySelector("#message").placeholder==="Your answer"', 4000),
        '„Type your own answer” → adresat Docs, pole „Your answer”');
      await type('#message', 'Open it against main, but as a draft.');
      await shot('15-card-own-answer');

      // ── 5. Pigułka i plus ──
      await scene('five');
      await shot('17-pill-no-addressee');
      await tap('#plus');
      check(await waitFor('!!document.querySelector("#sheet")', 3000), 'plus → arkusz „Talk to”');
      check((await ev('document.querySelector("#look").getAttribute("aria-disabled")')) === 'true' && (await text('#look .soon')) === 'Soon', 'arkusz: „Look at my Mac” wyszarzone z „Soon”');
      check((await ev('document.querySelector("[data-to=\\"c:scout\\"]").getAttribute("aria-disabled")')) === 'true', 'arkusz: Codex nie do wybrania');
      await shot('18-plus-sheet');
      // Arkusz wjeżdża animacją: stuknięcie liczone w trakcie wjazdu trafiało obok wiersza (test niestabilny bez zrzutów).
      await waitFor('!!document.querySelector("#sheet") && document.getAnimations().every(function(a){return a.playState!=="running"})', 2000);
      await tap('[data-to="c:deck"]');
      check(await waitFor('!document.querySelector("#sheet") && document.querySelector("#to b").textContent==="Deck"', 3000), 'wybór adresata: znaczek „Deck”');
      await type('#message', 'Then check slide 9 at phone width and tell me what you find');
      await shot('19-pill-addressee-text');

      // ── 6. Stany ──
      await scene('quiet');
      await tap('#plus'); await tap('[data-to="c:deck"]');
      await type('#message', 'Fix the labels on slide 7. Don’t commit.');
      await tap('#send');
      await type('#message', 'Then check slide 9 at phone width.');
      await tap('#send');
      check(await waitFor('document.querySelectorAll("#sent .qi[data-state=queued]").length===2', 6000), 'dwie wiadomości do pracującego → „Queued”');
      check((await ev('[].map.call(document.querySelectorAll("#sent .qi .st"),function(e){return e.textContent}).join("|")')).includes('2nd in line'), 'druga zna swoje miejsce: „2nd in line”');
      await ev('document.activeElement && document.activeElement.blur()');
      await sleep(300);
      await shot('23-queued-cancel');
      await scene('quiet', ['slow-prompt']);
      await tap('#plus'); await tap('[data-to="c:report"]');
      await type('#message', 'Add a one-page summary at the top.');
      await tap('#send');
      check(await waitFor('!!document.querySelector("#sent .qi[data-state=sending]")', 3000), 'dymek od razu, pod nim „Sending…”');
      await shot('22-sending');
      mock.step('fast-prompt');
      await sleep(6200);
      await scene('quiet');
      await tap('#plus'); await tap('[data-to="c:report"]');
      mock.stepSilent('report-asks');
      await type('#message', 'Ship it.');
      await tap('#send');
      check(await waitFor('!!document.querySelector("#sent .qi.failed")', 6000), 'niewysłana: „Not sent” z powodem');
      await ev('document.activeElement && document.activeElement.blur()');
      await sleep(300);
      await shot('24-error');
      await scene('two');
      await mock.stop();
      check(await waitFor('!!document.querySelector("#stale")', 40000), 'Mac asleep: baner pod paskiem');
      check(/^Two were waiting at \d\d:\d\d\.$/.test(await text('#sentence')), 'Mac asleep: zdanie w czasie przeszłym', await text('#sentence'));
      check((await text('#pill-wait')) === 'Waiting for your Mac…', 'Mac asleep: pole „Waiting for your Mac…”');
      await shot('21-asleep');
      await mock.start();
      check(await waitFor('!document.querySelector("#stale")', 30000), 'Mac wraca: baner znika');
      await scene('none');
      check((await text('#sentence')) === 'No agents are running.', 'brak agentów: „No agents are running.”');
      await shot('26-no-agents');

      // ── 4. Sesja agenta (bez listy transkryptu: fala 2) ──
      await scene('two');
      await reload('#/a/' + encodeURIComponent('c:docs'));
      check(await waitFor('!!document.querySelector("#question") && !!document.querySelector("#now")', 6000), 'sesja: blok „Now” i karta pytania');
      await toBottom();
      await shot('27-session-now-question');
      await scene('quiet');
      await reload('#/a/' + encodeURIComponent('c:deck'));
      check(await waitFor('!!document.querySelector("#stop-turn")', 6000), 'sesja pracującego: „Stop turn”');
      await shot('28-session-working-stop');
      // ── Transkrypt (fala 2) ──
      check(await waitFor('document.querySelectorAll("#tlist .me.tu, #tlist .ag").length===20', 6000), 'transkrypt: ostatnie 20 wiadomości',
        await ev('document.querySelectorAll("#tlist .me.tu, #tlist .ag").length'));
      check(await ev('!!document.querySelector("#tlist .tm")'), 'transkrypt: znaczniki godzin');
      check(await ev('!!document.querySelector("#earlier")'), 'transkrypt: „Earlier”');
      check(await ev('!!document.querySelector("#plus") && !!document.querySelector("#to")'), 'sesja: pigułka z plusem i znaczkiem adresata');
      check(await ev('document.body.textContent.indexOf("Transcript loads here")<0'), 'transkrypt: brak zdania zastępczego');
      await toBottom(); await sleep(200);
      await shot('31-session-transcript');
      await tap('#tlist .tlx .tl');
      check(await waitFor('!!document.querySelector("#tlist .steps")', 3000), 'narzędzia: linia rozwija kroki');
      await tap('#tlist .steps .stp[data-ref]:not([data-ref=""])');
      check(await waitFor('document.querySelector("#tlist .out") && document.querySelector("#tlist .out mark.hid") && document.querySelector("#tlist .out").textContent.indexOf("[redacted")<0', 4000), 'wynik narzędzia po stuknięciu, sekret jako znacznik „hidden”');
      check((await ev('document.querySelector("#tlist .outn.masked").textContent')).includes('1 secret hidden · the rest stays on your Mac'), 'wynik: podpis „… · 1 secret hidden · the rest stays on your Mac”');
      check((await ev('document.querySelector("#tlist .outn.masked").textContent')).includes('3 of 418 lines'), 'wynik: „3 of 418 lines”');
      await shot('32-tool-result');
      if (!tag) {
        // Scena testu „Show all”/„Earlier”: długi zmyślony transkrypt (word ×400); zrzuty 27, 28, 31 zostają na realistycznej rozmowie.
        mock.step('transcript-long');
        await reload('#/a/' + encodeURIComponent('c:deck'));
        // Etap I §5: długa odpowiedź zwinięta; „Show all” dopiero w rozwiniętej wiadomości.
        check(await waitFor('document.querySelectorAll("#tlist .me.tu, #tlist .ag").length===20 && !!document.querySelector("#tlist .fold .fmore") && !document.querySelector("[data-show-all]")', 6000), 'scena długa: 20 wiadomości, długa odpowiedź zwinięta bez „Show all”');
        await toBottom(); await sleep(200);
        await tap('#tlist .fold .fmore');
        check(await waitFor('!!document.querySelector("[data-show-all]")', 3000), '„Show more” rozwija i pokazuje „Show all”');
        await tap('[data-show-all]');
        check(await waitFor('!document.querySelector("[data-show-all]") && document.querySelector("#tlist").textContent.indexOf("The end.")>=0', 4000), '„Show all” dociąga pełną wiadomość');
        const a0 = await ev('(function(){var e=document.querySelector("#tlist [data-i]"); return e.getAttribute("data-i");})()');
        await ev('document.querySelector(".scroll").scrollTop=0');
        const y0 = await ev(`document.querySelector('#tlist [data-i="${a0}"]').getBoundingClientRect().top`);
        await tap('#earlier');
        check(await waitFor('document.querySelectorAll("#tlist .me.tu, #tlist .ag").length===40', 4000), '„Earlier” dociąga 20 starszych');
        const y1 = await ev(`document.querySelector('#tlist [data-i="${a0}"]').getBoundingClientRect().top`);
        check(Math.abs(y1 - y0) <= 2, `„Earlier”: pozycja przewinięcia nie skacze (${Math.round(y0)} → ${Math.round(y1)})`);
        check(await ev('!document.querySelector("#jump").hidden'), 'po przewinięciu w górę: przycisk skoku na koniec');
        await shot('33-earlier-jump');
        await tap('#earlier');
        check(await waitFor('!document.querySelector("#earlier") && !!document.querySelector("#tr-start")', 4000), '„Earlier” dochodzi do początku sesji');
        mock.stepSilent('deck-append');
        check(await waitFor('document.querySelector("#jump") && document.querySelector("#jump").textContent.indexOf("1 new")>=0', 7000), 'żywa sesja: nowa odpowiedź ≤ 5 s, licznik „1 new”');
        await tap('#jump');
        check(await waitFor('(function(){var s=document.querySelector(".scroll"); return s.scrollHeight-s.scrollTop-s.clientHeight<5;})()', 3000), 'skok na koniec');
        check(await ev('document.querySelector("#tlist").textContent.indexOf("New reply from the agent.")>=0'), 'żywa sesja: nowa odpowiedź na końcu');
      }
      await scene('codex');
      await reload('#/a/' + encodeURIComponent('c:scout'));
      check(await waitFor('document.querySelector("#transcript") && document.querySelector("#transcript").textContent.indexOf("Transcript isn’t available for Codex yet.")===0', 6000), 'Codex: „Transcript isn’t available for Codex yet.”');
      check((await text('#cant-reach')).includes('Codex doesn’t take prompts from outside yet.'), 'Codex: pole zastąpione zdaniem');
      await shot('29-session-codex');
    }

    // ── Prośba od osoby (Multiplayer): zdanie nad listą, „Answer on your Mac.”, czas; bez przycisków; po rozstrzygnięciu zwykły widok ──
    tag = '';
    await metrics(390, 844);
    for (const [step, sentenceText, file] of [['person-agent', 'Nora asks your agent.', '40-person-agent'], ['person-question', 'Nora asks you.', '41-person-question']]) {
      const calls = (await mockLog()).calls.length;
      await scene('quiet', [step]);
      check(await waitFor(`document.querySelector("#sentence").textContent===${JSON.stringify(sentenceText)}`, 6000), `osoba: „${sentenceText}”`, await text('#sentence'));
      check((await text('#person-sub')) === 'Answer on your Mac.', 'osoba: „Answer on your Mac.”', await text('#person-sub'));
      check((await text('#person-expires')) === 'expires in 9 min', 'osoba: „expires in 9 min”', await text('#person-expires'));
      check((await ev('document.querySelectorAll("#hero button, #hero a, #hero input").length')) === 0, 'osoba: w bloku nie ma przycisku ani pola');
      check(await ev('document.body.textContent.indexOf("Allow")<0 && document.body.textContent.indexOf("Decline")<0'), 'osoba: nigdzie „Allow” ani „Decline”');
      const kinds = (await mockLog()).calls.slice(calls).map((c) => c.kind ?? c);
      check(!kinds.some((k) => ['answer', 'permission', 'prompt', 'interrupt', 'close', 'close.done', 'hide', 'queue.cancel'].includes(k)), 'osoba: strona tylko czyta (zero kopert decyzji)', kinds);
      await shot(file);
    }
    mock.step('people-clear');
    check(await waitFor('document.querySelector("#sentence").textContent==="All quiet. Two are working." && !document.querySelector("#person-sub")', 8000), 'osoba: nic nie czeka → zwykły widok', await text('#sentence'));
    await shot('42-person-gone');

    // ── Zgoda zwykłym przyciskiem: ochrona 600 ms i jedna koperta (rozmiar 390) ──
    tag = '';
    await metrics(390, 844);
    await scene('permission');
    await waitFor('!!document.querySelector("[data-allow]")', 6000);
    const before = (await mockLog()).decisions.length;
    await ev('document.querySelector("[data-allow]").click()');
    await sleep(100);
    check((await mockLog()).decisions.length === before, 'zgoda: stuknięcie w pierwszych 600 ms nic nie wysyła');
    await ev('window.__toasts=0; new MutationObserver(function(){ var t=document.querySelector("#toast"); if(t && !t.hidden) window.__toasts++; }).observe(document.body,{subtree:true,attributes:true,childList:true})');
    await sleep(700);
    await ev('(function(){var b=document.querySelector("[data-allow]"); b.click(); b.click();})()');
    await waitFor('!!document.querySelector(".did[data-done=\\"c:landing\\"]")', 6000, 'po Allow: linia „you allowed …”');
    const dec = (await mockLog()).decisions.slice(before);
    check(dec.length === 1 && dec[0].allow === true && dec[0].requestId === 'req-run-1', 'zgoda: dokładnie jedna koperta permission z requestId', dec);
    check((await ev('window.__toasts')) === 0, 'po Allow: bez toastu (potwierdzeniem jest linia w wątku)');
    // IndexedDB: tylko klucze urządzenia, żeton, licznik, stan, zegar i adresat.
    const keys = await ev(`new Promise(function(res){ var r=indexedDB.open("mo-remote",1); r.onsuccess=function(){ r.result.transaction("kv").objectStore("kv").getAllKeys().onsuccess=function(e){ res(e.target.result.map(String)); }; }; })`);
    const allowed = /(^last-mac$)|:(keys|device|token|seq|skew|state|lastOkAt|pending|to)$/;
    check(keys.every((k) => allowed.test(k)), 'IndexedDB: nic poza kluczami urządzenia, żetonem, stanem i adresatem', keys);
    check(consoleErrors.length === 0, 'konsola bez błędów', consoleErrors.slice(0, 5));
    return finish(shots);
  } catch (e) {
    check(false, `wyjątek: ${e.message}`);
    return finish(shots);
  } finally {
    await mock.stop().catch(() => {});
    if (child.exitCode == null && child.signalCode == null) {
      child.kill('SIGTERM'); await Promise.race([exited, sleep(3000)]);
      if (child.exitCode == null && child.signalCode == null) child.kill('SIGKILL');
    }
    rmSync(temp, { recursive: true, force: true });
  }
}

function finish(shots) {
  console.log(`T-K1 ${report.fail ? 'FAIL' : 'PASS'}: ${report.pass} asercji zielonych, ${report.fail} czerwonych; zrzutów: ${shots.length}${SHOTS ? ` (${SHOTS})` : ''}`);
  if (report.fail) console.log(`  czerwone: ${report.failures.slice(0, 40).join(' | ')}`);
  return report.fail ? 1 : 0;
}

process.exitCode = await main();
