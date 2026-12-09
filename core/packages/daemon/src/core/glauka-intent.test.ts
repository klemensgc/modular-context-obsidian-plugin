/** WP-GLAUKA-ROZMOWA §3.1: `classifyAsk` (tabela ≥ 40 zdań PL/EN, z dopowiedzeniami) i `detectLang`. Dane demo. */
import test from "node:test";
import assert from "node:assert/strict";
import { askDays, classifyAsk, detectLang, explicitOpen, type AskThread, type GlaukaIntent } from "./glauka-intent";

const TZ = "Europe/Warsaw";
const NOW = Date.parse("2030-01-15T12:30:00+01:00"); // wtorek
const D = "2030-01-15";
const ROWS = [{ id: "p:0:1", name: "Deck" }, { id: "p:0:2", name: "Docs" }, { id: "p:0:3", name: "Invoices" }, { id: "p:0:4", name: "Forms" },
  { id: "p:0:5", name: "Landing" }, { id: "p:0:6", name: "UI" }];
const T = (intent: GlaukaIntent, days: string[], refs: string[] = []): AskThread => ({ exchanges: [{ intent, days, refs, at: NOW - 60_000 }] });

const TABLE: [string, GlaukaIntent, string[], string[]?, AskThread?][] = [
  ["What did we do today?", "done", [D]],
  ["Co zrobiliśmy dzisiaj?", "done", [D]],
  ["Co robiliśmy dziś?", "done", [D]],
  ["co zrobilismy dzisiaj", "done", [D]],
  ["What did I send to the agents today?", "done", [D]],
  ["Summary of today please", "done", [D]],
  ["What did we do yesterday?", "done", ["2030-01-14"]],
  ["Co robiliśmy wczoraj?", "done", ["2030-01-14"]],
  ["Co było przedwczoraj?", "done", ["2030-01-13"]],
  ["What did we do on Friday?", "done", ["2030-01-11"]],
  ["Co zrobiliśmy w piątek?", "done", ["2030-01-11"]],
  ["What did we do on Monday?", "done", ["2030-01-14"]],
  ["Co zrobiliśmy w niedzielę?", "done", ["2030-01-13"]],
  ["What have we done so far?", "done", [D]],
  ["Podsumuj dzień", "done", [D]],
  ["What's happening now?", "now", []],
  ["Co się dzieje?", "now", []],
  ["Co teraz?", "now", []],
  ["Status?", "now", []],
  ["What's going on?", "now", []],
  ["Jak idzie?", "now", []],
  ["Co czeka na mnie?", "waiting", [D]],
  ["Na co czekają?", "waiting", [D]],
  ["What's waiting for me?", "waiting", [D]],
  ["What needs me?", "waiting", [D]],
  ["Co mam zrobić?", "waiting", [D]],
  ["What is Docs waiting for?", "agent", [D], ["p:0:2"]],
  ["What prompt did I send to Invoices?", "agent", [D], ["p:0:3"]],
  ["Jaki prompt wysłałem do Invoices?", "agent", [D], ["p:0:3"]],
  ["Co robi Deck?", "agent", [D], ["p:0:1"]],
  ["How is landing doing?", "agent", [D], ["p:0:5"]],
  ["Tell Invoices to add a test for a zero VAT rate.", "command", [], ["p:0:3"]],
  ["Powiedz Docs, żeby zostawił sekcję v1.", "command", [], ["p:0:2"]],
  ["Push Invoices to main.", "command", [], ["p:0:3"]],
  ["Tell Forms to try again.", "command", [], ["p:0:4"]],
  ["Otwórz Docs", "command", [], ["p:0:2"]],
  ["Please open Deck", "command", [], ["p:0:1"]],
  ["Stop Forms", "command", [], ["p:0:4"]],
  ["Can you tell Deck to add a pricing slide?", "command", [], ["p:0:1"]],
  ["Hej Glauka, wyślij Deck: dodaj slajd z cenami", "command", [], ["p:0:1"]],
  ["Open it", "command", [], ["p:0:2"], T("agent", [D], ["p:0:2"])],
  ["Otwórz go", "command", [], ["p:0:2"], T("agent", [D], ["p:0:2"])],
  ["And yesterday?", "done", ["2030-01-14"], [], T("done", [D])],
  ["A wczoraj?", "done", ["2030-01-14"], [], T("done", [D])],
  ["a w piątek?", "done", ["2030-01-11"], [], T("done", [D])],
  ["What did we push today?", "done", [D]],
  ["Hello!", "chat", [D]],
  ["Dzięki, super.", "chat", [D]],
  ["Do you like owls?", "chat", [D]],
  ["UI looks fine", "chat", [D], []],
];

test(`classifyAsk: tabela ${TABLE.length} zdań PL/EN (intencja, dni robocze, agenci, dopowiedzenia)`, () => {
  assert.ok(TABLE.length >= 40);
  for (const [msg, intent, days, ids, thread] of TABLE) {
    const h = classifyAsk(msg, thread ?? null, ROWS, NOW, TZ);
    assert.equal(h.intent, intent, `${msg} → intent ${h.intent}`);
    assert.deepEqual(h.days, days, `${msg} → days ${h.days}`);
    if (ids) assert.deepEqual(h.agentIds, ids, `${msg} → agents ${h.agentIds}`);
  }
});

test("classifyAsk: zaimek przy kilku refs zwraca wszystkie (model dopytuje); dopowiedzenie ma followup", () => {
  const h = classifyAsk("Open it", T("now", [], ["p:0:2", "p:0:4"]), ROWS, NOW, TZ);
  assert.deepEqual(h.agentIds, ["p:0:2", "p:0:4"]);
  assert.equal(h.followup, true);
  assert.equal(classifyAsk("What did we do today?", null, ROWS, NOW, TZ).followup, false);
});

test("classifyAsk: ta sama nazwa u kilku wierszy → wszystkie", () => {
  const rows = [{ id: "a", name: "Invoices" }, { id: "b", name: "Invoices" }];
  assert.deepEqual(classifyAsk("Open Invoices", null, rows, NOW, TZ).agentIds, ["a", "b"]);
});

test("dni robocze: o 01:33 „dzisiaj” = poprzedni dzień kalendarzowy", () => {
  const night = Date.parse("2030-01-16T01:33:00+01:00");
  assert.deepEqual(askDays("Co zrobiliśmy dzisiaj?", night, TZ), [D]);
  assert.deepEqual(classifyAsk("Co zrobiliśmy dzisiaj?", null, ROWS, night, TZ).days, [D]);
});

test("detectLang: polskie znaki i słowa → pl, angielskie → en, remis → profil", () => {
  assert.equal(detectLang("Co zrobiliśmy dzisiaj?"), "pl");
  assert.equal(detectLang("co zrobilismy dzisiaj"), "pl");
  assert.equal(detectLang("What did we do today?"), "en");
  assert.equal(detectLang("Open it"), "en");
  assert.equal(detectLang("Deck", "pl"), "pl");
  assert.equal(detectLang("Deck", "en"), "en");
  assert.equal(detectLang("Otwórz Docs"), "pl");
});

test("explicitOpen", () => {
  assert.equal(explicitOpen("Open it"), true);
  assert.equal(explicitOpen("Otwórz Docs"), true);
  assert.equal(explicitOpen("Please open Deck"), true);
  assert.equal(explicitOpen("What did we open?"), false);
});
