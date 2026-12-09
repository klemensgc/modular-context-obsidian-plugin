/** Backlog transkryptów dla mini-sekcji TRANSCRIPTS.
 *
 *  Reguły (vault z własnym skryptem synchronizacji backlogu musi stosować te same):
 *   1. sprawdzenie  = git fetch origin master (tylko referencje) + git ls-tree origin/master
 *                     _transcripts-backlog/; .gitkeep i pliki z kropką na początku pomijane;
 *   2. na liście    = w nagłówku (linie przed pierwszym `---`, maks. 30) linia `**Source:** …`;
 *                     gdy ustawienie „Transcripts: sources” (lista słów) nie jest puste, wartość
 *                     Source musi zawierać jedno z nich (bez wielkości liter). Pusta lista = każde
 *                     źródło. Wartość domyślna: DEFAULT_TRANSCRIPT_SOURCES (transcripts-sources.ts);
 *   3. tytuł        = pierwsza linia `# …` nagłówka, inaczej nazwa pliku bez rozszerzenia;
 *      data         = RRRR-MM-DD z `**Date:** …` (pierwsze 10 znaków), inaczej z tytułu
 *                     (RRRR-MM-DD albo D-M-RRRR / D M RRRR / D.M.RRRR), inaczej z nazwy pliku;
 *   4. przetworzony = identyczna treść (hash blobu gita) istnieje gdzieś w _transcripts/** w
 *                     origin/master albo lokalnie; zapas: ten sam tytuł (bez wielkości liter i
 *                     nadmiarowych spacji) i ta sama data;
 *   5. lokalnie     = plik o tej samej ścieżce istnieje w _transcripts-backlog/ na dysku;
 *   6. pobranie     = git cat-file blob <sha z ls-tree> zapisane jako zwykły plik (O_EXCL:
 *                     istniejący plik nigdy nie jest nadpisany), bez git add. Po hashu, nie po
 *                     ścieżce: git na macOS (core.precomposeunicode) zamienia ścieżki z argv na
 *                     NFC, a nazwy z polskimi znakami bywają w drzewie w NFD („ą” = a + U+0328),
 *                     więc `git show <commit>:<ścieżka>` dawał „does not exist”.
 *  Nic poza tym nie zmienia drzewa ani indeksu: z gita wołane są wyłącznie fetch, rev-parse,
 *  ls-tree i cat-file. Każde wywołanie ma limit czasu, cwd = vault.
 *
 *  Logika nie zna Obsidiana: git i system plików wchodzą jako zależności (testy na atrapie gita). */
import { createHash } from "crypto";
import { spawn } from "child_process";
import * as fs from "fs";
import * as nodePath from "path";
import { DEFAULT_TRANSCRIPT_SOURCES } from "./transcripts-sources";

export const BACKLOG_DIR = "_transcripts-backlog";
export const PROCESSED_DIR = "_transcripts";
export const REMOTE = "origin";
export const BRANCH = "master";
export const DEFAULT_TIMEOUT_MS = 30_000;
export const HEADER_MAX_LINES = 30;
/** Jedyne podkomendy gita, których używa ten moduł (żadna nie rusza drzewa ani indeksu). */
export const GIT_SUBCOMMANDS = ["fetch", "rev-parse", "ls-tree", "cat-file"] as const;

const ISO_DAY_RE = /(\d{4})-(\d{2})-(\d{2})/;
const DMY_RE = /(?<!\d)(\d{1,2})[-. ](\d{1,2})[-. ](\d{4})(?!\d)/;
const HEADER_FIELD_RE = /^\*\*(Date|Source|Duration):\*\*\s*(.*)$/;
// str.splitlines() z Pythona: te same separatory linii.
const LINE_SPLIT_RE = /\r\n|[\n\r\v\f\x1c\x1d\x1e\x85\u2028\u2029]/;

export class GitError extends Error {}

/** git <args> w katalogu vaulta; stdout jako bajty. Błąd albo przekroczony czas → GitError. */
export type GitRun = (args: string[], input?: Buffer) => Promise<Buffer>;

export interface LocalFile { rel: string; mtimeMs: number; size: number }

/** Dostęp do plików vaulta; ścieżki względne od korzenia vaulta, z „/”. */
export interface BacklogFs {
  /** Zwykłe pliki pod relRoot (bez dowiązań), ścieżki względne od relRoot. Brak katalogu → []. */
  list(relRoot: string): Promise<LocalFile[]>;
  read(rel: string): Promise<Buffer | null>;
  /** Jak os.path.lexists: istnieje cokolwiek pod tą ścieżką (też zepsute dowiązanie). */
  lexists(rel: string): Promise<boolean>;
  /** Zapis O_EXCL: false, gdy plik już istnieje (nigdy nie nadpisuje). */
  writeExclusive(rel: string, data: Buffer): Promise<boolean>;
  /** mtime w ms dla ścieżki względnej albo absolutnej; brak pliku → null. */
  mtime(p: string): Promise<number | null>;
}

export interface BacklogDeps {
  git: GitRun;
  fs: BacklogFs;
  /** Pamięć hashy plików _transcripts/** między skanami (klucz: ścieżka, ważny przy tym samym mtime i rozmiarze). */
  cache?: Map<string, { mtimeMs: number; size: number; sha: string; head: Buffer }>;
}

export function blobSha(data: Uint8Array): string {
  const h = createHash("sha1");
  h.update(Buffer.from(`blob ${data.length}\0`, "latin1"));
  h.update(data);
  return h.digest("hex");
}

// ── nagłówek ────────────────────────────────────────────────────────────────

export interface TranscriptHeader {
  title: string;
  day: string | null;
  dayFrom: "naglowek" | "tytul" | "nazwa" | null;
  dateRaw: string | null;
  duration: string | null;
  source: string | null;
}

function isoDay(y: number, m: number, d: number): string | null {
  if (y < 1 || y > 9999 || m < 1 || m > 12 || d < 1) return null;
  const leap = (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
  const max = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1];
  if (d > max) return null;
  return `${String(y).padStart(4, "0")}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
}

export function dayFromText(text: string | null | undefined): string | null {
  if (!text) return null;
  let m = ISO_DAY_RE.exec(text);
  if (m) return isoDay(+m[1], +m[2], +m[3]);
  m = DMY_RE.exec(text);
  if (!m) return null;
  return isoDay(+m[3], +m[2], +m[1]);
}

function fileStem(filename: string): string {
  const base = filename.split("/").pop() ?? filename;
  const i = base.lastIndexOf(".");
  return i > 0 ? base.slice(0, i) : base;
}

/** Tytuł, data, źródło, czas trwania z nagłówka surowego transkryptu (bez frontmattera). */
export function parseHeader(data: Uint8Array, filename: string): TranscriptHeader {
  const text = new TextDecoder("utf-8").decode(data.subarray(0, 16384));
  const lines = text.split(LINE_SPLIT_RE);
  let title: string | null = null, source: string | null = null, dateRaw: string | null = null, duration: string | null = null;
  for (let i = 0; i < Math.min(lines.length, HEADER_MAX_LINES); i++) {
    const line = lines[i].trim();
    if (line === "---" && i > 0) break;
    if (title === null && line.startsWith("# ")) { title = line.slice(2).trim(); continue; }
    const m = HEADER_FIELD_RE.exec(line);
    if (m) {
      const val = m[2].trim();
      if (m[1] === "Date" && dateRaw === null) dateRaw = val;
      else if (m[1] === "Source" && source === null) source = val;
      else if (m[1] === "Duration" && duration === null) duration = val;
    }
  }
  const stem = fileStem(filename);
  if (!title) title = stem;
  let day: string | null = null;
  let dayFrom: TranscriptHeader["dayFrom"] = null;
  if (dateRaw) { day = dayFromText(dateRaw.slice(0, 10)); dayFrom = day ? "naglowek" : null; }
  if (!day) { day = dayFromText(title); dayFrom = day ? "tytul" : null; }
  if (!day) { day = dayFromText(stem); dayFrom = day ? "nazwa" : null; }
  return { title, day, dayFrom, dateRaw, duration, source };
}

// ── źródła (ustawienie „Transcripts: sources”) ──────────────────────────────

/** Lista słów źródeł z data.json (`transcriptSources`: napis z przecinkami albo tablica napisów).
 *  Brak wartości albo zły typ → `fallback`; pusty napis → [] (każde źródło). Małe litery, bez pustych. */
export function normalizeSources(raw: unknown, fallback: readonly string[] = DEFAULT_TRANSCRIPT_SOURCES): string[] {
  let parts: unknown[];
  if (typeof raw === "string") parts = raw.split(",");
  else if (Array.isArray(raw)) parts = raw;
  else return [...fallback];
  const out: string[] = [];
  for (const p of parts) {
    if (typeof p !== "string") continue;
    const w = p.trim().toLowerCase();
    if (w && !out.includes(w)) out.push(w);
  }
  return out;
}

/** Wiersz na liście panelu: jest linia Source i (pusta lista) dowolne źródło albo źródło zawiera jedno ze słów. */
export function sourceListed(source: string | null, sources: readonly string[]): boolean {
  if (!source || !source.trim()) return false;
  if (!sources.length) return true;
  const s = source.toLowerCase();
  return sources.some((w) => s.includes(w.toLowerCase()));
}

export function titleKey(title: string | null, day: string | null): string | null {
  if (!title || !day) return null;
  return title.split(/\s+/).filter(Boolean).join(" ").toLowerCase() + "\u0000" + day;
}

// ── git: fetch, drzewo, bloby ───────────────────────────────────────────────

export interface FetchResult { ok: boolean; error: string | null }

export async function fetchOrigin(git: GitRun): Promise<FetchResult> {
  try {
    await git(["fetch", "--quiet", "--no-tags", REMOTE, `+refs/heads/${BRANCH}:refs/remotes/${REMOTE}/${BRANCH}`]);
    return { ok: true, error: null };
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : String(e) };
  }
}

export async function resolveCommit(git: GitRun): Promise<string> {
  try {
    const out = await git(["rev-parse", "--verify", "-q", `refs/remotes/${REMOTE}/${BRANCH}^{commit}`]);
    const sha = out.toString("utf8").trim();
    if (sha) return sha;
  } catch { /* niżej */ }
  throw new GitError(`no ${REMOTE}/${BRANCH} ref (never fetched?)`);
}

export interface TreeEntry { path: string; sha: string; size: number | null }

/** Bloby pod prefix/ w commicie (rekurencyjnie). */
export async function lsTree(git: GitRun, commit: string, prefix: string): Promise<TreeEntry[]> {
  const out = await git(["ls-tree", "-r", "-l", "-z", commit, "--", prefix + "/"]);
  const entries: TreeEntry[] = [];
  for (const rec of out.toString("utf8").split("\0")) {
    if (!rec) continue;
    const tab = rec.indexOf("\t");
    if (tab < 0) continue;
    const parts = rec.slice(0, tab).split(/\s+/).filter(Boolean);
    if (parts.length < 4 || parts[1] !== "blob") continue;
    entries.push({ path: rec.slice(tab + 1), sha: parts[2], size: /^\d+$/.test(parts[3]) ? Number(parts[3]) : null });
  }
  return entries;
}

/** {sha: bajty} jednym `git cat-file --batch`. */
export async function readBlobs(git: GitRun, shas: string[]): Promise<Map<string, Buffer>> {
  const uniq = [...new Set(shas)];
  const res = new Map<string, Buffer>();
  if (!uniq.length) return res;
  const out = await git(["cat-file", "--batch"], Buffer.from(uniq.join("\n") + "\n", "utf8"));
  let pos = 0;
  for (const sha of uniq) {
    const nl = out.indexOf(0x0a, pos);
    if (nl < 0) break;
    const head = out.subarray(pos, nl).toString("utf8").split(" ");
    pos = nl + 1;
    if (head.length >= 2 && head[1] === "missing") continue;
    const size = Number(head[2]);
    res.set(sha, out.subarray(pos, pos + size));
    pos += size + 1;
  }
  return res;
}

// ── co już przetworzone ─────────────────────────────────────────────────────

export type MatchKind = "tresc" | "tytul+data";

/** Co już jest w _transcripts/** — po hashu blobu, a w zapasie po (tytuł, data). */
export class ProcessedIndex {
  private bySha = new Map<string, string>();
  private local: Array<{ path: string; head: Buffer }> = [];
  private remoteOnly: Array<{ path: string; sha: string }> = [];
  private titles: Map<string, string> | null = null;

  private constructor(private deps: BacklogDeps) {}

  static async build(deps: BacklogDeps, commit: string): Promise<ProcessedIndex> {
    const idx = new ProcessedIndex(deps);
    const cache = deps.cache;
    for (const f of await deps.fs.list(PROCESSED_DIR)) {
      const path = `${PROCESSED_DIR}/${f.rel}`;
      let hit = cache?.get(path);
      if (!hit || hit.mtimeMs !== f.mtimeMs || hit.size !== f.size) {
        const data = await deps.fs.read(path);
        if (!data) continue;
        hit = { mtimeMs: f.mtimeMs, size: f.size, sha: blobSha(data), head: Buffer.from(data.subarray(0, 8192)) };
        cache?.set(path, hit);
      }
      if (!idx.bySha.has(hit.sha)) idx.bySha.set(hit.sha, path);
      idx.local.push({ path, head: hit.head });
    }
    for (const e of await lsTree(deps.git, commit, PROCESSED_DIR)) {
      if (!idx.bySha.has(e.sha)) {
        idx.bySha.set(e.sha, e.path);
        idx.remoteOnly.push({ path: e.path, sha: e.sha });
      }
    }
    return idx;
  }

  private async titleIndex(): Promise<Map<string, string>> {
    if (this.titles) return this.titles;
    const titles = new Map<string, string>();
    for (const { path, head } of this.local) {
      if (!path.endsWith(".md")) continue;
      const h = parseHeader(head, path);
      const key = titleKey(h.title, h.day);
      if (key && !titles.has(key)) titles.set(key, path);
    }
    const md = this.remoteOnly.filter((r) => r.path.endsWith(".md"));
    const blobs = await readBlobs(this.deps.git, md.map((r) => r.sha));
    for (const { path, sha } of md) {
      const data = blobs.get(sha);
      if (!data) continue;
      const h = parseHeader(data, path);
      const key = titleKey(h.title, h.day);
      if (key && !titles.has(key)) titles.set(key, path);
    }
    this.titles = titles;
    return titles;
  }

  async match(sha: string, header: TranscriptHeader): Promise<{ path: string | null; how: MatchKind | null }> {
    const bySha = this.bySha.get(sha);
    if (bySha) return { path: bySha, how: "tresc" };
    const key = titleKey(header.title, header.day);
    if (key) {
      const hit = (await this.titleIndex()).get(key);
      if (hit) return { path: hit, how: "tytul+data" };
    }
    return { path: null, how: null };
  }
}

// ── skan ────────────────────────────────────────────────────────────────────

export interface BacklogEntry extends TranscriptHeader {
  /** Ścieżka w repo, np. `_transcripts-backlog/Corner Bistro.md`. */
  path: string;
  name: string;
  blob: string;
  size: number | null;
  processed: boolean;
  processedAs: string | null;
  match: MatchKind | null;
  /** Plik o tej ścieżce leży na dysku. */
  local: boolean;
  /** Lokalna kopia ma tę samą treść co origin/master (null: brak albo nie do odczytu). */
  localSame: boolean | null;
  /** Wiersz panelu: źródło pasuje do listy źródeł skanu (`sourceListed`). */
  listed: boolean;
}

export interface BacklogReport {
  commit: string;
  /** null = skan bez fetcha (odczyt listy z ostatniego fetcha). */
  fetch: FetchResult | null;
  checkedAt: number;
  entries: BacklogEntry[];
  /** Lista źródeł, z którą liczono `listed` (po normalizeSources). */
  sources: string[];
  summary: { all: number; listed: number; listedProcessed: number; listedUnprocessed: number };
}

/** Kolejność listy: najnowsze na górze (dzień, potem pełna data z nagłówka, potem nazwa). */
export function compareEntries(a: BacklogEntry, b: BacklogEntry): number {
  const da = a.day ?? "", db = b.day ?? "";
  if (da !== db) return da < db ? 1 : -1;
  const ta = a.dateRaw ?? "", tb = b.dateRaw ?? "";
  if (ta !== tb) return ta < tb ? 1 : -1;
  const na = a.name.toLowerCase(), nb = b.name.toLowerCase();
  return na === nb ? 0 : na < nb ? 1 : -1;
}

/** Wspólny rdzeń ⟳ i odczytu przy starcie. Nie pisze w drzewie ani w indeksie.
 *  `fetch: false` czyta listę z ostatniego fetcha (bez sieci). `sources`: lista słów źródeł
 *  (brak = DEFAULT_TRANSCRIPT_SOURCES, [] = każde źródło). */
export async function scanBacklog(
  deps: BacklogDeps,
  opts: { fetch: boolean; now?: () => number; sources?: readonly string[] },
): Promise<BacklogReport> {
  const sources = normalizeSources(opts.sources ?? DEFAULT_TRANSCRIPT_SOURCES, []);
  const fetchRes = opts.fetch ? await fetchOrigin(deps.git) : null;
  const commit = await resolveCommit(deps.git);
  const entries = (await lsTree(deps.git, commit, BACKLOG_DIR)).filter((e) => !(e.path.split("/").pop() ?? "").startsWith("."));
  const blobs = await readBlobs(deps.git, entries.map((e) => e.sha));
  const index = await ProcessedIndex.build(deps, commit);
  const out: BacklogEntry[] = [];
  for (const e of entries) {
    const header = parseHeader(blobs.get(e.sha) ?? Buffer.alloc(0), e.path);
    const m = await index.match(e.sha, header);
    const local = await deps.fs.lexists(e.path);
    let localSame: boolean | null = null;
    if (local) {
      const data = await deps.fs.read(e.path);
      localSame = data ? blobSha(data) === e.sha : null;
    }
    out.push({
      ...header, path: e.path, name: e.path.split("/").pop() ?? e.path, blob: e.sha, size: e.size,
      processed: m.path !== null, processedAs: m.path, match: m.how, local, localSame,
      listed: sourceListed(header.source, sources),
    });
  }
  out.sort(compareEntries);
  const listed = out.filter((f) => f.listed);
  return {
    commit,
    fetch: fetchRes,
    checkedAt: (opts.now ?? Date.now)(),
    entries: out,
    sources,
    summary: {
      all: out.length,
      listed: listed.length,
      listedProcessed: listed.filter((f) => f.processed).length,
      listedUnprocessed: listed.filter((f) => !f.processed).length,
    },
  };
}

// ── pobranie ────────────────────────────────────────────────────────────────

export function assertBacklogPath(path: string): void {
  const parts = path.split("/");
  if (parts[0] !== BACKLOG_DIR || parts.length < 2 || parts.some((p) => p === "" || p === "." || p === "..")) {
    throw new GitError(`unsafe path: ${JSON.stringify(path)}`);
  }
}

/** Zapis jednego pliku z origin/master. true = zapisany, false = już istniał (nietknięty).
 *  Treść po hashu blobu z ls-tree (reguła 6), nie po ścieżce: `commit` zostaje w sygnaturze. */
export async function downloadBacklogFile(deps: BacklogDeps, _commit: string, path: string, sha: string): Promise<boolean> {
  assertBacklogPath(path);
  if (!/^[0-9a-f]{40}([0-9a-f]{24})?$/.test(sha)) throw new GitError(`git cat-file: ${path} does not match blob ${sha.slice(0, 10)}`);
  if (await deps.fs.lexists(path)) return false;
  const data = await deps.git(["cat-file", "blob", sha]);
  if (blobSha(data) !== sha) throw new GitError(`git cat-file: ${path} does not match blob ${sha.slice(0, 10)}`);
  return deps.fs.writeExclusive(path, data);
}

/** Który plik wstawić/otworzyć dla wiersza: przetworzona kopia leżąca lokalnie w _transcripts/**
 *  (nic nie zapisujemy), istniejący plik backlogu (nigdy nie nadpisywany) albo plik ściągnięty
 *  teraz z origin/master. Zwraca ścieżkę względną od vaulta. */
export async function resolveEntryFile(deps: BacklogDeps, commit: string, e: BacklogEntry): Promise<{ rel: string; downloaded: boolean }> {
  if (e.processedAs && e.processedAs.startsWith(PROCESSED_DIR + "/") && (await deps.fs.lexists(e.processedAs))) {
    return { rel: e.processedAs, downloaded: false };
  }
  if (await deps.fs.lexists(e.path)) return { rel: e.path, downloaded: false };
  const wrote = await downloadBacklogFile(deps, commit, e.path, e.blob);
  return { rel: e.path, downloaded: wrote };
}

/** Czas ostatniego fetcha (mtime FETCH_HEAD); null, gdy nigdy nie pobierano. */
export async function lastFetchAt(deps: BacklogDeps): Promise<number | null> {
  try {
    const p = (await deps.git(["rev-parse", "--git-path", "FETCH_HEAD"])).toString("utf8").trim();
    return p ? await deps.fs.mtime(p) : null;
  } catch {
    return null;
  }
}

// ── pomocnicze dla panelu (czyste) ──────────────────────────────────────────

/** Wiersze panelu: tylko źródła z listy skanu (`listed`), najnowsze na górze. */
export function panelRows(report: BacklogReport | null): BacklogEntry[] {
  return report ? report.entries.filter((e) => e.listed) : [];
}

/** Ile nieprzetworzonych wierszy przybyło względem poprzedniej listy (po treści). */
export function countNew(prev: BacklogReport | null, next: BacklogReport): number {
  const seen = new Set(panelRows(prev).map((e) => e.blob));
  return panelRows(next).filter((e) => !e.processed && !seen.has(e.blob)).length;
}

/** „14.11” (dzień z nagłówka/tytułu); rok tylko, gdy inny niż bieżący. */
export function formatDay(day: string | null, now = new Date()): string {
  if (!day) return "";
  const [y, m, d] = day.split("-");
  const base = `${d}.${m}`;
  return Number(y) === now.getFullYear() ? base : `${base}.${y.slice(2)}`;
}

export function formatClock(ms: number): string {
  const d = new Date(ms);
  return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
}

/** Ścieżka w apostrofach, jak przy przeciągnięciu pliku ze spacją. */
export function quotePath(p: string): string {
  return "'" + p.replace(/'/g, "'\\''") + "'";
}

/** Zbiór „otwartych” (klucz: blob) z data.json; złe wpisy odrzucone, najwyżej OPENED_MAX ostatnich. */
export const OPENED_MAX = 300;
export function normalizeOpened(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const ok = raw.filter((x): x is string => typeof x === "string" && /^[0-9a-f]{40}$/.test(x));
  return [...new Set(ok)].slice(-OPENED_MAX);
}
export function addOpened(list: string[], blob: string): string[] {
  if (list.includes(blob)) return list;
  return [...list, blob].slice(-OPENED_MAX);
}

// ── implementacje Node (Obsidian/Electron) ──────────────────────────────────

/** git z PATH, a w zapasie typowe miejsca (Obsidian z Docka ma krótki PATH). */
export function findGit(): string {
  const dirs = (process.env.PATH ?? "").split(nodePath.delimiter).filter(Boolean);
  for (const d of [...dirs, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]) {
    const p = nodePath.join(d, "git");
    try { fs.accessSync(p, fs.constants.X_OK); return p; } catch { /* dalej */ }
  }
  return "git";
}

/** git przez child_process: cwd = vault, limit czasu, bez pytań o hasło. */
export function nodeGitRunner(cwd: string, timeoutMs = DEFAULT_TIMEOUT_MS, gitPath = findGit()): GitRun {
  return (args, input) => new Promise<Buffer>((resolve, reject) => {
    const env: NodeJS.ProcessEnv = { ...process.env, GIT_TERMINAL_PROMPT: "0", GIT_OPTIONAL_LOCKS: "0" };
    if (env.GIT_ASKPASS === undefined) env.GIT_ASKPASS = "";
    let child;
    try {
      child = spawn(gitPath, args, { cwd, env, stdio: ["pipe", "pipe", "pipe"] });
    } catch (e) {
      reject(new GitError(`git ${args[0]}: ${e instanceof Error ? e.message : String(e)}`));
      return;
    }
    const out: Buffer[] = [], err: Buffer[] = [];
    let done = false;
    const finish = (fn: () => void) => { if (done) return; done = true; clearTimeout(timer); fn(); };
    const timer = setTimeout(() => finish(() => {
      try { child.kill("SIGKILL"); } catch { /* już nie żyje */ }
      reject(new GitError(`git ${args[0]}: timed out after ${Math.round(timeoutMs / 100) / 10} s`));
    }), timeoutMs);
    child.stdout.on("data", (d: Buffer) => out.push(d));
    child.stderr.on("data", (d: Buffer) => err.push(d));
    child.on("error", (e: Error) => finish(() => reject(new GitError(`git ${args[0]}: ${e.message}`))));
    child.on("close", (code: number | null) => finish(() => {
      if (code === 0) resolve(Buffer.concat(out));
      else {
        const lines = Buffer.concat(err).toString("utf8").trim().split("\n");
        reject(new GitError(`git ${args[0]}: exit ${code}: ${lines[lines.length - 1] ?? ""}`));
      }
    }));
    child.stdin.on("error", () => { /* proces skończył przed odczytem wejścia */ });
    child.stdin.end(input ?? undefined);
  });
}

export function nodeBacklogFs(root: string): BacklogFs {
  const abs = (rel: string) => (nodePath.isAbsolute(rel) ? rel : nodePath.join(root, ...rel.split("/")));
  return {
    async list(relRoot) {
      const found: LocalFile[] = [];
      const base = abs(relRoot);
      const walk = async (dir: string, prefix: string): Promise<void> => {
        let ents: fs.Dirent[];
        try { ents = await fs.promises.readdir(dir, { withFileTypes: true }); } catch { return; }
        for (const ent of ents) {
          if (ent.isSymbolicLink()) continue;
          const full = nodePath.join(dir, ent.name);
          const rel = prefix ? `${prefix}/${ent.name}` : ent.name;
          if (ent.isDirectory()) await walk(full, rel);
          else if (ent.isFile()) {
            try { const st = await fs.promises.stat(full); found.push({ rel, mtimeMs: st.mtimeMs, size: st.size }); } catch { /* znikł */ }
          }
        }
      };
      await walk(base, "");
      return found;
    },
    async read(rel) {
      try { return await fs.promises.readFile(abs(rel)); } catch { return null; }
    },
    async lexists(rel) {
      try { await fs.promises.lstat(abs(rel)); return true; } catch { return false; }
    },
    async writeExclusive(rel, data) {
      const target = abs(rel);
      await fs.promises.mkdir(nodePath.dirname(target), { recursive: true });
      try {
        await fs.promises.writeFile(target, data, { flag: "wx", mode: 0o644 });
        return true;
      } catch (e) {
        if ((e as NodeJS.ErrnoException).code === "EEXIST") return false;
        throw e;
      }
    },
    async mtime(p) {
      try { return (await fs.promises.stat(abs(p))).mtimeMs; } catch { return null; }
    },
  };
}
