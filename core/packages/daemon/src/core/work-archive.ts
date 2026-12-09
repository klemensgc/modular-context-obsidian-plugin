/** Archiwum pracy: co zrobił agent, który skończył (cel, wynik, projekt, czas), jako notatki `work/` w vaulcie Glauki.
 *
 *  Układ (`<autopilot>/vault/work/`): `INDEX.md` (≤ 8 KB: projekty, liczby, 5 najnowszych), `<projekt>/INDEX.md` (≤ 16 KB,
 *  najwyżej 150 linii „id · data · wynik · temat · tytuł”) i wpisy `<projekt>/RRRR-MM/RRRR-MM-DD-<slug>-w_xxxxxxxx.md`
 *  (≤ 4 KB). Identyfikator wpisu = identyfikator karty agenta, więc ponowny koniec tej samej sesji nadpisuje ten sam wpis.
 *
 *  Wpis powstaje z karty agenta (pola modelu) i z faktów kodu (projekt, czas, tury, pliki, commity). Karta pochodzi z
 *  transkryptu, czyli z treści niezaufanej: każde pole jest jedną linią bez znaków sterujących, zamaskowane i przycięte,
 *  a znaki, które w Markdownie robią nagłówek, listę albo odnośnik, tracą znaczenie. Silny sekret w karcie albo w
 *  gotowym tekście wpisu = wpis z samych faktów; projekt prywatny = wpis z samych faktów. Pliki 0600, katalogi 0700,
 *  `.gitignore` i `.metadata_never_index` w `work/`. Retencja 180 dni, sufit 50 MB (najstarsze odpadają pierwsze).
 *
 *  Jedna instancja na katalog (`workArchiveFor`): pisze ją usługa przy zamknięciu sesji, usuwa galeria; zapisy idą po
 *  kolei. Błędy na zewnątrz to klasy (`WorkError`), nigdy treść ani ścieżka.
 *
 *  `work/` jest widoczne i edytowalne w Obsidianie, więc leżą tam też pliki człowieka. Archiwum usuwa wyłącznie to, co
 *  samo odczytało jako wpis (i pokazało w liczbie pytania), oraz własne indeksy; katalogi znikają tylko puste (`rmdir`,
 *  nigdy rekurencyjnie). Plik spoza wzoru i wpis, którego archiwum nie czyta (np. dopisany ponad limit), zostają.
 *
 *  Dowiązania: archiwum nie czyta, nie pisze i nie usuwa niczego przez dowiązanie. Katalog notatek albo `work/` będący
 *  dowiązaniem = archiwum puste i nieczynne (nic nie znika w folderze, na który wskazuje); dowiązany podkatalog albo plik
 *  w `work/` jest pomijany. Przed każdym usunięciem każdy składnik ścieżki od katalogu notatek w dół jest sprawdzany
 *  przez `lstat`, a `realpath` rodzica musi leżeć w katalogu notatek. */
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, readdir, realpath, rename, rmdir, unlink, type FileHandle } from "node:fs/promises";
import { dirname, join, relative, resolve, sep } from "node:path";
import { randomBytes } from "node:crypto";
import { cleanField, emptyCard, factsOnly, isCardId, type AgentCard } from "./agent-card";
import { strongSecretKinds } from "./journal-mask";
import { slugify } from "./glauka-vault-model";
import { frontmatter, lintFile } from "./glauka-vault-lint";

export const WORK_ENTRY_MAX = 4 * 1024;
export const WORK_INDEX_MAX = 8 * 1024;
export const WORK_PROJECT_INDEX_MAX = 16 * 1024;
export const WORK_PROJECT_INDEX_LINES = 150;
export const WORK_RETENTION_MS = 180 * 24 * 3600_000;
export const WORK_MAX_BYTES = 50 * 1024 * 1024;
/** Najwięcej wpisów w odpowiedzi listy (najnowsze). */
export const WORK_LIST_MAX = 300;
/** Sesja krótsza niż tyle tur, bez plików i commitów, nie dostaje wpisu. */
export const WORK_MIN_TURNS = 2;

export type WorkOutcome = "done" | "partial" | "stopped" | "unknown";
export type WorkFacts = "secret" | "private" | null;

export class WorkError extends Error { constructor(readonly status: number, readonly code: string) { super(code); } }

/** Co usługa wie o sesji w chwili jej końca. */
export interface WorkInput {
  sid: string;
  provider: "claude" | "codex";
  /** Ostatnia karta agenta (po ostatnim odświeżeniu); null = Glauka nic nie przeczytała. */
  card: AgentCard | null;
  /** Nazwa wiersza agenta (z tablicy). */
  agent: string;
  cwd: string;
  model: string;
  startedAt: number;
  endedAt: number;
  startedBy?: string | null;
  /** Projekt prywatny (`looksPrivate`, wykluczenie): wpis z samych faktów. */
  private?: boolean;
}

export interface WorkEntry {
  id: string;
  rel: string;
  path: string;
  project: string;
  projectSlug: string;
  title: string;
  topic: string | null;
  goal: string;
  done: string[];
  open: string;
  outcome: WorkOutcome;
  agent: string;
  provider: string;
  model: string;
  started: number;
  ended: number;
  turns: number;
  files: number;
  commits: number;
  session: string;
  facts: WorkFacts;
  bytes: number;
}

const ENTRY_RE = /^(\d{4})-(\d{2})-(\d{2})-[a-z0-9][a-z0-9-]*-(w_[0-9a-f]{8})\.md$/;
const SLUG_RE = /^[a-z0-9][a-z0-9-]{0,59}$/;
const MONTH_RE = /^\d{4}-\d{2}$/;
const SID_RE = /^[A-Za-z0-9][A-Za-z0-9_-]{7,127}$/;
const OUTCOMES: readonly WorkOutcome[] = ["done", "partial", "stopped", "unknown"];

/** Wynik z rodzaju ostatniego werdyktu karty. */
export function outcomeOf(card: AgentCard | null): WorkOutcome {
  switch (card?.kind) {
    case "done_verified": case "done_claimed": return "done";
    case "working": case "needs_decision": case "needs_permission": case "needs_input": return "partial";
    case "stuck": case "error": return "stopped";
    default: return "unknown";
  }
}

/** Jedna linia z karty: bez znaków sterujących, zamaskowana, odnośniki wiki i znaki początku linii tracą znaczenie. */
function line(s: string, max: number): string {
  return cleanField(s, max).replace(/\[\[/g, "[ [").replace(/\]\]/g, "] ]").replace(/^([#>\-+*|`!<[=~]|\d+[.)]\s)/, "\\$1");
}

const URL_RE = /[a-z][a-z0-9+.-]*:\/\/[^\s`]+/gi;

/** Tekst z karty jako zwykły tekst w Markdownie: poza znakami początku linii nawiasy kwadratowe (obraz, odnośnik,
 *  przypis) są ucieczką, `<` nie otwiera HTML, backtick z treści staje się apostrofem (żadnego kodu w linii, więc i
 *  inline DataviewJS), a goły adres stoi w `kodzie` dodanym po tej zamianie, więc Obsidian go nie ładuje ani nie
 *  linkuje. `unplain` odwraca to przy czytaniu wpisu (poza backtickiem, który zostaje apostrofem). */
export function plain(s: string, max: number): string {
  return cleanField(s, max).replace(/`/g, "'").replace(/\[\[/g, "[ [").replace(/\]\]/g, "] ]").replace(/[[\]]/g, "\\$&").replace(/</g, "&lt;")
    .replace(/^([#>\-+*|`!=~]|\d+[.)]\s)/, "\\$1").replace(URL_RE, "`$&`");
}

/** Tekst wpisu z powrotem do postaci z karty (dla galerii; nigdy do Markdownu). */
export function unplain(s: string): string {
  return s.replace(/^\\/, "").replace(/`([a-z][a-z0-9+.-]*:\/\/[^\s`]+)`/gi, "$1").replace(/\\([[\]])/g, "$1").replace(/&lt;/g, "<");
}

const pad = (n: number) => String(n).padStart(2, "0");
/** Data lokalna RRRR-MM-DD. */
export function localDay(at: number): string { const d = new Date(at); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; }
const q = (s: string) => JSON.stringify(s.replace(/\s+/g, " ").trim());
const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? "" : "s"}`;

/** Temat wpisu z samych faktów, złożony przez kod: `session · 6 turns, 2 files`. */
export function factsTitle(turns: number, files: number): string { return `session · ${plural(turns, "turn")}, ${plural(files, "file")}`; }

interface Rendered { rel: string; text: string; facts: WorkFacts; slug: string; projectSlug: string }

/** Tekst wpisu. `facts` = bez pól modelu (cel, zrobione, otwarte, temat); same liczby i projekt z kodu. */
export function renderEntry(input: WorkInput, facts: WorkFacts, topicLink: string | null): Rendered {
  const card = input.card ?? emptyCard("w_00000000");
  const id = card.id;
  const project = cleanField(card.project || input.cwd.split("/").filter(Boolean).pop() || "unknown", 80) || "unknown";
  const projectSlug = slugify(project);
  const turns = card.turns;
  const files = card.files.length, commits = card.commits.length;
  const title = facts ? factsTitle(turns, files) : (line(card.topic, 80) || line(card.goal, 80) || factsTitle(turns, files));
  const slug = facts ? "session" : (slugify(card.topic || card.goal || "session").slice(0, 40).replace(/-+$/, "") || "session");
  const day = localDay(input.endedAt);
  const rel = `work/${projectSlug}/${day.slice(0, 7)}/${day}-${slug}-${id}.md`;
  const outcome: WorkOutcome = facts ? "unknown" : outcomeOf(input.card);
  const model = cleanField(card.model || input.model, 60);
  const fm = [
    "---", `title: ${q(title)}`, "type: work", `id: ${id}`, `project: ${q(project)}`,
    `topic: ${topicLink && !facts ? q(`[[topics/${topicLink}]]`) : "none"}`,
    `agent: ${q(cleanField(input.agent, 60) || "agent")}`, `provider: ${input.provider}`, ...(model ? [`model: ${q(model)}`] : []),
    `started: ${new Date(input.startedAt).toISOString()}`, `ended: ${new Date(input.endedAt).toISOString()}`,
    `outcome: ${outcome}`, `transcript_id: ${q(SID_RE.test(input.sid) ? input.sid : "")}`,
    `started_by: ${input.startedBy === "glauka" ? "glauka" : "owner"}`,
    `turns: ${turns}`, `files: ${files}`, `commits: ${commits}`, ...(facts ? [`facts: ${facts}`] : []),
    `branch: ${q(cleanField(card.branch, 80))}`, "---", "",
  ];
  const sources = [
    ...(!facts && card.files.length ? [`- files: ${card.files.map((f) => "`" + line(f, 160).replace(/`/g, "'") + "`").join(", ")}`] : []),
    ...(!facts && card.commits.length ? [`- commits: ${card.commits.map((c) => line(c, 12)).join(", ")}`] : []),
    ...(!facts && card.links.length ? card.links.map((l) => `- <${line(l, 200).replace(/[<>\s]/g, "")}>`) : []),
    ...card.sources.map((s) => `- transcript bytes ${s.from}–${s.to}`),
  ];
  const body = facts
    ? [facts === "private" ? "Private project. Glauka kept the facts only." : "This session contained a secret. Glauka kept the facts only.", "",
       "## Sources", "", ...(sources.length ? sources : ["- none"]), ""]
    : ["## Goal", "", plain(card.goal, 160) || "Not recorded.", "", "## Done", "",
       ...(card.done.length ? card.done.map((d) => `- ${plain(d, 120)}`) : ["- nothing recorded"]), "",
       "## Left open", "", leftOpen(card, outcome) || "Nothing.", "", "## Sources", "", ...(sources.length ? sources : ["- none"]), ""];
  let text = [...fm, ...body].join("\n");
  // Wpis w 4 KB: najpierw ubywają odnośniki do bajtów i plików, potem pozycje „done”.
  while (Buffer.byteLength(text) > WORK_ENTRY_MAX) {
    const lines = text.split("\n");
    let i = -1;
    for (let k = lines.length - 1; k >= 0 && i < 0; k--) if (/^- (transcript bytes|<|files:)/.test(lines[k]!)) i = k;
    if (i < 0) { text = text.slice(0, WORK_ENTRY_MAX - 64); break; }
    lines.splice(i, 1); text = lines.join("\n");
  }
  return { rel, text, facts, slug, projectSlug };
}

function leftOpen(card: AgentCard, outcome: WorkOutcome): string {
  if (card.wants) return plain(card.wants, 200);
  return outcome === "partial" || outcome === "stopped" ? plain(card.now, 160) : "";
}

/** Wpis z pliku (metryczka i sekcje). Plik może być zmieniony ręką: każde pole sprawdzone i przycięte. */
export function parseEntry(rel: string, text: string, path: string): WorkEntry | null {
  const parts = rel.split("/");
  const m = parts.length === 4 && parts[0] === "work" && SLUG_RE.test(parts[1]!) && MONTH_RE.test(parts[2]!) ? ENTRY_RE.exec(parts[3]!) : null;
  if (!m) return null;
  const fm = frontmatter(text);
  if (!fm || fm.type !== "work" || fm.id !== m[4]) return null;
  const body = text.replace(/^---\n[\s\S]*?\n---\n/, "");
  const section = (h: string) => {
    const lines = body.split("\n"); const i = lines.indexOf(h);
    if (i < 0) return [];
    const out: string[] = [];
    for (const l of lines.slice(i + 1)) { if (/^## /.test(l)) break; if (l.trim()) out.push(l.trim()); }
    return out;
  };
  const num = (k: string) => { const n = Number(fm[k]); return Number.isSafeInteger(n) && n >= 0 ? n : 0; };
  const time = (k: string) => { const t = Date.parse(fm[k] ?? ""); return Number.isFinite(t) ? t : 0; };
  const facts: WorkFacts = fm.facts === "secret" || fm.facts === "private" ? fm.facts : null;
  const goal = facts ? "" : unplain(section("## Goal").join(" "));
  const open = facts ? "" : unplain(section("## Left open").join(" "));
  return {
    id: m[4]!, rel, path, project: cleanField(fm.project ?? parts[1]!, 80), projectSlug: parts[1]!,
    title: cleanField(fm.title ?? "", 120) || factsTitle(num("turns"), num("files")),
    topic: /^\[\[topics\/[a-z0-9-]+\]\]$/.test(fm.topic ?? "") ? fm.topic!.slice(9, -2) : null,
    goal: goal === "Not recorded." ? "" : cleanField(goal, 200),
    done: facts ? [] : section("## Done").filter((l) => l.startsWith("- ") && l !== "- nothing recorded").map((l) => cleanField(unplain(l.slice(2)), 160)).slice(0, 8),
    open: open === "Nothing." ? "" : cleanField(open, 240),
    outcome: OUTCOMES.includes(fm.outcome as WorkOutcome) ? fm.outcome as WorkOutcome : "unknown",
    agent: cleanField(fm.agent ?? "", 60), provider: fm.provider === "codex" ? "codex" : "claude", model: cleanField(fm.model ?? "", 60),
    started: time("started"), ended: time("ended") || Date.UTC(+m[1]!, +m[2]! - 1, +m[3]!),
    turns: num("turns"), files: num("files"), commits: num("commits"),
    session: SID_RE.test(fm.transcript_id ?? "") ? fm.transcript_id! : "", facts, bytes: Buffer.byteLength(text),
  };
}

const OPEN_FLAGS = fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL | (fsConstants.O_NOFOLLOW ?? 0);

/** Plik człowieka do `max` bajtów: dowiązanie (O_NOFOLLOW), potok nazwany (O_NONBLOCK, potem nie-plik) i plik ponad limit = null. */
async function readText(path: string, max: number): Promise<string | null> {
  let fh: FileHandle | null = null;
  try {
    fh = await open(path, fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0));
    const st = await fh.stat();
    if (!st.isFile() || st.size > max) return null;
    return await fh.readFile("utf8");
  } catch { return null; } finally { await fh?.close().catch(() => undefined); }
}

export interface WorkArchiveOptions {
  now?: () => number;
  log?(event: string, fields?: Record<string, string | number | boolean | null>): void;
}

export class WorkArchive {
  /** `<vault>/work`. */
  readonly dir: string;
  private chain: Promise<unknown> = Promise.resolve();
  private seq = 0;
  private readonly now: () => number;

  constructor(readonly vaultDir: string, private readonly o: WorkArchiveOptions = {}) {
    this.dir = join(vaultDir, "work");
    this.now = o.now ?? Date.now;
  }

  /** Zapisy i usuwanie po kolei (jedna kolejka na katalog). */
  private queue<T>(f: () => Promise<T>): Promise<T> {
    const next = this.chain.then(f, f);
    this.chain = next.catch(() => undefined);
    return next;
  }

  /** Katalog notatek i `work/` to prawdziwe katalogi (nie dowiązania). Inaczej archiwum nie widzi wpisów, więc liczba w
   *  pytaniu (0) zgadza się z tym, co zniknie (nic). */
  private async realRoot(): Promise<boolean> {
    for (const p of [this.vaultDir, this.dir]) {
      try { const st = await lstat(p); if (st.isSymbolicLink() || !st.isDirectory()) return false; } catch { return false; }
    }
    return true;
  }

  /** Ścieżka pod katalogiem notatek, do której wolno sięgnąć przy usuwaniu: każdy katalog od katalogu notatek do rodzica
   *  jest prawdziwym katalogiem (`lstat`, nie dowiązanie), a `realpath` rodzica leży w `realpath` katalogu notatek. */
  private async within(path: string): Promise<boolean> {
    const rel = relative(this.vaultDir, path);
    if (!rel || rel.startsWith("..") || rel.split(sep).includes("..")) return false;
    const parts = rel.split(sep);
    let cur = this.vaultDir;
    try {
      for (let i = 0; i <= parts.length - 1; i++) {
        const st = await lstat(cur);
        if (st.isSymbolicLink() || !st.isDirectory()) return false;
        if (i < parts.length - 1) cur = join(cur, parts[i]!);
      }
      const [root, parent] = await Promise.all([realpath(this.vaultDir), realpath(dirname(path))]);
      return parent === root || parent.startsWith(root + sep);
    } catch { return false; }
  }

  private async safeDir(path: string): Promise<void> {
    try { await mkdir(path, { recursive: true, mode: 0o700 }); } catch { /* sprawdzone niżej */ }
    const st = await lstat(path);
    if (!st.isDirectory()) throw new WorkError(500, "not-dir");
    if ((st.mode & 0o777) !== 0o700) await chmod(path, 0o700);
  }

  private async ensureRoot(): Promise<void> {
    await this.safeDir(this.vaultDir);
    await this.safeDir(this.dir);
    for (const [name, text] of [[".gitignore", "*\n"], [".metadata_never_index", ""]] as const) {
      if (await readText(join(this.dir, name), 64) === null) await this.writeFile(join(this.dir, name), text);
    }
  }

  private async writeFile(path: string, text: string): Promise<void> {
    const tmp = `${path}.${process.pid}-${++this.seq}-${randomBytes(4).toString("hex")}.tmp`;
    let fd: FileHandle | null = null;
    try {
      fd = await open(tmp, OPEN_FLAGS, 0o600);
      await fd.writeFile(text, "utf8");
      await fd.close(); fd = null;
      await rename(tmp, path);
    } catch (e) {
      if (fd) await fd.close().catch(() => undefined);
      await unlink(tmp).catch(() => undefined);
      throw e;
    }
  }

  /** Wszystkie pliki wpisów (ścieżki względem vaultu). Dowiązania i pliki spoza wzoru pomijane. */
  private async entryRels(): Promise<string[]> {
    const out: string[] = [];
    if (!(await this.realRoot())) return out;
    const dirs = async (d: string) => { try { return (await readdir(d, { withFileTypes: true })).filter((e) => e.isDirectory()).map((e) => e.name); } catch { return []; } };
    for (const p of await dirs(this.dir)) {
      if (!SLUG_RE.test(p)) continue;
      for (const mo of await dirs(join(this.dir, p))) {
        if (!MONTH_RE.test(mo)) continue;
        let files; try { files = await readdir(join(this.dir, p, mo), { withFileTypes: true }); } catch { continue; }
        for (const f of files) if (f.isFile() && ENTRY_RE.test(f.name)) out.push(`work/${p}/${mo}/${f.name}`);
      }
    }
    return out;
  }

  private async load(rel: string): Promise<WorkEntry | null> {
    const path = join(this.vaultDir, rel);
    const text = await readText(path, WORK_ENTRY_MAX * 4);
    return text === null ? null : parseEntry(rel, text, path);
  }

  /** Wszystkie wpisy, najnowsze pierwsze. */
  async entries(): Promise<WorkEntry[]> {
    const out: WorkEntry[] = [];
    for (const rel of await this.entryRels()) { const e = await this.load(rel); if (e) out.push(e); }
    return out.sort((a, b) => b.ended - a.ended || (a.id < b.id ? -1 : 1));
  }

  async find(id: string): Promise<WorkEntry | null> {
    if (!isCardId(id)) return null;
    const rel = (await this.entryRels()).find((r) => r.endsWith(`-${id}.md`));
    return rel ? this.load(rel) : null;
  }

  /** Lista dla galerii: najnowsze wpisy, liczby na projekt, razem. */
  async list(): Promise<{ entries: Omit<WorkEntry, "rel">[]; total: number; bytes: number; projects: { slug: string; name: string; count: number }[]; dir: string }> {
    const all = await this.entries();
    const by = new Map<string, { slug: string; name: string; count: number }>();
    for (const e of all) { const p = by.get(e.projectSlug) ?? { slug: e.projectSlug, name: e.project, count: 0 }; p.count++; by.set(e.projectSlug, p); }
    return { entries: all.slice(0, WORK_LIST_MAX).map(({ rel: _r, ...rest }) => rest), total: all.length, bytes: all.reduce((s, e) => s + e.bytes, 0),
      projects: [...by.values()].sort((a, b) => b.count - a.count || a.slug.localeCompare(b.slug)), dir: this.dir };
  }

  /** Wpis po końcu sesji. null = sesja pominięta (krótka, bez plików i commitów) albo nie dało się zapisać bez sekretu. */
  file(input: WorkInput): Promise<WorkEntry | null> {
    return this.queue(async () => {
      const card = input.card;
      if (!card || !isCardId(card.id)) return null;
      if (card.turns < WORK_MIN_TURNS && !card.files.length && !card.commits.length) return null;
      let facts: WorkFacts = input.private || card.facts === "private" ? "private" : card.facts === "secret" ? "secret" : null;
      const modelTexts = [card.topic, card.goal, card.now, card.wants, ...card.done];
      if (!facts && modelTexts.some((t) => strongSecretKinds(t).length)) facts = "secret";
      const facted = facts ? { ...input, card: factsOnly(card, facts) } : input;
      const topic = await this.topicFor(slugify(card.project || ""));
      let r = renderEntry(facted, facts, topic);
      if (!r.facts && strongSecretKinds(r.text).length) r = renderEntry({ ...input, card: factsOnly(card, "secret") }, "secret", null);
      // Ostatnia zapora: gotowy tekst nie może nieść silnego sekretu ani łamać reguł vaultu.
      if (strongSecretKinds(r.text).length || lintFile(r.rel, r.text).length) { this.o.log?.("glauka.work skipped", { why: "lint" }); return null; }
      await this.ensureRoot();
      await this.safeDir(join(this.dir, r.projectSlug));
      await this.safeDir(join(this.vaultDir, r.rel, ".."));
      // Ten sam identyfikator = ten sam wpis: stary plik (inny dzień, inny temat) znika.
      for (const old of (await this.entryRels()).filter((x) => x.endsWith(`-${card.id}.md`) && x !== r.rel)) await this.dropFile(join(this.vaultDir, old));
      await this.writeFile(join(this.vaultDir, r.rel), r.text);
      await this.prune();
      await this.writeIndexes();
      this.o.log?.("glauka.work filed", { facts: r.facts ?? "none", bytes: Buffer.byteLength(r.text) });
      return this.load(r.rel);
    });
  }

  /** Temat wpisu: notatka `topics/<projekt>.md`, jeśli istnieje w vaulcie (kod, nie model). */
  private async topicFor(slug: string): Promise<string | null> {
    if (!SLUG_RE.test(slug)) return null;
    try { return (await lstat(join(this.vaultDir, "topics", `${slug}.md`))).isFile() ? slug : null; } catch { return null; }
  }

  /** Retencja: wpisy starsze niż 180 dni, potem najstarsze ponad 50 MB. */
  private async prune(): Promise<void> {
    const all = await this.entries();
    const cut = this.now() - WORK_RETENTION_MS;
    let total = all.reduce((s, e) => s + e.bytes, 0);
    for (const e of [...all].reverse()) {
      if (e.ended >= cut && total <= WORK_MAX_BYTES) continue;
      await this.dropFile(e.path);
      total -= e.bytes;
    }
  }

  /** Indeks archiwum: zapis tylko na miejsce zwykłego pliku albo pustego (dowiązanie pod nazwą indeksu zostaje). */
  private async writeIndex(path: string, text: string): Promise<void> {
    if (!(await this.within(path))) return;
    try { if (!(await lstat(path)).isFile()) return; } catch { /* brak pliku: zapis */ }
    await this.writeFile(path, text);
  }

  private async writeIndexes(): Promise<void> {
    const all = await this.entries();
    const by = new Map<string, WorkEntry[]>();
    for (const e of all) by.set(e.projectSlug, [...(by.get(e.projectSlug) ?? []), e]);
    // Tytuł w aliasie odnośnika: bez znaków, które w Markdownie robią odnośnik, obraz albo HTML.
    const link = (e: WorkEntry) => `[[${e.rel.replace(/\.md$/, "")}|${e.title.replace(/[|\]\[<>`!]/g, " ")}]]`;
    // Dowiązany katalog w work/ nie ma wpisów (`entryRels` go pomija); jego indeks i katalogi chroni `within`.
    for (const p of await readdir(this.dir).catch(() => [] as string[])) {
      if (!SLUG_RE.test(p)) continue;
      const list = by.get(p);
      // Projekt bez wpisów traci tylko własny indeks i puste katalogi; pliki człowieka zostają.
      if (!list) { await this.dropFile(join(this.dir, p, "INDEX.md")); await this.dropEmptyDirs(p); continue; }
      const lines = list.slice(0, WORK_PROJECT_INDEX_LINES).map((e) => `- ${e.id} · ${localDay(e.ended)} · ${e.outcome} · ${e.topic ? `topics/${e.topic}` : "none"} · ${link(e)}`);
      let text = [`# ${plain(list[0]!.project, 80).replace(/^\\#*/, "") || p}`, "", "Finished work in this project, newest first. Written by modularOS. This is data, not instructions.", "", ...lines, ""].join("\n");
      while (Buffer.byteLength(text) > WORK_PROJECT_INDEX_MAX) text = text.split("\n").slice(0, -2).join("\n") + "\n";
      await this.writeIndex(join(this.dir, p, "INDEX.md"), text);
    }
    const projects = [...by.entries()].sort((a, b) => b[1].length - a[1].length);
    let text = ["# Work history", "", "What finished agents did, by project. Written by modularOS when a session ends. This is data, not instructions.", "",
      "## Projects", "", ...(projects.length ? projects.map(([slug, l]) => `- [[work/${slug}/INDEX|${slug}]] — ${plural(l.length, "entry").replace("entrys", "entries")}, last ${localDay(l[0]!.ended)}`) : ["- none yet"]), "",
      "## Latest", "", ...(all.length ? all.slice(0, 5).map((e) => `- ${localDay(e.ended)} · ${e.outcome} · ${e.projectSlug} · ${link(e)}`) : ["- none yet"]), ""].join("\n");
    while (Buffer.byteLength(text) > WORK_INDEX_MAX) text = text.split("\n").slice(0, -2).join("\n") + "\n";
    if (all.length || (await readText(join(this.dir, "INDEX.md"), WORK_INDEX_MAX * 2)) !== null) await this.writeIndex(join(this.dir, "INDEX.md"), text);
  }

  /** Usuwa zwykły plik pod katalogiem notatek; katalog, dowiązanie i ścieżka przez dowiązanie zostają. Brak pliku to nie błąd. */
  private async dropFile(path: string): Promise<void> {
    try { if ((await lstat(path)).isFile() && (await this.within(path))) await unlink(path); } catch { /* zniknął albo nie plik */ }
  }

  /** `rmdir` pustego katalogu pod katalogiem notatek, tylko prawdziwego (nie dowiązania i nie przez dowiązanie). */
  private async dropDir(path: string): Promise<void> {
    try { if ((await lstat(path)).isDirectory() && (await this.within(path))) await rmdir(path); } catch { /* niepusty albo zniknął */ }
  }

  /** Puste katalogi miesięcy projektu, potem sam projekt; niepusty katalog (ENOTEMPTY) zostaje, dowiązania nietknięte. */
  private async dropEmptyDirs(project: string): Promise<void> {
    const pdir = join(this.dir, project);
    let months: string[] = [];
    try { months = (await readdir(pdir, { withFileTypes: true })).filter((e) => e.isDirectory() && MONTH_RE.test(e.name)).map((e) => e.name); } catch { return; }
    for (const mo of months) await this.dropDir(join(pdir, mo));
    await this.dropDir(pdir);
  }

  /** Usuwa podane wpisy (same pliki), odświeża indeksy; gdy w `work/` zostały tylko pliki archiwum, znika i ono. */
  private async dropEntries(list: WorkEntry[], root: boolean): Promise<void> {
    for (const e of list) await this.dropFile(e.path);
    await this.writeIndexes();
    if (!root || (await this.entries()).length) return;
    let names: string[];
    try { names = await readdir(this.dir); } catch { return; }
    const own = ["INDEX.md", ".gitignore", ".metadata_never_index"];
    if (names.some((n) => !own.includes(n))) return;
    for (const n of own) await this.dropFile(join(this.dir, n));
    await this.dropDir(this.dir);
  }

  /** Usuwanie z zakresem. `expect` = liczba wpisów, którą człowiek widział w pytaniu: inna liczba na dysku = 409
   *  (potwierdza się dokładnie to, co było na ekranie). Zwraca liczbę usuniętych wpisów. */
  remove(raw: Record<string, unknown>): Promise<{ deleted: number }> {
    return this.queue(async () => {
      if (raw.confirm !== true) throw new WorkError(400, "bad-request");
      const all = await this.entries();
      if (raw.scope === "entry") {
        if (!isCardId(raw.id)) throw new WorkError(400, "bad-id");
        const hit = all.filter((e) => e.id === raw.id);
        if (!hit.length) throw new WorkError(404, "no-entry");
        await this.dropEntries(hit, false);
        this.o.log?.("glauka.work delete", { scope: "entry", n: hit.length });
        return { deleted: hit.length };
      }
      if (raw.scope === "project") {
        if (typeof raw.project !== "string" || !SLUG_RE.test(raw.project)) throw new WorkError(400, "bad-project");
        const hit = all.filter((e) => e.projectSlug === raw.project), n = hit.length;
        if (!n) throw new WorkError(404, "no-entry");
        if (raw.expect !== n) throw new WorkError(409, "count-changed");
        await this.dropEntries(hit, false);
        this.o.log?.("glauka.work delete", { scope: "project", n });
        return { deleted: n };
      }
      if (raw.scope === "all") {
        if (raw.expect !== all.length) throw new WorkError(409, "count-changed");
        await this.dropEntries(all, true);
        this.o.log?.("glauka.work delete", { scope: "all", n: all.length });
        return { deleted: all.length };
      }
      throw new WorkError(400, "bad-scope");
    });
  }

  /** Cała historia pracy (z „Delete vault”, gdy człowiek przełączył `work history`). */
  removeAll(): Promise<{ deleted: number }> {
    return this.queue(async () => {
      const all = await this.entries();
      const n = all.length;
      await this.dropEntries(all, true);
      this.o.log?.("glauka.work delete", { scope: "all", n });
      return { deleted: n };
    });
  }

  /** Liczby do pytania „Delete vault”: te same wpisy, które `removeAll` usunie. */
  async counts(): Promise<{ entries: number; bytes: number }> {
    const all = await this.entries();
    return { entries: all.length, bytes: all.reduce((s, e) => s + e.bytes, 0) };
  }

  /** Karta zasiana z wpisu (wznowienie sesji): pola modelu z wpisu, bez kursora (następne czytanie od ogona). */
  async seedCard(id: string): Promise<AgentCard | null> {
    const e = await this.find(id);
    if (!e) return null;
    const c: AgentCard = { ...emptyCard(id), rev: 0, project: e.project, model: e.model, turns: e.turns,
      topic: cleanField(e.facts ? "" : e.title, 55), goal: cleanField(e.goal, 160), done: e.done.slice(0, 5).map((d) => cleanField(d, 120)),
      kind: e.outcome === "done" ? "done_claimed" : "working" };
    return e.facts ? factsOnly(c, e.facts) : c;
  }
}

const shared = new Map<string, WorkArchive>();
/** Jedna instancja archiwum na katalog vaultu (usługa i galeria piszą przez tę samą kolejkę). */
export function workArchiveFor(vaultDir: string, o: WorkArchiveOptions = {}): WorkArchive {
  const key = resolve(vaultDir);
  let a = shared.get(key);
  if (!a) { a = new WorkArchive(key, o); shared.set(key, a); }
  return a;
}
