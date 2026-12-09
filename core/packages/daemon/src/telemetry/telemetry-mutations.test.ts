/** Uprząż mutacyjna: każda reguła walidatora, czyściciela, ramek i filtra linii wyłączona z osobna musi dać
 *  co najmniej jedną porażkę zestawu (testing/suite.ts). Zielony zestaw przy wyłączonej regule = reguła bez testu. */
import test from "node:test";
import assert from "node:assert/strict";
import { VALIDATE_RULES } from "./validate";
import { SCRUB_STEPS, FRAME_RULES, LOG_FILTER_RULES, LOG_STRUCT_RULES } from "./scrub";
import { runSuite } from "./testing/suite";

export const ALL_RULES = [...VALIDATE_RULES.map((r) => r.id), ...SCRUB_STEPS.map((r) => r.id), ...FRAME_RULES.map((r) => r.id),
  ...LOG_FILTER_RULES.map((r) => r.id), ...LOG_STRUCT_RULES];

test("identyfikatory reguł są unikalne", () => {
  assert.equal(new Set(ALL_RULES).size, ALL_RULES.length);
});

test("zestaw zielony bez mutacji", () => {
  assert.deepEqual(runSuite(), []);
});

for (const id of ALL_RULES) {
  test(`mutacja: bez reguły ${id} zestaw jest czerwony`, () => {
    const fails = runSuite(new Set([id]));
    assert.ok(fails.length > 0, `reguła ${id} nie ma testu, który ją pilnuje`);
  });
}
