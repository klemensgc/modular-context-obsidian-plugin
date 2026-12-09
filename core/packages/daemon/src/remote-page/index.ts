/// <reference path="../core/assets.d.ts" />
/** WP-REMOTE (plan §3, §9, §13): pliki strony telefonu serwowane przez furtkę spod `/r/`.
 *  Pakiet 2B wypełnił zaślepkę z fali 1; sygnatura `getRemoteAsset(pathname)` i stała `REMOTE_PAGE_BUILD`
 *  bez zmian (kontrakt fali 2). Pliki mają rozszerzenie `.txt`, bo bundel ma już loader `text` dla `.txt`
 *  i `binary` dla `.png`/`.ttf` (`esbuild.config.mjs`); nie dokładamy loaderów. */
import { createHash } from "node:crypto";
import appHtml from "./files/app.html.txt";
import appCss from "./files/app.css.txt";
import appJs from "./files/app.js.txt";
import glaukaJs from "./files/glauka.js.txt";
import swJs from "./files/sw.js.txt";
import manifest from "./files/manifest.webmanifest.txt";
import icon180 from "./files/icon-180.png";
import icon192 from "./files/icon-192.png";
import icon512 from "./files/icon-512.png";
import interTight from "../core/assets/inter-tight.ttf";

export interface RemoteAsset { body: Buffer; contentType: string; etag: string }

const text = (s: string): Buffer => Buffer.from(s, "utf8");
const bin = (u: Uint8Array): Buffer => Buffer.from(u.buffer, u.byteOffset, u.byteLength);

const ASSETS: ReadonlyMap<string, { body: Buffer; contentType: string }> = new Map([
  ["/r/", { body: text(appHtml), contentType: "text/html; charset=utf-8" }],
  ["/r/app.css", { body: text(appCss), contentType: "text/css; charset=utf-8" }],
  ["/r/app.js", { body: text(appJs), contentType: "text/javascript; charset=utf-8" }],
  ["/r/glauka.js", { body: text(glaukaJs), contentType: "text/javascript; charset=utf-8" }],
  ["/r/sw.js", { body: text(swJs), contentType: "text/javascript; charset=utf-8" }],
  ["/r/manifest.webmanifest", { body: text(manifest), contentType: "application/manifest+json; charset=utf-8" }],
  ["/r/icon-180.png", { body: bin(icon180), contentType: "image/png" }],
  ["/r/icon-192.png", { body: bin(icon192), contentType: "image/png" }],
  ["/r/icon-512.png", { body: bin(icon512), contentType: "image/png" }],
  ["/r/inter-tight.ttf", { body: bin(interTight), contentType: "font/ttf" }],
]);

/** Skrót plików strony (pole `build` w `/r/api/hello`). */
export const REMOTE_PAGE_BUILD: string = (() => {
  const h = createHash("sha256");
  for (const [path, a] of ASSETS) h.update(path).update("\0").update(a.body).update("\0");
  return h.digest("hex").slice(0, 12);
})();

const ETAGS = new Map([...ASSETS].map(([p, a]) => [p, `"${createHash("sha256").update(a.body).digest("base64url").slice(0, 16)}"`]));

/** Ścieżki strony (dla testów i atrapy furtki). */
export const REMOTE_PAGE_PATHS: readonly string[] = [...ASSETS.keys()];

/** Plik strony dla ścieżki albo null (404). Tylko dokładne ścieżki — bez dekodowania i katalogów. */
export function getRemoteAsset(pathname: string): RemoteAsset | null {
  const a = ASSETS.get(pathname);
  return a ? { body: a.body, contentType: a.contentType, etag: ETAGS.get(pathname)! } : null;
}
