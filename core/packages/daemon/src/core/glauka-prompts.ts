/** Agent Gallery 2B (projekt §6, kontrakt §3 `/api/glauka/prompts`): zbiór promptów właściciela na dysku.
 *
 *  Zgoda przed wszystkim: bez `prompts/state.json` usługa nie czyta treści sesji i nie tworzy `prompts/` (status liczy tylko
 *  rozmiary plików, liczbę linii `history.jsonl` i pole `project` historii). Po zgodzie `start` przechodzi źródła strumieniowo
 *  (kursor na plik: rozmiar, mtime, offset), odsiewa wstrzyknięcia, maskuje sekrety i dane osobowe PRZED zapisem, deduplikuje
 *  (ten sam `sid` i czas ± 5 s — wygrywa historia z zastępnikami wklejek; identyczny tekst = jeden wpis z `count`) i zapisuje
 *  pliki miesięczne `prompts-RRRR-MM.jsonl` + `index.json` (0600, katalog 0700, `.gitignore` „*”, `.metadata_never_index`).
 *  Dziennik usługi: same liczby. */
import { constants as fsConstants } from "node:fs";
import { chmod, mkdir, open, readdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { randomBytes } from "node:crypto";
import {
  claudeFiles, codexFiles, cleanPrompt, shortSid, guideDirFor, inGuideDir, looksPrivate, projectName, recognize, KIND_ORDER, streamLines, tailLines,
  type LineStats, type ParseCtx, type PromptSrc, type RawPrompt, type SourceFile,
} from "./glauka-prompts-sources";

export const DUP_MS = 5_000;
export const SEARCH_LIMIT = 100;
export const PREVIEW_N = 20;
const PREVIEW_TAIL = 4 * 1024 * 1024;

export interface PromptEntry { at: number; src: PromptSrc; project: string; agent?: string; sid: string; kind: "prompt" | "command"; text: string; chars: number; h: string; count?: number; file?: string }
export interface Job { state: "idle" | "running" | "paused" | "done" | "failed" | "cancelled"; phase?: string; done: number; total: number; callsUsed?: number; callsPlanned?: number; resumeAt?: number; error?: string }
/** `privateOff`: zgoda bez jawnej listy `excluded` — projekty, których ścieżka wygląda na prywatną (`looksPrivate`),
 *  są pominięte zawsze (także cwd z Codexa, którego nie ma w historii Claude). Szlif galerii #1. */
export interface Consent { at: number; sources: { claude: boolean; codex: boolean }; excluded: string[]; privateOff?: boolean }
interface Cursor { size: number; mtime: number; offset: number; sid?: string | null; cwd?: string | null }
interface IndexFile { v: 1; cursors: Record<string, Cursor>; counts: { prompts: number; commands: number; projects: number; from: number | null; to: number | null; masked: { secrets: number; pii: number }; bytes: number }; collectedAt: number | null }

export class PromptsError extends Error { constructor(readonly status: number, readonly code: string, readonly text?: string) { super(code); } }

export interface PromptCollectionOptions {
  autopilotDir: string; claudeDir: string; codexDir: string;
  /** Folder przewodnika; domyślnie `modularOS-guide` obok `claudeDir` (`guideDirFor`). Jego rozmowy nie są liczone
   *  ani czytane. */
  guideDir?: string;
  now?: () => number;
  log?(event: string, fields?: Record<string, string | number | boolean | null>): void;
  /** Po zgodzie / usunięciu: okno Recent (gallery.json). */
  onConsent?(on: boolean): Promise<void> | void;
  /** Przed zapisem każdego pliku zbioru roboczego pełnego odświeżania (testy: błąd albo Stop w trakcie zapisu). */
  onStageWrite?(name: string): Promise<void> | void;
}

const emptyIndex = (): IndexFile => ({ v: 1, cursors: {}, counts: { prompts: 0, commands: 0, projects: 0, from: null, to: null, masked: { secrets: 0, pii: 0 }, bytes: 0 }, collectedAt: null });
const monthOf = (at: number) => { const d = new Date(at); return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, "0")}`; };
const MONTH_RE = /^prompts-(\d{4}-\d{2})\.jsonl$/;

async function readJson<T>(path: string): Promise<T | null> {
  try {
    const fh = await open(path, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW);
    try { return JSON.parse(await fh.readFile("utf8")) as T; } finally { await fh.close(); }
  } catch { return null; }
}
async function writeAtomic(path: string, text: string): Promise<void> {
  const tmp = `${path}.${randomBytes(4).toString("hex")}.tmp`;
  await writeFile(tmp, text, { mode: 0o600 });
  await chmod(tmp, 0o600);
  await rename(tmp, path);
}

export class PromptCollection {
  readonly dir: string;
  private readonly guideDir: string;
  private job: Job = { state: "idle", done: 0, total: 0 };
  private progressStats = { found: 0, kept: 0, injected: 0, duplicates: 0, secrets: 0, pii: 0 };
  private cancelFlag = false;
  private running: Promise<void> | null = null;
  private readonly now: () => number;

  constructor(private readonly o: PromptCollectionOptions) {
    this.dir = join(o.autopilotDir, "prompts");
    this.guideDir = o.guideDir ?? guideDirFor(o.claudeDir);
    this.now = o.now ?? Date.now;
  }

  // ── zgoda i stan ──
  async consent(): Promise<Consent | null> {
    const c = await readJson<Consent>(join(this.dir, "state.json"));
    return c && typeof c.at === "number" && c.sources && Array.isArray(c.excluded) ? c : null;
  }
  private async index(): Promise<IndexFile> { return (await readJson<IndexFile>(join(this.dir, "index.json"))) ?? emptyIndex(); }
  isBusy(): boolean { return this.job.state === "running"; }

  async sourceFiles(c?: { claude: boolean; codex: boolean }): Promise<SourceFile[]> {
    const out: SourceFile[] = [];
    if (!c || c.claude) out.push(...await claudeFiles(this.o.claudeDir, this.guideDir));
    if (!c || c.codex) out.push(...await codexFiles(this.o.codexDir));
    return out;
  }

  /** `status`: przed zgodą liczby wyłącznie z rozmiarów plików, liczby linii historii i pola `project` historii.
   *  Rozmowa przewodnika nie jest liczona: bez jego zapisów sesji (`claudeFiles`), bez jego wpisów historii, a historia
   *  z samymi wpisami przewodnika nie jest plikiem do czytania. */
  async status(): Promise<Record<string, unknown>> {
    const consent = await this.consent();
    let files = await this.sourceFiles();
    const hist = files.find((f) => f.kind === "claude-history");
    const h = hist ? await this.historyProjects(hist.path) : { projects: [], lines: 0 };
    if (hist && h.lines === 0) files = files.filter((f) => f !== hist);
    const sum = (src: PromptSrc) => { const f = files.filter((x) => x.src === src); return { files: f.length, bytes: f.reduce((a, b) => a + b.size, 0) }; };
    const projects = h.projects;
    const lines = h.lines;
    const ix = consent ? await this.index() : null;
    return {
      consent,
      sources: [{ id: "claude", path: this.o.claudeDir, ...sum("claude"), lines }, { id: "codex", path: this.o.codexDir, ...sum("codex") }],
      projects,
      collection: ix && ix.collectedAt ? { prompts: ix.counts.prompts, commands: ix.counts.commands, projects: ix.counts.projects, from: ix.counts.from, to: ix.counts.to,
        masked: ix.counts.masked, dir: this.dir, bytes: ix.counts.bytes } : null,
      job: { ...this.job },
    };
  }

  /** Projekty z pola `project` historii Claude (bez tekstu promptów) i liczba linii historii bez wpisów przewodnika. */
  private async historyProjects(path: string): Promise<{ projects: { project: string; path: string; count: number; privateHint: boolean }[]; lines: number }> {
    const counts = new Map<string, number>();
    const mark = Buffer.from('"project"');
    const st: LineStats = { lines: 0, oversize: 0, bytes: 0 };
    let guide = 0;
    try {
      await streamLines(path, 0, (line) => {
        if (!line.includes(mark)) return;
        try {
          const r = JSON.parse(line.toString("utf8"));
          if (typeof r?.project !== "string") return;
          if (inGuideDir(r.project, this.guideDir)) { guide++; return; }
          counts.set(r.project, (counts.get(r.project) ?? 0) + 1);
        } catch { /* zła linia */ }
      }, st);
    } catch { return { projects: [], lines: 0 }; }
    return { lines: Math.max(0, st.lines - guide), projects: [...counts].sort((a, b) => b[1] - a[1]).slice(0, 200).map(([p, count]) => ({ project: projectName(p), path: p, count, privateHint: looksPrivate(p) })) };
  }

  /** Wyłączone projekty; folder przewodnika zawsze (także bez zgody na liście i we wpisach historii). */
  private excludedFn(excluded: string[], privateOff = false): (cwd: string | null) => boolean {
    const set = new Set(excluded);
    return (cwd) => !!cwd && (inGuideDir(cwd, this.guideDir) || (privateOff && looksPrivate(cwd)) || set.has(cwd)
      || [...set].some((e) => e.startsWith("/") && (cwd === e || cwd.startsWith(e + "/"))));
  }

  /** Bez `excluded` w żądaniu: domyślnie wyłączone wszystkie projekty z `privateHint` (ostrożniej). */
  private async defaultExcluded(raw: Record<string, unknown>): Promise<{ excluded: string[]; privateOff: boolean }> {
    if (raw.excluded !== undefined) return { excluded: parseExcluded(raw.excluded), privateOff: false };
    const st = await this.status() as { projects?: { path: string; privateHint: boolean }[] };
    return { excluded: (st.projects ?? []).filter((p) => p.privateHint).map((p) => p.path), privateOff: true };
  }

  /** `preview`: 20 najnowszych promptów po maskowaniu, z ogonów; nic nie zapisuje. */
  async preview(raw: Record<string, unknown>): Promise<PromptEntry[]> {
    const sources = parseSources(raw.sources);
    const { excluded, privateOff } = await this.defaultExcluded(raw);
    const isEx = this.excludedFn(excluded, privateOff);
    const files = (await this.sourceFiles(sources)).sort((a, b) => b.mtime - a.mtime).slice(0, 40);
    const got: RawPrompt[] = [];
    for (const f of files) {
      const ctx: ParseCtx = { file: f, sid: null, cwd: null };
      if (f.kind === "codex-rollout") { const head = await firstLine(f.path); if (head) recognize(head, ctx); }
      for (const line of await tailLines(f.path, PREVIEW_TAIL)) { const r = recognize(line, ctx); if (r && "prompt" in r && !isEx(r.prompt.cwd)) got.push(r.prompt); }
    }
    return dedupe(got.sort((a, b) => b.at - a.at)).slice(0, PREVIEW_N).map((r) => toEntry(r).entry);
  }

  async setConsent(raw: Record<string, unknown>): Promise<Consent> {
    const ex = await this.defaultExcluded(raw);
    const c: Consent = { at: this.now(), sources: parseSources(raw.sources), excluded: ex.excluded, ...(ex.privateOff ? { privateOff: true } : {}) };
    await this.ensureDir();
    await writeAtomic(join(this.dir, "state.json"), JSON.stringify(c, null, 2));
    this.o.log?.("glauka.prompts consent", { claude: c.sources.claude, codex: c.sources.codex, excluded: c.excluded.length });
    await this.o.onConsent?.(true);
    return c;
  }

  private async ensureDir(): Promise<void> {
    await mkdir(this.dir, { recursive: true, mode: 0o700 });
    await chmod(this.dir, 0o700);
    await writeFile(join(this.dir, ".gitignore"), "*\n", { mode: 0o600 });
    await writeFile(join(this.dir, ".metadata_never_index"), "", { mode: 0o600 });
  }

  // ── zbieranie ──
  async start(raw: Record<string, unknown>): Promise<Job> {
    const consent = await this.consent();
    if (!consent) throw new PromptsError(403, "no-consent", "Allow collecting first.");
    if (this.isBusy()) throw new PromptsError(409, "busy");
    const mode = raw.mode === "all" ? "all" : "new";
    this.cancelFlag = false;
    this.job = { state: "running", phase: "listing", done: 0, total: 0 };
    this.progressStats = { found: 0, kept: 0, injected: 0, duplicates: 0, secrets: 0, pii: 0 };
    this.running = this.collect(consent, mode).catch((e) => { this.job = { ...this.job, state: "failed", error: e instanceof PromptsError ? e.code : "read-failed" }; })
      .finally(() => { this.running = null; });
    return { ...this.job };
  }
  /** Testy i scenariusz: czeka na koniec bieżącego zbierania. */
  async wait(): Promise<void> { await this.running; }
  cancel(): Job { if (this.isBusy()) this.cancelFlag = true; return { ...this.job }; }
  progress(): Record<string, unknown> {
    const p = this.progressStats;
    return { job: { ...this.job }, found: p.found, kept: p.kept, dropped: { injected: p.injected, duplicates: p.duplicates }, masked: { secrets: p.secrets, pii: p.pii } };
  }

  private async collect(consent: Consent, mode: "new" | "all"): Promise<void> {
    const started = this.now();
    this.o.log?.("glauka.prompts start", { mode });
    const ix = mode === "all" ? emptyIndex() : await this.index();
    const isEx = this.excludedFn(consent.excluded, consent.privateOff === true);
    const files = await this.sourceFiles(consent.sources);
    // Historia najpierw: przy duplikacie (sid, ±5 s) wygrywa wpis z zastępnikiem wklejki.
    files.sort((a, b) => KIND_ORDER[a.kind] - KIND_ORDER[b.kind]);
    this.job = { state: "running", phase: "reading", done: 0, total: files.length };
    const fresh: RawPrompt[] = [];
    const stats: LineStats = { lines: 0, oversize: 0, bytes: 0 };
    for (const f of files) {
      if (this.cancelFlag) break;
      const prev = ix.cursors[f.path];
      const resume = prev && f.size >= prev.offset && mode === "new";
      const startAt = resume ? prev!.offset : 0;
      const ctx: ParseCtx = { file: f, sid: resume ? prev!.sid ?? null : null, cwd: resume ? prev!.cwd ?? null : null };
      if (f.kind === "codex-rollout" && startAt > 0 && !ctx.sid) { const head = await firstLine(f.path); if (head) recognize(head, ctx); }
      if (!(resume && f.size === prev!.offset)) {
        try {
          const end = await streamLines(f.path, startAt, (line) => {
            const r = recognize(line, ctx);
            if (!r) return;
            if ("injected" in r) { this.progressStats.injected++; return; }
            if (isEx(r.prompt.cwd)) return;
            this.progressStats.found++;
            fresh.push(r.prompt);
          }, stats, () => this.cancelFlag);
          ix.cursors[f.path] = { size: f.size, mtime: f.mtime, offset: end, sid: ctx.sid, cwd: ctx.cwd };
        } catch { /* plik zniknął albo dowiązanie: pomijany */ }
      }
      this.job.done++;
    }
    // Pełne odświeżanie przerwane przez Stop: poprzedni zbiór i index.json zostają bez zmian.
    if (mode === "all" && this.cancelFlag) {
      this.job = { state: "cancelled", phase: "done", done: this.job.done, total: files.length };
      this.o.log?.("glauka.prompts cancelled", { mode });
      return;
    }
    this.job.phase = "writing";
    const existing = mode === "all" ? [] : await this.readAll();
    const merged = mergeCollection(existing, fresh, this.progressStats);
    await this.ensureDir();
    const months = new Map<string, PromptEntry[]>();
    for (const e of merged.entries) { const m = monthOf(e.at); if (!months.has(m)) months.set(m, []); months.get(m)!.push(e); }
    const texts = new Map<string, string>();
    let bytes = 0;
    for (const [m, list] of months) {
      const text = list.sort((a, b) => a.at - b.at).map((e) => JSON.stringify(stripFile(e))).join("\n") + "\n";
      bytes += Buffer.byteLength(text);
      texts.set(`prompts-${m}.jsonl`, text);
    }
    const all = merged.entries;
    ix.counts = { prompts: all.filter((e) => e.kind === "prompt").length, commands: all.filter((e) => e.kind === "command").length,
      projects: new Set(all.map((e) => e.project)).size, from: all.length ? Math.min(...all.map((e) => e.at)) : null,
      to: all.length ? Math.max(...all.map((e) => e.at)) : null,
      masked: { secrets: (mode === "all" ? 0 : ix.counts.masked.secrets) + this.progressStats.secrets, pii: (mode === "all" ? 0 : ix.counts.masked.pii) + this.progressStats.pii }, bytes };
    ix.collectedAt = this.now();
    if (mode === "all") {
      // Stop przed podmianą: poprzedni zbiór zostaje; po podmianie zbiór jest nowy, więc zadanie jest skończone.
      if (!(await this.replaceAll(texts, JSON.stringify(ix)))) {
        this.job = { state: "cancelled", phase: "done", done: this.job.done, total: files.length };
        this.o.log?.("glauka.prompts cancelled", { mode });
        return;
      }
      this.job = { state: "done", phase: "done", done: files.length, total: files.length };
    } else {
      for (const [name, text] of texts) await writeAtomic(join(this.dir, name), text);
      await writeAtomic(join(this.dir, "index.json"), JSON.stringify(ix));
      this.job = { state: this.cancelFlag ? "cancelled" : "done", phase: "done", done: files.length, total: files.length };
    }
    this.o.log?.("glauka.prompts done", { found: this.progressStats.found, kept: this.progressStats.kept, masked: this.progressStats.secrets + this.progressStats.pii,
      injected: this.progressStats.injected, duplicates: this.progressStats.duplicates, oversize: stats.oversize, mb: Math.round(stats.bytes / 1048576), ms: this.now() - started });
  }

  private async months(): Promise<string[]> {
    try { return (await readdir(this.dir)).filter((f) => MONTH_RE.test(f)).sort().reverse(); } catch { return []; }
  }
  /** Pełny zbiór: najpierw cały obok (`.next-*`), potem podmiana plików miesięcy, usunięcie miesięcy spoza nowego zbioru
   *  i na końcu index.json. Błąd albo Stop przed podmianą zostawia poprzedni zbiór nietknięty (Stop = `false`);
   *  zbiór roboczy zawsze znika. */
  private async replaceAll(texts: Map<string, string>, index: string): Promise<boolean> {
    for (const n of await this.stagingDirs()) await rm(join(this.dir, n), { recursive: true, force: true });
    const stage = join(this.dir, `.next-${randomBytes(4).toString("hex")}`);
    try {
      await mkdir(stage, { mode: 0o700 });
      for (const [name, text] of texts) { await this.o.onStageWrite?.(name); await writeAtomic(join(stage, name), text); }
      await this.o.onStageWrite?.("index.json");
      await writeAtomic(join(stage, "index.json"), index);
      if (this.cancelFlag) return false;
      const old = await this.months();
      for (const name of texts.keys()) await rename(join(stage, name), join(this.dir, name));
      for (const m of old) if (!texts.has(m)) await rm(join(this.dir, m), { force: true });
      await rename(join(stage, "index.json"), join(this.dir, "index.json"));
      return true;
    } finally {
      await rm(stage, { recursive: true, force: true }).catch(() => undefined);
    }
  }
  private async stagingDirs(): Promise<string[]> {
    try { return (await readdir(this.dir)).filter((f) => /^\.next-[0-9a-f]{8}$/.test(f)); } catch { return []; }
  }

  /** Wszystkie wpisy zbioru (najstarsze pierwsze), z polem `file`. */
  async readAll(): Promise<PromptEntry[]> {
    const out: PromptEntry[] = [];
    for (const m of (await this.months()).reverse()) {
      const path = join(this.dir, m);
      try {
        await streamLines(path, 0, (line) => { try { const e = JSON.parse(line.toString("utf8")) as PromptEntry; if (typeof e.at === "number" && typeof e.text === "string") out.push({ ...e, file: path }); } catch { /* zła linia */ } });
      } catch { /* brak */ }
    }
    return out;
  }

  /** `search`: po tekście zamaskowanym, od najnowszych; kursor = liczba pominiętych trafień. */
  async search(raw: Record<string, unknown>): Promise<{ entries: PromptEntry[]; next?: string; total: number }> {
    if (!(await this.consent())) throw new PromptsError(403, "no-consent");
    const q = typeof raw.q === "string" ? raw.q.trim().toLowerCase() : "";
    if (q.length > 200) throw new PromptsError(400, "bad-request");
    const limit = typeof raw.limit === "number" && raw.limit > 0 ? Math.min(SEARCH_LIMIT, Math.floor(raw.limit)) : 50;
    const skip = typeof raw.cursor === "string" && /^\d{1,7}$/.test(raw.cursor) ? Number(raw.cursor) : 0;
    const kind = raw.kind === "command" || raw.kind === "all" ? raw.kind : "prompt";
    const words = q.split(/\s+/).filter(Boolean);
    const hits = (await this.readAll()).reverse().filter((e) =>
      (kind === "all" || e.kind === kind) && (raw.src === undefined || e.src === raw.src) && (raw.project === undefined || e.project === raw.project)
      && (typeof raw.from !== "number" || e.at >= raw.from) && (typeof raw.to !== "number" || e.at <= raw.to)
      && words.every((w) => e.text.toLowerCase().includes(w) || e.project.toLowerCase().includes(w)));
    const page = hits.slice(skip, skip + limit);
    return { entries: page, total: hits.length, ...(skip + limit < hits.length ? { next: String(skip + limit) } : {}) };
  }

  async remove(raw: Record<string, unknown>): Promise<void> {
    if (raw.confirm !== true) throw new PromptsError(400, "bad-request");
    if (this.isBusy()) throw new PromptsError(409, "busy");
    await rm(this.dir, { recursive: true, force: true });
    await this.o.onConsent?.(false);
    this.job = { state: "idle", done: 0, total: 0 };
    this.o.log?.("glauka.prompts delete");
  }
}

// ── pomocnicze (eksport do testów i Recent) ──────────────────────────────────────────────────────

export function parseSources(v: unknown): { claude: boolean; codex: boolean } {
  const o = v && typeof v === "object" ? v as Record<string, unknown> : {};
  return { claude: o.claude !== false, codex: o.codex !== false };
}
export function parseExcluded(v: unknown): string[] {
  if (v === undefined) return [];
  if (!Array.isArray(v) || v.length > 200 || v.some((x) => typeof x !== "string" || !x || x.length > 1024)) throw new PromptsError(400, "bad-request");
  return [...new Set(v as string[])];
}

async function firstLine(path: string): Promise<Buffer | null> {
  let first: Buffer | null = null;
  try { await streamLines(path, 0, (l) => { first = l; return false; }); } catch { return null; }
  return first;
}

const stripFile = (e: PromptEntry): PromptEntry => { const { file: _f, ...rest } = e; void _f; return rest; };

/** Czyste wpisy z surowych (maskowanie przed czymkolwiek dalej). */
export function toEntry(r: RawPrompt): { entry: PromptEntry; masked: { secrets: number; pii: number } } {
  const c = cleanPrompt(r.text);
  return { entry: { at: Math.round(r.at), src: r.src, project: projectName(r.cwd), sid: shortSid(r.sid || ""), kind: c.kind, text: c.text, chars: c.chars, h: c.h }, masked: c.masked };
}

/** Deduplikacja surowych (podgląd): ten sam sid i czas ± 5 s. */
function dedupe(list: RawPrompt[]): RawPrompt[] {
  const out: RawPrompt[] = [];
  for (const r of list) if (!out.some((x) => x.sid === r.sid && Math.abs(x.at - r.at) <= DUP_MS)) out.push(r);
  return out;
}

/** Scalanie zbioru: (1) ten sam sid i |Δt| ≤ 5 s = jeden (pierwszy wygrywa: historia przed zapisem sesji, istniejący przed nowym);
 *  (2) ten sam skrót tekstu = jeden wpis z `count` (najstarszy czas). */
export function mergeCollection(existing: PromptEntry[], fresh: RawPrompt[], st: { kept: number; duplicates: number; secrets: number; pii: number }): { entries: PromptEntry[] } {
  const bySid = new Map<string, number[]>();
  const byHash = new Map<string, PromptEntry>();
  const out: PromptEntry[] = [];
  const add = (e: PromptEntry, isNew: boolean) => {
    const times = bySid.get(e.sid) ?? [];
    if (e.sid && times.some((t) => Math.abs(t - e.at) <= DUP_MS)) { if (isNew) st.duplicates++; return; }
    times.push(e.at); bySid.set(e.sid, times);
    const same = byHash.get(e.h);
    if (same) { same.count = (same.count ?? 1) + (e.count ?? 1); if (e.at < same.at) same.at = e.at; if (isNew) st.duplicates++; return; }
    const copy = stripFile(e);
    byHash.set(e.h, copy); out.push(copy);
    if (isNew) st.kept++;
  };
  for (const e of existing) add(e, false);
  for (const r of fresh) {
    const { entry, masked } = toEntry(r);
    const before = st.kept;
    add(entry, true);
    if (st.kept > before) { st.secrets += masked.secrets; st.pii += masked.pii; }
  }
  return { entries: out };
}
