/** WP-REMOTE: atrapy do testów furtki — klucze urządzenia z WebCrypto (nieeksportowalny klucz prywatny, jak na
 *  stronie), stan nadzorcy, koperty. Dane zmyślone i neutralne („Studio Mac”, „Test Phone”). */
import { randomBytes, webcrypto } from "node:crypto";
import { createServer } from "node:net";
import { derivePasswordSync } from "../password";
import { envelopeSigningString, enrollProofString } from "../envelope";
import type { JwkP256, RemoteDevice, RemoteState } from "../state-schema";

export const TEST_PASSWORD = "quiet harbor lantern 7";
export const TEST_SALT = Buffer.from([...Array(16).keys()]);
/** Najmniejsza dozwolona liczba iteracji — testy nie czekają po 0,5 s na hasło. */
export const TEST_ITER = 100_000;
export const TEST_HASH = derivePasswordSync(TEST_PASSWORD, TEST_SALT, TEST_ITER).toString("base64url");
export const MAC_ID = "mac_00112233445566ff";

export interface DeviceKeys {
  signPub: JwkP256;
  ecdhPub: JwkP256;
  sign(data: string): Promise<string>;
}

const pubJwk = async (key: webcrypto.CryptoKey): Promise<JwkP256> => {
  const j = await webcrypto.subtle.exportKey("jwk", key);
  return { kty: "EC", crv: "P-256", x: j.x!, y: j.y! };
};

export async function makeDeviceKeys(): Promise<DeviceKeys> {
  const s = await webcrypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, false, ["sign", "verify"]) as webcrypto.CryptoKeyPair;
  const e = await webcrypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, false, ["deriveBits"]) as webcrypto.CryptoKeyPair;
  return {
    signPub: await pubJwk(s.publicKey), ecdhPub: await pubJwk(e.publicKey),
    sign: async (data) => Buffer.from(await webcrypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, s.privateKey, Buffer.from(data, "utf8"))).toString("base64url"),
  };
}

export function deviceRecord(id: string, keys: DeviceKeys, over: Partial<RemoteDevice> = {}): RemoteDevice {
  return { id, name: "Test Phone", kind: "iphone", signPub: keys.signPub, ecdhPub: keys.ecdhPub, createdAt: 1, approvedVia: "password",
    lastSeenAt: 1, seq: 0, validAfter: 0, revokedAt: null, ...over };
}

export interface StateOptions {
  origin?: string | null;
  enabled?: boolean;
  password?: boolean;
  devices?: RemoteDevice[];
  sessionKey?: string;
  lock?: RemoteState["account"]["lock"];
  tailnetOnly?: boolean;
  rev?: number;
  ack?: number;
  macEcdh: JwkP256;
}

export function makeState(o: StateOptions): RemoteState {
  return {
    v: 1, rev: o.rev ?? 1, ack: o.ack ?? 0, enabled: o.enabled ?? true, origin: o.origin === undefined ? null : o.origin,
    tailnetOnly: o.tailnetOnly ?? true,
    mac: { id: MAC_ID, name: "Studio Mac", ecdhPub: o.macEcdh },
    sessionKey: o.sessionKey ?? randomBytes(32).toString("base64url"),
    account: { id: "acct_0011223344556677", email: null,
      password: o.password === false ? null : { alg: "pbkdf2-sha256", iter: TEST_ITER, salt: TEST_SALT.toString("base64url"), hash: TEST_HASH, setAt: 1 },
      passkeys: [], lock: o.lock ?? null },
    devices: o.devices ?? [],
    push: { enabled: false, vapid: null, subs: [] },
  };
}

export async function enrollProof(keys: DeviceKeys, nonce: string, macId = MAC_ID): Promise<string> {
  return keys.sign(enrollProofString(macId, nonce, keys.signPub));
}

export async function envelope(keys: DeviceKeys, f: { dev: string; sess: string; seq: number; ts: number; kind: string; body?: unknown; mac?: string; enc?: string; v?: number }): Promise<Record<string, unknown>> {
  const body = JSON.stringify(f.body ?? {});
  const e = { mac: f.mac ?? MAC_ID, dev: f.dev, seq: f.seq, ts: f.ts, enc: f.enc ?? "none", kind: f.kind, body };
  return { v: f.v ?? 1, ...e, sess: f.sess, sig: await keys.sign(envelopeSigningString(e)) };
}

/** Wolny port z pętli zwrotnej (listen(0) → zamknięcie); nigdy 47823-47825. */
export async function freePort(): Promise<number> {
  for (;;) {
    const s = createServer();
    await new Promise<void>((r) => s.listen(0, "127.0.0.1", () => r()));
    const port = (s.address() as { port: number }).port;
    await new Promise<void>((r) => s.close(() => r()));
    if (port < 47823 || port > 47825) return port;
  }
}
