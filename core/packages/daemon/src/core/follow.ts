/** WP-FOLLOW-CUSTOMIZE:
 *  jeden zbiór „śledzonych” zamiast czterech pojęć (pinezka + dzwonek `dockPins`, skupienie tabów `dockFocusMode`,
 *  „Watch” modułu `dockWatched`). Czyste funkcje i magazyn; demon (`DockCore`) wiąże je z migawką wierszy.
 *
 *  - **Klucz**: `agent:<sessionId>` (przeżywa zmianę id wiersza), `tab:<tabId>` albo `proj:<projectId>`. Grupa obejmuje
 *    wszystkich swoich agentów, także przyszłych.
 *  - **Magazyn** (`dockFollow` w ustawieniach demona: `{v: 1, items: [{key, at}]}`): do `FOLLOW_STORE_MAX` wpisów,
 *    kolejność po `at`. Wpis martwej sesji to pamięć na wypadek wznowienia — nie zajmuje limitu.
 *  - **Żywe pozycje** (`activeFollow`): agent z żywym wierszem w `mine` i każda grupa, która nie wypadła (nieobecna
 *    grupa jest rysowana przygaszona, więc liczy się do limitu); najwyżej `FOLLOW_MAX` najstarszych po `at`.
 *  - **Grupa nieobecna** dłużej niż `FOLLOW_GROUP_GONE_MS` wypada: tab tylko przy podłączonym hoście z tabami (jak dawne
 *    skupienie), projekt tylko przy znanej liście projektów. Tab, który zmienił sufiks widoku (`main` → `main@1`),
 *    jest dopasowywany po bazie, gdy ta jest jednoznaczna.
 *  - **Migracja** (`migrateFollow`, jednorazowo przy braku `dockFollow`): pinezka albo dzwonek → `agent:<sid>`,
 *    skupienie → `tab:<tabId>`, „Watch” `c:<sid>` → `agent:<sid>`, „Watch” `p:…` → kolejka w pamięci (zamiana na
 *    `agent:<sid>` przy pierwszym przeglądzie, w którym wiersz ma sesję). Stare klucze zostają w pliku nietknięte.
 *  - **Widok** (`followView`): pole `follow` w GET /api/agents — żywe pozycje z nazwą, stanem, najpilniejszym agentem,
 *    członkami i postępem (workflow → fazy, lista zadań → pozycje). Dziennik demona: klasy i liczby, bez id i nazw. */
import { ANY_PROJECT_ID_RE } from "@mc/shared";
import type { DockAgent } from "./dock-server";
import { rowTabState, type DockTab, type DockTabState } from "./dock-tabs";
import { FOCUS_TAB_ID_RE, sanitizeFocusMode } from "./focus-mode";
import { sanitizeWatched } from "./focus";
import { isMineRow, pickTabRow, sanitizePins, urgencyCompare } from "./mine";

export const FOLLOW_VERSION = 1;
/** Najwyżej tyle żywych pozycji naraz (strona śledzonych: 3 wiersze + małe kropki). */
export const FOLLOW_MAX = 5;
/** Pojemność magazynu (także wpisy zamkniętych sesji — wznowiona sesja wraca śledzona). */
export const FOLLOW_STORE_MAX = 64;
/** Grupa nieobecna dłużej niż tyle wypada. */
export const FOLLOW_GROUP_GONE_MS = 24 * 3_600_000;
/** Kolejka `p:…` z migracji „Watch”: nierozwiązane po tym czasie odpadają także bez pełnej migawki hosta. */
export const FOLLOW_MIGRATE_PENDING_MS = 10 * 60_000;

const SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;
const ROW_ID_RE = /^(?:p:\d{1,4}:\d{1,7}|c:[a-zA-Z0-9][a-zA-Z0-9_-]{7,127})$/;

export type FollowKeyParts = { kind: "agent"; sid: string } | { kind: "tab"; tabId: string } | { kind: "proj"; projectId: string };

/** Klucz → części; null = zły format. `proj:other` i `rest` nie są kluczami (nie da się ich śledzić). */
export function parseFollowKey(key: unknown): FollowKeyParts | null {
  if (typeof key !== "string") return null;
  if (key.startsWith("agent:")) { const sid = key.slice(6); return SID_RE.test(sid) ? { kind: "agent", sid } : null; }
  if (key.startsWith("tab:")) { const tabId = key.slice(4); return FOCUS_TAB_ID_RE.test(tabId) ? { kind: "tab", tabId } : null; }
  if (key.startsWith("proj:")) { const id = key.slice(5); return ANY_PROJECT_ID_RE.test(id) ? { kind: "proj", projectId: id } : null; }
  return null;
}

/** Id z ciała POST /api/follow: wiersz (`p:…`, `c:…`), klucz, albo kropka, której nie da się śledzić. */
export type FollowTarget = { kind: "row"; rowId: string } | { kind: "key"; key: string; parts: FollowKeyParts } | { kind: "not-followable" };
export function parseFollowTarget(id: unknown): FollowTarget | null {
  if (typeof id !== "string") return null;
  if (id === "rest" || id === "proj:other") return { kind: "not-followable" };
  if (ROW_ID_RE.test(id)) return { kind: "row", rowId: id };
  const parts = parseFollowKey(id);
  return parts ? { kind: "key", key: id, parts } : null;
}

export interface FollowEntry { key: string; at: number }

export class FollowError extends Error {
  constructor(readonly status: 400 | 404 | 409, readonly code: "bad id" | "unknown" | "limit" | "no-session" | "empty" | "not-followable" | "no-tabs" | "unknown-tab") {
    super(code);
  }
}

/** `dockFollow` z pliku (ręcznie edytowalny): `{v, items}` z poprawnymi kluczami, `at` liczba, bez powtórek (zostaje
 *  świeższy), najwyżej FOLLOW_STORE_MAX najświeższych, w kolejności `at`. null = brak klucza albo zły kształt (migracja). */
export function sanitizeFollow(raw: unknown): FollowEntry[] | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const items = (raw as Record<string, unknown>).items;
  if (!Array.isArray(items)) return null;
  const byKey = new Map<string, FollowEntry>();
  for (const v of items) {
    if (!v || typeof v !== "object") continue;
    const o = v as Record<string, unknown>;
    if (!parseFollowKey(o.key)) continue;
    const at = typeof o.at === "number" && Number.isFinite(o.at) ? o.at : 0;
    const prev = byKey.get(o.key as string);
    if (!prev || at > prev.at) byKey.set(o.key as string, { key: o.key as string, at });
  }
  const list = [...byKey.values()].sort((a, b) => a.at - b.at || (a.key < b.key ? -1 : 1));
  return list.slice(-FOLLOW_STORE_MAX);
}

export interface FollowMigration {
  entries: FollowEntry[];
  /** „Watch” wierszy terminali hosta (`p:…`) — do rozwiązania po sesji przy pierwszym przeglądzie. */
  pendingRows: { rowId: string; at: number }[];
  counts: { pins: number; tabs: number; watched: number; pending: number };
}

/** §2.4: stare klucze → wpisy follow (najstarszy `at` wygrywa przy powtórce). Niczego nie zapisuje. */
export function migrateFollow(data: { dockPins?: unknown; dockFocusMode?: unknown; dockWatched?: unknown }, now: number): FollowMigration {
  const byKey = new Map<string, number>();
  const put = (key: string, at: number) => { const p = byKey.get(key); if (p === undefined || at < p) byKey.set(key, at); };
  let pins = 0, tabs = 0, watched = 0;
  for (const [sid, e] of sanitizePins(data.dockPins)) if (e.pinned || e.bell) { put(`agent:${sid}`, e.at); pins++; }
  for (const e of sanitizeFocusMode(data.dockFocusMode)) { put(`tab:${e.tabId}`, e.at); tabs++; }
  const pendingRows: { rowId: string; at: number }[] = [];
  for (const id of sanitizeWatched(data.dockWatched)) {
    if (id.startsWith("c:")) { put(`agent:${id.slice(2)}`, now); watched++; }
    else if (id.startsWith("p:")) pendingRows.push({ rowId: id, at: now });
  }
  const entries = [...byKey.entries()].map(([key, at]) => ({ key, at })).sort((a, b) => a.at - b.at || (a.key < b.key ? -1 : 1))
    .slice(-FOLLOW_STORE_MAX);
  return { entries, pendingRows, counts: { pins, tabs, watched, pending: pendingRows.length } };
}

const tabBase = (tabId: string) => tabId.replace(/@\d+$/, "");

export class FollowStore {
  private list: FollowEntry[] = [];
  /** klucz grupy → pierwsza chwila, w której jej nie było w danych (tylko w pamięci). */
  private goneSince = new Map<string, number>();

  load(entries: FollowEntry[]): void {
    this.list = entries.map((e) => ({ ...e })).sort((a, b) => a.at - b.at);
    this.goneSince.clear();
  }

  entries(): FollowEntry[] { return this.list.map((e) => ({ ...e })); }
  get size(): number { return this.list.length; }
  has(key: string): boolean { return this.list.some((e) => e.key === key); }
  toData(): { v: number; items: FollowEntry[] } { return { v: FOLLOW_VERSION, items: this.entries() }; }

  /** Włączenie/wyłączenie jednego klucza. `liveAgent(sid)` = sesja ma teraz żywy wiersz w `mine`. on:true dla nowego
   *  klucza przy FOLLOW_MAX żywych pozycjach → FollowError 409 `limit` (nic się nie zmienia); ponowne włączenie
   *  zostawia `at`. on:false dla nieśledzonego = bez zmian. */
  set(key: string, on: boolean, now: number, liveAgent: (sid: string) => boolean): { changed: boolean } {
    if (!parseFollowKey(key)) throw new FollowError(400, "bad id");
    const has = this.has(key);
    if (!on) {
      if (!has) return { changed: false };
      this.list = this.list.filter((e) => e.key !== key);
      this.goneSince.delete(key);
      return { changed: true };
    }
    if (has) return { changed: false };
    if (activeFollow(this.list, liveAgent).length >= FOLLOW_MAX) throw new FollowError(409, "limit");
    this.list.push({ key, at: now });
    this.list.sort((a, b) => a.at - b.at);
    // Przepełnienie: najpierw najstarsze martwe wpisy agentów, potem najstarsze w ogóle (nigdy świeżo dodany).
    while (this.list.length > FOLLOW_STORE_MAX) {
      const dead = this.list.findIndex((e) => e.key !== key && e.key.startsWith("agent:") && !safe(liveAgent, e.key.slice(6)));
      this.list.splice(dead >= 0 ? dead : this.list.findIndex((e) => e.key !== key), 1);
    }
    return { changed: true };
  }

  /** Dopisanie wpisu z migracji (bez limitu; `at` z migracji). */
  add(key: string, at: number): boolean {
    if (!parseFollowKey(key) || this.has(key)) return false;
    this.list.push({ key, at });
    this.list.sort((a, b) => a.at - b.at);
    while (this.list.length > FOLLOW_STORE_MAX) this.list.shift();
    return true;
  }

  /** „Unfollow All”: wszystko, także pamięć zamkniętych sesji. Zwraca liczbę usuniętych wpisów. */
  clear(): number {
    const n = this.list.length;
    this.list = [];
    this.goneSince.clear();
    return n;
  }

  /** Uzgodnienie grup z danymi (każdy przegląd). `tabs` null/puste = host bez tabów (nic nie znika); `projects` null =
   *  lista projektów nieznana (nic nie znika). Zmiana sufiksu taba → wpis dostaje nowe id (`at` zostaje). */
  reconcile(tabs: readonly DockTab[] | null, projects: ReadonlySet<string> | null, now: number): { changed: boolean; dropped: FollowEntry[] } {
    let changed = false;
    const dropped: FollowEntry[] = [];
    const next: FollowEntry[] = [];
    const tabIds = tabs && tabs.length ? new Set(tabs.map((t) => t.id)) : null;
    for (const e of this.list) {
      const p = parseFollowKey(e.key);
      let present: boolean | null = null;
      if (p?.kind === "tab" && tabIds) {
        present = tabIds.has(p.tabId);
        if (!present) {
          const same = tabs!.filter((t) => tabBase(t.id) === tabBase(p.tabId));
          const nk = same.length === 1 ? `tab:${same[0].id}` : null;
          if (nk && !this.list.some((o) => o.key === nk) && !next.some((o) => o.key === nk)) {
            this.goneSince.delete(e.key);
            next.push({ key: nk, at: e.at });
            changed = true;
            continue;
          }
        }
      } else if (p?.kind === "proj" && projects) present = projects.has(p.projectId);
      if (present === false) {
        const since = this.goneSince.get(e.key) ?? now;
        this.goneSince.set(e.key, since);
        if (now - since > FOLLOW_GROUP_GONE_MS) { dropped.push(e); this.goneSince.delete(e.key); changed = true; continue; }
      } else if (present === true) this.goneSince.delete(e.key);
      next.push(e);
    }
    this.list = next;
    return { changed, dropped };
  }
}

function safe(fn: (sid: string) => boolean, sid: string): boolean {
  try { return fn(sid) === true; } catch { return false; }
}

/** Żywe pozycje (≤ FOLLOW_MAX) w kolejności `at`: agenci z żywym wierszem i grupy, które nie wypadły. */
export function activeFollow(entries: readonly FollowEntry[], liveAgent: (sid: string) => boolean): FollowEntry[] {
  const out: FollowEntry[] = [];
  for (const e of [...entries].sort((a, b) => a.at - b.at)) {
    const p = parseFollowKey(e.key);
    if (!p) continue;
    if (p.kind === "agent" && !safe(liveAgent, p.sid)) continue;
    out.push({ ...e });
    if (out.length >= FOLLOW_MAX) break;
  }
  return out;
}

/** Postęp pozycji przy wcięciu: workflow → fazy („2/4”), lista zadań → pozycje („3/5”). */
export interface FollowProgress { kind: "workflow" | "tasks"; id?: string; label: string | null; fraction: number }
export interface FollowItem {
  key: string;
  kind: "agent" | "group";
  /** Agent: id wiersza; grupa: id grupy (= klucz). */
  id: string;
  name: string;
  at: number;
  present: boolean;
  state: DockTabState;
  urgentId: string | null;
  agents: string[];
  progress: FollowProgress | null;
}
export interface FollowView { max: number; items: FollowItem[] }

/** Dane migawki potrzebne widokowi: wiersze GET /api/agents (z `tabId` i `project`), `tabs[]`, członkowie `mine`
 *  (visible ∪ others bez stale) i lista projektów (`id → etykieta`; null = demon bez projektów). */
export interface FollowSnapshot {
  rows: readonly DockAgent[];
  tabs: readonly DockTab[] | null;
  members: readonly string[];
  projects: ReadonlyMap<string, string> | null;
  now: number;
}

const RANK: Record<DockTabState, number> = { needs: 4, stuck: 3, working: 2, done: 1, idle: 0 };
const round3 = (x: number) => Math.round(Math.max(0, Math.min(1, x)) * 1000) / 1000;

/** Stan grupy = najpilniejszy członek (needs > stuck > working > done > idle). */
export function groupState(rows: readonly DockAgent[]): DockTabState {
  let st: DockTabState = "idle";
  for (const a of rows) { const s = rowTabState(a); if (s && RANK[s] > RANK[st]) st = s; }
  return st;
}

/** Pierwszy BIEGNĄCY przebieg (najpilniejszy agent pierwszy) jako postęp; null = brak. */
export function workflowProgress(order: readonly DockAgent[]): FollowProgress | null {
  for (const a of order) {
    const run = (a.workflows ?? []).find((r) => r && r.state === "running");
    if (!run) continue;
    const phases = Array.isArray(run.phases) ? run.phases : [];
    let idx = phases.findIndex((p) => p.running > 0);
    if (idx < 0) idx = phases.findIndex((p) => p.total === 0 || p.done < p.total);
    const phase = phases.length ? (idx < 0 ? phases.length : idx + 1) : 0;
    return { kind: "workflow", id: run.id, label: phases.length ? `${phase}/${phases.length}` : null,
      fraction: run.total > 0 ? round3(run.done / run.total) : 0 };
  }
  return null;
}

/** Członkowie śledzonej grupy w migawce (wiersze `mine`), najpilniejszy pierwszy. */
function groupMembers(p: FollowKeyParts, snap: FollowSnapshot, byId: Map<string, DockAgent>): DockAgent[] {
  const rows = p.kind === "tab"
    ? snap.rows.filter((a) => a.tabId === p.tabId && isMineRow(a))
    : p.kind === "proj" ? snap.members.map((id) => byId.get(id)).filter((a): a is DockAgent => !!a && a.project?.id === p.projectId) : [];
  return [...rows].sort(urgencyCompare(snap.now));
}

/** Pole `follow` (§6.1) dla żywych pozycji (`activeFollow`). */
export function followView(active: readonly FollowEntry[], snap: FollowSnapshot): FollowView {
  const byId = new Map(snap.rows.map((a) => [a.id, a]));
  const memberSet = new Set(snap.members);
  const items: FollowItem[] = [];
  for (const e of active) {
    const p = parseFollowKey(e.key);
    if (!p) continue;
    if (p.kind === "agent") {
      const row = snap.rows.find((a) => a.sessionId === p.sid && isMineRow(a) && memberSet.has(a.id))
        ?? snap.rows.find((a) => a.sessionId === p.sid && isMineRow(a));
      if (!row) continue;
      const wf = workflowProgress([row]);
      const t = row.tasks;
      const tasks: FollowProgress | null = !wf && row.group === "working" && t && t.total > 0
        ? { kind: "tasks", label: `${t.done}/${t.total}`, fraction: round3(t.done / t.total) } : null;
      items.push({ key: e.key, kind: "agent", id: row.id, name: row.name, at: e.at, present: true, state: rowTabState(row) ?? "idle",
        urgentId: row.id, agents: [row.id], progress: wf ?? tasks });
      continue;
    }
    const members = groupMembers(p, snap, byId);
    let name = "", present = false, state: DockTabState = groupState(members), urgentId: string | null = members[0]?.id ?? null;
    if (p.kind === "tab") {
      const tab = snap.tabs?.find((t) => t.id === p.tabId) ?? null;
      present = !!tab;
      name = tab?.name ?? "";
      if (tab) {
        state = tab.state;
        urgentId = pickTabRow(snap.rows.filter((a) => a.tabId === p.tabId && !a.closed), snap.now)?.id ?? null;
      } else state = "idle";
    } else {
      const label = snap.projects?.get(p.projectId);
      present = label !== undefined;
      name = label ?? members[0]?.project?.label ?? "";
    }
    items.push({ key: e.key, kind: "group", id: e.key, name, at: e.at, present, state, urgentId,
      agents: members.map((a) => a.id), progress: workflowProgress(members) });
  }
  return { max: FOLLOW_MAX, items };
}

/** Klucz grupy, przez którą wiersz jest śledzony (pierwsza po `at`); null = żadna. `projectOf` = projekt wiersza. */
export function followedViaOf(row: Pick<DockAgent, "id" | "tabId" | "project">, active: readonly FollowEntry[],
  tabOf: (id: string) => string | null | undefined = () => row.tabId, projectOf: (id: string) => string | null | undefined = () => row.project?.id): string | null {
  const tab = tabOf(row.id) ?? row.tabId ?? null;
  const proj = projectOf(row.id) ?? row.project?.id ?? null;
  for (const e of active) {
    if (tab && e.key === `tab:${tab}`) return e.key;
    if (proj && e.key === `proj:${proj}`) return e.key;
  }
  return null;
}
