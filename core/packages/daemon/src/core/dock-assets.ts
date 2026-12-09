/// <reference path="./assets.d.ts" />
import inter from './assets/inter-tight.ttf';
// Flux (MIT, Sander Melnikov) — the published web bundle, embedded as text so
// the board can load it as a classic script. Webpack computes its publicPath
// from document.currentScript.src, so the two wasm backends must sit in the
// same directory the script was served from.
import fluxIndex from './assets/flux/flux-index.js.txt';
import fluxWebGpu from './assets/flux/799bf50fcc79ee899151.module.wasm';
import fluxWebGl from './assets/flux/1b1248bf99fb7be80a7d.module.wasm';
import fluxCopper from './assets/flux/colors/copper.png';

const FLUX_INDEX_BYTES = new TextEncoder().encode(fluxIndex);

// Embed local assets in main.js so copying the plugin never leaves broken paths.
// Only these exact paths are available: no filesystem access through HTTP.
const assets = new Map<string, { bytes: Uint8Array; contentType: string }>([
  ['/assets/inter-tight.ttf', { bytes: inter, contentType: 'font/ttf' }],
  ['/assets/flux/index.js', { bytes: FLUX_INDEX_BYTES, contentType: 'application/javascript; charset=utf-8' }],
  ['/assets/flux/799bf50fcc79ee899151.module.wasm', { bytes: fluxWebGpu, contentType: 'application/wasm' }],
  ['/assets/flux/1b1248bf99fb7be80a7d.module.wasm', { bytes: fluxWebGl, contentType: 'application/wasm' }],
  ['/assets/flux/colors/copper.png', { bytes: fluxCopper, contentType: 'image/png' }],
  // The Elm side of the bundle fetches colorMode.ImageFile relative to the PAGE
  // (not to publicPath), so a page at / asking for "colors/copper.png" lands here.
  ['/colors/copper.png', { bytes: fluxCopper, contentType: 'image/png' }],
]);

export function getDockAsset(pathname: string): { body: Buffer; contentType: string } | null {
  const asset = assets.get(pathname);
  return asset ? { body: Buffer.from(asset.bytes.buffer, asset.bytes.byteOffset, asset.bytes.byteLength), contentType: asset.contentType } : null;
}
