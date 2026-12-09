/** Ramki telemetrii od aplikacji (rura stdin nadzorcy) i pieczęć wierszy klasy K.
 *
 *  `telemetry.state` `{t, v:1, n, enabled, noticeShown, noticeVersion, usage?, offAck?, offId?}`: stan przełącznika
 *  trzymany przez aplikację; jedyna droga do „włączone”. Ramka z `n` nie większym niż poprzednia jest pomijana. `offAck`:
 *  identyfikator wyłączenia, które człowiek widział przed gestem „włącz” (tylko on zdejmuje zatrzask usługi). `offId`
 *  (tylko przy `enabled: false`): identyfikator wyłączenia zapisanego w aplikacji (gest albo wpis w pęku). Ramka
 *  „wyłączone” bez niego (pusty pęk, sama zmienna środowiska) zamyka bramkę, ale niczego nie zapisuje.
 *  `telemetry.key` `{t, v:1, key}`: 32 bajty klucza pieczęci (base64url), raz na życie procesu; trzymany
 *  tylko w pamięci, nigdy na dysku ani w logu.
 *
 *  Pieczęć: HMAC-SHA256 kluczem aplikacji nad kanonicznym JSON-em
 *  `{d:"tel.k-row.v1", event, id, props}`, gdzie `props` to SHA-256 kanonicznych właściwości. */
import { createHash, createHmac, timingSafeEqual } from "node:crypto";
import { b64urlBytes } from "../remote/state-schema";
import type { AppSwitch } from "./gate";
import { parseOffId } from "./state";

export const SEAL_DOMAIN = "tel.k-row.v1";

export interface TelemetryStateFrame extends AppSwitch { n: number; offAck: string | null; offId: string | null }

const STATE_KEYS = ["t", "v", "n", "enabled", "noticeShown", "noticeVersion", "usage", "offAck", "offId"];

/** Obiekt ramki → stan albo null (zły kształt, nadmiarowe pola). */
export function parseTelemetryStateFrame(f: Record<string, unknown>): TelemetryStateFrame | null {
  if (f.t !== "telemetry.state" || f.v !== 1) return null;
  for (const k of Object.keys(f)) if (!STATE_KEYS.includes(k)) return null;
  if (typeof f.n !== "number" || !Number.isSafeInteger(f.n) || f.n < 0) return null;
  if (typeof f.enabled !== "boolean" || typeof f.noticeShown !== "boolean") return null;
  if (typeof f.noticeVersion !== "number" || !Number.isSafeInteger(f.noticeVersion) || f.noticeVersion < 0) return null;
  if (f.usage !== undefined && f.usage !== null && typeof f.usage !== "boolean") return null;
  const offAck = parseOffId(f.offAck);
  if (f.offAck !== undefined && offAck === null) return null;
  const offId = parseOffId(f.offId);
  if (f.offId !== undefined && (offId === null || f.enabled)) return null;
  return { n: f.n, enabled: f.enabled, noticeShown: f.noticeShown, noticeVersion: f.noticeVersion, usage: typeof f.usage === "boolean" ? f.usage : null, offAck, offId };
}

/** Obiekt ramki → klucz pieczęci (32 bajty) albo null. */
export function parseTelemetryKeyFrame(f: Record<string, unknown>): Buffer | null {
  if (f.t !== "telemetry.key" || f.v !== 1) return null;
  for (const k of Object.keys(f)) if (!["t", "v", "key"].includes(k)) return null;
  return b64urlBytes(f.key, 32);
}

/** JSON z kluczami obiektów posortowanymi rekurencyjnie. */
export function canonicalJson(v: unknown): string {
  if (v === null || typeof v !== "object") return JSON.stringify(v) ?? "null";
  if (Array.isArray(v)) return `[${v.map(canonicalJson).join(",")}]`;
  const o = v as Record<string, unknown>;
  return `{${Object.keys(o).filter((k) => o[k] !== undefined).sort().map((k) => `${JSON.stringify(k)}:${canonicalJson(o[k])}`).join(",")}}`;
}

export function propsDigest(props: Record<string, unknown>): string {
  return createHash("sha256").update(canonicalJson(props)).digest("hex");
}

export interface SealSubject { event: string; id: string; props: Record<string, unknown> }

export function sealMessage(s: SealSubject): string {
  return canonicalJson({ d: SEAL_DOMAIN, event: s.event, id: s.id, props: propsDigest(s.props) });
}

/** Pieczęć (base64url). W produkcji stawia ją aplikacja; usługa tylko dla zgłoszenia agenta (`TelemetrySeal.sign`). */
export function sealWith(key: Buffer, s: SealSubject): string {
  return createHmac("sha256", key).update(sealMessage(s)).digest("base64url");
}

/** Klucz pieczęci w pamięci usługi. Przyjmuje go raz; bez klucza każda pieczęć jest nieważna. */
export class TelemetrySeal {
  private key: Buffer | null = null;

  get hasKey(): boolean { return this.key !== null; }

  /** true = przyjęty; false = drugi raz albo zły kształt (pomijany). */
  setKey(key: Buffer): boolean {
    if (this.key || key.length !== 32) return false;
    this.key = Buffer.from(key);
    return true;
  }

  /** Pieczęć usługi kluczem aplikacji (null bez klucza). Wyłącznie dla zgłoszenia, które agent wysyła po „tak”
   *  człowieka w rozmowie (`modularos report`): aplikacja przyjęła je wcześniej ramką `app.do` i zapisała ślad. */
  sign(s: SealSubject): string | null {
    return this.key ? sealWith(this.key, s) : null;
  }

  verify(s: SealSubject, seal: unknown): boolean {
    if (!this.key || typeof seal !== "string") return false;
    const got = b64urlBytes(seal, 32);
    if (!got) return false;
    return timingSafeEqual(got, createHmac("sha256", this.key).update(sealMessage(s)).digest());
  }

  wipe(): void {
    this.key?.fill(0);
    this.key = null;
  }
}
