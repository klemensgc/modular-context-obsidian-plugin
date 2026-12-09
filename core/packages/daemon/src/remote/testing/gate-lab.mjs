// WP-REMOTE fala 4A, stanowisko H2: ładowarka `gate-lab.ts` (bundel esbuild z DOCKD_BUILD, jak scripts/test.mjs)
// i tryb ręczny z portem sterującym (tylko 127.0.0.1, porty z puli 47960–47979).
//
//   import { loadLab } from './gate-lab.mjs'; const { startLab } = await loadLab(tmp);  — w procesie (e2e.mjs)
//   node src/remote/testing/gate-lab.mjs --main 47966 --gate 47967 --push 47968 --control 47969
//     → pierwsza linia stdout: {origin, password, control}; POST /lab/sync|approve|deny|revoke|enable|advance|ready, GET /lab/state.
import { createServer } from 'node:http';
import { mkdtempSync, rmSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../..'); // packages/daemon

/** Buduje gate-lab.ts do `<dir>/gate-lab.cjs` i zwraca moduł ({ startLab, POOL_MIN, POOL_MAX }). */
export async function loadLab(dir) {
  const { DOCKD_BUILD } = await import(pathToFileURL(join(root, 'esbuild.config.mjs')).href);
  const { build } = await import('esbuild');
  const out = join(dir, 'gate-lab.cjs');
  await build({ ...DOCKD_BUILD, entryPoints: [join(here, 'gate-lab.ts')], outfile: out, logLevel: 'error' });
  return createRequire(import.meta.url)(out);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const arg = (n) => { const i = process.argv.indexOf(n); return i >= 0 ? Number(process.argv[i + 1]) : NaN; };
  const ports = { main: arg('--main'), gate: arg('--gate'), push: arg('--push'), control: arg('--control') };
  if (Object.values(ports).some((p) => !(p >= 47960 && p <= 47979))) { console.error('porty tylko z puli 47960–47979'); process.exit(2); }
  const tmp = mkdtempSync('/private/tmp/mc-gate-lab-');
  const { startLab } = await loadLab(tmp);
  const lab = await startLab({ mainPort: ports.main, gatePort: ports.gate, pushPort: ports.push, dir: join(tmp, 'dir') });
  const ctl = createServer((req, res) => {
    const parts = [];
    req.on('data', (c) => parts.push(c));
    req.on('end', async () => {
      let b = {};
      try { b = parts.length ? JSON.parse(Buffer.concat(parts).toString()) : {}; } catch { /* puste */ }
      const out = (o) => { res.writeHead(200, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(o)); };
      switch (req.url) {
        case '/lab/state': return out({ pending: lab.gate.pendingList(), devices: lab.record.devices.map((d) => ({ id: d.id, approvedVia: d.approvedVia, revokedAt: d.revokedAt })),
          sent: lab.fake.sent, interrupts: lab.fake.interrupts, push: lab.pushRequests.length, gate: lab.gate.status });
        case '/lab/sync': return out({ applied: lab.sync() });
        case '/lab/approve': return out({ words: lab.approve(String(b.pendingId)) });
        case '/lab/deny': return out({ ok: lab.deny(String(b.pendingId)) });
        case '/lab/revoke': lab.revoke(String(b.deviceId)); return out({ ok: true });
        case '/lab/enable': await lab.setEnabled(b.on === true, b.freshKey === true); return out({ gate: lab.gate.status });
        case '/lab/advance': lab.advance(Number(b.ms) || 0); return out({ ok: true });
        case '/lab/ready': lab.setReady(String(b.name), b.reason ?? null); return out({ ok: true });
        default: res.writeHead(404); res.end();
      }
    });
  });
  ctl.listen(ports.control, '127.0.0.1', () => {
    process.stdout.write(JSON.stringify({ origin: lab.origin, password: lab.password, control: `http://127.0.0.1:${ports.control}`, gate: lab.gate.status }) + '\n');
  });
  const stop = async () => { ctl.close(); await lab.stop(); rmSync(tmp, { recursive: true, force: true }); process.exit(0); };
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
}
