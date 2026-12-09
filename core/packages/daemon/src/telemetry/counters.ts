/** Liczniki usługi do dziennego zdarzenia `heartbeat_daily`: błędy połykane w wybranych miejscach kodu i rzeczy
 *  częste (przebiegi sędziego, sesje agentów, wiadomości Glauki), które nie są osobnymi zdarzeniami.
 *
 *  Licznik to sama liczba pod stałym identyfikatorem z kodu. Miejsce wołające nie podaje niczego więcej (bez
 *  błędu, bez nazwy sesji), więc tą drogą nie wychodzi żadna treść. Stan żyje w pamięci procesu; dzienne zdarzenie
 *  zabiera go i zeruje (`takeCounters`). Bez telemetrii (pusty token) liczniki rosną w pamięci i nigdzie nie idą. */

/** Miejsca, w których błąd jest celowo połykany, ale jego liczba mówi coś o zdrowiu produktu. */
export const SWALLOWED_SITES = [
  "judge.screen",
  "judge.condense",
  "judge.run",
  "judge.save",
  "board.journal",
  "board.reconcile",
  "hello.followup",
  "telemetry.heartbeat",
] as const;
export type SwallowedSite = typeof SWALLOWED_SITES[number];

/** Liczniki rzeczy częstych; nazwy są polami `heartbeat_daily`. */
export const USAGE_COUNTERS = ["sessions_claude", "sessions_codex", "questions_answered", "glauka_messages", "judge_runs", "judge_failures"] as const;
export type UsageCounter = typeof USAGE_COUNTERS[number];

const swallowed = new Map<SwallowedSite, number>();
const usage = new Map<UsageCounter, number>();
const LIMIT = 1_000_000;

/** Błąd połknięty w miejscu `site`. Nie rzuca. */
export function noteSwallowed(site: SwallowedSite): void {
  if (!(SWALLOWED_SITES as readonly string[]).includes(site)) return;
  swallowed.set(site, Math.min(LIMIT, (swallowed.get(site) ?? 0) + 1));
}

/** Jedno wystąpienie rzeczy częstej. Nie rzuca. */
export function noteCount(name: UsageCounter): void {
  if (!(USAGE_COUNTERS as readonly string[]).includes(name)) return;
  usage.set(name, Math.min(LIMIT, (usage.get(name) ?? 0) + 1));
}

export interface CounterSnapshot { swallowed: Record<string, number>; swallowedTotal: number; usage: Record<UsageCounter, number> }

/** Stan liczników od ostatniego odczytu; zeruje je. */
export function takeCounters(): CounterSnapshot {
  const out: CounterSnapshot = {
    swallowed: Object.fromEntries(swallowed),
    swallowedTotal: [...swallowed.values()].reduce((a, b) => a + b, 0),
    usage: Object.fromEntries(USAGE_COUNTERS.map((k) => [k, usage.get(k) ?? 0])) as Record<UsageCounter, number>,
  };
  swallowed.clear();
  usage.clear();
  return out;
}

/** Odczyt bez zerowania (testy, status). */
export function peekCounters(): CounterSnapshot {
  return {
    swallowed: Object.fromEntries(swallowed),
    swallowedTotal: [...swallowed.values()].reduce((a, b) => a + b, 0),
    usage: Object.fromEntries(USAGE_COUNTERS.map((k) => [k, usage.get(k) ?? 0])) as Record<UsageCounter, number>,
  };
}
