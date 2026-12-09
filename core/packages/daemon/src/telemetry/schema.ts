/** Schemat telemetrii (core/packages/shared/telemetry/schema.json) i listy wygenerowane ze źródeł
 *  (lists.generated.json, scripts/gen-telemetry-lists.mjs) jako typowane stałe. Jedno źródło prawdy:
 *  walidator, czyściciel, filtr linii dziennika i generator tabeli czytają tylko stąd. */
import schemaJson from "../../../shared/telemetry/schema.json";
import listsJson from "./lists.generated.json";
import swiftListsJson from "./lists.swift.json";

export type BaseSpec =
  | { type: "enum"; values: string[] }
  | { type: "enum_set"; values: string[] }
  | { type: "bool" }
  | { type: "int"; min: number; max: number }
  | { type: "number"; min: number; max: number }
  | { type: "const"; value: unknown }
  | { type: "count_bucket" }
  | { type: "duration_bucket" };
/** Odwołanie do typu wąskiego albo struktury po nazwie. */
export type NamedSpec = { type: string };
export type PropSpec = BaseSpec | NamedSpec;

export interface NarrowType {
  kind: "pattern" | "generated" | "enum" | "pattern_set" | "text" | "struct";
  pattern?: string;
  maxLength?: number;
  maxItems?: number;
  /** Sztywny wzorzec (uuid, skrót commita, odcisk, numer zgłoszenia, czas): reguła entropii go nie dotyczy. */
  fixed?: boolean;
  list?: "errorClasses" | "functionNames" | "routes" | "logLines";
  fallback?: string;
  values?: string[];
  fields: string[];
  note?: string;
}

export interface DynamicProperty { prefix: string; suffix: "uuid_hex"; type: PropSpec }

export interface EventDef {
  name: string;
  class: "A" | "K" | "S";
  senders: string[];
  description: string;
  properties: Record<string, PropSpec>;
  dynamicProperties?: DynamicProperty[];
  sample: number;
  since: number;
  deprecated: boolean;
}

export interface Schema {
  schema_version: number;
  notice_version: number;
  buckets: { duration: string[]; count: string[] };
  base_types: string[];
  spaced_event_names: string[];
  types: Record<string, NarrowType>;
  structs: Record<string, unknown>;
  common: Record<string, PropSpec>;
  events: EventDef[];
}

export interface GeneratedLists {
  sources: number;
  logLines: Record<string, Record<string, string[]>>;
  functionNames: string[];
  errorClasses: string[];
  /** Trasy lokalne usługi (`/api/…` jako stała w kodzie) w postaci identyfikatora: bez ukośnika na początku,
   *  pozostałe ukośniki zamienione na kropki. */
  routes: string[];
}

/** Listy z kodu aplikacji Swift (`gen-telemetry-lists.mjs --swift`): nazwy funkcji do ramek raportu awarii i klasy
 *  błędów aplikacji (typy z kodu, typy biblioteki Swift, domeny Apple, typy wyjątków i sygnały raportu awarii).
 *  Nieaktualny plik jest bezpieczny: nowa nazwa staje się `<fn>`, nowy typ błędu `other`. */
export interface SwiftLists { swiftSources: number; functionNames: string[]; errorClasses: string[] }

export const SCHEMA = schemaJson as unknown as Schema;
export const LISTS = listsJson as unknown as GeneratedLists;
export const SWIFT_LISTS = swiftListsJson as unknown as SwiftLists;

export const EVENTS: ReadonlyMap<string, EventDef> = new Map(SCHEMA.events.map((e) => [e.name, e]));
/** Klasy błędów i nazwy funkcji usługi (kod TypeScript). */
export const ERROR_CLASSES: ReadonlySet<string> = new Set(LISTS.errorClasses);
export const FUNCTION_NAMES: ReadonlySet<string> = new Set(LISTS.functionNames);
/** To samo dla aplikacji (kod Swift), osobno: nazwa z jednego języka nie przechodzi w zdarzeniu albo ramce drugiego. */
export const APP_ERROR_CLASSES: ReadonlySet<string> = new Set(SWIFT_LISTS.errorClasses);
export const APP_FUNCTION_NAMES: ReadonlySet<string> = new Set(SWIFT_LISTS.functionNames);
export const ROUTE_IDS: ReadonlySet<string> = new Set(LISTS.routes);

/** Lista klas błędów dla nadawcy zdarzenia: aplikacja ma własną, reszta (usługa, strona tablicy, instalator,
 *  aktualizator) listę usługi. */
export function errorClassesFor(src: string | undefined): ReadonlySet<string> {
  return src === "app" ? APP_ERROR_CLASSES : ERROR_CLASSES;
}

/** Lista nazw funkcji dla języka ramki: `swift` = aplikacja, reszta = usługa. */
export function functionNamesFor(lang: string | undefined): ReadonlySet<string> {
  return lang === "swift" ? APP_FUNCTION_NAMES : FUNCTION_NAMES;
}

/** Wzorzec typu wąskiego jako RegExp (kotwice są w schemacie). */
const compiled = new Map<string, RegExp>();
export function narrowPattern(name: string): RegExp | null {
  const t = SCHEMA.types[name];
  if (!t?.pattern) return null;
  let re = compiled.get(name);
  if (!re) { re = new RegExp(t.pattern); compiled.set(name, re); }
  return re;
}

/** Wartość typu `error_class`: z listy albo `other`. */
export function toErrorClass(v: unknown): string {
  return typeof v === "string" && ERROR_CLASSES.has(v) ? v : "other";
}

/** Ścieżka trasy lokalnej → identyfikator z zamkniętej listy albo `other`. Parametry zapytania nie wchodzą. */
export function routeIdOf(pathname: unknown): string {
  if (typeof pathname !== "string" || !/^\/api\/[a-z0-9][a-z0-9/_-]{0,78}$/.test(pathname) || pathname.endsWith("/")) return "other";
  const id = pathname.slice(1).replace(/\//g, ".");
  return ROUTE_IDS.has(id) ? id : "other";
}

/** Nazwa linii dziennika z zamkniętej listy albo `other`. */
export function logLineNameOf(name: unknown): string {
  return typeof name === "string" && Object.prototype.hasOwnProperty.call(LISTS.logLines, name) ? name : "other";
}
