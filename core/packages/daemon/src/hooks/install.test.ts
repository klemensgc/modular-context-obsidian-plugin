/** Testy instalatora hooków (WP1-C5, spec D5 v2 §11.1–§11.2): przypadki z `hooks/test-install-dock-hooks.py`
 *  w tej samej kolejności (nazwy z tabeli §11.1), wołane w procesie przez `runHooks` na piaskownicy (katalog
 *  tymczasowy; każda ścieżka podana opcją, `HOME` i `cwd` w piaskownicy, sonda serwera podmieniona — poza
 *  „server preflight”, który stawia prawdziwe serwery `node:http`). Kody wyjścia liczy `attempt()` tak jak
 *  `cli.ts` (§2.2): odmowa 2, zły JSON/struktura 3, wyścig/blokada/błąd I/O 1. Teksty dla człowieka (`=== …`,
 *  linia `launcher:`, „Zatwierdź: dockd hooks install”) i `resolveHookNode` (przypadek 19) sprawdza WP1-C6;
 *  `isOurs recognition` (przypadek 23) jest w `plan.test.ts`. Bez Pythona (test różnicowy to WP1-C11). */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { chmod, lstat, mkdir, mkdtemp, readFile, readdir, rm, stat, symlink, unlink, utimes, writeFile } from "node:fs/promises";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { withHooksLock, HooksLockedError, parseHooksLock } from "./hooks-lock";
import {
  HooksRaceError, HooksRefusal, HooksStructureError, absolutePath, backupLabel, backupStamp, childPath, otherClaudeFiles, probeServer,
  readState, runHooks, serializeState, uninstallHint, type HooksDeps, type HooksOptions, type HooksReport, type ServerProbe,
} from "./install";
import { launcherScript } from "./launcher";
import { countOursCurrent, createdRecords, isOurs, planFile, serialize, type JsonObject } from "./plan";
import HOOK_SHIM from "./shim-text";
import { CLAUDE_TABLE, claudeGroups, codexGroups, hookSpec, type InstallGroup } from "./table";

const PORT = 47897;
const HEADERS = { "X-MC-Dock": "1", "X-MC-Dock-Install": "2", "X-MC-Terminal": "$MC_TERMINAL_ID",
  "X-MC-Term-Session": "$TERM_SESSION_ID", "X-MC-Term-Program": "$TERM_PROGRAM" };
const ENV_VARS = ["MC_TERMINAL_ID", "TERM_SESSION_ID", "TERM_PROGRAM"];
const OBSERVE = ["UserPromptSubmit", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"];
const LEGACY = "MC_DESK_BOARD=1 /opt/homebrew/opt/python@3.14/bin/python /Users/x/.modular-context/dock/dock-hook.py --port 47823";
const SAFE_PATH = /^[A-Za-z0-9_@%+=:,./-]+$/;

// ── Wzorce (zbudowane w teście, niezależnie od table.ts) ─────────────────────────────────

type Pair = [string, JsonObject];

function expectedClaude(port: number, client: string): Pair[] {
  const http = (route: string, timeout: number) => ({ type: "http", url: `http://127.0.0.1:${port}/hook/${route}`, timeout,
    headers: { ...HEADERS }, allowedEnvVars: [...ENV_VARS] });
  const command = `MC_DOCK=2 /bin/sh ${client}/dock-hook.sh --observe --agent claude --port ${port}`;
  const out: Pair[] = [
    ["PermissionRequest", { matcher: "*", hooks: [http("decide", 620)] }],
    ["SessionStart", { matcher: "startup|resume|clear|compact|fork", hooks: [{ type: "command", command, async: true, timeout: 5 }] }],
  ];
  for (const event of OBSERVE) out.push([event, { hooks: [http("observe", 5)] }]);
  out.push(["SessionEnd", { hooks: [http("observe", 1)] }]);
  out.push(["Notification", { matcher: "permission_prompt|idle_prompt|agent_needs_input|agent_completed", hooks: [http("observe", 5)] }]);
  for (const event of ["PostToolUse", "PostToolUseFailure"]) out.push([event, { matcher: "*", hooks: [http("observe-lite", 5)] }]);
  return out;
}

const legacyGroup = (matcher: string) => ({ matcher, hooks: [{ type: "command", command: LEGACY, timeout: 620 }] });

/** Stare wpisy + cudze hooki (grupa mieszana stary+obcy, obce Stop i PreToolUse:Write, inne klucze). */
function foreignFixture(): JsonObject {
  return {
    model: "sonnet",
    permissions: { ask: ["Bash"] },
    hooks: {
      Stop: [{ hooks: [{ type: "command", command: "obcy-stop" }] }],
      PreToolUse: [
        { matcher: "Write", hooks: [{ type: "command", command: "obcy-guard" }] },
        { matcher: "AskUserQuestion|ExitPlanMode", hooks: [
          { type: "command", command: "obcy-ask", timeout: 3 },
          { type: "command", command: LEGACY, timeout: 620 }] },
      ],
      PermissionRequest: [legacyGroup("*")],
    },
    env: { FOO: "1" },
  };
}

/** `foreignFixture` bez starych wpisów — stan, do którego wraca odinstalowanie. */
function foreignCleaned(): JsonObject {
  const data = foreignFixture() as { hooks: Record<string, Array<{ hooks: unknown[] }>> } & JsonObject;
  data.hooks.PreToolUse[1].hooks = [{ type: "command", command: "obcy-ask", timeout: 3 }];
  delete data.hooks.PermissionRequest;
  return data;
}

const dump = (data: unknown) => Buffer.from(`${JSON.stringify(data, null, 2)}\n`, "utf8");
const json = (v: unknown) => JSON.stringify(v);

// ── Piaskownica ───────────────────────────────────────────────────────────────────────────

interface Box {
  root: string; claude: string; local: string; codex: string; client: string;
  launcher: string; state: string; lock: string; node: string; shim: string; home: string;
}

async function sandbox(t: TestContext): Promise<Box> {
  const root = await mkdtemp(join(tmpdir(), "mc-install-test-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.match(root, SAFE_PATH, "ścieżka piaskownicy bez znaków wymagających cytowania (wzorce w teście)");
  await mkdir(join(root, "claude"));
  await mkdir(join(root, "app"));
  const shim = join(root, "app/dock-hook.cjs");
  await writeFile(shim, HOOK_SHIM);
  const client = join(root, "client");
  return {
    root, claude: join(root, "claude/settings.json"), local: join(root, "claude/settings.local.json"),
    codex: join(root, "codex/hooks.json"), client, launcher: join(client, "dock-hook.sh"),
    state: join(client, "install-state.json"), lock: join(client, "hooks.lock"),
    node: process.execPath, shim, home: join(root, "home"),
  };
}

const NO_SERVER = async (): Promise<ServerProbe> => ({ state: "none", hooks: null, claude: null });

type RunExtra = Partial<HooksOptions> & { install?: boolean; uninstall?: boolean; preview?: boolean; claude?: string; local?: string };

function options(box: Box, extra: RunExtra = {}): HooksOptions {
  const { install, uninstall, preview, claude, local, ...rest } = extra;
  return {
    command: uninstall ? "uninstall" : "install",
    // Jak IH: bez --install/--uninstall = podgląd; --preview wygrywa.
    dryRun: preview === true || (!install && !uninstall),
    claudeSettings: claude ?? box.claude, claudeLocalSettings: local ?? box.local, codexHooks: box.codex,
    clientDir: box.client, port: PORT, node: box.node, shim: box.shim, cwd: box.root, home: box.home, env: {},
    // Port 1:1 z testów Pythona: zdania po polsku (`lang: "pl"`); wariant angielski (domyślny) — testy „EN” niżej.
    lang: "pl",
    ...rest,
  };
}

interface Attempt { code: number; report: HooksReport | null; error: unknown }

/** Wynik jak proces CLI (§2.2): 0 raport, 2 odmowa, 3 zły JSON/struktura, 1 wyścig/blokada/I/O. */
async function attempt(p: Promise<HooksReport>): Promise<Attempt> {
  try {
    return { code: 0, report: await p, error: null };
  } catch (e) {
    if (e instanceof HooksRefusal) return { code: 2, report: null, error: e };
    if (e instanceof HooksStructureError) return { code: 3, report: null, error: e };
    if (e instanceof HooksRaceError || e instanceof HooksLockedError) return { code: 1, report: null, error: e };
    if (typeof (e as NodeJS.ErrnoException)?.code === "string") return { code: 1, report: null, error: e };
    throw e;
  }
}

const run = (box: Box, extra: RunExtra = {}, deps: HooksDeps = {}) => attempt(runHooks(options(box, extra), { probe: NO_SERVER, ...deps }));

function ok(r: Attempt): HooksReport {
  assert.equal(r.code, 0, r.error instanceof Error ? `${r.error.name}: ${r.error.message}` : String(r.error));
  return r.report as HooksReport;
}

const message = (r: Attempt) => (r.error instanceof Error ? r.error.message : "");
const readJsonFile = async (p: string) => JSON.parse(await readFile(p, "utf8"));
const mode = async (p: string) => (await stat(p)).mode & 0o777;
const fileExists = async (p: string) => { try { await lstat(p); return true; } catch { return false; } };

async function walk(dir: string, out: string[] = []): Promise<string[]> {
  for (const e of await readdir(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) await walk(p, out);
    else out.push(p);
  }
  return out;
}

/** Wszystkie pliki piaskownicy (ścieżka → bajty) — do „nic nie zapisano”. */
async function snapshot(box: Box): Promise<Map<string, string>> {
  const out = new Map<string, string>();
  for (const p of (await walk(box.root)).sort()) {
    out.set(p, (await lstat(p)).isSymbolicLink() ? `->link` : (await readFile(p)).toString("base64"));
  }
  return out;
}

/** Kopie `*.bak` (bez plików `.bak.path`). */
async function backups(box: Box): Promise<string[]> {
  const dir = join(box.client, "backups");
  if (!(await fileExists(dir))) return [];
  return (await readdir(dir)).filter((n) => n.endsWith(".bak")).sort().map((n) => join(dir, n));
}

const filesIn = async (dir: string) => ((await fileExists(dir)) ? walk(dir) : []);
const claudeFile = (r: HooksReport) => r.files.find((f) => f.target === "claude")!;
const codexFile = (r: HooksReport) => r.files.find((f) => f.target === "codex");
const diffLines = (diff: string | null, sign: "-" | "+") =>
  (diff ?? "").split("\n").filter((l) => l.startsWith(sign) && !l.startsWith(`${sign}${sign}${sign} `));

// ── 1–23: przypadki z test-install-dock-hooks.py (ta sama kolejność) ─────────────────────

test("clean file gets full table", async (t) => {
  const box = await sandbox(t);
  const report = ok(await run(box, { install: true }));
  assert.equal(report.result, "installed");
  const data = await readJsonFile(box.claude);
  const expected = expectedClaude(PORT, box.client);
  assert.deepEqual(Object.keys(data.hooks), expected.map(([event]) => event));
  for (const [event, group] of expected) assert.equal(json(data.hooks[event]), json([group]), event); // także kolejność kluczy
  assert.equal(data.hooks.SessionEnd[0].hooks[0].timeout, 1);
  assert.ok(data.hooks.PostToolUse[0].hooks[0].url.endsWith("/hook/observe-lite"));
  assert.equal(Object.values(data.hooks as Record<string, Array<{ hooks: unknown[] }>>).reduce((n, g) => n + g[0].hooks.length, 0), 13);
  assert.ok(!("PreToolUse" in data.hooks), "pytania i plany idą przez PermissionRequest");
  // Wymaganie D2: UserPromptSubmit to wpis http observe (historia rutyn), nie shim.
  assert.deepEqual(data.hooks.UserPromptSubmit[0].hooks[0], { type: "http", url: `http://127.0.0.1:${PORT}/hook/observe`, timeout: 5,
    headers: HEADERS, allowedEnvVars: ENV_VARS });
  assert.equal(data.hooks.SessionStart[0].hooks[0].command, `MC_DOCK=2 /bin/sh ${box.client}/dock-hook.sh --observe --agent claude --port ${PORT}`);
  assert.ok(report.summary.includes("Zainstalowano hooki tablicy (Claude: 13)."), report.summary);
  assert.ok(report.summary.toLowerCase().includes("zrestartuj sesje claude code"));
  assert.ok(report.summary.includes("/hooks"));
  assert.deepEqual(await readFile(box.claude), dump(data));
  // O-2: launcher zamiast kopii shima; w <dir> brak dock-hook.cjs, dock-hook.py i dock-hook.sha256.
  assert.equal(await readFile(box.launcher, "utf8"), launcherScript(box.node, box.shim));
  assert.equal(await mode(box.launcher), 0o600);
  for (const name of ["dock-hook.cjs", "dock-hook.py", "dock-hook.sha256"]) assert.equal(await fileExists(join(box.client, name)), false, name);
  assert.deepEqual(report.launcher, { path: box.launcher, status: "new", statusText: "nowy", node: box.node, nodeOk: true, shim: box.shim,
    shimOk: true, beforeSha256: null, afterSha256: report.launcher.afterSha256 });
  assert.deepEqual(await backups(box), [], "brak pliku = brak kopii");
  assert.equal(await fileExists(box.codex), false, "bez codex plik Codexa nie powstaje");
  assert.equal(report.restartSessions, true);
  const state = await readJsonFile(box.state);
  assert.deepEqual(Object.keys(state.files), [box.claude]);
  assert.deepEqual(state.files[box.claude], { file: true, dir: false, hooks_key: true,
    events: [...new Set(expected.map(([e]) => e))].sort() });
  assert.equal(await fileExists(box.lock), false, "blokada zwolniona");
});

test("old entries removed, foreign kept in place", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  const report = ok(await run(box, { install: true }));
  const data = await readJsonFile(box.claude);
  assert.ok(!JSON.stringify(data).includes("MC_DESK_BOARD"));
  assert.deepEqual(Object.keys(data), ["model", "permissions", "hooks", "env"]);
  assert.deepEqual([data.model, data.permissions, data.env], ["sonnet", { ask: ["Bash"] }, { FOO: "1" }]);
  const hooks = data.hooks;
  // Obce zdarzenia na swoich miejscach; zdarzenie opróżnione z samych starych wpisów wraca w kolejności tabeli.
  assert.deepEqual(Object.keys(hooks).slice(0, 2), ["Stop", "PreToolUse"]);
  assert.deepEqual(hooks.Stop[0], { hooks: [{ type: "command", command: "obcy-stop" }] });
  assert.deepEqual(hooks.PreToolUse[0], { matcher: "Write", hooks: [{ type: "command", command: "obcy-guard" }] });
  assert.deepEqual(hooks.PreToolUse[1], { matcher: "AskUserQuestion|ExitPlanMode", hooks: [{ type: "command", command: "obcy-ask", timeout: 3 }] });
  const expected = new Map(expectedClaude(PORT, box.client));
  assert.equal(hooks.PreToolUse.length, 2, "w PreToolUse tylko cudze grupy");
  assert.equal(json(hooks.Stop[1]), json(expected.get("Stop")), "nasze na końcu listy");
  assert.equal(json(hooks.PermissionRequest), json([expected.get("PermissionRequest")]));
  assert.equal(countOursCurrent(data), 13);
  const file = claudeFile(report);
  assert.equal(file.status, "change");
  assert.equal(file.changes.legacyRemoved, 2);
  assert.equal(file.changes.foreignKept, 3);
});

test("install twice is byte-identical with one backup", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  ok(await run(box, { install: true }));
  const first = await readFile(box.claude);
  const launcherMtime = (await stat(box.launcher)).mtimeMs;
  const stateBytes = await readFile(box.state);
  const second = ok(await run(box, { install: true }));
  assert.equal(second.result, "unchanged");
  assert.ok(second.summary.includes("bez zmian"));
  assert.deepEqual(await readFile(box.claude), first);
  assert.equal((await backups(box)).length, 1);
  assert.equal((await stat(box.launcher)).mtimeMs, launcherMtime, "launcher bez zmian nie jest przepisywany");
  assert.deepEqual(await readFile(box.state), stateBytes);
  assert.equal(second.launcher.status, "unchanged");
  // Czysta funkcja: install(install(x)) == install(x).
  const groups = claudeGroups(PORT, box.launcher);
  const once = planFile(foreignFixture(), groups);
  assert.deepEqual(serialize(planFile(once, groups)), serialize(once));
});

test("uninstall restores fixture without old entries", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  ok(await run(box, { install: true }));
  const result = ok(await run(box, { uninstall: true }));
  assert.equal(result.result, "uninstalled");
  assert.deepEqual(await readFile(box.claude), dump(foreignCleaned()));
  assert.ok(result.summary.includes("Launcher zostaje"), result.summary);
  assert.deepEqual(result.removedFrom, [box.claude]);
  assert.equal(await fileExists(box.launcher), true, "launcher zostaje");
  assert.equal((await backups(box)).length, 2);
  const again = ok(await run(box, { uninstall: true }));
  assert.equal(again.result, "nothing-to-remove");
  assert.ok(again.summary.includes("bez zmian"));
  assert.equal((await backups(box)).length, 2);
  // Czysty plik: install → uninstall daje obiekt bez klucza hooks.
  await writeFile(box.claude, '{"model": "opus"}\n');
  ok(await run(box, { install: true }));
  ok(await run(box, { uninstall: true }));
  assert.deepEqual(await readJsonFile(box.claude), { model: "opus" });
  // Odinstalowanie bez pliku nie tworzy pliku.
  await unlink(box.claude);
  ok(await run(box, { uninstall: true }));
  assert.equal(await fileExists(box.claude), false);
});

test("uninstall --dry-run writes nothing", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  const before = await snapshot(box);
  const result = ok(await run(box, { uninstall: true, preview: true }));
  assert.equal(result.result, "preview");
  assert.ok(claudeFile(result).diff!.includes("MC_DESK_BOARD"));
  assert.deepEqual(await snapshot(box), before);
  assert.equal(await fileExists(box.client), false, "podgląd nie tworzy <dir> ani blokady");
});

test("refuses when old entry stays in local settings", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  await writeFile(box.local, dump({ hooks: { PermissionRequest: [legacyGroup("*")] } }));
  const before = await snapshot(box);
  for (const extra of [{ install: true }, {}] as RunExtra[]) {
    const result = await run(box, extra);
    assert.equal(result.code, 2, message(result));
    const error = result.error as HooksRefusal;
    assert.equal(error.code, "legacy-other-file");
    assert.ok(error.message.startsWith(`stary wpis MC_DESK_BOARD w ${box.local}`), error.message);
    // O-3: podpowiedź z `--only claude`; w JSON argv bez nazwy programu (D5-17).
    assert.ok(error.message.includes(`dockd hooks uninstall --only claude --claude-settings ${box.local}`), error.message);
    assert.deepEqual(error.hint, ["hooks", "uninstall", "--only", "claude", "--claude-settings", box.local]);
    assert.deepEqual(error.hint, uninstallHint(box.local));
  }
  assert.deepEqual(await snapshot(box), before);
  // O-13: <dir> mógł powstać przy zapisie (blokada), ale bez launchera, kopii i blokady.
  assert.deepEqual(await filesIn(box.client), [], "ani launchera, ani katalogu backups, ani hooks.lock");
  // Zamiana ról: settings.json nadal ma stary wpis → odmowa.
  const swapped = await run(box, { install: true, claude: box.local, local: box.claude });
  assert.equal(swapped.code, 2);
  assert.deepEqual(await snapshot(box), before);
  // Wyjście: odinstalowanie pliku local (przy obcym starym wpisie tylko ostrzeżenie), potem instalacja.
  const cleared = ok(await run(box, { uninstall: true, claude: box.local, local: box.claude }));
  assert.deepEqual(cleared.warnings.map((w) => w.code), ["entries-elsewhere"]);
  assert.ok(cleared.warnings[0].message.startsWith(`wpisy tablicy (2) zostają w ${box.claude}`), cleared.warnings[0].message);
  assert.ok(cleared.warnings[0].message.includes(`--claude-settings ${box.claude}`));
  assert.ok(!(await readFile(box.local, "utf8")).includes("MC_DESK_BOARD"));
  ok(await run(box, { install: true }));
  assert.ok(!(await readFile(box.claude, "utf8")).includes("MC_DESK_BOARD"));
});

test("refuses install into local while settings.json has old entry", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  await writeFile(box.local, dump({ hooks: { PermissionRequest: [legacyGroup("*")] } }));
  const before = await snapshot(box);
  const result = await run(box, { install: true, claude: box.local, local: box.local });
  assert.equal(result.code, 2, message(result));
  assert.ok(message(result).startsWith(`stary wpis MC_DESK_BOARD w ${box.claude}`), message(result));
  assert.ok(message(result).includes(`--claude-settings ${box.claude}`));
  assert.deepEqual(await snapshot(box), before);
  // Po sprzątnięciu settings.json instalacja do local przechodzi, a domyślna potem odmawia (pełny zestaw w local).
  ok(await run(box, { uninstall: true }));
  ok(await run(box, { install: true, claude: box.local, local: box.local }));
  const second = await run(box, { install: true });
  assert.equal(second.code, 2, message(second));
  assert.equal((second.error as HooksRefusal).code, "duplicate-set");
  assert.ok(message(second).startsWith(`wpisy MC_DOCK=2 (13) także w ${box.local}`), message(second));
  assert.equal(countOursCurrent(await readJsonFile(box.claude)), 0);
});

test("refuses second full set in local", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.local, dump(planFile({}, claudeGroups(PORT, box.launcher))));
  const before = await snapshot(box);
  const result = await run(box, { install: true });
  assert.equal(result.code, 2, message(result));
  const error = result.error as HooksRefusal;
  assert.equal(error.code, "duplicate-set");
  assert.ok(error.message.includes("Claude Code wysłałby zdarzenia i decyzje dwa razy"));
  assert.ok(error.message.includes(`--claude-settings ${box.local}`));
  assert.deepEqual(error.hint, uninstallHint(box.local));
  assert.deepEqual(await snapshot(box), before);
  // Odinstalowanie settings.json ostrzega o zestawie w local.
  await writeFile(box.claude, "{}\n");
  const warn = ok(await run(box, { uninstall: true }));
  assert.equal(warn.warnings.length, 1);
  assert.ok(warn.warnings[0].message.startsWith(`wpisy tablicy (13) zostają w ${box.local}`), warn.warnings[0].message);
});

test("uninstall restores pre-install shape", async (t) => {
  const box = await sandbox(t);
  for (const original of [
    { model: "x", hooks: { Stop: [], PreToolUse: [{ matcher: "W", hooks: [{ type: "command", command: "obcy" }] }] } },
    { hooks: {} }, { model: "x" },
  ]) {
    await writeFile(box.claude, dump(original));
    ok(await run(box, { install: true }));
    ok(await run(box, { install: true, port: PORT + 1 })); // reinstalacja nie gubi pamięci „utworzone przez nas”
    ok(await run(box, { uninstall: true }));
    assert.deepEqual(await readFile(box.claude), dump(original), json(original));
  }
  assert.equal(await fileExists(box.state), false, "stan pusty po odinstalowaniu");
  // Plik i katalog Codexa utworzone przez instalator: po odinstalowaniu (bez codex) znikają.
  assert.equal(await fileExists(dirname(box.codex)), false);
  ok(await run(box, { install: true, codex: true }));
  assert.equal(await mode(dirname(box.codex)), 0o700);
  ok(await run(box, { uninstall: true }));
  assert.equal(await fileExists(box.codex), false);
  assert.equal(await fileExists(dirname(box.codex)), false);
  // Plik ustawień utworzony przez instalator: po odinstalowaniu usunięty (kopia w backups).
  await unlink(box.claude);
  ok(await run(box, { install: true }));
  const result = ok(await run(box, { uninstall: true }));
  assert.equal(claudeFile(result).status, "delete");
  assert.equal(claudeFile(result).statusText, "usunięcie pliku utworzonego przez instalator");
  assert.equal(await fileExists(box.claude), false);
  assert.equal(await fileExists(dirname(box.claude)), true, "katalog istniał przed instalacją");
  // Plik utworzony przez instalator, potem opróżniony ręcznie do `{}` (bez naszych wpisów): odinstalowanie
  // i tak go usuwa (IH: `plan.delete` wymusza `changed`).
  ok(await run(box, { install: true }));
  await writeFile(box.claude, "{}\n");
  const emptied = ok(await run(box, { uninstall: true }));
  assert.equal(claudeFile(emptied).status, "delete");
  assert.equal(await fileExists(box.claude), false);
});

test("uninstall without --codex cleans codex", async (t) => {
  const box = await sandbox(t);
  await mkdir(dirname(box.codex));
  const foreign = { hooks: { Stop: [{ hooks: [{ type: "command", command: "obcy-codex" }] }] } };
  await writeFile(box.codex, dump(foreign));
  ok(await run(box, { install: true, codex: true }));
  const preview = ok(await run(box, { uninstall: true, preview: true }));
  assert.equal(codexFile(preview)?.status, "change");
  assert.equal(codexFile(preview)?.statusText, "zmiana");
  assert.deepEqual(preview.files.map((f) => f.target), ["codex", "claude"], "kolejność IH: Codex, potem Claude");
  const result = ok(await run(box, { uninstall: true }));
  assert.ok(result.summary.includes(box.codex), result.summary);
  assert.deepEqual(await readFile(box.codex), dump(foreign));
  // Nieczytelny hooks.json Codexa nie blokuje odinstalowania Claude.
  ok(await run(box, { install: true }));
  await writeFile(box.codex, "{nie json");
  const broken = ok(await run(box, { uninstall: true }));
  assert.deepEqual(broken.warnings.map((w) => w.code), ["codex-skipped"]);
  assert.ok(broken.warnings[0].message.startsWith(`pomijam ${box.codex}`), broken.warnings[0].message);
  assert.equal(await fileExists(box.claude), false, "settings.json utworzony przez instalator — usunięty");
  // Wariant `only: "claude"` (D5-17): hooks.json Codexa i jego rekord nietknięte.
  const other = await sandbox(t);
  await mkdir(dirname(other.codex));
  await writeFile(other.codex, dump(foreign));
  ok(await run(other, { install: true, codex: true }));
  const codexBytes = await readFile(other.codex);
  const only = ok(await run(other, { uninstall: true, only: "claude" }));
  assert.deepEqual(only.files.map((f) => f.target), ["claude"]);
  assert.deepEqual(await readFile(other.codex), codexBytes);
  assert.deepEqual(Object.keys((await readJsonFile(other.state)).files), [other.codex]);
});

test("install without --codex updates codex file that already has our entries", async (t) => {
  // Stan po starszej instalacji: Codex z wpisami tablicy przez shim Pythona, Claude aktualny.
  const box = await sandbox(t);
  await mkdir(dirname(box.codex));
  const pyCmd = `MC_DOCK=2 /opt/homebrew/bin/python3 ${box.client}/dock-hook.py --observe --agent codex --port ${PORT}`;
  const oldCodex = { hooks: { Stop: [{ hooks: [{ type: "command", command: pyCmd, timeout: 5, async: true }] }] } };
  await writeFile(box.codex, dump(oldCodex));
  ok(await run(box, { install: true }));
  const preview = ok(await run(box, {}));
  assert.equal(codexFile(preview)?.status, "unchanged", "po instalacji bez flagi nie zostaje nic do zmiany w Codexie");
  const data = await readJsonFile(box.codex);
  const commands = JSON.stringify(data);
  assert.ok(!commands.includes("dock-hook.py"), "shim Pythona zastąpiony launcherem");
  assert.ok(commands.includes(`${box.client}/dock-hook.sh --observe --agent codex`), commands);
  // Bez naszych wpisów w Codexie instalacja bez flagi nadal go nie dotyka.
  const other = await sandbox(t);
  await mkdir(dirname(other.codex));
  const foreign = { hooks: { Stop: [{ hooks: [{ type: "command", command: "obcy-codex" }] }] } };
  await writeFile(other.codex, dump(foreign));
  const report = ok(await run(other, { install: true }));
  assert.equal(codexFile(report), undefined);
  assert.deepEqual(await readFile(other.codex), dump(foreign));
  // Uszkodzony plik Codexa nie blokuje instalacji Claude.
  await writeFile(other.codex, "{nie json");
  ok(await run(other, { install: true }));
});

test("install without --codex: codex file with our entries that cannot be written faithfully is skipped with a warning", async (t) => {
  // Dowiązanie (menedżer plików konfiguracji) i liczba, której zapis zmieniłby tekst (1.0): Claude dostaje hooki,
  // Codex zostaje nietknięty, ostrzeżenie codex-skipped. Z jawnym --codex nadal odmowa.
  for (const kind of ["symlink", "lossy"] as const) {
    const box = await sandbox(t);
    await mkdir(dirname(box.codex));
    ok(await run(box, { install: true, codex: true }));
    if (kind === "symlink") {
      const real = join(box.root, "dotfiles-codex.json");
      await writeFile(real, await readFile(box.codex));
      await rm(box.codex);
      await symlink(real, box.codex);
    } else {
      // Stare wpisy (shim Pythona) do aktualizacji obok liczby 1.0: zapis zmieniłby cudzy tekst.
      const pyCmd = `MC_DOCK=2 /opt/homebrew/bin/python3 ${box.client}/dock-hook.py --observe --agent codex --port ${PORT}`;
      await writeFile(box.codex, `{"wersja": 1.0, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "${pyCmd}", "timeout": 5, "async": true}]}]}}\n`);
    }
    const codexBefore = await readFile(box.codex);
    await rm(box.claude);
    const report = ok(await run(box, { install: true }));
    assert.deepEqual(report.warnings.map((w) => w.code).filter((c) => c !== "server-none"), ["codex-skipped"], kind);
    assert.equal(codexFile(report), undefined, kind);
    assert.ok(countOursCurrent(await readJsonFile(box.claude)) > 0, `${kind}: hooki Claude zapisane`);
    assert.deepEqual(await readFile(box.codex), codexBefore, `${kind}: plik Codexa nietknięty`);
    if (kind === "symlink") assert.ok((await lstat(box.codex)).isSymbolicLink());
    const flagged = await run(box, { install: true, codex: true });
    assert.notEqual(flagged.code, 0, `${kind}: z --codex błąd, nie ciche pominięcie`);
  }
});

test("codex file", async (t) => {
  const box = await sandbox(t);
  await mkdir(dirname(box.codex));
  const foreign = { hooks: { Stop: [{ hooks: [{ type: "command", command: "obcy-codex" }] }] } };
  await writeFile(box.codex, dump(foreign));
  const result = ok(await run(box, { install: true, codex: true }));
  assert.ok(result.summary.includes("Claude: 13, Codex: 6"), result.summary);
  assert.equal(result.codexTrustInvalidated, false, "pierwsza instalacja w Codexie niczego nie unieważnia");
  const data = await readJsonFile(box.codex);
  const command = `MC_DOCK=2 /bin/sh ${box.client}/dock-hook.sh --observe --agent codex --port ${PORT}`;
  assert.deepEqual(data.hooks.Stop[0], foreign.hooks.Stop[0]);
  const events = ["SessionStart", "UserPromptSubmit", "Stop", "SessionEnd", "Interrupt", "PermissionRequest"];
  assert.deepEqual(Object.keys(data.hooks), ["Stop", ...events.filter((e) => e !== "Stop")]);
  for (const event of events) {
    const ours = (data.hooks[event] as Array<{ matcher?: string; hooks: unknown[] }>).filter((g) => isOurs(g.hooks[0]));
    assert.equal(ours.length, 1, event);
    // Kolejność kluczy IH:174; PermissionRequest czekający: polecenie z --wait 3>&1, bez async (zgoda Codexa z widgetu).
    const want = event === "PermissionRequest" ? { type: "command", command: `${command} --wait 3>&1`, timeout: 45 }
      : { type: "command", command, timeout: 5, async: true };
    assert.equal(json(ours[0].hooks[0]), json(want), event);
    assert.equal(ours[0].matcher, event === "PermissionRequest" ? "*" : undefined);
  }
  assert.equal(await mode(box.codex), 0o600);
  const first = await readFile(box.codex);
  ok(await run(box, { install: true, codex: true }));
  assert.deepEqual(await readFile(box.codex), first, "idempotencja");
  // Zmiana portu: jedno zdanie o unieważnieniu zatwierdzenia.
  const moved = ok(await run(box, { install: true, codex: true, port: 47898 }));
  assert.ok(moved.summary.includes("unieważnia"), moved.summary);
  assert.equal(moved.codexTrustInvalidated, true);
  ok(await run(box, { uninstall: true, codex: true, port: 47898 }));
  assert.deepEqual(await readJsonFile(box.codex), foreign);
});

test("codex file untouched without flag", async (t) => {
  const box = await sandbox(t);
  await mkdir(dirname(box.codex));
  await writeFile(box.codex, "{nie json");
  ok(await run(box, { install: true }));
  assert.equal(await readFile(box.codex, "utf8"), "{nie json");
  assert.equal((await run(box, { install: true, codex: true })).code, 3);
});

test("dry-run writes nothing and shows diff", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  const before = await snapshot(box);
  const result = ok(await run(box));
  assert.equal(result.result, "preview");
  const file = claudeFile(result);
  assert.deepEqual([file.status, file.statusText], ["change", "zmiana"]);
  // O-7: diff poddrzewa `hooks` z nagłówkami `· hooks (teraz)`, bez a//.
  assert.ok(file.diff!.startsWith(`--- ${box.claude} · hooks (teraz)\n+++ ${box.claude} · hooks (po zapisie)\n`), file.diff!.slice(0, 200));
  assert.match(file.diff!, /^-\s+"command": "MC_DESK_BOARD=1 /m);
  assert.match(file.diff!, new RegExp(String.raw`^\+\s+"url": "http://127\.0\.0\.1:${PORT}/hook/decide"`, "m"));
  assert.ok(!file.diff!.includes("a//"));
  assert.ok(!file.diff!.includes('"model"') && !file.diff!.includes('"FOO"'), "sąsiednie klucze poza diffem");
  assert.deepEqual([result.launcher.status, result.launcher.statusText], ["new", "nowy"]);
  assert.equal(result.server?.note, `na porcie ${PORT} nic nie nasłuchuje — hooki zadziałają po starcie demona albo pluginu (do tego czasu Claude Code przechodzi fail-open)`);
  assert.deepEqual(await snapshot(box), before);
  assert.equal(await fileExists(box.client), false);
  // Podgląd po instalacji: bez zmian.
  ok(await run(box, { install: true }));
  const again = ok(await run(box, { preview: true }));
  assert.deepEqual([claudeFile(again).statusText, claudeFile(again).diff], ["bez zmian", null]);
  assert.equal(again.launcher.statusText, "aktualny");
  assert.equal(again.summary, "Hooki tablicy już zainstalowane — bez zmian.");
});

test("permissions", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  await chmod(box.claude, 0o644);
  ok(await run(box, { install: true, codex: true }));
  for (const p of [box.claude, box.codex, box.launcher, box.state, ...(await backups(box))]) assert.equal(await mode(p), 0o600, p);
  for (const p of [box.client, join(box.client, "backups")]) assert.equal(await mode(p), 0o700, p);
  assert.equal(await fileExists(box.lock), false, "hooks.lock nie zostaje");
  // Istniejący <dir> z innym trybem (nasz) — zaostrzony do 0700; launcher bez zmian dostaje z powrotem 0600 (IH: chmod shima).
  await chmod(box.client, 0o755);
  await chmod(box.launcher, 0o644);
  assert.equal(ok(await run(box, { install: true, codex: true })).result, "unchanged");
  assert.equal(await mode(box.client), 0o700);
  assert.equal(await mode(box.launcher), 0o600);
});

test("backup bytes and name", async (t) => {
  const box = await sandbox(t);
  const original = Buffer.from(dump(foreignFixture()).toString("utf8").replace(/ {2}/g, "    ")); // inne formatowanie niż nasze
  await writeFile(box.claude, original);
  const preview = ok(await run(box));
  assert.equal(claudeFile(preview).reformat, true, "plik zostanie przepisany z wcięciem 2");
  const result = ok(await run(box, { install: true }));
  const list = await backups(box);
  assert.equal(list.length, 1);
  const tag = backupLabel(box.claude).split("-").pop()!;
  assert.match(list[0].split("/").pop()!, new RegExp(String.raw`^settings\.json-${tag}-\d{8}T\d{6}\.\d{6}Z\.bak$`));
  assert.deepEqual(await readFile(list[0]), original);
  assert.equal(await readFile(`${list[0]}.path`, "utf8"), `${box.claude}\n`);
  assert.deepEqual(result.backups, [{ path: list[0], source: box.claude }]);
  // settings.local.json ma inną nazwę kopii niż settings.json.
  await writeFile(box.local, dump({ model: "x" }));
  ok(await run(box, { uninstall: true }));
  ok(await run(box, { install: true, claude: box.local, local: box.local }));
  const names = (await backups(box)).map((p) => p.split("/").pop()!);
  assert.ok(names.some((n) => n.startsWith("settings.local.json-")), names.join(", "));
  // Znacznik O-9: ms z zegara + 3 cyfry licznika, UTC; zegar z `deps.now`, licznik w obrębie przebiegu.
  assert.equal(backupStamp(Date.UTC(2026, 9, 25, 20, 15, 0, 123), 7), "20261025T201500.123007Z");
  const fixed = Date.UTC(2026, 9, 25, 20, 15, 0, 123);
  const box2 = await sandbox(t);
  await writeFile(box2.claude, "{}\n");
  await mkdir(dirname(box2.codex));
  await writeFile(box2.codex, "{}\n");
  const stamped = ok(await run(box2, { install: true, codex: true }, { now: () => fixed }));
  assert.deepEqual(stamped.backups.map((b) => b.path.split("/").pop()), [
    `${backupLabel(box2.codex)}-20261025T201500.123000Z.bak`, `${backupLabel(box2.claude)}-20261025T201500.123001Z.bak`,
  ], "kolejność zapisu: Codex, potem Claude");
});

test("changed launcher is backed up and diff paths clean", async (t) => {
  const box = await sandbox(t);
  await mkdir(box.client, { mode: 0o700 });
  const old = Buffer.from("#!/bin/sh\n# stary launcher v1\n");
  await writeFile(box.launcher, old);
  await writeFile(box.claude, dump(foreignFixture()));
  const preview = ok(await run(box));
  assert.deepEqual([preview.launcher.status, preview.launcher.statusText], ["change", "zmieniony"]);
  assert.ok(!claudeFile(preview).diff!.includes("a//"));
  assert.ok(claudeFile(preview).diff!.includes(`--- ${box.claude} · hooks (teraz)`));
  ok(await run(box, { install: true }));
  const label = `${backupLabel(box.launcher)}-`;
  assert.ok(label.startsWith("dock-hook.sh-"));
  const copies = (await backups(box)).filter((p) => p.split("/").pop()!.startsWith(label));
  assert.equal(copies.length, 1);
  assert.deepEqual(await readFile(copies[0]), old);
  assert.equal(await mode(copies[0]), 0o600);
  // Inny node (np. przeniesiona aplikacja) → launcher `change`, kopia poprzedniego, pliki Claude bez zmian.
  const node2 = join(box.root, "app/node");
  await writeFile(node2, "#!/bin/sh\nexit 0\n", { mode: 0o700 });
  const claudeBytes = await readFile(box.claude);
  const moved = ok(await run(box, { install: true, node: node2 }));
  assert.equal(moved.result, "installed");
  assert.equal(moved.launcher.status, "change");
  assert.equal(claudeFile(moved).status, "unchanged", "polecenie w ustawieniach zależy tylko od <dir> i portu");
  assert.deepEqual(await readFile(box.claude), claudeBytes);
  assert.equal(await readFile(box.launcher, "utf8"), launcherScript(node2, box.shim));
  const copies2 = (await backups(box)).filter((p) => p.split("/").pop()!.startsWith(label));
  assert.equal(copies2.length, 2);
  const texts = await Promise.all(copies2.map((p) => readFile(p, "utf8")));
  assert.ok(texts.includes(launcherScript(box.node, box.shim)), "kopia poprzedniego launchera (stary node)");
});

test("port change leaves single set", async (t) => {
  const box = await sandbox(t);
  ok(await run(box, { install: true }));
  ok(await run(box, { install: true, port: 47899 }));
  const data = await readJsonFile(box.claude);
  assert.equal(countOursCurrent(data), 13);
  const text = JSON.stringify(data);
  assert.ok(!text.includes(`:${PORT}/`));
  assert.ok(!text.includes(`--port ${PORT}`));
  assert.ok(text.includes("http://127.0.0.1:47899/hook/decide"));
});

test("bad json and symlink", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, "{nie json");
  const bad = await run(box, { install: true });
  assert.equal(bad.code, 3, message(bad));
  assert.equal(message(bad), `uszkodzony JSON w ${box.claude}: SyntaxError`, "O-4: bez tekstu V8 (cytuje plik)");
  assert.deepEqual([(bad.error as HooksStructureError).kind, (bad.error as HooksStructureError).code], ["bad-json", "syntax"]);
  await writeFile(box.claude, '{"hooks": []}');
  const structure = await run(box, { install: true });
  assert.equal(structure.code, 3);
  assert.equal((structure.error as HooksStructureError).kind, "bad-structure");
  await writeFile(box.claude, '{"hooks": {"Stop": [{"matcher": "x"}]}}');
  assert.equal((await run(box, { install: true })).code, 3);
  // BOM → kod 3 `bom` (D5-15), plik bez zmian.
  const bom = Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from("{}\n")]);
  await writeFile(box.claude, bom);
  const withBom = await run(box, { install: true });
  assert.equal(withBom.code, 3);
  assert.equal((withBom.error as HooksStructureError).code, "bom");
  assert.equal(message(withBom), `uszkodzony JSON w ${box.claude}: BOM`);
  assert.deepEqual(await readFile(box.claude), bom);
  // Zły UTF-8 → 3 `utf8`.
  await writeFile(box.claude, Buffer.from([0x7b, 0xff, 0x7d]));
  assert.equal(((await run(box, { install: true })).error as HooksStructureError).code, "utf8");
  // Dowiązanie jako plik ustawień → 2, cel nietknięty.
  await unlink(box.claude);
  const target = join(box.root, "real.json");
  await writeFile(target, "{}");
  await symlink(target, box.claude);
  const linked = await run(box, { install: true });
  assert.equal(linked.code, 2);
  assert.ok(message(linked).includes("dowiązaniem"));
  assert.equal((linked.error as HooksRefusal).code, "symlink");
  assert.equal(await readFile(target, "utf8"), "{}");
  await unlink(box.claude);
  // Dowiązanie jako launcher → 2 (IH: „shim jest dowiązaniem”). <dir> już jest (O-13: powstał przy próbach zapisu).
  await mkdir(box.client, { recursive: true, mode: 0o700 });
  await symlink(target, box.launcher);
  const linkedLauncher = await run(box, { install: true });
  assert.equal(linkedLauncher.code, 2);
  assert.equal(message(linkedLauncher), `launcher jest dowiązaniem: ${box.launcher}`);
  await unlink(box.launcher);
  // Dowiązanie jako <dir> → 2.
  await rm(box.client, { recursive: true });
  await mkdir(join(box.root, "real-dir"));
  await symlink(join(box.root, "real-dir"), box.client);
  const linkedDir = await run(box, { install: true });
  assert.equal(linkedDir.code, 2);
  assert.equal(message(linkedDir), `katalog jest dowiązaniem: ${box.client}`);
  assert.deepEqual(await readdir(join(box.root, "real-dir")), []);
  // Port poza 1..65535: CLI (WP1-C6) kończy kodem 2; runHooks odrzuca wywołanie.
  await assert.rejects(runHooks(options(box, { install: true, port: 70000 }), { probe: NO_SERVER }), RangeError);
});

test("server preflight", async (t) => {
  type Spec = { body: string; status?: number; caps?: string; capsDelay?: number; capsStatus?: number };
  const serve = async (spec: Spec): Promise<number> => {
    const server: Server = createServer((req, res) => {
      const isCaps = req.url === "/api/capabilities";
      const send = () => {
        res.writeHead(isCaps && spec.capsStatus ? spec.capsStatus : spec.status ?? 200, { "Content-Type": "application/json" });
        res.end(isCaps && spec.caps !== undefined ? spec.caps : spec.body);
      };
      if (isCaps && spec.capsDelay) setTimeout(send, spec.capsDelay).unref();
      else send();
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    t.after(() => { server.closeAllConnections(); server.close(); });
    return (server.address() as AddressInfo).port;
  };
  const box = await sandbox(t);
  const real = (extra: RunExtra) => attempt(runHooks(options(box, extra)));
  for (const oldPort of [await serve({ body: '{"ok": true, "pending": 0}' }), await serve({ body: "Not found", status: 404 })]) {
    const before = await snapshot(box);
    const refused = await real({ install: true, port: oldPort });
    assert.equal(refused.code, 2, message(refused));
    assert.equal((refused.error as HooksRefusal).code, "old-server");
    assert.ok(message(refused).includes("bez tras /hook/* (stary kod tablicy)"));
    assert.ok(message(refused).includes("--force-offline"));
    assert.deepEqual(await snapshot(box), before, "nic nie zapisano (O-13: najwyżej pusty <dir>)");
    const preview = ok(await real({ port: oldPort }));
    assert.ok(preview.server!.note.startsWith(`na porcie ${oldPort} działa serwer bez tras /hook/*`));
    assert.deepEqual(preview.warnings.map((w) => w.code), ["server-old"]);
    const forced = ok(await real({ install: true, forceOffline: true, port: oldPort }));
    assert.deepEqual(forced.warnings.map((w) => w.code), ["server-old"]);
    assert.ok(forced.warnings[0].message.startsWith(`na porcie ${oldPort} działa serwer bez tras`));
  }
  const health = '{"ok": true, "hooks": {"observed": 0}, "claude": {"path": "/x/claude", "version": "2.1.310", "minOk": true}}';
  const newPort = await serve({ body: health, caps: '{"ok": true, "controlBridge": {"protocol": 1, "terminalDialogs": true}}' });
  const fresh = ok(await real({ install: true, port: newPort }));
  assert.deepEqual(fresh.warnings, [], "serwer ok = bez ostrzeżeń (IH: pusty stderr)");
  assert.deepEqual(fresh.server, { state: "ok", ok: true, url: `http://127.0.0.1:${newPort}`,
    note: `serwer tablicy na porcie ${newPort} ma trasy /hook/*`, hooks: { observed: 0 } });
  assert.deepEqual(fresh.claude, { path: "/x/claude", version: "2.1.310", minOk: true }, "pole claude z /api/health w raporcie");
  assert.equal((await probeServer(newPort)).state, "ok");
  // S0: trasy /hook/* są, ale serwer sprzed S0 (bez terminalDialogs) — instalacja z ostrzeżeniem.
  const stalePort = await serve({ body: '{"ok": true, "hooks": {"observed": 0}}', caps: '{"ok": true, "controlBridge": {"protocol": 1, "respond": true}}' });
  assert.equal((await probeServer(stalePort)).state, "stale");
  const stale = ok(await real({ install: true, port: stalePort }));
  assert.deepEqual(stale.warnings.map((w) => w.code), ["server-stale"]);
  assert.ok(stale.warnings[0].message.startsWith(`na porcie ${stalePort} działa starszy kod tablicy`));
  // /api/capabilities nie odpowiada w czasie — „unknown”, instalacja przechodzi.
  const slowPort = await serve({ body: '{"ok": true, "hooks": {"observed": 0}}', caps: '{"ok": true, "controlBridge": {"terminalDialogs": true}}', capsDelay: 1000 });
  assert.equal((await probeServer(slowPort, 200)).state, "unknown");
  // 404 z /api/capabilities = serwer bez handshake'u → nadal „stale”.
  const noCaps = await serve({ body: '{"ok": true, "hooks": {"observed": 0}}', caps: "Not found", capsStatus: 404 });
  assert.equal((await probeServer(noCaps)).state, "stale");
  // Status spoza 2xx to błąd HTTP także przy poprawnym JSON-ie (urllib: HTTPError): health → „old”, capabilities → „stale”.
  assert.equal((await probeServer(await serve({ body: '{"hooks": {}}', status: 404 }))).state, "old");
  assert.equal((await probeServer(await serve({ body: '{"hooks": {}}', caps: '{"controlBridge": {"terminalDialogs": true}}', capsStatus: 500 }))).state, "stale");
  // Ciało > 64 KB ucięte jak `read(65536)` → niepoprawny JSON → „old”; BOM w odpowiedzi → „old”.
  const huge = await serve({ body: `{"hooks": {}, "pad": "${"x".repeat(70_000)}"}` });
  assert.equal((await probeServer(huge)).state, "old");
  const withBom = await serve({ body: '﻿{"hooks": {}}' });
  assert.equal((await probeServer(withBom)).state, "old");
  // Nic nie nasłuchuje → „none” i ostrzeżenie.
  const closed = await new Promise<number>((resolve) => {
    const s = createServer();
    s.listen(0, "127.0.0.1", () => { const port = (s.address() as AddressInfo).port; s.close(() => resolve(port)); });
  });
  assert.deepEqual(await probeServer(closed), { state: "none", hooks: null, claude: null });
  const none = ok(await real({ install: true, port: closed }));
  assert.deepEqual(none.warnings.map((w) => w.code), ["server-none"]);
  assert.ok(none.warnings[0].message.startsWith(`na porcie ${closed} nic nie nasłuchuje`));
});

const PRE_S0_TABLE = [hookSpec("PreToolUse", "AskUserQuestion|ExitPlanMode", "decide", 620), ...CLAUDE_TABLE];

/** Instalacja tabelą sprzed S0 (z PreToolUse AskUserQuestion|ExitPlanMode → decide): plik + install-state.json. */
async function installPreS0(box: Box): Promise<JsonObject> {
  ok(await run(box, { install: true, forceOffline: true, table: PRE_S0_TABLE }));
  const data = await readJsonFile(box.claude);
  assert.equal(countOursCurrent(data), 14);
  assert.equal(data.hooks.PreToolUse.at(-1).matcher, "AskUserQuestion|ExitPlanMode");
  return data;
}

test("migration from pre-S0 install", async (t) => {
  for (const original of [
    { model: "x" },
    { model: "x", hooks: { PreToolUse: [{ matcher: "Write", hooks: [{ type: "command", command: "obcy" }] }] } },
    { hooks: { PreToolUse: [] } },
  ] as JsonObject[]) {
    const box = await sandbox(t);
    await writeFile(box.claude, dump(original));
    await installPreS0(box);
    const before = await snapshot(box);
    const preview = ok(await run(box));
    assert.match(claudeFile(preview).diff!, /^-\s+"matcher": "AskUserQuestion\|ExitPlanMode"/m);
    assert.deepEqual(claudeFile(preview).changes.removed, ["PreToolUse"]);
    assert.deepEqual(await snapshot(box), before, "podgląd nic nie zapisuje");
    ok(await run(box, { install: true }));
    const data = await readJsonFile(box.claude);
    assert.equal(countOursCurrent(data), 13);
    assert.ok(!JSON.stringify(data).includes("AskUserQuestion|ExitPlanMode"));
    const originalHooks = (original.hooks ?? {}) as JsonObject;
    if ("PreToolUse" in originalHooks) assert.deepEqual(data.hooks.PreToolUse, originalHooks.PreToolUse, "cudze PreToolUse zostaje");
    else assert.ok(!("PreToolUse" in data.hooks), "zdarzenie utworzone przez instalator znika");
    const state = await readJsonFile(box.state);
    assert.ok(!state.files[box.claude].events.includes("PreToolUse"));
    assert.ok(ok(await run(box, { install: true })).summary.includes("bez zmian"));
    ok(await run(box, { uninstall: true }));
    assert.deepEqual(await readFile(box.claude), dump(original), json(original));
  }
});

test("migration without install-state", async (t) => {
  const foreign = [{ matcher: "Write", hooks: [{ type: "command", command: "obcy" }] }];
  for (const original of [{ model: "x" }, { model: "x", hooks: { PreToolUse: foreign } }] as JsonObject[]) {
    const box = await sandbox(t);
    await writeFile(box.claude, dump(original));
    await installPreS0(box);
    await unlink(box.state);
    ok(await run(box, { install: true }));
    const data = await readJsonFile(box.claude);
    assert.equal(countOursCurrent(data), 13);
    assert.ok(!JSON.stringify(data).includes("AskUserQuestion|ExitPlanMode"));
    if ("hooks" in original) assert.deepEqual(data.hooks.PreToolUse, foreign, "cudze PreToolUse zostaje");
    else assert.ok(!("PreToolUse" in data.hooks), "puste po naszym wpisie zdarzenie znika");
    const state = await readJsonFile(box.state);
    assert.ok(!state.files[box.claude].events.includes("PreToolUse"));
    assert.ok(ok(await run(box, { install: true })).summary.includes("bez zmian"));
    ok(await run(box, { uninstall: true }));
    const after = (await fileExists(box.claude)) ? await readJsonFile(box.claude) : {};
    assert.equal(countOursCurrent(after), 0);
    assert.ok(!JSON.stringify(after).includes("X-MC-Dock-Install"));
    assert.equal(after.model, "x");
    assert.deepEqual(after.hooks?.PreToolUse ?? [], "hooks" in original ? foreign : []);
  }
});

// ── §11.2: rozszerzenia, odstępstwa, kontrakty ────────────────────────────────────────────

/** Instalacja Pythona po S0 (stan B z §7.1): 12 http + SessionStart przez `<python> <dir>/dock-hook.py`. */
function pythonGroups(groups: InstallGroup[], client: string, agent: "claude" | "codex", port = PORT): InstallGroup[] {
  const command = `MC_DOCK=2 /opt/homebrew/opt/python@3.14/bin/python ${client}/dock-hook.py --observe --agent ${agent} --port ${port}`;
  return groups.map(([event, group]) => [event, { ...group, hooks: group.hooks.map((h) => (h.type === "command" ? { ...h, command } : h)) }]);
}

test("migration from python install changes only SessionStart command", async (t) => {
  const box = await sandbox(t);
  const original = { model: "opus", env: { ANTHROPIC_API_KEY: "sk-ant-TAJNY" }, hooks: { Stop: [{ hooks: [{ type: "command", command: "obcy" }] }] } };
  const pyClaude = pythonGroups(claudeGroups(PORT, box.launcher), box.client, "claude");
  const pyCodex = pythonGroups(codexGroups(PORT, box.launcher), box.client, "codex");
  await mkdir(box.client, { mode: 0o700 });
  await mkdir(dirname(box.codex));
  await writeFile(box.claude, dump(planFile(original, pyClaude)));
  await writeFile(box.codex, dump(planFile({}, pyCodex)));
  const pyState = { files: new Map([
    [box.claude, createdRecords(original, pyClaude, { fileExisted: true, dirExisted: true }).created],
    [box.codex, createdRecords({}, pyCodex, { fileExisted: false, dirExisted: true }).created],
  ]) };
  await writeFile(box.state, serializeState(pyState));
  await writeFile(join(box.client, "dock-hook.py"), "# stary shim\n");
  await writeFile(join(box.client, "dock-hook.sha256"), "abc\n");
  const beforeClaude = await readJsonFile(box.claude);
  const preview = ok(await run(box, { codex: true }));
  const file = claudeFile(preview);
  assert.equal(file.status, "change");
  assert.deepEqual(file.changes, { added: [], removed: [], replaced: ["SessionStart"], legacyRemoved: 0, foreignKept: 1 });
  assert.equal(diffLines(file.diff, "-").length, 1, file.diff!);
  assert.equal(diffLines(file.diff, "+").length, 1, file.diff!);
  assert.ok(diffLines(file.diff, "-")[0].includes("dock-hook.py") && diffLines(file.diff, "+")[0].includes("/bin/sh"));
  assert.ok(!file.diff!.includes("TAJNY"), "sekret z env poza diffem");
  assert.equal(codexFile(preview)!.changes.replaced.length, 6);
  assert.equal(preview.codexTrustInvalidated, true);
  const installed = ok(await run(box, { install: true, codex: true }));
  assert.equal(installed.codexTrustInvalidated, true);
  assert.ok(installed.summary.endsWith("Zmiana polecenia w Codexie unieważnia wcześniejsze zatwierdzenie."));
  const after = await readJsonFile(box.claude);
  for (const event of Object.keys(beforeClaude.hooks)) {
    if (event !== "SessionStart") assert.equal(json(after.hooks[event]), json(beforeClaude.hooks[event]), `${event}: http bajt w bajt`);
  }
  assert.deepEqual(Object.keys(after.hooks), Object.keys(beforeClaude.hooks));
  assert.deepEqual(await readFile(box.state), serializeState(pyState), "rekordy stanu Pythona zachowane");
  assert.equal(await readFile(join(box.client, "dock-hook.py"), "utf8"), "# stary shim\n", "stary shim zostaje nietknięty (§7.2)");
  assert.equal(await readFile(join(box.client, "dock-hook.sha256"), "utf8"), "abc\n");
  // Odinstalowanie po migracji wraca do stanu sprzed pierwszej instalacji Pythonem.
  ok(await run(box, { uninstall: true }));
  assert.deepEqual(await readFile(box.claude), dump(original));
  assert.equal(await fileExists(box.codex), false, "plik Codexa utworzony przez instalator Pythona — usunięty");
});

test("lossy json refused only when file would change", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, '{"x":1.0}');
  for (const extra of [{ install: true }, {}] as RunExtra[]) {
    const refused = await run(box, extra);
    assert.equal(refused.code, 2, message(refused));
    assert.equal((refused.error as HooksRefusal).code, "lossy-json");
  }
  assert.equal(await readFile(box.claude, "utf8"), '{"x":1.0}');
  // Ten sam plik z kompletem naszych wpisów → bez zmian, kod 0 (plik „bez zmian” nie jest blokowany).
  await writeFile(box.claude, '{"x":1}');
  ok(await run(box, { install: true }));
  const text = (await readFile(box.claude, "utf8")).replace('"x": 1,', '"x": 1.0,');
  assert.ok(text.includes('"x": 1.0,'));
  await writeFile(box.claude, text);
  const same = ok(await run(box, { install: true }));
  assert.equal(same.result, "unchanged");
  assert.equal(await readFile(box.claude, "utf8"), text);
  // Odinstalowanie zapisałoby plik → odmowa; klucz-indeks też jest stratny.
  assert.equal(((await run(box, { uninstall: true })).error as HooksRefusal).code, "lossy-json");
  await writeFile(box.claude, '{"b": 1, "0": 2}');
  assert.equal(((await run(box, { install: true })).error as HooksRefusal).code, "lossy-json");
});

test("--expect mismatch writes nothing", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump({ model: "opus" }));
  const preview = ok(await run(box));
  assert.match(preview.expect, /^[0-9a-f]{64}$/);
  // Claude Code zapisał coś między podglądem a zatwierdzeniem.
  await writeFile(box.claude, dump({ model: "sonnet" }));
  const before = await snapshot(box);
  const stale = await run(box, { install: true, expect: preview.expect });
  assert.equal(stale.code, 1, message(stale));
  assert.equal((stale.error as HooksRaceError).kind, "changed-since-preview");
  assert.deepEqual(await snapshot(box), before, "nic nie zapisano (poza pustym <dir>, O-13)");
  assert.deepEqual(await filesIn(box.client), []);
  // `expect` policzone przy braku pliku, potem plik powstał → to samo.
  const other = await sandbox(t);
  const absent = ok(await run(other));
  await writeFile(other.claude, "{}\n");
  assert.equal(((await run(other, { install: true, expect: absent.expect })).error as HooksRaceError).kind, "changed-since-preview");
  assert.equal(await readFile(other.claude, "utf8"), "{}\n");
  // Zmiana samego launchera po podglądzie też unieważnia `expect` (K0-15a: suma całego planu).
  const third = await sandbox(t);
  const p3 = ok(await run(third));
  await mkdir(third.client, { mode: 0o700 });
  await writeFile(third.launcher, "#!/bin/sh\n");
  assert.equal(((await run(third, { install: true, expect: p3.expect })).error as HooksRaceError).kind, "changed-since-preview");
});

test("--expect equals in preview and commit", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  await mkdir(dirname(box.codex));
  await writeFile(box.codex, "{}\n");
  const p1 = ok(await run(box, { codex: true }));
  const p2 = ok(await run(box, { codex: true }));
  assert.equal(p1.expect, p2.expect, "deterministyczne");
  const installed = ok(await run(box, { install: true, codex: true, expect: p1.expect }));
  assert.equal(installed.result, "installed");
  assert.equal(installed.expect, p1.expect, "ta sama suma w podglądzie i przy zapisie");
  // Po zapisie plan „bez zmian” ma inną sumę (inne bajty przed), a zapis z nią przechodzi.
  const p3 = ok(await run(box, { codex: true }));
  assert.notEqual(p3.expect, p1.expect);
  assert.equal(ok(await run(box, { install: true, codex: true, expect: p3.expect })).result, "unchanged");
  // Odinstalowanie: launcher „zostaje” po obu stronach sumy.
  const u = ok(await run(box, { uninstall: true, preview: true }));
  assert.equal(u.launcher.beforeSha256, u.launcher.afterSha256);
  assert.equal(ok(await run(box, { uninstall: true, expect: u.expect })).result, "uninstalled");
  await assert.rejects(runHooks(options(box, { install: true, expect: "xyz" }), { probe: NO_SERVER }), RangeError);
});

test("node missing is refused", async (t) => {
  const box = await sandbox(t);
  for (const extra of [{ install: true }, {}] as RunExtra[]) {
    const missing = await run(box, { ...extra, node: "/nie/ma/node" });
    assert.equal(missing.code, 2);
    assert.equal((missing.error as HooksRefusal).code, "node-missing");
    const noShim = await run(box, { ...extra, shim: join(box.root, "app/brak.cjs") });
    assert.equal((noShim.error as HooksRefusal).code, "shim-missing");
  }
  const notExec = join(box.root, "app/node-bez-x");
  await writeFile(notExec, "x", { mode: 0o600 });
  assert.equal(((await run(box, { install: true, node: notExec })).error as HooksRefusal).code, "node-missing");
  assert.equal(await fileExists(box.claude), false);
  // `strictRuntime: false` (hooks status, WP1-C8): bez odmowy, fakty w raporcie.
  const lax = ok(await run(box, { node: "/nie/ma/node", strictRuntime: false }));
  assert.deepEqual([lax.launcher.nodeOk, lax.launcher.shimOk], [false, true]);
  // Shim z innej wersji niż demon (nieprzebudowany dist/) — nie odmowa, `shimOk: false`.
  await writeFile(box.shim, "// inny shim\n");
  const stale = ok(await run(box, { install: true }));
  assert.deepEqual([stale.launcher.nodeOk, stale.launcher.shimOk], [true, false]);
  await assert.rejects(runHooks(options(box, { install: true, node: "node" }), { probe: NO_SERVER }), RangeError);
});

test("lone surrogate is escaped, NaN literal is bad json", async (t) => {
  const box = await sandbox(t);
  // O-10: samotny surogat w napisie — JS zapisuje ucieczkę `\udXXX` (poprawny JSON); Python kończył kodem 3.
  await writeFile(box.claude, '{"model": "\\ud800"}');
  ok(await run(box, { install: true }));
  const text = await readFile(box.claude, "utf8");
  assert.ok(text.includes('"model": "\\ud800"'), text.slice(0, 80));
  assert.equal(JSON.parse(text).model, "\ud800");
  // O-15: NaN/Infinity → kod 3 bad-json (Python je przyjmował).
  for (const literal of ["NaN", "Infinity", "-Infinity"]) {
    await writeFile(box.claude, `{"x": ${literal}}`);
    const bad = await run(box, { install: true });
    assert.equal(bad.code, 3, literal);
    assert.deepEqual([(bad.error as HooksStructureError).kind, (bad.error as HooksStructureError).code], ["bad-json", "syntax"]);
  }
});

test("refusal after lock leaves no lock file", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.local, dump({ hooks: { PermissionRequest: [legacyGroup("*")] } }));
  const refused = await run(box, { install: true });
  assert.equal(refused.code, 2);
  assert.equal(await fileExists(box.lock), false);
  // O-13: <dir> powstaje przed blokadą (0700), także gdy plan kończy się odmową.
  assert.equal(await mode(box.client), 0o700);
  assert.deepEqual(await filesIn(box.client), []);
  // Wyjątek w trakcie (zły JSON) też zwalnia blokadę.
  await writeFile(box.local, "{}");
  await writeFile(box.claude, "{zły");
  assert.equal((await run(box, { install: true })).code, 3);
  assert.equal(await fileExists(box.lock), false);
});

test("concurrent installs serialize on hooks.lock", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  const spans: Array<[number, number]> = [];
  let inside = 0;
  let maxInside = 0;
  // Sonda serwera działa pod blokadą: dwa przebiegi nie mogą być w niej naraz.
  const probe = async (): Promise<ServerProbe> => {
    inside += 1;
    maxInside = Math.max(maxInside, inside);
    const start = Date.now();
    await new Promise((r) => setTimeout(r, 150));
    spans.push([start, Date.now()]);
    inside -= 1;
    return { state: "none", hooks: null, claude: null };
  };
  const results = await Promise.all([1, 2, 3].map(() => attempt(runHooks(options(box, { install: true }), { probe }))));
  assert.deepEqual(results.map((r) => r.code), [0, 0, 0]);
  assert.equal(maxInside, 1, "nigdy dwa przebiegi pod blokadą naraz");
  assert.deepEqual(results.map((r) => r.report!.result).sort(), ["installed", "unchanged", "unchanged"]);
  assert.equal((await backups(box)).length, 1, "jedna kopia — drugi i trzeci zapis widzą już nowy plik");
  assert.equal(countOursCurrent(await readJsonFile(box.claude)), 13);
  assert.equal(await fileExists(box.lock), false);
  // Między procesami: blokada trzymana przez inny proces (ten sam protokół `open wx`) — czekamy i przechodzimy.
  const holder = spawn(process.execPath, ["-e", `
    const fs = require("node:fs");
    const fd = fs.openSync(process.argv[1], "wx", 0o600);
    fs.writeSync(fd, JSON.stringify({ pid: process.pid, startedAt: Date.now() }) + "\\n");
    fs.closeSync(fd);
    process.stdout.write("held\\n");
    setTimeout(() => { fs.unlinkSync(process.argv[1]); process.exit(0); }, 600);
  `, box.lock], { stdio: ["ignore", "pipe", "inherit"] });
  t.after(() => holder.kill("SIGKILL"));
  await new Promise<void>((resolve) => holder.stdout!.once("data", () => resolve()));
  const started = Date.now();
  const waited = ok(await run(box, { install: true, port: PORT + 1 }));
  assert.equal(waited.result, "installed");
  assert.ok(Date.now() - started >= 400, `czekał ${Date.now() - started} ms na zwolnienie przez inny proces`);
  assert.equal(await fileExists(box.lock), false);
});

/** pid procesu, który już się zakończył. */
async function deadPid(): Promise<number> {
  const child = spawn(process.execPath, ["-e", ""], { stdio: "ignore" });
  await new Promise((resolve) => child.on("exit", resolve));
  return child.pid!;
}

test("stale lock of dead pid is taken over", async (t) => {
  const box = await sandbox(t);
  await mkdir(box.client, { mode: 0o700 });
  await writeFile(box.lock, `${JSON.stringify({ pid: await deadPid(), startedAt: 1 })}\n`);
  const started = Date.now();
  const report = ok(await run(box, { install: true }));
  assert.equal(report.result, "installed");
  assert.ok(Date.now() - started < 1500, "przejęcie bez czekania na limit");
  assert.equal(await fileExists(box.lock), false, "po zapisie blokada zwolniona");
  // Plik bez czytelnej treści (pisarz padł między open a write): młody = żywy, stary = przejęty.
  await writeFile(box.lock, "");
  const young = await attempt(runHooks(options(box, { install: true }), { probe: NO_SERVER, lock: { timeoutMs: 300 } }));
  assert.equal(young.code, 1);
  assert.ok(young.error instanceof HooksLockedError);
  const old = new Date(Date.now() - 60_000);
  await utimes(box.lock, old, old);
  assert.equal(ok(await run(box, { install: true })).result, "unchanged");
  assert.equal(await fileExists(box.lock), false);
});

test("live lock times out after 2 s", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump({ model: "opus" }));
  const sleeper = spawn(process.execPath, ["-e", "setTimeout(() => {}, 20000)"], { stdio: "ignore" });
  t.after(() => sleeper.kill("SIGKILL"));
  await mkdir(box.client, { mode: 0o700 });
  const content = `${JSON.stringify({ pid: sleeper.pid, startedAt: Date.now() })}\n`;
  await writeFile(box.lock, content);
  const before = await snapshot(box);
  const started = Date.now();
  const result = await run(box, { install: true });
  const elapsed = Date.now() - started;
  assert.equal(result.code, 1);
  const error = result.error as HooksLockedError;
  assert.ok(error instanceof HooksLockedError);
  assert.equal(error.kind, "locked");
  assert.equal(error.holder?.pid, sleeper.pid);
  assert.ok(elapsed >= 1900 && elapsed < 4000, `po ${elapsed} ms`);
  assert.deepEqual(await snapshot(box), before, "nic nie zapisano, cudza blokada nietknięta");
  // Podgląd blokady nie bierze.
  assert.equal(ok(await run(box)).result, "preview");
});

test("uninstall --only claude leaves codex and its record", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump({ model: "opus" }));
  ok(await run(box, { install: true, codex: true }));
  const codexBytes = await readFile(box.codex);
  const stateBefore = await readJsonFile(box.state);
  assert.deepEqual(Object.keys(stateBefore.files), [box.codex, box.claude]);
  for (const codex of [false, true]) {
    const preview = ok(await run(box, { uninstall: true, preview: true, only: "claude", codex }));
    assert.deepEqual(preview.files.map((f) => f.target), ["claude"]);
  }
  const result = ok(await run(box, { uninstall: true, only: "claude" }));
  assert.deepEqual(result.removedFrom, [box.claude]);
  assert.deepEqual(await readJsonFile(box.claude), { model: "opus" });
  assert.deepEqual(await readFile(box.codex), codexBytes, "hooks.json Codexa nietknięty");
  const state = await readJsonFile(box.state);
  assert.deepEqual(Object.keys(state.files), [box.codex], "rekord Codexa zostaje, rekord Claude zdjęty");
  assert.deepEqual(state.files[box.codex], stateBefore.files[box.codex]);
  // Potem pełne odinstalowanie sprząta Codexa z jego rekordu.
  ok(await run(box, { uninstall: true }));
  assert.equal(await fileExists(box.codex), false);
  assert.equal(await fileExists(box.state), false);
  await assert.rejects(runHooks(options(box, { install: true, only: "claude" }), { probe: NO_SERVER }), RangeError);
});

test("race: plik zmieniony między kopią a zapisem → race, nic nie zapisano", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump({ model: "opus" }));
  const raced = await run(box, { install: true }, {
    beforeRecheck: async (path) => { if (path === box.claude) await writeFile(box.claude, dump({ model: "inny pisarz" })); },
  });
  assert.equal(raced.code, 1);
  assert.equal((raced.error as HooksRaceError).kind, "race");
  assert.equal(message(raced), `plik zmienił się w trakcie instalacji, spróbuj ponownie: ${box.claude}`);
  assert.deepEqual(await readJsonFile(box.claude), { model: "inny pisarz" }, "zapis innego pisarza zachowany");
  assert.equal(await fileExists(box.state), false, "stan nie zapisany");
  assert.equal(await fileExists(box.lock), false);
});

test("install-state.json: format Pythona w obie strony, wpisy tolerancyjnie, dowiązanie = odmowa", async (t) => {
  const box = await sandbox(t);
  await mkdir(box.client, { mode: 0o700 });
  // Tekst (nie literał obiektu): klucz "__proto__" musi być zwykłym kluczem, jak w Pythonie.
  await writeFile(box.state, '{"files": {"/a": {"file": true, "dir": 1, "hooks_key": "true", "events": ["Stop", 3, null, "Notification"]}, '
    + '"/b": {"events": null}, "/c": [], "/d": {}, "__proto__": {"file": true, "events": []}}, "extra": 1}');
  const state = await readState(box.state);
  assert.deepEqual([...state.files.keys()], ["/a", "/d", "__proto__"]);
  assert.deepEqual(state.files.get("/a"), { file: true, dir: false, hooks_key: false, events: ["Stop", "Notification"] });
  assert.deepEqual(state.files.get("/d"), { file: false, dir: false, hooks_key: false, events: [] });
  assert.equal(serializeState(state).toString("utf8"),
    '{\n  "files": {\n    "/a": {\n      "file": true,\n      "dir": false,\n      "hooks_key": false,\n      "events": [\n        "Stop",\n'
    + '        "Notification"\n      ]\n    },\n    "/d": {\n      "file": false,\n      "dir": false,\n      "hooks_key": false,\n'
    + '      "events": []\n    },\n    "__proto__": {\n      "file": true,\n      "dir": false,\n      "hooks_key": false,\n      "events": []\n    }\n  }\n}\n');
  for (const bad of ["{zły", "﻿{}", "[]", '{"files": []}']) {
    await writeFile(box.state, bad);
    assert.equal((await readState(box.state)).files.size, 0, bad);
  }
  await unlink(box.state);
  await symlink(join(box.root, "gdzie-indziej.json"), box.state);
  const linked = await run(box, { install: true });
  assert.equal(linked.code, 2);
  assert.equal(message(linked), `plik stanu jest dowiązaniem: ${box.state}`);
});

test("absolutePath: semantyka pathlib (. znika, .. zostaje, ~ i cwd), otherClaudeFiles bez duplikatów", () => {
  const ctx = { cwd: "/private/tmp", home: "/h" };
  const cases: Array<[string, string]> = [
    ["/a/./b//c/", "/a/b/c"], ["/a/../b", "/a/../b"], ["rel/./x", "/private/tmp/rel/x"], ["./", "/private/tmp"],
    ["", "/private/tmp"], ["~/x", "/h/x"], ["~", "/h"], ["~/", "/h"], ["//a/b", "//a/b"], ["///a", "/a"],
    ["/a/b/..", "/a/b/.."], ["a/../../b", "/private/tmp/a/../../b"], ["/", "/"],
  ];
  for (const [input, expected] of cases) assert.equal(absolutePath(input, ctx), expected, input);
  assert.equal(absolutePath("~/x", { cwd: "/w", home: "/h/" }), "/h/x");
  assert.equal(absolutePath("~/x", { cwd: "/w", home: "/" }), "/x");
  assert.equal(absolutePath("~", { cwd: "/w", home: "/" }), "/");
  assert.deepEqual(otherClaudeFiles("/c/settings.json", "/c/settings.local.json"), ["/c/settings.local.json"]);
  assert.deepEqual(otherClaudeFiles("/c/settings.local.json", "/c/settings.local.json"), ["/c/settings.json"]);
  assert.deepEqual(otherClaudeFiles("/c/x.json", "/d/./l.json"), ["/c/settings.json", "/c/settings.local.json", "/d/l.json"]);
  // `..` zostaje (jak `Path.parent / "settings.json"`): ten sam napis co plik zapisu = nie „inny plik”.
  assert.deepEqual(otherClaudeFiles("/a/c/../c/settings.json", "/a/c/settings.local.json"), ["/a/c/../c/settings.local.json", "/a/c/settings.local.json"]);
  assert.equal(childPath("/a/../b", "x"), "/a/../b/x");
  assert.equal(childPath("/", "x"), "/x");
});

test("ścieżki z ./ i ../ jak w Pythonie: ponowna instalacja bez fałszywego duplicate-set, `..` zostaje w poleceniu", async (t) => {
  const box = await sandbox(t);
  const claude = `${box.root}/./claude/../claude/settings.json`;
  const client = `${box.root}/x/../client`;
  const first = ok(await run(box, { install: true, claude, clientDir: client }));
  assert.equal(claudeFile(first).path, `${box.root}/claude/../claude/settings.json`);
  const second = ok(await run(box, { install: true, claude, clientDir: client }));
  assert.equal(second.result, "unchanged", "ten sam plik pod tą samą nazwą nie jest „innym plikiem” Claude");
  const data = await readJsonFile(box.claude);
  assert.equal(data.hooks.SessionStart[0].hooks[0].command, `MC_DOCK=2 /bin/sh ${box.root}/x/../client/dock-hook.sh --observe --agent claude --port ${PORT}`);
  assert.deepEqual(Object.keys((await readJsonFile(box.state)).files), [`${box.root}/claude/../claude/settings.json`]);
  assert.equal(second.launcher.path, `${box.root}/x/../client/dock-hook.sh`);
});

test("claude-config-dir: CLAUDE_CONFIG_DIR różny od katalogu pliku zapisu → ostrzeżenie, cel zapisu bez zmian", async (t) => {
  const box = await sandbox(t);
  const same = ok(await run(box, { env: { CLAUDE_CONFIG_DIR: dirname(box.claude) } }));
  assert.deepEqual(same.warnings.filter((w) => w.code === "claude-config-dir"), []);
  const other = ok(await run(box, { install: true, env: { CLAUDE_CONFIG_DIR: "/inny/katalog" } }));
  assert.deepEqual(other.warnings.filter((w) => w.code === "claude-config-dir").length, 1);
  assert.equal(await fileExists(box.claude), true, "zapis do --claude-settings mimo zmiennej");
  const calls: string[] = [];
  const viaLogin = ok(await attempt(runHooks({ ...options(box), env: undefined },
    { probe: NO_SERVER, loginVar: async (name) => { calls.push(name); return "/z/powloki"; } })));
  assert.deepEqual(calls, ["CLAUDE_CONFIG_DIR"]);
  assert.ok(viaLogin.warnings.some((w) => w.code === "claude-config-dir" && w.message.includes("/z/powloki")));
  const uninstall = ok(await run(box, { uninstall: true, env: { CLAUDE_CONFIG_DIR: "/inny" } }));
  assert.deepEqual(uninstall.warnings, [], "odinstalowanie nie sprawdza zmiennej");
});

test("hooks-lock: zwolnienie przy wyjątku, cudzej treści nie usuwa, parseHooksLock", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-hooks-lock-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const path = join(dir, "hooks.lock");
  await assert.rejects(withHooksLock(path, async () => { throw new Error("fn"); }), /fn/);
  assert.equal(await fileExists(path), false);
  const seen = await withHooksLock(path, async () => parseHooksLock(await readFile(path, "utf8")));
  assert.equal(seen?.pid, process.pid);
  // Plik podmieniony w trakcie (ktoś przejął) — zostaje.
  await withHooksLock(path, async () => { await writeFile(path, '{"pid": 1, "startedAt": 2}\n'); });
  assert.equal(await readFile(path, "utf8"), '{"pid": 1, "startedAt": 2}\n');
  await unlink(path);
  for (const bad of ["", "{", "[]", '{"pid": 0}', '{"pid": "1"}', '{"pid": 1.5}']) assert.equal(parseHooksLock(bad), null, bad);
  assert.deepEqual(parseHooksLock('{"pid": 7}'), { pid: 7, startedAt: 0 });
});

// ── Codex na ekranie Connect (podgląd, kopia, scalanie, Undo tylko Codexa) i zdania EN ──

test("codex from scratch — preview lists the new file, install creates it, Undo (only codex) deletes it", async (t) => {
  const box = await sandbox(t);
  const claudeBefore = dump({ model: "x" });
  await mkdir(dirname(box.claude), { recursive: true });
  await writeFile(box.claude, claudeBefore);
  const preview = ok(await run(box, { codex: true, lang: "en" }));
  assert.equal(preview.result, "preview");
  assert.equal(codexFile(preview)?.status, "new");
  assert.equal(codexFile(preview)?.statusText, "new file");
  assert.equal(codexFile(preview)?.changes.added.length, 6);
  assert.equal(codexFile(preview)?.changes.foreignKept, 0);
  assert.ok(codexFile(preview)?.diff, "podgląd niesie diff dla aplikacji");
  assert.ok(preview.summary.startsWith("Codex: add 6 entries. Claude: add 13 entries."), preview.summary);
  assert.ok(preview.summary.endsWith("In Codex, approve the hooks once with /hooks."), preview.summary);
  assert.equal(await fileExists(box.codex), false, "podgląd niczego nie zapisuje");

  const installed = ok(await run(box, { install: true, codex: true, lang: "en", expect: preview.expect }));
  assert.equal(installed.result, "installed");
  assert.deepEqual(installed.counts, { claude: 13, codex: 6 });
  assert.ok(installed.summary.includes("In Codex, approve the hooks once with /hooks."), installed.summary);
  assert.equal(await fileExists(box.codex), true);
  const again = ok(await run(box, { install: true, codex: true, lang: "en" }));
  assert.equal(again.result, "unchanged");
  assert.equal(again.summary, "The hooks are already installed. Nothing changed.");

  const undoPreview = ok(await run(box, { uninstall: true, preview: true, only: "codex", codex: true, lang: "en" }));
  assert.deepEqual(undoPreview.files.map((f) => [f.target, f.status]), [["codex", "delete"]], "Undo Codexa nie planuje pliku Claude");
  assert.equal(undoPreview.summary, "Codex: remove the file the installer created.");
  const claudeInstalled = await readFile(box.claude);
  const undo = ok(await run(box, { uninstall: true, only: "codex", codex: true, lang: "en" }));
  assert.equal(undo.result, "uninstalled");
  assert.deepEqual(undo.removedFrom, [box.codex]);
  assert.equal(undo.restartSessions, false, "plik Claude nietknięty — bez restartu sesji");
  assert.equal(undo.counts.claude, 13, "liczba wpisów Claude odczytana z pliku");
  assert.equal(await fileExists(box.codex), false, "plik utworzony przez instalator — usunięty");
  assert.equal(await fileExists(dirname(box.codex)), false, "pusty katalog utworzony przez instalator — usunięty");
  assert.deepEqual(await readFile(box.claude), claudeInstalled, "Claude nietknięty");
  assert.deepEqual(Object.keys((await readJsonFile(box.state)).files), [box.claude], "rekord Codexa zdjęty, Claude zostaje");
});

test("existing user codex hooks — kept, backed up once, no duplicates, Undo restores the exact bytes", async (t) => {
  const box = await sandbox(t);
  await mkdir(dirname(box.codex));
  const foreign = { hooks: { Stop: [{ hooks: [{ type: "command", command: "my-notify" }] }], SessionStart: [{ hooks: [{ type: "command", command: "my-start" }] }] } };
  const original = dump(foreign);
  await writeFile(box.codex, original);
  const preview = ok(await run(box, { codex: true, lang: "en" }));
  assert.equal(codexFile(preview)?.status, "change");
  assert.equal(codexFile(preview)?.changes.foreignKept, 2);
  assert.ok(preview.summary.includes("Codex: add 6 entries; your 2 own hooks stay unchanged."), preview.summary);
  ok(await run(box, { install: true, codex: true, lang: "en" }));
  ok(await run(box, { install: true, codex: true, lang: "en" }));
  const data = await readJsonFile(box.codex);
  for (const [event, groups] of Object.entries(data.hooks as Record<string, Array<{ hooks: unknown[] }>>)) {
    assert.ok(groups.filter((g) => isOurs(g.hooks[0])).length <= 1, `${event}: bez duplikatów`);
  }
  assert.deepEqual(data.hooks.Stop[0], foreign.hooks.Stop[0], "hook użytkownika na swoim miejscu");
  assert.deepEqual(data.hooks.SessionStart[0], foreign.hooks.SessionStart[0]);
  const copies = (await backups(box)).filter((p) => p.includes("hooks.json-"));
  assert.equal(copies.length, 1, "jedna kopia pliku Codexa (przed pierwszą zmianą)");
  assert.deepEqual(await readFile(copies[0]), original, "kopia = plik sprzed zmiany");
  const undo = ok(await run(box, { uninstall: true, only: "codex", codex: true, lang: "en" }));
  assert.ok(undo.summary.startsWith(`Hooks removed from: ${box.codex}.`), undo.summary);
  assert.deepEqual(await readFile(box.codex), original, "Undo przywraca plik bajt w bajt");
});

test("EN: no Polish in summary, warnings and file status texts by default", async (t) => {
  const box = await sandbox(t);
  await mkdir(dirname(box.codex));
  await writeFile(box.codex, dump({ hooks: { Stop: [{ hooks: [{ type: "command", command: "mine" }] }] } }));
  const polish = /[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]|hooki|tablicy|wpis|zostaje|bez zmian|pomijam/;
  const reports = [
    ok(await run(box, { codex: true, lang: null })),
    ok(await run(box, { install: true, codex: true, lang: null })),
    ok(await run(box, { install: true, codex: true, lang: null })),
    ok(await run(box, { uninstall: true, preview: true, lang: null })),
    ok(await run(box, { uninstall: true, lang: null })),
    ok(await run(box, { uninstall: true, lang: null })),
  ];
  for (const r of reports) {
    assert.doesNotMatch(r.summary, polish, r.summary);
    for (const w of r.warnings) assert.doesNotMatch(w.message, polish, w.message);
    for (const f of r.files) assert.doesNotMatch(f.statusText, polish, f.statusText);
    assert.doesNotMatch(r.launcher.statusText, polish);
    if (r.server) assert.doesNotMatch(r.server.note, polish, r.server.note);
  }
  const dup = await sandbox(t);
  ok(await run(dup, { install: true, claude: dup.local, lang: null }));
  const refused = await run(dup, { install: true, lang: null });
  assert.equal(refused.code, 2);
  assert.doesNotMatch(message(refused), polish, message(refused));
});

test("only: codex is uninstall-only", async (t) => {
  const box = await sandbox(t);
  await assert.rejects(runHooks(options(box, { install: true, only: "codex" })), RangeError);
});
