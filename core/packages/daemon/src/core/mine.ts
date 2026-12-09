/** Runda 2 widgetu przy wcięciu (wywiad UX: D4–D7, D9). Czyste funkcje i magazyn pinów —
 *  jedno miejsce, w którym demon liczy „moich agentów” dla listy, kropek, licznika i powiadomień widgetu.
 *
 *  - Od WP-FOLLOW-CUSTOMIZE (16.11) pinezkę, dzwonek, skupienie i „Watch” zastępuje jeden zbiór Follow (`follow.ts`): demon
 *    podaje `flags` z Follow (`pinned`/`bell` = śledzony wprost, `focusBell` = przez grupę); `PinStore` i `sanitizePins`
 *    zostają dla migracji `dockPins` i starych testów.
 *  - **Pin i dzwonek** (D6, historycznie): dwa osobne przełączniki per sesja, trzymane po `sessionId` (nie po id wiersza,
 *    które zmienia się przy przeładowaniu pluginu) w ustawieniach demona (`dockPins`). Pinezka = przypięcie
 *    (lewe skrzydło, góra listy), dzwonek = może przerwać (reguła w `attention.ts` → `mayInterrupt`).
 *    Przypiętych najwyżej `PIN_MAX` (5: lewe skrzydło pokazuje 2–5 przypiętych) — liczą się wyłącznie sesje ŻYWE
 *    (wiersz w `mine`); pinezka zamkniętej sesji to sama pamięć na wypadek wznowienia i nie zajmuje limitu. Gdy
 *    wznowione sesje dają ponad 5 żywych przypiętych, `computeMine` pokazuje 5 przypiętych najdawniej (reszta czeka
 *    w magazynie jako nieprzypięta w widoku). Obserwowany na module/tablicy
 *    (`watched`) bez jawnego wpisu dzwonka liczy się jak z dzwonkiem — tak dzwonił przed rundą 2; jawne
 *    `bell: false` go wycisza.
 *  - **Zbiór „moich”** (D7): `visible` = przypięci + żywi w terminalach pluginu (wiersze `p:`), `others` = reszta
 *    żywych (Terminal.app, sesje w tle, zamknięty terminal Obsidiana z żywym procesem) oraz nieprzypięci z pluginu
 *    bez ruchu od `hideAfterMs` (domyślnie 4 h; wracają sami, gdy pracują albo pytają). Zamknięte, puste i zwykłe
 *    powłoki nie trafiają nigdzie. Kolejność: najpilniejszy pierwszy — czeka > skończył > pracuje > bezczynny;
 *    wśród czekających najdłużej czekający, w pozostałych grupach najświeższy; remis: przypięty przed nieprzypiętym.
 *  - **Karty wtyczki** (`MineOptions.cards`): gdy host wtyczki Obsidiana ma choć jedną kartę z agentem, lista główna =
 *    karty z agentem w kolejności kart (widok, tab, pozycja karty), bez chowania z wieku i ciszy; za nimi śledzeni
 *    spoza wtyczki. Agenci spoza wtyczki idą do „Others” regułami „Recent” (czekający dalej w `othersWaiting`).
 *  - **Sprzątanie** (`tidy.ts`): z `rules` lista główna trzyma tylko to, co pracuje, czeka na
 *    właściciela albo czego jeszcze nie widział; reszta schodzi sama do „Recent” (`others`, najwyżej 8 z ostatnich 12 h),
 *    starsze znikają z `mine` (sesje dalej wznawialne z historii). Pusty terminal (agent bez żadnej tury) nie trafia
 *    nigdzie. Schowane gestem (`dismiss`, `tidy`) wracają same przy nowej aktywności. Szczegóły: `computeMine`.
 *  - **Karta** (D2, D9): `question` (pierwsze pytanie oczekującej decyzji AskUserQuestion z mostka) i `permission`
 *    (narzędzie i pełne polecenie oczekującej zgody; dla Edit nagłówek po angielsku + cały diff `-`/`+`, żeby Allow
 *    nigdy nie padło na zmianę, której nie widać). Plan nie trafia do karty — zawsze w terminalu.
 *  - **Tab** (D4): najpilniejszy agent taba (czeka > skończył > pracuje), a bez agentów — terminal aktywny albo
 *    pierwszy. */
import type { DockQuestion, DockRequest } from "./control-bridge";
import type { DockAgent } from "./dock-server";
import type { RowTidy, TidyRules } from "./tidy";

/** D7: nieprzypięty bez ruchu tyle ms chowa się do „Others” (ustawienie `mineHideAfterMs`, 0 = nigdy). Od modelu
 *  sprzątania (16.11) demon liczy ciszę progiem `tidy.idleMs` (30 min); ta stała zostaje dla trybu bez `rules`. */
export const MINE_HIDE_AFTER_MS = 4 * 3_600_000;
export const MINE_HIDE_AFTER_MAX_MS = 7 * 24 * 3_600_000;
/** Najwyżej tylu przypiętych naraz (lewe skrzydło: motyw najpilniejszego + kropki pozostałych). */
export const PIN_MAX = 5;
/** Pojemność magazynu (wpisy sesji, także zamkniętych — wznowiona sesja wraca przypięta; limit PIN_MAX ich nie liczy). */
export const PINS_STORE_MAX = 64;
/** Pełne polecenie w karcie zgody (D9); dłuższe → `truncated: true` (widget odsyła do terminala). */
export const PERMISSION_COMMAND_MAX = 8000;
const SID_RE = /^[a-zA-Z0-9][a-zA-Z0-9_-]{7,127}$/;

export interface PinEntry { pinned: boolean; bell: boolean; at: number }
export interface PinFlags { pinned: boolean; bell: boolean }
/** Flagi wiersza dla `computeMine`; `pinnedAt` = chwila przypięcia (rozstrzyga, kto zostaje przypięty ponad PIN_MAX). */
export interface RowPinFlags extends PinFlags {
  pinnedAt?: number;
  /** R3 (S1): wiersz należy do taba w skupieniu — dzwonek włączony automatycznie (nie zmienia `pins`, trafia do `autoBell`). */
  focusBell?: boolean;
}
export interface MineView {
  /** Przypięci + żywi w terminalach pluginu, najpilniejszy pierwszy. */
  visible: string[];
  /** Reszta żywych (szuflada „Others · N”), najpilniejszy pierwszy. */
  others: string[];
  /** Przypięci (podzbiór `visible`), najpilniejszy pierwszy — lewe skrzydło bierze pierwszego. */
  pinned: string[];
  /** Tylko wiersze z `visible ∪ others`, które mają pinezkę albo dzwonek. */
  pins: Record<string, PinFlags>;
  /** Próg chowania (ms) obowiązujący przy tym odczycie; 0 = nigdy. */
  hideAfterMs: number;
  /** R3 (S6): podzbiór `others` w grupie `needs`, najdłużej czekający pierwszy (bursztynowa kropka szuflady). */
  othersWaiting: string[];
  /** R3 (S1): wiersze, którym dzwonek włączyło skupienie taba (bez wpisu właściciela); widget rysuje go przygaszonego. */
  autoBell: string[];
  /** Sprzątanie (16.11): progi obowiązujące przy tym odczycie (ms; `recentMax` = liczba). Brak = stary demon (bez gestów). */
  rules?: TidyRules;
  /** Ile wierszy schowałoby „Clear finished” (`POST /api/tidy`). */
  tidyable?: number;
  /** Podzbiór `others`: stare pytania (sesja bez żywego terminala, > `staleQuestionMs`) — wyszarzone, bez kropki. */
  stale?: string[];
  /** Wiersze `done`, których końca właściciel jeszcze nie obejrzał (także te w „Recent”). */
  unseen?: string[];
  /** WP-FOLLOW-CUSTOMIZE (§6.1, dokleja `DockCore.mineView`): śledzeni wprost, najpilniejszy pierwszy (= `pinned`). */
  followed?: string[];
  /** Tryb kart wtyczki (`MineOptions.cards`): karty z agentem w kolejności kart (początek `visible`). Brak = tryb zwykły. */
  cards?: string[];
  /** Nazwy kart (dokleja `DockCore.mineView`): id wiersza → nazwa karty, tylko gdy różni się od `name` wiersza. */
  cardNames?: Record<string, string>;
}
export interface MineQuestion {
  requestId: string;
  text: string;
  header?: string;
  options: { label: string; description?: string }[];
  multi: boolean;
  /** Liczba pytań w decyzji (≥ 2 = pytanie wieloczęściowe: POST /api/answer z `answers[]`). */
  steps: number;
}
/** Pytanie do przeczytania (`terminalQuestion` w GET /api/agents): okno AskUserQuestion stoi w terminalu agenta, a odpowiedź
 *  z karty już do niego nie trafi (mostek oddał hook bez odpowiedzi). Bez requestId — karta odsyła do terminala. */
export interface MineTerminalQuestion {
  text: string;
  header?: string;
  options: { label: string; description?: string }[];
  multi: boolean;
  steps: number;
}
export interface MinePermission {
  requestId: string; tool: string; command: string; truncated?: true;
  /** Edit: plik i liczby linii diffu (`command` niesie nagłówek i cały diff). */
  diff?: { file: string; added: number; removed: number };
  /** Opis słowami z wywołania narzędzia (`tool_input.description`); brak = stary hak albo narzędzie bez opisu. */
  description?: string;
}

export class PinError extends Error {
  constructor(readonly status: number, readonly code: "limit" | "bad-request" | "unknown" | "no-session" | "empty") { super(code); }
}

export function sanitizeHideAfterMs(v: unknown): number {
  return typeof v === "number" && Number.isInteger(v) && v >= 0 && v <= MINE_HIDE_AFTER_MAX_MS ? v : MINE_HIDE_AFTER_MS;
}

/** `dockPins` z pliku (ręcznie edytowalny): poprawne sid, wartości boolean, `at` liczba; najwyżej PINS_STORE_MAX wpisów
 *  (najświeższe zostają). Liczby przypiętych NIE przycina: limit PIN_MAX dotyczy sesji żywych, a tego plik nie wie
 *  (przycięcie po samym `at` zdejmowało pinezki żywych, gdy w pliku wisiały pinezki zamkniętych). */
export function sanitizePins(raw: unknown): Map<string, PinEntry> {
  const out = new Map<string, PinEntry>();
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  const list: [string, PinEntry][] = [];
  for (const [sid, v] of Object.entries(raw as Record<string, unknown>)) {
    if (!SID_RE.test(sid) || !v || typeof v !== "object") continue;
    const o = v as Record<string, unknown>;
    const at = typeof o.at === "number" && Number.isFinite(o.at) ? o.at : 0;
    list.push([sid, { pinned: o.pinned === true, bell: o.bell === true, at }]);
  }
  list.sort((a, b) => a[1].at - b[1].at);
  for (const [sid, e] of list) out.set(sid, e);
  while (out.size > PINS_STORE_MAX) out.delete(out.keys().next().value!);
  return out;
}

/** Pinezki i dzwonki po sessionId (trwałe przez `toData()` → `dockPins`). */
export class PinStore {
  private map = new Map<string, PinEntry>();

  load(raw: unknown): void { this.map = sanitizePins(raw); }
  get(sid: string | null | undefined): PinEntry | null { return sid ? this.map.get(sid) ?? null : null; }
  /** Przypięte sesje; z `live` tylko te, które teraz żyją (limit PIN_MAX). Bez `live` — wszystkie wpisy (diagnostyka). */
  pinnedCount(live?: (sid: string) => boolean): number {
    let n = 0;
    for (const [sid, e] of this.map) if (e.pinned && (!live || live(sid))) n++;
    return n;
  }
  anyBell(): boolean { for (const e of this.map.values()) if (e.bell) return true; return false; }

  /** Zmiana przełączników jednej sesji. `live(sid)` = sesja ma teraz żywy wiersz w `mine`: limit liczy wyłącznie
   *  żywych przypiętych (zamknięta sesja z pinezką to pamięć na wypadek wznowienia, nie zajmuje miejsca). Szósty żywy
   *  przypięty → PinError 409 `limit` (nic się nie zmienia). Zdjęcie pinezki i dzwonek przechodzą zawsze. */
  set(sid: string, patch: { pinned?: boolean; bell?: boolean }, now: number, live: (sid: string) => boolean = () => true): PinEntry {
    if (!SID_RE.test(sid) || (patch.pinned === undefined && patch.bell === undefined)) throw new PinError(400, "bad-request");
    const prev = this.map.get(sid);
    const next: PinEntry = { pinned: patch.pinned ?? prev?.pinned ?? false, bell: patch.bell ?? prev?.bell ?? false, at: now };
    if (next.pinned && !prev?.pinned) {
      const others = this.pinnedCount((k) => k !== sid && safeLive(live, k));
      if (others >= PIN_MAX) throw new PinError(409, "limit");
    }
    // Pinezka, która trwa, zachowuje chwilę przypięcia (o tym, kto zostaje przypięty ponad PIN_MAX, decyduje kolejność).
    if (next.pinned && prev?.pinned) next.at = prev.at;
    this.map.delete(sid);
    this.map.set(sid, next);
    // Przepełnienie: najpierw najstarsze martwe wpisy bez pinezki i dzwonka, potem martwe w ogóle, potem najstarsze.
    while (this.map.size > PINS_STORE_MAX) {
      let drop: string | null = null;
      for (const [k, e] of this.map) if (k !== sid && !e.pinned && !e.bell && !safeLive(live, k)) { drop = k; break; }
      if (!drop) for (const k of this.map.keys()) if (k !== sid && !safeLive(live, k)) { drop = k; break; }
      if (!drop) for (const [k, e] of this.map) if (k !== sid && !e.pinned && !e.bell) { drop = k; break; }
      this.map.delete(drop ?? this.map.keys().next().value!);
    }
    return { ...next };
  }

  toData(): Record<string, PinEntry> {
    const o: Record<string, PinEntry> = {};
    for (const [sid, e] of this.map) o[sid] = { ...e };
    return o;
  }
}

function safeLive(live: (sid: string) => boolean, sid: string): boolean {
  try { return live(sid) === true; } catch { return false; }
}

/** Dzwonek obowiązujący: jawny wpis wygrywa; bez wpisu obserwowany (moduł/tablica) dzwoni jak przed rundą 2. */
export function effectiveBell(entry: PinEntry | null, watched: boolean): boolean {
  return entry ? entry.bell : watched;
}

/** Reguła 1 sprzątania (16.11): żywy terminal hosta (`p:`), w którym agent nie zrobił żadnej tury — sam prompt
 *  („send a prompt to start”) albo zwykła powłoka. Nie jest agentem: nie trafia do `mine`, nie zmienia stanu ani licznika
 *  taba. Terminala nie zamykamy; gdy agent ruszy (praca, pytanie), wiersz pojawia się normalnie. */
export function isEmptyTerminal(a: DockAgent): boolean {
  return a.id.startsWith("p:") && !a.closed && a.group !== "working" && a.group !== "needs"
    && (a.detail?.kind === "start" || a.detail?.kind === "shell");
}

/** Agent żywy dla widgetu: nie zamknięty, nie pusty (także pusty terminal hosta), nie zwykła powłoka. */
export function isMineRow(a: DockAgent): boolean {
  return !a.closed && !a.empty && a.kind !== "terminal" && a.group !== "terminal" && !isEmptyTerminal(a);
}

/** Karta wtyczki z agentem: żywy terminal hosta (`p:`), w którym działa Claude Code albo Codex (`isMineRow`). Zwykła
 *  powłoka (także po wyjściu agenta) i pusty terminal (agent bez żadnej tury, reguła 1 sprzątania) kartą z agentem nie są. */
export function isCardAgent(a: DockAgent): boolean {
  return a.id.startsWith("p:") && isMineRow(a);
}

const RANK: Record<string, number> = { needs: 0, done: 1, working: 2, idle: 3 };
/** Ranga pilności wiersza. `done` po krótkiej turze (`shortTurn`, np. `/effort` albo tura z samym pytaniem) zostaje
 *  zielony, ale nie wyprzedza pracującego: staje za nim, przed bezczynnymi. */
const rankOf = (a: DockAgent): number => a.group === "done" && a.shortTurn === true ? 2.5 : RANK[a.group] ?? 4;
const lastActiveOf = (a: DockAgent, now: number): number =>
  typeof a.lastActive === "number" ? a.lastActive : typeof a.ageMs === "number" ? now - a.ageMs : 0;

/** Porządek pilności (D4, D5, kontrakt `mine`): czeka > skończył > pracuje > skończył krótką turę > bezczynny; wśród
 *  czekających najdłużej czekający, w pozostałych najświeższy; remis: przypięty pierwszy, potem id (stabilnie). */
export function urgencyCompare(now: number, pinned: (a: DockAgent) => boolean = () => false) {
  return (a: DockAgent, b: DockAgent): number => {
    const ra = rankOf(a), rb = rankOf(b);
    if (ra !== rb) return ra - rb;
    if (a.group === "needs") {
      const d = (b.ageMs ?? 0) - (a.ageMs ?? 0);
      if (d) return d;
    } else {
      const d = lastActiveOf(b, now) - lastActiveOf(a, now);
      if (d) return d;
    }
    const pa = pinned(a) ? 0 : 1, pb = pinned(b) ? 0 : 1;
    if (pa !== pb) return pa - pb;
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  };
}

/** Opcje `computeMine`. Bez `rules` — reguła rundy 2 (cisza `hideAfterMs`, 0 = nigdy); z `rules` — model sprzątania
 *  (16.11, `tidy.ts`), który demon podaje zawsze. Puste terminale (reguła 1) wypadają w obu trybach (`isMineRow`). */
export interface MineOptions {
  now: number;
  /** Runda 2: nieprzypięty bez ruchu tyle ms → „Others” (0 = nigdy). Przy `rules` ignorowane (próg = `rules.idleMs`). */
  hideAfterMs?: number;
  /** Model sprzątania; brak = zachowanie rundy 2. */
  rules?: TidyRules;
  flags(a: DockAgent): RowPinFlags;
  /** Fakty księgi sprzątania (schowany gestem, koniec i obejrzenie tury); brak = nic nie wiadomo. */
  tidy?(a: DockAgent): RowTidy;
  /** WP-FOLLOW-CUSTOMIZE §3.5: kto może stać na liście głównej przy bieżącym źródle kropek (`groups.ts` →
   *  `mainEligibleFor`); brak = reguła źródła tabów (terminal wtyczki albo natywny Codex). */
  mainEligible?(a: DockAgent): boolean;
  /** Tryb kart wtyczki: id wierszy kart w kolejności kart (widok, tab, pozycja karty). Gdy choć jedna jest kartą
   *  z agentem (`isCardAgent`), lista główna = te karty w tej kolejności, bez chowania z wieku i ciszy, a za nimi
   *  śledzeni spoza wtyczki; reszta agentów idzie do „Others” według zwykłych reguł „Recent”. Brak albo pusto =
   *  zachowanie bez wtyczki. */
  cards?: readonly string[];
}

/** Wiersz może stać na liście głównej: terminal pluginu (`p:`) albo natywna sesja Codexa (WP-UX 15.11). */
const defaultMainEligible = (a: DockAgent): boolean => a.id.startsWith("p:") || a.provider === "codex";
/** Czas czekania wiersza `needs` (ms). */
const waitMs = (a: DockAgent, now: number): number => typeof a.ageMs === "number" ? a.ageMs : now - lastActiveOf(a, now);

/** D7: jeden zbiór „moich” liczony z tej samej migawki wierszy co `agents[]`. */
export function computeMine(rows: readonly DockAgent[], opts: MineOptions): MineView {
  // Tryb kart: tylko wiersze, które naprawdę są kartami z agentem (kolejność z `opts.cards`, bez powtórek).
  const byRow = new Map(rows.map((a) => [a.id, a]));
  const cardOrder = new Map<string, number>();
  for (const id of opts.cards ?? []) {
    const a = byRow.get(id);
    if (a && isCardAgent(a) && !cardOrder.has(id)) cardOrder.set(id, cardOrder.size);
  }
  const cardMode = cardOrder.size > 0;
  // Poza kartami lista główna zostaje dla śledzonych; reszta agentów idzie drogą „Recent”. Wiek pytania (reguły 5–6)
  // liczy się z pierwotnej kwalifikacji: pytanie, które bez kart stałoby na liście głównej (np. natywny Codex), nie
  // wypada z „Others” tylko dlatego, że lista główna należy do kart.
  const eligible = opts.mainEligible ?? defaultMainEligible;
  const mainEligible = cardMode ? () => false : eligible;
  const visible: DockAgent[] = [];
  let others: DockAgent[] = [];
  const flags = new Map<string, PinFlags>();
  const mineRows = rows.filter(isMineRow);
  const raw = new Map<string, RowPinFlags>();
  for (const a of mineRows) raw.set(a.id, opts.flags(a));
  // Ponad PIN_MAX żywych przypiętych (wznowione sesje z pamięci pinezki): przypięci zostają ci przypięci najdawniej.
  const pinnedRows = mineRows.filter((a) => raw.get(a.id)!.pinned);
  if (pinnedRows.length > PIN_MAX) {
    pinnedRows.sort((x, y) => (raw.get(x.id)!.pinnedAt ?? 0) - (raw.get(y.id)!.pinnedAt ?? 0) || (x.id < y.id ? -1 : 1));
    for (const a of pinnedRows.slice(PIN_MAX)) raw.set(a.id, { ...raw.get(a.id)!, pinned: false });
  }
  const rules = opts.rules ?? null;
  const hideAfterMs = rules ? rules.idleMs : opts.hideAfterMs ?? MINE_HIDE_AFTER_MS;
  const now = opts.now;
  const stale = new Set<string>();
  const unseen = new Set<string>();
  const tidyOf = (a: DockAgent): RowTidy => { try { return opts.tidy?.(a) ?? {}; } catch { return {}; } };
  for (const a of mineRows) {
    const r = raw.get(a.id)!;
    const f: PinFlags = { pinned: r.pinned, bell: r.bell };
    flags.set(a.id, f);
    // Reguła 8: przypiętego nie sprząta żadna reguła ani gest.
    if (f.pinned) { visible.push(a); continue; }
    if (!rules) {
      if (cardOrder.has(a.id)) { visible.push(a); continue; }
      const silent = hideAfterMs > 0 && a.group !== "needs" && a.group !== "working"
        && now - lastActiveOf(a, now) >= hideAfterMs;
      (mainEligible(a) && !silent ? visible : others).push(a);
      continue;
    }
    const t = tidyOf(a);
    if (t.dismissed) continue;
    const la = lastActiveOf(a, now);
    const doneAt = typeof t.doneAt === "number" ? t.doneAt : a.group === "done" ? la : null;
    const seen = typeof t.seenAt === "number" && doneAt !== null && t.seenAt >= doneAt;
    if (a.group === "done" && !seen) unseen.add(a.id);
    // Karta z agentem stoi na liście, dopóki karta istnieje: wiek i cisza jej nie chowają (gest „×” tak).
    if (cardOrder.has(a.id)) { visible.push(a); continue; }
    if (mainEligible(a)) {
      // Reguła 9: pracujący i czekający w żywym terminalu zawsze na liście głównej.
      if (a.group === "working" || a.group === "needs") { visible.push(a); continue; }
      let until = Infinity;
      // Krótka tura nie daje dłuższego okna skończonego: wiersz schodzi po ciszy jak bezczynny (reguła 4).
      const doneMs = a.shortTurn === true ? rules.idleMs : rules.unseenDoneMs;
      if (a.group === "done" && doneAt !== null) until = Math.min(until, doneAt + doneMs);                    // reguła 3
      if (seen) until = Math.min(until, t.seenAt! + rules.seenDoneMs, doneAt! + doneMs);                      // reguła 2
      if (a.group !== "done") until = Math.min(until, la + rules.idleMs);                                     // reguła 4
      if (now < until) { visible.push(a); continue; }
    }
    // „Recent” (reguły 5–6).
    if (a.group === "needs") {
      const w = waitMs(a, now);
      if (!eligible(a) && w >= rules.staleQuestionDropMs) continue;
      if (!eligible(a) && w >= rules.staleQuestionMs) stale.add(a.id);
      others.push(a);
    } else if (a.group === "working" || now - la <= rules.recentWindowMs) others.push(a);
  }
  const cmp = urgencyCompare(now, (a) => flags.get(a.id)?.pinned === true);
  // Tryb kart: najpierw karty w kolejności kart, potem śledzeni spoza wtyczki według pilności.
  const cardIdx = (a: DockAgent) => cardOrder.get(a.id) ?? Number.MAX_SAFE_INTEGER;
  visible.sort(cardMode ? (x, y) => cardIdx(x) - cardIdx(y) || cmp(x, y) : cmp);
  if (rules) {
    // Czekający zawsze przed resztą (reguła 5): świeże pytania (najdłużej czekające pierwsze), potem stare (wyszarzone,
    // reguła 6 — mają być widoczne do 24 h); reszta najświeższa pierwsza. Potem limit `recentMax`.
    const waiting = others.filter((a) => a.group === "needs").sort((x, y) => (stale.has(x.id) ? 1 : 0) - (stale.has(y.id) ? 1 : 0) || cmp(x, y));
    const rest = others.filter((a) => a.group !== "needs")
      .sort((x, y) => lastActiveOf(y, now) - lastActiveOf(x, now) || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0));
    others = [...waiting, ...rest].slice(0, Math.max(0, rules.recentMax));
  } else others.sort(cmp);
  const listed = [...visible, ...others];
  const pins: Record<string, PinFlags> = {};
  for (const a of listed) {
    const f = flags.get(a.id)!;
    if (f.pinned || f.bell) pins[a.id] = { pinned: f.pinned, bell: f.bell };
  }
  const shownStale = others.filter((a) => stale.has(a.id)).map((a) => a.id);
  const view: MineView = {
    visible: visible.map((a) => a.id),
    others: others.map((a) => a.id),
    pinned: visible.filter((a) => flags.get(a.id)?.pinned).map((a) => a.id),
    pins,
    hideAfterMs,
    othersWaiting: others.filter((a) => a.group === "needs" && !stale.has(a.id)).map((a) => a.id),
    autoBell: listed.filter((a) => raw.get(a.id)?.focusBell === true && !flags.get(a.id)?.bell).map((a) => a.id),
  };
  if (cardMode) view.cards = visible.filter((a) => cardOrder.has(a.id)).map((a) => a.id);
  if (rules) {
    view.rules = { ...rules };
    view.tidyable = listed.filter((a) => !flags.get(a.id)?.pinned && (a.group === "done" || a.group === "idle")).length;
    view.stale = shownStale;
    view.unseen = listed.filter((a) => unseen.has(a.id)).map((a) => a.id);
  }
  return view;
}

/** Wiersze obserwowane przez kartę powrotu (`AwayTracker.observe`): bez trybu kart sama lista główna (jak dotąd);
 *  w trybie kart za kartami także interaktywni agenci spoza wtyczki z „Others” (bez starych pytań `stale`), bo bez kart
 *  stali na liście głównej — ich końce i pytania z czasu nieobecności należą do podsumowania. Sesje w tle zostają poza. */
export function awayWatched(rows: readonly DockAgent[], view: MineView): string[] {
  if (!view.cards?.length) return view.visible;
  const byId = new Map(rows.map((a) => [a.id, a]));
  const stale = new Set(view.stale ?? []);
  const seen = new Set(view.visible);
  return [...view.visible, ...view.others.filter((id) => {
    const a = byId.get(id);
    return !!a && !seen.has(id) && !stale.has(id) && a.kind === "interactive" && !a.closed;
  })];
}

/** `POST /api/tidy`: wiersze, które „Clear finished” chowa — nieprzypięte skończone i bezczynne z listy głównej i „Recent”
 *  (także nieobejrzane `done`); pracujący, czekający i przypięci zostają. */
export function tidyTargets(rows: readonly DockAgent[], view: MineView): DockAgent[] {
  const byId = new Map(rows.map((a) => [a.id, a]));
  const pinned = new Set(view.pinned);
  return [...view.visible, ...view.others].map((id) => byId.get(id)).filter((a): a is DockAgent =>
    !!a && !pinned.has(a.id) && (a.group === "done" || a.group === "idle"));
}

/** D4: wiersz do otwarcia dla taba — najpilniejszy agent, a bez agentów terminal aktywny albo pierwszy. */
export function pickTabRow(rows: readonly DockAgent[], now: number): DockAgent | null {
  const agents = rows.filter(isMineRow);
  if (agents.length) return [...agents].sort(urgencyCompare(now))[0];
  const live = rows.filter((a) => !a.closed);
  return live.find((a) => a.active) ?? live[0] ?? null;
}

/** `question` wiersza z oczekującą decyzją AskUserQuestion; null = brak (albo inna decyzja). */
export function rowQuestion(request: DockRequest | null | undefined): MineQuestion | null {
  if (!request || request.type !== "question" || !request.questions?.length) return null;
  const q = request.questions[0];
  return {
    requestId: request.id, text: q.question, ...(q.header ? { header: q.header } : {}),
    options: q.options.map((o) => (o.description ? { label: o.label, description: o.description } : { label: o.label })),
    multi: q.multiSelect === true, steps: request.questions.length,
  };
}

/** `terminalQuestion` wiersza: pierwsze pytanie z okna, które stoi w terminalu (`ControlBridge.terminalAsk`); null = brak. */
export function rowTerminalQuestion(ask: { questions: DockQuestion[] } | null | undefined): MineTerminalQuestion | null {
  if (!ask?.questions.length) return null;
  const q = ask.questions[0];
  return {
    text: q.question, ...(q.header ? { header: q.header } : {}),
    options: q.options.map((o) => (o.description ? { label: o.label, description: o.description } : { label: o.label })),
    multi: q.multiSelect === true, steps: ask.questions.length,
  };
}

/** Okno agenta, które czeka na człowieka i ma treść do pokazania pod wcięciem (`asks` w GET /api/agents): pytanie
 *  (trzymane albo już tylko w terminalu) albo zgoda. Widget pokazuje każde NOWE okno od razu, niezależnie od śledzenia
 *  i długości tury; dźwięk i powiadomienia zostają przy regułach alarmów. Plan nie trafia tu (zawsze w terminalu). */
export interface MineAsk {
  /** Id wiersza w `agents[]`. */
  id: string;
  /** Nieprzezroczysty klucz okna (`askKey`): ten sam przez całe życie okna, inny dla następnego. */
  key: string;
  kind: "question" | "permission";
}

/** `asks` z wierszy po dekoracji (te same pola, które widzi karta): wiersz z `question`, `terminalQuestion` albo
 *  `permission`; zamknięte pomija. `key` z `askKey(requestId)` trzymanej decyzji albo z pytania w terminalu. */
export function rowAsks(rows: readonly (DockAgent & { question?: unknown; permission?: unknown; terminalQuestion?: unknown })[],
  terminalKey: (sessionId: string) => string | null, key: (requestId: string) => string): MineAsk[] {
  const out: MineAsk[] = [];
  for (const a of rows) {
    if (a.closed) continue;
    if (a.request && (a.question || a.permission)) {
      out.push({ id: a.id, key: key(a.request.id), kind: a.question ? "question" : "permission" });
    } else if (a.terminalQuestion && a.sessionId) {
      const k = terminalKey(a.sessionId);
      if (k) out.push({ id: a.id, key: k, kind: "question" });
    }
  }
  return out;
}

/** `permission` wiersza z oczekującą zgodą na narzędzie (pełne polecenie, D9); plan i pytanie = null. */
export function rowPermission(request: DockRequest | null | undefined): MinePermission | null {
  if (!request || request.type !== "permission") return null;
  let command = request.summary ?? "";
  // makeRequest: inne narzędzia niż Bash/Edit mają w summary „<narzędzie>\n<JSON wejścia>”.
  if (command.startsWith(`${request.tool}\n`)) command = command.slice(request.tool.length + 1);
  const diff = request.diff;
  if (diff && typeof diff.preview === "string") {
    // D9: Edit niesie w summary samą linię z plikiem (po polsku, dla tablicy) — karta dostaje angielski nagłówek i CAŁY
    // diff, żeby Allow nie padło na zmianę, której nie widać. Za długi diff → `truncated` (widget odsyła do terminala).
    const all = /wszystkie wystąpienia|all occurrences/.test(command);
    command = `${request.tool}: ${diff.file} · ${all ? "all occurrences" : "one occurrence"}\n${diff.preview}`;
  }
  const truncated = command.length > PERMISSION_COMMAND_MAX;
  return { requestId: request.id, tool: request.tool, command: truncated ? command.slice(0, PERMISSION_COMMAND_MAX) : command,
    ...(truncated ? { truncated: true as const } : {}),
    ...(request.description ? { description: request.description } : {}),
    ...(diff && typeof diff.preview === "string" ? { diff: { file: diff.file, added: diff.added, removed: diff.removed } } : {}) };
}

export type AnswerValue = number | string | number[];
export type AnswerError = "multi-part" | "bad-option" | "bad-answer" | "not-multi";

/** Ciało POST /api/answer → odpowiedzi mostka (`answers` dla `ControlBridge.respond`). Liczba = indeks opcji (od 0),
 *  tablica liczb = wybór wielokrotny (etykiety złączone „, ”, jak w Claude Code), tekst = odpowiedź własna (dyktowanie).
 *  Pytanie wieloczęściowe wymaga `answers[]` z wartością dla każdego pytania. */
export function buildAnswers(request: DockRequest, body: { option?: unknown; text?: unknown; answers?: unknown }):
  { ok: true; answers: Record<string, string> } | { ok: false; error: AnswerError } {
  const qs = request.questions ?? [];
  let values: unknown[];
  if (Array.isArray(body.answers)) values = body.answers;
  else if (qs.length !== 1) return { ok: false, error: "multi-part" };
  else values = [body.option !== undefined ? body.option : body.text];
  if (values.length !== qs.length) return { ok: false, error: "multi-part" };
  const answers: Record<string, string> = Object.create(null);
  for (let i = 0; i < qs.length; i++) {
    const q = qs[i], v = values[i];
    if (typeof v === "number") {
      if (!Number.isInteger(v) || v < 0 || v >= q.options.length) return { ok: false, error: "bad-option" };
      answers[q.question] = q.options[v].label;
    } else if (Array.isArray(v)) {
      if (!q.multiSelect) return { ok: false, error: "not-multi" };
      if (!v.length || v.some((x) => typeof x !== "number" || !Number.isInteger(x) || x < 0 || x >= q.options.length)
        || new Set(v).size !== v.length) return { ok: false, error: "bad-option" };
      answers[q.question] = [...(v as number[])].sort((a, b) => a - b).map((x) => q.options[x].label).join(", ");
    } else if (typeof v === "string" && v.trim() && v.length <= 8192) {
      answers[q.question] = v.trim();
    } else return { ok: false, error: "bad-answer" };
  }
  return { ok: true, answers };
}
