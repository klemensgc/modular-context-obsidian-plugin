/** Taby pluginu dla widgetu przy wcięciu (kontrakt tabów: kropki odpowiadają tabom pluginu, nie pojedynczym
 *  agentom). Czysta funkcja: fakty hostów + wiersze
 *  tablicy → `tabs[]` w GET /api/agents.
 *
 *  Reguły:
 *  - liczą się WYŁĄCZNIE żywe terminale hostów (fakty). Sesje spoza terminali (`c:` — tło, Terminal.app,
 *    zamknięty terminal Obsidiana) i wiersze z pamięci sesji (`closed`) nie trafiają do żadnego taba;
 *  - `open` = liczba otwartych terminali AGENTÓW w tabie: wiersz `p:` o grupie innej niż `terminal`
 *    i nie `empty`; zwykła powłoka i pusty terminal (agent bez tury, `isEmptyTerminal`) nie liczą się (tab z samymi
 *    powłokami i pustymi terminalami ma `open: 0` i stan `idle`);
 *    terminal, którego wiersz zniknął z listy (archiwum tablicy), liczy się, gdy fakt ma powiązaną
 *    sesję albo tracker — jego stan to `idle` (właściciel już go odłożył);
 *  - stan taba = najpilniejszy wśród jego agentów: needs > stuck > working > done > idle;
 *    `stuck` = `needs` z utknięciem albo błędem (detail albo werdykt — ta sama reguła co ton fail widgetu);
 *  - kolejność: widok (view.index) rosnąco, potem `tabOrder` z faktu, potem kolejność pierwszego wystąpienia;
 *    `order` = pozycja 0..n-1 po tym sortowaniu;
 *  - `id` = tabId pluginu; gdy ten sam tabId występuje w kilku widokach (każdy widok ma swój „main”),
 *    id dostaje sufiks widoku `@<view.index>`;
 *  - brak jakiegokolwiek faktu z tabId (stary plugin albo brak hostów) → null: pole `tabs` nie istnieje. */
import type { HostTerminalFact } from "@mc/shared";
import type { DockAgent } from "./dock-server";
import { isEmptyTerminal } from "./mine";

export type DockTabState = "needs" | "stuck" | "working" | "done" | "idle";

export interface DockTab {
  id: string;
  name: string;
  order: number;
  state: DockTabState;
  /** Otwarte terminale agentów w tabie. */
  open: number;
}

export interface DockTabsView {
  tabs: DockTab[];
  /** id wiersza `p:` → id taba (to samo co `DockTab.id`). */
  rowTab: Map<string, string>;
}

const RANK: Record<DockTabState, number> = { needs: 4, stuck: 3, working: 2, done: 1, idle: 0 };
const FAIL = new Set(["stuck", "error"]);

/** Stan wiersza w słowniku tabów; null = nie agent (powłoka, pusty, zamknięty). */
export function rowTabState(a: DockAgent): DockTabState | null {
  // Sprzątanie (16.11, reguła 1): pusty terminal hosta (bez żadnej tury) nie jest agentem — ani stanu, ani licznika.
  if (a.closed || a.empty || a.group === "terminal" || isEmptyTerminal(a)) return null;
  switch (a.group) {
    case "needs": return FAIL.has(a.detail?.kind) || FAIL.has(a.verdict ?? "") ? "stuck" : "needs";
    case "working": return "working";
    case "done": return "done";
    default: return "idle";
  }
}

const rowIdOf = (f: HostTerminalFact) => `p:${f.view.index}:${f.slot.termNo}`;

export function dockTabs(facts: readonly HostTerminalFact[], rows: readonly DockAgent[]): DockTabsView | null {
  const withTab = facts.filter((f) => typeof f.tabId === "string" && f.tabId);
  if (!withTab.length) return null;
  const byRow = new Map(rows.map((r) => [r.id, r]));
  // Ten sam tabId w kilku widokach → sufiks widoku.
  const viewsOf = new Map<string, Set<number>>();
  for (const f of withTab) {
    const s = viewsOf.get(f.tabId!) ?? new Set<number>();
    s.add(f.view.index);
    viewsOf.set(f.tabId!, s);
  }
  interface Acc { id: string; name: string; view: number; tabOrder: number; first: number; state: DockTabState; open: number }
  const acc = new Map<string, Acc>();
  const rowTab = new Map<string, string>();
  withTab.forEach((f, i) => {
    const id = viewsOf.get(f.tabId!)!.size > 1 ? `${f.tabId}@${f.view.index}` : f.tabId!;
    let t = acc.get(id);
    if (!t) {
      t = { id, name: f.tabName || (f.tabId === "main" ? "Main" : "Tab"), view: f.view.index,
        tabOrder: typeof f.tabOrder === "number" ? f.tabOrder : Number.MAX_SAFE_INTEGER, first: i, state: "idle", open: 0 };
      acc.set(id, t);
    }
    const rid = rowIdOf(f);
    rowTab.set(rid, id);
    const row = byRow.get(rid);
    let st: DockTabState | null;
    if (row) st = rowTabState(row);
    else st = f.boundSessionId || f.tracker ? "idle" : null;
    if (st === null) return;
    t.open++;
    if (RANK[st] > RANK[t.state]) t.state = st;
  });
  const tabs = [...acc.values()]
    .sort((a, b) => a.view - b.view || a.tabOrder - b.tabOrder || a.first - b.first)
    .map((t, order): DockTab => ({ id: t.id, name: t.name, order, state: t.state, open: t.open }));
  return { tabs, rowTab };
}
