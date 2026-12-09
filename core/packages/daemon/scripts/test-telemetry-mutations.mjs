// Uprząż mutacyjna telemetrii: bundluje src/telemetry/telemetry-mutations.test.ts tak jak scripts/test.mjs
// i uruchamia go. Test wyłącza po kolei każdą regułę walidatora, czyściciela, ramek i filtra linii; zielony
// wynik przy wyłączonej regule oznacza regułę bez testu, który jej pilnuje.
import { build } from 'esbuild';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { DOCKD_BUILD } from '../esbuild.config.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const dir = mkdtempSync(join(tmpdir(), 'tel-mut-'));
try {
  const out = join(dir, 'mut.test.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: [join(root, 'src/telemetry/telemetry-mutations.test.ts')], outfile: out, });
  const r = spawnSync(process.execPath, ['--test', '--test-reporter=spec', out], { stdio: 'inherit', env: { ...process.env, MC_DAEMON_ROOT: root } });
  process.exitCode = r.status ?? 1;
} finally { rmSync(dir, { recursive: true, force: true }); }
