/** Pieczęć i wektory zgodności dla strony Swift (kontrakt.md §6). Wektory tworzy
 *  `MO_WRITE_VECTORS=1` (zmyślone dane), potem test sprawdza je przy każdym przebiegu. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { b64u, fromB64u, keyPairFromPrivate, newKeyPair, openSeal, SealError, sealForTest } from "./seal";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "..", "..");
const VECTORS = join(root, "src/mo/testing/seal-vectors.json");

interface Vector { name: string; moPrivate: string; moPublic: string; appEphemeralPrivate: string; epk: string; nonce: string; useId: string; values: string[]; box: string; ok: boolean }

test("pieczęć w obie strony, w tym długa wartość i znaki specjalne", () => {
  const kp = newKeyPair();
  const values = ["fake-ąę-\"'$`\\\n\t", "x".repeat(65536), ""];
  const sealed = sealForTest(kp.pub, values, "use_00000000000000aa");
  assert.deepEqual(openSeal(kp, sealed, "use_00000000000000aa"), values);
});

test("zły useId, zły znacznik, cudzy klucz → SealError", () => {
  const kp = newKeyPair();
  const sealed = sealForTest(kp.pub, ["fake-value-1"], "use_1");
  assert.throws(() => openSeal(kp, sealed, "use_2"), SealError);
  const box = fromB64u(sealed.box); box[box.length - 1] ^= 1;
  assert.throws(() => openSeal(kp, { ...sealed, box: b64u(box) }, "use_1"), SealError);
  assert.throws(() => openSeal(newKeyPair(), sealed, "use_1"), SealError);
  assert.throws(() => openSeal(kp, { ...sealed, epk: b64u(Buffer.alloc(32)) }, "use_1"), SealError);
});

test("wektory zgodności (seal-vectors.json)", () => {
  if (process.env.MO_WRITE_VECTORS === "1") {
    const make = (name: string, values: string[], ok: boolean): Vector => {
      const mo = randomBytes(32); const app = randomBytes(32); const nonce = randomBytes(12);
      const useId = `use_${randomBytes(8).toString("hex")}`;
      const moKp = keyPairFromPrivate(mo);
      const s = sealForTest(moKp.pub, values, useId, { ephemeral: keyPairFromPrivate(app), nonce });
      let box = s.box;
      if (!ok) { const b = fromB64u(box); b[b.length - 1] ^= 0x55; box = b64u(b); }
      return { name, moPrivate: b64u(mo), moPublic: b64u(moKp.pub), appEphemeralPrivate: b64u(app), epk: s.epk, nonce: s.nonce, useId, values, box, ok };
    };
    const vectors = [
      make("ascii", ["fake-token-not-real-0001"], true),
      make("two-fields-unicode", ["fake-user", "fake-pässwörd-🔑-\"'$`\\"], true),
      make("empty-and-newline", ["", "line1\nline2\n"], true),
      make("long", ["f".repeat(4096)], true),
      make("tampered-tag", ["fake-token-not-real-0002"], false),
    ];
    writeFileSync(VECTORS, `${JSON.stringify({ v: 1, info: "modularos/secrets/use/v1", note: "Fake data only. plaintext = UTF-8 JSON {\"v\":1,\"values\":[...]}, box = ciphertext || 16-byte tag.", vectors }, null, 2)}\n`);
  }
  assert.ok(existsSync(VECTORS), "seal-vectors.json missing");
  const file = JSON.parse(readFileSync(VECTORS, "utf8")) as { vectors: Vector[] };
  assert.ok(file.vectors.length >= 5);
  for (const v of file.vectors) {
    const moKp = keyPairFromPrivate(fromB64u(v.moPrivate));
    assert.equal(b64u(moKp.pub), v.moPublic, v.name);
    if (v.ok) {
      assert.deepEqual(openSeal(moKp, v, v.useId), v.values, v.name);
      const again = sealForTest(moKp.pub, v.values, v.useId, { ephemeral: keyPairFromPrivate(fromB64u(v.appEphemeralPrivate)), nonce: fromB64u(v.nonce) });
      assert.deepEqual(again, { epk: v.epk, nonce: v.nonce, box: v.box }, v.name);
    } else {
      assert.throws(() => openSeal(moKp, v, v.useId), SealError, v.name);
    }
  }
});
