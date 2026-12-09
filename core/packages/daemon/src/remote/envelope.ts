/** WP-REMOTE (plan §7): koperta v1 — format każdego wywołania po zalogowaniu (`POST /r/api/call`), ten sam,
 *  który przeniesie przyszły przekaźnik. `sig` = ECDSA P-256 / SHA-256 (IEEE P1363, r‖s) kluczem urządzenia nad
 *  `mo-remote-v1\n<mac>\n<dev>\n<seq>\n<ts>\n<enc>\n<kind>\n<b64url SHA-256(bajty UTF-8 body)>`; `body` jest
 *  napisem, więc nie ma kanonizacji JSON. W kroku 1 jedyne `enc` to `none`.
 *
 *  Kolejność sprawdzeń (§7): kształt → v, enc → mac → urządzenie → podpis → ts → seq → sesja; rodzaj sprawdza
 *  furtka (rejestr rodzajów). */
import { createHash, createPublicKey, verify as cryptoVerify } from "node:crypto";
import { DEVICE_ID, MAC_ID, type JwkP256, type RemoteDevice } from "./state-schema";
import { verifySessionToken } from "./session-token";

export const SEQ_WINDOW = 128;
export const CLOCK_SKEW_MS = 5 * 60 * 1000;
export const ENVELOPE_BODY_MAX = 60 * 1024;

const sha256b64 = (s: string | Buffer): string => createHash("sha256").update(s).digest("base64url");

export interface EnvelopeV1 { v: 1; mac: string; dev: string; sess: string; seq: number; ts: number; enc: string; kind: string; body: string; sig: string }

export function envelopeSigningString(e: Pick<EnvelopeV1, "mac" | "dev" | "seq" | "ts" | "enc" | "kind" | "body">): string {
  return `mo-remote-v1\n${e.mac}\n${e.dev}\n${e.seq}\n${e.ts}\n${e.enc}\n${e.kind}\n${sha256b64(Buffer.from(e.body, "utf8"))}`;
}

/** Napis dowodu przy zapisie urządzenia (§6): `mo-remote-enroll-v1\n<mac.id>\n<nonce>\n<b64url SHA-256(x‖y)>`. */
export function enrollProofString(macId: string, nonce: string, signPub: JwkP256): string {
  const xy = Buffer.concat([Buffer.from(signPub.x, "base64url"), Buffer.from(signPub.y, "base64url")]);
  return `mo-remote-enroll-v1\n${macId}\n${nonce}\n${sha256b64(xy)}`;
}

/** Podpis ECDSA P-256 (P1363, 64 B b64url) nad bajtami UTF-8 `data`; każdy błąd = false. */
export function verifyP256(pub: JwkP256, data: string, sig: unknown): boolean {
  if (typeof sig !== "string" || !/^[A-Za-z0-9_-]{86}$/.test(sig)) return false;
  const raw = Buffer.from(sig, "base64url");
  if (raw.length !== 64) return false;
  try {
    const key = createPublicKey({ key: { ...pub }, format: "jwk" });
    return cryptoVerify("sha256", Buffer.from(data, "utf8"), { key, dsaEncoding: "ieee-p1363" }, raw);
  } catch { return false; }
}

export const sameKey = (a: JwkP256, b: JwkP256): boolean => a.x === b.x && a.y === b.y;

/** Okno 128 ostatnich `seq` na urządzenie: odrzuca już widziany albo `≤ max − 128`. Po restarcie usługi
 *  startuje od `device.seq` z rekordu (wszystko ≤ tej wartości to powtórka). */
export class SeqWindow {
  private max: number;
  private readonly seen = new Set<number>();
  /** `floor` = ostatni zapisany `device.seq`: wszystko ≤ floor to powtórka. */
  constructor(private readonly floor: number) { this.max = floor; }

  /** true = przyjęty (i zapamiętany). */
  accept(seq: number): boolean {
    if (seq <= this.floor || seq <= this.max - SEQ_WINDOW || this.seen.has(seq)) return false;
    this.seen.add(seq);
    if (seq > this.max) {
      this.max = seq;
      for (const s of this.seen) if (s <= this.max - SEQ_WINDOW) this.seen.delete(s);
    }
    return true;
  }
  get high(): number { return this.max; }
}

export type EnvelopeError =
  | { status: 400; error: "bad-envelope" | "unsupported-enc" }
  | { status: 400; error: "clock-skew"; now: number }
  | { status: 404; error: "wrong-mac" }
  | { status: 401; error: "unknown-device" | "bad-signature" | "no-session" }
  | { status: 403; error: "device-revoked" }
  | { status: 409; error: "replay" }
  | { status: 429; error: "rate-limited" };

export interface EnvelopeContext {
  macId: string;
  devices: readonly RemoteDevice[];
  sessionKey: Buffer;
  now: number;
  /** Okno seq dla urządzenia (tworzone przez wołającego od `device.seq`). */
  window(device: RemoteDevice): SeqWindow;
  /** Wołane dopiero dla koperty ze złym podpisem albo powtórką: false = urządzenie przekroczyło limit złych kopert
   *  (wtedy 429 zamiast 401/409). Koperta z poprawnym podpisem przechodzi zawsze — id urządzenia leży w audycie,
   *  więc limit liczony przed podpisem pozwalałby lokalnemu programowi odciąć telefon właściciela (szlif 4). */
  allowDevice?(deviceId: string): boolean;
  /** Koperty podpisane przed otwarciem furtki (ts < openedAt) to powtórki sprzed restartu: 409 replay (szlif 6). */
  minTs?: number;
}

export type EnvelopeResult =
  | { ok: true; env: EnvelopeV1; device: RemoteDevice; body: Record<string, unknown>; session: { iat: number; exp: number } }
  | ({ ok: false; deviceId?: string } & EnvelopeError);

/** Kształt koperty (bez kryptografii). */
export function parseEnvelope(raw: unknown): EnvelopeV1 | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const e = raw as Record<string, unknown>;
  const str = (v: unknown, max: number) => typeof v === "string" && v.length > 0 && v.length <= max;
  if (!str(e.mac, 40) || !str(e.dev, 40) || !str(e.sess, 200) || !str(e.enc, 40) || !str(e.kind, 64) || !str(e.sig, 200)) return null;
  if (typeof e.body !== "string" || e.body.length > ENVELOPE_BODY_MAX) return null;
  if (typeof e.seq !== "number" || !Number.isSafeInteger(e.seq) || e.seq < 1) return null;
  if (typeof e.ts !== "number" || !Number.isSafeInteger(e.ts) || e.ts < 0) return null;
  if (typeof e.v !== "number") return null;
  if (!/^[a-z][a-z0-9.-]{0,63}$/.test(e.kind as string)) return null;
  return { v: e.v as 1, mac: e.mac as string, dev: e.dev as string, sess: e.sess as string, seq: e.seq, ts: e.ts,
    enc: e.enc as string, kind: e.kind as string, body: e.body, sig: e.sig as string };
}

export function checkEnvelope(raw: unknown, ctx: EnvelopeContext): EnvelopeResult {
  const env = parseEnvelope(raw);
  if (!env) return { ok: false, status: 400, error: "bad-envelope" };
  if (env.v !== 1) return { ok: false, status: 400, error: "bad-envelope" };
  if (env.enc !== "none") return { ok: false, status: 400, error: "unsupported-enc" };
  if (!MAC_ID.test(env.mac) || env.mac !== ctx.macId) return { ok: false, status: 404, error: "wrong-mac" };
  const device = DEVICE_ID.test(env.dev) ? ctx.devices.find((d) => d.id === env.dev) : undefined;
  if (!device) return { ok: false, status: 401, error: "unknown-device" };
  if (device.revokedAt !== null) return { ok: false, status: 403, error: "device-revoked", deviceId: device.id };
  const limited = () => !!ctx.allowDevice && !ctx.allowDevice(device.id);
  if (!verifyP256(device.signPub, envelopeSigningString(env), env.sig)) {
    return limited() ? { ok: false, status: 429, error: "rate-limited", deviceId: device.id } : { ok: false, status: 401, error: "bad-signature", deviceId: device.id };
  }
  if (Math.abs(env.ts - ctx.now) > CLOCK_SKEW_MS) return { ok: false, status: 400, error: "clock-skew", now: ctx.now, deviceId: device.id };
  if ((ctx.minTs !== undefined && env.ts < ctx.minTs) || !ctx.window(device).accept(env.seq)) {
    return limited() ? { ok: false, status: 429, error: "rate-limited", deviceId: device.id } : { ok: false, status: 409, error: "replay", deviceId: device.id };
  }
  const s = verifySessionToken(env.sess, ctx.sessionKey, ctx.devices, ctx.now);
  if (!s.ok || s.deviceId !== device.id) return { ok: false, status: 401, error: "no-session", deviceId: device.id };
  let body: unknown;
  try { body = JSON.parse(env.body); } catch { return { ok: false, status: 400, error: "bad-envelope", deviceId: device.id }; }
  if (!body || typeof body !== "object" || Array.isArray(body)) return { ok: false, status: 400, error: "bad-envelope", deviceId: device.id };
  return { ok: true, env, device, body: body as Record<string, unknown>, session: { iat: s.iat, exp: s.exp } };
}
