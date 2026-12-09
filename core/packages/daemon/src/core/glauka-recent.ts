/** Agent Gallery 2B (projekt §7, kontrakt §3 `/api/glauka/recent`): „ostatnia historia” — N ostatnich promptów właściciela
 *  ze wszystkich sesji (Claude Code i Codex), żeby Glauka i doradcy wiedzieli, co gdzie jest teraz robione.
 *
 *  Osobne od vaultu: bez modelu i bez zapisu treści na dysk. Źródła czytane tanio: `history.jsonl` Claude (cały, gdy ≤ 16 MiB,
 *  inaczej ogon), ogony 256 KiB zapisów sesji Claude i rolloutów Codexa zmienionych w ostatnich 24 h (historia nie obejmuje
 *  worktree i agentów spoza niej), opcjonalnie żywy dziennik usługi (nazwy agentów). Pamięć podręczna 15 s po
 *  (ścieżka, rozmiar, mtime). Ta sama zgoda i maskowanie co zbiór promptów; wyłączone projekty nie wchodzą.
 *
 *  `nowBlock` składa blok „NOW” do promptu (3 000 / 9 000 / 14 000 znaków), `similarTo` liczy kodem linię „Close to what you sent …”. */
import { GUIDE_FOLDER } from "./guide-bash-guard";
import { claudeFilesSplit, guideDirFor, inGuideDir, looksPrivate, projectName, codexFiles, recognize, KIND_ORDER, shortSid, streamLines, tailLines, type ParseCtx, type RawPrompt, type SourceFile } from "./glauka-prompts-sources";
import { DUP_MS, toEntry, type PromptCollection, type PromptEntry, PromptsError } from "./glauka-prompts";
import { clip } from "./journal";

export const RECENT_SIZES = [0, 10, 50, 100] as const;
export type RecentN = typeof RECENT_SIZES[number];
export const RECENT_TEXT_MAX = 300;
/** Najwyższy budżet bloku (okno 100). */
export const RECENT_BLOCK_MAX = 14000;
export const RECENT_CACHE_MS = 15_000;
export const RECENT_LIVE_MS = 24 * 3600_000;
const HISTORY_MAX = 16 * 1024 * 1024;
const SESSION_TAIL = 256 * 1024;
export const SIMILAR_MIN = 0.6;

export interface RecentGroup { project: string; agent?: string; src: "claude" | "codex"; count: number; lastAt: number; last: string }
export interface RecentWindow { n: RecentN; entries: PromptEntry[]; from: number; to: number; sessions: number; groups: RecentGroup[] }
export interface LivePrompt { at: number; sid: string; agent: string; project: string | null; text: string; src?: "claude" | "codex" }

export interface RecentOptions {
  collection: PromptCollection; claudeDir: string; codexDir: string;
  /** Rozmiar z `gallery.json`. */
  size(): Promise<RecentN>;
  setSize(n: RecentN): Promise<void>;
  /** Nazwa agenta po sid (wiersze usługi); brak = bez nazwy. */
  agentName?(sid: string): string | null;
  /** Żywy dziennik usługi (prompty z ostatnich 24 h, już zamaskowane). */
  live?(): Promise<LivePrompt[]>;
  now?: () => number;
  log?(event: string, fields?: Record<string, string | number | boolean | null>): void;
}

export class RecentPrompts {
  private cache: { key: string; at: number; all: PromptEntry[]; cmds: PromptEntry[] } | null = null;
  private readonly now: () => number;
  constructor(private readonly o: RecentOptions) { this.now = o.now ?? Date.now; }

  async set(raw: Record<string, unknown>): Promise<RecentN> {
    if (!(RECENT_SIZES as readonly unknown[]).includes(raw.n)) throw new PromptsError(400, "bad-request");
    if (raw.n !== 0 && !(await this.o.collection.consent())) throw new PromptsError(403, "no-consent");
    await this.o.setSize(raw.n as RecentN);
    return raw.n as RecentN;
  }

  /** Okno; `n` z wejścia albo z ustawień. Bez zgody 403 `no-consent`. `deadline` (ms zegara `Date.now`): odczyt, który
   *  go przekroczy, kończy się 503 `recent-slow` bez okna i bez zapisu w pamięci podręcznej. */
  async get(raw: Record<string, unknown> = {}, opts: { deadline?: number } = {}): Promise<RecentWindow> {
    const started = Date.now();
    const consent = await this.o.collection.consent();
    if (!consent) throw new PromptsError(403, "no-consent");
    if (raw.n !== undefined && !(RECENT_SIZES as readonly unknown[]).includes(raw.n)) throw new PromptsError(400, "bad-request");
    const n = (raw.n ?? await this.o.size()) as RecentN;
    const commands = raw.commands === true;
    if (!n) return { n: 0, entries: [], from: 0, to: 0, sessions: 0, groups: [] };
    let all: { all: PromptEntry[]; cmds: PromptEntry[] };
    try { all = await this.read(consent, opts.deadline); }
    catch (e) {
      if (e instanceof PromptsError && e.code === "recent-slow") this.o.log?.("glauka.recent-slow", { n, ms: Date.now() - started });
      throw e;
    }
    const pool = commands ? all.all.concat(all.cmds).sort((a, b) => b.at - a.at) : all.all;
    const entries = pool.slice(0, n);
    const w = windowOf(n, entries);
    this.o.log?.("glauka.recent get", { n, found: entries.length, ms: Date.now() - started });
    return w;
  }

  private async read(consent: { sources: { claude: boolean; codex: boolean }; excluded: string[]; privateOff?: boolean }, deadline?: number): Promise<{ all: PromptEntry[]; cmds: PromptEntry[] }> {
    const late = () => { if (deadline !== undefined && Date.now() > deadline) throw new PromptsError(503, "recent-slow"); };
    const now = this.now();
    const files: SourceFile[] = [];
    // Sesje przewodnika: z nazw jego zapisów i z wpisów historii (żywy dziennik usługi zna tylko sid i nazwę projektu).
    const guideSids = new Set<string>();
    if (consent.sources.claude) {
      const c = await claudeFilesSplit(this.o.claudeDir);
      for (const sid of c.guideSids) guideSids.add(sid);
      files.push(...c.files.filter((f) => f.kind === "claude-history" || now - f.mtime <= RECENT_LIVE_MS));
    }
    if (consent.sources.codex) files.push(...(await codexFiles(this.o.codexDir)).filter((f) => f.kind === "codex-history" || now - f.mtime <= RECENT_LIVE_MS));
    const key = files.map((f) => `${f.path}:${f.size}:${Math.round(f.mtime)}`).sort().join("|") + `|${consent.excluded.join(",")}|${consent.privateOff ? 1 : 0}`;
    if (this.cache && this.cache.key === key && now - this.cache.at < RECENT_CACHE_MS) return this.cache;
    const ex = new Set(consent.excluded);
    // Rozmowa z przewodnikiem nie jest „tym, co robisz teraz”: zapisy sesji odpadają w `claudeFiles`, tu wpisy historii
    // i rollouty z folderem przewodnika.
    const guideDir = guideDirFor(this.o.claudeDir);
    const isEx = (cwd: string | null) => !!cwd && ((consent.privateOff === true && looksPrivate(cwd)) || [...ex].some((e) => cwd === e || cwd.startsWith(e + "/")));
    const raws: RawPrompt[] = [];
    // Między plikami pętla oddaje sterowanie (odczyt jest asynchroniczny) i sprawdza termin: usługa odpowiada innym
    // trasom, a plan nie czeka na okno dłużej niż jego budżet.
    for (const f of files.sort((a, b) => KIND_ORDER[a.kind] - KIND_ORDER[b.kind])) {
      late();
      const ctx: ParseCtx = { file: f, sid: null, cwd: null };
      const max = f.kind === "claude-history" ? HISTORY_MAX : SESSION_TAIL;
      if (f.kind === "codex-rollout" && f.size > SESSION_TAIL) { const head = await headLine(f.path); if (head) recognize(head, ctx); }
      for (const line of await tailLines(f.path, max)) {
        const r = recognize(line, ctx);
        if (!r || !("prompt" in r)) continue;
        if (inGuideDir(r.prompt.cwd, guideDir)) { if (r.prompt.sid) guideSids.add(r.prompt.sid); continue; }
        if (!isEx(r.prompt.cwd)) raws.push(r.prompt);
      }
    }
    late();
    let live: LivePrompt[] = [];
    try { live = (await this.o.live?.()) ?? []; } catch { live = []; }
    // Historia przed ogonami (zastępniki wklejek), dziennik usługi tylko dla tego, czego nie ma w plikach. Ten sam sid
    // i |Δt| ≤ 5 s = jeden (pierwszy wygrywa); szukanie w przegródkach po 5 s, więc koszt rośnie liniowo z historią.
    const kept: RawPrompt[] = [];
    const seen = new Map<string, number[]>();
    for (const r of raws) {
      const b = Math.floor(r.at / DUP_MS);
      if ([b - 1, b, b + 1].some((x) => seen.get(`${r.sid}\u0000${x}`)?.some((t) => Math.abs(t - r.at) <= DUP_MS))) continue;
      const k = `${r.sid}\u0000${b}`;
      const list = seen.get(k);
      if (list) list.push(r.at); else seen.set(k, [r.at]);
      kept.push(r);
    }
    // Czyszczenie (maskowanie, wklejki) tylko od najnowszych, aż zbierze się największe okno promptów: starsze wpisy
    // i tak nie wejdą do żadnego okna ani do puli z poleceniami (najnowsze RECENT_MAX z obu rodzajów).
    const want = RECENT_SIZES[RECENT_SIZES.length - 1]!;
    const entries: PromptEntry[] = [];
    let prompts = 0;
    for (const r of kept.sort((a, b) => b.at - a.at)) {
      if (prompts >= want) break;
      const e = toEntry(r).entry;
      if (e.kind === "prompt") prompts++;
      const name = r.sid ? this.o.agentName?.(r.sid) ?? null : null;
      entries.push({ ...e, text: clip(e.text, RECENT_TEXT_MAX), ...(name ? { agent: clip(name, 40) } : {}) });
    }
    // Dziennik usługi zna tylko nazwę projektu: wyłączony projekt (nazwa ścieżki z `excluded`), nazwa wyglądająca na
    // prywatną albo nazwa folderu przewodnika odpada.
    const exNames = new Set([...ex].map((e) => projectName(e)));
    for (const l of live) {
      if (guideSids.has(l.sid)) continue;
      if (l.project && (l.project === GUIDE_FOLDER || exNames.has(l.project) || (consent.privateOff === true && looksPrivate(l.project)))) continue;
      if (entries.some((e) => e.sid === shortSid(l.sid) && Math.abs(e.at - l.at) <= DUP_MS)) continue;
      const e = toEntry({ at: l.at, src: l.src ?? "claude", kind: "claude-session", sid: l.sid, cwd: null, text: l.text }).entry;
      entries.push({ ...e, project: l.project ? clip(l.project, 80) : e.project, text: clip(e.text, RECENT_TEXT_MAX), agent: clip(l.agent, 40) });
    }
    entries.sort((a, b) => b.at - a.at);
    this.cache = { key, at: now, all: entries.filter((e) => e.kind === "prompt"), cmds: entries.filter((e) => e.kind === "command") };
    return this.cache;
  }
}

async function headLine(path: string): Promise<Buffer | null> {
  let first: Buffer | null = null;
  try { await streamLines(path, 0, (l) => { first = l; return false; }); } catch { return null; }
  return first;
}

export function windowOf(n: RecentN, entries: PromptEntry[]): RecentWindow {
  const groups = new Map<string, RecentGroup>();
  for (const e of entries) {
    const k = `${e.src}|${e.project}|${e.agent ?? ""}`;
    const g = groups.get(k);
    if (!g) groups.set(k, { project: e.project, ...(e.agent ? { agent: e.agent } : {}), src: e.src, count: 1, lastAt: e.at, last: clip(e.text, 120) });
    else { g.count++; if (e.at > g.lastAt) { g.lastAt = e.at; g.last = clip(e.text, 120); } }
  }
  return { n, entries, from: entries.length ? entries[entries.length - 1]!.at : 0, to: entries.length ? entries[0]!.at : 0,
    sessions: new Set(entries.map((e) => e.sid)).size, groups: [...groups.values()].sort((a, b) => b.lastAt - a.lastAt) };
}

function ago(ms: number): string {
  const m = Math.max(0, Math.round(ms / 60_000));
  if (m < 60) return `${m} min ago`;
  const h = Math.round(m / 60);
  return h < 48 ? `${h} h ago` : `${Math.round(h / 24)} d ago`;
}

/** Budżet bloku „NOW” zależny od okna: 10 → 3 000, 50 → 9 000, 100 → 14 000 znaków. */
export function recentBudget(n: RecentN): number { return n === 10 ? 3000 : n === 50 ? 9000 : n === 100 ? 14000 : 0; }

/** Blok „NOW”: grupy projekt · agent, jedna linia na prompt (200 znaków przy 10 i 50, 120 przy 100).
 *  Podział sprawiedliwy: najpierw nagłówek i najnowszy prompt każdej grupy, potem reszta według czasu;
 *  na końcu „… N more not shown”. `fit` = ile promptów weszło. */
export function nowBlockFit(w: RecentWindow, now: number, budget = recentBudget(w.n)): { lines: string[]; fit: number } {
  if (!w.n || !w.entries.length) return { lines: [], fit: 0 };
  const per = w.n === 100 ? 120 : 200;
  const keyOf = (e: PromptEntry) => `${e.src}|${e.project}|${e.agent ?? ""}`;
  const line = (e: PromptEntry) => `- ${ago(now - e.at)}: ${clip(e.text.replace(/\s+/g, " "), per)}`;
  const reserve = 40;
  let used = 0;
  const chosen = new Set<PromptEntry>();
  const heads = new Map<string, string>();
  for (const g of w.groups) {
    const k = `${g.src}|${g.project}|${g.agent ?? ""}`;
    const head = `## ${g.project}${g.agent ? ` · ${g.agent}` : ""} · ${g.src === "codex" ? "Codex" : "Claude Code"} · ${g.count} prompts`;
    const first = w.entries.find((e) => keyOf(e) === k);
    const cost = head.length + 1 + (first ? line(first).length + 1 : 0);
    if (used + cost > budget - reserve) break;
    heads.set(k, head); used += cost; if (first) chosen.add(first);
  }
  for (const e of w.entries) {
    if (chosen.has(e) || !heads.has(keyOf(e))) continue;
    const c = line(e).length + 1;
    if (used + c > budget - reserve) break;
    chosen.add(e); used += c;
  }
  const lines: string[] = [];
  for (const [k, head] of heads) {
    lines.push(head);
    for (const e of w.entries) if (keyOf(e) === k && chosen.has(e)) lines.push(line(e));
  }
  const rest = w.entries.length - chosen.size;
  if (rest > 0) lines.push(`… ${rest} more not shown`);
  return { lines, fit: chosen.size };
}

export function nowBlock(w: RecentWindow, now: number, budget?: number): string[] {
  return nowBlockFit(w, now, budget).lines;
}

const STOP = new Set(["the", "and", "for", "that", "this", "with", "you", "are", "not", "but", "have", "from", "jest", "nie", "się", "żeby", "oraz", "tak", "jak", "the", "czy", "też", "tam", "ten", "tego", "jeszcze", "please"]);
export function words(text: string): Set<string> {
  return new Set(text.toLowerCase().normalize("NFKC").split(/[^\p{L}\p{N}]+/u).filter((w) => w.length >= 3 && !STOP.has(w)));
}
/** Podobieństwo: |A ∩ B| / max(|A|, |B|); oba zbiory ≥ 4 słowa. */
export function overlap(a: Set<string>, b: Set<string>): number {
  if (a.size < 4 || b.size < 4) return 0;
  let n = 0;
  for (const w of a) if (b.has(w)) n++;
  return n / Math.max(a.size, b.size);
}

/** Prompt z ostatnich 24 h z innej sesji, bliski nowemu szkicowi (≥ 60 % wspólnych słów). */
export function similarTo(text: string, w: RecentWindow, now: number, exceptSid?: string | null): { agent?: string; project: string; at: number; text: string } | null {
  const a = words(text);
  let best: { e: PromptEntry; s: number } | null = null;
  const except = exceptSid ? shortSid(exceptSid) : null;
  for (const e of w.entries) {
    if (now - e.at > RECENT_LIVE_MS || (except && e.sid === except)) continue;
    const s = overlap(a, words(e.text));
    if (s >= SIMILAR_MIN && (!best || s > best.s)) best = { e, s };
  }
  return best ? { ...(best.e.agent ? { agent: best.e.agent } : {}), project: best.e.project, at: best.e.at, text: clip(best.e.text, 200) } : null;
}
