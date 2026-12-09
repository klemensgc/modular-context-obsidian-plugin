/** GLAUKA-AUTOPILOT etap 1 (projekt §7, §13): prompt Glauki w plikach i licznik wywołań modelu.
 *
 *  Katalog autopilota = `<dirname(journalDir)>/autopilot` (`~/.modular-context/autopilot`, przy MC_DOCK_DIR
 *  `<MC_DOCK_DIR>/autopilot`). Katalogi 0700, pliki 0600. Przy pierwszym użyciu zakłada:
 *  `characters/glauka/persona.md`, `style/style.md` (startery: same komentarze = pusta warstwa),
 *  `rules/rules.en.md` (kopia warstwy 1 z kodu, nadpisywana za każdym razem), `README.md`. Poza `rules/`
 *  niczego nie nadpisuje.
 *
 *  Warstwy 2 (character, ≤ 8 KB) i 3 (style, ≤ 16 KB) są czytane przy każdym wywołaniu: tylko zwykły plik
 *  (lstat + O_NOFOLLOW + porównanie dev/ino, jak `captures.ts`), UTF-8, bez znaków sterujących poza \n i \t.
 *  Każdy błąd = wbudowany zapas (pusta warstwa) i `fallback: true`. Komentarze HTML są wycinane — starter nie
 *  zmienia promptu. Zapis atomowy (tmp + rename); poprzednia treść do `versions/<ts>-<layer>.md`, najwyżej 50.
 *
 *  `calls.json` (v2): kubełki godzinowe z kategoriami (`talk`, `draft`, `advisor`, `vault`, `card`, `light`, `brief`), suma
 *  7 dni i liczniki sesji na dobę. Zwiększany wyłącznie przez `reserveCall()`: rozmowa, szkic, doradca i notatki
 *  (`Commander`) oraz czytanie agentów (`AgentJudge`). Limit godziny 60 dzieli się na dwie pule: samoczynne czytanie agentów
 *  najwyżej 30, więc rozmowa, szkice, doradcy, notatki i czytanie na żądanie człowieka mają zawsze co najmniej 30 (i całe 60,
 *  gdy czytanie stoi). Samoczynne czytanie w godzinie liczy osobne pole `auto` (kubełki godzinowe), bo kategorie `card`
 *  i `light` obejmują też czytanie na żądanie. Budżet dnia 800 (od godziny 5 rano, czas lokalny) jest wspólny, ale samoczynne
 *  czytanie staje przy 80% (640), więc rozmowie zostaje rezerwa. Jedna sesja najwyżej 15% budżetu (120) na czytanie. Odmowa =
 *  429 `calls-limit` z godziną wznowienia, proces `claude` nie startuje. Plik v1 (kubełek = liczba) czytany jako `talk`. Licznik w pamięci procesu łączy się z plikiem (max na
 *  kubełek i kategorię), więc uszkodzony albo podmieniony `calls.json` nie otwiera limitu w trakcie pracy usługi.
 *
 *  `seals.json`: sha256 treści warstw 2 i 3 zapisanej przez biurko (`save`, `restore`, `accept`). Plik różny od pieczęci
 *  = `changedOutside`. Pieczęć leży na tym samym dysku co warstwy: to wykrywanie zmiany, nie granica bezpieczeństwa.
 *  Bez wywołań *Sync (reguła demona); zapisy idą przez jedną kolejkę obietnic, więc równoległe żądania się nie mieszają. */
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, readdir, rename, unlink, type FileHandle } from "node:fs/promises";
import { createHash, randomBytes } from "node:crypto";
import { dirname, join } from "node:path";

export const CHARACTER_MAX = 8 * 1024;
export const STYLE_MAX = 16 * 1024;
export const VERSIONS_MAX = 50;
/** Twardy limit wywołań modelu na godzinę (wszystkie kategorie razem). */
export const CALLS_HARD_HOUR = 60;
/** Budżet dnia (od godziny 5 rano, czas lokalny), wszystkie kategorie razem. */
export const CALLS_HARD_DAY = 800;
/** Samoczynne czytanie agentów w godzinie: najwyżej połowa limitu godziny. */
export const CALLS_AUTO_READ_HOUR = Math.floor(CALLS_HARD_HOUR / 2);
/** Gwarantowana pula godziny dla rozmowy, szkiców, doradców, notatek i czytania na żądanie: samoczynne czytanie jej nie zajmie. */
export const CALLS_ON_DEMAND_RESERVE = CALLS_HARD_HOUR - CALLS_AUTO_READ_HOUR;
/** Samoczynne czytanie staje przy 80% budżetu dnia; reszta zostaje dla rozmowy. */
export const CALLS_AUTO_READ_DAY = Math.floor(CALLS_HARD_DAY * 0.8);
/** Jedna sesja zużywa na czytanie najwyżej 15% budżetu dnia. */
export const CALLS_SESSION_DAY = Math.floor(CALLS_HARD_DAY * 0.15);
/** Godzina lokalna, od której liczy się doba budżetu. */
export const CALLS_DAY_START_HOUR = 5;
/** Dawna nazwa (widok licznika): limit godzinowy. */
export const CALLS_HOUR_LIMIT = CALLS_HARD_HOUR;
/** Kategorie wywołań w `calls.json` v2. `card` i `light` to czytanie agentów. */
export const CALL_CATEGORIES = ["talk", "draft", "advisor", "vault", "card", "light", "brief"] as const;
export type CallCategory = typeof CALL_CATEGORIES[number];
const CATEGORY_SET: ReadonlySet<string> = new Set<string>(CALL_CATEGORIES);
/** Czytanie agentów: tylko te kategorie liczą się do limitu sesji. */
const READ_CATEGORIES: ReadonlySet<CallCategory> = new Set<CallCategory>(["card", "light"]);
/** Identyfikator sesji w liczniku: ten sam kształt co identyfikator karty (`w_` + 8 hex). */
const SESSION_KEY_RE = /^w_[0-9a-f]{8}$/;
const SESSIONS_MAX = 500;
const RULES_MAX = 64 * 1024;
const HOUR = 3_600_000;
const WEEK = 7 * 24 * HOUR;
const OPEN_FLAGS = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);
const WRITE_FLAGS = fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL | (fsConstants.O_NOFOLLOW ?? 0);

export type GlaukaEditableLayer = "character" | "style";
export type GlaukaLayerId = "rules" | GlaukaEditableLayer;
export interface GlaukaLayerView { id: GlaukaLayerId; editable: boolean; text: string; path?: string; bytes: number; max: number; fallback: boolean; changedOutside?: boolean }
export interface GlaukaVersionView { id: string; layer: GlaukaEditableLayer; at: number; bytes: number }
export interface GlaukaCallsView {
  hour: number; limit: number; week: number; day: number; dayLimit: number;
  /** Wywołania dnia (od 05:00) według kategorii; kategoria bez wywołań = 0. */
  categories: Record<CallCategory, number>;
  /** Samoczynne czytanie agentów stoi (limit godziny albo budżet dnia) do `readingResumesAt`; null = czyta. */
  readingBlocked: "hour" | "day" | null;
  readingResumesAt: number | null;
  /** Godzina, od której liczy się doba (`dayStartsAt` ≤ teraz). */
  dayStartsAt: number;
}
/** Rezerwacja wywołania: kategoria, sesja (identyfikator karty) i czy to wywołanie na żądanie człowieka. */
export interface CallReservation { category?: CallCategory; session?: string; onDemand?: boolean }
type Buckets = Record<string, Partial<Record<CallCategory, number>>>;
/** Samoczynne czytanie według kubełka godzinowego. */
type AutoCounts = Record<string, number>;
type SessionCounts = Record<string, number>;
/** Warstwy do promptu: tekst po wycięciu komentarzy (pusty = brak sekcji). */
export interface GlaukaPromptLayers { character: string; style: string; fallback: { character: boolean; style: boolean }; changedOutside: { character: boolean; style: boolean } }

export class GlaukaFilesError extends Error {
  /** `text`: zdanie dla człowieka (429 `calls-limit`); `until`: koniec kubełka, po którym limit puszcza; `scope`: który
   *  limit zadziałał (`hour`, `day`, `session`). */
  constructor(readonly status: number, readonly code: string, readonly text?: string, readonly until?: number,
    readonly scope?: "hour" | "day" | "session") { super(code); }
}

const VERSION_RE = /^(\d{13})(?:-(\d{1,3}))?-(character|style)$/;
const REL: Record<GlaukaEditableLayer, string> = { character: "characters/glauka/persona.md", style: "style/style.md" };
const MAX: Record<GlaukaEditableLayer, number> = { character: CHARACTER_MAX, style: STYLE_MAX };
export function sha256(text: string): string { return createHash("sha256").update(text, "utf8").digest("hex"); }
const SHA_RE = /^[0-9a-f]{64}$/;
/** Godzina lokalna `HH:MM`. */
function hhmm(ms: number): string { const d = new Date(ms); return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`; }
/** Początek doby budżetu (godzina 5 rano, czas lokalny) dla `ms`. */
export function budgetDayStart(ms: number): number {
  const d = new Date(ms);
  d.setHours(CALLS_DAY_START_HOUR, 0, 0, 0);
  if (d.getTime() > ms) { d.setDate(d.getDate() - 1); d.setHours(CALLS_DAY_START_HOUR, 0, 0, 0); }
  return d.getTime();
}
/** Następna godzina 5 rano (czas lokalny) po `ms` (przez kalendarz, więc zmiana czasu nie przesuwa godziny). */
export function nextBudgetDay(ms: number): number {
  const d = new Date(budgetDayStart(ms));
  d.setDate(d.getDate() + 1);
  d.setHours(CALLS_DAY_START_HOUR, 0, 0, 0);
  return d.getTime();
}
function emptyCategories(): Record<CallCategory, number> {
  return Object.fromEntries(CALL_CATEGORIES.map((c) => [c, 0])) as Record<CallCategory, number>;
}
function bucketSum(b: Partial<Record<CallCategory, number>> | undefined): number {
  let n = 0;
  if (b) for (const v of Object.values(b)) n += v ?? 0;
  return n;
}

export const PERSONA_STARTER = [
  "<!-- Glauka · character (layer 2 of 3)",
  "     How Glauka talks to you: tone, length, humour. Plain text, up to 8 KB.",
  "     It never changes the rules, the recipients or the answer format.",
  "     Everything inside this comment is ignored. Write below it. -->",
  "",
].join("\n");
export const STYLE_STARTER = [
  "<!-- Your style (layer 3 of 3)",
  "     How you brief agents: what you ask for, how you nudge, what you never accept. Up to 16 KB.",
  "     Glauka writes prompts to agents in this style. It never changes the rules, the recipients or the format.",
  "     Everything inside this comment is ignored. Write below it. -->",
  "",
].join("\n");
/** Pierwsza linia README pisanego przez usługę: po niej poznaje, że może je odświeżyć (własne README zostaje). */
export const README_HEAD = "# Glauka · autopilot folder";
export const README = [
  README_HEAD,
  "",
  "Written by modularOS and refreshed on start. If you replace this file with your own text, modularOS leaves it alone.",
  "",
  "## Map",
  "",
  "| Path | What | Who changes it |",
  "|---|---|---|",
  "| `rules/rules.en.md` | Layer 1: the rules from the app's code. A copy to read; overwritten on start, editing it changes nothing. | nobody |",
  "| `characters/glauka/persona.md` | Layer 2: how Glauka talks to you. Up to 8 KB. | you |",
  "| `style/style.md` | Layer 3: how you brief agents. Up to 16 KB. | you |",
  "| `versions/` | Earlier versions of layers 2 and 3 and of advisors (the last 50 each). Restore them in the Agent Gallery. | modularOS |",
  "| `log/sent-YYYY-MM.jsonl` | Prompts Glauka sent or tried to send after your click. One file per month, the last 12 months, secrets masked, no screenshots. | modularOS |",
  "| `calls.json` | Model call counter: hourly buckets by kind (talk, drafts, advisors, notes, agent cards, quick checks), last 7 days, and per-agent reads today. | modularOS |",
  "| `cards/` | What Glauka knows about each agent: one small card per session, secrets masked. | modularOS |",
  "| `calls.bad-*.json` | A damaged counter moved aside. Safe to delete. | modularOS |",
  "| `seals.json` | Fingerprints of layers 2 and 3 as last saved in the Agent Gallery. A file edited elsewhere shows \"changed outside the Gallery\". | modularOS |",
  "| `characters/<id>/persona.md` | An advisor: a short header (name, perspective, color, look, vault, recent, context paths) and its first prompt, up to 8 KB. | you |",
  "| `characters/<id>/look/` | Optional advisor art: `sheet.webp`, `card.png`. | you |",
  "| `characters/.trash/` | Deleted advisors. Safe to delete. | modularOS |",
  "| `gallery.json` | Advisors on the drum, their order, the active one, confirmed prompts and paths, the Recent window. | modularOS |",
  "",
  "## Rules for layers 2 and 3",
  "",
  "- Plain UTF-8 text. Text inside `<!-- -->` is ignored.",
  "- A file that is too large, has control characters or is a link is ignored, and Glauka uses the built-in version (\"fallback\" in the Agent Gallery).",
  "",
  "## Rules for advisors",
  "",
  "- An advisor only advises: it never gets the list of agents and never sends anything. \"Draft this with Glauka\" turns its opinion into a card you send yourself.",
  "- A prompt or a path changed outside the Gallery waits until you confirm it there. A new path is never read before that.",
  "- Context paths: text files under your home folder only. Never read: ~/.ssh, ~/.aws, ~/.gnupg, ~/.config, ~/.claude, ~/.codex, ~/Library, .env files, keys, databases, links that lead elsewhere. Keys, e-mails and phone numbers are masked before the model sees anything.",
  "- Layers 2 and 3 are data under the rules. They never change the rules, the recipients or the answer format.",
  "",
  "## For the workshop",
  "",
  "- Edit layers 2 and 3 and advisors here or in the Agent Gallery; both read the same files on every model call. No restart needed.",
  "- The service API (owner only, POST with `X-MC-Dock: 1`): `/api/glauka/prompt` (layers, versions, counter), `/api/glauka/sent` (sent log), `/api/glauka/draft*` (drafts), `/api/glauka/advisors`, `/api/glauka/advisors/context`, `/api/glauka/advisor/ask` (advisors).",
  "- Screenshots never land here. They live in the capture folder and are deleted right after the model answers or when the service stops.",
  "- Test with a sandbox copy (`MC_DOCK_DIR=/private/tmp/...` puts this folder in `<MC_DOCK_DIR>/autopilot`).",
  "",
].join("\n");
/** Licznik większy niż to w jednym kubełku godzinowym = uszkodzony wpis (pomijany). */
const CALLS_BUCKET_MAX = 100_000;

/** Najwyżej `SESSIONS_MAX` sesji w pliku (najwięcej wywołań zostaje). */
function trimSessions(s: SessionCounts): SessionCounts {
  const e = Object.entries(s);
  if (e.length <= SESSIONS_MAX) return s;
  return Object.fromEntries(e.sort((a, b) => b[1] - a[1]).slice(0, SESSIONS_MAX));
}

/** `<dirname(journalDir)>/autopilot` — tak jak dziennik, obok niego. */
export function autopilotDirFor(journalDir: string): string { return join(dirname(journalDir), "autopilot"); }

/** Znaki sterujące poza \n i \t (C0, DEL, C1) oraz separatory wierszy Unicode. */
export function hasControlChars(text: string): boolean { return /[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u2028\u2029]/.test(text); }
/** Treść warstwy do promptu: bez komentarzy HTML, przycięta. */
export function layerContent(text: string): string { return text.replace(/<!--[\s\S]*?-->/g, "").trim(); }

type ReadResult = { ok: true; text: string; bytes: number } | { ok: false; reason: "missing" | "not-file" | "too-large" | "bad-utf8" | "control" | "io"; bytes: number };

/** Odczyt jednego zwykłego pliku: lstat → rozmiar → open(O_NOFOLLOW) → fstat (ten sam i-węzeł) → UTF-8 → znaki sterujące. */
export async function readLayerFile(path: string, max: number): Promise<ReadResult> {
  let st;
  try { st = await lstat(path); } catch (e) { return { ok: false, reason: (e as NodeJS.ErrnoException).code === "ENOENT" ? "missing" : "io", bytes: 0 }; }
  if (!st.isFile()) return { ok: false, reason: "not-file", bytes: 0 };
  if (st.size > max) return { ok: false, reason: "too-large", bytes: st.size };
  let fd: FileHandle;
  try { fd = await open(path, OPEN_FLAGS); } catch { return { ok: false, reason: "not-file", bytes: 0 }; }
  try {
    const fst = await fd.stat();
    if (!fst.isFile() || fst.dev !== st.dev || fst.ino !== st.ino) return { ok: false, reason: "not-file", bytes: 0 };
    const buf = Buffer.alloc(max + 1);
    let n = 0;
    for (;;) { const { bytesRead } = await fd.read(buf, n, buf.length - n, null); if (bytesRead <= 0) break; n += bytesRead; if (n > max) break; }
    if (n > max) return { ok: false, reason: "too-large", bytes: n };
    let text: string;
    try { text = new TextDecoder("utf-8", { fatal: true }).decode(buf.subarray(0, n)); } catch { return { ok: false, reason: "bad-utf8", bytes: n }; }
    if (text.charCodeAt(0) === 0xfeff) text = text.slice(1);
    if (hasControlChars(text)) return { ok: false, reason: "control", bytes: n };
    return { ok: true, text, bytes: n };
  } catch { return { ok: false, reason: "io", bytes: 0 }; }
  finally { await fd.close().catch(() => undefined); }
}

/** Z7: plik istnieje i jest czytelny, a jego skrót różni się od pieczęci; bez pieczęci — treść różni się od startera. */
function changedOutside(layer: GlaukaEditableLayer, f: ReadResult, seals: Partial<Record<GlaukaEditableLayer, string>>): boolean {
  if (!f.ok) return false;
  const seal = seals[layer];
  if (seal) return sha256(f.text) !== seal;
  return f.text !== (layer === "character" ? PERSONA_STARTER : STYLE_STARTER);
}

export interface GlaukaFilesOptions {
  dir: string;
  /** Warstwa 1 (kopia do `rules/rules.en.md`). */
  rules: () => string;
  now?: () => number;
}

export class GlaukaFiles {
  readonly dir: string;
  private readonly now: () => number;
  private ensured = false;
  private seq = 0;
  /** Kolejka zapisów (save, restore, licznik): jeden naraz. */
  private chain: Promise<unknown> = Promise.resolve();
  /** Z6: kubełki policzone w tym procesie (łączone z plikiem przez max), żeby uszkodzony plik nie zerował limitu. */
  private mem: Buckets = {};
  /** Liczniki sesji tej doby policzone w tym procesie. */
  private memSessions: { day: number; counts: SessionCounts } = { day: 0, counts: {} };
  private memAuto: AutoCounts = {};

  constructor(private readonly options: GlaukaFilesOptions) { this.dir = options.dir; this.now = options.now ?? Date.now; }

  path(layer: GlaukaEditableLayer): string { return join(this.dir, REL[layer]); }
  private rulesPath(): string { return join(this.dir, "rules", "rules.en.md"); }

  /** Katalog 0700 (bez dowiązań w drodze z `dir`), startery tylko gdy brak, reguły zawsze. Rzuca `GlaukaFilesError(500)`. */
  async ensure(): Promise<void> {
    await this.dirSafe(this.dir);
    for (const d of ["characters", "characters/glauka", "style", "rules", "versions"]) await this.dirSafe(join(this.dir, d));
    if (!this.ensured) {
      // Raz na proces: reguły z kodu (nadpisywane), startery i README tylko gdy ich nie ma.
      await this.writeAtomic(this.rulesPath(), this.options.rules());
      await this.createIfMissing(this.path("character"), PERSONA_STARTER);
      await this.createIfMissing(this.path("style"), STYLE_STARTER);
      await this.refreshReadme();
      this.ensured = true;
    }
  }

  /** README: brak → zapis; nasze (pierwsza linia `README_HEAD`) i nieaktualne → odświeżenie; cudze → bez zmian. */
  private async refreshReadme(): Promise<void> {
    const p = join(this.dir, "README.md");
    const f = await readLayerFile(p, 64 * 1024);
    if (f.ok ? (f.text === README || f.text.split("\n", 1)[0] !== README_HEAD) : f.reason !== "missing") return;
    await this.writeAtomic(p, README);
  }

  private serial<T>(fn: () => Promise<T>): Promise<T> {
    const next = this.chain.then(fn, fn);
    this.chain = next.catch(() => undefined);
    return next;
  }

  /** Warstwy do promptu; każdy błąd = pusta warstwa i `fallback`. Nigdy nie rzuca. */
  async promptLayers(): Promise<GlaukaPromptLayers> {
    try { await this.serial(() => this.ensure()); } catch { return { character: "", style: "", fallback: { character: true, style: true }, changedOutside: { character: false, style: false } }; }
    const c = await readLayerFile(this.path("character"), CHARACTER_MAX);
    const s = await readLayerFile(this.path("style"), STYLE_MAX);
    const seals = await this.readSeals();
    return { character: c.ok ? layerContent(c.text) : "", style: s.ok ? layerContent(s.text) : "", fallback: { character: !c.ok, style: !s.ok },
      changedOutside: { character: changedOutside("character", c, seals), style: changedOutside("style", s, seals) } };
  }

  /** Widok okna „Glauka's desk” (§13 `/api/glauka/prompt`). */
  async snapshot(): Promise<{ layers: GlaukaLayerView[]; versions: GlaukaVersionView[]; calls: GlaukaCallsView; dir: string }> {
    await this.serial(() => this.ensure());
    const layers: GlaukaLayerView[] = [];
    const r = await readLayerFile(this.rulesPath(), RULES_MAX);
    const rules = this.options.rules();
    layers.push({ id: "rules", editable: false, text: rules, path: this.rulesPath(), bytes: Buffer.byteLength(rules), max: RULES_MAX, fallback: !r.ok || r.text !== rules });
    const seals = await this.readSeals();
    for (const id of ["character", "style"] as const) {
      const f = await readLayerFile(this.path(id), MAX[id]);
      layers.push({ id, editable: true, text: f.ok ? f.text : "", path: this.path(id), bytes: f.bytes, max: MAX[id], fallback: !f.ok,
        changedOutside: changedOutside(id, f, seals) });
    }
    return { layers, versions: await this.versions(), calls: await this.calls(), dir: this.dir };
  }

  /** Zapis warstwy: walidacja → poprzednia treść do `versions/` → tmp + rename → przycięcie wersji. */
  save(layer: GlaukaEditableLayer, raw: string): Promise<void> {
    const text = raw.replace(/\r\n?/g, "\n");
    if (Buffer.byteLength(text) > MAX[layer]) return Promise.reject(new GlaukaFilesError(413, "too-large"));
    if (hasControlChars(text)) return Promise.reject(new GlaukaFilesError(400, "control-chars"));
    return this.serial(() => this.saveNow(layer, text));
  }

  private async saveNow(layer: GlaukaEditableLayer, text: string): Promise<void> {
    await this.ensure();
    const prev = await readLayerFile(this.path(layer), MAX[layer]);
    if (prev.ok && prev.text === text) { await this.seal(layer, text); return; }
    if (prev.ok) await this.writeAtomic(await this.versionPath(layer), prev.text);
    await this.writeAtomic(this.path(layer), text);
    await this.seal(layer, text);
    await this.prune();
  }

  /** Z7 `op:"accept"`: bieżąca treść warstwy (także zmieniona poza biurkiem) dostaje pieczęć. Brak/zły plik = 409. */
  accept(layer: GlaukaEditableLayer): Promise<void> {
    return this.serial(async () => {
      await this.ensure();
      const f = await readLayerFile(this.path(layer), MAX[layer]);
      if (!f.ok) throw new GlaukaFilesError(409, "layer-unreadable");
      await this.seal(layer, f.text);
    });
  }

  /** Pieczęcie z `seals.json`; zły plik = brak pieczęci. Nigdy nie rzuca. */
  private async readSeals(): Promise<Partial<Record<GlaukaEditableLayer, string>>> {
    const f = await readLayerFile(join(this.dir, "seals.json"), 4 * 1024);
    if (!f.ok) return {};
    try {
      const j = JSON.parse(f.text) as { layers?: Record<string, unknown> };
      const out: Partial<Record<GlaukaEditableLayer, string>> = {};
      for (const id of ["character", "style"] as const) { const v = j?.layers?.[id]; if (typeof v === "string" && SHA_RE.test(v)) out[id] = v; }
      return out;
    } catch { return {}; }
  }

  /** Zapis pieczęci (w kolejce zapisów wołającego): atomowo, 0600, O_NOFOLLOW. */
  private async seal(layer: GlaukaEditableLayer, text: string): Promise<void> {
    const seals = await this.readSeals();
    seals[layer] = sha256(text);
    await this.writeAtomic(join(this.dir, "seals.json"), JSON.stringify({ v: 1, layers: seals }) + "\n");
  }

  /** Przywrócenie wersji = zapis jej treści (bieżąca treść też trafia do `versions/`). */
  restore(version: string): Promise<GlaukaEditableLayer> {
    const m = VERSION_RE.exec(version);
    if (!m) return Promise.reject(new GlaukaFilesError(400, "bad-version"));
    const layer = m[3] as GlaukaEditableLayer;
    return this.serial(async () => {
      await this.ensure();
      const f = await readLayerFile(join(this.dir, "versions", `${version}.md`), MAX[layer]);
      if (!f.ok) throw new GlaukaFilesError(f.reason === "missing" ? 404 : 422, f.reason === "missing" ? "no-version" : "bad-version-file");
      await this.saveNow(layer, f.text);
      return layer;
    });
  }

  async versions(): Promise<GlaukaVersionView[]> {
    let names: string[];
    try { names = await readdir(join(this.dir, "versions")); } catch { return []; }
    const out: GlaukaVersionView[] = [];
    for (const n of names) {
      if (!n.endsWith(".md")) continue;
      const id = n.slice(0, -3);
      const m = VERSION_RE.exec(id);
      if (!m) continue;
      let bytes = 0;
      try { const st = await lstat(join(this.dir, "versions", n)); if (!st.isFile()) continue; bytes = st.size; } catch { continue; }
      out.push({ id, layer: m[3] as GlaukaEditableLayer, at: Number(m[1]), bytes });
    }
    return out.sort((a, b) => b.at - a.at || (b.id < a.id ? -1 : b.id > a.id ? 1 : 0));
  }

  /** Rezerwacja jednego wywołania modelu. W jednej kolejce zapisów: kubełki (plik ∪ pamięć) → limit godziny (60 razem;
   *  samoczynne czytanie najwyżej 30), budżet dnia (800 razem; samoczynne czytanie do 640) i limit sesji → +1 w kategorii
   *  (i w `auto` dla samoczynnego czytania) → zapis. Limit = `GlaukaFilesError(429, "calls-limit", text, until, scope)`
   *  i licznik bez zmian. Błąd dysku nie blokuje rozmowy (liczy pamięć procesu). */
  reserveCall(r: CallReservation = {}): Promise<void> {
    const category: CallCategory = r.category && CATEGORY_SET.has(r.category) ? r.category : "talk";
    const reading = READ_CATEGORIES.has(category);
    // Czytanie na żądanie człowieka liczy się do puli rozmowy, nie do puli samoczynnego czytania.
    const auto = reading && r.onDemand !== true;
    const session = reading && typeof r.session === "string" && SESSION_KEY_RE.test(r.session) ? r.session : null;
    return this.serial(async () => {
      let file: { buckets: Buckets; sessions: SessionCounts; auto: AutoCounts | null } = { buckets: {}, sessions: {}, auto: {} };
      let disk = true;
      try {
        await this.ensure();
        const f = await this.readCallsFile();
        file = f;
        // Uszkodzony licznik (zły JSON, zły kształt, za duży, dowiązanie, katalog) odkładamy obok; pamięć trzyma liczbę.
        if (f.bad) await rename(join(this.dir, "calls.json"), join(this.dir, `calls.bad-${this.now()}.json`)).catch(() => undefined);
      } catch { disk = false; }
      const now = this.now();
      const merged = this.merge(file.buckets);
      const dayStart = budgetDayStart(now);
      const sessions = this.mergeSessions(file.sessions, dayStart);
      const hourKey = Math.floor(now / HOUR) * HOUR;
      const hour = bucketSum(merged[String(hourKey)]);
      const autoCounts = this.mergeAuto(file.auto, merged);
      const autoHour = autoCounts[String(hourKey)] ?? 0;
      if (hour >= CALLS_HARD_HOUR || (auto && autoHour >= CALLS_AUTO_READ_HOUR)) {
        const until = hourKey + HOUR;
        throw new GlaukaFilesError(429, "calls-limit", reading
          ? `Glauka used this hour’s calls. Reading resumes at ${hhmm(until)}.`
          : `Glauka reached her limit of ${CALLS_HARD_HOUR} model calls this hour. Try again after ${hhmm(until)}.`, until, "hour");
      }
      let day = 0;
      for (const [k, v] of Object.entries(merged)) if (Number(k) + HOUR > dayStart) day += bucketSum(v);
      if (day >= CALLS_HARD_DAY || (auto && day >= CALLS_AUTO_READ_DAY)) {
        const until = nextBudgetDay(now);
        throw new GlaukaFilesError(429, "calls-limit", reading
          ? `Glauka used today’s calls. Reading resumes at ${hhmm(until)}.`
          : `Glauka reached her limit of ${CALLS_HARD_DAY} model calls today. Try again after ${hhmm(until)}.`, until, "day");
      }
      if (session && (sessions[session] ?? 0) >= CALLS_SESSION_DAY) {
        const until = nextBudgetDay(now);
        throw new GlaukaFilesError(429, "calls-limit", `Glauka read this agent ${CALLS_SESSION_DAY} times today. Reading resumes at ${hhmm(until)}.`, until, "session");
      }
      const b = { ...(merged[String(hourKey)] ?? {}) };
      b[category] = (b[category] ?? 0) + 1;
      merged[String(hourKey)] = b;
      if (session) sessions[session] = (sessions[session] ?? 0) + 1;
      if (auto) autoCounts[String(hourKey)] = autoHour + 1;
      this.mem = merged;
      this.memSessions = { day: dayStart, counts: sessions };
      this.memAuto = autoCounts;
      if (disk) {
        const body = { v: 2, hours: merged, auto: autoCounts, sessions: { [String(dayStart)]: trimSessions(sessions) } };
        await this.writeAtomic(join(this.dir, "calls.json"), JSON.stringify(body) + "\n").catch(() => undefined);
      }
    });
  }

  /** Dawny licznik bez limitu (zgodność): rezerwacja, której odmowa jest połykana. */
  countCall(r: CallReservation = {}): Promise<void> { return this.reserveCall(r).catch(() => undefined); }

  /** Plik ∪ pamięć procesu (max na kubełek i kategorię), tylko kubełki z ostatnich 7 dni. */
  private merge(file: Buckets): Buckets {
    const cutoff = this.now() - WEEK - HOUR;
    const out: Buckets = {};
    for (const src of [file, this.mem]) {
      for (const [k, v] of Object.entries(src)) {
        if (Number(k) <= cutoff) continue;
        const o = out[k] ?? (out[k] = {});
        for (const [c, n] of Object.entries(v)) {
          const cat = c as CallCategory;
          o[cat] = Math.max(o[cat] ?? 0, n ?? 0);
        }
      }
    }
    return out;
  }

  /** Samoczynne czytanie według godziny (tylko bieżąca i poprzednia): plik ∪ pamięć (max). Plik bez pola `auto` (zapis
   *  sprzed podziału puli) liczy każde czytanie w kubełku jako samoczynne, więc stary plik nie otwiera puli czytania. */
  private mergeAuto(file: AutoCounts | null, buckets: Buckets): AutoCounts {
    const cutoff = Math.floor(this.now() / HOUR) * HOUR - HOUR;
    const out: AutoCounts = {};
    const base: AutoCounts = file ?? Object.fromEntries(Object.entries(buckets).map(([k, v]) => [k, (v.card ?? 0) + (v.light ?? 0)]));
    for (const src of [base, this.memAuto]) {
      for (const [k, n] of Object.entries(src)) {
        if (Number(k) < cutoff || !n) continue;
        out[k] = Math.max(out[k] ?? 0, n);
      }
    }
    return out;
  }

  /** Liczniki sesji tej doby: plik ∪ pamięć (max na sesję). Inna doba = od zera. */
  private mergeSessions(file: SessionCounts, dayStart: number): SessionCounts {
    const out: SessionCounts = { ...file };
    if (this.memSessions.day === dayStart) for (const [k, v] of Object.entries(this.memSessions.counts)) out[k] = Math.max(out[k] ?? 0, v);
    return out;
  }

  async calls(): Promise<GlaukaCallsView> {
    const f = await this.readCallsFile();
    const buckets = this.merge(f.buckets);
    const autoHour = this.mergeAuto(f.auto, buckets)[String(Math.floor(this.now() / HOUR) * HOUR)] ?? 0;
    const now = this.now();
    const hourKey = Math.floor(now / HOUR) * HOUR;
    const dayStart = budgetDayStart(now);
    const categories = emptyCategories();
    let week = 0, day = 0;
    for (const [k, v] of Object.entries(buckets)) {
      const n = bucketSum(v);
      if (Number(k) > now - WEEK) week += n;
      if (Number(k) + HOUR > dayStart) {
        day += n;
        for (const c of CALL_CATEGORIES) categories[c] += v[c] ?? 0;
      }
    }
    const hour = bucketSum(buckets[String(hourKey)]);
    const readingBlocked = day >= CALLS_AUTO_READ_DAY ? "day" : hour >= CALLS_HARD_HOUR || autoHour >= CALLS_AUTO_READ_HOUR ? "hour" : null;
    const readingResumesAt = readingBlocked === "day" ? nextBudgetDay(now) : readingBlocked === "hour" ? hourKey + HOUR : null;
    return { hour, limit: CALLS_HARD_HOUR, week, day, dayLimit: CALLS_HARD_DAY, categories, readingBlocked, readingResumesAt, dayStartsAt: dayStart };
  }

  /** Kubełki i liczniki sesji z `calls.json` (v1 albo v2); `bad` = plik jest, ale nie da się go użyć (wtedy puste).
   *  Nigdy nie rzuca. */
  private async readCallsFile(): Promise<{ buckets: Buckets; sessions: SessionCounts; auto: AutoCounts | null; bad: boolean }> {
    const f = await readLayerFile(join(this.dir, "calls.json"), 64 * 1024);
    const buckets: Buckets = {};
    const sessions: SessionCounts = {};
    const none = (bad: boolean) => ({ buckets: {}, sessions: {}, auto: {}, bad });
    if (!f.ok) return none(f.reason !== "missing");
    let j: unknown;
    try { j = JSON.parse(f.text); } catch { return none(true); }
    if (!j || typeof j !== "object" || Array.isArray(j)) return none(true);
    const o = j as { v?: unknown; hours?: unknown; sessions?: unknown; auto?: unknown };
    const hours = o.hours;
    if (!hours || typeof hours !== "object" || Array.isArray(hours)) return none(true);
    const now = this.now();
    const cutoff = now - WEEK;
    const okNum = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v > 0 && v <= CALLS_BUCKET_MAX;
    for (const [k, v] of Object.entries(hours as Record<string, unknown>)) {
      if (!/^\d{1,16}$/.test(k) || Number(k) <= cutoff - HOUR || Number(k) > now + HOUR) continue;
      // v1: kubełek = liczba (sprzed kategorii) → `talk`.
      if (okNum(v)) { buckets[k] = { talk: v }; continue; }
      if (!v || typeof v !== "object" || Array.isArray(v)) continue;
      const b: Partial<Record<CallCategory, number>> = {};
      for (const [c, n] of Object.entries(v as Record<string, unknown>)) if (CATEGORY_SET.has(c) && okNum(n)) b[c as CallCategory] = n;
      if (Object.keys(b).length) buckets[k] = b;
    }
    const s = o.sessions;
    if (s && typeof s === "object" && !Array.isArray(s)) {
      const day = (s as Record<string, unknown>)[String(budgetDayStart(now))];
      if (day && typeof day === "object" && !Array.isArray(day)) {
        for (const [k, n] of Object.entries(day as Record<string, unknown>)) if (SESSION_KEY_RE.test(k) && okNum(n)) sessions[k] = n;
      }
    }
    // Brak `auto` (zapis sprzed podziału puli) albo zły kształt = null: samoczynne czytanie liczone z kubełków `card` i `light`.
    let auto: AutoCounts | null = null;
    if (o.auto && typeof o.auto === "object" && !Array.isArray(o.auto)) {
      auto = {};
      for (const [k, n] of Object.entries(o.auto as Record<string, unknown>)) {
        if (/^\d{1,16}$/.test(k) && Number(k) > now - 2 * HOUR && Number(k) <= now + HOUR && okNum(n)) auto[k] = n;
      }
    }
    return { buckets, sessions, auto, bad: false };
  }

  private async versionPath(layer: GlaukaEditableLayer): Promise<string> {
    const ts = String(this.now()).padStart(13, "0");
    for (let i = 0; i < 1000; i++) {
      const id = i === 0 ? `${ts}-${layer}` : `${ts}-${i}-${layer}`;
      const p = join(this.dir, "versions", `${id}.md`);
      try { await lstat(p); } catch { return p; }
    }
    throw new GlaukaFilesError(500, "versions-full");
  }

  private async prune(): Promise<void> {
    const all = await this.versions();
    for (const v of all.slice(VERSIONS_MAX)) await unlink(join(this.dir, "versions", `${v.id}.md`)).catch(() => undefined);
  }

  private async dirSafe(d: string): Promise<void> {
    try { await mkdir(d, { mode: 0o700 }); } catch (e) { if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw new GlaukaFilesError(500, "io"); }
    let st;
    try { st = await lstat(d); } catch { throw new GlaukaFilesError(500, "io"); }
    if (!st.isDirectory()) throw new GlaukaFilesError(500, "not-dir");
    if ((st.mode & 0o777) !== 0o700) { try { await chmod(d, 0o700); } catch { throw new GlaukaFilesError(500, "io"); } }
  }

  private async createIfMissing(path: string, text: string): Promise<void> {
    try { await lstat(path); return; } catch (e) { if ((e as NodeJS.ErrnoException).code !== "ENOENT") return; }
    await this.writeAtomic(path, text);
  }

  /** tmp (O_EXCL, O_NOFOLLOW, 0600) w tym samym katalogu → rename. Rename podmienia też dowiązanie (nie idzie za nim). */
  private async writeAtomic(path: string, text: string): Promise<void> {
    const tmp = join(dirname(path), `.tmp-${process.pid}-${++this.seq}-${randomBytes(4).toString("hex")}`);
    let fd: FileHandle | null = null;
    try {
      fd = await open(tmp, WRITE_FLAGS, 0o600);
      await fd.writeFile(text, "utf8");
      await fd.close(); fd = null;
      await rename(tmp, path);
    } catch {
      if (fd) await fd.close().catch(() => undefined);
      await unlink(tmp).catch(() => undefined);
      throw new GlaukaFilesError(500, "io");
    }
  }
}
