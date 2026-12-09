// T-INT-3 (spec D3 v2 §14.3; WP1-F1): kontrakt strony tablicy z hostem moduleONE w headless Chrome, strona czytana z dysku
// (src/core/dock-page.ts → plik HTML w katalogu tymczasowym → file://). Atrapa hosta jak WKUserScript `.atDocumentStart`:
// `window.__mo`, `webkit.messageHandlers.ekranik` (zapis wiadomości), `fetch` z odpowiedziami demona (bez sieci i bez demona),
// zegar `Date.now` z przesunięciem (askPump bez czekania 2 min). Warianty: okno Maca (W8: kursor, zaznaczanie myszą, okno
// 480/960), moduł (rogi bez tekstu w promieniu --mo-safe, czcionka ≥15 px i funkcje ≥16 px, brak zaznaczania), oba z `monitor=1` (W11) i z
// banerem askPump nad launcherem `#task` (atrapa elementu, który zbuduje WP1-F3); bez `__mo` = dzisiejszy moduł (bez monitor=1,
// język z GET /api/config); host bez `lang` → zapas GET /api/config. WP1-F2: `voice` — głos przy hoście (mikrofon wygaszony z powodem,
// `__moCaps`, `{voice:"start"|"stop"|"cancel"}` z `rid`, `__moVoice` tylko dla własnego nagrania, wynik do czatu i do karty, nigdy
// `getUserMedia`); `ambient`/`ambmod` — wygaszacz w oknie Maca domyślnie wyłączony, przełącznik lokalny bez POST, moduł bez zmian.
// Medalion peta (#med, zakładka Master w dolnym pasku): w każdym wariancie widoków geometria (środek paska, ≥108 px, na grzbiecie nad
// linią paska, plakietka z mikrofonem, odstęp ≥6 px od kafli Agents i Settings, nic go nie zakrywa) i niezasłanianie — żaden element do
// stuknięcia w widoku (pole i Send Mastera, pigułka i bąbel peta, wiersze listy i Ustawień) nie leży pod paskiem; schowany pod kartą
// decyzji. `medmod`/`medwin` — host z głosem: w wygaszaczu przygaszony (.45), ale żywy (przytrzymanie budzi do Mastera i wysyła
// {voice:"start"}, puszczenie {voice:"stop"}), krótkie stuknięcie = tylko zakładka, zjechanie palcem = cancel, tryb „Stuknij” z Ustawień,
// zwierzak (which:"pet"), bez głosu z powodem; `medweb` — bez hosta: tor strony (getUserMedia → whisper w demonie).
// T3_PET_SHEET=<arkusz .webp/.png> (tylko do zrzutów): arkusz zwierzaka z dysku zamiast /assets/pet/… (strona z file:// nie ma demona).
// Demo „agent kończy, następny pyta” (`--only demo` = trzy warianty): oś czasu na przesuniętym zegarze (A kończy → B pyta → odpowiedź →
// B pracuje → B kończy → wygaszacz), izolacja (zero POST, zero /api/agents, do hosta tylko głos po geście, localStorage bez zmian), wyjście bez
// przeładowania z powrotem do danych demona (Ustawienia albo przytrzymanie zegara 2 s; na tablicy żadnego chipa ani napisu „demo”); demo v2: siedmiu
// agentów z logo narzędzia, oś 2 min; karta pytania na module bez pola tekstowego (przycisk głosu); `demo` — moduł, start z Ustawień, głos hosta na żywo; `demowin` — okno bez hosta z ?demo=1;
// `demoscript` — moduł, host bez głosu: przykładowe nagranie bez mostu i bez getUserMedia.
// Moduł bez pól tekstowych: w każdym skanowanym widoku modułu (FIELDS) brak widocznego input/textarea/select/
// contenteditable, brak elementów z klasą pola (FIELD_CLASS_SEL) i brak elementów wystylizowanych na pole (obwódka + tło --code, nie przycisk
// i nie kod); karta planu na module bez „Keep planning” (w oknie Maca z notatką z klawiatury).
//
// Użycie: node packages/daemon/scripts/t-int-3.mjs [--shots <katalog>] [--only window|module|legacy|nolang|query|voice|ambient|ambmod|medmod|medwin|medweb|demo|demowin|demoscript|noc|projects|spawn|interrupt|projectsold]; T3_VERBOSE=1 = szczegóły także przy „ok”.
// Chrome: $CHROME_PATH albo standardowe miejsca (macOS: /Applications/Google Chrome.app, Chromium; Linux: google-chrome, chromium w PATH).
// Kody wyjścia: 0 = PASS, 1 = FAIL, 77 = NOT_RUN (brak Chrome albo Chrome nie wystartował — to nie jest PASS).
// Chrome dostaje własny profil w katalogu tymczasowym (--user-data-dir, --use-mock-keychain) i kanał CDP przez rurę
// (--remote-debugging-pipe): żadnego portu, żadnego dotykania profilu użytkownika ani demona na 47823.
import { spawn } from 'node:child_process';
import { accessSync, constants, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const NOT_RUN = 77;
const SAFE = 24;          // --mo-safe na module (dock-page.ts); tekst nie wchodzi w kwadrat SAFE×SAFE w żadnym rogu
const MIN_FONT = 15;      // minimum na module 15 px (opisy, meta, mono; K0-29 miało 13)
const MIN_FUNC = 16;      // … i 16 px dla funkcji (przyciski, chipy, segmenty)
// funkcje = to, co się stuka; wyjątki celowe (audyt FONTY §3, decyzja 21): zegar w rogu i toast zostają 14 px
const FUNC_SEL = '.bt, .nu .btn, .seg .sgb, .r .rvb, .mbs .mb .chip, .mbs .mb .more, #m-send, #ovlist, #ovfocus, .ir, #fneed, #spw .spv .pv, #ask .amic .lb, #alarm .ah';
const FONT_EXEMPT_SEL = '#clock, #toast';
// klasy pola: dawna ramka pierwszej wiadomości w karcie New agent i pole Write peta (decyzja 19: na module nic, co wygląda jak pole do pisania)
const FIELD_CLASS_SEL = '#spw .cf, #pill .pw';
const BUILD = '1.0.0.42';
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] ?? null : null; };
const shotsDir = opt('--shots') ? resolve(opt('--shots')) : null;
const only = opt('--only');

/** Jawne CHROME_PATH wygrywa i nie ma zapasu (nieistniejąca ścieżka = NOT_RUN); inaczej pierwszy wykonywalny z listy. */
function findChrome() {
  const exe = (p) => { try { accessSync(p, constants.X_OK); return statSync(p).isFile(); } catch { return false; } };
  if (process.env.CHROME_PATH) return exe(process.env.CHROME_PATH) ? process.env.CHROME_PATH : null;
  const names = ['google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser'];
  const fromPath = (process.env.PATH ?? '').split(delimiter).filter(Boolean).flatMap((d) => names.map((n) => join(d, n)));
  const candidates = ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing',
    '/Applications/Chromium.app/Contents/MacOS/Chromium', ...fromPath];
  return candidates.find(exe) ?? null;
}

/** Tekst strony = zawartość String.raw w dock-page.ts (strona nie ma backticku ani `${`, więc to dokładnie DOCK_PAGE_HTML). */
function pageHtml() {
  const src = readFileSync(join(ROOT, 'src/core/dock-page.ts'), 'utf8');
  const head = 'export const DOCK_PAGE_HTML = String.raw`';
  const a = src.indexOf(head), b = src.lastIndexOf('`;');
  if (a < 0 || b < a) throw new Error('nie znaleziono DOCK_PAGE_HTML w dock-page.ts');
  return src.slice(a + head.length, b);
}

/** CDP przez --remote-debugging-pipe: fd 3 = polecenia do Chrome, fd 4 = odpowiedzi; wiadomości JSON zakończone \0. */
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
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.wait.delete(id); reject(new Error(`CDP: brak odpowiedzi na ${method}`)); }, 20000);
      this.wait.set(id, { resolve, reject, timer, method });
      this.child.stdio[3].write(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }) + '\0');
    });
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/** Atrapa hosta i demona, wstrzykiwana przed skryptami strony (jak WKUserScript .atDocumentStart). */
const PET_SHEET = process.env.T3_PET_SHEET ? pathToFileURL(resolve(process.env.T3_PET_SHEET)).href : null;
function stubSource(variant) {
  const cfg = JSON.stringify({ mo: variant.mo, config: variant.config, petSheet: PET_SHEET });
  return `(function () {
  var cfg = ${cfg};
  if (cfg.mo) window.__mo = cfg.mo;
  // zrzuty z prawdziwym zwierzakiem: <img> arkusza /assets/pet/… czyta plik z dysku (T3_PET_SHEET)
  if (cfg.petSheet) {
    var src = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, "src");
    Object.defineProperty(HTMLImageElement.prototype, "src", { configurable: true, get: src.get,
      set: function (v) { src.set.call(this, String(v).indexOf("/assets/pet/") === 0 ? cfg.petSheet : v); } });
  }
  var realNow = Date.now.bind(Date), skew = 0;
  Date.now = function () { return realNow() + skew; };
  var calls = [], posted = [], state = { agents: [], pets: [], planner: false, transcription: false }, gum = 0;
  window.webkit = { messageHandlers: { ekranik: { postMessage: function (m) { posted.push(JSON.parse(JSON.stringify(m))); } } } };
  // licznik własnego mikrofonu strony: przy hoście strona nie woła getUserMedia nigdy (K0-22a)
  try {
    var md = navigator.mediaDevices || {};
    md.getUserMedia = function () { gum++; return Promise.reject(new Error("t-int-3: bez mikrofonu")); };
    if (!navigator.mediaDevices) Object.defineProperty(navigator, "mediaDevices", { value: md, configurable: true });
  } catch (e) {}
  var SETTINGS = { ambientAfterMs: 1800000, fluxAmbient: false, theme: "dark", accent: "#eb670f", tone: "warm", watermark: true, companion: "supervisor", pet: null,
    list: { sort: "recent", layout: "scroll", showClosed: true, showTerminals: true }, laneWindow: "3h", clock: "minimal", notify: true, terminalAppSend: false };
  function body() {
    var now = realNow();
    return { now: now, build: "__t3", master: { judge: false, nudges: false }, agents: state.agents, owner: { idleMs: null }, judge: null, hidden: 0,
      net: { online: true, checkedAt: now, outages: [], stalled: [] }, settings: SETTINGS, settled: [], monitorOnly: false, serverInstanceId: "t-int-3",
      commander: { name: "Glauka", plannerAvailable: state.planner, directAvailable: false, transcription: state.transcription, transcriptionWav: false, maxMessageChars: 4000, maxTargets: 8, voice: { backend: "off", language: "pl" } } };
  }
  function reply(status, obj) { return Promise.resolve(new Response(JSON.stringify(obj), { status: status, headers: { "Content-Type": "application/json" } })); }
  window.fetch = function (input, init) {
    var url = String(input && input.url ? input.url : input), method = (init && init.method) || "GET", h = (init && init.headers) || {};
    calls.push({ url: url, method: method, dock: h["X-MC-Dock"] || null });
    var path = url.replace(/^[a-z]+:[/][/][^/]*/, "").split("?")[0];
    if (path === "/api/agents") return reply(200, body());
    if (path === "/api/config") return cfg.config ? reply(cfg.config.status, cfg.config.body) : reply(501, { ok: false, error: "config unavailable" });
    if (path === "/api/pets") return reply(200, { pets: state.pets });
    if (method === "POST") return reply(200, { ok: true });
    return reply(404, { ok: false });
  };
  window.__t3 = { calls: calls, posted: posted, state: state, settings: SETTINGS, skip: function (ms) { skew += ms; }, now: function () { return realNow(); }, gum: function () { return gum; } };
})();`;
}

/** Agenci w kształcie DockAgent (jak plugin/scripts/dock-preview.ts); `ask` = agent z otwartym pytaniem z hooka. */
function agentsExpr(withAsk) {
  return `(function () {
  var now = window.__t3.now();
  function agent(i, name, group, detail) {
    return { id: "p:0:" + i, sessionId: "00000000-0000-4000-8000-00000000000" + i, name: name, group: group, kind: "interactive", glyphSvg: "",
      detail: detail, meta: "Obsidian · przykład", certainty: "certain", ageMs: 30000, elapsedMs: 180000, inPlugin: true, active: false, workflows: [],
      where: "Obsidian · terminal " + i, verdict: null, judging: false, empty: false, nudge: null, lastNudge: null,
      activity: [now - 900000, now - 400000, now - 60000, now - 20000], errors: [], feed: [{ at: now - 40000, text: "Edit · registration.ts" }], request: null };
  }
  var list = [agent(2, "Forms", "working", { kind: "doing", text: "Sprawdza formularz rejestracji." }),
    agent(3, "Landing", "done", { kind: "done", text: "Przegląd strony gotowy." })];
  if (${withAsk ? 'true' : 'false'}) {
    var a = agent(1, "Deck", "needs", { kind: "asked", text: "Który układ slajdu tytułowego wybrać?" });
    a.request = { id: "t3-req-1", type: "question", via: "hook", tool: "AskUserQuestion", summary: "Który układ slajdu tytułowego wybrać?",
      questions: [{ question: "Który układ slajdu tytułowego wybrać?", header: "Deck", multiSelect: false,
        options: [{ label: "Jasny", description: "Białe tło, ciemny tytuł" }, { label: "Ciemny", description: "Ciemne tło, jasny tytuł" }] }] };
    list.unshift(a);
  }
  window.__t3.state.agents = list;
  return list.length;
})()`;
}

/** Tekst widoczny na scenie: prostokąty węzłów tekstowych przycięte przez przodków z overflow≠visible, bez przezroczystych. */
const SCAN = `(function (SAFE, MIN, MINF, FUNC, EXEMPT) {
  var st = document.getElementById("stage").getBoundingClientRect(), out = { corner: [], small: [], texts: 0 };
  function clipOf(el) {
    var c = { l: -1e9, t: -1e9, r: 1e9, b: 1e9 };
    for (var n = el; n && n.nodeType === 1; n = n.parentElement) {
      var s = getComputedStyle(n);
      if (s.display === "none" || s.visibility === "hidden" || parseFloat(s.opacity) < 0.05) return null;
      if (s.overflowX !== "visible" || s.overflowY !== "visible") { var r = n.getBoundingClientRect(); c = { l: Math.max(c.l, r.left), t: Math.max(c.t, r.top), r: Math.min(c.r, r.right), b: Math.min(c.b, r.bottom) }; }
    }
    return c;
  }
  var w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), node;
  while ((node = w.nextNode())) {
    if (!node.nodeValue.trim()) continue;
    var el = node.parentElement, c = el && clipOf(el);
    if (!c) continue;
    var range = document.createRange(); range.selectNodeContents(node);
    var rects = range.getClientRects(), seen = false;
    for (var i = 0; i < rects.length; i++) {
      var b = rects[i], l = Math.max(b.left, c.l), t = Math.max(b.top, c.t), r = Math.min(b.right, c.r), bt = Math.min(b.bottom, c.b);
      if (r - l < 1 || bt - t < 1) continue;
      var x0 = l - st.left, y0 = t - st.top, x1 = r - st.left, y1 = bt - st.top;
      if (x1 <= 0 || y1 <= 0 || x0 >= 720 || y0 >= 720) continue;
      seen = true;
      var left = x0 < SAFE, right = x1 > 720 - SAFE, top = y0 < SAFE, bottom = y1 > 720 - SAFE;
      if ((left || right) && (top || bottom)) out.corner.push(node.nodeValue.trim().slice(0, 24) + " @" + Math.round(x0) + "," + Math.round(y0) + "–" + Math.round(x1) + "," + Math.round(y1));
    }
    if (!seen) continue;
    out.texts++;
    var fs = parseFloat(getComputedStyle(el).fontSize);
    if (el.closest(EXEMPT)) continue;
    var fn = !!el.closest(FUNC), min = fn ? MINF : MIN;
    if (fs < min) out.small.push(node.nodeValue.trim().slice(0, 24) + " " + fs + "px" + (fn ? " (funkcja)" : ""));
  }
  return out;
})(${SAFE}, ${MIN_FONT}, ${MIN_FUNC}, ${JSON.stringify(FUNC_SEL)}, ${JSON.stringify(FONT_EXEMPT_SEL)})`;

/** Pola na module (decyzja 19): widoczne pola do pisania, elementy z klasą pola i elementy wystylizowane na pole — obwódka z każdej strony
 *  i tło koloru --code (jak dawna ramka „FIRST MESSAGE” i odczyt odpowiedzi w ramce), poza przyciskami, chipami i blokami kodu. Atrapa
 *  launchera WP1-F3 (#task, szkic testu) jest poza zakresem. */
const FIELDS = `(function (CLS) {
  var st = document.getElementById("stage"), sr = st.getBoundingClientRect(), out = { typed: [], cls: [], look: [] };
  var probe = document.createElement("div"); probe.style.cssText = "position:absolute;width:1px;height:1px;background:var(--code)"; st.appendChild(probe);
  var code = getComputedStyle(probe).backgroundColor; st.removeChild(probe);
  function shown(el) {
    if (el.closest("#task")) return false;
    var r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2 || r.right <= sr.left || r.left >= sr.right || r.bottom <= sr.top || r.top >= sr.bottom) return false;
    for (var p = el; p && p.nodeType === 1; p = p.parentElement) { var cs = getComputedStyle(p); if (cs.display === "none" || cs.visibility === "hidden" || parseFloat(cs.opacity) < 0.05) return false; }
    return true;
  }
  function name(el) { return el.id ? "#" + el.id : el.tagName.toLowerCase() + (typeof el.className === "string" && el.className.trim() ? "." + el.className.trim().split(/\\s+/).join(".") : ""); }
  Array.prototype.forEach.call(document.querySelectorAll('input, textarea, select, [contenteditable]:not([contenteditable="false"])'), function (el) { if (shown(el)) out.typed.push(name(el)); });
  Array.prototype.forEach.call(document.querySelectorAll(CLS), function (el) { if (shown(el)) out.cls.push(name(el)); });
  Array.prototype.forEach.call(document.body.querySelectorAll("div, span, p, label"), function (el) {
    var cs = getComputedStyle(el);
    if (cs.backgroundColor !== code) return;
    if (["Top", "Right", "Bottom", "Left"].some(function (k) { return parseFloat(cs["border" + k + "Width"]) < 1 || cs["border" + k + "Style"] === "none"; })) return;
    if (el.closest('.bt, [role="button"], [data-dact], [data-wact], [data-mact], [data-aact], [data-jact], .chip, pre, code, .diff')) return;
    if (shown(el)) out.look.push(name(el));
  });
  return out;
})(${JSON.stringify(FIELD_CLASS_SEL)})`;
function fieldChecks(check, label, f) {
  check(`moduł/${label}: brak widocznych pól do pisania (input/textarea/select/contenteditable)`, f.typed.length === 0, f.typed.slice(0, 4).join(' | '));
  check(`moduł/${label}: brak elementów z klasą pola (${FIELD_CLASS_SEL}) i wystylizowanych na pole (obwódka + tło --code)`, f.cls.length === 0 && f.look.length === 0, [...f.cls, ...f.look].slice(0, 4).join(' | '));
}

const STYLES = `(function () {
  var h = document.documentElement, b = document.body;
  function st(el) { var s = getComputedStyle(el); return { cursor: s.cursor, select: s.userSelect || s.webkitUserSelect, touch: s.touchAction }; }
  var fields = ["m-in", "pw-in"].map(function (id) { return getComputedStyle(document.getElementById(id)).cursor; });
  return { surface: h.getAttribute("data-surface"), lang: h.getAttribute("data-lang"), html: st(h), body: st(b), fields: fields };
})()`;

/** Medalion (#med): prostokąty w układzie sceny 720 (także w oknie 480/960), koło, plakietka, kafle, skuteczna przezroczystość (z przodkami),
 *  stan, i czy to on leży pod środkiem koła. */
const MED = `(function () {
  var m = document.getElementById("med"), st = document.getElementById("stage").getBoundingClientRect(), k = st.width / 720;
  if (!m) return null;
  function box(el) { var r = el.getBoundingClientRect(); return [r.left - st.left, r.top - st.top, r.right - st.left, r.bottom - st.top].map(function (x) { return Math.round(x / k * 10) / 10; }); }
  var face = m.querySelector(".face"), fb = face.getBoundingClientRect(), s = getComputedStyle(m), op = 1;
  for (var n = m; n && n.id !== "stage"; n = n.parentElement) op *= parseFloat(getComputedStyle(n).opacity);
  var hit = document.elementFromPoint(fb.left + fb.width / 2, fb.top + fb.height / 2);
  return { box: box(m), circle: box(face), badge: box(m.querySelector(".mic")), bar: box(document.getElementById("bar")), opacity: Math.round(op * 100) / 100, pe: s.pointerEvents,
    display: s.display, hit: !!(hit && hit.closest && hit.closest("#med")), tiles: Array.prototype.map.call(document.querySelectorAll("#tabs .tab:not(#med)"), box),
    on: m.classList.contains("on"), pet: m.classList.contains("pet"), dim: m.classList.contains("dim"), rec: m.classList.contains("rec"), busy: m.classList.contains("busy"),
    err: m.classList.contains("err"), charge: m.classList.contains("charge"), timer: document.getElementById("med-t").textContent, title: m.title, label: m.getAttribute("aria-label"),
    tab: (document.querySelector(".tab.on") || { dataset: {} }).dataset.tab };
})()`;

/** Sprawdzenia medalionu w jednym widoku: want = 'on' (widoczny, opacity ≥ .9), 'amb' (wygaszacz: przygaszony .3–.5, żywy), 'hidden' (pod kartą
 *  decyzji). Geometria: koło ≥108 px na środku paska (x 360), uniesione nad linią paska (y 632), nie w rogach SAFE×SAFE, cel ≥48 px, kafle ≥6 px obok. */
function medChecks(check, label, g, want) {
  if (!g || g.display === 'none') { check(`#med/${label}: medalion istnieje`, false, JSON.stringify(g)); return; }
  if (want === 'hidden') { check(`#med/${label}: schowany pod kartą decyzji (opacity 0, bez dotyku)`, g.opacity < 0.05 && !g.hit, JSON.stringify(g)); return; }
  const [x0, y0, x1, y1] = g.box, [cx0, cy0, cx1, cy1] = g.circle, d = cx1 - cx0, mid = (cx0 + cx1) / 2;
  const corner = (a0, b0, a1, b1) => (a0 < SAFE || a1 > 720 - SAFE) && (b0 < SAFE || b1 > 720 - SAFE);
  const gap = Math.min(...g.tiles.map((t) => (t[2] <= x0 ? x0 - t[2] : t[0] >= x1 ? t[0] - x1 : -1)));
  // w trakcie nagrania medalion rośnie (1.08), a plakietka ustępuje licznikowi
  const [dMax, yMax] = g.rec ? [128, 718] : [120, 714];
  check(`#med/${label}: koło ${Math.round(d)} px w środku paska (x ${mid}), od y ${cy0} nad linią 632 do ${cy1}, cel ${x1 - x0}×${y1 - y0}, kafle ${gap} px obok`,
    d >= 108 && d <= dMax && Math.abs(mid - 360) <= 1 && cy0 < 632 && cy0 >= 580 && cy1 <= yMax && x1 - x0 >= 48 && y1 - y0 >= 48 && gap >= 6 && !corner(x0, y0, x1, y1)
      && (g.rec || g.badge[2] - g.badge[0] >= 26) && g.badge[0] > mid && g.badge[1] > (cy0 + cy1) / 2 && g.badge[3] <= 716,
    JSON.stringify({ box: g.box, circle: g.circle, badge: g.badge, tiles: g.tiles }));
  const [lo, hi] = want === 'amb' ? [0.3, 0.5] : [0.9, 1];
  check(`#med/${label}: widoczny (opacity ${g.opacity} w [${lo}, ${hi}]), na wierzchu, przyjmuje dotyk`, g.opacity >= lo && g.opacity <= hi && g.hit && g.pe !== 'none', JSON.stringify(g));
}

/** Niezasłanianie: każda lista przewinięta do końca, potem środek każdego widocznego elementu do stuknięcia w bieżącym widoku musi trafiać
 *  w niego samego — nie w pasek (#tabs: grzbiet, kafle, medalion). Zwraca zakryte (selektor @ x,y) i liczbę sprawdzonych. */
const OCCL = `(function () {
  var st = document.getElementById("stage"), sr = st.getBoundingClientRect(), k = sr.width / 720, out = [], n = 0;
  Array.prototype.forEach.call(document.querySelectorAll("#list, #chat, #sl-main, #sl-sub, #pet-bub .bi"), function (el) { el.scrollTop = el.scrollHeight; });
  var sel = "#m-in, #m-send, #pill .pb:not(.mic), #pill .pwb, #pet-bub .bx, #pet-bub .bt, #pet-bub .dv, #pet-c, .srow, .sgb, #list .r[data-id], #list .bt, #list .op, #ovlist, #svline";
  Array.prototype.forEach.call(document.querySelectorAll(sel), function (el) {
    var r = el.getBoundingClientRect();
    if (r.width < 4 || r.height < 4) return;
    for (var p = el; p && p !== st; p = p.parentElement) { var cs = getComputedStyle(p); if (cs.display === "none" || cs.visibility === "hidden" || parseFloat(cs.opacity) < 0.05) return; }
    // tylko to, co jest w widoku: środek wewnątrz przodka, który przycina (lista, czat, Ustawienia, scena)
    var cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    for (var q = el.parentElement; q && q !== document.body; q = q.parentElement) {
      var qs = getComputedStyle(q);
      if (qs.overflowY !== "visible") { var qr = q.getBoundingClientRect(); if (cy < qr.top || cy > qr.bottom || cx < qr.left || cx > qr.right) return; }
    }
    n++;
    var h = document.elementFromPoint(cx, cy);
    if (h && h.closest && h.closest("#tabs")) out.push((el.id ? "#" + el.id : el.className) + " @" + Math.round((cx - sr.left) / k) + "," + Math.round((cy - sr.top) / k));
  });
  return { covered: out, checked: n };
})()`;
// allowEmpty: Master na module bez dymków nie ma nic do stuknięcia — pole i Send nadzorcy są tam schowane
function occlChecks(check, label, o, allowEmpty = false) {
  check(`niezasłanianie/${label}: ${o.checked} elementów do stuknięcia, żaden pod paskiem i medalionem`, o.covered.length === 0 && (o.checked > 0 || allowEmpty), o.covered.slice(0, 4).join(' | '));
}

/** Karta planu (decyzja 19): pytanie Decku zamienia się w plan; karta otwiera się nad tablicą. Okno Maca: „Keep planning” otwiera notatkę
 *  (pole z klawiatury). Moduł (z hostem i bez): tylko Approve, bez „Keep planning” i bez pola, także na liście pod kartą. */
async function planCardFlow(v, { ev, until, check, clickAt, shot }) {
  await ev(`(function () { var t = document.getElementById("task"); if (t) t.remove();
    var a = window.__t3.state.agents.filter(function (x) { return x.id === "p:0:1"; })[0];
    a.request = { id: "t3-plan-1", type: "plan", via: "hook", tool: "ExitPlanMode", summary: "Plan slajdu tytułowego",
      plan: "# Slajd tytułowy\\n1. Jasny układ jako pierwszy\\n2. Ciemny wariant w zapasie\\n3. Sprawdzić wersję na rzutniku" };
    return true; })()`);
  const opened = await until(`!!document.querySelector('#ask.on .dc[data-req="t3-plan-1"]')`, 8000);
  await new Promise((r) => setTimeout(r, 400));
  const pv = await ev(`(function () { function tx(sel) { return Array.prototype.map.call(document.querySelectorAll(sel), function (e) { return e.textContent; }); }
    return { ask: tx('#ask .dc[data-req="t3-plan-1"] .bt'), list: tx('#list .dc[data-req="t3-plan-1"] .bt'), plan: !!document.querySelector('#ask .dc[data-req="t3-plan-1"] .pl h3'),
      fields: document.querySelectorAll('.dc[data-req="t3-plan-1"] textarea, .dc[data-req="t3-plan-1"] input').length }; })()`);
  await shot('plan');
  if (v.expect.surface === 'window') {
    check('okno: karta planu z „Keep planning” i Approve', opened && pv.plan && pv.ask.join('|') === 'Keep planning|Approve', JSON.stringify({ opened, ...pv }));
    await clickAt('#ask [data-dact="fbopen"]');
    const note = await ev(`document.querySelectorAll('#ask .dc[data-req="t3-plan-1"] textarea[data-draft="feedback"]').length`);
    check('okno: „Keep planning” otwiera notatkę do planu (pole z klawiatury Maca)', note === 1, String(note));
    await clickAt('#ask [data-dact="fbclose"]');
  } else {
    check('moduł: karta planu tylko z Approve — bez „Keep planning” i bez pola (nad tablicą i na liście)', opened && pv.plan && pv.ask.join('|') === 'Approve'
      && pv.list.every((t) => t !== 'Keep planning') && pv.fields === 0, JSON.stringify({ opened, ...pv }));
    const fb = await ev(`(function () { var d = document.createElement("span"); d.dataset.dact = "fbopen"; var c = document.querySelector('#ask .dc[data-req="t3-plan-1"]'); c.appendChild(d); d.click(); d.remove();
      return document.querySelectorAll('.dc[data-req="t3-plan-1"] textarea').length; })()`);
    check('moduł: akcja fbopen nie otwiera notatki (bez pola nawet z kodu)', fb === 0, String(fb));
    if (v.expect.surface === 'module') fieldChecks(check, 'plan', await ev(FIELDS));
  }
  await ev(`(function () { var a = window.__t3.state.agents.filter(function (x) { return x.id === "p:0:1"; })[0]; a.request = null; return true; })()`);
}

async function runVariant(cdp, file, v, report) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  const s = (method, params) => cdp.send(method, params, sessionId);
  const ev = async (expression) => {
    const r = await s('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true });
    if (r.exceptionDetails) throw new Error(`eval: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`);
    return r.result.value;
  };
  const until = async (expression, ms = 6000) => { const end = Date.now() + ms; while (Date.now() < end) { if (await ev(expression)) return true; await sleep(100); } return false; };
  const check = (name, ok, detail = '') => report.push({ variant: v.name, name, ok: !!ok, detail });
  const shot = async (label) => {
    if (!shotsDir) return;
    const { data } = await s('Page.captureScreenshot', { format: 'png' });
    writeFileSync(join(shotsDir, `t-int-3-${v.name}-${label}.png`), Buffer.from(data, 'base64'));
  };
  const centre = async (sel) => ev(`(function () { var e = document.querySelector(${JSON.stringify(sel)}); if (!e) return null; var r = e.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; })()`);
  const mouse = (type, x, y, extra = {}) => s('Input.dispatchMouseEvent', { type, x, y, button: 'left', clickCount: 1, ...extra });
  const clickAt = async (sel) => {
    const p = await centre(sel);
    if (!p) return false;
    await mouse('mouseMoved', p.x, p.y, { button: 'none' }); await mouse('mousePressed', p.x, p.y, { buttons: 1 }); await mouse('mouseReleased', p.x, p.y);
    await sleep(350);
    return true;
  };
  // przytrzymanie: wciśnięcie na środku elementu i czekanie (medalion: 220 ms ładowania, potem nagranie); puszczenie osobno
  const hold = async (sel, ms = 450) => {
    const p = await centre(sel);
    if (!p) return null;
    await mouse('mouseMoved', p.x, p.y, { button: 'none' }); await mouse('mousePressed', p.x, p.y, { buttons: 1 });
    await sleep(ms);
    return p;
  };
  const release = async (p, ms = 250) => { await mouse('mouseReleased', p.x, p.y); await sleep(ms); };
  const tools = { ev, until, check, clickAt, centre, mouse, shot, hold, release, s };
  const agentCalls = () => ev(`window.__t3.calls.filter(function (c) { return c.url.indexOf("/api/agents") === 0; }).map(function (c) { return c.url; })`);
  const configCalls = () => ev(`window.__t3.calls.filter(function (c) { return c.url.indexOf("/api/config") === 0; })`);
  try {
    await s('Page.enable'); await s('Runtime.enable');
    await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
    await s('Page.addScriptToEvaluateOnNewDocument', { source: stubSource(v) });
    await s('Page.navigate', { url: file + (v.query ?? '') });
    if (v.flow === 'demourl') { await demoUrlFlow(v, tools); return; }
    if (v.flow === 'nocprojects') { await nocProjectsFlow(v, tools); return; }
    const loaded = await until(`document.readyState === "complete" && !!window.__t3 && window.__t3.calls.some(function (c) { return c.url.indexOf("/api/agents") === 0; })`, 15000);
    check('strona załadowana z dysku, pierwszy odczyt /api/agents', loaded);
    if (!loaded) return;
    await ev(agentsExpr(false));
    await sleep(1800);   // drugi odczyt (co 1,5 s) z agentami + odpowiedź /api/config
    const st = await ev(STYLES);
    const hidden = (x) => x.cursor === 'none' && x.select === 'none' && x.touch === 'none';
    const freed = (x) => x.cursor !== 'none' && x.select !== 'none' && x.touch !== 'none';
    check(`html[data-surface] = ${v.expect.surface ?? 'brak'}`, st.surface === v.expect.surface, `jest: ${st.surface}`);
    check(`język strony (html[data-lang]) = ${v.expect.lang}`, st.lang === v.expect.lang, `jest: ${st.lang}`);
    if (v.expect.surface === 'window') {
      check('W8: html i body bez cursor/user-select/touch-action: none', freed(st.html) && freed(st.body), JSON.stringify({ html: st.html, body: st.body }));
      check('W8: pola #m-in i #pw-in z widocznym kursorem', st.fields.every((c) => c !== 'none'), st.fields.join(','));
    } else {
      check('moduł jak dziś: html i body z cursor/user-select/touch-action: none', hidden(st.html) && hidden(st.body), JSON.stringify({ html: st.html, body: st.body }));
      check('moduł jak dziś: pola bez kursora', st.fields.every((c) => c === 'none'), st.fields.join(','));
    }
    const calls = await agentCalls();
    const monitor = calls.length > 0 && calls.every((u) => u === '/api/agents?monitor=1');
    const plain = calls.length > 0 && calls.every((u) => u === '/api/agents');
    if (v.expect.monitor) check(`W11: każdy odczyt /api/agents?monitor=1 (${calls.length})`, monitor, calls.slice(0, 3).join(' '));
    else check(`bez hosta: odczyt /api/agents bez monitor=1 (${calls.length})`, plain, calls.slice(0, 3).join(' '));
    const cfg = await configCalls();
    if (v.expect.config) check('zapas języka: jedno GET /api/config z X-MC-Dock: 1', cfg.length === 1 && cfg[0].method === 'GET' && cfg[0].dock === '1', JSON.stringify(cfg));
    else check('język od hosta: bez GET /api/config', cfg.length === 0, JSON.stringify(cfg));
    if (v.quick) return;
    if (v.flow === 'voice') { await voiceFlow(tools); return; }
    if (v.flow === 'ambient' || v.flow === 'ambmod') { await ambientFlow(v, tools); return; }
    if (v.flow === 'med') { await medFlow(v, tools); return; }
    if (v.flow === 'medweb') { await medWebFlow(tools); return; }
    if (v.flow === 'demo') { await demoFlow(v, tools); return; }
    if (v.flow === 'nocspawn') { await nocSpawnFlow(v, tools); return; }
    if (v.flow === 'nocinterrupt') { await nocInterruptFlow(v, tools); return; }
    if (v.flow === 'nocold') { await nocOldFlow(v, tools); return; }

    // widoki: ekran domowy, lista, Master, Ustawienia (stopka z wersją aplikacji); na module rogi i czcionka w każdym
    const scans = [];
    const scan = async (label) => {
      await shot(label); if (v.expect.surface === 'module') { scans.push([label, await ev(SCAN)]); fieldChecks(check, label, await ev(FIELDS)); }
      medChecks(check, label, await ev(MED), 'on'); occlChecks(check, label, await ev(OCCL), v.expect.surface !== 'window' && label === 'master');
    };
    await scan('home');
    if (await clickAt('#ovlist')) await scan('list');
    await clickAt('.tab[data-tab="master"]'); await scan('master');
    // WP1-F2: host bez pól głosu (WP2-08) = brak możliwości → mikrofon wygaszony z powodem no-engine; bez hosta stary tor (whisper) bez title
    const mic = await ev(`(function () { var m = document.getElementById("med"); return { dim: m.classList.contains("dim"), title: m.title, chat: getComputedStyle(document.getElementById("m-mic")).display }; })()`);
    if (v.mo) check(`medalion: host bez __mo.voice → plakietka wygaszona z powodem („${v.expect.noEngine}”)`, mic.dim && mic.title === v.expect.noEngine, JSON.stringify(mic));
    else check('medalion bez hosta: plakietka wygaszona (brak whispera w demonie), bez title', mic.dim && mic.title === '', JSON.stringify(mic));
    check('Master: jeden mikrofon na ekranie (#m-mic schowany, mówi medalion)', mic.chat === 'none', mic.chat);
    // bąbel peta w najwyższej postaci (długi tekst) kończy się nad grzbietem paska
    const bub = await ev(`(function () { var p = document.getElementById("pet"), b = document.getElementById("pet-bub"), bi = document.getElementById("pet-bi"), m = document.getElementById("master");
      var was = [m.className, p.className, b.className, bi.innerHTML]; m.classList.add("pet"); p.classList.add("talk"); b.classList.add("on");
      bi.innerHTML = '<div class="you">' + new Array(400).join("słowo ") + '</div>';
      var st = document.getElementById("stage").getBoundingClientRect(), k = st.width / 720, r = b.getBoundingClientRect();
      var out = { top: Math.round((r.top - st.top) / k), bottom: Math.round((r.bottom - st.top) / k) };
      m.className = was[0]; p.className = was[1]; b.className = was[2]; bi.innerHTML = was[3]; return out; })()`);
    check(`bąbel peta (najdłuższy): y ${bub.top}–${bub.bottom}, kończy się nad grzbietem paska (≤ 588)`, bub.bottom <= 588 && bub.bottom > 400, JSON.stringify(bub));
    await clickAt('.tab[data-tab="settings"]'); await scan('settings');
    const foot = await ev(`(document.querySelector("#sl-main .sfoot:last-child") || {}).textContent || ""`);
    if (v.mo) check(`stopka Ustawień z __mo.build („moduleONE ${BUILD}”)`, foot.includes(`moduleONE ${BUILD}`), foot);
    else check('stopka Ustawień bez wersji aplikacji (brak hosta)', !foot.includes('moduleONE'), foot);
    await clickAt('.tab[data-tab="agents"]');

    if (v.launcher) {
      // askPump: atrapa launchera WP1-F3 (#task.on, pod #ask), potem pytanie; 2 min trzymania, baner, stuknięcie → karta
      await ev(`(function () { var t = document.createElement("div"); t.id = "task"; t.className = "on";
        t.style.cssText = "position:absolute;left:0;top:0;width:720px;height:720px;z-index:5;background:var(--stage)";
        t.innerHTML = '<textarea id="t3-draft" style="position:absolute;left:40px;top:200px;width:640px;height:160px">szkic zadania</textarea>';
        document.getElementById("stage").appendChild(t); return true; })()`);
      await sleep(1300);   // askPump (co 1 s) widzi otwarcie launchera
      const before = (await agentCalls()).length;
      await ev(agentsExpr(true));
      await sleep(3200);   // odczyt z pytaniem + kilka przebiegów askPump
      const heldNow = await ev(`({ ask: document.getElementById("ask").classList.contains("on"), ban: document.getElementById("askban").classList.contains("on"),
        row: !!document.querySelector('.r[data-id="p:0:1"]') })`);
      heldNow.reads = (await agentCalls()).length - before;
      check('askPump: otwarty launcher trzyma kartę (pytanie dotarło; bez karty i bez banera przed 2 min)', heldNow.reads >= 1 && heldNow.row && !heldNow.ask && !heldNow.ban, JSON.stringify(heldNow));
      await ev(`window.__t3.skip(121000), true`);
      const ban = await until(`document.getElementById("askban").classList.contains("on")`, 4000);
      const banText = await ev(`document.getElementById("askban-t").textContent`);
      check('askPump: po 2 min bez wejścia baner nad launcherem', ban, banText);
      check(`baner przez tr("ask.waiting") w języku ${v.expect.lang}`, banText === v.expect.banner, `jest: „${banText}”`);
      const stillClosed = await ev(`!document.getElementById("ask").classList.contains("on")`);
      check('baner nie otwiera karty sam', stillClosed);
      if (v.expect.surface === 'module') { scans.push(['banner', await ev(SCAN)]); fieldChecks(check, 'banner', await ev(FIELDS)); }
      await shot('banner');
      await clickAt('#askban');
      const opened = await until(`document.getElementById("ask").classList.contains("on")`, 2000);
      const after = await ev(`({ ban: document.getElementById("askban").classList.contains("on"), task: !!document.querySelector("#task.on"), draft: (document.getElementById("t3-draft") || {}).value })`);
      check('stuknięcie w baner otwiera kartę; launcher i szkic zostają', opened && !after.ban && after.task && after.draft === 'szkic zadania', JSON.stringify(after));
    } else {
      // bez launchera: karta otwiera się od razu, jak dziś
      await ev(agentsExpr(true));
      const opened = await until(`document.getElementById("ask").classList.contains("on")`, 5000);
      check('bez launchera: karta pytania otwiera się od razu (jak dziś)', opened);
      const ban = await ev(`document.getElementById("askban").classList.contains("on")`);
      check('bez launchera: bez banera', !ban);
    }
    await shot('ask');
    if (v.expect.surface === 'module') { scans.push(['ask', await ev(SCAN)]); fieldChecks(check, 'ask', await ev(FIELDS)); }
    await sleep(400);   // the card fades the bar out (.35 s)
    medChecks(check, 'ask', await ev(MED), 'hidden');

    // zaznaczanie myszą tekstu pytania w karcie: okno — tak, moduł — nie
    const box = await ev(`(function () { var e = document.querySelector("#ask .dc .dq"); if (!e) return null; var r = e.getBoundingClientRect(); return { l: r.left, r: r.right, y: r.top + Math.min(r.height / 2, 14) }; })()`);
    if (box) {
      await ev(`window.getSelection().removeAllRanges(), true`);
      await mouse('mouseMoved', box.l + 4, box.y, { button: 'none' });
      await mouse('mousePressed', box.l + 4, box.y, { buttons: 1 });
      for (let k = 1; k <= 6; k++) await mouse('mouseMoved', box.l + 4 + (box.r - box.l - 8) * k / 6, box.y, { buttons: 1 });
      await mouse('mouseReleased', box.r - 4, box.y);
      const sel = await ev(`String(window.getSelection())`);
      if (v.expect.surface === 'window') check('W8: tekst w karcie zaznacza się myszą', sel.trim().length >= 5, `„${sel.slice(0, 40)}”`);
      else check('moduł: tekst w karcie nie zaznacza się', sel.trim() === '', `„${sel.slice(0, 40)}”`);
      // karta pytania: okno ma klawiaturę (pole odpowiedzi), moduł nie (opcje albo przycisk głosu)
      const fields = await ev(`document.querySelectorAll("#ask .dc input, #ask .dc textarea").length`);
      if (v.expect.surface === 'window') check('okno: karta pytania z polem odpowiedzi (klawiatura Maca)', fields === 1, String(fields));
      else check('moduł: karta pytania bez pola tekstowego, z przyciskiem głosu', fields === 0 && !!(await ev(`!!document.querySelector("#ask .dc .amic.avb")`)), String(fields));
      if (v.expect.surface === 'module') {
        // bez szerokiego pomarańczowego paska — głos to Glauka (albo okrągły mikrofon bez arkusza peta),
        // przycisk bez tła i obwódki, cel ≥48 px; bez arkusza (tu: brak petów) okrągły mikrofon 52 px i linia „Przytrzymaj i odpowiedz głosem”
        const vb = await ev(VOICE_ROW);
        check('moduł: odpowiedź głosem bez paska — bez tła i obwódki, cel ≥48 px, bez arkusza okrągły mikrofon 52 px, Glauka odstawiona (#perch poza kartą)',
          !!vb && vb.bg === 'rgba(0, 0, 0, 0)' && vb.bw === '0px' && vb.h >= 48 && vb.w >= 48 && vb.mic === 52 && !vb.owl && !vb.perchIn && ['Przytrzymaj i odpowiedz głosem', 'Hold to answer by voice'].includes(vb.lb), JSON.stringify(vb));
      }
      const fieldCursor = await ev(`(function () { var f = document.querySelector("#ask .dc textarea, #ask .dc input"); return f ? getComputedStyle(f).cursor : null; })()`);
      if (fieldCursor != null) {
        if (v.expect.surface === 'window') check('W8: pole odpowiedzi w karcie z widocznym kursorem', fieldCursor !== 'none', fieldCursor);
        else check('moduł: pole odpowiedzi bez kursora (jak dziś)', fieldCursor === 'none', fieldCursor);
      }
    } else check('karta pytania ma tekst pytania (.dq)', false);

    if (v.expect.surface === 'module') {
      for (const [label, r] of scans) {
        check(`moduł/${label}: brak tekstu w rogach ${SAFE}×${SAFE} px (${r.texts} węzłów)`, r.corner.length === 0, r.corner.slice(0, 4).join(' | '));
        check(`moduł/${label}: czcionka ≥${MIN_FONT} px (funkcje ≥${MIN_FUNC})`, r.small.length === 0, r.small.slice(0, 4).join(' | '));
      }
    }
    if (v.expect.surface === 'window') {
      // okno Maca 480 i 960: cała scena widoczna i przeskalowana (fit() na viewporcie; pageZoom liczy host, D3 §3.3)
      for (const size of [480, 960]) {
        await s('Emulation.setDeviceMetricsOverride', { width: size, height: size, deviceScaleFactor: 1, mobile: false });
        await sleep(400);
        const r = await ev(`(function () { var r = document.getElementById("stage").getBoundingClientRect(); return { l: r.left, t: r.top, w: r.width, h: r.height }; })()`);
        check(`okno ${size}: scena ${size}×${size} bez ucięcia`, Math.abs(r.l) < 1 && Math.abs(r.t) < 1 && Math.abs(r.w - size) < 1 && Math.abs(r.h - size) < 1, JSON.stringify(r));
        const fg = await ev(MED), k = size / 720;
        check(`okno ${size}: medalion w skali (cel ${Math.round((fg.box[2] - fg.box[0]) * k)}×${Math.round((fg.box[3] - fg.box[1]) * k)} pt, koło ${Math.round((fg.circle[2] - fg.circle[0]) * k)} pt), w środku paska`,
          Math.abs((fg.circle[0] + fg.circle[2]) / 2 - 360) <= 1 && fg.circle[3] <= 716 && (fg.circle[2] - fg.circle[0]) * k >= 72, JSON.stringify(fg.circle));
        await shot(`okno-${size}`);
      }
    }
    await planCardFlow(v, tools);
    const posted = await ev(`window.__t3.posted.length`);
    check('strona nie wysyła nic do hosta bez gestu (webkit.messageHandlers.ekranik)', posted === 0, `wiadomości: ${posted}`);
    check('strona nie woła getUserMedia', (await ev(`window.__t3.gum()`)) === 0);
  } finally {
    await cdp.send('Target.closeTarget', { targetId }).catch(() => {});
  }
}

/** WP1-F2 · głos przy hoście w oknie Maca (spec D1 v2 §3.4, §7.7, §11): host zaczyna bez silnika (mic-denied), potem __moCaps. */
const MIC_DENIED = 'Włącz mikrofon dla moduleONE: Ustawienia systemowe → Prywatność i ochrona → Mikrofon.';
const MODEL_MISSING = 'Pobierz model mowy (moduleONE → Stan).';
async function voiceFlow({ ev, until, check, clickAt, hold, release }) {
  const posted = () => ev(`window.__t3.posted`);
  const voice = (e) => ev(`window.__moVoice(${JSON.stringify(e)}), true`);
  const micState = () => ev(`(function () { var m = document.getElementById("med"); return { dim: m.classList.contains("dim"), rec: m.classList.contains("rec"),
    busy: m.classList.contains("busy"), title: m.title, cap: document.getElementById("m-cap").textContent, input: document.getElementById("m-in").value,
    toast: document.getElementById("toast").textContent, timer: document.getElementById("med-t").textContent, tab: (document.querySelector(".tab.on") || { dataset: {} }).dataset.tab }; })()`);
  await clickAt('.tab[data-tab="master"]');
  let m = await micState();
  check('głos: krótkie stuknięcie medalionu = zakładka Master; host bez silnika (voice:false, mic-denied) → plakietka wygaszona, powód w title', m.tab === 'master' && m.dim && m.title === MIC_DENIED, JSON.stringify(m));
  let p = await hold('#med'); await release(p);
  m = await micState();
  let msgs = await posted();
  check('głos: przytrzymanie wygaszonego medalionu pokazuje powód, nic nie idzie do hosta', m.toast === MIC_DENIED && msgs.length === 0, JSON.stringify({ toast: m.toast, msgs }));
  // zdolności z hosta: śmieci bez wyjątku i bez zmiany; pole voice obecne, ale nie true = brak; potem voice:true
  const thrown = await ev(`(function () { var n = 0; [null, "x", 5, [], { voiceInfo: "zle" }, { shot: "tak" }, { voice: "true" }].forEach(function (e) {
    try { window.__moCaps(e); } catch (err) { n++; } }); [null, "x", {}, { rid: 5 }, { rid: "abc", state: "text", text: "x" }].forEach(function (e) {
    try { window.__moVoice(e); } catch (err) { n++; } }); return n; })()`);
  m = await micState();
  check('głos: __moCaps/__moVoice ze śmieciami bez wyjątku, mikrofon dalej wygaszony', thrown === 0 && m.dim, JSON.stringify({ thrown, m }));
  await ev(`window.__moCaps({ voice: true, voiceInfo: { backend: "auto", engine: "dictation", reason: null, maxMs: 60000, partial: true } }), true`);
  m = await micState();
  check('głos: __moCaps({voice:true}) → mikrofon aktywny, bez title', !m.dim && m.title === '', JSON.stringify(m));
  // przytrzymanie: start po 220 ms → (nagranie) → puszczenie: stop; ten sam rid
  p = await hold('#med'); await until(`window.__t3.posted.length >= 1`, 2000);
  msgs = await posted();
  const s1 = msgs[0] || {};
  check('głos: przytrzymanie → {voice:"start", rid, which:"chat", lang:"pl-PL", context:[]} do handlera ekranik',
    msgs.length === 1 && s1.voice === 'start' && /^[a-z0-9]{8,32}$/.test(s1.rid ?? '') && s1.which === 'chat' && s1.lang === 'pl-PL' && Array.isArray(s1.context) && s1.context.length === 0,
    JSON.stringify(msgs));
  m = await micState();
  check('głos: w trakcie nagrania medalion .rec z licznikiem (plakietka i pole czatu)', m.rec && /Listening… 0:0\d/.test(m.cap) && /^0:0\d$/.test(m.timer), JSON.stringify(m));
  await sleep(300); await release(p, 200);
  msgs = await posted();
  check('głos: puszczenie → {voice:"stop", rid} z tym samym rid', msgs.length === 2 && msgs[1].voice === 'stop' && msgs[1].rid === s1.rid, JSON.stringify(msgs));
  m = await micState();
  check('głos: po stop medalion .busy do wyniku hosta', m.busy && !m.rec, JSON.stringify(m));
  await voice({ rid: 'obcyrid000', which: 'chat', state: 'text', text: 'obcy tekst' });
  await voice({ rid: s1.rid, which: 'chat', state: 'busy' });
  await voice({ rid: s1.rid, which: 'chat', state: 'text', text: '  Sprawdź build  ' });
  m = await micState();
  check('głos: __moVoice text z własnym rid → tekst w #m-in (obcy rid pominięty), mikrofon spoczynkowy', m.input === 'Sprawdź build' && !m.busy && !m.rec, JSON.stringify(m));
  await voice({ rid: s1.rid, which: 'chat', state: 'text', text: 'drugi raz' });
  check('głos: drugi wynik tego samego nagrania pominięty', (await micState()).input === 'Sprawdź build');
  await ev(`(function () { var i = document.getElementById("m-in"); i.value = ""; i.blur(); return true; })()`);
  // przytrzymanie: krótkie stuknięcie nie nagrywa (tylko zakładka)
  await clickAt('#med');
  m = await micState();
  check('głos: krótkie stuknięcie medalionu (tryb Przytrzymaj) — bez nagrania, nic do hosta', (await posted()).length === 2 && !m.rec && m.tab === 'master', JSON.stringify(m));
  // tryb „Stuknij” (Ustawienia › Master tab, lokalnie): krótkie stuknięcie = zatrzask; błąd hosta → komunikat z tr(), nagranie zamknięte
  await clickAt('.tab[data-tab="settings"]');
  const seg = await ev(`(function () { var b = document.querySelector('[data-set="medmode"][data-v="tap"]'); return b ? b.closest(".srow").textContent : null; })()`);
  check('głos: Ustawienia → „Mówienie do Mastera: Przytrzymaj | Stuknij”, domyślnie Przytrzymaj', seg === 'Mówienie do MasteraPrzytrzymajStuknij'
    && (await ev(`!!document.querySelector('[data-set="medmode"][data-v="hold"].on')`)), String(seg));
  const c0 = await ev(`window.__t3.calls.length`);
  await clickAt('[data-set="medmode"][data-v="tap"]');
  const mode = await ev(`({ ls: localStorage.getItem("mc-dock-med-mode"), on: !!document.querySelector('[data-set="medmode"][data-v="tap"].on'), posts: window.__t3.calls.slice(${c0}).filter(function (c) { return c.method === "POST"; }).length,
    label: document.getElementById("med").getAttribute("aria-label") })`);
  check('głos: „Stuknij” zapisane lokalnie (bez POST), etykieta medalionu „… · Stuknij, by mówić”', mode.ls === 'tap' && mode.on && mode.posts === 0 && mode.label === 'Supervisor · Stuknij, by mówić', JSON.stringify(mode));
  await clickAt('#med');
  msgs = await posted();
  const s2 = msgs[2] || {};
  check('głos/Stuknij: stuknięcie z Ustawień → Master i nowe start z innym rid (zatrzask, bez stop)', msgs.length === 3 && s2.voice === 'start' && s2.rid !== s1.rid && (await micState()).rec && (await micState()).tab === 'master', JSON.stringify(msgs.slice(2)));
  await voice({ rid: s2.rid, which: 'chat', state: 'error', error: 'nothing-heard' });
  m = await micState();
  check('głos: błąd nothing-heard → „Nic nie usłyszałem.”, czerwone mignięcie, mikrofon spoczynkowy', m.toast === 'Nic nie usłyszałem.' && !m.rec && !m.busy && (await ev(`document.getElementById("med").classList.contains("err")`)), JSON.stringify(m));
  await clickAt('#med');
  msgs = await posted();
  const s3 = msgs[3] || {};
  await ev(`document.getElementById("toast").textContent = "t3", true`);
  await voice({ rid: s3.rid, state: 'error', error: 'no-gesture' });
  m = await micState();
  check('głos: odmowa mostu (no-gesture) bez komunikatu, nagranie zamknięte', s3.voice === 'start' && m.toast === 't3' && !m.rec, JSON.stringify({ s3, m }));
  // zmiana zakładki w trakcie nagrania → cancel z rid, późny wynik bez skutku
  await clickAt('#med');
  msgs = await posted();
  const s4 = msgs[4] || {};
  await clickAt('.tab[data-tab="agents"]');
  msgs = await posted();
  check('głos: zmiana zakładki w trakcie → {voice:"cancel", rid}', msgs.length === 6 && msgs[5].voice === 'cancel' && msgs[5].rid === s4.rid, JSON.stringify(msgs.slice(4)));
  await voice({ rid: s4.rid, state: 'text', text: 'po anulowaniu' });
  check('głos: wynik po anulowaniu pominięty', (await ev(`document.getElementById("m-in").value`)) === '');
  await ev(`localStorage.removeItem("mc-dock-med-mode"), true`);
  // karta pytania: mikrofon karty (which:"ask"), wynik do pola tej karty; __moCaps wygasza też mikrofon karty
  await ev(agentsExpr(true));
  const opened = await until(`document.getElementById("ask").classList.contains("on")`, 5000);
  const amic = () => ev(`(function () { var m = document.querySelector("#ask .amic"); return m ? { dim: m.classList.contains("dim"), title: m.title } : null; })()`);
  let a = await amic();
  check('głos: karta pytania z aktywnym mikrofonem', opened && a && !a.dim && a.title === '', JSON.stringify(a));
  await sleep(400);
  const fh = await ev(MED);
  check('głos: pod kartą medalion schowany (mówi mikrofon karty)', fh.opacity < 0.05 && !fh.hit, JSON.stringify({ opacity: fh.opacity, hit: fh.hit }));
  await clickAt('#ask .amic');
  msgs = await posted();
  const s5 = msgs[msgs.length - 1] || {};
  check('głos: mikrofon karty → start z which:"ask"', msgs.length === 7 && s5.voice === 'start' && s5.which === 'ask', JSON.stringify(s5));
  await voice({ rid: s5.rid, which: 'ask', state: 'text', text: 'Jasny' });
  const draft = await ev(`(document.querySelector("#ask .dc [data-draft]") || {}).value || ""`);
  check('głos: wynik z karty w polu odpowiedzi tej karty', draft === 'Jasny', `„${draft}”`);
  await ev(`window.__moCaps({ voice: false, voiceInfo: { reason: "model-missing" } }), true`);
  a = await amic();
  check('głos: __moCaps(voice:false, model-missing) wygasza mikrofon karty z powodem', a && a.dim && a.title === MODEL_MISSING, JSON.stringify(a));
  check('głos: strona nie woła getUserMedia przy hoście', (await ev(`window.__t3.gum()`)) === 0);
}

/** WP1-F2 · ambient (K0-29b): okno Maca bez wygaszacza, dopóki nie włączy się go w tym oknie (bez POST); moduł jak dziś. */
async function ambientFlow(v, t) {
  const { ev, check, clickAt } = t;
  const amb = () => ev(`document.getElementById("stage").classList.contains("ambient")`);
  const row = () => ev(`(function () { var r = document.querySelector('[data-set="ambwin"]'); if (!r) return null; r.scrollIntoView({ block: "center" });
    return { text: r.textContent, on: !!r.querySelector(".sw.on") }; })()`);
  await clickAt('.tab[data-tab="settings"]');
  let r = await row();
  if (v.flow === 'ambmod') {
    check('ambient/moduł: w Ustawieniach bez przełącznika okna', r === null, JSON.stringify(r));
    await clickAt('.tab[data-tab="agents"]');
    await ev(`window.__t3.skip(1900000), true`); await sleep(1600);
    check('ambient/moduł: po „Ambient after” (30 min) bez dotyku wygaszacz jak dziś', await amb());
    await medAmbientDim(v, t, amb);
    return;
  }
  check('ambient/okno: wiersz „Ambient w tym oknie” w Ustawieniach, wyłączony', r && r.text.includes('Ambient w tym oknie') && !r.on, JSON.stringify(r));
  await clickAt('.tab[data-tab="agents"]');
  await ev(`window.__t3.skip(1900000), true`); await sleep(1600);
  check('ambient/okno: 31 min bez dotyku — bez wygaszacza (domyślnie wyłączony)', !(await amb()));
  await clickAt('.tab[data-tab="settings"]');
  await row();
  const before = await ev(`window.__t3.calls.length`);
  await clickAt('[data-set="ambwin"]');
  const after = await ev(`({ ls: localStorage.getItem("mc-dock-ambient:window"), shared: localStorage.getItem("mc-dock-ambient-after"),
    posts: window.__t3.calls.slice(${before}).filter(function (c) { return c.method === "POST"; }).map(function (c) { return c.url; }), on: !!document.querySelector('[data-set="ambwin"] .sw.on') })`);
  check('ambient/okno: przełącznik zapisuje tylko lokalnie (bez POST, „Ambient after” nietknięte)', after.ls === '1' && after.on && after.posts.length === 0 && after.shared === null, JSON.stringify(after));
  await clickAt('.tab[data-tab="agents"]');
  await ev(`window.__t3.skip(1900000), true`); await sleep(1600);
  check('ambient/okno: po włączeniu w tym oknie wygaszacz po „Ambient after”', await amb());
  await medAmbientDim(v, t, amb);
  await ev(`localStorage.removeItem("mc-dock-ambient:window"), true`);
}

/** W wygaszaczu host bez głosu: medalion przygaszony (.45) z wygaszoną plakietką; przytrzymanie budzi tablicę do Mastera i mówi dlaczego, nic do hosta. */
async function medAmbientDim(v, { ev, check, shot, hold, release }, amb) {
  await sleep(400);
  const g = await ev(MED);
  medChecks(check, 'ambient-wygaszony', g, 'amb');
  check('#med/ambient-wygaszony: plakietka wygaszona, etykieta „Supervisor · Przytrzymaj, by mówić”', g.dim && g.label === 'Supervisor · Przytrzymaj, by mówić', JSON.stringify({ dim: g.dim, label: g.label }));
  await shot('med-ambient-wygaszony');
  const p = await hold('#med'); await release(p);
  const after = await ev(`({ toast: document.getElementById("toast").textContent, posted: window.__t3.posted.length, tab: document.querySelector(".tab.on").dataset.tab })`);
  check('#med/ambient-wygaszony: przytrzymanie budzi tablicę do Mastera i pokazuje powód, nic do hosta', !(await amb()) && after.tab === 'master' && after.toast === 'Rozpoznawanie mowy jest niedostępne na tym Macu.' && after.posted === 0, JSON.stringify(after));
}

/** Medalion przy hoście z głosem (moduł i okno): start w wygaszaczu (?ambient=1). */
const VOICE_ON = { backend: 'auto', engine: 'dictation', reason: null, maxMs: 60000, partial: true };
async function medFlow(v, { ev, until, check, clickAt, mouse, shot, hold, release, s }) {
  const pl = v.expect.lang === 'pl';
  const posted = () => ev(`window.__t3.posted`);
  const med = () => ev(MED);
  const view = () => ev(`(function () { var st = document.getElementById("stage"), t = document.getElementById("toast"), m = document.getElementById("med"); return { ambient: st.classList.contains("ambient"),
    home: st.classList.contains("overview"), tab: (document.querySelector(".tab.on") || { dataset: {} }).dataset.tab, input: document.getElementById("m-in").value,
    cap: document.getElementById("m-cap").textContent, toast: t.textContent, pet: document.getElementById("master").classList.contains("pet"), sent: m.classList.contains("sent") }; })()`);
  const say = (e) => ev(`window.__moVoice(${JSON.stringify(e)}), true`);
  // the take starts 220 ms into the hold, on the page's timer: under load give it a moment more than the hold itself
  const started = (n) => until(`window.__t3.posted.length >= ${n}`, 2000);
  const views = async (label) => { medChecks(check, label, await med(), 'on'); occlChecks(check, label, await ev(OCCL), v.expect.surface !== 'window' && /master/.test(label)); await shot(`zwykly-${label}`); };
  // okno Maca 480: ta sama scena w skali, medalion w środku paska (zrzut)
  const win480 = async (label) => {
    if (v.expect.surface !== 'window') return;
    await s('Emulation.setDeviceMetricsOverride', { width: 480, height: 480, deviceScaleFactor: 1, mobile: false });
    await sleep(400);
    const g4 = await med();
    check(`#med/okno 480 (${label}): koło ${Math.round((g4.circle[2] - g4.circle[0]) * 480 / 720)} pt w środku paska, na wierzchu`, Math.abs((g4.circle[0] + g4.circle[2]) / 2 - 360) <= 1 && g4.hit, JSON.stringify(g4.circle));
    await shot(`okno-480-${label}`);
    await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
    await sleep(300);
  };
  check('med: start w wygaszaczu (?ambient=1)', await until(`document.getElementById("stage").classList.contains("ambient")`, 5000));
  await sleep(500);
  let g = await med();
  medChecks(check, 'ambient', g, 'amb');
  check('#med/ambient: żywy (głos jest) — plakietka nie wygaszona, bez title, etykieta „Supervisor · Przytrzymaj, by mówić”', !g.dim && g.title === '' && g.label === (pl ? 'Supervisor · Przytrzymaj, by mówić' : 'Supervisor · Hold to talk'), JSON.stringify({ dim: g.dim, title: g.title, label: g.label }));
  await shot('ambient');
  // przytrzymanie w wygaszaczu: budzi prosto do Mastera, 220 ms ładowania (pierścień), potem nagrywa
  let p = await hold('#med', 90);
  g = await med();
  let msgs = await posted();
  check('#med/ambient: pierwsze ~220 ms przytrzymania — pierścień ładowania (.charge), jeszcze bez start', g.charge && !g.rec && msgs.length === 0, JSON.stringify({ charge: g.charge, msgs }));
  await sleep(380); await started(1);
  let vw = await view();
  msgs = await posted();
  const s1 = msgs[0] || {};
  check('#med/ambient: przytrzymanie budzi do Mastera i wysyła {voice:"start", rid, which:"chat", lang}', !vw.ambient && vw.tab === 'master' && msgs.length === 1 && s1.voice === 'start'
    && /^[a-z0-9]{8,32}$/.test(s1.rid ?? '') && s1.which === 'chat' && s1.lang === (pl ? 'pl-PL' : 'en-US'), JSON.stringify({ vw, msgs }));
  g = await med();
  check('#med: nagrywa — .rec (rośnie, pierścienie), licznik na plakietce i w polu czatu', g.rec && !g.busy && !g.charge && /^0:0\d$/.test(g.timer) && /Listening… 0:0\d/.test(vw.cap), JSON.stringify({ g, cap: vw.cap }));
  medChecks(check, 'nagrywa', g, 'on');
  await sleep(450); await shot('mowi-1');
  await sleep(300); await shot('mowi-2');
  await sleep(300); await shot('mowi-3');
  await release(p, 90);
  msgs = await posted(); g = await med(); vw = await view();
  check('#med: puszczenie → {voice:"stop"} z tym samym rid, potem .busy i „wysłane” (.sent: pierścień zwija się do środka)', msgs.length === 2 && msgs[1].voice === 'stop' && msgs[1].rid === s1.rid && g.busy && !g.rec && vw.sent,
    JSON.stringify({ msgs, busy: g.busy, sent: vw.sent }));
  await shot('wyslane');
  await sleep(700); await shot('rozpoznaje');
  await say({ rid: s1.rid, which: 'chat', state: 'text', text: 'Sprawdź build' });
  vw = await view(); g = await med();
  if (v.expect.surface === 'window') check('#med: wynik hosta w polu czatu, medalion spoczynkowy', vw.input === 'Sprawdź build' && !g.busy && !g.rec, JSON.stringify({ input: vw.input, g }));
  else {
    // moduł bez pola: wynik idzie od razu do nadzorcy — dymek „you” z tekstem albo komunikat, że planner niedostępny
    const sent = await ev(`(function () { var own = Array.prototype.some.call(document.querySelectorAll("#chat .mb.own .mt"), function (e) { return e.textContent === "Sprawdź build"; });
      return { own: own, toast: document.getElementById("toast").textContent }; })()`);
    check('#med: wynik hosta na module idzie od razu do nadzorcy (dymek albo powód), pole puste, medalion spoczynkowy', vw.input === '' && (sent.own || /planner|Obsidian/.test(sent.toast)) && !g.busy && !g.rec, JSON.stringify({ input: vw.input, sent, g }));
  }
  await ev(`(function () { var i = document.getElementById("m-in"); i.value = ""; i.blur(); return true; })()`);
  // każdy widok: ten sam medalion w tym samym miejscu, nic do stuknięcia pod paskiem
  await clickAt('.tab[data-tab="agents"]');
  vw = await view();
  check('#med/home: ekran główny', vw.home, JSON.stringify(vw));
  await views('home');
  await clickAt('#ovlist'); await views('lista');
  const n0 = (await posted()).length;
  await clickAt('#med');
  vw = await view(); g = await med();
  check('#med: krótkie stuknięcie = zakładka Master (świecąca obwódka), bez nagrania i nic do hosta', vw.tab === 'master' && g.on && !g.rec && (await posted()).length === n0, JSON.stringify({ tab: vw.tab, on: g.on, rec: g.rec }));
  await views('master');
  await win480('master');
  await clickAt('.tab[data-tab="settings"]'); await views('ustawienia');
  // z Ustawień: przytrzymanie — najpierw Master, potem start; puszczenie = stop
  p = await hold('#med'); await started(3);
  vw = await view(); msgs = await posted();
  const s2 = msgs[2] || {};
  check('#med/ustawienia: przytrzymanie przełącza na Master i wysyła start (which:"chat")', vw.tab === 'master' && msgs.length === 3 && s2.voice === 'start' && s2.which === 'chat' && s2.rid !== s1.rid, JSON.stringify({ tab: vw.tab, msgs: msgs.slice(2) }));
  await release(p);
  msgs = await posted();
  check('#med: puszczenie po przytrzymaniu → stop z tym samym rid', msgs.length === 4 && msgs[3].voice === 'stop' && msgs[3].rid === s2.rid, JSON.stringify(msgs.slice(3)));
  await say({ rid: s2.rid, state: 'error', error: 'nothing-heard' });
  g = await med();
  check('#med: błąd hosta → czerwone mignięcie (.err) i komunikat', g.err && (await view()).toast === (pl ? 'Nic nie usłyszałem.' : "I didn't hear anything."), JSON.stringify(g));
  await sleep(200); await shot('blad');
  // zjechanie palcem daleko od medalionu = anuluj
  p = await hold('#med'); await started(5);
  msgs = await posted();
  const s3 = msgs[4] || {};
  await mouse('mouseMoved', p.x, p.y - 140 * (await ev(`document.getElementById("stage").getBoundingClientRect().width / 720`)), { buttons: 1 });
  await sleep(150);
  await release(p);
  msgs = await posted(); g = await med();
  check('#med: zjechanie palcem daleko → {voice:"cancel", rid}, bez stop, medalion spoczynkowy', s3.voice === 'start' && msgs.length === 6 && msgs[5].voice === 'cancel' && msgs[5].rid === s3.rid && !g.rec && !g.busy, JSON.stringify(msgs.slice(4)));
  // zwierzak: ten sam medalion mówi do zwierzaka (which:"pet"); pigułka bez własnego mikrofonu
  await ev(`(function () { var t = window.__t3; t.state.pets = [{ id: "sowa", displayName: "Sowa", sheet: "/assets/pet/sowa/sheet" }]; t.state.planner = true;
    t.settings.companion = "pet"; t.settings.pet = "sowa"; return true; })()`);
  const pet = await until(`document.getElementById("master").classList.contains("pet")`, 6000);
  await clickAt('.tab[data-tab="agents"]');
  await sleep(PET_SHEET ? 600 : 0);
  g = await med();
  check('#med/zwierzak: etykieta „Sowa · Przytrzymaj, by mówić”' + (PET_SHEET ? ', twarz zwierzaka z arkusza (.pet)' : ''), g.label === (pl ? 'Sowa · Przytrzymaj, by mówić' : 'Sowa · Hold to talk') && (!PET_SHEET || g.pet), JSON.stringify({ label: g.label, pet: g.pet }));
  await shot('zwierzak-home');
  await win480('zwierzak-home');
  p = await hold('#med'); await started(7);
  vw = await view(); msgs = await posted();
  const s4 = msgs[6] || {};
  const pill = await ev(`({ mic: getComputedStyle(document.getElementById("p-mic")).display, w: document.getElementById("pill").getBoundingClientRect().width })`);
  check('#med/zwierzak: z Agents → Master ze zwierzakiem, start z which:"pet", pigułka bez mikrofonu', pet && vw.tab === 'master' && vw.pet && s4.voice === 'start' && s4.which === 'pet' && pill.mic === 'none',
    JSON.stringify({ pet, vw, s4, pill }));
  medChecks(check, 'zwierzak', await med(), 'on');
  occlChecks(check, 'zwierzak', await ev(OCCL));
  await sleep(400); await shot('mowi-zwierzak');
  await release(p, 120);
  msgs = await posted();
  check('#med/zwierzak: puszczenie → stop (pet pracuje: wiersz 7)', msgs.length === 8 && msgs[7].voice === 'stop' && msgs[7].rid === s4.rid, JSON.stringify(msgs.slice(6)));
  await shot('wyslane-zwierzak');
  await say({ rid: s4.rid, state: 'idle' });
  await ev(`(function () { var t = window.__t3; t.settings.companion = "supervisor"; t.settings.pet = null; t.state.planner = false; return true; })()`);
  await until(`!document.getElementById("master").classList.contains("pet")`, 6000);
  // tryb „Stuknij”: stuknięcie = start/stop (zatrzask), zmiana zakładki w trakcie = cancel
  await clickAt('.tab[data-tab="settings"]');
  await ev(`(function () { var b = document.querySelector('[data-set="medmode"][data-v="tap"]'); if (b) b.scrollIntoView({ block: "center" }); document.getElementById("stage").scrollTop = 0; return true; })()`);
  await clickAt('[data-set="medmode"][data-v="tap"]');
  await shot('ustawienia-mowienie');
  await clickAt('#med');
  msgs = await posted(); g = await med(); vw = await view();
  const s5 = msgs[8] || {};
  check('#med/Stuknij: stuknięcie z Ustawień → Master i start (zatrzask, bez stop)', vw.tab === 'master' && msgs.length === 9 && s5.voice === 'start' && g.rec, JSON.stringify({ tab: vw.tab, msgs: msgs.slice(8), rec: g.rec }));
  await clickAt('#med');
  msgs = await posted();
  check('#med/Stuknij: drugie stuknięcie → stop z tym samym rid', msgs.length === 10 && msgs[9].voice === 'stop' && msgs[9].rid === s5.rid, JSON.stringify(msgs.slice(9)));
  await say({ rid: s5.rid, state: 'idle' });
  await clickAt('#med');
  msgs = await posted();
  const s6 = msgs[10] || {};
  await clickAt('.tab[data-tab="agents"]');
  msgs = await posted();
  check('#med/Stuknij: zmiana zakładki w trakcie → {voice:"cancel", rid}', s6.voice === 'start' && msgs.length === 12 && msgs[11].voice === 'cancel' && msgs[11].rid === s6.rid, JSON.stringify(msgs.slice(10)));
  await ev(`localStorage.removeItem("mc-dock-med-mode"), true`);
  await clickAt('.tab[data-tab="settings"]');
  await clickAt('[data-set="medmode"][data-v="hold"]');
  await clickAt('.tab[data-tab="agents"]');
  // wygaszony: host traci głos → plakietka dim z powodem w title; przytrzymanie mówi dlaczego, stuknięcie dalej otwiera zakładkę, nic do hosta
  await ev(`window.__moCaps({ voice: false, voiceInfo: { reason: "model-missing" } }), true`);
  await sleep(300);
  g = await med();
  check('#med/wygaszony: __moCaps(voice:false, model-missing) → dim, powód w title', g.dim && g.title === (pl ? MODEL_MISSING : 'Download the speech model (moduleONE → Status).'), JSON.stringify({ dim: g.dim, title: g.title }));
  medChecks(check, 'wygaszony', g, 'on');
  const before = (await posted()).length;
  p = await hold('#med'); await release(p);
  vw = await view();
  check('#med/wygaszony: przytrzymanie pokazuje powód, nic do hosta', vw.toast === g.title && (await posted()).length === before, JSON.stringify({ toast: vw.toast }));
  await shot('wygaszony');
  check('#med: przy hoście strona nie woła getUserMedia', (await ev(`window.__t3.gum()`)) === 0);
}

/** Bez hosta (dzisiejszy moduł, przeglądarka): medalion idzie torem strony — getUserMedia → nagranie → whisper w demonie. */
async function medWebFlow({ ev, until, check, hold, release }) {
  let g = await ev(MED);
  check('#med/bez hosta: bez whispera w demonie plakietka wygaszona, bez title', g.dim && g.title === '', JSON.stringify({ dim: g.dim, title: g.title }));
  await ev(`window.__t3.state.transcription = true, true`);
  const on = await until(`!document.getElementById("med").classList.contains("dim")`, 4000);
  check('#med/bez hosta: whisper w demonie (commander.transcription) → aktywny', on);
  const p = await hold('#med'); await release(p);
  const after = await ev(`({ gum: window.__t3.gum(), posted: window.__t3.posted.length, toast: document.getElementById("toast").textContent, tab: document.querySelector(".tab.on").dataset.tab })`);
  check('#med/bez hosta: przytrzymanie → Master i własny mikrofon strony (getUserMedia), nic do mostu hosta', after.gum === 1 && after.posted === 0 && after.tab === 'master' && after.toast === 'Microphone is not available', JSON.stringify(after));
  medChecks(check, 'bez-hosta', await ev(MED), 'on');
}

/** Rząd głosu karty pytania na module (Glauka albo okrągły mikrofon): tło, obwódka, rozmiar celu w px sceny, mikrofon, fala, czy #perch siedzi w karcie. */
const VOICE_ROW = `(function () {
  var b = document.querySelector("#ask .dc .amic.avb"); if (!b) return null;
  var st = document.getElementById("stage").getBoundingClientRect(), k = st.width / 720, r = b.getBoundingClientRect(), cs = getComputedStyle(b), i = b.querySelector(":scope > i"), w = b.querySelector(".wv");
  return { bg: cs.backgroundColor, bw: cs.borderTopWidth, h: Math.round(r.height / k), w: Math.round(r.width / k), mic: i && getComputedStyle(i).display !== "none" ? Math.round(i.getBoundingClientRect().width / k) : 0,
    owl: b.classList.contains("ow"), perchIn: !!b.querySelector("#perch"), wave: !!w && getComputedStyle(w).display !== "none", rec: b.classList.contains("rec"), lb: (b.querySelector(".lb") || {}).textContent || "" };
})()`;
/** Demo „agent kończy, następny pyta”: stan widoku, klucze localStorage tablicy, izolacja od demona i hosta. */
const DEMO_VIEW = `(function () {
  var st = document.getElementById("stage"), c = document.getElementById("demochip"), t = document.getElementById("toast");
  function row(id) { var r = document.querySelector('#list .r[data-id="' + id + '"]'); return r ? r.textContent.replace(/\\s+/g, " ").trim() : null; }
  return { chip: c.classList.contains("on") ? c.textContent.trim() : null, ambient: st.classList.contains("ambient"), home: st.classList.contains("overview"),
    tab: (document.querySelector(".tab.on") || { dataset: {} }).dataset.tab, ask: document.getElementById("ask").classList.contains("on"),
    name: document.getElementById("ak-name").textContent, prev: document.getElementById("ak-prev").textContent, wt: (function () { var i = document.querySelector("#ask .dc .dh i"); return i ? getComputedStyle(i).animationName : null; })(),
    toast: t.classList.contains("on") ? t.textContent : "", a: row("demo:1"), b: row("demo:2"), real: !!document.querySelector('#list .r[data-id="p:0:2"]'),
    demoRows: document.querySelectorAll('#list .r[data-id^="demo:"]').length, draft: (document.querySelector("#ask .dc [data-draft]") || {}).value || "",
    said: (document.querySelector("#ask .dc .avt") || {}).textContent || "", field: !!document.querySelector("#ask .dc input, #ask .dc textarea"),
    voiceBtn: (document.querySelector("#ask .dc .amic.avb .lb") || {}).textContent || "",
    input: document.getElementById("m-in").value, search: location.search, mark: window.__t3mark === 1 };
})()`;
const DEMO_LS = `(function () { var o = {}; for (var i = 0; i < localStorage.length; i++) { var k = localStorage.key(i); if (/^mc-dock/.test(k)) o[k] = localStorage.getItem(k); } return JSON.stringify(o); })()`;
const DEMO_PL = { a: 'Testy dostępności', b: 'Module One · strona', aDone: 'Formularz dostępny · 14/14 testów', bBuild: 'Buduje stronę główną · ', bDone: 'Strona główna gotowa · ', say: 'Jedna kolumna, a zrzuty w galerii na dole', cmd: 'Sprawdź formularz rejestracji na telefonie' };
const rowHas = (id, text) => `(function () { var r = document.querySelector('#list .r[data-id="${id}"]'); return !!r && r.textContent.indexOf(${JSON.stringify(text)}) >= 0; })()`;
const AMB = `document.getElementById("stage").classList.contains("ambient")`;
/** Demo v2: siedmiu agentów z narzędziem (logo w przeglądzie i w wierszach), oś 2 min, żadnego napisu „demo” na tablicy. */
const DEMO_LOOK = `(function () {
  var L = window.BoardAnims && window.BoardAnims.lanes, o = L && L.overview ? L.overview() : null, tools = {};
  (o ? o.lanes : []).forEach(function (l) { if (l.tool) tools[l.tool] = (tools[l.tool] || 0) + 1; });
  var marks = document.querySelectorAll('#list .r[data-id^="demo:"] .n .sg.br svg').length;
  var vis = Array.prototype.filter.call(document.querySelectorAll("#stage *"), function (e) {
    if (e.closest("#sheet,#sl-main,#settings,.sp") || !e.childNodes.length) return false;
    var own = Array.prototype.map.call(e.childNodes, function (n) { return n.nodeType === 3 ? n.textContent : ""; }).join("");
    if (!/\bdemo\b/i.test(own)) return false;
    var r = e.getBoundingClientRect(), cs = getComputedStyle(e);
    return r.width > 0 && r.height > 0 && cs.visibility !== "hidden" && +cs.opacity > 0.05;
  }).map(function (e) { return e.id || e.className || e.tagName; });
  return { lanes: o ? o.lanes.length : 0, span: o ? o.span : 0, tools: tools, marks: marks, chip: document.getElementById("demochip").classList.contains("on"), demoText: vis.slice(0, 4) };
})()`;
const LISTED = `(function () { var s = document.getElementById("stage"); return !s.classList.contains("ambient") && !s.classList.contains("overview"); })()`;

/** Od c0/p0: żadnego POST ani /api/agents (tylko GET /api/pets i arkusze), do hosta tylko {voice:start|stop|cancel} — i tylko gdy voice. */
async function demoIsolation(check, ev, label, c0, p0, voice) {
  const x = await ev(`({ calls: window.__t3.calls.slice(${c0}), posted: window.__t3.posted.slice(${p0}), chip: document.getElementById("demochip").classList.contains("on") })`);
  const bad = x.calls.filter((c) => !(c.method === 'GET' && /^\/(api\/pets|assets\/pet\/)/.test(c.url)));
  const posts = x.calls.filter((c) => c.method !== 'GET').length;
  check(`demo/${label}: izolacja — POST: ${posts}, /api/agents i inne: ${bad.length} (wszystkie żądania: ${x.calls.length}), chip bez błędu`, posts === 0 && bad.length === 0 && !x.chip, JSON.stringify({ bad: bad.slice(0, 4), chip: x.chip }));
  const host = x.posted.filter((m) => !(voice && ['start', 'stop', 'cancel'].includes(m.voice) && Object.keys(m).every((k) => ['voice', 'rid', 'which', 'lang', 'context'].includes(k))));
  check(`demo/${label}: do hosta ${voice ? 'tylko głos po geście' : 'nic'} (${x.posted.length} wiadomości)`, host.length === 0 && (voice || x.posted.length === 0), JSON.stringify(x.posted.slice(0, 4)));
}

/** Klatka: zrzut, a na module rogi i czcionka (SCAN). */
function demoFrame(v, { ev, check, shot }) {
  return async (label) => {
    await shot(label);
    if (v.expect.surface !== 'module') return;
    const r = await ev(SCAN);
    check(`demo/moduł/${label}: brak tekstu w rogach ${SAFE} px, czcionka ≥${MIN_FONT} px (funkcje ≥${MIN_FUNC})`, !r.corner.length && !r.small.length, [...r.corner, ...r.small].slice(0, 4).join(' | '));
    fieldChecks(check, `demo/${label}`, await ev(FIELDS));
  };
}

/** Oś czasu od startu demo (t = 0 przy pierwszym odczycie atrapy) do pytania B: lista po 3 s, A kończy po 6 s, karta B po 10,5 s. */
async function demoToQuestion(v, { ev, until, check, frame }, fromHome) {
  await ev(`window.__t3.skip(3000), true`);
  check(`demo t=3 s: ${fromHome ? 'ekran główny' : 'wygaszacz'} → lista`, await until(LISTED, 3000), JSON.stringify(await ev(DEMO_VIEW)));
  await ev(`window.__t3.skip(3200), true`);
  const aDone = await until(rowHas('demo:1', DEMO_PL.aDone), 4000);
  const toast = await until(`document.getElementById("toast").textContent === "Testy dostępności — gotowe"`, 2000);
  check('demo t=6 s: A „Testy dostępności” kończy — wiersz z wynikiem, toast „Testy dostępności — gotowe”', aDone && toast, JSON.stringify(await ev(DEMO_VIEW)));
  const look = await ev(DEMO_LOOK);
  check('demo v2: 3 agentów z logo narzędzia w wierszach (2× Claude Code, Codex), oś 2 min, bez chipa i bez napisu „demo” na tablicy',
    look.marks === 3 && look.lanes === 3 && look.span === 120000 && look.tools.claude === 2 && look.tools.codex === 1 && !look.chip && !look.demoText.length, JSON.stringify(look));
  await frame('demo-1-gotowe');
  await ev(`window.__t3.skip(4600), true`);
  const asked = await until(`document.getElementById("ask").classList.contains("on")`, 5000);
  await sleep(450);   // the card rises in (.2 s) and the bar fades out (.35 s)
  const vw = await ev(DEMO_VIEW);
  check('demo t=10,5 s: B „Module One · strona” pyta — karta nad listą, kropka „czeka”, linia przekazania od A', asked && vw.name === DEMO_PL.b && vw.wt === 'pulse' && /Testy dostępności — gotowe · \d+ s/.test(vw.prev),
    JSON.stringify({ ask: vw.ask, name: vw.name, wt: vw.wt, prev: vw.prev }));
  const kb = v.expect.surface === 'window';
  check(kb ? 'demo/okno: karta pytania z polem tekstowym (klawiatura Maca)' : 'demo/moduł: karta pytania bez pola tekstowego, duży przycisk „Przytrzymaj i odpowiedz głosem”',
    kb ? vw.field && !vw.voiceBtn : !vw.field && vw.voiceBtn === 'Przytrzymaj i odpowiedz głosem', JSON.stringify({ field: vw.field, voiceBtn: vw.voiceBtn }));
  medChecks(check, 'demo-karta', await ev(MED), 'hidden');
  await frame('demo-2-pytanie');
}

/** Odpowiedź wysłana: B pracuje z odpowiedzią po 1,5 s, kończy po 9 s, wygaszacz 20 s później bez dotyku. */
async function demoAfterAnswer(v, { ev, until, check, frame }, answer) {
  await ev(`window.__t3.skip(1600), true`);
  check(`demo R+1,5 s: B wraca do pracy z odpowiedzią („${answer}”)`, await until(rowHas('demo:2', DEMO_PL.bBuild + answer.slice(0, 39)), 4000), String((await ev(DEMO_VIEW)).b));
  await frame('demo-4-pracuje');
  await ev(`window.__t3.skip(7600), true`);
  const bDone = await until(rowHas('demo:2', DEMO_PL.bDone), 4000);
  check('demo R+9 s: B kończy, toast „Module One · strona — gotowe” (bez słowa „demo”)', bDone && await until(`document.getElementById("toast").textContent === "Module One · strona — gotowe"`, 2000), JSON.stringify(await ev(DEMO_VIEW)));
  await frame('demo-5-koniec');
  await ev(`window.__t3.skip(21000), true`);
  check('demo R+29 s: bez dotyku wygaszacz domyka pętlę', await until(AMB, 3000));
  await sleep(500);
  medChecks(check, 'demo-koniec', await ev(MED), 'amb');
  await frame('demo-6-ambient');
}

/** Moduł z hostem z głosem: demo z Ustawień (bez klawiatury), głos na żywo do karty (bez pola tekstowego), wyjście przytrzymaniem zegara bez przeładowania. */
async function demoFlow(v, { ev, until, check, clickAt, shot, hold, release }) {
  const frame = demoFrame(v, { ev, check, shot });
  await ev(`window.__t3mark = 1, true`);
  const ls0 = await ev(DEMO_LS);
  await clickAt('.tab[data-tab="settings"]');
  // scrollIntoView also scrolls #stage (overflow hidden) — the stage goes back to 0 at once, the settings list keeps its own scroll
  const row = await ev(`(function () { var r = document.querySelector('[data-set="demo-start"]'); if (!r) return null; r.scrollIntoView({ block: "center" });
    document.getElementById("stage").scrollTop = 0; document.scrollingElement.scrollTop = 0; return r.textContent; })()`);
  check('demo: Ustawienia → wiersz „Pokaż demo” (moduł bez klawiatury)', row === 'Pokaż demo', String(row));
  const c0 = await ev(`window.__t3.calls.length`), p0 = await ev(`window.__t3.posted.length`);
  await clickAt('[data-set="demo-start"]');
  const first = await until(`!!document.querySelector('#list .r[data-id="demo:1"]')`, 4000);
  let vw = await ev(DEMO_VIEW);
  check('demo: start bez przeładowania — bez chipa, wygaszacz, agenci demo zamiast demona', first && !vw.chip && vw.ambient && vw.mark && !vw.real, JSON.stringify(vw));
  await sleep(400);
  medChecks(check, 'demo-ambient', await ev(MED), 'amb');
  await frame('demo-0-ambient');
  await demoToQuestion(v, { ev, until, check, frame }, false);
  // głos na żywo: gest na mikrofonie karty → {voice:"start", which:"ask"}; tekst z mostu ląduje w polu tej karty, nic nie idzie samo
  await clickAt('#ask .amic');
  let msgs = await ev(`window.__t3.posted.slice(${p0})`);
  const s1 = msgs[0] || {};
  check('demo: mikrofon karty po geście → {voice:"start", which:"ask"} (głos hosta na żywo)', msgs.length === 1 && s1.voice === 'start' && s1.which === 'ask', JSON.stringify(msgs));
  const vr = await ev(VOICE_ROW);
  check('demo: w trakcie nagrania rząd głosu w stanie rec z falą (9 słupków), bez pola', !!vr && vr.rec && vr.wave && (await ev(`document.querySelectorAll("#ask .dc .amic.avb .wv b").length`)) === 9 && !(await ev(DEMO_VIEW)).field, JSON.stringify(vr));
  await frame('demo-3-dyktuje');
  await clickAt('#ask .amic');
  await ev(`window.__moVoice({ rid: ${JSON.stringify(s1.rid)}, which: "ask", state: "text", text: "Jedna kolumna" }), true`);
  vw = await ev(DEMO_VIEW);
  msgs = await ev(`window.__t3.posted.slice(${p0})`);
  check('demo: stop z tym samym rid, transkrypcja odczytana w karcie (bez pola), „Nagraj jeszcze raz”, karta czeka na Wyślij', msgs.length === 2 && msgs[1].voice === 'stop' && msgs[1].rid === s1.rid && vw.said === 'Jedna kolumna' && !vw.field && vw.voiceBtn === 'Nagraj jeszcze raz' && vw.ask,
    JSON.stringify({ msgs, said: vw.said, field: vw.field, voiceBtn: vw.voiceBtn }));
  await frame('demo-3b-transkrypcja');
  await clickAt('#ask [data-dact="qsend"]');
  await sleep(450);
  vw = await ev(DEMO_VIEW);
  check('demo: Send → atrapa przyjmuje odpowiedź („Answer sent”), karta się zamyka', !vw.ask && vw.toast === 'Answer sent', JSON.stringify({ ask: vw.ask, toast: vw.toast }));
  await demoAfterAnswer(v, { ev, until, check, frame }, 'Jedna kolumna');
  await demoIsolation(check, ev, 'przebieg', c0, p0, true);
  check('demo: przy hoście bez getUserMedia', (await ev(`window.__t3.gum()`)) === 0);
  check('demo: localStorage mc-dock-* bez zmian w trakcie', (await ev(DEMO_LS)) === ls0, await ev(DEMO_LS));
  // wyjście bez znacznika: krótkie stuknięcie zegara nic nie robi, przytrzymanie 2 s kończy demo (bez przeładowania, prawdziwy odczyt demona)
  const c1 = await ev(`window.__t3.calls.length`);
  await clickAt('#clock');
  check('demo: krótkie stuknięcie zegara nie kończy demo', !!(await ev(`!!document.querySelector('#list .r[data-id="demo:1"]')`)));
  { const p = await hold('#clock', 2300); await release(p); }
  const back = await until(`window.__t3.calls.slice(${c1}).some(function (c) { return c.url === "/api/agents?monitor=1"; }) && !!document.querySelector('#list .r[data-id="p:0:2"]')`, 4000);
  vw = await ev(DEMO_VIEW);
  check('demo: przytrzymanie zegara 2 s kończy demo bez przeładowania — /api/agents?monitor=1, agenci demona, zero wierszy demo, oś znów 30 min', back && vw.mark && !vw.chip && vw.demoRows === 0 && vw.real && !vw.ambient && (await ev(DEMO_LOOK)).span === 1800000,
    JSON.stringify({ back, mark: vw.mark, chip: vw.chip, demoRows: vw.demoRows, real: vw.real, ambient: vw.ambient, span: (await ev(DEMO_LOOK)).span }));
  check('demo: po wyjściu localStorage mc-dock-* jak przed demo', (await ev(DEMO_LS)) === ls0);
  await sleep(1200);   // the saver and the demo's lanes finish fading out
  await frame('demo-7-po-wyjsciu');
  const set = await ev(`(function () { document.querySelector('.tab[data-tab="settings"]').click(); var r = document.querySelector('[data-set="demo-start"]'); return { start: !!r, stop: !!document.querySelector('[data-set="demo-stop"]') }; })()`);
  check('demo: po wyjściu Ustawienia znów mają „Pokaż demo”', set.start && !set.stop, JSON.stringify(set));
}

/** ?demo=1 od startu strony: okno bez hosta (głos strony → atrapa whispera, odpowiedź opcją, wyjście z Ustawień) albo moduł z hostem bez
 *  głosu (&ambient=1; przykładowe nagranie z medalionu i z przycisku głosu karty, bez mostu i bez getUserMedia; wyjście przytrzymaniem zegara). */
async function demoUrlFlow(v, { ev, until, check, clickAt, shot, s, hold, release }) {
  const frame = demoFrame(v, { ev, check, shot });
  const ok = await until(`document.readyState === "complete" && !!window.__t3 && !document.getElementById("demochip").classList.contains("on") && !!document.querySelector('#list .r[data-id="demo:1"]')`, 15000);
  check('demo z adresu (?demo=1): agenci demo od pierwszego odczytu, bez chipa', ok);
  if (!ok) return;
  await ev(`window.__t3mark = 1, true`);
  const st = await ev(STYLES);
  check(`html[data-surface] = ${v.expect.surface}, język ${v.expect.lang} (GET /api/config odpowiada atrapa)`, st.surface === v.expect.surface && st.lang === v.expect.lang, JSON.stringify({ surface: st.surface, lang: st.lang }));
  const ls0 = await ev(DEMO_LS);
  const script = v.name === 'demoscript';
  if (script) {
    check('demo &ambient=1: start w wygaszaczu', await until(AMB, 4000));
    await sleep(400);
    const g = await ev(MED);
    medChecks(check, 'demo-skrypt-ambient', g, 'amb');
    check('demo/skrypt: host bez głosu — plakietka medalionu nie wygaszona (przykładowe nagranie), bez powodu w title', !g.dim && g.title === '', JSON.stringify({ dim: g.dim, title: g.title }));
    await frame('demo-0-ambient');
    // przytrzymanie medalionu w wygaszaczu: budzi do Mastera i nagrywa przykład — bez mostu, bez getUserMedia
    const p = await hold('#med');
    let f = await ev(MED), vw = await ev(DEMO_VIEW);
    check('demo/skrypt: przytrzymanie medalionu w wygaszaczu → Master i nagranie przykładowe (.rec), nic do hosta', !vw.ambient && vw.tab === 'master' && f.rec && (await ev(`window.__t3.posted.length`)) === 0, JSON.stringify({ vw: { ambient: vw.ambient, tab: vw.tab }, rec: f.rec }));
    await frame('demo-skrypt-nagrywa');
    await release(p, 120);
    f = await ev(MED);
    const busy = f.busy;
    // moduł bez pola tekstowego: przykładowy tekst idzie od razu do nadzorcy (atrapa plannera demo) jako dymek „you”
    const typed = await until(`Array.prototype.some.call(document.querySelectorAll("#chat .mb.own .mt"), function (e) { return e.textContent === ${JSON.stringify(DEMO_PL.cmd)}; })`, 3000);
    const noField = await ev(`getComputedStyle(document.getElementById("m-in")).display === "none" && getComputedStyle(document.getElementById("m-send")).display === "none"`);
    check('demo/skrypt: puszczenie → „Transcribing…”, potem przykładowy tekst jako polecenie do nadzorcy (moduł bez pola i Send), nic do hosta', busy && typed && noField && (await ev(`window.__t3.posted.length`)) === 0, JSON.stringify({ busy, typed, noField, input: (await ev(DEMO_VIEW)).input }));
    await clickAt('.tab[data-tab="agents"]');
  } else {
    const vw = await ev(DEMO_VIEW);
    check('demo bez &ambient: start na ekranie głównym', vw.home && !vw.ambient, JSON.stringify(vw));
    await frame('demo-0-home');
  }
  await demoToQuestion(v, { ev, until, check, frame }, !script);
  let answer = 'Jedna kolumna';
  if (script) {
    const a0 = await ev(`(function () { var m = document.querySelector("#ask .amic"); return { dim: m.classList.contains("dim"), opacity: getComputedStyle(m).opacity }; })()`);
    check('demo/skrypt: mikrofon karty wygląda na czynny (opacity 1 mimo braku głosu hosta)', a0.opacity === '1', JSON.stringify(a0));
    await clickAt('#ask .amic');
    const rec = await ev(`document.querySelector("#ask .amic").classList.contains("rec")`);
    await frame('demo-3-dyktuje');
    await clickAt('#ask .amic');
    const typed = await until(`(document.querySelector("#ask .dc .avt") || {}).textContent === ${JSON.stringify(DEMO_PL.say)}`, 3000);
    check('demo/skrypt: przycisk głosu karty → nagranie, „Transcribing…”, przykładowa odpowiedź odczytana w karcie (bez pola); nic do hosta', rec && typed && (await ev(`window.__t3.posted.length`)) === 0, JSON.stringify({ rec, said: (await ev(DEMO_VIEW)).said }));
    await frame('demo-3-odczyt');
    await clickAt('#ask [data-dact="qsend"]');
    answer = DEMO_PL.say;
  } else {
    // okno bez hosta: tor strony (getUserMedia → atrapa whispera) — tu atrapa przeglądarki odmawia mikrofonu; odpowiedź opcją
    if (v.expect.surface === 'window') {
      for (const size of [480, 960]) {
        await s('Emulation.setDeviceMetricsOverride', { width: size, height: size, deviceScaleFactor: 1, mobile: false });
        await sleep(400);
        await shot(`demo-2-pytanie-okno-${size}`);
      }
      await s('Emulation.setDeviceMetricsOverride', { width: 720, height: 720, deviceScaleFactor: 1, mobile: false });
      await sleep(300);
    }
    await clickAt('#ask .op[data-dact="opt"][data-i="0"]');
  }
  await sleep(450);
  const vw = await ev(DEMO_VIEW);
  check('demo: odpowiedź → atrapa przyjmuje („Answer sent”), karta się zamyka', !vw.ask && vw.toast === 'Answer sent', JSON.stringify({ ask: vw.ask, toast: vw.toast }));
  await demoAfterAnswer(v, { ev, until, check, frame }, answer);
  if (!script) {
    // medalion bez hosta w demo: głos strony jest (atrapa whispera), więc przytrzymanie nagrywa własnym mikrofonem strony — do mostu nic
    const p = await hold('#med'); await release(p);
    const g = await ev(`({ gum: window.__t3.gum(), tab: document.querySelector(".tab.on").dataset.tab, posted: window.__t3.posted.length })`);
    check('demo/okno: przytrzymanie medalionu bez hosta → Master i getUserMedia strony (whisper = atrapa), nic do mostu', g.gum === 1 && g.tab === 'master' && g.posted === 0, JSON.stringify(g));
  } else check('demo/skrypt: bez getUserMedia', (await ev(`window.__t3.gum()`)) === 0);
  await demoIsolation(check, ev, 'przebieg', 0, 0, false);
  check('demo: localStorage mc-dock-* bez zmian w trakcie', (await ev(DEMO_LS)) === ls0);
  // wyjście: okno z Ustawień (grupa Demo na górze), moduł chipem; potem pierwszy prawdziwy odczyt demona
  await ev(agentsExpr(false));
  const url = v.mo ? '/api/agents?monitor=1' : '/api/agents';
  if (script) { const p = await hold('#clock', 2300); await release(p); }
  else {
    await clickAt('.tab[data-tab="settings"]');
    const top = await ev(`(function () { var r = document.querySelector('#sl-main [data-set]'); return r ? r.dataset.set : null; })()`);
    check('demo: w Ustawieniach grupa Demo na górze („Powtórz demo”, „Zakończ demo”)', top === 'demo-replay' && !!(await ev(`document.querySelector('[data-set="demo-stop"]')`)), String(top));
    await clickAt('[data-set="demo-stop"]');
  }
  const back = await until(`window.__t3.calls.some(function (c) { return c.url === ${JSON.stringify(url)}; }) && !!document.querySelector('#list .r[data-id="p:0:2"]')`, 4000);
  const after = await ev(DEMO_VIEW);
  check(`demo: wyjście bez przeładowania — pierwszy prawdziwy odczyt ${url}, agenci demona, zero wierszy demo, adres bez demo`, back && after.mark && !after.chip && after.demoRows === 0 && !/demo=|ambient=/.test(after.search),
    JSON.stringify({ back, mark: after.mark, chip: after.chip, demoRows: after.demoRows, search: after.search }));
  check('demo: po wyjściu localStorage mc-dock-* jak przed demo', (await ev(DEMO_LS)) === ls0);
  await sleep(1200);   // the saver and the demo's lanes finish fading out
  await frame('demo-7-po-wyjsciu');
}

/* ---------- NOC-B (WP-NOC K.3–K.9): tryb Projects, ekran projektu, karta uruchomienia, Stop turn ----------
 * `projects` — moduł, ?demo=1&scene=projects (atrapa demo: projekty, uruchamianie, przerwanie): nagłówki i liczniki zgodne z atrapą, cele ≥48 px,
 *   tekst ≥15 px (funkcje ≥16), rogi, nagłówek → ekran projektu, Close done → zamknięcie z Undo, New agent → karta → głos (przykładowe nagranie) → Start →
 *   nowy wiersz pod projektem, czwarty start → 429, arkusz ze Stop turn. `spawn` / `interrupt` — moduł bez demo, odpowiedzi demona z kontraktu
 *   (nakładka na atrapę fetch z __t3, ciało POST zapisane w __t3.calls). `projectsold` — demon bez pól projektów: brak opcji Projects, lista jak dziś;
 *   odmowa 400 na list.sort "project" wraca do poprzedniego porządku. */
const NOC_EN = { spawnSay: 'Check that the sign-up form works on a phone' };
/** Nakładka demona z projektami (K.3–K.5) na atrapę __t3: /api/agents dostaje projects[] i spawn, POST /api/spawn i /api/interrupt odpowiadają
 *  jak demon, ciało każdego POST trafia do wpisu w __t3.calls. `opt.projects === false` = stary demon (bez pól); `opt.sort400` = odmowa sortowania. */
function nocStub(opt = {}) {
  return `(function (opt) {
  var t3 = window.__t3, base = window.fetch, starts = 0, P1 = "p_1a2b3c4d", P2 = "g_9e8d7c6b";
  function reply(status, obj) { return Promise.resolve(new Response(JSON.stringify(obj), { status: status, headers: { "Content-Type": "application/json" } })); }
  function ag(i, name, group, project, extra) {
    var now = t3.now(), a = { id: "p:0:" + i, sessionId: "00000000-0000-4000-8000-0000000000" + (10 + i), name: name, group: group, kind: "interactive", glyphSvg: "",
      detail: { kind: group === "working" ? "doing" : group === "done" ? "done" : "idle", text: group === "working" ? "Edit · login.ts" : "Ready." }, meta: "Obsidian · terminal " + i + " · opus 5.5",
      certainty: "certain", ageMs: 30000 + i * 1000, elapsedMs: 180000, inPlugin: true, active: false, workflows: [], where: "Obsidian · terminal " + i, verdict: null, judging: false, empty: false,
      nudge: null, lastNudge: null, activity: [now - 60000], errors: [], feed: [], request: null, cwd: project === P1 ? "/Users/u/Desktop/workspace/repo" : "/Users/u/Desktop/vault" };
    if (opt.projects !== false) { a.project = project === P1 ? { id: P1, label: "repo" } : project === P2 ? { id: P2, label: "Quarterly" } : null; a.branch = project === P1 ? "main" : null; a.canInterrupt = group === "working" && i !== 7; }
    return Object.assign(a, extra || {});
  }
  t3.state.agents = [ag(2, "Fix README", "working", P1), ag(3, "Release notes", "done", P1), ag(4, "Deck outline", "working", P2), ag(7, "Background job", "working", null, { id: "c:77aa", kind: "background", inPlugin: false })];
  function counts(pid) {
    var c = { needs: 0, stuck: 0, working: 0, done: 0, idle: 0, open: 0 };
    t3.state.agents.forEach(function (a) { if (a.project && a.project.id === pid && !a.closed) { c.open++; c[a.group] = (c[a.group] || 0) + 1; } });
    return c;
  }
  function row(id, label, kind, cwd, branch, pinned) {
    var c = counts(id), st = c.needs ? "needs" : c.working ? "working" : c.done ? "done" : c.open ? "idle" : "empty";
    return { id: id, label: label, name: kind === "group" ? label : null, kind: kind, cwd: cwd, branch: branch, pinned: pinned, state: st, counts: c, lastActive: t3.now(), canSpawn: true,
      lastUsedAt: t3.now(), mode: "default", trusted: true };
  }
  t3.noc = { spawns: [], interrupts: [] };
  window.fetch = function (input, init) {
    var url = String(input && input.url ? input.url : input), method = (init && init.method) || "GET", path = url.replace(/^[a-z]+:[/][/][^/]*/, "").split("?")[0], body = null;
    try { body = init && typeof init.body === "string" ? JSON.parse(init.body) : null; } catch (e) {}
    var res = base(input, init);
    if (method === "POST") t3.calls[t3.calls.length - 1].body = body;
    if (path === "/api/agents") return res.then(function (r) { return r.json(); }).then(function (j) {
      if (opt.projects !== false) {
        j.projects = [row(P1, "repo", "repo", "/Users/u/Desktop/workspace/repo", "main", false), row(P2, "Quarterly", "group", "/Users/u/Desktop/vault", "master", true)];
        j.spawn = { available: true, providers: ["claude", "codex"], targets: ["obsidian"], hosts: [{ hostId: "obsidian-1", label: "Obsidian" }], maxPromptChars: 2000, rate: { perMinute: 3, perHour: 20, remaining: 3 } };
      }
      return new Response(JSON.stringify(j), { status: 200, headers: { "Content-Type": "application/json" } });
    });
    if (method === "POST" && path === "/api/settings") {
      var s = body && body.list && body.list.sort;
      if (s === "project" && (opt.projects === false || opt.sort400)) return reply(400, { ok: false, error: "bad list.sort" });
      if (s) t3.settings.list.sort = s;
      return reply(200, { ok: true });
    }
    if (method === "POST" && path === "/api/spawn") {
      t3.noc.spawns.push(body);
      if (++starts > 3) return reply(429, { ok: false, error: "rate-limit", retryAfterMs: 41500 });
      var k = starts;
      setTimeout(function () { t3.state.agents.push(ag(20 + k, "New agent " + k, "working", body.project)); }, 300);
      return reply(200, { ok: true, spawnId: "s_0000000" + k, provider: body.provider, sessionId: "1111", target: "obsidian", id: null, project: { id: body.project, label: body.project === P1 ? "repo" : "Quarterly" } });
    }
    if (method === "POST" && path === "/api/interrupt") {
      t3.noc.interrupts.push(body);
      var hit = t3.state.agents.filter(function (a) { return a.id === body.id; })[0];
      if (!hit) return reply(404, { ok: false, error: "unknown-agent" });
      if (hit.group !== "working") return reply(409, { ok: false, error: "not-working" });
      hit.group = "idle"; hit.canInterrupt = false; hit.detail = { kind: "idle", text: "Turn stopped" };
      return reply(200, { ok: true, key: "esc" });
    }
    if (method === "POST" && path === "/api/commander/plan") return reply(200, { ok: true, plan: { id: "t3-plan-1", source: "model", reply: "I'll start a new agent in repo.", deliveries: [], expiresAt: t3.now() + 300000,
      spawn: { project: P1, projectLabel: "repo", prompt: "fix the login page", provider: "codex" } } });
    return res;
  };
  return true;
})(${JSON.stringify(opt)})`;
}

/** Cele dotyku i tekst w bieżącym widoku: elementy do stuknięcia w selektorze, widoczne w scenie, mają ≥48 px wysokości i szerokości. */
const nocTargets = (sel) => `(function () {
  var st = document.getElementById("stage").getBoundingClientRect(), k = st.width / 720, out = [];
  Array.prototype.forEach.call(document.querySelectorAll(${JSON.stringify(sel)}), function (el) {
    var r = el.getBoundingClientRect(); if (r.width < 2 || r.height < 2) return;
    for (var p = el; p && p.id !== "stage"; p = p.parentElement) { var cs = getComputedStyle(p); if (cs.display === "none" || cs.visibility === "hidden" || parseFloat(cs.opacity) < 0.05) return; }
    if (r.bottom <= st.top || r.top >= st.bottom) return;
    out.push({ cls: el.className, w: Math.round(r.width / k), h: Math.round(r.height / k), top: Math.round((r.top - st.top) / k), bottom: Math.round((r.bottom - st.top) / k) });
  });
  return out;
})()`;
const NOC_VIEW = `(function () {
  function tx(sel) { return Array.prototype.map.call(document.querySelectorAll(sel), function (e) { return e.textContent; }); }
  var st = document.getElementById("stage"), pj = document.getElementById("proj"), spw = document.getElementById("spw");
  return { heads: tx("#list .ph .pn"), metas: tx("#list .ph .pm"), idle: tx("#list .ir"), proj: getComputedStyle(pj).display !== "none", pjT: tx("#pj-t")[0], pjW: tx("#pj-w")[0], pjC: tx("#pj-c")[0],
    pjRows: Array.prototype.map.call(document.querySelectorAll("#pj-list .r[data-id]"), function (e) { return e.dataset.id; }), pjAct: tx("#pj-a .bt"), pjWhy: tx("#pj-s")[0],
    card: spw.classList.contains("on"), cardP: tx("#spw-pl")[0], cardPv: tx("#spw-pv .pv"), cardF: tx("#spw-f")[0], cardE: tx("#spw-e")[0], go: (document.getElementById("spw-go") || {}).className,
    toast: document.getElementById("toast").textContent, toastOn: document.getElementById("toast").classList.contains("on"), sheet: document.getElementById("sheet").classList.contains("on"),
    sheetAct: tx("#sh-act .bt"), tab: (document.querySelector(".tab.on") || { dataset: {} }).dataset.tab, sort: Array.prototype.map.call(document.querySelectorAll('[data-set="lsort"]'), function (e) { return e.dataset.v + (e.classList.contains("on") ? "*" : ""); }) };
})()`;
const nocPosts = (path) => `window.__t3.calls.filter(function (c) { return c.method === "POST" && c.url === ${JSON.stringify(path)}; })`;

async function nocScan(check, ev, shot, label) {
  await shot(label);
  const r = await ev(SCAN);
  check(`noc/${label}: brak tekstu w rogach ${SAFE} px, czcionka ≥${MIN_FONT} px (funkcje ≥${MIN_FUNC})`, !r.corner.length && !r.small.length, [...r.corner, ...r.small].slice(0, 4).join(' | '));
  fieldChecks(check, `noc/${label}`, await ev(FIELDS));
}

/** `projects`: moduł, demo z atrapą projektów (?demo=1&scene=projects). */
async function nocProjectsFlow(v, { ev, until, check, clickAt, shot, hold, release }) {
  const ok = await until(`document.readyState === "complete" && !!document.querySelector("#list .ph")`, 15000);
  check('projects: demo z adresu, lista w porządku Projects (nagłówki projektów)', ok, JSON.stringify(ok ? null : await ev(NOC_VIEW)));
  if (!ok) return;
  await sleep(600);
  let vw = await ev(NOC_VIEW);
  check('projects: nagłówki w kolejności atrapy (moduleONE, Research, website, vault, Other)', JSON.stringify(vw.heads) === JSON.stringify(['moduleONE', 'Research', 'website', 'vault', 'Other']), JSON.stringify(vw.heads));
  check('projects: liczniki z atrapy (3 · master · 1 · main · 2 · No agents · 1)', JSON.stringify(vw.metas) === JSON.stringify(['3', 'master · 1', 'main · 2', 'No agents', '1']), JSON.stringify(vw.metas));
  check('projects: bezczynni zwinięci per projekt („1 idle”, „2 idle”, „1 idle”)', JSON.stringify(vw.idle.map((s) => s.trim())) === JSON.stringify(['○1 idle›', '○2 idle›', '○1 idle›']), JSON.stringify(vw.idle));
  const order = await ev(`Array.prototype.map.call(document.querySelectorAll("#list > [data-k]"), function (e) { return e.dataset.k; }).join(" ")`);
  check('projects: pod nagłówkiem moduleONE jego otwarte wiersze, potem „idle” projektu', /^h:p:p_6d6f6475 r:demo:1 r:demo:2 i:idle:p_6d6f6475 h:p:g_7265730a r:demo:5 (w:\S+ )?h:p:p_77656273 i:idle:p_77656273 h:p:p_7661756c h:p:other i:idle:other( |$)/.test(order), order);
  const tg = await ev(nocTargets('#list .ph, #list .ir'));
  check(`projects: widoczne nagłówki i „idle” ≥48 px (${tg.length})`, tg.length >= 3 && tg.every((t) => t.h >= 48 && t.w >= 48), JSON.stringify(tg.slice(0, 3)));
  const dot = await ev(`(function () { var d = document.querySelector('#list .ph[data-proj="p_7661756c"] .pd'), w = document.querySelector('#list .ph[data-proj="p_6d6f6475"] .pd'); return [getComputedStyle(d).backgroundColor, getComputedStyle(w).backgroundColor]; })()`);
  check('projects: kropka stanu (pusty = --idle, pracuje = --cu)', dot[0] === 'rgb(139, 133, 126)' && dot[1] === 'rgb(235, 103, 15)', JSON.stringify(dot));
  await nocScan(check, ev, shot, 'projects-lista');
  await ev(`(function () { var l = document.getElementById("list"), e = document.querySelector('#list .ir[data-pidle="p_77656273"]'); l.scrollTop = Math.max(0, e.offsetTop - 200); return true; })()`); await sleep(200);
  await clickAt('#list .ir[data-pidle="p_77656273"]');
  vw = await ev(`Array.prototype.map.call(document.querySelectorAll("#list > [data-k]"), function (e) { return e.dataset.k; }).join(" ")`);
  check('projects: „2 idle ›” projektu website rozwija jego bezczynnych pod nim', /i:idle:p_77656273 r:demo:4 r:demo:6 h:p:p_7661756c/.test(vw), vw);
  await ev(`document.getElementById("list").scrollTop = 1e6, true`); await sleep(300);
  await nocScan(check, ev, shot, 'projects-lista-dol');
  await ev(`document.getElementById("list").scrollTop = 0, true`); await sleep(200);
  // nagłówek → ekran projektu
  await clickAt('#list .ph[data-proj="p_6d6f6475"]');
  vw = await ev(NOC_VIEW);
  check('projects: dotknięcie nagłówka → ekran projektu (etykieta, folder z ~, liczniki, agenci, Back / New agent)', vw.proj && vw.pjT === 'moduleONE' && vw.pjW === '~/Projects/moduleONE' && /working/.test(vw.pjC)
    && vw.pjRows.join(',') === 'demo:1,demo:2,demo:3' && vw.pjAct[0] === 'Back' && vw.pjAct[1] === 'New agent', JSON.stringify(vw));
  const pa = await ev(nocTargets('#pj-a .bt'));
  check('projects: akcje ekranu projektu ≥48 px, nad grzbietem medalionu (dół ≤ 588)', pa.length >= 2 && pa.every((t) => t.h >= 48 && t.bottom <= 588), JSON.stringify(pa));
  await ev(`window.__t3.skip(4000), true`);
  const done = await until(`!!document.querySelector('#pj-list .r.g-done[data-id="demo:1"]') && /Close done/.test(document.getElementById("pj-a").textContent)`, 5000);
  vw = await ev(NOC_VIEW);
  check('projects: A skończył → „Close done (1)” jako trzecia akcja', done && vw.pjAct[2] === 'Close done (1)', JSON.stringify(vw.pjAct));
  const tb = await ev(`(function () { var st = document.getElementById("stage").getBoundingClientRect(), k = st.width / 720, r = document.getElementById("toast").getBoundingClientRect(); return Math.round((r.bottom - st.top) / k); })()`);
  check('projects: toast nad akcjami ekranu projektu (dół ≤ 504)', tb <= 504, String(tb));
  await until(`!document.getElementById("toast").classList.contains("on")`, 4000); await sleep(250);
  await nocScan(check, ev, shot, 'projekt');
  await clickAt('#pj-a [data-jact="closedone"]');
  vw = await ev(NOC_VIEW);
  check('projects: Close done → POST /api/close (atrapa: „Closed · Undo”, wiersz w zamykaniu)', /^Closed · ?Undo$/.test(vw.toast.replace(/\s+/g, ' ')) && !!(await ev(`!!document.querySelector('#pj-list .r[data-id="demo:1"] .bd.closing')`)), JSON.stringify({ toast: vw.toast }));
  // New agent → karta (pusta), głos z medalionu (przykładowe nagranie), Start
  await clickAt('#pj-a [data-jact="new"]');
  vw = await ev(NOC_VIEW);
  check('projects: New agent → karta (projekt, Claude | Codex, podpis bez ramki pola, Cancel / Start)', vw.card && vw.cardP === 'moduleONE' && vw.cardPv.join('|') === 'Claude|Codex' && vw.cardF === 'Hold and say the first message' && !/dis/.test(vw.go), JSON.stringify(vw));
  const ct = await ev(nocTargets('#spw .bt, #spw .pv'));
  check('projects: przyciski karty ≥48 px', ct.length === 4 && ct.every((t) => t.h >= 48), JSON.stringify(ct));
  await nocScan(check, ev, shot, 'karta-pusta');
  const p = await hold('#med', 450);
  vw = await ev(NOC_VIEW);
  check('projects: przytrzymanie medalionu przy otwartej karcie nagrywa do karty (bez zmiany zakładki)', /Listening/.test(vw.cardF) && vw.card && vw.tab === 'agents', JSON.stringify({ f: vw.cardF, tab: vw.tab }));
  await release(p, 150);
  const said = await until(`(document.getElementById("spw-f").textContent || "") === ${JSON.stringify(NOC_EN.spawnSay)}`, 3000);
  check('projects: tekst z nagrania zastępuje pierwszą wiadomość w karcie', said, (await ev(NOC_VIEW)).cardF);
  await nocScan(check, ev, shot, 'karta-tekst');
  await clickAt('#spw-go');
  await sleep(900);
  vw = await ev(NOC_VIEW);
  check('projects: Start → toast „Started in moduleONE”, karta zamknięta, ekran projektu', !vw.card && vw.toast === 'Started in moduleONE' && vw.proj, JSON.stringify({ card: vw.card, toast: vw.toast, proj: vw.proj }));
  const row = await until(`!!document.querySelector('#pj-list .r[data-id="demo:s1"]')`, 4000);
  check('projects: po 1,5 s nowy agent pracuje pod projektem', row);
  for (let i = 0; i < 3; i++) { await clickAt('#pj-a [data-jact="new"]'); await clickAt('#spw-go'); await sleep(900); }
  vw = await ev(NOC_VIEW);
  check('projects: czwarty start w minucie → komunikat 429 w karcie („Too many starts. Try again in N s”)', vw.card && /^Too many starts\. Try again in \d+ s$/.test(vw.cardE), JSON.stringify({ card: vw.card, e: vw.cardE }));
  await nocScan(check, ev, shot, 'karta-429');
  await clickAt('#spw .cb [data-wact="cancel"]');
  // arkusz pracującego agenta: Follow / Stop turn / Close
  const hp = await hold('#pj-list .r[data-id="demo:s1"]', 650);
  await release(hp, 300);
  vw = await ev(NOC_VIEW);
  check('projects: przytrzymanie pracującego agenta → arkusz z Follow / Stop turn / Close', vw.sheet && vw.sheetAct.join('|') === 'Follow|Stop turn|Close', JSON.stringify(vw.sheetAct));
  await sleep(300);
  await shot('arkusz-stop-turn');
  await clickAt('#sh-act [data-sact="interrupt"]');
  vw = await ev(NOC_VIEW);
  check('projects: Stop turn → „Stopped the turn”, arkusz zamknięty', vw.toast === 'Stopped the turn' && !vw.sheet, JSON.stringify({ toast: vw.toast, sheet: vw.sheet }));
  check('projects: po Stop turn agent bezczynny', await until(`!!document.querySelector('#pj-list .r.g-idle[data-id="demo:s1"]')`, 3000));
  await clickAt('#pj-a [data-jact="back"]');
  vw = await ev(NOC_VIEW);
  check('projects: Back → lista Projects', !vw.proj && vw.heads[0] === 'moduleONE', JSON.stringify({ proj: vw.proj, heads: vw.heads }));
  // głos do nadzorcy: „start …” → plan ze spawn otwiera kartę (atrapa plannera), nic nie startuje
  await clickAt('.tab[data-tab="master"]');
  await sayByVoice({ ev, until, check, hold, release }, 'start a new agent: tidy the docs', 'projects');
  const opened = await until(`document.getElementById("spw").classList.contains("on")`, 4000);
  vw = await ev(NOC_VIEW);
  check('projects: plan nadzorcy ze spawn → karta z projektem i treścią z planu, bez startu', opened && vw.cardP === 'moduleONE' && vw.cardF === 'tidy the docs', JSON.stringify({ card: vw.card, p: vw.cardP, f: vw.cardF }));
  await nocScan(check, ev, shot, 'plan-karta');
  await clickAt('#spw .cb [data-wact="cancel"]');
}

/** Moduł nie ma pola tekstowego ani Send: polecenie do nadzorcy idzie głosem. Host dostaje głos (__moCaps),
 *  przytrzymanie medalionu → {voice:"start", rid}, puszczenie → stop, wynik __moVoice z tym rid — tekst idzie od razu do plannera (plan i tak czeka
 *  na swoje Send). Sprawdza też, że pole i Send są schowane. */
async function sayByVoice({ ev, until, check, hold, release }, text, label) {
  const hidden = await ev(`["m-in", "m-send"].every(function (id) { return getComputedStyle(document.getElementById(id)).display === "none"; })`);
  check(`${label}: na module pole i Send nadzorcy schowane (zostaje głos)`, hidden);
  await ev(`window.__moCaps({ voice: true, voiceInfo: { backend: "auto", engine: "dictation", reason: null, maxMs: 60000, partial: true } }), true`);
  const n0 = await ev(`window.__t3.posted.length`);
  const p = await hold('#med');
  await until(`window.__t3.posted.length > ${n0}`, 2000);
  const start = (await ev(`window.__t3.posted`))[n0] || {};
  await sleep(200); await release(p, 200);
  await ev(`window.__moVoice(${JSON.stringify({ rid: start.rid, which: start.which || 'chat', state: 'text', text })}), true`);
  return start;
}

/** Wejście w ekran projektu w wariantach bez demo: Ustawienia › Sort › Projects, lista, nagłówek. */
async function nocToProject(v, { ev, until, check, clickAt }, pid) {
  await clickAt('.tab[data-tab="settings"]');
  const has = await ev(`!!document.querySelector('[data-set="lsort"][data-v="project"]')`);
  check(`${v.name}: Settings › List › Sort ma „Projects”, gdy demon wysyła projects`, has);
  await ev(`document.querySelector('[data-set="lsort"][data-v="project"]').scrollIntoView({ block: "center" }), document.getElementById("stage").scrollTop = 0, true`);
  await clickAt('[data-set="lsort"][data-v="project"]');
  const posted = await ev(`${nocPosts('/api/settings')}.map(function (c) { return c.body; })`);
  check(`${v.name}: wybór Projects → POST /api/settings {list:{sort:"project"}}`, posted.some((b) => b && b.list && b.list.sort === 'project'), JSON.stringify(posted));
  await clickAt('.tab[data-tab="agents"]');
  await clickAt('#ovlist');
  const ok = await until(`!!document.querySelector('#list .ph[data-proj="${pid}"]')`, 4000);
  check(`${v.name}: lista w porządku Projects`, ok, JSON.stringify(await ev(NOC_VIEW)));
  await clickAt(`#list .ph[data-proj="${pid}"]`);
}

/** `spawn`: karta → Start → dokładnie jeden POST /api/spawn {confirm:true, target:"auto"}; nowy wiersz; 429; plan otwiera kartę bez startu. */
async function nocSpawnFlow(v, t) {
  const { ev, until, check, clickAt, shot } = t;
  await ev(nocStub({}));
  await sleep(1800);
  await nocToProject(v, t, 'p_1a2b3c4d');
  let vw = await ev(NOC_VIEW);
  check('spawn: ekran projektu „repo” (folder z ~, gałąź, liczniki)', vw.proj && vw.pjT === 'repo' && vw.pjW === '~/Desktop/workspace/repo · main' && vw.pjC === '1 working · 1 done', JSON.stringify(vw));
  await clickAt('#pj-a [data-jact="new"]');
  vw = await ev(NOC_VIEW);
  check('spawn: karta bez tekstu — „Starts without a first message” (brak głosu), Claude wybrany', vw.card && vw.cardF === 'Starts without a first message' && /pv on/.test(await ev(`document.querySelector('#spw-pv .pv[data-v="claude"]').className`)), JSON.stringify(vw));
  await shot('karta');
  const c0 = (await ev(nocPosts('/api/spawn'))).length;
  check('spawn: samo otwarcie karty nie woła /api/spawn', c0 === 0, String(c0));
  await clickAt('#spw-go');
  await sleep(700);
  const sp = await ev(nocPosts('/api/spawn'));
  const b = sp[0] && sp[0].body;
  check('spawn: Start → dokładnie jeden POST /api/spawn {project, provider:"claude", target:"auto", confirm:true}, bez pustego promptu, z X-MC-Dock', sp.length === 1 && b && b.confirm === true && b.target === 'auto' && b.project === 'p_1a2b3c4d' && b.provider === 'claude' && !('prompt' in b) && sp[0].dock === '1', JSON.stringify(sp));
  vw = await ev(NOC_VIEW);
  check('spawn: toast „Started in repo”, powrót do ekranu projektu', vw.toast === 'Started in repo' && !vw.card && vw.proj, JSON.stringify({ toast: vw.toast, card: vw.card }));
  check('spawn: nowy wiersz pod projektem', await until(`!!document.querySelector('#pj-list .r[data-id="p:0:21"]')`, 4000));
  for (let i = 0; i < 3; i++) { await clickAt('#pj-a [data-jact="new"]'); await clickAt('#spw-go'); await sleep(600); }
  vw = await ev(NOC_VIEW);
  check('spawn: czwarty start → 429 „Too many starts. Try again in 42 s”, karta zostaje', vw.card && vw.cardE === 'Too many starts. Try again in 42 s', JSON.stringify({ card: vw.card, e: vw.cardE }));
  await shot('karta-429');
  await clickAt('#spw-pv .pv[data-v="codex"]');
  vw = await ev(NOC_VIEW);
  check('spawn: zmiana na Codex czyści komunikat', !vw.cardE && /pv on/.test(await ev(`document.querySelector('#spw-pv .pv[data-v="codex"]').className`)), JSON.stringify(vw.cardE));
  await clickAt('#spw .cb [data-wact="cancel"]');
  const n4 = (await ev(nocPosts('/api/spawn'))).length;
  // plan nadzorcy ze spawn: karta wypełniona, zero nowych POST /api/spawn
  await ev(`window.__t3.state.planner = true, true`); await sleep(1700);
  await clickAt('.tab[data-tab="master"]');
  await sayByVoice(t, 'start a new agent in repo: fix the login page', 'spawn');
  const opened = await until(`document.getElementById("spw").classList.contains("on")`, 4000);
  vw = await ev(NOC_VIEW);
  const n5 = (await ev(nocPosts('/api/spawn'))).length;
  check('spawn: plan ze spawn → karta (repo, Codex z planu, treść z planu), bez wywołania /api/spawn', opened && vw.cardP === 'repo' && vw.cardF === 'fix the login page' && n5 === n4
    && /pv on/.test(await ev(`document.querySelector('#spw-pv .pv[data-v="codex"]').className`)), JSON.stringify({ opened, p: vw.cardP, f: vw.cardF, n4, n5 }));
  const chip = await ev(`!!document.querySelector('#chat [data-mact="spawn"]')`);
  check('spawn: w bąblu planu chip „New agent · repo” (karta da się otworzyć znowu)', chip);
  await shot('plan-karta');
  await clickAt('#spw .cb [data-wact="cancel"]');
}

/** `interrupt`: arkusz agenta z canInterrupt ma Stop turn → POST /api/interrupt {id}; bez canInterrupt brak przycisku. */
async function nocInterruptFlow(v, { ev, until, check, clickAt, mouse, shot, hold, release }) {
  // the scrim's free strip above the sheet (the sheet covers its middle): a touch there folds the sheet
  const scrimTap = async () => { const k = await ev(`document.getElementById("stage").getBoundingClientRect().width / 720`); await mouse('mousePressed', 360 * k, 150 * k, { buttons: 1 }); await mouse('mouseReleased', 360 * k, 150 * k); await sleep(350); };
  await ev(nocStub({}));
  await sleep(1800);
  await clickAt('#ovlist');
  let p = await hold('#list .r[data-id="p:0:2"]', 650); await release(p, 300);
  let vw = await ev(NOC_VIEW);
  check('interrupt: arkusz pracującego agenta z canInterrupt → Follow / Stop turn / Close', vw.sheet && vw.sheetAct.join('|') === 'Follow|Stop turn|Close', JSON.stringify(vw.sheetAct));
  const look = await ev(`(function () { var s = getComputedStyle(document.querySelector('#sh-act [data-sact="interrupt"]')), c = getComputedStyle(document.querySelector('#sh-act [data-sact="close"]')); return { s: s.color + "|" + s.backgroundColor, c: c.color + "|" + c.backgroundColor, icon: !!document.querySelector('#sh-act [data-sact="interrupt"] i') }; })()`);
  check('interrupt: Stop turn drugorzędny (bez czerwieni), odróżniony od Close ikoną', look.icon && !/242, 107, 94/.test(look.s), JSON.stringify(look));
  await shot('arkusz');
  await clickAt('#sh-act [data-sact="interrupt"]');
  const ip = await ev(nocPosts('/api/interrupt'));
  vw = await ev(NOC_VIEW);
  check('interrupt: Stop turn → POST /api/interrupt {id:"p:0:2"}, toast „Stopped the turn”', ip.length === 1 && ip[0].body && ip[0].body.id === 'p:0:2' && vw.toast === 'Stopped the turn' && !vw.sheet, JSON.stringify({ ip, toast: vw.toast }));
  await sleep(1700);
  p = await hold('#list .r[data-id="c:77aa"]', 650); await release(p, 300);
  vw = await ev(NOC_VIEW);
  check('interrupt: agent bez canInterrupt (c:, w tle) — w arkuszu brak Stop turn', vw.sheet && vw.sheetAct.join('|') === 'Follow|Close', JSON.stringify(vw.sheetAct));
  await scrimTap();
  await sleep(1700);   // odczyt po przerwaniu: agent bezczynny, zwinięty w „N idle ›” (K0-57)
  await ev(`(function () { var e = document.querySelector("#list .ir"); if (e) document.getElementById("list").scrollTop = Math.max(0, e.offsetTop - 200); return true; })()`); await sleep(200);
  await clickAt('#list .ir');
  await ev(`(function () { var e = document.querySelector('#list .r[data-id="p:0:2"]'); if (e) document.getElementById("list").scrollTop = Math.max(0, e.offsetTop - 200); return true; })()`); await sleep(200);
  p = await hold('#list .r[data-id="p:0:2"]', 650);
  if (!p) { check('interrupt: przerwany agent na liście (rozwinięte „idle”)', false, JSON.stringify(await ev(`Array.prototype.map.call(document.querySelectorAll("#list > [data-k]"), function (e) { return e.dataset.k; })`))); return; }
  await release(p, 300);
  vw = await ev(NOC_VIEW);
  check('interrupt: po przerwaniu (agent bezczynny) przycisku już nie ma', vw.sheet && vw.sheetAct.indexOf('Stop turn') < 0, JSON.stringify(vw.sheetAct));
  await scrimTap();
}

/** `projectsold`: demon bez pól projektów — brak opcji Projects, lista jak dziś; demon z projektami, który odmawia (400), wraca do Recent. */
async function nocOldFlow(v, { ev, until, check, clickAt }) {
  await ev(nocStub({ projects: false }));
  await sleep(1800);
  await clickAt('.tab[data-tab="settings"]');
  let vw = await ev(NOC_VIEW);
  check('projectsold: Sort bez „Projects” (Recent*, By state)', vw.sort.join(',') === 'recent*,state', JSON.stringify(vw.sort));
  await clickAt('.tab[data-tab="agents"]'); await clickAt('#ovlist');
  vw = await ev(NOC_VIEW);
  const rows = await ev(`Array.prototype.map.call(document.querySelectorAll("#list .r[data-id]"), function (e) { return e.dataset.id; }).join(",")`);
  check('projectsold: lista jak dziś (bez nagłówków projektów, wszystkie wiersze)', vw.heads.length === 0 && rows.split(',').length === 4, rows);
  // nowy demon, który odmawia list.sort "project": strona wraca do Recent bez błędu
  await ev(nocStub({ sort400: true }));
  await sleep(1800);
  await clickAt('.tab[data-tab="settings"]');
  await ev(`document.querySelector('[data-set="lsort"][data-v="project"]').scrollIntoView({ block: "center" }), document.getElementById("stage").scrollTop = 0, true`);
  await clickAt('[data-set="lsort"][data-v="project"]');
  await sleep(500);
  vw = await ev(NOC_VIEW);
  check('projectsold: 400 na list.sort "project" → z powrotem Recent, bez toastu błędu', vw.sort.join(',') === 'recent*,state,project' && !(vw.toastOn && /not|fail|error/i.test(vw.toast)), JSON.stringify({ sort: vw.sort, toast: vw.toast }));
}

const VARIANTS = [
  { name: 'window', mo: { surface: 'window', lang: 'en', build: BUILD }, launcher: true,
    expect: { surface: 'window', lang: 'en', monitor: true, config: false, banner: 'Deck is waiting for you', noEngine: 'Speech recognition is not available on this Mac.' } },
  { name: 'module', mo: { surface: 'module', lang: 'pl', build: BUILD }, launcher: true,
    expect: { surface: 'module', lang: 'pl', monitor: true, config: false, banner: 'Deck czeka na Ciebie', noEngine: 'Rozpoznawanie mowy jest niedostępne na tym Macu.' } },
  { name: 'legacy', mo: null, config: { status: 200, body: { owner: { name: null }, language: 'en' } }, launcher: false,
    expect: { surface: null, lang: 'en', monitor: false, config: true } },
  { name: 'nolang', mo: { surface: 'window', build: BUILD }, config: { status: 403, body: { ok: false, error: 'peer-unknown' } }, quick: true,
    expect: { surface: 'window', lang: 'pl', monitor: true, config: true } },
  // test w przeglądarce bez hosta (spec D1 §6.3): ?surface=window daje style okna, ale lease dalej prowadzi odczyt strony (bez monitor=1)
  { name: 'query', mo: null, query: '?surface=window', config: { status: 501, body: { ok: false, error: 'config unavailable' } }, quick: true,
    expect: { surface: 'window', lang: 'pl', monitor: false, config: true } },
  // WP1-F2: głos przy hoście (pola D1 §7.7 z błędnymi typami obok poprawnych), ambient w oknie i na module
  { name: 'voice', mo: { surface: 'window', lang: 'pl', build: BUILD, voice: false, voiceInfo: { backend: 'auto', engine: null, reason: 'mic-denied', maxMs: 60000, partial: true },
      shot: 'yes', shotInfo: 'granted', pick: 1 }, flow: 'voice',
    expect: { surface: 'window', lang: 'pl', monitor: true, config: false } },
  { name: 'ambient', mo: { surface: 'window', lang: 'pl', build: BUILD }, flow: 'ambient',
    expect: { surface: 'window', lang: 'pl', monitor: true, config: false } },
  { name: 'ambmod', mo: { surface: 'module', lang: 'pl', build: BUILD }, flow: 'ambmod',
    expect: { surface: 'module', lang: 'pl', monitor: true, config: false } },
  // medalion peta przy hoście z głosem: moduł i okno, start w wygaszaczu; bez hosta tor strony (whisper w demonie)
  { name: 'medmod', mo: { surface: 'module', lang: 'pl', build: BUILD, voice: true, voiceInfo: VOICE_ON }, query: '?ambient=1', flow: 'med',
    expect: { surface: 'module', lang: 'pl', monitor: true, config: false } },
  { name: 'medwin', mo: { surface: 'window', lang: 'pl', build: BUILD, voice: true, voiceInfo: VOICE_ON }, query: '?ambient=1', flow: 'med',
    expect: { surface: 'window', lang: 'pl', monitor: true, config: false } },
  { name: 'medweb', mo: null, config: { status: 200, body: { owner: { name: null }, language: 'pl' } }, flow: 'medweb',
    expect: { surface: null, lang: 'pl', monitor: false, config: true } },
  // demo „agent kończy, następny pyta”: moduł ze startem z Ustawień (głos hosta), okno bez hosta z ?demo=1, moduł bez głosu (przykładowe nagranie)
  { name: 'demo', group: 'demo', mo: { surface: 'module', lang: 'pl', build: BUILD, voice: true, voiceInfo: VOICE_ON }, flow: 'demo',
    expect: { surface: 'module', lang: 'pl', monitor: true, config: false } },
  { name: 'demowin', group: 'demo', mo: null, query: '?demo=1&surface=window', config: { status: 200, body: { owner: { name: null }, language: 'en' } }, flow: 'demourl',
    expect: { surface: 'window', lang: 'pl', monitor: false } },
  { name: 'demoscript', group: 'demo', mo: { surface: 'module', lang: 'pl', build: BUILD, voice: false, voiceInfo: { backend: 'auto', engine: null, reason: 'no-engine', maxMs: 60000 } },
    query: '?demo=1&ambient=1', flow: 'demourl', expect: { surface: 'module', lang: 'pl', monitor: true } },
  // NOC-B (WP-NOC K.9): projekty, uruchamianie agentów, Stop turn; demon bez pól projektów
  { name: 'projects', group: 'noc', mo: { surface: 'module', lang: 'en', build: BUILD, voice: false, voiceInfo: { backend: 'auto', engine: null, reason: 'no-engine', maxMs: 60000 } },
    query: '?demo=1&scene=projects', flow: 'nocprojects', expect: { surface: 'module', lang: 'en', monitor: true } },
  { name: 'spawn', group: 'noc', mo: { surface: 'module', lang: 'en', build: BUILD }, flow: 'nocspawn', expect: { surface: 'module', lang: 'en', monitor: true, config: false } },
  { name: 'interrupt', group: 'noc', mo: { surface: 'module', lang: 'en', build: BUILD }, flow: 'nocinterrupt', expect: { surface: 'module', lang: 'en', monitor: true, config: false } },
  { name: 'projectsold', group: 'noc', mo: { surface: 'module', lang: 'en', build: BUILD }, flow: 'nocold', expect: { surface: 'module', lang: 'en', monitor: true, config: false } },
];

async function main() {
  const chrome = findChrome();
  if (!chrome) {
    console.log(process.env.CHROME_PATH ? `T-INT-3 NOT_RUN: CHROME_PATH=${process.env.CHROME_PATH} nie jest plikiem wykonywalnym`
      : 'T-INT-3 NOT_RUN: nie znaleziono Chrome/Chromium (ustaw CHROME_PATH)');
    return NOT_RUN;
  }
  const temp = mkdtempSync(join(tmpdir(), 't-int-3-'));
  if (shotsDir) mkdirSync(shotsDir, { recursive: true });
  const file = join(temp, 'board.html');
  writeFileSync(file, pageHtml());
  const child = spawn(chrome, ['--headless=new', `--user-data-dir=${join(temp, 'profile')}`, '--remote-debugging-pipe',
    '--no-first-run', '--no-default-browser-check', '--use-mock-keychain', '--password-store=basic', '--disable-background-networking',
    '--disable-component-update', '--disable-sync', '--disable-extensions', '--disable-default-apps', '--mute-audio', '--metrics-recording-only',
    '--no-service-autorun', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  let stderr = '', spawnError = null;
  child.stderr.on('data', (d) => { stderr = (stderr + d).slice(-4000); });
  // proces, który od razu znika (zły plik, brak trybu headless): błędy rury i spawn nie wywracają skryptu, kończą się NOT_RUN
  child.on('error', (error) => { spawnError = error; });
  for (const fd of [3, 4]) child.stdio[fd]?.on('error', () => {});
  const exited = new Promise((r) => child.on('close', r));
  const cleanup = async () => {
    if (child.exitCode == null && child.signalCode == null && !spawnError) {
      child.kill('SIGTERM'); await Promise.race([exited, sleep(3000)]);
      if (child.exitCode == null && child.signalCode == null) child.kill('SIGKILL');
    }
    rmSync(temp, { recursive: true, force: true });
  };
  for (const sig of ['SIGINT', 'SIGTERM']) process.on(sig, () => { cleanup().finally(() => process.exit(1)); });
  const report = [];
  try {
    const cdp = new Cdp(child);
    try {
      await Promise.race([cdp.send('Browser.getVersion'),
        exited.then(() => { throw new Error(spawnError ? spawnError.message : `proces zakończył się (kod ${child.exitCode})`); })]);
    } catch (error) { console.log(`T-INT-3 NOT_RUN: Chrome nie odpowiada przez --remote-debugging-pipe (${error.message}) ${stderr.split('\n').slice(-3).join(' ')}`); return NOT_RUN; }
    const url = pathToFileURL(file).href;
    for (const v of VARIANTS) {
      if (only && v.name !== only && v.group !== only) continue;
      try { await runVariant(cdp, url, v, report); }
      catch (error) { report.push({ variant: v.name, name: 'przebieg bez wyjątku', ok: false, detail: error.message }); }
    }
  } finally { await cleanup(); }
  let failed = 0;
  for (const name of [...new Set(report.map((r) => r.variant))]) {
    const rows = report.filter((r) => r.variant === name), bad = rows.filter((r) => !r.ok);
    failed += bad.length;
    console.log(`\n[${name}] ${bad.length ? 'FAIL' : 'PASS'} (${rows.length - bad.length}/${rows.length})`);
    for (const r of rows) console.log(`  ${r.ok ? 'ok  ' : 'FAIL'} ${r.name}${r.detail && (!r.ok || process.env.T3_VERBOSE) ? ` — ${r.detail}` : ''}`);
  }
  if (shotsDir) console.log(`\nzrzuty: ${shotsDir}`);
  console.log(`\nT-INT-3 ${failed || !report.length ? 'FAIL' : 'PASS'}: ${report.length - failed}/${report.length} sprawdzeń`);
  return failed || !report.length ? 1 : 0;
}

process.exitCode = await main();
