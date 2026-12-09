// Official A2A TCK (a2aproject/a2a-tck) against the Multiplayer entrance in a sandbox, through the signing proxy.
//
//   node src/multiplayer/testing/tck.mjs --tck <a2a-tck checkout> --python <python with the TCK dependencies> [--level must]
//
// Nothing is installed by this script: the caller provides a TCK checkout and a Python environment (for example a venv in
// a temporary directory). Ports: the recipient, the test sender and their stand-ins take 47982–47987, the proxy 47988.
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../..');
const arg = (n, d = null) => { const i = process.argv.indexOf(n); return i >= 0 ? process.argv[i + 1] : d; };
const tckDir = arg('--tck') && resolve(arg('--tck'));
const py = arg('--python') && resolve(arg('--python'));
const level = arg('--level', 'must');
if (!tckDir || !py) { console.log('usage: tck.mjs --tck <dir> --python <python>'); process.exit(2); }
const tmp = mkdtempSync('/private/tmp/mp-tck-');
let lab = null;
let code = 1;
try {
  const { DOCKD_BUILD } = await import(pathToFileURL(join(root, 'esbuild.config.mjs')).href);
  const { build } = await import('esbuild');
  const out = join(tmp, 'tck-lab.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: [join(here, 'tck-proxy.ts')], outfile: out, logLevel: 'error' });
  const { startTckLab } = createRequire(import.meta.url)(out);
  lab = await startTckLab({ base: 47982, proxyPort: 47988 });
  // The TCK is a separate process; run it asynchronously so this process keeps serving the proxy.
  const { spawn } = await import('node:child_process');
  const child = spawn(py, ['run_tck.py', '--sut-host', 'http://127.0.0.1:47988', '--transport', 'http_json', '--level', level, '--', '-q', '-rfEs', '-p', 'no:cacheprovider'],
    { cwd: tckDir, stdio: 'inherit', env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1' } });
  code = await new Promise((r) => { child.on('exit', (c) => r(c ?? 1)); child.on('error', () => r(1)); });
  void spawnSync;
} finally {
  if (lab) await lab.close();
  rmSync(tmp, { recursive: true, force: true });
}
process.exit(code);
