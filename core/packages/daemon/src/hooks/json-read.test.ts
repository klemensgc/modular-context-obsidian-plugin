/** hooks/json-read.ts: ścisły odczyt plików ustawień (D5 v2 §4.1, D5-14, D5-15, K0-15, H-13).
 *  Oczekiwane przyjęcie/odrzucenie wejść sprawdzone ręcznie z `json.loads(raw.decode("utf-8"))` instalatora
 *  (IH:270-278); test nie uruchamia interpretera Pythona. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  JsonReadError, UTF8_BOM, decodeStrict, hasReviverSource, hasUtf8Bom, isIndexKey, parseLossless, parseStrict,
  type JsonReadCode,
} from "./json-read";

const B = (s: string): Buffer => Buffer.from(s, "utf8");
const BOM = Buffer.from([0xef, 0xbb, 0xbf]);

function readCode(fn: () => unknown): JsonReadCode | null {
  try {
    fn();
    return null;
  } catch (error) {
    assert.ok(error instanceof JsonReadError, `oczekiwany JsonReadError, jest ${String(error)}`);
    return error.code;
  }
}

test("strict decode and lossless parse", () => {
  // BOM: jawna odmowa, zanim dekoder zdążyłby go zdjąć (D5-15; Python: JSONDecodeError → kod 3).
  assert.equal(readCode(() => parseStrict(Buffer.concat([BOM, B('{"a":1}')]))), "bom");
  // Zły UTF-8 (fatal, bez U+FFFD): bajt 0xFF, sekwencja nadmiarowa, surogat zakodowany w UTF-8, ucięta, > U+10FFFF.
  for (const bytes of [[0x7b, 0xff, 0x7d], [0x22, 0xc0, 0xaf, 0x22], [0x22, 0xed, 0xa0, 0x80, 0x22], [0x22, 0xe2, 0x82, 0x22],
    [0x22, 0xf4, 0x90, 0x80, 0x80, 0x22], [0xef, 0xbb]]) {
    assert.equal(readCode(() => parseStrict(Buffer.from(bytes))), "utf8", Buffer.from(bytes).toString("hex"));
  }
  // Składnia (jak json.loads): pusty plik, same białe znaki, przecinek na końcu, komentarz, apostrofy, surowa tabulacja w napisie, śmieci po wartości.
  for (const text of ["", "  \n\t\r ", '{"a":1,}', "// x\n{}", "{'a':1}", '"a\tb"', '{"a":1}{']) {
    assert.equal(readCode(() => parseStrict(B(text))), "syntax", JSON.stringify(text));
  }
  // Liczby, których JS nie odtworzy wiernie → lossy (D5-14): 1.0, 1e3, -0, -0.0, 2^53+1, 1e400, 1E2, 1e+2, 20 cyfr.
  for (const text of ["[1.0]", "[1e3]", "[-0]", "[-0.0]", "[9007199254740993]", '{"a":1e400}', "[1E2]", "[1e+2]", "[12345678901234567890]"]) {
    const r = parseLossless(text);
    assert.equal(r.lossy, true, text);
    assert.deepEqual(r.reasons, ["number"], text);
  }
  // Klucze-indeksy, które JS przestawia na początek obiektu → lossy.
  for (const text of ['{"0":1}', '{"b":1,"12":2}', '{"a":{"4294967294":1}}']) {
    const r = parseLossless(text);
    assert.equal(r.lossy, true, text);
    assert.deepEqual(r.reasons, ["index-key"], text);
  }
  assert.deepEqual(parseLossless('{"0":1.0}').reasons, ["index-key", "number"], "powody unikalne, w kolejności wystąpienia");
  // Zwykłe liczby i klucze → bez lossy; dane jak z JSON.parse.
  const plain = '{"model":"opus","n":[0,1,-3,100,0.1,2.5,1e-7,0.00001,9007199254740994],"t":true,"z":null,"01":1,"4294967295":2,"__proto__":{"x":1}}';
  const r = parseStrict(B(plain));
  assert.equal(r.lossy, false);
  assert.deepEqual(r.reasons, []);
  assert.equal(JSON.stringify(r.data), plain, "bez lossy = JSON.stringify odtwarza tekst (zapis zwarty)");
  assert.deepEqual(r.data, JSON.parse(plain));
  // Indeksy tablic to nie klucze obiektu.
  assert.equal(parseLossless("[[1,2],[3,[4,5]],{\"a\":[6]}]").lossy, false);
  assert.equal(hasReviverSource(), true, "H-13: Node ≥ 22 podaje context.source");
});

test("decodeStrict: BOM tylko na początku, bez zdejmowania; tekst UTF-8 bez zmian", () => {
  assert.deepEqual([...UTF8_BOM], [0xef, 0xbb, 0xbf]);
  assert.equal(hasUtf8Bom(Buffer.concat([BOM, B("{}")])), true);
  assert.equal(hasUtf8Bom(Buffer.from([0xef, 0xbb])), false);
  assert.equal(hasUtf8Bom(new Uint8Array()), false);
  assert.equal(readCode(() => decodeStrict(Buffer.concat([BOM, B("{}")]))), "bom");
  // U+FEFF dalej w pliku to zwykły znak: dekoder go nie zdejmuje, JSON.parse go odrzuca (Python tak samo).
  const tail = decodeStrict(B("{}﻿"));
  assert.equal(tail, "{}﻿");
  assert.equal(readCode(() => parseLossless(tail)), "syntax");
  assert.equal(decodeStrict(B('{"ł":"żółć 🎉"}')), '{"ł":"żółć 🎉"}');
  // Widok Buffera z puli (offset ≠ 0) dekodowany we własnych granicach.
  const pooled = B('xx{"a":1}yy').subarray(2, 9);
  assert.equal(decodeStrict(pooled), '{"a":1}');
});

test("JsonReadError: kod i etykieta bez treści pliku (O-4)", () => {
  const secret = '{"env":{"ANTHROPIC_API_KEY":"sk-ant-tajne"} nie json';
  try {
    parseStrict(B(secret));
    assert.fail("oczekiwany błąd składni");
  } catch (error) {
    assert.ok(error instanceof JsonReadError);
    assert.equal(error.code, "syntax");
    assert.equal(error.label, "SyntaxError");
    assert.equal(error.message, "SyntaxError");
    assert.equal(error.name, "JsonReadError");
    assert.equal((error as { cause?: unknown }).cause, undefined);
    assert.doesNotMatch(String(error.stack), /tajne|ANTHROPIC/);
  }
  assert.equal(new JsonReadError("bom").label, "BOM");
  assert.equal(new JsonReadError("utf8").label, "utf8");
});

test("NaN i Infinity to błąd składni (O-15), samotny surogat nie jest lossy (O-10)", () => {
  for (const text of ["NaN", "[Infinity]", '{"a":-Infinity}']) assert.equal(readCode(() => parseLossless(text)), "syntax", text);
  // Python przyjmie te literały i zapisze z powrotem — świadoma różnica (kod 3 po stronie TS), poza testem różnicowym.
  const lone = parseLossless('{"a":"\\ud800"}');
  assert.equal(lone.lossy, false);
  assert.equal(JSON.stringify(lone.data), '{"a":"\\ud800"}', "JSON.stringify zapisuje ucieczkę (ES2019)");
});

test("isIndexKey: kanoniczne liczby 0 … 2^32−2", () => {
  for (const key of ["0", "1", "12", "4294967294"]) assert.equal(isIndexKey(key), true, key);
  for (const key of ["", "01", "-1", "1.0", "1e3", " 1", "4294967295", "99999999999", "a", "１"]) assert.equal(isIndexKey(key), false, key);
  // Zgodność z silnikiem: indeksy idą na początek, reszta zostaje w kolejności wstawienia.
  const keys = ["b", "4294967295", "12", "01", "0", "4294967294"];
  const o = JSON.parse(`{${keys.map((k) => `${JSON.stringify(k)}:1`).join(",")}}`) as Record<string, number>;
  assert.deepEqual(Object.keys(o), [...keys.filter(isIndexKey).sort((a, b) => Number(a) - Number(b)), ...keys.filter((k) => !isIndexKey(k))]);
});

test("parseLossless: Node bez context.source → no-source (fail-closed)", () => {
  const original = JSON.parse;
  // Symulacja Node < 22: reviver dostaje tylko (klucz, wartość).
  JSON.parse = function parseWithoutSource(text: string, reviver?: (this: unknown, key: string, value: unknown) => unknown) {
    return original(text, reviver ? function (this: unknown, key: string, value: unknown) { return reviver.call(this, key, value); } : undefined);
  } as typeof JSON.parse;
  try {
    const r = parseLossless('{"a":1,"b":"x"}');
    assert.equal(r.lossy, true);
    assert.deepEqual(r.reasons, ["no-source"]);
    assert.equal(parseLossless('{"b":"x","c":[true,null]}').lossy, false, "bez liczb nie ma czego sprawdzać");
  } finally {
    JSON.parse = original;
  }
});
