/** `dockd agent-link`: polecenie `modularos` w `~/.local/bin` i notka dla Claude. Wszystko w piaskownicy
 *  (`mkdtemp`): HOME, katalog Claude i `<dir>` usługi (poza HOME, więc drzewo HOME porównujemy bajt w bajt).
 *  Skrypt uruchamiamy wyłącznie z atrapą pakietu; w kopii do uruchomienia systemowe `/Applications/moduleONE.app`
 *  jest podmienione na katalog piaskownicy, więc test nigdy nie dosięga aplikacji zainstalowanej na tym Macu. */
import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { chmod, lstat, mkdir, mkdtemp, readFile, readdir, readlink, realpath, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { agentLinkMain, type AgentLinkIo } from "./cli";
import type { LinkDeps } from "./link";
import { NOTE_PREVIOUS, NOTE_TEXT, NOTE_TEXT_V1, commandText, isKnownNote, isOwnCommand, isOwnNote } from "./texts";

// ── Piaskownica ───────────────────────────────────────────────────────────────────────────

interface Box { root: string; home: string; claude: string; dock: string; app: string }

async function box(t: { after: (fn: () => Promise<void>) => void }): Promise<Box> {
  const root = await realpath(await mkdtemp(join(tmpdir(), "agent-link-")));
  t.after(async () => { await rm(root, { recursive: true, force: true }); });
  const home = join(root, "home");
  const claude = join(home, ".claude");
  await mkdir(claude, { recursive: true });
  return { root, home, claude, dock: join(root, "dock"), app: join(root, "elsewhere", "moduleONE.app") };
}

interface Run { code: number; out: string; err: string; json: any }

async function link(b: Box, argv: string[], env: Record<string, string | undefined> = {}, deps: LinkDeps = {}): Promise<Run> {
  let out = "";
  let err = "";
  const io: Partial<AgentLinkIo> = {
    stdout: (s) => { out += s; }, stderr: (s) => { err += s; },
    env: { HOME: b.home, MC_DOCK_DIR: b.dock, CLAUDE_CONFIG_DIR: "", ...env }, cwd: b.root, script: join(b.root, "dockd.cjs"),
  };
  const code = await agentLinkMain(argv, io, deps);
  let json: any = null;
  if (argv.includes("--json")) json = JSON.parse(out);
  return { code, out, err, json };
}

const install = (b: Box, extra: string[] = []) => link(b, ["install", "--json", "--app", b.app, ...extra]);
const uninstall = (b: Box, extra: string[] = []) => link(b, ["uninstall", "--json", ...extra]);

/** Całe drzewo: pliki (bajty, tryb), katalogi (tryb), dowiązania (cel). */
async function tree(dir: string): Promise<Record<string, string>> {
  const out: Record<string, string> = {};
  async function walk(d: string, rel: string): Promise<void> {
    for (const name of (await readdir(d)).sort()) {
      const p = join(d, name);
      const r = rel ? `${rel}/${name}` : name;
      const st = await lstat(p);
      const mode = (st.mode & 0o7777).toString(8);
      if (st.isSymbolicLink()) out[r] = `link ${await readlink(p)}`;
      else if (st.isDirectory()) { out[r] = `dir ${mode}`; await walk(p, r); }
      else out[r] = `file ${mode} ${(await readFile(p)).toString("base64")}`;
    }
  }
  await walk(dir, "");
  return out;
}

const cmdPath = (b: Box) => join(b.home, ".local", "bin", "modularos");
const notePath = (b: Box, claude = b.claude) => join(claude, "skills", "modularos", "SKILL.md");

// ── Notka ─────────────────────────────────────────────────────────────────────────────────

const daemonRoot = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const repo = join(daemonRoot, "../../..");
const repoFile = (rel: string) => readFileSync(join(repo, rel), "utf8");

/** Problemy notki: pole `allowed-tools`, podpolecenie zmieniające, etykieta albo ścieżka strony aplikacji. */
function noteProblems(text: string): string[] {
  const ops = JSON.parse(repoFile("core/packages/shared/agent/operations.json")) as {
    pages: Array<{ path: string[] }>; operations: Array<{ label?: string }>;
  };
  const out: string[] = [];
  if (/allowed-tools/i.test(text)) out.push("allowed-tools");
  if (/modularos\s+(set|do|show)\b/i.test(text) || /`(set|do|show)\b/.test(text)) out.push("subcommand");
  const words = (s: string) => new RegExp(`(^|[^A-Za-z0-9])${s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}($|[^A-Za-z0-9])`);
  const labels = new Set<string>();
  for (const o of ops.operations) if (o.label) labels.add(o.label);
  for (const p of ops.pages) for (const part of p.path) labels.add(part);
  for (const l of labels) if (words(l).test(text)) out.push(`label:${l}`);
  return out;
}

const NOTE_HEAD = [
  "---",
  "name: modularos",
  "description: Use when the person asks about modularOS (the app at the top of their Mac screen that shows their AI agents), how it is set up, or to change one of its settings.",
  "---",
  "<!-- installed by modularOS Connect -->",
];

test("notka: dokładna treść, jedno polecenie samo, droga zapasowa osobnym poleceniem bez || i &&", () => {
  assert.equal(NOTE_TEXT, [
    ...NOTE_HEAD,
    "Run `modularos guide` as a single command, alone, and follow what it prints.",
    "Do not rely on what you remember about modularOS; it changes between versions.",
    "Only if the shell answers \"command not found\", run `~/.local/bin/modularos guide` as a new, separate command. Never join commands with `||` or `&&`.",
    "If that is not found either, modularOS is not installed on this Mac: tell the person and stop.",
    "",
  ].join("\n"));
  // Żadna linia nie łączy dwóch poleceń (Claude Code sklejał je w `a || b`, które reguła po nazwie odrzuca).
  for (const line of NOTE_TEXT.split("\n")) assert.ok((line.match(/`[^`]*modularos[^`]*`/g) ?? []).length <= 1, line);
  for (const line of NOTE_TEXT.split("\n")) assert.ok(!/`[^`]*(\|\||&&)[^`]*modularos|modularos[^`]*(\|\||&&)[^`]*`/.test(line), line);
  assert.ok(isOwnNote(Buffer.from(NOTE_TEXT)));
});

test("wcześniejsza treść notki: przypięta bajt w bajt i rozpoznawana jako własna", () => {
  assert.equal(NOTE_TEXT_V1, [
    ...NOTE_HEAD,
    "Run `modularos guide` and follow what it prints.",
    "If the shell says that command is not found, run `~/.local/bin/modularos guide` instead.",
    "Do not rely on what you remember about modularOS; it changes between versions.",
    "If neither works, modularOS is not installed on this Mac: tell the person and stop.",
    "",
  ].join("\n"));
  assert.deepEqual([...NOTE_PREVIOUS], [NOTE_TEXT_V1]);
  for (const t of [NOTE_TEXT, ...NOTE_PREVIOUS]) assert.ok(isKnownNote(Buffer.from(t)) && isOwnNote(Buffer.from(t)));
  assert.ok(!isKnownNote(Buffer.from(`${NOTE_TEXT_V1}My own line.\n`)));
  assert.ok(!isKnownNote(Buffer.from(NOTE_TEXT.slice(0, -1))));
});

test("odinstaluj.sh czyta z texts.ts obecną i każdą wcześniejszą treść notki (parytet)", async () => {
  const script = repoFile("scripts/odinstaluj.sh");
  const fns = ["szablony_notki_nazwy", "szablon_notki"].map((name) => {
    const m = new RegExp(`^${name}\\(\\) \\{[\\s\\S]*?^\\}$`, "m").exec(script);
    assert.ok(m, `odinstaluj.sh: brak funkcji ${name}`);
    return m![0];
  });
  const probe = `${fns.join("\n")}\nfor n in $(szablony_notki_nazwy); do szablon_notki "$n"; printf '\\0'; done\n`;
  const out = await new Promise<string>((ok, fail) => execFile("/bin/bash", ["-c", probe], {
    env: { PATH: "/usr/bin:/bin", TEKSTY_LINK: join(daemonRoot, "src/agent-link/texts.ts") },
  }, (e, stdout) => (e ? fail(e) : ok(stdout))));
  assert.deepEqual(out.split("\0").slice(0, -1), [NOTE_TEXT, ...NOTE_PREVIOUS]);
});

test("notka bez etykiet aplikacji, bez allowed-tools i bez podpoleceń zmieniających; dopisanie reguły jest wykrywane", () => {
  assert.deepEqual(noteProblems(NOTE_TEXT), []);
  const withRule = NOTE_TEXT.replace("name: modularos\n", "name: modularos\nallowed-tools: Bash(modularos:*)\n");
  assert.ok(noteProblems(withRule).includes("allowed-tools"));
  assert.ok(noteProblems(NOTE_TEXT.replace("Run `modularos guide`", "Run `modularos set notch.sound=off`")).includes("subcommand"));
  assert.ok(noteProblems(`${NOTE_TEXT}Open Settings… > Notch.\n`).some((p) => p.startsWith("label:")));
});

test("skrypt: znacznik w drugiej linii, pierwszy kandydat w cudzysłowie basha", () => {
  const text = commandText('/Applications/My "mod" $X `y`.app');
  assert.ok(isOwnCommand(Buffer.from(text)));
  assert.match(text, /first="\/Applications\/My \\"mod\\" \\\$X \\`y\\`\.app"/);
  assert.ok(!isOwnCommand(Buffer.from("#!/bin/sh\necho hi\n")));
});

test("źródła agent-link nie dotykają ustawień aplikacji ani znacznika gestu", () => {
  const src = join(daemonRoot, "src/agent-link");
  const files = readdirSync(src).filter((f) => f.endsWith(".ts") && !f.endsWith(".test.ts"));
  assert.ok(files.length >= 3);
  for (const f of files) {
    const text = readFileSync(join(src, f), "utf8");
    for (const bad of ["installedByGesture", "agents.mayChange", "linkedByGesture", "defaults write", "child_process"]) {
      assert.ok(!text.includes(bad), `${f}: ${bad}`);
    }
  }
});

// ── Instalacja i Undo ─────────────────────────────────────────────────────────────────────

test("install + uninstall przywracają HOME bajt w bajt, także przy istniejącym skills/ i ~/.local/bin z cudzymi plikami", async (t) => {
  const b = await box(t);
  await mkdir(join(b.claude, "skills", "notes"), { recursive: true });
  await writeFile(join(b.claude, "skills", "notes", "SKILL.md"), "---\nname: notes\n---\nmine\n");
  await mkdir(join(b.home, ".local", "bin"), { recursive: true });
  await writeFile(join(b.home, ".local", "bin", "claude"), "#!/bin/sh\n");
  await chmod(join(b.home, ".local", "bin", "claude"), 0o700);
  await chmod(join(b.claude, "skills"), 0o750);
  const before = await tree(b.home);

  const preview = await link(b, ["install", "--json", "--dry-run", "--app", b.app]);
  assert.equal(preview.code, 0);
  assert.equal(preview.json.result, "preview");
  assert.deepEqual(await tree(b.home), before, "podgląd niczego nie zapisuje");
  assert.deepEqual(preview.json.files.map((f: any) => [f.target, f.status, f.changes.added]), [["command", "new", ["command"]], ["note", "new", ["note"]]]);
  assert.match(preview.json.files[1].diff, /name: modularos/);
  assert.match(preview.json.expect, /^[0-9a-f]{64}$/);

  const r = await install(b, ["--expect", preview.json.expect]);
  assert.equal(r.code, 0, r.out);
  assert.equal(r.json.result, "installed");
  assert.equal((await lstat(cmdPath(b))).mode & 0o777, 0o755);
  assert.equal((await lstat(notePath(b))).mode & 0o777, 0o644);
  assert.equal((await lstat(join(b.claude, "skills", "modularos"))).mode & 0o777, 0o755);
  assert.equal(readFileSync(notePath(b), "utf8"), NOTE_TEXT);
  assert.equal((await lstat(join(b.claude, "skills"))).mode & 0o777, 0o750, "istniejący katalog bez zmiany trybu");

  const again = await install(b);
  assert.equal(again.json.result, "unchanged");

  const u = await uninstall(b);
  assert.equal(u.code, 0);
  assert.equal(u.json.result, "uninstalled");
  assert.deepEqual(await tree(b.home), before);
  assert.ok(!existsSync(join(b.dock, "agent-link-state.json")));
});

test("install + uninstall na pustym HOME zdejmują też założone katalogi", async (t) => {
  const b = await box(t);
  const before = await tree(b.home);
  assert.equal((await install(b)).json.result, "installed");
  assert.ok(existsSync(cmdPath(b)));
  const u = await uninstall(b);
  assert.equal(u.json.result, "uninstalled");
  assert.deepEqual(await tree(b.home), before);
  assert.equal((await uninstall(b)).json.result, "nothing-to-remove");
});

test("CLAUDE_CONFIG_DIR wskazuje katalog notki; bez katalogu Claude jest tylko polecenie", async (t) => {
  const b = await box(t);
  const cfg = join(b.root, "cfg");
  await mkdir(cfg);
  const r = await link(b, ["install", "--json", "--app", b.app], { CLAUDE_CONFIG_DIR: cfg });
  assert.equal(r.json.result, "installed");
  assert.ok(existsSync(notePath(b, cfg)));
  assert.ok(!existsSync(join(b.claude, "skills")));

  const c = await box(t);
  await rm(c.claude, { recursive: true });
  const only = await install(c);
  assert.deepEqual(only.json.files.map((f: any) => [f.target, f.status]), [["command", "new"], ["note", "absent"]]);
  assert.ok(!existsSync(c.claude), "katalogu Claude nie zakłada");
  const st = await link(c, ["status", "--json", "--app", c.app]);
  assert.equal(st.json.result, "ok");
  assert.deepEqual(st.json.files.map((f: any) => f.state), ["installed", "not-needed"]);
});

for (const [name, where] of [["polecenie", "command"], ["notka", "note"]] as const) {
  test(`cudzy plik pod ścieżką (${name}): odmowa bez żadnego zapisu`, async (t) => {
    const b = await box(t);
    const p = where === "command" ? cmdPath(b) : notePath(b);
    await mkdir(dirname(p), { recursive: true });
    await writeFile(p, where === "command" ? "#!/bin/sh\necho someone else\n" : "---\nname: modularos\n---\nsomeone else\n");
    const before = await tree(b.root);
    for (const dry of [false, true]) {
      const r = await install(b, dry ? ["--dry-run"] : []);
      assert.equal(r.code, 2);
      assert.equal(r.json.result, "refused");
      assert.equal(r.json.error.code, "foreign-file");
      assert.equal(r.json.error.path, p);
    }
    assert.deepEqual(await tree(b.root), before);
  });

  test(`dowiązanie pod ścieżką (${name}): odmowa bez zapisu, cel nietknięty`, async (t) => {
    const b = await box(t);
    const p = where === "command" ? cmdPath(b) : notePath(b);
    await mkdir(dirname(p), { recursive: true });
    const target = join(b.root, "target");
    await writeFile(target, where === "command" ? "#!/bin/bash\n# modularOS command for agents\n" : NOTE_TEXT);
    await symlink(target, p);
    const before = await tree(b.root);
    const r = await install(b);
    assert.equal(r.code, 2);
    assert.equal(r.json.error.code, "symlink");
    assert.deepEqual(await tree(b.root), before);
    // Odinstalowanie też nie idzie za dowiązaniem.
    assert.equal((await uninstall(b)).json.result, "nothing-to-remove");
    assert.deepEqual(await tree(b.root), { ...before });
  });
}

test("dowiązanie w miejscu katalogu skills/modularos: odmowa", async (t) => {
  const b = await box(t);
  await mkdir(join(b.claude, "skills"), { recursive: true });
  await mkdir(join(b.root, "synced"));
  await symlink(join(b.root, "synced"), join(b.claude, "skills", "modularos"));
  const r = await install(b);
  assert.equal(r.code, 2);
  assert.equal(r.json.error.code, "symlink");
  assert.deepEqual(readdirSync(join(b.root, "synced")), []);
});

test("dowiązane katalogi wyżej w łańcuchu (~/.local, ~/.local/bin, skills/): instalacja i Undo przywracają drzewo bajt w bajt", async (t) => {
  for (const linked of [["skills"], ["local"], ["bin"]]) {
    const b = await box(t);
    const dots = join(b.root, "dotfiles");
    await mkdir(join(dots, "skills", "notes"), { recursive: true });
    await writeFile(join(dots, "skills", "notes", "SKILL.md"), "---\nname: notes\n---\nmine\n");
    await mkdir(join(dots, "local", "share"), { recursive: true });
    await mkdir(join(dots, "bin"), { recursive: true });
    await writeFile(join(dots, "bin", "tool"), "#!/bin/sh\n");
    if (linked[0] === "skills") await symlink(join(dots, "skills"), join(b.claude, "skills"));
    if (linked[0] === "local") await symlink(join(dots, "local"), join(b.home, ".local"));
    if (linked[0] === "bin") {
      await mkdir(join(b.home, ".local"), { recursive: true });
      await symlink(join(dots, "bin"), join(b.home, ".local", "bin"));
    }
    const before = { home: await tree(b.home), dots: await tree(dots) };
    // Podgląd mówi, gdzie plik naprawdę trafi: cel dowiązanego katalogu w nagłówku treści.
    const p = await link(b, ["install", "--json", "--dry-run", "--app", b.app]);
    const via = { skills: [join(b.claude, "skills"), join(dots, "skills")], local: [join(b.home, ".local"), join(dots, "local")],
      bin: [join(b.home, ".local", "bin"), join(dots, "bin")] }[linked[0]]!;
    const heads = p.json.files.map((f: any) => String(f.diff).split("\n")[0]);
    assert.ok(heads.some((h: string) => h.endsWith(` (${via[0]} → ${via[1]})`)), `${linked[0]}: ${heads.join(" | ")}`);
    const r = await install(b);
    assert.equal(r.code, 0, `${linked[0]}: ${JSON.stringify(r.json.error)}`);
    assert.equal(r.json.result, "installed");
    assert.equal(readFileSync(notePath(b), "utf8"), NOTE_TEXT);
    assert.ok(isOwnCommand(readFileSync(cmdPath(b))));
    // Dowiązanie zostaje dowiązaniem: pliki leżą w katalogu docelowym.
    if (linked[0] === "skills") assert.ok(existsSync(join(dots, "skills", "modularos", "SKILL.md")));
    if (linked[0] === "bin") assert.ok(existsSync(join(dots, "bin", "modularos")));
    const u = await uninstall(b);
    assert.equal(u.json.result, "uninstalled");
    assert.deepEqual({ home: await tree(b.home), dots: await tree(dots) }, before, linked[0]);
  }
});

test("dowiązany katalog wyżej, który nie prowadzi do katalogu: odmowa bez zapisu", async (t) => {
  const b = await box(t);
  await writeFile(join(b.root, "plain"), "x\n");
  await symlink(join(b.root, "plain"), join(b.home, ".local"));
  const before = await tree(b.root);
  const r = await install(b);
  assert.equal(r.code, 2);
  assert.equal(r.json.error.code, "not-a-file");
  assert.deepEqual(await tree(b.root), before);
});

test("dowiązanie w miejscu celu przy dowiązanym skills/: nadal odmowa", async (t) => {
  const b = await box(t);
  const dots = join(b.root, "dotfiles");
  await mkdir(join(dots, "skills"), { recursive: true });
  await mkdir(join(b.root, "synced"));
  await symlink(join(b.root, "synced"), join(dots, "skills", "modularos"));
  await symlink(join(dots, "skills"), join(b.claude, "skills"));
  const before = await tree(b.root);
  const r = await install(b);
  assert.equal(r.code, 2);
  assert.equal(r.json.error.code, "symlink");
  assert.deepEqual(await tree(b.root), before);
});

// ── Refresh ───────────────────────────────────────────────────────────────────────────────

const refresh = (b: Box, app: string, extra: string[] = [], deps: LinkDeps = {}) =>
  link(b, ["refresh", "--json", "--app", app, ...extra], {}, deps);

/** Suma notki w pliku stanu jak po instalacji tej treści (osoba z wcześniejszą wersją po aktualizacji aplikacji). */
async function setNoteSum(b: Box, text: string): Promise<void> {
  const file = join(b.dock, "agent-link-state.json");
  const doc = JSON.parse(await readFile(file, "utf8"));
  const sum = createHash("sha256").update(Buffer.from(text, "utf8")).digest("hex");
  doc.files = doc.files.map((f: any) => (f.target === "note" ? { ...f, sha256: sum } : f));
  await writeFile(file, `${JSON.stringify(doc, null, 2)}\n`);
}

const noteSum = async (b: Box) => JSON.parse(await readFile(join(b.dock, "agent-link-state.json"), "utf8"))
  .files.find((f: any) => f.target === "note")?.sha256;

test("refresh: wcześniejsza notka bez ręcznych zmian (suma ze stanu) dostaje obecną treść, stan nową sumę, Undo usuwa", async (t) => {
  const b = await box(t);
  const before = await tree(b.home);
  await install(b);
  await writeFile(notePath(b), NOTE_TEXT_V1);
  await setNoteSum(b, NOTE_TEXT_V1);
  const cmd = readFileSync(cmdPath(b));
  const dry = await refresh(b, b.app, ["--dry-run"]);
  assert.equal(dry.json.result, "preview");
  assert.equal(readFileSync(notePath(b), "utf8"), NOTE_TEXT_V1, "podgląd niczego nie zapisuje");
  const r = await refresh(b, b.app);
  assert.equal(r.code, 0, r.out);
  assert.equal(r.json.result, "refreshed");
  assert.deepEqual(r.json.files.map((f: any) => [f.target, f.status]), [["command", "unchanged"], ["note", "change"]]);
  assert.equal(readFileSync(notePath(b), "utf8"), NOTE_TEXT);
  assert.equal((await lstat(notePath(b))).mode & 0o777, 0o644);
  assert.ok(readFileSync(cmdPath(b)).equals(cmd), "skrypt nietknięty");
  assert.equal(await noteSum(b), createHash("sha256").update(Buffer.from(NOTE_TEXT, "utf8")).digest("hex"));
  assert.equal((await refresh(b, b.app)).json.result, "unchanged");
  assert.equal((await link(b, ["status", "--json", "--app", b.app])).json.result, "ok");
  assert.equal((await uninstall(b)).json.result, "uninstalled");
  assert.deepEqual(await tree(b.home), before);
});

test("refresh bez stanu: wcześniejsza notka rozpoznana jako własna (nie edited) i zastąpiona", async (t) => {
  const b = await box(t);
  await install(b);
  await rm(join(b.dock, "agent-link-state.json"));
  await writeFile(notePath(b), NOTE_TEXT_V1);
  const r = await refresh(b, b.app);
  assert.equal(r.json.result, "refreshed");
  assert.deepEqual(r.json.warnings, []);
  assert.equal(readFileSync(notePath(b), "utf8"), NOTE_TEXT);
  assert.ok(!existsSync(join(b.dock, "agent-link-state.json")), "bez stanu stanu nie zakłada");
});

test("refresh: notka zmieniona ręcznie (ze stanem i bez stanu) zostaje bajt w bajt z ostrzeżeniem edited", async (t) => {
  for (const withState of [true, false]) {
    const b = await box(t);
    await install(b);
    if (withState) await setNoteSum(b, NOTE_TEXT_V1);
    else await rm(join(b.dock, "agent-link-state.json"));
    const mine = `${NOTE_TEXT_V1}My own line.\n`;
    await writeFile(notePath(b), mine);
    const before = await tree(b.root);
    const r = await refresh(b, b.app);
    assert.equal(r.code, 0, r.out);
    assert.equal(r.json.result, "unchanged", `stan: ${withState}`);
    assert.deepEqual(r.json.warnings.map((w: any) => [w.code, w.path]), [["edited", notePath(b)]]);
    assert.equal(readFileSync(notePath(b), "utf8"), mine);
    assert.deepEqual(await tree(b.root), before, "ani zapisu, ani nowego stanu");
  }
});

test("refresh: notka podmieniona przez osobę między odczytem a zapisem zostaje (drugie sprawdzenie pod blokadą)", async (t) => {
  const b = await box(t);
  await install(b);
  await writeFile(notePath(b), NOTE_TEXT_V1);
  await setNoteSum(b, NOTE_TEXT_V1);
  const mine = `${NOTE_TEXT_V1}My own line.\n`;
  const r = await refresh(b, b.app, [], { beforeCommit: async () => { await writeFile(notePath(b), mine); } });
  assert.equal(r.code, 0, r.out);
  assert.equal(readFileSync(notePath(b), "utf8"), mine);
  assert.notEqual(r.json.result, "refreshed");
});

test("refresh przy obecnej notce i notce cudzej nie zmienia notki", async (t) => {
  const b = await box(t);
  await install(b);
  const r = await refresh(b, b.app);
  assert.equal(r.json.result, "unchanged");
  assert.deepEqual(r.json.files.map((f: any) => f.target), ["command"]);
  const c = await box(t);
  await install(c);
  const other = "---\nname: modularos\n---\nmine, no marker\n";
  await writeFile(notePath(c), other);
  const before = await tree(c.root);
  assert.equal((await refresh(c, c.app)).json.result, "unchanged");
  assert.deepEqual(await tree(c.root), before);
});
const firstCandidate = (text: string) => /^first="(.*)"$/m.exec(text)?.[1] ?? null;

test("refresh: przepisuje własny skrypt na działający pakiet, stan dostaje nową sumę, Undo dalej usuwa", async (t) => {
  const b = await box(t);
  const before = await tree(b.home);
  await install(b);
  const note = readFileSync(notePath(b));
  const moved = join(b.root, "Applications", "moduleONE.app");
  const r = await refresh(b, moved);
  assert.equal(r.code, 0, r.out);
  assert.equal(r.json.result, "refreshed");
  assert.equal(r.json.command, "refresh");
  assert.equal(firstCandidate(readFileSync(cmdPath(b), "utf8")), moved);
  assert.equal((await lstat(cmdPath(b))).mode & 0o777, 0o755);
  assert.ok(readFileSync(notePath(b)).equals(note), "notka nietknięta");
  assert.equal((await refresh(b, moved)).json.result, "unchanged");
  assert.equal((await link(b, ["status", "--json", "--app", moved])).json.result, "ok");
  // Undo po sumie ze stanu: plik po refresh nadal rozpoznany.
  assert.equal((await uninstall(b)).json.result, "uninstalled");
  assert.deepEqual(await tree(b.home), before);
});

test("refresh bez stanu rozpoznaje własny plik po znaczniku w drugiej linii", async (t) => {
  const b = await box(t);
  await install(b);
  await rm(join(b.dock, "agent-link-state.json"));
  const moved = join(b.root, "Other", "moduleONE.app");
  assert.equal((await refresh(b, moved)).json.result, "refreshed");
  assert.equal(firstCandidate(readFileSync(cmdPath(b), "utf8")), moved);
  assert.ok(!existsSync(join(b.dock, "agent-link-state.json")), "bez stanu stanu nie zakłada");
});

test("refresh niczego nie zakłada: bez pliku, przy cudzym pliku i dowiązaniu", async (t) => {
  const b = await box(t);
  const before = await tree(b.root);
  const r = await refresh(b, b.app);
  assert.equal(r.code, 0);
  assert.equal(r.json.result, "not-installed");
  assert.deepEqual(await tree(b.root), before, "ani pliku, ani <dir> usługi");

  const c = await box(t);
  await mkdir(dirname(cmdPath(c)), { recursive: true });
  await writeFile(cmdPath(c), "#!/bin/sh\necho someone else\n");
  const cb = await tree(c.root);
  assert.equal((await refresh(c, c.app)).json.result, "skipped");
  assert.deepEqual(await tree(c.root), cb);

  const d = await box(t);
  await mkdir(dirname(cmdPath(d)), { recursive: true });
  await writeFile(join(d.root, "target"), commandText("/old/moduleONE.app"));
  await symlink(join(d.root, "target"), cmdPath(d));
  const db = await tree(d.root);
  assert.equal((await refresh(d, d.app)).json.result, "skipped");
  assert.deepEqual(await tree(d.root), db);
});

test("refresh nie przepisuje skryptu zmienionego przez osobę (ze stanem i bez stanu): skipped z ostrzeżeniem edited", async (t) => {
  for (const withState of [true, false]) {
    const b = await box(t);
    await install(b);
    if (!withState) await rm(join(b.dock, "agent-link-state.json"));
    const edited = `${readFileSync(cmdPath(b), "utf8")}# my own line\n`;
    await writeFile(cmdPath(b), edited);
    const before = await tree(b.root);
    const r = await refresh(b, join(b.root, "Applications", "moduleONE.app"));
    assert.equal(r.code, 0, r.out);
    assert.equal(r.json.result, "skipped", `stan: ${withState}`);
    assert.deepEqual(r.json.warnings.map((w: any) => w.code), ["edited"]);
    assert.equal(readFileSync(cmdPath(b), "utf8"), edited, "plik osoby bez zmian");
    assert.deepEqual(await tree(b.root), before, "ani kopii, ani nowego stanu");
  }
});

test("refresh: plik podmieniony między podglądem a zapisem zostaje (drugie sprawdzenie pod blokadą)", async (t) => {
  for (const swap of ["foreign", "edited"] as const) {
    const b = await box(t);
    await install(b);
    const moved = join(b.root, "Applications", "moduleONE.app");
    const swapped = swap === "foreign" ? "#!/bin/sh\necho someone else\n" : `${readFileSync(cmdPath(b), "utf8")}# my own line\n`;
    const r = await refresh(b, moved, [], { beforeCommit: async () => { await writeFile(cmdPath(b), swapped); } });
    assert.equal(r.code, 0, r.out);
    assert.equal(r.json.result, "skipped", swap);
    assert.equal(readFileSync(cmdPath(b), "utf8"), swapped, `${swap}: bajty podmienionego pliku bez zmian`);
    assert.notEqual(firstCandidate(readFileSync(cmdPath(b), "utf8")), moved);
  }
});

test("ścieżka z App Translocation nie trafia do skryptu: refresh pomija, install zapisuje bez kandydata", async (t) => {
  const b = await box(t);
  await install(b);
  const was = readFileSync(cmdPath(b));
  const tr = "/private/var/folders/xy/T/AppTranslocation/0A1B2C3D/d/moduleONE.app";
  const r = await refresh(b, tr);
  assert.equal(r.code, 0);
  assert.equal(r.json.result, "skipped");
  assert.ok(readFileSync(cmdPath(b)).equals(was));

  const d = await box(t);
  const ins = await link(d, ["install", "--json", "--app", tr]);
  assert.equal(ins.json.result, "installed");
  const text = readFileSync(cmdPath(d), "utf8");
  assert.equal(firstCandidate(text), "");
  assert.ok(!text.includes("AppTranslocation"));
});

test("refresh: złe użycie i brak pakietu", async (t) => {
  const b = await box(t);
  assert.equal((await link(b, ["refresh", "--json", "--expect", "a".repeat(64)])).json.error.kind, "usage");
  const r = await link(b, ["refresh", "--json"]);
  assert.equal(r.code, 2);
  assert.equal(r.json.error.code, "no-app");
});

test("uninstall bez pliku stanu usuwa tylko pliki ze znacznikiem", async (t) => {
  const b = await box(t);
  await install(b);
  await rm(join(b.dock, "agent-link-state.json"));
  // Cudza notka w innym katalogu skilli i cudzy skrypt obok zostają.
  await writeFile(join(b.home, ".local", "bin", "other"), "#!/bin/sh\n");
  const u = await uninstall(b);
  assert.equal(u.json.result, "uninstalled");
  assert.ok(!existsSync(cmdPath(b)));
  assert.ok(!existsSync(join(b.claude, "skills", "modularos")));
  assert.ok(existsSync(join(b.home, ".local", "bin", "other")));

  const c = await box(t);
  await mkdir(dirname(cmdPath(c)), { recursive: true });
  await writeFile(cmdPath(c), "#!/bin/sh\necho mine\n");
  await mkdir(dirname(notePath(c)), { recursive: true });
  await writeFile(notePath(c), "---\nname: modularos\n---\nmine, no marker\n");
  const before = await tree(c.root);
  assert.equal((await uninstall(c)).json.result, "nothing-to-remove");
  assert.deepEqual(await tree(c.root), before);
});

test("uninstall bez pliku stanu: edytowany skrypt i edytowana notka ze znacznikiem zostają z ostrzeżeniem edited", async (t) => {
  const b = await box(t);
  await install(b);
  await rm(join(b.dock, "agent-link-state.json"));
  const cmd = `${await readFile(cmdPath(b), "utf8")}# my own line\n`;
  const note = `${NOTE_TEXT}my own line\n`;
  await writeFile(cmdPath(b), cmd);
  await writeFile(notePath(b), note);
  assert.ok(isOwnCommand(Buffer.from(cmd)) && isOwnNote(Buffer.from(note)), "oba pliki nadal mają znacznik");
  const u = await uninstall(b);
  assert.equal(u.json.result, "nothing-to-remove");
  assert.equal(await readFile(cmdPath(b), "utf8"), cmd);
  assert.equal(await readFile(notePath(b), "utf8"), note);
  assert.deepEqual(u.json.warnings.map((w: any) => [w.code, w.path]), [["edited", cmdPath(b)], ["edited", notePath(b)]]);
  assert.deepEqual(u.json.backups, []);

  // Jeden plik edytowany: drugi, nietknięty, znika.
  const c = await box(t);
  await install(c);
  await rm(join(c.dock, "agent-link-state.json"));
  await writeFile(notePath(c), note);
  const v = await uninstall(c);
  assert.equal(v.json.result, "uninstalled");
  assert.ok(!existsSync(cmdPath(c)));
  assert.equal(await readFile(notePath(c), "utf8"), note);
  assert.deepEqual(v.json.warnings.map((w: any) => w.code), ["edited"]);
});

test("uninstall ze stanem: plik zmieniony ręcznie zostaje z ostrzeżeniem", async (t) => {
  const b = await box(t);
  await install(b);
  await writeFile(notePath(b), `${NOTE_TEXT}my own line\n`);
  const u = await uninstall(b);
  assert.equal(u.json.result, "uninstalled");
  assert.ok(!existsSync(cmdPath(b)));
  assert.ok(existsSync(notePath(b)));
  assert.deepEqual(u.json.warnings.map((w: any) => w.code), ["edited"]);
});

test("starsza własna wersja notki (ze stanem i bez stanu): ponowny Connect = change z kopią w <dir>/backups", async (t) => {
  for (const withState of [true, false]) {
    const b = await box(t);
    await install(b);
    await writeFile(notePath(b), NOTE_TEXT_V1);
    if (withState) await setNoteSum(b, NOTE_TEXT_V1);
    else await rm(join(b.dock, "agent-link-state.json"));
    const r = await install(b);
    assert.equal(r.json.result, "installed", `stan: ${withState}`);
    assert.deepEqual(r.json.files.map((f: any) => f.status), ["unchanged", "change"]);
    assert.equal(r.json.backups.length, 1);
    assert.equal(readFileSync(r.json.backups[0], "utf8"), NOTE_TEXT_V1);
    assert.equal(readFileSync(notePath(b), "utf8"), NOTE_TEXT);
    assert.deepEqual(r.json.warnings, []);
  }
});

test("ponowny Connect: notka zmieniona ręcznie zostaje bajt w bajt z ostrzeżeniem edited, Undo jej nie usuwa", async (t) => {
  for (const withState of [true, false]) {
    const b = await box(t);
    await install(b);
    if (!withState) await rm(join(b.dock, "agent-link-state.json"));
    const mine = `${NOTE_TEXT_V1}My own line.\n`;
    await writeFile(notePath(b), mine);
    const p = await link(b, ["install", "--json", "--dry-run", "--app", b.app]);
    assert.deepEqual(p.json.files.map((f: any) => f.status), ["unchanged", "unchanged"], `stan: ${withState}`);
    assert.deepEqual(p.json.warnings.map((w: any) => [w.code, w.path]), [["edited", notePath(b)]]);
    const r = await install(b, ["--expect", p.json.expect]);
    assert.equal(r.code, 0, r.out);
    assert.equal(r.json.result, "unchanged");
    assert.deepEqual(r.json.warnings.map((w: any) => w.code), ["edited"]);
    assert.deepEqual(r.json.backups, []);
    assert.equal(readFileSync(notePath(b), "utf8"), mine, "notka osoby bez zmian");
    const u = await uninstall(b);
    assert.equal(u.json.result, "uninstalled");
    assert.ok(!existsSync(cmdPath(b)));
    assert.equal(readFileSync(notePath(b), "utf8"), mine, "Undo nie usuwa notki osoby");
    assert.deepEqual(u.json.warnings.map((w: any) => w.code), ["edited"]);
  }
});

test("uninstall bez stanu usuwa notkę wcześniejszej treści bez ręcznych zmian", async (t) => {
  const b = await box(t);
  const before = await tree(b.home);
  await install(b);
  await rm(join(b.dock, "agent-link-state.json"));
  await writeFile(notePath(b), NOTE_TEXT_V1);
  const u = await uninstall(b);
  assert.equal(u.json.result, "uninstalled");
  assert.deepEqual(u.json.warnings, []);
  assert.ok(!existsSync(join(b.claude, "skills", "modularos")));
  assert.ok(!existsSync(cmdPath(b)));
  assert.deepEqual(Object.keys(await tree(b.home)).filter((k) => k.includes("modularos")), Object.keys(before).filter((k) => k.includes("modularos")));
});

test("--expect: plik zmieniony po podglądzie = changed-since-preview, nic nie zapisane", async (t) => {
  const b = await box(t);
  const p = await link(b, ["install", "--json", "--dry-run", "--app", b.app]);
  await mkdir(dirname(notePath(b)), { recursive: true });
  await writeFile(notePath(b), NOTE_TEXT);
  const before = await tree(b.home);
  const r = await install(b, ["--expect", p.json.expect]);
  assert.equal(r.code, 1);
  assert.equal(r.json.error.code, "changed-since-preview");
  assert.deepEqual(await tree(b.home), before);
  assert.ok(!existsSync(cmdPath(b)));
});

test("install bez pakietu aplikacji: odmowa no-app", async (t) => {
  const b = await box(t);
  const r = await link(b, ["install", "--json"]);
  assert.equal(r.code, 2);
  assert.equal(r.json.error.code, "no-app");
  assert.ok(!existsSync(join(b.home, ".local")));
});

test("status mówi prawdę: brak, zainstalowane, brak notki, cudzy plik", async (t) => {
  const b = await box(t);
  let s = await link(b, ["status", "--json", "--app", b.app]);
  assert.equal(s.code, 1);
  assert.equal(s.json.result, "not-installed");
  await install(b);
  s = await link(b, ["status", "--json", "--app", b.app]);
  assert.equal(s.code, 0);
  assert.equal(s.json.result, "ok");
  // Bez --app (Terminal poza pakietem) status bierze sumę ze stanu.
  assert.equal((await link(b, ["status", "--json"])).json.result, "ok");
  await rm(notePath(b));
  s = await link(b, ["status", "--json", "--app", b.app]);
  assert.equal(s.json.result, "outdated");
  assert.deepEqual(s.json.files.map((f: any) => f.state), ["installed", "missing"]);
  await writeFile(notePath(b), "---\nname: modularos\n---\nnot ours\n");
  s = await link(b, ["status", "--json", "--app", b.app]);
  assert.equal(s.json.result, "broken");
  const text = await link(b, ["status", "--app", b.app]);
  assert.match(text.out, /^command: installed \(/m);
  assert.match(text.out, /^note: foreign \(/m);
});

test("złe użycie: nieznana flaga, flaga spoza polecenia, ścieżka względna", async (t) => {
  const b = await box(t);
  for (const argv of [["install", "--json", "--force"], ["uninstall", "--json", "--app", "/x.app"], ["status", "--json", "--claude-dir", "rel"], ["--json"]]) {
    const r = await link(b, argv);
    assert.equal(r.code, 2, argv.join(" "));
    assert.equal(r.json.error.kind, "usage");
  }
});

// ── Skrypt ────────────────────────────────────────────────────────────────────────────────

function sh(file: string, args: string[], env: Record<string, string>): Promise<{ code: number; out: string; err: string }> {
  return new Promise((done) => {
    execFile("/bin/bash", [file, ...args], { env, timeout: 10_000 }, (e, out, err) => {
      done({ code: e ? (typeof (e as any).code === "number" ? (e as any).code : 1) : 0, out: String(out), err: String(err) });
    });
  });
}

/** Kopia zainstalowanego skryptu do uruchomienia: systemowe `/Applications/moduleONE.app` → katalog piaskownicy. */
async function runnable(b: Box): Promise<string> {
  const text = readFileSync(cmdPath(b), "utf8");
  assert.equal(text.split("/Applications/moduleONE.app").length - 1, 2, "dwa kandydaty /Applications w szablonie");
  const copy = join(b.root, "run-modularos");
  await writeFile(copy, text.replace(" /Applications/moduleONE.app ", ` ${join(b.root, "sys", "Applications", "moduleONE.app")} `), { mode: 0o755 });
  assert.ok(!readFileSync(copy, "utf8").includes(" /Applications/moduleONE.app "));
  return copy;
}

test("skrypt bez aplikacji: kod 69 i dokładnie dwa zdania na stderr", async (t) => {
  const b = await box(t);
  await install(b);
  const r = await sh(await runnable(b), ["guide"], { HOME: b.home, PATH: "/usr/bin:/bin" });
  assert.equal(r.code, 69);
  assert.equal(r.out, "");
  assert.deepEqual(r.err.split("\n"), ["modularos: modularOS is not on this Mac.", "next: the person installs modularOS and opens it once.", ""]);
});

test("skrypt z aplikacją poza /Applications działa przez pierwszego kandydata", async (t) => {
  const b = await box(t);
  const app = join(b.root, "Downloads", "My $mod `x`.app");
  await mkdir(join(app, "Contents", "Helpers"), { recursive: true });
  await mkdir(join(app, "Contents", "Resources", "daemon"), { recursive: true });
  await writeFile(join(app, "Contents", "Helpers", "node"), "#!/bin/sh\necho \"fake-node $*\"\n", { mode: 0o755 });
  await writeFile(join(app, "Contents", "Resources", "daemon", "modularos.cjs"), "// atrapa\n");
  const r0 = await link(b, ["install", "--json", "--app", app]);
  assert.equal(r0.json.result, "installed");
  const r = await sh(await runnable(b), ["guide"], { HOME: b.home, PATH: "/usr/bin:/bin" });
  assert.equal(r.code, 0, r.err);
  assert.equal(r.out, `fake-node ${join(app, "Contents", "Resources", "daemon", "modularos.cjs")} guide\n`);
});

// ── Bundel (prawdziwa droga `dockd agent-link`) ───────────────────────────────────────────

test("dockd.cjs agent-link: install, status i uninstall przez bundel", { skip: !process.env.MC_DOCKD_BUNDLE }, async (t) => {
  const b = await box(t);
  const bundle = process.env.MC_DOCKD_BUNDLE!;
  const env = { HOME: b.home, MC_DOCK_DIR: b.dock, CLAUDE_CONFIG_DIR: "", PATH: "/usr/bin:/bin", MC_DOCK_NOTIFY: "0" };
  const run = (args: string[]) => new Promise<{ code: number; json: any }>((done) => {
    execFile(process.execPath, [bundle, "agent-link", ...args, "--json"], { env, cwd: b.root, timeout: 20_000 }, (e, out) => {
      done({ code: e ? (e as any).code ?? 1 : 0, json: JSON.parse(String(out)) });
    });
  });
  const before = await tree(b.home);
  const ins = await run(["install", "--app", b.app]);
  assert.equal(ins.code, 0);
  assert.equal(ins.json.result, "installed");
  assert.equal(ins.json.schema, 1);
  assert.equal(ins.json.command, "install");
  assert.equal((await run(["status", "--app", b.app])).json.result, "ok");
  const un = await run(["uninstall"]);
  assert.equal(un.json.result, "uninstalled");
  assert.deepEqual(await tree(b.home), before);
});

// ── Niepowodzenie zapisu: status mówi prawdę ──────────────────────────────────────────────

test("nieudana instalacja (cudzy plik): status nie mówi „ok” i wskazuje cudzy plik", async (t) => {
  const b = await box(t);
  await mkdir(dirname(cmdPath(b)), { recursive: true });
  await writeFile(cmdPath(b), "#!/bin/sh\necho someone else\n");
  assert.equal((await install(b)).code, 2);
  const s = await link(b, ["status", "--json", "--app", b.app]);
  assert.equal(s.code, 1);
  assert.equal(s.json.result, "broken");
  assert.deepEqual(s.json.files.map((f: any) => f.state), ["foreign", "missing"]);
});

test("nieudane odinstalowanie (katalog tylko do odczytu): błąd, pliki zostają, status nadal „ok”", async (t) => {
  const b = await box(t);
  await install(b);
  const bin = dirname(cmdPath(b));
  await chmod(bin, 0o555);
  t.after(async () => { await chmod(bin, 0o755).catch(() => undefined); });
  const u = await uninstall(b);
  assert.equal(u.code, 1);
  assert.equal(u.json.result, "error");
  assert.equal(u.json.error.code, "EACCES");
  assert.ok(existsSync(cmdPath(b)));
  const s = await link(b, ["status", "--json", "--app", b.app]);
  assert.equal(s.json.result, "ok");
  await chmod(bin, 0o755);
  assert.equal((await uninstall(b)).json.result, "uninstalled");
});
