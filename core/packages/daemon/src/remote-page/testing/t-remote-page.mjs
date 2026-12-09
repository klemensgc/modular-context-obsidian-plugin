// WP-REMOTE 2B (plan §9, §14 B10/B11, §15 E2–E10, E15, E16): strona telefonu w headless Chrome na atrapie furtki.
// Emulacja telefonu 390×844 z dotykiem (dodatkowo lista w 320 i 430 px), zrzuty domyślnie do /private/tmp/mo-remote-strona-zrzuty (inny katalog tylko przez jawne --shots).
// Chrome dostaje własny profil w /private/tmp (--user-data-dir) i kanał CDP przez rurę (--remote-debugging-pipe):
// żadnego portu debugowania, żadnego dotykania żywej usługi na 47823. Atrapa furtki: 127.0.0.1, pula 47980–47994.
//
// Użycie:
//   node src/remote-page/testing/t-remote-page.mjs                 — fala 3 (passkey, #/pending, #/me, sw.js; od TELEFON-K1 domyślnie)
//   --legacy                                                         — dawny przebieg starego wyglądu (zastąpiony przez t-k1.mjs)
//   node src/remote-page/testing/t-remote-page.mjs --gate http://localhost:47961 --password '<hasło>'
//        — podzbiór (logowanie, lista, odpowiedź na pytanie) wobec PRAWDZIWEJ furtki z piaskownicy (B11)
//   --shots <katalog> zmienia katalog zrzutów; --no-shots wyłącza zrzuty; T_VERBOSE=1 = każde „ok”.
//   --wave3-only uruchamia wyłącznie część fali 3; --no-wave3 pomija część fali 3 (passkey, #/pending, sw.js na prawdziwej furtce H2, porty 47962/47963).
// Kody wyjścia: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome).
import { spawn } from 'node:child_process';
import { webcrypto } from 'node:crypto';
import { accessSync, constants, mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createMockGate, envelopeSigningString, enrollProofString, TEST_PASSWORD } from './mock-gate.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, '../../../../../..');
const NOT_RUN = 77;
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const GATE = opt('--gate');
const GATE_PASSWORD = opt('--password');
const SHOTS = argv.includes('--no-shots') ? null : resolve(opt('--shots') ?? '/private/tmp/mo-remote-strona-zrzuty');
const VERBOSE = process.env.T_VERBOSE === '1';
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

/** CDP przez --remote-debugging-pipe: fd 3 = polecenia, fd 4 = odpowiedzi i zdarzenia; JSON zakończony \0. */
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

// Zbieranie naruszeń CSP i wyjątków (wstrzyknięte przez CDP, więc nie podlega CSP strony).
const PROBE = `(function(){ window.__csp = []; document.addEventListener('securitypolicyviolation', function (e) {
  window.__csp.push(e.violatedDirective + ' ' + (e.blockedURI || '')); }); })();`;

const report = { pass: 0, fail: 0, failures: [] };
function check(cond, label, detail) {
  if (cond) { report.pass++; if (VERBOSE) console.log(`  ok   ${label}`); }
  else { report.fail++; report.failures.push(label); console.log(`  FAIL ${label}${detail !== undefined ? ` — ${typeof detail === 'string' ? detail : JSON.stringify(detail)}` : ''}`); }
  return !!cond;
}

async function main() {
  const chrome = findChrome();
  if (!chrome) { console.log('T-REMOTE-PAGE NOT_RUN: brak Chrome'); return NOT_RUN; }
  if (GATE && !GATE_PASSWORD) { console.log('--gate wymaga --password'); return 1; }
  if (GATE) {
    try { const h = await fetch(`${GATE}/r/api/hello`); if (!h.ok) throw new Error(`HTTP ${h.status}`); }
    catch (e) { console.log(`T-REMOTE-PAGE NOT_RUN: furtka ${GATE} nie odpowiada (${e.cause?.code ?? e.message})`); return NOT_RUN; }
  }
  const mock = GATE ? null : createMockGate();
  if (mock) await mock.start();
  const origin = GATE ?? mock.origin;
  const temp = mkdtempSync(join('/private/tmp', 't-remote-page-'));
  if (SHOTS) mkdirSync(SHOTS, { recursive: true });
  const child = spawn(chrome, ['--headless=new', `--user-data-dir=${join(temp, 'profile')}`, '--remote-debugging-pipe',
    '--no-first-run', '--no-default-browser-check', '--use-mock-keychain', '--password-store=basic', '--disable-background-networking',
    '--disable-component-update', '--disable-sync', '--disable-extensions', '--disable-default-apps', '--mute-audio', '--metrics-recording-only',
    '--no-service-autorun', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  let stderr = '';
  child.stderr.on('data', (d) => { stderr = (stderr + d).slice(-4000); });
  child.on('error', () => {});
  for (const fd of [3, 4]) child.stdio[fd]?.on('error', () => {});
  const exited = new Promise((r) => child.on('close', r));
  const cleanup = async () => {
    if (mock) await mock.stop().catch(() => {});
    if (child.exitCode == null && child.signalCode == null) {
      child.kill('SIGTERM'); await Promise.race([exited, sleep(3000)]);
      if (child.exitCode == null && child.signalCode == null) child.kill('SIGKILL');
    }
    rmSync(temp, { recursive: true, force: true });
  };
  try {
    const cdp = new Cdp(child);
    try { await cdp.send('Browser.getVersion'); }
    catch (e) { console.log(`T-REMOTE-PAGE NOT_RUN: Chrome nie odpowiada (${e.message}) ${stderr.split('\n').slice(-2).join(' ')}`); return NOT_RUN; }
    const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
    const s = (m, p) => cdp.send(m, p, sessionId);
    const consoleErrors = [];
    cdp.on((msg) => {
      if (msg.sessionId !== sessionId) return;
      if (msg.method === 'Runtime.exceptionThrown') consoleErrors.push('exception: ' + (msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text));
      if (msg.method === 'Runtime.consoleAPICalled' && msg.params.type === 'error') consoleErrors.push('console: ' + msg.params.args.map((a) => a.value ?? a.description).join(' '));
      if (msg.method === 'Log.entryAdded' && msg.params.entry.level === 'error') {
        const t = msg.params.entry.text;
        // Odrzucone połączenia (Mac asleep) i statusy 4xx z API to oczekiwane wpisy sieciowe, nie błędy strony.
        if (!/Failed to load resource|net::ERR_/.test(t)) consoleErrors.push('log: ' + t);
      }
    });
    await s('Runtime.enable'); await s('Log.enable'); await s('Page.enable'); await s('Network.enable');
    await s('Page.addScriptToEvaluateOnNewDocument', { source: PROBE });
    // TELEFON-K1: scenariusze starego wyglądu (lista, karty, kolejka) przeniesione do t-k1.mjs; domyślnie zostaje fala 3
    // (passkey, #/pending, #/me, sw.js na prawdziwej furtce H2). Stara część: --legacy (czerwona na nowym wyglądzie).
    if (!argv.includes('--legacy') || argv.includes('--wave3-only')) { const only = []; await wave3(cdp, only); return finish(only); }
    const metrics = (width, height = 844) => s('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: true, screenWidth: width, screenHeight: height });
    await metrics(390);
    await s('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });

    const ev = async (expr) => {
      const r = await s('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
      if (r.exceptionDetails) throw new Error(`evaluate: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text} :: ${expr.slice(0, 120)}`);
      return r.result.value;
    };
    const waitFor = async (expr, ms = 8000, label) => {
      const end = Date.now() + ms;
      while (Date.now() < end) { try { if (await ev(expr)) return true; } catch {} await sleep(100); }
      if (label) check(false, label, `czekano ${ms} ms na: ${expr}`);
      return false;
    };
    const text = (sel) => ev(`(document.querySelector(${JSON.stringify(sel)})||{}).textContent||""`);
    const center = async (sel) => ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); if(!e) return null; e.scrollIntoView({block:"center"});
      var r=e.getBoundingClientRect(); return {x:Math.round(r.left+r.width/2), y:Math.round(r.top+r.height/2), w:r.width, h:r.height};})()`);
    const touch = async (sel, holdMs = 60) => {
      const c = await center(sel);
      if (!c) throw new Error(`brak elementu ${sel}`);
      await s('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x: c.x, y: c.y }] });
      await sleep(holdMs);
      await s('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
      await sleep(120);
      return c;
    };
    const tap = (sel) => touch(sel, 60);
    const type = async (sel, value) => {
      await ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); e.focus(); e.value=""; e.dispatchEvent(new Event("input"));})()`);
      await s('Input.insertText', { text: value });
    };
    const noHScroll = () => ev('document.documentElement.scrollWidth <= document.documentElement.clientWidth && document.body.scrollWidth <= document.documentElement.clientWidth');
    let shotN = 0;
    const shots = [];
    const shot = async (name) => {
      check(await noHScroll(), `brak przewijania w poziomie: ${name}`);
      const csp = await ev('(window.__csp||[]).slice()');
      check(csp.length === 0, `brak naruszeń CSP: ${name}`, csp);
      if (!SHOTS) return;
      await sleep(150);
      const { data } = await s('Page.captureScreenshot', { format: 'png' });
      const file = join(SHOTS, `${String(++shotN).padStart(2, '0')}-${name}.png`);
      writeFileSync(file, Buffer.from(data, 'base64'));
      shots.push(file);
    };
    const go = async (hash) => { await ev(`location.hash=${JSON.stringify(hash)}`); await sleep(250); };
    const mockLog = async () => (await fetch(`${origin}/__test/log`)).json();

    await s('Page.navigate', { url: `${origin}/r/` });
    check(await waitFor('!!document.querySelector("#password")', 10000), 'logowanie: ekran #/login z polem hasła');
    const pfx = GATE ? 'gate-' : '';
    await shot(`${pfx}login`);

    // ── Logowanie (E2) ──
    await type('#password', 'not the password');
    await tap('#signin');
    await waitFor('document.querySelector("#login-err").textContent.length>0', 6000);
    check((await text('#login-err')) === 'Wrong password.', 'złe hasło → „Wrong password.”', await text('#login-err'));
    await shot(`${pfx}login-wrong`);
    await type('#password', GATE ? GATE_PASSWORD : TEST_PASSWORD);
    await tap('#signin');
    check(await waitFor('!!document.querySelector("#sentence")', 10000), 'dobre hasło → kolejka');
    check(await waitFor('document.querySelector("#link").textContent.indexOf("Mac online")>=0', 6000), 'nagłówek: „Mac online”');

    if (GATE) {
      // ── B11: podzbiór wobec prawdziwej furtki ──
      const secs = await ev('[].map.call(document.querySelectorAll("#rows .sec"),function(e){return e.getAttribute("data-sec")})');
      const order = ['needs', 'working', 'done', 'idle'];
      check(secs.every((x, i) => i === 0 || order.indexOf(secs[i - 1]) < order.indexOf(x)), 'furtka: sekcje w kolejności Needs → Working → Done → Idle', secs);
      await shot('gate-list');
      const hot = await ev('(function(){var r=document.querySelector(".row.hot"); return r? r.getAttribute("data-id"):null})()');
      if (!hot) { console.log('  (furtka: brak agenta w „Needs you” — odpowiedź na pytanie pominięta)'); }
      else {
        await tap(`.row[data-id="${hot}"]`);
        if (await waitFor('!!document.querySelector("#question") || !!document.querySelector("#hold")', 8000, 'furtka: szczegół agenta z pytaniem')) {
          await shot('gate-question');
          if (await ev('!!document.querySelector("#opts .opt")')) {
            await tap('#opts .opt[data-opt="0"]');
            check(await waitFor('document.querySelector("#toast").textContent==="Answer sent" && !document.querySelector("#toast").hidden', 8000), 'furtka: odpowiedź wysłana („Answer sent”)', await text('#toast'));
            await shot('gate-answered');
          }
        }
      }
      check(consoleErrors.length === 0, 'konsola bez błędów (furtka)', consoleErrors);
      return finish(shots);
    }

    // ── Lista (E2, E16) ──
    const secs = await ev('[].map.call(document.querySelectorAll("#rows .sec"),function(e){return e.getAttribute("data-sec")})');
    check(JSON.stringify(secs) === '["needs","working","done","idle"]', 'lista: kolejność sekcji Needs you → Working → Done → Idle', secs);
    check((await text('#idle-more')) === '+2 idle', 'lista: Idle zwinięte do „+2 idle”', await text('#idle-more'));
    check((await text('#hidden-count')) === '8 in the background on your Mac', 'lista: stopka z liczbą ukrytych', await text('#hidden-count'));
    check(!(await ev('!!document.querySelector("#a2hs")')), 'lista: brak podpowiedzi „Add to Home Screen” poza Safari na iOS');
    const bar = await ev('(function(){var i=document.querySelector(".row[data-id=\'p:1:2\'] .bar i"); return i? i.style.width:null})()');
    check(bar === '50%', 'lista: pasek postępu Landing 2/4 przez CSSOM', bar);
    await shot('list');
    for (const w of [320, 430]) { await metrics(w); await sleep(200); await shot(`list-${w}`); }
    await metrics(390);
    await tap('#idle-more');
    check(await waitFor('document.querySelectorAll(".row .dot.g-idle").length===2', 3000), '„+2 idle” rozwija się do dwóch wierszy');
    await shot('list-idle-open');

    // ── Pytanie (E3) ──
    await tap('.row[data-id="p:1:1"]');
    check(await waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("Which format")===0', 6000), 'szczegół: pytanie Docs');
    check((await ev('document.querySelectorAll("#opts .opt").length')) === 3, 'szczegół: trzy opcje numerowane');
    await shot('question');
    await tap('#opts .opt[data-opt="0"]');
    await waitFor('document.querySelector("#toast").textContent==="Answer sent"', 6000);
    let lg = await mockLog();
    check(lg.decisions.length === 1 && lg.decisions[0].requestId === 'req-docs-1' && lg.decisions[0].option === 0, 'stuknięcie opcji → answer z requestId i option', lg.decisions);

    // pytanie zmienione w tle (cicha zmiana: strona jeszcze nie wie) → 409 changed, nic nie rozstrzygnięte
    mock.step('docs-changed');
    check(await waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("Which folder")===0', 8000), 'nowe pytanie pojawia się samo (długie odpytywanie)');
    mock.stepSilent?.('docs-multi');
    await tap('#opts .opt[data-opt="0"]');
    check(await waitFor('!!document.querySelector("#changed")', 6000), 'pytanie zmienione w tle → „This question changed”');
    lg = await mockLog();
    check(lg.decisions.length === 1, 'pytanie zmienione w tle → nic nie wysłane (brak nowej decyzji)', lg.decisions.length);
    await waitFor('document.querySelector("#question") && document.querySelector("#question").textContent.indexOf("How long")===0', 6000, 'po zmianie: pierwsza część pytania wieloczęściowego');
    await shot('question-changed');
    // pytanie wieloczęściowe krok po kroku, druga część z wyborem wielokrotnym
    await tap('#opts .opt[data-opt="1"]');
    check(await waitFor('document.querySelector("#question").textContent.indexOf("Which sections")===0', 3000), 'wieloczęściowe: krok 2');
    await tap('#opts .opt[data-opt="0"]'); await tap('#opts .opt[data-opt="2"]');
    check((await ev('document.querySelectorAll("#opts .opt[aria-pressed=true]").length')) === 2, 'wybór wielokrotny: dwie zaznaczone');
    await shot('question-multi');
    await tap('#multi-send');
    await waitFor('document.querySelector("#toast").textContent==="Answer sent"', 6000);
    lg = await mockLog();
    const multi = lg.decisions[1];
    check(multi && multi.requestId === 'req-docs-3' && JSON.stringify(multi.answers) === '[1,[0,2]]', 'wieloczęściowe → answers [1,[0,2]]', multi);

    // ── Zgoda (E4) ──
    mock.step('landing-permission');
    await go('#/a/' + encodeURIComponent('p:1:2'));
    check(await waitFor('!!document.querySelector("#hold") && !document.querySelector("#hold").disabled', 6000), 'zgoda: „Hold to allow” czynny');
    check((await text('#perm-tool')) === 'Bash' && (await text('#perm-cmd')).indexOf('npm run build') === 0, 'zgoda: narzędzie i polecenie w bloku mono');
    await shot('permission');
    const before = (await mockLog()).decisions.length;
    await touch('#hold', 300);
    await sleep(1200);
    check((await mockLog()).decisions.length === before, 'puszczenie po 300 ms NIE wysyła niczego');
    await touch('#hold', 950);
    await waitFor('document.querySelector("#toast").textContent==="Allowed"', 5000);
    lg = await mockLog();
    let last = lg.decisions[lg.decisions.length - 1];
    check(lg.decisions.length === before + 1 && last.kind === 'permission' && last.allow === true, 'przytrzymanie 800 ms → permission allow:true', last);
    mock.step('landing-permission');
    await waitFor('!!document.querySelector("#deny") && !document.querySelector("#deny").disabled', 8000);
    await tap('#deny');
    await waitFor('document.querySelector("#toast").textContent==="Denied"', 5000);
    lg = await mockLog(); last = lg.decisions[lg.decisions.length - 1];
    check(last.kind === 'permission' && last.allow === false, '„Deny” → permission allow:false', last);
    mock.step('landing-permission-long');
    check(await waitFor('!!document.querySelector("#truncated")', 8000), 'obcięte polecenie → zdanie „Too long to review here…”');
    check(await ev('document.querySelector("#hold").disabled'), 'obcięte polecenie → Allow nieczynne');
    check((await text('#truncated')) === 'Too long to review here. Answer this one on your Mac.', 'tekst przy obciętym poleceniu');
    await shot('permission-truncated');

    // ── Prompt do gotowego (E6) ──
    await go('#/a/' + encodeURIComponent('p:1:3'));
    await waitFor('!!document.querySelector("#message")', 5000, 'Deck: pole „Message Deck…”');
    check((await ev('document.querySelector("#message").placeholder')) === 'Message Deck…', 'placeholder „Message Deck…”');
    await type('#message', 'Add speaker notes to every slide');
    await tap('#send');
    check(await waitFor('!!document.querySelector("#queue .qi[data-state=sent]")', 6000), 'prompt do gotowego → „Sent”');
    await ev('document.activeElement && document.activeElement.blur()');
    await sleep(300);
    await shot('prompt-sent');

    // ── Prompt do pracującego: kolejka (E7) ──
    mock.step('landing-work');
    await go('#/a/' + encodeURIComponent('p:1:2'));
    await waitFor('!!document.querySelector("#message")', 5000, 'Landing: pole wiadomości');
    await type('#message', 'Then check the footer links');
    await tap('#send');
    check(await waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===1', 6000), 'prompt do pracującego → „Queued”');
    check((await text('#queue .qi[data-state=queued] em')) === 'Queued ·' && (await text('#queue .qi[data-state=queued] button')) === 'Cancel', 'wpis „Queued · Cancel”');
    await type('#message', 'And fix the typo in the title');
    await tap('#send');
    check(await waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===2', 6000), 'drugi prompt czeka za pierwszym');
    await ev('document.activeElement && document.activeElement.blur()');
    await sleep(300);
    await shot('prompt-queued');
    await tap('#queue .qi[data-state=queued]:last-child button');
    check(await waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===1', 6000), '„Cancel” usuwa wpis');
    lg = await mockLog();
    check(lg.calls.some((c) => c.kind === 'queue.cancel.done'), 'atrapa: queue.cancel rozstrzygnięty');
    mock.step('landing-stop');
    check(await waitFor('document.querySelectorAll("#queue .qi[data-state=queued]").length===0 && document.querySelectorAll("#queue .qi[data-state=sent]").length===1', 10000), 'agent staje → „Sent” bez akcji użytkownika');
    lg = await mockLog();
    check(lg.prompts.some((p) => p.via === 'queue' && p.text === 'Then check the footer links') && !lg.prompts.some((p) => p.text === 'And fix the typo in the title'), 'atrapa: wyszedł tylko nieanulowany prompt');
    await shot('prompt-queue-sent');

    // ── Stop turn (E9) ──
    await go('#/a/' + encodeURIComponent('p:1:1'));
    check(await waitFor('!!document.querySelector("#stop-turn")', 6000), 'pracujący agent: „Stop turn” widoczny');
    await tap('#stop-turn');
    check(await waitFor('!!document.querySelector("#stop-yes")', 3000), '„Stop turn” → potwierdzenie w miejscu');
    check((await mockLog()).interrupts.length === 0, 'samo „Stop turn” nic nie wysyła');
    await shot('stop-confirm');
    await tap('#stop-yes');
    await waitFor('document.querySelector("#toast").textContent==="Turn stopped"', 5000);
    check((await mockLog()).interrupts.length === 1, 'potwierdzenie → interrupt');
    check(await waitFor('!document.querySelector("#stop-turn")', 6000), 'po przerwaniu przycisku nie ma');

    // ── Agent nieosiągalny ──
    await go('#/a/' + encodeURIComponent('c:sess-scratch'));
    check(await waitFor('!!document.querySelector("#cant-reach")', 5000), 'nieosiągalny agent → zdanie zamiast pola');
    check((await text('#cant-reach')) === 'Can’t reach this agent: Codex doesn’t take prompts from outside yet.', 'zdanie z powodem (unsupported)', await text('#cant-reach'));
    check(!(await ev('!!document.querySelector("#message")')), 'nieosiągalny agent: brak pola');
    await shot('cant-reach');

    // ── Wstrzyknięcie treści (S16) ──
    mock.step('xss');
    await go('#/');
    await waitFor('!!document.querySelector(".row[data-id=\'p:1:4\']")', 6000);
    check((await ev('document.querySelector(".row[data-id=\'p:1:4\'] b").textContent')) === '<img src=x onerror="window.__pwned=1">', 'nazwa z HTML-em renderuje się jako tekst');
    check(await ev('document.querySelectorAll("#rows img, #rows [onerror], #rows [onclick]").length===0 && window.__pwned===undefined'), 'HTML z nazwy i linii nie wykonuje się');
    await shot('xss-as-text');

    // ── To urządzenie ──
    await go('#/me');
    await waitFor('document.querySelector("#me-passkey b") && document.querySelector("#me-passkey b").textContent==="Not set up"', 5000, '#/me: dane z device.me');
    await shot('me');

    // ── clock-skew: poprawka przesunięcia i jedno ponowienie ──
    await go('#/');
    mock.setClockSkew(10 * 60 * 1000);
    mock.step('landing-work');
    check(await waitFor('!!document.querySelector(".row[data-id=\'p:1:2\'] .dot.g-working")', 10000), 'clock-skew: strona poprawia zegar i ponawia (lista nadal aktualna)');
    mock.setClockSkew(0);

    // ── Mac asleep (E10) ──
    await mock.stop();
    check(await waitFor('document.querySelector("#link").textContent.indexOf("Mac asleep")>=0', 12000), 'atrapa zatrzymana → „Mac asleep”');
    check((await text('#stale')).match(/^Last seen \d\d:\d\d\. Showing the last known state\.$/), '„Last seen HH:MM. Showing the last known state.”', await text('#stale'));
    check(await ev('document.querySelector("#app").className==="stale" && document.querySelectorAll("#rows .row").length>=3'), 'lista z ostatniego odczytu, wyszarzona');
    await shot('mac-asleep');
    await go('#/a/' + encodeURIComponent('p:1:3'));
    check(await ev('!!document.querySelector("#message") && document.querySelector("#message").disabled && document.querySelector("#send").disabled'), 'Mac asleep: akcje nieczynne');
    await shot('mac-asleep-detail');
    await go('#/');
    await mock.start();
    check(await waitFor('document.querySelector("#link").textContent.indexOf("Mac online")>=0 && !document.querySelector("#stale")', 25000), 'wznowienie atrapy → stan wraca sam');

    // ── Offline ──
    await s('Network.emulateNetworkConditions', { offline: true, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
    check(await waitFor('document.querySelector("#link").textContent.indexOf("You’re offline")>=0', 6000), 'navigator.onLine=false → „You’re offline”');
    await shot('offline');
    await s('Network.emulateNetworkConditions', { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 });
    check(await waitFor('document.querySelector("#link").textContent.indexOf("Mac online")>=0', 20000), 'powrót sieci → „Mac online”');

    // ── Strona w tle: 0 żądań przez 30 s (E15) ──
    await sleep(500);
    await ev(`(function(){Object.defineProperty(document,"visibilityState",{configurable:true,get:function(){return "hidden"}});
      Object.defineProperty(document,"hidden",{configurable:true,get:function(){return true}}); document.dispatchEvent(new Event("visibilitychange"));})()`);
    await sleep(300);
    const n0 = (await mockLog()).counts.__all;
    mock.step('landing-stop');
    await sleep(30000);
    const n1 = (await mockLog()).counts.__all;
    check(n1 === n0, 'strona ukryta → 0 żądań przez 30 s', { before: n0, after: n1 });
    await ev(`(function(){Object.defineProperty(document,"visibilityState",{configurable:true,get:function(){return "visible"}});
      Object.defineProperty(document,"hidden",{configurable:true,get:function(){return false}}); document.dispatchEvent(new Event("visibilitychange"));})()`);
    check(await waitFor('!!document.querySelector(".row[data-id=\'p:1:2\'] .dot.g-done")', 6000), 'strona widoczna → odpytywanie wraca i łapie zmianę');

    // ── Podpis: atrapa odrzuca kopertę ze zmienionym body (test z Node, nie ze strony) ──
    await signatureNegative(origin);

    // ── Wylogowanie ──
    await go('#/me');
    await waitFor('!!document.querySelector("#signout")', 3000);
    await tap('#signout');
    check(await waitFor('!!document.querySelector("#password")', 6000), '„Sign out” → ekran logowania');

    // ── Podpowiedź „Add to Home Screen” w Safari na iOS (ostatnia: zmienia UA) ──
    await s('Emulation.setUserAgentOverride', { userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1' });
    await type('#password', TEST_PASSWORD);
    await tap('#signin');
    check(await waitFor('!!document.querySelector("#a2hs")', 8000), 'Safari na iOS poza standalone → podpowiedź „Add to Home Screen”');
    await shot('list-ios-hint');

    check(consoleErrors.length === 0, 'konsola bez błędów (CSP, wyjątki) na wszystkich ekranach', consoleErrors);
    // ── Fala 3: passkey, oczekujące urządzenia, sw.js — wobec PRAWDZIWEJ furtki w procesie (H2) ──
    if (!argv.includes('--no-wave3')) await wave3(cdp, shots);
    return finish(shots);
  } catch (e) {
    console.log(`  FAIL wyjątek przebiegu: ${e.stack || e.message}`);
    report.fail++;
    return 1;
  } finally {
    await cleanup();
  }
}

async function signatureNegative(origin) {
  const subtle = webcrypto.subtle;
  const kp = await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign', 'verify']);
  const ek = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
  const pub = async (k) => { const j = await subtle.exportKey('jwk', k); return { kty: 'EC', crv: 'P-256', x: j.x, y: j.y }; };
  const signPub = await pub(kp.publicKey), ecdhPub = await pub(ek.publicKey);
  const sign = async (t) => Buffer.from(await subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, kp.privateKey, Buffer.from(t, 'utf8'))).toString('base64url');
  const post = (path, body) => fetch(origin + path, { method: 'POST', headers: { 'Content-Type': 'application/json', Origin: origin }, body: JSON.stringify(body) });
  const hello = await (await fetch(origin + '/r/api/hello')).json();
  const proof = await sign(enrollProofString(hello.mac.id, hello.nonce, signPub));
  const login = await (await post('/r/api/login/password', { nonce: hello.nonce, password: TEST_PASSWORD, device: { name: 'Test Phone', kind: 'iphone', signPub, ecdhPub }, proof })).json();
  check(login.ok === true, 'podpis: logowanie z Node przez atrapę', login);
  const env = { v: 1, mac: hello.mac.id, dev: login.device.id, sess: login.session.token, seq: 1, ts: Date.now(), enc: 'none', kind: 'device.me', body: '{}' };
  env.sig = await sign(envelopeSigningString(env));
  const ok = await post('/r/api/call', env);
  check(ok.status === 200, 'podpis: poprawna koperta → 200', ok.status);
  const bad = { ...env, seq: 2, ts: Date.now() };
  bad.sig = await sign(envelopeSigningString(bad));
  bad.body = '{"id":"p:1:1"}';
  const r = await post('/r/api/call', bad);
  const j = await r.json();
  check(r.status === 401 && j.error === 'bad-signature', 'podpis: zmienione body po podpisie → 401 bad-signature', { status: r.status, j });
  const proofBad = await sign(enrollProofString(hello.mac.id, 'AAAAAAAAAAAAAAAAAAAAAA', signPub));
  const h2 = await (await fetch(origin + '/r/api/hello')).json();
  const r2 = await post('/r/api/login/password', { nonce: h2.nonce, password: TEST_PASSWORD, device: { name: 'Test Phone', kind: 'iphone', signPub, ecdhPub }, proof: proofBad });
  check(r2.status === 400 && (await r2.json()).error === 'bad-proof', 'dowód dla innego nonce → 400 bad-proof');
}

/** Fala 3 (plan §15.1 E11, E12, §10): prawdziwa furtka w procesie (h2-gate.ts, bundel esbuild) na 47962/47963, wirtualny
 *  autentykator CDP (ctap2, internal, resident key, UV). Profile = osobne konteksty przeglądarki (osobny IndexedDB).
 *  A: hasło → „Add a passkey” → wylogowanie → logowanie passkeyem (znane urządzenie); sw.js: push przez CDP.
 *  B/C/D: ten sam passkey (skopiowany jak synchronizacja iCloud) na nowym urządzeniu → #/pending → zgoda / odmowa / wygaśnięcie. */
async function wave3(cdp, shots) {
  const { build } = await import('esbuild');
  const temp = mkdtempSync(join('/private/tmp', 't-remote-h2-'));
  const bundle = join(temp, 'h2-gate.cjs');
  await build({ entryPoints: [join(HERE, 'h2-gate.ts')], bundle: true, platform: 'node', format: 'cjs', outfile: bundle, logLevel: 'error',
    loader: { '.txt': 'text', '.png': 'binary', '.ttf': 'binary' } });
  const h2 = spawn(process.execPath, [bundle, '--port', '47962', '--control', '47963'], { stdio: ['ignore', 'pipe', 'pipe'] });
  let h2log = '';
  h2.stderr.on('data', (d) => { h2log = (h2log + d).slice(-4000); });
  const h2exit = new Promise((r) => h2.on('close', r));
  let info = null;
  try {
    info = await new Promise((resolve, reject) => {
      let out = '';
      h2.stdout.on('data', (d) => { out += d; const k = out.indexOf('\n'); if (k >= 0) resolve(JSON.parse(out.slice(0, k))); });
      h2.on('close', (c) => reject(new Error(`h2-gate zakończona (${c})`)));
      setTimeout(() => reject(new Error('h2-gate nie wstała')), 10000);
    });
    check(info.gate === 'listening', 'H2: prawdziwa furtka słucha (127.0.0.1:47962)', info);
    const origin = info.origin;
    const ctl = async (path, body) => (await fetch(info.control + path, { method: body ? 'POST' : 'GET', body: body ? JSON.stringify(body) : undefined })).json();
    let n = 30;
    const contexts = [];

    async function page(label) {
      const { browserContextId } = await cdp.send('Target.createBrowserContext', { disposeOnDetach: true });
      contexts.push(browserContextId);
      const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank', browserContextId });
      const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
      const s = (m, p) => cdp.send(m, p, sessionId);
      const errors = [];
      cdp.on((msg) => {
        if (msg.sessionId !== sessionId) return;
        if (msg.method === 'Runtime.exceptionThrown') errors.push('exception: ' + (msg.params.exceptionDetails.exception?.description ?? msg.params.exceptionDetails.text));
        if (msg.method === 'Runtime.consoleAPICalled' && msg.params.type === 'error') errors.push('console: ' + msg.params.args.map((a) => a.value ?? a.description).join(' '));
      });
      await s('Runtime.enable'); await s('Page.enable');
      // Nowa karta na wierzch: strona w tle nie odpytuje (plan §8.4), więc test musi patrzeć na kartę widoczną.
      await s('Page.bringToFront');
      await s('Emulation.setFocusEmulationEnabled', { enabled: true });
      await s('Page.addScriptToEvaluateOnNewDocument', { source: PROBE });
      await s('Emulation.setDeviceMetricsOverride', { width: 390, height: 844, deviceScaleFactor: 1, mobile: true, screenWidth: 390, screenHeight: 844 });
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
        while (Date.now() < end) { try { if (await ev(expr)) return true; } catch {} await sleep(100); }
        return false;
      };
      const text = (sel) => ev(`(document.querySelector(${JSON.stringify(sel)})||{}).textContent||""`);
      const click = async (sel) => {
        const c = await ev(`(function(){var e=document.querySelector(${JSON.stringify(sel)}); if(!e) return null; e.scrollIntoView({block:"center"});
          var r=e.getBoundingClientRect(); return {x:Math.round(r.left+r.width/2), y:Math.round(r.top+r.height/2)};})()`);
        if (!c) throw new Error(`brak elementu ${sel}`);
        for (const type of ['mousePressed', 'mouseReleased']) await s('Input.dispatchMouseEvent', { type, x: c.x, y: c.y, button: 'left', clickCount: 1 });
        await sleep(150);
      };
      const shot = async (name) => {
        check(await ev('document.documentElement.scrollWidth <= document.documentElement.clientWidth'), `brak przewijania w poziomie: ${name}`);
        const csp = await ev('(window.__csp||[]).slice()');
        check(csp.length === 0, `brak naruszeń CSP: ${name}`, csp);
        if (!SHOTS) return;
        await sleep(150);
        const { data } = await s('Page.captureScreenshot', { format: 'png' });
        const file = join(SHOTS, `${String(n++).padStart(2, '0')}-${name}.png`);
        writeFileSync(file, Buffer.from(data, 'base64'));
        shots.push(file);
      };
      // Zapytanie w adresie wymusza pełne przeładowanie (sama zmiana # nie przeładowuje strony).
      const open = async (hash = '') => { await s('Page.navigate', { url: `${origin}/r/?t=${Date.now()}${hash}` }); await sleep(300); };
      const close = () => cdp.send('Target.closeTarget', { targetId }).catch(() => {});
      return { s, ev, waitFor, text, click, shot, open, close, errors, authenticatorId, browserContextId, label };
    }
    // Kopia z ostatnio używanego autentykatora: licznik podpisów musi rosnąć (klon ze starszym licznikiem furtka odrzuca — S18).
    let latest = null;
    const snapshot = async (from) => { latest = (await from.s('WebAuthn.getCredentials', { authenticatorId: from.authenticatorId })).credentials; };
    const copyPasskey = async (to) => {
      for (const c of latest) await to.s('WebAuthn.addCredential', { authenticatorId: to.authenticatorId, credential: c });
      return latest.length;
    };

    // ── A: hasło, potem „Add a passkey” ──
    const A = await page('A');
    await A.open();
    check(await A.waitFor('!!document.querySelector("#password")'), 'H2/A: ekran logowania');
    check(!(await A.ev('!!document.querySelector("#passkey")')), 'H2/A: bez passkeya na Macu przycisku „Sign in with a passkey” nie ma');
    await A.ev(`(function(){var e=document.querySelector("#password"); e.value=${JSON.stringify(info.password)};})()`);
    await A.click('#signin');
    check(await A.waitFor('!!document.querySelector("#sentence")', 10000), 'H2/A: hasło → kolejka');
    await A.ev('location.hash="#/me"');
    check(await A.waitFor('!!document.querySelector("#add-passkey") && document.querySelector("#me-passkey b").textContent==="Not set up"'), 'H2/A: #/me pokazuje „Add a passkey”, passkey: Not set up');
    check((await A.text('#notif')).includes('Notifications are off on your Mac.'), 'H2/A: push.enabled:false → „Notifications are off on your Mac.”', await A.text('#notif'));
    await A.shot('p3-me');
    await A.click('#add-passkey');
    check(await A.waitFor('document.querySelector("#me-passkey b") && document.querySelector("#me-passkey b").textContent==="Set up"', 10000), 'H2/A: „Add a passkey” → passkey zapisany (device.me: Set up)', await A.text('#passkey-msg'));
    await sleep(500);
    const st1 = await ctl('/__h2/state');
    check(st1.passkeys.length === 1, 'H2: operacja passkey.add doszła do rekordu „aplikacji” przez sync', st1);
    await A.shot('p3-me-passkey-added');
    // Powiadomienia włączone na Macu, strona poza ekranem początkowym → uczciwe zdanie, bez przełącznika.
    await ctl('/__h2/push', { enabled: true });
    await sleep(600);
    await A.open('#/me');
    check(await A.waitFor('document.querySelector("#notif") && document.querySelector("#notif").textContent.indexOf("Add modularOS to your Home Screen")>=0', 8000),
      'H2/A: push włączony, karta przeglądarki → „Add modularOS to your Home Screen to get notifications.”', await A.text('#notif'));
    check(!(await A.ev('!!document.querySelector("#notif-switch")')), 'H2/A: poza trybem standalone przełącznika nie ma');
    await A.waitFor('document.querySelector("#me-passkey b").textContent==="Set up"', 5000);
    await A.shot('p3-me-notifications');

    // ── A: wylogowanie i logowanie passkeyem (znane urządzenie, E12) ──
    await A.click('#signout');
    check(await A.waitFor('!!document.querySelector("#passkey")', 8000), 'H2/A: po wylogowaniu login ma „Sign in with a passkey”');
    await A.shot('p3-login-passkey');
    await A.click('#passkey');
    check(await A.waitFor('!!document.querySelector("#sentence")', 10000), 'H2/A: znane urządzenie + passkey → kolejka bez hasła i bez zgody na Macu', await A.text('#login-err'));
    await snapshot(A);

    // ── sw.js: push przez CDP → powiadomienie bez treści pytania ──
    await cdp.send('Browser.grantPermissions', { origin, permissions: ['notifications'], browserContextId: A.browserContextId });
    const regs = [];
    cdp.on((msg) => { if (msg.method === 'ServiceWorker.workerRegistrationUpdated') regs.push(...msg.params.registrations); });
    await A.s('ServiceWorker.enable');
    await A.waitFor('navigator.serviceWorker.ready.then(function(r){return !!r.active})', 8000);
    const deadline = Date.now() + 5000;
    while (!regs.some((r) => r.scopeURL === `${origin}/r/` && !r.isDeleted) && Date.now() < deadline) await sleep(100);
    const reg = regs.find((r) => r.scopeURL === `${origin}/r/` && !r.isDeleted);
    check(!!reg, 'sw.js: rejestracja service workera w zakresie /r/', regs);
    if (reg) {
      const payload = await ctl('/__h2/push-payload');
      await A.s('ServiceWorker.deliverPushMessage', { origin, registrationId: reg.registrationId, data: JSON.stringify(payload) });
      const ok = await A.waitFor('navigator.serviceWorker.ready.then(function(r){return r.getNotifications()}).then(function(n){return n.length>0})', 6000);
      const notes = await A.ev('navigator.serviceWorker.ready.then(function(r){return r.getNotifications()}).then(function(n){return n.map(function(x){return {title:x.title, body:x.body, tag:x.tag, data:x.data}})})');
      check(ok && notes[0]?.title === 'Docs needs you' && notes[0]?.body === 'A question is waiting.' && notes[0]?.tag === 'p:1:1',
        'sw.js: push → powiadomienie „Docs needs you”, tag = agent', notes);
      check(!JSON.stringify(notes).includes('Which format'), 'sw.js: w powiadomieniu nie ma treści pytania', notes);
    }
    check(A.errors.length === 0, 'H2/A: konsola bez błędów', A.errors);

    // ── B: nowe urządzenie z tym samym passkeyem → #/pending → zgoda na Macu (E11) ──
    const newDevice = async (label) => {
      const P = await page(label);
      check(await copyPasskey(P) === 1, `H2/${label}: passkey skopiowany z A (jak synchronizacja)`);
      await P.open();
      await P.waitFor('!!document.querySelector("#passkey")', 8000);
      await P.click('#passkey');
      check(await P.waitFor('!!document.querySelector("#pending-words")', 10000), `H2/${label}: nowe urządzenie → ekran „Now check your Mac”`, await P.text('#login-err'));
      await snapshot(P);
      const st = await ctl('/__h2/state');
      const words = await P.text('#pending-words');
      check(st.pending.length >= 1 && st.pending.some((p) => p.words === words), `H2/${label}: kod na telefonie = kod w sync dla Maca („${words}”)`, st.pending);
      return { P, pend: st.pending.find((p) => p.words === words) };
    };
    const B = await newDevice('B');
    check(/^[a-z]+ · [a-z]+ · \d\d$/.test(await B.P.text('#pending-words')), 'H2/B: format kodu „słowo · słowo · 42”');
    check((await B.P.text('#pending-timer')).includes('Waiting for your Mac'), 'H2/B: odliczanie widoczne');
    await B.P.shot('p3-pending');
    await ctl('/__h2/approve', { pendingId: B.pend.id });
    check(await B.P.waitFor('!!document.querySelector("#sentence")', 8000), 'H2/B: zgoda na Macu → telefon zalogowany sam (bez hasła)');
    const st2 = await ctl('/__h2/state');
    check(st2.devices.some((d) => d.id === B.pend.device.id && d.approvedVia === 'mac'), 'H2/B: urządzenie w rekordzie z approvedVia:"mac"', st2.devices);
    check(B.P.errors.length === 0, 'H2/B: konsola bez błędów', B.P.errors);
    // Karta w tle nie odpytuje (plan §8.4) — zamykamy B, żeby następny „telefon” był na wierzchu.
    await B.P.close();

    // ── C: odmowa ──
    const C = await newDevice('C');
    await ctl('/__h2/deny', { pendingId: C.pend.id });
    check(await C.P.waitFor('document.querySelector("#pending-err") && document.querySelector("#pending-err").textContent==="Your Mac said no to this phone."', 8000),
      'H2/C: odmowa na Macu → „Your Mac said no to this phone.”', await C.P.text('#pending'));
    await C.P.shot('p3-pending-denied');
    await C.P.close();

    // ── D: wygaśnięcie po 120 s (zegar furtki przesunięty) ──
    const D = await newDevice('D');
    await ctl('/__h2/advance', { ms: 121_000 });
    check(await D.P.waitFor('document.querySelector("#pending-err") && document.querySelector("#pending-err").textContent==="The request expired. Try again."', 8000),
      'H2/D: po 120 s → „The request expired. Try again.”', await D.P.text('#pending'));
    await D.P.shot('p3-pending-expired');
    await D.P.click('#pending .btn.pri');
    check(await D.P.waitFor('!!document.querySelector("#password")', 5000), 'H2/D: „Try again” → ekran logowania');
    for (const id of contexts) await cdp.send('Target.disposeBrowserContext', { browserContextId: id }).catch(() => {});
  } catch (e) {
    check(false, `fala 3: wyjątek ${e.message}`, h2log.split('\n').slice(-15).join(' | '));
  } finally {
    if (h2.exitCode == null) { h2.kill('SIGTERM'); await Promise.race([h2exit, sleep(3000)]); if (h2.exitCode == null) h2.kill('SIGKILL'); }
    rmSync(temp, { recursive: true, force: true });
  }
}

function finish(shots) {
  console.log(`T-REMOTE-PAGE ${report.fail ? 'FAIL' : 'PASS'}: ${report.pass} asercji zielonych, ${report.fail} czerwonych; zrzutów: ${shots.length}${SHOTS ? ` (${SHOTS})` : ''}`);
  if (report.fail) console.log(`  czerwone: ${report.failures.join(' | ')}`);
  return report.fail ? 1 : 0;
}

process.exitCode = await main();
