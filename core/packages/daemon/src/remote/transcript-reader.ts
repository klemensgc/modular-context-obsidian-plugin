/** Telefon, krok 1 (kontrakt §3.1, §3.2, §3.8): bezpieczne otwarcie pliku sesji i czytanie linii porcjami.
 *
 *  - Ścieżka: `sid` z wyrażenia, nazwa pliku = `<sid>.jsonl`, `realpath` pod `realpath(<root>)`, otwarcie
 *    `O_RDONLY | O_NOFOLLOW`, `fstat` = zwykły plik. Każdy błąd = `TranscriptUnavailable("no-file")`; ścieżka nigdy
 *    nie trafia do komunikatu.
 *  - Czytanie od końca i w przód porcjami po 256 KiB; nigdy cały plik w pamięci. Budżet na żądanie: 32 MiB i 800 ms.
 *    Linia dłuższa niż 8 MiB jest pomijana bez parsowania (`long: true`). Pętla zdarzeń dostaje oddech po każdej porcji.
 *  - Zakres czytania kończy się na rozmiarze z `fstat` przy otwarciu; niepełna ostatnia linia nie jest zwracana.
 *  - Kursor `c1.<klucz>.<offset>`: klucz = 8 hex SHA-256 z `<dev>:<ino>:<birthtimeMs>`; ważny, gdy klucz się zgadza,
 *    `offset ≤ end` i bajt przed `offset` to `\n` (albo `offset = 0`). */
import { createHash } from "node:crypto";
import { constants } from "node:fs";
import { lstat, open, realpath, stat, type FileHandle } from "node:fs/promises";
import { basename, sep } from "node:path";

export const CHUNK = 256 * 1024;
export const READ_BUDGET_BYTES = 32 * 1024 * 1024;
export const READ_BUDGET_MS = 800;
export const LINE_MAX_BYTES = 8 * 1024 * 1024;

export const SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;
const CURSOR_RE = /^c1\.([0-9a-f]{8})\.(\d{1,15})$/;

export type UnavailableReason = "codex" | "no-session" | "no-file";
export class TranscriptUnavailable extends Error {
  constructor(readonly reason: UnavailableReason) { super(`transcript-unavailable:${reason}`); }
}
export class CursorStale extends Error { constructor() { super("cursor-stale"); } }

export interface Budget { bytes: number; deadline: number; signal?: AbortSignal; read: number; exhausted: boolean }
export const newBudget = (signal?: AbortSignal, bytes = READ_BUDGET_BYTES, ms = READ_BUDGET_MS, now = Date.now()): Budget =>
  ({ bytes, deadline: now + ms, signal, read: 0, exhausted: false });
const spent = (b: Budget) => b.read >= b.bytes || Date.now() >= b.deadline || b.signal?.aborted === true;
const breathe = () => new Promise<void>((r) => setImmediate(r));

export interface Line { start: number; end: number; bytes: Buffer | null }

export class TranscriptFile {
  private constructor(readonly fh: FileHandle, readonly size: number, readonly key: string, readonly ino: number) {}

  /** Otwiera plik sesji po wszystkich sprawdzeniach (§3.1). `root` = katalog sesji (`~/.claude/projects`). */
  static async open(root: string, path: string | null, sid: string): Promise<TranscriptFile> {
    if (!path || !SID_RE.test(sid) || basename(path) !== `${sid}.jsonl`) throw new TranscriptUnavailable("no-file");
    let fh: FileHandle | null = null;
    try {
      const realRoot = await realpath(root);
      const real = await realpath(path);
      if (!real.startsWith(realRoot + sep) || basename(real) !== `${sid}.jsonl`) throw new Error("outside");
      // Typ sprawdzany przed otwarciem: FIFO bez pisarza zawiesiłoby open() (wątek puli libuv i miejsce współbieżności).
      const pre = await lstat(real);
      if (!pre.isFile()) throw new Error("not-file");
      fh = await open(real, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
      const st = await fh.stat({ bigint: false });
      if (!st.isFile()) throw new Error("not-file");
      // O_NOFOLLOW chroni tylko ostatni człon: katalog pośredni podmieniony między sprawdzeniem a open() = inny plik.
      if (st.dev !== pre.dev || st.ino !== pre.ino) throw new Error("swapped");
      // I po open(): ścieżka nadal wskazuje ten sam plik (podmiana po otwarciu = inny plik pod nazwą sesji).
      const post = await stat(real);
      if (post.dev !== st.dev || post.ino !== st.ino) throw new Error("swapped");
      const key = createHash("sha256").update(`${st.dev}:${st.ino}:${st.birthtimeMs}`).digest("hex").slice(0, 8);
      return new TranscriptFile(fh, st.size, key, st.ino);
    } catch {
      await fh?.close().catch(() => undefined);
      throw new TranscriptUnavailable("no-file");
    }
  }

  close(): Promise<void> { return this.fh.close().catch(() => undefined); }

  cursor(offset: number): string { return `c1.${this.key}.${offset}`; }

  /** Offset z kursora po sprawdzeniu ważności; zły kształt = null (400), nieważny = CursorStale (409). */
  async offsetOf(cursor: unknown): Promise<number | null> {
    if (typeof cursor !== "string") return null;
    const m = CURSOR_RE.exec(cursor);
    if (!m) return null;
    const off = Number(m[2]);
    if (m[1] !== this.key || off > this.size) throw new CursorStale();
    if (off === 0) return 0;
    const b = Buffer.alloc(1);
    const { bytesRead } = await this.fh.read(b, 0, 1, off - 1);
    if (bytesRead !== 1 || b[0] !== 0x0a) throw new CursorStale();
    return off;
  }

  /** Koniec ostatniej pełnej linii (≤ size). Czyta od końca najwyżej do znalezienia `\n`, w budżecie. */
  async lastComplete(budget: Budget): Promise<number> {
    let pos = this.size;
    const buf = Buffer.alloc(Math.min(CHUNK, Math.max(1, this.size)));
    while (pos > 0) {
      if (spent(budget)) { budget.exhausted = true; return 0; }
      const len = Math.min(buf.length, pos);
      const { bytesRead } = await this.fh.read(buf, 0, len, pos - len);
      budget.read += bytesRead;
      const i = buf.subarray(0, bytesRead).lastIndexOf(0x0a);
      if (i >= 0) return pos - len + i + 1;
      pos -= len;
    }
    return 0;
  }

  /** Linie kończące się przed `end` (koniec pełnej linii), od najnowszej wstecz. Za długa linia: `bytes:null`.
   *  Po wyczerpaniu budżetu generator kończy się i ustawia `budget.exhausted`. */
  async *backward(end: number, budget: Budget): AsyncGenerator<Line> {
    let pos = end;
    let carry: Buffer[] = [];
    let carryLen = 0;
    let lineEnd = end; // koniec (bez \n) linii zbieranej w `carry`
    let tooLong = false;
    const buf = Buffer.alloc(CHUNK);
    // Pierwszy bajt przed `end` to `\n` kończący ostatnią linię — pomijamy go.
    let skipNl = end > 0;
    while (pos > 0) {
      if (spent(budget)) { budget.exhausted = true; return; }
      const len = Math.min(CHUNK, pos);
      const { bytesRead } = await this.fh.read(buf, 0, len, pos - len);
      if (bytesRead !== len) { budget.exhausted = true; return; }
      budget.read += len;
      const base = pos - len;
      let hi = len; // granica (wyłączna) bieżącego fragmentu w buforze
      if (skipNl) {
        if (buf[len - 1] === 0x0a) { hi = len - 1; lineEnd = base + hi; }
        skipNl = false;
      }
      for (;;) {
        const nl = buf.subarray(0, hi).lastIndexOf(0x0a);
        const from = nl + 1;
        if (!tooLong) {
          carry.unshift(Buffer.from(buf.subarray(from, hi)));
          carryLen += hi - from;
          if (carryLen > LINE_MAX_BYTES) { tooLong = true; carry = []; carryLen = 0; }
        }
        if (nl < 0) break;
        const start = base + from;
        yield { start, end: lineEnd, bytes: tooLong ? null : Buffer.concat(carry, carryLen) };
        carry = []; carryLen = 0; tooLong = false;
        lineEnd = base + nl;
        hi = nl;
      }
      pos = base;
      await breathe();
    }
    if (carryLen > 0 || tooLong) yield { start: 0, end: lineEnd, bytes: tooLong ? null : Buffer.concat(carry, carryLen) };
  }

  /** Pełne linie od `from` (początek linii) do `limit` (≤ size), w przód. Niepełna linia na końcu nie jest zwracana. */
  async *forward(from: number, budget: Budget, limit = this.size): AsyncGenerator<Line> {
    let pos = from;
    let carry: Buffer[] = [];
    let carryLen = 0;
    let lineStart = from;
    let tooLong = false;
    const buf = Buffer.alloc(CHUNK);
    while (pos < limit) {
      if (spent(budget)) { budget.exhausted = true; return; }
      const len = Math.min(CHUNK, limit - pos);
      const { bytesRead } = await this.fh.read(buf, 0, len, pos);
      if (bytesRead !== len) { budget.exhausted = true; return; }
      budget.read += len;
      let lo = 0;
      for (;;) {
        const nl = buf.subarray(lo, len).indexOf(0x0a);
        const to = nl < 0 ? len : lo + nl;
        if (!tooLong) {
          carry.push(Buffer.from(buf.subarray(lo, to)));
          carryLen += to - lo;
          if (carryLen > LINE_MAX_BYTES) { tooLong = true; carry = []; carryLen = 0; }
        }
        if (nl < 0) break;
        yield { start: lineStart, end: pos + to, bytes: tooLong ? null : Buffer.concat(carry, carryLen) };
        carry = []; carryLen = 0; tooLong = false;
        lineStart = pos + to + 1;
        lo = to + 1;
      }
      pos += len;
      await breathe();
    }
  }

  /** Dokładnie jedna linia spod `offset` (musi być początkiem linii). null = brak, za długa albo zły offset. */
  async lineAt(offset: number, budget: Budget): Promise<Line | null> {
    if (!Number.isSafeInteger(offset) || offset < 0 || offset >= this.size) return null;
    if (offset > 0) {
      const b = Buffer.alloc(1);
      const { bytesRead } = await this.fh.read(b, 0, 1, offset - 1);
      if (bytesRead !== 1 || b[0] !== 0x0a) return null;
    }
    for await (const l of this.forward(offset, budget)) return l.bytes ? l : null;
    return null;
  }
}
