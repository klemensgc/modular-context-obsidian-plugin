/** Telefon, krok 1 (kontrakt §1.3, §9): wektory maskowania, czas na 64 KB, format zamiany, tryb bez reguł słabych.
 *  Wartości w wektorach są zmyślone i mają tylko poprawny kształt. */
import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { MASK_INPUT_MAX, maskSecrets, maskText } from "./secret-mask";
import vectorsRaw from "./testing/mask-vectors.json";

// Znacznik „⟪⟫” w mask-vectors.json rozcina atrapy sekretów (skan H3 eksportu publicznego); usuwany przed użyciem.
const vectors = JSON.parse(JSON.stringify(vectorsRaw).split("⟪⟫").join(""));
const V = vectors as { positive: { kind: string; secret: string; text: string }[]; negative: string[] };

test("mask: ≥ 40 wektorów dodatnich (≥ 2 na rodzaj) — wartość znika, zostaje [redacted:<rodzaj>]", () => {
  assert.ok(V.positive.length >= 40);
  const per = new Map<string, number>();
  for (const v of V.positive) per.set(v.kind, (per.get(v.kind) ?? 0) + 1);
  assert.ok(per.size >= 13, String(per.size)); // rodzaje z journal-mask.ts (jedno źródło reguł)
  for (const [k, n] of per) assert.ok(n >= 2, k);
  for (const v of V.positive) {
    const out = maskText(v.text);
    assert.ok(!out.includes(v.secret), `${v.kind}: wartość została`);
    assert.ok(out.includes(`[redacted:${v.kind}]`), `${v.kind}: ${out.replace(v.secret, "<S>")}`);
    // Żaden fragment ≥ 8 znaków wartości nie przeżywa (poza znanymi przedrostkami formatu).
    const tail = v.secret.slice(-8);
    assert.ok(!out.includes(tail), `${v.kind}: ogon wartości`);
  }
});

test("mask: ≥ 25 wektorów ujemnych zostaje nietkniętych", () => {
  assert.ok(V.negative.length >= 25);
  for (const t of V.negative) assert.equal(maskText(t), t, t);
});

test("mask: weak:false nie rusza skrótu commita ani base64, silne działają; strong liczy tylko silne", () => {
  const sha = "0123456789abcdef0123456789abcdef01234567";
  assert.equal(maskSecrets(`git checkout ${sha}`, { weak: false }).text, `git checkout ${sha}`);
  assert.equal(maskSecrets(`git checkout ${sha}`).text, "git checkout [redacted:hex]");
  const r = maskSecrets(`git checkout ${sha} && echo ${V.positive[0].secret}`, { weak: false });
  assert.equal(r.strong, 1);
  assert.ok(!r.text.includes(V.positive[0].secret));
  const w = maskSecrets(`x ${sha}`);
  assert.deepEqual([w.hits, w.strong], [1, 0]);
});

test("mask: 64 KB jednego znaku i 64 KB losowego base64 — każdy ≤ 50 ms; dłuższy tekst obcięty do MASK_INPUT_MAX", () => {
  const cases = ["a".repeat(MASK_INPUT_MAX), "a".repeat(MASK_INPUT_MAX - 1) + "g", "password=" + "x".repeat(MASK_INPUT_MAX - 9),
    randomBytes(48 * 1024).toString("base64").slice(0, MASK_INPUT_MAX), "A_".repeat(MASK_INPUT_MAX / 2), "export A".repeat(MASK_INPUT_MAX / 8)];
  for (const t of cases) {
    maskText(t); // rozgrzewka JIT
    const t0 = performance.now();
    maskText(t);
    const ms = performance.now() - t0;
    assert.ok(ms <= 50, `${ms.toFixed(1)} ms dla ${t.slice(0, 12)}…`);
  }
  assert.equal(maskText("b".repeat(MASK_INPUT_MAX + 100)).length <= MASK_INPUT_MAX, true);
});

test("mask: wejście nie-tekstowe → pusty napis; zamaskowany tekst maskowany drugi raz się nie zmienia", () => {
  assert.equal(maskText(undefined), "");
  assert.equal(maskText(42), "");
  for (const v of V.positive) { const once = maskText(v.text); assert.equal(maskText(once), once, v.kind); }
});

/** Regresja (`passwd X` wypadło: argumentem passwd jest nazwa użytkownika, nie hasło): 8 postaci sekretów przechodziło bez zmian. Wartości zmyślone. */
test("mask: regresja przeglądu — cookie, glpat, redis bez użytkownika, hasła w poleceniach", () => {
  const S = "Zq7xWv3Kp9Lm2Rt8";
  const cases = [
    `Cookie: session=${S}`,
    `Cookie: a=1; auth=${S}`,
    `Set-Cookie: sid=${S}; HttpOnly`,
    `token glpat-${S}abcdEFGH`,
    `redis://:${S}@h:6379`,
    `mysql -u root -p${S}`,
    `pwd=${S}`,
    `--password ${S}`,
  ];
  for (const c of cases) assert.ok(!maskText(c).includes(S), c.replace(S, "<S>"));
});

test("mask: wywołanie funkcji w przypisaniu nie jest sekretem", () => {
  for (const t of ["const token = getToken();", "const password = readPassword(opts);", "let secret = await loadSecret()"]) assert.equal(maskText(t), t, t);
});
