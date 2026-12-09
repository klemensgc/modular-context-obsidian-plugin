/** Walidator zdarzeń telemetrii w dwóch warstwach.
 *
 *  Warstwa typu: nieznane zdarzenie, nieznana właściwość, zły typ, wartość spoza listy albo napis niezgodny
 *  ze wzorcem swojego typu wąskiego = odrzucenie. Warstwa trucizny (druga linia): każdy napis poza `user_text`
 *  nie może wyglądać jak ścieżka, adres, host, e-mail, login, nazwa komputera, długi tekst ani sekret.
 *
 *  Reguły są tablicą nazwanych wpisów, a nie ciągiem instrukcji: test mutacyjny wyłącza je po kolei
 *  (`disabled`) i sprawdza, że każda ma przypadek, który bez niej zmienia wynik. Pierwsza reguła, która
 *  się nie zgadza, daje powód odrzucenia. */
import { hostname, userInfo } from "node:os";
import { maskText } from "../core/journal-mask";
import { EVENTS, ERROR_CLASSES, LISTS, ROUTE_IDS, SCHEMA, errorClassesFor, functionNamesFor, narrowPattern, type BaseSpec, type EventDef, type PropSpec } from "./schema";

export interface PoisonContext {
  /** Nazwa użytkownika systemu (napis, który jej zawiera, jest odrzucany). */
  userNames: string[];
  /** Nazwa komputera we wszystkich wariantach. */
  hostNames: string[];
}

/** Warianty nazwy komputera, pod którymi system ją pokazuje (nazwa, nazwa lokalna, z myślnikami). */
export function hostVariants(name: string): string[] {
  const base = name.trim();
  if (!base) return [];
  const out = new Set<string>([base, base.replace(/\.local$/i, ""), base.replace(/\s+/g, "-"), base.replace(/['’]/g, "")]);
  for (const v of [...out]) { out.add(v.replace(/\s+/g, "-").replace(/['’]/g, "")); out.add(`${v}.local`); }
  return [...out].filter((v) => v.length >= 3);
}

let defaultCtx: PoisonContext | null = null;
export function systemPoisonContext(): PoisonContext {
  if (defaultCtx) return defaultCtx;
  let user = "";
  try { user = userInfo().username; } catch {}
  let host = "";
  try { host = hostname(); } catch {}
  defaultCtx = { userNames: user ? [user] : [], hostNames: hostVariants(host) };
  return defaultCtx;
}

/** Fakt wyprowadzony ze zdarzenia przez przejście po schemacie; reguły oceniają fakty. */
export type Fact =
  | { kind: "envelope"; path: string; value: unknown }
  | { kind: "event"; path: string; name: string; def: EventDef | undefined }
  | { kind: "property"; path: string; known: boolean }
  | { kind: "shape"; path: string; problem: string }
  | { kind: "value"; path: string; spec: ResolvedSpec; value: unknown; lang?: string; src?: string }
  | { kind: "string"; path: string; value: string; narrow: string | null; exempt: boolean; spacedName: boolean };

export type ResolvedSpec = BaseSpec | { type: "narrow"; name: string };

export interface Rule {
  id: string;
  layer: "type" | "poison";
  /** true = naruszenie. */
  violates(f: Fact, ctx: PoisonContext): boolean;
}

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const ENVELOPE_KEYS = new Set(["event", "distinct_id", "properties", "timestamp"]);
const TIMESTAMP = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{3})?Z$/;
const DYN_SUFFIX = /^[0-9a-f]{8}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{12}$/;

/** Nazwa funkcji z ramki: każdy człon `A.b` na liście ze źródeł języka ramki albo `<anonymous>`; sam `<fn>` też. */
export function functionOnList(v: string, lang?: string): boolean {
  if (v === "<fn>" || v === "<anonymous>") return true;
  const names = functionNamesFor(lang);
  return v.split(".").every((part) => part === "<anonymous>" || names.has(part));
}

function narrowFacts(name: string, value: unknown, path: string, out: Fact[], lang?: string): void {
  const t = SCHEMA.types[name];
  const struct = SCHEMA.structs[name];
  if (struct !== undefined) { structFacts(struct, value, path, out, lang); return; }
  if (!t) { out.push({ kind: "shape", path, problem: `unknown type ${name}` }); return; }
  if (t.kind === "struct" && name === "log_line_filtered") {
    out.push({ kind: "value", path, spec: { type: "narrow", name }, value });
    if (isObj(value)) for (const [k, v] of Object.entries(isObj(value.fields) ? value.fields : {})) {
      if (typeof v === "string") out.push({ kind: "string", path: `${path}.fields.${k}`, value: v, narrow: name, exempt: false, spacedName: false });
    }
    return;
  }
  out.push({ kind: "value", path, spec: { type: "narrow", name }, value, lang });
  if (typeof value === "string") out.push({ kind: "string", path, value, narrow: name, exempt: t.kind === "text", spacedName: false });
  if (Array.isArray(value)) value.forEach((v, i) => { if (typeof v === "string") out.push({ kind: "string", path: `${path}[${i}]`, value: v, narrow: name, exempt: false, spacedName: false }); });
}

function specFacts(spec: PropSpec, value: unknown, path: string, out: Fact[], lang?: string): void {
  if (SCHEMA.base_types.includes(spec.type)) {
    out.push({ kind: "value", path, spec: spec as BaseSpec, value });
    if (typeof value === "string") out.push({ kind: "string", path, value, narrow: null, exempt: false, spacedName: false });
    if (Array.isArray(value)) value.forEach((v, i) => { if (typeof v === "string") out.push({ kind: "string", path: `${path}[${i}]`, value: v, narrow: null, exempt: false, spacedName: false }); });
    return;
  }
  narrowFacts(spec.type, value, path, out, lang);
}

/** Struktura ze schematu: obiekt z polami, lista (`maxItems` + `item`) albo opakowanie z `fields`. */
function structFacts(def: unknown, value: unknown, path: string, out: Fact[], lang?: string): void {
  if (!isObj(def)) return;
  if ("item" in def) {
    if (!Array.isArray(value)) { out.push({ kind: "shape", path, problem: "not a list" }); return; }
    if (typeof def.maxItems === "number" && value.length > def.maxItems) out.push({ kind: "shape", path, problem: "too many items" });
    value.forEach((v, i) => nodeFacts(def.item, v, `${path}[${i}]`, out, lang));
    return;
  }
  if ("fields" in def && isObj(def.fields)) {
    if (typeof def.maxBytes === "number") {
      let size = Infinity;
      try { size = Buffer.byteLength(JSON.stringify(value)); } catch {}
      if (size > def.maxBytes) out.push({ kind: "shape", path, problem: "too large" });
    }
    nodeFacts(def.fields, value, path, out, lang);
    return;
  }
  nodeFacts(def, value, path, out, lang);
}

/** Węzeł struktury: specyfikacja właściwości (`type`), lista albo obiekt z polami. `lang` = język ramki stosu
 *  (pole `lang` obiektu, w którym leży wartość), od niego zależy lista nazw funkcji. */
function nodeFacts(def: unknown, value: unknown, path: string, out: Fact[], lang?: string): void {
  if (!isObj(def)) return;
  if (typeof def.type === "string" && (SCHEMA.base_types.includes(def.type) || def.type in SCHEMA.types || def.type in SCHEMA.structs)) {
    specFacts(def as unknown as PropSpec, value, path, out, lang);
    return;
  }
  if ("item" in def || "fields" in def) { structFacts(def, value, path, out, lang); return; }
  if (!isObj(value)) { out.push({ kind: "shape", path, problem: "not an object" }); return; }
  const here = typeof value.lang === "string" ? value.lang : lang;
  for (const [k, v] of Object.entries(value)) {
    if (!(k in def)) { out.push({ kind: "shape", path: `${path}.${k}`, problem: "unknown field" }); continue; }
    nodeFacts(def[k], v, `${path}.${k}`, out, here);
  }
}

/** Wszystkie fakty o zdarzeniu (bez oceny). `src` = nadawca (od niego zależy lista klas błędów); bez podania
 *  liczy się `component` z właściwości, a bez niego usługa. */
export function eventFacts(ev: unknown, src?: string): Fact[] {
  const out = rawFacts(ev);
  const props = isObj(ev) && isObj(ev.properties) ? ev.properties : {};
  const from = src ?? (typeof props.component === "string" ? props.component : "service");
  for (const f of out) if (f.kind === "value") f.src = from;
  return out;
}

function rawFacts(ev: unknown): Fact[] {
  const out: Fact[] = [{ kind: "envelope", path: "", value: ev }];
  if (!isObj(ev)) return out;
  const name = typeof ev.event === "string" ? ev.event : "";
  const def = EVENTS.get(name);
  out.push({ kind: "event", path: "event", name, def });
  out.push({ kind: "string", path: "event", value: name, narrow: null, exempt: false, spacedName: SCHEMA.spaced_event_names.includes(name) });
  if (typeof ev.distinct_id === "string") narrowFacts("uuid", ev.distinct_id, "distinct_id", out);
  if (ev.timestamp !== undefined) narrowFacts("timestamp", ev.timestamp, "timestamp", out);
  if (!def || !isObj(ev.properties)) return out;
  for (const [k, v] of Object.entries(ev.properties)) {
    const path = `properties.${k}`;
    let spec: PropSpec | undefined = def.properties[k] ?? SCHEMA.common[k];
    if (!spec) {
      const dyn = def.dynamicProperties?.find((d) => k.startsWith(d.prefix) && DYN_SUFFIX.test(k.slice(d.prefix.length)));
      spec = dyn?.type;
    }
    out.push({ kind: "property", path, known: spec !== undefined });
    if (spec) specFacts(spec, v, path, out);
  }
  return out;
}

const valueOf = (f: Fact, type: string): unknown => (f.kind === "value" && f.spec.type === type ? f.value : undefined);
const isValue = (f: Fact, type: string) => f.kind === "value" && f.spec.type === type;
const narrowName = (f: Fact) => (f.kind === "value" && f.spec.type === "narrow" ? f.spec.name : null);

function logLineOk(v: unknown): boolean {
  if (!isObj(v)) return false;
  const keys = Object.keys(v);
  if (keys.some((k) => k !== "at" && k !== "name" && k !== "fields")) return false;
  if (typeof v.at !== "string" || !TIMESTAMP.test(v.at)) return false;
  if (typeof v.name !== "string") return false;
  const lits = LISTS.logLines[v.name];
  if (!lits) return false;
  if (!isObj(v.fields)) return false;
  const version = narrowPattern("version")!;
  for (const [k, val] of Object.entries(v.fields)) {
    if (!(k in lits)) return false;
    if (val === null || typeof val === "number" || typeof val === "boolean") continue;
    if (typeof val !== "string") return false;
    if (val === "<hidden>" || lits[k].includes(val) || ERROR_CLASSES.has(val) || (val.length <= 24 && version.test(val))) continue;
    return false;
  }
  return true;
}

// Wzorce trucizny.
const IPV4 = /(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.])/;
const IPV6 = /(?<![0-9a-f:])(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?![0-9a-f:])/i;
/** Przedrostki znanych kluczy, także sklejone z innym tekstem (maskowanie dziennika wymaga granicy słowa). */
const SECRET_PREFIX = /(?:sk-(?:ant-|proj-)|gh[pousr]_|github_pat_|glpat-|xox[abprs]-|AKIA[0-9A-Z]{8}|ASIA[0-9A-Z]{8}|AIza[0-9A-Za-z_-]{8}|ph[cx]_[A-Za-z0-9]{8}|eyJ[A-Za-z0-9_-]{8})/i;
const EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/;

/** Entropia Shannona (bity na znak). */
export function entropy(s: string): number {
  const counts = new Map<string, number>();
  for (const c of s) counts.set(c, (counts.get(c) ?? 0) + 1);
  let h = 0;
  for (const n of counts.values()) { const p = n / s.length; h -= p * Math.log2(p); }
  return h;
}

function containsToken(value: string, names: string[]): boolean {
  const v = value.toLowerCase();
  return names.some((n) => n.length >= 3 && v.includes(n.toLowerCase()));
}

const poison = (id: string, test: (s: string, f: Extract<Fact, { kind: "string" }>, ctx: PoisonContext) => boolean): Rule => ({
  id, layer: "poison",
  violates: (f, ctx) => f.kind === "string" && !f.exempt && test(f.value, f, ctx),
});

/** Kolejność: najpierw reguły typu, potem trucizny od najbardziej szczegółowej. */
export const VALIDATE_RULES: Rule[] = [
  { id: "type.envelope", layer: "type", violates: (f) => f.kind === "envelope" && (!isObj(f.value)
      || Object.keys(f.value).some((k) => !ENVELOPE_KEYS.has(k))
      || typeof f.value.event !== "string" || f.value.event === ""
      || typeof f.value.distinct_id !== "string" || f.value.distinct_id === ""
      || !isObj(f.value.properties)) },
  { id: "type.known_event", layer: "type", violates: (f) => f.kind === "event" && (!f.def || f.def.deprecated) },
  { id: "type.known_property", layer: "type", violates: (f) => f.kind === "property" && !f.known },
  { id: "type.shape", layer: "type", violates: (f) => f.kind === "shape" },
  { id: "type.bool", layer: "type", violates: (f) => isValue(f, "bool") && typeof valueOf(f, "bool") !== "boolean" },
  { id: "type.int", layer: "type", violates: (f) => {
      if (f.kind !== "value" || f.spec.type !== "int") return false;
      const v = f.value;
      return typeof v !== "number" || !Number.isInteger(v) || v < f.spec.min || v > f.spec.max;
    } },
  { id: "type.number", layer: "type", violates: (f) => {
      if (f.kind !== "value" || f.spec.type !== "number") return false;
      const v = f.value;
      return typeof v !== "number" || !Number.isFinite(v) || v < f.spec.min || v > f.spec.max;
    } },
  { id: "type.const", layer: "type", violates: (f) => f.kind === "value" && f.spec.type === "const" && f.value !== f.spec.value },
  { id: "type.enum", layer: "type", violates: (f) => f.kind === "value" && f.spec.type === "enum" && !(typeof f.value === "string" && f.spec.values.includes(f.value)) },
  { id: "type.enum_set", layer: "type", violates: (f) => {
      if (f.kind !== "value" || f.spec.type !== "enum_set") return false;
      const v = f.value, values = f.spec.values;
      return !Array.isArray(v) || new Set(v).size !== v.length || v.some((x) => typeof x !== "string" || !values.includes(x));
    } },
  { id: "type.bucket", layer: "type", violates: (f) =>
      (isValue(f, "count_bucket") && !SCHEMA.buckets.count.includes(valueOf(f, "count_bucket") as string))
      || (isValue(f, "duration_bucket") && !SCHEMA.buckets.duration.includes(valueOf(f, "duration_bucket") as string)) },
  { id: "type.pattern", layer: "type", violates: (f) => {
      const n = narrowName(f);
      if (!n || f.kind !== "value") return false;
      const t = SCHEMA.types[n];
      if (!t || (t.kind !== "pattern" && !(t.kind === "generated" && t.pattern))) return false;
      const v = f.value;
      return typeof v !== "string" || v.length > (t.maxLength ?? 80) || !narrowPattern(n)!.test(v);
    } },
  { id: "type.pattern_set", layer: "type", violates: (f) => {
      const n = narrowName(f);
      if (!n || f.kind !== "value" || SCHEMA.types[n]?.kind !== "pattern_set") return false;
      const v = f.value, re = narrowPattern(n)!;
      const closed = SCHEMA.types[n].values;
      return !Array.isArray(v) || v.length > (SCHEMA.types[n].maxItems ?? 40) || new Set(v).size !== v.length
        || v.some((x) => typeof x !== "string" || !re.test(x) || (closed !== undefined && !closed.includes(x)));
    } },
  { id: "type.narrow_enum", layer: "type", violates: (f) => {
      const n = narrowName(f);
      if (!n || f.kind !== "value" || SCHEMA.types[n]?.kind !== "enum") return false;
      return !(typeof f.value === "string" && SCHEMA.types[n].values!.includes(f.value));
    } },
  { id: "type.generated_list", layer: "type", violates: (f) => {
      const n = narrowName(f);
      if (!n || f.kind !== "value" || SCHEMA.types[n]?.kind !== "generated") return false;
      const v = f.value;
      if (typeof v !== "string") return true;
      switch (SCHEMA.types[n].list) {
        case "errorClasses": return !(errorClassesFor(f.src).has(v) || v === "other");
        case "routes": return !(ROUTE_IDS.has(v) || v === "other");
        case "logLines": return !(Object.prototype.hasOwnProperty.call(LISTS.logLines, v) || v === "other");
        default: return !functionOnList(v, f.lang);
      }
    } },
  { id: "type.text", layer: "type", violates: (f) => {
      const n = narrowName(f);
      if (!n || f.kind !== "value" || SCHEMA.types[n]?.kind !== "text") return false;
      return typeof f.value !== "string" || [...f.value].length > (SCHEMA.types[n].maxLength ?? 4000);
    } },
  { id: "type.log_line", layer: "type", violates: (f) => narrowName(f) === "log_line_filtered" && f.kind === "value" && !logLineOk(f.value) },

  poison("poison.scheme", (s) => s.includes("://")),
  poison("poison.tailnet", (s) => /\.ts\.net\b/i.test(s)),
  poison("poison.email", (s) => EMAIL.test(s)),
  poison("poison.ipv4", (s) => IPV4.test(s)),
  poison("poison.ipv6", (s) => { const m = IPV6.exec(s); return !!m && (/::/.test(m[0]) || /[a-f]/i.test(m[0])); }),
  poison("poison.user", (s, _f, ctx) => containsToken(s, ctx.userNames)),
  poison("poison.host", (s, _f, ctx) => containsToken(s, ctx.hostNames)),
  poison("poison.secret", (s) => SECRET_PREFIX.test(s) || maskText(s) !== s || maskText(s.toLowerCase()) !== s.toLowerCase()),
  poison("poison.slash", (s) => s.includes("/")),
  poison("poison.backslash", (s) => s.includes("\\")),
  poison("poison.tilde", (s) => s.includes("~")),
  poison("poison.at", (s) => s.includes("@")),
  poison("poison.space", (s, f) => /\s/.test(s) && !(f.spacedName && /^[a-z]+ [a-z]+$/.test(s))),
  poison("poison.long", (s) => s.length > 80),
  poison("poison.entropy", (s, f) => {
    if (f.narrow && SCHEMA.types[f.narrow]?.fixed) return false;
    return s.length >= 20 && /\d/.test(s) && /[A-Za-z]/.test(s) && entropy(s) >= 3.5;
  }),
];

export type ValidateResult = { ok: true } | { ok: false; rule: string; path: string };

export interface ValidateOptions {
  ctx?: PoisonContext;
  /** Identyfikatory reguł wyłączonych (tylko uprząż mutacyjna). */
  disabled?: ReadonlySet<string>;
  /** Tylko jedna warstwa (testy warstw osobno). */
  layer?: "type" | "poison";
  /** Nadawca zdarzenia (`app`, `service`, …): wybiera listę klas błędów. */
  src?: string;
}

/** Ocena zdarzenia: pierwsza reguła (w kolejności tablicy), która się nie zgadza, daje powód. */
export function validateEvent(ev: unknown, opts: ValidateOptions = {}): ValidateResult {
  const ctx = opts.ctx ?? systemPoisonContext();
  const facts = eventFacts(ev, opts.src);
  for (const rule of VALIDATE_RULES) {
    if (opts.disabled?.has(rule.id) || (opts.layer && rule.layer !== opts.layer)) continue;
    const bad = facts.find((f) => rule.violates(f, ctx));
    if (bad) return { ok: false, rule: rule.id, path: bad.path };
  }
  return { ok: true };
}

/** Sama warstwa trucizny dla pojedynczego napisu (np. wartość spoza schematu przed złożeniem zdarzenia). */
export function poisonRule(value: string, opts: { ctx?: PoisonContext; disabled?: ReadonlySet<string>; narrow?: string | null; spacedName?: boolean } = {}): string | null {
  const ctx = opts.ctx ?? systemPoisonContext();
  const f: Fact = { kind: "string", path: "", value, narrow: opts.narrow ?? null, exempt: false, spacedName: opts.spacedName ?? false };
  for (const rule of VALIDATE_RULES) {
    if (rule.layer !== "poison" || opts.disabled?.has(rule.id)) continue;
    if (rule.violates(f, ctx)) return rule.id;
  }
  return null;
}
