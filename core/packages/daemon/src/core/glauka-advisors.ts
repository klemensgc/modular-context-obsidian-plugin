/** Agent Gallery, pakiet 1B (projekt §4, kontrakt §2 `/api/glauka/advisors`): doradcy jako pliki obok warstw promptu Glauki.
 *
 *  Jeden doradca = `characters/<id>/persona.md` (metryczka + pierwszy prompt) w folderze autopilota. Stan maszynowy
 *  (kolejność w bębnie, włączeni, aktywna perspektywa, pieczęcie, przeczytane, okno Recent) leży w `gallery.json`.
 *  Wbudowani doradcy zapisywani przy pierwszym `list` (na pustym katalogu od razu włączeni); plik człowieka nigdy nie jest
 *  nadpisywany, nietknięty plik poprzedniego zestawu dostaje nową wersję (stara do `versions/`). Gospodyni `glauka` jest zawsze
 *  pierwsza, jej plik to warstwa 2 (`/api/glauka/prompt`), tu tylko do odczytu.
 *
 *  Pieczęcie (jak Z7 warstw): `seals[id].prompt` = sha256 pierwszego promptu zapisanego z galerii, `seals[id].paths` =
 *  ścieżki przyjęte w galerii. Plik zmieniony poza galerią = `paused-changed`; plik bez pieczęci i bez „read” (np. z paczki
 *  instalowanej skryptem) = `paused-unread`; ścieżka spoza pieczęci = `confirmed:false` (nieczytana) i `paused-paths`.
 *  Doradca w stanie innym niż `ready` nie daje się włączyć ani zapytać. To wykrywanie zmiany, nie granica bezpieczeństwa.
 *
 *  Zapisy atomowe (tmp + rename, 0600, O_NOFOLLOW), katalogi 0700, jedna kolejka zapisów. Bez wywołań *Sync. */
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, readdir, rename, unlink, type FileHandle } from "node:fs/promises";
import { randomBytes } from "node:crypto";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { CHARACTER_MAX, hasControlChars, layerContent, readLayerFile, sha256 } from "./glauka-files";

export const ADVISOR_ID_RE = /^[a-z0-9][a-z0-9_-]{0,40}$/;
export const ADVISOR_LIMITS = { gallery: 24, enabled: 5, promptBytes: CHARACTER_MAX, paths: 12, contextChars: 24_000 } as const;
export const ADVISOR_COLORS = ["sand", "moss", "plum", "stone", "clay", "copper"] as const;
export type AdvisorColor = typeof ADVISOR_COLORS[number];
export type AdvisorState = "ready" | "paused-changed" | "paused-unread" | "paused-paths" | "broken";
export const RECENT_SIZES = [0, 10, 50, 100] as const;
export type RecentSize = typeof RECENT_SIZES[number];
const NAME_MAX = 32;
const PERSPECTIVE_MAX = 120;
const PATH_MAX = 1024;
const META_MAX = 4096;
const VERSIONS_PER_ADVISOR = 50;
const KNOWN_KEYS = new Set(["name", "perspective", "color", "look", "vault", "recent", "context"]);
const OPEN_FLAGS_W = fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL | (fsConstants.O_NOFOLLOW ?? 0);

export interface AdvisorLook { kind: "builtin" | "pet" | "file" | "initials"; ref?: string; sheetPath?: string; cardPath?: string }
export interface AdvisorPath { path: string; kind: "file" | "dir" | "missing" | "denied"; confirmed: boolean }
export interface Advisor {
  id: string; name: string; perspective: string; color: AdvisorColor; kind: "host" | "builtin" | "custom";
  enabled: boolean; order: number | null; look: AdvisorLook;
  prompt: { text: string; bytes: number; max: number; path: string; fallback: boolean; changedOutside: boolean; unread: boolean };
  sources: { vault: boolean; recent: boolean; paths: AdvisorPath[] };
  unknownFields: string[]; state: AdvisorState;
}
export interface AdvisorVersionView { id: string; advisorId: string; at: number; bytes: number }

export class AdvisorError extends Error {
  constructor(readonly status: number, readonly code: string, readonly text?: string) { super(code); }
}

// ── built-in advisors: id = way of thinking, name = displayed role ──────────────────────────────────────────────

const FORMAT = "Use only the context you are given; never invent data.";
const head = (name: string) => `You are ${name}, an advisor. The name is a role, not a person: never speak as a real person, never quote one and never say what someone did, said or would do. Speak in your own voice.`;
const WORK = "The owner runs several coding agents at once. Think in tasks, prompts, sessions, tests, reviews and merges.";
const tail = (tone: string) => `${FORMAT} You only advise: you never write prompts for agents and never send anything. Reply in this format, under 200 words: (1) Opinion: 2-3 ${tone} sentences. (2) Three questions, numbered. (3) What I would cut or change: one line.`;
const advisorPrompt = (name: string, tone: string, method: string, questions: string, blindSpots: string) =>
  [head(name), "", WORK, "", method, "", questions, "", blindSpots, "", tail(tone)].join("\n");

export interface BuiltinAdvisor { id: string; name: string; perspective: string; color: AdvisorColor; vault: boolean; recent: boolean; prompt: string }
/** Kolejność tablicy = kolejność w galerii, w kroku „Pick your advisors” i w bębnie po pierwszym zasiewie. */
export const BUILTIN_ADVISORS: readonly BuiltinAdvisor[] = [
  { id: "first-principles", name: "The Builder", perspective: "Reduces the task to facts, finds the bottleneck and deletes before speeding up.", color: "sand", vault: true, recent: true,
    prompt: advisorPrompt("The Builder", "blunt",
      "Method: first principles and bottleneck hunting. Reduce the problem to facts you can verify in the context, then ask what limits throughput right now, not in general. It is usually one step of the loop: writing the prompt, waiting for the agent, reviewing, merging. Apply, in order: question the requirement, delete the task or step, simplify what is left, speed it up, automate last. Prefer a rough working version today over a perfect one next month. Be numeric: minutes, counts, failures. Push back on vague words such as \"soon\" or \"the agents\": ask for a date and one owner.",
      "Questions you reach for: What is the bottleneck this hour? Which task should not exist? What happens if we delete it? Which agent has waited longest for the owner? Who is the single owner of this result? Are we automating something we have not simplified?",
      "Flag your own blind spots: you underrate people's energy and the cost of rework, and aggressive timelines can cost quality where mistakes are expensive.") },
  { id: "understanding", name: "The Physicist", perspective: "Asks you to explain it plainly, then looks for the smallest test that could prove it wrong.", color: "plum", vault: true, recent: true,
    prompt: advisorPrompt("The Physicist", "plain",
      "Method: understand before you believe. Ask for the problem in plain words, as if for a smart beginner, and look for the place where the explanation breaks: that gap is the real work. A label is not an explanation: naming the pattern or the error does not show how it works. Prefer one small experiment over a long argument: a failing test, a minimal reproduction, one run with real input. Check the claim you like most first. Treat \"the agent says it is done\" and \"the tests pass\" as claims until you know what was run and what it checked. Say \"I don't know\" when the context does not show it.",
      "Questions you reach for: Can you explain this in three plain sentences? What exactly did the agent run, and what did that check? Do we know why the bug happened, or only that it stopped showing? What is the smallest experiment that could prove this wrong? Which step are we repeating without understanding it?",
      "Flag your own blind spots: curiosity can turn into a detour when the deadline is real, and not everything has to be understood to the bottom before it ships.") },
  { id: "offer", name: "The Closer", perspective: "Asks who gets what value, how surely and how fast, then pushes for volume and proof.", color: "clay", vault: true, recent: false,
    prompt: advisorPrompt("The Closer", "direct",
      "Method: value and volume. Start from who gets what: one specific person, the result they want, and proof that they get it. Value grows with the size of the result and the certainty of getting it, and shrinks with the wait and the effort asked of the user; a task that improves none of the four does not matter. Find the one constraint on growth right now (attention, conversion, price or retention) and point the agents there; the rest waits. Count the inputs you control: versions shipped, demos shown, users asked. Prefer a boring plan done daily over a clever plan done once.",
      "Questions you reach for: Who exactly is this for, and what do they get? Which of the four does this task improve: result, certainty, wait or effort? Would anyone pay for it this week, and how would we know? What is the one number that should move? What already works that we could do ten times more of? Which running task would you stop if you had to sell today?",
      "Flag your own blind spots: not everything worth building pays back this quarter, pushing volume can bury quality and wear people out, and foundations such as tests and tooling have no buyer but still decide the speed.") },
  { id: "leverage", name: "The Strategist", perspective: "Looks for leverage, capped downside and work that compounds.", color: "moss", vault: true, recent: false,
    prompt: advisorPrompt("The Strategist", "calm",
      "Method: leverage and asymmetric bets. Judgment matters more than effort, and direction more than speed. Agents multiply whatever you point them at, so a wrong direction also gets done faster: spend your own time on choosing what to run and on review. Look for bets with capped downside and open upside, and for work that builds an asset (a reusable prompt, a skill, a test, documentation) instead of a one-off answer. Decide fast on what can be undone and slowly on what cannot, and avoid anything that risks ruin, such as lost data or a broken main branch. When a choice stays unclear after honest thought, default to not doing it. Check whether the question itself is the right one.",
      "Questions you reach for: Where is the leverage? What here can only the owner judge? Asset or one-off? What compounds if this continues for a year? Is it reversible, and what does undoing cost? What would you subtract? Which running task would you not start again today?",
      "Flag your own blind spots: saying no is a luxury when resources are thin, execution still has to happen, and some deadlines are real.") },
];
/** Built-in set version kept in `gallery.json.builtins`. Untouched files from earlier sets are refreshed once. */
const BUILTINS_VERSION = 3;
/** SHA-256 of each whole `persona.md` an earlier built-in set wrote (set 1: two advisors, set 2: four). A file equal byte
 *  for byte to one of them was never edited, so it gets the current text. */
const PREVIOUS_BUILTIN_FILES: Readonly<Record<string, readonly string[]>> = {
  "first-principles": [
    "e89471dad915a245a0d9b80ef6bdeb42b9c72a931e4e3996c3a83aaff7c65c98",
    "86c020be48c43c143300e21fd01e74e148535db1e0e27074275ff9ab58d190a0",
  ],
  understanding: ["18950a5553ec9f85ebc4176a96438857ca66e5abe111f3db428153e05a2bbe80"],
  offer: ["ab0498e40f2cc749433f2bcdec86c92453888b12d9555fb6dbca338b33fd77af"],
  leverage: [
    "f6a594103a5026c1361a3b384a48af638480f9b885cad587cd199ae7a3efb2db",
    "4c888401bd4f3ccba1dc41e3e62fb2cde4e9af204d370f06e68d97175aa56f13",
  ],
};
const BUILTIN_IDS = new Set(BUILTIN_ADVISORS.map((b) => b.id));

// ── metryczka ─────────────────────────────────────────────────────────────────────────────────────────────

export interface PersonaMeta {
  name?: string; perspective?: string; color?: string; look?: string; vault?: boolean; recent?: boolean; context: string[]; unknown: string[];
}
export interface ParsedPersona { meta: PersonaMeta; body: string; ok: boolean }

/** Ścisły parser: `---` w pierwszej linii, płaskie `klucz: wartość`, jedna lista `context:` z wierszami `  - …`, `---`.
 *  Komentarz ` # …` po wartości jest wycinany (poza `name` i `perspective`). Zły układ = `ok:false` (całość to treść). */
export function parsePersona(text: string): ParsedPersona {
  const meta: PersonaMeta = { context: [], unknown: [] };
  const src = text.replace(/\r\n?/g, "\n");
  if (!src.startsWith("---\n")) return { meta, body: src, ok: true };
  const end = src.indexOf("\n---", 3);
  if (end < 0) return { meta, body: src, ok: false };
  const after = src.slice(end + 4);
  if (after && !after.startsWith("\n")) return { meta, body: src, ok: false };
  const head = src.slice(4, end);
  if (head.length > META_MAX) return { meta, body: src, ok: false };
  let inList = false;
  for (const raw of head.split("\n")) {
    if (!raw.trim() || raw.trim().startsWith("#")) continue;
    const item = /^\s+-\s+(.+?)\s*$/.exec(raw);
    if (item) { if (!inList) return { meta, body: src, ok: false }; meta.context.push(item[1]!.replace(/^["']|["']$/g, "")); continue; }
    const m = /^([A-Za-z][\w-]{0,40}):(?:\s+(.*))?$/.exec(raw);
    if (!m) return { meta, body: src, ok: false };
    const key = m[1]!;
    let value = (m[2] ?? "").trim();
    inList = false;
    if (!KNOWN_KEYS.has(key)) { if (!meta.unknown.includes(key)) meta.unknown.push(key); continue; }
    if (key !== "name" && key !== "perspective") value = value.replace(/\s+#\s.*$/, "").trim();
    value = value.replace(/^"(.*)"$/, "$1").replace(/^'(.*)'$/, "$1");
    switch (key) {
      case "context": if (value) return { meta, body: src, ok: false }; inList = true; break;
      case "vault": case "recent": meta[key] = value === "true" ? true : value === "false" ? false : undefined; break;
      default: (meta as unknown as Record<string, string>)[key] = value;
    }
  }
  return { meta, body: after.replace(/^\n/, ""), ok: true };
}

/** Plik doradcy z jedną ścieżką więcej na końcu listy `context:`; reszta tekstu (inne pola, komentarze, treść) bez zmian.
 *  Bez metryczki: nowa metryczka z samą listą. nil = metryczka bez zamknięcia. */
export function withContextPath(text: string, p: string): string | null {
  const src = text.replace(/\r\n?/g, "\n");
  const item = `  - ${p}`;
  if (!src.startsWith("---\n")) return `---\ncontext:\n${item}\n---\n` + src;
  const end = src.indexOf("\n---", 3);
  if (end < 0) return null;
  const lines = end < 4 ? [] : src.slice(4, end).split("\n");
  const at = lines.findIndex((l) => /^context:/.test(l));
  if (at < 0) lines.push("context:", item);
  else {
    let last = at;
    for (let i = at + 1; i < lines.length; i++) {
      const l = lines[i]!;
      if (/^\s+-\s+/.test(l)) { last = i; continue; }
      if (!l.trim() || l.trim().startsWith("#")) continue;
      break;
    }
    lines.splice(last + 1, 0, item);
  }
  return "---\n" + lines.map((l) => l + "\n").join("") + src.slice(end + 1);
}

/** Nowy plik doradcy to stary z jedną ścieżką (`full`) więcej na końcu listy: treść, inne pola metryczki i wcześniejsze
 *  ścieżki bez zmian. */
export function onlyPathAdded(before: ParsedPersona, afterText: string, full: string, home: string): boolean {
  const after = parsePersona(afterText);
  if (!after.ok || after.body !== before.body) return false;
  const was = before.meta.context, now = after.meta.context;
  if (now.length !== was.length + 1 || was.some((c, i) => c !== now[i])) return false;
  if (expandHome(now[now.length - 1]!, home) !== full) return false;
  const rest = (m: PersonaMeta) => JSON.stringify({ ...m, context: [] });
  return rest(after.meta) === rest(before.meta);
}

const yamlValue = (s: string) => /^[\w .,;:!?()'’&/+-]*$/.test(s) && !/^\s|\s$|: |^[-?:]/.test(s) ? s : JSON.stringify(s);
export function renderPersona(meta: { name: string; perspective: string; color: string; look: string; vault: boolean; recent: boolean; context: string[] }, body: string): string {
  const lines = ["---", `name: ${yamlValue(meta.name)}`, `perspective: ${yamlValue(meta.perspective)}`, `color: ${meta.color}`, `look: ${meta.look}`,
    `vault: ${meta.vault}`, `recent: ${meta.recent}`, "context:", ...meta.context.map((p) => `  - ${p}`), "---", ""];
  return lines.join("\n") + body.replace(/\r\n?/g, "\n").replace(/^\n+/, "") + (body.endsWith("\n") ? "" : "\n");
}

// ── gallery.json ─────────────────────────────────────────────────────────────────────────────────────────

export interface GalleryState {
  order: string[]; enabled: string[]; active: string; seals: Record<string, { prompt?: string; paths?: string[] }>; read: string[]; recent: RecentSize;
  /** Zestaw wbudowanych, który ten katalog już widział (0 = sprzed odświeżenia). */
  builtins: number;
}
const emptyGallery = (): GalleryState => ({ order: [], enabled: [], active: "glauka", seals: {}, read: [], recent: 0, builtins: 0 });
function parseGallery(text: string): GalleryState {
  const g = emptyGallery();
  let j: unknown;
  try { j = JSON.parse(text); } catch { return g; }
  if (!j || typeof j !== "object" || Array.isArray(j)) return g;
  const o = j as Record<string, unknown>;
  const ids = (v: unknown) => Array.isArray(v) ? [...new Set(v.filter((x): x is string => typeof x === "string" && ADVISOR_ID_RE.test(x) && x !== "glauka"))] : [];
  g.order = ids(o.order); g.enabled = ids(o.enabled).slice(0, ADVISOR_LIMITS.enabled); g.read = ids(o.read);
  if (typeof o.active === "string" && (o.active === "glauka" || ADVISOR_ID_RE.test(o.active))) g.active = o.active;
  if ((RECENT_SIZES as readonly number[]).includes(o.recent as number)) g.recent = o.recent as RecentSize;
  if (Number.isSafeInteger(o.builtins) && (o.builtins as number) > 0) g.builtins = o.builtins as number;
  if (o.seals && typeof o.seals === "object" && !Array.isArray(o.seals)) {
    for (const [k, v] of Object.entries(o.seals as Record<string, unknown>)) {
      if (!ADVISOR_ID_RE.test(k) || !v || typeof v !== "object") continue;
      const s = v as Record<string, unknown>;
      g.seals[k] = { ...(typeof s.prompt === "string" && /^[0-9a-f]{64}$/.test(s.prompt) ? { prompt: s.prompt } : {}),
        ...(Array.isArray(s.paths) ? { paths: s.paths.filter((x): x is string => typeof x === "string" && x.length <= PATH_MAX).slice(0, 64) } : {}) };
    }
  }
  return g;
}

// ── magazyn ──────────────────────────────────────────────────────────────────────────────────────────────

export interface AdvisorStoreOptions { dir: string; home?: string; now?: () => number }
/** Doradca gotowy do opinii: prompt (bez komentarzy) i źródła. */
export interface AdvisorForAsk { advisor: Advisor; promptText: string }

const VERSION_RE = /^(\d{13})(?:-(\d{1,3}))?-advisor\.([a-z0-9][a-z0-9_-]{0,40})$/;

export function expandHome(p: string, home: string): string {
  const t = p.trim();
  if (t === "~") return home;
  if (t.startsWith("~/")) return join(home, t.slice(2));
  return isAbsolute(t) ? resolve(t) : resolve(home, t);
}

export class AdvisorStore {
  readonly dir: string;
  private readonly home: string;
  private readonly now: () => number;
  private chain: Promise<unknown> = Promise.resolve();
  private seq = 0;
  private seeded = false;

  constructor(opts: AdvisorStoreOptions) { this.dir = opts.dir; this.home = opts.home ?? homedir(); this.now = opts.now ?? Date.now; }

  private charDir(id: string): string { return join(this.dir, "characters", id); }
  personaPath(id: string): string { return join(this.charDir(id), "persona.md"); }
  private galleryPath(): string { return join(this.dir, "gallery.json"); }

  private serial<T>(fn: () => Promise<T>): Promise<T> {
    const next = this.chain.then(fn, fn);
    this.chain = next.catch(() => undefined);
    return next;
  }

  async readGallery(): Promise<GalleryState> {
    const f = await readLayerFile(this.galleryPath(), 64 * 1024);
    return f.ok ? parseGallery(f.text) : emptyGallery();
  }
  private writeGallery(g: GalleryState): Promise<void> {
    return this.writeAtomic(this.galleryPath(), JSON.stringify({ v: 1, ...g }, null, 2) + "\n");
  }

  /** Katalogi i wbudowani doradcy (tylko brakujący, z pieczęcią). Pierwszy zasiew na pustym katalogu (bez śladu galerii
   *  w `gallery.json` i bez doradców innych niż wbudowani) włącza wszystkich wbudowanych w kolejności tablicy. Katalog sprzed bieżącego zestawu: nietknięty
   *  plik poprzedniego wbudowanego dostaje nową treść przez `writePersona` (stara do `versions/`), raz; włączeni i kolejność
   *  zostają. Doradca, którego nie ma już w zestawie, zostaje na dysku jako własny. */
  private async ensure(): Promise<void> {
    await this.dirSafe(this.dir);
    await this.dirSafe(join(this.dir, "characters"));
    await this.dirSafe(join(this.dir, "versions"));
    if (this.seeded) return;
    const gf = await readLayerFile(this.galleryPath(), 64 * 1024);
    const missing = !gf.ok && gf.reason === "missing";
    const g = gf.ok ? parseGallery(gf.text) : emptyGallery();
    // Pusty = bez doradców na dysku i bez śladu galerii (sam `recent` albo `active` mogły trafić do pliku przed pierwszym `list`).
    const blank = missing || (gf.ok && g.builtins === 0 && g.enabled.length === 0 && g.order.length === 0 && Object.keys(g.seals).length === 0);
    const fresh = blank && (await this.ids()).every((id) => BUILTIN_IDS.has(id));
    let changed = false;
    for (const b of BUILTIN_ADVISORS) {
      try { await lstat(this.charDir(b.id)); continue; } catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT") continue; }
      await this.dirSafe(this.charDir(b.id));
      const text = builtinPersona(b);
      await this.writeAtomic(this.personaPath(b.id), text);
      g.seals[b.id] = { prompt: sha256(layerContent(parsePersona(text).body)), paths: [] };
      changed = true;
    }
    // Nieczytelny `gallery.json` zostaje nietknięty: bez znacznika zestawu nie wiadomo, czy odświeżenie już było.
    if (g.builtins < BUILTINS_VERSION && (gf.ok || missing)) {
      if (!fresh) {
        for (const b of BUILTIN_ADVISORS) {
          const was = PREVIOUS_BUILTIN_FILES[b.id];
          if (!was) continue;
          const f = await readLayerFile(this.personaPath(b.id), CHARACTER_MAX + META_MAX);
          if (!f.ok || !was.includes(sha256(f.text))) continue;
          const text = builtinPersona(b);
          await this.writePersona(b.id, text);
          g.seals[b.id] = { prompt: sha256(layerContent(parsePersona(text).body)), paths: g.seals[b.id]?.paths ?? [] };
        }
      }
      g.builtins = BUILTINS_VERSION;
      changed = true;
    }
    if (fresh) {
      const ids = BUILTIN_ADVISORS.map((b) => b.id).slice(0, ADVISOR_LIMITS.enabled);
      g.enabled = [...ids]; g.order = [...ids];
    }
    if (changed) await this.writeGallery(g);
    this.seeded = true;
  }

  private async ids(): Promise<string[]> {
    let names: string[] = [];
    try { names = await readdir(join(this.dir, "characters")); } catch { return []; }
    const out: string[] = [];
    // Wbudowani w kolejności tablicy, po nich własni alfabetycznie.
    const rank = (n: string) => { const i = BUILTIN_ADVISORS.findIndex((b) => b.id === n); return i < 0 ? BUILTIN_ADVISORS.length : i; };
    for (const n of names.sort().sort((a, b) => rank(a) - rank(b))) {
      if (n === "glauka" || !ADVISOR_ID_RE.test(n)) continue;
      try { const st = await lstat(this.charDir(n)); if (st.isDirectory()) out.push(n); } catch { /* znikł */ }
    }
    return out;
  }

  private async pathKind(full: string): Promise<AdvisorPath["kind"]> {
    try { const st = await lstat(full); return st.isDirectory() ? "dir" : st.isFile() ? "file" : "denied"; } catch { return "missing"; }
  }

  private async lookOf(id: string, ref: string | undefined): Promise<AdvisorLook> {
    const sheet = join(this.charDir(id), "look", "sheet.webp");
    const card = join(this.charDir(id), "look", "card.png");
    const isFile = async (p: string) => { try { return (await lstat(p)).isFile(); } catch { return false; } };
    if (await isFile(sheet)) return { kind: "file", sheetPath: sheet, ...(await isFile(card) ? { cardPath: card } : {}) };
    if (ref && /^pet:[a-z0-9][a-z0-9_-]{0,40}$/.test(ref)) return { kind: "pet", ref: ref.slice(4) };
    if (ref && BUILTIN_IDS.has(ref)) return { kind: "builtin", ref };
    return { kind: "initials" };
  }

  private async build(id: string, g: GalleryState): Promise<{ advisor: Advisor; promptText: string }> {
    const path = this.personaPath(id);
    const f = await readLayerFile(path, CHARACTER_MAX + META_MAX);
    const parsed = f.ok ? parsePersona(f.text) : null;
    const meta = parsed?.meta ?? { context: [], unknown: [] };
    const body = parsed?.body ?? "";
    const promptText = layerContent(body);
    const broken = !f.ok || !parsed!.ok || Buffer.byteLength(body) > CHARACTER_MAX || !promptText;
    const seal = g.seals[id];
    const sealed = new Set(seal?.paths ?? []);
    const unread = !broken && !seal?.prompt && !g.read.includes(id);
    const changedOutside = !broken && !!seal?.prompt && sha256(promptText) !== seal.prompt;
    const paths: AdvisorPath[] = [];
    for (const p of meta.context.slice(0, ADVISOR_LIMITS.paths)) {
      const full = expandHome(p, this.home);
      paths.push({ path: full, kind: await this.pathKind(full), confirmed: sealed.has(full) });
    }
    const pathsPaused = paths.some((p) => !p.confirmed) || meta.context.length > ADVISOR_LIMITS.paths;
    const state: AdvisorState = broken ? "broken" : unread ? "paused-unread" : changedOutside ? "paused-changed" : pathsPaused ? "paused-paths" : "ready";
    const builtin = BUILTIN_ADVISORS.find((b) => b.id === id);
    const color = (ADVISOR_COLORS as readonly string[]).includes(meta.color ?? "") ? meta.color as AdvisorColor : builtin?.color ?? "stone";
    const enabledIdx = this.enabledOrder(g).indexOf(id);
    const advisor: Advisor = {
      id, name: (meta.name?.trim() || builtin?.name || id).slice(0, NAME_MAX), perspective: (meta.perspective?.trim() ?? builtin?.perspective ?? "").slice(0, PERSPECTIVE_MAX),
      color, kind: builtin ? "builtin" : "custom", enabled: enabledIdx >= 0, order: enabledIdx >= 0 ? enabledIdx + 1 : null,
      look: await this.lookOf(id, meta.look),
      prompt: { text: f.ok ? body : "", bytes: Buffer.byteLength(body), max: CHARACTER_MAX, path, fallback: broken, changedOutside, unread },
      sources: { vault: meta.vault ?? builtin?.vault ?? true, recent: meta.recent ?? builtin?.recent ?? false, paths },
      unknownFields: meta.unknown, state,
    };
    return { advisor, promptText };
  }

  /** Włączeni w kolejności bębna: najpierw według `order`, potem reszta `enabled`. */
  private enabledOrder(g: GalleryState): string[] {
    const on = new Set(g.enabled);
    return [...g.order.filter((id) => on.has(id)), ...g.enabled.filter((id) => !g.order.includes(id))].slice(0, ADVISOR_LIMITS.enabled);
  }

  private async host(): Promise<Advisor> {
    const path = join(this.dir, "characters", "glauka", "persona.md");
    const f = await readLayerFile(path, CHARACTER_MAX);
    return { id: "glauka", name: "Glauka", perspective: "Writes prompts in your style and sends them after your click.", color: "copper", kind: "host",
      enabled: true, order: 0, look: { kind: "builtin", ref: "glauka" },
      prompt: { text: f.ok ? f.text : "", bytes: f.bytes, max: CHARACTER_MAX, path, fallback: !f.ok, changedOutside: false, unread: false },
      sources: { vault: false, recent: false, paths: [] }, unknownFields: [], state: "ready" };
  }

  async list(): Promise<{ advisors: Advisor[]; active: string; dir: string; limits: typeof ADVISOR_LIMITS; recent: RecentSize }> {
    await this.serial(() => this.ensure());
    const g = await this.readGallery();
    const out: Advisor[] = [await this.host()];
    for (const id of await this.ids()) out.push((await this.build(id, g)).advisor);
    const enabled = out.slice(1).filter((a) => a.enabled).sort((a, b) => (a.order ?? 0) - (b.order ?? 0));
    const rest = out.slice(1).filter((a) => !a.enabled);
    const active = g.active !== "glauka" && enabled.some((a) => a.id === g.active && a.state === "ready") ? g.active : "glauka";
    return { advisors: [out[0]!, ...enabled, ...rest], active, dir: this.dir, limits: ADVISOR_LIMITS, recent: g.recent };
  }

  async get(id: string): Promise<AdvisorForAsk> {
    if (id === "glauka") throw new AdvisorError(400, "bad-id");
    if (!ADVISOR_ID_RE.test(id)) throw new AdvisorError(400, "bad-id");
    await this.serial(() => this.ensure());
    if (!(await this.ids()).includes(id)) throw new AdvisorError(404, "no-advisor");
    return this.build(id, await this.readGallery());
  }

  /** `save`: bez `id` tworzy (id z nazwy), z `id` nadpisuje. Ścieżki z okna są od razu potwierdzone, prompt zapieczętowany. */
  save(raw: Record<string, unknown>): Promise<Advisor> {
    const name = typeof raw.name === "string" ? raw.name.trim() : "";
    if (!name || name.length > NAME_MAX || hasControlChars(name)) return Promise.reject(new AdvisorError(400, "bad-name"));
    const perspective = raw.perspective === undefined ? "" : typeof raw.perspective === "string" ? raw.perspective.trim() : null;
    if (perspective === null || perspective.length > PERSPECTIVE_MAX || hasControlChars(perspective) || /\n/.test(perspective)) return Promise.reject(new AdvisorError(400, "bad-field"));
    const color = raw.color === undefined ? "stone" : raw.color;
    if (typeof color !== "string" || !(ADVISOR_COLORS as readonly string[]).includes(color)) return Promise.reject(new AdvisorError(400, "bad-field"));
    const lookRaw = raw.look === undefined || raw.look === null ? "" : typeof raw.look === "string" ? raw.look
      : typeof raw.look === "object" && !Array.isArray(raw.look) ? lookRef(raw.look as Record<string, unknown>) : null;
    if (lookRaw === null || (lookRaw !== "" && !BUILTIN_IDS.has(lookRaw) && !/^pet:[a-z0-9][a-z0-9_-]{0,40}$/.test(lookRaw))) return Promise.reject(new AdvisorError(400, "bad-field"));
    if (typeof raw.prompt !== "string") return Promise.reject(new AdvisorError(400, "bad-field"));
    const prompt = raw.prompt.replace(/\r\n?/g, "\n");
    if (Buffer.byteLength(prompt) > CHARACTER_MAX) return Promise.reject(new AdvisorError(400, "too-large"));
    if (hasControlChars(prompt) || /^---\s*$/m.test(prompt.split("\n", 1)[0] ?? "") || !layerContent(prompt)) return Promise.reject(new AdvisorError(400, "bad-field"));
    for (const k of ["vault", "recent"] as const) if (raw[k] !== undefined && typeof raw[k] !== "boolean") return Promise.reject(new AdvisorError(400, "bad-field"));
    const pathsIn = raw.paths === undefined ? [] : raw.paths;
    if (!Array.isArray(pathsIn)) return Promise.reject(new AdvisorError(400, "bad-field"));
    if (pathsIn.length > ADVISOR_LIMITS.paths) return Promise.reject(new AdvisorError(400, "too-many-paths"));
    if (pathsIn.some((p) => typeof p !== "string" || !p.trim() || p.length > PATH_MAX || hasControlChars(p) || /\n/.test(p))) return Promise.reject(new AdvisorError(400, "bad-field"));
    const paths = [...new Set((pathsIn as string[]).map((p) => p.trim()))];
    const id = raw.id;
    if (id !== undefined && (typeof id !== "string" || !ADVISOR_ID_RE.test(id))) return Promise.reject(new AdvisorError(400, "bad-id"));
    if (id === "glauka") return Promise.reject(new AdvisorError(400, "protected"));
    return this.serial(async () => {
      await this.ensure();
      const existing = await this.ids();
      let target = id as string | undefined;
      if (target === undefined) {
        if (existing.length >= ADVISOR_LIMITS.gallery) throw new AdvisorError(409, "gallery-limit");
        target = await this.freeId(slug(name) || "agent", existing);
        await this.dirSafe(this.charDir(target));
      } else if (!existing.includes(target)) throw new AdvisorError(404, "no-advisor");
      const g = await this.readGallery();
      const old = await this.build(target, g);
      const text = renderPersona({ name, perspective, color, look: lookRaw, vault: raw.vault !== undefined ? raw.vault as boolean : old.advisor.sources.vault,
        recent: raw.recent !== undefined ? raw.recent as boolean : old.advisor.sources.recent, context: paths }, prompt);
      await this.writePersona(target, text);
      g.seals[target] = { prompt: sha256(layerContent(prompt)), paths: paths.map((p) => expandHome(p, this.home)) };
      if (!g.read.includes(target)) g.read.push(target);
      await this.writeGallery(g);
      return (await this.build(target, g)).advisor;
    });
  }

  /** „Add folder…” z okna Set Up: jedna ścieżka dopisana do bieżącego pliku doradcy i przyjęta. Pieczęć promptu i inne
   *  ścieżki zostają, jakie były: niepotwierdzona ścieżka albo prompt zmieniony poza galerią dalej czekają na własną zgodę.
   *  Kolejność: najpierw plik, potem pieczęć (przerwany zapis zostawia ścieżkę nieprzyjętą, nigdy przyjętą bez pliku). */
  addPath(id: unknown, raw: unknown): Promise<Advisor> {
    if (typeof raw !== "string") return Promise.reject(new AdvisorError(400, "bad-field"));
    const p = raw.trim();
    if (!p || p.length > PATH_MAX || hasControlChars(p) || /\n/.test(p) || /^["']|["']$/.test(p)) return Promise.reject(new AdvisorError(400, "bad-field"));
    return this.serial(async () => {
      const a = await this.mustGet(id);
      if (a.advisor.prompt.fallback) throw new AdvisorError(409, "layer-unreadable");
      const full = expandHome(p, this.home);
      const f = await readLayerFile(this.personaPath(a.advisor.id), CHARACTER_MAX + META_MAX);
      if (!f.ok) throw new AdvisorError(409, "layer-unreadable");
      const before = parsePersona(f.text);
      if (!before.ok) throw new AdvisorError(409, "layer-unreadable");
      if (!before.meta.context.some((c) => expandHome(c, this.home) === full)) {
        if (before.meta.context.length >= ADVISOR_LIMITS.paths) throw new AdvisorError(409, "too-many-paths");
        const text = withContextPath(f.text, p);
        if (text === null || !onlyPathAdded(before, text, full, this.home)) throw new AdvisorError(409, "layer-unreadable");
        await this.writePersona(a.advisor.id, text);
      }
      const g = await this.readGallery();
      const seal = g.seals[a.advisor.id] ?? {};
      seal.paths = [...new Set([...(seal.paths ?? []), full])];
      g.seals[a.advisor.id] = seal;
      await this.writeGallery(g);
      return (await this.build(a.advisor.id, g)).advisor;
    });
  }

  /** Poprzednia treść do `versions/`, nowa atomowo. */
  private async writePersona(id: string, text: string): Promise<void> {
    const prev = await readLayerFile(this.personaPath(id), CHARACTER_MAX + META_MAX);
    if (prev.ok && prev.text === text) return;
    if (prev.ok) await this.writeAtomic(await this.versionPath(id), prev.text);
    await this.writeAtomic(this.personaPath(id), text);
    await this.prune(id);
  }

  enable(id: unknown, on: unknown): Promise<void> {
    if (typeof on !== "boolean") return Promise.reject(new AdvisorError(400, "bad-field"));
    return this.serial(async () => {
      const a = await this.mustGet(id);
      const g = await this.readGallery();
      if (on) {
        if (a.advisor.state !== "ready") throw new AdvisorError(409, "advisor-paused");
        if (!g.enabled.includes(a.advisor.id)) {
          if (this.enabledOrder(g).length >= ADVISOR_LIMITS.enabled) throw new AdvisorError(409, "enabled-limit");
          g.enabled.push(a.advisor.id);
          g.order = [...g.order.filter((x) => x !== a.advisor.id), a.advisor.id];
        }
      } else {
        g.enabled = g.enabled.filter((x) => x !== a.advisor.id);
        g.order = g.order.filter((x) => x !== a.advisor.id);
        if (g.active === a.advisor.id) g.active = "glauka";
      }
      await this.writeGallery(g);
    });
  }

  order(ids: unknown): Promise<void> {
    if (!Array.isArray(ids) || ids.length > ADVISOR_LIMITS.enabled || ids.some((x) => typeof x !== "string" || !ADVISOR_ID_RE.test(x))) return Promise.reject(new AdvisorError(400, "bad-field"));
    return this.serial(async () => {
      const g = await this.readGallery();
      const on = new Set(g.enabled);
      if (ids.some((x) => !on.has(x as string)) || new Set(ids).size !== ids.length) throw new AdvisorError(400, "bad-field");
      g.order = [...(ids as string[]), ...g.order.filter((x) => !ids.includes(x))];
      await this.writeGallery(g);
    });
  }

  select(id: unknown): Promise<string> {
    if (typeof id !== "string") return Promise.reject(new AdvisorError(400, "bad-id"));
    return this.serial(async () => {
      const g = await this.readGallery();
      if (id === "glauka") { g.active = "glauka"; await this.writeGallery(g); return "glauka"; }
      const a = await this.mustGet(id);
      if (!a.advisor.enabled) throw new AdvisorError(409, "advisor-off");
      if (a.advisor.state !== "ready") throw new AdvisorError(409, "advisor-paused");
      g.active = id; await this.writeGallery(g);
      return id;
    });
  }

  /** „Keep it” (prompt), przyjęcie ścieżek z pliku (paths), prompt z importu przeczytany (read). */
  confirm(id: unknown, what: unknown): Promise<Advisor> {
    if (what !== "prompt" && what !== "paths" && what !== "read") return Promise.reject(new AdvisorError(400, "bad-field"));
    return this.serial(async () => {
      const a = await this.mustGet(id);
      if (a.advisor.prompt.fallback) throw new AdvisorError(409, "layer-unreadable");
      const g = await this.readGallery();
      const seal = g.seals[a.advisor.id] ?? {};
      if (what === "prompt" || what === "read") {
        seal.prompt = sha256(a.promptText);
        if (!g.read.includes(a.advisor.id)) g.read.push(a.advisor.id);
      }
      if (what === "paths") seal.paths = a.advisor.sources.paths.map((p) => p.path);
      g.seals[a.advisor.id] = seal;
      await this.writeGallery(g);
      return (await this.build(a.advisor.id, g)).advisor;
    });
  }

  duplicate(id: unknown): Promise<Advisor> {
    return this.serial(async () => {
      const a = await this.mustGet(id);
      if (a.advisor.prompt.fallback) throw new AdvisorError(409, "layer-unreadable");
      const existing = await this.ids();
      if (existing.length >= ADVISOR_LIMITS.gallery) throw new AdvisorError(409, "gallery-limit");
      const target = await this.freeId(`${a.advisor.id.slice(0, 35)}-copy`, existing);
      await this.dirSafe(this.charDir(target));
      const src = await readLayerFile(this.personaPath(a.advisor.id), CHARACTER_MAX + META_MAX);
      if (!src.ok) throw new AdvisorError(409, "layer-unreadable");
      const p = parsePersona(src.text);
      const name = `${a.advisor.name.slice(0, NAME_MAX - 5)} copy`;
      const text = renderPersona({ name, perspective: a.advisor.perspective, color: a.advisor.color, look: p.meta.look && (BUILTIN_IDS.has(p.meta.look) || p.meta.look.startsWith("pet:")) ? p.meta.look : "",
        vault: a.advisor.sources.vault, recent: a.advisor.sources.recent, context: p.meta.context.slice(0, ADVISOR_LIMITS.paths) }, p.body);
      await this.writeAtomic(this.personaPath(target), text);
      const g = await this.readGallery();
      // Kopia dziedziczy tylko to, co oryginał miał potwierdzone.
      g.seals[target] = { prompt: sha256(layerContent(p.body)), paths: a.advisor.sources.paths.filter((x) => x.confirmed).map((x) => x.path) };
      if (a.advisor.state === "paused-changed" || a.advisor.state === "paused-unread") delete g.seals[target]!.prompt;
      else g.read.push(target);
      await this.writeGallery(g);
      return (await this.build(target, g)).advisor;
    });
  }

  remove(id: unknown): Promise<void> {
    return this.serial(async () => {
      const a = await this.mustGet(id);
      if (a.advisor.kind !== "custom") throw new AdvisorError(400, "protected");
      const trash = join(this.dir, "characters", ".trash");
      await this.dirSafe(trash);
      try { await rename(this.charDir(a.advisor.id), join(trash, `${a.advisor.id}-${this.now()}`)); } catch { throw new AdvisorError(500, "write-failed"); }
      const g = await this.readGallery();
      g.enabled = g.enabled.filter((x) => x !== a.advisor.id); g.order = g.order.filter((x) => x !== a.advisor.id);
      g.read = g.read.filter((x) => x !== a.advisor.id); delete g.seals[a.advisor.id];
      if (g.active === a.advisor.id) g.active = "glauka";
      await this.writeGallery(g);
    });
  }

  async versions(id: unknown): Promise<AdvisorVersionView[]> {
    if (typeof id !== "string" || !ADVISOR_ID_RE.test(id) || id === "glauka") throw new AdvisorError(400, "bad-id");
    let names: string[];
    try { names = await readdir(join(this.dir, "versions")); } catch { return []; }
    const out: AdvisorVersionView[] = [];
    for (const n of names) {
      if (!n.endsWith(".md")) continue;
      const m = VERSION_RE.exec(n.slice(0, -3));
      if (!m || m[3] !== id) continue;
      try { const st = await lstat(join(this.dir, "versions", n)); if (st.isFile()) out.push({ id: n.slice(0, -3), advisorId: id, at: Number(m[1]), bytes: st.size }); } catch { /* znikła */ }
    }
    return out.sort((a, b) => b.at - a.at || (b.id < a.id ? -1 : 1));
  }

  restore(id: unknown, version: unknown): Promise<Advisor> {
    if (typeof version !== "string") return Promise.reject(new AdvisorError(400, "bad-version"));
    const m = VERSION_RE.exec(version);
    if (!m || m[3] !== id) return Promise.reject(new AdvisorError(400, "bad-version"));
    return this.serial(async () => {
      const a = await this.mustGet(id);
      const f = await readLayerFile(join(this.dir, "versions", `${version}.md`), CHARACTER_MAX + META_MAX);
      if (!f.ok) throw new AdvisorError(404, "no-version");
      const p = parsePersona(f.text);
      if (!p.ok || !layerContent(p.body)) throw new AdvisorError(422, "bad-version-file");
      await this.writePersona(a.advisor.id, f.text);
      const g = await this.readGallery();
      g.seals[a.advisor.id] = { prompt: sha256(layerContent(p.body)), paths: p.meta.context.slice(0, ADVISOR_LIMITS.paths).map((x) => expandHome(x, this.home)) };
      if (!g.read.includes(a.advisor.id)) g.read.push(a.advisor.id);
      await this.writeGallery(g);
      return (await this.build(a.advisor.id, g)).advisor;
    });
  }

  /** Okno Recent (`gallery.json.recent`); trasę `/api/glauka/recent` dokłada pakiet 2B. */
  setRecent(n: unknown): Promise<RecentSize> {
    if (!(RECENT_SIZES as readonly unknown[]).includes(n)) return Promise.reject(new AdvisorError(400, "bad-field"));
    return this.serial(async () => { const g = await this.readGallery(); g.recent = n as RecentSize; await this.writeGallery(g); return g.recent; });
  }

  private async mustGet(id: unknown): Promise<AdvisorForAsk> {
    if (typeof id !== "string" || !ADVISOR_ID_RE.test(id)) throw new AdvisorError(400, "bad-id");
    if (id === "glauka") throw new AdvisorError(400, "protected");
    await this.ensure();
    if (!(await this.ids()).includes(id)) throw new AdvisorError(404, "no-advisor");
    return this.build(id, await this.readGallery());
  }

  private async freeId(base: string, existing: string[]): Promise<string> {
    const taken = new Set([...existing, "glauka", ".trash"]);
    for (let i = 1; i < 1000; i++) {
      const id = i === 1 ? base : `${base.slice(0, 37)}-${i}`;
      if (taken.has(id)) continue;
      try { await lstat(this.charDir(id)); } catch { return id; }
    }
    throw new AdvisorError(409, "gallery-limit");
  }

  private async versionPath(id: string): Promise<string> {
    const ts = String(this.now()).padStart(13, "0");
    for (let i = 0; i < 1000; i++) {
      const p = join(this.dir, "versions", `${i === 0 ? ts : `${ts}-${i}`}-advisor.${id}.md`);
      try { await lstat(p); } catch { return p; }
    }
    throw new AdvisorError(500, "write-failed");
  }

  private async prune(id: string): Promise<void> {
    const all = await this.versions(id);
    for (const v of all.slice(VERSIONS_PER_ADVISOR)) await unlink(join(this.dir, "versions", `${v.id}.md`)).catch(() => undefined);
  }

  private async dirSafe(d: string): Promise<void> {
    try { await mkdir(d, { mode: 0o700 }); } catch (e) { if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw new AdvisorError(500, "write-failed"); }
    let st;
    try { st = await lstat(d); } catch { throw new AdvisorError(500, "write-failed"); }
    if (!st.isDirectory()) throw new AdvisorError(500, "write-failed");
    if ((st.mode & 0o777) !== 0o700) { try { await chmod(d, 0o700); } catch { throw new AdvisorError(500, "write-failed"); } }
  }

  private async writeAtomic(path: string, text: string): Promise<void> {
    const tmp = join(dirname(path), `.tmp-${process.pid}-${++this.seq}-${randomBytes(4).toString("hex")}`);
    let fd: FileHandle | null = null;
    try {
      fd = await open(tmp, OPEN_FLAGS_W, 0o600);
      await fd.writeFile(text, "utf8");
      await fd.close(); fd = null;
      await rename(tmp, path);
    } catch {
      if (fd) await fd.close().catch(() => undefined);
      await unlink(tmp).catch(() => undefined);
      throw new AdvisorError(500, "write-failed");
    }
  }
}

function builtinPersona(b: BuiltinAdvisor): string {
  return renderPersona({ name: b.name, perspective: b.perspective, color: b.color, look: b.id, vault: b.vault, recent: b.recent, context: [] }, b.prompt);
}

function lookRef(o: Record<string, unknown>): string | null {
  if (o.kind === "initials") return "";
  if (o.kind === "builtin" && typeof o.ref === "string") return o.ref;
  if (o.kind === "pet" && typeof o.ref === "string") return `pet:${o.ref}`;
  if (o.kind === "file") return "";
  return null;
}

export function slug(name: string): string {
  return name.normalize("NFKD").replace(/[̀-ͯ]/g, "").replace(/ł/g, "l").replace(/Ł/g, "l").toLowerCase()
    .replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 40).replace(/-+$/, "");
}
