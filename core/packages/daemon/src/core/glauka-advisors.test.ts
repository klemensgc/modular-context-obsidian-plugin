/** Agent Gallery 1B: doradcy w plikach (`glauka-advisors.ts`) — metryczka, wbudowani doradcy (zasiew, odświeżenie po aktualizacji), zapis z wersjami,
 *  pieczęcie (zmiana poza galerią, nieprzeczytany import, ścieżki dopisane poza oknem), limity, kosz. Piaskownica w tmp. */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { AdvisorError, AdvisorStore, BUILTIN_ADVISORS, parsePersona, renderPersona, slug } from "./glauka-advisors";

function sandbox() {
  const root = mkdtempSync(join(tmpdir(), "mo-galeria-adv-"));
  const home = join(root, "home"); mkdirSync(home);
  const dir = join(root, "autopilot");
  let t = 1_763_400_000_000;
  const store = new AdvisorStore({ dir, home, now: () => ++t });
  return { root, home, dir, store, close: () => rmSync(root, { recursive: true, force: true }) };
}
const code = async (p: Promise<unknown>) => { try { await p; return "ok"; } catch (e) { return e instanceof AdvisorError ? `${e.status} ${e.code}` : String(e); } };

test("parser metryczki: pola, lista context, komentarz, nieznany klucz, zły układ", () => {
  const p = parsePersona("---\nname: Rocket\nperspective: Asks what # breaks first.\ncolor: sand   # comment\nvault: false\ncontext:\n  - ~/a.md\n  - \"~/b dir/\"\nmood: happy\n---\nBody text\n");
  assert.equal(p.ok, true);
  assert.equal(p.meta.name, "Rocket"); assert.equal(p.meta.perspective, "Asks what # breaks first."); assert.equal(p.meta.color, "sand");
  assert.equal(p.meta.vault, false); assert.deepEqual(p.meta.context, ["~/a.md", "~/b dir/"]); assert.deepEqual(p.meta.unknown, ["mood"]);
  assert.equal(p.body, "Body text\n");
  assert.equal(parsePersona("---\nname: x\n  - stray\n---\nb").ok, false);
  assert.equal(parsePersona("---\nname: x\nno colon here\n---\nb").ok, false);
  assert.equal(parsePersona("no meta").body, "no meta");
  const r = renderPersona({ name: "A: B", perspective: "p", color: "moss", look: "", vault: true, recent: false, context: ["~/x"] }, "Hi");
  const back = parsePersona(r);
  assert.equal(back.meta.name, "A: B"); assert.deepEqual(back.meta.context, ["~/x"]); assert.equal(back.body, "Hi\n");
  assert.equal(slug("Żółw Łoś 1!"), "zolw-los-1");
});

const BUILTIN_ORDER = ["first-principles", "understanding", "offer", "leverage"];

test("list: pierwszy zasiew na pustym katalogu = czterej wbudowani w kolejności, włączeni i gotowi; restart niczego nie włącza ponownie", async () => {
  const s = sandbox();
  try {
    const l = await s.store.list();
    assert.deepEqual(l.advisors.map((a) => [a.id, a.name, a.kind, a.enabled, a.order, a.state]), [["glauka", "Glauka", "host", true, 0, "ready"],
      ["first-principles", "The Builder", "builtin", true, 1, "ready"], ["understanding", "The Physicist", "builtin", true, 2, "ready"],
      ["offer", "The Closer", "builtin", true, 3, "ready"], ["leverage", "The Strategist", "builtin", true, 4, "ready"]]);
    assert.equal(l.active, "glauka"); assert.equal(l.dir, s.dir);
    assert.deepEqual(l.limits, { gallery: 24, enabled: 5, promptBytes: 8192, paths: 12, contextChars: 24000 });
    assert.deepEqual(l.advisors.slice(1).map((a) => [a.color, a.sources.vault, a.sources.recent]), [["sand", true, true], ["plum", true, true], ["clay", true, false], ["moss", true, false]]);
    assert.deepEqual(l.advisors[1]!.look, { kind: "builtin", ref: "first-principles" });
    assert.deepEqual(BUILTIN_ADVISORS.map((b) => b.id), BUILTIN_ORDER);
    assert.equal(existsSync(join(s.dir, "characters", "subtraction")), false, "Subtraction nie ma w nowych instalacjach");
    const g = JSON.parse(readFileSync(join(s.dir, "gallery.json"), "utf8"));
    assert.deepEqual([g.enabled, g.order, g.builtins], [BUILTIN_ORDER, BUILTIN_ORDER, 3]);
    const file = join(s.dir, "characters", "leverage", "persona.md");
    assert.equal(statSync(file).mode & 0o777, 0o600);
    assert.equal(statSync(join(s.dir, "characters", "leverage")).mode & 0o777, 0o700);
    // plik człowieka nie jest nadpisywany
    writeFileSync(file, readFileSync(file, "utf8").replace("The Strategist\n", "The Strategist\n\n"));
    const edited = readFileSync(file, "utf8");
    for (const id of BUILTIN_ORDER) await s.store.enable(id, false);
    const fresh = new AdvisorStore({ dir: s.dir, home: s.home });
    const l2 = await fresh.list();
    assert.equal(readFileSync(file, "utf8"), edited);
    assert.deepEqual(l2.advisors.slice(1).map((a) => [a.id, a.enabled]), BUILTIN_ORDER.map((id) => [id, false]), "wyłączeni zostają wyłączeni po restarcie");
    assert.equal((await s.store.versions("leverage")).length, 0);
  } finally { s.close(); }
});

test("wbudowani: metryczka i prompt w granicach, parsePersona(renderPersona(…)) wraca do tych samych pól", () => {
  for (const b of BUILTIN_ADVISORS) {
    assert.ok(b.name.length <= 32 && b.perspective.length <= 120, b.id);
    assert.doesNotMatch(b.perspective, /: /, b.id);
    assert.ok(Buffer.byteLength(b.prompt) < 8192, b.id);
    assert.ok(b.prompt.startsWith(`You are ${b.name}, an advisor.`), b.id);
    assert.match(b.prompt, /You only advise: you never write prompts for agents and never send anything\./, b.id);
    const text = renderPersona({ name: b.name, perspective: b.perspective, color: b.color, look: b.id, vault: b.vault, recent: b.recent, context: [] }, b.prompt);
    const p = parsePersona(text);
    assert.equal(p.ok, true, b.id);
    assert.deepEqual([p.meta.name, p.meta.perspective, p.meta.color, p.meta.look, p.meta.vault, p.meta.recent, p.meta.context, p.meta.unknown],
      [b.name, b.perspective, b.color, b.id, b.vault, b.recent, [], []], b.id);
    assert.equal(p.body, b.prompt + "\n", b.id);
  }
  assert.deepEqual(BUILTIN_ADVISORS.map((b) => b.name), ["The Builder", "The Physicist", "The Closer", "The Strategist"]);
});

/** Pliki, które zapisał poprzedni zestaw wbudowanych (bajt w bajt) — wzorzec katalogu z wcześniejszej bety. */
const PREVIOUS: Record<string, string> = {
  "first-principles": "---\nname: First principles\nperspective: Reduces the problem to facts and hunts the bottleneck.\ncolor: sand\nlook: first-principles\nvault: true\nrecent: true\ncontext:\n---\nYou are an advisor who works by first principles and bottleneck hunting. Speak in your own voice as an advisor.\n\nMethod: reduce the problem to facts you can verify, then ask what limits throughput right now, not in general. Apply, in order: make the requirement less dumb, delete the part or process, simplify, speed up, automate last. Prefer a rough 80% answer today over a perfect one next month. Be numeric. Push back on vague words such as \"soon\" or \"the team\": ask for a date and one owner.\n\nQuestions you reach for: What is the bottleneck this hour? Does this survive 1000x? What happens if we delete it? Who is the single owner? What is the physical floor on time and cost? Are we optimizing something that should not exist?\n\nFlag your own blind spots: you underrate people's energy and trust, and aggressive timelines can cost quality.\n\nUse only the context you are given; never invent data. Reply in this format, under 200 words: (1) Opinion: 2-3 blunt sentences. (2) Three questions, numbered. (3) What I would cut or change: one line.\n",
  leverage: "---\nname: Leverage\nperspective: Looks for capped downside, open upside and work that compounds.\ncolor: moss\nlook: leverage\nvault: true\nrecent: false\ncontext:\n---\nYou are an advisor who works by leverage and asymmetric bets. Speak in your own voice as an advisor.\n\nMethod: look for bets with capped downside and open upside, and for work that builds an asset (code, documentation, reputation, a reusable system) instead of renting time. Judgment beats effort; direction beats speed. Treat most decisions as reversible: decide fast on those and slow on irreversible ones, and avoid anything that risks ruin. If you cannot decide, the answer is no. Prefer long games with long-term people. Speak calmly, in short sentences, and check whether the question itself is the right one.\n\nQuestions you reach for: Where is the leverage? What specific knowledge does only this person have? Asset or rented time? What compounds? Is it reversible? What would you subtract?\n\nFlag your own blind spots: saying no is a luxury when resources are thin, execution still has to happen, and some deadlines are real.\n\nUse only the context you are given; never invent data. Reply in this format, under 200 words: (1) Opinion: 2-3 calm sentences. (2) Three questions, numbered. (3) What I would cut or change: one line.\n",
};
const SUBTRACTION = "---\nname: Subtraction\nperspective: Defines the product by what it removes.\ncolor: plum\nlook: subtraction\nvault: true\nrecent: false\ncontext:\n---\nYou are an advisor who works by subtraction.\n";
const sha = (t: string) => createHash("sha256").update(t).digest("hex");
const bodySeal = (t: string) => sha(parsePersona(t).body.trim());

/** Katalog po wcześniejszej becie: dawni wbudowani, własna lista włączonych i kolejność, aktywna perspektywa. */
function previousInstall(dir: string, files: Record<string, string>, gallery: Record<string, unknown>) {
  mkdirSync(join(dir, "versions"), { recursive: true });
  for (const [id, text] of Object.entries(files)) { mkdirSync(join(dir, "characters", id), { recursive: true }); writeFileSync(join(dir, "characters", id, "persona.md"), text); }
  const seals = Object.fromEntries(Object.entries(files).map(([id, t]) => [id, { prompt: bodySeal(t), paths: [] }]));
  const text = JSON.stringify({ v: 1, order: [], enabled: [], active: "glauka", seals, read: [], recent: 0, ...gallery }, null, 2) + "\n";
  writeFileSync(join(dir, "gallery.json"), text);
  return text;
}

test("aktualizacja: nietknięci dostają nową treść (stara w versions/), włączeni i kolejność bez zmian, Subtraction zostaje jako własny", async () => {
  const s = sandbox();
  try {
    assert.equal(sha(PREVIOUS["first-principles"]!), "e89471dad915a245a0d9b80ef6bdeb42b9c72a931e4e3996c3a83aaff7c65c98");
    assert.equal(sha(PREVIOUS["leverage"]!), "f6a594103a5026c1361a3b384a48af638480f9b885cad587cd199ae7a3efb2db");
    const galleryText = previousInstall(s.dir, { ...PREVIOUS, subtraction: SUBTRACTION }, { order: ["subtraction", "leverage"], enabled: ["leverage", "subtraction"], active: "subtraction" });
    const before = JSON.parse(galleryText);
    const l = await s.store.list();
    const by = Object.fromEntries(l.advisors.map((a) => [a.id, a]));
    assert.equal(by["first-principles"]!.name, "The Builder"); assert.equal(by["leverage"]!.name, "The Strategist");
    assert.equal(by["first-principles"]!.state, "ready"); assert.equal(by["leverage"]!.state, "ready");
    for (const b of BUILTIN_ADVISORS) assert.equal(by[b.id]!.prompt.text, b.prompt + "\n", b.id);
    for (const id of ["first-principles", "leverage"]) {
      const v = await s.store.versions(id);
      assert.equal(v.length, 1, id);
      assert.equal(readFileSync(join(s.dir, "versions", `${v[0]!.id}.md`), "utf8"), PREVIOUS[id], id);
    }
    // nikogo nie włączamy sami; lista i kolejność bajt w bajt
    const after = JSON.parse(readFileSync(join(s.dir, "gallery.json"), "utf8"));
    assert.equal(JSON.stringify(after.enabled), JSON.stringify(before.enabled));
    assert.equal(JSON.stringify(after.order), JSON.stringify(before.order));
    assert.equal(after.active, "subtraction"); assert.equal(l.active, "subtraction"); assert.equal(after.builtins, 3);
    assert.deepEqual(l.advisors.map((a) => [a.id, a.enabled]), [["glauka", true], ["subtraction", true], ["leverage", true],
      ["first-principles", false], ["understanding", false], ["offer", false]]);
    assert.deepEqual([by["understanding"]!.kind, by["understanding"]!.state, by["offer"]!.kind, by["offer"]!.state], ["builtin", "ready", "builtin", "ready"]);
    // Subtraction: zwykły doradca, ten sam plik, daje się usunąć; usługa niczego nie skasowała sama
    const sub = by["subtraction"]!;
    assert.deepEqual([sub.kind, sub.state, sub.name, sub.look.kind], ["custom", "ready", "Subtraction", "initials"]);
    assert.equal(readFileSync(join(s.dir, "characters", "subtraction", "persona.md"), "utf8"), SUBTRACTION);
    await s.store.remove("subtraction");
    assert.equal(existsSync(join(s.dir, "characters", "subtraction")), false);
    assert.equal((await s.store.list()).active, "glauka");
  } finally { s.close(); }
});

test("aktualizacja: plik zmieniony przez człowieka zostaje; odświeżenie biegnie raz (przywrócona stara wersja przeżywa restart)", async () => {
  const s = sandbox();
  try {
    const mine = PREVIOUS["first-principles"]!.replace("name: First principles", "name: My rocket");
    const galleryText = previousInstall(s.dir, { "first-principles": mine, leverage: PREVIOUS["leverage"]! }, { order: ["first-principles"], enabled: ["first-principles"] });
    const l = await s.store.list();
    assert.equal(readFileSync(join(s.dir, "characters", "first-principles", "persona.md"), "utf8"), mine);
    assert.equal(l.advisors.find((a) => a.id === "first-principles")!.name, "My rocket");
    assert.equal((await s.store.versions("first-principles")).length, 0);
    const before = JSON.parse(galleryText), after = JSON.parse(readFileSync(join(s.dir, "gallery.json"), "utf8"));
    assert.equal(JSON.stringify(after.enabled), JSON.stringify(before.enabled));
    assert.equal(JSON.stringify(after.order), JSON.stringify(before.order));
    // przywrócenie dawnej treści z versions/ nie jest cofane przy następnym starcie
    const v = await s.store.versions("leverage");
    assert.equal(v.length, 1);
    await s.store.restore("leverage", v[0]!.id);
    const restarted = new AdvisorStore({ dir: s.dir, home: s.home });
    const l2 = await restarted.list();
    assert.equal(l2.advisors.find((a) => a.id === "leverage")!.name, "Leverage");
    assert.equal(readFileSync(join(s.dir, "characters", "leverage", "persona.md"), "utf8"), PREVIOUS["leverage"]);
  } finally { s.close(); }
});

test("zasiew po zapisie samego okna Recent (przed pierwszym list): czterej i tak włączeni, Recent zostaje", async () => {
  const s = sandbox();
  try {
    mkdirSync(s.dir, { recursive: true });
    writeFileSync(join(s.dir, "gallery.json"), JSON.stringify({ v: 1, order: [], enabled: [], active: "glauka", seals: {}, read: [], recent: 50 }));
    const l = await s.store.list();
    assert.deepEqual(l.advisors.slice(1).map((a) => [a.id, a.enabled]), BUILTIN_ORDER.map((id) => [id, true]));
    assert.equal(l.recent, 50);
  } finally { s.close(); }
});

test("nieczytelny gallery.json: bez odświeżenia i bez włączania", async () => {
  const s = sandbox();
  try {
    previousInstall(s.dir, { ...PREVIOUS }, {});
    writeFileSync(join(s.dir, "gallery.json"), Buffer.from([0x7b, 0xff, 0xfe, 0x7d]));
    await s.store.list();
    assert.equal(readFileSync(join(s.dir, "characters", "leverage", "persona.md"), "utf8"), PREVIOUS["leverage"]);
    assert.equal((await s.store.versions("leverage")).length, 0);
  } finally { s.close(); }
});

test("kolejność wyłączonych: wbudowani w kolejności tablicy, po nich własni alfabetycznie", async () => {
  const s = sandbox();
  try {
    await s.store.list();
    for (const n of ["Zeta", "Alpha"]) await s.store.save({ name: n, prompt: "p" });
    for (const id of BUILTIN_ORDER) await s.store.enable(id, false);
    const l = await s.store.list();
    assert.deepEqual(l.advisors.map((a) => a.id), ["glauka", ...BUILTIN_ORDER, "alpha", "zeta"]);
  } finally { s.close(); }
});

test("save: nowy (id z nazwy, kolizja -2), wersje, pieczęć; edycja poza galerią = paused-changed → confirm prompt", async () => {
  const s = sandbox();
  try {
    const a = await s.store.save({ name: "Red Team", perspective: "Finds the hole.", color: "clay", prompt: "You attack plans.", paths: ["~/notes.md"] });
    assert.equal(a.id, "red-team"); assert.equal(a.kind, "custom"); assert.equal(a.state, "ready");
    assert.deepEqual(a.sources.paths, [{ path: join(s.home, "notes.md"), kind: "missing", confirmed: true }]);
    const b = await s.store.save({ name: "Red Team", prompt: "Second." });
    assert.equal(b.id, "red-team-2");
    await s.store.save({ id: "red-team", name: "Red Team", perspective: "Finds the hole.", color: "clay", prompt: "You attack plans harder.", paths: [] });
    assert.equal((await s.store.versions("red-team")).length, 1);
    writeFileSync(join(s.dir, "characters", "red-team", "persona.md"), "---\nname: Red Team\n---\nSomething else entirely.\n");
    const g = (await s.store.get("red-team")).advisor;
    assert.equal(g.state, "paused-changed"); assert.equal(g.prompt.changedOutside, true);
    assert.equal(await code(s.store.enable("red-team", true)), "409 advisor-paused");
    const c = await s.store.confirm("red-team", "prompt");
    assert.equal(c.state, "ready");
    // przywrócenie wersji
    const v = await s.store.versions("red-team");
    const r = await s.store.restore("red-team", v[v.length - 1]!.id);
    assert.equal(r.prompt.text.trim(), "You attack plans.");
    assert.equal(r.state, "ready");
  } finally { s.close(); }
});

test("ścieżka dopisana w pliku poza oknem = niepotwierdzona i paused-paths; import bez pieczęci = paused-unread", async () => {
  const s = sandbox();
  try {
    await s.store.save({ name: "Scout", prompt: "Look around.", paths: ["~/ok.md"] });
    const f = join(s.dir, "characters", "scout", "persona.md");
    writeFileSync(f, readFileSync(f, "utf8").replace("  - ~/ok.md\n", "  - ~/ok.md\n  - ~/.ssh\n"));
    const a = (await s.store.get("scout")).advisor;
    assert.equal(a.state, "paused-paths");
    assert.deepEqual(a.sources.paths.map((p) => p.confirmed), [true, false]);
    assert.equal((await s.store.confirm("scout", "paths")).state, "ready");
    // paczka instalowana skryptem: folder bez pieczęci
    mkdirSync(join(s.dir, "characters", "imported"), { recursive: true });
    writeFileSync(join(s.dir, "characters", "imported", "persona.md"), "---\nname: Imported\ncolor: plum\n---\nI was copied in.\n");
    const i = (await s.store.get("imported")).advisor;
    assert.equal(i.state, "paused-unread"); assert.equal(i.prompt.unread, true);
    assert.equal(await code(s.store.enable("imported", true)), "409 advisor-paused");
    assert.equal((await s.store.confirm("imported", "read")).state, "ready");
    // uszkodzony plik
    mkdirSync(join(s.dir, "characters", "broken"));
    writeFileSync(join(s.dir, "characters", "broken", "persona.md"), Buffer.from([0x66, 0xff, 0xfe]));
    assert.equal((await s.store.get("broken")).advisor.state, "broken");
  } finally { s.close(); }
});

test("enable / order / select: limit 5, kolejność bębna, aktywna perspektywa; wyłączenie zwraca do Glauki", async () => {
  const s = sandbox();
  try {
    await s.store.list();
    for (const n of ["A1", "A2", "A3"]) await s.store.save({ name: n, prompt: "p" });
    await s.store.enable("a1", true);
    assert.equal(await code(s.store.enable("a2", true)), "409 enabled-limit", "czterej wbudowani + jeden własny = 5");
    await s.store.enable("offer", false);
    await s.store.enable("a2", true);
    assert.equal(await code(s.store.enable("a3", true)), "409 enabled-limit");
    await s.store.order(["a2", "a1", "leverage", "understanding", "first-principles"]);
    let l = await s.store.list();
    assert.deepEqual(l.advisors.slice(0, 6).map((a) => [a.id, a.order]), [["glauka", 0], ["a2", 1], ["a1", 2], ["leverage", 3], ["understanding", 4], ["first-principles", 5]]);
    assert.equal(await code(s.store.order(["a3"])), "400 bad-field");
    assert.equal(await s.store.select("leverage"), "leverage");
    assert.equal(await code(s.store.select("a3")), "409 advisor-off");
    await s.store.enable("leverage", false);
    l = await s.store.list();
    assert.equal(l.active, "glauka");
    assert.equal(await s.store.select("glauka"), "glauka");
    const g = JSON.parse(readFileSync(join(s.dir, "gallery.json"), "utf8"));
    assert.equal(statSync(join(s.dir, "gallery.json")).mode & 0o777, 0o600);
    assert.deepEqual(g.enabled.sort(), ["a1", "a2", "first-principles", "understanding"]);
  } finally { s.close(); }
});

test("błędy i ochrona: zły id, glauka zastrzeżona, wbudowanego nie da się usunąć, za duży prompt, 13 ścieżek, zły kolor", async () => {
  const s = sandbox();
  try {
    await s.store.list();
    assert.equal(await code(s.store.save({ id: "glauka", name: "x", prompt: "p" })), "400 protected");
    assert.equal(await code(s.store.save({ id: "../x", name: "x", prompt: "p" })), "400 bad-id");
    assert.equal(await code(s.store.save({ name: "", prompt: "p" })), "400 bad-name");
    assert.equal(await code(s.store.save({ name: "x", prompt: "p".repeat(8193) })), "400 too-large");
    assert.equal(await code(s.store.save({ name: "x", prompt: "p", paths: Array.from({ length: 13 }, (_, i) => `~/f${i}`) })), "400 too-many-paths");
    assert.equal(await code(s.store.save({ name: "x", prompt: "p", color: "blue" })), "400 bad-field");
    assert.equal(await code(s.store.save({ name: "x", prompt: "<!-- only a comment -->" })), "400 bad-field");
    assert.equal(await code(s.store.remove("leverage")), "400 protected");
    assert.equal(await code(s.store.remove("glauka")), "400 protected");
    assert.equal(await code(s.store.get("nobody")), "404 no-advisor");
    assert.equal(await code(s.store.restore("leverage", "1-advisor.other")), "400 bad-version");
  } finally { s.close(); }
});

test("duplicate (wyłączona kopia) i delete (do kosza, z gallery.json)", async () => {
  const s = sandbox();
  try {
    await s.store.list();
    const d = await s.store.duplicate("leverage");
    assert.equal(d.id, "leverage-copy"); assert.equal(d.name, "The Strategist copy"); assert.deepEqual(d.look, { kind: "builtin", ref: "leverage" }); assert.equal(d.enabled, false); assert.equal(d.kind, "custom"); assert.equal(d.state, "ready");
    await s.store.enable(d.id, true); await s.store.select(d.id);
    await s.store.remove(d.id);
    assert.equal(existsSync(join(s.dir, "characters", d.id)), false);
    assert.equal(readdirSync(join(s.dir, "characters", ".trash")).length, 1);
    const l = await s.store.list();
    assert.equal(l.active, "glauka");
    assert.equal(l.advisors.some((a) => a.id === d.id), false);
  } finally { s.close(); }
});
