/** Testy CLI `dockd hooks` (WP1-C6, spec D5 v2 §2.1–§2.4, §11.1 przypadki 13–23, §11.2 `argv`, `E2E przez
 *  MC_DOCKD_BUNDLE`, `tryb bundla`, `paths with dot and dotdot match python`; K0-02, K0-15, K0-15a, K0-15c).
 *  Przypadki 13–23 z `hooks/test-install-dock-hooks.py` w tej samej kolejności, ale przez `hooksMain` (tekst
 *  dla człowieka, kody wyjścia, JSON) — logikę planu i I/O sprawdza `install.test.ts` (WP1-C5). Piaskownica:
 *  katalog tymczasowy jako `HOME`, każda ścieżka flagą, sonda serwera atrapą (poza E2E, gdzie port 1 = nikt
 *  nie nasłuchuje). E2E i tryb bundla uruchamiają `node $MC_DOCKD_BUNDLE hooks …` jako proces. Bez `claude`.
 *  WP1-A2 (spec D5 v2 §8.5c, K0-22d): `installShimBeside` (shim obok kopii bundla z `dockd install`) i E2E: `dockd
 *  hooks install` z `<dir>/daemon/dockd.cjs` bez shima → `shim-missing`, po `installShimBeside` → `S` obok, `shimOk`. */
import test, { type TestContext } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { chmod, copyFile, lstat, mkdir, mkdtemp, readFile, readdir, rm, stat, symlink, unlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { stableNodePath } from "../launchd";
import { appLocationProblem, locateDockd, readNodePathSetting, resolveHookNode } from "../node-path";
import { HooksUsageError, hooksMain, installShimBeside, parseHooksArgs, type HooksCliDeps, type HooksCliIo } from "./cli";
import { backupLabel, runHooks, type HooksOptions, type ServerProbe } from "./install";
import { launcherScript } from "./launcher";
import { countOursCurrent, isOurs } from "./plan";
import HOOK_SHIM from "./shim-text";
import { CLAUDE_TABLE, hookSpec } from "./table";

const PORT = 47897;
const LEGACY = "MC_DESK_BOARD=1 /opt/homebrew/opt/python@3.14/bin/python /Users/x/.modular-context/dock/dock-hook.py --port 47823";
const SAFE_PATH = /^[A-Za-z0-9_@%+=:,./-]+$/;
const HEX64 = /^[0-9a-f]{64}$/;
const NOW = Date.UTC(2026, 9, 25, 20, 15, 0, 123);

// ── Piaskownica ───────────────────────────────────────────────────────────────────────────

interface Box {
  root: string; home: string; claude: string; local: string; codex: string; client: string;
  launcher: string; state: string; script: string; shim: string; node: string;
}

/** Instalacja deweloperska: `dockd.cjs` (atrapa, nieistniejąca — poza trybem bundla) i `dock-hook.cjs` w `app/`. */
async function sandbox(t: TestContext, prefix = "mc-cli-test-"): Promise<Box> {
  const root = await mkdtemp(join(tmpdir(), prefix));
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.match(root, SAFE_PATH);
  await mkdir(join(root, "claude"));
  await mkdir(join(root, "app"));
  const shim = join(root, "app/dock-hook.cjs");
  await writeFile(shim, HOOK_SHIM);
  const client = join(root, "client");
  return {
    root, home: join(root, "home"), claude: join(root, "claude/settings.json"), local: join(root, "claude/settings.local.json"),
    codex: join(root, "codex/hooks.json"), client, launcher: join(client, "dock-hook.sh"), state: join(client, "install-state.json"),
    script: join(root, "app/dockd.cjs"), shim, node: process.execPath,
  };
}

const NO_SERVER = async (): Promise<ServerProbe> => ({ state: "none", hooks: null, claude: null });

interface CliResult { code: number; stdout: string; stderr: string }

interface CliCall { port?: number; claude?: string; local?: string; node?: string | null; env?: Record<string, string>; deps?: HooksCliDeps; paths?: boolean }

/** `dockd hooks <argv…>` w procesie z flagami ścieżek piaskownicy (`paths: false` = bez nich, z domyślnych env). */
async function cli(box: Box, argv: string[], call: CliCall = {}): Promise<CliResult> {
  let stdout = "";
  let stderr = "";
  const io: HooksCliIo = {
    stdout: (s) => { stdout += s; }, stderr: (s) => { stderr += s; },
    // Zdania wyniku po polsku (MC_DOCK_LANG=pl), jak w portowanych testach Pythona; angielski domyślny: render/status.test.
    env: { HOME: box.home, MC_DOCK_LANG: "pl", ...call.env }, cwd: box.root, script: box.script, execPath: process.execPath,
  };
  const flags = call.paths === false ? [] : [
    "--claude-settings", call.claude ?? box.claude, "--claude-local-settings", call.local ?? box.local,
    "--codex-hooks", box.codex, "--client-dir", box.client, "--port", String(call.port ?? PORT),
  ];
  const node = call.node === undefined ? box.node : call.node;
  if (argv[0] === "install" && node !== null) flags.push("--node", node);
  const code = await hooksMain([...argv, ...flags], io, { now: () => NOW, probe: NO_SERVER, ...call.deps });
  return { code, stdout, stderr };
}

const json = (r: CliResult): Record<string, any> => {
  assert.equal(r.stderr, "", "stderr pusty przy --json");
  return JSON.parse(r.stdout);
};

const ok = (r: CliResult) => assert.equal(r.code, 0, r.stdout + r.stderr);

/** Bajty wszystkich plików w piaskownicy (bez dowiązań) — do „nic nie zapisano”. */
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

async function backups(box: Box): Promise<string[]> {
  const dir = join(box.client, "backups");
  if (!existsSync(dir)) return [];
  return (await readdir(dir)).filter((n) => n.endsWith(".bak")).sort().map((n) => join(dir, n));
}

const mode = async (p: string) => (await stat(p)).mode & 0o777;
const dump = (data: unknown) => Buffer.from(`${JSON.stringify(data, null, 2)}\n`, "utf8");
const legacyGroup = (matcher: string) => ({ matcher, hooks: [{ type: "command", command: LEGACY, timeout: 620 }] });

function foreignFixture(): Record<string, unknown> {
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

// ── Parser (§2.1, §11.2 `argv`) ───────────────────────────────────────────────────────────

test("argv: odrzucone wywołania kończą się kodem 2 (error.kind usage)", async (t) => {
  const box = await sandbox(t);
  const hex = "a".repeat(64);
  const bad: string[][] = [
    [], ["--preview"], ["install", "--preview"], ["install", "--python", "/usr/bin/python"], ["install", "--install"], ["--uninstall"],
    ["frobnicate"], ["install", "uninstall"], ["install", "extra"], ["status", "--dry-run"], ["status", "--expect", hex], ["status", "--only", "claude"],
    ["uninstall", "--only", "kodeks"], ["install", "--only", "codex"], ["install", "--only", "claude"], ["uninstall", "--node", "/x/node"], ["install", "--expect", "xyz"],
    ["install", "--expect", hex.toUpperCase()], ["install", "--port", "0"], ["install", "--port", "70000"], ["install", "--port", "+5"],
    ["install", "--port", "4e4"], ["install", "--port"], ["install", "--json=1"], ["install", "--claude-settings="], ["install", "-x"],
  ];
  for (const argv of bad) {
    assert.throws(() => parseHooksArgs(argv), HooksUsageError, JSON.stringify(argv));
    const r = await cli(box, [...argv, "--json"], { paths: false, node: null });
    assert.equal(r.code, 2, JSON.stringify(argv));
    const d = json(r);
    assert.deepEqual([d.result, d.exitCode, d.error.kind, d.error.code], ["error", 2, "usage", "usage"], JSON.stringify(argv));
  }
  assert.equal((await snapshot(box.root)).size, 1, "nic nie zapisano (tylko dock-hook.cjs piaskownicy)");
});

test("argv: formy flag, ostatnia wygrywa, flagi przed poleceniem", () => {
  const a = parseHooksArgs(["--json", "install", "--port=47999", "--port", "47998", "--codex", "--dry-run", "--node=/a/node", "--expect", "b".repeat(64)]);
  assert.deepEqual(
    [a.command, a.json, a.port, a.codex, a.dryRun, a.node, a.expect, a.only],
    ["install", true, 47998, true, true, "/a/node", "b".repeat(64), null]);
  const u = parseHooksArgs(["uninstall", "--only=claude", "--claude-settings", "/x/s.json", "--force-offline"]);
  assert.deepEqual([u.command, u.only, u.claudeSettings, u.forceOffline, u.node], ["uninstall", "claude", "/x/s.json", true, null]);
  const s = parseHooksArgs(["status", "--json", "--codex", "--node", "/n", "--client-dir", "d", "--port", "65535"]);
  assert.deepEqual([s.command, s.codex, s.node, s.clientDir, s.port], ["status", true, "/n", "d", 65535]);
});

test("--node: ścieżka względna albo brak pliku → odmowa node-missing (2), nic nie zapisano", async (t) => {
  const box = await sandbox(t);
  for (const node of ["node", "./bin/node", join(box.root, "nie/ma/node")]) {
    const r = await cli(box, ["install", "--json"], { node });
    assert.equal(r.code, 2, node);
    const d = json(r);
    assert.deepEqual([d.result, d.error.kind, d.error.code], ["refused", "refusal", "node-missing"], node);
  }
  const text = await cli(box, ["install", "--dry-run"], { node: "rel/node" });
  assert.equal(text.code, 2);
  assert.match(text.stderr, /^ODMOWA: --node musi być ścieżką absolutną/);
  assert.equal((await snapshot(box.root)).size, 1);
});

test("cli: MC_DOCK_PORT i MC_DOCK_DIR są domyślnymi --port i --client-dir (O-8), flagi wygrywają", async (t) => {
  const box = await sandbox(t);
  const env = {
    MC_DOCK_DIR: join(box.root, "dock"), MC_DOCK_PORT: "47998",
    MC_DOCK_CLAUDE_SETTINGS: box.claude, MC_DOCK_CODEX_DIR: join(box.root, "codex"),
  };
  const d = json(await cli(box, ["install", "--dry-run", "--json", "--codex"], { paths: false, env }));
  assert.equal(d.result, "preview");
  assert.equal(d.launcher.path, join(box.root, "dock/dock-hook.sh"));
  assert.deepEqual(d.files.map((f: any) => f.path), [box.codex, box.claude]);
  assert.equal(d.server.url, "http://127.0.0.1:47998");
  assert.ok(d.files[1].diff.includes("http://127.0.0.1:47998/hook/decide"));
  assert.ok(d.files[1].diff.includes(`/bin/sh ${join(box.root, "dock/dock-hook.sh")} --observe --agent claude --port 47998`));
  const flagged = json(await cli(box, ["install", "--dry-run", "--json", "--port", "47997", "--client-dir", box.client], { paths: false, env }));
  assert.equal(flagged.server.url, "http://127.0.0.1:47997");
  assert.equal(flagged.launcher.path, box.launcher);
  const badPort = await cli(box, ["install", "--dry-run", "--json"], { paths: false, env: { ...env, MC_DOCK_PORT: "80" } });
  assert.equal(badPort.code, 2, "zły MC_DOCK_PORT = błąd użycia");
  assert.equal(json(badPort).error.kind, "usage");
});

// ── Przypadki 13–23 z test-install-dock-hooks.py ──────────────────────────────────────────

test("dry-run writes nothing and shows diff", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  const before = await snapshot(box.root);
  const r = await cli(box, ["install", "--dry-run"]);
  ok(r);
  assert.ok(r.stdout.includes(`=== ${box.claude} (zmiana)\n`));
  assert.ok(r.stdout.includes(`--- ${box.claude} · hooks (teraz)\n+++ ${box.claude} · hooks (po zapisie)\n`), "diff poddrzewa hooks (O-7)");
  assert.match(r.stdout, /^-\s+"command": "MC_DESK_BOARD=1 /m);
  assert.match(r.stdout, new RegExp(`^\\+\\s+"url": "http://127\\.0\\.0\\.1:${PORT}/hook/decide"`, "m"));
  assert.ok(r.stdout.includes(`launcher: ${box.launcher} (nowy) node ${box.node} shim ${box.shim}\n`));
  assert.ok(r.stdout.endsWith("Podgląd — nic nie zapisano. Zatwierdź: dockd hooks install\n"));
  assert.ok(!r.stdout.includes('"FOO"') && !r.stdout.includes('"model"'), "bez sąsiednich kluczy w diffie");
  assert.deepEqual(await snapshot(box.root), before);
  assert.ok(!existsSync(box.client), "podgląd nie tworzy <dir>");
  ok(await cli(box, ["install"]));
  const again = await cli(box, ["install", "--dry-run"]);
  assert.ok(again.stdout.includes("(bez zmian)"));
  assert.ok(again.stdout.includes("(aktualny)"));
});

test("permissions", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump(foreignFixture()));
  await chmod(box.claude, 0o644);
  ok(await cli(box, ["install", "--codex"]));
  for (const p of [box.claude, box.codex, box.launcher, box.state, ...(await backups(box))]) assert.equal(await mode(p), 0o600, p);
  for (const p of [box.client, join(box.client, "backups")]) assert.equal(await mode(p), 0o700, p);
  assert.ok(!existsSync(join(box.client, "hooks.lock")), "hooks.lock nie zostaje");
});

test("backup bytes and name", async (t) => {
  const box = await sandbox(t);
  const original = Buffer.from(dump(foreignFixture()).toString("utf8").split("  ").join("    "), "utf8");
  await writeFile(box.claude, original);
  const r = await cli(box, ["install"]);
  ok(r);
  const list = await backups(box);
  assert.equal(list.length, 1);
  const tag = backupLabel(box.claude);
  assert.match(list[0].split("/").pop() as string, new RegExp(`^${tag.replace(".", "\\.")}-\\d{8}T\\d{6}\\.\\d{6}Z\\.bak$`));
  assert.ok(list[0].endsWith("-20261025T201500.123000Z.bak"), "znacznik z zegara deps.now");
  assert.ok((await readFile(list[0])).equals(original));
  assert.equal(await readFile(`${list[0]}.path`, "utf8"), `${box.claude}\n`);
  assert.ok(r.stdout.includes(`Kopia zapasowa: ${list[0]}\n`), "tekst wskazuje kopię");
  await writeFile(box.local, dump({ model: "x" }));
  ok(await cli(box, ["uninstall"]));
  ok(await cli(box, ["install"], { claude: box.local, local: box.local }));
  const names = (await backups(box)).map((p) => p.split("/").pop() as string);
  assert.ok(names.some((n) => n.startsWith("settings.local.json-")), names.join(","));
});

test("changed launcher is backed up and diff paths clean", async (t) => {
  const box = await sandbox(t);
  await mkdir(box.client, { mode: 0o700 });
  const old = Buffer.from("# stary launcher v1\n");
  await writeFile(box.launcher, old);
  await writeFile(box.claude, dump(foreignFixture()));
  const preview = await cli(box, ["install", "--dry-run"]);
  assert.ok(preview.stdout.includes(`launcher: ${box.launcher} (zmieniony) node `));
  assert.ok(!preview.stdout.includes("a//"));
  assert.ok(preview.stdout.includes(`--- ${box.claude} · hooks (teraz)`));
  ok(await cli(box, ["install"]));
  const copies = (await backups(box)).filter((p) => (p.split("/").pop() as string).startsWith("dock-hook.sh-"));
  assert.equal(copies.length, 1);
  assert.ok((await readFile(copies[0])).equals(old));
  assert.equal(await mode(copies[0]), 0o600);
  // Inny --node (np. aplikacja przeniesiona): launcher `zmieniony`, pliki ustawień bez zmian, druga kopia.
  const other = join(box.root, "app/node");
  await writeFile(other, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  const moved = json(await cli(box, ["install", "--dry-run", "--json"], { node: other }));
  assert.equal(moved.launcher.status, "change");
  assert.deepEqual(moved.files.map((f: any) => f.status), ["unchanged"]);
  ok(await cli(box, ["install"], { node: other }));
  assert.equal(await readFile(box.launcher, "utf8"), launcherScript(other, box.shim));
  assert.equal((await backups(box)).filter((p) => (p.split("/").pop() as string).startsWith("dock-hook.sh-")).length, 2);
});

test("port change leaves single set", async (t) => {
  const box = await sandbox(t);
  ok(await cli(box, ["install"]));
  ok(await cli(box, ["install"], { port: 47899 }));
  const data = JSON.parse(await readFile(box.claude, "utf8"));
  assert.equal(countOursCurrent(data), 13);
  const text = JSON.stringify(data);
  assert.ok(!text.includes(`:${PORT}/`));
  assert.ok(!text.includes(`--port ${PORT}`));
  assert.ok(text.includes("http://127.0.0.1:47899/hook/decide"));
});

test("bad json and symlink", async (t) => {
  const box = await sandbox(t);
  for (const [content, kind] of [["{nie json", "bad-json"], ['{"hooks": []}', "bad-structure"], ['{"hooks": {"Stop": [{"matcher": "x"}]}}', "bad-structure"]] as const) {
    await writeFile(box.claude, content);
    const r = await cli(box, ["install"]);
    assert.equal(r.code, 3, content);
    assert.match(r.stderr, /^BŁĄD: /, content);
    const d = json(await cli(box, ["install", "--json"]));
    assert.deepEqual([d.result, d.exitCode, d.error.kind], ["error", 3, kind], content);
  }
  await writeFile(box.claude, "{nie json");
  assert.match((await cli(box, ["install"])).stderr, new RegExp(`^BŁĄD: uszkodzony JSON w ${box.claude}: SyntaxError\n$`), "O-4");
  await writeFile(box.claude, Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from("{}")]));
  const bom = await cli(box, ["install"]);
  assert.equal(bom.code, 3);
  assert.ok(bom.stderr.includes(": BOM"), bom.stderr);
  const bomDoc = json(await cli(box, ["install", "--json"]));
  assert.deepEqual([bomDoc.error.kind, bomDoc.error.code, bomDoc.error.path], ["bad-json", "bom", box.claude]);
  await unlink(box.claude);
  const target = join(box.root, "real.json");
  await writeFile(target, "{}");
  await symlink(target, box.claude);
  const linked = await cli(box, ["install"]);
  assert.equal(linked.code, 2);
  assert.ok(linked.stderr.includes("dowiązaniem"), linked.stderr);
  assert.equal(await readFile(target, "utf8"), "{}");
  assert.equal((await cli(box, ["install"], { port: 70000 })).code, 2);
  // + dowiązanie jako launcher → 2 (O-2: launcher zamiast kopii shima).
  await unlink(box.claude);
  await mkdir(box.client, { recursive: true, mode: 0o700 });
  await symlink(target, box.launcher);
  const launcherLink = json(await cli(box, ["install", "--json"]));
  assert.deepEqual([launcherLink.exitCode, launcherLink.error.code], [2, "symlink"]);
  assert.equal((await lstat(box.launcher)).isSymbolicLink(), true);
});

test("resolveHookNode: --node > nodePath > stableNodePath(execPath)", async (t) => {
  const cellar = "/opt/homebrew/Cellar/node/26.5.0/bin/node";
  const real = async (p: string) => (p === "/opt/homebrew/bin/node" || p === cellar ? cellar : p);
  assert.equal(await resolveHookNode({ flag: "/a/node", nodePath: "/b/node", execPath: cellar, realpath: real }), "/a/node");
  assert.equal(await resolveHookNode({ flag: "/a/node", execPath: cellar, bundle: true, realpath: real }), "/a/node");
  assert.equal(await resolveHookNode({ nodePath: "/b/node", execPath: "/X.app/Contents/Helpers/node", bundle: true, realpath: real }),
    "/X.app/Contents/Helpers/node", "tryb bundla: bez --node execPath, nodePath pominięty");
  assert.equal(await resolveHookNode({ nodePath: "/b/node", execPath: cellar, realpath: real }), "/b/node");
  assert.equal(await resolveHookNode({ nodePath: "rel/node", execPath: cellar, realpath: real }), "/opt/homebrew/bin/node",
    "nodePath nieabsolutny pominięty");
  assert.equal(await resolveHookNode({ execPath: cellar, realpath: real }), "/opt/homebrew/bin/node",
    "stableNodePath: dowiązanie Homebrew zamiast Cellar, bez realpath wyniku");
  assert.equal(await resolveHookNode({ execPath: "/usr/local/n/node", realpath: real }), "/usr/local/n/node");
  assert.equal(await resolveHookNode({ execPath: cellar, realpath: real }), await stableNodePath(cellar, real));

  // Przez CLI: `nodePath` z <dir>/settings.json (sekcja CLI, K0-13a), tylko odczyt.
  const box = await sandbox(t);
  const fake = join(box.root, "app/node");
  await writeFile(fake, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  await mkdir(box.client, { recursive: true, mode: 0o700 });
  const settings = join(box.client, "settings.json");
  await writeFile(settings, JSON.stringify({ version: 1, nodePath: fake, bins: { claude: null } }));
  assert.equal(await readNodePathSetting(settings), fake);
  assert.equal(json(await cli(box, ["install", "--dry-run", "--json"], { node: null })).launcher.node, fake);
  assert.equal(json(await cli(box, ["install", "--dry-run", "--json"])).launcher.node, box.node, "--node wygrywa z nodePath");
  await writeFile(settings, "{zepsuty");
  const fallback = json(await cli(box, ["install", "--dry-run", "--json"], { node: null }));
  assert.equal(fallback.launcher.node, await stableNodePath(process.execPath));
  assert.deepEqual((await readdir(box.client)).sort(), ["settings.json"], "uszkodzony settings.json nie jest przemianowany");
  assert.equal(await readNodePathSetting(join(box.root, "nie-ma.json")), null);
});

test("server preflight", async (t) => {
  const probe = (state: ServerProbe["state"]) => async (): Promise<ServerProbe> =>
    ({ state, hooks: state === "old" || state === "none" ? null : { observed: 0 }, claude: null });
  const box = await sandbox(t);
  const before = await snapshot(box.root);
  const refused = await cli(box, ["install"], { deps: { probe: probe("old") } });
  assert.equal(refused.code, 2, refused.stdout + refused.stderr);
  assert.ok(refused.stderr.includes("bez tras /hook/* (stary kod tablicy)"));
  assert.ok(refused.stderr.includes("--force-offline"));
  assert.deepEqual(await snapshot(box.root), before, "odmowa old-server nic nie zapisuje");
  const preview = await cli(box, ["install", "--dry-run"], { deps: { probe: probe("old") } });
  ok(preview);
  assert.ok(preview.stdout.includes(`serwer: na porcie ${PORT} działa serwer bez tras /hook/*`));
  const refusedJson = json(await cli(box, ["install", "--json"], { deps: { probe: probe("old") } }));
  assert.deepEqual([refusedJson.result, refusedJson.error.code], ["refused", "old-server"]);
  const forced = await cli(box, ["install", "--force-offline"], { deps: { probe: probe("old") } });
  ok(forced);
  assert.ok(forced.stderr.includes(`ostrzeżenie: na porcie ${PORT} działa serwer bez tras`));
  const fresh = await sandbox(t);
  const claude = { path: "/u/.local/bin/claude", version: "2.1.310", minOk: true };
  const good = await cli(fresh, ["install"], { deps: { probe: async () => ({ state: "ok", hooks: { observed: 0 }, claude }) } });
  ok(good);
  assert.equal(good.stderr, "");
  const goodJson = json(await cli(fresh, ["install", "--json"], { deps: { probe: async () => ({ state: "ok", hooks: { observed: 0 }, claude }) } }));
  assert.deepEqual(goodJson.server, { ok: true, url: `http://127.0.0.1:${PORT}`, state: "ok" });
  assert.deepEqual(goodJson.claude, claude, "claude z /api/health przekazane do JSON");
  assert.deepEqual(goodJson.warnings, []);
  const stale = await cli(fresh, ["install"], { deps: { probe: probe("stale") } });
  ok(stale);
  assert.ok(stale.stderr.includes(`ostrzeżenie: na porcie ${PORT} działa starszy kod tablicy`));
  const unknown = await cli(fresh, ["install"], { deps: { probe: probe("unknown") } });
  ok(unknown);
  assert.ok(unknown.stderr.includes("nie potwierdził wersji"));
  const none = await cli(fresh, ["install"]);
  ok(none);
  assert.ok(none.stderr.includes(`ostrzeżenie: na porcie ${PORT} nic nie nasłuchuje`));
  assert.deepEqual(json(await cli(fresh, ["install", "--json"])).warnings.map((w: any) => w.code), ["server-none"]);
});

const PRE_S0_TABLE = [hookSpec("PreToolUse", "AskUserQuestion|ExitPlanMode", "decide", 620), ...CLAUDE_TABLE];

/** Instalacja tabelą sprzed S0 w procesie (jak `_install_pre_s0` w Pythonie): plik ustawień + install-state.json. */
async function installPreS0(box: Box): Promise<void> {
  const opts: HooksOptions = {
    command: "install", dryRun: false, forceOffline: true, table: PRE_S0_TABLE, claudeSettings: box.claude, claudeLocalSettings: box.local,
    codexHooks: box.codex, clientDir: box.client, port: PORT, node: box.node, shim: box.shim, cwd: box.root, home: box.home, env: {},
  };
  await runHooks(opts, { probe: NO_SERVER, now: () => NOW });
  const data = JSON.parse(await readFile(box.claude, "utf8"));
  assert.equal(countOursCurrent(data), 14);
  assert.equal(data.hooks.PreToolUse.at(-1).matcher, "AskUserQuestion|ExitPlanMode");
}

test("migration from pre-S0 install", async (t) => {
  const originals: Record<string, unknown>[] = [
    { model: "x" },
    { model: "x", hooks: { PreToolUse: [{ matcher: "Write", hooks: [{ type: "command", command: "obcy" }] }] } },
    { hooks: { PreToolUse: [] } },
  ];
  for (const original of originals) {
    const box = await sandbox(t);
    await writeFile(box.claude, dump(original));
    await installPreS0(box);
    const before = await snapshot(box.root);
    const preview = await cli(box, ["install", "--dry-run"]);
    ok(preview);
    assert.match(preview.stdout, /^-\s+"matcher": "AskUserQuestion\|ExitPlanMode"/m);
    assert.deepEqual(await snapshot(box.root), before, "podgląd nic nie zapisuje");
    const removed = json(await cli(box, ["install", "--dry-run", "--json"])).files[0].changes.removed;
    assert.deepEqual(removed, ["PreToolUse"]);
    ok(await cli(box, ["install"]));
    const data = JSON.parse(await readFile(box.claude, "utf8"));
    assert.equal(countOursCurrent(data), 13);
    assert.ok(!JSON.stringify(data).includes("AskUserQuestion|ExitPlanMode"));
    const hooks = (original as { hooks?: Record<string, unknown> }).hooks;
    if (hooks && "PreToolUse" in hooks) assert.deepEqual(data.hooks.PreToolUse, hooks.PreToolUse, "cudze PreToolUse zostaje");
    else assert.ok(!("PreToolUse" in data.hooks), "zdarzenie utworzone przez instalator znika");
    const state = JSON.parse(await readFile(box.state, "utf8"));
    assert.ok(!state.files[box.claude].events.includes("PreToolUse"));
    assert.ok((await cli(box, ["install"])).stdout.includes("bez zmian"));
    ok(await cli(box, ["uninstall"]));
    assert.ok((await readFile(box.claude)).equals(dump(original)), JSON.stringify(original));
  }
});

test("migration without install-state", async (t) => {
  const foreign = [{ matcher: "Write", hooks: [{ type: "command", command: "obcy" }] }];
  for (const original of [{ model: "x" }, { model: "x", hooks: { PreToolUse: foreign } }] as Record<string, unknown>[]) {
    const box = await sandbox(t);
    await writeFile(box.claude, dump(original));
    await installPreS0(box);
    await unlink(box.state);
    ok(await cli(box, ["install"]));
    const data = JSON.parse(await readFile(box.claude, "utf8"));
    assert.equal(countOursCurrent(data), 13);
    assert.ok(!JSON.stringify(data).includes("AskUserQuestion|ExitPlanMode"));
    if ("hooks" in original) assert.deepEqual(data.hooks.PreToolUse, foreign, "cudze PreToolUse zostaje");
    else assert.ok(!("PreToolUse" in data.hooks), "puste po naszym wpisie zdarzenie znika");
    const state = JSON.parse(await readFile(box.state, "utf8"));
    assert.ok(!state.files[box.claude].events.includes("PreToolUse"));
    assert.ok((await cli(box, ["install"])).stdout.includes("bez zmian"));
    ok(await cli(box, ["uninstall"]));
    const after = existsSync(box.claude) ? JSON.parse(await readFile(box.claude, "utf8")) : {};
    assert.equal(countOursCurrent(after), 0);
    assert.ok(!JSON.stringify(after).includes("X-MC-Dock-Install"));
    assert.equal(after.model, "x");
    assert.deepEqual(after.hooks?.PreToolUse ?? [], "hooks" in original ? foreign : []);
  }
});

test("isOurs recognition", () => {
  assert.equal(isOurs({ type: "command", command: LEGACY }), true);
  assert.equal(isOurs({ type: "command", command: "MC_DOCK=2 /bin/sh /y/dock-hook.sh --observe" }), true);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:1/hook/observe", headers: { "X-MC-Dock-Install": "2" } }), true);
  assert.equal(isOurs({ type: "http", url: "http://127.0.0.1:1/hook/observe", headers: { "X-MC-Dock": "1" } }), false, "cudzy http bez nagłówka instalacji");
  assert.equal(isOurs({ type: "http", url: "http://localhost:1/hook/observe", headers: { "X-MC-Dock-Install": "2" } }), false);
  assert.equal(isOurs({ type: "command", command: "echo MC_DOCK=2 " }), false);
});

// ── Odmowy, --expect, blokada, I/O (§2.2, §2.4, §2.7, §3.3) ───────────────────────────────

test("odmowa duplicate-set: hint to argv bez nazwy programu, wykonany usuwa wpisy bez ruszania Codexa (D5-17)", async (t) => {
  const box = await sandbox(t);
  ok(await cli(box, ["install", "--codex"]));
  const codexBefore = await readFile(box.codex);
  ok(await cli(box, ["uninstall", "--only", "claude"]));
  assert.ok((await readFile(box.codex)).equals(codexBefore), "uninstall --only claude nie rusza Codexa");
  ok(await cli(box, ["install"], { claude: box.local }));
  const refused = await cli(box, ["install", "--json"]);
  assert.equal(refused.code, 2);
  const d = json(refused);
  assert.equal(d.error.code, "duplicate-set");
  assert.deepEqual(d.error.hint, ["hooks", "uninstall", "--only", "claude", "--claude-settings", box.local]);
  const text = await cli(box, ["install"]);
  assert.ok(text.stderr.includes(`dockd hooks uninstall --only claude --claude-settings ${box.local}`), "tekst z nazwą programu (O-3)");
  // Aplikacja: [node, dockd.cjs, ...hint] + --dry-run --json (diff), potem zapis z --expect; `hint[0]` = podkomenda dockd.
  assert.equal(d.error.hint[0], "hooks");
  const argvOfHint: string[] = d.error.hint.slice(1);
  const hintFlags = ["--claude-local-settings", box.local, "--codex-hooks", box.codex, "--client-dir", box.client, "--port", String(PORT)];
  let stdout = "";
  const io: Partial<HooksCliIo> = { stdout: (s) => { stdout += s; }, stderr: () => undefined, env: { HOME: box.home }, cwd: box.root, script: box.script };
  assert.equal(await hooksMain([...argvOfHint, "--dry-run", "--json", ...hintFlags], io, { probe: NO_SERVER }), 0);
  const preview = JSON.parse(stdout);
  assert.deepEqual(preview.files.map((f: any) => [f.path, f.status]), [[box.local, "delete"]], "tylko plik z hint, bez Codexa");
  stdout = "";
  assert.equal(await hooksMain([...argvOfHint, "--json", "--expect", preview.expect, ...hintFlags], io, { probe: NO_SERVER, now: () => NOW }), 0);
  assert.equal(JSON.parse(stdout).result, "uninstalled");
  assert.ok((await readFile(box.codex)).equals(codexBefore));
  ok(await cli(box, ["install"]));
});

test("--expect: zmiana po podglądzie → changed-since-preview (1), nic nie zapisano", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump({ model: "opus" }));
  const preview = json(await cli(box, ["install", "--dry-run", "--json"]));
  assert.match(preview.expect, HEX64);
  await writeFile(box.claude, dump({ model: "sonnet" }));
  const before = await snapshot(box.root);
  const r = await cli(box, ["install", "--json", "--expect", preview.expect]);
  assert.equal(r.code, 1);
  const d = json(r);
  assert.deepEqual([d.result, d.error.kind, d.error.code], ["error", "changed-since-preview", "changed-since-preview"]);
  assert.deepEqual(await snapshot(box.root), before);
  const again = json(await cli(box, ["install", "--dry-run", "--json"]));
  const written = json(await cli(box, ["install", "--json", "--expect", again.expect]));
  assert.deepEqual([written.result, written.expect], ["installed", again.expect]);
  const text = await cli(box, ["uninstall", "--expect", "0".repeat(64)]);
  assert.equal(text.code, 1);
  assert.match(text.stderr, /^BŁĄD: pliki hooków zmieniły się od podglądu/);
});

test("blokada zajęta przez żywy proces → locked (1)", async (t) => {
  const box = await sandbox(t);
  await mkdir(box.client, { mode: 0o700 });
  const lock = join(box.client, "hooks.lock");
  await writeFile(lock, `${JSON.stringify({ pid: process.pid, startedAt: 1 })}\n`);
  const r = await cli(box, ["install", "--json"], { deps: { lock: { timeoutMs: 150, retryMs: 25 } } });
  assert.equal(r.code, 1);
  const d = json(r);
  assert.deepEqual([d.error.kind, d.error.code, d.error.path], ["locked", "locked", lock]);
  assert.ok(existsSync(lock), "cudza blokada zostaje");
  assert.ok(!existsSync(box.claude));
});

test("błąd I/O: BŁĄD: <kod>: <ścieżka> (1), bez strerror", async (t) => {
  const box = await sandbox(t);
  await writeFile(box.claude, dump({ model: "opus" }));
  await chmod(box.claude, 0o000);
  t.after(() => chmod(box.claude, 0o600).catch(() => undefined));
  const r = await cli(box, ["install", "--dry-run"]);
  assert.equal(r.code, 1);
  assert.equal(r.stderr, `BŁĄD: EACCES: ${box.claude}\n`);
  const d = json(await cli(box, ["install", "--dry-run", "--json"]));
  assert.deepEqual([d.result, d.exitCode, d.error.kind, d.error.code, d.error.path], ["error", 1, "io", "EACCES", box.claude]);
});

test("paths with dot and dotdot match python", async (t) => {
  const box = await sandbox(t);
  const rel = "./claude/./../claude//settings.json";
  const d = json(await cli(box, ["install", "--json"], { claude: rel, local: "claude/settings.local.json" }));
  assert.equal(d.result, "installed");
  assert.equal(d.files[0].path, `${box.root}/claude/../claude/settings.json`, "`.` i puste składniki znikają, `..` zostaje (pathlib)");
  const state = JSON.parse(await readFile(box.state, "utf8"));
  assert.deepEqual(Object.keys(state.files), [`${box.root}/claude/../claude/settings.json`]);
  assert.equal(json(await cli(box, ["install", "--json"], { claude: rel, local: "claude/settings.local.json" })).result, "unchanged",
    "ta sama ścieżka nie jest „innym plikiem” Claude");
});

// ── Tryb bundla (D5-18, K0-02, K0-15a) ────────────────────────────────────────────────────

test("appLocationProblem i locateDockd", async () => {
  const id = async (p: string) => p;
  const at = (app: string, node: string, home = "/Users/x") => appLocationProblem({ app, node, home, realpath: id });
  assert.equal(await at("/Applications/moduleONE.app", "/Applications/moduleONE.app/Contents/Helpers/node"), null);
  assert.equal(await at("/Users/x/Applications/moduleONE.app", "/Users/x/Applications/moduleONE.app/Contents/Helpers/node"), null);
  assert.match(await at("/Volumes/moduleONE/moduleONE.app", "/Volumes/moduleONE/moduleONE.app/Contents/Helpers/node") ?? "", /aplikacja/);
  assert.match(await at("/private/var/folders/x/AppTranslocation/A1/d/moduleONE.app", "/Applications/n") ?? "", /aplikacja/);
  assert.match(await at("/Applications/AppTranslocation/x.app", "/Applications/x.app/n") ?? "", /aplikacja/, "/AppTranslocation/ odpada");
  assert.match(await at("/Applications/moduleONE.app", "/opt/homebrew/bin/node") ?? "", /^node dla hooków/);
  assert.match(await at("/Users/y/Applications/moduleONE.app", "/Users/y/Applications/moduleONE.app/n") ?? "", /aplikacja/, "cudzy HOME");
  assert.match(await at("/Applications.old/m.app", "/Applications.old/m.app/n") ?? "", /aplikacja/, "prefiks z ukośnikiem");
  const symlinked = await appLocationProblem({ app: "/Applications/m.app", node: "/Applications/m.app/n", home: "/Users/x",
    realpath: async (p) => (p === "/Applications/m.app/n" ? "/tmp/n" : p) });
  assert.match(symlinked ?? "", /^node dla hooków.*\/tmp\/n$/, "node sprawdzany po realpath");
  const bundled = await locateDockd("/Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs", id);
  assert.deepEqual(bundled, { script: "/Applications/moduleONE.app/Contents/Resources/daemon/dockd.cjs",
    shim: "/Applications/moduleONE.app/Contents/Resources/daemon/dock-hook.cjs", bundleApp: "/Applications/moduleONE.app" });
  assert.equal((await locateDockd("/repo/packages/daemon/dist/dockd.cjs", id)).bundleApp, null);
  const viaLink = await locateDockd("/Users/x/bin/dockd.cjs", async () => "/Applications/m.app/Contents/Resources/daemon/dockd.cjs");
  assert.deepEqual([viaLink.bundleApp, viaLink.shim], ["/Applications/m.app", "/Users/x/bin/dock-hook.cjs"], "bundel po realpath, S bez realpath");
});

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const noBundle = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)" : false;

function runBundle(script: string, args: string[], env: Record<string, string>, cwd: string): Promise<CliResult> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [script, ...args], {
      cwd, env: { PATH: process.env.PATH ?? "/usr/bin:/bin", ...env }, stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8").on("data", (c: string) => { stdout += c; });
    child.stderr.setEncoding("utf8").on("data", (c: string) => { stderr += c; });
    child.on("error", reject);
    child.on("close", (code) => resolve({ code: code ?? -1, stdout, stderr }));
  });
}

/** Kopia `dockd.cjs` + `dock-hook.cjs` z katalogu `MC_DOCKD_BUNDLE` w `<app>/Contents/Resources/daemon/` i atrapa
 *  `<app>/Contents/Helpers/node` (CLI tylko sprawdza, że jest wykonywalna). */
async function fakeApp(app: string, withShim = true): Promise<{ script: string; node: string; shim: string }> {
  const daemon = join(app, "Contents/Resources/daemon");
  await mkdir(daemon, { recursive: true });
  await mkdir(join(app, "Contents/Helpers"), { recursive: true });
  const script = join(daemon, "dockd.cjs");
  const shim = join(daemon, "dock-hook.cjs");
  await copyFile(BUNDLE as string, script);
  if (withShim) await copyFile(join(dirname(BUNDLE as string), "dock-hook.cjs"), shim);
  const node = join(app, "Contents/Helpers/node");
  await writeFile(node, "#!/bin/sh\nexit 0\n", { mode: 0o755 });
  return { script, node, shim };
}

test("E2E przez MC_DOCKD_BUNDLE: podgląd nic nie zapisuje, shim osadzony == dock-hook.cjs (K0-15c), pełna sekwencja", { skip: noBundle }, async (t) => {
  const root = await mkdtemp(join(tmpdir(), "mc-cli-e2e-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const s = join(root, "s.json");
  const flags = ["--claude-settings", s, "--client-dir", join(root, "d"), "--port", "1"];
  const env = { HOME: root };
  const bundle = BUNDLE as string;
  const preview = await runBundle(bundle, ["hooks", "install", "--dry-run", "--json", ...flags], env, root);
  assert.equal(preview.code, 0, preview.stderr);
  const p = json(preview);
  assert.deepEqual([p.schema, p.command, p.result, p.exitCode], [1, "install", "preview", 0]);
  assert.match(p.expect, HEX64);
  assert.equal(p.launcher.shim, join(dirname(bundle), "dock-hook.cjs"), "S = dock-hook.cjs obok dockd.cjs");
  assert.equal(p.launcher.shimOk, true, "sha256(dock-hook.cjs obok bundla) == sha256(BUNDLED_SHIM w dockd.cjs)");
  assert.equal(p.launcher.nodeOk, true);
  assert.deepEqual(await readdir(root), [], "w HOME brak nowych plików");
  const text = await runBundle(bundle, ["hooks", "install", "--dry-run", ...flags], env, root);
  assert.equal(text.code, 0);
  assert.ok(text.stdout.endsWith("Podgląd — nic nie zapisano. Zatwierdź: dockd hooks install\n"));
  const installed = json(await runBundle(bundle, ["hooks", "install", "--json", "--expect", p.expect, ...flags], env, root));
  assert.deepEqual([installed.result, installed.exitCode, installed.expect], ["installed", 0, p.expect]);
  assert.equal(countOursCurrent(JSON.parse(await readFile(s, "utf8"))), 13);
  const unchanged = json(await runBundle(bundle, ["hooks", "install", "--json", ...flags], env, root));
  assert.equal(unchanged.result, "unchanged");
  const removed = json(await runBundle(bundle, ["hooks", "uninstall", "--json", ...flags], env, root));
  assert.deepEqual([removed.result, removed.exitCode], ["uninstalled", 0]);
  assert.ok(!existsSync(s), "s.json wraca do stanu sprzed (brak pliku)");
  // Zmieniony shim obok bundla → shimOk: false (plik z innej wersji niż osadzony tekst).
  const copy = join(root, "dist");
  await mkdir(copy);
  await copyFile(bundle, join(copy, "dockd.cjs"));
  await writeFile(join(copy, "dock-hook.cjs"), `${HOOK_SHIM}// inna wersja\n`);
  const stale = json(await runBundle(join(copy, "dockd.cjs"), ["hooks", "install", "--dry-run", "--json", ...flags], env, root));
  assert.deepEqual([stale.result, stale.launcher.shimOk], ["preview", false]);
  const usage = await runBundle(bundle, ["hooks", "--preview"], env, root);
  assert.equal(usage.code, 2);
  assert.ok(usage.stderr.includes("użycie: dockd hooks install"));
  const top = await runBundle(bundle, [], env, root);
  assert.equal(top.code, 2);
  assert.ok(top.stderr.includes("dockd hooks <install|uninstall|status>"), "USAGE dockd zna hooks");
});

test("tryb bundla: install odmawia app-location poza Aplikacjami; uninstall działa wszędzie; MC_DOCK_DEV=1; brak shima", { skip: noBundle }, async (t) => {
  const root = await mkdtemp(join(tmpdir(), "mc-cli-bundle-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const home = join(root, "home");
  await mkdir(home);
  // Wszystkie ścieżki flagami: domyślne z długiego HOME w katalogu tymczasowym przekroczyłyby limit sun_path
  // sprawdzany przez resolveDockPaths (host.sock), zanim dojdzie do odmowy, której dotyczy test.
  const flags = ["--claude-settings", join(root, "s.json"), "--claude-local-settings", join(root, "l.json"),
    "--codex-hooks", join(root, "codex/hooks.json"), "--client-dir", join(root, "d"), "--port", "1"];
  const out = await fakeApp(join(root, "X.app"));
  const env = { HOME: home };
  for (const extra of [[], ["--node", out.node]]) {
    const r = await runBundle(out.script, ["hooks", "install", "--dry-run", "--json", ...extra, ...flags], env, root);
    assert.equal(r.code, 2, r.stdout);
    const d = json(r);
    assert.deepEqual([d.result, d.error.code], ["refused", "app-location"], JSON.stringify(extra));
    assert.match(d.error.message, /^Przenieś moduleONE do folderu Aplikacje/);
  }
  const removal = json(await runBundle(out.script, ["hooks", "uninstall", "--json", ...flags], env, root));
  assert.deepEqual([removal.result, removal.exitCode], ["nothing-to-remove", 0], "odinstalowanie z DMG ma się udać");
  const dev = json(await runBundle(out.script, ["hooks", "install", "--dry-run", "--json", "--node", out.node, ...flags], { ...env, MC_DOCK_DEV: "1" }, root));
  assert.deepEqual([dev.result, dev.launcher.node, dev.launcher.shim, dev.launcher.shimOk], ["preview", out.node, out.shim, true], "MC_DOCK_DEV=1 (K0-15a)");

  // Aplikacja w <HOME>/Applications: z --node z bundla przechodzi; bez --node node = execPath spoza Aplikacji.
  const inside = await fakeApp(join(home, "Applications/moduleONE.app"));
  const good = json(await runBundle(inside.script, ["hooks", "install", "--dry-run", "--json", "--node", inside.node, ...flags], env, root));
  assert.deepEqual([good.result, good.launcher.node, good.launcher.shim, good.launcher.shimOk], ["preview", inside.node, inside.shim, true]);
  const written = json(await runBundle(inside.script, ["hooks", "install", "--json", "--node", inside.node, "--expect", good.expect, ...flags], env, root));
  assert.equal(written.result, "installed");
  assert.equal(await readFile(join(root, "d/dock-hook.sh"), "utf8"), launcherScript(inside.node, inside.shim));
  const noFlag = json(await runBundle(inside.script, ["hooks", "install", "--dry-run", "--json", ...flags], env, root));
  assert.equal(noFlag.error.code, "app-location");
  assert.match(noFlag.error.message, /node dla hooków leży poza folderem Aplikacje/);

  // Brak dock-hook.cjs obok dockd.cjs → shim-missing (także w trybie deweloperskim).
  const bare = await fakeApp(join(root, "Y.app"), false);
  const missing = json(await runBundle(bare.script, ["hooks", "install", "--dry-run", "--json", "--node", bare.node, ...flags], { ...env, MC_DOCK_DEV: "1" }, root));
  assert.deepEqual([missing.exitCode, missing.error.code, missing.error.path], [2, "shim-missing", bare.shim]);
});

// ── WP1-A2: shim obok kopii bundla z `dockd install` (spec D5 v2 §8.5c, K0-22d) ─────────────────────────────

test("installShimBeside: <dir>/daemon/dock-hook.cjs = shim osadzony, 0600, atomowo; te same bajty bez zapisu; zły tryb i dowiązanie naprawione", async (t) => {
  const root = await mkdtemp(join(tmpdir(), "mc-cli-shim-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  const daemon = join(root, "dock/daemon");
  await mkdir(daemon, { recursive: true, mode: 0o700 });
  const script = join(daemon, "dockd.cjs");
  const shim = join(daemon, "dock-hook.cjs");
  assert.deepEqual(await installShimBeside(script), { path: shim, written: true });
  assert.equal(await readFile(shim, "utf8"), HOOK_SHIM);
  assert.equal((await stat(shim)).mode & 0o777, 0o600);
  assert.deepEqual(await readdir(daemon), ["dock-hook.cjs"], "bez plików tymczasowych (dockd.cjs nie jest wymagany obok)");
  const mtime = (await stat(shim)).mtimeMs;
  assert.deepEqual(await installShimBeside(script), { path: shim, written: false }, "te same bajty i tryb → bez zapisu");
  assert.equal((await stat(shim)).mtimeMs, mtime);
  // Stara treść (np. shim poprzedniej wersji) → nadpisana.
  await writeFile(shim, `${HOOK_SHIM}// stara wersja\n`);
  assert.equal((await installShimBeside(script)).written, true);
  assert.equal(await readFile(shim, "utf8"), HOOK_SHIM);
  // Te same bajty, ale 0644 → zapis z 0600.
  await chmod(shim, 0o644);
  assert.equal((await installShimBeside(script)).written, true);
  assert.equal((await stat(shim)).mode & 0o777, 0o600);
  // Dowiązanie (np. do dist/) → zastąpione zwykłym plikiem; cel dowiązania nietknięty.
  const target = join(root, "dist-dock-hook.cjs");
  await writeFile(target, HOOK_SHIM, { mode: 0o644 });
  await unlink(shim);
  await symlink(target, shim);
  assert.equal((await installShimBeside(script)).written, true);
  assert.ok((await lstat(shim)).isFile());
  assert.equal((await stat(target)).mode & 0o777, 0o644);
  // Tekst jawnie podany (wołający z innym bundlem).
  assert.deepEqual(await installShimBeside(join(root, "x/dockd.cjs"), "// inny\n"), { path: join(root, "x/dock-hook.cjs"), written: true });
  assert.equal(await readFile(join(root, "x/dock-hook.cjs"), "utf8"), "// inny\n");
});

test("E2E: dockd hooks install z <dir>/daemon/dockd.cjs — bez shima obok shim-missing; po installShimBeside S obok, shimOk, bajty = dist/dock-hook.cjs", { skip: noBundle }, async (t) => {
  const root = await mkdtemp(join(tmpdir(), "mc-cli-a2-"));
  t.after(() => rm(root, { recursive: true, force: true }));
  // Układ po `dockd install` (instalacja deweloperska): kopia bundla w <dir>/daemon/dockd.cjs (MC_DOCK_DIR = <root>/dock).
  const dir = join(root, "dock");
  const daemon = join(dir, "daemon");
  await mkdir(daemon, { recursive: true, mode: 0o700 });
  const script = join(daemon, "dockd.cjs");
  await copyFile(BUNDLE as string, script);
  const flags = ["--claude-settings", join(root, "s.json"), "--claude-local-settings", join(root, "l.json"),
    "--codex-hooks", join(root, "codex/hooks.json"), "--port", "1"];
  const env = { HOME: root, MC_DOCK_DIR: dir };
  const before = json(await runBundle(script, ["hooks", "install", "--dry-run", "--json", ...flags], env, root));
  assert.deepEqual([before.exitCode, before.error.code, before.error.path], [2, "shim-missing", join(daemon, "dock-hook.cjs")], "stan sprzed A2");

  assert.deepEqual(await installShimBeside(script), { path: join(daemon, "dock-hook.cjs"), written: true });
  assert.deepEqual(await readFile(join(daemon, "dock-hook.cjs")), await readFile(join(dirname(BUNDLE as string), "dock-hook.cjs")),
    "te same bajty co dock-hook.cjs obok bundla (dist/)");
  const preview = json(await runBundle(script, ["hooks", "install", "--dry-run", "--json", ...flags], env, root));
  assert.deepEqual([preview.result, preview.exitCode], ["preview", 0]);
  assert.deepEqual([preview.launcher.shim, preview.launcher.shimOk, preview.launcher.nodeOk], [join(daemon, "dock-hook.cjs"), true, true]);
  const installed = json(await runBundle(script, ["hooks", "install", "--json", "--expect", preview.expect, ...flags], env, root));
  assert.equal(installed.result, "installed");
  assert.equal(await readFile(join(dir, "dock-hook.sh"), "utf8"), launcherScript(installed.launcher.node, join(daemon, "dock-hook.cjs")),
    "launcher <dir>/dock-hook.sh wskazuje shim obok kopii bundla");
  const status = json(await runBundle(script, ["hooks", "status", "--json", ...flags], env, root));
  assert.equal(status.launcher.shimOk, true);
  assert.equal(status.error?.code === "shim-missing" || status.error?.code === "shim-mismatch", false, JSON.stringify(status.error));
});
