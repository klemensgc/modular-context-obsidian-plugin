// Glauka na telefonie (W11, II-6 „brief i rozmowa”): strona telefonu w headless Chrome z emulacją iPhone'a (390×844, DPR 3)
// na piaskownicy usługi `glauka-lab.ts` (prawdziwy serwer tablicy, planer Glauki z atrapą `claude`, furtka, kolejka szkiców).
// Prawdziwa droga: logowanie hasłem, stuknięcia (CDP Input.dispatchTouchEvent), pisanie w polu wiadomości. Sprawdza i robi
// kadry: brief nad listą, rozmowa z odpowiedzią, szkic z Send, stan po wysłaniu (atrapa dostarczenia dostała DOKŁADNIE
// pokazaną treść dla pokazanego agenta), odpowiedź „to robi się na Macu”, karta agenta Glauki z „as of …”.
// Chrome: własny profil w /private/tmp, CDP przez rurę; porty --base, +1, +2 (domyślnie 47984–47986, pula 47963–47990). Bez żywej usługi.
//
//   node src/remote-page/testing/t-glauka-tel.mjs [--shots <katalog>] [--base <port>]
// Kody wyjścia: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome).
import { spawn } from 'node:child_process';
import { accessSync, constants, mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createInterface } from 'node:readline';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '../../..'); // packages/daemon
const NOT_RUN = 77;
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const SHOTS = resolve(opt('--shots') ?? '/private/tmp/mo-tel-glauka-kadry');
const BASE = Number(opt('--base') ?? 47984);
if (!(BASE >= 47963 && BASE + 2 <= 47990)) { console.error('--base: pula 47963–47990'); process.exit(2); }
const PORTS = { main: BASE, gate: BASE + 1, control: BASE + 2 };
const PASSWORD = 'quiet harbor lantern 7';
const PROMPT = 'Export the four charts on slide 7 as PNG at 2x and save them next to the deck. Keep the file names short.';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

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

const report = { pass: 0, fail: 0 };
function check(cond, label, detail) {
  if (cond) report.pass++;
  else { report.fail++; console.log(`  FAIL ${label}${detail !== undefined ? ` — ${typeof detail === 'string' ? detail : JSON.stringify(detail)}` : ''}`); }
  return !!cond;
}
const SMALL_TARGETS = `(function(){ var out = [];
  [].forEach.call(document.querySelectorAll("button, a[href], input, textarea"), function (e) {
    if (e.id === "scrim" || e.closest("[hidden]")) return;
    var r = e.getBoundingClientRect();
    if (!r.width || !r.height || r.bottom <= 0 || r.top >= innerHeight) return;
    if (r.width < 43.5 || r.height < 43.5) out.push((e.id || e.className || e.tagName) + " " + Math.round(r.width) + "x" + Math.round(r.height));
  }); return out; })()`;
const NO_HSCROLL = '(function(){var d=document.documentElement; if (d.scrollWidth > d.clientWidth) return false;'
  + ' return [].every.call(document.querySelectorAll(".scroll"), function(e){ return e.scrollWidth <= e.clientWidth + 1; }); })()';
const PROBE = `(function(){ window.__csp = []; document.addEventListener('securitypolicyviolation', function (e) { window.__csp.push(e.violatedDirective); }); })();`;

async function startLab(temp) {
  const { DOCKD_BUILD } = await import(pathToFileURL(join(ROOT, 'esbuild.config.mjs')).href);
  const { build } = await import(pathToFileURL(join(ROOT, '../../node_modules/esbuild/lib/main.js')).href);
  const out = join(temp, 'glauka-lab.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: [join(HERE, 'glauka-lab.ts')], outfile: out, logLevel: 'error' });
  const child = spawn(process.execPath, [out, '--main', String(PORTS.main), '--gate', String(PORTS.gate), '--control', String(PORTS.control)],
    { stdio: ['pipe', 'pipe', 'inherit'], env: { ...process.env, MC_DAEMON_ROOT: ROOT } });
  const line = await new Promise((res, rej) => {
    const rl = createInterface({ input: child.stdout });
    rl.once('line', res);
    child.once('exit', (c) => rej(new Error(`piaskownica zakończona (${c})`)));
  });
  return { child, info: JSON.parse(line) };
}

async function main() {
  const chrome = findChrome();
  if (!chrome) { console.log('T-GLAUKA-TEL NOT_RUN: brak Chrome'); return NOT_RUN; }
  const temp = mkdtempSync('/private/tmp/mo-tel-glauka-');
  mkdirSync(SHOTS, { recursive: true });
  const lab = await startLab(temp);
  const { origin, control, deck } = lab.info;
  const labCall = async (method, path, body) => (await fetch(control + path, { method, ...(body ? { body: JSON.stringify(body) } : {}) })).json();
  const browser = spawn(chrome, ['--headless=new', `--user-data-dir=${join(temp, 'profile')}`, '--remote-debugging-pipe',
    '--no-first-run', '--no-default-browser-check', '--use-mock-keychain', '--password-store=basic', '--disable-background-networking',
    '--disable-component-update', '--disable-sync', '--disable-extensions', '--disable-default-apps', '--mute-audio', '--metrics-recording-only',
    '--no-service-autorun', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  browser.stderr.on('data', () => {});
  for (const fd of [3, 4]) browser.stdio[fd]?.on('error', () => {});
  const exited = new Promise((r) => browser.on('close', r));
  try {
    const cdp = new Cdp(browser);
    try { await cdp.send('Browser.getVersion'); } catch (e) { console.log(`T-GLAUKA-TEL NOT_RUN: Chrome nie odpowiada (${e.message})`); return NOT_RUN; }
    const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
    const s = (m, p) => cdp.send(m, p, sessionId);
    const errors = [];
    cdp.on((msg) => {
      if (msg.sessionId !== sessionId) return;
      if (msg.method === 'Runtime.exceptionThrown') errors.push(msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text);
      if (msg.method === 'Runtime.consoleAPICalled' && msg.params.type === 'error') errors.push(msg.params.args.map((a) => a.value ?? a.description).join(' '));
    });
    await s('Runtime.enable'); await s('Page.enable');
    await s('Page.addScriptToEvaluateOnNewDocument', { source: PROBE });
    await s('Emulation.setUserAgentOverride', { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0 Mobile/15E148 Safari/604.1', platform: 'iPhone' });
    await s('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
    await s('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 3, mobile: true, screenWidth: 390, screenHeight: 844 });
    const ev = async (expr) => {
      const r = await s('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
      if (r.exceptionDetails) throw new Error(`evaluate: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
      return r.result.value;
    };
    const waitFor = async (expr, ms, label) => {
      const end = Date.now() + ms;
      while (Date.now() < end) { try { if (await ev(expr)) return true; } catch {} await sleep(80); }
      return check(false, label, `czekano ${ms} ms na: ${expr}`);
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
      await tap(sel);
      await s('Input.insertText', { text: value });
      await sleep(120);
    };
    const shot = async (name) => {
      check(await ev(NO_HSCROLL), `brak przewijania w poziomie: ${name}`);
      check((await ev(SMALL_TARGETS)).length === 0, `cele dotyku ≥ 44 px: ${name}`, await ev(SMALL_TARGETS));
      check((await ev('(window.__csp||[]).length')) === 0, `brak naruszeń CSP: ${name}`);
      await ev('document.activeElement && document.activeElement.blur && document.activeElement.blur()');
      await sleep(350);
      const { data } = await s('Page.captureScreenshot', { format: 'png' });
      writeFileSync(join(SHOTS, `${name}.png`), Buffer.from(data, 'base64'));
    };

    // 1. Logowanie hasłem, potem zimny start strony: brief nad listą agentów.
    await labCall('POST', '/lab/mode', { brief: 'Report finished the quarterly report, 14 pages. Deck fixed the slide 7 charts and is free. Landing is still rebuilding the hero section.' });
    await s('Page.navigate', { url: `${origin}/r/` });
    await waitFor('!!document.querySelector("#password")', 10000, 'pole hasła');
    await type('#password', PASSWORD);
    await tap('#signin');
    await waitFor('!!document.querySelector("#sentence")', 10000, 'ekran startowy po zalogowaniu');
    await s('Page.navigate', { url: `${origin}/r/?n=1#/` });
    await waitFor('!!document.querySelector("#brief")', 10000, 'brief po otwarciu strony');
    check((await text('#brief')).startsWith('Report finished the quarterly report'), 'brief: tekst od Glauki', await text('#brief'));
    check(/^as of \d\d:\d\d · Glauka$/.test(await text('#brief-asof')), 'brief: „as of … · Glauka”', await text('#brief-asof'));
    check(await ev('(function(){var b=document.querySelector("#brief"), o=document.querySelector("#ov"); return !!b && !!o && b.getBoundingClientRect().bottom <= o.getBoundingClientRect().top;})()'), 'brief stoi nad listą agentów');
    check((await text('#to')).includes('Glauka'), 'pigułka pisze domyślnie do Glauki', await text('#to'));
    await shot('tel1-01-brief');

    // 2. Rozmowa: wiadomość z pola idzie do Glauki, odpowiedź wraca jako tekst.
    await labCall('POST', '/lab/mode', { say: 'Report finished the quarterly report draft. It is 14 pages and waits for your review.', points: ['10:31 Report: draft saved as quarterly-report.md'] });
    await type('#message', 'What did Report finish?');
    await tap('#send');
    if (!(await waitFor('!!document.querySelector(\'.gl[data-g="ok"]\')', 10000, 'odpowiedź Glauki w wątku'))) console.log('  błędy strony:', errors, await ev('(document.querySelector("#gthread")||{}).textContent||"brak wątku"'));
    check((await text('.gl[data-g="ok"] p')).startsWith('Report finished'), 'odpowiedź: tekst Glauki', await text('.gl[data-g="ok"] p'));
    await shot('tel1-02-rozmowa');

    // 3. Szkic: cała treść, adresat, Send i Discard.
    await labCall('POST', '/lab/mode', { say: 'Here is a draft for Deck.', prompt: PROMPT, to: deck });
    await type('#message', 'Ask Deck to export the slide 7 charts as PNG');
    await tap('#send');
    await waitFor('!!document.querySelector("#gdraft")', 10000, 'karta szkicu');
    // 3a. Przed uzbrojeniem (600 ms): stuknięcie w Send nie wysyła niczego. Najpierw obejście nieaktywnego przycisku
    //     (handler sam sprawdza uzbrojenie), potem prawdziwe stuknięcie palcem w nieaktywny przycisk.
    const early = await ev(`(function(){var b=document.querySelector("#gdraft-send"); if(!b) return null; var was=b.disabled;
      b.disabled=false; b.click(); b.disabled=was; return was;})()`);
    check(early === true, 'Send nieaktywny zaraz po pokazaniu szkicu (przed 600 ms)', early);
    await tap('#gdraft-send');
    await sleep(250);
    const pre = await labCall('GET', '/lab/delivered');
    check(pre.delivered.length === 0, 'stuknięcie przed uzbrojeniem nic nie wysyła', pre.delivered);
    check(!!(await ev('!!document.querySelector("#gdraft") && !document.querySelector("#gdraft-changed")')), 'karta szkicu stoi dalej, bez odmowy', await ev('(document.querySelector("#gdraft")||{}).textContent||"brak"'));
    check((await text('#gdraft-prompt')) === PROMPT, 'szkic: cała treść promptu', await text('#gdraft-prompt'));
    check((await text('#gdraft header b')) === 'Draft for Deck', 'szkic: adresat', await text('#gdraft header b'));
    await waitFor('!document.querySelector("#gdraft-send").disabled', 4000, 'Send budzi się po 600 ms');
    check(!!(await ev('!!document.querySelector("#gdraft-discard")')), 'szkic: Discard');
    await shot('tel1-03-szkic');

    // 4. Send: atrapa dostarczenia dostała dokładnie pokazaną treść dla Decka; karta znika, w wątku „Sent to Deck.”.
    await tap('#gdraft-send');
    await waitFor('!document.querySelector("#gdraft") && !!document.querySelector("[data-gnote]")', 10000, 'stan po wysłaniu');
    const d = await labCall('GET', '/lab/delivered');
    check(d.delivered.length === 1 && d.delivered[0].agentId === deck && d.delivered[0].prompt === PROMPT, 'Send = dokładnie pokazana treść do pokazanego agenta', d.delivered);
    check((await text('[data-gnote] span')) === 'Sent to Deck.', 'linia „Sent to Deck.”', await text('[data-gnote] span'));
    await shot('tel1-04-wyslane');

    // 5. Prośba o plik: jedno zdanie, że to robi się na Macu (bez modelu).
    const before = (await labCall('GET', '/lab/delivered')).calls.length;
    await type('#message', 'Read ~/notes/plan.md and tell me what is left');
    await tap('#send');
    await waitFor('[].some.call(document.querySelectorAll(\'.gl[data-g="ok"] p\'), function(p){return p.textContent.indexOf("on your Mac")>=0})', 10000, 'odpowiedź „na Macu”');
    check((await labCall('GET', '/lab/delivered')).calls.length === before, 'prośba o plik nie woła modelu');
    await shot('tel1-05-na-macu');

    // 6. Widok agenta: karta Glauki z „as of …”.
    await s('Page.navigate', { url: `${origin}/r/?n=2#/a/${encodeURIComponent(deck)}` });
    await waitFor('!!document.querySelector("#gcard")', 10000, 'karta agenta Glauki');
    check((await text('#gcard .gct')) === 'Slide 7 charts', 'karta: temat', await text('#gcard .gct'));
    check(/^as of \d\d:\d\d · Glauka$/.test(await text('#gcard-asof')), 'karta: „as of … · Glauka”', await text('#gcard-asof'));
    await shot('tel1-06-karta-agenta');
    check(errors.length === 0, 'konsola bez błędów', errors);
  } finally {
    try { await labCall('POST', '/lab/stop'); } catch { /* już zatrzymana */ }
    browser.kill('SIGTERM');
    await Promise.race([exited, sleep(3000)]);
    if (browser.exitCode === null) browser.kill('SIGKILL');
    await Promise.race([new Promise((r) => lab.child.once('exit', r)), sleep(3000)]);
    if (lab.child.exitCode === null) lab.child.kill('SIGKILL');
    rmSync(temp, { recursive: true, force: true });
  }
  console.log(`T-GLAUKA-TEL ${report.fail ? 'FAIL' : 'PASS'} ${report.pass}/${report.pass + report.fail} · kadry: ${SHOTS}`);
  return report.fail ? 1 : 0;
}

main().then((c) => process.exit(c), (e) => { console.error(e); process.exit(1); });
