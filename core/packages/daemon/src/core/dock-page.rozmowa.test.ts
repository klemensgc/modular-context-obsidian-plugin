/** GLAUKA-ROZMOWA · statyczne asercje na ekranie rozmowy Glauki w stronie tablicy (`DOCK_PAGE_HTML`; WP-GLAUKA-ROZMOWA §6.4, §7.3, §8).
 *  Bez przeglądarki: tekst strony, jej CSS i wycięte czyste funkcje uruchomione w `vm`. Zachowanie w żywym silniku (sceny 1–11, zrzuty
 *  720×720) sprawdza `node packages/daemon/scripts/t-rozmowa.mjs` (headless Chrome + piaskownica demona, podstawiony fetch). */
import test from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import { DOCK_PAGE_HTML } from "./dock-page";

const HTML = DOCK_PAGE_HTML;
const BT = String.fromCharCode(96);

function mainScript(): string {
  const found = [...HTML.matchAll(/<script([^>]*)>([\s\S]*?)<\/script>/g)].map((m) => m[2]).filter((b) => b.includes('var BUILD = "__MC_DOCK_BUILD__"'));
  assert.equal(found.length, 1, "dokładnie jeden skrypt z BUILD");
  return found[0];
}
/** Blok rozmowy: od komentarza nagłówka do convTick włącznie. */
function convBlock(): string {
  const src = mainScript();
  const a = src.indexOf("/* ---------- Glauka's conversation (WP-GLAUKA-ROZMOWA"), b = src.indexOf("  function convTick() {", a);
  assert.ok(a > 0 && b > a, "blok rozmowy od nagłówka do convTick");
  return src.slice(a, src.indexOf("\n  }\n", b) + 4);
}
/** CSS ekranu rozmowy: od komentarza GLAUKA-ROZMOWA §8 do reduced motion tego bloku. */
function convCss(): string {
  const a = HTML.indexOf("/* GLAUKA-ROZMOWA §8: Glauka's conversation on the module"), b = HTML.indexOf("@media (prefers-reduced-motion:reduce){#cv .cva", a);
  assert.ok(a > 0 && b > a, "blok CSS rozmowy ze znacznikiem");
  return HTML.slice(a, HTML.indexOf("\n", b));
}
/** Literał tablicy albo obiektu po `var <name> = `. */
function literal(src: string, name: string): string {
  const a = src.indexOf("var " + name + " = ");
  assert.ok(a >= 0, "brak " + name);
  const open = src.indexOf(src[a + name.length + 7] === "[" ? "[" : "{", a), close = src[open] === "[" ? "]" : "}";
  let depth = 0;
  for (let i = open; i < src.length; i++) {
    if (src[i] === src[open]) depth++;
    else if (src[i] === close && --depth === 0) return src.slice(open, i + 1);
  }
  throw new Error("niedomknięty literał " + name);
}
/** Ciało `function <name>(` z bloku (do pasującej klamry). */
function fn(src: string, name: string): string {
  const a = src.indexOf("function " + name + "(");
  assert.ok(a >= 0, "brak funkcji " + name);
  let depth = 0;
  for (let i = src.indexOf("{", a); i < src.length; i++) {
    if (src[i] === "{") depth++;
    else if (src[i] === "}" && --depth === 0) return src.slice(a, i + 1);
  }
  throw new Error("niedomknięta funkcja " + name);
}

test("ROZMOWA: strona bez backticku i dolara z klamrą, skrypt się parsuje", () => {
  assert.equal(HTML.includes(BT), false, "backtick w treści strony (String.raw)");
  assert.equal(HTML.includes("$" + "{"), false, "dolar z klamrą w treści strony");
  assert.doesNotThrow(() => new vm.Script(mainScript()));
});

test("ROZMOWA §6.4: CONFIRM_WORDS i DECLINE_WORDS = tabela kontraktu (identyczne z GlaukaConfirm.swift)", () => {
  const blk = convBlock();
  assert.deepEqual(JSON.parse(literal(blk, "CONFIRM_WORDS")), ["tak", "tak wyślij", "wyślij", "dawaj", "yes", "send", "send it", "do it"]);
  assert.deepEqual(JSON.parse(literal(blk, "DECLINE_WORDS")), ["nie", "anuluj", "no", "cancel", "stop"]);
});

test("ROZMOWA §6.4: zgoda tylko całą frazą po normalizacji; „ok”, „okay”, „jasne”, „yeah” nie są zgodą", () => {
  const blk = convBlock(), ctx: any = {};
  vm.runInNewContext("var CONFIRM_WORDS = " + literal(blk, "CONFIRM_WORDS") + "; var DECLINE_WORDS = " + literal(blk, "DECLINE_WORDS") + ";\n" + fn(blk, "convNorm") +
    "\nthis.yes = function (t) { return CONFIRM_WORDS.indexOf(convNorm(t)) >= 0; }; this.no = function (t) { return DECLINE_WORDS.indexOf(convNorm(t)) >= 0; };", ctx);
  for (const t of ["Yes.", "yes", "  YES!  ", "Tak, wyślij.", "tak wyślij", "Send it!", "do it", "Dawaj!", "Wyślij"]) assert.equal(ctx.yes(t), true, "zgoda: " + t);
  for (const t of ["ok", "OK.", "okay", "jasne", "yeah", "yes please send the other one", "tak, ale nie teraz", "sure"]) assert.equal(ctx.yes(t), false, "nie zgoda: " + t);
  for (const t of ["No.", "nie", "Anuluj!", "cancel", "stop"]) assert.equal(ctx.no(t), true, "odmowa: " + t);
  assert.equal(ctx.no("stop Forms"), false, "polecenie z obiektem idzie do planera");
});

test("ROZMOWA §8: na ekranie rozmowy nic nie gaśnie samo (bez petFadeLater), powrót: ×, gest w dół, 3 min bez dotyku i mowy", () => {
  const blk = convBlock();
  assert.equal(blk.includes("petFadeLater"), false, "petFadeLater w bloku rozmowy");
  assert.ok(/CONV_IDLE = 180000\b/.test(blk), "3 min bez dotyku");
  assert.ok(fn(blk, "convTick").includes("Math.max(lastTouch, CONV.heard)"), "dotyk albo mowa odnawia");
  assert.ok(fn(blk, "convClose").includes("foldHome()"), "× wraca do tarczy");
  assert.ok(fn(blk, "convSwUp").includes("convClose()"), "gest w dół po nagłówku zamyka");
  // the conversation keeps the board awake: petLive covers it (no home fold, no saver while open)
  assert.ok(/function petLive\(\) \{ return convLive\(\) \|\|/.test(mainScript()), "petLive obejmuje rozmowę");
  // a tap beside the answer cancels nothing: the stage click only dismisses the old bubble (pex), never CONV
  assert.ok(!/petDismiss\(\)[^\n]*CONV|CONV[^\n]*petDismiss\(\)/.test(mainScript()));
});

test("ROZMOWA §4/§8: wątek c_ + 12 hex w sessionStorage (try/catch), ≤ 8 wymian, 20 min, New chat = nowe id", () => {
  const blk = convBlock();
  assert.ok(/CONV_TTL = 1200000\b/.test(blk) && /CONV_MAX = 8\b/.test(blk));
  assert.ok(/CONV\.id = "c_" \+ convHex\(\)/.test(blk));
  const save = fn(blk, "convSave");
  assert.ok(/try \{ sessionStorage\.setItem\(/.test(save) && save.includes("catch"), "zapis w try/catch");
  assert.ok(/sessionStorage\.getItem\(CONV_KEY\)/.test(blk) && /\/\^c_\[0-9a-f\]\{12\}\$\//.test(blk), "odczyt z walidacją id");
  const ctx: any = {};
  vm.runInNewContext(fn(blk, "convHex") + "\nthis.h = convHex;", Object.assign(ctx, { crypto: { getRandomValues: (a: Uint8Array) => { for (let i = 0; i < a.length; i++) a[i] = (i * 37 + 5) & 255; return a; } }, Uint8Array }));
  assert.match(ctx.h(), /^[0-9a-f]{12}$/);
  assert.ok(fn(blk, "convAct").includes('act === "new"') && fn(blk, "convAct").includes("convThread(true)"));
});

test("ROZMOWA §5.1: ciało planu z personą; conversationId i surface tylko przy commander.glauka; „Thinking…”", () => {
  const src = mainScript(), rp = fn(src, "requestPlan");
  assert.ok(rp.includes('if (pet) body.persona = "glauka";'));
  assert.ok(rp.includes('if (cv && mcap().glauka) { body.conversationId = CONV.id; body.surface = "module"; }'));
  assert.ok(rp.includes('text: pet ? "Thinking…" : "Drafting prompts…"'), "sowa myśli, nie szkicuje promptów");
  assert.ok(rp.includes("convLand(cv, msg, p)"));
  // the Mac window keeps its bubble and keyboard: the conversation is the module's (and the plain board's)
  assert.ok(/function convOn\(\) \{ return SURFACE !== "window" && petActive\(\); \}/.test(src));
  assert.ok(fn(src, "petAsk").includes("if (convOn()) { convAsk(text); return; }"));
});

test("ROZMOWA §5.3: akcje istniejącymi trasami + POST /api/glauka/did tylko przy commander.glauka.did", () => {
  const blk = convBlock(), run = fn(blk, "convRun"), did = fn(blk, "convDid");
  assert.ok(run.includes('postJ("/api/focus", { id: s.agentId, resume: true }'), "open = klik w wiersz");
  assert.ok(run.includes('postJ("/api/follow", { id: s.agentId, on: true }'));
  assert.ok(run.includes('postJ("/api/answer", { id: s.agentId, requestId: s.requestId, option: s.option, by: "module" }'));
  assert.ok(run.includes('postJ("/api/commander/send", { planId: s.planId }'));
  assert.ok(run.includes('postJ("/api/interrupt", { id: s.agentId }'));
  assert.ok(run.includes("Date.now() >= ex.plan.exp") && run.includes('"expired"'), "plan wygasły → komunikat");
  assert.ok(did.includes("gc.did !== true") && did.includes('postJ("/api/glauka/did"'), "did tylko przy nowym demonie");
  assert.ok(/b\.label = s\.label\.slice\(0, 80\)/.test(did), "etykieta odpowiedzi ≤ 80");
  // send, answer and stop are never "now": the page forces confirm whatever the model said
  const sug = fn(blk, "convSug");
  for (const k of ["answer", "send"]) assert.ok(new RegExp('s\\.kind === "' + k + '"[^\\n]*o\\.run = "confirm"').test(sug), k + " → confirm");
  assert.ok(sug.includes('if (s.kind === "stop") o.run = "confirm";'));
  assert.ok(fn(blk, "convLand").includes('s.run === "now" && (s.kind === "open" || s.kind === "follow")'), "od razu tylko open/follow");
});

test("ROZMOWA §7.3: most say (strona → aplikacja), __moSay, FOLLOW przez {voice:\"start\", auto:true}", () => {
  const src = mainScript(), blk = convBlock();
  const sp = fn(blk, "convSpeak");
  assert.ok(sp.includes('moPost({ say: { rid: rid, text: text, lang: ex.lang === "en" ? "en" : "pl" } })'));
  assert.ok(sp.includes(".slice(0, 200)") && sp.includes("CONV.mute") && sp.includes("moHost()"), "≤ 200, wyciszenie, tylko pod hostem");
  assert.ok(fn(blk, "convHush").includes('moPost({ say: "stop" })'));
  assert.ok(blk.includes("window.__moSay = function (e) {"));
  assert.ok(/e\.state === "done" && e\.engine !== "off"\) convFollow\(\)/.test(blk), "FOLLOW po done");
  const rs = fn(src, "recStartNative");
  assert.ok(rs.includes("context: voiceContext([]), auto: true })"), "pole auto w starcie");
  assert.ok(rs.includes("if (!auto) convHush();"), "R4: nagranie ucisza mowę");
  // the follow-up take ends quietly (no "nothing heard" note)
  const mv = src.slice(src.indexOf("window.__moVoice = function (e) {"), src.indexOf("window.__moCaps = function"));
  assert.ok(mv.includes('else if (!me.auto) note(tr("voice.err.nothing-heard"))') && mv.includes("!me.auto && !Object.prototype.hasOwnProperty.call(VOICE_SILENT"));
  assert.ok(mv.includes('e.state === "partial"') && mv.includes("CONV.words"), "słowa na żywo");
});

test("ROZMOWA §8: CSS — tekst ≥ 16 px (mono ≥ 15), cele ≥ 48 px, pastylki 64 px w obrysie, pole odpowiedzi 332 px, bez pasków akcentu", () => {
  const css = convCss();
  for (const m of css.matchAll(/font:\s*(\d{3})\s+(\d+)px\/[^;]*var\(--(sans|mono)\)/g)) {
    const px = +m[2], mono = m[3] === "mono";
    assert.ok(px >= (mono ? 15 : 16), "font " + m[0]);
  }
  assert.ok(/#cv \.cvb\{[^}]*width:48px;height:48px/.test(css), "przyciski nagłówka 48×48");
  const pill = /#cv \.cvp\{([^}]*)\}/.exec(css)![1];
  assert.ok(/height:64px/.test(pill) && /border:1\.5px solid/.test(pill) && !/background:var\(--(accf|cu|cu2)\)/.test(pill), "pastylka 64 px w obrysie");
  assert.ok(!/#cv \.cvp\.cf\{[^}]*background/.test(css), "confirm bez wypełnienia");
  assert.ok(/#cv \.cva\{[^}]*top:48px;width:688px;height:332px;[^}]*touch-action:pan-y/.test(css), "odpowiedź 332 px, pan-y");
  assert.ok(/#cv \.cvx\{[^}]*top:388px;[^}]*height:64px/.test(css), "akcje y 508–572 strony");
  assert.ok(!/border-left:\s*\d+px solid var\(--(cu|cu2|accf)\)/.test(css), "bez lewego paska akcentu");
  assert.equal(/Show more|\.more\{display/.test(convBlock()), false, "bez „Show more” w rozmowie");
});

test("ROZMOWA: teksty linii wyniku pl i en mają te same klucze; etykiety UI po angielsku", () => {
  const blk = convBlock(), cvt = JSON.parse(literal(blk, "CVT").replace(/(\w+):/g, '"$1":'));
  assert.deepEqual(Object.keys(cvt.pl).sort(), Object.keys(cvt.en).sort());
  for (const k of ["listening", "transcribing", "thinking", "latest", "open"]) assert.equal(cvt.pl[k], cvt.en[k], "etykieta UI " + k + " po angielsku");
  for (const l of ['aria-label="Voice"', 'aria-label="New chat"', 'aria-label="Close"', 'aria-label="Conversation"']) assert.ok(HTML.includes(l), l);
});

test("ROZMOWA: język odpowiedzi bez pola lang (stary demon) z pytania", () => {
  const blk = convBlock(), ctx: any = {};
  vm.runInNewContext("var LANG = 'en';\n" + fn(blk, "convLang") + "\nthis.l = convLang;", ctx);
  assert.equal(ctx.l("Co zrobiliśmy dzisiaj?"), "pl");
  assert.equal(ctx.l("co teraz"), "pl");
  assert.equal(ctx.l("What did we do today?"), "en");
  assert.equal(ctx.l("Open it"), "en");
  assert.equal(ctx.l("Deck?"), "en", "remis → język tablicy");
});

test("ROZMOWA: atrapa demo odpowiada polem glauka i zna /api/answer, /api/follow, /api/glauka/did", () => {
  const src = mainScript();
  assert.ok(src.includes('if (path === "/api/commander/plan" && b.persona === "glauka"') && src.includes("function demoGlauka(b, T)"));
  assert.ok(/glauka: \{ v: 1, journal: "on", thread: true, suggestions: true, did: true \}/.test(src), "demo ma commander.glauka");
  assert.ok(src.includes('if (path === "/api/follow" || path === "/api/glauka/did") return [200, { ok: true }];'));
});

test("rewizja 17.11: stuknięcie w medalion przy sowie zaczyna i kończy nagranie także bez otwartej rozmowy; podpowiedź „Tap to talk”", () => {
  const src = mainScript();
  assert.match(src, /function medTapMode\(\) \{ return medMode === "tap" \|\| \(!spawnCur && convOn\(\)\); \}/);
  assert.match(src, /var convTap = medMode !== "tap" && !spawnCur && !ambient && convOn\(\);/, "bez warunku convShown() i bez warunku zakładki");
  assert.ok(!/convTap = [^;]*convShown\(\)/.test(src));
  assert.match(src, /\$\("med-tipt"\)\.textContent = tr\(medTapMode\(\) \? "med\.hint\.tap" : "med\.hint"\)/);
});

test("rewizja 17.11: zgoda słowem nie działa dla planu starego demona (bez listy „nigdy sam”)", () => {
  const b = convBlock();
  assert.match(b, /function convPendConfirm\(\) \{[\s\S]*?if \(!ex \|\| ex\.old \|\| Date\.now\(\) - ex\.t > CONV_WORD_MS\) return null;/);
});

test("rewizja 17.11: linia wyniku obok przycisków — przyciski, które nie zadziałały, zostają; przycisk w trakcie mowy ją ucisza", () => {
  const b = convBlock();
  const acts = b.slice(b.indexOf("function convActions()"), b.indexOf("function renderConv()"));
  assert.ok(!/else if \(ex\.line\)/.test(acts), "linia nie zastępuje już przycisków");
  assert.match(acts, /h = lh \+ pills\.slice\(0, lh \? \(ln && ln\.act \? 1 : 2\) : 3\)/);
  assert.match(acts, /!\(ln && ln\.sid && ln\.sid === s\.id\)/, "znika tylko przycisk, którego dotyczy linia");
  assert.match(acts, /cvt\(ex\.lang, "speaking"\)/, "napis w trakcie mowy");
  const run = b.slice(b.indexOf("function convRun(ex, s)"), b.indexOf("function convCount("));
  assert.match(run, /convHush\(\);/);
  assert.match(convCss(), /#cv \.cvl\.sl\{flex:0 1 240px/);
  assert.match(convCss(), /#cv \.cva\.old\{opacity:0\}/, "w trakcie myślenia poprzednia odpowiedź znika");
});

test("rewizja 17.11: zdania wyniku po polsku w pierwszej osobie", () => {
  const b = convBlock();
  for (const w of ["Odpowiedziałam {n}: {o}.", "Otworzyłam {n}.", "Zatrzymałam {n}.", "Wysłałam do {n}."]) assert.ok(b.includes(w), w);
  for (const w of ["Odpowiedziane", "Otwarty {n}", "Zatrzymany {n}", "Wysłane do"]) assert.ok(!b.includes(w), w);
});
