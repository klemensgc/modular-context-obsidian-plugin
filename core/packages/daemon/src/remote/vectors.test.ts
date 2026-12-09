/** WP-REMOTE §5.4: wektory wspólne dla TS i Swift (policzone 17.11). Zmiana któregokolwiek = zmiana kontraktu 1A ↔ 1B. */
import test from "node:test";
import assert from "node:assert/strict";
import { derivePasswordSync, verifyPassword } from "./password";
import { syncMac } from "./authority";
import { makeSessionToken } from "./session-token";
import { envelopeSigningString, enrollProofString } from "./envelope";

const SALT = Buffer.from([...Array(16).keys()]);

test("PBKDF2-SHA256 600 000, NFC, bez przycinania — dwa wektory", async () => {
  assert.equal(SALT.toString("base64url"), "AAECAwQFBgcICQoLDA0ODw");
  assert.equal(derivePasswordSync("correct horse battery staple 42", SALT).toString("base64url"), "Jy1a2PyoDMql9KGLrwuAdAvK6l5zh-qw9CabdpAtYD4");
  assert.equal(Buffer.byteLength("zażółć gęślą jaźń 7"), 28);
  assert.equal(derivePasswordSync("zażółć gęślą jaźń 7", SALT).toString("base64url"), "S6PWS2MZkLJyOP3Jh1dp3-0gLGbzPTUOARa5XsEZNoE");
  // NFD tego samego napisu daje ten sam wynik (normalizacja), spacja na końcu — inny (bez przycinania).
  assert.equal(derivePasswordSync("zażółć gęślą jaźń 7".normalize("NFD"), SALT).toString("base64url"), "S6PWS2MZkLJyOP3Jh1dp3-0gLGbzPTUOARa5XsEZNoE");
  const rec = { alg: "pbkdf2-sha256" as const, iter: 600_000, salt: SALT.toString("base64url"), hash: "Jy1a2PyoDMql9KGLrwuAdAvK6l5zh-qw9CabdpAtYD4", setAt: 1 };
  assert.equal(await verifyPassword("correct horse battery staple 42", rec), true);
  assert.equal(await verifyPassword("correct horse battery staple 42 ", rec), false);
  assert.equal(await verifyPassword(42, rec), false);
});

test("MAC sync: HMAC-SHA256(supKey, bajty UTF-8 payload)", () => {
  const supKey = Buffer.from([...Array(32).keys()].map((i) => i + 1));
  assert.equal(supKey.toString("base64url"), "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA");
  const payload = '{"v":1,"rev":3,"status":{"gate":"listening","port":47961},"pending":[],"ops":[]}';
  assert.equal(syncMac(supKey, payload), "69Q5Tg5F3mdFmSoZQVIuYW_ed3ZDYlcE9FnQv1f-1ko");
});

test("żeton sesji mo1", () => {
  const key = Buffer.from([...Array(32).keys()].map((i) => 255 - i));
  assert.equal(key.toString("base64url"), "__79_Pv6-fj39vX08_Lx8O_u7ezr6uno5-bl5OPi4eA");
  assert.equal(makeSessionToken(key, "dev_0123456789abcdef", 1795000000, 1797592000, Buffer.from([...Array(12).keys()])),
    "mo1.dev_0123456789abcdef.1795000000.1797592000.AAECAwQFBgcICQoL.U1u6LBCRFTUOSNqdZZS0ar_-_TSlE9dAUyFA9dSHYbk");
});

test("napis do podpisu koperty i dowód zapisu urządzenia", () => {
  assert.equal(envelopeSigningString({ mac: "mac_00112233445566ff", dev: "dev_0123456789abcdef", seq: 42, ts: 1795000000000, enc: "none", kind: "answer",
    body: '{"id":"p:1:2","requestId":"req-12345678","option":0}' }),
  "mo-remote-v1\nmac_00112233445566ff\ndev_0123456789abcdef\n42\n1795000000000\nnone\nanswer\n7hIInbxJDWFDMhQwsSDXrxp4RHA5zcSl7Y7tI-BoeVg");
  const x = Buffer.alloc(32, 1).toString("base64url"), y = Buffer.alloc(32, 2).toString("base64url");
  assert.equal(enrollProofString("mac_00112233445566ff", "AAECAwQFBgcICQoLDA0ODw", { kty: "EC", crv: "P-256", x, y }),
    "mo-remote-enroll-v1\nmac_00112233445566ff\nAAECAwQFBgcICQoLDA0ODw\n-Biv03ptw7yS-0RzEBEncAbbTvpukCPNdGjAIzXSKk0");
});
