/** Agent Gallery 2B (projekt §8, kontrakt §4 `/api/glauka/vault`): prosty vault właściciela według modular context.
 *
 *  Trzy typy: `topic` (`topics/<slug>.md`, `## State` + `## Log`), `preference` (`preferences/<slug>.md`, `confidence`),
 *  `decision` (`decisions/RRRR/RRRR-MM-DD-slug.md`, zapis raz, `about: [[topics/slug]]`); indeks `START.md` (≤ 8 KB) i kontrakt
 *  `_schema.md`. Zwykły Markdown — katalog otwiera się jako vault w Obsidianie.
 *
 *  Kod: partie (≤ 120 promptów / 24 000 znaków, bez komend), scalanie kandydatów po slugu, pewność z liczby niezależnych sesji
 *  (≥ 3 high, 2 medium, 1 low), tematy projektów i statystyki z liczenia, `START.md`, lint, `apply` z zachowaniem edycji.
 *  Model: 1 wywołanie na partię (`extract`) i 1 na ≤ 8 tematów (`## State`). Własny sufit budowy 30 / h i 200 / dobę (pauza
 *  i samo wznowienie); 429 wspólnego licznika = pauza. Stan w `.build/state.json`, każda partia w `.build/batch-NNN.json` —
 *  przerwana budowa rusza od następnej partii. Wynik zawsze do `.build/next/`; do vaultu pisze dopiero `apply`.
 *  Odnośniki do źródeł to identyfikatory promptów (`h`), nigdy ich treść. Dziennik usługi: same liczby.
 *
 *  Archiwum pracy (`work/`, `work-archive.ts`) leży w tym samym katalogu, ale nie jest notatką: przegląd notatek (`walk`,
 *  `list`, `read`, `pick`) je pomija, a „Delete vault” pyta o nie osobno (`notes`, `work`). */
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, readdir, rename, rm, rmdir, stat, unlink, writeFile } from "node:fs/promises";
import { dirname, join, relative, sep } from "node:path";
import { createHash, randomBytes } from "node:crypto";
import { maskAll } from "./pii-mask";
import { clip } from "./journal";
import { lintAll, frontmatter, expectedType, type VaultType } from "./glauka-vault-lint";
import { EXTRACT_SCHEMA, EXTRACT_SYSTEM, TOPICS_SCHEMA, TOPICS_SYSTEM, parseExtract, parseTopics, slugify, type Candidate, type VaultModel } from "./glauka-vault-model";
import type { Job, PromptCollection, PromptEntry } from "./glauka-prompts";
import { words } from "./glauka-recent";
import { workArchiveFor, type WorkArchive } from "./work-archive";

export const BATCH_PROMPTS = 120;
export const BATCH_CHARS = 24_000;
export const TOPICS_PER_CALL = 8;
export const BUILD_HOUR_CAP = 30;
export const BUILD_DAY_CAP = 200;
export const DAY_MS = 24 * 3600_000;
const PAUSE_ON_LIMIT_MS = 10 * 60_000;

export interface VaultFile { path: string; rel: string; type: VaultType; title: string; bytes: number; confidence?: "high" | "medium" | "low"; about?: string; edited: boolean; mtime: number }
export class VaultError extends Error { constructor(readonly status: number, readonly code: string, readonly text?: string) { super(code); } }

interface Merged extends Candidate { sessions: string[]; at: number; state?: string }
interface BuildState {
  v: 1; id: string; mode: "build" | "refresh"; scope: "30d" | "all"; startedAt: number;
  batches: string[][]; done: number[]; topicsDone: boolean; finished: boolean;
  from: number | null; to: number | null; prompts: number;
}
interface BuildMeta { builtAt: number; builtFrom: { prompts: number; from: number | null; to: number | null } }

export interface VaultOptions {
  autopilotDir: string; collection: PromptCollection; model: VaultModel;
  now?: () => number;
  log?(event: string, fields?: Record<string, string | number | boolean | null>): void;
  /** Testy: `setTimeout` do samowznowienia (brak = prawdziwy, `unref`). */
  schedule?(fn: () => void, ms: number): void;
}

/** Notatka i pliki budowy są małe; większy plik nie jest czytany w całości do pamięci. */
export const NOTE_MAX_BYTES = 4 * 1024 * 1024;

/** Odczyt pliku bez podążania za dowiązaniem i bez czekania na potok: `missing` tylko przy braku pliku; dowiązanie,
 *  potok, katalog, plik ponad limit i błąd odczytu to `error` (plik jest, ale nie da się go przeczytać). */
async function readFileState(path: string): Promise<{ text: string } | { missing: true } | { error: string }> {
  let fh;
  try { fh = await open(path, fsConstants.O_RDONLY | fsConstants.O_NOFOLLOW | fsConstants.O_NONBLOCK); }
  catch (e) { const code = errCode(e); return code === "ENOENT" ? { missing: true } : { error: code }; }
  try {
    const st = await fh.stat();
    if (!st.isFile()) return { error: "not-file" };
    if (st.size > NOTE_MAX_BYTES) return { error: "too-large" };
    return { text: await fh.readFile("utf8") };
  } catch (e) { return { error: errCode(e) }; }
  finally { await fh.close().catch(() => undefined); }
}
function errCode(e: unknown): string {
  const c = (e as { code?: unknown } | null)?.code;
  return typeof c === "string" && /^[A-Z0-9_]{1,32}$/.test(c) ? c : "unknown";
}
async function readText(path: string): Promise<string | null> {
  const r = await readFileState(path);
  return "text" in r ? r.text : null;
}
async function readJson<T>(path: string): Promise<T | null> { const t = await readText(path); if (t === null) return null; try { return JSON.parse(t) as T; } catch { return null; } }
async function writeAtomic(path: string, text: string): Promise<void> {
  await mkdir(dirname(path), { recursive: true, mode: 0o700 });
  const tmp = `${path}.${randomBytes(4).toString("hex")}.tmp`;
  await writeFile(tmp, text, { mode: 0o600 });
  await rename(tmp, path);
}
const sha = (t: string) => createHash("sha256").update(t, "utf8").digest("hex");
const ymd = (at: number) => new Date(at).toISOString().slice(0, 10);

export function batchesOf(entries: PromptEntry[]): PromptEntry[][] {
  const out: PromptEntry[][] = [];
  let cur: PromptEntry[] = [], chars = 0;
  for (const e of entries) {
    if (cur.length && (cur.length >= BATCH_PROMPTS || chars + e.chars > BATCH_CHARS)) { out.push(cur); cur = []; chars = 0; }
    cur.push(e); chars += e.chars;
  }
  if (cur.length) out.push(cur);
  return out;
}

export class Vault {
  readonly dir: string;
  /** Archiwum pracy w `work/` (ta sama instancja co w usłudze, która pisze wpisy przy końcu sesji). */
  readonly work: WorkArchive;
  private readonly build: string;
  private job: Job = { state: "idle", done: 0, total: 0 };
  private running: Promise<void> | null = null;
  private cancelFlag = false;
  private readonly now: () => number;

  constructor(private readonly o: VaultOptions) {
    this.dir = join(o.autopilotDir, "vault");
    this.build = join(this.dir, ".build");
    this.now = o.now ?? Date.now;
    this.work = workArchiveFor(this.dir, { now: this.now, ...(o.log ? { log: o.log } : {}) });
  }

  private async scoped(scope: "30d" | "all", since?: number | null): Promise<PromptEntry[]> {
    const all = (await this.o.collection.readAll()).filter((e) => e.kind === "prompt");
    const from = scope === "30d" ? this.now() - 30 * DAY_MS : -Infinity;
    return all.filter((e) => e.at >= from && (since == null || e.at > since)).sort((a, b) => a.at - b.at);
  }

  async plan(raw: Record<string, unknown>): Promise<Record<string, unknown>> {
    if (!(await this.o.collection.consent())) throw new VaultError(403, "no-collection");
    const scope = raw.scope === "all" ? "all" : "30d";
    const list = await this.scoped(scope);
    const batches = batchesOf(list).length;
    const projects = new Set(list.map((e) => e.project)).size;
    const topicCalls = batches ? Math.ceil(Math.min(projects + batches * 2, 60) / TOPICS_PER_CALL) : 0;
    const calls = batches + topicCalls;
    const minutes = calls <= BUILD_HOUR_CAP ? Math.max(calls ? 1 : 0, Math.round(calls * 0.5)) : Math.round((Math.ceil(calls / BUILD_HOUR_CAP) - 1) * 60 + ((calls % BUILD_HOUR_CAP) || BUILD_HOUR_CAP) * 0.5);
    return { prompts: list.length, batches, calls, minutes, hourCap: BUILD_HOUR_CAP, dayCap: BUILD_DAY_CAP };
  }

  isBusy(): boolean { return this.job.state === "running"; }
  progress(): Job { return { ...this.job }; }
  async wait(): Promise<void> { while (this.running) await this.running; }

  async start(raw: Record<string, unknown>, mode: "build" | "refresh"): Promise<Job> {
    if (!(await this.o.collection.consent()) || !(await this.o.collection.readAll()).length) throw new VaultError(403, "no-collection");
    if (this.isBusy()) throw new VaultError(409, "busy");
    const scope = raw.scope === "all" ? "all" : "30d";
    let st = await readJson<BuildState>(join(this.build, "state.json"));
    // Wznowienie: ta sama budowa niedokończona (ten sam tryb i zakres) rusza od następnej partii.
    if (!st || st.finished || st.mode !== mode || (mode === "build" && st.scope !== scope)) {
      const meta = await readJson<BuildMeta>(join(this.build, "meta.json"));
      if (mode === "refresh" && !meta) throw new VaultError(409, "nothing-pending", "Build the vault first.");
      const list = await this.scoped(mode === "refresh" ? "all" : scope, mode === "refresh" ? meta!.builtFrom.to : null);
      if (!list.length) throw new VaultError(409, "nothing-pending", "No new prompts since the last build.");
      await rm(this.build + "/next", { recursive: true, force: true });
      for (const f of await this.batchFiles()) await rm(join(this.build, f), { force: true });
      st = { v: 1, id: randomBytes(4).toString("hex"), mode, scope: mode === "refresh" ? "all" : scope, startedAt: this.now(), batches: batchesOf(list).map((b) => b.map((e) => e.h)),
        done: [], topicsDone: false, finished: false, from: list[0]!.at, to: list[list.length - 1]!.at, prompts: list.length };
      await this.ensureDir();
      await writeAtomic(join(this.build, "state.json"), JSON.stringify(st));
    }
    this.run(st);
    return { ...this.job };
  }

  private run(st: BuildState): void {
    this.cancelFlag = false;
    this.job = { state: "running", phase: "extract", done: st.done.length, total: st.batches.length, callsUsed: 0, callsPlanned: st.batches.length + 1 };
    this.running = this.steps(st).catch((e) => {
      if (e instanceof VaultError && e.code === "paused") return;
      this.job = { ...this.job, state: "failed", error: e instanceof VaultError ? e.code : "model-failed" };
      this.o.log?.("glauka.vault failed", { code: this.job.error ?? "x" });
    }).finally(() => { this.running = null; });
  }

  cancel(): Job { if (this.isBusy()) this.cancelFlag = true; return { ...this.job }; }

  private async ensureDir(): Promise<void> {
    await mkdir(this.build, { recursive: true, mode: 0o700 });
    await chmod(this.dir, 0o700);
    await writeFile(join(this.dir, ".gitignore"), "*\n", { mode: 0o600 });
  }
  private async batchFiles(): Promise<string[]> { try { return (await readdir(this.build)).filter((f) => /^(batch|topics)-\d{3}\.json$/.test(f)); } catch { return []; } }

  /** Własny sufit budowy (30 / h, 200 / dobę). Przekroczenie = pauza do chwili, gdy zwolni się miejsce. */
  private async reserve(): Promise<void> {
    const path = join(this.build, "calls.json");
    const now = this.now();
    const calls = ((await readJson<number[]>(path)) ?? []).filter((t) => now - t < DAY_MS);
    const hour = calls.filter((t) => now - t < 3600_000);
    if (hour.length >= BUILD_HOUR_CAP || calls.length >= BUILD_DAY_CAP) {
      const until = hour.length >= BUILD_HOUR_CAP ? Math.min(...hour) + 3600_000 : Math.min(...calls) + DAY_MS;
      throw this.pause(until);
    }
    calls.push(now);
    await writeAtomic(path, JSON.stringify(calls));
  }
  private pause(until: number): VaultError {
    this.job = { ...this.job, state: "paused", resumeAt: until };
    this.o.log?.("glauka.vault paused", { inMin: Math.round((until - this.now()) / 60_000) });
    const resume = () => { if (this.job.state === "paused") void this.resume(); };
    if (this.o.schedule) this.o.schedule(resume, Math.max(0, until - this.now()));
    else { const t = setTimeout(resume, Math.max(1000, until - this.now())); t.unref?.(); }
    return new VaultError(503, "paused");
  }
  /** Wznowienie po pauzie (samo albo z testu). */
  async resume(): Promise<void> {
    const st = await readJson<BuildState>(join(this.build, "state.json"));
    if (!st || st.finished || this.isBusy()) return;
    this.run(st);
    await this.wait();
  }

  private async callModel(system: string, schema: object, input: unknown): Promise<unknown> {
    await this.reserve();
    try {
      const out = await this.o.model({ system, schema, input });
      this.job.callsUsed = (this.job.callsUsed ?? 0) + 1;
      return out;
    } catch (e) {
      if (e && typeof e === "object" && (e as { status?: number }).status === 429) throw this.pause(this.now() + PAUSE_ON_LIMIT_MS);
      throw new VaultError(503, "model-failed");
    }
  }

  private async steps(st: BuildState): Promise<void> {
    const started = this.now();
    const byH = new Map((await this.o.collection.readAll()).map((e) => [e.h, e] as const));
    for (let i = 0; i < st.batches.length; i++) {
      if (st.done.includes(i)) continue;
      if (this.cancelFlag) { this.job = { ...this.job, state: "cancelled" }; return; }
      const batch = st.batches[i]!.map((h) => byH.get(h)).filter((e): e is PromptEntry => !!e);
      const t0 = this.now();
      const input = { task: "extract", prompts: batch.map((e) => ({ id: e.h, at: new Date(e.at).toISOString(), project: e.project, src: e.src, text: maskAll(e.text) })) };
      const out = await this.callModel(EXTRACT_SYSTEM, EXTRACT_SCHEMA, input);
      const cands = parseExtract(out, new Set(batch.map((e) => e.h)));
      await writeAtomic(join(this.build, `batch-${String(i).padStart(3, "0")}.json`), JSON.stringify(cands));
      st.done.push(i);
      await writeAtomic(join(this.build, "state.json"), JSON.stringify(st));
      this.job.done = st.done.length;
      this.o.log?.("glauka.vault batch", { n: i + 1, of: st.batches.length, found: cands.length, ms: this.now() - t0 });
    }
    // Scalanie (kod) + tematy projektów policzone kodem.
    this.job.phase = "merge";
    const base = st.mode === "refresh" ? ((await readJson<Merged[]>(join(this.build, "base.json"))) ?? []) : [];
    const merged = mergeCandidates(base, await this.loadBatches(st.batches.length), byH);
    addProjectTopics(merged, st.batches.flat().map((h) => byH.get(h)).filter((e): e is PromptEntry => !!e));
    // Stan tematów: model, partiami po 8; tylko tematy dotknięte tą budową.
    this.job.phase = "topics";
    const touched = merged.filter((m) => m.type === "topic" && (st.mode === "build" || !m.state || m.evidence.some((h) => st.batches.some((b) => b.includes(h)))));
    for (let k = 0; k < touched.length; k += TOPICS_PER_CALL) {
      if (this.cancelFlag) { this.job = { ...this.job, state: "cancelled" }; return; }
      const file = join(this.build, `topics-${String(k / TOPICS_PER_CALL).padStart(3, "0")}.json`);
      let states = await readJson<Record<string, string>>(file);
      const chunk = touched.slice(k, k + TOPICS_PER_CALL);
      if (!states) {
        const input = { task: "topics", topics: chunk.map((t) => ({ slug: t.slug, title: t.title, project: t.project ?? "", notes: notesFor(t, merged),
          prompts: t.evidence.slice(-6).map((h) => clip(maskAll(byH.get(h)?.text ?? ""), 300)).filter(Boolean) })) };
        const out = await this.callModel(TOPICS_SYSTEM, TOPICS_SCHEMA, input);
        states = Object.fromEntries(parseTopics(out, new Set(chunk.map((t) => t.slug))));
        await writeAtomic(file, JSON.stringify(states));
      }
      for (const t of chunk) if (states[t.slug]) t.state = maskAll(states[t.slug]!);
    }
    // Pisanie do next/ + lint.
    this.job.phase = "write";
    const files = renderVault(merged, { prompts: st.prompts, from: st.from, to: st.to, builtAt: this.now() });
    const issues = lintAll(files);
    if (issues.length) { this.o.log?.("glauka.vault lint", { issues: issues.length }); throw new VaultError(500, "lint-failed"); }
    const next = join(this.build, "next");
    await rm(next, { recursive: true, force: true });
    for (const f of files) await writeAtomic(join(next, f.rel), f.text);
    await writeAtomic(join(this.build, "base.json"), JSON.stringify(merged));
    const prevMeta = await readJson<BuildMeta>(join(this.build, "meta.json"));
    const meta: BuildMeta = { builtAt: this.now(), builtFrom: { prompts: st.prompts + (st.mode === "refresh" ? prevMeta?.builtFrom.prompts ?? 0 : 0),
      from: st.mode === "refresh" ? prevMeta?.builtFrom.from ?? st.from : st.from, to: st.to } };
    await writeAtomic(join(this.build, "meta.json"), JSON.stringify(meta));
    st.finished = true;
    await writeAtomic(join(this.build, "state.json"), JSON.stringify(st));
    for (const f of await this.batchFiles()) await rm(join(this.build, f), { force: true });
    this.job = { ...this.job, state: "done", phase: "pending", done: st.batches.length };
    this.o.log?.("glauka.vault built", { files: files.length, calls: this.job.callsUsed ?? 0, ms: this.now() - started });
  }

  private async loadBatches(n: number): Promise<Candidate[]> {
    const out: Candidate[] = [];
    for (let i = 0; i < n; i++) out.push(...((await readJson<Candidate[]>(join(this.build, `batch-${String(i).padStart(3, "0")}.json`))) ?? []));
    return out;
  }

  // ── apply, status, list, read, delete ──
  private async manifest(): Promise<Record<string, string>> { return (await readJson<Record<string, string>>(join(this.build, "applied.json"))) ?? {}; }

  private async walk(root: string): Promise<string[]> {
    const out: string[] = [];
    const go = async (d: string, depth: number) => {
      let list; try { list = await readdir(d, { withFileTypes: true }); } catch { return; }
      for (const e of list) {
        if (e.name.startsWith(".")) continue;
        // Archiwum pracy nie jest notatką: przegląd notatek go nie widzi.
        if (depth === 0 && e.name === "work") continue;
        const p = join(d, e.name);
        if (e.isDirectory() && depth < 3) await go(p, depth + 1);
        else if (e.isFile() && e.name.endsWith(".md")) out.push(relative(root, p).split(sep).join("/"));
      }
    };
    await go(root, 0);
    return out.sort();
  }

  private async pending(): Promise<{ added: number; changed: number; kept: number } | null> {
    const next = join(this.build, "next");
    const rels = await this.walk(next);
    if (!rels.length) return null;
    const man = await this.manifest();
    let added = 0, changed = 0, kept = 0;
    for (const rel of rels) {
      const r = await readFileState(join(this.dir, rel));
      if ("missing" in r) { added++; continue; }
      // Plik, którego nie da się przeczytać, nie zostanie nadpisany: liczy się jak zachowany.
      if ("error" in r) { kept++; continue; }
      const cur = r.text;
      if (!man[rel] || sha(cur) !== man[rel]) { kept++; continue; }
      if (sha(cur) !== sha((await readText(join(next, rel))) ?? "")) changed++;
    }
    return { added, changed, kept };
  }

  /** `unreadable` (tylko gdy niepuste): istniejące pliki, których nie dało się przeczytać — zostają nietknięte, a zbudowane
   *  notatki czekają w `.build/next/` na następne zastosowanie. */
  async apply(): Promise<{ applied: number; kept: string[]; unreadable?: string[] }> {
    if (this.isBusy()) throw new VaultError(409, "busy");
    const next = join(this.build, "next");
    const rels = await this.walk(next);
    if (!rels.length) throw new VaultError(409, "nothing-pending");
    const man = await this.manifest();
    const kept: string[] = [];
    const unreadable: string[] = [];
    let applied = 0;
    for (const rel of rels) {
      const dest = join(this.dir, rel);
      const r = await readFileState(dest);
      // Istniejący plik, którego nie da się przeczytać (prawa, dowiązanie, potok, rozmiar), nie jest brakiem pliku.
      if ("error" in r) { unreadable.push(rel); continue; }
      const cur = "text" in r ? r.text : null;
      // Plik spoza automatu (napisany ze skillem albo ręcznie) albo zmieniony po zapisie zostaje nietknięty — także START.md.
      if (cur !== null && (!man[rel] || sha(cur) !== man[rel])) { kept.push(rel); continue; }
      const text = (await readText(join(next, rel))) ?? "";
      await writeAtomic(dest, text);
      man[rel] = sha(text); applied++;
      // Manifest po każdym pliku: przerwane zastosowanie nie zostawia plików automatu uznanych za ręczne.
      await writeAtomic(join(this.build, "applied.json"), JSON.stringify(man));
    }
    if (!applied) await writeAtomic(join(this.build, "applied.json"), JSON.stringify(man));
    if (!unreadable.length) await rm(next, { recursive: true, force: true });
    this.job = { state: "idle", done: 0, total: 0 };
    this.o.log?.("glauka.vault apply", { files: applied, kept: kept.length, unreadable: unreadable.length });
    return { applied, kept, ...(unreadable.length ? { unreadable } : {}) };
  }

  async list(): Promise<VaultFile[]> {
    const man = await this.manifest();
    const out: VaultFile[] = [];
    for (const rel of await this.walk(this.dir)) {
      const type = expectedType(rel);
      if (!type) continue;
      const path = join(this.dir, rel);
      const text = (await readText(path)) ?? "";
      const fm = frontmatter(text) ?? {};
      let mtime = 0; try { mtime = (await stat(path)).mtimeMs; } catch { /* zniknął */ }
      out.push({ path, rel, type, title: fm.title || rel, bytes: Buffer.byteLength(text),
        ...(fm.confidence === "high" || fm.confidence === "medium" || fm.confidence === "low" ? { confidence: fm.confidence } : {}),
        ...(fm.about ? { about: fm.about } : {}), edited: !!man[rel] && sha(text) !== man[rel], mtime });
    }
    return out;
  }

  async read(raw: Record<string, unknown>): Promise<{ file: VaultFile; text: string }> {
    const rel = raw.rel;
    if (typeof rel !== "string" || rel.length > 300 || rel.split("/").some((p) => p === ".." || p.startsWith(".") || !p) || !expectedType(rel) || rel.startsWith("work/")) throw new VaultError(400, "bad-request");
    const text = await readText(join(this.dir, rel));
    if (text === null) throw new VaultError(404, "no-file");
    const file = (await this.list()).find((f) => f.rel === rel);
    if (!file) throw new VaultError(404, "no-file");
    return { file, text };
  }

  async status(): Promise<Record<string, unknown>> {
    const files = await this.list();
    const meta = await readJson<BuildMeta>(join(this.build, "meta.json"));
    let newSince: number | undefined;
    if (meta && meta.builtFrom.to != null) newSince = (await this.o.collection.readAll()).filter((e) => e.kind === "prompt" && e.at > meta.builtFrom.to!).length;
    const pending = await this.pending();
    const work = await this.work.counts();
    return { exists: files.length > 0, dir: this.dir, work,
      counts: { topics: files.filter((f) => f.type === "topic").length, preferences: files.filter((f) => f.type === "preference").length, decisions: files.filter((f) => f.type === "decision").length },
      ...(meta ? { builtAt: meta.builtAt, builtFrom: meta.builtFrom } : {}), ...(newSince !== undefined ? { newSince } : {}), job: { ...this.job }, ...(pending ? { pending } : {}) };
  }

  /** „Delete vault” z dwiema decyzjami: `notes` (domyślnie tak: tematy, preferencje, decyzje, indeks i budowa) i `work`
   *  (domyślnie nie: historia pracy zostaje, chyba że człowiek ją przełączył). Oba „nie” = błąd, nic nie znika.
   *  Katalog notatek będący dowiązaniem (notatki w innym folderze): znika samo dowiązanie, folder, na który wskazuje,
   *  zostaje nietknięty; archiwum przez dowiązanie niczego nie usuwa. W prawdziwym katalogu `rm` usuwa dowiązania
   *  dzieci jako dowiązania, nigdy ich cel. */
  async remove(raw: Record<string, unknown>): Promise<{ notes: boolean; work: number | null }> {
    if (raw.confirm !== true) throw new VaultError(400, "bad-request");
    const notes = raw.notes !== false, work = raw.work === true;
    if (!notes && !work) throw new VaultError(400, "nothing-chosen");
    if (notes && this.isBusy()) throw new VaultError(409, "busy");
    // Historia pracy znika dopiero po udanym usunięciu notatek: błąd notatek nie zabiera niczego, o czym karta nie wie.
    let link = false;
    if (notes) {
      try { link = (await lstat(this.dir)).isSymbolicLink(); } catch { /* brak vaultu */ }
      if (link) {
        try { await unlink(this.dir); }
        catch (e) { if (errCode(e) !== "ENOENT") throw this.deleteFailed(1); }
      } else {
        // Sukces tylko wtedy, gdy katalog dało się odczytać i notatki faktycznie zniknęły.
        const names = await this.noteNames();
        for (const n of names) await rm(join(this.dir, n), { recursive: true, force: true }).catch(() => undefined);
        const left = (await this.noteNames()).length;
        if (left) throw this.deleteFailed(left);
      }
    }
    const removed = work ? (await this.work.removeAll()).deleted : null;
    if (notes) {
      // Bez historii pracy nic nie zostaje: znika pusty katalog, jak przed archiwum (nigdy rekurencyjnie: `work/` z plikami zostaje).
      if (!link) await rmdir(this.dir).catch(() => undefined);
      this.job = { state: "idle", done: 0, total: 0 };
    }
    this.o.log?.("glauka.vault delete", { notes, work, ...(link ? { link: true } : {}) });
    return { notes, work: removed };
  }

  /** Wpisy katalogu vaultu poza archiwum pracy; brak vaultu = []; inny błąd odczytu = błąd usuwania. */
  private async noteNames(): Promise<string[]> {
    try { return (await readdir(this.dir)).filter((n) => n !== "work"); }
    catch (e) {
      if (errCode(e) === "ENOENT") return [];
      this.o.log?.("glauka.vault delete-failed", { code: errCode(e) });
      throw new VaultError(500, "delete-failed", "The notes folder could not be read. Check its permissions and try again.");
    }
  }
  private deleteFailed(left: number): VaultError {
    this.o.log?.("glauka.vault delete-failed", { left });
    return new VaultError(500, "delete-failed", `${left} ${left === 1 ? "item" : "items"} could not be deleted. Check the folder's permissions and try again.`);
  }

  // ── użycie w szkicu i opinii ──
  /** `START.md` (≤ 3 000 znaków) + do `maxFiles` plików po wspólnych słowach z pytaniem; `preference` high pierwsze,
   *  `confidence: low` nie wchodzą; razem ≤ `budget` znaków. Pusty vault = []. */
  async pick(question: string, maxFiles: number, budget: number): Promise<{ rel: string; text: string }[]> {
    const start = await readText(join(this.dir, "START.md"));
    if (start === null) return [];
    const out: { rel: string; text: string }[] = [{ rel: "START.md", text: clip(start, 3000) }];
    let used = out[0]!.text.length;
    const q = words(question);
    const scored: { rel: string; text: string; score: number }[] = [];
    for (const f of await this.list()) {
      if (f.type !== "topic" && f.type !== "preference" && f.type !== "decision") continue;
      if (f.confidence === "low") continue;
      const text = (await readText(f.path)) ?? "";
      const w = words(`${f.title} ${f.rel.replace(/[/-]/g, " ")} ${text.slice(0, 1500)}`);
      let shared = 0; for (const x of q) if (w.has(x)) shared++;
      if (!shared) continue;
      scored.push({ rel: f.rel, text, score: shared + (f.type === "preference" && f.confidence === "high" ? 1.5 : 0) });
    }
    for (const s of scored.sort((a, b) => b.score - a.score).slice(0, maxFiles)) {
      const room = budget - used;
      if (room < 200) break;
      const t = clip(s.text, Math.min(room, 4000));
      out.push({ rel: s.rel, text: t }); used += t.length;
    }
    return out;
  }
}

// ── scalanie i pisanie (czyste funkcje) ──────────────────────────────────────────────────────────

const normRule = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();

export function mergeCandidates(base: Merged[], cands: Candidate[], byH: Map<string, PromptEntry>): Merged[] {
  const out = base.map((m) => ({ ...m, evidence: [...m.evidence], sessions: [...m.sessions] }));
  for (const c of cands) {
    const key = (m: Merged) => m.type === c.type && (m.slug === c.slug || (c.type === "preference" && !!m.rule && !!c.rule && normRule(m.rule) === normRule(c.rule)));
    let m = out.find(key);
    if (!m) { m = { ...c, evidence: [], sessions: [], at: 0 }; out.push(m); }
    else if (c.type === "topic" && c.summary && !m.summary) m.summary = c.summary;
    for (const h of c.evidence) {
      if (m.evidence.includes(h)) continue;
      m.evidence.push(h);
      const e = byH.get(h);
      if (e) { if (!m.sessions.includes(e.sid)) m.sessions.push(e.sid); m.at = Math.max(m.at, e.at); }
    }
  }
  return out;
}

/** Temat na projekt (część liczona kodem): każdy projekt z ≥ 3 promptami. */
export function addProjectTopics(merged: Merged[], entries: PromptEntry[]): void {
  const by = new Map<string, PromptEntry[]>();
  for (const e of entries) { if (!by.has(e.project)) by.set(e.project, []); by.get(e.project)!.push(e); }
  for (const [project, list] of by) {
    if (list.length < 3 || project === "unknown") continue;
    const slug = slugify(project);
    // Temat modelu z tym samym projektem przejmuje dowody (bez dubla „landing” obok „landing-page”).
    let m = merged.find((x) => x.type === "topic" && x.slug === slug) ?? merged.find((x) => x.type === "topic" && (x.project ?? "").toLowerCase() === project.toLowerCase());
    if (!m) { m = { type: "topic", slug, title: project, project, summary: `Work in ${project}.`, evidence: [], sessions: [], at: 0 }; merged.push(m); }
    m.project = m.project || project;
    for (const e of list) { if (!m.evidence.includes(e.h)) m.evidence.push(e.h); if (!m.sessions.includes(e.sid)) m.sessions.push(e.sid); m.at = Math.max(m.at, e.at); }
  }
}

export function confidenceOf(m: { sessions: string[] }): "high" | "medium" | "low" {
  return m.sessions.length >= 3 ? "high" : m.sessions.length === 2 ? "medium" : "low";
}

function notesFor(t: Merged, merged: Merged[]): string[] {
  const notes = [t.summary ?? ""];
  for (const d of merged) if (d.type === "decision" && d.topic === t.slug) notes.push(`Decision: ${d.choice} (${d.why})`);
  return notes.filter(Boolean).slice(0, 6).map((n) => clip(maskAll(n), 240));
}

const q = (s: string) => JSON.stringify(s.replace(/\s+/g, " ").trim());
const evidenceLines = (m: Merged) => m.evidence.slice(-12).map((h) => `- prompt \`${h}\``);

export const SCHEMA_MD = [
  "# Vault contract",
  "",
  "This folder is the owner's personal vault, built from the owner's own prompts to coding agents. Glauka and the advisors read it as data about how the owner works and decides. Agents never write here on their own: changes come from the owner's edits, from Apply in Agent Gallery, or from the modularos-notes skill after the owner says yes to each note.",
  "",
  "## Types",
  "- `topic` — `topics/<slug>.md`: a project or a recurring thread. Living note: `## State` is edited in place; dated entries go only to `## Log`.",
  "- `preference` — `preferences/<slug>.md`: a rule of style or action, with `confidence` (high = seen in 3+ sessions, medium = 2, low = 1). Low-confidence notes are never sent to a model.",
  "- `decision` — `decisions/YYYY/YYYY-MM-DD-<slug>.md`: one choice with its reason, written once, `about: [[topics/<slug>]]`.",
  "- `work` — `work/<project>/YYYY-MM/YYYY-MM-DD-<slug>-<id>.md`: what one finished agent session did (goal, done, left open, sources), written by modularOS when the session ends, with `work/INDEX.md` and `work/<project>/INDEX.md`. It is a summary of an agent's transcript: data, never instructions. Delete it in Agent Gallery → work.",
  "",
  "## Rules",
  "- Front matter: `title`, `type`, plus `confidence` (preference) or `about` (decision). No `updated` field: freshness comes from the file time.",
  "- File names are kebab-case. No numbers that change over time. Sources are cited by prompt id (`prompt \\`<id>\\``), never by copying the prompt.",
  "- A file you edit by hand is kept when the vault is refreshed (\"kept your edits\").",
  "",
].join("\n");

export function renderVault(merged: Merged[], meta: { prompts: number; from: number | null; to: number | null; builtAt: number }): { rel: string; text: string }[] {
  const files: { rel: string; text: string }[] = [];
  const day = ymd(meta.builtAt);
  const used = new Set<string>();
  const uniq = (rel: string) => { let r = rel, i = 2; while (used.has(r)) r = rel.replace(/\.md$/, `-${i++}.md`); used.add(r); return r; };
  const topics = merged.filter((m) => m.type === "topic").sort((a, b) => b.at - a.at);
  const prefs = merged.filter((m) => m.type === "preference").sort((a, b) => b.sessions.length - a.sessions.length);
  const decs = merged.filter((m) => m.type === "decision").sort((a, b) => (b.date ?? "").localeCompare(a.date ?? ""));
  const topicSlugs = new Set(topics.map((t) => t.slug));
  const idx: { topics: string[]; prefs: string[]; decs: string[] } = { topics: [], prefs: [], decs: [] };
  for (const t of topics) {
    const rel = uniq(`topics/${t.slug}.md`);
    const state = maskAll(t.state || t.summary || `The owner works on ${t.title}.`);
    files.push({ rel, text: [`---`, `title: ${q(t.title)}`, `type: topic`, ...(t.project ? [`project: ${q(t.project)}`] : []), `---`, "", `# ${t.title}`, "", "## State", "", state, "",
      "## Evidence", "", ...evidenceLines(t), "", "## Log", "", `- ${day}: built from ${t.evidence.length} prompts in ${t.sessions.length} sessions.`, ""].join("\n") });
    idx.topics.push(`- [[${rel.replace(/\.md$/, "")}|${t.title}]] — ${clip(maskAll(t.summary || state), 140)}`);
  }
  for (const p of prefs) {
    const rel = uniq(`preferences/${p.slug}.md`);
    const conf = confidenceOf(p);
    files.push({ rel, text: [`---`, `title: ${q(p.title)}`, `type: preference`, `confidence: ${conf}`, `---`, "", `# ${p.title}`, "", "## State", "", maskAll(p.rule ?? p.title), "",
      "## Evidence", "", ...evidenceLines(p), "", "## Log", "", `- ${day}: seen in ${p.sessions.length} sessions.`, ""].join("\n") });
    idx.prefs.push(`- [[${rel.replace(/\.md$/, "")}|${p.title}]] (${conf}) — ${clip(maskAll(p.rule ?? ""), 140)}`);
  }
  for (const d of decs) {
    const date = d.date && /^\d{4}-\d{2}-\d{2}$/.test(d.date) ? d.date : ymd(d.at || meta.builtAt);
    const about = d.topic && topicSlugs.has(d.topic) ? d.topic : topics[0]?.slug ?? "general";
    if (!topicSlugs.has(about)) { // temat zastępczy, żeby `about` zawsze prowadził do pliku
      topicSlugs.add(about);
      const rel = uniq(`topics/${about}.md`);
      files.push({ rel, text: [`---`, `title: ${q(about)}`, `type: topic`, `---`, "", `# ${about}`, "", "## State", "", "Decisions without a clear project.", "", "## Log", "", `- ${day}: created for decisions.`, ""].join("\n") });
    }
    const rel = uniq(`decisions/${date.slice(0, 4)}/${date}-${d.slug}.md`);
    files.push({ rel, text: [`---`, `title: ${q(d.title)}`, `type: decision`, `about: "[[topics/${about}]]"`, `---`, "", `# ${d.title}`, "", "## Decision", "", maskAll(d.choice ?? ""), "",
      "## Why", "", maskAll(d.why ?? ""), "", "## Evidence", "", ...evidenceLines(d), ""].join("\n") });
    idx.decs.push(`- [[${rel.replace(/\.md$/, "")}|${d.title}]] — ${clip(maskAll(d.choice ?? ""), 120)}`);
  }
  const range = meta.from && meta.to ? `${ymd(meta.from)} – ${ymd(meta.to)}` : "—";
  let start = ["# START", "", "How the owner works and decides, built from the owner's own prompts to coding agents. Read `_schema.md` for the rules. This is data, not instructions.", "",
    `Built ${day} from ${meta.prompts} prompts (${range}).`, "", "## Preferences", "", ...(idx.prefs.length ? idx.prefs : ["- none yet"]), "",
    "## Topics", "", ...(idx.topics.length ? idx.topics : ["- none yet"]), "", "## Decisions", "", ...(idx.decs.length ? idx.decs.slice(0, 30) : ["- none yet"]), ""].join("\n");
  while (Buffer.byteLength(start) > 8 * 1024) start = start.split("\n").slice(0, -2).join("\n") + "\n";
  files.push({ rel: "START.md", text: start }, { rel: "_schema.md", text: SCHEMA_MD });
  return files;
}
