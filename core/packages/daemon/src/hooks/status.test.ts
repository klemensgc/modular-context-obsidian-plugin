/** Testy `dockd hooks status` (WP1-C8, spec D5 v2 P8, §2.5, §2.6, §11.2 `status results`, `status warnings`,
 *  `--expect equals in preview, status and commit`; K0-15, K0-15a, K0-15d, K0-16, K0-19a):
 *  - `status results`: `not-installed`/`ok`/`outdated`/`broken` (odmowa, uszkodzony JSON → exit 1, nigdy 3;
 *    ręcznie zmieniony launcher; node/shim) i `exitCode` 0 tylko przy `ok`; status niczego nie zapisuje;
 *  - `status warnings`: `daemon-down`, `server-*`, `shim-silent`, `claude-missing`, `claude-too-old`,
 *    `disable-all-hooks`, `managed-hooks-policy`, `claude-config-dir`, `legacy-python-shim`, `codex-skipped`;
 *  - `fixtures`: pliki wzorcowe `src/hooks/fixtures/status-*.json` dla `DaemonJSONTests` (aplikacja WP2-06),
 *    generowane jak `install-*` w `render.test.ts` (układ bundla w `<HOME>/Applications`, stały zegar, sonda
 *    atrapą, katalog piaskownicy → `/HOME`, sumy maskowane przy porównaniu; `MC_UPDATE_FIXTURES=1` przepisuje);
 *  - E2E przez `MC_DOCKD_BUNDLE`: test akceptacyjny WP1 (`status` → `not-installed`, kod 1, bez nowych plików)
 *    i łańcuch z prawdziwym demonem na wolnym porcie (atrapa `claude` w `bins.claude` — wersja przez demona,
 *    launcher → shim Node → licznik `hooks.shim`, http → `unknownSids` → `shim-silent`, `CLAUDE_CONFIG_DIR`
 *    z `.zprofile` piaskownicy przez powłokę logowania). Bez prawdziwego `claude`. */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { execFile, spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { appendFile, chmod, mkdir, mkdtemp, readFile, readdir, realpath, rm, symlink, unlink, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { classifyHooksError, hooksMain, type HooksCliDeps, type HooksCliIo } from "./cli";
import { backupLabel, type ClaudeInfo, type ServerProbe } from "./install";
import { HOOKS_JSON_SCHEMA } from "./render";
import HOOK_SHIM from "./shim-text";
import { MANAGED_SETTINGS_PATH, MSG_NOT_INSTALLED, healthOf, hooksStatus, referencesPath, renderStatusText, statusJsonDocument } from "./status";

const SAFE_PATH = /^[A-Za-z0-9_@%+=:,./-]+$/;
const HEX64 = /^[0-9a-f]{64}$/;
const NOW = Date.UTC(2026, 9, 25, 20, 15, 0, 123);
const DEFAULT_PORT = 47823;

// ── Piaskownica w układzie bundla (jak render.test.ts) ────────────────────────────────────

interface AppBox {
  root: string; home: string; app: string; node: string; script: string; shim: string;
  claude: string; local: string; codex: string; dir: string; launcher: string; managed: string;
}

async function appBox(t: TestContext, prefix = "mc-status-"): Promise<AppBox> {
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
    codex: join(root, ".codex/hooks.json"), dir, launcher: join(dir, "dock-hook.sh"), managed: join(root, "managed-settings.json"),
  };
}

const CLAUDE_OK = (box: AppBox): ClaudeInfo => ({ path: join(box.root, ".local/bin/claude"), version: "2.1.310", minOk: true });

/** Sonda demona, który działa: trasy `/hook/*`, liczniki kanałów (shim działa) i wersja Claude Code. */
function daemonProbe(box: AppBox, over: { hooks?: Record<string, unknown> | null; claude?: ClaudeInfo | null; state?: ServerProbe["state"] } = {}) {
  return async (): Promise<ServerProbe> => ({
    state: over.state ?? "ok",
    hooks: over.hooks === undefined
      ? { observed: 44, decided: 2, lastAt: 1761400090000, rejected: 0, passthrough: 0, hosted: 0,
        shim: { observed: 3, lastAt: 1761400000000 }, http: { observed: 41, lastAt: 1761400090000, unknownSids: 0 } }
      : over.hooks,
    claude: over.claude === undefined ? CLAUDE_OK(box) : over.claude,
  });
}
const NO_DAEMON = async (): Promise<ServerProbe> => ({ state: "none", hooks: null, claude: null });

interface CliResult { code: number; stdout: string; stderr: string }

async function cli(box: AppBox, argv: string[], deps: HooksCliDeps = {}, env: Record<string, string> = {}): Promise<CliResult> {
  let stdout = "";
  let stderr = "";
  const io: HooksCliIo = {
    stdout: (s) => { stdout += s; }, stderr: (s) => { stderr += s; },
    env: { HOME: box.home, ...env }, cwd: box.root, script: box.script, execPath: process.execPath,
  };
  const code = await hooksMain(argv, io, {
    now: () => NOW, probe: daemonProbe(box), loginVar: async () => null, managedSettings: box.managed, ...deps,
  });
  return { code, stdout, stderr };
}

/** `status --json` jak z aplikacji (`--node <Helpers/node>`); dokument + kontrakt. */
async function status(box: AppBox, extra: string[] = [], deps: HooksCliDeps = {}, env: Record<string, string> = {}): Promise<Record<string, any>> {
  const r = await cli(box, ["status", "--json", "--node", box.node, ...extra], deps, env);
  const d = doc(r, `status ${extra.join(" ")}`);
  assertStatusContract(d, r.code, `status ${extra.join(" ")}`);
  return d;
}

function doc(r: CliResult, what: string): Record<string, any> {
  assert.equal(r.stderr, "", `${what}: stderr pusty przy --json`);
  assert.ok(r.stdout.endsWith("}\n"), `${what}: jeden dokument zakończony \\n`);
  return JSON.parse(r.stdout);
}

/** Podgląd → zapis z `--expect` (kreator, §3.3). */
async function install(box: AppBox, extra: string[] = []): Promise<void> {
  const preview = doc(await cli(box, ["install", "--dry-run", "--json", "--node", box.node, ...extra]), "preview");
  const r = await cli(box, ["install", "--json", "--node", box.node, "--expect", preview.expect, ...extra]);
  assert.equal(r.code, 0, r.stdout);
}

const USER_SETTINGS = {
  model: "opus",
  permissions: { allow: ["Bash(git status)"] },
  hooks: { Stop: [{ hooks: [{ type: "command", command: "echo done" }] }] },
  env: { FOO: "1" },
};
const dump = (data: unknown) => `${JSON.stringify(data, null, 2)}\n`;

// ── Kontrakt dokumentu `status` ───────────────────────────────────────────────────────────

const TOP_KEYS = ["schema", "command", "dryRun", "result", "exitCode", "expect", "files", "launcher", "server", "claude",
  "summary", "backups", "warnings", "restartSessions", "codexTrustInvalidated", "health", "legacyPythonShim"];
const FILE_KEYS = ["target", "path", "status", "diff", "before", "after", "changes", "reformat"];
const RESULTS = ["ok", "outdated", "not-installed", "broken"];

function assertStatusContract(d: Record<string, any>, code: number, what: string): void {
  const expected = "error" in d ? [...TOP_KEYS.slice(0, 10), "error", ...TOP_KEYS.slice(10)] : TOP_KEYS;
  assert.deepEqual(Object.keys(d), expected, `${what}: klucze i kolejność`);
  assert.equal(d.schema, HOOKS_JSON_SCHEMA, what);
  assert.equal(d.command, "status", what);
  assert.equal(d.dryRun, false, what);
  assert.ok(RESULTS.includes(d.result), `${what}: result ${d.result}`);
  assert.equal(d.exitCode, code, `${what}: exitCode == kod wyjścia`);
  assert.equal(d.exitCode, d.result === "ok" ? 0 : 1, `${what}: 0 tylko przy ok, inaczej 1 (nigdy 3)`);
  assert.ok(d.expect === null || HEX64.test(d.expect), what);
  for (const f of d.files) {
    assert.deepEqual(Object.keys(f), FILE_KEYS, what);
    assert.equal(f.diff, null, `${what}: status bez diffu`);
  }
  if (d.launcher !== null) assert.deepEqual(Object.keys(d.launcher), ["path", "status", "node", "nodeOk", "shim", "shimOk"], what);
  assert.deepEqual(Object.keys(d.server), ["ok", "url", "state"], what);
  if (d.claude !== null) assert.deepEqual(Object.keys(d.claude), ["path", "version", "minOk"], what);
  if ("error" in d) {
    assert.equal(d.result, "broken", `${what}: error tylko przy broken`);
    assert.deepEqual(Object.keys(d.error), ["kind", "code", "message", "path", "hint"], what);
  } else {
    assert.notEqual(d.result, "broken", `${what}: broken zawsze z error`);
  }
  if (d.expect === null) assert.equal(d.launcher, null, `${what}: bez planu — launcher null (K0-15d)`);
  assert.ok(typeof d.summary === "string" && d.summary.length > 0, what);
  assert.deepEqual(d.backups, [], what);
  for (const w of d.warnings) assert.deepEqual(Object.keys(w), ["code", "message"], what);
  assert.equal(d.restartSessions, false, what);
  assert.equal(d.codexTrustInvalidated, false, what);
  if (d.health !== null) {
    assert.deepEqual(Object.keys(d.health), ["shim", "http"], what);
    assert.deepEqual(Object.keys(d.health.shim), ["observed", "lastAt"], what);
    assert.deepEqual(Object.keys(d.health.http), ["observed", "lastAt", "unknownSids"], what);
  }
  assert.deepEqual(Object.keys(d.legacyPythonShim), ["present", "referenced"], what);
}

const codes = (d: Record<string, any>) => d.warnings.map((w: any) => w.code);

/** Bajty wszystkich plików w katalogu (bez dowiązań). */
async function snapshot(root: string): Promise<Map<string, string>> {
  const out = new Map<string, string>();
  const walk = async (dir: string) => {
    for (const e of await readdir(dir, { withFileTypes: true })) {
      const p = join(dir, e.name);
      if (e.isDirectory()) await walk(p);
      else if (e.isFile()) out.set(p, (await readFile(p)).toString("base64"));
    }
  };
  await walk(root);
  return out;
}

// ── Wyniki ────────────────────────────────────────────────────────────────────────────────

test("status results", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));

  // not-installed: nic nie zapisane, plan = install --dry-run (ta sama suma expect).
  const before = await snapshot(box.root);
  const fresh = await status(box);
  assert.equal(fresh.result, "not-installed");
  assert.equal(fresh.exitCode, 1);
  assert.equal(fresh.summary, MSG_NOT_INSTALLED);
  assert.deepEqual(fresh.files.map((f: any) => [f.target, f.status]), [["claude", "change"]]);
  assert.equal(fresh.launcher.status, "new");
  assert.deepEqual(await snapshot(box.root), before, "status niczego nie zapisuje (bez <dir>, bez blokady)");
  assert.ok(!existsSync(box.dir));
  const preview = doc(await cli(box, ["install", "--dry-run", "--json", "--node", box.node]), "preview");
  assert.equal(fresh.expect, preview.expect, "--expect equals in preview and status");

  // ok: po instalacji wszystko unchanged, nodeOk && shimOk, exit 0.
  const r = await cli(box, ["install", "--json", "--node", box.node, "--expect", fresh.expect]);
  assert.equal(r.code, 0, "zapis z expect ze statusu przechodzi (ta sama suma planu)");
  const ok = await status(box);
  assert.equal(ok.result, "ok");
  assert.equal(ok.exitCode, 0);
  assert.equal(ok.summary, "The hooks are up to date (Claude: 13).");
  assert.deepEqual(ok.files.map((f: any) => f.status), ["unchanged"]);
  assert.deepEqual(ok.launcher, { path: box.launcher, status: "unchanged", node: box.node, nodeOk: true, shim: box.shim, shimOk: true });
  assert.equal(ok.expect, doc(await cli(box, ["install", "--dry-run", "--json", "--node", box.node]), "preview2").expect,
    "--expect equals in preview, status and commit");
  assert.deepEqual(ok.warnings, []);
  assert.deepEqual(ok.health, { shim: { observed: 3, lastAt: 1761400000000 }, http: { observed: 41, lastAt: 1761400090000, unknownSids: 0 } });
  assert.deepEqual(ok.claude, CLAUDE_OK(box));
  const installed = await snapshot(box.root);
  await status(box);
  assert.deepEqual(await snapshot(box.root), installed, "status po instalacji też niczego nie zapisuje");

  // outdated: inny port (nowa tabela / port) → pliki change; inny node (przeniesiona aplikacja) → launcher change.
  const port = await status(box, ["--port", "47900"]);
  assert.equal(port.result, "outdated");
  assert.equal(port.files[0].status, "change");
  assert.match(port.summary, /^The hooks are out of date\. Claude: update 13 entries/);
  const moved = join(box.root, "Applications/Inny.app/Contents/Helpers/node");
  await mkdir(dirname(moved), { recursive: true });
  await writeFile(moved, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  const relocated = await status(box, [], {}, {});
  assert.equal(relocated.result, "ok");
  const r2 = await cli(box, ["status", "--json", "--node", moved]);
  const movedDoc = doc(r2, "moved");
  assertStatusContract(movedDoc, r2.code, "moved");
  assert.equal(movedDoc.result, "outdated");
  assert.deepEqual(movedDoc.files.map((f: any) => f.status), ["unchanged"], "pliki Claude bez zmian (Codex nie traci zatwierdzeń)");
  assert.deepEqual([movedDoc.launcher.status, movedDoc.launcher.node], ["change", moved]);
  assert.match(movedDoc.summary, /launcher: changed/);

  // broken: launcher zmieniony ręcznie.
  const launcherText = await readFile(box.launcher, "utf8");
  await appendFile(box.launcher, "# moja zmiana\n");
  const edited = await status(box);
  assert.equal(edited.result, "broken");
  assert.deepEqual([edited.error.kind, edited.error.code, edited.error.path, edited.error.hint], ["bad-structure", "launcher-edited", box.launcher, null]);
  assert.ok(edited.expect !== null && edited.launcher.status === "change", "plan policzony — install zapisze launcher od nowa");
  await writeFile(box.launcher, launcherText);
  assert.equal((await status(box)).result, "ok");

  // broken: shim z innej wersji (install nic by nie zmienił) i brak shima.
  await writeFile(box.shim, `${HOOK_SHIM}\n// inna wersja\n`);
  const mismatch = await status(box);
  assert.equal(mismatch.result, "broken");
  assert.deepEqual([mismatch.error.code, mismatch.error.path, mismatch.launcher.shimOk], ["shim-mismatch", box.shim, false]);
  await unlink(box.shim);
  const noShim = await status(box);
  assert.deepEqual([noShim.result, noShim.error.kind, noShim.error.code], ["broken", "refusal", "shim-missing"]);
  await writeFile(box.shim, HOOK_SHIM);

  // broken: uszkodzony JSON — exit 1 (nie 3), error jak w install, sygnały życia z sondy zostają.
  const good = await readFile(box.claude, "utf8");
  await writeFile(box.claude, "{nie json");
  const bad = await status(box);
  assert.equal(bad.result, "broken");
  assert.equal(bad.exitCode, 1, "status nie kończy się kodem 3");
  assert.deepEqual(bad.error, { kind: "bad-json", code: "syntax", message: `uszkodzony JSON w ${box.claude}: SyntaxError`, path: box.claude, hint: null });
  assert.deepEqual([bad.expect, bad.launcher, bad.files], [null, null, []]);
  assert.deepEqual(bad.claude, CLAUDE_OK(box));
  assert.equal(bad.server.state, "ok");
  assert.ok(bad.health !== null);
  await writeFile(box.claude, good);

  // broken: dowiązanie (odmowa symlink), drugi zestaw w settings.local.json (odmowa z hint).
  const target = join(box.root, "cel.json");
  await writeFile(target, good);
  const link = join(box.root, ".claude/link.json");
  await symlink(target, link);
  const sym = await status(box, ["--claude-settings", link]);
  assert.deepEqual([sym.result, sym.error.kind, sym.error.code], ["broken", "refusal", "symlink"]);
  const dup = await status(box, ["--claude-settings", box.local]);
  assert.deepEqual([dup.result, dup.error.kind, dup.error.code, dup.error.path], ["broken", "refusal", "duplicate-set", box.claude]);
  assert.deepEqual(dup.error.hint, ["hooks", "uninstall", "--only", "claude", "--claude-settings", box.claude], "te same przyciski co w install (D5-17)");
});

test("status: node — bez --node w instalacji deweloperskiej nodePath z settings.json; nieistniejący → broken node-missing; jawne --node musi istnieć (exit 2)", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump({}));
  // Instalacja deweloperska: dockd.cjs poza bundlem, node z nodePath.
  const devScript = join(box.root, "dev/dockd.cjs");
  const devShim = join(box.root, "dev/dock-hook.cjs");
  await mkdir(dirname(devScript), { recursive: true });
  await writeFile(devShim, HOOK_SHIM);
  const nodeA = join(box.root, "bin/node");
  await mkdir(dirname(nodeA), { recursive: true });
  await writeFile(nodeA, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  await mkdir(box.dir, { recursive: true });
  await writeFile(join(box.dir, "settings.json"), JSON.stringify({ version: 1, nodePath: nodeA }));
  const run = async (argv: string[]) => {
    let stdout = "";
    const io: HooksCliIo = { stdout: (s) => { stdout += s; }, stderr: () => undefined, env: { HOME: box.home }, cwd: box.root, script: devScript, execPath: process.execPath };
    const code = await hooksMain(argv, io, { now: () => NOW, probe: daemonProbe(box), loginVar: async () => null, managedSettings: box.managed });
    return { code, d: JSON.parse(stdout) };
  };
  assert.equal((await run(["install", "--json"])).code, 0);
  const ok = await run(["status", "--json"]);
  assert.deepEqual([ok.code, ok.d.result, ok.d.launcher.node, ok.d.launcher.shim], [0, "ok", nodeA, devShim]);
  await unlink(nodeA);
  const gone = await run(["status", "--json"]);
  assert.deepEqual([gone.code, gone.d.result, gone.d.error.kind, gone.d.error.code, gone.d.launcher.nodeOk], [1, "broken", "refusal", "node-missing", false]);
  // Jawne --node: nieistniejący albo względny → odmowa przed planem (exit 2, dokument błędu C6).
  for (const node of [join(box.root, "nie/ma/node"), "node"]) {
    const r = await run(["status", "--json", "--node", node]);
    assert.equal(r.code, 2);
    assert.deepEqual([r.d.command, r.d.result, r.d.error.kind, r.d.error.code, r.d.exitCode], ["status", "refused", "refusal", "node-missing", 2]);
  }
});

test("status: Codex — z --codex albo gdy plik Codexa ma nasze wpisy; nieczytelny bez flagi → codex-skipped, z flagą → broken", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  assert.deepEqual((await status(box)).files.map((f: any) => f.target), ["claude"], "bez pliku Codexa — sam Claude");
  await install(box, ["--codex"]);
  const auto = await status(box);
  assert.equal(auto.result, "ok");
  assert.deepEqual(auto.files.map((f: any) => [f.target, f.status]), [["codex", "unchanged"], ["claude", "unchanged"]], "Codex z naszymi wpisami dołączony bez flagi");
  assert.equal(auto.summary, "The hooks are up to date (Claude: 13, Codex: 6).");
  assert.equal(auto.expect, doc(await cli(box, ["install", "--dry-run", "--json", "--node", box.node, "--codex"]), "p").expect);
  await writeFile(box.codex, "{zepsuty");
  const skipped = await status(box);
  assert.deepEqual([skipped.result, skipped.files.map((f: any) => f.target)], ["ok", ["claude"]]);
  assert.ok(codes(skipped).includes("codex-skipped"));
  const flagged = await status(box, ["--codex"]);
  assert.deepEqual([flagged.result, flagged.error.kind, flagged.error.path], ["broken", "bad-json", box.codex]);
  // Świeża piaskownica z --codex: Codex do utworzenia → outdated dopiero, gdy Claude ma nasze wpisy.
  const fresh = await appBox(t);
  await writeFile(fresh.claude, dump({}));
  assert.equal((await status(fresh, ["--codex"])).result, "not-installed");
  await install(fresh);
  const needCodex = await status(fresh, ["--codex"]);
  assert.equal(needCodex.result, "outdated");
  assert.deepEqual(needCodex.files.map((f: any) => [f.target, f.status]), [["codex", "new"], ["claude", "unchanged"]]);
});

test("status: plik Codexa z naszymi wpisami jako dowiązanie — bez flagi codex-skipped zamiast broken, a „Napraw” kończy się wynikiem ok", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  await install(box, ["--codex"]);
  const real = join(box.root, "dotfiles-codex.json");
  await writeFile(real, await readFile(box.codex));
  await rm(box.codex);
  await symlink(real, box.codex);
  const linked = await status(box);
  assert.deepEqual([linked.result, linked.files.map((f: any) => f.target)], ["ok", ["claude"]], `${linked.result}: ${linked.summary}`);
  assert.ok(codes(linked).includes("codex-skipped"));
  // Hooki Claude zniknęły (plik nadpisany): status proponuje instalację, którą da się wykonać.
  await writeFile(box.claude, dump(USER_SETTINGS));
  const before = await status(box);
  assert.notEqual(before.result, "broken", `${before.result}: ${before.summary}`);
  await install(box);
  const after = await status(box);
  assert.deepEqual([after.result, after.files.map((f: any) => f.target)], ["ok", ["claude"]], "po naprawie nic do naprawy, bez pętli");
  assert.ok(codes(after).includes("codex-skipped"));
  assert.equal((await status(box, ["--codex"])).result, "broken", "z --codex odmowa jak dotąd");
});

/** Launcher zapisany przez poprzednie wydanie (tekst zamrożony): po aktualizacji aplikacji zostaje na dysku. */
const previousLauncher = (node: string, shim: string) => [
  "#!/bin/sh",
  "# moduleONE: launcher hooków tablicy. Zapisany przez `dockd hooks install` — nie edytuj.",
  `N=${node}`,
  `S=${shim}`,
  `[ -x "$N" ] && [ -r "$S" ] || exit 0`,
  "unset NODE_OPTIONS NODE_PATH NODE_USE_ENV_PROXY HTTP_PROXY HTTPS_PROXY http_proxy https_proxy",
  `{ MC_HOOK_PPID=$PPID "$N" "$S" "$@"; } >/dev/null 2>&1`,
  "exit 0",
  "",
].join("\n");

test("status po aktualizacji z poprzedniego wydania: launcher nie jest „edytowany ręcznie”; sam Claude Code = ok bez zmian, stary wpis Codexa = outdated, install naprawia", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  await install(box);
  await writeFile(box.launcher, previousLauncher(box.node, box.shim), { mode: 0o600 });
  const claudeOnly = await status(box);
  assert.equal(claudeOnly.result, "ok", "instalacja tylko z Claude Code: ten sam stan po aktualizacji");
  assert.equal(claudeOnly.launcher.status, "unchanged");
  assert.equal(claudeOnly.error, undefined);
  assert.equal(await readFile(box.launcher, "utf8"), previousLauncher(box.node, box.shim), "status niczego nie przepisuje");

  // Codex podłączony w poprzednim wydaniu: PermissionRequest jako obserwacja (async), bez wpisu czekającego.
  await install(box, ["--codex"]);
  const codex = JSON.parse(await readFile(box.codex, "utf8"));
  const entry = codex.hooks.PermissionRequest[0].hooks[0];
  codex.hooks.PermissionRequest[0].hooks[0] = { type: "command", command: entry.command.replace(/ --wait.*$/, ""), timeout: 5, async: true };
  await writeFile(box.codex, dump(codex));
  await writeFile(box.launcher, previousLauncher(box.node, box.shim), { mode: 0o600 });
  const old = await status(box);
  assert.equal(old.result, "outdated", "stary wpis Codexa to karta „Update hooks”, nie błąd");
  assert.equal(old.launcher.status, "unchanged");
  assert.deepEqual(old.files.map((f: any) => [f.target, f.status]), [["codex", "change"], ["claude", "unchanged"]]);
  await install(box, ["--codex"]);
  const fixed = await status(box);
  assert.equal(fixed.result, "ok");
  assert.equal(await readFile(box.launcher, "utf8"), previousLauncher(box.node, box.shim), "install nie zmienia launchera");
});

// ── Ostrzeżenia ───────────────────────────────────────────────────────────────────────────

test("status warnings", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));

  // daemon-down zamiast server-none; health i claude null.
  const down = await status(box, [], { probe: NO_DAEMON });
  assert.deepEqual(codes(down), ["daemon-down"]);
  assert.deepEqual([down.health, down.claude, down.server.state, down.server.ok], [null, null, "none", false]);
  // stary serwer na porcie (bez tras /hook/*) — ostrzeżenie z notatką IH, bez claude-missing.
  const old = await status(box, [], { probe: async () => ({ state: "old", hooks: null, claude: null }) });
  assert.deepEqual(codes(old), ["server-old"]);

  // shim-silent tylko przy zainstalowanych hookach.
  const silent = daemonProbe(box, { hooks: { observed: 5, shim: { observed: 0, lastAt: null }, http: { observed: 5, lastAt: 1, unknownSids: 2 } } });
  assert.ok(!codes(await status(box, [], { probe: silent })).includes("shim-silent"), "bez hooków nie ma czego alarmować");
  await install(box);
  const alarm = await status(box, [], { probe: silent });
  assert.equal(alarm.result, "ok", "ostrzeżenia nie zmieniają wyniku");
  assert.deepEqual(codes(alarm), ["shim-silent"]);
  assert.match(alarm.warnings[0].message, /SessionStart from the launcher does not arrive/);
  const alive = daemonProbe(box, { hooks: { shim: { observed: 1, lastAt: 1 }, http: { observed: 5, lastAt: 1, unknownSids: 2 } } });
  assert.deepEqual(codes(await status(box, [], { probe: alive })), []);
  const noCounters = await status(box, [], { probe: daemonProbe(box, { hooks: { observed: 1 } }) });
  assert.deepEqual([noCounters.health, codes(noCounters)], [null, []], "serwer bez liczników kanałów (stary kod) → health null");

  // claude-missing (demon odpowiada, binarki nie ma albo bins.claude = null), claude-too-old; claude null (tryb embedded) → nic.
  assert.deepEqual(codes(await status(box, [], { probe: daemonProbe(box, { claude: { path: null, version: null, minOk: null } }) })), ["claude-missing"]);
  const tooOld = await status(box, [], { probe: daemonProbe(box, { claude: { path: "/x/claude", version: "2.1.290", minOk: false } }) });
  assert.deepEqual(codes(tooOld), ["claude-too-old"]);
  assert.match(tooOld.warnings[0].message, /2\.1\.290 .*2\.1\.303.*claude update/);
  assert.deepEqual(codes(await status(box, [], { probe: daemonProbe(box, { claude: null }) })), []);
  assert.deepEqual(codes(await status(box, [], { probe: daemonProbe(box, { claude: { path: "/x/claude", version: null, minOk: null } }) })), [],
    "wersja jeszcze nieznana — bez ostrzeżenia");

  // disable-all-hooks (settings.json albo settings.local.json), managed-hooks-policy (H-7).
  await writeFile(box.local, dump({ disableAllHooks: true }));
  assert.deepEqual(codes(await status(box)), ["disable-all-hooks"]);
  await unlink(box.local);
  for (const [policy, expected] of [[{ allowManagedHooksOnly: true }, ["managed-hooks-policy"]], [{ disableAllHooks: true }, ["managed-hooks-policy"]],
    [{ allowManagedHooksOnly: false }, []], ["{zły", []]] as const) {
    await writeFile(box.managed, typeof policy === "string" ? policy : dump(policy));
    assert.deepEqual(codes(await status(box)), expected, JSON.stringify(policy));
  }
  await unlink(box.managed);
  assert.equal(MANAGED_SETTINGS_PATH, "/Library/Application Support/ClaudeCode/managed-settings.json");

  // claude-config-dir: z powłoki logowania (jedno odczytanie), z env (bez powłoki), zgodny katalog → nic.
  const calls: string[] = [];
  const loginVar = async (name: string) => { calls.push(name); return "/z/powloki"; };
  const viaLogin = await status(box, [], { loginVar });
  assert.deepEqual(calls, ["CLAUDE_CONFIG_DIR"]);
  assert.deepEqual(codes(viaLogin), ["claude-config-dir"]);
  assert.match(viaLogin.warnings[0].message, /\/z\/powloki/);
  calls.length = 0;
  assert.deepEqual(codes(await status(box, [], { loginVar }, { CLAUDE_CONFIG_DIR: dirname(box.claude) })), []);
  assert.deepEqual(calls, [], "zmienna w env — powłoki nie pytamy");
  assert.deepEqual(codes(await status(box, [], { loginVar: async () => { throw new Error("powłoka"); } })), [], "porażka powłoki = brak ostrzeżenia");

  // legacy-python-shim: instalacja Pythonem po S0 (SessionStart przez dock-hook.py) → outdated + ostrzeżenie.
  const pyShim = join(box.dir, "dock-hook.py");
  await writeFile(pyShim, "# stary shim\n");
  const plain = await status(box);
  assert.deepEqual([plain.legacyPythonShim, codes(plain)], [{ present: true, referenced: false }, []], "stary plik nieużywany = bez ostrzeżenia");
  await pythonSessionStart(box);
  const legacy = await status(box);
  assert.equal(legacy.result, "outdated");
  assert.deepEqual(legacy.files[0].changes.replaced, ["SessionStart"]);
  assert.deepEqual(legacy.legacyPythonShim, { present: true, referenced: true });
  assert.deepEqual(codes(legacy), ["legacy-python-shim"]);
  await install(box);
  const migrated = await status(box);
  assert.deepEqual([migrated.result, migrated.legacyPythonShim, codes(migrated)], ["ok", { present: true, referenced: false }, []]);
});

/** Stan B z §7.1: wpis `SessionStart` jak po instalacji Pythonem (`<python> <dir>/dock-hook.py`), reszta bajt w bajt. */
async function pythonSessionStart(box: AppBox): Promise<void> {
  const data = JSON.parse(await readFile(box.claude, "utf8"));
  for (const group of data.hooks.SessionStart) {
    for (const h of group.hooks) {
      if (typeof h.command === "string" && h.command.startsWith("MC_DOCK=2 ")) {
        h.command = `MC_DOCK=2 /usr/local/bin/python ${join(box.dir, "dock-hook.py")} --observe --agent claude --port ${DEFAULT_PORT}`;
      }
    }
  }
  await writeFile(box.claude, dump(data));
}

test("status: tekst dla człowieka (stan, launcher, serwer, claude, liczniki; ostrzeżenia na stderr)", async (t) => {
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  const fresh = await cli(box, ["status", "--node", box.node], { probe: NO_DAEMON }, { MC_DOCK_LANG: "pl" });
  assert.equal(fresh.code, 1);
  assert.ok(fresh.stdout.startsWith(`hooki: niezainstalowane\n=== ${box.claude} (zmiana)\nlauncher: ${box.launcher} (nowy) node ${box.node} shim ${box.shim}\n`));
  assert.match(fresh.stdout, /\nclaude: nieznany \(demon nie podał\)\n/);
  assert.match(fresh.stdout, /\nzdarzenia: brak danych/);
  assert.ok(fresh.stdout.endsWith("Hooki tablicy nie są zainstalowane.\n"));
  assert.match(fresh.stderr, /^ostrzeżenie: demon tablicy nie odpowiada na porcie 47823/);
  await install(box);
  const ok = await cli(box, ["status", "--node", box.node]);
  assert.equal(ok.code, 0);
  assert.equal(ok.stderr, "");
  assert.match(ok.stdout, /^hooki: aktualne\n/);
  assert.ok(ok.stdout.includes(`claude: ${CLAUDE_OK(box).path} 2.1.310\n`));
  assert.ok(ok.stdout.includes("zdarzenia od startu demona: shim 3, http 41 (nowe sesje tylko przez http: 0)\n"));
  const usage = await cli(box, ["status", "--dry-run"]);
  assert.equal(usage.code, 2);
  assert.match(usage.stderr, /^dockd hooks: flaga --dry-run nie dotyczy polecenia status\n/);
});

test("hooksStatus, healthOf, referencesPath: jednostki", async (t) => {
  assert.equal(healthOf(null), null);
  assert.equal(healthOf({ observed: 1 }), null);
  assert.deepEqual(healthOf({ shim: { observed: -1, lastAt: "x" }, http: { observed: 2.5, lastAt: 7, unknownSids: 3 } }),
    { shim: { observed: 0, lastAt: null }, http: { observed: 0, lastAt: 7, unknownSids: 3 } }, "złe typy → 0/null");
  const legacy = "/Users/x/.modular-context/dock/dock-hook.py";
  const data = { hooks: { SessionStart: [{ hooks: [{ type: "command", command: `MC_DOCK=2 '/opt/py 3/python' ${legacy} --observe` }] }] } };
  assert.equal(referencesPath(data, legacy), true);
  assert.equal(referencesPath(data, "/inny/dock-hook.py"), false);
  assert.equal(referencesPath({ hooks: { X: [{ hooks: [{ type: "http", url: legacy }] }] } }, legacy), false, "tylko polecenia");
  assert.equal(referencesPath({ hooks: { X: [{ hooks: [{ type: "command", command: `x '${legacy}` }] }] } }, legacy), true, "niedomknięty cudzysłów → podciąg");
  // Bez warstwy CLI: ten sam raport, dokument i tekst bez treści plików.
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  const report = await hooksStatus({
    claudeSettings: box.claude, claudeLocalSettings: box.local, codexHooks: box.codex, clientDir: box.dir, port: 47901,
    node: box.node, shim: box.shim, home: box.home, cwd: box.root, env: {},
  }, { probe: NO_DAEMON, managedSettings: box.managed }, classifyHooksError);
  assert.equal(report.result, "not-installed");
  const d = statusJsonDocument(report);
  assertStatusContract(d as unknown as Record<string, any>, 1, "jednostka");
  assert.equal(d.server.url, "http://127.0.0.1:47901");
  const text = JSON.stringify(d) + renderStatusText(report).stdout;
  for (const secret of ["opus", "Bash(git status)", "FOO", "echo done"]) assert.ok(!text.includes(secret), `bez treści pliku: ${secret}`);
});

// ── Pliki wzorcowe (D5-27) ────────────────────────────────────────────────────────────────

type Scenario = { name: string; box: AppBox; result: CliResult };

/** Cztery wyniki §2.6 w kolejności życia aplikacji: brak → instalacja → aktualne → stara instalacja Pythonem;
 *  `broken` = drugi zestaw w `settings.local.json` przy niedziałającym demonie. */
async function scenarios(t: TestContext): Promise<Scenario[]> {
  const out: Scenario[] = [];
  const box = await appBox(t);
  await writeFile(box.claude, dump(USER_SETTINGS));
  out.push({ name: "status-not-installed", box, result: await cli(box, ["status", "--json", "--node", box.node]) });
  await install(box);
  out.push({ name: "status-ok", box, result: await cli(box, ["status", "--json", "--node", box.node]) });

  const py = await appBox(t);
  await writeFile(py.claude, dump(USER_SETTINGS));
  await install(py);
  await writeFile(join(py.dir, "dock-hook.py"), "# stary shim\n");
  await pythonSessionStart(py);
  out.push({ name: "status-outdated", box: py, result: await cli(py, ["status", "--json", "--node", py.node]) });

  const dup = await appBox(t);
  await writeFile(dup.claude, dump(USER_SETTINGS));
  assert.equal((await cli(dup, ["install", "--json", "--node", dup.node, "--claude-settings", dup.local])).code, 0);
  out.push({ name: "status-broken", box: dup, result: await cli(dup, ["status", "--json", "--node", dup.node], { probe: NO_DAEMON }) });
  return out;
}

const FIXTURE_NAMES = ["status-ok", "status-outdated", "status-not-installed", "status-broken"];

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

const maskSums = (text: string) => text.replace(/"[0-9a-f]{64}"/g, "\"<sha256>\"");

test("fixtures", async (t) => {
  const root = process.env.MC_DAEMON_ROOT;
  if (!root) return t.skip("brak MC_DAEMON_ROOT (uruchom przez npm run test)");
  const dir = join(root, "src/hooks/fixtures");
  const update = process.env.MC_UPDATE_FIXTURES === "1";
  const all = await scenarios(t);
  assert.deepEqual(all.map((s) => s.name).sort(), [...FIXTURE_NAMES].sort());
  const by = new Map<string, Record<string, any>>();
  for (const s of all) {
    const text = await normalize(s.result.stdout, s.box);
    const parsed = JSON.parse(text);
    assertStatusContract(parsed, s.result.code, s.name);
    by.set(s.name, parsed);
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
  // Każdy plik pokazuje inny wynik i inne pola, które czyta DaemonJSON (WP2-06).
  assert.deepEqual(FIXTURE_NAMES.map((n) => [n, by.get(n)!.result, by.get(n)!.exitCode]),
    [["status-ok", "ok", 0], ["status-outdated", "outdated", 1], ["status-not-installed", "not-installed", 1], ["status-broken", "broken", 1]]);
  assert.deepEqual(codes(by.get("status-outdated")!), ["legacy-python-shim"]);
  assert.deepEqual(codes(by.get("status-broken")!), ["daemon-down"]);
  assert.deepEqual(by.get("status-broken")!.error.hint, ["hooks", "uninstall", "--only", "claude", "--claude-settings", "/HOME/.claude/settings.local.json"]);
  assert.equal(by.get("status-ok")!.launcher.node, "/HOME/Applications/moduleONE.app/Contents/Helpers/node");
  const present = (await readdir(dir)).filter((f) => /^status-.*\.json$/.test(f)).map((f) => f.slice(0, -5)).sort();
  assert.deepEqual(present, [...FIXTURE_NAMES].sort(), "w fixtures/ tylko pliki status-* z listy (bez osieroconych)");
});

// ── E2E przez MC_DOCKD_BUNDLE ─────────────────────────────────────────────────────────────

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const noBundle = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;
const OWNER_PORT = 47823;
const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

function runBundle(args: string[], env: Record<string, string>, stdin?: string): Promise<CliResult> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [BUNDLE as string, ...args], { cwd: env.HOME, env, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8").on("data", (c: string) => { stdout += c; });
    child.stderr.setEncoding("utf8").on("data", (c: string) => { stderr += c; });
    child.on("error", reject);
    child.on("close", (code) => resolve({ code: code ?? -1, stdout, stderr }));
    child.stdin.end(stdin ?? "");
  });
}

function portBusy(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    execFile("lsof", ["-nP", "-t", `-iTCP:${port}`], { timeout: 5000 }, (err, stdout) => resolve(!err && String(stdout).trim() !== ""));
  });
}

/** Wolny port (K0-37a): `listen(0)`, potem kontrola `lsof`; nigdy port właściciela. */
async function freePort(): Promise<number> {
  for (let attempt = 0; attempt < 20; attempt++) {
    const s = createServer();
    await new Promise<void>((r) => s.listen(0, "127.0.0.1", () => r()));
    const port = (s.address() as { port: number }).port;
    await new Promise<void>((r) => s.close(() => r()));
    if (port !== OWNER_PORT && !(await portBusy(port))) return port;
  }
  return assert.fail("brak wolnego portu po 20 próbach");
}

async function until<T>(check: () => T | Promise<T>, ms: number, what: string): Promise<T> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await check();
    if (v) return v;
    if (Date.now() > end) return assert.fail(`${what}: nie spełniony w ${ms} ms`);
    await sleep(50);
  }
}

test("E2E: test akceptacyjny WP1 — status → not-installed (kod 1, bez nowych plików); install → status ok; uninstall", { skip: noBundle, timeout: 60_000 }, async (t) => {
  const H = await mkdtemp(join(tmpdir(), "mc-status-e2e-"));
  t.after(() => rm(H, { recursive: true, force: true }));
  const port = await freePort();
  const env = { HOME: H, PATH: process.env.PATH ?? "/usr/bin:/bin" };
  const F = ["--claude-settings", join(H, "s.json"), "--client-dir", join(H, "d"), "--port", String(port)];
  const st = await runBundle(["hooks", "status", "--json", ...F], env);
  assert.equal(st.code, 1, st.stderr);
  const d = doc(st, "e2e status");
  assertStatusContract(d, st.code, "e2e status");
  assert.equal(d.result, "not-installed");
  assert.deepEqual(codes(d), ["daemon-down"]);
  assert.deepEqual(await readdir(H), [], "w $H brak nowych plików");

  const preview = doc(await runBundle(["hooks", "install", "--dry-run", "--json", ...F], env), "e2e preview");
  assert.equal(preview.expect, d.expect, "expect ze statusu == z podglądu (ten sam plan)");
  const inst = await runBundle(["hooks", "install", "--json", "--expect", preview.expect, ...F], env);
  assert.equal(inst.code, 0, inst.stdout);
  assert.equal(doc(inst, "e2e install").result, "installed");
  const after = await runBundle(["hooks", "status", "--json", ...F], env);
  const ok = doc(after, "e2e ok");
  assertStatusContract(ok, after.code, "e2e ok");
  assert.deepEqual([after.code, ok.result, ok.launcher.shimOk, ok.launcher.nodeOk], [0, "ok", true, true], "dock-hook.cjs obok bundla == shim osadzony");
  const text = await runBundle(["hooks", "status", ...F], env);
  assert.equal(text.code, 0);
  assert.match(text.stdout, /^hooki: aktualne\n/);
  const un = await runBundle(["hooks", "uninstall", "--json", ...F], env);
  assert.equal(doc(un, "e2e uninstall").result, "uninstalled");
  assert.ok(!existsSync(join(H, "s.json")), "s.json wraca do stanu sprzed (brak pliku)");
  assert.equal(doc(await runBundle(["hooks", "status", "--json", ...F], env), "e2e po").result, "not-installed");
});

test("E2E z demonem: claude --version przez demona (atrapa w bins.claude), launcher → shim → hooks.shim, http → unknownSids → shim-silent, CLAUDE_CONFIG_DIR z .zprofile",
  { skip: noBundle, timeout: 90_000 }, async (t) => {
  const H = await mkdtemp(join(tmpdir(), "mc-status-daemon-"));
  t.after(() => rm(H, { recursive: true, force: true }));
  const dir = join(H, "d");
  await mkdir(dir, { recursive: true, mode: 0o700 });
  // Atrapa `claude`: odpowiada tylko na --version (feed `claude agents` i reszta → kod 1).
  const fakeClaude = join(H, "bin/claude");
  await mkdir(dirname(fakeClaude), { recursive: true });
  await writeFile(fakeClaude, `#!/bin/sh\n[ "$1" = "--version" ] && { echo "2.1.310 (Claude Code)"; exit 0; }\nexit 1\n`);
  await chmod(fakeClaude, 0o755);
  await writeFile(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: fakeClaude } }));
  const port = await freePort();
  const daemonEnv = { PATH: process.env.PATH ?? "/usr/bin:/bin", HOME: H, MC_DOCK_DIR: dir, MC_DOCK_PORT: String(port),
    MC_DOCK_SYNC_TRIPWIRE: "1", MC_DOCK_NOTIFY: "0", MC_DOCK_OFFLINE: "1", LANG: "en_US.UTF-8" };
  const daemon = spawn(process.execPath, [BUNDLE as string, "run"], { env: daemonEnv, stdio: ["ignore", "ignore", "ignore"] });
  const exited = new Promise<number | null>((r) => daemon.on("exit", (code) => r(code)));
  t.after(() => { if (daemon.exitCode === null) daemon.kill("SIGKILL"); });
  const health = async (): Promise<any> => {
    try { const r = await fetch(`http://127.0.0.1:${port}/api/health`); return r.ok ? await r.json() : null; } catch { return null; }
  };
  const h0 = await until(async () => { const h = await health(); return h?.claude?.version ? h : null; }, 20_000, "/api/health.claude.version");
  assert.deepEqual(h0.claude, { path: fakeClaude, version: "2.1.310", minOk: true }, "wersja Claude Code z demona (K0-15)");
  assert.deepEqual(h0.hooks.shim, { observed: 0, lastAt: null });

  const cliEnv = { HOME: H, PATH: process.env.PATH ?? "/usr/bin:/bin" };
  const F = ["--claude-settings", join(H, ".claude/settings.json"), "--claude-local-settings", join(H, ".claude/settings.local.json"),
    "--codex-hooks", join(H, ".codex/hooks.json"), "--client-dir", dir, "--port", String(port), "--node", process.execPath];
  const fresh = doc(await runBundle(["hooks", "status", "--json", ...F], cliEnv), "status przed");
  assert.deepEqual([fresh.result, fresh.server.state, fresh.claude], ["not-installed", "ok", { path: fakeClaude, version: "2.1.310", minOk: true }]);
  assert.deepEqual(fresh.health, { shim: { observed: 0, lastAt: null }, http: { observed: 0, lastAt: null, unknownSids: 0 } });
  assert.equal((await runBundle(["hooks", "install", "--json", ...F], cliEnv)).code, 0);

  // Sesja, której demon nie zna, przychodzi tylko przez http → unknownSids → shim-silent.
  const http = await fetch(`http://127.0.0.1:${port}/hook/observe`, { method: "POST", headers: { "Content-Type": "application/json", "X-MC-Dock": "1" },
    body: JSON.stringify({ session_id: "11111111-2222-4333-8444-555555555555", hook_event_name: "UserPromptSubmit", prompt: "x", cwd: H }) });
  assert.equal(http.status, 200);
  await until(async () => (await health())?.hooks.http.unknownSids === 1, 5000, "unknownSids");
  const silent = doc(await runBundle(["hooks", "status", "--json", ...F], cliEnv), "status shim-silent");
  assert.equal(silent.result, "ok");
  assert.ok(codes(silent).includes("shim-silent"), JSON.stringify(silent.warnings));

  // Prawdziwy launcher → node → shim Node → POST /hook/observe → hooks.shim.
  const launched = await new Promise<number | null>((resolve) => {
    const c = spawn("/bin/sh", [join(dir, "dock-hook.sh"), "--observe", "--agent", "claude", "--port", String(port)],
      { env: { PATH: cliEnv.PATH, HOME: H, TERM_PROGRAM: "Apple_Terminal" }, stdio: ["pipe", "ignore", "ignore"] });
    c.on("exit", (code) => resolve(code));
    c.stdin.end(JSON.stringify({ session_id: "66666666-7777-4888-8999-000000000000", hook_event_name: "SessionStart", source: "startup", cwd: H, transcript_path: "/t.jsonl" }));
  });
  assert.equal(launched, 0, "launcher zawsze kończy się kodem 0");
  await until(async () => (await health())?.hooks.shim.observed === 1, 5000, "hooks.shim.observed");
  const alive = doc(await runBundle(["hooks", "status", "--json", ...F], cliEnv), "status po shimie");
  assert.equal(alive.health.shim.observed, 1);
  assert.ok(!codes(alive).includes("shim-silent"));

  // CLAUDE_CONFIG_DIR z powłoki logowania (prawdziwy /bin/zsh -lc z HOME piaskownicy).
  if (existsSync("/bin/zsh")) {
    await writeFile(join(H, ".zprofile"), `export CLAUDE_CONFIG_DIR="${join(H, "inny-claude")}"\n`);
    const cfg = doc(await runBundle(["hooks", "status", "--json", ...F], cliEnv), "status claude-config-dir");
    const w = cfg.warnings.find((x: any) => x.code === "claude-config-dir");
    assert.ok(w && w.message.includes(join(H, "inny-claude")), JSON.stringify(cfg.warnings));
    const withEnv = doc(await runBundle(["hooks", "status", "--json", ...F], { ...cliEnv, CLAUDE_CONFIG_DIR: join(H, ".claude") }), "status env");
    assert.ok(!codes(withEnv).includes("claude-config-dir"), "zmienna w env procesu wygrywa z profilem");
  }

  daemon.kill("SIGTERM");
  assert.equal(await exited, 0);
});
