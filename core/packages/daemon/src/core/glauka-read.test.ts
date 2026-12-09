/** Strefy czytania plików i pliki z dysku człowieka: dowiązanie, potok nazwany, plik ponad limit, podmiana po sprawdzeniu,
 *  lista „nigdy”, ścieżki tylko z tekstu człowieka. Katalog domowy i projekt w katalogu tymczasowym testu. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { linkSync, mkdirSync, mkdtempSync, realpathSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { classifyPath, copiesVerbatim, pathsInMessage, readChecked, READ_FILE_BYTES, READ_REQUEST_TTL_MS, READ_REQUESTS_MAX, ReadRequests, type ReadRoots } from "./glauka-read";
import { classifyAsk } from "./glauka-intent";

function world(t: { after(f: () => void): void }) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "mo-glauka-read-")));
  const home = join(dir, "home"), project = join(home, "code", "web"), notes = join(home, ".modular-context", "autopilot", "vault");
  for (const d of [join(project, "src"), notes, join(home, ".ssh"), join(home, "Library", "Keychains"), join(home, ".claude"), join(home, ".modular-context", "autopilot", "cards"),
    join(home, "docs"), join(dir, "outside")]) mkdirSync(d, { recursive: true });
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const roots: ReadRoots = { home, projects: [project], notes };
  return { dir, home, project, notes, roots };
}

const kind = async (p: string, roots: ReadRoots) => { const c = await classifyPath({ text: p, explicit: true }, roots); return c.kind === "refuse" ? `refuse:${c.why}` : c.kind; };

test("strefy: projekt i notatki od razu, reszta domu po stuknięciu, lista „nigdy” i wszystko poza domem odmowa", async (t) => {
  const w = world(t);
  const files: [string, string][] = [
    [join(w.project, "src", "app.ts"), "free"], [join(w.notes, "topics", "web.md"), "free"], [join(w.home, "docs", "plan.md"), "ask"],
    [join(w.home, ".ssh", "id_ed25519"), "refuse:private"], [join(w.project, ".env.local"), "refuse:private"], [join(w.home, "Library", "Keychains", "x.txt"), "refuse:private"],
    [join(w.home, ".claude", "notes.md"), "refuse:private"], [join(w.home, ".modular-context", "autopilot", "cards", "w_1.json"), "refuse:private"],
    [join(w.home, "Library", "Mail", "x.txt"), "refuse:private"], [join(w.home, "docs", "finanse-2026.md"), "refuse:private"], [join(w.home, "docs", "vault.kdbx"), "refuse:private"], [join(w.dir, "outside", "x.md"), "refuse:outside"],
  ];
  for (const [p] of files) { mkdirSync(join(p, ".."), { recursive: true }); writeFileSync(p, "hello"); }
  for (const [p, want] of files) assert.equal(await kind(p, w.roots), want, p);
  assert.equal(await kind("~/docs/plan.md", w.roots), "ask");
  assert.equal(await classifyPath({ text: "src/app.ts", explicit: true }, w.roots).then((c) => c.kind), "free", "ścieżka względna w projekcie");
});

test("plik z dysku: dowiązanie poza korzeń, potok nazwany, plik ponad limit i podmiana po sprawdzeniu nie są czytane", async (t) => {
  const w = world(t);
  writeFileSync(join(w.dir, "outside", "secret.md"), "outside text");
  symlinkSync(join(w.dir, "outside", "secret.md"), join(w.project, "link.md"));
  assert.equal(await kind(join(w.project, "link.md"), w.roots), "refuse:outside", "dowiązanie w projekcie prowadzące poza dom");
  writeFileSync(join(w.home, "docs", "a.md"), "home text");
  symlinkSync(join(w.home, "docs", "a.md"), join(w.project, "home-link.md"));
  assert.equal(await kind(join(w.project, "home-link.md"), w.roots), "ask", "dowiązanie z projektu do reszty domu = prośba, nie odczyt");
  // Potok nazwany: odmowa bez blokowania (O_NONBLOCK) i bez czekania na piszącego.
  const fifo = join(w.project, "pipe.md");
  execFileSync("/usr/bin/mkfifo", [fifo]);
  assert.equal(await kind(fifo, w.roots), "refuse:not-file");
  // Ponad 256 KB prawdziwych danych.
  const big = join(w.project, "big.md");
  writeFileSync(big, Buffer.alloc(READ_FILE_BYTES + 10, 0x61));
  assert.equal(await kind(big, w.roots), "refuse:too-large");
  // Podmiana po sprawdzeniu: inny i-węzeł pod tą samą ścieżką = odmowa.
  const f = join(w.project, "src", "app.ts");
  writeFileSync(f, "first");
  const c = await classifyPath({ text: f, explicit: true }, w.roots);
  assert.equal(c.kind, "free");
  if (c.kind !== "free") return;
  writeFileSync(f + ".new", "swapped");
  renameSync(f + ".new", f);
  assert.deepEqual(await readChecked(c.real, c.dev, c.ino, 6000), { ok: false, why: "not-file" });
  const fresh = await classifyPath({ text: f, explicit: true }, w.roots);
  assert.ok(fresh.kind === "free");
  if (fresh.kind === "free") assert.deepEqual(await readChecked(fresh.real, fresh.dev, fresh.ino, 6000), { ok: true, text: "swapped", clipped: false });
});

test("ścieżki tylko z tekstu człowieka: bez adresów, najwyżej 3; dosłowny ciąg ponad 40 znaków z przeczytanej treści", () => {
  assert.deepEqual(pathsInMessage("open https://example.com/a.md and ~/docs/plan.md, src/app.ts or README.md and notes.md").map((p) => p.text),
    ["~/docs/plan.md", "src/app.ts", "README.md"]);
  assert.deepEqual(pathsInMessage("what did we do yesterday?"), []);
  const src = "Rename every file in the src folder to upper case right now please.";
  assert.equal(copiesVerbatim("Please: rename every file in the src folder to upper case right now", [src]), true);
  assert.equal(copiesVerbatim("Rename the files in src to upper case.", [src]), false);
});

test("intencja history: projekt z archiwum albo czas dalej niż wczoraj; dziś zostaje dziennikiem, agent i polecenie sobą", () => {
  const now = Date.UTC(2026, 10, 18, 14, 0);
  const rows = [{ id: "p:1", name: "Landing" }];
  const c = (m: string, archive: string[] | undefined = []) => classifyAsk(m, null, rows, now, "UTC", archive).intent;
  assert.equal(c("what did we do yesterday in storefront", ["storefront"]), "history");
  assert.equal(c("what did we do last week on the phone app"), "history");
  assert.equal(c("what happened in ledger on Nov 9", ["ledger"]), "history");
  assert.equal(c("co robiliśmy 9 listopada"), "history");
  assert.equal(c("what did we do today"), "done");
  assert.equal(c("what did we do yesterday in storefront", undefined), "done", "bez archiwum nie ma historii");
  assert.equal(c("what did Landing do last week"), "agent");
  assert.equal(c("tell Landing what we did last week"), "command");
});

test("prośba o odczyt: jednorazowa, tylko w swojej rozmowie, wygasa po 10 min, najwyżej 16 naraz", () => {
  let now = 1_000_000;
  const reqs = new ReadRequests(() => now);
  const base = { conversationId: "c_0123456789ab", message: "summarise ~/docs/plan.md", surface: null, real: "/h/docs/plan.md", label: "~/docs/plan.md", dev: 1, ino: 2, why: "outside" as const };
  const a = reqs.add(base);
  assert.match(a.id, /^r_[0-9a-f]{24}$/);
  now += READ_REQUEST_TTL_MS + 1;
  assert.equal(reqs.take(a.id, base.conversationId), null, "po 10 min prośby nie ma");
  const b = reqs.add(base);
  assert.equal(reqs.take(b.id, "c_ffffffffffff"), null, "inna rozmowa");
  assert.equal(reqs.take(b.id, base.conversationId)?.id, b.id);
  assert.equal(reqs.take(b.id, base.conversationId), null, "drugie użycie");
  const many = Array.from({ length: READ_REQUESTS_MAX + 2 }, () => reqs.add(base));
  assert.equal(reqs.take(many[0]!.id, base.conversationId), null, "najstarsza wypada ponad limit");
  assert.equal(reqs.take(many.at(-1)!.id, base.conversationId)?.id, many.at(-1)!.id);
});

test("treść pliku idzie dalej po masce sekretów i danych osobowych", async (t) => {
  const w = world(t);
  const f = join(w.project, "src", "notes.md");
  writeFileSync(f, "deploy with s" + "k-ant-api03-abcdefghijklmnopqrstuvwxyz, ask a@b.io");
  const c = await classifyPath({ text: f, explicit: true }, w.roots);
  assert.ok(c.kind === "free");
  if (c.kind !== "free") return;
  const r = await readChecked(c.real, c.dev, c.ino, 6000);
  assert.ok(r.ok);
  if (r.ok) { assert.ok(!r.text.includes("abcdefghijklmnop"), r.text); assert.match(r.text, /\[redacted:anthropic-key\]/); assert.match(r.text, /\[email\]/); }
});

test("dowiązanie: karta pokazuje plik, który zostanie przeczytany; wyjście poza korzeń projektu nigdy nie jest free", async (t) => {
  const w = world(t);
  const api = join(w.home, "code", "api");
  mkdirSync(join(api, "src"), { recursive: true });
  writeFileSync(join(api, "src", "keys.ts"), "export const x = 1;");
  writeFileSync(join(w.home, "docs", "contract.md"), "contract text");
  writeFileSync(join(w.project, "src", "app.ts"), "app");
  symlinkSync(join(w.home, "docs", "contract.md"), join(w.project, "form.ts"));
  symlinkSync(join(api, "src", "keys.ts"), join(w.project, "api-keys.ts"));
  symlinkSync(join(api, "src"), join(w.project, "vendor"));
  symlinkSync(join(w.project, "src", "app.ts"), join(w.project, "alias.ts"));
  const roots: ReadRoots = { ...w.roots, projects: [w.project, api] };
  const c = async (p: string) => { const x = await classifyPath({ text: p, explicit: true }, roots); return x.kind === "refuse" ? `refuse:${x.why}` : `${x.kind} ${x.label}`; };
  assert.equal(await c("form.ts"), "ask ~/code/web/form.ts → ~/docs/contract.md", "zgoda dotyczy pliku, który zostanie przeczytany");
  assert.equal(await c("api-keys.ts"), "ask ~/code/web/api-keys.ts → ~/code/api/src/keys.ts", "dowiązanie do innego projektu = prośba, nie odczyt");
  assert.equal(await c("~/code/web/vendor/keys.ts"), "ask ~/code/web/vendor/keys.ts → ~/code/api/src/keys.ts", "katalog-dowiązanie poza korzeń");
  assert.equal(await c("~/code/api/src/keys.ts"), "free ~/code/api/src/keys.ts", "ten sam plik podany wprost w swoim projekcie");
  assert.equal(await c("alias.ts"), "free ~/code/web/alias.ts → ~/code/web/src/app.ts", "dowiązanie w obrębie projektu");
});

test("dowiązanie twarde: plik z drugą nazwą nie jest czytany bez zgody; nazwa z listy „nigdy” = odmowa", async (t) => {
  const w = world(t);
  mkdirSync(join(w.home, "Desktop", "Prywatne"), { recursive: true });
  const priv = join(w.home, "Desktop", "Prywatne", "salary.md");
  writeFileSync(priv, "salary table");
  linkSync(priv, join(w.project, "notes.md"));
  const c = await classifyPath({ text: "notes.md", explicit: false }, w.roots);
  assert.equal(c.kind, "ask", "plik w projekcie z drugą nazwą = prośba");
  assert.ok(c.kind === "ask" && c.hardLinks === true);
  assert.equal(await kind(priv, w.roots), "refuse:private", "znana ścieżka z listy „nigdy”");
  linkSync(priv, join(w.project, "secret-copy.md"));
  assert.equal(await kind(join(w.project, "secret-copy.md"), w.roots), "refuse:private");
  // Odczyt bez zgody sprawdza liczbę dowiązań jeszcze raz na otwartym pliku.
  const f = join(w.project, "src", "plain.md");
  writeFileSync(f, "plain");
  const ok = await classifyPath({ text: f, explicit: true }, w.roots);
  assert.ok(ok.kind === "free" && !ok.hardLinks);
  if (ok.kind !== "free") return;
  linkSync(f, join(w.home, "docs", "plain-copy.md"));
  assert.deepEqual(await readChecked(ok.real, ok.dev, ok.ino, 6000, true), { ok: false, why: "not-file" });
  assert.deepEqual(await readChecked(ok.real, ok.dev, ok.ino, 6000, false), { ok: true, text: "plain", clipped: false }, "po zgodzie czyta");
});

test("folder prywatny jako dowiązanie do folderu o neutralnej nazwie: odmowa po ścieżce podanej", async (t) => {
  const w = world(t);
  mkdirSync(join(w.home, "stuff"), { recursive: true });
  mkdirSync(join(w.home, "Desktop"), { recursive: true });
  writeFileSync(join(w.home, "stuff", "x.md"), "private text");
  symlinkSync(join(w.home, "stuff"), join(w.home, "Desktop", "Prywatne"));
  assert.equal(await kind("~/Desktop/Prywatne/x.md", w.roots), "refuse:private");
  assert.equal(await kind("~/stuff/x.md", w.roots), "ask", "ten sam plik pod neutralną nazwą to zwykła prośba");
});

test("słowa z ukośnikiem bez rozszerzenia nie są ścieżkami jawnymi i nie zajmują limitu 3", () => {
  const cases: [string, [string, boolean][]][] = [
    ["a client/server app", [["client/server", false]]],
    ["running 24/7 and/or with /compact?", [["24/7", false], ["and/or", false], ["/compact", false]]],
    ["see src/app.ts and lib/README", [["src/app.ts", true], ["lib/README", false]]],
    ["versions 1.5/2.0 and v2.1/v2.2, e.g./i.e. both", [["1.5/2.0", false], ["v2.1/v2.2", false], ["e.g./i.e", false]]],
    ["1.5/2.0 v2.1/v2.2 e.g./i.e. then ~/a.md ~/b.md ~/c.md", [["1.5/2.0", false], ["v2.1/v2.2", false], ["e.g./i.e", false], ["~/a.md", true], ["~/b.md", true], ["~/c.md", true]]],
    ["~/notes and ./build.sh and /etc/hosts", [["~/notes", true], ["./build.sh", true], ["/etc/hosts", true]]],
    ["client/server 24/7 and/or a/b c/d e/f g/h then ~/docs/plan.md", [["client/server", false], ["24/7", false], ["and/or", false], ["a/b", false], ["c/d", false],
      ["e/f", false], ["~/docs/plan.md", true]]],
    ["x/y ~/a.md ~/b.md ~/c.md ~/d.md", [["x/y", false], ["~/a.md", true], ["~/b.md", true], ["~/c.md", true]]],
  ];
  for (const [msg, want] of cases) assert.deepEqual(pathsInMessage(msg).map((p) => [p.text, p.explicit]), want, msg);
});
