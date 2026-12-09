// Sprawdza wiersze raportów instalatora walidatorem usługi (ten sam kod, który czyta kolejkę i składa paczkę):
//   node sprawdz-raporty.mjs <katalog roboczy> [--kolejka <outbox.jsonl>]… [--zadania <plik treści żądań>]… [--token <t>]
//                            [--nadawca installer|updater]
// Wiersz kolejki przechodzi checkRow (kształt, znane zdarzenie, nadawca z --nadawca, schemat, trucizna); każda koperta
// z żądania przechodzi validateEvent, a api_key równa się podanemu tokenowi. Kod 0 = wszystko przeszło, 1 = błąd,
// 3 = brak esbuild w core/node_modules (najpierw cd core && npm ci).
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const core = resolve(here, '../../core');
const telemetry = join(core, 'packages/daemon/src/telemetry');
const args = process.argv.slice(2);
const work = args.shift();
const queues = [], requests = [];
let token = null, sender = 'installer';
while (args.length) {
  const a = args.shift();
  if (a === '--kolejka') queues.push(args.shift());
  else if (a === '--zadania') requests.push(args.shift());
  else if (a === '--token') token = args.shift();
  else if (a === '--nadawca') sender = args.shift();
  else { console.error(`sprawdz-raporty: unknown argument ${a}`); process.exit(2); }
}

let esbuild;
try { esbuild = createRequire(join(core, 'package.json'))('esbuild'); } catch { console.error('sprawdz-raporty: no esbuild in core/node_modules'); process.exit(3); }
mkdirSync(work, { recursive: true });
const entry = join(work, 'wejscie.ts');
writeFileSync(entry, `export { checkRow, DEFAULT_QUEUE_LIMITS } from ${JSON.stringify(join(telemetry, 'queue.ts'))};\n`
  + `export { validateEvent } from ${JSON.stringify(join(telemetry, 'validate.ts'))};\n`);
const out = join(work, 'walidator.mjs');
await esbuild.build({ entryPoints: [entry], bundle: true, platform: 'node', format: 'esm', outfile: out, logLevel: 'error' });
const { checkRow, DEFAULT_QUEUE_LIMITS, validateEvent } = await import(pathToFileURL(out).href);

const errors = [];
let rows = 0, envelopes = 0;
const seal = { hasKey: false, verify: () => false };
const scrub = { home: '/nonexistent-home', userNames: [], hostNames: [] };
for (const f of queues) {
  for (const line of readFileSync(f, 'utf8').split('\n')) {
    if (!line.trim()) continue;
    rows++;
    let raw;
    try { raw = JSON.parse(line); } catch { errors.push(`queue: not JSON: ${line.slice(0, 120)}`); continue; }
    const at = Date.parse(raw.timestamp);
    const r = checkRow(raw, { seal, now: Number.isFinite(at) ? at + 1000 : Date.now(), limits: DEFAULT_QUEUE_LIMITS, scrub });
    if (r.ok !== true) errors.push(`queue: ${raw.event}: ${r.reason ?? r.ok}${r.rule ? ` (${r.rule})` : ''}`);
    else if (raw.src !== sender) errors.push(`queue: ${raw.event}: src ${raw.src}`);
  }
}
for (const f of requests) {
  for (const line of readFileSync(f, 'utf8').split('\n')) {
    if (!line.trim()) continue;
    let body;
    try { body = JSON.parse(line); } catch { errors.push(`request: not JSON`); continue; }
    const keys = Object.keys(body).sort().join(',');
    if (keys !== 'api_key,batch') errors.push(`request: keys ${keys}`);
    if (token !== null && body.api_key !== token) errors.push('request: api_key differs from the token');
    if (!Array.isArray(body.batch) || body.batch.length === 0) { errors.push('request: empty batch'); continue; }
    for (const env of body.batch) {
      envelopes++;
      const r = validateEvent(env);
      if (!r.ok) errors.push(`request: ${env.event}: ${r.rule ?? 'rejected'}`);
      if (env.properties?.component !== 'installer') errors.push(`request: ${env.event}: component ${env.properties?.component}`);
    }
  }
}
for (const e of errors) console.log(`  ${e}`);
console.log(`sprawdz-raporty: ${rows} queue rows, ${envelopes} envelopes, ${errors.length} errors`);
process.exit(errors.length ? 1 : 0);
