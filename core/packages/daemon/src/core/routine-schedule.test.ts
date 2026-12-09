import test from "node:test";
import assert from "node:assert/strict";
import {
  cadenceMatches, dayKey, dueRoutines, endOfLocalDay, isoWeekday, localDay, nextDueAt, snoozeFor,
  systemClock, type Due, type LocalClock, type LocalDate,
} from "./routine-schedule";

// Kształt rutyny z `routines.json` (spec D2 v2 §5.1). Tablice tego typu idą do harmonogramu bez rzutowania:
// `tsc --noEmit` pilnuje, że typ wejścia harmonogramu pasuje strukturalnie do magazynu (WP1-E4).
interface SpecRoutine {
  id: string;
  title: string;
  projectId: string;
  projectLabel: string;
  template: string;
  templateRev: string;
  placeholders: { name: string; label: string; example: string; last?: string }[];
  mode: "default" | "acceptEdits" | "plan";
  trigger: "manual" | "reminder";
  reminder: { cadence: "daily" | "weekdays" | "weekly"; weekday?: number; time: string } | null;
  enabled: boolean;
  fp: string;
  createdAt: number;
  updatedAt: number;
  from: { kind: "proposal" | "manual"; evidence: number[]; textFps: string[] };
  runs: { count: number; lastAt?: number; lastTaskId?: string };
  snooze?: { slot: string; until: number };
  notified?: { slot: string };
}

const CREATED = Date.UTC(2026, 0, 1);
let seq = 0;
function rt(over: Partial<SpecRoutine> = {}): SpecRoutine {
  seq++;
  return {
    id: `rt_${String(seq).padStart(12, "0")}`, title: "Przegląd", projectId: "p_00000001", projectLabel: "proj",
    template: "Zrób przegląd.", templateRev: "000000000000", placeholders: [], mode: "default",
    trigger: "reminder", reminder: { cadence: "daily", time: "09:00" }, enabled: true, fp: "0".repeat(12),
    createdAt: CREATED, updatedAt: CREATED, from: { kind: "manual", evidence: [], textFps: [] }, runs: { count: 0 },
    ...over,
  };
}
const daily = (time: string, over: Partial<SpecRoutine> = {}) => rt({ reminder: { cadence: "daily", time }, ...over });

// Zegar UTC: deterministyczny, bez strefy — do reguł niezależnych od DST.
const utc: LocalClock = {
  dateOf(ms) { const t = new Date(ms); return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }; },
  at(date, hour, minute) { return Date.UTC(date.y, date.m - 1, date.d, hour, minute); },
};
const U = (y: number, m: number, d: number, h = 0, mi = 0) => Date.UTC(y, m - 1, d, h, mi);
const Z = (iso: string) => Date.parse(iso);
const H = 3_600_000;

// ── reguły (zegar UTC) ────────────────────────────────────────────────────────────────────────────

test("schedule: daily przed godziną → brak, od slotu do północy → zaległa, o północy slot wygasa", () => {
  const r = daily("09:00");
  assert.deepEqual(dueRoutines([r], U(2026, 10, 20, 8, 59), utc), []);
  const due: Due[] = [{ id: r.id, slot: "2026-10-20", since: U(2026, 10, 20, 9) }];
  assert.deepEqual(dueRoutines([r], U(2026, 10, 20, 9), utc), due);
  assert.deepEqual(dueRoutines([r], U(2026, 10, 20, 23, 59), utc), due);
  assert.deepEqual(dueRoutines([r], U(2026, 10, 21, 0, 0), utc), [], "nowy dzień, slot przed godziną");
  assert.deepEqual(dueRoutines([r], U(2026, 10, 21, 9), utc), [{ id: r.id, slot: "2026-10-21", since: U(2026, 10, 21, 9) }]);
});

test("schedule: demon wyłączony o 9:00, włączony o 11:00 → zaległa od 11:00 z since = 9:00", () => {
  const r = daily("09:00");
  assert.deepEqual(dueRoutines([r], U(2026, 10, 20, 11), utc), [{ id: r.id, slot: "2026-10-20", since: U(2026, 10, 20, 9) }]);
});

test("schedule: weekdays = pon–pt; weekly po dniu ISO (pon = 1, nd = 7)", () => {
  const wd = rt({ reminder: { cadence: "weekdays", time: "08:15" } });
  const mon = rt({ reminder: { cadence: "weekly", weekday: 1, time: "08:15" } });
  const sun = rt({ reminder: { cadence: "weekly", weekday: 7, time: "08:15" } });
  const ids = (d: number) => dueRoutines([wd, mon, sun], U(2026, 10, d, 12), utc).map((x) => x.id);
  assert.deepEqual(ids(19), [wd.id, mon.id], "19.10.2026 = poniedziałek");
  assert.deepEqual(ids(20), [wd.id]);
  assert.deepEqual(ids(23), [wd.id], "piątek");
  assert.deepEqual(ids(24), [], "sobota");
  assert.deepEqual(ids(25), [sun.id], "niedziela: getDay() === 0 → 7");
  assert.equal(isoWeekday({ y: 2026, m: 10, d: 25 }), 7);
  assert.equal(isoWeekday({ y: 2026, m: 10, d: 19 }), 1);
  assert.equal(cadenceMatches({ cadence: "weekly", weekday: 0, time: "09:00" }, 7), false);
});

test("schedule: wyłączona, ręczna, bez reminder, zły czas, nieznany rytm, weekly bez dnia → nigdy", () => {
  const now = U(2026, 10, 20, 12);
  const never = [
    daily("09:00", { enabled: false }),
    rt({ trigger: "manual", reminder: null }),
    rt({ trigger: "reminder", reminder: null }),
    daily("9:00"), daily("24:00"), daily("09:60"), daily(""),
    rt({ reminder: { cadence: "monthly" as "daily", time: "09:00" } }),
    rt({ reminder: { cadence: "weekly", time: "09:00" } }),
    rt({ reminder: { cadence: "weekly", weekday: 8, time: "09:00" } }),
  ];
  assert.deepEqual(dueRoutines(never, now, utc), []);
  assert.equal(nextDueAt(never, now, utc), null);
});

test("schedule: uruchomiona dziś (przed godziną albo po slocie) → brak; wczoraj → zaległa", () => {
  const before = daily("09:00", { runs: { count: 1, lastAt: U(2026, 10, 20, 7) } });
  const after = daily("09:00", { runs: { count: 1, lastAt: U(2026, 10, 20, 9, 30) } });
  const yesterday = daily("09:00", { runs: { count: 1, lastAt: U(2026, 10, 19, 23, 59) } });
  assert.deepEqual(dueRoutines([before, after, yesterday], U(2026, 10, 20, 10), utc).map((x) => x.id), [yesterday.id]);
  assert.equal(nextDueAt([before], U(2026, 10, 20, 8), utc), U(2026, 10, 21, 9), "dziś już uruchomiona → jutro");
});

test("schedule: zatwierdzona po dzisiejszym slocie (albo dokładnie w nim) → od jutra; przed slotem → dziś", () => {
  const late = daily("09:00", { createdAt: U(2026, 10, 20, 9, 30) });
  const exact = daily("09:00", { createdAt: U(2026, 10, 20, 9) });
  const early = daily("09:00", { createdAt: U(2026, 10, 20, 8, 59) });
  assert.deepEqual(dueRoutines([late, exact, early], U(2026, 10, 20, 10), utc).map((x) => x.id), [early.id]);
  assert.deepEqual(dueRoutines([late, exact], U(2026, 10, 21, 9), utc).map((x) => x.id), [late.id, exact.id]);
  assert.equal(nextDueAt([late], U(2026, 10, 20, 10), utc), U(2026, 10, 21, 9));
});

test("schedule: „Za godzinę” chowa do now + 1 h, „Pomiń dziś” do północy; drzemka innego dnia nie działa", () => {
  const now = U(2026, 10, 20, 9, 10);
  const hour = snoozeFor("hour", now, utc);
  assert.deepEqual(hour, { slot: "2026-10-20", until: U(2026, 10, 20, 10, 10) });
  const today = snoozeFor("today", now, utc);
  assert.deepEqual(today, { slot: "2026-10-20", until: U(2026, 10, 21) });
  assert.equal(endOfLocalDay(now, utc), U(2026, 10, 21));

  const a = daily("09:00", { snooze: hour });
  assert.deepEqual(dueRoutines([a], U(2026, 10, 20, 10, 9), utc), []);
  assert.deepEqual(dueRoutines([a], U(2026, 10, 20, 10, 10), utc), [{ id: a.id, slot: "2026-10-20", since: U(2026, 10, 20, 9) }]);
  assert.equal(nextDueAt([a], now, utc), U(2026, 10, 20, 10, 10), "koniec drzemki = chwila budzenia");

  const b = daily("09:00", { snooze: today });
  assert.deepEqual(dueRoutines([b], U(2026, 10, 20, 23, 59), utc), []);
  assert.deepEqual(dueRoutines([b], U(2026, 10, 21, 9), utc).map((x) => x.slot), ["2026-10-21"]);
  assert.equal(nextDueAt([b], now, utc), U(2026, 10, 21, 9), "„Pomiń dziś” nie budzi o północy");

  const stale = daily("09:00", { snooze: { slot: "2026-10-19", until: U(2026, 10, 21) } });
  assert.deepEqual(dueRoutines([stale], U(2026, 10, 20, 9), utc).map((x) => x.id), [stale.id]);

  // Drzemka skończyła się przed slotem (np. godzina przypomnienia zmieniona po „Za godzinę”): slot nadal rządzi.
  const moved = daily("11:00", { snooze: hour });
  assert.deepEqual(dueRoutines([moved], U(2026, 10, 20, 10, 30), utc), []);
  assert.deepEqual(dueRoutines([moved], U(2026, 10, 20, 11), utc).map((x) => x.since), [U(2026, 10, 20, 11)]);
  assert.equal(nextDueAt([moved], U(2026, 10, 20, 10, 30), utc), U(2026, 10, 20, 11));

  const late = snoozeFor("hour", U(2026, 10, 20, 23, 30), utc);
  const c = daily("09:00", { snooze: late });
  assert.deepEqual(dueRoutines([c], U(2026, 10, 21, 0, 15), utc), [], "drzemka przez północ: wczorajszy slot wygasł, dzisiejszy jeszcze nie");
  assert.equal(nextDueAt([c], U(2026, 10, 20, 23, 30), utc), U(2026, 10, 21, 9));
});

test("nextDueAt: null bez przypomnień; najbliższy slot ze wszystkich; ściśle po now; weekdays/weekly przez weekend", () => {
  const now = U(2026, 10, 20, 8);
  assert.equal(nextDueAt([], now, utc), null);
  assert.equal(nextDueAt([rt({ trigger: "manual", reminder: null }), daily("09:00", { enabled: false })], now, utc), null);
  assert.equal(nextDueAt([daily("10:00"), daily("09:00"), daily("07:00")], now, utc), U(2026, 10, 20, 9));
  assert.equal(nextDueAt([daily("09:00")], U(2026, 10, 20, 9), utc), U(2026, 10, 21, 9), "dokładnie w slocie: już zaległa");
  const wd = rt({ reminder: { cadence: "weekdays", time: "09:00" } });
  assert.equal(nextDueAt([wd], U(2026, 10, 23, 9, 30), utc), U(2026, 10, 26, 9), "piątek po slocie → poniedziałek");
  const mon = rt({ reminder: { cadence: "weekly", weekday: 1, time: "09:00" } });
  assert.equal(nextDueAt([mon], U(2026, 10, 19, 9), utc), U(2026, 10, 26, 9), "weekly: +7 dni");
  assert.equal(nextDueAt([daily("00:00")], U(2026, 12, 31, 12), utc), U(2027, 1, 1), "przez koniec roku");
  assert.deepEqual(dueRoutines([daily("09:00")], Number.NaN, utc), []);
  assert.equal(nextDueAt([daily("09:00")], Number.NaN, utc), null);
});

test("schedule: dayKey/localDay z zerami wiodącymi", () => {
  assert.equal(dayKey({ y: 2026, m: 3, d: 9 }), "2026-03-09");
  assert.equal(localDay(U(2026, 1, 2, 23, 59), utc), "2026-01-02");
});

// ── DST Europe/Warsaw 2026: 29.03 (02:00 CET → 03:00 CEST, luka) i 25.10 (03:00 CEST → 02:00 CET, powtórka) ──

/** Zegar strefy przez Intl (bez `process.env.TZ`), semantyka `at` jak `new Date(y, m-1, d, h, mi)`. */
function zoneClock(timeZone: string): LocalClock {
  const fmt = new Intl.DateTimeFormat("en-US", {
    timeZone, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric",
  });
  const wall = (ms: number) => {
    const p: Record<string, number> = {};
    for (const part of fmt.formatToParts(ms)) if (part.type !== "literal") p[part.type] = Number(part.value);
    return p;
  };
  const offset = (ms: number) => {
    const p = wall(ms);
    return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(ms / 1000) * 1000;
  };
  const memo = new Map<string, number>();
  return {
    dateOf(ms) { const p = wall(ms); return { y: p.year, m: p.month, d: p.day }; },
    at(date, hour, minute) {
      const k = `${date.y}-${date.m}-${date.d}-${hour}-${minute}`;
      const hit = memo.get(k);
      if (hit !== undefined) return hit;
      const w = Date.UTC(date.y, date.m - 1, date.d, hour, minute);
      const before = offset(w - 86_400_000);
      const after = offset(w + 86_400_000);
      const valid = [w - before, w - after].filter((t) => offset(t) === w - t).sort((a, b) => a - b);
      const t = valid.length ? valid[0] : w - before; // luka: przesunięcie sprzed zmiany = w przód o długość luki
      memo.set(k, t);
      return t;
    },
  };
}

function warsawIntl(): LocalClock | string {
  try {
    const c = zoneClock("Europe/Warsaw");
    const ok = c.at({ y: 2026, m: 3, d: 28 }, 12, 0) === Z("2026-03-28T11:00Z") && c.at({ y: 2026, m: 3, d: 29 }, 12, 0) === Z("2026-03-29T10:00Z");
    return ok ? c : "Intl nie zna reguł Europe/Warsaw (small-icu?)";
  } catch {
    return "Intl bez stref czasowych (small-icu?)";
  }
}

/** `process.env.TZ` przełącza strefę w locie (Node ≥13)? Sprawdzane przesunięciami po obu stronach obu zmian. */
function tzIsWarsaw(): boolean {
  const off = (m: number, d: number) => new Date(2026, m - 1, d, 12).getTimezoneOffset();
  return off(3, 28) === -60 && off(3, 29) === -120 && off(10, 24) === -120 && off(10, 25) === -60;
}

const D = (y: number, m: number, d: number): LocalDate => ({ y, m, d });

/** Scenariusze DST; `clock === undefined` → domyślny `systemClock` (ścieżka produkcyjna). */
async function warsawCases(t: test.TestContext, clock: LocalClock | undefined): Promise<void> {
  const due = (rs: SpecRoutine[], now: number) => dueRoutines(rs, now, clock);
  const next = (rs: SpecRoutine[], now: number) => nextDueAt(rs, now, clock);

  await t.test("29.03 luka: 02:30 → 03:30 CEST (01:30Z), nie ginie; 02:00 i 03:00 → ta sama chwila", () => {
    const r = daily("02:30");
    assert.deepEqual(due([r], Z("2026-03-29T01:29:59.999Z")), []);
    assert.deepEqual(due([r], Z("2026-03-29T01:30Z")), [{ id: r.id, slot: "2026-03-29", since: Z("2026-03-29T01:30Z") }]);
    assert.equal(next([r], Z("2026-03-28T23:30Z")), Z("2026-03-29T01:30Z"));
    const two = daily("02:00"), three = daily("03:00");
    assert.deepEqual(due([two, three], Z("2026-03-29T01:00Z")).map((x) => x.since), [Z("2026-03-29T01:00Z"), Z("2026-03-29T01:00Z")]);
    assert.deepEqual(due([two, three], Z("2026-03-29T00:59Z")), []);
  });

  await t.test("29.03 doba 23 h: 09:00 → 07:00Z (dzień wcześniej 08:00Z), następny slot po 23 h", () => {
    const r = daily("09:00");
    assert.deepEqual(due([r], Z("2026-03-28T08:00Z")).map((x) => x.since), [Z("2026-03-28T08:00Z")]);
    assert.equal(next([r], Z("2026-03-28T08:00Z")), Z("2026-03-29T07:00Z"));
    assert.deepEqual(due([r], Z("2026-03-29T06:59Z")), []);
    assert.deepEqual(due([r], Z("2026-03-29T07:00Z")).map((x) => x.slot), ["2026-03-29"]);
    assert.deepEqual(due([r], Z("2026-03-29T21:59Z")).map((x) => x.slot), ["2026-03-29"], "23:59 CEST");
    assert.deepEqual(due([r], Z("2026-03-29T22:00Z")), [], "00:00 CEST 30.03: slot wygasł");
  });

  await t.test("29.03 „Pomiń dziś” do 00:00 CEST 30.03 (22:00Z), doba ma 23 h", () => {
    const s = snoozeFor("today", Z("2026-03-29T08:00Z"), clock);
    assert.deepEqual(s, { slot: "2026-03-29", until: Z("2026-03-29T22:00Z") });
    assert.equal(endOfLocalDay(Z("2026-03-29T08:00Z"), clock) - (clock ?? systemClock).at(D(2026, 3, 29), 0, 0), 23 * H);
    const r = daily("09:00", { snooze: s });
    assert.deepEqual(due([r], Z("2026-03-29T21:59Z")), []);
    assert.equal(next([r], Z("2026-03-29T08:00Z")), Z("2026-03-30T07:00Z"));
  });

  await t.test("25.10 powtórka: 02:30 = pierwsze wystąpienie (00:30Z), jeden slot przez obie 02:30", () => {
    const r = daily("02:30");
    const one: Due[] = [{ id: r.id, slot: "2026-10-25", since: Z("2026-10-25T00:30Z") }];
    assert.deepEqual(due([r], Z("2026-10-25T00:29Z")), []);
    assert.deepEqual(due([r], Z("2026-10-25T00:30Z")), one);
    assert.deepEqual(due([r], Z("2026-10-25T01:30Z")), one, "druga 02:30 (CET) nie zaczyna nowego slotu");
    assert.equal(next([r], Z("2026-10-24T23:00Z")), Z("2026-10-25T00:30Z"));
    assert.equal(next([r], Z("2026-10-25T00:30Z")), Z("2026-10-26T01:30Z"), "jutro 02:30 CET, po 25 h");
  });

  await t.test("25.10: uruchomiona o pierwszej 02:45 → przy drugiej 02:30 brak; zatwierdzona o drugiej 02:40 → od jutra", () => {
    const ran = daily("02:30", { runs: { count: 1, lastAt: Z("2026-10-25T00:45Z") } });
    assert.deepEqual(due([ran], Z("2026-10-25T01:30Z")), []);
    assert.equal(next([ran], Z("2026-10-25T01:30Z")), Z("2026-10-26T01:30Z"));
    const fresh = daily("02:30", { createdAt: Z("2026-10-25T01:40Z") });
    assert.deepEqual(due([fresh], Z("2026-10-25T01:45Z")), []);
    assert.deepEqual(due([fresh], Z("2026-10-26T01:30Z")).map((x) => x.slot), ["2026-10-26"]);
  });

  await t.test("25.10 doba 25 h: 09:00 → 08:00Z (dzień wcześniej 07:00Z), następny slot po 25 h", () => {
    const r = daily("09:00");
    assert.equal(next([r], Z("2026-10-24T07:00Z")), Z("2026-10-25T08:00Z"));
    assert.deepEqual(due([r], Z("2026-10-25T07:59Z")), [], "08:59 CET — „+24 h” dałoby tu fałszywy slot");
    assert.deepEqual(due([r], Z("2026-10-25T08:00Z")).map((x) => x.since), [Z("2026-10-25T08:00Z")]);
  });

  await t.test("25.10 „Pomiń dziś” do 00:00 CET 26.10 (23:00Z), doba 25 h; „Za godzinę” = godzina rzeczywista", () => {
    const today = snoozeFor("today", Z("2026-10-25T10:00Z"), clock);
    assert.deepEqual(today, { slot: "2026-10-25", until: Z("2026-10-25T23:00Z") });
    assert.equal(today.until - (clock ?? systemClock).at(D(2026, 10, 25), 0, 0), 25 * H);
    const hour = snoozeFor("hour", Z("2026-10-25T00:45Z"), clock);
    assert.deepEqual(hour, { slot: "2026-10-25", until: Z("2026-10-25T01:45Z") });
    const r = daily("02:30", { snooze: hour });
    assert.deepEqual(due([r], Z("2026-10-25T01:44Z")), []);
    assert.deepEqual(due([r], Z("2026-10-25T01:45Z")), [{ id: r.id, slot: "2026-10-25", since: Z("2026-10-25T00:30Z") }]);
    assert.equal(next([r], Z("2026-10-25T00:45Z")), Z("2026-10-25T01:45Z"));
  });

  await t.test("25.10 weekly niedziela 02:30 → następna 01.11 02:30 CET", () => {
    const r = rt({ reminder: { cadence: "weekly", weekday: 7, time: "02:30" } });
    assert.deepEqual(due([r], Z("2026-10-25T00:30Z")).map((x) => x.id), [r.id]);
    assert.equal(next([r], Z("2026-10-25T00:30Z")), Z("2026-11-01T01:30Z"));
  });

  await t.test("wyrocznia: skan co 5 min obu weekendów DST — jedno pojawienie na slot, nextDueAt = pierwsze pojawienie", () => {
    oracle(clock ?? systemClock, clock, D(2026, 3, 27), D(2026, 3, 31), "2026-03-29");
    oracle(clock ?? systemClock, clock, D(2026, 10, 23), D(2026, 10, 27), "2026-10-25");
  });
}

/** Skanuje [from 00:00, to 00:00) co 5 min (wszystkie zdarzenia leżą na pełnych kwadransach): każda para
 *  (id, slot) pojawia się dokładnie raz (bez migotania w powtórzonej godzinie), sloty w luce nie giną,
 *  a `nextDueAt(now)` w siatce co 15 min równa się pierwszemu pojawieniu po `now`. */
function oracle(ref: LocalClock, clock: LocalClock | undefined, from: LocalDate, to: LocalDate, dstDay: string): void {
  const dst = dstDay.split("-").map(Number);
  const dstDate = D(dst[0], dst[1], dst[2]);
  const at215 = ref.at(dstDate, 2, 15);
  const set: { r: SpecRoutine; pairs: number }[] = [
    { r: daily("02:00"), pairs: 4 }, { r: daily("02:30"), pairs: 4 }, { r: daily("03:00"), pairs: 4 },
    { r: daily("09:00"), pairs: 4 }, { r: daily("23:45"), pairs: 4 },
    { r: rt({ reminder: { cadence: "weekdays", time: "08:15" } }), pairs: 2 },   // pt + pon
    { r: rt({ reminder: { cadence: "weekly", weekday: 7, time: "02:45" } }), pairs: 1 },
    { r: rt({ reminder: { cadence: "weekly", weekday: 1, time: "00:00" } }), pairs: 1 },
    { r: daily("02:15", { snooze: { slot: dstDay, until: at215 + H } }), pairs: 4 },
    { r: daily("10:00", { snooze: { slot: dstDay, until: ref.at(D(dst[0], dst[1], dst[2] + 1), 0, 0) } }), pairs: 3 },
  ];
  const rs = set.map((x) => x.r);
  const start = ref.at(from, 0, 0);
  const end = ref.at(to, 0, 0);
  const step = 5 * 60_000;
  const appear: number[] = [];
  const seen = new Map<string, number>();
  let prev = new Set(dueRoutines(rs, start - step, clock).map((x) => `${x.id}|${x.slot}`));
  for (let now = start; now < end; now += step) {
    const list = dueRoutines(rs, now, clock);
    const cur = new Set<string>();
    for (const x of list) {
      assert.equal(x.slot, localDay(now, ref), "slot = data lokalna chwili");
      const k = `${x.id}|${x.slot}`;
      cur.add(k);
      if (!prev.has(k)) {
        appear.push(now);
        seen.set(k, (seen.get(k) ?? 0) + 1);
      }
    }
    prev = cur;
  }
  for (const { r, pairs } of set) {
    const mine = [...seen.entries()].filter(([k]) => k.startsWith(`${r.id}|`));
    assert.equal(mine.length, pairs, `${r.reminder?.cadence} ${r.reminder?.time}: liczba slotów w oknie ${dstDay}`);
    for (const [k, n] of mine) assert.equal(n, 1, `${k}: slot pojawia się raz (bez migotania)`);
  }
  for (let now = start; now < end; now += 3 * step) {
    const expected = appear.find((a) => a > now);
    const got = nextDueAt(rs, now, clock);
    if (expected !== undefined) assert.equal(got, expected, `nextDueAt(${new Date(now).toISOString()})`);
    else assert.ok(got === null || got >= end, `nextDueAt(${new Date(now).toISOString()}) poza oknem`);
  }
}

const intl = warsawIntl();

test("DST Europe/Warsaw 2026 — zegar wstrzyknięty (Intl, bez process.env.TZ)", { skip: typeof intl === "string" ? intl : false }, async (t) => {
  await warsawCases(t, intl as LocalClock);
});

test("DST Europe/Warsaw 2026 — process.env.TZ + systemClock (ścieżka domyślna)", async (t) => {
  const prev = process.env.TZ;
  process.env.TZ = "Europe/Warsaw";
  try {
    if (!tzIsWarsaw()) { t.skip("process.env.TZ nie przełącza strefy w tym Node — zostaje zegar wstrzyknięty"); return; }
    if (typeof intl !== "string") {
      await t.test("systemClock zgodny z zegarem Intl w obie doby zmiany czasu (co 30 min, także luka i powtórka)", () => {
        for (const day of [D(2026, 3, 28), D(2026, 3, 29), D(2026, 3, 30), D(2026, 10, 24), D(2026, 10, 25), D(2026, 10, 26)]) {
          for (let h = 0; h < 24; h++) for (const mi of [0, 30]) assert.equal(systemClock.at(day, h, mi), intl.at(day, h, mi), `${dayKey(day)} ${h}:${mi}`);
          const s = systemClock.at(day, 0, 0);
          for (let ms = s; ms < s + 25 * H; ms += 15 * 60_000) assert.deepEqual(systemClock.dateOf(ms), intl.dateOf(ms));
        }
      });
    }
    await warsawCases(t, undefined);
  } finally {
    if (prev === undefined) delete process.env.TZ;
    else process.env.TZ = prev;
  }
});
