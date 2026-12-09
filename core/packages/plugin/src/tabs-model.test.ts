/** Taby terminali i licznik skilli: czyste funkcje. */
import test from "node:test";
import assert from "node:assert/strict";
import {
  MAIN_TAB_ID, TABS_MAX, TAB_AUTO_NAME_MAX, TAB_NAME_MAX, cleanTabName, createTabFor, currentAfterMove, defaultTabs,
  newTabId, normalizeTabs, pickInTab, reconcileTabs, renameTab, tabHasWaiting, tabNameFromTerminal, tabsRowVisible,
  type TabsState,
} from "./tabs-model";
import { bumpSkillUsage, normalizeSkillUsage, rankSkills, shortSkillLabel, SKILL_USAGE_MAX_KEYS } from "./skills-model";

const T = (id: string, name = id): { id: string; name: string } => ({ id, name });
const A = "t_aaaaaaaa", B = "t_bbbbbbbb", C = "t_cccccccc";

test("taby: stan domyślny = jeden „Main”; rząd nazw ukryty przy jednym tabie, widoczny od 2 i w trakcie przeciągania", () => {
  assert.deepEqual(defaultTabs(), { tabs: [{ id: MAIN_TAB_ID, name: "Main" }], current: MAIN_TAB_ID });
  assert.equal(tabsRowVisible(1, false), false);
  assert.equal(tabsRowVisible(1, true), true);
  assert.equal(tabsRowVisible(2, false), true);
});

test("taby: odczyt z data.json — złe wpisy, duplikaty i nieznany current odrzucone; śmieci → domyślny", () => {
  assert.deepEqual(normalizeTabs(undefined), defaultTabs());
  assert.deepEqual(normalizeTabs({ tabs: "x" }), defaultTabs());
  assert.deepEqual(normalizeTabs({ tabs: [{ id: "../x", name: "a" }, { id: 3 }] }), defaultTabs());
  const s = normalizeTabs({ tabs: [T("main", "Main"), T(A, " Road\nmap "), T(A, "dup"), T("T_BAD", "x")], current: A });
  assert.deepEqual(s, { tabs: [T("main", "Main"), T(A, "Road map")], current: A });
  assert.equal(normalizeTabs({ tabs: [T(A, "x")], current: "nope" }).current, A);
  const many = Array.from({ length: 20 }, (_, i) => T("t_" + String(i).padStart(8, "0"), "n" + i));
  assert.equal(normalizeTabs({ tabs: many }).tabs.length, TABS_MAX);
});

test("taby: nazwa oczyszczona; limit bezpieczeństwa 64 punkty kodowe (nazwy ręczne)", () => {
  assert.equal(cleanTabName("landing copy"), "landing copy");
  assert.equal(cleanTabName("  a\u0007b\tc  "), "a b c");
  assert.equal(cleanTabName(""), "Tab");
  assert.equal(cleanTabName(null), "Tab");
  const long = cleanTabName("🦉".repeat(80));
  assert.equal(Array.from(long).length, TAB_NAME_MAX);
  assert.equal(TAB_NAME_MAX, 64);
  assert.ok(long.endsWith("…"));
});

test("taby: nazwa z terminala ≤ 15 punktów kodowych, „…” wliczony, cięcie na granicy słowa (wynik ≥ 10)", () => {
  const cp = (x: string) => Array.from(x).length;
  // Krótkie bez zmian (15 dokładnie też).
  assert.equal(tabNameFromTerminal("notes"), "notes");
  assert.equal(tabNameFromTerminal("draft review"), "draft review");
  assert.equal(tabNameFromTerminal("abcdefghijklmno"), "abcdefghijklmno");
  // Granica słowa (przykładowe nazwy sesji).
  assert.equal(tabNameFromTerminal("quarterly planning"), "quarterly…");
  assert.equal(tabNameFromTerminal("list- all in one go"), "list- all in…");
  assert.equal(tabNameFromTerminal("deploy-app Praca nad wdrożeniem"), "deploy-app…");
  assert.equal(tabNameFromTerminal("mapa źródłowa notatek"), "mapa źródłowa…");
  // Granica dałaby < 10 znaków („ab…”) albo jej brak → twarde cięcie po 14 + „…”.
  assert.equal(tabNameFromTerminal("ab cdefghijklmnopqrstuvwxyz"), "ab cdefghijklm…");
  assert.equal(tabNameFromTerminal("abcdefghijklmnopqrstuvwxyz"), "abcdefghijklmn…");
  // Separatory kebab/snake/ścieżka; ogon separatorów zdjęty.
  assert.equal(tabNameFromTerminal("example-project-sandbox"), "example-projec…");
  assert.equal(tabNameFromTerminal("panel_widget_tabs_low"), "panel_widget…");
  assert.equal(tabNameFromTerminal("deploy-app -- Praca"), "deploy-app…");
  // Polskie znaki i emoji liczą się jako jeden; emoji nie jest rozcinane.
  const pl = tabNameFromTerminal("żółćżółćżółćżółćżółć");
  assert.equal(cp(pl), TAB_AUTO_NAME_MAX);
  assert.equal(pl, "żółćżółćżółćżó…");
  const emo = tabNameFromTerminal("🦉".repeat(20));
  assert.equal(emo, "🦉".repeat(14) + "…");
  assert.equal(cp(emo), 15);
  assert.equal(tabNameFromTerminal("🦉 sowa 🦉 sowa 🦉 sowa"), "🦉 sowa 🦉 sowa…");
  // Białe znaki i sterujące zwinięte przed liczeniem; puste → „Tab”.
  assert.equal(tabNameFromTerminal("  landing\n\ncopy   "), "landing copy");
  assert.equal(tabNameFromTerminal(""), "Tab");
  // Każdy wynik ≤ 15.
  for (const n of ["x".repeat(100), "a b c d e f g h i j k l m n o p", "Ła-dń/ść:ż;ź,ę.ą|ó·x y z q w e r t"]) {
    assert.ok(cp(tabNameFromTerminal(n)) <= TAB_AUTO_NAME_MAX, n);
  }
});

test("taby: zmiana nazwy — ręczna nazwa bez cięcia do 15, puste/ta sama/nieznany tab = bez zmian", () => {
  const s: TabsState = { tabs: [T("main", "Main"), T(A, "quarterly…")], current: "main" };
  const long = "Quarterly — landing i formularz kontaktowy";
  const r = renameTab(s, A, long)!;
  assert.equal(r.tabs[1].name, long, "ręczna nazwa nie jest przycinana do 15");
  assert.equal(r.current, "main");
  assert.equal(s.tabs[1].name, "quarterly…", "wejście bez zmian");
  assert.equal(renameTab(s, A, "   "), null);
  assert.equal(renameTab(s, A, ""), null);
  assert.equal(renameTab(s, A, null), null);
  assert.equal(renameTab(s, A, " quarterly… "), null, "ta sama nazwa po oczyszczeniu");
  assert.equal(renameTab(s, "t_zzzzzzzz", "x"), null);
  assert.equal(renameTab(s, "main", "Baza")!.tabs[0].name, "Baza", "„Main” też da się nazwać");
  assert.equal(renameTab(s, A, "a\tb\u0007c")!.tabs[1].name, "a b c");
  // Nazwa ręczna przeżywa zapis/odczyt data.json (normalizeTabs nie tnie do 15).
  assert.equal(normalizeTabs({ tabs: r.tabs, current: A }).tabs[1].name, long);
});

test("taby: nowy identyfikator unikalny i zgodny z wzorcem, także przy powtarzającym się generatorze", () => {
  const id = newTabId([T("main")]);
  assert.match(id, /^t_[0-9a-z]{8}$/);
  const stuck = () => 0; // zawsze „t_00000000”
  const first = newTabId([], stuck);
  assert.equal(first, "t_00000000");
  const second = newTabId([T(first)], stuck);
  assert.notEqual(second, first);
  assert.match(second, /^t_[0-9a-z]{8}$/);
});

test("taby: strefa „+ New tab” tworzy tab nazwany jak terminal; limit tabów", () => {
  const s: TabsState = defaultTabs();
  const r = createTabFor(s, "mapa źródeł", () => 0.5)!;
  assert.equal(r.tab.name, "mapa źródeł");
  assert.equal(createTabFor(s, "deploy-app Praca nad wdrożeniem", () => 0.5)!.tab.name, "deploy-app…", "nazwa z terminala ≤ 15");
  assert.equal(r.state.tabs.length, 2);
  assert.equal(r.state.current, MAIN_TAB_ID, "utworzenie taba nie przełącza bieżącego");
  const full: TabsState = { tabs: Array.from({ length: TABS_MAX }, (_, i) => T("t_" + String(i).padStart(8, "0"))), current: "t_00000000" };
  assert.equal(createTabFor(full, "x"), null);
});

test("taby: uzgodnienie — sesje bez taba trafiają do bieżącego, puste taby znikają, bieżący przechodzi na sąsiada", () => {
  const s: TabsState = { tabs: [T("main", "Main"), T(A), T(B), T(C)], current: B };
  // B pusty i bieżący → następny z sesjami (C)
  let r = reconcileTabs(s, ["main", A, C]);
  assert.deepEqual(r.tabs.map((t) => t.id), ["main", A, C]);
  assert.equal(r.current, C);
  // null i nieznany tab → bieżący (B), więc B zostaje
  r = reconcileTabs(s, ["main", null, "t_zzzzzzzz"]);
  assert.deepEqual(r.resolved, ["main", B, B]);
  assert.deepEqual(r.tabs.map((t) => t.id), ["main", B]);
  assert.equal(r.current, B);
  // bieżący ostatni i pusty → poprzedni
  r = reconcileTabs({ tabs: [T("main"), T(A)], current: A }, ["main", "main"]);
  assert.deepEqual(r.tabs.map((t) => t.id), ["main"]);
  assert.equal(r.current, "main");
  // brak sesji → zostaje tylko bieżący
  r = reconcileTabs(s, []);
  assert.deepEqual(r.tabs, [T(B)]);
  // wejście bez zmian
  assert.equal(s.tabs.length, 4);
});

test("taby: tab przycięty przed powrotem sesji z migawki wraca z pamięci nazw", () => {
  const memory = new Map([[A, "Quarterly"]]);
  const r = reconcileTabs({ tabs: [T("main", "Main")], current: "main" }, ["main", A], memory);
  assert.deepEqual(r.tabs, [T("main", "Main"), T(A, "Quarterly")]);
  assert.deepEqual(r.resolved, ["main", A]);
  // bez pamięci: nieznany tab → bieżący
  assert.deepEqual(reconcileTabs({ tabs: [T("main")], current: "main" }, [A]).resolved, ["main"]);
});

test("taby: przeniesienie ostatniego terminala bieżącego taba przenosi widok za nim", () => {
  assert.equal(currentAfterMove("main", "main", A, 1), A);
  assert.equal(currentAfterMove("main", "main", A, 3), "main");
  assert.equal(currentAfterMove("main", B, A, 1), "main", "przeniesienie z innego taba nie zmienia bieżącego");
});

test("taby: bursztynowa kropka tylko przy oczekującym w danym tabie; wybór sesji po wejściu do taba", () => {
  const sessions = [
    { id: 1, tabId: "main", status: "working" },
    { id: 2, tabId: A, status: undefined },
    { id: 3, tabId: A, status: "waiting" },
    { id: 4, tabId: B, status: "to-review" },
  ];
  assert.equal(tabHasWaiting(A, sessions), true);
  assert.equal(tabHasWaiting(B, sessions), false);
  assert.equal(tabHasWaiting("main", sessions), false);
  assert.equal(pickInTab(sessions, A, 3)?.id, 3);
  assert.equal(pickInTab(sessions, A, 1)?.id, 2, "ostatnio aktywna z innego taba → pierwsza w tabie");
  assert.equal(pickInTab(sessions, A, undefined)?.id, 2);
  assert.equal(pickInTab(sessions, C, undefined), null);
});

const SK = (id: string) => ({ id });
const CURRENT = ["process-transcripts", "whatsapp-digest", "gsuite-analysis", "workflow-design", "reweave", "graph"].map(SK);

test("skille: bez danych = obecna kolejność (3 pierwsze u góry, reszta pod „show N hidden”)", () => {
  const r = rankSkills(CURRENT, {});
  assert.deepEqual(r.top.map((s) => s.id), ["process-transcripts", "whatsapp-digest", "gsuite-analysis"]);
  assert.deepEqual(r.rest.map((s) => s.id), ["workflow-design", "reweave", "graph"]);
  assert.deepEqual(rankSkills(CURRENT.slice(0, 2), {}).rest, []);
});

test("skille: licznik uruchomień ustala górę; remis zostawia obecną kolejność; reszta bez przetasowań", () => {
  let usage = {};
  usage = bumpSkillUsage(usage, "graph");
  usage = bumpSkillUsage(usage, "graph");
  usage = bumpSkillUsage(usage, "reweave");
  usage = bumpSkillUsage(usage, "whatsapp-digest");
  const r = rankSkills(CURRENT, usage);
  assert.deepEqual(r.top.map((s) => s.id), ["graph", "whatsapp-digest", "reweave"], "graph 2, potem remis 1:1 w obecnej kolejności");
  assert.deepEqual(r.rest.map((s) => s.id), ["process-transcripts", "gsuite-analysis", "workflow-design"]);
});

test("skille: odczyt licznika z data.json i limit wpisów", () => {
  assert.deepEqual(normalizeSkillUsage({ a: 2.7, b: -1, c: "3", "../x": 4, d: Infinity, e: 0 }), { a: 2 });
  assert.deepEqual(normalizeSkillUsage([1, 2]), {});
  assert.deepEqual(normalizeSkillUsage(null), {});
  let u: Record<string, number> = {};
  for (let i = 0; i < SKILL_USAGE_MAX_KEYS; i++) u["s" + i] = 5;
  u["s0"] = 1;
  u = bumpSkillUsage(u, "nowy");
  assert.equal(Object.keys(u).length, SKILL_USAGE_MAX_KEYS);
  assert.equal(u["nowy"], 1);
  assert.equal(u["s0"], undefined, "wypada najrzadziej używany");
  assert.deepEqual(bumpSkillUsage({ a: 1 }, "bad id!"), { a: 1 });
});

test("skille: krótka etykieta górnej linii = pierwsze słowo; za krótkie → pełna nazwa", () => {
  assert.equal(shortSkillLabel("Synthesise Files"), "Synthesise");
  assert.equal(shortSkillLabel("WhatsApp Digest"), "WhatsApp");
  assert.equal(shortSkillLabel("Gmail + G-Suite"), "Gmail");
  assert.equal(shortSkillLabel("Review Core (lib)"), "Review");
  assert.equal(shortSkillLabel("resume"), "resume");
  assert.equal(shortSkillLabel("Go, now"), "Go, now");
  assert.equal(shortSkillLabel("Żółw: raport"), "Żółw");
});
