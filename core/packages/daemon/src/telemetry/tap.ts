/** Podsłuch dziennika usługi: linia `DockLogger.log` → błąd syntetyczny, zdarzenie albo licznik.
 *
 *  Zasada zamkniętej listy: liczy się wyłącznie nazwa linii z listy wygenerowanej ze źródeł (`lists.generated.json`)
 *  i pojedyncze pola, których wartość przechodzi przez zamknięty zbiór (klasa błędu z listy, dostawca z enuma).
 *  Wszystkie inne pola linii przepadają: bywają ścieżką, nazwą projektu albo sesji.
 *
 *  - Linia, której nazwa kończy się na `.error`, `.failed`, `-failed`, `.corrupt`, `.write-error`, `.read-error`,
 *    staje się błędem syntetycznym (`$exception`, pochodzenie `log`, bez stosu) z nazwą linii i klasą błędu.
 *  - Kilka linii zasila zdarzenia użycia albo liczniki dziennego zdarzenia (tabela `TAP_EVENTS`, `TAP_COUNTERS`).
 *  - Linie samej telemetrii (`tel.*`) są pomijane: zapis kolejki loguje własne porażki i nie może wracać do siebie. */
import { LISTS, toErrorClass } from "./schema";
import type { UsageCounter } from "./counters";

const ERROR_SUFFIX = /(?:\.error|\.failed|-failed|\.corrupt|\.write-error|\.read-error)$/;
/** Pola, pod którymi linie dziennika zapisują klasę błędu (kod systemowy albo nazwę klasy). */
const CLASS_FIELDS = ["code", "error", "err", "cls", "class", "cause"] as const;

export type TapFields = Record<string, string | number | boolean | null | undefined>;

export type TapAction =
  | { kind: "error"; line: string; errorClass: string }
  | { kind: "event"; event: string; properties: Record<string, unknown> }
  | { kind: "count"; counter: UsageCounter };

/** Zdarzenia użycia z linii dziennika: nazwa linii → zdarzenie i stałe właściwości. */
export const TAP_EVENTS: Readonly<Record<string, { event: string; properties: Record<string, unknown> }>> = {
  "remote.passkey.added": { event: "phone_passkey_changed", properties: { action: "added" } },
  "remote.passkey.refused": { event: "phone_passkey_changed", properties: { action: "refused" } },
};

/** Liczniki z linii dziennika. Wartość pola sprawdzana wobec stałego zbioru; nic z linii nie jest kopiowane. */
export const TAP_COUNTERS: Readonly<Record<string, (f: TapFields) => UsageCounter | null>> = {
  "spawn.start": (f) => (f.provider === "codex" ? "sessions_codex" : f.provider === "claude" ? "sessions_claude" : null),
  "glauka.send": (f) => (f.outcome === "sent" ? "glauka_messages" : null),
};

export function isErrorLine(name: string): boolean {
  return ERROR_SUFFIX.test(name);
}

/** Klasa błędu z pól linii: pierwsze pole z listy klas, którego wartość jest na liście ze źródeł; inaczej `other`. */
export function lineErrorClass(fields: TapFields | undefined): string {
  for (const k of CLASS_FIELDS) {
    const v = fields?.[k];
    if (typeof v === "string" && toErrorClass(v) !== "other") return v;
  }
  return "other";
}

/** Linia dziennika → działania telemetrii (pusta lista = nic). Czysta funkcja. */
export function mapLogLine(name: string, fields?: TapFields): TapAction[] {
  if (typeof name !== "string" || name.startsWith("tel.")) return [];
  if (!Object.prototype.hasOwnProperty.call(LISTS.logLines, name)) return [];
  const out: TapAction[] = [];
  if (isErrorLine(name)) out.push({ kind: "error", line: name, errorClass: lineErrorClass(fields) });
  const ev = TAP_EVENTS[name];
  if (ev) out.push({ kind: "event", event: ev.event, properties: { ...ev.properties } });
  const counter = TAP_COUNTERS[name]?.(fields ?? {});
  if (counter) out.push({ kind: "count", counter });
  return out;
}
