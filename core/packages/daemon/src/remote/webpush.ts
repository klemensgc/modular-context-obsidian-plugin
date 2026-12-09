/** WP-REMOTE (plan §10): Web Push z Maca wprost do usługi powiadomień przeglądarki — bez serwera wydawcy.
 *
 *  - VAPID (RFC 8292): para P-256 (`push.vapid`), nagłówek `Authorization: vapid t=<JWT ES256>, k=<klucz>`;
 *    JWT: aud = origin końcówki, exp ≤ 12 h, sub = adres strony.
 *  - Treść: RFC 8291 `aes128gcm` (ECDH + HKDF + AES-128-GCM, jeden rekord, ogranicznik 0x02 i dopełnienie).
 *  - Wysyłka: `fetch` POST, `TTL: 600`, `Urgency: high`, limit 10 s; tylko końcówki `https:` (wyjątek testowy:
 *    `http://127.0.0.1` wyłącznie przy origin `http://localhost…`).
 *  Adres końcówki nie trafia do logu ani audytu (zawiera identyfikator subskrypcji). */
import { createCipheriv, createECDH, createHmac, createPrivateKey, randomBytes, sign as cryptoSign } from "node:crypto";

export const PUSH_TTL_S = 600;
export const PUSH_TIMEOUT_MS = 10_000;
export const VAPID_EXP_S = 12 * 3600;
export const RECORD_SIZE = 4096;

export interface VapidKeys { pub: string; priv: string }
export interface PushTarget { endpoint: string; p256dh: string; auth: string }

/** Nowa para VAPID: `pub` = punkt nieskompresowany (65 B), `priv` = skalar (32 B), oba b64url. */
export function generateVapid(): VapidKeys {
  const e = createECDH("prime256v1");
  e.generateKeys();
  return { pub: e.getPublicKey().toString("base64url"), priv: e.getPrivateKey().toString("base64url") };
}

function vapidPrivateKey(v: VapidKeys) {
  const pub = Buffer.from(v.pub, "base64url");
  return createPrivateKey({ format: "jwk", key: { kty: "EC", crv: "P-256", d: v.priv,
    x: pub.subarray(1, 33).toString("base64url"), y: pub.subarray(33, 65).toString("base64url") } });
}

/** JWT VAPID (ES256, podpis P1363 → 64 B). */
export function vapidJwt(endpoint: string, v: VapidKeys, sub: string, nowMs: number): string {
  const enc = (o: unknown) => Buffer.from(JSON.stringify(o), "utf8").toString("base64url");
  const head = enc({ typ: "JWT", alg: "ES256" });
  const claims = enc({ aud: new URL(endpoint).origin, exp: Math.floor(nowMs / 1000) + VAPID_EXP_S, sub });
  const sig = cryptoSign("sha256", Buffer.from(`${head}.${claims}`), { key: vapidPrivateKey(v), dsaEncoding: "ieee-p1363" });
  return `${head}.${claims}.${sig.toString("base64url")}`;
}

export function vapidAuthorization(endpoint: string, v: VapidKeys, sub: string, nowMs: number): string {
  return `vapid t=${vapidJwt(endpoint, v, sub, nowMs)}, k=${v.pub}`;
}

const hmac = (key: Buffer, data: Buffer) => createHmac("sha256", key).update(data).digest();
/** HKDF-Expand dla długości ≤ 32 (jeden blok). */
const expand = (prk: Buffer, info: Buffer, len: number) => hmac(prk, Buffer.concat([info, Buffer.from([1])])).subarray(0, len);

export interface EncryptOptions {
  /** Testy (RFC 8291 dodatek A): stały klucz prywatny nadawcy i sól. */
  asPrivate?: Buffer;
  salt?: Buffer;
  /** Dopełnienie (bajty zerowe po ograniczniku). */
  pad?: number;
}

/** RFC 8291 aes128gcm: nagłówek (sól 16, rs 4, idlen 1, klucz nadawcy 65) + jeden rekord. */
export function encryptPayload(plaintext: Buffer, p256dh: string, auth: string, o: EncryptOptions = {}): Buffer {
  const uaPub = Buffer.from(p256dh, "base64url");
  const authSecret = Buffer.from(auth, "base64url");
  if (uaPub.length !== 65 || uaPub[0] !== 4 || authSecret.length !== 16) throw new Error("bad-subscription-keys");
  const ecdh = createECDH("prime256v1");
  if (o.asPrivate) ecdh.setPrivateKey(o.asPrivate); else ecdh.generateKeys();
  const asPub = ecdh.getPublicKey();
  const shared = ecdh.computeSecret(uaPub);
  const salt = o.salt ?? randomBytes(16);
  const prkKey = hmac(authSecret, shared);
  const keyInfo = Buffer.concat([Buffer.from("WebPush: info\0", "utf8"), uaPub, asPub]);
  const ikm = expand(prkKey, keyInfo, 32);
  const prk = hmac(salt, ikm);
  const cek = expand(prk, Buffer.from("Content-Encoding: aes128gcm\0", "utf8"), 16);
  const nonce = expand(prk, Buffer.from("Content-Encoding: nonce\0", "utf8"), 12);
  const pad = o.pad ?? 0;
  if (plaintext.length + 1 + pad + 16 > RECORD_SIZE) throw new Error("payload-too-large");
  const record = Buffer.concat([plaintext, Buffer.from([2]), Buffer.alloc(pad)]);
  const c = createCipheriv("aes-128-gcm", cek, nonce);
  const body = Buffer.concat([c.update(record), c.final(), c.getAuthTag()]);
  const head = Buffer.alloc(21);
  salt.copy(head, 0);
  head.writeUInt32BE(RECORD_SIZE, 16);
  head[20] = asPub.length;
  return Buffer.concat([head, asPub, body]);
}

/** Dozwolona końcówka: `https:`; `http://127.0.0.1:<port>` wyłącznie, gdy strona działa pod `http://localhost` (testy). */
export function endpointAllowed(endpoint: unknown, origin: string | null): boolean {
  if (typeof endpoint !== "string" || endpoint.length > 2048) return false;
  let u: URL;
  try { u = new URL(endpoint); } catch { return false; }
  if (u.username || u.password) return false;
  if (u.protocol === "https:") return !!u.hostname;
  if (u.protocol === "http:" && u.hostname === "127.0.0.1" && typeof origin === "string" && origin.startsWith("http://localhost")) return true;
  return false;
}

export type FetchLike = (url: string, init: { method: string; headers: Record<string, string>; body: Buffer; signal: AbortSignal }) => Promise<{ status: number }>;

export interface SendResult { ok: boolean; status: number | null; error: null | "timeout" | "network" | "bad-endpoint" | "http"; gone: boolean }

/** Jedna wysyłka. `gone` = 404/410 (subskrypcja do usunięcia). Nigdy nie rzuca. */
export async function sendPush(t: PushTarget, payload: Buffer, o: { vapid: VapidKeys; origin: string; now: number; fetch?: FetchLike; timeoutMs?: number }): Promise<SendResult> {
  if (!endpointAllowed(t.endpoint, o.origin)) return { ok: false, status: null, error: "bad-endpoint", gone: false };
  let body: Buffer;
  try { body = encryptPayload(payload, t.p256dh, t.auth, { pad: 0 }); } catch { return { ok: false, status: null, error: "bad-endpoint", gone: false }; }
  const f: FetchLike = o.fetch ?? ((url, init) => fetch(url, { ...init, body: new Uint8Array(init.body), redirect: "manual" }));
  const ac = new AbortController();
  const timer = setTimeout(() => ac.abort(), o.timeoutMs ?? PUSH_TIMEOUT_MS);
  timer.unref?.();
  try {
    const r = await f(t.endpoint, {
      method: "POST", signal: ac.signal, body,
      headers: { TTL: String(PUSH_TTL_S), Urgency: "high", "Content-Encoding": "aes128gcm", "Content-Type": "application/octet-stream",
        Authorization: vapidAuthorization(t.endpoint, o.vapid, o.origin, o.now) },
    });
    const ok = r.status >= 200 && r.status < 300;
    return { ok, status: r.status, error: ok ? null : "http", gone: r.status === 404 || r.status === 410 };
  } catch {
    return { ok: false, status: null, error: ac.signal.aborted ? "timeout" : "network", gone: false };
  } finally { clearTimeout(timer); }
}
