/** Taby terminali w panelu pluginu: czyste funkcje bez Obsidiana i bez I/O.
 *
 *  Tab to ręczna grupa terminali jednego okna. Każda sesja ma `tabId`; panel pokazuje karty i terminale
 *  bieżącego taba, pozostałe działają w tle. Tab powstaje razem z terminalem przeniesionym do niego
 *  i znika, gdy opustoszeje. Zawsze istnieje co najmniej jeden tab („Main”), a przy jednym tabie
 *  rząd nazw jest ukryty, więc panel wygląda jak przed wprowadzeniem tabów. */

export interface TabDef {
  id: string;
  name: string;
}

export interface TabsState {
  tabs: TabDef[];
  current: string;
}

export const MAIN_TAB_ID = "main";
export const MAIN_TAB_NAME = "Main";
/** `main` albo `t_` + 8 znaków [0-9a-z]. */
export const TAB_ID_RE = /^(?:main|t_[0-9a-z]{8})$/;
/** Limit bezpieczeństwa nazwy (data.json, nazwa nadana ręcznie). W rzędzie długą nazwę ucina CSS, pełna w podpowiedzi. */
export const TAB_NAME_MAX = 64;
/** Nazwa taba wzięta z nazwy terminala: najwyżej 15 punktów kodowych, „…” wliczony. */
export const TAB_AUTO_NAME_MAX = 15;
/** Cięcie na granicy słowa tylko wtedy, gdy wynik (z „…”) ma co najmniej tyle punktów kodowych. */
export const TAB_AUTO_NAME_MIN = 10;
/** Więcej tabów nie ma sensu w panelu 220 px; zabezpiecza też data.json przed śmieciami. */
export const TABS_MAX = 12;

const CONTROL_RE = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g;

export function defaultTabs(): TabsState {
  return { tabs: [{ id: MAIN_TAB_ID, name: MAIN_TAB_NAME }], current: MAIN_TAB_ID };
}

function collapse(raw: unknown): string {
  return (typeof raw === "string" ? raw : "").replace(CONTROL_RE, " ").replace(/\s+/g, " ").trim();
}

/** Nazwa taba: bez znaków sterujących, białe znaki zwinięte, ≤ 64 punkty kodowe (z „…”), pusta → „Tab”. */
export function cleanTabName(raw: unknown): string {
  const s = collapse(raw);
  if (!s) return "Tab";
  const cps = Array.from(s);
  return cps.length > TAB_NAME_MAX ? cps.slice(0, TAB_NAME_MAX - 1).join("").trimEnd() + "…" : s;
}

/** Separator słów przy cięciu nazwy terminala: spacja i typowe łączniki nazw (kebab, snake, ścieżka). */
const WORD_SEP_RE = /[\s\-_/.,:;·|]/;
/** Ogon po cięciu: separatory i niedokończony łącznik emoji (ZWJ, selektor wariantu). */
const TAIL_RE = /[\s\-_/.,:;·|\u200d\ufe0f]+$/u;

/** Nazwa taba utworzonego z terminala: oczyszczona jak `cleanTabName`, potem najwyżej 15 punktów kodowych
 *  (polski znak i emoji = 1), wielokropek „…” WLICZONY w limit (więc tekst ≤ 14). Cięcie na ostatniej
 *  granicy słowa w pierwszych 14 znakach, jeśli wynik z „…” ma ≥ 10 znaków; inaczej twarde cięcie po 14.
 *  Separatory na końcu przed „…” są zdejmowane. Nazwa ręczna tego cięcia nie przechodzi (`renameTab`). */
export function tabNameFromTerminal(raw: unknown): string {
  const s = cleanTabName(raw);
  const cps = Array.from(s);
  if (cps.length <= TAB_AUTO_NAME_MAX) return s;
  const room = TAB_AUTO_NAME_MAX - 1; // miejsce na „…”
  // Granica słowa: separator na pozycji i ≤ room (tekst przed nim = cps[0..i)).
  for (let i = room; i > 0; i--) {
    if (!WORD_SEP_RE.test(cps[i])) continue;
    const head = cps.slice(0, i).join("").replace(TAIL_RE, "");
    if (Array.from(head).length + 1 >= TAB_AUTO_NAME_MIN) return head + "…";
    break; // dalsze (wcześniejsze) granice dadzą jeszcze krótszy wynik
  }
  const hard = cps.slice(0, room).join("").replace(TAIL_RE, "");
  return (hard || cps.slice(0, room).join("")) + "…";
}

/** Nowy identyfikator taba, unikalny wśród `tabs`. `rand` wstrzykiwalny dla testów. */
export function newTabId(tabs: TabDef[], rand: () => number = Math.random): string {
  const taken = new Set(tabs.map((t) => t.id));
  for (let attempt = 0; attempt < 100; attempt++) {
    let id = "t_";
    for (let i = 0; i < 8; i++) id += "0123456789abcdefghijklmnopqrstuvwxyz"[Math.floor(rand() * 36) % 36];
    if (!taken.has(id)) return id;
  }
  // Zepsuty generator: deterministyczny zapas.
  let n = tabs.length;
  while (taken.has("t_" + String(n).padStart(8, "0"))) n++;
  return "t_" + String(n).padStart(8, "0");
}

/** Odczyt z data.json (pole `terminalTabs`): tylko poprawne wpisy, bez duplikatów, co najmniej jeden tab,
 *  `current` wskazuje istniejący tab. Wszystko inne → stan domyślny. */
export function normalizeTabs(raw: unknown): TabsState {
  const out: TabDef[] = [];
  const seen = new Set<string>();
  const list = raw && typeof raw === "object" && Array.isArray((raw as any).tabs) ? (raw as any).tabs : [];
  for (const t of list) {
    if (out.length >= TABS_MAX) break;
    if (!t || typeof t !== "object" || typeof t.id !== "string" || !TAB_ID_RE.test(t.id) || seen.has(t.id)) continue;
    seen.add(t.id);
    out.push({ id: t.id, name: cleanTabName(t.name) });
  }
  if (out.length === 0) return defaultTabs();
  const cur = (raw as any).current;
  return { tabs: out, current: typeof cur === "string" && seen.has(cur) ? cur : out[0].id };
}

/** Rząd nazw na dole panelu (nad „+ New / Auto”): od 2 tabów, a w trakcie przeciągania karty zawsze (cele upuszczenia). */
export function tabsRowVisible(tabCount: number, dragging: boolean): boolean {
  return tabCount >= 2 || dragging;
}

/** Bursztynowa kropka na tabie: ktoś w nim czeka (status trackera „waiting”). */
export function tabHasWaiting(tabId: string, sessions: Array<{ tabId: string | null; status: string | undefined }>): boolean {
  return sessions.some((s) => s.tabId === tabId && s.status === "waiting");
}

export interface ReconcileResult extends TabsState {
  /** Tab każdej sesji po uzgodnieniu (ta sama kolejność co wejście). */
  resolved: string[];
}

/** Uzgadnia taby z sesjami okna:
 *  1. sesja z tabem nieznanym w `tabs`, ale pamiętanym w `memory` (np. tab przycięty, zanim wróciły
 *     sesje z migawki) przywraca ten tab z jego nazwą;
 *  2. sesja bez taba albo z tabem nieznanym trafia do bieżącego taba;
 *  3. taby bez sesji znikają (decyzja 3); gdy znika bieżący, bieżącym zostaje sąsiad (następny,
 *     a gdy go nie ma, poprzedni);
 *  4. bez żadnej sesji zostaje tylko bieżący tab.
 *  Funkcja nie mutuje wejścia. */
export function reconcileTabs(state: TabsState, members: Array<string | null | undefined>, memory?: ReadonlyMap<string, string>): ReconcileResult {
  const tabs = state.tabs.map((t) => ({ ...t }));
  if (tabs.length === 0) tabs.push(...defaultTabs().tabs);
  const known = new Set(tabs.map((t) => t.id));
  for (const id of members) {
    if (typeof id === "string" && TAB_ID_RE.test(id) && !known.has(id) && memory?.has(id) && tabs.length < TABS_MAX) {
      tabs.push({ id, name: cleanTabName(memory.get(id)) });
      known.add(id);
    }
  }
  const current = known.has(state.current) ? state.current : tabs[0].id;
  const resolved = members.map((id) => (typeof id === "string" && known.has(id) ? id : current));
  if (members.length === 0) {
    const cur = tabs.find((t) => t.id === current)!;
    return { tabs: [cur], current, resolved };
  }
  const used = new Set(resolved);
  const kept = tabs.filter((t) => used.has(t.id));
  let next = current;
  if (!used.has(current)) {
    const idx = tabs.findIndex((t) => t.id === current);
    const after = tabs.slice(idx + 1).find((t) => used.has(t.id));
    const before = tabs.slice(0, Math.max(idx, 0)).reverse().find((t) => used.has(t.id));
    next = (after ?? before ?? kept[0]).id;
  }
  return { tabs: kept, current: next, resolved };
}

/** Tab, w którym ląduje terminal przeniesiony na strefę „+ New tab”: nazwany jak terminal (≤ 15 znaków). */
export function createTabFor(state: TabsState, terminalName: string, rand?: () => number): { state: TabsState; tab: TabDef } | null {
  if (state.tabs.length >= TABS_MAX) return null;
  const tab = { id: newTabId(state.tabs, rand), name: tabNameFromTerminal(terminalName) };
  return { state: { tabs: [...state.tabs, tab], current: state.current }, tab };
}

/** Zmiana nazwy taba (dwuklik albo „Rename tab…”): nazwa ręczna bez cięcia do 15 (tylko limit 64).
 *  Puste/same białe znaki, ta sama nazwa albo nieznany tab → null (bez zmian). Nie mutuje wejścia. */
export function renameTab(state: TabsState, tabId: string, raw: unknown): TabsState | null {
  if (!collapse(raw)) return null;
  const name = cleanTabName(raw);
  const idx = state.tabs.findIndex((t) => t.id === tabId);
  if (idx < 0 || state.tabs[idx].name === name) return null;
  const tabs = state.tabs.map((t, i) => (i === idx ? { ...t, name } : { ...t }));
  return { tabs, current: state.current };
}

/** Bieżący tab po przeniesieniu terminalu z `from` do `to`: gdy terminal był ostatnim w bieżącym
 *  tabie, bieżący przechodzi za nim (tab źródłowy zaraz zniknie); inaczej bez zmian. */
export function currentAfterMove(current: string, from: string, to: string, membersOfFrom: number): string {
  return from === current && membersOfFrom <= 1 ? to : current;
}

/** Sesja do pokazania po wejściu do taba: ostatnio aktywna w tym tabie, inaczej pierwsza. */
export function pickInTab<S extends { id: number; tabId: string | null }>(sessions: S[], tabId: string, lastActiveId: number | undefined): S | null {
  const inTab = sessions.filter((s) => s.tabId === tabId);
  return inTab.find((s) => s.id === lastActiveId) ?? inTab[0] ?? null;
}
