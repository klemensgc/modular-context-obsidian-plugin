// Onboarding 2 (plan §1, §3): krok „Learn how you work” okna Set Up. Cienka warstwa nad klasami Agent Gallery
// (PromptCollection, Vault, AdvisorStore) — woła wyłącznie ich publiczne metody, niczego w nich nie zmienia.
//
// Reguły twarde (plan §3):
// - `status` przed zgodą NIE dotyka katalogów źródeł (~/.claude, ~/.codex): czyta tylko pliki w folderze autopilota
//   (zgoda galerii, zamiar onboardingu, zbiór, vault). Zbioru też nie czyta, dopóki nie ma zgody.
// - `preview` to `status` zbioru z galerii (rozmiary i daty plików, liczba linii i nazwy folderów projektów
//   z historii). Uwaga: galeria parsuje w pamięci każdą linię history.jsonl z polem project (razem z tekstem
//   promptu) i od razu ją odrzuca; na zewnątrz wychodzi tylko `project` i liczby (prośba 10 w do-galerii.md). Wołane wyłącznie przez człowieka (trasa za strażnikiem).
// - `recent` i `learned` nie niosą tekstu promptu; dziennik dostaje same liczby i klasy błędów.
// - Zamiar w `<autopilot>/onboarding.json` (0600): bez treści, bez ścieżek projektów.
import { chmod, mkdir, open, rename, rm, writeFile } from "node:fs/promises";
import { constants as fsConstants } from "node:fs";
import { randomBytes } from "node:crypto";
import { join } from "node:path";
import type { PromptCollection, PromptEntry, Job } from "./glauka-prompts";
import type { Vault, VaultFile } from "./glauka-vault";

export type LearnPhase = "idle" | "reading" | "read" | "building" | "paused" | "learned" | "stopped" | "failed";
export type LearnErrorCode = "no-claude" | "not-signed-in" | "no-answer" | "limit" | "read-failed" | "internal";
export type LearnScope = "30d" | "all";

/** Zamiar zapisany na dysku: co użytkownik uruchomił i czy wynik obejrzał. Nic poza tym. */
export interface LearnIntent {
  v: 1;
  /** Co ma działać (i wznowić się po restarcie usługi). null = nic. */
  run: "read" | "build" | null;
  scope?: LearnScope;
  /** Pierwsza budowa: vault nie istniał, więc wynik wchodzi sam (`vault.apply()`). */
  autoApply?: boolean;
  /** Użytkownik zatrzymał; nic nie rusza samo. Kasowane przy następnym `read`/`build`. */
  stopped?: boolean;
  /** Ostatni błąd (klasa). */
  error?: LearnErrorCode;
  /** „Here's what I learned” obejrzane (wiersz w menu znika). */
  seen?: boolean;
  /** Glauka dostała ≥ 1 zdanie (znacznik stawia Commander po pierwszej odpowiedzi Glauki). */
  glaukaUsed?: boolean;
  /** Ile razy usługa wznowiła zamiar po starcie (diagnostyka, liczba). */
  resumed?: number;
}

/** Część PromptCollection, z której korzysta onboarding (testy podstawiają licznik dotknięć). */
export type LearnPrompts = Pick<PromptCollection, "consent" | "status" | "setConsent" | "start" | "cancel" | "wait" | "progress" | "readAll" | "remove" | "isBusy" | "sourceFiles">;
export type LearnVault = Pick<Vault, "plan" | "start" | "cancel" | "wait" | "progress" | "apply" | "list" | "read" | "status" | "remove" | "isBusy">;

export interface OnboardingLearnOptions {
  autopilotDir: string;
  prompts: LearnPrompts;
  vault: LearnVault;
  /** Liczba włączonych i wszystkich doradców (AdvisorStore.list). */
  advisors(): Promise<{ enabled: number; total: number }>;
  /** Usługa ma czym wołać model (`claude` albo atrapa) — bez wywołania modelu. */
  claudeAvailable(): boolean;
  /** Silnik modelu Glauki (Claude Code, bez niego Codex); brak opcji = sam `claudeAvailable`. Notatki budują się na nim,
   *  a `claude.engine` w `status` mówi aplikacji, czy Glauka i doradcy działają. */
  engine?(): "claude" | "codex" | null;
  /** Dodatkowe źródło faktu „Glauka dostała ≥ 1 zdanie” (np. testy); główne = znacznik `markGlaukaUsed`. */
  glaukaUsed?(): Promise<boolean>;
  /** Ścieżki dla skilla „modularos-notes” (katalog notatek i zbiór zamaskowanych promptów); po zgodzie w `status`. */
  notesPaths?(): { vault: string; prompts: string };
  now?: () => number;
  log?(event: string, fields?: Record<string, string | number | boolean | null>): void;
}

export class LearnError extends Error { constructor(readonly status: number, readonly code: string) { super(code); } }

const MAX_NOTES = 4;
const MAX_RECENT = 3;
const CACHE_MS = 3_000;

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

/** Klasa błędu zadania galerii → kod ekranu Learn. */
export function learnErrorCode(jobError: string | undefined, kind: "read" | "build"): LearnErrorCode {
  if (!jobError) return "internal";
  if (kind === "read") return "read-failed";
  if (jobError === "model-failed" || jobError === "bad-answer" || jobError === "no-answer") return "no-answer";
  if (jobError === "not-signed-in" || jobError === "auth") return "not-signed-in";
  if (jobError === "limit") return "limit";
  if (jobError === "no-claude") return "no-claude";
  return "internal";
}

export class OnboardingLearn {
  private readonly path: string;
  private readonly now: () => number;
  private cache: { at: number; entries: PromptEntry[] } | null = null;
  private settling: Promise<void> | null = null;

  constructor(private readonly o: OnboardingLearnOptions) {
    this.path = join(o.autopilotDir, "onboarding.json");
    this.now = o.now ?? Date.now;
  }

  // ── zamiar ──
  async intent(): Promise<LearnIntent> {
    const j = await readJson<LearnIntent>(this.path);
    return j && j.v === 1 ? j : { v: 1, run: null };
  }
  private async saveIntent(i: LearnIntent): Promise<void> {
    await mkdir(this.o.autopilotDir, { recursive: true, mode: 0o700 });
    await writeAtomic(this.path, JSON.stringify(i));
  }
  private invalidate(): void { this.cache = null; }
  private async entries(): Promise<PromptEntry[]> {
    if (this.cache && this.now() - this.cache.at < CACHE_MS && !this.o.prompts.isBusy()) return this.cache.entries;
    const entries = await this.o.prompts.readAll();
    this.cache = { at: this.now(), entries };
    return entries;
  }

  /** Domyka zadanie, które się skończyło: koniec odczytu kasuje zamiar; koniec pierwszej budowy wpuszcza notatki. */
  private async settle(): Promise<void> {
    if (this.settling) return this.settling;
    this.settling = (async () => {
      const i = await this.intent();
      if (i.run === "read" && !this.o.prompts.isBusy()) {
        const job = (this.o.prompts.progress() as { job: Job }).job;
        if (job.state === "failed") { await this.saveIntent({ ...i, run: null, error: learnErrorCode(job.error, "read") }); this.o.log?.("onboarding.learn read-failed"); }
        else if (job.state === "done" || job.state === "cancelled" || job.state === "idle") { await this.saveIntent({ ...i, run: null }); this.invalidate(); }
      }
      if (i.run === "build" && !this.o.vault.isBusy()) {
        const job = this.o.vault.progress();
        if (job.state === "paused") return;
        if (job.state === "failed") { await this.saveIntent({ ...i, run: null, error: learnErrorCode(job.error, "build") }); this.o.log?.("onboarding.learn build-failed"); return; }
        const vs = await this.o.vault.status() as { pending?: { added: number; changed: number } };
        const pending = vs.pending ? vs.pending.added + vs.pending.changed : 0;
        if (job.state === "idle" && !pending && !(await this.o.vault.list()).length) return; // jeszcze nie ruszyło
        if (i.autoApply && pending) {
          try { const r = await this.o.vault.apply(); this.o.log?.("onboarding.learn applied", { files: r.applied, kept: r.kept.length }); }
          catch { this.o.log?.("onboarding.learn apply-failed"); }
        }
        await this.saveIntent({ ...i, run: null, autoApply: false, seen: false });
      }
    })().finally(() => { this.settling = null; });
    return this.settling;
  }

  // ── stan ──
  async status(): Promise<Record<string, unknown>> {
    await this.settle();
    const i = await this.intent();
    const consent = await this.o.prompts.consent();
    const [advisors, used] = await Promise.all([this.o.advisors().catch(() => ({ enabled: 0, total: 0 })), (i.glaukaUsed ? Promise.resolve(true) : this.o.glaukaUsed?.() ?? Promise.resolve(false)).catch(() => false)]);
    const learn: Record<string, unknown> = { phase: "idle", consented: !!consent };
    const out = { ok: true, v: 1, claude: { available: this.o.claudeAvailable(), ...(this.o.engine ? { engine: this.engine() } : {}) }, glauka: { used }, advisors, learn };
    if (!consent) {
      // Bez zgody: zero odczytów poza folderem autopilota; zbiór i vault nie istnieją (usunięcie zbioru kasuje zgodę).
      if (i.stopped) learn.phase = "stopped";
      if (i.error) { learn.phase = "failed"; learn.error = { code: i.error }; }
      return out;
    }
    const pj = (this.o.prompts.progress() as { job: Job }).job;
    const vj = this.o.vault.progress();
    const entries = pj.state === "running" ? [] : (await this.entries()).filter((e) => e.kind === "prompt");
    const vs = await this.o.vault.status() as { exists: boolean; counts: { topics: number; preferences: number; decisions: number }; builtAt?: number; pending?: { added: number; changed: number }; work?: { entries: number } };
    if (entries.length) {
      const projects = new Set(entries.map((e) => e.project));
      learn.collection = { prompts: entries.length, projects: projects.size, from: entries.reduce((a, e) => Math.min(a, e.at), Infinity), to: entries.reduce((a, e) => Math.max(a, e.at), 0), skippedFiles: 0 };
      learn.recent = recentGroups(entries);
    }
    learn.vault = { exists: vs.exists, topics: vs.counts.topics, preferences: vs.counts.preferences, decisions: vs.counts.decisions, builtAt: vs.builtAt ?? null,
      pending: vs.pending ? vs.pending.added + vs.pending.changed : 0, work: vs.work?.entries ?? 0 };
    if (pj.state === "running") { learn.phase = "reading"; learn.reading = { done: pj.done, total: pj.total }; }
    else if (vj.state === "running" || vj.state === "paused") {
      learn.phase = vj.state === "paused" ? "paused" : "building";
      learn.building = { scope: i.scope ?? "30d", done: vj.done, total: vj.total, callsUsed: vj.callsUsed ?? 0, callsPlanned: vj.callsPlanned ?? 0, ...(vj.resumeAt ? { resumeAt: vj.resumeAt } : {}) };
    } else if (i.error) { learn.phase = "failed"; learn.error = { code: i.error }; }
    // „Done” = w vaulcie jest ≥ 1 notatka (z automatu albo ze skilla w Terminalu); sam _schema.md / START.md to jeszcze nie wynik.
    else if (vs.counts.topics + vs.counts.preferences + vs.counts.decisions > 0) { learn.phase = "learned"; learn.learned = await this.learned(entries, i.seen === true); }
    else if (i.stopped) learn.phase = "stopped";
    else if (entries.length) learn.phase = "read";
    if (learn.phase === "read" || learn.phase === "stopped" && entries.length) learn.plan = await this.plans();
    if (this.o.notesPaths) learn.notes = this.o.notesPaths();
    return out;
  }

  private async plans(): Promise<Record<string, unknown>> {
    const one = async (scope: LearnScope) => {
      try { const p = await this.o.vault.plan({ scope }) as { prompts: number; calls: number; minutes: number }; return { prompts: p.prompts, calls: p.calls, minutes: p.minutes }; }
      catch { return { prompts: 0, calls: 0, minutes: 0 }; }
    };
    return { "30d": await one("30d"), all: await one("all") };
  }

  /** „Here's what I learned” bez modelu: liczby zbioru, 3 projekty z największą liczbą promptów, ≤ 4 tytuły notatek. */
  private async learned(entries: PromptEntry[], seen: boolean): Promise<Record<string, unknown>> {
    const counts = new Map<string, number>();
    for (const e of entries) counts.set(e.project, (counts.get(e.project) ?? 0) + 1);
    const top = [...counts].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).slice(0, 3).map(([p]) => p);
    const files = await this.o.vault.list();
    const notes = await pickNotes(files, async (rel) => { try { return (await this.o.vault.read({ rel })).text; } catch { return ""; } });
    return { prompts: entries.length, projects: counts.size, from: entries.length ? Math.min(...entries.map((e) => e.at)) : null,
      to: entries.length ? Math.max(...entries.map((e) => e.at)) : null, topProjects: top, seen, notes };
  }

  // ── operacje ──
  /** Liczby do ekranu zgody: `status` zbioru z galerii (stat, linie, nazwy folderów projektów z historii; linia parsowana w pamięci i odrzucana). */
  async preview(): Promise<Record<string, unknown>> {
    const st = await this.o.prompts.status() as { sources: { id: string; path: string; files: number; bytes: number; lines?: number }[]; projects: { project: string; path: string; count: number; privateHint: boolean }[] };
    const files = st.sources.reduce((a, s) => a + s.files, 0);
    // Daty: z rozmiarów i dat modyfikacji plików (sourceFiles robi tylko stat).
    let oldest: number | null = null, newest: number | null = null;
    try {
      const list = await this.o.prompts.sourceFiles();
      for (const f of list) { oldest = oldest === null ? f.mtime : Math.min(oldest, f.mtime); newest = newest === null ? f.mtime : Math.max(newest, f.mtime); }
    } catch { /* bez dat */ }
    this.o.log?.("onboarding.learn preview", { files });
    return { ok: true, empty: files === 0, sources: st.sources.map((s) => ({ id: s.id, path: s.path, files: s.files, bytes: s.bytes })), oldest, newest,
      historyLines: st.sources.find((s) => s.id === "claude")?.lines ?? 0,
      projects: st.projects.map((p) => ({ name: p.project, path: p.path, count: p.count, privateHint: p.privateHint })) };
  }

  private engine(): "claude" | "codex" | null {
    try { return this.o.engine?.() ?? null; } catch { return null; }
  }

  async read(raw: Record<string, unknown>): Promise<void> {
    if (this.o.prompts.isBusy() || this.o.vault.isBusy()) throw new LearnError(409, "busy");
    await this.o.prompts.setConsent(raw.excluded === undefined ? {} : { excluded: raw.excluded });
    await this.saveIntent({ v: 1, run: "read", ...keep(await this.intent()) });
    this.invalidate();
    await this.o.prompts.start({ mode: "all" });
    this.o.log?.("onboarding.learn read");
  }

  async build(raw: Record<string, unknown>): Promise<void> {
    if (!(this.o.engine ? this.engine() : this.o.claudeAvailable())) throw new LearnError(409, "no-claude");
    if (!(await this.o.prompts.consent()) || !(await this.entries()).some((e) => e.kind === "prompt")) throw new LearnError(409, "no-collection");
    if (this.o.prompts.isBusy() || this.o.vault.isBusy()) throw new LearnError(409, "busy");
    const scope: LearnScope = raw.scope === "all" ? "all" : "30d";
    const exists = ((await this.o.vault.status()) as { exists: boolean }).exists;
    await this.saveIntent({ v: 1, run: "build", scope, autoApply: !exists, ...keep(await this.intent()) });
    try { await this.o.vault.start({ scope }, "build"); }
    catch (e) {
      await this.saveIntent({ v: 1, run: null, ...keep(await this.intent()) });
      const code = (e as { code?: string }).code;
      throw new LearnError((e as { status?: number }).status ?? 500, typeof code === "string" ? code : "internal");
    }
    this.o.log?.("onboarding.learn build", { scope, autoApply: !exists });
  }

  async stop(): Promise<void> {
    const i = await this.intent();
    this.o.prompts.cancel(); this.o.vault.cancel();
    await Promise.all([this.o.prompts.wait(), this.o.vault.wait()]);
    await this.saveIntent({ v: 1, run: null, stopped: true, ...keep(i), ...(i.seen ? { seen: true } : {}) });
    this.invalidate();
    this.o.log?.("onboarding.learn stop");
  }

  /** Znacznik „Glauka dostała pierwsze zdanie” (raz; zachowany przez stop, kasowany razem z zamiarem w `remove`). */
  async markGlaukaUsed(): Promise<void> {
    const i = await this.intent();
    if (!i.glaukaUsed) await this.saveIntent({ ...i, glaukaUsed: true });
  }

  async seen(): Promise<void> {
    const i = await this.intent();
    await this.saveIntent({ ...i, seen: true });
  }

  /** „Delete everything…”: `notes` (domyślnie tak) = zebrane prompty i notatki vaultu; `work` (domyślnie nie) = historia
   *  pracy. Bez `notes` zbiór i notatki zostają nietknięte. */
  async remove(scope: { notes?: boolean; work?: boolean } = {}): Promise<void> {
    const notes = scope.notes !== false, work = scope.work === true;
    if (!notes) {
      if (work) await this.o.vault.remove({ confirm: true, notes: false, work: true });
      this.invalidate();
      this.o.log?.("onboarding.learn delete");
      return;
    }
    this.o.prompts.cancel(); this.o.vault.cancel();
    await Promise.all([this.o.prompts.wait(), this.o.vault.wait()]);
    await this.o.vault.remove({ confirm: true, notes: true, work });
    await this.o.prompts.remove({ confirm: true });
    const g = (await this.intent()).glaukaUsed;
    await rm(this.path, { force: true });
    if (g) await this.saveIntent({ v: 1, run: null, glaukaUsed: true }); // fakt o Glauce nie należy do zbioru
    this.invalidate();
    this.o.log?.("onboarding.learn delete");
  }

  /** Po starcie usługi: niedokończony zamiar rusza dalej; po `stop` albo bez zgody — nic. */
  async resume(): Promise<"none" | "read" | "build"> {
    const i = await this.intent();
    if (!i.run || i.stopped) return "none";
    if (!(await this.o.prompts.consent())) { await this.saveIntent({ v: 1, run: null, ...keep(i) }); return "none"; }
    try {
      if (i.run === "read") { if (!this.o.prompts.isBusy()) await this.o.prompts.start({ mode: "new" }); }
      else if (!this.o.vault.isBusy()) await this.o.vault.start({ scope: i.scope ?? "30d" }, "build");
      await this.saveIntent({ ...i, resumed: (i.resumed ?? 0) + 1 });
      this.o.log?.("onboarding.learn resume", { run: i.run });
      return i.run;
    } catch {
      // np. budowa już się skończyła przed restartem: domknij zamiar przy następnym `status`.
      return "none";
    }
  }
}

const keep = (i: LearnIntent): Partial<LearnIntent> => (i.glaukaUsed ? { glaukaUsed: true } : {});

/** Najwyżej 3 grupy (projekt, agent, źródło) z liczbą i czasem ostatniego promptu. Bez tekstu. */
export function recentGroups(entries: PromptEntry[]): { project: string; agent: string | null; src: string; count: number; lastAt: number }[] {
  const m = new Map<string, { project: string; agent: string | null; src: string; count: number; lastAt: number }>();
  for (const e of entries) {
    const k = `${e.project}\u0000${e.agent ?? ""}\u0000${e.src}`;
    const g = m.get(k) ?? { project: e.project, agent: e.agent ?? null, src: e.src, count: 0, lastAt: 0 };
    g.count++; g.lastAt = Math.max(g.lastAt, e.at); m.set(k, g);
  }
  return [...m.values()].sort((a, b) => b.lastAt - a.lastAt).slice(0, MAX_RECENT);
}

/** Linie 2–5 (projekt.md §4): preferencje `high`, potem najnowsza decyzja, potem temat z największą liczbą źródeł
 *  (zastępczo: największy plik — VaultFile nie niesie liczby źródeł), potem reszta preferencji; razem ≤ 4. */
export async function pickNotes(files: VaultFile[], readText: (rel: string) => Promise<string>): Promise<{ title: string; type: VaultFile["type"]; confidence?: string; date?: string }[]> {
  const prefs = files.filter((f) => f.type === "preference");
  const high = prefs.filter((f) => f.confidence === "high").sort((a, b) => a.title.localeCompare(b.title));
  const decisions: { f: VaultFile; date: string }[] = [];
  for (const f of files.filter((x) => x.type === "decision")) {
    const m = /^date:\s*["']?(\d{4}-\d{2}-\d{2})/m.exec(await readText(f.rel));
    decisions.push({ f, date: m ? m[1]! : new Date(f.mtime).toISOString().slice(0, 10) });
  }
  decisions.sort((a, b) => b.date.localeCompare(a.date));
  const topics = files.filter((f) => f.type === "topic" && !/^(START|index)\.md$/i.test(f.rel.split("/").pop() ?? "")).sort((a, b) => b.bytes - a.bytes);
  const out: { title: string; type: VaultFile["type"]; confidence?: string; date?: string }[] = [];
  const pref = (f: VaultFile) => ({ title: f.title, type: f.type, ...(f.confidence ? { confidence: f.confidence } : {}) });
  for (const f of high.slice(0, 2)) out.push(pref(f));
  if (decisions[0]) out.push({ title: decisions[0].f.title, type: "decision", date: decisions[0].date });
  if (topics[0]) out.push({ title: topics[0].title, type: "topic" });
  for (const f of [...high.slice(2), ...prefs.filter((p) => p.confidence !== "high")]) { if (out.length >= MAX_NOTES) break; out.push(pref(f)); }
  return out.slice(0, MAX_NOTES);
}
