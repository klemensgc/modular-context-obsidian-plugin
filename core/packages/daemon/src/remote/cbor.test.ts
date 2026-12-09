/** WP-REMOTE fala 3: dekoder CBOR — poprawne struktury i odrzucenia bez nieobsłużonych wyjątków. */
import test from "node:test";
import assert from "node:assert/strict";
import { CborError, decodeCbor, decodeFirst, tryDecodeCbor } from "./cbor";
import { cborEncode } from "./testing/authenticator";

test("poprawne struktury: liczby, ujemne, bajty, tekst, tablice, mapy, proste", () => {
  const m = new Map<number | string, any>([[1, 2], [-1, -7], ["fmt", "none"], ["b", Buffer.from([1, 2, 3])], ["a", [true, false, null, 500, 70000]]]);
  const v = decodeCbor(cborEncode(m)) as Map<number | string, unknown>;
  assert.ok(v instanceof Map);
  assert.equal(v.get(1), 2);
  assert.equal(v.get(-1), -7);
  assert.equal(v.get("fmt"), "none");
  assert.deepEqual(v.get("b"), Buffer.from([1, 2, 3]));
  assert.deepEqual(v.get("a"), [true, false, null, 500, 70000]);
  // decodeFirst: liczba zużytych bajtów (klucz COSE w środku authData).
  const one = cborEncode(new Map([[3, -7]]));
  assert.equal(decodeFirst(Buffer.concat([one, Buffer.from([0xff, 0xff])])).end, one.length);
});

test("obcięte dane → CborError / undefined", () => {
  const full = cborEncode(new Map<string, any>([["authData", Buffer.alloc(40, 7)]]));
  for (let n = 0; n < full.length; n++) {
    assert.throws(() => decodeCbor(full.subarray(0, n)), CborError);
    assert.equal(tryDecodeCbor(full.subarray(0, n)), undefined);
  }
});

test("za głębokie zagnieżdżenie → błąd (bez przepełnienia stosu)", () => {
  const deep = Buffer.concat([Buffer.alloc(100_000, 0x81), Buffer.from([0x00])]);
  assert.throws(() => decodeCbor(deep), CborError);
  assert.throws(() => decodeCbor(Buffer.concat([Buffer.alloc(9, 0x81), Buffer.from([0])]), { maxDepth: 8 }), CborError);
});

test("za duża długość, za dużo elementów, nadmiar bajtów, tagi, float, nieokreślona długość → błąd", () => {
  assert.throws(() => decodeCbor(Buffer.from([0x5a, 0xff, 0xff, 0xff, 0xff])), CborError); // bajty 4 GB
  assert.throws(() => decodeCbor(Buffer.from([0x9a, 0x00, 0x10, 0x00, 0x00])), CborError); // tablica 1M
  assert.throws(() => decodeCbor(Buffer.from([0x1b, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])), CborError); // > 2^53
  assert.throws(() => decodeCbor(Buffer.from([0x01, 0x02])), CborError);
  assert.throws(() => decodeCbor(Buffer.from([0xc1, 0x00])), CborError);
  assert.throws(() => decodeCbor(Buffer.from([0xf9, 0x3c, 0x00])), CborError);
  assert.throws(() => decodeCbor(Buffer.from([0x9f, 0xff])), CborError);
  assert.throws(() => decodeCbor(Buffer.from([0xa2, 0x01, 0x01, 0x01, 0x02])), CborError); // powtórzony klucz
  assert.throws(() => decodeCbor(Buffer.from([0x62, 0xff, 0xfe])), CborError); // zły UTF-8
});

test("losowe śmieci: zawsze CborError albo wartość, nigdy inny wyjątek", () => {
  let seed = 42;
  const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) & 0xff;
  for (let i = 0; i < 2000; i++) {
    const b = Buffer.from(Array.from({ length: 1 + (i % 40) }, rnd));
    try { decodeCbor(b); } catch (e) { assert.ok(e instanceof CborError, String(e)); }
  }
});
