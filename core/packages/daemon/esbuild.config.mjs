// Bundel demona: src/main.ts → dist/dockd.cjs (CLI `dockd run|install|uninstall|status|doctor`)
// oraz shim hooków: src/hook-shim/dock-hook.ts → dist/dock-hook.cjs (spec D5 v2 §6.4, K0-01, K0-05).
// Te same loadery co plugin i scripts/dock-dev.mjs (strona tablicy, zasoby, helper PTY).
//
// Shim jest osobnym, małym bundlem (`SHIM_BUILD`, wyłącznie moduły node:*), a jego tekst trafia też
// do dockd.cjs jako wirtualny moduł `mc:dock-hook-shim` (wtyczka `embedShim`, import w
// src/hooks/shim-text.ts). Jeden przebieg tego skryptu zapisuje oba pliki z tego samego tekstu,
// więc bajty dist/dock-hook.cjs == tekst osadzony (test `embedded shim equals dist file`).
// `embedShim` jest eksportowany dla runnerów testów (scripts/test.mjs przez DOCKD_BUILD,
// packages/plugin/scripts/dock-dev.mjs jawnie — K0-37).
import { build } from 'esbuild';
import { writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildChannel, releaseChannel } from './scripts/telemetry-channel.mjs';

const root = dirname(fileURLToPath(import.meta.url));
export const SHIM_ENTRY = join(root, 'src/hook-shim/dock-hook.ts');
// absWorkingDir: komentarze ścieżek w bundlu względem pakietu, nie cwd — te same bajty shima przy budowie
// z packages/daemon, z korzenia repo i z packages/plugin (sha256 shima porównuje doctor, K0-08).
export const SHIM_BUILD = {
  entryPoints: [SHIM_ENTRY],
  absWorkingDir: root,
  bundle: true,
  platform: 'node',
  target: 'node22',
  format: 'cjs',
  logLevel: 'warning',
};

let shimTextPromise = null;
/** Tekst bundla shima (`SHIM_BUILD`, bez zapisu na dysk); jeden build na proces, wspólny dla
 *  `embedShim` i dist/dock-hook.cjs. Nieudany build nie zostaje w pamięci. */
export function shimText() {
  shimTextPromise ??= build({ ...SHIM_BUILD, write: false, outfile: join(root, 'dist/dock-hook.cjs') })
    .then((result) => result.outputFiles[0].text)
    .catch((error) => { shimTextPromise = null; throw error; });
  return shimTextPromise;
}

/** Wtyczka esbuild: `import HOOK_SHIM from "mc:dock-hook-shim"` → `export default "<tekst shima>"`. */
export const embedShim = {
  name: 'mc-embed-shim',
  setup(b) {
    b.onResolve({ filter: /^mc:dock-hook-shim$/ }, (args) => ({ path: args.path, namespace: 'mc-dock-hook-shim' }));
    b.onLoad({ filter: /.*/, namespace: 'mc-dock-hook-shim' }, async () => ({
      contents: `export default ${JSON.stringify(await shimText())};\n`,
      loader: 'js',
    }));
  },
};

// Kanał raportów usługi z adresu `origin` klonu (scripts/telemetry-channel.mjs): stable i candidate wysyłają, dev i other
// nie. Liczony raz przy wczytaniu konfiguracji. Potok gotowej aplikacji (.dmg) podaje kanał jawnie w MO_RELEASE_CHANNEL
// (tylko stable albo candidate; inna wartość przerywa budowę); bez tej zmiennej obowiązuje reguła z origin.
export const TELEMETRY_BUILD_CHANNEL = releaseChannel(process.env) ?? buildChannel(join(root, '../../..'));

export const DOCKD_BUILD = {
  entryPoints: [join(root, 'src/main.ts')],
  define: { MO_TELEMETRY_BUILD_CHANNEL: JSON.stringify(TELEMETRY_BUILD_CHANNEL) },
  bundle: true,
  platform: 'node',
  target: 'node22',
  format: 'cjs',
  loader: { '.png': 'binary', '.ttf': 'binary', '.wasm': 'binary', '.txt': 'text', '.py': 'text', '.md': 'text', '.sh': 'text' },
  plugins: [embedShim],
  logLevel: 'warning',
};

// Polecenie `mo` (sejf haseł, plan 1B): osobny bundel bez loaderów i wtyczek — wyłącznie moduły node:*.
export const MO_BUILD = {
  entryPoints: [join(root, 'src/mo/main.ts')],
  absWorkingDir: root,
  bundle: true,
  platform: 'node',
  target: 'node22',
  format: 'cjs',
  logLevel: 'warning',
};

// Polecenie `modularos` dla agentów (kontrakt N17): osobny bundel, wyłącznie moduły node:* oraz tekst listy operacji
// i faktów (core/packages/shared/agent/), wczytany loaderami `.json` i `.md`.
export const MODULAROS_BUILD = {
  entryPoints: [join(root, 'src/agent-cli/main.ts')],
  absWorkingDir: root,
  bundle: true,
  platform: 'node',
  target: 'node22',
  format: 'cjs',
  loader: { '.md': 'text', '.sh': 'text' },
  logLevel: 'warning',
};

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  await build({ ...DOCKD_BUILD, outfile: join(root, 'dist/dockd.cjs') });
  await writeFile(join(root, 'dist/dock-hook.cjs'), await shimText());
  await build({ ...MO_BUILD, outfile: join(root, 'dist/mo.cjs') });
  await build({ ...MODULAROS_BUILD, outfile: join(root, 'dist/modularos.cjs') });
  console.log('[build] dist/dockd.cjs, dist/dock-hook.cjs, dist/mo.cjs, dist/modularos.cjs');
}
