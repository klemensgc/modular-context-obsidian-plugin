/** WP1-F1 · statyczne asercje na tekście strony tablicy (`DOCK_PAGE_HTML`, K0-29; spec D1 v2 §8.1 wiersz `dock-page.static.test.ts`,
 *  spec D3 v2 W8/W11). Bez przeglądarki: parsowanie skryptów (`vm.Script`, bez wykonania), reguły CSS per powierzchnia, jedno źródło
 *  prawdy o powierzchni i języku, `monitor=1` tylko przy hoście, tabela `tr()` pl/en, `askPump` z limitem 2 min. Zachowanie w żywym
 *  silniku (style wyliczone, zaznaczanie myszą, rogi, baner) sprawdza T-INT-3: `node packages/daemon/scripts/t-int-3.mjs`.
 *  Kolejne pakiety F (kolejka `dock-page.ts`) dopisują tu swoje asercje. WP1-F2: zdolności hosta (`capsRead`, `__moCaps`),
 *  `voiceOk()` w pięciu bramkach mikrofonu i w wyglądzie `#m-mic`, tor natywny `rec.native` + `__moVoice` (spec D1 v2 §3.4, §7.7), ambient
 *  w oknie Maca domyślnie wyłączony (K0-29b). */
import test from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import { DOCK_PAGE_HTML } from "./dock-page";

const HTML = DOCK_PAGE_HTML;
const W = 'html[data-surface="window"]';
const M = 'html[data-surface="module"]';

type Script = { attrs: string; body: string };
function scripts(html: string): Script[] {
  return [...html.matchAll(/<script([^>]*)>([\s\S]*?)<\/script>/g)].map((m) => ({ attrs: m[1], body: m[2] }));
}
/** Główny IIFE tablicy: skrypt z `var BUILD = "__MC_DOCK_BUILD__"`. */
function mainScript(): string {
  const found = scripts(HTML).filter((s) => s.body.includes('var BUILD = "__MC_DOCK_BUILD__"'));
  assert.equal(found.length, 1, "dokładnie jeden skrypt z BUILD");
  return found[0].body;
}

/** Kod bez komentarzy i bez treści literałów (napis → "", wyrażenie regularne → /r/): do szukania słów kluczowych. Heurystyka
 *  regex/dzielenie jak w tokenizerach (poprzedni znak znaczący albo słowo kluczowe); wynik musi się dalej parsować (test niżej). */
function stripJs(code: string): string {
  let out = "", prev = "", i = 0;
  const n = code.length;
  while (i < n) {
    const c = code[i], d = code[i + 1];
    if (c === "/" && d === "/") { while (i < n && code[i] !== "\n") i++; continue; }
    if (c === "/" && d === "*") { const e = code.indexOf("*/", i + 2); i = e < 0 ? n : e + 2; out += " "; continue; }
    if (c === '"' || c === "'" || c === "`") {
      let j = i + 1;
      while (j < n && code[j] !== c) { if (code[j] === "\\") j++; j++; }
      out += c + c; i = j + 1; prev = c; continue;
    }
    if (c === "/" && (prev === "" || "(,=:[!&|?{};+-*%<>~^".includes(prev) || /\b(return|typeof|case|in|of|new|delete|void|throw)$/.test(out.slice(-12).trimEnd()))) {
      let j = i + 1, cls = false;
      while (j < n && code[j] !== "\n") {
        const ch = code[j];
        if (ch === "\\") { j += 2; continue; }
        if (ch === "[") cls = true; else if (ch === "]") cls = false; else if (ch === "/" && !cls) break;
        j++;
      }
      j++;
      while (j < n && /[a-z]/i.test(code[j])) j++;
      out += "/r/"; i = j; prev = "/"; continue;
    }
    out += c;
    if (!/\s/.test(c)) prev = c;
    i++;
  }
  return out;
}

type Rule = { selectors: string[]; decls: Record<string, string>; at: string | null };
/** Reguły arkusza (komentarze usunięte, `@media`/`@supports` rozwinięte, `@keyframes` pominięte), w kolejności źródła. */
function cssRules(css: string): Rule[] {
  const rules: Rule[] = [];
  const walk = (text: string, at: string | null) => {
    let i = 0;
    while (i < text.length) {
      const open = text.indexOf("{", i);
      if (open < 0) break;
      const head = text.slice(i, open).trim();
      let depth = 1, j = open + 1;
      while (j < text.length && depth) { if (text[j] === "{") depth++; else if (text[j] === "}") depth--; j++; }
      const body = text.slice(open + 1, j - 1);
      if (/^@(media|supports)\b/.test(head)) walk(body, head);
      else if (!head.startsWith("@")) {
        const decls: Record<string, string> = {};
        for (const part of body.split(";")) {
          const k = part.indexOf(":");
          if (k > 0) decls[part.slice(0, k).trim().toLowerCase()] = part.slice(k + 1).trim();
        }
        rules.push({ selectors: head.split(",").map((s) => s.trim().replace(/\s+/g, " ")), decls, at });
      }
      i = j;
    }
  };
  walk(css.replace(/\/\*[\s\S]*?\*\//g, ""), null);
  return rules;
}
function sheet(): Rule[] {
  const m = /<style>([\s\S]*?)<\/style>/.exec(HTML);
  assert.ok(m, "brak <style>");
  return cssRules(m[1]);
}
/** Ostatnia (wygrywająca w kolejności) wartość `prop` dla dokładnie tego selektora poza `@media`. */
function valueFor(rules: Rule[], selector: string, prop: string): string | null {
  let v: string | null = null;
  for (const r of rules) if (!r.at && r.selectors.includes(selector) && r.decls[prop] != null) v = r.decls[prop];
  return v;
}
/** Selektor tego samego elementu w oknie Maca: `html` → `html[data-surface="window"]`, reszta z przedrostkiem. */
const inWindow = (s: string) => (s === "html" ? W : `${W} ${s}`);
/** Źródło funkcji `name` z głównego IIFE (wcięcie 2 spacje): jedna linia albo do zamykającego `\n  }`; dokładnie jedna definicja. */
function fnSrc(main: string, name: string): string {
  const head = `\n  function ${name}(`;
  const i = main.indexOf(head);
  assert.ok(i >= 0, `brak funkcji ${name}`);
  assert.equal(main.indexOf(head, i + 1), -1, `dwie funkcje ${name}`);
  const eol = main.indexOf("\n", i + 1), line = main.slice(i + 1, eol);
  if (!line.trimEnd().endsWith("{")) return line;
  const end = main.indexOf("\n  }\n", i);
  assert.ok(end > i, `koniec funkcji ${name}`);
  return main.slice(i + 1, end + 4);
}
/** Tabela `TR` strony jako obiekt (bez wykonywania reszty skryptu). */
function trTable(main: string): Record<string, Record<string, string>> {
  const m = /\n  var TR = (\{[\s\S]*?\n  \});\n/.exec(main);
  assert.ok(m, "brak tabeli TR");
  return JSON.parse(JSON.stringify(vm.runInNewContext(`(${m[1]})`)));
}

test("strona: jeden znacznik budowy, każdy <script> się parsuje, główny IIFE w ES5 (bez let/const/=>)", () => {
  assert.equal(HTML.split("__MC_DOCK_BUILD__").length - 1, 1);
  const all = scripts(HTML);
  assert.ok(all.length >= 2);
  for (const [i, s] of all.entries()) assert.doesNotThrow(() => new vm.Script(s.body, { filename: `script-${i}${s.attrs}` }), `skrypt ${i}${s.attrs}`);
  const code = stripJs(mainScript());
  // samokontrola skanera: kod bez literałów i komentarzy dalej jest poprawnym skryptem
  assert.doesNotThrow(() => new vm.Script(code, { filename: "main-stripped" }));
  assert.ok(!/\blet\b/.test(code), "let w głównym IIFE");
  assert.ok(!/\bconst\b/.test(code), "const w głównym IIFE");
  assert.ok(!/=>/.test(code), "funkcja strzałkowa w głównym IIFE");
  // skaner widzi słowa kluczowe w kodzie (a nie w napisie czy komentarzu)
  assert.ok(/\blet\b/.test(stripJs('var a = 1; let b = "const x => 1"; // const')));
  assert.ok(!/\bconst\b|=>/.test(stripJs('var a = "const"; /* => */ var r = /=>/g; // const')));
});

test("powierzchnia i język mają jedno źródło: moHost()/SURFACE/LANG w bloku powierzchni, atrybut html ustawiany raz", () => {
  const main = mainScript();
  const start = main.indexOf("surfaces (K0-29");
  const end = main.indexOf("var stage = $(");
  assert.ok(start > 0 && end > start, "blok powierzchni na początku głównego IIFE");
  // __mo.surface i __mo.lang czytane wyłącznie w bloku (także nie w silnikach animacji)
  for (const s of scripts(HTML)) {
    const code = stripJs(s.body);
    if (s.body !== main) assert.ok(!/__mo\b/.test(code), `__mo poza głównym skryptem: ${s.attrs}`);
  }
  for (const m of main.matchAll(/__mo\.(surface|lang)\b/g)) assert.ok(m.index! > start && m.index! < end, `__mo.${m[1]} poza blokiem powierzchni`);
  assert.equal(main.split("function moHost()").length - 1, 1);
  assert.match(main, /function moHost\(\) \{ return !!\(window\.__mo && window\.__mo\.surface\); \}/);
  // jedna wartość: SURFACE deklarowane raz i nigdy nie przypisywane ponownie; zapas ?surface= jeden, tylko bez hosta
  assert.equal(main.split("var SURFACE =").length - 1, 1);
  assert.ok(!/[^\w.]SURFACE\s*=[^=]/.test(main.replace("var SURFACE =", "")), "drugie przypisanie SURFACE");
  assert.equal(HTML.split("[?&]surface=").length - 1, 1);
  assert.equal(HTML.split('setAttribute("data-surface"').length - 1, 1);
  assert.match(main, /if \(SURFACE\) document\.documentElement\.setAttribute\("data-surface", SURFACE\);/);
  // CSS zna tylko dwie wartości atrybutu
  const values = new Set([...HTML.matchAll(/\[data-surface="([^"]*)"\]/g)].map((m) => m[1]));
  assert.deepEqual([...values].sort(), ["module", "window"]);
  // język: __mo.lang tylko przez langOk, zapas GET /api/config z nagłówkiem, raz przy starcie i tylko bez języka od hosta
  assert.match(main, /var LANG_HOST = moHost\(\) && langOk\(window\.__mo\.lang\), LANG = LANG_HOST \? window\.__mo\.lang : "en";/);
  assert.match(main, /fetch\("\/api\/config", \{ cache: "no-store", headers: \{ "X-MC-Dock": "1" \} \}\)/);
  assert.equal(main.split('fetch("/api/config"').length - 1, 1);
  assert.match(main, /\n  if \(!LANG_HOST\) langFetch\(\);\n/);
});

test("okno Maca: każde cursor:none oraz user-select/touch-action:none z html,body mają zdjęcie pod html[data-surface=window]", () => {
  const rules = sheet();
  // dzisiejszy moduł (bez atrybutu) bez zmian: html,body dalej bez kursora, zaznaczania i przesuwania przeglądarki
  for (const s of ["html", "body"]) {
    assert.equal(valueFor(rules, s, "cursor"), "none", `${s} cursor`);
    assert.equal(valueFor(rules, s, "user-select"), "none", `${s} user-select`);
    assert.equal(valueFor(rules, s, "-webkit-user-select"), "none", `${s} -webkit-user-select`);
    assert.equal(valueFor(rules, s, "touch-action"), "none", `${s} touch-action`);
  }
  // każdy selektor z cursor:none (html, body, pola kart, czatu i zwierzaka — i każdy przyszły) ma regułę okna z widocznym kursorem
  const hidden = rules.filter((r) => r.decls.cursor === "none").flatMap((r) => r.selectors).filter((s) => !s.startsWith("html[data-surface"));
  assert.ok(hidden.length >= 6, `za mało selektorów z cursor:none: ${hidden.join(" | ")}`);
  for (const s of hidden) {
    const v = valueFor(rules, inWindow(s), "cursor");
    assert.ok(v && v !== "none", `brak kursora w oknie dla „${s}”`);
  }
  for (const s of ["html", "body"]) {
    for (const p of ["user-select", "-webkit-user-select", "touch-action"]) {
      const v = valueFor(rules, inWindow(s), p);
      assert.ok(v && v !== "none", `brak zdjęcia ${p} w oknie dla „${s}”`);
    }
  }
  // nic pod oknem nie ukrywa kursora ani nie blokuje zaznaczania
  for (const r of rules.filter((x) => x.selectors.some((s) => s.startsWith(W)))) {
    assert.notEqual(r.decls.cursor, "none");
    assert.notEqual(r.decls["user-select"], "none");
  }
});

// Czcionka na module ≥15 px (opisy, meta, mono), ≥16 px dla funkcji (przyciski, chipy, segmenty).
// Wyjątki celowe (audyt FONTY §3, decyzja 21): zegar w rogu (14 px) i toast (14 px, z przyciskiem Undo 13 px) — bez zmian.
const FONT_EXEMPT = new Set(["#clock", "#toast", "#toast .u"]);
const FONT_FUNC = [".bt", ".nu .btn", ".seg .sgb", ".r .rvb", ".mbs .mb .chip", ".mbs .mb .more", "#m-send", "#ovlist", "#ovfocus", ".ir", "#fneed", "#spw .spv .pv", "#ask .dc .tx .amic.avb .lb", "#alarm .ah", ".mbs .mbr .bt"];
test("moduł: każda czcionka arkusza ≥15 px (funkcje ≥16 px), margines rogów --mo-safe ≥24 px użyty w regułach modułu", () => {
  const rules = sheet();
  const small: string[] = [];
  for (const r of rules) {
    if (r.selectors.every((x) => FONT_EXEMPT.has(x))) continue;
    const min = r.selectors.some((x) => FONT_FUNC.includes(x)) ? 16 : 15;
    for (const p of ["font", "font-size"]) {
      const v = r.decls[p];
      if (v == null) continue;
      const m = /(?:^|\s)(\d+(?:\.\d+)?)px/.exec(v);
      if (m && parseFloat(m[1]) < min) small.push(`${r.selectors.join(",")} { ${p}: ${v} } < ${min}`);
    }
  }
  assert.deepEqual(small, [], "czcionka poniżej minimum (15 px, funkcje 16 px)");
  for (const x of FONT_FUNC) assert.ok(rules.some((r) => r.selectors.includes(x)), "nie ma reguły " + x);
  const safe = valueFor(rules, M, "--mo-safe");
  assert.ok(safe, "brak --mo-safe na module");
  assert.ok(parseFloat(safe) >= 24 && /px$/.test(safe), `--mo-safe = ${safe}`);
  const users = rules.filter((r) => r.selectors.every((s) => s.startsWith(`${M} `)) && Object.values(r.decls).some((v) => v.includes("var(--mo-safe)")));
  assert.ok(users.length >= 1, "żadna reguła modułu nie używa --mo-safe");
  assert.equal(valueFor(rules, `${M} #clock`, "right"), "var(--mo-safe)");
});

test("monitor=1 tylko przy hoście: odczyt /api/agents przez AGENTS_URL, bez drugiego adresu", () => {
  const main = mainScript();
  assert.match(main, /var AGENTS_URL = moHost\(\) \? "\/api\/agents\?monitor=1" : "\/api\/agents";/);
  assert.match(main, /fetch\(AGENTS_URL, \{ cache: "no-store" \}\)/);
  assert.equal(HTML.split('fetch("/api/agents').length - 1, 0, "fetch /api/agents z pominięciem AGENTS_URL");
  assert.equal(HTML.split("monitor=1").length - 1, 1);
});

test("tr(): pl i en mają te same klucze i te same zmienne, każdy klucz użyty w stronie jest w tabeli", () => {
  const main = mainScript();
  const m = /\n  var TR = (\{[\s\S]*?\n  \});\n/.exec(main);
  assert.ok(m, "brak tabeli TR");
  const table = vm.runInNewContext(`(${m[1]})`) as Record<string, Record<string, unknown>>;
  assert.deepEqual(Object.keys(table).sort(), ["en", "pl"]);
  const pl = Object.keys(table.pl).sort(), en = Object.keys(table.en).sort();
  assert.ok(pl.length > 0);
  assert.deepEqual(en, pl, "różne klucze pl/en");
  const vars = (s: string) => [...s.matchAll(/\{(\w+)\}/g)].map((x) => x[1]).sort();
  for (const k of pl) {
    for (const l of ["pl", "en"]) assert.ok(typeof table[l][k] === "string" && (table[l][k] as string).trim(), `${l}.${k} pusty`);
    assert.deepEqual(vars(table.en[k] as string), vars(table.pl[k] as string), `zmienne ${k}`);
  }
  // klucze dosłowne: tr("a.b") albo tr("a.b", vars); klucze składane z przedrostka (tr("voice.reason." + r)) — tylko ten jeden, test głosu niżej
  const used = new Set([...main.matchAll(/\btr\("([^"]+)"\s*[,)]/g)].map((x) => x[1]));
  assert.deepEqual([...new Set([...main.matchAll(/\btr\("([^"]+)"\s*\+/g)].map((x) => x[1]))], ["voice.reason."]);
  assert.ok(used.size > 0);
  for (const k of used) assert.ok(pl.includes(k), `tr("${k}") bez wpisu w tabeli`);
  assert.equal(main.split("function tr(").length - 1, 1);
});

test("askPump: otwarty launcher #task trzyma kartę najwyżej 2 min od ostatniego wejścia, potem baner nad nakładką", () => {
  const main = mainScript();
  assert.match(main, /ASK_TASK_WAIT = 120000/);
  assert.match(main, /function taskOpen\(\) \{ var t = \$\("task"\); return !!\(t && t\.classList\.contains\("on"\)\); \}/);
  assert.match(main, /return on && Date\.now\(\) - taskInAt < ASK_TASK_WAIT;/);
  // przejście launchera (otwarcie) liczone przy każdym przebiegu, także przy pustej kolejce — pierwsza linia askPump
  assert.match(main, /function askPump\(\) \{\n    var held = taskHeld\(\);\n/);
  assert.match(main, /if \(taskOpen\(\)\) \{ if \(held\) askBanRefresh\(\); else askBanSet\(askFirst\(\)\); return; \}/);
  for (const k of ["pointerdown", "keydown", "input", "wheel"]) assert.ok(main.includes(`"${k}"`), k);
  assert.match(HTML, /<div id="askban" role="button" data-aact="ban">/);
  assert.match(main, /tr\("ask\.waiting", \{ p: f\.a\.name \|\| f\.a\.id \}\)/);
  // baner nad launcherem (z-index #ask = 6), cel dotykowy 68 px, w marginesach rogów
  const rules = sheet();
  assert.equal(valueFor(rules, "#askban", "z-index"), "7");
  assert.equal(valueFor(rules, "#askban", "height"), "68px");
  for (const p of ["left", "right", "top"]) assert.ok(parseFloat(valueFor(rules, "#askban", p) ?? "0") >= 24, p);
});

/* ---------- WP1-F2: głos i host (spec D1 v2 §3.4, §7.7, §11; K0-22, K0-22a, K0-29b) ---------- */

/** Wartości `voiceInfo.reason` z kontraktu mostu (spec D1 v2 §7.7, bez `null`). */
const SPEC_REASONS = ["no-mic", "mic-denied", "speech-denied", "model-missing", "server-consent-missing", "whisper-unavailable", "off", "no-engine"];

test("głos: pięć bramek mikrofonu i wygląd #m-mic przez voiceOk(); transcription tylko w voiceOk (tor bez hosta), getUserMedia tylko bez hosta", () => {
  const main = mainScript(), code = stripJs(main);
  assert.equal(main.split("function voiceOk()").length - 1, 1);
  assert.match(main, /\n  function voiceOk\(\) \{ return moHost\(\) \? MO_CAPS\.voice === true : !!mcap\(\)\.transcription; \}\n/);
  // żadna bramka nie czyta już commander.transcription sama (też przez zmienną cap)
  assert.equal([...code.matchAll(/\.transcription\b/g)].length, 1, "commander.transcription poza voiceOk()");
  // bramka 1: mikrofon na karcie decyzji (wygaszony z powodem w title przy hoście)
  assert.match(fnSrc(main, "micHtml"), /^  function micHtml\(\) \{ return '<span class="amic' \+ \(voiceOk\(\) \? "" : " dim"\) \+ '"' \+ micTitle\(\) \+ ' data-aact="mic"/);
  // bramka 2: recStart — najpierw voiceOk, przy hoście tor natywny, dopiero potem (bez hosta) getUserMedia
  const rs = fnSrc(main, "recStart");
  assert.match(rs, /^  function recStart\(\) \{\n    if \(rec\) return;\n    if \(!voiceOk\(\)\) \{ note\(voiceWhy\(\)\); return; \}\n    if \(moHost\(\)\) \{ recStartNative\(\); return; \}/);
  assert.equal([...code.matchAll(/getUserMedia\(/g)].length, 1, "getUserMedia poza recStart");
  assert.ok(rs.indexOf("getUserMedia(") > rs.indexOf("recStartNative()"), "getUserMedia przed gałęzią hosta");
  assert.ok(!/getUserMedia|MediaRecorder/.test(fnSrc(main, "recStartNative")));
  // bramka 3: micDownOn (mikrofony czatu, zwierzaka i karty)
  assert.match(fnSrc(main, "micDownOn"), /\n    press\(el\);\n    if \(!voiceOk\(\)\) \{ micDown = null; note\(voiceWhy\(\)\); return; \}\n/);
  // bramki 4 i 5: przycisk modułu (karta decyzji, Master)
  const dok = main.slice(main.indexOf("window.__dokButton = function"), main.indexOf("band gestures"));
  assert.ok(dok.length > 200);
  assert.equal(dok.split('if (!voiceOk()) { micDown = null; note(voiceWhy()); return "no-whisper"; }').length - 1, 2);
  // wygląd #m-mic w Masterze idzie za tym samym stanem
  assert.match(fnSrc(main, "renderChat"), /\n    micDim\(\);\n/);
  const dim = fnSrc(main, "micDim");
  assert.match(dim, /var ok = voiceOk\(\), t = micWhy\(\)/);
  assert.match(dim, /m\.classList\.toggle\("dim", !ok\); m\.title = t;/);
  assert.match(dim, /el\.classList\.toggle\("dim", !ok\); el\.title = t;/);
  // powód: przy hoście tr("voice.reason.<reason>") (brak powodu = no-engine), stary komunikat tylko bez hosta
  assert.equal(main.split("Dictation needs whisper on the Mac").length - 1, 1);
  assert.match(fnSrc(main, "voiceWhy"), /return moHost\(\) \? tr\("voice\.reason\." \+ \(MO_CAPS\.voiceInfo\.reason \|\| "no-engine"\)\) : "Dictation needs whisper on the Mac";/);
  assert.match(fnSrc(main, "micWhy"), /return voiceOk\(\) \|\| !moHost\(\) \? "" : voiceWhy\(\);/);
  assert.match(fnSrc(main, "micTitle"), /' title="' \+ esc\(t\) \+ '"'/);
});

test("zdolności hosta: capsRead() defensywnie — brak albo zły typ pola = brak możliwości, wyjątek = poprzedni stan, aktualizacja tylko obecnych kluczy", () => {
  const main = mainScript();
  const start = main.indexOf("surfaces (K0-29"), end = main.indexOf("var stage = $(");
  const a = main.indexOf("\n  var VOICE_REASONS = "), b = main.indexOf("\n  var MO_CAPS = ");
  assert.ok(start < a && a < b && b < end, "zdolności w bloku powierzchni");
  // __mo czytane raz, przy starcie i tylko przy hoście; potem wyłącznie przez __moCaps
  assert.match(main, /\n  var MO_CAPS = capsRead\(moHost\(\) \? window\.__mo : null, null\);\n/);
  assert.equal(main.split("MO_CAPS = capsRead(").length - 1, 2);
  assert.match(main, /\n      MO_CAPS = capsRead\(e, MO_CAPS\);\n      micDim\(\);\n/);
  for (const m of main.matchAll(/window\.__mo\b(?!\w)/g)) assert.ok(m.index! > start && m.index! < end, "window.__mo poza blokiem powierzchni");
  const ctx = vm.createContext({});
  vm.runInContext(main.slice(a, b) + "\nthis.read = capsRead; this.reasons = VOICE_REASONS;", ctx);
  const read = (src: unknown, base: unknown = null) => JSON.parse(JSON.stringify((ctx.read as (s: unknown, b: unknown) => unknown)(src, base)));
  assert.deepEqual(JSON.parse(JSON.stringify(ctx.reasons)), SPEC_REASONS);
  const NONE = { voice: false, voiceInfo: { reason: null, maxMs: 60000 }, shot: false, shotInfo: { permission: "unknown", mainIsModule: false, relaunchNeeded: false }, pick: false };
  // host bez pól D1 (WP2-08), brak hosta, śmieci: brak możliwości
  for (const src of [null, undefined, 0, "voice", true, [], {}, { surface: "window", lang: "pl", build: "1.0.0.42" }]) assert.deepEqual(read(src), NONE, JSON.stringify(src));
  for (const v of ["true", 1, "yes", {}, null, undefined]) assert.equal(read({ voice: v }).voice, false, `voice=${String(v)}`);
  assert.equal(read({ voice: true }).voice, true);
  for (const k of ["shot", "pick"]) { assert.equal(read({ [k]: "true" })[k], false); assert.equal(read({ [k]: true })[k], true); }
  // voiceInfo: tylko znane powody, maxMs w [1 s, 5 min], inaczej 60 s
  assert.deepEqual(read({ voiceInfo: "x" }).voiceInfo, NONE.voiceInfo);
  assert.deepEqual(read({ voiceInfo: { reason: "bogus", maxMs: "60000" } }).voiceInfo, NONE.voiceInfo);
  assert.deepEqual(read({ voiceInfo: { reason: "mic-denied", maxMs: 29000, engine: "whisper" } }).voiceInfo, { reason: "mic-denied", maxMs: 29000 });
  for (const ms of [NaN, Infinity, -5, 0, 999, 300001, 1e12]) assert.equal(read({ voiceInfo: { maxMs: ms } }).voiceInfo.maxMs, 60000, String(ms));
  for (const r of SPEC_REASONS) assert.equal(read({ voiceInfo: { reason: r } }).voiceInfo.reason, r);
  // shotInfo: permission granted|denied, inaczej unknown; flagi tylko === true
  assert.deepEqual(read({ shotInfo: { permission: "maybe", mainIsModule: 1, relaunchNeeded: "yes" } }).shotInfo, NONE.shotInfo);
  assert.deepEqual(read({ shotInfo: { permission: "denied", mainIsModule: true, relaunchNeeded: true } }).shotInfo, { permission: "denied", mainIsModule: true, relaunchNeeded: true });
  // aktualizacja (__moCaps): zmieniają się tylko obecne klucze, baza nietknięta
  const baseRaw = (ctx.read as (s: unknown, b: unknown) => Record<string, unknown>)({ voice: true, shot: true, pick: true, voiceInfo: { reason: null, maxMs: 29000 } }, null);
  const up = read({ voice: false, voiceInfo: { reason: "model-missing" } }, baseRaw);
  assert.equal(up.voice, false); assert.equal(up.shot, true); assert.equal(up.pick, true);
  assert.deepEqual(up.voiceInfo, { reason: "model-missing", maxMs: 60000 });
  assert.equal(baseRaw.voice, true);
  assert.deepEqual(read({ unknown: 1 }, baseRaw), JSON.parse(JSON.stringify(baseRaw)));
  // wyjątek przy odczycie (getter, Proxy): bez wyjątku, poprzedni stan w całości
  const evil = { voice: false };
  Object.defineProperty(evil, "voiceInfo", { enumerable: true, get() { throw new Error("getter"); } });
  assert.deepEqual(read(evil, baseRaw), JSON.parse(JSON.stringify(baseRaw)));
  const trap = () => { throw new Error("proxy"); };
  const proxy = new Proxy({}, { has: trap, get: trap, getOwnPropertyDescriptor: trap, ownKeys: trap });
  assert.doesNotThrow(() => read(proxy, baseRaw));
  assert.deepEqual(read(proxy, baseRaw), JSON.parse(JSON.stringify(baseRaw)));
  assert.deepEqual(read(proxy), NONE);
});

test("most głosu: rec.native, start/stop/cancel z rid przez jeden handler, __moVoice/__moCaps tylko przy hoście i bez wyjątków", () => {
  const main = mainScript();
  // start: rec.native z rid, which, startedAt (spec D1 §3.4), wiadomość {voice:"start", rid, which, lang, context} (§7.7)
  const start = fnSrc(main, "recStartNative");
  assert.match(start, /var me = rec = \{ native: true, rid: voiceRid\(\), which: micFor, startedAt: Date\.now\(\), ask: micFor === "ask" && askCur \? askCur\.rid : null/);
  assert.match(start, /moPost\(\{ voice: "start", rid: me\.rid, which: me\.which, lang: voiceLang\(\), context: voiceContext\(\[\]\) \}\)/);
  assert.match(start, /\{ rec = null; note\(tr\("voice\.err\.engine-failed"\)\); return; \}/);
  assert.match(start, /if \(vpend\) return;/);
  assert.match(start, /setTimeout\(function \(\) \{ if \(rec === me\) recStop\(\); \}, MO_CAPS\.voiceInfo\.maxMs \+ 3000\)/);
  // stop i odrzucenie: ten sam rid; odrzucenie bez wyniku
  assert.match(fnSrc(main, "recStop"), /\n    if \(me\.native\) \{ moPost\(\{ voice: "stop", rid: me\.rid \}\); voicePending\(me\); return; \}\n/);
  assert.match(fnSrc(main, "recDiscard"), /^  function recDiscard\(\) \{ if \(!rec\) return; if \(rec\.native\) \{ voiceCancel\(rec\); return; \} rec\.discard = true; recStop\(\); \}$/);
  assert.match(fnSrc(main, "voiceCancel"), /\{ moPost\(\{ voice: "cancel", rid: me\.rid \}\); voiceEnd\(me\); micIdle\(\); \}/);
  // po "stop" nagranie czeka w vpend i liczy się do transcribing (askPump trzyma kartę); każde zakończenie odejmuje; strażnik 2 min
  const pend = fnSrc(main, "voicePending");
  assert.match(pend, /vpend = me; transcribing\+\+;/);
  assert.match(pend, /if \(vpend === me\) \{ voiceCancel\(me\); note\(tr\("voice\.err\.engine-failed"\)\); \} \}, VOICE_FINISH_MS\)/);
  assert.match(main, /var vpend = null, VOICE_FINISH_MS = 120000;/);
  assert.match(fnSrc(main, "voiceEnd"), /if \(vpend === me\) \{ vpend = null; transcribing = Math\.max\(0, transcribing - 1\); \}/);
  assert.match(main, /if \(askCur \|\| !askQueue\.length \|\| Date\.now\(\) < askHold \|\| mbusy \|\| rec \|\| transcribing \|\| hueDrag\)/);
  // jeden kanał do hosta: handler ekranik w moPost (try), nigdzie indziej w stronie
  assert.equal(HTML.split("messageHandlers").length - 1, 1);
  assert.match(fnSrc(main, "moPost"), /^  function moPost\(m\) \{ try \{ window\.webkit\.messageHandlers\.ekranik\.postMessage\(m\); return true; \} catch \(err\) \{ return false; \} \}$/);
  // host → strona: jedna definicja każdej funkcji, całe ciało w try, tylko przy hoście i tylko dla obiektu
  for (const f of ["__moVoice", "__moCaps"]) {
    assert.equal(main.split(`window.${f} = function`).length - 1, 1, f);
    assert.match(main, new RegExp(`\\n  window\\.${f} = function \\(e\\) \\{\\n    try \\{\\n      if \\(!moHost\\(\\) \\|\\| !e \\|\\| typeof e !== "object"[^\\n]*\\) return;\\n[\\s\\S]*?\\n    \\} catch \\(err\\) \\{\\}\\n  \\};\\n`), f);
  }
  const mv = main.slice(main.indexOf("window.__moVoice = function"), main.indexOf("window.__moCaps = function"));
  // tylko własne nagranie (rid bieżącego albo oczekującego), wynik tą samą drogą co whisper (voiceText), partial i rec bez skutków
  assert.match(mv, /typeof e\.rid !== "string"\) return;/);
  assert.match(mv, /var me = rec && rec\.native && rec\.rid === e\.rid \? rec : vpend && vpend\.rid === e\.rid \? vpend : null;\n      if \(!me\) return;/);
  assert.match(mv, /if \(e\.state === "busy"\) \{ if \(me === rec\) voicePending\(me\); return; \}/);
  // GLAUKA-ROZMOWA §7.3: the follow-up take (me.auto) ends quietly; every other take says it heard nothing
  assert.match(mv, /if \(text\) voiceText\(me\.which, me\.ask, text\); else if \(!me\.auto\) note\(tr\("voice\.err\.nothing-heard"\)\);/);
  assert.match(mv, /if \(text && e\.error === "too-long"\) toast\(voiceErr\("too-long"\)\);/);
  assert.match(mv, /if \(e\.state === "error" \|\| e\.state === "idle"\) \{\n        voiceEnd\(me\); micIdle\(\);/);
  // "rec" changes nothing; "partial" only feeds the words of Glauka's conversation (GLAUKA-ROZMOWA §8: live words above the medallion)
  assert.ok(!/"rec"\)/.test(mv.replace(/\/\/[^\n]*/g, "")), "rec bez skutków");
  assert.match(mv, /if \(e\.state === "partial"\) \{ if \(me\.which === "pet" && convOn\(\) && typeof e\.text === "string"\) \{ CONV\.words = [^\n]*renderConv\(\); \} return; \}/, "partial tylko do rozmowy");
  // wspólna droga wyniku: whisper w demonie (bez hosta) i host
  assert.match(main, /if \(st === 200 && j && typeof j\.text === "string" && j\.text\.trim\(\)\) voiceText\(me\.which, me\.rid, j\.text\.trim\(\)\);/);
  // odmowy samego mostu bez komunikatu (spec D1 §11), reszta kodów przez tr()
  assert.match(main, /var VOICE_SILENT = \{ "no-gesture": 1, "untrusted-server": 1, "not-author": 1 \};/);
  assert.match(mv, /!Object\.prototype\.hasOwnProperty\.call\(VOICE_SILENT, e\.error\)/);
  // rid i podpowiedzi zgodne z walidacją hosta (rid ^[a-z0-9]{8,32}$, context ≤100 haseł po ≤64 znaki), język pl-PL/en-US
  const rid = vm.runInNewContext(`${fnSrc(main, "voiceRid")}; voiceRid`) as () => string;
  const rids = new Set(Array.from({ length: 300 }, () => rid()));
  for (const r of rids) assert.match(r, /^[a-z0-9]{8,32}$/);
  assert.ok(rids.size >= 299, "rid się powtarza");
  const ctxFn = vm.runInNewContext(`${fnSrc(main, "voiceContext")}; voiceContext`) as (l: unknown) => string[];
  const many = Array.from({ length: 150 }, (_, i) => `projekt-${i}`);
  const out = JSON.parse(JSON.stringify(ctxFn([" planner ", "planner", "x".repeat(100), 5, null, "dwie\nlinie  i  spacje", "", "   ", ...many])));
  assert.equal(out.length, 100);
  assert.deepEqual(out.slice(0, 3), ["planner", "x".repeat(64), "dwie linie i spacje"]);
  for (const s of out) assert.ok(typeof s === "string" && s.length >= 1 && s.length <= 64 && !/\n/.test(s));
  assert.equal(new Set(out).size, out.length);
  for (const bad of [null, "planner", { 0: "a" }, 7]) assert.deepEqual(JSON.parse(JSON.stringify(ctxFn(bad))), []);
  assert.match(fnSrc(main, "voiceLang"), /return LANG === "en" \? "en-US" : "pl-PL";/);
});

test("teksty głosu: każdy powód z kontraktu mostu ma voice.reason.* w pl i en, kody błędów przez tr()", () => {
  const main = mainScript(), table = trTable(main);
  for (const r of SPEC_REASONS) for (const l of ["pl", "en"]) assert.ok(table[l][`voice.reason.${r}`], `${l}: voice.reason.${r}`);
  const err = fnSrc(main, "voiceErr");
  assert.match(err, /if \(VOICE_REASONS\.indexOf\(code\) >= 0\) return tr\("voice\.reason\." \+ code\);/);
  assert.match(err, /return tr\("voice\.err\.engine-failed"\);\n  \}$/);
  assert.match(err, /tr\("voice\.err\.too-long", \{ s: Math\.round\(MO_CAPS\.voiceInfo\.maxMs \/ 1000\) \}\)/);
  for (const k of ["voice.err.busy", "voice.err.nothing-heard", "voice.err.too-long", "voice.err.engine-failed", "amb.window"]) assert.ok(table.pl[k] && table.en[k], k);
  // marka: moduleONE dosłownie, bez „ModuleONE”/„ReceptionOS”
  const all = JSON.stringify(table);
  assert.ok(!/ModuleONE|Moduleone|ReceptionOS/.test(all));
});

test("ambient: w oknie Maca domyślnie wyłączony (K0-29b), przełącznik lokalny tylko w oknie, wspólne „Ambient after” bez zmian", () => {
  const main = mainScript();
  assert.match(main, /\n  var AMB_WIN_KEY = "mc-dock-ambient:window", ambWin = false;\n  try \{ ambWin = localStorage\.getItem\(AMB_WIN_KEY\) === "1"; \} catch \(errAW\) \{\}\n/);
  assert.match(fnSrc(main, "ambAuto"), /^  function ambAuto\(\) \{ return SURFACE !== "window" \|\| ambWin; \}$/);
  // jedyne samoczynne wejście w wygaszacz (bezczynność) idzie przez ambAuto(); gesty i ?ambient=1 bez zmian
  assert.equal(main.split("Date.now() - lastTouch > ambientAfter").length - 1, 1);
  // WP-FOCUS F2 (K0-56): ani tarcza, ani alarm nie oddają ekranu wygaszaczowi (focusHold)
  assert.match(main, /\n    if \(!ambient && ambAuto\(\) && !focusHold\(\) && !askCur && !sheetId && !mbusy && !rec && !typing\(\) && !petLive\(\) && data && ambientAfter != null && Date\.now\(\) - lastTouch > ambientAfter\) setAmbient\(true\);\n/);
  // przełącznik: wiersz tylko w oknie, obsługa w tej przeglądarce — bez POST i bez zmiany ambientAfter
  assert.match(fnSrc(main, "renderSettings"), /\(SURFACE === "window" \? '<div class="srow" data-set="ambwin"><div class="lb">' \+ esc\(tr\("amb\.window"\)\) \+ "<\/div>" \+ swHtml\(ambWin\) \+ "<\/div>" : ""\) \+/);
  assert.equal(main.split('data-set="ambwin"').length - 1, 1);
  const a = main.indexOf('} else if (set === "ambwin") {'), b = main.indexOf('} else if (set === "flux") {');
  assert.ok(a > 0 && b > a && b - a < 600, "obsługa ambwin przed flux");
  const h = main.slice(a, b).replace(/\/\/[^\n]*/g, "");
  assert.ok(!/post\(|setAmbientAfter|ambientAfter\s*=|fetch\(/.test(h), "przełącznik okna zmienia ustawienie wspólne");
  assert.match(h, /ambWin = !ambWin;\n      try \{ localStorage\.setItem\(AMB_WIN_KEY, ambWin \? "1" : "0"\); \} catch \(err\) \{\}\n/);
  // ustawienie wspólne zapisuje dalej wyłącznie setAmbientAfter
  assert.equal(main.split('post("/api/settings", { ambientAfterMs').length - 1, 1);
  assert.match(fnSrc(main, "setAmbientAfter"), /post\("\/api\/settings", \{ ambientAfterMs: v \}\);/);
});

test("demo: jedna bramka sieci (fetch w głównym IIFE), atrapa przepuszcza tylko odczyt zwierzaków, bez mostu hosta, localStorage przez lsSet", () => {
  const main = mainScript(), code = stripJs(main);
  // fetch() głównego IIFE to bramka: każde dosłowne fetch(...) strony (odczyty, post, postJ) idzie przez nią, w demo do atrapy
  assert.match(main, /\n  function fetch\(u, init\) \{ return demo\.on \? demoFetch\(String\(u\), init \|\| \{\}\) : window\.fetch\(u, init\); \}\n/);
  assert.equal(code.split("function fetch(").length - 1, 1, "druga funkcja fetch");
  assert.ok(!/\bvar fetch\b|\bfetch\s*=/.test(code.replace(/window\.fetch\s*=/g, "")), "przypisanie do fetch poza window.fetch");
  // window.fetch wprost tylko w bramce i w przepustce atrapy (GET /api/pets, arkusze /assets/pet/)
  assert.equal(code.split("window.fetch(").length - 1, 2);
  assert.match(fnSrc(main, "demoPass"), /return method === "GET" && \(path === "\/api\/pets" \|\| path\.indexOf\("\/assets\/pet\/"\) === 0\);/);
  assert.match(fnSrc(main, "demoFetch"), /if \(demoPass\(method, path\)\) return window\.fetch\(u, init\);/);
  // trasa atrapy: nieznane = 404, nigdy dalej; poza GET tylko POST z odpowiedzią lokalną
  const route = fnSrc(main, "demoRoute");
  assert.ok(!/fetch\(|post\(|postJ\(/.test(route), "atrapa woła sieć");
  assert.match(route, /return \[404, \{ ok: false \}\];\n  \}$/);
  // sekcja demo nie mówi do hosta i nie otwiera mikrofonu strony (głos na żywo idzie zwykłym torem po geście)
  const a = main.indexOf("/* ---------- demo: one agent finishes"), b = main.indexOf("document.addEventListener(\"visibilitychange\", function () { if (!document.hidden) tick(); });");
  assert.ok(a > 0 && b > a, "sekcja demo");
  const sec = stripJs(main.slice(a, b));
  assert.ok(!/moPost\(|messageHandlers|getUserMedia|MediaRecorder|recStart\(/.test(sec), "demo woła most hosta albo mikrofon");
  // zapisy localStorage: lsSet (w demo do pamięci) i jeden przypięty zapis przełącznika okna
  assert.equal(code.split("localStorage.setItem(").length - 1, 2);
  assert.equal(code.split("localStorage.removeItem(").length - 1, 1);
  assert.match(fnSrc(main, "lsSet"), /if \(demo\.on\) \{ demo\.ls\[k\] = v; return; \}/);
  // start tylko na żądanie: ?demo=1 albo wiersz w Ustawieniach
  assert.match(main, /var DEMO_URL = \/\[\?&\]demo=1\(&\|\$\)\/\.test\(location\.search\);/);
  assert.match(main, /\n  if \(DEMO_URL\) demoStart\("url"\); else poll\(\);\n/);
  assert.equal(code.split("demoStart(").length - 1, 4, "wywołania demoStart: definicja, adres, Ustawienia (start i powtórka), pętla");
});

/* ---------- WP-FOCUS F2 (K0-54…K0-58): zamykanie z Undo, obserwacja (tarcza + alarm), bezczynne zwinięte, meta zadań, akcje superagenta ---------- */
/** Kontekst vm z funkcjami głównego IIFE (tylko czyste funkcje; zmienne podaje test). */
function fnCtx(main: string, names: string[], pre: string): Record<string, unknown> {
  const ctx: Record<string, unknown> = {};
  vm.runInNewContext(`${pre}\n${names.map((n) => fnSrc(main, n)).join("\n")}\n${names.map((n) => `this.${n} = ${n};`).join("\n")}`, ctx);
  return ctx;
}
/** Arkusz rundy focus: od nagłówka sekcji do bloku powierzchni. */
function focusCss(): string {
  const a = HTML.indexOf("/* ---------- focus round (K0-54"), b = HTML.indexOf("/* surfaces (K0-29, WP1-F1)");
  assert.ok(a > 0 && b > a, "sekcja CSS rundy focus");
  return HTML.slice(a, b);
}

test("focus: elementy strony raz, cele ≥48 px (Hide/Close 68 px, kropki 48, znacznik 48), bez confirm()/alert(), teksty po angielsku", () => {
  for (const id of ["focus", "fx", "fdots", "fneed", "fneed-t", "alarm", "cfm", "cfm-t", "cfm-s", "ovfocus", "ovfocus-t"]) assert.equal(HTML.split(`id="${id}"`).length - 1, 1, `#${id}`);
  const rules = sheet();
  assert.equal(valueFor(rules, ".r .rvb", "width"), "68px");
  assert.equal(valueFor(rules, ".r .rv", "width"), "138px", "dwa przyciski 68 px + odstęp 2 px");
  assert.equal(valueFor(rules, "#fdots i", "width"), "48px");
  assert.equal(valueFor(rules, "#fdots i", "height"), "48px");
  assert.equal(valueFor(rules, "#fneed", "height"), "48px");
  assert.equal(valueFor(rules, ".ir", "height"), "56px");
  assert.equal(valueFor(rules, ".bt", "height"), "68px");
  assert.equal(valueFor(rules, `${M} #fneed`, "left"), "calc(var(--mo-safe) + 12px)", "znacznik poza rogiem modułu");
  const main = mainScript(), code = stripJs(main);
  assert.ok(!/\bconfirm\(|\balert\(|\bprompt\(/.test(code.replace(/function confirm/g, "")), "okno przeglądarki zamiast karty");
  for (const t of ["Stop a working agent?", "Closed", "Close cancelled", "Too late — Resume brings it back", "Following", "Unfollowed", "Tap to dismiss", "Tap to answer", "Needs you", " idle</span>"]) assert.ok(main.includes(t), t);
  assert.match(HTML, /<span class="rvb hide" data-rv="hide" role="button">Hide<\/span><span class="rvb cls" data-rv="close" role="button">Close<\/span>/);
  assert.match(HTML, /<span class="bt" data-cact="cancel">Cancel<\/span><span class="bt dng" data-cact="close">Close<\/span>/);
});

test("focus: arkusz rundy — zero błękitów, bez lewych pasków, ruch wyłączany przez prefers-reduced-motion", () => {
  const css = focusCss();
  for (const m of css.matchAll(/#([0-9a-f]{6})\b/gi)) {
    const [r, g, b] = [0, 2, 4].map((i) => parseInt(m[1].slice(i, i + 2), 16));
    assert.ok(b <= Math.max(r, g), `niebieski ${m[0]}`);
  }
  for (const m of css.matchAll(/rgba?\((\d+),\s*(\d+),\s*(\d+)/g)) {
    const [r, g, b] = [m[1], m[2], m[3]].map(Number);
    assert.ok(b <= Math.max(r, g), `niebieski ${m[0]}`);
  }
  assert.ok(!/border-left\s*:|border-left-width/.test(css), "lewy pasek");
  const rm = /@media \(prefers-reduced-motion:reduce\)\{([^\n]*)\}\n/.exec(css);
  assert.ok(rm, "brak bloku reduced-motion");
  for (const s of [".fd .fg", ".fd .fhh", "#alarm .ar::after", "#fneed i"]) assert.ok(rm[1].includes(s), `animacja ${s} bez wyłącznika`);
  for (const s of [".fd .fp", ".fd .fhg"]) assert.ok(rm[1].includes(s), `przejście ${s} bez wyłącznika`);
});

test("focus: trasy kontraktu — close (confirm:true tylko po karcie), close/undo, watch, alarm/ack; atrapa demo zna każdą (bez wycieku)", () => {
  const main = mainScript();
  const close = fnSrc(main, "closeAgents");
  assert.match(close, /postJ\("\/api\/close", confirmed \? \{ ids: ids, confirm: true \} : \{ ids: ids \}, function \(st, j\) \{/);
  assert.match(close, /if \(work\.length\) \{ cfmOpen\(ids, work\); return; \}/, "pracujący najpierw pyta na stronie");
  assert.match(close, /st === 409 && j && j\.error === "needs-confirm"\) cfmOpen\(/);
  assert.match(close, /st === 404 && j && j\.error === "no-process"/);
  assert.match(fnSrc(main, "cfmAct"), /if \(el\.dataset\.cact === "close" && ids\) closeAgents\(ids, true\);/);
  assert.equal(main.split("closeAgents(ids, true)").length - 1, 1, "confirm:true tylko z karty");
  const undo = fnSrc(main, "closeToast");
  assert.match(undo, /postJ\("\/api\/close\/undo", \{ closeId: closeId \}/);
  assert.match(undo, /\}, CLOSE_UNDO_MS\);/);
  assert.match(main, /var FOCUS_MAX = 5, CLOSE_UNDO_MS = 5000,/);
  assert.match(fnSrc(main, "watchSet"), /postJ\("\/api\/watch", \{ id: id, on: !!on \}/);
  assert.match(fnSrc(main, "alarmTap"), /post\("\/api\/alarm\/ack", \{ id: x\.id \}\);/);
  const route = fnSrc(main, "demoRoute");
  for (const p of ["/api/watch", "/api/alarm/ack", "/api/close", "/api/close/undo"]) assert.ok(route.includes(`path === "${p}"`), `atrapa bez ${p}`);
  assert.match(route, /return \[409, \{ ok: false, error: "needs-confirm", ids: busy \}\];/);
  assert.match(route, /return \[409, \{ ok: false, error: "limit" \}\];/);
  assert.match(route, /return \[410, \{ ok: false, error: "too-late" \}\];/);
});

test("focus: pola /api/agents opcjonalne — watched/tasks/alarms/closing czytane defensywnie", () => {
  const main = mainScript();
  const c = fnCtx(main, ["idStr", "agentById", "watchedRaw", "watchedIds", "focusRow", "tasksOf", "alarmKey", "alarmList", "undoIdOf"],
    "var data = null, watchOver = {}, alarmAcked = {}, FOCUS_MAX = 5, focusSid = {}, focusLast = {}, FOCUS_GAP_MS = 20000;") as any;
  const ag = (id: string, x: Record<string, unknown> = {}) => ({ id, group: "working", ...x });
  // brak danych / stary demon
  assert.deepEqual([...c.watchedIds()], []);
  vm.runInNewContext("data = d", Object.assign(c, { d: { now: 1, agents: [ag("a"), ag("b")] } }));
  assert.deepEqual([...c.watchedIds()], [], "bez pól nikt nie jest obserwowany");
  assert.deepEqual([...c.alarmList()], []);
  // flagi per agent, gdy brak listy na górze; lista na górze wygrywa i trzyma kolejność; zamknięci i nieznani odpadają; najwyżej 5
  vm.runInNewContext("data = d", Object.assign(c, { d: { now: 1, agents: [ag("a", { watched: true }), ag("b")] } }));
  assert.deepEqual([...c.watchedIds()], ["a"]);
  const many = ["x1", "x2", "x3", "x4", "x5", "x6"];
  vm.runInNewContext("data = d", Object.assign(c, { d: { now: 1, watched: ["b", "gone", "a", 7, "c", ...many], agents: [ag("a"), ag("b"), ag("c", { closed: true }), ...many.map((id) => ag(id))] } }));
  assert.deepEqual([...c.watchedIds()], ["b", "a", "x1", "x2", "x3"]);
  // przełącznik w locie (watchOver) przez 8 s
  vm.runInNewContext("watchOver = { a: { on: false, at: Date.now() }, x4: { on: true, at: Date.now() - 9000 } }", c);
  assert.deepEqual([...c.watchedIds()], ["b", "x1", "x2", "x3", "x4"], "a wyłączone w locie, przeterminowany wpis x4 bez skutku");
  vm.runInNewContext('watchOver = { x6: { on: true, at: Date.now() } }; data.watched = ["b"]', c);
  assert.deepEqual([...c.watchedIds()], ["b", "x6"], "włączenie w locie dopisuje na końcu");
  // lista zadań tylko od 2 pozycji, liczby całkowite, done ≤ total
  for (const bad of [undefined, null, "3/5", {}, { done: 1, total: 1 }, { done: "x", total: 5 }, { done: -1, total: 4 }]) assert.equal(c.tasksOf({ tasks: bad }), null, JSON.stringify(bad));
  assert.deepEqual({ ...c.tasksOf({ tasks: { done: 3, total: 5, current: "Run the tests" } }) }, { done: 3, total: 5, current: "Run the tests" });
  assert.deepEqual({ ...c.tasksOf({ tasks: { done: 9, total: 5, current: 7 } }) }, { done: 5, total: 5, current: "" });
  // alarmy: tylko done|needs, najstarszy pierwszy, potwierdzone lokalnie znikają od razu
  vm.runInNewContext("data = d; alarmAcked = {}", Object.assign(c, { d: { now: 1, agents: [], alarms: [{ id: "b", kind: "needs", at: 20 }, { id: "a", kind: "done", at: 10 }, { id: "c", kind: "stuck", at: 5 }, null, { id: 3, kind: "done", at: 1 }] } }));
  assert.deepEqual(c.alarmList().map((x: any) => x.id), ["a", "b"]);
  vm.runInNewContext('alarmAcked["a|done|10"] = Date.now()', c);
  assert.deepEqual(c.alarmList().map((x: any) => x.id), ["b"]);
  // uchwyt cofnięcia akcji superagenta: closeId, undo (napis) albo undo.closeId
  assert.equal(c.undoIdOf({ closeId: "c1" }), "c1");
  assert.equal(c.undoIdOf({ undo: "c2" }), "c2");
  assert.equal(c.undoIdOf({ undo: { closeId: "c3" } }), "c3");
  for (const bad of [null, "c4", {}, { undo: 5 }, { closeId: "" }]) assert.equal(c.undoIdOf(bad), null);
});

test("focus: gest przesunięcia (krótkie = Hide/Close, długie = Hide jak dziś), arkusz z Watch/Close, bezczynne zwinięte, meta 3/5", () => {
  const main = mainScript();
  assert.match(main, /var FOCUS_MAX = 5, CLOSE_UNDO_MS = 5000, RV_W = 138, LONG_X = 200, IR_H = 62;/);
  assert.match(main, /if \(!cancelled && g\.dx <= \(hasRv \? -LONG_X : -120\)\) \{ gesture = null; archive\(g\.id, g\.row\); return; \}\n      if \(!cancelled && hasRv && g\.dx <= -48\) \{ gesture = null; revealOpen\(g\.row\); return; \}/);
  // przytrzymanie: arkusz zostaje po puszczeniu (Watch i Close to stuknięcia), terminal bez Watch/Close
  assert.match(main, /if \(g\.mode === "hold"\) \{ g\.row\.classList\.remove\("press"\); clearGesture\(\); return; \}/);
  const fill = fnSrc(main, "fillSheet");
  assert.match(fill, /data-sact="watch" role="switch" aria-checked="/);
  assert.match(fill, /data-sact="close">Close<\/span>/);
  assert.match(fnSrc(main, "sheetAct"), /if \(el\.dataset\.sact === "close"\) \{ closeSheet\(\); closeAgents\(\[a\.id\], false\); return; \}/);
  // bezczynne: zawsze jeden wiersz na dole listy, w obu porządkach; rozwinięcie dotknięciem
  const b = fnSrc(main, "build");
  assert.match(b, /if \(!arr\.length \|\| g === "idle"\) return;/);
  assert.match(b, /if \(!a\.closed && a\.group === "idle"\) return;/);
  assert.equal(b.split("idleUnits(").length - 1, 3, "definicja + dwa porządki");
  assert.match(b, /key: "i:idle", h: IR_H/);
  assert.match(main, /if \(irw\) \{ press\(irw\); idleOpen = !idleOpen; render\(\); return; \}/);
  // meta zadań w wierszu tylko z tasksOf (≥2 pozycje)
  assert.match(fnSrc(main, "rowHtml"), /var tk = tasksOf\(a\);\n    if \(tk\) right = '<span class="ta"><span class="tk">' \+ tk\.done \+ "\/" \+ tk\.total \+ "<\/span>" \+ right \+ "<\/span>";/);
});

test("focus: tarcza zamiast wygaszacza i zamiast powrotu do ekranu głównego; wyjście zakładką Agents; alarm budzi i nie przepuszcza wygaszacza", () => {
  const main = mainScript();
  assert.match(fnSrc(main, "focusHold"), /return isFocus\(\) \|\| alarmShown\(\) \|\| focusWf\(\);/);
  assert.match(fnSrc(main, "isFocus"), /return focusOn && tab === "agents" && !ambient && watchedIds\(\)\.length > 0;/);
  // TEMPO: minuta bez dotyku wraca na tarczę tylko wtedy, gdy któraś tarcza nie jest zwiniętym zielonym końcem
  assert.match(fnSrc(main, "foldHome"), /if \(dialLive\(\)\.length\) focusEnter\(null\); else goHome\(\);/);
  assert.match(main, /if \(!ambient && \(!isHome\(\) \|\| focusWf\(\)\) && !isFocus\(\) && [^\n]*HOME_AFTER\) foldHome\(\);/);
  assert.equal(main.split("HOME_AFTER) goHome()").length - 1, 0);
  assert.match(fnSrc(main, "goHome"), /^  function goHome\(\) \{ focusOn = false;/, "zakładka Agents (goHome) kończy focus");
  assert.match(fnSrc(main, "renderAlarm"), /if \(fresh\) \{ revealClose\(\); if \(ambient\) wake\(\); \}/);
  // wyjście z alarmu: needs → pytanie; zielone done → sesja agenta (TEMPO, skok jak z wiersza); porażka → tarcza
  const tap = fnSrc(main, "alarmTap");
  assert.match(tap, /if \(x\.kind === "needs"\) answerAgent\(x\.id\);\n[^\n]*\n    else if \(alarmGreen\(x\)\) \{ endFold\("d\|" \+ x\.id\); var ar = focusRow\(x\.id\) \|\| agentById\(x\.id\); openAgent\(ar \? ar\.id : x\.id, null\); \}\n    else if \(isWatched\(x\.id\)\) focusEnter\(x\.id\);/);
  // przycisk OK tarczy kończy obserwację
  assert.match(fnSrc(main, "focusAct"), /if \(el\.dataset\.fact === "ok"\) watchSet\(id, false, false\);/);
});

test("focus: atrapa demo — sceny tylko z adresu (&scene=), zwykłe demo bez obserwacji; superagent: akcje z planu i toast Undo", () => {
  const main = mainScript();
  const scenes = /\n  var DEMO_SCENES = (\{[\s\S]*?\n  \});\n/.exec(main);
  assert.ok(scenes, "brak DEMO_SCENES");
  const table = vm.runInNewContext(`(${scenes[1]})`) as Record<string, Record<string, unknown>>;
  for (const k of ["focus", "time", "multi", "alarm", "needs", "done", "swipe", "sheet", "confirm", "closed", "idle", "idleopen", "watching"]) assert.ok(table[k], `scena ${k}`);
  for (const [k, v] of Object.entries(table)) for (const id of (v.watch as string[] | undefined) ?? []) assert.match(id, /^demo:[1-7]$/, `${k}: ${id}`);
  assert.match(main, /var DEMO_SCENE = \(function \(\) \{ var m = \/\[\?&\]scene=\(\[a-z\]\+\)\(&\|\$\)\/\.exec\(location\.search\);/);
  const start = fnSrc(main, "demoStart");
  assert.match(start, /demo\.watched = sc && sc\.watch \? sc\.watch\.slice\(\) : \[\]; demo\.alarms = \[\];/);
  // zamknięcie w atrapie po 5 s, alarm raz na stan obserwowanego
  const fs = fnSrc(main, "demoFocusState");
  assert.match(fs, /if \(now - c\.at < 5000\) return true;/);
  assert.match(fs, /if \(g && !demo\.alSeen\[a\.id \+ "\|" \+ g\]\) \{ demo\.alSeen\[a\.id \+ "\|" \+ g\] = 1; demo\.alarms\.push\(\{ id: a\.id, kind: g, at: now \}\); \}/);
  // plan komendanta: akcje wykonane przez demona → toast; plan z samych akcji = zwykła odpowiedź (nie błąd)
  const rp = fnSrc(main, "requestPlan");
  assert.match(rp, /var act = st === 200 && j && j\.ok !== false \? planActions\(p, j\) : null;/);
  assert.match(rp, /if \(act && !\(valid && p\.deliveries\.length\)\) \{/);
  assert.match(rp, /text: said\.ok && rep \? rep : said\.text \|\| rep \|\| "Done\." \};/, "pominięte = czat mówi prawdę, nie odpowiedź modelu");
  const pa = fnSrc(main, "planActions");
  assert.match(pa, /closingLocal\[o\.closeId\] = \{ ids: o\.closed\.slice\(\), at: Date\.now\(\) \}; closeToast\(o\.closeId, o\.closed\.length, o\.asked\.length\);/);
  assert.ok(!/x\.ids|cids/.test(pa), "zamknięte nigdy z ids planu");
  assert.match(fnSrc(main, "closeToast"), /toast\("Closed" \+ \(of > n \? " " \+ n \+ " of " \+ of : n > 1 \? " " \+ n : ""\) \+ " · ", function \(\) \{/);
});

test("focus: superagent — wynik częściowy demona (undo.ids, actionResults) decyduje, nie ids planu", () => {
  const main = mainScript();
  const c = fnCtx(main, ["idStr", "agentById", "undoIdOf", "actionOutcome", "actNames", "actionSay"], "var data = null, FOCUS_MAX = 5;") as any;
  vm.runInNewContext("data = d", Object.assign(c, { d: { now: 1, agents: [{ id: "a", name: "Alpha" }, { id: "b", name: "Beta" }, { id: "x", name: "Codex" }, { id: "w", name: "Wu" }] } }));
  const plan = { id: "p1", deliveries: [], actions: [{ kind: "close", ids: ["a", "b", "x"] }, { kind: "watch", id: "w", on: true }] };
  // kształt odpowiedzi F1 (dock-server /api/commander/plan): { ok, plan, undo:{closeId,ids,at}|null, actionResults:[{kind,id,ok,error?}], watched? }
  const f1 = { ok: true, plan, undo: { closeId: "k1", ids: ["a"], at: 5 },
    actionResults: [{ kind: "watch", id: "w", ok: false, error: "limit" }, { kind: "close", id: "a", ok: true }, { kind: "close", id: "b", ok: false, error: "needs-confirm" }, { kind: "close", id: "x", ok: false, error: "no-process" }] };
  let o = c.actionOutcome(plan, f1);
  assert.equal(o.n, 2);
  assert.deepEqual([...o.asked], ["a", "b", "x"]);
  assert.deepEqual([...o.closed], ["a"], "zamknięty tylko ten z undo.ids");
  assert.equal(o.closeId, "k1");
  assert.deepEqual([...o.working], ["b"]);
  assert.deepEqual([...o.noproc], ["x"]);
  assert.deepEqual([...o.failed], []);
  assert.deepEqual({ ...o.watch[0] }, { id: "w", on: true, ok: false, error: "limit" }, "odmowa limitu ≠ Watching");
  let say = c.actionSay(o);
  assert.equal(say.ok, false);
  assert.equal(say.text, "Closed Alpha. Still working: Beta — close from the list. No process to close: Codex. Following 5 already — Wu not added.");
  // wszystko pominięte: undo null → nic nie zamknięto, bez uchwytu
  o = c.actionOutcome(plan, { ok: true, plan, undo: null, actionResults: [{ kind: "close", id: "a", ok: false, error: "needs-confirm" }, { kind: "close", id: "b", ok: false, error: "needs-confirm" }, { kind: "close", id: "x", ok: false, error: "no-process" }, { kind: "watch", id: "w", ok: true }], watched: ["w", 3] });
  assert.deepEqual([...o.closed], []);
  assert.equal(o.closeId, null);
  assert.deepEqual([...o.working], ["a", "b"]);
  assert.equal(o.watch[0].ok, true);
  assert.deepEqual([...o.watched], ["w"]);
  // demon bez rundy focus: wyniki "unavailable" z połączonymi ids → nic nie zamknięte, nic nie obserwowane
  o = c.actionOutcome(plan, { ok: true, plan, undo: null, actionResults: [{ kind: "close", id: "a,b,x", ok: false, error: "unavailable" }, { kind: "watch", id: "w", ok: false, error: "unavailable" }] });
  assert.deepEqual([...o.closed], []);
  assert.deepEqual([...o.failed], ["a", "b", "x"]);
  assert.equal(o.watch[0].ok, false);
  // odpowiedź bez wyników i bez uchwytu: nic nie liczy się jako zrobione
  o = c.actionOutcome(plan, { ok: true, plan });
  assert.deepEqual([...o.closed], []);
  assert.equal(o.watch[0].ok, false);
  assert.equal(c.actionSay(o).ok, false);
  // pełny sukces: czat może zostać przy odpowiedzi modelu
  o = c.actionOutcome(plan, { ok: true, plan, undo: { closeId: "k2", ids: ["a", "b", "x"], at: 1 }, actionResults: [{ kind: "close", id: "a", ok: true }, { kind: "close", id: "b", ok: true }, { kind: "close", id: "x", ok: true }, { kind: "watch", id: "w", ok: true }] });
  assert.deepEqual([...o.closed], ["a", "b", "x"]);
  assert.equal(c.actionSay(o).ok, true);
  // plan bez akcji
  assert.equal(c.actionOutcome({ id: "p", deliveries: [] }, { ok: true }).n, 0);
});

test("FOCUS-WF: obserwowany wiersz chwilowo poza tablicą (host Obsidiana łączy się od nowa) — ta sama sesja jako c:<sid> albo ostatnia kopia przez 20 s; tarcza kończy się dopiero bez obserwowanych", () => {
  const main = mainScript();
  const c = fnCtx(main, ["idStr", "agentById", "watchedRaw", "watchedIds", "focusRow"],
    "var data = null, watchOver = {}, FOCUS_MAX = 5, focusSid = {}, focusLast = {}, FOCUS_GAP_MS = 20000, clock = 1e12; Date.now = function () { return clock; };") as any;
  const ag = (id: string, sid: string, x: Record<string, unknown> = {}) => ({ id, sessionId: sid, group: "working", name: id, ...x });
  vm.runInNewContext("data = d", Object.assign(c, { d: { now: 1, watched: ["p:0:404"], agents: [ag("p:0:404", "S"), ag("p:0:2", "T")] } }));
  assert.deepEqual([...c.watchedIds()], ["p:0:404"]);
  // host w trakcie ponownego połączenia: terminali nie ma, sesja widoczna jako c:S → tarcza czyta ten wiersz
  vm.runInNewContext("data = d; clock += 1500", Object.assign(c, { d: { now: 2, watched: ["p:0:404"], agents: [ag("c:S", "S", { where: "Obsidian · closed terminal" }), ag("c:T", "T")] } }));
  assert.deepEqual([...c.watchedIds()], ["p:0:404"], "obserwowany zostaje");
  assert.equal(c.focusRow("p:0:404").id, "c:S");
  // w ogóle bez wiersza: ostatnia kopia przez 20 s, potem nic (tarcza czeka na powrót, nie znika: renderFocus niżej)
  vm.runInNewContext("data = d; clock += 1500", Object.assign(c, { d: { now: 3, watched: ["p:0:404"], agents: [] } }));
  assert.equal(c.focusRow("p:0:404").id, "p:0:404");
  vm.runInNewContext("clock += 21000", c);
  assert.deepEqual([...c.watchedIds()], []);
  assert.deepEqual([...c.watchedRaw()], ["p:0:404"], "demon dalej go obserwuje");
  // zamknięta sesja kończy obserwację na tablicy (bez zastępstwa)
  vm.runInNewContext("data = d", Object.assign(c, { d: { now: 4, watched: ["p:0:404"], agents: [ag("p:0:404", "S", { closed: true }), ag("c:S", "S")] } }));
  assert.equal(c.focusRow("p:0:404"), null);
  // renderFocus zdejmuje tarczę tylko, gdy demon nikogo już nie obserwuje
  assert.match(fnSrc(main, "renderFocus"), /if \(!ids\.length && focusOn && !watchedRaw\(\)\.length\) \{ focusOn = false; applyView\(\); \}/);
  assert.match(fnSrc(main, "renderFocus"), /fdFill\(el, focusRow\(id\), ids\.length\);/);
  // pierwszy odczyt (przeładowanie strony) z obserwowanym → tarcza; wygaszacz i powrót do ekranu głównego jak wyżej
  assert.match(main, /else if \(start && !demo\.on && !ambient && tab === "agents" && dialLive\(\)\.length\) focusEnter\(null\);/);
});

test("kilka przebiegów — tarcza bierze biegnący z najświeższym ruchem (updatedAt), licznik „×N” = biegnące + nieobejrzane końce", () => {
  const main = mainScript();
  const mk = (pre: string) => fnCtx(main, ["fdStart", "wfFocus", "wfCount"], pre) as any;
  const run = (id: string, x: Record<string, unknown> = {}) => ({ id, name: id, state: "running", total: 4, done: 1, startedAt: 1e12 - 6e5, updatedAt: 1e12 - 6e4, phases: [], ...x });
  const a = (workflows: unknown[]) => ({ id: "p:0:1", group: "working", elapsedMs: 6e5, workflows });
  // najświeższy ruch wygrywa niezależnie od kolejności demona (najnowszy start pierwszy)
  let c = mk("var data = { now: 1e12 };");
  assert.equal(c.wfFocus(a([run("build", { startedAt: 1e12 - 1e5, updatedAt: 1e12 - 9e4 }), run("lint", { updatedAt: 1e12 - 2e3 }), run("review", { updatedAt: 1e12 - 5e4 })])).w.id, "lint");
  assert.equal(c.wfFocus(a([run("b", { updatedAt: undefined, startedAt: 1e12 - 1e3 }), run("c", { updatedAt: 1e12 - 5e3 })])).w.id, "b", "bez updatedAt: start");
  assert.equal(c.wfFocus(a([run("x"), run("y")])).w.id, "x", "remis: kolejność demona");
  // licznik bez księgi: biegnące + końce z ostatnich 10 minut
  const done = (id: string, endedAt: number) => run(id, { state: "done", outcome: "completed", endedAt });
  assert.equal(c.wfCount(a([run("a"), run("b"), done("c", 1e12 - 6e4), done("d", 1e12 - 7e5)])), 3);
  assert.equal(c.wfCount(a([run("a")])), 1);
  assert.equal(c.wfCount(a([])), 0);
  assert.equal(c.wfCount(null), 0);
  // bez księgi błąd liczy się bez limitu czasu (w widgecie nie znika sam), zwykły koniec tylko 10 minut
  const failed = (id: string, endedAt: number, x: Record<string, unknown> = {}) => run(id, { state: "stopped", outcome: "failed", endedAt, ...x });
  assert.equal(c.wfCount(a([run("a"), failed("f", 1e12 - 36e5), done("d", 1e12 - 7e5)])), 2);
  assert.equal(c.wfCount(a([failed("k", 1e12 - 36e5, { state: "done", outcome: "killed" }), done("d", 1e12 - 7e5)])), 1);
  // tarcza bez biegnącego: najnowszy koniec (endedAt), błąd = "fail"; remis końców = kolejność demona
  let f = c.wfFocus(a([done("old", 1e12 - 9e4), failed("new", 1e12 - 3e4)]));
  assert.equal(f.w.id, "new"); assert.equal(f.end, "fail");
  f = c.wfFocus(a([done("p", 1e12 - 3e4), done("q", 1e12 - 3e4)]));
  assert.equal(f.w.id, "p"); assert.equal(f.end, "ok");
  // biegnący zawsze przed końcem, nawet starszy
  assert.equal(c.wfFocus(a([done("e", 1e12 - 1e3), run("r", { updatedAt: 1e12 - 5e5 })])).w.id, "r");
  // z księgą: obejrzany koniec się nie liczy, nieobejrzany tak (także starszy niż 10 minut)
  c = mk('var data = { now: 1e12, workflowEnds: [{ id: "c", seenAt: 1e12 - 1e3 }, { id: "d", seenAt: null }] };');
  assert.equal(c.wfCount(a([run("a"), done("c", 1e12 - 6e4), done("d", 1e12 - 7e5), done("e", 1e12 - 1e3)])), 2);
  // fdFill: „×N” tylko przy N > 1 i nie przy pytaniu agenta; element w wierszu liczby, pusty = ukryty
  const fd = fnSrc(main, "fdFill");
  assert.match(fd, /var wn = W && st !== "needs" \? wfCount\(a\) : 0;/);
  assert.match(fd, /setT\(q\("\.fxn"\), wn > 1 \? "×" \+ wn : ""\);/);
  assert.match(main, /<div class="fvr"><b class="fv"><\/b><i class="fxn"><\/i><\/div>/);
  assert.match(focusCss(), /\.fd \.fxn:empty\{display:none\}/);
});

test("FOCUS-WF: tarcza śledzi workflow — biegnący przebieg, potem jego koniec (ok / porażka) do OK; nowa tura agenta go zostawia; faza jak w widgecie", () => {
  const main = mainScript();
  const c = fnCtx(main, ["fdStart", "wfFocus", "wfPhase", "wfFrac", "clipT"], "var data = { now: 1e12 };") as any;
  const ph = (title: string, total: number, done: number, running: number) => ({ title, total, done, running });
  const phases = [ph("Zwiad", 2, 2, 0), ph("Projekt", 3, 1, 2), ph("Wdrożenie", 0, 0, 0), ph("Weryfikacja", 0, 0, 0)];
  const wf = (x: Record<string, unknown>) => ({ id: "wf_1", name: "focus-wf", state: "running", total: 5, done: 3, startedAt: 1e12 - 6e5, updatedAt: 1e12 - 1e3, phases, running: [{ tool: "Read a.ts" }], ...x });
  const a = (group: string, workflows: unknown[], elapsedMs: number | null = 6e5) => ({ id: "p:0:4", group, elapsedMs, workflows });
  // biegnie: także gdy tura sesji skończona (done / idle)
  for (const g of ["working", "done", "idle"]) assert.equal(c.wfFocus(a(g, [wf({})])).end, null, g);
  assert.deepEqual([c.wfPhase(wf({})).idx, c.wfPhase(wf({})).n], [2, 4], "faza 2/4: pierwsza z biegnącym agentem (WidgetWorkflow.currentPhase)");
  assert.equal(c.wfPhase(wf({ phases: [ph("A", 1, 1, 0), ph("B", 1, 1, 0), ph("C", 0, 0, 0)] })).idx, 2, "między fazami: liczba domkniętych");
  // pierścień: Zwiad domknięty + 1/3 Projektu z 4 faz; start Wdrożenia (więcej pod-agentów) nie cofa wskazania
  const f1 = c.wfFrac(c.wfPhase(wf({}))), f2 = c.wfFrac(c.wfPhase(wf({ phases: [ph("Zwiad", 2, 2, 0), ph("Projekt", 3, 3, 0), ph("Wdrożenie", 4, 0, 4), ph("Weryfikacja", 0, 0, 0)] })));
  assert.equal(Math.round(f1 * 1000), Math.round((1 + 1 / 3) / 4 * 1000));
  assert.ok(f2 > f1, `${f1} → ${f2}`);
  // koniec: completed → ok; failed / killed / stopped bez rekordu → fail; najnowszy koniec wygrywa
  assert.equal(c.wfFocus(a("done", [wf({ state: "done", outcome: "completed", endedAt: 1e12 - 5e3 })])).end, "ok");
  for (const x of [{ state: "stopped", outcome: "failed" }, { state: "stopped", outcome: "killed" }, { state: "stopped" }]) {
    assert.equal(c.wfFocus(a("done", [wf({ ...x, endedAt: 1e12 - 5e3 })])).end, "fail", JSON.stringify(x));
  }
  assert.equal(c.wfFocus(a("done", [wf({ id: "w0", state: "stopped", outcome: "failed", endedAt: 1e12 - 9e5 }), wf({ id: "w1", state: "done", outcome: "completed", endedAt: 1e12 - 5e3 })])).w.id, "w1");
  // tura podsumowania (sekundy po końcu) zostawia koniec na tarczy; nowy prompt minutę po końcu — już nie
  assert.equal(c.wfFocus(a("working", [wf({ state: "done", outcome: "completed", endedAt: 1e12 - 30e3 })], 28e3)).end, "ok");
  assert.equal(c.wfFocus(a("working", [wf({ state: "done", outcome: "completed", endedAt: 1e12 - 5 * 6e4 })], 6e4)), null);
  // brak przebiegów, puste i zepsute wpisy
  for (const ws of [[], [null], [{ state: "running", total: 0 }], ["x"]]) assert.equal(c.wfFocus(a("working", ws)), null, JSON.stringify(ws));
  assert.equal(c.wfFocus(null), null);
  // fdFill: biegnący workflow trzyma stan „work” niezależnie od grupy sesji; koniec = done/fail z OK
  const fd = fnSrc(main, "fdFill");
  assert.match(fd, /if \(W && st !== "needs"\) st = wend \? \(wend\.end === "fail" \? "fail" : "done"\) : "work";/);
  assert.match(fd, /var btns = st === "done" \|\| st === "fail"/);
  assert.match(fd, /if \(P\.n\) \{ val = P\.idx \+ "\/" \+ P\.n;/);
  assert.match(fd, /frac = P\.n \? wfFrac\(P\) : dn \/ tot;/, "pierścień = fazy domknięte + udział bieżącej (nie cofa się przy starcie fazy)");
  // arkusz: stan porażki ma przyciski, bez faz; alarm porażki czerwony
  const css = focusCss();
  assert.match(css, /\.fd\.s-fail \.fb\{display:flex\}/);
  assert.match(css, /\.fd\.s-fail \.fp\{stroke:var\(--red\)\}/);
  assert.match(css, /#alarm\.k-fail \.ar\{border-color:var\(--red\)/);
});

/* ---------- superagent = model widgetu (16.11, SUPERAGENT-aktualni): chipy pod odpowiedzią tylko dla „moich” ---------- */
test("superagent: chip pod odpowiedzią tylko dla agenta z mine.visible albo Recent; stale i ogon historii bez chipa; stary demon jak dotąd", () => {
  const main = mainScript();
  const agents = [
    { id: "p:0:1", name: "Raport kwartalny" }, { id: "c:a", name: "Stare pytanie", stale: true }, { id: "c:b", name: "Dawna sesja" },
    { id: "c:c", name: "Wczorajszy przegląd" },
  ];
  const reply = "Raport kwartalny pracuje. Stare pytanie, Dawna sesja i Wczorajszy przegląd czekają.";
  const names = (mine: unknown) => {
    const ctx = fnCtx(main, ["mineTidy", "mentioned"], `var data = ${JSON.stringify({ agents, mine })};`);
    return JSON.parse(JSON.stringify((ctx.mentioned as (t: string) => { name: string }[])(reply).map((a) => a.name))) as string[];
  };
  assert.deepEqual(names({ rules: {}, visible: ["p:0:1"], others: ["c:a", "c:c"] }), ["Raport kwartalny", "Wczorajszy przegląd"]);
  assert.deepEqual(names(undefined), ["Raport kwartalny", "Stare pytanie", "Dawna sesja", "Wczorajszy przegląd"], "demon bez modelu sprzątania");
});

/* ---------- TEMPO (16.11): zielony koniec 10 s na całym ekranie, potem znacznik w rogu; klik w zielone i pomarańczowe = skok do sesji ---------- */
test("TEMPO: zielony koniec (alarm Done, zielona tarcza) — 10 s pełny ekran, potem znacznik; czerwony i pytanie bez zmian", () => {
  const main = mainScript();
  const c = fnCtx(main, ["idStr", "agentById", "wfFocus", "fdStart", "dialGreen", "alarmGreen", "alarmKey", "endSince", "endFolded", "endFold"],
    "var data = { now: 1e12, agents: [] }, endSeen = {}, endBoot = false, END_FULL_MS = 10000; function focusRow(id) { return agentById(id); }") as any;
  assert.equal(vm.runInNewContext("END_FULL_MS", c), 10000);
  const wf = (x: Record<string, unknown>) => ({ id: "wf_1", state: "done", outcome: "completed", total: 4, done: 4, endedAt: 1e12 - 4e3, updatedAt: 1e12 - 4e3, phases: [], ...x });
  const a = (group: string, x: Record<string, unknown> = {}) => ({ id: "p:0:4", group, ageMs: 2e3, elapsedMs: null, workflows: [], ...x });
  // zielony = tura skończona albo przebieg skończony dobrze; nie: pytanie, praca, porażka przebiegu, biegnący przebieg
  assert.ok(c.dialGreen(a("done")));
  assert.equal(c.dialGreen(a("done")).at, 1e12 - 2e3);
  assert.equal(c.dialGreen(a("working", { workflows: [wf({})], elapsedMs: 2e3 })).at, 1e12 - 4e3, "koniec przebiegu w trakcie tury podsumowania");
  for (const x of [a("needs"), a("working"), a("idle"), a("done", { workflows: [wf({ state: "stopped", outcome: "failed" })] }), a("done", { workflows: [wf({ state: "running" })] }), null]) {
    assert.equal(c.dialGreen(x), null, JSON.stringify(x));
  }
  vm.runInNewContext("data.agents = rows", Object.assign(c, { rows: [a("done", { workflows: [wf({ state: "stopped", outcome: "killed" })] }), { ...a("done"), id: "p:0:5" }] }));
  assert.equal(c.alarmGreen({ id: "p:0:4", kind: "done", at: 1 }), false, "alarm porażki zostaje czerwony i pełny");
  assert.equal(c.alarmGreen({ id: "p:0:5", kind: "done", at: 1 }), true);
  assert.equal(c.alarmGreen({ id: "p:0:5", kind: "needs", at: 1 }), false, "pytanie zostaje pełne");
  // pierwsze spojrzenie: pełny ekran 10 s, potem zwinięty; endFold zwija od razu
  const now = Date.now();
  c.endSince("k1", 1e12);
  assert.ok(Math.abs(vm.runInNewContext('endSeen["k1"]', c) - now) < 1000);
  assert.equal(c.endFolded("k1"), false);
  vm.runInNewContext('endSeen["k1"] = Date.now() - 10001', c);
  assert.equal(c.endFolded("k1"), true);
  c.endFold("k2");
  assert.equal(c.endFolded("k2"), true);
  assert.equal(c.endFolded("k3"), false, "nieznany koniec nie jest zwinięty");
  // po przeładowaniu stary koniec (ponad 10 s) jest zwinięty od razu, świeży — nie
  vm.runInNewContext("endBoot = true", c);
  c.endSince("old", 1e12 - 60e3);
  c.endSince("new", 1e12 - 3e3);
  assert.equal(c.endFolded("old"), true);
  assert.equal(c.endFolded("new"), false);
});

test("TEMPO: klik w zieloną i pomarańczową tarczę, zielony alarm i znacznik = POST /api/focus z resume (skok wiersza); OK znacznika = OK tarczy", () => {
  const main = mainScript();
  // jedna trasa skoku dla wszystkich: openAgent → POST /api/focus {id, resume: true}
  assert.match(fnSrc(main, "openAgent"), /post\("\/api\/focus", \{ id: id, resume: true \}/);
  const ring = fnSrc(main, "dialJump");
  assert.match(ring, /if \(a\.group === "needs"\) \{ answerAgent\(a\.id\); return; \}/, "pytanie: Answer, jak przycisk tarczy");
  assert.match(ring, /if \(dialGreen\(a\)\) endFold\("d\|" \+ id\);\n    openAgent\(a\.id, null\);/);
  assert.match(main, /var fring = e\.target\.closest\("#fx \.fd \.fr"\);\n    if \(fring\) \{ dialJump\(fring\); return; \}/);
  const mk = fnSrc(main, "endMarkAct");
  assert.match(mk, /if \(el\.dataset\.emk === "open"\) openAgent\(it\.row \? it\.row\.id : it\.id, null\);\n    else if \(it\.watched\) watchSet\(it\.id, false, false\);/);
  assert.match(fnSrc(main, "endAck"), /post\("\/api\/alarm\/ack", \{ id: it\.alarm\.id \}\)/);
  // pełny alarm pomija zwinięte zielone; podpis: zielony „Tap to open”, porażka „Tap to dismiss”
  assert.match(fnSrc(main, "renderAlarm"), /alarmList\(\)\.filter\(function \(y\) \{ return !\(alarmGreen\(y\) && endFolded\("a\|" \+ alarmKey\(y\)\)\); \}\)/);
  assert.match(fnSrc(main, "renderAlarm"), /\(fail \? "Tap to dismiss" : done \? "Tap to open" : "Tap to answer"\)/);
  // zwinięty koniec przebiegu nie ściąga tablicy na tarczę i nie blokuje wygaszacza; znacznik nie wisi nad tarczą, alarmem, wygaszaczem
  assert.match(fnSrc(main, "focusWf"), /!\(x\.end === "ok" && endFolded\("d\|" \+ ids\[i\]\)\)/);
  assert.match(fnSrc(main, "renderEndMark"), /data && !ambient && !isFocus\(\) && !alarmShown\(\) \? endItems\(\) : \[\]/);
  assert.match(main, /tick\(\); clock\(\); focusTick\(\); endTick\(\);/);
  assert.match(main, /endUpdate\(\); viewFollow\(\); renderFocus\(\); renderAlarm\(\); renderEndMark\(\);/);
  // znacznik: dwa cele 48 px, odstęp 6 px, w rogu poza strefą 24 px modułu, fonty funkcji 16 px
  assert.equal(HTML.split('id="endmk"').length - 1, 1);
  const css = HTML;
  assert.match(css, /#endmk\{position:absolute;left:36px;top:8px;height:48px;display:none;align-items:center;gap:6px;z-index:4\}/);
  assert.match(css, /#endmk \.eo\{height:48px;/);
  assert.match(css, /#endmk \.ek\{flex:none;height:48px;min-width:56px;/);
  assert.match(css, /html\[data-surface="module"\] #endmk\{left:calc\(var\(--mo-safe\) \+ 12px\)\}/);
  for (const [sel, font] of [["#endmk .eo{", /font:600 17px\/1 var\(--sans\)/], ["#endmk .ek{", /font:600 16px\/1 var\(--mono\)/]] as const) {
    const i = css.indexOf(sel), rule = css.slice(i, css.indexOf("}", i));
    assert.match(rule, font, sel);
  }
  // nagłówek ekranu głównego („AGENTS · LAST 3 H”) ustępuje znacznikowi w tym samym rzędzie
  assert.match(HTML, /if \(!bh\.endMark\) ctx\.fillText\("AGENTS · "/);
});
