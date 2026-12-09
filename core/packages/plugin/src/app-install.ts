/** Installs the modularOS app for Mac from the plugin's own release (one version for the plugin and the app).
 *
 *  Pure logic: every side effect outside the injected directories goes through the injected `exec` (system tools at
 *  fixed paths) and `httpGet` (one HTTPS hop, no automatic redirects), so tests run against fakes in a temp folder.
 *  Obsidian glue (timer, modal, notices, settings) lives in app-install-obsidian.ts.
 *
 *  Rules:
 *   - only macOS 14+ on Apple Silicon; anywhere else nothing runs (no exec past the platform check, no network);
 *   - the release is the plugin's own version: <base>/v<version>/modularOS-<version>.dmg (+ .sha256, appcast.xml);
 *   - every hop is https on an allowed host; the first URL must also sit under the release path;
 *   - checks before anything is copied: SHA-256 from .sha256, Ed25519 signature from appcast.xml (Sparkle public key
 *     built into main.js), codesign with the team requirement, Gatekeeper (spctl), bundle identifier and version;
 *   - never a downgrade; a copy not signed by the team (built from source) is never touched;
 *   - a running app is never replaced: the plugin only writes an update request the app reads (its Sparkle updates it). */
import * as fs from "fs";
import * as path from "path";
import * as crypto from "crypto";

export const APP_BUNDLE_NAME = "moduleONE.app";
export const APP_BUNDLE_ID = "com.receptionos.moduleone";
export const APP_EXECUTABLE = "moduleONE";
export const RELEASE_REPO = "klemensgc/modular-os";
export const RELEASE_BASE = `https://github.com/${RELEASE_REPO}/releases/download`;
export const RELEASE_PATH_PREFIX = `/${RELEASE_REPO}/releases/download/`;
export const ALLOWED_HOSTS: readonly string[] = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"];
export const MAX_ATTEMPTS = 3;
export const MAX_REDIRECTS = 5;
export const CHECK_EVERY_MS = 24 * 60 * 60 * 1000;
export const FIRST_CHECK_DELAY_MS = 30_000;
export const MIN_MACOS_MAJOR = 14;
export const LOCK_STALE_MS = 30 * 60 * 1000;
export const MAX_DMG_BYTES = 1024 * 1024 * 1024;
export const MAX_TEXT_BYTES = 1024 * 1024;

export const TOOLS = {
  sysctl: "/usr/sbin/sysctl",
  swVers: "/usr/bin/sw_vers",
  plutil: "/usr/bin/plutil",
  codesign: "/usr/bin/codesign",
  spctl: "/usr/sbin/spctl",
  hdiutil: "/usr/bin/hdiutil",
  ditto: "/usr/bin/ditto",
  pgrep: "/usr/bin/pgrep",
  open: "/usr/bin/open",
} as const;

// ---------------------------------------------------------------- injected dependencies

export interface ExecResult { code: number; stdout: string; stderr: string }
/** Runs a program without a shell. code -1 = could not start or timed out. */
export type Exec = (file: string, args: string[], timeoutMs?: number) => Promise<ExecResult>;

export interface HttpResponse {
  status: number;
  location?: string;
  /** Streams the body into `dest`; rejects past `maxBytes`. Resolves with the byte count. */
  saveTo(dest: string, maxBytes: number): Promise<number>;
  text(maxBytes: number): Promise<string>;
  /** Drops the body (redirects, errors). */
  discard(): void;
}
/** One GET without following redirects. */
export type HttpGet = (url: string, signal?: AbortSignal) => Promise<HttpResponse>;

export interface AppInstallEnv {
  platform: string;
  home: string;
  /** /Applications (tests: a temp folder). */
  systemApplications: string;
  /** ~/.modular-context/app-install: downloads, lock, state. */
  stateDir: string;
  /** ~/.modular-context/app: the update request the app reads (K-B). */
  requestDir: string;
  /** ~/modularOS-kopie: the replaced copy goes here. */
  backupsDir: string;
  exec: Exec;
  httpGet: HttpGet;
  now(): number;
  pid: number;
  isPidAlive?(pid: number): boolean;
  log?(line: string): void;
}

export interface AppInstallConfig {
  /** The plugin's version = the release to install. */
  version: string;
  /** Developer ID team the app must be signed by (set at build time; empty = never install). */
  teamId: string;
  /** Sparkle EdDSA public key, 32 bytes base64 (set at build time; empty = never install). */
  sparklePublicKey: string;
  releaseBase?: string;
}

// ---------------------------------------------------------------- errors

export type InstallErrorCode =
  | "not-found" | "url" | "network" | "sha256" | "signature" | "mount" | "codesign" | "gatekeeper" | "bundle"
  | "copy" | "cancelled";

export class InstallError extends Error {
  constructor(readonly code: InstallErrorCode, message: string) { super(message); this.name = "InstallError"; }
}

const fail = (code: InstallErrorCode, message: string): never => { throw new InstallError(code, message); };

// ---------------------------------------------------------------- versions

interface ParsedVersion { main: [number, number, number]; pre: string[] }

const VERSION_RE = /^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$/;

export function isVersion(v: string): boolean { return VERSION_RE.test(v); }

function parseVersion(v: string): ParsedVersion | null {
  const m = VERSION_RE.exec(v.trim());
  if (!m) return null;
  return { main: [Number(m[1]), Number(m[2]), Number(m[3])], pre: m[4] ? m[4].split(".") : [] };
}

/** Semantic version order (prerelease below release). null = a version is not X.Y.Z[-pre]. */
export function compareVersions(a: string, b: string): number | null {
  const x = parseVersion(a), y = parseVersion(b);
  if (!x || !y) return null;
  for (let i = 0; i < 3; i++) if (x.main[i] !== y.main[i]) return x.main[i] < y.main[i] ? -1 : 1;
  if (!x.pre.length || !y.pre.length) return x.pre.length === y.pre.length ? 0 : x.pre.length ? -1 : 1;
  for (let i = 0; i < Math.max(x.pre.length, y.pre.length); i++) {
    const p = x.pre[i], q = y.pre[i];
    if (p === undefined) return -1;
    if (q === undefined) return 1;
    const pn = /^\d+$/.test(p), qn = /^\d+$/.test(q);
    if (pn && qn) { if (Number(p) !== Number(q)) return Number(p) < Number(q) ? -1 : 1; continue; }
    if (pn !== qn) return pn ? -1 : 1;
    if (p !== q) return p < q ? -1 : 1;
  }
  return 0;
}

// ---------------------------------------------------------------- URLs

export function releaseAssetUrl(version: string, file: string, base = RELEASE_BASE): string {
  return `${base}/v${version}/${file}`;
}

export function dmgName(version: string): string { return `modularOS-${version}.dmg`; }

/** https, a host from the list, no credentials, default port; with `pathPrefix` also under that path. */
export function isAllowedUrl(url: string, pathPrefix?: string): boolean {
  let u: URL;
  try { u = new URL(url); } catch { return false; }
  if (u.protocol !== "https:") return false;
  if (!ALLOWED_HOSTS.includes(u.hostname.toLowerCase())) return false;
  if (u.username || u.password) return false;
  if (u.port && u.port !== "443") return false;
  if (pathPrefix !== undefined && !u.pathname.startsWith(pathPrefix)) return false;
  return true;
}

/** GET with the allow-list checked on the first URL and on every redirect. 404 → InstallError("not-found"). */
export async function getAllowed(get: HttpGet, url: string, pathPrefix: string, signal?: AbortSignal): Promise<HttpResponse> {
  if (!isAllowedUrl(url, pathPrefix)) fail("url", `address not allowed: ${url}`);
  let current = url;
  for (let hop = 0; hop <= MAX_REDIRECTS; hop++) {
    if (signal?.aborted) fail("cancelled", "cancelled");
    let res: HttpResponse;
    try { res = await get(current, signal); } catch (e) {
      if (signal?.aborted) fail("cancelled", "cancelled");
      return fail("network", `download failed: ${errText(e)}`);
    }
    if (res.status >= 300 && res.status < 400) {
      res.discard();
      if (!res.location) fail("network", `HTTP ${res.status} without a location`);
      let next: string;
      try { next = new URL(res.location as string, current).toString(); } catch { return fail("url", "bad redirect"); }
      if (!isAllowedUrl(next)) fail("url", `redirect outside the allowed hosts: ${safeHost(next)}`);
      current = next;
      continue;
    }
    if (res.status === 404) { res.discard(); fail("not-found", `not published: ${url}`); }
    if (res.status !== 200) { res.discard(); fail("network", `HTTP ${res.status}`); }
    return res;
  }
  return fail("network", "too many redirects");
}

function safeHost(url: string): string { try { return new URL(url).host; } catch { return "?"; } }
function errText(e: unknown): string { return e instanceof Error ? e.message : String(e); }

// ---------------------------------------------------------------- appcast and signatures

export interface AppcastEntry { url: string; length: number | null; edSignature: string; shortVersion: string | null }

function attr(tag: string, name: string): string | null {
  const re = new RegExp(`\\s${name.replace(/[.:]/g, "\\$&")}\\s*=\\s*("([^"]*)"|'([^']*)')`);
  const m = re.exec(tag);
  return m ? (m[2] ?? m[3] ?? null) : null;
}

/** The appcast item for `version` (by sparkle:shortVersionString or by the enclosure file name). */
export function findAppcastEntry(xml: string, version: string): AppcastEntry | null {
  const items = xml.match(/<item\b[\s\S]*?<\/item>/g) ?? [];
  const wantedFile = "/" + dmgName(version);
  for (const item of items) {
    const enclosure = /<enclosure\b[^>]*>/.exec(item)?.[0];
    if (!enclosure) continue;
    const url = attr(enclosure, "url");
    const sig = attr(enclosure, "sparkle:edSignature");
    if (!url || !sig) continue;
    const short = /<sparkle:shortVersionString>\s*([^<\s]+)\s*<\/sparkle:shortVersionString>/.exec(item)?.[1]
      ?? attr(enclosure, "sparkle:shortVersionString") ?? null;
    let file = "";
    try { file = new URL(url).pathname; } catch { continue; }
    if (!file.endsWith(wantedFile) || (short !== null && short !== version)) continue;
    const len = attr(enclosure, "length");
    return { url, length: len && /^\d+$/.test(len) ? Number(len) : null, edSignature: sig, shortVersion: short };
  }
  return null;
}

const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");

/** A Sparkle public key: 32 bytes in base64. */
export function isSparkleKey(key: string): boolean {
  if (!/^[A-Za-z0-9+/]{43}=$/.test(key)) return false;
  return Buffer.from(key, "base64").length === 32;
}

/** Ed25519 signature (base64) of `data` with a raw 32-byte public key (base64), the way Sparkle signs updates. */
export function verifyEd25519(data: Buffer, signatureB64: string, publicKeyB64: string): boolean {
  if (!isSparkleKey(publicKeyB64)) return false;
  const sig = Buffer.from(signatureB64, "base64");
  if (sig.length !== 64) return false;
  try {
    const key = crypto.createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, Buffer.from(publicKeyB64, "base64")]), format: "der", type: "spki" });
    return crypto.verify(null, data, key, sig);
  } catch {
    return false;
  }
}

/** First 64-hex token of a `shasum -a 256` line. */
export function parseSha256File(text: string): string | null {
  const m = /^\s*([0-9a-fA-F]{64})\b/.exec(text);
  return m ? m[1].toLowerCase() : null;
}

export function sha256File(file: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const h = crypto.createHash("sha256");
    const s = fs.createReadStream(file);
    s.on("data", (c) => h.update(c));
    s.on("error", reject);
    s.on("end", () => resolve(h.digest("hex")));
  });
}

/** TeamIdentifier from `codesign -dv --verbose=4` (stdout + stderr). null = unsigned or no team. */
export function teamIdFromCodesign(out: string): string | null {
  const m = /^TeamIdentifier=([A-Z0-9]{10})\s*$/m.exec(out);
  return m ? m[1] : null;
}

export function isTeamId(v: string): boolean { return /^[A-Z0-9]{10}$/.test(v); }

export function codesignRequirement(teamId: string): string {
  return `=anchor apple generic and certificate leaf[subject.OU] = "${teamId}"`;
}

// ---------------------------------------------------------------- platform and installed copy

export type PlatformCheck = { supported: true } | { supported: false; reason: "not-mac" | "intel" | "old-macos" };

/** macOS 14+ on Apple Silicon. Off macOS nothing is executed. Under Rosetta process.arch says x64, so ask sysctl. */
export async function checkPlatform(platform: string, exec: Exec): Promise<PlatformCheck> {
  if (platform !== "darwin") return { supported: false, reason: "not-mac" };
  const arm = await exec(TOOLS.sysctl, ["-n", "hw.optional.arm64"]);
  if (arm.code !== 0 || arm.stdout.trim() !== "1") return { supported: false, reason: "intel" };
  const ver = await exec(TOOLS.swVers, ["-productVersion"]);
  const major = Number(/^(\d+)/.exec(ver.stdout.trim())?.[1] ?? NaN);
  if (ver.code !== 0 || !(major >= MIN_MACOS_MAJOR)) return { supported: false, reason: "old-macos" };
  return { supported: true };
}

export interface InstalledApp {
  path: string;
  bundleId: string | null;
  version: string | null;
  teamId: string | null;
  /** A symlink or not a folder: never touched. */
  odd: boolean;
}

export function appCandidates(env: Pick<AppInstallEnv, "systemApplications" | "home">): string[] {
  return [path.join(env.systemApplications, APP_BUNDLE_NAME), path.join(env.home, "Applications", APP_BUNDLE_NAME)];
}

async function plistValue(exec: Exec, app: string, key: string): Promise<string | null> {
  const r = await exec(TOOLS.plutil, ["-extract", key, "raw", "-o", "-", path.join(app, "Contents", "Info.plist")]);
  const v = r.stdout.trim();
  return r.code === 0 && v ? v : null;
}

export async function readBundle(exec: Exec, app: string): Promise<{ bundleId: string | null; version: string | null; teamId: string | null }> {
  const bundleId = await plistValue(exec, app, "CFBundleIdentifier");
  const version = await plistValue(exec, app, "CFBundleShortVersionString");
  const sig = await exec(TOOLS.codesign, ["-dv", "--verbose=4", app]);
  return { bundleId, version, teamId: teamIdFromCodesign(`${sig.stdout}\n${sig.stderr}`) };
}

/** /Applications/moduleONE.app, then ~/Applications/moduleONE.app. */
export async function findInstalledApp(env: Pick<AppInstallEnv, "systemApplications" | "home" | "exec">): Promise<InstalledApp | null> {
  for (const p of appCandidates(env)) {
    let st: fs.Stats;
    try { st = fs.lstatSync(p); } catch { continue; }
    if (!st.isDirectory()) return { path: p, bundleId: null, version: null, teamId: null, odd: true };
    return { path: p, ...(await readBundle(env.exec, p)), odd: false };
  }
  return null;
}

const escapeRegex = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/** Whether the app (or anything started from inside its bundle, e.g. the agents service) runs. Unknown = running. */
export async function isAppRunning(exec: Exec, appPath: string): Promise<boolean> {
  const byName = await exec(TOOLS.pgrep, ["-x", APP_EXECUTABLE]);
  if (byName.code !== 1) return true;
  const byPath = await exec(TOOLS.pgrep, ["-f", escapeRegex(path.join(appPath, "Contents") + "/")]);
  return byPath.code !== 1;
}

// ---------------------------------------------------------------- update request for a running app (K-B)

export const UPDATE_REQUEST_FILE = "update-request.json";

/** {"version","from":"obsidian-plugin","at"} written atomically (tmp + rename) into a 0700 folder. */
export function writeUpdateRequest(requestDir: string, version: string, now: number, pid: number): string {
  if (!fs.existsSync(requestDir)) fs.mkdirSync(requestDir, { recursive: true, mode: 0o700 });
  const dest = path.join(requestDir, UPDATE_REQUEST_FILE);
  const tmp = path.join(requestDir, `.${UPDATE_REQUEST_FILE}.${pid}.tmp`);
  fs.writeFileSync(tmp, JSON.stringify({ version, from: "obsidian-plugin", at: new Date(now).toISOString() }) + "\n", { mode: 0o600 });
  fs.renameSync(tmp, dest);
  return dest;
}

// ---------------------------------------------------------------- state and lock

export interface InstallState {
  /** "Install the modularOS app automatically" (one switch per Mac; default on). */
  autoInstall?: boolean;
  /** Failed attempts per version (404 and cancel do not count). */
  attempts?: Record<string, number>;
  lastCheckAt?: number;
  /** Versions the K-C window was shown for. */
  promptedFor?: string[];
  last?: { at: number; version: string; status: string; message?: string };
}

const STATE_FILE = "state.json";
const LOCK_FILE = "install.lock";

function ensureDir(dir: string) { fs.mkdirSync(dir, { recursive: true, mode: 0o700 }); }

export function readState(stateDir: string): InstallState {
  try {
    const v = JSON.parse(fs.readFileSync(path.join(stateDir, STATE_FILE), "utf8"));
    return v && typeof v === "object" && !Array.isArray(v) ? v : {};
  } catch {
    return {};
  }
}

export function writeState(stateDir: string, state: InstallState, pid = process.pid): void {
  ensureDir(stateDir);
  const tmp = path.join(stateDir, `.${STATE_FILE}.${pid}.tmp`);
  fs.writeFileSync(tmp, JSON.stringify(state, null, 2) + "\n", { mode: 0o600 });
  fs.renameSync(tmp, path.join(stateDir, STATE_FILE));
}

export function updateState(stateDir: string, patch: (s: InstallState) => void, pid = process.pid): InstallState {
  const s = readState(stateDir);
  patch(s);
  writeState(stateDir, s, pid);
  return s;
}

export function autoInstallEnabled(state: InstallState): boolean { return state.autoInstall !== false; }

function defaultPidAlive(pid: number): boolean {
  try { process.kill(pid, 0); return true; } catch (e: any) { return e?.code === "EPERM"; }
}

/** File lock shared by every open vault (each runs its own copy of the plugin). null = held by someone else. */
export function acquireLock(env: Pick<AppInstallEnv, "stateDir" | "now" | "pid" | "isPidAlive">): (() => void) | null {
  ensureDir(env.stateDir);
  const file = path.join(env.stateDir, LOCK_FILE);
  const alive = env.isPidAlive ?? defaultPidAlive;
  for (let i = 0; i < 2; i++) {
    try {
      fs.writeFileSync(file, JSON.stringify({ pid: env.pid, at: env.now() }), { flag: "wx", mode: 0o600 });
      return () => {
        try {
          const cur = JSON.parse(fs.readFileSync(file, "utf8"));
          if (cur?.pid === env.pid) fs.unlinkSync(file);
        } catch {}
      };
    } catch (e: any) {
      if (e?.code !== "EEXIST") return null;
      let holder: { pid?: number; at?: number } = {};
      try { holder = JSON.parse(fs.readFileSync(file, "utf8")); } catch {}
      const stale = typeof holder.at !== "number" || env.now() - holder.at > LOCK_STALE_MS
        || typeof holder.pid !== "number" || !alive(holder.pid);
      if (!stale) return null;
      try { fs.unlinkSync(file); } catch {}
    }
  }
  return null;
}

// ---------------------------------------------------------------- decision

export type InstallPlan =
  | { kind: "fresh" }
  | { kind: "replace"; app: InstalledApp }
  | { kind: "request"; app: InstalledApp }
  | { kind: "nothing"; reason: "up-to-date" | "newer" | "foreign" | "unknown-version"; app: InstalledApp };

/** What to do for `version`, given what is installed. */
export async function decide(env: Pick<AppInstallEnv, "systemApplications" | "home" | "exec">, cfg: AppInstallConfig): Promise<InstallPlan> {
  const app = await findInstalledApp(env);
  if (!app) return { kind: "fresh" };
  if (app.odd || app.bundleId !== APP_BUNDLE_ID || !app.teamId || app.teamId !== cfg.teamId) return { kind: "nothing", reason: "foreign", app };
  const cmp = app.version ? compareVersions(app.version, cfg.version) : null;
  if (cmp === null) return { kind: "nothing", reason: "unknown-version", app };
  if (cmp === 0) return { kind: "nothing", reason: "up-to-date", app };
  if (cmp > 0) return { kind: "nothing", reason: "newer", app };
  return (await isAppRunning(env.exec, app.path)) ? { kind: "request", app } : { kind: "replace", app };
}

// ---------------------------------------------------------------- download and checks

export interface ReleaseMeta { sha256: string; entry: AppcastEntry }

/** .sha256 and appcast.xml of the release (small files; a 404 here means "not published"). */
export async function fetchReleaseMeta(env: AppInstallEnv, cfg: AppInstallConfig, signal?: AbortSignal): Promise<ReleaseMeta> {
  const base = cfg.releaseBase ?? RELEASE_BASE;
  const prefix = releasePrefix(base);
  const name = dmgName(cfg.version);
  const shaText = await (await getAllowed(env.httpGet, releaseAssetUrl(cfg.version, `${name}.sha256`, base), prefix, signal)).text(4096);
  const sha256 = parseSha256File(shaText) ?? fail("sha256", ".sha256 file has no SHA-256");
  const appcast = await (await getAllowed(env.httpGet, releaseAssetUrl(cfg.version, "appcast.xml", base), prefix, signal)).text(MAX_TEXT_BYTES);
  const entry = findAppcastEntry(appcast, cfg.version) ?? fail("signature", `appcast.xml has no signed entry for ${cfg.version}`);
  return { sha256, entry };
}

function releasePrefix(base: string): string { return new URL(base).pathname.replace(/\/?$/, "/"); }

/** The image, streamed to disk; checks SHA-256, size and the Ed25519 signature. Reuses a verified earlier download. */
export async function downloadImage(env: AppInstallEnv, cfg: AppInstallConfig, meta: ReleaseMeta, signal?: AbortSignal): Promise<string> {
  const base = cfg.releaseBase ?? RELEASE_BASE;
  const name = dmgName(cfg.version);
  const dir = path.join(env.stateDir, "downloads");
  ensureDir(dir);
  const dmg = path.join(dir, name);
  let have = fs.existsSync(dmg) ? await sha256File(dmg) : "";
  if (have !== meta.sha256) {
    const part = `${dmg}.part`;
    fs.rmSync(part, { force: true });
    const res = await getAllowed(env.httpGet, releaseAssetUrl(cfg.version, name, base), releasePrefix(base), signal);
    try { await res.saveTo(part, MAX_DMG_BYTES); } catch (e) {
      fs.rmSync(part, { force: true });
      if (signal?.aborted) fail("cancelled", "cancelled");
      fail("network", `download failed: ${errText(e)}`);
    }
    fs.renameSync(part, dmg);
    have = await sha256File(dmg);
  }
  if (signal?.aborted) fail("cancelled", "cancelled");
  if (have !== meta.sha256) { fs.rmSync(dmg, { force: true }); fail("sha256", "SHA-256 does not match the .sha256 file"); }
  const size = fs.statSync(dmg).size;
  if (meta.entry.length !== null && meta.entry.length !== size) { fs.rmSync(dmg, { force: true }); fail("signature", "size differs from appcast.xml"); }
  if (!verifyEd25519(fs.readFileSync(dmg), meta.entry.edSignature, cfg.sparklePublicKey)) {
    fs.rmSync(dmg, { force: true });
    fail("signature", "the update signature does not match the key built into the plugin");
  }
  return dmg;
}

/** Attaches the image read-only, checks the app in it, runs `use`, always detaches. */
export async function withVerifiedImage<T>(env: AppInstallEnv, cfg: AppInstallConfig, dmg: string, use: (app: string) => Promise<T>): Promise<T> {
  ensureDir(env.stateDir);
  const mount = fs.mkdtempSync(path.join(env.stateDir, "mnt-"));
  const at = await env.exec(TOOLS.hdiutil, ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-mountpoint", mount, dmg], 120_000);
  if (at.code !== 0) {
    try { fs.rmdirSync(mount); } catch {}
    fail("mount", "could not open the disk image");
  }
  try {
    const app = path.join(mount, APP_BUNDLE_NAME);
    let st: fs.Stats | null = null;
    try { st = fs.lstatSync(app); } catch {}
    if (!st || !st.isDirectory()) fail("bundle", `${APP_BUNDLE_NAME} missing in the image`);
    await verifyApp(env.exec, cfg, app, true);
    return await use(app);
  } finally {
    const d = await env.exec(TOOLS.hdiutil, ["detach", mount], 60_000);
    if (d.code !== 0) await env.exec(TOOLS.hdiutil, ["detach", mount, "-force"], 60_000);
    try { fs.rmdirSync(mount); } catch {}
  }
}

/** codesign with the team requirement, optionally Gatekeeper, identifier and version. */
export async function verifyApp(exec: Exec, cfg: AppInstallConfig, app: string, gatekeeper: boolean): Promise<void> {
  const cs = await exec(TOOLS.codesign, ["--verify", "--deep", "--strict", "-R", codesignRequirement(cfg.teamId), app], 180_000);
  if (cs.code !== 0) fail("codesign", "the app is not signed by the modularOS team");
  if (gatekeeper) {
    const gk = await exec(TOOLS.spctl, ["--assess", "--type", "execute", app], 120_000);
    if (gk.code !== 0) fail("gatekeeper", "macOS Gatekeeper rejects the app (not notarized)");
  }
  const id = await plistValue(exec, app, "CFBundleIdentifier");
  const ver = await plistValue(exec, app, "CFBundleShortVersionString");
  if (id !== APP_BUNDLE_ID) fail("bundle", "unexpected bundle identifier");
  if (ver !== cfg.version) fail("bundle", `the image holds version ${ver ?? "?"}, expected ${cfg.version}`);
}

// ---------------------------------------------------------------- copy into place

function isWritable(dir: string): boolean {
  try { fs.accessSync(dir, fs.constants.W_OK); return true; } catch { return false; }
}

function stamp(ms: number): string {
  const d = new Date(ms);
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}

async function copyApp(env: AppInstallEnv, cfg: AppInstallConfig, src: string, dir: string): Promise<string> {
  const tmp = path.join(dir, `.${APP_BUNDLE_NAME}.installing-${env.pid}`);
  fs.rmSync(tmp, { recursive: true, force: true });
  const r = await env.exec(TOOLS.ditto, ["--noqtn", src, tmp], 600_000);
  if (r.code !== 0) { fs.rmSync(tmp, { recursive: true, force: true }); fail("copy", "copying the app failed"); }
  try { await verifyApp(env.exec, cfg, tmp, false); } catch (e) { fs.rmSync(tmp, { recursive: true, force: true }); throw e; }
  return tmp;
}

async function moveDir(env: AppInstallEnv, from: string, to: string): Promise<void> {
  try { fs.renameSync(from, to); return; } catch (e: any) { if (e?.code !== "EXDEV") throw e; }
  const r = await env.exec(TOOLS.ditto, [from, to], 600_000);
  if (r.code !== 0) throw new Error("copy across volumes failed");
  fs.rmSync(from, { recursive: true, force: true });
}

/** No app yet: /Applications when writable, otherwise ~/Applications; never sudo. Opens the app once. */
export async function installFresh(env: AppInstallEnv, cfg: AppInstallConfig, src: string, signal?: AbortSignal): Promise<string> {
  let dir = env.systemApplications;
  if (!isWritable(dir)) {
    dir = path.join(env.home, "Applications");
    fs.mkdirSync(dir, { recursive: true });
  }
  const tmp = await copyApp(env, cfg, src, dir);
  const dest = path.join(dir, APP_BUNDLE_NAME);
  if (signal?.aborted || fs.existsSync(dest) || (await findInstalledApp(env))) {
    fs.rmSync(tmp, { recursive: true, force: true });
    fail(signal?.aborted ? "cancelled" : "copy", signal?.aborted ? "cancelled" : "an app appeared meanwhile");
  }
  fs.renameSync(tmp, dest);
  await env.exec(TOOLS.open, [dest]);
  return dest;
}

/** Older, not running: the old copy goes to ~/modularOS-kopie/<date>/, the new one takes its place. No opening. */
export async function replaceApp(env: AppInstallEnv, cfg: AppInstallConfig, src: string, old: InstalledApp, signal?: AbortSignal): Promise<{ path: string; backup: string } | "running"> {
  const dir = path.dirname(old.path);
  const tmp = await copyApp(env, cfg, src, dir);
  if (signal?.aborted) { fs.rmSync(tmp, { recursive: true, force: true }); fail("cancelled", "cancelled"); }
  if (await isAppRunning(env.exec, old.path)) { fs.rmSync(tmp, { recursive: true, force: true }); return "running"; }
  let backupDir = path.join(env.backupsDir, stamp(env.now()));
  for (let i = 2; fs.existsSync(backupDir); i++) backupDir = path.join(env.backupsDir, `${stamp(env.now())}-${i}`);
  fs.mkdirSync(backupDir, { recursive: true });
  const backup = path.join(backupDir, APP_BUNDLE_NAME);
  try { await moveDir(env, old.path, backup); } catch (e) {
    fs.rmSync(tmp, { recursive: true, force: true });
    fail("copy", `could not move the old copy aside: ${errText(e)}`);
  }
  try { fs.renameSync(tmp, old.path); } catch (e) {
    try { await moveDir(env, backup, old.path); } catch {}
    fs.rmSync(tmp, { recursive: true, force: true });
    fail("copy", `could not put the new copy in place: ${errText(e)}`);
  }
  return { path: old.path, backup };
}

// ---------------------------------------------------------------- one run

export type RunResult =
  | { status: "unsupported"; reason: "not-mac" | "intel" | "old-macos" }
  | { status: "disabled" }
  | { status: "not-configured"; missing: string[] }
  | { status: "not-due" }
  | { status: "locked" }
  | { status: "nothing"; reason: "up-to-date" | "newer" | "foreign" | "unknown-version"; installed: InstalledApp }
  | { status: "requested"; version: string; installed: InstalledApp }
  | { status: "gave-up"; version: string; attempts: number }
  | { status: "not-published"; version: string }
  | { status: "installed"; version: string; path: string; kind: "fresh" | "replace"; backup?: string }
  | { status: "failed"; version: string; code: InstallErrorCode; message: string }
  | { status: "cancelled"; version: string };

export interface RunOptions {
  /** "Install now": ignores the switch, the daily pace and the attempt limit. */
  manual?: boolean;
  signal?: AbortSignal;
  /** Called once a download/installation really starts (the K-C window). */
  onInstallStart?(info: { version: string; kind: "fresh" | "replace" }): void;
}

export function missingConfig(cfg: AppInstallConfig): string[] {
  const missing: string[] = [];
  if (!isVersion(cfg.version)) missing.push("version");
  if (!isTeamId(cfg.teamId)) missing.push("team ID");
  if (!isSparkleKey(cfg.sparklePublicKey)) missing.push("Sparkle public key");
  return missing;
}

export async function runAppInstall(env: AppInstallEnv, cfg: AppInstallConfig, opts: RunOptions = {}): Promise<RunResult> {
  const platform = await checkPlatform(env.platform, env.exec);
  if (!platform.supported) return { status: "unsupported", reason: platform.reason };
  const state = readState(env.stateDir);
  if (!opts.manual && !autoInstallEnabled(state)) return { status: "disabled" };
  const missing = missingConfig(cfg);
  if (missing.length) return { status: "not-configured", missing };
  if (!opts.manual && typeof state.lastCheckAt === "number" && env.now() - state.lastCheckAt < CHECK_EVERY_MS) return { status: "not-due" };

  const release = acquireLock(env);
  if (!release) return { status: "locked" };
  const result = await runLocked(env, cfg, opts).finally(release);
  updateState(env.stateDir, (s) => {
    const r = result as { version?: string; message?: string };
    s.last = { at: env.now(), version: cfg.version, status: result.status, ...(r.message ? { message: r.message } : {}) };
  }, env.pid);
  env.log?.(`app-install ${cfg.version}: ${result.status}${"message" in result ? ` (${result.message})` : ""}`);
  return result;
}

async function runLocked(env: AppInstallEnv, cfg: AppInstallConfig, opts: RunOptions): Promise<RunResult> {
  const version = cfg.version;
  updateState(env.stateDir, (s) => { s.lastCheckAt = env.now(); }, env.pid);
  const plan = await decide(env, cfg);
  if (plan.kind === "nothing") return { status: "nothing", reason: plan.reason, installed: plan.app };
  if (plan.kind === "request") {
    writeUpdateRequest(env.requestDir, version, env.now(), env.pid);
    return { status: "requested", version, installed: plan.app };
  }
  const attempts = readState(env.stateDir).attempts?.[version] ?? 0;
  if (!opts.manual && attempts >= MAX_ATTEMPTS) return { status: "gave-up", version, attempts };

  try {
    const meta = await fetchReleaseMeta(env, cfg, opts.signal);
    opts.onInstallStart?.({ version, kind: plan.kind });
    if (opts.signal?.aborted) fail("cancelled", "cancelled");
    const dmg = await downloadImage(env, cfg, meta, opts.signal);
    if (opts.signal?.aborted) fail("cancelled", "cancelled");
    const out = await withVerifiedImage<{ path: string; backup?: string } | "running">(env, cfg, dmg, async (app) => {
      if (opts.signal?.aborted) fail("cancelled", "cancelled");
      if (plan.kind === "fresh") return { path: await installFresh(env, cfg, app, opts.signal) };
      return replaceApp(env, cfg, app, plan.app, opts.signal);
    });
    if (out === "running" && plan.kind === "replace") {
      writeUpdateRequest(env.requestDir, version, env.now(), env.pid);
      return { status: "requested", version, installed: plan.app };
    }
    if (out === "running") return fail("copy", "unexpected state");
    updateState(env.stateDir, (s) => { if (s.attempts) delete s.attempts[version]; }, env.pid);
    try { fs.rmSync(dmg, { force: true }); } catch {}
    return { status: "installed", version, path: out.path, kind: plan.kind, ...(out.backup ? { backup: out.backup } : {}) };
  } catch (e) {
    const code: InstallErrorCode = e instanceof InstallError ? e.code : "copy";
    if (code === "not-found") return { status: "not-published", version };
    if (code === "cancelled") return { status: "cancelled", version };
    updateState(env.stateDir, (s) => { s.attempts = { ...(s.attempts ?? {}), [version]: (s.attempts?.[version] ?? 0) + 1 }; }, env.pid);
    return { status: "failed", version, code, message: errText(e) };
  }
}
