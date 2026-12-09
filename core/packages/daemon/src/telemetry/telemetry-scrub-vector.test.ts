/** Wektor czyszczenia tekstu zgłoszenia (core/packages/shared/telemetry/scrub-vector.json). Ten sam plik sprawdza
 *  aplikacja (TelemetryScrubTests.swift): gdy usługa nie odpowiada, aplikacja czyści tekst sama i zapisuje go w kolejce,
 *  więc oba czyściciele muszą dawać dokładnie ten sam wynik, a usługa przy odczycie nie może w nim niczego zmienić
 *  (pokazane = wysłane). Wejścia są fragmentami sklejanymi bez separatora: atrapy sekretów nie leżą w pliku w całości. */
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { scrubString } from "./scrub";
import { hostVariants } from "./validate";

const root = process.env.MC_DAEMON_ROOT ?? join(__dirname, "../..");
const file = join(root, "../shared/telemetry/scrub-vector.json");
const vector = JSON.parse(readFileSync(file, "utf8")) as {
  hostVariants: { raw: string; variants: string[] }[];
  context: { home: string; userNames: string[]; hostNames: string[]; maxLength: number };
  cases: { input: string[]; maxLength?: number; expected: string }[];
};
const ctx = (max?: number) => ({ ...vector.context, maxLength: max ?? vector.context.maxLength });

test("wektor czyszczenia: warianty nazwy komputera", () => {
  assert.ok(vector.hostVariants.length >= 3);
  for (const h of vector.hostVariants) assert.deepEqual(hostVariants(h.raw), h.variants, h.raw);
  assert.deepEqual(vector.context.hostNames, [...new Set(vector.hostVariants.flatMap((h) => h.variants))]);
});

test("wektor czyszczenia: usługa daje dokładnie oczekiwany tekst", () => {
  assert.ok(vector.cases.length >= 25);
  for (const c of vector.cases) assert.equal(scrubString(c.input.join(""), ctx(c.maxLength)), c.expected, c.input.join(""));
});

test("wektor czyszczenia: tekst już oczyszczony przechodzi przez usługę bez zmian (pokazane = wysłane)", () => {
  for (const c of vector.cases) assert.equal(scrubString(c.expected, ctx(c.maxLength)), c.expected, c.expected);
});

test("wektor czyszczenia: w oczekiwanym tekście nie ma żadnego kanarka", () => {
  const canaries = [/\/Users\//, /(?<![A-Za-z0-9])nora(?![A-Za-z0-9])/i, /Studio-of-Nora/i, /Nora.s Studio/i, /Noras-Studio/i, /acme-nora/i, /mbp/i, /@example\.com/, /\.ts\.net/, /\b100\.101\./, /192\.168\./, /fd7a:/i, /fe80:/i,
    /ph[cx]_/, /gh[p]_/, /sk-ant/, /\bAKIA/, /hunter2/, /s3cr3t/, /tskey-/, /600 700 800/, /4111 1111/, /DE89/, /44051401359/, /C:\\/];
  for (const c of vector.cases) {
    if (/version 1\.0\.0|already masked|^$/.test(c.input.join(""))) continue;
    for (const k of canaries) assert.ok(!k.test(c.expected), `${k} w ${c.expected}`);
  }
});

test("wektor czyszczenia: w pliku nie ma całej ścieżki katalogu domowego (ścieżki są rozcięte jak atrapy sekretów)", () => {
  assert.ok(!/[\\/]Users[\\/]/.test(JSON.stringify(vector.cases.map((c) => c.input))));
});

test("wektor czyszczenia: plik jest czystym ASCII", () => {
  assert.ok(/^[\x20-\x7e\n]*$/.test(readFileSync(file, "utf8")));
});
