/** ChatGPT / Codex pets for the desk board: the owner's pets live in
 *  $CODEX_HOME/pets/<folder>/pet.json + a sprite sheet next to it. The board
 *  only ever sees the listing and one image per pet; no other path leaves
 *  this module. Runs in Electron's Node (fs/path/os via require, like judge.ts).
 *  Never throws on a bad folder: a malformed pet is skipped.
 *  Built-in pets ship in the app bundle (Contents/Resources/Pets/<id>/pet.json and the advisor looks in
 *  Contents/Resources/Advisors/<id>/look.json); they fill in ids the owner's folder does not have, so an
 *  owner's pet with the same id always wins and nothing in the owner's folder is ever written. */

/** Pet id as it appears in URLs (/assets/pet/<id>/sheet) and in settings.pet. */
export const PET_ID_RE = /^[a-z0-9][a-z0-9_-]{0,40}$/;
/** spritesheetPath must be a plain file name inside the pet's own folder. */
const SHEET_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.(webp|png)$/i;
const CACHE_MS = 30_000;
const MAX_JSON_BYTES = 64 * 1024;
const MAX_SHEET_BYTES = 32 * 1024 * 1024;

export interface DockPet {
  id: string;
  displayName: string;
  description: string;
  /** spriteVersionNumber from pet.json (atlas v2 = 8x11 cells of 192x208); null when absent. */
  version: number | null;
  /** Board URL of the sprite sheet. */
  sheet: string;
}

interface PetEntry extends DockPet {
  /** Absolute path of the sprite sheet; server-side only. */
  file: string;
  contentType: "image/webp" | "image/png";
}

let cache: { home: string; bundled: string; at: number; entries: PetEntry[] } | null = null;

/** The app bundle's Contents/Resources (dockd.cjs runs from Contents/Resources/daemon/); "" outside the app. */
export function bundledResources(): string {
  const path = require("path") as typeof import("path");
  const fs = require("fs") as typeof import("fs");
  try {
    const main = typeof process !== "undefined" ? process.argv[1] ?? "" : "";
    if (!main) return "";
    const res = path.resolve(path.dirname(main), "..");
    return fs.existsSync(path.join(res, "Pets")) || fs.existsSync(path.join(res, "Advisors")) ? res : "";
  } catch {
    return "";
  }
}

/** CODEX_HOME when set, else ~/.codex. */
export function codexHome(): string {
  const path = require("path") as typeof import("path");
  const os = require("os") as typeof import("os");
  const env = typeof process !== "undefined" ? process.env.CODEX_HOME?.trim() : "";
  return env ? path.resolve(env) : path.join(os.homedir(), ".codex");
}

function inside(parent: string, child: string, sep: string): boolean {
  return child.startsWith(parent.endsWith(sep) ? parent : parent + sep);
}

function readPet(dir: string, jsonName = "pet.json"): PetEntry | null {
  const fs = require("fs") as typeof import("fs");
  const path = require("path") as typeof import("path");
  try {
    const jsonPath = path.join(dir, jsonName);
    const js = fs.lstatSync(jsonPath);
    if (!js.isFile() || js.size > MAX_JSON_BYTES) return null;
    const o = JSON.parse(fs.readFileSync(jsonPath, "utf8"));
    if (!o || typeof o !== "object" || Array.isArray(o)) return null;
    const id = typeof o.id === "string" ? o.id : "";
    if (!PET_ID_RE.test(id)) return null;
    const sheetName = typeof o.spritesheetPath === "string" ? o.spritesheetPath : "";
    if (!SHEET_RE.test(sheetName)) return null;
    const file = path.join(dir, sheetName);
    const st = fs.lstatSync(file);
    // A symlink could point anywhere; only a real file in this folder is served.
    if (!st.isFile() || st.size <= 0 || st.size > MAX_SHEET_BYTES) return null;
    const realDir = fs.realpathSync(dir);
    const realFile = fs.realpathSync(file);
    if (!inside(realDir, realFile, path.sep) || path.dirname(realFile) !== realDir) return null;
    const text = (v: unknown, max: number) => (typeof v === "string" ? v.replace(/\s+/g, " ").trim().slice(0, max) : "");
    const v = o.spriteVersionNumber;
    return {
      id,
      displayName: text(o.displayName, 60) || id,
      description: text(o.description, 300),
      version: typeof v === "number" && Number.isInteger(v) && v > 0 && v < 1000 ? v : null,
      sheet: `/assets/pet/${id}/sheet`,
      file: realFile,
      contentType: /\.png$/i.test(sheetName) ? "image/png" : "image/webp",
    };
  } catch {
    return null;
  }
}

/** Pets in one folder of per-pet folders; never throws. Duplicate ids: the first folder (by name) wins. */
function scanDir(root: string, jsonName: string, seen: Set<string>): PetEntry[] {
  const fs = require("fs") as typeof import("fs");
  const path = require("path") as typeof import("path");
  const out: PetEntry[] = [];
  try {
    const dirs = fs.readdirSync(root, { withFileTypes: true })
      .filter((d) => d.isDirectory() && !d.name.startsWith("."))
      .map((d) => d.name)
      .sort();
    for (const name of dirs.slice(0, 200)) {
      const pet = readPet(path.join(root, name), jsonName);
      if (pet && !seen.has(pet.id)) { seen.add(pet.id); out.push(pet); }
    }
  } catch {
    return out;
  }
  return out;
}

/** Fresh scan of <home>/pets, then the built-in pets for ids still missing; never throws. */
export function scanPets(home: string = codexHome(), bundled: string = bundledResources()): PetEntry[] {
  const path = require("path") as typeof import("path");
  const seen = new Set<string>();
  const out = scanDir(path.join(home, "pets"), "pet.json", seen);
  if (bundled) {
    out.push(...scanDir(path.join(bundled, "Pets"), "pet.json", seen));
    out.push(...scanDir(path.join(bundled, "Advisors"), "look.json", seen));
  }
  return out.sort((a, b) => a.displayName.localeCompare(b.displayName) || a.id.localeCompare(b.id));
}

/** Cached listing (30 s per CODEX_HOME). */
function entries(now: number, home: string, bundled: string): PetEntry[] {
  if (cache && cache.home === home && cache.bundled === bundled && now - cache.at < CACHE_MS && now >= cache.at) return cache.entries;
  const list = scanPets(home, bundled);
  cache = { home, bundled, at: now, entries: list };
  return list;
}

/** GET /api/pets payload. */
export function listPets(now = Date.now(), home: string = codexHome(), bundled: string = bundledResources()): DockPet[] {
  return entries(now, home, bundled).map(({ id, displayName, description, version, sheet }) => ({ id, displayName, description, version, sheet }));
}

/** The sprite sheet file for a pet id, re-validated; null when unknown or gone. */
export function petSheet(id: string, now = Date.now(), home: string = codexHome(), bundled: string = bundledResources()): { file: string; contentType: string; size: number } | null {
  if (!PET_ID_RE.test(id)) return null;
  const pet = entries(now, home, bundled).find((p) => p.id === id);
  if (!pet) return null;
  try {
    const fs = require("fs") as typeof import("fs");
    const st = fs.lstatSync(pet.file);
    if (!st.isFile() || st.size <= 0 || st.size > MAX_SHEET_BYTES) return null;
    return { file: pet.file, contentType: pet.contentType, size: st.size };
  } catch {
    return null;
  }
}

/** Bytes of a pet's sprite sheet (fixed id from the caller, never from a request), at most `maxBytes`;
 *  null when unknown, gone, not a regular file or too big. Used by the phone gate, which reads no files itself. */
export function readPetSheet(id: string, maxBytes: number, now = Date.now(), home: string = codexHome(), bundled: string = bundledResources()): Buffer | null {
  const sheet = petSheet(id, now, home, bundled);
  if (!sheet || sheet.size > maxBytes) return null;
  const fs = require("fs") as typeof import("fs");
  let fd = -1;
  try {
    fd = fs.openSync(sheet.file, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW ?? 0));
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.size <= 0 || st.size > maxBytes) return null;
    const body = Buffer.alloc(st.size);
    let off = 0;
    while (off < body.length) {
      const n = fs.readSync(fd, body, off, body.length - off, off);
      if (n <= 0) break;
      off += n;
    }
    return off === body.length ? body : null;
  } catch {
    return null;
  } finally {
    if (fd >= 0) try { fs.closeSync(fd); } catch { /* ignore */ }
  }
}

/** Test hook: forget the cached listing. */
export function resetPetCache(): void { cache = null; }
