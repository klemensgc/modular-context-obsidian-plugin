/** Agent Gallery 1B: maskowanie danych osobowych (`pii-mask.ts`) — trafienia z sumą kontrolną, brak fałszywych trafień
 *  na hashach, wersjach, datach i portach. Dane zmyślone (numery testowe z dokumentacji). */
import test from "node:test";
import assert from "node:assert/strict";
import { ibanValid, luhnValid, maskAll, maskPii, maskPiiCount, nipValid, peselValid } from "./pii-mask";

test("sumy kontrolne: PESEL, NIP, IBAN, Luhn", () => {
  assert.equal(peselValid("44051401359"), true);
  assert.equal(peselValid("44051401358"), false);
  assert.equal(nipValid("1234563218"), true);
  assert.equal(nipValid("1234563219"), false);
  assert.equal(ibanValid("PL61109010140000071219812874"), true);
  assert.equal(ibanValid("PL61109010140000071219812875"), false);
  assert.equal(luhnValid("4111 1111 1111 1111"), true);
  assert.equal(luhnValid("4111 1111 1111 1112"), false);
});

test("zamiany: e-mail, telefon PL i międzynarodowy, PESEL, NIP, IBAN, karta", () => {
  const r = maskPiiCount([
    "Write to jan.kowalski@example.com or call 601 234 567.",
    "Abroad: +44 20 7946 0958, home +48 601-234-567.",
    "PESEL 44051401359, NIP 123-456-32-18, account PL61 1090 1014 0000 0712 1981 2874.",
    "Card 4111 1111 1111 1111.",
  ].join("\n"));
  assert.doesNotMatch(r.text, /example\.com|601 234 567|7946|44051401359|456-32-18|1090 1014|4111/);
  assert.match(r.text, /\[email\]/); assert.match(r.text, /\[phone\]/); assert.match(r.text, /\[id\]/); assert.match(r.text, /\[account\]/); assert.match(r.text, /\[card\]/);
  assert.deepEqual(r.counts, { email: 1, phone: 3, id: 2, account: 1, card: 1 });
});

test("bez fałszywych trafień: hash, wersja, data, port, numer zadania, zła suma", () => {
  const text = "commit 5e7c0b2 and 3973241, v1.12.3, 2026-11-18 23:35, port 47823, PR #330, issue 1234567890, 12345678901";
  assert.equal(maskPii(text), text);
});

test("maskAll = sekrety + dane osobowe", () => {
  const out = maskAll("key s" + "k-ant-api03-abcdefghijklmnopqrstuvwxyz and mail a@b.io");
  assert.match(out, /\[redacted:anthropic-key\]/);
  assert.match(out, /\[email\]/);
});
