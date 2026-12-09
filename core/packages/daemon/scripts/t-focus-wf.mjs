// T-FOCUS-WF (przy skupieniu na workflowie tarcza z postępem zostaje, ekran nie wraca do zegara): strona tablicy w headless Chrome, z dysku (src/core/dock-page.ts → file://), atrapa hosta modułu (window.__mo) i demona
// (fetch: GET /api/agents z polami watched/alarms/workflows, POST /api/watch i /api/alarm/ack) — bez demona, bez portu, bez sieci.
// Scenariusz: obserwowany agent prowadzi workflow 4 fazy; jego tura się skończyła (grupa done/idle), przebieg biegnie.
//   1. przeładowanie strony z obserwowanym → tarcza od razu (nie ekran główny);
//   2. postęp na bieżąco: faza 2/4 → 3/4, pod-agenci, pierścień;
//   3. host Obsidiana łączy się od nowa (np. co kilkadziesiąt sekund): wiersz p:0:4 znika na ~2 s, sesja widoczna jako c:<sid>,
//      potem wiersza nie ma wcale — tarcza ani razu nie schodzi z ekranu;
//   4. ręczne wyjście (zakładka Agents) działa; minuta bez dotyku → z powrotem na tarczę; wygaszacz nie przykrywa ekranu głównego;
//   5. koniec: ukończony → „Done” z OK; porażka → czerwone „Failed” z OK; alarm porażki czerwony; OK kończy obserwację.
//      TEMPO (16.11): dotknięcie zielonego „Done” skacze do sesji, a koniec przebiegu czeka na OK w znaczniku (t-tempo-koniec.mjs).
// Użycie: node packages/daemon/scripts/t-focus-wf.mjs [--shots <katalog>] [--root <drzewo core>] (--root: strona z innego drzewa,
// np. moduleone/v1 sprzed poprawki — do odtworzenia błędu). Kody: 0 PASS, 1 FAIL, 77 NOT_RUN (brak Chrome).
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
  var SETTINGS = { ambientAfterMs: 30000, fluxAmbient: false, theme: "dark", accent: "#eb670f", tone: "warm", watermark: true, companion: "supervisor", pet: null,
    list: { sort: "state", layout: "scroll", showClosed: false, showTerminals: false }, laneWindow: "3h", clock: "minimal", notify: true, terminalAppSend: false };
  function body() {
    var now = realNow();
    return { now: now, build: "__fw", master: { judge: false, nudges: false }, agents: JSON.parse(JSON.stringify(state.agents)), owner: { idleMs: null }, judge: null, hidden: 0,
      net: { online: true, checkedAt: now, outages: [], stalled: [] }, settings: SETTINGS, settled: [], monitorOnly: false, serverInstanceId: "t-focus-wf",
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

/** Dane scenariusza: W = obserwowany agent z workflowem (p:0:4, sesja S); dwóch innych w tle. step = postęp przebiegu. */
function scene(step, over = {}) {
  return `(function () {
  var now = window.__fw.now(), step = ${JSON.stringify(step)}, over = ${JSON.stringify(over)};
  var S = "aaaaaaaa-1111-4222-8333-0000000000a1";
  var P = [["Recon", 3], ["Design", 2], ["Build", 4], ["Verify", 2]];
  var cur = step.phase, phases = P.map(function (p, i) {
    var t = i < cur ? p[1] : i === cur ? p[1] : 0, d = i < cur ? p[1] : i === cur ? step.inPhase : 0;
    if (step.end) { d = i <= cur ? (i < cur ? p[1] : step.inPhase) : 0; }
    return { title: p[0], total: t, done: d, running: step.end || i !== cur ? 0 : t - d };
  });
  var total = phases.reduce(function (s, p) { return s + p.total; }, 0), done = phases.reduce(function (s, p) { return s + p.done; }, 0);
  var wf = { id: "wf_focus-1", name: "modularos-focus-wf", state: step.end ? (step.end === "completed" ? "done" : "stopped") : "running",
    startedAt: now - 23 * 60000, updatedAt: now - 2000, total: total, done: done, phases: phases,
    running: step.end ? [] : [{ label: P[cur][0], phase: P[cur][0], tool: step.tool || "Bash npm run test:daemon" }] };
  if (step.end) { wf.outcome = step.end; wf.endedAt = now - (step.endedAgo || 4000); }
  function ag(id, sid, name, group, detail, x) {
    var a = { id: id, sessionId: sid, name: name, group: group, kind: "interactive", glyphSvg: "", detail: detail, meta: "Obsidian · claude", certainty: "certain",
      ageMs: 40000, elapsedMs: group === "working" ? 23 * 60000 : null, inPlugin: true, active: false, workflows: [], where: "Obsidian · terminal 4/5", verdict: null,
      judging: false, empty: false, nudge: null, lastNudge: null, activity: [now - 600000, now - 120000, now - 20000], errors: [], feed: [], request: null, closed: false };
    for (var k in x) a[k] = x[k];
    return a;
  }
  // the watched agent's own turn ended ("Workflow started") — the run goes on in the background (group from over, default done)
  var g = over.group || "done";
  var W = ag(over.id || "p:0:4", S, "Focus round · workflow", g, g === "working" ? { kind: "doing", text: "workflow modularos-focus-wf · " + done + "/" + total } : { kind: "done", text: "Workflow started." },
    { workflows: [wf], elapsedMs: g === "working" ? (over.elapsedMs || 23 * 60000) : null, where: over.where || "Obsidian · terminal 4/5" });
  var list = over.gone ? [] : [W];
  list.push(ag("p:0:2", "bbbbbbbb-1111-4222-8333-0000000000b2", "Forms", "working", { kind: "doing", text: "Edit registration.ts" }));
  list.push(ag("p:0:3", "cccccccc-1111-4222-8333-0000000000c3", "Landing", "done", { kind: "done", text: "Review is ready." }));
  window.__fw.state.agents = list;
  if (over.alarm) window.__fw.state.alarms = [{ id: "p:0:4", kind: "done", at: now - 1000 }];
  return { total: total, done: done };
})()`;
}

const VIEW = `(function () {
  var st = document.getElementById("stage"), fd = document.querySelector("#fx .fd");
  function tx(sel) { var e = fd && fd.querySelector(sel); return e ? e.textContent : null; }
  var fp = fd && fd.querySelector(".fp");
  return { focus: st.classList.contains("focus"), overview: st.classList.contains("overview"), ambient: st.classList.contains("ambient"), watching: st.classList.contains("watching"),
    cls: fd ? fd.className : null, val: tx(".fv"), lab: tx(".fl"), name: tx(".fn .t"), step: tx(".fs"), phases: tx(".fph"), meta: tx(".fm"), btns: tx(".fb"),
    off: fp ? +fp.getAttribute("stroke-dashoffset") : null, chip: document.getElementById("ovfocus-t").textContent,
    alarm: document.getElementById("alarm").className, alarmText: document.getElementById("alarm").textContent };
})()`;

async function run(cdp, url, report) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const s = (m, p) => cdp.send(m, p, sessionId);
  const ev = async (expression) => {
    const r = await s('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (r.exceptionDetails) throw new Error(`eval: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r.result.value;
  };
  const until = async (expr, ms = 6000) => { const end = Date.now() + ms; while (Date.now() < end) { if (await ev(expr)) return true; await sleep(100); } return false; };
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
    await sleep(350);
    return true;
  };
  const poll = () => sleep(1700);   // the page reads every 1.5 s
  // sample the stage while something happens: was the dial up at every look?
  const watchFocus = async (ms) => { const seen = []; const end = Date.now() + ms; while (Date.now() < end) { seen.push(await ev('document.getElementById("stage").classList.contains("focus")')); await sleep(150); } return seen; };
  try {
    await s('Page.enable'); await s('Runtime.enable');
    await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: STUB + '\n' + `window.__fwInit = ${JSON.stringify(true)};` });
    // the watched agent is in the data from the first read (a reload of the page while a workflow runs)
    await s('Page.addScriptToEvaluateOnNewDocument', { source: `(function () { var x = ${scene({ phase: 1, inPhase: 0 })}; window.__fw.state.watched = ["p:0:4"]; })();` });
    await s('Page.navigate', { url: url + '?still=1&clockAt=22:10' });
    const loaded = await until(`document.readyState === "complete" && !!window.__fw && window.__fw.calls.some(function (c) { return c.path === "/api/agents"; })`, 15000);
    check('strona z dysku, pierwszy odczyt /api/agents', loaded);
    if (!loaded) return;
    await poll();
    let v = await ev(VIEW);
    check('1. przeładowanie z obserwowanym agentem (tura skończona, workflow biegnie) → tarcza od razu, nie ekran główny', v.focus && !v.overview, JSON.stringify(v));
    check('1. tarcza pokazuje przebieg: faza 2/4, nie „Done”', v.val === '2/4' && v.lab === 'phases' && v.cls === 'fd s-work', `${v.val} ${v.lab} ${v.cls}`);
    // 2. progress, live
    await ev(scene({ phase: 1, inPhase: 1, tool: 'Read dock-page.ts' }));
    await poll();
    v = await ev(VIEW);
    check('2. faza 2/4: bieżąca faza z tytułem i pod-agentami, narzędzie', v.val === '2/4' && /^Design1\/2 agents · Read dock-page\.ts$/.test(v.step) && /✓Recon/.test(v.phases) && /Design 1\/2/.test(v.phases), `${v.step} | ${v.phases}`);
    check('2. meta: nazwa workflowu, pod-agenci razem, czas', /^modularos-focus-wf · 4\/5 agents · \d+m/.test(v.meta), v.meta);
    const off1 = v.off;
    await shot('1-faza-2-z-4');
    await ev(scene({ phase: 2, inPhase: 2, tool: 'Edit focus.ts' }));
    await poll();
    v = await ev(VIEW);
    check('2. faza 3/4: odświeżenie przy zmianie, pierścień idzie dalej', v.val === '3/4' && /^Build2\/4 agents · Edit focus\.ts$/.test(v.step) && v.off < off1, `${v.val} ${v.step} off ${off1}→${v.off}`);
    await shot('2-faza-3-z-4');
    // 3. the host reconnects: the row is gone for two reads, the same session shows as c:<sid>; then nothing at all. The dial is put up
    // first by hand (the Following chip) when the page did not open on it (the page before 14.11), so this step stands on its own
    if (!(await ev(VIEW)).focus) { await tap('#ovfocus'); await sleep(300); }
    check('3. przed przerwą: tarcza na ekranie', (await ev(VIEW)).focus);
    await ev(scene({ phase: 2, inPhase: 2 }, { id: 'c:aaaaaaaa-1111-4222-8333-0000000000a1', where: 'Obsidian · closed terminal' }));
    const seenA = await watchFocus(3400);
    await ev(scene({ phase: 2, inPhase: 2 }, { gone: true }));
    const seenB = await watchFocus(3400);
    await ev(scene({ phase: 2, inPhase: 3, tool: 'Bash npm run build:daemon' }));
    const seenC = await watchFocus(2000);
    v = await ev(VIEW);
    await shot('2b-po-przerwie-hosta');
    check(`3. host łączy się od nowa (wiersz jako c:<sid> ${seenA.length} odczytów ekranu, potem bez wiersza ${seenB.length}): tarcza ani razu nie zeszła`,
      [...seenA, ...seenB, ...seenC].every(Boolean), `c:${seenA.filter((x) => !x).length} brak:${seenB.filter((x) => !x).length} po:${seenC.filter((x) => !x).length}`);
    check('3. po powrocie wiersza postęp dalej (3/4, 3/4 agents)', v.focus && v.val === '3/4' && /Build3\/4 agents/.test(v.step), `${v.val} ${v.step}`);
    // 4. manual exit still works; a minute without a touch → back to the dial; no saver over the home screen meanwhile
    await tap('.tab[data-tab="agents"]');
    await sleep(300);
    v = await ev(VIEW);
    check('4. ręczne wyjście (zakładka Agents) → ekran główny z chipem postępu', !v.focus && v.overview && v.watching && v.chip === 'Following · 3/4', JSON.stringify({ focus: v.focus, overview: v.overview, chip: v.chip }));
    await shot('3-reczne-wyjscie-chip');
    await ev('window.__fw.skip(31000)');
    await sleep(1300);
    v = await ev(VIEW);
    check('4. 31 s bez dotyku (wygaszacz ustawiony na 30 s): bez wygaszacza nad ekranem głównym, bo workflow obserwowanego biegnie', !v.ambient && !v.focus, JSON.stringify({ ambient: v.ambient, focus: v.focus }));
    await ev('window.__fw.skip(30000)');
    await sleep(1300);
    v = await ev(VIEW);
    check('4. minuta bez dotyku → z powrotem tarcza (nie zegar)', v.focus && !v.ambient && v.val === '3/4', JSON.stringify({ focus: v.focus, ambient: v.ambient, val: v.val }));
    // 5. the end: completed — the session reads the result (working), the end stays on the dial with OK
    await ev(scene({ phase: 3, inPhase: 2, end: 'completed' }, { group: 'working', elapsedMs: 3000 }));
    await poll();
    v = await ev(VIEW);
    check('5. ukończony: „Done” workflowu z OK (także gdy sesja pisze podsumowanie)', v.focus && v.cls === 'fd s-done' && v.val === 'Done' && v.lab === 'workflow' && /^Finished at \d\d:\d\d · 4\/4 phases · 11\/11 agents$/.test(v.step) && v.btns === 'OpenOK', JSON.stringify(v));
    await shot('4-koniec-ukonczony');
    await ev(scene({ phase: 3, inPhase: 2, end: 'completed' }, { group: 'done', alarm: true }));
    await poll();
    v = await ev(VIEW);
    check('5. alarm „Done” obserwowanego po jego turze', /k-done/.test(v.alarm) && /Done/.test(v.alarmText), v.alarm);
    await tap('#alarm');
    await poll();
    v = await ev(VIEW);
    // TEMPO (16.11): dotknięcie zielonego „Done” = skok do sesji agenta (POST /api/focus z resume, jak wiersz); koniec przebiegu zostaje
    // do OK jako znacznik w rogu, nie jako pełna tarcza
    const jumps = await ev('window.__fw.calls.filter(function (c) { return c.path === "/api/focus"; }).map(function (c) { return c.body; })');
    const mk = await ev('document.getElementById("stage").classList.contains("endmk")');
    check('5. dotknięcie zielonego alarmu → skok do sesji (POST /api/focus resume), koniec przebiegu jako znacznik do OK (TEMPO)',
      !v.focus && !v.alarm.split(' ').includes('on') && mk && jumps.some((b) => b.id === 'p:0:4' && b.resume === true), JSON.stringify({ focus: v.focus, alarm: v.alarm, mk, jumps }));
    // failure (red: keeps its full dial until OK; back to it through the Watching chip)
    await ev(scene({ phase: 2, inPhase: 1, end: 'failed' }, { group: 'done' }));
    await poll();
    if (!(await ev(VIEW)).focus) { await tap('#ovfocus'); await sleep(300); }
    v = await ev(VIEW);
    check('5. porażka: czerwone „Failed” z OK, faza i pod-agenci w opisie', v.cls === 'fd s-fail' && v.val === 'Failed' && /^Failed at \d\d:\d\d · phase 3\/4 · 6\/9 agents$/.test(v.step) && v.btns === 'OpenOK', JSON.stringify(v));
    await shot('5-koniec-blad');
    await ev(scene({ phase: 2, inPhase: 1, end: 'failed' }, { group: 'done', alarm: true }));
    await poll();
    v = await ev(VIEW);
    check('5. alarm porażki: „Workflow failed”, czerwony', /k-fail/.test(v.alarm) && /Workflow failed/.test(v.alarmText), `${v.alarm} ${v.alarmText}`);
    await shot('6-alarm-blad');
    await tap('#alarm');
    await poll();
    // OK ends the watch
    await tap('#fx .fd .bt[data-fact="ok"]');
    await poll();
    v = await ev(VIEW);
    const posted = await ev('window.__fw.calls.filter(function (c) { return c.path === "/api/watch"; }).map(function (c) { return c.body; })');
    check('5. OK kończy obserwację (POST /api/watch on:false) i schodzi z tarczy', !v.focus && posted.some((b) => b.id === 'p:0:4' && b.on === false), JSON.stringify({ focus: v.focus, posted }));
  } finally {
    await cdp.send('Target.closeTarget', { targetId }).catch(() => {});
  }
}

async function main() {
  const chrome = findChrome();
  if (!chrome) { console.log('T-FOCUS-WF NOT_RUN: brak Chrome'); return NOT_RUN; }
  const temp = mkdtempSync(join(tmpdir(), 't-focus-wf-'));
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
  console.log(`\nT-FOCUS-WF ${bad.length || !report.length ? 'FAIL' : 'PASS'}: ${report.length - bad.length}/${report.length} sprawdzeń (strona: ${ROOT})`);
  return bad.length || !report.length ? 1 : 0;
}

process.exitCode = await main();
