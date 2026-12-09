// Lista operacji polecenia `modularos` (core/packages/shared/agent/operations.json): wczytanie, reguły listy
// (każda ma test w ops.test.ts) i sprawdzenie paczki zmian od wołającego (`parseAgentChange`). Te same reguły
// sprawdza generator typu Swift (scripts/gen-agent-ops-swift.mjs bundluje ten plik), więc lista z błędem nie daje
// ani usługi, ani aplikacji. Usługa niczego nie zmienia sama: wynik `parseAgentChange` idzie do aplikacji, która
// liczy klasę jeszcze raz u siebie.
import RAW from "../../../shared/agent/operations.json";
import { isSessionKey, SHOWN_WHEN, type AgentChangePair, type AgentOp, type AgentOpsList } from "./wire";

const KINDS = new Set(["set", "do", "status"]);
const TYPES = new Set(["enum", "int", "text"]);
const CLASSES = new Set(["local", "exposes", "secret", "person-only"]);
const VALUES = new Set(["plain", "personal", "secret"]);
const KEY_RE = /^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)*$/;
/** Najwięcej par w jednym `set`. */
export const MAX_PAIRS = 5;
/** Najdłuższa wartość `text`, gdy operacja nie podaje `max`. */
const TEXT_MAX = 200;
const CONTROL_RE = /[\u0000-\u001f\u007f]/;

function str(v: unknown): v is string { return typeof v === "string" && v.trim().length > 0; }
function strs(v: unknown): v is string[] { return Array.isArray(v) && v.every((x) => typeof x === "string" && x.length > 0); }

/** Pierwszy element drogi do okna Ustawień (pozycja menu). */
export const SETTINGS = "Settings…";

/** `shownWhen`: niepusta lista bez powtórzeń, wyłącznie z `SHOWN_WHEN`. */
function whenProblems(at: string, v: unknown): string[] {
  if (v === undefined) return [];
  if (!strs(v) || v.length === 0 || new Set(v).size !== v.length) return [`${at}: shownWhen must be a list of distinct conditions`];
  return v.filter((c) => !Object.prototype.hasOwnProperty.call(SHOWN_WHEN, c)).map((c) => `${at}: unknown shownWhen ${c}`);
}

/** Reguły listy. Pusta tablica = lista poprawna. */
export function listProblems(raw: unknown): string[] {
  const p: string[] = [];
  const doc = raw as Partial<AgentOpsList> | null;
  if (!doc || typeof doc !== "object") return ["list: not an object"];
  if (doc.schema !== 1) p.push("schema: expected 1");
  const pages = new Set<string>();
  for (const pg of doc.pages ?? []) {
    if (!str(pg?.id) || pages.has(pg.id)) p.push(`page ${pg?.id}: missing or duplicate id`);
    if (!strs(pg?.path) || pg.path.length === 0) p.push(`page ${pg?.id}: path must be a list of names`);
    if (str(pg?.id)) pages.add(pg.id);
    p.push(...whenProblems(`page ${pg?.id}`, pg?.shownWhen));
  }
  const screens = new Set<string>();
  for (const s of doc.screens ?? []) {
    if (!str(s?.id) || screens.has(s.id)) p.push(`screen ${s?.id}: missing or duplicate id`);
    if (!str(s?.what)) p.push(`screen ${s?.id}: missing what`);
    if (str(s?.id)) screens.add(s.id);
  }
  // Strona spoza paska bocznego: znany ekran, który ją otwiera, i droga bez „Settings…” (ta wskazuje pasek boczny).
  for (const pg of doc.pages ?? []) {
    if (pg?.opens === undefined) continue;
    if (!str(pg.opens) || !screens.has(pg.opens)) p.push(`page ${pg.id}: opens needs a known screen`);
    if (pg.path?.[0] === SETTINGS) p.push(`page ${pg.id}: a page outside the sidebar has no ${SETTINGS} path`);
  }
  const keys = new Set<string>();
  const opRows = new Set<string>();
  for (const o of (doc.operations ?? []) as AgentOp[]) {
    const k = o?.key;
    const at = `operation ${k}`;
    if (!str(k) || !KEY_RE.test(k)) p.push(`${at}: bad key`);
    else if (keys.has(k)) p.push(`${at}: duplicate key`);
    keys.add(k);
    if (!KINDS.has(o.kind)) p.push(`${at}: bad kind`);
    if (!CLASSES.has(o.class)) p.push(`${at}: bad class`);
    if (o.value !== undefined && !VALUES.has(o.value)) p.push(`${at}: bad value kind`);
    if (!pages.has(o.page)) p.push(`${at}: unknown page ${o.page}`);
    if (!str(o.label)) p.push(`${at}: missing label`);
    if (!str(o.what)) p.push(`${at}: missing what`);
    if (o.type !== undefined && !TYPES.has(o.type)) p.push(`${at}: bad type`);
    if (o.kind === "set" && !o.type) p.push(`${at}: set needs a type`);
    if (o.kind === "do" && o.type) p.push(`${at}: do takes no type`);
    if (o.type === "enum") {
      if (!strs(o.values) || o.values.length === 0 || new Set(o.values).size !== o.values.length) p.push(`${at}: enum needs distinct values`);
    } else if (o.values !== undefined) p.push(`${at}: values only for enum`);
    if (o.type === "int") {
      for (const b of ["min", "max"] as const) if (o[b] !== undefined && !Number.isInteger(o[b])) p.push(`${at}: ${b} must be an integer`);
      if (o.min !== undefined && o.max !== undefined && o.min > o.max) p.push(`${at}: min above max`);
    }
    if (o.type === "text") {
      if (o.value === undefined) p.push(`${at}: text needs value`);
      if (o.max !== undefined && (!Number.isInteger(o.max) || o.max < 1)) p.push(`${at}: max must be a positive integer`);
      if (o.pattern !== undefined) { try { new RegExp(o.pattern, "u"); } catch { p.push(`${at}: bad pattern`); } }
    } else if (o.pattern !== undefined) p.push(`${at}: pattern only for text`);
    const vals = o.values ?? [];
    const sub = (name: "exposesWhen" | "agentValues") => {
      const v = o[name];
      if (v === undefined) return;
      if (!strs(v) || v.length === 0) { p.push(`${at}: ${name} must be a non-empty list`); return; }
      if (o.type === "enum" && v.some((x) => !vals.includes(x))) p.push(`${at}: ${name} outside values`);
    };
    sub("exposesWhen");
    sub("agentValues");
    if (o.class === "exposes") {
      if (!str(o.card)) p.push(`${at}: exposes needs card`);
      if (!str(o.button)) p.push(`${at}: exposes needs button`);
      if (o.kind === "status") p.push(`${at}: exposes is a change, not status`);
    } else {
      if (o.card !== undefined || o.button !== undefined) p.push(`${at}: card and button only for exposes`);
      if (o.exposesWhen !== undefined) p.push(`${at}: exposesWhen only for exposes`);
    }
    if (o.class === "secret") {
      if (o.kind !== "status") p.push(`${at}: secret is status only`);
      if (o.value !== "secret") p.push(`${at}: secret needs value secret`);
      if (o.type !== "enum" || vals.join("|") !== "set|not set") p.push(`${at}: secret answers set or not set`);
    }
    if (o.class === "person-only") {
      if (o.kind !== "status") p.push(`${at}: person-only is status only`);
      if (!str(o.show) || !screens.has(o.show)) p.push(`${at}: person-only needs show with a known screen`);
    } else if (o.show !== undefined) p.push(`${at}: show only for person-only`);
    if (o.value === "secret" && o.class !== "secret" && o.class !== "person-only") p.push(`${at}: secret value needs class secret or person-only`);
    if (o.value === "secret" && (o.type !== "enum" || vals.join("|") !== "set|not set")) p.push(`${at}: secret value answers set or not set`);
    if (o.agentValues !== undefined && o.kind !== "set") p.push(`${at}: agentValues only for set`);
    if (o.rows !== undefined && !Array.isArray(o.rows)) p.push(`${at}: rows must be a list`);
    for (const r of o.rows ?? []) { if (!str(r)) p.push(`${at}: empty row`); opRows.add(r); }
    p.push(...whenProblems(at, o.shownWhen));
    if (o.noRow !== undefined && !str(o.noRow)) p.push(`${at}: noRow must say the real way`);
    if (o.noRow !== undefined && o.shownWhen !== undefined) p.push(`${at}: noRow and shownWhen exclude each other`);
  }
  const may = (doc.operations ?? []).find((o) => o.key === "agents.may-change");
  if (!may) p.push("operation agents.may-change: missing");
  else if (JSON.stringify(may.agentValues) !== JSON.stringify(["off"])) p.push("operation agents.may-change: an agent may only turn it off");
  // Klucze sesji wołającego: od razu (`local`), bez sekretu i bez pytania; ukrywa wyłącznie człowiek.
  for (const o of (doc.operations ?? []) as AgentOp[]) {
    if (!isSessionKey(o?.key)) continue;
    if (o.class !== "local") p.push(`operation ${o.key}: a session key is local`);
    if (o.value !== undefined && o.value !== "plain") p.push(`operation ${o.key}: a session key has a plain value`);
  }
  const hide = (doc.operations ?? []).find((o) => o.key === "session.hidden");
  if (hide && JSON.stringify(hide.agentValues) !== JSON.stringify(["off"])) p.push("operation session.hidden: an agent may only show a session again");
  const notRows = new Set<string>();
  for (const n of doc.notOperations ?? []) {
    if (!str(n?.row) || notRows.has(n.row)) p.push(`notOperation ${n?.row}: missing or duplicate row`);
    if (!str(n?.why)) p.push(`notOperation ${n?.row}: missing why`);
    if (str(n?.row) && opRows.has(n.row)) p.push(`notOperation ${n.row}: row also has an operation`);
    if (str(n?.row)) notRows.add(n.row);
  }
  return p;
}

/** Lista po sprawdzeniu; błąd listy = wyjątek z wszystkimi problemami. */
export function loadOperations(raw: unknown = RAW): AgentOpsList {
  const p = listProblems(raw);
  if (p.length) throw new Error(`operations.json: ${p.join("; ")}`);
  return raw as AgentOpsList;
}

export const OPS: AgentOpsList = loadOperations();

export function findOp(key: string, list: AgentOpsList = OPS): AgentOp | undefined {
  return list.operations.find((o) => o.key === key);
}

/** Zmiana wartości wymaga pytania aplikacji, linia zaufania Z3. Aplikacja liczy to drugi raz u siebie. */
export function needsAsk(op: AgentOp, value: string): boolean {
  return op.class === "exposes" && (op.exposesWhen === undefined || op.exposesWhen.includes(value));
}

/** Wartość pasuje do operacji (bez reguł wołającego). */
export function valueAllowed(op: AgentOp, value: string): boolean {
  if (typeof value !== "string") return false;
  switch (op.type) {
    case "enum": return (op.values ?? []).includes(value);
    case "int": {
      if (!/^-?\d+$/.test(value)) return false;
      const n = Number(value);
      return Number.isSafeInteger(n) && (op.min === undefined || n >= op.min) && (op.max === undefined || n <= op.max);
    }
    case "text": {
      if (CONTROL_RE.test(value) || value.trim() !== value || value.length === 0) return false;
      if ([...value].length > (op.max ?? TEXT_MAX)) return false;
      return op.pattern === undefined || new RegExp(op.pattern, "u").test(value);
    }
    default: return false;
  }
}

export type AgentChangeError = "bad-key" | "bad-value" | "agent-value" | "one-exposes";
export type AgentChangeVerdict =
  | { ok: true; changes: AgentChangePair[]; ask: boolean }
  | { ok: false; error: AgentChangeError; key?: string };

/** Paczka `set` od wołającego: 1–5 par, każda z kluczem `set`, dozwoloną wartością i (dla agenta) wartością z
 *  `agentValues`; para wymagająca pytania aplikacji zawsze sama. Wszystkie albo żadna. */
export function parseAgentChange(changes: unknown, opts: { agent: boolean }, list: AgentOpsList = OPS): AgentChangeVerdict {
  if (!Array.isArray(changes) || changes.length === 0 || changes.length > MAX_PAIRS) return { ok: false, error: "bad-value" };
  const seen = new Set<string>();
  const out: AgentChangePair[] = [];
  let ask = false;
  for (const c of changes) {
    const key = (c as AgentChangePair | null)?.key;
    const value = (c as AgentChangePair | null)?.value;
    if (typeof key !== "string" || seen.has(key)) return { ok: false, error: "bad-key", key: typeof key === "string" ? key : undefined };
    seen.add(key);
    const op = findOp(key, list);
    if (!op || op.kind !== "set") return { ok: false, error: "bad-key", key };
    if (typeof value !== "string" || !valueAllowed(op, value)) return { ok: false, error: "bad-value", key };
    if (opts.agent && op.agentValues && !op.agentValues.includes(value)) return { ok: false, error: "agent-value", key };
    if (needsAsk(op, value)) ask = true;
    out.push({ key, value });
  }
  if (ask && out.length > 1) return { ok: false, error: "one-exposes" };
  return { ok: true, changes: out, ask };
}

/** `KEY=VALUE` z wiersza polecenia (podział na pierwszym `=`); null = zły zapis. */
export function parsePairs(args: string[]): AgentChangePair[] | null {
  const out: AgentChangePair[] = [];
  for (const a of args) {
    const i = a.indexOf("=");
    if (i <= 0) return null;
    out.push({ key: a.slice(0, i), value: a.slice(i + 1) });
  }
  return out;
}
