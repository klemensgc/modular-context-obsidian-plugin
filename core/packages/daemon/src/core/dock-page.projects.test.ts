/** NOC-B · statyczne asercje na stronie tablicy (`DOCK_PAGE_HTML`) dla trybu Projects, ekranu projektu, karty uruchomienia i Stop turn
 *  (WP-NOC K.3–K.9, propozycje K0-60…K0-65). Bez przeglądarki: tekst strony i jej skrypt. Zachowanie w żywym silniku sprawdza T-INT-3
 *  (`node packages/daemon/scripts/t-int-3.mjs --only noc`: warianty projects, spawn, interrupt, projectsold). */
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
/** Treść funkcji `function <name>(` do pierwszej linii `  }` na tym samym wcięciu (funkcje strony mają dwie spacje wcięcia). */
function fnBody(src: string, name: string): string {
  const a = src.indexOf("  function " + name + "(");
  assert.ok(a >= 0, "brak funkcji " + name);
  const b = src.indexOf("\n  }\n", a);
  assert.ok(b > a, "brak końca funkcji " + name);
  return src.slice(a, b + 4);
}
function cssBlock(): string {
  const a = HTML.indexOf("/* NOC-B · projects"), b = HTML.indexOf("/* /NOC-B */");
  assert.ok(a > 0 && b > a, "blok CSS NOC-B ze znacznikami");
  return HTML.slice(a, b);
}

test("NOC-B: strona bez backticku i bez dolara z klamrą (String.raw), skrypt się parsuje", () => {
  assert.equal(HTML.includes(BT), false, "backtick w treści strony");
  assert.equal(HTML.includes("$" + "{"), false, "dolar z klamrą w treści strony");
  assert.doesNotThrow(() => new vm.Script(mainScript()));
});

test("NOC-B: napisy trybu Projects, ekranu projektu, karty i arkusza", () => {
  for (const s of ['["project", "Projects"]', ">New agent<", "Stop turn", "Close done (", " and say the first message", "Starts without a first message",
    '"Started in "', "Open Obsidian on the Mac to start agents", "Too many starts. Try again in ", "Obsidian has too many terminals open", "This project can't start agents",
    "Only you can start agents", "Couldn't start the agent", "Stopped the turn", "Agent isn't working", "Can't reach its terminal", "You're typing in that terminal"]) {
    assert.ok(HTML.includes(s), "brak napisu: " + s);
  }
});

test("NOC-B: opcja Projects tylko, gdy demon wysyła projects (stary demon: brak opcji, porządek Recent)", () => {
  const src = mainScript();
  assert.match(src, /segRow\("Sort", "lsort", \[\["recent", "Recent"\], \["state", "By state"\]\]\.concat\(projsOn\(\) \? \[\["project", "Projects"\]\] : \[\]\), listSort\(\)\)/);
  assert.match(fnBody(src, "listSort"), /s === "project" && !projsOn\(\) \? "recent" : s/);
  assert.match(fnBody(src, "projsOn"), /Array\.isArray\(data\.projects\)/);
  // 400 starego demona: powrót do poprzedniej wartości, bez toastu
  const set = fnBody(src, "setListSort");
  assert.match(set, /postJ\("\/api\/settings"/);
  assert.match(set, /st === 400/);
  assert.equal(/toast\(/.test(set), false, "odmowa sortowania bez komunikatu błędu");
});

test("NOC-B: dokładnie jedno miejsce woła /api/spawn — Start karty, zawsze z confirm:true i target:\"auto\"", () => {
  const src = mainScript();
  const all = [...src.matchAll(/"\/api\/spawn"/g)].map((m) => src.slice(Math.max(0, m.index! - 40), m.index! + 40));
  const calls = all.filter((s) => /(postJ|post|fetch)\("\/api\/spawn"/.test(s));
  const demo = all.filter((s) => /path === "\/api\/spawn"/.test(s));
  assert.equal(calls.length, 1, "jedno wywołanie /api/spawn: " + calls.join(" | "));
  assert.equal(calls.length + demo.length, all.length, "inne wystąpienia /api/spawn poza atrapą demo: " + all.join(" | "));
  const start = fnBody(src, "spawnStart");
  assert.ok(start.includes('postJ("/api/spawn", body'), "wywołanie w spawnStart");
  assert.match(start, /var body = \{ project: c\.project, provider: c\.provider, target: "auto", confirm: true \}/);
  // spawnStart tylko z przycisku Start karty
  const uses = [...src.matchAll(/spawnStart\(\)/g)].length;
  assert.equal(uses, 2, "spawnStart: definicja + jedno wywołanie (spawnAct, Start)");
  assert.match(fnBody(src, "spawnAct"), /if \(k === "start" && !el\.classList\.contains\("dis"\)\) spawnStart\(\);/);
  // plan nadzorcy tylko otwiera kartę
  assert.equal(/spawnStart|\/api\/spawn/.test(fnBody(src, "requestPlan")), false, "plan nie uruchamia");
  assert.match(fnBody(src, "requestPlan"), /spawnOpen\(\{ project: msg\.spawn\.project/);
  // strona nigdy nie składa trybu auto (polecenie buduje demon)
  assert.equal(/dangerously-skip-permissions|full-auto/.test(src), false);
});

test("NOC-B: Stop turn tylko przy canInterrupt, POST /api/interrupt {id}, petEvent przez typeof", () => {
  const src = mainScript();
  assert.match(fnBody(src, "fillSheet"), /a\.canInterrupt === true \? '<span class="bt stp" data-sact="interrupt" role="button"><i><\/i>Stop turn<\/span>' : ""/);
  assert.match(fnBody(src, "interruptAgent"), /postJ\("\/api\/interrupt", \{ id: id \}/);
  assert.ok(src.includes('if (typeof petEvent === "function") petEvent("spawned")'));
  assert.ok(src.includes('if (typeof petEvent === "function") petEvent("interrupted")'));
  // Stop turn bez czerwieni: zwykły .bt (Close zostaje jak był)
  assert.equal(/\.bt\.stp[^{]*\{[^}]*(--red|--tstuck)/.test(HTML), false);
});

test("NOC-B: CSS tylko z tokenów palety (UI-UX §5): bez literałów kolorów, każdy var(--x) zdefiniowany w :root", () => {
  const css = cssBlock();
  assert.equal(/#[0-9a-fA-F]{3,8}\b/.test(css), false, "literał hex w bloku NOC-B");
  assert.equal(/rgba?\((?!var\()/.test(css), false, "literał rgb/rgba w bloku NOC-B");
  assert.equal(/\b(blue|cyan|teal|turquoise|aqua)\b/i.test(css), false, "błękity");
  assert.equal(/border-left\s*:/.test(css), false, "lewy pasek");
  const root = /:root\{([\s\S]*?)\n\}/.exec(HTML);
  assert.ok(root, ":root");
  const defined = new Set([...root![1].matchAll(/--([a-z0-9-]+):/g)].map((m) => m[1]));
  for (const m of css.matchAll(/var\(--([a-z0-9-]+)\)/g)) assert.ok(defined.has(m[1]), "token spoza :root: --" + m[1]);
  // tekst ≥ 15 px, przejścia tylko opacity/transform/tło (≤ 220 ms)
  for (const m of css.matchAll(/font:\s*\d+\s+(\d+)px/g)) assert.ok(+m[1] >= 15, "czcionka " + m[1] + " px");
  for (const m of css.matchAll(/transition:([^;}]+)/g)) for (const part of m[1].split(",")) {
    const ms = /(\.\d+|\d+(?:\.\d+)?)s/.exec(part);
    if (ms) assert.ok(parseFloat(ms[1]) <= 0.22, "przejście > 220 ms: " + part);
  }
  // ruch tylko dla „czeka” (pulsowanie kropki needs) i z wyłączeniem w prefers-reduced-motion
  assert.deepEqual([...css.matchAll(/animation:([a-z]+)/g)].map((m) => m[1]).filter((x) => x !== "none"), ["pulse"]);
  assert.match(css, /@media \(prefers-reduced-motion:reduce\)\{\.ph\.s-needs \.pd\{animation:none\}/);
});

test("NOC-B: cele dotyku ≥ 48 px (nagłówek 56, akcje 68, wybór dostawcy 56) i akcje ekranu projektu nad grzbietem medalionu", () => {
  const css = cssBlock();
  assert.match(css, /\.ph\{height:56px;/);
  assert.match(css, /#spw \.spv \.pv\{flex:1;height:56px;/);
  assert.match(HTML, /\.bt\{height:68px;/);
  // widok 120–632; akcje bottom 54 → dół na y 578 (grzbiet paska od 588); karta kończy się na 576 (pasek i medalion wolne)
  assert.match(css, /#proj \.pja\{position:absolute;left:12px;right:12px;bottom:54px;/);
  assert.match(css, /#spw\{position:absolute;left:0;top:0;width:720px;height:576px;/);
});
