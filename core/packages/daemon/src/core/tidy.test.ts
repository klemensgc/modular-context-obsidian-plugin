/** Model sprzątania listy (`tidy.ts` + `computeMine` z `rules`): reguły 1–9 z fałszywym zegarem
 *  (tuż przed progiem / tuż po), księga schowań (trwałość po restarcie, powrót przy nowej aktywności), „Clear finished”,
 *  progi z ustawień i migawka zatłoczonej listy (same zmyślone wiersze). Bez sieci, bez procesów. */
import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { computeMine, isEmptyTerminal, isMineRow, tidyTargets, type MineView } from "./mine";
import {
  effectiveTidyRules, parseTidyPatch, sanitizeTidyOverrides, TIDY_DEFAULTS, TidyBook, type RowTidy, type TidyRules,
} from "./tidy";
import { WorkflowEndLedger } from "./workflow-ends";
import { dockTabs } from "./dock-tabs";
import type { DockAgent, DockGroup } from "./dock-server";
import type { WorkflowRun } from "./workflows";
import type { HostTerminalFact } from "@mc/shared";

const NOW = 1_800_000_000_000;
const MIN = 60_000;
const H = 60 * MIN;
const R: TidyRules = { ...TIDY_DEFAULTS };
const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;

function row(id: string, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: id.startsWith("c:") ? id.slice(2) : null, name: id, glyphSvg: "", group, kind: "interactive",
    detail: { kind: group === "done" ? "done" : group === "working" ? "doing" : group === "needs" ? "decide" : "done", text: "" },
    meta: "", certainty: null, ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"), active: false, workflows: [], where: "",
    verdict: null, judging: false, empty: false, nudge: null, lastNudge: null, lastActive: NOW - 1_000, ...over } as DockAgent;
}
/** Terminal pluginu z sesją. */
const p = (n: number, group: DockGroup, over: Partial<DockAgent> = {}) => row(`p:0:${n}`, group, { sessionId: SID(n), ...over });
/** Sesja poza pluginem (Terminal.app, tło, zamknięty terminal Obsidiana). */
const c = (n: number, group: DockGroup, over: Partial<DockAgent> = {}) => row(`c:${SID(n)}`, group, over);
/** Pusty terminal: agent bez żadnej tury. */
const empty = (n: number) => p(n, "idle", { detail: { kind: "start", text: "send a prompt to start" }, model: "" });
const ago = (ms: number) => ({ lastActive: NOW - ms, ageMs: ms });
const noFlags = () => ({ pinned: false, bell: false });

function mine(rows: DockAgent[], o: { now?: number; tidy?: Record<string, RowTidy>; pinned?: string[]; rules?: TidyRules } = {}): MineView {
  return computeMine(rows, { now: o.now ?? NOW, rules: o.rules ?? R,
    flags: (a) => ({ pinned: (o.pinned ?? []).includes(a.id), bell: false }), tidy: (a) => o.tidy?.[a.id] ?? {} });
}
const where = (m: MineView, id: string) => m.visible.includes(id) ? "main" : m.others.includes(id) ? "recent" : "none";

// ── Reguła 1: pusty terminal ─────────────────────────────────────────────────────────────────────

test("reguła 1: pusty terminal (start/shell, bez tury) nigdzie w mine; rusza agent → pojawia się; nie zmienia taba", () => {
  assert.equal(isEmptyTerminal(empty(1)), true);
  assert.equal(isEmptyTerminal(p(2, "idle", { detail: { kind: "shell", text: "$" } })), true);
  assert.equal(isEmptyTerminal(c(3, "idle", { detail: { kind: "start", text: "" } })), false, "tylko terminale hosta");
  assert.equal(isEmptyTerminal(p(4, "needs", { detail: { kind: "start", text: "waiting for the first prompt" } })), false, "czeka = agent");
  assert.equal(isMineRow(empty(1)), false);
  const m = mine([empty(1), empty(2), p(3, "working")]);
  assert.deepEqual([m.visible, m.others], [["p:0:3"], []]);
  assert.equal(m.tidyable, 0, "pusty terminal nie jest do sprzątania");
  // Agent ruszył w tym terminalu: wiersz zwykły.
  assert.deepEqual(mine([p(1, "working", { detail: { kind: "doing", text: "Edit" } })]).visible, ["p:0:1"]);
  // Bez reguł (tryb rundy 2) też poza listą.
  assert.deepEqual(computeMine([empty(1)], { now: NOW, hideAfterMs: 0, flags: noFlags }).visible, []);
  // Tab z samymi pustymi terminalami: kropka bezczynna, licznik 0.
  const fact = (termNo: number, tabId: string) => ({ termId: `t${termNo}`, view: { index: 0 }, slot: { termNo }, tabId, tabName: tabId,
    tabOrder: termNo, boundSessionId: SID(termNo), tracker: null } as unknown as HostTerminalFact);
  const tabs = dockTabs([fact(1, "main"), fact(2, "main"), fact(3, "t_aaaaaaa1")], [empty(1), empty(2), p(3, "working")])!.tabs;
  assert.deepEqual(tabs.map((t) => [t.id, t.state, t.open]), [["main", "idle", 0], ["t_aaaaaaa1", "working", 1]]);
});

// ── Reguły 2–4: lista główna ─────────────────────────────────────────────────────────────────────

test("reguła 2: skończył i obejrzany → 5 min po obejrzeniu do Recent (tuż przed: główna, tuż po: Recent)", () => {
  const doneAt = NOW - 20 * MIN, seenAt = NOW - 10 * MIN;
  const a = p(1, "idle", { lastActive: doneAt, ageMs: 20 * MIN });
  const t = { "p:0:1": { doneAt, seenAt } };
  assert.equal(where(mine([a], { tidy: t, now: seenAt + R.seenDoneMs - 1 }), "p:0:1"), "main");
  assert.equal(where(mine([a], { tidy: t, now: seenAt + R.seenDoneMs + 1 }), "p:0:1"), "recent");
  // Obejrzane OK-iem przy grupie `done` działa tak samo; wiersz nie jest już `unseen`.
  const d = p(2, "done", { lastActive: doneAt });
  const m = mine([d], { tidy: { "p:0:2": { doneAt, seenAt } }, now: seenAt + R.seenDoneMs + 1 });
  assert.deepEqual([where(m, "p:0:2"), m.unseen], ["recent", []]);
});

test("reguła 3: skończył, nieobejrzany → najwyżej 2 h na głównej, potem Recent z flagą unseen", () => {
  const doneAt = NOW - 3 * H;
  const a = p(1, "done", { lastActive: doneAt });
  const t = { "p:0:1": { doneAt, seenAt: null } };
  const before = mine([a], { tidy: t, now: doneAt + R.unseenDoneMs - 1 });
  assert.deepEqual([where(before, "p:0:1"), before.unseen], ["main", ["p:0:1"]]);
  const after = mine([a], { tidy: t, now: doneAt + R.unseenDoneMs + 1 });
  assert.deepEqual([where(after, "p:0:1"), after.unseen], ["recent", ["p:0:1"]]);
  // Bez wpisu księgi (restart demona) koniec = ostatni znak życia.
  assert.equal(where(mine([a], { now: doneAt + R.unseenDoneMs + 1 }), "p:0:1"), "recent");
  // Obejrzane PO limicie nie przywraca na główną.
  assert.equal(where(mine([p(1, "idle", { lastActive: doneAt })], { tidy: { "p:0:1": { doneAt, seenAt: doneAt + R.unseenDoneMs + 5 * MIN } },
    now: doneAt + R.unseenDoneMs + 6 * MIN }), "p:0:1"), "recent");
});

test("reguła 4: bezczynny po turze → 30 min bez aktywności do Recent (zamiast 4 h); wraca sam, gdy pracuje albo pyta", () => {
  const a = p(1, "idle", ago(30 * MIN - 1));
  assert.equal(where(mine([a]), "p:0:1"), "main");
  assert.equal(where(mine([p(1, "idle", ago(30 * MIN + 1))]), "p:0:1"), "recent");
  assert.equal(mine([a]).hideAfterMs, 30 * MIN, "hideAfterMs = próg ciszy modelu");
  assert.equal(where(mine([p(1, "working", ago(5 * H))]), "p:0:1"), "main");
  assert.equal(where(mine([p(1, "needs", ago(5 * H))]), "p:0:1"), "main");
  // Natywna sesja Codexa ma te same reguły co terminal pluginu (WP-UX 15.11).
  const codex = c(2, "idle", { ...ago(31 * MIN), provider: "codex" });
  assert.equal(where(mine([codex]), codex.id), "recent");
  assert.equal(where(mine([{ ...codex, ...ago(29 * MIN) }]), codex.id), "main");
});

// ── Reguły 5–6: Recent ───────────────────────────────────────────────────────────────────────────

test("reguła 5: Recent tylko z ostatnich 12 h, najwyżej 8 najświeższych, czekający przed resztą; starsze poza mine", () => {
  assert.equal(where(mine([c(1, "idle", ago(12 * H - 1))]), `c:${SID(1)}`), "recent");
  assert.equal(where(mine([c(1, "idle", ago(12 * H + 1))]), `c:${SID(1)}`), "none");
  assert.equal(where(mine([p(1, "idle", ago(12 * H + 1))]), "p:0:1"), "none", "terminal pluginu też (sesja wznawialna z historii)");
  const rows = Array.from({ length: 12 }, (_, i) => c(10 + i, "idle", ago((i + 1) * MIN)));
  rows.push(c(30, "needs", ago(2 * H)));
  const m = mine(rows);
  assert.equal(m.others.length, 8);
  assert.equal(m.others[0], `c:${SID(30)}`, "czekający pierwszy mimo starszej aktywności");
  assert.deepEqual(m.others.slice(1), rows.slice(0, 7).map((a) => a.id), "reszta: najświeższe");
  assert.deepEqual(m.othersWaiting, [`c:${SID(30)}`]);
  // recentMax z ustawień.
  assert.equal(mine(rows, { rules: { ...R, recentMax: 3 } }).others.length, 3);
});

test("reguła 6: stare pytanie bez żywego terminala → po 12 h stale (bez kropki), po 24 h poza mine; w terminalu pluginu zawsze na głównej", () => {
  const q = (ms: number) => c(1, "needs", { ...ago(ms), where: "Terminal · ttys001" });
  const id = `c:${SID(1)}`;
  const fresh = mine([q(12 * H - 1)]);
  assert.deepEqual([where(fresh, id), fresh.othersWaiting, fresh.stale], ["recent", [id], []]);
  const old = mine([q(12 * H + 1)]);
  assert.deepEqual([where(old, id), old.othersWaiting, old.stale], ["recent", [], [id]]);
  assert.equal(where(mine([q(24 * H - 1)]), id), "recent");
  assert.equal(where(mine([q(24 * H + 1)]), id), "none");
  // Pytanie w żywym terminalu Obsidiana: bez limitu wieku.
  assert.equal(where(mine([p(2, "needs", ago(72 * H))]), "p:0:2"), "main");
  // Stare pytanie nie liczy się do „Clear finished” (czekający zostaje).
  assert.equal(old.tidyable, 0);
});

// ── Reguła 7: koniec workflowu ───────────────────────────────────────────────────────────────────

function run(id: string, outcome: "completed" | "failed", endedAt: number): WorkflowRun {
  return { id, name: "Fala", state: "done", outcome, startedAt: endedAt - 10 * MIN, updatedAt: endedAt, endedAt, total: 2, done: 2,
    phases: [{ title: "A", total: 2, done: 2, running: 0 }], running: [] } as unknown as WorkflowRun;
}

test("reguła 7: obejrzany sukces 10 min w workflowEnds, potem znika; porażka zostaje do OK; Clear finished zamyka sukcesy od razu", async () => {
  let clock = NOW - 60 * MIN;
  const dir = await mkdtemp(join(tmpdir(), "mo-tidy-wf-"));
  const file = join(dir, "r3", "workflow-ends.json");
  const ledger = new WorkflowEndLedger({ file, now: () => clock });
  try {
    const a = p(1, "done", { workflows: [run("wf_ok1", "completed", NOW - 30 * MIN)] });
    const b = p(2, "done", { workflows: [run("wf_bad1", "failed", NOW - 30 * MIN)] });
    clock = NOW - 20 * MIN;
    ledger.observe([a, b], clock, 60_000);
    ledger.markSeenFor("p:0:1", SID(1), "focus", NOW - 15 * MIN);
    ledger.markSeenFor("p:0:2", SID(2), "focus", NOW - 15 * MIN);
    const keep = (now: number) => ledger.view({ now, seenMs: R.workflowSeenKeepMs }).map((e) => e.id).sort();
    assert.deepEqual(keep(NOW - 15 * MIN + R.workflowSeenKeepMs - 1), ["wf_bad1", "wf_ok1"]);
    assert.deepEqual(keep(NOW - 15 * MIN + R.workflowSeenKeepMs + 1), ["wf_bad1"], "sukces znika, porażka (obejrzana bez OK) zostaje");
    assert.deepEqual(ledger.view().map((e) => e.id).sort(), ["wf_bad1", "wf_ok1"], "księga pamięta dłużej");
    ledger.markSeen("wf_bad1", "ok", NOW);
    assert.deepEqual(keep(NOW + R.workflowSeenKeepMs - 1), ["wf_bad1"]);
    assert.deepEqual(keep(NOW + R.workflowSeenKeepMs + 1), [], "porażka po OK schodzi jak sukces");
    // Clear finished: nieobejrzany sukces zamknięty od razu (obejrzany „ok”), porażka zostaje; trwałe po restarcie.
    const c1 = p(3, "done", { workflows: [run("wf_ok2", "completed", NOW - MIN)] });
    const c2 = p(4, "done", { workflows: [run("wf_bad2", "failed", NOW - MIN)] });
    clock = NOW - 5 * MIN;
    ledger.observe([c1, c2], NOW, 60_000);
    assert.equal(ledger.clearSucceeded(NOW), 2, "każdy sukces w księdze (wf_ok1, wf_ok2)");
    assert.deepEqual(ledger.view({ now: NOW, seenMs: R.workflowSeenKeepMs }).map((e) => e.id), ["wf_bad2", "wf_bad1"],
      "porażki zostają (wf_bad1 po OK jeszcze 10 min)");
    assert.equal("clearedAt" in ledger.view()[0], false, "pole wewnętrzne nie wychodzi do klientów");
    await ledger.flush();
    const back = new WorkflowEndLedger({ file, now: () => NOW });
    await back.load();
    assert.deepEqual(back.view({ now: NOW + R.workflowSeenKeepMs + 1, seenMs: R.workflowSeenKeepMs }).map((e) => e.id), ["wf_bad2"],
      "zamknięcie gestem przeżywa restart");
  } finally { await ledger.flush(); await rm(dir, { recursive: true, force: true }); }
});

// ── Reguły 8–9 ───────────────────────────────────────────────────────────────────────────────────

test("reguła 8: przypięty nigdy nie sprzątany (cisza 10 h, koniec sprzed 5 h, schowanie w księdze); nie trafia do Clear finished", () => {
  const rows = [p(1, "idle", ago(10 * H)), p(2, "done", ago(5 * H)), c(3, "idle", ago(30 * H))];
  const pinned = rows.map((a) => a.id);
  const m = mine(rows, { pinned, tidy: { "p:0:1": { dismissed: true } } });
  assert.deepEqual(new Set(m.visible), new Set(pinned));
  assert.deepEqual(m.pinned.length, 3);
  assert.equal(m.tidyable, 0);
  assert.deepEqual(tidyTargets(rows, m), []);
});

test("reguła 9: pracujący i czekający w żywym terminalu zawsze na głównej (bez względu na ciszę i schowanie sprzed pracy)", () => {
  const m = mine([p(1, "working", ago(9 * H)), p(2, "needs", ago(30 * H))]);
  assert.deepEqual(new Set(m.visible), new Set(["p:0:1", "p:0:2"]));
  assert.deepEqual(m.others, []);
});

// ── Gesty i księga ───────────────────────────────────────────────────────────────────────────────

test("TidyBook: koniec tury i obejrzenie (done → idle, OK), praca zeruje; schowany znika z obu list i wraca przy nowej aktywności", () => {
  const book = new TidyBook({ file: null });
  const never = () => false;
  book.observe([p(1, "done", { lastActive: NOW - 3 * MIN })], NOW - 2 * MIN, never);
  assert.deepEqual(book.info(p(1, "done")), { doneAt: NOW - 3 * MIN, seenAt: null });
  book.observe([p(1, "idle")], NOW - MIN, never);
  assert.deepEqual(book.info(p(1, "idle")), { doneAt: NOW - 3 * MIN, seenAt: NOW - MIN }, "done → idle = obejrzane");
  book.observe([p(1, "working")], NOW, never);
  assert.deepEqual(book.info(p(1, "working")), {}, "nowa tura zeruje");
  book.observe([p(2, "done")], NOW, never);
  book.markSeen({ id: "p:0:2", sessionId: SID(2) }, NOW + 1);
  assert.equal(book.info(p(2, "done")).seenAt, NOW + 1, "OK na module");
  // Schowanie: znika z głównej i z Recent; wraca, gdy `fresh` to potwierdzi.
  book.dismiss(SID(3), "done", NOW);
  book.dismiss(SID(4), "idle", NOW);
  const rows = [p(3, "done"), c(4, "idle", ago(H))];
  rows[1].sessionId = SID(4);
  const tidy = (a: DockAgent) => book.info(a);
  const hidden = computeMine(rows, { now: NOW, rules: R, flags: noFlags, tidy });
  assert.deepEqual([hidden.visible, hidden.others], [[], []]);
  book.observe(rows, NOW + 1_000, (a, at, group) => a.id === "p:0:3" && at === NOW && group === "done");
  const back = computeMine(rows, { now: NOW, rules: R, flags: noFlags, tidy });
  assert.deepEqual([back.visible, back.others], [["p:0:3"], []], "wrócił tylko ten z nową aktywnością");
  // Błąd predykatu = schowanie zostaje.
  book.observe(rows, NOW + 2_000, () => { throw new Error("x"); });
  assert.equal(book.isDismissed(SID(4)), true);
});

test("TidyBook: schowania trwałe po restarcie (plik 0600 w katalogu 0700, zły plik = start od zera), tylko poprawne sid", async () => {
  const dir = await mkdtemp(join(tmpdir(), "mo-tidy-"));
  try {
    const file = join(dir, "r3", "tidy.json");
    const book = new TidyBook({ file });
    book.dismiss(SID(1), "done", NOW);
    book.dismiss(SID(2), "idle", NOW + 1);
    assert.throws(() => book.dismiss("zły sid", "idle", NOW));
    await book.flush();
    assert.equal((await stat(file)).mode & 0o777, 0o600);
    assert.equal((await stat(join(dir, "r3"))).mode & 0o777, 0o700);
    const raw = JSON.parse(await readFile(file, "utf8"));
    assert.deepEqual(Object.keys(raw.dismissed).sort(), [SID(1), SID(2)]);
    const again = new TidyBook({ file });
    await again.load();
    assert.equal(again.isDismissed(SID(1)) && again.isDismissed(SID(2)), true, "przeżywa restart demona");
    await writeFile(file, "{zepsuty");
    const broken = new TidyBook({ file, log: () => undefined });
    await broken.load();
    assert.equal(broken.dismissedCount, 0);
  } finally { await rm(dir, { recursive: true, force: true }); }
});

test("Clear finished (tidyTargets): skończeni i bezczynni z głównej i Recent (także nieobejrzane done); nie pracujący, czekający, przypięci", () => {
  const rows = [p(1, "done"), p(2, "idle", ago(10 * MIN)), p(3, "working"), p(4, "needs"), p(5, "done"), c(6, "idle", ago(2 * H)),
    c(7, "needs", ago(H)), empty(8)];
  const m = mine(rows, { pinned: ["p:0:5"] });
  assert.deepEqual(tidyTargets(rows, m).map((a) => a.id).sort(), ["p:0:1", "p:0:2", `c:${SID(6)}`].sort());
  assert.equal(m.tidyable, 3);
});

// ── Progi z ustawień, zgodność wstecz ────────────────────────────────────────────────────────────

test("progi: domyślne, nadpisania z dockTidy (złe pomijane), POST /api/settings {tidy} z walidacją i null = domyślna", () => {
  assert.deepEqual(effectiveTidyRules(), TIDY_DEFAULTS);
  assert.deepEqual(TIDY_DEFAULTS, { seenDoneMs: 300_000, unseenDoneMs: 7_200_000, idleMs: 1_800_000, recentWindowMs: 43_200_000,
    recentMax: 8, staleQuestionMs: 43_200_000, staleQuestionDropMs: 86_400_000, workflowSeenKeepMs: 600_000 });
  assert.deepEqual(sanitizeTidyOverrides({ idleMs: 600_000, recentMax: "8", seenDoneMs: 1, nowy: 5 }), { idleMs: 600_000 });
  assert.equal(effectiveTidyRules({ idleMs: 600_000 }).idleMs, 600_000);
  assert.deepEqual(parseTidyPatch({ idleMs: 600_000 }, { recentMax: 5, idleMs: null }), { ok: true, tidy: { recentMax: 5 } });
  assert.deepEqual(parseTidyPatch({}, { recentMax: 51 }), { ok: false, field: "tidy.recentMax" });
  assert.deepEqual(parseTidyPatch({}, { nieznany: 1 }), { ok: false, field: "tidy.nieznany" });
  assert.deepEqual(parseTidyPatch({}, []), { ok: false, field: "tidy" });
});

test("zgodność wstecz: bez `rules` computeMine nie dodaje pól sprzątania (stary kształt); z `rules` pola obecne", () => {
  const rows = [p(1, "done"), c(2, "needs")];
  const legacy = computeMine(rows, { now: NOW, hideAfterMs: 4 * H, flags: noFlags });
  assert.deepEqual(Object.keys(legacy).sort(), ["autoBell", "hideAfterMs", "others", "othersWaiting", "pinned", "pins", "visible"]);
  const m = mine(rows);
  assert.deepEqual(m.rules, R);
  assert.deepEqual([m.tidyable, m.stale, m.unseen], [1, [], ["p:0:1"]]);
});

// ── Migawka zatłoczonej listy (same zmyślone wiersze) ─────────────────────────────────────

test("migawka zatłoczonej listy: 6 pustych terminali + 1 pracujący + 2 skończone + stare sesje → główna ≤ 4, Recent ≤ 8, pytanie sprzed 38 h nie zapala kropki", () => {
  const rows: DockAgent[] = [];
  for (let n = 10; n < 16; n++) rows.push({ ...empty(n), ...ago(24 * MIN) });                      // 6 × „… · terminal”
  rows.push(p(1, "working", ago(0)));                                                              // pracuje
  rows.push(p(2, "done", ago(24 * MIN)));                                                          // skończył (nieobejrzany)
  rows.push(p(3, "done", ago(3 * H)));                                                             // skończył dawno
  rows.push(p(4, "idle", ago(1 * MIN)));                                                           // bezczynny po skończeniu (obejrzany)
  rows.push(p(5, "idle", ago(10 * H)));                                                            // przypięty bezczynny od 10 h
  rows.push(p(6, "idle", { ...ago(11 * H), detail: { kind: "start", text: "send a prompt to start" } })); // pusty, stary
  rows.push(c(20, "needs", { ...ago(38.6 * H), where: "terminal · ttys001" }));                     // pytanie sprzed 38 h
  rows.push(c(21, "needs", { ...ago(16.3 * H), where: "terminal · ttys002" }));                     // pytanie sprzed 16 h
  rows.push(c(22, "needs", { ...ago(0), where: "Obsidian · closed terminal" }));                    // świeże pytanie poza terminalem
  for (let n = 30; n < 35; n++) rows.push(c(n, "done", { ...ago(0.7 * H), where: "Obsidian · closed terminal" }));
  rows.push(c(40, "idle", { ...ago(9.8 * H), provider: "codex" }), c(41, "idle", { ...ago(10.6 * H), provider: "codex" }));
  for (let n = 50; n < 58; n++) rows.push(c(n, "idle", ago(38.6 * H)));                             // sesje sprzed 38 h
  for (const h of [108, 180, 183, 184, 251]) rows.push(c(60 + h, "idle", { ...ago(h * H), kind: "background" })); // 2, 7, 10 dni
  const before = computeMine(rows, { now: NOW, hideAfterMs: 4 * H, flags: (a) => ({ pinned: a.id === "p:0:5", bell: false }) });
  const after = computeMine(rows, { now: NOW, rules: R, flags: (a) => ({ pinned: a.id === "p:0:5", bell: false }),
    tidy: (a) => a.id === "p:0:4" ? { doneAt: NOW - 3 * MIN, seenAt: NOW - 2 * MIN } : {} });
  assert.ok(before.visible.length >= 5 && before.others.length > 20, `przed: ${before.visible.length}/${before.others.length}`);
  assert.ok(after.visible.length <= 4, `główna ${after.visible.length}`);
  assert.deepEqual(new Set(after.visible), new Set(["p:0:1", "p:0:2", "p:0:4", "p:0:5"]));
  assert.ok(after.others.length <= 8, `Recent ${after.others.length}`);
  assert.equal(after.othersWaiting.includes(`c:${SID(20)}`), false, "pytanie sprzed 38 h nie zapala bursztynowej kropki");
  assert.equal(after.others.includes(`c:${SID(20)}`), false, "…i po 24 h znika z mine");
  assert.deepEqual(after.othersWaiting, [`c:${SID(22)}`], "16 h = stale, świeże czeka");
  assert.deepEqual(after.stale, [`c:${SID(21)}`]);
  for (let n = 10; n < 16; n++) assert.equal(where(after, `p:0:${n}`), "none", "puste terminale poza mine");
  // Liczby przed/po na tej migawce (diagnostyka testu).
  console.log(`migawka: przed visible=${before.visible.length} others=${before.others.length} waiting=${before.othersWaiting.length}`
    + ` · po visible=${after.visible.length} others=${after.others.length} waiting=${after.othersWaiting.length} tidyable=${after.tidyable}`);
});

test("TidyBook.undismiss (telefon, etap I: Undo i Unhide): cofa schowanie, drugi raz false, nieznana sesja false", () => {
  const book = new TidyBook({ file: null });
  const sid = "abcdef12-3456-4890-abcd-ef1234567890";
  book.dismiss(sid, "done", 1000);
  assert.equal(book.isDismissed(sid), true);
  assert.equal(book.undismiss(sid), true);
  assert.equal(book.isDismissed(sid), false);
  assert.equal(book.undismiss(sid), false);
  assert.equal(book.undismiss("nope-session-0000"), false);
});

test("księga schowań: plik nieczytelny (brak uprawnień) → log, zapis zablokowany, wcześniejsze schowania nietknięte", async () => {
  const { chmod } = await import("node:fs/promises");
  const d = await mkdtemp(join(tmpdir(), "mo-tidy-unread-"));
  const file = join(d, "tidy.json");
  const body = JSON.stringify({ version: 1, dismissed: { "sessAAAA1111": { at: Date.now(), group: "idle" } } });
  await writeFile(file, body);
  await chmod(file, 0o000);
  const logs: string[] = [];
  const t = new TidyBook({ file, log: (e) => logs.push(e) });
  try {
    await t.load();
    t.dismiss("sessBBBB2222", "idle", Date.now());
    await t.flush();
    assert.equal(t.isDismissed("sessBBBB2222"), true, "gest działa w tej sesji");
    assert.equal(t.saveStatus().unreadable, "EACCES");
  } finally {
    await chmod(file, 0o600);
  }
  assert.equal(await readFile(file, "utf8"), body, "plik nietknięty");
  assert.ok(logs.includes("tidy.read-error"), JSON.stringify(logs));
});

test("księga schowań: nieudany zapis jest ponawiany i widoczny w stanie zapisu; po ustąpieniu awarii schowanie przetrwa restart", async () => {
  const { mkdir } = await import("node:fs/promises");
  const d = await mkdtemp(join(tmpdir(), "mo-tidy-retry-"));
  const sub = join(d, "state"), file = join(sub, "tidy.json");
  const logs: string[] = [];
  const t = new TidyBook({ file, log: (e) => logs.push(e) });
  await t.load();
  await writeFile(sub, "x"); // przejściowa awaria: w miejscu katalogu stanu leży plik
  t.dismiss("sessCCCC3333", "idle", Date.now());
  await t.flush();
  assert.equal(t.saveStatus().pending, true);
  assert.ok(t.saveStatus().saveErrors >= 1);
  assert.ok(logs.includes("tidy.save-failed"));
  await rm(sub); await mkdir(sub, { mode: 0o700 }); // awaria minęła
  await t.flush();
  assert.equal(t.saveStatus().pending, false);
  const again = new TidyBook({ file });
  await again.load();
  assert.equal(again.isDismissed("sessCCCC3333"), true);
  t.close();
});
