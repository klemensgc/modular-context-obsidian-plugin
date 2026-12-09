/** Zdarzenie `$exception` usługi: klasa błędu, pochodzenie i nazwy funkcji modularOS. Nic więcej.
 *
 *  - `type` = klasa błędu (typ `error_class`: nazwa z listy wygenerowanej ze źródeł albo `other`).
 *  - `value` = stała z zamkniętej listy, równa pochodzeniu (`origin`). Komunikat błędu (`message`) nie jest czytany
 *    nigdzie w tym pliku: w Node niesie ścieżki, argumenty procesów i stderr.
 *  - Ramki stosu pochodzą wyłącznie z linii `at …` śladu; nazwa funkcji zostaje tylko z listy nazw ze źródeł
 *    (inaczej `<fn>`), plik tylko z listy plików modularOS (inaczej `other`), bez ścieżek.
 *  - Odcisk: sha256(pochodzenie | typ | klasa | trzy górne nazwy funkcji modularOS | trasa albo linia dziennika),
 *    pierwsze 16 znaków. Bez wersji i bez numerów linii: ten sam błąd w kolejnych wydaniach to jeden problem.
 *
 *  Budowa nie rzuca: przy jakimkolwiek kłopocie z odczytem błędu zostaje sama klasa (`other`) bez ramek. */
import { createHash } from "node:crypto";
import { errorClass } from "../logger";
import { logLineNameOf, routeIdOf, SCHEMA, toErrorClass } from "./schema";
import { scrubFrames, type CleanFrame, type Frame } from "./scrub";

export type ExceptionOrigin =
  | "service_uncaught" | "service_rejection" | "route" | "store" | "log" | "judge"
  | "app_handled" | "app_crash" | "board_page" | "installer" | "updater";

/** Pochodzenia z zamkniętej listy schematu (typ `exception_value`). */
export const EXCEPTION_ORIGINS: readonly string[] = SCHEMA.types.exception_value.values ?? [];

export interface ExceptionInput {
  origin: ExceptionOrigin;
  /** Złapany błąd; czytane są wyłącznie `name`, `code` i linie `at …` z `stack`. */
  error?: unknown;
  /** Klasa podana wprost (błąd syntetyczny z linii dziennika); przechodzi przez listę jak każda inna. */
  errorClass?: string;
  handled: boolean;
  /** Błąd bez śladu stosu (linia dziennika). */
  synthetic?: boolean;
  /** Ścieżka trasy lokalnej (do identyfikatora z listy). */
  routePath?: string;
  status?: number;
  /** Nazwa linii dziennika (do nazwy z listy). */
  logLine?: string;
  /** Ramki podane wprost (strona tablicy: plik z zamkniętej listy, linia, kolumna); przechodzą czyściciel ramek. */
  frames?: Frame[];
}

const MAX_STACK_CHARS = 64 * 1024;
const FRAME_LINE = /^\s+at (?:(.+?) \((.*)\)|(.+))$/;
const LOCATION = /^(.*?):(\d{1,7}):(\d{1,6})$/;

/** Linie `at …` śladu stosu → surowe ramki (przed czyszczeniem). Nagłówek śladu (komunikat) jest pomijany:
 *  czytane są tylko linie zaczynające się wcięciem i słowem `at`. */
export function stackFrames(e: unknown): Frame[] {
  let stack: unknown;
  try { stack = (e as { stack?: unknown } | null)?.stack; } catch { return []; }
  if (typeof stack !== "string") return [];
  const out: Frame[] = [];
  for (const line of stack.slice(0, MAX_STACK_CHARS).split("\n")) {
    const m = FRAME_LINE.exec(line);
    if (!m) continue;
    const fn = m[1] !== undefined ? m[1].replace(/ \[as [^\]]*\]$/, "") : "<anonymous>";
    const loc = LOCATION.exec(m[1] !== undefined ? m[2] : m[3]);
    out.push({
      function: fn,
      filename: loc ? loc[1] : "other",
      ...(loc ? { lineno: Number(loc[2]), colno: Number(loc[3]) } : {}),
    });
    if (out.length >= 30) break;
  }
  return out;
}

/** Nazwa klasy błędu (`TypeError`, własna klasa z kodu) z listy albo `other`. */
export function exceptionType(e: unknown): string {
  try {
    const name = (e as { name?: unknown } | null)?.name;
    if (typeof name === "string") return toErrorClass(name);
    const ctor = (e as { constructor?: { name?: unknown } } | null)?.constructor?.name;
    return toErrorClass(typeof ctor === "string" ? ctor : "");
  } catch { return "other"; }
}

/** Klasa do właściwości `error_class`: kod systemowy, gdy jest, inaczej nazwa; z listy albo `other`. */
export function exceptionClass(e: unknown): string {
  try { return toErrorClass(errorClass(e)); } catch { return "other"; }
}

export function exceptionFingerprint(origin: string, type: string, cls: string, frames: CleanFrame[], place: string): string {
  const fns = frames.filter((f) => f.in_app && f.function !== "<fn>").slice(0, 3).map((f) => f.function).join(",");
  return createHash("sha256").update(`${origin}|${type}|${cls}|${fns}|${place}`).digest("hex").slice(0, 16);
}

/** Właściwości zdarzenia `$exception` (bez właściwości wspólnych; te dokłada nadawca). */
export function buildExceptionProperties(i: ExceptionInput): Record<string, unknown> {
  const origin = EXCEPTION_ORIGINS.includes(i.origin) ? i.origin : "log";
  let type = "other", cls = "other", frames: CleanFrame[] = [];
  try {
    if (i.errorClass !== undefined) { type = toErrorClass(i.errorClass); cls = type; }
    else { type = exceptionType(i.error); cls = exceptionClass(i.error); }
    frames = i.synthetic ? [] : scrubFrames(i.frames ?? stackFrames(i.error), "javascript");
  } catch {
    type = "other"; cls = "other"; frames = [];
  }
  const routeId = i.routePath !== undefined ? routeIdOf(i.routePath) : null;
  const logLine = i.logLine !== undefined ? logLineNameOf(i.logLine) : null;
  const item: Record<string, unknown> = { type, value: origin, mechanism: { handled: i.handled, synthetic: !!i.synthetic } };
  if (frames.length) item.stacktrace = { type: "raw", frames };
  const props: Record<string, unknown> = {
    $exception_list: [item],
    $exception_fingerprint: exceptionFingerprint(origin, type, cls, frames, routeId ?? logLine ?? ""),
    origin,
    error_class: cls,
    handled: i.handled,
  };
  if (routeId !== null) props.route_id = routeId;
  if (logLine !== null) props.log_line = logLine;
  if (typeof i.status === "number" && Number.isInteger(i.status) && i.status >= 100 && i.status <= 599) props.status = i.status;
  return props;
}
