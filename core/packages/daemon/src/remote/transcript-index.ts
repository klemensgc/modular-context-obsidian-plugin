/** Telefon, krok 1 (kontrakt §3.8 p. 8): indeks pliku sesji w pamięci — same offsety początków wiadomości, bez tekstu.
 *  Daje pole `earlier` („ile wiadomości jest przed `first`”). Rośnie przy kolejnych żądaniach własnym, małym budżetem
 *  (16 MiB / 150 ms na żądanie), więc nigdy nie blokuje odpowiedzi na dłużej. Najwyżej 4 pliki, 10 min bez użycia;
 *  kasowany przy zamknięciu furtki, przy zmianie klucza pliku (`ino`, czas utworzenia) i przy zmniejszeniu pliku.
 *  Plik powyżej 256 MB nie jest indeksowany (`earlier:null`). */
import { candidate, recordEvents, type Ev } from "./transcript";
import { newBudget, type TranscriptFile } from "./transcript-reader";

export const INDEX_MAX_FILES = 4;
export const INDEX_TTL_MS = 10 * 60_000;
export const INDEX_MAX_FILE_BYTES = 256 * 1024 * 1024;
const STEP_BYTES = 16 * 1024 * 1024;
const STEP_MS = 150;

interface Entry { key: string; size: number; scanned: number; starts: number[]; mid: string | null | undefined; lastUse: number }

export class TranscriptIndex {
  private readonly files = new Map<string, Entry>();
  constructor(private readonly now: () => number = Date.now) {}

  get size(): number { return this.files.size; }
  clear(): void { this.files.clear(); }

  private prune(): void {
    const t = this.now();
    for (const [k, e] of this.files) if (t - e.lastUse > INDEX_TTL_MS) this.files.delete(k);
  }

  /** Ile wiadomości leży przed `first`; null = indeks jeszcze nie sięga `first` albo plik za duży. Najpierw dobudowuje. */
  async earlier(slot: string, file: TranscriptFile, first: number, signal?: AbortSignal): Promise<number | null> {
    this.prune();
    if (file.size > INDEX_MAX_FILE_BYTES) { this.files.delete(slot); return null; }
    let e = this.files.get(slot);
    if (!e || e.key !== file.key || file.size < e.size) {
      e = { key: file.key, size: file.size, scanned: 0, starts: [], mid: undefined, lastUse: this.now() };
      this.files.delete(slot);
      while (this.files.size >= INDEX_MAX_FILES) this.files.delete(this.files.keys().next().value!);
      this.files.set(slot, e);
    }
    e.lastUse = this.now();
    e.size = file.size;
    if (e.scanned < first) await this.grow(e, file, signal);
    if (e.scanned < first) return null;
    let lo = 0, hi = e.starts.length;
    while (lo < hi) { const m = (lo + hi) >> 1; if (e.starts[m] < first) lo = m + 1; else hi = m; }
    return lo;
  }

  private async grow(e: Entry, file: TranscriptFile, signal?: AbortSignal): Promise<void> {
    const budget = newBudget(signal, STEP_BYTES, STEP_MS);
    for await (const l of file.forward(e.scanned, budget)) {
      if (l.bytes && l.bytes.length && candidate(l.bytes)) {
        let evs: Ev[] = [];
        try { evs = recordEvents(JSON.parse(l.bytes.toString("utf8"))); } catch { evs = []; }
        for (const ev of evs) {
          if (ev.t === "user") { e.starts.push(l.start); e.mid = undefined; }
          else if (ev.t === "agent") { if (ev.mid === null || ev.mid !== e.mid) e.starts.push(l.start); e.mid = ev.mid; }
          else if (ev.t === "tool" || ev.t === "note") e.mid = undefined;
        }
      }
      e.scanned = l.end + 1;
    }
  }
}
