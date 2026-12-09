/** Agent Gallery, pakiet 1B (projekt §4.1, kontrakt §2 `/api/glauka/advisors/context`): kontekst doradcy ze ścieżek.
 *
 *  Reguły twarde (w kodzie, nie w pliku doradcy):
 *  - korzenie dozwolone: katalog domowy (ścieżka rzeczywista) oraz, gdy folder autopilota leży poza domem (piaskownica
 *    `MC_DOCK_DIR`), jego podkatalogi `characters/` i `vault/`;
 *  - odmowa (`denied`): `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config`, `~/.claude`, `~/.codex`, `~/Library`, `~/.modular-context`
 *    poza `autopilot/vault/` i `autopilot/characters/`, `/Volumes`, oraz każdy człon ścieżki pasujący do `.env*`, `*.pem`,
 *    `*.key`, `id_*`, `*credentials*`, `*secret*`, `*.sqlite*`, `*.keychain*`;
 *  - dowiązanie w ścieżce, które prowadzi poza korzeń, albo dowiązanie jako ostatni człon = `symlink`; w katalogach dowiązania
 *    są pomijane; otwarcie z `O_NOFOLLOW` i porównaniem dev/ino;
 *  - plik ≤ 256 KB, UTF-8, bez bajtu zerowego (inaczej `not-text`); z pliku ≤ 6 000 znaków; katalog do głębokości 2,
 *    ≤ 40 plików od najnowszych, bez plików z kropką, `node_modules`, `.git`; razem ≤ 24 000 znaków (reszta `limit`);
 *  - ścieżka niepotwierdzona w galerii = `unconfirmed`, nieczytana;
 *  - każdy fragment po `maskText` + `maskPii` (przed modelem i przed podglądem).
 *  Raport zawiera wyłącznie ścieżki i liczby. Bez *Sync. */
import { constants as fsConstants } from "node:fs";
import { lstat, open, readdir, realpath, type FileHandle } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, join, relative, sep } from "node:path";
import { maskAll } from "./pii-mask";
import type { AdvisorPath } from "./glauka-advisors";

export const CONTEXT_FILE_BYTES = 256 * 1024;
export const CONTEXT_FILE_CHARS = 6_000;
export const CONTEXT_TOTAL_CHARS = 24_000;
export const CONTEXT_DIR_FILES = 40;
export const CONTEXT_DIR_DEPTH = 2;
export const CONTEXT_PREVIEW_CHARS = 2_000;
const SKIPPED_MAX = 60;
const OPEN_FLAGS = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);

export type SkipWhy = "denied" | "outside-home" | "symlink" | "too-large" | "not-text" | "unconfirmed" | "missing" | "limit";
export interface ContextReport { files: { path: string; chars: number; clipped: boolean }[]; skipped: { path: string; why: SkipWhy }[]; chars: number; max: number }
export interface ContextChunk { path: string; rel: string; text: string }
export interface ContextResult { report: ContextReport; chunks: ContextChunk[] }
export interface ContextOptions { home?: string; autopilotDir?: string }

const DENIED_TOP = new Set([".ssh", ".aws", ".gnupg", ".config", ".claude", ".codex", "Library"]);
const DENIED_NAME = [/^\.env/i, /\.pem$/i, /\.key$/i, /^id_/i, /credentials/i, /secret/i, /\.sqlite/i, /\.keychain/i];
const SKIP_DIR = new Set(["node_modules", ".git"]);

const under = (p: string, root: string) => p === root || p.startsWith(root.endsWith(sep) ? root : root + sep);

interface Roots { home: string; homeReal: string; allowed: string[]; mc: string[] }
async function roots(opts: ContextOptions): Promise<Roots> {
  const home = opts.home ?? homedir();
  const real = async (p: string) => { try { return await realpath(p); } catch { return p; } };
  const homeReal = await real(home);
  const allowed: string[] = [];
  if (opts.autopilotDir) for (const d of ["characters", "vault"]) { allowed.push(join(opts.autopilotDir, d)); allowed.push(join(await real(opts.autopilotDir), d)); }
  return { home, homeReal, allowed, mc: [join(home, ".modular-context"), join(homeReal, ".modular-context")] };
}

/** Odmowa po samej ścieżce (bez dysku): zastrzeżone katalogi domu, `/Volumes`, nazwy członów. */
export function deniedPath(p: string, r: { home: string; homeReal: string; allowed: string[]; mc: string[] }): boolean {
  if (under(p, "/Volumes")) return true;
  if (r.allowed.some((a) => under(p, a))) return segmentsDenied(p, r.allowed.find((a) => under(p, a))!);
  for (const h of [r.home, r.homeReal]) {
    if (!under(p, h)) continue;
    const rel = relative(h, p);
    const top = rel.split(sep)[0] ?? "";
    if (DENIED_TOP.has(top)) return true;
    if (top === ".modular-context") return true;
    return segmentsDenied(p, h);
  }
  return false;
}
function segmentsDenied(p: string, root: string): boolean {
  const rel = relative(root, p);
  return rel.split(sep).filter(Boolean).some((s) => DENIED_NAME.some((re) => re.test(s)));
}

const inRoots = (p: string, r: Roots) => under(p, r.home) || under(p, r.homeReal) || r.allowed.some((a) => under(p, a));

type FileRead = { ok: true; text: string } | { ok: false; why: SkipWhy };
async function readText(path: string): Promise<FileRead> {
  let st;
  try { st = await lstat(path); } catch { return { ok: false, why: "missing" }; }
  if (st.isSymbolicLink()) return { ok: false, why: "symlink" };
  if (!st.isFile()) return { ok: false, why: "not-text" };
  if (st.size > CONTEXT_FILE_BYTES) return { ok: false, why: "too-large" };
  let fd: FileHandle;
  try { fd = await open(path, OPEN_FLAGS); } catch { return { ok: false, why: "symlink" }; }
  try {
    const fst = await fd.stat();
    if (!fst.isFile() || fst.dev !== st.dev || fst.ino !== st.ino) return { ok: false, why: "symlink" };
    const buf = Buffer.alloc(CONTEXT_FILE_BYTES + 1);
    let n = 0;
    for (;;) { const { bytesRead } = await fd.read(buf, n, buf.length - n, null); if (bytesRead <= 0) break; n += bytesRead; if (n > CONTEXT_FILE_BYTES) break; }
    if (n > CONTEXT_FILE_BYTES) return { ok: false, why: "too-large" };
    const data = buf.subarray(0, n);
    if (data.includes(0)) return { ok: false, why: "not-text" };
    try { return { ok: true, text: new TextDecoder("utf-8", { fatal: true }).decode(data).replace(/^﻿/, "") }; } catch { return { ok: false, why: "not-text" }; }
  } catch { return { ok: false, why: "not-text" }; }
  finally { await fd.close().catch(() => undefined); }
}

/** Pliki katalogu (głębokość ≤ 2), bez kropek, `node_modules`, `.git`, dowiązań; od najnowszych. */
async function walk(dir: string, r: Roots, skipped: ContextReport["skipped"]): Promise<string[]> {
  const found: { p: string; m: number }[] = [];
  const walk = async (d: string, depth: number) => {
    let names: string[];
    try { names = await readdir(d); } catch { return; }
    for (const n of names) {
      if (n.startsWith(".") || SKIP_DIR.has(n)) continue;
      const p = join(d, n);
      let st;
      try { st = await lstat(p); } catch { continue; }
      if (st.isSymbolicLink()) { skipped.push({ path: p, why: "symlink" }); continue; }
      if (deniedPath(p, r)) { skipped.push({ path: p, why: "denied" }); continue; }
      if (st.isDirectory()) { if (depth < CONTEXT_DIR_DEPTH) await walk(p, depth + 1); continue; }
      if (st.isFile()) found.push({ p, m: st.mtimeMs });
    }
  };
  await walk(dir, 1);
  found.sort((a, b) => b.m - a.m || (a.p < b.p ? -1 : 1));
  for (const f of found.slice(CONTEXT_DIR_FILES)) skipped.push({ path: f.p, why: "limit" });
  return found.slice(0, CONTEXT_DIR_FILES).map((f) => f.p);
}

/** Rozwiązanie jednej ścieżki doradcy: powód odmowy albo lista plików do czytania. */
async function resolveOne(path: string, r: Roots): Promise<{ why: SkipWhy } | { files: string[]; dir: boolean; real: string }> {
  if (!inRoots(path, r)) return { why: "outside-home" };
  if (deniedPath(path, r)) return { why: "denied" };
  let st;
  try { st = await lstat(path); } catch { return { why: "missing" }; }
  if (st.isSymbolicLink()) return { why: "symlink" };
  let real: string;
  try { real = await realpath(path); } catch { return { why: "missing" }; }
  // Dowiązanie gdzieś w drodze: ścieżka rzeczywista musi zostać w korzeniu i nie trafić w odmowę.
  if (!inRoots(real, r)) return { why: "symlink" };
  if (deniedPath(real, r)) return { why: "denied" };
  if (st.isDirectory()) return { files: [], dir: true, real };
  if (!st.isFile()) return { why: "not-text" };
  return { files: [real], dir: false, real };
}

/** Pełne rozwiązanie kontekstu doradcy (bez modelu). `paths` z `Advisor.sources.paths`. */
export async function resolveContext(paths: readonly AdvisorPath[], opts: ContextOptions = {}): Promise<ContextResult> {
  const r = await roots(opts);
  const report: ContextReport = { files: [], skipped: [], chars: 0, max: CONTEXT_TOTAL_CHARS };
  const chunks: ContextChunk[] = [];
  const seen = new Set<string>();
  let full = false;
  for (const p of paths) {
    if (!p.confirmed) { report.skipped.push({ path: p.path, why: "unconfirmed" }); continue; }
    const res = await resolveOne(p.path, r);
    if ("why" in res) { report.skipped.push({ path: p.path, why: res.why }); continue; }
    const files = res.dir ? await walk(res.real, r, report.skipped) : res.files;
    for (const f of files) {
      if (seen.has(f)) continue;
      seen.add(f);
      if (full) { report.skipped.push({ path: f, why: "limit" }); continue; }
      const t = await readText(f);
      if (!t.ok) { report.skipped.push({ path: f, why: t.why }); continue; }
      // Maskowanie przed przycięciem i liczeniem (to, co pójdzie do modelu).
      let text = maskAll(t.text);
      let clipped = false;
      if (text.length > CONTEXT_FILE_CHARS) { text = text.slice(0, CONTEXT_FILE_CHARS); clipped = true; }
      const room = CONTEXT_TOTAL_CHARS - report.chars;
      if (text.length > room) { text = text.slice(0, Math.max(0, room)); clipped = true; full = true; }
      if (!text) { report.skipped.push({ path: f, why: "limit" }); full = true; continue; }
      report.files.push({ path: f, chars: text.length, clipped });
      report.chars += text.length;
      chunks.push({ path: f, rel: relLabel(f, res.dir ? res.real : null, r), text });
      if (report.chars >= CONTEXT_TOTAL_CHARS) full = true;
    }
  }
  if (report.skipped.length > SKIPPED_MAX) report.skipped = report.skipped.slice(0, SKIPPED_MAX);
  return { report, chunks };
}

/** Etykieta pliku dla modelu: względna do katalogu z listy albo do domu (bez pełnej ścieżki). */
function relLabel(f: string, dir: string | null, r: Roots): string {
  if (dir) return join(basename(dir), relative(dir, f));
  for (const h of [r.homeReal, r.home]) if (under(f, h)) return "~/" + relative(h, f);
  return basename(f);
}

/** Podgląd jednego pliku z raportu (≤ 2000 znaków, po maskowaniu). Ścieżki spoza `report.files` = null. */
export async function previewContext(paths: readonly AdvisorPath[], path: string, opts: ContextOptions = {}): Promise<string | null> {
  const { chunks } = await resolveContext(paths, opts);
  const c = chunks.find((x) => x.path === path);
  return c ? c.text.slice(0, CONTEXT_PREVIEW_CHARS) : null;
}
