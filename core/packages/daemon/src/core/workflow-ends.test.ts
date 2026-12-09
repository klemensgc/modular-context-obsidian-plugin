/** R3 C1 (S3): księga końców ważnych workflowów — ważny vs krótki przebieg, wiersz spoza `mine`, każda droga „obejrzane”
 *  (focus, open, ok, ack, panel, prompt ≥ 60 s po końcu; prompt 10 s po końcu NIE; prompt z automatycznej wysyłki NIE),
 *  retencja, restart (stare końce zapisane jako obejrzane, bez karty), emisja do `R3Bridge` raz na wpis. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { WorkflowEndLedger, WORKFLOW_END_SEEN_MS, WORKFLOW_END_UNSEEN_MS } from "./workflow-ends";
import type { R3WorkflowEnd } from "./r3-bridge";
import type { DockAgent, DockGroup } from "./dock-server";
import type { WorkflowRun } from "./workflows";
import { NOW, r3Rig, rowId, SID, TAB_A, wfRun } from "../testing/r3-c1-rig";

const MIN = 60_000;
function row(n: number, group: DockGroup, runs: WorkflowRun[], over: Partial<DockAgent> = {}): DockAgent {
  return { id: rowId(n), sessionId: SID(n), name: `r${n}`, glyphSvg: "", group, kind: "interactive", detail: { kind: "doing", text: "" },
    meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: true, active: false, workflows: runs, where: "", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, ...over } as DockAgent;
}
const ended = (id: string, startedAt: number, endedAt: number, over: Partial<WorkflowRun> = {}): WorkflowRun =>
  wfRun(id, { state: "done", outcome: "completed", startedAt, updatedAt: endedAt, endedAt, done: 11,
    phases: [{ title: "A", total: 3, done: 3, running: 0 }, { title: "B", total: 4, done: 4, running: 0 }, { title: "C", total: 0, done: 0, running: 0 }], ...over });

function ledger(now: { t: number }, file: string | null = null) {
  const emitted: R3WorkflowEnd[] = [];
  const logs: string[] = [];
  const l = new WorkflowEndLedger({ file, now: () => now.t, emit: (e) => emitted.push(e), log: (e) => logs.push(e) });
  return { l, emitted, logs };
}

test("księga: ważny przebieg (≥ 60 s) → wpis i jedna emisja; krótki i wiersz spoza mine → nic; failed z liczbami faz i agentów", () => {
  const now = { t: NOW };
  const { l, emitted, logs } = ledger(now);
  const run = wfRun("wf_long0001", { startedAt: NOW - 1_200_000 });
  const short = wfRun("wf_short001", { startedAt: NOW - 1_000 });
  const outside = wfRun("wf_outside1", { startedAt: NOW - 1_200_000 });
  l.observe([row(1, "working", [run]), row(2, "working", [short]), row(3, "working", [outside], { closed: true })], now.t, MIN);
  now.t = NOW + 5_000;
  l.observe([row(1, "done", [ended("wf_long0001", NOW - 1_200_000, NOW + 4_000)]), row(2, "done", [ended("wf_short001", NOW - 1_000, NOW + 4_000)]),
    row(3, "done", [ended("wf_outside1", NOW - 1_200_000, NOW + 4_000)], { closed: true })], now.t, MIN, new Map([[rowId(1), TAB_A.id]]));
  const v = l.view();
  assert.deepEqual(v, [{ id: "wf_long0001", rowId: rowId(1), sessionId: SID(1), tabId: TAB_A.id, name: "Wave 11", outcome: "completed",
    startedAt: NOW - 1_200_000, endedAt: NOW + 4_000, phases: { done: 2, total: 3 }, agents: { done: 11, total: 11 }, seenAt: null, seenVia: null }]);
  assert.equal(emitted.length, 1);
  assert.deepEqual(emitted[0], { id: "wf_long0001", rowId: rowId(1), sessionId: SID(1), name: "Wave 11", outcome: "completed",
    startedAt: NOW - 1_200_000, endedAt: NOW + 4_000, phases: { done: 2, total: 3 }, agents: { done: 11, total: 11 } }, "bez tabId i seen w emisji");
  // Kolejne przeglądy nie dublują wpisu ani emisji.
  l.observe([row(1, "done", [ended("wf_long0001", NOW - 1_200_000, NOW + 4_000)])], now.t + 1_000, MIN);
  assert.equal(l.view().length, 1);
  assert.equal(emitted.length, 1);
  assert.deepEqual(logs.filter((e) => e === "wfend.record"), ["wfend.record"]);
  // Porażka: stopped bez rekordu = killed; z rekordem failed.
  l.observe([row(4, "working", [wfRun("wf_fail0001", { startedAt: NOW - 900_000 })])], now.t, MIN);
  l.observe([row(4, "needs", [ended("wf_fail0001", NOW - 900_000, NOW + 6_000, { state: "stopped", outcome: "failed", done: 6, total: 9,
    phases: [{ title: "A", total: 2, done: 2, running: 0 }, { title: "B", total: 3, done: 3, running: 0 }, { title: "C", total: 3, done: 1, running: 0 }, { title: "D", total: 1, done: 0, running: 0 }] })])], now.t + 2_000, MIN);
  l.observe([row(5, "working", [wfRun("wf_kill0001", { startedAt: NOW - 900_000 })])], now.t, MIN);
  l.observe([row(5, "idle", [ended("wf_kill0001", NOW - 900_000, NOW + 6_000, { state: "stopped", outcome: undefined })])], now.t + 2_000, MIN);
  const byId = Object.fromEntries(l.view().map((e) => [e.id, e]));
  assert.deepEqual([byId.wf_fail0001.outcome, byId.wf_fail0001.phases, byId.wf_fail0001.agents], ["failed", { done: 2, total: 4 }, { done: 6, total: 9 }]);
  assert.equal(byId.wf_kill0001.outcome, "killed");
});

test("księga: obejrzane — markSeen idempotentne (pierwsze seenAt), nieznany → null; markSeenFor po rowId albo sessionId, prompt tylko ≥ 60 s po końcu", () => {
  const now = { t: NOW };
  const { l } = ledger(now);
  l.observe([row(1, "working", [wfRun("wf_a0000001")])], now.t, MIN);
  now.t = NOW + 1_000;
  l.observe([row(1, "done", [ended("wf_a0000001", NOW - 600_000, NOW + 500)])], now.t, MIN);
  assert.deepEqual(l.markSeen("wf_a0000001", "ok", NOW + 2_000), { id: "wf_a0000001", seenAt: NOW + 2_000 });
  assert.deepEqual(l.markSeen("wf_a0000001", "open", NOW + 9_000), { id: "wf_a0000001", seenAt: NOW + 2_000 }, "drugi raz = pierwsze seenAt");
  assert.equal(l.view()[0].seenVia, "ok");
  assert.equal(l.markSeen("wf_nope0001", "ok", NOW), null);
  // Drugi koniec tej samej sesji: prompt 10 s po końcu nie liczy się, 60 s po — tak. Dopasowanie po sessionId (nowe id wiersza).
  l.observe([row(1, "working", [wfRun("wf_b0000001", { startedAt: NOW + 10_000 })])], NOW + 10_000, MIN);
  l.observe([row(1, "done", [ended("wf_b0000001", NOW + 10_000, NOW + 400_000)])], NOW + 400_000, MIN);
  assert.equal(l.view()[0].id, "wf_b0000001");
  assert.equal(l.markSeenFor(null, SID(1), "prompt", NOW + 410_000, NOW + 410_000 - 60_000), 0, "prompt 10 s po końcu");
  assert.equal(l.markSeenFor(null, SID(1), "prompt", NOW + 460_000, NOW + 460_000 - 60_000), 1, "prompt 60 s po końcu");
  assert.deepEqual([l.view()[0].seenVia, l.view()[0].seenAt], ["prompt", NOW + 460_000]);
  assert.equal(l.view().length, 1, "nowy przebieg tej sesji zdjął obejrzany pierwszy koniec");
});

test("księga: retencja — nieobejrzany 24 h od końca, obejrzany 12 h od obejrzenia albo do zniknięcia sesji (> 1 min)", () => {
  const now = { t: NOW };
  const { l } = ledger(now);
  for (const n of [1, 2, 3]) l.observe([row(n, "working", [wfRun(`wf_r000000${n}`)])], NOW, MIN);
  const rows = [1, 2, 3].map((n) => row(n, "done", [ended(`wf_r000000${n}`, NOW - 600_000, NOW + 1_000)]));
  l.observe(rows, NOW + 1_000, MIN);
  l.markSeen("wf_r0000002", "ok", NOW + 2_000);
  l.markSeen("wf_r0000003", "ok", NOW + 2_000);
  // Sesja 3 znika z wierszy: po > 1 min jej obejrzany koniec schodzi; nieobejrzany zostaje.
  l.observe(rows.slice(0, 2), NOW + 10_000, MIN);
  l.observe(rows.slice(0, 2), NOW + 71_000, MIN);
  assert.deepEqual(l.view().map((e) => e.id).sort(), ["wf_r0000001", "wf_r0000002"]);
  l.observe(rows.slice(0, 2), NOW + 2_000 + WORKFLOW_END_SEEN_MS + 1, MIN);
  assert.deepEqual(l.view().map((e) => e.id), ["wf_r0000001"], "obejrzany po 12 h schodzi");
  l.observe(rows.slice(0, 1), NOW + 1_000 + WORKFLOW_END_UNSEEN_MS + 1, MIN);
  assert.deepEqual(l.view(), [], "nieobejrzany po 24 h schodzi");
});

test("księga: trwałość (0600 w katalogu 0700) i restart — stare końce spoza księgi od razu jako obejrzane (seenVia null, bez emisji)", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "r3-wfend-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const file = join(dir, "r3", "workflow-ends.json");
  const now = { t: NOW };
  const one = ledger(now, file);
  one.l.observe([row(1, "working", [wfRun("wf_p0000001")])], NOW, MIN);
  one.l.observe([row(1, "done", [ended("wf_p0000001", NOW - 600_000, NOW + 1_000)])], NOW + 1_000, MIN);
  await one.l.flush();
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  assert.equal((await stat(join(dir, "r3"))).mode & 0o777, 0o700);
  assert.equal(JSON.parse(await readFile(file, "utf8")).entries[0].id, "wf_p0000001");
  // Restart: nowa księga (start później), na wierszach koniec sprzed startu, którego w pliku nie ma.
  now.t = NOW + 60_000;
  const two = ledger(now, file);
  await two.l.load();
  two.l.observe([row(1, "done", [ended("wf_p0000001", NOW - 600_000, NOW + 1_000)]),
    row(2, "done", [ended("wf_old00001", NOW - 900_000, NOW + 30_000)])], now.t, MIN);
  const v = Object.fromEntries(two.l.view().map((e) => [e.id, e]));
  assert.deepEqual([v.wf_p0000001.seenAt, v.wf_p0000001.seenVia], [null, null], "nieobejrzany z pliku zostaje nieobejrzany");
  assert.deepEqual([v.wf_old00001.seenAt, v.wf_old00001.seenVia], [NOW + 60_000, null], "stary koniec bez karty");
  assert.equal(two.emitted.length, 0);
  // Observe zapisuje w tle: poczekaj, zanim test celowo uszkodzi ten sam plik.
  await two.l.flush();
  // Zły plik = start od zera.
  const { writeFile } = await import("node:fs/promises");
  await writeFile(file, "{zły json");
  const three = ledger(now, file);
  await three.l.load();
  assert.deepEqual(three.l.view(), []);
  assert.deepEqual(three.logs, ["wfend.load-failed"]);
});

// ── DockCore: drogi „obejrzane” ─────────────────────────────────────────────────────────────────

async function rigWithEnd(t: { after(fn: () => void): void }, extra: Parameters<typeof r3Rig>[2] = {}) {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }], extra);
  const emitted: R3WorkflowEnd[] = [];
  r.core.r3.onWorkflowEnd((e) => emitted.push(e));
  r.runs(1, [wfRun("wf_dc000001", { startedAt: NOW - 1_200_000 })]);
  r.runs(2, [wfRun("wf_dc000002", { startedAt: NOW - 1_200_000 })]);
  r.rows();
  const end = (n: number, at: number) => r.runs(n, [ended(`wf_dc00000${n}`, NOW - 1_200_000, at)]);
  return { r, emitted, end };
}

test("DockCore: koniec workflowu → workflowEnds + emisja R3Bridge raz; fokus terminala wiersza = obejrzane (focus), alarm OK = (ack)", async (t) => {
  const { r, emitted, end } = await rigWithEnd(t);
  end(1, NOW + 1_000);
  end(2, NOW + 1_000);
  r.setNow(NOW + 2_000);
  r.rows();
  r.rows();
  assert.deepEqual(r.core.workflowEnds().map((e) => [e.id, e.rowId, e.tabId, e.seenAt]).sort(), [
    ["wf_dc000001", rowId(1), TAB_A.id, null], ["wf_dc000002", rowId(2), TAB_A.id, null]]);
  assert.equal(emitted.length, 2, "raz na wpis");
  assert.equal(await r.core.focusAgent(rowId(1), { open: false }), "focused");
  r.core.ackAlarm(rowId(2));
  const v = Object.fromEntries(r.core.workflowEnds().map((e) => [e.id, e]));
  assert.deepEqual([v.wf_dc000001.seenVia, v.wf_dc000001.seenAt], ["focus", NOW + 2_000]);
  assert.equal(v.wf_dc000002.seenVia, "ack");
  assert.deepEqual(r.core.markWorkflowSeen("wf_dc000001", "ok"), { id: "wf_dc000001", seenAt: NOW + 2_000 }, "idempotentne");
});

test("DockCore: panel pluginu — karta TO REVIEW zdjęta albo terminal sesji aktywny po końcu = obejrzane (panel)", async (t) => {
  const { r, end } = await rigWithEnd(t);
  const s1 = r.host.views[0].sessions[0], s2 = r.host.views[0].sessions[1];
  s1.tracker = { status: "to-review", reason: "claude-done", lastActivityAt: NOW, stateChangedAt: NOW };
  end(1, NOW + 1_000);
  end(2, NOW + 1_000);
  r.setNow(NOW + 2_000);
  r.rows();
  s1.tracker = { status: "dismissed", reason: "claude-done", lastActivityAt: NOW, stateChangedAt: NOW + 3_000 };
  r.setNow(NOW + 3_000);
  r.rows();
  r.host.views[0].active = s2.id;
  r.setNow(NOW + 4_000);
  r.rows();
  const v = Object.fromEntries(r.core.workflowEnds().map((e) => [e.id, e]));
  assert.deepEqual([v.wf_dc000001.seenVia, v.wf_dc000001.seenAt], ["panel", NOW + 3_000]);
  assert.deepEqual([v.wf_dc000002.seenVia, v.wf_dc000002.seenAt], ["panel", NOW + 4_000]);
});

test("DockCore: prompt właściciela ≥ 60 s po końcu = obejrzane (prompt); 10 s po końcu i z automatycznej wysyłki — nie", async (t) => {
  const { r, end } = await rigWithEnd(t);
  end(1, NOW + 1_000);
  end(2, NOW + 1_000);
  r.setNow(NOW + 2_000);
  r.rows();
  const store = r.core.sessions!;
  r.setNow(NOW + 11_000);
  store.dispatch({ kind: "prompt", sid: SID(1), agent: "claude", at: NOW + 11_000 });
  assert.equal(r.core.workflowEnds().find((e) => e.id === "wf_dc000001")!.seenAt, null, "prompt 10 s po końcu");
  // Automatyczna wysyłka (nudge/Glauka/superagent) do sesji 2: hook UserPromptSubmit przychodzi, zanim wysyłka się
  // rozstrzygnie — i to wywołanie InputService.send z pominięciem DockCore.send (tak woła C2, caller ≠ api).
  r.setNow(NOW + 71_000);
  const pending = r.core.input.send({ target: `c:${SID(2)}`, text: "Continue", mode: "line", caller: "commander" });
  store.dispatch({ kind: "prompt", sid: SID(2), agent: "claude", at: NOW + 71_000 });
  const res = await pending;
  assert.equal(r.core.workflowEnds().find((e) => e.id === "wf_dc000002")!.seenAt, null, "prompt z automatu w trakcie wysyłki");
  // Odmowa bez `uncertain` zamyka okno: następny prompt (właściciela) już się liczy.
  assert.equal(res.outcome, "refused");
  // Wysyłka właściciela (caller api, POST /api/terminal/send) nie otwiera okna.
  r.setNow(NOW + 72_000);
  await r.core.input.send({ target: `c:${SID(2)}`, text: "Look", mode: "line", caller: "api" });
  store.dispatch({ kind: "prompt", sid: SID(2), agent: "claude", at: NOW + 72_000 });
  assert.equal(r.core.workflowEnds().find((e) => e.id === "wf_dc000002")!.seenVia, "prompt", "prompt właściciela po odmowie automatu");
  store.dispatch({ kind: "prompt", sid: SID(1), agent: "claude", at: NOW + 71_000 });
  const e1 = r.core.workflowEnds().find((e) => e.id === "wf_dc000001")!;
  assert.deepEqual([e1.seenVia, e1.seenAt], ["prompt", NOW + 72_000]);
});

test("DockCore: księga w <r3StateDir>/workflow-ends.json — po restarcie bez starych kart; brak r3StateDir = tylko pamięć", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "r3-core-"));
  // Sprzątanie z ponowieniem: zapis księgi drugiego demona może jeszcze trwać (ENOTEMPTY przy rmdir, wyścig w test:dock).
  t.after(() => rm(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 20 }));
  const { r, end } = await rigWithEnd(t, { r3StateDir: join(dir, "r3") });
  end(1, NOW + 1_000);
  r.setNow(NOW + 2_000);
  r.rows();
  await r.core.shutdown();
  const saved = JSON.parse(await readFile(join(dir, "r3", "workflow-ends.json"), "utf8"));
  assert.deepEqual(saved.entries.map((e: { id: string }) => e.id), ["wf_dc000001"]);
  // Restart: sesja 2 skończyła w czasie, gdy demon nie działał → zapis jako obejrzany, bez emisji.
  const again = await r3Rig(t, [{ n: 1, tab: TAB_A }, { n: 2, tab: TAB_A }], { r3StateDir: join(dir, "r3") });
  const emitted: R3WorkflowEnd[] = [];
  again.core.r3.onWorkflowEnd((e) => emitted.push(e));
  again.runs(1, [ended("wf_dc000001", NOW - 1_200_000, NOW + 1_000)]);
  again.runs(2, [ended("wf_dc000002", NOW - 1_200_000, NOW - 5_000)]);
  again.rows();
  const v = Object.fromEntries(again.core.workflowEnds().map((e) => [e.id, e]));
  assert.equal(v.wf_dc000001.seenAt, null, "nieobejrzany przed restartem — nadal do obejrzenia");
  assert.deepEqual([typeof v.wf_dc000002.seenAt, v.wf_dc000002.seenVia], ["number", null]);
  assert.equal(emitted.length, 0);
  await again.core.shutdown();
});

test("DockCore: fokus z wynikiem „elsewhere” (sesja w tle, widget bez otwierania) NIE oznacza końca jako obejrzanego", async (t) => {
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }]);
  const BG = "bbbbbbbb-1111-4222-8333-000000000009";
  r.f.claude = [...r.f.claude, { shortId: "bg9", name: "", kind: "background", state: "done", status: "idle", waitingFor: null,
    cwd: r.f.claude[0].cwd, pid: null, startedAt: NOW - 3_600_000, sessionId: BG }];
  r.f.transcripts[BG] = r.f.transcripts[SID(1)];
  r.f.runs[BG] = [wfRun("wf_bg000001", { startedAt: NOW - 1_200_000 })];
  r.rows();
  r.f.runs[BG] = [ended("wf_bg000001", NOW - 1_200_000, NOW + 1_000)];
  r.setNow(NOW + 2_000);
  r.rows();
  const e = r.core.workflowEnds().find((x) => x.id === "wf_bg000001");
  if (!e) { t.skip("wiersz w tle poza mine — księga go nie prowadzi"); return; }
  assert.equal(await r.core.focusAgent(`c:${BG}`, { open: false }), "elsewhere");
  assert.equal(r.core.workflowEnds().find((x) => x.id === "wf_bg000001")!.seenAt, null);
});

test("księga: plik nieczytelny (brak uprawnień) → log i bez nadpisania; nieudany zapis ponawiany", async () => {
  const { chmod, mkdir, writeFile } = await import("node:fs/promises");
  const d = await mkdtemp(join(tmpdir(), "mo-wfend-unread-"));
  const file = join(d, "workflow-ends.json");
  const body = JSON.stringify({ version: 1, entries: [] }) + " ";
  await writeFile(file, body);
  await chmod(file, 0o000);
  const now = { t: NOW };
  const { l, logs } = ledger(now, file);
  try {
    await l.load();
    l.observe([row(1, "working", [wfRun("wf_long0001", { startedAt: NOW - 1_200_000 })])], now.t, MIN);
    l.observe([row(1, "done", [ended("wf_long0001", NOW - 1_200_000, NOW + 4_000)])], now.t + 5_000, MIN);
    await l.flush();
    assert.equal(l.view().length, 1);
    assert.equal(l.saveStatus().unreadable, "EACCES");
  } finally {
    await chmod(file, 0o600);
  }
  assert.equal(await readFile(file, "utf8"), body);
  assert.ok(logs.includes("wfend.read-error"));

  const sub = join(d, "state"), file2 = join(sub, "workflow-ends.json");
  const b = ledger(now, file2);
  await b.l.load();
  await writeFile(sub, "x");
  b.l.observe([row(2, "working", [wfRun("wf_long0002", { startedAt: NOW - 1_200_000 })])], now.t, MIN);
  b.l.observe([row(2, "done", [ended("wf_long0002", NOW - 1_200_000, NOW + 4_000)])], now.t + 5_000, MIN);
  await b.l.flush();
  assert.equal(b.l.saveStatus().pending, true);
  await rm(sub); await mkdir(sub, { mode: 0o700 });
  await b.l.flush();
  assert.equal(b.l.saveStatus().pending, false);
  assert.equal(JSON.parse(await readFile(file2, "utf8")).entries.length, 1);
  b.l.close();
});

test("księga: obejrzany koniec A nie wraca po starcie B w tej samej sesji, choć czytnik nadal zwraca A", () => {
  const now = { t: NOW };
  const { l, emitted } = ledger(now);
  const A0 = NOW - 600_000;
  l.observe([row(1, "working", [wfRun("wf_a0000001", { startedAt: A0 })])], NOW, MIN);
  const aEnd = ended("wf_a0000001", A0, NOW + 1_000);
  l.observe([row(1, "done", [aEnd])], NOW + 1_000, MIN);
  assert.equal(emitted.length, 1);
  l.markSeen("wf_a0000001", "ok", NOW + 2_000);
  const B0 = NOW + 300_000;
  l.observe([row(1, "working", [wfRun("wf_b0000001", { startedAt: B0 }), aEnd])], B0, MIN);
  l.observe([row(1, "working", [wfRun("wf_b0000001", { startedAt: B0 }), aEnd])], B0 + 2_000, MIN);
  assert.equal(emitted.filter((e) => e.id === "wf_a0000001").length, 1, "A bez drugiej emisji");
  assert.ok(l.view().every((e) => e.id !== "wf_a0000001" || e.seenAt !== null), "A nie wraca jako nieobejrzany");
});

test("księga: koniec wywnioskowany z ciszy jest tymczasowy — późniejsza jawna porażka zastępuje completed (czas, emisja), sukces bez zmian", () => {
  const now = { t: NOW };
  const { l, emitted } = ledger(now);
  const A0 = NOW - 600_000;
  const quiet = (id: string, at: number): WorkflowRun => {
    const r = wfRun(id, { state: "done", startedAt: A0, updatedAt: at, running: [] });
    delete (r as Partial<WorkflowRun>).outcome; delete (r as Partial<WorkflowRun>).endedAt;
    return r;
  };
  for (const id of ["wf_c0000001", "wf_c0000002"]) l.observe([row(1, "working", [wfRun(id, { startedAt: A0 })])], NOW, MIN);
  l.observe([row(1, "done", [quiet("wf_c0000001", NOW + 200_000), quiet("wf_c0000002", NOW + 200_000)])], NOW + 200_000, MIN);
  assert.deepEqual(l.view().map((e) => e.outcome), ["completed", "completed"]);
  assert.equal(emitted.length, 2);
  l.markSeen("wf_c0000001", "open", NOW + 210_000);
  // Rekordy końcowe: pierwszy failed, drugi completed.
  l.observe([row(1, "needs", [ended("wf_c0000001", A0, NOW + 400_000, { state: "stopped", outcome: "failed" }), ended("wf_c0000002", A0, NOW + 400_000)])], NOW + 400_000, MIN);
  const v = Object.fromEntries(l.view().map((e) => [e.id, e]));
  assert.deepEqual([v.wf_c0000001!.outcome, v.wf_c0000001!.endedAt, v.wf_c0000001!.seenAt], ["failed", NOW + 400_000, null], "porażka zastępuje sukces i wraca jako nieobejrzana");
  assert.deepEqual([v.wf_c0000002!.outcome, v.wf_c0000002!.endedAt], ["completed", NOW + 400_000]);
  assert.deepEqual(emitted.map((e) => [e.id, e.outcome]), [["wf_c0000001", "completed"], ["wf_c0000002", "completed"], ["wf_c0000001", "failed"]]);
  assert.ok(!("inferred" in v.wf_c0000001!), "pole wewnętrzne nie wychodzi do klientów");
});

test("DockCore: „Clear finished” po końcu wywnioskowanym z ciszy, potem jawna porażka — porażka widoczna w workflowEnds i po restarcie księgi", async (t) => {
  const dir = await mkdtemp(join(tmpdir(), "mo-wfend-inferred-"));
  t.after(() => rm(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 20 }));
  const r = await r3Rig(t, [{ n: 1, tab: TAB_A }], { r3StateDir: dir });
  const emitted: R3WorkflowEnd[] = [];
  r.core.r3.onWorkflowEnd((e) => emitted.push(e));
  const A0 = NOW - 1_200_000;
  r.runs(1, [wfRun("wf_q0000001", { startedAt: A0 })]);
  r.rows();
  const quiet = wfRun("wf_q0000001", { state: "done", startedAt: A0, updatedAt: NOW + 1_000, running: [] });
  r.runs(1, [quiet]);
  r.setNow(NOW + 2_000);
  r.rows();
  assert.deepEqual(r.core.workflowEnds().map((e) => e.outcome), ["completed"]);
  const tidy = await r.core.tidyAgents("finished");
  assert.equal(tidy.workflows, 1);
  assert.deepEqual(r.core.workflowEnds(), [], "sukces sprzątnięty");
  assert.deepEqual(emitted.map((e) => e.outcome), ["completed"]);
  // Restart usługi przed rekordem końcowym: wynik wywnioskowany zostaje tymczasowy także po odczycie księgi z dysku.
  await r.core.shutdown();
  const again = await r3Rig(t, [{ n: 1, tab: TAB_A }], { r3StateDir: dir });
  const after: R3WorkflowEnd[] = [];
  again.core.r3.onWorkflowEnd((e) => after.push(e));
  again.runs(1, [ended("wf_q0000001", A0, NOW + 3_000, { state: "stopped", outcome: "failed" })]);
  again.setNow(NOW + 4_000);
  again.rows();
  const v = again.core.workflowEnds();
  assert.deepEqual(v.map((e) => [e.id, e.outcome, e.endedAt, e.seenAt]), [["wf_q0000001", "failed", NOW + 3_000, null]]);
  assert.deepEqual(after.map((e) => e.outcome), ["failed"]);
  // Kolejne „Clear finished” nie chowa porażki.
  await again.core.tidyAgents("finished");
  assert.equal(again.core.workflowEnds().length, 1);
  await again.core.shutdown();
});
