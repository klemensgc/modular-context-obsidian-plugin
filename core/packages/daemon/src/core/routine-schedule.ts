/** Harmonogram przypomnień rutyn bez launchd (spec D2 v2 §7.2, R13, R28; pakiet WP1-E5 = R-b2).
 *  Czyste funkcje: bez I/O, bez timerów, bez zapisu, O(n) dla ≤50 rutyn. Przypomnienie nigdy
 *  nie uruchamia agenta — te funkcje mówią tylko, które sloty są zaległe (karta „Pora na rutynę”,
 *  `routines.due` w `/api/health`) i kiedy obudzić budzik banera (`RoutineService`, WP1-E10).
 *
 *  Czas lokalny = strefa procesu demona (= strefa Maca). Jedyny dostęp do strefy idzie przez
 *  `LocalClock` (domyślnie `systemClock`, w testach wstrzykiwany). Porównania „przed/po slocie”
 *  są zawsze na chwilach (ms od epoki), nigdy na godzinie ściennej, więc powtórzona godzina
 *  jesienią nie daje drugiego slotu, a slot w wiosennej luce nie ginie (przesuwa się w przód).
 *  Arytmetyka dni idzie po dacie kalendarzowej (nie `+ 86 400 000`), bo doba DST ma 23 albo 25 h. */

/** Rytm przypomnienia (spec D2 §5.1, §6.3). */
export type Cadence = "daily" | "weekdays" | "weekly";

/** Data kalendarzowa w strefie zegara; `m` = 1–12. */
export interface LocalDate {
  readonly y: number;
  readonly m: number;
  readonly d: number;
}

/** Zegar lokalny: jedyne miejsce, w którym harmonogram dotyka strefy czasowej. */
export interface LocalClock {
  /** Data lokalna chwili `ms` (ms od epoki). */
  dateOf(ms: number): LocalDate;
  /** Chwila (ms) dla lokalnego czasu ściennego `date` + `hour:minute`, semantyką `new Date(y, m-1, d, h, mi)`:
   *  godzina w luce DST → w przód o długość luki (02:30 → 03:30), godzina powtórzona → pierwsze wystąpienie. */
  at(date: LocalDate, hour: number, minute: number): number;
}

/** Zegar procesu (strefa Maca). */
export const systemClock: LocalClock = {
  dateOf(ms) {
    const t = new Date(ms);
    return { y: t.getFullYear(), m: t.getMonth() + 1, d: t.getDate() };
  },
  at(date, hour, minute) {
    return new Date(date.y, date.m - 1, date.d, hour, minute, 0, 0).getTime();
  },
};

/** Przypomnienie rutyny. Pola celowo szersze niż w `routines.json` (strukturalnie pasuje typ z magazynu):
 *  nieznany `cadence`, `weekday` spoza 1–7 przy `weekly` albo zły `time` = przypomnienie nigdy nie wypada. */
export interface ReminderSpec {
  readonly cadence: string;
  /** 1–7, poniedziałek = 1; tylko dla `weekly`. */
  readonly weekday?: number | null;
  /** `HH:MM`, 00:00–23:59. */
  readonly time: string;
}

/** Pola rutyny, których potrzebuje harmonogram (podzbiór `Routine` ze spec D2 §5.1). */
export interface ScheduleRoutine {
  readonly id: string;
  readonly enabled: boolean;
  /** `manual` | `reminder`; inne wartości = brak przypomnienia. */
  readonly trigger: string;
  readonly reminder?: ReminderSpec | null;
  readonly createdAt: number;
  readonly runs?: { readonly lastAt?: number | null } | null;
  /** `slot` = data lokalna (`YYYY-MM-DD`), której dotyczy drzemka; `until` = koniec drzemki (ms). */
  readonly snooze?: { readonly slot: string; readonly until: number } | null;
}

/** Zaległy slot: `slot` = data lokalna (klucz drzemki i `notified.slot`), `since` = chwila slotu (ms). */
export interface Due {
  readonly id: string;
  readonly slot: string;
  readonly since: number;
}

/** Drzemka z karty: „Za godzinę” (`hour`) albo „Pomiń dziś” (`today`). */
export type SnoozeAction = "hour" | "today";

export const REMINDER_TIME_RE = /^([01]\d|2[0-3]):([0-5]\d)$/;
export const SNOOZE_HOUR_MS = 3_600_000;
/** `nextDueAt` patrzy na dziś + 7 dni: tyle wystarcza dla `weekly`. Dalej (np. zegar cofnięty o tygodnie
 *  i `createdAt`/`lastAt` z przyszłości) zwraca `null`, a budzik i tak budzi się co 30 min (spec D2 §7.3). */
const LOOKAHEAD_DAYS = 7;

/** `YYYY-MM-DD` dla daty lokalnej. */
export function dayKey(date: LocalDate): string {
  return `${String(date.y).padStart(4, "0")}-${String(date.m).padStart(2, "0")}-${String(date.d).padStart(2, "0")}`;
}

/** Data lokalna chwili jako `YYYY-MM-DD`. */
export function localDay(ms: number, clock: LocalClock = systemClock): string {
  return dayKey(clock.dateOf(ms));
}

/** Koniec dnia lokalnego chwili `ms` = pierwsza chwila następnego dnia (doba DST ma 23 albo 25 h). */
export function endOfLocalDay(ms: number, clock: LocalClock = systemClock): number {
  return clock.at(addDays(clock.dateOf(ms), 1), 0, 0);
}

/** Wartość `snooze` dla akcji z karty (spec D2 §7.2): „Za godzinę” → `now + 1 h`, „Pomiń dziś” → koniec dnia lokalnego. */
export function snoozeFor(action: SnoozeAction, now: number, clock: LocalClock = systemClock): { slot: string; until: number } {
  const today = clock.dateOf(now);
  return { slot: dayKey(today), until: action === "hour" ? now + SNOOZE_HOUR_MS : clock.at(addDays(today, 1), 0, 0) };
}

/** Dzień tygodnia ISO: poniedziałek = 1 … niedziela = 7 (`getDay() === 0` → 7). */
export function isoWeekday(date: LocalDate): number {
  const wd = new Date(Date.UTC(date.y, date.m - 1, date.d)).getUTCDay();
  return wd === 0 ? 7 : wd;
}

/** Czy przypomnienie wypada w dniu tygodnia `weekday` (1–7). */
export function cadenceMatches(reminder: ReminderSpec, weekday: number): boolean {
  switch (reminder.cadence) {
    case "daily": return true;
    case "weekdays": return weekday >= 1 && weekday <= 5;
    case "weekly": return reminder.weekday === weekday;
    default: return false;
  }
}

/** Rutyny z zaległym slotem w chwili `now` (kolejność wejścia). Reguły spec D2 §7.2:
 *  tylko `enabled` z `trigger: "reminder"`; dzień pasuje do rytmu; `now ≥ slot`; zatwierdzona przed slotem
 *  (`createdAt ≥ slot` → od następnego dnia); nieuruchomiona tego dnia; bez trwającej drzemki tego dnia.
 *  Slot wygasa o północy (zmienia się data lokalna). */
export function dueRoutines(routines: readonly ScheduleRoutine[], now: number, clock: LocalClock = systemClock): Due[] {
  if (!Number.isFinite(now)) return [];
  const today = clock.dateOf(now);
  const key = dayKey(today);
  const out: Due[] = [];
  for (const r of routines) {
    const p = planOf(r, clock);
    if (!p) continue;
    const w = windowOn(p, today, key, clock);
    if (!w || now < w.from) continue;
    out.push({ id: p.id, slot: key, since: w.since });
  }
  return out;
}

/** Najbliższa przyszła chwila (`> now`), w której pojawi się nowy zaległy slot: slot rutyny albo koniec drzemki,
 *  po którym slot znów jest zaległy. `null` = brak przypomnień w horyzoncie. Budzik banera (WP1-E10) śpi
 *  `min(nextDueAt − now, 30 min)`. Drzemka „Pomiń dziś” kończy się o północy, kiedy slot już wygasł,
 *  więc nie jest chwilą budzenia (następna jest slot kolejnego pasującego dnia). */
export function nextDueAt(routines: readonly ScheduleRoutine[], now: number, clock: LocalClock = systemClock): number | null {
  if (!Number.isFinite(now)) return null;
  const today = clock.dateOf(now);
  const days: { date: LocalDate; key: string; end: number }[] = [];
  let date = today;
  for (let i = 0; i <= LOOKAHEAD_DAYS; i++) {
    const next = addDays(date, 1);
    days.push({ date, key: dayKey(date), end: clock.at(next, 0, 0) });
    date = next;
  }
  let best: number | null = null;
  for (const r of routines) {
    const p = planOf(r, clock);
    if (!p) continue;
    for (const day of days) {
      const w = windowOn(p, day.date, day.key, clock);
      // Już zaległa (from ≤ now) albo drzemka sięga poza północ (slot tego dnia przepada) → następny dzień.
      if (!w || w.from <= now || w.from >= day.end) continue;
      if (best === null || w.from < best) best = w.from;
      break;
    }
  }
  return best;
}

interface Plan {
  readonly id: string;
  readonly reminder: ReminderSpec;
  readonly hour: number;
  readonly minute: number;
  readonly createdAt: number;
  /** Data lokalna ostatniego uruchomienia albo null. */
  readonly lastDay: string | null;
  readonly snooze: { readonly slot: string; readonly until: number } | null;
}

function planOf(r: ScheduleRoutine, clock: LocalClock): Plan | null {
  if (!r || r.enabled !== true || r.trigger !== "reminder" || !r.reminder) return null;
  const time = typeof r.reminder.time === "string" ? REMINDER_TIME_RE.exec(r.reminder.time) : null;
  if (!time) return null;
  const lastAt = r.runs?.lastAt;
  const snooze = r.snooze && typeof r.snooze.slot === "string" && Number.isFinite(r.snooze.until) ? r.snooze : null;
  return {
    id: r.id,
    reminder: r.reminder,
    hour: Number(time[1]),
    minute: Number(time[2]),
    createdAt: r.createdAt,
    lastDay: typeof lastAt === "number" && Number.isFinite(lastAt) && lastAt > 0 ? localDay(lastAt, clock) : null,
    snooze,
  };
}

/** Okno zaległości rutyny w dniu `date`: `since` = chwila slotu, `from` = od kiedy zaległa (slot albo koniec
 *  drzemki tego dnia); null, gdy tego dnia nie będzie zaległa. Zaległa w chwili t ⟺ data lokalna t = `date` i t ≥ `from`. */
function windowOn(p: Plan, date: LocalDate, key: string, clock: LocalClock): { since: number; from: number } | null {
  if (!cadenceMatches(p.reminder, isoWeekday(date))) return null;
  const since = clock.at(date, p.hour, p.minute);
  if (p.createdAt >= since) return null;            // zatwierdzona po slocie tego dnia: od następnego
  if (p.lastDay === key) return null;               // tego dnia już uruchomiona (przed slotem albo po nim)
  const from = p.snooze && p.snooze.slot === key && p.snooze.until > since ? p.snooze.until : since;
  return { since, from };
}

/** Data + n dni po kalendarzu (UTC służy tu wyłącznie jako arytmetyka dat, nie jako strefa). */
function addDays(date: LocalDate, n: number): LocalDate {
  const t = new Date(Date.UTC(date.y, date.m - 1, date.d + n));
  return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() };
}
