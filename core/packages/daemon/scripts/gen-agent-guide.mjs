// Instrukcja dla agenta: apps/macos/Resources/agent/AGENTS.md = wydruk `modularos guide` (bundel MODULAROS_BUILD
// z esbuild.config.mjs, uruchomiony tym samym Node). Jedno źródło: core/packages/shared/agent/operations.json
// i facts.md. `--check` porównuje plik z wydrukiem bajt w bajt (test usługi agent-ops/ops.test.ts); `--file
// <ścieżka>` sprawdza albo zapisuje inny plik (testy mutacji).
import { build } from 'esbuild';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { MODULAROS_BUILD } from '../esbuild.config.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const repo = resolve(root, '../../..');
export const GUIDE_OUT = join(repo, 'apps/macos/Resources/agent/AGENTS.md');

/** Wydruk `node modularos.cjs guide` ze świeżego bundla. */
export async function guideText() {
  const dir = mkdtempSync(join(tmpdir(), 'mo-agent-guide-'));
  try {
    const file = join(dir, 'modularos.cjs');
    await build({ ...MODULAROS_BUILD, outfile: file });
    const r = spawnSync(process.execPath, [file, 'guide'], { encoding: 'utf8', timeout: 60_000 });
    if (r.status !== 0) throw new Error(`modularos guide exited with ${r.status}: ${r.stderr}`);
    return r.stdout;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const i = process.argv.indexOf('--file');
  const file = i > 0 && process.argv[i + 1] ? resolve(process.argv[i + 1]) : GUIDE_OUT;
  const text = await guideText();
  if (process.argv.includes('--check')) {
    let cur = '';
    try { cur = readFileSync(file, 'utf8'); } catch {}
    if (cur !== text) { console.error('AGENTS.md is stale: run node scripts/gen-agent-guide.mjs'); process.exit(1); }
    console.log('AGENTS.md up to date');
  } else {
    writeFileSync(file, text);
    console.log(`written ${relative(repo, file)}`);
  }
}
