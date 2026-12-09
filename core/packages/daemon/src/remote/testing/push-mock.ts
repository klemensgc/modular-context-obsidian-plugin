/** WP-REMOTE fala 3: atrapa usługi powiadomień przeglądarki (lokalny serwer na 127.0.0.1) i subskrypcja testowa,
 *  która umie odszyfrować treść RFC 8291 — jak przeglądarka. Bez sieci. */
import { createDecipheriv, createECDH, createHmac, createPublicKey, randomBytes, verify as cryptoVerify } from "node:crypto";
import { createServer, type IncomingHttpHeaders, type Server } from "node:http";

const hmac = (k: Buffer, d: Buffer) => createHmac("sha256", k).update(d).digest();
const expand = (prk: Buffer, info: Buffer, len: number) => hmac(prk, Buffer.concat([info, Buffer.from([1])])).subarray(0, len);

export interface TestSubscription { p256dh: string; auth: string; decrypt(body: Buffer): Buffer }

/** Subskrypcja jak w przeglądarce: para ECDH P-256 + 16 B `auth`; `uaPrivate` dla wektora RFC 8291. */
export function makeSubscription(uaPrivate?: Buffer, authSecret?: Buffer): TestSubscription {
  const ua = createECDH("prime256v1");
  if (uaPrivate) ua.setPrivateKey(uaPrivate); else ua.generateKeys();
  const auth = authSecret ?? randomBytes(16);
  const uaPub = ua.getPublicKey();
  return {
    p256dh: uaPub.toString("base64url"), auth: auth.toString("base64url"),
    decrypt(body: Buffer): Buffer {
      const salt = body.subarray(0, 16);
      const rs = body.readUInt32BE(16);
      const idlen = body[20];
      const asPub = body.subarray(21, 21 + idlen);
      const ct = body.subarray(21 + idlen);
      if (ct.length > rs) throw new Error("multi-record");
      const shared = ua.computeSecret(asPub);
      const ikm = expand(hmac(auth, shared), Buffer.concat([Buffer.from("WebPush: info\0"), uaPub, asPub]), 32);
      const prk = hmac(salt, ikm);
      const cek = expand(prk, Buffer.from("Content-Encoding: aes128gcm\0"), 16);
      const nonce = expand(prk, Buffer.from("Content-Encoding: nonce\0"), 12);
      const d = createDecipheriv("aes-128-gcm", cek, nonce);
      d.setAuthTag(ct.subarray(ct.length - 16));
      const plain = Buffer.concat([d.update(ct.subarray(0, ct.length - 16)), d.final()]);
      let end = plain.length - 1;
      while (end >= 0 && plain[end] === 0) end--;
      if (plain[end] !== 2) throw new Error("bad-delimiter");
      return plain.subarray(0, end);
    },
  };
}

/** Sprawdza nagłówek `Authorization: vapid t=…, k=…`: podpis ES256 kluczem `k`, zwraca roszczenia albo null. */
export function checkVapid(header: string | undefined): { aud: string; exp: number; sub: string; k: string } | null {
  const m = /^vapid t=([A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+), k=([A-Za-z0-9_-]+)$/.exec(header ?? "");
  if (!m) return null;
  const [h, c] = m[1].split(".");
  const head = JSON.parse(Buffer.from(h, "base64url").toString());
  if (head.alg !== "ES256" || head.typ !== "JWT") return null;
  const k = Buffer.from(m[3], "base64url");
  const key = createPublicKey({ format: "jwk", key: { kty: "EC", crv: "P-256", x: k.subarray(1, 33).toString("base64url"), y: k.subarray(33).toString("base64url") } });
  if (!cryptoVerify("sha256", Buffer.from(m[1]), { key, dsaEncoding: "ieee-p1363" }, Buffer.from(m[2], "base64url"))) return null;
  return { ...JSON.parse(Buffer.from(c, "base64url").toString()), k: m[3] };
}

export interface PushRequest { path: string; headers: IncomingHttpHeaders; body: Buffer }

export interface PushMock { url: string; requests: PushRequest[]; status: number; close(): Promise<void> }

/** Atrapa końcówki: zapisuje żądania, odpowiada `status` (domyślnie 201). */
export async function startPushMock(): Promise<PushMock> {
  const requests: PushRequest[] = [];
  const mock = { status: 201 } as PushMock;
  const server: Server = createServer((req, res) => {
    const parts: Buffer[] = [];
    req.on("data", (c) => parts.push(c));
    req.on("end", () => {
      requests.push({ path: req.url ?? "", headers: req.headers, body: Buffer.concat(parts) });
      res.writeHead(mock.status);
      res.end();
    });
  });
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", () => r()));
  const port = (server.address() as { port: number }).port;
  mock.url = `http://127.0.0.1:${port}`;
  mock.requests = requests;
  mock.close = () => new Promise((r) => { server.closeAllConnections?.(); server.close(() => r()); });
  return mock;
}
