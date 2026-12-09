/** Limity dzienne na instalację i pamięć wysłanych zgłoszeń.
 *
 *  `limits.json`: liczniki doby (UTC) — zdarzenia użycia, błędy, ten sam odcisk błędu, zgłoszenia.
 *  `k-sent.json`: identyfikatory wysłanych wierszy klasy K z ostatnich 30 dni (skopiowany wiersz z prawdziwą
 *  pieczęcią nie wyjdzie drugi raz).
 *
 *  Oba pliki są niezaufane: zły kształt = stan pusty. Wyzerowanie ich z zewnątrz daje najwyżej tyle, ile limit
 *  dzienny (liczniki) albo pozwala powtórzyć wiersz, którego kopię ktoś już ma; nie otwiera bramki. */
import { chmodSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { readRegularFile, writeFileAtomic } from "./safe-io";

export interface DailyCaps { usage: number; errors: number; perFingerprint: number; reports: number }
export const DEFAULT_DAILY_CAPS: DailyCaps = { usage: 500, errors: 50, perFingerprint: 5, reports: 20 };

export type Quota = "usage" | "errors" | "reports";

interface DailyState { day: string; usage: number; errors: number; reports: number; fp: Record<string, number> }

const DAY_MS = 24 * 60 * 60 * 1000;
const FP = /^[0-9a-f]{16}$/;
const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const count = (v: unknown) => (typeof v === "number" && Number.isSafeInteger(v) && v >= 0 ? v : 0);

function writeAtomic(dir: string, path: string, text: string): void {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  try { chmodSync(dir, 0o700); } catch {}
  writeFileAtomic(path, text);
}

/** Większy plik stanu jest traktowany jak zły kształt (nie jest wczytywany). */
const MAX_STATE_BYTES = 1024 * 1024;

function readJson(path: string): unknown {
  const text = readRegularFile(path, MAX_STATE_BYTES);
  if (text === null) return null;
  try { return JSON.parse(text); } catch { return null; }
}

export type DailyVerdict = "ok" | "cap" | "fingerprint";

/** Liczniki doby. `check` nie zmienia stanu; `commit` po udanej wysyłce. */
export class DailyLimits {
  private readonly path: string;
  private st: DailyState;

  constructor(private readonly dir: string, private readonly caps: DailyCaps = DEFAULT_DAILY_CAPS, private readonly now: () => number = Date.now) {
    this.path = join(dir, "limits.json");
    this.st = this.fresh();
  }

  private today(): string { return new Date(this.now()).toISOString().slice(0, 10); }
  private fresh(): DailyState { return { day: this.today(), usage: 0, errors: 0, reports: 0, fp: {} }; }

  /** Odczyt z pliku przed każdym przebiegiem nadawcy (inna doba albo zły kształt = zero). */
  load(): void {
    const o = readJson(this.path);
    if (!isObj(o) || o.day !== this.today()) { this.st = this.fresh(); return; }
    const fp: Record<string, number> = {};
    if (isObj(o.fp)) for (const [k, v] of Object.entries(o.fp)) if (FP.test(k)) fp[k] = count(v);
    this.st = { day: this.today(), usage: count(o.usage), errors: count(o.errors), reports: count(o.reports), fp };
  }

  /** Czy wiersz zmieści się w limicie, licząc razem z `pending` (wiersze już wybrane w tym przebiegu). */
  check(q: Quota, fingerprint: string | null, pending: { usage: number; errors: number; reports: number; fp: Map<string, number> }): DailyVerdict {
    if (this.st.day !== this.today()) this.st = this.fresh();
    const cap = q === "usage" ? this.caps.usage : q === "errors" ? this.caps.errors : this.caps.reports;
    if (this.st[q] + pending[q] >= cap) return "cap";
    if (q === "errors" && fingerprint) {
      if ((this.st.fp[fingerprint] ?? 0) + (pending.fp.get(fingerprint) ?? 0) >= this.caps.perFingerprint) return "fingerprint";
    }
    return "ok";
  }

  commit(q: Quota, fingerprint: string | null): void {
    if (this.st.day !== this.today()) this.st = this.fresh();
    this.st[q]++;
    if (q === "errors" && fingerprint && FP.test(fingerprint)) this.st.fp[fingerprint] = (this.st.fp[fingerprint] ?? 0) + 1;
  }

  save(): void {
    writeAtomic(this.dir, this.path, JSON.stringify(this.st) + "\n");
  }
}

/** Pamięć wysłanych identyfikatorów klasy K (30 dni). */
export class SentReports {
  private readonly path: string;
  private ids = new Map<string, number>();
  private static readonly TTL = 30 * DAY_MS;
  private static readonly MAX = 2000;
  private static readonly ID = /^[\w$-]{1,64}$/;

  constructor(private readonly dir: string, private readonly now: () => number = Date.now) {
    this.path = join(dir, "k-sent.json");
  }

  load(): void {
    const o = readJson(this.path);
    const next = new Map<string, number>();
    const t = this.now();
    if (isObj(o) && isObj(o.ids)) {
      for (const [k, v] of Object.entries(o.ids)) {
        if (SentReports.ID.test(k) && typeof v === "number" && Number.isFinite(v) && t - v < SentReports.TTL && v <= t + DAY_MS) next.set(k, v);
      }
    }
    // Wysłane w tym życiu procesu zostają, nawet gdy plik zniknął.
    for (const [k, v] of this.ids) if (t - v < SentReports.TTL) next.set(k, v);
    this.ids = next;
  }

  has(id: string): boolean { return this.ids.has(id); }

  add(id: string): void {
    this.ids.set(id, this.now());
    if (this.ids.size > SentReports.MAX) {
      const oldest = [...this.ids.entries()].sort((a, b) => a[1] - b[1]).slice(0, this.ids.size - SentReports.MAX);
      for (const [k] of oldest) this.ids.delete(k);
    }
  }

  save(): void {
    writeAtomic(this.dir, this.path, JSON.stringify({ ids: Object.fromEntries(this.ids) }) + "\n");
  }
}
