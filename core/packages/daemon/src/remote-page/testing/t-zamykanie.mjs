// Telefon, etap I (zamykanie, zwijanie, przerysowanie w miejscu): strona w headless Chrome na atrapie furtki (mock-gate.mjs,
// scena „close”). Emulacja dotyku (CDP Input.dispatchTouchEvent) w 390×844, 320×568 i 430×932. Sprawdza: gest wiersza (Hide,
// Close, Undo), arkusz potwierdzenia pracującego, „Close all done”, Hide i powrót, arkusz akcji (przytrzymanie, „…”), zwijanie
// długich odpowiedzi, a przy agencie zmieniającym linię co 0,5 s: zero podmian węzłów listy pod palcem.
// Chrome: własny profil w /private/tmp, CDP przez rurę; atrapa: 127.0.0.1, pula 47980–47994. Bez żywej usługi i bez 47824.
//
//   node src/remote-page/testing/t-zamykanie.mjs [--shots <katalog>] [--no-shots] [--only 390|320|430] [--short]
// Kody wyjścia: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome).
import { spawn } from 'node:child_process';
import { accessSync, constants, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createMockGate, TEST_PASSWORD } from './mock-gate.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, '../../../../../..');
const NOT_RUN = 77;
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const SHOTS = argv.includes('--no-shots') ? null : resolve(opt('--shots') ?? '/private/tmp/mo-telefon-etap1-zrzuty');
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
  if (!chrome) { console.log('T-ETAP1 NOT_RUN: brak Chrome'); return NOT_RUN; }
  const mock = createMockGate();
  await mock.start();
  const origin = mock.origin;
  const temp = mkdtempSync(join('/private/tmp', 'mo-telefon-etap1-'));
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
    try { await cdp.send('Browser.getVersion'); } catch (e) { console.log(`T-ETAP1 NOT_RUN: Chrome nie odpowiada (${e.message})`); return NOT_RUN; }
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
    const key = async (k) => {
      const code = k === 'Tab' ? 9 : k === 'Escape' ? 27 : 0;
      await s('Input.dispatchKeyEvent', { type: 'keyDown', key: k, code: k, windowsVirtualKeyCode: code });
      await s('Input.dispatchKeyEvent', { type: 'keyUp', key: k, code: k, windowsVirtualKeyCode: code });
      await sleep(80);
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
      const file = join(SHOTS, `${full}.png`);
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

    // ── Gesty dotykiem (CDP) ──
    const center = (sel) => ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); if(!e) return null; e.scrollIntoView({block:"nearest"});
      var r=e.getBoundingClientRect(); return {x:Math.round(r.left+r.width/2), y:Math.round(r.top+r.height/2), w:Math.round(r.width)};})()`);
    const touch = (type, x, y) => s('Input.dispatchTouchEvent', { type, touchPoints: type === 'touchEnd' ? [] : [{ x, y }] });
    /** Przesunięcie palcem od środka elementu o (dx, dy) w `steps` krokach; `hold` ms przed puszczeniem; `release` = false zostawia palec. */
    const swipe = async (sel, dx, o = {}) => {
      const c = await center(sel);
      if (!c) throw new Error(`brak elementu ${sel}`);
      const steps = o.steps ?? 8, dy = o.dy ?? 0, x0 = Math.min(c.x + 40, (o.width ?? 390) - 30);
      await touch('touchStart', x0, c.y);
      for (let i = 1; i <= steps; i++) { await touch('touchMove', Math.round(x0 + (dx * i) / steps), Math.round(c.y + (dy * i) / steps)); await sleep(16); }
      if (o.hold) await sleep(o.hold);
      if (o.release !== false) { await touch('touchEnd'); await sleep(260); }
      return { x: x0 + dx, y: c.y + dy };
    };
    const press = async (sel, ms = 650) => { const c = await center(sel); await touch('touchStart', c.x, c.y); await sleep(ms); await touch('touchEnd'); await sleep(200); };
    const calls = async (kind) => (await mockLog()).calls.filter((x) => x.kind === kind);
    const sceneClose = async () => {
      mock.step('fast-prompt'); mock.step('history-full'); mock.step('scene-close');
      await reload('#/');
      await waitFor('!!document.querySelector("#ov-rows [data-sw]") && !!document.querySelector("#sentence")', 8000, 'scena close: lista');
    };
    const row = (id) => `#ov-rows .sw[data-sw="${id}"]`;

    // ── Logowanie ──
    await metrics(390, 844);
    await reload('#/');
    check(await waitFor('!!document.querySelector("#password")', 10000), 'logowanie: pole hasła');
    await type('#password', TEST_PASSWORD);
    await tap('#signin');
    check(await waitFor('!!document.querySelector("#sentence")', 10000), 'logowanie: ekran startowy');

    for (const [w, h, suffix] of SIZES) {
      tag = suffix;
      await metrics(w, h);
      const W = { width: w };
      await sceneClose();

      // §4: „Close all done” — dwa skończone, zamykalne, nieśledzone (Deck śledzony, Scout to Codex)
      check((await text('#close-done time')) === '2', `Close all done: liczba 2${tag}`, await text('#close-done time'));
      // §1: akcje według rodzaju wiersza
      const acts = (id) => ev(`[].map.call(document.querySelectorAll('${row(id)} .sa'), function(b){return b.textContent}).join(",")`);
      check((await acts('c:report')) === 'Hide,Close', `Report (done): Hide, Close${tag}`, await acts('c:report'));
      check((await acts('c:landing')) === 'Close', `Landing (working): tylko Close${tag}`, await acts('c:landing'));
      check((await acts('c:docs')) === 'Close', `Docs (czeka): tylko Close${tag}`, await acts('c:docs'));

      // Gest: przesunięcie w lewo odsłania akcje
      await swipe(`${row('c:report')} > .r`, -150, W);
      check(await waitFor(`document.querySelector('${row('c:report')}').classList.contains("open")`, 1500), `gest: wiersz Report odsłonięty${tag}`);
      await shot('e1-lista-akcje');
      // Stuknięcie poza przyciskami zamyka wiersz i niczego nie uruchamia
      await tap('#sentence');
      check(await waitFor(`!document.querySelector('${row('c:report')}').classList.contains("open")`, 1500) && (await ev('location.hash')) !== '#/a/c%3Areport',
        `stuknięcie obok zamyka wiersz bez nawigacji${tag}`);
      // Pełne przeciągnięcie nie wysyła żądania
      const before = (await calls('close')).length;
      await swipe(`${row('c:report')} > .r`, -(w - 60), W);
      check((await calls('close')).length === before, `pełne przeciągnięcie: zero żądań${tag}`);
      check(await ev(`document.querySelector('${row('c:report')}').classList.contains("open")`), `pełne przeciągnięcie: wiersz tylko otwarty${tag}`);
      await tap('#sentence');
      // Gest pionowy przewija, nie otwiera
      await swipe(`${row('c:charts')} > .r`, -30, { ...W, dy: 160 });
      check(!(await ev(`document.querySelector('${row('c:charts')}').classList.contains("open")`)), `gest pionowy nie otwiera wiersza${tag}`);

      // §2 Close „done”: bez pytania, pasek Undo, Undo przywraca
      await swipe(`${row('c:report')} > .r`, -150, W);
      await tap(`${row('c:report')} .sa.close`);
      check(await waitFor(`!document.querySelector('${row('c:report')}') && !!document.querySelector("#undo")`, 2000), `Close Report: wiersz znika, pasek Undo${tag}`);
      check((await text('#undo .ut')) === 'Closed Report', `pasek: „Closed Report”${tag}`, await text('#undo .ut'));
      await shot('e3-pasek-undo');
      await tap('#undo-btn');
      check(await waitFor(`!!document.querySelector('${row('c:report')}') && !document.querySelector("#undo")`, 3000), `Undo: Report wraca${tag}`);
      check((await mockLog()).undone.includes('c:report'), `Undo: close.undo dotarło${tag}`);

      // §2 pracujący: arkusz, bez confirm furtka nie dostaje close
      const c0 = (await calls('close')).length;
      await swipe(`${row('c:landing')} > .r`, -100, W);
      await tap(`${row('c:landing')} .sa.close`);
      check(await waitFor('!!document.querySelector("#confirm")', 1500), `Close pracującego: arkusz${tag}`);
      check((await text('#confirm h2')) === 'Landing is still working.', `arkusz: „Landing is still working.”${tag}`, await text('#confirm h2'));
      check((await calls('close')).length === c0, `arkusz: nic nie wysłane przed potwierdzeniem${tag}`);
      await shot('e2-potwierdzenie');
      // Wyścig: agent skończył w tle — „Close anyway” dalej działa
      mock.step('landing-done');
      await sleep(400);
      await tap('#confirm-close');
      check(await waitFor('!document.querySelector("#confirm") && !!document.querySelector("#undo")', 2500), `Close anyway po zmianie stanu działa${tag}`);
      const lc = (await calls('close')).at(-1);
      check(lc && lc.body.id === 'c:landing' && lc.body.confirm === true, `Close anyway: confirm:true${tag}`, lc);
      await tap('#undo-btn');
      await waitFor('!document.querySelector("#undo")', 2000);
      // Czekający: „is waiting for you.”, „Keep it”; agent znika przy otwartym arkuszu
      await swipe(`${row('c:docs')} > .r`, -100, W);
      await tap(`${row('c:docs')} .sa.close`);
      check((await text('#confirm h2')) === 'Docs is waiting for you.' && (await text('#confirm-keep')) === 'Keep it', `czekający: arkusz „waiting for you” / „Keep it”${tag}`);
      await tap('#confirm-keep');
      check(await waitFor('!document.querySelector("#confirm") && !!(document.activeElement && document.activeElement.closest && document.activeElement.closest(\'[data-sw="c:docs"]\'))', 1500),
        `Keep it: fokus wraca do wiersza Docs${tag}`, await ev('document.activeElement && (document.activeElement.id || document.activeElement.tagName)'));
      mock.step('landing-busy');
      await waitFor(`document.querySelector('${row('c:landing')}') && document.querySelector('${row('c:landing')} .d').classList.contains("working")`, 3000);
      await swipe(`${row('c:landing')} > .r`, -100, W);
      await tap(`${row('c:landing')} .sa.close`);
      await waitFor('!!document.querySelector("#confirm")', 1500);
      mock.step('landing-gone');
      check(await waitFor('document.querySelector("#confirm") && document.querySelector("#confirm").textContent==="Landing already ended."', 3000), `agent zniknął: „Landing already ended.”${tag}`);
      await waitFor('!document.querySelector("#confirm")', 3000);

      // §3 Hide: Notes (idle) znika, „Hidden · 1” w szufladzie, Undo, powrót przy aktywności
      await swipe(`${row('c:notes')} > .r`, -150, W);
      await tap(`${row('c:notes')} .sa.hide`);
      check(await waitFor(`!document.querySelector('${row('c:notes')}') && (document.querySelector("#undo .ut")||{}).textContent==="Hidden Notes"`, 2500), `Hide: Notes znika, „Hidden Notes”${tag}`);
      await tap('#undo-btn');
      check(await waitFor(`!!document.querySelector('${row('c:notes')}')`, 2500), `Hide → Undo: Notes wraca${tag}`);
      await swipe(`${row('c:notes')} > .r`, -150, W);
      await tap(`${row('c:notes')} .sa.hide`);
      await waitFor(`!document.querySelector('${row('c:notes')}')`, 2500);
      await waitFor('!document.querySelector("#undo")', 6500);   // pasek gaśnie po 5 s (przy 320 px zasłania dół szuflady)
      await tap('#dots');
      await waitFor('!!document.querySelector("#drawer")', 2000);
      check((await text('#hidden-toggle')) === 'Hidden · 1', `szuflada: „Hidden · 1”${tag}`, await text('#hidden-toggle'));
      check((await text('#drawer-close-done')) === 'Close all done · 2', `szuflada: „Close all done · 2” (ilu zamknie, nie liczność Done)${tag}`, await text('#drawer-close-done'));
      await tap('#hidden-toggle');
      await waitFor('!!document.querySelector("#drawer .sw[data-sw=\\"c:notes\\"]")', 2000);
      check((await ev('[].map.call(document.querySelectorAll("#drawer .sw[data-sw=\\"c:notes\\"] .sa"),function(b){return b.textContent}).join(",")')) === 'Unhide,Close', `schowany: Unhide, Close${tag}`);
      await shot('e4-szuflada-hidden');
      await swipe('#drawer .sw[data-sw="c:notes"] > .dr', -150, W);
      await tap('#drawer .sw[data-sw="c:notes"] .sa.unhide');
      check(await waitFor('!document.querySelector("#hidden-toggle")', 2500), `Unhide z szuflady${tag}`);
      await ev('history.back()'); await waitFor('!document.querySelector("#drawer")', 2000);
      await swipe(`${row('c:notes')} > .r`, -150, W);
      await tap(`${row('c:notes')} .sa.hide`);
      await waitFor(`!document.querySelector('${row('c:notes')}')`, 2500);
      mock.step('notes-active');
      check(await waitFor(`!!document.querySelector('${row('c:notes')}')`, 3000), `schowany wraca sam przy aktywności${tag}`);

      // §4 Close all done → „Closed 2”, Undo cofa całość; Deck (śledzony) i Scout (Codex) nietknięci
      await waitFor('!!document.querySelector("#close-done")', 3000);
      await tap('#close-done');
      check(await waitFor('(document.querySelector("#undo .ut")||{}).textContent==="Closed 2"', 2500), `Close all done: „Closed 2”${tag}`, await text('#undo .ut'));
      check(await waitFor(`!document.querySelector('${row('c:report')}') && !document.querySelector('${row('c:charts')}')`, 1500), `Close all done: Report i Charts znikają${tag}`);
      await shot('e5-close-all-done');
      await tap('#undo-btn');
      check(await waitFor(`!!document.querySelector('${row('c:report')}') && !!document.querySelector('${row('c:charts')}')`, 3000), `Close all done → Undo: obaj wracają${tag}`);
      const cd = (await mockLog()).undone;
      check(!cd.includes('c:deck') && !cd.includes('c:scout'), `Close all done: śledzony i Codex nietknięci${tag}`);

      // Arkusz akcji: przytrzymanie wiersza; Codex bez Close
      await press(`${row('c:scout')} > .r`);
      check(await waitFor('!!document.querySelector("#acts")', 1500), `przytrzymanie: arkusz akcji${tag}`);
      check((await text('#act-close-codex')) === 'Close isn’t available for Codex yet.' && !!(await ev('!!document.querySelector("#act-hide")')), `Codex: Hide i „Close isn’t available for Codex yet.”${tag}`);
      await shot('e6-arkusz-akcji');
      await tap('#act-cancel');
      check(await waitFor('!document.querySelector("#acts")', 1500) && (await ev('location.hash')) === '#/', `Cancel zamyka arkusz bez nawigacji${tag}`);

      // Close po karencji: sesja w historii
      if (!suffix) {
        const hist0 = Number(await text('#hist-toggle time'));
        mock.step('close-fast');
        await swipe(`${row('c:charts')} > .r`, -150, W);
        await tap(`${row('c:charts')} .sa.close`);
        await sleep(1800);
        check((await mockLog()).closed.includes('c:charts'), 'po karencji: Charts zamknięty');
        check(await waitFor(`Number((document.querySelector("#hist-toggle time")||{}).textContent)===${hist0 + 1}`, 4000), 'po karencji: History +1');
        // Proces nie kończy się: po 20 s wiersz wraca z wyjaśnieniem
        mock.step('close-fails');
        await swipe(`${row('c:report')} > .r`, -150, W);
        await tap(`${row('c:report')} .sa.close`);
        check(await waitFor(`!document.querySelector('${row('c:report')}')`, 1500), 'close-fails: wiersz znika');
        check(await waitFor(`!!document.querySelector('${row('c:report')}') && (document.querySelector("#toast")||{}).textContent==="Couldn’t close Report. Check your Mac."`, 24000),
          'po 20 s: „Couldn’t close Report. Check your Mac.”');
      }

      // §5 i „…”: widok agenta — przycisk „More”, długa odpowiedź zwinięta
      await sceneClose();
      mock.step('transcript-long');
      await reload('#/a/' + encodeURIComponent('c:report'));
      check(await waitFor('!!document.querySelector("#tlist .fold .fmore")', 8000), `zwijanie: długa odpowiedź zwinięta${tag}`);
      await toBottom(); await sleep(300);
      const fold = await ev(`(function(){var e=document.querySelector("#tlist .fold"), sc=document.querySelector(".scroll"), b=e.querySelector(".fmore");
        var r=e.getBoundingClientRect(), s=sc.getBoundingClientRect(), br=b.getBoundingClientRect();
        return {top: r.top - s.top, btn: br.bottom - s.bottom, h: e.querySelector(".mt").getBoundingClientRect().height, sh: sc.clientHeight};})()`);
      check(fold.top >= -2 && fold.btn <= 2, `zwijanie: początek i „Show more” na jednym ekranie${tag}`, fold);
      await shot('e7-agent-zwinieta');
      const id0 = await ev('document.querySelector("#tlist .fold").getAttribute("data-i")');
      const y0 = await ev(`document.querySelector('#tlist [data-i="${id0}"]').getBoundingClientRect().top`);
      await tap('#tlist .fold .fmore');
      check(await waitFor(`!document.querySelector('#tlist [data-i="${id0}"]').classList.contains("fold")`, 2000), `Show more rozwija${tag}`);
      const y1 = await ev(`document.querySelector('#tlist [data-i="${id0}"]').getBoundingClientRect().top`);
      check(Math.abs(y1 - y0) <= 2, `Show more: góra wiadomości stoi (${Math.round(y0)} → ${Math.round(y1)})${tag}`);
      await shot('e8-agent-rozwinieta');
      // Rozwinięcie przeżywa „Earlier” i przerysowanie
      const node0 = await ev(`(window.__keep = document.querySelector('#tlist [data-i="${id0}"]'), true)`);
      await ev('document.querySelector(".scroll").scrollTop=0');
      await tap('#earlier');
      await waitFor('document.querySelectorAll("#tlist .me.tu, #tlist .ag").length>20', 4000);
      mock.step('working-tick'); await sleep(600);
      check(await ev(`!document.querySelector('#tlist [data-i="${id0}"]').classList.contains("fold") && document.querySelector('#tlist [data-i="${id0}"]')===window.__keep`) && node0,
        `rozwinięcie przeżywa „Earlier” i przerysowanie (ten sam węzeł)${tag}`);
      await tap('#more-acts');
      check(await waitFor('!!document.querySelector("#acts #act-close")', 1500), `„…” w widoku agenta: arkusz z Close${tag}`);
      await tap('#act-cancel');
      check(await waitFor('!document.querySelector("#acts") && document.activeElement && document.activeElement.id==="more-acts"', 1500), `Cancel: fokus wraca na „…”${tag}`,
        await ev('document.activeElement && (document.activeElement.id || document.activeElement.tagName)'));
      await tap('#more-acts');
      await waitFor('!!document.querySelector("#acts #act-close")', 1500);
      await ev('(document.querySelector("#act-cancel").focus(), true)');
      await key('Tab');
      check(await ev('!!(document.activeElement && document.activeElement.closest && document.activeElement.closest("#acts"))'), `Tab nie wychodzi z arkusza${tag}`,
        await ev('document.activeElement && (document.activeElement.id || document.activeElement.tagName)'));
      await key('Escape');
      check(await waitFor('!document.querySelector("#acts") && document.activeElement && document.activeElement.id==="more-acts"', 1500), `Escape: fokus wraca na „…”${tag}`);
      check(await ev('!!document.querySelector("#composer")') && await ev('!!document.querySelector("#now")'), `widok agenta: Now i pigułka bez zmian${tag}`);
      await reload('#/');
    }

    // ── §6: agent zmienia linię co 0,5 s przez 30 s (390 px): zero mutacji childList w listach, gest i przewijanie przeżywają ──
    if (!ONLY || ONLY === '390') {
      tag = '';
      await metrics(390, 844);
      await sceneClose();
      const ticker = setInterval(() => { try { mock.step('working-tick'); } catch {} }, 500);
      try {
        await ev(`(function(){ window.__mut = 0; window.__rowNode = document.querySelector('${row('c:report')}');
          var o = new MutationObserver(function (l) { l.forEach(function (m) { if (m.type === "childList") window.__mut += m.addedNodes.length + m.removedNodes.length; }); });
          o.observe(document.querySelector("#ov-rows"), { childList: true }); window.__mo = o;
          document.querySelector(".scroll").scrollTop = 40; window.__st = document.querySelector(".scroll").scrollTop; return true; })()`);
        const t0 = Date.now();
        await sleep(3000);
        check(await ev('document.querySelector("#ov-rows .sw[data-sw] .d.working") && true'), 'tick: pracujący na liście');
        // Gest na sąsiednim wierszu: otwarty 10 s przy zmianach linii
        await swipe(`${row('c:report')} > .r`, -150, { width: 390 });
        await sleep(10000);
        check(await ev(`document.querySelector('${row('c:report')}').classList.contains("open") && document.querySelector('${row('c:report')}')===window.__rowNode`),
          'tick: wiersz otwarty 10 s, ten sam węzeł');
        // Zmiana kolejności czeka, gdy wiersz jest odsłonięty; Close trafia w agenta z początku gestu
        const order0 = await ev('[].map.call(document.querySelectorAll("#ov-rows > .sw"), function(e){return e.getAttribute("data-sw")}).join()');
        mock.step('reverse-order');
        await sleep(1500);
        const orderHeld = await ev('[].map.call(document.querySelectorAll("#ov-rows > .sw"), function(e){return e.getAttribute("data-sw")}).join()');
        check(orderHeld === order0, 'tick: kolejność stoi przy odsłoniętym wierszu', [order0, orderHeld]);
        check((await ev('window.__mut')) === 0, 'tick: zero mutacji childList (wiersz odsłonięty)', await ev('window.__mut'));
        const n0 = (await calls('close')).length;
        await tap(`${row('c:report')} .sa.close`);
        await sleep(500);
        const cl = await calls('close');
        check(cl.length === n0 + 1 && cl.at(-1).body.id === 'c:report', 'tick: Close trafia w Report', cl.at(-1));
        check(await waitFor('!!document.querySelector("#undo-btn")', 2000), 'tick: pasek Undo', await text('#toast'));
        if (await ev('!!document.querySelector("#undo-btn")')) await tap('#undo-btn');
        await waitFor(`!!document.querySelector('${row('c:report')}')`, 3000);
        // Palec na ekranie (poza wierszem): zmiana kolejności czeka do puszczenia
        await sleep(800);
        await ev(`(window.__mut = 0, true)`);
        const orderA = await ev('[].map.call(document.querySelectorAll("#ov-rows > .sw"), function(e){return e.getAttribute("data-sw")}).join()');
        const c = await center('#sentence');
        await touch('touchStart', c.x, c.y);
        mock.step('reverse-order');
        await sleep(1500);
        check((await ev('[].map.call(document.querySelectorAll("#ov-rows > .sw"), function(e){return e.getAttribute("data-sw")}).join()')) === orderA, 'tick: kolejność stoi pod palcem');
        check((await ev('window.__mut')) === 0, 'tick: zero mutacji childList pod palcem', await ev('window.__mut'));
        await touch('touchEnd');
        while (Date.now() - t0 < 30000) await sleep(500);
        check((await ev('document.querySelector(".scroll").scrollTop')) === (await ev('window.__st')), 'tick: przewinięcie bez zmian przez 30 s');
        // Po puszczeniu kolejność się aktualizuje
        await sleep(800);
        const order1 = await ev('[].map.call(document.querySelectorAll("#ov-rows > .sw"), function(e){return e.getAttribute("data-sw")}).join()');
        check(order1 !== orderA, 'tick: po puszczeniu kolejność nowa', [orderA, order1]);
        // Szuflada: węzeł i przewinięcie trwają
        await tap('#dots'); await waitFor('!!document.querySelector("#drawer")', 2000);
        await ev('(window.__dr = document.querySelector("#drawer"), true)');
        await sleep(2500);
        check(await ev('document.querySelector("#drawer")===window.__dr'), 'tick: szuflada ten sam węzeł');
        await ev('history.back()');
      } finally { clearInterval(ticker); }
    }

    if (consoleErrors.length) check(false, 'błędy konsoli', consoleErrors.slice(0, 5));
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
  console.log(`T-ETAP1 ${report.fail ? 'FAIL' : 'PASS'}: ${report.pass} asercji zielonych, ${report.fail} czerwonych; zrzutów: ${shots.length}${SHOTS ? ` (${SHOTS})` : ''}`);
  if (report.fail) console.log(`  czerwone: ${report.failures.slice(0, 40).join(' | ')}`);
  return report.fail ? 1 : 0;
}

process.exitCode = await main();
