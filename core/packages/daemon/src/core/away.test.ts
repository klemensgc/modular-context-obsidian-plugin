/** R3 C1 (S6): nieobecność właściciela i karta powrotu — próg bezczynności, przerwa zegara (uśpienie), powrót przy
 *  bezczynności < 3 s, pusta suma → bez karty, `ack` z nieaktualnym id → false (409), zdarzenia z wierszy i księgi. */
import test from "node:test";
import assert from "node:assert/strict";
import { AwayTracker, AWAY_ID_RE, AWAY_RETURNED_TTL_MS, sanitizeAwayAfterMs, validAwayAfterMs } from "./away";
import type { DockAgent, DockGroup } from "./dock-server";
import { NOW, r3Rig, rowId, wfRun } from "../testing/r3-c1-rig";

function row(n: number, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id: rowId(n), sessionId: `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`, name: `r${n}`, glyphSvg: "", group,
    kind: "interactive", detail: { kind: "doing", text: "" }, meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: true,
    active: false, workflows: [], where: "", verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, ...over } as DockAgent;
}
const MIN = 60_000;

test("ustawienie awayAfterMs: 0 = wyłączone, 60 000–3 600 000; inne wartości → domyślne 300 000 (walidacja łatki odrzuca)", () => {
  assert.equal(sanitizeAwayAfterMs(0), 0);
  assert.equal(sanitizeAwayAfterMs(60_000), 60_000);
  assert.equal(sanitizeAwayAfterMs(3_600_000), 3_600_000);
  for (const v of [59_999, 3_600_001, "5", null, 1.5, undefined]) assert.equal(sanitizeAwayAfterMs(v), 300_000, String(v));
  assert.equal(validAwayAfterMs(0), true);
  assert.equal(validAwayAfterMs(30_000), false);
  const off = new AwayTracker({ awayAfterMs: () => 0 });
  off.tick(NOW, 10 * 60_000);
  assert.equal(off.view(), null, "0 = pola away nie ma");
});

test("bezczynność ≥ próg → away (since = now − idle); powrót < 3 s → returned z sumą; ack z nieaktualnym id → false; ack → present", () => {
  const a = new AwayTracker({ awayAfterMs: () => 300_000 });
  const first = a.view()!;
  assert.match(first.id, AWAY_ID_RE);
  assert.deepEqual({ ...first, id: "x" }, { id: "x", state: "present", since: null, returnedAt: null, finished: [], waiting: [], failed: [], workflows: [] });
  const visible = [rowId(1), rowId(2), rowId(3), rowId(4)];
  const turn = new Map<string, number>([[rowId(1), 120_000], [rowId(2), 4_000]]);
  a.observe([row(1, "working"), row(2, "working"), row(3, "working"), row(4, "working")], visible, (id) => turn.get(id) ?? null, MIN, []);
  a.tick(NOW, 200_000);
  assert.equal(a.state, "present", "poniżej progu");
  a.tick(NOW + 1_500, 310_000);
  assert.equal(a.state, "away");
  const away = a.view()!;
  assert.notEqual(away.id, first.id, "nowe id na każdą nieobecność");
  assert.equal(away.since, NOW + 1_500 - 310_000);
  // W czasie nieobecności: 1 kończy długą turę, 2 krótką (nie liczy się), 3 pyta, 4 utknął.
  a.observe([row(1, "done"), row(2, "done"), row(3, "needs"), row(4, "needs", { detail: { kind: "stuck", text: "" } })], visible,
    (id) => turn.get(id) ?? null, MIN, [{ id: "wf_a0000001", rowId: rowId(1), sessionId: "s", outcome: "completed" }]);
  a.tick(NOW + 3_000, 400_000);
  assert.equal(a.state, "away", "nadal bezczynny");
  a.tick(NOW + 4_500, 1_000);
  const back = a.view()!;
  assert.deepEqual({ ...back, id: "x" }, { id: "x", state: "returned", since: away.since, returnedAt: NOW + 4_500,
    finished: [rowId(1)], waiting: [rowId(3)], failed: [rowId(4)], workflows: ["wf_a0000001"] });
  assert.equal(a.ack("aw_000000000000"), false, "nieaktualne id = 409 changed");
  assert.equal(a.state, "returned");
  assert.equal(a.ack(back.id), true);
  assert.equal(a.state, "present");
  assert.equal(a.ack(back.id), true, "ack bieżącego id w present — bez zmian, ok");
});

test("przerwa zegara > 60 s (uśpienie Maca) → away od ostatniego tiku; obejrzany wiersz znika z finished; pusta suma → present bez karty", () => {
  const a = new AwayTracker({ awayAfterMs: () => 300_000 });
  const visible = [rowId(1)];
  a.observe([row(1, "working")], visible, () => 90_000, MIN, []);
  a.tick(NOW, 1_000);
  a.tick(NOW + 1_500, null);
  a.tick(NOW + 3_600_000, null);
  assert.equal(a.state, "away", "przerwa zegara bez danych o bezczynności też zaczyna nieobecność");
  assert.equal(a.view()!.since, NOW + 1_500);
  a.observe([row(1, "done")], visible, () => 90_000, MIN, []);
  // Właściciel obejrzał wiersz (done → idle) zanim wrócił do biurka.
  a.observe([row(1, "idle")], visible, () => 90_000, MIN, []);
  a.tick(NOW + 3_601_500, 500);
  assert.equal(a.state, "present", "pusta suma → bez karty");
  // Karta bez potwierdzenia znika po 10 min.
  a.observe([row(1, "working")], visible, () => 90_000, MIN, []);
  a.tick(NOW + 4_000_000, 400_000);
  a.observe([row(1, "done")], visible, () => 90_000, MIN, []);
  a.tick(NOW + 4_001_500, 100);
  assert.equal(a.state, "returned");
  a.tick(NOW + 4_001_500 + AWAY_RETURNED_TTL_MS + 1, 100);
  assert.equal(a.state, "present");
});

test("bez danych o bezczynności (null) nieobecność się nie zaczyna; wiersz spoza mine.visible nie trafia do karty", () => {
  const a = new AwayTracker({ awayAfterMs: () => 60_000 });
  a.tick(NOW, null);
  a.tick(NOW + 1_000, null);
  assert.equal(a.state, "present");
  a.observe([row(1, "working"), row(9, "working")], [rowId(1)], () => 120_000, MIN, []);
  a.tick(NOW + 2_000, 61_000);
  a.observe([row(1, "done"), row(9, "done")], [rowId(1)], () => 120_000, MIN, []);
  a.tick(NOW + 3_000, 0);
  assert.deepEqual(a.view()!.finished, [rowId(1)]);
});

test("DockCore: away w GET (ownerIdle), finished z TurnClock (krótka tura się nie liczy), workflow z księgi, ackAway; awayAfterMs=0 → brak pola", async (t) => {
  let idle: number | null = 1_000;
  const r = await r3Rig(t, [{ n: 1 }, { n: 2 }], { ownerIdle: async () => idle });
  const sampler = (r.core as unknown as { idle: { settle(): Promise<void> } }).idle;
  const read = async () => { r.rows(); await sampler.settle(); r.rows(); return r.core.awayView()!; };
  assert.equal((await read()).state, "present");
  r.work(1, NOW + 1_000);
  r.work(2, NOW + 1_000);
  r.runs(1, [wfRun("wf_aw000001", { startedAt: NOW - 600_000 })]);
  await read();
  idle = 400_000;
  r.setNow(NOW + 10_000);
  assert.equal((await read()).state, "away");
  r.finish(2, NOW + 14_000);
  r.rows();
  r.finish(1, NOW + 120_000);
  r.runs(1, [wfRun("wf_aw000001", { state: "done", outcome: "completed", startedAt: NOW - 600_000, updatedAt: NOW + 119_000, endedAt: NOW + 119_000 })]);
  r.rows();
  r.setNow(NOW + 130_000);
  r.rows();
  idle = 500;
  r.setNow(NOW + 140_000);
  const back = await read();
  assert.equal(back.state, "returned");
  assert.deepEqual(back.waiting, []);
  assert.deepEqual(back.finished, [rowId(1)], "długa tura z końcem workflowu tak; krótka tura (14 s) nie liczy się jako skończona");
  assert.deepEqual(back.workflows, ["wf_aw000001"]);
  assert.equal(r.core.ackAway("aw_000000000000"), false);
  assert.equal(r.core.ackAway(back.id), true);
  assert.equal(r.core.awayView()!.state, "present");
  assert.deepEqual(r.logs.filter(([e]) => e.startsWith("away.")).map(([e, f]) => [e, f]), [
    ["away.start", { cause: "idle" }], ["away.return", { n: back.finished.length + back.workflows.length }], ["away.ack", {}]]);
  await r.core.setSettings({ awayAfterMs: 0 });
  assert.equal(r.core.awayView(), null);
});
