/** Runda 2 widgetu: czyste funkcje `mine.ts` i reguła przerywania D6 (`attention.ts`) —
 *  magazyn pinezek i dzwonków po sessionId, zbiór „moich” (D7: visible / others / chowanie po 4 h), porządek
 *  pilności (D4/D5), wybór wiersza taba, karta pytania i zgody (D2, D9), odpowiedzi na pytanie, `mayInterrupt`
 *  oraz FocusController i NoticeController z regułą D6. Bez sieci, bez procesów. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  buildAnswers, computeMine, effectiveBell, isMineRow, MINE_HIDE_AFTER_MS, pickTabRow, PIN_MAX, PinError, PinStore, PINS_STORE_MAX,
  PERMISSION_COMMAND_MAX, rowPermission, rowQuestion, sanitizeHideAfterMs, sanitizePins, urgencyCompare,
} from "./mine";
import { ATTENTION_MIN_TURN_MS, mayInterrupt, WORKFLOW_FOLLOWUP_MS, WORKFLOW_INTERRUPT_WINDOW_MS, workflowTurnMs } from "./attention";
import { FocusController, type FocusDeps } from "./focus";
import type { DockRequest } from "./control-bridge";
import type { DockAgent, DockGroup } from "./dock-server";
import type { WorkflowRun } from "./workflows";
import { NoticeController, type DockNotice } from "../notify";
import { SessionStore } from "../session-store";

const NOW = 1_800_000_000_000;
const SID = (n: number) => `aaaaaaaa-1111-4222-8333-${String(n).padStart(12, "0")}`;
const H = 3_600_000;

function row(id: string, group: DockGroup, over: Partial<DockAgent> = {}): DockAgent {
  return { id, sessionId: id.startsWith("c:") ? id.slice(2) : null, name: id, glyphSvg: "", group,
    kind: id.startsWith("p:") ? "interactive" : "background", detail: { kind: "doing", text: "" }, meta: "", certainty: null,
    ageMs: 1_000, elapsedMs: null, inPlugin: id.startsWith("p:"), active: false, workflows: [], where: "", verdict: null,
    judging: false, empty: false, nudge: null, lastNudge: null, lastActive: NOW - 1_000, ...over } as DockAgent;
}
const p = (n: number, group: DockGroup, over: Partial<DockAgent> = {}) => row(`p:0:${n}`, group, { sessionId: SID(n), ...over });
const c = (n: number, group: DockGroup, over: Partial<DockAgent> = {}) => row(`c:${SID(n)}`, group, over);
const noFlags = () => ({ pinned: false, bell: false });

// ── PinStore ─────────────────────────────────────────────────────────────────────────────────────

test("PinStore: pinezka i dzwonek osobno po sessionId; szósty przypięty → 409 limit; zapis i odczyt (dockPins)", () => {
  const s = new PinStore();
  assert.deepEqual(s.set(SID(1), { bell: true }, 10), { pinned: false, bell: true, at: 10 });
  assert.deepEqual(s.set(SID(1), { pinned: true }, 11), { pinned: true, bell: true, at: 11 }, "drugi przełącznik nie zeruje pierwszego");
  for (let n = 2; n <= PIN_MAX; n++) s.set(SID(n), { pinned: true }, 10 + n);
  assert.equal(s.pinnedCount(), PIN_MAX);
  assert.throws(() => s.set(SID(9), { pinned: true }, 99), (e: unknown) => e instanceof PinError && e.status === 409 && e.code === "limit");
  assert.equal(s.get(SID(9)), null, "odmowa niczego nie zapisuje");
  // Ponowne przypięcie przypiętego nie liczy się do limitu; dzwonek na szóstym działa bez pinezki.
  s.set(SID(1), { pinned: true }, 100);
  s.set(SID(9), { bell: true }, 101);
  assert.throws(() => s.set("zły", { bell: true }, 1), (e: unknown) => e instanceof PinError && e.status === 400);
  assert.throws(() => s.set(SID(1), {}, 1), (e: unknown) => e instanceof PinError && e.status === 400);
  const back = new PinStore();
  back.load(JSON.parse(JSON.stringify(s.toData())));
  assert.deepEqual(back.toData(), s.toData());
  assert.equal(back.anyBell(), true);
});

test("PinStore: limit 5 liczy tylko ŻYWE sesje — pinezki zamkniętych to pamięć, nie blokują szóstej i dają się zdjąć", () => {
  const s = new PinStore();
  const closed = new Set<string>();
  for (let n = 1; n <= PIN_MAX; n++) { s.set(SID(n), { pinned: true }, n); closed.add(SID(n)); }
  // Wszystkie pięć przypiętych sesji się zamknęło: szósta (żywa) przypina się mimo pięciu wpisów w magazynie.
  const live = (sid: string) => !closed.has(sid);
  assert.deepEqual(s.set(SID(10), { pinned: true }, 10, live), { pinned: true, bell: false, at: 10 });
  for (let n = 11; n < 10 + PIN_MAX; n++) s.set(SID(n), { pinned: true }, n, live);
  assert.equal(s.pinnedCount(live), PIN_MAX);
  assert.equal(s.pinnedCount(), 2 * PIN_MAX, "pamięć zamkniętych zostaje (wznowiona sesja wraca przypięta)");
  assert.throws(() => s.set(SID(20), { pinned: true }, 20, live), (e: unknown) => e instanceof PinError && e.code === "limit");
  // Zdjęcie pinezki działa zawsze, także dla zamkniętej sesji z pamięci i przy pełnym limicie.
  assert.equal(s.set(SID(1), { pinned: false }, 21, live).pinned, false);
  // Przełączenie dzwonka na przypiętym nie zmienia chwili przypięcia (kolejność ponad limitem).
  assert.equal(s.set(SID(10), { bell: true }, 30, live).at, 10);
  // Przepełnienie magazynu: wypadają najpierw wpisy martwe, żywe przypięte zostają.
  const big = new PinStore();
  const alive = new Set([SID(500), SID(501)]);
  big.set(SID(500), { pinned: true }, 0); big.set(SID(501), { pinned: true }, 1);
  for (let n = 0; n < PINS_STORE_MAX + 5; n++) big.set(SID(1000 + n), { pinned: true }, 10 + n, (sid) => alive.has(sid));
  assert.ok(big.get(SID(500))?.pinned && big.get(SID(501))?.pinned, "żywe przypięte nie wypadają");
  assert.equal(Object.keys(big.toData()).length, PINS_STORE_MAX);
});

test("sanitizePins: ręcznie zepsuty plik — złe sid i wartości pomijane; liczby przypiętych nie przycina (limit = żywe)", () => {
  const raw: Record<string, unknown> = { "zły sid": { pinned: true }, [SID(1)]: { pinned: "tak", bell: 1, at: "x" }, [SID(2)]: null };
  for (let n = 3; n <= 9; n++) raw[SID(n)] = { pinned: true, bell: false, at: n };
  const m = sanitizePins(raw);
  assert.equal(m.has("zły sid"), false);
  assert.deepEqual(m.get(SID(1)), { pinned: false, bell: false, at: 0 });
  assert.equal(m.has(SID(2)), false);
  assert.deepEqual([...m.values()].filter((e) => e.pinned).map((e) => e.at), [3, 4, 5, 6, 7, 8, 9]);
  assert.equal(sanitizePins([1, 2]).size, 0);
  assert.equal(sanitizePins(null).size, 0);
});

test("effectiveBell: jawny wpis wygrywa; bez wpisu obserwowany dzwoni jak przed rundą 2", () => {
  assert.equal(effectiveBell(null, false), false);
  assert.equal(effectiveBell(null, true), true);
  assert.equal(effectiveBell({ pinned: false, bell: false, at: 1 }, true), false, "jawne bell:false wycisza obserwowanego");
  assert.equal(effectiveBell({ pinned: true, bell: true, at: 1 }, false), true);
});

test("sanitizeHideAfterMs: domyślnie 4 h, 0 = nigdy, poza zakresem → domyślnie", () => {
  assert.equal(MINE_HIDE_AFTER_MS, 4 * H);
  assert.equal(sanitizeHideAfterMs(undefined), 4 * H);
  assert.equal(sanitizeHideAfterMs(0), 0);
  assert.equal(sanitizeHideAfterMs(H), H);
  assert.equal(sanitizeHideAfterMs(-1), 4 * H);
  assert.equal(sanitizeHideAfterMs(8 * 24 * H), 4 * H);
  assert.equal(sanitizeHideAfterMs(1.5), 4 * H);
});

// ── Zbiór „moich” (D7) ───────────────────────────────────────────────────────────────────────────

test("computeMine: ponad 5 żywych przypiętych (wznowione z pamięci) — przypięci zostają ci przypięci najdawniej", () => {
  const rows = [1, 2, 3, 4, 5, 6, 7].map((n) => p(n, "idle"));
  const at: Record<string, number> = { "p:0:1": 70, "p:0:2": 10, "p:0:3": 20, "p:0:4": 30, "p:0:5": 40, "p:0:6": 50, "p:0:7": 60 };
  const m = computeMine(rows, { now: NOW, hideAfterMs: MINE_HIDE_AFTER_MS, flags: (a) => ({ pinned: true, bell: false, pinnedAt: at[a.id] }) });
  assert.equal(m.pinned.length, PIN_MAX);
  assert.deepEqual([...m.pinned].sort(), ["p:0:2", "p:0:3", "p:0:4", "p:0:5", "p:0:6"]);
  assert.deepEqual(m.pins["p:0:1"], undefined, "nadmiarowy bez dzwonka nie ma wpisu");
  assert.equal(m.visible.length, 7, "nadmiarowi zostają widoczni (żywi w pluginie)");
});

test("computeMine: visible = przypięci + żywi w pluginie; others = Terminal.app, tło i schowani po 4 h; zamknięte, puste i powłoki nigdzie", () => {
  const rows = [
    p(1, "working"),
    p(2, "idle", { lastActive: NOW - 5 * H }),                     // bez ruchu 5 h → Others
    p(3, "needs", { lastActive: NOW - 5 * H, ageMs: 5 * H }),      // czeka — nigdy się nie chowa
    p(4, "terminal", { kind: "terminal" }),                        // zwykła powłoka
    p(5, "idle", { empty: true }),                                 // pusty
    c(6, "done", { where: "Terminal · ttys004" }),                 // Terminal.app
    c(7, "working", { kind: "background" }),                       // w tle
    c(8, "idle", { closed: true }),                                // zamknięty
    c(9, "idle", { lastActive: NOW - 9 * H }),                     // przypięty poza pluginem → visible
    p(10, "done", { lastActive: NOW - 5 * H }),                    // przypięty w pluginie mimo ciszy → visible
  ];
  const pins: Record<string, { pinned: boolean; bell: boolean }> = { [`c:${SID(9)}`]: { pinned: true, bell: false }, "p:0:10": { pinned: true, bell: true }, [`c:${SID(7)}`]: { pinned: false, bell: true } };
  const m = computeMine(rows, { now: NOW, hideAfterMs: 4 * H, flags: (a) => pins[a.id] ?? noFlags() });
  assert.deepEqual(m.visible, ["p:0:3", "p:0:10", "p:0:1", `c:${SID(9)}`]);
  assert.deepEqual(m.others, [`c:${SID(6)}`, `c:${SID(7)}`, "p:0:2"]);
  assert.deepEqual(m.pinned, ["p:0:10", `c:${SID(9)}`]);
  assert.deepEqual(m.pins, { "p:0:10": { pinned: true, bell: true }, [`c:${SID(9)}`]: { pinned: true, bell: false }, [`c:${SID(7)}`]: { pinned: false, bell: true } });
  assert.equal(m.hideAfterMs, 4 * H);
  // Każdy żywy agent dokładnie raz.
  const all = [...m.visible, ...m.others];
  assert.equal(new Set(all).size, all.length);
  assert.deepEqual(all.sort(), rows.filter(isMineRow).map((a) => a.id).sort());
  // 0 = nigdy nie chowaj; wraca sam, gdy pracuje.
  assert.ok(computeMine(rows, { now: NOW, hideAfterMs: 0, flags: noFlags }).visible.includes("p:0:2"));
  const back = computeMine([p(2, "working", { lastActive: NOW - 5 * H })], { now: NOW, hideAfterMs: 4 * H, flags: noFlags });
  assert.deepEqual(back.visible, ["p:0:2"], "pracujący wraca z „Others” bez dotyku");
});

test("urgencyCompare (D4, D5): czeka > skończył > pracuje > bezczynny; najdłużej czekający pierwszy; reszta najświeższa; remis → przypięty", () => {
  const rows = [
    p(1, "working", { lastActive: NOW - 10 }), p(2, "idle"), p(3, "done", { lastActive: NOW - 50 }), p(4, "done", { lastActive: NOW - 5 }),
    p(5, "needs", { ageMs: 60_000 }), p(6, "needs", { ageMs: 12 * 60_000 }), p(7, "working", { lastActive: NOW - 10 }),
  ];
  const sorted = [...rows].sort(urgencyCompare(NOW, (a) => a.id === "p:0:7"));
  assert.deepEqual(sorted.map((a) => a.id), ["p:0:6", "p:0:5", "p:0:4", "p:0:3", "p:0:7", "p:0:1", "p:0:2"]);
});

test("pickTabRow (D4): najpilniejszy agent taba; bez agentów — aktywny terminal, potem pierwszy", () => {
  assert.equal(pickTabRow([p(1, "working"), p(2, "done"), p(3, "needs")], NOW)!.id, "p:0:3");
  assert.equal(pickTabRow([p(1, "working"), p(2, "done")], NOW)!.id, "p:0:2");
  const shells = [p(1, "terminal", { kind: "terminal" }), p(2, "terminal", { kind: "terminal", active: true })];
  assert.equal(pickTabRow(shells, NOW)!.id, "p:0:2");
  assert.equal(pickTabRow([p(1, "terminal", { kind: "terminal" })], NOW)!.id, "p:0:1");
  assert.equal(pickTabRow([], NOW), null);
});

// ── Karta: pytanie i zgoda (D2, D9) ──────────────────────────────────────────────────────────────

const question = (qs: { question: string; multiSelect?: boolean; header?: string; options: { label: string; description?: string }[] }[]): DockRequest =>
  ({ id: "11111111-2222-4333-8444-555555555555", type: "question", via: "hook", tool: "AskUserQuestion", summary: "", questions: qs });

test("rowQuestion: pierwsze pytanie z opcjami pod sobą, multi, liczba kroków; plan i zgoda → null", () => {
  const r = question([{ question: "Which variant?", header: "Variant", options: [{ label: "A (Recommended)", description: "Fast" }, { label: "B" }] },
    { question: "Ship now?", options: [{ label: "Yes" }, { label: "No" }] }]);
  assert.deepEqual(rowQuestion(r), { requestId: r.id, text: "Which variant?", header: "Variant",
    options: [{ label: "A (Recommended)", description: "Fast" }, { label: "B" }], multi: false, steps: 2 });
  assert.equal(rowQuestion({ ...r, type: "plan", questions: undefined, plan: "x" }), null);
  assert.equal(rowQuestion(null), null);
  assert.equal(rowPermission(r), null);
});

test("rowPermission: narzędzie i PEŁNE polecenie (Bash), wejście innych narzędzi bez prefiksu nazwy, za długie → truncated", () => {
  const base: DockRequest = { id: "22222222-2222-4333-8444-555555555555", type: "permission", via: "hook", tool: "Bash", summary: "rm -rf build && npm run build" };
  assert.deepEqual(rowPermission(base), { requestId: base.id, tool: "Bash", command: "rm -rf build && npm run build" });
  assert.deepEqual(rowPermission({ ...base, tool: "WebFetch", summary: "WebFetch\n{\n  \"url\": \"https://x\"\n}" })!.command, "{\n  \"url\": \"https://x\"\n}");
  // D9: Edit — angielski nagłówek i CAŁY diff (Allow nigdy na zmianę, której nie widać); za długi diff → truncated.
  const edit: DockRequest = { ...base, tool: "Edit", summary: "Edit: /a.ts · jedno wystąpienie",
    diff: { file: "/a.ts", preview: "-const a = 1;\n+const a = 2;\n+const b = 3;", added: 2, removed: 1 } };
  assert.deepEqual(rowPermission(edit), { requestId: base.id, tool: "Edit",
    command: "Edit: /a.ts · one occurrence\n-const a = 1;\n+const a = 2;\n+const b = 3;", diff: { file: "/a.ts", added: 2, removed: 1 } });
  assert.equal(rowPermission({ ...edit, summary: "Edit: /a.ts · wszystkie wystąpienia" })!.command.split("\n")[0], "Edit: /a.ts · all occurrences");
  const bigEdit = rowPermission({ ...edit, diff: { ...edit.diff!, preview: "+x\n".repeat(PERMISSION_COMMAND_MAX) } })!;
  assert.equal(bigEdit.truncated, true);
  assert.equal(bigEdit.command.length, PERMISSION_COMMAND_MAX);
  assert.equal(/[ąęłńóśźżę]|wystąpien/.test(rowPermission(edit)!.command), false, "etykiety po angielsku");
  assert.equal(rowPermission({ ...base, description: "Run the test suite" })!.description, "Run the test suite",
    "opis słowami z tool_input.description idzie do widgetu (WIDGET-R4)");
  assert.equal("description" in rowPermission(base)!, false, "bez opisu brak pola");
  const long = rowPermission({ ...base, summary: "x".repeat(PERMISSION_COMMAND_MAX + 5) })!;
  assert.equal(long.command.length, PERMISSION_COMMAND_MAX);
  assert.equal(long.truncated, true);
  assert.equal(rowPermission({ ...base, type: "plan" }), null);
});

/** buildAnswers daje słownik bez prototypu (pytanie „__proto__” nie psuje obiektu) — do porównań kopia. */
const ba = (r: DockRequest, b: Parameters<typeof buildAnswers>[1]) => { const x = buildAnswers(r, b); return x.ok ? { ok: true, answers: { ...x.answers } } : x; };

test("buildAnswers: indeks opcji → etykieta, wybór wielokrotny złączony „, ”, tekst z dyktowania; błędy bez odpowiedzi", () => {
  const one = question([{ question: "Q", options: [{ label: "A" }, { label: "B" }, { label: "C" }] }]);
  assert.deepEqual(ba(one, { option: 1 }), { ok: true, answers: { Q: "B" } });
  assert.deepEqual(ba(one, { text: "  use the second one  " }), { ok: true, answers: { Q: "use the second one" } });
  assert.deepEqual(ba(one, { option: 3 }), { ok: false, error: "bad-option" });
  assert.deepEqual(ba(one, { option: 1.5 }), { ok: false, error: "bad-option" });
  assert.deepEqual(ba(one, { option: [0, 1] }), { ok: false, error: "not-multi" });
  assert.deepEqual(ba(one, { text: "   " }), { ok: false, error: "bad-answer" });
  const multi = question([{ question: "Pick", multiSelect: true, options: [{ label: "A" }, { label: "B" }, { label: "C" }] }]);
  assert.deepEqual(ba(multi, { option: [2, 0] }), { ok: true, answers: { Pick: "A, C" } });
  assert.deepEqual(ba(multi, { option: [0, 0] }), { ok: false, error: "bad-option" });
  assert.deepEqual(ba(multi, { option: [] }), { ok: false, error: "bad-option" });
  const two = question([{ question: "Q1", options: [{ label: "A" }] }, { question: "Q2", options: [{ label: "X" }, { label: "Y" }] }]);
  assert.deepEqual(ba(two, { option: 0 }), { ok: false, error: "multi-part" });
  assert.deepEqual(ba(two, { answers: [0] }), { ok: false, error: "multi-part" });
  assert.deepEqual(ba(two, { answers: [0, "Y please"] }), { ok: true, answers: { Q1: "A", Q2: "Y please" } });
});

// ── Reguła przerywania D6 ─────────────────────────────────────────────────────────────────────────

const run = (state: WorkflowRun["state"], startedAt: number, updatedAt: number): WorkflowRun =>
  ({ id: "wf_1", name: "build", state, startedAt, updatedAt, total: 4, done: 2, phases: [], running: [] });

test("workflowTurnMs: biegnący = od startu do teraz; zakończony ≤ 5 min temu = cały przebieg; starszy i brak → null", () => {
  assert.equal(workflowTurnMs([run("running", NOW - 600_000, NOW - 1_000)], NOW), 600_000);
  assert.equal(workflowTurnMs([run("done", NOW - 900_000, NOW - 60_000)], NOW), 840_000);
  assert.equal(workflowTurnMs([run("done", NOW - 900_000, NOW - WORKFLOW_INTERRUPT_WINDOW_MS - 1)], NOW), null);
  assert.equal(workflowTurnMs([], NOW), null);
  assert.equal(workflowTurnMs(undefined, NOW), null);
});

test("workflowTurnMs: zakończony przebieg liczy się tylko dla tury, która go niosła albo podsumowała (≤ 60 s po końcu)", () => {
  const done = [run("done", NOW - 900_000, NOW - 120_000)];
  assert.equal(workflowTurnMs(done, NOW, NOW - 1_000_000), 780_000, "tura niosła przebieg");
  assert.equal(workflowTurnMs(done, NOW, NOW - 120_000 + WORKFLOW_FOLLOWUP_MS), 780_000, "tura podsumowania");
  assert.equal(workflowTurnMs(done, NOW, NOW - 30_000), null, "krótka, niezwiązana tura 90 s po końcu nie przerywa");
  assert.equal(workflowTurnMs(done, NOW, null), 780_000, "nieznany początek tury = samo okno 5 min");
  assert.equal(workflowTurnMs([run("running", NOW - 600_000, NOW - 1_000)], NOW, NOW - 5_000), 600_000, "biegnący zawsze");
  // `endedAt` z gałęzi FOCUS-WF ma pierwszeństwo przed `updatedAt`.
  assert.equal(workflowTurnMs([{ ...done[0], endedAt: NOW - 200_000 }], NOW, NOW - 100_000), null);
});

test("mayInterrupt (D6 po Follow, §9 P1 → B): tylko śledzony ORAZ tura ≥ 60 s; workflow wydłuża turę śledzonego, sam nie przerywa", () => {
  const m = ATTENTION_MIN_TURN_MS;
  assert.equal(mayInterrupt({ bell: false, workflowMs: null }, 10 * 60_000, m), false, "nieśledzony bez workflowu — nigdy");
  assert.equal(mayInterrupt({ bell: true, workflowMs: null }, 20_000, m), false, "śledzony, tura 20 s — cicho");
  assert.equal(mayInterrupt({ bell: true, workflowMs: null }, 90_000, m), true);
  assert.equal(mayInterrupt({ bell: true, workflowMs: null }, null, m), false, "nieznana tura — cicho");
  assert.equal(mayInterrupt({ bell: false, workflowMs: 15 * 60_000 }, 5_000, m), false, "workflow nieśledzonego tylko zmienia kolor kropki");
  assert.equal(mayInterrupt({ bell: true, workflowMs: 15 * 60_000 }, 5_000, m), true, "krótka tura podsumowania długiego przebiegu śledzonego");
  assert.equal(mayInterrupt({ bell: true, workflowMs: 30_000 }, 20_000, m), false);
  assert.equal(mayInterrupt({ bell: true, workflowMs: null }, 1, 0), true, "próg 0 = każda tura");
});

function focusRig(over: Partial<FocusDeps> & { bells?: Set<string> } = {}) {
  const st = { now: NOW, rows: [] as DockAgent[], sounds: 0, bells: over.bells ?? new Set<string>() };
  const focus = new FocusController({
    now: () => st.now, rows: () => st.rows, confirm: async () => null, recheck: async () => false, kill: () => undefined,
    play: () => { st.sounds++; }, soundOn: () => true, saveWatched: async () => undefined,
    interrupt: { bell: (r) => st.bells.has(r.sessionId ?? ""), any: () => st.bells.size > 0 },
    ...over,
  });
  return { st, focus };
}

test("FocusController D6: dzwonek bez obserwacji — alarm i dźwięk po turze ≥ 60 s, krótka tura bez wpisu; bez dzwonka nic", () => {
  const { st, focus } = focusRig({ bells: new Set([SID(1)]) });
  st.rows = [c(1, "idle"), c(2, "idle")];
  assert.equal(focus.wants(), true, "dzwonek = zegar demona przegląda wiersze");
  focus.observe(st.rows);
  st.rows = [c(1, "working", { elapsedMs: 0 }), c(2, "working", { elapsedMs: 0 })];
  focus.observe(st.rows);
  st.now += 90_000;
  st.rows = [c(1, "done"), c(2, "done")];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms.map((a) => [a.id, a.kind, a.quiet]), [[`c:${SID(1)}`, "done", false]]);
  assert.equal(st.sounds, 1);
  focus.ack(`c:${SID(1)}`);
  // Krótka tura z dzwonkiem: bez wpisu (spoza obserwowanych wpis jest tylko wtedy, gdy przerywa) i bez dźwięku.
  st.rows = [c(1, "working", { elapsedMs: 0 })];
  focus.observe(st.rows);
  st.now += 20_000;
  st.rows = [c(1, "done")];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms, []);
  assert.equal(st.sounds, 1);
});

test("FocusController D6 (§9 P1 → B): obserwowany bez dzwonka ma wpis cichy; workflow bez dzwonka nie przerywa, ze śledzeniem przerywa po długim przebiegu", async () => {
  const { st, focus } = focusRig();
  st.rows = [c(1, "working", { elapsedMs: 0 }), c(2, "working", { elapsedMs: 0, workflows: [run("running", NOW - 600_000, NOW)] }),
    c(3, "working", { elapsedMs: 0, workflows: [run("running", NOW - 600_000, NOW)] })];
  st.bells.add(SID(3));
  await focus.watch(`c:${SID(1)}`, true);
  focus.observe(st.rows);
  st.now += 120_000;
  st.rows = [c(1, "done"), c(2, "done", { workflows: [run("done", NOW - 600_000, st.now - 1_000)] }),
    c(3, "done", { workflows: [run("done", NOW - 600_000, st.now - 1_000)] })];
  focus.observe(st.rows);
  const alarms = focus.state().alarms;
  assert.deepEqual(alarms.map((a) => [a.id, a.quiet]), [[`c:${SID(1)}`, true], [`c:${SID(3)}`, false]]);
  assert.equal(st.sounds, 1);
  // Po oknie 5 min bez alarmu workflow wypada ze śledzenia.
  st.bells.delete(SID(3));
  focus.ack(`c:${SID(3)}`);
  st.now += WORKFLOW_INTERRUPT_WINDOW_MS + 1;
  focus.observe(st.rows);
  assert.equal((focus as unknown as { extraIds: Set<string> }).extraIds.has(`c:${SID(2)}`), false);
});

test("FocusController bez deps.interrupt: reguła sprzed rundy 2 (obserwowany przerywa po turze ≥ próg)", async () => {
  const { st, focus } = focusRig({ interrupt: undefined });
  st.rows = [c(1, "working", { elapsedMs: 0 })];
  await focus.watch(`c:${SID(1)}`, true);
  st.now += 90_000;
  st.rows = [c(1, "done")];
  focus.observe(st.rows);
  assert.deepEqual(focus.state().alarms.map((a) => a.quiet), [false]);
  assert.equal(st.sounds, 1);
});

// ── Banery (NoticeController) z regułą D6 ─────────────────────────────────────────────────────────

test("NoticeController D6 (§9 P1 → B): baner „skończył” tylko śledzonego; jego workflow spełnia próg przebiegiem, nieśledzonego nie przerywa", () => {
  const sent: DockNotice[] = [];
  const src: Record<string, { bell: boolean; workflowMs: number | null }> = {
    [SID(1)]: { bell: true, workflowMs: null }, [SID(2)]: { bell: false, workflowMs: null }, [SID(3)]: { bell: true, workflowMs: 20 * 60_000 },
    [SID(4)]: { bell: false, workflowMs: 20 * 60_000 },
  };
  const logs: string[] = [];
  const store = new SessionStore();
  const ctl = new NoticeController({ initial: store.state, notifier: { notify: async (n) => { sent.push(n); } }, now: () => NOW,
    ctx: () => ({ enabled: true, viewerActive: false, ownerIdleMs: null, terminalFocused: false }),
    log: (e, f) => { logs.push(`${e}:${f?.reason ?? ""}`); }, interrupt: (sid) => src[sid] ?? null });
  store.onChange((state, info) => ctl.onChange(state, info.event));
  // 1 i 2: tura 2 min; 3: tura 10 s (podsumowanie po długim przebiegu workflow).
  for (const [n, turn] of [[1, 120_000], [2, 120_000], [3, 10_000], [4, 10_000]] as const) {
    const sid = SID(n);
    store.dispatch({ kind: "session.start", sid, agent: "claude", at: NOW - 200_000, cwd: "/w/repo", source: "startup" });
    store.dispatch({ kind: "prompt", sid, agent: "claude", at: NOW - turn });
    store.dispatch({ kind: "stop", sid, agent: "claude", at: NOW });
  }
  assert.deepEqual(sent.map((n) => [n.sid, n.kind]), [[SID(1), "done"], [SID(3), "done"]]);
  assert.ok(logs.includes("notify.muted:no-bell"), "sesja bez dzwonka i workflowu — wyciszona");
});
