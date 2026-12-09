/** Model sprzątania w panelu pluginu: karta TO REVIEW, której nikt nie obejrzał, wisi najwyżej
 *  2 h (ten sam próg co `tidy.unseenDoneMs` demona), potem panel pokazuje ją w STANDBY. Tylko widok — status trackera
 *  zostaje `to-review` (demon nie czyta wygaśnięcia jako „obejrzane”); żywych terminali panel nie ukrywa. */
import test from "node:test";
import assert from "node:assert/strict";
import { AgentTracker, REVIEW_MAX_MS, reviewExpired } from "@mc/shared";

const NOW = 1_800_000_000_000;
const card = (status: "to-review" | "working" | "dismissed" | "waiting", ageMs: number) => ({ status, stateChangedAt: NOW - ageMs });

test("TO REVIEW: tuż przed 2 h zostaje, tuż po → STANDBY; inne stany nie wygasają; 0 = nigdy", () => {
  assert.equal(REVIEW_MAX_MS, 2 * 3_600_000);
  assert.equal(reviewExpired(card("to-review", REVIEW_MAX_MS - 1), NOW), false);
  assert.equal(reviewExpired(card("to-review", REVIEW_MAX_MS + 1), NOW), true);
  for (const s of ["working", "dismissed", "waiting"] as const) assert.equal(reviewExpired(card(s, 10 * REVIEW_MAX_MS), NOW), false, s);
  assert.equal(reviewExpired(card("to-review", 10 * REVIEW_MAX_MS), NOW, 0), false);
});

test("AgentTracker.isReviewExpired: próg z opcji (ustawienie demona), zły getter = domyślny; status nie zmienia się", () => {
  let max = 30 * 60_000;
  const tr = new AgentTracker(() => undefined, { reviewMaxMs: () => max });
  const t = card("to-review", 31 * 60_000);
  assert.equal(tr.isReviewExpired(t, NOW), true);
  max = 60 * 60_000;
  assert.equal(tr.isReviewExpired(t, NOW), false, "próg czytany przy każdym sprawdzeniu");
  const broken = new AgentTracker(() => undefined, { reviewMaxMs: () => { throw new Error("x"); } });
  assert.equal(broken.isReviewExpired(card("to-review", REVIEW_MAX_MS + 1), NOW), true);
  assert.equal(t.status, "to-review");
});
