// T-TEMPO-KONIEC (klik w zielony albo pomarańczowy timer otwiera sesję; zielona tarcza nie zasłania tablicy na stałe): strona tablicy w headless Chrome z dysku, atrapa hosta modułu i demona jak w t-focus-wf.mjs (bez portu).
//   1. obserwowany agent pracuje: pomarańczowa tarcza (czas); klik w pierścień → POST /api/focus {id, resume: true};
//   2. tura się kończy: zielona tarcza na całym ekranie do 10 s, potem tablica wraca, a koniec czeka w znaczniku w rogu;
//      minuta bez dotyku nie ściąga tablicy z powrotem na zieloną tarczę;
//   3. alarm „Done”: pełny zielony ekran („Tap to open”) przez 10 s, potem znacznik; ekran po liście też ze znacznikiem;
//   4. znacznik: nazwa → skok do sesji + potwierdzenie alarmu (znacznik zostaje do OK), OK → koniec obserwacji, znacznik znika;
//   5. dotknięcie pełnego zielonego alarmu → skok do sesji (bez tarczy na ekranie).
// Zegar strony przesuwa __fw.skip(ms). Użycie: node packages/daemon/scripts/t-tempo-koniec.mjs [--shots <katalog>]. Kody: 0 PASS, 1 FAIL,
// 77 NOT_RUN (brak Chrome).
import { spawn } from 'node:child_process';
import { accessSync, constants, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const shotsDir = opt('--shots') ? resolve(opt('--shots')) : null;
const ROOT = opt('--root') ? resolve(opt('--root'), 'packages/daemon') : HERE;
const NOT_RUN = 77;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function findChrome() {
  const exe = (p) => { try { accessSync(p, constants.X_OK); return statSync(p).isFile(); } catch { return false; } };
  if (process.env.CHROME_PATH) return exe(process.env.CHROME_PATH) ? process.env.CHROME_PATH : null;
  return ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium'].find(exe) ?? null;
}
function pageHtml() {
  const src = readFileSync(join(ROOT, 'src/core/dock-page.ts'), 'utf8');
  const head = 'export const DOCK_PAGE_HTML = String.raw`';
  const a = src.indexOf(head), b = src.lastIndexOf('`;');
  if (a < 0 || b < a) throw new Error('nie znaleziono DOCK_PAGE_HTML');
  return src.slice(a + head.length, b);
}
class Cdp {
  constructor(child) {
    this.child = child; this.seq = 0; this.wait = new Map(); this.buf = '';
    child.stdio[4].setEncoding('utf8');
    child.stdio[4].on('data', (chunk) => {
      this.buf += chunk;
      let k;
      while ((k = this.buf.indexOf('\0')) >= 0) {
        const msg = JSON.parse(this.buf.slice(0, k)); this.buf = this.buf.slice(k + 1);
        const w = msg.id != null ? this.wait.get(msg.id) : null;
        if (w) { this.wait.delete(msg.id); clearTimeout(w.timer); if (msg.error) w.reject(new Error(`${w.method}: ${msg.error.message}`)); else w.resolve(msg.result); }
      }
    });
  }
  send(method, params = {}, sessionId) {
    const id = ++this.seq;
    return new Promise((res, rej) => {
      const timer = setTimeout(() => { this.wait.delete(id); rej(new Error(`CDP: brak odpowiedzi na ${method}`)); }, 20000);
      this.wait.set(id, { resolve: res, reject: rej, timer, method });
      this.child.stdio[3].write(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }) + '\0');
    });
  }
}

/** Atrapa hosta modułu i demona (przed skryptami strony). Dane w window.__fw.state; zegar strony przesuwany przez __fw.skip(ms). */
const STUB = `(function () {
  window.__mo = { surface: "module", lang: "en", build: "1.0.0.42" };
  // the medallion's once-a-day tip ("Hold to talk") would sit on the dial's meta line in the shots
  try { localStorage.setItem("mc-dock-med-hint", String(Date.now())); } catch (e) {}
  window.webkit = { messageHandlers: { ekranik: { postMessage: function () {} } } };
  var realNow = Date.now.bind(Date), skew = 0;
  Date.now = function () { return realNow() + skew; };
  var calls = [], state = { agents: [], watched: [], alarms: [] };
  var SETTINGS = { ambientAfterMs: 600000, fluxAmbient: false, theme: "dark", accent: "#eb670f", tone: "warm", watermark: true, companion: "supervisor", pet: null,
    list: { sort: "state", layout: "scroll", showClosed: false, showTerminals: false }, laneWindow: "3h", clock: "minimal", notify: true, terminalAppSend: false };
  function body() {
    var now = realNow();
    return { now: now, build: "__fw", master: { judge: false, nudges: false }, agents: JSON.parse(JSON.stringify(state.agents)), owner: { idleMs: null }, judge: null, hidden: 0,
      net: { online: true, checkedAt: now, outages: [], stalled: [] }, settings: SETTINGS, settled: [], monitorOnly: false, serverInstanceId: "t-tempo-koniec",
      commander: { name: "Glauka", plannerAvailable: false, directAvailable: false, transcription: false, transcriptionWav: false, maxMessageChars: 4000, maxTargets: 8, voice: { backend: "off", language: "en" } },
      watched: state.watched.slice(), alarms: state.alarms.slice(), closing: [] };
  }
  function reply(status, obj) { return Promise.resolve(new Response(JSON.stringify(obj), { status: status, headers: { "Content-Type": "application/json" } })); }
  window.fetch = function (input, init) {
    var url = String(input && input.url ? input.url : input), method = (init && init.method) || "GET", path = url.replace(/^[a-z]+:[/][/][^/]*/, "").split("?")[0], b = {};
    try { b = init && init.body ? JSON.parse(init.body) : {}; } catch (e) {}
    calls.push({ path: path, method: method, body: b, at: realNow() });
    if (path === "/api/agents") return reply(200, body());
    if (path === "/api/watch" && method === "POST") {
      state.watched = state.watched.filter(function (x) { return x !== b.id; }).concat(b.on ? [b.id] : []);
      if (!b.on) state.alarms = state.alarms.filter(function (x) { return x.id !== b.id; });
      return reply(200, { watched: state.watched.slice() });
    }
    if (path === "/api/alarm/ack" && method === "POST") { state.alarms = state.alarms.filter(function (x) { return x.id !== b.id; }); return reply(200, { ok: true }); }
    if (path === "/api/pets") return reply(200, { pets: [] });
    if (method === "POST") return reply(200, { ok: true });
    return reply(404, { ok: false });
  };
  window.__fw = { calls: calls, state: state, now: function () { return realNow(); }, skip: function (ms) { skew += ms; } };
})();`;

/** Obserwowany agent W (p:0:4, bez workflowu) w grupie `group`; dwóch innych w tle. alarm = alarm „done” W sprzed `alarmAgo` ms. */
function scene(group, over = {}) {
  return `(function () {
  var now = window.__fw.now(), group = ${JSON.stringify(group)}, over = ${JSON.stringify(over)};
  function ag(id, sid, name, g, detail, x) {
    var a = { id: id, sessionId: sid, name: name, group: g, kind: "interactive", glyphSvg: "", detail: detail, meta: "Obsidian · claude", certainty: "certain",
      ageMs: 2000, elapsedMs: g === "working" ? 12 * 60000 : null, inPlugin: true, active: false, workflows: [], where: "Obsidian · terminal 4/5", verdict: null,
      judging: false, empty: false, nudge: null, lastNudge: null, activity: [now - 600000, now - 120000, now - 2000], errors: [], feed: [], request: null, closed: false };
    for (var k in x) a[k] = x[k];
    return a;
  }
  var W = ag("p:0:4", "aaaaaaaa-1111-4222-8333-0000000000a1", "Accessibility QA", group,
    group === "working" ? { kind: "doing", text: "Edit a11y.ts" } : { kind: "done", text: "All 14 checks pass." }, {});
  window.__fw.state.agents = [W,
    ag("p:0:2", "bbbbbbbb-1111-4222-8333-0000000000b2", "Forms", "working", { kind: "doing", text: "Edit registration.ts" }, {}),
    ag("p:0:3", "cccccccc-1111-4222-8333-0000000000c3", "Landing", "done", { kind: "done", text: "Review is ready." }, { ageMs: 900000 })];
  if (over.alarm) window.__fw.state.alarms = [{ id: "p:0:4", kind: "done", at: now - (over.alarmAgo || 1000) }];
  if (over.watched !== false) window.__fw.state.watched = ["p:0:4"];
})()`;
}

const VIEW = `(function () {
  var st = document.getElementById("stage"), fd = document.querySelector("#fx .fd"), al = document.getElementById("alarm"), mk = document.getElementById("endmk");
  var r = mk.getBoundingClientRect(), eo = mk.querySelector(".eo").getBoundingClientRect(), ek = mk.querySelector(".ek").getBoundingClientRect();
  return { focus: st.classList.contains("focus"), overview: st.classList.contains("overview"), ambient: st.classList.contains("ambient"),
    cls: fd ? fd.className : null, val: fd ? fd.querySelector(".fv").textContent : null, alarm: al.className, alarmText: al.textContent,
    mk: st.classList.contains("endmk") && getComputedStyle(mk).display !== "none", mkText: document.getElementById("endmk-t").textContent,
    mkBox: [Math.round(r.left), Math.round(r.top), Math.round(r.right), Math.round(r.bottom)], eoH: Math.round(eo.height), ekH: Math.round(ek.height), ekW: Math.round(ek.width), gap: Math.round(ek.left - eo.right) };
})()`;
const CALLS = (path) => `window.__fw.calls.filter(function (c) { return c.path === ${JSON.stringify(path)} && c.method === "POST"; }).map(function (c) { return c.body; })`;

async function run(cdp, url, report) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const s = (m, p) => cdp.send(m, p, sessionId);
  const ev = async (expression) => {
    const r = await s('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (r.exceptionDetails) throw new Error(`eval: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r.result.value;
  };
  const check = (name, ok, detail = '') => report.push({ name, ok: !!ok, detail });
  const shot = async (name) => {
    if (!shotsDir) return;
    const { data } = await s('Page.captureScreenshot', { format: 'png', clip: { x: 0, y: 0, width: 720, height: 720, scale: 1 } });
    writeFileSync(join(shotsDir, `${name}.png`), Buffer.from(data, 'base64'));
  };
  const tap = async (sel) => {
    const p = await ev(`(function () { var e = document.querySelector(${JSON.stringify(sel)}); if (!e) return null; var r = e.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
    if (!p) return false;
    for (const type of ['mousePressed', 'mouseReleased']) await s('Input.dispatchMouseEvent', { type, x: p.x, y: p.y, button: 'left', clickCount: 1, buttons: type === 'mousePressed' ? 1 : 0 });
    await sleep(700);   // openAgent ignores a second jump within 600 ms
    return true;
  };
  const poll = () => sleep(1700);   // the page reads every 1.5 s
  const skip = async (ms) => { await ev(`window.__fw.skip(${ms})`); await sleep(1300); };   // the 1 s tick sees the new time
  try {
    await s('Page.enable'); await s('Runtime.enable');
    await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: STUB });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: scene('working') });
    await s('Page.navigate', { url: url + '?still=1&clockAt=22:10' });
    await sleep(2500);
    let v = await ev(VIEW);
    // 1. orange dial: the ring opens the session
    check('1. obserwowany pracuje → pomarańczowa tarcza (czas), bez znacznika', v.focus && v.cls === 'fd s-work' && !v.mk, JSON.stringify(v));
    await shot('3-pomaranczowa-tarcza');
    await tap('#fx .fd .fr');
    let jumps = await ev(CALLS('/api/focus'));
    check('1. klik w pomarańczowy pierścień → POST /api/focus {id: p:0:4, resume: true}', jumps.length === 1 && jumps[0].id === 'p:0:4' && jumps[0].resume === true, JSON.stringify(jumps));
    // 2. the turn ends (no alarm yet): the green dial, full for 10 s
    await ev(scene('done'));
    await poll();
    v = await ev(VIEW);
    check('2. koniec tury → zielona tarcza na całym ekranie (Done), bez znacznika', v.focus && v.cls === 'fd s-done' && v.val === 'Done' && !v.mk, JSON.stringify(v));
    await shot('0-zielona-tarcza');
    await skip(4000);
    v = await ev(VIEW);
    check('2. po 4 s nadal pełna zielona tarcza', v.focus && v.cls === 'fd s-done', JSON.stringify({ focus: v.focus }));
    await skip(6500);
    v = await ev(VIEW);
    check('2. po 10 s tablica wraca (ekran główny), koniec w znaczniku z nazwą agenta', !v.focus && v.overview && v.mk && v.mkText === 'Accessibility QA', JSON.stringify(v));
    await skip(61000);
    v = await ev(VIEW);
    // (the saver is set to 10 min here, so the board stays in view; that a folded end does not hold the saver: focusWf in the static test)
    check('2. minuta bez dotyku nie ściąga tablicy na zieloną tarczę', !v.focus && v.mk, JSON.stringify({ focus: v.focus, ambient: v.ambient, mk: v.mk }));
    // 3. the "Done" alarm: full screen for 10 s, then the chip
    await ev(scene('done', { alarm: true }));
    await poll();
    v = await ev(VIEW);
    check('3. alarm „Done” → pełny zielony ekran „Tap to open”, znacznik ukryty', /\bon\b/.test(v.alarm) && /k-done/.test(v.alarm) && /Tap to open/.test(v.alarmText) && !v.mk, JSON.stringify(v));
    await shot('1-zielony-pelny');
    await skip(10500);
    v = await ev(VIEW);
    check('3. po 10 s alarm zwinięty: tablica widoczna, znacznik w rogu', !/\bon\b/.test(v.alarm) && v.mk && !v.focus, JSON.stringify(v));
    check('3. znacznik: dwa cele po 48 px (nazwa, OK), odstęp 6 px, w rogu poza strefą 24 px i nad górnym pasem', v.eoH === 48 && v.ekH === 48 && v.ekW >= 48 && v.gap === 6 && v.mkBox[0] >= 24 && v.mkBox[1] >= 0 && v.mkBox[3] <= 64 && v.mkBox[2] <= 300, JSON.stringify(v));
    const acksBefore = (await ev(CALLS('/api/alarm/ack'))).length;
    check('3. zwinięcie nie potwierdza alarmu (zostaje do obejrzenia)', acksBefore === 0, String(acksBefore));
    await shot('2-znacznik-po-10s');
    await tap('#ovlist');
    v = await ev(VIEW);
    check('3. lista agentów: znacznik dalej w rogu', v.mk, JSON.stringify(v));
    await shot('2b-znacznik-lista');
    // 4. the chip: the name jumps (and acknowledges), OK ends the watch
    await tap('#endmk .eo');
    jumps = await ev(CALLS('/api/focus'));
    const acks = await ev(CALLS('/api/alarm/ack'));
    await poll();
    v = await ev(VIEW);
    check('4. nazwa w znaczniku → POST /api/focus resume + /api/alarm/ack; znacznik zostaje do OK', jumps.length === 2 && jumps[1].id === 'p:0:4' && jumps[1].resume === true && acks.some((b) => b.id === 'p:0:4') && v.mk, JSON.stringify({ jumps, acks, mk: v.mk }));
    await tap('#endmk .ek');
    await poll();
    v = await ev(VIEW);
    const watch = await ev(CALLS('/api/watch'));
    check('4. OK w znaczniku → POST /api/watch {on: false} (jak OK tarczy), znacznik znika', watch.some((b) => b.id === 'p:0:4' && b.on === false) && !v.mk, JSON.stringify({ watch, mk: v.mk }));
    // 5. a fresh alarm, tapped while full: the jump, nothing covers the board
    await ev(scene('done', { alarm: true }));
    await ev('window.__fw.state.alarms[0].at = window.__fw.now() - 500');
    await poll();
    v = await ev(VIEW);
    check('5. nowy alarm „Done” na pełnym ekranie', /\bon\b/.test(v.alarm), v.alarm);
    await tap('#alarm');
    await poll();
    jumps = await ev(CALLS('/api/focus'));
    v = await ev(VIEW);
    check('5. dotknięcie pełnego zielonego alarmu → skok do sesji, bez tarczy na ekranie', jumps.length === 3 && jumps[2].id === 'p:0:4' && !/\bon\b/.test(v.alarm) && !v.focus, JSON.stringify({ jumps, v }));
  } finally {
    await cdp.send('Target.closeTarget', { targetId }).catch(() => {});
  }
}

async function main() {
  const chrome = findChrome();
  if (!chrome) { console.log('T-TEMPO-KONIEC NOT_RUN: brak Chrome'); return NOT_RUN; }
  const temp = mkdtempSync(join(tmpdir(), 't-tempo-koniec-'));
  if (shotsDir) mkdirSync(shotsDir, { recursive: true });
  const file = join(temp, 'board.html');
  writeFileSync(file, pageHtml());
  const child = spawn(chrome, ['--headless=new', `--user-data-dir=${join(temp, 'profile')}`, '--remote-debugging-pipe', '--no-first-run', '--no-default-browser-check',
    '--use-mock-keychain', '--password-store=basic', '--disable-background-networking', '--disable-component-update', '--disable-sync', '--disable-extensions',
    '--mute-audio', '--hide-scrollbars', '--force-device-scale-factor=1', '--host-resolver-rules=MAP * ~NOTFOUND', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  for (const fd of [3, 4]) child.stdio[fd]?.on('error', () => {});
  const exited = new Promise((r) => child.on('close', r));
  const report = [];
  try {
    const cdp = new Cdp(child);
    await Promise.race([cdp.send('Browser.getVersion'), exited.then(() => { throw new Error('Chrome zakończył się'); })]);
    try { await run(cdp, pathToFileURL(file).href, report); }
    catch (e) { report.push({ name: 'przebieg bez wyjątku', ok: false, detail: e.message }); }
  } finally {
    if (child.exitCode == null && child.signalCode == null) { child.kill('SIGTERM'); await Promise.race([exited, sleep(3000)]); if (child.exitCode == null && child.signalCode == null) child.kill('SIGKILL'); }
    rmSync(temp, { recursive: true, force: true });
  }
  const bad = report.filter((r) => !r.ok);
  for (const r of report) console.log(`  ${r.ok ? 'ok  ' : 'FAIL'} ${r.name}${r.detail && (!r.ok || process.env.T3_VERBOSE) ? ` — ${r.detail}` : ''}`);
  if (shotsDir) console.log(`\nzrzuty: ${shotsDir}`);
  console.log(`\nT-TEMPO-KONIEC ${bad.length || !report.length ? 'FAIL' : 'PASS'}: ${report.length - bad.length}/${report.length} sprawdzeń (strona: ${ROOT})`);
  return bad.length || !report.length ? 1 : 0;
}

process.exitCode = await main();
