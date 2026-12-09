/** Wektor testowy pieczęci (core/packages/shared/telemetry/seal-vector.json): kanoniczny JSON, skrót właściwości,
 *  treść pieczęci i sama pieczęć. Ten sam plik sprawdza aplikacja (TelemetrySealVectorTests.swift), więc obie strony
 *  dają bajt w bajt ten sam tekst. Klucz HMAC nie leży w pliku: test składa go z bajtów 0…31. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { canonicalJson, propsDigest, sealMessage, sealWith, TelemetrySeal } from "./seal";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const vector = JSON.parse(readFileSync(join(root, "../shared/telemetry/seal-vector.json"), "utf8")) as {
  canonical: { input: unknown; canonical: string }[];
  seals: { event: string; id: string; props: Record<string, unknown>; propsDigest: string; message: string; seal: string }[];
};
const key = () => Buffer.from(Array.from({ length: 32 }, (_, i) => i));

test("wektor: kanoniczny JSON usługi daje dokładnie tekst z pliku", () => {
  assert.ok(vector.canonical.length >= 6);
  for (const c of vector.canonical) assert.equal(canonicalJson(c.input), c.canonical);
});

test("wektor: skrót właściwości, treść pieczęci i pieczęć", () => {
  assert.ok(vector.seals.length >= 3);
  const seal = new TelemetrySeal();
  assert.ok(seal.setKey(key()));
  for (const s of vector.seals) {
    const subject = { event: s.event, id: s.id, props: s.props };
    assert.equal(propsDigest(s.props), s.propsDigest);
    assert.equal(sealMessage(subject), s.message);
    assert.equal(sealWith(key(), subject), s.seal);
    assert.ok(seal.verify(subject, s.seal));
  }
});

test("wektor: plik jest czystym ASCII (znaki spoza zakresu zapisane jako \\u)", () => {
  const text = readFileSync(join(root, "../shared/telemetry/seal-vector.json"), "utf8");
  assert.ok(/^[\x20-\x7e\n]*$/.test(text));
  assert.ok(!/"key"\s*:/.test(text), "klucz nie leży w pliku");
});
