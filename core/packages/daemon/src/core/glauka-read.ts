/** Czytanie dla Glauki: pliki wskazane w wiadomości człowieka i historia pracy (`work/`) w rozmowie.
 *
 *  Pliki. Ścieżkę wyciąga kod wyłącznie z tekstu, który napisał człowiek (nigdy z odpowiedzi modelu, karty agenta ani
 *  wpisu archiwum). Najwyżej 3 pliki, każdy ≤ 256 KB, razem ≤ 6 000 znaków po masce. Strefy liczone na ścieżce
 *  rzeczywistej (`realpath`), więc dowiązanie ani `..` nie wyprowadzają poza korzeń:
 *  - `free`: katalog projektu z rejestru albo notatki Glauki — czytane od razu;
 *  - `ask`: reszta katalogu domowego — dopiero po stuknięciu człowieka w kartę prośby (jednorazowa, 10 min);
 *  - `never`: foldery prywatne i finansowe, klucze, hasła, konfiguracja, `Library`, `~/.claude`, `~/.codex`, reszta
 *    `~/.modular-context`, nazwy wyglądające na sekret oraz wszystko poza katalogiem domowym i korzeniami.
 *  Plik wskazany przez kartę agenta („plik, który napisał Landing”) jest zawsze tylko prośbą do zatwierdzenia.
 *  Dowiązanie, które wychodzi poza korzeń swojej ścieżki słownej, nigdy nie jest `free`; karta pokazuje wtedy obie ścieżki
 *  („web/form.ts → ~/Documents/contract.md”). Plik z więcej niż jednym dowiązaniem twardym też nie jest `free` (jego
 *  pozostałych nazw nie znamy), tylko prośbą z dopiskiem; odmowa, gdy którakolwiek znana ścieżka jest na liście „nigdy”.
 *  Otwarcie z `O_NOFOLLOW | O_NONBLOCK`, porównanie dev/ino z `lstat`: potok nazwany, katalog, dowiązanie podmienione
 *  po sprawdzeniu i plik ponad limit nie są czytane.
 *
 *  Historia. Kod wybiera do 3 wpisów po projekcie, czasie i słowach, dokłada dwa indeksy złożone z odczytanych wpisów
 *  (każdy ≤ 3 000 znaków). Treść wpisów pochodzi z transkryptów, więc idzie do modelu zamaskowana, między ogranicznikami
 *  z losowym tokenem, a odnośniki pod odpowiedzią składa kod z identyfikatorów wpisów. */
import { constants as fsConstants } from "node:fs";
import { lstat, open, realpath, stat, type FileHandle } from "node:fs/promises";
import { randomBytes } from "node:crypto";
import { basename, isAbsolute, join, relative, resolve, sep } from "node:path";
import { maskAll } from "./pii-mask";
import { looksPrivate } from "./glauka-prompts-sources";
import { factsTitle, type WorkEntry } from "./work-archive";

export const READ_FILES_MAX = 3;
export const READ_FILE_BYTES = 256 * 1024;
export const READ_CHARS = 6_000;
export const READ_REQUEST_TTL_MS = 10 * 60_000;
export const READ_REQUESTS_MAX = 16;
export const HISTORY_ENTRIES = 3;
export const HISTORY_INDEX_CHARS = 3_000;
/** Ciąg dłuższy niż tyle znaków skopiowany z przeczytanej treści do promptu dla agenta = prompt odrzucony. */
export const VERBATIM_CHARS = 40;

// ── ścieżki z wiadomości ─────────────────────────────────────────────────────────────────────────

const TEXT_EXT = /\.(md|markdown|txt|json|jsonl|ya?ml|toml|ini|cfg|conf|csv|tsv|log|ts|tsx|js|mjs|cjs|jsx|swift|py|rb|go|rs|java|kt|c|h|cc|cpp|hpp|m|sh|zsh|bash|html|css|scss|sql|xml|plist)$/i;

/** Ścieżka podana przez człowieka: `explicit` = `~/`, `./`, `/…/…` albo człon z rozszerzeniem tekstowym (`TEXT_EXT`) po
 *  ukośniku; inaczej słowo, które jest ścieżką tylko wtedy, gdy plik istnieje w projekcie albo w notatkach. `loose` = słowo
 *  z ukośnikiem bez rozszerzenia tekstowego („client/server”, „24/7”, „and/or”, „/compact”, „1.5/2.0”, „v2.1/v2.2”,
 *  „e.g./i.e.”): nie zajmuje miejsca w limicie 3 plików. */
export interface AskedPath { text: string; explicit: boolean; loose?: true }

/** Najwięcej słów z ukośnikiem bez rozszerzenia branych pod uwagę w jednej wiadomości (poza limitem 3 plików). */
const LOOSE_MAX = 6;

/** Ścieżki z tekstu człowieka (najwyżej 3 plus słowa `loose`, bez adresów URL). Sama nazwa bez rozszerzenia tekstowego nie
 *  jest ścieżką. */
export function pathsInMessage(message: string): AskedPath[] {
  const out: AskedPath[] = [];
  let counted = 0, loose = 0;
  for (const raw of String(message ?? "").split(/\s+/)) {
    const t = raw.replace(/^[("'`„“‘[<]+/, "").replace(/[)"'`”’\]>.,;:!?]+$/, "");
    if (!t || t.length > 1024 || /:\/\//.test(t) || /^[a-z][a-z0-9+.-]*:/i.test(t)) continue;
    let p: AskedPath | null = null;
    const last = t.split("/").pop() ?? "";
    if (/^(~\/|\.\/)[^\s]+$/.test(t) && t !== "~/" && t !== "./") p = { text: t, explicit: true };
    else if (/^\/[^\s]+$/.test(t)) p = /^\/[^/]+$/.test(t) && !TEXT_EXT.test(t) ? { text: t, explicit: false, loose: true } : { text: t, explicit: true };
    else if (/^[A-Za-z0-9_.@-]+(\/[A-Za-z0-9_.@ -]+)+$/.test(t) && !t.startsWith("..")) p = TEXT_EXT.test(last) ? { text: t, explicit: true } : { text: t, explicit: false, loose: true };
    else if (/^[A-Za-z0-9_][A-Za-z0-9_.-]*$/.test(t) && TEXT_EXT.test(t)) p = { text: t, explicit: false };
    if (!p || out.some((x) => x.text === p!.text)) continue;
    if (p.loose) { if (loose >= LOOSE_MAX) continue; loose++; } else counted++;
    out.push(p);
    if (counted >= READ_FILES_MAX) break;
  }
  return out;
}

/** „Plik, który napisał / zmienił X”: człowiek pyta o pliki agenta bez podania ścieżki. */
export function asksForAgentFile(message: string): boolean {
  return /\b(file|files|plik|pliki|pliku|plików|plikach)\b/i.test(String(message ?? ""));
}

// ── strefy ───────────────────────────────────────────────────────────────────────────────────────

export interface ReadRoots { home: string; projects: readonly string[]; notes: string | null }
export type ReadZone = "free" | "ask" | "never";
export type RefuseWhy = "private" | "outside" | "missing" | "not-file" | "too-large" | "not-text";

const NEVER_SEGMENT = new Set(["prywatne", "_finance", "_network", "team-private", ".ssh", ".aws", ".gnupg", ".config", ".netrc", ".npmrc",
  ".git-credentials", ".git", ".claude", ".codex", "keychains", ".docker", ".kube", ".password-store"]);
const NEVER_NAME = [/\.p12$/i, /\.pfx$/i, /\.kdbx?$/i, /^1password/i, /\.1pux$/i, /\.opvault$/i, /^\.env/i, /\.pem$/i, /\.key$/i,
  /^id_(rsa|dsa|ecdsa|ed25519)/i, /credential/i, /secret/i, /\.sqlite/i, /\.keychain/i, /password/i, /token/i];

const under = (p: string, root: string) => p === root || p.startsWith(root.endsWith(sep) ? root : root + sep);
async function real(p: string): Promise<string | null> { try { return await realpath(p); } catch { return null; } }

interface Resolved { home: string; homeReal: string; projects: string[]; notes: string | null }
async function resolveRoots(r: ReadRoots): Promise<Resolved> {
  const homeReal = (await real(r.home)) ?? r.home;
  const projects: string[] = [];
  for (const p of r.projects) { if (typeof p !== "string" || !isAbsolute(p)) continue; const x = await real(p); if (x && x !== "/" && x !== homeReal) projects.push(x); }
  return { home: r.home, homeReal, projects, notes: r.notes ? await real(r.notes) : null };
}

/** Odmowa po samej ścieżce: człony z listy „nigdy”, nazwy wyglądające na sekret, `Library` i `.modular-context` w domu
 *  (notatki Glauki są wyjątkiem), folder wyglądający na prywatny. */
function neverPath(p: string, r: Resolved): boolean {
  if (r.notes && under(p, r.notes)) return segments(relative(r.notes, p)).some(neverSegment);
  for (const h of [r.homeReal, r.home]) {
    if (!under(p, h)) continue;
    const segs = segments(relative(h, p));
    if (segs[0] === "Library" || segs[0] === ".modular-context") return true;
    if (segs.some(neverSegment)) return true;
    return looksPrivate(relative(h, p));
  }
  const root = r.projects.find((x) => under(p, x));
  if (root) return segments(relative(root, p)).some(neverSegment) || looksPrivate(relative(root, p));
  return true;
}
const segments = (rel: string) => rel.split(sep).filter(Boolean);
const neverSegment = (s: string) => NEVER_SEGMENT.has(s.toLowerCase()) || NEVER_NAME.some((re) => re.test(s));

/** Korzeń (projekt albo notatki), w którym leży ścieżka słowna: najkrótszy przedrostek, którego ścieżka rzeczywista jest
 *  korzeniem. Dowiązanie dalej w ścieżce nie zmienia korzenia, więc plik rzeczywisty musi zostać pod nim. */
async function lexicalRoot(lexical: string, roots: readonly string[]): Promise<string | null> {
  const parts = lexical.split(sep);
  for (let i = 2; i <= parts.length; i++) {
    const pre = parts.slice(0, i).join(sep);
    if (roots.includes(pre)) return pre;
    const x = await real(pre);
    if (x && roots.includes(x)) return x;
  }
  return null;
}

/** Strefa ścieżki rzeczywistej i ścieżki słownej (obie muszą przejść odmowę). `free` tylko wtedy, gdy plik rzeczywisty
 *  leży w tym samym korzeniu co ścieżka słowna: dowiązanie wychodzące poza swój korzeń (także do innego projektu) = prośba. */
function zoneOf(lexical: string, realP: string, lexRoot: string | null, r: Resolved): ReadZone {
  if (neverPath(lexical, r) || neverPath(realP, r)) return "never";
  if (r.projects.some((x) => under(realP, x)) || (r.notes && under(realP, r.notes))) return lexRoot !== null && under(realP, lexRoot) ? "free" : "ask";
  if (under(realP, r.homeReal)) return "ask";
  return "never";
}

/** Etykieta do pokazania człowiekowi: `~/…` w domu, inaczej nazwa pliku z katalogiem projektu. */
export function pathLabel(p: string, home: string, roots: readonly string[] = []): string {
  if (under(p, home)) return "~/" + relative(home, p);
  const root = roots.find((x) => under(p, x));
  return root ? join(basename(root), relative(root, p)) : basename(p);
}

/** `label` = to, co zobaczy człowiek: ścieżka pliku, który zostanie przeczytany, a gdy różni się od podanej — obie
 *  („web/form.ts → ~/Documents/contract.md”). Odmowa pokazuje tylko ścieżkę podaną. `hardLinks` = plik ma inne nazwy. */
export type Classified =
  | { kind: "free" | "ask"; real: string; label: string; dev: number; ino: number; hardLinks?: true }
  | { kind: "refuse"; why: RefuseWhy; label: string };

/** Strefa jednej ścieżki podanej przez człowieka (bez czytania treści). Ścieżka względna: pierwszy istniejący plik w
 *  katalogach projektów, potem w notatkach (bez wyjścia `..` ponad korzeń). */
export async function classifyPath(asked: AskedPath, roots: ReadRoots): Promise<Classified> {
  const r = await resolveRoots(roots);
  const t = asked.text;
  let lexical: string | null = null;
  if (t.startsWith("~/")) lexical = resolve(r.home, t.slice(2));
  else if (t.startsWith("/")) lexical = resolve(t);
  else {
    for (const root of [...r.projects, ...(r.notes ? [r.notes] : [])]) {
      const c = resolve(root, t);
      if (!under(c, root)) continue;
      try { await lstat(c); lexical = c; break; } catch { /* następny korzeń */ }
    }
    // `..` ponad korzeń: ścieżka liczona od pierwszego korzenia i oceniana jak każda inna (nigdy strefa bez pytania).
    if (!lexical && t.split("/").includes("..") && r.projects[0]) lexical = resolve(r.projects[0], t);
    if (!lexical) return { kind: "refuse", why: "missing", label: t };
  }
  const show = (p: string) => under(p, r.home) ? pathLabel(p, r.home, r.projects) : pathLabel(p, r.homeReal, r.projects);
  const shown = show(lexical);
  let st;
  try { st = await lstat(lexical); } catch { return { kind: "refuse", why: "missing", label: shown }; }
  const realP = st.isSymbolicLink() ? await real(lexical) : (await real(lexical)) ?? lexical;
  if (!realP) return { kind: "refuse", why: "missing", label: shown };
  const lexRoot = await lexicalRoot(lexical, [...r.projects, ...(r.notes ? [r.notes] : [])]);
  let zone = zoneOf(lexical, realP, lexRoot, r);
  if (zone === "never") return { kind: "refuse", why: under(realP, r.homeReal) || r.projects.some((x) => under(realP, x)) ? "private" : "outside", label: shown };
  let rst;
  try { rst = await lstat(realP); } catch { return { kind: "refuse", why: "missing", label: shown }; }
  if (!rst.isFile()) return { kind: "refuse", why: "not-file", label: shown };
  if (rst.size > READ_FILE_BYTES) return { kind: "refuse", why: "too-large", label: shown };
  // Dowiązania twarde: pozostałych nazw pliku nie da się sprawdzić, więc nigdy odczyt bez pytania.
  const hardLinks = rst.nlink > 1;
  if (hardLinks && zone === "free") zone = "ask";
  const target = show(realP);
  return { kind: zone, real: realP, label: target === shown ? target : `${shown} → ${target}`, dev: rst.dev, ino: rst.ino, ...(hardLinks ? { hardLinks: true as const } : {}) };
}

/** Treść pliku po masce; `dev`/`ino` muszą się zgadzać z chwilą sprawdzenia (podmiana po sprawdzeniu = odmowa).
 *  `single` = odczyt bez zgody: plik, który w międzyczasie dostał drugie dowiązanie twarde, nie jest czytany. */
export async function readChecked(realP: string, dev: number, ino: number, maxChars: number, single = false): Promise<{ ok: true; text: string; clipped: boolean } | { ok: false; why: RefuseWhy }> {
  let fh: FileHandle | null = null;
  try {
    fh = await open(realP, fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0));
    const st = await fh.stat();
    if (!st.isFile() || st.dev !== dev || st.ino !== ino) return { ok: false, why: "not-file" };
    if (single && st.nlink > 1) return { ok: false, why: "not-file" };
    if (st.size > READ_FILE_BYTES) return { ok: false, why: "too-large" };
    const buf = Buffer.alloc(READ_FILE_BYTES + 1);
    let n = 0;
    for (;;) { const { bytesRead } = await fh.read(buf, n, buf.length - n, null); if (bytesRead <= 0) break; n += bytesRead; if (n > READ_FILE_BYTES) break; }
    if (n > READ_FILE_BYTES) return { ok: false, why: "too-large" };
    const data = buf.subarray(0, n);
    if (data.includes(0)) return { ok: false, why: "not-text" };
    let text: string;
    try { text = new TextDecoder("utf-8", { fatal: true }).decode(data).replace(/^﻿/, ""); } catch { return { ok: false, why: "not-text" }; }
    text = maskAll(text);
    const clipped = text.length > maxChars;
    return { ok: true, text: clipped ? text.slice(0, Math.max(0, maxChars)) : text, clipped };
  } catch { return { ok: false, why: "not-file" }; } finally { await fh?.close().catch(() => undefined); }
}

/** Słowa odmowy dla człowieka (wiersz pod odpowiedzią). */
export function refuseWords(why: RefuseWhy): string {
  switch (why) {
    case "private": return "private folder, never read";
    case "outside": return "outside your home folder";
    case "missing": return "not found";
    case "not-file": return "not a regular file";
    case "too-large": return "over 256 KB";
    case "not-text": return "not a text file";
  }
}

// ── prośby o odczyt (karta „Read …?”) ───────────────────────────────────────────────────────────

export interface ReadRequest {
  id: string; conversationId: string; message: string; surface: "widget" | "module" | null; at: number;
  real: string; label: string; dev: number; ino: number; why: ReadAskWhy;
}
/** Skąd prośba: `outside` = poza projektami i notatkami, `card` = plik z karty agenta, `link` = plik z innymi dowiązaniami twardymi. */
export type ReadAskWhy = "outside" | "card" | "link";

/** Prośby czekające na stuknięcie człowieka: jednorazowe, 10 min, tylko w swojej rozmowie, najwyżej 16 naraz. */
export class ReadRequests {
  private readonly map = new Map<string, ReadRequest>();
  constructor(private readonly now: () => number) {}

  add(r: Omit<ReadRequest, "id" | "at">): ReadRequest {
    this.sweep();
    while (this.map.size >= READ_REQUESTS_MAX) this.map.delete(this.map.keys().next().value!);
    const req: ReadRequest = { ...r, id: "r_" + randomBytes(12).toString("hex"), at: this.now() };
    this.map.set(req.id, req);
    return req;
  }

  /** Zabiera prośbę (drugie użycie, inna rozmowa albo po 10 min = null). */
  take(id: unknown, conversationId: string): ReadRequest | null {
    this.sweep();
    if (typeof id !== "string") return null;
    const r = this.map.get(id);
    if (!r || r.conversationId !== conversationId) return null;
    this.map.delete(id);
    return r;
  }

  drop(id: unknown): boolean { return typeof id === "string" && this.map.delete(id); }
  clear(): void { this.map.clear(); }
  private sweep(): void { const t = this.now(); for (const [k, v] of this.map) if (t - v.at > READ_REQUEST_TTL_MS) this.map.delete(k); }
}

// ── ograniczniki i filtr dosłownych ciągów ───────────────────────────────────────────────────────

export function fenceToken(): string { return randomBytes(9).toString("hex"); }
/** Tekst między ogranicznikami z tokenem; token w treści traci znaczenie. */
export function fenced(tag: "WORK" | "FILE", tok: string, text: string): string {
  return `<<<${tag}-${tok}\n${text.split(tok).join("·")}\n${tag}-${tok}>>>`;
}

const squash = (s: string) => s.replace(/\s+/g, " ").trim().toLowerCase();
/** Czy prompt niesie ciąg dłuższy niż 40 znaków skopiowany z przeczytanej treści (po zwinięciu białych znaków). */
export function copiesVerbatim(prompt: string, sources: readonly string[]): boolean {
  const p = squash(prompt);
  const n = VERBATIM_CHARS + 1;
  if (p.length < n || !sources.length) return false;
  const grams = new Set<string>();
  for (const s of sources) { const t = squash(s); for (let i = 0; i + n <= t.length; i++) grams.add(t.slice(i, i + n)); }
  for (let i = 0; i + n <= p.length; i++) if (grams.has(p.slice(i, i + n))) return true;
  return false;
}

// ── historia pracy ───────────────────────────────────────────────────────────────────────────────

const STOP = new Set(["what", "did", "we", "do", "the", "and", "with", "about", "that", "this", "from", "have", "were", "was", "when", "which",
  "work", "worked", "working", "yesterday", "today", "last", "week", "month", "history", "earlier", "before", "happened", "done", "they",
  "there", "your", "our", "co", "robiliśmy", "zrobiliśmy", "wczoraj", "dziś", "dzisiaj", "było", "się", "działo", "historia", "ostatnio"]);
const words = (s: string) => (s.toLowerCase().match(/[\p{L}\p{N}]{4,}/gu) ?? []).filter((w) => !STOP.has(w));

/** Projekty archiwum nazwane w wiadomości (slug albo nazwa, ≥ 3 znaki, po granicy słowa). */
export function namedProjects(message: string, entries: readonly Pick<WorkEntry, "project" | "projectSlug">[]): string[] {
  const t = " " + String(message ?? "").toLowerCase() + " ";
  const out: string[] = [];
  for (const e of entries) {
    if (out.includes(e.projectSlug)) continue;
    for (const n of new Set([e.projectSlug, e.project.toLowerCase(), e.projectSlug.replace(/-/g, " ")])) {
      if (n.length < 3) continue;
      const esc = n.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
      if (new RegExp(`(^|[^\\p{L}\\p{N}])${esc}([^\\p{L}\\p{N}]|$)`, "u").test(t)) { out.push(e.projectSlug); break; }
    }
  }
  return out;
}

export interface HistoryRange { from: number; to: number }

/** Wybór wpisów: zakres czasu (gdy podany) i projekt (gdy nazwany) zawężają; wśród reszty wygrywa trafienie słów,
 *  potem nowszy. Bez żadnego trafienia (słowa, projekt, czas) lista jest pusta. */
export function pickEntries(entries: readonly WorkEntry[], message: string, opts: { projects?: string[]; range?: HistoryRange | null; max?: number } = {}): WorkEntry[] {
  const projects = opts.projects ?? [];
  // Słowa pytania bez nazw projektów: gdy coś zostaje („the phone app”), wpis musi trafić w słowo także przy zakresie.
  const named = new Set(projects.flatMap((p) => words(p.replace(/-/g, " ")).concat(p)));
  const want = words(message).filter((w) => !named.has(w));
  const range = opts.range ?? null;
  const scored = entries.filter((e) => (!projects.length || projects.includes(e.projectSlug)) && (!range || (e.ended >= range.from && e.ended < range.to)))
    .map((e) => {
      const hay = new Set(words([e.title, e.goal, e.open, e.agent, e.project, ...e.done].join(" ")));
      return { e, s: want.filter((w) => hay.has(w)).length };
    });
  const filtered = (projects.length > 0 || range !== null) && want.length === 0;
  return scored.filter((x) => filtered || x.s > 0).sort((a, b) => b.s - a.s || b.e.ended - a.e.ended).slice(0, opts.max ?? HISTORY_ENTRIES).map((x) => x.e);
}

const pad = (n: number) => String(n).padStart(2, "0");
export function dayOf(at: number): string { const d = new Date(at); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; }

/** Wpis dla modelu: wpis z samych faktów nie niesie pól modelu. Wszystko po masce. */
export function entryText(e: WorkEntry): string {
  const head = `id ${e.id} · ${e.projectSlug} · ${dayOf(e.ended)} · ${e.outcome} · agent ${maskAll(e.agent)} · ${e.turns} turns, ${e.files} files, ${e.commits} commits`;
  if (e.facts) return [head, `facts: ${e.facts} (no content kept)`].join("\n");
  return [head, `title: ${maskAll(e.title)}`, `goal: ${maskAll(e.goal) || "-"}`, ...e.done.map((d) => `done: ${maskAll(d)}`), `left open: ${maskAll(e.open) || "-"}`].join("\n");
}

const clipLines = (lines: string[], max: number) => { const out: string[] = []; let n = 0; for (const l of lines) { if (n + l.length + 1 > max) break; out.push(l); n += l.length + 1; } return out.join("\n"); };

/** Indeks całej historii (projekty z liczbami, 5 najnowszych) ≤ 3 000 znaków, złożony z odczytanych wpisów. */
export function workIndexText(entries: readonly WorkEntry[]): string {
  const by = new Map<string, number>();
  for (const e of entries) by.set(e.projectSlug, (by.get(e.projectSlug) ?? 0) + 1);
  const lines = ["projects:", ...[...by.entries()].sort((a, b) => b[1] - a[1]).map(([p, n]) => `- ${p}: ${n} entr${n === 1 ? "y" : "ies"}`), "latest:",
    ...entries.slice(0, 5).map((e) => `- ${e.id} · ${dayOf(e.ended)} · ${e.outcome} · ${e.projectSlug} · ${e.facts ? "facts only" : maskAll(e.title)}`)];
  return clipLines(lines, HISTORY_INDEX_CHARS);
}

/** Indeks projektu (linie „id · data · wynik · tytuł”, najnowsze pierwsze) ≤ 3 000 znaków. */
export function projectIndexText(entries: readonly WorkEntry[], slug: string): string {
  return clipLines(entries.filter((e) => e.projectSlug === slug).map((e) => `- ${e.id} · ${dayOf(e.ended)} · ${e.outcome} · ${e.facts ? "facts only" : maskAll(e.title)}`), HISTORY_INDEX_CHARS);
}

/** Odnośnik pod odpowiedzią: składa go kod z wpisu (temat z wpisu, nie z odpowiedzi modelu). Wpis z samych faktów ma
 *  tytuł z liczb, nigdy z metryczki pliku (tę może dopisać każdy, kto pisze w notatkach). */
export interface GlaukaLink { kind: "work"; id: string; title: string; outcome: string; ended: number; project: string; facts: boolean }
export interface GlaukaAllLink { kind: "all"; count: number }
export function linkOf(e: WorkEntry): GlaukaLink {
  return { kind: "work", id: e.id, title: (e.facts ? factsTitle(e.turns, e.files) : e.title).slice(0, 120), outcome: e.outcome, ended: e.ended, project: e.projectSlug, facts: e.facts !== null };
}

/** Zdanie o źródle odpowiedzi, złożone przez kod. */
export function sourceSentence(o: { entries: number; projectIndex: string | null; workIndex: boolean; files: string[] }): string | null {
  const parts: string[] = [];
  if (o.entries > 0) parts.push(`${o.entries} work entr${o.entries === 1 ? "y" : "ies"}`);
  if (o.projectIndex) parts.push(`the ${o.projectIndex} index`);
  else if (o.workIndex && !o.entries) parts.push("the work index");
  const hist = parts.length ? "from " + parts.join(" and ") : "";
  const files = o.files.length ? "read " + o.files.join(", ") : "";
  return [hist, files].filter(Boolean).join(" · ") || null;
}
