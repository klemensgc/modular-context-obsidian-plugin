/** Karta agenta: co Glauka wie o jednej sesji (czego dotyczy praca, co zrobione, co teraz, czego agent chce).
 *
 *  Plik `<autopilot>/cards/<id>.json` (katalog 0700, plik 0600, najwyżej 2 KB), `id = "w_" + 8 hex sha256(provider:sid)`.
 *  Pola modelu (`topic`, `goal`, `done`, `now`, `wants`, `kind`, `nudge`) pisze `AgentJudge`; pola kodu (projekt,
 *  gałąź, pliki, commity, odnośniki, tury, kursor i zakresy bajtów pliku sesji) składa kod, nigdy model.
 *
 *  Treść pochodzi z transkryptu, czyli z treści niezaufanej: każde pole przed zapisem przechodzi przez `maskAll`,
 *  traci znaki sterujące i jest przycięte. Silny sekret w rozmowie albo projekt prywatny = karta z samych faktów
 *  (pola modelu puste, `facts` mówi dlaczego). Zapis atomowy (tmp + rename, O_EXCL, O_NOFOLLOW). */
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, rename, unlink, type FileHandle } from "node:fs/promises";
import { createHash, randomBytes } from "node:crypto";
import { join, relative, isAbsolute, sep } from "node:path";
import type { JudgeKind } from "./judge";
import { maskAll } from "./pii-mask";
import { strongSecretKinds } from "./journal-mask";
import { readLayerFile } from "./glauka-files";
import type { TranscriptCursor } from "./claude-agents";

export const CARD_MAX_BYTES = 2048;
export const CARD_LIMITS = { topic: 55, goal: 160, doneItems: 5, doneItem: 120, now: 160, wants: 200, nudge: 40 } as const;
export const CARD_FILES_MAX = 12;
export const CARD_COMMITS_MAX = 8;
export const CARD_LINKS_MAX = 5;
export const CARD_SOURCES_MAX = 8;
/** Przyrost krótszy niż tyle znaków (przy istniejącej karcie) = lekkie wywołanie: tylko `kind`, `now`, pytanie i `nudge`. */
export const LIGHT_CHARS = 400;

export const CARD_KINDS: readonly JudgeKind[] = [
  "done_verified", "done_claimed", "needs_decision", "needs_permission", "needs_input", "stuck", "error", "working", "empty",
];

export type CardFacts = "secret" | "private" | null;

export interface CardSource { from: number; to: number }

export interface AgentCard {
  v: 1;
  id: string;
  /** Kolejny numer zapisu karty. */
  rev: number;
  /** Stan agenta (sygnatura transkryptu), dla którego karta powstała. */
  sig: string;
  /** Kiedy Glauka czytała (ms). */
  at: number;
  lang: "pl" | "en" | "";
  provider: "claude" | "codex";
  model: string;
  project: string;
  branch: string;
  files: string[];
  commits: string[];
  links: string[];
  turns: number;
  startedBy: string | null;
  spawnId: string | null;
  sources: CardSource[];
  cursor: TranscriptCursor | null;
  topic: string;
  goal: string;
  done: string[];
  now: string;
  wants: string;
  kind: JudgeKind;
  nudge: string;
  /** Karta z samych faktów: `secret` (silny sekret w rozmowie, zostaje do końca sesji) albo `private` (projekt prywatny). */
  facts: CardFacts;
}

/** Pola, które pisze model (po oczyszczeniu). */
export interface CardModelFields { topic: string; goal: string; done: string[]; now: string; wants: string; nudge: string }

export function cardId(provider: string, sessionId: string): string {
  return "w_" + createHash("sha256").update(`${provider}:${sessionId}`, "utf8").digest("hex").slice(0, 8);
}

const ID_RE = /^w_[0-9a-f]{8}$/;
export function isCardId(id: unknown): id is string { return typeof id === "string" && ID_RE.test(id); }

/** Znaki sterujące, separatory wierszy i znaki kierunku pisma (podmiana kolejności tekstu w widoku). */
const CONTROL_RE = /[\u0000-\u001F\u007F-\u009F\u2028\u2029\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]/g;

/** Tekst niezaufany → jedna linia bez znaków sterujących, zamaskowana, przycięta do `max` znaków. */
export function cleanField(x: unknown, max: number): string {
  if (typeof x !== "string") return "";
  const one = x.replace(CONTROL_RE, " ").replace(/\s+/g, " ").trim();
  const masked = maskAll(one).replace(/\s+/g, " ").trim();
  return [...masked].length > max ? [...masked].slice(0, max - 1).join("") + "…" : masked;
}

/** Wyjście modelu → pola karty. `strong` = mimo maski wejścia w wyjściu jest silny sekret (wtedy karta z samych faktów). */
export function cleanModelFields(raw: Record<string, unknown>): { fields: CardModelFields; strong: boolean } {
  const rawTexts = [raw.topic, raw.goal, raw.now, raw.wants ?? raw.question, raw.nudge, ...(Array.isArray(raw.done) ? raw.done : [])];
  const strong = rawTexts.some((t) => strongSecretKinds(t).length > 0);
  const done = Array.isArray(raw.done)
    ? raw.done.map((d) => cleanField(d, CARD_LIMITS.doneItem)).filter(Boolean).slice(0, CARD_LIMITS.doneItems) : [];
  return {
    strong,
    fields: {
      topic: cleanField(raw.topic, CARD_LIMITS.topic),
      goal: cleanField(raw.goal, CARD_LIMITS.goal),
      done,
      now: cleanField(raw.now, CARD_LIMITS.now),
      wants: cleanField(raw.wants ?? raw.question, CARD_LIMITS.wants),
      nudge: cleanField(raw.nudge, CARD_LIMITS.nudge),
    },
  };
}

/** Ścieżki plików: tylko wewnątrz projektu, względne, bez `..`; najwyżej 12. */
export function projectFiles(cwd: string, paths: string[], prev: string[] = []): string[] {
  const out: string[] = [];
  const add = (r: string) => { if (r && !out.includes(r) && out.length < CARD_FILES_MAX) out.push(r); };
  for (const p of paths) {
    if (typeof p !== "string" || !p || !cwd) continue;
    const abs = isAbsolute(p) ? p : join(cwd, p);
    const rel = relative(cwd, abs);
    if (!rel || rel.startsWith("..") || isAbsolute(rel) || rel.split(sep).includes("..")) continue;
    add(cleanField(rel, 160));
  }
  for (const r of prev) add(r);
  return out;
}

/** Język rozmowy z agentem z promptów człowieka (heurystyka): polskie znaki albo częste słowa = `pl`. */
export function detectLang(text: string, prev: AgentCard["lang"] = ""): AgentCard["lang"] {
  if (!text.trim()) return prev;
  if (/[ąćęłńóśźż]/i.test(text) || /\b(nie|jest|się|zrób|dodaj|popraw|sprawdź|czy|żeby|teraz|dzięki)\b/i.test(text)) return "pl";
  return "en";
}

/** Bieżąca gałąź z `.git/HEAD` projektu (także worktree: plik `.git` z `gitdir:`). "" = nie wiadomo. */
export async function gitBranch(cwd: string): Promise<string> {
  if (!cwd) return "";
  const head = async (gitDir: string) => {
    const r = await readLayerFile(join(gitDir, "HEAD"), 4096);
    if (!r.ok) return "";
    const m = /^ref: refs\/heads\/(.+)\s*$/m.exec(r.text);
    return m ? cleanField(m[1], 80) : "";
  };
  const dotGit = join(cwd, ".git");
  try {
    const st = await lstat(dotGit);
    if (st.isDirectory()) return await head(dotGit);
    if (st.isFile()) {
      const r = await readLayerFile(dotGit, 4096);
      const m = r.ok ? /^gitdir:\s*(.+)\s*$/m.exec(r.text) : null;
      if (m) return await head(isAbsolute(m[1]) ? m[1] : join(cwd, m[1]));
    }
  } catch { /* brak repozytorium */ }
  return "";
}

export function emptyCard(id: string): AgentCard {
  return {
    v: 1, id, rev: 0, sig: "", at: 0, lang: "", provider: "claude", model: "", project: "", branch: "", files: [], commits: [],
    links: [], turns: 0, startedBy: null, spawnId: null, sources: [], cursor: null, topic: "", goal: "", done: [], now: "", wants: "",
    kind: "working", nudge: "", facts: null,
  };
}

/** Karta z samych faktów: pola modelu puste. */
export function factsOnly(card: AgentCard, why: Exclude<CardFacts, null>): AgentCard {
  return { ...card, facts: why, topic: "", goal: "", done: [], now: "", wants: "", nudge: "" };
}

/** Karta w 2 KB: najpierw ubywają pozycje `done`, odnośniki, commity i pliki, potem `goal`. */
export function fitCard(card: AgentCard): AgentCard {
  const c: AgentCard = { ...card, done: [...card.done], links: [...card.links], commits: [...card.commits], files: [...card.files], sources: [...card.sources] };
  const size = () => Buffer.byteLength(JSON.stringify(c));
  while (size() > CARD_MAX_BYTES) {
    if (c.sources.length > 2) c.sources.shift();
    else if (c.done.length > 2) c.done.pop();
    else if (c.links.length) c.links.pop();
    else if (c.commits.length > 2) c.commits.pop();
    else if (c.files.length > 3) c.files.pop();
    else if (c.goal.length > 40) c.goal = c.goal.slice(0, 39) + "…";
    else if (c.done.length) c.done.pop();
    else if (c.files.length) c.files.pop();
    else if (c.commits.length) c.commits.pop();
    else break;
  }
  return c;
}

/** Odczyt karty z dysku: kształt sprawdzony pole po polu; zły plik = null (karta powstaje od nowa). */
export function parseCard(text: string, id: string): AgentCard | null {
  let j: any;
  try { j = JSON.parse(text); } catch { return null; }
  if (!j || typeof j !== "object" || j.v !== 1 || j.id !== id) return null;
  const str = (x: unknown, max: number) => (typeof x === "string" ? cleanField(x, max) : "");
  const strs = (x: unknown, n: number, max: number) => (Array.isArray(x) ? x.filter((s) => typeof s === "string").slice(0, n).map((s) => cleanField(s, max)) : []);
  const int = (x: unknown) => (typeof x === "number" && Number.isSafeInteger(x) && x >= 0 ? x : 0);
  const c = emptyCard(id);
  c.rev = int(j.rev); c.at = int(j.at); c.turns = int(j.turns);
  c.sig = typeof j.sig === "string" ? j.sig.slice(0, 40) : "";
  c.lang = j.lang === "pl" || j.lang === "en" ? j.lang : "";
  c.provider = j.provider === "codex" ? "codex" : "claude";
  c.model = str(j.model, 60); c.project = str(j.project, 80); c.branch = str(j.branch, 80);
  c.files = strs(j.files, CARD_FILES_MAX, 160); c.commits = strs(j.commits, CARD_COMMITS_MAX, 12); c.links = strs(j.links, CARD_LINKS_MAX, 200);
  c.sources = Array.isArray(j.sources) ? j.sources.filter((s: any) => s && Number.isSafeInteger(s.from) && Number.isSafeInteger(s.to) && s.from >= 0 && s.to >= s.from)
    .slice(-CARD_SOURCES_MAX).map((s: any) => ({ from: s.from, to: s.to })) : [];
  c.cursor = j.cursor && Number.isSafeInteger(j.cursor.ino) && Number.isSafeInteger(j.cursor.offset) && j.cursor.offset >= 0
    ? { ino: j.cursor.ino, offset: j.cursor.offset } : null;
  c.kind = CARD_KINDS.includes(j.kind) ? j.kind : "working";
  c.facts = j.facts === "secret" || j.facts === "private" ? j.facts : null;
  if (!c.facts) {
    c.topic = str(j.topic, CARD_LIMITS.topic); c.goal = str(j.goal, CARD_LIMITS.goal);
    c.done = strs(j.done, CARD_LIMITS.doneItems, CARD_LIMITS.doneItem); c.now = str(j.now, CARD_LIMITS.now);
    c.wants = str(j.wants, CARD_LIMITS.wants); c.nudge = str(j.nudge, CARD_LIMITS.nudge);
  }
  return c;
}

const OPEN_FLAGS = fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL | (fsConstants.O_NOFOLLOW ?? 0);

/** Karty na dysku. Pamięć podręczna w procesie; zapisy jednej karty idą po kolei. Błąd dysku nie przerywa czytania. */
export class CardStore {
  private cache = new Map<string, AgentCard>();
  private seq = 0;
  private chain: Promise<unknown> = Promise.resolve();
  constructor(readonly dir: string) {}

  path(id: string): string { return join(this.dir, `${id}.json`); }

  async get(id: string): Promise<AgentCard | null> {
    if (!isCardId(id)) return null;
    const hit = this.cache.get(id);
    if (hit) return hit;
    const r = await readLayerFile(this.path(id), CARD_MAX_BYTES * 2);
    if (!r.ok) return null;
    const c = parseCard(r.text, id);
    if (c) this.cache.set(id, c);
    return c;
  }

  /** Karta z pamięci (bez dysku), do widoku wiersza. */
  peek(id: string): AgentCard | null { return this.cache.get(id) ?? null; }

  /** Czeka na zapisy, które już są w kolejce. */
  flush(): Promise<void> { return this.chain.then(() => undefined, () => undefined); }

  put(card: AgentCard): Promise<AgentCard> {
    const fitted = fitCard(card);
    this.cache.set(fitted.id, fitted);
    const next = this.chain.then(() => this.write(fitted)).then(() => fitted, () => fitted);
    this.chain = next;
    return next;
  }

  /** Karta robocza znika (sesja trafiła do archiwum pracy). Idzie w tej samej kolejce co zapisy. */
  remove(id: string): Promise<void> {
    if (!isCardId(id)) return Promise.resolve();
    this.cache.delete(id);
    const next = this.chain.then(() => unlink(this.path(id)).catch(() => undefined));
    this.chain = next;
    return next;
  }

  private async write(card: AgentCard): Promise<void> {
    if (!isCardId(card.id)) return;
    await this.dirSafe();
    const tmp = join(this.dir, `.tmp-${process.pid}-${++this.seq}-${randomBytes(4).toString("hex")}`);
    let fd: FileHandle | null = null;
    try {
      fd = await open(tmp, OPEN_FLAGS, 0o600);
      await fd.writeFile(JSON.stringify(card) + "\n", "utf8");
      await fd.close(); fd = null;
      await rename(tmp, this.path(card.id));
    } catch {
      if (fd) await fd.close().catch(() => undefined);
      await unlink(tmp).catch(() => undefined);
    }
  }

  private async dirSafe(): Promise<void> {
    try { await mkdir(this.dir, { recursive: true, mode: 0o700 }); } catch { /* sprawdzone niżej */ }
    const st = await lstat(this.dir);
    if (!st.isDirectory()) throw new Error("cards-not-dir");
    if ((st.mode & 0o777) !== 0o700) await chmod(this.dir, 0o700);
  }
}

/** Stan „kiedy Glauka czytała” do widoku karty. `needs-claude`: sesja Codexa u osoby bez Claude Code (Glauka czyta przez
 *  `claude -p`), bez czytania na żądanie. */
export type CardReadState = "fresh" | "stale" | "reading" | "none" | "limit" | "secret" | "private" | "codex" | "needs-claude";

export interface CardView {
  id: string;
  state: CardReadState;
  /** Tury, których Glauka nie przeczytała (stan `stale`). */
  behind: number;
  /** Koniec limitu (stan `limit`), ms. */
  resumesAt: number | null;
  limit: "hour" | "day" | "session" | null;
  card: Omit<AgentCard, "cursor" | "sig" | "nudge"> | null;
}

/** Karta do wysłania aplikacji: bez kursora, sygnatury i `nudge`; karta z samych faktów bez pól modelu. */
export function cardForView(c: AgentCard | null): CardView["card"] {
  if (!c) return null;
  const { cursor: _c, sig: _s, nudge: _n, ...rest } = c;
  return c.facts ? { ...rest, topic: "", goal: "", done: [], now: "", wants: "" } : rest;
}
