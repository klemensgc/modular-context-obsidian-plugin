/** Krok 9/11: zapadka na synchroniczny spawn w kodzie runtime demona. Od kroku 11 bez wyjątków:
 *  host-app.ts (hostOfTable) i terminal-input.ts (tableDescendant) liczą na migawce ProcTable,
 *  a osascript/lsof/ps idą asynchronicznym execFile. Druga część sprawdza deps demona na danych. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readdir, readFile, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { buildDaemonCoreDeps } from "./daemon";
import { HostRegistry } from "./hosts";
import { ProcTable } from "./proc-table";
import { SettingsStore } from "./settings-store";
import { resolveDockPaths } from "./paths";

/** Pliki z synchronicznym spawnem — od kroku 11 żadne (zapadka obejmuje cały demon). */
const SYNC_SPAWN_ALLOWED: string[] = [];

async function findSrc(): Promise<string | null> {
  for (const c of [join(process.cwd(), "src"), join(process.cwd(), "packages/daemon/src")]) {
    try { if ((await stat(join(c, "daemon.ts"))).isFile()) return c; } catch {}
  }
  return null;
}

async function walk(dir: string, out: string[] = []): Promise<string[]> {
  for (const e of await readdir(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) { if (e.name !== "testing") await walk(p, out); }
    else if (e.name.endsWith(".ts") && !e.name.endsWith(".test.ts") && !e.name.endsWith(".d.ts")) out.push(p);
  }
  return out;
}

test("zapadka: execFileSync/spawnSync/execSync nigdzie w demonie (bez wyjątków)", async (t) => {
  const src = await findSrc();
  if (!src) return t.skip("nie znaleziono src (test spoza pakietu)");
  const re = /\b(execFileSync|spawnSync|execSync)\b/;
  const hits: string[] = [];
  for (const f of await walk(src)) if (re.test(await readFile(f, "utf8"))) hits.push(relative(src, f));
  assert.deepEqual(hits.sort(), [...SYNC_SPAWN_ALLOWED].sort());
});

const PS = [
  "    1     0 ??       Ss   10:00 /sbin/launchd",
  "  500     1 ??       S    10:00 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
  "  510   500 ttys003  Ss   10:00 login -pf x",
  "  511   510 ttys003  S    10:00 -zsh",
  "  512   511 ttys003  S+   09:00 claude",
].join("\n");

test("buildDaemonCoreDeps: hostOf i isLiveDescendant z ProcTable (bez ps na żądanie), refreshProcs, ścieżki i biny demona", async () => {
  const dir = await mkdtemp(join(tmpdir(), "mc-deps-"));
  await writeFile(join(dir, "settings.json"), JSON.stringify({ version: 1, bins: { claude: null } }));
  const paths = resolveDockPaths({ env: { MC_DOCK_DIR: dir, MC_DOCK_PORT: "47901" }, home: dir });
  const store = new SettingsStore(paths.settings);
  await store.init();
  let now = 1_000_000;
  let runs = 0;
  const table = new ProcTable({ run: async () => { runs++; return PS; }, now: () => now });
  await table.refresh();
  const deps = buildDaemonCoreDeps({ paths, store, table, registry: new HostRegistry(), log: () => undefined, now: () => now });
  try {
    assert.equal(typeof deps.hostOf, "function");
    assert.equal(typeof deps.isLiveDescendant, "function");
    assert.equal(typeof deps.refreshProcs, "function");
    assert.deepEqual(deps.hostOf!(512), { app: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app", tty: "/dev/ttys003", chain: [512, 511, 510, 500] });
    const before = runs;
    assert.deepEqual(deps.hostOf!(9999), { app: null, appPath: null, tty: null, chain: [9999] });
    assert.equal(runs, before + 1, "nieznany pid → odświeżenie w tle");
    assert.equal(deps.isLiveDescendant!(512, 500), true);
    assert.equal(deps.isLiveDescendant!(512, 9999), false);
    now += 3001;
    assert.equal(deps.isLiveDescendant!(512, 500), false, "nieświeża tabela = fail closed");
    await deps.refreshProcs!();
    assert.equal(deps.isLiveDescendant!(512, 500), true);
    assert.equal(deps.claudeBin, null, "bins.claude:null wyłącza CLI");
    assert.equal(deps.port, 47901);
    assert.equal(deps.judgeCacheFile, join(dir, "judge.json"));
    assert.equal(deps.sessionStatePath, join(dir, "state.json"));
    assert.equal(deps.registry!.file, join(dir, "sessions.json"));
    assert.equal(deps.serverOptions?.mode, "daemon");
    assert.equal(deps.auditDir, join(dir, "audit"));
    assert.equal(deps.persistence, store);
    const judge = deps.judgeFactory!(null, paths.judgeCache)!;
    assert.equal(judge.dir, join(dir, "judge-cwd"));
    judge.stop();
  } finally {
    deps.registry!.stop();
  }
});
