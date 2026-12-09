/** NOC-G · statyczne asercje na reżyserze animacji Glauki w stronie tablicy (`DOCK_PAGE_HTML`; WP-NOC K.10, propozycja K0-66).
 *  Bez przeglądarki: tekst strony i jej skrypt. Zachowanie w żywym silniku (dwie choreografie, pula medalionu, iskry, ✓, reduced motion)
 *  sprawdza `node packages/daemon/scripts/t-noc-glauka.mjs` (headless Chrome + piaskownica demona). */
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
/** Blok peta: od `var PET_ROWS` do obsługi dotyku sceny Master włącznie. */
function petBlock(): string {
  const src = mainScript();
  const a = src.indexOf("  var PET_ROWS = {"), b = src.indexOf('$("master").addEventListener("pointerdown"', a);
  assert.ok(a > 0 && b > a, "blok peta od PET_ROWS do dotyku sceny");
  return src.slice(a, src.indexOf("\n", b) + 1);
}
/** Literał obiektu albo tablicy po `var <name> = ` (do pasującego nawiasu). */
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
/** CSS dodany przez tor G: efekty dużej sowy i plakietka medalionu. */
function glaukaCss(): string {
  const a = HTML.indexOf("/* the director's effects (K0-66)"), b = HTML.indexOf("#pet-bdg.on{", a);
  const c = HTML.indexOf("/* the medallion's own badge (K0-66)"), d = HTML.indexOf("#med .pbd.on{", c);
  assert.ok(a > 0 && b > a && c > 0 && d > c, "bloki CSS NOC-G ze znacznikami");
  return HTML.slice(a, HTML.indexOf("}", b) + 1) + "\n" + HTML.slice(c, HTML.indexOf("}", d) + 1);
}

test("NOC-G: strona bez backticku i bez dolara z klamrą (String.raw), skrypt się parsuje", () => {
  assert.equal(HTML.includes(BT), false, "backtick w treści strony");
  assert.equal(HTML.includes("$" + "{"), false, "dolar z klamrą w treści strony");
  assert.doesNotThrow(() => new vm.Script(mainScript()));
});

test("NOC-G: petEvent jest funkcją w zasięgu skryptu strony i zna wszystkie rodzaje zdarzeń", () => {
  const src = mainScript(), blk = petBlock();
  assert.ok(src.includes("  function petEvent("), "function petEvent( w zasięgu skryptu (dwie spacje wcięcia)");
  for (const k of ["needs-new", "done-verified", "plan-error", "plan-sent", "spawned", "interrupted", "alarm-ack", "wake", "touch-owl", "touch-stage", "net-down", "companion-changed"])
    assert.ok(blk.includes('"' + k + '"'), "reżyser obsługuje " + k);
  // podpięcia: każde jedną linią w istniejącej funkcji
  for (const k of ['petEvent("plan-error")', 'petEvent("plan-sent")', 'petEvent("alarm-ack")', 'petEvent("wake")', 'petEvent("needs-new")', 'petEvent("done-verified")',
    'petEvent("net-down")', 'petEvent("companion-changed")', 'petEvent("touch-owl")', 'petEvent("touch-stage"'])
    assert.ok(src.includes(k), "podpięcie " + k);
  assert.equal(src.includes("petOnce("), false, "stary jednorazowy wiersz zastąpiony reżyserem");
});

test("NOC-G: PET_ROWS ma wiersze chodu 1 i 2 (8 × 120 ms), podpisy dla 1, 2, 9, 10", () => {
  const src = mainScript();
  const rows = JSON.parse(JSON.stringify(vm.runInNewContext("(" + literal(src, "PET_ROWS") + ")"))) as Record<string, number[]>;
  assert.deepEqual(rows[1], [120, 120, 120, 120, 120, 120, 120, 120]);
  assert.deepEqual(rows[2], [120, 120, 120, 120, 120, 120, 120, 120]);
  for (const r of [0, 3, 4, 5, 6, 7, 8]) assert.ok(Array.isArray(rows[r]) && rows[r].length >= 4, "wiersz " + r);
  const st = vm.runInNewContext("(" + literal(src, "PET_STATE") + ")") as Record<string, string>;
  assert.equal(st[1], "Walking"); assert.equal(st[2], "Walking"); assert.equal(st[9], "Looking around"); assert.equal(st[10], "Looking around");
});

test("NOC-G: pula medalionu bez wierszy ciała 1, 2, 3, 4, 6, a medTick nie rysuje nic spoza niej", () => {
  const src = mainScript();
  const pool = JSON.parse(JSON.stringify(vm.runInNewContext(literal(src, "MED_ROWS")))) as number[];
  assert.deepEqual([...pool].sort((a, b) => a - b), [0, 5, 7, 8, 9, 10]);
  for (const r of [1, 2, 3, 4, 6]) assert.equal(pool.includes(r), false, "wiersz " + r + " w puli medalionu");
  const a = src.indexOf("  function medTick("), b = src.indexOf("\n  }\n", a), med = src.slice(a, b);
  assert.ok(med.includes("MED_ROWS.indexOf(f.r) < 0"), "medTick odrzuca wiersz spoza puli");
  assert.equal(/pfRow\((1|2|3|4|6)[,)]/.test(src.slice(src.indexOf("  function petMedReact("), src.indexOf("  function petBigBase("))), false, "reakcje medalionu bez wierszy ciała");
});

test("NOC-G: medalion patrzy w górę — bez kierunków dolnej połowy (5–11), bez mrugnięcia wierszem 0, obroty górą, głowa w górze niżej w kole", () => {
  const src = mainScript();
  const sky = JSON.parse(JSON.stringify(vm.runInNewContext(literal(src, "MED_SKY")))) as number[];
  assert.deepEqual([...sky].sort((a, b) => a - b), [0, 1, 2, 14, 15], "niebo medalionu: 14, 15, 0, 1, 2");
  const med = src.slice(src.indexOf("  function petMedReact("), src.indexOf("  function petBigBase(")) + src.slice(src.indexOf("  function petMedBase("), src.indexOf("  function petBigLife("))
    + src.slice(src.indexOf("  function petMedLife("), src.indexOf("  function petdNext("));
  const dirs = [...med.matchAll(/pf(?:Dir|Tilt)\((\d+)/g)].map((m) => Number(m[1]));
  assert.ok(dirs.length >= 8, "medalion używa kierunków spojrzenia");
  for (const d of dirs) assert.ok(d <= 4 || d >= 12, "kierunek " + d + " patrzy w dół");
  assert.equal(/pfBlink\(|pfTurn\(|\{ r: 0, c: [1-9]/.test(med), false, "medalion bez mrugnięcia wierszem 0 i bez obrotu przez przód");
  for (const m of med.matchAll(/pfTurnSky\((\d+), (\d+)/g)) for (const d of [m[1], m[2]].map(Number)) assert.ok(d <= 4 || d >= 12, "obrót przez dół: " + m[0]);
  assert.ok(/pfDir\(medSky\(d\)/.test(med), "spojrzenie za dotykiem wypchnięte z dolnej połowy");
  // pfTurnSky z 0 do 12 idzie górą (15, 14, 13, 12), a medSky spycha dół na boki
  const fns = ["pfDir", "pfTurnSky", "medSky", "medLift"].map((n) => { const a = src.indexOf("  function " + n + "("), b = src.indexOf("\n  }\n", a); const e = src.indexOf("\n", a); return src.slice(a, src.slice(a, e).trim().endsWith("}") ? e : b + 4); }).join("\n");
  const ctx = vm.createContext({ PET: { rows: 11 } });
  vm.runInContext(fns, ctx);
  const turn = vm.runInContext("pfTurnSky(0, 12, 90, 1000).map(function (f) { return f.r + ',' + f.c; })", ctx) as string[];
  assert.deepEqual([...turn], ["10,7", "10,6", "10,5", "10,4"]);
  assert.deepEqual([5, 7, 8, 9, 11, 3, 13].map((d) => vm.runInContext("medSky(" + d + ")", ctx)), [4, 4, 12, 12, 12, 3, 13]);
  assert.deepEqual(["9,0", "9,1", "10,7", "9,2", "9,4", "10,4", "7,0", "10,0"].map((k) => { const [r, c] = k.split(",").map(Number); return Math.round((vm.runInContext("medLift({ r: " + r + ", c: " + c + " })", ctx) as number) * 100); }),
    [100, 100, 100, 67, 0, 0, 0, 0]);
  const mt = src.slice(src.indexOf("  function medTick("), src.indexOf("\n  }\n", src.indexOf("  function medTick(")));
  assert.ok(/MED_LIFT \* medLift\(f\)/.test(mt) && /, dy\);/.test(mt), "medTick rysuje głowę w górze niżej o MED_LIFT");
});

test("NOC-G: dwie powierzchnie mają osobne zegary, kolejki i generatory losowe", () => {
  const blk = petBlock();
  const m = /var PETD = \{ big: petSurf\((.*?)\), med: petSurf\((.*)\) \};/.exec(blk);
  assert.ok(m, "PETD.big i PETD.med");
  assert.notEqual(m[1], m[2], "różne ziarna");
  assert.ok(blk.includes("PET.timer = setTimeout(petTick") && blk.includes("MEDP.timer = setTimeout(medTick"), "dwa zegary na setTimeout");
  assert.equal(/requestAnimationFrame/.test(blk), false, "klatki peta bez rAF");
  assert.ok(blk.includes("petRowNow") && !/medTick[\s\S]{0,400}petRowNow\(\)/.test(blk.slice(blk.indexOf("function medTick("))), "medalion nie bierze wiersza z petRowNow");
});

test("NOC-G: reduced motion z nasłuchem zmiany; hak ?petfast=1 i ?companion=pet&pet=", () => {
  const blk = petBlock();
  assert.ok(blk.includes('matchMedia("(prefers-reduced-motion: reduce)")'), "zapytanie reduced-motion");
  assert.ok(/addEventListener\("change"/.test(blk), "nasłuch change dla reduced-motion");
  assert.ok(blk.includes("petfast=1") && blk.includes("PET_FAST"), "hak petfast");
  assert.ok(/companion=\(pet/.test(blk) && blk.includes("pet=(["), "hak companion/pet w zapytaniu");
  assert.ok(blk.includes("if (!DEMO_URL) return;"), "hak cfg tylko w demo z adresu");
});

test("NOC-G: dodany CSS używa tylko kolorów z palety UI-UX §5, tylko transform/opacity w przejściach, bez nieskończonych animacji", () => {
  const css = glaukaCss();
  assert.equal(/#[0-9a-fA-F]{3,8}\b/.test(css), false, "bez kolorów hex");
  assert.equal(/rgba?\(/.test(css), false, "bez rgb()");
  const vars = [...css.matchAll(/var\(--([a-z0-9-]+)\)/g)].map((m) => m[1]);
  for (const v of vars) assert.ok(["amber", "red", "green", "bg", "sans"].includes(v), "token spoza palety: --" + v);
  for (const t of css.matchAll(/transition:([^;}]*)/g)) for (const part of t[1].split(/,(?![^(]*\))/)) assert.ok(/^(transform|opacity) /.test(part.trim()), "przejście poza transform/opacity: " + part);
  assert.equal(/infinite/.test(css), false, "bez nieskończonych animacji (pulsowania)");
  assert.equal(/border-left/.test(css), false, "bez lewych pasków");
  // efekty ze skryptu: bez kolorów wpisanych w kod
  const blk = petBlock();
  assert.equal(/#[0-9a-fA-F]{6}\b|rgba?\(/.test(blk), false, "skrypt peta bez kolorów");
});

/* ---------- Glauka przy karcie (#perch: lepsze miejsce dla Glauki zamiast szerokiego paska głosu) ---------- */

/** Reguła CSS o dokładnie tym selektorze (pierwsza), jako mapa deklaracji. */
function rule(sel: string): Record<string, string> | null {
  const i = HTML.indexOf("\n" + sel + "{");
  if (i < 0) return null;
  const body = HTML.slice(HTML.indexOf("{", i) + 1, HTML.indexOf("}", i));
  const out: Record<string, string> = {};
  for (const d of body.split(";")) { const k = d.indexOf(":"); if (k > 0) out[d.slice(0, k).trim()] = d.slice(k + 1).trim(); }
  return out;
}
function fn(src: string, name: string): string {
  const a = src.indexOf("  function " + name + "(");
  assert.ok(a >= 0, "brak funkcji " + name);
  return src.slice(a, src.indexOf("\n  }\n", a) + 4);
}

test("Glauka przy karcie: rząd głosu karty pytania bez paska (bez tła, obwódki i zaokrąglonej ramki), 96 px, linia ≥16 px", () => {
  const r = rule("#ask .dc .tx .amic.avb");
  assert.ok(r, "reguła rzędu głosu");
  for (const k of ["background", "border", "border-radius", "box-shadow"]) assert.equal(r[k], undefined, "pasek wrócił: " + k + " = " + r[k]);
  assert.equal(r.height, "96px");
  const lb = rule("#ask .dc .tx .amic.avb .lb");
  assert.ok(lb && /\b16px\//.test(lb.font), "linia przy Glauce 16 px (funkcja)");
  assert.equal(HTML.includes("var(--tintbd);background:var(--tint)}\n#ask .dc .tx .amic.avb .lb"), false);
});

test("Glauka przy karcie: #perch jeden w stronie, ukryty poza kartą, w rzędzie głosu karty pytania i karty New agent", () => {
  assert.equal(HTML.split('<div id="perch" aria-hidden="true">').length - 1, 1);
  assert.equal(rule("#perch")?.display, "none", "#perch odstawiony = niewidoczny");
  assert.equal(rule(".amic.avb.ow > #perch")?.display, "block");
  const src = mainScript();
  const slot = fn(src, "perchSlot");
  assert.ok(slot.includes('akBody.querySelector(".amic.avb")') && slot.includes('#spw-f .amic.avb'), "miejsca: karta pytania i karta New agent");
  assert.ok(fn(src, "askMicApply").includes("perchPlace();") && fn(src, "renderSpawn").includes("perchPlace();") && fn(src, "askClose").includes("perchPlace();") && fn(src, "spawnClose").includes("perchPlace();"));
  // bez pól tekstowych: rząd głosu i pierwsza wiadomość to przyciski, nie input/textarea
  for (const f of ["voiceBtn", "renderSpawn"]) assert.equal(/<input|<textarea|contenteditable/.test(fn(src, f)), false, f + " z polem");
  assert.match(fn(src, "voiceBtn"), /data-aact="mic"/);
});

test("Glauka przy karcie: trzecia powierzchnia reżysera — własny zegar setTimeout, własny generator, stany słucha/rozpoznaje/spoczynek z wierszy atlasu", () => {
  const blk = petBlock();
  const m = /var PERCH = \{[^\n]*s: petSurf\((.*?)\), slot: /.exec(blk);
  assert.ok(m, "PERCH.s = petSurf(...)");
  const seeds = /var PETD = \{ big: petSurf\((.*?)\), med: petSurf\((.*)\) \};/.exec(blk);
  assert.ok(seeds && m[1] !== seeds[1] && m[1] !== seeds[2], "inne ziarno niż duża sowa i medalion");
  assert.ok(blk.includes("PERCH.timer = setTimeout(perchTick"), "zegar na setTimeout");
  const base = fn(mainScript(), "perchBase");
  assert.ok(/"rec"[^\n]*perchDir\(0, /.test(base), "słucha = głowa uniesiona (kierunek 0)");
  assert.ok(/r: 6, c: 0/.test(base), "atlas v1 bez wierszy spojrzeń: wiersz 6");
  assert.ok(/"busy"[^\n]*pfRow\(7/.test(base), "rozpoznaje = wiersz pracy 7");
  assert.ok(/r: 0, c: 0/.test(base) && /life: "rest"/.test(base), "spoczynek: przód, z życiem");
  assert.ok(fn(mainScript(), "perchPlace").includes('petClip("nod", 1, pfRow(8))'), "transkrypcja = jedno skinienie (wiersz 8)");
  assert.equal(/requestAnimationFrame/.test(blk), false, "klatki Glauki bez rAF (poziom głosu żyje poza blokiem peta)");
  // ciało: komórka w 0,5 (96 × 104), rysowana z arkusza peta tablicy albo Glauki z ~/.codex/pets
  assert.match(fn(mainScript(), "perchPet"), /petActive\(\) \? petById\(cfg\.pet\) : petById\("glauka"\)/);
  assert.match(fn(mainScript(), "perchTick"), /Math\.round\(96 \* k\), H = Math\.round\(104 \* k\)/);
});

test("Glauka przy karcie: CSS z tokenów, wejście ≤220 ms tylko transform/opacity, bez nieskończonych animacji, reduced motion", () => {
  const a = HTML.indexOf("/* the module has no keyboard (no text field there)"), b = HTML.indexOf("@media (prefers-reduced-motion:reduce){#perch.in canvas", a);
  assert.ok(a > 0 && b > a, "blok CSS Glauki przy karcie");
  const css = HTML.slice(a, HTML.indexOf("\n", b));
  assert.equal(/#[0-9a-fA-F]{3,8}\b/.test(css), false, "bez kolorów hex");
  assert.equal(/infinite/.test(css), false, "bez nieskończonych animacji");
  assert.equal(/border-left/.test(css), false, "bez lewych pasków");
  assert.match(css, /#perch\.in canvas\{animation:perchin \.22s /);
  for (const kf of css.matchAll(/@keyframes perchin\{([^}]*\}[^}]*\}[^}]*\})\}/g)) assert.equal(/(?:^|[{;])(?!opacity|transform)[a-z-]+:/.test(kf[1].replace(/\d+%\{/g, "{")), false, "perchin tylko opacity/transform");
  for (const t of css.matchAll(/transition:([^;}]*)/g)) for (const part of t[1].split(/,(?![^(]*\))/)) assert.ok(/^(transform|opacity) |^none$/.test(part.trim()), "przejście poza transform/opacity: " + part);
  assert.match(css, /prefers-reduced-motion:reduce\)\{#perch\.in canvas\{animation:none\}/);
});

test("Glauka przy karcie: karta New agent — Glauka przyjmuje pierwszą wiadomość (task), medalion nie słucha drugi raz", () => {
  const src = mainScript();
  assert.match(src, /spwEl\.addEventListener\("pointerdown", function \(e\) \{ var el = e\.target\.closest \? e\.target\.closest\("#spw \.amic"\) : null; if \(el && spawnCur && !spawnCur\.busy\) micDownOn\(el, e, "task"\); \}\);/);
  assert.match(fn(src, "micUI"), /medState\(ask \|\| \(sp && perchCan\(\)\) \? "" : state\)/);
  assert.ok(src.includes('closest("#ask .amic, #spw .amic")'), "nagranie przykładowe demo także z karty New agent");
});

test("GLAUKA-ROZMOWA §8: w rozmowie sowa nagłówka to ta sama duża sowa reżysera (44×48), nastrój: słucha 6, myśli 7, mówi 3", () => {
  const src = mainScript();
  assert.ok(HTML.includes("#pet.cv #pet-c{left:14px;top:0;width:44px;height:48px}"), "płótno #pet-c w nagłówku rozmowy");
  assert.equal(HTML.split('id="pet-c"').length - 1, 1, "jedno płótno dużej sowy (bez drugiej sowy w nagłówku)");
  assert.ok(/petHold\(CONV\.say && CONV\.say\.state === "speaking" \? 3 : null\)/.test(src), "mówi = wiersz 3");
  assert.ok(src.includes('petHold(state === "rec" ? 6 : state === "busy" ? 7 : CONV && CONV.pend ? 7 : null)'), "słucha 6, myśli 7 do odpowiedzi");
  // no rAF in the conversation: the owl's frames stay the director's (NOC-G)
  const a = src.indexOf("/* ---------- Glauka's conversation (WP-GLAUKA-ROZMOWA"), b = src.indexOf("  function convTick() {", a);
  assert.ok(a > 0 && b > a);
  assert.equal(src.slice(a, b).includes("requestAnimationFrame"), false);
});
