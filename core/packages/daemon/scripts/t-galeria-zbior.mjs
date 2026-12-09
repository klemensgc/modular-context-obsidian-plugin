// T-GALERIA-ZBIOR (Agent Gallery 2B, plan §2B krok 8): scenariusz na piaskownicy — ZMYŚLONE sesje (gen-galeria-sesje.mjs),
// zgoda → zbiór → szukanie → Recent (zimny odczyt) → plan → budowa vaultu → apply. Z `--big-mb N` generuje sztucznie duże pliki
// (N MB wyników narzędzi, linie ponad limit) i mierzy czas oraz pamięć (RSS, sterta) zbioru; na końcu kasuje piaskownicę.
// Model: domyślnie atrapa; `--real N` = najwyżej N prawdziwych wywołań `claude -p` (konto użytkownika) na tych samych
// ZMYŚLONYCH danych — do oceny jakości syntezy (wynik: drzewo vaultu na stdout). Nigdy na prawdziwych sesjach.
// Użycie (z packages/daemon): node scripts/t-galeria-zbior.mjs /private/tmp/mo-galeria-<x> [--big-mb 2048] [--real 5] [--keep]
import { build } from 'esbuild';
import { execFileSync } from 'node:child_process';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { join, resolve, dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { DOCKD_BUILD } from '../esbuild.config.mjs';

const HERE = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const argv = process.argv.slice(2);
const root = argv[0];
const opt = (n) => { const i = argv.indexOf(n); return i >= 0 ? argv[i + 1] : null; };
if (!root || !root.startsWith('/private/tmp/mo-galeria-')) { console.error('root must be under /private/tmp/mo-galeria-*'); process.exit(2); }
const bigMb = Number(opt('--big-mb') ?? 0);
const real = Math.min(6, Number(opt('--real') ?? 0));
mkdirSync(root, { recursive: true });

const entry = join(root, 'entry.ts');
writeFileSync(entry, `
export { PromptCollection } from ${JSON.stringify(join(HERE, 'src/core/glauka-prompts.ts'))};
export { RecentPrompts } from ${JSON.stringify(join(HERE, 'src/core/glauka-recent.ts'))};
export { Vault } from ${JSON.stringify(join(HERE, 'src/core/glauka-vault.ts'))};
export { dummyVaultModel } from ${JSON.stringify(join(HERE, 'src/core/glauka-vault-model.ts'))};
`);
const out = join(root, 'entry.cjs');
await build({ ...DOCKD_BUILD, entryPoints: [entry], outfile: out });
const m = await import(pathToFileURL(out).href);
const { generate } = await import(pathToFileURL(join(HERE, 'scripts/gen-galeria-sesje.mjs')).href);

const t0 = Date.now();
const g = generate(root, { bigMb });
console.log(`gen: ${Date.now() - t0} ms, expected prompts=${g.expected.prompts} commands=${g.expected.commands} big=${g.expected.bigHumans}`);
const du = execFileSync('du', ['-sm', g.home]).toString().split('\t')[0];
console.log(`dane: ${du} MB`);

const auto = join(root, 'autopilot');
let size = 0;
const c = new m.PromptCollection({ autopilotDir: auto, claudeDir: g.claude, codexDir: g.codex, onConsent: (on) => { size = on ? 50 : 0; } });
await c.setConsent({ excluded: [g.expected.privatePath] });
let peakRss = 0, peakHeap = 0;
const sample = setInterval(() => { const u = process.memoryUsage(); peakRss = Math.max(peakRss, u.rss); peakHeap = Math.max(peakHeap, u.heapUsed); }, 20);
const rss0 = process.memoryUsage().rss;
const t1 = Date.now();
await c.start({}); await c.wait();
clearInterval(sample); { const u = process.memoryUsage(); peakRss = Math.max(peakRss, u.rss); peakHeap = Math.max(peakHeap, u.heapUsed); }
const p = c.progress();
console.log(`zbiór: ${Date.now() - t1} ms, kept=${p.kept} found=${p.found} injected=${p.dropped.injected} dup=${p.dropped.duplicates} masked=${JSON.stringify(p.masked)}`);
console.log(`pamięć: RSS start ${(rss0 / 1048576).toFixed(0)} MB, szczyt ${(peakRss / 1048576).toFixed(0)} MB, sterta szczyt ${(peakHeap / 1048576).toFixed(0)} MB`);
const all = await c.readAll();
const want = g.expected.prompts + g.expected.commands;
console.log(`liczba: ${all.length} / zaszyte ${want} → ${all.length === want ? 'OK' : 'FAIL'}`);
const grep = (v) => { try { execFileSync('grep', ['-rlF', v, join(auto, 'prompts')]); return 1; } catch { return 0; } };
const raw = g.expected.secrets.reduce((a, v) => a + grep(v), 0);
console.log(`surowe sekrety i dane osobowe w prompts/: ${raw}`);

const r = new m.RecentPrompts({ collection: c, claudeDir: g.claude, codexDir: g.codex, size: async () => size, setSize: async (n) => { size = n; } });
const t2 = performance.now();
const w = await r.get({ n: 50 });
console.log(`Recent 50 zimny: ${(performance.now() - t2).toFixed(1)} ms, wpisów ${w.entries.length}, grup ${w.groups.length}`);
const t3 = performance.now(); await r.get({ n: 50 });
console.log(`Recent 50 z pamięci: ${(performance.now() - t3).toFixed(1)} ms`);

let realUsed = 0;
const model = real ? async (req) => {
  if (realUsed >= real) throw Object.assign(new Error('real cap'), { status: 429 });
  realUsed++;
  const outJson = execFileSync('claude', ['-p', '--model', 'sonnet', '--safe-mode', '--no-session-persistence', '--tools', '', '--disable-slash-commands', '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}',
    '--setting-sources', 'local', '--output-format', 'json', '--json-schema', JSON.stringify(req.schema), '--system-prompt', req.system], { input: JSON.stringify(req.input), cwd: root, timeout: 120000, maxBuffer: 4 << 20 });
  return JSON.parse(outJson.toString()).structured_output;
} : m.dummyVaultModel;
const v = new m.Vault({ autopilotDir: auto, collection: c, model });
console.log(`plan 30d: ${JSON.stringify(await v.plan({ scope: '30d' }))}`);
const t4 = Date.now();
await v.start({ scope: '30d' }, 'build'); await v.wait();
console.log(`budowa: ${Date.now() - t4} ms, job=${JSON.stringify(v.progress())}, prawdziwe wywołania=${realUsed}`);
if (v.progress().state === 'done') {
  const a = await v.apply();
  console.log(`apply: ${a.applied} plików`);
  console.log(execFileSync('find', [join(auto, 'vault'), '-name', '*.md', '-not', '-path', '*/.build/*']).toString().split('\n').map((l) => l.replace(auto + '/', '')).sort().join('\n'));
}
if (!argv.includes('--keep')) { rmSync(root, { recursive: true, force: true }); console.log('piaskownica usunięta'); }
