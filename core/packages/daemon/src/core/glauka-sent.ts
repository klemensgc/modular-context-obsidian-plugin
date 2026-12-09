/** GLAUKA-AUTOPILOT etap 1 (projekt §10 „Dziennik wysłanych”, §13 `POST /api/glauka/sent`): dziennik promptów, które Glauka
 *  wysłała (albo próbowała wysłać) po kliknięciu właściciela.
 *
 *  Plik `<autopilot>/log/sent-RRRR-MM.jsonl` (miesiąc w strefie Maca), katalog 0700, plik 0600, dopisywanie O_APPEND +
 *  O_NOFOLLOW (dowiązanie w miejscu pliku = odmowa). Wpis: czas, adresat (nazwa i id), skąd (rozmowa albo zrzut), wynik,
 *  powód odmowy, liczba poprawek i PEŁNY tekst promptu po `maskText`. Bez obrazu i bez nazwy okna — tych pól nie ma w typie.
 *  Odczyt: najnowsze najpierw, najwyżej 100, z bieżącego i wcześniejszych miesięcy (do 12 plików). Bez wywołań *Sync.
 *  Rotacja: nowy miesiąc = nowy plik 0600; przy pierwszym zapisie do pliku w tym procesie starsze niż 12 najnowszych
 *  miesięcy są kasowane (tylko pliki o nazwie `sent-RRRR-MM.jsonl`, zwykłe pliki; dowiązań nie rusza). */
import { constants as fsConstants } from "node:fs";
import { chmod, lstat, mkdir, open, readdir, unlink } from "node:fs/promises";
import { join } from "node:path";
import { maskText } from "./journal-mask";

export const SENT_LIST_MAX = 100;
/** Jeden plik miesiąca czytany najwyżej do tylu bajtów (ogon). */
const SENT_FILE_READ_MAX = 4 * 1024 * 1024;
const SENT_TEXT_MAX = 4000;
/** Rotacja (F3): jeden plik na miesiąc; przy pierwszym zapisie do nowego miesiąca zostaje najwyżej tyle najnowszych plików. */
export const SENT_KEEP_MONTHS = 12;
const SENT_NAME_RE = /^sent-(\d{4})-(\d{2})\.jsonl$/;
const APPEND_FLAGS = fsConstants.O_WRONLY | fsConstants.O_APPEND | fsConstants.O_CREAT | (fsConstants.O_NOFOLLOW ?? 0);
const READ_FLAGS = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);

/** Ostatnie `max` bajtów zwykłego pliku jako tekst; przy obciętym początku pierwsza (niepełna) linia odpada.
 *  Dowiązanie, nie-plik albo zły UTF-8 = null. */
async function readTail(path: string, max: number): Promise<string | null> {
  let fh;
  try { fh = await open(path, READ_FLAGS); } catch { return null; }
  try {
    const st = await fh.stat();
    if (!st.isFile()) return null;
    const start = Math.max(0, st.size - max);
    // Przy obciętym początku czytany jest też bajt przed ogonem: `\n` tam znaczy, że ogon zaczyna się od pełnej linii.
    const from = start > 0 ? start - 1 : 0;
    const buf = Buffer.alloc(st.size - from);
    let n = 0;
    while (n < buf.length) { const { bytesRead } = await fh.read(buf, n, buf.length - n, from + n); if (bytesRead <= 0) break; n += bytesRead; }
    let body = buf.subarray(0, n);
    if (start > 0) { const nl = body.indexOf(0x0a); body = nl < 0 ? body.subarray(n) : body.subarray(nl + 1); }
    try { return new TextDecoder("utf-8", { fatal: true }).decode(body); } catch { return null; }
  } catch { return null; }
  finally { await fh.close().catch(() => undefined); }
}

export type SentOrigin = "look" | "talk" | "advice";
export type SentOutcome = "sent" | "refused";
/** Wpis dziennika (wejście `append`). `text` jest maskowany przy zapisie, nie przy wywołaniu. */
export interface SentEntryInput { at: number; to: string; toId: string | null; origin: SentOrigin; outcome: SentOutcome; reason?: string; edits: number; text: string; via?: string }
/** Wpis w odpowiedzi `/api/glauka/sent` (§13: `{at, to, origin, outcome, edits, text}` + opcjonalne `toId`, `reason`). */
/** `via` (Agent Gallery 1B): nazwa doradcy, z którego opinii powstał szkic (`origin: "advice"`). */
export interface SentEntry { at: number; to: string; toId?: string; origin: SentOrigin; outcome: SentOutcome; reason?: string; edits: number; text: string; via?: string }

/** `sent-RRRR-MM.jsonl` dla chwili `at` (strefa Maca albo `tz`). */
export function sentFileName(at: number, tz?: string): string {
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone: tz, year: "numeric", month: "2-digit" }).formatToParts(new Date(at));
  const y = parts.find((p) => p.type === "year")?.value ?? "1970";
  const m = parts.find((p) => p.type === "month")?.value ?? "01";
  return `sent-${y}-${m}.jsonl`;
}

function clean(e: SentEntryInput): SentEntry {
  const out: SentEntry = { at: Math.round(e.at), to: maskText(String(e.to)).slice(0, 120), origin: e.origin === "look" || e.origin === "advice" ? e.origin : "talk",
    outcome: e.outcome === "sent" ? "sent" : "refused", edits: Math.max(0, Math.min(99, Math.floor(e.edits) || 0)),
    text: maskText(String(e.text)).slice(0, SENT_TEXT_MAX) };
  if (e.toId) out.toId = String(e.toId).slice(0, 200);
  if (e.reason) out.reason = String(e.reason).replace(/[^a-z0-9-]/g, "").slice(0, 40);
  if (e.via) out.via = maskText(String(e.via)).replace(/[\u0000-\u001F\u007F]/g, " ").slice(0, 32);
  return out;
}

function parseLine(line: string): SentEntry | null {
  let j: unknown;
  try { j = JSON.parse(line); } catch { return null; }
  if (!j || typeof j !== "object") return null;
  const o = j as Record<string, unknown>;
  if (typeof o.at !== "number" || typeof o.to !== "string" || typeof o.text !== "string" || typeof o.edits !== "number") return null;
  if (o.origin !== "look" && o.origin !== "talk" && o.origin !== "advice") return null;
  if (o.outcome !== "sent" && o.outcome !== "refused") return null;
  const out: SentEntry = { at: o.at, to: o.to, origin: o.origin, outcome: o.outcome, edits: o.edits, text: o.text };
  if (typeof o.toId === "string") out.toId = o.toId;
  if (typeof o.reason === "string") out.reason = o.reason;
  if (typeof o.via === "string") out.via = o.via.slice(0, 32);
  return out;
}

export class GlaukaSent {
  private chain: Promise<unknown> = Promise.resolve();
  /** Ostatni plik miesiąca, do którego pisał ten proces (zmiana = rotacja i przycięcie starych). */
  private lastFile: string | null = null;
  constructor(private readonly opts: { dir: string; tz?: string }) {}
  /** `<autopilot>/log`. */
  get dir(): string { return this.opts.dir; }

  /** Dopisuje wpis; błąd zapisu = false (wysyłka już się odbyła, dziennik jej nie cofa). Zapisy jeden po drugim. */
  append(e: SentEntryInput): Promise<boolean> {
    const line = JSON.stringify(clean(e)) + "\n";
    const next = this.chain.then(() => this.write(sentFileName(e.at, this.opts.tz), line));
    this.chain = next.catch(() => undefined);
    return next.then(() => true, () => false);
  }

  private async write(name: string, line: string): Promise<void> {
    await this.ensureDir();
    const fh = await open(join(this.opts.dir, name), APPEND_FLAGS, 0o600);
    try {
      const st = await fh.stat();
      if (!st.isFile()) throw new Error("not-file");
      if ((st.mode & 0o777) !== 0o600) await fh.chmod(0o600);
      await fh.writeFile(line, "utf8");
    } finally { await fh.close().catch(() => undefined); }
    if (this.lastFile !== name) { this.lastFile = name; await this.prune(); }
  }

  /** Zostawia `SENT_KEEP_MONTHS` najnowszych plików miesięcy. Nigdy nie rzuca. */
  async prune(): Promise<number> {
    let names: string[];
    try { names = (await readdir(this.opts.dir)).filter((x) => SENT_NAME_RE.test(x)).sort().reverse(); } catch { return 0; }
    let n = 0;
    for (const name of names.slice(SENT_KEEP_MONTHS)) {
      const p = join(this.opts.dir, name);
      try { const st = await lstat(p); if (!st.isFile()) continue; await unlink(p); n++; } catch { /* następna rotacja */ }
    }
    return n;
  }

  private async ensureDir(): Promise<void> {
    try { await mkdir(this.opts.dir, { recursive: true, mode: 0o700 }); } catch (e) { if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e; }
    const st = await lstat(this.opts.dir);
    if (!st.isDirectory()) throw new Error("not-dir");
    if ((st.mode & 0o777) !== 0o700) await chmod(this.opts.dir, 0o700);
  }

  /** Najnowsze najpierw, najwyżej `limit` (1..100). Brak katalogu = pusta lista. Złe linie są pomijane. */
  async list(limit = SENT_LIST_MAX): Promise<SentEntry[]> {
    await this.chain;
    const n = Math.max(1, Math.min(SENT_LIST_MAX, Math.floor(limit) || SENT_LIST_MAX));
    let names: string[];
    try { names = (await readdir(this.opts.dir)).filter((x) => SENT_NAME_RE.test(x)).sort().reverse().slice(0, 12); } catch { return []; }
    const out: SentEntry[] = [];
    for (const name of names) {
      const text = await readTail(join(this.opts.dir, name), SENT_FILE_READ_MAX);
      if (text === null) continue;
      const rows = text.split("\n").filter(Boolean).map(parseLine).filter((x): x is SentEntry => !!x);
      out.push(...rows.reverse());
      if (out.length >= n) break;
    }
    return out.sort((a, b) => b.at - a.at).slice(0, n);
  }
}
