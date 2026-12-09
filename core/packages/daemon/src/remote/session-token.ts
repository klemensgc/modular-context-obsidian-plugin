/** WP-REMOTE (plan §6, §5.4): żeton sesji bez stanu po stronie usługi.
 *  `mo1.<deviceId>.<iat s>.<exp s>.<nonce b64url 12 B>.<b64url HMAC-SHA256(sessionKey, wszystko przed ostatnią kropką)>`.
 *  Ważny, gdy MAC zgodny (`timingSafeEqual`), `now < exp`, urządzenie istnieje i nie jest odwołane,
 *  `iat * 1000 >= device.validAfter`. `iat` to sekunda zaokrąglona w górę, więc żeton wydany po zgodzie na Macu
 *  (`validAfter` = chwila zgody) działa także w tej samej sekundzie. Wylogowanie ustawia granicę za całą bieżącą
 *  sekundą (`signoutValidAfter`): żeton z tej sekundy pada, a nowy żeton po wylogowaniu dostaje `iat` z następnej
 *  (`issueSession` z `validAfter`). Nowy `sessionKey` (ponowne włączenie dostępu) unieważnia wszystkie żetony. */
import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";
import type { RemoteDevice } from "./state-schema";

export const SESSION_LIFE_S = 30 * 24 * 3600;
/** Żeton starszy niż tyle dostaje następcę w odpowiedzi `call`. */
export const SESSION_RENEW_AFTER_MS = 24 * 3600 * 1000;
const TOKEN = /^mo1\.(dev_[0-9a-f]{16})\.(\d{1,12})\.(\d{1,12})\.([A-Za-z0-9_-]{16})\.([A-Za-z0-9_-]{43})$/;

function mac(sessionKey: Buffer, pre: string): string {
  return createHmac("sha256", sessionKey).update(pre, "utf8").digest("base64url");
}

export function makeSessionToken(sessionKey: Buffer, deviceId: string, iatS: number, expS: number, nonce: Buffer = randomBytes(12)): string {
  const pre = `mo1.${deviceId}.${iatS}.${expS}.${nonce.toString("base64url")}`;
  return `${pre}.${mac(sessionKey, pre)}`;
}

/** Pierwsza sekunda `iat`, którą przyjmuje `verifySessionToken` przy danej granicy `validAfter` (ms). */
export function firstValidIat(validAfterMs: number): number {
  return validAfterMs > 0 ? Math.ceil(validAfterMs / 1000) : 0;
}

/** Granica `validAfter` przy wylogowaniu w chwili `nowMs`: tuż za końcem bieżącej sekundy `iat`, więc pada każdy żeton
 *  wydany do tej chwili, także w tej samej sekundzie. */
export function signoutValidAfter(nowMs: number): number {
  return Math.ceil(nowMs / 1000) * 1000 + 1;
}

/** Nowy żeton na 30 dni od `nowMs`; `exp` w odpowiedzi w ms. `validAfterMs` = bieżąca granica urządzenia: żeton
 *  wydany w sekundzie wylogowania dostaje `iat` z następnej sekundy, żeby nie padł razem ze starymi. */
export function issueSession(sessionKey: Buffer, deviceId: string, nowMs: number, validAfterMs = 0): { token: string; exp: number; iat: number } {
  const iat = Math.max(Math.ceil(nowMs / 1000), firstValidIat(validAfterMs));
  const exp = iat + SESSION_LIFE_S;
  return { token: makeSessionToken(sessionKey, deviceId, iat, exp), exp: exp * 1000, iat };
}

export type SessionCheck = { ok: true; deviceId: string; iat: number; exp: number } | { ok: false };

export function verifySessionToken(token: unknown, sessionKey: Buffer, devices: readonly RemoteDevice[], nowMs: number): SessionCheck {
  if (typeof token !== "string" || token.length > 200) return { ok: false };
  const m = TOKEN.exec(token);
  if (!m) return { ok: false };
  const pre = token.slice(0, token.lastIndexOf("."));
  const want = Buffer.from(mac(sessionKey, pre), "base64url");
  const got = Buffer.from(m[5], "base64url");
  if (got.length !== want.length || !timingSafeEqual(got, want)) return { ok: false };
  const iat = Number(m[2]), exp = Number(m[3]);
  if (!(nowMs < exp * 1000) || exp <= iat) return { ok: false };
  const dev = devices.find((d) => d.id === m[1]);
  if (!dev || dev.revokedAt !== null || iat < firstValidIat(dev.validAfter)) return { ok: false };
  return { ok: true, deviceId: m[1], iat, exp };
}
