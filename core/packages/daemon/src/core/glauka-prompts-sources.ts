/** Agent Gallery 2B (projekt §6 kroki 1–4, kontrakt §3): czytniki źródeł promptów właściciela.
 *
 *  Źródła: Claude Code (`<claude>/history.jsonl` — wpisany tekst z zastępnikami wklejek; `<claude>/projects/<cwd>/<sid>.jsonl`
 *  bez `subagents/` — zapisy sesji, także worktree i agentów spoza historii) oraz Codex (`<codex>/sessions/**​/rollout-*.jsonl`,
 *  `<codex>/history.jsonl`). Pliki mają do wielu GB: czytanie strumieniowe porcjami 1 MiB (`O_NOFOLLOW`), w pamięci najwyżej
 *  jedna porcja i jedna linia ≤ `LINE_MAX`; dłuższa linia jest pomijana bez składania (to wynik narzędzia albo wklejka).
 *  Przed `JSON.parse` tani filtr bajtowy: linia bez `"user"` w ogóle nie jest dekodowana.
 *
 *  Zostaje wyłącznie tura człowieka: Claude `type:"user"` z tekstem, bez `tool_result`, `isMeta`, `isSidechain`,
 *  `isCompactSummary`, z `origin.kind:"human"` (albo bez pól pochodzenia); Codex `response_item`/`message`/rola `user`/
 *  `input_text`. Tekst wstrzyknięty (`<system-reminder>`, `<command-…>`, „Caveat:”, „[Request interrupted”, blok `<…>` Codexa)
 *  odpada. Wklejka (akapit > 1 500 znaków albo > 30 linii) zostaje jako zastępnik `[Pasted text · N lines]`.
 *  Maskowanie sekretów i danych osobowych jest zawsze przed zwróceniem tekstu (`cleanPrompt`). */
import { constants as fsConstants } from "node:fs";
import { open, readdir, stat } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { createHash } from "node:crypto";
import { GUIDE_FOLDER } from "./guide-bash-guard";
import { maskText } from "./journal-mask";
import { maskPiiCount } from "./pii-mask";
import { isHumanPromptRecord, userPromptText } from "./journal-results";
import { isInjectedPromptText } from "./journal";

export const CHUNK_BYTES = 1024 * 1024;
export const LINE_MAX = 1024 * 1024;
export const PROMPT_TEXT_MAX = 4000;
export const PASTE_CHARS = 1500;
export const PASTE_LINES = 30;
export const CODEX_DEPTH = 4;

export type PromptSrc = "claude" | "codex";
export type SourceKind = "claude-history" | "claude-session" | "codex-rollout" | "codex-history";
/** Kolejność czytania: przy duplikacie (sid, ± 5 s) wygrywa pierwszy — historia Claude (zastępniki wklejek), potem zapisy
 *  sesji, rollouty Codexa (z cwd), na końcu historia Codexa (bez cwd). */
export const KIND_ORDER: Record<SourceKind, number> = { "claude-history": 0, "claude-session": 1, "codex-rollout": 2, "codex-history": 3 };
export interface SourceFile { path: string; kind: SourceKind; src: PromptSrc; size: number; mtime: number }
/** Prompt prosto ze źródła, jeszcze przed czyszczeniem. `cwd` tylko w pamięci (do wyłączeń i nazwy projektu). */
export interface RawPrompt { at: number; src: PromptSrc; kind: SourceKind; sid: string; cwd: string | null; text: string }
export interface CleanPrompt { text: string; kind: "prompt" | "command"; chars: number; h: string; masked: { secrets: number; pii: number }; pasted: number }

// ── lista plików (bez czytania treści) ───────────────────────────────────────────────────────────

async function fileInfo(path: string, kind: SourceKind, src: PromptSrc): Promise<SourceFile | null> {
  try { const st = await stat(path); return st.isFile() ? { path, kind, src, size: st.size, mtime: st.mtimeMs } : null; } catch { return null; }
}
async function dirents(dir: string) { try { return await readdir(dir, { withFileTypes: true }); } catch { return []; } }

/** Folder przewodnika (`<dom>/modularOS-guide`, dom = katalog nad `~/.claude`). Rozmowa konfiguracyjna w nim nie jest
 *  „tym, jak pracujesz”: jej zapisy sesji nie wchodzą do liczenia ani do odczytu (po polu `cwd`, `claudeFiles`), a wpisy
 *  historii z tym folderem odpadają po polu `project` (bez tekstu). */
export function guideDirFor(claudeDir: string): string { return join(dirname(claudeDir), GUIDE_FOLDER); }
/** Nazwa katalogu zapisów sesji Claude Code dla folderu: każdy znak spoza liter i cyfr zamieniony na `-`. */
export function claudeProjectDirName(cwd: string): string { return cwd.replace(/[^A-Za-z0-9]/g, "-"); }
/** Folder roboczy leży w folderze przewodnika (sam folder albo jego podfolder). */
export function inGuideDir(cwd: string | null, guideDir: string): boolean {
  return !!cwd && (cwd === guideDir || cwd.startsWith(guideDir + "/"));
}

/** Początek zapisu sesji, w którym szukamy pola `cwd`. */
const CWD_HEAD_BYTES = 64 * 1024;
const CWD_HEAD_LINES = 8;
const CWD_FIELD = /"cwd"\s*:\s*("(?:[^"\\]|\\.)*")/;

/** Folder roboczy zapisu sesji Claude Code: samo pole `cwd` z pierwszych linii (do `CWD_HEAD_LINES`, `CWD_HEAD_BYTES`),
 *  wyjęte wyrażeniem bez dekodowania reszty linii; null = brak pola albo pliku. */
export async function sessionCwd(path: string): Promise<string | null> {
  let fh;
  try { fh = await open(path, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW); } catch { return null; }
  try {
    const buf = Buffer.alloc(CWD_HEAD_BYTES);
    const { bytesRead } = await fh.read(buf, 0, CWD_HEAD_BYTES, 0);
    const lines = buf.subarray(0, bytesRead).toString("utf8").split("\n").slice(0, CWD_HEAD_LINES);
    for (const line of lines) {
      const m = CWD_FIELD.exec(line);
      if (!m) continue;
      try { const v = JSON.parse(m[1]!); if (typeof v === "string" && v) return v; } catch { /* zła linia */ }
    }
    return null;
  } catch { return null; } finally { await fh.close().catch(() => undefined); }
}

export async function claudeFiles(claudeDir: string, guideDir: string = guideDirFor(claudeDir)): Promise<SourceFile[]> {
  return (await claudeFilesSplit(claudeDir, guideDir)).files;
}

/** Jak `claudeFiles`, plus identyfikatory sesji przewodnika (z nazw pominiętych plików, bez ich treści). */
export async function claudeFilesSplit(claudeDir: string, guideDir: string = guideDirFor(claudeDir)): Promise<{ files: SourceFile[]; guideSids: Set<string> }> {
  const out: SourceFile[] = [];
  const guideSids = new Set<string>();
  const h = await fileInfo(join(claudeDir, "history.jsonl"), "claude-history", "claude");
  if (h) out.push(h);
  // Nazwa katalogu zapisów nie rozstrzyga: `~/modularOS.guide` i `~/modularOS guide` mają ten sam katalog co przewodnik,
  // a podfolder przewodnika ma katalog z przedłużoną nazwą. W tych katalogach (i tylko w nich) rozstrzyga pole `cwd`
  // z początku pliku: zapis z folderem przewodnika nie jest liczony ani czytany; w katalogu o nazwie przewodnika zapis
  // bez pola `cwd` też nie (ostrożniej).
  const guide = claudeProjectDirName(guideDir);
  for (const d of await dirents(join(claudeDir, "projects"))) {
    if (!d.isDirectory()) continue;
    const exact = d.name === guide;
    const near = exact || d.name.startsWith(guide + "-");
    for (const f of await dirents(join(claudeDir, "projects", d.name))) {
      if (!f.isFile() || !f.name.endsWith(".jsonl")) continue; // `subagents/` to katalog — pomijany
      const path = join(claudeDir, "projects", d.name, f.name);
      if (near) {
        const cwd = await sessionCwd(path);
        if (cwd === null ? exact : inGuideDir(cwd, guideDir)) { guideSids.add(f.name.slice(0, -".jsonl".length)); continue; }
      }
      const i = await fileInfo(path, "claude-session", "claude");
      if (i) out.push(i);
    }
  }
  return { files: out, guideSids };
}

export async function codexFiles(codexDir: string): Promise<SourceFile[]> {
  const out: SourceFile[] = [];
  const h = await fileInfo(join(codexDir, "history.jsonl"), "codex-history", "codex");
  if (h) out.push(h);
  const walk = async (dir: string, depth: number): Promise<void> => {
    for (const d of await dirents(dir)) {
      if (d.isDirectory() && depth < CODEX_DEPTH) await walk(join(dir, d.name), depth + 1);
      else if (d.isFile() && d.name.startsWith("rollout-") && d.name.endsWith(".jsonl")) {
        const i = await fileInfo(join(dir, d.name), "codex-rollout", "codex");
        if (i) out.push(i);
      }
    }
  };
  await walk(join(codexDir, "sessions"), 0);
  return out;
}

// ── strumień linii ───────────────────────────────────────────────────────────────────────────────

export interface LineStats { lines: number; oversize: number; bytes: number }
const NL = 10;

/** Linie pliku od `start` (bajt na granicy linii). `onLine(buf, endOffset)`; `false` = przerwij.
 *  Zwraca offset końca ostatniej pełnej linii (kursor). Ostatnia niepełna linia (plik w trakcie zapisu) zostaje na później. */
export async function streamLines(path: string, start: number, onLine: (line: Buffer, end: number) => boolean | void,
  stats?: LineStats, shouldStop?: () => boolean): Promise<number> {
  const fh = await open(path, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW);
  let pos = start, cursor = start;
  let parts: Buffer[] = []; let partLen = 0; let skipping = false;
  const buf = Buffer.allocUnsafe(CHUNK_BYTES);
  try {
    for (;;) {
      if (shouldStop?.()) break;
      const { bytesRead } = await fh.read(buf, 0, CHUNK_BYTES, pos);
      if (!bytesRead) break;
      if (stats) stats.bytes += bytesRead;
      let i = 0;
      while (i < bytesRead) {
        const nl = buf.indexOf(NL, i);
        const end = nl === -1 || nl >= bytesRead ? bytesRead : nl;
        if (!skipping) {
          const piece = end - i;
          if (partLen + piece > LINE_MAX) { skipping = true; parts = []; partLen = 0; }
          else if (piece) { parts.push(Buffer.from(buf.subarray(i, end))); partLen += piece; }
        }
        if (nl === -1 || nl >= bytesRead) { i = bytesRead; break; }
        const lineEnd = pos + nl + 1;
        if (stats) stats.lines++;
        if (skipping) { if (stats) stats.oversize++; }
        else if (partLen) {
          const line = parts.length === 1 ? parts[0]! : Buffer.concat(parts, partLen);
          if (onLine(line, lineEnd) === false) { cursor = lineEnd; return cursor; }
        }
        parts = []; partLen = 0; skipping = false;
        cursor = lineEnd;
        i = nl + 1;
      }
      pos += bytesRead;
    }
  } finally { await fh.close(); }
  return cursor;
}

/** Ogon pliku (ostatnie `maxBytes`), od pierwszej pełnej linii, przez `O_NOFOLLOW`. */
export async function tailLines(path: string, maxBytes: number): Promise<Buffer[]> {
  let fh;
  try { fh = await open(path, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW); } catch { return []; }
  try {
    const st = await fh.stat();
    const start = Math.max(0, st.size - maxBytes);
    const buf = Buffer.alloc(st.size - start);
    await fh.read(buf, 0, buf.length, start);
    const out: Buffer[] = [];
    let i = 0;
    if (start > 0) { const nl = buf.indexOf(NL); i = nl === -1 ? buf.length : nl + 1; }
    while (i < buf.length) {
      const nl = buf.indexOf(NL, i);
      if (nl === -1) break; // niepełna ostatnia linia
      if (nl > i) out.push(buf.subarray(i, nl));
      i = nl + 1;
    }
    return out;
  } catch { return []; } finally { await fh.close(); }
}

/** Liczba linii bez dekodowania (status przed zgodą). */
export async function countLines(path: string): Promise<number> {
  const s: LineStats = { lines: 0, oversize: 0, bytes: 0 };
  try { await streamLines(path, 0, () => {}, s); } catch { return 0; }
  return s.lines;
}

// ── rozpoznanie rekordów ─────────────────────────────────────────────────────────────────────────

const USER_MARK = Buffer.from('"user"');
const TOOL_RESULT_MARK = Buffer.from('"type":"tool_result"');
const META_MARK = Buffer.from("session_meta");
const obj = (v: unknown): v is Record<string, any> => !!v && typeof v === "object" && !Array.isArray(v);
const parse = (line: Buffer): Record<string, any> | null => {
  if (line[0] !== 0x7b) return null;
  try { const r = JSON.parse(line.toString("utf8")); return obj(r) ? r : null; } catch { return null; }
};
const tsOf = (v: unknown): number | null => {
  const t = typeof v === "string" ? Date.parse(v) : typeof v === "number" ? (v < 1e12 ? v * 1000 : v) : NaN;
  return Number.isFinite(t) ? t : null;
};

/** Wynik rozpoznania jednej linii: prompt, wstrzyknięcie (liczone), albo nic. */
export type Recognized = { prompt: RawPrompt } | { injected: true } | null;

export interface ParseCtx { file: SourceFile; sid: string | null; cwd: string | null }

/** Codex: id i cwd sesji z `session_meta` (pierwsza linia rolloutu); inaczej id z nazwy pliku. */
export function codexSidFromName(path: string): string {
  const m = /rollout-.*?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$/i.exec(basename(path));
  return m ? m[1]! : basename(path, ".jsonl");
}

export function recognize(line: Buffer, ctx: ParseCtx): Recognized {
  const k = ctx.file.kind;
  if (k === "claude-history") {
    const r = parse(line);
    if (!r || typeof r.display !== "string") return null;
    const at = tsOf(r.timestamp);
    if (at === null || !r.display.trim()) return null;
    if (isInjectedPromptText(r.display)) return { injected: true };
    return { prompt: { at, src: "claude", kind: k, sid: typeof r.sessionId === "string" ? r.sessionId : "", cwd: typeof r.project === "string" ? r.project : null, text: r.display } };
  }
  if (k === "codex-history") {
    const r = parse(line);
    if (!r || typeof r.text !== "string") return null;
    const at = tsOf(r.ts);
    if (at === null || !r.text.trim()) return null;
    if (r.text.trimStart().startsWith("<")) return { injected: true };
    return { prompt: { at, src: "codex", kind: k, sid: typeof r.session_id === "string" ? r.session_id : "", cwd: null, text: r.text } };
  }
  if (k === "claude-session") {
    if (!line.includes(USER_MARK) || line.includes(TOOL_RESULT_MARK)) return null;
    const r = parse(line);
    if (!r || r.type !== "user") return null;
    const text = userPromptText(r);
    if (text === null || !text.trim()) return null;
    if (!isHumanPromptRecord(r)) return { injected: true };
    const at = tsOf(r.timestamp);
    if (at === null) return null;
    return { prompt: { at, src: "claude", kind: k, sid: typeof r.sessionId === "string" ? r.sessionId : basename(ctx.file.path, ".jsonl"),
      cwd: typeof r.cwd === "string" ? r.cwd : ctx.cwd, text } };
  }
  // codex-rollout
  if (!line.includes(USER_MARK) && !line.includes(META_MARK)) return null;
  const r = parse(line);
  if (!r) return null;
  const p = r.payload;
  if (r.type === "session_meta" && obj(p)) {
    if (typeof p.id === "string") ctx.sid = p.id;
    if (typeof p.cwd === "string") ctx.cwd = p.cwd;
    return null;
  }
  if (r.type !== "response_item" || !obj(p) || p.type !== "message" || p.role !== "user" || !Array.isArray(p.content)) return null;
  const text = p.content.filter((c: unknown) => obj(c) && c.type === "input_text" && typeof c.text === "string").map((c: any) => c.text as string).join("\n");
  if (!text.trim()) return null;
  if (text.trimStart().startsWith("<") || isInjectedPromptText(text)) return { injected: true };
  const at = tsOf(r.timestamp);
  if (at === null) return null;
  return { prompt: { at, src: "codex", kind: "codex-rollout", sid: ctx.sid ?? codexSidFromName(ctx.file.path), cwd: ctx.cwd, text } };
}

// ── czyszczenie ──────────────────────────────────────────────────────────────────────────────────

/** Wklejki zamieniane na zastępnik: akapit (bloki rozdzielone pustą linią) > 1 500 znaków albo > 30 linii. */
export function replacePastes(text: string): { text: string; pasted: number } {
  let pasted = 0;
  const out = text.split(/\n[ \t]*\n/).map((para) => {
    const lines = para.split("\n").length;
    if (para.length > PASTE_CHARS || lines > PASTE_LINES) { pasted++; return `[Pasted text · ${lines} lines]`; }
    return para;
  }).join("\n\n");
  return { text: out, pasted };
}

const REDACT = /\[redacted:[a-z-]+\]/g;
const countRe = (s: string, re: RegExp) => (s.match(re) ?? []).length;

/** Normalizacja do skrótu: małe litery, pojedyncze spacje. */
export function normalizeForHash(text: string): string { return text.toLowerCase().replace(/\s+/g, " ").trim(); }
/** Krótki identyfikator sesji (8 hex, skrót pełnego id) — w zbiorze nie ma pełnych identyfikatorów sesji. */
export function shortSid(sid: string): string { return sid ? createHash("sha256").update(sid, "utf8").digest("hex").slice(0, 8) : ""; }
export function promptHash(text: string): string { return createHash("sha256").update(normalizeForHash(text), "utf8").digest("hex").slice(0, 16); }

/** Tekst gotowy do zapisu: wklejki → zastępnik, sekrety i dane osobowe zamaskowane, ≤ 4 000 znaków. */
export function cleanPrompt(raw: string): CleanPrompt {
  // eslint-disable-next-line no-control-regex
  const base = raw.replace(/\r\n?/g, "\n").replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, " ").trim();
  const p = replacePastes(base);
  const before = countRe(p.text, REDACT);
  const s = maskText(p.text);
  const secrets = Math.max(0, countRe(s, REDACT) - before);
  const pii = maskPiiCount(s);
  const piiN = Object.values(pii.counts).reduce((a, b) => a + b, 0);
  let text = pii.text;
  if (text.length > PROMPT_TEXT_MAX) text = text.slice(0, PROMPT_TEXT_MAX - 1).trimEnd() + "…";
  return { text, kind: text.startsWith("/") ? "command" : "prompt", chars: text.length, h: promptHash(text), masked: { secrets, pii: piiN }, pasted: p.pasted };
}

/** Nazwa projektu: ostatni człon katalogu (worktree `.wt/<x>` → nazwa repo/x). */
export function projectName(cwd: string | null): string {
  if (!cwd) return "unknown";
  const parts = cwd.replace(/\/+$/, "").split("/").filter(Boolean);
  const wt = parts.lastIndexOf(".wt");
  if (wt > 0 && parts[wt + 1]) return `${parts[wt - 1]}/${parts[wt + 1]}`.slice(0, 80);
  return (parts[parts.length - 1] ?? "unknown").slice(0, 80);
}

export const PRIVATE_WORDS = ["private", "personal", "prywatne", "finance", "finanse", "secret"];
/** Szlif 13: systemowy korzeń macOS `/private/tmp`, `/private/var`, `/private/etc` (realpath katalogów tymczasowych) nie jest
 *  „prywatnym projektem” — bez tego każdy projekt w katalogu tymczasowym wypadał ze zbioru po cichu. */
export function looksPrivate(path: string): boolean {
  const p = path.toLowerCase().replace(/^\/private(?=\/(?:tmp|var|etc)(?:\/|$))/, "");
  return PRIVATE_WORDS.some((w) => p.includes(w));
}
