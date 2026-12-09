/** Filtr strumieniowy wyjścia polecenia (projekt.md §c): dokładna wartość oraz jej postaci base64,
 *  base64url, URL i hex → `[secret:NAME]`. Wartości krótsze niż 6 znaków nie są maskowane (za dużo
 *  fałszywych trafień). Bufor na granicy porcji: przytrzymuje najwyżej (najdłuższy wzorzec − 1) bajtów. */
import { Transform, TransformCallback } from "node:stream";

export const MIN_MASK_LENGTH = 6;

export interface Pattern { bytes: Buffer; token: Buffer }

export function patternsFor(secrets: Array<{ name: string; value: string }>): Pattern[] {
  const seen = new Set<string>();
  const out: Pattern[] = [];
  for (const { name, value } of secrets) {
    if (value.length < MIN_MASK_LENGTH) continue;
    const raw = Buffer.from(value, "utf8");
    const forms = [
      value,
      raw.toString("base64"),
      raw.toString("base64").replace(/=+$/, ""),
      raw.toString("base64url"),
      encodeURIComponent(value),
      raw.toString("hex"),
      raw.toString("hex").toUpperCase(),
      // Wartość w środku dłuższego ciągu kodowanego base64 (np. "user:TOKEN" w nagłówku Basic): dla każdego
      // z trzech przesunięć bierzemy tylko stabilny środek kodowania (bez grupy z prefiksem i bez ogona).
      ...[0, 1, 2].flatMap((k) => {
        const enc = Buffer.concat([Buffer.alloc(k), raw]).toString("base64");
        const start = k === 0 ? 0 : 4;
        const end = Math.floor((k + raw.length) / 3) * 4;
        const mid = enc.slice(start, end);
        return [mid, mid.replace(/\+/g, "-").replace(/\//g, "_")];
      }),
    ];
    for (const f of forms) {
      if (f.length < MIN_MASK_LENGTH || seen.has(f)) continue;
      seen.add(f);
      out.push({ bytes: Buffer.from(f, "utf8"), token: Buffer.from(`[secret:${name}]`, "utf8") });
    }
  }
  // Dłuższe najpierw: przy tym samym początku wygrywa pełniejsze dopasowanie.
  return out.sort((a, b) => b.bytes.length - a.bytes.length);
}

/** Zamienia wszystkie pełne dopasowania zaczynające się przed `limit`; zwraca wynik i miejsce, do którego doszło. */
function scan(buf: Buffer, patterns: Pattern[], limit: number): { out: Buffer[]; pos: number } {
  const out: Buffer[] = [];
  let pos = 0;
  while (pos < limit) {
    let best = -1;
    let bestPattern: Pattern | null = null;
    for (const p of patterns) {
      const at = buf.indexOf(p.bytes, pos);
      if (at >= 0 && at < limit && (best < 0 || at < best)) { best = at; bestPattern = p; }
    }
    if (!bestPattern) break;
    if (best > pos) out.push(buf.subarray(pos, best));
    out.push(bestPattern.token);
    pos = best + bestPattern.bytes.length;
  }
  return { out, pos };
}

export class MaskStream extends Transform {
  private pending: Buffer = Buffer.alloc(0);
  private readonly keep: number;

  constructor(private readonly patterns: Pattern[]) {
    super();
    this.keep = patterns.reduce((m, p) => Math.max(m, p.bytes.length), 0) - 1;
  }

  _transform(chunk: Buffer | string, _enc: BufferEncoding, done: TransformCallback): void {
    const buf = Buffer.concat([this.pending, Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)]);
    if (this.patterns.length === 0) { this.pending = Buffer.alloc(0); done(null, buf); return; }
    const safe = Math.max(0, buf.length - this.keep);
    const { out, pos } = scan(buf, this.patterns, safe);
    const cut = Math.max(pos, safe);
    if (cut > pos) out.push(buf.subarray(pos, cut));
    this.pending = Buffer.from(buf.subarray(cut));
    done(null, out.length ? Buffer.concat(out) : undefined);
  }

  _flush(done: TransformCallback): void {
    const { out, pos } = scan(this.pending, this.patterns, this.pending.length);
    if (pos < this.pending.length) out.push(this.pending.subarray(pos));
    this.pending = Buffer.alloc(0);
    done(null, out.length ? Buffer.concat(out) : undefined);
  }
}

/** Maskowanie całego napisu (komunikaty diagnostyczne `mo`, testy). */
export function maskText(text: string, patterns: Pattern[]): string {
  const buf = Buffer.from(text, "utf8");
  const { out, pos } = scan(buf, patterns, buf.length);
  if (pos < buf.length) out.push(buf.subarray(pos));
  return Buffer.concat(out).toString("utf8");
}
