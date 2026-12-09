/** WP1-E10: wpięcie rutyn w `buildDaemonCoreDeps` (spec D2 v2 §9.2 `daemon.ts`; K0-13a, K0-19a): pliki w <dir>,
 *  `routines.enabled` z sekcji demona (brak klucza = wyłączone, zmiana na żywo przez `setProfile`), ta sama
 *  instancja `ClaudeCli` co `/api/health.claude`, detektor w katalogu sędziego, `paths.dir` wykluczony. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildDaemonCoreDeps } from "./daemon";
import { HostRegistry } from "./hosts";
import { resolveDockPaths } from "./paths";
import { ProcTable } from "./proc-table";
import { SettingsStore } from "./settings-store";

test("buildDaemonCoreDeps → routines: pliki history/routines w <dir>, enabled = settings.routinesEnabled, jeden ClaudeCli, tryb daemon", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mc-daemon-rt-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const paths = resolveDockPaths({ env: { MC_DOCK_DIR: dir, MC_DOCK_PORT: "47903" }, home: dir });
  const store = new SettingsStore(paths.settings);
  await store.init();
  const prevNotify = process.env.MC_DOCK_NOTIFY;
  process.env.MC_DOCK_NOTIFY = "0";
  const d = buildDaemonCoreDeps({ paths, store, table: new ProcTable({ run: async () => "" }), registry: new HostRegistry(), log: () => undefined });
  if (prevNotify === undefined) delete process.env.MC_DOCK_NOTIFY; else process.env.MC_DOCK_NOTIFY = prevNotify;
  t.after(() => d.registry?.stop());

  const r = d.routines!;
  assert.ok(r, "demon zawsze podaje zależności rutyn");
  assert.deepEqual(r.files, { history: paths.history, store: paths.routines });
  assert.equal(d.serverOptions?.mode, "daemon", "usługa powstaje tylko w trybie daemon (R20)");
  assert.equal(r.enabled(), false, "brak klucza routines.enabled = wyłączone (K0-13a)");
  await store.setProfile({ routines: { enabled: true } });
  assert.equal(r.enabled(), true, "getter czyta settings.json na żywo");
  assert.equal(r.claude, d.claudeVersion.cli, "jedna instancja Claude Code demona (K0-19a)");
  assert.equal(r.judgeCwd, paths.judgeCwd);
  assert.equal(r.home, paths.home);
  assert.deepEqual(r.exclude, [paths.dir]);
  assert.equal(typeof r.env, "function");
  assert.equal(d.notifier, null, "MC_DOCK_NOTIFY=0 → bez banerów (także rutyn)");
});
