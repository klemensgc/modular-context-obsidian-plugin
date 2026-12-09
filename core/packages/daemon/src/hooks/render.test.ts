/** Testy rendererów `dockd hooks` (WP1-C6, spec D5 v2 §2.3, §2.5, §11.2; K0-15, K0-15a, K0-15c):
 *  - `json contract schema 1`: wszystkie pola §2.5 (nazwy K0-15, kolejność kluczy, typy) dla `preview`, `installed`,
 *    `unchanged`, `refused`, `error`, `uninstalled`, `nothing-to-remove`; stderr pusty przy `--json`; `diff: null`
 *    bez `--dry-run`; `backups: string[]`; `hint` bez nazwy programu;
 *  - `fixtures`: pliki wzorcowe `src/hooks/fixtures/{install,uninstall}-*.json` dla `DaemonJSONTests` (aplikacja
 *    WP2-06) — generowane z piaskownicy w układzie bundla (`<HOME>/Applications/moduleONE.app/…`, wywołania jak
 *    z aplikacji: `--node <Helpers/node>`), stały zegar, sonda serwera atrapą; katalog piaskownicy → `/HOME`
 *    (także w nazwach kopii: `<nazwa>-<sha8 ścieżki>`), sumy sha256 zostają prawdziwe z piaskownicy i przy
 *    porównaniu są maskowane (zależą od losowej nazwy katalogu tymczasowego). `MC_UPDATE_FIXTURES=1`
 *    przepisuje pliki, bez zmiennej różnica = błąd;
 *  - renderer tekstu (§2.3) i `exitCode` == kod procesu (E2E przez `MC_DOCKD_BUNDLE`). */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { classifyHooksError, hooksMain, runHooksCli, type HooksCliDeps, type HooksCliIo } from "./cli";
import { HooksRefusal, backupLabel, type ServerProbe } from "./install";
import { HOOKS_JSON_SCHEMA, HOOKS_USAGE, exitCodeOf, hooksJsonDocument, renderJson, renderText, type HooksOutcome } from "./render";
import HOOK_SHIM from "./shim-text";

const SAFE_PATH = /^[A-Za-z0-9_@%+=:,./-]+$/;
const HEX64 = /^[0-9a-f]{64}$/;
/** Stały zegar kopii zapasowych: 25.10.2026 20:15:00.123 UTC → `20261025T201500.123000Z`. */
const NOW = Date.UTC(2026, 9, 25, 20, 15, 0, 123);
const DEFAULT_PORT = 47823;

// ── Piaskownica w układzie bundla ─────────────────────────────────────────────────────────

interface AppBox {
  root: string; home: string; app: string; node: string; script: string; shim: string;
  claude: string; local: string; codex: string; dir: string; launcher: string;
}

/** `HOME` = katalog tymczasowy; aplikacja w `<HOME>/Applications/moduleONE.app` (dozwolone miejsce, K0-02), node
 *  = atrapa wykonywalna (CLI nie uruchamia node z launchera), `dockd.cjs` = atrapa (istnieje, więc `realpath`
 *  wykrywa tryb bundla), `dock-hook.cjs` = tekst osadzonego shima. Pliki Claude/Codexa i `<dir>` z domyślnych
 *  ścieżek `resolveDockPaths` (env ma tylko `HOME`). */
async function appBox(t: TestContext, prefix = "mc-render-"): Promise<AppBox> {
  const root = await mkdtemp(join(tmpdir(), prefix));
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.match(root, SAFE_PATH, "ścieżka piaskownicy bez znaków wymagających cytowania");
  const app = join(root, "Applications/moduleONE.app");
  const node = join(app, "Contents/Helpers/node");
  const script = join(app, "Contents/Resources/daemon/dockd.cjs");
  const shim = join(app, "Contents/Resources/daemon/dock-hook.cjs");
  await mkdir(dirname(node), { recursive: true });
  await mkdir(dirname(script), { recursive: true });
  await writeFile(node, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  await writeFile(script, "// atrapa dockd.cjs (testy w procesie)\n");
  await writeFile(shim, HOOK_SHIM);
  await mkdir(join(root, ".claude"));
  const dir = join(root, ".modular-context/dock");
  return {
    root, home: root, app, node, script, shim,
    claude: join(root, ".claude/settings.json"), local: join(root, ".claude/settings.local.json"),
    codex: join(root, ".codex/hooks.json"), dir, launcher: join(dir, "dock-hook.sh"),
  };
}

const okServer = (box: AppBox) => async (): Promise<ServerProbe> => ({
  state: "ok", hooks: { observed: 3 },
  claude: { path: join(box.root, ".local/bin/claude"), version: "2.1.310", minOk: true },
});

interface CliResult { code: number; stdout: string; stderr: string }

const cliRaw = (...a: Parameters<typeof cli>) => cli(...a);

async function cli(box: AppBox, argv: string[], deps: HooksCliDeps = {}, env: Record<string, string> = {}): Promise<CliResult> {
  let stdout = "";
  let stderr = "";
  const io: HooksCliIo = {
    stdout: (s) => { stdout += s; }, stderr: (s) => { stderr += s; },
    env: { HOME: box.home, ...env }, cwd: box.root, script: box.script, execPath: process.execPath,
  };
  const code = await hooksMain(argv, io, { now: () => NOW, probe: okServer(box), ...deps });
  return { code, stdout, stderr };
}

/** Dokument JSON z wyniku `--json` (stderr musi być pusty, stdout = jeden dokument z `\n`). */
function doc(r: CliResult, what: string): Record<string, any> {
  assert.equal(r.stderr, "", `${what}: stderr pusty przy --json`);
  assert.ok(r.stdout.endsWith("}\n"), `${what}: jeden dokument zakończony \\n`);
  return JSON.parse(r.stdout);
}

const USER_SETTINGS = {
  model: "opus",
  permissions: { allow: ["Bash(git status)"] },
  hooks: { Stop: [{ hooks: [{ type: "command", command: "echo done" }] }] },
  env: { FOO: "1" },
};
const dump = (data: unknown) => `${JSON.stringify(data, null, 2)}\n`;

// ── Kontrakt (§2.5) ───────────────────────────────────────────────────────────────────────

const TOP_KEYS = ["schema", "command", "dryRun", "result", "exitCode", "expect", "files", "launcher", "server", "claude",
  "summary", "backups", "warnings", "restartSessions", "codexTrustInvalidated"];
const FILE_KEYS = ["target", "path", "status", "diff", "before", "after", "changes", "reformat"];
const LAUNCHER_KEYS = ["path", "status", "node", "nodeOk", "shim", "shimOk"];
const ERROR_KEYS = ["kind", "code", "message", "path", "hint"];
const RESULTS = ["preview", "installed", "unchanged", "uninstalled", "nothing-to-remove", "refused", "error"];

const isStrOrNull = (v: unknown) => v === null || typeof v === "string";

/** Pola K0-15 pod dokładnymi nazwami + dodatki §2.5, kolejność kluczy, typy; `exitCode` == kod procesu. */
function assertContract(d: Record<string, any>, code: number, what: string): void {
  const expected = "error" in d ? [...TOP_KEYS.slice(0, 10), "error", ...TOP_KEYS.slice(10)] : TOP_KEYS;
  assert.deepEqual(Object.keys(d), expected, `${what}: klucze i kolejność §2.5`);
  assert.equal(d.schema, HOOKS_JSON_SCHEMA, what);
  assert.ok(["install", "uninstall", "status", null].includes(d.command), what);
  assert.equal(typeof d.dryRun, "boolean", what);
  assert.ok(RESULTS.includes(d.result), `${what}: result ${d.result}`);
  assert.equal(d.exitCode, code, `${what}: exitCode == kod wyjścia`);
  assert.ok(d.expect === null || HEX64.test(d.expect), `${what}: expect 64 hex albo null`);
  assert.ok(Array.isArray(d.files), what);
  for (const f of d.files) {
    assert.deepEqual(Object.keys(f), FILE_KEYS, `${what}: klucze files[]`);
    assert.ok(["claude", "codex"].includes(f.target), what);
    assert.ok(["new", "change", "unchanged", "absent", "delete"].includes(f.status), what);
    assert.ok(isStrOrNull(f.diff), what);
    if (!d.dryRun || f.status === "unchanged" || f.status === "absent") assert.equal(f.diff, null, `${what}: diff tylko w podglądzie`);
    assert.deepEqual(Object.keys(f.before), ["exists", "sha256", "ours", "legacy"], what);
    assert.deepEqual(Object.keys(f.after), ["exists", "sha256", "ours"], what);
    for (const side of [f.before, f.after]) assert.ok(side.sha256 === null || HEX64.test(side.sha256), what);
    assert.deepEqual(Object.keys(f.changes), ["added", "removed", "replaced", "legacyRemoved", "foreignKept"], what);
    assert.equal(typeof f.reformat, "boolean", what);
  }
  if (d.launcher !== null) {
    assert.deepEqual(Object.keys(d.launcher), LAUNCHER_KEYS, `${what}: klucze launcher`);
    assert.ok(isStrOrNull(d.launcher.node) && isStrOrNull(d.launcher.shim), what);
    assert.equal(typeof d.launcher.nodeOk, "boolean", what);
    assert.equal(typeof d.launcher.shimOk, "boolean", what);
  }
  if (d.server !== null) {
    assert.deepEqual(Object.keys(d.server), ["ok", "url", "state"], `${what}: klucze server`);
    assert.match(d.server.url, /^http:\/\/127\.0\.0\.1:\d+$/, what);
  }
  if (d.claude !== null) assert.deepEqual(Object.keys(d.claude), ["path", "version", "minOk"], `${what}: klucze claude`);
  if ("error" in d) {
    assert.deepEqual(Object.keys(d.error), ERROR_KEYS, `${what}: klucze error`);
    assert.equal(d.result, d.error.kind === "refusal" ? "refused" : "error", what);
    assert.notEqual(d.exitCode, 0, what);
    if (d.error.hint !== null) {
      assert.ok(Array.isArray(d.error.hint) && d.error.hint.every((s: unknown) => typeof s === "string"), what);
      assert.equal(d.error.hint[0], "hooks", `${what}: hint bez nazwy programu`);
    }
    assert.equal(d.expect, null, what);
    assert.equal(d.launcher, null, what);
  } else {
    assert.equal(d.exitCode, 0, what);
    assert.ok(d.launcher !== null, what);
  }
  assert.equal(typeof d.summary, "string", what);
  assert.ok(d.summary.length > 0, what);
  assert.ok(Array.isArray(d.backups) && d.backups.every((b: unknown) => typeof b === "string"), `${what}: backups: string[] (K0-15c)`);
  assert.ok(Array.isArray(d.warnings), what);
  for (const w of d.warnings) assert.deepEqual(Object.keys(w), ["code", "message"], what);
  assert.equal(typeof d.restartSessions, "boolean", what);
  assert.equal(typeof d.codexTrustInvalidated, "boolean", what);
}

// ── Scenariusze plików wzorcowych ─────────────────────────────────────────────────────────

type Scenario = { name: string; box: AppBox; result: CliResult };

/** Siedem scenariuszy §2.5 w kolejności kreatora: podgląd → zapis z `--expect` → ponownie → odinstalowanie ×2;
 *  odmowa `duplicate-set` (drugi zestaw w `settings.local.json`) i uszkodzony JSON w osobnych piaskownicach. */
async function scenarios(t: TestContext): Promise<Scenario[]> {
  const out: Scenario[] = [];
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  const preview = await cli(box, ["install", "--dry-run", "--json", "--node", box.node, "--codex"]);
  assert.ok(!existsSync(box.dir) && !existsSync(box.codex), "podgląd nie tworzy <dir> ani plików");
  out.push({ name: "install-preview", box, result: preview });
  const expect = JSON.parse(preview.stdout).expect as string;
  out.push({ name: "install-installed", box, result: await cli(box, ["install", "--json", "--node", box.node, "--codex", "--expect", expect]) });
  out.push({ name: "install-unchanged", box, result: await cli(box, ["install", "--json", "--node", box.node, "--codex"]) });
  out.push({ name: "uninstall-uninstalled", box, result: await cli(box, ["uninstall", "--json"]) });
  out.push({ name: "uninstall-nothing-to-remove", box, result: await cli(box, ["uninstall", "--json"]) });

  const dup = await appBox(t);
  await writeFile(dup.claude, dump(USER_SETTINGS));
  assert.equal((await cli(dup, ["install", "--json", "--node", dup.node, "--claude-settings", dup.local])).code, 0);
  out.push({ name: "install-refused", box: dup, result: await cli(dup, ["install", "--dry-run", "--json", "--node", dup.node]) });

  const bad = await appBox(t);
  await writeFile(bad.claude, "{nie json");
  out.push({ name: "install-error-bad-json", box: bad, result: await cli(bad, ["install", "--dry-run", "--json", "--node", bad.node]) });
  return out;
}

const FIXTURE_NAMES = ["install-preview", "install-installed", "install-unchanged", "install-refused", "install-error-bad-json",
  "uninstall-uninstalled", "uninstall-nothing-to-remove"];

/** Katalog piaskownicy → `/HOME` (najpierw nazwy kopii `<nazwa>-<sha8 ścieżki>`, liczone od nowa dla `/HOME/…`;
 *  potem ścieżki, dłuższy wariant `realpath` przed krótszym). */
async function normalize(text: string, box: AppBox): Promise<string> {
  const roots = [...new Set([await realpath(box.root), box.root])].sort((a, b) => b.length - a.length);
  let out = text;
  for (const p of [box.claude, box.local, box.codex, box.launcher]) {
    const norm = `/HOME${p.slice(box.root.length)}`;
    for (const r of roots) out = out.split(backupLabel(`${r}${p.slice(box.root.length)}`)).join(backupLabel(norm));
  }
  for (const r of roots) out = out.split(r).join("/HOME");
  return out;
}

/** Sumy sha256 zależą od losowej nazwy katalogu tymczasowego (ścieżka launchera w poleceniach) — maskowane. */
const maskSums = (text: string) => text.replace(/"[0-9a-f]{64}"/g, "\"<sha256>\"");

test("json contract schema 1", async (t) => {
  const all = await scenarios(t);
  const by = new Map(all.map((s) => [s.name, s]));
  for (const s of all) assertContract(doc(s.result, s.name), s.result.code, s.name);

  const preview = doc(by.get("install-preview")!.result, "preview");
  const box = by.get("install-preview")!.box;
  assert.equal(preview.command, "install");
  assert.equal(preview.dryRun, true);
  assert.equal(preview.result, "preview");
  assert.deepEqual(preview.files.map((f: any) => [f.target, f.path, f.status]), [["codex", box.codex, "new"], ["claude", box.claude, "change"]],
    "kolejność jak w IH: Codex, potem Claude");
  for (const f of preview.files) assert.match(f.diff, / · hooks \(teraz\)\n/, "diff poddrzewa hooks w podglądzie");
  assert.ok(!preview.files[1].diff.includes("FOO") && !preview.files[1].diff.includes("model"), "diff bez sąsiednich kluczy (K0-15)");
  assert.deepEqual(preview.launcher, { path: box.launcher, status: "new", node: box.node, nodeOk: true, shim: box.shim, shimOk: true });
  assert.deepEqual(preview.server, { ok: true, url: `http://127.0.0.1:${DEFAULT_PORT}`, state: "ok" });
  assert.deepEqual(preview.claude, { path: join(box.root, ".local/bin/claude"), version: "2.1.310", minOk: true });
  assert.equal(preview.files[1].changes.added.length, 13);
  assert.equal(preview.files[1].changes.foreignKept, 1, "cudzy Stop zostaje");
  assert.deepEqual(preview.backups, []);
  assert.equal(preview.restartSessions, true);
  assert.equal(preview.codexTrustInvalidated, false);

  const installed = doc(by.get("install-installed")!.result, "installed");
  assert.equal(installed.result, "installed");
  assert.equal(installed.dryRun, false);
  assert.equal(installed.expect, preview.expect, "zapis z --expect: ta sama suma co w podglądzie (K0-15a)");
  for (const f of installed.files) assert.equal(f.diff, null, "diff: null bez --dry-run");
  assert.equal(installed.backups.length, 1);
  assert.match(installed.backups[0], /\/backups\/settings\.json-[0-9a-f]{8}-20261025T201500\.123000Z\.bak$/, "backups: ścieżki (K0-15c)");
  assert.match(installed.summary, /^Hooks installed \(Claude: 13, Codex: 6\)\. .*In Codex, approve the hooks once with \/hooks\.$/);

  const unchanged = doc(by.get("install-unchanged")!.result, "unchanged");
  assert.equal(unchanged.result, "unchanged");
  assert.equal(unchanged.restartSessions, false);
  assert.equal(unchanged.launcher.status, "unchanged");
  assert.equal(unchanged.summary, "The hooks are already installed. Nothing changed.");

  const uninstalled = doc(by.get("uninstall-uninstalled")!.result, "uninstalled");
  assert.equal(uninstalled.result, "uninstalled");
  assert.equal(uninstalled.server, null, "odinstalowanie bez sondy serwera");
  assert.equal(uninstalled.claude, null);
  assert.deepEqual(uninstalled.files.map((f: any) => [f.target, f.status]), [["codex", "delete"], ["claude", "change"]],
    "odinstalowanie sprząta Codexa bez --codex (IH:576-581)");
  assert.equal(uninstalled.launcher.status, "unchanged", "launcher zostaje");
  assert.equal(uninstalled.launcher.node, box.node);
  assert.equal(JSON.parse(await readFile(box.claude, "utf8")).model, "opus");

  const nothing = doc(by.get("uninstall-nothing-to-remove")!.result, "nothing");
  assert.equal(nothing.result, "nothing-to-remove");
  assert.equal(nothing.summary, "No modularOS hooks to remove. Nothing changed.");

  const refused = doc(by.get("install-refused")!.result, "refused");
  const dup = by.get("install-refused")!.box;
  assert.equal(refused.result, "refused");
  assert.equal(refused.exitCode, 2);
  assert.deepEqual(refused.error.hint, ["hooks", "uninstall", "--only", "claude", "--claude-settings", dup.local]);
  assert.equal(refused.error.code, "duplicate-set");
  assert.equal(refused.error.path, dup.local);
  assert.deepEqual(refused.files, []);

  const bad = doc(by.get("install-error-bad-json")!.result, "bad-json");
  const badBox = by.get("install-error-bad-json")!.box;
  assert.equal(bad.result, "error");
  assert.equal(bad.exitCode, 3);
  assert.deepEqual(bad.error, { kind: "bad-json", code: "syntax", message: `uszkodzony JSON w ${badBox.claude}: SyntaxError`, path: badBox.claude, hint: null });
});

test("fixtures", async (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const dir = join(root, "src/hooks/fixtures");
  const update = process.env.MC_UPDATE_FIXTURES === "1";
  const all = await scenarios(t);
  assert.deepEqual(all.map((s) => s.name).sort(), [...FIXTURE_NAMES].sort());
  for (const s of all) {
    const text = await normalize(s.result.stdout, s.box);
    const parsed = JSON.parse(text);
    assertContract(parsed, s.result.code, s.name);
    assert.ok(!text.includes(tmpdir()), `${s.name}: bez ścieżek katalogu tymczasowego`);
    const file = join(dir, `${s.name}.json`);
    if (update) {
      await mkdir(dir, { recursive: true });
      await writeFile(file, text);
      continue;
    }
    let disk: string;
    try {
      disk = await readFile(file, "utf8");
    } catch {
      return assert.fail(`brak pliku wzorcowego ${s.name}.json — wygeneruj: MC_UPDATE_FIXTURES=1 npm run test:daemon`);
    }
    assert.equal(maskSums(text), maskSums(disk), `${s.name}.json różni się od wygenerowanego (zmiana kontraktu? MC_UPDATE_FIXTURES=1)`);
  }
  const present = (await readdir(dir)).filter((f) => /^(install|uninstall)-.*\.json$/.test(f)).map((f) => f.slice(0, -5)).sort();
  assert.deepEqual(present, [...FIXTURE_NAMES].sort(), "w fixtures/ tylko pliki install-*/uninstall-* z listy (bez osieroconych)");
});

// ── Tekst (§2.3) ──────────────────────────────────────────────────────────────────────────

test("text: podgląd, wynik, ostrzeżenia, odmowa, błąd, użycie", async (t) => {
  const box = await appBox(t);
  // Tekst CLI po polsku (MC_DOCK_LANG=pl); domyślny angielski sprawdzają testy JSON i fikstury.
  const cli = (b: typeof box, argv: string[], deps: HooksCliDeps = {}) => cliRaw(b, argv, deps, { MC_DOCK_LANG: "pl" });
  await writeFile(box.claude, dump(USER_SETTINGS));
  const none = async (): Promise<ServerProbe> => ({ state: "none", hooks: null, claude: null });
  const preview = await cli(box, ["install", "--dry-run", "--node", box.node], { probe: none });
  assert.equal(preview.code, 0);
  assert.ok(preview.stdout.startsWith(`=== ${box.claude} (zmiana)\n--- ${box.claude} · hooks (teraz)\n+++ ${box.claude} · hooks (po zapisie)\n`));
  assert.ok(preview.stdout.includes(`launcher: ${box.launcher} (nowy) node ${box.node} shim ${box.shim}\n`));
  assert.match(preview.stdout, new RegExp(`serwer: na porcie ${DEFAULT_PORT} nic nie nasłuchuje`));
  assert.ok(preview.stdout.endsWith("Podgląd — nic nie zapisano. Zatwierdź: dockd hooks install\n"));
  assert.equal(preview.stderr, "", "w podglądzie notatkę o serwerze niesie linia serwer: (bez ostrzeżenia)");

  const installed = await cli(box, ["install", "--node", box.node], { probe: none });
  assert.equal(installed.code, 0);
  const [first, second, ...rest] = installed.stdout.split("\n");
  assert.match(first, /^Zainstalowano hooki tablicy \(Claude: 13\)\. Zrestartuj sesje Claude Code; w Codexie zatwierdź hooki przez \/hooks\.$/);
  assert.match(second, /^Kopia zapasowa: .+\/backups\/settings\.json-[0-9a-f]{8}-20261025T201500\.123000Z\.bak$/);
  assert.deepEqual(rest, [""]);
  assert.equal(installed.stderr, `ostrzeżenie: na porcie ${DEFAULT_PORT} nic nie nasłuchuje — hooki zadziałają po starcie demona albo pluginu `
    + "(do tego czasu Claude Code przechodzi fail-open)\n");

  const uninstallPreview = await cli(box, ["uninstall", "--dry-run"]);
  assert.equal(uninstallPreview.code, 0);
  assert.ok(!uninstallPreview.stdout.includes("launcher:") && !uninstallPreview.stdout.includes("serwer:"), "odinstalowanie bez launchera i sondy");
  assert.ok(uninstallPreview.stdout.endsWith("Zatwierdź: dockd hooks uninstall\n"));

  const usage = await cli(box, ["install", "--preview"]);
  assert.equal(usage.code, 2);
  assert.equal(usage.stdout, "");
  assert.equal(usage.stderr, `dockd hooks: nieznana flaga: --preview\n${HOOKS_USAGE}`);

  await writeFile(box.local, dump({ hooks: { Stop: [{ hooks: [{ type: "command", command: "MC_DESK_BOARD=1 /x/y --port 1" }] }] } }));
  const refused = await cli(box, ["install", "--node", box.node]);
  assert.equal(refused.code, 2);
  assert.equal(refused.stdout, "");
  assert.equal(refused.stderr, `ODMOWA: stary wpis MC_DESK_BOARD w ${box.local} — najpierw usuń go: `
    + `dockd hooks uninstall --only claude --claude-settings ${box.local}\n`, "podpowiedź z nazwą programu w tekście (O-3)");

  await writeFile(box.claude, "{nie json");
  const bad = await cli(box, ["install", "--dry-run", "--node", box.node]);
  assert.equal(bad.code, 3);
  assert.equal(bad.stderr, `BŁĄD: uszkodzony JSON w ${box.claude}: SyntaxError\n`);
});

test("render: błąd bez raportu, kody i klasy (§2.2)", () => {
  const cases: Array<[unknown, string, string, number, string]> = [
    [new HooksRefusal("app-location", "Przenieś moduleONE"), "refusal", "app-location", 2, "ODMOWA: Przenieś moduleONE\n"],
    [Object.assign(new Error("x"), { code: "EACCES", path: "/a/b.json" }), "io", "EACCES", 1, "BŁĄD: EACCES: /a/b.json\n"],
    [Object.assign(new Error("x"), { code: "ENOSPC" }), "io", "ENOSPC", 1, "BŁĄD: ENOSPC\n"],
    [new Error("tajna treść pliku"), "io", "unexpected", 1, "BŁĄD: nieoczekiwany błąd\n"],
    ["napis", "io", "unexpected", 1, "BŁĄD: nieoczekiwany błąd\n"],
  ];
  for (const [e, kind, code, exit, text] of cases) {
    const error = classifyHooksError(e);
    assert.equal(error.kind, kind);
    assert.equal(error.code, code);
    assert.equal(error.exitCode, exit);
    const outcome: HooksOutcome = { command: "install", dryRun: false, report: null, error };
    assert.equal(exitCodeOf(outcome), exit);
    assert.deepEqual(renderText(outcome), { stdout: "", stderr: text });
    const d = hooksJsonDocument(outcome);
    assert.equal(d.exitCode, exit);
    assert.equal(d.result, kind === "refusal" ? "refused" : "error");
    assert.ok(!renderJson(outcome).includes("tajna"), "bez treści wyjątku spoza klas");
    assertContract(JSON.parse(renderJson(outcome)), exit, `klasa ${code}`);
  }
});

test("runHooksCli: błąd użycia przy --json to też dokument (command z argv, gdy parser padł)", async (t) => {
  const box = await appBox(t);
  const io: HooksCliIo = { stdout: () => undefined, stderr: () => undefined, env: { HOME: box.home }, cwd: box.root, script: box.script, execPath: process.execPath };
  const outcome = await runHooksCli(["uninstall", "--json", "--node", box.node], io);
  assert.equal(outcome.command, "uninstall");
  assert.equal(outcome.error?.kind, "usage");
  const r = await cli(box, ["--json", "--preview"]);
  assert.equal(r.code, 2);
  const d = doc(r, "usage");
  assertContract(d, 2, "usage");
  assert.equal(d.command, null);
  assert.deepEqual([d.error.kind, d.error.code], ["usage", "usage"]);
});

// ── E2E: exitCode == kod procesu ──────────────────────────────────────────────────────────

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const noBundle = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;

function runBundle(args: string[], home: string): Promise<CliResult> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [BUNDLE as string, ...args], {
      cwd: home, env: { HOME: home, PATH: process.env.PATH ?? "/usr/bin:/bin" }, stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8").on("data", (c: string) => { stdout += c; });
    child.stderr.setEncoding("utf8").on("data", (c: string) => { stderr += c; });
    child.on("error", reject);
    child.on("close", (code) => resolve({ code: code ?? -1, stdout, stderr }));
  });
}

test("exitCode == kod procesu (E2E przez MC_DOCKD_BUNDLE)", { skip: noBundle }, async (t) => {
  const box = await appBox(t, "mc-render-e2e-");
  const flags = ["--claude-settings", box.claude, "--client-dir", box.dir, "--port", "1"];
  const preview = await runBundle(["hooks", "install", "--dry-run", "--json", ...flags], box.home);
  assert.equal(preview.code, 0, preview.stderr);
  assertContract(doc(preview, "e2e preview"), preview.code, "e2e preview");
  const usage = await runBundle(["hooks", "install", "--json", "--port", "0"], box.home);
  assert.equal(usage.code, 2);
  assertContract(doc(usage, "e2e usage"), usage.code, "e2e usage");
  await writeFile(box.claude, "﻿{}");
  const bom = await runBundle(["hooks", "install", "--json", ...flags], box.home);
  assert.equal(bom.code, 3);
  const d = doc(bom, "e2e bom");
  assertContract(d, bom.code, "e2e bom");
  assert.deepEqual([d.error.kind, d.error.code, d.error.path], ["bad-json", "bom", box.claude]);
});
