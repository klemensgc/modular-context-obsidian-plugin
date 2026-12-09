/** Zdalna konfiguracja telemetrii (ładunek flagi `telemetry-control` z PostHoga). Umie wyłącznie ograniczać.
 *
 *  Ładunek (JSON, wszystkie pola opcjonalne):
 *  `{disable_all, disable_errors, disable_usage, blocked_events: [nazwa…], sample_multiplier: 0..1,
 *    min_version: "x.y.z", exception_transport: "batch" | "single"}`.
 *
 *  Zasady: pole nieobecne albo o złym typie = brak ograniczenia (nigdy „włącz”); `false` w polu wyłączającym
 *  niczego nie zdejmuje z ograniczeń lokalnych; mnożnik próbki powyżej 1 liczy się jak 1; nieznane pola są
 *  pomijane. Złożenie z ograniczeniami lokalnymi (`combine`) bierze zawsze ostrzejszą wartość. Tryb transportu
 *  wyjątków nie otwiera niczego: zmienia tylko adres, pod który idzie zdarzenie już dopuszczone przez bramkę. */
import type { RemoteLimits } from "./gate";
import type { ExceptionTransport } from "./config";
import { EVENTS, narrowPattern } from "./schema";

export interface RemoteControl extends RemoteLimits {
  blockedEvents: string[];
  /** 0..1; 1 = bez zmian. */
  sampleMultiplier: number;
  /** Najniższa wersja usługi, która jeszcze wysyła (null = brak progu). */
  minVersion: string | null;
  exceptionTransport: ExceptionTransport | null;
}

export const NO_REMOTE: RemoteControl = Object.freeze({
  disableAll: false, disableErrors: false, disableUsage: false, blockedEvents: [], sampleMultiplier: 1, minVersion: null, exceptionTransport: null,
}) as RemoteControl;

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);

/** Ładunek flagi (obiekt albo napis JSON) → ograniczenia. Zły ładunek = brak ograniczeń. */
export function parseRemotePayload(raw: unknown): RemoteControl {
  let p: unknown = raw;
  if (typeof p === "string") { try { p = JSON.parse(p); } catch { return { ...NO_REMOTE }; } }
  if (!isObj(p)) return { ...NO_REMOTE };
  const version = narrowPattern("version")!;
  const blocked = Array.isArray(p.blocked_events)
    ? [...new Set(p.blocked_events.filter((e): e is string => typeof e === "string" && EVENTS.has(e)))].slice(0, 200)
    : [];
  const m = p.sample_multiplier;
  return {
    disableAll: p.disable_all === true,
    disableErrors: p.disable_errors === true,
    disableUsage: p.disable_usage === true,
    blockedEvents: blocked,
    sampleMultiplier: typeof m === "number" && Number.isFinite(m) ? Math.min(1, Math.max(0, m)) : 1,
    minVersion: typeof p.min_version === "string" && p.min_version.length <= 24 && version.test(p.min_version) ? p.min_version : null,
    exceptionTransport: p.exception_transport === "batch" || p.exception_transport === "single" ? p.exception_transport : null,
  };
}

/** Odpowiedź `/flags` (v2: `flags.<klucz>.metadata.payload`; starsza: `featureFlagPayloads.<klucz>`) → ograniczenia.
 *  Flaga wyłączona albo nieobecna = brak ograniczeń. */
export function parseFlagsResponse(body: unknown, flag: string): RemoteControl {
  if (!isObj(body)) return { ...NO_REMOTE };
  const v2 = isObj(body.flags) ? body.flags[flag] : undefined;
  if (isObj(v2)) {
    if (v2.enabled !== true) return { ...NO_REMOTE };
    const meta = isObj(v2.metadata) ? v2.metadata : {};
    return parseRemotePayload(meta.payload);
  }
  const v1 = isObj(body.featureFlagPayloads) ? body.featureFlagPayloads[flag] : undefined;
  return v1 === undefined ? { ...NO_REMOTE } : parseRemotePayload(v1);
}

/** Porównanie wersji `x.y.z(-tag.n)`: -1, 0, 1. Wersja z dopiskiem jest niższa od tej samej bez dopisku. */
export function compareVersions(a: string, b: string): number {
  const parse = (v: string) => {
    const [main, pre] = v.split("-", 2);
    const nums = main.split(".").map((x) => Number(x));
    while (nums.length < 3) nums.push(0);
    const preNum = pre ? Number(pre.split(".")[1] ?? 0) : Infinity;
    return { nums, pre: pre ? pre.split(".")[0] : null, preNum };
  };
  const x = parse(a), y = parse(b);
  for (let i = 0; i < 3; i++) if (x.nums[i] !== y.nums[i]) return x.nums[i] < y.nums[i] ? -1 : 1;
  if (x.pre === y.pre) return x.preNum === y.preNum ? 0 : x.preNum < y.preNum ? -1 : 1;
  if (x.pre === null) return 1;
  if (y.pre === null) return -1;
  return x.pre < y.pre ? -1 : 1;
}

/** Złożenie ograniczeń: zawsze ostrzejsza wartość. Wersja usługi poniżej progu = wyłączenie wszystkiego. */
export function combine(local: RemoteControl, remote: RemoteControl, serviceVersion: string | null): RemoteControl {
  const belowMin = (min: string | null) => min !== null && (serviceVersion === null || compareVersions(serviceVersion, min) < 0);
  const minVersion = [local.minVersion, remote.minVersion].filter((v): v is string => v !== null)
    .sort(compareVersions).pop() ?? null;
  return {
    disableAll: local.disableAll || remote.disableAll || belowMin(minVersion),
    disableErrors: !!(local.disableErrors || remote.disableErrors),
    disableUsage: !!(local.disableUsage || remote.disableUsage),
    blockedEvents: [...new Set([...local.blockedEvents, ...remote.blockedEvents])],
    sampleMultiplier: Math.min(local.sampleMultiplier, remote.sampleMultiplier, 1),
    minVersion,
    exceptionTransport: remote.exceptionTransport ?? local.exceptionTransport,
  };
}
