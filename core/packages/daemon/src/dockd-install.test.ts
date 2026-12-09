/** WP1-A2 (spec D5 v2 §8.5c, K0-03, K0-22d): `dockd install` (instalacja deweloperska) — node w pliście z
 *  `resolveHookNode` (`nodePath` z settings.json > `stableNodePath(process.execPath)`), plan kopii shima hooków do
 *  `<dir>/daemon/dock-hook.cjs`, odmowa przy niewykonywalnym `nodePath`, komunikat `dockd uninstall`.
 *  Prawdziwy bundel (`MC_DOCKD_BUNDLE`) wyłącznie z `--dry-run` w piaskownicy (`HOME`/`MC_DOCK_DIR` w katalogu
 *  tymczasowym, etykieta testowa) — bez `launchctl` i bez zapisu. Właściwej instalacji (launchd) test nie wykonuje:
 *  kopię shima sprawdza `installShimBeside` w `hooks/cli.test.ts`, a jej miejsce w `install()` — test źródła niżej
 *  (`main.ts` nie da się importować w teście: bundel testu ma `require.main === module`, więc uruchomiłby CLI).
 *  Odmowę w bundlu aplikacji (także `--dry-run`, bez `MC_DOCK_DEV`) sprawdza `dockd.integration.test.ts` (WP1-B4). */
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { chmod, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stableNodePath } from "./launchd";

const BUNDLE = process.env.MC_DOCKD_BUNDLE;
const skip = !BUNDLE || !existsSync(BUNDLE) ? "brak MC_DOCKD_BUNDLE (uruchom przez npm run test)"
  : process.platform !== "darwin" ? "tylko macOS (dockd install)" : false;
const LABEL = "com.modular-context.dock.test-a2";

interface Run { code: number | null; stdout: string; stderr: string }

/** `node dockd.cjs install --dry-run --label <testowa>` w piaskownicy `dir` (port nieużywany: dry-run nie łączy się). */
function dryRun(dir: string, extra: string[] = []): Promise<Run> {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [BUNDLE!, "install", "--dry-run", "--label", LABEL, ...extra], {
      env: { PATH: process.env.PATH, HOME: dir, MC_DOCK_DIR: dir, MC_DOCK_PORT: "47999", MC_DOCK_SYNC_TRIPWIRE: "1", MC_DOCK_NOTIFY: "0", LANG: "en_US.UTF-8" },
      stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    child.stdout.setEncoding("utf8").on("data", (c: string) => { stdout += c; });
    child.stderr.setEncoding("utf8").on("data", (c: string) => { stderr += c; });
    child.on("error", reject);
    child.on("close", (code) => resolve({ code, stdout, stderr }));
  });
}

/** Pierwszy element `ProgramArguments` plista (node). */
const plistNode = (out: string) => /<key>ProgramArguments<\/key><array><string>([^<]*)<\/string>/.exec(out)?.[1] ?? null;

test("dockd install --dry-run: node z nodePath w settings.json (resolveHookNode), plan shima obok kopii bundla, nic nie zapisane", { skip, timeout: 60_000 }, async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-dockd-install-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const node = join(dir, "node-22");
  await writeFile(node, "#!/bin/sh\nexit 0\n");
  await chmod(node, 0o755);
  const settings = JSON.stringify({ version: 1, bins: { claude: null }, nodePath: node });
  await writeFile(join(dir, "settings.json"), settings);
  const r = await dryRun(dir);
  assert.equal(r.code, 0, r.stderr);
  assert.equal(plistNode(r.stdout), node, "plist: node z nodePath (sekcja CLI settings.json)");
  assert.ok(r.stdout.includes(`# node → ${node} (nodePath z settings.json)\n`), r.stdout);
  assert.ok(r.stdout.includes(`# kopia bundla: ${BUNDLE} → ${join(dir, "daemon/dockd.cjs")}\n`));
  assert.ok(r.stdout.includes(`# shim hooków (osadzony w bundlu) → ${join(dir, "daemon/dock-hook.cjs")}\n`), "S dla dockd hooks install z <dir>/daemon/");
  assert.match(r.stdout, new RegExp(`<key>Label</key><string>${LABEL.replace(/\./g, "\\.")}</string>`));
  assert.deepEqual((await readdir(dir)).sort(), ["node-22", "settings.json"], "bez daemon/, Library/ i plików tymczasowych");
  assert.equal(await readFile(join(dir, "settings.json"), "utf8"), settings, "settings.json nietknięte");
});

test("dockd install --dry-run: bez nodePath (albo nieabsolutny) node = stableNodePath(process.execPath); nodePath niewykonywalny → odmowa 2", { skip, timeout: 60_000 }, async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-dockd-install-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const stable = await stableNodePath(process.execPath);
  for (const settings of [{ version: 1, bins: { claude: null } }, { version: 1, bins: { claude: null }, nodePath: "node" }]) {
    await writeFile(join(dir, "settings.json"), JSON.stringify(settings));
    const r = await dryRun(dir);
    assert.equal(r.code, 0, r.stderr);
    assert.equal(plistNode(r.stdout), stable, JSON.stringify(settings));
    assert.ok(r.stdout.includes(`# node → ${stable} (node uruchamiający dockd)\n`));
  }
  // nodePath wskazuje brakujący plik → kod 2 przed planem (plist z martwym node zapętliłby launchd).
  const gone = join(dir, "brak", "node");
  const settings = JSON.stringify({ version: 1, bins: { claude: null }, nodePath: gone });
  await writeFile(join(dir, "settings.json"), settings);
  const refused = await dryRun(dir);
  assert.equal(refused.code, 2);
  assert.equal(refused.stdout, "", "bez planu na stdout");
  assert.ok(refused.stderr.startsWith(`dockd install: nodePath z settings.json nie jest wykonywalnym plikiem: ${gone} `), refused.stderr);
  assert.deepEqual((await readdir(dir)).sort(), ["settings.json"]);
  assert.equal(await readFile(join(dir, "settings.json"), "utf8"), settings);
});

/** Źródło `main.ts` (runner demona: MC_DAEMON_ROOT; runner pluginu startuje z packages/plugin). */
function mainSource(): string {
  const file = [process.env.MC_DAEMON_ROOT, process.cwd(), join(process.cwd(), "../daemon")]
    .filter((d): d is string => !!d).map((d) => join(d, "src/main.ts")).find((f) => existsSync(f));
  assert.ok(file, "nie znaleziono src/main.ts");
  return readFileSync(file, "utf8");
}

/** Treść funkcji najwyższego poziomu `async function <name>(` do następnej deklaracji najwyższego poziomu. */
function topLevelFunction(source: string, name: string): string {
  const start = source.indexOf(`\nasync function ${name}(`);
  assert.ok(start >= 0, `brak funkcji ${name}`);
  const end = source.slice(start + 1).search(/\n(?:async function|function|export|const|interface) /);
  return end < 0 ? source.slice(start) : source.slice(start, start + 1 + end);
}

test("main.ts: kolejność w install() — odmowa bundla, node, plan --dry-run, kopia bundla, shim obok, dopiero launchctl; uninstall z komunikatem §8.5c", () => {
  const src = mainSource();
  const install = topLevelFunction(src, "install");
  const order = [
    "INSTALL_BUNDLE_REFUSAL", "readNodePathSetting(paths.settings)", "resolveHookNode(", "resolveBins()", "if (dryRun)", "return 0;",
    "rename(tmp, paths.bundle)", "installShimBeside(paths.bundle)", "writeFile(tmpPlist", 'launchctl(["bootout"', 'launchctl(["bootstrap"',
  ];
  const at = order.map((needle) => install.indexOf(needle));
  assert.deepEqual(order.filter((_n, i) => at[i] < 0), [], "każdy krok jest w install()");
  assert.deepEqual([...at].sort((a, b) => a - b), at, `kolejność kroków: ${order.join(" → ")}`);
  assert.equal(install.match(/installShimBeside\(/g)?.length, 1);
  assert.doesNotMatch(install.replace(/\/\/.*$/gm, ""), /stableNodePath\(/, "node plista przez resolveHookNode, nie wprost (komentarze pominięte)");
  const uninstall = topLevelFunction(src, "uninstall");
  assert.ok(uninstall.includes("UNINSTALL_MESSAGE + \"\\n\""), "dockd uninstall drukuje UNINSTALL_MESSAGE");
  assert.ok(src.includes('export const UNINSTALL_MESSAGE = "Demon wyłączony. Hooki zostają: dockd hooks uninstall.";'), "tekst spec D5 v2 §8.5c");
});
