/** WP-FOLLOW-CUSTOMIZE §3 (kropki zależą od stacku użytkownika: taby, projekty albo agenci, nie tylko taby Obsidiana,
 *  bo ktoś może pracować wyłącznie w aplikacji Claude): kropki przy
 *  wcięciu = **grupy** liczone wyłącznie przez demona, z tej samej migawki co `agents[]`.
 *
 *  - **Źródła**: `obsidian-tabs` (taby wtyczki, dzisiejsze `tabs[]`), `projects` (projekt wiersza; bez projektu
 *    `proj:other` „Other” na końcu, reszta alfabetycznie), `agents` (pojedynczy agent, od najstarszej sesji).
 *  - **Auto** (`dotsSource: "auto"`, domyślnie): host wtyczki z tabami → taby; inaczej członkowie w ≥ 2 projektach →
 *    projekty; inaczej agenci. Przejście w dół dopiero po `DOTS_DOWN_MS` trwania warunku (host potrafi zerwać się na
 *    ~2 s), w górę od razu. Jawne źródło wyłącza regułę; jawne taby bez wtyczki liczą się jak Auto z `fallback: true`.
 *  - **Karty wtyczki** (`cards`, tryb kart z `mine.cards`): przy źródle agentów kropka = karta wtyczki z agentem,
 *    w kolejności kart i z nazwą karty (DockCore podaje karty przy Auto i przy kropkach agentów).
 *  - **Członkowie** (projekty, agenci): wiersze `mine.visible ∪ mine.others` bez `mine.stale` (tła też). Grupa bez
 *    członków nie istnieje. Stan = najpilniejszy członek (needs > stuck > working > done > idle).
 *  - **Limit** `GROUPS_MAX` kropek (w trybie kart `CARD_GROUPS_MAX`): najpierw wypadają bezczynne od końca, potem zostaje tyle najpilniejszych w swojej
 *    kolejności (czekające wypadają ostatnie). **„Reszta”** (`rest`, zawsze ostatnia, liczy się do limitu, nie da się jej
 *    śledzić): tylko gdy wiersz z `mine.visible ∪ mine.othersWaiting`, którego nie pokazuje żadna kropka ani strona
 *    śledzonych, czeka, pracuje albo ma nieobejrzany koniec. Nazwa: „Other projects” (filtr), „More” (limit),
 *    „Outside Obsidian” (źródło tabów).
 *  - **Filtr** projektu (`?filter=`, C-3): taby → tylko taby z agentem projektu; projekty i agenci → agenci projektu
 *    (po jednej kropce). Grupa wiersza (`groupId`) nie zależy od filtra. */
import type { DockAgent } from "./dock-server";
import { rowTabState, type DockTab, type DockTabState } from "./dock-tabs";
import { isMineRow, pickTabRow, urgencyCompare, type MineView } from "./mine";

export const DOTS_SOURCES = ["obsidian-tabs", "projects", "agents"] as const;
export type DotsSource = typeof DOTS_SOURCES[number];
export const DOTS_SETTINGS = ["auto", ...DOTS_SOURCES] as const;
export type DotsSetting = typeof DOTS_SETTINGS[number];
export const GROUPS_MAX = 6;
/** Limit kropek w trybie kart (kropka = karta wtyczki z agentem): 12 kropek po 7 pt z odstępem 7 pt to skrzydło 161 pt,
 *  skorupa w spoczynku kończy się wtedy ok. 190 pt od wcięcia, a reszta paska menu po tej stronie zostaje wolna. Projekty,
 *  taby i kropki agentów bez wtyczki zostają przy `GROUPS_MAX`. */
export const CARD_GROUPS_MAX = 12;
/** Przejście Auto „w dół” (taby → projekty/agenci, projekty → agenci) po tylu ms trwania warunku. */
export const DOTS_DOWN_MS = 60_000;
export const REST_NAMES = { outside: "Outside Obsidian", filter: "Other projects", limit: "More" } as const;

/** Wartość domyślna: brak zapisanego wyboru (albo wartość spoza listy) = kropki agentów. */
export const DOTS_DEFAULT: DotsSetting = "agents";

export function sanitizeDotsSetting(v: unknown): DotsSetting {
  return typeof v === "string" && (DOTS_SETTINGS as readonly string[]).includes(v) ? v as DotsSetting : DOTS_DEFAULT;
}

const LEVEL: Record<DotsSource, number> = { "obsidian-tabs": 2, projects: 1, agents: 0 };

/** Wybór źródła z histerezą (stan w pamięci demona). */
export class DotsSourcePicker {
  private cur: DotsSource | null = null;
  private downSince: number | null = null;
  private setting: DotsSetting | null = null;

  /** `tabsPresent` = host wtyczki z tabami podłączony; `projects` = liczba projektów członków (Other liczy się jak projekt). */
  pick(setting: DotsSetting, tabsPresent: boolean, projects: number, now: number): { source: DotsSource; fallback: boolean } {
    if (setting !== this.setting) { this.setting = setting; this.cur = null; this.downSince = null; }
    if (setting === "projects" || setting === "agents") return { source: setting, fallback: false };
    if (setting === "obsidian-tabs" && tabsPresent) { this.cur = "obsidian-tabs"; this.downSince = null; return { source: "obsidian-tabs", fallback: false }; }
    const want: DotsSource = tabsPresent ? "obsidian-tabs" : projects >= 2 ? "projects" : "agents";
    if (this.cur === null || LEVEL[want] >= LEVEL[this.cur]) { this.cur = want; this.downSince = null; }
    else {
      this.downSince ??= now;
      if (now - this.downSince >= DOTS_DOWN_MS) { this.cur = want; this.downSince = null; }
    }
    return { source: this.cur, fallback: setting === "obsidian-tabs" };
  }

  get current(): DotsSource | null { return this.cur; }
}

/** §3.5: wiersz może stać na liście głównej. Taby: terminal wtyczki (`p:`) albo natywny Codex (bez zmian); projekty i
 *  agenci: każdy żywy wiersz interaktywny (aplikacja Claude, Codex, Terminal, iTerm, multiplekser). Tła zostają w „Recent”. */
export function mainEligibleFor(source: DotsSource): (a: DockAgent) => boolean {
  if (source === "obsidian-tabs") return (a) => a.id.startsWith("p:") || a.provider === "codex";
  return (a) => a.kind === "interactive" && !a.closed;
}

export interface Group {
  id: string;
  kind: "tab" | "project" | "agent" | "rest";
  name: string;
  order: number;
  state: DockTabState;
  open: number;
  urgentId: string | null;
  agents: string[];
  followed: boolean;
}

export interface GroupsView {
  source: DotsSource;
  setting: DotsSetting;
  fallback?: true;
  available: DotsSource[];
  max: number;
  filtered?: true;
  items: Group[];
}

export interface GroupsInput {
  source: DotsSource;
  setting: DotsSetting;
  fallback: boolean;
  /** Wiersze GET /api/agents (z `tabId` i `project`). */
  rows: readonly DockAgent[];
  /** `tabs[]` tej samej migawki; przy źródle tabów bez hosta (histereza) — ostatnie znane taby. */
  tabs: readonly DockTab[] | null;
  tabsPresent: boolean;
  mine: MineView;
  /** Klucze żywych pozycji Follow (`agent:…`, `tab:…`, `proj:…`). */
  followKeys: ReadonlySet<string>;
  /** Wiersze widoczne po stronie śledzonych (wprost i przez grupę) — nie potrzebują „reszty”. */
  followedRows: ReadonlySet<string>;
  /** Kolejność źródła agentów: chwila pierwszego zobaczenia sesji. */
  firstSeen(sid: string): number;
  /** Filtr projektu (`projectId` albo `"other"`); null = bez filtra. */
  filter: string | null;
  now: number;
  /** Karty wtyczki z agentem w kolejności kart (`mine.cards`) z nazwą karty; przy źródle agentów kropka = karta.
   *  Brak albo pusto = kropki agentów jak dotąd. */
  cards?: readonly { id: string; name: string }[] | null;
}

export interface GroupsResult {
  view: GroupsView;
  /** Grupa wiersza w bieżącym źródle (bez filtra i limitu) → pole `groupId`. */
  rowGroup: Map<string, string>;
  /** Wszystkie grupy przed limitem i filtrem (skok `/api/focus-group` do grupy spoza kropek). */
  all: Group[];
}

const RANK: Record<DockTabState, number> = { needs: 4, stuck: 3, working: 2, done: 1, idle: 0 };
const projectOf = (a: Pick<DockAgent, "project">): string => a.project?.id ?? "other";

function stateOf(rows: readonly DockAgent[]): DockTabState {
  let st: DockTabState = "idle";
  for (const a of rows) { const s = rowTabState(a); if (s && RANK[s] > RANK[st]) st = s; }
  return st;
}

function memberIds(mine: MineView): string[] {
  const stale = new Set(mine.stale ?? []);
  return [...mine.visible, ...mine.others].filter((id) => !stale.has(id));
}

/** Najwyżej `n` grup: najpierw bezczynne od końca, potem `n` najpilniejszych w swojej kolejności. */
export function fitGroups<T extends { state: DockTabState }>(list: readonly T[], n: number): T[] {
  if (list.length <= n) return [...list];
  const keep = [...list];
  for (let i = keep.length - 1; i >= 0 && keep.length > n; i--) if (keep[i].state === "idle") keep.splice(i, 1);
  if (keep.length <= n) return keep;
  const ranked = keep.map((g, i) => ({ g, i })).sort((a, b) => RANK[b.g.state] - RANK[a.g.state] || a.i - b.i);
  const chosen = new Set(ranked.slice(0, Math.max(0, n)).map((x) => x.g));
  return keep.filter((g) => chosen.has(g));
}

function agentGroup(a: DockAgent, keys: ReadonlySet<string>): Group {
  const id = `agent:${a.sessionId}`;
  return { id, kind: "agent", name: a.name, order: 0, state: rowTabState(a) ?? "idle", open: 1, urgentId: a.id, agents: [a.id], followed: keys.has(id) };
}

/** Pole `groups` (§6.1) i grupy wierszy. */
export function buildGroups(inp: GroupsInput): GroupsResult {
  const byId = new Map(inp.rows.map((a) => [a.id, a]));
  const memberRows = memberIds(inp.mine).map((id) => byId.get(id)).filter((a): a is DockAgent => !!a);
  const cmp = urgencyCompare(inp.now);
  const keys = inp.followKeys;
  const rowGroup = new Map<string, string>();
  let all: Group[] = [];
  if (inp.source === "obsidian-tabs") {
    for (const t of inp.tabs ?? []) {
      const inTab = inp.rows.filter((a) => a.tabId === t.id && !a.closed);
      const agents = inTab.filter(isMineRow).sort(cmp);
      for (const a of agents) rowGroup.set(a.id, `tab:${t.id}`);
      const present = inp.tabsPresent;
      all.push({ id: `tab:${t.id}`, kind: "tab", name: t.name, order: 0, state: present ? t.state : stateOf(agents),
        open: present ? t.open : agents.length, urgentId: pickTabRow(inTab, inp.now)?.id ?? null, agents: agents.map((a) => a.id),
        followed: keys.has(`tab:${t.id}`) });
    }
  } else if (inp.source === "projects") {
    const groups = new Map<string, { name: string; rows: DockAgent[] }>();
    for (const a of memberRows) {
      const pid = projectOf(a);
      rowGroup.set(a.id, `proj:${pid}`);
      const g = groups.get(pid) ?? { name: pid === "other" ? "Other" : a.project?.label ?? pid, rows: [] };
      g.rows.push(a);
      groups.set(pid, g);
    }
    const order = [...groups.entries()].sort(([ia, a], [ib, b]) => (ia === "other" ? 1 : 0) - (ib === "other" ? 1 : 0)
      || a.name.localeCompare(b.name, "en", { sensitivity: "base" }) || (ia < ib ? -1 : ia > ib ? 1 : 0));
    all = order.map(([pid, g]) => {
      const rows = [...g.rows].sort(cmp);
      return { id: `proj:${pid}`, kind: "project" as const, name: g.name, order: 0, state: stateOf(rows), open: rows.length,
        urgentId: rows[0]?.id ?? null, agents: rows.map((a) => a.id), followed: keys.has(`proj:${pid}`) };
    });
  } else if (inp.cards?.length) {
    // Kropka = karta wtyczki z agentem, w kolejności kart i z nazwą karty. Karta bez sesji ma id swojego wiersza.
    for (const c of inp.cards) {
      const a = byId.get(c.id);
      if (!a) continue;
      const g = agentGroup(a, keys);
      if (!a.sessionId) { g.id = a.id; g.followed = false; }
      g.name = c.name || a.name;
      rowGroup.set(a.id, g.id);
      all.push(g);
    }
  } else {
    const rows = memberRows.filter((a) => !!a.sessionId)
      .sort((x, y) => inp.firstSeen(x.sessionId!) - inp.firstSeen(y.sessionId!) || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0));
    for (const a of rows) rowGroup.set(a.id, `agent:${a.sessionId}`);
    all = rows.map((a) => agentGroup(a, keys));
  }
  // Filtr projektu: taby z agentem projektu; przy projektach i agentach — agenci projektu, po jednej kropce.
  let candidates = all;
  if (inp.filter !== null) {
    const f = inp.filter;
    if (inp.source === "obsidian-tabs" || (inp.source === "agents" && inp.cards?.length)) candidates = all.filter((g) => g.agents.some((id) => { const a = byId.get(id); return !!a && projectOf(a) === f; }));
    else {
      const rows = memberRows.filter((a) => !!a.sessionId && projectOf(a) === f)
        .sort((x, y) => inp.firstSeen(x.sessionId!) - inp.firstSeen(y.sessionId!) || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0));
      candidates = rows.map((a) => agentGroup(a, keys));
    }
  }
  // „Reszta”: wiersze, których nie pokazuje żadna kropka ani strona śledzonych, a które czekają, pracują albo mają
  // nieobejrzany koniec.
  const unseen = new Set(inp.mine.unseen ?? []);
  const pool = [...new Set([...inp.mine.visible, ...inp.mine.othersWaiting])].map((id) => byId.get(id)).filter((a): a is DockAgent =>
    !!a && !inp.followedRows.has(a.id) && (a.group === "needs" || a.group === "working" || (a.group === "done" && unseen.has(a.id))));
  const uncovered = (shown: readonly Group[]) => {
    const covered = new Set(shown.flatMap((g) => g.agents));
    return pool.filter((a) => !covered.has(a.id));
  };
  // Tryb kart: więcej kropek; kolejność = kolejność kart, przy wyborze pierwszeństwo czekających i pracujących (`fitGroups`).
  const max = inp.source === "agents" && inp.cards?.length ? CARD_GROUPS_MAX : GROUPS_MAX;
  let shown = fitGroups(candidates, max);
  let rest = uncovered(shown);
  if (rest.length) {
    shown = fitGroups(candidates, max - 1);
    rest = uncovered(shown);
  }
  const items: Group[] = shown.map((g, order) => ({ ...g, order }));
  if (rest.length) {
    const inCandidates = new Set(candidates.flatMap((g) => g.agents));
    const name = inp.filter !== null && rest.some((a) => projectOf(a) !== inp.filter) ? REST_NAMES.filter
      : rest.some((a) => inCandidates.has(a.id)) ? REST_NAMES.limit : REST_NAMES.outside;
    const sorted = [...rest].sort(cmp);
    items.push({ id: "rest", kind: "rest", name, order: items.length, state: stateOf(sorted), open: sorted.length,
      urgentId: sorted[0].id, agents: sorted.map((a) => a.id), followed: false });
  }
  const available: DotsSource[] = inp.tabsPresent ? [...DOTS_SOURCES] : ["projects", "agents"];
  const view: GroupsView = { source: inp.source, setting: inp.setting, ...(inp.fallback ? { fallback: true as const } : {}),
    available, max, ...(inp.filter !== null ? { filtered: true as const } : {}), items };
  return { view, rowGroup, all };
}

/** Pole `filter` (§6.1, tylko przy `?filter=`): lista i „Recent” liczone w obrębie projektu, liczba czekających spoza filtra. */
export interface FilterView {
  projectId: string;
  label: string;
  present: boolean;
  visible: string[];
  others: string[];
  tidyable: number;
  outsideWaiting: number;
}

/** Liczba projektów członków (Auto, krok 2): wiersz bez projektu liczy się jako „Other”. */
export function memberProjectCount(rows: readonly DockAgent[], mine: MineView): number {
  const byId = new Map(rows.map((a) => [a.id, a]));
  const set = new Set<string>();
  for (const id of memberIds(mine)) { const a = byId.get(id); if (a) set.add(projectOf(a)); }
  return set.size;
}
