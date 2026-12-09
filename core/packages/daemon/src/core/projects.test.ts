/** WP1-D2 (spec D1 v2 §5.9, D1-18, D1-37, §9.1; K0-24, K0-24a, K0-28): rejestr projektów — walidacja
 *  po `realpath` (`$HOME`, `~/Library`, `~/.claude`, `~/.modular-context`, `~/.Trash`, `~/.ssh` odrzucone),
 *  stabilne `id`, etykiety, `idOf` po najdłuższym prefiksie, plik `projects.json`, zaufanie z atrapy
 *  `.claude.json` (H-D1-27: przodkowie do korzenia git) i podpowiedzi. Wszystko w katalogu tymczasowym
 *  jako `$HOME` — prawdziwe `~/.claude.json` nie jest czytane. */
import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PROJECT_ID_RE } from "@mc/shared/src/dock/text-rules";
import {
  CLAUDE_JSON_MAX_BYTES, PROJECT_PATH_MAX, PROJECT_SENSITIVE_DIRS, PROJECT_SUGGESTIONS_MAX, PROJECT_TRUST_CACHE_MS, PROJECTS_VERSION,
  ProjectRegistry, claudeJsonPath, isWithin, projectIdFor, projectLabels, readClaudeTrust, validateProjectDir,
  type ProjectPathReason,
} from "./projects";

interface Fixture { root: string; home: string; real: string; outside: string }

/** `<root>/home` z katalogami K0-24 (+ `~/.ssh`), projektami i plikiem; `<root>/outside` poza domem. */
async function fixture(t: { after: (fn: () => Promise<void>) => void }): Promise<Fixture> {
  const root = await mkdtemp(join(tmpdir(), "mc-projects-"));
  t.after(async () => { await rm(root, { recursive: true, force: true }); });
  const home = join(root, "home");
  for (const d of ["Desktop/proj/src", "Desktop/repo/pkg/sub", "Library/Application Support/x", ".claude/projects", ".modular-context/dock",
    ".Trash/stare", ".ssh", "moduleONE/pierwsze-zadanie", "work/a/b/c/d"]) {
    await mkdir(join(home, d), { recursive: true });
  }
  await writeFile(join(home, "plik.txt"), "x");
  const outside = join(root, "outside");
  await mkdir(outside, { recursive: true });
  return { root, home, real: await realpath(home), outside: await realpath(outside) };
}

async function reasonOf(cwd: unknown, home: string, exclude?: string[]): Promise<ProjectPathReason | "ok"> {
  const r = await validateProjectDir(cwd, { home, exclude });
  return r.ok ? "ok" : r.reason;
}

test("projectIdFor: p_ + 8 hex sha1(realpath), stabilne i zgodne z PROJECT_ID_RE", () => {
  const p = "/Users/u/Desktop/notes/my-vault";
  const id = projectIdFor(p);
  assert.equal(id, "p_" + createHash("sha1").update(p).digest("hex").slice(0, 8));
  assert.equal(projectIdFor(p), id);
  assert.match(id, PROJECT_ID_RE);
  assert.notEqual(projectIdFor(p + "/x"), id);
  assert.equal(isWithin("/a/b/c", "/a/b"), true);
  assert.equal(isWithin("/a/b", "/a/b"), true);
  assert.equal(isWithin("/a/bc", "/a/b"), false, "granica segmentu");
});

test("validateProjectDir (K0-24): $HOME, ~/Library, ~/.claude, ~/.modular-context, ~/.Trash i ~/.ssh (K0-24a) odrzucone po realpath", async (t) => {
  const f = await fixture(t);
  const h = f.home;
  await symlink(h, join(h, "Desktop", "dom"));
  await symlink(f.outside, join(h, "Desktop", "ucieczka"));
  await symlink(join(h, ".claude", "projects"), join(h, "Desktop", "skrot"));
  await symlink(join(h, ".ssh"), join(h, "Desktop", "klucze"));
  await symlink(join(h, "Desktop", "proj"), join(h, "Desktop", "link-proj"));
  const table: Array<[unknown, ProjectPathReason | "ok"]> = [
    [42, "not-absolute"], [null, "not-absolute"], ["", "not-absolute"], ["relative/x", "not-absolute"], ["./x", "not-absolute"],
    ["~/Desktop/proj", "not-absolute"], [`${h}/Desktop/proj\u0007`, "not-absolute"], [`${h}/Desktop\n/proj`, "not-absolute"],
    ["/" + "a".repeat(PROJECT_PATH_MAX), "too-long"], ["/" + "a".repeat(PROJECT_PATH_MAX - 1), "not-dir"],
    [`${h}/nie-ma`, "not-dir"], [`${h}/plik.txt`, "not-dir"],
    [h, "home-root"], [`${h}/`, "home-root"], [`${h}/Desktop/..`, "home-root"], [`${h}/Desktop/dom`, "home-root"],
    [f.outside, "outside-home"], [`${h}/../outside`, "outside-home"], [`${h}/Desktop/ucieczka`, "outside-home"],
    [`${h}/Desktop/proj/../../..`, "outside-home"], ["/", "outside-home"],
    [`${h}/Library`, "sensitive"], [`${h}/Library/Application Support/x`, "sensitive"], [`${h}/.claude`, "sensitive"],
    [`${h}/.claude/projects`, "sensitive"], [`${h}/.modular-context`, "sensitive"], [`${h}/.modular-context/dock`, "sensitive"],
    [`${h}/.Trash`, "sensitive"], [`${h}/.Trash/stare`, "sensitive"], [`${h}/.ssh`, "sensitive"], [`${h}/Desktop/../Library`, "sensitive"],
    [`${h}/Desktop/skrot`, "sensitive"], [`${h}/Desktop/klucze`, "sensitive"],
    [`${h}/Desktop/proj`, "ok"], [`${h}/Desktop/proj/`, "ok"], [`${h}/Desktop/link-proj`, "ok"], [`${h}/moduleONE/pierwsze-zadanie`, "ok"],
    [`${h}/Desktop`, "ok"],
  ];
  for (const [cwd, want] of table) assert.equal(await reasonOf(cwd, h), want, JSON.stringify(cwd));
  assert.deepEqual(PROJECT_SENSITIVE_DIRS, ["Library", ".claude", ".modular-context", ".Trash", ".ssh"]);
  // Wynik `path` = realpath (dowiązanie i ukośnik końcowy dają ten sam katalog).
  const a = await validateProjectDir(`${h}/Desktop/link-proj`, { home: h });
  const b = await validateProjectDir(`${h}/Desktop/proj/`, { home: h });
  assert.deepEqual(a, { ok: true, path: join(f.real, "Desktop", "proj") });
  assert.deepEqual(b, a);
  // HOME podany jako realpath albo nie — ten sam wynik.
  assert.equal(await reasonOf(`${f.real}/.claude`, h), "sensitive");
  assert.equal(await reasonOf(`${h}/Desktop/proj`, f.real), "ok");
  // System plików bez rozróżniania wielkości liter (APFS domyślnie): ~/LIBRARY to ~/Library.
  const ci = await stat(join(h, "LIBRARY")).then(() => true, () => false);
  if (ci) {
    assert.equal(await reasonOf(`${h}/LIBRARY/Application Support`, h), "sensitive");
    assert.equal(await reasonOf(`${h}/.CLAUDE`, h), "sensitive");
  }
});

test("validateProjectDir: katalog wrażliwy przez dowiązanie (~/.claude → ~/dotfiles/claude) — wnętrze i katalog zawierający odrzucone", async (t) => {
  const root = await mkdtemp(join(tmpdir(), "mc-projects-link-"));
  t.after(async () => { await rm(root, { recursive: true, force: true }); });
  const h = join(root, "home");
  await mkdir(join(h, "dotfiles", "claude", "projects"), { recursive: true });
  await mkdir(join(h, "dotfiles-inne"), { recursive: true });
  await symlink(join(h, "dotfiles", "claude"), join(h, ".claude"));
  assert.equal(await reasonOf(join(h, "dotfiles", "claude", "projects"), h), "sensitive");
  assert.equal(await reasonOf(join(h, "dotfiles", "claude"), h), "sensitive");
  assert.equal(await reasonOf(join(h, "dotfiles"), h), "sensitive", "agent w ~/dotfiles pisałby do ustawień Claude Code");
  assert.equal(await reasonOf(join(h, "dotfiles-inne"), h), "ok");
});

test("validateProjectDir: `exclude` (paths.dir przy MC_DOCK_DIR) tą samą regułą — wnętrze i katalog zawierający", async (t) => {
  const f = await fixture(t);
  await mkdir(join(f.home, "work", "dock", "captures"), { recursive: true });
  await mkdir(join(f.home, "workshop"), { recursive: true });
  const ex = [join(f.home, "work", "dock")];
  assert.equal(await reasonOf(join(f.home, "work", "dock", "captures"), f.home, ex), "sensitive");
  assert.equal(await reasonOf(join(f.home, "work"), f.home, ex), "sensitive");
  assert.equal(await reasonOf(join(f.home, "workshop"), f.home, ex), "ok");
  assert.equal(await reasonOf(join(f.home, "work", "a"), f.home, ex), "ok");
  assert.equal(await reasonOf(join(f.home, "work"), f.home, ["wzgledna/sciezka"]), "ok", "wykluczenie względne pominięte");
});

test("projectLabels: nazwa katalogu, przy kolizji kolejne segmenty rodzica", () => {
  const m = projectLabels(["/u/a/x/proj", "/u/b/x/proj", "/u/c/proj", "/u/core", "/u/k/core2"]);
  assert.equal(m.get("/u/a/x/proj"), "a/x/proj");
  assert.equal(m.get("/u/b/x/proj"), "b/x/proj");
  assert.equal(m.get("/u/c/proj"), "c/proj");
  assert.equal(m.get("/u/core"), "core");
  assert.equal(m.get("/u/k/core2"), "core2");
  assert.deepEqual([...projectLabels(["/u/a/site", "/u/b/site"]).values()], ["a/site", "b/site"]);
});

test("ProjectRegistry: add (nowy / duplikat 200 / odmowa), plik 0600 version 1, etykiety przy kolizji, remove", async (t) => {
  const f = await fixture(t);
  await mkdir(join(f.home, "Desktop", "inne", "proj"), { recursive: true });
  const file = join(f.root, "dock", "projects.json");
  let now = 1_761_000_000_000;
  const reg = new ProjectRegistry(file, { home: f.home, now: () => now });
  await reg.load();
  const rev0 = reg.rev;
  const a = await reg.add(join(f.home, "Desktop", "proj"));
  assert.equal(a.ok, true);
  if (!a.ok) return;
  const real = join(f.real, "Desktop", "proj");
  assert.deepEqual(a, { ok: true, existed: false, project: { id: projectIdFor(real), label: "proj", cwd: real, addedAt: now, lastUsedAt: now, mode: "default" } });
  assert.ok(reg.rev > rev0);
  const st = await stat(file);
  assert.equal(st.mode & 0o777, 0o600);
  const disk = JSON.parse(await readFile(file, "utf8"));
  assert.equal(disk.version, PROJECTS_VERSION);
  assert.deepEqual(disk.projects, [a.project]);
  // Ta sama ścieżka przez dowiązanie → istniejący, bez zapisu.
  await symlink(join(f.home, "Desktop", "proj"), join(f.home, "skrot"));
  now += 1000;
  const dup = await reg.add(join(f.home, "skrot"));
  assert.deepEqual(dup, { ok: true, existed: true, project: a.project });
  // Odmowy z powodem.
  assert.deepEqual(await reg.add(join(f.home, ".claude")), { ok: false, reason: "sensitive" });
  assert.deepEqual(await reg.add(f.home), { ok: false, reason: "home-root" });
  assert.deepEqual(await reg.add("wzgledna"), { ok: false, reason: "not-absolute" });
  assert.equal(reg.list().length, 1);
  // Kolizja nazw → obie etykiety z rodzicem.
  const b = await reg.add(join(f.home, "Desktop", "inne", "proj"));
  assert.equal(b.ok && b.project.label, "inne/proj");
  assert.equal(reg.labelOf(a.project.id), "Desktop/proj");
  assert.equal(JSON.parse(await readFile(file, "utf8")).projects.find((p: { id: string }) => p.id === a.project.id).label, "Desktop/proj");
  // remove: tylko wpis; etykieta drugiego wraca do nazwy.
  assert.equal(await reg.remove(a.project.id), true);
  assert.equal(await reg.remove(a.project.id), false);
  assert.equal(await reg.remove(42), false);
  assert.equal(reg.labelOf(b.ok ? b.project.id : ""), "proj");
  assert.equal((await stat(real)).isDirectory(), true, "katalog zostaje");
  // Nowa instancja czyta to samo.
  const again = new ProjectRegistry(file, { home: f.home });
  await again.load();
  assert.deepEqual(again.list().map((p) => p.label), ["proj"]);
});

test("ProjectRegistry.idOf: najdłuższy zarejestrowany prefiks na granicy segmentu (K0-24); resolve i labelOf", async (t) => {
  const f = await fixture(t);
  await mkdir(join(f.home, "work", "ab"), { recursive: true });
  const reg = new ProjectRegistry(join(f.root, "p.json"), { home: f.home });
  await reg.load();
  const ab = await reg.add(join(f.home, "work", "a", "b"));
  const abc = await reg.add(join(f.home, "work", "a", "b", "c"));
  assert.ok(ab.ok && abc.ok);
  if (!ab.ok || !abc.ok) return;
  const r = (...s: string[]) => join(f.real, "work", ...s);
  assert.equal(reg.idOf(r("a", "b", "c", "d")), abc.project.id, "/a/b/c/d należy do /a/b/c");
  assert.equal(reg.idOf(r("a", "b", "c")), abc.project.id);
  assert.equal(reg.idOf(r("a", "b", "c") + "/"), abc.project.id, "ukośnik końcowy");
  assert.equal(reg.idOf(r("a", "b", "x")), ab.project.id);
  assert.equal(reg.idOf(r("a", "b")), ab.project.id);
  assert.equal(reg.idOf(r("a")), null);
  assert.equal(reg.idOf(r("ab")), null, "/work/ab nie należy do /work/a");
  assert.equal(reg.idOf(r("a", "bc")), null, "granica segmentu");
  assert.equal(reg.idOf("wzgledna/a/b"), null);
  assert.equal(reg.idOf(null), null);
  assert.deepEqual(reg.resolve(abc.project.id), { id: abc.project.id, cwd: r("a", "b", "c"), label: "c", trusted: null, mode: "default", lastUsedAt: abc.project.lastUsedAt });
  assert.equal(reg.resolve("p_00000000"), null);
  assert.equal(reg.resolve(undefined), null);
  assert.equal(reg.labelOf(ab.project.id), "b");
  assert.equal(reg.labelOf("p_00000000"), null);
});

test("ProjectRegistry.load: uszkodzony plik → .bad-<ts>; złe wpisy pomijane; nieznane pola zachowane; version 2 → tylko odczyt", async (t) => {
  const f = await fixture(t);
  const logs: string[] = [];
  const file = join(f.root, "projects.json");
  await writeFile(file, "{ to nie json");
  const reg = new ProjectRegistry(file, { home: f.home, now: () => 1234, log: (e) => logs.push(e) });
  await reg.load();
  assert.deepEqual(reg.list(), []);
  assert.ok((await readdir(f.root)).includes("projects.json.bad-1234"));
  assert.ok(logs.includes("projects.corrupt"));
  // Nieznane pola i złe wpisy.
  const real = join(f.real, "Desktop", "proj");
  const id = projectIdFor(real);
  await writeFile(file, JSON.stringify({
    version: 1, przyszlosc: { x: 1 },
    projects: [
      { id, label: "proj", cwd: real, addedAt: 5, lastUsedAt: 7, mode: "plan", kolor: "zielony" },
      { id, label: "duplikat", cwd: real, addedAt: 1, lastUsedAt: 1, mode: "default" },
      { id: "p_zle", cwd: real }, { id: projectIdFor("/x"), cwd: "wzgledna" }, "napis", null,
      { id: projectIdFor("/y"), cwd: "/y", mode: "bypassPermissions" },
    ],
  }));
  const reg2 = new ProjectRegistry(file, { home: f.home, log: (e) => logs.push(e) });
  await reg2.load();
  assert.deepEqual(reg2.list().map((p) => [p.id, p.mode]), [[id, "plan"], [projectIdFor("/y"), "default"]]);
  assert.ok(logs.includes("projects.invalid-entries"));
  await reg2.touch(id);
  const disk = JSON.parse(await readFile(file, "utf8"));
  assert.deepEqual(disk.przyszlosc, { x: 1 }, "nieznane pole pliku zachowane");
  assert.equal(disk.projects.find((p: { id: string }) => p.id === id).kolor, "zielony", "nieznane pole wpisu zachowane");
  // Nowsza wersja pliku: zmiany tylko w pamięci, plik bez zmian.
  const newer = JSON.stringify({ version: 2, projects: [{ id, label: "proj", cwd: real, addedAt: 5, lastUsedAt: 7, mode: "default" }] });
  await writeFile(file, newer);
  const reg3 = new ProjectRegistry(file, { home: f.home, log: (e) => logs.push(e) });
  await reg3.load();
  assert.equal(reg3.readOnly, true);
  assert.equal(reg3.list().length, 1, "odczyt działa");
  const added = await reg3.add(join(f.home, "moduleONE", "pierwsze-zadanie"));
  assert.equal(added.ok, true);
  await reg3.flush();
  assert.equal(await readFile(file, "utf8"), newer);
  assert.ok(logs.includes("projects.read-only"));
  assert.ok(!logs.some((e) => e.includes("/")), "logi bez ścieżek");
});

test("ProjectRegistry.touch i verify: lastUsedAt + tryb (D1-19); katalog usunięty albo podmieniony → project-missing", async (t) => {
  const f = await fixture(t);
  await mkdir(join(f.home, "Desktop", "drugi"), { recursive: true });
  let now = 10_000;
  const reg = new ProjectRegistry(join(f.root, "p.json"), { home: f.home, now: () => now });
  await reg.load();
  const a = await reg.add(join(f.home, "Desktop", "proj"));
  now += 10;
  const b = await reg.add(join(f.home, "Desktop", "drugi"));
  assert.ok(a.ok && b.ok);
  if (!a.ok || !b.ok) return;
  assert.deepEqual(reg.list().map((p) => p.label), ["drugi", "proj"], "ostatnio używane pierwsze");
  now += 10;
  assert.equal(await reg.touch(a.project.id, "acceptEdits"), true);
  assert.deepEqual(reg.list().map((p) => p.label), ["proj", "drugi"]);
  assert.equal(reg.resolve(a.project.id)?.mode, "acceptEdits");
  assert.equal(reg.resolve(a.project.id)?.lastUsedAt, now);
  await reg.touch(a.project.id, "bypassPermissions");
  assert.equal(reg.resolve(a.project.id)?.mode, "acceptEdits", "tryb spoza listy pominięty");
  assert.equal(await reg.touch("p_00000000"), false);
  // verify
  const ok = await reg.verify(a.project.id);
  assert.equal(ok.ok, true);
  assert.deepEqual(await reg.verify("p_00000000"), { ok: false, error: "unknown-project" });
  await rm(join(f.home, "Desktop", "drugi"), { recursive: true });
  assert.deepEqual(await reg.verify(b.project.id), { ok: false, error: "project-missing" });
  // Katalog podmieniony na dowiązanie gdzie indziej → inny realpath.
  await symlink(join(f.home, ".claude"), join(f.home, "Desktop", "drugi"));
  assert.deepEqual(await reg.verify(b.project.id), { ok: false, error: "project-missing" });
});

// ── zaufanie (D1-37, H-D1-27) ────────────────────────────────────────────────────────────────────

async function claudeJson(dir: string, projects: Record<string, unknown>): Promise<void> {
  await writeFile(join(dir, ".claude.json"), JSON.stringify({ numStartups: 3, oauthAccount: { emailAddress: "sekret@example.com" }, projects }));
}

test("readClaudeTrust: sam projekt, przodek (bez git), granica korzenia git, $HOME, brak/uszkodzony plik → null, CLAUDE_CONFIG_DIR", async (t) => {
  const f = await fixture(t);
  const R = (...s: string[]) => join(f.real, ...s);
  await mkdir(join(f.home, "Desktop", "repo", ".git"), { recursive: true });
  const proj = R("Desktop", "proj"), src = R("Desktop", "proj", "src"), sub = R("Desktop", "repo", "pkg", "sub"), repo = R("Desktop", "repo");
  const deep = R("work", "a", "b", "c", "d");
  // Brak pliku → null.
  assert.deepEqual([...(await readClaudeTrust([proj], { home: f.home })).values()], [null]);
  await claudeJson(f.home, {
    [proj]: { hasTrustDialogAccepted: true, allowedTools: [] },
    [R("Desktop")]: { hasTrustDialogAccepted: true },
    [R("work", "a")]: { hasTrustDialogAccepted: true },
    [R("work", "a", "b", "c")]: { hasTrustDialogAccepted: false },
    [R("Desktop", "repo", "pkg")]: { hasTrustDialogAccepted: "true" },
  });
  const m = await readClaudeTrust([proj, src, sub, repo, deep, R("moduleONE", "pierwsze-zadanie")], { home: f.home });
  assert.equal(m.get(proj), true, "dokładna ścieżka");
  assert.equal(m.get(src), true, "przodek poza repozytorium");
  assert.equal(m.get(deep), true, "false po drodze nie przerywa (CLI szuka true w górę)");
  assert.equal(m.get(sub), false, "repozytorium: przodek powyżej korzenia git (~/Desktop) się nie liczy; \"true\" jako napis też nie");
  assert.equal(m.get(repo), false);
  assert.equal(m.get(R("moduleONE", "pierwsze-zadanie")), false, "projekt demo zwykle bez zaufania");
  // Korzeń repozytorium z zaufaniem obejmuje podkatalogi.
  await claudeJson(f.home, { [repo]: { hasTrustDialogAccepted: true } });
  assert.equal((await readClaudeTrust([sub], { home: f.home })).get(sub), true);
  // Zaufanie $HOME (granica włącznie) obejmuje projekty poza repozytorium.
  await claudeJson(f.home, { [f.real]: { hasTrustDialogAccepted: true } });
  const viaHome = await readClaudeTrust([proj, sub], { home: f.home });
  assert.equal(viaHome.get(proj), true);
  assert.equal(viaHome.get(sub), false, "w repozytorium granica to korzeń git");
  // Uszkodzony plik / nie obiekt / za duży → null.
  await writeFile(join(f.home, ".claude.json"), "{ uszkodzony");
  assert.equal((await readClaudeTrust([proj], { home: f.home })).get(proj), null);
  await writeFile(join(f.home, ".claude.json"), "[]");
  assert.equal((await readClaudeTrust([proj], { home: f.home })).get(proj), null);
  await claudeJson(f.home, { [proj]: { hasTrustDialogAccepted: true } });
  const big = await readClaudeTrust([proj], { home: f.home, stat: async () => ({ size: CLAUDE_JSON_MAX_BYTES + 1, isFile: () => true }) });
  assert.equal(big.get(proj), null);
  assert.equal(CLAUDE_JSON_MAX_BYTES, 16 * 1024 * 1024);
  // Plik bez `projects` → false.
  await writeFile(join(f.home, ".claude.json"), JSON.stringify({ numStartups: 1 }));
  assert.equal((await readClaudeTrust([proj], { home: f.home })).get(proj), false);
  // CLAUDE_CONFIG_DIR: czytany jego `.claude.json`, nie ~/.claude.json.
  const cfg = join(f.root, "cfg");
  await mkdir(cfg);
  await claudeJson(cfg, { [proj]: { hasTrustDialogAccepted: true } });
  assert.equal(claudeJsonPath(f.home, cfg), join(cfg, ".claude.json"));
  assert.equal(claudeJsonPath(f.home, null), join(f.home, ".claude.json"));
  assert.equal(claudeJsonPath(f.home, "wzgledny"), join(f.home, ".claude.json"));
  assert.equal((await readClaudeTrust([proj], { home: f.home, configDir: cfg })).get(proj), true);
  assert.equal((await readClaudeTrust([proj], { home: f.home })).get(proj), false);
});

test("ProjectRegistry.trust/view: pamięć 60 s, nowy projekt → nowy odczyt, resolve() niesie trusted; treść pliku nie trafia do logu", async (t) => {
  const f = await fixture(t);
  await mkdir(join(f.home, "Desktop", "drugi"), { recursive: true });
  let now = 1_000_000;
  let reads = 0;
  const logs: string[] = [];
  const cfg = join(f.root, "cfg");
  await mkdir(cfg);
  const reg = new ProjectRegistry(join(f.root, "p.json"), {
    home: f.home, now: () => now, log: (e, fields) => logs.push(e + JSON.stringify(fields ?? {})),
    claudeConfigDir: async () => cfg,
    trust: { readFile: async (p) => { reads++; return readFile(p); } },
  });
  await reg.load();
  const a = await reg.add(join(f.home, "Desktop", "proj"));
  assert.ok(a.ok);
  if (!a.ok) return;
  await claudeJson(cfg, { [a.project.cwd]: { hasTrustDialogAccepted: true } });
  const v1 = await reg.view();
  assert.deepEqual(v1.projects.map((p) => [p.label, p.trusted]), [["proj", true]]);
  assert.equal(v1.rev, reg.rev);
  assert.deepEqual(Object.keys(v1.projects[0]).sort(), ["cwd", "id", "label", "lastUsedAt", "mode", "trusted"]);
  assert.equal(reg.resolve(a.project.id)?.trusted, true);
  now += PROJECT_TRUST_CACHE_MS - 1;
  await reg.view();
  assert.equal(reads, 1, "60 s z pamięci");
  assert.equal(PROJECT_TRUST_CACHE_MS, 60_000);
  const b = await reg.add(join(f.home, "Desktop", "drugi"));
  assert.ok(b.ok);
  const v2 = await reg.view();
  assert.equal(reads, 2, "nowy projekt → nowy odczyt");
  assert.deepEqual(v2.projects.map((p) => [p.label, p.trusted]), [["drugi", false], ["proj", true]]);
  now += PROJECT_TRUST_CACHE_MS;
  await reg.view();
  assert.equal(reads, 3, "po 60 s nowy odczyt");
  await reg.trust({ force: true });
  assert.equal(reads, 4);
  assert.ok(!logs.join("\n").includes("sekret@example.com"));
  // Domyślne źródło CLAUDE_CONFIG_DIR = env demona; bez niego ~/.claude.json (tu: brak → null).
  const plain = new ProjectRegistry(join(f.root, "p2.json"), { home: f.home, claudeConfigDir: () => undefined });
  await plain.load();
  await plain.add(join(f.home, "Desktop", "proj"));
  assert.deepEqual((await plain.view()).projects.map((p) => p.trusted), [null]);
});

test("ProjectRegistry.suggest: te same reguły walidacji, bez projektów z rejestru (i podkatalogów) i `exclude`, deduplikacja, najnowsze 8", async (t) => {
  const f = await fixture(t);
  for (let i = 0; i < 10; i++) await mkdir(join(f.home, "kod", `p${i}`), { recursive: true });
  await mkdir(join(f.home, "kod", "judge-cwd"), { recursive: true });
  await mkdir(join(f.home, "inny", "p1"), { recursive: true });
  const reg = new ProjectRegistry(join(f.root, "p.json"), { home: f.home });
  await reg.load();
  await reg.add(join(f.home, "Desktop", "proj"));
  const cands = [
    { cwd: f.home, lastSeenAt: 999 },
    { cwd: join(f.home, ".claude", "projects"), lastSeenAt: 998 },
    { cwd: join(f.home, "Desktop", "proj"), lastSeenAt: 997 },
    { cwd: join(f.home, "Desktop", "proj", "src"), lastSeenAt: 996 },
    { cwd: join(f.home, "kod", "judge-cwd"), lastSeenAt: 995 },
    { cwd: f.outside, lastSeenAt: 994 },
    { cwd: "wzgledna", lastSeenAt: 993 },
    { cwd: join(f.home, "inny", "p1"), lastSeenAt: 50 },
    ...Array.from({ length: 10 }, (_, i) => ({ cwd: join(f.home, "kod", `p${i}`), lastSeenAt: 100 + i })),
    { cwd: join(f.home, "kod", "p9") + "/", lastSeenAt: 1 },
  ];
  const s = await reg.suggest(cands, { exclude: [join(f.home, "kod", "judge-cwd")] });
  assert.equal(s.length, PROJECT_SUGGESTIONS_MAX);
  assert.equal(PROJECT_SUGGESTIONS_MAX, 8);
  assert.deepEqual(s.map((x) => x.lastSeenAt), [109, 108, 107, 106, 105, 104, 103, 102]);
  assert.equal(s[0].cwd, join(f.real, "kod", "p9"), "cwd po realpath, duplikat z ukośnikiem scalony");
  assert.equal(s[0].label, "p9");
  for (const x of s) assert.ok(isWithin(x.cwd, join(f.real, "kod")), x.cwd);
  // Kolizja etykiet w podpowiedziach.
  const two = await reg.suggest([{ cwd: join(f.home, "kod", "p1"), lastSeenAt: 2 }, { cwd: join(f.home, "inny", "p1"), lastSeenAt: 1 }]);
  assert.deepEqual(two.map((x) => x.label), ["kod/p1", "inny/p1"]);
  assert.deepEqual(await reg.suggest([]), []);
});

test("rejestr: plik nieczytelny → zapis zablokowany (plik nietknięty); nieudany zapis → StoreSaveError i zmiana cofnięta", async () => {
  const { chmod } = await import("node:fs/promises");
  const { StoreSaveError } = await import("./projects");
  const root = await realpath(await mkdtemp(join(tmpdir(), "mo-proj-zapis-")));
  const home = join(root, "home"), work = join(home, "work"), state = join(root, "state");
  await mkdir(work, { recursive: true }); await mkdir(state);
  const file = join(state, "projects.json");
  const body = JSON.stringify({ version: PROJECTS_VERSION, projects: [{ id: projectIdFor(work), label: "work", cwd: work, addedAt: 1, lastUsedAt: 1, mode: "default" }] });
  await writeFile(file, body);
  await chmod(file, 0o000);
  const logs: string[] = [];
  const r = new ProjectRegistry(file, { home, log: (e: string) => logs.push(e) });
  try {
    await r.load();
    assert.equal(r.unreadableCode, "EACCES");
    await assert.rejects(r.add(work), (e: unknown) => e instanceof StoreSaveError);
    assert.equal(r.list().length, 0);
  } finally { await chmod(file, 0o600); }
  assert.equal(await readFile(file, "utf8"), body);
  assert.ok(logs.includes("projects.read-error"));

  await r.load();
  assert.equal(r.list().length, 1);
  await chmod(state, 0o555);
  try {
    await assert.rejects(r.remove(projectIdFor(work)), (e: unknown) => e instanceof StoreSaveError);
    await assert.rejects(r.touch(projectIdFor(work), "plan"), (e: unknown) => e instanceof StoreSaveError);
  } finally { await chmod(state, 0o755); }
  assert.equal(r.list().length, 1, "usunięcie cofnięte");
  assert.equal(r.list()[0].mode, "default", "tryb cofnięty");
  assert.equal(await r.remove(projectIdFor(work)), true);
});
