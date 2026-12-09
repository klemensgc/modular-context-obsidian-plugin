/** WP-REMOTE (plan §5.1): kształt stanu zdalnego dostępu, który aplikacja (nadzorca) przysyła usłudze ramką
 *  `remote.state`, i jego ścisła walidacja. `RemoteState` = rekord z pęku kluczy bez `macKeys` — prywatny klucz
 *  Maca nigdy nie wychodzi do usługi, więc stan z polem `macKeys` jest odrzucany (null), zamiast go przechować.
 *
 *  `sanitizeRemoteState(raw)` zwraca nowy obiekt zbudowany wyłącznie z rozpoznanych pól albo null przy
 *  jakimkolwiek odstępstwie (stan furtki `bad-state`, gniazdo zamknięte). Moduł bez efektów ubocznych. */
import { createPublicKey } from "node:crypto";

export interface JwkP256 { kty: "EC"; crv: "P-256"; x: string; y: string }

export type DeviceKind = "iphone" | "ipad" | "android" | "desktop" | "other";
export const DEVICE_KINDS: readonly DeviceKind[] = ["iphone", "ipad", "android", "desktop", "other"];

export interface RemoteDevice {
  id: string;
  name: string;
  kind: DeviceKind;
  signPub: JwkP256;
  ecdhPub: JwkP256;
  createdAt: number;
  approvedVia: "password" | "mac";
  lastSeenAt: number;
  seq: number;
  validAfter: number;
  revokedAt: number | null;
}

export interface RemotePasskey {
  id: string;
  pub: string;
  alg: -7;
  signCount: number;
  name: string;
  createdAt: number;
  createdBy: string;
}

export interface RemotePassword { alg: "pbkdf2-sha256"; iter: number; salt: string; hash: string; setAt: number }

export interface RemoteAccount {
  id: string;
  email: string | null;
  password: RemotePassword | null;
  passkeys: RemotePasskey[];
  lock: { at: number; reason: string } | null;
}

export interface RemotePushSub { deviceId: string; endpoint: string; p256dh: string; auth: string; createdAt: number }

export interface RemoteState {
  v: 1;
  rev: number;
  ack: number;
  enabled: boolean;
  origin: string | null;
  tailnetOnly: boolean;
  mac: { id: string; name: string; ecdhPub: JwkP256 };
  /** b64url 32 B; null dopuszczalne tylko przy `enabled:false` (rekord przed pierwszym włączeniem). */
  sessionKey: string | null;
  account: RemoteAccount;
  devices: RemoteDevice[];
  /** Klucze podpisu (`x` z JWK) odwołanych urządzeń spoza `devices`: logowanie takim kluczem dalej dostaje 403
   *  device-revoked. Źródła: pole `revokedKeys` ramki (aplikacja przycina historię) i odwołania przycięte tutaj.
   *  Brak pola = żadnych takich kluczy. */
  revokedKeys?: string[];
  push: { enabled: boolean; vapid: { pub: string; priv: string } | null; subs: RemotePushSub[] };
}

/** Limity §5.1. */
export const MAX_ACTIVE_DEVICES = 8;
export const MAX_PASSKEYS = 8;
export const MAX_PUSH_SUBS = 8;
/** Ile urządzeń (z odwołanymi) usługa trzyma w pamięci: nadmiar to najstarsze odwołania, przycinane po walidacji. */
export const MAX_DEVICES_KEPT = 64;
/** Twardy limit długości tablicy w ramce, żeby zły stan nie zjadł pamięci (ramka i tak ma limit bajtów). */
const MAX_DEVICES_PARSED = 1024;
/** Twardy limit listy `revokedKeys` w ramce (aplikacja wysyła najwyżej 2048). */
const MAX_REVOKED_KEYS_PARSED = 4096;
/** Iteracje PBKDF2 akceptowane w weryfikatorze (aplikacja zapisuje 600 000). */
const ITER_MIN = 100_000;
const ITER_MAX = 5_000_000;

export const MAC_ID = /^mac_[0-9a-f]{16}$/;
export const DEVICE_ID = /^dev_[0-9a-f]{16}$/;
const ACCOUNT_ID = /^acct_[0-9a-f]{16}$/;
const B64URL = /^[A-Za-z0-9_-]*$/;

class Bad extends Error {}
const fail = (): never => { throw new Bad(); };

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const obj = (v: unknown): Record<string, unknown> => (isObj(v) ? v : fail());
const int = (v: unknown, min = 0): number => (typeof v === "number" && Number.isSafeInteger(v) && v >= min ? v : fail());
const bool = (v: unknown): boolean => (typeof v === "boolean" ? v : fail());
const re = (v: unknown, r: RegExp): string => (typeof v === "string" && r.test(v) ? v : fail());

/** Napis b64url (bez dopełnienia) o długości po zdekodowaniu dokładnie `bytes` (albo w przedziale). */
export function b64urlBytes(v: unknown, min: number, max = min): Buffer | null {
  if (typeof v !== "string" || !B64URL.test(v) || v.length > 4096) return null;
  const buf = Buffer.from(v, "base64url");
  // Kanoniczność: ponowne zakodowanie daje ten sam napis (odrzuca śmieciowe bity ogona).
  if (buf.toString("base64url") !== v) return null;
  return buf.length >= min && buf.length <= max ? buf : null;
}
const b64 = (v: unknown, min: number, max = min): string => (b64urlBytes(v, min, max) ? (v as string) : fail());

/** Nazwa wyświetlana: 1..64 znaki bez znaków sterujących. */
export function cleanName(v: unknown): string | null {
  if (typeof v !== "string") return null;
  const s = v.trim();
  if (!s || s.length > 64 || /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(s)) return null;
  return s;
}
const name = (v: unknown): string => cleanName(v) ?? fail();

/** Publiczny klucz P-256 w JWK: tylko kty/crv/x/y (dozwolone też `ext`, `key_ops` z WebCrypto), bez `d`,
 *  punkt leży na krzywej (createPublicKey). Wynik: kopia z czterema polami albo null. */
export function sanitizeJwkP256(v: unknown): JwkP256 | null {
  if (!isObj(v)) return null;
  for (const k of Object.keys(v)) if (!["kty", "crv", "x", "y", "ext", "key_ops", "alg"].includes(k)) return null;
  if (v.kty !== "EC" || v.crv !== "P-256") return null;
  if (!b64urlBytes(v.x, 32) || !b64urlBytes(v.y, 32)) return null;
  const jwk: JwkP256 = { kty: "EC", crv: "P-256", x: v.x as string, y: v.y as string };
  try { createPublicKey({ key: { ...jwk }, format: "jwk" }); } catch { return null; }
  return jwk;
}
const jwk = (v: unknown): JwkP256 => sanitizeJwkP256(v) ?? fail();

/** Origin strony: tylko schemat + host (+ port); https dla każdego hosta, http wyłącznie dla `localhost`.
 *  Napis musi być w postaci kanonicznej (`new URL(o).origin === o`): bez ścieżki, zapytania, loginu. */
export function sanitizeOrigin(v: unknown): string | null {
  if (typeof v !== "string" || v.length > 300) return null;
  let u: URL;
  try { u = new URL(v); } catch { return null; }
  if (u.origin !== v) return null;
  if (u.protocol === "https:") return u.hostname ? v : null;
  if (u.protocol === "http:" && u.hostname === "localhost") return v;
  return null;
}

function device(v: unknown): RemoteDevice {
  const d = obj(v);
  const kind = d.kind;
  if (typeof kind !== "string" || !(DEVICE_KINDS as readonly string[]).includes(kind)) fail();
  const via = d.approvedVia;
  if (via !== "password" && via !== "mac") fail();
  return {
    id: re(d.id, DEVICE_ID), name: name(d.name), kind: kind as DeviceKind,
    signPub: jwk(d.signPub), ecdhPub: jwk(d.ecdhPub),
    createdAt: int(d.createdAt), approvedVia: via as "password" | "mac", lastSeenAt: int(d.lastSeenAt), seq: int(d.seq),
    validAfter: int(d.validAfter), revokedAt: d.revokedAt === null ? null : int(d.revokedAt),
  };
}

function passkey(v: unknown): RemotePasskey {
  const p = obj(v);
  if (p.alg !== -7) fail();
  return { id: b64(p.id, 16, 1023), pub: b64(p.pub, 64, 256), alg: -7, signCount: int(p.signCount), name: name(p.name),
    createdAt: int(p.createdAt), createdBy: re(p.createdBy, DEVICE_ID) };
}

function password(v: unknown): RemotePassword | null {
  if (v === null) return null;
  const p = obj(v);
  if (p.alg !== "pbkdf2-sha256") fail();
  const iter = int(p.iter);
  if (iter < ITER_MIN || iter > ITER_MAX) fail();
  return { alg: "pbkdf2-sha256", iter, salt: b64(p.salt, 16, 64), hash: b64(p.hash, 32), setAt: int(p.setAt) };
}

function account(v: unknown): RemoteAccount {
  const a = obj(v);
  let email: string | null = null;
  if (a.email !== null) {
    if (typeof a.email !== "string" || a.email.length > 254 || !/^[^\s@]+@[^\s@]+$/.test(a.email)) fail();
    email = a.email as string;
  }
  if (!Array.isArray(a.passkeys) || a.passkeys.length > MAX_PASSKEYS) fail();
  let lock: RemoteAccount["lock"] = null;
  if (a.lock !== null) {
    const l = obj(a.lock);
    lock = { at: int(l.at), reason: re(l.reason, /^[a-z-]{1,40}$/) };
  }
  return { id: re(a.id, ACCOUNT_ID), email, password: password(a.password), passkeys: (a.passkeys as unknown[]).map(passkey), lock };
}

/** Końcówka push: `https:`; `http://127.0.0.1` wyłącznie przy origin `http://localhost…` (atrapa w testach, 3A). */
function pushSub(v: unknown, origin: string | null): RemotePushSub {
  const s = obj(v);
  if (typeof s.endpoint !== "string" || s.endpoint.length > 2048) fail();
  let u: URL | null = null;
  try { u = new URL(s.endpoint as string); } catch { fail(); }
  const testOk = u!.protocol === "http:" && u!.hostname === "127.0.0.1" && !!origin && origin.startsWith("http://localhost");
  if (u!.protocol !== "https:" && !testOk) fail();
  return { deviceId: re(s.deviceId, DEVICE_ID), endpoint: s.endpoint as string, p256dh: b64(s.p256dh, 65), auth: b64(s.auth, 16),
    createdAt: int(s.createdAt) };
}

/** Długa historia odwołań nie odbiera dostępu: zostają wszystkie aktywne urządzenia i najnowsze odwołania
 *  (po `revokedAt`), razem najwyżej `MAX_DEVICES_KEPT`, w kolejności z ramki. Odwołane urządzenie spoza listy nie
 *  przejdzie z sesją ani kopertą (wymagają znanego urządzenia), a jego klucz trafia do `revokedKeys`, więc nie
 *  zaloguje się nim też jako nowe urządzenie. */
function trimRevoked(devices: RemoteDevice[]): RemoteDevice[] {
  if (devices.length <= MAX_DEVICES_KEPT) return devices;
  const active = devices.filter((d) => d.revokedAt === null).length;
  const keep = new Set(devices.map((d, i) => ({ d, i })).filter((x) => x.d.revokedAt !== null)
    .sort((a, b) => b.d.revokedAt! - a.d.revokedAt! || b.i - a.i).slice(0, MAX_DEVICES_KEPT - active).map((x) => x.d));
  return devices.filter((d) => d.revokedAt === null || keep.has(d));
}

/** Ścisła walidacja `RemoteState`; zły kształt = null. */
export function sanitizeRemoteState(raw: unknown): RemoteState | null {
  try {
    const r = obj(raw);
    if ("macKeys" in r) return null; // prywatny klucz Maca nie ma czego szukać w usłudze
    if (r.v !== 1) return null;
    const enabled = bool(r.enabled);
    const origin = r.origin === null ? null : sanitizeOrigin(r.origin) ?? fail();
    const m = obj(r.mac);
    const mac = { id: re(m.id, MAC_ID), name: name(m.name), ecdhPub: jwk(m.ecdhPub) };
    const sessionKey = r.sessionKey === null && !enabled ? null : b64(r.sessionKey, 32);
    if (!Array.isArray(r.devices) || r.devices.length > MAX_DEVICES_PARSED) return null;
    const parsed = (r.devices as unknown[]).map(device);
    if (new Set(parsed.map((d) => d.id)).size !== parsed.length) return null;
    if (parsed.filter((d) => d.revokedAt === null).length > MAX_ACTIVE_DEVICES) return null;
    const devices = trimRevoked(parsed);
    const revokedKeys = new Set<string>();
    if (r.revokedKeys !== undefined) {
      if (!Array.isArray(r.revokedKeys) || r.revokedKeys.length > MAX_REVOKED_KEYS_PARSED) return null;
      for (const k of r.revokedKeys as unknown[]) revokedKeys.add(b64urlBytes(k, 32) ? (k as string) : fail());
    }
    for (const d of parsed) if (d.revokedAt !== null && !devices.includes(d)) revokedKeys.add(d.signPub.x);
    const p = obj(r.push);
    if (!Array.isArray(p.subs) || p.subs.length > MAX_PUSH_SUBS) return null;
    let vapid: RemoteState["push"]["vapid"] = null;
    if (p.vapid !== null) {
      const vv = obj(p.vapid);
      vapid = { pub: b64(vv.pub, 65), priv: b64(vv.priv, 32) };
    }
    return {
      v: 1, rev: int(r.rev), ack: int(r.ack), enabled, origin, tailnetOnly: bool(r.tailnetOnly), mac,
      sessionKey, account: account(r.account), devices, ...(revokedKeys.size ? { revokedKeys: [...revokedKeys] } : {}),
      push: { enabled: bool(p.enabled), vapid, subs: (p.subs as unknown[]).map((x) => pushSub(x, origin)) },
    };
  } catch (e) {
    if (e instanceof Bad) return null;
    return null;
  }
}

/** Głęboka kopia stanu (stan w pamięci nie dzieli referencji z ramką ani z operacjami). */
export function cloneState(s: RemoteState): RemoteState {
  return structuredClone(s);
}
