/** WP-REMOTE (plan §6 „Rejestracja passkeya”): dekoder podzbioru CBOR (RFC 8949) potrzebnego do
 *  `attestationObject` i klucza COSE — bez bibliotek.
 *
 *  Obsługiwane: liczby całkowite (0, 1) do 2^53−1, bajty (2), tekst UTF-8 (3), tablice (4), mapy (5; klucze
 *  liczby albo tekst → `Map`), proste false/true/null (7). Brak: długości nieokreślonych, tagów, liczb
 *  zmiennoprzecinkowych, liczb > 2^53 — wtedy błąd. Twarde limity: głębokość, liczba elementów, długość ciągu.
 *  Każdy błąd wejścia to `CborError` w `decodeFirst`, a `decodeCbor`/`tryDecodeCbor` nigdy nie rzucają
 *  niczym innym (testy: obcięte dane, za głębokie zagnieżdżenie, za duża długość). */

export type CborValue = number | Buffer | string | boolean | null | CborValue[] | Map<number | string, CborValue>;

export class CborError extends Error {}

export interface CborLimits {
  /** Najgłębsze zagnieżdżenie tablic/map (domyślnie 8). */
  maxDepth?: number;
  /** Najwięcej elementów łącznie (domyślnie 512). */
  maxItems?: number;
  /** Najdłuższy ciąg bajtów/tekstu (domyślnie 16 KB). */
  maxLength?: number;
}

const fail = (m: string): never => { throw new CborError(m); };

/** Dekoduje pierwszy element; `end` = liczba zużytych bajtów (np. klucz COSE w środku authData). */
export function decodeFirst(buf: Buffer, limits: CborLimits = {}): { value: CborValue; end: number } {
  const maxDepth = limits.maxDepth ?? 8;
  const maxItems = limits.maxItems ?? 512;
  const maxLength = limits.maxLength ?? 16 * 1024;
  let pos = 0;
  let items = 0;

  const need = (n: number) => { if (pos + n > buf.length) fail("truncated"); };
  const arg = (info: number): number => {
    if (info < 24) return info;
    if (info === 24) { need(1); return buf[pos++]; }
    if (info === 25) { need(2); const v = buf.readUInt16BE(pos); pos += 2; return v; }
    if (info === 26) { need(4); const v = buf.readUInt32BE(pos); pos += 4; return v; }
    if (info === 27) {
      need(8);
      const v = buf.readBigUInt64BE(pos); pos += 8;
      if (v > BigInt(Number.MAX_SAFE_INTEGER)) fail("int-too-large");
      return Number(v);
    }
    return fail("unsupported-length");
  };

  const item = (depth: number): CborValue => {
    if (++items > maxItems) fail("too-many-items");
    need(1);
    const ib = buf[pos++];
    const major = ib >> 5, info = ib & 0x1f;
    switch (major) {
      case 0: return arg(info);
      case 1: return -1 - arg(info);
      case 2:
      case 3: {
        const len = arg(info);
        if (len > maxLength) fail("too-long");
        need(len);
        const b = buf.subarray(pos, pos + len);
        pos += len;
        if (major === 2) return Buffer.from(b);
        const s = new TextDecoder("utf-8", { fatal: true });
        try { return s.decode(b); } catch { return fail("bad-utf8"); }
      }
      case 4: {
        if (depth >= maxDepth) fail("too-deep");
        const len = arg(info);
        if (len > maxItems) fail("too-many-items");
        const out: CborValue[] = [];
        for (let i = 0; i < len; i++) out.push(item(depth + 1));
        return out;
      }
      case 5: {
        if (depth >= maxDepth) fail("too-deep");
        const len = arg(info);
        if (len > maxItems) fail("too-many-items");
        const m = new Map<number | string, CborValue>();
        for (let i = 0; i < len; i++) {
          const k = item(depth + 1);
          if (typeof k !== "number" && typeof k !== "string") fail("bad-key");
          if (m.has(k as number | string)) fail("duplicate-key");
          m.set(k as number | string, item(depth + 1));
        }
        return m;
      }
      case 7:
        if (info === 20) return false;
        if (info === 21) return true;
        if (info === 22) return null;
        return fail("unsupported-simple");
      default:
        return fail("unsupported-major"); // 6 = tag
    }
  };

  const value = item(0);
  return { value, end: pos };
}

/** Cały bufor = dokładnie jeden element (nadmiar bajtów = błąd). */
export function decodeCbor(buf: Buffer, limits?: CborLimits): CborValue {
  const r = decodeFirst(buf, limits);
  if (r.end !== buf.length) throw new CborError("trailing-bytes");
  return r.value;
}

/** Wersja bez wyjątków: null przy jakimkolwiek błędzie. */
export function tryDecodeCbor(buf: Buffer, limits?: CborLimits): CborValue | undefined {
  try { return decodeCbor(buf, limits); } catch { return undefined; }
}
