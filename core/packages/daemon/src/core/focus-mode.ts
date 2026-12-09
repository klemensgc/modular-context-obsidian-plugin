/** R3 C1 — skupienie (S1; kontrakt R3 §1, §3.3, §4.1, §6.2 pkt 1): lewa strona wcięcia
 *  to skupienie — 1, 2 albo 3 taby pluginu przeciągnięte z prawej; taby w skupieniu zawsze dzwonią (dzwonek włącza się
 *  sam na czas skupienia); skupienie trwa (także po restarcie Obsidiana i Maca) aż do zdjęcia.
 *
 *  - `FocusModeStore`: lista `{tabId, at}` (≤ FOCUS_MODE_MAX), trwała w ustawieniach demona (`dockFocusMode`). Czwarty
 *    tab zastępuje najdłużej trzymany (najstarsze `at`). Wpis taba, którego nie ma dłużej niż 24 h przy podłączonym
 *    hoście z tabami, znika (`focusmode.drop {reason:"gone"}`). Tab, który ma teraz inny sufiks widoku (`main` →
 *    `main@1` po otwarciu drugiego widoku), jest dopasowywany po bazie, gdy ta jest jednoznaczna — wpis dostaje nowe id.
 *  - `focusModeView`: pole `focusMode` w GET /api/agents z tej samej migawki wierszy i tabów.
 *  Stan skupienia trzyma wyłącznie demon; widget tylko go rysuje i zmienia przez POST /api/focus-mode.
 *
 *  Od WP-FOLLOW-CUSTOMIZE (16.11) skupienie to śledzone taby z jednego zbioru Follow (`follow.ts`): `dockFocusMode` nie jest
 *  już czytane ani pisane (poza jednorazową migracją), a `FocusModeStore` + `focusModeView` liczą tylko widok zgodności
 *  wstecz `focusMode` (pierwsze 3 śledzone taby). */
import type { DockAgent } from "./dock-server";
import type { DockTab, DockTabState } from "./dock-tabs";
import { isMineRow, pickTabRow, urgencyCompare } from "./mine";

export const FOCUS_MODE_MAX = 3;
/** Tab nieobecny dłużej niż tyle (przy hoście z tabami) wypada ze skupienia. */
export const FOCUS_MODE_GONE_MS = 24 * 3_600_000;
/** tabId z `tabs[].id` (`main` | `t_` + 8 [0-9a-z], opcjonalnie `@<widok>`) — jak TAB_ID_RE w dock-server.ts. */
export const FOCUS_TAB_ID_RE = /^(?:main|t_[0-9a-z]{8})(?:@\d{1,4})?$/;

export interface FocusModeEntry { tabId: string; at: number }
export interface FocusModeWorkflow { id: string; name: string; phase: number; phases: number; fraction: number }
export interface FocusModeTab {
  tabId: string;
  name: string;
  at: number;
  present: boolean;
  state: DockTabState;
  urgentId: string | null;
  agents: string[];
  workflow: FocusModeWorkflow | null;
}
export interface FocusModeView { max: number; tabs: FocusModeTab[] }

/** Błąd trasy /api/focus-mode: status HTTP + kod (kontrakt §4.1). */
export class FocusModeError extends Error {
  constructor(readonly status: 404 | 400, readonly code: "unknown-tab" | "no-tabs" | "bad tabId") { super(code); }
}

const baseOf = (tabId: string) => tabId.replace(/@\d+$/, "");

/** `dockFocusMode` z pliku (ręcznie edytowalny): poprawne tabId, `at` liczba, bez powtórek; najwyżej 3 najświeższe,
 *  w kolejności włączenia (najstarszy pierwszy). */
export function sanitizeFocusMode(raw: unknown): FocusModeEntry[] {
  if (!Array.isArray(raw)) return [];
  const list: FocusModeEntry[] = [];
  for (const v of raw) {
    if (!v || typeof v !== "object") continue;
    const o = v as Record<string, unknown>;
    if (typeof o.tabId !== "string" || !FOCUS_TAB_ID_RE.test(o.tabId)) continue;
    const at = typeof o.at === "number" && Number.isFinite(o.at) ? o.at : 0;
    const i = list.findIndex((e) => e.tabId === o.tabId);
    if (i >= 0) { if (at > list[i].at) list[i] = { tabId: o.tabId, at }; continue; }
    list.push({ tabId: o.tabId, at });
  }
  list.sort((a, b) => a.at - b.at);
  return list.slice(-FOCUS_MODE_MAX);
}

export class FocusModeStore {
  private list: FocusModeEntry[] = [];
  /** tabId → pierwsza chwila, w której host z tabami go nie miał (tylko w pamięci). */
  private goneSince = new Map<string, number>();

  load(raw: unknown): void {
    this.list = sanitizeFocusMode(raw);
    this.goneSince.clear();
  }

  entries(): FocusModeEntry[] { return this.list.map((e) => ({ ...e })); }
  get size(): number { return this.list.length; }
  has(tabId: string | null | undefined): boolean { return !!tabId && this.list.some((e) => e.tabId === tabId); }
  toData(): FocusModeEntry[] { return this.entries(); }

  /** POST /api/focus-mode. `tabs` = bieżące `tabs[]` (null = host bez tabów). on:true wymaga taba w `tabs[]`
   *  (404 `no-tabs` / `unknown-tab`); ponowne włączenie zostawia `at`; czwarty zastępuje najstarszy (`replaced`).
   *  on:false dla taba spoza skupienia = bez zmian. */
  set(tabId: string, on: boolean, now: number, tabs: readonly DockTab[] | null): { changed: boolean; replaced: string | null } {
    if (!FOCUS_TAB_ID_RE.test(tabId)) throw new FocusModeError(400, "bad tabId");
    if (!on) {
      const before = this.list.length;
      this.list = this.list.filter((e) => e.tabId !== tabId);
      this.goneSince.delete(tabId);
      return { changed: this.list.length !== before, replaced: null };
    }
    if (!tabs) throw new FocusModeError(404, "no-tabs");
    if (!tabs.some((t) => t.id === tabId)) throw new FocusModeError(404, "unknown-tab");
    if (this.has(tabId)) return { changed: false, replaced: null };
    let replaced: string | null = null;
    if (this.list.length >= FOCUS_MODE_MAX) {
      const oldest = [...this.list].sort((a, b) => a.at - b.at)[0];
      replaced = oldest.tabId;
      this.list = this.list.filter((e) => e !== oldest);
      this.goneSince.delete(oldest.tabId);
    }
    this.list.push({ tabId, at: now });
    this.list.sort((a, b) => a.at - b.at);
    return { changed: true, replaced };
  }

  /** Uzgodnienie z bieżącymi tabami (każdy odczyt): dopasowanie po bazie przy zmianie sufiksu `@widok` i zdejmowanie
   *  tabów nieobecnych > 24 h. `tabs` null albo puste = host bez tabów (rozłączony) — wtedy nic nie znika. */
  reconcile(tabs: readonly DockTab[] | null, now: number): { changed: boolean; dropped: string[] } {
    if (!tabs || !tabs.length || !this.list.length) return { changed: false, dropped: [] };
    const ids = new Set(tabs.map((t) => t.id));
    let changed = false;
    const dropped: string[] = [];
    const next: FocusModeEntry[] = [];
    for (const e of this.list) {
      if (ids.has(e.tabId)) { this.goneSince.delete(e.tabId); next.push(e); continue; }
      const same = tabs.filter((t) => baseOf(t.id) === baseOf(e.tabId));
      if (same.length === 1 && !this.list.some((o) => o.tabId === same[0].id) && !next.some((o) => o.tabId === same[0].id)) {
        this.goneSince.delete(e.tabId);
        next.push({ tabId: same[0].id, at: e.at });
        changed = true;
        continue;
      }
      const since = this.goneSince.get(e.tabId) ?? now;
      this.goneSince.set(e.tabId, since);
      if (now - since > FOCUS_MODE_GONE_MS) { dropped.push(e.tabId); this.goneSince.delete(e.tabId); changed = true; continue; }
      next.push(e);
    }
    this.list = next;
    return { changed, dropped };
  }
}

/** Pole `focusMode` (§3.3). `rows` = wiersze GET /api/agents z `tabId`; `tabs` = `tabs[]` tej samej migawki. */
export function focusModeView(rows: readonly DockAgent[], tabs: readonly DockTab[] | null, store: FocusModeStore, now: number): FocusModeView {
  const out: FocusModeTab[] = [];
  for (const e of store.entries()) {
    const tab = tabs?.find((t) => t.id === e.tabId) ?? null;
    const inTab = rows.filter((a) => a.tabId === e.tabId && !a.closed);
    const agents = inTab.filter(isMineRow).sort(urgencyCompare(now));
    const urgent = tab ? pickTabRow(inTab, now) : null;
    out.push({
      tabId: e.tabId, name: tab?.name ?? "", at: e.at, present: !!tab, state: tab?.state ?? "idle",
      urgentId: urgent?.id ?? null, agents: agents.map((a) => a.id), workflow: tab ? runningWorkflow(agents, urgent) : null,
    });
  }
  return { max: FOCUS_MODE_MAX, tabs: out };
}

/** Pierwszy BIEGNĄCY przebieg wśród agentów taba (najpilniejszy najpierw); `phase` = bieżąca faza 1-based. */
function runningWorkflow(agents: readonly DockAgent[], urgent: DockAgent | null): FocusModeWorkflow | null {
  const order = urgent ? [urgent, ...agents.filter((a) => a.id !== urgent.id)] : [...agents];
  for (const a of order) {
    const run = (a.workflows ?? []).find((r) => r && r.state === "running");
    if (!run) continue;
    const phases = Array.isArray(run.phases) ? run.phases : [];
    let idx = phases.findIndex((p) => p.running > 0);
    if (idx < 0) idx = phases.findIndex((p) => p.total === 0 || p.done < p.total);
    const phase = phases.length ? (idx < 0 ? phases.length : idx + 1) : 0;
    const fraction = run.total > 0 ? Math.max(0, Math.min(1, run.done / run.total)) : 0;
    return { id: run.id, name: run.name, phase, phases: phases.length, fraction: Math.round(fraction * 1000) / 1000 };
  }
  return null;
}
